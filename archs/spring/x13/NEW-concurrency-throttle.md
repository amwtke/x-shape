# 限同时在场个数：占一个还一个（ConcurrencyThrottleSupport）

[← 返回](README.md) · [构形说明](../../../shapes/X13-limits-and-backpressure.md) · 实例 `Z12-10`，贴合

现有变体都不合适：[S25](../../../shapes/S25-constraint-aggregation.md) 管多方提要求取最严；[S26](../../../shapes/S26-hierarchical-charge.md) 要逐层记账到顶；[S27](../../../shapes/S27-watermark-backpressure.md) 要高低两条水位。这里只有一层计数，用完归还。

**到上限后怎么办：五种写法怎么选**

| 到上限后 | 什么时候选 | 页 |
|---|---|---|
| 让新来的等，或当场拒 | 限同时在场的个数，走一个腾一个 | [名额闸](NEW-concurrency-throttle.md) |
| 停收，下游再要时续收 | 下游要多少给多少，上游能暂停 | [按需放行](NEW-demand-backpressure.md) |
| 这一次直接失败 | 限单个请求自己的大小或步数，不跨请求记账 | [单次死上限](NEW-hard-cap.md) |
| 换个地方继续收，再越一条线才拒 | 内容必须收下，内存放不下 | [越线转存](NEW-spill-to-disk.md) |
| 丢最旧的，或断开对方 | 往慢的一方推消息，不能让它拖住自己 | [丢旧或断开](NEW-drop-or-disconnect.md) |

## 什么时候照它写

一段代码同时跑的份数有上限，跑完就腾出名额。超过上限时，调用方要么排队等，要么马上被拒。

业务例子：调支付渠道的下单接口，对方只许同时 20 个在途请求。第 21 个等最多 2 秒，还没名额就回「系统忙」。

别用的时候：限的是「每秒多少次」或「当天累计金额」。它们不随请求结束归还，这个写法管不了。

## 框架固定的流程

进门：上限为 0 直接拒；满了走 `onLimitReached`；能过才把计数加一。

<!-- src: spring-core/src/main/java/org/springframework/util/ConcurrencyThrottleSupport.java:126-145 -->
```java
protected void beforeAccess() {
	if (this.concurrencyLimit == NO_CONCURRENCY) {
		onAccessRejected("Concurrency limit set to NO_CONCURRENCY - not allowed to enter");
	}
	if (this.concurrencyLimit > 0) {
		this.concurrencyLock.lock();
		try {
			if (this.concurrencyCount >= this.concurrencyLimit) {
				onLimitReached();
			}
			if (logger.isDebugEnabled()) {
				logger.debug("Entering throttle at concurrency count " + this.concurrencyCount);
			}
			this.concurrencyCount++;
		}
		finally {
			this.concurrencyLock.unlock();
		}
	}
}
```

满了怎么办：超时设 0 立即拒；大于 0 限时等；默认 -1 一直等。

<!-- src: spring-core/src/main/java/org/springframework/util/ConcurrencyThrottleSupport.java:155-183 -->
```java
protected void onLimitReached() {
	long timeout = this.concurrencyAccessTimeout;
	if (timeout == 0) {
		onAccessRejected("Concurrency limit reached: " + getConcurrencyLimit());
	}
	long deadline = System.nanoTime() + TimeUnit.MILLISECONDS.toNanos(timeout);
	boolean interrupted = false;
	while (this.concurrencyCount >= this.concurrencyLimit) {
		if (interrupted) {
			onAccessRejected("Thread was interrupted while waiting for access " +
					"but concurrency limit still does not allow for entering: " + getConcurrencyLimit());
		}
		if (logger.isDebugEnabled()) {
			logger.debug("Concurrency count " + this.concurrencyCount +
					" has reached limit " + this.concurrencyLimit + " - blocking");
		}
		try {
			if (timeout > 0) {
				long waitTime = deadline - System.nanoTime();
				if (this.concurrencyCondition.awaitNanos(waitTime) <= 0 &&
						this.concurrencyCount >= this.concurrencyLimit) {
					onAccessRejected("Timeout reached while waiting for access within concurrency limit: " +
							getConcurrencyLimit());
					timeout = -1;  // onAccessRejected did not throw - fall back to blocking
				}
			}
			else {
				this.concurrencyCondition.await();
			}
```

出门时计数减一并唤醒一个等待者（`afterAccess`，同一文件 212 行起）。

## 实现者写什么

最小的实现是一个拦截器：进门在 `try` 外，归还在 `finally` 里。

<!-- src: spring-aop/src/main/java/org/springframework/aop/interceptor/ConcurrencyThrottleInterceptor.java:54-63 -->
```java
@Override
public @Nullable Object invoke(MethodInvocation methodInvocation) throws Throwable {
	beforeAccess();
	try {
		return methodInvocation.proceed();
	}
	finally {
		afterAccess();
	}
}
```

跨线程时更要小心。`SimpleAsyncTaskExecutor` 在提交线程占名额，任务线程的 `finally` 里还（同文件 `TaskTrackingRunnable.run`）。线程没启动起来，提交方当场还：

<!-- src: spring-core/src/main/java/org/springframework/core/task/SimpleAsyncTaskExecutor.java:322-332 -->
```java
if (isThrottleActive() && startTimeout > TIMEOUT_IMMEDIATE) {
	this.concurrencyThrottle.beforeAccess();
	try {
		doExecute(new TaskTrackingRunnable(taskToUse, future));
	}
	catch (Throwable ex) {
		// Release concurrency permit if thread creation fails
		this.concurrencyThrottle.afterAccess();
		throw new TaskRejectedException("Failed to start execution thread for task: " + task, ex);
	}
}
```

用注解 `@ConcurrencyLimit` 时不用自己写。方法上标的各算各的；只标在类上的方法共用一个计数。

## 写错了谁来拦

忘了归还、归还两次：没人拦。超限时的默认动作是抛异常：

<!-- src: spring-core/src/main/java/org/springframework/util/ConcurrencyThrottleSupport.java:204-206 -->
```java
protected void onAccessRejected(String msg) {
	throw new IllegalStateException(msg);
}
```

要当心的几处：

- **覆盖 `onAccessRejected` 后不抛异常，拒绝就不作数。** 源码注释写明「正常返回则仍会尝试进入」。上限为 0 时直接进去；上限大于 0 时不会超额放行，而是接着等名额（超时设 0 也一样）。
- 同样是不抛异常：等待中被打断，线程会不放锁地空转，别人也还不了名额，整个闸卡死（按 JDK 的 `await` 行为推断）。
- **默认无限等。** 不设超时，下游一卡，调用线程全堆在门口。
- `setRejectTasksWhenLimitReached` 和 `setConcurrencyAccessTimeout` 写的是同一个字段，后调用的覆盖先调用的。
- 运行中把上限在 -1 和具体数之间来回改，计数会乱（源码注释明说）。
- 等待中被打断时，若名额恰好空出来，会带着中断标记进去。

## 照着写

规则：

1. 占名额写在 `try` 外面，归还写在 `finally` 里。占失败不能走到归还。
2. 每个名额闸都显式写等多久。0 是立即拒，不许靠默认的无限等。
3. 拒绝处理必须抛异常，不能只记日志。
4. 跨线程归还时，任务提交失败的分支也要归还。
5. 按被保护的资源建闸：几个方法打同一个下游，就共用一个闸。

示意，已编译，未运行（Java）：

<!-- stub: static class BusyException extends RuntimeException { BusyException(String m) { super(m); } } -->

```text
final class PayChannelGate {
    private final Semaphore permits = new Semaphore(20, true);

    <T> T call(Supplier<T> pay) {
        acquire();                       // 在 try 外
        try {
            return pay.get();
        } finally {
            permits.release();
        }
    }

    private void acquire() {
        try {
            if (!permits.tryAcquire(2, TimeUnit.SECONDS)) {
                throw new BusyException("支付渠道名额已满");
            }
        } catch (InterruptedException e) {
            Thread.currentThread().interrupt();
            throw new BusyException("等待名额时被中断");
        }
    }
}
```

和构形页不一样的地方：

- 没有层级，也没有水位线；归还一个就放一个。
- 上限只有一个数，不由多方聚合。
- 「占和还成对」框架不检查，全靠子类。
