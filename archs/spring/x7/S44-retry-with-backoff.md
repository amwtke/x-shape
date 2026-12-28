# 瞬时故障隔一会儿再试（RetryTemplate）

[← 返回](README.md) · [规格卡](../../../shapes/S44-backoff-retry.md) · 实例 `Z06-13`，贴合 · [直接看「照着写」](#照着写)

属于 S44 退避重试：同一件事隔一会儿原样再做，有次数和总时限，有调用者在等结果。和旁边两个变体的区别：S13 是撞车后整段重做，靠版本之类的凭据发现冲突；这里没有凭据，只看抛了什么异常。S12 是换更重的手段；这里每次做的是同一件事。

## 什么时候照它写

调用偶尔失败，过一会儿再做一次多半就好，而且有调用者在等结果。业务例子：支付成功后调物流系统建运单，网络抖动时隔几百毫秒重试。超时最麻烦：不知道对方建没建，处理办法见「照着写」规则 3。
什么时候别用：错误是确定性的（参数不对、余额不足）；要换通道或转人工，改用 [换下一种](S12-transport-fallback.md)；长连接断了要一直连回来，改用 [断线重连](S44-reconnect-loop.md)。

## 框架固定的流程

第一次直接执行。失败后进循环：问策略能不能重试，查总时限，问退避器要间隔，**预判睡完会不会超时**，再睡。

<!-- src: spring-core/src/main/java/org/springframework/core/retry/RetryTemplate.java:134-157 -->
```java
BackOffExecution backOffExecution = this.retryPolicy.getBackOff().start();
Throwable lastException = initialException;
long timeout = this.retryPolicy.getTimeout().toMillis();

while (this.retryPolicy.shouldRetry(lastException) && retryState.getRetryCount() < Integer.MAX_VALUE) {
	checkIfTimeoutExceeded(timeout, startTime, 0, retryable, retryState);

	try {
		long sleepTime = backOffExecution.nextBackOff();
		if (sleepTime == BackOffExecution.STOP) {
			break;
		}
		checkIfTimeoutExceeded(timeout, startTime, sleepTime, retryable, retryState);
		logger.debug(() -> "Backing off for %dms after retryable operation '%s'"
				.formatted(sleepTime, retryableName));
		Thread.sleep(sleepTime);
	}
	catch (InterruptedException interruptedException) {
		Thread.currentThread().interrupt();
		RetryException retryException = new RetryException("Interrupted during back-off for " +
				"retryable operation '%s'; aborting execution".formatted(retryableName), retryState);
		this.retryListener.onRetryPolicyInterruption(this.retryPolicy, retryable, retryException);
		throw retryException;
	}
```

重做一次；又失败就记下异常回到循环头。

<!-- src: spring-core/src/main/java/org/springframework/core/retry/RetryTemplate.java:160-173 -->
```java
retryState.increaseRetryCount();
this.retryListener.beforeRetry(this.retryPolicy, retryable, retryState);
try {
	result = retryable.execute();
}
catch (Throwable currentException) {
	logger.debug(currentException, () -> "Retry attempt for operation '%s' failed due to '%s'"
			.formatted(retryableName, currentException));
	retryState.addException(currentException);
	this.retryListener.onRetryFailure(this.retryPolicy, retryable, retryState, currentException);
	this.retryListener.onRetryableExecution(this.retryPolicy, retryable, retryState);
	lastException = currentException;
	continue;
}
```

成功直接返回。异常不该重试、次数耗尽、超时、被中断都抛 `RetryException`：原因是最后一次异常，之前的挂在 suppressed 里（`RetryException.java:52-58`）。

## 实现者写什么

业务只给「做一次」。框架自带的 `RetryTask` 把任务包进去，最后把最后一次异常原样抛出：

<!-- src: spring-core/src/main/java/org/springframework/core/retry/support/RetryTask.java:92-106 -->
```java
try {
	return this.retryTemplate.execute(new Retryable<>() {
		@Override
		public V execute() throws E {
			return task.call();
		}
		@Override
		public String getName() {
			return RetryTask.this.getName();
		}
	});
}
catch (RetryException retryException) {
	throw (E) retryException.getCause();
}
```

能不能重试由策略答：异常类型过滤加可选的判断函数。

<!-- src: spring-core/src/main/java/org/springframework/core/retry/DefaultRetryPolicy.java:56-59 -->
```java
public boolean shouldRetry(Throwable throwable) {
	return (this.exceptionFilter.match(throwable, true) &&
			(this.predicate == null || this.predicate.test(throwable)));
}
```

## 写错了谁来拦

编译器逼你处理受检异常 `RetryException`。参数为负在 `Builder` 里当场断言。自定义退避器又同时给次数或间隔，`build()` 抛错：

<!-- src: spring-core/src/main/java/org/springframework/core/retry/RetryPolicy.java:470-475 -->
```java
if (backOff != null) {
	boolean misconfigured = (this.maxRetries != null || this.delay != null || this.jitter != null ||
			this.multiplier != null || this.maxDelay != null);
	Assert.state(!misconfigured, """
			The following configuration options are not supported with a custom BackOff strategy: \
			maxRetries, delay, jitter, multiplier, or maxDelay.""");
```

下面这些没人拦：

- 默认策略什么都重试，包括 `Error`：

<!-- src: spring-core/src/main/java/org/springframework/core/retry/RetryPolicy.java:87-89 -->
```java
static RetryPolicy withDefaults() {
	return throwable -> true;
}
```

- 默认总时限是零，表示不限。默认 3 次、间隔 1 秒。
- 时限只在两次尝试之间检查，卡住的那一次不会被打断。
- `includes` / `excludes` 会顺着 cause 链匹配（`DefaultRetryPolicy.java:57`），包在里层的异常也算数。
- 睡眠用 `Thread.sleep`，占着当前线程。
- `invoke()` 会拆掉 `RetryException`，抛最后一次异常，调用方看不出试过几次。
- 「操作可以重做」只能靠约定。

## 照着写

### 规则

1. 每个失败都归到三类之一：**确定没做**（对方回「繁忙」、连接被拒，请求没发出去）、**确定做不成**（参数不对、余额不足）、**不知道做没做**（超时、发出后连接断开）。认不出的异常按「不知道」。归类见下表。检查：对外接口只声明前两类和超时类，其余异常落进「不知道」。
2. 「确定没做」退避后重试；「确定做不成」立刻停，记 `REJECTED`。检查：参数错误只调一次。
3. 「不知道」时先查对方。查询只答「查无记录」算查不出（原请求可能还在路上），只有对方保证它没建单、以后也不会建才算没做。查不出结果，只有对方承诺按幂等键去重才带原键重发；两样都没有就停，记 `UNKNOWN` 待核对。出现过一次「不知道」，后面的「繁忙」「拒绝」不能把结论改回「没做」。检查：不去重的对方，超时后查询答「查无记录」，也只调过一次建单。
4. 「不发两遍」本方也要记：幂等键由业务事件决定（如 `ship-订单号`），在循环外生成，调用前先按唯一约束占住。抢不到就返回已有状态，并标明是重复请求。检查：同一订单并发调两次，对方只收到一轮请求。
5. 每条退出路径都把记录改成非「进行中」。进程被杀留下的「进行中」，超时后扫成 `UNKNOWN`，不许直接放回可重发。检查：让每种异常各抛一次，没有记录停在 `SENDING`。
6. 次数、总时限、单次超时都显式给值，启动时校验；睡完会超过总时限就不睡。扫「进行中」的时限要大于总时限加单次超时。检查：配零或负数，启动失败。
7. 间隔递增并加抖动。检查：连续几次的间隔一次比一次长，且不完全相同。
8. 占位和写结果各自独立提交。调对方和睡眠都不在数据库事务里，也不持锁。检查：调用方法上没有事务注解。

归类示例（HTTP；状态码的含义以对方文档为准）：

| 现象 | 归类 | 抛什么 |
|---|---|---|
| 连接被拒、连接超时（没连上，请求没发出） | 确定没做 | `NotDone` |
| 限流 429，且对方写明未受理 | 确定没做 | `NotDone` |
| 参数错 400、422 | 确定做不成 | `Rejected` |
| 读超时、发出后连接断开 | 不知道 | `Timeout` |
| 「单号已存在」409、5xx、其余没列的 | 不知道 | `Timeout` |

客户端分不清连接超时和读超时的，一律按「不知道」。

### 骨架

示意，已编译，未运行（Java 21）。

<!-- skel -->
```java
import java.io.IOException;
import java.net.ConnectException;
import java.net.URI;
import java.net.http.*;
import java.time.Duration;
import java.util.concurrent.ThreadLocalRandom;

enum State { SENDING, DONE, REJECTED, NOT_DONE, UNKNOWN }
enum Probe { DONE, NOT_DONE, UNSURE }            // NOT_DONE：对方保证先前发出的请求没建单、以后也不会再建
// 规则 1：三类失败分开。前两类由适配器认出来，其余一律「不知道」
class NotDone extends Exception {}
class Rejected extends Exception {}
class Timeout extends Exception {}

interface Carrier {
    void create(String key, String orderId, Duration timeout) throws NotDone, Rejected, Timeout;
    default boolean dedupesByKey() { return false; }  // 对方书面承诺同键只建一单才返回 true
    default Probe query(String key, Duration timeout) { return Probe.UNSURE; }
}

/** 落库实现：表上 key 唯一。每个方法自己开事务、自己提交。 */
interface SendLog {
    // insert (key,'SENDING',now)；键已存在时 update set state='SENDING', updated_at=now where key=? and state='NOT_DONE'
    boolean claim(String key);
    State state(String key);
    // update ... set state=? where key=? and state='SENDING'
    void finish(String key, State state);
    // update ... set state='UNKNOWN' where state='SENDING' and updated_at < ?
    int expireStuck(Duration olderThan);
}

record Policy(int maxAttempts, Duration budget, Duration callTimeout, Duration firstDelay) {
    Policy {                                         // 规则 6：启动时校验
        if (maxAttempts < 1 || !budget.isPositive() || !callTimeout.isPositive() || firstDelay.toMillis() < 2)
            throw new IllegalArgumentException("重试配置不合法");
    }
}

record Result(State state, boolean duplicate) {}

final class ShipmentService {
    private final Carrier carrier;
    private final SendLog log;
    private final Policy policy;
    ShipmentService(Carrier carrier, SendLog log, Policy policy) {
        this.carrier = carrier;
        this.log = log;
        this.policy = policy;
    }

    /** 支付成功后调用。规则 8：这个方法上不开事务、不加锁。 */
    Result createShipment(String orderId) {
        String key = "ship-" + orderId;              // 规则 4：键在循环外，由业务事件决定
        if (!log.claim(key)) return new Result(log.state(key), true);
        State outcome = State.UNKNOWN;
        try {
            outcome = attempt(key, orderId);
        } finally {
            log.finish(key, outcome);                // 规则 5：任何出口都离开 SENDING
        }
        return new Result(outcome, false);
    }

    private State attempt(String key, String orderId) {
        long deadline = System.nanoTime() + policy.budget().toNanos();
        long delay = policy.firstDelay().toMillis();
        boolean maybeDone = false;
        for (int n = 1; ; n++) {
            Duration left = Duration.ofNanos(Math.max(1, deadline - System.nanoTime()));
            Duration timeout = left.compareTo(policy.callTimeout()) < 0 ? left : policy.callTimeout();
            try {
                carrier.create(key, orderId, timeout);
                return State.DONE;
            } catch (Rejected e) {                   // 规则 2：做不成，不再试
                return maybeDone ? State.UNKNOWN : State.REJECTED;
            } catch (NotDone e) {
                // 规则 2：确定没做，往下走去退避
            } catch (Timeout | RuntimeException e) { // 规则 1：认不出的也按「不知道」
                Probe p = probe(key);                // 规则 3：先查
                if (p == Probe.DONE) return State.DONE;
                maybeDone = p == Probe.UNSURE;
                if (maybeDone && !carrier.dedupesByKey()) return State.UNKNOWN;
            }
            State gaveUp = maybeDone ? State.UNKNOWN : State.NOT_DONE;
            // 规则 7：倍增加抖动
            long sleep = delay + ThreadLocalRandom.current().nextLong(delay / 2);
            // 规则 6：次数到了，或睡完就超时，不再睡
            if (n >= policy.maxAttempts() || sleep * 1_000_000 >= deadline - System.nanoTime()) return gaveUp;
            try {
                Thread.sleep(sleep);
            } catch (InterruptedException e) {
                Thread.currentThread().interrupt();
                return gaveUp;
            }
            delay *= 2;
        }
    }

    private Probe probe(String key) {                // 规则 3：查询抛错也算「查不出」
        try {
            return carrier.query(key, policy.callTimeout());
        } catch (RuntimeException e) {
            System.getLogger("ship").log(System.Logger.Level.WARNING, "查询失败 " + key, e);
            return Probe.UNSURE;
        }
    }
}

/** 适配器：把网关的异常和状态码归类。接别家时照对方文档改。 */
final class HttpCarrier implements Carrier {
    private final HttpClient http;
    private final URI base;                          // 以 / 结尾
    HttpCarrier(HttpClient http, URI base) {
        this.http = http;
        this.base = base;
    }

    @Override
    public void create(String key, String orderId, Duration timeout) throws NotDone, Rejected, Timeout {
        HttpRequest request = HttpRequest.newBuilder(base.resolve("shipments")).timeout(timeout)
                .header("Idempotency-Key", key).POST(HttpRequest.BodyPublishers.ofString(orderId)).build();
        int status;
        try {
            status = http.send(request, HttpResponse.BodyHandlers.discarding()).statusCode();
        } catch (HttpConnectTimeoutException | ConnectException e) {
            throw new NotDone();                     // 规则 1：没连上
        } catch (IOException e) {
            throw new Timeout();                     // 规则 1：读超时、断开
        } catch (InterruptedException e) {
            Thread.currentThread().interrupt();
            throw new Timeout();
        }
        if (status / 100 == 2) return;
        if (status == 429) throw new NotDone();      // 前提：对方限流时不受理
        if (status == 400 || status == 422) throw new Rejected();
        throw new Timeout();
    }

    @Override
    public Probe query(String key, Duration timeout) {
        HttpRequest request = HttpRequest.newBuilder(base.resolve("shipments/" + key)).timeout(timeout).build();
        try {
            int status = http.send(request, HttpResponse.BodyHandlers.discarding()).statusCode();
            // 规则 3：404「查无记录」不是 NOT_DONE
            return status == 200 ? Probe.DONE : Probe.UNSURE;
        } catch (IOException e) {
            return Probe.UNSURE;
        } catch (InterruptedException e) {
            Thread.currentThread().interrupt();
            return Probe.UNSURE;
        }
    }
}

final class Wiring {
    static ShipmentService shipments(URI base, SendLog log) {
        // 连接超时要小于单次超时，没连上才认得出来
        HttpClient http = HttpClient.newBuilder().connectTimeout(Duration.ofSeconds(1)).build();
        Policy p = new Policy(4, Duration.ofSeconds(10), Duration.ofSeconds(2), Duration.ofMillis(200));
        return new ShipmentService(new HttpCarrier(http, base), log, p);
    }
    /** 定时任务每分钟调一次。规则 5、6：时限远大于总时限加单次超时。 */
    static void sweep(SendLog log) {
        log.expireStuck(Duration.ofMinutes(5));
    }
}
```

本页的占位够用的情形：只要保证「这件事不发两遍」，记录只由这个方法和扫描任务改。
下面任一条成立，必须再读 [用 CAS 推进提交状态](../x8/P02-cas-advance.md) 的第二块骨架：别的入口也改这张单（取消、改地址、改金额）；过了某一步数据不许再改；`UNKNOWN` 要程序自动查单收尾；失败后带新请求号重交。

### 边界情况

- 空输入或 null：骨架没有处理，业务入口要先校验订单号，否则会占住键 `ship-null`。
- 重复或重入：抢不到键，返回已有状态和 `duplicate=true`。`NOT_DONE` 的记录可以被下一次请求重新占用。
- 并发：靠唯一键和条件更新，多实例也成立。
- 失败或超时后结果不明：记 `UNKNOWN`，不再自动重发。骨架没有处理核对，业务里要用任务或人工查清后改状态。对方的去重通常有有效期，过期后带原键重发也可能重复（推断）。
- 查询本身抛错：按「查不出」处理，对方按键去重才带原键重发，否则记 `UNKNOWN`。`query` 的实现要遵守传入的超时，总耗时最多是总时限再加一次查询超时。
- 写结果失败：`finish` 抛错时记录停在 `SENDING`，由 `sweep` 转成 `UNKNOWN`。
- 数量或时间上限：次数、总时限、单次超时都有。单次超时要靠 `Carrier` 实现遵守，循环不会打断卡住的调用。
- 长时间运行：等待占着当前线程。要等几分钟以上的，记下次执行时间交给定时任务（骨架没有处理）。

### 和规格卡不一样的地方

- 规格卡 R3、硬规则 5 要求间隔递增、封顶、带抖动。本页规则 7 和骨架没有封顶。听规格卡：加一个间隔上限。
- 规格卡 R6：对方说了过多久再来，至少等那么久。本页对 429 只按自己的间隔退避。听规格卡。
- 规格卡第 2 节把「用完后的处置」列为必填扩展点。本页只记状态、返回结果。听规格卡：给一个能重复做的处置（如开人工工单）。
- 规格卡 R13、硬规则 10：整条链路只在一层重试。本页规则没提。听规格卡。
- 规格卡 R15：发之前算上查结果时限和单次超时，放不进总时限就不发。本页规则 6 只看睡完超不超，查询也不算进总时限。听规格卡。
- 规格卡要求总时限装得下全部次数、查询和间隔，让总时限先到要显式声明。`Wiring` 里 4 次各 2 秒、3 次查询各 2 秒、间隔最长约 2.1 秒，合计 16.1 秒，总时限只有 10 秒。听规格卡：调大总时限、减次数，或写明总时限先到。
- 规格卡第 2 节、R5：声明对方去重要带保留期，过期就当对方不去重。本页的 `dedupesByKey()` 只答是不是。听规格卡：一并给出保留期。
- 规格卡 R12、硬规则 7：记录上写「最晚几点该有下一次动静」，过了才扫。本页按固定时长扫（规则 6 是总时限加单次超时，`sweep` 用 5 分钟）。听规格卡。
