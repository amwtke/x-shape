# X01 插件：Spring Framework 里的实例

[← 总览](../README.md) · [构形说明](../../../shapes/X01-plugin.md) · [速查](../../SHAPES.md)

> 由 `tools/arch_build.py` 生成，不要手改。源码 `v7.1.1 @ e800fef56002`。

**回答的问题**：同一件事有多种做法或多个提供方，怎样接进来，每次用哪一个？

共 194 处，其中 124 处贴合。「贴合」是框架、扩展点、检查三样都对得上；「部分」是缺一样，或者写法不同。

## 先选变体，再看例子

| 变体 | 什么时候选它 | 照着写的例子 | 全部实例 |
|---|---|---|---|
| [S01 接口表（Ops Table）](../../../shapes/S01-ops-table.md) | 先定接口本身：哪些方法必须实现、哪些可以不实现。这是另外三种的基础。 | [基类走完主流程，子类只管查文本（MessageSource）](S01-message-source.md)<br>[用接口表接不同来源的参数（SqlParameterSource）](S01-sql-parameter-source.md) | [贴合 57，部分 30](S01.md) |
| [S02 注册与匹配表（Registry + Match Table）](../../../shapes/S02-registry-match-table.md) | 请求里带着钥匙（渠道编码、文件类型、消息类型），一查就知道归谁。 | [注解方法自动进查找表（AbstractHandlerMethodMapping）](S02-handler-method-mapping.md)<br>[按当前上下文的键选目标库（AbstractRoutingDataSource）](S02-routing-data-source.md)<br>[键重复、查不到都报错（SubProtocolWebSocketHandler）](S02-sub-protocol-handler.md) | [贴合 31，部分 4](S02.md) |
| [S03 可切换策略（Switchable Policy）](../../../shapes/S03-switchable-policy.md) | 用哪一家和单个请求无关，由运营或配置决定，全局同一时刻只有一家生效。 | [没指定就按依赖探测缺省实现（DefaultRestClientBuilder）](S03-classpath-detect.md)<br>[全局缺省策略，单处可按名换（KeyGenerator）](S03-key-generator.md) | [贴合 0，部分 34](S03.md) |
| [S04 认领链（Claim Chain）](../../../shapes/S04-claim-chain.md) | 请求里没有钥匙，事先不知道归谁，只能让各家自己看了再说。 | [先问谁支持再处理，并记住结果（HandlerMethodArgumentResolverComposite）](S04-argument-resolver-composite.md)<br>[挨个试，返回空就换下一个（ProtocolResolver）](S04-protocol-resolver.md) | [贴合 36，部分 2](S04.md) |

## 可以再分细的地方

复核者提出的建议，只有这一个框架的证据，还没有并进规格卡。

| 变体 | 写法 | 怎么区分 | 证据 |
|---|---|---|---|
| S01 | **缺省方法给出可选项** | 可选的扩展点是不是靠接口 default 方法给出缺省行为（实现者只写必填的，其余按需覆盖）？ | `Z01-28` 候选判定策略、`Z05-17` 全局缓存定制点 CachingConfigurer、`Z15-16` 命名参数来源接口 SqlParameterSource、`Z17-01` JPA 厂商适配接口 JpaVendorAdapter、`Z24-03` ResponseErrorHandler 两段式错误判定 |
| S01 | **骨架基类收住主流程** | 实现者是否继承框架的抽象基类、主流程由基类的 final 方法走完，只留抽象方法填？ | `Z04-20` 消息源接口与解析模板 MessageSource / AbstractMessageSource.resolveCode、`Z16-01` 事务管理器接口与模板、`Z20-07` 订阅登记接口、`Z02-01` 属性访问器骨架 |
| S01 | **可选能力另开子接口** | 可选能力是不是另开一个子接口、框架用 instanceof 探测后才调？ | `Z22-05` 编解码器的可选 HTTP 能力接口、`Z18-25` JMS 消息转换器 MessageConverter、`Z01-14` FactoryBean 间接创建契约、`Z30-11` 上下文加载器接口 |
| S02 | **键重复即拒绝** | 同一个键再登记第二个实现时，是否在登记（启动）时抛错？ | `Z09-03` 异常通知处理方法表、`Z19-14` 按目的地匹配处理方法并取最优、`Z19-21` 异常处理方法解析、`Z20-01` 子协议处理器登记与分派、`Z25-33` 异常到处理方法的匹配、`Z26-06` URL 模式注册表 AbstractUrlHandlerMapping / SimpleUrlHandlerMapping、`Z26-07` 注解方法映射表 AbstractHandlerMethodMapping / RequestMappingHandlerMapping |
| S02 | **后登记者顶替** | 同一个键再登记时是否不报错、由后来者生效（用来覆盖内置项）？ | `Z01-16` 自定义作用域 SPI、`Z02-02` 属性编辑器登记表、`Z02-15` XML 命名空间处理器登记、`Z02-16` 命名空间内的元素分发表、`Z07-01` 类型转换器登记与匹配、`Z14-05` 函数与变量登记 setVariable / registerFunction、`Z15-13` 按库名登记的自定义翻译器 CustomSQLExceptionTranslatorRegistry、`Z19-23` 元数据提取登记表 MetadataExtractor / MetadataExtractorRegistry、`Z20-29` SockJS 服务端传输处理器登记与分派、`Z26-33` 资源版本策略 VersionStrategy |
| S02 | **多家匹配按具体度裁决** | 键是类型层次或模式、一个请求能命中多条时，是否由引擎按固定的具体度/优先级挑一条（而不是按键精确查到唯一一条）？ | `Z01-27` 按类型解析依赖与候选挑选、`Z07-01` 类型转换器登记与匹配、`Z09-03` 异常通知处理方法表、`Z19-14` 按目的地匹配处理方法并取最优、`Z19-21` 异常处理方法解析、`Z25-33` 异常到处理方法的匹配、`Z26-06` URL 模式注册表 AbstractUrlHandlerMapping / SimpleUrlHandlerMapping、`Z26-07` 注解方法映射表 AbstractHandlerMethodMapping / RequestMappingHandlerMapping、`Z26-33` 资源版本策略 VersionStrategy |
| S02 | **按名字从容器里挑、带固定回退链** | 键是使用方写的 bean 名/限定名，没写时是否按固定次序找默认者？ | `Z06-10` 按限定名挑调度器 TaskSchedulerRouter、`Z16-02` 按限定名查找并缓存事务管理器、`Z18-20` 监听容器工厂 JmsListenerContainerFactory |
| S02 | **声明处直接指名处理者** | 处理者是查集中登记表得到，还是声明（注解）自己写明处理者类？ | `Z13-03` @Reflective 注解指名处理器 ReflectiveProcessor、`Z30-23` bean 覆盖扩展点 |
| S03 | **实例单槽替换：setter 换掉内置默认** | 换哪家是不是靠调某个对象的 setter，把实现塞进它的一个字段（字段自带默认值）？ | `Z01-29` 实例化策略、`Z02-22` 配置来源提取、`Z05-14` 缓存故障处理 CacheErrorHandler、`Z08-06` 管理接口组装器 MBeanInfoAssembler、`Z08-08` 对象命名策略 ObjectNamingStrategy / SelfNaming、`Z23-25` 会话号传递方式、`Z23-31` 服务端请求观测与命名约定 |
| S03 | **按约定 bean 名发现覆盖** | 使用者是不是只要登记一个叫约定名字的 bean 就换掉默认，不调任何 setter？ | `Z04-08` 按约定 bean 名取可替换的单一组件、`Z28-13` 按固定 bean 名取单一策略、`Z23-30` 区域解析策略 |
| S03 | **全局缺省加单处按名覆盖** | 除了全局默认，每个使用点（注解）能不能按名字另点一个实现？ | `Z05-06` 缓存解析策略 CacheResolver / AbstractCacheResolver、`Z05-07` 缓存键生成策略 KeyGenerator |
| S03 | **按类路径探测给缺省，显式指定优先** | 没显式指定时，是不是按「类路径上有哪个库」走固定优先级挑实现？ | `Z24-34` 按类路径挑请求工厂、`Z27-17` 协议升级策略、`Z21-05` HttpMessageConverters 构建器：按类路径探测缺省转换器、按格式槽位覆盖、按固定顺序装配清单、`Z22-03` 内置编解码器按类路径探测与具名槽位替换 |
| S03 | **装配开关决定装哪套** | 选择是不是一个声明式开关（枚举属性或启用方法），决定往容器里装哪几个组件？ | `Z03-14` 按 AdviceMode 在代理与织入两套实现间选、`Z20-04` 消息代理的两套实现 |
| S04 | **先问后做** | 候选是否另有一个无副作用的判定方法（supports/can/matches），引擎问到 true 才调处理方法？判定和处理分开，选中结果可以单独拿来缓存或提前校验。 | `Z04-17` @EventListener 方法扫描与 EventListenerFactory 认领、`Z14-03` 属性与下标访问器链 PropertyAccessor / IndexAccessor、`Z19-16` 参数解析器认领链 HandlerMethodArgumentResolver、`Z19-18` 返回值处理器认领链 HandlerMethodReturnValueHandler、`Z19-22` RSocket 策略与编解码器选择 RSocketStrategies、`Z24-05` 客户端按消息转换器认领读写体、`Z26-03` 结果处理器链 HandlerResultHandler、`Z28-05` HandlerAdapter 适配、`Z31-14` HtmlUnit 请求分流 |
| S04 | **直接试，空值表示不认领** | 是否只调一个方法，返回 null/false/UNRESOLVED/原异常 就换下一个，认领时结果一并交出？ | `Z02-05` 内省结果提供方链、`Z05-05` 缓存管理器串联 CompositeCacheManager、`Z09-10` 自定义目标源认领链、`Z11-07` 位置字符串解析：DefaultResourceLoader 与 ProtocolResolver、`Z13-06` 值代码生成委托链 ValueCodeGenerator.Delegate、`Z14-04` 方法与构造器解析器链 MethodResolver / ConstructorResolver → Executor、`Z15-11` SQL 异常翻译链 SQLExceptionTranslator、`Z17-15` 绑定标记工厂解析 BindMarkersFactoryResolver、`Z19-07` 消息转换器接口与认领链 MessageConverter / CompositeMessageConverter、`Z24-08` 声明式接口的参数解析器链、`Z28-02` HandlerMapping 认领链、`Z28-09` HandlerExceptionResolver 异常认领链、`Z29-10` ModelAndViewResolver 自定义返回值认领链 |
| S04 | **无人认领退到默认值** | 全部不认领时引擎是给一个事先定好的结果（默认实现、默认规则、空、当作成功），而不是抛错？ | `Z01-07` 类型预测与构造器挑选的认领链、`Z02-05` 内省结果提供方链、`Z11-07` 位置字符串解析：DefaultResourceLoader 与 ProtocolResolver、`Z24-02` 响应错误状态处理器链、`Z24-18` 内容协商策略链、`Z25-35` 由方法实参反向生成 URI、`Z31-14` HtmlUnit 请求分流 |
| S04 | **认领结果缓存** | 下一次同样的请求是否跳过询问，直接用上次认领者（或它交出的执行器、结果）？ | `Z19-16` 参数解析器认领链 HandlerMethodArgumentResolver、`Z14-03` 属性与下标访问器链 PropertyAccessor / IndexAccessor、`Z14-04` 方法与构造器解析器链 MethodResolver / ConstructorResolver → Executor、`Z02-05` 内省结果提供方链 |

## 主要归在别处，但也用到它

- `Z03-02` 扫描候选判定链（排除过滤器 → 包含过滤器 → 条件 → 结构检查） → X12/S22
- `Z04-04` BeanFactory 的建立与装载（refreshBeanFactory：可重刷型与一次性型） → X05/P01
- `Z05-04` 按名字取缓存 CacheManager / AbstractCacheManager → X17/S38
- `Z07-09` 校验器组合（Validator / SmartValidator 挂在 DataBinder 上） → X12/S22
- `Z07-11` 错误码分级展开（MessageCodesResolver） → X03/S05
- `Z09-02` 通知适配器登记表（AdvisorAdapterRegistry） → X04/S07
- `Z11-01` 属性源适配：PropertySource → X04/S07
- `Z11-11` 实现自动发现与实例化：SpringFactoriesLoader → X02/S32
- `Z11-15` 字节缓冲的中立表示：DataBuffer 与 DataBufferFactory → X04/S07
- `Z14-11` 节点字节码生成契约 isCompilable / generateCode（SpelCompiler、CodeFlow、Compilable 访问器） → X04/S06
- `Z16-04` 保存点与嵌套事务（SavepointManager / AbstractTransactionStatus） → X05/S09
- `Z16-06` 事务边界模板（TransactionAspectSupport / TransactionTemplate / TransactionalOperator / AspectJ 切面） → X05/S09
- `Z16-09` 多种事务注解翻成一种属性（TransactionAnnotationParser） → X04/S07
- `Z16-16` 持久层异常翻译（PersistenceExceptionTranslator → DataAccessException） → X04/S07
- `Z16-19` JCA 消息端点的事务投递（AbstractMessageEndpointFactory / TransactionFactory） → X05/S09
- `Z17-05` 持久化单元归一 DefaultPersistenceUnitManager → X04/S07
- `Z17-07` 受管类型扫描收集（PersistenceManagedTypes / scanPackages） → X02/S32
- `Z18-05` 监听资源缓存级别 CACHE_* → X17/S38
- `Z18-18` 监听适配器 MessageListenerAdapter / MessagingMessageListenerAdapter → X05/P01
- `Z18-29` JCA ActivationSpec 生成 JmsActivationSpecFactory → X04/S07
- `Z23-11` 各服务器适配成统一的请求/响应（HttpHandler 适配层） → X04/S07
- `Z23-21` 按请求取 CORS 配置（CorsConfigurationSource） → X03/S23
- `Z24-13` 客户端无关的请求值与交换适配器（HttpRequestValues + HttpExchangeAdapter） → X04/S07
- `Z24-29` 异常统一表示为 RFC 9457 错误响应（ErrorResponse / ProblemDetail） → X04/S07
- `Z25-04` Web 作用域取或建（AbstractRequestAttributesScope：request、session、application） → X17/S38
- `Z27-02` 收集容器里的 RouterFunction Bean 拼成一棵路由树（RouterFunctionMapping） → X02/S32
- `Z27-13` 响应式 WebSocket 会话适配（WebSocketSession/WebSocketMessage 统一各容器） → X04/S07
- `Z28-17` WebMvcConfigurer 配置回调汇总（WebMvcConfigurationSupport + Delegating + 各 Registry/Configurer） → X02/S32
- `Z29-14` Controller 接口与 AbstractController 模板 → X05/P01
- `Z29-17` 按视图名拼 URL 建视图（UrlBasedViewResolver 模板） → X05/P01
- `Z29-18` 按内容协商挑视图（ContentNegotiatingViewResolver） → X04/S06
- `Z31-03` 请求匹配器链（RequestMatcher） → X12/S22
