# 瞬时故障隔一会儿再试（RetryTemplate）

[← 返回](README.md) · [构形页](../../../shapes/X07-retry-and-escalate.md) · 实例 `Z06-13`，贴合

现有变体都不合适，差在哪：S13 是撞车后整段重做，靠版本之类的凭据发现冲突；这里没有凭据，只看抛了什么异常。S12 是换更重的手段；这里每次做的是同一件事。

## 什么时候照它写

调用偶尔失败，过一会儿再做一次多半就好。业务例子：支付成功后调物流系统建运单，网络抖动时隔几百毫秒重试。
什么时候别用：操作不能重做（没有幂等键的扣款）；错误是确定性的（参数不对、余额不足）。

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

1. 可重试的异常用白名单列出来。检查：抛参数错误只执行一次。
2. 重做的操作带幂等键，键在循环外生成。检查：两次请求的键相同。
3. 次数和总时限都显式给值，单次调用另设超时。
4. 间隔递增并加抖动。检查：策略里倍数大于 1、抖动非零。
5. 不要在持锁或数据库事务里面重试。

示意，已编译，未运行（Java）：

<!-- stub: record Order(String id) {} interface Logistics { String create(String key, Order o); } static Logistics logistics; -->

```text
final class TransientError extends RuntimeException {}

static <T> T retry(int maxRetries, Duration budget, Callable<T> once) throws Exception {
    long deadline = System.nanoTime() + budget.toNanos();
    long delay = 200;
    for (int attempt = 0; ; attempt++) {
        try {
            return once.call();
        } catch (TransientError e) {                         // 白名单
            long sleep = delay + ThreadLocalRandom.current().nextLong(100);
            boolean tooLate = System.nanoTime() + sleep * 1_000_000 >= deadline;
            if (attempt >= maxRetries || tooLate) throw e;
            Thread.sleep(sleep);                             // 中断直接抛出
            delay *= 2;
        }
    }
}

void createShipment(Order order) throws Exception {
    String key = "ship-" + order.id();                       // 循环外生成
    // logistics 客户端自己要设单次调用超时，超时抛 TransientError
    retry(3, Duration.ofSeconds(5), () -> logistics.create(key, order));
}
```

和构形页不一样的地方（这个变体还没有规格卡）：

- 判定依据是异常类型，不是冲突凭据，也没有升级阶梯。
- 构形页要求「保证可以重做」，这里框架只写循环，不检查。
