# X15 恢复与对账：Spring Framework 里的实例

[← 总览](../README.md) · [构形说明](../../../shapes/X15-recovery-and-reconcile.md) · [速查](../../SHAPES.md)

> 由 `tools/arch_build.py` 生成，不要手改。源码 `v7.1.1 @ e800fef56002`。

**回答的问题**：一件事做到一半，进程没了（宕机、重启、发布）：回来以后怎样知道做到哪儿了，怎样接着做完或撤干净？

共 1 处，其中 0 处贴合。「贴合」是框架、扩展点、检查三样都对得上；「部分」是缺一样，或者写法不同。

## 先选变体，再看例子

| 变体 | 什么时候选它 | 照着写的例子 | 全部实例 |
|---|---|---|---|
| [S33 意图日志与重放（Intent Log and Replay）](../../../shapes/S33-intent-log-replay.md) | 每件事不一样，重做得知道当时想做什么：动手前记一条意图，做完记一条完成。 | — | 没有 |
| [S34 待办标记与重做（Dirty Mark and Redo）](../../../shapes/S34-dirty-mark-redo.md) | 重做的办法只有一种，只需要知道哪些对象可能没做完：动手前留个记号，做完擦掉。 | — | 没有 |
| [S35 期望状态对账（Desired-State Reconcile）](../../../shapes/S35-desired-state-reconcile.md) | 现状查得出来，动作是「设成这样」而不是「再做一次」：只存期望，回来和现状一比，差什么补什么。 | [启动时把声明的定时任务补登记（SchedulerAccessor）](S35-scheduler-registration.md) | [贴合 0，部分 1](S35.md) |
