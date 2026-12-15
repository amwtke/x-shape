# X12 钩子：主流程在固定的点上调用别人登记的回调：通知，或者拦截

<!-- gen:head:begin -->
> **回答的问题**：主流程走到某些关键点时，别的模块要知情、要插手、甚至要否决：怎样让它们接进来而不改主流程？
> **变体**：[S20 事件通知链](S20-notifier-chain.md)、[S22 钩子点与裁决栈](S22-hook-verdict-stack.md)
> **对应的设计模式**：观察者、责任链（直接）；装饰器、中介者（相关）
> **也叫**：发布订阅、拦截器、过滤器、中间件、AOP 切面、策略执行点（PEP）
<!-- gen:head:end -->

## 这个形是什么

<!-- gen:what:begin -->
主流程在几个固定的点上留出钩子，别的模块把回调登记上去，框架按次序挨个调用。回调的返回值算不算数是事先定好的：只是通知，还是可以一票否决。

**生活里的例子**

- 机场登机：值机、安检、边检、登机口，一关不过就走不了。
- 公告栏：贴公告的人不知道谁会来看。
- 装修的验收节点：水电做完要验收，不通过不能往下做。

**业务里的例子**

- 下单前过黑名单、风控、限购、合规，任一拒绝即拒单。
- 订单状态变化后通知积分、短信、数据仓库。
- 审计日志、权限校验、数据脱敏。

**业务文档里出现这些说法，就该想到它**：「通知」「订阅」「拦截」「检查」「审计」「任一不通过即」「在……之前先」
<!-- gen:what:end -->

## 你早就见过它

<!-- gen:seen:begin -->
**Linux 内核里**：通知链、LSM 安全钩子、netfilter 钩子。详见下面「Linux 内核里」一节。

**业界软件里最常见的几处**（每一行都对照官方文档或官方源码核对过）：

| 软件 | 在哪里 | 怎么对上的 | 变体 |
|---|---|---|---|
| [Spring](compare/spring.md) | `ApplicationEventPublisher.publishEvent()`、`@EventListener`、`ApplicationListener` | 发布方只宣布事件，不知道谁在听；`ApplicationListener` 的 Javadoc 自称基于观察者模式，监听器可用 `@Order` 定次序。 | S20 |
| [Spring](compare/spring.md) | `HandlerInterceptor.preHandle()` | `preHandle` 返回 false 就中止，后面的拦截器和处理器都不再执行。 | S22 |
| [Spring](compare/spring.md) | `FilterChainProxy`、`SecurityFilterChain` | 部分对应：按匹配的 `SecurityFilterChain` 里的过滤器列表依次执行，哪个不放行请求就停在哪个。 | S22 |
| [Node.js 生态](compare/nodejs.md) | Express 中间件的 `next()` | 中间件不结束响应也不调 `next()`，请求就卡在那里。 | S22 |
| [Python 生态](compare/python.md) | Django 信号（`post_save`、`request_finished`、`@receiver`） | 发送方只管发信号，接收方用 `@receiver` 各自登记，发送方不知道谁在听。 | S20 |
| [MySQL](compare/mysql.md) | `BEFORE INSERT` 触发器与 `SIGNAL` | BEFORE 触发器失败则这一行不执行，整条语句失败；SIGNAL 是主动报错的办法。 | S22 |

<details>
<summary>全部 34 处对照：Spring 5、Spring Boot 2、Redis 3、Kafka 4、MySQL 4、Node.js 4、Python 5、Spark 3、Elasticsearch 4（点开看）</summary>

写着「部分对应」的行，是只对上一部分，差在哪里写在同一格里。出处链接在各软件的对照页。

| 软件 | 在哪里 | 怎么对上的 | 变体 |
|---|---|---|---|
| [Spring](compare/spring.md) | `ApplicationEventPublisher.publishEvent()`、`@EventListener`、`ApplicationListener` | 发布方只宣布事件，不知道谁在听；`ApplicationListener` 的 Javadoc 自称基于观察者模式，监听器可用 `@Order` 定次序。 | S20 |
| [Spring](compare/spring.md) | `FilterChainProxy`、`SecurityFilterChain` | 部分对应：按匹配的 `SecurityFilterChain` 里的过滤器列表依次执行，哪个不放行请求就停在哪个。 | S22 |
| [Spring](compare/spring.md) | `HandlerInterceptor.preHandle()` | `preHandle` 返回 false 就中止，后面的拦截器和处理器都不再执行。 | S22 |
| [Spring](compare/spring.md) | `AuthorizationManagers.anyOf()`、`allOf()` | 部分对应：把多个 `AuthorizationManager` 合成一个，两个方法是任一同意与全部同意两种合并规则。 | S22 |
| [Spring](compare/spring.md) | 旧版 `AccessDecisionManager` 及 `AffirmativeBased` 等三个实现 | 各投票者表态，三种实现对应三种合并规则；6.0 起弃用，7.0 起移入 `spring-security-access` 模块，尚未删除。 | S22 |
| [Spring Boot](compare/spring-boot.md) | `ApplicationStartingEvent` 到 `ApplicationReadyEvent`、`ApplicationFailedEvent` | 启动走到每个阶段都发事件，由 `EventPublishingRunListener` 把回调转成事件；谁关心谁监听。 | S20 |
| [Spring Boot](compare/spring-boot.md) | `EnvironmentPostProcessor` | 部分对应：环境准备好、上下文刷新前的固定钩子，登记的处理器依次改写环境，但没有否决权。 | S22 |
| [Redis](compare/redis.md) | `notify-keyspace-events` | 键被修改或过期时发布事件，订阅者各自接收，发布方不知道谁在听。 | S20 |
| [Redis](compare/redis.md) | `RedisModule_SubscribeToServerEvent()` | 模块登记对服务器事件（复制角色变化、持久化、关闭等）的回调，服务器逐个通知。 | S20 |
| [Redis](compare/redis.md) | `RedisModule_RegisterCommandFilter()` | 部分对应：每条命令执行前依次过所有已登记的过滤器，但过滤器只能改写命令，不能拒绝。 | S22 |
| [Kafka](compare/kafka.md) | `interceptor.classes` 与 `ProducerInterceptor.onSend()` | 多个拦截器按配置次序在发送前依次经过，可以改写记录。 | S22 |
| [Kafka](compare/kafka.md) | `CreateTopicPolicy.validate()`、`AlterConfigPolicy.validate()` | 可插拔的否决钩子，参数不合规就抛 PolicyViolationException 拒绝这次操作。 | S22 |
| [Kafka](compare/kafka.md) | `Authorizer.authorize(requestContext, actions)` | broker 处理每个请求前的固定检查点，返回每个动作的放行或拒绝结论。 | S22 |
| [Kafka](compare/kafka.md) | `ConsumerRebalanceListener`、`MetricsReporter`、`KafkaStreams.StateListener` | 一方宣布发生了什么，登记过的监听器各自收到通知。 | S20 |
| [MySQL](compare/mysql.md) | `BEFORE INSERT` 触发器与 `SIGNAL` | BEFORE 触发器失败则这一行不执行，整条语句失败；SIGNAL 是主动报错的办法。 | S22 |
| [MySQL](compare/mysql.md) | `validate_password` 组件 | 部分对应：设置明文密码的语句先过强度策略检查，不合格返回错误并拒绝。 | S22 |
| [MySQL](compare/mysql.md) | `Trans_observer`（`before_commit`、`after_commit` 等） | 插件登记这组事务回调挂进提交流程，组复制插件用 `register_trans_observer()` 登记。 | S20 |
| [MySQL](compare/mysql.md) | `AFTER` 触发器 | 只有 BEFORE 触发器和行操作都成功之后才执行。 | S20 |
| [Node.js 生态](compare/nodejs.md) | Node 核心 `EventEmitter`、`diagnostics_channel` | 发布方只管触发，订阅者各自登记，触发时按登记顺序同步调用。 | S20 |
| [Node.js 生态](compare/nodejs.md) | Express 中间件的 `next()` | 中间件不结束响应也不调 `next()`，请求就卡在那里。 | S22 |
| [Node.js 生态](compare/nodejs.md) | Fastify `fastify.addHook()` 的请求钩子 | 固定顺序是 onRequest、preParsing、preValidation、preHandler、preSerialization、onSend、onResponse。 | S22 |
| [Node.js 生态](compare/nodejs.md) | webpack 依赖的 tapable：`SyncBailHook`、`SyncWaterfallHook` | 钩子类名定合并规则：Bail 有返回值就停，Waterfall 把返回值传给下一个。 | S22 |
| [Python 生态](compare/python.md) | Django 信号（`post_save`、`request_finished`、`@receiver`） | 发送方只管发信号，接收方用 `@receiver` 各自登记，发送方不知道谁在听。 | S20 |
| [Python 生态](compare/python.md) | Django 中间件 | 中间件可以不调用 `get_response` 就直接返回响应，里面的各层和视图都不会执行。 | S22 |
| [Python 生态](compare/python.md) | DRF 的 `permission_classes` | 视图运行前逐个检查列表里的权限类，任何一个不过就抛异常，视图主体不运行。 | S22 |
| [Python 生态](compare/python.md) | 标准库 `sys.addaudithook()`（PEP 578） | 运行时在审计事件上按顺序调用登记的钩子，钩子抛异常就能中止这次操作。 | S22 |
| [Python 生态](compare/python.md) | pluggy 的 `firstresult=True`、`tryfirst`、`trylast` | 部分对应：钩子按登记顺序调用，可用 `tryfirst`、`trylast` 调次序，`firstresult` 让第一个有结果的接管。 | S22 |
| [Spark](compare/spark.md) | `SparkListener`、`LiveListenerBus` | 调度事件（onJobStart、onStageCompleted、onTaskEnd 等）异步投递给登记的监听器。 | S20 |
| [Spark](compare/spark.md) | `StreamingQueryListener`、`QueryExecutionListener` | 流查询开始、进展、结束，批查询成功或失败，都会回调登记的监听器。 | S20 |
| [Spark](compare/spark.md) | `SparkSessionExtensions.injectCheckRule()` | 注入的检查规则在分析阶段之后执行，发现问题就抛异常，否决这条查询。 | S22 |
| [Elasticsearch](compare/elasticsearch.md) | `AllocationDeciders`、`Decision.Type`（`NO`、`THROTTLE`、`YES`） | 问遍所有 decider 取最不利的一个，遇到 NO 立刻停；THROTTLE 比 YES 更不利。 | S22 |
| [Elasticsearch](compare/elasticsearch.md) | `ActionFilter`（`order()`、`apply`） | 部分对应：action 执行前按 order 从小到大过一遍过滤器链，每个过滤器决定放不放行。 | S22 |
| [Elasticsearch](compare/elasticsearch.md) | `ClusterStateListener.clusterChanged`、`ClusterStateApplier.applyClusterState` | 集群状态变化时通知登记的监听者；applier 在状态对外可见之前被调用。 | S20 |
| [Elasticsearch](compare/elasticsearch.md) | `IndexEventListener`、`SearchOperationListener` | 分片创建、启动、关闭和搜索各阶段都有 default 空方法，登记的监听者按需覆盖。 | S20 |

</details>
<!-- gen:seen:end -->

## 用起来是什么样

### 框架管什么
- 钩子点的清单：名字、在哪个位置触发、回调的返回值算不算数（只是通知，还是可以否决）。
- 把登记的回调按次序挨个调用；需要否决的点上，遇到第一个拒绝就停止，不再调用后面的回调。
- 没有人登记时的默认结果：放行还是拒绝，由钩子点定义写死，不靠业务代码临时判断。
- 调用方（下单流程、订单状态机）不认识任何一个回调的实现类，加一个回调不改调用方的代码。
- （S22）把各个检查者的裁决合并成一个结论；合并规则（第一个拒绝就停、还是都问一遍取最严）由钩子点定义一次，不是回调自己商量出来的。
- （S20）事前事件如果带了否决，拒绝发生之后要把已经同意的回调再叫一遍、通知它们撤回准备。

### 你写什么
- 一个回调类或一个函数：接收一个上下文对象，返回这个钩子点允许的几种结果之一，几十行以内。
- 登记时给的名字和顺序号：名字用于排错时指认是谁拦下的，顺序号决定和别的回调谁先谁后。
- （S22）检查者只返回放行、拒绝、或者转交处理，不越权直接操作订单；检查逻辑本身可以很复杂，但对外只暴露这一个返回值。
- （S20）订阅者只认事件名字和事件带的数据，不引用、不依赖发出事件的那个模块。
- 否决时附带的原因，供调用方展示或者记日志，一行字符串或一个错误码即可。

### 写错了谁来拦
| 写错的情况 | 谁来拦 | 内核里的做法 |
|---|---|---|
| 回调返回了约定之外的值 | 运行时检查 | netfilter 的 `nf_hook_slow` 在 `switch` 之外的分支直接 `WARN_ON_ONCE(1)`（`net/netfilter/core.c:641`） |
| 同一个名字重复登记 | 运行时检查 | 通知链登记时发现同一节点已在链上就拒绝（`kernel/notifier.c:22` 附近的 `WARN` 加 `-EEXIST`） |
| 必须实现的钩子没有实现 | 启动时校验 | LSM 的钩子登记数组和声明数量对不上时在 `security_add_hooks` 直接让内核无法启动（`security/lsm_init.c:367`） |
| 回调之间靠谁先登记决定顺序，而不是显式声明 | 只能靠评审 | netfilter 按 `reg->priority` 比较插入位置，同优先级时后登记者排前（`net/netfilter/core.c:151`），顺序在 `CONFIG_DEBUG_MISC` 打开时才校验升序（`:173`），平时无人拦 |
| 已经否决的事件还被后面的回调当作已发生处理 | 只能靠评审 | 通知链里内核也只靠约定：`NETDEV_UP` 这一事件旁的注释写明「不能否决」（`include/linux/netdevice.h:3146`），并无强制检查 |
| 回调签名和钩子点声明的上下文类型不符（例如该返回枚举却返回裸整数） | 编译器 | 通知链按 `atomic_notifier_head` 等四种链头结构体绑定登记和调用函数，混用无法通过编译（`include/linux/notifier.h:60`） |

表里前三种「谁来拦」的行，落地成业务框架时应当做成 `build()` 时的检查或者对应的单元测试，不要指望运行到生产环境才发现。

## 变体：怎么选

<!-- gen:variants:begin -->
先回答这个问题：**回调能不能改变主流程的结果？**

| 图 | 变体 | 什么时候用它 | 它规定了什么 | 详细 |
|---|---|---|---|---|
| <img src="figures/S20-notifier-chain.svg" alt="S20 事件通知链" width="120"> | **S20 事件通知链** | 回调不能改变结果：只是告诉订阅者发生了什么。 | 一方只管宣布「发生了什么」，不知道谁在听；想知道的各自订阅，框架按登记的次序挨个通知。 | [规格卡](S20-notifier-chain.md) · [源码走读](examples/S20-notifier-chain.md) |
| <img src="figures/S22-hook-verdict-stack.svg" alt="S22 钩子点与裁决栈" width="120"> | **S22 钩子点与裁决栈** | 回调能改变结果：每个回调给出裁决，有人拒绝就拒绝。 | 主流程在几个固定的检查点上依次询问所有登记的检查者，每个给出裁决（放行、拒绝、接管），任何一个拒绝就拒绝。 | [规格卡](S22-hook-verdict-stack.md) · [源码走读](examples/S22-hook-verdict-stack.md) |
<!-- gen:variants:end -->

## Linux 内核里

这是内核里最常见的形状之一：仅两张卡就独立核实了近 10 个子系统（通知链一侧 6 个以上，裁决栈一侧 5 个），覆盖网络、文件系统、权限、设备模型、内存管理等几乎所有子系统。

| 变体 | 内核里的哪一块 | 框架是谁 | 接进来的各家要写什么 |
|---|---|---|---|
| S20 | 网络设备状态变化 | `kernel/notifier.c` 的通知链加 `net/core/dev.c:1730` 的 `call_netdevice_notifiers` | 各模块实现 `notifier_call(nb, event, data)`，在 `switch` 里只处理自己关心的事件 |
| S20 | 文件系统事件（inotify、fanotify） | `fs/notify/fsnotify.c:492` 的 `fsnotify` 入口，按掩码过滤订阅者 | 实现 `struct fsnotify_ops` 里的 `handle_event`，按需声明自己关心哪些掩码 |
| S20 | 内存管理的地址区间失效通知 | `mm/mmu_notifier.c` 的 `__mmu_notifier_invalidate_range_start/end` | 实现 `struct mmu_notifier_ops`，`invalidate_range_start` 失败时不得实现对应的 `end`（否则 `WARN_ON`，`mm/mmu_notifier.c:495`） |
| S22 | 文件打开、执行等权限检查 | `security/security.c:630` 的 `security_capable` 等一系列入口，统一走 `call_int_hook` 宏 | 各安全模块（SELinux、AppArmor 等）实现对应的钩子函数，返回值非默认即拒绝 |
| S22 | 网络包过滤 | `net/netfilter/core.c:616` 的 `nf_hook_slow` | 各模块注册 `struct nf_hook_ops`，返回 `NF_ACCEPT`、`NF_DROP` 等封闭枚举值之一 |
| S22 | 系统调用过滤 | `kernel/seccomp.c:404` 的 `seccomp_run_filters`，所有过滤器都跑一遍取最严 | 用户态装入的 BPF 过滤程序，返回值用数值大小编码严厉程度 |

每个变体各有一页源码走读，见上面「变体：怎么选」表格的最后一列。

## 对应的设计模式

<!-- gen:gof:begin -->
| 模式 | 关系 | 说明 | 业界软件里的例证 |
|---|---|---|---|
| 观察者 Observer | 直接 | S20 就是观察者。 | [Spring](compare/spring.md)：`ApplicationEventPublisher.publishEvent()`、`@EventListener`、`ApplicationListener`<br>[Spring Boot](compare/spring-boot.md)：`ApplicationStartingEvent` 到 `ApplicationReadyEvent`、`ApplicationFailedEvent`<br>[Node.js](compare/nodejs.md)：Node 核心 `EventEmitter`、`diagnostics_channel`<br>[Python](compare/python.md)：Django 信号（`post_save`、`request_finished`、`@receiver`） |
| 责任链 | 直接 | S22 是责任链的过滤器形态：每一环都能放行或拦下。 | [Spring](compare/spring.md)：`HandlerInterceptor.preHandle()`<br>[Spring](compare/spring.md)：`FilterChainProxy`、`SecurityFilterChain`<br>[Node.js](compare/nodejs.md)：Express 中间件的 `next()` |
| 装饰器 Decorator | 相关 | 拦截器包在主流程外面，前后各做一点事；内核里的钩子不包裹主流程，只在固定的点上被调用。 |  |
| 中介者 Mediator | 相关 | 发布方和订阅方互不认识，中间隔着框架。 |  |

23 个模式的完整对照见 [compare/design-patterns.md](compare/design-patterns.md)，例证的出处在各软件的对照页里。
<!-- gen:gof:end -->

## 别用错

<!-- gen:confuse:begin -->
- 和 X01 的认领链（S04）：认领链找到一个处理者就停；拦截链是每个都要过，除非有人拦下。
- 和 X03 的规则表（S23）：规则是数据用规则表，检查者是代码用钩子。
- 和 X13 的约束聚合（S25）：钩子是每次请求现场问一遍；约束聚合是各方把要求长期挂着，框架维护一个生效值。
<!-- gen:confuse:end -->

## 最小示意

下面是示意，没有编译过，类名和方法名都不是定稿。

```java
enum Verdict { PASS, REJECT }                    // S22：封闭的裁决枚举

// 下单前的检查点：能改变结果，任一拒绝就拒单
HookPoint<OrderCtx, Verdict> beforePlace =
    HookPoint.<OrderCtx, Verdict>builder("order.before-place")
        .verdicts(Verdict.class)
        .onEmpty(Verdict.PASS)                   // 没有检查者时的默认结果，必填
        .merge(Merge.FIRST_NON_DEFAULT)          // 任一拒绝立即停止，不再问后面的
        .checker("blacklist", 10, ctx -> ctx.blacklist().hit(ctx.buyerId())
                                          ? Verdict.REJECT : Verdict.PASS)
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

参考了 `shapes/S22-hook-verdict-stack.md` 第 5 节「落地草图」（钩子点部分）和 `shapes/S20-notifier-chain.md` 第 5 节「落地草图」（事件链部分），场景换成了下单前检查和下单后通知。
