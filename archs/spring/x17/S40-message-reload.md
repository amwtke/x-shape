# 过了期限才比时间戳，一人刷新别人用旧的（ReloadableResourceBundleMessageSource）

[← 返回](README.md) · [规格卡](../../../shapes/S40-validate-on-use.md) · 实例 [`Z04-22`](cases/Z04-22.md)，部分 · [直接看「照着写」](#照着写)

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

### 规则

1. 缓存项记三样：值、源头版本、上次检查时刻。检查：版本没变时不重新解析。
2. 启动时先加载成功一次。检查：坏文件启动直接失败。
3. 新内容解析成功才替换，失败保留旧值并告警。检查：写坏文件后仍返回旧值。
4. 有旧值时抢不到刷新锁就用旧值。检查：刷新卡住时，别的请求不阻塞。
5. 拿锁后再看一次期限。检查：并发过期只读一次文件。
6. 先读版本，再读内容；版本用“不相等”比。检查：回滚成旧文件能生效。
7. 旧值最长用多久写进配置，超过就报错。检查：一直刷新失败，到点后不再返回旧值。
8. 由值派生的缓存放在同一个缓存项里一起换。（不在骨架里）

### 骨架

示意，已编译，未运行（Java 21）。

<!-- skel -->
```java
import java.math.BigDecimal;
import java.time.Duration;
import java.util.*;
import java.util.concurrent.locks.*;

interface RateSource {
    long version() throws Exception;                    // 如文件修改时间
    Map<String, BigDecimal> load() throws Exception;    // 解析不了就抛
}

final class RateTable {
    // 规则 1
    private record Entry(Map<String, BigDecimal> rates, long version, long checkedAt, long confirmedAt) {}
    private final RateSource source;
    private final long ttl, maxStale;
    private final Lock lock = new ReentrantLock();
    private volatile Entry entry;

    RateTable(RateSource source, Duration ttl, Duration maxStale) {
        if (ttl.compareTo(maxStale) > 0) throw new IllegalArgumentException("期限大于最长旧值时间");
        this.source = source;
        this.ttl = ttl.toNanos();
        this.maxStale = maxStale.toNanos();
        try {                                           // 规则 2
            long v = source.version();
            Map<String, BigDecimal> rates = Map.copyOf(source.load());
            long now = System.nanoTime();
            entry = new Entry(rates, v, now, now);
        } catch (Exception ex) {
            throw new IllegalStateException("费率首次加载失败", ex);
        }
    }

    Map<String, BigDecimal> get() {
        Entry e = entry;
        if (System.nanoTime() - e.checkedAt() >= ttl && lock.tryLock()) {   // 规则 4
            try {
                if (System.nanoTime() - entry.checkedAt() >= ttl) refresh();   // 规则 5
            } finally {
                lock.unlock();
            }
        }
        e = entry;
        // 规则 7
        if (System.nanoTime() - e.confirmedAt() > maxStale) throw new IllegalStateException("费率太久没刷新成功");
        return e.rates();
    }

    private void refresh() {
        Entry old = entry;
        long started = System.nanoTime();
        try {
            long v = source.version();                  // 规则 6：先版本后内容
            Map<String, BigDecimal> rates =
                    v != old.version() ? Map.copyOf(source.load()) : old.rates();
            entry = new Entry(rates, v, started, started);
        } catch (Exception ex) {                        // 规则 3：沿用旧表，下个期限再试
            entry = new Entry(old.rates(), old.version(), started, old.confirmedAt());
            System.getLogger("rate").log(System.Logger.Level.WARNING, "费率刷新失败", ex);
        }
    }
}

/** 装配和调用方。 */
final class CheckoutPage {
    private final RateTable table;
    CheckoutPage(RateSource source) {
        table = new RateTable(source, Duration.ofMinutes(1), Duration.ofMinutes(30));
    }
    BigDecimal estimatedFee(String region, BigDecimal amount) {
        BigDecimal rate = table.get().get(region);
        if (rate == null) throw new IllegalArgumentException("没有这个地区的费率：" + region);
        return amount.multiply(rate);                   // 只用于展示，扣款另查
    }
}
```

### 边界情况

- 空输入或 null：解析结果含 null 会在 `Map.copyOf` 处抛，按刷新失败处理。
- 重复或重入：`load` 里不要调 `get`。
- 并发：只有一个线程刷新，其他人用旧表。
- 失败或超时：刷新失败沿用旧表；超过 30 分钟没成功就报错。`load` 要自带超时。
- 数量或时间上限：一张表；正常最多旧一个期限加一次刷新时间。
- 长时间运行：很久没人访问后，第一个请求刷新；别的并发请求若已超过最长时间会报错。
- 连续失败只记 warn，告警规则要在业务里配。
- 多实例：各自检查，短时间内新旧可能不同。

### 和规格卡不一样的地方

- 只在期限过后才比版本，刷新期间别人用旧值。规格卡要求对不上不得先用着。允许旧几秒的展示数据听本页，其他听规格卡。
- 框架读文件出 `IOException` 时缓存成空。听本页骨架，保留旧值。
- 本页的“期限”是多久比一次版本，比对一致就续上。规格卡的期限是最多能信多久，比对一致不续期（R2）。本页没有后一种；版本可能漏变的，听规格卡另加。
- 骨架首次加载把时刻记在读完之后，也没要求 `version()` 自带超时。听规格卡：时刻在读之前记（R2），版本来源带超时（硬规则 7）。
