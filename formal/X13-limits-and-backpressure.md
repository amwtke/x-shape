# X13 限额与流控：机器能检查的描述

[← 回到总说明](README.md) · [构形页面](../shapes/X13-limits-and-backpressure.md) · [S47 规格卡](../shapes/S47-rate-limit.md) · [S48 规格卡](../shapes/S48-concurrency-permits.md) · [S49 规格卡](../shapes/S49-hard-cap.md) · [S51 规格卡](../shapes/S51-weighted-share.md) · [描述文件](X13-limits-and-backpressure.qnt)

## 写了什么

七个变体。S26、S27、S25 各一个模块；S47、S48、S49 各一个模块；S51 分三个模块。后四个变体的实例名带 `S47_`、`S48_`、`S49_`、`S51_` 前缀。

- **S26 层级配额记账**（模块 `HierarchicalCharge`）。业务填两层额度树（叶子、根）的硬上限和每笔业务的占用量。框架固定：从叶子记到根，哪一层超了就整笔拒绝并把已记的下级退回。落地时要定四件事：推进到哪一步的账本放内存/只落用量/全落盘；查「还够不够」和真正记账是不是一步；同一笔业务重复预占或释放要不要去重；预占了既不确认也不释放，要不要有期限由框架自动收回。
- **S27 双水位背压**（模块 `WatermarkBackpressure`）。业务填容量、高水位、低水位。框架固定：积压到高水位发出「停」的信号，降到低水位才放行，两条线不同避免来回抖动。落地时要定三件事：生产者是不是真的服从停的信号；消费者排空后是不是真的叫醒生产者；框架自己是不是真的检测了高水位。
- **S25 约束聚合**（模块 `ConstraintAggregation`）。业务填提要求的各方、没人设限时的默认值。框架固定：取最严（最小）作为生效值。落地时要定两件事：撤回要求后要不要重新聚合；撤回和重新聚合是不是一步做完（分两步会暴露一个比任何一方都松的中间值）。

- **S47 按键限速**（模块 `RateLimitByKey`）。业务填容量、几个时刻补一个、接口清单和限额表、存储出错走哪条写了没有。框架固定：取键、找记录（没有建满的）、按时间补到封顶、够就扣。落地时要定的写成常量：判和扣是不是一步；「上次补到什么时候」怎么记；键用认证身份还是自报值；取不到键怎么办；超了拒还是等、醒来判不判；记录各记各的还是共用；时间取哪个钟；钟回拨怎么算；重启记录在不在；什么时候回收；扣额度和业务事务的关系；改限额时旧记录怎么办；挡掉的记不记数。旁边另记一本「理想的账」，按真实时间和真实调用方算，框架放多了或拒错了都靠它判断。
- **S48 并发名额**（模块 `ConcurrencyPermits`）。三件事、一到两个实例、上限 1 或 2。框架固定：占、做、还、交给下一个。要定的：数和占是不是一步；共用还是各算各的；哪些出口归还；归还认不认持有者；异步的活什么时候还；等的人放弃时怎么判；调大、过期收回时叫不叫醒；调小以后怎么交接；进程没了名额记录在不在、带不带期限、调出去的事停没停；占名额和业务写是不是同一事务。「超过上限」按**真的还在执行**的件数算，不按库里记着几行。
- **S49 硬上限**（模块 `HardCap`）。一份内容是两个小清单，上限管总条数，连着来两次操作。框架固定：先查声明的大小、一条一条边做边数、全过才让结果生效。要定的：声明值信不信；计数器活多久；超了拒还是截断；边做边生效还是最后一步切换；长操作中途进度和计数怎么存；各实例上限一不一致。
- **S51 按权重分配**。`WeightedShareTable`：权重表、区间、按键选一方、改表换版、可用状态变化；`WeightedShareLedger`：两方 2:1「谁欠得多给谁」的累计账；`WeightedShareSend`：分完发给对方，中途进程没了。

## 规则对照

**S26**（[规格卡](../shapes/S26-hierarchical-charge.md) 第 3 节）

| 卡上的规则 | 描述里的名字 | 写进来了吗 | 说明 |
|---|---|---|---|
| R2 子级用量同时计入所有祖先，叶到根逐级遍历 | `noOverLeafLimit`、`noOverRootLimit` | 是 | 写成「任何时候两级用量都不超各自硬限」 |
| R3 失败不留残余：已记上的各级全部退回 | `ledgerMatchesIntent` | 是 | 还写了卡上没有的情形：退到一半进程没了 |
| R4 失败时指出哪一级超限 | | 否 | 模型里只有拒绝/接受两种结果，没有建模「告诉调用方是哪一级」这个返回值本身 |
| R5 记账与归还同一粒度成对完成 | `noDoubleApply` | 是 | 写成「同一笔业务的记账永远是 0 或 AMOUNT，不会被重复预占/释放改成别的数」 |
| R1 先记账再使用、失败就不得继续 | | 当作假设 | 模型里「使用」这一步没有单独建模，只管账本本身 |
| R9 回收重试有次数上限 | | 否 | 模型里拒绝就是拒绝，没有建模重试升级 |
| R10 调低额度到用量之下要有明确规定 | | 否 | 模型里额度是常量，不建模运行中调整上限 |
| R12/R13 保护线、定义期校验 | | 否 | 模型没有软限/保护线这一档，只有硬限 |
| 卡上没有 | `confirmedStaysCharged`、`reclaimedInTime` | 是 | 聚合支付平台的试做里出过这个问题：确认过的账不能因重启凭空消失；预占着不能永远占下去 |

**S27**（[规格卡](../shapes/S27-watermark-backpressure.md) 第 3 节）

| 卡上的规则 | 描述里的名字 | 写进来了吗 | 说明 |
|---|---|---|---|
| R1 阈值有序，配置时校验 | `wellFormed` | 是 | 启动时就能查：`0<=LOW<HIGH<=CAPACITY` |
| R2 停的阈值与醒的阈值不同，间隔要容得下一轮放行 | `wellFormed` | 部分 | 「两条线不相等」由上一行的校验保证；「间隔要多大」没建模，描述里一次提交只放一个 |
| R3 停了之后必须复查，防丢失唤醒 | `wakesAtLow` | 部分 | 模型没有单独的「复查」动作，用「降到低水位必须已经放行」代替 |
| R4 唤醒后台在重试分配之前 | | 否 | 模型没有「后台回收」这一档，只有生产者/消费者两方 |
| R7 由消费者唤醒生产者，生产者不轮询 | `wakesAtLow` | 是 | 写成「漏了叫醒这一步」的落地选择 |
| R9 被节流的生产者必须保证有在途消费者 | | 否 | 模型里消费者总是能继续消费，没有建模「没有消费者」的情形 |
| 卡上没有 | `respectsHighWatermark`、`stopsAtHigh` | 是 | 聚合支付平台的试做里要求「生产者必须真的停」「框架必须真的检测水位」 |

**S25**（[规格卡](../shapes/S25-constraint-aggregation.md) 第 3 节）

| 卡上的规则 | 描述里的名字 | 写进来了吗 | 说明 |
|---|---|---|---|
| R1 每方只能增改撤自己的请求 | | 结构保证 | 模型里 `withdraw` 只接受 `party ∈ active`，没有单独建模误操作别人请求 |
| R2 聚合函数按类型声明一次，与顺序无关 | `recomputesExactly` | 是 | 模型固定用取最小；`aggMin` 是纯函数，天然与登记顺序无关 |
| R3 资源只由引擎设置 | | 结构保证 | 模型里没有绕过引擎直接写生效值的入口 |
| R7 生效值变化才通知 | | 否 | 模型没有建模「通知」这个动作，只管生效值本身对不对 |
| R8 没有请求时的无约束值显式声明 | `defaultWhenEmpty` | 是 | |
| R9 请求带来源标签 | | 否 | 模型用请求方的 id 代替来源说明，没有单独字段 |
| R10 聚合与顺序无关要测试 | `recomputesExactly` | 部分 | 穷举已经把各种登记/撤回顺序都走了一遍，等价于做了这个测试，但不是专门的乱序重放规则 |
| 卡上没有 | `neverLooserThanAnyRequest` | 是 | 聚合支付平台的试做里出过这个问题：重新聚合分两步时，中途会暴露一个比谁都松的值 |

**S47**（[规格卡](../shapes/S47-rate-limit.md) 第 3 节；坏实例名省掉前缀 `S47_`）

| 卡上的规则 | 描述里的名字 | 写进来了吗 | 说明 |
|---|---|---|---|
| R1 补、判、扣是一步 | `neverOverAdmit` | 是 | `check_then_write` |
| R2 按时间补、封顶、新记录是满的 | `neverOverAdmit`、`noFalseReject` | 是 | `no_cap`、`new_empty`、`mark_now`、`mark_step` |
| R3 被拒不扣；放行不归还 | `noFalseReject`、`neverOverAdmit` | 是 | `charge_rejected`；放行后没有归还动作是结构保证，事务回滚变相归还见 `joined_txn` |
| R4 取不到键缺省拒绝 | `noKeyNoPass` | 是 | `empty_key_shared` |
| R5 限额装载时校验 | `wellFormed` | 部分 | 模型里校验容量和间隔为正、每个接口都有限额；溢出、读不出没建模 |
| R6 超过容量当场给结论 | `noHopelessWait` | 是 | `queue_too_big` |
| R7 记录有上限、闲置回收，回收时限不短于回满时间 | `neverOverAdmit` | 部分 | `early_evict`、`pressure_evict`；「记录数有上限」本身没建模，只建模了「为腾地方删记录」的后果 |
| R8 挡掉的要记数 | `rejectsCounted` | 是 | `silent_reject` |
| R9 多实例用存储端的原子操作和时间 | `neverOverAdmit` | 是 | `per_node`、`local_clock_skew` |
| R10 存储出错放行还是拒绝写明，访问有总时限 | `wellFormed` | 部分 | 只查「写没写」；存储出错、超时的运行过程没建模 |
| R11 键只由认证身份和登记的名字拼成 | `neverOverAdmit` | 部分 | `claimed_key`；「带限额名」（两个限额别用同一个键）没建模 |
| R12 启动时对照接口清单 | `wellFormed` | 是 | `bad_table` |
| R13 应答带等待秒数，不带键和余量 | | 否 | 响应内容，和执行顺序无关 |
| 硬规则 3 会回拨的时间不直接相减 | `neverOverAdmit`、`noFalseReject` | 是 | `back_subtract`、`back_move`、`back_keep` |

**S48**（[规格卡](../shapes/S48-concurrency-permits.md) 第 3 节；坏实例名省掉前缀 `S48_`）

| 卡上的规则 | 描述里的名字 | 写进来了吗 | 说明 |
|---|---|---|---|
| R1 判断和占上是一步 | `neverStartOverLimit` | 是 | `check_then_take`、`same_txn` |
| R2 占不到就不做，也不归还 | `countNotBelowHolders` | 是 | `release_on_reject` |
| R3 恰好归还一次 | `countNotBelowHolders`、`noLeakedPermit` | 是 | `double_release`、`no_release_on_fail` |
| R4 异步的活在完成处还 | `neverStartOverLimit` | 部分 | `release_at_submit`；「提交不出去当场还」没建模 |
| R5 归还的同时处理等待者 | `noIdleSlotWithWaiter` | 是 | `grow_no_wake`、`reclaim_no_wake` |
| R6 名额数建立时校验 | `wellFormed` | 部分 | 只有一行校验，没有单独的坏实例 |
| R7 调小不收回在做的，降下来之前不放新的 | `neverStartOverLimit` | 是 | `resize_ok`、`handoff_ignores_limit`、`compare_not_equal` |
| R8 超时只算发现 | `neverStartOverLimit` | 是 | `overdue_reclaim` |
| R9 等待时间和队长都有上限 | `queueBounded`、`wellFormed` | 是 | `unbounded_queue` |
| R10 按资源建闸，入口共用 | `neverStartOverLimit` | 是 | 两个入口各建一把闸和两个实例各算各的在模型里是同一件事：`per_node` |
| R11 拿不到抛专门的异常 | | 否 | 错误类型，和执行顺序无关 |
| R12 不再进同一个闸 | `noSelfWait` | 是 | `reentrant` |
| R13 占位带期限和持有者编号，挡住旧持有者 | `noLeakedPermit`、`countNotBelowHolders`、`staleCannotWrite` | 是 | `no_lease`、`lease_release_any`、`no_fence` |

**S49**（[规格卡](../shapes/S49-hard-cap.md) 第 3 节；坏实例名省掉前缀 `S49_`）

| 卡上的规则 | 描述里的名字 | 写进来了吗 | 说明 |
|---|---|---|---|
| R1 上限一处声明，等于算不算超要定清 | `legalAccepted` | 部分 | `equal_rejected`；「一处声明各处引用」是代码组织，没建模 |
| R2 能预知的大小先查 | `declaredOverDoesNoWork` | 是 | `no_precheck` |
| R3 计数放在必经点 | `workWithinLimit` | 是 | 模型里做事和计数是同一个动作；绕过计数的情形用 `trust_declared` 表示 |
| R4 一次操作一个计数器，子操作共用 | `workWithinLimit`、`legalAccepted` | 是 | `counter_per_list`、`counter_reused` |
| R5 专门的错误 | | 否 | 错误类型本身不建模；被吞掉的后果见 R11 |
| R6 整次作废 | `allOrNothing` | 是 | `truncate`、`as_you_go_no_undo` |
| R7 对外动作排在全部通过之后 | `noEffectBeforeAllPass` | 是 | `as_you_go`、`switch_one_by_one` |
| R8 超限留记录 | | 否 | 日志内容，和执行顺序无关 |
| R9 启动校验大于 0 | `wellFormed` | 是 | `zero_limit` |
| R10 声明长度只用来提前拒 | `workWithinLimit` | 是 | `trust_declared`；「先整个读进内存再量」是内存占用，没建模 |
| R11 超限不能当条件不成立 | `overStopsCaller` | 是 | `swallow` |
| R12 嵌套结构另设总个数和层数 | `workWithinLimit` | 部分 | 只建模了两个清单的总条数；层数没建模 |
| 硬规则 9 超限不重试 | `overNotRetried` | 是 | `retry` |
| 落地时要定的事：各实例上限不一致 | `sameInputSameVerdict` | 是 | `node_limits_differ` |
| 落地时要定的事：长操作落盘续数 | `workWithinLimit`、`legalAccepted` | 是 | `resume_*` |

**S51**（[规格卡](../shapes/S51-weighted-share.md) 第 3 节；坏实例名省掉前缀 `S51_`）

| 卡上的规则 | 描述里的名字 | 写进来了吗 | 说明 |
|---|---|---|---|
| R1 调用方不指定目标 | | 结构保证 | 模型里分配动作没有目标参数 |
| R2 权重范围在登记处校验 | `tableLegal`、`wellFormed` | 是 | `no_validate`、`bad_start` |
| R3 一变就重算派生数据；总和为 0 不做除法 | `pickedIsEligible`、`noDivideByZero` | 是 | `no_rebuild`、`divide_by_zero` |
| R4 派生数据整体换上 | `pickMatchesVersion` | 是 | `half_written` |
| R5 不能用的不占份额，剩下的按原比例 | `shareProportional`、`pickedIsEligible` | 是 | `next_in_line`（要三方才看得出偏） |
| R6 一方都选不出要看得见 | `nobodyIsVisible` | 是 | `default_first` |
| R7 同样的表和可用状态，同键同方 | `sameKeySameParty` | 是 | `refresh_each`、`hash_per_process`、`sticky_check_then_write` |
| R8 加量时已在新版的不退回 | `noOneLeavesNew` | 是 | `mod_total` |
| R9 能查出分给谁、哪一版 | `pickMatchesVersion` | 部分 | 只查「记下的版本号解释得了结果」（`version_read_apart`）；记录本身的留存没建模 |
| 第 2 节第 5 步 长期份额成比例 | `proportionHolds` | 部分 | 只查 2:1、最多 8 单，偏差不超过两倍单量；随机分配的统计偏差没建模 |
| 落地时要定的事：分完进程没了 | `oneOrderOneParty` | 是 | `send_first`、`not_recorded` |
| 落地时要定的事：和事务的关系 | `noPhantomUsage` | 是 | `count_outside_txn` |
| 场景里写的「恢复后不补欠账」 | `noCatchUpBurst` | 是 | `catch_up` |

## 检查结果

120 条检查，穷举，全部和预期一致：S26、S27、S25 占 18 条，S47 占 26 条，S48 占 28 条，S49 占 18 条，S51 占 30 条。每条规则都至少在一个实例里成立、在一个实例里被推翻。下面先列原来三个变体的 18 条。

### S26、S27、S25

| 实例 | 结果 |
|---|---|
| S26：查记一步、去重、全落盘、有对账（推荐落地） | 全部规则成立 |
| S26：查和记分两步，两笔并发请求一起超限 | `noOverLeafLimit`、`noOverRootLimit` 被推翻 |
| S26：不去重，同一笔业务被重复提交 | `noDoubleApply` 被推翻 |
| S26：只落用量，推进到第几步只在内存，根超限触发回退时崩溃 | `ledgerMatchesIntent` 被推翻：叶子那级账还占着，没人知道要收回 |
| S26：同样的回退场景，但推进到第几步也落盘 | 全部规则成立：重启后能接着把回退做完 |
| S26：账本全放内存，确认过后崩溃 | `confirmedStaysCharged` 被推翻：钱花出去了，账本却忘了 |
| S26：没有对账机制 | `reclaimedInTime` 被推翻：预占着能一直占下去 |
| S27：服从停信号、消费者记得叫醒、框架真检测水位（推荐落地） | 全部规则成立 |
| S27：高水位和低水位设成一样 | `wellFormed` 被推翻 |
| S27：生产者不理会停的信号 | `respectsHighWatermark` 被推翻 |
| S27：消费者排空了但忘了叫醒生产者 | `wakesAtLow` 被推翻：生产者永远停着 |
| S27：框架自己没做「检测高水位」这一步 | `stopsAtHigh` 被推翻 |
| S25：撤回触发重新聚合、一步做完（推荐落地） | 全部规则成立 |
| S25：撤回和重新聚合分两步 | `neverLooserThanAnyRequest`、`recomputesExactly` 被推翻：中途暴露过松的值 |
| S25：撤回之后根本不重新聚合 | `recomputesExactly`、`defaultWhenEmpty` 被推翻：停在旧值上 |

### S47

表里实例名省掉前缀 `S47_`。

| 实例 | 说明 | 结果 |
|---|---|---|
| `ok`（推荐） | 一步判扣、认证身份、共用记录和存储端时间、扣额度单独提交 | 全部规则成立 |
| `wait_ok` | 超了让它等，醒来重新判扣 | `neverOverAdmit`、`noHopelessWait` 成立 |
| `check_then_write` / `no_cap` | 读和写分两步 / 补额度不封顶 | `neverOverAdmit` **被推翻** |
| `new_empty` / `charge_rejected` / `mark_now` | 新记录是空的 / 被拒也扣 / 每次把上次时间记成现在 | `noFalseReject` **被推翻** |
| `mark_step` | 补满时零头还留着 | `neverOverAdmit` **被推翻** |
| `empty_key_shared` | 取不到键的共用一个空键 | `noKeyNoPass` **被推翻** |
| `claimed_key` | 用自报标识当键 | `neverOverAdmit` **被推翻** |
| `queue_too_big` | 超过容量的也排队 | `noHopelessWait` **被推翻** |
| `wake_no_recheck` | 醒来直接放行 | `neverOverAdmit` **被推翻** |
| `per_node` / `local_clock_skew` | 各记各的 / 共用记录但各用自己的钟 | `neverOverAdmit` **被推翻** |
| `back_subtract` | 回拨后负差值照减 | `noFalseReject` **被推翻** |
| `back_move` | 负差值当 0，但上次时间跟着拨回去 | `neverOverAdmit` **被推翻** |
| `back_keep` | 负差值当 0，上次时间不动 | `neverOverAdmit`（回拨期间新建的记录带着旧时间）、`noFalseReject`（钟没校回来之前少放）**被推翻** |
| `memory_restart` / `early_evict` / `pressure_evict` | 重启清零 / 没回满就回收 / 为腾地方删记录 | `neverOverAdmit` **被推翻** |
| `joined_txn` / `reload_full` | 扣额度并进业务事务 / 改限额时整个回满 | `neverOverAdmit` **被推翻** |
| `silent_reject` | 挡掉不记数 | `rejectsCounted` **被推翻** |
| `bad_table` | 有接口没配限额 | `wellFormed` **被推翻** |

### S48

表里实例名省掉前缀 `S48_`。

| 实例 | 说明 | 结果 |
|---|---|---|
| `ok`（推荐） / `resize_ok` / `grow_ok` | 共用、一步占、每条出口还、限时排队 / 调小 / 调大并叫醒 | 全部规则成立 |
| `lease_ok` | 带期限、认持有者、收回叫醒、挡旧写入 | `countNotBelowHolders`、`noLeakedPermit`、`noIdleSlotWithWaiter`、`staleCannotWrite` 成立（超额见 `lease_expires_live`） |
| `check_then_take` / `per_node` / `same_txn` | 先数后占 / 各算各的 / 占名额和业务同一事务又没锁 | `neverStartOverLimit` **被推翻** |
| `overdue_reclaim` / `release_at_submit` / `memory_crash` | 超时就收回 / 交出去就还 / 内存记名额、进程没了而调出去的还在跑 | `neverStartOverLimit` **被推翻** |
| `handoff_ignores_limit` / `compare_not_equal` | 调小后照样直接交接 / 判满用不等于 | `neverStartOverLimit` **被推翻** |
| `lease_expires_live` | 过期时原来那个还在做 | `neverStartOverLimit` **被推翻** |
| `release_on_reject` / `double_release` / `lease_release_any` | 没占到也还 / 超时和做完各还一次 / 过期后旧持有者照样还 | `countNotBelowHolders` **被推翻** |
| `no_release_on_fail` / `giveup_after_grant` / `no_lease` | 只成功才还 / 放弃时不看是否已交给它 / 落盘不带期限 | `noLeakedPermit` **被推翻** |
| `grow_no_wake` / `reclaim_no_wake` | 调大 / 过期收回后不叫醒 | `noIdleSlotWithWaiter` **被推翻** |
| `unbounded_queue` | 队不设上限、等不限时 | `queueBounded`、`wellFormed` **被推翻** |
| `no_fence` / `reentrant` | 旧写入挡不住 / 又进同一个闸 | `staleCannotWrite` / `noSelfWait` **被推翻** |

### S49

表里实例名省掉前缀 `S49_`。

| 实例 | 说明 | 结果 |
|---|---|---|
| `ok`（推荐） / `resume_ok` | 先查、边做边数、全过一步生效 / 进度和计数一步存 | 全部规则成立 |
| `trust_declared` / `counter_per_list` / `resume_progress_only` / `resume_progress_first` | 信声明值 / 每个清单重数 / 只存进度 / 先存进度后存计数 | `workWithinLimit` **被推翻** |
| `equal_rejected` / `counter_reused` / `resume_count_first` | 等于上限被拒 / 计数器不清零 / 先存计数后存进度 | `legalAccepted` **被推翻** |
| `no_precheck` | 声明超了也开工 | `declaredOverDoesNoWork` **被推翻** |
| `truncate` / `as_you_go_no_undo` | 超了截断 / 超了不撤 | `allOrNothing` **被推翻** |
| `as_you_go` / `switch_one_by_one` | 做一条生效一条再撤 / 暂存结果逐条搬 | `noEffectBeforeAllPass` **被推翻** |
| `swallow` / `retry` / `node_limits_differ` | 调用方吞掉超限 / 超限重试 / 实例上限不一致 | `overStopsCaller` / `overNotRetried` / `sameInputSameVerdict` **被推翻** |
| `zero_limit` | 上限配 0 | `wellFormed` **被推翻** |

### S51

表里实例名省掉前缀 `S51_`。

| 实例 | 说明 | 结果 |
|---|---|---|
| `ok`（推荐） | 整张换、按比例重分、固定值域划区间、各实例同时看到新版 | 全部规则成立 |
| `three_ok` / `sticky_ok` | 三方都有权重 / 各刷各的但分配记下来（唯一键） | `shareProportional`、`pickedIsEligible` / `sameKeySameParty`、`noOneLeavesNew` 成立 |
| `no_validate` / `bad_start` | 改表不校验 / 装载总和为 0 | `tableLegal` / `wellFormed` **被推翻** |
| `divide_by_zero` / `default_first` / `no_rebuild` | 拿 0 去除 / 悄悄给第一个 / 可用状态变了不重算 | `noDivideByZero` / `nobodyIsVisible` / `pickedIsEligible` **被推翻** |
| `next_in_line` | 不可用的那段顺给下一方 | `shareProportional` **被推翻** |
| `half_written` / `version_read_apart` | 上沿一方一方改 / 表和版本号分两次读 | `pickMatchesVersion` **被推翻** |
| `refresh_each` / `hash_per_process` / `sticky_check_then_write` | 各刷各的 / 哈希随进程变 / 记分配先查后写 | `sameKeySameParty` **被推翻** |
| `mod_total` | 键对权重总和取余 | `noOneLeavesNew` **被推翻** |
| `ledger_ok` / `rollback_ok` | 累计账推荐写法 / 回滚时账一起退 | 全部成立 / `noPhantomUsage` 成立 |
| `by_usage_ok` | 单子大小不同，按实际量记 | `proportionHolds` 成立 |
| `by_count` / `account_at_finish` / `pick_two_steps` / `per_instance` / `memory_restart` | 大小单都记 1 / 做完才记 / 看账和记账分两步 / 各记各的 / 账在内存 | `proportionHolds` **被推翻** |
| `count_outside_txn` | 回滚了账没退 | `noPhantomUsage` **被推翻** |
| `catch_up` | 下线的回来后按欠账补 | `noCatchUpBurst` **被推翻** |
| `send_ok` / `send_first` / `not_recorded` | 先记后发 / 先发后记 / 不记 | 成立 / `oneOrderOneParty` **被推翻** |

## 检查器查出了什么

### S26、S27、S25

1. **S26 的「账本放哪」不是一个开关，是两件事分开放的问题。** 卡上只说「失败不留残余」，没说进程中途没了会怎样。描述把它拆成「用量」和「推进到第几步」两份账：用量理所当然要落盘（这是钱），但光落用量不够。反例：根那一级拒绝触发回退，叶子那级还没退完进程就没了；重启后框架把这笔业务当成「没这回事」，叶子的额度却一直占着，没有任何机制会去收它。聚合支付平台的试做里反复出过这个问题：一半在账、一半没人认领。
2. **查「还够不够」和真正记账必须是一步，这条卡上没有单独写出来。** S26 第 3 节的「越限即退」默认记账本身是原子的（`atomic_long_inc_below`），但规格卡没有把「分两步会超卖」当成一条独立的话写出来。描述把它做成一个落地旋钮：两个并发请求各自查到「还有一个名额」、再各自记账，穷举直接给出反例，两笔都成功、总量超过硬限一倍。
3. **预占之后没人收尾，这个问题构形本身要正面回答，不能当成仅约定。** 卡的第 2 节写了「预占、确认、释放」的流程，但没有要求必须有期限或对账。反例：预占了既不确认也不释放，在没有对账机制时会一直占着额度。这条规则必须显式声明，不能指望业务自己记得。
4. **消费者忘了叫醒生产者，生产者就没有任何其它办法被唤醒。** 卡的 R7「由消费者唤醒生产者」假设消费者一定会去唤醒。反例：消费者排空之后忘了去叫醒，生产者没有轮询、没有超时，从此永远停着。这是纯粹的流程缺口，不是性能问题。
5. **撤回要求和重新聚合必须是同一步完成，分两步会短暂亮出一个比任何一方都松的生效值。** 反例：撤回先把生效值清成默认值，再在下一步按剩下的请求重新算。这段中间状态如果被别的请求读到（比如同一个事务里先撤回限额、再下单），就是一个真实的越权窗口。卡的第 3 节只说「只有引擎设置资源」「变化才通知」，没有讨论撤回这个写操作本身要不要原子完成。

### S47

下面三条是卡上没写的：

1. **「上次补到什么时候」记错了，会少放也会多放。** 2 个时刻补一个，请求每个时刻来一次：每次都把上次时间记成现在，不足一个的零头一直被丢掉，理想上该放的永远放不出来（`mark_now`）。反过来，已经补满了还按整数个往前推，攒满那段时间里的零头被记了账，之后提前放出一个（`mark_step`）。要按补出去的整数个往前推，补满时记成现在。
2. **会回拨的钟，靠处理负差值补救不了。** 负差值当 0、但把「上次时间」跟着拨回去：扣完一个，钟拨回 2 格，来一个请求记下旧时刻，钟校回来这 2 格又算一遍，多放一个（`back_move`）。改成上次时间不动还是不够：回拨期间第一次见到的键，新记录带着旧时刻，钟校回来同样多放（`back_keep`）。办法是用不会回拨的时间（单调时钟或存储端时间，`ok`）。卡上硬规则 3 只说「不直接相减」，容易被读成「夹成 0 就行」。
3. **让它等的写法，醒来要重新判扣。** 两个请求看到桶空了，算出同一个放行时刻，到点都直接走了（`wake_no_recheck`）。排队时就把额度预扣掉是另一种做法，这里没建模。

其余坏实例对应卡上已有的话：分两步判扣、扣额度并进业务事务（业务失败一回滚，次数跟着回来，可以无限试）、改限额整个回满、各记各的、各用各的钟、没回满就回收。

### S48

1. **等的人放弃，和归还时把名额交给它，撞在一起会漏名额。** 等的人决定超时走人，还没走掉；这时别人归还，名额直接交给了它；它走的是「没占到」那条路，按 R2 不归还，名额从此没人还（`giveup_after_grant`）。走人和认领交接要一起判：已经交到手里就要还。
2. **调小上限以后，归还时直接交给下一个会让上限永远降不下来。** 上限从 2 调到 1，做完一件、名额直接给排队的那件，在做的一直是 2（`handoff_ignores_limit`）。交接前要和现在的上限比。
3. **叫醒不只发生在归还时。** 上限调大、过期收回名额，都空出了位置却没有谁调「归还」，排队的人干等（`grow_no_wake`、`reclaim_no_wake`）。
4. **判满要写「在用数小于上限」。** 写成「不等于」，调小以后在用数大于上限，反而又能占了（`compare_not_equal`）。
5. **带期限能收回死掉的占位，但保证不了不超额。** `lease_ok` 里编号、叫醒、挡写入都做对了，过期时原持有者只是卡住的话，实际在做的仍会超过上限（`lease_expires_live`）。卡上第 2 节已经写了过期不能证明停了，这里是给它配了反例。

### S49

1. **长操作落盘续数，计数和进度要一步存。** 只存进度，重启后计数从零数，总量过了上限（`resume_progress_only`）；先存进度后存计数，中间进程没了，少数一条（`resume_progress_first`）；反过来先存计数，重做的那条数两遍，恰好不超的内容被拒（`resume_count_first`）。卡上只说「要落盘续数」。
2. 其余和卡一致。「先生效、超了再撤」即使撤得干净，中间也被人看见过；暂存结果逐条搬过去，搬到一半就是半截结果，要一步切换。

### S51

1. **按键分时不能拿键对权重总和取余。** 表从新 1 旧 3 改成新 3 旧 3（只加新版），总和从 4 变 6，余数全部重排，原来在新版的用户掉回旧版（`mod_total`）。区间次序固定也没用。要把键落在固定大小的值域上按比例划区间。卡的 R7 引了内核 `ilx % weight_total` 当证据，业务侧照抄会违反 R8。
2. **「分资源量的用完再记账」会让同一方连着中。** 三单同时在途，账上还是 0，三单都给了同一方（`account_at_finish`）。挑的时候就要记（按实际量或预估量），完成后再校正。第 2 节固定流程第 3 步的说法要改。
3. **「各实例用同一版权重表」靠各自刷新做不到。** 发布之后有的实例刷了、有的没刷，同一个用户两边不一样（`refresh_each`）。要么每次读同一份当前版本，要么把第一次分配记下来（唯一键，先到先得，`sticky_ok`）；先查后写分两步照样两边不一样（`sticky_check_then_write`）。
4. **下线的一方回来后会补欠账。** 按累计量「谁少给谁」的写法，回来那一刻累计量差一大截，后面的单连着给它（`catch_up`）。回来时要把累计量清齐。卡上第 5 节的场景写了「不补欠账」，规则里没有。
5. **版本号要和区间表一起读到。** 分两次读，记录里写的版本解释不了这次结果（`version_read_apart`）。
6. **「顺给下一方」只有两方时和按比例重分结果一样，三方才偏**（`three_ok` 对 `next_in_line`）。卡的 R5 已经写了重分给剩下的；验收要用三方以上才测得出来。

## 建议回写到规格卡的

| 规格卡 | 要补的内容 | 类别 |
|---|---|---|
| S26 | 「推进到第几步」要跟着用量一起落盘，不能只落用量 | 落地时要定的事 |
| S26 | 确认过的账不能因进程重启凭空消失 | 卡上说得不清 |
| S26 | 预占不确认也不释放时要有对账期限，到期自动收回 | 落地时要定的事 |
| S27 | 消费者排空后必须去叫醒被停的生产者，没有别的唤醒机制 | 给扩展点作者的要求 |
| S25 | 撤回要求和重新聚合必须是同一步，不能分两步 | 落地时要定的事 |
| S47 | 补额度后「上次时间」按补出去的整数个往前推，补满时记成现在；丢零头会少放，满了还留零头会多放 | 卡上没有 |
| S47 | 补额度的时间必须取不会回拨的来源；只把负差值当 0（哪怕不改「上次时间」）仍会多放（硬规则 3） | 卡上说得不全 |
| S47 | 延后放行的，到点要重新判扣（或排队时就预扣），不能直接放 | 卡上没有 |
| S48 | 等待者放弃和「名额交给它」要一起判，已经交到手里就归还（R2、R5） | 卡上没有 |
| S48 | 归还时直接交给下一个之前要比现在的上限；判满用小于（R5、R7） | 卡上没有 |
| S48 | 上限调大、过期收回名额也要叫醒等待者（R5 只说归还） | 卡上说得不全 |
| S49 | 落盘续数时计数和进度一步存 | 卡上没有 |
| S51 | 按键分落在固定值域上按比例划区间，不能对权重总和取余（R7、R8） | 卡上说得不对 |
| S51 | 分资源量时挑的那一刻就记账（实际量或预估），不能只在用完后记（第 2 节第 3 步） | 卡上说得不对 |
| S51 | 各实例换版不会同时发生：读同一份当前版本，或把首次分配按唯一键记下来 | 卡上说得不全 |
| S51 | 一方回来时累计量清齐，不补欠账 | 卡上没有 |
| S51 | 版本号和区间表放在同一份里一起读（R4、R9） | 卡上没有 |

## 没覆盖的

- S26 的软限、保护线、回收器扩展点（只建模了硬限的记账与回退）。
- S26 三层以上的树（模型只用叶子、根两层；已经够展示「失败后退回已记的下级」和「回退到一半崩溃」）。
- S27 的「向上游逐跳传递」「按比例放慢」，以及后台工作者自己的回收逻辑。
- S27 第 2 节「几个数之间要算得拢」那几条式子（R2 后半、R12、R14）：描述里一次提交只放一个，没有「单次最大带入量」和「并发生产者数」这两个量，也没有后台工作者这一档，所以容量够不够、间隔够不够放行一轮、后台停工线和放行线是不是同一条，都没有穷举出的反例。
- S25 除「取最小」以外的聚合方式（求和、取并集）、分层约束（子级不能比父级宽）、请求来源标签这个字段本身。
- S26、S27、S25 三个模块都没有建模框架实例本身的多副本（只建模了业务侧的并发请求）；检查规模为业务单号 1 到 2 个、崩溃最多 1 次、时间片最多 3 格、约束方 2 个。
- S47：存储出错和超时时实际走哪条（只查了「写没写」）、重试一次扣两次、固定窗口等其他算法、两层限额（本键加全局）、记录条数上限本身、应答内容；「改限额时把已用量折算过去」没建模，只查了整个回满和原样保留。
- S48：只建了「归还时直接交给某个排队的」，没建「叫醒后自己再抢」和插队、公平性；提交不出去当场还（R4 后半）；满了踢最旧的；分组键；按实例均分 N。
- S49：嵌套层数、字节数、流式输入的内存占用、多项上限并存、调小上限时的存量数据、超限记录内容。
- S51：随机分配的统计偏差、分组（层级权重）、不同实例各自判断可用性、各自轮转的指针、可用状态变化时按键用户的换边（R7 的前提之外）、灰度中新版不可用时已在新版的用户去哪。
- 后四个变体的规模：请求或任务最多 2 到 3 个同时在场，实例 2 到 3 个，时间最多 4 格，崩溃或重启最多 3 次。
