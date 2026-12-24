# 规格卡以外的新写法：Spring Boot 里的全部实例

[← X12 钩子](README.md)

> 由 `tools/arch_build.py` 生成，不要手改。源码 `v4.2.1 @ 7d86639408f0`。

共 19 处。点实例名看它的卡片：说明、逐字源码、归类依据。要写代码，看每种写法下面列的例子页。

## 平台给默认、各方再改：默认能盖，各方撞了就报错

平台给默认配置，业务方能改；按环境、按模块往客户端、服务器、缓存上加设置；「我配的怎么没生效」；自己给了整个对象就别再动它；「配置文件里设的和代码里设的到底听谁」「两个模块改了同一项怎么办」「这几项谁都不许改」「这个超时到底是谁配的」「每个请求都要带签名」。 别用的时候：连平台默认也不许盖：看「只加不覆盖」那行。对象已在被请求共用：整套新建再换引用，不要就地改。要拦下整件事：用 S22。

照着写：[平台默认能盖，各方撞了就报错（XxxBuilderCustomizer）](NEW-defaults-first-user-last.md)

**贴合（13）**

| 实例 | 解决什么 | 写错了谁来拦 |
|---|---|---|
| [环境后处理器链（EnvironmentPostProcessor，由 EnvironmentPostProcessorApplicationListener 调用）](cases/Z02-11.md) `Z02-11` | 上下文创建前，让各模块按固定次序增删改 Environment 里的属性源（云平台变量、JSON、随机值、系统环境、配置文件）。 | 启动时：实例化失败抛异常；次序只靠各自的 order 常量约定，依赖颠倒无人查。 |
| [结构化日志成员定制链（StructuredLoggingJsonMembersCustomizer）](cases/Z04-14.md) `Z04-14` | 在格式自带的 JSON 成员之后，让配置和扩展代码增删改名。 | 启动时：实例化失败在创建格式化器时抛错。按事件类型不过滤（调用处用 LambdaSafe 的 allowAll），泛型写成别的事件类型的定制器照样被调用，没有人拦。 |
| [按泛型参数挑回调的安全调用（LambdaSafe）](cases/Z05-11.md) `Z05-11` | 同一个回调接口带泛型，只应调到处理得了当前对象的那些实现；lambda 擦掉了泛型时也不能因类型不符而崩。 | 运行时：类型不匹配的回调静默跳过（lambda 情况只有 debug 日志）。 |
| [测试上下文定制器的接入与相等约定（ContextCustomizer）](cases/Z08-02.md) `Z08-02` | Boot 的各项测试功能（过滤器、属性映射、导入、条件报告等）要在 refresh 之前改上下文，并且改法不同的测试不能共用缓存的上下文。 | 无，仅约定：没写 equals、hashCode 时没有任何检查，结果只是相同配置的测试各建一份上下文。 |
| [gRPC 服务端与通道构建器定制链 GrpcServerBuilderCustomizers / GrpcChannelBuilderCustomizers](cases/Z18-06.md) `Z18-06` | 编解码注册表、执行器、属性和用户回调都要改同一个 gRPC 构建器，先后决定谁能覆盖谁。 | 启动时或建通道时：属性里健康检查服务名与已有配置冲突时断言失败；ServiceConfig 的互斥项在属性绑定构造记录时抛异常；泛型不符的回调由 LambdaSafe 跳过。 |
| [WebServerFactoryCustomizer 按序就地改工厂（及各种同流程的 Customizer）](cases/Z19-07.md) `Z19-07` | 服务器起来之前让配置属性和使用者改端口、SSL、阈值等。 | 泛型不匹配的由 LambdaSafe 静默跳过（类实现按泛型过滤时连日志都没有，只有 lambda 引起的类型转换异常记调试日志）；其余无检查。 |
| [Tomcat 定制接口与固定装配次序（连接器、协议处理器、上下文、服务器）](cases/Z19-08.md) `Z19-08` | 属性覆盖不到的地方，让使用者直接改 Tomcat 的原生对象。 | 协议处理器定制器按泛型匹配，不匹配跳过；其余无检查。 |
| [NettyServerCustomizer：每个定制返回一个新的 HttpServer 串下去](cases/Z20-07.md) `Z20-07` | HttpServer 是不可变式的配置对象，定制要能整个替换它。 | 编译器：必须返回 HttpServer。返回时丢掉前面配置无人查。 |
| [各种 Customizer：容器按次序收集、依次改同一个对象（RestClientCustomizer、WebClientCustomizer、CodecCustomizer 等）](cases/Z22-05.md) `Z22-05` | 框架造客户端、编解码器、消息转换器清单、测试客户端时，让各模块往上加配置。接口：RestClientCustomizer、WebClientCustomizer、RestTemplateCustomizer、CodecCustomizer、ClientHttpMessageConvertersCustomizer、ServerHttpMessageConvertersCustomizer、RestDocsMockMvcConfigurationCustomizer、RestDocsWebTestClientConfigurationCustomizer、RestTestClientBuilderCustomizer、WebTestClientBuilderCustomizer。 | 编译器查方法签名。两个定制器改同一项时后者覆盖，没有冲突检查。 |
| [MongoDB 客户端设置定制次序（MongoClientSettingsBuilderCustomizer）](cases/Z27-08.md) `Z27-08` | 连接串、SSL、UUID 表示、指标监听、Netty 传输都要改同一份 MongoClientSettings，且不能盖掉用户自己定的传输设置。 | 运行时/启动时（建客户端时）：SSL 包带了协议或密码套件选项抛 IllegalStateException。定义了 MongoClientSettings bean 时，连接串和 SSL 要由使用者自己放进设置。后执行的覆盖先执行的，无冲突检查。 |
| [Elasticsearch Rest5Client 定制器的多回调点分发（Rest5ClientBuilderCustomizer）](cases/Z27-09.md) `Z27-09` | REST 客户端的几个内部构建器（客户端、HTTP、请求、连接池、连接）是在不同时机回调的，一个定制器接口要能分别改到它们。 | 编译器检查类型；覆盖属性设置不提示。 |
| [缓存管理器定制器按泛型类型收集套用（CacheManagerCustomizers）](cases/Z28-02.md) `Z28-02` | 不同缓存实现的管理器类型不同，使用者的定制器只该作用到自己声明的那一种管理器上。 | 编译器限定泛型上界为 CacheManager；类型和实际管理器对不上时静默跳过（类实现连日志都没有，只有 lambda 引起的类型转换异常记调试日志），没有任何报错。NoOpCacheConfiguration 不调用定制器。 |
| [序列化库 Builder 的定制链：内置属性定制器排在 0，使用者的排后覆盖（Jackson 3 / Jackson 2 / Gson / kotlinx）](cases/Z28-10.md) `Z28-10` | 序列化器要先套上 spring.* 属性和收集到的模块，使用者还要能在此之上改任何设置。 | 属性里写的命名策略常量名找不到时启动时断言失败；定制器之间改同一项无人检查，后改者胜；使用者把顺序标成小于 0 时反而会被内置属性覆盖。用户自己定义了 Builder bean 时框架这条链静默不走；只定义 Mapper bean 时缺省 Mapper 不建，但注入框架的 Builder 仍会走链。 |


## 往同一个对象上只加不覆盖

各模块往上加请求头、加配置，但谁都不许改掉别人或调用方已经写好的值。 别用的时候：业务方要能改默认值：看上一行。

**贴合（1）**

| 实例 | 解决什么 | 写错了谁来拦 |
|---|---|---|
| [请求发出前的定制（RestTemplateBuilderClientHttpRequestInitializer / RestTemplateRequestCustomizer）](cases/Z22-07.md) `Z22-07` | 认证头、默认请求头和自定义改动要落到每一个请求上，且不盖掉调用方自己写的头。 | 泛型对不上的定制器由 LambdaSafe 静默跳过。定制器里覆盖请求头没人拦。 |


## 前一个改完交给下一个接着改（回调返回新值）

某个模块可能整个换掉这个对象；对象不可改、每一步产出一个新的；发出前依次改写（补字段、加密、换格式）。 别用的时候：只往上添东西（包括发请求前加签名头、不许盖别人的）：看上面两行。回调要能拒绝：用 S22。

**贴合（3）**

| 实例 | 解决什么 | 写错了谁来拦 |
|---|---|---|
| [健康分组后处理与存活就绪探针分组（HealthEndpointGroupsPostProcessor）](cases/Z16-08.md) `Z16-08` | 别的功能要在分组表建好后加组、改组，例如自动补上 liveness、readiness 两组和主端口上的探针路径。 | 编译器：返回类型固定；对返回内容没有检查。 |
| [NettyRouteProvider：按序登记路由，最后兜底给主处理器](cases/Z20-08.md) `Z20-08` | 同一个端口上除了 Web 应用还要挂别的路径（如 RSocket 的 WebSocket）。 | 无：路径重叠时先登记者先匹配（匹配在 Reactor Netty 里，推断），没有冲突检查。 |
| [构建器定制器可接力替换整个对象（ClientHttpRequestFactoryBuilderCustomizer / ClientHttpConnectorBuilderCustomizer）](cases/Z22-04.md) `Z22-04` | 构建器是不可变的，定制只能返回一个新的，要让多个模块依次接力。 | 编译器查泛型。类型对不上的定制器静默跳过，不报错；返回 null 没有检查。 |


## 各家各出一份，框架收齐再合并使用

信息页、菜单、接口清单由各模块各报一段；汇总后统一展示；同名了以谁为准。 别用的时候：后一个依赖前一个：用接力那行。只给过与不过：用 S22。

**贴合（2）**

| 实例 | 解决什么 | 写错了谁来拦 |
|---|---|---|
| [信息贡献者的收集与合并 InfoContributor / Info.Builder](cases/Z15-07.md) `Z15-07` | info 端点的内容由各模块各添一段，加一项信息不改端点。 | 编译器只管方法签名。两家写同一个键时后写的静默覆盖；任何一家抛异常，整次读取失败。 |
| [请求映射描述的收集 MappingDescriptionProvider](cases/Z15-17.md) `Z15-17` | 各 Web 栈的映射登记处互不相同，各出一份描述，端点按名字拼在一起。 | 编译器只管两个方法。两家用同一个名字时后者静默覆盖。 |

