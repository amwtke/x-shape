# 同一个键只让一个调用去取（Cache.get(key, valueLoader)）

[← 返回](README.md) · [规格卡](../../../shapes/S38-fill-on-miss.md) · 实例 `Z05-03`，贴合 · [直接看「照着写」](#照着写)

## 什么时候照它写

**先选一种填法。**

- **单飞**：取一次很贵或会打垮下游。用 `cache.get(key, loader)`，Spring 注解里是 `@Cacheable(sync = true)`。本页是这种。
- **先查后放**（可能重复填）：`get` 没有就自己算，再 `put`。`@Cacheable` 默认就是分开的取和存。计算纯且便宜、结果可互换时用它。要用 `unless`、多个缓存、或和别的缓存注解混用时，也只能用它。

业务例子：很多人同时点“下载发票”，版式文件要向开票系统取，又贵又慢，只放一个去取。值会被后台改的缓存（如商品详情），照 [S38-load-and-evict](S38-load-and-evict.md)。

别用的时候：`loader` 里还要读同一个缓存的别的键（递归）；或你要求**跨机器**只取一次。这里的单飞由缓存实现保证，本地缓存只管本进程（推断）。

## 框架固定的流程

接口只是“尽量”保证只调一次：

<!-- src: spring-context/src/main/java/org/springframework/cache/Cache.java:84-88 -->
```java
	 * <p>If possible, implementations should ensure that the loading operation
	 * is synchronized so that the specified {@code valueLoader} is only called
	 * once in case of concurrent access on the same key.
	 * <p>If the {@code valueLoader} throws an exception, it is wrapped in
	 * a {@link ValueRetrievalException}
```

`sync=true` 且方法返回普通值时，切面只调这一个方法（返回 `CompletableFuture` 或响应式类型走 `retrieve`）：

<!-- src: spring-context/src/main/java/org/springframework/cache/interceptor/CacheAspectSupport.java:460-469 -->
```java
			try {
				return wrapCacheValue(method, doGet(cache, key, () -> unwrapReturnValue(invokeOperation(invoker))));
			}
			catch (Cache.ValueRetrievalException ex) {
				// Directly propagate ThrowableWrapper from the invoker,
				// or potentially also an IllegalArgumentException etc.
				ReflectionUtils.rethrowRuntimeException(ex.getCause());
				// Never reached
				return null;
			}
```

`loader` 就是原业务方法。它抛的异常先被包成 `ValueRetrievalException`，这里再拆出来原样抛。

缓存本身出故障时走另一条路：

<!-- src: spring-context/src/main/java/org/springframework/cache/interceptor/AbstractCacheInvoker.java:83-93 -->
```java
	protected <T> @Nullable T doGet(Cache cache, Object key, Callable<T> valueLoader) {
		try {
			return cache.get(key, valueLoader);
		}
		catch (Cache.ValueRetrievalException ex) {
			throw ex;
		}
		catch (RuntimeException ex) {
			getErrorHandler().handleCacheGetError(ex, cache, key);
			try {
				return valueLoader.call();
```

默认的错误处理器直接抛异常。如果你换成“只记日志”的处理器，这里就会直接调 `loader`：**没有单飞，结果也不写缓存**。缓存一挂，请求全部打到库上。

## 实现者写什么

缓存实现要用自己的原子操作。框架自带的内存版：

<!-- src: spring-context/src/main/java/org/springframework/cache/concurrent/ConcurrentMapCache.java:134-144 -->
```java
	@Override
	public <T> @Nullable T get(Object key, Callable<T> valueLoader) {
		return (T) fromStoreValue(this.store.computeIfAbsent(key, k -> {
			try {
				return toStoreValue(valueLoader.call());
			}
			catch (Throwable ex) {
				throw new ValueRetrievalException(key, valueLoader, ex);
			}
		}));
	}
```

`computeIfAbsent` 保证同一个键只算一次。`loader` 抛异常时什么都不存，下一个请求重新取。

Caffeine 版同样的结构，加载函数是：

<!-- src: spring-context-support/src/main/java/org/springframework/cache/caffeine/CaffeineCache.java:223-231 -->
```java
		@Override
		public Object apply(Object key) {
			try {
				return toStoreValue(this.valueLoader.call());
			}
			catch (Exception ex) {
				throw new ValueRetrievalException(key, this.valueLoader, ex);
			}
		}
```

## 写错了谁来拦

启动时不查，第一次调用时拦用法：

<!-- src: spring-context/src/main/java/org/springframework/cache/interceptor/CacheAspectSupport.java:770-788 -->
```java
			if (syncEnabled) {
				if (this.contexts.size() > 1) {
					throw new IllegalStateException(
							"A sync=true operation cannot be combined with other cache operations on '" + method + "'");
				}
				if (cacheableContexts.size() > 1) {
					throw new IllegalStateException(
							"Only one sync=true operation is allowed on '" + method + "'");
				}
				CacheOperationContext cacheableContext = cacheableContexts.iterator().next();
				CacheOperation operation = cacheableContext.getOperation();
				if (cacheableContext.getCaches().size() > 1) {
					throw new IllegalStateException(
							"A sync=true operation is restricted to a single cache on '" + operation + "'");
				}
				if (operation instanceof CacheableOperation cacheable && StringUtils.hasText(cacheable.getUnless())) {
					throw new IllegalStateException(
							"A sync=true operation does not support the unless attribute on '" + operation + "'");
				}
```

另有一条：`sync=true` 不能有两个 `@Cacheable`（775-778 行内）。缓存不支持异步取时也会抛错：`Cache` 接口默认抛 `UnsupportedOperationException`，没开异步模式的 `CaffeineCache` 抛 `IllegalStateException`。

没人拦的：

- 自己写的 `Cache` 实现是“先 get 再 put”：照样能跑，单飞没了。
- `ConcurrentMapCache` 默认允许 `null`：方法返回 `null` 会被记下来，**没有期限**。它也没有容量上限。
- `ConcurrentMapCache` 在加载期间占着哈希表的内部锁。`loader` 里再写同一个表，JDK 文档明确禁止，可能抛异常或卡住；别的键碰巧同一格时，写入和加载也要等。
- 异步的 `retrieve` 在 `computeIfAbsent` 里 `join()`，锁会占到远程调用结束。

## 照着写

本页骨架只管“填”：内容生成后不再改。值会被改、改完要看到新的，照 [S38-load-and-evict](S38-load-and-evict.md)。

### 规则

1. 取值只有一个入口，业务不手写 `get` 加 `put`。检查：下游查询只被缓存调用。
2. 同一个键同时只加载一次，加载不占全表的锁。检查：同键并发 100 次，加载计数为 1；卡住一个键，别的键照常。
3. 加载出错不缓存，原异常抛给调用者。检查：抛一次后再查，会重新加载。
4. “查无此物”记成空结果，期限短；查到的也要有期限。检查：到期后重新加载。
5. 条数有上限。检查：写入上限加一个键，条数不变。
6. 等别人加载要有超时。超时报忙，不返回空。检查：卡住加载，第二个请求按时失败。
7. 加载函数不回头读同一个缓存，且自带超时。（不在骨架里）

### 骨架

示意，已编译，未运行（Java 21）。

<!-- skel -->
```java
import java.time.Duration;
import java.util.*;
import java.util.concurrent.*;
import java.util.function.*;

record Invoice(String orderNo, byte[] pdf) {}
interface InvoiceGateway {                       // 开票系统：贵、慢；票一经生成不再变
    Optional<Invoice> fetch(String orderNo);     // 自带超时；空=还没开票，出错抛异常
}
final class BusyException extends RuntimeException {
    BusyException(Throwable cause) { super("取票繁忙", cause); }
}

final class SingleFlightCache<K, V> {
    private static final class Slot<V> {
        final CompletableFuture<Optional<V>> result = new CompletableFuture<>();
        volatile long expiresAt;
        boolean stale() { return result.isDone() && System.nanoTime() - expiresAt >= 0; }
    }
    private final Map<K, Slot<V>> slots;
    private final Function<K, Optional<V>> loader;
    private final Duration foundTtl, missingTtl, waitLimit;

    SingleFlightCache(Function<K, Optional<V>> loader, int maxEntries,
                      Duration foundTtl, Duration missingTtl, Duration waitLimit) {
        if (maxEntries <= 0 || !missingTtl.isPositive() || !foundTtl.isPositive() || !waitLimit.isPositive())
            throw new IllegalArgumentException("缓存参数不对");
        this.loader = Objects.requireNonNull(loader);
        this.foundTtl = foundTtl; this.missingTtl = missingTtl; this.waitLimit = waitLimit;
        // 规则 5：按最近使用淘汰
        this.slots = new LinkedHashMap<>(16, 0.75f, true) {
            @Override protected boolean removeEldestEntry(Map.Entry<K, Slot<V>> e) { return size() > maxEntries; }
        };
    }

    Optional<V> get(K key) {
        Objects.requireNonNull(key);
        Slot<V> slot; boolean mine = false;
        synchronized (slots) {                   // 规则 2：锁里只占位
            slot = slots.get(key);
            if (slot == null || slot.stale()) {
                slot = new Slot<>();
                slots.put(key, slot);
                mine = true;
            }
        }
        if (mine) load(key, slot);
        return await(slot);
    }

    private void load(K key, Slot<V> slot) {
        try {
            Optional<V> value = loader.apply(key);   // 规则 2：查下游在锁外
            // 规则 4：“没有”期限短，查到的也过期
            slot.expiresAt = System.nanoTime() + (value.isPresent() ? foundTtl : missingTtl).toNanos();
            slot.result.complete(value);
        } catch (Throwable ex) {
            synchronized (slots) { slots.remove(key, slot); }   // 规则 3：出错撤掉占位
            slot.result.completeExceptionally(ex);
        }
    }

    private Optional<V> await(Slot<V> slot) {
        try {
            return slot.result.get(waitLimit.toNanos(), TimeUnit.NANOSECONDS);   // 规则 6
        } catch (TimeoutException ex) {
            throw new BusyException(ex);
        } catch (InterruptedException ex) {
            Thread.currentThread().interrupt();
            throw new BusyException(ex);
        } catch (ExecutionException ex) {        // 规则 3：原样抛出
            if (ex.getCause() instanceof RuntimeException r) throw r;
            if (ex.getCause() instanceof Error e) throw e;
            throw new IllegalStateException(ex.getCause());
        }
    }
}

/** 装配和调用方。 */
final class InvoiceService {
    private final SingleFlightCache<String, Invoice> cache;
    InvoiceService(InvoiceGateway gateway) {
        cache = new SingleFlightCache<>(gateway::fetch, 2_000,
                Duration.ofHours(1), Duration.ofSeconds(10), Duration.ofSeconds(3));
    }
    byte[] download(String orderNo) {            // 规则 1：只从缓存取
        return cache.get(orderNo).map(Invoice::pdf)
                .orElseThrow(() -> new IllegalStateException("还没开票"));
    }
}
```

### 边界情况

- 空输入或 null：键为 null 直接抛；加载返回 `null` 会按出错处理。
- 重复或重入：加载函数回头读同一个键，会等自己直到超时。
- 并发：同键共享一次结果，等待者收到同一个值对象，当只读用。
- 失败或超时：发起加载的线程靠下游自己的超时；下游一直不返回，这个键一直报忙，直到占位被淘汰。
- 数量或时间上限：2000 条；超过时在途占位也可能被淘汰，同键会多取一次。
- 长时间运行：过期项在再次访问或淘汰时才走，内存以条数为界。
- 多实例：只管本进程；几台机器就可能取几次。

用 Spring 而不自己写时，期限和上限配在缓存实现上：`new CaffeineCacheManager("invoices")` 后调 `setCacheSpecification("maximumSize=2000,expireAfterWrite=1h")`。这个字符串只给整个缓存一个写入后期限，“没有”不能单独设短（Caffeine 的语法，本仓库源码里没有它，未核实）。

### 和规格卡不一样的地方

- Spring 的“只填一次”交给缓存实现，框架不强制也不检查。听规格卡和本页骨架。
- Spring 里 `null` 和普通值同一个期限，且没有等待超时。听本页骨架。
- 规格卡现在要求每个缓存给填充时限：到点撤占位、给发起者和等待者报错、晚到的结果丢弃（R9，硬规则 8）。Spring 没有，本页骨架也没做：加载在发起者线程上跑，只靠下游超时。听规格卡。
