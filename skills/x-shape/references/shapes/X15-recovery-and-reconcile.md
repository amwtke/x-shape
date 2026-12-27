<!-- 由 tools/build_skill.py 从 shapes/X15-recovery-and-reconcile.md 生成，不要手改。原文：https://github.com/amwtke/x-shape/blob/master/shapes/X15-recovery-and-reconcile.md -->

# X15 恢复与对账：做到一半进程没了，回来能接着做完或撤干净

<!-- gen:head:begin -->
> **回答的问题**：一件事做到一半，进程没了（宕机、重启、发布）：回来以后怎样知道做到哪儿了，怎样接着做完或撤干净？
> **变体**：[S33 意图日志与重放](S33-intent-log-replay.md)、[S34 待办标记与重做](S34-dirty-mark-redo.md)、[S35 期望状态对账](S35-desired-state-reconcile.md)
> **对应的设计模式**：命令（部分）；备忘录（相关）
> **也叫**：预写日志（WAL）、redo log、发件箱（Outbox）里没发出去的重发、断点续传、补偿任务、对账、调谐循环（reconcile loop）、声明式配置、幂等重做
<!-- gen:head:end -->

## 这个构形是什么

<!-- gen:what:begin -->
动手之前先在持久的地方留下痕迹；回来以后由框架统一读这些痕迹，把没做完的接着做完或撤掉。留什么痕迹有三种：记下每一件要做的事；只记哪里可能没做完；什么过程都不记，只存「应该是什么样」，回来和现状比。业务只写「怎么重做一遍」，并保证重做多少遍结果都一样。

**生活里的例子**

- 装修施工单：每项开工前登记、完工后打勾；换了工人，照着单子把没打勾的接着干。
- 借书卡：书借走时卡片留在盒子里，还回来才抽走；盘点时盒子里还剩哪几张，就去追哪几本。
- 空调设 26 度：它不记自己开过几次压缩机，只管量现在几度、差多少补多少；停电再来电也一样。

**业务里的例子**

- 下单要扣库存、建订单、发券，做到第二步服务重启：回来得知道哪张单卡在半路，接着做完或者退回去。
- 批量打款跑到一半任务被杀：重跑时不能给已经打过的人再打一遍。
- 订单先置为「处理中」再去调支付；补偿任务定时扫停在「处理中」太久的单子，统一去查一次结果。
- 以 ERP 的库存为准，定时把电商平台上的库存改成一致。

**业务文档里出现这些说法，就该想到它**：「宕机恢复」「重启后继续」「断点续传」「补偿任务」「对账」「最终一致」「幂等」「以某个系统为准」
<!-- gen:what:end -->

> **机器能检查的描述**：[formal/X15-recovery-and-reconcile.md](https://github.com/amwtke/x-shape/blob/master/formal/X15-recovery-and-reconcile.md)。这个构形的规则在那里写成了检查器能跑的形式，和编程语言无关；落地时要定哪几件事、每种选择会有什么后果，也在那一页。

## 来历

这个构形是从 Linux 内核里「进程或机器突然没了，回来要能接着做」的三类场景总结出来的。第一类是文件系统的日志：XFS 的延迟操作日志（先记下要做什么，做完再记一条完成）、ext4 的快速提交（ext4 里只记最近几次改动的小日志）、ntfs3（内核里的 NTFS 文件系统驱动）的重做日志。第二类是只记「哪里可能没做完」：孤儿 inode 链（文件已删但还有人打开，内核先把它挂进一条链，重启后统一清理），以及 md、dm（内核里做软件 RAID 和卷管理的两套代码）的脏区记录（写之前先标出哪块区域可能不一致）。第三类是什么都不记、只存期望：网络设备的特性、蓝牙的扫描模式、NVMe（内核里的固态硬盘驱动）的命名空间扫描。逐个变体的细节见下面「Linux 内核里」一节。

| 取自哪个系统 | 它在那里解决什么问题 | 总结成了哪个变体 |
|---|---|---|
| XFS 延迟操作，`fs/xfs/libxfs/xfs_defer.c:276`，`xfs_defer_create_intent` | 一批改动要分好几个事务做，动手前先把意图写进日志，挂载时把没做完的补做完 | S33 意图日志与重放 |
| ext4 快速提交，`fs/ext4/fast_commit.c:2197`，`ext4_fc_replay` | 把「改了什么」记进快速提交区，重启后按标签一条条回放 | S33 意图日志与重放 |
| ntfs3 日志，`fs/ntfs3/fslog.c:3057`，`do_action` | 每条日志记录带重做和撤销两个操作码，恢复时按操作码分派 | S33 意图日志与重放 |
| ext4 孤儿链，`fs/ext4/orphan.c:101`，`ext4_orphan_add` | 删文件做到一半断电，把这个 inode 挂进链，挂载时统一截断或删除 | S34 待办标记与重做 |
| dm 脏区，`drivers/md/dm-region-hash.c:521`，`mark_region` | 镜像写下去之前先标「这块脏了」，重启后把脏区重新同步一遍 | S34 待办标记与重做 |
| XFS 未链接链，`fs/xfs/xfs_log_recover.c:2850`，`xlog_recover_process_iunlinks` | 日志恢复完以后，把还挂在链上的 inode 逐个释放 | S34 待办标记与重做 |
| 网络设备特性，`net/core/dev.c:11031`，`ndo_set_features` | 期望特性和现有特性不一样，才通知驱动去改 | S35 期望状态对账 |
| 蓝牙扫描模式，`net/bluetooth/hci_sync.c:3501`，`HCI_PSCAN` | 由标志算出期望的扫描模式，和现状位对得上就一个命令都不发 | S35 期望状态对账 |
| NVMe 命名空间扫描，`drivers/nvme/host/core.c:4533`，`NVME_AER_NOTICE_NS_CHANGED` | 每次重新向设备问一遍有哪些命名空间，漏了通知就再排一次扫描 | S35 期望状态对账 |

S34 在 7 个互相独立的子系统里出现（ext4、btrfs、f2fs、ubifs、XFS、md、dm），是三个变体里证据最足的。S33 有 5 个子系统记「操作」并据此补做（XFS、ext4 快速提交、ntfs3、dm-vdo、nvdimm BTT），但完整走完全部六步的只有 3 家（XFS、ext4 快速提交、ntfs3），而真正「每种类型一个处理函数」的只有 XFS 一家，其余用 switch 或只有一种记录，所以它在内核里没有那么常见。S35 有 3 家每一步都满足（网络设备、蓝牙、NVMe），另有 2 家只满足一部分（声卡电源、调度域）；它的「现状」在多数子系统里是软件里的一份镜像，不是每次去硬件上查，只有 NVMe 是每次向设备问。

## 使用场景

需求里只要写了「宕机后继续」「重启后接着做」「卡住的单子要补偿」「以某个系统为准、定时对齐」，就该想到它，并先问一句：回来以后，靠什么知道还差什么。要调的动作只能再做一次（扣款、发短信）选 S33，重做只有一种办法选 S34，现状问得出来、动作是「设成这样」选 S35。

- **批量打款不能重打（S33）**。需求写「批量打款跑到一半任务被杀，重跑时不能给已经打过的人再打一遍」。不用它时，重跑只能从头来，靠人工翻流水找出哪些人打过，漏一个就是事故。用了之后，每笔打款动手前先记一条意图，做完记一条完成，重启后框架把有意图、没完成的交给重放函数，每次外部调用都带由意图编号派生的幂等键。业务只写「怎么打一笔」和「重放时怎么确认这笔是否已打」。以后加一种付款方式，只多填一行操作类型。

- **下单与发消息（S33）**。需求写「下单成功后要发一条通知，服务重启也不能丢，也不能重复发」。不用它时，订单事务提交后直接调消息队列，调之前进程没了，通知就永远丢了。用了之后，订单和一条「待发消息」在同一个本地事务里写入，发完记完成，重启后把没发完的补发（Spring 的 Event Publication Registry 就是这个做法）。业务只写「发一条」，并带幂等键。以后多一种通知，只多填一种操作类型。

- **下单扣库存建订单发券（S33）**。需求写「下单要扣库存、建订单、发券，做到一半服务重启，回来要接着做完或退回去」。不用它时，三步写在一个方法里，半路挂了谁也不知道停在哪，各步的补救办法还不一样。用了之后，每一步先记意图再做，重启后按类型找各自的重放和取消函数：扣库存的补扣，发券的补发。业务只写每种操作的执行、重放和取消。以后加一步「送积分」，只加一种操作。

- **支付单卡在处理中（S34）**。需求写「支付单先置成『处理中』再去调支付渠道，定时任务把卡住太久的单子统一去查一次结果」。不用它时，每个人自己写一个扫表脚本，有的把正在处理的单子也扫进去，有的查到结果后重复入账。用了之后，框架在动手前登记标记，做完清掉，重启或定时扫描时把超龄的标记交给同一个重做函数，业务只写「去渠道查一次，已付补成已付，未付关闭，查不到留着」。以后接一个新渠道，只改这个重做函数里的查询。

- **大文件分片上传（S34）**。需求写「上传到一半进程重启了，要把没传完的临时目录清掉」。不用它时，临时文件越积越多，清理脚本靠文件名猜哪个是废的。用了之后，开始上传时登记临时目录，合并完成后划掉，重启后剩下的统一删，不管传到了第几片。业务只写「怎么清一个目录」，并保证清多少遍都一样。以后加一种附件类型，只登记它自己的目录。

- **改一行打一个待同步标记（S34）**。需求写「改了商品信息要同步到搜索引擎，出问题时能把没同步的补上」。不用它时，同步失败只记一行日志，之后没人知道少了哪些。用了之后，改动时在同一个事务里给该行打「待同步」，同步成功才清，出问题就把所有带标记的整批重推，目标端按键覆盖。业务只写「推一个商品」。以后加一张表，只登记它的键。

- **库存以 ERP 为准（S35）**。需求写「以 ERP 的库存为准，定时把电商平台上的库存改成一致」。不用它时，ERP 一改库存就推一个「减 3」，推丢一次就永远差 3，平台被人手工改了也没人发现。用了之后，只保存期望（ERP 的数），每次触发都是读 ERP、读平台、不一样就设成 ERP 的值；ERP 改了、平台被改了、服务重启，走的是同一条路。业务只写读两边和「设成这个数」。以后接一个新平台，只填它的读和写。

- **表结构随版本升级（S35）**。需求写「应用启动时，把数据库表结构升到当前版本」。不用它时，靠人手工跑脚本，漏跑哪个环境就缺哪个。用了之后，启动时拿脚本清单和库里已执行的记录比，只执行还缺的那些（Spring Boot 启动时调用的 Flyway `migrate()` 就是这个做法）。业务只写每个脚本，且脚本不改旧的、只往后加。以后加一个版本，只多放一个脚本。

**不适合的场景**

- 进程还活着，某一步失败了要按相反顺序撤销已做完的步骤：用 X05 步骤链与撤销，不用恢复。两者常一起用。
- 所有改动能做成「验过之后一步生效」，中途断了等于没做：用 X06 先验后提交，不用恢复；做不到一次生效才轮到 X15。
- 进程还在，只是调外部接口超时、和别人撞车，当场再试几次：用 X07 重试与升级。
- 现状查不出来，动作又只能「再做一次」，却想用 S35：别硬套，退回 S33 加幂等键或 S34。

## 你早就见过它

<!-- gen:seen:begin -->
**Linux 内核里**：XFS 的延迟操作日志、ext4 的孤儿 inode 链、网卡特性的 `wanted_features`。详见下面「Linux 内核里」一节。

**业界软件里最常见的几处**（每一行都对照官方文档或官方源码核对过）：

| 软件 | 在哪里 | 怎么对上的 | 变体 |
|---|---|---|---|
| [MySQL](https://github.com/amwtke/x-shape/blob/master/shapes/compare/mysql.md) | redo log、崩溃恢复 | 改数据前先记 redo log；意外关机后，没落到数据文件的修改在初始化时、接受连接之前自动重放。 | S33 |
| [Redis](https://github.com/amwtke/x-shape/blob/master/shapes/compare/redis.md) | `appendonly`、AOF | 开了 AOF，每条改数据的命令先追加进日志文件；重启时把日志重放一遍重建数据；日志太长时后台重写成最短的命令序列。 | S33 |
| [Spring Boot](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spring-boot.md) | `Flyway.migrate()`、`spring-boot-starter-flyway` | 应用启动时调一次 `migrate()`：Flyway 拿脚本和库里已执行的记录比，只执行还缺的那些。 | S35 |
| [Elasticsearch](https://github.com/amwtke/x-shape/blob/master/shapes/compare/elasticsearch.md) | `index.translog.durability`、translog | 写操作先记进 translog（默认确认前先落盘）；分片恢复时，还没进 Lucene 提交的操作从 translog 重放；flush 之后开新的一代。 | S33 |
| [Spring](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spring.md) | `IncompleteEventPublications`、Event Publication Registry | 发布事件时，在原业务事务里给每个监听器写一条登记；监听器做完才标成完成；没做完的留着，可以手动重发，或设 `spring.modulith.events.republish-outstanding-events-on-restart` 在重启时重发。 | S33 |
| [MySQL](https://github.com/amwtke/x-shape/blob/master/shapes/compare/mysql.md) | `SOURCE_AUTO_POSITION`、`gtid_executed` | 副本握手时报上自己已有的 GTID 集合，源端只发集合里没有的事务。 | S35 |

<details>
<summary>全部 19 处对照：Spring 2、Spring Boot 1、Redis 3、Kafka 3、MySQL 3、Node.js 1、Python 2、Spark 2、Elasticsearch 2（点开看）</summary>

写着「部分对应」的行，是只对上一部分，差在哪里写在同一格里。出处链接在各软件的对照页。

| 软件 | 在哪里 | 怎么对上的 | 变体 |
|---|---|---|---|
| [Spring](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spring.md) | `IncompleteEventPublications`、Event Publication Registry | 发布事件时，在原业务事务里给每个监听器写一条登记；监听器做完才标成完成；没做完的留着，可以手动重发，或设 `spring.modulith.events.republish-outstanding-events-on-restart` 在重启时重发。 | S33 |
| [Spring](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spring.md) | Spring Batch 的 `JobRepository`、`ExecutionContext` | 部分对应：作业重启时，框架从库里取回上一次执行存下的 `ExecutionContext`（放着重启要用的状态），同一个作业实例接着做；记的是进度，不是「要做什么」的意图，也没有按类型查表的重放函数。 | S33 |
| [Spring Boot](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spring-boot.md) | `Flyway.migrate()`、`spring-boot-starter-flyway` | 应用启动时调一次 `migrate()`：Flyway 拿脚本和库里已执行的记录比，只执行还缺的那些。 | S35 |
| [Redis](https://github.com/amwtke/x-shape/blob/master/shapes/compare/redis.md) | `appendonly`、AOF | 开了 AOF，每条改数据的命令先追加进日志文件；重启时把日志重放一遍重建数据；日志太长时后台重写成最短的命令序列。 | S33 |
| [Redis](https://github.com/amwtke/x-shape/blob/master/shapes/compare/redis.md) | `PSYNC` | 副本重连时报上自己的复制 ID 和已处理的偏移量，主节点只补缺的那一段；补不了就退回全量同步。 | S35 |
| [Redis](https://github.com/amwtke/x-shape/blob/master/shapes/compare/redis.md) | Sentinel 的 `SENTINEL` 配置重设 | 部分对应：即使没有故障转移，Sentinel 也会把声称自己是主的副本、连错主的副本改回正确的主；但它是持续监测，不是读一份保存好的期望再算差。 | S35 |
| [Kafka](https://github.com/amwtke/x-shape/blob/master/shapes/compare/kafka.md) | `transaction.state.log.num.partitions`、事务日志 | 部分对应：事务协调器提交前先往事务日志写 PREPARE_COMMIT 或 PREPARE_ABORT，写完标记后再记 COMMITTED 或 ABORTED，日志是它的状态存储；故障后新协调器怎样接着做完，没有在官方页面核实到，不写。 | S33 |
| [Kafka](https://github.com/amwtke/x-shape/blob/master/shapes/compare/kafka.md) | `.kafka_cleanshutdown`、`recovery-point-offset-checkpoint` | 部分对应：正常关机才写 `.kafka_cleanshutdown`；重启时没有它，就从恢复点之后的日志段起逐个检查修复，有它就跳过；记的是「可能没刷盘」的区域，不区分当时做到哪一步。 | S34 |
| [Kafka](https://github.com/amwtke/x-shape/blob/master/shapes/compare/kafka.md) | Connect 的 `TargetState`、`processTargetStateChanges` | connector 的期望状态（`STARTED`、`PAUSED`、`STOPPED`）单独存在配置存储里，herder 发现变化就把它推给 worker，让任务转到期望状态。 | S35 |
| [MySQL](https://github.com/amwtke/x-shape/blob/master/shapes/compare/mysql.md) | redo log、崩溃恢复 | 改数据前先记 redo log；意外关机后，没落到数据文件的修改在初始化时、接受连接之前自动重放。 | S33 |
| [MySQL](https://github.com/amwtke/x-shape/blob/master/shapes/compare/mysql.md) | `mysql.innodb_ddl_log` | DDL 先把「怎么前滚、怎么回滚」写进这张隐藏表，再动手，最后重放并删掉；执行中停机的，恢复时按数据字典事务是否已提交，前滚或回滚。 | S33 |
| [MySQL](https://github.com/amwtke/x-shape/blob/master/shapes/compare/mysql.md) | `SOURCE_AUTO_POSITION`、`gtid_executed` | 副本握手时报上自己已有的 GTID 集合，源端只发集合里没有的事务。 | S35 |
| [Node.js 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/nodejs.md) | arborist 的 `reify`、`Diff.calculate` | 把期望的依赖树和磁盘上实际的树求差，只对增、删、改的节点动手，没变的原样保留。 | S35 |
| [Python 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/python.md) | Celery 的 `task_acks_late` | 部分对应：消息做完才确认，没确认就等于没做完；但默认情况下工人进程突然退出也会确认，要再开 `task_reject_on_worker_lost` 才会重投。 | S34 |
| [Python 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/python.md) | Django 的 `migrate` | 把数据库状态和当前的模型与迁移文件对齐；不带参数就运行所有 app 的全部迁移；`--check` 会在检测到未执行的迁移时以非零状态退出。 | S35 |
| [Spark](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spark.md) | `MicroBatchExecution`、offset log、commit log | 每批开跑前先把要处理的偏移范围写进 offset log，做完写 commit log；重启时发现最后一批有偏移没提交，就按同一范围重跑，配幂等的输出端。 | S33 |
| [Spark](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spark.md) | `ExecutorAllocationManager` | 部分对应：目标执行器数随待办和在跑的任务数调整，管理器按目标去增减；但目标是根据负载算出来的，不是用户保存的期望。 | S35 |
| [Elasticsearch](https://github.com/amwtke/x-shape/blob/master/shapes/compare/elasticsearch.md) | `index.translog.durability`、translog | 写操作先记进 translog（默认确认前先落盘）；分片恢复时，还没进 Lucene 提交的操作从 translog 重放；flush 之后开新的一代。 | S33 |
| [Elasticsearch](https://github.com/amwtke/x-shape/blob/master/shapes/compare/elasticsearch.md) | `IndicesClusterStateService` | 每个节点收到新的集群状态，就和本机已有的索引和分片比，该删的删、该建的建、该更新的更新。 | S35 |

</details>
<!-- gen:seen:end -->

## 用起来是什么样

### 框架管什么

- （S33、S34）动手前先把意图或标记落到重启后还在的地方，确认落盘才动手。业务代码不直接写它们。
- （S33）做完的完成记录和业务改动写在同一个本地事务里，两者要么都在要么都不在。
- 重启时由框架先扫一遍，处理完才对外服务；恢复没完成时，入口返回「未就绪」。
- （S33）有意图没完成的，按操作类型找到对应的重放函数；日志里出现没登记的类型，启动失败，不静默跳过。
- （S34）还留着标记的对象，统一交给同一个重做函数；框架不按标记类型分派。
- （S35）所有触发（期望变了、现状变了、重启、周期兜底）都进同一个同步函数，触发的人只说「去对一下」，不说改了什么。同一个对象的同步串行执行。
- （S33、S34）日志或标记要有回收办法，太久没完成的要告警；（S35）失败时期望原样保留，下次触发再比。

### 你写什么

- （S33）每种操作一组函数：建意图、执行一步、建完成、重放、取消（可以写「无需」），每个几行。重放函数必须可重复执行，写在操作定义里。
- （S33）每个外部调用带一个由意图编号派生的幂等键，一行，写在执行和重放函数里。
- （S34）一个重做函数，只看对象现在的样子，十来行；再加标记存放处和「太新的标记不碰」的最短年龄，各一行配置。
- （S35）读期望、读现状、「设成这样」三个函数，各一两行；比较函数可选。「设成这样」必须重复调用结果不变。
- 失败处理（重试上限、退避、耗尽后告警）和周期兜底，一两行配置，写在定义末尾。
- 业务名字（操作类型、重做结果）落在枚举上，不散在字符串里。

### 写错了谁来拦

| 写错的情况 | 谁来拦 | 内核里的做法 |
|---|---|---|
| 动手前没登记上就开始做 | 运行时检查 | ubifs 创建孤儿时登记失败就退出，不继续，见 `fs/ubifs/dir.c:173` 的 `ubifs_add_orphan`；先登记后动手的次序本身内核里只靠约定 |
| 日志里有没登记重放函数的操作类型 | 运行时检查 | 力度不一：ext4 的 switch 走到 `default` 返回错误码，见 `fs/ext4/fast_commit.c:2279` 的 `-ECANCELED`；ntfs3 只报一条警告，见 `fs/ntfs3/fslog.c:3221` 的 `WARN_ON`；XFS 的类型表是手写数组，漏登记没有编译期检查，见 `fs/xfs/xfs_log_recover.c:1803` 的 `xlog_recover_item_ops` |
| 重放或重做函数不能重复执行 | 只能靠评审 | 内核里也只靠约定，只有 ext4 把它写成注释，没有机器检查，见 `fs/ext4/fast_commit.c:108` 的 `idempotent` |
| 日志里的记录是坏的，却硬做 | 运行时检查 | XFS 重放前先验证，不过就报文件系统损坏，见 `fs/xfs/xfs_bmap_item.c:509` 的 `XFS_CORRUPTION_ERROR` |
| 重启后没先扫日志就对外服务 | 只能靠评审 | 内核里也只靠约定，次序由挂载流程里的调用位置决定，见 `fs/ext4/super.c:5693` 的 `ext4_orphan_cleanup` |
| 标记清得比做完早（S34） | 运行时检查 | dm 在写失败过的区域上不挂「干净」链表，靠状态字段挡住，见 `drivers/md/dm-region-hash.c:571` 的 `DM_RH_NOSYNC`；ext4、btrfs 的「做完再删」内核里只靠约定 |
| 现状在「设成这样」成功之前就改了（S35） | 只能靠评审 | 内核里也只靠约定，声卡电源先改 `w->power` 再写寄存器，写失败也不补，见 `sound/soc/soc-dapm.c:1896` |
| 同一个对象的同步同时跑了两份（S35） | 运行时检查 | 特性更新要求持有 rtnl 锁，没持有会被调试检查报出来，见 `net/core/dev.c:11010` 的 `ASSERT_RTNL` |

表里写「只能靠评审」的行，以及「定义里漏了重放函数、取消声明、幂等键、期望或现状函数」这几条，落地成业务框架时应当做成 `build()` 时的检查或测试。

## 变体：怎么选

<!-- gen:variants:begin -->
先回答这个问题：**回来以后，靠什么知道还差什么？**

| 变体 | 什么时候用它 | 它规定了什么 | 详细 |
|---|---|---|---|
| **S33 意图日志与重放** | 每件事不一样，重做得知道当时想做什么：动手前记一条意图，做完记一条完成。 | 动手之前先把「要做什么」写到持久的地方，做完再记一条「做完了」；重启后先读日志，把有意图、没完成的按类型交给对应的重放函数做完或撤掉。 | [规格卡](S33-intent-log-replay.md) · [源码走读](https://github.com/amwtke/x-shape/blob/master/shapes/examples/S33-intent-log-replay.md) |
| **S34 待办标记与重做** | 重做的办法只有一种，只需要知道哪些对象可能没做完：动手前留个记号，做完擦掉。 | 不记每一步做了什么，只在动手前给对象留一个「可能没做完」的记号，做完擦掉；重启后把还留着记号的对象统一重做一遍，不管当时做到哪一步。 | [规格卡](S34-dirty-mark-redo.md) · [源码走读](https://github.com/amwtke/x-shape/blob/master/shapes/examples/S34-dirty-mark-redo.md) |
| **S35 期望状态对账** | 现状查得出来，动作是「设成这样」而不是「再做一次」：只存期望，回来和现状一比，差什么补什么。 | 不记过程，只保存「应该是什么样」。一个同步函数读出现状和期望比，差什么补什么；期望变了、现状变了、重启之后，都只是再跑一遍这个函数。 | [规格卡](S35-desired-state-reconcile.md) · [源码走读](https://github.com/amwtke/x-shape/blob/master/shapes/examples/S35-desired-state-reconcile.md) |
<!-- gen:variants:end -->

## Linux 内核里

S34 证据最足，有 7 个互相独立的子系统在用；S33 记「操作」并补做的有 5 家，走完全部六步的只有 3 家，真正「每种类型一个处理函数」的只有 XFS；S35 有 3 家每一步都满足，另有 2 家只满足一部分，而且「现状」多数是软件里的镜像，只有 NVMe 每次向设备问。

| 变体 | 内核里的哪一块 | 框架是谁 | 接进来的各家要写什么 |
|---|---|---|---|
| S33 | XFS 延迟操作与日志恢复 | `fs/xfs/xfs_log_recover.c:2589` 的 `xlog_recover_process_intents` 对剩下的意图逐个调 `recover_work`，类型表在 `fs/xfs/xfs_log_recover.c:1803` 的 `xlog_recover_item_ops` | 各类延迟操作填 `struct xfs_defer_op_type` 的回调，含 `recover_work`，见 `fs/xfs/libxfs/xfs_defer.h:49`；`recover_work` 有 10 处，分在 6 个文件 |
| S33 | ext4 快速提交 | `fs/ext4/fast_commit.c:2197` 的 `ext4_fc_replay` 按标签 switch | 每个标签一个重放函数，如 `fs/ext4/fast_commit.c:1503` 的 `ext4_fc_replay_link`；只有 ext4 一家注册回调 |
| S33 | ntfs3 日志 | `fs/ntfs3/fslog.c:3057` 的 `do_action` 里一个大 switch | 每条记录带 `redo_op` 与 `undo_op`，见 `fs/ntfs3/fslog.c:72` |
| S34 | 孤儿 inode 链（ext4、btrfs、f2fs、ubifs）与 XFS 未链接链 | `fs/ext4/orphan.c:378` 的 `ext4_orphan_cleanup` 在挂载时统一扫；XFS 在日志恢复后调 `fs/xfs/xfs_log_recover.c:3541` 的 `xlog_recover_process_iunlinks` | 登记与摘除各一个函数，如 `fs/ext4/orphan.c:101` 的 `ext4_orphan_add`；重做是同一种清理，不按类型分 |
| S34 | md 写意图位图与 dm 脏区日志 | `drivers/md/md.c:9699` 的 `sync_request` 把所有脏区交给同一种重新同步；dm 在 `drivers/md/dm-region-hash.c:521` 的 `mark_region` 登记 | md 各 RAID 级别写 `sync_request`；dm 的日志后端写 `mark_region`、`clear_region`，见 `include/linux/dm-dirty-log.h:29` 的 `struct dm_dirty_log_type` |
| S35 | 网络设备特性与地址表 | `net/core/dev.c:11003` 的 `__netdev_update_features`；`net/core/dev_addr_lists.c:315` 的 `__hw_addr_sync_dev` | 驱动写 `ndo_fix_features`、`ndo_set_features`、`ndo_set_rx_mode`；drivers 下有 104 个文件含 `ndo_set_features` |
| S35 | 蓝牙扫描模式 | `net/bluetooth/hci_sync.c:3476` 的 `hci_update_scan_sync`，期望由标志和白名单算出来 | 没有扩展点；各处入口都只调这一个函数，现状位在命令成功后由 `net/bluetooth/hci_event.c:473` 的 `set_bit(HCI_PSCAN` 更新 |
| S35 | NVMe 命名空间扫描 | `drivers/nvme/host/core.c:4488` 的 `nvme_scan_work`，期望在设备那边，每次从设备读 | 每个命名空间走 `nvme_scan_ns`；通知漏了时靠 `drivers/nvme/host/core.c:4533` 的 `NVME_AER_NOTICE_NS_CHANGED` 重新排扫描 |

每个变体各有一页源码走读，见上面「变体：怎么选」表格的最后一列。

## 对应的设计模式

<!-- gen:gof:begin -->
| 模式 | 关系 | 说明 | 业界软件里的例证 |
|---|---|---|---|
| 命令 Command | 部分 | S33 把「要做的事」变成一条能存下来、能重放的记录，是命令模式里「可记录、可重做」的那一半。 | [Redis](https://github.com/amwtke/x-shape/blob/master/shapes/compare/redis.md)：`appendonly`、AOF |
| 备忘录 Memento | 相关 | 备忘录存的是对象某一刻的完整状态，用来退回去；这里存的是还没做完的事，用来接着做。 |  |

23 个模式的完整对照见 [compare/design-patterns.md](https://github.com/amwtke/x-shape/blob/master/shapes/compare/design-patterns.md)，例证的出处在各软件的对照页里。
<!-- gen:gof:end -->

## 别用错

<!-- gen:confuse:begin -->
- 和 X05 步骤链与撤销：X05 的撤销清单记在内存里，进程还活着才用得上；进程没了以后怎么接着做或撤干净，用 X15。两者常一起用：每一步动手前先记一条意图。
- 和 X06 先验后提交：X06 让「生效」只发生在一个瞬间，中途断了等于没做，用不着恢复；做不到一次生效（要调外部系统、要分几笔事务）时才需要 X15。
- 和 X07 重试与升级：X07 是进程还在、当场再试；X15 是进程没了、回来再做。两边重做的代码都必须可以重复执行。
- 和 X11 的事件位与单消费者（S21）：S21 管「有事了，叫工人来」，并把重复的触发合并掉；工人来了以后拿期望和现状比、只补差的部分，是 S35。两者配在一起，就是常说的调谐循环。
- S33、S34、S35 怎么分：要调的外部动作只能「再做一次」（扣款、发短信），用 S33 加幂等键；重做只有一种办法，用 S34；现状问得出来、动作是「设成这样」，用 S35，它最省事。
<!-- gen:confuse:end -->

## 最小示意

场景：订单先置成「处理中」再调支付渠道，补偿任务统一去渠道查一次结果。主要演示 S34。

下面是示意，没有编译过，类名和方法名都不是定稿。

```java
enum PayState   { PAID, UNPAID, UNKNOWN }                          // 业务名落在枚举上
enum RedoResult { DONE, KEEP_MARK, GIVE_UP_AND_ALERT }             // 重做只能返回这三种

static final DirtyMarkRedo<PayCtx> PAY_RECOVERY = DirtyMarkRedo.<PayCtx>builder("支付单补偿")
    .granularity(Granularity.OBJECT)                               // 标记指向一个订单
    .store(MarkStore.table("pay_pending"))                         // 持久，与订单同库，只存订单号和登记时间
    .minAge(Duration.ofMinutes(10))                                // 太新的标记不碰，免得抢在正在做的动作前面
    .redo((ctx, orderNo) -> {                                      // 只看订单现在的样子
        PayOrder o = ctx.repo().load(orderNo);
        return switch (ctx.gateway().query(o.channelNo())) {       // 向渠道查证
            case PAID    -> { ctx.repo().markPaid(o);  yield RedoResult.DONE; }   // 可重复
            case UNPAID  -> { ctx.repo().close(o);     yield RedoResult.DONE; }   // 可重复
            case UNKNOWN -> RedoResult.KEEP_MARK;                  // 查不到，留着下次
        };
    })
    .onRedoFailure(RedoResult.KEEP_MARK)
    .build();                                                      // 定义有错在这里抛异常

PAY_RECOVERY.guard(orderNo, () -> pay(orderNo));                   // 框架先登记、再做、做完才清
PAY_RECOVERY.recoverAll();                                         // 启动时先跑一次，之后定时跑
```

- **框架规定死的**：动手前先登记标记并确认落盘，登记不上就不动手；做完才清标记；重启时先扫标记，处理完才对外服务；所有标记交给同一个重做函数，不按类型分派。
- **业务自由填的**：标记粒度、标记存放处、最短年龄、重做函数怎么查证和收尾、重做失败后留着还是放弃告警。
- **build() 会拒绝的**：没有存放处或没有重做函数；存放处是纯内存的；标记里除了对象键和登记时间还有别的字段；重做返回了三种结果之外的值；既没声明最短年龄，也没声明「只在启动时扫」。
- **和 S33、S35 的分界**：如果支付渠道、库存、发券各要各的补做办法，或者外部动作只能再做一次（扣款、发短信），重做时得知道当时要做什么，就把标记换成带操作类型和参数的意图，改用 S33，每个外部调用再带幂等键。如果渠道上的状态随时问得出来，动作是「设成这样」，就不必在动手前留标记，只存期望，每次触发都比一遍，改用 S35。标记里一旦想加操作类型或旧值新值，就已经该换 S33。
