# 几台里选一台当主，续不上就停手（*LeaderElectionInitiator）

[← 返回](README.md) · [规格卡](../../../shapes/S37-heartbeat-lease.md) · 实例 [`Z20-08`](cases/Z20-08.md)，部分 · [直接看「照着写」](#照着写)

缺什么：框架固定的是选主的外壳（就绪后参选、得失发事件、结束后重选、停机取消）。抢占、续约、判过期在 Kubernetes 客户端库里，不在本仓库。骨架用一个「共享存储」接口把这一半补上了。

**先记住一条**：带有效期的租约**不能证明**原来的主已经停了。它卡住、长暂停、断网时，租约照样过期，别人接上，两台会同时在干。靠代次和幂等号兜住（规则 5）。

## 什么时候照它写

进程常驻，几台里同一时刻只让一台当主，一直占着这个身份循环干活；主挂了别的顶上。业务例子：几台结算节点里只有一台做派单、月结调度。
什么时候别用：任务到点才启动、跑完就放，后来的直接失败，照 [部署几台，同名任务同时只许一台跑](../x13/NEW-one-per-name.md)。只是让中心知道自己活着、被摘了重新登记，照 [登记后定时续约](S37-register-and-renew.md)。

## 框架固定的流程

启动时另开单线程：可选地等本机 Pod 就绪（缺省等），就绪了才参选，不拖住应用启动。就绪检查抛异常只记日志，这台从此不参选。

<!-- src: spring-cloud-kubernetes/spring-cloud-kubernetes-client-leader/src/main/java/org/springframework/cloud/kubernetes/client/leader/election/KubernetesClientLeaderElectionInitiator.java:109-125 -->
```java
// wait in a different thread until the pod is ready
// and don't block the main application from starting
podReadyWaitingExecutor.execute(() -> {
	try {
		if (waitForPodReady) {
			CompletableFuture<?> ready = attachReadinessLoggerPipeline(podReadyFuture, candidateIdentity);
			blockReadinessCheck(ready);
			startLeaderElection();
		}
		else {
			startLeaderElection();
		}
	}
	catch (Exception e) {
		LOG.error(e, () -> "failure : " + e.getMessage());
	}
});
```

当上、丢掉、看到换了主时，框架的回调只做两件事：记日志；`publishEvents` 开着（缺省开）就发应用事件。关掉它，这几个事件都不发。监听按 Spring 的缺省在发事件的线程上同步执行（`SimpleApplicationEventMulticaster` 没配执行器时）；这个线程是哪一个、监听跑久了会不会耽误续约，由客户端库决定（推断）。

<!-- src: spring-cloud-kubernetes/spring-cloud-kubernetes-commons/src/main/java/org/springframework/cloud/kubernetes/commons/leader/election/LeaderElectionCallbacks.java:54-74 -->
```java
@Bean
public final Runnable onStartLeadingCallback(ApplicationEventPublisher applicationEventPublisher,
		String candidateIdentity, LeaderElectionProperties properties) {
	return () -> {
		LOG.info(() -> candidateIdentity + " is now a leader");
		if (properties.publishEvents()) {
			applicationEventPublisher.publishEvent(new StartLeadingEvent(candidateIdentity));
		}
	};
}

@Bean
public final Runnable onStopLeadingCallback(ApplicationEventPublisher applicationEventPublisher,
		String candidateIdentity, LeaderElectionProperties properties) {
	return () -> {
		LOG.info(() -> "id : " + candidateIdentity + " stopped being a leader");
		if (properties.publishEvents()) {
			applicationEventPublisher.publishEvent(new StopLeadingEvent(candidateIdentity));
		}
	};
}
```

官方客户端版：选举返回后，停机中就结束；启动阶段出错（如权限不够）也结束，**不再重试**；其余情况歇一会儿重新参选。

<!-- src: spring-cloud-kubernetes/spring-cloud-kubernetes-client-leader/src/main/java/org/springframework/cloud/kubernetes/client/leader/election/KubernetesClientLeaderElectionInitiator.java:176-189 -->
```java
if (shutDownCalled) {
	LOG.debug(() -> "leadership terminated for : " + candidateIdentity);
	return;
}

if (failedDuringStartup) {
	LOG.error(() -> "leadership failed during startup for : " + candidateIdentity);
	return;
}

// as soon as leader election is over, re-start it
LOG.debug(() -> "will re-start leader election for : " + candidateIdentity);
sleep(leaderElectionProperties);
podReadyWaitingExecutor.execute(this::startLeaderElection);
```

fabric8 版不同：被取消就结束；出错时看 `restartOnFailure`（缺省重来）；正常结束直接重新参选。

停机：取消就绪等待，关执行器，再取消选举的 future。源码注释说取消是为了把手里的锁放掉。

<!-- src: spring-cloud-kubernetes/spring-cloud-kubernetes-fabric8-leader/src/main/java/org/springframework/cloud/kubernetes/fabric8/leader/election/Fabric8LeaderElectionInitiator.java:123-145 -->
```java
@PreDestroy
void preDestroy() {
	LOG.info(() -> "preDestroy called on the leader initiator : " + candidateIdentity);

	if (podReadyFuture != null && !podReadyFuture.isDone()) {
		// if the task is not running, this has no effect.
		// if the task is running, calling this will also make sure
		// that the caching executor will shut down too.
		LOG.debug(() -> "podReadyFuture will be canceled for : " + candidateIdentity);
		podReadyFuture.cancel(true);
	}

	if (!podReadyWaitingExecutor.isShutdown()) {
		shutDownExecutor(podReadyWaitingExecutor, candidateIdentity);
	}

	if (leaderFuture != null) {
		// needed to release the lock, in case we are holding it.
		// fabric8 internally expects this one to be called
		LOG.debug(() -> "leaderFuture will be canceled for : " + candidateIdentity);
		leaderFuture.cancel(true);
	}
}
```

官方客户端版停机时关掉选举器（`leaderElector.close()`）；租约会不会让出去由客户端库决定，本仓库看不出。

## 实现者写什么

打开 `spring.cloud.kubernetes.leader.election.enabled=true`（要跑在 Kubernetes 上）。监听 `StartLeadingEvent` 开始干活、`StopLeadingEvent` 停手、`NewLeaderEvent` 知道现在谁是主；配租期、续约期限、重试间隔（缺省 15、10、2 秒）和锁名。活怎么启停、写入怎么拦住旧主，框架不管。

## 写错了谁来拦

- 续约期限、租期之间的关系由客户端库检查（推断，代码不在本仓库）。
- 就绪检查抛异常、官方客户端版启动阶段参选失败：应用照常运行，只是这台不再参选。框架只记日志，不让应用失败。
- 旧主醒来继续写：框架发的这几个事件只带候选者编号，没有代次可给写入处核对。

## 照着写

### 规则

1. 租约是共享存储里一个名字一行（持有者、代次、到期时间），抢、续、让出各是一次带条件的写入；首次代次是 1，每换一次持有者加 1，永不回退；时间用存储的时钟。启动时校验：存储跨机器；租期不超过 2 分钟；续约间隔不超过租期三分之一；余量不大于「租期减两个续约间隔」。检查：两台同时抢恰好一台成功；换成内存存储或配错时长，起不来。
2. 依赖都通了才参选。抢不到是正常情况；存储出错、就绪检查出错只记错误日志，下一轮接着试，启动阶段也不放弃；当主期间不就绪了就结束这一任。检查：让抢占先抛两次错，之后照样能当上。
3. 当上才启动活，先把库里的代次门槛抬到自己的代次再开工；没当上什么都不做。检查：备用节点对账本的写入次数是 0。
4. 主定时续约，续约抛错不能让定时停掉。续约回「不是你的」，或离最后一次续成的**发出时刻**超过「租期减余量」，这一任作废且不再翻回来，不开始新的活。业务代码问当前这一任还算不算数，不自己记一个由事件翻转的布尔值。检查：断开存储或让续约挂住，租期到之前本机已经停手。
5. 对自己库的每一次写入，在同一事务里核对代次，只认最新的；调外部接口带按业务单据定的幂等号，对方不支持去重的动作不放进这种活。停手检查只发生在两件之间，单件加一次写入要短于余量。检查：旧主卡住再醒来，账本一个字写不进去；同一批派两次，对方只认一次。
6. 丢了或停机时先停活，停干净了才让出租约；停活的方法抛错就记错误日志、不让出，等它过期。不让出只是把接手推迟到租期到，给没停下的活多留一点时间；到期照样有人接上，所以这条代替不了规则 5。检查：让停活抛错，租约没被让出。
7. 一任结束后隔一会儿重新参选，用新的持有者编号；活里抛的任何错都结束这一任，但不能让参选循环退出。检查：丢掉之后恢复存储，同一台能再当上，代次比上一任大。
8. 停机时手上这件做完就不开下一件，主动停活、让出，之后不再参选；等不到停干净就停止续约。检查：主停机后，备用节点在一个重试间隔左右当上，不用等租期到。

### 骨架

示意，已编译（Java 21）。用内存里的假存储和假账本跑过（时间缩到毫秒级，`App.start` 按页里的秒级数值跑）：两台同时抢、备用节点不写、抢占先抛错后当上、没就绪和就绪检查抛错不参选、续约抛错和续约挂住时自己停手、丢了重新当上且代次变大、旧代次写入被拒、长的一轮中途停机、停机让出后另一台接上、停活抛错和让出失败、活里抛 `Error` 或留下中断标记、配错起不来。没接真数据库或协调服务。

<!-- skel -->
```java
import java.time.*;
import java.util.*;
import java.util.concurrent.*;
import java.util.function.BooleanSupplier;

record ElectionTimes(Duration ttl, Duration beat, Duration margin, Duration rejoin, Duration round) {
    ElectionTimes {   // 规则 1：装配时校验
        if (beat.toMillis() < 1 || margin.toMillis() < 1 || rejoin.toMillis() < 1 || round.toMillis() < 1
                || ttl.compareTo(beat.multipliedBy(3)) < 0
                || margin.compareTo(ttl.minus(beat.multipliedBy(2))) > 0
                || ttl.compareTo(Duration.ofMinutes(2)) > 0)
            throw new IllegalStateException("租期配得不对");
    }
}
/** 数据库或协调服务。行是 (name, owner, token, expires_at)，一个名字一行，永不删。
    now 一律是存储自己的时间；每个操作是一条原子语句，调用自带超时。 */
interface LockStore {
    boolean sharedAcrossHosts();
    // 规则 1：没有行：插入 token=1。owner 为空或 expires_at<=now：换成新 owner，token=token+1。
    // 两种都置 expires_at=now+ttl 并返回 token；其余（含插入撞键）返回空。
    OptionalLong tryAcquire(String name, String owner, Duration ttl);
    // where name,owner,token 都对上 且 expires_at>now 才续。过期了续不回来。
    boolean renew(String name, String owner, long token, Duration ttl);
    // where name,owner,token 都对上：owner=null，expires_at=now，token 不动。
    void release(String name, String owner, long token);
}
class LeaseLost extends RuntimeException { LeaseLost() { super("租约丢了或续期没跟上，停手"); } }
class Fenced extends RuntimeException { Fenced() { super("代次旧了，已换主，没有写入"); } }
class ShuttingDown extends RuntimeException { ShuttingDown() { super("停机中，不开下一件"); } }

final class Term {   // 一次当主。丢了就作废，下次当选是一个新的 Term
    final long token;
    private final long safeNanos;
    private volatile long renewedAt;
    private volatile boolean over;
    private final BooleanSupplier closing;
    Term(long token, long sentAt, ElectionTimes t, BooleanSupplier closing) {
        this.token = token; renewedAt = sentAt; safeNanos = t.ttl().minus(t.margin()).toNanos();
        this.closing = closing;
    }
    boolean valid() {   // 规则 4：从最后一次续成的发出时刻算；一旦判丢不再翻回来
        if (System.nanoTime() - renewedAt >= safeNanos) over = true;
        return !over;
    }
    void check() {
        if (!valid()) throw new LeaseLost();
        if (closing.getAsBoolean()) throw new ShuttingDown();   // 规则 8：手上这件做完就停
    }
    void renewed(long sentAt) { renewedAt = sentAt; }
    void end() { over = true; }
}
/** 当主期间才干的活。 */
interface Duty {
    void start(Term term) throws Exception;
    void round(Term term) throws Exception;   // 干一轮；每开始一件前 term.check()，丢了或停机都会抛
    void stop() throws Exception;             // 正常返回表示自己起的线程、定时器都停了
}

final class Elector implements AutoCloseable {
    private final LockStore store;
    private final String name, instance;
    private final ElectionTimes times;
    private final BooleanSupplier ready;
    private final Duty duty;
    private final ScheduledExecutorService renewer = Executors.newSingleThreadScheduledExecutor();
    private final CountDownLatch closing = new CountDownLatch(1);
    private final Thread loop = Thread.ofPlatform().name("elector").unstarted(this::campaign);

    Elector(LockStore store, String name, String instance, ElectionTimes times, BooleanSupplier ready, Duty duty) {
        if (!store.sharedAcrossHosts()) throw new IllegalStateException("租约存储不跨机器");   // 规则 1
        this.store = store; this.name = name; this.instance = instance;
        this.times = times; this.ready = ready; this.duty = duty;
    }
    void start() { loop.start(); }
    private boolean closed() { return closing.getCount() == 0; }
    private void pause(Duration d) {   // 停机时立刻醒
        try { closing.await(d.toMillis(), TimeUnit.MILLISECONDS); }
        catch (InterruptedException e) {   // 规则 7：叫停只走 close()；活里残留的中断标记不能让参选停掉
            System.err.println("忽略中断 " + e);
        }
    }
    private boolean isReady() {
        try { return ready.getAsBoolean(); }
        catch (RuntimeException e) { System.err.println("ERROR 就绪检查出错 " + e); return false; }
    }
    private void campaign() {
        while (!closed()) {
            // 规则 7：出什么错都不退出循环
            try { if (isReady()) serveOneTerm(); }   // 规则 2：就绪了才参选
            catch (LeaseLost | Fenced | ShuttingDown e) { System.err.println(e.getMessage()); }
            catch (Throwable e) { System.err.println("ERROR 参选或当主出错 " + e); }
            pause(times.rejoin());                   // 规则 7：隔一会儿再来
        }
    }
    private void serveOneTerm() throws Exception {
        String owner = instance + "/" + UUID.randomUUID();   // 规则 7：每次参选换编号
        long sentAt = System.nanoTime();
        OptionalLong got = store.tryAcquire(name, owner, times.ttl());
        if (got.isEmpty()) return;                           // 规则 2：别人是主，不算错
        Term term = new Term(got.getAsLong(), sentAt, times, this::closed);
        ScheduledFuture<?> beat = null;
        boolean stopped = true;
        try {
            long ms = times.beat().toMillis();
            beat = renewer.scheduleWithFixedDelay(() -> keep(owner, term), ms, ms, TimeUnit.MILLISECONDS);
            try {
                stopped = false;
                duty.start(term);                            // 规则 3：当上才启动
                while (!closed() && isReady() && term.valid()) {
                    duty.round(term);
                    pause(times.round());
                }
            } finally {
                try {
                    duty.stop();                             // 规则 6：先停活（停的时候照常续）
                    stopped = true;
                } catch (Throwable e) {                      // 只记下来，不盖掉原来的异常
                    System.err.println("ERROR 停活失败，不让出租约 " + e);
                }
            }
        } finally {
            term.end();
            if (beat != null) beat.cancel(false);
            if (stopped) {   // 规则 6、8：停干净了才让出；停不干净就等它过期
                try { store.release(name, owner, term.token); }
                catch (RuntimeException e) { System.err.println("让出失败，等它过期 " + e); }
            }
        }
    }
    private void keep(String owner, Term term) {
        try {
            if (!term.valid()) return;
            long sentAt = System.nanoTime();
            if (store.renew(name, owner, term.token, times.ttl())) term.renewed(sentAt);
            else { term.end(); System.err.println("租约已经不是自己的"); }
        } catch (Throwable e) {   // 规则 4：异常不能让续约停掉
            System.err.println("续约没成 " + e);
        }
    }
    public void close() {   // 规则 8：叫停、等循环自己停活和让出；之后不再参选
        closing.countDown();
        try { loop.join(Duration.ofSeconds(30)); }
        catch (InterruptedException e) { Thread.currentThread().interrupt(); }
        renewer.shutdownNow();   // 到时限还没停完：不再续，等过期
    }
}

/** 自己的库。两个写方法在同一事务里先锁住本任务的门槛行：token 比门槛小就抛 Fenced，什么也不写。 */
interface SettleLedger {
    void raiseFence(String task, long token);      // 通过后门槛 = token
    List<String> pending();                        // 还没派出去的结算批次
    void markDispatched(String batch, long token);
}
/** 库外的接口：核对不了代次，靠对方按幂等号去重。 */
interface Workers { void dispatch(String idempotencyKey, String batch); }

/** 调用方：派单。只有一台结算节点在跑它。 */
record SettleDispatch(SettleLedger ledger, Workers workers) implements Duty {
    public void start(Term term) { ledger.raiseFence("settle-scheduler", term.token); }   // 规则 3、5
    public void round(Term term) {
        for (String batch : ledger.pending()) {
            term.check();                                  // 规则 4、8：丢了或停机就不开下一件
            workers.dispatch("settle:" + batch, batch);    // 规则 5：幂等号按业务单据定
            ledger.markDispatched(batch, term.token);      // 规则 5：写库核对代次
        }
    }
    public void stop() { }   // 这个活没起自己的线程；起了的话在这里停掉并等它结束
}
/** 装配。 */
final class App {
    static Elector start(LockStore store, SettleLedger ledger, Workers workers,
            String instance, BooleanSupplier ready) {
        ElectionTimes times = new ElectionTimes(Duration.ofSeconds(15), Duration.ofSeconds(2),
                Duration.ofSeconds(5), Duration.ofSeconds(3), Duration.ofSeconds(1));
        Elector elector = new Elector(store, "settle-scheduler", instance, times, ready,
                new SettleDispatch(ledger, workers));
        Runtime.getRuntime().addShutdownHook(new Thread(elector::close));   // 规则 8
        elector.start();
        return elector;
    }
}
```

### 边界情况

- 空输入或 null：没有待派批次时这一轮什么都不做；`pending` 约定返回空表。实例名、锁名来自配置，缺了应在装配处拦下，骨架没有处理。
- 重复或重入：同一进程 `start` 第二次会抛错；`close` 可重复调。新主会重派上一任发了但没记完的批，靠幂等号。
- 并发：续约线程和干活线程只通过 `Term` 通气；各台之间只靠存储的条件写入分胜负，不比本地时钟。
- 失败或结果不明：抢占超时按没抢到，若实际写成了，等它过期。续约超时不改本地时间点。让出失败等过期。
- 时间上限：租期 15 秒、续约 2 秒、余量 5 秒、重试 3 秒、每轮间隔 1 秒、停机等 30 秒都是示意值（比任务页的 60 秒租期短，因为常驻的主要尽快换人）。主异常死掉后约「租期加重试间隔」有人接上。
- 活卡死：续约线程照常续，别人接不了手；停活方法或就绪检查卡住也一样。骨架没有处理，业务里要给每件活、停活、就绪检查配超时，或加一个「太久没有进展就结束这一任」的判断。
- 停活失败以后：租约过期后本机可能再当上、再调一次 `start`，上次没停掉的线程可能还在。它们拿的是作废的 `Term`，`check()` 会抛；`start` 要能认出残留并先收掉。
- 长时间运行：存储长时间不通时谁都不当主，活会停着；要有「多久没有主」的告警，骨架没有处理。

### 和规格卡不一样的地方

- 规格卡没写持锁方自己停手的算法。照本页规则 4（规格卡第 5 节「选主或分布式锁」有同样要求）。
- 这个框架靠事件通知得失，不给代次。听本页规则 5：写入处核对代次。
- 官方客户端版启动阶段失败就不再参选。听本页规则 2：一直重试并告警。
