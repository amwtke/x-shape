# S16 关闸排空：源码走读

> 规格卡：[S16 关闸排空](../S16-gate-and-drain.md)｜源码：Linux 7.0｜实例：USB 请求（URB）的 `usb_kill_urb`
> 下面的代码块逐字摘自所标位置，只统一去掉了缩进；块与块之间跳过的行没有贴出来。

<!-- gen:what:begin -->
## 这个构形是什么

要改一个正在被使用的东西：先关闸不让新的进来，等已经进来的全部做完，再改，改完开闸。

- **生活里**：修路：先封路口，等路上的车都开出去，施工，完工后放行。
- **业务里**：发版前先摘流量、等在途请求结束；日终切账期间暂停入账；改配置时先暂停消费。
- **属于**：[X10 发布与下线](../X10-publish-and-retire.md)，建好了才露面；下线先摘牌、等用完、再拆。同一个构形下的其它变体：[S15 两段式生命周期](../S15-two-phase-lifecycle.md)、[S55 协作式停止](../S55-cooperative-stop.md)。
- **下面三节怎么读**：第 1 节看框架固定了什么流程；第 2 节看一个真实的实现者只写了哪些代码；第 3 节看写错的时候由谁拦下，这决定了哪些规则可以交给机器检查。
<!-- gen:what:end -->

## 这个例子讲什么
选的是 USB 核心里取消一个在途请求的流程：`usb_kill_urb` 先把 `urb->reject` 加一关闸，再请主控器取消，最后等 `urb->use_count` 归零，排空后开闸。提交端在 `usb_hcd_link_urb_to_ep` 检查闸门，完成端在归还 URB 时唤醒等待者。实现者选 `drivers/usb/misc/appledisplay.c`：它的完成回调会重新提交 URB，断开时先 `usb_kill_urb` 再释放。

## 1. 框架这边：固定的流程
<!-- src: drivers/usb/core/urb.c:703-720 -->
```c
void usb_kill_urb(struct urb *urb)
{
	might_sleep();
	if (!(urb && urb->dev && urb->ep))
		return;
	atomic_inc(&urb->reject);
	/*
	 * Order the write of urb->reject above before the read
	 * of urb->use_count below.  Pairs with the barriers in
	 * __usb_hcd_giveback_urb() and usb_hcd_submit_urb().
	 */
	smp_mb__after_atomic();

	usb_hcd_unlink_urb(urb, -ENOENT);
	wait_event(usb_kill_urb_queue, atomic_read(&urb->use_count) == 0);

	atomic_dec(&urb->reject);
}
```
<!-- src: drivers/usb/core/hcd.c:1132-1136 -->
```c
/* Check that the URB isn't being killed */
if (unlikely(atomic_read(&urb->reject))) {
	rc = -EPERM;
	goto done;
}
```
<!-- src: drivers/usb/core/hcd.c:1661-1670 -->
```c
atomic_dec(&urb->use_count);
/*
 * Order the write of urb->use_count above before the read
 * of urb->reject below.  Pairs with the memory barriers in
 * usb_kill_urb() and usb_poison_urb().
 */
smp_mb__after_atomic();

if (unlikely(atomic_read(&urb->reject)))
	wake_up(&usb_kill_urb_queue);
```
读法：
- `atomic_inc(&urb->reject)` 是关闸；`atomic_dec(&urb->reject)` 是对称的开闸，中间夹着取消与排空（卡里的骨架：关闸、排空、改动、开闸）。
- `usb_hcd_unlink_urb(urb, -ENOENT)` 请主控器取消在途请求，随后 `wait_event` 等 `use_count` 变成 0，这是排空；条件里没有时限。
- 提交端的进入检查在 `usb_hcd_link_urb_to_ep`：`urb->reject` 非零就返回 `-EPERM`，调用者必须处理这个失败（R1：进入是可失败的「尝试进入」）。
- 完成端 `atomic_dec(&urb->use_count)` 之后，只在 `urb->reject` 非零时 `wake_up(&usb_kill_urb_queue)`，没人在关闸时不付唤醒的成本。
- 两侧各有一道 `smp_mb__after_atomic()`，注释说明它们成对：关闸端先写 `reject` 再读 `use_count`，完成端先写 `use_count` 再读 `reject`，所以不会出现双方都没看到对方的情况（R5：先关闸再排空，次序不能乱）。

## 2. 业务这边：一个实现者写了什么
<!-- src: drivers/usb/misc/appledisplay.c:124-128 -->
```c
retval = usb_submit_urb(pdata->urb, GFP_ATOMIC);
if (retval) {
	dev_err(dev, "%s - usb_submit_urb failed with result %d\n",
		__func__, retval);
}
```
<!-- src: drivers/usb/misc/appledisplay.c:332-338 -->
```c
if (pdata) {
	usb_kill_urb(pdata->urb);
	cancel_delayed_work_sync(&pdata->work);
	backlight_device_unregister(pdata->bd);
	usb_free_coherent(pdata->udev, ACD_URB_BUFFER_LEN,
		pdata->urbdata, pdata->urb->transfer_dma);
	usb_free_urb(pdata->urb);
```
读法：
- `appledisplay_complete` 末尾的 `usb_submit_urb(pdata->urb, GFP_ATOMIC)` 是这个驱动的「进入」：完成回调里把同一个 URB 再提交一次。闸门关着时，这次提交会撞上第 1 节第二块的检查（`drivers/usb/core/hcd.c:1133` 的 `atomic_read(&urb->reject)`），拿到 `-EPERM`；驱动在这里只打一条日志，不再重试，循环就此停住。
- `appledisplay_disconnect` 里 `usb_kill_urb(pdata->urb)` 排在 `usb_free_urb(pdata->urb)` 之前，先关闸排空再改（释放）对象，这就是 R5 的顺序。
- 驱动没有自己写 `reject` 或 `use_count`，闸门的计数和等待全在 `usb_kill_urb` 里；驱动只负责选对时机调用，并且选对调用上下文（`drivers/usb/core/urb.c:696-698` 的注释写明调用者必须能 `schedule()`，不能在中断上下文或持有自旋锁时调用，R3）。

## 3. 检查：写错了谁来拦
<!-- src: drivers/usb/core/urb.c:941-947 -->
```c
int usb_wait_anchor_empty_timeout(struct usb_anchor *anchor,
				  unsigned int timeout)
{
	return wait_event_timeout(anchor->wait,
				  usb_anchor_check_wakeup(anchor),
				  msecs_to_jiffies(timeout));
}
```
读法：
- 进入端的失败是运行期强制：关闸后再提交，`drivers/usb/core/hcd.c:1133` 的 `atomic_read(&urb->reject)` 为真，`usb_hcd_link_urb_to_ep` 返回 `-EPERM`，提交被拒绝，不会进到主控器。
- `drivers/usb/core/urb.c:705` 的 `might_sleep()` 是对 `usb_kill_urb` 误用的运行期提示：在不能睡眠的上下文里调用，会因为 `wait_event` 要睡眠而被报出（R3 的一部分；自己等自己的死锁没有专门检查）。
- `usb_kill_urb` 里的 `wait_event` 没有超时，这里没有 R6 要求的时限；同文件的 `usb_wait_anchor_empty_timeout` 是带超时的另一种排空，调用者自己选用，只靠约定。
- 开闸与关闸成对（R2）在 `usb_kill_urb` 里靠同一函数内先 `atomic_inc` 后 `atomic_dec` 保证，没有对多开一次的检查；进入与退出成对（R9）同样只靠约定。

## 4. 对照规格卡
| 卡里的元素 | 这个例子里的位置 |
|---|---|
| 固定流程：关闸 | `drivers/usb/core/urb.c:708` 的 `atomic_inc(&urb->reject)` |
| 固定流程：排空 | `drivers/usb/core/urb.c:717` 的 `wait_event` 等 `use_count` 为零 |
| 固定流程：开闸 | `drivers/usb/core/urb.c:719` 的 `atomic_dec(&urb->reject)` |
| 扩展点：进入点 | `drivers/usb/core/hcd.c:1126` 的 `usb_hcd_link_urb_to_ep`，其中 `drivers/usb/core/hcd.c:1133` 的 `reject` 是检查点；`drivers/usb/misc/appledisplay.c:124` 的 `usb_submit_urb` |
| 扩展点：改动（释放对象） | `drivers/usb/misc/appledisplay.c:338` 的 `usb_free_urb`，排在 `:333` 的 `usb_kill_urb` 之后 |
| R1 尝试进入且处理失败 | `drivers/usb/core/hcd.c:1134` 返回 `-EPERM`；C 侧没有 `__must_check`，仅约定 |
| R5 先关闸再等再改 | `drivers/usb/core/urb.c:708` 的 `atomic_inc` 到 `:717` 的 `wait_event`；`drivers/usb/misc/appledisplay.c:333` 的 `usb_kill_urb` 到 `:338` 的 `usb_free_urb` |
| R6 排空有时限 | `drivers/usb/core/urb.c:717` 的 `wait_event` 无时限；`:941` 的 `usb_wait_anchor_empty_timeout` 带时限 |
| R4 分层的门禁 | `block/blk-mq.c` 的 freeze 与 quiesce 两套 API，见第 5 节 |

## 5. 再看一处：块设备队列的 freeze
<!-- src: block/blk-core.c:304-326 -->
```c
int blk_queue_enter(struct request_queue *q, blk_mq_req_flags_t flags)
{
	const bool pm = flags & BLK_MQ_REQ_PM;

	while (!blk_try_enter_queue(q, pm)) {
		if (flags & BLK_MQ_REQ_NOWAIT)
			return -EAGAIN;

		/*
		 * read pair of barrier in blk_freeze_queue_start(), we need to
		 * order reading __PERCPU_REF_DEAD flag of .q_usage_counter and
		 * reading .mq_freeze_depth or queue dying flag, otherwise the
		 * following wait may never return if the two reads are
		 * reordered.
		 */
		smp_rmb();
		wait_event(q->mq_freeze_wq,
			   (!q->mq_freeze_depth &&
			    blk_pm_resume_queue(pm, q)) ||
			   blk_queue_dying(q));
		if (blk_queue_dying(q))
			return -ENODEV;
	}
```
<!-- src: block/blk-mq.c:163-180 -->
```c
bool __blk_freeze_queue_start(struct request_queue *q,
			      struct task_struct *owner)
{
	bool freeze;

	mutex_lock(&q->mq_freeze_lock);
	freeze = blk_freeze_set_owner(q, owner);
	if (++q->mq_freeze_depth == 1) {
		percpu_ref_kill(&q->q_usage_counter);
		mutex_unlock(&q->mq_freeze_lock);
		if (queue_is_mq(q))
			blk_mq_run_hw_queues(q, false);
	} else {
		mutex_unlock(&q->mq_freeze_lock);
	}

	return freeze;
}
```
<!-- src: block/blk-mq.c:204-208 -->
```c
void blk_mq_freeze_queue_nomemsave(struct request_queue *q)
{
	blk_freeze_queue_start(q);
	blk_mq_freeze_queue_wait(q);
}
```
<!-- src: block/blk-mq.c:211-225 -->
```c
bool __blk_mq_unfreeze_queue(struct request_queue *q, bool force_atomic)
{
	bool unfreeze;

	mutex_lock(&q->mq_freeze_lock);
	if (force_atomic)
		q->q_usage_counter.data->force_atomic = true;
	q->mq_freeze_depth--;
	WARN_ON_ONCE(q->mq_freeze_depth < 0);
	if (!q->mq_freeze_depth) {
		percpu_ref_resurrect(&q->q_usage_counter);
		wake_up_all(&q->mq_freeze_wq);
	}
	unfreeze = blk_unfreeze_check_owner(q);
	mutex_unlock(&q->mq_freeze_lock);
```
读法：
- `blk_queue_enter` 是进入点：`blk_try_enter_queue` 失败且调用者要求 `BLK_MQ_REQ_NOWAIT` 就直接返回 `-EAGAIN`；否则 `wait_event` 等到不在冻结期（`!q->mq_freeze_depth`）或队列已死（`blk_queue_dying`），后者返回 `-ENODEV`（R1：可失败的「尝试进入」，两种失败都要调用者处理）。
- `__blk_freeze_queue_start` 只在 `++q->mq_freeze_depth == 1` 时才真正 `percpu_ref_kill` 关闸，其余嵌套的调用只把计数加一，这就是 R2 的「关闸开闸成对、可嵌套」。
- `__blk_mq_unfreeze_queue` 对称地 `q->mq_freeze_depth--`，`WARN_ON_ONCE(q->mq_freeze_depth < 0)` 挡住比关闸更多次的开闸；深度回零才 `percpu_ref_resurrect` 真正开闸并 `wake_up_all`。
- `blk_mq_freeze_queue_nomemsave` 把「关闸」（`blk_freeze_queue_start`）与「排空」（`blk_mq_freeze_queue_wait`）顺序拼在一起，关闸必须先于排空开始（R5）。

freeze 与 quiesce 是两套不同层级的门禁：freeze 关的是「进入队列」这道门（上面的 `percpu_ref_kill`），并等已进入的全部退出；quiesce 只保证不再派发，注释写明它不阻止请求的 `end_io` 回调被调用（`block/blk-mq.c:294-297` 的注释：「this function does not prevent that the struct request end_io() callback function is invoked」）。两套各自有自己的深度计数与接口名字（`block/blk-mq.c:163` 的 `__blk_freeze_queue_start` 与 `:261` 的 `blk_mq_quiesce_queue_nowait`），调用者必须按需要挡住的范围选对那一套，选错不会被机器检查出来（R4）。
