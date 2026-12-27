<!-- 由 tools/build_skill.py 从 shapes/X01-plugin.md 生成，不要手改。原文：https://github.com/amwtke/x-shape/blob/master/shapes/X01-plugin.md -->

# X01 插件：一个接口，多家实现，按规则选一家

<!-- gen:head:begin -->
> **回答的问题**：同一件事有多种做法或多个提供方，怎样接进来，每次用哪一个？
> **变体**：[S01 接口表](S01-ops-table.md)、[S02 注册与匹配表](S02-registry-match-table.md)、[S03 可切换策略](S03-switchable-policy.md)、[S04 认领链](S04-claim-chain.md)
> **对应的设计模式**：策略、责任链（直接）；工厂方法、桥接、模板方法、访问者、迭代器（部分）
> **也叫**：SPI（服务提供者接口）、驱动（driver）、适配器（常和 X04 一起出现）、遍历回调（Java 的 `Files.walkFileTree`）
<!-- gen:head:end -->

## 这个构形是什么

<!-- gen:what:begin -->
框架定一个接口，各家各写一份实现并登记在册；每次请求来了，框架按固定的规则选出一家，只通过接口调用它。加一家只加一份实现，不改调用方。

**生活里的例子**

- 墙上的插座和各家的电器：插座定规格，电器各家造，插上就能用。
- 打车平台接入多家运力：乘客下一次单，平台按规则派给其中一家。
- 医院挂号：按科室把病人分给对应的医生。

**业务里的例子**

- 多个支付渠道、多家物流商、多家短信供应商。
- 同一份数据导出成 Excel、PDF、CSV。
- 密码、短信、扫码、第三方账号几种登录方式。
- 不同国家或地区的税费算法。

**业务文档里出现这些说法，就该想到它**：「多渠道」「多供应商」「多种方式」「可替换」「按类型分别处理」「适配不同的」
<!-- gen:what:end -->

> **机器能检查的描述**：[formal/X01-plugin.md](https://github.com/amwtke/x-shape/blob/master/formal/X01-plugin.md)。这个构形的规则在那里写成了检查器能跑的形式，和编程语言无关；落地时要定哪几件事、每种选择会有什么后果，也在那一页。

## 来历

这个构形是从 Linux 内核里几个「一个接口、多家实现」的地方总结出来的：VFS（内核里给所有文件系统定统一接口的那一层）、驱动模型（把设备和驱动配对的那一层）、网络排队规则 qdisc（决定数据包按什么顺序发出去的模块）、TCP 拥塞控制（决定发包快慢的算法）、可执行格式识别（运行程序时判断它是哪种文件格式）。四个变体都直接来自内核，没有来自作者自己仓库的。

| 取自哪个系统 | 它在那里解决什么问题 | 总结成了哪个变体 |
|---|---|---|
| VFS 文件系统 `file_operations`（`include/linux/fs.h:1926`） | 几十种文件系统都要被同一套读写调用使用，调用方不想知道对面是谁 | S01 接口表 |
| 驱动模型 `really_probe`（`drivers/base/dd.c:667`） | 设备出现时，要从一大堆驱动里找到认识它的那个，驱动自己只管声明「我认识哪些」 | S02 注册与匹配表 |
| 网络 qdisc `register_qdisc`（`net/sched/sch_api.c:133`） | 排队算法按名字登记，用到时才加载，名字不能重复 | S02 注册与匹配表 |
| TCP 拥塞控制 `tcp_set_congestion_control`（`net/ipv4/tcp_cong.c:412`） | 多种发包算法并存，由管理员或程序按名字切换，同一时刻一个连接只用一种 | S03 可切换策略 |
| IO 调度器 `elevator_switch`（`block/elevator.c:562`） | 磁盘请求的排序算法有好几种，运行中可以换 | S03 可切换策略 |
| 可执行格式识别 `search_binary_handler`（`fs/exec.c:1645-1676`） | 运行一个文件时事先不知道它是哪种格式，只能让各格式的处理器挨个看 | S04 认领链 |

它不是某一个子系统的特例：S01 在 10 个以上独立子系统里出现，S02 在 9 个，S03 在 9 个，S04 在 6 个，规格卡给的置信度都是「高」。更早的源头：用函数指针表隔开调用方和实现方的做法，在 1975 年的 Unix 第六版设备表里就有，见 [compare/linux-and-industry.md](https://github.com/amwtke/x-shape/blob/master/shapes/compare/linux-and-industry.md)。逐个变体的细节见下面「Linux 内核里」一节。

## 使用场景

需求里出现「同一件事有好几家（几种）做法，还会继续加」，就该想到插件。

- **支付渠道接入（S01、S02）**。需求写「首批接支付宝、微信、银联，后面还会接更多渠道，下单、查询、退款每家都要有」。不用插件时，主流程里是一串 `if (channel == ...)`，加一家要改主流程，漏写退款也要等到有人退款才发现。用了之后框架定下哪几个操作必填、哪个可选，渠道编码到实现的查表只在一处；业务只写一个渠道实现类并登记一行，缺了必填操作在启动时就报错。以后加渠道，只加一个类和一行登记。

- **多租户的计价或限流算法（S03）**。需求写「运营在后台能把某个租户的计价改成阶梯价，出问题要能一键换回标准算法」。不用插件时算法选择散在各个业务方法里，改一次要发一次版。用了之后各算法登记在册、全局同一时刻只有一个生效，切换入口和失败回滚由框架管，业务只写算法本身并起一个唯一的名字。以后加新算法，只加一个实现并登记名字，运营在后台选名字就能切。Spring 的 `@Profile`、`@Primary` 选实现也属于这类，只是启动后不能再换。

- **登录方式（S04）**。需求写「支持密码、短信验证码、扫码、第三方账号，请求里没有统一的类型字段」。不用插件时，登录入口先猜类型再分支，新增一种方式又要改入口。用了之后框架按固定顺序把凭证交给各认证器，每个认证器只回答「是我的、不是我的、是我的但出错了」，第一个认领的负责到底，都不认就统一报错。Spring Security 的 `ProviderManager` 和 `AuthenticationProvider.supports()` 就是这个做法。以后加一种登录方式，只加一个认证器。

- **物流商与运单（S02）**。需求写「订单发货时按承运商编码调对应物流商的下单和轨迹查询，每家还有自己的限额和超时」。不用插件时每家一份相似代码，参数硬编码在里面。用了之后框架管按编码查表、编码重复报错、启动时能列出已支持的全部承运商；业务写每家的实现和一小撮不可变参数。以后接新承运商，加一个类、一行登记。

- **短信与通知供应商（S01、S03）**。需求写「短信走哪家供应商由运营配置，某家挂了要能切到备用」。不用插件时调用点直接依赖某家的 SDK，换供应商要全局替换。用了之后框架规定发送、查回执两个必填操作，鉴权和打点统一包在调用外面；业务写各家的适配类，当前用哪家由配置名决定。以后换供应商，加一个适配类并改配置。

- **文件解析与导入（S04）**。需求写「用户上传的对账文件可能是几种银行格式，系统自动识别后解析」。不用插件时，一个大方法里层层判断文件头，格式越多越难改。用了之后框架按顺序问各解析器「这个文件是你的吗」，认领的解析到底，没人认领就统一回复「无法识别」并记一笔。以后加一种银行格式，只加一个解析器。

- **报表导出格式（S01、S02）**。需求写「同一份报表能导出 Excel、PDF、CSV，以后客户要什么格式再加」。不用插件时导出方法里按格式分支，每加一种格式都要动旧代码。用了之后框架定导出接口，按格式名查到实现，业务只写一种格式的导出类。以后加一种格式，只加一个类。

- **各国税费计算（S02、S03）**。需求写「按订单所在国家算税，某个国家的新税率方案上线前不能影响现有订单」。不用插件时税率逻辑和主流程缠在一起，上线新方案要整体回归。用了之后国家编码到算法的对应由框架查表，新方案作为新实现登记，确认没问题再切换。以后加一个国家，只加一个实现。

- **按部门过一遍组织架构（S01）**。需求写「把组织架构树从头过一遍，按部门决定要不要往下：冻结的部门整个跳过，找到目标部门就停」。不用插件时，每个要遍历的业务各写一遍树的循环，加锁、栈、收尾都重复，有人漏了就会漏掉子部门或死循环。用了之后循环归框架，业务只交一个「每到一个部门调一次」的回调，返回继续、跳过这个部门、停，框架照裁决往下走。以后加一种遍历需求，只写一个回调。Java 的 `Files.walkFileTree` 配 `FileVisitResult` 就是这个做法，做法见 [S01 接口表](S01-ops-table.md)里的「一种常见用法：遍历回调」。

**不适合的场景**

- 各家只是参数不同、代码是一样的（比如几个渠道只差费率和限额）：用 X03 表驱动，不要为每家写一个类。
- 一次请求要让所有处理者都过一遍，而不是选一家（比如下单前的风控检查、审计打点）：用 X12 钩子。
- 只有一种实现，也没有将来加第二种的计划：直接写成普通方法，不要提前建注册表。
- 接进来以后各家返回的格式、能力、版本差异很大，需要抹平：这是 X04 对接要解决的，常和插件一起用，但不能只靠插件。

## 你早就见过它

<!-- gen:seen:begin -->
**Linux 内核里**：VFS 的 `file_operations`、驱动的匹配表加 `probe`、TCP 拥塞控制算法。详见下面「Linux 内核里」一节。

**业界软件里最常见的几处**（每一行都对照官方文档或官方源码核对过）：

| 软件 | 在哪里 | 怎么对上的 | 变体 |
|---|---|---|---|
| [Spring](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spring.md) | `WebMvcConfigurer` | 接口里的方法全是 default 空实现，实现者只覆盖要改的那几个，其余走框架默认。 | S01 |
| [MySQL](https://github.com/amwtke/x-shape/blob/master/shapes/compare/mysql.md) | `struct handlerton`、`class handler` | SQL 层只通过这两个接口访问表，每个存储引擎各自实现其中的虚方法。 | S01 |
| [Spark](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spark.md) | `DataSourceRegister.shortName()` | 数据源用短名登记，`format("parquet")` 这类调用按短名查到对应实现。 | S02 |
| [Redis](https://github.com/amwtke/x-shape/blob/master/shapes/compare/redis.md) | `maxmemory-policy` | 淘汰策略都内置在 `evict.c`，同一时刻一种生效，可用 `CONFIG SET` 在运行中切换（unstable 共十种，含新增的 lrm）。 | S03 |
| [Kafka](https://github.com/amwtke/x-shape/blob/master/shapes/compare/kafka.md) | `partition.assignment.strategy` 与 `ConsumerPartitionAssignor` | 范围、轮询、协作粘性等多种分配算法并存，由配置指定生效的那一种。 | S03 |
| [Spring](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spring.md) | `ProviderManager`、`AuthenticationProvider.supports()` | 认证请求按顺序交给各 provider，支持该凭证类型的才试，第一个认证成功的定论。 | S04 |

<details>
<summary>全部 39 处对照：Spring 6、Spring Boot 3、Redis 4、Kafka 3、MySQL 5、Node.js 3、Python 7、Spark 5、Elasticsearch 3（点开看）</summary>

写着「部分对应」的行，是只对上一部分，差在哪里写在同一格里。出处链接在各软件的对照页。

| 软件 | 在哪里 | 怎么对上的 | 变体 |
|---|---|---|---|
| [Spring](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spring.md) | `WebMvcConfigurer` | 接口里的方法全是 default 空实现，实现者只覆盖要改的那几个，其余走框架默认。 | S01 |
| [Spring](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spring.md) | `AbstractPlatformTransactionManager` | 事务流程固定在基类，子类必填 `doBegin`、`doCommit` 等；`doSuspend` 选填，默认抛 `TransactionSuspensionNotSupportedException`。 | S01 |
| [Spring](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spring.md) | `@Autowired` 注入 `Map<String, T>` | 同一类型的全部 bean 以 bean 名为键收成一张表，业务按名字取实现。 | S02 |
| [Spring](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spring.md) | `@Profile`、`@Primary` | 部分对应：同一接口有多个实现时，由激活的 profile 或 `@Primary` 选定谁生效，运行中不能换。 | S03 |
| [Spring](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spring.md) | `HandlerMethodArgumentResolverComposite.getArgumentResolver()` | 控制器参数按注册顺序挨个问 `supportsParameter()`，第一个答是的负责解析。 | S04 |
| [Spring](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spring.md) | `ProviderManager`、`AuthenticationProvider.supports()` | 认证请求按顺序交给各 provider，支持该凭证类型的才试，第一个认证成功的定论。 | S04 |
| [Spring Boot](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spring-boot.md) | `AbstractHealthIndicator.doHealthCheck()` | 部分对应：基类定好 `health()` 流程并把异常记为 DOWN，子类只写一个必填的检查方法；4.0 起在 spring-boot-health 模块。 | S01 |
| [Spring Boot](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spring-boot.md) | `spring.cache.type` | 部分对应：同一缓存抽象的多家实现都备着，用此属性指定一家；启动时选定，运行中不能换。 | S03 |
| [Spring Boot](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spring-boot.md) | `FailureAnalyzer`、`FailureAnalyzers` | 启动失败时按次序逐个问各 FailureAnalyzer，第一个返回非 null 分析结果的负责报告。 | S04 |
| [Redis](https://github.com/amwtke/x-shape/blob/master/shapes/compare/redis.md) | `ae_epoll.c`、`ae_kqueue.c`、`ae_evport.c`、`ae_select.c` | 四个文件各自实现同一组 `aeApi*` 函数，`ae.c` 按宏在编译期 `#include` 其中一个。 | S01 |
| [Redis](https://github.com/amwtke/x-shape/blob/master/shapes/compare/redis.md) | `RedisModule_CreateDataType()`、`RedisModuleTypeMethods` | 模块交一张方法表（`rdb_load`、`rdb_save`、`aof_rewrite`、`free` 等），Redis 只通过这张表操作这种类型。 | S01 |
| [Redis](https://github.com/amwtke/x-shape/blob/master/shapes/compare/redis.md) | `RedisModule_CreateCommand()` | 模块把命令名登记进服务器的命令表，之后按命令名查表分发。 | S02 |
| [Redis](https://github.com/amwtke/x-shape/blob/master/shapes/compare/redis.md) | `maxmemory-policy` | 淘汰策略都内置在 `evict.c`，同一时刻一种生效，可用 `CONFIG SET` 在运行中切换（unstable 共十种，含新增的 lrm）。 | S03 |
| [Kafka](https://github.com/amwtke/x-shape/blob/master/shapes/compare/kafka.md) | `Partitioner`、`Transformation`、`ConsumerRebalanceListener` | 框架定接口，必须实现的方法与有默认实现的方法分开写，实现类按配置里的类名装载。 | S01 |
| [Kafka](https://github.com/amwtke/x-shape/blob/master/shapes/compare/kafka.md) | `sasl.mechanism`（PLAIN、SCRAM-SHA-256 等） | 机制名是钥匙，配置里按机制名挑各自的登录模块与 JAAS 配置，部分对应。 | S02 |
| [Kafka](https://github.com/amwtke/x-shape/blob/master/shapes/compare/kafka.md) | `partition.assignment.strategy` 与 `ConsumerPartitionAssignor` | 范围、轮询、协作粘性等多种分配算法并存，由配置指定生效的那一种。 | S03 |
| [MySQL](https://github.com/amwtke/x-shape/blob/master/shapes/compare/mysql.md) | `struct handlerton`、`class handler` | SQL 层只通过这两个接口访问表，每个存储引擎各自实现其中的虚方法。 | S01 |
| [MySQL](https://github.com/amwtke/x-shape/blob/master/shapes/compare/mysql.md) | `ha_resolve_by_name()` | 按引擎名在已登记的存储引擎插件里查出实现，名字写 DEFAULT 时取默认引擎。 | S02 |
| [MySQL](https://github.com/amwtke/x-shape/blob/master/shapes/compare/mysql.md) | `acl_user->plugin`、`my_plugin_lock_by_name()` | 账户记录里存着认证插件名，登录时按这个名字找到认证插件来验证；`authentication_policy` 限定建账户可选的插件。 | S02 |
| [MySQL](https://github.com/amwtke/x-shape/blob/master/shapes/compare/mysql.md) | `default_storage_engine` | 多个存储引擎并存，由这个会话级系统变量指定新表默认用哪一个，运行中可以改。 | S03 |
| [MySQL](https://github.com/amwtke/x-shape/blob/master/shapes/compare/mysql.md) | `thread_handling`、`Connection_handler` | 抽象类定下连接处理接口，内置每连接一线程和单线程两种实现，由此变量选；线程池是企业版插件。 | S03 |
| [Node.js 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/nodejs.md) | Node 核心 `readable._read()`、`writable._write()`、`_final()`、`_destroy()` | 实现流只填这几个下划线方法，缓冲和背压由基类管。 | S01 |
| [Node.js 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/nodejs.md) | Express `app.engine(ext, fn)` | 按文件扩展名登记模板引擎，渲染时按扩展名取。 | S02 |
| [Node.js 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/nodejs.md) | Passport `passport.use(strategy)`、`passport.authenticate('local')` | 策略按名字登记，认证时按名字取用。 | S02 |
| [Python 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/python.md) | CPython 的 `PyTypeObject` 类型扩展点（`tp_*`、`mp_ass_subscript`） | 解释器只通过类型对象上的函数指针扩展点调用对象，扩展点为 NULL 就表示不支持该操作。 | S01 |
| [Python 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/python.md) | 标准库 `abc.ABC` + `@abstractmethod` | 抽象方法没有全部覆盖的子类不能实例化，等于规定了必须实现哪些方法。 | S01 |
| [Python 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/python.md) | 标准库 `codecs.lookup()` | 按名字在编解码器注册表里查，查不到就依次问各个登记的搜索函数，都没有则抛 `LookupError`。 | S02 |
| [Python 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/python.md) | 标准库 `functools.singledispatch` | 按第一个参数的类型，在用 `register()` 登记的实现里选一个来调用。 | S02 |
| [Python 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/python.md) | Django `DATABASES` 的 `ENGINE`、`CACHES` 的 `BACKEND` | 同一件事有多种内置后端，配置项里填哪个路径就用哪个，自写的后端也能填进去。 | S03 |
| [Python 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/python.md) | 标准库 `sys.meta_path` 与 `find_spec()` | import 按顺序问每个 finder，返回 spec 的负责加载，返回 None 就问下一个，问完仍无则抛 `ModuleNotFoundError`。 | S04 |
| [Python 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/python.md) | Django `AUTHENTICATION_BACKENDS` | `authenticate()` 按列表顺序试各后端，第一个成功的生效；后端抛 `PermissionDenied` 就立即失败，不再问后面的。 | S04 |
| [Spark](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spark.md) | `TableProvider`、`ScanBuilder`、`Batch`、`PartitionReaderFactory` | 数据源实现这组 DataSource V2 接口，Spark 的读路径只通过接口调用，不认具体实现。 | S01 |
| [Spark](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spark.md) | `DataSourceRegister.shortName()` | 数据源用短名登记，`format("parquet")` 这类调用按短名查到对应实现。 | S02 |
| [Spark](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spark.md) | `spark.serializer`、`spark.scheduler.mode` | 序列化器和调度模式（FIFO、FAIR）都有多种实现并存，由配置项指定用哪一个。 | S03 |
| [Spark](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spark.md) | `SparkStrategy`、`QueryPlanner.plan` | 部分对应：planner 把每个策略都问一遍，处理不了的策略返回空序列，剩余部分用 `planLater` 占位交给别的策略。 | S04 |
| [Spark](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spark.md) | `ExternalClusterManager.canCreate(masterURL)` | 加载到的集群管理器逐个被问「这个 master URL 归你吗」，只留下回答是的。 | S04 |
| [Elasticsearch](https://github.com/amwtke/x-shape/blob/master/shapes/compare/elasticsearch.md) | `ActionPlugin`、`IngestPlugin`、`MapperPlugin` 等接口 | 每个接口是一组 default 方法，插件只覆盖自己要贡献的那几个。 | S01 |
| [Elasticsearch](https://github.com/amwtke/x-shape/blob/master/shapes/compare/elasticsearch.md) | `RepositoryPlugin.getRepositories`、`RepositoriesModule` | 各插件登记仓库 type 对应的工厂，按 type 查表，同一 type 重复登记会被拒绝。 | S02 |
| [Elasticsearch](https://github.com/amwtke/x-shape/blob/master/shapes/compare/elasticsearch.md) | `index.codec`、`index.similarity.*.type`（`BM25`、`boolean`） | 多种实现并存，由索引设置指定用哪一个。 | S03 |

</details>
<!-- gen:seen:end -->

## 用起来是什么样

### 框架管什么
- 接口由框架定义：哪些方法必须实现、哪些可以不实现、不实现时按什么规则兜底。
- 实现登记进框架以后，调用方只通过接口拿到实现，不知道、也不关心具体是哪一个类。
- 按什么钥匙找到哪个实现，这件事只在框架的一处完成（S02），调用方不自己判断「这单归谁」。
- 鉴权、审计、限流这类所有实现都要做的事情，框架在调用实现之前统一处理一次，实现类里不重复写。
- （S01）遍历也可以交给框架：加锁、定位、循环、收尾都归框架，业务只交一个「每到一处调一次」的回调，返回框架定义的裁决码（继续、跳过这一支、停），见 [S01 接口表](S01-ops-table.md)里的「一种常见用法：遍历回调」。
- （S03）同一时刻只有一个实现生效时，切换这个实现只能通过框架提供的入口发起，并且切换的顺序（先停旧的、再起新的、失败回滚）由框架固定。
- （S04）候选逐个判断「是不是我的」时，顺序由框架统一维护，判断到第一个认领就停止，不再问后面的候选。

### 你写什么
- 一个实现类，覆盖接口里必须实现的方法；可以不实现的方法留空，由框架按约定兜底。
- 一行登记：把这个实现和它的钥匙（渠道编码、文件类型、消息码）绑定起来，通常是构建一个不可变对象后调一次 `register`。
- 必要时给一小撮私有参数（费率、超时、限额），这些参数登记后不可再改。
- （S03）给实现起一个全局唯一的名字，供配置或管理后台按名字切换；需要的话再加一个评分，供框架按分数自动择优。
- （S04）只写判断函数本身，判断函数只回答「认领、不是我的、认领但出错了」三选一，不在里面写「不是我的」分支下的副作用。

### 写错了谁来拦
| 写错的情况 | 谁来拦 | 内核里的做法 |
|---|---|---|
| 必须实现的方法没实现 | 启动时校验 | watchdog 登记驱动时检查 `!wdd->ops->start`，`drivers/watchdog/watchdog_core.c:249` |
| 互斥的两个方法同时实现，或者应当成对出现的方法只给了一个 | 启动时校验 | cpufreq 登记驱动时一次性检查必填、互斥、成对、能力蕴含，不满足就 `return -EINVAL`，`drivers/cpufreq/cpufreq.c:2918-2924` |
| 同一个钥匙（渠道编码、算法名字）登记了两次 | 运行时检查 | qdisc 注册时按 `qops->id` 查重，命中就 `goto out` 返回 `-EEXIST`，`net/sched/sch_api.c:136-141` |
| 切换策略时越权（没有权限的用户选了受限策略） | 运行时检查 | TCP 切换拥塞控制算法时判断 `ca->flags & TCP_CONG_NON_RESTRICTED` 与 `cap_net_admin`，不满足就 `err = -EPERM`，`net/ipv4/tcp_cong.c:436-437` |
| 实现类里的私有数据超过框架分配的大小 | 编译器 | `tcp_cubic.c:508` 用 `BUILD_BUG_ON(sizeof(struct bictcp) > ICSK_CA_PRIV_SIZE)`，编译期就不过 |
| 调用点绕过框架、直接拿某个实现类的方法去调 | 只能靠评审 | mac80211 的包装函数之外仍有直接判空后调用 `local->ops->` 的代码，`net/mac80211/agg-tx.c:623` 的 `WARN_ON_ONCE(!local->ops->ampdu_action)`，内核里也只靠约定和 code review 盯着 |
| 「不是我的」分支里悄悄产生了副作用 | 只能靠评审 | 可执行格式认领链只靠注释约定「`search_binary_handler` 越过这一点之后的失败不会被用户态看到」，`fs/exec.c:1085-1090`，内核里也只靠约定 |

这张表里前三种「谁来拦」（编译器、启动时校验、运行时检查）落地成业务框架时，应当做成实现对象 `build()` 时的检查，或者至少写成一条自动化测试，不要指望评审能稳定拦住。

## 变体：怎么选

<!-- gen:variants:begin -->
先回答这个问题：**每次怎么选出那一家？**

| 变体 | 什么时候用它 | 它规定了什么 | 详细 |
|---|---|---|---|
| **S01 接口表** | 先定接口本身：哪些方法必须实现、哪些可以不实现。这是另外三种的基础。 | 框架规定一组方法：哪些必须实现、哪些可以不实现、不实现时默认怎么办。每个实现者交一张填好的表，框架只通过这张表调用它。 | [规格卡](S01-ops-table.md) · [源码走读](https://github.com/amwtke/x-shape/blob/master/shapes/examples/S01-ops-table.md) |
| **S02 注册与匹配表** | 请求里带着钥匙（渠道编码、文件类型、消息类型），一查就知道归谁。 | 每个实现者登记「我能处理哪些钥匙」，框架拿到请求后按钥匙查表，查到谁就交给谁。 | [规格卡](S02-registry-match-table.md) · [源码走读](https://github.com/amwtke/x-shape/blob/master/shapes/examples/S02-registry-match-table.md) |
| **S03 可切换策略** | 用哪一家和单个请求无关，由运营或配置决定，全局同一时刻只有一家生效；运行中切换和启动时挑定一次都算。 | 同一个决策有多套算法；同一时刻只有一套生效，由配置指定：可以运行中换，也可以启动时挑定一次。 | [规格卡](S03-switchable-policy.md) · [源码走读](https://github.com/amwtke/x-shape/blob/master/shapes/examples/S03-switchable-policy.md) |
| **S04 认领链** | 请求里没有钥匙，事先不知道归谁，只能让各家自己看了再说。 | 事先不知道请求归谁，就按固定顺序挨个问「这是你的吗」；第一个认领的负责到底，都不认领就报统一的错误。 | [规格卡](S04-claim-chain.md) · [源码走读](https://github.com/amwtke/x-shape/blob/master/shapes/examples/S04-claim-chain.md) |
<!-- gen:variants:end -->

## Linux 内核里

这是内核里最常见的构形之一：S01 接口表至少在 10 个独立子系统里出现（VFS、块层、网络协议族、cpufreq、regulator、watchdog、target、RDMA、KVM、phylib），S02 注册与匹配表在 9 个子系统里出现（驱动模型、USB/PCI、qdisc、KVM、crypto、input 等），S03 可切换策略在 9 个子系统里出现（TCP 拥塞控制、IO 调度器、cpufreq、cpuidle、clocksource 等），置信度都是「高」。

| 变体 | 内核里的哪一块 | 框架是谁 | 接进来的各家要写什么 |
|---|---|---|---|
| S01 | VFS 文件系统 | `fs/open.c`、`fs/read_write.c` 持有全部调用点，按 `struct file_operations`（`include/linux/fs.h:1926`）逐一调用 | 各文件系统填一张 `file_operations` 表，必填的留空就在打开文件时被折算成「不支持」能力位 |
| S01 | 块设备层 | `block/blk-mq.c` 的多队列框架通过 `struct blk_mq_ops`（`include/linux/blk-mq.h:576`）调度每块设备 | 驱动必须实现 `queue_rq`，没实现就在注册时被拒绝 |
| S02 | 驱动模型（platform 总线） | `drivers/base/dd.c` 的 `really_probe` 负责匹配设备和驱动、调用入口函数，失败时按固定顺序回滚 | 驱动登记一张匹配表（`reset-tps380x.c:110` 的 `{ .compatible = "ti,tps3801", ... }`）加一个 `probe` 入口函数 |
| S02 | 网络 qdisc（排队规则） | `net/sched/sch_api.c` 的 `register_qdisc`（`:133`）按名字登记排队算法，查不到时懒加载模块 | 排队算法登记一个唯一的 `id` 字符串，重复会被拒绝 |
| S03 | TCP 拥塞控制 | `net/ipv4/tcp_cong.c` 的 `tcp_set_congestion_control`（`:412`）按名字切换当前连接用哪个算法，内置默认算法 `tcp_reno` 不可卸载（`net/ipv4/tcp.c:5360`） | 拥塞控制算法登记名字、必填回调，运行中可按连接单独切换 |
| S04 | 可执行格式识别 | `fs/exec.c` 的 `search_binary_handler` 逐个问各格式处理器「这是不是你的」，调用 `fmt->load_binary`（`:1664`），第一个认领的负责到底 | 格式处理器实现 `load_binary`，返回 `-ENOEXEC` 表示不是自己的格式，否则认领或报错 |

每个变体各有一页源码走读，见上面「变体：怎么选」表格的最后一列。

## 对应的设计模式

<!-- gen:gof:begin -->
| 模式 | 关系 | 说明 | 业界软件里的例证 |
|---|---|---|---|
| 策略 Strategy | 直接 | S01、S03 就是策略：算法藏在接口后面，可以替换。 | [Redis](https://github.com/amwtke/x-shape/blob/master/shapes/compare/redis.md)：`maxmemory-policy`<br>[Kafka](https://github.com/amwtke/x-shape/blob/master/shapes/compare/kafka.md)：`partition.assignment.strategy` 与 `ConsumerPartitionAssignor` |
| 责任链 Chain of Responsibility | 直接 | S04 是责任链的本来含义：沿着链问，第一个能处理的处理。 | [Spring](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spring.md)：`ProviderManager`、`AuthenticationProvider.supports()`<br>[Python](https://github.com/amwtke/x-shape/blob/master/shapes/compare/python.md)：标准库 `sys.meta_path` 与 `find_spec()` |
| 工厂方法 / 抽象工厂 | 部分 | S02 按钥匙找到实现，再由实现造出对象。 | [Elasticsearch](https://github.com/amwtke/x-shape/blob/master/shapes/compare/elasticsearch.md)：`RepositoryPlugin.getRepositories`、`RepositoriesModule` |
| 桥接 Bridge | 部分 | 上层的抽象和下层的实现各自变化，中间只隔一张接口表。 | [MySQL](https://github.com/amwtke/x-shape/blob/master/shapes/compare/mysql.md)：`struct handlerton`、`class handler`<br>[Redis](https://github.com/amwtke/x-shape/blob/master/shapes/compare/redis.md)：`ae_epoll.c`、`ae_kqueue.c`、`ae_evport.c`、`ae_select.c` |
| 模板方法 Template Method | 部分 | 接口里没填的方法走框架的默认实现。模板方法是所有构形共同的底层做法：流程固定在框架里，可变的一步留给业务。 | [Spring](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spring.md)：`AbstractPlatformTransactionManager`<br>[Spring Boot](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spring-boot.md)：`AbstractHealthIndicator.doHealthCheck()`<br>[Node.js](https://github.com/amwtke/x-shape/blob/master/shapes/compare/nodejs.md)：Node 核心 `readable._read()`、`writable._write()`、`_final()`、`_destroy()` |
| 访问者 Visitor | 部分 | S01 的一种用法：怎么走归框架，使用者只交一个「每到一处调一次」的回调，用返回码告诉框架继续、跳过还是停下。和访问者的差别是不按元素的类型分派。 |  |
| 迭代器 Iterator | 部分 | 同上，是「内部迭代」：循环写在框架里，使用者拿不到游标，只能在回调里表态。 |  |

23 个模式的完整对照见 [compare/design-patterns.md](https://github.com/amwtke/x-shape/blob/master/shapes/compare/design-patterns.md)，例证的出处在各软件的对照页里。
<!-- gen:gof:end -->

## 别用错

<!-- gen:confuse:begin -->
- 和 X12 钩子：插件是「选一家来做」，钩子是「每一家都要过一遍」。
- 和 X03 表驱动：各家要写各自的代码，用插件；各家只是参数不同，用表。
- 和 X04 对接：X01 管怎么接进来，X04 管接进来以后格式、能力、版本的差异怎么抹平，两者常一起用。
- S02 和 S04：看「归谁」的判断写在哪。钥匙是登记时声明的数据、由引擎查表，用 S02（能查重、能列清单、和登记先后无关）；每家自己写一段判断、引擎挨个问，用 S04。两段式的，外层 S02、里层 S04。
<!-- gen:confuse:end -->

## 最小示意

场景：系统接了支付宝、微信、银联三家支付渠道，每家实现同一个渠道接口（下单、查询、退款必须实现，分账可以不实现），按渠道编码登记，请求来了按渠道编码查到实现再调用。主要演示 S01（接口表）加 S02（注册与匹配表）；如果是全局只用一家、由配置切换，那是 S03，做法参见 S03 规格卡的落地草图。

下面是示意，没有编译过，类名和方法名都不是定稿。

```java
public enum PayChannel { ALIPAY, WECHAT, UNIONPAY }          // 渠道固定三家时；渠道不断接新、编码由外面带进来的，键改用字符串，见 S02 第 7 节
public enum Op { PAY, QUERY, REFUND, SPLIT }                 // 接口里有哪几个方法
public enum Verdict { DONE, RETRY_LATER, ABORT }

// 一个渠道一张不可变的实现表：必填方法留空会在 build() 时被拒绝
ChannelOps<PayCtx> wechat = ChannelOps.<PayCtx>builder(PayChannel.WECHAT)
    .required(Op.PAY,    ctx -> wechatPay(ctx))          // 必填，留空 build() 抛错
    .required(Op.QUERY,  ctx -> wechatQuery(ctx))        // 必填
    .required(Op.REFUND, ctx -> wechatRefund(ctx))       // 必填
    // 分账（Op.SPLIT）是选填，这里没填：框架按约定返回「不支持」，不报错
    .build();                                             // 校验必填方法是否齐全，不齐抛 ChannelDefinitionException

ChannelOps<PayCtx> alipay = ChannelOps.<PayCtx>builder(PayChannel.ALIPAY)
    .required(Op.PAY,    ctx -> alipayPay(ctx))
    .required(Op.QUERY,  ctx -> alipayQuery(ctx))
    .required(Op.REFUND, ctx -> alipayRefund(ctx))
    .optional(Op.SPLIT,  ctx -> alipaySplit(ctx))        // 选填，这一家提供了
    .build();
// 银联的 unionpay 写法相同，略

// 框架持有注册表和统一的调用包装层
ChannelEngine engine = ChannelEngine.builder()
    .register(PayChannel.WECHAT, wechat)                  // 按渠道编码登记，重复编码 build() 抛错
    .register(PayChannel.ALIPAY, alipay)
    .register(PayChannel.UNIONPAY, unionpay)
    .guard(new AuditAndAuthGuard())                        // 唯一的鉴权审计挂载点，每次调用都会经过
    .build();                                              // 这里一次性报出所有渠道的定义错误

Verdict v = engine.invoke(PayChannel.WECHAT, Op.PAY, ctx);  // 按渠道编码查到实现，只通过接口调用
```

- **框架规定死的**：哪些方法必须实现、哪些可以不实现；每个渠道只能登记一次；每次调用都先经过框架的鉴权审计包装层，再进到渠道自己的方法；调用的返回值只能是框架定义的裁决枚举。
- **业务自由填的**：每个渠道的实现类本身，以及选填方法要不要提供（例如微信这一份没有提供分账）。
- **build() 会拒绝的**：必填方法（下单、查询、退款）留空；同一个渠道编码登记了两次；`PayChannel` 枚举里有的渠道没有登记实现。
