# 不会变的解析结果，算一次记着（事务属性缓存）

[← 返回](README.md) · [规格卡](../../../shapes/S38-fill-on-miss.md) · 实例 [`Z16-08`](cases/Z16-08.md)，部分 · [直接看「照着写」](#照着写)

## 什么时候照它写

结果只由键决定，运行中不变；算一次不贵但很频繁；两个线程各算一遍也没关系。表只增不删。

业务例子：每个支付命令类上标了风控级别，第一次用到时反射读出来记下。

别用的时候：数据会改，照 [S38-load-and-evict](S38-load-and-evict.md)。加载很贵或打下游，照 [S38-cache-get-loader](S38-cache-get-loader.md)。键能被外部随便造，照 [S38-view-cache](S38-view-cache.md)。

## 框架固定的流程

查表，没有就算，再放回。“没有”放一个占位对象：

<!-- src: spring-tx/src/main/java/org/springframework/transaction/interceptor/AbstractFallbackTransactionAttributeSource.java:105-129 -->
```java
		Object cacheKey = getCacheKey(method, targetClass);
		TransactionAttribute cached = this.attributeCache.get(cacheKey);

		if (cached != null) {
			return (cached != NULL_TRANSACTION_ATTRIBUTE ? cached : null);
		}
		else {
			TransactionAttribute txAttr = computeTransactionAttribute(method, targetClass);
			if (txAttr != null) {
				String methodIdentification = ClassUtils.getQualifiedMethodName(method, targetClass);
				if (txAttr instanceof DefaultTransactionAttribute dta) {
					dta.setDescriptor(methodIdentification);
					dta.resolveAttributeStrings(this.embeddedValueResolver);
				}
				if (logger.isTraceEnabled()) {
					logger.trace("Adding transactional method '" + methodIdentification + "' with attribute: " + txAttr);
				}
				this.attributeCache.put(cacheKey, txAttr);
			}
			else if (cacheNull) {
				this.attributeCache.put(cacheKey, NULL_TRANSACTION_ATTRIBUTE);
			}
			return txAttr;
		}
	}
```

注意第 112 行和第 122 行之间没有任何锁或占位：同一个方法可能被算多次，最后一次覆盖。

算的办法分几级回退：

<!-- src: spring-tx/src/main/java/org/springframework/transaction/interceptor/AbstractFallbackTransactionAttributeSource.java:164-175 -->
```java
		// First try is the method in the target class.
		TransactionAttribute txAttr = findTransactionAttribute(specificMethod);
		if (txAttr != null) {
			return txAttr;
		}

		// Second try is the transaction attribute on the target class.
		txAttr = findTransactionAttribute(specificMethod.getDeclaringClass());
		if (txAttr != null && ClassUtils.isUserLevelMethod(method)) {
			return txAttr;
		}

```

表本身是一个没有上限、从不清的并发表：

<!-- src: spring-tx/src/main/java/org/springframework/transaction/interceptor/AbstractFallbackTransactionAttributeSource.java:65-70 -->
```java
	/**
	 * Cache of TransactionAttributes, keyed by method on a specific target class.
	 * <p>As this base class is not marked Serializable, the cache will be recreated
	 * after serialization - provided that the concrete subclass is Serializable.
	 */
	private final Map<Object, TransactionAttribute> attributeCache = new ConcurrentHashMap<>(1024);
```

## 实现者写什么

子类只回答“这个类、这个方法上标了什么”：

<!-- src: spring-tx/src/main/java/org/springframework/transaction/interceptor/AbstractFallbackTransactionAttributeSource.java:199-207 -->
```java
	protected abstract @Nullable TransactionAttribute findTransactionAttribute(Class<?> clazz);

	/**
	 * Subclasses need to implement this to return the transaction attribute for the
	 * given method, if any.
	 * @param method the method to retrieve the attribute for
	 * @return all transaction attribute associated with this method, or {@code null} if none
	 */
	protected abstract @Nullable TransactionAttribute findTransactionAttribute(Method method);
```

## 写错了谁来拦

漏写抽象方法编译器拦。别的没人拦：

- 运行中改了来源，表里还是旧的，这个类没有清表入口。
- 键是（方法，目标类）。自己覆盖 `getCacheKey` 漏掉其中一样会串数据。
- `hasTransactionAttribute` 这条路不记“没有”，每次都重算。
- 表没有上限。键来自外部输入时会一直涨。

## 照着写

### 规则

1. 只缓存由键唯一决定、运行中不变的结果。检查：算的函数不读库、不读可改的配置。
2. 键包含所有影响结果的输入。检查：两个不同输入得到两个条目。
3. 计算没有副作用，结果不可变，算两遍能互换。检查：算的函数不写任何东西。
4. “没有”也记，用空值对象而不是 `null`。检查：没标注解的类第二次不再反射。
5. 键的总数有自然上界（类、方法、枚举值）。检查：键里没有用户输入。（不在骨架里）
6. 放表用 `putIfAbsent`，大家拿到先放进去的那一份。检查：并发调用拿到同一个对象。

### 骨架

示意，已编译，未运行（Java 21）。

<!-- skel -->
```java
import java.lang.annotation.*;
import java.util.*;
import java.util.concurrent.*;

@Retention(RetentionPolicy.RUNTIME) @Target(ElementType.TYPE)
@interface Risk { int level(); }

interface PayCommand { long amountCents(); }
@Risk(level = 2) record Transfer(long amountCents) implements PayCommand {}
record TopUp(long amountCents) implements PayCommand {}

record RiskRule(int level) {}                       // 规则 3：不可变

final class RiskRules {
    // 规则 2：结果只取决于类，键就是类
    private final Map<Class<?>, Optional<RiskRule>> table = new ConcurrentHashMap<>();

    Optional<RiskRule> of(Class<? extends PayCommand> type) {
        Optional<RiskRule> hit = table.get(type);
        if (hit != null) return hit;
        Optional<RiskRule> computed = compute(type);             // 规则 1：只读类上的注解
        Optional<RiskRule> first = table.putIfAbsent(type, computed);  // 规则 6
        return first != null ? first : computed;                 // 规则 4：空值也在表里
    }

    private static Optional<RiskRule> compute(Class<?> type) {   // 规则 3：纯函数
        Risk risk = type.getAnnotation(Risk.class);
        if (risk == null) return Optional.empty();
        if (risk.level() < 1) throw new IllegalStateException("风控级别不对：" + type.getName());
        return Optional.of(new RiskRule(risk.level()));
    }
}

interface ReviewQueue { void submit(PayCommand cmd); }
interface PayGateway { void charge(PayCommand cmd); }

/** 装配和调用方。 */
final class PaymentService {
    private final RiskRules rules = new RiskRules();
    private final ReviewQueue reviews;
    private final PayGateway gateway;

    PaymentService(List<Class<? extends PayCommand>> knownTypes,
                   ReviewQueue reviews, PayGateway gateway) {
        this.reviews = Objects.requireNonNull(reviews);
        this.gateway = Objects.requireNonNull(gateway);
        knownTypes.forEach(rules::of);              // 启动时算一遍，级别写错的当场报
    }

    static PaymentService create(ReviewQueue reviews, PayGateway gateway) {
        return new PaymentService(List.of(Transfer.class, TopUp.class), reviews, gateway);
    }

    // 扣款之前查规则；要复核的只入队，不扣款
    void pay(PayCommand cmd) {
        Objects.requireNonNull(cmd);
        if (needsReview(cmd)) reviews.submit(cmd);
        else gateway.charge(cmd);
    }

    private boolean needsReview(PayCommand cmd) {
        return rules.of(cmd.getClass()).map(r -> r.level() >= 2 && cmd.amountCents() > 100_000)
                .orElse(false);
    }
}
```

### 边界情况

- 空输入或 null：命令或类型为 null 直接抛。没标 `@Risk` 的命令直接扣款；漏标不能放过的话，在启动检查里改成报错。
- 重复或重入：重复调用读表；计算里没有回头调用。同一笔重复支付不归这张表管，骨架没有做幂等。
- 并发：可能重复算，只有一份留下。
- 失败或超时：计算抛异常不记，下次重算。不涉及超时：纯内存计算。
- 数量或时间上限：没有上限，靠键的总数有限。
- 长时间运行：热部署换类加载器时，如果这张表比旧类活得久，会拖住旧类。需要的话用弱引用键，骨架没做。

### 和规格卡不一样的地方

- 规格卡要求同键只填一次，还要给填充时限。这里不放占位、纯内存计算，没有要撤的东西，填充时限不设。允许重复算，听本页，前提是规则 1、3 成立；前提不成立就听规格卡。
- 规格卡要求“没有”带期限。来源不变时不需要，听本页。
