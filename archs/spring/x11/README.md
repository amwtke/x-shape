# X11 异步与延后：Spring Framework 里的实例

[← 总览](../README.md) · [构形说明](../../../shapes/X11-async-and-deferred.md) · [速查](../../SHAPES.md)

> 由 `tools/arch_build.py` 生成，不要手改。源码 `v7.1.1 @ e800fef56002`。

**回答的问题**：有些事不能或不该当场做完（要等别人、要等事务提交、要攒一批）：怎样保证它最终恰好被做一次，结果有人收？

共 34 处，其中 10 处贴合。「贴合」是框架、扩展点、检查三样都对得上；「部分」是缺一样，或者写法不同。

## 先选变体，再看例子

| 变体 | 什么时候选它 | 照着写的例子 | 全部实例 |
|---|---|---|---|
| [S18 请求对象与完成回调（Request Object + Completion）](../../../shapes/S18-request-completion.md) | 交给别人做，做完要有回音。 | [返回值是异步的，完成后再处理（`AsyncHandlerMethodReturnValueHandler`）](S18-async-return-value.md)<br>[结果晚点给，只交接一次（`DeferredResult`）](S18-deferred-result.md) | [贴合 3，部分 8](S18.md) |
| [S19 边界兑现（Settle at the Boundary）](../../../shapes/S19-settle-at-boundary.md) | 自己稍后做，等流程走到一个固定的安全点。 | [发响应头之前统一补做（`beforeCommit`）](S19-before-commit-actions.md)<br>[事件等事务有了结果再处理（`@TransactionalEventListener`）](S19-transactional-event-listener.md) | [贴合 6，部分 14](S19.md) |
| [S21 事件位与单消费者（Event Bits + Single Consumer）](../../../shapes/S21-event-bits-single-consumer.md) | 交给一个专门的工人串行做，重复的自动合并。 | [同一会话一次只发一条（`OrderedMessageChannelDecorator`）](S21-ordered-delivery.md) | [贴合 1，部分 2](S21.md) |

## 可以再分细的地方

复核者提出的建议，只有这一个框架的证据，还没有并进规格卡。

| 变体 | 写法 | 怎么区分 | 证据 |
|---|---|---|---|
| S18 | **只能原地限时等回音** | 提交方是不是只能阻塞等、没有完成回调可登记？ | `Z18-16` 请求-应答发送 sendAndReceive、`Z19-12` 请求回复的临时回复通道 GenericMessagingTemplate.TemporaryReplyChannel、`Z31-16` MockMvc 异步结果的限时等待与二次分派 |
| S18 | **多路收尾抢一次门** | 结果、超时、出错会并发到达，是否靠一个 CAS 或锁内判断只放第一个过去？ | `Z25-08` 异步请求处理与结果状态、`Z25-09` 一次性结果交付、`Z23-19` 异步请求只收尾一次 |
| S19 | **挂在事务结束上** | 边界是不是本地事务的提交或完成？ | `Z16-11` 事务同步回调、`Z16-12` 事务绑定的事件监听、`Z05-15` 事务内缓存写延后到提交后 TransactionAwareCacheDecorator、`Z17-11` 扩展 EntityManager 加入事务 |
| S19 | **响应发出前补一刀** | 边界是不是「头一旦发出就改不了」的那一刻？ | `Z23-14` 响应提交前动作、`Z22-16` 响应式请求的提交点与提交前动作、`Z23-24` 会话按需取、提交前落盘 |
| S19 | **接收方就绪前先缓冲** | 记下来是因为处理它的人还没装好，装好后一次补做吗？ | `Z04-16` 广播器就绪前的早期事件缓冲 earlyApplicationEvents、`Z06-12` 定时任务登记器 ScheduledTaskRegistrar 与 SchedulingConfigurer |
| S21 | **队列保序、不合并** | 每条都带自己的内容、必须按序各处理一次(而非只要看一眼最新状态)吗？ | `Z20-13` 按会话保序投递、`Z20-14` 发送时间与缓冲上限 |

## 主要归在别处，但也用到它

- `Z04-11` Lifecycle 分级停机与阶段期限 DefaultLifecycleProcessor.stopBeans → X16/S36
- `Z06-01` 任务执行接口 TaskExecutor / AsyncTaskExecutor 及各家适配 → X01/S01
- `Z16-13` 事务内资源绑定与归还（bindResource / ResourceHolderSynchronization / TransactionContext） → X05/S09
- `Z17-04` 持久化工厂后台引导（bootstrapExecutor + 占位代理） → X10/S15
- `Z17-08` 事务绑定的持久化资源取用（EntityManagerFactoryUtils / ConnectionFactoryUtils / SpringSessionContext） → X05/S09
- `Z18-03` 监听容器停机排空 DefaultMessageListenerContainer → X10/S16
- `Z18-14` 事务内 JMS 会话绑定 ConnectionFactoryUtils.doGetTransactionalSession → X05/S09
- `Z18-17` 监听返回值应答流水线 handleResult → X05/P01
- `Z18-22` @JmsListener 扫描与端点登记 → X02/S32
- `Z18-23` 监听容器注册表 JmsListenerEndpointRegistry → X10/S15
- `Z20-11` STOMP 回执期限（DefaultStompSession.ReceiptHandler / Receiptable） → X16/S36
- `Z21-08` 输出消息的可选能力接口：StreamingHttpOutputMessage 与 ZeroCopyHttpOutputMessage → X04/S06
- `Z24-20` 服务端 API 版本处理流程（ApiVersionStrategy / DefaultApiVersionStrategy） → X05/P01
- `Z27-07` MVC 响应自带的错误处理认领链（ErrorHandlingServerResponse + ofErrorHandler） → X01/S04
- `Z27-10` 请求体/响应体的插入器与提取器（BodyInserter / BodyExtractor） → X01/S01
- `Z29-12` ResponseBodyEmitter / SseEmitter 发射器生命周期 → X08/P02
