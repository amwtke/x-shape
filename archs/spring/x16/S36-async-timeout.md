# 异步请求到点了，按固定顺序收场（WebAsyncManager）

[← 返回](README.md) · [规格卡](../../../shapes/S36-request-deadline.md) · 实例 `Z25-10`，贴合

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

`Callable` 这条链里，回调抛的异常直接当结果（上面 `catch`）。迟到的 `setResult` 返回 false，不报错。`DeferredResult` 这条链里，一旦已有结果或返回 false 就停：

<!-- src: spring-web/src/main/java/org/springframework/web/context/request/async/DeferredResultInterceptorChain.java:64-73 -->
```java
public void triggerAfterTimeout(NativeWebRequest request, DeferredResult<?> deferredResult) throws Exception {
	for (DeferredResultProcessingInterceptor interceptor : this.interceptors) {
		if (deferredResult.isSetOrExpired()) {
			return;
		}
		if (!interceptor.handleTimeout(request, deferredResult)){
			break;
		}
	}
}
```

要当心的几处：

- **`WebAsyncTask` 的超时回调返回 `null`，`null` 就是最终结果**，默认的 503 不会出现。
- 先取消任务，再问拦截器。任务若很快响应中断并抛错，这个异常可能抢在超时答复前面成为最终结果（按代码顺序推断）。
- 取消只是发中断。任务不理会中断，扣款之类的副作用照样发生。
- `DeferredResult` 超时不会停掉你的后台工作。要看 `setResult` 的返回值。
- 前面的拦截器一给结果，后面的 `handleTimeout` 不再被调。清理工作放 `afterCompletion`。
- 不设超时值就用容器默认值。

## 照着写

规则：

1. 每个异步请求显式写超时值。
2. 超时回调必须返回非空的业务答复，或抛异常。
3. 完成和超时用同一个「只成功一次」的动作收尾。
4. 迟到的结果必须有去处：记录、补偿或异步通知，不许丢。
5. 有副作用的任务要能查状态、能撤销；不能指望取消。

示意，已编译，未运行（Java）：

<!-- stub: record Order(String id) {} record Verdict(boolean pass) {} -->
<!-- stub: record Reply(String state) { static Reply pending(String id) { return new Reply("PENDING"); } static Reply of(Verdict v) { return new Reply("DONE"); } } -->
<!-- stub: interface RiskClient { CompletableFuture<Verdict> check(Order o); } interface Ledger { void recordLate(String id, Verdict v, Throwable e); } -->

```text
final class RiskWait {
    CompletableFuture<Reply> submit(Order order, RiskClient risk,
            ScheduledExecutorService timer, Ledger ledger) {
        CompletableFuture<Reply> reply = new CompletableFuture<>();
        ScheduledFuture<?> deadline = timer.schedule(
                () -> { reply.complete(Reply.pending(order.id())); },
                5, TimeUnit.SECONDS);

        risk.check(order).whenComplete((verdict, error) -> {
            Reply done = error == null
                    ? Reply.of(verdict) : Reply.pending(order.id());
            if (reply.complete(done)) {
                deadline.cancel(false);
            } else {
                try { ledger.recordLate(order.id(), verdict, error); }   // 迟到的结果或错误
                catch (RuntimeException e) { System.err.println("迟到结果没记上 " + order.id() + ": " + e); }
            }
        });
        return reply;
    }
}
```

和规格卡不一样的地方：

- 计时的是宿主容器，框架只管处置和收尾。
- 处置结果里没有「再等等、重新计时」这一项。
- 迟到的结果会被丢掉，框架最多记一条调试日志。
