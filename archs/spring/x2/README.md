# X02 自注册与装配：在 Spring Framework 里怎么写

[← 总览](../README.md) · [构形说明](../../../shapes/X02-self-registration.md)

> 由 `tools/arch_build.py` 生成，不要手改。源码 `v7.1.1 @ e800fef56002`。

**回答的问题**：系统由许多部件组成：加一个部件要改几处？启动时谁先谁后？每个租户要不要各起一份？

**一句话**：部件在自己的文件里声明「我存在」，框架在构建期或启动时把所有声明收集成清单，再按级别或依赖顺序统一初始化。加部件只加一个文件，没有人手写总清单。

**选之前先问自己**：要做的是「把散在各处的部件收成一份清单」、「按依赖定谁先起」，还是「每个连接或租户各起一份」？收清单的话，部件在哪里、交来的是什么？

## 选写法

对上「需求里出现什么」那一列，就打开那一行的例子页，照它最后一节「照着写」写。

| 写法 | 需求里出现什么 | 别用的时候 | 照着写 | 这个框架里的实例 |
|---|---|---|---|---|
| **按类型向容器要一遍，排好序用**<br>属于 S32 自注册（Self-Registration） | 加一个过滤器、校验器、策略只写一个类；几道检查要分先后；插件声明出来就自动生效；没配就用内置默认。<br>实现已经是依赖注入容器里的对象，按类型全部取来，排序后串成链或逐个执行。 | 对象还没进容器：扫包那一行。交来的是往配置里添的几项：回调汇总那一行。环节只有三四个且顺序固定：在一处手写清单。 | [向容器按类型要一遍，排好序串成链（WebHttpHandlerBuilder）](S32-collect-by-type.md) | [15 处](S32.md#按类型向容器要一遍排好序用) |
| **扫方法注解逐个登记，对象没了就撤掉**<br>属于 S32 自注册（Self-Registration） | 在方法上标一下就成为定时任务或消息监听；不想改调度总表；对象下线时任务要跟着停。<br>声明单位是方法或字段：每个对象建好后扫一遍，扫出一个登记一个。 | 任务要在运行中由运营增删改：用数据库里的任务表。声明单位是整个类：扫包或按类型取。 | [扫描方法注解登记任务，对象销毁时撤掉（@Scheduled）](S32-annotated-method.md) | [6 处](S32.md#扫方法注解逐个登记对象没了就撤掉) |
| **扫包收下带标记的类**<br>属于 S32 自注册（Self-Registration） | 新增一种处理器只新增一个类；启动时按阶段初始化：先基础设施再业务；各团队各写各的不冲突。<br>部件就是自己工程里的类，启动时（或构建期生成索引）按标记找出来。 | 对象已经在容器里：按类型取。实现在别人发的 jar 里、没有容器：清单文件那一行。不是分几个大阶段、而是点名说甲要等乙做完：S14 那一行。 | [扫包收下带标记的类（ClassPathBeanDefinitionScanner）](S32-component-scan.md) | [5 处](S32.md#扫包收下带标记的类) |
| **每个 jar 带一份清单，启动时合并**<br>属于 S32 自注册（Self-Registration） | 渠道、驱动做成单独的包；装上一个 jar 就多一种支持；核心代码不认识具体实现；还没有容器。<br>实现分散在多个 jar 里，清单跟实现放在同一个 jar。 | 实现都在一个应用里又有依赖注入：按类型取。 | [每个 jar 带一份清单，启动时合并（SpringFactoriesLoader）](S32-spring-factories.md) | [7 处](S32.md#每个-jar-带一份清单启动时合并) |
| **同一个登记器递给各模块挨个填**<br>属于 S32 自注册（Self-Registration） | 各模块往公共配置里添拦截器、规则、监听；有些项全系统只能有一个；默认配置上追加或替换。<br>部件交来的是配置内容而不是一个可执行的实现，框架在装配的固定点依次回调。 | 每个部件就是一个同类实现：按类型取，不用回调。 | [同一个登记器递给各模块挨个填（WebMvcConfigurer）](S32-config-callbacks.md) | [8 处](S32.md#同一个登记器递给各模块挨个填) |
| **S14 依赖就绪：声明先建谁，停机反着来** | B 要等 A 准备好才能起；启动顺序按依赖决定；停机按相反顺序；起不来要说清卡在谁。<br>依赖都在本进程、启动时能列全，要算出启动和停机顺序。 | 依赖由别的系统在不确定时刻产生、要稍后再试或等多个结果到齐：按规格卡 S14 写挂起和聚合。 | [声明「先建它再建我」，销毁反过来（depends-on）](S14-depends-on.md) | [3 处](S14.md#s14-依赖就绪声明先建谁停机反着来) |
| **S17 每个连接各一份实例，断开就销毁** | 每条连接、每个会话要记自己的状态；断线要清理；不想维护一堆按连接号的 Map。<br>状态跟着一条连接走，建和销由连接事件驱动。 | 按租户开通、多个模块都要建数据且失败要回滚：按规格卡 S17 写模块登记表。 | [每条连接一个处理器实例，断开就销毁（PerConnectionWebSocketHandler）](S17-per-connection-handler.md) | [2 处](S17.md#s17-每个连接各一份实例断开就销毁) |

## 需求里还带着别的事

- 清单收齐以后按类型或名字挑一个来处理请求 → [X01 插件：在 Spring Framework 里怎么写](../x1/README.md)
- 启动步骤做到一半失败要逐步撤销 → [X05 步骤链与撤销：在 Spring Framework 里怎么写](../x5/README.md)
- 组件要分两段：先停止接新请求、等在途的做完再关 → [X10 发布与下线：在 Spring Framework 里怎么写](../x10/README.md)
- 启动里有耗时的初始化要放后台，或任务要定时、异步跑 → [X11 异步与延后：在 Spring Framework 里怎么写](../x11/README.md)
- 装配过程中要给使用方留几个插手改写的点 → [X12 钩子：在 Spring Framework 里怎么写](../x12/README.md)

## 别和这些混

- 和 X01 插件：X01 讲请求来了选谁，X02 讲谁在册、什么时候被拉起来。
- 和 X03 的单一事实源（S30）：清单是各处声明收集出来的，用 S32；清单本来就集中写在一处、再分发到多处，用 S30。

## 证据：这个框架里的全部实例

共 46 处，23 处贴合。「贴合」是固定流程、扩展点、检查三样都对得上；「部分」是缺一样，或者写法不同。每条实例有一张卡，带逐字源码。

- [S32 自注册（Self-Registration）](S32.md)：贴合 23，部分 18
- [S14 依赖就绪与聚合装配（Deferred Readiness + Aggregate Assembly）](S14.md)：贴合 0，部分 3
- [S17 每租户实例（Per-tenant Instance）](S17.md)：贴合 0，部分 2

## 主要归在别处，但也用到它

- [单例预实例化与后台并行初始化（preInstantiateSingletons）](../x11/cases/Z01-20.md) `Z01-20` → X11/S18
- [按类型解析依赖与候选挑选（resolveDependency）](../x1/cases/Z01-27.md) `Z01-27` → X01/S02
- [XML 命名空间处理器登记（spring.handlers）](../x1/cases/Z02-15.md) `Z02-15` → X01/S02
- [配置类递归解析流水线（ConfigurationClassParser，含发现新配置类后再解析）](../x5/cases/Z03-08.md) `Z03-08` → X05/P01
- [@EventListener 方法扫描与 EventListenerFactory 认领](../x1/cases/Z04-17.md) `Z04-17` → X01/S04
- [定时任务登记器 ScheduledTaskRegistrar 与 SchedulingConfigurer](../x11/cases/Z06-12.md) `Z06-12` → X11/S19
- [切面实例化模型（AspectInstanceFactory / perClause）](../x1/cases/Z09-13.md) `Z09-13` → X01/S01
- [持久层异常翻译（PersistenceExceptionTranslator → DataAccessException）](../x4/cases/Z16-16.md) `Z16-16` → X04/S07
- [持久化工厂后台引导（bootstrapExecutor + 占位代理）](../x10/cases/Z17-04.md) `Z17-04` → X10/S15
- [绑定标记工厂解析 BindMarkersFactoryResolver](../x1/cases/Z17-15.md) `Z17-15` → X01/S04
- [监听容器注册表 JmsListenerEndpointRegistry](../x10/cases/Z18-23.md) `Z18-23` → X10/S15
- [注解处理方法的探测与登记 AbstractMethodMessageHandler（阻塞与响应式）](../x1/cases/Z19-13.md) `Z19-13` → X01/S02
- [异常处理方法解析（@MessageExceptionHandler 与全局建议）](../x1/cases/Z19-21.md) `Z19-21` → X01/S02
- [客户端底层资源的启停与所有权（ReactorResourceFactory/JettyResourceFactory/JdkHttpClientResourceFactory）](../x10/cases/Z22-21.md) `Z22-21` → X10/S15
- [Web 作用域取或建（request、session：AbstractRequestAttributesScope；application：ServletContextScope）](../x17/cases/Z25-04.md) `Z25-04` → X17/S38
- [刷新前的上下文初始化器装配（ContextLoader.customizeContext）](../x12/cases/Z25-16.md) `Z25-16` → X12/NEW
- [ServletContext、ServletConfig 感知注入（ServletContextAwareProcessor）](../x12/cases/Z25-17.md) `Z25-17` → X12/S20
- [注解方法映射表 AbstractHandlerMethodMapping / RequestMappingHandlerMapping](../x1/cases/Z26-07.md) `Z26-07` → X01/S02
- [FrameworkServlet 应用上下文生命周期（initServletBean / onRefresh / destroy）](../x10/cases/Z28-14.md) `Z28-14` → X10/S15
- [脚本引擎按线程各持一份（ScriptTemplateView）](../x17/cases/Z29-20.md) `Z29-20` → X17/S38
