# S27 双水位背压：源码走读

> 规格卡：[S27 双水位背压](../S27-watermark-backpressure.md)｜源码：Linux 7.0｜实例：网络发送队列的停队与唤醒宏
> 下面的代码块逐字摘自所标位置，只统一去掉了缩进；块与块之间跳过的行没有贴出来。

<!-- gen:what:begin -->
## 这个构形是什么

积压超过高水位就让上游停，降到低水位才放行；两条线之间保持原状，避免一停一放来回抖。

- **生活里**：水塔的浮球阀；商场限流：人满了门口拦住，出来一批再放一批进去。
- **业务里**：消息积压时暂停拉取，消化到一定程度再恢复；下游处理不过来时让上游稍后再发。
- **属于**：[X13 限额与流控](../X13-limits-and-backpressure.md)，资源有限时，谁能用多少、快满了怎么办。同一个构形下的其它变体：[S26 层级配额记账](../S26-hierarchical-charge.md)、[S47 按键限速](../S47-rate-limit.md)、[S48 并发名额](../S48-concurrency-permits.md)、[S49 硬上限](../S49-hard-cap.md)、[S51 按权重分配](../S51-weighted-share.md)、[S25 约束聚合](../S25-constraint-aggregation.md)。
- **下面三节怎么读**：第 1 节看框架固定了什么流程；第 2 节看一个真实的实现者只写了哪些代码；第 3 节看写错的时候由谁拦下，这决定了哪些规则可以交给机器检查。
<!-- gen:what:end -->

## 这个例子讲什么
选的是网络发送队列：`include/net/netdev_queues.h` 里的一组宏，生产者（发送函数）在余量低于停线时停队列，消费者（发送完成路径）在余量回到恢复线时唤醒。这里只有两条线而不是内存分配那样的三条线，但「停的线」和「醒的线」可以不同、停后必须复查这两点完全相同。实现者取 `drivers/net/ethernet/xilinx/xilinx_axienet_main.c`，它只提供余量表达式和两个数字。

## 1. 框架这边：固定的流程
<!-- src: include/net/netdev_queues.h:258-266 -->
```c
#define netif_txq_maybe_stop(txq, get_desc, stop_thrs, start_thrs)	\
	({								\
		int _res;						\
									\
		_res = 1;						\
		if (unlikely(get_desc < stop_thrs))			\
			_res = netif_txq_try_stop(txq, get_desc, start_thrs); \
		_res;							\
	})								\
```
<!-- src: include/net/netdev_queues.h:217-237 -->
```c
#define netif_txq_try_stop(txq, get_desc, start_thrs)			\
	({								\
		int _res;						\
									\
		netif_tx_stop_queue(txq);				\
		/* Producer index and stop bit must be visible		\
		 * to consumer before we recheck.			\
		 * Pairs with a barrier in __netif_txq_completed_wake(). \
		 */							\
		smp_mb__after_atomic();					\
									\
		/* We need to check again in a case another		\
		 * CPU has just made room available.			\
		 */							\
		_res = 0;						\
		if (unlikely(get_desc >= start_thrs)) {			\
			netif_tx_start_queue(txq);			\
			_res = -1;					\
		}							\
		_res;							\
	})								\
```
<!-- src: include/net/netdev_queues.h:301-323 -->
```c
#define __netif_txq_completed_wake(txq, pkts, bytes,			\
				   get_desc, start_thrs, down_cond)	\
	({								\
		int _res;						\
									\
		/* Report to BQL and piggy back on its barrier.		\
		 * Barrier makes sure that anybody stopping the queue	\
		 * after this point sees the new consumer index.	\
		 * Pairs with barrier in netif_txq_try_stop().		\
		 */							\
		netdev_txq_completed_mb(txq, pkts, bytes);		\
									\
		_res = -1;						\
		if (pkts && likely(get_desc >= start_thrs)) {		\
			_res = 1;					\
			if (unlikely(netif_tx_queue_stopped(txq)) &&	\
			    !(down_cond)) {				\
				netif_tx_wake_queue(txq);		\
				_res = 0;				\
			}						\
		}							\
		_res;							\
	})
```
读法：
- `netif_txq_maybe_stop` 是生产者入口：只有 `unlikely(get_desc < stop_thrs)` 成立才进入慢处理，余量够时一次比较就返回 1，对应 R6 的快路径要便宜。
- `netif_txq_try_stop` 先 `netif_tx_stop_queue(txq)`，再 `smp_mb__after_atomic()`，然后重新求值 `get_desc >= start_thrs`；成立就 `netif_tx_start_queue(txq)` 并返回 -1。这是 R3「停了之后必须复查」，挡的是停队列的同时消费者刚好腾出了空间。
- 停线是 `stop_thrs`，恢复线是 `start_thrs`，两个参数分开，间隔就是防抖，对应 R2。
- 消费者一侧 `__netif_txq_completed_wake` 先 `netdev_txq_completed_mb`，再检查 `get_desc >= start_thrs`，并且只在 `netif_tx_queue_stopped(txq)` 为真时才 `netif_tx_wake_queue(txq)`，对应 R7：由消费者唤醒生产者。
- 两边注释里的 `Pairs with` 互相指向对方的屏障，生产者的 `smp_mb__after_atomic()` 与消费者的 `netdev_txq_completed_mb` 配对，复查才不会漏掉刚腾出的空间。
- `get_desc` 在宏里被多次求值，所以它必须是每次都返回最新值的表达式，这就是卡里「余量度量」扩展点的要求。

## 2. 业务这边：一个实现者写了什么
<!-- src: include/net/netdev_queues.h:325-326 -->
```c
#define netif_txq_completed_wake(txq, pkts, bytes, get_desc, start_thrs) \
	__netif_txq_completed_wake(txq, pkts, bytes, get_desc, start_thrs, false)
```
<!-- src: drivers/net/ethernet/xilinx/xilinx_axienet_main.c:969-970 -->
```c
netif_txq_maybe_stop(txq, CIRC_SPACE(lp->tx_ring_head, lp->tx_ring_tail, TX_BD_NUM_MAX),
		     1, 2);
```
<!-- src: drivers/net/ethernet/xilinx/xilinx_axienet_main.c:884-886 -->
```c
netif_txq_completed_wake(txq, 1, len,
			 CIRC_SPACE(lp->tx_ring_head, lp->tx_ring_tail, TX_BD_NUM_MAX),
			 2);
```
读法：
- 驱动没有写任何停队列或唤醒的逻辑，只给出余量表达式 `CIRC_SPACE(lp->tx_ring_head, lp->tx_ring_tail, TX_BD_NUM_MAX)`（环里还剩多少空位）和两个数字。
- 发送路径的 `1, 2` 依次是 `stop_thrs` 和 `start_thrs`：空位少于 1 才停，空位回到 2 才恢复，两条线相差 1。
- 完成路径的 `netif_txq_completed_wake(txq, 1, len, ..., 2)` 报告完成 1 个包、`len` 个字节，恢复线同样是 2，与发送路径一致；这两处的 2 是驱动自己写在两个地方的，宏不检查它们是否相等。
- 驱动没有后台工作者，也没有节流方式之外的扩展点：队列停住就是节流，唤醒由完成回调触发。

## 3. 检查：写错了谁来拦
<!-- src: include/net/netdev_queues.h:243-246 -->
```c
 * @stop_thrs:	minimal number of available descriptors for queue to be left
 *		enabled
 * @start_thrs:	minimal number of descriptors to re-enable the queue, can be
 *		equal to @stop_thrs or higher to avoid frequent waking
```
<!-- src: include/net/netdev_queues.h:208-211 -->
```c
 * The macros guarantee that rings will not remain stopped if there's
 * space available, but they do *not* prevent false wake ups when
 * the ring is full! Drivers should check for ring full at the start
 * for the xmit handler.
```
<!-- src: drivers/net/ethernet/ethoc.c:917-920 -->
```c
if (priv->cur_tx == (priv->dty_tx + priv->num_tx)) {
	dev_dbg(&dev->dev, "stopping queue\n");
	netif_stop_queue(dev);
}
```
读法：
- 第一块是宏的文档注释：`@stop_thrs` 与 `@start_thrs` 的关系只写在注释里，`start_thrs` 可以等于或高于 `stop_thrs`；宏体里没有任何比较，所以 R1「阈值有序」在这里只靠约定，驱动把两个数字写反也能编译。
- 第二块说明宏保证的范围：队列有空位时不会一直停着，但满的时候仍可能被误唤醒，驱动要在发送函数开头自己检查环是否已满。这一条同样只靠注释。
- 第三块是 `drivers/net/ethernet/ethoc.c` 的发送函数：环满就直接 `netif_stop_queue(dev)`，没有用 `netif_txq_maybe_stop`，停了之后也没有再看一次空位，也就是 R3 要避免的写法；内核里没有机制挡住这种写法，宏的采用是自愿的。
- 唯一有结构保证的是宏内部：`netif_txq_try_stop` 把停队列、屏障和复查放在同一个宏里，用了宏就不会漏掉复查。

## 4. 对照规格卡
| 卡里的元素 | 这个例子里的位置 |
|---|---|
| 固定流程：生产者快路径只和线比较 | `include/net/netdev_queues.h:263` 的 `unlikely(get_desc < stop_thrs)` |
| 固定流程：越线后停，并复查 | `include/net/netdev_queues.h:217` 的 `netif_txq_try_stop` |
| 固定流程：消费者唤醒生产者 | `include/net/netdev_queues.h:301` 的 `__netif_txq_completed_wake` |
| 扩展点：水位值 | `drivers/net/ethernet/xilinx/xilinx_axienet_main.c:970` 的 `1, 2` 与 `:886` 的 `2` |
| 扩展点：余量度量 | 驱动里的 `CIRC_SPACE(lp->tx_ring_head, lp->tx_ring_tail, TX_BD_NUM_MAX)` |
| 扩展点：节流方式 | 停住整个队列，由 `netif_tx_stop_queue` 完成（`include/net/netdev_queues.h:221`） |
| R2 停线与恢复线不同 | `stop_thrs` 与 `start_thrs` 两个参数（`include/net/netdev_queues.h:258`） |
| R3 停后复查 | `include/net/netdev_queues.h:232` 的 `get_desc >= start_thrs`；反例 `drivers/net/ethernet/ethoc.c:919` 的 `netif_stop_queue` |
| R7 消费者唤醒 | `include/net/netdev_queues.h:318` 的 `netif_tx_wake_queue(txq)` |
| R1 阈值有序 | 只靠约定，见第 3 节的文档注释（`include/net/netdev_queues.h:245`） |

## 5. 再看一处
<!-- src: drivers/tty/n_tty.c:246-250 -->
```c
do {
	tty_set_flow_change(tty, TTY_THROTTLE_SAFE);
	if (N_TTY_BUF_SIZE - read_cnt(ldata) >= TTY_THRESHOLD_THROTTLE)
		break;
} while (!tty_throttle_safe(tty));
```
这是 `drivers/tty/n_tty.c` 的 `n_tty_check_throttle` 里的一段：tty 输入缓冲的余量低于 `TTY_THRESHOLD_THROTTLE`（`drivers/tty/n_tty.c:66`）时才去停输入，循环到 `tty_throttle_safe` 成功为止。它和网络队列相同的地方是停线与恢复线分开定义（`TTY_THRESHOLD_UNTHROTTLE` 在 `:67`）、停之后要重新检查；不同的地方是这里的两个值都是 128，退化成单阈值，复查靠循环而不是屏障。
