# X04 对接：在 Spring Cloud 里怎么写

[← 总览](../README.md) · [构形说明](../../../shapes/X04-integration.md)

> 由 `tools/arch_build.py` 生成，不要手改。源码 `2026.0.1（13 个仓库，各自的提交号见 data/zones.json）`。

**回答的问题**：外面有许多家（渠道、设备、客户端版本），格式、能力、版本各不相同，核心逻辑怎样只写一遍？

**一句话**：在边界上把差异抹平：格式不同就各自翻译成同一种内部表示；能力不同就先协商、缺的由框架兜底；版本不同就让接口只增不改、新老互相读得懂。核心逻辑只面对抹平之后的样子。

**选之前先问自己**：外面各家哪里不一样：说法、格式、给信息的地方不一样（要翻成一种），能做的事或版本不一样（要先问清、缺了拒绝或降级），还是新老写法并存（旧的还得认一段时间）？

## 选写法

对上「需求里出现什么」那一列，就打开那一行的例子页，照它最后一节「照着写」写。

| 写法 | 需求里出现什么 | 别用的时候 | 照着写 | 这个框架里的实例 |
|---|---|---|---|---|
| **两边各有一串版本，取最新，功能逐个放行**<br>属于 S06 能力协商与回退（Capability Negotiation + Fallback） | 各家接口版本不一样；有的功能要新版本才有；对方版本太低时要拒绝或者少带一项，不能悄悄少做。<br>版本决定能做什么，要定一个版本再按功能判。 | 挑的是格式、要看对方偏好，或对方每次请求自报要哪种，用下一行。 | 这个框架里没有实例，照 [spring-boot 的例子页](../../../archs/spring-boot/x4/S06-version-range.md) 写 | 没有 |
| **两边各报清单，求交挑一个**<br>属于 S06 能力协商与回退（Capability Negotiation + Fallback） | 对方说自己能收哪些格式，或每次请求指明要哪个格式、接口版本，我方能出哪些；要挑一个都支持的；没指定给默认；都不支持要报错。<br>两边都有清单，结果随对方和这次请求而变。 | 清单是版本号、挑完还要按功能判，用上一行。借的页遇到没声明就拒绝；需要默认格式时只在对方什么都没声明时给。 | 这个框架里没有实例，照 [spring 的例子页](../../../archs/spring/x4/S06-media-type-negotiation.md) 写 | 没有 |
| **有能力走快路，没有走通用路**<br>属于 S06 能力协商与回退（Capability Negotiation + Fallback） | 有的渠道支持批量、有的只能一笔一笔；不支持时由平台用通用办法做；某种中间件不带消息头，跟踪号、内容类型要塞进消息体带过去。<br>只有实现方声明能不能，通用路一定做得成。 中间件不带消息头时把头嵌进消息体也属这种，但那一例靠配置开启、不做探测，两端要配得一致；自己写时优先让实现方声明能力，只能靠配置时，嵌入格式要带标识、解不开要拒收。 | 没有通用办法、缺了就办不了时，直接拒绝，见第一行。 | 这里的写法和那边一样，照 [spring 的例子页](../../../archs/spring/x4/S06-optional-capability-interface.md) 写 | [1 处](S06.md#有能力走快路没有走通用路) |
| **几处给的连接信息翻成一种**<br>属于 S07 中立中间表示（Neutral Intermediate Representation） | 数据库、缓存、消息队列的地址和口令可能写在配置文件、由容器给、从注册中心拿；口令不能进日志。<br>一套地址账号整套来自一处，建连接的代码只认一种。 | 普通配置逐项覆盖，用「同一个值几处来源」。 | 这个框架里没有实例，照 [spring-boot 的例子页](../../../archs/spring-boot/x4/S07-connection-info.md) 写 | 没有 |
| **一份设置翻给几家库或服务器**<br>属于 S07 中立中间表示（Neutral Intermediate Representation） | 超时、证书、压缩只配一遍；换客户端库、服务器、监控后端都要生效；有的做不到要拒绝，有的提醒一声就行。<br>设置是我方的，翻的方向是往外给各家。 | 翻的是外面进来的报文，用「每家包一层适配器」。 | 这个框架里没有实例，照 [spring-boot 的例子页](../../../archs/spring-boot/x4/S07-required-vs-best-effort.md) 写 | 没有 |
| **同一个值几处来源，按顺序取**<br>属于 S07 中立中间表示（Neutral Intermediate Representation） | 几个配置文件、环境变量、别家的变量名都能写同一项；键名写法不一样；谁盖谁要固定。配置中心和本地配置要合成一份。<br>核心只问「这个键是多少」，来源只管翻给它。 来源在另一个进程（配置中心）时，中间表示还要能过网络：带顺序的来源列表加版本，格式版本由请求方指明。 | 地址口令要整套取，用连接信息那一行。借的页逐层取值，层次合成一份时照同样的固定次序。 | 这里的写法和那边一样，照 [spring 的例子页](../../../archs/spring/x4/S07-property-source.md) 写 | [1 处](S07.md#同一个值几处来源按顺序取) |
| **每家包一层适配器，翻成一种对象**<br>属于 S07 中立中间表示（Neutral Intermediate Representation） | 各支付渠道的回调字段、状态码、报文格式不同；各家日志库、连接池、证书格式、接口风格不同，内部只处理一种；两种构建配置写法要变成同一个对象；各种请求和事件记成同一种记录；收发两种格式；不同消息类型、不同协议的事件头、两套客户端库的对象要走同一段处理。<br>每种来源一个翻译件，核心只读中立对象。 几种消息类型挨个问翻译件、几种协议的头名前缀换成一套、两套客户端库的对象剥成同一种容器，也是这种；全都不认领要报错。 | 只有异常不同，用下一行。借的页例子是支付渠道，取它的结构和规则。 | 这里的写法和那边一样，照 [spring 的例子页](../../../archs/spring/x4/S07-provider-adapter.md) 写 | [3 处](S07.md#每家包一层适配器翻成一种对象) |
| **各入口的请求抄成只读视图，分流规则只认它**<br>属于 S07 中立中间表示（Neutral Intermediate Representation） | 网关转发、服务间调用、补单任务进来的请求对象各不相同；都要按灰度标记、会话粘住、接口版本挑处理节点。<br>中立对象只用来做决定和记指标，不往回翻成报文。 | 要翻成业务事件、还要往各家发，用「每家包一层适配器」。 | [各入口的请求先抄成一份请求视图（RequestData）](S07-request-view.md) | [1 处](S07.md#各入口的请求抄成只读视图分流规则只认它) |
| **几套注册系统的记录合成一种实例清单**<br>属于 S07 中立中间表示（Neutral Intermediate Representation） | 服务发现、负载均衡的节点清单来自几套系统；端口有好几个、加不加密没标清；个别记录坏了不能拖垮整批。<br>批量拉来的记录逐条翻，要定端口、加密这类缺省，翻不了的单条剔除。 | 只有一套来源、记录结构固定时直接用。 | [两套注册系统的记录翻成一种实例（DiscoveryClientUtils）](S07-registry-instance.md) | [1 处](S07.md#几套注册系统的记录合成一种实例清单) |
| **各家的报错翻成自家一套**<br>属于 S07 中立中间表示（Neutral Intermediate Representation） | 各家库或渠道抛的错不一样；业务只想知道能不能重试、是什么类型的问题。<br>要抹平的只是失败。 | 正常报文也各不相同，用上一行。 | 这个框架里没有实例，照 [spring 的例子页](../../../archs/spring/x4/S07-exception-translator.md) 写 | 没有 |
| **改名或弃用，旧写法还能用一阵**<br>属于 S29 可扩展接口契约（Extensible Interface Contract） | 配置项、命令、字段改名了；升级后老配置要么照样生效要么告诉我哪里要改；新旧都写了听谁的；什么时候彻底删。<br>有明确的旧名到新名对应，过渡期有终点。 | 只是加新项、老数据缺它，用下一行。 | 这个框架里没有实例，照 [spring-boot 的例子页](../../../archs/spring-boot/x4/S29-renamed-config-keys.md) 写 | 没有 |
| **开放的名值设置，缺项补从严值**<br>属于 S29 可扩展接口契约（Extensible Interface Contract） | 接入方的设置以后会加项；老记录没有新项；带了不认识的扩展项不能让请求失败。<br>设置整包存取，长期只增不改。 | 项改了名，用上一行。 | 这个框架里没有实例，照 [spring-security 的例子页](../../../archs/spring-security/x4/S29-open-settings-map.md) 写 | 没有 |
| **消息带上写入方的版本号，读的人按引用取定义**<br>属于 S29 可扩展接口契约（Extensible Interface Contract） | 消息队列的生产方和消费方不同时升级；旧消费方要能读新消息，新消费方要能读积压的旧消息。<br>数据跨进程、写完过一阵才读，读的人要知道写入时的定义才读得对（如编码里不带字段名）。 | 消息自带字段名（如 JSON）、只会追加字段，用「接口只增不改」；只是整包名值设置缺项补缺省，用「开放的名值设置」。 | [消息自带写它用的格式版本（AvroSchemaRegistryClientMessageConverter）](S29-versioned-message.md) | [1 处](S29.md#消息带上写入方的版本号读的人按引用取定义) |
| **S29 接口只增不改，带版本和长度** | 老客户端不能因为加了字段就坏；生产方和消费方不会同时升级；对账文件以后会加列。<br>新老程序长期并存，靠字段只追加让两边都读得懂。 | 只是挑这一次双方支持的功能，用 S06；读旧数据必须先拿到写入时那一版定义，用「消息带上写入方的版本号」。 | 这个框架里没有可照的例子，照 [规格卡](../../../shapes/S29-extensible-contract.md) 写 | 没有 |

## 需求里还带着别的事

- 装了哪家的包就用哪家、按什么挑中哪一个 → [X01 插件：在 Spring Cloud 里怎么写](../x1/README.md)
- 各家实现要自动收集、登记进来 → [X02 自注册与装配：在 Spring Cloud 里怎么写](../x2/README.md)
- 配置项很多，要声明、校验、报错指到哪一行 → [X03 表驱动：在 Spring Cloud 里怎么写](../x3/README.md)
- 配置改了要热更新，换失败留旧的 → [X06 先验后提交：在 Spring Cloud 里怎么写](../x6/README.md)
- 下游失败要熔断、给兜底返回 → [X07 重试与升级：在 Spring Cloud 里怎么写](../x7/README.md)
- 对外部服务要有超时总期限、连接要定期探活 → [X16 期限与心跳：在 Spring Cloud 里怎么写](../x16/README.md)

## 别和这些混

- 和 X01 插件：几乎总是一起用。X01 解决「多家怎么接」，X04 解决「接进来的东西怎么变成一个样」。
- S06 和 X07 的升级阶梯（S12）：S06 是事先知道对方不支持，换一条路；S12 是试了失败以后换更重的手段。

## 证据：这个框架里的全部实例

共 8 处，2 处贴合。「贴合」是固定流程、扩展点、检查三样都对得上；「部分」是缺一样，或者写法不同。每条实例有一张卡，带逐字源码。

- [S07 中立中间表示（Neutral Intermediate Representation）](S07.md)：贴合 2，部分 4
- [S06 能力协商与回退（Capability Negotiation + Fallback）](S06.md)：贴合 0，部分 1
- [S29 可扩展接口契约（Extensible Interface Contract）](S29.md)：贴合 0，部分 1

## 主要归在别处，但也用到它

- [服务发现接口（DiscoveryClient / ReactiveDiscoveryClient）](../x1/cases/Z01-01.md) `Z01-01` → X01/S01
- [变更通知提取链（PropertyPathNotificationExtractor / CompositePropertyPathNotificationExtractor）](../x1/cases/Z05-01.md) `Z05-01` → X01/S04
- [函数目录：按名字登记和查找函数（FunctionCatalog / FunctionRegistry / FunctionRegistration）](../x1/cases/Z10-01.md) `Z10-01` → X01/S02
- [调用包装器的固定步骤：按声明类型转入参、调用、转出参（FunctionInvocationWrapper）](../x5/cases/Z10-06.md) `Z10-06` → X05/P01
- [响应体编解码器：MessageBodyDecoder / MessageBodyEncoder 按 Content-Encoding 查表](../x1/cases/Z14-07.md) `Z14-07` → X01/S02
- [熔断与回退：SpringCloudCircuitBreakerFilterFactory（回退地址、异常头）](../x7/cases/Z14-08.md) `Z14-08` → X07/NEW
- [健康状态汇总成 Eureka 实例状态（EurekaHealthCheckHandler）](../x12/cases/Z21-02.md) `Z21-02` → X12/S22
- [Eureka HTTP 传输客户端的三选一（Jersey、WebClient、RestClient）](../x1/cases/Z21-03.md) `Z21-03` → X01/S03
- [参数注解处理器登记表（SpringMvcContract + AnnotatedParameterProcessor）](../x1/cases/Z22-05.md) `Z22-05` → X01/S02
- [远程事件类型的登记与反序列化（@RemoteApplicationEventScan、BusJacksonMessageConverter）](../x2/cases/Z28-04.md) `Z28-04` → X02/S32
- [模式登记客户端接口 SchemaRegistryClient](../x1/cases/Z28-06.md) `Z28-06` → X01/S01
- [秘密取值器接口表与登记前后钩子（SecretBackendMetadata / LeasingSecretBackendMetadata）](../x1/cases/Z30-03.md) `Z30-03` → X01/S01
