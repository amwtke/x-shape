# 按键缓存对象，连“没有”一起记（AbstractCachingViewResolver）

[← 返回](README.md) · [规格卡](../../../shapes/S38-fill-on-miss.md) · 实例 `Z29-16`，贴合

## 什么时候照它写

**先选一种填法。**

- **单飞**（同一个键只让一个人去取）：取一次很贵、会打下游、有副作用，或大家必须拿到同一个对象。本页是这种。
- **先查后放**（没命中各算各的，再放进表里，可能重复填）：计算是纯的、便宜的，算两次结果能互换。代码最少，也不怕递归。
- 拿不准时问一句：热点键刚失效，100 个请求各算一次，扛得住吗？扛得住就先查后放。

本页的写法：缓存归基类管，子类只写“怎么造一个”。查不到的也记下来。条数有上限。

业务例子：按“渠道 + 语言”取订单通知模板。造模板要读库和编译；不存在的渠道会被反复请求。

别用的时候：键很多、造得慢、要求不同键互不阻塞。本页这把锁是**整张表一把**，不是每个键一把。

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

1. 查缓存只有一个入口。业务代码不直接调 `load`。
2. 进锁后必须再查一次。检查：同键并发两次，`load` 只调一次。
3. “确实没有”返回空；“出错了”抛异常。检查：`load` 里没有吞异常后返回 `null`。
4. “没有”要带期限。框架这里没有，业务要自己加。检查：过期后再查会重新 `load`。
5. 键能被外部输入撑大时，必须有条数上限。要保热点就换成熟的缓存库（如 Caffeine），别照抄这里的淘汰。
6. 键包含所有影响结果的输入。`load` 里不做慢调用以外的加锁，也不回头查同一个缓存的别的键（推断：本实现的锁可重入，换成按键的锁就可能死锁）。

示意，已编译，未运行（Java）：

<!-- stub: record Template(String text) {} -->

```text
public abstract class TemplateCache {
    private record Slot(Template value, long expireAt) {}   // value==null 表示“没有”
    private static final long MISSING_TTL = 30_000;
    private final Map<String, Slot> fast = new ConcurrentHashMap<>();
    private final Map<String, Slot> slow = new LinkedHashMap<>() {
        protected boolean removeEldestEntry(Map.Entry<String, Slot> e) {
            if (size() <= 1000) return false;
            fast.remove(e.getKey());
            return true;
        }
    };

    public final Optional<Template> get(String key) {
        Slot s = fast.get(key);
        if (s == null || s.expireAt() < System.currentTimeMillis()) {
            synchronized (slow) {
                s = slow.get(key);
                if (s == null || s.expireAt() < System.currentTimeMillis()) {
                    Template t = load(key);                 // 抛异常则什么都不记
                    long until = (t == null ? System.currentTimeMillis() + MISSING_TTL : Long.MAX_VALUE);
                    s = new Slot(t, until);
                    slow.put(key, s);
                    fast.put(key, s);
                }
            }
        }
        return Optional.ofNullable(s.value());
    }
    protected abstract Template load(String key);
}
```

和规格卡不一样的地方：

- 占位（“正在填”）不存在。用一把全表锁代替，所以不同键也互相等。
- 规格卡要求“没有”带有效期。这里的 `UNRESOLVED_VIEW` 没有期限。
- 没有等待超时。
