<!-- 由 tools/build_skill.py 从 shapes/S36-request-deadline.md 生成，不要手改。原文：https://github.com/amwtke/x-shape/blob/master/shapes/S36-request-deadline.md -->

# S36 请求期限与超时处置（Request Deadline and Timeout Handler）

> **一句话**：每个发出去的请求都带一个期限，由框架计时；请求完成时框架撤销计时；到期时框架调实现者给的处置回调，回调只能回答框架规定的几种结果（已经处理了、再等等、放弃）。超时和完成同时到，只认一个。
> **属于**：[X16 期限与心跳](X16-deadlines-and-heartbeats.md)｜**填补的空白**：无（S18 管请求「完成」这一半，本卡管「迟迟不完成」这一半）｜**证据**：5 个独立子系统（块层、DRM 调度器、网络发送看门狗、SUNRPC、InfiniBand 管理报文），其中 2 个（块层、DRM 调度器）走完含返回值的全部六步，另 3 个只缺回调返回值那一步或「每个请求单独计时」那一步，置信度 中
> **来源笔记**：2026-12-16 补勘（C05 看门狗与期限，第（甲）种：在途请求带期限；候选页 C05 小节的逐点对照表）

## 1. 什么时候用

- 业务文档写「调第三方接口，超过 3 秒没回就当超时」，并且要说清楚超时以后怎么办：算失败、再等一会儿、还是换个办法查一下结果。
- 业务文档写「订单下单后 30 分钟未支付自动关单」，同时要求「正好在第 30 分钟支付成功的，只能算一种结果」。
- 业务文档写「审批单 48 小时没人处理，自动升级给上级」「再过 24 小时仍没处理，转交给备份人」。
- 业务文档写「异步任务执行器给每个任务设截止时间，到点没跑完要打断或标记超时」，并且截止时间有默认值，个别任务可以单独设。
- 业务文档写「到期时先看对方是不是其实已经处理完了，处理完了就不要再当超时」。
- 业务文档写「超时处理只有几种允许的结果」，而不是让每个处理函数自己想怎么收尾就怎么收尾。

**不适用的情况，以及容易混淆的构形**

- 盯的是一个长期存在的对象有没有续约、有没有进展（会话、租约、节点心跳）：用 **S37 心跳与租约**。本卡的期限属于「一次请求」，请求完成期限就没了；S37 的期限属于「一个对象」，要它自己不断续上。
- 关心的是「请求完成以后回调怎么恰好调用一次、在什么上下文里跑」：用 **S18 请求对象与完成回调**。本卡只在「迟迟不完成」时才动。两者常叠用：S18 保证每条路径只通知一次，本卡负责到点时由谁出面。
- 到期后要一级一级加重手段（先提醒，再升级，最后转人工）：这是 S12 升级阶梯，本卡的处置回调里可以用它，见第 6 节。
- 到期的处置是固定的、没有扩展点（超时就整条连接中止，或超时就取消前一个请求）：这是内置的检测器，不是本卡。本卡要求处置由实现者写，框架只管计时和收尾。
- 失败后立刻原样重做：用 **S13 乐观重试环**。

## 2. 构形

### 框架这边：固定的流程（业务代码不能改）

1. 请求发出时，框架登记期限并开始计时。期限的缺省值来自请求所在的队列或框架配置，单个请求可以覆盖。
2. 请求完成时，框架撤销这次计时。
3. 到期时，框架先判断这个请求是不是已经完成了。超时和完成同时到，只认一个：谁先改了请求的状态谁算，另一个看到状态已变就退出。
4. 请求确实没完成，框架调实现者给的超时处置回调。
5. 回调把处置结果交回框架，结果只能是框架规定的几种：已经处理了（请求已经或即将完成）、再等等（重新计时）、放弃（框架收回请求）。
6. 框架按结果收尾：「已经处理了」就不再碰这个请求；「再等等」就重新计时；「放弃」就由框架收回并通知发起方。

内核里第 5 步有两种做法。块层和 DRM 调度器让回调用返回值回答，「再等等」是一个合法的返回值。网络发送看门狗、SUNRPC、InfiniBand 的回调不返回结果，是不是再等、等多久，由框架自己的规则决定。本卡取第一种，原因见设计旋钮。

### 业务这边：要填的扩展点

| 扩展点 | 含义 | 必填 | 缺省时框架怎么做 | 调用时机与上下文 |
|---|---|---|---|---|
| 期限取值 | 缺省期限；按请求覆盖的办法 | 是 | 无缺省 | 固定流程第 1 步，请求发出时 |
| 超时处置回调 | 到期且未完成时怎么处理：中止、复位、重发，或要求再等等 | 是 | 无缺省，没有回调就不启用计时 | 固定流程第 4 步；回调拿到的是请求的只读视图加一个处置手柄 |
| 再等的上限 | 最多再等几次，或总共最多等多久 | 否 | 框架按总时限封顶，超过后直接按「放弃」处理 | 固定流程第 6 步 |
| 放弃时的收尾 | 框架收回请求之后要通知谁、记什么 | 否 | 只把请求标记为超时并通知发起方 | 固定流程第 6 步 |

### 设计旋钮

- **回调怎么交回结果**：返回值（块层的 `BLK_EH_DONE` 与 `BLK_EH_RESET_TIMER`，DRM 调度器的 `RESET`、`NO_HANG`、`ENODEV`），或者不返回、由框架按自己的策略决定（SUNRPC 的 `xprt_adjust_timeout` 按退避重发，网络发送看门狗无条件重挂定时器）。返回值的好处是实现者的决定看得见、测得到；框架自决的好处是实现者没法把请求永远拖下去。
- **期限挂在哪**：每个请求一个期限（块层的 `req->deadline`）；一条队列或一个调度器一个期限（DRM 调度器的 `sched->timeout`，每个作业完成后重挂）；一个设备一个期限（网络发送看门狗按发送队列的最后进展时间算）。越靠后越粗，到期时「到底是哪个请求超时」越要靠框架去找。
- **谁来扫**：每条队列一个定时器加一个扫描任务（块层）；每个调度器一个延迟任务，只看最早的那个作业（DRM）；每个等待队列一个延迟任务（SUNRPC）；每个设备一个定时器（网络）。
- **撤销计时的方式**：真撤销（DRM 调度器完成作业时 `cancel_delayed_work`，SUNRPC 唤醒任务时摘掉计时记录），或者不撤、到期时再看状态（块层的定时器只往前滚，扫到已经不在途的请求就跳过）。后者省一次撤销，代价是定时器会白响一次。
- **再等的上限**：块层的 `blk_mq_rq_timed_out`（`block/blk-mq.c:1657`）收到 `BLK_EH_RESET_TIMER` 就重新计时，在这个函数里没有读到次数上限，上限要靠驱动自己；SUNRPC 把「大超时」做进框架，到了就换成失败或重新开始。

### 落地时要定的事
这张卡是从内核总结的。内核进程不会中途消失，没有数据库事务，通常也只有一个实例，所以上面的流程没有提下面这几件事。业务系统落地时要逐项定下来。每一条都有检查器穷举给出的反例，见 [formal/X16-deadlines-and-heartbeats.md](https://github.com/amwtke/x-shape/blob/master/formal/X16-deadlines-and-heartbeats.md)。

| 要定的事或要补的要求 | 类别 |
|---|---|
| 迟到的完成信号必须有明确处理策略，不能当没发生过 | 落地时要定 |
| 期限要落盘，不能只靠内存定时器 | 落地时要定 |

## 3. 唯一写法规则

| 编号 | 规则 | 内核证据 | 内核里谁来检查 |
|---|---|---|---|
| R1 | 期限由框架登记和计时，不由请求方自己计时；缺省值由队列给，单个请求可以覆盖 | `blk_add_timer` 里 `if (!req->timeout)` 才取队列缺省（`block/blk-timeout.c:137`）；队列缺省 30 秒（`block/blk-mq.c:4656` 的 `blk_queue_rq_timeout`）；DRM 在作业入队时 `drm_sched_start_timeout`（`drivers/gpu/drm/scheduler/sched_main.c:403`） | 仅约定；DRM 的 `drm_sched_start_timeout` 开头有 `lockdep_assert_held`（`drivers/gpu/drm/scheduler/sched_main.c:405`） |
| R2 | 到期时先看请求是不是已经完成；超时和完成同时到只认一个，由框架保证，不交给回调 | 块层 `blk_mq_req_expired` 先看 `MQ_RQ_IN_FLIGHT`（`block/blk-mq.c:1682`），再看 `RQF_TIMED_OUT`（`block/blk-mq.c:1684`）；DRM 在 `job_list_lock` 下 `list_del_init` 摘走作业（`drivers/gpu/drm/scheduler/sched_main.c:557`），完成路径同样在锁下摘（`drivers/gpu/drm/scheduler/sched_main.c:1139`）；SUNRPC 先看 `rq_reply_bytes_recvd`（`net/sunrpc/xprt.c:1245`） | 没有公共的辅助函数，各家自己写；块层靠状态位加引用计数，DRM 靠锁，仅约定为主 |
| R3 | 回调的结果只能是框架定义的几种，写在类型里 | `enum blk_eh_timer_return` 只有 `BLK_EH_DONE` 与 `BLK_EH_RESET_TIMER`（`include/linux/blk-mq.h:314`、`:315`）；`enum drm_gpu_sched_stat`，`DRM_GPU_SCHED_STAT_NONE` 标「保留，不得使用」（`include/drm/gpu_scheduler.h:393`） | 块层有运行时检查：`WARN_ON_ONCE(ret != BLK_EH_RESET_TIMER)`（`block/blk-mq.c:1666`）；DRM 只靠枚举和文档，仅约定 |
| R4 | 回调要么让请求完成（或保证它会完成），要么明说再等；不得既不完成也不要求再等 | 块层文档：`BLK_EH_DONE` 表示驱动已经完成命令或将在稍后完成（`include/linux/blk-mq.h:308`）；DRM 的 `drm_sched_job_timedout` 对 `DRM_GPU_SCHED_STAT_NO_HANG` 把作业放回等待链（`drivers/gpu/drm/scheduler/sched_main.c:571`） | 仅约定；内核里没有检查回调是否真的让请求完成 |
| R5 | 「再等」之后由框架重新计时，回调自己不去改计时器 | 块层 `blk_mq_rq_timed_out` 末尾调 `blk_add_timer`（`block/blk-mq.c:1669`），并清掉 `RQF_TIMED_OUT`（`block/blk-timeout.c:140`）；DRM 在 `status != DRM_GPU_SCHED_STAT_ENODEV` 时重新计时（`drivers/gpu/drm/scheduler/sched_main.c:577`） | 仅约定 |
| R6 | 完成时必须撤销计时，或让到期时的检查能认出「已完成」 | DRM 作业完成时 `cancel_delayed_work`（`drivers/gpu/drm/scheduler/sched_main.c:1142`）；SUNRPC 唤醒任务时 `__rpc_disable_timer` 摘掉记录（`net/sunrpc/sched.c:95`）；块层不撤，靠 R2 的状态检查 | 仅约定 |
| R7 | 「再等」要有上限，或有总时限兜底（迁移新增） | 内核里只有 SUNRPC 把上限做进框架：`xprt_adjust_timeout` 到了 `rq_majortimeo` 就重置并重新开始（`net/sunrpc/xprt.c:706`），软任务到点直接失败（`net/sunrpc/clnt.c:2526` 一带的 `rpc_check_timeout`）；块层、DRM 的回调要求再等没有读到框架层的次数上限 | 迁移新增：块层、DRM 里是实现细节，业务系统里要求在定义里写明 |

## 4. 内核实例
<!-- example:begin -->
源码走读（框架的固定流程、一个实现者写了什么、写错了谁来拦；代码逐字摘录并经脚本核对）：[examples/S36-request-deadline.md](https://github.com/amwtke/x-shape/blob/master/shapes/examples/S36-request-deadline.md)
<!-- example:end -->


内核里「到期时调实现者的回调」不止一家，但回调能不能用返回值要求再等，只有两家。下面五家都有框架持有的期限和到期回调，各家走到第几步见表后的六步对照。

| 子系统 | 引擎在哪 | 扩展点是什么 | 规模 | 证据 |
|---|---|---|---|---|
| 块层 | `blk_mq_timeout_work`（`block/blk-mq.c:1735`）扫描在途请求，到期的交 `blk_mq_rq_timed_out`（`block/blk-mq.c:1657`） | `mq_ops->timeout`，返回 `BLK_EH_DONE` 或 `BLK_EH_RESET_TIMER`（`include/linux/blk-mq.h:625`）；nvme 的实现是 `nvme_timeout`（`drivers/nvme/host/pci.c:1844`） | `rg -l 'enum blk_eh_timer_return'` 在整个内核树命中 19 个文件；scsi、mmc、nvme 都是它的使用者，不另算一家 | `block/blk-mq.c:1666` |
| DRM 调度器 | `drm_sched_job_timedout`（`drivers/gpu/drm/scheduler/sched_main.c:537`） | `timedout_job`，返回 `drm_gpu_sched_stat`（`include/drm/gpu_scheduler.h:511`） | `rg -l '\.timedout_job\s*=\s*'` 命中 14 个文件 | `drivers/gpu/drm/scheduler/sched_main.c:560` |
| 网络发送看门狗 | `dev_watchdog`（`net/sched/sch_generic.c:500`） | `ndo_tx_timeout`，返回 void（`include/linux/netdevice.h:1462`）；e1000 的实现是 `e1000_tx_timeout`（`drivers/net/ethernet/intel/e1000/e1000_main.c:827`） | `rg -l '\.ndo_tx_timeout\s*='` 命中 246 个文件 | `net/sched/sch_generic.c:543` |
| SUNRPC | `__rpc_queue_timer_fn`（`net/sunrpc/sched.c:767`）、`xprt_timer`（`net/sunrpc/xprt.c:1236`） | `xprt->ops->timer`，返回 void（`include/linux/sunrpc/xprt.h:172`）；只有 UDP 的 `xs_udp_timer` 实现（`net/sunrpc/xprtsock.c:3093`） | `rg -l '\.timer\s+=\s+xs_\|\.timer\s+=\s+xprt_' net/sunrpc` 命中 2 个文件 | `net/sunrpc/xprt.c:1247` |
| InfiniBand 管理报文 | `timeout_sends`（`drivers/infiniband/core/mad.c:2875`） | `send_handler`，收到状态 `IB_WC_RESP_TIMEOUT_ERR`（`drivers/infiniband/core/mad.c:2918`），返回 void（`include/rdma/ib_mad.h:575`） | 未重跑计数 | 次数没耗尽前由 `retry_send` 重发（`drivers/infiniband/core/mad.c:2836`） |

### 六步对照

「是」表示源码里读到这一步；「否」写差在哪。

| 步骤 | 块层 | DRM 调度器 | 网络发送看门狗 | SUNRPC | InfiniBand |
|---|---|---|---|---|---|
| 1 每个请求登记期限并计时 | 是，`blk_add_timer`（`block/blk-timeout.c:128`） | 是，作业入队时 `drm_sched_start_timeout`（`drivers/gpu/drm/scheduler/sched_main.c:403`），期限在调度器上 | 否，期限在设备上，链路 up 时 `netdev_watchdog_up` 挂一次（`net/sched/sch_generic.c:558`） | 是，`rpc_sleep_on_timeout`（`net/sunrpc/sched.c:432`） | 是，`timeout_ms` 与 `retries`（`drivers/infiniband/core/mad.c:1316`、`:1318`） |
| 2 完成时撤销 | 是，靠状态变化，不撤定时器 | 是，`cancel_delayed_work`（`drivers/gpu/drm/scheduler/sched_main.c:1142`） | 否，没有按请求撤销，只有链路 down 时 `timer_delete`（`net/sched/sch_generic.c:574`） | 是，`__rpc_disable_timer`（`net/sunrpc/sched.c:95`） | 是，状态转 `IB_MAD_STATE_DONE`（`drivers/infiniband/core/mad.c:2481`） |
| 3 到期先判是否已完成 | 是，`blk_mq_req_expired`（`block/blk-mq.c:1678`） | 是，锁下 `list_del_init` 摘链表（`drivers/gpu/drm/scheduler/sched_main.c:557`） | 部分，只看 `netif_xmit_stopped` 的发送队列（`net/sched/sch_generic.c:519`） | 是，`rq_reply_bytes_recvd`（`net/sunrpc/xprt.c:1245`） | 是，`mad_agent_priv->lock` 加状态机 |
| 4 调回调 | 是 | 是 | 是 | 是，但只有 UDP 提供 | 是，但先由框架重发，次数耗尽才调 |
| 5 回调返回框架规定的结果 | 是，两种 | 是，三种 | 否，void | 否，void | 否，void |
| 6 框架按结果收尾或重新计时 | 是，`blk_add_timer`（`block/blk-mq.c:1669`） | 是，`drm_sched_start_timeout_unlocked`（`drivers/gpu/drm/scheduler/sched_main.c:578`） | 是，无条件 `mod_timer` 重挂（`net/sched/sch_generic.c:546`） | 是，`xprt_adjust_timeout`（`net/sunrpc/xprt.c:700`） | 是，`retry_send`（`drivers/infiniband/core/mad.c:2836`） |

### 最小真实示例

`block/blk-mq.c:1659-1669`（`blk_mq_rq_timed_out` 的函数体），框架在回调返回后怎么收尾：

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

由构形决定的：先打上「已经超时过」的标记（防止再次扫到）、回调只能返回两种结果、`DONE` 就不再碰请求、其余结果一律重新计时，并用 `WARN_ON_ONCE` 拦住第三种返回值。业务只写 `timeout` 这一个函数。

## 5. 迁移到业务系统

### 业务元素到代码元素

| 业务文档里的元素 | 代码元素 |
|---|---|
| 「超过 3 秒没回算超时」「30 分钟未支付关单」「48 小时未审批」 | `Deadline` 定义：缺省期限，加一个按请求算期限的函数 |
| 「超时以后先查一下对方到底处理了没有」 | 超时处置回调，签名 `Verdict onTimeout(TimeoutContext ctx)` |
| 「已经处理了」「再等 10 分钟」「放弃并关单」 | `Verdict` 枚举：`HANDLED`、`WAIT_MORE`、`GIVE_UP`；`WAIT_MORE` 带下一次的等待时长 |
| 「最多再等两次」「总共不超过 2 小时」 | 再等的上限：次数或总时限 |
| 「超时和支付成功同时到，只算一个」 | 框架里请求状态的比较并设置，业务代码不写 |
| 「放弃以后通知用户、释放库存」 | 放弃时的收尾扩展点 |

### 落地草图

示意，不是定稿 API。

```java
RequestDeadline<PayCtx> payTimeout = RequestDeadline.<PayCtx>builder("支付超时关单")
    .deadline(ctx -> Duration.ofMinutes(30))                   // 期限取值，可按请求覆盖
    .onTimeout(ctx -> ctx.gateway().queryPaid(ctx.orderNo())   // 超时处置回调
        ? Verdict.handled()                                    // 其实已经付了
        : ctx.waitedTimes() < 2 ? Verdict.waitMore(Duration.ofMinutes(5))
                                : Verdict.giveUp(Reason.UNPAID))
    .totalLimit(Duration.ofHours(1))                           // 再等的总时限
    .onGiveUp(ctx -> ctx.order().close())                      // 放弃后的收尾
    .build();                                                  // 缺回调或缺上限则抛异常
payTimeout.arm(new PayCtx(orderNo));   // 登记即开始计时；完成时框架调 payTimeout.complete(orderNo)
```

### 定义构建期应检查的规则

- 必须给出期限取值和超时处置回调；缺一抛异常（R1、R3）。
- 回调的返回类型只能是 `Verdict`，不接受布尔值或自由文本（R3）。
- `waitMore` 必须带等待时长，并且定义里必须声明次数上限或总时限（R7）。
- 回调拿到的是请求的只读视图；它不能直接改计时器或直接标记请求完成，这两件事只能通过返回结果表达（R4、R5）。
- 完成与到期的互斥由框架的状态比较并设置保证，定义里不提供让业务自己加锁的入口（R2）。

### 典型场景

- 调第三方接口：期限 3 秒，到期先用另一个只读接口查结果；查到了返回「已处理」，查不到再等一次，仍查不到放弃并记为失败待查。
- 订单超时未支付：期限 30 分钟，到期先向支付渠道查单；渠道说已付就不关单，否则放弃并关单、释放库存。同一秒到的支付通知和超时，只有一个会改订单状态。
- 异步任务执行器：每个任务带截止时间，缺省取队列配置，个别大任务覆盖；到期回调决定打断任务、标记超时，或在任务确有进展时再给一段时间。

覆盖分析里有两处旁证，不属于内核，也不给路径：调度器里 Permit 等待的超时（覆盖分析 K7-44），以及 webhook 调用的超时和失败放行策略（覆盖分析 K2-42）。

## 6. 与其它构形的关系

- **MyLuncher**：责任链是顺序走完每一步，本身没有「迟迟不动」的概念。链上某一步要等外部回应时，可以给这一步配一个本卡的期限。
- **statemachine**：状态机里的「等待」状态加上超时迁移，就是本卡；迁移的目标由处置回调的结果决定，所以回调结果要和状态机的迁移事件对上。
- **pipeliner**：数据流里的一个异步 sink 迟迟不确认时，由本卡的期限发现。
- **S18 请求对象与完成回调**：S18 管「完成」这一半：每条路径（成功、出错、取消、超时）完成回调恰好调一次。本卡管「迟迟不完成」这一半：谁来发现、到点怎么处置。两者共用请求对象和请求状态：本卡的 R2（超时和完成只认一个）要靠 S18 的状态字段落实。判别办法：问题是「结果怎么送回来」用 S18；问题是「结果一直不来怎么办」用本卡。
- **S12 升级阶梯**：超时处置回调里常常沿着阶梯一级一级加重：先查询，再重发，再换备用通道，最后放弃。区别在谁持有计时：本卡的框架持有每一次「再等」的计时；S12 的框架持有的是手段的先后次序。两者叠用时，每上一级，回调返回 `WAIT_MORE` 让框架重新计时，由阶梯决定下一级做什么。
- **S01 接口表的规则 R7**：回调只能返回框架定义的裁决码，S01 引用了 `BLK_EH_DONE`。S01 的 R7 只说回调的返回值要封闭，本卡在此基础上多了三件事：期限由框架持有、完成时撤销计时、到期先判是否已完成。
- **S37 心跳与租约**：同一个构形下的另一个变体。判别办法：盯的是一次请求，请求完成期限就没了，用本卡；盯的是一个长期存在的对象有没有续约，用 S37。
- **S13 乐观重试环**：S13 的重做是立刻发生的、由冲突检测点触发；本卡的「再等」是等一段时间之后才看，触发点是时间到了。

## 7. 给 coding agent 的约束

**选型判据**：每个请求发出去后，会有一段不确定的时间才完成，并且到期时需要业务来决定怎么处理（查一下、重发、放弃）；处置结果只有有限的几种。

**硬规则**

1. 期限由框架登记和计时；业务代码里禁止自己起定时器、`sleep` 或手写超时判断。检查：搜索超时处置回调之外的定时器和 `sleep` 调用。
2. 超时和完成的互斥只能由框架的请求状态保证；业务代码不得在回调里自己判断「是不是已经完成」再去改请求。检查：回调拿到的视图里没有可写的状态字段。
3. 超时处置回调的返回类型只能是框架的 `Verdict` 枚举；不得返回布尔值、数字或抛异常来表达结果。检查：编译期类型，加 `build()` 时检查。
4. 返回 `WAIT_MORE` 必须带等待时长；定义里必须有次数上限或总时限，不允许无限等待。
5. 回调不得直接修改计时器或直接标记请求完成、失败；这些只能通过返回结果由框架执行。
6. 回调里允许的外部调用（例如向对方查单）必须自带更短的期限，不能让处置回调本身无限阻塞。迁移新增。

**验收办法**

- 让请求在到期前完成，断言回调一次都没被调用。
- 让请求超时且不完成，断言回调被调用一次，返回 `GIVE_UP` 后请求被收回、发起方收到超时通知。
- 让完成通知和到期在同一时刻到达，重复 100 次，断言每次只有一个结果生效，请求状态只变一次。
- 回调返回 `WAIT_MORE`，断言框架重新计时；连续返回直到上限，断言框架按「放弃」收尾。
- 回调返回 `HANDLED`，断言框架此后不再碰这个请求。
- 对期限取值函数分别给缺省值和覆盖值，断言按请求生效的是覆盖值。

**通用规矩**：除了上面的硬规则，还要守每张卡都适用的两条，见 [通用规矩](common-rules.md)：G1 缺省从严，放宽要显式写；G2 撞名、缺项、写了不生效，都当场报错。本卡已有对应规则的以本卡为准。

## 8. 遗留问题

- **写卡前的设想与源码不完全一致，已按源码写**：（1）原先设想的「回调只能回答框架规定的几种结果」在内核里只有块层和 DRM 调度器成立。网络发送看门狗的 `ndo_tx_timeout` 返回 void，框架无条件重挂（`net/sched/sch_generic.c:546` 的 `mod_timer`）；SUNRPC 的 `ops->timer` 返回 void，是否再等由 `rpc_check_timeout` 里的 `xprt_adjust_timeout` 决定；InfiniBand 的 `send_handler` 返回 void，并且框架先自己重发，次数耗尽才调它。所以第 4 节的五家里，走完含返回值的全部六步的只有两家，其余三家是部分满足。本卡把「用返回值回答」定为迁移时的写法，是为了让实现者的决定看得见、测得到，内核里并没有一个公共框架这样要求。（2）共同流程第 2 步写的是「撤销计时」。块层不撤定时器，完成时只改请求状态，到期的扫描见到 `MQ_RQ_IN_FLIGHT` 不成立就跳过（`block/blk-mq.c:1682`）；网络发送看门狗没有按请求撤销。（3）网络发送看门狗的期限挂在设备上，不是每个请求一个，第 1 步只部分满足；它盯的是发送队列有没有前进，介于本卡与 S37 之间。
- 「超时和完成同时到只认一个」没有公共的辅助函数：块层用请求状态位加引用计数，DRM 用 `job_list_lock` 下摘链表，SUNRPC 用队列锁加 `rq_reply_bytes_recvd`。本卡只写了规则，没有给出可复用的内核实现。
- 没有归入第 4 节的相近做法：SCSI 传输类（fc、iscsi、srp）盯的是远端端口失联多久，期限属于一个对象，回调返回 void，更接近 S37（例如 `fc_timeout_deleted_rport`，`drivers/scsi/scsi_transport_fc.c:3603`）；FUSE、ceph、io_uring 关联超时的处置是固定的，没有给实现者的回调；蓝牙命令超时的期限是常量，实现者不能声明。这些在补勘笔记里读过，本卡没有重新回源。
- R7（再等要有上限）在内核里只有 SUNRPC 做进了框架，块层和 DRM 没有读到框架层的次数上限，这条是迁移新增。
- 硬规则第 6 条（处置回调里的外部调用自带更短期限）内核里没有对应物，迁移新增。
- 第 4 节 InfiniBand 一行的 `send_handler` 使用者计数没有重跑。
- 业务侧的 `RequestDeadline` 是示意，未编译。
- **核对情况（2026-12-16）**：写卡时逐条回源，全部引用通过 `tools/cite_check.py`（文件存在、行号在范围内、无歧义、所引行不是空行、行上能看到点名的标识符）。写完后从第 3、4 节随机抽了 5 条引用对照源码，位置和标识符都对得上。没有做过独立的第二遍核对（S01 到 S31 做过），解释性的文字也没有逐句复核。
