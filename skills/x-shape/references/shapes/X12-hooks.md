<!-- 由 tools/build_skill.py 从 shapes/X12-hooks.md 生成，不要手改。原文：https://github.com/amwtke/x-shape/blob/master/shapes/X12-hooks.md -->

# X12 钩子：主流程在固定的点上调用别人登记的回调：通知，或者拦截

<!-- gen:head:begin -->
> **回答的问题**：主流程走到某些关键点时，别的模块要知情、要插手、甚至要否决：怎样让它们接进来而不改主流程？
> **变体**：[S20 事件通知链](S20-notifier-chain.md)、[S22 钩子点与裁决栈](S22-hook-verdict-stack.md)、[S41 同接口套层](S41-wrapper-stack.md)、[S43 先缺省后定制](S43-defaults-then-customize.md)
> **对应的设计模式**：观察者、责任链、装饰器（直接）；中介者（相关）
> **也叫**：发布订阅、拦截器、过滤器、中间件、AOP 切面、策略执行点（PEP）、中间件的洋葱模型、装饰器、包装器（wrapper）、定制器（Customizer）、配置回调、修正钩子（fixup）
<!-- gen:head:end -->

## 这个构形是什么

<!-- gen:what:begin -->
主流程在几个固定的点上留出钩子，别的模块把回调登记上去，框架按次序挨个调用。回调的返回值算不算数是事先定好的：只是通知，还是可以一票否决。想在调用前后都插手、还要改入参和结果的，改用包一层的办法：同一个接口一层套一层，每层自己决定要不要往里传。只想在框架备好的对象上改几项的，用先缺省后定制：框架先填好缺省值，各方的回调按固定次序改同一个对象，改完由框架统一校验。

**生活里的例子**

- 机场登机：值机、安检、边检、登机口，一关不过就走不了。
- 公告栏：贴公告的人不知道谁会来看。
- 装修的验收节点：水电做完要验收，不通过不能往下做。

**业务里的例子**

- 下单前过黑名单、风控、限购、合规，任一拒绝即拒单。
- 订单状态变化后通知积分、短信、数据仓库。
- 审计日志、权限校验、数据脱敏。
- 公共组件的缺省配置加各团队的定制。

**业务文档里出现这些说法，就该想到它**：「通知」「订阅」「拦截」「检查」「审计」「任一不通过即」「在……之前先」「统一加一层」「定制」「覆盖默认值」「只写差异」
<!-- gen:what:end -->

> **机器能检查的描述**：[formal/X12-hooks.md](https://github.com/amwtke/x-shape/blob/master/formal/X12-hooks.md)。这个构形的规则在那里写成了检查器能跑的形式，和编程语言无关；落地时要定哪几件事、每种选择会有什么后果，也在那一页。

## 来历

这个构形是从 Linux 内核里「主流程不认识旁人，旁人却要知情或插手」的几处总结出来的：网络设备（网卡的状态变化）、文件系统事件（给 inotify 一类文件监控用的那一层）、内存管理里的地址区间失效通知，以及三处做检查的地方：LSM（内核里让 SELinux 等安全模块接进来的那一层）、netfilter（内核防火墙的包过滤点）、seccomp（限制进程能调哪些系统调用的过滤器）。第三个变体 S41 来自另一类场景：同一个接口一层套一层，比如网络设备上叠 vlan，块设备上叠 dm，网络排队规则里一层管一层。前两个变体直接来自内核；S41 的来历主要是 Kubernetes 的做法，内核只是旁证。第四个变体 S43 是 2026-12-25 加的：对照 Spring Boot 时「框架先备好缺省的对象，各方的回调再改几项」反复出现，回内核找到 5 家同样的做法（SCSI、spi-nor、ATA、网络设备、ASoC）后升格；它的前身是候选 C13。没有来自作者仓库的。

| 取自哪个系统 | 它在那里解决什么问题 | 总结成了哪个变体 |
|---|---|---|
| 网络设备状态变化 `call_netdevice_notifiers`（`net/core/dev.c:1730`） | 网卡启动、改地址、改 MTU 时，好几个模块都要知道，而网卡代码不该认识它们 | S20 事件通知链 |
| 文件系统事件 `fsnotify`（`fs/notify/fsnotify.c:492`） | 文件被打开、修改时，监控程序要收到消息，文件系统本身不认识监控程序 | S20 事件通知链 |
| 内存管理的地址区间失效通知 `invalidate_range_end`（`mm/mmu_notifier.c:495`） | 一段地址的映射要改了，用到它的其他模块必须先收到通知 | S20 事件通知链 |
| LSM 权限检查 `security_capable`（`security/security.c:630`） | 文件打开、执行等操作，要让多个安全模块各自表态，主流程只管问 | S22 钩子点与裁决栈 |
| netfilter 包过滤 `nf_hook_slow`（`net/netfilter/core.c:616`） | 一个网络包经过固定的几个点，各模块可以放行、丢弃或接管 | S22 钩子点与裁决栈 |
| seccomp 系统调用过滤 `seccomp_run_filters`（`kernel/seccomp.c:404`） | 用户装入多个过滤程序，每次系统调用都要问遍，取最严的一个结论 | S22 钩子点与裁决栈 |
| 网络设备叠层 `net/core/dev.c:8944`（`netdev_upper_dev_link`） | vlan 叠在网卡上，对外还是一块网卡；上下层的关系只在一个入口登记，转发要每个上层自己手写 | S41 同接口套层 |
| 网络排队规则（qdisc）`net/sched/sch_tbf.c:259`（`qdisc_enqueue`） | 限速层要把包交给里面一层，什么时候交、交不交由这一层自己定 | S41 同接口套层 |
| SCSI 设备配置 `drivers/scsi/scsi_scan.c:1086`（`sdev_configure`） | 中间层先给新设备填缺省值，各家主机驱动只改自己硬件不一样的几项，改完由块层校验队列限制，通过了才登记设备 | S43 先缺省后定制 |
| spi-nor 闪存的参数 `drivers/mtd/spi-nor/core.c:3117`（`spi_nor_init_params`） | 参数先取通用缺省，再让厂商、型号的修正钩子一层层盖，最后补齐没人填的 | S43 先缺省后定制 |

能确定它是反复出现的构形，是因为 S20 在 6 个以上独立子系统里出现，S22 在 5 个独立子系统里出现（LSM、netfilter、tc、seccomp、PCI 错误恢复）。更早的源头：《设计模式》一书（1994 年出版）收录了责任链和观察者这两个模式，对应这里的 S22 和 S20，见 [compare/linux-and-industry.md](https://github.com/amwtke/x-shape/blob/master/shapes/compare/linux-and-industry.md)；那一页同时说明，没有证据表明 netfilter 的钩子链参照过它。S41 要说得保守些：内核里「同一个接口可以叠多层」的有 6 家，但没有一家走完卡里的全部六步，各家写法也不统一，所以 S41 的规矩主要是对照 Kubernetes 的做法归纳的，内核只说明这种写法到处都有。S43 在内核里有 5 家，「缺省先设、回调后改」各家都有；「只在对象公开之前改」只有 SCSI、spi-nor、网络设备三家守；回调能报错、一出错就整体放弃的是 SCSI、spi-nor、ASoC，libata 和网络设备的回调没有返回值。每层只有一个槽位；开放清单下两方改同一项怎么办，是对照 Spring 归纳的。逐个变体的细节见下面「Linux 内核里」一节。

## 使用场景

需求里出现「某件事发生后，各方各自处理」或「在某一步之前，各方都要检查，任一不通过就拦下」，就该想到它：前者是通知（S20），后者是裁决（S22）。还有第三种：想把整个调用包起来，调用前后都做事、改入参和结果，甚至不往里传（S41）。第四种：框架已经备好一个能用的对象，各方只想在它启用之前改几项（S43）。先问一句：各方是只想知情、想有否决权、想把整个调用包起来，还是只想在框架备好的对象上改几项？四选一。

- **支付成功后各方各做各的（S20）**。需求里写「订单支付成功后，积分、库存、消息、风控各自处理，支付模块不能依赖它们」。不用它时，支付代码里依次调四个服务，每加一个下游就改一次支付代码，其中一个抛异常还会拖垮后面几个。用了之后，支付只管宣布「已支付」，框架按登记次序挨个通知，订阅者只认事件名和数据。以后加一个订阅方，只新写一个订阅者并登记。Spring 里的 `ApplicationEventPublisher.publishEvent()`、`@EventListener`、`ApplicationListener` 就是这个做法。
- **停用商户前各业务线表态（S20）**。需求里写「停用商户前，结算、营销、订单各业务线都有权说不行，有人说不行，已经同意并做了准备的要撤回」。不用它时，停用接口里写一串 if，撤回逻辑各处自己补，漏撤就留下半截状态。用了之后，事前事件可以被否决，框架在被否决时把回滚事件发给已经同意的前缀；业务只写「我同意或拒绝」和「撤回准备」两件事。以后加一条业务线，加一个订阅者。
- **配置变更通知（S20）**。需求里写「运维改了限流配置，网关、任务调度、监控都要在变更生效后知道」。不用它时，配置中心要认识每个使用方，使用方上下线就要改它。用了之后，配置模块只发「已变更」这个事实事件，谁关心谁订阅，事实事件不能被否决。以后多一个使用方，只多一个订阅者。
- **下单前的风控与合规检查（S22）**。需求里写「下单前要过黑名单、风控、限购、合规，任一拒绝即拒单，这些检查由不同团队各自开发」。不用它时，下单方法里一长串检查，谁先谁后靠代码位置，新增一项要改主流程。用了之后，钩子点定死位置、裁决枚举和「任一拒绝即停」的合并规则，没人挂时的缺省结果写在钩子点上；业务只写各自的检查者，返回放行或拒绝。以后加一项检查，只新写一个检查者并给个顺序号。Spring 里的 `HandlerInterceptor.preHandle()` 就是这个做法。
- **开放平台的请求入口（S22）**。需求里写「第三方请求进来要先验签、查限流、校权限，任一不过就直接拒绝并说明原因」。不用它时，每个接口各写一遍校验，漏掉一个就是安全漏洞。用了之后，入口只有一个钩子点，每个检查者给出放行或拒绝，被谁拦下由框架记录；业务只写各项检查。以后加一道校验，加一个检查者。Spring MVC 的 `HandlerInterceptor.preHandle()` 就是这类做法。Spring Security 的过滤器链也能拦下请求，但每个过滤器自己调下一个，归 S41。
- **发布前的检查关卡（S22）**。需求里写「上线前必须通过测试通过、变更审批、停服窗口三道检查，任一不过不能发」。不用它时，发布脚本里写死三道检查，换一个团队就复制一份改。用了之后，「发布前」是一个钩子点，每道检查是一个检查者，转人工审批可以返回「接管」；以后加一道检查不改发布流程。
- **数据导出前的脱敏与审批（S22、S20）**。需求里写「导出含手机号的报表要先审批、再脱敏，导出完成后记审计」。不用它时，导出代码里到处是判断，审计靠开发自觉。用了之后，导出前是裁决点，导出后是通知点，审计只是一个订阅者。以后加一条脱敏规则，加一个检查者。
- **给第三方客户端统一加打点、重试、限速（S41）**。需求里写「调用支付渠道要打点、重试、限流，三件事彼此独立，还要能按渠道分别开关」。不用它时，每个调用点自己写一遍计时、重试和限速，渠道一多就各写各的，改一处漏三处。用了之后，每件事是一层，和渠道客户端实现同一个接口，只覆盖要拦的方法，其余原样往下传；层的先后顺序只在一个地方定。以后加一件事（比如熔断），只新写一层并登记。Spring 里的 `MethodInterceptor`、`DelegatingDataSource` 就是这个做法。
- **给数据访问层套缓存或演练开关（S41）**。需求里写「仓储前面加一层缓存，读不到再查库，写了要让缓存失效；演练模式下所有写操作只记录、不真正执行」。不用它时，缓存判断和演练判断散在每个业务方法里，调用方还要知道有缓存。用了之后，缓存层只拦读和写，演练层只拦写，调用方拿到的仍是同一个仓储接口。以后加一种开关，多套一层，不改调用方。
- **公共 HTTP 客户端的缺省配置加各团队的定制（S43）**。需求里写「平台统一配好超时、连接池和公共请求头，各业务线只改自己不一样的几项，安全相关的几项谁也不许改」。不用它时，每个团队复制一份平台的配置再改，平台升级缺省值没人跟；或者各处在客户端建好之后再去改，改到一半已经有人在用。用了之后，框架先建好带缺省值的草稿，按「平台、模块、应用」的固定次序调各方的回调，全部跑完统一校验，通过了才把客户端交出去；安全相关的几项在定义里声明为锁定，回调一改就当场报错；业务只写一个改几项的回调。以后平台调缺省值，各团队的回调不用动。Spring Boot 的各种 `Customizer` 用的是其中「缺省先设、按次序改同一个对象」这一段，锁定项和统一校验多半要自己补。
- **租户参数的分层覆盖（S43）**。需求里写「租户的限额、开关先用平台缺省，再按行业模板改，最后是租户自己的设置；配错了不能上线」。不用它时，读参数的地方各自写「租户有就用租户的，没有就查模板，再没有用缺省」，三层的先后在每处都抄一遍。用了之后，层的次序只在定义里写一次，每一项最后是谁设的有记录，启用前整体校验。以后加一层（比如渠道），改定义里的一行。

**不适合的场景**

- 找到一个处理者就够，不需要每个都表态：用 X01 的认领链（S04），不要用拦截链。
- 检查逻辑本身是一张「条件加动作」的数据表，由运营配置：用 X03 的规则表（S23），钩子留给用代码写的检查者。
- 要长期合成一个共享的值（例如某客户的单日限额），而不是对每次请求现场表态：用 X13 的约束聚合（S25）。
- 只要一个「过不过」的结论，不需要改入参和结果：用 S22，不要套层。套层是给「要改东西或要控制调几次」准备的。
- 使用者要的是把框架备好的对象整个换掉，不是改几项：用 X01 的接口表（S01）或可切换策略（S03），不要用 S43。S43 的回调也不给结论，要「行不行」用 S22。

## 你早就见过它

<!-- gen:seen:begin -->
**Linux 内核里**：通知链、LSM 安全钩子、netfilter 钩子；先缺省后定制见 SCSI 的设备配置回调、spi-nor 的参数修正钩子。详见下面「Linux 内核里」一节。

**业界软件里最常见的几处**（每一行都对照官方文档或官方源码核对过）：

| 软件 | 在哪里 | 怎么对上的 | 变体 |
|---|---|---|---|
| [Spring](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spring.md) | `ApplicationEventPublisher.publishEvent()`、`@EventListener`、`ApplicationListener` | 发布方只宣布事件，不知道谁在听；`ApplicationListener` 的 Javadoc 自称基于观察者模式，监听器可用 `@Order` 定次序。 | S20 |
| [Spring](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spring.md) | `HandlerInterceptor.preHandle()` | `preHandle` 返回 false 就中止，后面的拦截器和处理器都不再执行。 | S22 |
| [Spring](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spring.md) | `FilterChainProxy`、`SecurityFilterChain` | 按匹配的 `SecurityFilterChain` 里的过滤器列表依次执行，每个过滤器自己调下一个，不调就停在这里。 | S41 |
| [Node.js 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/nodejs.md) | Express 中间件的 `next()` | 部分对应：每个中间件自己决定调不调 `next()`，但一般不在它返回后再做事；不结束响应也不调 `next()`，请求就卡在那里。 | S41 |
| [Python 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/python.md) | Django 信号（`post_save`、`request_finished`、`@receiver`） | 发送方只管发信号，接收方用 `@receiver` 各自登记，发送方不知道谁在听。 | S20 |
| [MySQL](https://github.com/amwtke/x-shape/blob/master/shapes/compare/mysql.md) | `BEFORE INSERT` 触发器与 `SIGNAL` | BEFORE 触发器失败则这一行不执行，整条语句失败；SIGNAL 是主动报错的办法。 | S22 |
| [Spring](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spring.md) | `MethodInterceptor`、`invoke(MethodInvocation)` | 拦截器套在目标前面，自己在 `invoke` 里决定调不调 `proceed()`，调用前后都能做事。 | S41 |
| [Python 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/python.md) | Django 中间件 | 每层拿到 `get_response`（里面的那一层），调它之前、之后都能做事，也可以不调就直接返回响应，里面的各层和视图都不会执行；官方文档把它比作洋葱。 | S41 |

<details>
<summary>全部 56 处对照：Spring 8、Spring Boot 3、Redis 3、Kafka 6、MySQL 7、Node.js 9、Python 10、Spark 4、Elasticsearch 6（点开看）</summary>

写着「部分对应」的行，是只对上一部分，差在哪里写在同一格里。出处链接在各软件的对照页。

| 软件 | 在哪里 | 怎么对上的 | 变体 |
|---|---|---|---|
| [Spring](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spring.md) | `ApplicationEventPublisher.publishEvent()`、`@EventListener`、`ApplicationListener` | 发布方只宣布事件，不知道谁在听；`ApplicationListener` 的 Javadoc 自称基于观察者模式，监听器可用 `@Order` 定次序。 | S20 |
| [Spring](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spring.md) | `FilterChainProxy`、`SecurityFilterChain` | 按匹配的 `SecurityFilterChain` 里的过滤器列表依次执行，每个过滤器自己调下一个，不调就停在这里。 | S41 |
| [Spring](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spring.md) | `HandlerInterceptor.preHandle()` | `preHandle` 返回 false 就中止，后面的拦截器和处理器都不再执行。 | S22 |
| [Spring](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spring.md) | `AuthorizationManagers.anyOf()`、`allOf()` | 部分对应：把多个 `AuthorizationManager` 合成一个，两个方法是任一同意与全部同意两种合并规则。 | S22 |
| [Spring](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spring.md) | 旧版 `AccessDecisionManager` 及 `AffirmativeBased` 等三个实现 | 各投票者表态，三种实现对应三种合并规则；6.0 起弃用，7.0 起移入 `spring-security-access` 模块，尚未删除。 | S22 |
| [Spring](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spring.md) | `DelegatingDataSource` | 这个类把所有调用原样转给目标 `DataSource`，子类只重写自己要拦的方法（例如 `getConnection()`）。 | S41 |
| [Spring](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spring.md) | `MethodInterceptor`、`invoke(MethodInvocation)` | 拦截器套在目标前面，自己在 `invoke` 里决定调不调 `proceed()`，调用前后都能做事。 | S41 |
| [Spring](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spring.md) | `WebBindingInitializer`、`@InitBinder` | 数据绑定器先新建出来（不配任何初始化器也能绑定），再按固定次序改同一个绑定器：全局初始化器在前，控制器里的 `@InitBinder` 方法在后；`@InitBinder` 方法必须返回 void。 | S43 |
| [Spring Boot](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spring-boot.md) | `ApplicationStartingEvent` 到 `ApplicationReadyEvent`、`ApplicationFailedEvent` | 启动走到每个阶段都发事件，由 `EventPublishingRunListener` 把回调转成事件；谁关心谁监听。 | S20 |
| [Spring Boot](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spring-boot.md) | `EnvironmentPostProcessor` | 环境先建好、配好缺省的属性源，登记的处理器再按次序依次改同一个环境，全部跑完环境才拿去用；处理器不表决。 | S43 |
| [Spring Boot](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spring-boot.md) | `WebServerFactoryCustomizer`、`WebServerFactoryCustomizerBeanPostProcessor` | 内置服务器的工厂先按缺省值建好，后处理器把容器里所有定制器排好序，挨个改同一个工厂，改完才用它建服务器；不写定制器照样能启动。 | S43 |
| [Redis](https://github.com/amwtke/x-shape/blob/master/shapes/compare/redis.md) | `notify-keyspace-events` | 键被修改或过期时发布事件，订阅者各自接收，发布方不知道谁在听。 | S20 |
| [Redis](https://github.com/amwtke/x-shape/blob/master/shapes/compare/redis.md) | `RedisModule_SubscribeToServerEvent()` | 模块登记对服务器事件（复制角色变化、持久化、关闭等）的回调，服务器逐个通知。 | S20 |
| [Redis](https://github.com/amwtke/x-shape/blob/master/shapes/compare/redis.md) | `RedisModule_RegisterCommandFilter()` | 部分对应：每条命令执行前依次过所有已登记的过滤器，但过滤器只能改写命令，不能拒绝。 | S22 |
| [Kafka](https://github.com/amwtke/x-shape/blob/master/shapes/compare/kafka.md) | `interceptor.classes` 与 `ProducerInterceptor.onSend()` | 多个拦截器按配置次序在发送前依次经过，可以改写记录。 | S22 |
| [Kafka](https://github.com/amwtke/x-shape/blob/master/shapes/compare/kafka.md) | `CreateTopicPolicy.validate()`、`AlterConfigPolicy.validate()` | 可插拔的否决钩子，参数不合规就抛 PolicyViolationException 拒绝这次操作。 | S22 |
| [Kafka](https://github.com/amwtke/x-shape/blob/master/shapes/compare/kafka.md) | `Authorizer.authorize(requestContext, actions)` | broker 处理每个请求前的固定检查点，返回每个动作的放行或拒绝结论。 | S22 |
| [Kafka](https://github.com/amwtke/x-shape/blob/master/shapes/compare/kafka.md) | `ConsumerRebalanceListener`、`MetricsReporter`、`KafkaStreams.StateListener` | 一方宣布发生了什么，登记过的监听器各自收到通知。 | S20 |
| [Kafka](https://github.com/amwtke/x-shape/blob/master/shapes/compare/kafka.md) | Streams 的 `rocksdb.config.setter`：`RocksDBConfigSetter.setConfig()` | Streams 先建好 RocksDB 的选项对象并填上缺省值，开库之前调用使用者的回调改同一个对象，不配回调照样能开库；只有这一个回调位置。 | S43 |
| [Kafka](https://github.com/amwtke/x-shape/blob/master/shapes/compare/kafka.md) | Connect 的 `rest.extension.classes`：`ConnectRestExtension.register()` | 部分对应：worker 先登记好自带的 REST 资源，启动 REST 上下文之前按配置次序调用各扩展，让它们往同一份 `ResourceConfig` 里添组件；已经登记过的组件再登记会被忽略，所以组件只能追加，后来者盖不掉先来的。 | S43 |
| [MySQL](https://github.com/amwtke/x-shape/blob/master/shapes/compare/mysql.md) | `BEFORE INSERT` 触发器与 `SIGNAL` | BEFORE 触发器失败则这一行不执行，整条语句失败；SIGNAL 是主动报错的办法。 | S22 |
| [MySQL](https://github.com/amwtke/x-shape/blob/master/shapes/compare/mysql.md) | `validate_password` 组件 | 部分对应：设置明文密码的语句先过强度策略检查，不合格返回错误并拒绝。 | S22 |
| [MySQL](https://github.com/amwtke/x-shape/blob/master/shapes/compare/mysql.md) | `Trans_observer`（`before_commit`、`after_commit` 等） | 插件登记这组事务回调挂进提交流程，组复制插件用 `register_trans_observer()` 登记。 | S20 |
| [MySQL](https://github.com/amwtke/x-shape/blob/master/shapes/compare/mysql.md) | `AFTER` 触发器 | 只有 BEFORE 触发器和行操作都成功之后才执行。 | S20 |
| [MySQL](https://github.com/amwtke/x-shape/blob/master/shapes/compare/mysql.md) | 触发器里的 `SET NEW.列名`（`BEFORE INSERT`） | 服务器先拿一条填好列缺省值的空行，写入语句给的值，再按建立次序（或 `FOLLOWS`、`PRECEDES` 指定的次序）跑这张表的 BEFORE 触发器，各个触发器改同一行，后跑的盖住先跑的；跑完检查非空和 CHECK 约束，通过才写入。 | S43 |
| [MySQL](https://github.com/amwtke/x-shape/blob/master/shapes/compare/mysql.md) | 系统变量 `init_connect` | 客户端连上来时，会话变量先按全局值初始化；服务器在执行它的第一条命令之前先跑一遍管理员写的这串 SQL，可以改这个会话的设置，执行出错就断开连接。只有这一个槽位；有 `CONNECTION_ADMIN`、`SUPER` 权限、密码已过期或还没做完多因子认证注册的账户会跳过。 | S43 |
| [MySQL](https://github.com/amwtke/x-shape/blob/master/shapes/compare/mysql.md) | `handler::get_extra_columns_and_keys()` | 建表时服务器先按语句把数据字典里的表定义对象填好，存进字典之前调一次存储引擎的这个方法，引擎往同一个对象里补自己需要的隐藏列和索引（InnoDB 在没有可用的主键时补 `DB_ROW_ID`）；缺省实现什么都不做。 | S43 |
| [Node.js 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/nodejs.md) | Node 核心 `EventEmitter`、`diagnostics_channel` | 发布方只管触发，订阅者各自登记，触发时按登记顺序同步调用。 | S20 |
| [Node.js 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/nodejs.md) | Express 中间件的 `next()` | 部分对应：每个中间件自己决定调不调 `next()`，但一般不在它返回后再做事；不结束响应也不调 `next()`，请求就卡在那里。 | S41 |
| [Node.js 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/nodejs.md) | Fastify `fastify.addHook()` 的请求钩子 | 固定顺序是 onRequest、preParsing、preValidation、preHandler、preSerialization、onSend、onResponse。 | S22 |
| [Node.js 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/nodejs.md) | webpack 依赖的 tapable：`SyncBailHook`、`SyncWaterfallHook` | 钩子类名定合并规则：Bail 有返回值就停，Waterfall 把返回值传给下一个。 | S22 |
| [Node.js 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/nodejs.md) | Koa 的 `await next()` | 每个中间件手里只有下一层，`next()` 之前的代码先跑、之后的代码在回来时跑，调不调 `next()` 由这一层自己定。 | S41 |
| [Node.js 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/nodejs.md) | Fastify `fastify.addHook('onRoute', (routeOptions) => …)` | 部分对应：注册路由时，之前登记的 `onRoute` 钩子依次改同一个 `routeOptions`，改完才检查钩子函数、把路由挂进路由器。差在交给钩子的主要是使用者写的选项，`bodyLimit` 这类服务器缺省值在钩子之后才补。 | S43 |
| [Node.js 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/nodejs.md) | Sequelize 的 `beforeDefine` 钩子 | 部分对应：定义模型时先并好全局 `define` 和本次的选项，再让钩子依次改同一份字段定义和选项，之后才据此建出模型并检查字段类型。差在 `timestamps` 等框架缺省值是钩子跑完才补的。 | S43 |
| [Node.js 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/nodejs.md) | Vite 插件的 `config` 钩子 | 部分对应：各插件按固定次序改同一份配置（直接改，或返回一小块深度合并进去），之后才解析出最终配置。差在交给插件的是配置文件和命令行合出的原始配置，缺省值后面才补，插件改的还会盖过使用者写的。 | S43 |
| [Node.js 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/nodejs.md) | Babel 插件的 `manipulateOptions(options, parserOpts)` | 框架先拼好带缺省值的解析和生成选项，解析代码之前让各插件依次改同一份，语法插件就在这里打开解析器的语法开关；一个插件都不写这个回调也照样编译。 | S43 |
| [Python 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/python.md) | Django 信号（`post_save`、`request_finished`、`@receiver`） | 发送方只管发信号，接收方用 `@receiver` 各自登记，发送方不知道谁在听。 | S20 |
| [Python 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/python.md) | Django 中间件 | 每层拿到 `get_response`（里面的那一层），调它之前、之后都能做事，也可以不调就直接返回响应，里面的各层和视图都不会执行；官方文档把它比作洋葱。 | S41 |
| [Python 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/python.md) | DRF 的 `permission_classes` | 视图运行前逐个检查列表里的权限类，任何一个不过就抛异常，视图主体不运行。 | S22 |
| [Python 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/python.md) | 标准库 `sys.addaudithook()`（PEP 578） | 运行时在审计事件上按顺序调用登记的钩子，钩子抛异常就能中止这次操作。 | S22 |
| [Python 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/python.md) | pluggy 的 `firstresult=True`、`tryfirst`、`trylast` | 部分对应：钩子按登记顺序调用，可用 `tryfirst`、`trylast` 调次序，`firstresult` 让第一个有结果的接管。 | S22 |
| [Python 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/python.md) | WSGI 中间件（PEP 3333） | 部分对应：中间件对服务器是应用，对被包的应用是服务器，同一个接口一层套一层；规范没有规定层数上限或统一转发。 | S41 |
| [Python 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/python.md) | Scrapy 插件的 `update_settings(settings)`（`ADDONS`） | 设置对象带着缺省值建好，爬虫类的 `update_settings()` 和 `ADDONS` 里的插件按固定次序改同一个对象；每项值带优先级，插件按文档要求用 `addon` 优先级写时盖不过项目和爬虫的配置。扩展建完就 `freeze()`，之后不能再改，没有统一校验；不装插件照样能跑。 | S43 |
| [Python 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/python.md) | SQLAlchemy 连接池的 `connect` 事件（`PoolEvents.connect`） | 驱动新建出一条数据库连接后，登记的监听函数按次序依次在同一条连接上设会话参数（例如打开 SQLite 外键），跑完连接才交给使用者；某个函数抛异常就关掉这条连接。一个都不登记也能用。 | S43 |
| [Python 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/python.md) | Sphinx 的 `config-inited` 事件 | 配置对象读完 `conf.py`、带着各项缺省值建好后，扩展登记的回调按 `priority` 从小到大依次改同一个对象；内置的类型检查也排在同一队里（优先级 800，扩展缺省 500），类型不对只发警告，跑完才建项目开始构建。 | S43 |
| [Python 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/python.md) | setuptools 的 `setuptools.finalize_distribution_options` 入口点 | `Distribution` 对象在构造时，所有装了的插件按 `order` 从小到大依次改同一个对象，不装插件照样能打包；之后才读 `setup.cfg`、`pyproject.toml`，跑完回调没有专门的统一校验。 | S43 |
| [Spark](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spark.md) | `SparkListener`、`LiveListenerBus` | 调度事件（onJobStart、onStageCompleted、onTaskEnd 等）异步投递给登记的监听器。 | S20 |
| [Spark](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spark.md) | `StreamingQueryListener`、`QueryExecutionListener` | 流查询开始、进展、结束，批查询成功或失败，都会回调登记的监听器。 | S20 |
| [Spark](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spark.md) | `SparkSessionExtensions.injectCheckRule()` | 注入的检查规则在分析阶段之后执行，发现问题就抛异常，否决这条查询。 | S22 |
| [Spark](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spark.md) | `spark.kubernetes.driver.pod.featureSteps`、`spark.kubernetes.executor.pod.featureSteps`、`KubernetesFeatureConfigStep.configurePod` | 框架先取模板 Pod 或空白 Pod，内置步骤按固定顺序填好，再按配置里列的次序调用使用者登记的步骤，每步接过上一步的 Pod、改完交给下一步（接口约定要保留原有内容）；一个都不登记也照常建 Pod。全部跑完没有对结果的整体校验。 | S43 |
| [Elasticsearch](https://github.com/amwtke/x-shape/blob/master/shapes/compare/elasticsearch.md) | `AllocationDeciders`、`Decision.Type`（`NO`、`THROTTLE`、`YES`） | 问遍所有 decider 取最不利的一个，遇到 NO 立刻停；THROTTLE 比 YES 更不利。 | S22 |
| [Elasticsearch](https://github.com/amwtke/x-shape/blob/master/shapes/compare/elasticsearch.md) | `ActionFilter`（`order()`、`apply`） | action 执行前按 order 从小到大过一遍过滤器链，每个过滤器自己调 `chain.proceed` 才往下走，不调就停在这里。 | S41 |
| [Elasticsearch](https://github.com/amwtke/x-shape/blob/master/shapes/compare/elasticsearch.md) | `ClusterStateListener.clusterChanged`、`ClusterStateApplier.applyClusterState` | 集群状态变化时通知登记的监听者；applier 在状态对外可见之前被调用。 | S20 |
| [Elasticsearch](https://github.com/amwtke/x-shape/blob/master/shapes/compare/elasticsearch.md) | `IndexEventListener`、`SearchOperationListener` | 分片创建、启动、关闭和搜索各阶段都有 default 空方法，登记的监听者按需覆盖。 | S20 |
| [Elasticsearch](https://github.com/amwtke/x-shape/blob/master/shapes/compare/elasticsearch.md) | Java 客户端 `Rest5ClientBuilder.setRequestConfigCallback`、`setConnectionConfigCallback`、`setConnectionManagerCallback`、`setHttpClientConfigCallback`（低层客户端 `RestClientBuilder` 只有请求配置和 HTTP 客户端两个回调） | `build()` 里备好带缺省超时、连接数的各个配置构建器，按请求配置、连接配置、连接池、HTTP 客户端的固定顺序交给使用者登记的回调去改，改完才建出客户端并启动；一个回调都不设也能用。每种回调只留一个，再设一次顶掉前一个；用 `setHttpClient` 直接给现成客户端时这些回调都不跑。 | S43 |
| [Elasticsearch](https://github.com/amwtke/x-shape/blob/master/shapes/compare/elasticsearch.md) | `Plugin.onIndexModule(IndexModule)`、`IndicesService.createIndexService` | 节点先建好带内置慢日志监听器的 `IndexModule`，再按插件装载顺序（被依赖的插件在前）逐个调 `onIndexModule`，让插件往同一个对象上加监听器、相似度算法、读取器包装等；之后冻结，没人设的项用缺省实现建出索引服务，再改会抛异常。同名相似度、`setReaderWrapper` 这类只能有一份的项，第二个插件再设会报错，不是后者盖前者。 | S43 |

</details>
<!-- gen:seen:end -->

## 用起来是什么样

### 框架管什么
- 钩子点的清单：名字、在哪个位置触发、回调的返回值算不算数（只是通知，还是可以否决）。
- 把登记的回调按次序挨个调用；需要否决的点上，遇到第一个拒绝就停止，不再调用后面的回调。
- 没有人登记时的默认结果：放行还是拒绝，由钩子点定义写死，不靠业务代码临时判断。检查者能答「没意见」的，全都没意见时的结论也要写明。
- 调用方（下单流程、订单状态机）不认识任何一个回调的实现类，加一个回调不改调用方的代码。
- （S22）把各个检查者的裁决合并成一个结论；合并规则（第一个拒绝就停、还是都问一遍取最严）由钩子点定义一次，不是回调自己商量出来的。
- （S20）事前事件如果带了否决，拒绝发生之后要把已经同意的回调再叫一遍、通知它们撤回准备。
- （S41）层的登记只有一个入口，层的先后顺序在这里定；其他地方不能自己偷偷再包一层。层数有上限，不许套成环。
- （S41）没拦的方法由框架代做原样转发，不用每层手抄；拆的时候按相反顺序，先拆最外层。
- （S43）先建对象、填缺省值，一个回调都不登记也能用；回调在对象交出去之前按固定的层次跑，后跑的盖住先跑的；哪个回调出错，整个对象不启用。
- （S43）全部回调跑完由框架收口：没人填的补缺省，整体校验一次，通过了才启用；启用之后这批回调不再跑。

### 你写什么
- 一个回调类或一个函数：接收一个上下文对象，返回这个钩子点允许的几种结果之一，几十行以内。
- 登记时给的名字和顺序号：名字用于排错时指认是谁拦下的，顺序号决定和别的回调谁先谁后。
- （S22）检查者只返回放行、拒绝、或者转交处理，不越权直接操作订单；检查逻辑本身可以很复杂，但对外只暴露这一个返回值。
- （S20）订阅者只认事件名字和事件带的数据，不引用、不依赖发出事件的那个模块。
- 否决时附带的原因，供调用方展示或者记日志，一行字符串或一个错误码即可。
- （S41）一个类，实现和被包的那一层同样的接口，只覆盖自己要拦的几个方法；手里拿着下一层，调不调、调几次由这一层自己定；默认恰好调一次，不调或调多次要在登记时声明次数。
- （S43）一个回调：入参是框架备好的对象（或草稿），只改自己关心的几项，不返回结论，不新建对象，也不把它存起来以后再改。登记时说明自己在哪一层。

### 写错了谁来拦
| 写错的情况 | 谁来拦 | 内核里的做法 |
|---|---|---|
| 回调返回了约定之外的值 | 运行时检查 | netfilter 的 `nf_hook_slow` 在 `switch` 之外的分支直接 `WARN_ON_ONCE(1)`（`net/netfilter/core.c:641`） |
| 同一个名字重复登记 | 运行时检查 | 通知链登记时发现同一节点已在链上就拒绝（`kernel/notifier.c:22` 附近的 `WARN` 加 `-EEXIST`） |
| 必须实现的钩子没有实现 | 启动时校验 | LSM 的钩子登记数组和声明数量对不上时在 `security_add_hooks` 直接让内核无法启动（`security/lsm_init.c:367`） |
| 回调之间靠谁先登记决定顺序，而不是显式声明 | 只能靠评审 | netfilter 按 `reg->priority` 比较插入位置，同优先级时后登记者排前（`net/netfilter/core.c:151`），顺序在 `CONFIG_DEBUG_MISC` 打开时才校验升序（`:173`），平时无人拦 |
| 已经否决的事件还被后面的回调当作已发生处理 | 只能靠评审 | 通知链里内核也只靠约定：`NETDEV_UP` 这一事件旁的注释写明「不能否决」（`include/linux/netdevice.h:3146`），并没有机器检查 |
| 回调签名和钩子点声明的上下文类型不符（例如该返回枚举却返回裸整数） | 编译器 | 通知链按 `atomic_notifier_head` 等四种链头结构体绑定登记和调用函数，混用无法通过编译（`include/linux/notifier.h:60`） |
| （S41）套层时层数太多或套成环 | 运行时检查 | 网络设备登记上下层关系时返回 `-EMLINK`（`net/core/dev.c:8890`）；qdisc 的 `check_loop` 拒绝套成环（`net/sched/sch_api.c:1421`） |
| （S41）某一层漏转发了接口里的某个方法 | 只能靠评审 | 内核里没有一家检查「该转发的是否都转发了」：vlan 手写整张 `vlan_netdev_ops` 表（`net/8021q/vlan_dev.c:1010`），漏了没人拦 |
| （S43）回调把某一项改成了不合法的值 | 运行时检查 | SCSI 的回调改完，草稿里的队列限制由 `queue_limits_commit_update` 里的 `blk_validate_limits` 校验（`block/blk-settings.c:565`），不过就返回 `-EINVAL`，设备不启用；回调直接写在设备对象上的项不经这道校验 |
| （S43）回调出错了，对象却带着改了一半的结果启用 | 运行时检查 | SCSI 的 `sdev_configure` 返回非零就 `queue_limits_cancel_update` 丢掉草稿（`drivers/scsi/scsi_scan.c:1088`） |
| （S43）两个回调改了同一项，谁后跑谁算数 | 只能靠评审 | 内核里没有检查：每一层只有一个槽位，先后写死在调用它们的函数里（spi-nor 的厂商级先、型号级后，`drivers/mtd/spi-nor/core.c:2949-2962`）；槽位上来了第二方是直接顶掉先来的（声明要接管这块板子的 ASoC 组件驱动，会换掉机器驱动填的 `be_hw_params_fixup`，`sound/soc/soc-core.c:2034-2040`）。开放清单要自己在收口时查 |

表里前三种「谁来拦」的行，落地成业务框架时应当做成 `build()` 时的检查或者对应的单元测试，不要指望运行到生产环境才发现。

## 变体：怎么选

<!-- gen:variants:begin -->
先回答这个问题：**别的模块是只想知情、想有否决权、想把整个调用包起来，还是只想在框架备好的对象上改几项？**

| 变体 | 什么时候用它 | 它规定了什么 | 详细 |
|---|---|---|---|
| **S20 事件通知链** | 只想知情：回调不能改变结果，只是告诉订阅者发生了什么。 | 一方只管宣布「发生了什么」，不知道谁在听；想知道的各自订阅，框架按登记的次序挨个通知。 | [规格卡](S20-notifier-chain.md) · [源码走读](https://github.com/amwtke/x-shape/blob/master/shapes/examples/S20-notifier-chain.md) |
| **S22 钩子点与裁决栈** | 想有否决权：每个回调给出裁决，有人拒绝就拒绝。 | 主流程在几个固定的检查点上依次询问所有登记的检查者，每个给出裁决（放行、拒绝、接管），任何一个拒绝就拒绝。 | [规格卡](S22-hook-verdict-stack.md) · [源码走读](https://github.com/amwtke/x-shape/blob/master/shapes/examples/S22-hook-verdict-stack.md) |
| **S41 同接口套层** | 想把整个调用包起来：调用前后都能做事，能改入参和结果，也能不往里传。每层的接口和被包的那一层一样。 | 一层实现包着同一个接口的下一层：大多数调用原样往下传，只拦自己关心的那几个。每层自己决定要不要往里传；层的先后顺序只在一个地方定。 | [规格卡](S41-wrapper-stack.md) · [源码走读](https://github.com/amwtke/x-shape/blob/master/shapes/examples/S41-wrapper-stack.md) |
| **S43 先缺省后定制** | 只想在框架备好的对象上改几项：框架先填缺省值，各方的回调按固定次序改同一个对象，后跑的盖住先跑的，改完统一校验。回调不表决，也不包住主流程。 | 框架先把对象建好并填上缺省值，再在对象交出去之前按固定次序调用各方登记的回调：各方只改自己关心的几项，后跑的盖住先跑的；全部跑完由框架统一补齐、校验，通过了才启用。 | [规格卡](S43-defaults-then-customize.md) · [源码走读](https://github.com/amwtke/x-shape/blob/master/shapes/examples/S43-defaults-then-customize.md) |
<!-- gen:variants:end -->

## Linux 内核里

这是内核里最常见的构形之一：前两张卡就独立核实了近 10 个子系统（通知链一侧 6 个以上，裁决栈一侧 5 个），覆盖网络、文件系统、权限、设备模型、内存管理等几乎所有子系统。第三张卡 S41 的证据弱一些：内核里有 6 家「同一个接口可以叠多层」，但没有一家走完全部六步，写法也不统一，置信度中等。第四张卡 S43 有 5 家，主线一致，置信度同样是中等：五步全有的只有 SCSI，「回调只在对象公开之前跑」只有三家守（libata、ASoC 之后还会再跑），而且内核里没有开放清单。

| 变体 | 内核里的哪一块 | 框架是谁 | 接进来的各家要写什么 |
|---|---|---|---|
| S20 | 网络设备状态变化 | `kernel/notifier.c` 的通知链加 `net/core/dev.c:1730` 的 `call_netdevice_notifiers` | 各模块实现 `notifier_call(nb, event, data)`，在 `switch` 里只处理自己关心的事件 |
| S20 | 文件系统事件（inotify、fanotify） | `fs/notify/fsnotify.c:492` 的 `fsnotify` 入口，按掩码过滤订阅者 | 实现 `struct fsnotify_ops` 里的 `handle_event`，按需声明自己关心哪些掩码 |
| S20 | 内存管理的地址区间失效通知 | `mm/mmu_notifier.c` 的 `__mmu_notifier_invalidate_range_start/end` | 实现 `struct mmu_notifier_ops`，`invalidate_range_start` 失败时不得实现对应的 `end`（否则 `WARN_ON`，`mm/mmu_notifier.c:495`） |
| S22 | 文件打开、执行等权限检查 | `security/security.c:630` 的 `security_capable` 等一系列入口，统一走 `call_int_hook` 宏 | 各安全模块（SELinux、AppArmor 等）实现对应的钩子函数，返回值非默认即拒绝 |
| S22 | 网络包过滤 | `net/netfilter/core.c:616` 的 `nf_hook_slow` | 各模块注册 `struct nf_hook_ops`，返回 `NF_ACCEPT`、`NF_DROP` 等封闭枚举值之一 |
| S22 | 系统调用过滤 | `kernel/seccomp.c:404` 的 `seccomp_run_filters`，所有过滤器都跑一遍取最严 | 用户态装入的 BPF 过滤程序，返回值用数值大小编码严厉程度 |
| S41 | 网络设备叠层（vlan、macvlan、bond） | `net/core/dev.c:8944` 的 `netdev_upper_dev_link`，上下层关系只在这一个入口登记，超限返回 `-EMLINK`（`net/core/dev.c:8890`） | 整张 `net_device_ops` 自己手写，没拦的方法也要逐个转发（`vlan_netdev_ops`，`net/8021q/vlan_dev.c:1010`） |
| S41 | 网络排队规则（qdisc）树 | `net/sched/sch_api.c:1421` 的 `check_loop`，防止套成环 | 实现 `enqueue` 与 `dequeue`，内层调用 `qdisc_enqueue`，拿 `NET_XMIT_SUCCESS` 比较结果（`net/sched/sch_tbf.c:259`） |
| S43 | SCSI 设备配置 | `drivers/scsi/scsi_scan.c:875` 的 `scsi_add_lun`：取草稿、按例外表改、调回调、校验写回、登记设备 | 主机驱动实现 `sdev_configure`（`include/scsi/scsi_host.h:223`），改队列限制的草稿和设备对象上自己关心的几项，返回 0 或错误码 |
| S43 | spi-nor 闪存的参数 | `drivers/mtd/spi-nor/core.c:3117` 的 `spi_nor_init_params`：先填缺省（这一步没有钩子），再读芯片自报的参数表（或者走不读表的路径），最后收尾；缺省之后的几个阶段留了厂商和型号的钩子，走哪条路径决定哪些钩子会跑 | 厂商和型号各填一份 `struct spi_nor_fixups`（`drivers/mtd/spi-nor/core.h:428`），只写要修正的那几个钩子 |

S41 的另外几家（块设备、中断域、i2c 复用器、clk）见 [S41 规格卡](S41-wrapper-stack.md) 第 4 节。S43 的另外三家（ATA、网络设备、ASoC）见 [S43 规格卡](S43-defaults-then-customize.md) 第 4 节。每个变体各有一页源码走读，见上面「变体：怎么选」表格的最后一列。

## 对应的设计模式

<!-- gen:gof:begin -->
| 模式 | 关系 | 说明 | 业界软件里的例证 |
|---|---|---|---|
| 观察者 Observer | 直接 | S20 就是观察者。 | [Spring](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spring.md)：`ApplicationEventPublisher.publishEvent()`、`@EventListener`、`ApplicationListener`<br>[Spring Boot](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spring-boot.md)：`ApplicationStartingEvent` 到 `ApplicationReadyEvent`、`ApplicationFailedEvent`<br>[Node.js](https://github.com/amwtke/x-shape/blob/master/shapes/compare/nodejs.md)：Node 核心 `EventEmitter`、`diagnostics_channel`<br>[Python](https://github.com/amwtke/x-shape/blob/master/shapes/compare/python.md)：Django 信号（`post_save`、`request_finished`、`@receiver`） |
| 责任链 | 直接 | S22 和 S41 都是责任链的过滤器形态，每一环都能放行或拦下：S22 的每一环只交结论，由框架决定往不往下走；S41 的每一环自己调下一环。 | [Spring](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spring.md)：`HandlerInterceptor.preHandle()`<br>[Spring](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spring.md)：`FilterChainProxy`、`SecurityFilterChain`<br>[Node.js](https://github.com/amwtke/x-shape/blob/master/shapes/compare/nodejs.md)：Express 中间件的 `next()` |
| 装饰器 Decorator | 直接 | S41 就是装饰器：包一层同样的接口，调用前后各做一点事，再决定要不要往里传。S20、S22 不包裹主流程，只在固定的点上被调用。 | [Spring](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spring.md)：`DelegatingDataSource`<br>[Node.js](https://github.com/amwtke/x-shape/blob/master/shapes/compare/nodejs.md)：Koa 的 `await next()`<br>[Python](https://github.com/amwtke/x-shape/blob/master/shapes/compare/python.md)：Django 中间件 |
| 中介者 Mediator | 相关 | 发布方和订阅方互不认识，中间隔着框架。 |  |

23 个模式的完整对照见 [compare/design-patterns.md](https://github.com/amwtke/x-shape/blob/master/shapes/compare/design-patterns.md)，例证的出处在各软件的对照页里。
<!-- gen:gof:end -->

## 别用错

<!-- gen:confuse:begin -->
- 和 X01 的认领链（S04）：认领链找到一个处理者就停；拦截链是每个都要过，除非有人拦下。
- 和 X03 的规则表（S23）：规则是数据用规则表，检查者是代码用钩子。
- 和 X13 的约束聚合（S25）：钩子是每次请求现场问一遍；约束聚合是各方把要求长期挂着，框架维护一个生效值。
- S22 和 S41：看谁决定往不往下走。S22 的检查者只交一个结论，由框架决定；S41 的每一层自己调下一步，能改入参和结果，也能干脆不往里传。整串由谁保管不算数：过滤器链由框架保管，但每层自己调下一步，是 S41。只要一个「过不过」的结论，用 S22。
- S20 和 S22：事前表决默认用 S22，一票否决也是；事后通知用 S20。只有检查者本来就是事件的订阅方，当场做了准备、有人否决后要靠事件通知撤回，才用 S20 的事前事件配回滚事件。占了东西、做完由框架统一收尾的，还是 S22。
- S22 和 S43：S22 的回调交一个结论（过不过），S43 的回调改对象、不表决，只有出错才整体放弃。
- S43 和 X03 的例外表（S05）：差异能写成一行数据（按型号查到几个标志）的用例外表；要写代码才说得清的用 S43。两者常一起用：先按表设标志，再调回调。
- S43 和 X13 的约束聚合（S25）：S43 只在对象启用之前跑一遍；各方的要求要长期挂着、随时增减的，用 S25。
- S20 和「发一个事件」：只有发事件这个动作不算通知链。要有登记在册的接收方、定好的先后、接收方出错时的统一处置，三样齐了才照 S20 写。
<!-- gen:confuse:end -->

## 最小示意

下面是示意，没有编译过，类名和方法名都不是定稿。

```java
enum Verdict { ABSTAIN, PASS, REJECT }           // S22：封闭的裁决枚举；ABSTAIN 是没意见

// 下单前的检查点：能改变结果，任一拒绝就拒单
HookPoint<OrderCtx, Verdict> beforePlace =
    HookPoint.<OrderCtx, Verdict>builder("order.before-place")
        .verdicts(Verdict.class)
        .onEmpty(Verdict.REJECT)                 // 没有检查者时的默认结果，必填
        .onAllAbstain(Verdict.REJECT)            // 检查者全都没意见时的结论，必填
        .merge(Merge.FIRST_VETO)                 // 任一拒绝立即停止，不再问后面的
        .checker("blacklist", 10, ctx -> ctx.blacklist().hit(ctx.buyerId())
                                          ? Verdict.REJECT : Verdict.ABSTAIN)
        .checker("risk",      20, ctx -> ctx.risk().score(ctx) > 80
                                          ? Verdict.REJECT : Verdict.PASS)
        .checker("limit",     30, ctx -> ctx.limit().exceeded(ctx)
                                          ? Verdict.REJECT : Verdict.PASS)
        .build();                                 // 顺序号重复、裁决枚举外的值，在此抛错

enum OrderEvent { ORDER_CREATED }                 // S20：事件枚举

// 下单成功后的通知点：改变不了结果，各订阅者互不知道对方
EventChain<OrderEvent, OrderCtx> afterPlace =
    EventChain.<OrderEvent, OrderCtx>builder("order")
        .event(OrderEvent.ORDER_CREATED, Kind.FACT)   // 事实事件，不可否决
        .build();
afterPlace.subscribe(Subscriber.of("points").on(OrderEvent.ORDER_CREATED,
        (e, ctx) -> { points.grant(ctx.buyerId(), ctx.amount()); return Result.ok(); }));
afterPlace.subscribe(Subscriber.of("sms").on(OrderEvent.ORDER_CREATED,
        (e, ctx) -> { sms.notify(ctx.buyerId(), "订单已创建"); return Result.ok(); }));

// 主流程：只认钩子点和事件链，不认识任何一个检查者或订阅者
Verdict v = beforePlace.fire(ctx);
if (v == Verdict.REJECT) {
    return OrderResult.refused(ctx.lastDecider());   // 被哪个检查者拦下，供排错
}
Order order = place(ctx);                             // 不可逆动作：真正建单
afterPlace.fire(OrderEvent.ORDER_CREATED, ctx);        // 积分、短信的返回值不影响下单结果
```

- **框架规定死的**：检查点和通知点各自的调用顺序，裁决枚举和事件枚举只能用声明过的值，检查点的合并规则（任一拒绝即停）和通知点里所有订阅者都会被调用这两件事。
- **业务自由填的**：三个检查者和两个订阅者的具体判断逻辑，各自的登记顺序号和订阅的事件名。
- **build() 会拒绝的**：两个检查者用了相同的顺序号；某个检查者返回了裁决枚举之外的值；通知点上的订阅者声明了否决返回类型（通知点不允许否决）。

- **和 S41 的分界**：上面的检查者互相看不到，只返回放行、拒绝或没意见，往不往下走由框架定。要是某一层得自己决定「调不调下一层、调几次」（缓存命中就不往里传，重试要传好几次），或者要改入参和结果，就不是检查点，要改用 S41 套层：每层手里只有下一层，层的顺序在一个 `build()` 里定。

参考了 `shapes/S22-hook-verdict-stack.md` 第 5 节「落地草图」（钩子点部分）和 `shapes/S20-notifier-chain.md` 第 5 节「落地草图」（事件链部分），场景换成了下单前检查和下单后通知。
