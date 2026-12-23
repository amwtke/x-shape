# 用到时查过期，顺带清扫（InMemoryWebSessionStore）

[← 返回](README.md) · [规格卡](../../../shapes/S37-heartbeat-lease.md) · 实例 [`Z23-28`](cases/Z23-28.md)，部分；同类 [`Z20-15`](cases/Z20-15.md)，部分 · [直接看「照着写」](#照着写)

缺什么：过期处置写死，没有业务回调；没有定时器，没流量就不清扫。

## 什么时候照它写

对方长期在，但过期只要在有人访问时生效就行，不想为它起定时任务。

业务例子：结算页放了 30 分钟没操作就作废，占着的优惠券退回。

什么时候别用：占着库存、席位这类别人在等的资源，没人访问也要按时收回，用 [定时巡检](S37-session-heartbeat.md)。

## 框架固定的流程

取会话时先顺带清扫，再查这一条：过期就摘掉，没过期就续期。

<!-- src: spring-web/src/main/java/org/springframework/web/server/session/InMemoryWebSessionStore.java:139-155 -->
```java
@Override
public Mono<WebSession> retrieveSession(String id) {
	Instant now = this.clock.instant();
	this.expiredSessionChecker.checkIfNecessary(now);
	InMemoryWebSession session = this.sessions.get(id);
	if (session == null) {
		return Mono.empty();
	}
	else if (session.isExpired(now)) {
		this.sessions.remove(id);
		return Mono.empty();
	}
	else {
		session.updateLastAccessTime(now);
		return Mono.just(session);
	}
}
```

清扫距上次满一分钟才做，`tryLock` 保证同时只有一个：

<!-- src: spring-web/src/main/java/org/springframework/web/server/session/InMemoryWebSessionStore.java:357-383 -->
```java
public void checkIfNecessary(Instant now) {
	if (this.checkTime.isBefore(now)) {
		removeExpiredSessions(now);
	}
}

public void removeExpiredSessions(Instant now) {
	if (sessions.isEmpty()) {
		return;
	}
	if (this.lock.tryLock()) {
		try {
			Iterator<InMemoryWebSession> iterator = sessions.values().iterator();
			while (iterator.hasNext()) {
				InMemoryWebSession session = iterator.next();
				if (session.isExpired(now)) {
					iterator.remove();
					session.invalidate();
				}
			}
		}
		finally {
			this.checkTime = now.plus(CHECK_PERIOD, ChronoUnit.MILLIS);
			this.lock.unlock();
		}
	}
}
```

过期判断用存储自己的时钟和记下的最后访问时间：

<!-- src: spring-web/src/main/java/org/springframework/web/server/session/InMemoryWebSessionStore.java:337-340 -->
```java
private boolean checkExpired(Instant currentTime) {
	return isStarted() && !this.maxIdleTime.isNegative() &&
			currentTime.minus(this.maxIdleTime).isAfter(this.lastAccessTime);
}
```

同一形状：新连接到来时顺手关掉迟迟没发过消息的旧连接。

<!-- src: spring-websocket/src/main/java/org/springframework/web/socket/messaging/SubProtocolWebSocketHandler.java:499-506 -->
```java
for (WebSocketSessionHolder holder : this.sessions.values()) {
	if (holder.hasHandledMessages()) {
		continue;
	}
	long timeSinceCreated = currentTime - holder.getCreateTime();
	if (timeSinceCreated < getTimeToFirstMessage()) {
		continue;
	}
```

## 实现者写什么

只能配时长、时钟和条数上限（`setDefaultMaxIdleTime`、会话上的 `setMaxIdleTime`、`setClock`、`setMaxSessions`），或手动调 `removeExpiredSessions`。过期时想做事没有回调。

## 写错了谁来拦

没有检查，框架自己处置。要当心的几处：

- **没有流量就不清扫**，过期对象一直占内存和资源。
- 取用路径只 `remove`，清扫路径还会 `invalidate`，两条路做的事不一样。
- 清扫循环里没有 `try`，一条抛错，本轮后面的跳过。
- 清扫在调用者线程里跑，条数多时那次请求变慢（推断）。
- `maxIdleTime` 为负表示永不过期。
- 条数上限默认 10000。保存时满了先清扫，还满就抛 `IllegalStateException`。
- 取用时查过期和续期不是一步，并发的清扫可能正好在中间摘掉它（推断）。

## 照着写

### 规则

1. 时间用注入的服务端时钟，不采信客户端。检查：接口参数里没有时间。
2. 取用时先查过期，过期按不存在处理。检查：不跑清扫也取不到过期的。
3. 过期处置只有一个方法，取用和清扫都走它。检查：两条路径退券结果一样。
4. 查过期、续期、取走在同一个原子操作里。检查：提交和清扫并发，券不会又用又退。
5. 清扫限频，同一时刻一个清扫者，单条失败不影响其余。检查：一条退券抛错，其余照退。
6. 占着真实资源时另起定时清扫。检查：零流量下过期的券也能退回。
7. 条数设上限，满了先清过期再拒绝。检查：超限时抛错而不是无限增长。

### 骨架

示意，已编译，未运行（Java 21）。

<!-- skel -->
```java
import java.time.*;
import java.util.*;
import java.util.concurrent.*;
import java.util.concurrent.locks.*;

record Draft(String id, String couponId, Instant lastAccess, boolean dead) {}
interface Coupons { void release(String couponId, String draftId); }   // 要幂等

final class Drafts {
    private static final Duration SWEEP_GAP = Duration.ofMinutes(1);
    private final Map<String, Draft> drafts = new ConcurrentHashMap<>();
    private final Lock sweepLock = new ReentrantLock();
    private final Clock clock;
    private final Coupons coupons;
    private final Duration idle;
    private final int max;
    private volatile Instant nextSweep;

    Drafts(Clock clock, Coupons coupons, Duration idle, int max) {
        if (idle.toMillis() <= 0 || max <= 0) throw new IllegalArgumentException("时长和上限必须为正");
        this.clock = clock;   // 规则 1：服务端时钟
        this.coupons = coupons;
        this.idle = idle;
        this.max = max;
        this.nextSweep = clock.instant().plus(SWEEP_GAP);
    }
    // 规则 6：占着券，零流量也要扫
    void start(ScheduledExecutorService timer) {
        timer.scheduleWithFixedDelay(this::sweep, 1, 1, TimeUnit.MINUTES);
    }
    String create(String couponId) {
        Objects.requireNonNull(couponId, "couponId");
        sweepIfDue();
        // 规则 7：满了先清再拒绝；退券是远程调用，清扫放在锁外
        if (drafts.size() >= max) sweep();
        synchronized (this) {
            if (drafts.size() >= max) throw new IllegalStateException("结算草稿太多，稍后再试");
            String id = UUID.randomUUID().toString();
            drafts.put(id, new Draft(id, couponId, clock.instant(), false));
            return id;
        }
    }
    // 规则 2、4：查过期和续期一步做完
    Optional<Draft> touch(String id) {
        sweepIfDue();
        Draft d = drafts.computeIfPresent(id, (k, old) -> expired(old)
                ? new Draft(k, old.couponId(), old.lastAccess(), true)
                : new Draft(k, old.couponId(), clock.instant(), false));
        if (d == null) return Optional.empty();
        if (d.dead()) { expire(d); return Optional.empty(); }
        return Optional.of(d);
    }
    // 规则 4：没过期才取得走
    Optional<Draft> take(String id) {
        Draft[] taken = {null};
        Draft left = drafts.computeIfPresent(id, (k, old) -> {
            if (expired(old)) return new Draft(k, old.couponId(), old.lastAccess(), true);
            taken[0] = old;
            return null;
        });
        if (left != null) expire(left);
        return Optional.ofNullable(taken[0]);
    }
    private boolean expired(Draft d) {
        return d.dead() || d.lastAccess().plus(idle).isBefore(clock.instant());
    }
    // 规则 3：过期只走这里；退券失败就留着标记，下轮重做
    private void expire(Draft d) {
        try {
            coupons.release(d.couponId(), d.id());
            drafts.remove(d.id(), d);
        } catch (RuntimeException e) {
            System.err.println("退券失败，下轮重做 " + d.id() + " " + e);   // 规则 5
        }
    }
    private void sweepIfDue() {
        if (clock.instant().isAfter(nextSweep)) sweep();
    }
    void sweep() {
        // 规则 5：同时只有一个清扫者
        if (!sweepLock.tryLock()) return;
        try {
            for (String id : drafts.keySet()) {
                Draft d = drafts.computeIfPresent(id, (k, old) -> expired(old)
                        ? new Draft(k, old.couponId(), old.lastAccess(), true) : old);
                if (d != null && d.dead()) expire(d);
            }
        } finally {
            nextSweep = clock.instant().plus(SWEEP_GAP);   // 规则 5：限频
            sweepLock.unlock();
        }
    }
}
final class Checkout {
    private final Drafts drafts;
    Checkout(Drafts drafts) { this.drafts = drafts; }

    void refresh(String draftId) {
        drafts.touch(draftId).orElseThrow(() -> new IllegalStateException("结算已过期，请重新下单"));
    }
    String submit(String draftId) {
        Draft d = drafts.take(draftId)
                .orElseThrow(() -> new IllegalStateException("结算已过期，请重新下单"));
        return "下单，用券 " + d.couponId();
    }
}
final class Assembly {
    static Checkout wire(Coupons coupons, ScheduledExecutorService timer) {
        Drafts drafts = new Drafts(Clock.systemUTC(), coupons, Duration.ofMinutes(30), 10_000);
        drafts.start(timer);
        return new Checkout(drafts);
    }
}
```

### 边界情况

- 空输入或 null：券号为空抛错；草稿号不存在按过期提示。
- 重复或重入：重复提交只有第一次取得走。
- 并发：单条靠键上的原子操作；建草稿加锁，保证不超上限。两个线程可能同时对一条过期草稿调退券，靠退券幂等兜住。
- 失败或超时：退券失败留着标记重试。`take` 之后下单失败，草稿已没了，业务里要在下单事务失败时退券。
- 数量或时间上限：最多 `max` 条，30 分钟过期。30 分钟、10000 条、每分钟清扫是示意值：时长按业务允许占券多久定，上限按内存和在线人数定，清扫间隔按能容忍晚退多久定。退券一直失败时，待退的草稿占着名额，满了会拒绝新建。
- 时钟：用墙上时钟，被校时向前跳会提前过期。
- 退券超时：`Coupons` 实现要自带超时，否则取用线程和清扫线程会卡住。
- 长时间运行和多实例：内存状态，重启后券的占用丢失线索。占用记录要落库带过期时间，清扫改成查表。

### 和规格卡不一样的地方

- 规格卡要求框架周期检查；本框架只在有访问时顺带查。过期没有真实资源要收时照本页，理由是省一个定时任务；占着资源时听规格卡。
- 过期处置在本框架里写死。听规格卡：业务给处置函数。
- 本框架取用路径和清扫路径处置不同。听规格卡：同一种处置，效果只有一次（这里靠退券幂等，调用可能重复）。
