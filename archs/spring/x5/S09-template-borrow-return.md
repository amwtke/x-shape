# 借来用一下当场就还（JdbcTemplate.execute）

[← 返回](README.md) · [规格卡](../../../shapes/S09-scoped-resource.md) · 实例 [`Z15-01`](cases/Z15-01.md)，部分 · [`Z15-06`](cases/Z15-06.md)，部分 · [直接看「照着写」](#照着写)

## 什么时候照它写

很多地方都要「取资源、做一件事、还资源」，中间那件事各不相同，取和还完全一样。
业务例子：订单服务扣款时从池里借一个支付网关连接；同一笔操作里记对账的方法也要用它。
别用：只有一处用，写 try-with-resources 就够。资源要活到请求结束，改看[请求结束时归还](S09-request-destruction-callback.md)。

## 框架固定的流程

取连接、交给回调、还连接都写在一个方法里。回调抛 `SQLException` 时先还再翻译，`finally` 兜住其余出口。

<!-- src: spring-jdbc/src/main/java/org/springframework/jdbc/core/JdbcTemplate.java:351-367 -->
```java
Connection con = DataSourceUtils.getConnection(obtainDataSource());
try {
	// Create close-suppressing Connection proxy, also preparing returned Statements.
	Connection conToUse = createConnectionProxy(con);
	return action.doInConnection(conToUse);
}
catch (SQLException ex) {
	// Release Connection early, to avoid potential connection pool deadlock
	// in the case when the exception translator hasn't been initialized yet.
	String sql = getSql(action);
	DataSourceUtils.releaseConnection(con, getDataSource());
	con = null;
	throw translateException("ConnectionCallback", sql, ex);
}
finally {
	DataSourceUtils.releaseConnection(con, getDataSource());
}
```

「还」不一定是关。连接如果是当前事务绑着的那一个，只把引用计数减一。

<!-- src: spring-jdbc/src/main/java/org/springframework/jdbc/datasource/DataSourceUtils.java:400-408 -->
```java
if (dataSource != null) {
	ConnectionHolder conHolder = (ConnectionHolder) TransactionSynchronizationManager.getResource(dataSource);
	if (conHolder != null && connectionEquals(conHolder, con)) {
		// It's the transactional Connection: Don't close it.
		conHolder.released();
		return;
	}
}
doCloseConnection(con, dataSource);
```

## 实现者写什么

只写回调。回调拿到的是代理，在上面调 `close` 什么也不发生。

<!-- src: spring-jdbc/src/main/java/org/springframework/jdbc/core/JdbcTemplate.java:1655-1657 -->
```java
// Handle close method: suppress, not valid.
case "close" -> null;
case "isClosed" -> false;
```

返回惰性结果时情况不同：归还挂在 `Stream` 的 `onClose` 上，要调用方自己关流。

<!-- src: spring-jdbc/src/main/java/org/springframework/jdbc/core/JdbcTemplate.java:500-504 -->
```java
return new ResultSetSpliterator<>(rs, rowMapper, JdbcTemplate.this.maxRows).stream().onClose(() -> {
	JdbcUtils.closeResultSet(rs);
	JdbcUtils.closeStatement(stmt);
	DataSourceUtils.releaseConnection(con, getDataSource());
});
```

## 写错了谁来拦

编译器查回调签名。其余几处不拦，这是框架的坑：

- 流式结果不关 `Stream`，结果集和语句一直开着，不在事务里时连接也不还；没有检查。
- 绕过 `DataSourceUtils` 直接 `dataSource.getConnection()`，拿到的不是事务里那一个，没有拦截（数据源包了 `TransactionAwareDataSourceProxy` 的除外）。
- 归还失败只记 debug 日志（`DataSourceUtils.java:372-383`），调用方不知道。
- 带语句的 `execute` 在 `finally` 里顺次做参数清理、关语句、还连接，中间没有 `try`。关语句和还连接自己吞异常，参数清理（LOB 这类参数值的 `cleanup`）不吞：它一抛错，后两步跳过。`SQLException` 那条路上也先做清理，在那里抛错还会顶掉原来的数据库异常（`JdbcTemplate.java:663-669`）。

<!-- src: spring-jdbc/src/main/java/org/springframework/jdbc/core/JdbcTemplate.java:680-688 -->
```java
finally {
	if (closeResources) {
		if (psc instanceof ParameterDisposer parameterDisposer) {
			parameterDisposer.cleanupParameters();
		}
		JdbcUtils.closeStatement(ps);
		DataSourceUtils.releaseConnection(con, getDataSource());
	}
}
```

## 照着写

### 规则

1. 借和还写在同一个方法里，业务只传回调。检查：`borrow` 和 `giveBack` 只出现在模板类里。
2. 正常返回和抛异常都走 `finally` 归还。检查：回调抛异常的测试后，池里数量不变。
3. 回调拿不到关闭方法，归还后再用句柄直接抛错。检查：回调参数的类型上没有 `disconnect`。
4. 回调不许把句柄或惰性结果（`Stream`、`Future`）带出去。检查：返回这几类时抛错。
5. 归还失败记下来交给补偿，不盖掉业务异常。检查：让 `giveBack` 抛错，调用方看到的仍是原结果或原异常。
6. 用的过程中出过错的连接丢掉换新的，不放回池。检查：抛错后下一次借到的不是它。
7. 同一次操作嵌套调用时复用同一份，只有最外层归还。检查：嵌套两层只借一次。
8. 装配时检查池大小大于零；借不到要在限定时间内报错。检查：池耗尽时不会一直挂着。

### 骨架

示意，已编译，未运行（Java 21）。基本版：每次调用借一次。要做规则 7，用下面第二块。

<!-- skel -->
```java
import java.time.Duration;
import java.util.*;
import java.util.concurrent.*;
import java.util.concurrent.atomic.AtomicBoolean;
import java.util.function.*;
import java.util.stream.BaseStream;

interface GatewaySession { String charge(String orderId, long cents); }          // 回调只看得到这个
interface GatewayConnection extends GatewaySession { void disconnect(); }

final class SessionPool {
    private final Semaphore permits;
    private final Deque<GatewayConnection> idle = new ConcurrentLinkedDeque<>();
    private final Supplier<GatewayConnection> factory;
    private final Duration wait;

    SessionPool(int size, Duration wait, Supplier<GatewayConnection> factory) {
        // 规则 8：装配时检查大小
        if (size <= 0) throw new IllegalArgumentException("连接池大小必须大于 0");
        this.permits = new Semaphore(size);
        this.factory = Objects.requireNonNull(factory); this.wait = Objects.requireNonNull(wait);
    }
    GatewayConnection borrow() {
        try {
            // 规则 8：限时借
            if (!permits.tryAcquire(wait.toMillis(), TimeUnit.MILLISECONDS)) throw new IllegalStateException("借网关连接超时");
        } catch (InterruptedException e) {
            Thread.currentThread().interrupt();
            throw new IllegalStateException("等连接时被中断", e);
        }
        GatewayConnection c = idle.poll();
        if (c != null) return c;
        boolean built = false;                 // 用到时才建；建失败要退回名额，池不会越用越小
        try {
            c = Objects.requireNonNull(factory.get(), "建不出网关连接");
            built = true;
            return c;
        } finally { if (!built) permits.release(); }
    }
    void giveBack(GatewayConnection c) { idle.push(c); permits.release(); }
    void discard(GatewayConnection c) { try { c.disconnect(); } finally { permits.release(); } }
}

final class SessionTemplate {
    private final SessionPool pool;
    private final BiConsumer<String, Throwable> compensation;
    SessionTemplate(SessionPool pool, BiConsumer<String, Throwable> compensation) { this.pool = pool; this.compensation = compensation; }
    // 规则 1：借和还只在这里
    <T> T execute(Function<GatewaySession, T> work) {
        Objects.requireNonNull(work, "work");
        GatewayConnection raw = pool.borrow();
        AtomicBoolean open = new AtomicBoolean(true);
        AtomicBoolean broken = new AtomicBoolean();
        // 规则 3：回调拿到的句柄没有 disconnect，归还后失效
        GatewaySession handle = (orderId, cents) -> {
            if (!open.get()) throw new IllegalStateException("连接已归还");
            try { return raw.charge(orderId, cents); }
            // 规则 6：回调自己吞掉的错也记着
            catch (Throwable e) { broken.set(true); throw e; }
        };
        boolean healthy = false;
        try {
            T result = work.apply(handle);
            // 规则 4：不许带出句柄和惰性结果
            if (result == handle || result instanceof BaseStream || result instanceof Future
                    || result instanceof CompletionStage) {
                throw new IllegalStateException("回调不能返回连接或惰性结果");
            }
            healthy = true;
            return result;
        } finally {
            // 规则 2：任何出口都归还
            open.set(false);
            try {
                // 规则 6：出过错的丢掉，下次借时建新的
                if (healthy && !broken.get()) pool.giveBack(raw); else pool.discard(raw);
            }
            // 规则 5：归还失败记补偿，不抛
            catch (Throwable e) { compensation.accept("归还网关连接失败", e); }
        }
    }
}

final class PaymentService {
    private final SessionTemplate gateway;
    PaymentService(SessionTemplate gateway) { this.gateway = gateway; }
    String pay(String orderId, long cents) {
        if (orderId == null || orderId.isBlank() || cents <= 0) throw new IllegalArgumentException("订单号或金额不对");
        return gateway.execute(s -> s.charge(orderId, cents));
    }
}

final class Assembly {
    static PaymentService wire(Supplier<GatewayConnection> factory) {
        SessionPool pool = new SessionPool(8, Duration.ofSeconds(2), factory);
        return new PaymentService(new SessionTemplate(pool,
                (what, e) -> System.getLogger("pay").log(System.Logger.Level.ERROR, what, e)));
    }
}
```

几个方法要在同一次操作里共用一个连接时用这一版（对应框架的事务绑定连接）。

<!-- skel -->
```java
import java.util.*;
import java.util.concurrent.*;
import java.util.concurrent.atomic.AtomicBoolean;
import java.util.function.*;
import java.util.stream.BaseStream;

// close 是正常归还；discard 是丢掉、不再复用
interface GatewayConnection { String call(String command); void close(); void discard(); }

final class SharedConnection {
    private static final class Holder {
        final GatewayConnection connection;
        boolean broken;
        Holder(GatewayConnection c) { connection = c; }
    }
    private final ThreadLocal<Holder> current = new ThreadLocal<>();
    private final Supplier<GatewayConnection> open;
    private final BiConsumer<String, Throwable> compensation;

    SharedConnection(Supplier<GatewayConnection> open, BiConsumer<String, Throwable> compensation) {
        this.open = Objects.requireNonNull(open);
        this.compensation = Objects.requireNonNull(compensation);
    }
    <T> T execute(Function<UnaryOperator<String>, T> work) {
        Holder h = current.get();
        // 规则 7：已经有就复用，只有最外层归还
        boolean outermost = h == null;
        if (outermost) {
            h = new Holder(Objects.requireNonNull(open.get(), "拿不到连接"));
            current.set(h);
        }
        Holder held = h;
        GatewayConnection c = held.connection;
        AtomicBoolean live = new AtomicBoolean(true);
        // 规则 3：回调只拿到发命令的句柄，这层返回后失效
        UnaryOperator<String> send = command -> {
            if (!live.get()) throw new IllegalStateException("连接已归还");
            try { return c.call(command); }
            catch (Throwable e) { held.broken = true; throw e; }
        };
        boolean ok = false;
        try {
            T result = work.apply(send);
            // 规则 4：不许带出句柄和惰性结果
            if (result == send || result instanceof BaseStream || result instanceof Future
                    || result instanceof CompletionStage) {
                throw new IllegalStateException("回调不能返回连接或惰性结果");
            }
            ok = true;
            return result;
        } finally {
            // 规则 2：任何出口都走这里
            live.set(false);
            if (!ok) held.broken = true;       // 内层出错即使被外层吞掉，这份连接也算坏了
            if (outermost) {
                current.remove();
                // 规则 6：坏的丢掉
                try { if (held.broken) c.discard(); else c.close(); }
                // 规则 5：归还失败记补偿，不抛
                catch (Throwable e) { compensation.accept("归还连接失败 broken=" + held.broken, e); }
            }
        }
    }
}

record AuditLog(SharedConnection gateway) {
    void record(String orderId) { gateway.execute(send -> send.apply("audit " + orderId)); }
}

final class RefundService {
    private final SharedConnection gateway;
    private final AuditLog audit;
    RefundService(SharedConnection gateway, AuditLog audit) { this.gateway = gateway; this.audit = audit; }
    String refund(String orderId) {
        Objects.requireNonNull(orderId, "orderId");
        return gateway.execute(send -> {
            String result = send.apply("refund " + orderId);
            audit.record(orderId);             // 内层复用同一个连接
            return result;
        });
    }
}

final class Assembly {
    static RefundService wire(Supplier<GatewayConnection> open) {
        SharedConnection shared = new SharedConnection(open,
                (what, e) -> System.getLogger("refund").log(System.Logger.Level.ERROR, what, e));
        return new RefundService(shared, new AuditLog(shared));
    }
}
```

### 边界情况

- 空输入或 null：订单号、金额在借连接之前检查；回调为 null 直接抛错。
- 重复或重入：第一块嵌套调用会再借一个，池小时可能互相等到超时；要嵌套就用第二块。
- 并发：池用阻塞队列；第二块按线程隔离，回调里开的新线程拿不到这份连接。
- 失败或超时后结果不明：扣款抛超时不代表没扣。骨架只丢连接、把异常抛出；业务里要按订单号查结果，不能直接重扣。
- 数量或时间上限：借连接限时。建连接和调用本身的超时骨架没有处理，要设在连接上。第二块不带池，上限和超时由 `open` 背后的池管。
- 长时间运行：建连接失败会退回名额，下次再建。空闲连接被对端断掉时，第一次调用失败后丢弃；骨架没有借出前探活，停机时也没有关空闲连接。

### 和规格卡不一样的地方

- 规格卡要求成功时显式 `transfer`。这里资源不交出去，永远归还，所以没有这一步。听规格卡：一旦要交出去，改用[请求结束时归还](S09-request-destruction-callback.md)里的 `keep`。
- 框架归还失败只记 debug 日志。听规格卡：记到补偿处。
- 事务里复用连接是框架的做法，这里照本页：规格卡没讲复用，第二块按 `doGetConnection` 的思路补上。
