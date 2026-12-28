<!-- 由 tools/build_skill.py 从 shapes/S18-request-completion.md 生成，不要手改。原文：https://github.com/amwtke/x-shape/blob/master/shapes/S18-request-completion.md -->

# S18 请求对象与完成回调（Request Object + Completion）

> **一句话**：每个异步操作是提交者分配的一个对象，里面带参数、完成回调与回调上下文、结果状态，以及途经各层的私有区；引擎保证完成回调在每条路径（成功、出错、取消、超时）上恰好调用一次，并规定回调在什么上下文执行；同步调用只是引擎在这个对象上搭的外观。
> **属于**：[X11 异步与延后](X11-async-and-deferred.md)｜**填补的空白**：无（与 S19、S21 互补，补的是「单个请求的一生」）｜**证据**：8 个以上独立子系统（USB、SPI、MMC、virtio、蓝牙命令、块层 request/bio、io_uring、crypto、drm_sched/dma_fence、sunrpc），置信度 高（骨架），中（「恰好一次」的强制手段各处差异大，且 sunrpc 有重启例外，见第 8 节）
> **来源笔记**：z12 12.1、z12 种子之外的发现（第 4 条）；z08 08.1、z08 概览表（08.9）；z18 18.8、18.10；z20 20.12；z07 7.1；z06 06.3；z11 11.9、11.10；z21 21.2

## 1. 什么时候用
- 业务文档写「调用支付网关，结果稍后通过回调通知我们」，并要求不论成功、失败、超时，业务收到的结论都只有一个。
- 业务文档写「一个订单拆成多个子单，全部子单完成，主单才算完成」「任一子单失败，主单记为失败」。
- 业务文档写「一份大活按号段切成几份并行跑，重跑时只补没做成的」。
- 业务文档写「会签三人两人通过即可」「询价发五家，回三家就比价」「同一查询发给两处，谁先回用谁」。
- 业务文档写「任务提交后返回回执号，之后按回执号查询或取消」，并且取消和超时要有明确语义（取消后还会不会收到结果、超时后算失败还是算未知）。
- 业务文档同时要求异步接口和同步接口，并说「同步只是等异步的结果」，不允许两套实现各写一遍。
- 业务文档规定「回调里只能做轻量处理，不能再调外部系统」或「结果必须回到发起方线程/会话里处理」。
- **不适用**：关心的是同一个对象上许多事件由谁、按什么顺序处理，用 S21（见第 6 节的区别）；记录流的批量搬运与转换，用 pipeliner 一类的数据流构形，不是这张卡；先登记动作、等到安全边界再统一兑现，用 S19；产生方不认识消费方的广播通知，用 S20；要叫停一件正在做的长事、留下进度以后接着做，看 [S55 协作式停止](S55-cooperative-stop.md)。
- **与 S21 的区别（最易混淆）**：S18 的主语是**一个请求**，从提交到完成的一生，生命周期里只有「提交、在途、完成（或取消、超时）」几个固定节点；S21 的主语是**一个对象**（如一个订单、一个设备），上面会陆续来许多互不相同的事件，要由唯一的消费者按序处理。判别问题：「要追踪的是一次调用的结果，还是一个实体上不断到来的事件？」前者 S18，后者 S21。两者常叠用：支付回调作为一个事件进入 S21 的串行消费者，而发起支付本身是一个 S18 请求。

## 2. 构形
### 框架这边：固定的流程（业务代码不能改）
1. 提交者分配请求对象并填充：目标、参数、完成回调、回调上下文。对象里为途经的每一层预留私有区（USB 的 `hcpriv`、blk-mq 紧跟在 request 后面的私有数据、crypto 请求尾部的 `__ctx[]`）。
2. 提交入口先做固定检查：回调为空、请求已在途、目标已失效、参数非法。任何一项不过就同步返回错误，**完成回调不会被调用**。
3. 检查通过，引擎把对象标为在途，交给下层，立即返回；在途期间对象归引擎，提交者不再改它。
4. 完成路径只有一个出口：引擎写入结果状态、清掉在途标记，然后在规定的上下文里调用一次完成回调。出错、取消、超时都走这个出口。
5. 回调返回之后，对象才重新归提交者（可重用、可释放）；少数设计（blk-mq 的 `RQ_END_IO_FREE`）由回调返回值告诉引擎谁来释放。
6. 取消作用在这个对象上：先置「拒绝新提交」标记，再让下层撤销，再等已启动的回调跑完（同步取消），或只发出取消通知、结果仍经回调送达（异步取消）。
7. 同步外观由引擎提供：在栈上放一个一次性完成信号，把它塞进回调上下文，提交后等待，超时则取消再返回（请求种类自带超时的除外，见「几个数之间要算得拢」）。
8. 多个子请求汇总到父请求：父对象持有份名清单和「剩余未完成数」，每个子请求完成记一份、减一；收口条件成立时（缺省是减到零）只收口一次，调用父的完成回调；缺省把子请求的第一个错误记到父对象。收口之后到的子结果只落记录，不改父的结论。

### 业务这边：要填的扩展点
| 扩展点 | 含义 | 必填 | 缺省时引擎怎么做 | 调用时机与上下文 |
|---|---|---|---|---|
| 请求填充 | 把目标、参数、回调、上下文写进对象 | 是 | 无 | 提交前，提交者自己的上下文 |
| 完成回调 | 收到结果后的业务处理 | 是（USB 入口强制） | 提交被拒，返回 `-EINVAL` | 完成时，引擎规定的上下文，通常不可睡眠 |
| 回调上下文 | 回调里取回业务对象的指针 | 否 | 空指针 | 随回调传入，由提交者负责在回调期间保持有效 |
| 各层私有区 | 每层自己的状态 | 由各层决定 | 引擎按声明的大小分配并清零 | 仅所属层读写 |
| 超时处理 | 超时到期后怎么收场 | 视引擎 | blk-mq、drm_sched 要求实现者给出，返回「已处理」或「继续等」 | 超时到期，引擎的定时上下文 |
| 对方的两个时限（迁移新增） | 都从提交算起：结果最晚何时定死（支付单有效期一类）；回调最晚何时还会发来（含重投） | 有外部回调、或超时记「未知」时是 | 无缺省；对方没给，就定一个自己认账的上限，过了转人工 | 配置期，`build()` 校验 |
| 查单请求与总窗口（迁移新增） | 记「未知」后由哪个请求接着查、最多查多久 | 超时记「未知」时是 | 无缺省 | 记「未知」之后 |
| 终态记录保留期（迁移新增） | 已终态的请求记录留多久才清 | 有外部回调时是 | 无缺省 | 清理任务 |
| 子请求个数上限与并发上限（迁移新增） | 一次最多拆几个、同时在途几个 | 拆单时个数必填 | 并发不限，按一批全发算 | 配置期与提交时 |
| 切分（迁移新增） | 一份活按什么切成几份：返回「份名 → 这一份的入参」 | 否 | 提交方自己逐个挂子请求，挂接时同样要给不重的份名；挂完才提交父请求，提交时清单封口 | 提交父请求时，发子请求之前 |
| 收口条件（迁移新增） | 全部回来、够 K 份、先到的一份 | 否 | 全部回来才算（最严的一种）；改成 K 份或先到一份时，缺省只有成功的份计数（会签里「同意」算成功，「驳回」算失败） | 每个子结果到达时，引擎判断 |
| 剩下的怎么办（迁移新增） | 提前收口时没回来的份：取消并等确认、放任但结果作废、等齐但不计入 | 收口条件不是「全部」时是 | 无缺省。还没发出的份：取消和放任都不再发，等齐照发。结论都在收口那一刻定死；父回调放任时立即调，取消时等确认（或确认时限到），等齐时等剩下的结束（或父超时到，仍按已定的结论） | 收口那一刻 |
| 合并（迁移新增） | 各份结果归成一个结论，如状态取最重、计数相加 | 否 | 第一个错误记到父；收口条件是「全部」时有一份没成功父就不算成功，另两种按成功份数够不够判 | 收口时，拿到按份名排好的整张清单 |
| 取消 | 撤销在途请求 | 否 | 引擎提供标准取消（置拒绝、撤销、等回调结束） | 取消方的上下文，可能要求可睡眠 |

### 设计旋钮
- **对象由谁分配和释放**：USB、crypto 由提交者分配，回调之后提交者可重用或释放（`drivers/usb/core/hcd.c:1630-1666` 先清 `hcpriv` 再调回调，所以回调里可以重新提交）；blk-mq 的 request 由引擎分配，私有区大小用 `cmd_size` 声明（`include/linux/blk-mq.h:541`）；io_uring 的请求由引擎分配；同步外观里请求是外观自己分配、等完再释放（`drivers/usb/core/message.c:51-93`，`usb_free_urb` 在末尾）。
- **完成回调的执行上下文**：USB 回调在原子上下文，文档写明 `NEVER SLEEP IN A COMPLETION HANDLER`（`Documentation/driver-api/usb/URB.rst:231`）；crypto engine 的完成入口断言在软中断里（`crypto/crypto_engine.c:55` `lockdep_assert_in_softirq`）；io_uring 把完成转回提交者任务（见第 4 节）；dma_fence 回调持锁、可能在中断里。选哪种，决定回调里能不能阻塞。
- **拆分与合并**：bio 用 `bio_chain` 把子 bio 挂到父 bio，父 bio 的回调等所有子 bio 完成才调用，第一个错误记到父（`block/bio.c:351-389`）。业务上对应「子单全完成才算完成」。
- **什么时候收口**：内核里查到的汇总大多是「全部」。提前收口查到两处沾边的。md raid1 开了 write-behind 时，只剩慢盘没写完、且已有盘写成（`drivers/md/raid1.c:532-533` 比较 `behind_remaining`），就先向上层报完成，慢盘接着写（放任），`R1BIO_Returned` 保证只报一次（`:535` 的 `R1BIO_Returned`）；一块都没写成时不提前，已有盘写成之后，别的快盘写失败也可能触发提前报成功。慢盘用自己那份数据拷贝（`drivers/md/raid1.c:1467` 的 `alloc_behind_master_bio`），上层收回缓冲后不受影响。dma_fence 数组留了「任一完成即算完成」的开关（`drivers/dma-buf/dma-fence-array.c:212` 的 `signal_on_any`），但本次查到树里建数组的调用处都传 `false`，只能算有接口、没人用。「够 K 份」的计数和提前收口后取消其余的，没找到对应物，按迁移新增写（参照 Flowable 的多实例完成条件、etcd 的过半、Spark 和 Flink 的推测执行）。
- **怎么合**：取最重的状态、计数相加这一类（Spring Batch 的 `DefaultStepExecutionAggregator`、`MaxValueFlowExecutionAggregator`）。「第一个错误」记哪一条随到达顺序变，成败结论不变；业务自己写合并时，到手的是同样几份、同样结果，结论就要相同（R16）。提前收口时哪几份到手本来就看先后（询价回三家就比价，比的是先回的三家）；缺省按成功份数判的成败不受影响。某一份的意见必须算进去的规则（会签里一票否决）不能提前收口，用「全部」。
- **取消的语义**：`usb_kill_urb` 是同步取消，返回时回调已结束，注释写明不能在中断上下文调用（`drivers/usb/core/urb.c:696-703`，`usb_kill_urb` 入口有 `might_sleep`，`:705`）；drm_sched 的 `cancel_job` 要求只 signal 完成信号、不得释放 job（`include/drm/gpu_scheduler.h:520-535` 的 `cancel_job` 注释）。
- **超时由谁管**：同步外观里由调用者给超时，到期后引擎先取消再返回 `-ETIMEDOUT`（`drivers/usb/core/message.c:68-85`）；blk-mq、drm_sched 由引擎的定时器触发实现者的超时回调，返回值决定重新计时还是收场（`include/linux/blk-mq.h:306-316` 的 `BLK_EH_DONE`、`BLK_EH_RESET_TIMER`；`drivers/gpu/drm/scheduler/sched_main.c:537-562` 的 `drm_sched_job_timedout` 调 `timedout_job`，返回 `DRM_GPU_SCHED_STAT_ENODEV` 时不重新计时，见 `:577-578`）。

### 落地时要定的事
这张卡是从内核总结的。内核进程不会中途消失，没有数据库事务，通常也只有一个实例，所以上面的流程没有提下面这几件事。业务系统落地时要逐项定下来。每一条都有检查器穷举给出的反例，见 [formal/X11-async-and-deferred.md](https://github.com/amwtke/x-shape/blob/master/formal/X11-async-and-deferred.md)。

| 要定的事或要补的要求 | 类别 |
|---|---|
| 判重的「查」和「写」必须是一步，不能分两步 | 落地时要定 |
| 写标记与做业务处理要在同一个事务里 | 落地时要定 |
| 先处理后写标记时，处理函数必须可重做 | 写扩展点的人要守 |
| 份名按什么定，切分清单落在哪 | 落地时要定 |
| 提前收口后剩下的份怎么办；放任或取消时已经发生的外部动作谁来查单、补偿 | 落地时要定 |
| 同一件事发给两处时，靠什么保证对外只认一份 | 落地时要定 |

上表第一行说的是本方挡重复回调。同一件事对方可能重发、受理的一方怎么认，看 [S54 幂等受理](S54-idempotent-receipt.md)。切开的活重跑时靠份名认出哪几份已经做成、只补确认没做成的和没发出的。哪几份成了记在本卡的清单里（R12）；一份内部分批做、要从中间接的，看 [S53 进度位点续做](S53-progress-cursor-resume.md)（每份一个部件名）。

**几个数之间要算得拢**。请求超时和同步等待时限、对方的时限、记录保留期、子请求超时，单看都合规，配在一起照样出事。内核里没有对应做法，都是迁移新增。

- **同步等待不能悄悄顶掉请求超时**。请求超时 30 秒、记「未知」，调用方 `await` 5 秒：到点就取消的话，30 秒那套永远用不上，异步取消下返回时还没有结论。要拿到结论，`同步等待时限 ≥ 请求超时 + 定时器误差`；更短只表示调用方不等了，返回回执号，不取消请求。第 7 步「超时则取消」只用于等待时限是唯一时限的请求（USB 同步外观就是这样：等不到就 `usb_kill_urb`，`drivers/usb/core/message.c:73-74`）。本卡要求每个种类都带超时（硬规则 1），所以业务系统里等待到点从不取消；想提前放弃，另外调取消。
- **「未知」后面要接查单**：`查单总窗口 ≥ 对方结果定死的最晚时间`。请求超时 30 秒，支付单有效 2 小时，用户第 40 秒付成功：第 30 秒只查一次得「支付中」就收手，之后到的成功回调又按 R10 不进完成回调，钱扣了订单永远不是已支付。「未知」不是结论，结论由查单请求的回调给；最后一次查询要发在结果定死之后（退避拉长了间隔也一样），窗口用完还查不出就转人工。查单请求自己超时只算这次没查到，窗口内接着查，不再另接查单。拆单父请求自己没有对方时限，按子种类里最长的算。
- **记录要比回调活得久**：`终态记录保留期 > 对方最晚回调时间 + 两边时钟偏差`。记录留 1 天，对方 3 天内都可能重投，第 2 天那次查不到记录，当成「未终态」业务就执行第二遍。查不到记录的回调一律不进业务回调，只记日志。
- **父超时要盖住所有批次**：`父超时 ≥ ⌈子请求个数上限 ÷ 并发上限⌉ × 子超时 + 停下确认时限 + 余量`（停下确认时限只在提前收口且选「取消并等确认」时有）。子种类不止一个时，子超时取最长的。100 个子请求限 10 并发、子超时 30 秒，要 10 批、最长 300 秒；父超时也写 30 秒，父已收场，后面几批照常扣款。父超时到了，未发的不再发，在途的取消；取消拦不住对方已经收到的请求，这些按结果未知查单，已成功的交补偿。
- **停下确认时限算进父超时**：询价 5 家、够 3 家、并发 5、子超时 30 秒，取消其余并最多等 20 秒确认。第 29 秒凑够 3 家，等确认可以等到第 49 秒；父超时配 30 秒，手里已经有结论，却按超时收场。父超时至少 50 秒再加余量。到了确认时限还没确认的份记「未知」、告警或查单，父按已定的结论回调。
- **K 不大于份数**：`1 ≤ K ≤ 实际份数 ≤ 子请求个数上限`。K 配 3，这一单只有两家供应商可询，永远凑不够，父一直挂到超时。上限在 `build()` 查，实际份数在提交时切完就查，不够就同步抛错。运行中失败太多、剩下的全成也不够 K 时，立即按「没凑够」收口（剩下的照样按声明处置），有「未知」的份时父也记「未知」；已经成功又带外部动作的份交补偿。
- **先到算数要算多发的那一份**：`下游容量 ≥ 峰值请求速率 × 每请求份数`。峰值每秒 100 笔、每笔发两处，下游要扛 200；两处是同一个限流 150 的下游时，多发本身就把它打满。子请求并发上限小于个数上限时，第二份排在第一份后面，先到算数等于没配，`build()` 抛出。放任的份直到真正结束或超时才归还并发名额。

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
| R9（迁移新增） | 外部系统的回调可能重复、乱序或迟到，完成入口必须先查请求是否已处于终态，已终态或查不到记录都不进业务回调；终态记录保留期要长过对方最晚回调时间 | 内核里由 R1 的原子标志代劳，业务系统没有这个保护 | 迁移新增，需在引擎里实现 |
| R10（迁移新增） | 超时后迟到的结果不得再触发完成回调；记成「未知」的要把迟到结果落记录、交给查单请求，查单总窗口要盖住对方结果定死的时间 | 内核里 `usb_kill_urb` 先 `atomic_inc(&urb->reject)` 置拒绝标志，再 `usb_hcd_unlink_urb` 并等回调结束（`drivers/usb/core/urb.c:708-717`），语义相近 | 迁移新增 |
| R11（迁移新增） | 拆单的父超时要盖住子请求分批跑完的最长时间加停下确认时限；父超时到了不再发未发的子请求，并取消在途的 | `bio_chain` 的父 bio 没有自己的时限可参照 | 迁移新增：`build()` 按第 2 节式子算，测试注入超时后断言不再发新子请求 |
| R12（迁移新增） | 切出来的每一份有稳定且不重的名字；清单第一次算好就落库，重跑照清单，只补确认失败的和没发出的；在途和「未知」的先查单，查明没做成才补；对方没有这一份的记录不等于没做成（请求可能还在路上、在队列里），要等过了对方的最长处理时间和消息保留期再认定，等不起的转人工。例外：这一份的结果行和业务写在同一个库，并且下面几条都成立的，不用等，换掉这一份的尝试号就可以重发：这一份的每次业务写都在同一个事务里核对尝试号，对不上整笔回滚，核对要把尝试号那一行锁到提交（先普通查一下再写不算，见 [S56 代次隔离](S56-generation-fencing.md) 硬规则 3、10）；记成功和最后一笔业务写在同一个事务里；写法是按键覆盖或唯一键插入，一份分几笔提交的只用覆盖，重做可能比上次少写几行的先删掉这一份的旧行；没有库外的动作（发消息、调别的系统）。换号用一条「结果不是成功才换」的条件更新：改到了，旧的那次再也写不进，当场算没做成；没改到就读结果行，已经成功的记做成，不重发。空清单、超过份数上限当场抛错 | 内核的 `bio_chain` 只认指针和剩余数，没有份名 | 迁移新增（参照 Spring Batch 的 `Partitioner`、`SimpleStepExecutionSplitter`）：提交时查重名和个数 |
| R13（迁移新增） | 父请求只收口一次，凑够、凑不够、超时走同一个出口；收口之后到的子结果只落记录，带外部动作的交查单或补偿 | md raid1 提前报完成后，靠 `R1BIO_Returned` 挡住第二次（`drivers/md/raid1.c:315` 的 `test_and_set_bit`） | 原子状态切换；内核只有这一处提前收口的例子 |
| R14（迁移新增） | 收口条件不是「全部」时，K 和剩下的处置都要写明；放任和取消的份不得再碰父请求或提交者的对象 | 放任一种见 `alloc_behind_master_bio`（`drivers/md/raid1.c:1467`）；取消其余的没找到 | 迁移新增：`build()` 查必填和 K 的范围 |
| R15（迁移新增） | 同一件事多发、先到算数时，对外的提交只认一份：子请求只读；或各份进同一个受理方（或共用一本判重账），按同一业务键判重；或提交动作留到父回调里做。发给两家各记各账的受理方，判重挡不住，只能用另两种 | 没找到对应物 | 迁移新增（参照 Spark、Flink 的推测执行）：`build()` 要求声明是哪一种，声明得对不对靠评审 |
| R16（迁移新增） | 合并函数照份名清单点名，缺的记「未回」；到手的是同样几份、同样结果时，换一种到达顺序，结论相同 | 内核的 `bio_chain` 记第一个错误，不做归并 | 迁移新增：引擎按份名排序后交给合并函数，测试打乱到达顺序 |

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
| 「按什么切成几份」 | 切分扩展点，返回份名到入参 |
| 「几个回来就算数」 | 收口条件（枚举），提前收口的带上剩下的处置 |
| 「结论怎么汇总」 | 合并扩展点 |
| 「发两处谁先回用谁」 | 收口条件取先到的一份，另声明多发为什么安全 |
| 「同时提供同步接口」 | 引擎提供的同步外观，业务不自己写等待 |

### 落地草图
以下是示意，不是定稿 API。
```java
RequestKind<PayReq, PayResult> PAY = RequestKind.<PayReq, PayResult>builder(Kinds.PAY_GATEWAY)
    .submit((ctx, req) -> gateway.send(req, ctx.completionToken()))      // 扩展点：发起，只许发起
    .onComplete((ctx, res) -> orders.onPayResult(ctx.get(Keys.ORDER_NO), res)) // 扩展点：完成回调，不得阻塞；「未知」不能记成已支付
    .completionExecutor(CompletionExecutor.ENGINE_POOL)   // 规定回调的执行上下文
    .timeout(Duration.ofSeconds(30), OnTimeout.COMPLETE_AS_UNKNOWN)
    .cancelMode(CancelMode.ASYNC_NOTIFY)
    .peerFinalWithin(Duration.ofHours(2))                  // 对方结果最晚何时定死
    .peerCallbackWithin(Duration.ofDays(3))                // 对方回调最晚何时还会来
    .followUp(Kinds.PAY_QUERY, Duration.ofHours(3))        // 「未知」后查单，窗口 ≥ 2 小时
    .retainDone(Duration.ofDays(4))                        // 终态记录保留期 > 3 天
    .build();                                              // 缺回调、缺超时、时限算不拢在此抛出

RequestKind<PayReq, PayResult> SUB_PAY = RequestKind.<PayReq, PayResult>builder(Kinds.SUB_ORDER)
    .submit((ctx, req) -> gateway.send(req, ctx.completionToken()))
    .childOnly()                                           // 只当子请求用：不设完成回调，结果交给父请求汇总（R8）
    .timeout(Duration.ofSeconds(30), OnTimeout.COMPLETE_AS_UNKNOWN)
    .cancelMode(CancelMode.ASYNC_NOTIFY)
    .peerFinalWithin(Duration.ofHours(2))
    .peerCallbackWithin(Duration.ofDays(3))
    .followUp(Kinds.PAY_QUERY, Duration.ofHours(3))
    .retainDone(Duration.ofDays(4))
    .build();

RequestKind<SplitReq, SplitResult> SPLIT = RequestKind.<SplitReq, SplitResult>builder(Kinds.ORDER_SPLIT)
    .children(SUB_PAY)                                     // 子请求种类；带完成回调的种类（如 PAY）挂不上来，build() 抛出
    .splitBy(req -> req.payReqBySubOrderNo())              // 扩展点：怎么切。份名 = 子单号，清单落库
    .maxChildren(100).childConcurrency(10)                 // 最多 10 批，每批子超时 30 秒
    .onAllComplete((ctx, results) -> orders.onSplitResult(ctx.get(Keys.ORDER_NO), results)) // 超时、有子单失败时也走这里，不能一律记成完成
    .onFirstError(FirstError.RECORD_ON_PARENT)
    .completionExecutor(CompletionExecutor.ENGINE_POOL)
    .timeout(Duration.ofMinutes(6), OnTimeout.COMPLETE_AS_UNKNOWN) // 6 分钟 > 10 × 30 秒
    .followUp(Kinds.SPLIT_QUERY, Duration.ofHours(3))
    .cancelMode(CancelMode.ASYNC_NOTIFY)
    .build();

RequestKind<QuoteReq, Quote> QUOTE_ONE = RequestKind.<QuoteReq, Quote>builder(Kinds.QUOTE_ONE)
    .submit((ctx, req) -> vendors.ask(req, ctx.completionToken()))
    .childOnly()
    .timeout(Duration.ofSeconds(30), OnTimeout.COMPLETE_AS_FAILED) // 询价只读，超时当没报价
    .cancelMode(CancelMode.ASYNC_NOTIFY)
    .peerFinalWithin(Duration.ofSeconds(30))
    .peerCallbackWithin(Duration.ofHours(1))
    .retainDone(Duration.ofHours(2))
    .build();

RequestKind<CompareReq, Best> COMPARE = RequestKind.<CompareReq, Best>builder(Kinds.QUOTE_COMPARE)
    .children(QUOTE_ONE)
    .splitBy(req -> req.quoteReqByVendorCode())            // 份名 = 供应商编号
    .maxChildren(5).childConcurrency(5)
    .join(Join.atLeast(3), Leftover.cancelAndWait(Duration.ofSeconds(20))) // 另两种：Leftover.abandon()、waitAndIgnore()
    .merge(byVendor -> Quotes.cheapest(byVendor))          // 扩展点：按份名给整张清单，没回的标「未回」
    .onComplete((ctx, best) -> quotes.onCompared(ctx.get(Keys.ORDER_NO), best)) // 没凑够 3 家也走这里
    .completionExecutor(CompletionExecutor.ENGINE_POOL)
    .timeout(Duration.ofSeconds(60), OnTimeout.COMPLETE_AS_FAILED) // ≥ 1 批 × 30 + 20 + 余量
    .cancelMode(CancelMode.ASYNC_NOTIFY)
    .build();

RequestKind<CreditReq, Score> CREDIT_ONE = RequestKind.<CreditReq, Score>builder(Kinds.CREDIT_ONE)
    .submit((ctx, req) -> bureau.query(req, ctx.completionToken())) // 只读查询
    .childOnly()
    .timeout(Duration.ofSeconds(3), OnTimeout.COMPLETE_AS_FAILED)
    .cancelMode(CancelMode.ASYNC_NOTIFY)
    .peerFinalWithin(Duration.ofSeconds(3))
    .peerCallbackWithin(Duration.ofHours(1))
    .retainDone(Duration.ofHours(2))
    .build();

RequestKind<CreditReq, Score> CREDIT = RequestKind.<CreditReq, Score>builder(Kinds.CREDIT_QUERY)
    .children(CREDIT_ONE)
    .splitBy(req -> Map.of("primary", req, "backup", req)) // 同一件事发两处，引擎按份各存一份入参
    .maxChildren(2).childConcurrency(2)
    .join(Join.first(), Leftover.abandon())                // 先到的成功结果算数
    .duplicateSafe(DuplicateSafe.READ_ONLY)                // 另两种：PEER_DEDUPES、COMMIT_IN_PARENT
    .onComplete((ctx, score) -> loans.onScore(ctx.get(Keys.ORDER_NO), score)) // 两份都失败也走这里
    .completionExecutor(CompletionExecutor.ENGINE_POOL)
    .timeout(Duration.ofSeconds(5), OnTimeout.COMPLETE_AS_FAILED)
    .cancelMode(CancelMode.ASYNC_NOTIFY)
    .build();

RequestHandle<PayResult> h = engine.submit(PAY, payReq, ctx); // 抛异常 = 回调不会被调用
Optional<PayResult> r = engine.await(h, Duration.ofSeconds(5)); // 同步外观；短于 30 秒，到点返回空（仍在途），不取消
```
### 定义构建期应检查的规则
- 每个请求种类必须有完成回调（`childOnly` 的除外）和超时策略，缺则 `build()` 抛出（R2、R6）。
- 声明了回调执行上下文为「不可阻塞」的种类，回调扩展点的类型不得带阻塞调用的句柄（R4，靠类型把可阻塞的客户端对象排除在 Context 之外）。
- 拆单种类必须声明子请求种类，子请求不得自带「汇总」回调（R8）。
- 取消模式与超时策略必须成对声明，且超时策略不得为空（R7、R10）。
- 同一请求种类只允许一种提交失败约定：抛异常，或一律经完成回调送出（R2）。
- 时限要算得拢（式子见第 2 节）：查单总窗口、终态记录保留期、拆单父超时任一条不满足，`build()` 抛出（R9、R10、R11）。超时记「未知」却没接查单请求、给了对方回调时限却没给保留期，同样抛出。有外部回调却两样都没声明的，`build()` 看不出来，靠验收查。
- 收口条件不是「全部」时：没给剩下的处置、K 小于 1 或大于个数上限、父超时盖不住停下确认时限，`build()` 抛出（R11、R14）。先到算数没声明多发为什么安全、并发上限小于个数上限，同样抛出（R15）。提交时切完清单就查：空、超上限、份名重复、份数小于 K，同步抛错，一份都不发（R2、R12）。

### 典型场景
- **支付网关异步回调**：发起支付是一个请求，网关回调到达时由引擎查请求是否已终态，未终态才调用完成回调；超时按「未知」收场并接查单请求，查到结果定死或转人工为止。
- **订单拆成多个子单**：每个子单一个请求，父请求持有剩余数，全部完成才通知主单，第一个失败记在主单上。
- **任务提交与回执**：提交即返回回执号，之后按回执号取消或查询；同步调用方用引擎的同步外观等待，不另写轮询。

## 6. 与其它构形的关系
- **与 S21 的区别**：S18 管一个请求从提交到完成的一生，对象的状态只有「在途、已完成、已取消」这几个固定节点，由引擎推进；S21 管一个对象上许多事件由谁、按什么顺序处理，对象的状态由唯一的消费者改。用法上，S18 的完成回调往往只是「生产一个事件」，真正改业务状态的是 S21 的消费者：回调里置位并唤醒，不直接改订单状态。反过来，S21 的消费者要发起外部调用时，发起的那一下是一个 S18 请求。
- **与 pipeliner**：pipeliner 处理的是记录流，关心的是一批批数据怎么经 Runner、Sink、Gate 流动、怎么保证幂等写入；S18 处理的是单个请求的一生，关心的是回调恰好一次、取消与超时。两者可以嵌套：pipeliner 的某个 Sink 要写外部系统，那一次写就是一个 S18 请求；Sink 的幂等要求（见 `survey/z00-existing-shapes.md` 6.1 第 8 条）对应 S18 的 R9，但 pipeliner 的幂等是为了重跑安全，S18 的 R9 是为了重复回调安全，来源不同。
- **与 statemachine**：状态机的转移由事件驱动，异步 Activity 的结果以事件形式回来，正是 S18 的完成回调的去处。statemachine 回答「状态怎么转」，S18 回答「外部调用的结果怎么可靠地回来」，S21 回答「谁来驱动转移」。
- **与 MyLuncher**：责任链是同步顺序执行；链上某一环如果需要异步结果，该环用同步外观包住 S18 请求即可，链本身不必改成异步。
- **常一起用的构形**：S21（完成事件进串行消费者）；S16 关闸排空（停机时先拒绝新提交，再等在途请求走完，对应 `usb_kill_urb` 的「先置拒绝、再等」）；S12 升级阶梯（超时后依次重试、切备用）；S53 进度位点续做（一份内部分批做、要从中间接）；S55 协作式停止（叫停长事并留下进度）；S19 边界兑现（回调里只记一笔，到安全边界再统一发通知）。
- **容易混淆的构形**：S20 事件通知链是产生方广播、不关心谁消费，没有「一个请求对应一次完成」的约束；S19 是延后兑现已发生的动作，不是等待外部结果。同一问题里的「工作项内嵌在所属对象里」（`delayed_work` 内嵌宿主，用 `container_of` 取回，`include/linux/workqueue.h:212-215`）是请求对象的轻量变体：它有回调和宿主，但没有结果状态和取消协议，只在业务里要「到点执行一件事」时借用其内嵌手法。

## 7. 给 coding agent 的约束
### 选型判据
- 业务文档出现「提交后稍后得到结果」「回调」「回执」「拆成子请求全部完成」「同步和异步两种调用」，选 S18。
- 业务文档的主语是某个实体上不断到来的各种事件（支付回调、退款、取消），选 S21；如果只是一次调用的结果，选 S18。
- 两者都出现时，先用 S18 定义每次外部调用，再用 S21 定义谁消费完成事件。

### 生成代码时的硬规则
1. 每个请求种类必须同时声明完成回调、超时策略和取消模式，缺一个在 `build()` 时抛出（只当子请求用的种类用 `childOnly` 代替完成回调）。
2. 提交方法失败只能抛异常，且抛出时完成回调不得被调用；不允许「抛异常的同时又回调失败」。
3. 完成入口只有一个方法，内部用原子状态（未终态到终态）保证只回调一次；出错、超时、取消都调用这个入口。
4. 完成回调里不得出现阻塞调用、远程调用、数据库长事务；需要这些就在回调里只写一个事件，交给 S21 的消费者。
5. 提交成功后，提交方不得再修改请求对象的任何字段；需要改参数就取消后重新提交。
6. 业务代码不得自己对异步接口写等待或轮询；同步调用只能用引擎的同步外观；外观的等待时限短于请求超时时，到点只返回「仍在途」，不得取消请求。
7. 子请求不得自设完成回调；汇总只能通过父请求的挂接方法；父超时按子请求分批跑完的最长时间加停下确认时限来定，超时后停发、取消在途（R11）。
8. 每一层只读写自己的私有区，私有区的键是该层的枚举常量。
9. 完成入口必须先判断终态，已终态或查不到记录的不进业务回调，记日志；记成「未知」的迟到结果还要落记录交给查单（R9、R10）。
10. 超时记「未知」的种类必须接查单请求；查单窗口和终态记录保留期按对方的时限来定，不得拍脑袋（R9、R10）。
11. 切分清单：份名稳定且不重，第一次算好就落库，重跑照清单只补确认失败和没发出的，「未知」的先查单，查不明的不补（对方没有记录不算查明，要等过了它的最长处理时间和消息保留期，或转人工）。结果行和业务写同库、每次业务写同事务核对尝试号（号那一行锁到提交）、记成功和最后一笔同事务、写法是覆盖或唯一键插入（分几笔提交的只用覆盖）、没有库外动作，这些齐了的，用「结果不是成功才换」换掉尝试号就可以立刻重发，换不动的读结果行；缺一样照前面的办。空清单、超过个数上限当场抛错（R12）。
12. 收口条件缺省是「全部」。改成够 K 份或先到一份，必须写明剩下的怎么办；父只收口一次，迟到的结果只落记录；放任和取消的份用自己的那份入参（R13、R14）。
13. 先到算数必须声明对外提交为什么只认一份；自写的合并函数照份名清单点名，同样几份结果换到达顺序结论相同（R15、R16）。

### 验收办法
- 对每个请求种类，用测试替身分别触发成功、失败、超时、取消，断言完成回调各调用恰好一次。
- 对同一请求重复投递两次外部回调，断言业务回调仍只有一次；用假时钟拨到第 3 天（清理任务跑过）再投一次，仍只有一次，而且日志记的是「已终态」，不是「查不到记录」。
- 请求超时 30 秒、对方第 40 秒才回成功：`await` 5 秒到点时断言没有发出取消；最终订单经查单记成已支付；对方拖到快 2 小时才成功，结果也一样。
- 提交时让引擎拒绝（回调为空、重复提交），断言抛出异常且回调次数为零。
- 取消与完成并发（循环多次），断言回调次数始终为一。
- 拆单场景：N 个子请求乱序完成，断言父回调恰好一次，并带第一个错误。100 个子请求、并发 10、每个拖满近 30 秒，断言父不超时；父超时配 30 秒时 `build()` 抛出。
- 够 K 份：5 家询价 K=3，让 3 家先回，断言另两家收到取消、父回调一次；之后让另两家报更低价，结论不变。让 3 家失败，断言不等父超时就按「没凑够」收场。只给 2 家，提交抛错、一份没发。父超时配 30 秒、停下确认 20 秒时 `build()` 抛出。
- 先到算数：两份几乎同时返回（循环多次），断言父回调一次、对外提交一次。
- 切分与合并：收口条件是「全部」时打乱到达顺序结论相同；失败一份后重跑，只有那一份被再次发出，总数和一次跑成一样；让一份停在「未知」后重跑，查明之前它不被再次发出。同库并且每次业务写都核对尝试号的：换掉尝试号后立刻重发，再让旧的那次迟到写入，断言它被拒、结果只有新的一份；让旧的那次过了核对、停在提交之前换号，断言换号等它提交完、读到成功后不重发。把其中一次写改成不核对尝试号，断言评审能指出来（`build()` 看不到写法）。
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
- **2026-12-28 补了参数之间的约束**：原来同步等待时限（草图 5 秒）和请求超时（30 秒）谁管没写，5 秒到点会按固定流程第 7 步取消请求；超时记「未知」后没说查单查多久，第 40 秒的成功回调会被丢；终态记录保留期没提，留 1 天、对方重投 3 天时业务会执行两遍；拆单草图没有超时和取消模式，过不了本卡自己的 `build()` 检查，父超时与子超时也没有关系（100 个子请求、限 10 并发要 300 秒）。第 2 节加了「几个数之间要算得拢」和四行扩展点；就地改了固定流程第 7 步、R9、R10、硬规则 6、7、9，新增 R11、硬规则 10；改了第 5 节草图（含原来不看结果状态就 `markPaid`）、构建期规则、典型场景和验收办法。这些约束都是迁移新增；内核证据只有一条：同步外观只有调用者给的一个时限，到点就 `usb_kill_urb`（`drivers/usb/core/message.c:73-74`）。扫描报告另提到超时回调可以一直返回「继续等」没有上限，本次没改（请求超时与再等的上限见 S36）。独立核对（另一位重算了式子和反例）：查出 10 处，其中 4 处是错（拆单草图超时也会 `markDone`；验收第 3 天重投那条测不出保留期太短；只盖住查单总窗口、不要求最后一次查询发在结果定死之后，仍会漏掉成功；父超时取消掉的在途子请求没说要查单），已改。
- **2026-12-28 补了切分、收口条件、合并三个扩展点**（都可选，缺省是调用方自己挂子请求、全部回来、第一个错误记到父）：改了固定流程第 8 步、第 2 节的表和式子、R11、硬规则 7，新增 R12 到 R16、硬规则 11 到 13。切分和归并的证据来自 Spring Batch 6.1.1（分片步骤、流程分叉汇总、远程分块）；「够 K 份」「先到算数」Spring Batch 没有，参照 Flowable、etcd、Spark、Flink，这四个项目本次没有回源核对。内核里的对应物薄：md raid1 的 write-behind 只对上「提前收口、放任其余、只报一次」，它的条件是「只剩慢盘」，和按个数凑够 K 不是一回事；`signal_on_any` 在树里查到的调用处都传 `false`（`drivers/gpu/drm/xe/xe_vm.c:3227-3228` 的 `dma_fence_array_init` 是其中一处）。提前收口后取消其余、按 K 计数、先到算数的提交只认一份、份名重跑，内核里没找到，只搜了块层、md、dma_fence，别处可能有漏。`dma_fence_wait_any_timeout`（`drivers/dma-buf/dma-fence.c:887`）是等任一个，属于等待手段，没有算作对应物。
- **独立核对（2026-12-28，收口条件一轮）**：`cite_check.py` 四项为 0；回源看了 raid1、dma_fence_array 两处，Flowable、etcd、Spark、Flink、Spring Batch 对应类。说法按源码改写 1 条：md raid1「失败不触发提前收口」不对，条件只要求已有盘写成，之后快盘写失败也会走到同一判断（`drivers/md/raid1.c:532-533`）。卡内改了：R12、硬规则 11 原写「只补没成功的」，会把「未知」的份重发（Spring Batch 遇到 `UNKNOWN`、`STARTED` 的分片拒绝重启，重跑时名字是重新取的，本卡落库清单更严）；R16 原要求换到达顺序结论相同，和「回三家就比价」冲突，改成同样几份结果时相同，并写明一票否决不能提前收口；R15 的受理方判重限定在同一个受理方；「等齐但不计入」原来和「放任」分不清，补了三种处置下父回调何时调、父超时撞上已定结论怎么办；手工挂子请求要先封口；没凑够时已成功的份要补偿；先到算数的并发上限改按个数上限比（`build()` 不知道实际份数）；硬规则 1 给 `childOnly` 开口；草图补 `CREDIT_ONE` 声明，给子请求种类补对方时限和保留期。内核对应物另看了两处，都不算：`IORING_OP_LINK_TIMEOUT` 是工作和定时器二者先到先算、撤掉另一个，属于超时与完成的竞争（`io_uring/timeout.c:350` 的 `io_link_timeout_fn`）；带计数的 `IORING_OP_TIMEOUT` 数够若干个完成事件就完成，不管成败，也不处置其余（`io_uring/timeout.c:616` 的 `target_seq`）。「够 K 份」「先到算数」维持迁移新增。
- **2026-12-28 试写回写**：Spring Batch 那一批的试写（按分行切开分头算那道题）指出，R12 要求超时的份等够了再判，可结果行和业务写同库、每次业务写都在同一事务里核对尝试号时，换掉尝试号以后旧任务写不进，等不等都一样。写成 R12 的例外，带三个前提（写入全走核对、写法是覆盖或唯一键插入、没有库外动作），硬规则 11 和验收跟着改。迁移新增，出处是[那一批的例子页](https://github.com/amwtke/x-shape/blob/master/archs/spring-batch/x11/S18-split-and-aggregate.md)规则 9，在内存替身上跑过；拦旧写的道理和 [S56 代次隔离](S56-generation-fencing.md)是同一个。没有进形式检查。
- **2026-12-28 查重回写**：第 2 节末指向 S53 的那句改清楚：哪几份成了记在本卡的清单里，一份内部从中间接才看 S53（每份一个部件名）；第 6 节「常一起用」里 S53 那句跟着改。独立核对后把 R12 的例外收窄：号那一行锁到提交、记成功和最后一笔业务写同事务、换号不盖掉已经成功的、分几笔提交的只用覆盖（硬规则 11、验收跟着改）。依据是同一页例子的规则 11 和第 7 节的落库写法，那里只在内存替身上跑过。没有进形式检查。
