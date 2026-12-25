# X02 自注册与装配：在 Spring Boot 里怎么写

[← 总览](../README.md) · [构形说明](../../../shapes/X02-self-registration.md)

> 由 `tools/arch_build.py` 生成，不要手改。源码 `v4.2.1 @ 7d86639408f0`。

**回答的问题**：系统由许多部件组成：加一个部件要改几处？启动时谁先谁后？每个租户要不要各起一份？

**一句话**：部件在自己的文件里声明「我存在」，框架在构建期或启动时把所有声明收集成清单，再按级别或依赖顺序统一初始化。加部件只加一个文件，没有人手写总清单。

**选之前先问自己**：要做的是「把散在各处的部件收成一份清单」、「等前置的东西好了再往下走」，还是「每个连接或租户各起一份」？收清单的话：部件交来的是什么、有没有条件和先后、什么时候跑？

## 选写法

对上「需求里出现什么」那一列，就打开那一行的例子页，照它最后一节「照着写」写。

| 写法 | 需求里出现什么 | 别用的时候 | 照着写 | 这个框架里的实例 |
|---|---|---|---|---|
| **每个模块包自带清单，按条件、先后、排除装配并出报告**<br>属于 S32 自注册（Self-Registration） | 装了哪个包就用哪个；配置不全的不装；公司没装就用内置缺省；甲要排在乙后面；运维能点名关掉某个；要查得出为什么没装。<br>模块做成单独的包，装不装要看环境，模块之间还有先后或互相替补。 | 清单收上来就全装、没有条件和先后：每个 jar 一份清单那一行。部件已经在容器里、只要排好序串起来：按类型取那一行。 | [每个模块包自带清单，核心按条件装配（`.imports` 自动配置）](S32-module-manifest.md) | [5 处](S32.md#每个模块包自带清单按条件先后排除装配并出报告) |
| **起来以后、就绪之前，按次序各跑一次**<br>属于 S32 自注册（Self-Registration） | 上线接单前先预热、补发、核对一遍；做完之前别接流量；一件失败就别起来；预热到一半要停机也收得干净。<br>主体已经建好，还有几件各模块自己提供的一次性任务要在宣布就绪前做完。 | 周期性任务：扫方法注解那一行。部件创建时就该做的事：放在装配里。跑很久又不挡上线的：后台任务。 | [起来以后、就绪之前，按次序各跑一次（`ApplicationRunner`）](S32-startup-runners.md) | [1 处](S32.md#起来以后就绪之前按次序各跑一次) |
| **每个 jar 带一份清单，收上来全装**<br>属于 S32 自注册（Self-Registration） | 渠道、驱动、命令做成单独的包；装上一个 jar 就多一种支持；核心代码不认识具体实现。<br>实现分散在多个 jar 里，清单跟实现放在同一个 jar，收到的都用。 | 要看条件决定装不装、要排先后或排除：按条件装配那一行。 | 这里的写法和那边一样，照 [spring 的例子页](../../../archs/spring/x2/S32-spring-factories.md) 写 | [8 处](S32.md#每个-jar-带一份清单收上来全装) |
| **按类型向容器要一遍，排好序用**<br>属于 S32 自注册（Self-Registration） | 加一个过滤器、转换器、健康检查、导出器只写一个类；声明出来就自动生效。<br>实现已经是容器里的对象，按类型全部取来，串成链或登记进总表。 | 对象还没进容器：扫包或清单那几行。 | 这里的写法和那边一样，照 [spring 的例子页](../../../archs/spring/x2/S32-collect-by-type.md) 写 | [9 处](S32.md#按类型向容器要一遍排好序用) |
| **扫方法、字段注解逐个登记**<br>属于 S32 自注册（Self-Registration） | 在方法或字段上标一下就生效；不想改总表；对象下线时跟着撤。<br>声明单位是方法或字段：逐个扫，扫出一个登记一个。 | 声明单位是整个类：扫包或按类型取。 | 这里的写法和那边一样，照 [spring 的例子页](../../../archs/spring/x2/S32-annotated-method.md) 写 | [3 处](S32.md#扫方法字段注解逐个登记) |
| **扫包或扫目录，收下带标记的类和文件**<br>属于 S32 自注册（Self-Registration） | 新增一种处理器只新增一个类；契约文件、模式文件、静态资源放进目录就生效。<br>部件就是自己工程或依赖包里的类和文件，启动时按标记或目录约定找出来。 | 对象已经在容器里：按类型取。 | 这里的写法和那边一样，照 [spring 的例子页](../../../archs/spring/x2/S32-component-scan.md) 写 | [9 处](S32.md#扫包或扫目录收下带标记的类和文件) |
| **同一个登记器递给各模块挨个填**<br>属于 S32 自注册（Self-Registration） | 各模块往公共配置里添拦截器、规则、监听；有些项全系统只能有一个。<br>部件交来的是配置内容而不是一个实现，框架在装配的固定点依次回调。 | 每个部件就是一个同类实现：按类型取。 | 这里的写法和那边一样，照 [spring 的例子页](../../../archs/spring/x2/S32-config-callbacks.md) 写 | [2 处](S32.md#同一个登记器递给各模块挨个填) |
| **等别的服务能用了再继续**<br>属于 S14 依赖就绪与聚合装配（Deferred Readiness + Aggregate Assembly） | 数据库、队列、依赖服务能接请求了才启动；一个卡住别耽误别的接着试；等不到要说清是谁、为什么；等的时候要停机得马上退、连上的关掉；本地开发顺手把依赖拉起来、退出时停掉。<br>依赖在进程外、不会主动通知你，只在启动期等，有总期限。 | 只是本进程内排先后：下一行。依赖过一阵会发事件通知、或要等多个结果到齐：按规格卡 S14 写挂起和聚合。运行中掉线要处理：用健康检查和重试，这一行只管启动时。 | [等别的服务能用了再继续（`ServiceReadinessChecks`）](S14-wait-for-dependencies.md) | [2 处](S14.md#等别的服务能用了再继续) |
| **声明先建谁，停机反着来**<br>属于 S14 依赖就绪与聚合装配（Deferred Readiness + Aggregate Assembly） | 建表、装证书做完才能起消费者；装了某个插件才接上对应那段；停机按相反顺序。<br>依赖都在本进程、启动时能列全，只排顺序，不等就绪。借的页只讲排先后；“装了某个插件才接、没装就跳过”它没讲，自己写时跳过要打日志。 | 依赖是进程外的服务、要探测：上一行。 | 这里的写法和那边一样，照 [spring 的例子页](../../../archs/spring/x2/S14-depends-on.md) 写 | [2 处](S14.md#声明先建谁停机反着来) |
| **每条连接一个实例，断开就销毁**<br>属于 S17 每租户实例（Per-tenant Instance） | 每条连接、每个会话要记自己的状态；断线要清理；不想维护一堆按连接号的 Map。<br>状态跟着一条连接走，建和销由连接事件驱动。 | 按租户开通、多个模块都要建数据：下一行。 | 这个框架里没有实例，照 [spring 的例子页](../../../archs/spring/x2/S17-per-connection-handler.md) 写 | 没有 |
| **按租户开通，各模块建数据、注销时倒着拆**<br>属于 S17 每租户实例（Per-tenant Instance） | 开通一个店铺或组织时各功能模块都要初始化；开到一半失败要退回；后上线的模块要给老租户补开。<br>多个模块各有按租户分开的状态。 | 只跟着连接走的状态：上一行。 | 这个框架里没有可照的例子，照 [规格卡](../../../shapes/S17-per-tenant-instance.md) 写 | 没有 |

## 需求里还带着别的事

- 清单收齐以后按类型或名字挑一个来处理请求 → [X01 插件：在 Spring Boot 里怎么写](../x1/README.md)
- 个别模块要点名关掉、某类错误要特殊放行，用一张例外表 → [X03 表驱动：在 Spring Boot 里怎么写](../x3/README.md)
- 启动步骤做到一半失败要逐步撤销 → [X05 步骤链与撤销：在 Spring Boot 里怎么写](../x5/README.md)
- 组件要分两段：先停止接新请求、等在途的做完再关 → [X10 发布与下线：在 Spring Boot 里怎么写](../x10/README.md)
- 装配过程中要给使用方留几个插手改写的点 → [X12 钩子：在 Spring Boot 里怎么写](../x12/README.md)

## 别和这些混

- 和 X01 插件：X01 讲请求来了选谁，X02 讲谁在册、什么时候被拉起来。
- 和 X03 的单一事实源（S30）：清单是各处声明收集出来的，用 S32；清单本来就集中写在一处、再分发到多处，用 S30。

## 证据：这个框架里的全部实例

共 41 处，25 处贴合。「贴合」是固定流程、扩展点、检查三样都对得上；「部分」是缺一样，或者写法不同。每条实例有一张卡，带逐字源码。

- [S32 自注册（Self-Registration）](S32.md)：贴合 24，部分 13
- [S14 依赖就绪与聚合装配（Deferred Readiness + Aggregate Assembly）](S14.md)：贴合 1，部分 3
- S17 每租户实例（Per-tenant Instance）：没有

## 主要归在别处，但也用到它

- [启动失败诊断链（SpringBootExceptionReporter / FailureAnalyzers / FailureAnalyzer / FailureAnalysisReporter）](../x1/cases/Z01-07.md) `Z01-07` → X01/S04
- [按应用类型挑上下文与环境（ApplicationContextFactory）](../x1/cases/Z01-12.md) `Z01-12` → X01/S04
- [Web 应用类型推断（WebApplicationType.Deducer）](../x1/cases/Z01-13.md) `Z01-13` → X01/S04
- [配置位置解析器认领链（ConfigDataLocationResolver / ConfigDataLocationResolvers）](../x1/cases/Z02-03.md) `Z02-03` → X01/S04
- [配置数据加载器按资源类型匹配（ConfigDataLoader / ConfigDataLoaders）](../x1/cases/Z02-04.md) `Z02-04` → X01/S02
- [按扩展名挑属性文件加载器（PropertySourceLoader）](../x1/cases/Z02-05.md) `Z02-05` → X01/S02
- [环境后处理器链（EnvironmentPostProcessor，由 EnvironmentPostProcessorApplicationListener 调用）](../x12/cases/Z02-11.md) `Z02-11` → X12/S43
- [日志系统挑选（LoggingSystemFactory / LoggingSystem.get）](../x1/cases/Z04-01.md) `Z04-01` → X01/S04
- [资源协议解析器链（ProtocolResolver / ApplicationResourceLoader）](../x1/cases/Z04-20.md) `Z04-20` → X01/S04
- [资源路径解析器链（ApplicationResourceLoader.FilePathResolver）](../x1/cases/Z04-21.md) `Z04-21` → X01/S04
- [自动配置导入过滤器：先批量筛掉再加载类（AutoConfigurationImportFilter）](../x12/cases/Z06-06.md) `Z06-06` → X12/S22
- [连接信息工厂登记与查找（ConnectionDetailsFactories）](../x1/cases/Z07-01.md) `Z07-01` → X01/S02
- [视图由哪种模板引擎提供：认领链（TemplateAvailabilityProviders）](../x1/cases/Z07-14.md) `Z07-14` → X01/S04
- [本机测试服务器地址的提供者链（LocalTestWebServer.Provider）](../x1/cases/Z08-18.md) `Z08-18` → X01/S04
- [从端点注解派生管理属性元数据（@Endpoint 一族）](../x3/cases/Z09-09.md) `Z09-09` → X03/S30
- [jar 模式的发现与认领 JarMode / JarModeRunner](../x1/cases/Z10-05.md) `Z10-05` → X01/S04
- [跨热重启保留对象 @RestartScope 与 Restarter 属性表](../x17/cases/Z13-05.md) `Z13-05` → X17/S38
- [端点操作定义表（@ReadOperation / @WriteOperation / @DeleteOperation + Operation）](../x3/cases/Z14-02.md) `Z14-02` → X03/S24
- [信息贡献者的收集与合并 InfoContributor / Info.Builder](../x12/cases/Z15-07.md) `Z15-07` → X12/NEW
- [端点可用性裁决 @ConditionalOnAvailableEndpoint 与暴露贡献者 EndpointExposureOutcomeContributor](../x12/cases/Z15-12.md) `Z15-12` → X12/S22
- [请求映射描述的收集 MappingDescriptionProvider](../x12/cases/Z15-17.md) `Z15-17` → X12/NEW
- [gRPC 服务端工厂挑选（Servlet / 重打包 Netty / Netty，另加进程内）](../x1/cases/Z18-15.md) `Z18-15` → X01/S03
- [内嵌服务器随应用上下文两段式上线与下线](../x10/cases/Z19-03.md) `Z19-03` → X10/S15
- [管理子上下文的组合认领链（CompositeHandlerMapping / HandlerAdapter / HandlerExceptionResolver）](../x1/cases/Z21-07.md) `Z21-07` → X01/S04
- [各种 Customizer：容器按次序收集、依次改同一个对象（RestClientCustomizer、WebClientCustomizer、CodecCustomizer 等）](../x12/cases/Z22-05.md) `Z22-05` → X12/S43
- [HTTP 服务客户端按分组配置（PropertiesRestClient/WebClientHttpServiceGroupConfigurer + HttpServiceClientProperties）](../x3/cases/Z22-08.md) `Z22-08` → X03/NEW
- [序列化库 Builder 的定制链：内置属性定制器排在 0，使用者的排后覆盖（Jackson 3 / Jackson 2 / Gson / kotlinx）](../x12/cases/Z28-10.md) `Z28-10` → X12/S43
