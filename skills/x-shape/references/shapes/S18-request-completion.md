<!-- 由 tools/build_skill.py 从 shapes/S18-request-completion.md 生成，不要手改。原文：https://github.com/amwtke/x-shape/blob/master/shapes/S18-request-completion.md -->

# S18 请求对象与完成回调（Request Object + Completion）

> **一句话**：每个异步操作是提交者分配的一个对象，里面带参数、完成回调与回调上下文、结果状态，以及途经各层的私有区；引擎保证完成回调在每条路径（成功、出错、取消、超时）上恰好调用一次，并规定回调在什么上下文执行；同步调用只是引擎在这个对象上搭的外观。
> **属于**：[X11 异步与延后](X11-async-and-deferred.md)｜**填补的空白**：无（与 S19、S21 互补，补的是「单个请求的一生」）｜**证据**：8 个以上独立子系统（USB、SPI、MMC、virtio、蓝牙命令、块层 request/bio、io_uring、crypto、drm_sched/dma_fence、sunrpc），置信度 高（骨架），中（「恰好一次」的强制手段各处差异大，且 sunrpc 有重启例外，见第 8 节）
> **来源笔记**：z12 12.1、z12 种子之外的发现（第 4 条）；z08 08.1、z08 概览表（08.9）；z18 18.8、18.10；z20 20.12；z07 7.1；z06 06.3；z11 11.9、11.10；z21 21.2

## 1. 什么时候用
- 业务文档写「调用支付网关，结果稍后通过回调通知我们」，并要求不论成功、失败、超时，业务收到的结论都只有一个。
- 业务文档写「一个订单拆成多个子单，全部子单完成，主单才算完成」「任一子单失败，主单记为失败」。
- 业务文档写「任务提交后返回回执号，之后按回执号查询或取消」，并且取消和超时要有明确语义（取消后还会不会收到结果、超时后算失败还是算未知）。
- 业务文档同时要求异步接口和同步接口，并说「同步只是等异步的结果」，不允许两套实现各写一遍。
- 业务文档规定「回调里只能做轻量处理，不能再调外部系统」或「结果必须回到发起方线程/会话里处理」。
- **不适用**：关心的是同一个对象上许多事件由谁、按什么顺序处理，用 S21（见第 6 节的区别）；记录流的批量搬运与转换，用 pipeliner 一类的数据流构形，不是这张卡；先登记动作、等到安全边界再统一兑现，用 S19；产生方不认识消费方的广播通知，用 S20。
- **与 S21 的区别（最易混淆）**：S18 的主语是**一个请求**，从提交到完成的一生，生命周期里只有「提交、在途、完成（或取消、超时）」几个固定节点；S21 的主语是**一个对象**（如一个订单、一个设备），上面会陆续来许多互不相同的事件，要由唯一的消费者按序处理。判别问题：「要追踪的是一次调用的结果，还是一个实体上不断到来的事件？」前者 S18，后者 S21。两者常叠用：支付回调作为一个事件进入 S21 的串行消费者，而发起支付本身是一个 S18 请求。

## 2. 构形
### 框架这边：固定的流程（业务代码不能改）
1. 提交者分配请求对象并填充：目标、参数、完成回调、回调上下文。对象里为途经的每一层预留私有区（USB 的 `hcpriv`、blk-mq 紧跟在 request 后面的私有数据、crypto 请求尾部的 `__ctx[]`）。
2. 提交入口先做固定检查：回调为空、请求已在途、目标已失效、参数非法。任何一项不过就同步返回错误，**完成回调不会被调用**。
3. 检查通过，引擎把对象标为在途，交给下层，立即返回；在途期间对象归引擎，提交者不再改它。
4. 完成路径只有一个出口：引擎写入结果状态、清掉在途标记，然后在规定的上下文里调用一次完成回调。出错、取消、超时都走这个出口。
5. 回调返回之后，对象才重新归提交者（可重用、可释放）；少数设计（blk-mq 的 `RQ_END_IO_FREE`）由回调返回值告诉引擎谁来释放。
6. 取消作用在这个对象上：先置「拒绝新提交」标记，再让下层撤销，再等已启动的回调跑完（同步取消），或只发出取消通知、结果仍经回调送达（异步取消）。
7. 同步外观由引擎提供：在栈上放一个一次性完成信号，把它塞进回调上下文，提交后等待，超时则取消再返回。
8. 多个子请求汇总到父请求：父对象持有「剩余未完成数」，每个子请求完成减一，减到零才调用父的完成回调；子请求的第一个错误记到父对象。

### 业务这边：要填的扩展点
| 扩展点 | 含义 | 必填 | 缺省时引擎怎么做 | 调用时机与上下文 |
|---|---|---|---|---|
| 请求填充 | 把目标、参数、回调、上下文写进对象 | 是 | 无 | 提交前，提交者自己的上下文 |
| 完成回调 | 收到结果后的业务处理 | 是（USB 入口强制） | 提交被拒，返回 `-EINVAL` | 完成时，引擎规定的上下文，通常不可睡眠 |
| 回调上下文 | 回调里取回业务对象的指针 | 否 | 空指针 | 随回调传入，由提交者负责在回调期间保持有效 |
| 各层私有区 | 每层自己的状态 | 由各层决定 | 引擎按声明的大小分配并清零 | 仅所属层读写 |
| 超时处理 | 超时到期后怎么收场 | 视引擎 | blk-mq、drm_sched 要求实现者给出，返回「已处理」或「继续等」 | 超时到期，引擎的定时上下文 |
| 取消 | 撤销在途请求 | 否 | 引擎提供标准取消（置拒绝、撤销、等回调结束） | 取消方的上下文，可能要求可睡眠 |

### 设计旋钮
- **对象由谁分配和释放**：USB、crypto 由提交者分配，回调之后提交者可重用或释放（`drivers/usb/core/hcd.c:1630-1666` 先清 `hcpriv` 再调回调，所以回调里可以重新提交）；blk-mq 的 request 由引擎分配，私有区大小用 `cmd_size` 声明（`include/linux/blk-mq.h:541`）；io_uring 的请求由引擎分配；同步外观里请求是外观自己分配、等完再释放（`drivers/usb/core/message.c:51-93`，`usb_free_urb` 在末尾）。
- **完成回调的执行上下文**：USB 回调在原子上下文，文档写明 `NEVER SLEEP IN A COMPLETION HANDLER`（`Documentation/driver-api/usb/URB.rst:231`）；crypto engine 的完成入口断言在软中断里（`crypto/crypto_engine.c:55` `lockdep_assert_in_softirq`）；io_uring 把完成转回提交者任务（见第 4 节）；dma_fence 回调持锁、可能在中断里。选哪种，决定回调里能不能阻塞。
- **拆分与合并**：bio 用 `bio_chain` 把子 bio 挂到父 bio，父 bio 的回调等所有子 bio 完成才调用，第一个错误记到父（`block/bio.c:351-389`）。业务上对应「子单全完成才算完成」。
- **取消的语义**：`usb_kill_urb` 是同步取消，返回时回调已结束，注释写明不能在中断上下文调用（`drivers/usb/core/urb.c:696-703`，`usb_kill_urb` 入口有 `might_sleep`，`:705`）；drm_sched 的 `cancel_job` 要求只 signal 完成信号、不得释放 job（`include/drm/gpu_scheduler.h:520-535` 的 `cancel_job` 注释）。
- **超时由谁管**：同步外观里由调用者给超时，到期后引擎先取消再返回 `-ETIMEDOUT`（`drivers/usb/core/message.c:68-85`）；blk-mq、drm_sched 由引擎的定时器触发实现者的超时回调，返回值决定重新计时还是收场（`include/linux/blk-mq.h:306-316` 的 `BLK_EH_DONE`、`BLK_EH_RESET_TIMER`；`drivers/gpu/drm/scheduler/sched_main.c:537-562` 的 `drm_sched_job_timedout` 调 `timedout_job`，返回 `DRM_GPU_SCHED_STAT_ENODEV` 时不重新计时，见 `:577-578`）。

### 落地时要定的事
这张卡是从内核总结的。内核进程不会中途消失，没有数据库事务，通常也只有一个实例，所以上面的流程没有提下面这几件事。业务系统落地时要逐项定下来。每一条都有检查器穷举给出的反例，见 [formal/X11-async-and-deferred.md](https://github.com/amwtke/x-shape/blob/master/formal/X11-async-and-deferred.md)。

| 要定的事或要补的要求 | 类别 |
|---|---|
| 判重的「查」和「写」必须是一步，不能分两步 | 落地时要定 |
| 写标记与做业务处理要在同一个事务里 | 落地时要定 |
| 先处理后写标记时，处理函数必须可重做 | 写扩展点的人要守 |

## 3. 唯一写法规则
| 编号 | 规则 | 内核证据 | 内核里谁来检查 |
|---|---|---|---|
| R1 | 完成回调在每条路径上恰好调用一次，出错、取消、超时也算 | USB 所有完成都经 `__usb_hcd_giveback_urb`，其中只有一处 `urb->complete(urb)`（`drivers/usb/core/hcd.c:1630-1657`）；dma_fence 用 `test_and_set_bit` 保证只有第一次 signal 生效（`drivers/dma-buf/dma-fence.c:370`）；bio 用原子计数，减到零才调用 `bi_end_io`（`block/bio.c:1717-1731` 的 `bio_remaining_done`，`:1752` 判断，`:1791-1792` 调用 `bi_end_io`） | 靠单一出口加原子标志。没有统一的机器检查；sunrpc 的 `rpc_call_done` 可以把任务重新启动，是例外（`net/sunrpc/sched.c:846-852`） |
| R2 | 提交返回错误，就意味着完成回调不会被调用；提交返回成功，回调一定会来 | `usb_submit_urb` 入口的几项检查都在交给 HCD 之前，直接返回错误码（`drivers/usb/core/urb.c:376-385`，`urb->complete` 为空返回 `-EINVAL`）；交给 HCD 之后，`usb_hcd_submit_urb` 的注释写明「HCD guarantees that it either returns an error or calls giveback(), but not both」（`drivers/usb/core/hcd.c:1520-1523` 的 `giveback()`），出错路径还清掉 `urb->hcpriv`（`drivers/usb/core/hcd.c:1548-1551`），所以「返回错误则回调不来」有代码注释作依据；「返回成功则回调一定会来」只有 `Documentation/driver-api/usb/URB.rst:30-31` 的说明，是约定。例外：io_uring 把提交阶段的失败也变成一次带错误码的完成（`io_uring/io_uring.c:1475-1478`，`io_req_task_queue_fail`），这是另一种约定，同一个引擎内只能选一种 | 仅约定（返回值文档）；USB 另有 `WARN_ONCE` |
| R3 | 提交成功后到完成前，提交者不得再碰这个对象，包括重复提交 | 在途由 `urb->hcpriv` 非空表示，重复提交 `WARN_ONCE` 并返回 `-EBUSY`（`drivers/usb/core/urb.c:378-381`）；`blk_mq_start_request` 用 `WARN_ON_ONCE` 断言请求处于空闲态（`block/blk-mq.c:1368` 起，断言在 `:1382`） | 运行时检查加告警；不能阻止在途期间改字段 |
| R4 | 回调规定在不可睡眠的上下文时，回调里不得阻塞 | URB 文档明文禁止（`Documentation/driver-api/usb/URB.rst:231`）；crypto engine 完成入口 `lockdep_assert_in_softirq` 断言软中断（`crypto/crypto_engine.c:55`）；dma_fence 要求 signal 路径不得再取资源锁，并用 `dma_fence_begin_signalling` 标注让 lockdep 检出（`drivers/dma-buf/dma-fence.c:90-97` 的说明） | USB 仅约定；crypto、dma_fence 有 lockdep 检查 |
| R5 | 各层只读写自己的私有区 | `hcpriv` 注释为「for use by HCD」（`include/linux/usb.h:1633`）；blk-mq 私有区只能经 `blk_mq_rq_to_pdu` 取（`include/linux/blk-mq.h:1015`） | 仅约定，靠访问函数和命名 |
| R6 | 同步外观只能由引擎提供，业务代码不得自己在异步接口上手写等待 | `usb_start_wait_urb` 是 `static`，对外只有 `usb_control_msg`、`usb_bulk_msg` 等（`drivers/usb/core/message.c:51,150,373`）；SPI 的 `__spi_sync`（`drivers/spi/spi.c:4644`）、MMC 的 `mmc_wait_for_req`（`drivers/mmc/core/core.c:613`）、crypto 的 `crypto_wait_req`（`include/linux/crypto.h:381`）同构 | 对 USB 是可见性；crypto 与 USB 驱动仍可以自写等待，树里有违例，如 `drivers/usb/misc/usbtest.c:476-481`（测试驱动，自己提交后等 completion） |
| R7 | 取消后回调仍会被调用一次，状态码标明被取消 | `usb_poison_urb` 的文档：未完成时回调看到 `-ENOENT`（`drivers/usb/core/urb.c:731-737` 的注释）；`usb_kill_urb` 里 `wait_event` 等到回调结束才返回（`drivers/usb/core/urb.c:708-718`） | 引擎内部实现，加 `might_sleep()`（`drivers/usb/core/urb.c:705`） |
| R8 | 子请求只通过引擎的挂接函数汇总到父请求，自己不得设置完成回调 | `bio_chain` 要求子 bio 的 `bi_private`、`bi_end_io` 都为空，否则 `BUG_ON`（`block/bio.c:381-385`）；子 bio 的完成函数 `bio_chain_endio` 被设计成永远不能被调用（`:365-368`） | 运行时 `BUG_ON` |
| R9（迁移新增） | 外部系统的回调可能重复、乱序或迟到，完成入口必须先查请求是否已处于终态，已终态则丢弃 | 内核里由 R1 的原子标志代劳，业务系统没有这个保护 | 迁移新增，需在引擎里实现 |
| R10（迁移新增） | 超时后迟到的结果不得再触发完成回调 | 内核里 `usb_kill_urb` 先 `atomic_inc(&urb->reject)` 置拒绝标志，再 `usb_hcd_unlink_urb` 并等回调结束（`drivers/usb/core/urb.c:708-717`），语义相近 | 迁移新增 |

## 4. 内核实例
<!-- example:begin -->
源码走读（框架的固定流程、一个实现者写了什么、写错了谁来拦；代码逐字摘录并经脚本核对）：[examples/S18-request-completion.md](https://github.com/amwtke/x-shape/blob/master/shapes/examples/S18-request-completion.md)
<!-- example:end -->

| 子系统 | 引擎在哪 | 扩展点是什么 | 规模 | 证据 |
|---|---|---|---|---|
| USB | `drivers/usb/core/urb.c`、`hcd.c`、`message.c` | `struct urb` 里的 `complete`、`context`，`usb_fill_*_urb` 填充 | `usb_submit_urb(` 出现在 250 个 `.c` 文件（独立核对复跑：源码根下 `rg -l -g "*.c" "usb_submit_urb\("`，原写 221） | `drivers/usb/core/urb.c:376-385`、`drivers/usb/core/hcd.c:1630-1666`、`include/linux/usb.h:1663-1664` |
| SPI | `drivers/spi/spi.c` | `spi_message` 的 `complete(void *context)` 与 `status` | `spi_sync(`/`spi_async(` 出现在 133 个文件（本次复核） | `include/linux/spi/spi.h:1216-1217`；同步外观 `drivers/spi/spi.c:4644-4697` |
| MMC | `drivers/mmc/core/core.c` | `mmc_request` 的 `done` | 引擎内部使用 | `include/linux/mmc/core.h:157`；`mmc_wait_done` 在 `drivers/mmc/core/core.c:366-368` |
| virtio | `drivers/virtio/virtio_ring.c` | `virtqueue` 的 `callback`；请求里的 data 指针是取回凭证 | 笔记计数，未复核 | `include/linux/virtio.h:36`；z12 12.9 |
| 块层 request | `block/blk-mq.c` | `blk_mq_ops` 的 `queue_rq`/`complete`/`timeout`，私有区 `cmd_size` | `blk_mq_ops ... = {` 命中 38 个 `.c` 文件（本次复核，笔记写约 30） | `include/linux/blk-mq.h:541,1015`；完成 `block/blk-mq.c:1159-1182,1353-1357` |
| 块层 bio | `block/bio.c` | `bi_end_io`、`bi_private`；`bio_chain` 汇总子 bio | `bio_chain(` 出现在 17 个 `.c` 文件（本次复核） | `block/bio.c:351-389,1717-1794`；`include/linux/blk_types.h:233,245-246` |
| io_uring | `io_uring/io_uring.c`、`opdef.c` | `io_issue_defs[]` 的 `prep`/`issue` 与 `io_cold_defs[]`；完成经 task_work | `opdef.c` 里 `[IORING_OP_` 行共 130 条（两张表各 65 行左右，本次复核） | `io_uring/opdef.h:7-53`，`io_uring/io_uring.c:1384,1828`，完成 `:905-945,1047-1057,1261` |
| crypto | `crypto/crypto_engine.c`、`include/crypto/skcipher.h` | `crypto_async_request` 的 `complete`/`data`；驱动只填 `do_one_request` | 22 个驱动文件用 `crypto_engine_alloc_init`（本次复核） | `include/linux/crypto.h:188-194,381-393`；`crypto/crypto_engine.c:37-58,118-150` |
| GPU 调度 | `drivers/gpu/drm/scheduler/sched_main.c` | `drm_sched_backend_ops` 的 `run_job`/`timedout_job`/`cancel_job`；完成信号是 `dma_fence` | `.timedout_job =` 出现在 14 个文件；`dma_fence_signal\b` 44 个文件（本次复核，笔记写 45） | `drivers/gpu/drm/scheduler/sched_main.c:537-562,1262-1280`；`drivers/dma-buf/dma-fence.c:363-385` |
| sunrpc | `net/sunrpc/sched.c` | `tk_ops` 里的 `rpc_call_prepare`/`rpc_call_done`/`rpc_release`，`tk_calldata` | NFS 等上层共用 | `include/linux/sunrpc/sched.h:79-80,109-114`；`net/sunrpc/sched.c:838-852` |

### 最小真实示例
同步外观的回调与提交（`drivers/usb/core/message.c:35-41` 与 `:59-64`，中间省略）：
```c
static void usb_api_blocking_completion(struct urb *urb)
{
	struct api_context *ctx = urb->context;
	ctx->status = urb->status;
	complete(&ctx->done);
}
	init_completion(&ctx.done);
	urb->context = &ctx;
	urb->actual_length = 0;
	retval = usb_submit_urb(urb, GFP_NOIO);
	if (unlikely(retval))
		goto out;
```
由构形决定的行：`urb->context` 把一次性完成信号塞进回调上下文；回调只写结果状态再发信号，不做别的事；提交失败直接跳到 `out`，不等待，因为回调不会来；等待逻辑和超时后的 `usb_kill_urb`（`drivers/usb/core/message.c:70-76`）在这两段之间，由引擎写。

## 5. 迁移到业务系统
### 业务元素到代码元素
| 业务文档里的元素 | 代码元素 |
|---|---|
| 一次外部调用（支付、风控、物流下单） | 一个请求种类（枚举常量）加一个不可变的请求定义 |
| 调用的入参与调用凭证 | 请求对象的参数字段，由提交方填充 |
| 「结果回来后做什么」 | 完成回调扩展点，只写业务结论，不做长耗时调用 |
| 回执号、业务单号 | 请求对象的 id，回调上下文里带回业务单 |
| 「超时算失败还是算未知」 | 定义里的超时策略（枚举），由引擎执行 |
| 「取消后还会不会收到结果」 | 定义里的取消模式（同步等待或异步通知） |
| 拆单、合单 | 父请求加子请求，引擎持有「剩余数」与第一个错误 |
| 「同时提供同步接口」 | 引擎提供的同步外观，业务不自己写等待 |

### 落地草图
以下是示意，不是定稿 API。
```java
RequestKind<PayReq, PayResult> PAY = RequestKind.<PayReq, PayResult>builder(Kinds.PAY_GATEWAY)
    .submit((ctx, req) -> gateway.send(req, ctx.completionToken()))      // 扩展点：发起，只许发起
    .onComplete((ctx, res) -> orders.markPaid(ctx.get(Keys.ORDER_NO), res)) // 扩展点：完成回调，不得阻塞
    .completionExecutor(CompletionExecutor.ENGINE_POOL)   // 规定回调的执行上下文
    .timeout(Duration.ofSeconds(30), OnTimeout.COMPLETE_AS_UNKNOWN)
    .cancelMode(CancelMode.ASYNC_NOTIFY)
    .build();                                              // 缺回调、缺超时在此抛出

RequestKind<SplitReq, SplitResult> SPLIT = RequestKind.<SplitReq, SplitResult>builder(Kinds.ORDER_SPLIT)
    .children(PAY, Kinds.SUB_ORDER)                        // 子请求种类
    .onAllComplete((ctx, results) -> orders.markDone(ctx.get(Keys.ORDER_NO)))
    .onFirstError(FirstError.RECORD_ON_PARENT)
    .build();

RequestHandle<PayResult> h = engine.submit(PAY, payReq, ctx); // 抛异常 = 回调不会被调用
PayResult r = engine.await(h, Duration.ofSeconds(5));          // 同步外观，由引擎提供
```
### 定义构建期应检查的规则
- 每个请求种类必须有完成回调和超时策略，缺则 `build()` 抛出（R2、R6）。
- 声明了回调执行上下文为「不可阻塞」的种类，回调扩展点的类型不得带阻塞调用的句柄（R4，靠类型把可阻塞的客户端对象排除在 Context 之外）。
- 拆单种类必须声明子请求种类，子请求不得自带「汇总」回调（R8）。
- 取消模式与超时策略必须成对声明，且超时策略不得为空（R7、R10）。
- 同一请求种类只允许一种提交失败约定：抛异常，或一律经完成回调送出（R2）。

### 典型场景
- **支付网关异步回调**：发起支付是一个请求，网关回调到达时由引擎查请求是否已终态，未终态才调用完成回调；超时按「未知」收场并触发主动查单。
- **订单拆成多个子单**：每个子单一个请求，父请求持有剩余数，全部完成才通知主单，第一个失败记在主单上。
- **任务提交与回执**：提交即返回回执号，之后按回执号取消或查询；同步调用方用引擎的同步外观等待，不另写轮询。

## 6. 与其它构形的关系
- **与 S21 的区别**：S18 管一个请求从提交到完成的一生，对象的状态只有「在途、已完成、已取消」这几个固定节点，由引擎推进；S21 管一个对象上许多事件由谁、按什么顺序处理，对象的状态由唯一的消费者改。用法上，S18 的完成回调往往只是「生产一个事件」，真正改业务状态的是 S21 的消费者：回调里置位并唤醒，不直接改订单状态。反过来，S21 的消费者要发起外部调用时，发起的那一下是一个 S18 请求。
- **与 pipeliner**：pipeliner 处理的是记录流，关心的是一批批数据怎么经 Runner、Sink、Gate 流动、怎么保证幂等写入；S18 处理的是单个请求的一生，关心的是回调恰好一次、取消与超时。两者可以嵌套：pipeliner 的某个 Sink 要写外部系统，那一次写就是一个 S18 请求；Sink 的幂等要求（见 `survey/z00-existing-shapes.md` 6.1 第 8 条）对应 S18 的 R9，但 pipeliner 的幂等是为了重跑安全，S18 的 R9 是为了重复回调安全，来源不同。
- **与 statemachine**：状态机的转移由事件驱动，异步 Activity 的结果以事件形式回来，正是 S18 的完成回调的去处。statemachine 回答「状态怎么转」，S18 回答「外部调用的结果怎么可靠地回来」，S21 回答「谁来驱动转移」。
- **与 MyLuncher**：责任链是同步顺序执行；链上某一环如果需要异步结果，该环用同步外观包住 S18 请求即可，链本身不必改成异步。
- **常一起用的构形**：S21（完成事件进串行消费者）；S16 关闸排空（停机时先拒绝新提交，再等在途请求走完，对应 `usb_kill_urb` 的「先置拒绝、再等」）；S12 升级阶梯（超时后依次重试、切备用）；S19 边界兑现（回调里只记一笔，到安全边界再统一发通知）。
- **容易混淆的构形**：S20 事件通知链是产生方广播、不关心谁消费，没有「一个请求对应一次完成」的约束；S19 是延后兑现已发生的动作，不是等待外部结果。同一问题里的「工作项内嵌在所属对象里」（`delayed_work` 内嵌宿主，用 `container_of` 取回，`include/linux/workqueue.h:212-215`）是请求对象的轻量变体：它有回调和宿主，但没有结果状态和取消协议，只在业务里要「到点执行一件事」时借用其内嵌手法。

## 7. 给 coding agent 的约束
### 选型判据
- 业务文档出现「提交后稍后得到结果」「回调」「回执」「拆成子请求全部完成」「同步和异步两种调用」，选 S18。
- 业务文档的主语是某个实体上不断到来的各种事件（支付回调、退款、取消），选 S21；如果只是一次调用的结果，选 S18。
- 两者都出现时，先用 S18 定义每次外部调用，再用 S21 定义谁消费完成事件。

### 生成代码时的硬规则
1. 每个请求种类必须同时声明完成回调、超时策略和取消模式，缺一个在 `build()` 时抛出。
2. 提交方法失败只能抛异常，且抛出时完成回调不得被调用；不允许「抛异常的同时又回调失败」。
3. 完成入口只有一个方法，内部用原子状态（未终态到终态）保证只回调一次；出错、超时、取消都调用这个入口。
4. 完成回调里不得出现阻塞调用、远程调用、数据库长事务；需要这些就在回调里只写一个事件，交给 S21 的消费者。
5. 提交成功后，提交方不得再修改请求对象的任何字段；需要改参数就取消后重新提交。
6. 业务代码不得自己对异步接口写等待或轮询；同步调用只能用引擎的同步外观。
7. 子请求不得自设完成回调；汇总只能通过父请求的挂接方法。
8. 每一层只读写自己的私有区，私有区的键是该层的枚举常量。
9. 完成入口必须先判断终态，已终态则丢弃并记日志（R9、R10）。

### 验收办法
- 对每个请求种类，用测试替身分别触发成功、失败、超时、取消，断言完成回调各调用恰好一次。
- 对同一请求重复投递两次外部回调，断言业务回调仍只有一次。
- 提交时让引擎拒绝（回调为空、重复提交），断言抛出异常且回调次数为零。
- 取消与完成并发（循环多次），断言回调次数始终为一。
- 拆单场景：N 个子请求乱序完成，断言父回调恰好一次，并带第一个错误。
- 静态检查：业务包里禁止出现对异步接口的 `Thread.sleep`、`CountDownLatch.await` 等自写等待。

**通用规矩**：除了上面的硬规则，还要守每张卡都适用的两条，见 [通用规矩](common-rules.md)：G1 缺省从严，放宽要显式写；G2 撞名、缺项、写了不生效，都当场报错。本卡已有对应规则的以本卡为准。

## 8. 遗留问题
- **与笔记不符之处（以源码为准）**：
  - 笔记 z08 概览表 08.9 把 bio 完成描述为「克隆/拆分 bio 共享 `__bi_remaining`，父的 end_io 延后」。源码里 `bio_chain` 要求子 bio 不得设置 `bi_end_io`，子 bio 的完成函数 `bio_chain_endio` 被写成调用即 `BUG()` 的标志函数，`bio_endio` 用 `goto again` 迭代而不是递归，错误只在父 bio 尚无错误时才被记录（`block/bio.c:351-389,1749-1780`）。即「第一个错误获胜」，不是「最后一个」。
  - 笔记 z18 18.10 写「无论 IO 在哪个上下文完成，都经 task_work 回到提交者」。源码里 io-wq 路径在通常情况下直接在完成锁下填完成队列项，只有 `lockless_cq` 或 `REISSUE` 才转 task_work（`io_uring/io_uring.c:905-945`）；`io_req_task_work_add(` 在 `io_uring.c` 里 5 处调用，全 `io_uring/` 目录文本匹配 25 处（含定义）。
  - 笔记 z12 12.1 把「在途」说成状态，源码里是 `urb->hcpriv` 非空（`drivers/usb/core/urb.c:378`），HCD 在调用回调之前才把它清零（`drivers/usb/core/hcd.c:1636`），所以回调里重新提交是允许的。
  - 笔记 z07 7.1 引用的是 `kernel/workqueue.c` 第 214 行（该处不是 `to_delayed_work`），实际 `to_delayed_work` 在 `include/linux/workqueue.h:212-215`；笔记 z21 21.2 引用的 `rpc_call_done` 并非恰好一次：回调可以重设 `tk_action` 让任务重启（`net/sunrpc/sched.c:846-852`）。
- **证据偏弱**：virtio 与蓝牙命令的同构只引用了笔记，本次只核对了 `include/linux/virtio.h:36` 的 `callback` 字段，以及 `net/bluetooth/hci_sync.c` 里有 `hci_cmd_sync` 一类函数名；blk-mq 超时与完成并发时如何保证恰好一次，没有读 `blk_mq_check_expired` 一类代码；io_uring 的取消路径（`io_uring/cancel.c`）没有读；drm_sched 的 `drm_sched_job_done_cb` 本体没有读。
- **业务侧**：R9、R10 是迁移新增，内核里没有一一对应物；第 5 节 Java 示意是推测，没有对照作者仓库的具体 API。
- **独立核对（2026-12-14）**：引用共 90 条；改写为完整路径 0 条（本卡无无法解析的引用）；行号修正 3 条（`bio.c` 补第 1752、1791-1792 行；`usb_kill_urb` 的不可在中断调用注释改为 `urb.c` 第 696-703 行；`blk_mq_start_request` 补第 1368 行）；说法按源码改写 3 条（R2 提交返回错误则回调不来，补上 `drivers/usb/core/hcd.c:1520-1523` 注释「either returns an error or calls giveback(), but not both」为依据，返回成功则回调一定会来改标为仅约定的文档说明；USB 引用规模 221 改为 250；z07 的错误引用改为文字描述）；删除证据 0 条；补标识符 12 条；计数抽查 4 个、修正 1 个（`usb_submit_urb\(` 在源码根下 `rg -l -g "*.c"` 为 250，原写 221；`spi_sync\(|spi_async\(` 复跑 `-g "*.c"` 为 138，与 133 相差 3.8%，未改；`bio_chain\(` 17、`opdef.c` 里 `[IORING_OP_` 130 均吻合）。未能核实：「返回成功则回调一定会来」除 URB.rst 的描述外无代码保证；其余证据偏弱项见上。
