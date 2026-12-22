# X16 期限与心跳：Spring Framework 里的实例

[← 总览](../README.md) · [构形说明](../../../shapes/X16-deadlines-and-heartbeats.md) · [速查](../../SHAPES.md)

> 由 `tools/arch_build.py` 生成，不要手改。源码 `v7.1.1 @ e800fef56002`。

**回答的问题**：一件事迟迟不结束，或者对方迟迟没动静：谁来发现？到点了怎么处置？

共 11 处，其中 2 处贴合。「贴合」是框架、扩展点、检查三样都对得上；「部分」是缺一样，或者写法不同。

## 先选变体，再看例子

| 变体 | 什么时候选它 | 照着写的例子 | 全部实例 |
|---|---|---|---|
| [S36 请求期限与超时处置（Request Deadline and Timeout Handler）](../../../shapes/S36-request-deadline.md) | 盯一次请求：发出去就开始计时，完成和到期只认先到的那个。 | [异步请求到点了，按固定顺序收场（WebAsyncManager）](S36-async-timeout.md) | [贴合 2，部分 4](S36.md) |
| [S37 心跳与租约（Heartbeat and Lease）](../../../shapes/S37-heartbeat-lease.md) | 盯一个长期存在的对方（客户端、节点、持锁者、后台任务）：它要定期报到，过期没动静就收回它占的东西。 | [定时巡检会话，没动静就断开（SimpleBrokerMessageHandler）](S37-session-heartbeat.md) | [贴合 0，部分 5](S37.md) |

## 可以再分细的地方

复核者提出的建议，只有这一个框架的证据，还没有并进规格卡。

| 变体 | 写法 | 怎么区分 | 证据 |
|---|---|---|---|
| S36 | **到点主动处置** | 有定时器或限时等待，没人再来碰它也会到点处置吗？ | `Z04-11` Lifecycle 分级停机与阶段期限 DefaultLifecycleProcessor.stopBeans、`Z20-11` STOMP 回执期限、`Z22-22` 阻塞桥接 JDK 客户端的读超时处置、`Z25-10` 异步请求超时与出错处置 |
| S36 | **用到时或顺带才检查** | 期限只是记下来，要等下一次相关操作进来才发现过期吗？ | `Z16-14` 事务期限、`Z20-15` 首条消息期限 |
| S37 | **定时巡检** | 框架自己按周期扫，和有没有流量无关吗？ | `Z20-09` 内存代理的会话心跳检查、`Z20-10` STOMP 连接两端心跳协商与无活动处置、`Z20-18` 远端用户表快照的过期与续期、`Z20-33` SockJS 会话心跳与断线清扫 |

## 主要归在别处，但也用到它

- `Z04-02` 应用上下文关闭流程与 JVM 关闭钩子 close / doClose / registerShutdownHook → X10/S15
- `Z04-10` Lifecycle 分级启动 DefaultLifecycleProcessor.startBeans → X02/S32
- `Z05-18` 方法级重试 @Retryable / AbstractRetryInterceptor → X07/NEW
- `Z06-13` 重试循环 RetryTemplate → X07/NEW
- `Z17-08` 事务绑定的持久化资源取用（EntityManagerFactoryUtils / ConnectionFactoryUtils / SpringSessionContext） → X05/S09
- `Z18-03` 监听容器停机排空 DefaultMessageListenerContainer → X10/S16
- `Z18-08` 监听连接恢复与退避 recoverAfterListenerSetupFailure → X07/NEW
- `Z18-15` JmsTemplate 执行模板与回调 → X05/S09
- `Z18-16` 请求-应答发送 sendAndReceive → X11/S18
- `Z19-12` 请求回复的临时回复通道 GenericMessagingTemplate.TemporaryReplyChannel → X11/S18
- `Z19-30` TCP 客户端抽象与连接回调 TcpOperations / TcpConnectionHandler / TcpConnection → X01/S01
- `Z20-14` 发送时间与缓冲上限（ConcurrentWebSocketSessionDecorator） → X13/NEW
- `Z20-34` SockJS 客户端传输回退（SockJsClient / DefaultTransportRequest） → X07/S12
- `Z20-37` 中继每会话代理连接的状态（RelayConnectionHandler） → X08/P02
- `Z23-19` 异步请求只收尾一次（ServletHttpHandlerAdapter） → X11/S18
- `Z27-18` MVC 推送式响应：SSE 与流式写出器（ServerResponse.sse / stream） → X11/S18
- `Z30-30` JUnit 4 语句套层（Statement 装饰链） → X12/S41
- `Z31-16` MockMvc 异步结果的限时等待与二次分派（getAsyncResult / asyncDispatch） → X11/S18
