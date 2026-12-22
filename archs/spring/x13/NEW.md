# 现有变体都不合适：Spring Framework 里的全部实例

[← X13 限额与流控](README.md)

> 由 `tools/arch_build.py` 生成，不要手改。源码 `v7.1.1 @ e800fef56002`。

## 贴合（2）

| 实例 | 解决什么 | 固定的流程 | 你填什么 | 写错了谁来拦 | 位置 |
|---|---|---|---|---|---|
| **并发名额限流 ConcurrencyThrottleSupport** `Z12-10` | 限制同时进入某段代码的线程数。 | 进入前 beforeAccess：限额为 0 直接拒绝；达到上限就在条件变量上等，超时或中断则拒绝；离开时 afterAccess 减计数并唤醒一个。 | 子类（SyncTaskExecutor、SimpleAsyncTaskExecutor 内部适配器、ConcurrencyThrottleInterceptor）在目标调用前后成对调用；可覆盖 onLimitReached、onAccessRejected；配置 concurrencyLimit 与等待超时。 | 无，仅约定：before/after 是否成对、是否放在 finally 里全靠子类自己；超限在运行时由 onAccessRejected 抛 IllegalStateException。 | `ConcurrencyThrottleSupport.java:126`、`ConcurrencyThrottleSupport.java:155`、`ConcurrencyThrottleSupport.java:212` |
| **会话收发的背压桥接（AbstractListenerWebSocketSession；Jetty 按需拉取）** `Z27-14` | 监听器式 API 是推消息的，要接到按需索取的响应式流上，下游慢时不能无限堆。 | 接收：订阅方不要数据时调 suspendReceiving()，要时 resumeReceiving()；不支持暂停的运行时改用 8192 条缓冲。发送：写一条后置未就绪，回调成功才写下一条。Jetty 版按请求量一次 demand() 一条。send() 只许调一次。 | 子类实现 canSuspendReceiving/suspendReceiving/resumeReceiving/sendMessage：TomcatWebSocketSession 能暂停接收，父类 StandardWebSocketSession 不能。 | 编译器要求实现抽象方法；8192 条缓冲溢出时报错；会话自己的积压队列是无界的：不能暂停的那条路没人订阅时会一直涨，Tomcat 版一建好就先暂停接收；Jetty 版的 handleError 是空方法；第二次调 send() 得到 IllegalStateException。 | `AbstractListenerWebSocketSession.java:104`、`AbstractListenerWebSocketSession.java:142`、`TomcatWebSocketSession.java:54` |

## 部分（11）

| 实例 | 解决什么 | 和标准写法差在哪 | 位置 |
|---|---|---|---|
| **STOMP 帧缓冲上限（BufferingStompDecoder 与 setMessageSizeLimit）** `R18+1` | STOMP 消息可拆成多个 WebSocket 帧到达，拼完整之前必须限住能攒多少。到上限后怎么办：拒绝并断开。 | 单条消息的死上限，超了拒绝并断开；扩展处只有一个数值。 | `BufferingStompDecoder.java:101`、`BufferingStompDecoder.java:139`、`StompSubProtocolHandler.java:136` |
| **数据绑定的属性路径深度与集合自动增长上限（maxNestedPathDepth / autoGrowCollectionLimit）** `R18+2` | 请求参数名由外部控制，过深的嵌套路径或很大的下标会撑爆内存和栈。到上限后怎么办：抛异常拒绝。 | 单次绑定的死上限，不记账不归还；扩展处只有两个数值。 | `PropertyPath.java:368`、`AbstractNestablePropertyAccessor.java:852`、`DataBinder.java:295` |
| **阻塞流与响应式流对接的背压：OutputStreamPublisher、SubscriberInputStream、DataBufferUtils 读写** `Z11-18` | 阻塞式的读写和按需索取的流之间对接时，不让生产方跑得比消费方快。 | 按下游给的需求额度放行：额度用完生产方停；S27 要两条水位线，这里没有。使用者只给写回调或 Publisher，没有流控插口。 | `OutputStreamPublisher.java:166`、`OutputStreamPublisher.java:97`、`SubscriberInputStream.java:318` |
| **单次求值的操作次数预算 ExpressionState.trackOperation** `Z14-13` | 挡住恶意或失控的表达式（大集合投影、深层遍历）占住线程。 | 单次求值的死上限，超了整次中止；扩展处只有一个数值，新节点漏记无人查。 | `ExpressionState.java:249`、`ExpressionState.java:251`、`Projection.java:108` |
| **单项资源上限（长度、嵌套深度、数组元素、拼接与重复文本、正则、大数幂、集合自动增长）** `Z14-14` | 在分配或递归之前按固定上限拒绝会撑爆内存或栈的单个操作。 | 单项大小设死上限、超了抛错；各处各写各的检查，不记账不归还。 | `InternalSpelExpressionParser.java:150`、`InternalSpelExpressionParser.java:1079`、`SpelParserConfiguration.java:649` |
| **发送时间与缓冲上限（ConcurrentWebSocketSessionDecorator）** `Z20-14` | 慢客户端造成积压或单次发送过久时，按策略丢旧消息或关掉会话 | 超限后丢旧消息或断开慢消费者；策略是写死的两项枚举，没有可填的处置回调（只能在 decorateSession 整个换掉装饰器）。 | `ConcurrentWebSocketSessionDecorator.java:165`、`ConcurrentWebSocketSessionDecorator.java:207`、`SubProtocolWebSocketHandler.java:425` |
| **解码缓冲与大小上限（maxInMemorySize/maxParts/maxDiskUsagePerPart 与 DataBufferLimitException）** `Z22-08` | 对端发来的数据大小不可控，任何要先攒后解的地方必须有上限。 | 单次处理能占多少内存设死上限，超了抛 DataBufferLimitException；扩展处只有数值，各解码器各写计数，新解码器漏掉无人查。 | `JacksonTokenizer.java:186`、`ServerSentEventHttpMessageReader.java:256`、`MultipartParser.java:447` |
| **multipart 部分超过内存线转存磁盘（PartGenerator.switchToFile 与 DefaultParts.Content）** `Z22-25` | 上传的部分大小事先不知道，全放内存会撑爆，直接拒绝又不能收大文件。 | 越第一条线不拒绝也不停上游，换到磁盘继续收，越第二条线才拒绝；扩展处只有两个阈值和目录，转存这一步换不了。 | `PartGenerator.java:359`、`PartGenerator.java:373`、`PartGenerator.java:578` |
| **会话总数上限（InMemoryWebSessionStore.maxSessions）** `Z23-29` | 防止会话把内存吃光。 | 单层在册数量上限，满了拒绝新来的；检查与 putIfAbsent 不在同一把锁里，只能配一个数。 | `InMemoryWebSessionStore.java:253`、`InMemoryWebSessionStore.java:286`、`InMemoryWebSessionStore.java:60` |
| **正则回溯次数上限（MaxAttemptsCharSequence）** `Z25-40` | 防止构造的路径让正则匹配耗尽 CPU。 | 单次匹配的死上限，超了抛错；不归还，忘了包一层无人查。 | `MaxAttemptsCharSequence.java:43`、`RegexPathElement.java:120`、`CaptureVariablePathElement.java:72` |
| **上下文缓存的容量淘汰（DefaultContextCache.evictLruContextIfNecessary）** `Z30-16` | 缓存的上下文占内存和端口，不能无限增长。 | 满了腾掉最久未用的再放新的；现有三个变体没有淘汰这种处置，扩展处只有容量数。 | `DefaultContextCache.java:214`、`DefaultContextCache.java:61`、`ContextCacheUtils.java:33` |

## 完整位置

- `R18+1` STOMP 帧缓冲上限（BufferingStompDecoder 与 setMessageSizeLimit）
  - `spring-messaging/src/main/java/org/springframework/messaging/simp/stomp/BufferingStompDecoder.java:101` `checkBufferLimits();`
  - `spring-messaging/src/main/java/org/springframework/messaging/simp/stomp/BufferingStompDecoder.java:139` `private void checkBufferLimits`
  - `spring-websocket/src/main/java/org/springframework/web/socket/messaging/StompSubProtocolHandler.java:136` `public void setMessageSizeLimit`
  - `spring-websocket/src/main/java/org/springframework/web/socket/messaging/StompSubProtocolHandler.java:655` `new BufferingStompDecoder`
  - `spring-websocket/src/main/java/org/springframework/web/socket/messaging/StompSubProtocolHandler.java:409` `session.close(CloseStatus.PROTOCOL_ERROR);`

- `R18+2` 数据绑定的属性路径深度与集合自动增长上限（maxNestedPathDepth / autoGrowCollectionLimit）
  - `spring-beans/src/main/java/org/springframework/beans/PropertyPath.java:368` `if (this.segments.size() > this.maxNestedPathDepth)`
  - `spring-beans/src/main/java/org/springframework/beans/AbstractNestablePropertyAccessor.java:852` `PropertyPath.Options.withMaxNestedPathDepth`
  - `spring-context/src/main/java/org/springframework/validation/DataBinder.java:295` `public void setAutoGrowCollectionLimit`
  - `spring-context/src/main/java/org/springframework/validation/DataBinder.java:1171` `lastIndex >= this.autoGrowCollectionLimit`
  - `spring-beans/src/main/java/org/springframework/beans/AbstractPropertyAccessor.java:36` `autoGrowCollectionLimit = Integer.MAX_VALUE`

- `Z11-18` 阻塞流与响应式流对接的背压：OutputStreamPublisher、SubscriberInputStream、DataBufferUtils 读写
  - `spring-core/src/main/java/org/springframework/core/io/buffer/OutputStreamPublisher.java:166` `checkDemandAndAwaitIfNeeded`
  - `spring-core/src/main/java/org/springframework/core/io/buffer/OutputStreamPublisher.java:97` `handle`
  - `spring-core/src/main/java/org/springframework/core/io/buffer/SubscriberInputStream.java:318` `request`
  - `spring-core/src/main/java/org/springframework/core/io/buffer/DataBufferUtils.java:693` `requestedFromDownstream`
  - `spring-web/src/main/java/org/springframework/http/client/OutputStreamPublisher.java:164` `checkDemandAndAwaitIfNeeded`

- `Z12-10` 并发名额限流 ConcurrencyThrottleSupport
  - `spring-core/src/main/java/org/springframework/util/ConcurrencyThrottleSupport.java:126` `beforeAccess`
  - `spring-core/src/main/java/org/springframework/util/ConcurrencyThrottleSupport.java:155` `onLimitReached`
  - `spring-core/src/main/java/org/springframework/util/ConcurrencyThrottleSupport.java:212` `afterAccess`
  - `spring-core/src/main/java/org/springframework/core/task/SyncTaskExecutor.java:32` `ConcurrencyThrottleSupport`
  - `spring-aop/src/main/java/org/springframework/aop/interceptor/ConcurrencyThrottleInterceptor.java:56` `beforeAccess`
  - `spring-context/src/main/java/org/springframework/resilience/annotation/ConcurrencyLimitBeanPostProcessor.java:140` `invoke`
  - `spring-core/src/main/java/org/springframework/core/task/SimpleAsyncTaskExecutor.java:323` `beforeAccess`

- `Z14-13` 单次求值的操作次数预算 ExpressionState.trackOperation
  - `spring-expression/src/main/java/org/springframework/expression/spel/ExpressionState.java:249` `trackOperation`
  - `spring-expression/src/main/java/org/springframework/expression/spel/ExpressionState.java:251` `maxOperations`
  - `spring-expression/src/main/java/org/springframework/expression/spel/ast/Projection.java:108` `trackOperation`
  - `spring-expression/src/main/java/org/springframework/expression/spel/SpelParserConfiguration.java:49` `DEFAULT_MAX_OPERATIONS`

- `Z14-14` 单项资源上限（长度、嵌套深度、数组元素、拼接与重复文本、正则、大数幂、集合自动增长）
  - `spring-expression/src/main/java/org/springframework/expression/spel/standard/InternalSpelExpressionParser.java:150` `maxLength`
  - `spring-expression/src/main/java/org/springframework/expression/spel/standard/InternalSpelExpressionParser.java:1079` `maxNestingDepth`
  - `spring-expression/src/main/java/org/springframework/expression/spel/SpelParserConfiguration.java:649` `maximumExpressionLength`
  - `spring-expression/src/main/java/org/springframework/expression/spel/ast/ConstructorReference.java:358` `MAX_ARRAY_ELEMENTS`
  - `spring-expression/src/main/java/org/springframework/expression/spel/ast/OperatorPower.java:72` `maxBigPowerBits`
  - `spring-expression/src/main/java/org/springframework/expression/spel/ast/OperatorMatches.java:113` `PATTERN_ACCESS_THRESHOLD`
  - `spring-expression/src/main/java/org/springframework/expression/spel/ast/Indexer.java:905` `maximumSize`

- `Z20-14` 发送时间与缓冲上限（ConcurrentWebSocketSessionDecorator）
  - `spring-websocket/src/main/java/org/springframework/web/socket/handler/ConcurrentWebSocketSessionDecorator.java:165` `checkSessionLimits`
  - `spring-websocket/src/main/java/org/springframework/web/socket/handler/ConcurrentWebSocketSessionDecorator.java:207` `overflowStrategy`
  - `spring-websocket/src/main/java/org/springframework/web/socket/messaging/SubProtocolWebSocketHandler.java:425` `ConcurrentWebSocketSessionDecorator`
  - `spring-websocket/src/main/java/org/springframework/web/socket/messaging/SubProtocolWebSocketHandler.java:384` `clearSession`
  - `spring-websocket/src/main/java/org/springframework/web/socket/handler/ConcurrentWebSocketSessionDecorator.java:286` `OverflowStrategy`

- `Z22-08` 解码缓冲与大小上限（maxInMemorySize/maxParts/maxDiskUsagePerPart 与 DataBufferLimitException）
  - `spring-web/src/main/java/org/springframework/http/codec/JacksonTokenizer.java:186` `maxInMemorySize`
  - `spring-web/src/main/java/org/springframework/http/codec/ServerSentEventHttpMessageReader.java:256` `getMaxInMemorySize`
  - `spring-web/src/main/java/org/springframework/http/codec/multipart/MultipartParser.java:447` `maxHeadersSize`
  - `spring-web/src/main/java/org/springframework/http/codec/multipart/DefaultPartHttpMessageReader.java:216` `maxParts`
  - `spring-web/src/main/java/org/springframework/http/codec/support/BaseDefaultCodecs.java:533` `setMaxInMemorySize`
  - `spring-core/src/main/java/org/springframework/core/io/buffer/LimitedDataBufferList.java:71` `updateCount`

- `Z22-25` multipart 部分超过内存线转存磁盘（PartGenerator.switchToFile 与 DefaultParts.Content）
  - `spring-web/src/main/java/org/springframework/http/codec/multipart/PartGenerator.java:359` `switchToFile`
  - `spring-web/src/main/java/org/springframework/http/codec/multipart/PartGenerator.java:373` `maxDiskUsagePerPart`
  - `spring-web/src/main/java/org/springframework/http/codec/multipart/PartGenerator.java:578` `DefaultParts.part`
  - `spring-web/src/main/java/org/springframework/http/codec/multipart/DefaultParts.java:229` `interface Content`
  - `spring-web/src/main/java/org/springframework/http/codec/multipart/DefaultPartHttpMessageReader.java:104` `setMaxDiskUsagePerPart`
  - `spring-web/src/main/java/org/springframework/http/converter/multipart/PartGenerator.java:131` `maxParts`

- `Z23-29` 会话总数上限（InMemoryWebSessionStore.maxSessions）
  - `spring-web/src/main/java/org/springframework/web/server/session/InMemoryWebSessionStore.java:253` `checkMaxSessionsLimit`
  - `spring-web/src/main/java/org/springframework/web/server/session/InMemoryWebSessionStore.java:286` `IllegalStateException`
  - `spring-web/src/main/java/org/springframework/web/server/session/InMemoryWebSessionStore.java:60` `setMaxSessions`

- `Z25-40` 正则回溯次数上限（MaxAttemptsCharSequence）
  - `spring-web/src/main/java/org/springframework/web/util/pattern/MaxAttemptsCharSequence.java:43` `MAX_ATTEMPTS`
  - `spring-web/src/main/java/org/springframework/web/util/pattern/RegexPathElement.java:120` `MaxAttemptsCharSequence`
  - `spring-web/src/main/java/org/springframework/web/util/pattern/CaptureVariablePathElement.java:72` `MaxAttemptsCharSequence`

- `Z27-14` 会话收发的背压桥接（AbstractListenerWebSocketSession；Jetty 按需拉取）
  - `spring-webflux/src/main/java/org/springframework/web/reactive/socket/adapter/AbstractListenerWebSocketSession.java:104` `onBackpressureBuffer`
  - `spring-webflux/src/main/java/org/springframework/web/reactive/socket/adapter/AbstractListenerWebSocketSession.java:142` `suspendReceiving`
  - `spring-webflux/src/main/java/org/springframework/web/reactive/socket/adapter/TomcatWebSocketSession.java:54` `suspend`
  - `spring-webflux/src/main/java/org/springframework/web/reactive/socket/adapter/StandardWebSocketSession.java:70` `setReadyToSend`
  - `spring-webflux/src/main/java/org/springframework/web/reactive/socket/adapter/JettyWebSocketSession.java:92` `demand`

- `Z30-16` 上下文缓存的容量淘汰（DefaultContextCache.evictLruContextIfNecessary）
  - `spring-test/src/main/java/org/springframework/test/context/cache/DefaultContextCache.java:214` `maxSize`
  - `spring-test/src/main/java/org/springframework/test/context/cache/DefaultContextCache.java:61` `LinkedHashMap`
  - `spring-test/src/main/java/org/springframework/test/context/cache/ContextCacheUtils.java:33` `retrieveProperty`
