<!-- 由 tools/build_skill.py 从 shapes/S27-watermark-backpressure.md 生成，不要手改。原文：https://github.com/amwtke/x-shape/blob/master/shapes/S27-watermark-backpressure.md -->

# S27 双水位背压（Dual-watermark Backpressure）

> **一句话**：缓冲区或资源池有一组有序的阈值。余量跌破低水位就唤醒后台工作者，它一直干到高水位才停，不是回到低水位就停；生产者在触及最低水位之前不受影响，触及之后被节流或必须自己同步干活。让生产者停和让生产者继续用的是两个不同的阈值，避免来回抖动。
> **属于**：[X13 限额与流控](X13-limits-and-backpressure.md)｜**填补的空白**：配额背压（调速一半；记账一半见 S26）｜**证据**：4 个独立子系统里的 5 个实例（内存分配与回收、脏页写回、网络发送队列、块层令牌与 rq_qos、tty 输入缓冲；前两个同属内存管理），置信度 高（构形）；采用率偏低（见第 8 节）
> **来源笔记**：z05 05.2；z05 05.7；z05 05.8；z03 03.4；z03 03.7；z08 08.2；z08 概览表（rq_qos）；z06 06.14；z12 12.14；z10 10.12

## 1. 什么时候用

- 业务文档写「高峰期消息积压，积压超过某个量要加开消费者，降下来再收回」。
- 写「不能把下游打垮：下游处理不过来时，上游要慢下来或暂停，而不是继续猛灌」。
- 写「异步任务队列」，并关心积压上限、满了怎么办、什么时候恢复。
- 写「队列满了就暂停接收，降到一半以下才恢复」，即停和恢复用不同的线。
- 写「先让后台清理，实在来不及才让请求方自己等」。
- 写「越接近上限，请求方被放慢得越多」，希望慢下来是渐变的，不是突然卡死。

**不适用的情况，以及容易混淆的构形**

- **S26 层级配额记账**：S26 回答「谁可以用多少」，是**记账**，有多个主体、各自的额度、按层级累加，超限就拒绝并指出是哪一级。S27 回答「生产得比消费快怎么办」，是**调速**：面对一个共享的缓冲区，没有「谁」，只看当前水位；反应不是拒绝，而是让后台加速、让生产者变慢。业务文档里说得出「某个部门的额度」的，用 S26；说的是「积压超过多少就怎样」的，用 S27。两者可叠加：S26 的软限超出后，处置手段可以用 S27 的按比例节流；多租户公平限流则需要先有 S26 的每租户记账。
- **固定速率限制（每秒最多 N 次）**：不看积压，只看速率，不属于本构形，用 **S47 按键限速**。只限同时在做几个的用 **S48 并发名额**。
- **S12 升级阶梯**：每一级换一种更贵的手段，上一级没解决才用下一级。S27 的三条水位对应的是「谁来干活」的升级（后台、请求方自己），而不是换手段；如果各级做的是不同的事（重试、切备用、转人工），用 S12。
- **S18 请求对象与完成回调**：每个请求完成恰好一次。S27 的消费者唤醒生产者，常常就发生在完成回调里，两者连用，但 S18 不管速度。
- **丢弃与降级（过载时直接丢掉低优先级请求）**：不是本构形。S27 的目标是不丢、只调速。

## 2. 构形

下文的水位都按「余量」（还剩多少空间）计，满足 最低 < 低 < 高。如果业务上用「已积压多少」计，方向相反：积压到「高积压线」相当于余量跌到低水位，降到「低积压线」才恢复相当于余量回到高水位。

**业务代码照哪一种**：先问「有没有一个平时不跑、积压了才叫起来的后台工作者」。

| | 两条线（默认） | 三条线 |
|---|---|---|
| 什么时候用 | 消费者一直在跑，只要求「下游慢了上游就停，缓过来再放」 | 有平时不跑的后台要叫起来（加开消费者、启动清理），并且要求「先让后台干，实在来不及才让请求方等」 |
| 怎么计 | 按**积压**计，和业务文档的说法一致：停线、恢复线，恢复线 ≤ 停线 ≤ 容量，一般要拉开 | 按**余量**计：最低 < 低 < 高 |
| 后台工作者 | 没有 | 必须声明，写明干到哪条线停 |
| 例子 | 网络发送队列；[P03 pipeliner](P03-pipeliner.md) 的通道 | 内存回收 |

下面的固定流程讲的是三条线的全套。只用两条线时，第 3、4、6、7、8 步讲的都是后台工作者，不适用；第 5 步换成「积压到停线，生产者停下来等」。其余照做：配置时查顺序、由消费者叫醒生产者；第 7 步防丢失唤醒的道理换到生产者身上，停下之后要再查一次余量才真的睡。

**等多久**看生产者是谁：是有人在等结果的请求，必须有等待上限，到点就拒绝；是后台自己的工人（批处理的上游节点），可以一直等，但要定时看停止标志，否则停机时退不出来。单进程里两条线还能再简化：一条有界的阻塞队列，满了等、有空位就被叫醒，等于停和恢复用同一条线；只有来回停放确实带来开销时才把两条线分开。

### 框架这边：固定的流程（业务代码不能改）

1. **配置期定水位**：用一个基数加间隔推出三条线，天然有序（`mm/page_alloc.c:6485-6486` 的 `_watermark[WMARK_LOW]`、`_watermark[WMARK_HIGH]`：低 = 最低 + 间隔，高 = 低 + 间隔）。
2. **生产者快路径只和低水位比**：余量够就直接用，不唤醒任何人，成本是一次比较（`mm/page_alloc.c:5218` 的 `ALLOC_WMARK_LOW` 取低水位标志，`:3915` 的 `zone_watermark_fast` 比较）。
3. **跌破低水位：先唤醒后台，再重试**：慢路径入口先 `wake_all_kswapds`，再 `get_page_from_freelist` 尝试分配（`mm/page_alloc.c:4796-4805`）。唤醒函数里，如果后台已经认为够了（`pgdat_balanced` 成立且没有 `pgdat_watermark_boosted`）或判定无望（`kswapd_test_hopeless`），就不唤醒（`mm/vmscan.c:7386-7388`）。
4. **慢路径放宽到最低水位**：重试时比较线降到最低水位（`gfp_to_alloc_flags` 里的 `ALLOC_WMARK_MIN`，`mm/page_alloc.c:4498`），给后台一点时间追上。
5. **触及最低水位仍不够：生产者自己同步干活**（直接回收），并且不得递归（`PF_MEMALLOC` 时 `goto nopage`，之后才 `__alloc_pages_direct_reclaim`，`mm/page_alloc.c:4836-4850`）。
6. **后台一直干到高水位才停**：后台循环的停止条件是「余量在高水位以上」（`pgdat_balanced` 用 `high_wmark_pages` 判定，NUMA 分层模式下改用 `promo_wmark_pages`，`mm/vmscan.c:6756-6790`；`:7024` 的 `balanced = pgdat_balanced(` 决定循环是否出口）。
7. **睡前复查，防丢失唤醒**：先挂到等待队列，再复查一遍水位，通过后先短睡一小段再复查，才深睡（`kswapd_try_to_sleep`，`mm/vmscan.c:7183-7240`，短睡 `schedule_timeout(HZ/10)` 在 `:7216`）。
8. **后台干不动：判定无望，把压力交给同步路径**：连续失败次数达到上限后，不再唤醒后台（`kswapd_test_hopeless` 比较 `kswapd_failures` 与 `MAX_RECLAIM_RETRIES`，`mm/vmscan.c:7427-7430`；计数 `atomic_inc_return(&pgdat->kswapd_failures)` 在 `:7124`）。
9. **绕过资格**：干回收活的执行者自己不受水位约束，否则会死锁（`kswapd` 线程设 `PF_MEMALLOC | PF_KSWAPD`，`mm/vmscan.c:7299`；`ALLOC_NO_WATERMARKS` 直接放行，`mm/page_alloc.c:3932-3934`）。

### 业务这边：要填的扩展点

| 扩展点 | 含义 | 必填 | 缺省时引擎怎么做 | 调用时机与上下文 |
|---|---|---|---|---|
| 水位值 | 两条线：停线、恢复线；三条线：最低、低、高，或「基数加间隔」 | 是 | 无缺省 | 配置期；`build()` 校验有序 |
| 余量度量 | 返回当前余量的函数，必须每次返回最新值 | 是 | 无缺省 | 生产者每次检查、消费者每次完成时 |
| 后台工作者 | 被唤醒后做回收或消费的执行体，带「干到哪条线」的目标 | 三条线时必填；两条线没有 | 无缺省 | 固定流程第 3、6 步 |
| 节流方式 | 生产者越线后怎么办：停、睡眠、按比例放慢、自己干活 | 是 | 无缺省 | 固定流程第 4、5 步 |
| 唤醒生产者 | 消费者完成后如何通知被停的生产者 | 否 | 由引擎在余量回到「恢复线」时唤醒 | 消费者完成路径 |
| 绕过资格 | 哪类执行者不受水位约束 | 否 | 无人可绕过 | 固定流程第 9 步 |
| 向上游传播 | 本级停了之后上游怎么知道 | 否 | 不传播，上游自己撞到本级的线 | 生产者提交处 |

### 设计旋钮

- **有几条水位**：三条（最低、低、高，内存分配）；两条（停线与恢复线，网络发送队列、tty）；一条加连续曲线（脏页，没有开关，见下）；带滞回量的单阈值（thermal 进入已到达列表时 `td->threshold = td->trip.temperature - td->trip.hysteresis`，在 `move_to_trips_reached` 里，`drivers/thermal/thermal_core.c:447`）。
- **后台工作者的目标是哪条线**：干到高水位（内存回收）；干到低线以下就停（脏页后台写回：`fs/fs-writeback.c:2214` 的 `wb_over_bg_thresh`，没有间隔，靠连续曲线补偿）。
- **生产者被节流的方式**：停（网络发送队列 `netif_tx_stop_queue`）；睡眠等令牌（块层标签，`blk_mq_get_tag` 里 `io_schedule`，`block/blk-mq-tag.c:163-196`）；按比例放慢（脏页，`balance_dirty_pages` 里 `io_schedule_timeout`，`mm/page-writeback.c:1915-1978`）；自己同步干活（内存直接回收）。
- **背压是否继续向上游传**：块层的 `rq_qos` 钩子栈把节流放在请求进入处，上游自然阻塞；网络发送队列只停本队列，由上层排队规则决定再往上怎样。
- **阈值固定还是自适应**：内存水位由两个参数固定；块层的写回限速按延迟反馈放大或缩小允许的并发深度（`rq_depth_scale_up`，`block/blk-rq-qos.c:158-195`；wbt 的 `scale_up` 调它，`block/blk-wbt.c:382-396`）；脏页的限速速率按带宽重估（`wb_update_dirty_ratelimit`，`mm/page-writeback.c:1330-1336`）。
- **唤醒批量**：令牌池每释放一批才唤醒一次，批量按深度推出，上限 8（`sbq_calc_wake_batch`，`lib/sbitmap.c:440-446`；`SBQ_WAKE_BATCH`，`include/linux/sbitmap.h:87-88`），这是用批量拉开停与醒的间隔。

### 落地时要定的事
这张卡是从内核总结的。内核进程不会中途消失，没有数据库事务，通常也只有一个实例，所以上面的流程没有提下面这几件事。业务系统落地时要逐项定下来。每一条都有检查器穷举给出的反例，见 [formal/X13-limits-and-backpressure.md](https://github.com/amwtke/x-shape/blob/master/formal/X13-limits-and-backpressure.md)。

| 要定的事或要补的要求 | 类别 |
|---|---|
| 消费者排空后必须去叫醒被停的生产者，没有别的唤醒机制 | 写扩展点的人要守 |

## 3. 唯一写法规则

| 编号 | 规则 | 内核证据 | 内核里谁来检查 |
|---|---|---|---|
| R1 | 阈值有序，并在配置时保证 | 内存水位由「最低 + 间隔」逐级推出，不存在乱序输入（`_watermark[WMARK_LOW]` 等三行，`mm/page_alloc.c:6485-6487`）；脏页后台线不小于上限时强制取上限的一半（`bg_thresh = thresh / 2`，`mm/page-writeback.c:402-403`）；PSI 的窗口与阈值创建时校验，`threshold_us` 不得大于 `window_us`（`kernel/sched/psi.c:1329,1340`） | 推导或创建期校验。例外：网络发送队列的停线与恢复线由驱动各自传入，宏不检查 `start_thrs >= stop_thrs`，只在注释里说「可以相等或更高」（`include/net/netdev_queues.h:243-245`） |
| R2 | 停的阈值与醒的阈值不同，间隔就是防抖 | 内存：低水位唤醒、高水位才睡（`pgdat_balanced`，`mm/vmscan.c:6756-6790`）；tty：余量小于 128 才停（`TTY_THRESHOLD_THROTTLE`），积压降到 128 以内才放（`TTY_THRESHOLD_UNTHROTTLE`，`drivers/tty/n_tty.c:66-67,234-250,255-281`）；thermal：越线后阈值下移一个迟滞量（`move_to_trips_reached`，`drivers/thermal/thermal_core.c:447`）；真实驱动例：`netif_txq_maybe_stop` 停线 1、恢复线 2（`drivers/net/ethernet/xilinx/xilinx_axienet_main.c:969-970`）；`netif_txq_completed_wake` 恢复线 2（`drivers/net/ethernet/xilinx/xilinx_axienet_main.c:884-886`） | 仅约定。允许相等，驱动可以把两线设成同一个值而退化成单阈值 |
| R3 | 停了之后必须重新检查一次条件，防止丢失唤醒 | 停队列后加屏障再复查，空间已有则立刻恢复（`netif_txq_try_stop`，`include/net/netdev_queues.h:217-237`，复查 `get_desc >= start_thrs` 在 `:228-234`）；取不到令牌时先 `blk_mq_run_hw_queue` 踢队列、重试、`sbitmap_prepare_to_wait` 挂起、再重试（`block/blk-mq-tag.c:163-190`）；后台睡前先挂队列再复查（`kswapd_try_to_sleep` 调 `prepare_kswapd_sleep`，`mm/vmscan.c:7183-7201`）；tty 循环到 `tty_throttle_safe` 成功为止（`drivers/tty/n_tty.c:244-248` 的 `TTY_THROTTLE_SAFE` 循环） | 网络用宏把屏障和复查固化，但只有 18 个驱动文件在用，手写停队列的有 395 个（本卡重跑，口径：源码根下 `rg -l '<宏名>' -g '*.c'`，宏名取 `netif_txq_maybe_stop`、`netif_subqueue_maybe_stop`、`netif_txq_completed_wake`、`netif_subqueue_completed_wake`、`netif_txq_try_stop`、`netif_subqueue_try_stop`、`__netif_txq_completed_wake` 得 18；`netif_stop_queue`、`netif_tx_stop_queue`、`netif_stop_subqueue` 在 `drivers/` 下得 399，在全树下得 418，与 395 的差距在 5% 以内）；违例例子：`drivers/net/ethernet/ethoc.c:917-920` 的 `netif_stop_queue` 环满就停，没有停后复查，`netif_wake_queue` 散在 `:545,743,992` |
| R4 | 唤醒后台必须在重试分配之前，后台不得因竞态睡过去 | `retry:` 标号后先 `wake_all_kswapds`，注释「Ensure kswapd doesn't accidentally go to sleep as long as we loop」（`mm/page_alloc.c:4796-4799`） | 结构保证（标号位置）；注释 |
| R5 | 后台回收是常态，同步节流是兜底；后台自己不得进入同步路径 | 干回收活的线程带 `PF_MEMALLOC`，同步路径遇到它直接放弃（`kswapd` 里的 `PF_MEMALLOC`，`mm/vmscan.c:7299`；`mm/page_alloc.c:4840-4842` 的 `PF_MEMALLOC` 检查） | 引擎结构保证 |
| R6 | 生产者一侧的检查必须便宜，贵的事移到慢路径 | 脏页：每个任务只比较自己的计数，超过才进入节流函数（`current->nr_dirtied >= ratelimit` 才调 `balance_dirty_pages`，`mm/page-writeback.c:2063-2095`）；内存：先和高水位比较的结果留在 `ZONE_BELOW_HIGH` 标志位里，让释放路径不用再算（`mm/page_alloc.c:3898-3915` 的注释「to avoid to do that in hotter free path」）；网络：`unlikely(get_desc < stop_thrs)`（`include/net/netdev_queues.h:258-266`） | 仅约定；性能靠 `unlikely` 等标注 |
| R7 | 由消费者唤醒生产者，生产者不轮询 | 完成路径调唤醒宏（`__netif_txq_completed_wake`，`include/net/netdev_queues.h:301-323`）；令牌池每释放一批唤醒一次（`sbitmap_queue_wake_up` 里与 `wake_batch` 比较，`lib/sbitmap.c:615-632`）；节流等待者由唤醒函数直接交付令牌（`rq_qos_wait` 与 `rq_qos_wake_function`，`block/blk-rq-qos.c:254-300`） | 宏与等待队列 API；pipeliner 的生产者每 200 毫秒自己查一次，是对照里的取舍（见第 6 节） |
| R8 | 能按比例节流就不用开关 | 脏页：暂停时长由位置比乘以估算速率算出，且上限 `MAX_PAUSE`，定义为 `max(HZ/5, 1)`（`mm/page-writeback.c:49`；暂停时长由 `pos_ratio` 与 `dirty_ratelimit` 算出，`mm/page-writeback.c:1915-1930`）；内存软限的延迟随超出量平方增长（`calculate_high_delay`，`mm/memcontrol.c:2228-2255`）并有上限（`MEMCG_MAX_HIGH_DELAY_JIFFIES`，`mm/memcontrol.c:2128`） | 引擎结构保证 |
| R9 | 被节流的生产者必须保证至少有一个在途的消费者，否则没有人会唤醒它 | `rq_qos_wait`：第一个入队的等待者（`first_waiter`）必须自己再试一次拿令牌，注释「ensuring forward progress」（`block/blk-rq-qos.c:254-290`）；脏页即使全局没超限，也要保证有后台写回在跑（`wb_start_background_writeback`），否则写入者会在节流循环里干等（`mm/page-writeback.c:1862-1880` 的注释） | 引擎结构保证 |
| R10 | 后台判定无望时停止唤醒，不得空转 | `kswapd_test_hopeless`（`mm/vmscan.c:7427-7430`），唤醒前检查（`wakeup_kswapd` 里的 `kswapd_test_hopeless(pgdat) ||`，`:7386-7388`） | 引擎结构保证 |
| R11 | 同步节流有上限，不能无限睡 | 脏页 `MAX_PAUSE`（`mm/page-writeback.c:49`）；内存软限每次返回用户态最多睡 `MEMCG_MAX_HIGH_DELAY_JIFFIES = 2*HZ`（定义 `mm/memcontrol.c:2128`，取 `min(penalty_jiffies, ...)` 在 `mm/memcontrol.c:2318`，之后 `schedule_timeout_killable` 在 `mm/memcontrol.c:2339-2348`） | 引擎结构保证 |
| R12 | 水位只是软上限：一次提交可能带来超出量，容量规划要按水位加上单次最大提交量算 | 内核没有成文的对应规则；pipeliner 文档 4.4 节明确给出「通道长度上限 ≈ 高水位 + 单次提交的输出块数」（`../pipeliner/docs/backpressure.md`） | **迁移新增**（内核无对应规则） |
| R13 | 背压沿链向上游逐跳传递，由每一级只看自己的下游水位，不需要全局通知 | 块层与网络都是本级自己停；pipeliner 逐跳回传（同上文档 4.3 节） | **迁移新增** |

## 4. 内核实例
<!-- example:begin -->
源码走读（框架的固定流程、一个实现者写了什么、写错了谁来拦；代码逐字摘录并经脚本核对）：[examples/S27-watermark-backpressure.md](https://github.com/amwtke/x-shape/blob/master/shapes/examples/S27-watermark-backpressure.md)
<!-- example:end -->


| 子系统 | 引擎在哪 | 扩展点是什么 | 规模 | 证据 |
|---|---|---|---|---|
| 内存分配与回收 | `mm/page_alloc.c`、`mm/vmscan.c` | 参数 `min_free_kbytes`、`watermark_scale_factor`；无回调 | 每个内存节点一个后台线程 | `__zone_watermark_ok`，`mm/page_alloc.c:3602`；`wake_all_kswapds`，`:4470-4500`；慢路径 `:4796-4850`；`:6433-6487` 的 `_watermark`；`pgdat_balanced`，`mm/vmscan.c:6756`；`kswapd_try_to_sleep`，`:7183`；`kswapd`，`:7280`；`wakeup_kswapd`，`:7361` |
| 脏页写回 | `mm/page-writeback.c`、`fs/fs-writeback.c` | 两个 sysctl（后台比例、上限比例）；文件系统在写入处调用节流函数 | 节流函数被 13 个 `.c` 文件调用（本卡重跑 `rg -l`，笔记写 24 与分项 13 不符） | `dirty_freerun_ceiling`，`mm/page-writeback.c:813`；`balance_dirty_pages`，`:1802-1978`；`balance_dirty_pages_ratelimited_flags`，`:2045` |
| 网络发送队列 | `include/net/netdev_queues.h` | 驱动提供余量表达式、停线、恢复线 | 宏用户 18 个驱动文件，手写停队列 395 个 | `netif_txq_maybe_stop` 与 `netif_txq_completed_wake`，`include/net/netdev_queues.h:191-326` |
| 块层令牌与限速 | `block/blk-mq-tag.c`、`lib/sbitmap.c`、`block/blk-rq-qos.c`、`block/blk-wbt.c` | 驱动声明队列深度；限速策略填 `rq_qos_ops` | `rq_qos_wait` 被 wbt、iolatency 使用 | `blk_mq_get_tag`，`block/blk-mq-tag.c:137-196`；`sbq_calc_wake_batch`、`sbitmap_queue_wake_up`，`lib/sbitmap.c:440-446,615-632`；`rq_depth_scale_up`、`rq_qos_wait`，`block/blk-rq-qos.c:158-195,254-300` |
| tty 输入缓冲 | `drivers/tty/n_tty.c` | 无（常量 128 与 4096 缓冲） | 线路规程一处 | `TTY_THRESHOLD_THROTTLE`、`n_tty_check_throttle`，`drivers/tty/n_tty.c:66-67,234-281` |

独立子系统：内存管理、网络、块层、tty，共 4 个；脏页写回与内存分配同属内存管理，另算一个实例，所以卡头写 5 个实例、4 个独立子系统，满足 3 个的门槛。thermal 的迟滞阈值（`move_to_trips_reached`，`drivers/thermal/thermal_core.c:447`）和 PSI（只有 2 个文件接入）只作为旋钮证据，不计入。

### 最小真实示例

`drivers/net/ethernet/xilinx/xilinx_axienet_main.c:969-970` 的 `netif_txq_maybe_stop`（生产者）与 `:884-886` 的 `netif_txq_completed_wake`（消费者）。前两行是生产者：宏决定「是否停、停后复查」，实参 `1` 是停线、`2` 是恢复线，业务只给余量表达式和两条线；后三行是消费者完成时的唤醒（同一个余量表达式，恢复线 `2`）。

```c
	netif_txq_maybe_stop(txq, CIRC_SPACE(lp->tx_ring_head, lp->tx_ring_tail, TX_BD_NUM_MAX),
			     1, 2);
	/* ... 另一处，完成回调里 ... */
	netif_txq_completed_wake(txq, 1, len,
				 CIRC_SPACE(lp->tx_ring_head, lp->tx_ring_tail, TX_BD_NUM_MAX),
				 2);
```

## 5. 迁移到业务系统

### 业务元素到代码元素

下表按三条线、按余量计来写。只用两条线时，把「停线」「恢复线」直接对上业务文档里的积压数字，没有后台工作者那几行。

| 业务文档里的元素 | 代码元素 |
|---|---|
| 一条队列、一个缓冲区、一个下游调用池 | 一个 `WatermarkBuffer`，每个一份定义 |
| 「积压超过 X 开始加开消费者」 | 低水位 `low`（按余量计）；绑定一个后台工作者 |
| 「降到 Y 以下才恢复」 | 高水位 `high`；后台工作者干到这条线才停，生产者也在这条线以上才被放行 |
| 「再积压就让上游自己等」 | 最低水位 `min` 加节流方式枚举（停、睡眠、按比例放慢、自己干） |
| 「最长等多久」 | 节流的等待上限，必填，超时走拒绝路径 |
| 「重要业务不受限」 | 绕过资格，来自枚举 |
| 积压量 | 余量度量函数，每次返回最新值 |
| 「上游接口也要慢下来」 | 向上游传播：上游缓冲区把本级的余量作为自己的下游条件 |

### 落地草图

示意，不是定稿 API。

两条线（默认）：按积压计，消费者一直在跑，没有后台工作者。

```java
WatermarkBuffer<PushTask> push = WatermarkBuffer.<PushTask>builder("push-out")
    .capacity(1_000)
    .backlog(q -> q.size())                                  // 扩展点：积压度量
    .marks(Marks.stopResume(800, 400))                       // 到 800 停，降到 400 才放；build() 校验 resume <= stop <= capacity，相等给警告
    .throttle(Throttle.WAIT.maxWait(Duration.ofSeconds(2)))  // 这里的生产者是请求，等待上限必填，超时走拒绝路径
    .build();
```

三条线：按余量计，积压了才叫起后台。

```java
WatermarkBuffer<OrderEvent> buf = WatermarkBuffer.<OrderEvent>builder("order-events")
    .capacity(10_000)
    .headroom(q -> q.capacity() - q.size())                  // 扩展点：余量度量
    .marks(Marks.minLowHigh(500, 2_000, 4_000))              // 按余量；build() 校验 min < low < high <= capacity
    .worker(Worker.drainUntil(Mark.HIGH, batch -> handler.handle(batch)))   // 扩展点：后台工作者，目标是高水位
    .throttle(Throttle.PROPORTIONAL.maxWait(Duration.ofSeconds(2)))         // 扩展点：节流方式，等待上限必填
    .bypass(Priority.CRITICAL)                               // 扩展点：来自枚举
    .build();

// 业务只写这一句；唤醒后台、停后复查、消费后唤醒生产者都在引擎里
Admission a = buf.submit(event, ctx);
switch (a.kind()) {
    case ACCEPTED         -> { }
    case ACCEPTED_DELAYED -> metrics.slowed(a.waited());     // 越过低水位后被放慢
    case REJECTED         -> throw new Overloaded(buf.name(), a.waited());  // 越过最低水位且等待超时
}
```

### 定义构建期应检查的规则

- 水位有序且不越过容量：三条线 `min < low < high <= capacity`，两条线 `resume <= stop <= capacity`（R1）；两条线相等就没有来回停放的缓冲，给警告（R2）。直接用一条有界的阻塞队列时没有这两个数要配，不经过这套检查。
- 用三条线时必须声明后台工作者，且它的目标线不低于 `low`（R5、R2）；用两条线时不得声明。
- 必须声明节流方式和等待上限；只有后台工人用「停」时可以不设上限，但要声明停止标志。R11 说的是「睡一会儿再试」的同步节流，它必须有上限；被「停」住、等人叫醒的不在其内。
- 每个缓冲区至少有一个消费者会调用完成路径，否则被停的生产者永远醒不来（R9）。
- 向上游传播形成的图不得有环（R13，迁移新增）。
- 余量度量函数不得为空；绕过资格必须来自枚举（R8 相关）。

### 典型场景

- **大促期间订单消息积压**：低水位触发加开消费者，消费者干到高水位才收回；余量到最低水位时，下单接口按剩余余量比例放慢，而不是突然拒绝。
- **保护下游支付网关**：网关的在途请求数就是余量，余量不足时上游调用方在发起调用处被睡眠或拒绝，恢复线高于停线，避免网关刚缓过来又被打满。
- **异步导出任务队列**：积压多时后台线程池扩容，到高水位收缩；队列满时提交接口返回「稍后重试」并附上预计等待时间。

## 6. 与其它构形的关系

- **与 S26 层级配额记账的区别（重点）**：S27 是**调速**，回答「生产得比消费快怎么办」：对象是一个共享的缓冲区，输入是当前水位，输出是后台工作者的启停和生产者的快慢，没有主体、没有层级、不记谁用了多少，也不会因为「超额」而永久拒绝某个人。S26 是**记账**，回答「谁可以用多少」：有多个主体各自额度、沿层级累加，越硬限就拒绝并指出是哪一级。判别办法：问「这个限制是对谁的」。如果答案是「对某个组织或用户」，是 S26；如果答案是「对这条队列当前的状态」，是 S27。叠加时，S26 管准入（这个租户还有没有额度），S27 管调速（队列现在忙不忙），两者的检查顺序在业务上要写明，通常先 S26 后 S27。
- **与 pipeliner 已有背压的对照**（依据 `../pipeliner/docs/backpressure.md`，并参考 `survey/z00-existing-shapes.md` 3.3 节；源码核对点：`lowWatermark` 校验见 `pipeliner/.../RuntimeConfig.java:72-73`；`waitForRoom` 见 `pipeliner/.../ClusterPipelineWorker.java:216-228`；`memoryThrottle` 见 `pipeliner/.../BackpressureMonitor.java:65-80`；`XLEN` 见 `pipeliner/.../commit.lua:12`）：

| 维度 | S27 构形 | pipeliner 现状 |
|---|---|---|
| 水位线 | 最低、低、高三条，余量度量 | 两条：高 64、低 32，按通道长度（积压）计；默认值 `highWatermark = 64`、`lowWatermark = 32`（`pipeliner/.../RuntimeConfig.java:37-38`）；引擎启动时 `validate()` 校验 `lowWatermark <= 0` 报错、`highWatermark < lowWatermark` 报错，允许两者相等（`pipeliner/.../RuntimeConfig.java:72-73`） |
| 越线后的反应 | 后台先动，同步兜底在最低水位 | 没有「后台被唤醒」这一级；到高水位直接让生产者的提交返回 BUSY（`commit.lua` 里 `XLEN >= hw` 返回 -1，`pipeliner/.../commit.lua:12`），生产者带着结果原地等 |
| 后台工作者 | 干到高水位才停 | 近似物是 master 的自动扩容：瓶颈 pipeline（输入通道到高水位且输出通道都没满，`outputsFree`，`pipeliner/.../BackpressureMonitor.java:48-53`）并行度加 1，冷却 15 秒，上限 8；不是「干到某条线才停」，扩容只在一轮计算内有效 |
| 节流方式 | 停、睡眠、按比例、自己干 | 只有「停」（开关），没有按比例放慢 |
| 谁唤醒生产者 | 消费者唤醒，生产者不轮询（R7） | 生产者每 200 毫秒自己查一次通道长度，降到低水位以下才重试提交（`waitForRoom` 里 `streamLength(k) >= cfg.getLowWatermark()` 视为没空间、`Thread.sleep(200)`，`pipeliner/.../ClusterPipelineWorker.java:216-228`）；为什么不用等待队列，作者文档没有说明，「通道在 Redis 里没有等待队列可挂」是本卡的推断，未核实 |
| 停后复查 | 必须（R3） | 每次轮询都重新读长度，等价于复查；不存在丢失唤醒的窗口，代价是最多 200 毫秒的恢复延迟 |
| 向上游传播 | 可选 | 有，逐跳传递（文档 4.3 节） |
| 软硬 | 水位是软的（R12） | 明确写了软：高水位只在提交前检查，实际长度 ≈ 高水位 + 单次提交的输出块数 |
| 最后兜底 | 同步节流有上限（R11） | 全局 Redis 内存监测：达到上限暂停所有读库的 pipeline，回落到 80% 以下解除（`memoryThrottle` 里 `used >= limit` 与 `used < limit * 0.8`），标志带过期时间防止 master 挂掉后永远限流（`setGlobalThrottle(true, ttl)`，`pipeliner/.../BackpressureMonitor.java:65-80`） |

  结论：pipeliner 的通道水位就是第 2 节开头说的**两条线**那一种，开关式、按积压计；和本卡不同的只有生产者靠轮询（原因见上表，是推断）。它已经具备「停与醒不同阈值」「配置期校验有序」「逐跳传递」。S27 比它多出的是：最低水位上的同步兜底、按比例放慢、消费者主动唤醒，以及把「后台工作者干到哪条线」写成扩展点。把 S27 引入 pipeliner 时，不需要改通道水位，只需要在 BUSY 等待处支持按比例的等待和上限。
- **与 MyLuncher**：责任链里某一环调用下游慢服务时，可以在该环前加一个 S27 的缓冲区；链本身不需要变。
- **与 statemachine**：状态机里的异步活动（Activity）提交过多时，用 S27 限制在途数；状态机保证单个流程的顺序，不管整体速度。
- **常一起用**：S18（完成回调就是消费者唤醒生产者的位置）、S19（压力超限的事件放到安全点再处理）、S21（单消费者串行执行）、S26（前置准入）。
- **容易混淆**：S26（见上）；S12（各级做的是不同的事时）；令牌桶限速（没有缓冲区，见 S47 按键限速）。

## 7. 给 coding agent 的约束

**选型判据**

- 业务文档出现「积压」「队列满」「保护下游」「慢下来」「恢复」：选 S27。
- 出现「某个组织、部门、用户的额度」：不是 S27，转 S26。
- 只有一个固定速率上限、没有缓冲区：不是 S27。

**生成代码时的硬规则**（每条都能写成检查）

1. 业务代码不得自己调用「停」「唤醒」；只通过 `submit` 与消费者完成回调（代码搜索检查）。
2. 余量度量函数每次调用必须读取最新值，不得缓存（评审与测试检查）。
3. 水位必须来自配置或枚举，不得在业务代码里写死数字；三条线的 `min < low < high`、两条线的 `resume <= stop` 由 `build()` 校验。选两条还是三条照第 2 节开头的表，不得两套混着写。
4. 生产者的等待必须有上限；超时必须走拒绝路径并带上缓冲区名（`REJECTED` 分支检查）。唯一的例外是后台工人被「停」住：可以一直等，但必须定时看停止标志。
5. 后台工作者里不得再向同一个缓冲区提交，避免同步递归（对应 R5）。
6. 被停的生产者不得用忙等或 `sleep` 轮询自己查余量；必须由消费者完成路径唤醒，或在注释里写明为什么必须轮询并给出轮询间隔（对应 R7）。
7. 容量估算必须把「单次提交的最大带入量」加到生产者被挡住的那条线上（R12）：两条线按积压计，容量不小于停线加带入量；三条线按余量计，最低线不小于带入量。加到后台停工的那条线上是错的，那条线挡不住生产者。几个生产者可能同时越过这条线、各带进一批时，按并发数乘带入量算（迁移新增）。

**验收办法**（两条线时只做滞回、丢失唤醒两项，「低水位」读作停线和恢复线；再加一项：积压到停线后生产者停住，有上限的到点返回拒绝，没上限的在停止标志置位后退出。声明了绕过资格的，再测带资格的请求在停线以上仍能进）

- 水位测试：余量在低水位以上时生产者不被延迟；跌破低水位时后台被唤醒一次；后台干到高水位才停（记录停止时的余量）。
- 滞回测试：余量在低水位上下小幅抖动，后台不得反复启停，生产者不得反复被停放。
- 丢失唤醒测试：在「判断需要停」与「真正停下」之间注入消费者完成，生产者不得永远停住。
- 最低水位测试：余量到最低水位时节流生效，等待上限到达后返回拒绝。
- 无望测试：后台连续失败达到上限后，不再空转，压力交给同步路径。
- 绕过测试：带绕过资格的请求在最低水位以下仍能通过，且不被计为普通请求的延迟。

**通用规矩**：除了上面的硬规则，还要守每张卡都适用的两条，见 [通用规矩](common-rules.md)：G1 缺省从严，放宽要显式写；G2 撞名、缺项、写了不生效，都当场报错。本卡已有对应规则的以本卡为准。

## 8. 遗留问题

- **笔记 05.2 不准确之处**：笔记说「快路径用 low，慢路径改用 min，唤醒在 4798」，与源码相符；但笔记没写明，唤醒本身并不比较低水位，而是由「按低水位分配失败」进入慢路径来触发；唤醒函数只在后台已经平衡（高水位以上）或判定无望时才不唤醒（`kswapd_test_hopeless` 与 `pgdat_balanced`，`mm/vmscan.c:7386-7388`）。
- **笔记 05.8 的计数有误**：笔记写 `balance_dirty_pages_ratelimited` 被 24 个 `.c` 调用，分项合计只有 13；本卡重跑 `rg -l "balance_dirty_pages_ratelimited" -g '*.c'` 得 13。
- **脏页路径不是「后台干到高水位」**：后台写回在降到后台阈值以下就停（`wb_over_bg_thresh`，`fs/fs-writeback.c:2214`），没有停与醒的间隔；它靠连续曲线节流补偿，不需要滞回。这与「停和醒用不同阈值」不冲突，但说明该规则只适用于开关式节流。
- **笔记 03.7 的计数复核通过**：18 与 395 重跑一致。
- **笔记 06.14（PSI）**：只接入两个文件，本卡不计入实例，只引用它的创建期校验。
- **笔记 03.4（带预算的轮询）**：它是消费者侧的「每轮最多处理多少」，属于后台工作者扩展点的一个旋钮，没有单独列为 S27 的规则；预算耗尽后由引擎接管重排队的细节未重读。
- **笔记 12.14（tty）**：只读了 `n_tty.c` 的节流与解除节流（`n_tty_check_throttle`、`n_tty_check_unthrottle`，`drivers/tty/n_tty.c:234-281`），驱动层 `throttle`/`unthrottle` 回调和「驱动停止发送」没有读，tty 一项证据偏弱。
- **thermal（笔记 10.12）**：只用 `drivers/thermal/thermal_core.c:447` 的 `td->threshold` 一行说明迟滞阈值，没有读 governor 的升降级逻辑。
- **pipeliner 一侧**：BUSY 的判断已由独立核对读过（`XLEN` 与高水位 `hw` 比较，`>=` 返回 -1，`pipeliner/.../commit.lua:12`）；低水位条件取自 `pipeliner/.../ClusterPipelineWorker.java:222`（`getLowWatermark` 比较，`>=` 视为没有空间）。「暂停读库」的执行点是 worker 对源 pipeline 检查 `globalThrottle` 后睡 500 毫秒（`globalThrottle`，`pipeliner/.../ClusterPipelineWorker.java:107`），本卡原文未引用，核对时补读。
- **自适应阈值**：只核实了块层 wbt 的缩放函数和脏页的速率重估，没有核实内存水位是否会随负载动态调整（`watermark_boost` 一类机制未读）。
- **业务一侧**：`Admission`、`Throttle` 这类 API 没有在作者的三个仓库里找到先例，是示意。
- **独立核对改动（2026-12-14）**：（1）固定流程第 3 步原写「余量在高水位以上就不唤醒」，源码条件是 `kswapd_test_hopeless` 或（`pgdat_balanced` 且无 `pgdat_watermark_boosted`），已改写（`mm/vmscan.c:7386-7388`）。（2）R2 的 tty 原写「积压降到 128 以下才放」，源码是 `chars_in_buffer > 128` 就不放，即 128 以内放，已改（`drivers/tty/n_tty.c:255-281`）。（3）`MAX_PAUSE` 的定义在 `mm/page-writeback.c:49`（`max(HZ/5, 1)`），原引的 1915-1930 行没有它；`MEMCG_MAX_HIGH_DELAY_JIFFIES` 的取 min 在 `mm/memcontrol.c:2318`；脏页速率重估函数是 `wb_update_dirty_ratelimit`（`mm/page-writeback.c:1330`），已分别改引。（4）原稿里裸写的 234-281 行号曾被解析到 `fs/fs-writeback.c`，已改为写全路径 `drivers/tty/n_tty.c:234-281`。（5）pipeliner 对照：自动扩容的条件补上「输出通道都没满」（`outputsFree`，`pipeliner/.../BackpressureMonitor.java:48-53`）；原文「因为通道在 Redis 里，没有等待队列可挂」作者文档没有说明，改标为本卡推断、未核实；水位默认值与校验补了行号。`commit.lua` 此前未读，现已读（`XLEN`，`pipeliner/.../commit.lua:12`）。
- **独立核对：pipeliner 现有背压逐项确认**：通道高水位 64、低水位 32（`highWatermark`、`lowWatermark`，`pipeliner/.../RuntimeConfig.java:37-38`，`docs/backpressure.md` 4.1 与第 7 节）属实；到高水位提交被拒（`XLEN >= hw` 返回 -1，`pipeliner/.../commit.lua:12`；`highWatermark` 传入处，`pipeliner/.../ClusterPipelineWorker.java:200`）属实；被拒后每 200 毫秒轮询，所有输出通道长度都小于低水位才重试（`waitForRoom`，`pipeliner/.../ClusterPipelineWorker.java:216-228`）属实；全局内存监测达到上限置限流标志，降到上限的 80% 以下解除，标志带过期时间并每次推进续期（`memoryThrottle`，`pipeliner/.../BackpressureMonitor.java:65-80`）属实。未核实：文档说的「所有读库的 pipeline 暂停」只读到 worker 在源 pipeline 上检查 `globalThrottle` 后睡 500 毫秒（`pipeliner/.../ClusterPipelineWorker.java:107`），没有逐个核对各 pipeline 类型；扩容「只在一轮计算内有效」仅据文档 5.1 节，未读代码。
- **独立核对（2026-12-14）**：引用共 105 条；改写为完整路径 7 条；行号修正 3 条；说法按源码改写 4 条；删除证据 0 条；补标识符约 75 条；计数抽查 3 个、修正 0 个（`balance_dirty_pages_ratelimited` 13 与卡一致；网络宏用户 18 与卡一致，口径见 R3；手写停队列实测 drivers/ 下 399、全树 418，卡写 395，差距 1% 未改数，仅补了口径）。未能核实：tty 驱动层回调、thermal governor、`watermark_boost` 机制，仍如上文所述未读。
