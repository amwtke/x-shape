# 按当前上下文的键选目标库（AbstractRoutingDataSource）

[← 返回](README.md) · [规格卡](../../../shapes/S02-registry-match-table.md) · 实例 `Z15-27`，贴合

查不到键要直接报错的写法见 [键重复、查不到都报错](S02-sub-protocol-handler.md)；缺省照那一页，默认库对任何键都正确时才开兜底。

## 什么时候照它写

事先有一张「键 → 处理方」的表，每次调用从上下文里取键查表。
业务例子：订单系统按租户号连不同的库，支付按清算区域连不同的账务库。
什么时候别用：键就在请求参数里时直接传参查表，不要藏进线程变量。

## 框架固定的流程

启动时把配置复制成一张解析好的表。之后改原配置，不重新调 `initialize()` 就不生效。

<!-- src: spring-jdbc/src/main/java/org/springframework/jdbc/datasource/lookup/AbstractRoutingDataSource.java:123-136 -->
```java
	public void initialize() {
		if (this.targetDataSources == null) {
			throw new IllegalArgumentException("Property 'targetDataSources' is required");
		}
		this.resolvedDataSources = CollectionUtils.newHashMap(this.targetDataSources.size());
		this.targetDataSources.forEach((key, value) -> {
			Object lookupKey = resolveSpecifiedLookupKey(key);
			DataSource dataSource = resolveSpecifiedDataSource(value);
			this.resolvedDataSources.put(lookupKey, dataSource);
		});
		if (this.defaultTargetDataSource != null) {
			this.resolvedDefaultDataSource = resolveSpecifiedDataSource(this.defaultTargetDataSource);
		}
	}
```

每次取连接：要键、查表、按规则兜底，都没有就抛错。

<!-- src: spring-jdbc/src/main/java/org/springframework/jdbc/datasource/lookup/AbstractRoutingDataSource.java:239-250 -->
```java
	protected DataSource determineTargetDataSource() {
		Assert.notNull(this.resolvedDataSources, "DataSource router not initialized");
		Object lookupKey = determineCurrentLookupKey();
		DataSource dataSource = this.resolvedDataSources.get(lookupKey);
		if (dataSource == null && (this.lenientFallback || lookupKey == null)) {
			dataSource = this.resolvedDefaultDataSource;
		}
		if (dataSource == null) {
			throw new IllegalStateException("Cannot determine target DataSource for lookup key [" + lookupKey + "]");
		}
		return dataSource;
	}
```

注意兜底开关缺省是开的。

<!-- src: spring-jdbc/src/main/java/org/springframework/jdbc/datasource/lookup/AbstractRoutingDataSource.java:41-41 -->
```java
	private boolean lenientFallback = true;
```

## 实现者写什么

自带实现：键是当前事务的隔离级别。

<!-- src: spring-jdbc/src/main/java/org/springframework/jdbc/datasource/lookup/IsolationLevelDataSourceRouter.java:125-128 -->
```java
	@Override
	protected @Nullable Object determineCurrentLookupKey() {
		return TransactionSynchronizationManager.getCurrentTransactionIsolationLevel();
	}
```

它还覆盖了配置键的翻译，把名字转成数字，写错在启动时拦下。

<!-- src: spring-jdbc/src/main/java/org/springframework/jdbc/datasource/lookup/IsolationLevelDataSourceRouter.java:113-122 -->
```java
		else if (lookupKey instanceof String constantName) {
			Assert.hasText(constantName, "'lookupKey' must not be null or blank");
			Integer isolationLevel = constants.get(constantName);
			Assert.notNull(isolationLevel, "Only isolation constants allowed");
			return isolationLevel;
		}
		else {
			throw new IllegalArgumentException(
					"Invalid lookup key - needs to be isolation level Integer or isolation level name String: " + lookupKey);
		}
```

## 写错了谁来拦

- 没配 `targetDataSources`、值的类型不对：启动时抛错。
- 查不到且不许兜底：抛 `IllegalStateException`。
- 键写错或类型不对（配置用字符串、代码给枚举）：配了默认库时，缺省**静默走默认库**。
- 键是 null：不管开关怎样，只要配了默认库就走默认库。
- 两个配置键翻译后相同：后者覆盖前者，不报错。
- 用本地事务管理器时在事务里换键：连接在事务开始时就拿好了，换了没用。

<!-- src: spring-jdbc/src/main/java/org/springframework/jdbc/datasource/DataSourceTransactionManager.java:255-259 -->
```java

		try {
			if (!txObject.hasConnectionHolder() ||
					txObject.getConnectionHolder().isSynchronizedWithTransaction()) {
				Connection newCon = obtainDataSource().getConnection();
```

另外是推断：本地事务管理器先执行 `doBegin` 拿连接，之后才记下隔离级别。所以上面的自带实现配它时，拿连接那一刻键可能还是 null。用前要实测。

## 照着写

1. 设 `lenientFallback=false`。写错的键要报错，不能进默认库。
2. null 键仍会进默认库。多租户场景不要配默认库，让它报错。
3. 配置的键和返回的键用同一个类型（最好是枚举）。启动时检查每个枚举值都有目标。
4. 键在开事务之前设好；事务中不换键。
5. 线程变量在 `finally` 里还原成进来之前的值（没有就清掉），换线程执行时要重新设。

示意，已编译，未运行（Java）：

```text
enum Region { CN, EU }

final class Router<T> {
    private final Map<Region, T> table;
    private final Supplier<Region> currentKey;

    Router(Map<Region, T> targets, Supplier<Region> currentKey) {
        for (Region r : Region.values())
            if (!targets.containsKey(r)) throw new IllegalStateException("缺目标 " + r);
        this.table = Map.copyOf(targets);
        this.currentKey = currentKey;
    }
    T target() {
        Region key = currentKey.get();
        if (key == null) throw new IllegalStateException("没有设置区域");
        return table.get(key);
    }
    static <R> R inRegion(ThreadLocal<Region> ctx, Region r, Supplier<R> work) {
        Region outer = ctx.get();
        ctx.set(r);
        try { return work.get(); }
        finally { if (outer == null) ctx.remove(); else ctx.set(outer); }
    }
}
```

和规格卡不一样的地方：

- 没有「实现者自带匹配表来登记」，整张表由配置一次给出。
- 重复键不拒绝，未命中缺省静默兜底。两条都比规格卡松。
