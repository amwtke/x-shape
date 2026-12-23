# 各家异常翻成同一套异常（PersistenceExceptionTranslator）

[← 返回](README.md) · [规格卡](../../../shapes/S07-neutral-ir.md) · 实例 `Z16-16`，贴合 · [直接看「照着写」](#照着写)

## 什么时候照它写

接了几家外部系统，各抛各的异常，业务只想按「能不能重试、是不是重复、是不是找不到」来处理。业务例子：支付对接多个渠道，每家的错误类型翻成「渠道暂时不可用」「重复下单」「余额不足」。
什么时候别用：只有一家且不打算换，或业务就要按那家的原始错误码分支。各家连回调和请求报文都不同时，改用[给每家包一层适配器](S07-provider-adapter.md)。

## 框架固定的流程

每个翻译器只回答自己认得的异常，不认得返回 `null`。链按顺序问，第一个非空的算数。

<!-- src: spring-tx/src/main/java/org/springframework/dao/support/ChainedPersistenceExceptionTranslator.java:47-56 -->
```java
@Override
public @Nullable DataAccessException translateExceptionIfPossible(RuntimeException ex) {
	for (PersistenceExceptionTranslator pet : this.delegates) {
		DataAccessException translatedDex = pet.translateExceptionIfPossible(ex);
		if (translatedDex != null) {
			return translatedDex;
		}
	}
	return null;
}
```

拦截器接住 `RuntimeException`，交给链翻译。没显式指定翻译器时，链是首次出错时收集容器里全部翻译器、按顺序排好的（`:158-163`）。

<!-- src: spring-tx/src/main/java/org/springframework/dao/support/PersistenceExceptionTranslationInterceptor.java:126-147 -->
```java
catch (RuntimeException ex) {
	// Let it throw raw if the type of the exception is on the throws clause of the method.
	if (!this.alwaysTranslate && ReflectionUtils.declaresException(mi.getMethod(), ex.getClass())) {
		throw ex;
	}
	else {
		PersistenceExceptionTranslator translator = this.persistenceExceptionTranslator;
		if (translator == null) {
			Assert.state(this.beanFactory != null,
					"Cannot use PersistenceExceptionTranslator autodetection without ListableBeanFactory");
			try {
				translator = detectPersistenceExceptionTranslators(this.beanFactory);
			}
			catch (BeanCreationNotAllowedException ex2) {
				// Cannot create PersistenceExceptionTranslator bean on shutdown:
				// fall back to rethrowing original exception without translation
				throw ex;
			}
			this.persistenceExceptionTranslator = translator;
		}
		throw DataAccessUtils.translateIfNecessary(ex, translator);
	}
```

谁都不认得时，原异常原样抛出：

<!-- src: spring-tx/src/main/java/org/springframework/dao/support/DataAccessUtils.java:342-343 -->
```java
DataAccessException dae = pet.translateExceptionIfPossible(rawException);
return (dae != null ? dae : rawException);
```

## 实现者写什么

实现一个方法。框架自带的 Hibernate 翻译器：先认自家类型，再剥一层包装，最后退到 JPA 标准异常。

<!-- src: spring-orm/src/main/java/org/springframework/orm/jpa/hibernate/HibernateExceptionTranslator.java:89-100 -->
```java
@Override
public @Nullable DataAccessException translateExceptionIfPossible(RuntimeException ex) {
	if (ex instanceof HibernateException hibernateEx) {
		return convertHibernateAccessException(hibernateEx);
	}
	if (ex instanceof PersistenceException) {
		if (ex.getCause() instanceof HibernateException hibernateEx) {
			return convertHibernateAccessException(hibernateEx);
		}
	}
	return EntityManagerFactoryUtils.convertJpaAccessExceptionIfPossible(ex);
}
```

最后这个公共函数开头有两条很宽的规则：

<!-- src: spring-orm/src/main/java/org/springframework/orm/jpa/EntityManagerFactoryUtils.java:469-474 -->
```java
if (ex instanceof IllegalStateException) {
	return new InvalidDataAccessApiUsageException(ex.getMessage(), ex);
}
if (ex instanceof IllegalArgumentException) {
	return new InvalidDataAccessApiUsageException(ex.getMessage(), ex);
}
```

这和接口注释「用户代码的异常不要翻」不完全一致。链里有 JPA 或 Hibernate 翻译器时，仓储方法里业务自己抛的 `IllegalArgumentException`，也会变成 `InvalidDataAccessApiUsageException`（除非方法签名声明了它）。

## 写错了谁来拦

编译器只保证返回类型是 `DataAccessException` 的子类。其余没人拦：

- 归到瞬时（`TransientDataAccessException`）还是非瞬时，翻错了不会报错，但上层重试会做错决定。
- 漏认的异常原样漏到业务层。按统一类型写的 `catch` 抓不到它。
- 认得太宽的翻译器排在前面，会抢走后面翻译器的异常。
- 只处理 `RuntimeException`。受检异常和 `Error` 不经过这里。
- 方法的 `throws` 里声明了原异常类型或它的父类时，默认不翻译（上面拦截器的第一个 `if`）。这是静默跳过。
- 出错时容器正在关闭、建不了翻译器，也原样抛出。

## 照着写

### 规则

1. 业务侧只见一种异常 `PayException`，上面带「类别」，类别决定能不能重试。检查：业务方法里没有 `catch` 任何渠道的异常类型。
2. 翻译器只认本家的异常类型，不认得返回 `null`，不在里面兜底。检查：传 `IllegalStateException` 和别家异常，都返回 `null`。
3. 没人认得的失败由引擎归成 `UNKNOWN`（当结果不明，不重试），带原因、记告警。检查：传一个陌生异常，类别是 `UNKNOWN`，日志里有一条。
4. 翻译结果把原异常带作 cause。检查：`getCause()` 就是传入的对象。
5. 只有对方明确说「没受理」才归 `RETRYABLE`；超时、断连归 `UNKNOWN`。检查：每个渠道有一条超时用例。
6. 每个渠道的客户端和翻译器成对装配，缺一个或重名，启动就失败。检查：少配翻译器时构造器抛异常。
7. 翻译只在包着渠道调用的这一处做，已经是 `PayException` 的原样放行。检查：嵌套调用两层，类别不变。
8. 受检异常也要翻；`Error` 不接。检查：渠道客户端抛 `IOException`，业务收到的是 `PayException`。

### 骨架

示意，已编译，未运行（Java 21）。

<!-- skel -->
```java
import java.io.IOException;
import java.util.*;
import java.util.concurrent.Callable;

// 规则 1：业务只见这一种异常；类别决定怎么处理
enum Kind { RETRYABLE, DUPLICATE, REJECTED, UNKNOWN }

final class PayException extends RuntimeException {
    final Kind kind;
    PayException(Kind kind, String reason, Throwable cause) {
        super(reason, cause);                 // 规则 4：原异常带作 cause
        this.kind = Objects.requireNonNull(kind);
    }
}

interface Translator {
    PayException translate(Exception ex);     // 不认得返回 null
}

interface ChannelClient {
    String charge(String orderId, long cents) throws Exception;   // 返回渠道流水号
}

// 某一家渠道自己的异常
final class AcmeException extends RuntimeException {
    final String code;
    AcmeException(String code) { super(code); this.code = code; }
}

final class AcmeTranslator implements Translator {
    public PayException translate(Exception ex) {
        // 规则 2：只认本家类型
        if (ex instanceof AcmeException a) {
            return switch (a.code) {
                case "BUSY" -> new PayException(Kind.RETRYABLE, "渠道未受理：忙", ex);   // 规则 5
                case "DUP" -> new PayException(Kind.DUPLICATE, "重复下单", ex);
                case "NO_FUNDS" -> new PayException(Kind.REJECTED, "余额不足", ex);
                default -> null;
            };
        }
        // 规则 5：超时、断连不知道对方扣没扣
        if (ex instanceof IOException) return new PayException(Kind.UNKNOWN, "网络中断，结果不明", ex);
        return null;
    }
}

record Channel(String name, ChannelClient client, Translator translator) {
    Channel {                                 // 规则 6：三样缺一不可
        Objects.requireNonNull(name);
        Objects.requireNonNull(client, name + " 缺客户端");
        Objects.requireNonNull(translator, name + " 缺翻译器");
    }
}

final class PayGateway {
    private static final System.Logger LOG = System.getLogger("pay");
    private final Map<String, Channel> channels = new HashMap<>();   // 只在构造器里写

    PayGateway(List<Channel> all) {
        for (Channel c : all)
            if (channels.put(c.name(), c) != null)                   // 规则 6：重名启动失败
                throw new IllegalStateException("渠道重名: " + c.name());
    }

    String charge(String channel, String orderId, long cents) {
        Channel c = channels.get(Objects.requireNonNull(channel, "channel"));
        if (c == null) throw new PayException(Kind.REJECTED, "没有这个渠道: " + channel, null);
        return call(c.translator(), () -> c.client().charge(orderId, cents));
    }

    // 规则 7：唯一的翻译点
    private <T> T call(Translator t, Callable<T> action) {
        try {
            return action.call();
        } catch (PayException e) {
            throw e;                          // 规则 7：翻过的原样放行
        } catch (Exception e) {               // 规则 8：受检异常也翻，Error 不接
            if (e instanceof InterruptedException) Thread.currentThread().interrupt();
            PayException p = null;
            try {
                p = t.translate(e);
            } catch (RuntimeException bug) {
                e.addSuppressed(bug);         // 翻译器自己出错，不能盖掉原异常
            }
            if (p != null) throw p;
            // 规则 3：认不出的归 UNKNOWN，记告警
            LOG.log(System.Logger.Level.WARNING, "没人认得的渠道异常", e);
            throw new PayException(Kind.UNKNOWN, "未归类: " + e.getClass().getName(), e);
        }
    }
}

enum PayResult { PAID, ALREADY_SENT, FAILED, NEEDS_QUERY }

final class OrderService {                    // 调用方
    private final PayGateway gateway;
    OrderService(PayGateway gateway) { this.gateway = gateway; }

    // 在数据库事务外调用；orderId 同时是渠道侧的幂等号
    PayResult pay(String channel, String orderId, long cents) {
        if (orderId == null || orderId.isBlank() || cents <= 0) throw new IllegalArgumentException("订单号或金额不对");
        for (int attempt = 1; ; attempt++) {
            try {
                gateway.charge(channel, orderId, cents);
                return PayResult.PAID;
            } catch (PayException e) {        // 规则 1：只按类别分支
                switch (e.kind) {
                    case RETRYABLE -> { if (attempt >= 3) return PayResult.FAILED; }
                    case DUPLICATE -> { return PayResult.ALREADY_SENT; }
                    case REJECTED -> { return PayResult.FAILED; }
                    case UNKNOWN -> { return PayResult.NEEDS_QUERY; }
                }
            }
        }
    }
}
```

### 边界情况

- 空输入或 null：订单号空、金额不为正，直接拒绝；渠道名为 `null` 抛异常，不存在的渠道归 `REJECTED`。
- 重复或重入：靠 `orderId` 做渠道侧幂等号；`DUPLICATE` 返回 `ALREADY_SENT`，不当成扣款成功，业务要去查单。
- 并发：渠道表建好后不可变。同一订单并发支付，骨架没有处理，业务里要先锁订单或改状态。
- 失败或超时后结果不明：返回 `NEEDS_QUERY`，不重试。查单和对账骨架没有写。
- 上限：`RETRYABLE` 最多试 3 次。两次之间的退避骨架没有处理，见 [X07](../x7/README.md)。
- 长时间运行：不涉及：网关不存状态。渠道调用的超时要在各家客户端里设。
- 翻译器自己抛异常：按认不出处理（`UNKNOWN`），原异常是 cause，翻译器的异常挂在它上面。翻译器里只做判断，不做 IO。

### 和规格卡不一样的地方

- 翻译的是失败本身，不是请求数据。规格卡的请求表示在这里不用。业务代码听本页：失败也照「翻成一种」做。
- 框架认不出时原样放行原异常。规格卡要求表达不了就带原因拒绝。业务代码听规格卡（骨架归成 `UNKNOWN`）。
- 框架按链逐个问翻译器。骨架按渠道名取一个，因为调用方本来就知道调的是哪家，认得太宽的翻译器抢不到别家的异常。这里照本页。
