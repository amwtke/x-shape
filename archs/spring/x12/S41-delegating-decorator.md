# 写个同接口的类，只改几个方法（DelegatingDataSource）

[← 返回](README.md) · [规格卡](../../../shapes/S41-wrapper-stack.md) · 实例 `Z15-09`，贴合 · [直接看「照着写」](#照着写)

## 什么时候照它写

接口有好几个方法，想在不改调用方、不改原实现的前提下，只给其中几个加东西。
例子：支付渠道客户端有扣款、批量扣款、退款、查单，要给扣款加限流、给扣款和退款打点。
别什么时候用：接口只有一个操作、层要按清单装配（用 [过滤器链](S41-web-filter-chain.md)）；只要「过不过」（用 S22）。

## 框架固定的流程

基类持有同接口的目标，取连接等方法原样转给它（`unwrap`、`getParentLogger` 除外）。作为 bean 启动时缺目标会报错：

<!-- src: spring-jdbc/src/main/java/org/springframework/jdbc/datasource/DelegatingDataSource.java:79-105 -->
```java
	@Override
	public void afterPropertiesSet() {
		if (getTargetDataSource() == null) {
			throw new IllegalArgumentException("Property 'targetDataSource' is required");
		}
	}


	@Override
	public Connection getConnection() throws SQLException {
		return obtainTargetDataSource().getConnection();
	}

	@Override
	public Connection getConnection(String username, String password) throws SQLException {
		return obtainTargetDataSource().getConnection(username, password);
	}

	@Override
	public ConnectionBuilder createConnectionBuilder() throws SQLException {
		return obtainTargetDataSource().createConnectionBuilder();
	}

	@Override
	public ShardingKeyBuilder createShardingKeyBuilder() throws SQLException {
		return obtainTargetDataSource().createShardingKeyBuilder();
	}
```

有的代码要知道套了几层。事务同步顺着层往里数，层数越多数值越小：

<!-- src: spring-jdbc/src/main/java/org/springframework/jdbc/datasource/DataSourceUtils.java:474-482 -->
```java
	private static int getConnectionSynchronizationOrder(DataSource dataSource) {
		int order = CONNECTION_SYNCHRONIZATION_ORDER;
		DataSource currDs = dataSource;
		while (currDs instanceof DelegatingDataSource delegatingDataSource) {
			order--;
			currDs = delegatingDataSource.getTargetDataSource();
		}
		return order;
	}
```

## 实现者写什么

继承基类，只覆盖关心的方法。这一层给取到的连接设只读和隔离级别：

<!-- src: spring-jdbc/src/main/java/org/springframework/jdbc/datasource/IsolationLevelDataSourceAdapter.java:125-137 -->
```java
	@Override
	protected Connection doGetConnection(@Nullable String username, @Nullable String password) throws SQLException {
		Connection con = super.doGetConnection(username, password);
		Boolean readOnlyToUse = getCurrentReadOnlyFlag();
		if (readOnlyToUse != null) {
			con.setReadOnly(readOnlyToUse);
		}
		Integer isolationLevelToUse = getCurrentIsolationLevel();
		if (isolationLevelToUse != null) {
			con.setTransactionIsolation(isolationLevelToUse);
		}
		return con;
	}
```

它覆盖的是父层两个 `getConnection` 都会走到的 `doGetConnection`，这两条路都生效；`createConnectionBuilder()` 那条路不经过它。

## 写错了谁来拦

编译器查方法签名；缺目标在启动时抛错。下面这些没人拦：

- 同一件事有两个入口，只改了一个。父层 `UserCredentialsDataSourceAdapter` 只在无参入口里设 `catalog`、`schema`，带账号密码的入口不设：

<!-- src: spring-jdbc/src/main/java/org/springframework/jdbc/datasource/UserCredentialsDataSourceAdapter.java:142-165 -->
```java
	@Override
	public Connection getConnection() throws SQLException {
		JdbcUserCredentials threadCredentials = this.threadBoundCredentials.get();
		Connection con = (threadCredentials != null ?
				doGetConnection(threadCredentials.username, threadCredentials.password) :
				doGetConnection(this.username, this.password));

		if (this.catalog != null) {
			con.setCatalog(this.catalog);
		}
		if (this.schema != null) {
			con.setSchema(this.schema);
		}
		return con;
	}

	/**
	 * Simply delegates to {@link #doGetConnection(String, String)},
	 * keeping the given user credentials as-is.
	 */
	@Override
	public Connection getConnection(String username, String password) throws SQLException {
		return doGetConnection(username, password);
	}
```

- 基类对 `createConnectionBuilder()` 是直接转给目标。用它建连接会绕过只覆盖了 `getConnection` 的层：上面的账号切换、隔离级别两层和事务感知代理都没覆盖它（读源码得出，没有运行）。
- 层的先后靠装配的人嵌套，没有检查。
- 按类型认层会被别的层挡住。事务管理器只认最外面那一层是不是事务感知代理（`DataSourceTransactionManager.setDataSource` 里的 `instanceof`）。

## 照着写

### 规则

1. 每层继承同一个转发基类，只覆盖要拦的方法。检查：层类不直接实现接口。
2. 同一件事的多个入口要收到一处：基类让批量入口走本层的单笔入口。检查：限流层对批量扣款同样生效。
3. 层的顺序只在装配处写一次。检查：其他地方搜不到层的构造调用。
4. 装配时查缺最里层、装配函数返回 null 或没套住上一层、重名、层数上限。检查：各构造一次，启动失败。
5. 要找里面某一层的能力，用 `unwrap` 一层层找，不只对最外层做 `instanceof`。检查：外面再套一层仍找得到。
6. 拦下时返回接口约定的结果类型，写明原因。检查：被限流返回 `REJECTED`，不抛异常、不返回 null。
7. 层里的共享状态要并发安全，占用的名额在 `finally` 归还。检查：扣款抛错后名额数不变。

### 骨架

示意，已编译，未运行（Java 21）。

<!-- skel -->
```java
import java.util.*;
import java.util.concurrent.Semaphore;
import java.util.concurrent.atomic.LongAdder;
import java.util.function.UnaryOperator;

record Charge(String orderId, long cents) {
    Charge {
        Objects.requireNonNull(orderId, "orderId");
        if (cents <= 0) throw new IllegalArgumentException("金额必须大于 0");
    }
}
enum Status { OK, REJECTED, DECLINED, UNKNOWN }
record Receipt(String orderId, Status status, String reason) {}

interface PayGateway {
    Receipt charge(Charge charge);
    List<Receipt> chargeAll(List<Charge> charges);
    Receipt query(String orderId);
}

// 规则 1：转发基类实现全部方法，层只覆盖要拦的
abstract class ForwardingGateway implements PayGateway {
    protected final PayGateway next;
    ForwardingGateway(PayGateway next) { this.next = Objects.requireNonNull(next, "next"); }

    @Override public Receipt charge(Charge charge) { return next.charge(charge); }
    // 规则 2：批量走本层的单笔入口，不直接转给下一层
    @Override public List<Receipt> chargeAll(List<Charge> charges) {
        // 先整体拒绝 null 元素，免得扣到一半才抛
        return List.copyOf(charges).stream().map(this::chargeOne).toList();
    }
    // 一笔抛错不能丢掉前面已扣成功的回执
    private Receipt chargeOne(Charge charge) {
        try {
            return Objects.requireNonNull(charge(charge), "层返回了 null");
        } catch (RuntimeException e) {
            return new Receipt(charge.orderId(), Status.UNKNOWN, e.toString());
        }
    }
    @Override public Receipt query(String orderId) { return next.query(orderId); }

    // 规则 5：顺着层往里找
    static <T> Optional<T> unwrap(PayGateway gateway, Class<T> type) {
        while (gateway != null) {
            if (type.isInstance(gateway)) return Optional.of(type.cast(gateway));
            gateway = gateway instanceof ForwardingGateway f ? f.next : null;
        }
        return Optional.empty();
    }
}

final class LimitedGateway extends ForwardingGateway {
    // 规则 7：并发安全的共享状态
    private final Semaphore permits;
    LimitedGateway(PayGateway next, int max) { super(next); permits = new Semaphore(max); }

    @Override public Receipt charge(Charge charge) {
        // 规则 6：拦下时返回约定的结果
        if (!permits.tryAcquire()) return new Receipt(charge.orderId(), Status.REJECTED, "限流");
        // 规则 7：名额在 finally 归还
        try { return next.charge(charge); }
        finally { permits.release(); }
    }
}

final class MeteredGateway extends ForwardingGateway {
    final LongAdder calls = new LongAdder();
    MeteredGateway(PayGateway next) { super(next); }

    @Override public Receipt charge(Charge charge) {
        calls.increment();
        return next.charge(charge);
    }
}

record Layer(String name, UnaryOperator<PayGateway> wrap) {}

final class GatewayStack {
    static final int MAX_DEPTH = 5;

    // 规则 4：装配时查
    static PayGateway build(PayGateway base, List<Layer> innerFirst) {
        PayGateway gateway = Objects.requireNonNull(base, "缺最里层");
        if (innerFirst.size() > MAX_DEPTH
                || innerFirst.stream().map(Layer::name).distinct().count() != innerFirst.size())
            throw new IllegalStateException("层重名或超过 " + MAX_DEPTH);
        for (Layer layer : innerFirst) {
            PayGateway wrapped = layer.wrap().apply(gateway);
            // 规则 1、4：必须是转发基类的层，且套住了上一层（null 也在这里挡下）
            if (!(wrapped instanceof ForwardingGateway f && f.next == gateway))
                throw new IllegalStateException(layer.name() + " 没有套住上一层");
            gateway = wrapped;
        }
        return gateway;
    }
}

final class CheckoutService {
    private final PayGateway gateway;

    CheckoutService(PayGateway channel) {
        // 规则 3：顺序只写在这里，先写的在里面
        this.gateway = GatewayStack.build(channel, List.of(
                new Layer("limit", next -> new LimitedGateway(next, 200)),
                new Layer("metric", MeteredGateway::new)));
    }

    Receipt pay(String orderId, long cents) {
        // 规则 6：层返回 null 当场报错
        return Objects.requireNonNull(gateway.charge(new Charge(orderId, cents)), "层返回了 null");
    }

    long chargeCount() {
        // 规则 5：用 unwrap，外面再套层也找得到
        return ForwardingGateway.unwrap(gateway, MeteredGateway.class).map(m -> m.calls.sum()).orElse(0L);
    }
}
```

### 边界情况

- 空输入或 null：订单号 null、金额不为正、缺最里层都抛错；批量清单为 null 抛空指针。`query` 的订单号没查。
- 重复或重入：层不做幂等。同一订单扣两次，业务里要靠订单号做幂等键。某层调两次 `next.charge` 就会扣两次，编译器和骨架都不拦；一层只许调一次。
- 某层不调下一步：这是拦下，必须返回 `REJECTED` 这类结果。返回假的 `OK` 骨架查不出。
- 并发：层链装配后不变；限流用 `Semaphore`，计数用 `LongAdder`。
- 失败或超时：单笔扣款的异常原样抛给调用方。批量里某一笔抛错记成 `UNKNOWN`，接着扣下一笔。超时结果不明，单笔要由最里层返回 `UNKNOWN`，骨架没有处理这一步。
- 层里拿到结果之后自己又抛错（比如打点失败）：钱可能已经扣了。层的后置动作要自己接住异常。
- 数量上限：层数 5，同时扣款 200，都是示例值。批量长度没有上限。
- 长时间运行：批量是逐笔顺序调，量大时要分批；渠道有真正的批量接口时，这样写会用不上它，要在每层单独覆盖 `chargeAll`。层要关闭资源的话，骨架没有处理，按由外到内的顺序关。

### 和规格卡不一样的地方

- 规格卡要下层变化上报、按相反顺序拆除，骨架没写（这里的层不持有资源）。层持有资源时听规格卡。
- Spring 的层序靠手工嵌套，不查层数和重名。听规格卡：装配时查。
- 基类让批量入口走本层单笔入口，规格卡只要求没拦的方法原样转发。这里照本页：同一件事的两个入口不能一个拦、一个漏。
- 规格卡要求不往里传的层在登记时声明次数（R10）。限流层超了就拒、不传，`Layer` 只登记名字和装配函数。听规格卡：登记项加上最少、最多次数，限流层写 0 到 1。
