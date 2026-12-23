# 按当前上下文的键选目标库（AbstractRoutingDataSource）

[← 返回](README.md) · [规格卡](../../../shapes/S02-registry-match-table.md) · 实例 `Z15-27`，贴合 · [直接看「照着写」](#照着写)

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

### 规则

1. 键是 null 或查不到都抛错，不进默认目标。检查：不设键就取目标，期望异常。
2. 键用枚举；启动时核对每个枚举值都有目标。检查：少配一个，启动失败。
3. 上下文里的键只在一个方法里设和还原，`finally` 里还原成进来之前的值。检查：内层抛错后外层的键还在。
4. 键在开事务（取连接）之前设好，事务里不换键。检查：已在事务中时换成另一个键会抛错。
5. 换线程执行要带着键过去重新设。检查：异步任务里不读提交线程的上下文。
6. 键就在请求参数里时直接传参查表，不放进线程变量。（不在骨架里）
7. 目标表启动后只读。检查：传进来的 Map 复制一份。

键用什么类型：区域、库分片这类由部署决定的用枚举。租户号这类运行中会增加的用字符串，启动时按配置里的租户清单核对。用事务框架时，规则 4 的「在事务里」换成问框架。

### 骨架

示意，已编译，未运行（Java 21）。

<!-- skel -->
```java
import java.util.*;
import java.util.concurrent.*;
import java.util.function.*;

enum Region { CN, EU }

interface Ledger {
    void book(String orderId, long amountFen);
    void markForReconcile(String orderId);
}

final class RegionContext {
    private final ThreadLocal<Region> current = new ThreadLocal<>();
    private final ThreadLocal<Boolean> inTx = ThreadLocal.withInitial(() -> false);

    Region get() { return current.get(); }

    // 规则 3：设和还原只在这里
    <R> R in(Region region, Supplier<R> work) {
        Objects.requireNonNull(region, "region");
        Region outer = current.get();
        // 规则 4：事务里不许换键
        if (inTx.get() && outer != region) throw new IllegalStateException("事务中换区域 " + outer + "->" + region);
        current.set(region);
        try { return work.get(); }
        finally { if (outer == null) current.remove(); else current.set(outer); }
    }

    void transaction(Runnable work) {
        boolean outer = inTx.get();
        inTx.set(true);
        try { work.run(); }              // 这里换成真的开事务、提交、回滚
        finally { inTx.set(outer); }
    }

    // 规则 5：提交时把键取出来带过去，在执行线程里重新设
    Runnable carry(Runnable task) {
        Region captured = Objects.requireNonNull(current.get(), "没有设置区域");
        return () -> in(captured, () -> { task.run(); return null; });
    }
}

final class Router<T> {
    private final Map<Region, T> table;
    private final Supplier<Region> currentKey;

    Router(Map<Region, T> targets, Supplier<Region> currentKey) {
        // 规则 2：每个枚举值都要有目标
        for (Region r : Region.values())
            if (targets.get(r) == null) throw new IllegalStateException("缺目标 " + r);
        this.table = Map.copyOf(targets);          // 规则 7：复制后只读
        this.currentKey = currentKey;
    }

    T target() {
        Region key = currentKey.get();
        // 规则 1：没设键就报错，没有默认目标
        if (key == null) throw new IllegalStateException("没有设置区域");
        return table.get(key);
    }
}

record Order(String id, long amountFen) {}
record Login(String userId, Region region) {}   // 区域是登录身份带的，不是下单参数

final class BookingService {
    private final RegionContext context;
    private final Router<Ledger> ledgers;
    private final Executor audit;
    BookingService(RegionContext context, Router<Ledger> ledgers, Executor audit) {
        this.context = context;
        this.ledgers = ledgers;
        this.audit = audit;
    }

    // 业务代码拿不到也不用传区域
    void book(Order order) {
        Ledger ledger = ledgers.target();
        context.transaction(() -> ledger.book(order.id(), order.amountFen()));
        audit.execute(context.carry(() -> ledgers.target().markForReconcile(order.id())));
    }
}

final class BookingEntry {                                 // 请求入口，全系统只在这类地方设键
    private final RegionContext context;
    private final BookingService service;
    BookingEntry(RegionContext context, BookingService service) { this.context = context; this.service = service; }

    void handle(Login login, Order order) {
        context.in(login.region(), () -> {                 // 规则 4：先设键，再进开事务的代码
            service.book(order);
            return null;
        });
    }
}

final class Wiring {
    static BookingEntry booking(Ledger cn, Ledger eu, Executor audit) {
        RegionContext context = new RegionContext();
        Router<Ledger> router = new Router<>(Map.of(Region.CN, cn, Region.EU, eu), context::get);
        return new BookingEntry(context, new BookingService(context, router, audit));
    }
}
```

### 边界情况

- 空输入或 null：登录身份的区域为 null 在 `in` 里抛；没设键取目标抛。
- 重复或重入：嵌套 `in` 不在事务里可以换键，出来后还原。
- 并发：键按线程隔开；目标表只读。
- 失败或结果不明：`work` 抛错时键照样还原。记账超时后是否已记不明，业务里要按订单号去重。记账成功后异步那步提交被拒或执行失败，账已经记了、标记没打，骨架没有处理。
- 数量或时间上限：骨架没有处理目标的连接上限，在目标自己的连接池里设。
- 长时间运行：线程池复用线程，靠 `finally` 里 `remove` 防串租户。运行中增减目标要整张表一次替换，骨架没有处理。
- 需求明说「没指定就用默认那个」时（这是规则 1 的例外），按固定次序找默认（先指名、再配置、再唯一的那个）：这种写法里默认值要对任何键都正确才开；找不出唯一一个就报错，不要取第一个。

### 和规格卡不一样的地方

- 没有「实现者自带匹配表来登记」，整张表由配置一次给出。这里照本页：目标是部署配置，不是代码模块。
- 框架重复键静默覆盖。业务代码听规格卡：重复拒绝（骨架用 `Map.of`，重复键启动时抛）。
- 框架缺省静默兜底。业务代码听规格卡：未命中显式处理（规则 1）。
