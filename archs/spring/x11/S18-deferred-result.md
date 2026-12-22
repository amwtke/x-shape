# 结果晚点给，只交接一次（`DeferredResult`）

[← 返回](README.md) · [规格卡](../../../shapes/S18-request-completion.md) · 实例 `Z25-09`，贴合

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

规则：

1. 每个写结果的地方都检查返回值。`false` 时走补偿（例如支付成功但请求已超时，要记账或退款）。
2. 业务结论先落库，再 `setResult`。内存里的交接不能当账本。
3. `true` 之后也不假设对方收到。提供按单号查询。
4. 每个对象设超时和超时默认值。
5. 一个钩子只登记一次；多件事写在同一个回调里。

示意，已编译，未运行（Java）：

```text
final class PaymentReply {
    private static final Object NONE = new Object();
    private Object result = NONE;
    private Consumer<Object> receiver;
    private boolean expired, attached;

    boolean complete(Object value) {
        Consumer<Object> r;
        synchronized (this) {
            if (expired || result != NONE) return false;
            result = value;
            r = receiver; receiver = null;
        }
        if (r != null) r.accept(value);
        return true;
    }

    void attach(Consumer<Object> r) {
        Object v;
        synchronized (this) {
            if (expired || attached) return;  // 只挂一次
            attached = true;
            v = result;
            if (v == NONE) { receiver = r; return; }
        }
        r.accept(v);
    }
    synchronized void expire() { expired = true; }
    void timeoutAfter(ScheduledExecutorService t, long s, Object v) { t.schedule(() -> complete(v), s, TimeUnit.SECONDS); }
}
```

和规格卡不一样的地方：

- 规格卡说完成回调「恰好一次」。这里是**最多一次**：请求先过期，接收方一次也不调。
- 没有取消入口。请求方断开只体现为 `onError` / `onCompletion`。
- 同步拒绝不抛错，只返回 `false`。
