# S13 乐观重试环：源码走读

> 规格卡：[S13 乐观重试环](../S13-optimistic-retry.md)｜源码：Linux 7.0｜实例：DRM 的 modeset 加锁协议
> 下面的代码块逐字摘自所标位置，只统一去掉了缩进；块与块之间跳过的行没有贴出来。

<!-- gen:what:begin -->
## 这个构形是什么

先不加锁直接做，做完再检查这期间有没有被别人动过；动过就整段重做。重做的循环由框架持有。

- **生活里**：抢最后一张票：资料填完提交时发现已经被别人买走，刷新重来。
- **业务里**：带版本号的更新（库存、余额、协同编辑的文档）：提交时版本对不上，就重读、重算、再提交。
- **属于**：[X07 重试与升级](../X07-retry-and-escalate.md)，失败或冲突之后，由框架决定再试几次、换什么手段。同一个构形下的其它变体：[S44 退避重试](../S44-backoff-retry.md)、[S12 升级阶梯](../S12-escalation-ladder.md)、[S45 熔断与回退](../S45-circuit-breaker.md)、[S46 死信转存](../S46-dead-letter.md)。
- **下面三节怎么读**：第 1 节看框架固定了什么流程；第 2 节看一个真实的实现者只写了哪些代码；第 3 节看写错的时候由谁拦下，这决定了哪些规则可以交给机器检查。
<!-- gen:what:end -->

## 这个例子讲什么
选的是 DRM 子系统的 `DRM_MODESET_LOCK_ALL_BEGIN` 与 `DRM_MODESET_LOCK_ALL_END` 这一对宏。引擎把「取锁、遇死锁就退避、回到开头重来」封进两个宏里，业务代码只写夹在中间的循环体。读完能看到宏本体、`drm_crtc.c` 里一个真实的循环体，以及退避函数里挡住误用的告警。

## 1. 框架这边：固定的流程
<!-- src: include/drm/drm_modeset_lock.h:175-182 -->
```c
#define DRM_MODESET_LOCK_ALL_BEGIN(dev, ctx, flags, ret)		\
	if (!drm_drv_uses_atomic_modeset(dev))				\
		mutex_lock(&dev->mode_config.mutex);			\
	drm_modeset_acquire_init(&ctx, flags);				\
modeset_lock_retry:							\
	ret = drm_modeset_lock_all_ctx(dev, &ctx);			\
	if (ret)							\
		goto modeset_lock_fail;
```
<!-- src: include/drm/drm_modeset_lock.h:203-213 -->
```c
#define DRM_MODESET_LOCK_ALL_END(dev, ctx, ret)				\
modeset_lock_fail:							\
	if (ret == -EDEADLK) {						\
		ret = drm_modeset_backoff(&ctx);			\
		if (!ret)						\
			goto modeset_lock_retry;			\
	}								\
	drm_modeset_drop_locks(&ctx);					\
	drm_modeset_acquire_fini(&ctx);					\
	if (!drm_drv_uses_atomic_modeset(dev))				\
		mutex_unlock(&dev->mode_config.mutex);
```
读法：
- `modeset_lock_retry:` 是循环开头，对应固定流程第 1 步；`drm_modeset_lock_all_ctx` 取得的上下文就是凭据来源扩展点（R1：标签由宏提供，业务不手写）。
- `if (ret == -EDEADLK)` 是冲突判定：只认这一个保留的错误码，其它错误直接落到下面的放锁收尾（R3，固定流程第 5 步）。
- `drm_modeset_backoff(&ctx)` 是恢复动作，成功后 `goto modeset_lock_retry` 回到第 1 步（固定流程第 4 步）。
- 退避失败时 `ret` 带着失败值继续往下走，`drm_modeset_drop_locks` 与 `drm_modeset_acquire_fini` 收尾后原样返回给调用者。
- BEGIN 与 END 靠同一个 `ret` 变量和同名标签配合，所以宏的参数里都要传同一个 `ret`。

`drm_modeset_backoff` 就是 END 里那一句 `drm_modeset_backoff(&ctx)` 调的函数，摘在这里看恢复动作具体做了什么：
<!-- src: drivers/gpu/drm/drm_modeset_lock.c:348-361 -->
```c
int drm_modeset_backoff(struct drm_modeset_acquire_ctx *ctx)
{
	struct drm_modeset_lock *contended = ctx->contended;

	ctx->contended = NULL;
	ctx->stack_depot = 0;

	if (WARN_ON(!contended))
		return 0;

	drm_modeset_drop_locks(ctx);

	return modeset_lock(contended, ctx, ctx->interruptible, true);
}
```
读法（续）：
- `drm_modeset_drop_locks(ctx)` 放掉本轮已经拿到的全部锁，这是固定流程第 4 步「先放掉本轮取得的全部东西」的具体实现（R4）。
- 放完锁之后不是直接回到第 1 步重新竞争，而是 `modeset_lock(contended, ctx, ctx->interruptible, true)` 专门去等那把造成冲突的锁（最后一个参数 `true` 即 `slow`），这就是 R5 要求的「保证最终前进」：不会每次都从头competitively 抢锁。
- `ctx->contended = NULL` 先清空冲突记录，再去抢锁，避免下一轮重复读到这一次的冲突信息。

## 2. 业务这边：一个实现者写了什么
<!-- src: drivers/gpu/drm/drm_crtc.c:749-750 -->
```c
DRM_MODESET_LOCK_ALL_BEGIN(dev, ctx,
			   DRM_MODESET_ACQUIRE_INTERRUPTIBLE, ret);
```
<!-- src: drivers/gpu/drm/drm_crtc.c:904-910 -->
```c
/* In case we need to retry... */
connector_set = NULL;
fb = NULL;
mode = NULL;
num_connectors = 0;

DRM_MODESET_LOCK_ALL_END(dev, ctx, ret);
```
读法：
- 这是 `drivers/gpu/drm/drm_crtc.c` 里 `drm_mode_setcrtc` 一带的函数，循环体就是 749 行到 910 行之间的全部代码；业务一侧传入的只有 `dev`、`ctx`、`flags` 和 `ret`。
- `DRM_MODESET_ACQUIRE_INTERRUPTIBLE` 随 `flags` 进入 `drm_modeset_acquire_init`，决定退避时的等待能否被信号打断。
- 904 行的注释写明下面几行是为重试准备的：循环体里分配的 `connector_set`、`fb`、`mode` 在结尾释放后清成初始值，下一轮从干净状态开始（R4：放掉本轮取得的东西；R7：循环输入重做时仍在）。
- 910 行的 END 紧跟在这些清理之后，所以 `goto modeset_lock_retry` 跳回去时，局部变量已回到初值。

## 3. 检查：写错了谁来拦
<!-- src: drivers/gpu/drm/drm_modeset_lock.c:298-299 -->
```c
if (WARN_ON(ctx->contended))
	__drm_stack_depot_print(ctx->stack_depot);
```
<!-- src: drivers/gpu/drm/drm_modeset_lock.c:348-361 -->
```c
int drm_modeset_backoff(struct drm_modeset_acquire_ctx *ctx)
{
	struct drm_modeset_lock *contended = ctx->contended;

	ctx->contended = NULL;
	ctx->stack_depot = 0;

	if (WARN_ON(!contended))
		return 0;

	drm_modeset_drop_locks(ctx);

	return modeset_lock(contended, ctx, ctx->interruptible, true);
}
```
<!-- src: include/drm/drm_mode_config.h:263-266 -->
```c
 * This list is exhaustive. Specifically this hook is not allowed to
 * return -EINVAL (any invalid requests should be caught in
 * @atomic_check) or -EDEADLK (this function must not acquire
 * additional modeset locks).
```
读法：
- `modeset_lock` 入口的 `WARN_ON(ctx->contended)`（`drivers/gpu/drm/drm_modeset_lock.c:298`）挡住「撞上死锁后没退避就继续加锁」，即漏掉固定流程第 4 步（R4）。
- `drm_modeset_backoff` 里的 `WARN_ON(!contended)` 挡住相反的错误：没有冲突却调了退避。
- `drm_modeset_drop_locks(ctx)` 先放掉本轮全部的锁，再用最后一个参数 `true`（`slow`）只等冲突的那一把，这就是 R5 的「保证最终前进」。
- `drm_mode_config.h` 的注释规定 `atomic_commit` 不得返回 `-EDEADLK`，这是 R3 的保留错误码约定；这一条只靠注释，摘录里没有机器检查。
- 业务循环体在校验点之前不做不可逆动作（R2）这一条只靠约定，宏本身不检查。

固定流程第 2 步「循环体不产生外部可见效果」在内核里主要靠约定保证；睡眠类等待宏的入口处另有一个和这条规则相关的运行期检查：
<!-- src: include/linux/wait.h:333-351 -->
```c
/**
 * wait_event - sleep until a condition gets true
 * @wq_head: the waitqueue to wait on
 * @condition: a C expression for the event to wait for
 *
 * The process is put to sleep (TASK_UNINTERRUPTIBLE) until the
 * @condition evaluates to true. The @condition is checked each time
 * the waitqueue @wq_head is woken up.
 *
 * wake_up() has to be called after changing any variable that could
 * change the result of the wait condition.
 */
#define wait_event(wq_head, condition)						\
do {										\
	might_sleep();								\
	if (condition)								\
		break;								\
	__wait_event(wq_head, condition);					\
} while (0)
```
读法：
- `might_sleep()` 挡住的是「在不能睡眠的上下文里使用这个会反复求值条件、可能睡眠的宏」，对应 R2 卡面写的「睡眠宏入口有 `might_sleep()`」；它不检查循环体本身是否有不可逆副作用，只检查调用上下文允许睡眠。
- 注释里「The `@condition` is checked each time the waitqueue `@wq_head` is woken up」写明条件会被多次求值，这正是 R2 另一半「条件表达式会被多次求值」的出处；多次求值本身没有机器检查，写错了只能靠条件表达式本身无副作用来保证。

## 4. 对照规格卡
| 卡里的元素 | 这个例子里的位置 |
|---|---|
| 固定流程第 1 步：记下凭据、进入循环 | `include/drm/drm_modeset_lock.h:175-182` 的 `modeset_lock_retry:` |
| 固定流程第 3 步：校验点判冲突 | `include/drm/drm_modeset_lock.h:203-213` 的 `ret == -EDEADLK` |
| 固定流程第 4 步：放掉本轮、恢复、重来 | `drivers/gpu/drm/drm_modeset_lock.c:348-361` 的 `drm_modeset_backoff` |
| 扩展点：循环体 | `drivers/gpu/drm/drm_crtc.c:749` 的 `DRM_MODESET_LOCK_ALL_BEGIN` 到 `:910` 的 `DRM_MODESET_LOCK_ALL_END` 之间的代码 |
| R1 重试由引擎提供 | 两个宏提供标签与 `goto` |
| R3 保留错误码 | `include/drm/drm_mode_config.h:263-266` 禁止 `atomic_commit` 返回 `-EDEADLK`，只靠注释 |
| R4 重试前放掉全部 | `drivers/gpu/drm/drm_modeset_lock.c:358` 的 `drm_modeset_drop_locks`；`:298`、`:355` 的 `WARN_ON` |
| R5 保证最终前进 | `drivers/gpu/drm/drm_modeset_lock.c:360` 的 `modeset_lock` 以 `true` 加锁，只等冲突那把 |

## 5. 再看一处
<!-- src: fs/d_path.c:243-246 -->
```c
do {
	seq = read_seqbegin(&fs->seq);
	*root = fs->root;
} while (read_seqretry(&fs->seq, seq));
```
这是 `fs/d_path.c` 的 `get_fs_root_rcu`，凭据是序号：`read_seqbegin` 记下初值，`read_seqretry` 在校验点判冲突。和 DRM 相同的是循环体只做读取和拷贝，冲突时整体重做；不同的是这里的循环由调用者手写，没有宏封装，R1 在这里只靠约定。
