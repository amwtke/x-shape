<!-- 由 tools/build_skill.py 从 shapes/X13-limits-and-backpressure.md 生成，不要手改。原文：https://github.com/amwtke/x-shape/blob/master/shapes/X13-limits-and-backpressure.md -->

# X13 限额与流控：资源有限时，谁能用多少、快满了怎么办

<!-- gen:head:begin -->
> **回答的问题**：资源（钱、库存、并发、内存、队列）有限：怎样分给各层各方？怎样记账？快到头时怎样让上游慢下来？单位时间几次、同时几个、单次多大，各在哪里卡？
> **变体**：[S26 层级配额记账](S26-hierarchical-charge.md)、[S27 双水位背压](S27-watermark-backpressure.md)、[S47 按键限速](S47-rate-limit.md)、[S48 并发名额](S48-concurrency-permits.md)、[S49 硬上限](S49-hard-cap.md)、[S51 按权重分配](S51-weighted-share.md)、[S25 约束聚合](S25-constraint-aggregation.md)
> **对应的设计模式**：组合（部分）；观察者、中介者（相关）
> **也叫**：配额、限流、限频（令牌桶、漏桶，S47）、背压（backpressure）、迟滞、舱壁（bulkhead）、计数信号量（S48）、单次上限、大小限制、递归深度限制（S49）、加权轮转、流量切分、灰度分流（S51）、熔断器（Elasticsearch 的叫法，指内存记账；连着失败先不调的那种是 X07 的 S45）
<!-- gen:head:end -->

## 这个构形是什么

<!-- gen:what:begin -->
把「有限」变成框架里的数字和线：用量按层级记账，超了就拒；积压到高水位让上游停，降到低水位再放；单位时间最多几次、同时最多几个、单次最多多大，各是一个事先定好的数，在固定的位置数，到了就拒或有限地等；几方按比例分同一股量时，比例写在一张权重表里；上限由多方共同决定时取最严的。业务代码只在固定的位置申请和归还。

**生活里的例子**

- 家庭预算：孩子花钱，既记自己的账，也记全家的账。
- 水塔的浮球阀：水位高了关，低了开。
- 商场限流：人满了门口拦住，出来一批放一批。
- 景区入口每分钟只放这么多人，过一分钟名额自己又有了。
- 停车场的车位：满了在门口等或掉头走，开出去一辆才进一辆。
- 电梯限载：超了就响铃不走，不会关上门先送一半人。
- 合伙开店按出资比例分红。

**业务里的例子**

- 集团→部门→个人的预算；商户→门店→收银员的限额。
- 租户的资源配额。
- 消息积压时让生产方慢下来。
- 同一个限流值受平台、商户、活动三方约束。
- 短信验证码每号每分钟一条；开放平台按合作方限每秒请求数。
- 导出报表最多同时 5 个；调支付渠道最多 20 个在途请求。
- 批量代付一次最多 1000 笔，超了整批退回。
- 新版本先放 5% 的流量；三家供应商按 5:3:2 分单。

**业务文档里出现这些说法，就该想到它**：「额度」「配额」「限流」「积压」「阈值」「超过……时暂停」「取最严」「每分钟最多」「最多同时」「一次最多」「按比例」「灰度」
<!-- gen:what:end -->

> **机器能检查的描述**：[formal/X13-limits-and-backpressure.md](https://github.com/amwtke/x-shape/blob/master/formal/X13-limits-and-backpressure.md)。这个构形的规则在那里写成了检查器能跑的形式，和编程语言无关，七个变体都写了；落地时要定哪几件事、每种选择会有什么后果，也在那一页。

## 来历

这个构形是从 Linux 内核里几处「资源有限」的子系统总结出来的：内存 cgroup（给一组进程设内存上限的机制）、网络发送队列（网卡发包前排队的那段缓冲）、内存分配与回收（管物理内存怎么分、不够时怎么腾）、电源管理的延迟要求，以及稳压器子系统（管芯片供电电压的那一层）。最早的三个变体（S26、S27、S25）都从内核总结而来，没有来自作者自己仓库的；后加的四个见表下面。

| 取自哪个系统 | 它在那里解决什么问题 | 总结成了哪个变体 |
|---|---|---|
| 内存 cgroup，`mm/page_counter.c:118` | 一组进程的内存要计入自己、也计入上面每一层，任何一层满了都不能再批 | S26 层级配额记账 |
| 用户命名空间，`kernel/ucount.c:214` | 每个命名空间限制自己能创建多少对象，上级的限制也要同时算上 | S26 层级配额记账 |
| 网络发送队列，`include/net/netdev_queues.h:217` | 网卡发得比协议栈送得慢时，让上面先停一停，腾出位置再继续 | S27 双水位背压 |
| 内存分配与回收，`mm/vmscan.c:6756` | 空闲内存快见底时，后台先腾，不能等到完全没有了才动手 | S27 双水位背压 |
| 电源管理的延迟要求，`kernel/power/qos.c:98` | 多个驱动各自要求「延迟不能超过多少」，系统只能有一个生效值 | S25 约束聚合 |
| 稳压器电压，`drivers/regulator/core.c:474` | 多个使用方各自要求电压区间，要找出大家都满足的那一段 | S25 约束聚合 |
| 防火墙按键限速，`net/netfilter/xt_hashlimit.c:727`（`hashlimit_mt_common`） | 按来源地址等每个键各开一个桶，额度随时间补回来，够就扣，不够就算超限 | S47 按键限速 |
| 块层请求标签，`block/blk-mq-tag.c:137`（`blk_mq_get_tag`） | 设备同时能接的请求有限，占到一个标签才往下发，做完归还 | S48 并发名额 |
| nftables 装规则，`net/netfilter/nf_tables_api.c:4091`（`nft_chain_validate`） | 链跳链的层数有定死的上限，装规则时边走边数，超了整批装不进去 | S49 硬上限 |
| IPVS 加权轮转，`net/netfilter/ipvs/ip_vs_wrr.c:159`（`ip_vs_wrr_schedule`） | 几台后端各带一个权重，新连接按权重比例分给它们 | S51 按权重分配 |

规格卡的证据栏写明：S26 在 3 个独立子系统族里有层级记账（内存与 hugetlb、cgroup 的 pids 与 misc 与设备内存、用户命名空间），S27 在 4 个独立子系统里有 5 个实例，S25 在 5 个独立子系统里有同样的「请求加聚合」实现。同一个做法在这么多互不相干的地方各出现一遍，所以认为它是反复出现的构形，不是某一处的特例。业界软件里有同样的做法：Elasticsearch 的父子熔断器对应层级记账，Node.js 流的 `highWaterMark` 对应水位背压。[Linux 与业界](https://github.com/amwtke/x-shape/blob/master/shapes/compare/linux-and-industry.md)一页把它们归为两边各自独立长成，不是谁学谁。逐个变体的细节见下面「Linux 内核里」一节。

S47、S48、S49、S51 是 2026-12-25 加的：先在对照 Spring 四个项目的源码时归出（原来三张卡装不下「靠时间补、不归还」「同时几个」「单次多大」「按比例分」），再回内核找到对应做法。证据强弱不一：S48 有 5 个独立子系统、S51 有 4 家，置信度高；S47、S49 各 4 家，置信度中，S47 只有网络一家做全了「按键各建一份、闲了回收」，S49 没有一家把卡里的固定流程走全。S51 在 Spring 那边只有两条记录，没有单独的例子页。

## 使用场景

需求里出现「额度」「限额」，就想 S26；出现「积压」「处理不过来」，就想 S27；出现「几方都有要求，取最严」，就想 S25。出现「每分钟最多几次」想 S47，「同时最多几个」想 S48，「一次最多多少」想 S49，「按比例分」「先放 5%」想 S51。

- **营销预算按层级扣（S26）**。需求写「集团给各事业部发预算，事业部再分给各活动，活动花的钱同时算在事业部和集团头上」。不用这个构形时，每个活动查一遍自己的余额再各自扣上级，两个活动同时发券，上级就被扣超了，而且中途失败时没人知道哪层已经扣了。用了之后，框架定下从活动一路记到集团、任何一层不够就整笔拒绝并退回已扣的；业务只写每个节点的名字、上级和上限。以后多一个层级，只在额度树里加一行。

- **门店收银限额（S26）**。需求写「商户、门店、收银员三级单笔和日累计限额，退款要把额度还回去」。老写法是在下单代码里三个 `if`，退款又手写三处减回，漏一处额度就慢慢漂移。用了之后，申请和归还的流程在框架里，拒绝时会告诉调用方是哪一层超限；业务只写额度树，以及调低额度时低于现有用量怎么办。以后加一层（比如区域）只加一个节点。

- **SaaS 租户资源配额（S26）**。需求写「按租户限制存储空间和接口在途请求数，租户下再分团队，超过预警线先提醒，超过上限才拒绝」。不用时，预警和拒绝散在各个接口里，阈值改一次要找一圈。用了之后，超过预警线但没超上限的申请照常成功，框架把超出的部分在请求结束的固定位置交给业务回调；业务只写预警线和回调里提醒谁。以后多一种受限资源，加一棵额度树。Elasticsearch 的父子熔断器就是这个做法。

- **消息推送积压（S27）**。需求写「推送队列积压超过上限就让上游先停，降到一半以下再恢复」。常见写法是队列一满就丢或者一满就抛异常，上游一放开又立刻灌满，来回抖动。用了之后，停和放用两条不同的线，两线之间保持原状，上游被唤醒而不是自己轮询；业务只写两个水位数字、当前余量怎么算，以及后台消费者。以后换一个队列，只换这三样。Spring 的 `Flux.limitRate` 就是这个做法。

- **订单同步下游仓库（S27）**。需求写「仓库系统处理不过来的时候，订单系统别再猛推，先慢下来」。不这样做时，订单系统一直推，仓库接口超时，订单侧重试把压力放得更大。用了之后，积压比较和放慢的时机在框架里，被放慢的方式（停、睡眠等待、按比例放慢）和等待上限用枚举选一个；业务只写余量怎么算。以后接入第二个仓库，各填一份自己的水位。

- **数据入库的写入压力（S27）**。需求写「埋点数据涌入时，先让后台落盘，实在来不及才让写入方自己等」。老做法是写入方直接写库，库一慢整条链路都卡住。用了之后，后台先行、触底才让前台自己承担，由框架在两条水位之间切换；业务只写余量函数和后台消费者干到哪条线停。以后多一类数据，加一份水位配置。Node.js 的 `writable.write()` 返回 false 再等 `'drain'` 是同一个做法。

- **交易限额取最严（S25）**。需求写「风控限额、产品限额、客户自设限额同时存在，取最严的；谁撤销了，当前限额要自动变回来」。不用这个构形时，每次下单现算一遍三个来源，谁改了没人通知，页面也答不出「现在的限额是被谁限制成这样的」。用了之后，各方登记自己的要求并带上来源说明，框架按声明的合并方式（取最小）算出生效值，变了才通知，撤销后自动重算；业务只写合并方式和没人设限时的值。以后多一个限制方，只多一个登记点。

- **设备上报间隔（S25）**。需求写「电表平时每分钟上报，运维排查故障时临时要求每十秒，节能模式又要求放慢，以最紧的为准」。不用时，几个功能直接改同一个设备配置，后改的覆盖先改的，撤销时不知道该恢复成什么。用了之后，各功能只登记自己的要求，不碰设备配置，框架取最小间隔下发，有人撤销就重新合出来；业务只写合并方式。以后多一个功能要调间隔，只多登记一份要求。

- **短信验证码限频（S47）**。需求写「同一手机号每分钟最多发 1 条验证码，同一来源地址和全站也各有上限」。不用它时，代码先查发送记录里这一分钟发过没有，没有就发再记一笔；两个请求同时到，都查到没发过。用了之后，框架按取键、补额度、判断并扣掉的固定顺序做，发过的次数不归还；业务只写限谁、限额表、超了怎么回、存储出错时放行还是拒绝。以后多限一个接口，限额表加一行。

- **调支付渠道的在途请求（S48）**。需求写「对方只许 20 个在途请求，第 21 个最多等 2 秒再回系统忙」。不用它时，代码自己加减一个计数，某条异常路径忘了减，可用名额越来越少，最后全部请求都被拒。用了之后，占、做、还都由框架做，成败都归还；业务只写名额数、等多久和最多几个人排队、要做的事。以后接第二个渠道，再建一个闸。

- **批量代付的单次上限（S49）**。需求写「一次最多 1000 笔，超了整批退回」。不用它时，整个文件先读进内存再数，或者付到第 1000 笔停下，后面的悄悄丢了。用了之后，框架边读边数，一超就说清超了哪一项、上限多少，付款排在整批通过之后；业务只写上限和怎么解析。以后再限总字节数，多声明一项，再给出单笔最大字节，启动时就能查 1000 笔装不装得下。

- **供应商按比例分单（S51）**。需求写「甲、乙、丙按 5:3:2 分单，某家暂停接单时由另外两家按原比例接走」。不用它时，代码里写着 `orderNo % 10 < 5`，改一次比例要改代码发版。用了之后，分给谁由框架决定，权重表校验后整张换上，每次记下分给谁、用的哪一版；业务只写各方权重、按什么选、怎么判断能不能接。以后多一家供应商，权重表加一行。

**不适合的场景**

- 只要求「同时最多跑几个」（舱壁）：不用 S26、S27、S25，用 [S48 并发名额](S48-concurrency-permits.md)；它的来源例子页是 [限同时在跑的个数](https://github.com/amwtke/x-shape/blob/master/archs/spring/x13/S48-concurrency-throttle.md)。
- 只有一级、只是限速（每秒多少次）：不需要层级，用 [S47 按键限速](S47-rate-limit.md)（令牌桶是它的算法之一）；S27 也不管速率，只看积压。
- 过载时直接丢掉低优先级请求或降级：S27 的目标是不丢、只调速，丢与降级不属于这个构形。
- 一次请求的现场表决（这次要不要放行）：用 X12 的钩子，S25 管的是长期挂着、反复被读取的数值。
- 合并结果取决于谁先谁后（先到先得）：不属于 S25，它的合并方式必须与顺序无关。

## 你早就见过它

<!-- gen:seen:begin -->
**Linux 内核里**：内存 cgroup 的 `page_counter`、发送队列的停与醒、PM QoS、块层请求标签、netfilter 的限速匹配。详见下面「Linux 内核里」一节。

**业界软件里最常见的几处**（每一行都对照官方文档或官方源码核对过）：

| 软件 | 在哪里 | 怎么对上的 | 变体 |
|---|---|---|---|
| [Node.js 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/nodejs.md) | Node 核心 `writable.write()` 返回 false、`'drain'` 事件 | 缓冲超过 `highWaterMark`，`write()` 返回 false，应等 `'drain'` 再写。 | S27 |
| [Spring](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spring.md) | `Flux.limitRate(highTide, lowTide)` | 先向上游要到 `highTide` 个，消费到 `lowTide` 再补货，上下限之间保持原状。 | S27 |
| [MySQL](https://github.com/amwtke/x-shape/blob/master/shapes/compare/mysql.md) | `innodb_max_dirty_pages_pct_lwm`、`innodb_max_dirty_pages_pct` | 脏页比例到低水位就开始提前刷盘，到高水位（默认 90）则激进刷盘；低水位设 0 关闭提前刷。 | S27 |
| [Elasticsearch](https://github.com/amwtke/x-shape/blob/master/shapes/compare/elasticsearch.md) | `HierarchyCircuitBreakerService`、`ChildMemoryCircuitBreaker`、`indices.breaker.total.limit` | 子熔断器先查自己再查父级 `checkParentLimit`，父级超限就把子级刚记的退回并抛异常。 | S26 |
| [Kafka](https://github.com/amwtke/x-shape/blob/master/shapes/compare/kafka.md) | 客户端配额：user、client-id 及其组合的字节速率限额 | 官方列出 8 级匹配优先级，按键取最具体的一条限额；速率随时间回落、不用归还；超了回一个延时并静音连接，属于延后放行。部分对应：用多个小窗口测速率，不是逐键扣令牌。 | S47 |
| [Redis](https://github.com/amwtke/x-shape/blob/master/shapes/compare/redis.md) | `client-output-buffer-limit <class> <hard> <soft> <seconds>` | 部分对应：两条线，达到硬限立即断开，达到软限并持续满指定秒数才断开，越线后没有放行一说。 | S27 |

<details>
<summary>全部 85 处对照：Spring 10、Spring Boot 6、Redis 8、Kafka 11、MySQL 13、Node.js 8、Python 9、Spark 10、Elasticsearch 10（点开看）</summary>

写着「部分对应」的行，是只对上一部分，差在哪里写在同一格里。出处链接在各软件的对照页。

| 软件 | 在哪里 | 怎么对上的 | 变体 |
|---|---|---|---|
| [Spring](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spring.md) | `Flux.limitRate(highTide, lowTide)` | 先向上游要到 `highTide` 个，消费到 `lowTide` 再补货，上下限之间保持原状。 | S27 |
| [Spring](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spring.md) | Reactive Streams `Subscription.request(n)` | 部分对应：下游要多少上游才发多少，由下游拉动，没有高低两条水位线。 | S27 |
| [Spring](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spring.md) | `ThreadPoolExecutor.CallerRunsPolicy` | 部分对应：队列满了由提交任务的线程自己执行，上游被迫放慢；没有高低水位。 | S27 |
| [Spring](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spring.md) | Spring Cloud Gateway：`RequestRateLimiter`、`RedisRateLimiter` | `KeyResolver` 取键，取不到默认拒绝；Redis 里一段 Lua 脚本按流逝时间给每个键补令牌、够才扣，不够回 429。部分对应：Redis 出错时放行。 | S47 |
| [Spring](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spring.md) | `@ConcurrencyLimit`、`ConcurrencyThrottleSupport` | 进方法前在锁里比较并加一，满了按配置阻塞、限时等或拒绝，出来时在收尾里减一并叫醒一个。部分对应：默认一直阻塞等，排队没有长度上限。 | S48 |
| [Spring](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spring.md) | Spring Security：`ConcurrentSessionControlAuthenticationStrategy` | 按账号给名额数（默认 1），满了按配置拒绝新登录或让最久没用的会话过期，会话销毁时从登记表移除。部分对应：查数和登记是两步，也没有排队等待。 | S48 |
| [Spring](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spring.md) | SpEL：`maxOperations`、`maximumExpressionLength` | 解析前先查表达式长度，解释执行时每次求值单独数操作步数，到上限就抛异常、整次作废；两个上限都默认 10000，且必须是正数。 | S49 |
| [Spring](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spring.md) | 编解码器的 `maxInMemorySize`、`DataBufferLimitException` | 解码时需要把数据攒在内存里的，边收边累计字节数，超过上限（默认 256 KB）就抛异常，不截断。部分对应：设为负数即不限。 | S49 |
| [Spring](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spring.md) | Spring Cloud Gateway：`Weight` 路由断言、`WeightCalculatorWebFilter` | 同组路由各给一个整数权重，新增或改权重时归一化并重算区间表、整体换上；每个请求抽一个随机数，落在哪段走哪条路由。部分对应：默认随机，不按键粘住。 | S51 |
| [Spring](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spring.md) | Spring Cloud LoadBalancer：`WeightedServiceInstanceListSupplier` | 从实例元数据读 `weight`，按最大公约数约简后生成加权轮转的实例序列。部分对应：没写、写 0 或负数都按 1 处理，没法用 0 表示暂不分给它。 | S51 |
| [Spring Boot](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spring-boot.md) | `StatusAggregator`、`management.endpoint.health.status.order` | 多个 HealthIndicator 各报状态，默认按 DOWN、OUT_OF_SERVICE、UP、UNKNOWN 取最靠前的。 | S25 |
| [Spring Boot](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spring-boot.md) | `server.tomcat.threads.max`、`max-connections`、`accept-count` | 部分对应：同时的连接（缺省 8192）和工作线程（200）有上限，满了排队（队长 100）；占与还由 Tomcat 做，这些属性里没有排队时限；开虚拟线程后 threads.max 不起作用。 | S48 |
| [Spring Boot](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spring-boot.md) | `spring.task.execution.simple.concurrency-limit`、`reject-tasks-when-limit-reached` | 部分对应：给自动配置的 `SimpleAsyncTaskExecutor`（如开虚拟线程时）设并发上限，缺省不设；满了缺省让提交方等，可改成当场拒。属性里没有等待时限；占与还在 Framework。 | S48 |
| [Spring Boot](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spring-boot.md) | `spring.servlet.multipart.max-file-size`、`max-request-size` | 部分对应：上传单个文件和整个请求的大小各有一个数，缺省 1MB、10MB，设 -1 可不限（与卡「没有不限」不同）。Boot 只把值交给 Servlet 容器，计数和拒绝由容器做。 | S49 |
| [Spring Boot](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spring-boot.md) | `server.max-http-request-header-size` | 部分对应：请求头大小一处声明，缺省 8KB，Boot 交给内嵌服务器，计数和拒绝在服务器里。算法随服务器不同：Netty 按单个头算，Tomcat 按请求行加全部头的总和算。 | S49 |
| [Spring Boot](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spring-boot.md) | `server.tomcat.max-http-form-post-size`、`max-part-count`、`max-parameter-count` | 部分对应：表单体大小（缺省 2MB）、multipart 段数（50）、参数个数（1000）各有上限，段数超了拒绝请求。计数在 Tomcat 里，Boot 只传值；段数、参数个数设负数表示不限。 | S49 |
| [Redis](https://github.com/amwtke/x-shape/blob/master/shapes/compare/redis.md) | `client-output-buffer-limit <class> <hard> <soft> <seconds>` | 部分对应：两条线，达到硬限立即断开，达到软限并持续满指定秒数才断开，越线后没有放行一说。 | S27 |
| [Redis](https://github.com/amwtke/x-shape/blob/master/shapes/compare/redis.md) | `maxmemory`、`maxmemory-clients`（7.0 起） | 部分对应：整体额度之下再给全部客户端连接划一块，超限先断开占内存最多的连接。 | S26 |
| [Redis](https://github.com/amwtke/x-shape/blob/master/shapes/compare/redis.md) | `INCREX` 带 `UBOUND`、`EX`、`ENX`（8.8 起） | 部分对应：一条命令里比上限并加一，超了不加、回实际增量 0，到期后计数重来；是固定窗口，上限和时长由客户端每次带上，超了怎么回自己写。 | S47 |
| [Redis](https://github.com/amwtke/x-shape/blob/master/shapes/compare/redis.md) | `maxclients` | 同时连接数定一个上限（默认 10000，集群总线连接也算在内），新连接来时先比较，满了回错误并关掉，不排队；断开即空出。 | S48 |
| [Redis](https://github.com/amwtke/x-shape/blob/master/shapes/compare/redis.md) | Sentinel 的 `parallel-syncs` | 部分对应：故障切换后同时改挂新主的副本最多 N 个，做完才轮到下一个；发出指令久无进展的按做完算、让出名额，整个切换超时后不再守这个数。 | S48 |
| [Redis](https://github.com/amwtke/x-shape/blob/master/shapes/compare/redis.md) | `proto-max-bulk-len` | 请求里单个字符串有长度上限（默认 512MB），读到对方声明的长度就先比较，超了回协议错误并关连接，命令不执行；主从复制链路不查。 | S49 |
| [Redis](https://github.com/amwtke/x-shape/blob/master/shapes/compare/redis.md) | `client-query-buffer-limit` | 部分对应：单个连接缓冲的请求连 `MULTI` 排队参数有上限（默认 1GB，未认证 1MB），边收边比，超了断开、没执行的作废；只记日志和计数，不回错误。 | S49 |
| [Redis](https://github.com/amwtke/x-shape/blob/master/shapes/compare/redis.md) | `redis-cli --cluster rebalance --cluster-weight` | 部分对应：给主节点定权重，按比例算出各自应得的哈希槽数再搬迁，权重 0 表示搬空；是手动跑一次的运维工具，不是按请求分配。 | S51 |
| [Kafka](https://github.com/amwtke/x-shape/blob/master/shapes/compare/kafka.md) | 生产者 `buffer.memory` 与 `max.block.ms` | 部分对应：缓冲区满时 send() 阻塞，最多等 max.block.ms，超时抛异常；没有高低两条水位。 | S27 |
| [Kafka](https://github.com/amwtke/x-shape/blob/master/shapes/compare/kafka.md) | `StreamTask.addRecords()` 里对 `mainConsumer.pause()` 的调用 | 部分对应：某分区缓冲记录超过上限就暂停拉取，降到上限以内再恢复；只有一条线。 | S27 |
| [Kafka](https://github.com/amwtke/x-shape/blob/master/shapes/compare/kafka.md) | 客户端配额：user、client-id 及其组合的字节速率限额 | 官方列出 8 级匹配优先级，按键取最具体的一条限额；速率随时间回落、不用归还；超了回一个延时并静音连接，属于延后放行。部分对应：用多个小窗口测速率，不是逐键扣令牌。 | S47 |
| [Kafka](https://github.com/amwtke/x-shape/blob/master/shapes/compare/kafka.md) | 动态配额 `controller_mutation_rate` | 按 user、client-id 限每秒建删的分区数，用令牌桶补额度；新版本请求超额直接回 THROTTLING_QUOTA_EXCEEDED。部分对应：旧版本请求只延时。 | S47 |
| [Kafka](https://github.com/amwtke/x-shape/blob/master/shapes/compare/kafka.md) | 按 IP 的 `connection_creation_rate` 配额 | 以来源 IP 为键限每秒新建连接数，超了不接纳这个连接，延时后关闭。部分对应：用窗口测速率，不是逐键补充的令牌桶。 | S47 |
| [Kafka](https://github.com/amwtke/x-shape/blob/master/shapes/compare/kafka.md) | broker 的 `max.connections`、`max.connections.per.ip` | 新连接先占名额，关闭时归还并唤醒等待者。全局或监听器满了，接收线程停下等空位；单 IP 超了当场关掉。部分对应：等待没有时限。 | S48 |
| [Kafka](https://github.com/amwtke/x-shape/blob/master/shapes/compare/kafka.md) | 客户端的 `max.in.flight.requests.per.connection` | 每条连接最多这么多个未应答请求，满了就先不往这个节点发，收到应答才空出名额；数据留在客户端缓冲里等。 | S48 |
| [Kafka](https://github.com/amwtke/x-shape/blob/master/shapes/compare/kafka.md) | `socket.request.max.bytes`：`NetworkReceive` | 先读 4 字节的声明长度，超过上限当场抛错，此时还没分配缓冲区。部分对应：错误直接断连接，不回带上限说明的响应。 | S49 |
| [Kafka](https://github.com/amwtke/x-shape/blob/master/shapes/compare/kafka.md) | `message.max.bytes` 与主题级 `max.message.bytes` | 追加日志前逐批量压缩后的大小，超了抛 RecordTooLargeException，这次追加整个不写；broker 给缺省，主题可用 `max.message.bytes` 单独改。 | S49 |
| [Kafka](https://github.com/amwtke/x-shape/blob/master/shapes/compare/kafka.md) | 生产者 `max.request.size`：`ensureValidRecordSize()` | `send()` 时先按序列化后大小的估计上界检查单条记录，超了报 RecordTooLargeException，不进缓冲区；同一上限还限制一个请求装多少批。 | S49 |
| [Kafka](https://github.com/amwtke/x-shape/blob/master/shapes/compare/kafka.md) | Streams 经典协议下缺省的任务分配器：`HighAvailabilityTaskAssignor` | 每个消费线程给所在实例的容量加一，按「任务数除以容量」分给负担最轻的实例、再挪动摊平。部分对应：权重就是各实例的线程数；有状态任务还要看状态副本在哪。 | S51 |
| [MySQL](https://github.com/amwtke/x-shape/blob/master/shapes/compare/mysql.md) | `innodb_max_dirty_pages_pct_lwm`、`innodb_max_dirty_pages_pct` | 脏页比例到低水位就开始提前刷盘，到高水位（默认 90）则激进刷盘；低水位设 0 关闭提前刷。 | S27 |
| [MySQL](https://github.com/amwtke/x-shape/blob/master/shapes/compare/mysql.md) | `innodb_max_purge_lag`、`innodb_max_purge_lag_delay` | 部分对应：purge 滞后超过阈值就给 INSERT、UPDATE、DELETE 加延时，延时有上限。 | S27 |
| [MySQL](https://github.com/amwtke/x-shape/blob/master/shapes/compare/mysql.md) | `group_replication_flow_control_mode` 等三个变量 | 部分对应：认证队列或应用队列超过阈值（默认 25000）就触发流控，默认模式 QUOTA，只有一条线。 | S27 |
| [MySQL](https://github.com/amwtke/x-shape/blob/master/shapes/compare/mysql.md) | `innodb_lru_scan_depth`、`buf_LRU_get_free_block()` | 部分对应：page cleaner 每秒沿 LRU 尾部刷脏腾空闲页；不够用时用户线程自己淘汰或刷一页，仍不行就睡眠重试。 | S27 |
| [MySQL](https://github.com/amwtke/x-shape/blob/master/shapes/compare/mysql.md) | `innodb_adaptive_flushing_lwm` | 部分对应：redo 日志用量越过这个低水位就启用自适应刷脏，按 redo 生成速度调节刷盘，免得日志写满。 | S27 |
| [MySQL](https://github.com/amwtke/x-shape/blob/master/shapes/compare/mysql.md) | `max_connections`、`MAX_USER_CONNECTIONS` | 新连接先占全局名额（多留一个给管理员），再查账户的同时连接数；满了当场拒、不排队，断开时归还。 | S48 |
| [MySQL](https://github.com/amwtke/x-shape/blob/master/shapes/compare/mysql.md) | `connection_memory_limit`、`global_connection_memory_limit` | 部分对应：单连接一层、合计一层，超限分别报 ER_CONN_LIMIT、ER_GLOBAL_CONN_LIMIT 并拒绝查询；合计要先开 `global_connection_memory_tracking`。 | S26 |
| [MySQL](https://github.com/amwtke/x-shape/blob/master/shapes/compare/mysql.md) | `tmp_table_size`、`max_heap_table_size` | 部分对应：仅内存引擎用 MEMORY 时取两者较小值；默认的 TempTable 引擎只看 tmp_table_size。 | S25 |
| [MySQL](https://github.com/amwtke/x-shape/blob/master/shapes/compare/mysql.md) | `MAX_QUERIES_PER_HOUR`、`MAX_UPDATES_PER_HOUR`、`MAX_CONNECTIONS_PER_HOUR` | 以账户为键记每小时的语句、更新、连接次数，在同一把锁里计数和判断，超了报 `ER_USER_LIMIT_REACHED`，不用归还。部分对应：固定一小时清零，不是逐渐补回，也不告诉还要等多久。 | S47 |
| [MySQL](https://github.com/amwtke/x-shape/blob/master/shapes/compare/mysql.md) | `innodb_thread_concurrency` | 同时在 InnoDB 里执行的线程数到上限后，新来的睡一小会儿再试，占上了才进，出来时归还。部分对应：默认 0 是不限，等待没有时间和队长上限。 | S48 |
| [MySQL](https://github.com/amwtke/x-shape/blob/master/shapes/compare/mysql.md) | `cte_max_recursion_depth` | 递归公用表表达式每开始新一轮迭代就加一，超过上限（默认 1000）报 `ER_CTE_MAX_RECURSION_DEPTH`，整条语句终止，不返回截断结果。 | S49 |
| [MySQL](https://github.com/amwtke/x-shape/blob/master/shapes/compare/mysql.md) | `max_allowed_packet` | 一条语句或一行数据组成的通信包超过上限，接收方报 `ER_NET_PACKET_TOO_LARGE` 并关闭连接，不截断了接着做；服务器默认 64MB。 | S49 |
| [MySQL](https://github.com/amwtke/x-shape/blob/master/shapes/compare/mysql.md) | `mysql_real_connect_dns_srv()`（`--dns-srv-name`） | 客户端库取回 SRV 记录，在优先级数值最小的一组里按权重随机挑一台来连，连不上就从剩下的再挑。部分对应：权重由 DNS 管理员给，只决定每次建连接连到哪台。 | S51 |
| [Node.js 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/nodejs.md) | Node 核心 `writable.write()` 返回 false、`'drain'` 事件 | 缓冲超过 `highWaterMark`，`write()` 返回 false，应等 `'drain'` 再写。 | S27 |
| [Node.js 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/nodejs.md) | `new http.Agent({ maxSockets, maxTotalSockets })` | 每个来源和全部合计限住同时打开的连接数（默认不限），满了请求排队，有连接腾出来再发。部分对应：队列没有长度和等待时限。 | S48 |
| [Node.js 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/nodejs.md) | `express-rate-limit` 的 `rateLimit({ windowMs, limit, keyGenerator })` | 按键（默认来源 IP）在时间窗里计数，超过 `limit` 回 429，窗口过了重新数，过期记录自动丢掉。部分对应：固定窗口，边界两侧能放过两份；缺省记在单进程内存里。 | S47 |
| [Node.js 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/nodejs.md) | `p-limit` 的 `pLimit(concurrency)` | 同一时刻最多跑 N 个函数，其余排队；不管成败，做完就把名额让给下一个。部分对应：队列没有长度上限，也不能限时等。 | S48 |
| [Node.js 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/nodejs.md) | Node 核心 `server.maxConnections`、`'drop'` 事件 | 同时连接数到了上限，新连接当场关掉并触发 `'drop'`，连接关闭后名额自然空出。部分对应：只能拒，不能排队；cluster 模式缺省转给别的进程。 | S48 |
| [Node.js 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/nodejs.md) | Node 核心 `--max-http-header-size`、`maxHeaderSize` 选项 | 请求头超过定死的字节数（默认 16 KiB）就解析失败，整条请求不进处理函数，服务端默认回 431。 | S49 |
| [Node.js 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/nodejs.md) | Express、body-parser 的 `express.json({ limit })`（底层 `raw-body`） | 先按声明的长度查一次，再边收边累加，超过 `limit`（默认 100kb）就回 413 并带上限值，请求体整个不交给业务。 | S49 |
| [Node.js 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/nodejs.md) | Node 核心 `zlib` 的 `maxOutputLength` 选项 | 一次性解压时边出边累加输出字节，超过上限就丢掉已有结果、抛 `ERR_BUFFER_TOO_LARGE`。部分对应：流式用法只限单块，不限总量。 | S49 |
| [Python 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/python.md) | asyncio `set_write_buffer_limits()`、`pause_writing()`、`resume_writing()` | 缓冲升到 high 调 `pause_writing()`，降到 low 才调 `resume_writing()`。 | S27 |
| [Python 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/python.md) | aiohttp `TCPConnector(limit=…, limit_per_host=…)` | 新建连接前先占名额，总数和单端点两道都要过；满了排队，连接释放或建连失败就归还并叫醒等的人。部分对应：队列长度没有上限，等多久靠请求超时。 | S48 |
| [Python 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/python.md) | DRF 的 `throttle_classes` | 多个限流器逐个检查，被限的各给出 `wait()`，框架取其中最大的作为等待时间。 | S25 |
| [Python 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/python.md) | 标准库 `asyncio.Semaphore`、`BoundedSemaphore` | 进 `async with` 占一个名额，没有就排队等，出块时归还（异常也还）并叫醒下一个；`BoundedSemaphore` 多还会抛 `ValueError`。部分对应：拒绝和限时要自己加，队列无上限。 | S48 |
| [Python 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/python.md) | urllib3 连接池的 `maxsize`、`block=True`、`pool_timeout` | 开了 `block=True`，每个连接池（按主机）最多 `maxsize` 条连接同时在用，没空的就等，超过 `pool_timeout` 抛 `EmptyPoolError`。部分对应：`block` 缺省关，关着不限并发；`pool_timeout` 缺省一直等。 | S48 |
| [Python 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/python.md) | DRF 的 `UserRateThrottle`、`AnonRateThrottle`、`ScopedRateThrottle` | 按用户或来源地址取键，缓存里记每个键这段时间内的请求时刻，超了拒绝并带 `Retry-After`。部分对应：`get_cache_key()` 返回 `None` 就放行，判断和记账不是一步，官方说并发高时会多放几个。 | S47 |
| [Python 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/python.md) | Celery 任务的 `rate_limit` | 设了限速的任务类型在每个 worker 里有一个令牌桶，额度随时间补，不够就按预计时间延后再放行，不用归还。部分对应：键只能是任务类型，限额按单个 worker 算，不是全局。 | S47 |
| [Python 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/python.md) | Django 的 `DATA_UPLOAD_MAX_MEMORY_SIZE`、`DATA_UPLOAD_MAX_NUMBER_FIELDS` | 请求体大小（不含上传文件）和参数个数的上限在设置里声明、有缺省；先按声明的长度查，解析中再数，超了抛异常并指明是哪项设置。部分对应：设 `None` 可关掉检查。 | S49 |
| [Python 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/python.md) | CPython 的整数与字符串互转位数上限（`sys.set_int_max_str_digits()`） | 解释器级的一个上限，缺省 4300 位，在十进制等非 2 的幂进制互转处检查，超了抛 `ValueError`，这次转换整个作废，报错带上限值。部分对应：设 0 可以关掉。 | S49 |
| [Spark](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spark.md) | `TaskMemoryManager`、`UnifiedMemoryManager`、`ExecutionMemoryPool` | 任务向池申请执行内存，池按任务记账，可能阻塞等待，申请不到的量要溢写。 | S26 |
| [Spark](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spark.md) | FAIR 调度池的 `weight`、`minShare`、`FairSchedulingAlgorithm` | 部分对应：没到 `minShare` 的池优先，其余按「在跑任务数 ÷ `weight`」从小到大分任务槽；配置文件里权重不是整数就用缺省值 1。 | S51 |
| [Spark](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spark.md) | `spark.streaming.backpressure.enabled` | 部分对应：按当前批的调度延迟和处理时间动态调低接收速率，只收系统处理得过来的量。 | S27 |
| [Spark](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spark.md) | `spark.dynamicAllocation.schedulerBacklogTimeout`、`executorIdleTimeout` | 部分对应：待办任务积压持续一段时间才加 executor，空闲持续一段时间才减。 | S27 |
| [Spark](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spark.md) | `spark.streaming.receiver.maxRate`、receiver 的 `RateLimiter.waitToPush()` | 部分对应：超过每秒条数就阻塞等额度补回；一个 receiver 一份、不按键分，默认不限；整批 `store` 不经过它，可靠 receiver 要自己控速。 | S47 |
| [Spark](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spark.md) | `spark.reducer.maxReqsInFlight`、`maxBlocksInFlightPerAddress`、`ShuffleBlockFetcherIterator` | 部分对应：在途取数请求数、单个地址在途块数有上限，超了先不发、排队，结果回来减计数再发下一批；排队没有时限，两项默认等于不限。 | S48 |
| [Spark](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spark.md) | `CoarseGrainedSchedulerBackend` 的 `freeCores` | 部分对应：发任务前扣掉执行器的空闲核数和指定资源，任务结束（成败都算）由状态回报加回并接着派活；没空位的任务一直等，没有时限。 | S48 |
| [Spark](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spark.md) | `spark.driver.maxResultSize` | 部分对应：一个 action 的各任务结果大小边到边累加，超过上限就中止作业并报出实际值和上限；设 0 表示不限，和卡里的要求不同。 | S49 |
| [Spark](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spark.md) | `spark.sql.cteRecursionLevelLimit`、`cteRecursionRowLimit`、`UnionLoopExec` | 部分对应：递归 CTE 每轮数层数和行数，超限就抛错、整条查询失败；两项是内部配置，设 -1 表示不限，查询自带 LIMIT 时行数到了是正常停下。 | S49 |
| [Spark](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spark.md) | `spark.rpc.message.maxSize` 对任务序列化大小的检查 | 发任务前查序列化后的大小，超过上限就不发，中止这个任务集，错误里写明实际字节数、上限和配置名。 | S49 |
| [Elasticsearch](https://github.com/amwtke/x-shape/blob/master/shapes/compare/elasticsearch.md) | `HierarchyCircuitBreakerService`、`ChildMemoryCircuitBreaker`、`indices.breaker.total.limit` | 子熔断器先查自己再查父级 `checkParentLimit`，父级超限就把子级刚记的退回并抛异常。 | S26 |
| [Elasticsearch](https://github.com/amwtke/x-shape/blob/master/shapes/compare/elasticsearch.md) | `indexing_pressure.memory.limit` | 部分对应：在途写入的字节数分协调、主分片、副本三个阶段记账，超过上限就拒绝新写入。 | S26 |
| [Elasticsearch](https://github.com/amwtke/x-shape/blob/master/shapes/compare/elasticsearch.md) | `flood_stage` 水位与 `index.blocks.read_only_allow_delete` | 部分对应：只读块要等磁盘用量降到 high 水位以下才自动解除，避免来回切换。 | S27 |
| [Elasticsearch](https://github.com/amwtke/x-shape/blob/master/shapes/compare/elasticsearch.md) | 固定大小线程池（`search`、`write` 等）的 `size` 与 `queue_size`、`EsRejectedExecutionException` | 部分对应：同时执行的个数等于线程数，占满了进有上限的队列，队列也满就当场拒绝（429）；做完线程自动接下一个。排队的时间没有上限，个别内部任务可强制入队。 | S48 |
| [Elasticsearch](https://github.com/amwtke/x-shape/blob/master/shapes/compare/elasticsearch.md) | `index.routing.allocation.total_shards_per_node`、`cluster.routing.allocation.total_shards_per_node` | 索引级和集群级两个上限同时生效，分配时两个都要满足。 | S25 |
| [Elasticsearch](https://github.com/amwtke/x-shape/blob/master/shapes/compare/elasticsearch.md) | 脚本编译限速 `script.max_compilations_rate`（`ScriptCache.checkCompilationLimit`） | 部分对应：编译新脚本先过令牌桶，按流逝时间补额度、不超过容量，不够就抛熔断异常并计数，不归还。差别：缺省整个节点共用一个桶（150 次每 5 分钟），不按调用方分键。 | S47 |
| [Elasticsearch](https://github.com/amwtke/x-shape/blob/master/shapes/compare/elasticsearch.md) | `search.max_open_scroll_context` | 每个节点同时打开的 scroll 上下文有个数上限（默认 500）：打开时先加一再判断，超了当场拒绝，不排队；上下文关闭时减一归还。 | S48 |
| [Elasticsearch](https://github.com/amwtke/x-shape/blob/master/shapes/compare/elasticsearch.md) | `cluster.routing.allocation.node_concurrent_recoveries`（`ThrottlingAllocationDecider`） | 部分对应：节点间的分片恢复，每个节点同时进、出各默认最多 2 个，满了返回 THROTTLE 先不分配，以后重新分配时再看；名额是从分片状态里数出来的，没有显式的占和还。 | S48 |
| [Elasticsearch](https://github.com/amwtke/x-shape/blob/master/shapes/compare/elasticsearch.md) | `search.max_buckets`（`MultiBucketConsumer`） | 归并和生成聚合结果时逐个累加桶数，超过默认 65536 就抛专门的异常，写明上限和设置名，请求报错；每个计数器从零数起。 | S49 |
| [Elasticsearch](https://github.com/amwtke/x-shape/blob/master/shapes/compare/elasticsearch.md) | `index.mapping.array_objects.limit`（9.5 起） | 解析一篇文档时逐个数数组里的对象，各层和拆开的数组共用一个计数器，超过默认 50000 立即报解析错误，这篇文档整篇不写入。 | S49 |

</details>
<!-- gen:seen:end -->

## 用起来是什么样

### 框架管什么

- 记账、退回、归还的流程都在框架里。（S26）每次申请从最底层一路记到最上层，任何一层超限就整笔拒绝，已经记上的各层由框架退回；归还时沿原路减回。
- （S26）拒绝时框架会告诉调用方是哪一层的额度用完，业务代码不用自己去查。
- （S26）超过预警线但没超上限的申请照常成功，框架只把超出的部分记下来，到请求结束的固定位置再交给业务的处置回调。
- （S27）什么时候让上游停、什么时候放，由框架拿「积压量」和两条水位线比较后决定。停的线和放的线不是同一条，两线之间保持原状，避免一停一放来回抖。
- （S27）被停的上游由消费方做完一批后唤醒，上游自己不轮询；等待有时间上限，到了就走拒绝路径。
- （S25）各方提的要求由框架保存，按事先声明的规则合成一个生效值，只有生效值变了才通知使用者；要求被撤掉，框架自动重算。
- （S47）同一个键的「补额度、判断、扣掉」是一步，被拒的不扣，放行的不归还；取不到键缺省拒绝。
- （S48）占到名额才做事，做完、失败、超时、取消每条出口都归还恰好一次；占着名额超过占用时限只算发现问题（缺省告警），活没真结束不另放名额。
- （S49）每次操作一个新计数器，边做边数，一超整次作废；写库、调外部排在全部通过之后。
- （S51）分给谁由框架按权重表选，调用方指定不了；权重一变整张换上，选不出任何一方时给明确结果。

### 你写什么

- （S26）额度树的定义：每个节点写一行「名字、上级、上限、预警线」，写在 `QuotaTree.builder` 里，三层结构大约十行。
- （S26）调低额度时的规定：低于现有用量时拒绝还是放行，必须写明，一行。
- （S26）可选的两个回调：超限时先清理再试（例如释放过期预占），超预警线时通知或降速，各几行。
- （S27）水位线和「当前余量」怎么算：三个数字加一个返回最新余量的函数；再加一个后台消费者，说明它干到哪条线停，几行到十几行。
- （S27）上游被放慢的方式（停、睡眠等待、按比例放慢）和等待上限，用枚举选一个，一行。
- （S25）每个被多方限制的量写一份定义：用哪种合并方式（取最小、取最大、求和）、没人设限时的值；各方登记要求时带上来源说明，写在各自的业务代码里。
- （S47）取键函数和一张限额表（每类容量多少、多久补一个），超了是拒还是延后；状态在共享存储时还要写故障时放不放行。
- （S48）名额数、按什么分组、占不到怎么办（拒，或限时加限排队人数地等），以及被保护的那件事。
- （S49）每个量一个有名字的上限（笔数、层数、步数、字节），在解析或递归里经引擎给的计数器计数。
- （S51）各方和权重、按什么选（轮转、按键、按用量）、可用性判断，各一两行。

### 写错了谁来拦

| 写错的情况 | 谁来拦 | 内核里的做法 |
|---|---|---|
| 申请额度的返回值没检查就直接用资源 | 只能靠评审 | 内核里也只靠约定：`mm/hugetlb.c:2973-2975` 的 `out_uncharge_cgroup_reservation` 靠调用方自己检查返回值再跳转 |
| 记账和归还的数量对不上，归还多了 | 运行时检查 | `mm/page_counter.c:58-62` 的 `page_counter_cancel` 发现用量变成负数就用 `WARN_ONCE` 报警并把值夹到 0 |
| 拒绝时不说是哪一层超限 | 编译器 | `mm/page_counter.c:118-120` 的 `page_counter_try_charge` 把失败节点 `fail` 做成签名里的出参，调用方必须接 |
| 水位线或停线、恢复线定得乱序 | 启动时校验 | `mm/page_alloc.c:6485-6486` 的 `_watermark[WMARK_LOW]` 由最低水位加间隔推出，不接受乱序输入；`mm/page-writeback.c:402-403` 的 `bg_thresh` 过大时直接改成上限的一半 |
| 停下上游后没有再检查一次，期间消费方已经做完，上游再也醒不来 | 只能靠评审 | `include/net/netdev_queues.h:217` 的 `netif_txq_try_stop` 把停后复查做成宏，但很多驱动手写停队列，如 `drivers/net/ethernet/ethoc.c:919` 的 `netif_stop_queue` 就没有复查 |
| 同一个请求方重复登记，或改、撤没登记过的请求 | 运行时检查 | `kernel/power/qos.c:274-277` 的 `cpu_latency_qos_request_active` 为真时 `WARN` 并直接返回 |
| 业务代码绕过框架直接设置生效值 | 只能靠评审 | 内核里也只靠约定：`kernel/power/qos.c:607-610` 的 `freq_qos_apply` 只在注释里写明驱动不应直接调用 |
| （S47）先查余量、后记一笔，分成了两步 | 只能靠评审 | 内核里靠锁：`net/netfilter/nft_limit.c:37` 的 `spin_lock_bh` 把补、判、扣罩在一起。业务侧用存储的一次原子操作，并写并发测试 |
| （S47）限额配成 0 或大到溢出 | 启动时校验 | `net/netfilter/xt_limit.c:111-115` 对 `r->burst == 0` 和溢出返回 `-ERANGE`，规则装不上 |
| （S48）没占到名额也走了归还，或占到后某条出口漏还 | 只能靠评审 | 内核里只靠约定：`drivers/usb/usb-skeleton.c:381` 占失败 `goto exit`，越过归还。业务侧框架只给 `run(job, work)`，不给单独的归还 |
| （S48）名额数配成 0 | 启动时校验 | `block/blk-mq.c:4851-4852` 查到 `set->queue_depth` 为 0 返回 `-EINVAL` |
| （S49）新写的递归入口忘了计数 | 只能靠评审 | `net/netfilter/nf_tables_api.c:4121-4122` 只用注释要求递归调 `nft_chain_validate` 的一方增加 `ctx->level`。业务侧不让扩展点绕过引擎自己递归 |
| （S51）权重写成负数 | 运行时检查 | `net/netfilter/ipvs/ip_vs_ctl.c:1133` 的 `udest->weight < 0` 返回 `-ERANGE`；业务侧在启动和改表时校验 |
| （S51）一方都选不出来时悄悄给默认方 | 只能靠评审 | IPVS 返回空并记 `no destination available`，见 `net/netfilter/ipvs/ip_vs_wrr.c:223-233`。业务侧要抛出或返回可识别的结果，并测全部不可用 |

表里前三种「谁来拦」（编译器、启动时校验、运行时检查）的行，落地成业务框架时应当做成 `build()` 时的检查或者测试。S47、S48、S51 另要补并发抢同一个额度、让任务出错后名额不泄漏、各方实际占比这几类测试。

## 变体：怎么选

<!-- gen:variants:begin -->
先回答这个问题：**限的是什么：逐层记账的用量、积压的水位、单位时间的次数、同时在做的个数、单次操作的大小，还是几方之间的比例？上限由几方共同定的，另看 S25。**

| 变体 | 什么时候用它 | 它规定了什么 | 详细 |
|---|---|---|---|
| **S26 层级配额记账** | 额度怎么分：用量逐层记到顶，任何一层超了就拒，用完要归还。 | 额度按层级划分。每用一笔，从自己一路记到最上层，任何一层超限就整笔拒绝并把已记的退回；归还时原路减回。 | [规格卡](S26-hierarchical-charge.md) · [源码走读](https://github.com/amwtke/x-shape/blob/master/shapes/examples/S26-hierarchical-charge.md) |
| **S27 双水位背压** | 满了怎么停：高水位停，低水位放。 | 积压超过高水位就让上游停，降到低水位才放行；两条线之间保持原状，避免一停一放来回抖。 | [规格卡](S27-watermark-backpressure.md) · [源码走读](https://github.com/amwtke/x-shape/blob/master/shapes/examples/S27-watermark-backpressure.md) |
| **S47 按键限速** | 单位时间最多几次：每个键一份额度，随时间自己补回来，不用归还。 | 同一个键（用户、合作方、接口、来源地址）单位时间里最多放过多少次：每个键一份额度，随时间自己补回来；「够不够」和「扣掉」是一步，不够就拒或让它等，用了不用归还。 | [规格卡](S47-rate-limit.md) · [源码走读](https://github.com/amwtke/x-shape/blob/master/shapes/examples/S47-rate-limit.md) |
| **S48 并发名额** | 同时最多几个在做：进来先占一个名额，做完一定归还，占不到就有限地等或拒。 | 同一时刻最多 N 个在做：进来先占一个名额，占不到就有限地等或当场拒，做完（不管成败）一定归还；N 等于 1 就是「同一时刻只许一个」。 | [规格卡](S48-concurrency-permits.md) · [源码走读](https://github.com/amwtke/x-shape/blob/master/shapes/examples/S48-concurrency-permits.md) |
| **S49 硬上限** | 单次操作最多多大、多深、多少步：边做边数，一超整次作废。 | 单次操作能有多大、多深、走多少步，事先定死一个数：边做边数，一超就整次作废并说清超了哪一项，不截断了接着做。 | [规格卡](S49-hard-cap.md) · [源码走读](https://github.com/amwtke/x-shape/blob/master/shapes/examples/S49-hard-cap.md) |
| **S51 按权重分配** | 几方按比例分：每方一个权重，框架决定这一份给谁，不拒绝谁。 | 几方各带一个权重，框架按比例把请求或资源分给它们。 | [规格卡](S51-weighted-share.md) · [源码走读](https://github.com/amwtke/x-shape/blob/master/shapes/examples/S51-weighted-share.md) |
| **S25 约束聚合** | 上限由谁定：多方各提要求，取最严的。 | 多方对同一个参数各提要求，框架取最严的作为生效值。谁提的要求谁负责撤，撤了框架自动重算。 | [规格卡](S25-constraint-aggregation.md) · [源码走读](https://github.com/amwtke/x-shape/blob/master/shapes/examples/S25-constraint-aggregation.md) |
<!-- gen:variants:end -->

**限同时在跑的个数（舱壁）用 [S48 并发名额](S48-concurrency-permits.md)。** 来源例子页 [限同时在跑的个数](https://github.com/amwtke/x-shape/blob/master/archs/spring/x13/S48-concurrency-throttle.md) 还分了「短调用等一会儿或当场拒」和「长任务受理后排队」两种，可以对照着看。

## Linux 内核里

资源有限是内核的日常：内存、进程数、发送队列、输入缓冲都有上限，这个构形在内核里几乎处处可见。以 S26 为例，内存、大页、进程数、设备内存和用户命名空间五类都按层级记账，仅 `inc_ucount` 就有 12 处调用；网络发送队列的停与放有 18 个驱动文件用统一的宏，另有 395 个手写停队列（卡内重跑计数）。

| 变体 | 内核里的哪一块 | 框架是谁 | 接进来的各家要写什么 |
|---|---|---|---|
| S26 | 内存 cgroup | 计数器引擎，从下往上逐级记账，超限就退回，见 `mm/page_counter.c:118` 的 `page_counter_try_charge` | 每个节点交出父节点和各级上限，申请时只调一次 `try_charge` |
| S26 | 用户命名空间、进程数 | 各自手写同一套「逐级加、超限退回」，见 `kernel/ucount.c:214` 的 `inc_ucount` 和 `kernel/cgroup/pids.c:166` 的 `pids_try_charge` | 每个命名空间或控制组给出自己的上限 |
| S27 | 网络发送队列 | 头文件里的宏决定何时停队列、停后复查、完成后唤醒，见 `include/net/netdev_queues.h:217` 的 `netif_txq_try_stop` | 网卡驱动写余量表达式和停线、恢复线两个数字，如 `drivers/net/ethernet/xilinx/xilinx_axienet_main.c:969` 的 `netif_txq_maybe_stop` |
| S27 | 内存分配与回收 | 余量跌破低水位就唤醒后台回收线程，它干到高水位才睡，见 `mm/vmscan.c:6756` 的 `pgdat_balanced` | 管理员只调水位参数，不写回调 |
| S27 | 终端输入缓冲 | 余量小于一个阈值就让对端暂停发送，积压降下来才放，见 `drivers/tty/n_tty.c:66` 的 `TTY_THRESHOLD_THROTTLE` | 线路规程里两个常量，各 128 |
| S25 | 电源管理的延迟要求 | 引擎保存所有请求，取最小值作为生效值，变了才通知，见 `kernel/power/qos.c:98` 的 `pm_qos_update_target` | 各驱动用 `cpu_latency_qos_add_request` 登记自己的要求，撤时撤掉自己的 |
| S25 | 稳压器电压 | 汇总各使用方的电压下限和上限取交集，交集为空就报错，见 `drivers/regulator/core.c:474` 的 `regulator_check_consumers` | 每个使用方设置自己需要的电压区间 |

后加的四个变体按「同一代码库只算一家」数，逐家位置见各规格卡第 4 节：

- **S47**，4 家（网络里的 netfilter、ICMP、流量整形合一家，块设备限速，`lib/ratelimit.c`，审计日志限频），见 [规格卡](S47-rate-limit.md)。多家一致的是判和扣不被插队（ICMP 有接受少量超放的例外）、补满有封顶、限额装载时校验；不一致的是超了当场拒还是延后、算法（块限速是按时间片累计，不是令牌桶），按键各建一份并回收只有网络一家做全。
- **S48**，5 家（块层标签连同 SCSI、SUNRPC 请求槽位、工作队列、FUSE 后台请求、USB 驱动的在途写），见 [规格卡](S48-concurrency-permits.md)。一致的是占上、归还、归还时叫醒下一个；不一致的是满了拒还是排队，限时等只见于 usbtmc，排队上限只有 FUSE 有软的，按单个请求发现超时的只有块层、FUSE、SUNRPC。
- **S49**，4 家（文件系统、BPF 校验器、网络、System V IPC），见 [规格卡](S49-hard-cap.md)。一致的是超了返回错误、这次不算数；边做边数有三家（IPC 只在开头查一次）；把超了哪一项告诉调用方的只有 BPF，启动时校验配置值基本没有对应物。
- **S51**，4 家（网络里的多路径路由、IPVS、DRR 合一家，CPU 调度器，块设备的 bfq 与 iocost，内存交错分配），见 [规格卡](S51-weighted-share.md)。一致的是权重表、固定算法选一方、份额成比例；不一致的是选出的一方不可用时份额给谁。

每个变体各有一页源码走读，见上面「变体：怎么选」表格的最后一列。

## 对应的设计模式

<!-- gen:gof:begin -->
| 模式 | 关系 | 说明 | 业界软件里的例证 |
|---|---|---|---|
| 组合 Composite | 部分 | S26 的层级是一棵树，对整体和对部分用同一套记账；树在这里只做记账这一件事。 | [Elasticsearch](https://github.com/amwtke/x-shape/blob/master/shapes/compare/elasticsearch.md)：`HierarchyCircuitBreakerService`、`ChildMemoryCircuitBreaker`、`indices.breaker.total.limit` |
| 观察者 | 相关 | S25 的生效值变了要通知使用者。 |  |
| 中介者 Mediator | 相关 | S25 里提要求的各方互不认识，由框架汇总出生效值。 |  |

23 个模式的完整对照见 [compare/design-patterns.md](https://github.com/amwtke/x-shape/blob/master/shapes/compare/design-patterns.md)，例证的出处在各软件的对照页里。
<!-- gen:gof:end -->

## 别用错

<!-- gen:confuse:begin -->
- S26 和 S27：S26 是「记账，超了就拒绝」，S27 是「不拒绝，让上游等一等」。
- 和 X12 的钩子（S22）：一次请求现场表决用钩子；长期挂着的要求取最严，用 S25。
- S47 和 S48：S47 限单位时间几次，额度靠时间补回来，不归还；S48 限同时在做几个（舱壁），做完归还。两样都要，就两道都过。
- S26 和 S47、S48：S26 记的是占用，量可大可小，逐层记账，用完归还；S47 记的是单位时间里放过多少，靠时间补回来，不归还；S48 只有一层，每次占一个名额，占不到可以等。
- S49 和 S26：S49 的数只活一次操作，从零数起，做完就扔；S26 的数跨请求累计，要归还。
- S51 和 S26、S47：S51 不拒绝谁，只决定这一份给谁；要拒的用 S26 或 S47。
- 和 X07 的熔断（S45）：按失败数停调一个下游是 S45；按积压量让上游等是 S27。
<!-- gen:confuse:end -->

## 最小示意

场景：交易限额，额度分商户、门店、收银员三层。每笔交易从收银员一路记到商户，任何一层超限就整笔拒绝并退回已记的；退款时原路减回。

下面是示意，没有编译过，类名和方法名都不是定稿。

```java
enum Dim { TRADE_AMOUNT }                                       // 业务名落在枚举上
enum Keys { CHARGE }                                            // Context 里放凭证的键

QuotaTree tree = QuotaTree.builder(Dim.TRADE_AMOUNT)            // 一棵树对应一种额度
    .node("merchant-9", null,         Limits.hard(Money.of("5000000")).soft(Money.of("4000000")))
    .node("store-3",    "merchant-9", Limits.hard(Money.of("1000000")))
    .node("cashier-7",  "store-3",    Limits.hard(Money.of("200000")))
    .onLowerBelowUsage(LowerPolicy.REJECT)                      // 调低额度低于现有用量时拒绝，必填
    .onOverSoft((ctx, node, over) -> notifier.warn(node.id(), over))   // 超预警线的回调，可选
    .reservation(Duration.ofSeconds(60), Duration.ofSeconds(45))   // 预占期限、最长占用时间，前者要大
    .build();                                                   // 定义有错在这里抛出

// 收款：业务只申请一次，逐层记账和超限回退都在框架里
ChargeResult r = tree.tryCharge("cashier-7", amount, ctx);
switch (r.kind()) {
    case GRANTED, GRANTED_OVER_SOFT -> {
        Charge c = r.charge();
        ctx.put(Keys.CHARGE, c);                                // 凭证放进 Context，退款时取
        try { pay(ctx); c.confirm(); } catch (RuntimeException e) { c.release(); throw e; }  // 成功就确认，失败要归还
    }
    case REJECTED -> throw new QuotaExceeded(r.failedNode(), r.limitKind());    // 指明哪一层
}

// 退款：凭证里记着收银员和金额，原路减回
ctx.get(Keys.CHARGE).release();
```

S27 和 S25 在同一个业务里这样出现，不再另写代码：

- **S27**：交易流水发往下游对账系统，消息积压到高水位就让交易侧暂停推送，积压降到低水位才恢复推送；两条线之间保持原状。水位、余量函数和等待上限都写在缓冲区的 `build()` 里，业务只调 `submit`。
- **S25**：同一笔交易的单笔限额同时受平台、商户、活动三方约束，每方登记自己的要求，框架取最严的作为生效值，哪一方撤掉要求就自动重算。上面树里每个节点的上限，可以由它算出来。

- **框架规定死的**：从收银员到商户的记账顺序；任何一层超限时整笔拒绝并退回已记的各层；拒绝时带上失败的是哪一层；归还只能沿凭证原路减回，不让调用方再传叶子和金额。
- **业务自由填的**：每个节点的名字、上级和上限；预警线之后做什么的回调；调低额度时的规定；`pay(ctx)` 里真正的收款逻辑。
- **build() 会拒绝的**：节点重名、上级不存在或有环；没有声明「调低额度低于现有用量」的规定；某个节点的预警线高于上限。

S47、S48、S49、S51 不在这个示意里，落地草图见各卡第 5 节：[S47](S47-rate-limit.md)、[S48](S48-concurrency-permits.md)、[S49](S49-hard-cap.md)、[S51](S51-weighted-share.md)。
