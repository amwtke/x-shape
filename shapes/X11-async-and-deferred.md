# X11 异步与延后：现在不做完，记下来，由固定的地方在固定的时机做

<!-- gen:head:begin -->
> **回答的问题**：有些事不能或不该当场做完（要等别人、要等事务提交、要攒一批）：怎样保证它最终恰好被做一次，结果有人收？
> **变体**：[S18 请求对象与完成回调](S18-request-completion.md)、[S19 边界兑现](S19-settle-at-boundary.md)、[S21 事件位与单消费者](S21-event-bits-single-consumer.md)
> **对应的设计模式**：命令（直接）；外观（部分）；观察者（相关）
> **也叫**：Future、Promise、回调、事件循环、事务提交后回调、发件箱（Outbox）、Actor 信箱、调谐循环（reconcile）、防抖、合并
<!-- gen:head:end -->

## 这个形是什么

<!-- gen:what:begin -->
把「现在不做完的事」变成看得见的东西：一个请求对象、一笔登记、一个标志。谁在什么时候把它做完是固定的，做完恰好通知一次。

**生活里的例子**

- 餐厅点单：单子递进厨房，做好叫号。
- 报销：平时攒票据，月底统一交。
- 值班日志：谁发现问题都记一笔，值班员统一处理。

**业务里的例子**

- 调第三方支付后等结果通知。
- 订单提交成功后再发短信、加积分。
- 数据变动后标脏，由后台任务统一同步。
- 导出任务：提交后凭任务号查结果。

**业务文档里出现这些说法，就该想到它**：「异步」「回调」「通知结果」「提交后再」「稍后处理」「合并」「攒一批」
<!-- gen:what:end -->

## 你早就见过它

<!-- gen:seen:begin -->
**Linux 内核里**：`bio` 与 URB 的完成回调、`task_work_add`、NAPI 收包。详见下面「Linux 内核里」一节。

**业界软件里最常见的几处**（每一行都对照官方文档或官方源码核对过）：

| 软件 | 在哪里 | 怎么对上的 | 变体 |
|---|---|---|---|
| [Spring](compare/spring.md) | `afterCommit()`、`@TransactionalEventListener` | 事务里只登记，等事务提交成功这个固定边界（默认 `AFTER_COMMIT`）再统一执行。 | S19 |
| [Kafka](compare/kafka.md) | `Producer.send(record, callback)` 返回 `Future<RecordMetadata>` | 记录是请求对象，完成时调回调，返回的 Future 供想同步等待的调用者使用。 | S18 |
| [Node.js 生态](compare/nodejs.md) | Node 核心 `process.nextTick()` | 回调进 next tick 队列，当前 JavaScript 栈跑完后、事件循环继续前清空。 | S19 |
| [Python 生态](compare/python.md) | Django `transaction.on_commit(func)` | 事务里只登记回调，事务成功提交之后才执行。 | S19 |
| [MySQL](compare/mysql.md) | binlog 组提交 `BINLOG_FLUSH_STAGE`、`SYNC_STAGE`、`COMMIT_STAGE` | 事务按阶段排队，由组提交 leader 带着整批依次推进 flush、sync、commit。 | S21 |
| [Spark](compare/spark.md) | transformation 与 action | 所有 transformation 都是惰性的，只记下变换，遇到 action 才真正计算。 | S19 |

<details>
<summary>全部 36 处对照：Spring 2、Redis 4、Kafka 5、MySQL 3、Node.js 5、Python 6、Spark 5、Elasticsearch 6（点开看）</summary>

写着「部分对应」的行，是只对上一部分，差在哪里写在同一格里。出处链接在各软件的对照页。

| 软件 | 在哪里 | 怎么对上的 | 变体 |
|---|---|---|---|
| [Spring](compare/spring.md) | `@Async` 返回 `CompletableFuture`、`DeferredResult` | 把一次请求包成对象交出去，对方做完后设置结果，成功或失败各通知一次。 | S18 |
| [Spring](compare/spring.md) | `afterCommit()`、`@TransactionalEventListener` | 事务里只登记，等事务提交成功这个固定边界（默认 `AFTER_COMMIT`）再统一执行。 | S19 |
| [Redis](compare/redis.md) | `RedisModule_BlockClient()`、`RedisModule_UnblockClient()` | 请求挂起成一个阻塞客户端对象，模块做完后调 `UnblockClient`，触发一次回复回调。 | S18 |
| [Redis](compare/redis.md) | `beforeSleep()` | 每轮事件循环进入等待之前，统一冲刷待写客户端、AOF 等这一轮攒下的事。 | S19 |
| [Redis](compare/redis.md) | `CLIENT_PENDING_WRITE`、`server.clients_pending_write` | 有回复要发时只置标志并挂入待写链表，已置位不重挂，由 `beforeSleep()` 统一写出。 | S21 |
| [Redis](compare/redis.md) | 主线程执行命令 | 部分对应：命令仍由一个线程串行执行，没有并发修改；文档说新版本也用线程做别的事。 | S21 |
| [Kafka](compare/kafka.md) | `Producer.send(record, callback)` 返回 `Future<RecordMetadata>` | 记录是请求对象，完成时调回调，返回的 Future 供想同步等待的调用者使用。 | S18 |
| [Kafka](compare/kafka.md) | `DelayedOperation`：`tryComplete()`、`forceComplete()`、`onComplete()` | 完不成的请求挂在 purgatory，条件满足或超时后完成，onComplete 只调用一次。 | S18 |
| [Kafka](compare/kafka.md) | 生产者的 `RecordAccumulator` 与 `Sender` | 业务线程把记录追加进批次并调用 sender.wakeup()，后台 Sender 线程成批发送。 | S21 |
| [Kafka](compare/kafka.md) | `QuorumController` 的 `KafkaEventQueue` | 部分对应：控制器事件进同一个队列，由单个事件线程处理大部分操作，免去复杂加锁。 | S21 |
| [Kafka](compare/kafka.md) | `ConsumerCoordinator.poll()` 里的 `maybeAutoCommitOffsetsAsync()` | 部分对应：自动提交不逐条做，到 poll() 这个固定点检查间隔，到期才统一异步提交。 | S19 |
| [MySQL](compare/mysql.md) | binlog 组提交 `BINLOG_FLUSH_STAGE`、`SYNC_STAGE`、`COMMIT_STAGE` | 事务按阶段排队，由组提交 leader 带着整批依次推进 flush、sync、commit。 | S21 |
| [MySQL](compare/mysql.md) | InnoDB page cleaner 线程、`innodb_page_cleaners` | 部分对应：修改过的脏页留在缓冲池，由专门的 page cleaner 线程统一刷盘。 | S21 |
| [MySQL](compare/mysql.md) | InnoDB change buffer | 二级索引页不在缓冲池时只缓存改动，等该页被读进缓冲池再合并。 | S19 |
| [Node.js 生态](compare/nodejs.md) | Node 核心 `fs.readFile(path, callback)`；libuv `uv_queue_work()` | 把活交给线程池，做完在事件循环线程里回调一次。 | S18 |
| [Node.js 生态](compare/nodejs.md) | Node 核心 `process.nextTick()` | 回调进 next tick 队列，当前 JavaScript 栈跑完后、事件循环继续前清空。 | S19 |
| [Node.js 生态](compare/nodejs.md) | libuv 事件循环 | 部分对应：回调都在循环所在的单个线程里依次触发。 | S21 |
| [Node.js 生态](compare/nodejs.md) | DataLoader `new DataLoader(batchFn)` | 同一个执行帧内的多次 `load(key)` 合并成一次批量加载。 | S21 |
| [Node.js 生态](compare/nodejs.md) | React 18 的自动批处理 | 把多次状态更新合并成一次重新渲染，Promise 和定时器里的更新也合并。 | S21 |
| [Python 生态](compare/python.md) | 标准库 `concurrent.futures` 的 `submit()` 与 `add_done_callback()` | `submit()` 返回 `Future`，任务被取消或结束时，登记的回调被调用。 | S18 |
| [Python 生态](compare/python.md) | Celery 的 `delay()` 与 `AsyncResult` | `delay()` 把任务消息发给 worker，调用方凭返回的 `AsyncResult` 去取结果。 | S18 |
| [Python 生态](compare/python.md) | Django `transaction.on_commit(func)` | 事务里只登记回调，事务成功提交之后才执行。 | S19 |
| [Python 生态](compare/python.md) | 标准库 asyncio 的 `loop.call_soon()` | 现在只登记，事件循环的下一轮迭代才调用，按登记顺序，每个恰好一次。 | S19 |
| [Python 生态](compare/python.md) | CPython 的信号处理（`signal` 模块） | 官方说法：C 层信号处理函数只置标志，让虚拟机稍后执行 Python 处理函数，且总在主线程。 | S21 |
| [Python 生态](compare/python.md) | 标准库 `logging.handlers.QueueHandler` 与 `QueueListener` | 部分对应：各线程只把日志记录放进队列，由单独的监听线程取出来交给 handler 处理。 | S21 |
| [Spark](compare/spark.md) | transformation 与 action | 所有 transformation 都是惰性的，只记下变换，遇到 action 才真正计算。 | S19 |
| [Spark](compare/spark.md) | 累加器 `AccumulatorV2` | 官方保证只对 action 里的更新成立：每个任务的更新只合并一次，重跑的任务不会重复加。 | S19 |
| [Spark](compare/spark.md) | `DAGSchedulerEventProcessLoop` | 调度事件都进同一个队列，由名为 dag-scheduler-event-loop 的一个线程依次处理。 | S21 |
| [Spark](compare/spark.md) | `ThreadSafeRpcEndpoint` | 同一个端点的一条消息处理完才处理下一条，内部字段不用加 volatile。 | S21 |
| [Spark](compare/spark.md) | `RpcEndpointRef.ask()`、`countAsync()`、`collectAsync()` | 请求交出去，返回 `Future` 或 `FutureAction` 句柄，调用方凭它等结果。 | S18 |
| [Elasticsearch](compare/elasticsearch.md) | `ActionListener<Response>`（`onResponse`、`onFailure`） | 异步接口都收一个监听器，做完以成功或失败二选一的方式回调。 | S18 |
| [Elasticsearch](compare/elasticsearch.md) | `PlainActionFuture`、`actionGet()` | 在异步监听器外面包一层，让调用方同步等结果。 | S18 |
| [Elasticsearch](compare/elasticsearch.md) | `wait_for_completion=false`（如 update by query） | 长操作先返回任务，之后凭任务查状态或取消。 | S18 |
| [Elasticsearch](compare/elasticsearch.md) | `index.refresh_interval`、`?refresh=wait_for` | 写入要等下一次 refresh 才可搜；wait_for 让请求等到那次 refresh 后再返回。 | S19 |
| [Elasticsearch](compare/elasticsearch.md) | `MasterService`（线程 `masterService#updateTask`） | 部分对应：状态更新任务按优先级排队，单个线程取出一批交给同一个 executor 处理。 | S21 |
| [Elasticsearch](compare/elasticsearch.md) | `BatchedRerouteService` | 多个 reroute 请求合并成一次执行，各请求的监听器一起收到结果。 | S21 |

</details>
<!-- gen:seen:end -->

## 用起来是什么样

### 框架管什么

- （S18）请求交出去之后，完成回调恰好调用一次。对方成功、失败、被取消、超时，都从同一个出口回调，业务代码收到的结论只有一个。
- （S18）提交被拒绝（回调没填、请求已经在途、目标已失效），就一定不会回调，提交方直接拿到错误。提交成功，就一定会有回调。
- （S18）要同步等结果的地方，由框架提供「提交并等待」：在请求上放一个一次性的等待信号，超时就先取消再返回。业务代码不自己写等待或轮询。
- （S19）「记一笔」只登记，不执行。框架在几个固定的边界点（比如订单事务提交成功之后、请求返回之前）循环处理登记的记录，直到清空，处理中新登记的也一并处理。事务回滚时，挂在「提交后」的记录整批丢弃。
- （S21）每个对象同一时刻只有一个处理者。各处只置标志并唤醒它，它一次取走全部标志，同一件事被报多次也只处理一次；停机时先拦新事件，再取消定时，最后排空。

### 你写什么

- （S18）一个请求定义，写在枚举常量上：怎么发起、结果回来后做什么、超时怎么收场、取消是同步等还是异步通知，一般十来行。
- （S18）完成回调，只写业务结论，例如把订单标记为已支付。回调里不做远程调用和长事务。
- （S19）每种要延后的事一条记录定义：载荷是什么、挂在哪个边界、处理函数、每轮最多处理多少。发生点只写一行「记一笔」。
- （S21）事件种类的枚举，每种声明是合并还是保序；一个重新读取真实状态的函数（比如重新加载订单）；每类事件一个处理函数；多类事件同时待处理时的先后次序。
- 业务代码里发起请求、登记记录、投递事件，各只有一行调用。

### 写错了谁来拦

| 写错的情况 | 谁来拦 | 内核里的做法 |
|---|---|---|
| 请求定义里漏了完成回调或超时策略 | 启动时校验 | 内核在每次提交时才查：`drivers/usb/core/urb.c:376` 的 `urb->complete` 为空就返回 `-EINVAL`，不会拖到完成时才发现 |
| 登记记录时挂到一个没声明过的边界 | 启动时校验 | 内核里没有「声明」这一步，待办种类是头文件里集中定义的封闭集合，`include/linux/irq-entry-common.h:30` 的 `EXIT_TO_USER_MODE_WORK` 掩码，新增一类要改它 |
| 完成回调里拿到了可阻塞的客户端对象 | 编译器 | 内核里靠运行时断言：`crypto/crypto_engine.c:55` 的 `lockdep_assert_in_softirq` 要求完成入口在软中断里；业务框架把可阻塞的客户端排除在回调的 Context 类型之外 |
| 请求还在途就再提交一次 | 运行时检查 | `drivers/usb/core/urb.c:379` 的 `WARN_ONCE` 告警并返回 `-EBUSY` |
| 子请求自己设了完成回调，绕开了汇总 | 运行时检查 | `block/bio.c:383` 的 `BUG_ON` 要求子请求的 `bi_end_io` 为空 |
| 处理通知时漏发、或在事务里就把通知发了出去 | 运行时检查 | `net/netfilter/nf_tables_api.c:10670` 的 `WARN_ON_ONCE` 要求发完后 `notify_list` 必须为空 |
| 生产者越过队列，直接改对象状态 | 只能靠评审 | 内核里也只靠约定，树里还有违例：`drivers/usb/typec/tcpm/tcpm.c:6686` 的 `tcpm_set_state` 在用户请求线程里被直接调用 |
| 「记一笔」的位置做了耗时操作 | 只能靠评审 | 内核里也只靠约定，`kernel/task_work.c:78` 的 `try_cmpxchg` 只做无锁入队，但没有对登记函数的静态检查 |

表里前三种「谁来拦」的行，落地成业务框架时应当做成 `build()` 时的检查或者测试。

## 变体：怎么选

<!-- gen:variants:begin -->
先回答这个问题：**谁在什么时候把事做完？**

| 图 | 变体 | 什么时候用它 | 它规定了什么 | 详细 |
|---|---|---|---|---|
| <img src="figures/S18-request-completion.svg" alt="S18 请求对象与完成回调" width="120"> | **S18 请求对象与完成回调** | 交给别人做，做完要有回音。 | 把一次请求包成一个对象交出去，对方做完后恰好回调一次，成功或失败都算。想同步等，就在外面包一层「提交并等待」。 | [规格卡](S18-request-completion.md) · [源码走读](examples/S18-request-completion.md) |
| <img src="figures/S19-settle-at-boundary.svg" alt="S19 边界兑现" width="120"> | **S19 边界兑现** | 自己稍后做，等流程走到一个固定的安全点。 | 当下不方便做的事只记一笔，等流程走到一个固定的安全点（事务提交后、请求返回前），由框架统一去做。 | [规格卡](S19-settle-at-boundary.md) · [源码走读](examples/S19-settle-at-boundary.md) |
| <img src="figures/S21-event-bits-single-consumer.svg" alt="S21 事件位与单消费者" width="120"> | **S21 事件位与单消费者** | 交给一个专门的工人串行做，重复的自动合并。 | 各处发现有事要处理时，只在一个公共的标志上置位并叫醒工人；唯一的工人一次取走全部标志挨个处理，同一件事被报多次也只处理一次。 | [规格卡](S21-event-bits-single-consumer.md) · [源码走读](examples/S21-event-bits-single-consumer.md) |
<!-- gen:variants:end -->

## Linux 内核里

这个形在内核里到处都是：光 `usb_submit_urb(` 就出现在 250 个 `.c` 文件里（S18 卡复跑核对过），`task_work_add(` 出现在 30 个 `.c` 文件，网络驱动里 `netif_napi_add` 出现在 241 个文件（S19 卡重新统计）。

| 变体 | 内核里的哪一块 | 框架是谁 | 接进来的各家要写什么 |
|---|---|---|---|
| S18 | USB 设备请求 | USB 核心的提交入口，提交时先检查回调是否为空（`drivers/usb/core/urb.c:376` 的 `urb->complete`），完成时统一经 `drivers/usb/core/hcd.c:1630` 的 `__usb_hcd_giveback_urb` 回调 | 各个 USB 驱动填好请求里的 `complete` 回调和 `context` |
| S18 | USB 的同步外观 | `drivers/usb/core/message.c:51` 的 `usb_start_wait_urb`，是 `static` 函数，对外只给 `usb_control_msg` 一类的函数 | 驱动直接调同步函数，不自己写等待 |
| S18 | 块层的 bio 拆分 | `block/bio.c:381` 的 `bio_chain`，把子请求挂到父请求，全部完成才回调父请求 | 文件系统和驱动只管提交子请求，不给子请求设回调 |
| S19 | 通用入口与 task_work | `kernel/task_work.c:59` 的 `task_work_add` 只登记，返回用户态之前由框架循环执行 | 各子系统嵌一个回调节点，写一个处理函数 |
| S19 | 网络收包 | `net/core/dev.c:7890` 的 `net_rx_action` 按个数和时间预算轮流调用各网卡 | 网卡驱动写自己的 `poll` 函数，每轮最多处理预算内的包 |
| S19 | 防火墙规则事务 | `net/netfilter/nf_tables_api.c:11082` 的 `nft_commit_notify` 在提交末尾统一发通知，之前只入列 | 各处改规则时只调 `nft_notify_enqueue` 入列，不直接发 |
| S21 | USB 集线器 | `drivers/usb/core/hub.c:773` 的 `hub_irq` 只写位图再唤醒，一个集线器一个工作项处理全部端口事件 | 不用另写，端口变化会被置位，由统一的事件函数处理 |
| S21 | PCI 热插拔 | `drivers/pci/hotplug/pciehp_hpc.c:747` 的 `atomic_xchg` 一次取走全部 `pending_events` | 硬件中断和用户请求都只往同一个位图置位 |

每个变体各有一页源码走读，见上面「变体：怎么选」表格的最后一列。

## 对应的设计模式

<!-- gen:gof:begin -->
| 模式 | 关系 | 说明 | 业界软件里的例证 |
|---|---|---|---|
| 命令 Command | 直接 | S18 把请求变成对象，可以排队、可以稍后执行。 | [Kafka](compare/kafka.md)：`Producer.send(record, callback)` 返回 `Future<RecordMetadata>`<br>[Python](compare/python.md)：Celery 的 `delay()` 与 `AsyncResult` |
| 观察者 Observer | 相关 | 完成回调是「只通知一个人、只通知一次」的观察者。 |  |
| 外观 Facade | 部分 | 「提交并等待」的同步包装是一层外观，里面仍是请求对象加完成回调。 | [Elasticsearch](compare/elasticsearch.md)：`PlainActionFuture`、`actionGet()` |

23 个模式的完整对照见 [compare/design-patterns.md](compare/design-patterns.md)，例证的出处在各软件的对照页里。
<!-- gen:gof:end -->

## 别用错

<!-- gen:confuse:begin -->
- 和 X12 的事件通知（S20）：通知是广播给不认识的人；请求回调是我发出去的请求要有回音。
- S19 和 S21：S19 是同一条流程自己到边界点时做；S21 是另有一个专门的工人做。
<!-- gen:confuse:end -->

## 最小示意

场景：发起支付并等结果。一次支付请求包成请求对象交给支付网关，网关做完后恰好回调一次，成功、失败、超时都算；需要同步等的地方在外面包一层「提交并等待」。

下面是示意，没有编译过，类名和方法名都不是定稿。

```java
enum Kinds { PAY_GATEWAY }
enum Keys  { ORDER_NO }

RequestKind<PayReq, PayResult> PAY =
    RequestKind.<PayReq, PayResult>builder(Kinds.PAY_GATEWAY)
        // 发起：只许把请求交给网关，不在这里等结果
        .submit((ctx, req) -> gateway.send(req, ctx.completionToken()))
        // 完成回调：成功、失败、超时都走这里，只写业务结论
        .onComplete((ctx, res) -> orders.markPaid(ctx.get(Keys.ORDER_NO), res))
        .timeout(Duration.ofSeconds(30), OnTimeout.COMPLETE_AS_UNKNOWN) // 超时算「未知」
        .cancelMode(CancelMode.ASYNC_NOTIFY)   // 取消后结果仍经回调送达
        .build();                              // 缺回调、缺超时在这里抛出

// 异步用法：提交失败抛异常，且回调一次都不会来
RequestHandle<PayResult> h = engine.submit(PAY, payReq, ctx);

// 同步用法：框架提供的外观，业务代码不自己写等待
PayResult r = engine.await(h, Duration.ofSeconds(5));
```

- **框架规定死的**：回调在成功、失败、取消、超时各条路径上恰好调用一次，并且只有一个完成入口，迟到或重复的网关回调会被丢弃；提交被拒就不回调；同步等待只能走 `engine.await`。
- **业务自由填的**：怎么把请求发给网关、结果回来后改哪张订单、超时多久、超时怎么收场、取消是否还要回音。这些都落在 `Kinds`、`Keys` 两个枚举和上面的一份定义里。
- **build() 会拒绝的**：没有完成回调；没有超时策略，或取消方式与超时策略没有成对声明。

另外两个变体各用一句话带过，写法都是同一种定义加一行调用：

- 订单事务提交成功之后才发短信、加积分，是 S19：业务代码在事务里只调一行 `ctx.settle().record(Debt.PAID_NOTICE, payload)`，记录挂在 `Boundary.AFTER_COMMIT` 上，框架在提交成功之后统一处理；事务回滚，这些记录整批丢弃。
- 库存在多处变动，只标脏、由唯一的同步任务合并推送，是 S21：各处调用 `STOCK_LOOP.post(StockEvents.DIRTY, skuId)`，同一个商品标脏多次只算一次；唯一的消费者每轮先重新读取真实库存，再推送。

示意代码来自 S18 卡第 5 节的落地草图，改成了支付场景，去掉了拆单的部分。
