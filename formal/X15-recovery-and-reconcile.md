# X15 恢复与对账：机器能检查的描述

[← 回到总说明](README.md) · [构形页面](../shapes/X15-recovery-and-reconcile.md) · [描述文件](X15-recovery-and-reconcile.qnt)

## 写了什么

四个变体。前三个各一个模块，场景都用支付/订单/渠道；S53 分八个模块。

- **S33 意图日志与重放**（模块 `IntentLogReplay`）。业务填操作类型表：每种操作是否幂等（重复调用效果不变）、是否登记了重放函数。框架固定：按 `JOURNAL` 记意图或先做后记，重启后对「有意图没完成」的操作调重放函数。落地时要定：记意图和真正动手的先后（`JOURNAL`）、进程中途没了最多几次（`CRASHES`）、没登记重放函数的操作类型是静默跳过还是拒绝启动（`SILENT_SKIP_UNKNOWN`）。
- **S34 待办标记与重做**（模块 `DirtyMarkRedo`）。业务只填对象集合，重做逻辑内建成「查证、按结果收尾」。框架固定：动手前登记标记、做完划掉、重启后对还留着标记的对象统一处理。落地时要定：标记和动手的先后（`MARK_BEFORE_ACT`）、恢复时先查证还是直接重发（`CHECK_BEFORE_REDO`）、渠道自己去不去重（`CHANNEL_DEDUPES`）、划标记要不要等确认（`CLEAR_ONLY_AFTER_CONFIRM`）。
- **S35 期望状态对账**（模块 `DesiredStateReconcile`）。业务不填扩展点（期望、现状都是布尔值，直接建在框架里），落地选择才是重点。框架固定：触发只说「去对一下」、同步函数读期望比现状、没有差就不做。落地时要定：同一对象要不要串行（`SERIALIZE`）、落地时用不用重新读一遍期望（`STALE_READ`）、落地是不是真正的「设成绝对值」（`CONVERGE_IDEMPOTENT`）、落地前要不要先比对（`COMPARE_BEFORE_WRITE`）、并发工人数（`WORKERS`）。

- **S53 进度位点续做**。一长串活只记一个位置。八个模块各查一件事，免得状态乘在一起：

| 模块 | 查什么 | 业务填的和落地时要定的（`const`） |
|---|---|---|
| `CursorBinding` | 三种绑法，任意时刻进程没了再起来。4 件、批 2 | 绑法 `BINDING`，重做保护 `REDO_GUARD`，事务外动作 `HAS_EXTERNAL`，危险动作 `DANGER`，漏做怎么补 `TODO`，失败后位置退不退 `RESTORE_ON_FAIL` |
| `CursorFence` | 两个执行者、提交结果不明、迟到的提交和重做 | 推位置的条件 `POS_GUARD`，代次 `EPOCH_CHECK`，结果怎么写 `RESULT_GUARD`，`ON_UNKNOWN`，查证办法 `PROBE` |
| `CursorWindow` | 并发做、连续前缀、卡件、终态。4 件 | `ADVANCE`、`COMMIT_ORDER`、`SPAN`、`STUCK`、`MOVE`、`DEDUPE`、`DONE_WHEN` |
| `CursorBadItem` | 一批里有坏件，两种切法。3 行、批 3 | `CUT`、`DECIDED`（做到哪怎么记）、记录是否和结果同一事务、额度是否落盘 |
| `CursorSource` | 续读期间源变了 | 按条数还是按键 `BY_COUNT`，键 `KEYS`，`CHANGE`，回看 `LOOKBACK`、最大迟到 `MAX_LATE` |
| `CursorIdentity` | 续做前校验、任务换了内容、部件重名 | 任务键带不带指纹、查长度、查指纹、去重键用什么 |
| `CursorDedupeWindow` | 重做量、去重记录件数和保留期（离散时间） | `INTERVAL`、`KEEP`、`RETAIN`、`DOWN`、`REFUSE_STALE` |
| `CursorNumbers` | 事务时限、卡件时限、跨度和并发 | 批大小、单件最长耗时、提交耗时、时限、并发数 |

### 和 X05 步骤链与撤销的关系

X05 管进程**还活着**时某一步失败了怎么往回退，进度记在内存里就够；这里管进程**没了**，回来靠的是重启后还在的痕迹。X05 的 `StepChain` 模块里 `JOURNAL="intent-first"`（落盘、先记后做）那部分，和这里 S33 的核心机制是**同一件事**：都是步骤编排要扛重启。这里把「扛重启」单独抽出来当构形写，细节（比如重放必须幂等）是共享的，本文件不重复证明，只在 S33 里按同样的套路建一遍。

## 规则对照

**S33**（[规格卡](../shapes/S33-intent-log-replay.md) 第 3 节）。R2（完成与改动同事务）、R3（重启先扫日志）由框架结构保证，没有单独的不变式（R3 里「超龄意图记了待人工也算处理过」这一条模型里没有）；R6（恢复中新操作走捕获队列）、R7（恢复前验证）、R8（日志回收）没有建模，见「没覆盖的」。

| 卡上的规则 | 描述里的名字 | 说明 |
|---|---|---|
| R1 先写意图，落盘后才动手 | `doOnlyWhenFresh` | 从没把已生效的操作当「头一次做」调用 |
| R4 每类型登记重放；未登记不静默跳过 | `doneImpliesExecuted`、`allOpsEventuallyDone` | |
| R5 重放可重复执行；R9 外部调用带幂等键，键只在对方保留期内管用 | `noDuplicateEffect` | 两条卡上规则共用一条不变式。模型里带了幂等键的操作重放多少次都不重复生效，等于对方永远记得键；超龄先查证或转人工这一半没写进来 |
| 卡上没有 | `replayAtMostOnce`（探针） | 问「重放只会被调一次」能不能假设 |

**S34**（[规格卡](../shapes/S34-dirty-mark-redo.md) 第 3 节）。R3（重启先扫标记）、R4（统一重做不分派）、R6（重做只看现状）、R8（标记只放键）由模型结构保证；R7（标记范围）、R9（不碰可能还在做的动作）、R10（只清自己看到的那一次）、R11（数据同步时的标记）没有建模。

| 卡上的规则 | 描述里的名字 | 说明 |
|---|---|---|
| R1 标记先于动手落盘 | `markBeforeDispatch` | |
| R2 清标记晚于做完 | `clearImpliesHappened` | |
| R5 重做可重复 | `dispatchAtMostOnce`（探针） | 模型没有「总开关」，按对象各自收尾 |
| 迁移新增 | `noDuplicatePayout` | 恢复时查证优先于直接重发，见下节 |
| R9 扫描不碰可能还在做的动作；对方结果没定死时不下收不回的结论 | 没写进来 | 2026-12-28 新加的参数约束。模型里没有时间，只有进程没了以后才重做，也没有关单这一步 |
| R10 清标记只清自己看到的那一次 | 没写进来 | 2026-12-28 试写回写加的。模型里没有标记序号，也没有重做期间再打标记 |
| R11 标记用来做数据同步时每条写入路径都打标记，删除记成盖不掉的记号 | 没写进来 | 同上。模型里没有数据同步这个场景 |

**S35**（[规格卡](../shapes/S35-desired-state-reconcile.md) 第 3 节）。R1（只改期望）、R2（统一走一个同步函数）、R4（成功才更新现状）、R5（失败不回退期望）、R7（不存进度）由模型结构保证；R8（周期兜底）、R9（按没对齐时长告警）没有建模。

| 卡上的规则 | 描述里的名字 | 说明 |
|---|---|---|
| R3 没有差就什么都不做 | `writeOnlyWhenDiff` | |
| R6 同一对象串行 | `convergedMeansMatching`（间接） | 写成设计旋钮 `SERIALIZE`，看后果 |
| 卡上没有 | `convergedMeansMatching` | settled 时必须真的和期望一致 |
| 卡上没有 | `writeAtMostOncePerChange`（探针） | |
| R9 告警按连续没对齐的时长算，新触发不清零 | 没写进来 | 2026-12-28 新加的参数约束，模型里没有时间和告警 |

**S53**（[规格卡](../shapes/S53-progress-cursor-resume.md) 第 3 节）。

| 卡上的规则 | 描述里的名字 | 说明 |
|---|---|---|
| R1 位置只在结果落稳时或之后前进 | `cursorNeverAhead` | `S53_binding_unset` 推翻 |
| R2 绑法三选一，没有缺省 | `bindingDeclared` | 启动时查表。缺省落法的后果由同一实例的 `cursorNeverAhead` 给出 |
| R3 同一事务就要一次提交 | `cursorAtomicWithResult`、`noResultBeyondCursor` | 「进度记在另一个库」没单独建，等同两步写 |
| R4 绑不住时重做无害，位置只许偏旧 | `redoHarmless`、`appliedOnce`、`targetNotRolledBack`、`redoRecognised` | 输出文件先截断没建 |
| R5 会让重做出错的动作等位置落稳 | `dangerOnlyAfterDurable` | 另有 `dangerNeverMissed`（不在 `allRules` 里：卡上接受漏做） |
| R6 只推到最早未完成件之前 | `noItemLost`、`passedRowsSettled` | |
| R7 位置只增不减 | `cursorMonotone` | |
| R8 只认已提交的位置，失败一起退回 | `cursorNeverAhead`（`S53_memory_not_restored`） | 计数的退回只在 `CursorBadItem` 的额度上建了 |
| R9 续做前校验 | `positionBelongsToContent` | 只建了内容指纹和长度；偏移被源端清掉没建 |
| R10 源顺序稳定 | `noRowMissed`、`noRowRepeated` | |
| R11 卡件有出口、跨度有上限 | `cursorNotWedged`、`redoWithinBudget` | |
| R12 坏件挑出、记下；有明确批次的计整步额度 | `badItemIsolated`、`badRecordedOnce`、`quotaMatchesRecords`、`quotaEnforced` | 暂时和确定的区分没建。模型里额度是一个单独落盘的计数，卡上现在是从记录里数；持续消费没有额度这一半没写进来 |
| R13 结果不明就钉住，查清了才续；同一事务绑法前提齐的换代次后读回位置 | `committedOnce` | 见下节第 1 条。自己续对应 `unknown_auto_guarded`、`probe_read_epoch`；主备切换丢已提交事务没建 |
| R14 单执行者、带代次，结果写也带 | `staleWriterRejected` | 租约本身归 S37。被拒以后停手、不当坏件（硬规则 12）没写进来 |
| R15 进度键带部件名、重名即拒 | `partsIndependent` | |
| R16 领到空和做完分开 | `doneMeansDone` | |
| R17 内容换了不沿用旧位置 | `newContentAllDone`、`noDoubleAcrossTasks` | |
| R18 逐条重做按键记定论，件结果、定论到哪、坏件记录同一事务，额度从记录里数 | `badItemIsolated`、`badRecordedOnce`、`quotaMatchesRecords` | 检查器先查出，2026-12-28 写回卡（见下节第 6、7 条）。模型里额度仍是单独落盘的计数 |
| R19 第三种绑法的待办和位置同一次提交 | `dangerNeverMissed`（探查用，不在 `allRules` 里） | 同上（第 5 条）。结果不明查清后危险动作补不补没建 |
| R20 结果不明先换代次再查；位置年龄超过保留期转人工 | `committedOnce`、`redoRecognised` | 同上（第 1、9 条）。位置年龄只在串行的窗口模块里核过一组小整数 |
| R21 两路写同一份目标要分先后 | 没写进来 | 2026-12-28 试写回写加的。模型里只有一路写 |
| R22 范围和每件的输入在开跑前定死 | 没写进来 | 同上 |
| R23 死在一批中间能不能自动续 | 没写进来 | 2026-12-28 查重回写加的 |

第 2 节「几个数之间要算得拢」：事务时限 `batchFitsTx`；重做量和去重件数 `redoWithinBudget`、`S53_dedupe_keep_short`；保留期 `redoRecognised`；跨度和并发 `spanFitsConcurrency`（只是算式，没有行为）；卡件时限 `healthyNotMoved`。

## 检查结果

105 条检查，穷举（`check.py`，`PORT=18210`），全部和预期一致。S33 到 S35 的 26 条没有改动；S53 是后 79 条。

| 实例（一句话说明） | 规则结果 |
|---|---|
| S33 好：先记后做，都幂等，类型都登记了 | 全部规则成立 |
| S33 好：不考虑重启（对照组） | 全部规则成立，探针也成立 |
| S33 坏：先做后记 | `doOnlyWhenFresh` 被推翻 |
| S33 坏：调渠道扣款没带幂等键 | `noDuplicateEffect` 被推翻 |
| S33 坏：类型没登记重放函数，框架静默跳过 | `doneImpliesExecuted` 被推翻 |
| S33 坏：被跳过的类型不是最后一种，后面的做完了、整件事结束了 | `allOpsEventuallyDone` 被推翻 |
| S33 好：同样没登记，框架老实拒绝启动 | 全部规则成立（代价是服务起不来，见下节） |
| S33 坏：操作表和重放登记表长度对不上 | `wellFormed` 被推翻（启动时就能查） |
| S33 好的实例上的探针：重放最多调一次 | 被推翻（要求重放可重复调用） |
| S34 好：先登记后动手，恢复先查证 | 全部规则成立 |
| S34 好：不考虑重启（对照组） | 全部规则成立 |
| S34 坏：先动手后登记标记 | `markBeforeDispatch` 被推翻 |
| S34 坏：恢复直接重发，渠道不去重 | `noDuplicatePayout` 被推翻（重复出款） |
| S34 好（对照）：直接重发，但渠道自己去重 | `noDuplicatePayout` 成立 |
| S34 坏：答复未确认就划掉标记 | `clearImpliesHappened` 被推翻 |
| S34 好的实例上的探针：重做最多调一次 | 被推翻（查证-重发本身就要求能调多次） |
| S35 好：串行、读最新期望、绝对赋值、先比对 | 全部规则成立 |
| S35 好：允许并发，但落地真的幂等 | 全部规则成立 |
| S35 坏：落地只认开始时那份期望快照 | `convergedMeansMatching` 被推翻 |
| S35 坏：落地写成「翻转一次」、不串行、不先比对 | `writeOnlyWhenDiff` 被推翻 |
| S35 好（对照）：同样「翻转一次」，但串行+先比对 | 全部规则成立 |
| S35 坏：从不判断有没有差，每次都真写 | `writeOnlyWhenDiff` 被推翻 |
| S35 坏（并发+非幂等落地）实例上的探针：真正同步好之前只写一次 | 被推翻 |

S53（实例名省去 `S53_` 前缀）：

| 实例（一句话说明） | 规则结果 |
|---|---|
| `same_tx`、`result_first`：两种绑法的好实例，进程最多没两次 | 全部规则成立 |
| `cursor_durable`：第三种绑法，不补漏做 | 全部规则成立；`dangerNeverMissed` 被推翻 |
| `binding_unset`：没选绑法，先写位置 | `bindingDeclared`、`cursorNeverAhead` 被推翻 |
| `result_first_no_guard`：重做没保护 | `redoHarmless` 被推翻 |
| `mark_first`：先写去重记号再做 | `cursorNeverAhead` 被推翻（漏） |
| `mark_after`：先做再写去重记号 | `redoHarmless` 被推翻（重） |
| `same_tx_external`：同一事务里夹着事务管不到的动作 | `redoHarmless` 被推翻；`cursorAtomicWithResult` 仍成立 |
| `memory_not_restored`：提交失败后内存位置不退 | `cursorNeverAhead`、`cursorAtomicWithResult` 被推翻 |
| `delete_before_durable`：位置落稳前删源数据 | `dangerOnlyAfterDurable` 被推翻 |
| `todo_with_cursor`：待办和位置同一次提交 | 全部规则和 `dangerNeverMissed` 成立 |
| `todo_after_cursor`：位置落稳后另写待办 | `dangerNeverMissed` 被推翻 |
| `fence_same_tx`、`fence_result_first`：条件、代次、查证齐全 | 全部规则成立 |
| `unknown_auto_guarded`：结果不明自动续做，但条件和代次齐全 | 全部规则成立 |
| `unknown_auto_blind`：自动续做，提交不带条件 | `committedOnce` 被推翻 |
| `probe_plain_read`：钉住了，查证只是读，提交不带条件 | `committedOnce` 被推翻 |
| `probe_read_epoch`：直接读，但占任务换代次 | 全部规则成立 |
| `no_epoch`：进度行什么都不核对 | `cursorMonotone` 被推翻 |
| `greater_only`：只要求新位置更大 | `staleWriterRejected` 被推翻 |
| `stale_overwrite`：进度行守住了，结果覆盖写 | `targetNotRolledBack` 被推翻；`staleWriterRejected` 仍成立 |
| `window_result_first`、`window_same_tx`、`stuck_moved`：连续前缀，按序提交，卡件先记后越过 | 全部规则成立 |
| `latest_wins`：哪件完成推到哪 | `noItemLost` 被推翻 |
| `unordered_jump`：同一事务不按序，位置推到自己 | `noItemLost` 被推翻 |
| `unordered_hold`：同一事务不按序，位置留在前缀 | `noResultBeyondCursor`、`appliedOnce` 被推翻；`noItemLost` 成立 |
| `stuck_no_exit`：卡件一直等 | `cursorNotWedged` 被推翻；`noItemLost` 成立 |
| `move_advance_first`、`move_drop` | `noItemLost` 被推翻 |
| `moved_no_dedupe`：挪走了没去重 | `appliedOnce` 被推翻 |
| `span_unlimited`：跨度不限 | `redoWithinBudget` 被推翻 |
| `empty_is_done`：领到空就写终态 | `doneMeansDone` 被推翻 |
| `bad_one_by_one`、`bad_prefix`：两种切法的好实例 | 全部规则成立 |
| `bad_no_cut`：不切开 | `badItemIsolated` 被推翻 |
| `bad_decided_count`：按「定论几条」跳过，做完的行被删 | `passedRowsSettled` 被推翻 |
| `bad_count_frozen_source`：同样按条数，源不删行 | 全部规则成立 |
| `bad_no_decided`、`bad_decided_separate`：不记做到哪，或和结果分两个事务 | `goodAppliedOnce` 被推翻 |
| `bad_record_separate`：坏件记录和额度分开写 | `badRecordedOnce`、`quotaMatchesRecords` 被推翻 |
| `bad_quota_in_memory`：额度重启清零 | `quotaEnforced`、`quotaMatchesRecords` 被推翻 |
| `bad_report_too_high`：坏条序号报大 | `passedRowsSettled` 被推翻 |
| `source_stable`、`source_sort_key_delete`：按键续页，末尾加行或删行 | 全部规则成立 |
| `source_offset_insert` / `source_offset_delete`：按条数跳过 | `noRowRepeated` / `noRowMissed` 被推翻 |
| `source_late_row`：键唯一且不变，新行的键小于位置 | `noRowMissed` 被推翻 |
| `source_lookback` / `source_lookback_short`：回看够长 / 不够长 | 全部规则成立 / `noRowMissed` 被推翻 |
| `source_dup_key` / `source_key_changed` | `noRowMissed` / `noRowRepeated` 被推翻 |
| `identity_good`、`identity_refuse`：任务键带指纹，或查指纹后拒绝 | 全部规则成立 |
| `identity_length_only` | `positionBelongsToContent` 被推翻 |
| `identity_shorter_unchecked` | `newContentAllDone` 被推翻 |
| `identity_task_scoped_key`：去重键带任务键 | `noDoubleAcrossTasks` 被推翻 |
| `identity_same_name` | `partsIndependent` 被推翻 |
| `dedupe_fits`、`dedupe_one_outage` | 全部规则成立 |
| `dedupe_keep_short`、`dedupe_retain_short` | `redoRecognised` 被推翻 |
| `dedupe_two_outages`：式子算得拢，停了两次 | `redoRecognised` 被推翻 |
| `dedupe_two_outages_refuse`：续做前查位置年龄 | 全部规则成立 |
| `numbers_fit` | 全部规则成立 |
| `numbers_tx_concurrent`、`numbers_stuck_from_claim`、`numbers_span_small` | `batchFitsTx`、`healthyNotMoved`、`spanFitsConcurrency` 分别被推翻 |

## 检查器查出了什么

1. **「静默跳过」和「拒绝启动」是两种不同的安全等级。** S33 里 `SILENT_SKIP_UNKNOWN=true` 时 `doneImpliesExecuted` 被推翻：日志里有一种没登记重放函数的类型（比如漏登记的「发券」），框架假装它做完了，订单往下走但券没发。改成拒绝启动（`SILENT_SKIP_UNKNOWN=false`），规则全部成立，代价是服务整体起不来。卡上 R4 已要求「不静默跳过」，这里把它的真实代价（不可用）一起摆出来。

2. **直接重发、渠道不认同一个单号，就会重复出款。** 聚合支付平台的试做里出过这个问题。反例：`CHECK_BEFORE_REDO=false` 且 `CHANNEL_DEDUPES=false` 时 `noDuplicatePayout` 被推翻。进程在「请求已发出、渠道已接收、标记还没划掉」的窗口里没了，重启后不查证直接重发，钱付了两次。只把 `CHANNEL_DEDUPES` 改成 `true`，规则就成立。业务自己查证、渠道自己去重，两条路占一条就安全，一条都不占才出事。模型里渠道永远记得单号；只记一段时间的渠道，过期以后靠它去重就不成立了，这一点模型没查。

3. **「期望被改了」和「两个工人并发」是两个不同的问题，各自的解法也不一样。** 反例一：`STALE_READ=true` 时 `convergedMeansMatching` 被推翻。工人按开场时捕获的期望快照落地成功后，无条件把 `settled` 标成真，系统从此卡在一个自认为「已对齐」、实际和最新期望不符的状态，没有后续触发会再碰它。反例二：落地写成「翻转一次」而非「设成绝对值」（`CONVERGE_IDEMPOTENT=false`），又不串行、不先比对，两个工人各自翻一次，互相抵消，`writeOnlyWhenDiff` 被推翻。`COMPARE_BEFORE_WRITE=true` 或 `SERIALIZE=true` 任选一条就够堵住，不必两条都要。

4. **三个探针问的是同一件事，答案却分成两类。** S33 的重放、S34 的重做：探针在没有重启的对照组里成立，在推荐落地方式里都被推翻。扛重启天然要求这两类扩展点能安全地被调用不止一次，和 X05 步骤链的结论相同：状态只在内存里，进程一没就像没发生过。S35 的「设成这样」不一样：探针在推荐落地方式（`S35_good`、`S35_good_concurrent`）里仍然成立，只有落地动作本身不是真正的「设成绝对值」时才被推翻。这正是 S35 相对 S33、S34 的优势：只要「设成这样」真的幂等，调用几次、谁调用、并发多少个工人都无所谓，不需要额外加幂等键。

### S53

先答几个直接的问题。

- **三种绑法，任意时刻进程没了**：前提都满足时都不漏不重（第三种会漏掉危险动作）。同一事务的前提不满足（夹着事务外动作）会重做那个动作；先结果后位置的重做没保护会重；第三种的「位置先落稳」不满足会拿空数据盖归档。
- **并发只推连续前缀**：卡住一件、没有出口，位置卡死但不丢（`stuck_no_exit`）。先记后越过，位置能走、那件不丢；先越过后记，中间崩了就丢。
- **同一事务不按批顺序提交**：位置推到自己就丢前面没提交的（`unordered_jump`）；位置留在前缀则结果跑到位置前面，重启后重做一遍（`unordered_hold`）。两条路都坏。
- **源顺序不稳**：位置之前插行就漏（`source_late_row`），键唯一且不变也一样。
- **坏件两种切法、逐条到一半进程没了**：「做到哪」和结果、坏件记录、额度同一事务时两种都不出事。

下面是卡上没写或写得不够的。

1. **结果不明时真正起作用的是提交自带的条件，不是钉住。** `unknown_auto_blind`：提交发出去没回音，自动续做读到旧位置重做，旧提交后来也落了，同一件入账两次。`probe_plain_read`：钉住了，但查证只是读一下位置，读到「没提交」就解除，结果一样。反过来，提交时核对代次（占任务时加一）和起点位置的话，`unknown_auto_guarded` 和 `probe_read_epoch` 都成立。建议卡第 2 节写明：查证扩展点先在进度行上换代次（或等旧事务确定结束）再读；读到「没提交」本身不是结论。R13 仍然要留，给提交不带条件的落法兜底。
2. **R7 的「只增」不够，推位置要核对旧值。** `greater_only`：条件写成「新值大于旧值」，被接手的旧执行者照样能推位置；`unordered_jump` 用取大值写法，直接越过没提交的批。建议写成「旧值等于本批起点，且代次没变」。这一条同时实现了按批顺序提交。
3. **R14 只挡进度行，挡不住迟到的结果写。** `stale_overwrite`：甲领了第 1 版还没写，乙接手做完 1 到 3 版，甲再把第 1 版覆盖写进目标；甲的推位置被拒，目标停在旧版本，以后没人再写它。硬规则 4 把「覆盖写」列为重做无害的办法，这里不成立。卡件挪走后原线程还在跑，是同一个问题（推理，窗口模块只按次数查，没建版本）。建议：结果写也要带版本或代次条件，覆盖写只用于「旧的写不上去」的情形。
4. **去重记号要和效果一步写成。** `mark_first` 漏、`mark_after` 重。硬规则 4 只说「带去重键」，没说记号什么时候写。
5. **第三种绑法的待办要和位置同一次提交。** `todo_after_cursor`：位置落稳、待办还没写时进程没了，危险动作和待办一起丢。卡第 2 节只说「另记待办」。
6. **逐条重做时「定论几条」不能按条数记。** `bad_decided_count`：逐条重做做完键 1（已定论 1 条），键 1 的行随后被删，剩下键 3、5；照旧跳过 1 条，跳掉的是还没做的键 3，位置最后越过它。这正是硬规则 7 禁的按条数跳过。建议记最后一条有定论的排序键。
7. **逐条重做时三样东西要同一事务：件的结果、「做到哪」、坏件记录和额度。** `bad_decided_separate` 重复入账；`bad_record_separate` 坏件记两次，崩的那一刻额度数和记录数对不上。卡上只说坏件「单开事务记下来」「另记已有定论几条」。提交前缀那一种，记坏件和推过它也要同一事务（模型里好实例是这么写的）。
8. **R10 的「唯一且不变」不够。** `source_late_row`：键唯一且不变，但位置之后才可见的行键更小（自增号按插入分配、按提交可见，时间戳同理），永远读不到。建议 R10 加一句「后出现的行，键必须大于已经领过的位置」；做不到就回看，回看长度不小于最大迟到量（`source_lookback_short`），并按件去重。
9. **保留期式子里的「最长停机」要算累计。** `dedupe_two_outages`：间隔 2、停机 4、保留 8，单停一次没事（`dedupe_one_outage`）；起来重做到一半又停一次，位置没前进，最早的记录过期，重复执行。结果不明等人、超额失败等人修，也都是这种停顿。建议：续做前看位置有多旧，超过去重保留期就拒绝、转人工（`dedupe_two_outages_refuse`）。进度行要存位置的落盘时刻。
10. **卡件时限从领出算起要加排队。** `numbers_stuck_from_claim`：单件最长 2、时限 3、批 2，第二件排队 2 加执行 2，被当成卡件。卡第 2 节已提到，这里确认。事务时限那条式子（加 `(并发数−1) × 提交耗时`）也按行为模型核过一组数（`numbers_tx_concurrent`）。

## 建议回写到规格卡的

| 规格卡 | 要补的内容 | 类别 |
|---|---|---|
| S33 | 重放函数必须能被重复调用，不能假设只执行一次 | 给扩展点作者的要求 |
| S34 | 重做（发外部请求）函数必须能被重复调用 | 给扩展点作者的要求 |
| S34 | 恢复时查证优先于直接重发，或渠道自己去重，两者占一条即可 | 落地时要定的事 |
| S35 | 落地前要重新读一遍最新期望，不能只认开始时的快照 | 落地时要定的事 |
| S53 | 上节 S53 第 1、2、3、5、7、9 条 | 落地时要定的事 |
| S53 | 第 4、6、8 条 | 硬规则 4、第 2 节「逐条重做」、R10 |

S53 的九条已在 2026-12-28 写回卡里：第 2 节第 6 步、第三种绑法、按排序键续页、逐条重做、「落地时要定的事」两行和保留期式子，R7、R10、R14 原地补了后半句，新加 R18 到 R20，硬规则 4 补了两句，新加硬规则 12 到 15。

## 没覆盖的

- S33 的 R6（恢复中新操作要进捕获队列）、R7（恢复前验证记录）、R8（日志回收）：运维健壮性问题，没建坏场景。
- S34 的标记粒度（对象级还是区域级）：只建了对象级单对象标记。S35 的周期兜底（R8）：没有区分「周期触发」。三个变体之间怎么转换：卡上已用「硬规则」讲清楚，这里不重复。
- 几个数之间的约束都没建模（模型里没有时间）：S33 的意图年龄、调用时限、对方去重保留期、告警时限，以及超龄后查证或转人工；S34 的最短年龄大于动作总时限、收不回的结论要等对方结果定死或先关单、「启动时才扫」限单实例（R9）；S35 的告警时限、退避封顶、单次时限（R9）。
- S53：输出文件先截断（R4）、偏移被源端清掉（R9）、暂时和确定的区分（R12）、租约本身、危险动作遇上并发时回调的范围（应只含已落稳位置之前的件）、第三种绑法结果不明查清为「已提交」后回调补不补、保留期式子里的卡件时限一项（`CursorDedupeWindow` 是串行的）。「最终一定做完」这类话没写。
- S53 的规模：件数 3 到 5，进程崩溃最多 2 次，执行者 2 个，结果不明和接手各最多 1 次。
- 规模（S33 到 S35）：操作/对象数量 1 到 2 个，进程崩溃最多 2 次，并发工人最多 2 个。
