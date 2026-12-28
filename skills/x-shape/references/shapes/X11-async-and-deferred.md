<!-- 由 tools/build_skill.py 从 shapes/X11-async-and-deferred.md 生成，不要手改。原文：https://github.com/amwtke/x-shape/blob/master/shapes/X11-async-and-deferred.md -->

# X11 异步与延后：现在不做完，记下来，由固定的地方在固定的时机做

<!-- gen:head:begin -->
> **回答的问题**：有些事不能或不该当场做完（要等别人、要等事务提交、要攒一批）：怎样保证它最终恰好被做一次，结果有人收？
> **变体**：[S18 请求对象与完成回调](S18-request-completion.md)、[S19 边界兑现](S19-settle-at-boundary.md)、[S21 事件位与单消费者](S21-event-bits-single-consumer.md)、[S57 按时刻表触发](S57-schedule-trigger.md)
> **对应的设计模式**：命令（直接）；外观（部分）；观察者（相关）
> **也叫**：Future、Promise、回调、事件循环、事务提交后回调、发件箱（Outbox）、Actor 信箱、调谐循环的触发那一半（比较和补差见 X15 的 S35）、防抖、合并、定时任务（cron）、调度器
<!-- gen:head:end -->

## 这个构形是什么

<!-- gen:what:begin -->
把「现在不做完的事」变成看得见的东西：一个请求对象、一笔登记、一个标志。谁在什么时候把它做完是固定的，做完恰好通知一次。没人请求、只因为时间到了就做的事（定时任务）也归这里：谁来触发、错过了怎么办、上一次没跑完怎么办，都事先定好。

**生活里的例子**

- 餐厅点单：单子递进厨房，做好叫号。
- 报销：平时攒票据，月底统一交。
- 值班日志：谁发现问题都记一笔，值班员统一处理。

**业务里的例子**

- 调第三方支付后等结果通知。
- 订单提交成功后再发短信、加积分。
- 数据变动后标脏，由后台任务统一同步。
- 导出任务：提交后凭任务号查结果。
- 每天凌晨跑日终对账；每月 1 号出账单。

**业务文档里出现这些说法，就该想到它**：「异步」「回调」「通知结果」「提交后再」「稍后处理」「合并」「攒一批」「定时任务」「每天凌晨」「到点执行」
<!-- gen:what:end -->

> **机器能检查的描述**：[formal/X11-async-and-deferred.md](https://github.com/amwtke/x-shape/blob/master/formal/X11-async-and-deferred.md)。这个构形的规则在那里写成了检查器能跑的形式，和编程语言无关；落地时要定哪几件事、每种选择会有什么后果，也在那一页。

## 来历

这个构形是从 Linux 内核的几处「事情不当场做完」的地方总结出来的：USB 核心（管所有 USB 设备请求的那一层）、块层（管磁盘读写请求的那一层）、通用入口加 `task_work`（线程从内核返回用户态之前的统一收尾点）、nf_tables（内核防火墙的规则引擎）、USB 集线器和 PCI 热插拔（设备插拔事件的处理）。第四个变体 S57 按时刻表触发只有一部分取自内核（时间系统调用、CPU 调度带宽、RTC 定时队列），落盘、认领和多机来自 Quartz、XXL-JOB、Temporal、Docker。没有来自作者仓库的。

| 取自哪个系统 | 它在那里解决什么问题 | 总结成了哪个变体 |
|---|---|---|
| USB 核心 `drivers/usb/core/urb.c:376` | 驱动把请求交给 USB 设备后就走开，设备做完，不管成功还是出错，都要恰好通知驱动一次 | S18 请求对象与完成回调 |
| 块层 `block/bio.c:381` | 一次磁盘读写被拆成很多小请求，要等全部完成，才算大请求完成 | S18 请求对象与完成回调 |
| 通用入口与 task_work `kernel/task_work.c:59` | 有些事在当前位置做不了，只能记一笔，等线程返回用户态前统一做 | S19 边界兑现 |
| nf_tables 防火墙规则事务 `net/netfilter/nf_tables_api.c:11082` | 改规则的过程中产生的通知，要等整个事务提交成功才能发出去 | S19 边界兑现 |
| USB 集线器 `drivers/usb/core/hub.c:773` | 一个集线器上的多个端口随时有变化，要交给唯一的处理者，同一个端口报多次也只处理一次 | S21 事件位与单消费者 |
| PCI 热插拔 `drivers/pci/hotplug/pciehp_hpc.c:747` | 硬件中断和用户请求都会报事件，要由一个处理者一次取走、串行处理 | S21 事件位与单消费者 |
| POSIX 周期定时器 `kernel/time/posix-timers.c:295` | 进程要按周期收通知，取走得晚了要知道漏了几拍，改过时间的旧通知不能再送到 | S57 按时刻表触发 |
| RTC 定时队列 `drivers/rtc/interface.c:928` | 一个硬件闹钟要管多个到点项，带周期的做完排下一次 | S57 按时刻表触发 |

四个变体回答的是同一个大问题，只是「谁在什么时候做」不同。前三个是有人交代了一件事；S57 是没人请求，到点就做，做完还有下一次。能确定它是反复出现的构形，是因为 S18 在 8 个以上独立子系统里出现，S19 在 6 个以上，S21 在 3 个独立子系统里以同样的形式出现（USB 集线器、Type-C 的 TCPM、PCI 热插拔）。S57 的内核证据薄得多：周期推进往严了数只有 2 到 3 家，内核撑得住的主要是跳拍计数和旧的作废，置信度低。逐个变体的细节见下面「Linux 内核里」一节。

## 使用场景

需求里出现「做完要有回音」「等流程走到某一步再做」「每天、每隔多久做一次」「同一个对象的事件要排队处理」，就该想到它。

- **第三方支付结果（S18）**。需求里写「调用支付渠道，结果稍后通过回调通知我们，成功、失败、超时都要有明确结论」。不用它时，发起处一段代码、回调接口一段、定时补偿一段，同一笔订单可能被标记两次，超时后迟到的回调还会把状态改回去。用了之后，框架规定回调在成功、失败、取消、超时各条路径上恰好一次，迟到和重复的不再进回调；超时记「未知」的，接着查单拿结论；业务只写发起和「标记已支付」那几行。以后接一个新渠道，只加一个请求定义。Spring 里的 `@Async` 返回 `CompletableFuture`、`DeferredResult` 就是这个做法。
- **导出与批量任务（S18）**。需求里写「提交导出后返回任务号，用户凭任务号查进度，也可以取消」。不用它时，每种导出自己存状态、自己轮询，取消之后到底还会不会收到结果，各写各的。用了之后，框架定下「提交即返回、任务号即请求对象、结果只从一个出口回来」，同步等待也由框架提供；业务只写怎么做和做完做什么。以后加一种报表导出，加一个请求定义。
- **拆单与合单（S18）**。需求里写「订单拆成多个子单发给不同仓库，全部子单完成主单才算完成，任一子单失败主单记为失败」。不用它时，要自己在每个子单回调里数「还剩几个」，并发时容易算错。用了之后，框架在父请求上持有剩余数，减到零才回调父请求，第一个错误记到父请求上；业务只写怎么拆、单个子单怎么处理、结果怎么合。切出来的每一份有稳定的名字，清单第一次算好就落库，重跑照清单只补没成的；不是「全部到齐才算」的（凑够几份、先到算数），凑够以后剩下的怎么办要写明。以后换拆单规则，只改拆分那一处。
- **事务提交后再通知（S19）**。需求里写「订单提交成功后再发短信、加积分，事务回滚时一条都不能发」。不用它时，在事务里就直接调短信接口，回滚了短信已经发出去。用了之后，业务在事务里只记一笔，框架定死挂在「提交成功之后」这个边界上统一处理，回滚就整批丢弃。以后加一种提交后的动作，加一条记录定义。Spring 里的 `afterCommit()`、`@TransactionalEventListener` 就是这个做法。
- **请求结束统一写审计（S19）**。需求里写「每个请求结束时写一条审计，里面包含这次请求改过的所有东西」。不用它时，每个改数据的地方各自落一条审计，条数不一、漏记、重复。用了之后，各处只往本次请求上记一笔，框架在请求返回之前的固定点循环处理，处理完本轮没试过的记录为止，失败的和超预算的由框架接着做。以后多一类要审计的操作，只在发生点多记一笔。
- **库存标脏后统一同步（S21）**。需求里写「库存在下单、退单、盘点多处变动，要同步给各个渠道，同一个商品短时间改多次，推一次就行」。不用它时，每处变动都直接调同步，并发推送导致渠道上看到旧数据覆盖新数据。用了之后，各处只标脏并唤醒，唯一的同步任务一次取走全部标志，重新读取真实库存再推送。以后多一个触发来源，只多一处标脏调用。
- **同一订单的支付回调、退款与超时取消（S21）**。需求里写「同一个订单的支付成功、退款、15 分钟未支付取消必须按顺序处理，支付成功通知可能收到好几次」。不用它时，各入口各自加锁改订单状态，锁一多就死锁，重复通知又各处理一遍。用了之后，各入口只登记事件，每个订单同一时刻只有一个处理者，重复的合并，处理前先重新读订单。以后加一种事件，加一个事件种类和一个处理函数。
- **设备上报与下线（S21、S18）**。需求里写「设备的在线、离线、告警可能同时上报，下发配置后要等设备应答；设备下线时，先不收新事件，把已收到的处理完」。不用它时，上报线程和下发线程同时改设备状态，下线时丢事件。用了之后，每个设备一个串行的处理者，下发配置是一个请求对象，应答只从一个出口回来；停机顺序固定。以后接一种新设备，写它的事件处理函数。
- **日终对账（S57）**。需求里写「每天凌晨 1 点对账，停机漏掉的日子要补上，部署了三台只能一台跑」。不用它时，每台机器挂同一个定时注解，到点跑三遍；停机那天没人知道漏了；用当前时间算账期，补跑时对错日子。用了之后，框架记住下一次时刻，到点认领、再核、推进、派发，错过、重叠、推进次序、运行键由任务事先写明；业务只写对账本身，日期从计划时刻取。以后加一个定时任务，加一份定义。
- **定时刷新与改时间（S57）**。需求里写「每 10 分钟刷新汇率，漏掉的不用补；运营改了执行时间，原来那个点不能再跑」。不用它时，各写各的 `sleep` 循环，上一轮没完又开一轮，改时间后旧的那次照样跑。用了之后，声明错过只做一次、撞上上一次就跳过；改期时版本号加一，到点前再核一次，旧的丢掉。

**不适合的场景**

- 事件要通知给事先登记的、彼此不认识的多个模块，用 X12 的事件通知（S20），不要用本构形。
- 事件之间没有顺序和互斥要求的独立任务，用普通任务队列就够了，不需要 S21。
- 多步操作失败要逆序撤销，用 X05 的步骤与撤销（S08）；只是把活丢给线程池、没有「等到某个边界」的要求，用 S18，不用 S19。
- 一次性到点、办完就撤的（30 分钟未支付关单），用 X16 的请求期限（S36），不是 S57。S36 到点说明事情没办成；S57 到点是正常路径，做完还有下一次。S57 里单次运行的时限仍用 S36。

## 你早就见过它

<!-- gen:seen:begin -->
**Linux 内核里**：`bio` 与 URB 的完成回调、`task_work_add`、NAPI 收包。详见下面「Linux 内核里」一节。

**业界软件里最常见的几处**（每一行都对照官方文档或官方源码核对过）：

| 软件 | 在哪里 | 怎么对上的 | 变体 |
|---|---|---|---|
| [Spring](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spring.md) | `afterCommit()`、`@TransactionalEventListener` | 事务里只登记，等事务提交成功这个固定边界（默认 `AFTER_COMMIT`）再统一执行。 | S19 |
| [Kafka](https://github.com/amwtke/x-shape/blob/master/shapes/compare/kafka.md) | `Producer.send(record, callback)` 返回 `Future<RecordMetadata>` | 记录是请求对象，完成时调回调，返回的 Future 供想同步等待的调用者使用。 | S18 |
| [Node.js 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/nodejs.md) | Node 核心 `process.nextTick()` | 回调进 next tick 队列，当前 JavaScript 栈跑完后、事件循环继续前清空。 | S19 |
| [Python 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/python.md) | Django `transaction.on_commit(func)` | 事务里只登记回调，事务成功提交之后才执行。 | S19 |
| [MySQL](https://github.com/amwtke/x-shape/blob/master/shapes/compare/mysql.md) | binlog 组提交 `BINLOG_FLUSH_STAGE`、`SYNC_STAGE`、`COMMIT_STAGE` | 事务按阶段排队，由组提交 leader 带着整批依次推进 flush、sync、commit。 | S21 |
| [Spark](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spark.md) | transformation 与 action | 所有 transformation 都是惰性的，只记下变换，遇到 action 才真正计算。 | S19 |

<details>
<summary>全部 48 处对照：Spring 3、Spring Boot 1、Redis 4、Kafka 6、MySQL 4、Node.js 7、Python 8、Spark 7、Elasticsearch 8（点开看）</summary>

写着「部分对应」的行，是只对上一部分，差在哪里写在同一格里。出处链接在各软件的对照页。

| 软件 | 在哪里 | 怎么对上的 | 变体 |
|---|---|---|---|
| [Spring](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spring.md) | `@Async` 返回 `CompletableFuture`、`DeferredResult` | 把一次请求包成对象交出去，对方做完后设置结果，成功或失败各通知一次。 | S18 |
| [Spring](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spring.md) | `afterCommit()`、`@TransactionalEventListener` | 事务里只登记，等事务提交成功这个固定边界（默认 `AFTER_COMMIT`）再统一执行。 | S19 |
| [Spring](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spring.md) | `@Scheduled`、`CronTrigger` | 部分对应：时刻表只在本进程里，停机漏掉的不会自己补，多机各跑各的。到点由 `TaskScheduler` 调方法。cron 在上一次跑完后才算下一个时刻：线程池调度器上同一个任务不叠跑，跑过头的点跳过不补。`fixedDelay` 从上次结束起算；线程池调度器上的 `fixedRate` 跑超时就晚开、不并发，欠下的拍子接着连跑。`SimpleAsyncTaskScheduler` 每次另起线程、不跟踪做没做完，cron 和 `fixedRate` 可能叠跑。 | S57 |
| [Spring Boot](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spring-boot.md) | `spring.quartz.*`、`JobDetail` 与 `Trigger` bean | 部分对应：Boot 把这些 bean 登记进自动配置的 Quartz 调度器，到点执行；缺省存内存，`job-store-type=jdbc` 落库。库里已有的缺省不覆盖，改了时刻要开 `overwrite-existing-jobs`。错过了怎么办、多机谁跑是 Quartz 的事，不在 Boot。 | S57 |
| [Redis](https://github.com/amwtke/x-shape/blob/master/shapes/compare/redis.md) | `RedisModule_BlockClient()`、`RedisModule_UnblockClient()` | 请求挂起成一个阻塞客户端对象，模块做完后调 `UnblockClient`，触发一次回复回调。 | S18 |
| [Redis](https://github.com/amwtke/x-shape/blob/master/shapes/compare/redis.md) | `beforeSleep()` | 每轮事件循环进入等待之前，统一冲刷待写客户端、AOF 等这一轮攒下的事。 | S19 |
| [Redis](https://github.com/amwtke/x-shape/blob/master/shapes/compare/redis.md) | `CLIENT_PENDING_WRITE`、`server.clients_pending_write` | 有回复要发时只置标志并挂入待写链表，已置位不重挂，由 `beforeSleep()` 统一写出。 | S21 |
| [Redis](https://github.com/amwtke/x-shape/blob/master/shapes/compare/redis.md) | 主线程执行命令 | 部分对应：命令仍由一个线程串行执行，没有并发修改；文档说新版本也用线程做别的事。 | S21 |
| [Kafka](https://github.com/amwtke/x-shape/blob/master/shapes/compare/kafka.md) | `Producer.send(record, callback)` 返回 `Future<RecordMetadata>` | 记录是请求对象，完成时调回调，返回的 Future 供想同步等待的调用者使用。 | S18 |
| [Kafka](https://github.com/amwtke/x-shape/blob/master/shapes/compare/kafka.md) | `DelayedOperation`：`tryComplete()`、`forceComplete()`、`onComplete()` | 完不成的请求挂在 purgatory，条件满足或超时后完成，onComplete 只调用一次。 | S18 |
| [Kafka](https://github.com/amwtke/x-shape/blob/master/shapes/compare/kafka.md) | 生产者的 `RecordAccumulator` 与 `Sender` | 业务线程把记录追加进批次并调用 sender.wakeup()，后台 Sender 线程成批发送。 | S21 |
| [Kafka](https://github.com/amwtke/x-shape/blob/master/shapes/compare/kafka.md) | `QuorumController` 的 `KafkaEventQueue` | 部分对应：控制器事件进同一个队列，由单个事件线程处理大部分操作，免去复杂加锁。 | S21 |
| [Kafka](https://github.com/amwtke/x-shape/blob/master/shapes/compare/kafka.md) | `ConsumerCoordinator.poll()` 里的 `maybeAutoCommitOffsetsAsync()` | 部分对应：自动提交不逐条做，到 poll() 这个固定点检查间隔，到期才统一异步提交。 | S19 |
| [Kafka](https://github.com/amwtke/x-shape/blob/master/shapes/compare/kafka.md) | Streams 的 `ProcessorContext.schedule(interval, PunctuationType.WALL_CLOCK_TIME, punctuator)` | 部分对应：没有请求进来，按墙钟间隔反复回调；错过的点直接跳过，不逐个补。缺落下来的时刻表，也不认 cron。 | S57 |
| [MySQL](https://github.com/amwtke/x-shape/blob/master/shapes/compare/mysql.md) | binlog 组提交 `BINLOG_FLUSH_STAGE`、`SYNC_STAGE`、`COMMIT_STAGE` | 事务按阶段排队，由组提交 leader 带着整批依次推进 flush、sync、commit。 | S21 |
| [MySQL](https://github.com/amwtke/x-shape/blob/master/shapes/compare/mysql.md) | InnoDB page cleaner 线程、`innodb_page_cleaners` | 部分对应：修改过的脏页留在缓冲池，由专门的 page cleaner 线程统一刷盘。 | S21 |
| [MySQL](https://github.com/amwtke/x-shape/blob/master/shapes/compare/mysql.md) | InnoDB change buffer | 二级索引页不在缓冲池时只缓存改动，等该页被读进缓冲池再合并。 | S19 |
| [MySQL](https://github.com/amwtke/x-shape/blob/master/shapes/compare/mysql.md) | 事件调度器：`CREATE EVENT … ON SCHEDULE EVERY`、`event_scheduler` | 到点由调度线程起一个工作线程执行，不用谁请求，派发时就算好下一次；下一次总是取现在之后的时刻，停机漏掉的不逐次补。部分对应：上一次没跑完照样再起一个，要自己用 `GET_LOCK()` 之类挡住。 | S57 |
| [Node.js 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/nodejs.md) | Node 核心 `fs.readFile(path, callback)`；libuv `uv_queue_work()` | 把活交给线程池，做完在事件循环线程里回调一次。 | S18 |
| [Node.js 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/nodejs.md) | Node 核心 `process.nextTick()` | 回调进 next tick 队列，当前 JavaScript 栈跑完后、事件循环继续前清空。 | S19 |
| [Node.js 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/nodejs.md) | libuv 事件循环 | 部分对应：回调都在循环所在的单个线程里依次触发。 | S21 |
| [Node.js 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/nodejs.md) | DataLoader `new DataLoader(batchFn)` | 同一个执行帧内的多次 `load(key)` 合并成一次批量加载。 | S21 |
| [Node.js 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/nodejs.md) | React 18 的自动批处理 | 把多次状态更新合并成一次重新渲染，Promise 和定时器里的更新也合并。 | S21 |
| [Node.js 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/nodejs.md) | BullMQ 的 Job Scheduler：`queue.upsertJobScheduler()` | 按间隔或 cron 表达式不断产出任务，同一编号再登记只是更新；上一个开始处理才排下一个，忙不过来时次数变少。部分对应：文档没说停机漏掉的补不补，也没说怎么挡两次同时在跑。 | S57 |
| [Node.js 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/nodejs.md) | `node-cron` 的 `noOverlap` | 按 cron 表达式到点执行；开了 `noOverlap`，上一次没跑完时这一次跳过。部分对应：缺省不开；进程忙而错过的时间点只发 `execution:missed` 事件，不补；状态不落库。 | S57 |
| [Python 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/python.md) | 标准库 `concurrent.futures` 的 `submit()` 与 `add_done_callback()` | `submit()` 返回 `Future`，任务被取消或结束时，登记的回调被调用。 | S18 |
| [Python 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/python.md) | Celery 的 `delay()` 与 `AsyncResult` | `delay()` 把任务消息发给 worker，调用方凭返回的 `AsyncResult` 去取结果。 | S18 |
| [Python 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/python.md) | Django `transaction.on_commit(func)` | 事务里只登记回调，事务成功提交之后才执行。 | S19 |
| [Python 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/python.md) | 标准库 asyncio 的 `loop.call_soon()` | 现在只登记，事件循环的下一轮迭代才调用，按登记顺序，每个恰好一次。 | S19 |
| [Python 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/python.md) | CPython 的信号处理（`signal` 模块） | 官方说法：C 层信号处理函数只置标志，让虚拟机稍后执行 Python 处理函数，且总在主线程。 | S21 |
| [Python 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/python.md) | 标准库 `logging.handlers.QueueHandler` 与 `QueueListener` | 部分对应：各线程只把日志记录放进队列，由单独的监听线程取出来交给 handler 处理。 | S21 |
| [Python 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/python.md) | Celery beat（`beat_schedule`、`beat_cron_starting_deadline`） | 按间隔或 crontab 到点发任务，上次运行时间存在本地文件里；漏掉的 cron 缺省起来后立即补一次，设了期限就只在期限内补。部分对应：不挡重叠，要任务自己上锁；beat 只能起一个。 | S57 |
| [Python 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/python.md) | APScheduler 的 `misfire_grace_time`、`coalesce`、`max_instances` | 按触发器到点执行；错过的在宽限时间内才补（缺省 1 秒），`coalesce`（缺省开）把攒下的几次并成一次；同一任务缺省只许一个在跑，撞上的这次跳过。 | S57 |
| [Spark](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spark.md) | transformation 与 action | 所有 transformation 都是惰性的，只记下变换，遇到 action 才真正计算。 | S19 |
| [Spark](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spark.md) | 累加器 `AccumulatorV2` | 官方保证只对 action 里的更新成立：每个任务的更新只合并一次，重跑的任务不会重复加。 | S19 |
| [Spark](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spark.md) | `DAGSchedulerEventProcessLoop` | 调度事件都进同一个队列，由名为 dag-scheduler-event-loop 的一个线程依次处理。 | S21 |
| [Spark](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spark.md) | `ThreadSafeRpcEndpoint` | 同一个端点的一条消息处理完才处理下一条，内部字段不用加 volatile。 | S21 |
| [Spark](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spark.md) | `RpcEndpointRef.ask()`、`countAsync()`、`collectAsync()` | 请求交出去，返回 `Future` 或 `FutureAction` 句柄，调用方凭它等结果。 | S18 |
| [Spark](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spark.md) | Structured Streaming 的 `Trigger.ProcessingTime`、`ProcessingTimeExecutor` | 没人请求，按固定间隔起一个微批；上一批超时，错过的点不逐个补，做完立刻接下一批，同一查询不会两批重叠；没有新数据就不起批。部分对应：触发时刻不落盘，不认 cron。 | S57 |
| [Spark](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spark.md) | Spark Streaming（DStream）的 `JobGenerator`：`RecurringTimer` 与 `restart()` | 定时器按批间隔生成作业，没人请求；开了检查点、从检查点重启时，把停机期间错过的批次时刻和没做完的时刻一起补排。 | S57 |
| [Elasticsearch](https://github.com/amwtke/x-shape/blob/master/shapes/compare/elasticsearch.md) | `ActionListener<Response>`（`onResponse`、`onFailure`） | 异步接口都收一个监听器，做完以成功或失败二选一的方式回调。 | S18 |
| [Elasticsearch](https://github.com/amwtke/x-shape/blob/master/shapes/compare/elasticsearch.md) | `PlainActionFuture`、`actionGet()` | 在异步监听器外面包一层，让调用方同步等结果。 | S18 |
| [Elasticsearch](https://github.com/amwtke/x-shape/blob/master/shapes/compare/elasticsearch.md) | `wait_for_completion=false`（如 update by query） | 长操作先返回任务，之后凭任务查状态或取消。 | S18 |
| [Elasticsearch](https://github.com/amwtke/x-shape/blob/master/shapes/compare/elasticsearch.md) | `index.refresh_interval`、`?refresh=wait_for` | 写入要等下一次 refresh 才可搜；wait_for 让请求等到那次 refresh 后再返回。 | S19 |
| [Elasticsearch](https://github.com/amwtke/x-shape/blob/master/shapes/compare/elasticsearch.md) | `MasterService`（线程 `masterService#updateTask`） | 部分对应：状态更新任务按优先级排队，单个线程取出一批交给同一个 executor 处理。 | S21 |
| [Elasticsearch](https://github.com/amwtke/x-shape/blob/master/shapes/compare/elasticsearch.md) | `BatchedRerouteService` | 多个 reroute 请求合并成一次执行，各请求的监听器一起收到结果。 | S21 |
| [Elasticsearch](https://github.com/amwtke/x-shape/blob/master/shapes/compare/elasticsearch.md) | SLM 的 `schedule`：`SnapshotLifecycleService` 与 `SchedulerEngine` | 按策略里的时刻表自动打快照，不靠请求；只有当选的主节点排任务，换主后新主重新排，改了策略就撤旧任务排新任务。部分对应：下次时刻只记在内存里，从当前时间往后算，错过的不补。 | S57 |
| [Elasticsearch](https://github.com/amwtke/x-shape/blob/master/shapes/compare/elasticsearch.md) | Watcher 的 `trigger.schedule`：`TickerScheduleTriggerEngine` | 到点就执行 watch。重启后 interval 型从上次检查时间起算，过了点的补一次；其它类型从当前时间起算，不补。同一个 watch 还在执行时这次不跑，记 `NOT_EXECUTED_ALREADY_QUEUED`。 | S57 |

</details>
<!-- gen:seen:end -->

## 用起来是什么样

### 框架管什么

- （S18）请求交出去之后，完成回调恰好调用一次。对方成功、失败、被取消、超时，都从同一个出口回调，业务代码收到的结论只有一个。超时记「未知」的不算结论，结论由接着的查单请求给。
- （S18）提交被拒绝（回调没填、请求已经在途、目标已失效），就一定不会回调，提交方直接拿到错误。提交成功，就一定会有回调。
- （S18）拆成几份的：父请求只收口一次，凑够、凑不够、超时走同一个出口；收口以后才到的子结果只落记录，不再碰父请求。重跑时在途和结果不明的那几份先查单，查明没做成才补发。
- （S18）要同步等结果的地方，由框架提供「提交并等待」：在请求上放一个一次性的等待信号。等待时限比请求超时短时，到点只返回「仍在途」，不取消请求。业务代码不自己写等待或轮询。
- （S19）「记一笔」只登记，不执行。框架在几个固定的边界点（比如订单事务提交成功之后、请求返回之前）循环处理登记的记录，处理中新登记的也一并处理，直到没有本轮没试过的记录或预算用完；剩下的和失败的由框架接着做。事务回滚时，挂在「提交后」的记录整批丢弃。
- （S21）每个对象同一时刻只有一个处理者。各处只置标志并唤醒它，它一次取走全部标志，同一件事被报多次也只处理一次；停机时先拦新事件，再取消定时，最后排空。
- （S57）下一次时刻由框架记住并落盘。到点认领、再核版本、一步跳到下一拍、派发；错过了、撞上上一次了、机器死了，按任务事先声明的办法处理；改期以后旧的那一次作废。

### 你写什么

- （S18）一个请求定义，写在枚举常量上：怎么发起、结果回来后做什么、超时怎么收场、取消是同步等还是异步通知，一般十来行。有外部回调的，还要写对方的时限、查单请求和记录保留期。
- （S18）完成回调，只写业务结论，例如把订单标记为已支付。回调里不做远程调用和长事务。
- （S19）每种要延后的事一条记录定义：载荷是什么、挂在哪个边界、处理函数、每轮最多处理多少、单条超时、失败试几次、最多积压多少。发生点只写一行「记一笔」。
- （S21）事件种类的枚举，每种声明是合并还是保序；一个重新读取真实状态的函数（比如重新加载订单）；每类事件一个处理函数；多类事件同时待处理时的先后次序。
- （S57）任务名、时刻表（cron 要带时区）、处理函数；错过了怎么办、撞上上一次怎么办、先推进还是先派发、运行键，这四项没有缺省；另有中断办法、错过阈值、单次时限。
- 业务代码里发起请求、登记记录、投递事件，各只有一行调用；定时任务只有一份定义，业务代码不自己起定时器。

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
| 改期或删除之后，旧的那次又发了出来 | 运行时检查 | `kernel/time/posix-timers.c:308` 比序号，对不上就丢 |
| 定时任务没写错过了怎么办（S57） | 启动时校验 | 内核里没有「声明」这一步，办法写死在各子系统里；业务框架新增 |
| 「记一笔」的位置做了耗时操作 | 只能靠评审 | 内核里也只靠约定，`kernel/task_work.c:78` 的 `try_cmpxchg` 只做无锁入队，但没有对登记函数的静态检查 |

表里前三种「谁来拦」的行，落地成业务框架时应当做成 `build()` 时的检查或者测试。

## 变体：怎么选

<!-- gen:variants:begin -->
先回答这个问题：**谁在什么时候把事做完？**

| 变体 | 什么时候用它 | 它规定了什么 | 详细 |
|---|---|---|---|
| **S18 请求对象与完成回调** | 交给别人做，做完要有回音。 | 把一次请求包成一个对象交出去，对方做完后恰好回调一次，成功或失败都算。想同步等，就在外面包一层「提交并等待」。 | [规格卡](S18-request-completion.md) · [源码走读](https://github.com/amwtke/x-shape/blob/master/shapes/examples/S18-request-completion.md) |
| **S19 边界兑现** | 自己稍后做，等流程走到一个固定的安全点。 | 当下不方便做的事只记一笔，等流程走到一个固定的安全点（事务提交后、请求返回前），由框架统一去做。 | [规格卡](S19-settle-at-boundary.md) · [源码走读](https://github.com/amwtke/x-shape/blob/master/shapes/examples/S19-settle-at-boundary.md) |
| **S21 事件位与单消费者** | 交给一个专门的工人串行做，重复的自动合并。 | 各处发现有事要处理时，只在一个公共的标志上置位并叫醒工人；唯一的工人一次取走全部标志挨个处理，同一件事被报多次也只处理一次。 | [规格卡](S21-event-bits-single-consumer.md) · [源码走读](https://github.com/amwtke/x-shape/blob/master/shapes/examples/S21-event-bits-single-consumer.md) |
| **S57 按时刻表触发** | 没人请求，到点就做，做完还有下一次：定时任务。 | 没人请求，只因为时间到了就做，做完还有下一次。错过了怎么办、上一次没跑完怎么办、几台机器谁来跑、改了时间旧的那次算不算，都事先定好。 | [规格卡](S57-schedule-trigger.md) · [源码走读](https://github.com/amwtke/x-shape/blob/master/shapes/examples/S57-schedule-trigger.md) |
<!-- gen:variants:end -->

## Linux 内核里

这个构形在内核里到处都是：光 `usb_submit_urb(` 就出现在 250 个 `.c` 文件里（S18 卡复跑核对过），`task_work_add(` 出现在 30 个 `.c` 文件，网络驱动里 `netif_napi_add` 出现在 241 个文件（S19 卡重新统计）。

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
| S57 | POSIX 周期定时器 | 到点的 `kernel/time/posix-timers.c:367` 的 `posix_timer_fn` 只排信号；信号取走时才一步推进并记漏掉的次数（`kernel/time/posix-timers.c:295`）；改期换序号（`kernel/time/posix-timers.c:932`） | 进程给起点和周期，收到信号后读漏掉的次数，自己决定补不补 |
| S57 | RTC 定时队列 | `drivers/rtc/interface.c:928` 的 `rtc_timer_do_work` 处理所有已到点的项，带周期的逐拍补，没有次数上限 | 填 `func` 和 `period` |

每个变体各有一页源码走读，见上面「变体：怎么选」表格的最后一列。

## 对应的设计模式

<!-- gen:gof:begin -->
| 模式 | 关系 | 说明 | 业界软件里的例证 |
|---|---|---|---|
| 命令 Command | 直接 | S18 把请求变成对象，可以排队、可以稍后执行。 | [Kafka](https://github.com/amwtke/x-shape/blob/master/shapes/compare/kafka.md)：`Producer.send(record, callback)` 返回 `Future<RecordMetadata>`<br>[Python](https://github.com/amwtke/x-shape/blob/master/shapes/compare/python.md)：Celery 的 `delay()` 与 `AsyncResult` |
| 观察者 Observer | 相关 | 完成回调是「只通知一个人、只通知一次」的观察者。 |  |
| 外观 Facade | 部分 | 「提交并等待」的同步包装是一层外观，里面仍是请求对象加完成回调。 | [Elasticsearch](https://github.com/amwtke/x-shape/blob/master/shapes/compare/elasticsearch.md)：`PlainActionFuture`、`actionGet()` |

23 个模式的完整对照见 [compare/design-patterns.md](https://github.com/amwtke/x-shape/blob/master/shapes/compare/design-patterns.md)，例证的出处在各软件的对照页里。
<!-- gen:gof:end -->

## 别用错

<!-- gen:confuse:begin -->
- 和 X12 的事件通知（S20）：通知是广播给不认识的人；请求回调是我发出去的请求要有回音。
- S19 和 S21：S19 是同一条流程自己到边界点时做；S21 是另有一个专门的工人做。
- 和 X15 的期望状态对账（S35）：S21 只管把重复的触发合并、叫工人来；工人来了以后拿期望和现状比、只补差的部分，是 S35。
- 和 X16 的请求期限（S36）：S18 管请求完成时恰好回调一次；请求迟迟不完成怎么办，用 S36。
- S57 和 X16 的请求期限（S36）：一次请求带的期限、完成即撤，用 S36（下单 30 分钟未支付关单）；没人请求、到点就做、做完还有下一次，用 S57。
- S57 和 S21：S21 是有事了才叫工人；S57 是到点就叫。上一次没跑完又到点时「只留一个待跑」，借的就是 S21 的合并。
<!-- gen:confuse:end -->

## 最小示意

场景：发起支付并等结果。一次支付请求包成请求对象交给支付网关，网关做完后恰好回调一次，成功、失败、超时都算；需要同步等的地方在外面包一层「提交并等待」。

下面是示意，没有编译过，类名和方法名都不是定稿。

```java
enum Kinds { PAY_GATEWAY, PAY_QUERY }
enum Keys  { ORDER_NO }

RequestKind<PayReq, PayResult> PAY =
    RequestKind.<PayReq, PayResult>builder(Kinds.PAY_GATEWAY)
        // 发起：只许把请求交给网关，不在这里等结果
        .submit((ctx, req) -> gateway.send(req, ctx.completionToken()))
        // 完成回调：成功、失败、超时都走这里，只写业务结论；「未知」不能记成已支付
        .onComplete((ctx, res) -> orders.onPayResult(ctx.get(Keys.ORDER_NO), res))
        .timeout(Duration.ofSeconds(30), OnTimeout.COMPLETE_AS_UNKNOWN) // 超时算「未知」
        .cancelMode(CancelMode.ASYNC_NOTIFY)   // 取消后结果仍经回调送达
        .peerFinalWithin(Duration.ofHours(2))  // 对方结果最晚何时定死
        .peerCallbackWithin(Duration.ofDays(3)) // 对方回调最晚何时还会来
        .followUp(Kinds.PAY_QUERY, Duration.ofHours(3)) // 「未知」后查单，窗口 ≥ 2 小时
        .retainDone(Duration.ofDays(4))        // 终态记录保留期 > 3 天
        .build();                              // 缺回调、缺超时、时限算不拢在这里抛出

// 异步用法：提交失败抛异常，且回调一次都不会来
RequestHandle<PayResult> h = engine.submit(PAY, payReq, ctx);

// 同步用法：框架提供的外观，业务代码不自己写等待
// 短于 30 秒，到点返回空（仍在途），不取消
Optional<PayResult> r = engine.await(h, Duration.ofSeconds(5));
```

- **框架规定死的**：回调在成功、失败、取消、超时各条路径上恰好调用一次，并且只有一个完成入口，迟到或重复的网关回调不再进完成回调（记成「未知」的，迟到结果落记录交给查单）；提交被拒就不回调；同步等待只能走 `engine.await`。
- **业务自由填的**：怎么把请求发给网关、结果回来后改哪张订单、超时多久、超时怎么收场、取消是否还要回音。这些都落在 `Kinds`、`Keys` 两个枚举和上面的一份定义里。
- **build() 会拒绝的**：没有完成回调；没有超时策略，或取消方式与超时策略没有成对声明；超时记「未知」却没接查单请求；查单窗口、记录保留期按对方时限算不拢。

另外三个变体各用一句话带过，写法都是同一种定义加一行调用：

- 订单事务提交成功之后才发短信、加积分，是 S19：业务代码在事务里只调一行 `ctx.settle().record(Debt.PAID_NOTICE, payload)`，记录挂在 `Boundary.AFTER_COMMIT` 上，框架在提交成功之后统一处理；事务回滚，这些记录整批丢弃。
- 库存在多处变动，只标脏、由唯一的同步任务合并推送，是 S21：各处调用 `STOCK_LOOP.post(StockEvents.DIRTY, skuId)`，同一个商品标脏多次只算一次；唯一的消费者每轮先重新读取真实库存，再推送。
- 每天 1 点做日终对账、漏掉的要补，是 S57：任务写成一份定义，`Scheduled.builder(JobName.DAILY_RECON)` 上声明 `Schedule.cron(表达式, 时区)`、`Misfire.catchUp(7)`、`Overlap.queue(7)`、`Order.SAME_COMMIT` 和运行键，少一个必答项 `build()` 就抛；处理函数从 `ctx.fire().plannedDate()` 取账期。

示意代码来自 S18 卡第 5 节的落地草图，改成了支付场景，去掉了拆单的部分。
