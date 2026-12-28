# X10 发布与下线：机器能检查的描述

[← 回到总说明](README.md) · [构形页面](../shapes/X10-publish-and-retire.md) · [描述文件](X10-publish-and-retire.qnt)

## 写了什么

**S15 两段式生命周期**（`TwoPhaseLifecycle`）：业务填「初始化会不会失败」；框架固定「建造→发布→使用→摘牌→release」五步，发布不可失败、release 只有一个出口。落地要定：状态放内存还是落盘、进程中途没了怎么办、多个参与者同不同时来、「查到」和「加引用计数」是不是同一步。

**S16 关闸排空**（`GateAndDrain`）：业务填「改动会不会失败」；框架固定「关闸→排空→改→开闸」四步，可恢复的闸，开闸必须在所有路径（包括改失败）上执行。落地要定：暂停标记放内存还是落盘、是不是多实例部署、排空期限多长、到期怎么办、改失败还开不开闸。

**S55 协作式停止**（`CooperativeStop`、`StopWindDown`、`StopTiming`）：业务填「同时到认谁、清理段删不删东西、做完接不接下一道、对外调用去不去重、子动作取法、几个时间数」；框架固定「递记号→单元边界自查→收尾与清理→写终态→停止方等」。分三个模块是为了让状态空间小：第一个管记号、终态、续做、自动拉起和进程死掉；第二个管看到记号以后的新活、子动作、补偿；第三个按整数拍走时间。落地要定：记号放哪、带不带轮次号、是不是独立字段、判死时停在单元中间记什么、「结果不明」查不查清再续、巡检拦哪些、等不到怎么办。

各模块都用 `any{}` 把各个动作接成一台状态机，末尾都有一句不带条件的 `s' = s` 兜底，避免穷举时被当成卡死。

## 规则对照

| 规格卡上的规则 | 描述里的名字 | 写进来了吗 | 说明 |
|---|---|---|---|
| S15 R1 发布是最后一步、之后不再可失败 | `publishRequiresOk` | 是 | 配 `PUBLISH_CHECKS_OUTCOME` 开关：框架少做这一步校验会怎样 |
| S15 R2 发布前失败走弃，发布后失败只放不删 | 部分覆盖 | 部分 | 本描述把「建造阶段能不能被查到」单独建模成 `noAcquireBeforeBuilt`；「发布后只许放引用」已经是框架固定流程的结构（没有直接删的动作），没单独立一条规则 |
| S15 R3 只有 release 能释放，不许空实现 | 未覆盖 | 否 | release 回调本身是否实现、是否为空，是代码结构问题，不是状态机能查的运行时规则 |
| S15 R4 查找要么带引用要么失败 | `noAcquireBeforeBuilt`（对应用法的一部分） | 部分 | 本描述把这条和「别碰到没建好的对象」合并检查；原子/非原子的进入差异见 `ATOMIC_ACQUIRE` |
| S15 R5 先摘牌、等引用归零、再拆 | `noUseAfterRelease` | 是 | 配 `ATOMIC_ACQUIRE`（两步查找的同时来）和 `STORE`/`CRASHES`（内存记录被进程重启冲掉） |
| S15 R6 不许复活 | `neverRevived` | 是 | 配 `ALLOW_REPUBLISH` 开关 |
| S15 R7 带引用计数的对象必须动态分配 | 未覆盖 | 否 | 这是内存管理方式的约束，和本描述的状态机规则不是一回事 |
| S15 R8 计数溢出宁可泄漏不误释放 | 未覆盖 | 否 | 本描述的 `refcount` 范围很小（2 个参与者），没有建模溢出场景 |
| S15 R9 状态字只能在发布/撤销发布两处写 | 未覆盖 | 否 | 这是「没有 setter」的代码结构约束，不是运行时规则 |
| S16 R1 进入必须可失败、必须处理失败 | `noEntryAfterClose`（间接） | 部分 | 本描述直接检查「关着的时候有没有漏进来」，没有单独检查「失败分支有没有被处理」 |
| S16 R2 关闸开闸成对、可嵌套 | 未覆盖 | 否 | 为了控制状态空间没建模嵌套深度，只建模了单层的关/开 |
| S16 R3 不得在持有进入的上下文里等排空 | 未覆盖 | 否 | 这是调用栈层面的约束（锁依赖检查），不是这份计数抽象能表达的 |
| S16 R4 不同层级的闸用不同名字 | 未覆盖 | 否 | 本描述只建模了一层闸（freeze），没有建模 quiesce 那一级 |
| S16 R5 先关闸、再排空、再改 | `modifyOnlyWhenDrained` + `noEntryAfterClose` | 是 | 顺序错了在这里表现为「改的时候还有在途」或者「闸没真的生效」 |
| S16 R6 排空要有时限，超时要有升级手段 | `drainHasDeadlineResolution` | 是 | 配 `ON_TIMEOUT` 三选一，`"keepWaiting"` 是没有明确结论的坏做法 |
| S16 R7 可恢复的闸，开闸必须在所有路径上执行（含改动失败和放弃改动）；永久关闭的不开 | `mustReopenAfterModify` | 部分 | 配 `REOPEN_ON_FAILURE`：改失败是否也开闸。这条不变式只看改动做完之后；放弃改动那条路由 `ON_TIMEOUT = "abortReopen"` 直接写成开闸，没单独查；模型里没有永久关闭 |
| S16 R8 永久关闭后不许再开闸 | 未覆盖 | 否 | 本描述只建模「暂停一下再恢复」的场景，没建模永久关闭（那种情况并入 S15 的下线） |
| S16 R9 进入退出必须成对 | 未覆盖 | 否 | 用计数抽象代替逐个追踪，成对关系由 X05 的作用域资源负责，这里不重复 |
| S16 R10 在途非零时不得执行改动；升级手段之后只再等有上限的复查时限，到点放弃本次改动 | `modifyOnlyWhenDrained`（只管前半句） | 部分 | 2026-12-28 新加。前半句有 `S16_force_proceed` 反例；模型到期就直接按 `ON_TIMEOUT` 处理，没有升级手段和复查时限这两步 |
| S16 R11 （多实例）确认所有实例都已看到关闸，才开始看在途计数 | 未覆盖 | 否 | 2026-12-28 新加。模型里 `"durable"` 的标记所有实例立刻看到，没有传播延迟和缓存有效期 |
| （规格卡没写）暂停标记放内存，进程重启后悄悄放开 | `noSilentReopenAfterCrash` | 是 | 规格卡没写「进程没了怎么办」，这是落地时要定的事 |
| S55 R1 停止方只递记号 | `stoppedMeansExited`、`noTwoWorking`、`noUnitDoneTwice` | 是 | `S55_stopper_writes_stopped` |
| S55 R2 递完记号要叫醒 | `seenWithinBound` | 是 | `S55T_sleep_not_woken`；打断阻塞调用和睡眠同一个形状，没单独建 |
| S55 R3 开工前和每个单元边界查，间隔有上限 | `noUnitAfterAcceptedStop`、`seenWithinBound` | 是 | `S55_no_check_at_start`；长单元内部的查看点按「单元切小」理解 |
| S55 R4 本轮内只进不退；暂停另起名字 | `requestStaysOnRecord`、`stopIsPerRound` | 部分 | `S55_retract`、`S55_flag_across_rounds`；可撤的暂停没建 |
| S55 R5 不开新单元、不派新活、不重排自己 | `noUnitAfterAcceptedStop`、`noNewWorkAfterSeen` | 部分 | `S55W_work_after_seen`；「把自己重新排进队列」没单独建 |
| S55 R6 子动作逐个声明取法，晚派出的带停 | `lateChildCarriesStop`、`stoppedMeansChildSettled`、`noOverlappingChild` | 是 | 三种取法各有实例；模型只有一个子动作 |
| S55 R7 清理补偿不被打断，但有时限 | `nothingLeftAfterStopped`、`windDownResolves`、`deadStoppedRunCleaned` | 是 | `S55W_cleanup_interrupted`、`S55W_wind_down_waits`、`S55W_dead_no_cleanup` |
| S55 R8 请停和已停是两个状态，退出后才写已停 | `stoppedMeansExited` | 是 | `S55_stopper_writes_stopped` |
| S55 R9 已停、做完、失败、结果不明分开；没人叫停而停下的另记中断待续 | `unresolvedNotStopped`、`stoppedImpliesRequested` | 部分 | `S55_kill_marks_stopped`、`S55_readfail_marks_stopped`。「线程被中断记中断待续」那一半 2026-12-28 新加，没写进来；模型里调用超时一律记结果不明，重做保护成立记中断待续那一支没建 |
| S55 R10 进度只推到做完处，和结果的绑法照 S53 三选一 | `progressNotAhead`、`noUnitDoneTwice` | 部分 | `S55_progress_first`。单元是对外调用，进不了同一事务，模型按「调用、记进度两步」建；另两种绑法没建 |
| S55 R11 停止方有时限，到点列名单并升级 | `stopWaitResolves`、`compliantNotEscalated` | 部分 | `S55T_wait_forever`；名单内容没建 |
| S55 R12 停下和不许自动重起分开定 | `noAutoRestartAfterStop` | 是 | `S55_retry_after_failed`、`S55_flag_only_in_status`、`S55_memory_flag_restart`；「定义里显式写了才自动重起」那一支没建 |
| S55 R13 同时到认谁写死，条件更新裁决 | `tieFollowsDefinition`、`finishedProductKept`、`noFollowUpAfterStop` | 是 | `S55_unconditional_finish`、`S55_stopped_wins_deletes`、`S55_completed_wins_follow_up` |
| S55 R14 停止请求可重复发，没在跑的明确回答 | `endedNotOverwritten` | 部分 | `S55_request_on_ended`；重复发靠动作前提挡住，「不支持停」没建 |
| S55 R15 读记号连续失败按请停处理；单次读有时限，挂住也算失败 | `lostContactStops`、`aliveNotDeclaredDead` | 部分 | `S55T_no_read_limit`、`S55T_dead_before_self_stop`。单次读时限和读挂住没写进来 |
| S55 R16 「请停」单独落库，请过停的任何终态都不自动拉起 | `noAutoRestartAfterStop`、`requestStaysOnRecord` | 是 | `S55_flag_only_in_status`、`S55_retry_after_failed`。检查器先查出，2026-12-28 写回卡 |
| S55 R17 清理按进度，下一道工序看请停字段 | `finishedProductKept`、`noFollowUpAfterStop` | 是 | `S55_stopped_wins_deletes`、`S55_completed_wins_follow_up`。同上 |
| S55 R18 在途调用没拿到结果（含死在单元中间）记结果不明，对外调用带幂等键、对方认、保留期够的记中断待续续做；叫停后死了由恢复流程补清理 | `noUnitDoneTwice`、`deadStoppedRunCleaned` | 是 | `S55_kill_mid_call_interrupted`、`S55W_dead_no_cleanup`。同上。例外那一支对应 `S55_kill_mid_call_idempotent`（按单号去重）；保留期、活着时被中断或超时的那两种没建 |
| S55 R19 放任只许用于不用撤、重派无害的子动作 | `nothingLeftAfterStopped`、`noOverlappingChild` | 是 | `S55W_abandon_needs_undo`、`S55W_abandon_resume`。同上 |
| S55 记号落库（落地时要定的事） | `requestStaysOnRecord`、`noUnitAfterAcceptedStop` | 是 | `S55_memory_flag_remote`、`S55_memory_flag_restart` |
| S55 几个数之间要算得拢 | `compliantNotEscalated`、`seenWithinBound`、`shutdownFitsGrace`、`aliveNotDeclaredDead` | 是 | 五条式子各有坏实例。`shutdownFitsGrace` 只看业务填的数，是静态求值。判死那条模型里按 `D > 心跳最大间隔` 建，卡上已换成 S37 R8 的式子，丢心跳没建；失联式子里的单次读时限、和 S16 的合账、和 S36 的再等没写进来 |

## 检查结果

| 实例 | 结果 |
|---|---|
| `S15_ok`（不先登记、发布前检查、原子进入、落盘、不许复活） | 四条规则全部成立 |
| `S15_register_before_init`（先登记后初始化） | `noAcquireBeforeBuilt` 被推翻 |
| `S15_publish_skips_check`（框架发布前不检查初始化结果） | `publishRequiresOk` 被推翻 |
| `S15_nonatomic_race`（查到和加计数拆成两步） | `noUseAfterRelease` 被推翻 |
| `S15_memory_crash`（状态只在内存，进程重启） | `noUseAfterRelease` 被推翻 |
| `S15_allow_republish`（允许同一编号拆完重来） | `neverRevived` 被推翻 |
| `S16_ok`（真的看闸、有期限、到期放弃、失败也开闸、落盘） | 五条规则全部成立 |
| `S16_entry_not_gated`（进入不检查闸） | `noEntryAfterClose` 被推翻 |
| `S16_multi_instance_memory`（标记在内存、多实例） | `noEntryAfterClose` 被推翻 |
| `S16_force_proceed`（排空到期强行进入改动） | `modifyOnlyWhenDrained` 被推翻 |
| `S16_keep_waiting`（排空到期也不管） | `drainHasDeadlineResolution` 被推翻 |
| `S16_no_reopen_on_failure`（改失败不开闸） | `mustReopenAfterModify` 被推翻 |
| `S16_crash_forgets_pause`（标记在内存，进程重启） | `noSilentReopenAfterCrash` 被推翻 |
| `S55_ok`、`S55_ok_completed_wins`（认已停且清理不删东西；认做完且清理删半成品） | 全部成立 |
| `S55_stopper_writes_stopped`（停止接口直接写已停） | `stoppedMeansExited`、`noTwoWorking`、`noUnitDoneTwice` 被推翻 |
| `S55_memory_flag_remote`（记号在内存，干活的在别处） | `noUnitAfterAcceptedStop`、`requestStaysOnRecord` 被推翻 |
| `S55_memory_flag_restart`（记号在内存，看到前重启） | `noAutoRestartAfterStop` 被推翻 |
| `S55_no_check_at_start` | `noUnitAfterAcceptedStop` 被推翻 |
| `S55_request_on_ended` | `endedNotOverwritten` 被推翻 |
| `S55_flag_across_rounds` | `stopIsPerRound` 被推翻 |
| `S55_unconditional_finish`（写终态先读后写） | `tieFollowsDefinition` 被推翻 |
| `S55_stopped_wins_deletes` | `finishedProductKept` 被推翻 |
| `S55_completed_wins_follow_up` | `noFollowUpAfterStop` 被推翻 |
| `S55_progress_first` | `progressNotAhead` 被推翻 |
| `S55_kill_marks_stopped` | `unresolvedNotStopped` 被推翻 |
| `S55_kill_mid_call_interrupted`（停在调用中间记中断待续） | `noUnitDoneTwice` 被推翻 |
| `S55_kill_mid_call_idempotent`（同上，但按单号去重） | `noUnitDoneTwice` 成立 |
| `S55_resume_without_reconcile` | `noUnitDoneTwice` 被推翻 |
| `S55_mark_without_kill`（没确认死就记） | `noTwoWorking` 被推翻 |
| `S55_retract` | `requestStaysOnRecord`、`noUnitAfterAcceptedStop` 被推翻 |
| `S55_false_suspect`（判死判错，有轮次号挡写、按单号去重） | `noTwoWorking` 被推翻；`noUnitDoneTwice` 成立 |
| `S55_retry_after_failed` | `noAutoRestartAfterStop` 被推翻 |
| `S55_flag_only_in_status` | `noAutoRestartAfterStop` 被推翻 |
| `S55_readfail_marks_stopped` | `stoppedImpliesRequested` 被推翻 |
| `S55W_ok_cancel_wait`、`S55W_ok_wind_down`、`S55W_ok_abandon` | 全部成立 |
| `S55W_abandon_needs_undo`、`S55W_cleanup_interrupted` | `nothingLeftAfterStopped` 被推翻 |
| `S55W_abandon_resume` | `noOverlappingChild` 被推翻 |
| `S55W_late_child` | `lateChildCarriesStop` 被推翻 |
| `S55W_work_after_seen` | `noNewWorkAfterSeen` 被推翻 |
| `S55W_child_timeout_stopped` | `stoppedMeansChildSettled` 被推翻 |
| `S55W_wind_down_waits` | `windDownResolves` 被推翻 |
| `S55W_dead_no_cleanup` | `deadStoppedRunCleaned` 被推翻 |
| `S55T_ok`、`S55T_ok_serial` | 全部成立 |
| `S55T_wait_ignores_children`、`S55T_serial_as_parallel` | `compliantNotEscalated` 被推翻 |
| `S55T_sleep_not_woken` | `seenWithinBound` 被推翻 |
| `S55T_wait_forever` | `stopWaitResolves` 被推翻 |
| `S55T_no_read_limit` | `lostContactStops` 被推翻 |
| `S55T_dead_before_self_stop`、`S55T_dead_too_fast`、`S55T_silent_wind_down` | `aliveNotDeclaredDead` 被推翻 |
| `S55T_lost_long_d`（失联，D 配够） | `aliveNotDeclaredDead`、`compliantNotEscalated` 成立 |
| `S55T_grace_too_short` | `shutdownFitsGrace` 被推翻 |

以上 100 条 `@check`（S15 10 条、S16 12 条、S55 78 条）和预期一致，每条在 30 秒内完成。除 `shutdownFitsGrace` 两条是静态求值外，都用穷举模式（`quint verify --backend=tlc`）。

## 检查器查出了什么

1. **查找和占用必须是同一步，拆成两步会撞上刚被拆掉的对象，不需要进程重启也会发生。** 反例：参与者先看了一眼确认对象还在，这一步没有同时占上名额；就在它真的把计数加上去之前，框架已经摘牌、确认没人用、把对象拆了；随后那个参与者才把计数加上，此时对象已经不存在，但框架的计数却显示「有人在用」。查找和「占一个名额」必须是同一步，不能分成「看一眼」和「真的拿」两次操作。

2. **「谁在用」「正不正在暂停」这类状态只要放在内存里，进程一重启，两个构形都会出问题，表现不一样。** S15 这边：进程重启后框架会忘记「谁还握着引用」，如果随后走到丢弃分支，就会把一个其实还有人在用的对象标记为「已拆」。S16 这边：进程重启后框架会把「正在暂停」整个忘掉，直接当作什么事都没发生、重新开闸放行，哪怕这次暂停本来还没正式结束。结论是：这类状态只要进程可能重启，就必须落盘，不能只在内存里。

3. **多实例下，暂停标记放内存等于没暂停。** 反例：只要有不止一个实例在跑，而暂停标记只记在发起暂停的那个实例的内存里，别的实例完全不知道这件事，会继续按「闸是开着的」处理新请求。多实例时，暂停标记必须是所有实例都能看到的共享状态（落盘或者等价的共享存储），不能是单实例内存变量。

4. **排空没有期限，到期这件事永远不会有个说法。** 反例：如果「到期后怎么办」没有写进设计，框架只能在「正在排空」里一直耗着，到了设定的等待预算也没有任何动作把状态推进下去。落地时必须显式回答「等多久、超时后怎么办」，不能语焉不详。卡上现在的答法是：走升级手段，再等有上限的复查时限，在途仍非零就放弃本次改动（R10），不能带着在途请求硬改。

5. **可恢复的闸，改动失败也必须开闸，这是会漏掉的一步。** 反例：如果把「开闸」只写在成功路径上、没有放进 `finally`，一次改动失败就会让闸永久关闭，所有后续请求都进不来，这比改动本身失败的影响大得多。

6. **（S55）停止接口直接写「已停」，续做会和还没停的执行方同时做同一批。** `S55_stopper_writes_stopped`：第一轮正卡在打款调用里，停止方写「已停」，人点续做，第二轮从同一个进度位置开始，两轮都调了对方。卡上 R1、R8 已经挡住，这里确认它是必要的。

7. **（S55）停在单元中间被判死或强杀，记「中断待续」会重复做。** `S55_kill_mid_call_interrupted`：对方已经收下这一笔，进度还没记，执行方被杀，记「中断待续」，续做重打。卡上第 2 节一处说「执行方死了记中断待续」，另一处说「调用没回记结果不明」，硬规则 2 只写了前一句。该定：死的时候有单元开了头没记账的，记「结果不明」，查清才能续做；或者对外调用按业务单号去重（`S55_kill_mid_call_idempotent` 成立）。外部调用进不了「和单元结果同一事务」。

8. **（S55）轮次号挡得住旧执行方写库，挡不住它调对方。** `S55_false_suspect`：活着的执行方被判死，记「中断待续」，续做起第二轮；旧的照样开下一个调用，两边同时在打款。这里不出重复只是因为对方按单号去重。卡上「接手前用轮次号或防护令牌挡住旧执行方写入」不够，有对外动作的单元必须另带业务幂等键。

9. **（S55）「请停」要单独落一个字段，不能只是状态的一个取值。** `S55_flag_only_in_status`：受理请停后执行方死了，状态从「请停」改成「中断待续」，叫停过这件事随之消失，巡检照硬规则 12 看不出来，拉起来接着跑。

10. **（S55）只按状态名拦自动拉起不够。** `S55_retry_after_failed`：受理请停后当前单元报错，记「失败」，重试机制拉起新一轮。硬规则 12 只点了「请停」「中断待续」「已停」。该定：本轮受理过请停的，不论记成什么终态（含失败、结果不明）都不自动拉起。

11. **（S55）读记号失败「按请停处理」，没人叫停时不能记「已停」。** `S55_readfail_marks_stopped`：存储抖动，执行方自己停下并记「已停」，没有发起人和原因，按缺省又不许自动重起，任务就静悄悄停在那儿。该定：记「中断待续」并写原因，告警，能否自动续另定。

12. **（S55）判死时限还要大于「失联到自己停完」的时间。** `S55T_dead_before_self_stop`：U=2、D=3 合卡上的 `D > 心跳最大间隔`；失联后读失败上限 2 次，执行方还在做第二个单元就被判死，续做起来就是两个人。该定：`D > 读失败上限 × 读间隔 + C + F`；停止方的 W 在失联时同样要按这条路算（`S55T_lost_long_d` 配 W=6、D=7 成立，联通时 W=5 就够）。

13. **（S55）认「已停」时，清理段会把做完了的产物当半成品删掉。** `S55_stopped_wins_deletes`：最后一个单元做完，记号刚好到，记「已停」，清理段删导出文件。该定：清理按「进度到没到头」决定删不删，不能只按终态。

14. **（S55）认「做完」时，接在「做完」后面的下一道会照常启动。** `S55_completed_wins_follow_up`：运营发现名单有错点了停止，恰好最后一批做完，记「做完」，下一道自动开跑，叫停被吞掉。该定：后续步骤的触发要连本轮的请停字段一起看，回执要告诉停止方「已做完，停止未生效」。

15. **（S55）放任的子动作，父记「已停」时它还在跑。** `S55W_abandon_resume`：续做又派一个，两个重叠；`S55W_abandon_needs_undo`：补偿做完以后它才预占成功，没人撤。该定：只有做出来的东西不用撤、并且重派是幂等的子动作才许放任。

16. **（S55）叫停以后执行方死了，清理和补偿没人做。** `S55W_dead_no_cleanup`：记「中断待续」，又不许自动续跑，预占永远挂着。该定：恢复流程对「受理过请停又死了」的任务先停子动作、再跑清理补偿（只跑清理，不开新单元），做完才改状态。

17. **（S55）要等的子动作到时限没停下，父不能记「已停」。** `S55W_child_timeout_stopped`。卡上写了收尾超时记「结果不明」，没明说子动作到点没确认也算。

## 建议回写到规格卡的

| 规格卡 | 要补的内容 | 类别 |
|---|---|---|
| S15 | 查找和占用引用必须是同一步，不能拆成「看一眼」和「真的拿」 | 卡上说得不清 |
| S15 | 「谁还握着引用」这类状态要不要落盘，进程可能重启就必须落盘 | 落地时要定的事 |
| S16 | 暂停标记在多实例部署下必须是共享状态，不能只放单实例内存 | 落地时要定的事 |
| S55 | 停在单元中间被判死或强杀记「结果不明」，查清再续；对外调用另带业务幂等键 | 第 2 节「落地时要定的事」、硬规则 2 |
| S55 | 轮次号只挡写库，挡不住对外调用 | 第 2 节「落地时要定的事」 |
| S55 | 「请停」是独立的落库字段，改状态不抹掉；本轮受理过请停的任何终态都不自动拉起 | 硬规则 12、R12 |
| S55 | 读记号失败而停、没人叫停的，记「中断待续」加原因 | R15、硬规则 14 |
| S55 | `D > 读失败上限 × 读间隔 + C + F`，W 同样按失联路径算 | 第 2 节「几个数之间要算得拢」 |
| S55 | 清理按进度判断删不删；后续步骤的触发要看请停字段 | R13、扩展点「同时到认谁」 |
| S55 | 放任只用于不用撤、可重派的子动作 | 扩展点「子动作取法」、硬规则 7 |
| S55 | 叫停后执行方死掉，清理补偿由恢复流程做完 | 第 2 节「落地时要定的事」、R7 |
| S55 | 子动作到点没确认停下记「结果不明」 | 第 2 节「落地时要定的事」 |

S55 的九行已在 2026-12-28 写回卡里：R15 到 R19，硬规则 2、7、14 到 18，以及第 2 节的扩展点表、「落地时要定的事」和数值约束。

## 没覆盖的

- 嵌套关闸（S16 的 R2、R4）：本描述只建模了一层闸，没建模「冻结」和「暂停派发」两级闸叠加的情形。
- 「不得在持有进入的上下文里等排空」（S16 R3）：这是调用栈/锁依赖层面的约束，状态机没有调用栈的概念，查不出这类死锁。
- release/发布回调本身是否为空实现、状态字是否暴露 setter（S15 R3、R9）：这些是代码结构检查，不是运行时规则，留给 `build()` 时的静态检查。
- 升级手段和复查时限（S16 R10 后半句）：模型里到期只有一步，没有「发升级手段、再等一段、仍非零才放弃」。
- 多实例看到关闸的先后（S16 R11）和停机宽限那道时间账（S16 硬规则 4）：模型里没有缓存有效期、登记耗时和平台宽限。
- 引用计数溢出（S15 R8）：为了让状态空间够小，`refcount` 只到 2，没有建模溢出场景。
- S55 的三个模块是分开查的：记号和终态、收尾和子动作、时间数三件事的组合（例如强杀正好落在清理段中间）没查。
- S55 的可撤暂停（R4 后半句）、「不支持停」要报错（R14）、把自己重新排进队列（R5）、没停名单的内容（R11）、停后允许自动重起的那一支（R12）没建。
- S55 第一个模块不带时间，送达耗时按 0；停止方「到点」任何时刻都可能发生。第三个模块按整数拍走，卡上 `W ≥ P + U + C + F` 在这里够用（最坏情形比它少一拍），坏实例的数按此挑。
- S55 只建了两轮、两个单元、一个子动作；串行和并发停多个子动作只在时间模块里用两个耗时表示。
