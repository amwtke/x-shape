# S48 并发名额：源码走读

> 规格卡：[S48 并发名额](../S48-concurrency-permits.md)｜源码：Linux 7.0｜实例：块层请求标签：占、等、还、叫醒、超时都在块层核心里，驱动只说有几个名额
> 下面的代码块逐字摘自所标位置，只统一去掉了缩进；块与块之间跳过的行没有贴出来。

<!-- gen:what:begin -->
## 这个构形是什么

同一时刻最多 N 个在做：进来先占一个名额，占不到就有限地等或当场拒，做完（不管成败）一定归还；N 等于 1 就是「同一时刻只许一个」。

- **生活里**：停车场的车位：有空位才放进，满了在门口等或掉头走，开出去一辆才进一辆。
- **业务里**：导出报表最多同时 5 个、调支付渠道最多 20 个在途请求、同一账号最多两台设备在线、多台机器的夜间任务只许一台跑。
- **属于**：[X13 限额与流控](../X13-limits-and-backpressure.md)，资源有限时，谁能用多少、快满了怎么办。同一个构形下的其它变体：[S26 层级配额记账](../S26-hierarchical-charge.md)、[S27 双水位背压](../S27-watermark-backpressure.md)、[S47 按键限速](../S47-rate-limit.md)、[S49 硬上限](../S49-hard-cap.md)、[S51 按权重分配](../S51-weighted-share.md)、[S25 约束聚合](../S25-constraint-aggregation.md)。
- **下面三节怎么读**：第 1 节看框架固定了什么流程；第 2 节看一个真实的实现者只写了哪些代码；第 3 节看写错的时候由谁拦下，这决定了哪些规则可以交给机器检查。
<!-- gen:what:end -->

## 这个例子讲什么
选的是块层的请求标签。一块盘同时能接多少个请求是有限的，每个在途请求要占一个标签（tag，就是一个编号的槽位）。拿到标签才发给硬件，做完还回去。驱动标签有几个由驱动说了算；怎么占、占不到怎么办、还了叫醒谁、多久没还算超时，全在块层核心里。驱动的例子用 `null_blk`（一个不接真硬件的测试盘）。

## 1. 框架这边：固定的流程
<!-- src: block/blk-mq-tag.c:158-163 -->
```c
tag = __blk_mq_get_tag(data, bt);
if (tag != BLK_MQ_NO_TAG)
	goto found_tag;

if (data->flags & BLK_MQ_REQ_NOWAIT)
	return BLK_MQ_NO_TAG;
```
<!-- src: block/blk-mq-tag.c:180-191 -->
```c
tag = __blk_mq_get_tag(data, bt);
if (tag != BLK_MQ_NO_TAG)
	break;

sbitmap_prepare_to_wait(bt, ws, &wait, TASK_UNINTERRUPTIBLE);

tag = __blk_mq_get_tag(data, bt);
if (tag != BLK_MQ_NO_TAG)
	break;

bt_prev = bt;
io_schedule();
```
读法：
- 两块都在 `blk_mq_get_tag` 里。先直接试一次（固定流程第 1 步）。
- 占不到时看调用方带没带 `BLK_MQ_REQ_NOWAIT`：带了当场返回 `BLK_MQ_NO_TAG`，不带就进等待循环（第 2 步）。
- 循环里登记到等待队列之后还要再试一次 `__blk_mq_get_tag`：登记之前刚好有人还了，这一次能接住，不会白睡。
- 挂了 IO 调度器时，这里占到的是调度器那一套标签（`blk_mq_tags_from_data`，`block/blk-mq.h:234-235`），发给驱动前还要再占一次驱动标签（`hctx_may_queue`、`__sbitmap_queue_get`，`block/blk-mq.c:1879-1883`），两样都到手才调 `queue_rq`。
- `io_schedule` 没有时限。这里只有「拒」和「一直等」两种，没有「限时等」；等的人有几个也不设上限。

<!-- src: block/blk-mq-tag.c:231-238 -->
```c
if (!blk_mq_tag_is_reserved(tags, tag)) {
	const int real_tag = tag - tags->nr_reserved_tags;

	BUG_ON(real_tag >= tags->nr_tags);
	sbitmap_queue_clear(&tags->bitmap_tags, real_tag, ctx->cpu);
} else {
	sbitmap_queue_clear(&tags->breserved_tags, tag, ctx->cpu);
}
```
<!-- src: block/blk-mq.c:828-830 -->
```c
WRITE_ONCE(rq->state, MQ_RQ_IDLE);
if (req_ref_put_and_test(rq))
	__blk_mq_free_request(rq);
```
读法：
- 归还入口是 `blk_mq_put_tag`，清掉位图上那一位（第 4 步）。它只查标签号越没越界（`BUG_ON`），不查这一位是不是本来就空着。
- 恰好一次靠的是引用计数：`blk_mq_free_request` 放掉一个引用，放到零的那一次才走 `__blk_mq_free_request`，标签在那里归还（`block/blk-mq.c:812` 的 `blk_mq_put_tag`）。超时处理等别处还握着引用时，标签不会提前放出去。

<!-- src: lib/sbitmap.c:626-632 -->
```c
do {
	if (atomic_read(&sbq->completion_cnt) - wakeups < wake_batch)
		return;
} while (!atomic_try_cmpxchg(&sbq->wakeup_cnt,
			     &wakeups, wakeups + wake_batch));

__sbitmap_queue_wake_up(sbq, wake_batch);
```
读法：
- `sbitmap_queue_clear` 清完位就调 `sbitmap_queue_wake_up`（第 5 步）。它不是还一个叫一个，而是攒够 `wake_batch` 个才叫醒一批，减少来回唤醒。
- 叫醒不等于给名额：被叫醒的要回到循环里自己再抢。

<!-- src: block/blk-mq.c:1659-1669 -->
```c
req->rq_flags |= RQF_TIMED_OUT;
if (req->q->mq_ops->timeout) {
	enum blk_eh_timer_return ret;

	ret = req->q->mq_ops->timeout(req);
	if (ret == BLK_EH_DONE)
		return;
	WARN_ON_ONCE(ret != BLK_EH_RESET_TIMER);
}

blk_add_timer(req);
```
读法：
- 第 6 步。超时工作项发现某个在途请求过了期限，走到这里调驱动的 `timeout`。
- 返回 `BLK_EH_DONE` 表示驱动已经完成这个请求或者之后会完成；否则重新计时。两条路上核心都没有自己还标签：超时只是发现，名额等请求真正结束才回来。

运行中改名额数，从 sysfs 写 `nr_requests`（挂了调度器改的是调度器标签数，没挂改的是驱动标签数）：
<!-- src: block/blk-sysfs.c:122-126 -->
```c
memflags = blk_mq_freeze_queue(q);
mutex_lock(&q->elevator_lock);
et = blk_mq_update_nr_requests(q, et, nr);
mutex_unlock(&q->elevator_lock);
blk_mq_unfreeze_queue(q, memflags);
```
读法：`blk_mq_freeze_queue` 先让队列不再进新请求并等在途的走完，再改深度，再放开。调小不会出现「在做的比上限多」。

## 2. 业务这边：一个实现者写了什么
<!-- src: drivers/block/null_blk/main.c:1873-1874 -->
```c
nullb->tag_set->nr_hw_queues = nullb->dev->submit_queues;
nullb->tag_set->queue_depth = nullb->dev->hw_queue_depth;
```
<!-- src: drivers/block/null_blk/main.c:1748-1752 -->
```c
static const struct blk_mq_ops null_mq_ops = {
	.queue_rq       = null_queue_rq,
	.queue_rqs	= null_queue_rqs,
	.complete	= null_complete_rq,
	.timeout	= null_timeout_rq,
```
<!-- src: drivers/block/null_blk/main.c:859-864 -->
```c
static void null_complete_rq(struct request *rq)
{
	struct nullb_cmd *cmd = blk_mq_rq_to_pdu(rq);

	blk_mq_end_request(rq, cmd->error);
}
```
读法：
- 名额数就是 `queue_depth` 一个数；名额是按硬件队列分的，`nr_hw_queues` 个队列缺省各有一组。
- `queue_rq` 是被保护的操作：核心把请求交给它时标签已经占好了。
- 做完时驱动只调 `blk_mq_end_request` 报结果，归还标签在核心里跟着发生。这个驱动里没有一行 `blk_mq_get_tag` 或 `blk_mq_put_tag`。
- `timeout` 是超时扩展点。`null_timeout_rq`（`drivers/block/null_blk/main.c:1619`）记下超时错误；只有假超时（故意注入的）和轮询队列才在这里调 `blk_mq_complete_request`，真超时留给提交路径去完成，避免同一个请求完成两次。

## 3. 检查：写错了谁来拦
<!-- src: block/blk-mq.c:4851-4857 -->
```c
if (!set->queue_depth)
	return -EINVAL;
if (set->queue_depth < set->reserved_tags + BLK_MQ_TAG_MIN)
	return -EINVAL;

if (!set->ops->queue_rq)
	return -EINVAL;
```
读法：
- 建标签集时校验：`queue_depth` 是 0、小于预留数加最小值、没填 `queue_rq`，`blk_mq_alloc_tag_set` 返回 `-EINVAL`，建不起来。这是启动时就能拦的一层。
- 归还越界：`BUG_ON`，运行到那一行才发现。
- 超时回调返回了别的值：`WARN_ON_ONCE`。
- 没有机器拦的：驱动永远不完成一个请求，又把超时一直重置，标签就一直占着。没填 `timeout` 时核心只会重新计时。

## 4. 对照规格卡
| 卡里的元素 | 这个例子里的位置 |
|---|---|
| 固定流程第 1 步：申请 | `block/blk-mq-tag.c:158` 的 `__blk_mq_get_tag` |
| 第 2 步：当场拒或等 | `block/blk-mq-tag.c:162` 的 `BLK_MQ_REQ_NOWAIT`；`block/blk-mq-tag.c:191` 的 `io_schedule` |
| 第 3 步：占到才做 | 驱动的 `queue_rq`，`drivers/block/null_blk/main.c:1749` |
| 第 4 步：归还 | `block/blk-mq.c:812` 的 `blk_mq_put_tag` |
| 第 5 步：叫醒 | `lib/sbitmap.c:632` 的 `__sbitmap_queue_wake_up` |
| 第 6 步：超时发现 | `block/blk-mq.c:1663` 的 `timeout` |
| 扩展点：名额数 | `drivers/block/null_blk/main.c:1874` 的 `queue_depth` |
| 扩展点：超时处理 | `drivers/block/null_blk/main.c:1752` 的 `null_timeout_rq` |
| R6 建立时校验 | `block/blk-mq.c:4851-4852` |
| R7 调小不收回在做的 | `block/blk-sysfs.c:122` 的 `blk_mq_freeze_queue` |
| R9 到 R13 | R9 的等待上限和队列上限块层没做；R10、R11 只是沾边（标签挂在标签集上，`-EWOULDBLOCK` 和执行错误分开）；R12、R13 没有 |

## 5. 再看一处
<!-- src: drivers/usb/usb-skeleton.c:455-465 -->
```c
error_unanchor:
	usb_unanchor_urb(urb);
error:
	if (urb) {
		usb_free_coherent(dev->udev, writesize, buf, urb->transfer_dma);
		usb_free_urb(urb);
	}
	up(&dev->limit_sem);

exit:
	return retval;
```
USB 示例驱动把整件事手写在一处：`sema_init` 建 8 个名额（`drivers/usb/usb-skeleton.c:501`），写之前 `down_interruptible` 或 `down_trylock` 占（`drivers/usb/usb-skeleton.c:379`、`:384`）。名额的归还分两处：提交成功的，等异步写完在回调里 `up`（`drivers/usb/usb-skeleton.c:356`）；占到之后任何一步失败，走 `error` 标号当场 `up`（上面这块）。占名额失败跳到的是更靠后的 `exit`，越过了 `up`。块层把这三件事收进了核心，这里要驱动作者自己记着。

这个示例文件本身不参与编译；同一套写法的真实驱动有 usblcd 和 usbtmc。usbtmc 同步写时用 `down_timeout` 限时等名额（`drivers/usb/class/usbtmc.c:1174`），是这张卡几家实例里唯一做了限时等的。
