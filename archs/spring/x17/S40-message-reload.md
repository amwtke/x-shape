# 过了期限才比时间戳，一人刷新别人用旧的（ReloadableResourceBundleMessageSource）

[← 返回](README.md) · [规格卡](../../../shapes/S40-validate-on-use.md) · 实例 `Z04-22`，贴合

## 什么时候照它写

读得极多，源头偶尔改，允许旧几秒，刷新时不想让大家排队。三层办法：期限内直接用；过期了比时间戳；没变只续期，变了才重读。

业务例子：支付页的提示文案、各地区的费率表放在文件里，改完不重启。

别用的时候：旧值会造成错账（比如扣款金额）。那种要每次比版本，取不到就报错。

## 框架固定的流程

期限内直接返回：

<!-- src: spring-context/src/main/java/org/springframework/context/support/ReloadableResourceBundleMessageSource.java:429-434 -->
```java
		if (propHolder != null) {
			originalTimestamp = propHolder.getRefreshTimestamp();
			if (originalTimestamp == -1 || originalTimestamp > System.currentTimeMillis() - getCacheMillis()) {
				// Up to date
				return propHolder;
			}
```

过期后抢刷新锁：

<!-- src: spring-context/src/main/java/org/springframework/context/support/ReloadableResourceBundleMessageSource.java:445-465 -->
```java
		if (this.concurrentRefresh && propHolder.getRefreshTimestamp() >= 0) {
			// A populated but stale holder -> could keep using it.
			if (!propHolder.refreshLock.tryLock()) {
				// Getting refreshed by another thread already ->
				// let's return the existing properties for the time being.
				return propHolder;
			}
		}
		else {
			propHolder.refreshLock.lock();
		}
		try {
			PropertiesHolder existingHolder = this.cachedProperties.get(filename);
			if (existingHolder != null && existingHolder.getRefreshTimestamp() > originalTimestamp) {
				return existingHolder;
			}
			return refreshProperties(filename, propHolder);
		}
		finally {
			propHolder.refreshLock.unlock();
		}
```

读法：

- 手里有旧值时用 `tryLock`。抢不到就拿旧值走人（`concurrentRefresh` 默认开；关掉后一律 `lock`）。
- 第一次加载没有旧值，只能 `lock` 等着。
- 拿到锁后再查一次，别人刚刷过就直接用。

锁是每个文件一把。

拿到锁后比时间戳：

<!-- src: spring-context/src/main/java/org/springframework/context/support/ReloadableResourceBundleMessageSource.java:481-493 -->
```java
			long fileTimestamp = -1;
			if (getCacheMillis() >= 0) {
				// Last-modified timestamp of file will just be read if caching with timeout.
				try {
					fileTimestamp = resource.lastModified();
					if (propHolder != null && propHolder.getFileTimestamp() == fileTimestamp) {
						if (logger.isDebugEnabled()) {
							logger.debug("Re-caching properties for filename [" + filename + "] - file hasn't been modified");
						}
						propHolder.setRefreshTimestamp(refreshTimestamp);
						return propHolder;
					}
				}
```

没变就只更新刷新时刻。按文件算出的 `MessageFormat` 缓存挂在同一个缓存项上，内容换了它们一起丢。

## 实现者写什么

一般只配 `cacheSeconds` 和 `concurrentRefresh`。默认 `cacheSeconds=-1`，永远不重读。要换文件格式就覆盖 `loadProperties`。

立刻生效靠手工清：

<!-- src: spring-context/src/main/java/org/springframework/context/support/ReloadableResourceBundleMessageSource.java:633-637 -->
```java
	public void clearCache() {
		logger.debug("Clearing entire resource bundle cache");
		this.cachedProperties.clear();
		this.cachedMergedProperties.clear();
	}
```

清不干净的两处：

- 默认 `cacheSeconds=-1` 时，JVM 可用列表之外的自定义 `Locale`，合并结果放在另一张表 `customLocaleProperties` 里。`clearCache()` 不清它，这些语言仍返回旧文案。
- 清空时正好有线程在加载，旧结果可能在清空之后又放回去（推断）。

## 写错了谁来拦

启动时不检查文件内容。运行时出错是这样处理的：

<!-- src: spring-context/src/main/java/org/springframework/context/support/ReloadableResourceBundleMessageSource.java:502-512 -->
```java
			try {
				Properties props = loadProperties(resource, filename);
				propHolder = new PropertiesHolder(props, fileTimestamp);
			}
			catch (IOException ex) {
				if (logger.isWarnEnabled()) {
					logger.warn("Could not parse properties file [" + resource.getFilename() + "]", ex);
				}
				// Empty holder representing "not valid".
				propHolder = new PropertiesHolder();
			}
```

**这是最大的坑：XML 文件写坏了（或读文件出 `IOException`），好的旧内容被一个空缓存项顶掉**，只记一条 warn。下个期限才会再读（非 JVM 列表的 `Locale` 不留空项，下次取就重读）。

其他：

- 文件不见了，同样换成空项，只记 debug。
- 取不到修改时间时，注释说“永久缓存”，但按代码会往下走去重读，每个期限一次。
- 只捕获 `IOException`。别的解析异常（如 `.properties` 里写错的 `\u` 转义抛 `IllegalArgumentException`）直接抛给调用方。
- `cacheSeconds=0` 每次取文案都查文件。
- 类路径里的文件可能被类加载器缓存，过期了也读不到新内容（源码注释如此说）。

## 照着写

1. 缓存项记三样：值、源头时间戳、上次检查时刻。检查：时间戳没变时不重新解析。
2. **新内容解析成功才替换**。失败保留旧值并告警。检查：写坏文件后仍返回旧值。
3. 有旧值时用 `tryLock`，没旧值时 `lock`。检查：刷新卡住时，别的请求不阻塞。
4. 拿锁后再查一次。检查：并发过期只读一次文件。
5. 旧值最长能用多久写进配置和文档。连续失败要报警。
6. 由值派生的缓存放在同一个缓存项里，一起换。

示意，已编译，未运行（Java）：

<!-- stub: static final long TTL = 60_000; static long mtime() { return 0; } static Map<String, BigDecimal> parse() { return Map.of(); } -->
<!-- stub: interface Log { void warn(String m, Throwable e); void error(String m, Throwable e); } static Log log; -->

```text
class RateTable {
    private record Entry(Map<String, BigDecimal> rates, long mtime) {}
    private final ReentrantLock lock = new ReentrantLock();
    private volatile Entry entry;
    private volatile long checkedAt;
    private int failures;                            // 只在锁内读写

    Map<String, BigDecimal> get() {
        Entry e = entry;
        if (e != null && System.currentTimeMillis() - checkedAt < TTL) return e.rates();
        if (e == null) lock.lock();                  // 首次：等
        else if (!lock.tryLock()) return e.rates();  // 有旧值：不等
        try {
            if (entry != null && System.currentTimeMillis() - checkedAt < TTL) return entry.rates();
            long now = System.currentTimeMillis();
            long m = mtime();                        // 先读时间戳
            if (entry == null || m != entry.mtime()) entry = new Entry(parse(), m);
            checkedAt = now;
            failures = 0;
        }
        catch (RuntimeException ex) {
            if (entry == null) throw ex;
            checkedAt = System.currentTimeMillis();  // 等下个期限再试
            log.warn("费率刷新失败，沿用旧表", ex);
            if (++failures >= 3) log.error("费率连续刷新失败，需要告警", ex);
        }
        finally { lock.unlock(); }
        return entry.rates();
    }
}
```

和规格卡不一样的地方：

- 版本是文件时间戳，且只在期限过后才比。
- 刷新期间别的线程用旧值。规格卡要求对不上不得先用着。
- 读取出 `IOException` 时缓存成空，不向上报错。
