<!-- 由 tools/build_skill.py 从 shapes/S48-concurrency-permits.md 生成，不要手改。原文：https://github.com/amwtke/x-shape/blob/master/shapes/S48-concurrency-permits.md -->

# S48 并发名额（Concurrency Permits）

> **一句话**：同一时刻最多 N 个在做：进来先占一个名额，占不到就有限地等或当场拒，做完（不管成败）一定归还；N 等于 1 就是「同一时刻只许一个」。
> **属于**：[X13 限额与流控](X13-limits-and-backpressure.md)｜**填补的空白**：配额背压（限在做个数的一半；记账见 S26，积压见 S27）｜**证据**：5 个独立子系统（块层请求标签连同建在它上面的 SCSI、SUNRPC 请求槽位、工作队列、FUSE 后台请求、USB 驱动的在途写请求），置信度 高。「占上、归还、归还时叫醒下一个」各家一致；「限时等」只有 USB 这一家里的 usbtmc 驱动有，「排队也有上限」只有 FUSE 做到软的上限；「占着不还能被发现」只有块层、FUSE、SUNRPC 能按单个请求计时
> **来源笔记**：2026-12-25 对照 Spring 四个项目的源码时归出（`archs/spring/x13/S48-concurrency-throttle.md`、`archs/spring-boot/x13/S48-one-at-a-time.md`、`archs/spring-security/x13/S48-concurrent-session-limit.md`、`archs/spring-cloud/x13/S48-one-per-name.md`），再回 Linux 7.0 源码找到对应做法后升格

## 1. 什么时候用

- 业务文档写「导出报表最多同时 5 个，多的排队」。
- 写「调支付渠道，对方只许 20 个在途请求，第 21 个最多等 2 秒再回系统忙」。
- 写「同一账号最多两台设备同时在线，超了拒绝新登录或踢掉最久没动的」。
- 写「全量对账包很吃磁盘，同时只许导一个」。
- 写「三台机器都配了夜间任务，同一时刻只许一台在跑」。

**不适用的情况，以及容易混淆的构形**

- 限「每秒多少次」「当天最多多少次」：额度随时间自己补回来、用完不归还，用 **S47 按键限速**。
- 占的量有大有小（额度、字节），要逐层记到上级，超了就拒：用 **S26 层级配额记账**。本卡是一层、每次占一个、可以等。
- 看的是积压了多少、要让生产方停一停再放开：用 **S27 双水位背压**。本卡看的是在做的个数。
- 只是要「拿了一定要还」，没有个数上限、也没有「满了怎么办」：用 **S09 作用域资源**。本卡的归还正是那条纪律，多出来的是上限和占不到时的办法。
- 进程内两个线程互斥改一份数据的普通锁：没有「满了怎么办」这层策略，不用套这张卡。

## 2. 构形

### 框架这边：固定的流程（业务代码不能改）

1. 进入之前申请名额：有空的就占上。判断有没有空和占上是一步。
2. 没空：按事先定的办，当场拒、限时等，或者排队。排队的队和等的时间都要有上限。
3. 占到了才做事。占不到走拒绝的路，这条路上不归还。
4. 做完、失败、超时、被取消，每条出口都归还，恰好一次。活交给别人接着做的，由接手的那一方在做完时还。
5. 归还时把名额交给等着的下一个，或者叫醒它。
6. 占着不还的要能被发现（占用有期限，或者能巡检）。发现超时不等于可以把名额收回来另给别人。

### 业务这边：要填的扩展点

| 扩展点 | 含义 | 必填 | 缺省时引擎怎么做 | 调用时机与上下文 |
|---|---|---|---|---|
| 被保护的操作 | 占到名额后做的事 | 是 | 无缺省 | 第 3 步，每占到一次调一次 |
| 名额数 | 同时最多几个 | 是 | 不给缺省；不许「不配就是不限」；多实例按实例均分的另给实例数峰值 | 启动时读入并校验；允许运行中改的另说 |
| 占不到怎么办 | 拒；限时等；进有界的队（分了组的另给全闸排队总数） | 是 | 建议缺省当场拒 | 第 2 步 |
| 分组键 | 按什么各有 N 个（账号、下游、任务名） | 否 | 全局一组 | 第 1 步算出是哪一组 |
| 超时发现 | 占多久算异常，发现了做什么 | 否 | 只告警，不收回名额 | 第 6 步，由定时器或巡检调 |
| 租期和续约间隔 | 名额放共享存储时：占位多久过期、多久续一次（和上一行的占用时限是两个数）；连同容得下丢几次续约、余量、单次续约时限 | 多台共用时必填 | 不给缺省 | 占上之后到归还之前，由引擎按间隔续 |

### 设计旋钮

- **满了怎么办**：当场拒（监听队列满了丢掉新连接，`sk_acceptq_is_full`，`net/ipv4/tcp_input.c:7679`）；拒和等由调用方选（块层带 `BLK_MQ_REQ_NOWAIT` 就直接返回，`block/blk-mq-tag.c:162`；USB 示例驱动非阻塞打开的用 `down_trylock` 返回 `-EAGAIN`，`drivers/usb/usb-skeleton.c:384-385`）；只排队不拒（工作队列挂到 `inactive_works`，`kernel/workqueue.c:2370`；SUNRPC 睡到 `xprt->backlog`，`net/sunrpc/xprt.c:1662`）。定时任务上一次没跑完又到点的几种处置见 [S57 按时刻表触发](S57-schedule-trigger.md)。
- **等多久**：块层不限时，`io_schedule` 睡到有空（`block/blk-mq-tag.c:191`）；FUSE 可被杀死打断（`TASK_KILLABLE`，`fs/fuse/dev.c:211`）。限时等少见：usbtmc 驱动同步写时用 `down_timeout` 等名额（`drivers/usb/class/usbtmc.c:1174`），超时回 `-ETIMEDOUT`；原语本身是 `down_timeout`（`kernel/locking/semaphore.c:196`）。
- **名额是什么**：一个计数（FUSE 的 `active_background`，`fs/fuse/dev.c:445`），还是有编号的槽位（块层标签是位图里的一位，SUNRPC 的槽位是一个 `rpc_rqst` 对象，`net/sunrpc/xprt.c:1776` 归还到 `xprt->free`）。要用编号去认结果或去重的选后者。
- **等的人谁先**：归还时直接交给队首（`xprt_wake_up_backlog` 经 `rpc_wake_up_first` 把槽位塞给它，`net/sunrpc/xprt.c:1680`），新来的插不了队；只叫醒、让它自己再抢（块层醒来重新 `__blk_mq_get_tag`，`block/blk-mq-tag.c:180`），新来的可能抢在前面。
- **N 能不能改、调小怎么办**：工作队列直接改数，之后按新数比较，在做的自己做完降下来（`workqueue_set_max_active`，`kernel/workqueue.c:6048`）；FUSE 改完马上重算 `fc->blocked`（`fs/fuse/control.c:134`）；块层从 sysfs 改深度时先 `blk_mq_freeze_queue`，等在途的做完才改（`block/blk-sysfs.c:122`）；SCSI 直接 `sbitmap_resize`（`drivers/scsi/scsi.c:232`），只改深度（`sb->depth = depth`，`lib/sbitmap.c:153`），超出新深度的在途位不再参与查找，调小后短时间内实际在做的可能超过新数。
- **按键各 N 个**：按 CPU 的工作队列每个 CPU 各有 N 个（`pwq->nr_active` 比 `max_active`，`kernel/workqueue.c:1737`）；不绑 CPU 的队列是把一个 N 按各节点的 CPU 数分下去，每份不低于 `min_active`（`clamp`，`kernel/workqueue.c:1627-1629`），加起来可能略超 N；几个队列共用一组标签时，`hctx_may_queue`（`block/blk-mq.h:403`）按活跃使用者数 `users` 给每个分一份（`block/blk-mq.h:434`）。同一账号几个在线的，还要定满了拒新的还是踢最旧的。
- **几道闸**：SCSI 一条命令要依次过设备、目标、主机三道，后一道不过就把前面占的退掉（`drivers/scsi/scsi_lib.c:1858-1866`）。其中设备、目标两道按个数限；主机这道函数里看的是主机有没有被停住（`host_blocked`，`drivers/scsi/scsi_lib.c:1463`），不比个数。

### 落地时要定的事

这张卡的内核证据都在一台机器的内存里，名额跟着机器一起消失。业务系统要逐项定下面几件。

| 要定的事 | 各选项的后果 |
|---|---|
| 状态放内存还是落盘 | 内存：快，重启清零，各实例各数各的。共享存储（库表、缓存）：上限是全局的，每次占还多一次远程写，存储挂了要定是拒还是放行（放行就等于没有上限） |
| 进程中途没了，回来怎么办 | 内存版：名额随进程消失，但它发出去的外部调用可能还在对方跑。落盘版：名额行留着，不带期限就永远占住；带期限会自动放出来，但过期不能证明原来那个停了（见 S37） |
| 和数据库事务什么关系 | 占名额单独提交：别人立刻看得见，做事失败要显式归还。占名额和业务写在同一事务：回滚即归还，但提交前别人看不见占用，要靠行锁或唯一键挡住并发，且事务会跟着活一样长 |
| 多个实例同时跑 | 每个进程各算各的：实际上限是 N 乘实例数。共用一份：数和占必须是存储里的一次条件写入。按实例均分 N：不用远程调用，实例数一变就要重分；每份取 `⌊N / 实例数峰值⌋`（向下取整，峰值算上滚动发布时新旧并存的），N 比峰值小就不能均分。共用一份的，N 也和在用数放在一处，不然调小时旧实例还按旧 N 放行 |
| 超时的活怎么办 | 只告警：名额一直占着，上限守得住。标记超时但等它真退出再还：调用方先拿到结果。到点就另放名额：实际在跑的会超过 N |

**几个数之间要算得拢**。租期、续约间隔、等名额时限、排队人数上限，每个单看都合规，配在一起照样出事。

- 占位是租约，活跑多久都靠续约撑着，不靠把租期配长：`（容得下丢的次数 + 1） × 续约间隔 + 余量 ≤ 租期`，单次续约时限短于续约间隔（S37）。反例：名额 1，租期 10 分钟不续，对账要跑 25 分钟，占用时限 30 分钟；第 11 分钟第二台抢到开跑，两台同时跑，告警还没到点。占用时限只管告警，到了照样续；续不上的自己停手。
- 持有者死了，最坏过 `租期 + 两次尝试的间隔` 才有人接手，这个数要在业务容得下的空档之内。反例：为了不续约把租期配成 26 小时，每天 2:00 触发，2:05 进程被杀，第二天 2:00 占位还在，又丢一晚。每天只试一次的，当晚那次本来就没人补，要补得另加触发。
- 失联的持有者被别人接手后，它发出去的调用可能还在跑，在途数会暂时超过 N；R13 挡得住它写入，挡不住个数。对方有硬的在途上限时，N 要留出余量。
- 排得上的大约只有 `名额数 × 等名额时限 ÷ 做一件事的常见耗时` 个，排队人数上限别超过它：名额 1、等 10 秒、一次 5 分钟，算出来不到 1，队里放 20 个几乎全超时，改成当场拒。同步调用还要 `等名额时限 + 操作自己的时限 ≤ 调用方剩下的期限`（S36）。
- 分组时「每组最多排几个」管不住总数（1 万个账号各排 20 个就是 20 万个在等），另给全闸排队总数；同步等的，在做加在等的总数要明显小于接请求的线程数。

## 3. 唯一写法规则

| 编号 | 规则 | 内核证据 | 内核里谁来检查 |
|---|---|---|---|
| R1 | 判断有没有空和占上是一步做完，不许先数后占；判有没有空用「在用数小于上限」，不用「不等于上限」（上限调小后在用数可能比上限大） | 不绑 CPU 的工作队列用 `atomic_try_cmpxchg_relaxed` 循环（`kernel/workqueue.c:1710-1713`），按 CPU 的在 `pool->lock` 里比（`lockdep_assert_held`，`kernel/workqueue.c:1731`）；SUNRPC 在 `reserve_lock` 里比 `num_reqs` 和 `max_reqs`（`net/sunrpc/xprt.c:1708-1709`）；FUSE 在 `bg_lock` 里比较后 `active_background++`（`fs/fuse/dev.c:439-445`）；信号量在自旋锁里比 `sem->count`（`kernel/locking/semaphore.c:203`） | 原子操作和锁 |
| R2 | 占不到就不做事，这条路上也不归还；等的人放弃和名额交到它手里要一起判，已经交到手里的，走放弃那条路也要归还 | USB 示例驱动占失败跳到 `exit`，越过 `up`（`drivers/usb/usb-skeleton.c:381`、`:386`），占到之后的失败才走会归还的 `error`（`drivers/usb/usb-skeleton.c:462`）；SCSI 按退到哪一层分标号 `out_dec_host_busy`、`out_put_budget`（`drivers/scsi/scsi_lib.c:1913-1919`） | 仅约定 |
| R3 | 每个占到的名额恰好归还一次，手里有没有名额要有记号 | 工作队列只给没带 `WORK_STRUCT_INACTIVE` 的减计数（`kernel/workqueue.c:2021-2022`）；SCSI 还完把 `cmd->budget_token` 置 `-1`（`drivers/scsi/scsi_lib.c:409-410`）；SUNRPC 先 `task->tk_rqstp = NULL` 再 `free_slot`（`net/sunrpc/xprt.c:1990-1992`），进来时 `req == NULL` 不碰槽位（`net/sunrpc/xprt.c:1967`）；块层引用计数归零才 `__blk_mq_free_request`（`block/blk-mq.c:829-830`） | 大多仅约定。块层只查标签越界（`BUG_ON`，`block/blk-mq-tag.c:234`）；信号量多 `up` 一次只是 `sem->count++`，没有上限可查（`kernel/locking/semaphore.c:230`） |
| R4 | 活是异步做的，名额在完成处还；提交不出去的当场还 | USB 示例驱动的完成回调 `up(&dev->limit_sem)`（`drivers/usb/usb-skeleton.c:356`），提交失败在本函数里还（`drivers/usb/usb-skeleton.c:462`）；usbtmc 也是回调里 `up`（`drivers/usb/class/usbtmc.c:1114`）；工作项执行完或被取消都调 `pwq_dec_nr_in_flight`（`kernel/workqueue.c:3345`、`:2151`） | 仅约定 |
| R5 | 归还的同时处理等待者：交给它或叫醒它。直接交给下一个之前先和现在的上限比（R7）；上限调大、过期收回名额时也要叫醒等待者 | `xprt_free_slot` 先试 `xprt_wake_up_backlog`，没人等才放回空闲表（`net/sunrpc/xprt.c:1773-1776`）；`pwq_dec_nr_active` 接着 `pwq_activate_first_inactive`（`kernel/workqueue.c:1976`）；`fuse_request_end` 接着 `flush_bg_queue`（`fs/fuse/dev.c:499`）；`sbitmap_queue_clear` 调 `sbitmap_queue_wake_up`（`lib/sbitmap.c:699`） | 归还和叫醒写在同一个函数里，调用方绕不开。块层攒够 `wake_batch` 个才叫一次（`lib/sbitmap.c:627`） |
| R6 | 名额数在建立时校验，非法值不许带病运行 | `blk_mq_alloc_tag_set` 对 `queue_depth` 为 0 返回 `-EINVAL`（`block/blk-mq.c:4851-4852`），超过上限削到 `BLK_MQ_MAX_DEPTH`（`block/blk-mq.c:4862-4865`）；工作队列 `wq_clamp_max_active` 越界时告警并夹到范围内（`kernel/workqueue.c:5650-5654`） | 启动时校验 |
| R7 | 调小名额不收回在做的，降下来之前不放新的 | 按 CPU 的工作队列比较 `pwq->nr_active < READ_ONCE(wq->max_active)`（`kernel/workqueue.c:1737`）；FUSE 把 `fc->blocked` 设成 `num_background >= max_background`（`fs/fuse/control.c:134`）。反例：SCSI 直接缩位图（`sbitmap_resize`，`drivers/scsi/scsi.c:232`），超出新深度的在途位不挡新的 | 仅约定 |
| R8 | 超时只算发现：名额等活真结束了才还 | 块层超时调驱动的 `timeout`（`block/blk-mq.c:1663`），回 `BLK_EH_DONE` 表示驱动自己负责完成，否则调 `blk_add_timer` 重新计时（`block/blk-mq.c:1669`）；核心不替它还标签。反例：SUNRPC 的软调用超时就结束任务（`__rpc_call_rpcerror`，`net/sunrpc/clnt.c:2556`），槽位随之放掉，对方可能还在处理 | `WARN_ON_ONCE` 查返回值（`block/blk-mq.c:1666`） |
| R9 | 等待时间和排队长度都要有上限；分了组的，排队长度还要有全闸总数 | 限时等只见于 usbtmc（`down_timeout`，`drivers/usb/class/usbtmc.c:1174`）；排队长度只有 FUSE 有软上限（`fc->blocked`，`fs/fuse/dev.c:743-744`） | **迁移新增**，依据 `archs/spring/x13/S48-concurrency-throttle.md`。检查办法：同时打进远超上限的请求（分了组的用很多个键一起打），在等的总数不超过定的数，超时的拿到错误 |
| R10 | 按被保护的资源建闸，所有入口共用一个 | 内核里名额挂在资源对象上（`sdev->budget_map`、`xprt->free`），不是挂在调用点上 | **迁移新增**，依据同上。检查办法：闸只在装配处创建 |
| R11 | 拿不到抛专门的异常，和执行失败分得开 | 块层返回 `-EWOULDBLOCK`（`block/blk-mq.c:696`），USB 示例驱动返回 `-EAGAIN` | **迁移新增**（业务侧的异常类型），依据 `archs/spring-boot/x13/S48-one-at-a-time.md`。检查办法：拒绝路径上没有「记日志后继续执行」 |
| R12 | 同一调用链里不再进同一个闸（会自己等自己） | 内核里没有对应的检查 | **迁移新增**，依据 `archs/spring/x13/S48-concurrency-throttle.md`。检查办法：被保护的操作里不出现对同一个闸的调用 |
| R13 | 多台共用时占位带租期和持有者编号，活跑多久就续多久，续不上的自己停手；释放要编号对上；过期接手要有挡住旧持有者写入的办法（见 [S56 代次隔离](S56-generation-fencing.md)） | 内核里没有对应物：都是单机 | **迁移新增**，依据 `archs/spring-cloud/x13/S48-one-per-name.md`。检查办法：活跑过租期，别人仍占不到；旧持有者调释放，新占位还在；让旧的卡住再醒来，写不进去 |

## 4. 内核实例
<!-- example:begin -->
源码走读（框架的固定流程、一个实现者写了什么、写错了谁来拦；代码逐字摘录并经脚本核对）：[examples/S48-concurrency-permits.md](https://github.com/amwtke/x-shape/blob/master/shapes/examples/S48-concurrency-permits.md)
<!-- example:end -->


| 子系统 | 引擎在哪 | 扩展点是什么 | 规模 | 证据 |
|---|---|---|---|---|
| 块层请求标签 | `blk_mq_get_tag`（`block/blk-mq-tag.c:137`）、`blk_mq_put_tag`（`block/blk-mq-tag.c:228`） | 驱动填 `queue_depth` 和 `queue_rq`、`timeout`（例如 null_blk 的 `null_mq_ops`，`drivers/block/null_blk/main.c:1748-1752`） | `rg "struct blk_mq_ops [a-z0-9_]+ = \{" drivers block \| wc -l` 得 45 | 步骤 1、2（拒或不限时等）、3、4、5、6 |
| SCSI（建在块层上，不单独计） | `scsi_dev_queue_ready`（`drivers/scsi/scsi_lib.c:1368`） | 低层驱动给队列深度，经 `scsi_change_queue_depth` 改（`drivers/scsi/scsi.c:217`） | 没数 | 拿不到不睡，`token < 0` 就返回 `-1`，请求留在队列里（`drivers/scsi/scsi_lib.c:1377-1378`） |
| SUNRPC 请求槽位 | `xprt_alloc_slot`（`net/sunrpc/xprt.c:1732`）、`xprt_release`（`net/sunrpc/xprt.c:1962`） | 传输实现给上限（`max_reqs`，`net/sunrpc/xprt.c:1837`），并在操作表里指定占还函数 | `rg -n "\.alloc_slot\s*=" net/sunrpc \| wc -l` 得 6 | 步骤 1、2（只排队）、3、4、5；步骤 6 是等回应的超时（`rpc_sleep_on_timeout`，`net/sunrpc/xprt.c:1265`），软调用到点结束任务（`RPC_IS_SOFT`，`net/sunrpc/clnt.c:2537`），硬调用继续重试、槽位不放 |
| 工作队列 | `__queue_work`（`kernel/workqueue.c:2260`）里占上或挂到 `inactive_works`（`kernel/workqueue.c:2370`），`pwq_dec_nr_active` 归还 | 使用者给工作函数和 `max_active` | `rg -l "workqueue_set_max_active\(" --glob '*.c' \| wc -l` 得 3（含定义所在文件，那里还有一个 sysfs 写入口；另两个是 btrfs 文件） | 步骤 1、2（只排队）、3、4、5。缺单个名额的 6 |
| FUSE 后台请求 | `flush_bg_queue`（`fs/fuse/dev.c:435`）、`fuse_request_end`（`fs/fuse/dev.c:497-499`） | 用户态文件系统在初始化应答里给 `max_background`（`fs/fuse/inode.c:1269-1270`） | 一处 | 步骤 1 到 5 齐；步骤 6 靠可选的请求超时，过期就中断整个连接（`fs/fuse/dev.c:125-126`） |
| USB 驱动的在途写 | 示例 `skel_write`（`drivers/usb/usb-skeleton.c:359`）与 `skel_write_bulk_callback`（`drivers/usb/usb-skeleton.c:332`）；同一套写法的真实驱动 usblcd（`sema_init`，`drivers/usb/misc/usblcd.c:331`）、usbtmc（`sema_init`，`drivers/usb/class/usbtmc.c:180`） | 没有，整段流程就写在各驱动里（示例的 `WRITES_IN_FLIGHT` 是 8，`drivers/usb/usb-skeleton.c:43`） | 看了三处，没有全树数 | 步骤 1 到 5（usbtmc 的 2 能限时等）。缺 6 |

**怎么数独立子系统**：块层和 SCSI 合成一家，加 SUNRPC、工作队列、FUSE、USB 驱动，共 5 家。USB 的几个驱动写法同源，合算一家；示例文件 `usb-skeleton.c` 本身没有接进 `drivers/usb` 的 Makefile，这一家靠 usblcd、usbtmc 两个真实驱动站住。监听队列不另算：`sk_acceptq_is_full`（`include/net/sock.h:1097-1099`）数的是握手完、还没被 `accept` 接走的连接，接走时调 `sk_acceptq_removed`（`include/net/request_sock.h:208`），是「队列长度上限加当场拒」，不是「在做的个数」；而且判断用的是 `>`，注释写明有意如此，实际能到上限加一。

**没有一家把六步按卡里的要求走全**：第 2 步的限时等只有 usbtmc 有，队列上限只有 FUSE 的软线；第 6 步能按单个请求计时的是块层（超时工作项用 `blk_mq_check_expired` 遍历在用的标签，`block/blk-mq.c:1762`）、SUNRPC（等回应的超时）和 FUSE（发现了是中断整个连接）。归还恰好一次靠各家自己的写法，没有通用的检查（R3）。

**FUSE 的上限分两层**：正在交给用户态的个数由 `active_background < max_background` 守住；后台请求的总数（排队加在途）靠 `fc->blocked` 让新来的等（`fs/fuse/dev.c:743-744`），但带 `args->force` 的请求不经过这道门（`fs/fuse/dev.c:759-764`），所以总数和队列长度只是软线。

### 最小真实示例

`skel_write`（`drivers/usb/usb-skeleton.c:359`）里进门这一段（摘自第 378 到 388 行）：一个设备最多 8 个在途的写。

```c
if (!(file->f_flags & O_NONBLOCK)) {
	if (down_interruptible(&dev->limit_sem)) {
		retval = -ERESTARTSYS;
		goto exit;
	}
} else {
	if (down_trylock(&dev->limit_sem)) {
		retval = -EAGAIN;
		goto exit;
	}
}
```

由构形决定的：进门先占（`down_interruptible` / `down_trylock`）；占不到跳到 `exit`，越过归还；等还是拒由调用方决定。归还在另外两处：写完的回调和提交失败的 `error` 标号。

## 5. 迁移到业务系统

### 业务元素到代码元素

| 业务文档里的元素 | 代码元素 |
|---|---|
| 「最多同时 N 个」 | 一把按资源命名的闸，N 写在定义里 |
| 「多的排队」「最多等 2 秒」 | 占不到的办法：有界队列，或限时等待 |
| 「回系统忙」 | 专门的「名额已满」异常，带建议多久后重试 |
| 「每个账号最多 2 台」 | 分组键是账号；满了拒新的还是踢最旧的写成处置项 |
| 「同一时刻只许一个」 | N 等于 1 |
| 「多台只许一台跑」 | N 等于 1、名额放在共享存储里，带期限和持有者编号（S37） |

### 落地草图

示意，不是定稿 API；Java 只是举例。

```java
Permits<ExportJob> gate = Permits.<ExportJob>builder("全量对账导出")
    .limit(1)                                  // 名额数，必填
    .keyBy(job -> "global")                    // 按什么各有 N 个
    .whenFull(Full.reject())                   // 一次导出几分钟，排队等几秒基本等不到（第 2 节）；做得快的用 Full.waitUpTo(..).maxWaiters(..)
    .holdLimit(Duration.ofMinutes(30), Overdue.ALERT)                 // 超时只告警，不另放名额
    .store(PermitStore.inMemory())             // 多实例换成共享存储，另给 .lease(租期).renewEvery(续约间隔) 等续约的几个数
    .build();                                  // 缺上限、等待不限时、队列无界，在此抛异常

gate.run(new ExportJob(userId), ctx -> exporter.write(ctx.job()));    // 占、做、还都由引擎做
// 名额已满抛 PermitsExhausted；work 抛什么都先归还再往外抛
```

### 定义构建期应检查的规则

- 名额数是正整数；不许用特殊值表示「不限」（R6）。
- 选了等待的必须给时限和排队人数上限；分了组的还要给全闸排队总数（R9）。
- 同一个名字只能建一次（R10）。
- 多实例部署声明过的，存储必须是跨机器共享的，租期、续约间隔、容得下丢的次数、余量、单次续约时限都要给，且 `（容得下丢的次数 + 1） × 续约间隔 + 余量 ≤ 租期`、单次续约时限短于续约间隔（R13）；按实例均分的要声明实例数峰值，`⌊N / 实例数峰值⌋ ≥ 1`。
- 只提供 `run(job, work)`，不提供单独的 `acquire` 和 `release`（R2、R3）。活要交给别处接着做的，`work` 返回一个完成信号，引擎在信号到达时归还（R4）。

### 典型场景

- 调外部支付渠道：20 个名额，等 2 秒，超时回「系统忙」。
- 账号同时在线：按账号分组，2 个名额，数和占在库里一步做完，登出、过期、踢下线三条路都归还。
- 夜间对账：一个名额放在数据库里，三台机器抢，抢不到直接结束；旧的那台醒来时用代次挡住它的写入。

## 6. 与其它构形的关系

- **S47 按键限速**：限单位时间几次，不归还。调下游时两个常一起用：先限速，再限在途个数。
- **S26 层级配额记账**：占用量可大可小、逐层记、超了拒；本卡每次一个、只一层、可以等。
- **S27 双水位背压**：让生产方停和放用两条线；本卡只有一条线，满了就在门口处理。
- **S09 作用域资源**：归还就用它：占到名额即登记归还动作。
- **S37 心跳与租约**：多台共用名额时，占位就是一份租约。
- **S56 代次隔离**：R13 里挡住过期旧持有者写入的办法见 [S56 代次隔离](S56-generation-fencing.md)。
- **S57 按时刻表触发**：定时任务上一次没跑完又到点的几种处置见 [S57 按时刻表触发](S57-schedule-trigger.md)。
- 与 P01 MyLuncher、P02 statemachine、P03 pipeliner：名额闸是某一步外面套的一层，可以挂在步骤、动作或节点上；P03 的有界通道管的是积压，对应 S27。

## 7. 给 coding agent 的约束

**选型判据**：要求里出现「同时最多几个」「同时只许一个」，并且做完了名额就该空出来。如果额度是随时间恢复的，用 S47。

**硬规则**

1. 占名额写在归还所在的 `try` 外面，归还写在 `finally` 里（R2、R3）。
2. 判断和占用是一步：信号量、锁内比较，或存储里一次条件写入。禁止「先查在用几个，再插一条」分两步（R1）。
3. 没有无限等待，没有无界队列；分了组的，排队总数也有上限（R9）。
4. 名额已满抛专门的异常，不许记日志后照做（R11）。
5. 闸只在装配处创建，按被保护的资源命名（R10）。
6. 异步任务在任务结束处归还，提交失败当场归还（R4）。
7. 超时只标记和告警，执行体没退出前不另放名额（R8）。
8. 自己写等待队列的：判满用「小于」；交接前和现在的上限比；放弃和交接一起判，交到手又放弃的要归还；上限调大、过期收回时也叫醒等待者（R1、R2、R5、R7）。用现成的信号量时这几条由它保证。
9. 多台共用的名额靠续约撑着，不靠把租期配长；续不上就停手。第 7 条说的超时是占用时限，租期过期是另一回事：续约停了、租期过了，别人可以接手（R13），这时原来那个未必停了，在做的可能暂时超过 N。

**验收办法**：同时发起 N 加很多个请求，任一时刻在做的不超过 N；让 `work` 抛 `Error` 后名额仍能全部占满 N 个；让占名额超时，在做数不变；把提交线程池设成拒绝，名额不泄漏；运行中调小 N，在做的降到新值之前没有新的进来。多台共用的再测两条：租期 30 秒、每 10 秒续一次，让活跑 2 分钟，别的机器一直占不到；中途杀掉持有者，另一台每 5 秒试一次，从杀掉算起最晚约 35 秒接上。再断开持有者到存储的连接（不杀进程），它要在租期到之前自己停手。

**通用规矩**：除了上面的硬规则，还要守每张卡都适用的两条，见 [通用规矩](common-rules.md)：G1 缺省从严，放宽要显式写；G2 撞名、缺项、写了不生效，都当场报错。本卡已有对应规则的以本卡为准。

## 8. 遗留问题

- 「限时等」在选中的五家里只见于 usbtmc 一个驱动，硬的「排队上限」一家也没有；两条主要是业务侧依据例子页加的。
- 第 6 步证据弱。工作队列的看门狗（`wq_watchdog_timer_fn`，`kernel/workqueue.c:7675`）查的是线程池有没有进展，不是单个名额，没有算进来。
- FUSE 的 io_uring 路径（`fuse_request_queue_background_uring`，`fs/fuse/dev.c:705`）另有一套排队，只看了放行条件：每个队列至少放一个，哪怕超过 `max_background`（`queue->active_background`，`fs/fuse/dev_uring.c:65-66`）。其余没有读。
- 块层预留标签、浅分配深度、轮询队列等分支没有展开。
- **核对情况（2026-12-25）**：写卡时逐条回源，全部引用通过 tools/cite_check.py。写完后做了一遍独立的第二遍核对（另一位逐条回源，包括不带行号的句子）：查出 17 处，其中 5 处是错（限时等说成几家都没有而 usbtmc 有；SUNRPC 说成没有超时发现而它有单请求超时、软调用到点放槽位；工作队列说成每节点各 N 个而实际是一个 N 分下去；SCSI 主机那道说成占名额而它不比个数；一处引用行号偏一行），其余是说得比源码强或可以写得更清楚，已全部回源确认并改正。
- **形式检查回写（2026-12-25）**：[formal/X13](https://github.com/amwtke/x-shape/blob/master/formal/X13-limits-and-backpressure.md) 为本卡加了 28 条检查，查出的 4 处已回写到 R1、R2、R5 和硬规则 8，都出在自己写等待队列的时候：判满用「不等于」在调小上限后失灵；归还时直接交给下一个而不看现在的上限，在做数降不下来；等的人放弃和交接不一起判会漏掉名额；上限调大、过期收回时没叫醒等待者。这四句是检查器查出的，内核那几家各自怎么处理没有逐一回源。没有建模的：叫醒后自己再抢和公平性、踢最旧的、按实例均分。
- **2026-12-28 补了参数之间的约束**：原来只写了占位「带期限」，没要求续约，也没区分租期和占用时限：租期 10 分钟不续、对账跑 25 分钟，第 11 分钟起两台同时跑，构建期检查全过；把租期配成 26 小时又会在持有者被杀后多丢一晚。排队这边只要求时限和人数两个数都有，名额 1、等 10 秒、一次 5 分钟也能排 20 个。加了续约式子和 `租期 + 两次尝试的间隔` 这个最坏接手时间、排得上的个数估算、和调用方期限的关系、分组时的排队总数和线程数、按实例均分的取整和实例数峰值。同步改了扩展点表（新增「租期和续约间隔」一行）、落地表、R9、R13、构建期规则、落地草图（原来的排队 20 个改成当场拒）、硬规则 3、新增硬规则 9、验收办法。这些内核里都没有对应物（内核的名额都在单机），属迁移新增，续约式子沿用 S37；[formal/X13](https://github.com/amwtke/x-shape/blob/master/formal/X13-limits-and-backpressure.md) 只跑出了「过期时原来那个还在做就超额」（`lease_expires_live`），上面这几条式子没有建模。排得上的个数是按名额错开归还估的，不进 `build()`。扫描报告给的 `⌊等待时限 / 耗时⌋ × N` 没有照抄：等 2 秒、一次 3 秒、名额 20 时它算出 0，实际约有 13 个等得到。独立核对（另一位重算了式子和反例）：查出 5 处，其中 1 处是错，已改。
