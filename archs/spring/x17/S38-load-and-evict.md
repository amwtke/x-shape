# 读时没有就查，改了就作废（CacheAspectSupport）

[← 返回](README.md) · [规格卡](../../../shapes/S38-fill-on-miss.md) · 实例 [`Z05-11`](cases/Z05-11.md)，部分 · 另见 [`Z05-12`](cases/Z05-12.md)、[`Z05-03`](cases/Z05-03.md) · [直接看「照着写」](#照着写)

## 什么时候照它写

数据在库里，读得多、改得少，改的地方数得过来。读的时候缓存没有就去查，改的时候把那一条作废。这是业务里最常见的缓存需求。业务例子：商品详情。下单页高频读，运营在后台改价、改标题，改完前台要看到新的。

别用的时候：扣款、扣库存这类以当前值记账的读，直接读库。改数据的路径收不拢（脚本直接改库、别的系统也写），只靠过期时间不够，看 [S40 规格卡](../../../shapes/S40-validate-on-use.md)。

## 框架固定的流程

Spring 把读和清放在同一个模板里。`@Cacheable` 管读，`@CacheEvict` 管清：

<!-- src: spring-context/src/main/java/org/springframework/cache/interceptor/CacheAspectSupport.java:401-417 -->
```java
	private @Nullable Object execute(CacheOperationInvoker invoker, Method method, CacheOperationContexts contexts) {
		if (contexts.isSynchronized()) {
			// Special handling of synchronized invocation
			return executeSynchronized(invoker, method, contexts);
		}

		// Process any early evictions
		processCacheEvicts(contexts.get(CacheEvictOperation.class), true,
				CacheOperationExpressionEvaluator.NO_RESULT);

		// Check if we have a cached value matching the conditions
		Object cacheHit = findCachedValue(invoker, method, contexts);
		if (cacheHit == null || cacheHit instanceof Cache.ValueWrapper) {
			return evaluate(cacheHit, invoker, method, contexts);
		}
		return cacheHit;
	}
```

默认的读是三步分开的：查缓存，没有就调业务方法，再放进去。放完之后做“调用后清除”：

<!-- src: spring-context/src/main/java/org/springframework/cache/interceptor/CacheAspectSupport.java:569-588 -->
```java
		if (cacheHit == null) {
			collectPutRequests(contexts.get(CacheableOperation.class), cacheValue, cachePutRequests);
		}

		// Collect any explicit @CachePuts
		collectPutRequests(contexts.get(CachePutOperation.class), cacheValue, cachePutRequests);

		// Process any collected put requests, either from @CachePut or a @Cacheable miss
		for (CachePutRequest cachePutRequest : cachePutRequests) {
			Object returnOverride = cachePutRequest.apply(cacheValue);
			if (returnOverride != null) {
				returnValue = returnOverride;
			}
		}

		// Process any late evictions
		Object returnOverride = processCacheEvicts(
				contexts.get(CacheEvictOperation.class), false, returnValue);
		if (returnOverride != null) {
			returnValue = returnOverride;
```

清除就是按键删，或整个清空：

<!-- src: spring-context/src/main/java/org/springframework/cache/interceptor/CacheAspectSupport.java:663-679 -->
```java
			CacheEvictOperation operation = (CacheEvictOperation) context.metadata.operation;
			if (isConditionPassing(context, result)) {
				Object key = context.getGeneratedKey();
				for (Cache cache : context.getCaches()) {
					if (operation.isCacheWide()) {
						logInvalidating(context, operation, null);
						doClear(cache, operation.isBeforeInvocation());
					}
					else {
						if (key == null) {
							key = generateKey(context, result);
						}
						logInvalidating(context, operation, key);
						doEvict(cache, key, operation.isBeforeInvocation());
					}
				}
			}
```

**这里是最大的坑。** 第 577-581 行的写入不比任何版本。一个请求读到旧值，还没放进缓存时，另一个请求改了库并清了缓存（这时没东西可清），随后旧值被放进去。它会一直留到过期；没配过期就一直留着。并发没命中时，原方法也会同时执行多次。

`sync=true` 换成缓存自己的单次加载。内存实现是：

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

同一个类的 `evict` 是 `this.store.remove(key)`。它碰上同键正在加载时，会等加载完再删，旧值留不下。这是对着 JDK 21 `ConcurrentHashMap` 源码看出来的（`remove`、`clear` 要锁住加载占着的格子；没运行验证），不是 Spring 写明的保证；换别的缓存实现要重新验证。`sync=true` 的方法上不能再叠别的缓存注解，清除要写在改数据的方法上。

事务里的清除，要用事务感知的包装才会推到提交后：

<!-- src: spring-context-support/src/main/java/org/springframework/cache/transaction/TransactionAwareCacheDecorator.java:115-130 -->
```java
	public void evict(final Object key) {
		if (TransactionSynchronizationManager.isSynchronizationActive()) {
			TransactionSynchronizationManager.registerSynchronization(new TransactionSynchronization() {
				@Override
				public void afterCommit() {
					TransactionAwareCacheDecorator.this.targetCache.evict(key);
				}
			});
		}
		else {
			this.targetCache.evict(key);
		}
	}

	@Override
	public boolean evictIfPresent(Object key) {
```

推后的是 `put`、`evict`、`clear`。`beforeInvocation=true` 走的是 `evictIfPresent`、`invalidate`，立刻执行。

## 实现者写什么

读方法上写 `@Cacheable(sync = true)`，每个改数据的方法上写 `@CacheEvict`，两边的缓存名和键要一致。期限和条数上限配在缓存实现上，例如 `CaffeineCacheManager.setCacheSpecification("maximumSize=10000,expireAfterWrite=10m")`。`ConcurrentMapCacheManager` 没有这两样。

## 写错了谁来拦

`sync=true` 混用别的缓存操作，调用时抛异常。下面这些没人拦：

- 改数据的方法漏标 `@CacheEvict`，或两边的键对不上：缓存一直是旧的。
- 改数据的方法抛异常：调用后清除不执行。写库超时、结果不明时，库可能已经改了。
- `beforeInvocation=true`：清完到写完之间，别的请求又把旧值填回来。
- 没开事务感知时，清除在方法返回时执行。方法参与外层事务时，清除一定早于提交。方法自己开事务时，先后看缓存和事务两层切面谁在外；两者的默认顺序值相同，没指定谁在外。
- 默认的代理模式下，同一个类里自己调自己不经过缓存（`EnableCaching` 的文档写明）。
- 方法返回 `null` 时，默认允许记下 `null`，期限和正常值一样。
- 清除只管当前用的那个缓存。本地缓存的其他实例收不到。

## 照着写

### 规则

1. 读只走一个入口，业务不绕过缓存查库，也不自己 `put`。检查：仓库的查询方法只被缓存调用。
2. 同一个键同时只加载一次，加载不占全表的锁。例外：加载途中被作废（规则 6），后来的请求另起一次查询，同键短时间有两个查询在跑；这是为了不留旧值有意接受的。检查：没有作废时，同键并发 100 次只查一次库；慢的键不挡别的键。
3. “查无此物”记成空结果，期限短。出错不记，原异常抛给调用者。检查：让查询抛异常一次，下次会重查。
4. 条数有上限，每个值都有过期时间兜底。检查：写入上限加一个键，条数不变；到期后重查。
5. 改数据只走统一入口：写完提交后作废并通知，写抛异常也作废。检查：搜仓库写方法，调用点只在入口里。
6. 加载途中被作废，加载结果不能留在缓存里。检查：卡住加载，改数据，放行，下一次读到新值。
7. 等别人加载要有超时。超时报忙，不返回空，也不自己去查。检查：卡住加载，第二个请求在期限内失败。
8. 改数据时有事务，作废和广播登记到提交后做；没有事务，写完立即做。查询读主库、自带超时、不加入调用方的事务。检查：事务里改价，提交后读到新值；事务里改完再读、然后回滚，缓存里没有没提交的值。

### 骨架

示意，已编译，未运行（Java 21）。

<!-- skel -->
```java
import java.time.Duration;
import java.util.*;
import java.util.concurrent.*;
import java.util.function.*;

record Product(long id, String name, long priceCents) {}
interface ProductRepo {
    // 规则 8：读主库，自带超时，用独立连接、不加入调用方事务（免得缓存没提交的值）
    Optional<Product> findById(long id);   // 空=确实没有，出错抛异常
    void save(Product p);                  // 有事务就随事务，没有则返回时已提交
}
interface Tx {                             // 当前线程的事务，按所用的事务框架实现
    boolean active();
    void afterCommit(Runnable r);          // 提交成功后才跑，回滚不跑
}
interface ChangeBus {                      // 广播：每个实例都收到，不是抢着消费
    void publish(long id);
    void subscribe(Consumer<Long> onChanged, Runnable onReconnect);
}
// 缓存内部用的壳：原异常套在里面，await 拆掉壳再抛
final class LoadFailed extends RuntimeException { LoadFailed(Throwable c) { super(c); } }
final class CacheBusyException extends RuntimeException { CacheBusyException(Throwable c) { super("加载繁忙", c); } }

final class LoadingCache<K, V> {
    private static final class Slot<V> {   // 一次加载一个对象，对象身份就是版本
        final CompletableFuture<Optional<V>> result = new CompletableFuture<>();
        volatile long expiresAt;
        boolean stale() { return result.isDone() && System.nanoTime() - expiresAt >= 0; }
    }
    private final Map<K, Slot<V>> slots;
    private final Function<K, Optional<V>> loader;
    private final Duration foundTtl, missingTtl, waitLimit;

    LoadingCache(Function<K, Optional<V>> loader, int maxEntries,
                 Duration foundTtl, Duration missingTtl, Duration waitLimit) {
        if (maxEntries <= 0 || !missingTtl.isPositive() || missingTtl.compareTo(foundTtl) > 0
                || !waitLimit.isPositive()) throw new IllegalArgumentException("缓存参数不对");
        this.loader = Objects.requireNonNull(loader);
        this.foundTtl = foundTtl; this.missingTtl = missingTtl; this.waitLimit = waitLimit;
        // 规则 4：按最近使用淘汰，条数不超过上限
        this.slots = new LinkedHashMap<>(16, 0.75f, true) {
            @Override protected boolean removeEldestEntry(Map.Entry<K, Slot<V>> e) { return size() > maxEntries; }
        };
    }

    Optional<V> get(K key) {
        Objects.requireNonNull(key);
        Slot<V> slot; boolean mine = false;
        synchronized (slots) {             // 规则 2：锁里只占位，查库在锁外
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
        long start = System.nanoTime();    // 期限从开始读算起
        try {
            Optional<V> value = loader.apply(key);
            // 规则 3：“没有”也记，期限短；规则 4：查到的也会过期
            slot.expiresAt = start + (value.isPresent() ? foundTtl : missingTtl).toNanos();
            // 规则 6：途中被作废时 slot 已不在表里，结果只给先来的等待者，不会留下
            slot.result.complete(value);
        } catch (Throwable ex) {
            synchronized (slots) { slots.remove(key, slot); }   // 规则 3：出错不缓存
            slot.result.completeExceptionally(new LoadFailed(ex));   // 不套壳时，原异常若是 CompletionException 会被 get() 剥掉
        }
    }

    private Optional<V> await(Slot<V> slot) {
        try {
            // 规则 7：等别人有超时
            return slot.result.get(waitLimit.toNanos(), TimeUnit.NANOSECONDS);
        } catch (TimeoutException ex) {
            throw new CacheBusyException(ex);
        } catch (InterruptedException ex) {
            Thread.currentThread().interrupt();
            throw new CacheBusyException(ex);
        } catch (ExecutionException ex) {   // 规则 3：拆掉自己套的那层，抛原始异常
            Throwable original = ex.getCause().getCause();
            if (original instanceof RuntimeException r) throw r;
            if (original instanceof Error e) throw e;
            throw new IllegalStateException(original);
        }
    }

    void invalidate(K key) { synchronized (slots) { slots.remove(key); } }
    void invalidateAll() { synchronized (slots) { slots.clear(); } }
}

/** 装配和调用方：商品的读和改都只经过这里。 */
final class ProductService {
    private final ProductRepo repo; private final ChangeBus bus; private final Tx tx;
    private final LoadingCache<Long, Product> cache;

    ProductService(ProductRepo repo, ChangeBus bus, Tx tx) {
        this.repo = repo; this.bus = bus; this.tx = tx;
        this.cache = new LoadingCache<>(repo::findById, 10_000,
                Duration.ofMinutes(10), Duration.ofSeconds(30), Duration.ofSeconds(2));
        bus.subscribe(cache::invalidate, cache::invalidateAll);   // 断线重连后整表清
    }
    // 规则 1：读只走这里
    Optional<Product> detail(long id) { return cache.get(id); }

    void save(Product p) { change(p.id(), () -> repo.save(p)); }  // 新建也走这里，清掉“没有”

    // 规则 5：唯一写入口。只作废，不回填新值
    private void change(long id, Runnable write) {
        // 规则 8：有事务就登记到提交后。回滚时不作废也无害：库没变，缓存里还是对的
        boolean inTx = tx.active();
        if (inTx) tx.afterCommit(() -> drop(id));
        try {
            write.run();
        } finally {                        // 没有事务：立即作废，写抛异常也作废
            if (!inTx) drop(id);
        }
    }

    private void drop(long id) {
        cache.invalidate(id);
        try {
            bus.publish(id);
        } catch (RuntimeException ex) {    // 别的实例靠过期兜底；不盖掉写库的结果
            System.getLogger("cache").log(System.Logger.Level.ERROR, "失效通知没发出去 " + id, ex);
        }
    }
}
```

### 边界情况

- 空输入或 null：键为 null 直接抛；查询返回 `null` 会按出错处理。“没有”用 `Optional.empty()`。
- 重复或重入：重复作废无害。查询函数里不能回头读同一个键，否则自己等自己，到超时报忙。
- 并发：改之前就开始等的请求可能拿到旧值；改完之后来的请求一定重新查（本实例内）。提交到作废之间有很短的窗口仍读到旧值。A 正在加载时，B 在事务里改价：提交后的作废把 A 的占位摘掉；A 若在提交前已加载完，旧值也在这时删掉。两种情况旧值都不留。
- 失败或超时：发起加载的线程不受等待超时限制，靠查询自己的超时。查询一直不返回时，这个键的请求都报忙，直到它被作废或淘汰。多个等待者收到同一个异常对象。查询抛运行时异常或 `Error`，调用者拿到的就是那个对象，类型不变（它本身是 `CompletionException` 时也一样）。受检异常（只有绕过编译检查才抛得出来）会包成 `IllegalStateException`。提交超时、结果不明时，提交后回调可能不跑而库已改，最多旧一个过期时间。
- 数量或时间上限：上限 10000；查到 10 分钟，没有 30 秒。大量不存在的编号会挤掉正常条目，入口先校验编号格式，或照 [S38-view-cache](S38-view-cache.md) 把“没有”单独限额。超过上限时在途的占位也可能被淘汰，同键会多查一次。
- 事务：`Tx` 由业务按所用框架实现（Spring 下用 `TransactionSynchronizationManager`）。同一事务里改完再读，缓存可能还给旧值。
- 长时间运行：过期项不主动清，靠再次访问替换或被淘汰；内存以条数上限为界。
- 多实例：单飞只管本进程，N 台机器同一个键最多查 N 次（作废例外另算）。要全局只查一次得加分布式锁，通常不值得。改的实例提交后广播键，每个实例只做 `invalidate`。消息重复、乱序都无害，因为只删不写。消息丢了最多旧一个过期时间。订阅断线重连后整表清。骨架没有处理发送重试；一条都不许丢时，在同一事务里写发件表再投递。

### 和规格卡不一样的地方

- 规格卡只讲填。作废按 [S39 规格卡](../../../shapes/S39-invalidate-on-change.md)。这里只有一个缓存持有者，没做登记表，直接调 `invalidate`；持有者多了照 [S39-cascade-reset](S39-cascade-reset.md)。
- Spring 默认的读写分开、不比版本、没有超时。听规格卡和本页骨架。
- 本页用“占位对象是否还在表里”代替版本号。两种都行，听本页，因为不用另存版本。
- 规格卡现在要求每个缓存给填充时限：到点撤占位、给发起者和等待者报错、晚到的结果丢弃（R9，硬规则 8）。本页骨架没做：查询在发起者线程上跑，只靠查询自己的超时。听规格卡。
