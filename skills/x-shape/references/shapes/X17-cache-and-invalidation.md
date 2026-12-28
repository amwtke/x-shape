<!-- 由 tools/build_skill.py 从 shapes/X17-cache-and-invalidation.md 生成，不要手改。原文：https://github.com/amwtke/x-shape/blob/master/shapes/X17-cache-and-invalidation.md -->

# X17 缓存与失效：留一份下次直接用；源头变了，这一份按规矩作废

<!-- gen:head:begin -->
> **回答的问题**：算过或取回来的结果想留一份下次直接用：源头变了，这一份怎样作废？谁来发现它过期了？
> **变体**：[S38 未命中填充](S38-fill-on-miss.md)、[S39 改时通知失效](S39-invalidate-on-change.md)、[S40 用时校验](S40-validate-on-use.md)
> **对应的设计模式**：代理、观察者（部分）；享元（相关）
> **也叫**：旁路缓存（cache-aside）、读穿透（read-through）、缓存击穿与单飞（singleflight）、缓存清除（evict）、失效通知、TTL、过期时间、ETag、版本号、代际号（generation）、负缓存（记一条「没有」）
<!-- gen:head:end -->

## 这个构形是什么

<!-- gen:what:begin -->
缓存这张表归框架管：没有的时候由框架调业务给的填充函数，同一份同时只填一次；源头变了，要么由改的一方通过统一入口通知各份副本作废，要么给源头一个版本号，用的人每次用之前比一下。业务不自己攒一个 Map，也不自己决定什么时候清。

**生活里的例子**

- 办公室订奶茶：一个人去问今天有什么口味，其他人等他回来说，不用每人都跑一趟。
- 同事换了手机号，在群里说一声：大家把旧号码删掉，下次要找他再问。
- 地图的离线包：打开时比一下版本号，服务器上的更新了就重新下。

**业务里的例子**

- 商品详情、价格放缓存：后台改了价，前台多久能看到、靠什么保证看到。
- 热点商品的缓存刚好过期，上万个请求同时涌去查库：同一个商品只该查一次。
- 权限、配置、字典数据在各个服务里各存一份：改了以后怎样让每一份都知道。
- 浏览器和 CDN 上的静态资源：带着 ETag 问一句「变了没有」，没变就接着用手上那份。

**业务文档里出现这些说法，就该想到它**：「缓存」「热点数据」「预热」「失效」「过期时间」「改了没生效」「数据不一致」「刷新」
<!-- gen:what:end -->

> **机器能检查的描述**：[formal/X17-cache-and-invalidation.md](https://github.com/amwtke/x-shape/blob/master/formal/X17-cache-and-invalidation.md)。这个构形的规则在那里写成了检查器能跑的形式，和编程语言无关；落地时要定哪几件事、每种选择会有什么后果，也在那一页。

## 来历

这个构形是从内核的两类场景里总结出来的。一类是「怎么填」：第一次用到才去取或去算，取的过程中要是别人也来要同一份，不能各自重复去取，只让一份在跑、其余等它。另一类是「怎么作废」：源头变了，已经留着的副本要失效，一条路是改的人通过统一入口逐个通知（推），另一条是源头只管把一个只增的版本号（代际号，generation，只增不减的计数）加一，不去找任何副本，由用的人每次用之前自己比对（拉）。

| 取自哪个系统 | 它在那里解决什么问题 | 总结成了哪个变体 |
|---|---|---|
| 目录项缓存，`fs/dcache.c:2611` 的 `DCACHE_PAR_LOOKUP` | 没查到一个路径分量时，多个线程同时来查同一个名字，只让一个去问文件系统，其余等它 | S38 未命中填充 |
| SUNRPC 通用缓存框架，`net/sunrpc/cache.c:100` 的 `sunrpc_cache_add_entry` | 内核态要一条用户态才有的数据（例如身份映射），先插一个占位项挂起等待者，再去问用户态 | S38 未命中填充 |
| 页表变更通知，`include/linux/mmu_notifier.h:433` 的 `mmu_notifier_invalidate_range_start` | 页表要改之前，先通知登记过的各方（比如虚拟机的影子页表）把自己持有的那份作废 | S39 改时通知失效 |
| SELinux 访问向量缓存，`security/selinux/avc.c:954` 的 `avc_ss_reset` | 安全策略整个换掉以后，冲掉自己的缓存，再按登记逐个通知别处的缓存一起作废 | S39 改时通知失效 |
| 路由缓存，`net/ipv4/route.c:409` 的 `rt_genid_bump_ipv4` | 路由表变了，不去找哪些地方缓存了旧路由，只把一个代际号加一，使用方下次用之前自己比 | S40 用时校验 |
| NFS 目录项缓存，`fs/nfs/dir.c:1396` 的 `cache_change_attribute` | 远程目录的内容可能被别的客户端改过，本地目录项只记一个版本号，用之前向服务器核对一次 | S40 用时校验 |

未命中填充在 4 个互相独立的子系统里出现（目录项缓存、SUNRPC 缓存框架、内核密钥、页缓存），其中前三家六步齐全，页缓存只走到第五步；改时通知失效也是 4 个（页表变更通知、SELinux 访问向量缓存、VFIO 与 iommufd 的解映射通知、VFS 租约与委托），页表通知、VFIO 与 iommufd 两家六步齐全，SELinux 只缺注销那一步（它的登记表启动后不再变），租约的回调只发信号、不直接作废；用时校验证据最强，5 个独立子系统（网络路由、NFS、AFS、FUSE、exfat）都齐全。三个变体都不是某个子系统的特例，但「六步全齐」的子系统数要按上面如实说，不是每一家都做到底。

## 使用场景

需求里只要写了「缓存」「热点数据」「过期时间」「改了没生效」「数据不一致」，就该想到它，并先问两个问题：没有的时候怎么填（都要用 S38），源头变了以后谁负责发现——改的人知道所有副本并愿意通知，选 S39；副本太多太散，改的人只管加版本号，用的人自己比，选 S40。

- **商品详情缓存未命中（S38）**。需求写「商品详情读多改少，本地没有就查一次库，同一商品高并发下只查一次」。不用它时，每处业务自己拿一个 Map 塞值，没有并发保护，秒杀时一个热点商品同时来一万个请求，全部打到数据库。用了之后，框架调业务给的加载函数去查库，同一个商品编号同时只查一次，其他请求等这一次的结果，Spring 的 `@Cacheable(sync = true)` 就是这个做法。以后换一种商品类型，只写它自己的加载函数。

- **查不到的编号被反复攻击（S38）**。需求写「有人拿不存在的商品编号反复查，不能每次都打库」。不用它时，缓存只存「有」的结果，没有的每次都穿透到数据库。用了之后，框架允许给查不到的结果也记一条「没有」，设一个较短的有效期，业务只管正常返回数据或「没有」两种结果，不用自己维护一张黑名单。以后调大这个有效期，只改一个配置。

- **后台改价要让前台立刻看见（S39）**。需求写「运营改了商品价格，前台详情页和购物车里的价缓存要立刻失效」。不用它时，改价的代码不知道价格被哪些地方缓存过，要么漏改某处，要么每次改价都去各处手写清除逻辑。用了之后，各处缓存在框架里登记自己依赖哪个商品编号，改价只能走统一的修改入口，入口改完按登记逐个调失效回调。Spring 的 `@CacheEvict` 是它的简化版：在改价的方法上声明要清哪个缓存，不用事先登记，但漏标一处就不会失效。以后新增一处价格缓存，只补一行登记，不用去改价格修改的代码。

- **权限变更要让各服务同步（S39）**。需求写「改了一个角色的权限，网关和各业务服务里缓存的权限数据都要跟着作废」。不用它时，权限服务改完自己的库就算完事，各服务拿着的旧权限可能用到下一次自然过期。用了之后，改权限只能走统一入口，入口按登记通知各处回调，回调里只清缓存不重新拉取，Redis 的 `CLIENT TRACKING` 推失效消息就是这个做法。以后多一个消费权限的服务，自己订阅登记即可。

- **多服务各存一份配置的副本（S40）**。需求写「配置中心的配置项，各节点本地留一份，不要求改完立刻生效，但不能永远用旧的」。不用它时，要么每个节点轮询整份配置比对差异，浪费带宽；要么配置中心要记住推给了哪些节点，节点一多就难维护。用了之后，配置中心只把修订号加一，不去找任何节点，节点用配置之前先比一下修订号，Kafka 的 `metadata.max.age.ms` 就是这类「到期重新核对」的做法。以后新增一个节点，不用在配置中心登记任何东西。

- **浏览器和 CDN 的静态资源（S40）**。需求写「静态资源改了要让客户端重新下载，没改的不要重复传输」。不用它时，要么每次都重新下载浪费带宽，要么缓存一直用旧的不知道源头变了。用了之后，资源带一个 ETag，客户端用之前带着上次的 ETag 去问一声「变了没有」，没变就直接用手上那份，Spring 的 `WebRequest.checkNotModified()` 就是这个做法。以后换一种资源类型，只是换算 ETag 的方式。

- **预处理语句的表结构变了（S40）**。需求写「SQL 执行计划被缓存复用，但表结构改了以后不能再用旧的计划」。不用它时，表结构变了后执行计划还在按旧结构跑，要么报错要么结果不对。用了之后，源头（表的元数据）变了只管让自己的标记变化，使用执行计划之前自动核对一次，不一致就重新解析，MySQL 的 `Com_stmt_reprepare` 就是这个做法。以后多一种会改表结构的操作，不用额外接入缓存系统。

- **热点商品缓存穿透的瞬间（S38 加 S40）**。需求写「缓存到期的一瞬间，上万个请求同时发现没有，全部去查库」。不用它时，到期的一刻被当成「未命中」处理，和没缓存过一样，一样会击穿。用了之后，未命中仍按 S38 只让一个请求去查、其余等待，期限只是触发重新校验的信号之一，不是直接当作没有。

**不适合的场景**

- 要求源头一改就能让使用方马上看到最新结果，而且改的人根本不知道有多少份副本：这超出了缓存的范畴，要考虑强一致的读写路径，而不是缓存加失效。
- 只是数据在读的这一次被别人改了，要整段重做：这是读的过程中冲突，用 X07 的乐观重试环（S13），不是留着复用的缓存。
- 对方是否存活、什么时候该收回资源：用 X16 的心跳与租约（S37），期限在那里触发的是回收动作，不是「这份数据还能不能信」。
- 只是想广播一个「发生了某件事」，收到的人各自处理，和作废、依赖都没关系：用 X12 的事件通知链（S20）。

## 你早就见过它

<!-- gen:seen:begin -->
**Linux 内核里**：目录项缓存（dcache）、页表变更通知（`mmu_notifier`）、路由缓存的 `dst_check`。详见下面「Linux 内核里」一节。

**业界软件里最常见的几处**（每一行都对照官方文档或官方源码核对过）：

| 软件 | 在哪里 | 怎么对上的 | 变体 |
|---|---|---|---|
| [Spring](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spring.md) | `@Cacheable(sync = true)`、`Cache.get(key, valueLoader)` | 使用者只给键和加载函数；缓存里没有就由框架调加载函数；`@Cacheable(sync = true)` 让同一个键只有一个线程在算、其他线程等着。部分对应：`Cache.get` 的文档只写「尽量」保证加载函数只调一次，`sync` 是可选功能，要看所用缓存实现是否支持。 | S38 |
| [Spring](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spring.md) | `@CacheEvict`、`beforeInvocation` | 在改源头的方法上标注，框架在方法成功之后（设了 `beforeInvocation=true` 则在之前）作废对应的缓存项，`allEntries=true` 整个缓存一起作废。部分对应：缓存的持有者不用事先登记，是写在改动方法上的声明，漏标就不会失效。 | S39 |
| [Redis](https://github.com/amwtke/x-shape/blob/master/shapes/compare/redis.md) | `CLIENT TRACKING` | 服务端记住每个连接读过哪些键；任何客户端写了被跟踪的键，服务端就给读过的客户端推一条失效消息，客户端只丢掉旧值，下次读再取。连接断了客户端把整个本地缓存清空。 | S39 |
| [Spring](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spring.md) | `WebRequest.checkNotModified()` | 使用者算出当前的 `eTag` 或 `lastModified`，框架拿它和请求头里客户端手上那份的版本比，一致就直接回 304，不再往下处理。 | S40 |
| [Python 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/python.md) | `functools.lru_cache` | 部分对应：按参数当键，没有就调被包装的函数并存下；缓存线程安全，但官方明说另一个线程在第一次调用完成前再调时，函数可能被调不止一次，不保证只调一次。 | S38 |
| [MySQL](https://github.com/amwtke/x-shape/blob/master/shapes/compare/mysql.md) | `Com_stmt_reprepare` | 预处理语句里缓存着解析好的结构；下次执行时服务器发现用到的表或视图元数据变了，自动重新解析再执行，表定义被挤出缓存或 `FLUSH TABLES` 也一样。`Com_stmt_reprepare` 统计重新准备的次数。 | S40 |
| [Kafka](https://github.com/amwtke/x-shape/blob/master/shapes/compare/kafka.md) | `metadata.max.age.ms` | 部分对应：元数据缓存超过这个时间就一定会刷新，是「给缓存项一个期限」这一路；官方说明还提到没有看到 leader 变化也会刷新。 | S40 |

<details>
<summary>全部 21 处对照：Spring 4、Spring Boot 1、Redis 2、Kafka 2、MySQL 2、Node.js 1、Python 4、Spark 4、Elasticsearch 1（点开看）</summary>

写着「部分对应」的行，是只对上一部分，差在哪里写在同一格里。出处链接在各软件的对照页。

| 软件 | 在哪里 | 怎么对上的 | 变体 |
|---|---|---|---|
| [Spring](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spring.md) | `@Cacheable(sync = true)`、`Cache.get(key, valueLoader)` | 使用者只给键和加载函数；缓存里没有就由框架调加载函数；`@Cacheable(sync = true)` 让同一个键只有一个线程在算、其他线程等着。部分对应：`Cache.get` 的文档只写「尽量」保证加载函数只调一次，`sync` 是可选功能，要看所用缓存实现是否支持。 | S38 |
| [Spring](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spring.md) | `@CacheEvict`、`beforeInvocation` | 在改源头的方法上标注，框架在方法成功之后（设了 `beforeInvocation=true` 则在之前）作废对应的缓存项，`allEntries=true` 整个缓存一起作废。部分对应：缓存的持有者不用事先登记，是写在改动方法上的声明，漏标就不会失效。 | S39 |
| [Spring](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spring.md) | `WebRequest.checkNotModified()` | 使用者算出当前的 `eTag` 或 `lastModified`，框架拿它和请求头里客户端手上那份的版本比，一致就直接回 304，不再往下处理。 | S40 |
| [Spring](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spring.md) | `ShallowEtagHeaderFilter` | 部分对应：过滤器按响应内容算出 ETag，和请求带来的比，一致回 304；省的是带宽，服务端仍要把响应整个生成一遍。 | S40 |
| [Spring Boot](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spring-boot.md) | `spring.cache.caffeine.spec` | 部分对应：用 `expireAfterAccess=600s` 这样的期限让缓存项到期作废，是「给缓存项一个期限」这一路；官方示例用的是按访问计时，没有版本号可比。 | S40 |
| [Redis](https://github.com/amwtke/x-shape/blob/master/shapes/compare/redis.md) | `CLIENT TRACKING` | 服务端记住每个连接读过哪些键；任何客户端写了被跟踪的键，服务端就给读过的客户端推一条失效消息，客户端只丢掉旧值，下次读再取。连接断了客户端把整个本地缓存清空。 | S39 |
| [Redis](https://github.com/amwtke/x-shape/blob/master/shapes/compare/redis.md) | `-MOVED` | 部分对应：客户端手上缓存着哈希槽到节点的对照表，用的时候发到错的节点，节点回 `-MOVED`，客户端才发现表旧了并更新；靠服务端的回答发现，不是比版本号。 | S40 |
| [Kafka](https://github.com/amwtke/x-shape/blob/master/shapes/compare/kafka.md) | `FENCED_LEADER_EPOCH` | 客户端缓存的分区元数据里带着 leader epoch，请求时带上；broker 发现客户端的 epoch 比自己的旧就回这个错误，客户端据此刷新元数据后重试。 | S40 |
| [Kafka](https://github.com/amwtke/x-shape/blob/master/shapes/compare/kafka.md) | `metadata.max.age.ms` | 部分对应：元数据缓存超过这个时间就一定会刷新，是「给缓存项一个期限」这一路；官方说明还提到没有看到 leader 变化也会刷新。 | S40 |
| [MySQL](https://github.com/amwtke/x-shape/blob/master/shapes/compare/mysql.md) | `Com_stmt_reprepare` | 预处理语句里缓存着解析好的结构；下次执行时服务器发现用到的表或视图元数据变了，自动重新解析再执行，表定义被挤出缓存或 `FLUSH TABLES` 也一样。`Com_stmt_reprepare` 统计重新准备的次数。 | S40 |
| [MySQL](https://github.com/amwtke/x-shape/blob/master/shapes/compare/mysql.md) | `information_schema_stats_expiry` | 部分对应：缓存的表统计信息过了这个秒数（默认 86400）才作废，是期限这一路。 | S40 |
| [Node.js 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/nodejs.md) | `require.cache` | 部分对应：模块第一次 `require` 才加载，之后按解析出的文件名直接取缓存；删掉缓存里的键，下次 `require` 就重新加载。但没有「同键只填一次」的并发规定（同步加载），也没有记「没有」。 | S38 |
| [Python 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/python.md) | `functools.lru_cache` | 部分对应：按参数当键，没有就调被包装的函数并存下；缓存线程安全，但官方明说另一个线程在第一次调用完成前再调时，函数可能被调不止一次，不保证只调一次。 | S38 |
| [Python 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/python.md) | `functools.cached_property` | 部分对应：第一次读属性才算并存进实例，之后直接读；官方说明它不防并发竞争，多线程下可能算多次。 | S38 |
| [Python 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/python.md) | `importlib.invalidate_caches()` | 部分对应：导入系统的查找器各自缓存了目录内容，调用它会让 `sys.meta_path` 上实现了 `invalidate_caches()` 的查找器逐个作废；但要使用者自己在新建模块文件后调用，不是改源头时自动通知。 | S39 |
| [Python 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/python.md) | `check_source`、PEP 552 | 哈希式 `.pyc` 里记着源文件的哈希；`check_source` 置位时，导入前先拿源文件算哈希和记录的比，对不上就重新编译。时间戳式 `.pyc` 则记源文件的修改时间。 | S40 |
| [Spark](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spark.md) | `CACHE LAZY TABLE` | 部分对应：`LAZY` 让表等到第一次用到才缓存；RDD 的 `persist()` 也是第一次算出来后才留下。没有「同键只填一次、别人等」的说明。 | S38 |
| [Spark](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spark.md) | `REFRESH TABLE` | 作废这张表缓存的数据和元数据，不立刻重建，下次执行时再懒加载填回来；符合「只作废，下次再填」。部分对应：要使用者手动执行。 | S39 |
| [Spark](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spark.md) | `CacheManager.recacheByPath` | 部分对应：通过 Spark 自己写表时，写入命令（如 `InsertIntoHadoopFsRelationCommand`）调缓存管理器，把依赖这条路径的缓存计划重新缓存；改源头走统一的写入口，不是登记回调，而且是重新缓存。 | S39 |
| [Spark](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spark.md) | `spark.sql.metadataCacheTTLSeconds` | 部分对应：元数据缓存的存活秒数，到期作废；只在 hive 目录且打开文件源分区管理等条件下生效，是期限这一路。 | S40 |
| [Elasticsearch](https://github.com/amwtke/x-shape/blob/master/shapes/compare/elasticsearch.md) | `_cache/clear` | 分片请求缓存的结果在分片 refresh 看到新文档或改映射时自动作废，不用人管；也可以调 `POST /index/_cache/clear?request=true` 手动清。部分对应：refresh 时是整个分片的缓存一起作废，不是按登记逐个通知。 | S39 |

</details>
<!-- gen:seen:end -->

## 用起来是什么样

### 框架管什么

- （S38）没命中时的占位、等待、发布由框架管，业务不自己写并发保护。
- （S38）同一个键同时只有一次填充在跑，其他请求等这一次的结果。
- （S39）登记表由框架持有；改源头只能走统一入口，入口按登记逐个调失效回调。
- （S39）回调执行的时机（改前、改后或成对）在定义时写死，不能运行时改。
- （S40）版本号的比较和「用还是丢」由框架的统一入口做，业务不直接读缓存里的原始值。
- 缓存项的查找、填充、作废、比对都要经过框架的入口，业务不自己攒一个 Map。
- 填充函数、失效回调、版本来源三类扩展点各自只做自己该做的事：填充只取数据，失效回调只作废不重建，版本来源只报告新旧。

### 你写什么

- （S38）一个键的比较办法和一个填充函数，几行；填充函数只读取和计算，不自己改状态。
- （S38）一个填充时限，一行配置，必填。
- （S38）可选的负结果有效期，一行配置。
- （S39）登记时声明依赖范围和一个失效回调，回调只删副本，几行，不查库、不重建。
- （S40）一个版本来源（怎么拿到源头当前的版本号）和一个重新获取函数，各几行；重新获取函数返回数据时要带上取数据之前读到的版本号。
- 可选的期限、等待超时、来源不可用时的回退处理，各一行配置。

### 写错了谁来拦

| 写错的情况 | 谁来拦 | 内核里的做法 |
|---|---|---|
| 绕过框架入口直接查数据源再自己塞进缓存 | 只能靠评审 | 内核里也只靠约定，`__lookup_slow` 是唯一入口，见 `fs/namei.c:1889` |
| 同一个键并发多次触发填充 | 运行时检查 | `d_alloc_parallel` 先按 `d_same_name` 查「正在查找」哈希表，查到就返回已有占位项，见 `fs/dcache.c:2661-2676` |
| 改源头没有走统一入口，漏通知某处缓存 | 只能靠评审 | 内核里也只靠约定，`mm/` 下有 13 个文件各自调 `mmu_notifier_invalidate_range_start`，没有机器检查漏调，见 `include/linux/mmu_notifier.h:433` |
| 失效回调里顺手重建或再去改源头 | 只能靠评审 | 内核里也只靠约定，仅文档注释写明不许建新 `sptes`，见 `include/linux/mmu_notifier.h:136` |
| 版本号比较用了「小于」却不保证单调 | 只能靠评审 | 内核里也只靠约定：文档要求用 `inode_eq_iversion` 这个函数比，不直接比原始数字，见 `include/linux/iversion.h:285` |
| 负结果或过期期限没写有效期，变成永久记为「没有」 | 启动时校验 | 内核里负钥匙默认 60 秒过期，是写死的常量 `key_negative_timeout`，不是任选，见 `security/keys/request_key.c:20` |
| 填充函数失败被当成「确实没有」静默缓存下来 | 运行时检查 | `folio_test_uptodate` 失败时返回 `-EIO`，不会被当成最终结果，见 `mm/filemap.c:2508` |
| 注销登记后仍有回调在执行 | 运行时检查 | `mmu_notifier_unregister` 摘链之后 `synchronize_srcu` 等回调跑完，见 `mm/mmu_notifier.c:830` |

表里前三种「谁来拦」的行，落地成业务框架时应当做成 `build()` 时的检查或测试。

## 变体：怎么选

<!-- gen:variants:begin -->
先回答这个问题：**源头变了以后，由谁负责让这一份作废？**

| 变体 | 什么时候用它 | 它规定了什么 | 详细 |
|---|---|---|---|
| **S38 未命中填充** | 先定怎么填：没有就由框架去取，同一份同时只取一次。另外两种都建在它上面。 | 使用者只管按键来要；缓存里没有时，由框架调实现者给的填充函数去取，同一个键同时只填一次，其他人等这一次的结果；确实没有的，也可以记一条「没有」。 | [规格卡](S38-fill-on-miss.md) · [源码走读](https://github.com/amwtke/x-shape/blob/master/shapes/examples/S38-fill-on-miss.md) |
| **S39 改时通知失效** | 改源头的地方数得过来，改的一方找得到所有副本：改的时候通知它们作废。 | 缓存的持有者事先登记自己依赖什么；改源头只能走统一入口，入口按登记逐个调失效回调。回调里只作废，不重建，下次用到再填。 | [规格卡](S39-invalidate-on-change.md) · [源码走读](https://github.com/amwtke/x-shape/blob/master/shapes/examples/S39-invalidate-on-change.md) |
| **S40 用时校验** | 改的一方找不到副本（太多，或者在别的进程、别的机器上）：源头只管把版本号加一，用的人每次用之前比一下。 | 缓存项里存一个版本号（或期限）；源头每次变化只把自己的版本号加一，不去找任何缓存；用的人用之前比一下，对不上就丢掉重取。 | [规格卡](S40-validate-on-use.md) · [源码走读](https://github.com/amwtke/x-shape/blob/master/shapes/examples/S40-validate-on-use.md) |
<!-- gen:variants:end -->

## Linux 内核里

三个变体的证据强弱不一样：用时校验最强（5 个独立子系统都六步齐全），未命中填充和改时通知失效都是 4 个子系统，但各自有一家没有完全走完全部步骤。

| 变体 | 内核里的哪一块 | 框架是谁 | 接进来的各家要写什么 |
|---|---|---|---|
| S38 | 目录项缓存 | `__lookup_slow`（`fs/namei.c:1889`）、`d_alloc_parallel`（`fs/dcache.c:2597`） | 文件系统填 `i_op->lookup` 作为填充函数，查不到的调 `d_add(dentry, NULL)` 建负目录项 |
| S38 | SUNRPC 通用缓存框架 | `sunrpc_cache_lookup_rcu`（`net/sunrpc/cache.c:149`）、`cache_check`（`:347`） | 各使用方（nfsd 等）填 `detail->cache_upcall`，向用户态发起请求 |
| S39 | 页表变更通知 | `mm/mmu_notifier.c`、`include/linux/mmu_notifier.h` | 登记方（如 KVM）实现 `invalidate_range_start`、`invalidate_range_end`，回调里只作废不重建 |
| S39 | SELinux 访问向量缓存 | `avc_ss_reset`（`security/selinux/avc.c:954`） | 启动时登记的 3 个回调（网络缓存、LSM 通知、审计规则）各自冲掉自己的缓存 |
| S40 | 网络路由与套接字路由 | `dst_check`（`include/net/dst.h:488`）、`sk_dst_check`（`net/core/sock.c:625`） | 各协议实现 `dst->ops->check`，比自己的 `rt_genid` 或序号 |
| S40 | NFS 目录项缓存 | `d_revalidate` 入口（`fs/namei.c:1026`）、`nfs_check_verifier`（`fs/nfs/dir.c:1550`） | 目录维护 `cache_change_attribute` 作版本号，目录项记下 `d_time` |

每个变体各有一页源码走读，见上面「变体：怎么选」表格的最后一列。

## 对应的设计模式

<!-- gen:gof:begin -->
| 模式 | 关系 | 说明 | 业界软件里的例证 |
|---|---|---|---|
| 代理 Proxy | 部分 | 缓存代理：挡在真正的数据源前面，有就直接给，没有才去取。S38 是它加上「同一份只取一次」的规矩。 | [Spring](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spring.md)：`@Cacheable(sync = true)`、`Cache.get(key, valueLoader)` |
| 观察者 Observer | 部分 | S39 的失效通知是观察者：副本的持有者登记，源头变了挨个通知。多的规矩是回调里只许作废，不许重建。 | [Redis](https://github.com/amwtke/x-shape/blob/master/shapes/compare/redis.md)：`CLIENT TRACKING` |
| 享元 Flyweight | 相关 | 享元也是按键共享同一份对象，但它共享的东西不会变，没有失效的问题。 |  |

23 个模式的完整对照见 [compare/design-patterns.md](https://github.com/amwtke/x-shape/blob/master/shapes/compare/design-patterns.md)，例证的出处在各软件的对照页里。
<!-- gen:gof:end -->

## 别用错

<!-- gen:confuse:begin -->
- 和 X07 的乐观重试环（S13）：都在比版本号。S13 比完是整段重做自己的修改；S40 比完是丢掉旧副本重新取。
- 和 X12 的事件通知链（S20）：S39 的通知走的就是通知链，多出来的规矩是：改源头只能走统一入口，回调里只作废、不重建。
- 和 X16 的心跳与租约（S37）：给缓存项一个过期时间最省事，但它只保证「最多旧这么久」；要求改了马上看到，用 S39 或 S40。
- 和 X10 发布与下线：缓存项被作废时可能还有人正拿着用，先摘掉、等用完再释放，照 X10。
- S39 和 S40：S39 是推，改的人负责通知，漏通知一处就留下一份旧的；S40 是拉，改的人只改版本号，代价是每次用都要比一下。
<!-- gen:confuse:end -->

## 最小示意

场景：商品价格缓存。未命中时只有一个请求去查库，其余等待；后台改价走统一入口，改完通知各处缓存作废。主要演示 S38 加 S39。

下面是示意，没有编译过，类名和方法名都不是定稿。

```java
enum Source { PRICE }   // 业务名落在枚举上

InvalidationGate<Source> gate = InvalidationGate.<Source>builder("商品")
    .timing(Timing.AFTER_CHANGE)
    .subscribe(Sub.of("价格缓存")
        .dependsOn(Scope.key())
        .onInvalidate((ctx, sku) -> priceCache.evict(sku)))   // 回调里只作废
    .build();

LoadingCache<SkuId, Price> priceCache = LoadingCache.<SkuId, Price>builder("商品价格缓存")
    .keyBy(ctx -> ctx.sku())
    .loader(ctx -> priceRepo.findBySku(ctx.sku()))   // 没命中时调它，并发只调一次
    .negativeTtl(Duration.ofSeconds(30))
    .fillTimeout(Duration.ofSeconds(3))              // 必填
    .build();

Price p = priceCache.get(sku);                       // 查价：未命中自动填
gate.change(Source.PRICE, sku, ctx -> priceRepo.update(sku, newPrice));  // 改价：唯一入口，改完通知作废
```

- **框架规定死的**：查找只走 `priceCache.get`，未命中并发只触发一次 `loader`；改价只走 `gate.change`，改完按登记逐个调失效回调，回调里只能作废不能重建。
- **业务自由填的**：键的比较办法、加载函数、填充时限、负结果有效期、依赖范围、失效回调里具体删哪个键。
- **build() 会拒绝的**：`LoadingCache` 缺 `loader` 或填充时限；`InvalidationGate` 的登记缺依赖范围或失效回调；负结果有效期填了却小于等于零。
- **和 S40 的分界**：如果价格的使用方分布在很多服务、改价的人找不全所有缓存，就不该用 `InvalidationGate` 去登记通知，而是让 `priceRepo` 对外暴露一个只增的修订号，各服务自己在用价格之前比对一次，那是 S40 用时校验，取用价格的地方要改成带版本号的统一入口。
