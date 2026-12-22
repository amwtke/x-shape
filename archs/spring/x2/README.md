# X02 自注册与装配：Spring Framework 里的实例

[← 总览](../README.md) · [构形说明](../../../shapes/X02-self-registration.md) · [速查](../../SHAPES.md)

> 由 `tools/arch_build.py` 生成，不要手改。源码 `v7.1.1 @ e800fef56002`。

**回答的问题**：系统由许多部件组成：加一个部件要改几处？启动时谁先谁后？每个租户要不要各起一份？

共 44 处，其中 26 处贴合。「贴合」是框架、扩展点、检查三样都对得上；「部分」是缺一样，或者写法不同。

## 先选变体，再看例子

| 变体 | 什么时候选它 | 照着写的例子 | 全部实例 |
|---|---|---|---|
| [S32 自注册（Self-Registration）](../../../shapes/S32-self-registration.md) | 清单怎么来：不手写，由各部件就地声明，框架收集。 | [扫描方法注解登记任务，对象销毁时撤掉（@Scheduled）](S32-annotated-method.md)<br>[向容器按类型要一遍，排好序串成链（WebHttpHandlerBuilder）](S32-collect-by-type.md)<br>[每个 jar 带一份清单，启动时合并（SpringFactoriesLoader）](S32-spring-factories.md) | [贴合 26，部分 13](S32.md) |
| [S14 依赖就绪与聚合装配（Deferred Readiness + Aggregate Assembly）](../../../shapes/S14-deferred-readiness.md) | 顺序怎么定：依赖没好就稍后再试；多个部件到齐才整体启动。 | [声明「先建它再建我」，销毁反过来（depends-on）](S14-depends-on.md) | [贴合 0，部分 3](S14.md) |
| [S17 每租户实例（Per-tenant Instance）](../../../shapes/S17-per-tenant-instance.md) | 起几份：每个租户各起一份，租户建、销时框架挨个调用。 | [每条连接一个处理器实例，断开就销毁（PerConnectionWebSocketHandler）](S17-per-connection-handler.md) | [贴合 0，部分 2](S17.md) |

## 可以再分细的地方

复核者提出的建议，只有这一个框架的证据，还没有并进规格卡。

| 变体 | 写法 | 怎么区分 | 证据 |
|---|---|---|---|
| S32 | **清单从扫类路径来** | 部件是否只靠类上的标记、由框架读类文件（或构建期索引）找出来？ | `Z03-01` 组件扫描自注册、`Z03-03` 构建期组件索引、`Z17-07` 受管类型扫描收集 |
| S32 | **清单从问容器来** | 部件已经是容器里的 Bean，框架是否按类型或注解向容器要一遍，再按顺序值排？ | `Z04-05` BeanFactoryPostProcessor 分级发现与调用、`Z04-06` BeanPostProcessor 分级登记、`Z09-11` 切面与 Advisor 的自动发现、`Z23-09` 处理链装配器、`Z27-02` 收集容器里的 RouterFunction Bean 拼成一棵路由树、`Z28-01` DispatcherServlet 列表型策略收集与默认兜底、`Z26-19` 控制器通知收集 @ControllerAdvice |
| S32 | **清单从每个 jar 一份的清单文件来** | 不起容器也能拿到清单吗？清单是否写在各 jar 自带的 factories 文件里、启动时合并？ | `Z11-11` 实现自动发现与实例化：SpringFactoriesLoader、`Z02-28` AOT 服务收集、`Z30-02` 测试组件的收集与排序、`Z13-01` 运行时提示登记器 RuntimeHintsRegistrar |
| S32 | **逐个 Bean 扫方法注解** | 声明单位是不是方法：框架在每个 Bean 建好后扫它的方法，扫出一个登记一个，销毁时撤掉？ | `Z06-11` @Scheduled 就地声明定时任务、`Z18-22` @JmsListener 扫描与端点登记 |
| S32 | **配置回调汇总** | 框架是否把同一个登记器依次递给所有配置者让各家往里添，并分清「可累加」和「只许一家给」？ | `Z28-17` WebMvcConfigurer 配置回调汇总、`Z20-27` WebSocket 配置回调汇总 |

## 主要归在别处，但也用到它

- `Z01-20` 单例预实例化与后台并行初始化（preInstantiateSingletons） → X11/S18
- `Z02-15` XML 命名空间处理器登记（spring.handlers） → X01/S02
- `Z03-08` 配置类递归解析流水线（ConfigurationClassParser，含发现新配置类后再解析） → X05/P01
- `Z04-17` @EventListener 方法扫描与 EventListenerFactory 认领 → X01/S04
- `Z06-12` 定时任务登记器 ScheduledTaskRegistrar 与 SchedulingConfigurer → X11/S19
- `Z09-13` 切面实例化模型（AspectInstanceFactory / perClause） → X01/S01
- `Z17-04` 持久化工厂后台引导（bootstrapExecutor + 占位代理） → X10/S15
- `Z17-15` 绑定标记工厂解析 BindMarkersFactoryResolver → X01/S04
- `Z18-23` 监听容器注册表 JmsListenerEndpointRegistry → X10/S15
- `Z22-21` 客户端底层资源的启停与所有权（ReactorResourceFactory/JettyResourceFactory/JdkHttpClientResourceFactory） → X10/S15
- `Z25-16` 刷新前的上下文初始化器装配（ContextLoader.customizeContext） → X12/NEW
- `Z25-17` ServletContext、ServletConfig 感知注入（ServletContextAwareProcessor） → X12/S20
- `Z26-07` 注解方法映射表 AbstractHandlerMethodMapping / RequestMappingHandlerMapping → X01/S02
- `Z28-14` FrameworkServlet 应用上下文生命周期（initServletBean / onRefresh / destroy） → X10/S15
- `Z29-20` 脚本引擎按线程各持一份（ScriptTemplateView） → X17/S38
