# X13 限额与流控：Spring Framework 里的实例

[← 总览](../README.md) · [构形说明](../../../shapes/X13-limits-and-backpressure.md) · [速查](../../SHAPES.md)

> 由 `tools/arch_build.py` 生成，不要手改。源码 `v7.1.1 @ e800fef56002`。

**回答的问题**：资源（钱、库存、并发、内存、队列）有限：怎样分给各层各方？怎样记账？快到头时怎样让上游慢下来？

共 13 处，其中 2 处贴合。「贴合」是框架、扩展点、检查三样都对得上；「部分」是缺一样，或者写法不同。

## 先选变体，再看例子

| 变体 | 什么时候选它 | 照着写的例子 | 全部实例 |
|---|---|---|---|
| [S26 层级配额记账（Hierarchical Charge）](../../../shapes/S26-hierarchical-charge.md) | 额度怎么分：用量逐层记到顶，任何一层超了就拒。 | — | 没有 |
| [S27 双水位背压（Dual-watermark Backpressure）](../../../shapes/S27-watermark-backpressure.md) | 满了怎么停：高水位停，低水位放。 | — | 没有 |
| [S25 约束聚合（Constraint Aggregation）](../../../shapes/S25-constraint-aggregation.md) | 上限由谁定：多方各提要求，取最严的。 | — | 没有 |
| **现有变体都不合适** | 构形对得上，但没有合适的变体，见下面的细分 | [限同时在场个数：占一个还一个（ConcurrencyThrottleSupport）](NEW-concurrency-throttle.md)<br>[下游要了才收，不要就停收（AbstractListenerWebSocketSession）](NEW-demand-backpressure.md)<br>[对方收得慢：丢最旧的或断开（ConcurrentWebSocketSessionDecorator）](NEW-drop-or-disconnect.md)<br>[单次操作设死上限，超了就停（MaxAttemptsCharSequence）](NEW-hard-cap.md)<br>[内存放不下就转磁盘，再超才拒（PartGenerator）](NEW-spill-to-disk.md) | [贴合 2，部分 11](NEW.md) |

## 可以再分细的地方

复核者提出的建议，只有这一个框架的证据，还没有并进规格卡。

| 变体 | 写法 | 怎么区分 | 证据 |
|---|---|---|---|
| NEW | **名额闸：占一个还一个，满了等或拒** | 限的是同时在场的个数、走了会腾出名额吗？ | `Z12-10` 并发名额限流 ConcurrencyThrottleSupport、`Z23-29` 会话总数上限 |
| NEW | **单次死上限：超了就拒** | 限的是单个请求或消息本身的大小、步数，不记跨请求的占用、也不归还吗？ | `Z22-08` 解码缓冲与大小上限、`Z14-13` 单次求值的操作次数预算 ExpressionState.trackOperation、`Z14-14` 单项资源上限、`Z25-40` 正则回溯次数上限 |
| NEW | **腾掉旧的或断开** | 满了以后是丢掉、淘汰已经在里面的东西，或断开那个占用方吗？ | `Z20-14` 发送时间与缓冲上限、`Z30-16` 上下文缓存的容量淘汰 |
| NEW | **按需放行** | 停和放只看下游给没给需求额度、没有积压水位线吗？ | `Z11-18` 阻塞流与响应式流对接的背压：OutputStreamPublisher、SubscriberInputStream、DataBufferUtils 读写、`Z27-14` 会话收发的背压桥接 |

## 主要归在别处，但也用到它

- `Z22-09` multipart 分帧状态机（MultipartParser.State） → X08/P02
- `Z23-16` 监听式读转发布者的状态机（AbstractListenerReadPublisher） → X08/P02
- `Z23-17` 监听式写处理器状态机（AbstractListenerWriteProcessor） → X08/P02
- `Z23-18` 分段冲刷处理器状态机（AbstractListenerWriteFlushProcessor） → X08/P02
- `Z29-13` 响应式返回值到发射器的订阅泵（ReactiveTypeHandler.AbstractEmitterSubscriber） → X11/S21
