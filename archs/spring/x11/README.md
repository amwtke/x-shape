# X11 异步与延后：在 Spring Framework 里怎么写

[← 总览](../README.md) · [构形说明](../../../shapes/X11-async-and-deferred.md)

> 由 `tools/arch_build.py` 生成，不要手改。源码 `v7.1.1 @ e800fef56002`。

**回答的问题**：有些事不能或不该当场做完（要等别人、要等事务提交、要攒一批）：怎样保证它最终恰好被做一次，结果有人收？

**一句话**：把「现在不做完的事」变成看得见的东西：一个请求对象、一笔登记、一个标志。谁在什么时候把它做完是固定的，做完恰好通知一次。没人请求、只因为时间到了就做的事（定时任务）也归这里：谁来触发、错过了怎么办、上一次没跑完怎么办，都事先定好。

**选之前先问自己**：这件事是交给别人做、等一个回音（S18），还是自己等到某个固定时刻再做（S19），还是同一个对象的事要排队一件件做（S21）？等到时刻再做的，丢了能不能接受？没人请求、只因为时间到了就做、做完还有下一次的，看 S57。

## 选写法

对上「需求里出现什么」那一列，就打开那一行的例子页，照它最后一节「照着写」写。

| 写法 | 需求里出现什么 | 别用的时候 | 照着写 | 这个框架里的实例 |
|---|---|---|---|---|
| **处理方法返回「将来的值」，完成后接着处理**<br>属于 S18 请求对象与完成回调（Request Object + Completion） | 「异步处理完再回复」「做完把结果发回下单方」「处理方法返回 Future」。<br>调用方自己拿着这个将来的值，成功和失败各要走固定的后续处理。 | 结果由另一个请求或另一条消息送来：看下一行。 | [返回值是异步的，完成后再处理（`AsyncHandlerMethodReturnValueHandler`）](S18-async-return-value.md) | [3 处](S18.md#处理方法返回将来的值完成后接着处理) |
| **结果由别处晚点送来，多路只认第一个**<br>属于 S18 请求对象与完成回调（Request Object + Completion） | 「等支付回调」「结果稍后通知」「超时和回调谁先到算谁」「长轮询」「服务端推送」。<br>给结果的和等结果的不是同一段代码，且回调、超时、断开可能同时到。 | 当场能等到返回值：看上一行或下一行。 | [结果晚点给，只交接一次（`DeferredResult`）](S18-deferred-result.md) | [5 处](S18.md#结果由别处晚点送来多路只认第一个) |
| **发出去原地限时等回音**<br>属于 S18 请求对象与完成回调（Request Object + Completion） | 「同步等对方回复」「最多等 3 秒」「超时当结果不明」「迟到的回复要丢掉」。<br>调用方必须拿到结果才能往下走，且对方走消息或回调回复。一定显式设超时：JmsTemplate、GenericMessagingTemplate 默认无限等。 | 可以先返回、结果晚点给：看上一行。对方是能直接调用的接口（HTTP、RPC）：直接调并设超时，不用另写等回音。 | [发出请求消息，原地限时等回音（`GenericMessagingTemplate`）](S18-send-and-wait.md) | [3 处](S18.md#发出去原地限时等回音) |
| **事务提交后再发消息（丢了能补回）**<br>属于 S19 边界兑现（Settle at the Boundary） | 「订单提交成功后再发通知」「回滚时一条都不能发」，且明说了丢一条无所谓或能从别处补回：刷新缓存、站内提醒。<br>动作要等数据库事务有结果，并且确认过进程崩溃丢掉这一条能接受。照页面第一块骨架。 | 消息不许丢，或需求没说丢了怎么办而下游要据此办事：看下一行。 | [事务提交后才发消息（`@TransactionalEventListener`）](S19-transactional-event-listener.md) | [4 处](S19.md#事务提交后再发消息丢了能补回) |
| **消息一条都不许丢（发件箱）**<br>属于 S19 边界兑现（Settle at the Boundary） | 「订单改成已支付后给下游发消息」「支付成功一定要通知下游」「不能丢消息」「扣款、发货、记账」「至少送达一次」。<br>业务数据改了，消息就必须最终发到，进程崩溃也算。需求没说能不能丢、而下游要据此改状态、记账、发货时，按不许丢处理。照页面第二块骨架。 | 丢了能补回的提示类通知：上一行更简单。Spring Framework 里没有实例，骨架照规格卡和通行做法写。 | [事务提交后才发消息（`@TransactionalEventListener`）](S19-transactional-event-listener.md) | 没有 |
| **响应发出去之前统一补做几件事**<br>属于 S19 边界兑现（Settle at the Boundary） | 「返回给前端之前统一保存」「发出前加上流水号」「请求结束前写会话」。<br>多处代码都要在结果定稿前改一笔，响应一旦发出就改不了。 | 要等事务提交：看事务那两行。无论成败都要做的清理：用结束回调。 | [发响应头之前统一补做（`beforeCommit`）](S19-before-commit-actions.md) | [3 处](S19.md#响应发出去之前统一补做几件事) |
| **一路记账，收尾时归并处理一次**<br>属于 S19 边界兑现（Settle at the Boundary） | 「导入完成后每个客户重算一次」「每个请求只写一条审计」「攒一批再写库」「全部处理完再决定」。<br>途中很多处发现有事要做，收齐归并后做一次就够。 | 每条都要立刻对外可见：直接做。跨进程、不许丢：用发件箱那一行。 | [先只记下，收齐了按组处理一次（`DeferredImportSelector`）](S19-collect-then-process.md) | [9 处](S19.md#一路记账收尾时归并处理一次) |
| **处理方还没准备好，先存着，就绪后补做**<br>属于 S19 边界兑现（Settle at the Boundary） | 「启动完成前收到的先缓存」「服务没起来时先记下，起来后补发」「恢复后重派」。<br>记下是因为现在没人能处理，不是在等某个业务时刻。照写时要定：缓冲上限；补做期间新来的是否排在后面；重启丢不丢得起（丢不起就落表）。 | 处理方一直在、只是要等事务或请求结束：看上面几行。对方是别的系统、没起来就发不过去且不许丢：看发件箱那一行。 | [处理方没就绪，先存着，就绪后补做（`earlyApplicationEvents`）](S19-buffer-until-ready.md) | [4 处](S19.md#处理方还没准备好先存着就绪后补做) |
| **同一对象的事一件件按顺序做，不合并**<br>属于 S21 事件位与单消费者（Event Bits + Single Consumer） | 「同一订单的消息按顺序处理」「不同订单并行」「同一会话一次只发一条」。<br>每条事件带自己的内容，必须按先后各处理一次。 | 只关心最新状态、重复的可以合并：看下一行。 | [同一会话一次只发一条（`OrderedMessageChannelDecorator`）](S21-ordered-delivery.md) | [3 处](S21.md#同一对象的事一件件按顺序做不合并) |
| **重复触发合并成一次（事件位）**<br>属于 S21 事件位与单消费者（Event Bits + Single Consumer） | 「短时间改多次推一次就行」「重复通知只处理一次」「由一个后台任务统一同步」。<br>处理时反正要重新读最新状态，收到几次不重要。 | 每条事件都有不能丢的内容：看上一行。 | 这个框架里没有可照的例子，照 [规格卡](../../../shapes/S21-event-bits-single-consumer.md) 写 | 没有 |
| **按时刻表定时触发**<br>属于 S57 按时刻表触发（Schedule Trigger） | 「每天凌晨 1 点对账」「每 10 分钟刷新一次」「上一轮没扫完别再开一轮」「停机漏掉的要补」「部署多台只能一台跑」。<br>本框架的实例是触发器算下一次、跑完自我重排，只管单进程内：时刻在内存，没有认领、错过办法。要补跑、多机只跑一台，照规格卡另补落盘和认领。 落库、多台认领的完整写法另有例子页，在 Flowable 那一批：archs/flowable/x11/S57-persisted-timer-claim.md。 | 一次性的到点处置（30 分钟未支付关单）：看 X16。失败后隔一会儿再做同一次：看 X07。 | 这个框架里没有可照的例子，照 [规格卡](../../../shapes/S57-schedule-trigger.md) 写 | [1 处](S57.md#按时刻表定时触发) |

## 需求里还带着别的事

- 事件要通知几个互不认识的模块 → [X12 钩子：在 Spring Framework 里怎么写](../x12/README.md)
- 发送或调用失败要隔一会儿重试、进死信 → [X07 重试与升级：在 Spring Framework 里怎么写](../x7/README.md)
- 请求迟迟不完成要有期限，停机要分级排空 → [X16 期限与心跳：在 Spring Framework 里怎么写](../x16/README.md)
- 后面某步失败要把前面做过的撤销 → [X05 步骤链与撤销：在 Spring Framework 里怎么写](../x5/README.md)
- 被叫醒后要比较期望和现状、只补差 → [X15 恢复与对账：在 Spring Framework 里怎么写](../x15/README.md)
- 只是限制同时在做的数量 → [X13 限额与流控：在 Spring Framework 里怎么写](../x13/README.md)

## 别和这些混

- 和 X12 的事件通知（S20）：通知是广播给不认识的人；请求回调是我发出去的请求要有回音。
- S19 和 S21：S19 是同一条流程自己到边界点时做；S21 是另有一个专门的工人做。
- 和 X15 的期望状态对账（S35）：S21 只管把重复的触发合并、叫工人来；工人来了以后拿期望和现状比、只补差的部分，是 S35。
- 和 X16 的请求期限（S36）：S18 管请求完成时恰好回调一次；请求迟迟不完成怎么办，用 S36。
- S57 和 X16 的请求期限（S36）：一次请求带的期限、完成即撤，用 S36（下单 30 分钟未支付关单）；没人请求、到点就做、做完还有下一次，用 S57。
- S57 和 S21：S21 是有事了才叫工人；S57 是到点就叫。上一次没跑完又到点时「只留一个待跑」，借的就是 S21 的合并。

## 证据：这个框架里的全部实例

共 35 处，9 处贴合。「贴合」是固定流程、扩展点、检查三样都对得上；「部分」是缺一样，或者写法不同。每条实例有一张卡，带逐字源码。

- [S18 请求对象与完成回调（Request Object + Completion）](S18.md)：贴合 3，部分 8
- [S19 边界兑现（Settle at the Boundary）](S19.md)：贴合 5，部分 15
- [S21 事件位与单消费者（Event Bits + Single Consumer）](S21.md)：贴合 1，部分 2
- [S57 按时刻表触发（Schedule Trigger）](S57.md)：贴合 0，部分 1

## 主要归在别处，但也用到它

- [Lifecycle 分级停机与阶段期限 DefaultLifecycleProcessor.stopBeans](../x16/cases/Z04-11.md) `Z04-11` → X16/S36
- [任务执行接口 TaskExecutor / AsyncTaskExecutor 及各家适配](../x1/cases/Z06-01.md) `Z06-01` → X01/S01
- [调度器接口 TaskScheduler 及各实现](../x1/cases/Z06-08.md) `Z06-08` → X01/S01
- [@Scheduled 就地声明定时任务（ScheduledAnnotationBeanPostProcessor）](../x2/cases/Z06-11.md) `Z06-11` → X02/S32
- [事务内资源绑定与归还（bindResource / ResourceHolderSynchronization / TransactionContext）](../x5/cases/Z16-13.md) `Z16-13` → X05/S09
- [持久化工厂后台引导（bootstrapExecutor + 占位代理）](../x10/cases/Z17-04.md) `Z17-04` → X10/S15
- [事务绑定的持久化资源取用（EntityManagerFactoryUtils / ConnectionFactoryUtils / SpringSessionContext）](../x5/cases/Z17-08.md) `Z17-08` → X05/S09
- [监听容器停机排空 DefaultMessageListenerContainer](../x10/cases/Z18-03.md) `Z18-03` → X10/S16
- [事务内 JMS 会话绑定 ConnectionFactoryUtils.doGetTransactionalSession](../x5/cases/Z18-14.md) `Z18-14` → X05/S09
- [监听返回值应答流水线 handleResult](../x5/cases/Z18-17.md) `Z18-17` → X05/P01
- [@JmsListener 扫描与端点登记](../x2/cases/Z18-22.md) `Z18-22` → X02/S32
- [监听容器注册表 JmsListenerEndpointRegistry](../x10/cases/Z18-23.md) `Z18-23` → X10/S15
- [STOMP 回执期限（DefaultStompSession.ReceiptHandler / Receiptable）](../x16/cases/Z20-11.md) `Z20-11` → X16/S36
- [会话级属性与销毁回调（SimpAttributes / websocket 作用域）](../x5/cases/Z20-19.md) `Z20-19` → X05/S09
- [SockJS HTTP 会话收发模板（AbstractHttpSockJsSession：轮询与流式）](../x5/cases/Z20-32.md) `Z20-32` → X05/P01
- [SockJS 客户端传输回退（SockJsClient / DefaultTransportRequest）](../x7/cases/Z20-34.md) `Z20-34` → X07/S12
- [输出消息的可选能力接口：StreamingHttpOutputMessage 与 ZeroCopyHttpOutputMessage](../x4/cases/Z21-08.md) `Z21-08` → X04/S06
- [服务端 API 版本处理流程（ApiVersionStrategy / DefaultApiVersionStrategy）](../x5/cases/Z24-20.md) `Z24-20` → X05/P01
- [请求级销毁回调（AbstractRequestAttributes.requestCompleted）](../x5/cases/Z25-01.md) `Z25-01` → X05/S09
- [MVC 响应自带的错误处理认领链（ErrorHandlingServerResponse + ofErrorHandler）](../x1/cases/Z27-07.md) `Z27-07` → X01/S04
- [请求体/响应体的插入器与提取器（BodyInserter / BodyExtractor）](../x1/cases/Z27-10.md) `Z27-10` → X01/S01
- [ResponseBodyEmitter / SseEmitter 发射器生命周期](../x8/cases/Z29-12.md) `Z29-12` → X08/P02
