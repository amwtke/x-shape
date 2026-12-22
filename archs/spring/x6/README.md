# X06 先验后提交：Spring Framework 里的实例

[← 总览](../README.md) · [构形说明](../../../shapes/X06-prepare-then-commit.md) · [速查](../../SHAPES.md)

> 由 `tools/arch_build.py` 生成，不要手改。源码 `v7.1.1 @ e800fef56002`。

**回答的问题**：一次改动涉及多处或多方，怎样保证要么全部生效，要么像没发生过？

共 3 处，其中 0 处贴合。「贴合」是框架、扩展点、检查三样都对得上；「部分」是缺一样，或者写法不同。

## 先选变体，再看例子

| 变体 | 什么时候选它 | 照着写的例子 | 全部实例 |
|---|---|---|---|
| [S11 校验后原子提交（Validate-then-Commit）](../../../shapes/S11-validate-then-commit.md) | 只有一方：改的是自己掌握的一份状态。 | [整体匹配成功才写请求属性（RequestModifyingPredicate）](S11-stage-then-commit.md) | [贴合 0，部分 3](S11.md) |
| [S10 三段式协商（Three-phase Negotiation）](../../../shapes/S10-three-phase-negotiation.md) | 有多方：每一方都可能说不行，必须全都同意才能做。 | — | 没有 |

## 主要归在别处，但也用到它

- `Z06-21` Quartz 作业与触发器的启动期登记 SchedulerAccessor → X15/S35
- `Z16-11` 事务同步回调（TransactionSynchronization / TransactionSynchronizationManager，含响应式版与 JTA 适配） → X11/S19
- `Z18-08` 监听连接恢复与退避 recoverAfterListenerSetupFailure → X07/NEW
- `Z19-20` 返回值编码模板 AbstractEncoderMethodReturnValueHandler → X05/P01
- `Z23-15` 响应提交状态：提交后状态码和头不可改 → X08/P02
