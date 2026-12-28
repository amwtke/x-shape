# S36 请求期限与超时处置：源码走读

> 规格卡：[S36 请求期限与超时处置](../S36-request-deadline.md)｜源码：Linux 7.0｜实例：块层 blk-mq 的请求超时（期限登记、到期扫描、`mq_ops->timeout` 回调），nvme 驱动是写回调的实现者
> 下面的代码块逐字摘自所标位置，只统一去掉了缩进；块与块之间跳过的行没有贴出来。

<!-- gen:what:begin -->
## 这个构形是什么

每个发出去的请求都带期限，由框架计时；到期时框架调实现者给的处置回调，回调只回答框架规定的几种结果（已经处理了、再等等、放弃）。超时和完成同时到，只认一个。

- **生活里**：外卖超过预计时间没到：平台自动催骑手，再晚就赔券，不用顾客自己盯着表。
- **业务里**：下单 30 分钟未支付自动取消；调第三方接口 3 秒没回，由统一的地方决定再等、重发还是放弃。
- **属于**：[X16 期限与心跳](../X16-deadlines-and-heartbeats.md)，迟迟不结束、迟迟没动静，由框架发现并处置。同一个构形下的其它变体：[S37 心跳与租约](../S37-heartbeat-lease.md)、[S56 代次隔离](../S56-generation-fencing.md)。
- **下面三节怎么读**：第 1 节看框架固定了什么流程；第 2 节看一个真实的实现者只写了哪些代码；第 3 节看写错的时候由谁拦下，这决定了哪些规则可以交给机器检查。
<!-- gen:what:end -->

## 这个例子讲什么
选的是块层 blk-mq 给每个 I/O 请求计时、到点调驱动回调的这一套。框架在请求发出时登记期限，到期时先看请求是不是还在途，再调驱动写的 `timeout` 函数，函数只能返回「已经处理了」或「再等等」两种结果。读完能看到：期限怎么登记、到期怎么只认一个、回调的返回值怎么被框架收尾，以及 nvme 驱动的回调具体写了什么。

## 1. 框架这边：固定的流程
先看请求发出时登记期限：
<!-- src: block/blk-timeout.c:137-143 -->
```c
if (!req->timeout)
	req->timeout = q->rq_timeout;

req->rq_flags &= ~RQF_TIMED_OUT;

expiry = jiffies + req->timeout;
WRITE_ONCE(req->deadline, expiry);
```
<!-- src: block/blk-mq.c:1384-1385 -->
```c
blk_add_timer(rq);
WRITE_ONCE(rq->state, MQ_RQ_IN_FLIGHT);
```
读法：
- `blk_add_timer`（`block/blk-timeout.c:128`）在请求发出时由 `blk_mq_start_request` 调用（`block/blk-mq.c:1384`），这是固定流程第 1 步。
- `if (!req->timeout)` 才取队列缺省 `q->rq_timeout`：请求自己没设期限就用队列的，设了就用自己的，这就是「缺省值来自队列，可按请求覆盖」（R1）。
- `req->deadline` 记下绝对到期时刻，由框架保存，请求方不保存（R1）。
- 紧接着 `block/blk-mq.c:1385` 的 `MQ_RQ_IN_FLIGHT` 把请求标成在途，到期时的「认一个」就靠这个状态。

到期时，先判断请求是不是还在途：
<!-- src: block/blk-mq.c:1678-1689 -->
```c
static bool blk_mq_req_expired(struct request *rq, struct blk_expired_data *expired)
{
	unsigned long deadline;

	if (blk_mq_rq_state(rq) != MQ_RQ_IN_FLIGHT)
		return false;
	if (rq->rq_flags & RQF_TIMED_OUT)
		return false;

	deadline = READ_ONCE(rq->deadline);
	if (time_after_eq(expired->timeout_start, deadline))
		return true;
```
读法：
- `blk_mq_req_expired`（`block/blk-mq.c:1678`）是固定流程第 3 步：状态不是 `MQ_RQ_IN_FLIGHT` 就返回 `false`，请求已经完成的就这样被放过去（R2）。
- `RQF_TIMED_OUT` 表示已经调过回调，不要重复扫到（`block/blk-mq.c:1684`）。
- 剩下的才拿 `deadline` 和扫描开始时刻比较，到期返回 `true`。
- 完成这一边没有「撤销定时器」的动作：完成路径把状态改成 `MQ_RQ_COMPLETE`（`block/blk-mq.c:1321` 的 `blk_mq_complete_request_remote`），扫描见到就跳过。这是固定流程第 2 步在块层的实际写法（R6）。

最后是调回调和收尾：
<!-- src: block/blk-mq.c:1657-1670 -->
```c
static void blk_mq_rq_timed_out(struct request *req)
{
	req->rq_flags |= RQF_TIMED_OUT;
	if (req->q->mq_ops->timeout) {
		enum blk_eh_timer_return ret;

		ret = req->q->mq_ops->timeout(req);
		if (ret == BLK_EH_DONE)
			return;
		WARN_ON_ONCE(ret != BLK_EH_RESET_TIMER);
	}

	blk_add_timer(req);
}
```
读法：
- `req->q->mq_ops->timeout(req)` 是固定流程第 4 步，调的是驱动给的回调。
- 返回 `BLK_EH_DONE` 框架就 `return`，不再碰请求（固定流程第 6 步的「已经处理了」，R4）。
- 其余结果走到 `blk_add_timer(req)`，重新计时，并在 `blk_add_timer` 里清掉 `RQF_TIMED_OUT`（`block/blk-timeout.c:140`，固定流程第 6 步的「再等等」，R5）。
- `WARN_ON_ONCE(ret != BLK_EH_RESET_TIMER)` 拦住第三种返回值（R3，固定流程第 5 步）。

## 2. 业务这边：一个实现者写了什么
先看回调的返回值是什么类型：
<!-- src: include/linux/blk-mq.h:306-316 -->
```c
/**
 * enum blk_eh_timer_return - How the timeout handler should proceed
 * @BLK_EH_DONE: The block driver completed the command or will complete it at
 *	a later time.
 * @BLK_EH_RESET_TIMER: Reset the request timer and continue waiting for the
 *	request to complete.
 */
enum blk_eh_timer_return {
	BLK_EH_DONE,
	BLK_EH_RESET_TIMER,
};
```
nvme 驱动在 `nvme_timeout`（`drivers/nvme/host/pci.c:1844`）里写了回调。下面两段是它返回「再等等」的两个地方：
<!-- src: drivers/nvme/host/pci.c:1936-1939 -->
```c
if (atomic_dec_return(&dev->ctrl.abort_limit) < 0) {
	atomic_inc(&dev->ctrl.abort_limit);
	return BLK_EH_RESET_TIMER;
}
```
<!-- src: drivers/nvme/host/pci.c:1964-1969 -->
```c
/*
 * The aborted req will be completed on receiving the abort req.
 * We enable the timer again. If hit twice, it'll cause a device reset,
 * as the device then is in a faulty state.
 */
return BLK_EH_RESET_TIMER;
```
最后是它交给框架的方式：
<!-- src: drivers/nvme/host/pci.c:2241-2247 -->
```c
static const struct blk_mq_ops nvme_mq_admin_ops = {
	.queue_rq	= nvme_queue_rq,
	.complete	= nvme_pci_complete_rq,
	.init_hctx	= nvme_admin_init_hctx,
	.init_request	= nvme_pci_init_request,
	.timeout	= nvme_timeout,
};
```
读法：
- `enum blk_eh_timer_return` 把回调能说的话限定为两句：`BLK_EH_DONE` 与 `BLK_EH_RESET_TIMER`（`include/linux/blk-mq.h:313`、`:314`）；注释写明前者是「驱动已经完成，或稍后会完成」，后者是「重新计时，继续等」（`include/linux/blk-mq.h:308`、`:310`）。
- `.timeout = nvme_timeout`（`drivers/nvme/host/pci.c:2246`）就是扩展点「超时处置回调」；期限取值不在这里，在框架的队列配置里。
- 第一处：`abort_limit` 用完了就不再发中止命令，返回 `BLK_EH_RESET_TIMER` 先等（`drivers/nvme/host/pci.c:1938`）。这是驱动自己给「再等」加的限度，对应卡里的 R7：框架没有限度，驱动要自己写。
- 第二处：发出中止命令后返回 `BLK_EH_RESET_TIMER`（`drivers/nvme/host/pci.c:1969`），注释说「再来一次超时就复位设备」，也就是用下一轮到期升级处置（卡第 6 节的 S12 叠用）。
- 驱动在回调里没有碰计时器，也没有自己去改请求状态来表示完成，只用返回值说话（R5）。

## 3. 检查：写错了谁来拦
<!-- src: block/blk-mq.c:1712-1718 -->
```c
/*
 * blk_mq_queue_tag_busy_iter() has locked the request, so it cannot
 * be reallocated underneath the timeout handler's processing, then
 * the expire check is reliable. If the request is not expired, then
 * it was completed and reallocated as a new request after returning
 * from blk_mq_check_expired().
 */
```
读法：
- 返回值类型：第 1 节已经贴过 `WARN_ON_ONCE(ret != BLK_EH_RESET_TIMER)`（`block/blk-mq.c:1666`）。它只在运行时对第三种返回值告警，编译器本身不会拦，因为枚举在 C 里可以随便塞整数。这是 R3 的机器检查，强度是 WARN。
- 超时和完成只认一个（R2）：靠的是 `blk_mq_queue_tag_busy_iter` 先锁住请求，再由状态位判断。上面这段注释写的是：请求被锁住，不会在回调处理期间被重新分配，所以到期的判断是可靠的。检查手段是这个迭代函数的锁和 `MQ_RQ_IN_FLIGHT` 状态位，不是一个公共的「超时与完成互斥」辅助函数；各家子系统自己写。
- R4（回调要么让请求完成要么要求再等）：内核里只靠 `BLK_EH_DONE` 的文档注释（`include/linux/blk-mq.h:308`），没有代码检查回调是不是真的让请求完成了。只靠约定。
- R7（再等要有上限）：`blk_mq_rq_timed_out` 没有次数计数，只靠约定和驱动自己的限度（例如 nvme 的 `abort_limit`）。只靠约定。
- R1（期限由框架持有）：只靠约定，没有代码阻止驱动自己起定时器。

## 4. 对照规格卡
| 卡里的元素 | 这个例子里的位置 |
|---|---|
| 固定流程第 1 步：登记期限、开始计时 | `block/blk-timeout.c:128` 的 `blk_add_timer`；`block/blk-mq.c:1384` 的调用 |
| 固定流程第 2 步：完成时撤销 | `block/blk-mq.c:1321` 的 `MQ_RQ_COMPLETE`，扫描时由状态检查跳过，不撤定时器 |
| 固定流程第 3 步：到期先判是否完成 | `block/blk-mq.c:1682` 的 `MQ_RQ_IN_FLIGHT` 检查，`:1684` 的 `RQF_TIMED_OUT` |
| 固定流程第 4 步：调回调 | `block/blk-mq.c:1663` 的 `mq_ops->timeout` |
| 固定流程第 5 步：回调返回规定的结果 | `include/linux/blk-mq.h:313` 的 `enum blk_eh_timer_return`；`block/blk-mq.c:1666` 的 `WARN_ON_ONCE` |
| 固定流程第 6 步：按结果收尾或重新计时 | `block/blk-mq.c:1664` 的 `BLK_EH_DONE` 直接返回；`:1669` 的 `blk_add_timer` |
| 扩展点：期限取值 | `block/blk-timeout.c:137` 的 `req->timeout` 与 `q->rq_timeout` |
| 扩展点：超时处置回调 | `drivers/nvme/host/pci.c:2246` 的 `.timeout`；`drivers/nvme/host/pci.c:1844` 的 `nvme_timeout` |
| 扩展点：再等的上限 | 框架没有；驱动自己写，例如 `drivers/nvme/host/pci.c:1936` 的 `abort_limit` |
| R1 期限由框架持有 | `block/blk-timeout.c:143` 的 `req->deadline`，只靠约定 |
| R2 完成与到期只认一个 | `block/blk-mq.c:1682` 的 `MQ_RQ_IN_FLIGHT` 检查；`block/blk-mq.c:1708` 的 `blk_mq_check_expired` 里的注释 |
| R3 结果只能是规定的几种 | `include/linux/blk-mq.h:313` 的 `enum blk_eh_timer_return`；`block/blk-mq.c:1666` 的 `WARN_ON_ONCE` |
| R5 再等由框架重新计时 | `block/blk-mq.c:1669` 的 `blk_add_timer` |
| R6 完成时撤销或能被认出 | `block/blk-mq.c:1321` 的 `MQ_RQ_COMPLETE` |

## 5. 再看一处
DRM 调度器是另一个子系统（`drivers/gpu/drm`），同样有回调加返回值，但期限挂在整个调度器上，每个作业完成后重挂，不是每个请求一个。
<!-- src: drivers/gpu/drm/scheduler/sched_main.c:557-560 -->
```c
list_del_init(&job->list);
spin_unlock(&sched->job_list_lock);

status = job->sched->ops->timedout_job(job);
```
<!-- src: drivers/gpu/drm/scheduler/sched_main.c:571-578 -->
```c
	if (status == DRM_GPU_SCHED_STAT_NO_HANG)
		drm_sched_job_reinsert_on_false_timeout(sched, job);
} else {
	spin_unlock(&sched->job_list_lock);
}

if (status != DRM_GPU_SCHED_STAT_ENODEV)
	drm_sched_start_timeout_unlocked(sched);
```
这是 `drm_sched_job_timedout`（`drivers/gpu/drm/scheduler/sched_main.c:537`）。和块层相同的是：到期时先在锁下把作业摘出等待链（`list_del_init`，`drivers/gpu/drm/scheduler/sched_main.c:557`），完成路径也在锁下摘，所以两边只会有一个拿到作业（R2）；回调 `timedout_job` 返回枚举，`DRM_GPU_SCHED_STAT_NO_HANG` 表示「其实没挂，再等」，框架把作业放回等待链。不同的是：返回值有三种，`DRM_GPU_SCHED_STAT_ENODEV` 时框架不再重新计时（`drivers/gpu/drm/scheduler/sched_main.c:577`）；同时没有「已经超时过」这样的标记位，互斥靠的是摘链表而不是状态位。
