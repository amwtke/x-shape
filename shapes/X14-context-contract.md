# X14 上下文契约：把「什么场合能调我」写成声明，让工具检查

<!-- gen:head:begin -->
> **回答的问题**：一段代码只能在特定前提下调用（在事务里、持有某把锁、在特定线程上、已登录、有租户上下文）：怎样不靠口口相传？
> **变体**：[S31 上下文契约](S31-context-contract.md)
> **对应的设计模式**：没有直接对应的；沾边的有代理
> **也叫**：契约式设计（前置条件）、线程封闭、@GuardedBy 这类注解、静态分析规则
<!-- gen:head:end -->

## 这个形是什么

<!-- gen:what:begin -->
把调用前提写成机器看得懂的声明（注解、断言、类型），由编译器、静态检查或运行期断言去查。违反前提的调用在开发阶段就被拦下，不用等到线上出怪问题。

**生活里的例子**

- 「进工地必须戴安全帽」，由门禁检查。
- 药品说明书上的「饭后服用」。
- 驾照的准驾车型。

**业务里的例子**

- 「此方法必须在事务中调用」。
- 「不能在事件循环线程里做阻塞操作」。
- 「调用前必须已设置租户上下文」。
- 「只读事务里不能写」。

**业务文档里出现这些说法，就该想到它**：「必须在……中调用」「只能由……调用」「前提是」「不得在……里」「调用前须先」
<!-- gen:what:end -->

## 你早就见过它

<!-- gen:seen:begin -->
**Linux 内核里**：`might_sleep()`、`lockdep_assert_held()`、`__guarded_by`。详见下面「Linux 内核里」一节。

**业界软件里最常见的几处**（每一行都对照官方文档或官方源码核对过）：

| 软件 | 在哪里 | 怎么对上的 | 变体 |
|---|---|---|---|
| [Spring](compare/spring.md) | `Propagation.MANDATORY`、`IllegalTransactionStateException` | 声明必须在事务里调用，运行期发现没有事务就抛该异常。 | S31 |
| [Spring](compare/spring.md) | Reactor：`block()`、`blockFirst()`、`blockLast()` | 在非阻塞线程里调用就抛 `IllegalStateException`，提示该线程不允许阻塞。 | S31 |
| [Node.js 生态](compare/nodejs.md) | React Hooks 规则与 `eslint-plugin-react-hooks` | Hook 只能在组件或自定义 Hook 的顶层调用，由 lint 插件检查。 | S31 |
| [Python 生态](compare/python.md) | Django 的 `SynchronousOnlyOperation` | 在有运行中事件循环的线程里调用只能同步使用的代码（主要是 ORM），会抛这个异常。 | S31 |
| [MySQL](compare/mysql.md) | `mysql_mutex_assert_owner()`、`mysql_mutex_assert_not_owner()` | 断言调用时必须持有或不得持有这把锁，只在定义了 SAFE_MUTEX 的调试构建里生效。 | S31 |
| [Redis](compare/redis.md) | 命令标志 `noscript`、`no_multi`、`loading`、`stale`、`allow_busy` | 命令表声明每条命令允许在什么场合执行，`processCommand()` 统一检查。 | S31 |

<details>
<summary>全部 21 处对照：Spring 3、Redis 3、Kafka 1、MySQL 3、Node.js 3、Python 4、Spark 2、Elasticsearch 2（点开看）</summary>

写着「部分对应」的行，是只对上一部分，差在哪里写在同一格里。出处链接在各软件的对照页。

| 软件 | 在哪里 | 怎么对上的 | 变体 |
|---|---|---|---|
| [Spring](compare/spring.md) | `Propagation.MANDATORY`、`IllegalTransactionStateException` | 声明必须在事务里调用，运行期发现没有事务就抛该异常。 | S31 |
| [Spring](compare/spring.md) | `RequestContextHolder.currentRequestAttributes()` | 部分对应：不在请求线程里调用就抛 `IllegalStateException`，是运行期检查，没有声明。 | S31 |
| [Spring](compare/spring.md) | Reactor：`block()`、`blockFirst()`、`blockLast()` | 在非阻塞线程里调用就抛 `IllegalStateException`，提示该线程不允许阻塞。 | S31 |
| [Redis](compare/redis.md) | 命令标志 `noscript`、`no_multi`、`loading`、`stale`、`allow_busy` | 命令表声明每条命令允许在什么场合执行，`processCommand()` 统一检查。 | S31 |
| [Redis](compare/redis.md) | `CLIENT_DENY_BLOCKING` | `EXEC` 执行队列前置此标志，事务里的阻塞命令不会真的阻塞。 | S31 |
| [Redis](compare/redis.md) | `RedisModule_ThreadSafeContextLock()` | 模块在别的线程里调用 Redis API 之前必须先拿这把全局锁，用完再 `Unlock`。 | S31 |
| [Kafka](compare/kafka.md) | `ClassicKafkaConsumer.acquire()` 与 `AsyncKafkaConsumer` 的同名检查 | 部分对应：运行期检查调用线程，多线程并发访问就抛 ConcurrentModificationException；wakeup() 例外。 | S31 |
| [MySQL](compare/mysql.md) | `mysql_mutex_assert_owner()`、`mysql_mutex_assert_not_owner()` | 断言调用时必须持有或不得持有这把锁，只在定义了 SAFE_MUTEX 的调试构建里生效。 | S31 |
| [MySQL](compare/mysql.md) | `CF_DISALLOW_IN_RO_TRANS`、`ER_CANT_EXECUTE_IN_READ_ONLY_TRANSACTION` | 命令的标志位声明它不能在只读事务里执行，分发时检查并报这个错。 | S31 |
| [MySQL](compare/mysql.md) | `ER_COMMIT_NOT_ALLOWED_IN_SF_OR_TRG` | 存储函数和触发器里不允许提交，运行时发现就报这个错。 | S31 |
| [Node.js 生态](compare/nodejs.md) | React Hooks 规则与 `eslint-plugin-react-hooks` | Hook 只能在组件或自定义 Hook 的顶层调用，由 lint 插件检查。 | S31 |
| [Node.js 生态](compare/nodejs.md) | worker 线程里调 `process.chdir()` | 源码里它在 worker 中被换成直接抛 `ERR_WORKER_UNSUPPORTED_OPERATION` 的函数。 | S31 |
| [Node.js 生态](compare/nodejs.md) | Node-API `napi_threadsafe_function` | 文档规定附加线程不能直接用 `napi_env` 调 JavaScript，须经它来回调。 | S31 |
| [Python 生态](compare/python.md) | Django 的 `SynchronousOnlyOperation` | 在有运行中事件循环的线程里调用只能同步使用的代码（主要是 ORM），会抛这个异常。 | S31 |
| [Python 生态](compare/python.md) | Django 的 `select_for_update()` | 在自动提交模式（事务外）求值会抛 `TransactionManagementError`，因为这时行并没有被锁住。 | S31 |
| [Python 生态](compare/python.md) | Flask 的 `current_app`、`request` | 部分对应：在应用上下文或请求上下文之外访问，会抛 `RuntimeError: Working outside of ... context`。 | S31 |
| [Python 生态](compare/python.md) | asyncio 调试模式 | 部分对应：从错误的线程调用 `call_soon()` 等非线程安全 API 会抛异常，超过 100 毫秒的回调会被记录。 | S31 |
| [Spark](compare/spark.md) | `SparkContext` 构造时的 `assertOnDriver()` | 在运行中的任务里创建 SparkContext 会抛 IllegalStateException，设 `spark.executor.allowSparkContext` 为 true 才放行。 | S31 |
| [Spark](compare/spark.md) | RDD 嵌套（SPARK-5063） | 在 transformation 里调另一个 RDD 的操作会报「This RDD lacks a SparkContext」，说明它只能由 driver 调用。 | S31 |
| [Elasticsearch](compare/elasticsearch.md) | `Transports.assertNotTransportThread(reason)`、`ThreadPool.assertCurrentThreadPool(…)` | 用断言声明「不能在网络线程上跑」或「只能在指定线程池上跑」，测试时违反即失败。 | S31 |
| [Elasticsearch](compare/elasticsearch.md) | forbidden-apis 预检、`@SuppressForbidden(reason=…)` | 构建时检查被禁的 JDK 调用，确要使用的地方用带理由的注解显式豁免。 | S31 |

</details>
<!-- gen:seen:end -->

## 用起来是什么样

### 框架管什么
- 在调用业务代码之前，先把调用前提准备好：开好事务、取好锁、认好租户，业务代码拿到的永远是已经满足前提的对象。
- 在调用业务代码的入口处做检查，核对当前确实处在声明的场合里，不满足就在那一处统一拦下，不用每个业务方法各自检查一遍。
- 保存一份机器能读的声明（契约表、类型参数），框架启动或构建时拿这份声明和业务代码的签名比对。
- 调用结束后统一收尾：该提交的事务提交、该释放的锁释放，业务代码不用自己管这些收尾。
- 不允许业务代码在声明之外另外取锁、另开事务，把场合「升级」成框架没管过的样子。

### 你写什么
- 一份声明：这段业务代码要在什么场合被调用（在事务里还是事务外、能不能等待远程调用、要不要已经登录），写在一个枚举常量或一张契约表里，几行到十几行。
- 一个实现类或回调函数，按声明的场合写业务逻辑，不自己处理锁、事务、租户这些框架已经管好的东西。
- 调用前提需要的数据从框架传入的上下文对象里取，不自己从别处现找。

### 写错了谁来拦
| 写错的情况 | 谁来拦 | 内核里的做法 |
|---|---|---|
| 要求的前提没在契约表里登记，或者同一处调用登记了两行 | 编译器 | `include/linux/compiler-context-analysis.h:56` 的 `__guarded_by` 等注解让缺标注的字段访问在支持上下文分析的构建里编译不过 |
| 回调在不允许阻塞的场合里调用了会等待的操作 | 运行时检查 | `kernel/sched/core.c:8865` 的 `pr_err` 在 `might_sleep()` 检测到当前处于不可睡眠上下文时报错，`include/linux/kernel.h:90` 的 `might_sleep()` 宏正是挂在每个可能阻塞的入口上 |
| 调用方没有确认已经持有该持的锁 | 运行时检查 | `include/linux/lockdep.h:284` 定义的 `lockdep_assert_held` 在运行期核对当前任务是否持有指定锁，不持有就告警 |
| 上下文建立和回调调用没有走统一入口，业务代码绕过包装层自己拼装场合 | 只能靠评审 | `net/wireless/nl80211.c:18046` 的 `nl80211_pre_doit` 统一取对象、加锁，再交给驱动回调，但「所有调用必须走这个包装」本身只是约定，没有工具去查有没有人绕开 |
| 文档里写的契约表和代码里的实际签名长期没人同步，两边逐渐对不上 | 只能靠评审 | `Documentation/filesystems/locking.rst:76` 的 `truncate` 一行，在 `include/linux/fs.h` 的接口定义里已经不存在，说明契约表写错了也没有工具会提醒 |

这张表里前三种「谁来拦」的行，落地成业务框架时应当做成契约声明定义的 `build()` 时检查，或者做成测试环境里的运行时断言，不要只写进文档。

## 变体：怎么选

<!-- gen:variants:begin -->
| 图 | 变体 | 什么时候用它 | 它规定了什么 | 详细 |
|---|---|---|---|---|
| <img src="figures/S31-context-contract.svg" alt="S31 上下文契约" width="120"> | **S31 上下文契约** | 代码有调用前提、而且违反了不会立刻出错的，用它。 | 把「这段代码只能在什么场合调用」（必须在事务里、必须持有某把锁、不能在某类线程上）写成声明，由工具在编译期或运行期检查。 | [规格卡](S31-context-contract.md) · [源码走读](examples/S31-context-contract.md) |
<!-- gen:variants:end -->

## Linux 内核里

这个形在内核里出现得很广：光是声明「某字段只能在持锁时访问」这类编译期标注，`__guarded_by(` 就命中 38 处、分布在 15 个文件（笔记计数，未复核的部分已标明），覆盖文件系统、网络设备、内存分配、锁与 RCU、通知链、Rust 抽象六个独立子系统。

| 变体 | 内核里的哪一块 | 框架是谁 | 接进来的各家要写什么 |
|---|---|---|---|
| S31 上下文契约 | 网络设备与无线子系统的命令分发 | `net/wireless/nl80211.c:18046` 的 `nl80211_pre_doit` 在调用具体命令处理函数之前统一取对象、加锁，`:18148` 的 `nl80211_post_doit` 统一释放 | 各命令在注册表里用 `NL80211_FLAG_NEED_WIPHY` 这类标志声明自己需要哪些前提（`net/wireless/nl80211.c:17958-17971`），不自己去加锁或取对象 |
| S31 上下文契约 | 驱动回调调用前的断言 | `net/mac80211/driver-ops.c:142` 的 `might_sleep()` 和 `:143` 的 `lockdep_assert_wiphy` 在调用驱动回调之前检查当前场合 | 驱动只需要实现 `sta_state` 这样的回调本身（调用见 `:151`），不用在回调里重复检查自己是不是被正确地调用 |
| S31 上下文契约 | 字段级的持锁标注 | `include/linux/compiler-context-analysis.h:56` 定义的 `__guarded_by` 把「这个字段只能在持某把锁时访问」写进类型系统，由编译器检查 | 定义结构体字段时，在字段声明后面加一个 `__guarded_by(&lock)` 后缀，不用在每处访问前手写断言 |
| S31 上下文契约 | 通知链按调用上下文分类 | `kernel/notifier.c:217` 的 `atomic_notifier_call_chain` 等四个入口，各自配一种链头类型（`include/linux/notifier.h:115` 起的 `ATOMIC_NOTIFIER_HEAD` 等宏） | 注册通知时选对应该场合的那一种链（原子上下文用 atomic、可阻塞场合用 blocking），传错类型会被类型系统拒绝 |

每个变体各有一页源码走读，见上面「变体：怎么选」表格的最后一列。

## 对应的设计模式

<!-- gen:gof:begin -->
| 模式 | 关系 | 说明 | 业界软件里的例证 |
|---|---|---|---|
| 代理 Proxy | 相关 | 保护代理在调用前检查前提，是运行期的一种实现方式。 |  |

23 个模式的完整对照见 [compare/design-patterns.md](compare/design-patterns.md)，例证的出处在各软件的对照页里。
<!-- gen:gof:end -->

## 别用错

<!-- gen:confuse:begin -->
- 和 X03 的操作表（S24）：操作表声明的是对外操作的权限和前置；上下文契约声明的是内部函数的调用场合。
- 和 X12 的钩子（S22）：钩子检查的是业务规则，上下文契约检查的是代码有没有被放在对的地方调用。
<!-- gen:confuse:end -->

## 最小示意

场景：扣库存只能在事务里、并且已经锁住对应商品之后调用；发短信要走远程接口，不允许放在事务里。两条前提都写成声明，由框架在调用前建立，定义有误在 `build()` 时报出。

下面是示意，没有编译过，类名和方法名都不是定稿。

```java
// 凭证类：构造器包内可见，业务代码拿不到 new 的入口
public final class InTransaction {
    InTransaction(TxHandle h) { this.handle = h; }
    private final TxHandle handle;
    public TxHandle handle() { return handle; }
}
public final class StockLocked {
    StockLocked(String skuId) { this.skuId = skuId; }
    private final String skuId;
}

public enum StockPoint { DEDUCT_STOCK, SEND_SMS }

ContextContract<StockContext> contract = ContextContract.<StockContext>builder()
    .point(StockPoint.DEDUCT_STOCK)
        .requires(InTransaction.class, StockLocked.class)
        .mayBlock(false)                          // 事务内不允许远程调用
    .point(StockPoint.SEND_SMS)
        .requires()                                // 不要求任何事务或锁凭证
        .mayBlock(true)
    .build();                                      // 契约表与扩展点签名不符，此处抛出

// 回调：框架在调用前已建立好凭证，从 StockContext 里取出来传入
StockDeducter deducter = (StockContext ctx, InTransaction tx, StockLocked lock) ->
        stock.deduct(tx.handle(), ctx.skuId(), ctx.quantity());

SmsSender sender = (StockContext ctx) ->
        sms.send(ctx.phoneNumber(), "库存已扣减");
```

- **框架规定死的**：在调用 `DEDUCT_STOCK` 之前开好事务、锁好对应商品，调用结束后统一提交事务、释放锁；凭证对象只能由框架内部构造，业务代码拿不到 `InTransaction` 和 `StockLocked` 的构造方法。
- **业务自由填的**：`DEDUCT_STOCK` 和 `SEND_SMS` 两个扩展点各自的回调逻辑，以及每个扩展点要求哪些凭证、能不能阻塞。
- **build() 会拒绝的**：`SEND_SMS` 如果声明了 `requires(InTransaction.class)`，会在构建时被拒绝，因为按规则发短信不能在事务里调用；某个扩展点在契约表里重复登记或者漏登记，也会在构建时被拒绝；`mayBlock(false)` 的扩展点如果要求了会发起远程调用的凭证类型，同样在构建时被拒绝。
