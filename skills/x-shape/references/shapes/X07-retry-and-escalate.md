<!-- 由 tools/build_skill.py 从 shapes/X07-retry-and-escalate.md 生成，不要手改。原文：https://github.com/amwtke/x-shape/blob/master/shapes/X07-retry-and-escalate.md -->

# X07 重试与升级：失败或冲突之后，由框架决定再试几次、换什么手段

<!-- gen:head:begin -->
> **回答的问题**：操作可能失败，也可能和别人撞车：谁来决定再试、试几次、不行了怎么办？
> **变体**：[S13 乐观重试环](S13-optimistic-retry.md)、[S44 退避重试](S44-backoff-retry.md)、[S12 升级阶梯](S12-escalation-ladder.md)、[S45 熔断与回退](S45-circuit-breaker.md)、[S46 死信转存](S46-dead-letter.md)
> **对应的设计模式**：没有直接对应的；沾边的有责任链、状态
> **也叫**：乐观锁（S13）、指数退避、断线重连（S44）、断路器（Circuit Breaker）、降级开关（S45）、死信队列（DLQ）、异常单池（S46）、故障恢复流程
<!-- gen:head:end -->

## 这个构形是什么

<!-- gen:what:begin -->
重试的循环和升级的阶梯都放在框架里：业务只提供「做一次」的代码和每一级的手段，并保证做一次的代码可以重做；次数、间隔、什么时候升级、最后怎么收场，由框架统一掌握。一个下游连着失败时先不调它、给备用结果，试到头还做不成的那一件存到哪、谁来管，也由框架定。

**生活里的例子**

- 打电话占线：过一会儿重拨，再不通改发短信，还不行就上门。
- 看病：先吃药，不行打针，再不行手术。
- 客服升级：一线→二线→主管。
- 家里跳闸：短路了先断电，隔一会儿合上试一下，还跳就先点蜡烛。
- 投不出去的信退到专门的处理处，信封上写明原因，查清后再投或销毁。

**业务里的例子**

- 两个人同时改一条记录：后提交的发现版本变了，重读重算。
- 调第三方接口超时：重试、退避、换通道、降级。
- 消息消费失败：重试几次后进死信队列。
- 告警没人响应就逐级上报。
- 下游连续超时：暂停调用一段时间，先给默认值，隔几分钟放一笔试试。
- 处理不了的单子进异常池，查清后逐条重投或作废。

**业务文档里出现这些说法，就该想到它**：「重试」「冲突」「版本号」「超时」「升级」「兜底」「死信」「降级」「隔一会儿再试」「断线重连」「熔断」「快速失败」「异常池」「人工重投」
<!-- gen:what:end -->

> **机器能检查的描述**：[formal/X07-retry-and-escalate.md](https://github.com/amwtke/x-shape/blob/master/formal/X07-retry-and-escalate.md)。这个构形的规则在那里写成了检查器能跑的形式，和编程语言无关；落地时要定哪几件事、每种选择会有什么后果，也在那一页。

## 来历

这个构形是从 Linux 内核的两类场景里总结出来的。一类是「出了故障，换更重的手段」，来自内存分配、SCSI 错误恢复（内核里处理磁盘一类存储设备出错的那一套流程）和 USB 设备枚举（设备插上后，内核逐步把它认出来的过程）；另一类是「不加锁先做，撞车了整段重做」，来自序号锁、DRM（内核里管显示输出的子系统）的加锁协议和 netfilter（内核里管网络包过滤和改写的那一层）的批处理。逐个变体的细节见下面「Linux 内核里」一节。

| 取自哪个系统 | 它在那里解决什么问题 | 总结成了哪个变体 |
|---|---|---|
| SCSI 错误恢复，`drivers/scsi/scsi_error.c:2235` | 磁盘卡住了，先发轻的复位，不行再发更重的，最后才把设备下线 | S12 升级阶梯 |
| 内存分配慢路径，`mm/page_alloc.c:4710` | 内存不够时，先唤醒后台回收，不够再自己回收、整理，最后才杀进程 | S12 升级阶梯 |
| USB 设备枚举，`drivers/usb/core/hub.c:5458` | 设备认不出来，先重试几次，再把端口断电重来，最后关掉端口 | S12 升级阶梯 |
| DRM 显示加锁，`include/drm/drm_modeset_lock.h:204` | 几个人要同时锁多个资源，互相等待时，全部放掉再来一遍 | S13 乐观重试环 |
| 序号锁的读侧，`fs/d_path.c:246` | 读的过程中数据被人改了，丢掉读到的，重新读一遍 | S13 乐观重试环 |
| netfilter 批处理，`net/netfilter/nfnetlink.c:569` | 一批配置改到一半要重来，先撤掉这一批，再整批重放 | S13 乐观重试环 |
| NFSv4 客户端的等待间隔，`fs/nfs/nfs4proc.c:437`（`nfs4_update_delay`） | 服务端回「稍后再来」时，下一次等得更久，有封顶 | S44 退避重试 |
| pNFS 的数据服务器，`fs/nfs/pnfs_dev.c:311`（`nfs4_test_deviceid_unavailable`） | 连不上就记下来，一段时间内不再找它，改走元数据服务器读写 | S45 熔断与回退 |
| 软件磁盘阵列（md）记坏块，`drivers/md/md.c:10420`（`badblocks_set`） | 写不进的扇区记进坏块表，记不下就把整块盘判失效（阵列只剩最后一块好盘时除外） | S46 死信转存 |

升级阶梯在 6 个互相独立的子系统里出现（内存分配、SCSI 错误恢复、PCI 错误恢复、USB 枚举、路径查找、io_uring 执行），乐观重试环也是 6 个（序号锁、DRM 加锁、netfilter 批处理、NFS 客户端、路径查找、缺页处理），所以它是反复出现的构形，不是某个子系统的特例。更早的源头只有乐观重试环查到了：Kung 与 Robinson 1981 年的乐观并发控制论文，先不加锁做、做完检查有没有被动过、动过就重做，见 [compare/linux-and-industry.md](https://github.com/amwtke/x-shape/blob/master/shapes/compare/linux-and-industry.md)。

后三个变体 S44、S45、S46 是 2026-12-25 加的：先在对照 Spring 四个项目时反复出现（重发与重连、熔断降级、死信），再回内核找对应做法。证据强弱不一：S44 有 6 家，归类、上限、递增、收场这条主干置信度高；S45 有 5 家，置信度中；S46 最弱，置信度低，没有一家把固定流程走全，来历以 Spring Cloud 的死信为主。见各卡的卡头和第 8 节：[S44](S44-backoff-retry.md)、[S45](S45-circuit-breaker.md)、[S46](S46-dead-letter.md)。

## 使用场景

需求里只要写了「失败了再来」「撞车了重算」「这招不行换下一招」，就该想到它，并先问一句怎么办：撞车了马上整段重做（S13），等一会儿原样再发（S44），换更重的手段（S12），下游老是坏就先不调它（S45），还是试到头了存起来等人处理（S46）。

- **退款通道切换（S12）**。需求写「退款失败先原通道重试三次，再走备用通道，还不行转人工」。不用它时，重试、切换、转人工写成嵌套的 `try/catch`，次数和顺序散在各处，换通道这种不可逆的动作谁都能直接调。用了之后，框架定下从哪一级试起、每级之后重新检查是否到账、总预算用完就进收尾，业务只写每一级的回调和「是否已到账」的检查。以后加一个「改走银行柜台」，在阶梯里加一级并标上代价即可。

- **库存扣减的并发冲突（S13）**。需求写「两个人同时下单抢最后一件，后提交的要重新看库存再决定」。不用它时，要么给整行加悲观锁拖慢所有下单，要么冲突后直接报错让用户重试。用了之后，框架持有重试循环和上限，提交时带版本号比较（JPA 的 `@Version` 就是这个做法），业务只写「读库存、算能否扣、带版本写回」。以后给扣减加一条规则，只改循环体，不碰重试。

- **消息消费失败进死信（S12）**。需求写「消费失败先重试几次，还不行放进死信队列，运营每天看一次」。不用它时，每个消费者各自写重试和丢弃，有的无限重试堵住整条队列，有的失败一次就丢。用了之后，重试次数、退避间隔、死信去向由框架定（Spring Kafka 的 `DefaultErrorHandler` 就是这个做法），业务只写处理一条消息的代码。以后新增一个消费者，不用再写任何重试逻辑。死信存下之后要有人查、能重投，那一头见下面的订单记账（S46）。

- **会员积分的并发更新（S13）**。需求写「用户同时在两个终端消费，积分不能算错，也不能把后一笔直接拒掉」。不用它时，先读积分、在内存里加减、再整行覆盖，后写的把先写的冲掉。用了之后，写回时比较读到的版本，不一致就整段重读重算，业务只写「按最新积分算出新积分」，并保证这段可以反复执行。以后加一种积分来源，只是多一个调用同样循环体的入口。

- **告警逐级上报（S12）**。需求写「告警先通知值班，十分钟没人确认升级给主管，再不行升级给负责人」。不用它时，用定时任务加一堆标志位，每加一级就多一个字段，谁也说不清现在在第几级。用了之后，级别顺序、每级的等待时限和总预算由框架定，每一级之后重新检查「是否已有人确认」，业务只写每一级通知谁。以后加一级「电话呼叫」，在阶梯里加一行。

- **开放平台的回调推送（S44）**。需求写「给商户推送支付结果，失败后按 1 分钟、5 分钟、30 分钟重发，超过一天放弃并记下来」。不用它时，每个对接渠道各写一套 `while` 加 `sleep`，次数和间隔五花八门，进程一停等着重发的就丢了。用了之后，框架归类失败、掐次数和总时限（这里要等到一天、重启不能丢，下次执行时间选落盘，这是 S44「落地时要定的事」里的一个选项），业务只写「发一次」、哪些失败不用再试、用完怎么办，并带上幂等键，对方按键去重，重复收到结果才一样（Spring Retry 的 `RetryTemplate` 是同一种循环，落盘另做）。以后接一个新渠道，只写它自己的「发一次」。它不是 S13：没有版本号这类凭据，失败原因也不是被别人改了；写法见 [S44 规格卡](S44-backoff-retry.md) 和 [退避重试](https://github.com/amwtke/x-shape/blob/master/archs/spring/x7/S44-retry-with-backoff.md)。

- **风控审核的人工升级（S12）**。需求写「先机器规则判断，拿不准转一线审核，再拿不准转专家，最后允许拒绝并留痕」。不用它时，各级的流转写在审核服务里，哪些单子允许跳过哪一级，要靠读代码才知道。用了之后，调用方只声明自己允许走到哪一类手段，框架从最轻的一级试起并检查每级结果，业务只写每一级的处理和收尾动作。以后加一级「二次复核」，只加一行，不会有人绕过前面的级别。

- **数据平台的任务重跑（S44）**。需求写「夜间汇总任务偶尔因为节点抖动失败，要自动重跑，不要人盯」。不用它时，调度脚本里到处是 `for i in 1..3`，重跑的还是半截的中间结果。用了之后，重跑由调度器统一负责并设上限（其中「自动重跑、失败到上限才让作业失败」这一半，Spark 的 `spark.task.maxFailures` 就是这个做法），业务只写「算一个分片」，并保证重算不会重复写入。以后加一张报表，只写它的分片计算。

- **设备异常的逐级恢复（S12）**。需求写「设备失联后先远程重启服务，不行重启整机，再不行下线并报修」。不用它时，每种设备型号各写一份恢复脚本，顺序和等待时间互不相同。用了之后，由框架从最轻的一级试起，每级之后重新检查设备是否回报心跳，业务只写每一级怎么做。以后加一种新设备，只填它自己的几个回调。

- **下单页的运费报价（S45）**。需求写「第三方接口连续失败超过 5 次，暂停调用 30 秒，先显示默认运费并标注估算」。不用它时，每个请求都去等那个超时的接口，页面跟着卡死，有人加个全局开关又忘了关。用了之后，框架按下游存一份闸：开着不发请求、到点放少量试探、成了才恢复；业务只写调接口、哪些结果算失败（「地址不支持配送」这类拒绝不算）和备用结果，再给出阈值和打开时长这几个数。以后接一个新下游，再建一份定义。扣款、发货、权限判断这类不能给备用结果，只能报「暂不可用」。

- **订单支付记账（S46）**。需求写「记账失败重试 3 次，还不行的进异常池，查清原因后重新发起，后面的单子照常处理」。不用它时，要么一条坏消息堵住后面所有订单，要么打一行日志就确认掉，事后找不回原文。用了之后，框架定下「存成了才确认原消息、写不进去就停住告警」，重投走同一个处理入口；业务只写解析和记账（按订单号防重复）、哪些错不用重试，指定存放处，再给出次数、超时、容量、保留期这些数。以后加一类批量导入，单独列出坏行补录，再接一份定义就行；批量的那一类另给一个「坏几条就整批停」的额度。

**不适合的场景**

- 失败了需要把前面做过的事一步步撤回：这是往回走，用 X05 步骤链与撤销（S08），不是重试。
- 重做的代码里已经发了短信、扣了款这类外部动作：S13 要求副作用在提交之后才发生，做不到就别用它，改用 S08，或者先把副作用挪到提交之后。
- 事先就知道对方不支持某个功能，不用试了才知道：用 X04 的能力协商（S06）。
- 错误是真正的业务失败，比如余额不足、参数不合法：直接返回，重试和升级只用于暂时性的失败和冲突。

## 你早就见过它

<!-- gen:seen:begin -->
**Linux 内核里**：内存分配慢路径、SCSI 错误恢复、`read_seqretry`、NFS 出错后的延迟重发。详见下面「Linux 内核里」一节。

**业界软件里最常见的几处**（每一行都对照官方文档或官方源码核对过）：

| 软件 | 在哪里 | 怎么对上的 | 变体 |
|---|---|---|---|
| [Spring](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spring.md) | Spring Retry：`RetryTemplate.execute()`、`@Retryable` | 重试循环由模板持有，业务只写「做一次」的 `RetryCallback`；能否再试、间隔多长由 `RetryPolicy` 和 `BackOffPolicy` 定，用尽可走恢复回调。部分对应：`RetryTemplate` 缺省共试 3 次且不等待，`@Retryable` 缺省隔固定 1 秒。 | S44 |
| [Spring](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spring.md) | JPA `@Version`、`JpaOptimisticLockingFailureException` | 提交时版本对不上，JPA 的 `OptimisticLockException` 被转成该异常，由调用方重读重做。 | S13 |
| [Redis](https://github.com/amwtke/x-shape/blob/master/shapes/compare/redis.md) | `WATCH`、`MULTI`、`EXEC` | 被监视的键在 `EXEC` 前被改过，`EXEC` 回 nil，不执行任何命令，由客户端整段重做。 | S13 |
| [MySQL](https://github.com/amwtke/x-shape/blob/master/shapes/compare/mysql.md) | 错误 1213 `ER_LOCK_DEADLOCK` | 死锁时事务被回滚并返回此错误，手册要求应用随时准备把整个事务重发。 | S13 |
| [Spring](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spring.md) | Spring Kafka：`DefaultErrorHandler`、`DeadLetterPublishingRecoverer` | 按 `BackOff` 重试，用尽后把失败记录连异常信息头发到死信主题；默认等发送结果，发不成就抛异常、这条不算处理掉。部分对应：要配上这个 recoverer（缺省只记日志），重投和放弃的入口要自己做。 | S46 |
| [Spark](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spark.md) | `spark.task.maxFailures` | 部分对应：没有间隔。任务失败后立刻放回待调度队列原样再跑，同一任务连续失败到上限（默认 4 次）就中止作业；也没有总时限。 | S44 |

<details>
<summary>全部 56 处对照：Spring 10、Spring Boot 5、Redis 5、Kafka 6、MySQL 6、Node.js 7、Python 5、Spark 5、Elasticsearch 7（点开看）</summary>

写着「部分对应」的行，是只对上一部分，差在哪里写在同一格里。出处链接在各软件的对照页。

| 软件 | 在哪里 | 怎么对上的 | 变体 |
|---|---|---|---|
| [Spring](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spring.md) | Spring Retry：`RetryTemplate.execute()`、`@Retryable` | 重试循环由模板持有，业务只写「做一次」的 `RetryCallback`；能否再试、间隔多长由 `RetryPolicy` 和 `BackOffPolicy` 定，用尽可走恢复回调。部分对应：`RetryTemplate` 缺省共试 3 次且不等待，`@Retryable` 缺省隔固定 1 秒。 | S44 |
| [Spring](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spring.md) | JPA `@Version`、`JpaOptimisticLockingFailureException` | 提交时版本对不上，JPA 的 `OptimisticLockException` 被转成该异常，由调用方重读重做。 | S13 |
| [Spring](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spring.md) | Spring Retry：`@Retryable(recover=…)` 与 `@Recover` | 部分对应：先重试，仍失败就转给 `@Recover` 方法兜底，只有一级兜底，没有多级阶梯。 | S12 |
| [Spring](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spring.md) | Spring Kafka：`DefaultErrorHandler`、`DeadLetterPublishingRecoverer` | 按 `BackOff` 重试，用尽后把失败记录连异常信息头发到死信主题；默认等发送结果，发不成就抛异常、这条不算处理掉。部分对应：要配上这个 recoverer（缺省只记日志），重投和放弃的入口要自己做。 | S46 |
| [Spring](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spring.md) | Spring Kafka：`@RetryableTopic` | 为监听器建重试主题和死信主题，按 `backOff` 延后重试，尝试满 `attempts` 次（默认 3）后消息进死信主题。部分对应：存放处的状态管理和放弃记录不在其中。 | S46 |
| [Spring](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spring.md) | `RetryTemplate`（`org.springframework.core.retry`，7.0 起）、`@Retryable` | 首次失败后按 `RetryPolicy` 判断能否再试、按 `BackOff` 睡眠，睡完会超总时限就不睡，可被中断，用尽抛 `RetryException`。部分对应：缺省间隔固定 1 秒、不设总时限；不带幂等键，也不先查结果。 | S44 |
| [Spring](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spring.md) | Spring Cloud Gateway：`Retry` 过滤器 | 按状态码、异常、请求方法决定能否重发，默认只重发 GET、最多重发 3 次；可配指数退避、抖动和总时限。部分对应：退避要配了才有，不配就立刻重发。 | S44 |
| [Spring](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spring.md) | Spring Cloud CircuitBreaker：`CircuitBreaker.run(toRun, fallback)` | 业务交出「调下游」和「备用结果」两个函数，问闸、记账由实现库做。部分对应：Resilience4j 实现里任何异常都进 `fallback`，不给就抛 `NoFallbackAvailableException`。 | S45 |
| [Spring](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spring.md) | Resilience4j：`CircuitBreakerStateMachine` | 关、开、半开三态：失败率或慢调用率超阈值就打开，开着不放行；等满时长转半开，只放固定个数的试探，达标关上、超标重开。 | S45 |
| [Spring](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spring.md) | Spring Cloud Stream Kafka binder：`enableDlq` | 重试满 `maxAttempts`（默认 3）后，原记录连异常信息发到死信主题，并等发送结果，发不成抛异常。部分对应：默认不开、要配消费组，重投要自己写。 | S46 |
| [Spring Boot](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spring-boot.md) | `spring.kafka.retry.topic.*` | 部分对应：开启后处理失败隔一会儿重做，缺省共处理 3 次、固定隔 1 秒，倍数、上限、抖动可设，用完发往 DLT。这组属性没有总时限和失败归类；重试由 Spring Kafka 做。 | S44 |
| [Spring Boot](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spring-boot.md) | `spring.rabbitmq.listener.simple.retry.*`、`spring.rabbitmq.template.retry.*` | 部分对应：缺省关；开启后最多重试 3 次，间隔、倍数、上限可设，监听用完交给恢复器。属性里没有抖动和总时限；监听的循环在 Spring AMQP，发送的在 Framework 的 `RetryTemplate`。 | S44 |
| [Spring Boot](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spring-boot.md) | `spring.kafka.retry.topic.*` 的 DLT | 部分对应：按主题做非阻塞重试，处理满 `attempts` 次后发到死信主题。转存在 Spring Kafka，Boot 只装配，且不让它自动建重试主题；「存成才确认」、重投、放弃在 Boot 出处里看不到。 | S46 |
| [Spring Boot](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spring-boot.md) | RabbitMQ 监听重试用尽后的 `RejectAndDontRequeueRecoverer` | 部分对应：开了监听重试，用完后缺省拒收、不回队列；代理配了死信交换机才转过去，否则丢弃。缺省做法不带异常原因，要自己存得换 `MessageRecoverer`；转存在代理里。 | S46 |
| [Spring Boot](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spring-boot.md) | `spring.pulsar.consumer.dead-letter-policy.*` | 部分对应：可配最大重投次数和死信主题，超过次数的消息转过去；次数不是正数会报错。转存由 Pulsar 客户端做，Boot 只映射属性；这个模块 4.2 起标了弃用，改由 pulsar-spring 提供。 | S46 |
| [Redis](https://github.com/amwtke/x-shape/blob/master/shapes/compare/redis.md) | `WATCH`、`MULTI`、`EXEC` | 被监视的键在 `EXEC` 前被改过，`EXEC` 回 nil，不执行任何命令，由客户端整段重做。 | S13 |
| [Redis](https://github.com/amwtke/x-shape/blob/master/shapes/compare/redis.md) | Sentinel 的 SDOWN、ODOWN、选 leader、故障转移 | 部分对应：判断一步比一步重，主观下线、客观下线、选出 leader 之后才开始故障转移。 | S12 |
| [Redis](https://github.com/amwtke/x-shape/blob/master/shapes/compare/redis.md) | AOF 重写限流（`aofRewriteLimited()`） | 部分对应：自动重写连续失败 3 次起，隔 1、2、4 分钟地拉长再试，封顶 60 分钟，成功即清零；不限次数、不加抖动，手动 `BGREWRITEAOF` 不受限。 | S44 |
| [Redis](https://github.com/amwtke/x-shape/blob/master/shapes/compare/redis.md) | 副本断线后重连主节点（`replicationCron()`） | 部分对应：链路断了就一直重连，连上后先试着只补缺的那段；已建立的链路断开时先立刻连一次，之后约每秒试一次，间隔不递增、次数不限。 | S44 |
| [Redis](https://github.com/amwtke/x-shape/blob/master/shapes/compare/redis.md) | Streams 的投递次数与另开一个流（`XPENDING`、`XNACK ... FATAL`） | 部分对应：官方建议的做法，不是服务端机制。次数超过自定的数，应用把消息放到另一个流并通知管理员；服务器只记次数、可标永久失败。 | S46 |
| [Kafka](https://github.com/amwtke/x-shape/blob/master/shapes/compare/kafka.md) | 生产者 `retries`、`retry.backoff.ms`、`retry.backoff.max.ms`、`delivery.timeout.ms` | 可重试的错误由客户端原样重发，间隔按 2 倍递增、有上限、加 20% 抖动；次数或总时限用完就报失败，业务代码不写重试。 | S44 |
| [Kafka](https://github.com/amwtke/x-shape/blob/master/shapes/compare/kafka.md) | Connect 的 `errors.retry.timeout`、`errors.retry.delay.max.ms` | 转换等操作抛可重试异常时，框架翻倍等待后原样再调，停机可打断等待，过了时限就放弃；之后按 `errors.tolerance` 跳过或让任务失败。 | S44 |
| [Kafka](https://github.com/amwtke/x-shape/blob/master/shapes/compare/kafka.md) | 客户端重连：`reconnect.backoff.ms`、`reconnect.backoff.max.ms` | 每连败一次间隔翻倍、到上限封顶、加 20% 抖动，连接就绪后失败数清零。部分对应：没有次数和总时限，也没有「稳住一段才清零」。 | S44 |
| [Kafka](https://github.com/amwtke/x-shape/blob/master/shapes/compare/kafka.md) | Connect sink 的 `errors.deadletterqueue.topic.name` | 坏记录连原键值写进死信主题，可带来源与异常头；任务用上报接口交来的记录，提交位移前先等写完。部分对应：没有死信的状态、重投、放弃。 | S46 |
| [Kafka](https://github.com/amwtke/x-shape/blob/master/shapes/compare/kafka.md) | 共享组死信：组配置 `errors.deadletterqueue.topic.name` | 投递次数用尽或客户端拒收的记录先记成 ARCHIVING，写死信主题后记 ARCHIVED，中断可续做。部分对应：卡里「存成了才算处理掉」这一条没有对应，写死信不成时的处置和卡不同；缺省只存元数据；没有重投、放弃。 | S46 |
| [Kafka](https://github.com/amwtke/x-shape/blob/master/shapes/compare/kafka.md) | Streams 的 `errors.dead.letter.queue.topic.name` | 配了主题名，内置异常处理器把原始键值、来源主题分区偏移和异常栈写进去，选「继续」时接着处理后面的。部分对应：自定义处理器要自己返回死信记录，没有状态、重投、放弃。 | S46 |
| [MySQL](https://github.com/amwtke/x-shape/blob/master/shapes/compare/mysql.md) | 错误 1213 `ER_LOCK_DEADLOCK` | 死锁时事务被回滚并返回此错误，手册要求应用随时准备把整个事务重发。 | S13 |
| [MySQL](https://github.com/amwtke/x-shape/blob/master/shapes/compare/mysql.md) | `replica_transaction_retries` | 复制应用线程遇到死锁等暂时性错误，回滚后隔一会儿重做同一个事务，间隔随次数加长、最长 5 秒；超过次数（默认 10）报错停下。部分对应：没有抖动和总时限。 | S44 |
| [MySQL](https://github.com/amwtke/x-shape/blob/master/shapes/compare/mysql.md) | `btr_cur_optimistic_insert()`、`btr_cur_pessimistic_insert()` | 部分对应：B 树插入先走轻的乐观路径，返回 DB_FAIL 才升级到重的悲观路径。 | S12 |
| [MySQL](https://github.com/amwtke/x-shape/blob/master/shapes/compare/mysql.md) | `innodb_force_recovery` | 取值 1 到 6，大值包含小值的功能，手册要求从 1 起逐级加大。 | S12 |
| [MySQL](https://github.com/amwtke/x-shape/blob/master/shapes/compare/mysql.md) | `SOURCE_CONNECT_RETRY`、`SOURCE_RETRY_COUNT` | 副本和源库断线后先立即重连一次，不成就每隔固定秒数（默认 60）再连，次数有上限（默认 10，0 为不限）。部分对应：间隔不递增、没有抖动。 | S44 |
| [MySQL](https://github.com/amwtke/x-shape/blob/master/shapes/compare/mysql.md) | `group_replication_autorejoin_tries` | 成员被组踢出后自动尝试重新加入，默认 3 次，每次隔 5 分钟，等待可被打断；次数用完按 `group_replication_exit_state_action` 收场。部分对应：间隔固定。 | S44 |
| [Node.js 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/nodejs.md) | `p-retry` 的 `pRetry(fn, { retries })` | 失败后按指数递增的间隔重做同一个函数，次数、总时长可限，可中途取消，抛 `AbortError` 就不再试。部分对应：默认不加抖动，单次间隔和总时长默认不设上限。 | S44 |
| [Node.js 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/nodejs.md) | `async-retry` 的 `retry(fn, { retries })` | 函数抛错就隔一段递增且默认带抖动的时间再做，想放弃时调 `bail`。部分对应：默认所有错误都重试，分类要业务自己写。 | S44 |
| [Node.js 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/nodejs.md) | MongoDB Node 驱动 `session.withTransaction()` | 回调或提交带 `TransientTransactionError` 标签时，驱动重新执行整个回调。 | S13 |
| [Node.js 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/nodejs.md) | PM2 的 `kill_timeout`、`exp_backoff_restart_delay` | 先发 SIGINT，超过 `kill_timeout` 再 SIGKILL；崩溃重启的间隔每次乘 1.5。 | S12 |
| [Node.js 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/nodejs.md) | undici 的 `RetryAgent`（`maxRetries`、`minTimeout`、`timeoutFactor`、`retryAfter`） | 按方法、状态码、错误码判断能否重试，间隔递增有上限，默认听 `Retry-After`，缺省不重试 POST。部分对应：没有总时限，也不加抖动。 | S44 |
| [Node.js 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/nodejs.md) | `opossum` 的 `new CircuitBreaker(action, options)`、`breaker.fallback()` | 错误率超阈值就打开，不调下游而走备用函数；过 `resetTimeout` 半开，放一次试探，成了关上、败了再开。部分对应：闸换状态前发出、之后才回来的旧结果不丢，仍能改变闸的状态。 | S45 |
| [Node.js 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/nodejs.md) | BullMQ 的 failed 集合、`job.retry()` | 试满 `attempts` 次或抛 `UnrecoverableError`，任务带 `failedReason` 进 failed 集合，可重投。部分对应：只挪编号；没有放弃状态和告警；`removeOnFail` 会删。 | S46 |
| [Python 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/python.md) | `tenacity` 的 `@retry`（`stop_after_attempt`、`stop_before_delay`、`wait_exponential`） | 重试循环在库里：按条件归类、查次数或时限、算递增间隔、原样再调，用完抛 `RetryError`。差在缺省不限次数、不等待、任何异常都重试，要自己声明收紧。 | S44 |
| [Python 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/python.md) | urllib3 的 `urllib3.util.Retry` | 按方法和状态码决定可否再试，间隔指数递增有上限，对方给了 `Retry-After` 就听对方的，次数用完缺省抛 `MaxRetryError`。部分对应：没有总时限，退避系数缺省 0，即不做退避。 | S44 |
| [Python 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/python.md) | Celery 任务的 `autoretry_for`、`retry_backoff`、`max_retries` | 抛出指定异常就重发任务，超过次数抛回原异常；开了 `retry_backoff`（缺省关，关着时固定间隔）才指数递增、封顶、加抖动。部分对应：没有总时限，结果不明时不会先查对方。 | S44 |
| [Python 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/python.md) | Celery worker 的 warm shutdown、soft shutdown、cold shutdown | 先 warm 等任务做完；开了 `worker_soft_shutdown_timeout` 则限时等，超时升级为 cold 强停任务。 | S12 |
| [Python 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/python.md) | `pybreaker` 的 `CircuitBreaker(fail_max, reset_timeout)` | 连续失败到 `fail_max` 就打开，期间调用直接抛 `CircuitBreakerError`；过了 `reset_timeout`，下一次调用作半开试探，成了关上、败了重开。部分对应：没有备用结果，要调用方接住异常自己给。 | S45 |
| [Spark](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spark.md) | `spark.task.maxFailures` | 部分对应：没有间隔。任务失败后立刻放回待调度队列原样再跑，同一任务连续失败到上限（默认 4 次）就中止作业；也没有总时限。 | S44 |
| [Spark](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spark.md) | `spark.stage.maxConsecutiveAttempts`、`FetchFailed` | 上游 shuffle 输出丢失（FetchFailed）时调度器重提上游 stage，连续尝试超过上限才中止。 | S12 |
| [Spark](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spark.md) | `spark.excludeOnFailure.*`、`HealthTracker` | 部分对应：executor 或节点失败累计到阈值就不再派任务，整个应用级的排除默认 1 小时后无条件放回；任务改派别处，没有半开试探和备用结果，默认关闭。 | S45 |
| [Spark](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spark.md) | `spark.shuffle.io.maxRetries`、`spark.shuffle.io.retryWait`、`RetryingBlockTransferor` | 部分对应：取 shuffle 块遇 IO 异常，等固定时长后只重取还没拿到的块，超过次数把失败交给调用方；间隔不递增、无抖动、无总时限，等待不能取消。 | S44 |
| [Spark](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spark.md) | 独立部署模式 `Worker.reregisterWithMaster()` | 部分对应：Worker 连不上 Master 时定时重新注册，前几次间隔短、之后拉长，间隔带随机系数，次数到上限就退出进程；间隔只分两档，没有总时限。 | S44 |
| [Elasticsearch](https://github.com/amwtke/x-shape/blob/master/shapes/compare/elasticsearch.md) | `if_seq_no` 与 `if_primary_term`；update API 的 `retry_on_conflict` | 写入带上读到的序号，对不上就拒绝；update 冲突时由服务端按次数重试。 | S13 |
| [Elasticsearch](https://github.com/amwtke/x-shape/blob/master/shapes/compare/elasticsearch.md) | `index.allocation.max_retries`、`POST _cluster/reroute?retry_failed` | 分片分配失败自动重试，到上限就停，要等人工触发 retry_failed 才再试。 | S12 |
| [Elasticsearch](https://github.com/amwtke/x-shape/blob/master/shapes/compare/elasticsearch.md) | `cluster.routing.allocation.disk.watermark.low`、`high`、`flood_stage` | low 不再往该节点分配分片，high 把分片迁走，flood_stage 给索引加只读（可删除）块。 | S12 |
| [Elasticsearch](https://github.com/amwtke/x-shape/blob/master/shapes/compare/elasticsearch.md) | Java 客户端 `BulkIngester` 的 `backoffPolicy`（`BackoffPolicy.exponentialBackoff`、`constantBackoff`） | 部分对应：批量结果里状态为 429 的条目按策略给的间隔原样重发，有次数上限，用完随结果交给监听器；整个请求失败的不重发，缺省一次也不重试，没有抖动和总时限。 | S44 |
| [Elasticsearch](https://github.com/amwtke/x-shape/blob/master/shapes/compare/elasticsearch.md) | 主分片向副本分片转发写入：`RetryableAction`、`indices.replication.retry_timeout` | 遇到内存熔断、线程池拒绝、连接异常才把同一请求重发给副本，间隔上界翻倍并加随机，默认总时限 60 秒，可取消；做不成就按副本失败处理，写操作会报给主节点把该副本判失败。 | S44 |
| [Elasticsearch](https://github.com/amwtke/x-shape/blob/master/shapes/compare/elasticsearch.md) | Java 低层 REST 客户端 `RestClient` 的节点黑名单（`DeadHostState`） | 部分对应：节点失败一次（抛异常或回 502、503、504）就拉黑，改发别的节点；时长从 1 分钟递增到最长 30 分钟，请求成功才移出。差别：到点后直接当好节点用，不限试探个数；全拉黑时仍挑一个发，闸不会真正关死。 | S45 |
| [Elasticsearch](https://github.com/amwtke/x-shape/blob/master/shapes/compare/elasticsearch.md) | 数据流的失败存储（failure store，`data_stream_options.failure_store`） | 部分对应：管道出错或映射冲突的文档，连原文和错误写进该数据流的失败索引（需启用），其余照常写；存不进去就按原错误返回。差别：没有待处理、已重投这类状态，也没有重投入口，默认保留 30 天后删除。 | S46 |

</details>
<!-- gen:seen:end -->

## 用起来是什么样

### 框架管什么

- 重试的循环和次数统计在框架里。业务代码不写 `while` 加 `catch`，也不自己数「已经试了几次」。
- （S12）先试哪一级、什么时候升级由框架定。调用方只说明自己允许走到哪一类手段，不指定起点，也不能跳级。
- （S12）每一级做完，框架都会重新检查目标是否达成，以检查结果为准，不信这一级自己报的成功。
- （S12）每一级有次数和时限，整个流程还有一份总预算。预算用完就进入最后的收尾动作，不会无限试下去。
- （S13）发现冲突时，框架先放掉本轮拿到的东西，再回到开头整段重做。提交只在没有冲突时才发生。
- 失败和冲突是两种不同的结果。真正的业务失败不会被拿去重试。
- （S44）先归类再决定：确定做不成的不再试，结果不明的先查对方做没做；间隔递增、有上限、加抖动，次数或总时限用完给明确结局。
- （S45）调用前先问闸：开着就不发请求，走备用或报「暂不可用」；失败到阈值（连续几次或一段时间里的比例）打开，到点放试探，成了才关。
- （S46）试到头或确定做不成的那件连原件和原因写进存放处，写成了才从主流程确认掉，写不成就停在这条并告警；重投走正常处理的同一个入口。
- （S46）有明确批次的活（一批导入、一次代发），挪走的坏件有额度：不写按 0，超过就整步停；坏件数从转存记录里数，按批次跨重跑累计；配置错、没权限这类和单条数据无关的错一出现就整步停，不占额度。

### 你写什么

- （S12）一个目标检查函数，例如「这笔退款是否已到账」。写在阶梯定义里，一个阶梯一个，不能有副作用。
- （S12）每一级一个回调，例如「原通道重试」「换备用通道」，每个只有几行。每一级的次数、时限、代价标签写在同一行的配置里。
- （S12）一个最后的收尾动作，例如「转人工处理」，必填，而且只能有一个。
- （S12）调用时传入的约束，例如批量任务只许重试，不许换通道。通常是一个枚举集合。
- （S13）一个只读只算的循环体，一个「带版本号才写入」的提交函数，以及重试上限和耗尽后的去向。
- （S44）「做一次」的函数和幂等键算法、失败归类、查结果的函数（没有就当查不了）、次数和总时限、用完后的处置。
- （S45）被保护的调用、什么算成什么算败什么不算、备用结果（可不配）、阈值、打开时长和试探数。
- （S46）处理函数（必须可重复调用）、哪些错确定做不成（可不配）、存放处、重投和放弃的操作入口（可不配），还有次数、超时、容量、保留期这些数。
- 业务名字（级别、约束、结果）落在枚举上，不散在字符串里。

### 写错了谁来拦

| 写错的情况 | 谁来拦 | 内核里的做法 |
|---|---|---|
| 级别的先后顺序在好几处各写一份 | 只能靠评审 | 内核里也只靠约定，页分配的顺序散在 `goto` 里，见 `mm/page_alloc.c:4710` 的 `__alloc_pages_slowpath` |
| 某一级的处理回调没有实现 | 运行时检查 | `drivers/scsi/scsi_error.c:1013` 检查 `eh_device_reset_handler` 为空就当这一级失败，接着升级 |
| 某一级返回了框架不认识的结果 | 编译器 | 结果用枚举类型，见 `drivers/pci/pcie/err.c:24` 的 `merge_result` 参数 `enum pci_ers_result` |
| 一级里无限重试，没有上限 | 运行时检查 | 上限写成常量由框架计数，见 `mm/internal.h:610` 的 `MAX_RECLAIM_RETRIES` |
| 不可逆的一级没有挂调用方约束 | 运行时检查 | 杀进程那一级先看请求有没有放行，见 `mm/oom_kill.c:1149` 对 `__GFP_FS` 的判断 |
| 重做的循环体里提前做了外部写入（S13） | 只能靠评审 | 内核里也只靠约定，`fs/d_path.c:246` 的 `read_seqretry` 只是在拷贝完之后才校验 |
| 阶梯没有收尾动作，或每级没标代价、顺序不单调 | 启动时校验 | 内核里没有这类检查，是业务系统新增的，放在 `build()` 里做 |
| （S44）确定做不成的错误也拿去重试 | 只能靠评审 | 内核里靠把错误码列全，见 `drivers/scsi/scsi_error.c:1881` 的 `scsi_noretry_cmd`。业务侧补测试：参数错只调一次 |
| （S44）次数和总时限都没设 | 启动时校验 | 内核不检查有没有设，Ceph 间隔封顶在 `MAX_DELAY_INTERVAL` 却没有次数上限，见 `net/ceph/messenger.c:1650`。业务侧在 `build()` 里拒绝，「不限」要显式声明 |
| （S44）结果不明时不查就重发 | 只能靠评审 | 内核里没有对应物（迁移新增）。业务侧测试：对方不去重时超时，只收到一次请求 |
| （S45）调用前忘了问闸 | 只能靠评审 | 内核里只靠把判断写在调用处，见 `mm/compaction.c:2837` 起的 `compaction_deferred`。业务侧让下游客户端只能经熔断器调用 |
| （S45）不是下游的错也记成失败 | 只能靠评审 | 内核里集中归类，见 `include/linux/blk_types.h:185` 的 `blk_path_error` |
| （S45）时限、阈值、打开时长缺了或配成 0 | 启动时校验 | 内核里多是常量或缺省值，个别 0 表示整个关掉（`sysctl_tcp_fastopen_blackhole_timeout`，`net/ipv4/tcp_fastopen.c:586`）。启动校验是迁移新增 |
| （S46）存放处记不下，还当作记过了往下走 | 只能靠评审 | md 看返回值，`badblocks_set` 失败就停用这块盘（只剩最后一块好盘时缺省不踢，改把阵列标坏、拒绝新写），见 `drivers/md/md.c:10420`。业务侧写不进去就停住这个分区 |
| （S46）没配存放处，失败只打日志 | 启动时校验 | 内核里没有这类检查。业务侧 `build()` 缺存放处就抛异常 |
| （S46）同一件事进来两次存成两条，或把「已重投」改回待处理 | 运行时检查 | 内核里没有对应物（迁移新增）。业务侧按出处拼编号，重复写不新增也不改状态 |

表里前三种「谁来拦」的行，落地成业务框架时应当做成 `build()` 时的检查或者测试；S44、S45、S46 里只能靠评审的几行，至少用假下游（或写不进去的假存放处）和可拨的时钟补测试。

## 变体：怎么选

<!-- gen:variants:begin -->
先回答这个问题：**失败之后怎么办：马上整段重做、等一会儿原样再发、换更重的手段、先不调了，还是存起来等人处理？**

| 变体 | 什么时候用它 | 它规定了什么 | 详细 |
|---|---|---|---|
| **S13 乐观重试环** | 和别人撞车了（有版本号这类凭据）：马上重读，整段重做。 | 先不加锁直接做，做完再检查这期间有没有被别人动过；动过就整段重做。重做的循环由框架持有。 | [规格卡](S13-optimistic-retry.md) · [源码走读](https://github.com/amwtke/x-shape/blob/master/shapes/examples/S13-optimistic-retry.md) |
| **S44 退避重试** | 对方暂时不行：等一会儿原样再发，间隔越来越长，次数和总时限有上限。 | 对方暂时不行（忙、超时、断了），隔一会儿把同一件事原样再做一遍：间隔越来越长，次数和总时限有上限，只重试「再做一遍可能成」的失败，用完了有明确结局。 | [规格卡](S44-backoff-retry.md) · [源码走读](https://github.com/amwtke/x-shape/blob/master/shapes/examples/S44-backoff-retry.md) |
| **S12 升级阶梯** | 要换手段：轻的办法不管用，换更重、影响面更大的办法。 | 处理故障的手段按「由轻到重、影响面由小到大」排成阶梯；框架从最轻的一级试起，不行再升一级，每级有次数和时限。 | [规格卡](S12-escalation-ladder.md) · [源码走读](https://github.com/amwtke/x-shape/blob/master/shapes/examples/S12-escalation-ladder.md) |
| **S45 熔断与回退** | 一个下游连着失败：先不调它了，直接给备用结果或报「暂不可用」，隔一阵放几笔试探。 | 对同一个下游连着失败到一定程度，就先不调它了，直接给调用方备用结果或专门的错误；隔一阵放少量试探，成了才恢复。 | [规格卡](S45-circuit-breaker.md) · [源码走读](https://github.com/amwtke/x-shape/blob/master/shapes/examples/S45-circuit-breaker.md) |
| **S46 死信转存** | 试到头还做不成、又不能丢：连原样内容和原因存到专门的地方，后面的继续走，有人查、重投或作废。 | 一件事试到头还是做不成，就把它连同原样内容和失败原因挪到一个专门的地方，存成了才算从主流程里处理掉，让后面的继续走；挪过去的有人管：能查、能重投、能放弃。 | [规格卡](S46-dead-letter.md) · [源码走读](https://github.com/amwtke/x-shape/blob/master/shapes/examples/S46-dead-letter.md) |
<!-- gen:variants:end -->

**容易和 S13 记混的是 S44：对方暂时不可用，隔一会儿再发同一个请求。** S13 要有凭据证明「被别人改了」，循环体也不能有外部副作用；S44 的请求可能已经发出去了，超时这类结果不明的情况下对方可能做了、也可能没做，保证不做两遍靠的是幂等键和先查结果。见 [S44 规格卡](S44-backoff-retry.md)，两种常见场合另有例子页：

- 有人等结果：[退避重试](https://github.com/amwtke/x-shape/blob/master/archs/spring/x7/S44-retry-with-backoff.md)
- 没人等结果，断了就一直连：[断线重连](https://github.com/amwtke/x-shape/blob/master/archs/spring/x7/S44-reconnect-loop.md)

## Linux 内核里

升级阶梯在内核里有 6 个互相独立的子系统在用（内存分配、SCSI 错误恢复、PCI 错误恢复、USB 枚举、路径查找、io_uring 执行），乐观重试环也是 6 个（序号锁、DRM 加锁、netfilter 批处理、NFS 客户端、路径查找、缺页处理），两者都是内核里的常见写法。

| 变体 | 内核里的哪一块 | 框架是谁 | 接进来的各家要写什么 |
|---|---|---|---|
| S12 | SCSI 错误恢复 | `drivers/scsi/scsi_error.c:2235` 的 `scsi_eh_ready_devs` 把各级复位按由轻到重写在一处，最后是下线设备 | 各家驱动在主机模板里填复位回调，没填的那一级当作失败，见 `drivers/scsi/scsi_error.c:1013` 的 `eh_device_reset_handler` |
| S12 | 内存分配慢路径 | `mm/page_alloc.c:4710` 的 `__alloc_pages_slowpath` 依次唤醒后台回收、直接回收、压缩、杀进程 | 调用方只传标志位，说明允许走到哪几级，不挑级别 |
| S12 | USB 设备枚举 | `drivers/usb/core/hub.c:5458` 的 `PORT_INIT_TRIES` 循环，试到一半再把端口电源断一次，最后关掉端口 | 设备驱动不用写，次数和顺序都在核心里 |
| S12 | 路径查找 | `fs/namei.c:2839` 的 `path_lookupat` 先走无锁，遇到 `-ECHILD` 退到有引用计数的走法，遇到 `-ESTALE` 强制重新校验 | 各文件系统在校验回调里返回对应的错误码 |
| S13 | DRM 显示加锁 | `include/drm/drm_modeset_lock.h:204` 的 `modeset_lock_fail` 标签：遇到死锁就先放锁再整段重来 | 驱动只写 BEGIN 与 END 这对宏之间的代码，并把 `-EDEADLK` 原样往上传 |
| S13 | 序号锁的读侧 | `fs/d_path.c:246` 的 `read_seqretry`：读完发现被改过，就回到 `read_seqbegin` 再读 | 业务只写读取和拷贝那几行，并保证可以重复执行 |
| S13 | netfilter 批处理 | `net/netfilter/nfnetlink.c:569` 的 `NFNL_BATCH_REPLAY`：先 `abort` 掉这一批，再整批重放 | 各子系统实现 `abort` 回调，并在需要重放时返回 `-EAGAIN` |

另外三个变体不在上表里，家数基本按「同一代码库只算一家」数（S44 有一处归组上的取舍，见下）。

- **S44 退避重试**有 6 家：NFS 客户端（含 sunrpc）、网络（TCP 与 Ceph 通信层）、SCSI、NVMe、USB HID、SCSI target 的 SBP（sunrpc 的代码在 `net/` 下，这里归在 NFS；要是并进网络那一家就是 5 家）。共同点是失败后把同一件事再做一遍；不一致的是归类（TCP、Ceph 缺）、间隔递增（SCSI、NVMe 没有）、上限（限次数、限时间或不放弃）。抖动在内核里只零星见到（这 6 家所引的代码里都没加），「结果不明先查」一家都没有。逐家位置见 [S44 规格卡](S44-backoff-retry.md) 第 4 节。
- **S45 熔断与回退**有 5 家：网络（TCP Fast Open 与 SCTP 路径）、内存整理推迟、NFS 并行数据通路、dm 多路径、x86 机器检查中断风暴，另有 NVMe 多路径只算半个。共同点是失败后跳过、走另一条路；不一致的是怎么数失败、打开多久、能否自己恢复（4 家能，dm 靠用户态发指令）。「半开只放固定个数」没有一家做到。逐家位置见 [S45 规格卡](S45-circuit-breaker.md) 第 4 节。
- **S46 死信转存**有 4 家局部对应：md 坏块表、UBI 坏块、内存坏页隔离、套接字错误队列；错误队列满了就丢，和本变体相反，严格只算前三家。共同点只是后面的继续走；记下的多是「哪里坏了」而不是「哪件事没做成」，重投内核里没有，没有一家六步走全。逐家位置见 [S46 规格卡](S46-dead-letter.md) 第 4 节。

每个变体各有一页源码走读，见上面「变体：怎么选」表格的最后一列。

## 对应的设计模式

<!-- gen:gof:begin -->
| 模式 | 关系 | 说明 | 业界软件里的例证 |
|---|---|---|---|
| 责任链 | 相关 | S12 的每一级像链上的一环，但往下传是因为「上一级失败了」，不是因为「不归我管」。 |  |
| 状态 State | 相关 | 熔断器的关、开、半开是一台小状态机。 |  |

23 个模式的完整对照见 [compare/design-patterns.md](https://github.com/amwtke/x-shape/blob/master/shapes/compare/design-patterns.md)，例证的出处在各软件的对照页里。
<!-- gen:gof:end -->

## 别用错

<!-- gen:confuse:begin -->
- 和 X05 步骤链与撤销：撤销是往回走，重试和升级是继续往前试。
- 和 X04 的能力协商（S06）：S06 是事先知道不支持，S12 是试过失败了。
- 和 X16 期限与心跳：发现「超时了、没动静了」是 X16；发现以后再试几次、换什么手段，是 X07。
- S13 和 S44：S13 是被别人改了（有版本号这类凭据），马上重读重算；S44 是对方暂时不行，等一会儿原样再发，靠幂等键和先查结果保证不做两遍。
- S44 和 S45：S44 管一次请求，隔一会儿再发；S45 管一个下游，闸开着的时候一次都不发。常套在一起用：熔断在外，重试在内。
- S12 和 S45：S12 每次请求都从最轻的一级试起，不记上一次的结果；S45 记住最近的失败，只有「调」和「不调、走备用」两条路，到点自己试着恢复。
- S46 和 S12 的末级：做不成只需要报一下、没人补做，用 S12 的终局动作；要把原件存下、事后重投或作废，用 S46。
- S45 和 X13 的水位背压（S27）：按失败数停调一个下游是 S45；按积压量让上游等是 S27。
<!-- gen:confuse:end -->

## 最小示意

场景：调第三方退款接口。处置手段由轻到重排成阶梯：原通道重试（最多 3 次）、换备用通道、转人工处理。主要演示 S12。

下面是示意，没有编译过，类名和方法名都不是定稿。

```java
enum Rung    { RETRY_ORIGINAL, SWITCH_CHANNEL, MANUAL_REVIEW }   // 业务名落在枚举上
enum Cap     { SWITCH_CHANNEL }                                  // 调用方能表达的约束
enum Outcome { SOLVED, UNSOLVED, GIVE_UP }                       // 每级只能返回这三种

static final Ladder<RefundCtx> REFUND = Ladder.<RefundCtx>builder("refund")
    .goal(ctx -> ctx.isRefunded())                               // 每级之后由框架调用，无副作用
    .rung(Rung.RETRY_ORIGINAL, ctx -> ctx.refundVia(ctx.originalChannel()),
          r -> r.attempts(3).backoffMillis(200, 2000)            // 本级最多 3 次
                .timeout(Duration.ofSeconds(30)).cost(1))
    .rung(Rung.SWITCH_CHANNEL, ctx -> ctx.refundVia(ctx.backupChannel()),
          r -> r.requires(Cap.SWITCH_CHANNEL)                    // 换通道不可逆，必须挂约束
                .attempts(1).timeout(Duration.ofSeconds(60))
                .cost(5).irreversible(true))
    .terminal(Rung.MANUAL_REVIEW, ctx -> ctx.openManualTicket()) // 收尾，必填且唯一
    .totalBudget(Duration.ofMinutes(10))
    .onSolved((ctx, rung) -> Metrics.solvedBy("refund", rung))   // 记录是哪一级解决的
    .build();                                                    // 定义有错在这里抛异常

// 调用方只给约束，不选级别
LadderResult r = REFUND.run(new RefundCtx(order, EnumSet.of(Cap.SWITCH_CHANNEL)));
```

- **框架规定死的**：从最轻的一级试起，每级之后重新检查目标，成功就停，没成功才升级；次数、时限和总预算由框架计数；调用方不能指定起点或跳级。
- **业务自由填的**：目标检查、每一级的回调和各自的次数与时限、收尾动作、调用时传入的约束，以及指标怎么记。
- **build() 会拒绝的**：没有收尾动作或没有总时限；非终局的级没给单次时限，或总时限装不下各级的次数和时限；每级的代价序列不是由小到大；不可逆的一级没有声明 `requires(...)`；级别名重复，或某个约束没有任何一级使用。
- **和 S13 的分界**：如果失败的原因是和别人同时改了同一条记录（版本号对不上），不该升级换手段，而应整段重读重算再提交，那是 S13 乐观重试环，循环体是可重做的读和算，提交时比较版本号。

S44、S45、S46 的写法不在上面这段里，各看规格卡第 5 节的落地草图：[S44](S44-backoff-retry.md)、[S45](S45-circuit-breaker.md)、[S46](S46-dead-letter.md)。
