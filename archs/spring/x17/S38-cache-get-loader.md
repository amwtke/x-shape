# 同一个键只让一个调用去取（Cache.get(key, valueLoader)）

[← 返回](README.md) · [规格卡](../../../shapes/S38-fill-on-miss.md) · 实例 `Z05-03`，贴合

## 什么时候照它写

**先选一种填法。**

- **单飞**：取一次很贵或会打垮下游。用 `cache.get(key, loader)`，Spring 注解里是 `@Cacheable(sync = true)`。本页是这种。
- **先查后放**（可能重复填）：`get` 没有就自己算，再 `put`。`@Cacheable` 默认就是分开的取和存。计算纯且便宜、结果可互换时用它。要用 `unless`、多个缓存、或和别的缓存注解混用时，也只能用它。

业务例子：秒杀开场，几万个请求查同一个商品详情，只放一个去查库。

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

1. 热点键用一个 `get(key, loader)`，不要手写 `get` 加 `put`。检查：同键并发 100 次，`loader` 计数为 1。
2. 换缓存实现时重跑这个并发测试。接口只写了 If possible。
3. 出错抛异常，不要返回 `null` 冒充“没有”。检查：`loader` 抛一次后再查，会重新加载。
4. 要记“没有”就用带期限的缓存配置。检查：过期后重新加载。
5. `loader` 不读写同一个缓存。检查：`loader` 里没有对它的引用。
6. 缓存故障要么直接失败，要么自己给 `loader` 加限流。检查：关掉缓存服务，下游请求量有上限。

示意，已编译，未运行（Java）：

<!-- stub: record Product(long id) {} interface ProductRepo { Product findById(long id); } -->

```text
class ProductQuery {
    private final LoadingTable<Long, Product> table;       // 按键单飞的表
    private final ProductRepo repo;
    ProductQuery(ProductRepo repo, LoadingTable<Long, Product> table) {
        this.repo = repo;
        this.table = table;
    }

    Optional<Product> find(long id) {
        // 只缓存查到的；“没有”和查库异常都不缓存
        return table.get(id, () -> Optional.ofNullable(repo.findById(id)));
    }
}

class LoadingTable<K, V> {
    private final ConcurrentHashMap<K, CompletableFuture<Optional<V>>> map = new ConcurrentHashMap<>();

    Optional<V> get(K key, Supplier<Optional<V>> loader) {
        var mine = new CompletableFuture<Optional<V>>();
        var old = map.putIfAbsent(key, mine);              // 占位
        if (old != null) return old.join();                // 别人在取，等结果
        try {
            var value = loader.get();                      // 表锁外面加载
            if (value.isEmpty()) map.remove(key, mine);    // “没有”不长期记
            mine.complete(value);
        }
        catch (Throwable ex) { map.remove(key, mine); mine.completeExceptionally(ex); }
        return mine.join();
    }
}
```

骨架没做期限和容量上限。真实项目优先用 Caffeine。

和规格卡不一样的地方：

- “只填一次”交给缓存实现，框架不强制，也不检查。
- 负结果没有单独的期限。`null` 和普通值一视同仁。
- 没有等待超时。
