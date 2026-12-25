# 下游连续出错就暂停，过会儿试一笔（CircuitBreakerRetryPolicy）

[← 返回](README.md) · [规格卡](../../../shapes/examples/P02-statemachine.md) · 实例 [`Z04-14`](cases/Z04-14.md)，部分

部分在哪：三个状态和走法散在几个方法的 `if` 里，没有声明出来的转移表。

## 什么时候照它写

调一个外部依赖，它连续出错时别再打过去，过一会儿放请求试探，通了再恢复。业务例子：某支付渠道连续超时，暂停 30 秒，之后放一笔试探。
什么时候别用：业务单据的状态流转（支付单、审批单），状态要落库，用[比较旧值再推进](../../spring/x8/P02-cas-advance.md)。只想失败后再试几次，看 [X07](../x7/README.md)。用现成熔断库、要紧的是挡下后给什么备用结果，看 [熔断加回退](../x7/NEW-circuit-breaker-fallback.md)；业务拒绝怎么记账两页一样（不算成也不算败），调用方自己掐时间看那页规则 5。

## 框架固定的流程

业务调用走 `run`：先问能不能过，不能就直接走兜底；能过就带重试执行，按结果记账。

<!-- src: spring-cloud-circuitbreaker/spring-cloud-circuitbreaker-framework-retry/src/main/java/org/springframework/cloud/circuitbreaker/retry/FrameworkRetryCircuitBreaker.java:53-83 -->
```java
public <T> T run(Supplier<T> toRun, Function<@Nullable Throwable, T> fallback) {
	// Check if circuit breaker allows execution (handles open -> half-open
	// transition)
	Assert.notNull(this.circuitBreakerPolicy, "Circuit breaker policy is required");
	if (!this.circuitBreakerPolicy.canRetry()) {
		// Circuit is open and timeout hasn't elapsed
		Throwable lastException = this.circuitBreakerPolicy.getLastException();
		if (lastException == null) {
			lastException = new IllegalStateException("Circuit breaker is open for: " + this.id);
		}
		return fallback.apply(lastException);
	}

	// Create a retry template with the configured policy
	RetryTemplate retryTemplate = new RetryTemplate(this.circuitBreakerPolicy.getRetryPolicy());

	try {
		// Execute with retry
		T result = retryTemplate.execute(toRun::get);

		// Record success if we get here
		this.circuitBreakerPolicy.recordSuccess();
		return result;
	}
	catch (Throwable t) {
		// Record failure after all retries are exhausted
		// This matches Spring Retry CircuitBreakerRetryPolicy behavior where
		// a "failure" is one complete failed invocation (all retries exhausted)
		this.circuitBreakerPolicy.recordFailure(t);
		return fallback.apply(t);
	}
```

三处要留意：抓的是 `Throwable`，什么错都交给兜底函数；整个重试停下来仍没成功，才记一次失败；执行失败时兜底函数拿到的不是原异常，而是 `RetryException`，按类型分支要看 `getCause()`。

时间触发的走法在放行检查里顺带做：

<!-- src: spring-cloud-circuitbreaker/spring-cloud-circuitbreaker-framework-retry/src/main/java/org/springframework/cloud/circuitbreaker/retry/CircuitBreakerRetryPolicy.java:111-141 -->
```java
public boolean canRetry() {
	State currentState = this.state.get();
	long now = System.currentTimeMillis();

	// Check if we should reset due to resetTimeout
	long lastFailure = this.lastFailureTime.get();
	if (lastFailure > 0 && (now - lastFailure >= this.resetTimeout.toMillis())) {
		// Reset the circuit breaker if enough time has passed since last failure
		if (currentState == State.OPEN && this.state.compareAndSet(State.OPEN, State.CLOSED)) {
			this.lastException.set(null);
		}
		currentState = this.state.get();
	}

	// If circuit is open, check if openTimeout has passed
	if (currentState == State.OPEN) {
		long opened = this.openedAt.get();
		if (now - opened >= this.openTimeout.toMillis()) {
			// Try to transition to half-open
			if (this.state.compareAndSet(State.OPEN, State.HALF_OPEN)) {
				// Allow one request through in half-open state
				return true;
			}
		}
		// Circuit is open and timeout hasn't passed
		return false;
	}

	// Circuit is closed or half-open, allow retry
	return true;
}
```

失败时只认两条走法，关着时**一次**失败就打开：

<!-- src: spring-cloud-circuitbreaker/spring-cloud-circuitbreaker-framework-retry/src/main/java/org/springframework/cloud/circuitbreaker/retry/CircuitBreakerRetryPolicy.java:168-185 -->
```java
public void recordFailure(Throwable exception) {
	this.lastException.set(exception);
	this.lastFailureTime.set(System.currentTimeMillis());
	State currentState = this.state.get();

	if (currentState == State.HALF_OPEN) {
		// Failed request in half-open state, open the circuit again
		if (this.state.compareAndSet(State.HALF_OPEN, State.OPEN)) {
			this.openedAt.set(System.currentTimeMillis());
		}
	}
	else if (currentState == State.CLOSED) {
		// Open the circuit immediately on first failure
		if (this.state.compareAndSet(State.CLOSED, State.OPEN)) {
			this.openedAt.set(System.currentTimeMillis());
		}
	}
}
```

成功时半开转关并清掉失败记录，开着时忽略。状态跟着配置走，工厂按熔断器编号缓存配置，同一编号每次 `create` 共用一份状态。

## 实现者写什么

只给三样：重试策略和两个时长（经 `FrameworkRetryConfigBuilder`），调用时给业务动作和兜底函数。有哪几个状态、怎么走、失败几次打开都改不了。重试策略缺省是 `RetryPolicy.withDefaults()`（什么异常都再试，最多重试 3 次（连首次共 4 次），隔 1 秒），不换掉的话扣款这类调用也会被重试。

## 写错了谁来拦

编译器查参数类型，运行时查编号非空、策略在不在。按结果和时间的状态切换靠 `compareAndSet` 带预期原状态，对不上就静默不转，不抛错也没有记录。

## 照着写

### 规则

1. 状态只有关、开、半开，走法写成一张表，改状态只经一个方法，表上没有的走法抛错。检查：除了 `move` 没有别处改状态值。
2. 状态、连续失败数、进入时间、代号放在一个不可变对象里，用 `compareAndSet` 整个换。检查：没有第二个会变的状态字段。
3. 到点的走法在调用入口现算，用可注入的单调时钟；冷却结束只能进半开，不能直接回关。检查：拨时钟过冷却期，第一笔是试探。
4. 半开只放抢到转换的那一笔，其余拒绝；试探超过期限没回话按失败。检查：并发 100 个请求、试探还没回话，只有一个打到下游。
5. 结果带放行时的代号回报，代号对不上就丢掉。检查：打开前发出的慢请求后来成功，状态不变。
6. 只有真正办成才算成功；超时、连不上、服务端错误、认不出的异常算失败；业务拒绝（参数不对、没权限、余额不足）不算成也不算败：不清零连续失败数，半开时不关熔断，试探名额还回去。不管抛什么都要回报。检查：阈值 3，败、败、拒、败，熔断打开；试探撞上拒绝，下一笔还能试。
7. 阈值是连续 N 次；N、冷却时长、试探期限启动时查；每个渠道一个熔断器，启动时建好一直复用。检查：方法里没有 `new Breaker`。
8. 被挡、失败、结果不明要和成功分得开；扣款只在确定没发出时重试，超时记结果不明。检查：兜底返回值里没有「成功」。

### 骨架

示意，已编译（Java 21）。用临时测试跑过：败败拒败打开、连续余额不足不打开、并发只放一个试探、试探撞拒绝后下一笔还能试、超期和过期结果、重试与结果不明、`Error` 也记账。没跑：真实渠道、长时间运行。

<!-- skel -->
```java
import java.time.Duration;
import java.util.*;
import java.util.concurrent.atomic.AtomicReference;
import java.util.function.LongSupplier;
enum State { CLOSED, OPEN, HALF_OPEN }
enum Event { TRIP, COOLED, PROBE_OK, PROBE_FAIL, PROBE_VOID }
enum Verdict { OK, FAIL, NEUTRAL }
record Snapshot(State state, int failures, long since, long epoch) { }   // 规则 2
record Permit(long epoch, boolean probe) { }

final class Breaker {
    // 规则 1：全部走法
    private static final Map<State, Map<Event, State>> TABLE = Map.of(
            State.CLOSED, Map.of(Event.TRIP, State.OPEN),
            State.OPEN, Map.of(Event.COOLED, State.HALF_OPEN),
            State.HALF_OPEN, Map.of(Event.PROBE_OK, State.CLOSED, Event.PROBE_FAIL, State.OPEN,
                    Event.PROBE_VOID, State.OPEN));
    private final int threshold;
    private final long cooldown, probeLimit;
    private final LongSupplier nanos;          // 规则 3：单调时钟，传 System::nanoTime
    private final AtomicReference<Snapshot> ref;
    Breaker(int threshold, Duration cooldown, Duration probeLimit, LongSupplier nanos) {
        // 规则 7：参数启动时查
        if (threshold < 1 || !cooldown.isPositive() || !probeLimit.isPositive())
            throw new IllegalArgumentException("熔断参数不对");
        this.threshold = threshold;
        this.cooldown = cooldown.toNanos();
        this.probeLimit = probeLimit.toNanos();
        this.nanos = nanos;
        ref = new AtomicReference<>(new Snapshot(State.CLOSED, 0, nanos.getAsLong(), 0));
    }
    private Snapshot move(Snapshot from, Event event) {   // 规则 1：唯一改状态的地方
        State to = TABLE.get(from.state()).get(event);
        if (to == null) throw new IllegalStateException(from.state() + " 不能 " + event);
        // 规则 6：试探作废时回到「已冷却完」的打开，下一笔马上能再试
        long since = nanos.getAsLong() - (event == Event.PROBE_VOID ? cooldown : 0);
        return new Snapshot(to, 0, since, from.epoch() + 1);
    }
    Optional<Permit> acquire() {
        while (true) {
            Snapshot s = ref.get();
            long age = nanos.getAsLong() - s.since();
            switch (s.state()) {
                case CLOSED -> { return Optional.of(new Permit(s.epoch(), false)); }
                case OPEN -> {
                    if (age < cooldown) return Optional.empty();
                    Snapshot next = move(s, Event.COOLED);   // 规则 3：只能到半开
                    // 规则 4：抢到转换的那一个才是试探
                    if (ref.compareAndSet(s, next)) return Optional.of(new Permit(next.epoch(), true));
                }
                case HALF_OPEN -> {
                    // 规则 4：试探迟迟没回话，按失败重新打开
                    if (age >= probeLimit) ref.compareAndSet(s, move(s, Event.PROBE_FAIL));
                    return Optional.empty();
                }
            }
        }
    }
    void report(Permit permit, Verdict verdict) {
        while (true) {
            Snapshot s = ref.get();
            if (s.epoch() != permit.epoch()) return;         // 规则 5：过期结果
            Snapshot next;
            if (permit.probe()) {
                // 规则 4：过了期限才回话，不管什么结果都按失败
                boolean late = nanos.getAsLong() - s.since() >= probeLimit;
                next = move(s, late || verdict == Verdict.FAIL ? Event.PROBE_FAIL
                        : verdict == Verdict.OK ? Event.PROBE_OK : Event.PROBE_VOID);
            } else if (verdict == Verdict.NEUTRAL) {
                return;                                      // 规则 6：不清零
            } else if (verdict == Verdict.FAIL && s.failures() + 1 >= threshold) {   // 规则 7：连续 N 次
                next = move(s, Event.TRIP);
            } else {                                         // 成功清零，失败加一
                next = new Snapshot(s.state(), verdict == Verdict.OK ? 0 : s.failures() + 1,
                        s.since(), s.epoch());
            }
            if (ref.compareAndSet(s, next)) return;
        }
    }
}
class RejectedException extends RuntimeException { }   // 渠道明确拒绝，如余额不足
class NotSentException extends RuntimeException { }    // 确定没发出去
interface Channel { void charge(String orderId, long cents); }   // 实现里设超时，按订单号去重
enum Result { PAID, DECLINED, PAUSED, NOT_SENT, UNKNOWN }
final class Payments {
    private final Map<String, Channel> channels;
    private final Map<String, Breaker> breakers = new HashMap<>();
    Payments(Map<String, Channel> channels) {           // 规则 7：每个渠道一个，启动时建好
        this.channels = Map.copyOf(channels);
        channels.keySet().forEach(name -> breakers.put(name,
                new Breaker(5, Duration.ofSeconds(30), Duration.ofSeconds(15), System::nanoTime)));
    }
    Result pay(String name, String orderId, long cents) {
        Channel channel = channels.get(name);
        if (channel == null) throw new IllegalArgumentException("未知渠道 " + name);
        Optional<Permit> permit = breakers.get(name).acquire();
        if (permit.isEmpty()) return Result.PAUSED;     // 规则 8：没有发出
        Verdict verdict = Verdict.FAIL;                 // 规则 6：认不出的也算失败
        try {
            for (int attempt = 1; ; attempt++) {
                try {
                    channel.charge(orderId, cents);
                    verdict = Verdict.OK;
                    return Result.PAID;
                } catch (NotSentException e) {          // 规则 8：只有这种才重试
                    if (attempt == 3) return Result.NOT_SENT;
                }
            }
        } catch (RejectedException e) {
            verdict = Verdict.NEUTRAL;                  // 规则 6：不算成也不算败
            return Result.DECLINED;
        } catch (RuntimeException e) {
            System.getLogger("pay").log(System.Logger.Level.WARNING, "结果不明 " + orderId, e);
            return Result.UNKNOWN;                      // 规则 8：可能已经扣了
        } finally {
            breakers.get(name).report(permit.get(), verdict);   // 规则 6：一定回报
        }
    }
}
final class CheckoutController {
    String onPay(Payments payments, String channel, String orderId, long cents) {
        return switch (payments.pay(channel, orderId, cents)) {
            case PAID -> "支付成功";
            case DECLINED -> "支付被拒绝";
            case PAUSED, NOT_SENT -> "渠道暂不可用，请换一个";
            case UNKNOWN -> "结果确认中，请勿重复支付";
        };
    }
}
```

### 边界情况

- 空输入：未知渠道抛错；订单号、金额的校验在调用前做，骨架没有处理。
- 并发：状态整个换，读到的总是配套的一组值；失败计数靠 `compareAndSet` 重来。
- 重复支付：靠渠道按订单号去重；`UNKNOWN` 的单要记下来查询对账，骨架没有处理。
- 超时：超时由 `Channel` 实现设；连同重试的总时间要短于试探期限，否则慢一点的成功试探也会判失败。没设超时的话，挂住的调用关着时记不上账；要调用方自己掐时间，照 [熔断加回退](../x7/NEW-circuit-breaker-fallback.md) 规则 5。
- 试探丢了：下一个请求发现超过期限就重新打开，再冷却一轮；没有请求时停在半开，不影响什么。
- 上限：重试最多 3 次、不等待；要退避看 [X07](../x7/README.md)。重试期间线程被占着。
- 多实例：各自计数、各自打开。要全局一致得放共享存储，骨架没有处理。

### 和规格卡不一样的地方

- 规格卡的状态机不保存当前状态、由外部事件驱动。这里状态在内存里，一部分走法由时间触发、在入口现算。**这里照本页**。
- 规格卡要声明转移表并在启动时检查。业务代码听规格卡，所以骨架用了一张表（只有三个状态，没做启动检查）。
- 框架另有一个「复位时间」参数。业务代码**照本页**：只留一个冷却时长，恢复一定经过试探。
