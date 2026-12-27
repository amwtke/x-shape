# X12 钩子：在 Spring Framework 里怎么写

[← 总览](../README.md) · [构形说明](../../../shapes/X12-hooks.md)

> 由 `tools/arch_build.py` 生成，不要手改。源码 `v7.1.1 @ e800fef56002`。

**回答的问题**：主流程走到某些关键点时，别的模块要知情、要插手、甚至要否决：怎样让它们接进来而不改主流程？

**一句话**：主流程在几个固定的点上留出钩子，别的模块把回调登记上去，框架按次序挨个调用。回调的返回值算不算数是事先定好的：只是通知，还是可以一票否决。想在调用前后都插手、还要改入参和结果的，改用包一层的办法：同一个接口一层套一层，每层自己决定要不要往里传。只想在框架备好的对象上改几项的，用先缺省后定制：框架先填好缺省值，各方的回调按固定次序改同一个对象，改完由框架统一校验。

**选之前先问自己**：被叫到的那一方能做什么：只是知道一声（S20 通知）？能说不、让这件事做不成（S22 裁决）？要拿着下一步、套在外面自己决定调不调（S41 套层）？还是往手里的对象上改数据、交给下一个（就地改、接力改）？

## 选写法

对上「需求里出现什么」那一列，就打开那一行的例子页，照它最后一节「照着写」写。

| 写法 | 需求里出现什么 | 别用的时候 | 照着写 | 这个框架里的实例 |
|---|---|---|---|---|
| **发事件，各家各做各的，一个出错不连累别人**<br>属于 S20 事件通知链（Notifier Chain） | 支付成功后积分、短信、数据仓库各自处理；某事发生后通知大家；下单模块不能依赖它们；以后还会加订阅方；通知失败不能影响主流程。<br>事情已经定了，听的几家互不相干，只是知情，不能否决。 | 某一家失败要让整件事失败：看下一行。要在事情发生前说不：用 S22。只在发布处整个套一层 try 只护住发起方，订阅方之间仍要逐个 try。一条都不许丢：先落待发表。 | [通知时一个出错不连累别人（ApplicationContextFailureProcessor）](S20-isolated-listeners.md) | [4 处](S20.md#发事件各家各做各的一个出错不连累别人) |
| **发事件，订阅方失败就让发起方一起失败**<br>属于 S20 事件通知链（Notifier Chain） | 下单时审计、记账流水由别的模块写，写不进去这单不能算成；订阅方的异常要报给调用方。<br>订阅方是这次操作的一部分，和它在同一个事务里；仍然只是通知，不是表决。框架默认就是这种。 | 订阅方各做各的、坏了不该连累别人：看上一行。提交后才能做的事：用事务事件监听或待发表。 | [发事件通知大家，默认一错全停（ApplicationEventPublisher）](S20-application-event.md) | [17 处](S20.md#发事件订阅方失败就让发起方一起失败) |
| **任一检查说不就停，带回是谁、为什么**<br>属于 S22 钩子点与裁决栈（Hook Points and Verdict Stack） | 下单、支付、提现前要过黑名单、风控、限购、合规；任一不通过即拒绝；别的团队能加检查；要说清为什么拒绝。<br>检查只读、只给过与不过，第一个拒绝后面就不用问了。 | 要一次列出全部问题：看下一行。检查那一步本身就要占住额度、名额、库存：看「进门可否决」那一行（只查够不够、扣减另做原子更新的，仍用本行）。要改入参或自己调下一步：用 S41。 | [任一检查说不就停，带回原因（BeanRegistrationExcludeFilter）](S22-exclude-filter.md) | [6 处](S22.md#任一检查说不就停带回是谁为什么) |
| **全部检查问完，原因一次列全**<br>属于 S22 钩子点与裁决栈（Hook Points and Verdict Stack） | 提交表单、订单、申请时把所有不合格项一起提示；各模块各查各的字段。<br>检查互相独立、便宜，用户要一次改完。 | 后面的检查贵或依赖前面通过：用首个拒绝即停那一行。 | [全部检查问完，原因一次列全（DataBinder）](S22-collect-all.md) | [2 处](S22.md#全部检查问完原因一次列全) |
| **进门可否决，放行过的倒序收尾**<br>属于 S22 钩子点与裁决栈（Hook Points and Verdict Stack） | 提现前占并发名额、冻结额度，做完要确认、失败要释放；前后都要插一下；任一拦下后面不执行。<br>检查通过到真正扣减之间不能让别人插进来，进门就要占住，结束时无论成败都要收尾。 | 只查不占：用纯判定那两行。要改返回值、决定调几次下一步：用 S41。多步都改了数据、要按序撤销：用 X05。 | [进门前可否决，放行过的倒序收尾（HandlerInterceptor）](S22-handler-interceptor.md) | [5 处](S22.md#进门可否决放行过的倒序收尾) |
| **一串过滤器，每层手里拿着下一步**<br>属于 S41 同接口套层（Same-Interface Wrapper Stack） | 「请求进来先鉴权、再限流、再记审计」「调外部渠道统一签名、打日志、重试」「这一层可以直接拦下不往下走」。<br>被包的只有一个操作（处理一个请求、发一次调用），层数不定，每层要在前后做事、改入参、不往下传或重发。 | 接口有好几个方法只拦其中几个，或只固定套一两层：用「写个同接口的类包住原实现」那一行。只在发出前改数据、不看结果：用接力那一行。只要「过不过」的结论：用 S22。 | [一层包一层，自己决定往不往下传（WebFilter）](S41-web-filter-chain.md)<br>另见 [给出站调用套认证打点等层（ExchangeFilterFunction）](S41-exchange-filter.md) | [11 处](S41.md#一串过滤器每层手里拿着下一步) |
| **写个同接口的类包住原实现，只改几个方法**<br>属于 S41 同接口套层（Same-Interface Wrapper Stack） | 「给渠道客户端加限流和打点，调用方代码不变」「仓储前面套一层缓存」「演练模式只记录不执行」「给拿到的连接加统一设置、不许关」。<br>交出去的还是原接口：方法多、只有少数要加东西，其余原样转发；或只固定套一两层。层在装配时一次套好。 | 只有一个操作、层很多且要按清单装配：用过滤器链那一行。 | [写个同接口的类，只改几个方法（DelegatingDataSource）](S41-delegating-decorator.md) | [16 处](S41.md#写个同接口的类包住原实现只改几个方法) |
| **让各模块往同一个对象上加配置（回调不返回值）**<br>属于 S43 先缺省后定制（Defaults Then Customizers） | 「建客户端时各模块都能往上加超时、打点」「对象交付前让扩展方再改一下」「每个新请求统一补几个头」。<br>框架正在拼一个还没交出去的对象，各回调往它上面加东西，加完才使用。 | 每次调用时在前后打点、限流、缓存：用 S41 那两行（这里只在造对象时配一次）。回调要能整个换掉对象：用「前一个改完交给下一个」。各模块只出自己那份数据、要查重名：用「各家各出一份」。 | [装配时让各家依次改同一个对象（ProxyFactoryCustomizer）](S43-mutate-in-place.md) | [14 处](S43.md#让各模块往同一个对象上加配置回调不返回值) |
| **前一个改完交给下一个接着改（回调返回新值）**<br>X12 下的新写法，规格卡里还没有 | 「发出前依次补字段、签名、加密」「后一步要看到前一步的结果」「某个模块可能整个换掉这个对象」。<br>同一个值要被几个模块按固定先后加工，每步收一个值、还一个值。 | 回调要能拦下整件事：用 S22。要看调用结果、要重试、要在动作前后都做事：用 S41。 | [一个改完交给下一个接着改（RequestPostProcessor）](NEW-relay-rewrite.md) | [3 处](NEW.md#前一个改完交给下一个接着改回调返回新值) |
| **各家各出一份，框架收齐再合并使用**<br>X12 下的新写法，规格卡里还没有 | 「页面上的公共数据由各模块提供」「各模块各自报一份清单，汇总后统一生成」「同名了以谁为准」。<br>各回调互相不需要看对方的结果，框架按名字或按清单把产出收拢，再一次性用掉。 | 后一个依赖前一个的结果：用接力那一行。各家只给过不过和原因：用 S22。各家做自己的事、不要返回值：用 S20。要长期挂着、合成一个生效值：用 X13 的约束聚合。 | [各家各出一份，框架收齐合并（ModelInitializer）](NEW-collect-contributions.md) | [3 处](NEW.md#各家各出一份框架收齐再合并使用) |

## 需求里还带着别的事

- 要包住整个调用，改入参和结果，或决定往不往下传 → [一层包一层，自己决定往不往下传（WebFilter）](../x12/S41-web-filter-chain.md)
- 各家往同一个对象上添配置、改数据 → [装配时让各家依次改同一个对象（ProxyFactoryCustomizer）](../x12/S43-mutate-in-place.md)
- 通知要等事务提交后才发 → [事务提交后才发消息（`@TransactionalEventListener`）](../x11/S19-transactional-event-listener.md)
- 只要找到一个能处理的，不是每家都叫 → [X01 插件：在 Spring Framework 里怎么写](../x1/README.md)
- 限额、并发名额这类要占用的量 → [X13 限额与流控：在 Spring Framework 里怎么写](../x13/README.md)
- 几步都改了数据，失败要按顺序撤销 → [X05 步骤链与撤销：在 Spring Framework 里怎么写](../x5/README.md)
- 调用失败了要隔一会儿再试，还要决定哪些错可以重试 → [瞬时故障隔一会儿再试（RetryTemplate）](../x7/S44-retry-with-backoff.md)
- 最里层有好几个实现，要按渠道或类型挑一个 → [X01 插件：在 Spring Framework 里怎么写](../x1/README.md)
- 要限制同时在途的调用数，超了排队或拒绝 → [X13 限额与流控：在 Spring Framework 里怎么写](../x13/README.md)

## 别和这些混

- 和 X01 的认领链（S04）：认领链找到一个处理者就停；拦截链是每个都要过，除非有人拦下。
- 和 X03 的规则表（S23）：规则是数据用规则表，检查者是代码用钩子。
- 和 X13 的约束聚合（S25）：钩子是每次请求现场问一遍；约束聚合是各方把要求长期挂着，框架维护一个生效值。
- S22 和 S41：看谁决定往不往下走。S22 的检查者只交一个结论，由框架决定；S41 的每一层自己调下一步，能改入参和结果，也能干脆不往里传。整串由谁保管不算数：过滤器链由框架保管，但每层自己调下一步，是 S41。只要一个「过不过」的结论，用 S22。
- S20 和 S22：事前表决默认用 S22，一票否决也是；事后通知用 S20。只有检查者本来就是事件的订阅方，当场做了准备、有人否决后要靠事件通知撤回，才用 S20 的事前事件配回滚事件。占了东西、做完由框架统一收尾的，还是 S22。
- S22 和 S43：S22 的回调交一个结论（过不过），S43 的回调改对象、不表决，只有出错才整体放弃。
- S43 和 X03 的例外表（S05）：差异能写成一行数据（按型号查到几个标志）的用例外表；要写代码才说得清的用 S43。两者常一起用：先按表设标志，再调回调。
- S43 和 X13 的约束聚合（S25）：S43 只在对象启用之前跑一遍；各方的要求要长期挂着、随时增减的，用 S25。
- S20 和「发一个事件」：只有发事件这个动作不算通知链。要有登记在册的接收方、定好的先后、接收方出错时的统一处置，三样齐了才照 S20 写。

## 证据：这个框架里的全部实例

共 81 处，66 处贴合。「贴合」是固定流程、扩展点、检查三样都对得上；「部分」是缺一样，或者写法不同。每条实例有一张卡，带逐字源码。

- [S20 事件通知链（Notifier Chain）](S20.md)：贴合 14，部分 7
- [S22 钩子点与裁决栈（Hook Points and Verdict Stack）](S22.md)：贴合 12，部分 1
- [S41 同接口套层（Same-Interface Wrapper Stack）](S41.md)：贴合 23，部分 4
- [S43 先缺省后定制（Defaults Then Customizers）](S43.md)：贴合 11，部分 3
- [规格卡以外的新写法](NEW.md)：贴合 6，部分 0

## 主要归在别处，但也用到它

- [Bean 创建步骤链（createBean / doCreateBean）](../x5/cases/Z01-03.md) `Z01-03` → X05/P01
- [初始化回调序列（Aware → 前置处理 → InitializingBean / init-method → 后置处理）](../x5/cases/Z01-04.md) `Z01-04` → X05/P01
- [单个 bean 的销毁步骤（DisposableBeanAdapter）](../x5/cases/Z01-17.md) `Z01-17` → X05/P01
- [内嵌值解析器链（addEmbeddedValueResolver）](../x5/cases/Z01-25.md) `Z01-25` → X05/P01
- [定义装饰流水（BeanDefinitionDecorator）](../x5/cases/Z02-18.md) `Z02-18` → X05/P01
- [BeanFactoryPostProcessor 分级发现与调用（PostProcessorRegistrationDelegate.invokeBeanFactoryPostProcessors）](../x2/cases/Z04-05.md) `Z04-05` → X02/S32
- [声明式读缓存模板 CacheAspectSupport（@Cacheable / @CacheResult）](../x17/cases/Z05-11.md) `Z05-11` → X17/S38
- [事务内缓存写延后到提交后 TransactionAwareCacheDecorator](../x11/cases/Z05-15.md) `Z05-15` → X11/S19
- [方法级重试 @Retryable / AbstractRetryInterceptor](../x7/cases/Z05-18.md) `Z05-18` → X07/S44
- [重试循环 RetryTemplate](../x7/cases/Z06-13.md) `Z06-13` → X07/S44
- [方法级校验（MethodValidationPostProcessor / MethodValidationAdapter）](../x3/cases/Z07-14.md) `Z07-14` → X03/S28
- [代理配置改动与链缓存失效（AdvisedSupport.adviceChanged）](../x17/cases/Z09-06.md) `Z09-06` → X17/S39
- [元数据读取结果缓存（CachingMetadataReaderFactory）](../x17/cases/Z10-19.md) `Z10-19` → X17/S38
- [异步错误处理回调 ErrorHandler](../x1/cases/Z12-04.md) `Z12-04` → X01/S01
- [运行时提示登记器 RuntimeHintsRegistrar](../x2/cases/Z13-01.md) `Z13-01` → X02/S32
- [插桩方法表 InstrumentedMethod（运行时提示代理）](../x3/cases/Z13-10.md) `Z13-10` → X03/S30
- [延后取连接 LazyConnectionDataSourceProxy](../x11/cases/Z15-10.md) `Z15-10` → X11/S19
- [内嵌数据库配置器 EmbeddedDatabaseConfigurer](../x1/cases/Z15-24.md) `Z15-24` → X01/S01
- [事务边界模板（TransactionAspectSupport / TransactionTemplate / TransactionalOperator / AspectJ 切面）](../x5/cases/Z16-06.md) `Z16-06` → X05/S09
- [声明式事务属性表（TransactionAttributeSource / @Transactional）](../x3/cases/Z16-07.md) `Z16-07` → X03/S24
- [事务同步回调（TransactionSynchronization / TransactionSynchronizationManager，含响应式版与 JTA 适配）](../x11/cases/Z16-11.md) `Z16-11` → X11/S19
- [事务绑定的事件监听（@TransactionalEventListener / TransactionalApplicationListener）](../x11/cases/Z16-12.md) `Z16-12` → X11/S19
- [EntityManagerFactory 启动模板 AbstractEntityManagerFactoryBean](../x5/cases/Z17-03.md) `Z17-03` → X05/P01
- [扩展 EntityManager 加入事务（ExtendedEntityManagerCreator）](../x11/cases/Z17-11.md) `Z17-11` → X11/S19
- [请求级 EntityManager 绑定（OpenEntityManagerInView 过滤器与拦截器）](../x5/cases/Z17-12.md) `Z17-12` → X05/S09
- [连接作用域回调 DatabaseClient.inConnection](../x5/cases/Z17-17.md) `Z17-17` → X05/S09
- [监听执行与确认模板 executeListener](../x5/cases/Z18-07.md) `Z18-07` → X05/P01
- [JMS 会话缓存池 CachingConnectionFactory](../x5/cases/Z18-12.md) `Z18-12` → X05/S09
- [会话内生产者/消费者按目的地缓存](../x17/cases/Z18-13.md) `Z18-13` → X17/S38
- [目的地解析缓存 CachingDestinationResolverProxy](../x17/cases/Z19-11.md) `Z19-11` → X17/S38
- [TCP 客户端抽象与连接回调 TcpOperations / TcpConnectionHandler / TcpConnection](../x1/cases/Z19-30.md) `Z19-30` → X01/S01
- [按会话保序投递（OrderedMessageChannelDecorator）](../x11/cases/Z20-13.md) `Z20-13` → X11/S21
- [发送时间与缓冲上限（ConcurrentWebSocketSessionDecorator）](../x13/cases/Z20-14.md) `Z20-14` → X13/NEW
- [WebSocket 配置回调汇总（WebSocketConfigurer / WebSocketMessageBrokerConfigurer）](../x2/cases/Z20-27.md) `Z20-27` → X02/S32
- [HttpMessageConverters 构建器：按类路径探测缺省转换器、按格式槽位覆盖、按固定顺序装配清单](../x1/cases/Z21-05.md) `Z21-05` → X01/S03
- 容器过滤器代理到 Spring bean（DelegatingFilterProxy） `Z23-03` → [对不上的](../out.md)
- [处理链装配器（WebHttpHandlerBuilder）](../x2/cases/Z23-09.md) `Z23-09` → X02/S32
- [响应提交前动作（beforeCommit / doCommit）](../x11/cases/Z23-14.md) `Z23-14` → X11/S19
- [预检请求处理器接入点（PreFlightRequestHandler）](../x1/cases/Z23-23.md) `Z23-23` → X01/S01
- [响应错误状态处理器链（StatusHandler / ResponseSpec.onStatus）](../x1/cases/Z24-02.md) `Z24-02` → X01/S04
- [会话级销毁回调（DestructionCallbackBindingListener）](../x5/cases/Z25-02.md) `Z25-02` → X05/S09
- [控制器通知收集 @ControllerAdvice](../x2/cases/Z26-19.md) `Z26-19` → X02/S32
- [链接与表单值改写钩子 RequestDataValueProcessor](../x1/cases/Z26-30.md) `Z26-30` → X01/S01
- [WebMvcConfigurer 配置回调汇总（WebMvcConfigurationSupport + Delegating + 各 Registry/Configurer）](../x2/cases/Z28-17.md) `Z28-17` → X02/S32
- [资源解析与改写结果缓存（CachingResourceResolver / CachingResourceTransformer）](../x17/cases/Z28-21.md) `Z28-21` → X17/S38
- [ResponseBodyEmitter / SseEmitter 发射器生命周期](../x8/cases/Z29-12.md) `Z29-12` → X08/P02
- [测试组件的收集与排序（spring.factories + @TestExecutionListeners / @ContextCustomizerFactories）](../x2/cases/Z30-02.md) `Z30-02` → X02/S32
- [bean 覆盖扩展点（@BeanOverride / BeanOverrideProcessor / BeanOverrideHandler）](../x1/cases/Z30-23.md) `Z30-23` → X01/S02
