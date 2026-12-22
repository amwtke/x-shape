# X07 重试与升级：Spring Framework 里的实例

[← 总览](../README.md) · [构形说明](../../../shapes/X07-retry-and-escalate.md) · [速查](../../SHAPES.md)

> 由 `tools/arch_build.py` 生成，不要手改。源码 `v7.1.1 @ e800fef56002`。

**回答的问题**：操作可能失败，也可能和别人撞车：谁来决定再试、试几次、不行了怎么办？

共 7 处，其中 4 处贴合。「贴合」是框架、扩展点、检查三样都对得上；「部分」是缺一样，或者写法不同。

## 先选变体，再看例子

| 变体 | 什么时候选它 | 照着写的例子 | 全部实例 |
|---|---|---|---|
| [S13 乐观重试环（Optimistic Retry Loop）](../../../shapes/S13-optimistic-retry.md) | 再来的是同一件事：和别人撞车了，整段重做。 | — | 没有 |
| [S12 升级阶梯（Escalation Ladder）](../../../shapes/S12-escalation-ladder.md) | 要换手段：轻的办法不管用，换更重、影响面更大的办法。 | [一种连不上就换下一种（SockJsClient）](S12-transport-fallback.md) | [贴合 0，部分 2](S12.md) |
| **现有变体都不合适** | 构形对得上，但没有合适的变体，见下面的细分 | [给方法贴注解就带重试（Retryable）](NEW-declarative-retry.md)<br>[瞬时故障隔一会儿再试（RetryTemplate）](NEW-retry-with-backoff.md) | [贴合 4，部分 1](NEW.md) |

## 可以再分细的地方

复核者提出的建议，只有这一个框架的证据，还没有并进规格卡。

| 变体 | 写法 | 怎么区分 | 证据 |
|---|---|---|---|
| NEW | **瞬时故障退避重试·单次调用型** | 有没有调用者在等这次操作的结果？有：次数或时限耗尽后把异常交回调用者 | `Z06-13` 重试循环 RetryTemplate、`Z05-18` 方法级重试 @Retryable / AbstractRetryInterceptor |
| NEW | **瞬时故障退避重试·长期连接恢复型** | 没有调用者等结果，目标是让长期连接恢复可用：按间隔一直试，间隔策略返回停止时放弃或停组件 | `Z18-08` 监听连接恢复与退避 recoverAfterListenerSetupFailure、`Z19-32` 断线重连循环与间隔策略 ReconnectStrategy |

## 主要归在别处，但也用到它

- `Z06-14` 重试判定 RetryPolicy 与 Builder → X01/S01
- `Z06-15` 退避算法 BackOff / BackOffExecution → X01/S01
- `Z14-12` 解释转编译的升级与回退 SpelExpression.checkCompile / compileExpression → X17/S40
- `Z18-09` 连接异常广播 AggregatedExceptionListener / ChainedExceptionListener → X12/S20
