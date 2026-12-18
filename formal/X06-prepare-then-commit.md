# X06 先验后提交：机器能检查的描述

[← 回到总说明](README.md) · [构形页面](../shapes/X06-prepare-then-commit.md) · [描述文件](X06-prepare-then-commit.qnt)

## 写了什么
**S11 校验后原子提交**（`ValidateThenCommit`）：业务填一张校验规则表（每条规则只声明「会不会拒绝」，不写具体算法）。框架固定：开始时复制一份线上状态当草稿、业务只改草稿、整体校验、提交时比对基线版本并可重新校验、一步切换、切换后才通知、校验不过直接丢草稿。落地要定的事：草稿要不要和线上数据放一处（会不会让未校验的内容被读到）、进程中途没了怎么办、切换是不是真的一步做完、提交时发现版本变了怎么办、提交要不要信任之前「只校验」的结果、通知放哪一步、丢弃时清不清痕迹。

**S10 三段式协商**（`ThreePhaseNegotiation`）：业务填一张参与方登记表（固定的问的顺序、谁可能拒绝）。框架固定：按顺序逐个问「行不行」、全体同意进入提交点、逐个调「做」（不许失败）、有人拒绝就对排在它之前的逐个「取消」。落地要定的事：「全都同意了」这个决定何时落盘（进程在这之后、通知各方真做之前没了，回来后不能半做半不做）、进程中途没了怎么办、取消的范围要不要连拒绝者自己也发一份、预留是不是真的能收回。

和 X05「步骤链与撤销」的区别：X05 先真的做、失败了再倒着撤销；X06 在确认之前什么都不真做，所以没有「撤销」这个扩展点（S10 的「取消」只是归还预留，不是撤销已经生效的事）。

## 规则对照
| 规格卡上的规则 | 描述里的名字 | 写进来了吗 | 说明 |
|---|---|---|---|
| S11 R1 校验不得有外部可见效果 | `liveIsAlwaysConsistentSnapshot` | 部分 | 用 `VALIDATE_TOUCHES_LIVE` 这个坏做法开关验证「万一违反」的后果 |
| S11 R2 只校验与真实提交走同一段代码 | — | 没写 | 模型里预览和提交本就共用同一个 `ruleOutcomes`，结构上保证，没有另配一套的可能 |
| S11 R3 提交点之后不得失败，错误集合封闭 | — | 没写 | 模型里提交没有"业务异常"这个分支，只有过期/重新校验不过，判定意义不大 |
| S11 R4 一步切换，读者要么全旧要么全新 | `liveIsAlwaysConsistentSnapshot` | 是 | 用 `SWITCH_STYLE="two-step"` 验证不是一步切换的后果 |
| S11 R5 通知只在提交之后 | `notifyOnlyAfterCommit` | 是 | |
| S11 R6 放弃只丢弃副本，不留痕迹 | `discardClearsExposure` | 是 | |
| S11 R7 校验完成后不得再加对象 | — | 没写 | 模型里草稿是单个值，没有「再加一个对象进事务」的概念 |
| S11 R8 旧状态等读者离开后才释放 | — | 没写 | 没建模引用计数/读者占用，规模会失控 |
| S11 R9 提交前重新校验，不信任预览结果 | `commitNeverBypassesFailedRecheck` | 是 | 用 `SKIP_REVALIDATE_AT_COMMIT` 验证 |
| S11 R10 带基线版本，变了就拒绝或重放 | `commitAgainstLatestVersion` | 是 | 用 `OVERWRITE_GUARD` 三种取值对照 |
| S11 R11 校验函数只读 | — | 没写 | 模型里规则天然只读草稿，是类型层面的事，不是运行时规则 |
| S11（卡上没有）草稿不能在校验通过前被读到 | `unvalidatedNeverExposed` | 是 | 落地教训：和 X05 的「状态放哪」一样，卡上不写「草稿放哪」，这条就会被漏掉 |
| S10 R1 「能不能」除预留外无副作用 | — | 没写 | 模型里 `tryOne` 结构上只写预留，没有别的分支 |
| S10 R2 「做」不得失败（签名） | `probeConfirmNeverFails` | 探针 | `CONFIRM_MAY_FAIL` 打开后，看排在前面的已经真生效、排在后面的永远不生效这个具体后果，不只是查日志里有没有一笔失败记录 |
| S10 R3 取消只对排在拒绝者之前，至多一次 | `cancelScopeCorrect` | 是 | |
| S10 R4 拒绝者自己清理、不收到取消 | `cancelScopeCorrect` | 是 | 同一条规则里额外断言拒绝者的状态不被取消动作覆盖 |
| S10 R5 参与方互不知晓 | — | 没写 | 结构保证：每个动作只读自己那一个参与方的状态 |
| S10 R6 预留恰好消费一次 | `noResidueAtEnd` | 是 | |
| S10 R7 提交点之后没有失败分支 | `probeConfirmNeverFails` | 探针 | 和 R2 合并验证 |
| S10 R8 「能不能」与「取消」成对 | — | 没写 | 模型里统一给每个参与方三个动作，不存在只填一半的情况 |
| S10 R9 全体通过才继续，没有合并规则 | `allOrNothing` | 是 | 不只看两个正常收场状态，也看「卡死、再没有动作可做」的 done-broken 终态（见下） |
| S10 R10 取消顺序固定并写进定义 | `wellFormed`（静态） | 是 | ORDER 本身就是固定顺序，`wellFormed` 检查它是 PARTIES 的一个排列 |
| S10 R11 确认、取消必须幂等 | — | 没写 | 模型没有重试动作，没法检验幂等，只能在 .md 里提醒 |
| S10（卡上没有）决定何时落盘 | `consistentAfterCrash` | 是 | 落地教训：进程在「全都同意」和「通知各方真做」之间没了，框架不能忘记已经问过谁 |

## 检查结果
穷举模式，`PORT=9430`，27 条检查全部和预期一致（约 5 秒一条，静态规则 <1 秒）：

| 实例 | 结果 |
|---|---|
| S11_good（草稿隔离、原子切换、拒绝过期提交、提交前重新校验、提交后才通知） | `allRules`、`wellFormed` 成立；`probeNeverGoesStale` 被推翻（两人并发准备） |
| S11_single_preparer（只有一个人准备） | `probeNeverGoesStale` 成立 |
| S11_shared_unvalidated（草稿和线上数据放一处） | `unvalidatedNeverExposed` 被推翻 |
| S11_validate_touches_live（校验函数越权写线上数据） | `liveIsAlwaysConsistentSnapshot` 被推翻 |
| S11_two_step_switch（切换分两步做） | `liveIsAlwaysConsistentSnapshot` 被推翻 |
| S11_overwrite_none（提交不比对版本） | `commitAgainstLatestVersion` 被推翻 |
| S11_overwrite_retry（过期就基于最新版本重试，而不是直接拒绝） | `allRules` 成立 |
| S11_skip_revalidate（提交信任旧校验结果） | `commitNeverBypassesFailedRecheck` 被推翻 |
| S11_notify_before_commit（校验通过就通知） | `notifyOnlyAfterCommit` 被推翻 |
| S11_no_cleanup_on_discard（丢弃不清暴露痕迹） | `discardClearsExposure` 被推翻 |
| S11_empty_rules（规则表为空） | `wellFormed` 被推翻 |
| S11_dup_rules（规则表重名） | `wellFormed` 被推翻 |
| S10_good（决定同时落盘，额度方可能拒绝） | `allRules`、`wellFormed`、`allOrNothing` 都成立 |
| S10_memory_journal（决定只留内存） | `consistentAfterCrash` 被推翻；`allOrNothing` 仍然成立 |
| S10_late_journal（先通知做、决定补记） | `consistentAfterCrash` 被推翻；`allOrNothing` 仍然成立 |
| S10_irreversible_try（预留收不回） | `noResidueAtEnd` 被推翻 |
| S10_cancel_includes_rejecter（取消连累拒绝者自己） | `cancelScopeCorrect` 被推翻 |
| S10_confirm_may_fail（放任「做」失败） | `allOrNothing`、`probeConfirmNeverFails` 都被推翻 |
| S10_bad_order_missing（登记表漏人） | `wellFormed` 被推翻 |
| S10_bad_order_dup（登记表重复） | `wellFormed` 被推翻 |

## 检查器查出了什么

1. **决定什么时候落盘，比决定落不落盘更重要。** `S10_late_journal` 先通知第一个参与方「做」、等它做完才补记「全体同意」这个决定，协商刚进入确认阶段、还有人没确认时进程就没了；框架没把「已经问过所有人、大家都同意了」这件事记下来，回来后从头问起，可是库存、优惠券的预留其实已经在那了，框架和世界对不上。决定要在通知参与方执行之前落盘，不能等通知出去才补记。
2. **一步切换是对切换本身的要求，不是防崩溃的补丁。** 把切换拆成两步（先改值、再改版本号）之后，哪怕一次都不崩溃，「值和版本号不匹配」这个半新半旧的状态本来就是穷举会经过的一个合法中间态。切换必须一步做完，读的人要么看到全旧、要么看到全新。
3. **只测一个人会漏掉并发问题。** 探针 `probeNeverGoesStale` 在单人准备时成立，两人并发准备时被推翻，这正是「多个参与者同时来」要单独验收的地方；探针 `probeConfirmNeverFails` 证实「做不得失败」确实不能放松，一旦放开，协商会卡在半成品状态，没有退路。
4. **取消的范围只排除拒绝者之前的参与方，不代表拒绝者自己的状态没被动过。** `S10_cancel_includes_rejecter` 里，取消动作连拒绝者自己也发了一份，把它本该保留的「已拒绝」状态覆盖掉了。取消的范围和「拒绝者的状态不被覆盖」是两件要分别保证的事。
5. **全体同意或全体取消，还要求协商不能卡在半确认、无法再推进的状态。** `S10_confirm_may_fail` 里库存（排在前面）已经真的确认生效，优惠券（排在后面）永远等不到确认，协商卡死在这个状态，既不是全体同意也不是全体取消。「做」这一步不能失败，框架没有为这一步准备任何退路。
6. **收场状态体面，不代表过程中没有偷偷重复生效。** `S10_memory_journal`、`S10_late_journal` 这两个实例里，进程忘记进度、从头问一遍之后，协商最终还是会干干净净地走到全体同意或全体取消，表面上没有被破坏。但框架其实对着已经确认过的参与方又调用了一遍「问」和「做」，业务代码的「做」被假设成不会失败、没人要求它必须幂等。确认和取消都要做成幂等的。

## 建议回写到规格卡的

| 规格卡 | 要补的内容 | 类别 |
|---|---|---|
| S11 | 草稿在校验通过前不能被外部读到 | 落地时要定的事 |
| S10 | 「全体同意」这个决定必须在通知参与方执行之前落盘 | 落地时要定的事 |

## 没覆盖的
S11 的 R2、R3、R7、R8、R11，S10 的 R1、R5、R8、R11：原因见上表，多数是「模型规模下结构上自动成立」或「需要引用计数/重试动作，会让状态空间失控」。S11 的切换粒度（整体复制 vs 按对象复制）、S10 的「能不能」阶段允许做什么具体副作用，都只在规格卡的旋钮层面讨论，这里没有单独建模。
