<!-- 由 tools/build_skill.py 从 shapes/X09-dataflow-graph.md 生成，不要手改。原文：https://github.com/amwtke/x-shape/blob/master/shapes/X09-dataflow-graph.md -->

# X09 数据流图：数据一批批流过由节点连成的图

<!-- gen:head:begin -->
> **回答的问题**：大量数据要依次经过清洗、关联、汇总等环节，怎样把流程图直接变成代码，并让缓冲、并行、背压由框架负责？
> **变体**：[P03 数据流图](P03-pipeliner.md)
> **对应的设计模式**：没有直接对应的；沾边的有迭代器、组合
> **也叫**：管道与过滤器（Pipes and Filters）、流式计算、有向无环图（DAG）、火山模型
<!-- gen:head:end -->

## 这个构形是什么

<!-- gen:what:begin -->
把处理过程声明成节点和连线，数据一批批沿连线流动。每个节点只写这一环怎么处理一批数据；节点之间怎么排队、开几个并行、下游慢了怎么让上游等，都归框架。

**生活里的例子**

- 工厂流水线：每个工位只做一道工序，传送带负责运送和排队。
- 自来水厂：取水→沉淀→过滤→消毒→供水。
- 快递分拣中心。

**业务里的例子**

- 对账、报表、ETL。
- 净需求计算（MRP）。
- 日志加工与转发。
- 风控特征计算。

**业务文档里出现这些说法，就该想到它**：「批量」「清洗」「汇总」「流水线」「ETL」「对账」「上游下游」
<!-- gen:what:end -->

> **机器能检查的描述**：[formal/X09-dataflow-graph.md](https://github.com/amwtke/x-shape/blob/master/formal/X09-dataflow-graph.md)。这个构形的规则在那里写成了检查器能跑的形式，和编程语言无关；落地时要定哪几件事、每种选择会有什么后果，也在那一页。

## 来历

这个构形的次序和别的不一样：先有作者自己的仓库 pipeliner（把业务分析师画的数据流图直接还原成代码的数据流图框架），再回 Linux 内核里找对应物。内核里没有和它整体对应的东西，只有零散的片段：媒体控制器（内核里管摄像头、视频采集设备连接关系的那一层）的实体与链路，音频 DAPM（声卡的电源路径管理，按路径图决定各部件上下电），文件读写的区间迭代，网络发送队列的停与醒。

| 取自哪个系统 | 它在那里解决什么问题 | 总结成了哪个变体 |
|---|---|---|
| 作者的仓库 pipeliner | 业务分析师画的数据流图要直接变成代码，分批、并行、背压不让业务代码操心 | P03 数据流图（构形的主体） |
| 内核媒体控制器：`drivers/media/mc/mc-entity.c:771` 的 `__media_pipeline_start` | 摄像头、编码器等部件拼成一条链，启动前要查必连的端口连上了没有、两端格式对不对 | P03 数据流图（对上图的启动前整体校验） |
| 内核音频 DAPM：`sound/soc/soc-dapm.c:3272` 的 `snd_soc_dapm_add_routes` | 声卡上的部件按路径图决定谁先上电、谁先断电 | P03 数据流图（对上图的声明方式，数据只是电源通断） |
| 内核文件读写：`fs/iomap/iter.c:61` 的 `iomap_iter` | 各文件系统都要按区间读写，循环由公共层持有，文件系统只回答这段区间对应磁盘上的什么 | P03 数据流图（对上「循环归框架，节点只答一步」） |
| 内核网络发送队列：`include/net/netdev_queues.h:217` 的 `netif_txq_try_stop` | 发送队列快满时让上层停手，腾出空间再唤醒，不能丢包也不能卡死 | P03 数据流图（对上逐跳的高低水位） |

这个构形在内核一侧的证据比别的弱：P03 没有单独的规格卡，也没有「几个独立子系统」的数字。内核这边只能对上上面几个片段，对不上的地方（数据成批流动、节点之间有队列）要靠 pipeliner 和下面「你早就见过它」里的业界软件来撑。更早的源头是 Unix 管道，shell 用它把命令连成流水线，Ritchie 记述为 1972 年，详见 [compare/linux-and-industry.md](https://github.com/amwtke/x-shape/blob/master/shapes/compare/linux-and-industry.md)。逐个对应物的细节见下面「Linux 内核里」一节。

## 使用场景

需求里出现「一批批数据依次经过好几道加工」，而且每道加工的快慢不一样，就该想到数据流图。

- **支付与银行对账（P03）**。需求常写成「每天凌晨把支付流水和银行流水按订单号对一遍，列出金额不一致和单边缺失的」。不用这个构形时，通常是一个大脚本先把两边全捞进内存再比，数据一大就内存溢出，中途失败只能从头来。用了之后，分批、并行、失败重试、下游慢了让上游等，都由框架定，业务只写每个节点的处理类和一份图声明。后面再加一家银行，加一个读那家流水的节点，闸门和汇总节点不动。
- **库存与履约的净需求计算（P03）**。需求写「按销售预测、在手库存、在途采购，逐物料算出净需求」。没有框架时，这类计算写成一个越来越长的批处理，哪一步卡住整条都停。用了之后每一步是图上一个节点，节点只回答「一批行进来，出去什么行」，要等上一块全部落表才能算的地方放一道闸门。以后多一类需求来源，多接一个节点和一条连线。
- **风控特征计算（P03）**。需求写「交易进来后，先清洗，再算近一小时频次、关联设备、历史额度，最后汇总成特征」。不用时，各特征各写一套读写和重试，互相抢资源，慢的拖垮快的。用了之后，节点之间的队列有上限，下游到高水位上游就暂停提交，已经算好的结果留着，降到低水位再提交，不重算。加一个特征只加一个节点。
- **数据平台的 ETL 与报表（P03）**。需求写「每天把订单库按业务线抽出来，清洗后汇总到报表库」。通常是一堆定时 SQL 和脚本靠时间错开来保证先后，上游晚了下游就读到半截数据。用了之后，先后关系画在图上，由闸门保证上游全部落表才放行，写入按指定的几列做幂等，重跑不会写重。以后多一张报表，加一个节点并连到已有的落点。Spring Batch 的 `ChunkOrientedStep` 就是按块读、处理、写的同一种做法。
- **日志加工与转发（P03）**。需求写「应用日志要过滤、脱敏，再分发给检索和审计两个下游」。直接写时，一个线程串着做，审计慢了检索也跟着慢。用了之后，每个节点有自己的并发数，由声明决定，业务代码按「可能被多个线程同时调用」来写。以后多一个下游，多一个落点节点。Kafka Streams 的源、处理器、汇组成的图就是这个思路。
- **营销人群圈选与通知（P03）**。需求写「大促前，从会员里圈出符合条件的人，去重后分批推送」。不用时，圈选、去重、推送写在一个循环里，推送渠道限流时整个任务卡死。用了之后，推送节点慢了，背压自动传回圈选节点，业务代码里看不到队列。以后多一个触达渠道，多一个推送节点。
- **会员积分年度清算（P03）**。需求写「年底把到期积分按会员分批清零，并生成清算明细」。传统写法是单线程跑全表，要么跑一晚上，要么一失败就整个重来。用了之后，按会员号切分并行，每批失败自动重试，重试用完的进死信，不拖住别的批。以后清算规则变了，只改那个节点的处理类。

**不适合的场景**

- 一次只处理一个请求、一步接一步的流程，不要用，用 X05 步骤链：步骤链步骤之间没有缓冲，数据流图的节点之间有队列。
- 数据量小，一次装得进内存、一个循环就能做完的，不要用，直接写循环或一条 SQL。
- 节点需要在多批之间保留状态的，不要硬塞进来：runner 不保留跨 chunk 的状态只是约定，框架不检查，多线程共用时会出错。
- 只想要「下游慢了上游就停」这一条的，不要整套引入，直接用 X13 的双水位（S27）。

## 你早就见过它

<!-- gen:seen:begin -->
**Linux 内核里**：媒体控制器的实体与链路、音频 DAPM 路径图、`iomap_iter`。详见下面「Linux 内核里」一节。

**业界软件里最常见的几处**（每一行都对照官方文档或官方源码核对过）：

| 软件 | 在哪里 | 怎么对上的 | 变体 |
|---|---|---|---|
| [Spring](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spring.md) | Reactor：`Flux.map()`、`filter()`、`flatMap()` | 数据流过连成链的算子，节点只写自己这一环，背压由 Reactor 在上下游之间传递。 | P03 |
| [Kafka](https://github.com/amwtke/x-shape/blob/master/shapes/compare/kafka.md) | Streams 的 `Topology.addSource()`、`addProcessor()`、`addSink()` | 处理过程先声明成由源、处理器、汇组成的图，运行时数据按图流过。 | P03 |
| [Node.js 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/nodejs.md) | Node 核心 `readable.pipe()`、`stream.pipeline()` | 数据一块块流过串起来的各段，段与段之间有缓冲和背压。 | P03 |
| [Spark](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spark.md) | `DAGScheduler` | 在 shuffle 边界把 RDD 图切成 stage 的 DAG，每个 stage 内的窄依赖算子流水线地按分区跑。 | P03 |
| [Python 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/python.md) | Apache Beam 的 `Pipeline`、`PCollection`、`PTransform` | 处理过程是由 PTransform 和 PCollection 连成的有向无环图，交给所选的 runner 去执行。 | P03 |
| [Elasticsearch](https://github.com/amwtke/x-shape/blob/master/shapes/compare/elasticsearch.md) | ESQL 计算引擎：`Driver`、`SourceOperator`、`Operator`、`SinkOperator`、`Page` | Driver 驱动一串算子，Page 一批一批从源算子流到汇算子。 | P03 |

<details>
<summary>全部 11 处对照：Spring 3、Kafka 1、MySQL 2、Node.js 1、Python 2、Spark 1、Elasticsearch 1（点开看）</summary>

写着「部分对应」的行，是只对上一部分，差在哪里写在同一格里。出处链接在各软件的对照页。

| 软件 | 在哪里 | 怎么对上的 | 变体 |
|---|---|---|---|
| [Spring](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spring.md) | Integration：`MessageFilter`、`AbstractMessageRouter` | 消息经 `MessageChannel` 流过过滤、路由、聚合等端点，每个端点只管一环。 | P03 |
| [Spring](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spring.md) | Batch：`ChunkOrientedStep`、`ItemReader`、`ItemWriter` | 数据按 `chunkSize` 一块块读、处理、写，块的边界和提交由框架管（6.0 起的实现类）。 | P03 |
| [Spring](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spring.md) | Reactor：`Flux.map()`、`filter()`、`flatMap()` | 数据流过连成链的算子，节点只写自己这一环，背压由 Reactor 在上下游之间传递。 | P03 |
| [Kafka](https://github.com/amwtke/x-shape/blob/master/shapes/compare/kafka.md) | Streams 的 `Topology.addSource()`、`addProcessor()`、`addSink()` | 处理过程先声明成由源、处理器、汇组成的图，运行时数据按图流过。 | P03 |
| [MySQL](https://github.com/amwtke/x-shape/blob/master/shapes/compare/mysql.md) | `RowIterator`、`TableScanIterator`、`FilterIterator`、`HashJoinIterator` | 部分对应：8.0 起查询计划是一棵迭代器树，由根向下逐层拉取行。 | P03 |
| [MySQL](https://github.com/amwtke/x-shape/blob/master/shapes/compare/mysql.md) | `Binlog Dump` 线程、I/O 线程、relay log、`replica_parallel_workers` | 主库 dump 线程发送，副本 I/O 线程写入 relay log，协调线程再分给多个 worker 并行回放。 | P03 |
| [Node.js 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/nodejs.md) | Node 核心 `readable.pipe()`、`stream.pipeline()` | 数据一块块流过串起来的各段，段与段之间有缓冲和背压。 | P03 |
| [Python 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/python.md) | Apache Beam 的 `Pipeline`、`PCollection`、`PTransform` | 处理过程是由 PTransform 和 PCollection 连成的有向无环图，交给所选的 runner 去执行。 | P03 |
| [Python 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/python.md) | PyTorch `DataLoader` 的 `num_workers`、`prefetch_factor` | 加载数据的子进程数和每个 worker 预取的批数是参数，由框架管理并行与预取。 | P03 |
| [Spark](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spark.md) | `DAGScheduler` | 在 shuffle 边界把 RDD 图切成 stage 的 DAG，每个 stage 内的窄依赖算子流水线地按分区跑。 | P03 |
| [Elasticsearch](https://github.com/amwtke/x-shape/blob/master/shapes/compare/elasticsearch.md) | ESQL 计算引擎：`Driver`、`SourceOperator`、`Operator`、`SinkOperator`、`Page` | Driver 驱动一串算子，Page 一批一批从源算子流到汇算子。 | P03 |

</details>
<!-- gen:seen:end -->

## 用起来是什么样

### 框架管什么

- 图在登记时整体检查：节点编号、连线两端、闸门前后位置都有问题就直接抛异常，应用起不来，不会等到有数据才发现。
- 分批：按声明的行数或分组键把上游数据切成一批批，业务代码拿到的永远是一批或一行。
- 缓冲和排队：节点之间由框架提供有长度上限的队列，业务代码看不到队列。
- 工作循环：读一批、交给业务代码、提交输出，失败重试，重试用完进死信，这些都不在业务代码里。
- 背压：下游队列到了高水位，上游的提交被拒绝，已经算好的结果留着，等下游降到低水位再提交，不重算。
- 并行：每个节点开几个并发实例由声明决定，业务代码按「可能被多个线程同时调用」来写即可。

### 你写什么

- 每个节点一个处理类：实现「一次一行」或「一次一批」的接口，读进来的行，往输出口发出算好的行，通常几十行。
- 一份图的声明：用 builder 列出有哪些节点、每个节点的数据源和落点、怎么连、哪里放闸门，写在一个配置类里，一般一两屏。
- 数据源和落点的描述：读哪张表、按什么键切分、写到哪张表、按哪几列做幂等写入，写在节点声明里。
- 闸门条件：某条连线要等上游全部落表后才能走，就放一道闸门；需要自定义判断时再写一个条件类。
- 节点名字：写成常量，连线和闸门引用同一个常量，避免拼错。

### 写错了谁来拦

| 写错的情况 | 谁来拦 | 内核里的做法 |
|---|---|---|
| 必须连上的端口没有连，或者两端的数据格式对不上 | `启动时校验` | 启动图时逐个端口检查：`drivers/media/mc/mc-entity.c:881` 的 `MEDIA_PAD_FL_MUST_CONNECT` 要求必连的端口有已启用的连线，`drivers/media/mc/mc-entity.c:858` 的 `link_validate` 检查两端格式 |
| 连线按名字字符串连接，名字拼错 | `运行时检查` | 内核里这一块只在运行时发现：`sound/soc/soc-dapm.c:3272` 的 `snd_soc_dapm_add_routes` 只保留最后一个错误，其余连线继续处理 |
| 新增一种节点类型，漏填它对应的顺序 | `编译器` | `sound/soc/soc-dapm.c:1781` 的 `BUILD_BUG_ON` 要求顺序表与类型枚举等长，漏填的运行期还有 `sound/soc/soc-dapm.c:1789` 的 `WARN_ONCE` |
| 节点一次处理的个数超过框架给的预算 | `运行时检查` | `net/core/dev.c:7716` 的 `netdev_err_once` 在轮询函数返回值超过预算时报错 |
| 节点自己推进游标，和框架的循环重复推进 | `运行时检查` | `fs/iomap/iter.c:90` 的 `WARN_ON_ONCE` 抓住循环体里不该改的状态 |
| 节点在多批之间保留状态，多线程共用时出错 | `只能靠评审` | 内核里也只靠约定；pipeliner 同样只在 `RowRunner` 的注释里写明，框架不检查 |
| 水位配反：高水位小于低水位 | `启动时校验` | pipeliner 在加载运行参数时拒绝（`pipeliner/.../RuntimeConfig.java:73` 的 `highWatermark`）；内核里的水位由内核自己定，没有可对照的一行 |

前三种「谁来拦」的行，落地成业务框架时应当做成 `build()` 时的检查或者测试。


## 变体：怎么选

<!-- gen:variants:begin -->
| 变体 | 什么时候用它 | 它规定了什么 | 详细 |
|---|---|---|---|
| **P03 数据流图** | 处理过程能画成数据流图的，用它。 | 把处理过程画成由节点和连线组成的图，数据一批批沿着连线流过节点。节点里只写这一环的处理，缓冲、并行、背压由框架负责。 | [源码走读](P03-pipeliner.md) |
<!-- gen:variants:end -->

## Linux 内核里

数据流图在内核里没有整体对应的东西，只有零散的片段，分布在图的声明与校验、引擎持有循环、逐跳流控三处。下表是 `shapes/existing-shapes-in-kernel.md` 第 3 章里最容易对上的几个实例。

| 内核里的对应物 | 内核里的哪一块 | 框架是谁 | 接进来的各家要写什么 |
|---|---|---|---|
| 媒体控制器的实体与链路 | `drivers/media/mc/mc-entity.c:771` 的 `__media_pipeline_start` | 媒体核心：启动时收集所有端口并逐个校验 | 各驱动声明自己的端口和连线，需要时提供 `link_validate` |
| 音频的电源路径图（DAPM） | `sound/soc/soc-dapm.c:3272` 的 `snd_soc_dapm_add_routes` | 音频核心：按路径图决定各部件的上下电 | 每块声卡写一张由「来源、去向、控件」三个字符串组成的路径表 |
| 网络过滤的钩子链 | `net/netfilter/core.c:616` 的 `nf_hook_slow` | 网络核心：按优先级依次调用钩子，按返回值决定包的去向 | 每个钩子函数返回放行、丢弃或接管的裁决码 |
| 块层的 bio 链 | `block/bio.c:381` 的 `bio_chain` | 块层核心：父请求等所有子请求都完成才算完成 | 驱动只处理自己那一段，完成时调用 `bio_endio` |
| 网络收包的轮询 | `net/core/dev.c:7890` 的 `net_rx_action` | 网络核心：持有全局预算，循环调用各网卡的轮询函数 | 每块网卡的轮询函数最多处理预算内的个数，并如实返回 |
| 发送队列的停与醒 | `include/net/netdev_queues.h:217` 的 `netif_txq_try_stop` | 网络核心：用宏固化「停、复查、醒」的内存屏障位置 | 驱动告诉它空闲描述符数和两个阈值 |
| 文件读写的区间迭代 | `fs/iomap/iter.c:61` 的 `iomap_iter` | 文件系统公共层：持有读写循环，每次问一个区间对应什么 | 每个文件系统只回答「这段区间现在对应磁盘上的什么」 |

这一章的结论：内核里这类结构与 pipeliner 相同的有两点。一是流控都是逐跳水位，高水位停、低水位醒（pipeliner 用 `commit.lua` 拒绝提交，内核多数是让调用者睡眠或停队列）。二是节点只回答局部问题，循环由框架持有，与 `iomap_iter` 同构。不同的有四点。内核的图校验在启动时、查的是相邻两端的格式是否相容，pipeliner 在定义时、查的是结构和语义。内核里图上流的多半不是成批的数据行（DAPM 流的只是电源通断）。内核把「循环体里不得做什么」写进接口并用 `WARN` 守住，pipeliner 的这类约束多在 `docs/` 里。内核的三水位里有「低水位提前唤醒后台、最低水位同步兜底」的分层，pipeliner 没有这两档，它的低水位只用来解除拒绝（`pipeliner/.../ClusterPipelineWorker.java:217-227` 的 `waitForRoom`）。

另外，网络发送队列的那组封装宏只有 18 个驱动文件在用，直接调 `netif_stop_queue(` 等函数的有 395 个，可见构形封装得对，存量迁移却很慢。每个变体各有一页源码走读，见上面「变体：怎么选」表格的最后一列。


## 对应的设计模式

<!-- gen:gof:begin -->
| 模式 | 关系 | 说明 | 业界软件里的例证 |
|---|---|---|---|
| 迭代器 Iterator | 相关 | 下游向上游一批批要数据的「拉」模式，就是迭代器接成的链。 |  |
| 组合 Composite | 相关 | 一段子图可以当成一个节点来用。 |  |

23 个模式的完整对照见 [compare/design-patterns.md](https://github.com/amwtke/x-shape/blob/master/shapes/compare/design-patterns.md)，例证的出处在各软件的对照页里。
<!-- gen:gof:end -->

## 别用错

<!-- gen:confuse:begin -->
- 和 X05 步骤链：步骤链一次处理一个请求，步骤之间没有缓冲；数据流图处理成批的数据，节点之间有队列。
- 节点之间的背压是 X13 的双水位（S27）。
<!-- gen:confuse:end -->

## 最小示意

场景是对账：读支付流水和银行流水，按订单号关联，找出金额不一致和单边缺失的记录，写入差异表。按仓库现有 API 写的示意（`PipelineGraph.builder`、`.pipeline`、`.source`、`.row`、`.sink`、`.gate`）。一个节点只有一个数据源，所以两路流水先各自落到同一张暂存表，闸门等两路都落完，再由第三个节点按订单号汇总比较。

下面是示意，没有编译过，类名和方法名都不是定稿。要能照抄、实际跑过的骨架，看 [数据分批流过几道工序](https://github.com/amwtke/x-shape/blob/master/archs/pipeliner/x9/P03-batch-graph.md)。

```java
public PipelineGraph reconGraph() {
    return PipelineGraph.builder("recon")
        .pipeline(PAY, p -> p                       // 第一路：支付流水
            .source(JdbcSources.mysql("mysql").table("pay_flow").columns("order_no", "amount")
                    .hashSplit("order_no", 8).orderBy("order_no").build())
            .row(PayStageRunner.class)              // 只补一列 side=PAY
            .sink(STAGE).chunkRows(5000))
        .pipeline(BANK, p -> p                      // 第二路：银行流水
            .source(JdbcSources.mysql("mysql").table("bank_flow").columns("order_no", "amount")
                    .hashSplit("order_no", 8).orderBy("order_no").build())
            .row(BankStageRunner.class)             // 只补一列 side=BANK
            .sink(STAGE).chunkRows(5000))
        .pipeline(DIFF, p -> p                      // 第三路：按订单号关联后比较
            .source(JdbcSources.mysql("mysql").dataset("recon_stage")
                    .query("select order_no, max(case when side='PAY' then amount end) pay_amt, "
                         + "max(case when side='BANK' then amount end) bank_amt "
                         + "from recon_stage group by order_no").noSplit().build())
            .row(DiffRunner.class)
            .sink(JdbcSinks.mysql("mysql").table("recon_diff").upsertKeys("order_no")
                    .versionColumn("pg_version").build()))
        .gate("staged", Gates.barrier(), g -> g.after(PAY, BANK).before(DIFF))  // 两路都落表才放行
        .build();
}

public final class DiffRunner implements RowRunner {   // 无状态，可被多线程共用
    public void process(Row row, Collector out, RunContext ctx) {
        BigDecimal pay = row.getDecimal("pay_amt"), bank = row.getDecimal("bank_amt");
        String kind = pay == null ? "ONLY_BANK" : bank == null ? "ONLY_PAY"
                    : pay.compareTo(bank) != 0 ? "AMOUNT_DIFF" : null;
        if (kind != null) out.emit(Row.of("order_no", row.getString("order_no"),
                "pay_amt", pay, "bank_amt", bank, "kind", kind));   // 一致的订单不输出
    }
}
```

其中 `PAY`、`BANK`、`DIFF` 是节点名常量，`STAGE` 是指向 `recon_stage` 的落点，两个暂存节点共用同一个数据集名，写法与仓库里 `nd_final` 被两个节点共用相同。

- **框架规定死的**：分批和并行、节点之间的队列与背压、失败重试与死信、读一批处理一批再提交的循环，业务代码都碰不到；闸门放行之前，`DIFF` 不会开始读。
- **业务自由填的**：每个节点读哪张表、怎么切分、写到哪里；`DiffRunner` 里「什么算不一致」的判断；差异类型的名字。数据都放在 `Row` 里传，不引入别的载体。
- **build() 会拒绝的**：节点编号为空、重复或含冒号；连线或闸门引用了不存在的节点（`PipelinerException`）；给已经有数据源的 `DIFF` 再连一条上游连线、连线成环、闸门前后两端落在同一段连通的连线上（登记时由 `Planner` 抛 `PlanException`，应用起不来）。
