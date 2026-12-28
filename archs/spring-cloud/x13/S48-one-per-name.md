# 部署几台，同名任务同时只许一台跑（SingleInstanceTaskListener）

[← 返回](README.md) · [规格卡](../../../shapes/S48-concurrency-permits.md) · 实例 [`Z29-04`](cases/Z29-04.md)，部分 · [直接看「照着写」](#照着写)

属于 S48 并发名额：名额是一个，按任务名算，跨机器生效。和规格卡比缺什么：框架固定了「开跑前抢、抢不到就失败、结束和失败时释放」。占位怎么存、怎么续、什么时候算过期，在仓库外的 Spring Integration 里。骨架用一个「共享存储」接口把这一半补上了。

**先记住一条**：带有效期的占位**不能证明**原来那台已经停了。它卡住、长暂停、断网时，占位照样过期，别人接手，两台会同时在跑。能怎么办、各付什么代价，见规则 4 到 6。

## 什么时候照它写

同一个任务部署了好几台，同一时刻只许一台在跑；后来的直接失败，不排队；占着的那台挂了，别人过一阵能接手。业务例子：夜间对账，三台机器都配了定时触发，只能有一台在对。
什么时候别用：只在一个进程里互斥，照[单进程的页](../../spring-boot/x13/S48-one-at-a-time.md)。进程要一直占着一个身份、循环干活，照[选主页](../x16/S37-hold-leadership.md)。

要做到「确认原来那台停了才接手」（规则 4 的做法 c），前提是**每次运行是一个独立的进程或容器**，由定时器或作业平台拉起、跑完退出。任务只是常驻服务里挂的定时器时用不了（c）：杀掉那次运行就是杀掉整个服务。这时用（a）加（b）。

和选主页怎么分：题目里有「挂了别人接手」时两页都像，看任务怎么启动。

- 到点才启动、跑完就放：照本页。一页够用。
- 进程常驻、拿到后一直占着循环干活：照那页。
- 占位的三个操作 `tryAcquire`、`renew`、`release` 两页同名、参数相同。启动检查用的 `sharedAcrossHosts` 两页也都有。
- 数值不同是场景不同。常驻进程要快点换人，租期配得短；定时任务挂了本来就要等下一次触发，租期配长一些（这里 60 秒），少误判。
- 持有者编号两页都是每抢一次给一个新的，同一进程上一次残留的线程改不动这一次的占位。

接手的那台从哪儿接着做：没做完的账期和批，按本页规则 8 补。一批内部既改自己的库又调外部系统、做到一半要接着做，照[批量打款：转到一半宕机，回来接着做完](../../own/x15/S33-bank-payout.md)。不管照哪页，任务本身必须能重跑（规则 8）。

## 框架固定的流程

它是一个任务监听器。开跑前拿任务名当角色、执行号当候选者去竞选，睡眠轮询直到有结果；没抢到就抛异常，任务启动失败。

<!-- src: spring-cloud-task/spring-cloud-task-core/src/main/java/org/springframework/cloud/task/configuration/SingleInstanceTaskListener.java:102-131 -->
```java
@BeforeTask
public void lockTask(TaskExecution taskExecution) {
	if (this.lockRegistry == null) {
		this.lockRegistry = getDefaultLockRegistry(taskExecution.getExecutionId());
	}
	this.lockRegistryLeaderInitiator = new LockRegistryLeaderInitiator(this.lockRegistry, new DefaultCandidate(
			String.valueOf(taskExecution.getExecutionId()), this.taskNameResolver.getTaskName()));
	this.lockRegistryLeaderInitiator.setApplicationEventPublisher(this.applicationEventPublisher);
	this.lockRegistryLeaderInitiator.setPublishFailedEvents(true);
	this.lockRegistryLeaderInitiator.start();
	while (!this.lockReady) {
		try {
			Thread.sleep(this.taskProperties.getSingleInstanceLockCheckInterval());
		}
		catch (InterruptedException ex) {
			logger.warn("Thread Sleep Failed", ex);
		}
		if (this.lockFailed) {
			String errorMessage = String.format("Task with name \"%s\" is already running.",
					this.taskNameResolver.getTaskName());
			try {
				this.lockRegistryLeaderInitiator.destroy();
			}
			catch (Exception exception) {
				throw new TaskExecutionException("Failed to destroy lock.", exception);
			}
			throw new TaskExecutionException(errorMessage);
		}
	}
}
```

监听器只认两种事件：拿到了、没拿到。任务跑起来以后占位还在不在，这个类里不处理。

<!-- src: spring-cloud-task/spring-cloud-task-core/src/main/java/org/springframework/cloud/task/configuration/SingleInstanceTaskListener.java:144-151 -->
```java
public void onApplicationEvent(ApplicationEvent applicationEvent) {
	if (applicationEvent instanceof OnGrantedEvent) {
		this.lockReady = true;
	}
	else if (applicationEvent instanceof OnFailedToAcquireMutexEvent) {
		this.lockFailed = true;
	}
}
```

有数据源时，占位记在 JDBC 锁表里，带有效期（按秒）。缺省值是整型最大值，约等于不过期。推断（过期判定在 Spring Integration 里）：进程被杀掉、没走到释放时，别人接不了手。要能接手就得自己把它配小。

<!-- src: spring-cloud-task/spring-cloud-task-core/src/main/java/org/springframework/cloud/task/configuration/SingleInstanceTaskListener.java:153-161 -->
```java
private LockRegistry getDefaultLockRegistry(long executionId) {
	DefaultLockRepository lockRepository = new DefaultLockRepository(this.dataSource, String.valueOf(executionId));
	lockRepository.setPrefix(this.taskProperties.getTablePrefix());
	lockRepository.setApplicationContext(this.applicationContext);
	lockRepository.afterPropertiesSet();
	lockRepository.setTransactionManager(this.platformTransactionManager);
	lockRepository.afterSingletonsInstantiated();
	return new JdbcLockRegistry(lockRepository, Duration.ofSeconds(this.taskProperties.getSingleInstanceLockTtl()));
}
```

释放挂在「结束」和「失败」两个回调上：

<!-- src: spring-cloud-task/spring-cloud-task-core/src/main/java/org/springframework/cloud/task/configuration/SingleInstanceTaskListener.java:133-141 -->
```java
@AfterTask
public void unlockTaskOnEnd(TaskExecution taskExecution) throws Exception {
	this.lockRegistryLeaderInitiator.destroy();
}

@FailedTask
public void unlockTaskOnError(TaskExecution taskExecution, Throwable throwable) throws Exception {
	this.lockRegistryLeaderInitiator.destroy();
}
```

这些回调和应用自己用 `@AfterTask`、`@FailedTask` 写的回调排在同一轮里调。方法的遍历顺序不保证；前面一个抛错，同一轮后面的就不调了。

<!-- src: spring-cloud-task/spring-cloud-task-core/src/main/java/org/springframework/cloud/task/listener/annotation/TaskListenerExecutor.java:81-104 -->
```java
private void executeTaskListener(TaskExecution taskExecution, Set<Method> methods,
		Map<Method, Set<Object>> instances) {
	for (Method method : methods) {
		for (Object instance : instances.get(method)) {
			try {
				method.invoke(instance, taskExecution);
			}
			catch (IllegalAccessException e) {
				throw new TaskExecutionException("@BeforeTask and @AfterTask annotated methods must be public.", e);
			}
			catch (InvocationTargetException e) {
				throw new TaskExecutionException(
						String.format("Failed to process @BeforeTask or @AfterTask" + " annotation because: %s",
								e.getTargetException().getMessage()),
						e);
			}
			catch (IllegalArgumentException e) {
				throw new TaskExecutionException(
						"taskExecution parameter " + "is required for @BeforeTask and @AfterTask annotated methods",
						e);
			}
		}
	}
}
```

## 实现者写什么

- 打开 `spring.cloud.task.single-instance-enabled=true`。互斥的范围是任务名。
- 要跨机器生效，得有任务数据源，占位才记在库里。锁表前缀沿用任务表的前缀。
- 按需配 `single-instance-lock-ttl`（锁有效期，单位是秒）和 `single-instance-lock-check-interval`（轮询间隔，缺省 500 毫秒）。
- 业务代码不用写抢和放。

## 写错了谁来拦

- 抢不到：运行时抛 `TaskExecutionException`，这次任务失败，不排队。
- 别的 `@BeforeTask` 方法出错，抛的也是这个类型。调度方只能看消息里有没有 `is already running`，分不清时按失败处理。自己写要给「没抢到」单独的类型（规则 2）。
- 等结果的循环没有总时限。
- 有效期配得比任务短还是长，没人校验。
- 任务名取错没人拦：两个不同任务同名会互相挡；同一任务各台名字不同就谁也挡不住。

## 照着写

### 规则

1. 占位是共享存储里一个名字一行（持有者、代次、到期时间），抢、续、放各是一次带条件的写入。首次代次是 1，每换一次持有者加 1，永不回退。时间一律用存储的时钟。检查：两台同时抢恰好一台成功；释放后再抢，代次是上一次加 1。
2. 占不到当场抛 `AlreadyRunning`，不排队；其他异常都算失败。抢占时存储出错，这次不跑。检查：调度方按异常类型能分清「没抢到」「超时停止」「占位丢了」「跑失败」。
3. 启动时校验：存储跨机器共享；租期有限（这里不超过 10 分钟）；续期间隔不超过租期三分之一；余量不大于「租期减两个续期间隔」；有最长运行时长。检查：换成内存存储或租期配成无限大，起不来。
4. 占位过期不等于原来那台停了，接手前先定用哪种做法。默认用（a）：对自己库的**每一次**写入（记账、改状态、记完成）都在同一事务里核对代次，接手方开工前先把门槛抬到自己的代次。检查：让旧的那台卡住再醒来，它一个字都写不进去。
   - （a）放行短暂并存，旧的写不进。代价：写入的那个库必须能做这个核对；旧的那台仍在白白计算；库外的动作挡不住（规则 6）。
   - （b）持有方自己守时（规则 5）。代价：网络抖一下，好好的任务也会停。它挡不住检查之后、写入之前的长暂停，只能和（a）一起用，不能代替。
   - （c）要求「确认原来那台真的停了才接手」：占位做不到，要靠运维平台。代价：要接平台接口；那台机器失联时没人接手，只能等人处理。
     - 前提：每次运行是独立的进程或容器；持有者编号里带平台认得的运行标识（进程号要连机器名、容器号、作业实例号），精确到一次尝试，平台重试要换新的。常驻服务里的定时任务不能用（c）。
     - 过期的占位一律问平台，回三种：「已结束」（进程确实已经没了，不用杀；释放失败、抢占结果不明留下的占位走这条）、「已杀掉」（还在跑，杀了并看着它退出）、「确认不了」（问不到、查无记录、节点失联）。前两种才接手，第三种不接手、告警。「进程确实没了」是对平台的要求，不是它天然保证的，接之前自己向平台确认；节点失联后只是被标成失败的作业，进程可能还在，按「确认不了」算。
5. 持有方自己停手：续期回「不是你的」，或离上次续成已超过「租期减余量」，不再开始新的一批。超过最长运行时长也停，停止续期，报「超时停止」而不是「续期没成」。停手只发生在批与批之间，单批加一次写入超时要短于余量。检查：断开存储，下一批前任务在租期到之前退出；超时的日志写的是超时。
6. 代次只管得住核对它的写入。调外部接口（打款、发通知）核对不了代次，必须带幂等号：按业务单据定，两台算出来是同一个。对方不支持按幂等号去重的，这类动作不放进这种任务。检查：同一批跑两遍，对方只认一次。
7. 每次占位用一个新的持有者编号；续期和释放要编号、代次都对上。释放放在 `finally`，释放失败只记日志，不盖掉原来的异常。检查：旧持有者调释放，新占位还在；让任务抛错，占位立刻可抢。
8. 任务要能重跑：定时反复触发；要做哪些按「账期」从账本里取，不按「今天」推一天：先补没记完成的账期，早的先做，整天没跑过的也算；按批记进度，接手方只做没记完的批；每批幂等。检查：跑到一半杀进程、过了零点才接手，原来那个账期和过零点后新到期的账期都做完，账不重复。

### 骨架

示意，已编译（Java 21）。用内存里的假存储、假账本、假平台跑过（时间缩到毫秒级）：正常跑完、两个线程同时抢、抢占出错、配置不对、续期报错、续期挂住、超时停止、卡住的旧持有者醒来被拒、释放失败、模拟进程被杀后接手、任务抛 `Error`、补两个没做完的账期；积压 20 个账期分多次补完、同一账期两台各做一半、补到一半占位丢了下次接着；做法（c）的没人占、占着没过期、平台回三种结果、平台接口抛错、确认得慢、确认期间被第三台抢走、编号里没有运行标识。删掉分隔线以下、删掉 `Notifier` 都能编译。`App.start` 只跑了第一次触发。没接真数据库和真运维平台。

#### 骨架分几块，哪些能省

做法（a）是 `ReconLedger` 的代次核对，（b）是 `Lease` 和续期；（c）在（a）（b）之上再加分隔线以下那段。

| 块（类名） | 管哪几条规则 | 能不能省 |
|---|---|---|
| `LeaseTimes`、`Lease` | 3、5 | 不能 |
| `LockStore`、`Acquirer`、`Exclusive` | 1、2、3、7 | 不能 |
| `ReconLedger`、`NightlyRecon` | 4、5、8 | 不能（换成你的任务和账本） |
| `Notifier` | 6 | 任务不调库外接口时省，连同 `send` 那行和各处 `notifier` 参数 |
| `App` | 2、8 | 用（c）时省，换 `OneShotApp` |
| 分隔线以下：`ConfirmingStore`、`Platform`、`ConfirmedTakeover`、`OneShotApp` 等 | 4（c） | 只要（a）加（b）时整段删掉 |

<!-- skel -->
```java
import java.time.*;
import java.util.*;
import java.util.concurrent.*;
import java.util.function.*;

record LeaseTimes(Duration ttl, Duration beat, Duration margin, Duration maxRun) {
    LeaseTimes {   // 规则 3
        if (beat.toMillis() < 1 || margin.toMillis() < 1 || ttl.compareTo(beat.multipliedBy(3)) < 0
                || margin.compareTo(ttl.minus(beat.multipliedBy(2))) > 0
                || ttl.compareTo(Duration.ofMinutes(10)) > 0 || maxRun.compareTo(ttl) < 0)
            throw new IllegalStateException("占位时间配得不对");
    }
    static LeaseTimes sample() {   // 示意值
        return new LeaseTimes(Duration.ofSeconds(60), Duration.ofSeconds(15),
                Duration.ofSeconds(15), Duration.ofHours(2));
    }
}
/** 数据库或协调服务。行是 (name, owner, token, expires_at)，一个名字一行，永不删。
    now 一律是存储自己的时间；每个操作是一条原子语句，调用自带超时。 */
interface LockStore {
    boolean sharedAcrossHosts();
    // 规则 1：没有行：插入 token=1。owner 为空或 expires_at<=now：换成新 owner，token=token+1。
    // 两种都置 expires_at=now+ttl 并返回 token；其余（含插入撞键）返回空。
    OptionalLong tryAcquire(String name, String owner, Duration ttl);
    // 规则 7：where name,owner,token 都对上 且 expires_at>now：expires_at=now+ttl。过期了续不回来。
    boolean renew(String name, String owner, long token, Duration ttl);
    // 规则 7：where name,owner,token 都对上：owner=null，expires_at=now，token 不动。对不上什么也不做。
    void release(String name, String owner, long token);
}
class AlreadyRunning extends RuntimeException { AlreadyRunning(String n) { super("已经在跑: " + n); } }
class LeaseLost extends RuntimeException { LeaseLost() { super("占位丢了或续期没跟上，停手"); } }
class TimedOut extends RuntimeException { TimedOut() { super("超过最长运行时长，超时停止"); } }
class Fenced extends RuntimeException { Fenced() { super("代次旧了，已被接手，没有写入"); } }
record Acquired(long token, long sentAt) {}   // sentAt：抢成的那次调用发出前的 System.nanoTime()，守时从它起算
interface Acquirer { Acquired acquire(String name, String owner, Duration ttl); }   // 占不到抛 AlreadyRunning

final class Lease {
    final long token;
    private final long startedAt, safeNanos, maxRunNanos;
    private volatile long renewedAt;
    private volatile boolean lost;
    Lease(long token, long startedAt, LeaseTimes t) {
        this.token = token; this.startedAt = startedAt; renewedAt = startedAt;
        safeNanos = t.ttl().minus(t.margin()).toNanos(); maxRunNanos = t.maxRun().toNanos();
    }
    boolean overtime() { return System.nanoTime() - startedAt >= maxRunNanos; }
    boolean lost() {   // 规则 5：一旦判丢就不再翻回来
        if (System.nanoTime() - renewedAt >= safeNanos) lost = true;
        return lost;
    }
    void renewed(long at) { renewedAt = at; }
    void drop() { lost = true; }
    void check() {     // 规则 5：先看超时，免得报成续期问题
        if (overtime()) throw new TimedOut();
        if (lost()) throw new LeaseLost();
    }
}
final class Exclusive {
    private final LockStore store;
    private final LeaseTimes times;
    private final ScheduledExecutorService renewer;
    private final Acquirer acquirer;
    private final Supplier<String> newOwner;
    Exclusive(LockStore store, LeaseTimes times, ScheduledExecutorService renewer) {   // 做法（a）+（b）：过期即可抢
        this(store, times, renewer, (name, owner, ttl) -> {
            long sentAt = System.nanoTime();
            OptionalLong got = store.tryAcquire(name, owner, ttl);   // 规则 2：出错直接抛出
            if (got.isEmpty()) throw new AlreadyRunning(name);       // 规则 2：不等
            return new Acquired(got.getAsLong(), sentAt);
        }, () -> UUID.randomUUID().toString());
    }
    Exclusive(LockStore store, LeaseTimes times, ScheduledExecutorService renewer,
            Acquirer acquirer, Supplier<String> newOwner) {
        if (!store.sharedAcrossHosts()) throw new IllegalStateException("占位存储不跨机器");   // 规则 3
        this.store = store; this.times = times; this.renewer = renewer;
        this.acquirer = acquirer; this.newOwner = newOwner;
    }
    void run(String name, Consumer<Lease> work) {
        String owner = newOwner.get();   // 规则 7：每次一个新编号
        Acquired got = acquirer.acquire(name, owner, times.ttl());
        Lease lease = new Lease(got.token(), got.sentAt(), times);
        ScheduledFuture<?> beat = null;
        try {
            long ms = times.beat().toMillis();
            beat = renewer.scheduleWithFixedDelay(() -> keep(name, owner, lease), ms, ms, TimeUnit.MILLISECONDS);
            work.accept(lease);
        } finally {   // 规则 7
            if (beat != null) beat.cancel(false);
            try { store.release(name, owner, lease.token); }
            catch (Throwable e) { System.err.println("释放失败，等它过期 " + name + " " + e); }
        }
    }
    private void keep(String name, String owner, Lease lease) {
        try {
            if (lease.lost()) return;
            if (lease.overtime()) {   // 规则 5：不再续，卡住的任务也会被别人接手
                lease.drop();
                System.err.println("超过最长运行时长，停止续期 " + name);
                return;
            }
            long before = System.nanoTime();
            if (store.renew(name, owner, lease.token, times.ttl())) lease.renewed(before);
            else { lease.drop(); System.err.println("占位已经不是自己的 " + name); }
        } catch (Throwable e) {   // 吞住，定时续期不能停
            System.err.println("续期没成 " + name + " " + e);
        }
    }
}
/** 自己的库。三个写方法在同一事务里先锁住本任务的门槛行：token 比门槛小就抛 Fenced，什么也不写。 */
interface ReconLedger {
    void raiseFence(String task, long token);      // 通过后门槛 = token
    // 规则 8：从上线日到 through（含）还没记完成的账期，早的在前。按日历推，整天没跑过的也要在内；数据没到齐的不给
    List<String> openDays(String through);
    List<String> pending(String day);              // 只给还没记完的批
    void saveBatch(String day, String batch, long token);   // 结果和「这批做完」同一事务
    void markFinished(String day, long token);
}
/** 库外的接口：核对不了代次，靠对方按幂等号去重。 */
interface Notifier { void send(String idempotencyKey, String text); }

/** 调用方。 */
record NightlyRecon(Exclusive exclusive, ReconLedger ledger, Notifier notifier) {
    void run(String through) {   // through：到期该对完的最后一个账期
        exclusive.run("nightly-recon", lease -> {
            ledger.raiseFence("nightly-recon", lease.token);   // 规则 4
            for (String day : ledger.openDays(through)) {      // 规则 8：先补早的账期
                for (String batch : ledger.pending(day)) {     // 规则 8
                    lease.check();                             // 规则 5
                    // 规则 6：幂等号只由账期和批次决定。先发后记，中途挂了重发也只算一次
                    notifier.send("recon:" + day + ":" + batch, "对账结果 " + day + " " + batch);
                    ledger.saveBatch(day, batch, lease.token);   // 规则 4、8
                }
                lease.check();
                ledger.markFinished(day, lease.token);         // 规则 4
            }
        });
    }
}
/** 装配：常驻服务里挂定时器，做法（a）+（b）。 */
final class App {
    static void start(LockStore store, ReconLedger ledger, Notifier notifier,
            ScheduledExecutorService renewer, ScheduledExecutorService timer) {
        NightlyRecon job = new NightlyRecon(new Exclusive(store, LeaseTimes.sample(), renewer), ledger, notifier);
        timer.scheduleWithFixedDelay(() -> {   // 规则 8：每 5 分钟试一次，挂掉的那次有人接
            try { job.run(LocalDate.now().minusDays(1).toString()); }   // 时区按业务定
            catch (AlreadyRunning e) { System.out.println(e.getMessage()); }   // 规则 2：正常情况
            catch (TimedOut e) { System.err.println("超时停止，下次接着做"); }
            catch (LeaseLost | Fenced e) { System.err.println(e.getMessage()); }
            catch (Throwable e) { System.err.println("对账失败，下次再来 " + e); }
        }, 0, 5, TimeUnit.MINUTES);
    }
}

// ===== 以下只给做法（c）用，不用就从这行删到末尾 =====
record Holder(String owner, long token) {}
interface ConfirmingStore extends LockStore {   // 同一张表
    // 只在没有行或 owner 为空时成功；过期了但没释放的，不成功。代次算法同 tryAcquire
    OptionalLong tryAcquireReleased(String name, String owner, Duration ttl);
    Optional<Holder> expiredHolder(String name);   // owner 非空且 expires_at<=now
}
enum RunState { ENDED, KILLED, UNKNOWN }   // 已结束、已杀掉、确认不了
/** 运维平台。进程确实已经没了回 ENDED，不动它（作业状态写着失败不一定够）；还在跑就杀，看到它退出才回 KILLED；
    问不到、查无记录、节点失联回 UNKNOWN。调用自带超时。 */
interface Platform { RunState killAndConfirm(String runId); }
class NotConfirmed extends RuntimeException {
    NotConfirmed(String owner, Throwable cause) { super("确认不了已停，不接手 " + owner, cause); }
}
record ConfirmedTakeover(ConfirmingStore store, Platform platform) implements Acquirer {
    public Acquired acquire(String name, String owner, Duration ttl) {
        long sentAt = System.nanoTime();
        OptionalLong got = store.tryAcquireReleased(name, owner, ttl);
        if (got.isPresent()) return new Acquired(got.getAsLong(), sentAt);
        Holder old = store.expiredHolder(name).orElseThrow(() -> new AlreadyRunning(name));
        RunState state;   // 规则 4（c）：过期不等于停了，先问平台
        try { state = platform.killAndConfirm(old.owner().substring(0, old.owner().lastIndexOf('#'))); }
        catch (RuntimeException e) { throw new NotConfirmed(old.owner(), e); }   // 接口出错也算确认不了
        if (state != RunState.ENDED && state != RunState.KILLED) throw new NotConfirmed(old.owner(), null);
        store.release(name, old.owner(), old.token());   // 代它释放，带它的编号和代次
        long again = System.nanoTime();   // 杀进程可能花很久，守时的起点要在它之后
        long token = store.tryAcquireReleased(name, owner, ttl).orElseThrow(() -> new AlreadyRunning(name));
        return new Acquired(token, again);
    }
}
/** 做法（c）的装配：定时器或作业平台定时拉起新进程（规则 8），调一次就退出。
    返回或抛错后要关掉 renewer，否则它的线程让进程退不出。 */
final class OneShotApp {
    static void runOnce(String runId, ConfirmingStore store, Platform platform, ReconLedger ledger,
            Notifier notifier, ScheduledExecutorService renewer, Consumer<String> alert) {
        if (runId == null || runId.isBlank())   // 规则 4（c）：没有运行标识就用不了
            throw new IllegalStateException("拿不到运行标识");
        Exclusive exclusive = new Exclusive(store, LeaseTimes.sample(), renewer,
                new ConfirmedTakeover(store, platform), () -> runId + "#" + UUID.randomUUID());
        try { new NightlyRecon(exclusive, ledger, notifier).run(LocalDate.now().minusDays(1).toString()); }
        catch (AlreadyRunning e) { System.out.println(e.getMessage()); }   // 规则 2：正常情况
        catch (Throwable e) { alert.accept(e.toString()); throw e; }       // NotConfirmed 也到这里
    }
}
```

`renewer` 要单独一个线程池，不和跑任务的线程共用，否则续不了期。

### 边界情况

- 空输入或 null：账期没有批次就直接记完成，所以数据没到齐的账期不能放进 `openDays`；`openDays`、`pending` 没东西返回空表，不返回 null。
- 重复或重入：同一进程再抢同一个名字也会失败，不可重入。做完的账期不在 `openDays` 里。从（a）换到（c）时，旧编号（不带 `#`）留下的过期占位会判确认不了，要手工清。
- 并发：只靠存储的条件写入分胜负，各台之间不比本地时钟。
- 失败或结果不明：抢占超时按失败，若实际写成了，做法（a）等它过期。续期超时不改本地时间点。释放失败等过期。
- 时间上限：60 秒租期、15 秒续期、15 秒余量、最长 2 小时、5 分钟触发一次都是示意值。做法（a）挂掉后最多约 6 分钟有人接手。
- 长时间运行：超过最长运行时长，任务在批间停下并放掉占位，下次从没做的批接着做；积压很多天也是这样，一次补多少不设账期上限。若某一批卡死停不下来，续期已停，租期到后别人接手；旧线程醒来写库会被代次挡住，它正在调的外部接口靠幂等号。做法（c）下它进程还在，要平台杀掉才换人。
- 每批里的库调用和外部调用都要自带超时，骨架的接口只在注释里约定。
- 幂等号要在对方保留去重记录的期限内重发才有用，隔得更久的补跑要先查对方。
- 跨过零点、前一天没做完：下次触发由 `openDays` 带出来，先补它。某个账期一直失败会挡住后面的，告警后人工处理。批内部做到一半要接着做（改库加调外部系统），照[批量打款](../../own/x15/S33-bank-payout.md)。

### 和规格卡不一样的地方

- 规格卡硬规则 7 说的超时是占用时限，租期过期是另一回事（硬规则 9）：续约停了、租期过了，别人可以接手（R13）。本页默认做法（a）就是这样，旧的那台靠代次挡住写入。必须确认停了才接手的，用做法（c）。
- 规格卡第 2 节要求占用时限只管告警，到了照样续。本页规则 5 超过最长运行时长就停止续期。照本页，理由：某一批卡死停不下来时，一直续就永远没人接手；旧的写不进库（代次），库外调用带幂等号。这两样做不到的，听规格卡。
- 规格卡第 5 节要求单次续约时限短于续约间隔，启动时查。本页只在 `LockStore` 的注释里说调用自带超时，没有配这个数。听规格卡。
- 本页规则 6、8（库外调用带幂等号、任务能重跑）规格卡硬规则里没有。照本页，理由：旧的那台可能还在跑，接手的要从没做完的地方接着做。
- 框架的有效期缺省约等于不过期，释放靠结束和失败回调。规格卡 R13 要求占位带租期和持有者编号，活跑多久就续多久。听规格卡（本页规则 3、5、7）。
- 框架抢不到时抛 `TaskExecutionException`，别的开跑前回调出错也是这个类型。规格卡 R11 要求专门的异常。听规格卡（本页规则 2）。
