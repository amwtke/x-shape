# 定时巡检会话，没动静就断开（SimpleBrokerMessageHandler）

[← 返回](README.md) · [规格卡](../../../shapes/S37-heartbeat-lease.md) · 实例 [`Z20-09`](cases/Z20-09.md)，部分 · [直接看「照着写」](#照着写)

缺什么：过期处置写死为断开，没有专门的业务回调。对方发任何消息都算续约。

## 什么时候照它写

盯一批长期在线的对方。每个对方有最后活动时间，一个定时任务统一扫，过期就收回它占的东西。

业务例子：审批单被某人「认领」后锁定。认领人的页面每 30 秒报到一次，90 秒没动静就释放认领。

别用的时候：盯的是一次请求会不会超时。那是请求期限（S36）。

## 框架固定的流程

间隔在建立会话时按双方声明算好。读期限放宽 3 倍。

<!-- src: spring-messaging/src/main/java/org/springframework/messaging/simp/broker/SimpleBrokerMessageHandler.java:446-456 -->
```java
if (clientHeartbeat != null && serverHeartbeat != null) {
	this.readInterval = (clientHeartbeat[0] > 0 && serverHeartbeat[1] > 0 ?
			Math.max(clientHeartbeat[0], serverHeartbeat[1]) * HEARTBEAT_MULTIPLIER : 0);
	this.writeInterval = (clientHeartbeat[1] > 0 && serverHeartbeat[0] > 0 ?
			Math.max(clientHeartbeat[1], serverHeartbeat[0]) : 0);
}
else {
	this.readInterval = 0;
	this.writeInterval = 0;
}
this.lastReadTime = this.lastWriteTime = System.currentTimeMillis();
```

任何一条来自该会话的消息都刷新读时间（287 行的 `updateSessionReadTime`）。

定时任务遍历全部会话：读超时就断开；写闲置就发一个心跳。

<!-- src: spring-messaging/src/main/java/org/springframework/messaging/simp/broker/SimpleBrokerMessageHandler.java:500-506 -->
```java
public void run() {
	long now = System.currentTimeMillis();
	for (SessionInfo info : sessions.values()) {
		if (info.getReadInterval() > 0 && (now - info.getLastReadTime()) > info.getReadInterval()) {
			handleDisconnect(info.getSessionId(), info.getUser(), null);
		}
		if (info.getWriteInterval() > 0 && (now - info.getLastWriteTime()) > info.getWriteInterval()) {
```

断开时收回它占的东西：会话记录、订阅，并通知下游：

<!-- src: spring-messaging/src/main/java/org/springframework/messaging/simp/broker/SimpleBrokerMessageHandler.java:364-367 -->
```java
private void handleDisconnect(String sessionId, @Nullable Principal user, @Nullable Message<?> origMessage) {
	this.sessions.remove(sessionId);
	this.subscriptionRegistry.unregisterAllSubscriptions(sessionId);
	SimpMessageHeaderAccessor accessor = SimpMessageHeaderAccessor.create(SimpMessageType.DISCONNECT_ACK);
```

## 实现者写什么

只能给两样：心跳间隔和 `TaskScheduler`。断开后想做事，只能另外监听会话断开事件 `SessionDisconnectEvent`（正常断开也发）。给了调度器没给间隔，默认 10 秒和 10 秒：

<!-- src: spring-messaging/src/main/java/org/springframework/messaging/simp/broker/SimpleBrokerMessageHandler.java:187-192 -->
```java
public void setTaskScheduler(@Nullable TaskScheduler taskScheduler) {
	this.taskScheduler = taskScheduler;
	if (taskScheduler != null && this.heartbeatValue == null) {
		this.heartbeatValue = new long[] {10000, 10000};
	}
}
```

检查周期取服务端两个间隔里较小的非零值：

<!-- src: spring-messaging/src/main/java/org/springframework/messaging/simp/broker/SimpleBrokerMessageHandler.java:248-253 -->
```java
if (this.taskScheduler != null) {
	Duration interval = initHeartbeatTaskDelay();
	if (interval.toMillis() > 0) {
		this.heartbeatFuture = this.taskScheduler.scheduleWithFixedDelay(new HeartbeatTask(), interval);
	}
}
```

## 写错了谁来拦

启动时：配了非零心跳却没给调度器，断言失败。间隔数组不是两个非负数也抛错。

<!-- src: spring-messaging/src/main/java/org/springframework/messaging/simp/broker/SimpleBrokerMessageHandler.java:254-258 -->
```java
else {
	Assert.isTrue(getHeartbeatValue() == null ||
			(getHeartbeatValue()[0] == 0 && getHeartbeatValue()[1] == 0),
			"Heartbeat values configured but no TaskScheduler provided");
}
```

要当心的几处：

- **服务端设 `0,0`，巡检任务根本不建**，死会话不会被这里清掉。
- 客户端声明 0，对它就不做读超时。
- 断开后同一轮没有 `continue`，写闲置条件也成立时仍会给它发心跳。
- 循环里没有 `try`。一个会话处理时抛错，本轮后面的都跳过（下一轮是否继续取决于调度器，推断）。
- 判过期和收到新消息之间没有互斥。刚发来消息的会话仍可能被断开（推断）。

## 照着写

### 规则

1. 最后活动时间只用服务端时钟记，续约接口不收时间。检查：续约参数里没有时间。
2. 过期阈值至少是报到间隔的 3 倍，启动时校验。检查：配小了启动失败。
3. 检查任务由装配处启动，间隔要小于阈值，不能悄悄不启动。检查：配 0 启动失败。
4. 整轮和每个对象分别 `try`。检查：一个释放抛错，其余照常处理。
5. 摘下前的复查和续约在同一个原子操作里。检查：续约和巡检并发跑，不会出现收回了还续上。
6. 续约只刷新记号；被收回后续约返回 `false`，写操作带代次核对。检查：旧代次提交被拒。
7. 回收分两步：先标记再释放，释放失败下轮重做，释放要幂等。检查：让释放失败一次，下轮补上。

### 骨架

示意，已编译，未运行（Java 21）。

<!-- skel -->
```java
import java.time.*;
import java.util.*;
import java.util.concurrent.*;
import java.util.concurrent.atomic.*;

record LeaseConfig(Duration beat, Duration expire, Duration sweepEvery) {
    LeaseConfig {
        // 规则 2：阈值留出抖动余量
        if (beat.toMillis() <= 0 || expire.compareTo(beat.multipliedBy(3)) < 0)
            throw new IllegalArgumentException("过期阈值至少是报到间隔的 3 倍");
        // 规则 3：不许配成 0 让巡检静默不跑
        if (sweepEvery.toMillis() <= 0 || sweepEvery.compareTo(expire) >= 0)
            throw new IllegalArgumentException("巡检间隔要在 0 和过期阈值之间");
    }
}
record Claim(String owner, long token, Instant lastSeen, boolean reclaiming) {}
interface Releaser { void release(String docId, String owner, long token); }   // 要幂等、自带超时：巡检只有一个线程

final class Claims implements AutoCloseable {
    private final Map<String, Claim> claims = new ConcurrentHashMap<>();
    private final AtomicLong tokens = new AtomicLong();   // 落库时用数据库序列
    private final LeaseConfig config;
    private final Clock clock;
    private final Releaser releaser;
    private final ScheduledExecutorService timer = Executors.newSingleThreadScheduledExecutor();

    Claims(LeaseConfig config, Clock clock, Releaser releaser) {
        this.config = config;
        this.clock = clock;
        this.releaser = releaser;
    }
    // 规则 3：装配处必须调
    void start() {
        long ms = config.sweepEvery().toMillis();
        timer.scheduleWithFixedDelay(this::sweep, ms, ms, TimeUnit.MILLISECONDS);
    }
    OptionalLong claim(String docId, String owner) {
        Objects.requireNonNull(owner, "owner");
        Claim fresh = new Claim(owner, tokens.incrementAndGet(), clock.instant(), false);
        Claim holder = claims.putIfAbsent(docId, fresh);
        return holder == null ? OptionalLong.of(fresh.token()) : OptionalLong.empty();
    }
    // 规则 1：只收代次，不收时间；规则 6：只刷新记号
    boolean heartbeat(String docId, long token) {
        Claim now = claims.computeIfPresent(docId, (id, c) ->
                c.token() == token && !c.reclaiming()
                        ? new Claim(c.owner(), token, clock.instant(), false) : c);
        return now != null && now.token() == token && !now.reclaiming();
    }
    // 规则 6：写操作核对代次
    boolean commit(String docId, long token, Runnable shortWrite) {
        boolean[] done = {false};
        claims.computeIfPresent(docId, (id, c) -> {
            if (c.token() != token || c.reclaiming()) return c;
            shortWrite.run();
            done[0] = true;
            return null;
        });
        return done[0];
    }
    void sweep() {
        try {
            for (String docId : claims.keySet()) {
                // 规则 4：单个失败不影响其余
                try { sweepOne(docId); }
                catch (RuntimeException e) { System.err.println("回收失败，下轮重做 " + docId + " " + e); }
            }
        } catch (RuntimeException e) {
            // 规则 4：抛出去定时任务会停
            System.err.println("本轮巡检失败 " + e);
        }
    }
    private void sweepOne(String docId) {
        // 规则 5：复查和标记是一个原子操作
        Claim marked = claims.computeIfPresent(docId, (id, c) -> {
            boolean stale = c.lastSeen().plus(config.expire()).isBefore(clock.instant());
            return stale || c.reclaiming() ? new Claim(c.owner(), c.token(), c.lastSeen(), true) : c;
        });
        if (marked == null || !marked.reclaiming()) return;
        // 规则 7：释放成功才删
        releaser.release(docId, marked.owner(), marked.token());
        claims.remove(docId, marked);
    }
    public void close() { timer.shutdownNow(); }
}
final class ApprovalPage {
    private final Claims claims;   // 装配处 start()，停机 close()
    ApprovalPage(Claims claims) { this.claims = claims; }

    long open(String docId, String user) {
        return claims.claim(docId, user).orElseThrow(() -> new IllegalStateException("别人正在处理"));
    }
    void ping(String docId, long token) {
        if (!claims.heartbeat(docId, token)) throw new IllegalStateException("认领已失效，请重新打开");
    }
    void approve(String docId, long token, Runnable saveDecision) {
        if (!claims.commit(docId, token, saveDecision))
            throw new IllegalStateException("认领已失效，审批没有保存");
    }
}
```

装配示例：`new LeaseConfig(Duration.ofSeconds(30), Duration.ofSeconds(90), Duration.ofSeconds(15))`，建好后调 `start()`。

### 边界情况

- 空输入或 null：认领人、单据号为空抛错。
- 重复或重入：同一单据第二个人认领失败；同一人重复打开也失败，业务里要保存代次复用。
- 并发：认领、续约、提交、回收都走同一个键上的原子操作。
- 失败或超时：释放失败留在“回收中”，下轮重做；`commit` 里写库抛错则认领保留。
- 数量或时间上限：骨架没限认领总数，业务里按人限。
- 取值：30 秒报到、90 秒过期、15 秒巡检是示意值。报到间隔按能接受的请求量定；阈值要盖得住网络抖动、页面卡顿，浏览器后台标签页会放慢定时器时还要再放宽；最晚约“阈值加巡检间隔”才收回。
- 时钟：用的是墙上时钟，被校时向前跳会提前回收。落库时用数据库时间。
- 长时间运行和多实例：状态在内存里，重启即丢、多实例不通。要改成表，认领、续约、回收各用一条条件更新；`commit` 不要在锁里做慢操作。

### 和规格卡不一样的地方

- Spring 的过期处置写死为断开。听规格卡：显式选一种处置（这里是回收，经 `Releaser`）。
- Spring 摘下前不复查是否刚又活动过。听规格卡：复查与续约互斥。
- Spring 阈值固定为间隔的 3 倍。听规格卡：阈值单独配、启动时校验；3 倍是本页取的下限。
