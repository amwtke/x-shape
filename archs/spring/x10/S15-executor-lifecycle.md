# 线程池的建立与停机（ExecutorConfigurationSupport）

[← 返回](README.md) · [规格卡](../../../shapes/S15-two-phase-lifecycle.md) · 实例 `Z06-04`，贴合 · [直接看「照着写」](#照着写)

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

### 规则

1. 所有可能失败的初始化都做完，才把引用交出去。检查：构造或启动抛异常时，没有任何人拿到这个对象。
2. 停机顺序固定：摘入口 → 排空 → 释放。检查：摘入口之后提交一定得到拒绝。
3. 排空带时限，时限必须大于 0。检查：传 0、负数或 null 启动失败。
4. 超时后强行中止，没做成的任务逐个记下业务编号。检查：停机日志能列出订单号，不是只打一句超时。
5. 队列有界，拒绝抛异常，不用 `CallerRunsPolicy` 或丢弃策略（关池后会静默丢任务）。检查：调用方有处理「没收下」的分支。
6. 停机可以被多处调用，但只执行一次。检查：第二次调用不重复关网关。
7. 做完一件才划掉一件。检查：发送抛异常后，订单号还在待发名单里。
8. 任务用到的资源（网关、连接池）等线程都退出才关。检查：关闭它的语句在「线程池已终止」的分支里。

### 骨架

示意，已编译，未运行（Java 21）。

<!-- skel -->
```java
import java.time.Duration;
import java.util.*;
import java.util.concurrent.*;

interface NoticeGateway extends AutoCloseable {
    void send(String orderId) throws Exception;
    @Override void close();
}

final class Notifier implements AutoCloseable {
    private final NoticeGateway gateway;
    private final ThreadPoolExecutor pool;
    private final Duration drain;
    private final Set<String> pending = ConcurrentHashMap.newKeySet();
    private final Set<String> queued = ConcurrentHashMap.newKeySet(); // 排队或在发，只用来去重
    private boolean stopped;                   // 只在 stop 里读写

    // 规则 1：构造函数里把能失败的事全做完；抛异常时调用方拿不到引用
    Notifier(NoticeGateway gateway, int threads, int queue, Duration drain) {
        this.gateway = Objects.requireNonNull(gateway, "gateway");
        // 规则 3：时限必须大于 0
        if (drain == null || drain.toMillis() <= 0) throw new IllegalArgumentException("排空时限要大于 0");
        this.drain = drain;
        // 规则 5：有界队列加 AbortPolicy，满了或关了都抛异常
        this.pool = new ThreadPoolExecutor(threads, threads, 0, TimeUnit.SECONDS,
                new ArrayBlockingQueue<>(queue), new ThreadPoolExecutor.AbortPolicy());
        this.pool.prestartAllCoreThreads();
    }

    /** 返回 false 表示没有收下，调用方要处理。 */
    boolean submit(String orderId) {
        Objects.requireNonNull(orderId, "orderId");
        // 去重和入队放在一把锁里：别人看到「已在队里」时，任务一定真收下了
        synchronized (queued) {
            // 规则 2：摘入口以后一律拒绝，重复的订单号也一样
            if (pool.isShutdown()) return false;
            if (!queued.add(orderId)) return true; // 同一订单已在排队或在发
            pending.add(orderId);
            try {
                pool.execute(() -> deliver(orderId));
                return true;
            } catch (RejectedExecutionException e) {
                // 规则 5：拒绝要让调用方知道
                queued.remove(orderId);
                return false;
            }
        }
    }

    private void deliver(String orderId) {
        try {
            gateway.send(orderId);
            // 规则 7：只有发成功才从待发名单里去掉
            pending.remove(orderId);
        } catch (Exception e) {
            if (e instanceof InterruptedException) Thread.currentThread().interrupt();
            System.err.println("通知失败，留在待发名单: " + orderId + " " + e);
        } finally {
            queued.remove(orderId);
        }
    }

    /** 返回没有确认发成功的订单号。 */
    synchronized Set<String> stop() {
        // 规则 6：只执行一次；后来的调用者在锁上等第一个做完
        if (stopped) return Set.copyOf(pending);
        stopped = true;
        // 规则 2：先摘入口，再排空，最后释放
        pool.shutdown();
        if (!await(drain)) {
            // 规则 4：超时就强行中止；在跑的只是被中断
            pool.shutdownNow();
            await(Duration.ofSeconds(5));
        }
        // 规则 8：线程都退出了才释放网关；否则宁可不关
        if (pool.isTerminated()) {
            try {
                gateway.close();
            } catch (RuntimeException e) { // 关网关出错也要把名单交出去
                System.err.println("网关关闭失败: " + e);
            }
        } else System.err.println("仍有发送线程没退出，网关不关闭");
        return Set.copyOf(pending);
    }

    private boolean await(Duration limit) {
        try {
            return pool.awaitTermination(limit.toMillis(), TimeUnit.MILLISECONDS);
        } catch (InterruptedException e) {
            Thread.currentThread().interrupt();
            return false;
        }
    }

    @Override public void close() {
        // 规则 4：没发成的逐个记下，供补发
        stop().forEach(id -> System.err.println("待补发: " + id));
    }
}

final class OrderService {
    private final Notifier notifier;
    OrderService(Notifier notifier) { this.notifier = notifier; }

    void place(String orderId) {
        // 订单先落库并提交（此处省略），之后才发通知
        if (!notifier.submit(orderId)) System.err.println("通知没收下，待补发: " + orderId);
    }
}

final class App {
    public static void main(String[] args) {
        NoticeGateway gateway = new NoticeGateway() {
            public void send(String orderId) { System.out.println("已通知 " + orderId); }
            public void close() { }
        };
        Notifier notifier = new Notifier(gateway, 4, 1000, Duration.ofSeconds(20));
        Runtime.getRuntime().addShutdownHook(new Thread(notifier::close));
        new OrderService(notifier).place("O-1001");
    }
}
```

### 边界情况

- 空输入或 null：订单号、网关、时限为 null 直接抛异常；线程数和队列长度非法由 JDK 抛异常。
- 重复：同一订单号在排队或在发时不再入队（停机开始后一律返回 false）。发送失败或被拒的留在待发名单里，可以再次 `submit`；骨架没有处理自动重试，业务里要接 [失败重试](../x7/README.md)。
- 并发：提交和停机同时发生时，要么被收下并参加排空，要么得到 false。
- 失败或结果不明：发送抛异常或被中断，可能对方已经收到。订单号留在名单里，补发时接收方要能按订单号去重。
- 上限：队列 1000、排空 20 秒、强停后再等 5 秒。总时间要小于部署平台给的停机宽限期。
- 长时间运行与进程崩溃：发送一直失败时待发名单只增不减。名单只在内存里，`kill -9` 就没了。一条都不许丢时，骨架不够：业务要在订单事务里写一张待发送表，发成功再标记。
- 执行停机的线程自己被中断时，不再等排空，直接强行中止，网关可能不关。
- `send` 不响应中断且一直卡住时，网关不会被关闭，非守护线程还会拖住进程退出；网关调用自己要设超时。

### 和规格卡不一样的地方

- 规格卡要求使用者先「尝试取引用」拿到句柄。这里提交一次就结束，靠提交被拒绝得知已关闭。任务交接型对象这里照本页，理由：使用者不持有对象做多步操作。要持有着做几步的，听规格卡，见 [建好才发布](S15-build-then-publish.md)。
- 框架等超时后照样往下销毁。业务代码听规格卡：还有人在用就不释放（规则 8）。
- 规格卡要求可能重启时把「谁还握着」落盘。骨架没落盘，业务代码听规格卡。
