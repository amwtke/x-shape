# S11 校验后原子提交：源码走读

> 规格卡：[S11 校验后原子提交](../S11-validate-then-commit.md)｜源码：Linux 7.0｜实例：进程凭证 `prepare_creds`、`commit_creds`、`abort_creds`，实现者是 `__sys_setgid`
> 下面的代码块逐字摘自所标位置，只统一去掉了缩进；块与块之间跳过的行没有贴出来。

<!-- gen:what:begin -->
## 这个构形是什么

新状态先在一份副本上完整准备好，所有检查通过后一次性替换生效；任何一项不过就丢掉副本，原状态一点没动。

- **生活里**：改合同：先出修订稿，各项都审过了一次签字生效；没审过就作废，旧合同照旧。
- **业务里**：批量改价、整套配置变更、购物车结算：全部校验通过才落库，不出现只改了一半的状态。
- **属于**：[X06 先验后提交](../X06-prepare-then-commit.md)，先在一边准备好、全部检查通过，再一次性生效。同一个构形下的其它变体：[S10 三段式协商](../S10-three-phase-negotiation.md)。
- **下面三节怎么读**：第 1 节看框架固定了什么流程；第 2 节看一个真实的实现者只写了哪些代码；第 3 节看写错的时候由谁拦下，这决定了哪些规则可以交给机器检查。
<!-- gen:what:end -->

## 这个例子讲什么
凭证这一族是卡里最短的实例：`kernel/cred.c` 提供「复制」「提交」「放弃」三个入口，调用方在副本上改字段、自己做校验，再选提交或放弃。这里它和 DRM 不同，没有一个替调用方走完全程的 `check_only` 函数，三步的先后顺序由调用方的控制流写出来，引擎一侧只保证每一步的语义。实现者选 `kernel/sys.c` 的 `__sys_setgid`，读完能看到复制、修改、校验、提交、放弃各在哪一行，以及提交永不失败这一条靠什么保证。

## 1. 框架这边：固定的流程
<!-- src: kernel/cred.c:179-192 -->
```c
struct cred *prepare_creds(void)
{
	struct task_struct *task = current;
	const struct cred *old;
	struct cred *new;

	new = kmem_cache_alloc(cred_jar, GFP_KERNEL);
	if (!new)
		return NULL;

	kdebug("prepare_creds() alloc %p", new);

	old = task->cred;
	memcpy(new, old, sizeof(struct cred));
```
<!-- src: kernel/cred.c:376-377 -->
```c
BUG_ON(task->cred != old);
BUG_ON(atomic_long_read(&new->usage) < 1);
```
<!-- src: kernel/cred.c:415-416 -->
```c
rcu_assign_pointer(task->real_cred, new);
rcu_assign_pointer(task->cred, new);
```
<!-- src: kernel/cred.c:435-437 -->
```c
/* release the old obj and subj refs both */
put_cred_many(old, 2);
return 0;
```
<!-- src: kernel/cred.c:448-455 -->
```c
void abort_creds(struct cred *new)
{
	kdebug("abort_creds(%p{%ld})", new,
	       atomic_long_read(&new->usage));

	BUG_ON(atomic_long_read(&new->usage) < 1);
	put_cred(new);
}
```
读法：
- `prepare_creds` 用 `kmem_cache_alloc` 分配新对象，再 `memcpy(new, old, ...)` 复制当前凭证：之后调用方只改这份副本，生效中的 `task->cred` 不被碰（固定流程第 1 步）。
- `commit_creds` 里 `rcu_assign_pointer` 两行把副本发布成 `real_cred` 和 `cred`，是用指针发布完成的切换，读者拿到的是整份旧凭证或整份新凭证（固定流程第 6 步，R4）。
- 切换之后才是通知：`kernel/cred.c:427` 的 `proc_id_connector` 在发布指针之后调用（固定流程第 7 步，R5）；旧凭证的两份引用由 `put_cred_many(old, 2)` 在最后放掉（R8，由引用计数保证）。
- `commit_creds` 的最后一行是 `return 0`，函数体里没有别的失败返回，所以提交点之后不会失败（R3）。
- `abort_creds` 只做 `put_cred(new)`，丢弃副本，不需要任何撤销动作（固定流程第 8 步，R6）。

## 2. 业务这边：一个实现者写了什么
<!-- src: kernel/sys.c:487-508 -->
```c
kgid = make_kgid(ns, gid);
if (!gid_valid(kgid))
	return -EINVAL;

new = prepare_creds();
if (!new)
	return -ENOMEM;
old = current_cred();

retval = -EPERM;
if (ns_capable_setid(old->user_ns, CAP_SETGID))
	new->gid = new->egid = new->sgid = new->fsgid = kgid;
else if (gid_eq(kgid, old->gid) || gid_eq(kgid, old->sgid))
	new->egid = new->fsgid = kgid;
else
	goto error;

retval = security_task_fix_setgid(new, old, LSM_SETID_ID);
if (retval < 0)
	goto error;

return commit_creds(new);
```
<!-- src: kernel/sys.c:510-512 -->
```c
error:
	abort_creds(new);
	return retval;
```
读法：
- `new = prepare_creds()` 是「复制」扩展点的调用：拿到副本，失败只可能是 `-ENOMEM`，此时还没有碰任何东西。
- `new->gid = new->egid = ...` 和 `new->egid = new->fsgid = kgid` 是「修改」，写的都是 `new`，`old` 只读。
- 两处检查合起来是「校验」：权限（`ns_capable_setid`、`gid_eq`）和 `security_task_fix_setgid(new, old, ...)`。它们读 `old` 和 `new`，失败都走 `goto error`，没有外部可见的效果（R1）。
- 校验之前的 `make_kgid`、`gid_valid` 在复制之前先挡掉非法参数，不必拿副本。
- `return commit_creds(new);` 是提交，成功路径只有这一个出口；`error:` 标签下的 `abort_creds(new)` 是放弃，所有失败都汇到这里。
- 这个函数里没有「提交后通知」，通知在 `commit_creds` 里（第 1 节）；也没有单独的销毁调用，副本交给了 `commit_creds` 或 `abort_creds`。

## 3. 检查：写错了谁来拦
<!-- src: include/linux/sched.h:1149 -->
```c
const struct cred __rcu		*real_cred;
```
<!-- src: include/linux/cred.h:282-285 -->
```c
DEFINE_CLASS(prepare_creds,
	      struct cred *,
	      if (_T) put_cred(_T),
	      prepare_creds(), void)
```
<!-- src: drivers/gpu/drm/drm_atomic.c:371-372 -->
```c
WARN_ON(!state->acquire_ctx);
drm_WARN_ON(state->dev, state->checked);
```
读法：
- `real_cred` 带 `__rcu` 标注，直接赋值而不经 `rcu_assign_pointer` 会被 sparse 报告，挡住的是「绕开原子发布」的写法（R4）。
- `DEFINE_CLASS(prepare_creds, ...)` 让用 `CLASS(prepare_creds, ...)` 声明的变量离开作用域时自动 `put_cred`，挡住的是成功与放弃两条路径漏掉销毁（R6）；`__sys_setgid` 本身没有使用它，是手写 `abort_creds`。
- `commit_creds` 开头的两条 `BUG_ON`（第 1 节）是运行期检查：当前凭证没被换过、副本引用计数不为零，违反时直接崩溃。
- DRM 的 `drivers/gpu/drm/drm_atomic.c:372` 在每次往事务里取对象时 `drm_WARN_ON(state->dev, state->checked)`，校验完成后再加对象会告警（R7）；这是 DRM 一侧的强制，凭证这一族没有对应的检查。
- 「校验阶段不得有外部可见的效果」（R1）在凭证这里没有机器检查，只靠约定；`security_task_fix_setgid` 是否有副作用，调用方看不出来。

## 4. 对照规格卡
| 卡里的元素 | 这个例子里的位置 |
|---|---|
| 固定流程 1：开始，取得副本 | `kernel/cred.c:179` 的 `prepare_creds`，`:192` 的 `memcpy` |
| 固定流程 2：整体校验 | `kernel/sys.c:497-506` 的权限判断与 `security_task_fix_setgid`，由调用方写 |
| 固定流程 6：切换 | `kernel/cred.c:415-416` 的 `rcu_assign_pointer` |
| 固定流程 7：提交后通知、旧状态释放 | `kernel/cred.c:427` 的 `proc_id_connector`，`:436` 的 `put_cred_many` |
| 固定流程 8：放弃只丢副本 | `kernel/cred.c:448` 的 `abort_creds`，`kernel/sys.c:510-512` 的 `error:` |
| 扩展点：复制、修改 | `kernel/sys.c:491` 的 `prepare_creds`；`kernel/sys.c:498` 的 `new->gid` 赋值 |
| R3：提交不失败 | `kernel/cred.c:437` 的 `return 0;` |
| R4：对读者一步切换 | `include/linux/sched.h:1149` 的 `__rcu` |
| R6：放弃路径到达销毁点 | `include/linux/cred.h:282-285` 的 `DEFINE_CLASS(prepare_creds, ...)` |
| R7：校验后不得再加对象 | `drivers/gpu/drm/drm_atomic.c:372` 的 `drm_WARN_ON`（DRM） |
| 骨架 3、R2：只校验模式 | 凭证这一族没有；见第 5 节 DRM |

## 5. 再看一处
DRM 的原子提交把「只校验」做成了引擎里的一个分支。
<!-- src: drivers/gpu/drm/drm_atomic_uapi.c:1713-1719 -->
```c
if (arg->flags & DRM_MODE_ATOMIC_TEST_ONLY) {
	ret = drm_atomic_check_only(state);
} else if (arg->flags & DRM_MODE_ATOMIC_NONBLOCK) {
	ret = drm_atomic_nonblocking_commit(state);
} else {
	ret = drm_atomic_commit(state);
}
```
相同的是都先在副本上改、再整体校验、通过才提交；不同的是 DRM 由引擎的 `drm_atomic_check_only` 统一校验，另外两个分支在 `drivers/gpu/drm/drm_atomic.c:1769` 的 `drm_atomic_commit` 里也会先调它，而凭证的校验是调用方自己写的代码。
