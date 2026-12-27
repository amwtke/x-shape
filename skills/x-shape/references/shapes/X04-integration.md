<!-- 由 tools/build_skill.py 从 shapes/X04-integration.md 生成，不要手改。原文：https://github.com/amwtke/x-shape/blob/master/shapes/X04-integration.md -->

# X04 对接：各家不一样，先抹平再处理

<!-- gen:head:begin -->
> **回答的问题**：外面有许多家（渠道、设备、客户端版本），格式、能力、版本各不相同，核心逻辑怎样只写一遍？
> **变体**：[S07 中立中间表示](S07-neutral-ir.md)、[S06 能力协商与回退](S06-capability-negotiation.md)、[S29 可扩展接口契约](S29-extensible-contract.md)
> **对应的设计模式**：适配器（直接）；外观（部分）
> **也叫**：规范数据模型（Canonical Data Model）、防腐层（DDD）、内容协商、向后兼容、向前兼容、polyfill
<!-- gen:head:end -->

## 这个构形是什么

<!-- gen:what:begin -->
在边界上把差异抹平：格式不同就各自翻译成同一种内部表示；能力不同就先协商、缺的由框架兜底；版本不同就让接口只增不改、新老互相读得懂。核心逻辑只面对抹平之后的样子。

**生活里的例子**

- 国际会议的同声传译：各国发言先译成工作语言。
- 出国带的转换插头。
- 点菜时先问「有没有这个，没有就换那个」。

**业务里的例子**

- 各渠道订单统一成标准订单。
- 某渠道不支持部分退款，就转人工流程。
- 老版本 App 不认识新加的字段。
- 各银行的对账文件格式不同。

**业务文档里出现这些说法，就该想到它**：「标准化」「统一模型」「兼容老版本」「降级」「不支持时」「各家格式不同」
<!-- gen:what:end -->

> **机器能检查的描述**：[formal/X04-integration.md](https://github.com/amwtke/x-shape/blob/master/formal/X04-integration.md)。这个构形的规则在那里写成了检查器能跑的形式，和编程语言无关；落地时要定哪几件事、每种选择会有什么后果，也在那一页。

## 来历

这个构形是从 Linux 内核里的网络子系统（管网卡和网络协议的那一部分）、iomap（文件系统和磁盘之间统一「这一段数据在磁盘哪里」的那一层）、virtio（虚拟机和宿主机之间的标准设备接口）、系统调用层（用户程序进内核的入口）和 netlink（内核和用户程序之间传网络配置的通道）里总结出来的。这些地方都面对同一件事：外面有很多家，各自的格式、能力、版本不一样，核心代码不想为每一家各写一遍。三个变体都直接取自内核，没有来自作者自己仓库的。

| 取自哪个系统 | 它在那里解决什么问题 | 总结成了哪个变体 |
|---|---|---|
| 网络规则卸载 `net/sched/cls_flower.c:463` | tc、nft 等多个前端的规则，都要交给几十种网卡驱动，不想让驱动认识每一种前端 | S07 中立中间表示 |
| 文件系统块映射 `fs/iomap/iter.c:61` | 各文件系统存数据的方式不同，读写循环却想只写一份 | S07 中立中间表示 |
| 网络设备特性 `net/core/dev.c:11003` | 各网卡支持的功能不一样，缺的功能要由内核补上，上层不想逐个网卡判断 | S06 能力协商与回退 |
| virtio 握手 `drivers/virtio/virtio.c:305-309` | 驱动和设备各自能做的事不同，要在连接时商量出双方都会的那一部分 | S06 能力协商与回退 |
| 系统调用的参数结构 `include/linux/uaccess.h:394-416` | 系统调用的参数以后一定会加字段，新老程序要能并存 | S29 可扩展接口契约 |
| 网络消息的属性规则 `net/netlink/genetlink.c:1132` | 老命令的宽松行为要保留，新命令又想从一开始就严格校验 | S29 可扩展接口契约 |

它不是某个子系统的特例：按规格卡的统计，S07 在 5 个独立子系统里出现，S06 在 5 个，S29 至少 6 个；这些子系统互不相干，却长成了同一个样子。逐个变体的细节见下面「Linux 内核里」一节。

## 使用场景

需求里说「外面有很多家，各家格式、能力或版本不一样，内部只想处理一种」，就该想到先在边界上抹平。

- **多渠道订单统一（S07）**。需求写「订单来自 App、小程序、开放平台和线下门店，后面的履约只处理一种订单」。不用它时，履约代码里到处是 `if (channel == ...)`，每接一个渠道，整条链路都要改。用了之后，框架规定每笔订单都先翻译成标准订单再进履约，标准订单由框架拥有、字段只增不改；业务每个渠道只写一个翻译器。以后加一个渠道，加一个翻译器，履约不动。

- **支付渠道的部分退款（S06）**。需求写「有的渠道不支持部分退款，不支持时由平台改成整单退款再重新收款」。不用它时，退款代码按渠道分支，兜底做法散落在好几处。用了之后，各渠道声明自己支持哪些功能，框架求交集，不支持的统一走唯一的兜底出口；业务调用方不判断是哪一家。以后某渠道升级、开始支持了，改它的能力声明即可；Spring 的 `ContentNegotiationManager` 也是先求交集、没有交集就报错。

- **多家银行的对账文件（S07）**。需求写「各银行的对账文件格式不同，清算只对一种格式的流水」。不用它时，清算逻辑里夹着各家的列顺序和状态码，银行一改格式就要动清算。用了之后，框架定下标准流水和固定的检查流程，翻译时标准流水里没有对应物的内容带原因拒绝，不会悄悄丢掉；业务每家银行写一个解析器。以后新增一家银行，只加一个解析器；Spring 把各数据库的错误码翻译成同一套 `DataAccessException`，也是这样把差异挡在边界外。

- **物流商和仓库的对接（S07）**。需求写「接入多家物流商，下游仓库系统有的做不了加急，做不了要明确拒绝，不能悄悄少做」。不用它时，来源和下游两边直接互连，来 N 家物流、接 M 个下游就要写 N 乘 M 个对接。用了之后，两边都只和标准运单打交道，下游表达不了的情况返回带原因的拒绝；业务写每个来源的翻译器、每个下游的出口适配器。两边增长互不影响。

- **开放接口的长期兼容（S29）**。需求写「对外开放的接口要长期兼容，老客户端不能因为我们加了字段就坏掉」。不用它时，每次加字段都要拉着所有客户端一起升级，或者悄悄忽略不认识的参数，出了问题查不出来。用了之后，框架统一执行规则：新版只追加字段并带缺省值，保留字段必须为空，不认识的标志一律拒绝。业务每一版写一行字段声明；Spring 的 `Jackson2ObjectMapperBuilder` 默认忽略多发的字段，是同一个方向的做法。

- **消息体新老版本并存（S29）**。需求写「生产方和消费方不会同时升级，新老版本会并存很久」。不用它时，改一次消息格式就得协调所有消费方同一天上线。用了之后，消息的每一版只往后加字段，新字段缺省值等于旧行为，消费方能识别自己认识到哪一版。以后加字段，在末尾追加一行，老消费方照常运行。

- **商户功能开通与设备能力（S06）**。需求写「商户想开某个功能，要看渠道是否支持、合同是否允许、上级商户是否放开」「新固件的设备才支持远程升级」。不用它时，开通判断写成一长串 `if`，设备型号也混在业务代码里。用了之后，各方把能力声明成数据，框架求交集得出这次实际能用哪些功能，能力变化时重新计算并通知相关模块。以后加一项功能，加一个能力常量；Spring Boot 的 `@ConditionalOnClass` 按 classpath 上有什么就启用什么，思路相近。

**不适合的场景**

- 只有一种来源或一种去向，没有多对多，不需要中间层，直接写一个适配器就够。
- 只需要每一家各填一组操作、没有统一的数据表示，用 X01 的接口表（S01）。
- 对方的字段是一张数据字典，要逐字段解析和校验，用 X03 的声明式字段表（S28）。
- 事先不知道对方行不行，试了失败才换更重的做法，用 X07 的升级阶梯（S12）；S06 是事先就知道对方不支持。

## 你早就见过它

<!-- gen:seen:begin -->
**Linux 内核里**：`flow_rule`、网卡特性位 `NETIF_F_*`、`copy_struct_from_user`。详见下面「Linux 内核里」一节。

**业界软件里最常见的几处**（每一行都对照官方文档或官方源码核对过）：

| 软件 | 在哪里 | 怎么对上的 | 变体 |
|---|---|---|---|
| [Spring](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spring.md) | `DataAccessException`、`SQLErrorCodeSQLExceptionTranslator` | 各数据库各异的 SQL 错误码被翻译成同一套 `DataAccessException` 体系，业务只面对这一套。 | S07 |
| [Kafka](https://github.com/amwtke/x-shape/blob/master/shapes/compare/kafka.md) | `ApiVersionsRequest` | 客户端连上后先问 broker 支持的各 API 版本，选双方都支持的最高版本，没有就报错。 | S06 |
| [Redis](https://github.com/amwtke/x-shape/blob/master/shapes/compare/redis.md) | `HELLO 3` | 客户端请求 RESP3，服务端不支持该版本就回 `-NOPROTO`，连接留在 RESP2。 | S06 |
| [Kafka](https://github.com/amwtke/x-shape/blob/master/shapes/compare/kafka.md) | Connect 的 `Converter`、`Schema`、`SourceRecord` | 外部系统的数据先变成 Connect 的中立记录，Converter 再负责与字节互转。 | S07 |
| [Node.js 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/nodejs.md) | Node-API（`node_api.h`、`NAPI_VERSION`） | 扩展声明要用的 Node-API 版本，已编译的扩展在后续大版本上免重新编译。 | S29 |
| [Elasticsearch](https://github.com/amwtke/x-shape/blob/master/shapes/compare/elasticsearch.md) | REST 兼容头 `Accept: application/vnd.elasticsearch+json;compatible-with=8` | 老客户端带兼容头，服务端按上一个大版本的格式收发。 | S29 |

<details>
<summary>全部 31 处对照：Spring 3、Spring Boot 3、Redis 3、Kafka 3、MySQL 3、Node.js 5、Python 4、Spark 3、Elasticsearch 4（点开看）</summary>

写着「部分对应」的行，是只对上一部分，差在哪里写在同一格里。出处链接在各软件的对照页。

| 软件 | 在哪里 | 怎么对上的 | 变体 |
|---|---|---|---|
| [Spring](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spring.md) | `DataAccessException`、`SQLErrorCodeSQLExceptionTranslator` | 各数据库各异的 SQL 错误码被翻译成同一套 `DataAccessException` 体系，业务只面对这一套。 | S07 |
| [Spring](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spring.md) | `ContentNegotiationManager`、`HttpMediaTypeNotAcceptableException` | 请求想要的类型与转换器能产出的求交集，没有交集就抛该异常，对应 HTTP 406。 | S06 |
| [Spring](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spring.md) | `Jackson2ObjectMapperBuilder`（7.0 起弃用待删） | 构建器默认关闭 `FAIL_ON_UNKNOWN_PROPERTIES`，对方多发的字段被忽略，接口加字段不打坏老接收方。 | S29 |
| [Spring Boot](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spring-boot.md) | `@ConditionalOnClass`、`@ConditionalOnMissingBean` | classpath 上有什么就启用什么；用户没自己定义的 bean 由默认配置兜底。 | S06 |
| [Spring Boot](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spring-boot.md) | 宽松绑定（Relaxed Binding） | 环境变量、命令行、配置文件里写法不同的同一个属性，按宽松规则对到同一个 bean 属性上再绑定。 | S07 |
| [Spring Boot](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spring-boot.md) | `spring-boot-properties-migrator`、元数据 `deprecation` 的 `replacement` | 部分对应：改名的配置项由迁移模块在运行时临时映射，并在启动时打印诊断。 | S29 |
| [Redis](https://github.com/amwtke/x-shape/blob/master/shapes/compare/redis.md) | `HELLO 3` | 客户端请求 RESP3，服务端不支持该版本就回 `-NOPROTO`，连接留在 RESP2。 | S06 |
| [Redis](https://github.com/amwtke/x-shape/blob/master/shapes/compare/redis.md) | `REPLCONF capa eof capa psync2`、`PSYNC` | 副本先声明自己的能力；增量同步条件不满足时主节点回 `+FULLRESYNC`，退回全量同步。 | S06 |
| [Redis](https://github.com/amwtke/x-shape/blob/master/shapes/compare/redis.md) | RDB 文件头 `REDIS` 加四位版本号 | 加载时读出版本号，高于自己认识的 `RDB_VERSION` 就拒绝加载，低版本照常读。 | S29 |
| [Kafka](https://github.com/amwtke/x-shape/blob/master/shapes/compare/kafka.md) | `ApiVersionsRequest` | 客户端连上后先问 broker 支持的各 API 版本，选双方都支持的最高版本，没有就报错。 | S06 |
| [Kafka](https://github.com/amwtke/x-shape/blob/master/shapes/compare/kafka.md) | 灵活版本 `flexibleVersions` 与 tagged fields（KIP-482） | 可以给请求加 tagged 字段而不升版本，不认识的接收方会忽略它。 | S29 |
| [Kafka](https://github.com/amwtke/x-shape/blob/master/shapes/compare/kafka.md) | Connect 的 `Converter`、`Schema`、`SourceRecord` | 外部系统的数据先变成 Connect 的中立记录，Converter 再负责与字节互转。 | S07 |
| [MySQL](https://github.com/amwtke/x-shape/blob/master/shapes/compare/mysql.md) | `CLIENT_PROTOCOL_41`、`CLIENT_DEPRECATE_EOF` | 部分对应：握手时服务器发出自己的 capability flags，客户端回复自己要用的位，据此决定协议细节。 | S06 |
| [MySQL](https://github.com/amwtke/x-shape/blob/master/shapes/compare/mysql.md) | `handler::cond_push()`、`table_flags()` | 引擎用 table_flags 声明能力，cond_push 返回引擎处理不了的剩余条件，由 SQL 层自己过滤。 | S06 |
| [MySQL](https://github.com/amwtke/x-shape/blob/master/shapes/compare/mysql.md) | `Format_description_event` | binlog 开头的这个事件记录写入方版本和各事件的头长度，读的一方据此解析不同版本写的日志。 | S29 |
| [Node.js 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/nodejs.md) | Express `req.accepts()`、`res.format()` | 按请求的 Accept 头和服务端备好的格式协商，挑一个都认的。 | S06 |
| [Node.js 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/nodejs.md) | Node 核心 `tls.createServer()` 的 `ALPNProtocols` | 双方各报自己支持的协议，在一条 TLS 连接上协商出共用的那个。 | S06 |
| [Node.js 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/nodejs.md) | Node-API（`node_api.h`、`NAPI_VERSION`） | 扩展声明要用的 Node-API 版本，已编译的扩展在后续大版本上免重新编译。 | S29 |
| [Node.js 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/nodejs.md) | Node 核心 Stream 与 `Buffer` | 部分对应：流只处理字符串、`Buffer`、`TypedArray`，各模块共用这套表示。 | S07 |
| [Node.js 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/nodejs.md) | ESTree（JavaScript 语法树规范） | 部分对应：社区标准的语法树格式，供解析、转换、检查类工具共用。 | S07 |
| [Python 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/python.md) | WSGI（PEP 3333）与 ASGI 规范 | 部分对应：服务器与应用之间有一套中立的标准接口，任何遵守它的服务器可以配任何框架。 | S07 |
| [Python 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/python.md) | DB-API 2.0（PEP 249） | 部分对应：各数据库驱动对外提供同一套 `connect()` 和 `cursor()` 接口，上层代码只面对这一种。 | S07 |
| [Python 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/python.md) | Django `BaseDatabaseFeatures` 的 `can_return_rows_from_bulk_insert` 等标志 | 每个后端用标志声明自己的能力，ORM 按标志决定走哪条路，例如 `bulk_create()` 是否取回主键。 | S06 |
| [Python 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/python.md) | 标准库 `pickle` 的协议版本（`HIGHEST_PROTOCOL`、`DEFAULT_PROTOCOL`） | 部分对应：协议版本只增不改，读取时自动识别版本，新版本读得了旧协议，旧版本读不了新协议。 | S29 |
| [Spark](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spark.md) | `SupportsPushDownFilters.pushFilters()` | 数据源收下能处理的过滤条件，返回扫描之后仍需由 Spark 再求值的那部分。 | S06 |
| [Spark](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spark.md) | `SupportsPushDownRequiredColumns.pruneColumns()` | 数据源实现哪个下推接口，就表示它支持哪种下推，这里是只读需要的列。 | S06 |
| [Spark](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spark.md) | Parquet 数据源选项 `mergeSchema` | 部分对应：不同时期写出的 Parquet 文件字段有增减，读的时候合并成一个 schema。 | S29 |
| [Elasticsearch](https://github.com/amwtke/x-shape/blob/master/shapes/compare/elasticsearch.md) | `XContentType`（`JSON`、`SMILE`、`YAML`、`CBOR`） | 四种格式走同一套 XContent 解析和生成接口，上层不关心请求是哪种。 | S07 |
| [Elasticsearch](https://github.com/amwtke/x-shape/blob/master/shapes/compare/elasticsearch.md) | `GET _field_caps` | 部分对应：返回各索引里每个字段的类型、可否搜索、可否聚合，调用方据此决定怎么查。 | S06 |
| [Elasticsearch](https://github.com/amwtke/x-shape/blob/master/shapes/compare/elasticsearch.md) | `TransportVersion`、`TransportHandshaker` | 握手时双方交换最大版本，之后整条连接用 min(本地, 对端) 的版本收发。 | S06 |
| [Elasticsearch](https://github.com/amwtke/x-shape/blob/master/shapes/compare/elasticsearch.md) | REST 兼容头 `Accept: application/vnd.elasticsearch+json;compatible-with=8` | 老客户端带兼容头，服务端按上一个大版本的格式收发。 | S29 |

</details>
<!-- gen:seen:end -->

## 用起来是什么样

### 框架管什么

- 统一的入口和固定的流程：任何一家的数据进来，都先经过「翻译、检查、交给核心逻辑」这条路，业务代码绕不过去。（S07）
- 标准订单、标准支付单这类统一对象由框架这一侧拥有，字段只增不改；核心逻辑和下游只能读它，看不到任何一家的原始报文。（S07）
- 翻译时发现标准对象里没有对应物的内容，框架带着原因拒绝，不会悄悄丢掉一部分。（S07）
- 求「这一次能用哪些功能」的交集、依赖规则的修正、能力变了以后重新计算并发通知，都由框架做。（S06）
- 对方不支持某项功能时，兜底只有一个出口，由框架统一调用；业务调用方不判断是哪一家。（S06）
- 接口定义的演进规则由框架统一执行：补缺省值、拒绝不认识的标志、检查保留字段为空、分界点之后严格校验。（S29）

### 你写什么

- 每一家渠道一个翻译器，只做「这一家的报文变成标准对象」，一般一个类、几十行。（S07）
- 标准对象的定义和它支持的动作枚举，例如 `OrderAction`，每个动作在主流程里要有自己的处理。（S07）
- 每个下游一个出口适配器，只读标准对象；表达不了的情况返回带原因的拒绝，不要近似着做。（S07）
- 每家渠道一份能力声明：支持哪些功能（枚举里的常量）、数值上限（单笔限额之类），写在启动配置或一个声明类里。（S06）
- 每项功能一个原生实现和至多一个兜底实现，例如部分退款不支持时改成整单退款再重新收款。（S06）
- 接口的每一版写成一行字段声明，只追加，新字段带缺省值，缺省值等于旧行为。（S29）

### 写错了谁来拦

| 写错的情况 | 谁来拦 | 内核里的做法 |
|---|---|---|
| 翻译器返回了渠道自己的对象，没有转成标准对象（S07） | 编译器 | 驱动回调拿到的是 `flow_rule`（`include/net/flow_offload.h:441-444`），来源私有结构不进回调签名 |
| 接口新版把字段插在中间，或者改了已发布版本的大小（S29） | 编译器 | `kernel/fork.c:2806-2812` 用 `BUILD_BUG_ON` 把每一版的 `CLONE_ARGS_SIZE_VER0` 到 `VER2` 钉死 |
| 标准对象里新增了一个动作，却没有对应的软件实现（S07） | 启动时校验 | 内核里也只靠约定：`net/sched/act_gact.c:249` 的 `FLOW_ACTION_DROP` 有软件 gact 对应，全靠人保证 |
| 渠道声明了某项功能，却没有对应的原生实现（S06） | 启动时校验 | `ethtool_check_ops` 在声明了 `set_coalesce` 却没有 `supported_coalesce_params` 时拒绝注册（`net/ethtool/common.c:924`） |
| 翻译时遇到标准对象表达不了的内容，悄悄丢掉（S07） | 运行时检查 | 动作没有 `offload_act_setup` 时返回 `-EOPNOTSUPP` 并写明原因（`net/sched/cls_api.c:3855-3862`） |
| 请求里带了接口不认识的标志（S29） | 运行时检查 | `fs/open.c:1201` 的 `flags & ~VALID_OPEN_FLAGS` 直接 `-EINVAL` |
| 业务代码里写了「如果是某某渠道就怎样」的分支（S06） | 只能靠评审 | 内核里也只靠约定：驱动只填 `supported_coalesce_params`（`drivers/net/ethernet/intel/e1000/e1000_ethtool.c:1863`），没有机器检查谁在驱动里另写了分支 |

这张表里「编译器」「启动时校验」「运行时检查」三类的行，落地成业务框架时，应当做成 `build()` 时的检查或者测试。

## 变体：怎么选

<!-- gen:variants:begin -->
先回答这个问题：**哪里不一样？**

| 变体 | 什么时候用它 | 它规定了什么 | 详细 |
|---|---|---|---|
| **S07 中立中间表示** | 格式不一样：各家先翻译成同一种内部表示。 | 外面各家的格式先各自翻译成同一种内部表示，核心逻辑只认这一种；新增一家只加一个翻译器。 | [规格卡](S07-neutral-ir.md) · [源码走读](https://github.com/amwtke/x-shape/blob/master/shapes/examples/S07-neutral-ir.md) |
| **S06 能力协商与回退** | 能力不一样：各自声明支持什么，求交集，缺的由框架兜底。 | 各方声明自己支持什么，框架求交集定出这次用哪些功能；对方不支持的，由框架用通用办法兜底，或者明确降级。 | [规格卡](S06-capability-negotiation.md) · [源码走读](https://github.com/amwtke/x-shape/blob/master/shapes/examples/S06-capability-negotiation.md) |
| **S29 可扩展接口契约** | 版本不一样：接口只增不改，新老两边都读得懂对方。 | 接口的数据结构只在末尾加字段，不改不删；新老两边通过长度或版本号知道对方认识到哪儿，多出来的部分要么是零，要么明确拒绝。 | [规格卡](S29-extensible-contract.md) · [源码走读](https://github.com/amwtke/x-shape/blob/master/shapes/examples/S29-extensible-contract.md) |
<!-- gen:variants:end -->

## Linux 内核里

这个构形在内核里很常见：S07 的网络规则卸载有至少 4 个前端和 40 个驱动 .c 共用一份 `flow_rule`，S06 的网络设备特性在 65 个 .c 里有 `.ndo_fix_features`，S29 的 `copy_struct_from_user(` 被 28 个 .c 直接调用（以上数字都是本次 `rg` 复核过的）。

| 变体 | 内核里的哪一块 | 框架是谁 | 接进来的各家要写什么 |
|---|---|---|---|
| S07 | 网络规则卸载（tc、nft 到网卡） | `net/sched/cls_flower.c:463` 的 `fl_hw_replace_filter` 把各前端的规则翻译成统一的 `flow_rule` | 前端写翻译，网卡驱动只读 `flow_rule`，不认识任何前端 |
| S07 | 文件系统的块映射 | `fs/iomap/iter.c:61` 的 `iomap_iter` 持有读写循环 | 每个文件系统只回答「这一段在磁盘哪里」，如 `fs/ext4/inode.c:3837` 的 `ext4_iomap_ops` |
| S07 | 设备描述（设备树、ACPI、软件节点） | `include/linux/fwnode.h` 里统一的 `fwnode_operations` 查询 | 三种描述各填一张表，如 `drivers/of/property.c:1640` 的 `of_fwnode_ops`，驱动只调统一查询 |
| S06 | 网络设备特性 | `net/core/dev.c:11003` 的 `__netdev_update_features` 求生效集合，`:4019` 的 `validate_xmit_skb` 统一兜底 | 网卡驱动声明自己支持的功能位，缺的功能由内核软件补上 |
| S06 | virtio 握手 | `drivers/virtio/virtio.c:305-309` 取驱动和设备双方的 `features_array` 交集 | 驱动列出自己用到的功能，设备列出自己提供的功能 |
| S06 | 网卡参数能力 | `net/ethtool/coalesce.c:361-373` 统一拒绝不支持的参数 | 驱动只填一个掩码 `supported_coalesce_params`，见 `drivers/net/ethernet/intel/e1000/e1000_ethtool.c:1863` |
| S29 | 系统调用的参数结构 | `include/linux/uaccess.h:394-416` 的助手函数补零或验零 | 每个系统调用定义各版的大小常量，如 `kernel/fork.c:2806-2812` 的 `CLONE_ARGS_SIZE_VER0` |
| S29 | 网络消息的属性规则 | `net/netlink/genetlink.c:1132` 前后分界，之后的命令严格校验 | 每个协议族声明自己的分界点，如 `net/wireless/nl80211.c:19179` |

每个变体各有一页源码走读，见上面「变体：怎么选」表格的最后一列。

## 对应的设计模式

<!-- gen:gof:begin -->
| 模式 | 关系 | 说明 | 业界软件里的例证 |
|---|---|---|---|
| 适配器 Adapter | 直接 | S07 里每一家一个适配器，把自己的格式转成统一的。 | [Spring](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spring.md)：`DataAccessException`、`SQLErrorCodeSQLExceptionTranslator`<br>[Kafka](https://github.com/amwtke/x-shape/blob/master/shapes/compare/kafka.md)：Connect 的 `Converter`、`Schema`、`SourceRecord`<br>[Elasticsearch](https://github.com/amwtke/x-shape/blob/master/shapes/compare/elasticsearch.md)：`XContentType`（`JSON`、`SMILE`、`YAML`、`CBOR`） |
| 外观 Facade | 部分 | 抹平之后对内只露一个统一的入口。 |  |

23 个模式的完整对照见 [compare/design-patterns.md](https://github.com/amwtke/x-shape/blob/master/shapes/compare/design-patterns.md)，例证的出处在各软件的对照页里。
<!-- gen:gof:end -->

## 别用错

<!-- gen:confuse:begin -->
- 和 X01 插件：几乎总是一起用。X01 解决「多家怎么接」，X04 解决「接进来的东西怎么变成一个样」。
- S06 和 X07 的升级阶梯（S12）：S06 是事先知道对方不支持，换一条路；S12 是试了失败以后换更重的手段。
<!-- gen:confuse:end -->

## 最小示意

场景：淘宝、京东、自有商城三家的订单格式不同，各写一个翻译器转成标准订单，履约逻辑只认标准订单（S07）；各渠道声明自己支持的能力，不支持的由框架走统一的兜底流程（S06）。

下面是示意，没有编译过，类名和方法名都不是定稿。

```java
enum Channel { TAOBAO, JD, OWN_SHOP }
enum Capability { PARTIAL_REFUND }                       // 业务名只在枚举里出现一次

// 标准订单：不可变，字段只增不改（S07）
record StandardOrder(String orderNo, Channel channel, long amountCents, List<Line> lines) {}

OrderHub<OrderCtx> hub = OrderHub.builder()
    .channel(Channel.TAOBAO,   TaobaoTranslator::toStandard,  Capability.PARTIAL_REFUND)
    .channel(Channel.JD,       JdTranslator::toStandard)                   // 京东不声明
    .channel(Channel.OWN_SHOP, OwnShopTranslator::toStandard, Capability.PARTIAL_REFUND)
    .fulfil(ctx -> warehouse.ship(ctx.order()))          // 履约只认标准订单
    .operation(Capability.PARTIAL_REFUND,
        ctx -> channelClient.partialRefund(ctx.order(), ctx.amount()),  // 原生实现
        ctx -> refundAllThenRecharge(ctx.order(), ctx.amount()))        // 兜底，唯一出口
    .build();                                            // 定义有错在这里抛出

hub.accept(Channel.JD, rawJson, ctx);                    // 翻译、检查、履约，流程由框架持有
hub.execute(Channel.JD, Capability.PARTIAL_REFUND, ctx); // 业务不判断渠道，京东自动走兜底
```

- **框架规定死的**：每笔订单都先翻译成 `StandardOrder` 再进履约；求渠道声明与能力的交集，没声明的能力统一走兜底，兜底只有 `execute` 这一个出口；翻译表达不了的内容带原因拒绝。接口版本兼容（S29）的做法一样：标准订单的字段每版只追加、带缺省值，渠道报文里不认识的标志一律拒绝，不在这段代码里展开。
- **业务自由填的**：每家一个翻译器、一个履约回调、每项能力的原生和兜底两个回调、各渠道声明了哪些 `Capability`。履约和兜底里的业务写法由业务代码自己定。
- **build() 会拒绝的**：某个渠道没有翻译器；同一项能力登记了两个兜底，或者一个兜底也没有又没标明「缺失则拒绝」；翻译器的返回类型不是 `StandardOrder`；渠道声明了枚举里没有的能力。
