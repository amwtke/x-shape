# X11 异步与延后：机器能检查的描述

[← 回到总说明](README.md) · [构形页面](../shapes/X11-async-and-deferred.md) · [描述文件](X11-async-and-deferred.qnt)

## 写了什么

四个变体，聚焦在落地时真正会出错的地方，不是规格卡的全部规则。前三个各一个模块（聚合支付平台的试做里出过这几类问题），S57 分四个。

- **S18 `RequestCompletion`**：业务填完成回调写没写（`HAS_CALLBACK`）和结果可能从哪些入口到达（`CHANNELS`，支付场景填「同步返回、渠道回调、主动查单」三条）；落地要定「已有结论」这个标记放内存还是落库（`MARKER_STORE`）、进程会不会中途没了（`CRASHES`）、判重是查和写一步做还是分两步（`ATOMIC_MARK`）、写标记和做业务处理是否同一个事务（`SAME_TX`）以及谁先谁后（`PROCESS_FIRST`）。
- **S19 `SettleAtBoundary`**：两笔订单各自提交一次事务，提交成功后都要「记一笔」待发通知；落地要定记录是不是跟着业务数据落盘（`RECORDS_PERSISTED`）、进程会不会在提交后崩溃（`CRASHES`）、新事务会不会错用了上一个事务的登记簿（`LEDGER_REUSE_BUG`）、回滚时框架是否真的清掉了记录（`DISCARD_ON_ROLLBACK`）。
- **S21 `EventBitsSingleConsumer`**：库存变动只置位唤醒，唯一工人取位处理；落地要定取位和清位的先后（`CLEAR_BEFORE_PROCESS`）、框架是否真的保证了「同一时刻至多一个在跑」（`GUARDED_START`）。
- **S57 按时刻表触发**，四个模块：
  - `ScheduleDurability`（一个计划时刻，进程在任意两步之间没了再起，最多两次）：推进和派发的次序（`ORDER`）、运行键含不含计划时刻（`KEY`）、再派撞键怎么办（`KEY_HIT`）、待开跑的记录别人认领得到吗（`PENDING_SCANNED`）、中断办法（`INTERRUPTED`）、查的结果是不是定论（`CHECK_CONCLUSIVE`）、对方按键去不去重（`EFFECT_IDEM`）。
  - `ScheduleOwnership`（两台机器）：认领一步还是两步（`ATOMIC_CLAIM`）、记录按键唯一（`UNIQUE_KEY`）、派发前的核对写在哪（`RECHECK`）、改期作废和开跑前核版本（`VOID_PENDING`、`START_RECHECK`）、作废记录让不让出键（`VOID_RELEASES_KEY`）、代次（`FENCING`）；认领和运行的租期可以在持有者还活着时到期。
  - `ScheduleBacklog`（离散时间）：停机、错过办法与上限、整批判还是逐个判（`JUDGE`）、错过阈值、重叠办法与队长、耗时与时限、运行租期、认领的机器死掉、下一次时刻落不落盘、追平期限。
  - `ScheduleRearm`（固定间隔）：各个出口算不算下一次、停任务。

各模块用有界计数器（`attemptsLeft`、`triggersLeft`、`crashesLeft`、有限的几个计划时刻）限制规模，每条检查穷举都在秒级跑完。

## 规则对照

| 规格卡上的规则 | 描述里的名字 | 写进来了吗 | 说明 |
|---|---|---|---|
| S18 R1 恰好一次 | `exactlyOnce` | ✅ | 和 R9、R10 合并成一条：无论来源、次数、重启，业务被真正告知结论的次数 ≤ 1 |
| S18 R2 缺回调拒绝提交 | `wellFormed`（static） | ✅ | 没写完成回调，启动时就该拒绝 |
| S18 R9 已终态或查不到记录的不进业务回调；终态记录保留期长过对方最晚回调时间 | 并入 `exactlyOnce` | ✅ 只写了判重 | 同一个机制同时保证「恰好一次」和「丢弃重复」，模型没有把两者拆开；`ATOMIC_MARK=false` 时两条路同时查到「没标记」也会推翻它。模型里的标记从不清理，「查不到记录」和保留期没有查 |
| S18 R10 迟到结果不再触发完成回调；记「未知」的落记录、交给查单，查单总窗口盖住对方结果定死的时间 | 并入 `exactlyOnce` | ✅ 只写了前半 | 迟到和重复在模型里是同一种「已有结论后再报告」，不单独区分。模型里没有超时、「未知」和查单窗口，后半句没有查 |
| S18 R11 拆单父超时盖住分批跑完的时间，超时后停发、取消在途 | — | 否 | 2026-12-28 新加的规则，模型里没有拆单，也没有超时 |
| S18 R12 到 R16 切分清单落库、父请求只收口一次、收口条件和剩下的处置、多发只认一份、合并照清单点名 | — | 否 | 2026-12-28 新加的五条（切分、收口条件、合并）。模型里只有一个请求，没有拆单 |
| S18（规格卡没写）结果不能丢 | `resultNotLost` | ✅ | 写标记和做业务处理拆成两步、不同事务时，先写标记、后处理、中间进程没了，会把它推翻；这条不在卡的 R 编号里 |
| S18（规格卡没写）处理必须可重做 | 探针：`exactlyOnce` 在 `S18_process_then_mark_crash` 里被推翻 | ✅ | 先处理、后写标记，中间进程没了，标记没留下，后来者会把处理重做一遍；不是丢东西，而是要求处理函数必须幂等 |
| S18 R3、R4、R5、R6、R7、R8 | — | 否 | 和「结果只认一次」这条主线无关的独立约束（在途重复提交、回调上下文、各层私有区、同步外观、取消、拆单汇总），留给后续补 |
| S19 R1 记一笔要便宜 | — | 否 | 实现细节，模型里「记一笔」本身就是一个原子动作，天然满足 |
| S19 R2、R3、R4、R5、R6、R7、R8、R12 | — | 否 | 这份描述只建了「一个边界、一条记录」的场景，没有去检验登记失败回退、多边界声明、循环清空（含本轮失败的不再取）、预算和剩余排下一轮、积压上限、合并判重、处理幂等和重试次数上限 |
| S19 R9 不可逆动作放提交之后 | 并入两条规则 | ✅ | 框架固定流程本身保证（通知只在 `drainTx` 发，`drainTx` 只在 `committed` 之后可用） |
| S19 R11 提交后兑现 / 回滚丢弃 | `committedGetNotifiedAtEnd`、`rollbackDiscard` | ✅ | 分前后两半各写一条规则，对应「登记簿用谁的」「进程崩了记录丢了」两个真实问题 |
| S19 R13 请求线程上的收尾装得进时限 | — | 否 | 2026-12-28 新加的参数约束，是构建期的算术检查，模型里没有这些参数 |
| S21 R1 生产者只登记不改状态 | — | 否 | 模型里 `trigger` 结构上就只置位，没有另外的「改状态」入口，天然满足，不单独立一条规则 |
| S21 R2 重新读取真实状态 | 并入 `syncEventuallyFresh` | ✅ | 工人进场时读一次 `realVersion`，规则检验这个读到的值最终追上真实版本 |
| S21 R3 取走与清零原子、循环到空 | `syncEventuallyFresh` | ✅ | 这正是 `CLEAR_BEFORE_PROCESS` 这个旋钮要检验的 |
| S21 R4 同一时刻至多一个消费者 | `singleRunner` | ✅ | 对应 `GUARDED_START` 这个旋钮 |
| S21 R5、R6、R7、R8、R9、R11、R12 | — | 否 | 这份描述只建了单一对象、单一事件种类，没有去检验延时事件、转移单入口、停机顺序、优先级、唤醒幂等、路由键、消费者里再发起外部调用的情形 |
| S21 R10 处理幂等 | 并入 `syncEventuallyFresh` | ✅ | 工人每次进场都重新读真实状态再决定，天然幂等，由同一条规则间接验证 |
| S57 R1 由框架触发 | — | 否 | 代码该怎么写的约定，和运行过程无关 |
| S57 R2 下一次一步跳到未来 | `burstBounded`（间接） | ✅ 只写了效果 | 模型里一次扫描把到点的全部算完再推进，没有「漏一拍回调一次」的写法可选 |
| S57 R3 错过次数不许无声吞掉 | `allAccounted`；`S57_outage_silent_drop` | ✅ | 走过的每个计划时刻都要有去处。没有查「次数和第一个漏掉的时刻交给业务」的入参 |
| S57 R4 四项显式声明，没有缺省 | — | 否 | 构建期缺项检查。每个选项的后果由各实例给出 |
| S57 R5 逐次补有上限，补出来的过重叠 | `burstBounded`、`catchUpNotThinned`、`noPeriodLost` | ✅ | 见下面第 19 条 |
| S57 R6 不并发，待跑有上限 | `queueBounded`、`noConcurrentRun` | ✅ | 活着的持有者被接手时「不并发」保不住（`S57_run_takeover_fenced`）。卡上 2026-12-28 加的例外「顶掉不等」：模型里的 `replace` 就是顶掉当下开新的；缺省的「先请停、等旧的退出再开」没写进来 |
| S57 R7 顶掉的有结果，晚到的写入被拒 | `replacedWriteRejected`、`allAccounted`、`staleResultRejected` | ✅ | 「被顶掉」记成一个计数 |
| S57 R8 改期后旧的不生效，发射前再核 | `newNextKept`、`staleNeverStarts`、`periodRuns` | ✅ | 只建了改期；停用在 `ScheduleRearm`，删除同改期 |
| S57 R9 停任务要等在跑的结束、挡住再排 | `stoppedStays`、`stopMeansDone`、`neverStalls` | ✅ | `neverStalls` 对应第 2 节第 7 步「漏一条出口任务就停」 |
| S57 R10 下一次时刻落盘，认领一步写 | `singleClaimWinner`、`dispatchOnce`、`allAccounted`（`S57_next_in_memory`） | ✅ | |
| S57 R11 租期与接手 | `notLost`、`healthyNotDropped`、`noLiveTakeover`、`noConcurrentRun` | ✅ | 租期到期在模型里是一个事件或按格数算，续约本身没有建 |
| S57 R12 键含计划时刻 | `atMostOnce`（`S57_dispatch_first_fresh_key`）、`dispatchOnce` | ✅ 只写了键 | 「业务日期取计划时刻」是处理函数里的写法，没有建 |
| S57 R13 时区显式写，墙钟改动有处置 | — | 否 | 模型里只有一个只往前走的钟，没有日历、时区、夏令时、回拨 |
| S57 数值表第 1、2、9 行（阈值） | `healthyNotDropped`、`burstBounded` | ✅ | `S57_threshold_under_scan`、`S57_threshold_over_period`、`S57_takeover_judged_missed` |
| S57 数值表第 3、4、8 行（时限、耗时、重叠配法） | `skipsWithinTolerance`、`queueBounded`、`catchUpNotThinned` | ✅ 部分 | 第 4 行「常见耗时 < 单次时限」没建 |
| S57 数值表第 5、7 行（运行租期、追平期限） | `noLiveTakeover`、`caughtUpInTime` | ✅ 部分 | 续约间隔那条式子和「租期过长占着不放」没建。卡上 2026-12-28 去掉了「不续约、靠配长租期」这条路，`S57_run_lease_long`、`S57_run_lease_short` 查的仍是不续约时租期和耗时的关系 |
| S57 数值表第 6、10 行（认领租期对预取、同时派发量） | — | 否 | 模型里没有预取和时钟偏差，只有一个任务 |
| S57「宁可漏的只能配 `ABANDON` 或 `CHECK`」 | `atMostOnce`（`S57_advance_first_rerun`） | ✅ | 见下面第 10 到 12 条 |

## 检查结果

| 实例 | 说明 | 结果 |
|---|---|---|
| `S18_db_marker` | 判重一步做、标记和处理同一事务、标记落盘 | 三条都成立 |
| `S18_memory_marker_crash` | 同上，但标记只放内存、重启一次 | `exactlyOnce` **被推翻**；`resultNotLost` 成立 |
| `S18_missing_callback` | 没写完成回调 | `wellFormed` **被推翻**；`exactlyOnce` 成立（提交原本就该被拒绝） |
| `S18_check_then_set_race` | 判重分两步（先查后写），标记落盘 | `exactlyOnce` **被推翻**；`resultNotLost` 成立 |
| `S18_mark_then_process_crash` | 先写标记、后处理，不同事务，重启一次 | `exactlyOnce` 成立；`resultNotLost` **被推翻** |
| `S18_process_then_mark_crash` | 先处理、后写标记，不同事务，重启一次 | `exactlyOnce` **被推翻**；`resultNotLost` 成立 |
| `S19_ok` | 登记簿各用各的、落盘、回滚真的丢弃 | 两条规则都成立 |
| `S19_ledger_reuse_bug` | 新事务用了旧事务的登记簿 | `committedGetNotifiedAtEnd` **被推翻**；`rollbackDiscard` 成立 |
| `S19_memory_only_crash` | 登记只在内存，提交后崩溃一次 | `committedGetNotifiedAtEnd` **被推翻**；`rollbackDiscard` 成立 |
| `S19_no_discard_on_rollback` | 框架忘了回滚时清登记簿 | `committedGetNotifiedAtEnd` 成立；`rollbackDiscard` **被推翻** |
| `S21_ok` | 原子取位、单消费者都做到 | 两条规则都成立 |
| `S21_clear_after_process` | 处理完才清位 | `syncEventuallyFresh` **被推翻**；`singleRunner` 成立 |
| `S21_no_guard` | 没做「至多一个在跑」的检查 | `syncEventuallyFresh` 成立；`singleRunner` **被推翻** |

S57 的实例（`allRules` 指所在模块的全部规则）：

| 实例 | 说明 | 结果 |
|---|---|---|
| `S57_same_commit_ok`、`S57_dispatch_first_ok` | 待开跑的记录别人认领得到、重跑、对方按键去重 | `allRules` 成立 |
| `S57_advance_first_abandon` | 先推进、放弃 | `atMostOnce` 成立；`notLost` **被推翻**（声明过的代价） |
| `S57_advance_first_rerun` | 先推进却配重跑，对方不去重 | `atMostOnce` **被推翻** |
| `S57_advance_first_check_inflight` | 先推进配查，查不到在路上的请求 | `atMostOnce` **被推翻** |
| `S57_advance_first_check_conclusive` | 同上，查到的是定论 | `atMostOnce` 成立 |
| `S57_dispatch_first_fresh_key` | 键里用了当前时间 | `atMostOnce` **被推翻** |
| `S57_dispatch_first_hit_means_done` | 撞键就当派过 | `notLost` **被推翻** |
| `S57_dispatch_first_memory_handoff` | 先派发，待开跑的记录没人扫 | `notLost` **被推翻** |
| `S57_dispatch_first_abandon` | 先派发配放弃 | `notLost` **被推翻** |
| `S57_same_commit_not_scanned` | 同一次提交，但别人认领不到待开跑记录 | `notLost` **被推翻** |
| `S57_same_commit_not_idem` | 同一次提交、重跑、对方不去重 | `atMostOnce` **被推翻** |
| `S57_two_machines_ok` | 两台、一步认领 | `allRules` 成立 |
| `S57_reschedule_ok` | 改期与认领到期交错 | `newNextKept`、`staleNeverStarts`、`periodRuns`、`effectOnce` 成立 |
| `S57_check_then_claim` | 认领先查后改，键唯一 | `singleClaimWinner` **被推翻**；`dispatchOnce` 成立 |
| `S57_check_then_claim_no_key`、`…_no_key_no_idem` | 同上，键不唯一 | `dispatchOnce` **被推翻**；`effectOnce` 在对方去重时成立、不去重时**被推翻** |
| `S57_claim_expired_in_write` | 认领到期，核对写在更新条件里 | `dispatchOnce` 成立 |
| `S57_claim_expired_check_then_write` | 先核、下一步再写 | `dispatchOnce` **被推翻** |
| `S57_reschedule_check_then_write` | 核完、写之前改期 | `newNextKept` **被推翻**；`staleNeverStarts` 成立 |
| `S57_reschedule_no_recheck` | 哪儿都不核版本 | `staleNeverStarts` **被推翻** |
| `S57_reschedule_void_keeps_key` | 作废的记录占着键 | `periodRuns` **被推翻** |
| `S57_run_takeover_no_fencing` | 运行被接手，不比代次 | `staleResultRejected` **被推翻** |
| `S57_run_takeover_fenced`、`…_no_idem` | 比代次 | `staleResultRejected` 成立；`noConcurrentRun` **被推翻**；`effectOnce` 在对方去重时成立、不去重时**被推翻** |
| `S57_healthy_ok` | 不停机 | `allRules` 成立 |
| `S57_outage_coalesce_ok`、`S57_outage_skip` | 停机后合并、丢掉 | `allAccounted`、`burstBounded` 成立；丢掉时 `noPeriodLost` **被推翻** |
| `S57_outage_catchup_capped`、`…_enough`、`…_uncapped` | 补跑上限小于、盖住错过个数、不设 | 上限小时 `noPeriodLost` **被推翻**；够时成立；不设时 `burstBounded`、`queueBounded` **被推翻** |
| `S57_outage_silent_drop`、`S57_next_in_memory` | 丢掉不记、下一次时刻只在内存 | `allAccounted` **被推翻** |
| `S57_judge_oldest_skip` | 按最早那个判整批错过 | `onTimeNotDropped` **被推翻** |
| `S57_threshold_over_period`、`S57_threshold_under_scan` | 阈值大于周期、小于扫描间隔 | `burstBounded`、`healthyNotDropped` 分别**被推翻** |
| `S57_takeover_ok`、`S57_takeover_judged_missed` | 认领的机器死了，阈值大于、不大于租期加扫描间隔 | `healthyNotDropped` 成立、**被推翻** |
| `S57_overlap_skip_ok`、`…_long_timeout` | 跳过；时限过长 | `skipsWithinTolerance` 成立、**被推翻** |
| `S57_overlap_keep_one`、`…_queue_unbounded` | 只留一个；队长不限 | `queueBounded` 成立、**被推翻** |
| `S57_overlap_replace`、`…_no_fencing` | 顶掉且耗时长于周期；不比代次 | `notStarved` **被推翻**；`replacedWriteRejected` 成立、**被推翻** |
| `S57_catchup_with_skip`、`…_keep_one`、`…_replace`、`…_queue_short` | 逐次补配错 | `catchUpNotThinned` **被推翻** |
| `S57_catchup_in_time`、`S57_catchup_too_slow` | 追平期限够、不够 | `caughtUpInTime` 成立、**被推翻** |
| `S57_run_lease_long`、`S57_run_lease_short` | 不续约，租期长过、短于耗时 | `noLiveTakeover` 成立、**被推翻** |
| `S57_rearm_ok` | 固定间隔做对 | `allRules` 成立 |
| `S57_rearm_missing_exit`、`S57_rearm_after_stop`、`S57_stop_no_wait` | 漏出口、停了又排、停不等 | `neverStalls`、`stoppedStays`、`stopMeansDone` 分别**被推翻** |

以上 105 条 `@check`（S18 14 条、S19 7 条、S21 5 条、S57 79 条）全部用穷举跑通，和预期一致。

## 检查器查出了什么

1. **判重标记只放内存，进程一重启就会被重复采纳。** 渠道回调先到，标记为「已有结论」，业务被告知一次。进程重启，内存标记归零。同步返回又到一次，框架以为是第一次报告，再次告诉业务「有结论」，处理次数变成 2。判重标记只要进程可能重启，就必须落盘。

2. **判重即使落了盘，只要是「先查、再写」两步，照样能被同时绕过。** 两条路同时查到「没标记」，都接着往下走，各自把业务处理做一遍。落盘挡不住这种情况，判重必须是查和写一步做（唯一键或条件更新）。

3. **写标记和做业务处理分成两步、不在同一事务里，先写标记会把处理这件事丢掉。** 标记先落盘，业务处理是单独一步。标记写完、处理还没做，进程没了。标记还在，挡住了所有后来者，但业务处理永远没有被真正做完。写标记和做业务处理必须在同一个事务里，否则进程重启会丢处理。

4. **顺序反过来、先处理后写标记，进程中途没了不会丢，但会把处理重做一遍。** 业务处理完、记号还没写，进程没了。记号没能落盘，后来的渠道报告查不到「已有结论」，又把业务处理重做了一遍。走这条路线，业务处理必须可以安全地重做。

5. **新事务如果用错了登记簿，提交成功的订单可能永远不会被通知。** 订单 A 提交、登记、兑现，一切正常。订单 B 开始事务时，框架把登记簿指向了 A 用过的那本。B 的「记一笔」实际写进了 A 的登记簿，B 的事务照常提交成功，但边界处理去查「B 自己的登记簿」时是空的，B 永远不会被通知。新事务必须使用自己的登记簿，不能复用上一个事务遗留的引用。

6. **登记只在内存里，提交和边界处理之间进程一崩，待发的通知就彻底丢了。** A 提交成功，记录只在内存，进程在边界处理把它取出来之前重启，记录直接消失，没人补。这类待发记录只要进程可能重启，就必须跟着业务数据落盘。

7. **处理完才清位，处理期间又来的变动会被悄悄合并掉。** 先清后处理的写法会在工人退出前再看一眼，发现处理期间又有新变动就再处理一轮；先处理后清的写法会在工人退出时把处理期间到达的变动也一并当成「反正刚处理过」而清掉，渠道上停在一个旧版本号，从此不再有人去推新的。取位必须在进场时原子完成，不能等处理完才清。

### S57 按时刻表触发

**进程在每个时刻没了，各会怎样**（`ScheduleDurability`，都假设下一次时刻落盘、认领过期后能重认）：

| 进程没在 | 先推进再派发 | 先派发再推进 | 同一次提交 |
|---|---|---|---|
| 认领后，第一次写之前 | 重认，不多不少（停得久会走错过办法） | 同左 | 同左 |
| 两次写之间 | 少一次 | 再派一次；键含计划时刻时撞上旧记录 | 没有这个间隙 |
| 写完、开跑前 | 记录别人认领得到就照做，认领不到就少一次 | 同左 | 同左 |
| 跑到一半 | 看中断办法：放弃少一次；重跑、查可能多一次 | 同左 | 同左 |

8. **撞键不能一律当「派过了」。** `S57_dispatch_first_hit_means_done`：派发（记录落盘、交给本进程的执行者）后、推进前进程没了；别人重认、再派、撞键、推进。记录永远停在待开跑。卡上写「`DISPATCH_FIRST` 再派一次，靠运行键挡住」，照字面做会从「可能多跑」变成少跑。撞键时要看记录状态：待开跑的重新交给执行者，做完或在别人手里的才丢。
9. **待开跑的记录要有人扫，这个前提不只属于 `SAME_COMMIT`。** `S57_dispatch_first_memory_handoff`：撞键会接着交，但进程没在推进之后、开跑之前，下一次时刻已经走了，没人再碰这条记录。三种次序下，「派发」要么进可靠队列，要么记录能被别人认领。
10. **「宁可重不能漏」也限制中断办法。** 卡上只说选「宁可漏」的配 `ABANDON` 或 `CHECK`。反过来 `DISPATCH_FIRST` 配 `ABANDON` 照样少一次（`S57_dispatch_first_abandon`）。
11. **次序管不到执行中途。** `SAME_COMMIT` 只保证「记录和推进」不多不少。跑到一半没了仍要在少做和重做里选：放弃少一次，重跑在对方不去重时多一次（`S57_same_commit_not_idem`）。卡上「两样都不许且同库：`SAME_COMMIT`」还要加上副作用按运行键幂等。
12. **`CHECK` 不自动等于「不会重」。** `S57_advance_first_check_inflight`：请求发出、对方还没做完，进程没了；接手的查到「没做」，再发，两个都到。查不到要分「确定没做」和「还不知道」，不知道时不能重发；或对方按键去重。
13. **认领先查后改，多数时候被运行键兜住。** `S57_check_then_claim`：两台都以为认到了，但键唯一时只有一条记录。键不唯一时两台都派，对方不去重就做两次。兜底不等于可以不做一步认领。
14. **「派发前核一次」不够，核对要写进推进那次更新的条件里。** `S57_reschedule_check_then_write`：核完认领和版本，写之前运营改了时间表；旧持有者随后用旧时刻表算出的下一次盖掉新值。开跑前那一核只挡住旧记录，挡不住这个覆盖。认领到期被别人认走同理（`S57_claim_expired_check_then_write`）。开跑前的核版本也要和占住记录是同一步。
15. **改期作废的记录不能继续占着键。** `S57_reschedule_void_keeps_key`：记录待开跑时改期（1 号 01:00 改到 02:00），旧记录作废；新时刻到点，按账期或日期算出同一个键，撞键丢掉，这个账期再没人做。卡上草图的键正是 `plannedDate`。要定：作废的记录让出键（带版本换代重开），做完的仍然挡。
16. **代次挡得住写，挡不住同时跑。** 运行租期到期而持有者只是慢，接手后两台同时在做（`S57_run_takeover_fenced`：`noConcurrentRun` 被推翻）。R6「同一任务不并发」只在租期不误判时成立；对外的调用靠对方按键去重。
17. **整批怎么判错过，卡上没定。** `S57_judge_oldest_skip`：停机恢复时到点的一批里，最早的超了阈值、最后一个正好到点；按整批处理，`SKIP` 把这个准点的也丢了。要定成逐个判：超过阈值的按错过办法，没超过的照常派。这样合并时一次扫描最多派两个（合并出的一个加准点的一个），第 8 节验收里「合并时派发 1 次」要跟着说清。
18. **`REPLACE` 也要求常见耗时小于周期。** `S57_overlap_replace`：每次都在做完前被下一次顶掉，连续三次没有一次做完，只要时刻表不停就永远做不完。卡上「常见耗时 < 周期」那一行只列了 `KEEP_ONE`、`QUEUE`、`CATCH_UP`。
19. **补跑上限和「账期一个不能漏」直接冲突。** `S57_outage_catchup_capped`：上限小于停机错过的个数就丢最早的账期。卡在典型场景里说了要留足，但停机多长没有上界；账期类任务应当能声明「超上限时停下告警、保留全部待补」，或把丢掉的记成可补做的记录。`CATCH_UP` 配 `SKIP`、`KEEP_ONE`、`REPLACE` 或队长小于上限，补出来的都会少（`S57_catchup_*`）。

## 建议回写到规格卡的

| 规格卡 | 要补的内容 | 类别 |
|---|---|---|
| S18 | 判重的「查」和「写」必须是一步，不能分两步 | 落地时要定的事 |
| S18 | 写标记与做业务处理要在同一个事务里 | 落地时要定的事 |
| S18 | 先处理后写标记时，处理函数必须可重做 | 给扩展点作者的要求 |
| S19 | 新事务必须用自己的登记簿，不能复用上一个事务的引用 | 卡上说得不清 |
| S19 | 待发记录要不要落盘，决定进程重启后通知会不会丢 | 落地时要定的事 |
| S57 | 撞键时看记录状态，待开跑的重新交给执行者 | 落地时要定的事「进程中途没了」 |
| S57 | 三种次序都要求：派发进可靠队列，或待开跑记录能被别人认领 | 同上、扩展点表 |
| S57 | `DISPATCH_FIRST`（宁可重不能漏）不配 `ABANDON`；`SAME_COMMIT` 要「两样都不许」还需副作用幂等 | 第 5 节表、构建期检查 |
| S57 | `CHECK` 分「没做」和「不知道」，不知道不重发 | 扩展点「中断办法」 |
| S57 | 版本和认领的核对写进推进、占住记录的更新条件里 | 第 2 节第 3 步、硬规则 4 |
| S57 | 改期作废的记录让出运行键 | 落地时要定的事「改时间表」 |
| S57 | 错过逐个判，没超过阈值的照常派 | 第 2 节第 4 步、验收办法 |
| S57 | 「常见耗时 < 周期」加上 `REPLACE` | 数值关系表第 4 行 |
| S57 | 接手活着的持有者时 R6 保不住，对外调用靠幂等 | R6、R11 |

S57 的九行已在 2026-12-28 写回卡里：第 2 节第 3、4 步，扩展点表（`CATCH_UP` 的超限办法、`KEEP_ONE` 留哪个、`SAME_COMMIT` 和 `CHECK` 的说明），「落地时要定的事」三行，数值表第 4、8 行，硬规则 4、11、12、13。

## 没覆盖的

- S18 的拆单合并（R8、R11 到 R16）、取消、同步外观、各层私有区：模型里只有一个请求。拆单这一半 2026-12-28 补了五条规则，值得单独建一个模块，留给后续。
- S18 的几个时限配得拢不拢（同步等待与请求超时、查单窗口、终态记录保留期、拆单父超时）：模型里没有时间，也不清理标记。
- S19 的多边界声明、预算、欠账上限、收尾时间求和、失败重试与转死信、合并记录超时后重试：这份描述只用了一个边界、一条记录，没有去检验这些。
- S21 的优先级、延时事件、停机顺序、路由键：这份描述只建了单一对象、单一事件种类，没有去检验这些。
- 三个模块之间的协作关系（S18 的完成回调变成 S21 的一个事件、S19 的边界处理里调用 S18 请求）没有联合建模，只各自独立验证。
- S57 的时区、夏令时、墙钟被改（R13）：模型里只有一个往前走的钟。
- S57 的认领预取与时钟偏差、续约间隔的式子、全局派发名额（数值表第 6、10 行和第 5 行的一半）：没有预取、没有续约、只有一个任务。
- S57 的必答项缺省和构建期抛异常（R4）、不自己起定时器（R1）：和运行过程无关。
- S57 在 2026-12-28 查重后加的几处没写进来：请停过的运行不自动拉起；时限到和顶掉先发请停、旧的退出前不开新的（模型里时限一到运行就算结束）；运行记录保留期（模型里记录从不清理）；时限式里扣掉停下耗时（数值表第 3 行，`skipsWithinTolerance` 查的是时限一到就结束）。
- S57 的四个模块彼此独立：次序和进程崩溃在单机上查，两台机器的认领和改期不含进程重启，停机和重叠用离散时间、不含认领竞争（只建了认领的机器死掉这一种）。
