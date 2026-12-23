# X04 对接：在 Spring Framework 里怎么写

[← 总览](../README.md) · [构形说明](../../../shapes/X04-integration.md)

> 由 `tools/arch_build.py` 生成，不要手改。源码 `v7.1.1 @ e800fef56002`。

**回答的问题**：外面有许多家（渠道、设备、客户端版本），格式、能力、版本各不相同，核心逻辑怎样只写一遍？

**一句话**：在边界上把差异抹平：格式不同就各自翻译成同一种内部表示；能力不同就先协商、缺的由框架兜底；版本不同就让接口只增不改、新老互相读得懂。核心逻辑只面对抹平之后的样子。

**选之前先问自己**：外面各家哪里不一样：说法和格式不一样（要翻成一种），能做的事不一样（要先问清、缺了兜底），还是新老版本不一样（接口要能长期只增不改）？

## 选写法

对上「需求里出现什么」那一列，就打开那一行的例子页，照它最后一节「照着写」写。

| 写法 | 需求里出现什么 | 别用的时候 | 照着写 | 这个框架里的实例 |
|---|---|---|---|---|
| **各家的报错翻成自家一套**<br>属于 S07 中立中间表示（Neutral Intermediate Representation） | 各渠道错误码、异常各不相同；业务只想知道能不能重试、是不是重复、结果明不明。<br>要抹平的是失败。业务按类别分支，不按渠道分支。 | 回调和请求报文也各不相同时，用「每家包一层适配器」。 | [各家异常翻成同一套异常（PersistenceExceptionTranslator）](S07-exception-translator.md) | [6 处](S07.md#各家的报错翻成自家一套) |
| **同一个值几处来源，按顺序取**<br>属于 S07 中立中间表示（Neutral Intermediate Representation） | 可以在系统默认、部门、租户好几处配置；各处键名写法不一样；下层覆盖上层；几种注解或配置文件写法都要认。<br>核心只问「这个键是多少」或只认一种定义，来源只管翻给它。 | 对方是主动推数据、要收发的外部系统，用「每家包一层适配器」。几种写法只是翻成一种定义、彼此不比先后时，只照例子页「每种来源一个翻译件」的部分，不抄逐层取值。 | [各处来的配置统一成按键取值（PropertySource）](S07-property-source.md) | [8 处](S07.md#同一个值几处来源按顺序取) |
| **每家包一层适配器，进出都翻**<br>属于 S07 中立中间表示（Neutral Intermediate Representation） | 接入多家支付、物流、短信渠道；每家字段、状态码、报文、SDK 都不同；内部只想处理一种订单。<br>外面是报文、回调或客户端库，业务逻辑两个方向都只写一遍。 | 只有一家且不打算换，直接调。只是异常不同，用第一种。 | [每家渠道包一层，业务只见一套（WebSocketSession）](S07-provider-adapter.md) | [18 处](S07.md#每家包一层适配器进出都翻) |
| **两边各报清单，求交挑一个**<br>属于 S06 能力协商与回退（Capability Negotiation + Fallback） | 对方说自己能收哪些，我方能出哪些；要挑一个双方都支持的格式或方式；都不支持要明确报错。<br>两边都有清单，结果随对方和这次请求而变。 | 只有对方「支不支持某个功能」这一个问题时，用下一种。 | [两边各报清单，求交定格式（AbstractMessageConverterMethodProcessor）](S06-media-type-negotiation.md) | [3 处](S06.md#两边各报清单求交挑一个) |
| **有能力走快路，没有走通用路**<br>属于 S06 能力协商与回退（Capability Negotiation + Fallback） | 有的渠道支持批量、有的只能一笔一笔；不支持时由平台用通用办法处理；老渠道不受影响。<br>只有实现方声明能不能，通用路一定做得成。 | 没有通用办法、不支持就办不了时，让它成为必填接口或直接拒绝。 | [有这个能力就用，没有走通用路（ZeroCopyHttpOutputMessage）](S06-optional-capability-interface.md) | [6 处](S06.md#有能力走快路没有走通用路) |
| **S29 可扩展接口契约** | 老客户端不能因为加了字段就坏；消息生产方和消费方不会同时升级；对账文件以后会加列。<br>新老版本长期并存，要靠接口只增不改让两边都读得懂。 | 只是挑这一次双方都支持的功能，用 S06。 | 这个框架里没有可照的例子，照 [规格卡](../../../shapes/S29-extensible-contract.md) 写 | 没有 |

## 需求里还带着别的事

- 多家怎么登记、按什么挑中哪一家 → [X01 插件：在 Spring Framework 里怎么写](../x1/README.md)
- 对方超时或限流，要退避重试、换备用渠道 → [X07 重试与升级：在 Spring Framework 里怎么写](../x7/README.md)
- 回调来了要按订单状态流转、挡住乱序 → [X08 状态机：在 Spring Framework 里怎么写](../x8/README.md)
- 配置取出来要缓存，改了以后让它失效 → [X17 缓存与失效：在 Spring Framework 里怎么写](../x17/README.md)
- 多步调用中途失败要撤销已做的几步 → [X05 步骤链与撤销：在 Spring Framework 里怎么写](../x5/README.md)

## 别和这些混

- 和 X01 插件：几乎总是一起用。X01 解决「多家怎么接」，X04 解决「接进来的东西怎么变成一个样」。
- S06 和 X07 的升级阶梯（S12）：S06 是事先知道对方不支持，换一条路；S12 是试了失败以后换更重的手段。

## 证据：这个框架里的全部实例

共 41 处，26 处贴合。「贴合」是固定流程、扩展点、检查三样都对得上；「部分」是缺一样，或者写法不同。每条实例有一张卡，带逐字源码。

- [S07 中立中间表示（Neutral Intermediate Representation）](S07.md)：贴合 20，部分 12
- [S06 能力协商与回退（Capability Negotiation + Fallback）](S06.md)：贴合 6，部分 3
- S29 可扩展接口契约（Extensible Interface Contract）：没有

## 主要归在别处，但也用到它

- [编程式注册（BeanRegistrar / BeanRegistry）](../x2/cases/Z01-26.md) `Z01-26` → X02/S32
- [事件发布与广播 ApplicationEventPublisher / ApplicationEventMulticaster](../x12/cases/Z04-13.md) `Z04-13` → X12/S20
- [监听方法调用模板 ApplicationListenerMethodAdapter（取参、条件、调用、返回值再发布）](../x5/cases/Z04-18.md) `Z04-18` → X05/P01
- [类加载期织入接口 LoadTimeWeaver 与各容器适配](../x1/cases/Z04-25.md) `Z04-25` → X01/S01
- [上下文的 AOT 刷新与初始化代码生成 ApplicationContextAotGenerator / refreshForAotProcessing](../x5/cases/Z04-30.md) `Z04-30` → X05/P01
- [缓存解析策略 CacheResolver / AbstractCacheResolver](../x1/cases/Z05-06.md) `Z05-06` → X01/S03
- [缓存键生成策略 KeyGenerator](../x1/cases/Z05-07.md) `Z05-07` → X01/S03
- [任务执行接口 TaskExecutor / AsyncTaskExecutor 及各家适配](../x1/cases/Z06-01.md) `Z06-01` → X01/S01
- [调度器接口 TaskScheduler 及各实现](../x1/cases/Z06-08.md) `Z06-08` → X01/S01
- [Quartz 作业实例化与数据注入（JobFactory / QuartzJobBean）](../x5/cases/Z06-20.md) `Z06-20` → X05/P01
- [类型转换器登记与匹配（GenericConversionService / ConverterRegistry）](../x1/cases/Z07-01.md) `Z07-01` → X01/S02
- [格式化器登记（Formatter / Printer / Parser → FormatterRegistry）](../x1/cases/Z07-03.md) `Z07-03` → X01/S02
- [校验器组合（Validator / SmartValidator 挂在 DataBinder 上）](../x12/cases/Z07-09.md) `Z07-09` → X12/S22
- [Bean Validation 引导装配（LocalValidatorFactoryBean / CustomValidatorBean）](../x1/cases/Z07-15.md) `Z07-15` → X01/S03
- [管理注解声明暴露面 @ManagedResource 系列 + JmxAttributeSource](../x3/cases/Z08-09.md) `Z08-09` → X03/S24
- [脚本语言接入接口 ScriptFactory](../x1/cases/Z08-14.md) `Z08-14` → X01/S01
- [代理实现选择（AopProxyFactory / AopProxy）](../x1/cases/Z09-07.md) `Z09-07` → X01/S03
- [响应式类型适配登记表（ReactiveAdapterRegistry）](../x1/cases/Z10-08.md) `Z10-08` → X01/S02
- [资源抽象接口表：Resource / AbstractResource](../x1/cases/Z11-06.md) `Z11-06` → X01/S01
- [参数值绑定扩展 SqlTypeValue / SqlValue（StatementCreatorUtils）](../x1/cases/Z15-03.md) `Z15-03` → X01/S01
- [SQL 异常翻译链 SQLExceptionTranslator](../x1/cases/Z15-11.md) `Z15-11` → X01/S04
- [按数据库分行的错误码表 sql-error-codes.xml / SQLErrorCodes](../x3/cases/Z15-12.md) `Z15-12` → X03/S05
- [命名参数来源接口 SqlParameterSource](../x1/cases/Z15-16.md) `Z15-16` → X01/S01
- [按数据库产品选元数据提供者 TableMetaDataProvider / CallMetaDataProvider](../x1/cases/Z15-19.md) `Z15-19` → X01/S01
- [主键递增器 DataFieldMaxValueIncrementer](../x1/cases/Z15-21.md) `Z15-21` → X01/S01
- [LOB / XML 存取的数据库差异层 LobHandler / SqlXmlHandler（已弃用）](../x1/cases/Z15-30.md) `Z15-30` → X01/S01
- [JPA 厂商适配接口 JpaVendorAdapter](../x1/cases/Z17-01.md) `Z17-01` → X01/S01
- [JPA 方言 JpaDialect（事务钩子与 JDBC 连接借用）](../x1/cases/Z17-02.md) `Z17-02` → X01/S01
- [OXM 编组接口 Marshaller / Unmarshaller](../x1/cases/Z17-13.md) `Z17-13` → X01/S01
- [ConnectionFactory 套层：Delegating / UserCredentials / TransactionAware](../x12/cases/Z18-11.md) `Z18-11` → X12/S41
- [监听适配器 MessageListenerAdapter / MessagingMessageListenerAdapter](../x5/cases/Z18-18.md) `Z18-18` → X05/P01
- [监听端点描述 JmsListenerEndpoint](../x1/cases/Z18-21.md) `Z18-21` → X01/S01
- [JMS 消息转换器 MessageConverter](../x1/cases/Z18-25.md) `Z18-25` → X01/S01
- [元数据提取登记表 MetadataExtractor / MetadataExtractorRegistry](../x1/cases/Z19-23.md) `Z19-23` → X01/S02
- [STOMP 连接两端心跳协商与无活动处置（客户端会话与中继）](../x16/cases/Z20-10.md) `Z20-10` → X16/S37
- [SockJS 客户端传输回退（SockJsClient / DefaultTransportRequest）](../x7/cases/Z20-34.md) `Z20-34` → X07/S12
- [编解码器的可选 HTTP 能力接口（HttpMessageEncoder/HttpMessageDecoder）](../x1/cases/Z22-05.md) `Z22-05` → X01/S01
- [阻塞式客户端库适配与替换（ClientHttpRequestFactory/ClientHttpRequest/ClientHttpResponse）](../x1/cases/Z22-13.md) `Z22-13` → X01/S01
- [响应式客户端连接器适配（ClientHttpConnector）](../x1/cases/Z22-14.md) `Z22-14` → X01/S01
- [监听式读转发布者的状态机（AbstractListenerReadPublisher）](../x8/cases/Z23-16.md) `Z23-16` → X08/P02
- [客户端按消息转换器认领读写体（readWithMessageConverters / writeWithMessageConverters）](../x1/cases/Z24-05.md) `Z24-05` → X01/S04
- [客户端 API 版本写入（ApiVersionInserter）](../x1/cases/Z24-06.md) `Z24-06` → X01/S01
- [请求上下文线程绑定（RequestContextHolder、RequestAttributes）](../x14/cases/Z25-05.md) `Z25-05` → X14/S31
- [上传请求解析策略（MultipartResolver、MultipartRequest）](../x1/cases/Z25-36.md) `Z25-36` → X01/S01
- [HandlerAdapter 适配（supports / handle）](../x1/cases/Z28-05.md) `Z28-05` → X01/S04
- [ResourceResolver 解析链（含版本、编码、WebJars、路径解析与对外 URL 反向解析）](../x12/cases/Z28-18.md) `Z28-18` → X12/S41
- [请求匹配条件契约（RequestCondition / RequestMappingInfo 的组合、匹配、比较）](../x1/cases/Z29-01.md) `Z29-01` → X01/S01
