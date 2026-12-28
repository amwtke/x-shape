<!-- 由 tools/build_skill.py 从 shapes/X10-publish-and-retire.md 生成，不要手改。原文：https://github.com/amwtke/x-shape/blob/master/shapes/X10-publish-and-retire.md -->

# X10 发布与下线：建好了才露面；下线先摘牌、等用完、再拆

<!-- gen:head:begin -->
> **回答的问题**：一个正在被别人使用的东西（服务、配置、对象、连接），怎样安全地上线、变更、下线，不让使用者撞上半成品或者踩空？
> **变体**：[S15 两段式生命周期](S15-two-phase-lifecycle.md)、[S16 关闸排空](S16-gate-and-drain.md)、[S55 协作式停止](S55-cooperative-stop.md)
> **对应的设计模式**：代理（部分）；状态（相关）
> **也叫**：引用计数、优雅启停、就绪探针、连接排空（draining）、RCU、协作式取消（cooperative cancellation）、中断标志
<!-- gen:head:end -->

## 这个构形是什么

<!-- gen:what:begin -->
上线：在暗处完全建好，最后一步才对外可见。下线或变更：先摘掉入口（关闸），等已经在用的人全部用完（排空），再动手。使用者进来之前要先「尝试进入」，进不来就得处理。还有一种是停下正在做的长事：停止方只留一个「请停」的记号，干活的在安全点自己收手，记下停在哪。

**生活里的例子**

- 新店装修完才开门；闭店先挂牌，等顾客走完再锁门。
- 修路：封路口→等车走完→施工→放行。
- 图书馆闭馆前半小时停止入馆。

**业务里的例子**

- 服务就绪后才注册到注册中心；停机先摘流量，再等在途请求。
- 商品上架、下架。
- 配置热更新。
- 日终切账期间暂停入账。
- 运营叫停正在跑的批量代发，查清以后从停下的地方接着发。

**业务文档里出现这些说法，就该想到它**：「上线」「下线」「优雅停机」「热更新」「等在途请求」「正在使用时不能」「停止任务」「取消正在跑的」「暂停后继续」
<!-- gen:what:end -->

> **机器能检查的描述**：[formal/X10-publish-and-retire.md](https://github.com/amwtke/x-shape/blob/master/formal/X10-publish-and-retire.md)。这个构形的规则在那里写成了检查器能跑的形式，和编程语言无关；落地时要定哪几件事、每种选择会有什么后果，也在那一页。

## 来历

这个构形是从 Linux 内核里总结出来的，没有来自作者自己仓库的变体。S15 取自设备模型（内核里描述所有硬件设备的那一层）、文件描述符表（进程打开的文件编号）、网络设备注册和 cgroup（内核里给一组进程限定资源的机制）。S16 取自块设备队列（磁盘读写请求的排队层）、USB 请求和工作队列（内核里把活儿排队交给后台线程的机制）。S55 取自内核线程的停止、md（软件 RAID）的阵列重建和 btrfs 文件系统的平衡（在线搬数据）。

| 取自哪个系统 | 它在那里解决什么问题 | 总结成了哪个变体 |
|---|---|---|
| 设备模型：`drivers/base/core.c:2542` 的 `device_release` | 设备被很多方拿着引用，什么时候才能真正释放 | S15 两段式生命周期 |
| 文件描述符：`include/linux/file.h:92` 的 `get_unused_fd_flags` | 先占号，打开文件造好后才发布给用户态，造不出来要把号放回 | S15 两段式生命周期 |
| cgroup 的 css：`kernel/cgroup/cgroup.c:6090` 的 `kill_css` | 控制器对象要先撤销发布，分阶段释放，在途的人用完才能拆 | S15 两段式生命周期、S16 关闸排空 |
| 块设备队列：`block/blk-mq.c:163` 的 `__blk_freeze_queue_start` | 驱动重置、改队列时，要先拦住新请求，等在途请求做完 | S16 关闸排空 |
| USB 请求：`drivers/usb/core/urb.c:708` 一带 | 取消一个请求时，要先拒绝新提交，再等正在用它的人归零 | S16 关闸排空 |
| 工作队列：`kernel/workqueue.c:4569` 的 `disable_work_sync` | 改动前要禁止再排队，并等正在执行的那一次结束 | S16 关闸排空 |
| 内核线程：`kernel/kthread.c:747` 的 `kthread_stop` | 让常驻的后台循环自己退出，停的人要等到它真的退出 | S55 协作式停止 |
| md 阵列重建：`drivers/md/md.c:5156` 的 `stop_sync_thread` | 几小时的盘间同步要能随时打断，以后接着做 | S55 协作式停止 |
| btrfs 平衡：`fs/btrfs/volumes.c:5058` 的 `btrfs_pause_balance` | 搬到一半要能暂停或取消，取消了也要把收尾做完 | S55 协作式停止 |

它不是某个子系统的特例：S15 的规格卡列了 7 个独立子系统，S16 列了 6 个，S55 走全流程的有 3 个。逐个变体的细节见下面「Linux 内核里」一节。

## 使用场景

需求里出现「正在被人用的东西要上线、变更或下线」，而且不能让使用者撞上半成品或被中途掐断，就该想到它。

- **商品上架与下架（S15）**。需求写「商品先存草稿，审核通过才上架」「下架后搜不到，但已经在下单的人要能走完」。不用时，常见写法是一个 `status` 字段加到处判断，搜索、缓存、订单各查各的，漏改一处就会卖出下架商品或把在途订单弄坏。用了之后，写进搜索和目录这一步固定放在最后，下架先摘入口，等在途订单放手后才归档清理。以后多一种可上架的对象，只补初始化、发布、撤销发布、释放几个回调。Spring 容器在单例建好后才发布 `ContextRefreshedEvent`，也是同样的先建好后露面。
- **API 密钥的开通与吊销（S15）**。需求写「密钥创建后才生效，吊销后新请求立即不可用，历史调用记录保留到清理」。不用时，吊销往往直接删记录，正在处理的请求要么崩溃要么继续放行。用了之后，网关只能「尝试取」密钥，取不到就当不存在，吊销摘掉入口，在途请求走完才释放。要给一类新凭证加这套规矩，只写它自己的几个回调。
- **租户开通与注销（S15）**。需求写「开通要建库、建队列、配域名，全部完成才对外可见；注销先停服务，再逐步回收」。不用时，开通脚本做到一半失败，留下半成品租户，别人已经能访问。用了之后，前面所有可能失败的步骤都在暗处做，失败走统一的清理出口，最后一步发布不返回错误。以后多一种资源，在初始化和释放里各加一行。
- **优雅停机（S16）**。需求写「发布时先停止接收请求，等在途请求处理完或超时，再退出」。不用时，各服务靠 `sleep` 一个固定秒数碰运气。用了之后，关闸、等在途、退出的顺序固定，等多久、超时后怎么办写在闸的定义里。Spring Boot 的 `server.shutdown` 就是这个做法。以后新服务只填时限，不再各写一套。
- **费率表与路由表的切换（S16）**。需求写「切换费率表之前，要等用到旧费率的交易都结束」。不用时，直接改配置，在途交易前半段按旧费率、后半段按新费率，对账时才发现。用了之后，改动函数写在一个回调里，关闸、排空、改动、开闸由框架串起来，开闸放在 finally 里，改失败也会重新开闸。以后多一张要热切换的表，只写它的改动函数。
- **账户冻结与渠道暂停（S16）**。需求写「风控命中后冻结账户，处理完解冻」「某个支付渠道出故障，暂停后恢复」。不用时，冻结只是改个标志，冻结前已经发出的请求仍在继续，边界说不清。用了之后，使用者用成对的「进入、退出」括住操作，冻结即关闸，等已进入的做完才算冻结生效，同一个账户可以反复关闸、开闸。进不来时报错、稍后再试还是当作不存在，每个使用点自己选。
- **营销活动的上线与下线（S15，改规则时用 S16）**。需求写「活动规则、库存、页面全部就绪，到点才对用户可见；结束后等在途订单走完再释放库存」。不用时，常见做法是提前把活动对象放进可查的地方，靠开始时间字段挡人，库存预占和页面状态各自为政。用了之后，初始化、发布、撤销发布、释放四个回调各管一段，活动进行中调整折扣档位则先关闸、等在途订单走完、改完再开闸。以后多一种活动类型，换一套回调。
- **租户数据迁移（S16）**。需求写「迁移期间该租户不允许新的写入，迁完恢复」。不用时，迁移脚本靠停机公告和人工确认。用了之后，只关这个租户的写入闸，等该租户在途写入结束再迁，读取不受影响。其他租户不动，以后迁移下一个租户，换一个闸的对象即可。
- **批量任务中途叫停（S55）**。需求写「批量代发跑到一半发现名单有错，要能停下来，改完从断点接着发」。改名单算换了任务内容，旧的进度位置不沿用（S53 R17）：按改好的名单从头过一遍，已发的靠单据号认出来跳过，效果上是接着发。不用时，常见做法是杀进程或直接把状态改成「已停」，这一批发到哪说不清，执行方可能还在发。用了之后，停止方只写「请停」记号，干活的做完手上这一单元就收尾，记下做到哪，退出后才记「已停」；等到时限还没停，拿得到没停名单。以后多一种长任务，只写它的单元函数、进度位置和清理段。
- **发版时停住在跑的定时任务（S55，和 S16 合用）**。需求写「发版时对账任务停在批次边界，新版本接着跑」。只用 S16，关了闸还得等这一轮跑完，一轮几十分钟就等不起。先关闸不接新任务，紧接着给在跑的发请停，然后等。新版本启动后由发版流程显式续跑。

**不适合的场景**

- 东西只在一次流程里用，用完就丢：不要用，用 X05 的作用域资源（S09）。X10 管被多方长期共享的东西。
- 只有「启用、停用」两个状态，可以反复切换，也没有别人持有它：不要用，一个普通状态机（X08）就够。S15 的状态是固定的四个，所有对象一样。
- 想让生产方在水位上升时慢慢变慢，而不是全拒：不要用 S16，用 X13 的双水位（S27）。
- 整件事几秒就做完，或者随时强杀也不留半成品：不要用 S55，让它做完，或者直接杀。
- 要撤销已经做成的部分（发出去的款要追回）：S55 不管撤销，那是补偿（S08）。
- 改动在副本上做好、校验通过后一次切换，不需要等在途使用者：不要用 S16，用 S11 校验后原子提交。

## 你早就见过它

<!-- gen:seen:begin -->
**Linux 内核里**：`device_add` 与 `release`、`fd_install`、块设备队列冻结。详见下面「Linux 内核里」一节。

**业界软件里最常见的几处**（每一行都对照官方文档或官方源码核对过）：

| 软件 | 在哪里 | 怎么对上的 | 变体 |
|---|---|---|---|
| [Spring](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spring.md) | `ContextRefreshedEvent`、`@PostConstruct`、`@PreDestroy` | 容器把单例都建好后才发布 `ContextRefreshedEvent` 宣布就绪；销毁时先回调 `@PreDestroy`。 | S15 |
| [Spring Boot](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spring-boot.md) | `server.shutdown`、`spring.lifecycle.timeout-per-shutdown-phase` | 宽限期内拒新请求、放行在途请求；2.3 引入，3.4 起默认 graceful，宽限默认 30 秒。 | S16 |
| [Spring Boot](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spring-boot.md) | `ReadinessState.ACCEPTING_TRAFFIC` | 所有 runners 跑完、ApplicationReadyEvent 发出之后，紧接着才发布，之前平台不会把流量路由进来。 | S15 |
| [Node.js 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/nodejs.md) | Node 核心 `server.close()` | 不再接受新连接并关掉空闲连接（v19.0.0 起），其余等请求结束后关闭。 | S16 |
| [MySQL](https://github.com/amwtke/x-shape/blob/master/shapes/compare/mysql.md) | 元数据锁（MDL） | 在线 DDL 要等持有表锁的事务结束；它排队等的时候，后来的事务也被挡在它后面。 | S16 |
| [Redis](https://github.com/amwtke/x-shape/blob/master/shapes/compare/redis.md) | `UNLINK` | 先把键从键空间摘掉，别人再也查不到，再由另一个线程回收内存。 | S15 |

<details>
<summary>全部 42 处对照：Spring 3、Spring Boot 3、Redis 5、Kafka 4、MySQL 5、Node.js 6、Python 7、Spark 4、Elasticsearch 5（点开看）</summary>

写着「部分对应」的行，是只对上一部分，差在哪里写在同一格里。出处链接在各软件的对照页。

| 软件 | 在哪里 | 怎么对上的 | 变体 |
|---|---|---|---|
| [Spring](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spring.md) | `ContextRefreshedEvent`、`@PostConstruct`、`@PreDestroy` | 容器把单例都建好后才发布 `ContextRefreshedEvent` 宣布就绪；销毁时先回调 `@PreDestroy`。 | S15 |
| [Spring](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spring.md) | `setWaitForTasksToCompleteOnShutdown()`、`setAwaitTerminationSeconds()` | 部分对应：设为 true 时不打断在途任务、队列里的也跑完，等待时限由 `awaitTerminationSeconds` 定。 | S16 |
| [Spring](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spring.md) | Spring Batch：`JobOperator.stop()` | 部分对应：停止方把状态写进仓库就返回，这时作业记录已经是 `STOPPED`，步骤可能还在做当前这一块；卡上的「请停」「已停」两个状态在这里是一个，要确认真停了得另看步骤的记录。步骤每块写进度时从仓库同步到停止状态、记下要终止，下一块开始前收尾；`Tasklet` 步骤要实现 `StoppableTasklet` 才会另外收到通知。 | S55 |
| [Spring Boot](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spring-boot.md) | `ReadinessState.ACCEPTING_TRAFFIC` | 所有 runners 跑完、ApplicationReadyEvent 发出之后，紧接着才发布，之前平台不会把流量路由进来。 | S15 |
| [Spring Boot](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spring-boot.md) | `WebServerStartStopLifecycle` | 内嵌 web server 在上下文刷新末尾才启动，此前 bean 已建好，请求不会撞上半成品。 | S15 |
| [Spring Boot](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spring-boot.md) | `server.shutdown`、`spring.lifecycle.timeout-per-shutdown-phase` | 宽限期内拒新请求、放行在途请求；2.3 引入，3.4 起默认 graceful，宽限默认 30 秒。 | S16 |
| [Redis](https://github.com/amwtke/x-shape/blob/master/shapes/compare/redis.md) | `UNLINK` | 先把键从键空间摘掉，别人再也查不到，再由另一个线程回收内存。 | S15 |
| [Redis](https://github.com/amwtke/x-shape/blob/master/shapes/compare/redis.md) | 加载数据期间回 `-LOADING` | 数据没加载完之前，不带 `loading` 标志的命令一律被拒绝，不对外提供服务。 | S15 |
| [Redis](https://github.com/amwtke/x-shape/blob/master/shapes/compare/redis.md) | `FAILOVER`（内部 `CLIENT PAUSE WRITE`） | 主节点先暂停写入，等副本追上复制偏移量，再切换角色，最后解除暂停。 | S16 |
| [Redis](https://github.com/amwtke/x-shape/blob/master/shapes/compare/redis.md) | `SHUTDOWN`、`shutdown-timeout`（7.0 起） | 有副本落后时先暂停客户端写入，最多等 `shutdown-timeout` 秒让副本追上，再关闭。 | S16 |
| [Redis](https://github.com/amwtke/x-shape/blob/master/shapes/compare/redis.md) | `SCRIPT KILL`、`FUNCTION KILL` | 停的一方只在运行上下文里置 `SCRIPT_KILLED`；Lua 执行中由钩子隔一段看一次，看到就报错退出。部分对应：看标志的是脚本引擎，不是脚本自己；脚本要先超过忙时阈值才会处理到这条命令；已经写过数据就拒绝停。 | S55 |
| [Kafka](https://github.com/amwtke/x-shape/blob/master/shapes/compare/kafka.md) | broker 配置 `controlled.shutdown.enable` | 停机前先把本机担任 leader 的分区迁走，让每个分区不可用的时间缩到几毫秒。 | S16 |
| [Kafka](https://github.com/amwtke/x-shape/blob/master/shapes/compare/kafka.md) | `KafkaProducer.close(Duration)` | 在时限内等已排队的请求发完再关；时限为零就不等。 | S16 |
| [Kafka](https://github.com/amwtke/x-shape/blob/master/shapes/compare/kafka.md) | 日志段的 `.deleted` 后缀与 `file.delete.delay.ms` | 删除段先把文件改名加 .deleted，再按 file.delete.delay.ms 延后真正删除。 | S15 |
| [Kafka](https://github.com/amwtke/x-shape/blob/master/shapes/compare/kafka.md) | `LogCleanerManager.abortAndPauseCleaning()` 与 `checkCleaningAborted()` | 要停某个分区的日志压缩，停的一方只把状态改成 `LOG_CLEANING_ABORTED`；清理线程处理每段数据时自己查，看到就抛异常，删掉压到一半的文件；停的一方一直等到状态变成暂停才返回，没有超时升级。 | S55 |
| [MySQL](https://github.com/amwtke/x-shape/blob/master/shapes/compare/mysql.md) | 元数据锁（MDL） | 在线 DDL 要等持有表锁的事务结束；它排队等的时候，后来的事务也被挡在它后面。 | S16 |
| [MySQL](https://github.com/amwtke/x-shape/blob/master/shapes/compare/mysql.md) | 组复制成员状态 `RECOVERING`、`ONLINE` | 部分对应：新成员先做分布式恢复，手册说只有 ONLINE 才算与组完全同步并参与其中。 | S15 |
| [MySQL](https://github.com/amwtke/x-shape/blob/master/shapes/compare/mysql.md) | InnoDB purge | 部分对应：被删除的行要等没有读视图和回滚再需要它，才物理清除。 | S15 |
| [MySQL](https://github.com/amwtke/x-shape/blob/master/shapes/compare/mysql.md) | `buf_fix_count` | 部分对应：缓冲池页的这个计数大于 0 表示有人在用，此时不在 LRU 链上，也不能变回空闲页。 | S15 |
| [MySQL](https://github.com/amwtke/x-shape/blob/master/shapes/compare/mysql.md) | `KILL QUERY`、`KILL CONNECTION`、`thd->killed` | 下命令的一方给那个线程置终止标志（连接空闲时的 `KILL QUERY` 不置），执行语句的线程在读行之类的检查点自己看，看到就中止并清理；`KILL` 不等它停完就返回。 | S55 |
| [Node.js 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/nodejs.md) | Node 核心 `server.close()` | 不再接受新连接并关掉空闲连接（v19.0.0 起），其余等请求结束后关闭。 | S16 |
| [Node.js 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/nodejs.md) | `server.closeIdleConnections()`、`server.closeAllConnections()`（v18.2.0 起） | 等不及时的加码手段：前者只关空闲连接，后者连正在处理的也一并关掉。 | S16 |
| [Node.js 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/nodejs.md) | libuv `uv_ref()`、`uv_unref()`；Node `server.unref()` | 部分对应：事件循环里还有活跃且被引用的句柄，进程就不退出。 | S15 |
| [Node.js 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/nodejs.md) | PM2 `wait_ready` 加 `process.send('ready')` | 进程自己报告就绪后，PM2 才把它算作上线。 | S15 |
| [Node.js 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/nodejs.md) | Node 核心 `AbortController`、`AbortSignal`（`signal.aborted`、`abort` 事件、`throwIfAborted()`） | 停的一方调 `abort()` 留记号，干活的自己读 `aborted`、听事件或在安全点 `throwIfAborted()`。部分对应：只给记号，收尾和「停没停下来」要自己管。 | S55 |
| [Node.js 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/nodejs.md) | BullMQ 的 `worker.cancelJob()` | 处理函数的第三个参数是 `AbortSignal`，取消时置上它，处理函数自己检查或监听后收尾。部分对应：不看信号的处理函数照常跑完；取消后若还有 `attempts`，普通错误会让它重试。 | S55 |
| [Python 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/python.md) | 标准库 `ThreadPoolExecutor.shutdown(wait=True)` | 关闸后再 `submit()` 抛 `RuntimeError`，`wait=True` 时等排队和在途的任务做完才返回。 | S16 |
| [Python 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/python.md) | 标准库 `multiprocessing.Pool` 的 `close()` 与 `join()` | `close()` 不再接受新任务，`join()` 等工作进程退出，调用前必须先 `close()` 或 `terminate()`。 | S16 |
| [Python 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/python.md) | gunicorn 的 `graceful_timeout` | 部分对应：TERM 触发优雅关闭，worker 在限时内处理完手上的请求，超时强杀。 | S16 |
| [Python 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/python.md) | CPython 的引用计数（`Py_DECREF`） | 部分对应：引用计数降到 0，才调用类型的释放函数，还有人持有引用就不会被释放。 | S15 |
| [Python 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/python.md) | ASGI lifespan 协议的 `lifespan.startup.complete` | 服务器必须等到应用发出启动完成的消息，才开始处理连接。 | S15 |
| [Python 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/python.md) | 标准库 `asyncio` 的 `Task.cancel()` | `cancel()` 只是提出请求，事件循环下一轮往协程里抛 `CancelledError`，协程用 `try`/`finally` 收尾，也可以压下不理。部分对应：记号以异常的形式在 `await` 处送到，不用自己查；不会 `await` 的长循环停不下来。 | S55 |
| [Python 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/python.md) | Celery 的 `AbortableTask`、`is_aborted()` | 调用方 `abort()` 只在结果后端记个状态，任务在自己选的点上调 `is_aborted()` 看到后收尾返回。部分对应：要任务自己查才有效；源码开头的说明写明只适用于数据库类结果后端。 | S55 |
| [Spark](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spark.md) | `spark.decommission.enabled`（3.1.0 起） | 开启后 executor 下线时尽力迁走 RDD 块和 shuffle 块，再正常退出。 | S16 |
| [Spark](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spark.md) | `spark.streaming.stopGracefullyOnShutdown` | 开启后 JVM 关闭时优雅停止 StreamingContext，等已收到的数据处理完。 | S16 |
| [Spark](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spark.md) | `ContextCleaner` | 对 RDD、ShuffleDependency、Broadcast 持弱引用，对象不再被应用引用后由后台线程清理远端数据。 | S15 |
| [Spark](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spark.md) | `SparkContext.cancelJobGroup`、`TaskContext.isInterrupted`、`spark.task.reaper.*` | 取消时给任务记下被杀原因；任务自己查 `isInterrupted()`，框架包过的迭代器在 `hasNext` 时也查，看到就抛异常收尾。开了 reaper 会盯着没停下的任务打线程栈，配了 `killTimeout` 到点还会杀掉执行器进程。部分对应：不查记号的代码停不下来；reaper、`interruptOnCancel` 默认都关。 | S55 |
| [Elasticsearch](https://github.com/amwtke/x-shape/blob/master/shapes/compare/elasticsearch.md) | `IndexShardOperationPermits.blockOperations` | 每个操作持许可；要独占时先把新操作排队延后，等在途许可全部归还再动手。 | S16 |
| [Elasticsearch](https://github.com/amwtke/x-shape/blob/master/shapes/compare/elasticsearch.md) | 关闭索引 `MetadataIndexStateService.closeIndices` | 先加写阻塞，再等各分片在途操作结束，最后才把索引状态改成 CLOSE。 | S16 |
| [Elasticsearch](https://github.com/amwtke/x-shape/blob/master/shapes/compare/elasticsearch.md) | `AbstractRefCounted`：`tryIncRef()`、`decRef()` | 引用数归零后 `tryIncRef()` 返回 false，用的人必须处理；最后一个 `decRef()` 才真正释放。 | S15 |
| [Elasticsearch](https://github.com/amwtke/x-shape/blob/master/shapes/compare/elasticsearch.md) | 分片副本 `INITIALIZING` 到 `STARTED` | 恢复完成、master 标成 STARTED 之后，这份副本才被当作可收发请求的分片。 | S15 |
| [Elasticsearch](https://github.com/amwtke/x-shape/blob/master/shapes/compare/elasticsearch.md) | `POST _tasks/_cancel`、`CancellableTask.isCancelled()` | 取消只给任务打记号；各操作在检查点自己查，例如按查询改删和 reindex 在批次之间查到就收尾。还没停的任务在任务查询接口里一直看得到。 | S55 |

</details>
<!-- gen:seen:end -->

## 用起来是什么样

### 框架管什么

- 创建和发布的顺序：对象先在查询入口之外建好，发布是创建流程里最后一步，而且这一步不能失败。发布之后不再允许回滚，使用者永远看不到半成品。
- 使用者进来的唯一方式是「尝试进入」：进得来才拿到句柄，进不来就当作对象不存在，由调用方处理。业务代码拿不到绕过这道关的读取入口。
- 下线的顺序：先摘掉入口，再等手里还握着对象的人全部放手，最后才调用释放。释放只有一个出口。
- 句柄的计数由框架维护。使用者用完关闭句柄，计数才会减下来；计数归零之前，底层数据不会被删。
- （S16）关闸、排空、改动、开闸四步由框架的一个入口串起来，开闸放在 finally 里，改动失败也会重新开闸。
- （S16）排空等多久、超时后怎么升级，由框架掌握，业务代码只提供参数。
- （S55）停止的流程：写「请停」记号、叫醒干活方、开工前和每个单元边界自查、只做收尾、退出后才写「已停」。停止方等终态有时限。

### 你写什么

- 初始化函数：填字段，做所有可能失败的准备。写在一个实现类或一个方法引用里，几行到几十行，视对象复杂度而定。
- 发布函数：把对象放进查询入口，例如写进目录、注册表、搜索索引。通常只有一两行，不返回错误。
- 撤销发布函数：把对象从查询入口摘掉，并改状态字。同样很短。
- 释放函数：删除底层数据、归还占用的库存和外部资源。这是整个系统里唯一允许真正删除的地方。
- 失败时的清理函数：发布前失败后怎么丢掉半成品，通常是一个短方法。
- （S16）进入失败时的处理：报错、让用户稍后再试，还是当作不存在。每个使用点都要选一种，没有默认值。
- （S16）改动函数、排空时限、超时后的手段和复查时限：改动函数写在调用处的一个回调里，时限和手段写在闸的定义里。多实例或停机用的闸还要给几个时间参数（见规格卡第 2 节）。
- （S55）单元函数、进度位置、清理与补偿段，外加几项必须声明的取法和时限：自查最长间隔、子动作怎么停、停和做完同时到认谁、停止方等多久、等不到怎么办（全表见规格卡第 2 节）。

### 写错了谁来拦

| 写错的情况 | 谁来拦 | 内核里的做法 |
|---|---|---|
| 发布之后又加了一个会失败的步骤 | 编译器 | 发布函数没有返回值，调用方想处理失败也没有地方接：`fd_install` 在 `fs/file.c:680`，`iommufd_object_finalize` 在 `drivers/iommu/iommufd/main.c:102` |
| 查找之后不处理「取不到」的分支 | 编译器 | `refcount_inc_not_zero` 带 `__must_check`，返回值被忽略就编译告警，见 `include/linux/refcount.h:333` |
| 没写释放函数，或者写成空实现 | 运行时检查 | `device_release` 发现没有释放回调就 `WARN`，见 `drivers/base/core.c:2568` |
| 开闸的次数比关闸多 | 运行时检查 | `mq_freeze_depth` 减到负数就触发 `WARN_ON_ONCE`，见 `block/blk-mq.c:219` |
| 初始化已经做完，失败后直接删数据，不走放引用 | 只能靠评审 | 内核里也只靠约定，`device_add` 的注释要求这种情况只许 `put_device`，见 `drivers/base/core.c:3563` |
| 排空一直等，没有时限和升级手段 | 只能靠评审 | 内核里也只靠约定，`blk_mq_freeze_queue_nomemsave` 就是无限等，见 `block/blk-mq.c:204` |
| （S55）循环里不看记号，或睡下去叫不醒 | 只能靠评审和测试 | 内核线程只有开工前那一次由框架查（`kernel/kthread.c:433`），循环里全靠自觉 |
| （S55）定义里的几个时限配不拢，例如停止等待比一个单元还短 | 启动时校验 | 内核里没有，迁移新增 |

表里前三种「谁来拦」（编译器、启动时校验、运行时检查）的行，落地成业务框架时应当做成 `build()` 时的检查或者测试。

## 变体：怎么选

<!-- gen:variants:begin -->
先回答这个问题：**是对象的「生与死」，是运行中「暂停一下改个东西」，还是把正在做的长事叫停？**

| 变体 | 什么时候用它 | 它规定了什么 | 详细 |
|---|---|---|---|
| **S15 两段式生命周期** | 对象的生与死：什么时候才算建好、什么时候才能释放。 | 对象先在暗处完全建好，最后一步才对外可见；下线时先摘掉入口，等所有正在用它的人用完，再真正释放。 | [规格卡](S15-two-phase-lifecycle.md) · [源码走读](https://github.com/amwtke/x-shape/blob/master/shapes/examples/S15-two-phase-lifecycle.md) |
| **S16 关闸排空** | 运行中暂停一下改个东西，改完继续。 | 要改一个正在被使用的东西：先关闸不让新的进来，等已经进来的全部做完，再改，改完开闸。 | [规格卡](S16-gate-and-drain.md) · [源码走读](https://github.com/amwtke/x-shape/blob/master/shapes/examples/S16-gate-and-drain.md) |
| **S55 协作式停止** | 正在做的长事要提前叫停：留个记号让它自己在安全点收手，停在哪记下来。 | 要停下一件正在做的长事：停止方只留一个「请停」的记号，干活的在安全点自己看，看到就收尾、记下停在哪、报告已停；到时限还没停再升级。 | [规格卡](S55-cooperative-stop.md) · [源码走读](https://github.com/amwtke/x-shape/blob/master/shapes/examples/S55-cooperative-stop.md) |
<!-- gen:variants:end -->

## Linux 内核里

这个构形在内核里到处都是：设备、文件描述符、网络设备、cgroup 都是「建好才发布、引用归零才释放」，改动运行中的块设备队列、USB 请求、工作队列则是「关闸、排空、改、开闸」。`refcount_inc_not_zero` 一个名字，源码根下实测有 218 个文件在用。

| 变体 | 内核里的哪一块 | 框架是谁 | 接进来的各家要写什么 |
|---|---|---|---|
| S15 | 设备模型 | `drivers/base/core.c` 的 `device_add` 负责发布，`device_release` 负责最后释放（`drivers/base/core.c:2542`） | 每种设备填自己的 `release` 回调，其余流程不用管 |
| S15 | 文件描述符 | `fs/file.c` 里 `fd_install` 是发布，`include/linux/file.h:92` 的 `get_unused_fd_flags` 先占号 | 只写「造出打开文件」这一个表达式，占号、失败放回、发布都由宏完成 |
| S15 | 网络设备 | `net/core/dev.c` 的 `register_netdevice` 与 `netdev_run_todo`（`net/core/dev.c:11687`） | 网卡驱动提供 `ndo_init`、`ndo_uninit` 和析构函数 |
| S15 | cgroup 的 css | `kernel/cgroup/cgroup.c:6090` 的 `kill_css` 先撤销发布，再分阶段释放 | 各个控制器填 `css_online`、`css_offline`、`css_released`、`css_free` |
| S16 | 块设备队列 | `block/blk-mq.c:163` 的 `__blk_freeze_queue_start` 关闸，`blk_queue_enter` 是进入（`block/blk-core.c:304`） | nvme、scsi 等驱动在重置、改队列时成对调用冻结与解冻 |
| S16 | USB 请求 | `drivers/usb/core/urb.c:708` 先 `atomic_inc(&urb->reject)`，再在 717 行等 `use_count` 归零 | 驱动只调用 `usb_kill_urb` 或 `usb_poison_urb`，不碰计数 |
| S16 | 工作队列 | `kernel/workqueue.c:4569` 的 `disable_work_sync` 禁止再排队并等当前执行结束 | 使用方在改动前后成对调用禁用与启用 |
| S55 | 内核线程 | `kernel/kthread.c:747` 的 `kthread_stop` 置位、叫醒、等退出 | 线程在循环条件里调 `kthread_should_stop`（`kernel/kthread.c:148`），跳出后自己收尾、返回 |
| S55 | md 阵列重建 | `drivers/md/md.c:5156` 的 `stop_sync_thread` 置 `MD_RECOVERY_INTR`，主循环见位就跳出（`drivers/md/md.c:9690`） | 各阵列级别填 `sync_request`，长等待的条件里带上记号 |
| S55 | btrfs 平衡 | `fs/btrfs/volumes.c:5058` 的暂停和 `fs/btrfs/volumes.c:5087` 的取消各递一个计数；块组边界查暂停（`fs/btrfs/volumes.c:4362`） | 只有这一家实现；搬迁内层另查是否取消（`fs/btrfs/relocation.c:3597`） |

每个变体各有一页源码走读，见上面「变体：怎么选」表格的最后一列。

## 对应的设计模式

<!-- gen:gof:begin -->
| 模式 | 关系 | 说明 | 业界软件里的例证 |
|---|---|---|---|
| 代理 Proxy | 部分 | 使用者手里拿的是句柄或带计数的引用，要先「尝试进入」才能用到对象本身。 |  |
| 状态 State | 相关 | 每个对象都走同一条固定路线：未发布、可用、正在下线、已释放。 |  |

23 个模式的完整对照见 [compare/design-patterns.md](https://github.com/amwtke/x-shape/blob/master/shapes/compare/design-patterns.md)，例证的出处在各软件的对照页里。
<!-- gen:gof:end -->

## 别用错

<!-- gen:confuse:begin -->
- 和 X05 的作用域资源（S09）：只在一次流程里用的东西，随流程结束释放；被多方长期共享的东西，要用 X10。
- 和 X08 状态机：S15 的状态是固定的四个（建好、发布、摘牌、释放），所有对象一样；业务自己的状态用 X08。
- S16 和 S55：S16 在门口拦住新来的、等在途的走完；S55 叫在途的提前收手、留下进度以后能续。停机时常常两张一起用。
- 和 X11 的请求取消（S18）：S18 取消的是一次还没回音的请求；S55 停的是一件分很多单元做的长事，停了要能续。
<!-- gen:confuse:end -->

## 最小示意

场景：营销活动的上线与下线。规则、库存、页面全部准备好，最后一步才对用户可见；下线时先摘入口，等在途订单结束，再释放库存和资源。

下面是示意，没有编译过，类名和方法名都不是定稿。

```java
public enum Campaigns implements LifecycleKind { CAMPAIGN }

static final Lifecycle<CampaignDraft, CampaignId, CampaignCtx> CAMPAIGN_LIFECYCLE =
    Lifecycle.<CampaignDraft, CampaignId, CampaignCtx>builder(Campaigns.CAMPAIGN)
        .initialize(CampaignSteps::prepareRulesStockAndPages) // 可失败：规则、库存预占、页面
        .discard(CampaignSteps::releaseReservedStock)         // 发布前失败的唯一出口
        .publish(CampaignSteps::exposeToStorefront)           // 最后一步，不返回错误
        .unpublish(CampaignSteps::removeFromStorefront)       // 下线第一步：不再接新订单
        .release(CampaignSteps::freeStockAndResources)        // 在途订单全部结束后才调用
        .build();                                             // 缺任何一个回调，这里抛异常

// 上线：初始化、发布由框架按顺序串起来
campaigns.launch(CAMPAIGN_LIFECYCLE, draft, ctx);

// 下单：先尝试进入，进不来说明活动已在下线
try (Handle<CampaignId> h = campaigns.tryAcquire(campaignId)
        .orElseThrow(CampaignClosed::new)) {
    orderService.place(h.get(), order, ctx);                  // close() 即放掉引用
}

// 下线：摘入口、等引用归零、再释放，顺序由框架固定
campaigns.retire(campaignId, ctx);
```

活动进行中要临时改规则，例如调整折扣档位：先关闸、等在途订单走完、改规则、再开闸，那是 S16（见 [S16 规格卡](S16-gate-and-drain.md)），不在这段代码里。

- **框架规定死的**：初始化在前、发布在最后且不可失败；下线固定为撤销发布、等引用归零、释放；释放只会在最后一个句柄关闭之后调用一次。
- **业务自由填的**：五个回调里具体做什么（预占哪些库存、页面怎么上、资源怎么释放）；进不来时给用户什么提示；`CampaignCtx` 里放哪些数据。
- **build() 会拒绝的**：缺少 `discard`、`unpublish` 或 `release` 这类回调。另外两条由类型保证，不用等到 `build()`：发布回调的签名没有返回值，也不能抛受检异常；状态字不对外提供 setter，业务代码绕不过发布和撤销发布去直接改状态。

### S55：叫停一批正在发的代发

场景：批量代发跑到一半，运营发现名单有错。停下来，改完还没发的部分再接着发。名单改过算换了任务内容，旧的进度位置不沿用（S53 R17）：按改好的名单从头过一遍，已发的靠单据号认出来跳过。

同样是示意，没有编译过。

```java
public enum Jobs implements TaskKind { BULK_PAYOUT }

CooperativeTask<PayoutCtx> payout = CooperativeTask.<PayoutCtx>builder(Jobs.BULK_PAYOUT)
    .unit(ctx -> ctx.bank().pay(ctx.nextSlice(100)))        // 一个单元 100 笔，幂等键用单据号
    .checkpoint(ctx -> ctx.lastPaidOrderNo())               // 记单据号；绑法照 S53，打款是结果落稳后再记，带幂等键
    .deliveryLatency(Duration.ofSeconds(5))                 // 记号多久能被看见
    .readFailLimit(3)                                       // 连续读记号失败 3 次按请停
    .readTimeout(Duration.ofSeconds(2))                     // 单次读记号时限
    .maxCheckGap(Duration.ofSeconds(30))                    // 两次自查最长间隔
    .cleanup(ctx -> ctx.releaseReservation())               // 不被请停打断
    .windDownLimit(Duration.ofSeconds(10))
    .onTie(Tie.STOPPED_WINS)                                // 停和做完同时到认谁
    .stopWait(Duration.ofSeconds(60))                       // 至少 5 + 30 + 10
    .onStuck(ctx -> ctx.escalate(Alarm.STOP_STUCK))
    .build();                                               // 缺项、时限配不拢在此抛异常

StopReceipt r = payout.requestStop(runId, "名单有误", operator); // 只代表「请停」已受理
Outcome o = r.await();                                           // 已停、做完、失败、结果不明、中断待续，或超时带没停名单
payout.resume(runId, operator);                                  // 名单没改时：新一轮，从进度位置接。改过名单的从头过一遍
```

- **框架规定死的**：停止方只递记号并叫醒；看到记号后不开新单元；清理段照做；执行方退出后才写「已停」。
- **业务自由填的**：单元多大、进度记什么、清理做什么、各项时限和取法。
- **这段没写的**：停机预算和子动作取法，见 [S55 规格卡](S55-cooperative-stop.md)。

和 S16 合起来才是完整的停机：S16 拦住新来的，等在途的走完；S55 叫在途的提前收场，留下进度可续。缺省顺序是先关闸，紧接着发请停，再等。任务等得起做完、想先排空到点才请停的，要显式声明。时限怎么配、停机的账怎么算，见 [S55 规格卡](S55-cooperative-stop.md) 第 6 节。
