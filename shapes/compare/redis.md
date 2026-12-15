# Redis 里的构形

> 14 个构形在 Redis 里各自对应什么。每一行都对照官方文档或官方源码核对过，出处在最后一列；核对日期 2026-12-15，所看的版本见出处链接。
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
| X04 | S06 | `HELLO 3` | 客户端请求 RESP3，服务端不支持该版本就回 `-NOPROTO`，连接留在 RESP2。 | [文档](https://redis.io/docs/latest/commands/hello/)、[源码](https://github.com/redis/redis/blob/unstable/src/networking.c) |
| X04 | S06 | `REPLCONF capa eof capa psync2`、`PSYNC` | 副本先声明自己的能力；增量同步条件不满足时主节点回 `+FULLRESYNC`，退回全量同步。 | [文档](https://redis.io/docs/latest/commands/psync/)、[源码](https://github.com/redis/redis/blob/unstable/src/replication.c) |
| X04 | S29 | RDB 文件头 `REDIS` 加四位版本号 | 加载时读出版本号，高于自己认识的 `RDB_VERSION` 就拒绝加载，低版本照常读。 | [源码](https://github.com/redis/redis/blob/unstable/src/rdb.c) |
| X05 | P01 | `MULTI`、`EXEC` | 命令先入队，`EXEC` 时按顺序逐条执行；某条出错，其余照常执行，文档明说不支持回滚。 | [文档](https://redis.io/docs/latest/develop/using-commands/transactions/) |
| X06 | S11 | `MULTI` 入队出错加 `EXECABORT` | 部分对应：入队阶段出错会标记事务，`EXEC` 回 `-EXECABORT` 并整体丢弃，一条也不执行。 | [文档](https://redis.io/docs/latest/develop/using-commands/transactions/)、[源码](https://github.com/redis/redis/blob/unstable/src/multi.c) |
| X06 | S11 | `rdbSave()` 先写 `temp-<pid>.rdb` 再 `rename` | 新文件完整写好之后用 `rename` 一次换掉旧文件，不会留下半个文件。 | [源码](https://github.com/redis/redis/blob/unstable/src/rdb.c) |
| X06 | S11 | `CONFIG SET` 一次带多个参数（7.0 起） | 先逐个设值，再逐个应用；任何一步失败就把所有参数恢复成旧值，回错误。 | [文档](https://redis.io/docs/latest/commands/config-set/)、[源码](https://github.com/redis/redis/blob/unstable/src/config.c) |
| X07 | S13 | `WATCH`、`MULTI`、`EXEC` | 被监视的键在 `EXEC` 前被改过，`EXEC` 回 nil，不执行任何命令，由客户端整段重做。 | [文档](https://redis.io/docs/latest/commands/exec/)、[源码](https://github.com/redis/redis/blob/unstable/src/multi.c) |
| X07 | S12 | Sentinel 的 SDOWN、ODOWN、选 leader、故障转移 | 部分对应：判断一步比一步重，主观下线、客观下线、选出 leader 之后才开始故障转移。 | [文档](https://redis.io/docs/latest/operate/oss_and_stack/management/sentinel/) |
| X08 | P02 | `REPL_STATE_NONE` 到 `REPL_STATE_CONNECTED`（`server.repl_state`） | 部分对应：副本复制过程有一组显式状态，转移写在 `syncWithMaster()` 里，没有集中的转移图。 | [源码](https://github.com/redis/redis/blob/unstable/src/server.h)、[源码](https://github.com/redis/redis/blob/unstable/src/replication.c) |
| X10 | S15 | `UNLINK` | 先把键从键空间摘掉，别人再也查不到，再由另一个线程回收内存。 | [文档](https://redis.io/docs/latest/commands/unlink/)、[源码](https://github.com/redis/redis/blob/unstable/src/db.c) |
| X10 | S15 | 加载数据期间回 `-LOADING` | 数据没加载完之前，不带 `loading` 标志的命令一律被拒绝，不对外提供服务。 | [源码](https://github.com/redis/redis/blob/unstable/src/server.c) |
| X10 | S16 | `FAILOVER`（内部 `CLIENT PAUSE WRITE`） | 主节点先暂停写入，等副本追上复制偏移量，再切换角色，最后解除暂停。 | [文档](https://redis.io/docs/latest/commands/failover/)、[源码](https://github.com/redis/redis/blob/unstable/src/replication.c) |
| X10 | S16 | `SHUTDOWN`、`shutdown-timeout`（7.0 起） | 有副本落后时先暂停客户端写入，最多等 `shutdown-timeout` 秒让副本追上，再关闭。 | [文档](https://redis.io/docs/latest/commands/shutdown/)、[源码](https://github.com/redis/redis/blob/unstable/src/server.c) |
| X11 | S18 | `RedisModule_BlockClient()`、`RedisModule_UnblockClient()` | 请求挂起成一个阻塞客户端对象，模块做完后调 `UnblockClient`，触发一次回复回调。 | [文档](https://redis.io/docs/latest/develop/reference/modules/modules-blocking-ops/)、[源码](https://github.com/redis/redis/blob/unstable/src/module.c) |
| X11 | S19 | `beforeSleep()` | 每轮事件循环进入等待之前，统一冲刷待写客户端、AOF 等这一轮攒下的事。 | [源码](https://github.com/redis/redis/blob/unstable/src/server.c) |
| X11 | S21 | `CLIENT_PENDING_WRITE`、`server.clients_pending_write` | 有回复要发时只置标志并挂入待写链表，已置位不重挂，由 `beforeSleep()` 统一写出。 | [源码](https://github.com/redis/redis/blob/unstable/src/networking.c)、[源码](https://github.com/redis/redis/blob/unstable/src/server.h) |
| X11 | S21 | 主线程执行命令 | 部分对应：命令仍由一个线程串行执行，没有并发修改；文档说新版本也用线程做别的事。 | [文档](https://redis.io/docs/latest/operate/oss_and_stack/management/optimization/benchmarks/) |
| X12 | S20 | `notify-keyspace-events` | 键被修改或过期时发布事件，订阅者各自接收，发布方不知道谁在听。 | [文档](https://redis.io/docs/latest/develop/pubsub/keyspace-notifications/)、[源码](https://github.com/redis/redis/blob/unstable/src/notify.c) |
| X12 | S20 | `RedisModule_SubscribeToServerEvent()` | 模块登记对服务器事件（复制角色变化、持久化、关闭等）的回调，服务器逐个通知。 | [源码](https://github.com/redis/redis/blob/unstable/src/redismodule.h)、[源码](https://github.com/redis/redis/blob/unstable/src/module.c) |
| X12 | S22 | `RedisModule_RegisterCommandFilter()` | 部分对应：每条命令执行前依次过所有已登记的过滤器，但过滤器只能改写命令，不能拒绝。 | [源码](https://github.com/redis/redis/blob/unstable/src/module.c)、[源码](https://github.com/redis/redis/blob/unstable/src/redismodule.h) |
| X13 | S27 | `client-output-buffer-limit <class> <hard> <soft> <seconds>` | 部分对应：两条线，达到硬限立即断开，达到软限并持续满指定秒数才断开，越线后没有放行一说。 | [文档](https://github.com/redis/redis/blob/unstable/redis.conf)、[源码](https://github.com/redis/redis/blob/unstable/src/networking.c) |
| X13 | S26 | `maxmemory`、`maxmemory-clients`（7.0 起） | 部分对应：整体额度之下再给全部客户端连接划一块，超限先断开占内存最多的连接。 | [文档](https://github.com/redis/redis/blob/unstable/redis.conf)、[源码](https://github.com/redis/redis/blob/unstable/src/config.c) |
| X14 | S31 | 命令标志 `noscript`、`no_multi`、`loading`、`stale`、`allow_busy` | 命令表声明每条命令允许在什么场合执行，`processCommand()` 统一检查。 | [文档](https://redis.io/docs/latest/commands/shutdown/)、[源码](https://github.com/redis/redis/blob/unstable/src/server.c) |
| X14 | S31 | `CLIENT_DENY_BLOCKING` | `EXEC` 执行队列前置此标志，事务里的阻塞命令不会真的阻塞。 | [源码](https://github.com/redis/redis/blob/unstable/src/multi.c)、[源码](https://github.com/redis/redis/blob/unstable/src/server.h) |
| X14 | S31 | `RedisModule_ThreadSafeContextLock()` | 模块在别的线程里调用 Redis API 之前必须先拿这把全局锁，用完再 `Unlock`。 | [文档](https://redis.io/docs/latest/develop/reference/modules/modules-api-ref/)、[源码](https://github.com/redis/redis/blob/unstable/src/module.c) |

## 没有对上的

- X09：核对时没有在 Redis 里找到可以挂靠的机制，不硬补。
- X05 只对上 P01 一个变体；X06 的 S11 多为部分对应，Redis 没有「在副本上准备好再整体替换」的通用机制，`EXEC` 也不回滚。
- X07 只对上 S13 和 S12：集群的 `-MOVED`、`-ASK` 属于重定向，和「做完发现被改过再重做」的重试环不同，候选里的这一行已删除。

## 核对记录

候选 36 行，保留 35 行（其中改写 10 行），删除 1 行，新增 0 行。

核对所看版本：源码为 redis/redis 的 unstable 分支，文档为 redis.io/docs/latest；7.0 的版本事实取自 7.0 分支的 00-RELEASENOTES（CONFIG SET 多参数、`shutdown-timeout`、`maxmemory-clients`）。
