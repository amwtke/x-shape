# X04 对接：Spring Framework 里的实例

[← 总览](../README.md) · [构形说明](../../../shapes/X04-integration.md) · [速查](../../SHAPES.md)

> 由 `tools/arch_build.py` 生成，不要手改。源码 `v7.1.1 @ e800fef56002`。

**回答的问题**：外面有许多家（渠道、设备、客户端版本），格式、能力、版本各不相同，核心逻辑怎样只写一遍？

共 39 处，其中 28 处贴合。「贴合」是框架、扩展点、检查三样都对得上；「部分」是缺一样，或者写法不同。

## 先选变体，再看例子

| 变体 | 什么时候选它 | 照着写的例子 | 全部实例 |
|---|---|---|---|
| [S07 中立中间表示（Neutral Intermediate Representation）](../../../shapes/S07-neutral-ir.md) | 格式不一样：各家先翻译成同一种内部表示。 | [各家异常翻成同一套异常（PersistenceExceptionTranslator）](S07-exception-translator.md)<br>[各处来的配置统一成按键取值（PropertySource）](S07-property-source.md) | [贴合 22，部分 8](S07.md) |
| [S06 能力协商与回退（Capability Negotiation + Fallback）](../../../shapes/S06-capability-negotiation.md) | 能力不一样：各自声明支持什么，求交集，缺的由框架兜底。 | [两边各报清单，求交定格式（AbstractMessageConverterMethodProcessor）](S06-media-type-negotiation.md)<br>[有这个能力就用，没有走通用路（ZeroCopyHttpOutputMessage）](S06-optional-capability-interface.md) | [贴合 6，部分 3](S06.md) |
| [S29 可扩展接口契约（Extensible Interface Contract）](../../../shapes/S29-extensible-contract.md) | 版本不一样：接口只增不改，新老两边都读得懂对方。 | — | 没有 |

## 可以再分细的地方

复核者提出的建议，只有这一个框架的证据，还没有并进规格卡。

| 变体 | 写法 | 怎么区分 | 证据 |
|---|---|---|---|
| S07 | **异常翻译** | 翻的是失败本身，且认不出时有固定出路（返回 null 原样抛，或归 Uncategorized*）并保留原异常？ | `Z16-16` 持久层异常翻译、`Z17-23` R2DBC 异常归一 ConnectionFactoryUtils.convertR2dbcException、`Z18-30` JMS 受检异常翻译 convertJmsAccessException |
| S07 | **声明翻译（启动期）** | 翻译对象是配置写法（注解、XML），翻一次缓存起来，运行时引擎只读结果？ | `Z01-22` BeanDefinition 中立表示与注册表、`Z05-09` 声明翻译成缓存操作 CacheAnnotationParser / SpringCacheAnnotationParser、`Z16-09` 多种事务注解翻成一种属性、`Z10-01` 组合注解的属性别名与镜像合并 |
| S07 | **出向渲染** | 内部只有一种写法，接新的一家是在出口多写一个渲染器？ | `Z24-13` 客户端无关的请求值与交换适配器、`Z17-16` 绑定标记抽象与命名参数展开、`Z18-29` JCA ActivationSpec 生成 JmsActivationSpecFactory |
| S07 | **接口适配（视图式）** | 内部表示是不是一个接口、实现直接包着原生对象读写穿透，而不是拷出一份新数据？ | `Z11-15` 字节缓冲的中立表示：DataBuffer 与 DataBufferFactory、`Z21-07` 中立的 HTTP 消息表示：HttpMessage 一族与包住原生头容器的 HttpHeaders、`Z23-11` 各服务器适配成统一的请求/响应、`Z27-13` 响应式 WebSocket 会话适配、`Z20-23` 中立的 WebSocket 会话与处理器接口 |
| S07 | **双向报文互译** | 同一个翻译件是否要同时负责进和出，往返不丢头和类型？ | `Z18-26` JMS 与通用 Message 互译 MessagingMessageConverter + JmsHeaderMapper、`Z20-02` Simp 消息头作为协议中立表示、`Z27-13` 响应式 WebSocket 会话适配 |
| S06 | **两端求交集** | 这次用哪项是否由两边各报一份清单求交得出？ | `Z20-20` 握手校验与协商、`Z29-05` 响应媒体类型协商、`Z29-18` 按内容协商挑视图 |
| S06 | **单方声明、框架兜底** | 只有实现一方声明能不能（布尔或可选接口），框架据此换一条路？ | `Z21-08` 输出消息的可选能力接口：StreamingHttpOutputMessage 与 ZeroCopyHttpOutputMessage、`Z15-20` 驱动能力探测与回退、`Z14-11` 节点字节码生成契约 isCompilable / generateCode、`Z10-14` 类加载器可选能力声明 |

## 主要归在别处，但也用到它

- `Z01-26` 编程式注册（BeanRegistrar / BeanRegistry） → X02/S32
- `Z04-13` 事件发布与广播 ApplicationEventPublisher / ApplicationEventMulticaster → X12/S20
- `Z04-18` 监听方法调用模板 ApplicationListenerMethodAdapter（取参、条件、调用、返回值再发布） → X05/P01
- `Z04-25` 类加载期织入接口 LoadTimeWeaver 与各容器适配 → X01/S01
- `Z04-30` 上下文的 AOT 刷新与初始化代码生成 ApplicationContextAotGenerator / refreshForAotProcessing → X05/P01
- `Z05-06` 缓存解析策略 CacheResolver / AbstractCacheResolver → X01/S03
- `Z05-07` 缓存键生成策略 KeyGenerator → X01/S03
- `Z06-01` 任务执行接口 TaskExecutor / AsyncTaskExecutor 及各家适配 → X01/S01
- `Z06-08` 调度器接口 TaskScheduler 及各实现 → X01/S01
- `Z06-20` Quartz 作业实例化与数据注入（JobFactory / QuartzJobBean） → X05/P01
- `Z07-01` 类型转换器登记与匹配（GenericConversionService / ConverterRegistry） → X01/S02
- `Z07-03` 格式化器登记（Formatter / Printer / Parser → FormatterRegistry） → X01/S02
- `Z07-15` Bean Validation 引导装配（LocalValidatorFactoryBean / CustomValidatorBean） → X01/S03
- `Z08-09` 管理注解声明暴露面 @ManagedResource 系列 + JmxAttributeSource → X03/S24
- `Z08-14` 脚本语言接入接口 ScriptFactory → X01/S01
- `Z09-07` 代理实现选择（AopProxyFactory / AopProxy） → X01/S03
- `Z10-08` 响应式类型适配登记表（ReactiveAdapterRegistry） → X01/S02
- `Z11-06` 资源抽象接口表：Resource / AbstractResource → X01/S01
- `Z15-03` 参数值绑定扩展 SqlTypeValue / SqlValue（StatementCreatorUtils） → X01/S01
- `Z15-11` SQL 异常翻译链 SQLExceptionTranslator → X01/S04
- `Z15-12` 按数据库分行的错误码表 sql-error-codes.xml / SQLErrorCodes → X03/S05
- `Z15-16` 命名参数来源接口 SqlParameterSource → X01/S01
- `Z15-19` 按数据库产品选元数据提供者 TableMetaDataProvider / CallMetaDataProvider → X01/S01
- `Z15-21` 主键递增器 DataFieldMaxValueIncrementer → X01/S01
- `Z15-30` LOB / XML 存取的数据库差异层 LobHandler / SqlXmlHandler（已弃用） → X01/S01
- `Z17-01` JPA 厂商适配接口 JpaVendorAdapter → X01/S01
- `Z17-02` JPA 方言 JpaDialect（事务钩子与 JDBC 连接借用） → X01/S01
- `Z17-13` OXM 编组接口 Marshaller / Unmarshaller → X01/S01
- `Z18-11` ConnectionFactory 套层：Delegating / UserCredentials / TransactionAware → X12/S41
- `Z18-18` 监听适配器 MessageListenerAdapter / MessagingMessageListenerAdapter → X05/P01
- `Z18-21` 监听端点描述 JmsListenerEndpoint → X01/S01
- `Z18-25` JMS 消息转换器 MessageConverter → X01/S01
- `Z19-23` 元数据提取登记表 MetadataExtractor / MetadataExtractorRegistry → X01/S02
- `Z20-10` STOMP 连接两端心跳协商与无活动处置（客户端会话与中继） → X16/S37
- `Z20-34` SockJS 客户端传输回退（SockJsClient / DefaultTransportRequest） → X07/S12
- `Z22-05` 编解码器的可选 HTTP 能力接口（HttpMessageEncoder/HttpMessageDecoder） → X01/S01
- `Z22-13` 阻塞式客户端库适配与替换（ClientHttpRequestFactory/ClientHttpRequest/ClientHttpResponse） → X01/S01
- `Z22-14` 响应式客户端连接器适配（ClientHttpConnector） → X01/S01
- `Z23-16` 监听式读转发布者的状态机（AbstractListenerReadPublisher） → X08/P02
- `Z24-05` 客户端按消息转换器认领读写体（readWithMessageConverters / writeWithMessageConverters） → X01/S04
- `Z24-06` 客户端 API 版本写入（ApiVersionInserter） → X01/S01
- `Z25-05` 请求上下文线程绑定（RequestContextHolder、RequestAttributes） → X14/S31
- `Z25-36` 上传请求解析策略（MultipartResolver、MultipartRequest） → X01/S01
- `Z28-05` HandlerAdapter 适配（supports / handle） → X01/S04
