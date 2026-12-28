<!-- 由 tools/build_skill.py 从 shapes/X16-deadlines-and-heartbeats.md 生成，不要手改。原文：https://github.com/amwtke/x-shape/blob/master/shapes/X16-deadlines-and-heartbeats.md -->

# X16 期限与心跳：迟迟不结束、迟迟没动静，由框架发现并处置

<!-- gen:head:begin -->
> **回答的问题**：一件事迟迟不结束，或者对方迟迟没动静：谁来发现？到点了怎么处置？
> **变体**：[S36 请求期限与超时处置](S36-request-deadline.md)、[S37 心跳与租约](S37-heartbeat-lease.md)、[S56 代次隔离](S56-generation-fencing.md)
> **对应的设计模式**：没有直接对应的；沾边的有观察者、状态
> **也叫**：超时（timeout）、截止时间（deadline）、看门狗（watchdog）、心跳、保活（keepalive）、租约（lease）、TTL、会话过期、健康检查、存活探针、隔离令牌（fencing token）、纪元（epoch）、任期（term）、代次（generation）
<!-- gen:head:end -->

## 这个构形是什么

<!-- gen:what:begin -->
计时归框架：每个请求发出去就带着期限，每个长期存在的对方都要定期报到。到点没完成、过期没报到，由框架统一发现，再调业务给的处置办法。业务不自己起定时器，也不用自己处理「超时和完成同时到」这种情况。换了负责人以后，旧的一方晚到的操作也归这里管：每次换人发一个新号，写入时比号，旧号的当场被拒。

**生活里的例子**

- 外卖超过预计时间没到：平台自动催骑手，再晚就赔券，不用顾客自己盯着表。
- 图书馆占座：离开超过半小时没回来，管理员把东西收走，座位让给别人。
- 巡更打卡：保安每小时在点位上打一次卡，漏打了值班室就去找人。

**业务里的例子**

- 下单 30 分钟未支付自动取消，释放库存。
- 调第三方接口 3 秒没回就算超时：再等、重发还是放弃，由统一的地方决定。
- 服务实例定期向注册中心报到，连续几次没报到就从列表里摘掉。
- 分布式锁带过期时间：持锁的服务挂了，锁到期自动放开。
- 工单超过 24 小时没人处理，自动提醒并上报。
- 定时任务主备切换后旧实例还在写；工单转派后原处理人又点了提交：旧的那一次要被拒掉。

**业务文档里出现这些说法，就该想到它**：「超时」「未支付自动取消」「超过多久未处理」「心跳」「掉线」「租约」「锁自动释放」「会话过期」「看门狗」「定时续约」「探活」「主备切换」「旧实例还在写」「代次」「纪元」
<!-- gen:what:end -->

> **机器能检查的描述**：[formal/X16-deadlines-and-heartbeats.md](https://github.com/amwtke/x-shape/blob/master/formal/X16-deadlines-and-heartbeats.md)。这个构形的规则在那里写成了检查器能跑的形式，和编程语言无关；落地时要定哪几件事、每种选择会有什么后果，也在那一页。

## 来历

这个构形是从 Linux 内核的两类场景里总结出来的。一类是「一次请求发出去，迟迟没有结果」，来自块层（内核里管磁盘读写请求的那一层）、DRM 调度器（内核里给显卡排活的部分）和 SUNRPC（内核里发远程调用的那一套）；另一类是「长期存在的一方，迟迟没动静」，来自 nfsd（内核里提供 NFS 文件共享的服务端）的客户端租约、netfilter 的连接跟踪表（记着每条网络连接的那张表）和工作队列看门狗（盯着内核后台任务有没有在往前走的检查者）。另外还有一类接在后面的问题：人已经换掉了，旧的一方晚到的操作怎么办。它的局部对应来自持久预留（多台机器共用一块盘时，盘端决定谁能写）、nfsd 的客户端凭据等处。逐个变体的细节见下面「Linux 内核里」一节。

| 取自哪个系统 | 它在那里解决什么问题 | 总结成了哪个变体 |
|---|---|---|
| 块层请求超时，`block/blk-mq.c:1657` 的 `blk_mq_rq_timed_out` | 磁盘请求到点没完成，调驱动的处置回调，回调回答「已处理」或「再等等」 | S36 请求期限与超时处置 |
| DRM 调度器，`drivers/gpu/drm/scheduler/sched_main.c:537` 的 `drm_sched_job_timedout` | 显卡作业卡住了，调驱动的 `timedout_job`，回调的结果决定要不要重新计时 | S36 请求期限与超时处置 |
| SUNRPC，`net/sunrpc/xprt.c:1236` 的 `xprt_timer` | 远程调用的回复迟迟不来，到点由框架按退避规则决定再发还是失败 | S36 请求期限与超时处置 |
| nfsd 客户端租约，`fs/nfsd/nfs4state.c:6922` 的 `nfs4_laundromat` | 客户端超过租期没续约，服务端回收它占的状态 | S37 心跳与租约 |
| 连接跟踪表，`net/netfilter/nf_conntrack_core.c:1513` 的 `gc_worker` | 连接长时间没有包往来，后台清理者把它的记录删掉 | S37 心跳与租约 |
| 工作队列看门狗，`kernel/workqueue.c:7675` 的 `wq_watchdog_timer_fn` | 工作池太久没有进展就报警；被盯的一方什么也不用「续」，往前走就会留下进度戳 | S37 心跳与租约 |
| NFS 客户端续租，`fs/nfs/nfs4renewd.c:55` 的 `nfs4_renew_state` | 客户端自己定时向服务端续约，保住自己名下的状态 | S37 心跳与租约（自己去续） |
| NVMe 主机端保活，`drivers/nvme/host/core.c:1372` 的 `nvme_keep_alive_work` | 主机定时发保活请求，发不出去就重置控制器 | S37 心跳与租约（自己去续） |
| TCP 保活，`net/ipv4/tcp_timer.c:779` 的 `tcp_keepalive_timer` | 连接空闲久了，自己发探测；连着多次没回应就关掉 | S37 心跳与租约（主动去探） |
| 网卡绑定的 ARP 监控，`drivers/net/bonding/bond_main.c:3829` 的 `bond_activebackup_arp_mon` | 定时探各个网口，不通的换下来，通了再用 | S37 心跳与租约（主动去探） |
| 持久预留的 NVMe 盘端，`drivers/nvme/target/pr.c:934` 的 `nvmet_pr_check_cmd_access` | 旧主机被抢占以后，它发来的写在盘端入口被拒 | S56 代次隔离 |
| nfsd 客户端凭据，`fs/nfsd/nfs4state.c:7137` 的 `check_stateid_generation` | 客户端拿旧号来读写，号对不上就拒 | S56 代次隔离 |

请求期限与超时处置在 5 个互相独立的子系统里出现（块层、DRM 调度器、网络发送看门狗、SUNRPC、InfiniBand 管理报文），但只有块层和 DRM 调度器两家走完全部流程，包括让处置回调用返回值回答「已处理、再等等」这几种结果；另外三家的回调不返回值，要不要再等由框架自己的规则决定。心跳与租约里「等对方来续」这一种在 7 个互相独立的子系统里出现（nfsd 租约、内核密钥、网络的三张老化表、时钟源看门狗、RCU 停滞检测、工作队列看门狗、sched_ext 看门狗）：前三类靠对方续约，后四类靠对方有进展，所以这个构形是反复出现的，但内核里并没有一个公共的框架把它做成统一的写法，各家的写法是分别长出来的。

「自己去续」和「主动去探」是 2026-12-25 给 S37 补的两种站位：对照 Spring 四个项目时反复出现，再回内核找到对应做法。按「同一代码库只算一家」数各有 3 家，规格卡给 S37 的置信度是高，但不是每一步三家都做到：回答分类、不认识了重新登记，读到做全的只有 NFS 客户端；摘掉以后照样探、通了放回，几家也不一样，见 [S37 规格卡](S37-heartbeat-lease.md) 第 4 节。

代次隔离（S56）的证据比前两个弱，只能拼着看：持久预留、nfsd、md（软件磁盘阵列）、请求代号、POSIX 定时器、DLM（分布式锁管理器）6 家各有局部对应，没有一家把发号到处置走全。其中在写入处拒掉旧一方操作的只有持久预留和 nfsd；跨机器时比号和落账合成一步，内核里没有对应物。规格卡给的置信度是中，跨机器那一步是低。

## 使用场景

需求里只要写了「超时」「多久没动静」「心跳」「租约」「自动释放」「掉线」，就该想到它，并先问一句：盯的是一次请求，还是一个长期存在的对方。是长期的对方，再问谁先开口：等对方来报到、你自己定时去续，还是你主动去探（后两种也用 S37）。换了负责人或改了单以后，旧的一方还可能发来操作，再加一问：它的写进不进得来（S56）。

- **调第三方支付查询接口（S36）**。需求写「调对方接口 3 秒没回算超时，超时先查一下对方是不是其实已经处理了」。不用它时，每处调用各写一个 `Future.get(timeout)` 加 `catch`，超时和真正收到结果谁先谁后全靠巧合。用了之后，框架给每个请求计时，到期调处置回调，回调只能回答「已经处理了、再等等、放弃」三种之一（Spring 的 `DeferredResult.onTimeout(Runnable)` 就是类似做法，只是没有限定返回结果），业务只写这一个回调。以后换一个超时时间，只改配置。

- **订单超时未支付自动关单（S36）**。需求写「下单 30 分钟未支付自动取消，释放库存；正好在第 30 分钟支付成功的，只能算一种结果」。不用它时，定时任务扫全表判断，和支付回调同时触发时谁先改订单状态全凭运气，容易出现「已支付又被关单」。用了之后，框架保证超时和支付完成只认一个，业务只写「到期先查渠道是否已支付」的回调。以后加一个「先宽限 5 分钟再关单」，只改回调里的等待逻辑。

- **审批单超时升级（S36）**。需求写「审批单 48 小时没人处理，到期先查是不是刚好被处理了，没处理就转给上级」。不用它时，各类单据各写一套定时扫描，漏判和重复提醒都常见。用了之后，框架计时并统一调处置回调，业务只写「查状态、转上级」。以后给某类单据加一个「先催办一次」，只改回调内容。

- **服务实例注册与摘除（S37）**。需求写「实例每隔几秒上报一次心跳，连续几次没报到就从注册列表摘掉」。不用它时，各服务自己维护一张过期表，判断逻辑散在好几处。用了之后，框架的检查者周期巡视，用自己收到心跳的时间判断，不采信实例自报的时间（Kafka 消费者的 `session.timeout.ms`、`heartbeat.interval.ms` 就是这种做法），业务只写「摘除之后通知谁」。以后调整心跳间隔，只改一个配置。

- **分布式锁自动释放（S37）**。需求写「持锁的服务要在租期内做完或续约，租期到了没续约自动释放锁，别人可以接着拿」。不用它时，锁要么永不过期（持锁者挂了锁就死锁），要么业务自己写续约线程。用了之后，框架管租期和续约入口，过期处置是「释放」（Redis 的 `SET ... PX 30000` 就是这种做法），业务只写「拿到锁之后做什么」。以后换成可重入锁，只改获取逻辑，续约不用重写。

- **登录会话过期（S37）**。需求写「会话超过 30 分钟没有操作就失效，失效后清掉会话占的资源」。不用它时，每个接口都要自己判断会话是否过期，容易漏判。用了之后，框架记「最后一次活跃时间」，有操作就刷新，过期由框架统一处置，业务只写「失效之后清理什么」。以后把超时时间从 30 分钟改成 1 小时，只改配置。

- **批处理任务卡住报警（S37）**。需求写「夜间任务长时间没有进度就报警，不要等到第二天才发现」。不用它时，只能等任务跑完才知道有没有问题。用了之后，任务每处理一批就写一个进度戳，框架的检查者发现长时间没变就报警，业务只写「怎么算一次进度」和「报给谁」。以后加一个新任务，只填进度戳的写法。

- **节点向调度中心登记续约（S37，自己去续）**。需求写「对账节点启动后向调度中心登记，租期 30 秒，定时续约；中心说不认识了就重新登记，一直续不上就别再接活」。不用它时，各节点写一个固定间隔的定时任务，异常打条日志就算：间隔可能比租期还长，中心早把节点除名了它还在干活。用了之后，框架管续约定时器、从租期推出间隔、按「续上、不认识、连不上」分别处理，超过「租期减余量」没续上就让它停手（停手这一条是业务系统新增的）；业务只写怎么登记、怎么续、停手时停什么。以后再接一个要续约的中心，再写一份这样的定义。

- **支付渠道节点定时探活（S37，主动去探）**。需求写「定时挨个探渠道节点，连着几次探不通就不往那边发，探通了再用起来」。不用它时，定时任务里挨个调一遍，一个节点挂住就拖住后面的，抖一次就摘，摘掉的再也不探。用了之后，框架管探测定时器、每次探测的时限、连续失败计数、摘下和放回，全部摘光时明确报错（这条报错是业务系统新增的）；业务只写怎么探、时限、门槛和要探的名单。以后加一个渠道节点，把它放进名单。

- **第三方 webhook 回调对接（S36）**。需求写「给商户推送结果，对方超时没回应就先查一下对方到底收到没有，没收到再重发」。不用它时，推送这一处和别处的超时代码各写一份，重发次数和判断逻辑不一致。用了之后，框架统一计时，到期调处置回调，业务只写「查对方状态、决定重发还是放弃」这一步的逻辑。以后接入新渠道，只补这一个回调。

- **对账任务主备切换（S56）**。需求写「旧主卡顿后回来，它再记的账必须记不进去」。不用它时，只靠租约过期换人，旧主醒来照样写。用了之后，接手时号加一，每条落账语句带号做条件，影响行数为 0 就停手。以后多一种落账，多写一条带号的语句。

- **订单改期后的原超时任务（S56）**。需求写「改期以后，原定时间的超时关单到点不能再关单」。不用它时，只能指望定时任务撤得干净，已经出队的撤不掉。用了之后，任务带着入队时的号，执行时号旧了就丢掉记一条，不算失败。以后再加一种延后动作，同样带上号。

**不适合的场景**

- 到期以后要一级一级加重手段（先提醒、再升级、最后转人工）：发现超时是 X16，之后再试几次、换什么手段，用 X07 重试与升级。
- 到期以后做什么已经由现成的组件定死，业务没有要填的（比如 HTTP 客户端的连接超时，到点就断开报错）：直接配那个组件的超时参数，用不着本构形。本构形管的是到期以后怎么处置要由业务来定的情况。
- 关心的是请求「完成」时回调怎么恰好调用一次：用 X11 的请求对象与完成回调（S18），本构形只在「迟迟不完成」时才动，两者常一起用。
- 缓存里一项数据到了有效期，等下次有人用到时才发现过期：用 X17 缓存与失效（S40），区别在谁发现：那边是用的时候才查，这边是框架主动周期检查。
- 两个都有资格的人同时改一条记录，冲突了读新数据重做：用 X07 的乐观重试环（S13）。S56 用在这个执行者根本不该再做的时候，被拒就停手。
- 没有换负责人、这一轮也没作废，只是别处先改过、手里的版本旧了，要拒掉让人看过新数据再交：提交时比基线版本，见 [S11 校验后原子提交](S11-validate-then-commit.md) 的 R10，不用另开代次。撤回重提、改期这类让上一轮整个作废的，人没换也用 S56。
- 同一个请求重复到达、只要做一次：那是去重（S54），发请求的人没换，S56 拦不住。

## 你早就见过它

<!-- gen:seen:begin -->
**Linux 内核里**：块层的请求超时（`blk_mq_rq_timed_out`）、nfsd 的客户端租约（`nfs4_laundromat`）、工作队列看门狗。详见下面「Linux 内核里」一节。

**业界软件里最常见的几处**（每一行都对照官方文档或官方源码核对过）：

| 软件 | 在哪里 | 怎么对上的 | 变体 |
|---|---|---|---|
| [Kafka](https://github.com/amwtke/x-shape/blob/master/shapes/compare/kafka.md) | `session.timeout.ms`、`heartbeat.interval.ms` | 消费者定期发心跳，协调者超过 `session.timeout.ms` 没收到就判它失败，把它的分区分给别人。新的 consumer 协议下这两项改由 broker 一侧设定。 | S37 |
| [Redis](https://github.com/amwtke/x-shape/blob/master/shapes/compare/redis.md) | `SET resource_name my_random_value NX PX 30000` | 锁带一个有效期，到点自动释放；持锁者要在有效期内做完，或者在到期前把有效期延长。 | S37 |
| [MySQL](https://github.com/amwtke/x-shape/blob/master/shapes/compare/mysql.md) | `innodb_lock_wait_timeout` | 部分对应：等行锁超过这么多秒（默认 50），回滚当前这条语句，整个事务默认不回滚，要回滚整个事务得另开 `innodb_rollback_on_timeout`。 | S36 |
| [Python 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/python.md) | `soft_time_limit` | 部分对应：任务超时先软后硬两级；软限制到点抛 `SoftTimeLimitExceeded`，任务可以捕获并收尾；硬限制（`time_limit`）到点执行任务的子进程被终止并换新的。 | S36 |
| [Spring](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spring.md) | `DeferredResult`、`onTimeout(Runnable)` | 部分对应：容器给异步请求计时，到点调登记的 `onTimeout` 回调，回调里可以 `setResult` 或 `setErrorResult` 接着处理；也可以在构造时直接给超时值和超时结果。回调能做什么没有限定在几种固定结果里。 | S36 |
| [Redis](https://github.com/amwtke/x-shape/blob/master/shapes/compare/redis.md) | `down-after-milliseconds` | Sentinel 一直 ping 被盯的实例，超过这个毫秒数没有有效回复（不回 PING 或回错误），这个 Sentinel 就开始认为它下线。 | S37 |
| [Python 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/python.md) | `gunicorn --timeout` | 主进程检查每个工人的心跳文件，工人静默超过这么多秒就被杀掉重启；空闲工人也会继续更新心跳。 | S37 |

<details>
<summary>全部 30 处对照：Spring 3、Spring Boot 1、Redis 5、Kafka 6、MySQL 3、Node.js 2、Python 3、Spark 3、Elasticsearch 4（点开看）</summary>

写着「部分对应」的行，是只对上一部分，差在哪里写在同一格里。出处链接在各软件的对照页。

| 软件 | 在哪里 | 怎么对上的 | 变体 |
|---|---|---|---|
| [Spring](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spring.md) | `DeferredResult`、`onTimeout(Runnable)` | 部分对应：容器给异步请求计时，到点调登记的 `onTimeout` 回调，回调里可以 `setResult` 或 `setErrorResult` 接着处理；也可以在构造时直接给超时值和超时结果。回调能做什么没有限定在几种固定结果里。 | S36 |
| [Spring](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spring.md) | `LockRegistryLeaderInitiator`、`heartBeatMillis` | 候选节点靠持有分布式锁当领导，领导每隔 `heartBeatMillis` 重新抢一次锁；抢不到就撤销领导身份，别人在锁到期后接手。 | S37 |
| [Spring](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spring.md) | `Session.getMaxInactiveInterval()` | 部分对应：会话带一个空闲有效期，到点算过期；Redis 实现里用 `EXPIRE` 记过期，再由后台任务去访问键，逼 Redis 把过期的删掉并发出销毁事件。 | S37 |
| [Spring Boot](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spring-boot.md) | `server.servlet.session.timeout` | 部分对应：属性表里写明是会话超时，默认 30 分钟，没写单位按秒；Boot 只提供这个统一的阈值。 | S37 |
| [Redis](https://github.com/amwtke/x-shape/blob/master/shapes/compare/redis.md) | `busy-reply-threshold` | 部分对应：脚本运行超过阈值（默认 5 秒）就算超时，之后可以用 `SCRIPT KILL` 或 `FUNCTION KILL` 处置；处置要人或客户端去发命令，不是回调。 | S36 |
| [Redis](https://github.com/amwtke/x-shape/blob/master/shapes/compare/redis.md) | `BLPOP` | 部分对应：阻塞命令带超时参数，到点服务器把客户端放回来，回复空值；没有实现者可写的处置回调。 | S36 |
| [Redis](https://github.com/amwtke/x-shape/blob/master/shapes/compare/redis.md) | `down-after-milliseconds` | Sentinel 一直 ping 被盯的实例，超过这个毫秒数没有有效回复（不回 PING 或回错误），这个 Sentinel 就开始认为它下线。 | S37 |
| [Redis](https://github.com/amwtke/x-shape/blob/master/shapes/compare/redis.md) | `SET resource_name my_random_value NX PX 30000` | 锁带一个有效期，到点自动释放；持锁者要在有效期内做完，或者在到期前把有效期延长。 | S37 |
| [Redis](https://github.com/amwtke/x-shape/blob/master/shapes/compare/redis.md) | 集群的 `currentEpoch`、`configEpoch` | 副本当选新主时拿到一个更大的 `configEpoch`；各节点只有看到更大的号才改绑哈希槽，拿旧号认领的节点会收到 `UPDATE` 消息。部分对应：比号的只是槽归谁，客户端的数据写入不带号；分区里的旧主在 `NODE_TIMEOUT` 内仍收写，这些写可能丢。 | S56 |
| [Kafka](https://github.com/amwtke/x-shape/blob/master/shapes/compare/kafka.md) | `delivery.timeout.ms` | 部分对应：从 `send()` 返回起算的上限，到点生产者就报告这条记录失败；中间的重试和等待都算在这个期限里；文档没有写到期后让实现者选处置结果。 | S36 |
| [Kafka](https://github.com/amwtke/x-shape/blob/master/shapes/compare/kafka.md) | `transaction.timeout.ms` | 部分对应：从第一个分区加入事务起算，到点事务协调者主动中止还没结束的事务；协调者代做处置，实现者不写回调。 | S36 |
| [Kafka](https://github.com/amwtke/x-shape/blob/master/shapes/compare/kafka.md) | `session.timeout.ms`、`heartbeat.interval.ms` | 消费者定期发心跳，协调者超过 `session.timeout.ms` 没收到就判它失败，把它的分区分给别人。新的 consumer 协议下这两项改由 broker 一侧设定。 | S37 |
| [Kafka](https://github.com/amwtke/x-shape/blob/master/shapes/compare/kafka.md) | `max.poll.interval.ms` | 靠有没有进展判断死活：两次 `poll()` 的间隔超过这个值，消费者就被认为失败。 | S37 |
| [Kafka](https://github.com/amwtke/x-shape/blob/master/shapes/compare/kafka.md) | 事务生产者的 producer epoch：`InitProducerId`、`PRODUCER_FENCED`、`ProducerAppendInfo.checkProducerEpoch()` | 同一个 `transactional.id` 换了新实例，协调器把代次加一，旧实例带旧号来续会回 `PRODUCER_FENCED`；分区追加时拿批次的代次和记下的比，旧号抛 `InvalidProducerEpochException`。分区要先见过新号才拦得住。 | S56 |
| [Kafka](https://github.com/amwtke/x-shape/blob/master/shapes/compare/kafka.md) | 消费组的 generation：提交位点时的 `ILLEGAL_GENERATION`（经典协议） | 每次重平衡组的代次换新；提交位点带着代次，协调器落账前比对，对不上就拒，被换下的成员写不进位点。部分对应：代次是整组的，不分分区。 | S56 |
| [MySQL](https://github.com/amwtke/x-shape/blob/master/shapes/compare/mysql.md) | `max_execution_time` | 部分对应：只管只读的 `SELECT`，到点服务器中止这条语句；可以在会话里改，也可以用 `MAX_EXECUTION_TIME(N)` 提示按语句覆盖；没有回调。 | S36 |
| [MySQL](https://github.com/amwtke/x-shape/blob/master/shapes/compare/mysql.md) | `innodb_lock_wait_timeout` | 部分对应：等行锁超过这么多秒（默认 50），回滚当前这条语句，整个事务默认不回滚，要回滚整个事务得另开 `innodb_rollback_on_timeout`。 | S36 |
| [MySQL](https://github.com/amwtke/x-shape/blob/master/shapes/compare/mysql.md) | `SOURCE_HEARTBEAT_PERIOD`、`replica_net_timeout` | 源库没有数据可发时按这个周期给副本发心跳，默认是 `replica_net_timeout` 的一半；副本超过 `replica_net_timeout`（默认 60 秒）既没收到数据也没收到心跳，就认为连接断了，中止读取并重连。 | S37 |
| [Node.js 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/nodejs.md) | `request.setTimeout()` | 部分对应：客户端请求的套接字空闲到点触发 `'timeout'`，回调里要自己调 `request.destroy()`，不调请求就不会被销毁；框架没有规定几种结果。 | S36 |
| [Node.js 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/nodejs.md) | `server.keepAliveTimeout` | 部分对应：服务器给空闲的长连接计时，到点把连接关掉；每次来新请求就重新算，客户端不用显式续约。 | S37 |
| [Python 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/python.md) | `soft_time_limit` | 部分对应：任务超时先软后硬两级；软限制到点抛 `SoftTimeLimitExceeded`，任务可以捕获并收尾；硬限制（`time_limit`）到点执行任务的子进程被终止并换新的。 | S36 |
| [Python 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/python.md) | `gunicorn --timeout` | 主进程检查每个工人的心跳文件，工人静默超过这么多秒就被杀掉重启；空闲工人也会继续更新心跳。 | S37 |
| [Python 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/python.md) | `broker_transport_options` | 部分对应：用 Redis 做 broker 时，任务取走后要在可见性超时内确认，否则回到队列被别的工人重新执行；靠确认而不是心跳续约。 | S37 |
| [Spark](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spark.md) | `spark.speculation` | 部分对应：框架定期检查（`spark.speculation.interval`），比同阶段中位数慢到一定倍数（`spark.speculation.multiplier`）的任务被重新启动一份；没有实现者写的回调。 | S36 |
| [Spark](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spark.md) | `spark.executor.heartbeatInterval` | 执行器定期向 driver 发心跳，告诉它自己还活着；这个间隔要明显小于 `spark.network.timeout`。 | S37 |
| [Spark](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spark.md) | push-based shuffle 的 `shuffleMergeId`：`RemoteBlockPushResolver` | 不确定性阶段重试会用更大的 `shuffleMergeId`；外部 shuffle 服务收块时比号，旧轮次任务迟到推来的块回 `STALE_BLOCK_PUSH`、不写进合并文件。部分对应：只在开了 push-based shuffle（默认关，仅 YARN）时有。 | S56 |
| [Elasticsearch](https://github.com/amwtke/x-shape/blob/master/shapes/compare/elasticsearch.md) | `timed_out` | 部分对应：搜索请求的 `timeout` 管等每个分片的时间；响应里的 `timed_out` 为 true 表示没在时限内做完，结果可能不完整；没有实现者写的回调。 | S36 |
| [Elasticsearch](https://github.com/amwtke/x-shape/blob/master/shapes/compare/elasticsearch.md) | `cluster.fault_detection.follower_check` | 当选的主节点每隔 `interval`（默认 1 秒）检查每个节点，超时 10 秒的算一次失败，连续失败 3 次就把节点移出集群。 | S37 |
| [Elasticsearch](https://github.com/amwtke/x-shape/blob/master/shapes/compare/elasticsearch.md) | `keep_alive` | 部分对应：时间点（PIT）的 `keep_alive` 在打开和搜索请求里传入都会延长它的存活时间，只需覆盖到下一次请求；没人续就到期失效。 | S37 |
| [Elasticsearch](https://github.com/amwtke/x-shape/blob/master/shapes/compare/elasticsearch.md) | 主分片任期 `primary term`：`IndexShard.acquireReplicaOperationPermit` | 换主分片时任期加一；副本收到复制操作先比任期，比自己当前小就报 `operation primary term … is too old` 拒掉，被换下的旧主写不进来。 | S56 |

</details>
<!-- gen:seen:end -->

## 用起来是什么样

### 框架管什么

- 计时和检查的循环都在框架里。业务代码不自己起定时器，也不自己写「比较时间」来判断过期。
- （S36）请求发出时框架登记期限，完成时框架撤销计时；到期先判断请求是不是已经完成，超时和完成同时到只认一个。
- （S36）超时处置回调的结果只能是框架规定的几种，不是自由返回值。
- （S37）续约或者「有进展」的记号由框架统一读取和刷新，判断过期用的是框架自己的时钟，不采信对方自报的时间。
- （S37）过期处置之前，框架要先复查一遍「是不是刚好又被续上了」，复查和续约互斥。
- （S37，自己去续）续约定时器和间隔归框架，间隔从有效期推出；回答分开处理，被告知不认识了先重新登记，再做别的。
- （S37，主动去探）探测定时器和失败计数归框架：连着几次不通才摘，通一次清零；摘下是暂时的就接着探，通了放回。
- 过期处置是统一的几种之一（回收、摘下、报警；自己去续的一侧是重新登记、重置或停手），不是业务临场决定怎么收尾。
- （S56）换人或改单时号加一，和业务变更同一次提交，写成了新号才交出去。租约过期收回、放开占位、摘下持有者，当下就换号，不等新的一方来接。
- （S56）指令、写请求、延后动作都带号；落账时在同一步里比号，旧号当场拒，查不到号也拒。
- （S56）被拒的一方停手、丢掉结果、重新确认自己还是不是负责人；延后动作过时就丢，不算失败。

### 你写什么

- （S36）期限取值：缺省值和按请求覆盖的办法，一般几行。
- （S36）超时处置回调：到期且未完成时怎么处理，例如查一下对方状态、决定重发还是放弃，十几行。
- （S37）续约入口或者「进展」读取函数：十行以内，只刷新记号，不做业务动作。
- （S37）过期处置函数：回收什么、摘下什么、报给谁，几行到十几行。
- （S37）豁免判定（可选）：哪些对象不参加老化，几行。
- （S37，自己去续）怎么登记、怎么续一次、应答怎么归到「续上、不认识、连不上」（对方能把你停用的，再加一种「被停用」），以及停手时停什么。
- （S37，主动去探）怎么探一次、多久算没回、连续几次才摘，以及要探的名单。
- （S56）按什么各记一个号、哪些业务动作要换代、号存在哪。
- （S56）每个落账写一条带号条件的语句；不认号的下游（短信、第三方支付）逐个列出，各选一种兜底。
- 业务名字（处置结果、处置类型）落在枚举上，不散在字符串里。

### 写错了谁来拦

| 写错的情况 | 谁来拦 | 内核里的做法 |
|---|---|---|
| 业务代码自己起定时器判断超时 | 只能靠评审 | 内核里也只靠约定，各家框架的计时登记入口分散，见 `block/blk-timeout.c:128` 的 `blk_add_timer` |
| 超时处置回调返回了框架不认识的结果（S36） | 编译器 | 结果用枚举类型，见 `include/linux/blk-mq.h:314` 的 `enum blk_eh_timer_return` |
| 超时处置回调返回框架定义以外的值（S36） | 运行时检查 | `block/blk-mq.c:1666` 的 `WARN_ON_ONCE(ret != BLK_EH_RESET_TIMER)` |
| 「再等」没有次数或总时限上限（S36） | 启动时校验 | 内核里只有 SUNRPC 把上限做进框架，`net/sunrpc/xprt.c:700` 的 `xprt_adjust_timeout`；块层、DRM 没有框架层上限，仅约定 |
| 处置回调自己去判断请求完没完成，没有交给框架（S36） | 只能靠评审 | 内核里各家框架自己挡，没有公共的辅助函数：块层到期时先看请求的状态位，已经不在途的直接跳过，见 `block/blk-mq.c:1678` 的 `blk_mq_req_expired` |
| 续约刷新没有写进框架读得到的字段（S37） | 只能靠评审 | 内核里也只靠约定，见 `fs/nfsd/nfs4state.c:189` 的 `renew_client_locked` 上方只有注释提醒加锁 |
| 过期阈值小于等于续约间隔（S37） | 启动时校验 | 内核里没有这类检查，是业务系统新增的，放在 `build()` 里做 |
| 摘下之前没有复查是否刚被续约（S37） | 只能靠评审 | 内核里靠锁和引用计数，哪一家漏了没人拦，见 `net/netfilter/nf_conntrack_core.c:717` 的 `refcount_inc_not_zero` |
| 续约间隔定得不比有效期短（S37，自己去续） | 启动时校验 | 内核里在代码里从有效期推出间隔，没有另外的检查：NFS 取 `(2 * clp->cl_lease_time) / 3`（`fs/nfs/nfs4renewd.c:119`）；启动时校验是业务系统新增的 |
| 「连不上」当成已被摘，或被告知不认识了还接着续（S37，自己去续） | 只能靠评审 | NFS 靠状态管理循环的判断顺序，先处理 `NFS4CLNT_LEASE_EXPIRED`（`fs/nfs/nfs4state.c:2541`）；业务侧回答用枚举，并测「回不认识」和「续约抛一次错，下一次照常发」 |
| 续不上却照常干活（S37，自己去续） | 只能靠评审 | NVMe 保活请求发不出就 `nvme_reset_ctrl`（`drivers/nvme/host/core.c:1394`）；按「有效期减余量」自己停手是业务侧新增，要测「续约挂住」 |
| 单次探测没有时限，或时限不短于间隔（S37，主动去探） | 启动时校验 | 内核里 TCP、SCTP、邻居表的时限就是到下一轮为止（TCP 见 `keepalive_intvl_when`，`net/ipv4/tcp_timer.c:844`），网卡绑定和 CIFS 只看累计多久没收到；另设短于间隔的时限并校验是业务侧新增 |
| 摘除门槛没给，失败一次就摘（S37，主动去探） | 启动时校验 | 内核里各有缺省值，SCTP 超过 `pathmaxrxt` 才置 DOWN（`net/sctp/sm_sideeffect.c:601`）；业务侧要求显式给 |
| 摘掉以后不再探，通了也回不来（S37，主动去探） | 只能靠评审 | SCTP 路径摘没摘都排 `SCTP_CMD_HB_TIMER_UPDATE`（整条连接没超限时，`net/sctp/sm_statefuns.c:1082`）；要测恢复后自动放回 |
| 「先查号再写」分成两步（S56） | 只能靠评审和并发测试 | nfsd 比完号就放锁，写在锁外（`fs/nfsd/nfs4state.c:7169-7173`）；业务侧要求比号写进那条写语句的条件 |
| 留了不带号的写入口（S56） | 启动时校验、评审 | 持久预留在盘端公共代码里查（`drivers/target/target_core_transport.c:2166`，前提是开着预留模拟、不是直通设备）；业务侧仓储层不留不带号的写方法 |
| 被拒后原样重试，或换个新号照写旧结果（S56） | 只能靠评审和测试 | 盘端拒绝时带 `NVME_STATUS_DNR` 告诉对方别重试（`drivers/nvme/target/pr.c:956`），听不听仅约定 |
| 不认号的下游没选兜底（S56） | 启动时校验 | 内核里没有，业务系统新增的 |

表里编译器、启动时校验和运行时检查的几行，落地成业务框架时应当做成 `build()` 时的检查或测试；自己去续、主动去探标「只能靠评审」的几行，要各补上面说的测试。

## 变体：怎么选

<!-- gen:variants:begin -->
先回答这个问题：**盯的是一次请求，还是一个长期存在的对方；对方被换掉以后，它晚到的操作怎么拦？**

| 变体 | 什么时候用它 | 它规定了什么 | 详细 |
|---|---|---|---|
| **S36 请求期限与超时处置** | 盯一次请求：发出去就开始计时，完成和到期只认先到的那个。 | 每个发出去的请求都带期限，由框架计时；到期时框架调实现者给的处置回调，回调只回答框架规定的几种结果（已经处理了、再等等、放弃）。超时和完成同时到，只认一个。 | [规格卡](S36-request-deadline.md) · [源码走读](https://github.com/amwtke/x-shape/blob/master/shapes/examples/S36-request-deadline.md) |
| **S37 心跳与租约** | 盯一个长期存在的对方（客户端、节点、持锁者、后台任务）：它要定期报到，过期没动静就收回它占的东西。被盯的一方自己怎么续、盯着的一方主动去探，也是这张卡。 | 长期存在的一方要定期续约，或者留下「我还在往前走」的记号；框架周期检查，过了期限没动静的统一处置：收回它占的东西、把它摘下，或者报警。被盯的一方自己定时去续（续不上就停手、被告知不认识就重新登记），盯着的一方不等报到、主动去探（连着几次不通才摘、探通了放回），也照这张卡。 | [规格卡](S37-heartbeat-lease.md) · [源码走读](https://github.com/amwtke/x-shape/blob/master/shapes/examples/S37-heartbeat-lease.md) |
| **S56 代次隔离** | 换了负责人或改了单子以后，旧的一方晚到的操作要在落账处被拦住：每次换人发新号，写入时比号。 | 负责人换了或单子改了，就发一个只增不减的新号；之后每次写入都带号，落账的那一步比号，旧号的操作当场被拒。 | [规格卡](S56-generation-fencing.md) · [源码走读](https://github.com/amwtke/x-shape/blob/master/shapes/examples/S56-generation-fencing.md) |
<!-- gen:variants:end -->

## Linux 内核里

证据强弱不一（S56 见上面「来历」末段）：请求期限与超时处置的 5 个子系统里只有 2 个走完含返回值的全部流程，另外 3 个回调不返回值；心跳与租约里等对方来续的 7 个子系统证据更扎实，但内核里没有一个公共框架统一这套写法，各家是分别长出来的。

| 变体 | 内核里的哪一块 | 框架是谁 | 接进来的各家要写什么 |
|---|---|---|---|
| S36 | 块层请求超时 | `block/blk-mq.c:1735` 的 `blk_mq_timeout_work` 扫描在途请求，到期交 `blk_mq_rq_timed_out`（`block/blk-mq.c:1657`） | 驱动实现 `mq_ops->timeout`，返回 `BLK_EH_DONE` 或 `BLK_EH_RESET_TIMER`（`include/linux/blk-mq.h:625`） |
| S36 | DRM 调度器 | `drivers/gpu/drm/scheduler/sched_main.c:537` 的 `drm_sched_job_timedout` | 驱动实现 `timedout_job`，返回 `enum drm_gpu_sched_stat`（`include/drm/gpu_scheduler.h:511`） |
| S36 | SUNRPC（回调不返回值，仅部分满足） | `net/sunrpc/xprt.c:1236` 的 `xprt_timer` | 只有 UDP 实现 `ops->timer`，是否再等由框架的 `xprt_adjust_timeout` 决定（`net/sunrpc/xprt.c:700`） |
| S37 | nfsd 客户端租约 | `fs/nfsd/nfs4state.c:6922` 的 `nfs4_laundromat`，由 `laundromat_main` 周期调用 | 没有到期回调，只提供租期长度；过期处置固定为回收，见 `state_expired`（`fs/nfsd/nfs4state.c:6823`） |
| S37 | 连接跟踪表 | `net/netfilter/nf_conntrack_core.c:1513` 的 `gc_worker` | 每协议提供超时取值；连接每次有包往来就刷新，见 `__nf_ct_refresh_acct`（`net/netfilter/nf_conntrack_core.c:2097`） |
| S37 | 工作队列看门狗（有进展就算，不是续约） | `kernel/workqueue.c:7675` 的 `wq_watchdog_timer_fn` | 工作池什么也不用填，往前走就会顺手写 `last_progress_ts`（`kernel/workqueue.c:193`）；处置固定为打印报警 |
| S56 | 持久预留（盘端按身份拒，没有号） | `drivers/nvme/target/core.c:1143` 调 `nvmet_pr_check_cmd_access`（`drivers/nvme/target/pr.c:934`） | 接手方发抢占命令把旧主机除名；抢占并中止时盘端等旧主机的在途请求做完（`drivers/nvme/target/pr.c:603`） |
| S56 | nfsd 的客户端号和状态号 | `fs/nfsd/nfs4state.c:2331` 的 `STALE_CLIENTID` 比启动时刻，`:7137` 的 `check_stateid_generation` 比状态号 | 每种读写操作先过 `nfs4_preprocess_stateid_op`（写操作在 `fs/nfsd/nfs4proc.c:1338`） |

上表的 S37 三行都是等对方来续。另外两种站位按「同一代码库只算一家」数各 3 家，逐家位置见 [S37 规格卡](S37-heartbeat-lease.md) 第 4 节：

- **自己去续**：NFS 客户端、NVMe 主机端、看门狗设备框架。一致的是续约定时器归框架、间隔明显短于有效期。不一致的是回答和失败怎么办：分类处理、不认识了重新登记做全的是 NFS；NVMe 不按应答种类分支，超时或发不出就重置；看门狗框架在用户态不再喂、超过期限后停止代喂；NFS 没读到按时限自停。
- **主动去探**：网络协议栈（TCP、SCTP、邻居表合算一家）、网卡绑定、CIFS。一致的是盯的一方自己定时发、连着几次不通才处置。不一致的是单次有没有时限（网卡绑定、CIFS 只看累计），以及摘后怎么办：SCTP 照样探、通了放回，TCP 直接关连接，邻居表一般等下次有流量再解析，网卡绑定部分照探，CIFS 转去重连。

S56 另外 4 家拦的是迟到的回应、延后动作和过时的副本，只支持「比号、过时就丢」这个手法：md 装配时比盘上的事件计数（`drivers/md/md.c:1553-1554`），NVMe 主机和 iSCSI 比请求代号（`drivers/nvme/host/nvme.h:796`、`drivers/scsi/libiscsi.c:3339`），POSIX 定时器投递时比（`kernel/time/posix-timers.c:308-309`），DLM 比恢复轮次（`fs/dlm/recoverd.c:99`）。

每个变体各有一页源码走读，见上面「变体：怎么选」表格的最后一列。

## 对应的设计模式

<!-- gen:gof:begin -->
| 模式 | 关系 | 说明 | 业界软件里的例证 |
|---|---|---|---|
| 观察者 Observer | 相关 | 超时处置回调也是一种通知，但只通知发出这个请求的那一方，而且和「完成」只认一个。 |  |
| 状态 State | 相关 | 租约的「有效、宽限、过期」是一台小状态机。 |  |

23 个模式的完整对照见 [compare/design-patterns.md](https://github.com/amwtke/x-shape/blob/master/shapes/compare/design-patterns.md)，例证的出处在各软件的对照页里。
<!-- gen:gof:end -->

## 别用错

<!-- gen:confuse:begin -->
- 和 X07 重试与升级：X16 只管发现「到点了、没动静了」并做第一步处置；之后再试几次、换什么手段，是 X07。
- 和 X11 的请求对象与完成回调（S18）：S18 管请求「完成」时恰好回调一次；S36 管它「迟迟不完成」时怎么办。两者用的是同一个请求对象，超时和完成只认一个。
- 和 X10 发布与下线：S37 发现对方过期以后要把它摘下，摘的步骤（先摘牌、等用完、再拆）照 X10。
- 和 X13 限额与流控：X13 管「用多了怎么办」，X16 管「太久了怎么办」。
- S36 和 S37：S36 的期限属于一次请求，请求完成就撤销；S37 的期限属于一个长期存在的对象，要靠对方一次次续。
- S37 和 S56：S37 决定换不换人（过期没报到就收回）；S56 决定换了以后旧人的写进不进得来。只有 S37 没有 S56，旧的一方在发现自己过期之前还能写。
- S56 和 X07 的乐观重试环（S13）：比版本冲突了还该再试，用 S13；这个执行者根本不该再做，用 S56。
<!-- gen:confuse:end -->

## 最小示意

场景：调第三方支付接口，带期限；到期回调只能回答「已经处理了、再等等、放弃」三种之一。主要演示 S36。

下面是示意，没有编译过，类名和方法名都不是定稿。

```java
enum Verdict { HANDLED, WAIT_MORE, GIVE_UP }   // 回调只能返回这三种

static final RequestDeadline<PayCtx> PAY_TIMEOUT = RequestDeadline.<PayCtx>builder("支付查询超时")
    .deadline(ctx -> Duration.ofSeconds(3))                    // 期限取值，可按请求覆盖
    .onTimeout(ctx -> ctx.gateway().queryPaid(ctx.orderNo())   // 到期先查对方状态
        ? Verdict.HANDLED
        : ctx.waitedTimes() < 2 ? Verdict.WAIT_MORE
                                : Verdict.GIVE_UP)
    .totalLimit(Duration.ofSeconds(10))                        // 再等的总时限
    .onGiveUp(ctx -> ctx.order().markFailed())                 // 放弃后的收尾
    .build();                                                  // 缺回调或缺上限就抛异常

PAY_TIMEOUT.arm(new PayCtx(orderNo));   // 登记即开始计时
// 查询正常返回时框架调 PAY_TIMEOUT.complete(orderNo)，撤销这次计时
```

- **框架规定死的**：期限由框架登记和计时；完成和超时同时到只认一个；回调的返回类型只能是 `Verdict`；`WAIT_MORE` 必须配总时限或次数上限。
- **业务自由填的**：期限取值、超时处置回调里的判断逻辑、放弃后的收尾动作。
- **build() 会拒绝的**：缺期限取值或缺超时处置回调；`WAIT_MORE` 没有配总时限或次数上限；没有放弃后的收尾动作。
- **和 S37 的分界**：如果盯的不是一次会结束的请求，而是一个长期存在的对方要不断证明自己还活着（服务实例、持锁者、会话），不该给它配「超时处置回调」，而应该让它续约或留下进展记号，由框架周期检查，这是 S37 心跳与租约。

自己去续和主动去探没有另写示意（S37 规格卡第 5 节也没有新草图），照两张例子页：[登记后定时续约](https://github.com/amwtke/x-shape/blob/master/archs/spring-cloud/x16/S37-register-and-renew.md)、[定时探活](https://github.com/amwtke/x-shape/blob/master/archs/spring-cloud/x16/S37-active-probe.md)。

场景：派单。骑手改派以后，旧骑手提交的「送达」要记不进去。演示 S56。下面同样是示意，没有编译过。

```java
enum Outcome { APPLIED, FENCED }   // 被拒没有「重试」这一项

// 换代和改派同一个事务：号加一；seenEpoch 对不上就失败，两个接手者只成一个；
// 同一个 requestId 重来，拿回同一个新号
long epoch = dispatch.change(Change.REASSIGN, orderId, seenEpoch, requestId, tx -> tx.assign(orderId, riderId));

// 受保护的写是一条带号条件的语句，看影响行数
Outcome complete(long orderId, long epoch) {
    int rows = jdbc.update("UPDATE orders SET status = 'DONE' WHERE id = ? AND epoch = ?", orderId, epoch);
    return rows == 1 ? Outcome.APPLIED : Outcome.FENCED;   // 查不到记录也是 FENCED
}
```

- **框架规定死的**：号只增不减；写成了新号才交出去；比号和落账是一步；`FENCED` 之后不重试、不换个号再写。
- **业务自由填的**：按什么记号、哪些动作换代、有哪些受保护的写、被拒后通知谁。
- **和 S37 的分界**：S37 决定换不换人、什么时候换；S56 决定换了以后旧人的写进不进得来。租期到了只说明别人可以接手，旧的一方未必停了手。
- **和 S13 的分界**：语句可以一样。S13 每次写都加号，失败了读新数据重做；S56 只在换人改单时加号，失败了停手。
- **和 S11 的分界**：没换负责人、这一轮也没作废，只是版本旧了，拒掉让人看过新数据再交，是 S11 的基线版本（R10）；撤回重提、改期让上一轮作废的是 S56。
