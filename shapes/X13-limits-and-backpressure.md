# X13 限额与流控：资源有限时，谁能用多少、快满了怎么办

<!-- gen:head:begin -->
<img src="figures/X13-limits-and-backpressure.svg" alt="X13 限额与流控：资源有限时，谁能用多少、快满了怎么办" width="620">

> **回答的问题**：资源（钱、库存、并发、内存、队列）有限：怎样分给各层各方？怎样记账？快到头时怎样让上游慢下来？
> **变体**：[S26 层级配额记账](S26-hierarchical-charge.md)、[S27 双水位背压](S27-watermark-backpressure.md)、[S25 约束聚合](S25-constraint-aggregation.md)
> **对应的设计模式**：组合（部分）；观察者、中介者（相关）
> **也叫**：配额、限流（令牌桶、漏桶）、背压（backpressure）、迟滞、舱壁（bulkhead，只限同时在跑几个，没有单独的变体）、熔断器（Elasticsearch 的叫法）
<!-- gen:head:end -->

## 这个构形是什么

<!-- gen:what:begin -->
把「有限」变成框架里的数字和线：用量按层级记账，超了就拒；积压到高水位让上游停，降到低水位再放；上限由多方共同决定时取最严的。业务代码只在固定的位置申请和归还。

**生活里的例子**

- 家庭预算：孩子花钱，既记自己的账，也记全家的账。
- 水塔的浮球阀：水位高了关，低了开。
- 商场限流：人满了门口拦住，出来一批放一批。

**业务里的例子**

- 集团→部门→个人的预算；商户→门店→收银员的限额。
- 租户的资源配额。
- 消息积压时让生产方慢下来。
- 同一个限流值受平台、商户、活动三方约束。

**业务文档里出现这些说法，就该想到它**：「额度」「配额」「限流」「积压」「阈值」「超过……时暂停」「取最严」
<!-- gen:what:end -->

> **机器能检查的描述**：[formal/X13-limits-and-backpressure.md](../formal/X13-limits-and-backpressure.md)。这个构形的规则在那里写成了检查器能跑的形式，和编程语言无关；落地时要定哪几件事、每种选择会有什么后果，也在那一页。

## 来历

这个构形是从 Linux 内核里几处「资源有限」的子系统总结出来的：内存 cgroup（给一组进程设内存上限的机制）、网络发送队列（网卡发包前排队的那段缓冲）、内存分配与回收（管物理内存怎么分、不够时怎么腾）、电源管理的延迟要求，以及稳压器子系统（管芯片供电电压的那一层）。三个变体都来自内核，没有来自作者自己仓库的。

| 取自哪个系统 | 它在那里解决什么问题 | 总结成了哪个变体 |
|---|---|---|
| 内存 cgroup，`mm/page_counter.c:118` | 一组进程的内存要计入自己、也计入上面每一层，任何一层满了都不能再批 | S26 层级配额记账 |
| 用户命名空间，`kernel/ucount.c:214` | 每个命名空间限制自己能创建多少对象，上级的限制也要同时算上 | S26 层级配额记账 |
| 网络发送队列，`include/net/netdev_queues.h:217` | 网卡发得比协议栈送得慢时，让上面先停一停，腾出位置再继续 | S27 双水位背压 |
| 内存分配与回收，`mm/vmscan.c:6756` | 空闲内存快见底时，后台先腾，不能等到完全没有了才动手 | S27 双水位背压 |
| 电源管理的延迟要求，`kernel/power/qos.c:98` | 多个驱动各自要求「延迟不能超过多少」，系统只能有一个生效值 | S25 约束聚合 |
| 稳压器电压，`drivers/regulator/core.c:474` | 多个使用方各自要求电压区间，要找出大家都满足的那一段 | S25 约束聚合 |

规格卡的证据栏写明：S26 在 3 个独立子系统族里有层级记账（内存与 hugetlb、cgroup 的 pids 与 misc 与设备内存、用户命名空间），S27 在 4 个独立子系统里有 5 个实例，S25 在 5 个独立子系统里有同样的「请求加聚合」实现。同一个做法在这么多互不相干的地方各出现一遍，所以认为它是反复出现的构形，不是某一处的特例。业界软件里有同样的做法：Elasticsearch 的父子熔断器对应层级记账，Node.js 流的 `highWaterMark` 对应水位背压。[Linux 与业界](compare/linux-and-industry.md)一页把它们归为两边各自独立长成，不是谁学谁。逐个变体的细节见下面「Linux 内核里」一节。

## 使用场景

需求里出现「额度」「限额」，就想 S26；出现「积压」「处理不过来」，就想 S27；出现「几方都有要求，取最严」，就想 S25。

- **营销预算按层级扣（S26）**。需求写「集团给各事业部发预算，事业部再分给各活动，活动花的钱同时算在事业部和集团头上」。不用这个构形时，每个活动查一遍自己的余额再各自扣上级，两个活动同时发券，上级就被扣超了，而且中途失败时没人知道哪层已经扣了。用了之后，框架定下从活动一路记到集团、任何一层不够就整笔拒绝并退回已扣的；业务只写每个节点的名字、上级和上限。以后多一个层级，只在额度树里加一行。

- **门店收银限额（S26）**。需求写「商户、门店、收银员三级单笔和日累计限额，退款要把额度还回去」。老写法是在下单代码里三个 `if`，退款又手写三处减回，漏一处额度就慢慢漂移。用了之后，申请和归还的流程在框架里，拒绝时会告诉调用方是哪一层超限；业务只写额度树，以及调低额度时低于现有用量怎么办。以后加一层（比如区域）只加一个节点。

- **SaaS 租户资源配额（S26）**。需求写「按租户限制存储和接口调用量，租户下再分团队，超过预警线先提醒，超过上限才拒绝」。不用时，预警和拒绝散在各个接口里，阈值改一次要找一圈。用了之后，超过预警线但没超上限的申请照常成功，框架把超出的部分在请求结束的固定位置交给业务回调；业务只写预警线和回调里提醒谁。以后多一种受限资源，加一棵额度树。Elasticsearch 的父子熔断器就是这个做法。

- **消息推送积压（S27）**。需求写「推送队列积压超过上限就让上游先停，降到一半以下再恢复」。常见写法是队列一满就丢或者一满就抛异常，上游一放开又立刻灌满，来回抖动。用了之后，停和放用两条不同的线，两线之间保持原状，上游被唤醒而不是自己轮询；业务只写两个水位数字、当前余量怎么算，以及后台消费者。以后换一个队列，只换这三样。Spring 的 `Flux.limitRate` 就是这个做法。

- **订单同步下游仓库（S27）**。需求写「仓库系统处理不过来的时候，订单系统别再猛推，先慢下来」。不这样做时，订单系统一直推，仓库接口超时，订单侧重试把压力放得更大。用了之后，积压比较和放慢的时机在框架里，被放慢的方式（停、睡眠等待、按比例放慢）和等待上限用枚举选一个；业务只写余量怎么算。以后接入第二个仓库，各填一份自己的水位。

- **数据入库的写入压力（S27）**。需求写「埋点数据涌入时，先让后台落盘，实在来不及才让写入方自己等」。老做法是写入方直接写库，库一慢整条链路都卡住。用了之后，后台先行、触底才让前台自己承担，由框架在两条水位之间切换；业务只写余量函数和后台消费者干到哪条线停。以后多一类数据，加一份水位配置。Node.js 的 `writable.write()` 返回 false 再等 `'drain'` 是同一个做法。

- **交易限额取最严（S25）**。需求写「风控限额、产品限额、客户自设限额同时存在，取最严的；谁撤销了，当前限额要自动变回来」。不用这个构形时，每次下单现算一遍三个来源，谁改了没人通知，页面也答不出「现在的限额是被谁限制成这样的」。用了之后，各方登记自己的要求并带上来源说明，框架按声明的合并方式（取最小）算出生效值，变了才通知，撤销后自动重算；业务只写合并方式和没人设限时的值。以后多一个限制方，只多一个登记点。

- **设备上报间隔（S25）**。需求写「电表平时每分钟上报，运维排查故障时临时要求每十秒，节能模式又要求放慢，以最紧的为准」。不用时，几个功能直接改同一个设备配置，后改的覆盖先改的，撤销时不知道该恢复成什么。用了之后，各功能只登记自己的要求，不碰设备配置，框架取最小间隔下发，有人撤销就重新合出来；业务只写合并方式。以后多一个功能要调间隔，只多登记一份要求。

**不适合的场景**

- 只要求「同时最多跑几个」（导出最多同时 5 个、调某个下游最多 20 个并发），也就是常说的舱壁：下面三个变体都不是。它没有层级、没有水位线，就是一个固定的数，到了就有限地等或者拒。还没有规格卡，照 [限同时在跑的个数](../archs/spring/x13/NEW-concurrency-throttle.md) 写。
- 只有一级、只是限速（每秒多少次）：不需要层级，用普通令牌桶；S27 也不管速率，只看积压。
- 过载时直接丢掉低优先级请求或降级：S27 的目标是不丢、只调速，丢与降级不属于这个构形。
- 一次请求的现场表决（这次要不要放行）：用 X12 的钩子，S25 管的是长期挂着、反复被读取的数值。
- 合并结果取决于谁先谁后（先到先得）：不属于 S25，它的合并方式必须与顺序无关。

## 你早就见过它

<!-- gen:seen:begin -->
**Linux 内核里**：内存 cgroup 的 `page_counter`、发送队列的停与醒、PM QoS。详见下面「Linux 内核里」一节。

**业界软件里最常见的几处**（每一行都对照官方文档或官方源码核对过）：

| 软件 | 在哪里 | 怎么对上的 | 变体 |
|---|---|---|---|
| [Node.js 生态](compare/nodejs.md) | Node 核心 `writable.write()` 返回 false、`'drain'` 事件 | 缓冲超过 `highWaterMark`，`write()` 返回 false，应等 `'drain'` 再写。 | S27 |
| [Spring](compare/spring.md) | `Flux.limitRate(highTide, lowTide)` | 先向上游要到 `highTide` 个，消费到 `lowTide` 再补货，上下限之间保持原状。 | S27 |
| [MySQL](compare/mysql.md) | `innodb_max_dirty_pages_pct_lwm`、`innodb_max_dirty_pages_pct` | 脏页比例到低水位就开始提前刷盘，到高水位（默认 90）则激进刷盘；低水位设 0 关闭提前刷。 | S27 |
| [Elasticsearch](compare/elasticsearch.md) | `HierarchyCircuitBreakerService`、`ChildMemoryCircuitBreaker`、`indices.breaker.total.limit` | 子熔断器先查自己再查父级 `checkParentLimit`，父级超限就把子级刚记的退回并抛异常。 | S26 |
| [Kafka](compare/kafka.md) | 客户端配额：user、client-id 及其组合，含默认值 | 部分对应：官方列出 8 级匹配优先级取最具体的一条，超额时 broker 返回延时并静音连接。 | S26 |
| [Redis](compare/redis.md) | `client-output-buffer-limit <class> <hard> <soft> <seconds>` | 部分对应：两条线，达到硬限立即断开，达到软限并持续满指定秒数才断开，越线后没有放行一说。 | S27 |

<details>
<summary>全部 32 处对照：Spring 3、Spring Boot 2、Redis 2、Kafka 3、MySQL 8、Node.js 2、Python 3、Spark 4、Elasticsearch 5（点开看）</summary>

写着「部分对应」的行，是只对上一部分，差在哪里写在同一格里。出处链接在各软件的对照页。

| 软件 | 在哪里 | 怎么对上的 | 变体 |
|---|---|---|---|
| [Spring](compare/spring.md) | `Flux.limitRate(highTide, lowTide)` | 先向上游要到 `highTide` 个，消费到 `lowTide` 再补货，上下限之间保持原状。 | S27 |
| [Spring](compare/spring.md) | Reactive Streams `Subscription.request(n)` | 部分对应：下游要多少上游才发多少，由下游拉动，没有高低两条水位线。 | S27 |
| [Spring](compare/spring.md) | `ThreadPoolExecutor.CallerRunsPolicy` | 部分对应：队列满了由提交任务的线程自己执行，上游被迫放慢；没有高低水位。 | S27 |
| [Spring Boot](compare/spring-boot.md) | `StatusAggregator`、`management.endpoint.health.status.order` | 多个 HealthIndicator 各报状态，默认按 DOWN、OUT_OF_SERVICE、UP、UNKNOWN 取最靠前的。 | S25 |
| [Spring Boot](compare/spring-boot.md) | `server.tomcat.max-connections`、`accept-count`、`threads.max` | 部分对应：连接数、等待队列、工作线程三道上限，默认 8192、100、200，逐层限制进来的请求。 | S26 |
| [Redis](compare/redis.md) | `client-output-buffer-limit <class> <hard> <soft> <seconds>` | 部分对应：两条线，达到硬限立即断开，达到软限并持续满指定秒数才断开，越线后没有放行一说。 | S27 |
| [Redis](compare/redis.md) | `maxmemory`、`maxmemory-clients`（7.0 起） | 部分对应：整体额度之下再给全部客户端连接划一块，超限先断开占内存最多的连接。 | S26 |
| [Kafka](compare/kafka.md) | 生产者 `buffer.memory` 与 `max.block.ms` | 部分对应：缓冲区满时 send() 阻塞，最多等 max.block.ms，超时抛异常；没有高低两条水位。 | S27 |
| [Kafka](compare/kafka.md) | `StreamTask.addRecords()` 里对 `mainConsumer.pause()` 的调用 | 部分对应：某分区缓冲记录超过上限就暂停拉取，降到上限以内再恢复；只有一条线。 | S27 |
| [Kafka](compare/kafka.md) | 客户端配额：user、client-id 及其组合，含默认值 | 部分对应：官方列出 8 级匹配优先级取最具体的一条，超额时 broker 返回延时并静音连接。 | S26 |
| [MySQL](compare/mysql.md) | `innodb_max_dirty_pages_pct_lwm`、`innodb_max_dirty_pages_pct` | 脏页比例到低水位就开始提前刷盘，到高水位（默认 90）则激进刷盘；低水位设 0 关闭提前刷。 | S27 |
| [MySQL](compare/mysql.md) | `innodb_max_purge_lag`、`innodb_max_purge_lag_delay` | 部分对应：purge 滞后超过阈值就给 INSERT、UPDATE、DELETE 加延时，延时有上限。 | S27 |
| [MySQL](compare/mysql.md) | `group_replication_flow_control_mode` 等三个变量 | 部分对应：认证队列或应用队列超过阈值（默认 25000）就触发流控，默认模式 QUOTA，只有一条线。 | S27 |
| [MySQL](compare/mysql.md) | `innodb_lru_scan_depth`、`buf_LRU_get_free_block()` | 部分对应：page cleaner 每秒沿 LRU 尾部刷脏腾空闲页；不够用时用户线程自己淘汰或刷一页，仍不行就睡眠重试。 | S27 |
| [MySQL](compare/mysql.md) | `innodb_adaptive_flushing_lwm` | 部分对应：redo 日志用量越过这个低水位就启用自适应刷脏，按 redo 生成速度调节刷盘，免得日志写满。 | S27 |
| [MySQL](compare/mysql.md) | `max_connections`、`MAX_USER_CONNECTIONS` | 部分对应：新连接先过全局总数检查，再过账户级限制，任何一处超限就拒绝。 | S26 |
| [MySQL](compare/mysql.md) | `connection_memory_limit`、`global_connection_memory_limit` | 部分对应：单连接一层、合计一层，超限分别报 ER_CONN_LIMIT、ER_GLOBAL_CONN_LIMIT 并拒绝查询；合计要先开 `global_connection_memory_tracking`。 | S26 |
| [MySQL](compare/mysql.md) | `tmp_table_size`、`max_heap_table_size` | 部分对应：仅内存引擎用 MEMORY 时取两者较小值；默认的 TempTable 引擎只看 tmp_table_size。 | S25 |
| [Node.js 生态](compare/nodejs.md) | Node 核心 `writable.write()` 返回 false、`'drain'` 事件 | 缓冲超过 `highWaterMark`，`write()` 返回 false，应等 `'drain'` 再写。 | S27 |
| [Node.js 生态](compare/nodejs.md) | `new http.Agent({ maxSockets, maxTotalSockets })` | `maxSockets` 限每个主机，`maxTotalSockets` 限所有主机合计，默认都是 Infinity。 | S26 |
| [Python 生态](compare/python.md) | asyncio `set_write_buffer_limits()`、`pause_writing()`、`resume_writing()` | 缓冲升到 high 调 `pause_writing()`，降到 low 才调 `resume_writing()`。 | S27 |
| [Python 生态](compare/python.md) | aiohttp `TCPConnector(limit=…, limit_per_host=…)` | 部分对应：总连接数和同一端点连接数两层上限都要满足，超限的请求等待而不是退回。 | S26 |
| [Python 生态](compare/python.md) | DRF 的 `throttle_classes` | 多个限流器逐个检查，被限的各给出 `wait()`，框架取其中最大的作为等待时间。 | S25 |
| [Spark](compare/spark.md) | `TaskMemoryManager`、`UnifiedMemoryManager`、`ExecutionMemoryPool` | 任务向池申请执行内存，池按任务记账，可能阻塞等待，申请不到的量要溢写。 | S26 |
| [Spark](compare/spark.md) | FAIR 调度池的 `weight`、`minShare` | 作业分到池里，池之间按权重和最小份额分资源。 | S26 |
| [Spark](compare/spark.md) | `spark.streaming.backpressure.enabled` | 部分对应：按当前批的调度延迟和处理时间动态调低接收速率，只收系统处理得过来的量。 | S27 |
| [Spark](compare/spark.md) | `spark.dynamicAllocation.schedulerBacklogTimeout`、`executorIdleTimeout` | 部分对应：待办任务积压持续一段时间才加 executor，空闲持续一段时间才减。 | S27 |
| [Elasticsearch](compare/elasticsearch.md) | `HierarchyCircuitBreakerService`、`ChildMemoryCircuitBreaker`、`indices.breaker.total.limit` | 子熔断器先查自己再查父级 `checkParentLimit`，父级超限就把子级刚记的退回并抛异常。 | S26 |
| [Elasticsearch](compare/elasticsearch.md) | `indexing_pressure.memory.limit` | 部分对应：在途写入的字节数分协调、主分片、副本三个阶段记账，超过上限就拒绝新写入。 | S26 |
| [Elasticsearch](compare/elasticsearch.md) | `flood_stage` 水位与 `index.blocks.read_only_allow_delete` | 部分对应：只读块要等磁盘用量降到 high 水位以下才自动解除，避免来回切换。 | S27 |
| [Elasticsearch](compare/elasticsearch.md) | `EsRejectedExecutionException` 对应 HTTP 429 | 部分对应：线程池队列满了直接拒绝，请求以 429 失败，由客户端自己退避重试。 | S27 |
| [Elasticsearch](compare/elasticsearch.md) | `index.routing.allocation.total_shards_per_node`、`cluster.routing.allocation.total_shards_per_node` | 索引级和集群级两个上限同时生效，分配时两个都要满足。 | S25 |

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

### 你写什么

- （S26）额度树的定义：每个节点写一行「名字、上级、上限、预警线」，写在 `QuotaTree.builder` 里，三层结构大约十行。
- （S26）调低额度时的规定：低于现有用量时拒绝还是放行，必须写明，一行。
- （S26）可选的两个回调：超限时先清理再试（例如释放过期预占），超预警线时通知或降速，各几行。
- （S27）水位线和「当前余量」怎么算：三个数字加一个返回最新余量的函数；再加一个后台消费者，说明它干到哪条线停，几行到十几行。
- （S27）上游被放慢的方式（停、睡眠等待、按比例放慢）和等待上限，用枚举选一个，一行。
- （S25）每个被多方限制的量写一份定义：用哪种合并方式（取最小、取最大、求和）、没人设限时的值；各方登记要求时带上来源说明，写在各自的业务代码里。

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

表里前三种「谁来拦」（编译器、启动时校验、运行时检查）的行，落地成业务框架时应当做成 `build()` 时的检查或者测试。

## 变体：怎么选

<!-- gen:variants:begin -->
先回答这个问题：**问题出在「额度怎么分」「满了怎么停」，还是「上限由谁定」？**

| 图 | 变体 | 什么时候用它 | 它规定了什么 | 详细 |
|---|---|---|---|---|
| <img src="figures/S26-hierarchical-charge.svg" alt="S26 层级配额记账" width="120"> | **S26 层级配额记账** | 额度怎么分：用量逐层记到顶，任何一层超了就拒。 | 额度按层级划分。每用一笔，从自己一路记到最上层，任何一层超限就整笔拒绝并把已记的退回；归还时原路减回。 | [规格卡](S26-hierarchical-charge.md) · [源码走读](examples/S26-hierarchical-charge.md) |
| <img src="figures/S27-watermark-backpressure.svg" alt="S27 双水位背压" width="120"> | **S27 双水位背压** | 满了怎么停：高水位停，低水位放。 | 积压超过高水位就让上游停，降到低水位才放行；两条线之间保持原状，避免一停一放来回抖。 | [规格卡](S27-watermark-backpressure.md) · [源码走读](examples/S27-watermark-backpressure.md) |
| <img src="figures/S25-constraint-aggregation.svg" alt="S25 约束聚合" width="120"> | **S25 约束聚合** | 上限由谁定：多方各提要求，取最严的。 | 多方对同一个参数各提要求，框架取最严的作为生效值。谁提的要求谁负责撤，撤了框架自动重算。 | [规格卡](S25-constraint-aggregation.md) · [源码走读](examples/S25-constraint-aggregation.md) |
<!-- gen:variants:end -->

**限同时在跑的个数（舱壁）不在上面三种里。** 它在业务里很常见，但内核这边没有总结出规格卡。照 [限同时在跑的个数](../archs/spring/x13/NEW-concurrency-throttle.md) 写，那一页分「短调用等一会儿或当场拒」和「长任务受理后排队」两种。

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

每个变体各有一页源码走读，见上面「变体：怎么选」表格的最后一列。

## 对应的设计模式

<!-- gen:gof:begin -->
| 模式 | 关系 | 说明 | 业界软件里的例证 |
|---|---|---|---|
| 组合 Composite | 部分 | S26 的层级是一棵树，对整体和对部分用同一套记账；树在这里只做记账这一件事。 | [Elasticsearch](compare/elasticsearch.md)：`HierarchyCircuitBreakerService`、`ChildMemoryCircuitBreaker`、`indices.breaker.total.limit` |
| 观察者 | 相关 | S25 的生效值变了要通知使用者。 |  |
| 中介者 Mediator | 相关 | S25 里提要求的各方互不认识，由框架汇总出生效值。 |  |

23 个模式的完整对照见 [compare/design-patterns.md](compare/design-patterns.md)，例证的出处在各软件的对照页里。
<!-- gen:gof:end -->

## 别用错

<!-- gen:confuse:begin -->
- S26 和 S27：S26 是「记账，超了就拒绝」，S27 是「不拒绝，让上游等一等」。
- 和 X12 的钩子（S22）：一次请求现场表决用钩子；长期挂着的要求取最严，用 S25。
- 只限「同时在跑几个」（舱壁）：S26、S27、S25 都不是。它就是一个固定的数，到了有限地等或拒，还没有规格卡。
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
    .build();                                                   // 定义有错在这里抛出

// 收款：业务只申请一次，逐层记账和超限回退都在框架里
ChargeResult r = tree.tryCharge("cashier-7", amount, ctx);
switch (r.kind()) {
    case GRANTED, GRANTED_OVER_SOFT -> {
        Charge c = r.charge();
        ctx.put(Keys.CHARGE, c);                                // 凭证放进 Context，退款时取
        try { pay(ctx); } catch (RuntimeException e) { c.release(); throw e; }  // 支付失败也要归还
    }
    case REJECTED -> throw new QuotaExceeded(r.failedNode(), r.limitKind());    // 指明哪一层
}

// 退款：凭证里记着收银员和金额，原路减回
ctx.get(Keys.CHARGE).release();
```

另外两个变体在同一个业务里这样出现，不再另写代码：

- **S27**：交易流水发往下游对账系统，消息积压到高水位就让交易侧暂停推送，积压降到低水位才恢复推送；两条线之间保持原状。水位、余量函数和等待上限都写在缓冲区的 `build()` 里，业务只调 `submit`。
- **S25**：同一笔交易的单笔限额同时受平台、商户、活动三方约束，每方登记自己的要求，框架取最严的作为生效值，哪一方撤掉要求就自动重算。上面树里每个节点的上限，可以由它算出来。

- **框架规定死的**：从收银员到商户的记账顺序；任何一层超限时整笔拒绝并退回已记的各层；拒绝时带上失败的是哪一层；归还只能沿凭证原路减回，不让调用方再传叶子和金额。
- **业务自由填的**：每个节点的名字、上级和上限；预警线之后做什么的回调；调低额度时的规定；`pay(ctx)` 里真正的收款逻辑。
- **build() 会拒绝的**：节点重名、上级不存在或有环；没有声明「调低额度低于现有用量」的规定；某个节点的预警线高于上限。
