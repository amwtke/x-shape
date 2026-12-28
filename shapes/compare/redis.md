# Redis 里的构形

> 17 个构形在 Redis 里各自对应什么。每一行都对照官方文档或官方源码核对过，出处在最后一列；核对日期 2026-12-15，所看的版本见出处链接。
> 构形和变体的含义见 [构形目录](../README.md)。

| 构形 | 变体 | 在哪里 | 怎么对上的 | 出处 |
|---|---|---|---|---|
| X01 | S01 | `ae_epoll.c`、`ae_kqueue.c`、`ae_evport.c`、`ae_select.c` | 四个文件各自实现同一组 `aeApi*` 函数，`ae.c` 按宏在编译期 `#include` 其中一个。 | [源码](https://github.com/redis/redis/blob/unstable/src/ae.c)、[源码](https://github.com/redis/redis/blob/unstable/src/ae_epoll.c) |
| X01 | S01 | `RedisModule_CreateDataType()`、`RedisModuleTypeMethods` | 模块交一张方法表（`rdb_load`、`rdb_save`、`aof_rewrite`、`free` 等），Redis 只通过这张表操作这种类型。 | [文档](https://redis.io/docs/latest/develop/reference/modules/modules-native-types/)、[源码](https://github.com/redis/redis/blob/unstable/src/redismodule.h) |
| X01 | S02 | `RedisModule_CreateCommand()` | 模块把命令名登记进服务器的命令表，之后按命令名查表分发。 | [文档](https://redis.io/docs/latest/develop/reference/modules/modules-api-ref/)、[源码](https://github.com/redis/redis/blob/unstable/src/module.c) |
| X01 | S03 | `maxmemory-policy` | 淘汰策略都内置在 `evict.c`，同一时刻一种生效，可用 `CONFIG SET` 在运行中切换（unstable 共十种，含新增的 lrm）。 | [文档](https://redis.io/docs/latest/develop/reference/eviction/)、[源码](https://github.com/redis/redis/blob/unstable/src/config.c) |
| X02 | S32 | `RedisModule_OnLoad()`、`RedisModule_Init()` | 部分对应：模块加载时自己报上名字和版本并登记命令，但加载哪些模块由 `loadmodule` 配置集中列出。 | [文档](https://redis.io/docs/latest/develop/reference/modules/modules-native-types/)、[文档](https://redis.io/docs/latest/develop/reference/modules/modules-api-ref/) |
| X03 | S24 | 命令表：arity、flags、ACL 类别、`key_specs` | 每条命令的属性集中声明，`processCommand()` 统一检查之后才调用命令实现。 | [源码](https://github.com/redis/redis/blob/unstable/src/server.c)、[源码](https://github.com/redis/redis/blob/unstable/src/server.h) |
| X03 | S30 | `src/commands/*.json`、`utils/generate-command-code.py` | 命令的 JSON 定义只写一次，脚本从中生成 `commands.def` 这张命令表。 | [源码](https://github.com/redis/redis/blob/unstable/utils/generate-command-code.py)、[源码](https://github.com/redis/redis/blob/unstable/src/commands/shutdown.json) |
| X03 | S28 | `config.c` 的 `standardConfig static_configs[]` | 每个配置项一行：名字、类型、取值范围、默认值、能否运行时修改，由通用代码统一解析校验。 | [源码](https://github.com/redis/redis/blob/unstable/src/config.c) |
| X03 | S23 | `ACL SETUSER alice on >pwd ~cache:* +@read` | 权限规则是数据，运行中可改，由 `ACLCheckAllPerm()` 统一求值。 | [文档](https://redis.io/docs/latest/commands/acl-setuser/)、[源码](https://github.com/redis/redis/blob/unstable/src/acl.c) |
| X03 | S50 | 默认值、`redis.conf`、命令行参数、`CONFIG SET` | 部分对应：单值的配置项后给的盖先给的，命令行接在配置文件内容之后解析，运行中还能用 `CONFIG SET` 改；内部记了启动来源，但 `CONFIG GET` 只回值。 | [文档](https://redis.io/docs/latest/operate/oss_and_stack/management/config/)、[源码](https://github.com/redis/redis/blob/8.12.2/src/config.c)、[源码](https://github.com/redis/redis/blob/8.12.2/src/server.h) |
| X03 | S52 | Sentinel 的 `sentinel monitor <主库名> <ip> <端口> <票数>` 和按主库名给的参数 | 一个主库一组参数（地址、票数、超时、口令），同一套监视和切换流程；没填的取缺省，重名或给没登记的名字设参数报错；副本自动发现，不用各占一行。部分对应：没见整组校验。 | [文档](https://redis.io/docs/latest/operate/oss_and_stack/management/sentinel/)、[源码](https://github.com/redis/redis/blob/8.12.2/src/sentinel.c)、[源码](https://github.com/redis/redis/blob/8.12.2/sentinel.conf) |
| X04 | S06 | `HELLO 3` | 客户端请求 RESP3，服务端不支持该版本就回 `-NOPROTO`，连接留在 RESP2。 | [文档](https://redis.io/docs/latest/commands/hello/)、[源码](https://github.com/redis/redis/blob/unstable/src/networking.c) |
| X04 | S06 | `REPLCONF capa eof capa psync2`、`PSYNC` | 副本先声明自己的能力；增量同步条件不满足时主节点回 `+FULLRESYNC`，退回全量同步。 | [文档](https://redis.io/docs/latest/commands/psync/)、[源码](https://github.com/redis/redis/blob/unstable/src/replication.c) |
| X04 | S29 | RDB 文件头 `REDIS` 加四位版本号 | 加载时读出版本号，高于自己认识的 `RDB_VERSION` 就拒绝加载，低版本照常读。 | [源码](https://github.com/redis/redis/blob/unstable/src/rdb.c) |
| X05 | P01 | `MULTI`、`EXEC` | 命令先入队，`EXEC` 时按顺序逐条执行；某条出错，其余照常执行，文档明说不支持回滚。 | [文档](https://redis.io/docs/latest/develop/using-commands/transactions/) |
| X06 | S11 | `MULTI` 入队出错加 `EXECABORT` | 部分对应：入队阶段出错会标记事务，`EXEC` 回 `-EXECABORT` 并整体丢弃，一条也不执行。 | [文档](https://redis.io/docs/latest/develop/using-commands/transactions/)、[源码](https://github.com/redis/redis/blob/unstable/src/multi.c) |
| X06 | S11 | `rdbSave()` 先写 `temp-<pid>.rdb` 再 `rename` | 新文件完整写好之后用 `rename` 一次换掉旧文件，不会留下半个文件。 | [源码](https://github.com/redis/redis/blob/unstable/src/rdb.c) |
| X06 | S11 | `CONFIG SET` 一次带多个参数（7.0 起） | 先逐个设值，再逐个应用；任何一步失败就把所有参数恢复成旧值，回错误。 | [文档](https://redis.io/docs/latest/commands/config-set/)、[源码](https://github.com/redis/redis/blob/unstable/src/config.c) |
| X07 | S13 | `WATCH`、`MULTI`、`EXEC` | 被监视的键在 `EXEC` 前被改过，`EXEC` 回 nil，不执行任何命令，由客户端整段重做。 | [文档](https://redis.io/docs/latest/commands/exec/)、[源码](https://github.com/redis/redis/blob/unstable/src/multi.c) |
| X07 | S12 | Sentinel 的 SDOWN、ODOWN、选 leader、故障转移 | 部分对应：判断一步比一步重，主观下线、客观下线、选出 leader 之后才开始故障转移。 | [文档](https://redis.io/docs/latest/operate/oss_and_stack/management/sentinel/) |
| X07 | S44 | AOF 重写限流（`aofRewriteLimited()`） | 部分对应：自动重写连续失败 3 次起，隔 1、2、4 分钟地拉长再试，封顶 60 分钟，成功即清零；不限次数、不加抖动，手动 `BGREWRITEAOF` 不受限。 | [文档](https://redis.io/docs/latest/operate/oss_and_stack/management/persistence/)、[源码](https://github.com/redis/redis/blob/8.12.2/src/aof.c)、[源码](https://github.com/redis/redis/blob/8.12.2/src/server.c) |
| X07 | S44 | 副本断线后重连主节点（`replicationCron()`） | 部分对应：链路断了就一直重连，连上后先试着只补缺的那段；已建立的链路断开时先立刻连一次，之后约每秒试一次，间隔不递增、次数不限。 | [文档](https://redis.io/docs/latest/operate/oss_and_stack/management/replication/)、[源码](https://github.com/redis/redis/blob/8.12.2/src/replication.c)、[源码](https://github.com/redis/redis/blob/8.12.2/src/server.c) |
| X07 | S46 | Streams 的投递次数与另开一个流（`XPENDING`、`XNACK ... FATAL`） | 部分对应：官方建议的做法，不是服务端机制。次数超过自定的数，应用把消息放到另一个流并通知管理员；服务器只记次数、可标永久失败。 | [文档](https://redis.io/docs/latest/develop/data-types/streams/)、[文档](https://redis.io/docs/latest/commands/xnack/)、[源码](https://github.com/redis/redis/blob/8.12.2/src/t_stream.c) |
| X08 | P02 | `REPL_STATE_NONE` 到 `REPL_STATE_CONNECTED`（`server.repl_state`） | 部分对应：副本复制过程有一组显式状态，转移写在 `syncWithMaster()` 里，没有集中的转移图。 | [源码](https://github.com/redis/redis/blob/unstable/src/server.h)、[源码](https://github.com/redis/redis/blob/unstable/src/replication.c) |
| X08 | S54 | `XADD` 的 `IDMP <生产者号> <条目号>`、`IDMPAUTO`（8.6 起） | 生产者没收到回音就带同一对号重发，服务端认出来不再追加，回原来那条的 ID；记录随 RDB、AOF 落盘。部分对应：只保一段时间和一定条数（默认 100 秒、每个生产者 100 个），超出就当新的；只管往流里追加这一个动作。 | [文档](https://redis.io/docs/latest/develop/data-types/streams/idempotency/)、[文档](https://redis.io/docs/latest/commands/xadd/)、[源码](https://github.com/redis/redis/blob/8.12.2/src/t_stream.c) |
| X10 | S15 | `UNLINK` | 先把键从键空间摘掉，别人再也查不到，再由另一个线程回收内存。 | [文档](https://redis.io/docs/latest/commands/unlink/)、[源码](https://github.com/redis/redis/blob/unstable/src/db.c) |
| X10 | S15 | 加载数据期间回 `-LOADING` | 数据没加载完之前，不带 `loading` 标志的命令一律被拒绝，不对外提供服务。 | [源码](https://github.com/redis/redis/blob/unstable/src/server.c) |
| X10 | S16 | `FAILOVER`（内部 `CLIENT PAUSE WRITE`） | 主节点先暂停写入，等副本追上复制偏移量，再切换角色，最后解除暂停。 | [文档](https://redis.io/docs/latest/commands/failover/)、[源码](https://github.com/redis/redis/blob/unstable/src/replication.c) |
| X10 | S16 | `SHUTDOWN`、`shutdown-timeout`（7.0 起） | 有副本落后时先暂停客户端写入，最多等 `shutdown-timeout` 秒让副本追上，再关闭。 | [文档](https://redis.io/docs/latest/commands/shutdown/)、[源码](https://github.com/redis/redis/blob/unstable/src/server.c) |
| X10 | S55 | `SCRIPT KILL`、`FUNCTION KILL` | 停的一方只在运行上下文里置 `SCRIPT_KILLED`；Lua 执行中由钩子隔一段看一次，看到就报错退出。部分对应：看标志的是脚本引擎，不是脚本自己；脚本要先超过忙时阈值才会处理到这条命令；已经写过数据就拒绝停。 | [文档](https://redis.io/docs/latest/commands/script-kill/)、[文档](https://redis.io/docs/latest/commands/function-kill/)、[源码](https://github.com/redis/redis/blob/8.12.2/src/script.c)、[源码](https://github.com/redis/redis/blob/8.12.2/src/script_lua.c) |
| X11 | S18 | `RedisModule_BlockClient()`、`RedisModule_UnblockClient()` | 请求挂起成一个阻塞客户端对象，模块做完后调 `UnblockClient`，触发一次回复回调。 | [文档](https://redis.io/docs/latest/develop/reference/modules/modules-blocking-ops/)、[源码](https://github.com/redis/redis/blob/unstable/src/module.c) |
| X11 | S19 | `beforeSleep()` | 每轮事件循环进入等待之前，统一冲刷待写客户端、AOF 等这一轮攒下的事。 | [源码](https://github.com/redis/redis/blob/unstable/src/server.c) |
| X11 | S21 | `CLIENT_PENDING_WRITE`、`server.clients_pending_write` | 有回复要发时只置标志并挂入待写链表，已置位不重挂，由 `beforeSleep()` 统一写出。 | [源码](https://github.com/redis/redis/blob/unstable/src/networking.c)、[源码](https://github.com/redis/redis/blob/unstable/src/server.h) |
| X11 | S21 | 主线程执行命令 | 部分对应：命令仍由一个线程串行执行，没有并发修改；文档说新版本也用线程做别的事。 | [文档](https://redis.io/docs/latest/operate/oss_and_stack/management/optimization/benchmarks/) |
| X12 | S20 | `notify-keyspace-events` | 键被修改或过期时发布事件，订阅者各自接收，发布方不知道谁在听。 | [文档](https://redis.io/docs/latest/develop/pubsub/keyspace-notifications/)、[源码](https://github.com/redis/redis/blob/unstable/src/notify.c) |
| X12 | S20 | `RedisModule_SubscribeToServerEvent()` | 模块登记对服务器事件（复制角色变化、持久化、关闭等）的回调，服务器逐个通知。 | [源码](https://github.com/redis/redis/blob/unstable/src/redismodule.h)、[源码](https://github.com/redis/redis/blob/unstable/src/module.c) |
| X12 | S22 | `RedisModule_RegisterCommandFilter()` | 部分对应：每条命令执行前依次过所有已登记的过滤器，但过滤器只能改写命令，不能拒绝。 | [源码](https://github.com/redis/redis/blob/unstable/src/module.c)、[源码](https://github.com/redis/redis/blob/unstable/src/redismodule.h) |
| X13 | S27 | `client-output-buffer-limit <class> <hard> <soft> <seconds>` | 部分对应：两条线，达到硬限立即断开，达到软限并持续满指定秒数才断开，越线后没有放行一说。 | [文档](https://github.com/redis/redis/blob/unstable/redis.conf)、[源码](https://github.com/redis/redis/blob/unstable/src/networking.c) |
| X13 | S26 | `maxmemory`、`maxmemory-clients`（7.0 起） | 部分对应：整体额度之下再给全部客户端连接划一块，超限先断开占内存最多的连接。 | [文档](https://github.com/redis/redis/blob/unstable/redis.conf)、[源码](https://github.com/redis/redis/blob/unstable/src/config.c) |
| X13 | S47 | `INCREX` 带 `UBOUND`、`EX`、`ENX`（8.8 起） | 部分对应：一条命令里比上限并加一，超了不加、回实际增量 0，到期后计数重来；是固定窗口，上限和时长由客户端每次带上，超了怎么回自己写。 | [文档](https://redis.io/docs/latest/commands/increx/)、[源码](https://github.com/redis/redis/blob/8.12.2/src/t_string.c) |
| X13 | S48 | `maxclients` | 同时连接数定一个上限（默认 10000，集群总线连接也算在内），新连接来时先比较，满了回错误并关掉，不排队；断开即空出。 | [文档](https://redis.io/docs/latest/develop/reference/clients/)、[源码](https://github.com/redis/redis/blob/8.12.2/src/networking.c)、[源码](https://github.com/redis/redis/blob/8.12.2/redis.conf) |
| X13 | S48 | Sentinel 的 `parallel-syncs` | 部分对应：故障切换后同时改挂新主的副本最多 N 个，做完才轮到下一个；发出指令久无进展的按做完算、让出名额，整个切换超时后不再守这个数。 | [文档](https://redis.io/docs/latest/operate/oss_and_stack/management/sentinel/)、[源码](https://github.com/redis/redis/blob/8.12.2/src/sentinel.c)、[源码](https://github.com/redis/redis/blob/8.12.2/sentinel.conf) |
| X13 | S49 | `proto-max-bulk-len` | 请求里单个字符串有长度上限（默认 512MB），读到对方声明的长度就先比较，超了回协议错误并关连接，命令不执行；主从复制链路不查。 | [源码](https://github.com/redis/redis/blob/8.12.2/redis.conf)、[源码](https://github.com/redis/redis/blob/8.12.2/src/networking.c)、[源码](https://github.com/redis/redis/blob/8.12.2/src/config.c) |
| X13 | S49 | `client-query-buffer-limit` | 部分对应：单个连接缓冲的请求连 `MULTI` 排队参数有上限（默认 1GB，未认证 1MB），边收边比，超了断开、没执行的作废；只记日志和计数，不回错误。 | [源码](https://github.com/redis/redis/blob/8.12.2/redis.conf)、[源码](https://github.com/redis/redis/blob/8.12.2/src/networking.c)、[源码](https://github.com/redis/redis/blob/8.12.2/src/config.c) |
| X13 | S51 | `redis-cli --cluster rebalance --cluster-weight` | 部分对应：给主节点定权重，按比例算出各自应得的哈希槽数再搬迁，权重 0 表示搬空；是手动跑一次的运维工具，不是按请求分配。 | [源码](https://github.com/redis/redis/blob/8.12.2/src/redis-cli.c) |
| X14 | S31 | 命令标志 `noscript`、`no_multi`、`loading`、`stale`、`allow_busy` | 命令表声明每条命令允许在什么场合执行，`processCommand()` 统一检查。 | [文档](https://redis.io/docs/latest/commands/shutdown/)、[源码](https://github.com/redis/redis/blob/unstable/src/server.c) |
| X14 | S31 | `CLIENT_DENY_BLOCKING` | `EXEC` 执行队列前置此标志，事务里的阻塞命令不会真的阻塞。 | [源码](https://github.com/redis/redis/blob/unstable/src/multi.c)、[源码](https://github.com/redis/redis/blob/unstable/src/server.h) |
| X14 | S31 | `RedisModule_ThreadSafeContextLock()` | 模块在别的线程里调用 Redis API 之前必须先拿这把全局锁，用完再 `Unlock`。 | [文档](https://redis.io/docs/latest/develop/reference/modules/modules-api-ref/)、[源码](https://github.com/redis/redis/blob/unstable/src/module.c) |
| X15 | S33 | `appendonly`、AOF | 开了 AOF，每条改数据的命令先追加进日志文件；重启时把日志重放一遍重建数据；日志太长时后台重写成最短的命令序列。 | [文档](https://redis.io/docs/latest/operate/oss_and_stack/management/persistence/) |
| X15 | S35 | Sentinel 的 `SENTINEL` 配置重设 | 部分对应：即使没有故障转移，Sentinel 也会把声称自己是主的副本、连错主的副本改回正确的主；但它是持续监测，不是读一份保存好的期望再算差。 | [文档](https://redis.io/docs/latest/operate/oss_and_stack/management/sentinel/) |
| X15 | S53 | `PSYNC <复制 ID> <偏移量>`、复制积压缓冲 | 副本记着处理到哪个偏移量，断线后报上来，主节点从下一个字节接着发；复制 ID 和偏移量也随 RDB 落盘，从 RDB 重启后还能接。部分对应：缺的那段已不在积压缓冲里就退回全量同步；靠 AOF 重启的接不上。 | [文档](https://redis.io/docs/latest/operate/oss_and_stack/management/replication/)、[文档](https://redis.io/docs/latest/commands/psync/)、[源码](https://github.com/redis/redis/blob/8.12.2/src/replication.c)、[源码](https://github.com/redis/redis/blob/8.12.2/src/rdb.c)、[源码](https://github.com/redis/redis/blob/8.12.2/src/server.c) |
| X15 | S53 | Stream 消费组的 `last-delivered-id`、待确认列表、`XACK` | 服务端按组记着发到哪个 ID，下次从它后面发；发出去没确认的另列在待确认列表里，消费者重启后用同一个名字可以读回来。这两样随数据持久化。部分对应：位置在投递时就前移，做没做完要看待确认列表；持久化丢多少看 RDB、AOF 的配置。 | [文档](https://redis.io/docs/latest/develop/data-types/streams/)、[源码](https://github.com/redis/redis/blob/8.12.2/src/rdb.c) |
| X16 | S36 | `busy-reply-threshold` | 部分对应：脚本运行超过阈值（默认 5 秒）就算超时，之后可以用 `SCRIPT KILL` 或 `FUNCTION KILL` 处置；处置要人或客户端去发命令，不是回调。 | [文档](https://github.com/redis/redis/blob/unstable/redis.conf) |
| X16 | S36 | `BLPOP` | 部分对应：阻塞命令带超时参数，到点服务器把客户端放回来，回复空值；没有实现者可写的处置回调。 | [文档](https://redis.io/docs/latest/commands/blpop/) |
| X16 | S37 | `down-after-milliseconds` | Sentinel 一直 ping 被盯的实例，超过这个毫秒数没有有效回复（不回 PING 或回错误），这个 Sentinel 就开始认为它下线。 | [文档](https://redis.io/docs/latest/operate/oss_and_stack/management/sentinel/) |
| X16 | S37 | `SET resource_name my_random_value NX PX 30000` | 锁带一个有效期，到点自动释放；持锁者要在有效期内做完，或者在到期前把有效期延长。 | [文档](https://redis.io/docs/latest/develop/clients/patterns/distributed-locks/) |
| X16 | S56 | 集群的 `currentEpoch`、`configEpoch` | 副本当选新主时拿到一个更大的 `configEpoch`；各节点只有看到更大的号才改绑哈希槽，拿旧号认领的节点会收到 `UPDATE` 消息。部分对应：比号的只是槽归谁，客户端的数据写入不带号；分区里的旧主在 `NODE_TIMEOUT` 内仍收写，这些写可能丢。 | [文档](https://redis.io/docs/latest/operate/oss_and_stack/reference/cluster-spec/)、[源码](https://github.com/redis/redis/blob/8.12.2/src/cluster_legacy.c) |
| X17 | S39 | `CLIENT TRACKING` | 服务端记住每个连接读过哪些键；任何客户端写了被跟踪的键，服务端就给读过的客户端推一条失效消息，客户端只丢掉旧值，下次读再取。连接断了客户端把整个本地缓存清空。 | [文档](https://redis.io/docs/latest/develop/clients/client-side-caching/) |
| X17 | S40 | `-MOVED` | 部分对应：客户端手上缓存着哈希槽到节点的对照表，用的时候发到错的节点，节点回 `-MOVED`，客户端才发现表旧了并更新；靠服务端的回答发现，不是比版本号。 | [文档](https://redis.io/docs/latest/operate/oss_and_stack/reference/cluster-spec/) |

## 没有对上的

- X09：核对时没有在 Redis 里找到可以挂靠的机制，不硬补。
- X05 只对上 P01 一个变体；X06 的 S11 多为部分对应，Redis 没有「在副本上准备好再整体替换」的通用机制，`EXEC` 也不回滚。
- X07 对上 S13、S12、S44 和 S46（S46 只是官方建议的做法）：集群的 `-MOVED`、`-ASK` 属于重定向，和「做完发现被改过再重做」的重试环不同，候选里的这一行已删除。
- 2026-12-16 增补的变体里，没有核对到可靠对应物的有：X15 的 S34 待办标记与重做、X17 的 S38 未命中填充、X12 的 S41 同接口套层；不硬补。
- 2026-12-25 增补的两个变体（X08 的 S42 一次性凭据、X12 的 S43 先缺省后定制）都没有核对到可靠对应物，不硬补。候选的两行都没收：集群故障转移投票（`lastVoteEpoch`）是「每个任期只投一票」的选举互斥，纪元号只用来给选举排序，不是发给谁、再由谁带回来的凭据；启动时内置默认值、配置文件、命令行参数一层层覆盖，只是配置分层，没有按次序调用的回调。
- 2026-12-25 稍后增补的 8 个变体（S44 到 S51）里，没有核对到可靠对应物的有：X07 的 S45 熔断与回退；不硬补。AOF 重写限流是同一个后台任务拉长间隔再试，没有给调用方的备用结果，归在 S44。
- 2026-12-28 增补的 5 个变体（S53 到 S57）里，没有核对到可靠对应物的有：X11 的 S57 按时刻表触发；不硬补。`serverCron` 是服务器内部的定时器，`save <秒> <改动数>` 是服务器自己的快照条件，都没有让使用者按时刻表登记活的地方。Redlock 文档里的 fencing token 只是给使用者的建议，Redis 不做比号，S56 不拿它当出处。

## 核对记录

候选 36 行，保留 35 行（其中改写 10 行），删除 1 行，新增 0 行。

核对所看版本：源码为 redis/redis 的 unstable 分支，文档为 redis.io/docs/latest；7.0 的版本事实取自 7.0 分支的 00-RELEASENOTES（CONFIG SET 多参数、`shutdown-timeout`、`maxmemory-clients`）。

2026-12-16 增补 X15 恢复与对账、X16 期限与心跳、X17 缓存与失效三个构形和 X12 的 S41 同接口套层：候选 9 行，由另一位核对者逐行打开出处核对后保留 9 行（其中改写 1 行），删除 0 行。

2026-12-25 增补 X08 的 S42 一次性凭据和 X12 的 S43 先缺省后定制：候选 2 行，由另一位核对者逐行打开出处核对后保留 1 行（其中改写 1 行），删除 1 行；留下的那一行是启动配置的层层覆盖，核对者定为部分对应，收录时为了和 MySQL 页同一种情况的处理一致（只有配置分层、没有回调的不收）也没有收，所以这次没有新增行。核对所看版本：源码为 8.12.2 标签，文档为 redis.io/docs/latest。

2026-12-25 稍后增补 S44 到 S51 八个变体：候选 10 行（其中改挂 0 行、新增 10 行），由另一位核对者逐行打开出处核对后保留 10 行（其中改写 8 行），删除 0 行。改写里有一行换了对应物：候选给 S47 的是 `INCR` 页上拼限速器的范例，核对时发现服务端已有 `INCREX` 命令（8.8 起），改写成它。核对所看版本：源码为 8.12.2 标签，文档为 redis.io/docs/latest。

2026-12-27 增补 S52 对接方参数表：候选 1 行（其中改挂 0 行、新增 1 行），由另一位核对者逐行打开出处核对后保留 1 行（其中改写 1 行），删除 0 行。核对所看版本：源码为 8.12.2 标签（读的是同一标签的原始文件），文档为 redis.io/docs/latest。

2026-12-28 增补 S53 到 S57 五个变体：候选 5 行（其中改挂 1 行、新增 4 行），由另一位核对者逐行打开出处核对后保留 5 行（其中改写 1 行），删除 0 行。改挂的是原挂在 S35 下的 `PSYNC`（改到 S53）。核对所看版本：源码为 8.12.2 标签（读的是同一标签的原始文件，大文件的页面抓取读不全），文档为 redis.io/docs/latest。
