# 出错后挨个问谁能翻译（SQLExceptionTranslator）

[← 返回](README.md) · [规格卡](../../../shapes/S04-claim-chain.md) · 实例 [`Z15-11`](cases/Z15-11.md)，贴合 · [直接看「照着写」](#照着写)

## 什么时候照它写

下游给的错误五花八门，要翻成一套自己的异常；通用规则之外，还允许个别情况插队覆盖。
业务例子：各支付渠道的错误码翻成「可重试、被拒、结果不明」几类。
什么时候别用：只有一家下游、几个错误码时，直接写一个 `switch`。

## 框架固定的流程

先问自定义的，再问本类，再问后备；返回 null 表示不认。

<!-- src: spring-jdbc/src/main/java/org/springframework/jdbc/support/AbstractFallbackSQLExceptionTranslator.java:78-104 -->
```java
	@Override
	public @Nullable DataAccessException translate(String task, @Nullable String sql, SQLException ex) {
		Assert.notNull(ex, "Cannot translate a null SQLException");

		SQLExceptionTranslator custom = getCustomTranslator();
		if (custom != null) {
			DataAccessException dae = custom.translate(task, sql, ex);
			if (dae != null) {
				// Custom exception match found.
				return dae;
			}
		}

		DataAccessException dae = doTranslate(task, sql, ex);
		if (dae != null) {
			// Specific exception match found.
			return dae;
		}

		// Looking for a fallback...
		SQLExceptionTranslator fallback = getFallbackTranslator();
		if (fallback != null) {
			return fallback.translate(task, sql, ex);
		}

		return null;
	}
```

调用方负责最后的兜底，原始异常作为原因带上。

<!-- src: spring-jdbc/src/main/java/org/springframework/jdbc/core/JdbcTemplate.java:1538-1541 -->
```java
	protected DataAccessException translateException(String task, @Nullable String sql, SQLException ex) {
		DataAccessException dae = getExceptionTranslator().translate(task, sql, ex);
		return (dae != null ? dae : new UncategorizedSQLException(task, sql, ex));
	}
```

后备在构造时接好：按异常子类认不出来，再按 SQLState 认。

<!-- src: spring-jdbc/src/main/java/org/springframework/jdbc/support/SQLExceptionSubclassTranslator.java:59-61 -->
```java
	public SQLExceptionSubclassTranslator() {
		setFallbackTranslator(new SQLStateSQLExceptionTranslator());
	}
```

没显式设置翻译器时，链头用哪个看类路径根上有没有自定义错误码文件。

<!-- src: spring-jdbc/src/main/java/org/springframework/jdbc/support/JdbcAccessor.java:111-116 -->
```java
				if (SQLErrorCodeSQLExceptionTranslator.hasUserProvidedErrorCodesFile()) {
					exceptionTranslator = new SQLErrorCodeSQLExceptionTranslator(obtainDataSource());
				}
				else {
					exceptionTranslator = new SQLExceptionSubclassTranslator();
				}
```

## 实现者写什么

只写自己认得的，认不出返回 null。下面是按 SQLState 认的那一级的收尾。

<!-- src: spring-jdbc/src/main/java/org/springframework/jdbc/support/SQLStateSQLExceptionTranslator.java:155-162 -->
```java
		// For MySQL: exception class name indicating a timeout?
		// (since MySQL doesn't throw the JDBC 4 SQLTimeoutException)
		if (sqlEx.getClass().getName().contains("Timeout")) {
			return new QueryTimeoutException(buildMessage(task, sql, sqlEx), ex);
		}

		// Couldn't resolve anything proper - resort to UncategorizedSQLException.
		return null;
```

## 写错了谁来拦

编译器只查 `doTranslate` 要实现。下面这些没人拦：

- 自定义翻译器认得太宽：本类和后备永远轮不到。
- 翻译器自己抛异常：直接冲出去，原始的 `SQLException` 可能丢掉（`translate` 和 `translateException` 里都没有 try）。
- `translate` 可能返回 null。绕过模板直接调用它的代码要自己兜底。
- 类路径上多放一个错误码文件，链头就换了，只有 debug 级日志（见上面第四段）。
- 最后一级靠类名里有没有 `Timeout` 判超时，是权宜做法。

## 照着写

### 规则

1. 顺序固定：商户特例、渠道专用、通用；只在装配处写一次。检查：链是不可变列表。
2. 认不出就回答「不是我的」，不抛异常、不返回笼统的结果。检查：返回类型能区分。
3. 链尾有兜底，调用方永远拿到一个异常对象，不会是 null。检查：空链也能得到结果。
4. 原始异常作原因带上，消息里有订单号。检查：`getCause()` 是原异常。
5. 翻译器只分类，不重试、不改库、不调外部。检查：翻译器没有依赖任何存储或客户端。
6. 翻译器自己出错，不能盖掉原始错误。检查：有测试。
7. 超时和断连归「结果不明」，不归「失败」。检查：通用翻译器里有这一类，调用方对它只查询不重扣。
8. 结果带认领者名字；落到兜底要计数。检查：异常里有 `claimedBy`。

### 骨架

示意，已编译，未运行（Java 21）。

<!-- skel -->
```java
import java.util.*;
import java.util.concurrent.atomic.LongAdder;

enum Category { RETRYABLE, DECLINED, OUTCOME_UNKNOWN, UNCATEGORIZED }

final class ChannelException extends Exception {
    final String code;
    ChannelException(String code, String message) { super(message); this.code = code; }
}

final class PaymentException extends RuntimeException {
    final Category category;
    final String claimedBy;
    PaymentException(Category category, String claimedBy, String orderNo, Throwable cause) {
        super(category + "，订单 " + orderNo, cause);      // 规则 4：原因和订单号
        this.category = category;
        this.claimedBy = claimedBy;
    }
}

// 规则 2：Optional.empty 就是「不是我的」
interface Translator {
    String name();
    Optional<Category> translate(Throwable error);     // 规则 5：只看异常本身
}

record CodeTable(String name, Map<String, Category> codes) implements Translator {
    public Optional<Category> translate(Throwable error) {
        if (!(error instanceof ChannelException e) || e.code == null) return Optional.empty();
        return Optional.ofNullable(codes.get(e.code));
    }
}

final class Generic implements Translator {
    public String name() { return "generic"; }
    public Optional<Category> translate(Throwable error) {
        // 规则 7：超时和断连是结果不明
        return error instanceof java.io.IOException || error instanceof java.io.UncheckedIOException
                || error instanceof InterruptedException || error instanceof java.util.concurrent.TimeoutException
                ? Optional.of(Category.OUTCOME_UNKNOWN) : Optional.empty();
    }
}

final class Translators {
    private final List<Translator> chain;
    final LongAdder uncategorized = new LongAdder();

    Translators(List<Translator> ordered) { this.chain = List.copyOf(ordered); }   // 规则 1

    PaymentException translate(String orderNo, Throwable error) {
        Throwable broken = null;
        for (Translator t : chain) {
            try {
                Optional<Category> found = t.translate(error);
                // 规则 8：带认领者
                if (found.isPresent()) return new PaymentException(found.get(), t.name(), orderNo, error);
            } catch (RuntimeException | LinkageError | AssertionError e) {
                broken = e;      // 规则 6：记下，停止询问，仍以原始错误为原因
                break;
            }
        }
        // 规则 3、规则 8：兜底并计数
        uncategorized.increment();
        PaymentException result = new PaymentException(Category.UNCATEGORIZED, "fallback", orderNo, error);
        if (broken != null) result.addSuppressed(broken);
        return result;
    }
}

interface Channel { void charge(String orderNo, long cents) throws Exception; }

interface PaymentStore {                       // 实现内部各自开事务
    boolean claim(String orderNo);             // 条件更新：只有 NEW 或 FAILED 能改成 PAYING
    void mark(String orderNo, String status);
}

final class PayService {
    private final Channel channel;
    private final PaymentStore store;
    private final Translators translators;
    PayService(Channel c, PaymentStore s, Translators t) { channel = c; store = s; translators = t; }

    void pay(String orderNo, long cents) {
        // 先抢到 PAYING 才调渠道，重复请求进不来；渠道调用在事务外
        if (!store.claim(orderNo)) throw new IllegalStateException("订单不可扣款 " + orderNo);
        try {
            channel.charge(orderNo, cents);
        } catch (Exception e) {
            if (e instanceof InterruptedException) Thread.currentThread().interrupt();
            PaymentException translated = translators.translate(orderNo, e);
            // 规则 7：只有明确被拒才记失败；其余留在 PAYING 等查询
            if (translated.category == Category.DECLINED) {
                try {
                    store.mark(orderNo, "FAILED");
                } catch (RuntimeException markFailed) {
                    translated.addSuppressed(markFailed);   // 不许盖掉渠道错误；订单留在 PAYING
                }
            }
            throw translated;
        }
        store.mark(orderNo, "PAID");
    }
}

final class App {
    static PayService wire(Channel channel, PaymentStore store) {
        // 规则 1：特例、渠道、通用，只写在这里。merchant 在前：示例约定该商户的 R100 可重试，覆盖渠道的「被拒」
        Translators translators = new Translators(List.of(
                new CodeTable("merchant", Map.of("R100", Category.RETRYABLE)),
                new CodeTable("channel", Map.of("R100", Category.DECLINED, "B001", Category.DECLINED)),
                new Generic()));
        return new PayService(channel, store, translators);
    }
}
```

### 边界情况

- 空输入或 null：错误码为 null 当作不认；空链直接落兜底。
- 重复或重入：`claim` 只让 `NEW`、`FAILED` 的订单进来，`PAYING`、`PAID` 的拒掉。订单号同时作渠道幂等键。
- 并发：链不可变，翻译器无状态。
- 失败或超时后结果不明：归 `OUTCOME_UNKNOWN`，订单留在 `PAYING`。扣款成功但记 `PAID` 失败，同样留在 `PAYING`。骨架没有写查询任务，业务里要定时向渠道查。兜底类也按不明处理。
- 数量或时间上限：不涉及：链长固定；调用超时在渠道客户端里设。
- 长时间运行：长期停在 `PAYING` 的订单要告警。`Error` 不在翻译范围。

### 和规格卡不一样的地方

- 规格卡要求三种回答。这里照本页，只用两种（认出，或 `Optional.empty`）：翻译器只看错误对象，没有「是我的但坏了」；它自己抛错算缺陷，停在兜底类。框架用 null 表示不认，业务代码不照它。
- 规格卡要求重叠的候选写明原因。示例里 `merchant` 和 `channel` 都认 `R100`，业务代码听规格卡：在装配处写清为什么特例在前。
- 认领者记录和兜底计数，框架没有；业务代码听规格卡。
