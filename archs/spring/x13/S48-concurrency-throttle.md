# 限同时在场个数：占一个还一个（ConcurrencyThrottleSupport）

[← 返回](README.md) · [规格卡](../../../shapes/S48-concurrency-permits.md) · 实例 [`Z12-10`](cases/Z12-10.md)，贴合 · [直接看「照着写」](#照着写)

短调用（几秒内做完、调用方在等）看第一块骨架；长任务（导出、对账）看第二块。下面的框架讲解是短调用的写法。

属于 S48 并发名额：只有一层计数，用完归还。和旁边几个变体的区别：[S25](../../../shapes/S25-constraint-aggregation.md) 管多方提要求取最严；[S26](../../../shapes/S26-hierarchical-charge.md) 要逐层记账到顶；[S27](../../../shapes/S27-watermark-backpressure.md) 要高低两条水位。

**到上限后怎么办：五种写法怎么选**

| 到上限后 | 什么时候选 | 页 |
|---|---|---|
| 让新来的有界地等，或当场拒；长任务受理后排队 | 限同时在场的个数，走一个腾一个 | [名额闸](S48-concurrency-throttle.md) |
| 停收，下游再要时续收 | 下游要多少给多少，上游能暂停 | [按需放行](NEW-demand-backpressure.md) |
| 这一次直接失败 | 限单个请求自己的大小或步数，不跨请求记账 | [单次死上限](S49-hard-cap.md) |
| 换个地方继续收，再越一条线才拒 | 内容必须收下，内存放不下 | [越线转存](NEW-spill-to-disk.md) |
| 丢最旧的，或断开对方 | 往慢的一方推消息，不能让它拖住自己 | [丢旧或断开](NEW-drop-or-disconnect.md) |

## 什么时候照它写

一段代码同时跑的份数有上限，跑完就腾出名额；超过上限时调用方要么排队等，要么马上被拒。
业务例子：调支付渠道下单，对方只许 20 个在途请求，第 21 个最多等 2 秒再回「系统忙」。导出报表最多同时 5 个，要跑几分钟，受理后排队。
别用的时候：限的是「每秒多少次」或「当天累计金额」。它们不随请求结束归还，这个写法管不了。

## 框架固定的流程

进门：上限为 0 直接拒，满了走 `onLimitReached`，能过才计数加一。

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

跨线程时更要小心。`SimpleAsyncTaskExecutor` 在提交线程占名额，任务线程的 `finally` 里还；线程没启动起来，提交方在 `catch` 里当场还（`SimpleAsyncTaskExecutor.java` 322-332 行）。

用注解 `@ConcurrencyLimit` 时不用自己写。方法上标的各算各的；只标在类上的方法共用一个计数。满了默认阻塞；`policy` 可改成 `REJECT`，`accessTimeout` 可设最长等多久。要开 `@EnableResilientMethods`，没开则注解不起作用；`REJECT` 或超时抛 `InvocationRejectedException`。

## 写错了谁来拦

忘了归还、归还两次：没人拦。超限时的默认动作 `onAccessRejected` 是抛 `IllegalStateException`。要当心的几处：

- **不限排队人数。** 上面的流程只数在跑的，满了之后来多少线程就堵多少。
- 换成线程池排队也要配上限：`ThreadPoolTaskExecutor` 的 `queueCapacity` 默认是 `Integer.MAX_VALUE`，等于无界。下面的队列就按它建：

<!-- src: spring-context/src/main/java/org/springframework/scheduling/concurrent/ThreadPoolTaskExecutor.java:313-320 -->
```java
protected BlockingQueue<Runnable> createQueue(int queueCapacity) {
	if (queueCapacity > 0) {
		return new LinkedBlockingQueue<>(queueCapacity);
	}
	else {
		return new SynchronousQueue<>();
	}
}
```

- **覆盖 `onAccessRejected` 后不抛异常，拒绝就不作数。** 源码注释写明「正常返回则仍会尝试进入」。上限为 0 时直接进去；上限大于 0 时不会超额放行，而是接着等名额（超时设 0 也一样）。
- 同样是不抛异常：等待中被打断，线程会不放锁地空转，别人也还不了名额，整个闸卡死（按 JDK 的 `await` 行为推断）。
- **默认无限等。** 不设超时，下游一卡，调用线程全堆在门口。
- `SimpleAsyncTaskExecutor`、`SyncTaskExecutor` 的 `setRejectTasksWhenLimitReached` 和 `setConcurrencyAccessTimeout` 写的是同一个字段，后调用的覆盖先调用的。
- 运行中把上限在 -1 和具体数之间来回改，计数会乱（源码注释明说）。等待中被打断时若名额恰好空出来，会带着中断标记进去。

## 照着写

先判别用哪一块骨架。问两件事：活要跑多久，调用方能等多久。

- 活在几秒内做完，调用方就在等结果（调支付渠道、查征信）：用第一块，同步占名额。
- 活要跑几十秒到几分钟，或可能超过网关、浏览器的超时（导出报表、批量对账）：用第二块，受理后进有界队列，返回单号，稍后来取。
- 拿不准按第二块；分界线取你们网关的超时时间（推断，框架没有规定）。

### 规则

1. 占名额写在归还所在的 `try` 外面，归还写在 `finally` 里。占失败不能走到归还。检查：让占名额超时，之后在跑数没变大。
2. 等待和执行都有显式上限：等名额、排队、任务本身最长多久。长任务超时立刻标超时失败；名额等线程真退出才归还。检查：没有无限等；让导出超过时限，单子变超时失败，下一张能开跑。
3. 排队人数也有上限。在跑加排队超过上限，新来的当场拒，不进入等待。检查：同时打进远超上限的请求，只有固定个数在等。
4. 拿不到名额一律抛专门的异常，调用方转成「系统忙，请稍后重试」。检查：拒绝路径上没有「记日志后继续执行」。
5. 按被保护的资源建闸：打同一个下游的所有入口共用一个。检查：闸只在装配处创建。
6. 上限配置在启动时校验：在跑数大于 0，排队数不小于 0，时间是有限值。检查：配错时启动失败。
7. 长任务先受理再跑：请求线程只登记和入队，立刻返回单号；按「用户、报表、全部查询条件」合并重复提交。队满当场拒，并撤掉刚登记的单子。检查：换日期范围拿到新单号；队满后查不到残留单子。
8. 受理了的任务一定走到终态：成功、失败、超时、排队过期。抛任何异常都要写终态。检查：让任务抛 `Error`，单子不停在「进行中」。

### 骨架

示意，已编译，未运行（Java 21）。第一块用于短调用。

<!-- skel -->
```java
import java.util.*;
import java.util.concurrent.*;
import java.util.function.Supplier;

/** 没拿到名额。上层转成“系统忙，请稍后重试”。 */
class BusyException extends RuntimeException { BusyException(String message) { super(message); } }

record GateConfig(String resource, int maxRunning, int maxWaiting, long waitMillis) {
    GateConfig {   // 规则 6：配错就让启动失败
        if (maxRunning <= 0 || maxWaiting < 0 || waitMillis < 0 || waitMillis > 60_000) {
            throw new IllegalArgumentException("名额闸配置不对: " + resource);
        }
    }
}

final class Gate {
    private final GateConfig config;
    private final Semaphore admitted;   // 在跑加在等
    private final Semaphore running;
    Gate(GateConfig config) {
        this.config = config;
        this.admitted = new Semaphore(config.maxRunning() + config.maxWaiting());
        this.running = new Semaphore(config.maxRunning(), true);
    }
    <T> T call(Supplier<T> work) {
        if (!admitted.tryAcquire()) {      // 规则 3：超过总数当场拒，不进入等待
            throw new BusyException(config.resource() + " 排队已满");
        }
        try {
            acquireRunning();              // 规则 1：在 try 外占，占失败不归还
            try {
                return work.get();
            } finally {
                running.release();         // 规则 1：finally 里归还
            }
        } finally {
            admitted.release();
        }
    }
    private void acquireRunning() {
        try {   // 规则 2：等多久是显式的
            if (!running.tryAcquire(config.waitMillis(), TimeUnit.MILLISECONDS)) {
                throw new BusyException(config.resource() + " 等名额超时"); // 规则 4：抛，不只记日志
            }
        } catch (InterruptedException e) {
            Thread.currentThread().interrupt();
            throw new BusyException(config.resource() + " 等名额时被中断");  // 规则 4
        }
    }
}

/** 装配：启动时建好全部的闸。规则 5：按下游资源建，别处不许 new Gate。 */
final class Gates {
    private final Map<String, Gate> byResource = new HashMap<>();
    Gates(List<GateConfig> configs) {
        for (GateConfig c : configs) {
            if (byResource.put(c.resource(), new Gate(c)) != null) {
                throw new IllegalStateException("同一资源配了两个闸: " + c.resource());
            }
        }
    }
    Gate of(String resource) { return Objects.requireNonNull(byResource.get(resource), "没配闸: " + resource); }
}

interface PayChannel { String order(String orderId, long cents); }

/** 调用方。下单、补单都走这里，拿同一个闸。 */
final class PaymentService {
    private final Gate gate;
    private final PayChannel channel;
    PaymentService(Gates gates, PayChannel channel) {
        this.gate = gates.of("pay-channel"); this.channel = channel;   // 规则 5：拿装配处建好的那一个
    }
    String pay(String orderId, long cents) {
        Objects.requireNonNull(orderId, "orderId"); return gate.call(() -> channel.order(orderId, cents));
    }
}

final class App {   // 启动时调一次；别的调支付渠道的服务也传同一个 gates
    static PaymentService payments(PayChannel channel) {
        Gates gates = new Gates(List.of(new GateConfig("pay-channel", 20, 20, 2_000)));
        return new PaymentService(gates, channel);
    }
}
```

长任务用第二块。名额就是固定的工作线程数，队列有界。

超时怎么落地：Java 杀不掉线程。到点只能标超时、发中断，卡在查库或读网络上的线程多半不理中断（推断，看驱动）。所以导出代码自己要能停：每批之间看时限，查库设语句超时（`JdbcTemplate.setQueryTimeout`，单位秒），网络调用设读超时。线程退出，名额才回来；不要提前另放名额，否则实际在跑的会超过 5 个。

吃内存和数据库时，三件事：按主键分批查（`where id > 上批末尾 order by id limit 1000`），每批查完就还连接；写一批丢一批，边查边写文件，不攒整份列表；非要一条查询读到底，就用逐行回调加 `setFetchSize`，这会全程占一个连接，驱动是否真的流式要实测。借还连接和关流见[借来当场就还](../x5/S09-template-borrow-return.md)。

<!-- skel -->
```java
import java.time.Instant;
import java.util.*;
import java.util.concurrent.*;

class BusyException extends RuntimeException { BusyException(String message) { super(message); } }

enum State { QUEUED, RUNNING, DONE, FAILED, TIMED_OUT, EXPIRED }

// 规则 7：查询条件是键的一部分
record Key(String userId, String reportId, Map<String, String> filters) {
    Key {
        Objects.requireNonNull(userId); Objects.requireNonNull(reportId); filters = Map.copyOf(filters);
    }
}

record Job(String id, Key key, State state, String file, long at) {
    Job to(State next, String result) { return new Job(id, key, next, result, at); }
}

interface ReportExporter {
    /** 返回文件地址。分批读写；过了 deadline 或被中断就抛错；每次查库、调网络都带超时。 */
    String export(Key key, Instant deadline);
}

/** 全部导出入口共用一个（规则 5）。 */
final class ExportJobs implements AutoCloseable {
    private record Running(Thread thread, long deadline) {}
    private final ThreadPoolExecutor pool;
    private final ReportExporter exporter;
    private final long maxQueuedMillis, maxRunMillis;
    private final Map<String, Job> jobs = new HashMap<>();
    private final Map<Key, String> active = new HashMap<>();   // 没结束的单
    private final Map<String, Runnable> waiting = new HashMap<>();
    private final Map<String, Running> running = new HashMap<>();
    private final ScheduledExecutorService janitor = Executors.newSingleThreadScheduledExecutor();
    ExportJobs(ReportExporter exporter, int threads, int queued, long maxQueuedMillis, long maxRunMillis) {
        if (threads <= 0 || queued <= 0 || maxQueuedMillis <= 0 || maxRunMillis <= 0) {   // 规则 6
            throw new IllegalArgumentException("导出名额配置不对");
        }
        this.exporter = Objects.requireNonNull(exporter);
        this.maxQueuedMillis = maxQueuedMillis; this.maxRunMillis = maxRunMillis;
        // 规则 3：队列有界，满了抛异常
        this.pool = new ThreadPoolExecutor(threads, threads, 0, TimeUnit.SECONDS,
                new ArrayBlockingQueue<>(queued), new ThreadPoolExecutor.AbortPolicy());
        janitor.scheduleWithFixedDelay(() -> sweep(System.currentTimeMillis()), 1, 1, TimeUnit.SECONDS);
    }
    /** 规则 7：请求线程只登记和入队，立刻返回单号。 */
    synchronized String submit(Key key) {
        String same = active.get(key);
        if (same != null) return same;         // 规则 7：条件完全一样才返回同一张单
        String id = UUID.randomUUID().toString();
        jobs.put(id, new Job(id, key, State.QUEUED, null, System.currentTimeMillis()));
        active.put(key, id);
        Runnable task = () -> run(id);
        waiting.put(id, task);
        try {
            pool.execute(task);
        } catch (RejectedExecutionException e) {
            jobs.remove(id); active.remove(key); waiting.remove(id);   // 规则 7：没受理成功就撤掉登记
            throw new BusyException("导出排队已满");   // 规则 4
        }
        return id;
    }
    private void run(String id) {
        long deadline = System.currentTimeMillis() + maxRunMillis;
        Key key = start(id, deadline);
        if (key == null) return;
        State end = State.FAILED; String file = null;   // 规则 8：默认失败，抛 Error 也一样
        try {
            file = exporter.export(key, Instant.ofEpochMilli(deadline));   // 规则 2：时限交给导出
            end = State.DONE;
        } catch (Throwable e) {                // 原始错误记下来，照样往外抛
            System.getLogger("export").log(System.Logger.Level.ERROR, "导出失败 " + id, e);
            throw e;
        } finally {
            finish(id, end, file, deadline);   // 规则 1、8：finally 里收尾
        }
    }
    private synchronized Key start(String id, long deadline) {
        Job job = jobs.get(id);
        if (job == null || job.state() != State.QUEUED) return null;
        if (System.currentTimeMillis() - job.at() > maxQueuedMillis) {   // 规则 2
            end(job, State.EXPIRED, null); return null;
        }
        waiting.remove(id);
        jobs.put(id, job.to(State.RUNNING, null));
        running.put(id, new Running(Thread.currentThread(), deadline));
        return job.key();
    }
    private synchronized void finish(String id, State state, String file, long deadline) {
        Job job = jobs.get(id);
        if (job == null || job.state() != State.RUNNING) return;   // 已判超时，迟到的结果不要
        boolean late = state == State.FAILED && System.currentTimeMillis() >= deadline;
        end(job, late ? State.TIMED_OUT : state, file);
    }
    private void end(Job job, State state, String file) {   // 调用时已持锁
        jobs.put(job.id(), job.to(state, file));
        active.remove(job.key(), job.id());
        waiting.remove(job.id());
        running.remove(job.id());
    }
    /** 规则 2：每秒一次。线程全卡住时，排队过期和执行超时也照样判。 */
    private synchronized void sweep(long now) {
        for (Job job : List.copyOf(jobs.values())) {
            if (job.state() == State.QUEUED && now - job.at() > maxQueuedMillis) {
                pool.remove(waiting.get(job.id()));             // 让出队列位置
                end(job, State.EXPIRED, null);
            } else if (job.state() == State.RUNNING && now >= running.get(job.id()).deadline()) {
                running.get(job.id()).thread().interrupt();     // 持锁时它还没 finish，不会中断错单
                end(job, State.TIMED_OUT, null);
            }
        }
        jobs.values().removeIf(j -> j.state() != State.QUEUED && j.state() != State.RUNNING && now - j.at() > 86_400_000); // 清旧单
    }
    synchronized Optional<Job> find(String jobId) { return Optional.ofNullable(jobs.get(jobId)); }
    public void close() { janitor.shutdownNow(); pool.shutdownNow(); }
}

/** 调用方：一个接口受理，一个接口取结果。 */
final class ExportController {
    private final ExportJobs jobs;
    ExportController(ReportExporter exporter) { this.jobs = new ExportJobs(exporter, 5, 20, 600_000, 900_000); }
    String start(String userId, String reportId, Map<String, String> filters) { return jobs.submit(new Key(userId, reportId, filters)); }
    Job poll(String userId, String jobId) {    // 只能查自己的单
        return jobs.find(jobId).filter(j -> j.key().userId().equals(userId))
                .orElseThrow(() -> new NoSuchElementException(jobId));
    }
}
```

### 边界情况

- 空输入或 null：单号、用户、报表号、查询条件为 null 直接抛（没有条件传空 `Map`）；没配闸的资源名启动时就报。
- 重复或重入：第二块按「用户、报表、查询条件」合并没结束的单。第一块没有去重；同一线程在 `work` 里再进同一个闸会多占一个名额，名额用完时会自己等自己直到超时，业务里不要嵌套。
- 并发：第一块靠两个信号量；第二块登记、改状态、判超时都持同一把锁。
- 失败或超时后结果不明：第一块只管等名额的超时，`work` 本身要自己带超时。第二块超时的单标 `TIMED_OUT`，可重新提交；迟到的结果丢弃，已写出的文件要业务里清。导出代码不理时限和中断时，线程和名额仍被占着，后面的单子排到过期为止，要告警。
- 数量或时间上限：在跑、排队、等待和执行时间都有上限；导出结果的大小骨架不限，分批读写见第二块前的说明。
- 长时间运行和重启：单子在内存里，重启就丢。一张都不许丢的要落库，这里没有处理。
- 多实例部署：上限是每个进程各算各的。要全局上限得用分布式名额，本页没有处理。第二块的查询也要落到同一实例或改查库。
- 会话总数这类「放进表里就占一个」的上限：判断和放入要在同一把锁里。框架里这类上限的实例见 [`Z23-29`](cases/Z23-29.md)（`InMemoryWebSessionStore.maxSessions`）。

### 和规格卡不一样的地方

- 本页多出规则 7、8：长任务先受理、返回单号、合并重复提交，受理了一定走到终态。规格卡没提这些。照本页，理由：调用方等不了几分钟，要凭单号回来取结果。
- 规格卡第 2 节固定流程第 6 步要求占着不还的能被发现，硬规则 7 要求超时要标记和告警。本页第一块没有占用时限，第二块超时只改状态、发中断，骨架没有发告警。听规格卡。
- 多实例共用一份上限时，规格卡 R13 要求占位带租期和持有者编号，活跑多久就续多久。本页只做了进程内的闸。要全局上限时听规格卡。
- Spring 的 `ConcurrencyThrottleSupport` 不限排队人数，默认还无限等。规格卡 R9 要求两样都有上限。听规格卡（本页规则 2、3），不照 Spring 的默认值。
- 规格卡第 2 节说排队人数别超过排得上的个数。第二块是 5 个线程、排 20 个、最长排 10 分钟，一次导出超过 2 分半，排在后面的就会过期。听规格卡：按你的常见耗时改这几个数。
