# X17 缓存与失效：在 Spring Framework 里怎么写

[← 总览](../README.md) · [构形说明](../../../shapes/X17-cache-and-invalidation.md)

> 由 `tools/arch_build.py` 生成，不要手改。源码 `v7.1.1 @ e800fef56002`。

**回答的问题**：算过或取回来的结果想留一份下次直接用：源头变了，这一份怎样作废？谁来发现它过期了？

**一句话**：缓存这张表归框架管：没有的时候由框架调业务给的填充函数，同一份同时只填一次；源头变了，要么由改的一方通过统一入口通知各份副本作废，要么给源头一个版本号，用的人每次用之前比一下。业务不自己攒一个 Map，也不自己决定什么时候清。

**选之前先问自己**：这份结果的来源会不会改？会改的话，改的人能不能通知到缓存？取一次贵不贵、查的键能不能被外部随便造？

## 选写法

对上「需求里出现什么」那一列，就打开那一行的例子页，照它最后一节「照着写」写。

| 写法 | 需求里出现什么 | 别用的时候 | 照着写 | 这个框架里的实例 |
|---|---|---|---|---|
| **读的时候没有就查，改的时候作废**<br>属于 S38 未命中填充（Fill on Miss） | 商品详情、用户资料、配置放缓存；读多改少；后台改了价、改了标题，前台要看到新的；改完删缓存；查库慢要加缓存，同一个商品并发只查一次、查不到的别反复打库，同时运营改了要作废。<br>数据在库里，改它的入口数得过来。只要会改，即使还要求并发只查一次、查不到也挡住，也走这一行（例子页里一起做了）。绝大多数业务缓存需求是这一种，同时用到 S38 和 S39。 | 扣款扣库存以当前值为准：直接读库。内容生成后再也不改：下面几行。 | [读时没有就查，改了就作废（CacheAspectSupport）](S38-load-and-evict.md) | [1 处](S38.md#读的时候没有就查改的时候作废) |
| **同一个键只让一个请求去取**<br>属于 S38 未命中填充（Fill on Miss） | 热点过期瞬间大量请求同时查库；防击穿；调下游又贵又慢，相同请求要合并；第一次用到才建一个，之后一直用。<br>取一次很贵或会打垮下游，内容不需要主动作废。 | 数据会被改、改完要看到新的：上一行。结果纯内存就能算出来：最后一行。 | [同一个键只让一个调用去取（Cache.get(key, valueLoader)）](S38-cache-get-loader.md) | [9 处](S38.md#同一个键只让一个请求去取) |
| **查不到也记着，条数有上限**<br>属于 S38 未命中填充（Fill on Miss） | 有人拿不存在的编号反复查；防穿透；键是用户传进来的，内存不能无限涨。<br>键能被外部随便造，或者取值种类很多。 | 改了要立刻看到：第一行。键是有限的几个类型、枚举：最后一行。 | [按键缓存对象，连“没有”一起记（AbstractCachingViewResolver）](S38-view-cache.md) | [7 处](S38.md#查不到也记着条数有上限) |
| **不会变的东西算一次记着（先查后放）**<br>属于 S38 未命中填充（Fill on Miss） | 解析注解、编译表达式、反射查方法这类结果反复用；运行中不变；重复算一遍也没关系。<br>结果只由键决定、没有副作用、键的总数有限。表只增不删，至多整表清。 | 算一次很贵、会打下游或有副作用：第二行。来源会改：第一行。 | [不会变的解析结果，算一次记着（事务属性缓存）](S38-derived-table.md) | [26 处](S38.md#不会变的东西算一次记着先查后放) |
| **改对象的方法里顺手清掉它算出的缓存**<br>属于 S39 改时通知失效（Invalidate on Change） | 改了规则节点，算好的审批链、拦截链要重算；缓存和源数据在同一个对象里。<br>源数据只能经这个对象的方法改，缓存是它自己的派生表。 | 数据在库里：下面第三行。派生结果散在几个模块：下一行。 | [改配置走统一方法，顺手清缓存并通知（AdvisedSupport）](S39-advice-changed.md) | [8 处](S39.md#改对象的方法里顺手清掉它算出的缓存) |
| **改一处，登记过的各方和下级都作废**<br>属于 S39 改时通知失效（Invalidate on Change） | 改了价格方案，试算缓存、继承它的子方案都要跟着失效；依赖它的地方不止一处。<br>几个模块各持一份派生结果，或有父子依赖链。 | 只有一份缓存：上一行或下一行。改的地方收不拢：用时校验。 | [改了定义，派生的缓存全部作废（DefaultListableBeanFactory）](S39-cascade-reset.md) | [2 处](S39.md#改一处登记过的各方和下级都作废) |
| **改数据库的方法写完后删对应缓存**<br>属于 S39 改时通知失效（Invalidate on Change） | 运营改了商品、管理员改了权限，缓存里那条要删掉；改完没生效。<br>改数据的接口数得过来，每个都经统一入口删缓存。 | 别的系统直接改库、你拿不到通知：S40。 | [读时没有就查，改了就作废（CacheAspectSupport）](S38-load-and-evict.md) | [1 处](S39.md#改数据库的方法写完后删对应缓存) |
| **隔一阵看一眼版本，变了才重读**<br>属于 S40 用时校验（Validate on Use） | 改完文件或规则不重启就生效；允许旧几秒；改的人不会通知你。<br>源头能便宜地给出版本号或修改时间。 | 改的人能通知你：S39。一刻也不能旧：每次用都比版本，取不到就报错。 | [过了期限才比时间戳，一人刷新别人用旧的（ReloadableResourceBundleMessageSource）](S40-message-reload.md)<br>另见 [隔一会儿看文件改没改，改了才重建（RefreshableScriptTargetSource）](S40-refreshable-script.md) | [3 处](S40.md#隔一阵看一眼版本变了才重读) |
| **请求方带版本号来问，没变就不重发**<br>属于 S40 用时校验（Validate on Use） | 客户端或浏览器手上有一份；App 反复拉同一个详情，没变别重发；ETag、If-None-Match、304；省流量；客户端改的时候带上版本号，别覆盖别人的修改（If-Match、412）。<br>副本在调用方手里，你只负责回答变没变、它带的版本还能不能写。 | 缓存在自己服务里：上一行或第一行。 | [客户端带版本号来问，没变就不重发（checkNotModified）](S40-conditional-request.md) | [2 处](S40.md#请求方带版本号来问没变就不重发) |
| **用的时候发现不对了才丢掉重取**<br>属于 S40 用时校验（Validate on Use） | 缓存的访问令牌、连接、地址用的时候对方回「无效」「不存在了」，丢掉重新拿一次再试。<br>没有版本号可比，但用错了会立刻报错且重试安全。 | 用了旧值不会报错（价格、权限）：隔一阵看版本那一行。扣款这类超时后不知道处理没处理的，别靠它重试。只是下游偶尔超时、缓存的东西没坏：去 x7 的重试。 | [用坏了才丢掉重取，只再试一次（AutowiredFieldElement）](S40-drop-on-failure.md) | [4 处](S40.md#用的时候发现不对了才丢掉重取) |

## 需求里还带着别的事

- 缓存清除或写入要等事务提交后再做 → [事务提交后才发消息（`@TransactionalEventListener`）](../x11/S19-transactional-event-listener.md)
- 改完还要通知别的模块做别的事 → [发事件通知大家，默认一错全停（ApplicationEventPublisher）](../x12/S20-application-event.md)
- 下游偶尔超时，加载要重试 → [X07 重试与升级：在 Spring Framework 里怎么写](../x7/README.md)
- 要限制同时打到下游的请求数 → [X13 限额与流控：在 Spring Framework 里怎么写](../x13/README.md)
- 缓存故障要降级、下游不通要换一条路 → [一种连不上就换下一种（SockJsClient）](../x7/S12-transport-fallback.md)

## 别和这些混

- 和 X07 的乐观重试环（S13）：都在比版本号。S13 比完是整段重做自己的修改；S40 比完是丢掉旧副本重新取。
- 和 X12 的事件通知链（S20）：S39 的通知走的就是通知链，多出来的规矩是：改源头只能走统一入口，回调里只作废、不重建。
- 和 X16 的心跳与租约（S37）：给缓存项一个过期时间最省事，但它只保证「最多旧这么久」；要求改了马上看到，用 S39 或 S40。
- 和 X10 发布与下线：缓存项被作废时可能还有人正拿着用，先摘掉、等用完再释放，照 X10。
- S39 和 S40：S39 是推，改的人负责通知，漏通知一处就留下一份旧的；S40 是拉，改的人只改版本号，代价是每次用都要比一下。

## 证据：这个框架里的全部实例

共 63 处，9 处贴合。「贴合」是固定流程、扩展点、检查三样都对得上；「部分」是缺一样，或者写法不同。每条实例有一张卡，带逐字源码。

- [S38 未命中填充（Fill on Miss）](S38.md)：贴合 6，部分 37
- [S39 改时通知失效（Invalidate on Change）](S39.md)：贴合 2，部分 9
- [S40 用时校验（Validate on Use）](S40.md)：贴合 1，部分 8

## 主要归在别处，但也用到它

- [合并定义后处理与重置通知（MergedBeanDefinitionPostProcessor）](../x12/cases/Z01-09.md) `Z01-09` → X12/NEW
- [自定义作用域 SPI（Scope / registerScope）](../x1/cases/Z01-16.md) `Z01-16` → X01/S02
- 类型转换的认领顺序（TypeConverterDelegate） `Z02-04` → [对不上的](../out.md)
- [构建期组件索引（spring.components / CandidateComponentsIndex）](../x2/cases/Z03-03.md) `Z03-03` → X02/S32
- 配置类 CGLIB 增强：@Bean 方法互调改为向容器要（ConfigurationClassEnhancer） `Z03-17` → [对不上的](../out.md)
- [事务内缓存写延后到提交后 TransactionAwareCacheDecorator](../x11/cases/Z05-15.md) `Z05-15` → X11/S19
- 按方法名约定的转换（ObjectToObjectConverter / IdToEntityConverter） `Z07-07` → [对不上的](../out.md)
- [切面与 Advisor 的自动发现（BeanFactoryAspectJAdvisorsBuilder / BeanFactoryAdvisorRetrievalHelper）](../x2/cases/Z09-11.md) `Z09-11` → X02/S32
- [异步方法执行支撑（AsyncExecutionAspectSupport）](../x11/cases/Z09-20.md) `Z09-20` → X11/S18
- [按限定名查找并缓存事务管理器（TransactionAspectSupport.determineTransactionManager）](../x1/cases/Z16-02.md) `Z16-02` → X01/S02
- [绑定标记抽象与命名参数展开（BindMarkers / NamedParameterExpander）](../x4/cases/Z17-16.md) `Z17-16` → X04/S07
- Hibernate 组件由容器创建并回退（SpringBeanContainer） `Z17-25` → [对不上的](../out.md)
- [监听连接恢复与退避 recoverAfterListenerSetupFailure](../x7/cases/Z18-08.md) `Z18-08` → X07/NEW
- [单连接共享代理 SingleConnectionFactory](../x12/cases/Z18-10.md) `Z18-10` → X12/S41
- [JMS 会话缓存池 CachingConnectionFactory](../x5/cases/Z18-12.md) `Z18-12` → X05/S09
- [@JmsListener 扫描与端点登记](../x2/cases/Z18-22.md) `Z18-22` → X02/S32
- [异常处理方法解析（@MessageExceptionHandler 与全局建议）](../x1/cases/Z19-21.md) `Z19-21` → X01/S02
- 容器过滤器代理到 Spring bean（DelegatingFilterProxy） `Z23-03` → [对不上的](../out.md)
- [会话空闲过期与清扫（ExpiredSessionChecker）](../x16/cases/Z23-28.md) `Z23-28` → X16/S37
- [资源版本策略 VersionStrategy](../x1/cases/Z26-33.md) `Z26-33` → X01/S02
- [静态资源响应流程 ResourceWebHandler](../x5/cases/Z26-35.md) `Z26-35` → X05/P01
- [ServerResponse 写出模板（AbstractServerResponse.writeTo → writeToInternal）](../x5/cases/Z27-12.md) `Z27-12` → X05/P01
- [@ExceptionHandler 查找与回退（ExceptionHandlerExceptionResolver）](../x1/cases/Z29-08.md) `Z29-08` → X01/S02
- [上下文定制器（ContextCustomizerFactory / ContextCustomizer）](../x12/cases/Z30-14.md) `Z30-14` → X12/NEW
- [上下文缓存的容量淘汰（DefaultContextCache.evictLruContextIfNecessary）](../x13/cases/Z30-16.md) `Z30-16` → X13/NEW
- [加载失败次数阈值（failureThreshold）](../x7/cases/Z30-17.md) `Z30-17` → X07/NEW
- [上下文层级（@ContextHierarchy 与父上下文链）](../x2/cases/Z30-21.md) `Z30-21` → X02/S14
