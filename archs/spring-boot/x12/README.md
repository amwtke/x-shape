# X12 钩子：在 Spring Boot 里怎么写

[← 总览](../README.md) · [构形说明](../../../shapes/X12-hooks.md)

> 由 `tools/arch_build.py` 生成，不要手改。源码 `v4.2.1 @ 7d86639408f0`。

**回答的问题**：主流程走到某些关键点时，别的模块要知情、要插手、甚至要否决：怎样让它们接进来而不改主流程？

**一句话**：主流程在几个固定的点上留出钩子，别的模块把回调登记上去，框架按次序挨个调用。回调的返回值算不算数是事先定好的：只是通知，还是可以一票否决。想在调用前后都插手、还要改入参和结果的，改用包一层的办法：同一个接口一层套一层，每层自己决定要不要往里传。只想在框架备好的对象上改几项的，用先缺省后定制：框架先填好缺省值，各方的回调按固定次序改同一个对象，改完由框架统一校验。

**选之前先问自己**：被叫到的那一方能做什么：只是知道一声（S20 通知）？能说不、让这件事做不成（S22 裁决）？要拿着下一步、套在外面自己决定调不调（S41 套层）？还是往手里的对象上改数据、接力改、各出一份由框架收齐？

## 选写法

对上「需求里出现什么」那一列，就打开那一行的例子页，照它最后一节「照着写」写。

| 写法 | 需求里出现什么 | 别用的时候 | 照着写 | 这个框架里的实例 |
|---|---|---|---|---|
| **启动分阶段，每步通知一次，成败都要告诉**<br>属于 S20 事件通知链（Notifier Chain） | 服务启动时各模块要在读完配置、端口起来、可接单时做事；启动失败要撤掉占位登记；健康检查要分「活着」和「能接请求」。<br>流程有固定几步，旁人要知道走到哪、最后成没成。 | 只有一件事发生了、没有阶段：看下面两行。几步都改了数据要按序撤销：用 X05。 | [分阶段启动，每个阶段通知一次（SpringApplicationRunListener）](S20-startup-phases.md) | [4 处](S20.md#启动分阶段每步通知一次成败都要告诉) |
| **发事件，订阅方失败就让发起方一起失败**<br>属于 S20 事件通知链（Notifier Chain） | 某事发生后通知几个模块，它们写不进去这件事就不能算成；出错要让调用方知道。<br>订阅方是这次操作的一部分，只是知情、不表决。 | 订阅方坏了不该连累别人：看下一行。要在事情发生前说不：用 S22。 | 这里的写法和那边一样，照 [spring 的例子页](../../../archs/spring/x12/S20-application-event.md) 写 | [8 处](S20.md#发事件订阅方失败就让发起方一起失败) |
| **发事件，各家各做各的，一个出错不连累别人**<br>属于 S20 事件通知链（Notifier Chain） | 支付成功后积分、短信各自处理；审计、进度展示、刷新页面这类坏了不能影响主流程。<br>事情已经定了，听的几家互不相干。 | 某一家失败要让整件事失败：看上一行。一条都不许丢：先落待发表。 | 这里的写法和那边一样，照 [spring 的例子页](../../../archs/spring/x12/S20-isolated-listeners.md) 写 | [1 处](S20.md#发事件各家各做各的一个出错不连累别人) |
| **平台给默认、各方再改：默认能盖，各方撞了就报错**<br>属于 S43 先缺省后定制（Defaults Then Customizers） | 平台给默认配置，业务方能改；按环境、按模块往客户端、服务器、缓存上加设置；「我配的怎么没生效」；自己给了整个对象就别再动它；「配置文件里设的和代码里设的到底听谁」「两个模块改了同一项怎么办」「这几项谁都不许改」「这个超时到底是谁配的」「每个请求都要带签名」。<br>对象还没交付，平台和几方各自往上改，结果不看先后。平台默认可以盖，锁定项不许改；各方互不知情时同一项给了不同值就启动失败，要分胜负由装配的人写明。 | 连平台默认也不许盖：看「只加不覆盖」那行。对象已在被请求共用：整套新建再换引用，不要就地改。要拦下整件事：用 S22。 | [平台默认能盖，各方撞了就报错（XxxBuilderCustomizer）](S43-defaults-first-user-last.md) | [14 处](S43.md#平台给默认各方再改默认能盖各方撞了就报错) |
| **往同一个对象上只加不覆盖**<br>属于 S43 先缺省后定制（Defaults Then Customizers） | 各模块往上加请求头、加配置，但谁都不许改掉别人或调用方已经写好的值。<br>对象交付前各方添东西，同一项冲突是错误或保留原值。 | 业务方要能改默认值：看上一行。 | 这里的写法和那边一样，照 [spring 的例子页](../../../archs/spring/x12/S43-mutate-in-place.md) 写 | [1 处](S43.md#往同一个对象上只加不覆盖) |
| **前一个改完交给下一个接着改（回调返回新值）**<br>X12 下的新写法，规格卡里还没有 | 某个模块可能整个换掉这个对象；对象不可改、每一步产出一个新的；发出前依次改写（补字段、加密、换格式）。<br>每步收一个值、还一个值。返回空要报错。 | 只往上添东西（包括发请求前加签名头、不许盖别人的）：看上面两行。回调要能拒绝：用 S22。 | 这里的写法和那边一样，照 [spring 的例子页](../../../archs/spring/x12/NEW-relay-rewrite.md) 写 | [2 处](NEW.md#前一个改完交给下一个接着改回调返回新值) |
| **各家各出一份，框架收齐再合并使用**<br>X12 下的新写法，规格卡里还没有 | 信息页、菜单、接口清单由各模块各报一段；汇总后统一展示；同名了以谁为准。<br>回调互不需要看对方的结果。同名要报错，不要后写的静默盖掉。 | 后一个依赖前一个：用接力那行。只给过与不过：用 S22。 | 这里的写法和那边一样，照 [spring 的例子页](../../../archs/spring/x12/NEW-collect-contributions.md) 写 | [2 处](NEW.md#各家各出一份框架收齐再合并使用) |
| **任一方说排除就出局**<br>属于 S22 钩子点与裁决栈（Hook Points and Verdict Stack） | 「这几类不要扫进来」「这个接口在某种通道上不露面」「不满足条件的模块别装」「只允许连公网地址」「远程操作要验密钥」。<br>检查只读、只给过与不过，第一个说不就结束，都没说就放行。 | 任一方赞成就行：看「任一方赞成就定」。要给出全部原因：看下面两行。启动装配时没装上要能说出原因，照抄时把是谁排除的记下来。 | 这里的写法和那边一样，照 [spring 的例子页](../../../archs/spring/x12/S22-exclude-filter.md) 写 | [10 处](S22.md#任一方说排除就出局) |
| **任一方赞成就定，没人表态按缺省**<br>属于 S22 钩子点与裁决栈（Hook Points and Verdict Stack） | 「只要有一个模块认为可以就放行」「任一条件满足就启用」「没人管这张表才自动建」「都没说的时候默认关」「要能说出是谁开的」。<br>几方各自有理由放行，没有否决权，缺省结论写明。 | 任一方能否决：看「任一方说排除就出局」；要「全部满足」「都不满足」或有赞成也有否决：看「几条规则合成」。 | [任一方赞成就定，没人表态按缺省（EndpointExposureOutcomeContributor）](S22-any-yes-or-default.md) | [2 处](S22.md#任一方赞成就定没人表态按缺省) |
| **各部件报状态，取最差的当总状态**<br>属于 S22 钩子点与裁决栈（Hook Points and Verdict Stack） | 「数据库、队列、渠道哪个坏了整体就算坏」「健康检查」「能不能接流量」「按严重程度汇总」。<br>结论是多级状态，只出报告。 | 只有过与不过且要拦住某一笔业务：用上面几行。 | [各部件报状态，取最差的当总状态（StatusAggregator）](S22-worst-status-wins.md) | [2 处](S22.md#各部件报状态取最差的当总状态) |
| **全部检查问完，原因一次列全**<br>属于 S22 钩子点与裁决栈（Hook Points and Verdict Stack） | 「配置哪几项写错了一次告诉我」「表单问题一次全提示」。<br>检查互相独立、便宜，原因可以给提交的人看。 | 原因不能给对方看：看下一行。 | 这里的写法和那边一样，照 [spring 的例子页](../../../archs/spring/x12/S22-collect-all.md) 写 | [1 处](S22.md#全部检查问完原因一次列全) |
| **全部校验做完，原因收齐，对外只说无效**<br>属于 S22 钩子点与裁决栈（Hook Points and Verdict Stack） | 「令牌要查签发方、受众、有效期」「在默认校验后面再加一条自己的」。<br>对一个令牌或请求做多项只读校验。 | 原因要给用户改：用上一行。 | 这里的写法和那边一样，照 [spring-security 的例子页](../../../archs/spring-security/x12/S22-token-validators.md) 写 | [1 处](S22.md#全部校验做完原因收齐对外只说无效) |
| **几条规则合成：有赞成也有否决，或按任一、全部、都不组合**<br>属于 S22 钩子点与裁决栈（Hook Points and Verdict Stack） | 「有人能批，但冻结的谁都不行」「两个条件都满足才放行」「这几条一个都不中才启用」。<br>规则给同意、拒绝、没意见三种，按固定办法合成；或几个过与不过的条件按任一、全部、都不拼起来（借的页讲三种意见的合成，纯条件组合时一个成员都没有算什么要自己定，「全部」「都不」最容易默认放行）。 | 只是几方任一赞成、没人表态走缺省：用「任一方赞成就定」。 | 这里的写法和那边一样，照 [spring-security 的例子页](../../../archs/spring-security/x12/S22-allow-deny-vote.md) 写 | [1 处](S22.md#几条规则合成有赞成也有否决或按任一全部都不组合) |
| **进门可否决，放行过的倒序收尾**<br>属于 S22 钩子点与裁决栈（Hook Points and Verdict Stack） | 「进来先占一个名额，做完归还」「后面拦下了，前面占的要释放」。<br>检查的同时要占住东西，结束时无论成败都要收尾。 | 只查不占：用上面几行。 | 这个框架里没有实例，照 [spring 的例子页](../../../archs/spring/x12/S22-handler-interceptor.md) 写 | 没有 |
| **按清单给同一接口套几层，每层挑操作**<br>属于 S41 同接口套层（Same-Interface Wrapper Stack） | 「查询要缓存、写操作不缓存」「每个操作都要审计和计时」「线程池里带上租户、链路号」「连接工厂外面再套代理和打点」「请求进出加压缩、改响应头」。<br>被包的是同一个接口，层由清单决定，有的层只套某些操作，次序有要求。 | 只固定包一个实现、改少数方法：用「写个同接口的类」。入口过滤器要能拦请求：用过滤器链。 | [按清单给同一接口套几层（OperationInvokerAdvisor）](S41-layers-from-list.md) | [5 处](S41.md#按清单给同一接口套几层每层挑操作) |
| **处理分开始、成功、失败、结束几个点叠回调**<br>属于 S41 同接口套层（Same-Interface Wrapper Stack） | 「读配置写错了用默认值」「配置里有拼错的键要报出来」「记下哪些项用上了」「失败时告诉我是哪一行」。<br>主流程自己做事，层只在固定的几个点上插手、改结果或换掉错误。 | 只在整个调用前后做事：用上一行。只要通知：用 S20。 | [处理分几个点回调，层层叠加（BindHandler）](S41-callbacks-per-phase.md) | [1 处](S41.md#处理分开始成功失败结束几个点叠回调) |
| **一串过滤器，每层手里拿着下一步**<br>属于 S41 同接口套层（Same-Interface Wrapper Stack） | 「请求先过编码、再过安全、再到业务」「过滤器谁先谁后」「静态文件先查压缩版再加缓存头」。<br>入口只有一个操作，层能改入参、能不往下走。 | 只要过与不过：用 S22。调外部系统要重试重签：见 archs/spring/x12/S41-exchange-filter.md。 | 这里的写法和那边一样，照 [spring 的例子页](../../../archs/spring/x12/S41-web-filter-chain.md) 写 | [2 处](S41.md#一串过滤器每层手里拿着下一步) |
| **写个同接口的类包住原实现**<br>属于 S41 同接口套层（Same-Interface Wrapper Stack） | 「旧键名起个别名」「只看配置的一部分」「调用方不改，外面包一层权限检查」「阻塞操作挪到别的线程」「改过的文件盖住原来的」。<br>交出去的还是原接口，只固定套一两层。 | 层很多、按清单装配：用「按清单套几层」。 | 这里的写法和那边一样，照 [spring 的例子页](../../../archs/spring/x12/S41-delegating-decorator.md) 写 | [6 处](S41.md#写个同接口的类包住原实现) |

## 需求里还带着别的事

- 要按清单给同一个接口套几层（缓存、审计、计时），改入参和结果 → [按清单给同一接口套几层（OperationInvokerAdvisor）](../x12/S41-layers-from-list.md)
- 任一检查说不就停，或原因要收齐 → [任一检查说不就停，带回原因（BeanRegistrationExcludeFilter）](../../spring/x12/S22-exclude-filter.md)
- 几方里任一赞成就放行，没人表态按缺省 → [任一方赞成就定，没人表态按缺省（EndpointExposureOutcomeContributor）](../x12/S22-any-yes-or-default.md)
- 通知要等事务提交后才发 → [事务提交后才发消息（`@TransactionalEventListener`）](../../spring/x11/S19-transactional-event-listener.md)
- 几步都改了数据，失败要按顺序撤销 → [X05 步骤链与撤销：在 Spring Boot 里怎么写](../x5/README.md)
- 只要找到一个能处理的，不是每家都叫 → [X01 插件：在 Spring Boot 里怎么写](../x1/README.md)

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

共 63 处，35 处贴合。「贴合」是固定流程、扩展点、检查三样都对得上；「部分」是缺一样，或者写法不同。每条实例有一张卡，带逐字源码。

- [S20 事件通知链（Notifier Chain）](S20.md)：贴合 4，部分 9
- [S22 钩子点与裁决栈（Hook Points and Verdict Stack）](S22.md)：贴合 9，部分 8
- [S41 同接口套层（Same-Interface Wrapper Stack）](S41.md)：贴合 5，部分 9
- [S43 先缺省后定制（Defaults Then Customizers）](S43.md)：贴合 13，部分 2
- [规格卡以外的新写法](NEW.md)：贴合 4，部分 0

## 主要归在别处，但也用到它

- [引导期注册表（BootstrapRegistry / DefaultBootstrapContext）](../x17/cases/Z01-04.md) `Z01-04` → X17/S38
- [父子应用层级与级联关闭（SpringApplicationBuilder / ParentContextCloserApplicationListener）](../x10/cases/Z01-15.md) `Z01-15` → X10/S15
- Logback 配置的 Spring 扩展元素（SpringBootJoranConfigurator） `Z04-11` → [对不上的](../out.md)
- [SSL 证书包登记表与更新通知（SslBundles / SslBundleRegistry / DefaultSslBundleRegistry）](../x17/cases/Z05-01.md) `Z05-01` → X17/S39
- [错误页登记器收集（ErrorPageRegistrar → ErrorPageRegistry）](../x2/cases/Z05-07.md) `Z05-07` → X02/S32
- [WAR 下按状态码和异常类型分派错误页（ErrorPageFilter）](../x1/cases/Z05-08.md) `Z05-08` → X01/S02
- [任务执行器与调度器的不可变构建器和各种 Customizer（ThreadPoolTaskExecutor / ThreadPoolTaskScheduler / SimpleAsyncTaskExecutor / SimpleAsyncTaskScheduler 的 Builder）](../x5/cases/Z05-10.md) `Z05-10` → X05/P01
- [按已有 bean 决定装不装：用户没定义才给默认（OnBeanCondition，@ConditionalOnMissingBean / OnBean / OnSingleCandidate）](../x1/cases/Z06-11.md) `Z06-11` → X01/S03
- [@ImportTestcontainers 收集静态容器字段与动态属性方法](../x2/cases/Z07-04.md) `Z07-04` → X02/S32
- [Docker Compose 启动期生命周期（DockerComposeLifecycleManager）](../x5/cases/Z07-07.md) `Z07-07` → X05/P01
- [文件变更监视：安静期合并后单线程触发（FileWatcher）](../x11/cases/Z07-11.md) `Z07-11` → X11/S21
- 启动失败当作结果来断言（ApplicationContextAssertProvider 动态代理） `Z08-13` → [对不上的](../out.md)
- [跨模块来源元数据的产出与借用（@ConfigurationPropertiesSource、SourcePropertyDescriptor）](../x3/cases/Z09-08.md) `Z09-08` → X03/S30
- [按已装插件接线 PluginApplicationAction](../x2/cases/Z12-01.md) `Z12-01` → X02/S14
- [文件监视器：轮询、安静期、快照比对 FileSystemWatcher](../x11/cases/Z13-07.md) `Z13-07` → X11/S21
- [类路径改动的分类处置 ClassPathRestartStrategy 与 ClassPathChangedEvent](../x1/cases/Z13-09.md) `Z13-09` → X01/S03
- [健康贡献者登记表（AbstractRegistry / HealthContributorRegistry）](../x2/cases/Z16-01.md) `Z16-01` → X02/S32
- [登记器后处理流水线（MeterRegistryPostProcessor：定制 → 过滤 → 挂全局 → 绑定指标）](../x5/cases/Z17-01.md) `Z17-01` → X05/P01
- [属性驱动的指标过滤器（PropertiesMeterFilter：按名字最长前缀配启用、分位、桶、阈值）](../x3/cases/Z17-06.md) `Z17-06` → X03/S50
- [单个标签的取值个数上限（MaximumAllowableTagsMeterFilter）](../x13/cases/Z17-07.md) `Z17-07` → X13/NEW
- [证书到期指标随证书包登记和更新而重建（SslMeterBinder）](../x17/cases/Z17-10.md) `Z17-10` → X17/S39
- [观测处理器分组 ObservationHandlerGroup / ObservationHandlerGroups](../x1/cases/Z18-02.md) `Z18-02` → X01/S04
- [链路与日志的处理器、导出器收集组合 SpanProcessors / SpanExporters / CompositeSpanHandler](../x2/cases/Z18-07.md) `Z18-07` → X02/S32
- [内嵌服务器随应用上下文两段式上线与下线](../x10/cases/Z19-03.md) `Z19-03` → X10/S15
- [Jetty 内嵌服务器装配固定步骤（getWebServer / createJettyServer）](../x5/cases/Z20-04.md) `Z20-04` → X05/P01
- [RSocket 服务器工厂与生命周期（RSocketServerFactory、RSocketServer、RSocketServerBootstrap）](../x10/cases/Z20-12.md) `Z20-12` → X10/S15
- [WebServiceTemplate 的不可变 Builder 与固定装配顺序](../x5/cases/Z20-19.md) `Z20-19` → X05/P01
- [错误信息归一成一张属性表（ErrorAttributes / DefaultErrorAttributes，MVC 与 WebFlux）](../x4/cases/Z21-01.md) `Z21-01` → X04/S07
- [客户端构建器的不可变定制累加与应用次序（withCustomizer / withXxxCustomizer）](../x5/cases/Z22-03.md) `Z22-03` → X05/P01
- [RestTemplateBuilder 不可变步骤与固定装配次序（RestTemplateBuilder.configure、RestTemplateBuilderConfigurer）](../x5/cases/Z22-06.md) `Z22-06` → X05/P01
- [按端点清单和静态资源枚举合成请求匹配器（EndpointRequest、StaticResourceRequest）](../x3/cases/Z23-04.md) `Z23-04` → X03/S30
- [Hibernate 属性合成（HibernateProperties、HibernatePropertiesCustomizer、命名策略）](../x5/cases/Z25-05.md) `Z25-05` → X05/P01
- [仓库调用计时：监听器、可换的打标签器、注解优先（MetricsRepositoryMethodInvocationListener）](../x1/cases/Z25-19.md) `Z25-19` → X01/S03
- [JMS ConnectionFactory 的来源与包装挑选（JNDI、ActiveMQ、Artemis；直连、缓存、池化、XA）](../x1/cases/Z26-03.md) `Z26-03` → X01/S03
- [Rabbit 连接工厂的固定装配次序（底层工厂配置器 → SSL 包 → 定制器 → 缓存工厂配置器）](../x5/cases/Z26-06.md) `Z26-06` → X05/P01
