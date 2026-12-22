# 线程池的建立与停机（ExecutorConfigurationSupport）

[← 返回](README.md) · [规格卡](../../../shapes/S15-two-phase-lifecycle.md) · 实例 `Z06-04`，贴合

## 什么时候照它写

一个要长期持有、关时有在途工作的对象：建好才能给人用，停时先不收新的，再等旧的，最后释放。
业务例子：订单服务的异步通知线程池，发版停机时不能丢掉队列里的通知。
别用：任务丢了能重来、或本来就从持久化队列里取时，不必为等任务做复杂停机。

## 框架固定的流程

初始化：定线程名和工厂，子类建池，再挂上启停代理。

<!-- src: spring-context/src/main/java/org/springframework/scheduling/concurrent/ExecutorConfigurationSupport.java:294-297 -->
```java
ThreadFactory factory = (this.virtualThreads ?
		new VirtualThreadTaskExecutor(getThreadNamePrefix()).getVirtualThreadFactory() : this.threadFactory);
this.executor = initializeExecutor(factory, this.rejectedExecutionHandler);
this.lifecycleDelegate = new ExecutorLifecycleDelegate(this.executor);
```

停机分两段。第一段在容器关闭事件里：默认走提前停收的钩子（`ThreadPoolTaskScheduler` 就此停收新任务）；要求等任务做完或关闭后仍收任务的，推迟到销毁时。

<!-- src: spring-context/src/main/java/org/springframework/scheduling/concurrent/ExecutorConfigurationSupport.java:497-508 -->
```java
if (event.getApplicationContext() == this.applicationContext) {
	if (this.acceptTasksAfterContextClose || this.waitForTasksToCompleteOnShutdown) {
		// Late shutdown without early stop lifecycle.
		this.lateShutdown = true;
	}
	else {
		if (this.lifecycleDelegate != null) {
			this.lifecycleDelegate.markShutdown();
		}
		initiateEarlyShutdown();
	}
}
```

`ThreadPoolTaskExecutor` 覆盖了这个钩子：默认**不**停收，关闭阶段照样能提交。要停收得设 `strictEarlyShutdown=true`。

<!-- src: spring-context/src/main/java/org/springframework/scheduling/concurrent/ThreadPoolTaskExecutor.java:413-418 -->
```java
@Override
protected void initiateEarlyShutdown() {
	if (this.strictEarlyShutdown) {
		super.initiateEarlyShutdown();
	}
}
```

第二段在销毁时：温和关或强行关，然后限时等待。

<!-- src: spring-context/src/main/java/org/springframework/scheduling/concurrent/ExecutorConfigurationSupport.java:357-370 -->
```java
if (this.executor != null) {
	if (this.lifecycleDelegate != null && this.lateShutdown) {
		this.lifecycleDelegate.markShutdown();
	}
	if (this.waitForTasksToCompleteOnShutdown) {
		this.executor.shutdown();
	}
	else {
		for (Runnable remainingTask : this.executor.shutdownNow()) {
			cancelRemainingTask(remainingTask);
		}
	}
	awaitTerminationIfNecessary(this.executor);
}
```

## 实现者写什么

子类实现 `initializeExecutor`。`ThreadPoolTaskExecutor` 还覆盖 `cancelRemainingTask`，把包装前的 `Future` 也取消。

<!-- src: spring-context/src/main/java/org/springframework/scheduling/concurrent/ThreadPoolTaskExecutor.java:403-411 -->
```java
@Override
protected void cancelRemainingTask(Runnable task) {
	super.cancelRemainingTask(task);
	// Cancel associated user-level Future handle as well
	Object original = this.decoratedTaskMap.get(task);
	if (original instanceof Future<?> future) {
		future.cancel(true);
	}
}
```

## 写错了谁来拦

漏实现 `initializeExecutor` 编译不过。关池后再提交由拒绝策略处理，默认是抛异常。等超时只打 warn。

<!-- src: spring-context/src/main/java/org/springframework/scheduling/concurrent/ExecutorConfigurationSupport.java:392-399 -->
```java
if (this.awaitTerminationMillis > 0) {
	try {
		if (!executor.awaitTermination(this.awaitTerminationMillis, TimeUnit.MILLISECONDS)) {
			if (logger.isWarnEnabled()) {
				logger.warn("Timed out while waiting for executor" +
						(this.beanName != null ? " '" + this.beanName + "'" : "") + " to terminate");
			}
		}
```

框架的坑：

- 用 `ThreadPoolTaskExecutor` 时不要以为容器一开始关闭就拒收新任务，默认不是。
- `awaitTerminationMillis` 默认是 0：只设 `waitForTasksToCompleteOnShutdown=true`，销毁流程不会停下来等。后面依赖的对象可能先被销毁。
- 默认不设 `waitForTasksToCompleteOnShutdown`，销毁时走 `shutdownNow`，还在排队的任务被丢弃。
- 超时后不强杀、不抛错，停机继续。
- 拒绝策略换成 `CallerRunsPolicy` 时，关池后的提交会被静默丢弃（这是 JDK 的行为）。

## 照着写

规则：

1. 建好并完成全部可能失败的初始化后，才把引用交出去。
2. 停机顺序固定：摘入口 → 排空 → 释放。能查：摘入口之后提交一定得到拒绝。
3. 排空必须带时限，时限不能是 0。
4. 超时后要有动作：强行中止，记下没开始的任务。在跑的只被中断，做没做完要任务自己记。
5. 拒绝要让调用方知道。

示意，已编译，未运行（Java）：

```text
final class Notifier implements AutoCloseable {
    private final ThreadPoolExecutor pool;
    private final Duration drain;

    Notifier(int threads, int queue, Duration drain) {
        if (drain.isZero() || drain.isNegative()) throw new IllegalArgumentException("排空时限要大于 0");
        this.drain = drain;
        this.pool = new ThreadPoolExecutor(threads, threads, 0, TimeUnit.SECONDS,
                new ArrayBlockingQueue<>(queue), new ThreadPoolExecutor.AbortPolicy());
    }

    void submit(Runnable notice) {
        pool.execute(notice);
    }

    List<Runnable> stop() {
        pool.shutdown();
        try {
            if (pool.awaitTermination(drain.toMillis(), TimeUnit.MILLISECONDS)) return List.of();
        }
        catch (InterruptedException e) { Thread.currentThread().interrupt(); }
        return pool.shutdownNow();
    }

    @Override
    public void close() {
        stop().forEach(t -> System.err.println("未执行: " + t));
    }
}
```

和规格卡不一样的地方：

- 没有引用计数，也没有「尝试取引用」：拿到线程池引用的人靠提交时被拒绝才知道它关了。
- 等待超时后照样往下走，释放不以「无人使用」为前提。
- 发布不是单独一步：Bean 初始化完就可见。
