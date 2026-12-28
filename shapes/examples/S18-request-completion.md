# S18 请求对象与完成回调：源码走读

> 规格卡：[S18 请求对象与完成回调](../S18-request-completion.md)｜源码：Linux 7.0｜实例：USB 核心的 URB 提交与同步外观
> 下面的代码块逐字摘自所标位置，只统一去掉了缩进；块与块之间跳过的行没有贴出来。

<!-- gen:what:begin -->
## 这个构形是什么

把一次请求包成一个对象交出去，对方做完后恰好回调一次，成功或失败都算。想同步等，就在外面包一层「提交并等待」。

- **生活里**：餐厅点单：单子交给后厨，做好了叫号，一张单只叫一次。
- **业务里**：调第三方支付后等异步通知；提交导出任务后凭任务号查结果；发消息后等确认。
- **属于**：[X11 异步与延后](../X11-async-and-deferred.md)，现在不做完，记下来，由固定的地方在固定的时机做。同一个构形下的其它变体：[S19 边界兑现](../S19-settle-at-boundary.md)、[S21 事件位与单消费者](../S21-event-bits-single-consumer.md)、[S57 按时刻表触发](../S57-schedule-trigger.md)。
- **下面三节怎么读**：第 1 节看框架固定了什么流程；第 2 节看一个真实的实现者只写了哪些代码；第 3 节看写错的时候由谁拦下，这决定了哪些规则可以交给机器检查。
<!-- gen:what:end -->

## 这个例子讲什么
请求对象是 `struct urb`，提交入口是 `drivers/usb/core/urb.c` 的 `usb_submit_urb`，完成出口是 `drivers/usb/core/hcd.c` 的 `__usb_hcd_giveback_urb`。实现者填的是 `complete` 和 `context` 两个字段，这一页用 `drivers/usb/core/message.c` 里 USB 核心自己的同步外观 `usb_start_wait_urb` 做实现者。读完能看到提交前的固定检查、提交失败不调回调、完成的单一出口、同步等待的写法，以及取消和重复提交各由谁挡住。

## 1. 框架这边：固定的流程
提交入口先做固定检查：
<!-- src: drivers/usb/core/urb.c:376-385 -->
```c
if (!urb || !urb->complete)
	return -EINVAL;
if (urb->hcpriv) {
	WARN_ONCE(1, "URB %p submitted while active\n", urb);
	return -EBUSY;
}

dev = urb->dev;
if ((!dev) || (dev->state < USB_STATE_UNAUTHENTICATED))
	return -ENODEV;
```
交给主机控制器之后，出错路径把请求恢复原状：
<!-- src: drivers/usb/core/hcd.c:1520-1525 -->
```c
/* increment urb's reference count as part of giving it to the HCD
 * (which will control it).  HCD guarantees that it either returns
 * an error or calls giveback(), but not both.
 */
usb_get_urb(urb);
atomic_inc(&urb->use_count);
```
<!-- src: drivers/usb/core/hcd.c:1548-1552 -->
```c
if (unlikely(status)) {
	usbmon_urb_submit_error(&hcd->self, urb, status);
	urb->hcpriv = NULL;
	INIT_LIST_HEAD(&urb->urb_list);
	atomic_dec(&urb->use_count);
```
完成路径的出口：
<!-- src: drivers/usb/core/hcd.c:1649-1657 -->
```c
/* pass ownership to the completion handler */
urb->status = status;
/*
 * This function can be called in task context inside another remote
 * coverage collection section, but kcov doesn't support that kind of
 * recursion yet. Only collect coverage in softirq context for now.
 */
kcov_remote_start_usb_softirq((u64)urb->dev->bus->busnum);
urb->complete(urb);
```
读法：
- `!urb->complete` 返回 `-EINVAL`，`urb->hcpriv` 非空返回 `-EBUSY`，`dev->state` 不对返回 `-ENODEV`，这些检查都在交给下层之前，同步返回错误，回调不会被调用（固定流程第 2 步，R2）。
- `usb_get_urb` 和 `atomic_inc(&urb->use_count)` 把对象标为在途，归引擎；注释写明 HCD 要么返回错误要么调 `giveback()`，二者不会同时发生（R2）。
- 出错分支里 `urb->hcpriv = NULL` 和 `atomic_dec(&urb->use_count)` 撤销在途标记，所以提交失败后对象可以再提交。
- `__usb_hcd_giveback_urb` 里先写 `urb->status`，注释称「pass ownership to the completion handler」，再调 `urb->complete(urb)`，这是函数里唯一的一处调用，出错、取消、超时都经过这里（固定流程第 4 步，R1，函数起点在 `drivers/usb/core/hcd.c:1630` 的 `__usb_hcd_giveback_urb`）。

## 2. 业务这边：一个实现者写了什么
请求对象里的两个扩展点字段：
<!-- src: include/linux/usb.h:1663-1664 -->
```c
void *context;			/* (in) context for completion */
usb_complete_t complete;	/* (in) completion routine */
```
同步外观 `usb_start_wait_urb` 的回调与提交：
<!-- src: drivers/usb/core/message.c:35-41 -->
```c
static void usb_api_blocking_completion(struct urb *urb)
{
	struct api_context *ctx = urb->context;

	ctx->status = urb->status;
	complete(&ctx->done);
}
```
<!-- src: drivers/usb/core/message.c:59-64 -->
```c
init_completion(&ctx.done);
urb->context = &ctx;
urb->actual_length = 0;
retval = usb_submit_urb(urb, GFP_NOIO);
if (unlikely(retval))
	goto out;
```
<!-- src: drivers/usb/core/message.c:69-80 -->
```c
if (killable)
	rc = wait_for_completion_killable_timeout(&ctx.done, expire);
else
	rc = wait_for_completion_timeout(&ctx.done, expire);
if (rc <= 0) {
	usb_kill_urb(urb);
	if (ctx.status != -ENOENT)
		retval = ctx.status;
	else if (rc == 0)
		retval = -ETIMEDOUT;
	else
		retval = rc;
```
<!-- src: drivers/usb/core/message.c:89-96 -->
```c
	} else
		retval = ctx.status;
out:
	if (actual_length)
		*actual_length = urb->actual_length;

	usb_free_urb(urb);
	return retval;
```
读法：
- `urb->context = &ctx` 把栈上的一次性完成信号塞进回调上下文，`context` 字段的注释标明是 `(in)`，由提交者填（扩展点「回调上下文」）。
- 回调 `usb_api_blocking_completion` 只写 `ctx->status` 并 `complete(&ctx->done)`，不做别的事，没有睡眠操作（完成回调的上下文约束，R4）。
- 提交失败直接 `goto out`，不进入等待，因为回调不会来（R2）。
- 等待超时（`rc <= 0`）时先调 `usb_kill_urb(urb)`，再根据 `ctx.status` 判断返回 `-ETIMEDOUT` 还是别的错误，这是取消后回调仍送达一次的用法（R7，固定流程第 6、7 步）。
- `out:` 之后才 `usb_free_urb(urb)`：回调返回、等待结束之后，对象才归还给提交者处理（固定流程第 5 步）。
- 同步外观由引擎提供：`usb_start_wait_urb` 前面是 `static`（`drivers/usb/core/message.c:51`），对外只有 `usb_control_msg` 一类入口（R6）。

## 3. 检查：写错了谁来拦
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
<!-- src: block/bio.c:381-388 -->
```c
void bio_chain(struct bio *bio, struct bio *parent)
{
	BUG_ON(bio->bi_private || bio->bi_end_io);

	bio->bi_private = parent;
	bio->bi_end_io	= bio_chain_endio;
	bio_inc_remaining(parent);
}
```
<!-- src: crypto/crypto_engine.c:55-56 -->
```c
lockdep_assert_in_softirq();
crypto_request_complete(req, err);
```
读法：
- 重复提交由第 1 节的 `WARN_ONCE(1, "URB %p submitted while active\n", urb)` 挡住：`urb->hcpriv` 非空就告警并返回 `-EBUSY`；这是运行期检查，不能阻止提交者在途期间改字段（R3）。
- `usb_kill_urb` 先 `atomic_inc(&urb->reject)` 置拒绝标志，再 `usb_hcd_unlink_urb`，再 `wait_event` 等 `use_count` 归零，返回时回调已经结束；入口的 `might_sleep()` 在中断上下文调用时会告警（R7）。
- `bio_chain` 里 `BUG_ON(bio->bi_private || bio->bi_end_io)` 挡住「子请求自己设了完成回调」，挂接后子 bio 的 `bi_end_io` 被引擎换成 `bio_chain_endio`（R8）。
- `lockdep_assert_in_softirq()` 在 crypto 引擎的完成入口断言上下文，写错上下文时由 lockdep 报告（R4）；USB 的「不得睡眠」只在文档里写明，见 `Documentation/driver-api/usb/URB.rst:231`，这一条只靠约定。
- 「提交成功则回调一定会来」只有 `Documentation/driver-api/usb/URB.rst` 的说明，代码里没有对应检查，这一条只靠约定（R2）。

## 4. 对照规格卡
| 卡里的元素 | 这个例子里的位置 |
|---|---|
| 固定流程：提交入口的固定检查 | `drivers/usb/core/urb.c:376-385` 的 `urb->complete`、`urb->hcpriv` 检查 |
| 固定流程：标记在途，交给下层 | `drivers/usb/core/hcd.c:1515` 的 `usb_hcd_submit_urb`，`:1524-1525` 的 `usb_get_urb`、`use_count` |
| 固定流程：单一完成出口 | `drivers/usb/core/hcd.c:1630` 的 `__usb_hcd_giveback_urb`，`:1657` 的 `urb->complete(urb)` |
| 固定流程：同步外观 | `drivers/usb/core/message.c:51` 的 `usb_start_wait_urb` |
| 固定流程：同步取消 | `drivers/usb/core/urb.c:703` 的 `usb_kill_urb` |
| 固定流程：子请求汇总 | `block/bio.c:381` 的 `bio_chain` |
| 扩展点：完成回调与回调上下文 | `include/linux/usb.h:1663-1664` 的 `context`、`complete` |
| R2 提交错误则无回调 | `drivers/usb/core/urb.c:376-377` 的 `urb->complete` 检查，`drivers/usb/core/message.c:62` 的 `usb_submit_urb` 后 `goto out` |
| R3 在途不得重复提交 | `drivers/usb/core/urb.c:378-381` 的 `WARN_ONCE` |
| R4 回调上下文 | `crypto/crypto_engine.c:55` 的 `lockdep_assert_in_softirq`；USB 仅约定 |
| R8 子请求不得自设回调 | `block/bio.c:383` 的 `BUG_ON` |
