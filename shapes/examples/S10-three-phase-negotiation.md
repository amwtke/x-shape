# S10 三段式协商：源码走读

> 规格卡：[S10 三段式协商](../S10-three-phase-negotiation.md)｜源码：Linux 7.0｜实例：cgroup 任务迁移（引擎）与 pids 控制器（实现者）
> 下面的代码块逐字摘自所标位置，只统一去掉了缩进；块与块之间跳过的行没有贴出来。

<!-- gen:what:begin -->
## 这个构形是什么

一件事牵涉多个参与方：先逐个问「行不行」，全都行才逐个「做」；有一个不行，就对已经答应的逐个「取消」。

- **生活里**：约饭：先在群里问每个人周五行不行，都行才订位；有人不行，就通知已经答应的人取消。
- **业务里**：跨账户转账先冻结再确认（TCC）；下单同时预占库存、优惠券、额度，任一失败全部释放。
- **属于**：[X06 先验后提交](../X06-prepare-then-commit.md)，先在一边准备好、全部检查通过，再一次性生效。同一个构形下的其它变体：[S11 校验后原子提交](../S11-validate-then-commit.md)。
- **下面三节怎么读**：第 1 节看框架固定了什么流程；第 2 节看一个真实的实现者只写了哪些代码；第 3 节看写错的时候由谁拦下，这决定了哪些规则可以交给机器检查。
<!-- gen:what:end -->

## 这个例子讲什么
引擎是 `kernel/cgroup/cgroup.c` 里的 `cgroup_migrate_execute`：把一批任务迁到新的 cgroup 时，先逐个子系统问「能不能」，全部通过后到提交点，再逐个「做」；有人拒绝则对排在它前面的子系统「取消」。实现者是 `kernel/cgroup/pids.c` 的 pids 控制器，它只填了「能不能」和「取消」，没填「做」。读完能看到三段各在哪一行、取消在哪里停、哪些规则由签名保证、哪些只靠约定。

## 1. 框架这边：固定的流程
<!-- src: kernel/cgroup/cgroup.c:2701-2719 -->
```c
/* check that we can legitimately attach to the cgroup */
if (tset->nr_tasks) {
	do_each_subsys_mask(ss, ssid, mgctx->ss_mask) {
		if (ss->can_attach) {
			tset->ssid = ssid;
			ret = ss->can_attach(tset);
			if (ret) {
				failed_ssid = ssid;
				goto out_cancel_attach;
			}
		}
	} while_each_subsys_mask();
}

/*
 * Now that we're guaranteed success, proceed to move all tasks to
 * the new cgroup.  There are no failure cases after here, so this
 * is the commit point.
 */
```
<!-- src: kernel/cgroup/cgroup.c:2749-2759 -->
```c
if (tset->nr_tasks) {
	do_each_subsys_mask(ss, ssid, mgctx->ss_mask) {
		if (ss->attach) {
			tset->ssid = ssid;
			ss->attach(tset);
		}
	} while_each_subsys_mask();
}

ret = 0;
goto out_release_tset;
```
<!-- src: kernel/cgroup/cgroup.c:2761-2772 -->
```c
out_cancel_attach:
	if (tset->nr_tasks) {
		do_each_subsys_mask(ss, ssid, mgctx->ss_mask) {
			if (ssid == failed_ssid)
				break;
			if (ss->cancel_attach) {
				tset->ssid = ssid;
				ss->cancel_attach(tset);
			}
		} while_each_subsys_mask();
	}
out_release_tset:
```
读法：
- 第一个循环按 `ss_mask` 里的顺序逐个调 `ss->can_attach(tset)`，第一个返回非零的记下 `failed_ssid` 并 `goto out_cancel_attach`，后面的子系统不再被问（固定流程第 1 步）。
- 注释写明「There are no failure cases after here, so this is the commit point」，注释之后是引擎自己用 `css_set_move_task` 搬任务的代码（`kernel/cgroup/cgroup.c:2720-2747`，本页没有贴出），这里就是提交点（固定流程第 2 步，R7）。
- 第二个循环调 `ss->attach(tset)`，没有接返回值，成功路径 `ret = 0` 后直接跳到 `out_release_tset`（固定流程第 3 步，R2）。
- 取消循环里 `if (ssid == failed_ssid) break;` 排在 `ss->cancel_attach` 之前，所以拒绝者自己收不到取消，也不会取消排在它后面的（固定流程第 4 步，R3）。
- 三个扩展点都先判 `ss->can_attach`、`ss->attach`、`ss->cancel_attach` 是否为空，没填就跳过（卡里扩展点表「缺省时引擎怎么做」）。
- 成功和失败两条路都落到 `out_release_tset` 收尾（固定流程第 5 步）。

## 2. 业务这边：一个实现者写了什么
<!-- src: kernel/cgroup/pids.c:200-223 -->
```c
static int pids_can_attach(struct cgroup_taskset *tset)
{
	struct task_struct *task;
	struct cgroup_subsys_state *dst_css;

	cgroup_taskset_for_each(task, dst_css, tset) {
		struct pids_cgroup *pids = css_pids(dst_css);
		struct cgroup_subsys_state *old_css;
		struct pids_cgroup *old_pids;

		/*
		 * No need to pin @old_css between here and cancel_attach()
		 * because cgroup core protects it from being freed before
		 * the migration completes or fails.
		 */
		old_css = task_css(task, pids_cgrp_id);
		old_pids = css_pids(old_css);

		pids_charge(pids, 1);
		pids_uncharge(old_pids, 1);
	}

	return 0;
}
```
<!-- src: kernel/cgroup/pids.c:225-241 -->
```c
static void pids_cancel_attach(struct cgroup_taskset *tset)
{
	struct task_struct *task;
	struct cgroup_subsys_state *dst_css;

	cgroup_taskset_for_each(task, dst_css, tset) {
		struct pids_cgroup *pids = css_pids(dst_css);
		struct cgroup_subsys_state *old_css;
		struct pids_cgroup *old_pids;

		old_css = task_css(task, pids_cgrp_id);
		old_pids = css_pids(old_css);

		pids_charge(old_pids, 1);
		pids_uncharge(pids, 1);
	}
}
```
<!-- src: kernel/cgroup/pids.c:449-455 -->
```c
struct cgroup_subsys pids_cgrp_subsys = {
	.css_alloc	= pids_css_alloc,
	.css_free	= pids_css_free,
	.can_attach 	= pids_can_attach,
	.cancel_attach 	= pids_cancel_attach,
	.can_fork	= pids_can_fork,
	.cancel_fork	= pids_cancel_fork,
```
读法：
- 登记就是 `pids_cgrp_subsys` 里的 `.can_attach` 和 `.cancel_attach` 两行；表里没有 `.attach`，所以引擎第二个循环里 `if (ss->attach)` 对它是假，「做」被跳过（卡里扩展点表）。
- `pids_can_attach` 的「能不能」是预留：`pids_charge(pids, 1)` 记到目标组，`pids_uncharge(old_pids, 1)` 从原组扣掉。这一份函数的返回只有 `return 0`，pids 自己不拒绝迁移，它做的只是预留。
- `pids_cancel_attach` 把同样两步反过来做：`pids_charge(old_pids, 1)`、`pids_uncharge(pids, 1)`，归还「能不能」阶段做的预留（R8，有预留就有取消）。
- 两个函数的参数只有 `tset`，拿不到别的子系统的任何信息（R5）。

## 3. 检查：写错了谁来拦
<!-- src: include/linux/cgroup-defs.h:786-788 -->
```c
int (*can_attach)(struct cgroup_taskset *tset);
void (*cancel_attach)(struct cgroup_taskset *tset);
void (*attach)(struct cgroup_taskset *tset);
```
<!-- src: kernel/cgroup/cpuset.c:3048-3058 -->
```c
if (unlikely(cpu >= nr_cpu_ids)) {
	reset_migrate_dl_data(cs);
	ret = -EINVAL;
	goto out_unlock;
}

ret = dl_bw_alloc(cpu, cs->sum_migrate_dl_bw);
if (ret) {
	reset_migrate_dl_data(cs);
	goto out_unlock;
}
```
读法：
- `cancel_attach` 和 `attach` 的返回类型是 `void`，只有 `can_attach` 返回 `int`：想让「做」或「取消」返回失败，在签名上就写不出来（R2、R7）。
- 「取消」只给排在拒绝者前面的子系统，由第 1 节的 `break` 保证，是引擎控制流，实现者改不了（R3）。
- 拒绝者自己要清理半成品：cpuset 在 `kernel/cgroup/cpuset.c:3049` 和 `:3056` 两处拒绝路径都先 `reset_migrate_dl_data(cs)` 再返回错误，因为它收不到取消。这一条只靠约定，没有机器检查（R4）。
- 预留必须在「做」或「取消」里恰好消费一次（R6）、「能不能」除预留外不得有副作用（R1）、「能不能」与「取消」成对（R8），这几条只靠约定和评审。

## 4. 对照规格卡
| 卡里的元素 | 这个例子里的位置 |
|---|---|
| 固定流程 1：按固定顺序问，第一个拒绝即停 | `kernel/cgroup/cgroup.c:2706-2709` 的 `ss->can_attach`、`goto out_cancel_attach` |
| 固定流程 2：提交点 | `kernel/cgroup/cgroup.c:2715-2719` 的 `commit point` 注释 |
| 固定流程 3：「做」无返回值 | `kernel/cgroup/cgroup.c:2753` 的 `ss->attach(tset)` |
| 固定流程 4：取消到拒绝者为止 | `kernel/cgroup/cgroup.c:2764-2765` 的 `failed_ssid` 与 `break` |
| 扩展点：能不能 | `kernel/cgroup/pids.c:200` 的 `pids_can_attach` |
| 扩展点：取消 | `kernel/cgroup/pids.c:225` 的 `pids_cancel_attach` |
| 扩展点：做（可省略） | `kernel/cgroup/pids.c:449-455` 的 `pids_cgrp_subsys` 里没有 `.attach` |
| R2、R7：做与取消不能失败 | `include/linux/cgroup-defs.h:787-788` 的 `void (*cancel_attach)`、`void (*attach)` |
| R4：拒绝者自己清理 | `kernel/cgroup/cpuset.c:3049,3056` 的 `reset_migrate_dl_data` |
| R1、R6、R8 | 只靠约定与评审 |

## 5. 再看一处
通知链的 robust 调用是同一个构形，但没有扩展点表，三段压在一个函数里。
<!-- src: kernel/notifier.c:118-124 -->
```c
int ret, nr = 0;

ret = notifier_call_chain(nl, val_up, v, -1, &nr);
if (ret & NOTIFY_STOP_MASK)
	notifier_call_chain(nl, val_down, v, nr-1, NULL);

return ret;
```
相同的是第一个拒绝者即停、只回滚排在它前面的参与方（`nr-1`）；不同的是「取消」不是独立扩展点，而是同一个回调换成 `val_down` 事件再调一遍，且回滚的返回值被丢弃。
