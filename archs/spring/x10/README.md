# X10 发布与下线：在 Spring Framework 里怎么写

[← 总览](../README.md) · [构形说明](../../../shapes/X10-publish-and-retire.md)

> 由 `tools/arch_build.py` 生成，不要手改。源码 `v7.1.1 @ e800fef56002`。

**回答的问题**：一个正在被别人使用的东西（服务、配置、对象、连接），怎样安全地上线、变更、下线，不让使用者撞上半成品或者踩空？

**一句话**：上线：在暗处完全建好，最后一步才对外可见。下线或变更：先摘掉入口（关闸），等已经在用的人全部用完（排空），再动手。使用者进来之前要先「尝试进入」，进不来就得处理。还有一种是停下正在做的长事：停止方只留一个「请停」的记号，干活的在安全点自己收手，记下停在哪。

**选之前先问自己**：难点在哪一头：做好之前不能让人看见、停的时候不能砍掉在途的、还是改一下再接着用？还是要叫正在做的长事提前停下？

## 选写法

对上「需求里出现什么」那一列，就打开那一行的例子页，照它最后一节「照着写」写。

| 写法 | 需求里出现什么 | 别用的时候 | 照着写 | 这个框架里的实例 |
|---|---|---|---|---|
| **建好了才露面，建失败整体撤掉**<br>属于 S15 两段式生命周期（Two-phase Lifecycle） | 开通要做好几步，全部完成才可见；草稿审核通过才上架；不能让用户看到半成品。<br>创建分多步、任一步可能失败，别人只该看到完整的。 | 只改一个已经在用的东西：副本上改好一次换上，看 X11。难点在停机：看下一行。 | [建好了才露面，建失败整体撤掉（MBeanExporter 等）](S15-build-then-publish.md) | [5 处](S15.md#建好了才露面建失败整体撤掉) |
| **停的时候先不收新的，等在途做完再释放**<br>属于 S15 两段式生命周期（Two-phase Lifecycle） | 优雅停机；发版时队列里的通知不能丢；关闭后不能再写；下线前等处理完。<br>对象手里有在途任务或正在进行的写，停时要限时等。 | 停完还要接着开：看 S16 那几行。 | [线程池的建立与停机（ExecutorConfigurationSupport）](S15-executor-lifecycle.md) | [4 处](S15.md#停的时候先不收新的等在途做完再释放) |
| **长连接和监听器随应用启停**<br>属于 S15 两段式生命周期（Two-phase Lifecycle） | 应用启动时连上、停止时断开；可以反复启停；按编号管理一批监听器。<br>组件有 start 和 stop，可能被多处重复调用，要记清哪些资源是自己建的。 | 照停机页写时另外要补：start、stop 在同一把锁里判是否在跑，重复调用忽略；只关自己建的；异步建连要在连上后复查是否已经 stop；那页的停机是一次性的，要反复启停就在每次 start 时重建资源、复位停机标志。 | [线程池的建立与停机（ExecutorConfigurationSupport）](S15-executor-lifecycle.md) | [4 处](S15.md#长连接和监听器随应用启停) |
| **填好就冻结，之后谁也不能改**<br>属于 S15 两段式生命周期（Two-phase Lifecycle） | 配置一次反复用；消息发出后不许改；启用后规则不能再动。<br>对象建好后被多处并发读。 | 这不是摘入口和排空。照建页的「发布放最后」之外，用不可变类型（record、List.copyOf），不提供 setter；要换就建新对象。 | [建好了才露面，建失败整体撤掉（MBeanExporter 等）](S15-build-then-publish.md) | [2 处](S15.md#填好就冻结之后谁也不能改) |
| **多方传着用，最后一个用完的释放**<br>属于 S15 两段式生命周期（Two-phase Lifecycle） | 一份缓冲或临时文件几个环节都要用，谁最后用完谁删。<br>持有者多、谁最后结束事先不知道。 | 只有一个持有者：try-with-resources 就够。没有发布和下线这两半时不需要整套生命周期。 | 这个框架里没有可照的例子，照 [规格卡](../../../shapes/S15-two-phase-lifecycle.md) 写 | [1 处](S15.md#多方传着用最后一个用完的释放) |
| **暂停进新的，等在跑的做完，改完接着开**<br>属于 S16 关闸排空（Gate and Drain） | 维护窗口；切换账务库或费率表前等用旧的单子结束；暂停渠道、恢复后继续。<br>改动不能和使用者同时发生，改完对象还要用。 | 以后不再开：看 S15。改动可在副本上做好一次换上：看 X11。 | [暂停开新任务，等在跑的做完（ExecutorLifecycleDelegate）](S16-pause-and-drain.md) | [3 处](S16.md#暂停进新的等在跑的做完改完接着开) |
| **用读写锁改运行中的查找表**<br>属于 S16 关闸排空（Gate and Drain） | 运行中增删路由、处理器，查的人不能看到改了一半。<br>读多改少，一次改动很短，读者可以阻塞等一下。 | 改动要几秒以上、或要能超时放弃：用上一行的闸。照本行写时不抄那页的闸，用 ReentrantReadWriteLock：查持读锁，增删持写锁一次改完所有索引；会抛异常的校验全放在第一处改动之前，否则中途抛错会留下改了一半的索引；持读锁时不要去拿写锁。 | [暂停开新任务，等在跑的做完（ExecutorLifecycleDelegate）](S16-pause-and-drain.md) | [1 处](S16.md#用读写锁改运行中的查找表) |
| **没人用就先停下，再用时恢复**<br>X10 下的新写法，规格卡里还没有 | 缓存里闲着的实例别再跑定时任务；没有会话时暂停轮询，有人来再启动。<br>按使用登记数决定停和起，实例保留。 | 照暂停闸页写时要改：停和起由使用者登记数触发：登记、注销和停起要在同一把锁里，归零才停，停和起不许并发。停着时来人要先启动再放行，不能照停机页那样返回进不来。彻底不再用：看 S15；改完马上开的维护：看 S16 那行。 | [暂停开新任务，等在跑的做完（ExecutorLifecycleDelegate）](S16-pause-and-drain.md) | [1 处](NEW.md#没人用就先停下再用时恢复) |
| **叫停正在做的长事，干活的在安全点自己看**<br>属于 S55 协作式停止（Cooperative Stop） | 「跑到一半要能停下来」「用户取消正在生成的导出」「叫停后已发的不撤、没发的不发」「停不下来要知道是谁没停」。<br>本框架没有按这种写法做成的实例（SimpleAsyncTaskExecutor 关闭时打断线程只是其中一段）。要停的是一件分得出单元的长事：停止方只记「请停」并叫醒，干活的在单元之间自己看。 | 只是不收新的、让在做的自然做完：看停机和暂停那几行。整件事几秒就做完：不用加记号。 | 这个框架里没有实例，照 [spring-batch 的例子页](../../../archs/spring-batch/x10/S55-cooperative-stop.md) 写 | 没有 |

## 需求里还带着别的事

- 东西只在一次请求或一次流程里用，结束就释放 → [请求结束时归还（AbstractRequestAttributes）](../x5/S09-request-destruction-callback.md)
- 启动多个组件、停机按依赖倒序 → [按依赖倒序销毁（DefaultSingletonBeanRegistry）](../x5/S09-destroy-in-dependency-order.md)
- 停机分批、每批有总时限，或请求超时要收尾 → [X16 期限与心跳：在 Spring Framework 里怎么写](../x16/README.md)
- 等事务提交后才对外发通知 → [事务提交后才发消息（`@TransactionalEventListener`）](../x11/S19-transactional-event-listener.md)
- 不是停机维护，只是限制同时进多少个 → [限同时在场个数：占一个还一个（ConcurrencyThrottleSupport）](../x13/S48-concurrency-throttle.md)

## 别和这些混

- 和 X05 的作用域资源（S09）：只在一次流程里用的东西，随流程结束释放；被多方长期共享的东西，要用 X10。
- 和 X08 状态机：S15 的状态是固定的四个（建好、发布、摘牌、释放），所有对象一样；业务自己的状态用 X08。
- S16 和 S55：S16 在门口拦住新来的、等在途的走完；S55 叫在途的提前收手、留下进度以后能续。停机时常常两张一起用。
- 和 X11 的请求取消（S18）：S18 取消的是一次还没回音的请求；S55 停的是一件分很多单元做的长事，停了要能续。

## 证据：这个框架里的全部实例

共 21 处，1 处贴合。「贴合」是固定流程、扩展点、检查三样都对得上；「部分」是缺一样，或者写法不同。每条实例有一张卡，带逐字源码。

- [S15 两段式生命周期（Two-phase Lifecycle）](S15.md)：贴合 1，部分 15
- [S16 关闸排空（Gate and Drain）](S16.md)：贴合 0，部分 4
- S55 协作式停止（Cooperative Stop）：没有
- [规格卡以外的新写法](NEW.md)：贴合 0，部分 1

## 主要归在别处，但也用到它

- [销毁登记与按依赖顺序关停（registerDisposableBean / destroySingletons）](../x5/cases/Z01-18.md) `Z01-18` → X05/S09
- [注解生命周期回调（InitDestroyAnnotationBeanPostProcessor）](../x12/cases/Z02-13.md) `Z02-13` → X12/S20
- [上下文状态前提检查 assertBeanFactoryActive 与一次性刷新](../x14/cases/Z04-03.md) `Z04-03` → X14/S31
- [Lifecycle 分级停机与阶段期限 DefaultLifecycleProcessor.stopBeans](../x16/cases/Z04-11.md) `Z04-11` → X16/S36
- [监听者的发现、登记与注销（registerListeners / ApplicationListenerDetector）](../x2/cases/Z04-15.md) `Z04-15` → X02/S32
- [MBean 登记账本与重名处理 MBeanRegistrationSupport / RegistrationPolicy](../x5/cases/Z08-01.md) `Z08-01` → X05/S09
- [事务绑定连接的取与还 DataSourceUtils / ConnectionHolder](../x5/cases/Z15-06.md) `Z15-06` → X05/S09
- Hibernate 组件由容器创建并回退（SpringBeanContainer） `Z17-25` → [对不上的](../out.md)
- [JMS 会话缓存池 CachingConnectionFactory](../x5/cases/Z18-12.md) `Z18-12` → X05/S09
- [消息代理的两套实现（AbstractBrokerMessageHandler：内存代理与 STOMP 中继）](../x1/cases/Z20-04.md) `Z20-04` → X01/S03
- [应用作用域销毁与 ServletContext 属性清理（ServletContextScope、ContextCleanupListener）](../x5/cases/Z25-03.md) `Z25-03` → X05/S09
- [上下文作废（@DirtiesContext）](../x17/cases/Z30-19.md) `Z30-19` → X17/S39
