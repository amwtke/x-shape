# S26 层级配额记账：源码走读

> 规格卡：[S26 层级配额记账](../S26-hierarchical-charge.md)｜源码：Linux 7.0｜实例：`page_counter` 与 hugetlb cgroup
> 下面的代码块逐字摘自所标位置，只统一去掉了缩进；块与块之间跳过的行没有贴出来。

<!-- gen:what:begin -->
## 这个构形是什么

额度按层级划分。每用一笔，从自己一路记到最上层，任何一层超限就整笔拒绝并把已记的退回；归还时原路减回。

- **生活里**：家庭预算：孩子花零花钱，既记在孩子名下，也记在全家总账上，哪一层超了都不行。
- **业务里**：集团→部门→个人的预算；商户→门店→收银员的交易限额；租户→项目→用户的资源配额。
- **属于**：[X13 限额与流控](../X13-limits-and-backpressure.md)，资源有限时，谁能用多少、快满了怎么办。同一个构形下的其它变体：[S27 双水位背压](../S27-watermark-backpressure.md)、[S47 按键限速](../S47-rate-limit.md)、[S48 并发名额](../S48-concurrency-permits.md)、[S49 硬上限](../S49-hard-cap.md)、[S51 按权重分配](../S51-weighted-share.md)、[S25 约束聚合](../S25-constraint-aggregation.md)。
- **下面三节怎么读**：第 1 节看框架固定了什么流程；第 2 节看一个真实的实现者只写了哪些代码；第 3 节看写错的时候由谁拦下，这决定了哪些规则可以交给机器检查。
<!-- gen:what:end -->

## 这个例子讲什么
引擎是 `mm/page_counter.c` 里的 `page_counter`：一棵计数器树，每个节点有 `usage` 和硬限 `max`，`page_counter_try_charge` 从叶到根逐级试记，越限就退回。扩展点的实现者取 `mm/hugetlb_cgroup.c`，它自己不写层级逻辑，只把每种大页的计数器交给引擎，并在失败时上报事件。读完能看到：逐级试记与退回、对称归还、调用方怎样处理失败，以及下溢和调低限额时的检查。

## 1. 框架这边：固定的流程
<!-- src: mm/page_counter.c:118-127 -->
```c
bool page_counter_try_charge(struct page_counter *counter,
			     unsigned long nr_pages,
			     struct page_counter **fail)
{
	struct page_counter *c;
	bool protection = track_protection(counter);
	bool track_failcnt = counter->track_failcnt;

	for (c = counter; c; c = c->parent) {
		long new;
```
<!-- src: mm/page_counter.c:142-144 -->
```c
new = atomic_long_add_return(nr_pages, &c->usage);
if (new > c->max) {
	atomic_long_sub(nr_pages, &c->usage);
```
<!-- src: mm/page_counter.c:150-154 -->
```c
	if (track_failcnt)
		data_race(c->failcnt++);
	*fail = c;
	goto failed;
}
```
<!-- src: mm/page_counter.c:165-172 -->
```c
	return true;

failed:
	for (c = counter; c != *fail; c = c->parent)
		page_counter_cancel(c, nr_pages);

	return false;
}
```
<!-- src: mm/page_counter.c:179-185 -->
```c
void page_counter_uncharge(struct page_counter *counter, unsigned long nr_pages)
{
	struct page_counter *c;

	for (c = counter; c; c = c->parent)
		page_counter_cancel(c, nr_pages);
}
```
读法：
- `for (c = counter; c; c = c->parent)` 是从叶到根的固定遍历顺序，对应 R2；每一级先 `atomic_long_add_return` 加上去，再和 `c->max` 比较，这就是固定流程第 2 步「先原子加，再比硬限」。
- 某一级 `new > c->max` 时，先用 `atomic_long_sub` 把这一级自己减回，再 `*fail = c` 记下失败节点并 `goto failed`，对应固定流程第 3 步和 R4（失败时指出是哪一级）。
- `failed:` 下的循环从 `counter` 走到 `*fail` 之前，对每个已经记成功的下级调用 `page_counter_cancel`，失败的那一级已经在上面减回，所以不重复退，这是 R3「失败不留残余」。
- 函数返回 `bool`，失败节点走出参 `struct page_counter **fail`，调用方靠返回值判断是否继续使用资源，这一点在内核里没有强制，R1 只靠约定。
- `page_counter_uncharge` 与记账走同一条父链、同一个 `nr_pages`，对应固定流程第 8 步和 R5 的对称归还。

## 2. 业务这边：一个实现者写了什么
<!-- src: include/linux/page_counter.h:37-43 -->
```c
bool protection_support;
bool track_failcnt;
unsigned long min;
unsigned long low;
unsigned long high;
unsigned long max;
struct page_counter *parent;
```
<!-- src: mm/hugetlb_cgroup.c:253-288 -->
```c
static int __hugetlb_cgroup_charge_cgroup(int idx, unsigned long nr_pages,
					  struct hugetlb_cgroup **ptr,
					  bool rsvd)
{
	int ret = 0;
	struct page_counter *counter;
	struct hugetlb_cgroup *h_cg = NULL;

	if (hugetlb_cgroup_disabled())
		goto done;
again:
	rcu_read_lock();
	h_cg = hugetlb_cgroup_from_task(current);
	if (!css_tryget(&h_cg->css)) {
		rcu_read_unlock();
		goto again;
	}
	rcu_read_unlock();

	if (!page_counter_try_charge(
		    __hugetlb_cgroup_counter_from_cgroup(h_cg, idx, rsvd),
		    nr_pages, &counter)) {
		ret = -ENOMEM;
		hugetlb_event(h_cg, idx, HUGETLB_MAX);
		css_put(&h_cg->css);
		goto done;
	}
	/* Reservations take a reference to the css because they do not get
	 * reparented.
	 */
	if (!rsvd)
		css_put(&h_cg->css);
done:
	*ptr = h_cg;
	return ret;
}
```
读法：
- `struct page_counter` 里的 `parent` 是「树结构」扩展点，`max` 是硬限，`min`、`low`、`high` 是保护线和软限；引擎在 `page_counter_try_charge` 里只用 `parent` 和 `max`。
- hugetlb 的函数只做三件事：找到当前任务所在的 cgroup（`hugetlb_cgroup_from_task(current)`），挑出对应的计数器（`__hugetlb_cgroup_counter_from_cgroup(h_cg, idx, rsvd)`，`rsvd` 区分使用计数器和预留计数器），把计数器交给 `page_counter_try_charge`。层级遍历完全由引擎做。
- `page_counter_try_charge` 返回 false 时，调用方把返回值换成 `-ENOMEM`，并调用 `hugetlb_event(h_cg, idx, HUGETLB_MAX)` 上报「哪种大页、触顶」，这是「拒绝事件」扩展点；失败节点 `counter` 在这里没有再用。
- 这里没有回收器，也没有软限处置：失败就直接向上返回，符合扩展点表里「不回收，直接失败」的缺省。
- 同一个函数通过 `rsvd` 参数处理使用和预留两套计数器，两套各自是独立的计数器树。

## 3. 检查：写错了谁来拦
<!-- src: mm/page_counter.c:54-64 -->
```c
void page_counter_cancel(struct page_counter *counter, unsigned long nr_pages)
{
	long new;

	new = atomic_long_sub_return(nr_pages, &counter->usage);
	/* More uncharges than charges? */
	if (WARN_ONCE(new < 0, "page_counter underflow: %ld nr_pages=%lu\n",
		      new, nr_pages)) {
		new = 0;
		atomic_long_set(&counter->usage, new);
	}
```
<!-- src: mm/page_counter.c:214-217 -->
```c
usage = page_counter_read(counter);

if (usage > nr_pages)
	return -EBUSY;
```
读法：
- `page_counter_cancel` 是退回和归还都要经过的单级入口；`WARN_ONCE(new < 0, ...)` 在「归还多于记账」时报警，并把 `usage` 夹回 0。它发现的是 R5 的成对违例，但只告警，不阻止调用。
- 第二块在 `page_counter_set_max`（`mm/page_counter.c:197`）里：新限额 `nr_pages` 小于当前 `usage` 时返回 `-EBUSY`，不写入，这是 R10 里「拒绝调整」这一种做法。
- R1「先记账再使用」没有机制强制：`page_counter_try_charge` 的返回值能不能被调用方忽略，编译器不管，这一条只靠约定。
- R13「软限不大于硬限」也没有检查：第 2 节里 `high` 与 `max` 是互相独立的字段，页面里看不到任何比较。

## 4. 对照规格卡
| 卡里的元素 | 这个例子里的位置 |
|---|---|
| 固定流程：从叶到根逐级试记 | `mm/page_counter.c:126` 的 `for (c = counter; c; c = c->parent)` 与 `:142` 的 `atomic_long_add_return` |
| 固定流程：越限即退 | `mm/page_counter.c:143-144` 的 `atomic_long_sub`，`:167-169` 的 `failed:` 循环 |
| 固定流程：对称归还 | `mm/page_counter.c:179` 的 `page_counter_uncharge` |
| 扩展点：树结构与各级限额 | `include/linux/page_counter.h:39-43` 的 `parent`、`max` 等字段 |
| 扩展点：拒绝事件 | `mm/hugetlb_cgroup.c:276` 的 `hugetlb_event(h_cg, idx, HUGETLB_MAX)` |
| R3 失败不留残余 | `mm/page_counter.c:144` 与 `:167-169` |
| R4 指出哪一级 | `mm/page_counter.c:152` 的 `*fail = c` |
| R10 调低限额 | `mm/page_counter.c:216-217` 的 `-EBUSY` |
