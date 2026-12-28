# 按键缓存对象，连“没有”一起记（AbstractCachingViewResolver）

[← 返回](README.md) · [规格卡](../../../shapes/S38-fill-on-miss.md) · 实例 `Z29-16`，贴合 · [直接看「照着写」](#照着写)

## 什么时候照它写

**先选一种填法。**

- **单飞**（同一个键只让一个人去取）：取一次很贵、会打下游、有副作用，或大家必须拿到同一个对象。本页是这种。
- **先查后放**（没命中各算各的，再放进表里，可能重复填）：计算是纯的、便宜的，算两次结果能互换。代码最少，也不怕递归。
- 拿不准时问一句：热点键刚失效，100 个请求各算一次，扛得住吗？扛得住就先查后放。

本页的写法：缓存归基类管，子类只写“怎么造一个”。查不到的也记下来。条数有上限。

业务例子：按“渠道 + 语言”取订单通知模板。造模板要读库和编译；不存在的渠道会被反复请求。

别用的时候：键很多、造得慢、要求不同键互不阻塞。框架这把锁是**整张表一把**；页末骨架改成了按键占位。

## 框架固定的流程

<!-- src: spring-webmvc/src/main/java/org/springframework/web/servlet/view/AbstractCachingViewResolver.java:159-189 -->
```java
	public @Nullable View resolveViewName(String viewName, Locale locale) throws Exception {
		if (!isCache()) {
			return createView(viewName, locale);
		}
		else {
			Object cacheKey = getCacheKey(viewName, locale);
			View view = this.viewAccessCache.get(cacheKey);
			if (view == null) {
				synchronized (this.viewCreationCache) {
					view = this.viewCreationCache.get(cacheKey);
					if (view == null) {
						// Ask the subclass to create the View object.
						view = createView(viewName, locale);
						if (view == null && this.cacheUnresolved) {
							view = UNRESOLVED_VIEW;
						}
						if (view != null && this.cacheFilter.filter(view, viewName, locale)) {
							this.viewAccessCache.put(cacheKey, view);
							this.viewCreationCache.put(cacheKey, view);
						}
					}
				}
			}
			else {
				if (logger.isTraceEnabled()) {
					logger.trace(formatKey(cacheKey) + "served from cache");
				}
			}
			return (view != UNRESOLVED_VIEW ? view : null);
		}
	}
```

读法：

- 先无锁查快表 `viewAccessCache`。
- 没有才进锁，对 `viewCreationCache` 再查一次（二次检查）。第二个到的线程在这里拿到第一个造好的结果。
- 造出来是 `null`，且 `cacheUnresolved` 打开，就放占位对象 `UNRESOLVED_VIEW`。返回前再换回 `null`。
- `createView` 抛异常时，两张表都没写。下一次请求会重新造。

容量上限在锁里那张表上：

<!-- src: spring-webmvc/src/main/java/org/springframework/web/servlet/view/AbstractCachingViewResolver.java:64-81 -->
```java
	/** Fast access cache for Views, returning already cached instances without a global lock. */
	private final Map<Object, View> viewAccessCache = new ConcurrentHashMap<>(DEFAULT_CACHE_LIMIT);

	/** Map from view key to View instance, synchronized for View creation. */
	@SuppressWarnings("serial")
	private final Map<Object, View> viewCreationCache =
			new LinkedHashMap<>(DEFAULT_CACHE_LIMIT, 0.75f, true) {
				@Override
				protected boolean removeEldestEntry(Map.Entry<Object, View> eldest) {
					if (size() > getCacheLimit()) {
						viewAccessCache.remove(eldest.getKey());
						return true;
					}
					else {
						return false;
					}
				}
			};
```

注意一处。`accessOrder` 是 `true`，看着像按最近使用淘汰。但命中走的是第 165 行的快表，不碰这张 `LinkedHashMap`。所以实际淘汰顺序接近**先放进去的先走**，热点键也会被挤掉。

占位记下后没有期限。只能手工清：

<!-- src: spring-webmvc/src/main/java/org/springframework/web/servlet/view/AbstractCachingViewResolver.java:220-225 -->
```java
			Object cacheKey = getCacheKey(viewName, locale);
			Object cachedView;
			synchronized (this.viewCreationCache) {
				this.viewAccessCache.remove(cacheKey);
				cachedView = this.viewCreationCache.remove(cacheKey);
			}
```

`clearCache()` 则整表清。

## 实现者写什么

只有一个抽象方法：`loadView(viewName, locale)`。框架自带的实现：

<!-- src: spring-webmvc/src/main/java/org/springframework/web/servlet/view/UrlBasedViewResolver.java:521-526 -->
```java
	@Override
	protected @Nullable View loadView(String viewName, Locale locale) throws Exception {
		AbstractUrlBasedView view = buildView(viewName);
		View result = applyLifecycleMethods(viewName, view);
		return (view.checkResource(locale) ? result : null);
	}
```

资源不存在就返回 `null`，由基类决定记不记“没有”。它还把缓存键改成只用名字：

<!-- src: spring-webmvc/src/main/java/org/springframework/web/servlet/view/UrlBasedViewResolver.java:424-427 -->
```java
	@Override
	protected Object getCacheKey(String viewName, Locale locale) {
		return viewName;
	}
```

改键的前提是：语言不影响结果。

## 写错了谁来拦

- 没写 `loadView`：编译器拦。
- 关了缓存还调 `removeFromCache`：只打一条 warn。
- 键漏了某个影响结果的输入：**没人拦**，会串数据。
- `loadView` 把临时故障写成返回 `null`：**没人拦**，“没有”会一直记着，直到手工清或被挤掉。
- 自定义 `CacheFilter` 返回 `false`：这个键每次都重造。它收到的 `view` 可能是占位对象，取 `getContentType()` 得到 `null`。
- 慢的 `loadView`：所有未命中的键一起排队。命中的键不受影响。

## 照着写

本页骨架管“键能被外部随便造”的情形：查到的和“没有”分开限额。源数据会改的，照 [S38-load-and-evict](S38-load-and-evict.md)。

### 规则

1. 取值只有一个入口，业务不直接调加载函数。检查：加载函数只被缓存调用。
2. 同键只加载一次，不同键互不排队。检查：卡住一个键，别的键照常。
3. “确实没有”返回空；出错抛异常、什么都不记。检查：抛一次后再查会重新加载。
4. “没有”有期限。检查：到期后重新加载。
5. 查到的和“没有”各有条数上限，垃圾键挤不掉正常条目。检查：灌一万个假键，正常条目还在。
6. 淘汰按最近使用，读命中也要刷新顺序。检查：常读的键在超限后还在。
7. 键包含所有影响结果的输入。检查：换渠道或语言得到不同条目。

### 骨架

示意，已编译，未运行（Java 21）。

<!-- skel -->
```java
import java.time.Duration;
import java.util.*;
import java.util.concurrent.*;
import java.util.function.*;

record TemplateKey(String channel, Locale locale) {      // 规则 7：影响结果的输入都在键里
    TemplateKey { Objects.requireNonNull(channel); Objects.requireNonNull(locale); }
}
record Template(String body) {}
interface TemplateRepo {
    Optional<Template> load(TemplateKey key);            // 自带超时；出错抛异常
}

final class Lru<K, V> extends LinkedHashMap<K, V> {
    private final int max;
    Lru(int max) {
        super(16, 0.75f, true);                          // 规则 6：get 也刷新顺序
        if (max <= 0) throw new IllegalArgumentException("上限必须为正");
        this.max = max;
    }
    @Override protected boolean removeEldestEntry(Map.Entry<K, V> e) { return size() > max; }
}

final class TemplateCache {
    private final Function<TemplateKey, Optional<Template>> loader;
    // 规则 5：两张表各自限额
    private final Lru<TemplateKey, Template> found = new Lru<>(1_000);
    private final Lru<TemplateKey, Long> missingUntil = new Lru<>(200);
    private final Map<TemplateKey, CompletableFuture<Optional<Template>>> loading = new HashMap<>();
    private final Object lock = new Object();
    private final long missingNanos, waitNanos;

    TemplateCache(Function<TemplateKey, Optional<Template>> loader, Duration missingTtl, Duration waitLimit) {
        this.loader = Objects.requireNonNull(loader);
        this.missingNanos = missingTtl.toNanos();
        this.waitNanos = waitLimit.toNanos();
    }

    Optional<Template> get(TemplateKey key) {
        CompletableFuture<Optional<Template>> flight;
        boolean mine = false;
        synchronized (lock) {                            // 规则 2：锁里只查表和占位
            Template hit = found.get(key);
            if (hit != null) return Optional.of(hit);
            Long until = missingUntil.get(key);
            if (until != null && System.nanoTime() - until < 0) return Optional.empty();   // 规则 4
            flight = loading.get(key);
            if (flight == null) {
                loading.put(key, flight = new CompletableFuture<>());
                mine = true;
            }
        }
        if (mine) fill(key, flight);
        try {
            return flight.get(waitNanos, TimeUnit.NANOSECONDS);
        } catch (InterruptedException ex) {
            Thread.currentThread().interrupt();
            throw new IllegalStateException("等待被中断", ex);
        } catch (TimeoutException ex) {
            throw new IllegalStateException("模板加载繁忙", ex);
        } catch (ExecutionException ex) {
            if (ex.getCause() instanceof RuntimeException r) throw r;
            if (ex.getCause() instanceof Error e) throw e;
            throw new IllegalStateException(ex.getCause());
        }
    }

    private void fill(TemplateKey key, CompletableFuture<Optional<Template>> flight) {
        try {
            Optional<Template> value = loader.apply(key);
            synchronized (lock) {
                if (value.isPresent()) { found.put(key, value.get()); missingUntil.remove(key); }
                else missingUntil.put(key, System.nanoTime() + missingNanos);
                loading.remove(key);
            }
            flight.complete(value);
        } catch (Throwable ex) {                         // 规则 3：只撤占位
            synchronized (lock) { loading.remove(key); }
            flight.completeExceptionally(ex);
        }
    }
}

/** 装配和调用方：发订单通知。 */
final class OrderNotifier {
    private final TemplateCache templates;
    OrderNotifier(TemplateRepo repo) {
        templates = new TemplateCache(repo::load, Duration.ofSeconds(30), Duration.ofSeconds(2));
    }
    String render(String channel, Locale locale, String orderNo) {
        Template t = templates.get(new TemplateKey(channel, locale))   // 规则 1
                .orElseThrow(() -> new IllegalArgumentException("没有这个渠道的模板"));
        return t.body().replace("{orderNo}", orderNo);
    }
}
```

### 边界情况

- 空输入或 null：渠道、语言为 null 在造键时抛；加载返回 `null` 按出错处理。
- 重复或重入：加载函数回头读同一个键，会等自己直到超时。
- 并发：同键共享一次结果；锁里没有慢操作。
- 失败或超时：出错不记。加载不返回时这个键一直报忙，靠加载自己的超时解开。
- 数量或时间上限：查到 1000、“没有” 200、30 秒。查到的没有期限，因为本页假定模板只随发版改。
- 长时间运行：过期的“没有”在再次加载或被淘汰时清掉。
- 多实例：各存各的。模板会在线改时，本页骨架不够。

### 和规格卡不一样的地方

- 框架用一把全表锁代替“正在填”的占位，不同键也互相等。听规格卡，用按键占位。
- 框架的“没有”（`UNRESOLVED_VIEW`）没有期限，没有等待超时。听规格卡。
- 框架命中走快表、不刷新淘汰顺序。听本页骨架。
- 规格卡现在要求每个缓存给填充时限：到点撤占位、给发起者和等待者报错、晚到的结果丢弃（R9，硬规则 8）。框架没有，本页骨架也没做，只靠加载自己的超时。听规格卡。
