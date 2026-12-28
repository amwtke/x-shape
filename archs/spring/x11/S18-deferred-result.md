# 结果晚点给，只交接一次（`DeferredResult`）

[← 返回](README.md) · [规格卡](../../../shapes/S18-request-completion.md) · 实例 `Z25-09`，贴合 · [直接看「照着写」](#照着写)

## 什么时候照它写

结果由另一个线程、另一条消息给出，而接收方可能还没就位。需要让「给结果」和「挂接收方」谁先到都行，且最多交接一次。

例子：下单后等支付网关回调。回调线程写结果，超时线程写「支付超时」，只有先到的那个算数。

什么时候别用：当场就能算出结果；或者结果有多个、陆续到来（这是流，不是一次性结果）。

## 框架固定的流程

给结果这一侧。锁内只做决定，回调放到锁外调。

<!-- src: spring-web/src/main/java/org/springframework/web/context/request/async/DeferredResult.java:227-255 -->
```java
private boolean setResultInternal(@Nullable Object result) {
	// Immediate expiration check outside of the result lock
	if (isSetOrExpired()) {
		return false;
	}
	DeferredResultHandler resultHandlerToUse;
	synchronized (this) {
		// Got the lock in the meantime: double-check expiration status
		if (isSetOrExpired()) {
			return false;
		}
		// At this point, we got a new result to process
		this.result = result;
		resultHandlerToUse = this.resultHandler;
		if (resultHandlerToUse == null) {
			// No result handler set yet -> let the setResultHandler implementation
			// pick up the result object and invoke the result handler for it.
			return true;
		}
		// Result handler available -> let's clear the stored reference since
		// we don't need it anymore.
		this.resultHandler = null;
	}
	// If we get here, we need to process an existing result object immediately.
	// The decision is made within the result lock; just the handle call outside
	// of it, avoiding any deadlock potential with Servlet container locks.
	resultHandlerToUse.handleResult(result);
	return true;
}
```

挂接收方这一侧，和上面对称。

<!-- src: spring-web/src/main/java/org/springframework/web/context/request/async/DeferredResult.java:186-214 -->
```java
public final void setResultHandler(DeferredResultHandler resultHandler) {
	Assert.notNull(resultHandler, "DeferredResultHandler is required");
	// Immediate expiration check outside of the result lock
	if (this.expired) {
		return;
	}
	Object resultToHandle;
	synchronized (this) {
		// Got the lock in the meantime: double-check expiration status
		if (this.expired) {
			return;
		}
		resultToHandle = this.result;
		if (resultToHandle == RESULT_NONE) {
			// No result yet: store handler for processing once it comes in
			this.resultHandler = resultHandler;
			return;
		}
	}
	// If we get here, we need to process an existing result object immediately.
	// The decision is made within the result lock; just the handle call outside
	// of it, avoiding any deadlock potential with Servlet container locks.
	try {
		resultHandler.handleResult(resultToHandle);
	}
	catch (Throwable ex) {
		logger.debug("Failed to process async result", ex);
	}
}
```

读法：

- 结果先到：存进 `result`，等接收方来取。
- 接收方先到：存进 `resultHandler`，结果一到就取走并置空。
- 第二次给结果返回 `false`，不抛错。
- 请求结束后 `expired` 置位，之后挂接收方直接返回。

超时和出错也走同一个入口。所以它们和正常结果抢的是同一个名额。

<!-- src: spring-web/src/main/java/org/springframework/web/context/request/async/DeferredResult.java:315-330 -->
```java
@Override
public <S> boolean handleError(NativeWebRequest request, DeferredResult<S> result, Throwable t) {
	try {
		if (errorCallback != null) {
			errorCallback.accept(t);
		}
	}
	finally {
		try {
			setResultInternal(t);
		}
		catch (Throwable ex) {
			logger.debug("Failed to handle error result", ex);
		}
	}
	return false;
```

## 实现者写什么

业务代码只调 `setResult` / `setErrorResult`，外加三个钩子 `onTimeout`、`onError`、`onCompletion`。接收方由框架挂：

<!-- src: spring-web/src/main/java/org/springframework/web/context/request/async/WebAsyncManager.java:456-459 -->
```java
deferredResult.setResultHandler(result -> {
	result = interceptorChain.applyPostProcess(this.asyncWebRequest, deferredResult, result);
	setConcurrentResultAndDispatch(result);
});
```

超时兜底也只是又一个「给结果」的人。框架自带的实现：

<!-- src: spring-web/src/main/java/org/springframework/web/context/request/async/TimeoutDeferredResultProcessingInterceptor.java:29-33 -->
```java
@Override
public <T> boolean handleTimeout(NativeWebRequest request, DeferredResult<T> result) throws Exception {
	result.setErrorResult(new AsyncRequestTimeoutException());
	return false;
}
```

## 写错了谁来拦

基本靠返回值和约定。

| 写错 | 结果 |
|---|---|
| 不看 `setResult` 的返回值 | 晚到的结果被丢掉，没有异常、这段代码里也不记日志 |
| 把 `true` 当成「客户端收到了」 | `true` 只表示结果占到了名额。接收方还没挂上时请求就结束，它不会被调；调了也可能因请求已结束而不再派发 |
| 接收方抛异常 | 结果不重发。先挂接收方时，异常抛给调 `setResult` 的线程；先给结果时，只记 debug 日志 |
| `onTimeout` 等钩子登记两次 | 字段是单个的，后一次静默覆盖前一次 |
| 超时、没给默认值，回调里也没给结果 | 框架写入 `AsyncRequestTimeoutException` |

另外，`onError` 不管有没有设回调，都会把异常当结果写进去。想给别的值，要在回调里先写。

## 照着写

### 规则

1. 写业务结论处检查返回值。`false` 表示对方已拿到别的结论或走了，要走补偿（兜底的 `UNKNOWN` 没抢到不用管）。检查：交付业务结论的调用没有丢弃返回值。
2. 业务结论先落库，再交给等待方。检查：落库语句在 `complete` 之前。
3. `true` 也不代表对方收到了，必须能按单号查。检查：有查询入口。
4. 每个等待都有超时，超时给「结果不明」，不给「失败」。检查：超时值是 `UNKNOWN`。
5. 接收方只能挂一次。检查：第二次挂抛异常。
6. 同一单号同时只能有一个等待，等待总数有上限。检查：重复或超限的登记被拒。
7. 接收方抛异常只记日志，结果不重发。检查：写结果的线程不会收到它。
8. 对方断开时作废这次等待。检查：断开后接收方不再被调。

### 骨架

示意，已编译，未运行（Java 21）。

<!-- skel -->
```java
import java.util.*;
import java.util.concurrent.*;
import java.util.function.Consumer;

final class Reply<T> {
    private static final System.Logger LOG = System.getLogger("reply");
    private T result;
    private Consumer<T> receiver;
    private boolean done, expired, attached;

    boolean complete(T value) {
        Consumer<T> r;
        synchronized (this) {
            if (expired || done) return false;
            done = true;
            result = Objects.requireNonNull(value);
            r = receiver;
            receiver = null;
        }
        if (r != null) deliver(r, value);       // 锁外调回调
        return true;
    }
    void attach(Consumer<T> r) {
        T value;
        synchronized (this) {
            if (attached) throw new IllegalStateException("接收方只能挂一次");   // 规则 5
            attached = true;
            if (expired) return;
            if (!done) { receiver = r; return; }
            value = result;
        }
        deliver(r, value);
    }
    synchronized void expire() { expired = true; receiver = null; }
    private void deliver(Consumer<T> r, T value) {
        try { r.accept(value); }
        catch (RuntimeException ex) { LOG.log(System.Logger.Level.WARNING, "交付失败 " + value, ex); }   // 规则 7
    }
}

enum PayStatus { PAID, UNKNOWN }

final class PendingPayments {                    // 装配：全进程一份
    private final Map<String, Reply<PayStatus>> waiting = new ConcurrentHashMap<>();
    private final ScheduledExecutorService timer;
    private final long timeoutSeconds;
    private final Semaphore slots;
    PendingPayments(ScheduledExecutorService timer, long timeoutSeconds, int max) {
        if (timeoutSeconds <= 0 || max <= 0) throw new IllegalStateException("超时和上限必须大于 0");
        this.timer = timer;
        this.timeoutSeconds = timeoutSeconds;
        this.slots = new Semaphore(max);
    }
    Reply<PayStatus> open(String orderId) {
        Objects.requireNonNull(orderId);             // 拿名额之前查，否则下面抛空指针时名额漏掉
        if (!slots.tryAcquire()) throw new RejectedExecutionException("等待已满");    // 规则 6
        Reply<PayStatus> reply = new Reply<>();
        if (waiting.putIfAbsent(orderId, reply) != null) {                          // 规则 6
            slots.release();
            throw new IllegalStateException("已在等待: " + orderId);
        }
        // 规则 4
        try { timer.schedule(() -> finish(orderId, reply, PayStatus.UNKNOWN), timeoutSeconds, TimeUnit.SECONDS); }
        catch (RejectedExecutionException ex) { remove(orderId, reply); throw ex; }
        return reply;
    }
    boolean finish(String orderId, Reply<PayStatus> reply, PayStatus status) {
        boolean won = reply.complete(status);
        remove(orderId, reply);
        return won;
    }
    void abandon(String orderId) {
        Reply<PayStatus> reply = waiting.get(orderId);
        if (reply == null) return;
        reply.expire();                                                             // 规则 8
        remove(orderId, reply);
    }
    Reply<PayStatus> get(String orderId) { return waiting.get(orderId); }
    private void remove(String orderId, Reply<PayStatus> reply) {
        if (waiting.remove(orderId, reply)) slots.release();
    }
}

interface Orders {
    boolean recordPaid(String orderId);          // 订单已关闭返回 false；重复回调返回 true
    String status(String orderId);
}
interface Gateway { void pay(String orderId); }
interface Followup { void refund(String orderId); void pushPaid(String orderId); }

final class PaymentEndpoints {                   // 调用方
    private final PendingPayments pending;
    private final Orders orders;
    private final Gateway gateway;
    private final Followup followup;
    PaymentEndpoints(PendingPayments pending, Orders orders, Gateway gateway, Followup followup) {
        this.pending = pending; this.orders = orders; this.gateway = gateway; this.followup = followup;
    }
    void submit(String orderId, Consumer<PayStatus> respond) {
        Reply<PayStatus> reply = pending.open(orderId);
        reply.attach(respond);
        try { gateway.pay(orderId); }
        catch (RuntimeException ex) { pending.finish(orderId, reply, PayStatus.UNKNOWN); }  // 可能已扣款
    }
    void onGatewayPaid(String orderId) {
        if (!orders.recordPaid(orderId)) { followup.refund(orderId); return; }      // 规则 2：先落库
        Reply<PayStatus> reply = pending.get(orderId);
        // 规则 1：没交出去就另行通知
        if (reply == null || !pending.finish(orderId, reply, PayStatus.PAID)) followup.pushPaid(orderId);
    }
    void onClientGone(String orderId) { pending.abandon(orderId); }
    String query(String orderId) { return orders.status(orderId); }                  // 规则 3
}
```

### 边界情况

- 空单号：`open` 一开始就抛空指针。
- 超时回调在定时线程上调接收方：接收方里不要做慢操作，否则别的超时跟着推迟。
- 重复回调：`recordPaid` 幂等；第二次找不到等待，可能多推一次通知，推送端要能重复。
- 回调、超时并发：`Reply` 的锁保证只有一个赢。
- 上限：见规则 6。已结束的超时任务仍留在定时器里到点空跑。
- 多实例部署：回调可能落到别的节点。骨架没有处理，业务里要广播结果，或让用户只靠查询。
- 进程重启：等待全丢，结论靠库里的订单状态。

### 和规格卡不一样的地方

- 规格卡说完成回调恰好一次。框架是**最多一次**：请求先过期就不调。听规格卡的意图，所以结论落库并可查。
- 规格卡要求声明取消方式。这里只有「对方走了，作废等待」，不撤销支付本身。要撤销听规格卡另加。
- 规格卡要求提交失败抛异常。框架重复给结果只返回 `false`，**这里照本页**：多个来源抢着给结果是正常情况。
- 规格卡现在要求超时记「未知」的接查单请求，查单总窗口盖住对方结果定死的时间（R10、硬规则 10）。骨架只靠网关回调落库，回调丢了订单一直不明。听规格卡，业务里另接查单。
