# X01 插件：在 Spring Framework 里怎么写

[← 总览](../README.md) · [构形说明](../../../shapes/X01-plugin.md)

> 由 `tools/arch_build.py` 生成，不要手改。源码 `v7.1.1 @ e800fef56002`。

**回答的问题**：同一件事有多种做法或多个提供方，怎样接进来，每次用哪一个？

**一句话**：框架定一个接口，各家各写一份实现并登记在册；每次请求来了，框架按固定的规则选出一家，只通过接口调用它。加一家只加一份实现，不改调用方。

**选之前先问自己**：这次换掉的是一个操作、一组操作还是带固定步骤的流程？调用时手里有没有一个说明找谁的键？

## 选写法

对上「需求里出现什么」那一列，就打开那一行的例子页，照它最后一节「照着写」写。

| 写法 | 需求里出现什么 | 别用的时候 | 照着写 | 这个框架里的实例 |
|---|---|---|---|---|
| **接口里必做的抽象、可选的给默认实现**<br>属于 S01 接口表（Ops Table） | 每个渠道（供应商、数据来源）都要支持这一组操作；有的操作个别家不用管；主流程不想知道对面是哪家。<br>同一组有两个以上操作，各家做法不同；可选的那几个有说得清的默认行为。 | 只有一个操作：传单方法接口。主流程的步骤顺序也要各家一致：用抽象基类。按请求里的编码挑哪一家：还要看 S02。 | [用接口表接不同来源的参数（SqlParameterSource）](S01-sql-parameter-source.md) | [45 处](S01.md#接口里必做的抽象可选的给默认实现) |
| **抽象基类走完主流程，子类只填空**<br>属于 S01 接口表（Ops Table） | 步骤和顺序由平台定，查不到、出错、兜底的处理必须一致，各类型只填自己那一步。<br>主流程有好几步且不许实现者改动。 | 只是几个互不相干的操作：用接口加默认方法，别为复用代码硬套基类。还要按请求里的编码挑哪个子类：另加 S02。 | [基类走完主流程，子类只管查文本（MessageSource）](S01-message-source.md) | [9 处](S01.md#抽象基类走完主流程子类只填空) |
| **可选能力另开子接口，探到了才用**<br>属于 S01 接口表（Ops Table） | 有的渠道支持批量下发、流式这类更省的做法，有的不支持；支持的走快路，不支持的走通用办法也能做完。<br>能力是少数实现才有的，没有它也有通用办法能做完。 | 缺省行为写得出来：直接写默认方法。不支持时没有通用办法、只能拒绝（如部分退款）：用第一种，默认方法里明确报「不支持」。 | [有这个能力就用，没有走通用路（ZeroCopyHttpOutputMessage）](../x4/S06-optional-capability-interface.md) | [8 处](S01.md#可选能力另开子接口探到了才用) |
| **只有一步可换，传一个单方法接口**<br>属于 S01 接口表（Ops Table） | 流程都一样，只有一步怎么算（怎么转成对象、什么情况重试、名字怎么解析）不同；调用时传进来或装配时换掉。<br>可换的只有一个操作，不需要登记表。 | 可换操作两个以上，或要按编码在多家里挑。 | [只有一步可换，就传个单方法接口（RowMapper）](S01-single-method-callback.md) | [25 处](S01.md#只有一步可换传一个单方法接口) |
| **按键精确查表，重复和查不到都报错**<br>属于 S02 注册与匹配表（Registry + Match Table） | 按渠道编码、消息类型、单据类型分别处理；以后不断接新的；编码重复要报错，不认识的编码不能乱走。<br>键是一个明确的值，一个键只该有一个处理方。订单、支付这类走错一家就出事的，默认用这一行。 | 要允许换掉内置项、键是模式或类型层次、键要从上下文取：看下面三行。请求里没有键：用 S04。 | [键重复、查不到都报错（SubProtocolWebSocketHandler）](S02-sub-protocol-handler.md) | [7 处](S02.md#按键精确查表重复和查不到都报错) |
| **键从上下文或配置来，再查表选目标**<br>属于 S02 注册与匹配表（Registry + Match Table） | 按租户、区域连不同的库；业务代码不传参数指明用哪个；配置里写名字指定用哪个，没写用默认那个。<br>调用链很深、不想层层传参，或由部署配置指名。 | 键就在请求参数里：直接传参查表，不要藏进线程变量。 | [按当前上下文的键选目标库（AbstractRoutingDataSource）](S02-routing-data-source.md) | [7 处](S02.md#键从上下文或配置来再查表选目标) |
| **一个请求能对上多条，按固定规则挑最具体的**<br>属于 S02 注册与匹配表（Registry + Match Table） | 有通配和精确两种规则，精确的优先；按异常类型找最近的处理方法；处理方法旁边标注自己管什么，启动时自动收集。<br>键是路径模式、类型层次或一组条件。谁优先要写死在代码里，不能靠登记或遍历顺序（框架里有按遍历顺序取第一个的，别照抄）。 | 键是单个精确值：用第一种，别引入优先级。 | [注解方法自动进查找表（AbstractHandlerMethodMapping）](S02-handler-method-mapping.md) | [11 处](S02.md#一个请求能对上多条按固定规则挑最具体的) |
| **内置一套，使用方按同一个键换掉几项**<br>属于 S02 注册与匹配表（Registry + Match Table） | 系统自带默认处理方式，某个项目或客户要换掉其中一两种，其余照旧。<br>每个类别都有内置实现，覆盖是预期内的事。 | 没有内置项：重复就是错，用第一种。每个租户各换各的：每租户一张表。 | [内置一套，按同一个键换掉某几项（DefaultSockJsService）](S02-overridable-defaults.md) | [11 处](S02.md#内置一套使用方按同一个键换掉几项) |
| **启动时定一个，有默认，可整个换掉**<br>属于 S03 可切换策略（Switchable Policy） | 「默认这样处理，个别项目要能换一种」「配置里选用哪套」，如缓存挂了是报错还是降级、用内存实现还是外部服务。<br>一套系统同一时刻只要一种做法，启动时由配置或装配代码定下，运行中不换。 | 要在后台在线切换：看「运行中按名字切换」那一行。不同调用点要不同实现：看「每个使用点可另点一个」。 | [一个默认实现占位，启动时整个换掉（CacheErrorHandler）](S03-default-slot.md) | [26 处](S03.md#启动时定一个有默认可整个换掉) |
| **全局缺省，每个使用点可另点一个**<br>属于 S03 可切换策略（Switchable Policy） | 「大部分接口用通用算法，这几个单独指定」「这个查询的缓存键要带租户」。<br>有一个全局缺省，个别操作在声明处按名字或按类点另一个实现。 | 所有调用点总是一起换：用「启动时定一个」。要运行中换：看「运行中按名字切换」。 | [全局缺省策略，单处可按名换（KeyGenerator）](S03-key-generator.md) | [5 处](S03.md#全局缺省每个使用点可另点一个) |
| **没指定就按装了哪个依赖来挑**<br>属于 S03 可切换策略（Switchable Policy） | 「装了哪家 SDK 就用哪家」「不配置也要能跑」，不同部署包带的库不一样。<br>几个实现分别依赖不同的库或运行环境，希望零配置能启动，显式指定优先。 | 选错一家会出钱或合规问题：必须显式指定。部署包固定只带一个实现：直接写死。 | [没指定就按依赖探测缺省实现（DefaultRestClientBuilder）](S03-classpath-detect.md) | [6 处](S03.md#没指定就按装了哪个依赖来挑) |
| **运行中按名字切换，出错退回默认**<br>属于 S03 可切换策略（Switchable Policy） | 「运营在后台换算法，不停服」「按租户配置策略」「新算法有问题马上退回旧的」。<br>多种算法对同一输入都能给出合法结果，需要在线切换、审计、自动回退。 | 只在部署时定一次：用「启动时定一个」。按输入里的类型字段决定用谁：用 S02 注册与匹配表。 | 这个框架里没有可照的例子，照 [规格卡](../../../shapes/S03-switchable-policy.md) 写 | 没有 |
| **先问谁能接，再让他做**<br>属于 S04 认领链（Claim Chain） | 「谁支持谁来」「一个处理者管一类或符合某条件的东西」，看类型或定义就知道归谁。<br>认不认只看稳定的东西，和怎么做能分开；结果可以缓存，启动时能查漏。 | 认不认要看本次请求的数据或得先解析一遍：用「挨个直接试」。输入带明确类型字段、一个值对一个处理器：按键查表（S02 注册与匹配表）。 | [先问谁支持再处理，并记住结果（HandlerMethodArgumentResolverComposite）](S04-argument-resolver-composite.md) | [11 处](S04.md#先问谁能接再让他做) |
| **挨个直接试，认不了就换下一个**<br>属于 S04 认领链（Claim Chain） | 「依次尝试几种识别方式」「先查 A，没有再查 B」「按优先级匹配，命中就停」。<br>要各家看了输入才知道认不认，认得就顺手给出结果。 | 认和做能分开且要缓存：用「先问谁能接」。一级级用更贵的手段解决同一件事：用 S12 升级阶梯。 | [挨个试，返回空就换下一个（ProtocolResolver）](S04-protocol-resolver.md) | [22 处](S04.md#挨个直接试认不了就换下一个) |
| **出错后挨个问谁能处理这个错误**<br>属于 S04 认领链（Claim Chain） | 「各渠道错误码翻成统一错误」「不同异常不同回应」「个别商户的错误特殊处理，其余走通用」。<br>已经出了错，按异常或状态找第一个认领的翻译器或处理器，都不认要有兜底并保留原错。 | 出错后要重试或换通道：用 x7 重试或 S12 升级阶梯。只有几个错误码：写一个 switch。 | [出错后挨个问谁能翻译（SQLExceptionTranslator）](S04-error-translation-chain.md) | [6 处](S04.md#出错后挨个问谁能处理这个错误) |

## 需求里还带着别的事

- 实现清单要自动收齐，不想手工列 → [向容器按类型要一遍，排好序串成链（WebHttpHandlerBuilder）](../x2/S32-collect-by-type.md)
- 各家代码一样，只是费率、限额这些参数不同 → [X03 表驱动：在 Spring Framework 里怎么写](../x3/README.md)
- 各家的返回格式、错误码要统一成一种 → [各家异常翻成同一套异常（PersistenceExceptionTranslator）](../x4/S07-exception-translator.md)
- 调用对方失败要过一会儿再试 → [X07 重试与升级：在 Spring Framework 里怎么写](../x7/README.md)
- 先落单再调渠道，结果不明时单据停在哪个状态 → [X08 状态机：在 Spring Framework 里怎么写](../x8/README.md)
- 不是挑一家，而是每一家都要过一遍 → [X12 钩子：在 Spring Framework 里怎么写](../x12/README.md)
- 一串处理者每个都要过一遍（过滤、拦截、通知） → [X12 钩子：在 Spring Framework 里怎么写](../x12/README.md)
- 换实现时要等在途请求做完 → [S16 关闸排空（Gate and Drain）：Spring Framework 里的全部实例](../x10/S16.md)
- 调用失败要隔一会儿再试 → [X07 重试与升级：在 Spring Framework 里怎么写](../x7/README.md)

## 别和这些混

- 和 X12 钩子：插件是「选一家来做」，钩子是「每一家都要过一遍」。
- 和 X03 表驱动：各家要写各自的代码，用插件；各家只是参数不同，用表。
- 和 X04 对接：X01 管怎么接进来，X04 管接进来以后格式、能力、版本的差异怎么抹平，两者常一起用。
- S02 和 S04：看「归谁」的判断写在哪。钥匙是登记时声明的数据、由引擎查表，用 S02（能查重、能列清单、和登记先后无关）；每家自己写一段判断、引擎挨个问，用 S04。两段式的，外层 S02、里层 S04。

## 证据：这个框架里的全部实例

共 199 处，117 处贴合。「贴合」是固定流程、扩展点、检查三样都对得上；「部分」是缺一样，或者写法不同。每条实例有一张卡，带逐字源码。

- [S01 接口表（Ops Table）](S01.md)：贴合 56，部分 31
- [S02 注册与匹配表（Registry + Match Table）](S02.md)：贴合 29，部分 7
- [S03 可切换策略（Switchable Policy）](S03.md)：贴合 0，部分 37
- [S04 认领链（Claim Chain）](S04.md)：贴合 32，部分 7

## 主要归在别处，但也用到它

- [扫描候选判定链（排除过滤器 → 包含过滤器 → 条件 → 结构检查）](../x12/cases/Z03-02.md) `Z03-02` → X12/S22
- [BeanFactory 的建立与装载（refreshBeanFactory：可重刷型与一次性型）](../x5/cases/Z04-04.md) `Z04-04` → X05/P01
- [按名字取缓存 CacheManager / AbstractCacheManager](../x17/cases/Z05-04.md) `Z05-04` → X17/S38
- [触发器与自我重排 Trigger / ReschedulingRunnable](../x11/cases/Z06-09.md) `Z06-09` → X11/S57
- [校验器组合（Validator / SmartValidator 挂在 DataBinder 上）](../x12/cases/Z07-09.md) `Z07-09` → X12/S22
- [错误码分级展开（MessageCodesResolver）](../x3/cases/Z07-11.md) `Z07-11` → X03/S50
- [通知适配器登记表（AdvisorAdapterRegistry）](../x4/cases/Z09-02.md) `Z09-02` → X04/S07
- [异步方法执行支撑（AsyncExecutionAspectSupport）](../x11/cases/Z09-20.md) `Z09-20` → X11/S18
- [属性源适配：PropertySource](../x4/cases/Z11-01.md) `Z11-01` → X04/S07
- [实现自动发现与实例化：SpringFactoriesLoader](../x2/cases/Z11-11.md) `Z11-11` → X02/S32
- [字节缓冲的中立表示：DataBuffer 与 DataBufferFactory](../x4/cases/Z11-15.md) `Z11-15` → X04/S07
- [节点字节码生成契约 isCompilable / generateCode（SpelCompiler、CodeFlow、Compilable 访问器）](../x4/cases/Z14-11.md) `Z14-11` → X04/S06
- [保存点与嵌套事务（SavepointManager / AbstractTransactionStatus）](../x5/cases/Z16-04.md) `Z16-04` → X05/S09
- [事务边界模板（TransactionAspectSupport / TransactionTemplate / TransactionalOperator / AspectJ 切面）](../x5/cases/Z16-06.md) `Z16-06` → X05/S09
- [多种事务注解翻成一种属性（TransactionAnnotationParser）](../x4/cases/Z16-09.md) `Z16-09` → X04/S07
- [持久层异常翻译（PersistenceExceptionTranslator → DataAccessException）](../x4/cases/Z16-16.md) `Z16-16` → X04/S07
- [JCA 消息端点的事务投递（AbstractMessageEndpointFactory / TransactionFactory）](../x5/cases/Z16-19.md) `Z16-19` → X05/S09
- [持久化单元归一 DefaultPersistenceUnitManager](../x4/cases/Z17-05.md) `Z17-05` → X04/S07
- [受管类型扫描收集（PersistenceManagedTypes / scanPackages）](../x2/cases/Z17-07.md) `Z17-07` → X02/S32
- [监听资源缓存级别 CACHE_*](../x17/cases/Z18-05.md) `Z18-05` → X17/S38
- [监听适配器 MessageListenerAdapter / MessagingMessageListenerAdapter](../x5/cases/Z18-18.md) `Z18-18` → X05/P01
- [JCA ActivationSpec 生成 JmsActivationSpecFactory](../x4/cases/Z18-29.md) `Z18-29` → X04/S07
- [各服务器适配成统一的请求/响应（HttpHandler 适配层）](../x4/cases/Z23-11.md) `Z23-11` → X04/S07
- [按请求取 CORS 配置（CorsConfigurationSource）](../x3/cases/Z23-21.md) `Z23-21` → X03/S23
- [客户端无关的请求值与交换适配器（HttpRequestValues + HttpExchangeAdapter）](../x4/cases/Z24-13.md) `Z24-13` → X04/S07
- [异常统一表示为 RFC 9457 错误响应（ErrorResponse / ProblemDetail）](../x4/cases/Z24-29.md) `Z24-29` → X04/S07
- [Web 作用域取或建（request、session：AbstractRequestAttributesScope；application：ServletContextScope）](../x17/cases/Z25-04.md) `Z25-04` → X17/S38
- [收集容器里的 RouterFunction Bean 拼成一棵路由树（RouterFunctionMapping）](../x2/cases/Z27-02.md) `Z27-02` → X02/S32
- [响应式 WebSocket 会话适配（WebSocketSession/WebSocketMessage 统一各容器）](../x4/cases/Z27-13.md) `Z27-13` → X04/S07
- [WebMvcConfigurer 配置回调汇总（WebMvcConfigurationSupport + Delegating + 各 Registry/Configurer）](../x2/cases/Z28-17.md) `Z28-17` → X02/S32
- [Controller 接口与 AbstractController 模板](../x5/cases/Z29-14.md) `Z29-14` → X05/P01
- [按视图名拼 URL 建视图（UrlBasedViewResolver 模板）](../x5/cases/Z29-17.md) `Z29-17` → X05/P01
- [按内容协商挑视图（ContentNegotiatingViewResolver）](../x4/cases/Z29-18.md) `Z29-18` → X04/S06
- [请求匹配器链（RequestMatcher）](../x12/cases/Z31-03.md) `Z31-03` → X12/S22
