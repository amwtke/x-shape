# X04 对接：在 Spring Boot 里怎么写

[← 总览](../README.md) · [构形说明](../../../shapes/X04-integration.md)

> 由 `tools/arch_build.py` 生成，不要手改。源码 `v4.2.1 @ 7d86639408f0`。

**回答的问题**：外面有许多家（渠道、设备、客户端版本），格式、能力、版本各不相同，核心逻辑怎样只写一遍？

**一句话**：在边界上把差异抹平：格式不同就各自翻译成同一种内部表示；能力不同就先协商、缺的由框架兜底；版本不同就让接口只增不改、新老互相读得懂。核心逻辑只面对抹平之后的样子。

**选之前先问自己**：外面各家哪里不一样：说法、格式、给信息的地方不一样（要翻成一种），能做的事或版本不一样（要先问清、缺了拒绝或降级），还是新老写法并存（旧的还得认一段时间）？

## 选写法

对上「需求里出现什么」那一列，就打开那一行的例子页，照它最后一节「照着写」写。

| 写法 | 需求里出现什么 | 别用的时候 | 照着写 | 这个框架里的实例 |
|---|---|---|---|---|
| **两边各有一串版本，取最新，功能逐个放行**<br>属于 S06 能力协商与回退（Capability Negotiation + Fallback） | 各家接口版本不一样；有的功能要新版本才有；对方版本太低时要拒绝或者少带一项，不能悄悄少做。<br>版本决定能做什么，要定一个版本再按功能判。 | 挑的是格式、要看对方偏好，或对方每次请求自报要哪种，用下一行。 | [两边版本取最新，功能逐个放行（ApiVersions）](S06-version-range.md) | [2 处](S06.md#两边各有一串版本取最新功能逐个放行) |
| **两边各报清单，求交挑一个**<br>属于 S06 能力协商与回退（Capability Negotiation + Fallback） | 对方说自己能收哪些格式，或每次请求指明要哪个格式、接口版本，我方能出哪些；要挑一个都支持的；没指定给默认；都不支持要报错。<br>两边都有清单，结果随对方和这次请求而变。 | 清单是版本号、挑完还要按功能判，用上一行。借的页遇到没声明就拒绝；需要默认格式时只在对方什么都没声明时给。 | 这里的写法和那边一样，照 [spring 的例子页](../../../archs/spring/x4/S06-media-type-negotiation.md) 写 | [2 处](S06.md#两边各报清单求交挑一个) |
| **有能力走快路，没有走通用路**<br>属于 S06 能力协商与回退（Capability Negotiation + Fallback） | 有的渠道支持批量、有的只能一笔一笔；不支持时由平台用通用办法做。<br>只有实现方声明能不能，通用路一定做得成。 | 没有通用办法、缺了就办不了时，直接拒绝，见第一行。 | 这个框架里没有实例，照 [spring 的例子页](../../../archs/spring/x4/S06-optional-capability-interface.md) 写 | 没有 |
| **几处给的连接信息翻成一种**<br>属于 S07 中立中间表示（Neutral Intermediate Representation） | 数据库、缓存、消息队列的地址和口令可能写在配置文件、由容器给、从注册中心拿；口令不能进日志。<br>一套地址账号整套来自一处，建连接的代码只认一种。 | 普通配置逐项覆盖，用「同一个值几处来源」。 | [几处给的连接信息翻成一个接口（ConnectionDetails）](S07-connection-info.md) | [2 处](S07.md#几处给的连接信息翻成一种) |
| **一份设置翻给几家库或服务器**<br>属于 S07 中立中间表示（Neutral Intermediate Representation） | 超时、证书、压缩只配一遍；换客户端库、服务器、监控后端都要生效；有的做不到要拒绝，有的提醒一声就行。<br>设置是我方的，翻的方向是往外给各家。 | 翻的是外面进来的报文，用「每家包一层适配器」。 | [一份设置翻给几家库：必须与尽量（HttpClientSettings）](S07-required-vs-best-effort.md) | [6 处](S07.md#一份设置翻给几家库或服务器) |
| **同一个值几处来源，按顺序取**<br>属于 S07 中立中间表示（Neutral Intermediate Representation） | 几个配置文件、环境变量、别家的变量名都能写同一项；键名写法不一样；谁盖谁要固定。<br>核心只问「这个键是多少」，来源只管翻给它。 | 地址口令要整套取，用连接信息那一行。借的页逐层取值，层次合成一份时照同样的固定次序。 | 这里的写法和那边一样，照 [spring 的例子页](../../../archs/spring/x4/S07-property-source.md) 写 | [6 处](S07.md#同一个值几处来源按顺序取) |
| **每家包一层适配器，翻成一种对象**<br>属于 S07 中立中间表示（Neutral Intermediate Representation） | 各家日志库、连接池、证书格式、接口风格不同，内部只处理一种；两种构建配置写法要变成同一个对象；各种请求和事件记成同一种记录；收发两种格式。<br>每种来源一个翻译件，核心只读中立对象。 | 只有异常不同，用下一行。借的页例子是支付渠道，取它的结构和规则。 | 这里的写法和那边一样，照 [spring 的例子页](../../../archs/spring/x4/S07-provider-adapter.md) 写 | [15 处](S07.md#每家包一层适配器翻成一种对象) |
| **各家的报错翻成自家一套**<br>属于 S07 中立中间表示（Neutral Intermediate Representation） | 各家库或渠道抛的错不一样；业务只想知道能不能重试、是什么类型的问题。<br>要抹平的只是失败。 | 正常报文也各不相同，用上一行。 | 这里的写法和那边一样，照 [spring 的例子页](../../../archs/spring/x4/S07-exception-translator.md) 写 | [2 处](S07.md#各家的报错翻成自家一套) |
| **改名或弃用，旧写法还能用一阵**<br>属于 S29 可扩展接口契约（Extensible Interface Contract） | 配置项、命令、字段改名了；升级后老配置要么照样生效要么告诉我哪里要改；新旧都写了听谁的；什么时候彻底删。<br>有明确的旧名到新名对应，过渡期有终点。 | 只是加新项、老数据缺它，用下一行。 | [配置项改名后旧写法怎么办（PropertiesMigrationReporter）](S29-renamed-config-keys.md) | [1 处](S29.md#改名或弃用旧写法还能用一阵) |
| **开放的名值设置，缺项补从严值**<br>属于 S29 可扩展接口契约（Extensible Interface Contract） | 接入方的设置以后会加项；老记录没有新项；带了不认识的扩展项不能让请求失败。<br>设置整包存取，长期只增不改。 | 项改了名，用上一行。 | 这个框架里没有实例，照 [spring-security 的例子页](../../../archs/spring-security/x4/S29-open-settings-map.md) 写 | 没有 |
| **S29 接口只增不改，带版本和长度** | 老客户端不能因为加了字段就坏；生产方和消费方不会同时升级；对账文件以后会加列。<br>新老程序长期并存，靠字段只追加让两边都读得懂。 | 只是挑这一次双方支持的功能，用 S06。 | 这个框架里没有可照的例子，照 [规格卡](../../../shapes/S29-extensible-contract.md) 写 | 没有 |

## 需求里还带着别的事

- 装了哪家的包就用哪家、按什么挑中哪一个 → [X01 插件：在 Spring Boot 里怎么写](../x1/README.md)
- 配置项很多，要用一张表声明、校验、报错指到哪一行 → [X03 表驱动：在 Spring Boot 里怎么写](../x3/README.md)
- 各家实现要自动收集、登记进来 → [X02 自注册与装配：在 Spring Boot 里怎么写](../x2/README.md)
- 配置改了要热更新，换失败留旧的 → [X06 先验后提交：在 Spring Boot 里怎么写](../x6/README.md)
- 对外部服务要有超时总期限、连接要定期探活 → [X16 期限与心跳：在 Spring Boot 里怎么写](../x16/README.md)

## 别和这些混

- 和 X01 插件：几乎总是一起用。X01 解决「多家怎么接」，X04 解决「接进来的东西怎么变成一个样」。
- S06 和 X07 的升级阶梯（S12）：S06 是事先知道对方不支持，换一条路；S12 是试了失败以后换更重的手段。

## 证据：这个框架里的全部实例

共 36 处，13 处贴合。「贴合」是固定流程、扩展点、检查三样都对得上；「部分」是缺一样，或者写法不同。每条实例有一张卡，带逐字源码。

- [S07 中立中间表示（Neutral Intermediate Representation）](S07.md)：贴合 10，部分 21
- [S06 能力协商与回退（Capability Negotiation + Fallback）](S06.md)：贴合 3，部分 1
- [S29 可扩展接口契约（Extensible Interface Contract）](S29.md)：贴合 0，部分 1

## 主要归在别处，但也用到它

- [按扩展名挑属性文件加载器（PropertySourceLoader）](../x1/cases/Z02-05.md) `Z02-05` → X01/S02
- [废弃和放错位置的配置键清单（InvalidConfigDataPropertyException）](../x3/cases/Z02-08.md) `Z02-08` → X03/S05
- [配置值带出处，报错指到文件行列（Origin / OriginProvider / OriginLookup）](../x1/cases/Z02-13.md) `Z02-13` → X01/S01
- [绑定结果的校验层与校验器清单（ValidationBindHandler）](../x12/cases/Z03-11.md) `Z03-11` → X12/S22
- [ServletContextInitializer 收集、裸 Bean 适配与去重排序（ServletContextInitializerBeans、@ServletRegistration、@FilterRegistration）](../x2/cases/Z05-05.md) `Z05-05` → X02/S32
- [弃用配置项迁移（PropertiesMigrationListener / PropertiesMigrationReporter）](../x3/cases/Z05-13.md) `Z05-13` → X03/S05
- [自动配置改名替换表（AutoConfigurationReplacements，.replacements 文件）](../x3/cases/Z06-04.md) `Z06-04` → X03/S05
- [@ServiceConnection 就地声明、收集并登记连接信息 Bean](../x2/cases/Z07-03.md) `Z07-03` → X02/S32
- [Docker 命令对象与唯一执行器（DockerCliCommand、DockerCli）](../x3/cases/Z07-09.md) `Z07-09` → X03/S24
- [服务标签微调个别容器的处理（org.springframework.boot.* 标签）](../x3/cases/Z07-10.md) `Z07-10` → X03/S05
- [属性声明的证书包登记与文件变更后整包重建（SslPropertiesBundleRegistrar）](../x6/cases/Z07-12.md) `Z07-12` → X06/S11
- [测试注解属性映射成配置属性（@PropertyMapping）](../x3/cases/Z08-06.md) `Z08-06` → X03/S28
- [可按位置读取的数据块接口 DataBlock（文件切片、字节数组、拼接出来的虚拟 zip）](../x1/cases/Z10-08.md) `Z10-08` → X01/S01
- [构建包引用的认领链（BuildpackResolvers）](../x1/cases/Z11-17.md) `Z11-17` → X01/S04
- [远程更新的客户端上传 ClassPathChangeUploader](../x7/cases/Z13-11.md) `Z13-11` → X07/NEW
- [jarmode 工具的命令表 Command / Runner](../x3/cases/Z13-20.md) `Z13-20` → X03/S24
- [层索引决定每个条目归哪层 IndexedLayers](../x3/cases/Z13-22.md) `Z13-22` → X03/S23
- [可用性状态到健康状态的全覆盖映射（AvailabilityStateHealthIndicator）](../x3/cases/Z16-11.md) `Z16-11` → X03/S30
- [JVM 与系统指标命名约定的挑选（旧的整套约定、新的单项约定、OpenTelemetry 开关）](../x1/cases/Z17-11.md) `Z17-11` → X01/S03
- [内嵌服务器接口表 WebServerFactory / WebServer](../x1/cases/Z19-01.md) `Z19-01` → X01/S01
- [转发请求头处理策略挑选（服务器原生 / 框架过滤器 / 不处理）](../x1/cases/Z19-17.md) `Z19-17` → X01/S03
- [出站地址过滤（InetAddressFilter 及各客户端库里的套层）](../x12/cases/Z22-09.md) `Z22-09` → X12/S22
- [OAuth2 客户端登记的装配：发现、公共厂商缺省、手填三种底子再叠属性（OAuth2ClientPropertiesMapper）](../x3/cases/Z23-05.md) `Z23-05` → X03/NEW
- [SAML2 依赖方登记的装配：元数据做底子再叠属性（Saml2RelyingPartyRegistrationConfiguration）](../x3/cases/Z23-06.md) `Z23-06` → X03/NEW
- [授权服务器：属性里的客户端登记表逐段校验后翻成仓库和设置（OAuth2AuthorizationServerPropertiesMapper）](../x3/cases/Z23-07.md) `Z23-07` → X03/NEW
