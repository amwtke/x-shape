# 异步请求到点了，按固定顺序收场（WebAsyncManager）

[← 返回](README.md) · [规格卡](../../../shapes/S36-request-deadline.md) · 实例 [`Z25-10`](cases/Z25-10.md)，贴合 · [直接看「照着写」](#照着写)

## 什么时候照它写

请求交给后台处理，调用方在等。到点还没结果，要给一个确定的答复，而且「按时完成」和「超时」只能生效一个。

业务例子：下单后等风控结果，最多 5 秒。超时回「审核中」，晚到的结果不能再覆盖这个答复。

别用的时候：盯的是长期在线的对方有没有动静。那是心跳（S37）。

## 框架固定的流程

计时归 Servlet 容器。框架只登记到点后做什么：问拦截器链，有结果就派发。
<!-- src: spring-web/src/main/java/org/springframework/web/context/request/async/WebAsyncManager.java:321-329 -->
```java
this.asyncWebRequest.addTimeoutHandler(() -> {
	if (logger.isDebugEnabled()) {
		logger.debug("Servlet container timeout notification for " + formatUri(this.asyncWebRequest));
	}
	Object result = interceptorChain.triggerAfterTimeout(this.asyncWebRequest, callable);
	if (result != CallableProcessingInterceptor.RESULT_NONE) {
		setConcurrentResultAndDispatch(result);
	}
});
```

Callable 这条路：先取消任务，依次问拦截器，第一个给出结果的生效。链尾的默认拦截器给出 `AsyncRequestTimeoutException`。

<!-- src: spring-web/src/main/java/org/springframework/web/context/request/async/CallableInterceptorChain.java:80-97 -->
```java
public Object triggerAfterTimeout(NativeWebRequest request, Callable<?> task) {
	cancelTask();
	for (CallableProcessingInterceptor interceptor : this.interceptors) {
		try {
			Object result = interceptor.handleTimeout(request, task);
			if (result == CallableProcessingInterceptor.RESPONSE_HANDLED) {
				break;
			}
			else if (result != CallableProcessingInterceptor.RESULT_NONE) {
				return result;
			}
		}
		catch (Throwable ex) {
			return ex;
		}
	}
	return CallableProcessingInterceptor.RESULT_NONE;
}
```

完成和超时都走同一个入口，一次比较换状态，只认先到的：

<!-- src: spring-web/src/main/java/org/springframework/web/context/request/async/WebAsyncManager.java:480-494 -->
```java
private void setConcurrentResultAndDispatch(@Nullable Object result) {
	Assert.state(this.asyncWebRequest != null, "AsyncWebRequest must not be null");
	synchronized (WebAsyncManager.this) {
		if (!this.state.compareAndSet(State.ASYNC_PROCESSING, State.RESULT_SET)) {
			if (logger.isDebugEnabled()) {
				logger.debug("Async result already set: [" + this.state.get() + "], " +
						"ignored result for " + formatUri(this.asyncWebRequest));
			}
			return;
		}

		this.concurrentResult = result;
		if (logger.isDebugEnabled()) {
			logger.debug("Async result set for " + formatUri(this.asyncWebRequest));
		}
```

## 实现者写什么

`WebAsyncTask.onTimeout` 给一个返回替代结果的 Callable。`DeferredResult` 可以给超时默认值，也可以给 `onTimeout` 回调：

<!-- src: spring-web/src/main/java/org/springframework/web/context/request/async/DeferredResult.java:293-314 -->
```java
public <S> boolean handleTimeout(NativeWebRequest request, DeferredResult<S> result) {
	boolean continueProcessing = true;
	try {
		if (timeoutCallback != null) {
			timeoutCallback.run();
		}
	}
	finally {
		Object value = timeoutResult.get();
		if (value != RESULT_NONE) {
			continueProcessing = false;
			try {
				setResultInternal(value);
			}
			catch (Throwable ex) {
				logger.debug("Failed to handle timeout result", ex);
			}
		}
	}
	return continueProcessing;
}

```

## 写错了谁来拦

`Callable` 这条链里，回调抛的异常直接当结果（上面 `catch`）。迟到的 `setResult` 返回 false，不报错。`DeferredResult` 这条链里，一旦已有结果或某个拦截器返回 false，后面的不再问。

要当心的几处：

- **`WebAsyncTask` 的超时回调返回 `null`，`null` 就是最终结果**，默认的 503 不会出现。
- 先取消任务，再问拦截器。任务若很快响应中断并抛错，这个异常可能抢在超时答复前面成为最终结果（按代码顺序推断）。
- 取消只是发中断。任务不理会中断，扣款之类的副作用照样发生。
- `DeferredResult` 超时不会停掉你的后台工作。要看 `setResult` 的返回值。
- 前面的拦截器一给结果，后面的 `handleTimeout` 不再被调。清理工作放 `afterCompletion`。
- 不设超时值就用容器默认值。

## 照着写

### 规则

1. 每个请求有正数超时和“再等”次数上限，装配时校验。检查：传 0 或负数启动失败。
2. 超时回调只回三种结果（已处理、再等、放弃）；抛异常或回 `null` 按放弃。检查：回调抛错时调用方仍拿到答复。
3. 完成和超时用同一个“只成功一次”的动作收尾。检查：两者同时到，调用方只看到一个结果。
4. 迟到的结果或错误交给 `LateSink`，记不上也不许吞。检查：超时后到达的结果有记录。
5. 再等到了次数上限就收场。检查：回调一直说再等，最终仍有答复。
6. 超时先查对方，查询自带更短的期限。检查：查询接口挂住时回调不被无限卡住。
7. 超时不等于没做：按订单号幂等，放弃时回“处理中”不回“失败”。检查：放弃的答复不是失败。
8. 分钟级以上的期限落库，不靠内存定时器。检查：重启后到期订单仍被处理。

### 骨架

示意，已编译，未运行（Java 21）。秒级等待、进程重启丢了调用方也断开的场合用第一块；关单这类一条都不能丢的用第二块。

<!-- skel -->
```java
import java.time.*;
import java.util.*;
import java.util.concurrent.*;
import java.util.concurrent.atomic.*;

record Order(String id) {}
record Reply(String state) { static final Reply PENDING = new Reply("PENDING"); }
sealed interface Verdict {
    record Handled(Reply reply) implements Verdict {}
    record WaitMore(Duration delay) implements Verdict {}
    record GiveUp() implements Verdict {}
}
interface RiskClient {
    CompletableFuture<Reply> submit(Order order);   // 按订单号幂等
    CompletableFuture<Optional<Reply>> query(String orderId);
}
interface TimeoutHandler { Verdict onTimeout(Order order); }
interface LateSink { void record(String orderId, Reply reply, Throwable error); }
record Policy(Duration timeout, int maxWaits, TimeoutHandler handler) {
    Policy {
        // 规则 1：装配时校验
        if (timeout == null || timeout.toMillis() <= 0 || maxWaits < 0 || handler == null)
            throw new IllegalArgumentException("超时配置不对");
    }
}
final class Deadlines {
    private final ScheduledExecutorService timer;
    private final Executor workers;
    private final LateSink late;
    Deadlines(ScheduledExecutorService t, Executor w, LateSink l) { timer = t; workers = w; late = l; }
    CompletableFuture<Reply> watch(Order order, CompletableFuture<Reply> work, Policy policy) {
        CompletableFuture<Reply> out = new CompletableFuture<>();
        arm(order, policy, out, policy.timeout(), 0);
        work.whenComplete((reply, error) -> {
            Reply done = error == null && reply != null ? reply : Reply.PENDING;
            // 规则 3：只成功一次；规则 4：迟到的另有去处
            // 按时到达的错误也记下，不让原始异常消失
            if (!out.complete(done) || error != null) {
                try { late.record(order.id(), reply, error); }
                catch (RuntimeException e) { System.err.println("结果没记上 " + order.id() + " " + reply + " " + e); }
            }
        });
        return out;
    }
    private void arm(Order order, Policy policy, CompletableFuture<Reply> out, Duration delay, int waited) {
        ScheduledFuture<?> timing = timer.schedule(
                () -> workers.execute(() -> expire(order, policy, out, waited)),
                delay.toMillis(), TimeUnit.MILLISECONDS);
        out.whenComplete((r, e) -> timing.cancel(false));
    }
    private void expire(Order order, Policy policy, CompletableFuture<Reply> out, int waited) {
        if (out.isDone()) return;
        Verdict verdict;
        // 规则 2：回调出错或回 null 按放弃
        try { verdict = policy.handler().onTimeout(order); }
        catch (RuntimeException e) { verdict = new Verdict.GiveUp(); }
        if (verdict instanceof Verdict.Handled h && h.reply() != null) out.complete(h.reply());
        // 规则 5：再等有上限
        else if (verdict instanceof Verdict.WaitMore w && waited < policy.maxWaits()
                && w.delay() != null && w.delay().toMillis() > 0)
            arm(order, policy, out, w.delay(), waited + 1);
        // 规则 7：放弃回处理中，不回失败
        else out.complete(Reply.PENDING);
    }
}
final class OrderRisk {
    private final RiskClient risk;
    private final Deadlines deadlines;
    private final Policy policy;
    OrderRisk(RiskClient r, Deadlines d) {
        risk = r;
        deadlines = d;
        this.policy = new Policy(Duration.ofSeconds(5), 1, this::onTimeout);
    }
    private Verdict onTimeout(Order order) {
        // 规则 6：查单自带更短期限
        Optional<Reply> found = risk.query(order.id()).orTimeout(500, TimeUnit.MILLISECONDS).join();
        return found.<Verdict>map(Verdict.Handled::new)
                .orElseGet(() -> new Verdict.WaitMore(Duration.ofSeconds(1)));
    }
    CompletableFuture<Reply> submit(Order order) {
        Objects.requireNonNull(order, "order");
        return deadlines.watch(order, risk.submit(order), policy);
    }
}
final class Assembly {
    static OrderRisk wire(RiskClient risk, LateSink late, ScheduledExecutorService timer, Executor workers) {
        return new OrderRisk(risk, new Deadlines(timer, workers, late));
    }
}
```

关单这类长期限，状态和期限一起落库：

<!-- skel -->
```java
import java.time.*;
import java.util.*;
import java.util.concurrent.*;

enum State { PENDING, PAID, CLOSING, CLOSED }
record Row(State state, Instant payBy) {}
interface Stock { void release(String orderId); }   // 要幂等
interface Pay {
    boolean paid(String orderId);   // 自带超时
    void refund(String orderId);    // 要幂等
}
final class PayDeadline {
    private final Map<String, Row> table = new ConcurrentHashMap<>();   // 代替订单表
    private final Clock clock;
    private final Stock stock;
    private final Pay pay;
    PayDeadline(Clock clock, Stock stock, Pay pay) { this.clock = clock; this.stock = stock; this.pay = pay; }

    void create(String orderId) {
        // 规则 8：期限和订单一起落库
        Row row = new Row(State.PENDING, clock.instant().plus(Duration.ofMinutes(30)));
        if (table.putIfAbsent(orderId, row) != null) throw new IllegalStateException("订单已存在");
    }
    // 相当于 update ... set state=to where id=? and state=from
    private boolean move(String id, State from, State to) {
        Row row = table.get(id);
        return row != null && row.state() == from && table.replace(id, row, new Row(to, row.payBy()));
    }
    void onPaid(String orderId) {
        // 规则 3：和关单抢同一个状态；规则 4：抢输了退款，不丢
        if (!move(orderId, State.PENDING, State.PAID)) {
            Row row = table.get(orderId);
            if (row == null || row.state() != State.PAID) pay.refund(orderId);
        }
    }
    // 装配处启动时调一次
    void start(ScheduledExecutorService timer) {
        timer.scheduleWithFixedDelay(this::sweep, 1, 1, TimeUnit.MINUTES);
    }
    void sweep() {
        Instant now = clock.instant();
        table.forEach((id, row) -> {
            boolean due = row.state() == State.PENDING && !now.isBefore(row.payBy());
            if (!due && row.state() != State.CLOSING) return;
            try {
                // 规则 6：关单前先问支付渠道
                if (row.state() == State.PENDING && pay.paid(id)) { move(id, State.PENDING, State.PAID); return; }
                if (row.state() == State.PENDING && !move(id, State.PENDING, State.CLOSING)) return;
                stock.release(id);   // 失败就停在 CLOSING，下轮重做
                move(id, State.CLOSING, State.CLOSED);
            } catch (RuntimeException e) {
                System.err.println("关单失败，下轮重试 " + id + " " + e);
            }
        });
    }
}
```

### 边界情况

- 空输入或 null：订单为空抛错；对方回 `null` 按“处理中”。
- 重复或重入：同一订单重复提交靠对方按订单号幂等；重复建单被拒。
- 并发：第一块靠 `complete` 只成功一次，第二块靠条件更新。
- 失败或结果不明：回“处理中”，迟到结果和调用错误进 `LateSink`；骨架不取消对方调用。`submit` 本身当场抛错时直接抛给调用方。
- 取值：5 秒、查单 500 毫秒、再等 1 秒 1 次、30 分钟付款期、每分钟巡检都是示意值。总等待按调用方能等多久定，查单期限按查询接口的正常耗时定且远小于总等待，付款期按业务规定，巡检间隔按能容忍晚关多久定。
- 时钟：第一块用定时器的相对时间；第二块用注入的 `Clock`，多实例落库时改用数据库时间。
- 数量或时间上限：第一块最多 5 秒加 1 秒，另加查单耗时；在途个数没限，业务里要限并发。第二块没分页，业务里要分批查到期单。
- 长时间运行：计时器随结果取消；执行器由装配处关闭。

### 和规格卡不一样的地方

- Spring 的回调没有“再等”这一项。听规格卡：用三种结果。
- Spring 丢掉迟到结果，最多记一条调试日志。听规格卡：迟到的必须有去处。
- 计时在 Spring 里归 Servlet 容器。Web 异步请求照本页用 `DeferredResult`，理由是连接的超时只有容器知道；其余场合听规格卡，由自己的引擎计时。
