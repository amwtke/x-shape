# 很贵的查询，几秒内给上次结果（CachingOperationInvoker）

[← 返回](README.md) · [规格卡](../../../shapes/S40-validate-on-use.md) · 实例 [`Z14-07`](cases/Z14-07.md)，部分 · [直接看「照着写」](#照着写)

## 什么时候照它写

只读、很贵、结果旧几秒没关系。重复请求直接给上次的结果，不需要别人来通知作废。

业务例子：运营后台的「支付对账汇总」，一个页面几个人来回刷，每次扫几百万行。

别用的时候：改完要马上看到，照 [读时加载、改时作废](../../spring/x17/S38-load-and-evict.md)。扣款、扣库存按当前值判：直接读库。

「部分」是说：只有期限，没有版本号；并发没命中时各算各的。

## 框架固定的流程

带任何非空调用参数就不走缓存。键由接口版本、身份、服务器命名空间组成。过期或没有就调下层再存：

<!-- src: module/spring-boot-actuator/src/main/java/org/springframework/boot/actuate/endpoint/invoker/cache/CachingOperationInvoker.java:73-97 -->
```java
	public @Nullable Object invoke(InvocationContext context) {
		if (hasInput(context)) {
			return this.invoker.invoke(context);
		}
		long accessTime = System.currentTimeMillis();
		if (this.cachedResponses.size() > CACHE_CLEANUP_THRESHOLD) {
			cleanExpiredCachedResponses(accessTime);
		}
		CacheKey cacheKey = getCacheKey(context);
		CachedResponse cached = this.cachedResponses.get(cacheKey);
		if (cached == null || cached.isStale(accessTime, this.timeToLive)) {
			Object response = this.invoker.invoke(context);
			cached = createCachedResponse(response, accessTime);
			this.cachedResponses.put(cacheKey, cached);
		}
		return cached.getResponse();
	}

	private CacheKey getCacheKey(InvocationContext context) {
		ApiVersion contextApiVersion = context.resolveArgument(ApiVersion.class);
		Principal principal = context.resolveArgument(Principal.class);
		WebServerNamespace serverNamespace = context.resolveArgument(WebServerNamespace.class);
		Assert.state(contextApiVersion != null, "'contextApiVersion' must not be null");
		return new CacheKey(contextApiVersion, principal, serverNamespace);
	}
```

- 先查后放两步：同一个键同时过期，每个请求都去算。自己写时不要照抄。
- 期限从调下层**之前**记的时刻起算。算得比期限久，结果一放进去就过期。
- 下层当场抛错，走不到 `put`，不缓存。返回 `Mono`、`Flux` 时错误发生在之后，不归这一句管。
- 表是 `ConcurrentReferenceHashMap`。默认是**整个表项**软引用（也可选弱引用），不是只有键弱引用。内存紧时条目会自己消失。

超过 40 条时顺手清过期项。这不是条数上限，没过期的清不掉：

<!-- src: module/spring-boot-actuator/src/main/java/org/springframework/boot/actuate/endpoint/invoker/cache/CachingOperationInvoker.java:99-106 -->
```java
	private void cleanExpiredCachedResponses(long accessTime) {
		try {
			this.cachedResponses.entrySet().removeIf((entry) -> entry.getValue().isStale(accessTime, this.timeToLive));
		}
		catch (Exception ex) {
			// Ignore
		}
	}
```

## 实现者写什么

只按接口给一个存活时间。只套在读操作上：

<!-- src: module/spring-boot-actuator/src/main/java/org/springframework/boot/actuate/endpoint/invoker/cache/CachingOperationInvokerAdvisor.java:35-41 -->
```java
		if (operationType == OperationType.READ && CachingOperationInvoker.isApplicable(parameters)) {
			Long timeToLive = this.endpointIdTimeToLive.apply(endpointId);
			if (timeToLive != null && timeToLive > 0) {
				return new CachingOperationInvoker(invoker, timeToLive);
			}
		}
		return invoker;
```

## 写错了谁来拦

有缓存键认不得的必填参数，就整个不套缓存，不报错：

<!-- src: module/spring-boot-actuator/src/main/java/org/springframework/boot/actuate/endpoint/invoker/cache/CachingOperationInvoker.java:123-130 -->
```java
	static boolean isApplicable(OperationParameters parameters) {
		for (OperationParameter parameter : parameters) {
			if (parameter.isMandatory() && !CacheKey.containsType(parameter.getType())) {
				return false;
			}
		}
		return true;
	}
```

存活时间没配或不大于 0，也是静默不套。配了没生效，只能靠自己打日志发现。

## 照着写

### 规则

1. 键包含影响结果的一切：参数、身份、权限。三者都按值比较。检查：换一个人、少一项权限、换一个月份，都重新算。
2. 期限从取到值那一刻起算，用单调时钟。检查：查询耗时比期限长，结果仍能被复用一个期限。
3. 同一个键同时只让一个去算，其他人等它，有总期限。检查：100 个并发只查一次库。
4. 条数有上限，超了按最久没用淘汰，正在算的不淘汰；不用 `ConcurrentReferenceHashMap` 当上限。它整个表项是软引用或弱引用，不是只有键弱引用。检查：灌一万个键，条数不超。
5. 失败不缓存，等着的人收到同一个异常，下一次重新算。「失败」指抛异常；正常返回的「坏」结论（如健康报告是 DOWN）是结果，照样缓存，否则坏的时候查得最狠。检查：抛一次后再查会重算。
6. 缓存的结果不可变。检查：调用方改返回值会抛异常。
7. 启动时打出缓存开没开、存活时间和上限；点名要缓存却配错了就启动失败。检查：存活时间写 0，启动报错。

### 骨架

示意，已编译，已运行主路径和一条失败路径（Java 21）。

<!-- skel -->
```java
import java.time.Duration;
import java.util.*;
import java.util.concurrent.*;
import java.util.function.LongSupplier;
import java.util.function.Supplier;

record Caller(String userId, Set<String> permissions) {
    Caller { permissions = Set.copyOf(permissions); }
}
record ReportKey(Caller caller, String merchantId, String month) {}   // 规则 1：身份、权限、参数全在键里
record Summary(long paidCents, List<String> anomalies) {
    Summary { anomalies = List.copyOf(anomalies); }                  // 规则 6
}

final class TtlCache<K, V> {
    private static final class Slot<V> {
        final CompletableFuture<V> result = new CompletableFuture<>();
        volatile boolean done;
        volatile long doneAt;
    }
    private final long ttl, waitNanos;
    private final int capacity;
    private final LongSupplier clock;
    private final Map<K, Slot<V>> slots;

    TtlCache(Duration ttl, Duration maxWait, int capacity, LongSupplier clock) {
        if (ttl.isNegative() || ttl.isZero() || capacity <= 0) throw new IllegalArgumentException("存活时间和上限必须大于 0");   // 规则 7
        this.ttl = ttl.toNanos();
        this.waitNanos = maxWait.toNanos();
        this.clock = clock;
        this.capacity = capacity;
        this.slots = new LinkedHashMap<>(16, 0.75f, true);           // 按访问顺序排
    }

    V get(K key, Supplier<V> loader) {
        Slot<V> slot;
        boolean mine = false;
        synchronized (slots) {                                       // 规则 3：查和占位是一步
            slot = slots.get(key);
            if (slot == null || (slot.done && clock.getAsLong() - slot.doneAt >= ttl)) {   // 规则 2
                slot = new Slot<>();
                slots.put(key, slot);
                mine = true;
                for (var it = slots.values().iterator(); slots.size() > capacity && it.hasNext(); ) {
                    if (it.next().done) it.remove();                 // 规则 4：挤掉正在算的会让同一个键算两遍
                }
            }
        }
        if (mine) load(key, slot, loader);
        try {
            return slot.result.get(waitNanos, TimeUnit.NANOSECONDS); // 规则 3：总期限
        } catch (TimeoutException ex) {
            throw new IllegalStateException("等结果超时，稍后再试");
        } catch (InterruptedException ex) {
            Thread.currentThread().interrupt();
            throw new IllegalStateException("等结果时被中断");
        } catch (ExecutionException ex) {
            if (ex.getCause() instanceof RuntimeException runtime) throw runtime;
            throw (Error) ex.getCause();
        }
    }

    private void load(K key, Slot<V> slot, Supplier<V> loader) {
        try {
            V value = Objects.requireNonNull(loader.get(), "查询返回了 null");
            slot.doneAt = clock.getAsLong();                         // 规则 2：取到值才开始计时
            slot.done = true;
            slot.result.complete(value);
        } catch (RuntimeException | Error ex) {
            synchronized (slots) { slots.remove(key, slot); }        // 规则 5：只丢自己那一份
            slot.result.completeExceptionally(ex);
        }
    }
}

interface ReportQuery { Summary summarize(Caller caller, String merchantId, String month); }

/** 装配和调用方。 */
final class ReportService {
    private final ReportQuery query;
    private final TtlCache<ReportKey, Summary> cache;

    ReportService(ReportQuery query, Duration ttl) {
        this.query = query;
        this.cache = new TtlCache<>(ttl, Duration.ofSeconds(20), 500, System::nanoTime);
        System.getLogger("report").log(System.Logger.Level.INFO, "对账汇总缓存：存活 " + ttl + "，上限 500");   // 规则 7
    }

    Summary reconcile(Caller caller, String merchantId, String month) {
        if (!caller.permissions().contains("report:read")) throw new SecurityException("没有查看权限");
        return cache.get(new ReportKey(caller, merchantId, month), () -> query.summarize(caller, merchantId, month));
    }
}
```

#### 只有一个键时

整个服务只缓存一份结果（如健康报告）时用这块，不要多键表。查询放在后台线程，调用方只等：某个调用方被中断，不会让查询半途得出一个假的「坏」再缓存给别人。接健康检查时，建和关的顺序、`/ready` 回什么，照 [S01 的完整接线](../x1/S01-health-check-template.md#接上缓存完整接线)。查询自己要有总期限（S01 的是 1 秒），否则卡住的这次一直占着槽。

<!-- skel -->
```java
import java.time.Duration;
import java.util.Objects;
import java.util.concurrent.*;
import java.util.function.LongSupplier;
import java.util.function.Supplier;

final class OneSlot<V> implements AutoCloseable {
    private record Timed<T>(T value, long doneAt) {}
    private final Supplier<V> loader;
    private final long ttl, waitNanos;
    private final LongSupplier clock;
    // 用平台守护线程：查询卡在 synchronized 或本地代码里时，虚拟线程会占住底层线程；同时最多一个在查
    private final ExecutorService worker = Executors.newSingleThreadExecutor(Thread.ofPlatform().daemon().name("one-slot").factory());
    private Future<Timed<V>> current;

    OneSlot(Supplier<V> loader, Duration ttl, Duration maxWait, LongSupplier clock) {
        // 规则 7：配错就启动失败
        if (!ttl.isPositive() || !maxWait.isPositive()) throw new IllegalArgumentException("存活时间和等待上限必须大于 0");
        this.loader = loader;
        this.ttl = ttl.toNanos();
        this.waitNanos = maxWait.toNanos();
        this.clock = clock;
        System.getLogger("cache").log(System.Logger.Level.INFO, "单槽缓存：存活 " + ttl);
    }

    V get() {
        Future<Timed<V>> f;
        synchronized (this) {                      // 规则 3：查和占位是一步
            if (current == null || stale(current))
                current = worker.submit(() -> {
                    V value = Objects.requireNonNull(loader.get(), "查询返回了 null");
                    return new Timed<>(value, clock.getAsLong());      // 规则 2：取到值才开始计时
                });
            f = current;
        }
        try {
            return f.get(waitNanos, TimeUnit.NANOSECONDS).value();     // 规则 3：总期限
        } catch (TimeoutException e) {
            throw new IllegalStateException("等结果超时");
        } catch (InterruptedException e) {
            Thread.currentThread().interrupt();    // 只退出自己，后台查询照常跑完
            throw new IllegalStateException("等结果时被中断");
        } catch (ExecutionException e) {
            if (e.getCause() instanceof Error error) throw error;
            throw (RuntimeException) e.getCause();
        }
    }

    private boolean stale(Future<Timed<V>> f) {
        if (!f.isDone()) return false;
        // 规则 5：抛异常的不缓存
        return f.state() != Future.State.SUCCESS || clock.getAsLong() - f.resultNow().doneAt() >= ttl;
    }

    @Override public void close() {
        worker.shutdownNow();
        try {
            if (!worker.awaitTermination(5, TimeUnit.SECONDS))
                System.getLogger("cache").log(System.Logger.Level.WARNING, "查询没退出");
        } catch (InterruptedException e) {
            Thread.currentThread().interrupt();
        }
    }
}
```

### 边界情况

- 空输入或 null：参数为 null 会进键，算同一个键；查询返回 null 按失败处理。
- 重复或重入：查询里不要回头查同一个键，会等到超时。
- 并发：同键一个去算；不同键互不等待（锁只护表，查询在锁外）。
- 失败或超时：查询线程卡住时，别人按时放弃，但这个占位还在，查询要自带超时。
- 数量或时间上限：500 条，正在算的不淘汰，所以忙时可能暂时超出几条；正常最旧为一个期限加一次查询时间。
- 长时间运行：过期项留到被淘汰或再次访问，总数受上限管。
- 多实例：各缓存各的。
- 异步结果：要等它成功了再开始计时、再让别人复用。骨架只处理同步查询。

### 和规格卡不一样的地方

- 只有期限，没有版本号。规格卡允许只靠期限。能接受旧几秒的查询听本页，改完要马上看到的听规格卡、用版本号。
- 规格卡要求期限从开始取数之前起算，取回来就已到期的不交出去（R2，硬规则 3）。框架是从发起时起算，但先查后放。本页单飞、从取到值起算，数据最多旧一个期限加一次查询时间。期限只当“隔多久重查一次”时听本页；当“最多错这么久”时听规格卡，改记发起时刻，期限要比查询耗时长。
