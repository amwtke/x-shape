# X16 期限与心跳：在 Spring Framework 里怎么写

[← 总览](../README.md) · [构形说明](../../../shapes/X16-deadlines-and-heartbeats.md)

> 由 `tools/arch_build.py` 生成，不要手改。源码 `v7.1.1 @ e800fef56002`。

**回答的问题**：一件事迟迟不结束，或者对方迟迟没动静：谁来发现？到点了怎么处置？

**一句话**：计时归框架：每个请求发出去就带着期限，每个长期存在的对方都要定期报到。到点没完成、过期没报到，由框架统一发现，再调业务给的处置办法。业务不自己起定时器，也不用自己处理「超时和完成同时到」这种情况。换了负责人以后，旧的一方晚到的操作也归这里管：每次换人发一个新号，写入时比号，旧号的当场被拒。

**选之前先问自己**：盯的是一次请求还是一个长期在的对方？到点了是有人主动出面，还是等下次有人用到才发现？换了负责人或改了单子、旧的一方晚到的写要拦住的，看 S56。

## 选写法

对上「需求里出现什么」那一列，就打开那一行的例子页，照它最后一节「照着写」写。

| 写法 | 需求里出现什么 | 别用的时候 | 照着写 | 这个框架里的实例 |
|---|---|---|---|---|
| **到点主动出面，完成和超时只认先到的**<br>属于 S36 请求期限与超时处置（Request Deadline and Timeout Handler） | 「超过 5 秒没结果就先回审核中」「回执没到就当丢了」「30 分钟未支付自动关单」「超时和成功同时到只能算一个」。<br>单个请求有期限，到点要有人做事：给默认答复、查对方、关单。 | 只是给 HTTP 调用设个超时、到点抛错就行：直接配客户端的超时参数。 | [异步请求到点了，按固定顺序收场（WebAsyncManager）](S36-async-timeout.md) | [3 处](S36.md#到点主动出面完成和超时只认先到的) |
| **整件事一个总时限，每一步只用剩下的时间**<br>属于 S36 请求期限与超时处置（Request Deadline and Timeout Handler） | 「整个下单流程 3 秒内要完」「事务超时了就别再往下写」「每条语句用剩余时间」。<br>一件事分好几步，不起定时器，每步开始前算剩余时间，用完就报错回滚。 | 某一步卡住不返回、又没有自带超时：剩余时间查不到它，要定时器主动处置。 | 这个框架里没有可照的例子，照 [规格卡](../../../shapes/S36-request-deadline.md) 写 | [1 处](S36.md#整件事一个总时限每一步只用剩下的时间) |
| **一批事情限时做完，到点不再等**<br>属于 S36 请求期限与超时处置（Request Deadline and Timeout Handler） | 「停机时等在途任务最多 30 秒」「并行查几家，2 秒内回来多少算多少」。<br>等的是一组，期限是整组的；到点记下谁没做完，继续往下走。 | 每一件各有期限和处置：按单个请求计时。 | 这个框架里没有可照的例子，照 [规格卡](../../../shapes/S36-request-deadline.md) 写 | [1 处](S36.md#一批事情限时做完到点不再等) |
| **定时巡检，过期就收回**<br>属于 S37 心跳与租约（Heartbeat and Lease） | 「认领人 90 秒没动静就释放」「节点不报到就摘掉」「锁要定期续租，没续上别人接着拿」「连接空闲太久就断开」。<br>长期在的一批对方，没人再来找它也必须按时收回。 | 过期后没有要收的真实资源、下次访问时发现就够：看下一行。 | [定时巡检会话，没动静就断开（SimpleBrokerMessageHandler）](S37-session-heartbeat.md) | [3 处](S37.md#定时巡检过期就收回) |
| **用到时查过期，顺带清扫**<br>属于 S37 心跳与租约（Heartbeat and Lease） | 「会话 30 分钟没操作就失效」「结算页放太久要重新来」「连上来迟迟不说话的下次顺手关掉」。<br>过期只要在有人访问时生效就行，不想为它起定时任务。 | 占着库存、席位这类别人在等的资源：没流量就不清扫，要配定时巡检。 | [用到时查过期，顺带清扫（InMemoryWebSessionStore）](S37-lazy-expiry.md) | [2 处](S37.md#用到时查过期顺带清扫) |
| **长连接两头互发心跳**<br>属于 S37 心跳与租约（Heartbeat and Lease） | 「客户端要按时发心跳」「对面长时间没消息就判断线、重连」。<br>每条连接各自计时：写闲置就发一个心跳，读闲置超过约定间隔几倍就判对方掉线。 | 服务端统一管很多对方：用定时巡检。 | 这个框架里没有可照的例子，照 [规格卡](../../../shapes/S37-heartbeat-lease.md) 写 | [1 处](S37.md#长连接两头互发心跳) |
| **换代发新号，落账处比号拒旧的**<br>属于 S56 代次隔离（Generation Fencing） | 「主备切换后旧主不能再记账」「工单转派后原处理人点完成要拒掉」「订单改期后原超时任务不能再关单」。<br>本框架没有这种实例。同一件事的负责人或版本会换，旧的一方换掉之后还可能发来写操作。 例子页在 Flowable 那一批（活派出去、收回改派以后旧的一方晚到）；那边的框架只比名字，页里的规则和骨架是按规格卡写的。 | 两个都有资格的人撞车、该重读重做：看 X07 的乐观重试。只决定多久没动静换人：看上面的巡检行。 | 这个框架里没有实例，照 [flowable 的例子页](../../../archs/flowable/x16/S56-result-only-from-current-holder.md) 写 | 没有 |

## 需求里还带着别的事

- 超时以后要隔一会儿再试、越试手段越重 → [X07 重试与升级：在 Spring Framework 里怎么写](../x7/README.md)
- 请求完成后回调要恰好调用一次 → [X11 异步与延后：在 Spring Framework 里怎么写](../x11/README.md)
- 过期对方要先停接新活、等在途做完再拆；停机排空 → [X10 发布与下线：在 Spring Framework 里怎么写](../x10/README.md)
- 慢调用太多，要限同时在跑的个数 → [X13 限额与流控：在 Spring Framework 里怎么写](../x13/README.md)
- 缓存数据到了有效期要重新加载 → [X17 缓存与失效：在 Spring Framework 里怎么写](../x17/README.md)

## 别和这些混

- 和 X07 重试与升级：X16 只管发现「到点了、没动静了」并做第一步处置；之后再试几次、换什么手段，是 X07。
- 和 X11 的请求对象与完成回调（S18）：S18 管请求「完成」时恰好回调一次；S36 管它「迟迟不完成」时怎么办。两者用的是同一个请求对象，超时和完成只认一个。
- 和 X10 发布与下线：S37 发现对方过期以后要把它摘下，摘的步骤（先摘牌、等用完、再拆）照 X10。
- 和 X13 限额与流控：X13 管「用多了怎么办」，X16 管「太久了怎么办」。
- S36 和 S37：S36 的期限属于一次请求，请求完成就撤销；S37 的期限属于一个长期存在的对象，要靠对方一次次续。
- S37 和 S56：S37 决定换不换人（过期没报到就收回）；S56 决定换了以后旧人的写进不进得来。只有 S37 没有 S56，旧的一方在发现自己过期之前还能写。
- S56 和 X07 的乐观重试环（S13）：比版本冲突了还该再试，用 S13；这个执行者根本不该再做，用 S56。

## 证据：这个框架里的全部实例

共 11 处，1 处贴合。「贴合」是固定流程、扩展点、检查三样都对得上；「部分」是缺一样，或者写法不同。每条实例有一张卡，带逐字源码。

- [S36 请求期限与超时处置（Request Deadline and Timeout Handler）](S36.md)：贴合 1，部分 4
- [S37 心跳与租约（Heartbeat and Lease）](S37.md)：贴合 0，部分 6
- S56 代次隔离（Generation Fencing）：没有

## 主要归在别处，但也用到它

- [应用上下文关闭流程与 JVM 关闭钩子 close / doClose / registerShutdownHook](../x10/cases/Z04-02.md) `Z04-02` → X10/S15
- [Lifecycle 分级启动 DefaultLifecycleProcessor.startBeans](../x2/cases/Z04-10.md) `Z04-10` → X02/S32
- [方法级重试 @Retryable / AbstractRetryInterceptor](../x7/cases/Z05-18.md) `Z05-18` → X07/S44
- [重试循环 RetryTemplate](../x7/cases/Z06-13.md) `Z06-13` → X07/S44
- [并发名额限流 ConcurrencyThrottleSupport](../x13/cases/Z12-10.md) `Z12-10` → X13/S48
- [事务绑定的持久化资源取用（EntityManagerFactoryUtils / ConnectionFactoryUtils / SpringSessionContext）](../x5/cases/Z17-08.md) `Z17-08` → X05/S09
- [监听容器停机排空 DefaultMessageListenerContainer](../x10/cases/Z18-03.md) `Z18-03` → X10/S16
- [监听连接恢复与退避 recoverAfterListenerSetupFailure](../x7/cases/Z18-08.md) `Z18-08` → X07/S44
- [JmsTemplate 执行模板与回调](../x5/cases/Z18-15.md) `Z18-15` → X05/S09
- [请求-应答发送 sendAndReceive](../x11/cases/Z18-16.md) `Z18-16` → X11/S18
- [请求回复的临时回复通道 GenericMessagingTemplate.TemporaryReplyChannel](../x11/cases/Z19-12.md) `Z19-12` → X11/S18
- [TCP 客户端抽象与连接回调 TcpOperations / TcpConnectionHandler / TcpConnection](../x1/cases/Z19-30.md) `Z19-30` → X01/S01
- [发送时间与缓冲上限（ConcurrentWebSocketSessionDecorator）](../x13/cases/Z20-14.md) `Z20-14` → X13/NEW
- [SockJS 客户端传输回退（SockJsClient / DefaultTransportRequest）](../x7/cases/Z20-34.md) `Z20-34` → X07/S12
- [中继每会话代理连接的状态（RelayConnectionHandler）](../x8/cases/Z20-37.md) `Z20-37` → X08/P02
- [异步请求只收尾一次（ServletHttpHandlerAdapter）](../x11/cases/Z23-19.md) `Z23-19` → X11/S18
- [MVC 推送式响应：SSE 与流式写出器（ServerResponse.sse / stream）](../x11/cases/Z27-18.md) `Z27-18` → X11/S18
- [JUnit 4 语句套层（Statement 装饰链）](../x12/cases/Z30-30.md) `Z30-30` → X12/S41
- [MockMvc 异步结果的限时等待与二次分派（getAsyncResult / asyncDispatch）](../x11/cases/Z31-16.md) `Z31-16` → X11/S18
