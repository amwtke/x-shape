# X07 重试与升级：失败或冲突之后，由框架决定再试几次、换什么手段

<!-- gen:head:begin -->
> **回答的问题**：操作可能失败，也可能和别人撞车：谁来决定再试、试几次、不行了怎么办？
> **变体**：[S13 乐观重试环](S13-optimistic-retry.md)、[S12 升级阶梯](S12-escalation-ladder.md)
> **对应的设计模式**：没有直接对应的；沾边的有责任链、状态
> **也叫**：乐观锁（S13）、重试、退避、熔断、降级、死信队列、故障恢复流程
<!-- gen:head:end -->

## 这个形是什么

<!-- gen:what:begin -->
重试的循环和升级的阶梯都放在框架里：业务只提供「做一次」的代码和每一级的手段，并保证做一次的代码可以重做；次数、间隔、什么时候升级、最后怎么收场，由框架统一掌握。

**生活里的例子**

- 打电话占线：过一会儿重拨，再不通改发短信，还不行就上门。
- 看病：先吃药，不行打针，再不行手术。
- 客服升级：一线→二线→主管。

**业务里的例子**

- 两个人同时改一条记录：后提交的发现版本变了，重读重算。
- 调第三方接口超时：重试、退避、换通道、降级。
- 消息消费失败：重试几次后进死信队列。
- 告警没人响应就逐级上报。

**业务文档里出现这些说法，就该想到它**：「重试」「冲突」「版本号」「超时」「升级」「兜底」「死信」「降级」
<!-- gen:what:end -->

## 你早就见过它

<!-- gen:seen:begin -->
**Linux 内核里**：内存分配慢路径、SCSI 错误恢复、`read_seqretry`。详见下面「Linux 内核里」一节。

**业界软件里最常见的几处**（每一行都对照官方文档或官方源码核对过）：

| 软件 | 在哪里 | 怎么对上的 | 变体 |
|---|---|---|---|
| [Spring](compare/spring.md) | Spring Retry：`RetryTemplate.execute()`、`@Retryable` | 重试循环由模板持有，业务只写「做一次」的 `RetryCallback`，次数和间隔由策略定。 | S13 |
| [Spring](compare/spring.md) | JPA `@Version`、`JpaOptimisticLockingFailureException` | 提交时版本对不上，JPA 的 `OptimisticLockException` 被转成该异常，由调用方重读重做。 | S13 |
| [Redis](compare/redis.md) | `WATCH`、`MULTI`、`EXEC` | 被监视的键在 `EXEC` 前被改过，`EXEC` 回 nil，不执行任何命令，由客户端整段重做。 | S13 |
| [MySQL](compare/mysql.md) | 错误 1213 `ER_LOCK_DEADLOCK` | 死锁时事务被回滚并返回此错误，手册要求应用随时准备把整个事务重发。 | S13 |
| [Spring](compare/spring.md) | Spring Kafka：`DefaultErrorHandler`、`DeadLetterPublishingRecoverer` | 先按 `BackOff` 重试，用尽后交给 recoverer，后者把失败记录发到死信主题。 | S12 |
| [Spark](compare/spark.md) | `spark.task.maxFailures` | 任务失败由调度器自动重试，同一任务失败到上限次数才让整个作业失败。 | S13 |

<details>
<summary>全部 27 处对照：Spring 5、Redis 2、Kafka 2、MySQL 4、Node.js 4、Python 4、Spark 3、Elasticsearch 3（点开看）</summary>

写着「部分对应」的行，是只对上一部分，差在哪里写在同一格里。出处链接在各软件的对照页。

| 软件 | 在哪里 | 怎么对上的 | 变体 |
|---|---|---|---|
| [Spring](compare/spring.md) | Spring Retry：`RetryTemplate.execute()`、`@Retryable` | 重试循环由模板持有，业务只写「做一次」的 `RetryCallback`，次数和间隔由策略定。 | S13 |
| [Spring](compare/spring.md) | JPA `@Version`、`JpaOptimisticLockingFailureException` | 提交时版本对不上，JPA 的 `OptimisticLockException` 被转成该异常，由调用方重读重做。 | S13 |
| [Spring](compare/spring.md) | Spring Retry：`@Retryable(recover=…)` 与 `@Recover` | 部分对应：先重试，仍失败就转给 `@Recover` 方法兜底，只有一级兜底，没有多级阶梯。 | S12 |
| [Spring](compare/spring.md) | Spring Kafka：`DefaultErrorHandler`、`DeadLetterPublishingRecoverer` | 先按 `BackOff` 重试，用尽后交给 recoverer，后者把失败记录发到死信主题。 | S12 |
| [Spring](compare/spring.md) | Spring Kafka：`@RetryableTopic` | 为监听器建重试主题和死信主题，尝试满 `attempts` 次后消息才进死信主题。 | S12 |
| [Redis](compare/redis.md) | `WATCH`、`MULTI`、`EXEC` | 被监视的键在 `EXEC` 前被改过，`EXEC` 回 nil，不执行任何命令，由客户端整段重做。 | S13 |
| [Redis](compare/redis.md) | Sentinel 的 SDOWN、ODOWN、选 leader、故障转移 | 部分对应：判断一步比一步重，主观下线、客观下线、选出 leader 之后才开始故障转移。 | S12 |
| [Kafka](compare/kafka.md) | 生产者 `retries`、`delivery.timeout.ms`；`RetriableException` | 部分对应：重试循环由客户端库持有，异常分可重试与不可重试，业务代码不写重试。 | S13 |
| [Kafka](compare/kafka.md) | Connect 的 `errors.retry.timeout`、`errors.tolerance` | 先按时限重试，再按容忍度决定跳过还是失败；sink 连接器还能把坏记录送进死信主题。 | S12 |
| [MySQL](compare/mysql.md) | 错误 1213 `ER_LOCK_DEADLOCK` | 死锁时事务被回滚并返回此错误，手册要求应用随时准备把整个事务重发。 | S13 |
| [MySQL](compare/mysql.md) | `replica_transaction_retries` | 复制应用线程遇到死锁等暂时性错误，自己把事务重试若干次（默认 10）再放弃；旧名 `slave_transaction_retries` 是已弃用别名。 | S13 |
| [MySQL](compare/mysql.md) | `btr_cur_optimistic_insert()`、`btr_cur_pessimistic_insert()` | 部分对应：B 树插入先走轻的乐观路径，返回 DB_FAIL 才升级到重的悲观路径。 | S12 |
| [MySQL](compare/mysql.md) | `innodb_force_recovery` | 取值 1 到 6，大值包含小值的功能，手册要求从 1 起逐级加大。 | S12 |
| [Node.js 生态](compare/nodejs.md) | `p-retry` 的 `pRetry(fn, { retries })` | 重试循环在库里，业务只给一个可以重做的函数。 | S13 |
| [Node.js 生态](compare/nodejs.md) | `async-retry` 的 `retry(fn, { retries })` | 函数抛错就由库重试，想放弃时调用 `bail`。 | S13 |
| [Node.js 生态](compare/nodejs.md) | MongoDB Node 驱动 `session.withTransaction()` | 回调或提交带 `TransientTransactionError` 标签时，驱动重新执行整个回调。 | S13 |
| [Node.js 生态](compare/nodejs.md) | PM2 的 `kill_timeout`、`exp_backoff_restart_delay` | 先发 SIGINT，超过 `kill_timeout` 再 SIGKILL；崩溃重启的间隔每次乘 1.5。 | S12 |
| [Python 生态](compare/python.md) | `tenacity` 的 `@retry(stop=stop_after_attempt(7))`、`wait_exponential` | 部分对应：重试循环在库里，次数和间隔是声明；触发的是失败，不是冲突检测。 | S13 |
| [Python 生态](compare/python.md) | urllib3 的 `urllib3.util.Retry` | 部分对应：总次数、退避系数、可重试的状态码都是参数，循环在库里；触发的是失败，不是冲突。 | S13 |
| [Python 生态](compare/python.md) | Celery 任务的 `autoretry_for`、`retry_backoff`、`max_retries` | 部分对应：任务抛出指定异常就由框架自动重试，次数和退避是声明；触发的是失败，不是冲突。 | S13 |
| [Python 生态](compare/python.md) | Celery worker 的 warm shutdown、soft shutdown、cold shutdown | 先 warm 等任务做完；开了 `worker_soft_shutdown_timeout` 则限时等，超时升级为 cold 强停任务。 | S12 |
| [Spark](compare/spark.md) | `spark.task.maxFailures` | 任务失败由调度器自动重试，同一任务失败到上限次数才让整个作业失败。 | S13 |
| [Spark](compare/spark.md) | `spark.stage.maxConsecutiveAttempts`、`FetchFailed` | 上游 shuffle 输出丢失（FetchFailed）时调度器重提上游 stage，连续尝试超过上限才中止。 | S12 |
| [Spark](compare/spark.md) | `spark.excludeOnFailure.enabled` 等 | 某个 executor 或节点因任务失败过多被排除，调度器不再往它上面派任务（3.1.0 起，旧名 blacklist）。 | S12 |
| [Elasticsearch](compare/elasticsearch.md) | `if_seq_no` 与 `if_primary_term`；update API 的 `retry_on_conflict` | 写入带上读到的序号，对不上就拒绝；update 冲突时由服务端按次数重试。 | S13 |
| [Elasticsearch](compare/elasticsearch.md) | `index.allocation.max_retries`、`POST _cluster/reroute?retry_failed` | 分片分配失败自动重试，到上限就停，要等人工触发 retry_failed 才再试。 | S12 |
| [Elasticsearch](compare/elasticsearch.md) | `cluster.routing.allocation.disk.watermark.low`、`high`、`flood_stage` | low 不再往该节点分配分片，high 把分片迁走，flood_stage 给索引加只读（可删除）块。 | S12 |

</details>
<!-- gen:seen:end -->

## 用起来是什么样

### 框架管什么

- 重试的循环和次数统计在框架里。业务代码不写 `while` 加 `catch`，也不自己数「已经试了几次」。
- （S12）先试哪一级、什么时候升级由框架定。调用方只说明自己允许走到哪一类手段，不指定起点，也不能跳级。
- （S12）每一级做完，框架都会重新检查目标是否达成，以检查结果为准，不信这一级自己报的成功。
- （S12）每一级有次数和时限，整个流程还有一份总预算。预算用完就进入最后的收尾动作，不会无限试下去。
- （S13）发现冲突时，框架先放掉本轮拿到的东西，再回到开头整段重做。提交只在没有冲突时才发生。
- 失败和冲突是两种不同的结果。真正的业务失败不会被拿去重试。

### 你写什么

- （S12）一个目标检查函数，例如「这笔退款是否已到账」。写在阶梯定义里，一个阶梯一个，不能有副作用。
- （S12）每一级一个回调，例如「原通道重试」「换备用通道」，每个只有几行。每一级的次数、时限、代价标签写在同一行的配置里。
- （S12）一个最后的收尾动作，例如「转人工处理」，必填，而且只能有一个。
- （S12）调用时传入的约束，例如批量任务只许重试，不许换通道。通常是一个枚举集合。
- （S13）一个只读只算的循环体，一个「带版本号才写入」的提交函数，以及重试上限和耗尽后的去向。
- 业务名字（级别、约束、结果）落在枚举上，不散在字符串里。

### 写错了谁来拦

| 写错的情况 | 谁来拦 | 内核里的做法 |
|---|---|---|
| 级别的先后顺序在好几处各写一份 | 只能靠评审 | 内核里也只靠约定，页分配的顺序散在 `goto` 里，见 `mm/page_alloc.c:4710` 的 `__alloc_pages_slowpath` |
| 某一级的处理回调没有实现 | 运行时检查 | `drivers/scsi/scsi_error.c:1013` 检查 `eh_device_reset_handler` 为空就当这一级失败，接着升级 |
| 某一级返回了框架不认识的结果 | 编译器 | 结果用枚举类型，见 `drivers/pci/pcie/err.c:24` 的 `merge_result` 参数 `enum pci_ers_result` |
| 一级里无限重试，没有上限 | 运行时检查 | 上限写成常量由框架计数，见 `mm/internal.h:610` 的 `MAX_RECLAIM_RETRIES` |
| 不可逆的一级没有挂调用方约束 | 运行时检查 | 杀进程那一级先看请求有没有放行，见 `mm/oom_kill.c:1149` 对 `__GFP_FS` 的判断 |
| 重做的循环体里提前做了外部写入（S13） | 只能靠评审 | 内核里也只靠约定，`fs/d_path.c:246` 的 `read_seqretry` 只是在拷贝完之后才校验 |
| 阶梯没有收尾动作，或每级没标代价、顺序不单调 | 启动时校验 | 内核里没有这类检查，是业务系统新增的，放在 `build()` 里做 |

表里前三种「谁来拦」的行，落地成业务框架时应当做成 `build()` 时的检查或者测试。

## 变体：怎么选

<!-- gen:variants:begin -->
先回答这个问题：**再来的是同一件事，还是换一个更重的手段？**

| 图 | 变体 | 什么时候用它 | 它规定了什么 | 详细 |
|---|---|---|---|---|
| <img src="figures/S13-optimistic-retry.svg" alt="S13 乐观重试环" width="120"> | **S13 乐观重试环** | 再来的是同一件事：和别人撞车了，整段重做。 | 先不加锁直接做，做完再检查这期间有没有被别人动过；动过就整段重做。重做的循环由框架持有。 | [规格卡](S13-optimistic-retry.md) · [源码走读](examples/S13-optimistic-retry.md) |
| <img src="figures/S12-escalation-ladder.svg" alt="S12 升级阶梯" width="120"> | **S12 升级阶梯** | 要换手段：轻的办法不管用，换更重、影响面更大的办法。 | 处理故障的手段按「由轻到重、影响面由小到大」排成阶梯；框架从最轻的一级试起，不行再升一级，每级有次数和时限。 | [规格卡](S12-escalation-ladder.md) · [源码走读](examples/S12-escalation-ladder.md) |
<!-- gen:variants:end -->

## Linux 内核里

升级阶梯在内核里有 6 个互相独立的子系统在用（内存分配、SCSI 错误恢复、PCI 错误恢复、USB 枚举、路径查找、io_uring 执行），乐观重试环也是 6 个（序号锁、DRM 加锁、netfilter 批处理、NFS 客户端、路径查找、缺页处理），两者都是内核里的常见写法。

| 变体 | 内核里的哪一块 | 框架是谁 | 接进来的各家要写什么 |
|---|---|---|---|
| S12 | SCSI 错误恢复 | `drivers/scsi/scsi_error.c:2235` 的 `scsi_eh_ready_devs` 把各级复位按由轻到重写在一处，最后是下线设备 | 各家驱动在主机模板里填复位回调，没填的那一级当作失败，见 `drivers/scsi/scsi_error.c:1013` 的 `eh_device_reset_handler` |
| S12 | 内存分配慢路径 | `mm/page_alloc.c:4710` 的 `__alloc_pages_slowpath` 依次唤醒后台回收、直接回收、压缩、杀进程 | 调用方只传标志位，说明允许走到哪几级，不挑级别 |
| S12 | USB 设备枚举 | `drivers/usb/core/hub.c:5458` 的 `PORT_INIT_TRIES` 循环，试到一半再把端口电源断一次，最后关掉端口 | 设备驱动不用写，次数和顺序都在核心里 |
| S12 | 路径查找 | `fs/namei.c:2839` 的 `path_lookupat` 先走无锁，遇到 `-ECHILD` 退到有引用计数的走法，遇到 `-ESTALE` 强制重新校验 | 各文件系统在校验回调里返回对应的错误码 |
| S13 | DRM 显示加锁 | `include/drm/drm_modeset_lock.h:204` 的 `modeset_lock_fail` 标签：遇到死锁就先放锁再整段重来 | 驱动只写 BEGIN 与 END 这对宏之间的代码，并把 `-EDEADLK` 原样往上传 |
| S13 | 序号锁的读侧 | `fs/d_path.c:246` 的 `read_seqretry`：读完发现被改过，就回到 `read_seqbegin` 再读 | 业务只写读取和拷贝那几行，并保证可以重复执行 |
| S13 | netfilter 批处理 | `net/netfilter/nfnetlink.c:569` 的 `NFNL_BATCH_REPLAY`：先 `abort` 掉这一批，再整批重放 | 各子系统实现 `abort` 回调，并在需要重放时返回 `-EAGAIN` |

每个变体各有一页源码走读，见上面「变体：怎么选」表格的最后一列。

## 对应的设计模式

<!-- gen:gof:begin -->
| 模式 | 关系 | 说明 | 业界软件里的例证 |
|---|---|---|---|
| 责任链 | 相关 | S12 的每一级像链上的一环，但往下传是因为「上一级失败了」，不是因为「不归我管」。 |  |
| 状态 State | 相关 | 熔断器的关、开、半开是一台小状态机。 |  |

23 个模式的完整对照见 [compare/design-patterns.md](compare/design-patterns.md)，例证的出处在各软件的对照页里。
<!-- gen:gof:end -->

## 别用错

<!-- gen:confuse:begin -->
- 和 X05 步骤链与撤销：撤销是往回走，重试和升级是继续往前试。
- 和 X04 的能力协商（S06）：S06 是事先知道不支持，S12 是试过失败了。
<!-- gen:confuse:end -->

## 最小示意

场景：调第三方退款接口。处置手段由轻到重排成阶梯：原通道重试（最多 3 次）、换备用通道、转人工处理。主要演示 S12。

下面是示意，没有编译过，类名和方法名都不是定稿。

```java
enum Rung    { RETRY_ORIGINAL, SWITCH_CHANNEL, MANUAL_REVIEW }   // 业务名落在枚举上
enum Cap     { AUTO_RETRY, SWITCH_CHANNEL }                      // 调用方能表达的约束
enum Outcome { SOLVED, UNSOLVED, GIVE_UP }                       // 每级只能返回这三种

static final Ladder<RefundCtx> REFUND = Ladder.<RefundCtx>builder("refund")
    .goal(ctx -> ctx.isRefunded())                               // 每级之后由框架调用，无副作用
    .rung(Rung.RETRY_ORIGINAL, ctx -> ctx.refundVia(ctx.originalChannel()),
          r -> r.requires(Cap.AUTO_RETRY)
                .attempts(3).backoffMillis(200, 2000)            // 本级最多 3 次
                .timeout(Duration.ofSeconds(30)).cost(1))
    .rung(Rung.SWITCH_CHANNEL, ctx -> ctx.refundVia(ctx.backupChannel()),
          r -> r.requires(Cap.SWITCH_CHANNEL)                    // 换通道不可逆，必须挂约束
                .attempts(1).timeout(Duration.ofSeconds(60))
                .cost(5).irreversible(true))
    .terminal(Rung.MANUAL_REVIEW, ctx -> ctx.openManualTicket()) // 收尾，必填且唯一
    .totalBudget(Duration.ofMinutes(10))
    .onSolved((ctx, rung) -> Metrics.solvedBy("refund", rung))   // 记录是哪一级解决的
    .build();                                                    // 定义有错在这里抛异常

// 调用方只给约束，不选级别
LadderResult r = REFUND.run(new RefundCtx(order, EnumSet.of(Cap.AUTO_RETRY, Cap.SWITCH_CHANNEL)));
```

- **框架规定死的**：从最轻的一级试起，每级之后重新检查目标，成功就停，没成功才升级；次数、时限和总预算由框架计数；调用方不能指定起点或跳级。
- **业务自由填的**：目标检查、每一级的回调和各自的次数与时限、收尾动作、调用时传入的约束，以及指标怎么记。
- **build() 会拒绝的**：没有收尾动作或没有总预算；每级的代价序列不是由小到大；不可逆的一级没有声明 `requires(...)`；级别名重复，或某个约束没有任何一级使用。
- **和 S13 的分界**：如果失败的原因是和别人同时改了同一条记录（版本号对不上），不该升级换手段，而应整段重读重算再提交，那是 S13 乐观重试环，循环体是可重做的读和算，提交时比较版本号。
