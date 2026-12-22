# X10 发布与下线：Spring Framework 里的实例

[← 总览](../README.md) · [构形说明](../../../shapes/X10-publish-and-retire.md) · [速查](../../SHAPES.md)

> 由 `tools/arch_build.py` 生成，不要手改。源码 `v7.1.1 @ e800fef56002`。

**回答的问题**：一个正在被别人使用的东西（服务、配置、对象、连接），怎样安全地上线、变更、下线，不让使用者撞上半成品或者踩空？

共 21 处，其中 2 处贴合。「贴合」是框架、扩展点、检查三样都对得上；「部分」是缺一样，或者写法不同。

## 先选变体，再看例子

| 变体 | 什么时候选它 | 照着写的例子 | 全部实例 |
|---|---|---|---|
| [S15 两段式生命周期（Two-phase Lifecycle）](../../../shapes/S15-two-phase-lifecycle.md) | 对象的生与死：什么时候才算建好、什么时候才能释放。 | [线程池的建立与停机（ExecutorConfigurationSupport）](S15-executor-lifecycle.md) | [贴合 1，部分 14](S15.md) |
| [S16 关闸排空（Gate and Drain）](../../../shapes/S16-gate-and-drain.md) | 运行中暂停一下改个东西，改完继续。 | [暂停开新任务，等在跑的做完（ExecutorLifecycleDelegate）](S16-pause-and-drain.md) | [贴合 1，部分 4](S16.md) |
| **现有变体都不合适** | 构形对得上，但没有合适的变体，见下面的细分 | — | [贴合 0，部分 1](NEW.md) |

## 可以再分细的地方

复核者提出的建议，只有这一个框架的证据，还没有并进规格卡。

| 变体 | 写法 | 怎么区分 | 证据 |
|---|---|---|---|
| S15 | **只有发布半边：填好后冻结** | 有没有任何撤掉入口或释放的步骤？没有，只是建好/冻结之后才给人用 | `Z15-18` 编译一次、之后复用的操作对象 RdbmsOperation / AbstractJdbcInsert / AbstractJdbcCall、`Z19-01` 消息头先可变后冻结 MessageHeaders / MessageHeaderAccessor / MessageBuilder |
| S15 | **上线与下线成对** | 同一个部件里既有建好才露面，又有固定顺序的下线？ | `Z06-04` 执行器的建立与停机模板 ExecutorConfigurationSupport、`Z08-02` MBean 导出的上线与下线流程 MBeanExporter、`Z18-01` 监听容器生命周期模板 AbstractJmsListeningContainer、`Z25-14` 根上下文启动与关闭、`Z28-14` FrameworkServlet 应用上下文生命周期 |
| S15 | **只有下线半边：停收、等完、释放** | 固定流程只管怎么停和放，不管什么时候露面？ | `Z04-02` 应用上下文关闭流程与 JVM 关闭钩子 close / doClose / registerShutdownHook、`Z06-05` SimpleAsyncTaskExecutor 关闭时排空在途线程、`Z11-16` 缓冲区引用计数：PooledDataBuffer、`Z19-33` TCP 客户端停机顺序 ReactorNettyTcpClient.shutdownAsync |
| S16 | **闸加在途计数加停好回调** | 是否有独立的闸状态和在途计数，归零时回调？ | `Z06-06` 执行器暂停与恢复闸 ExecutorLifecycleDelegate、`Z18-03` 监听容器停机排空 DefaultMessageListenerContainer |

## 主要归在别处，但也用到它

- `Z01-18` 销毁登记与按依赖顺序关停（registerDisposableBean / destroySingletons） → X05/S09
- `Z02-13` 注解生命周期回调（InitDestroyAnnotationBeanPostProcessor） → X12/S20
- `Z04-11` Lifecycle 分级停机与阶段期限 DefaultLifecycleProcessor.stopBeans → X16/S36
- `Z04-15` 监听者的发现、登记与注销（registerListeners / ApplicationListenerDetector） → X02/S32
- `Z08-01` MBean 登记账本与重名处理 MBeanRegistrationSupport / RegistrationPolicy → X05/S09
- `Z15-06` 事务绑定连接的取与还 DataSourceUtils / ConnectionHolder → X05/S09
- `Z17-25` Hibernate 组件由容器创建并回退（SpringBeanContainer） → OUT
- `Z25-03` 应用作用域销毁与 ServletContext 属性清理（ServletContextScope、ContextCleanupListener） → X05/S09
- `Z30-19` 上下文作废（@DirtiesContext） → X17/S39
