# 每个方法的事务参数写成声明数据（TransactionAttributeSource）

[← 返回](README.md) · [规格卡](../../../shapes/S24-operation-table.md) · 实例 `Z16-07`，部分

## 什么时候照它写

很多操作要同一种横切处理，只是参数不同。参数声明在操作旁边或集中一处，由一个拦截器执行。
业务例子：下单用新事务、超时 5 秒；查订单只读；审批通过走另一个事务管理器。
别什么时候用：要做权限、参数校验、分发这一整套时，需要一张真正的操作表，这里只管事务一项。

## 框架固定的流程

按固定次序找，先找到的整条算数，不合并：目标方法、声明它的类、接口方法、接口。

<!-- src: spring-tx/src/main/java/org/springframework/transaction/interceptor/AbstractFallbackTransactionAttributeSource.java:162-189 -->
```java
Method specificMethod = AopUtils.getMostSpecificMethod(method, targetClass);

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

if (specificMethod != method) {
	// Fallback is to look at the original method.
	txAttr = findTransactionAttribute(method);
	if (txAttr != null) {
		return txAttr;
	}
	// Last fallback is the class of the original method.
	txAttr = findTransactionAttribute(method.getDeclaringClass());
	if (txAttr != null && ClassUtils.isUserLevelMethod(method)) {
		return txAttr;
	}
}

return null;
```

查到的属性按方法加类缓存。「没有」只在取属性那条路（`getTransactionAttribute`）缓存，代理判断用的 `hasTransactionAttribute` 不缓存它。同一张表还决定要不要代理：

<!-- src: spring-tx/src/main/java/org/springframework/transaction/interceptor/TransactionAttributeSourcePointcut.java:43-46 -->
```java
public boolean matches(Method method, Class<?> targetClass) {
	return (this.transactionAttributeSource == null ||
			this.transactionAttributeSource.hasTransactionAttribute(method, targetClass));
}
```

## 实现者写什么

写 `@Transactional`。解析器把它翻成一行属性：

<!-- src: spring-tx/src/main/java/org/springframework/transaction/annotation/SpringTransactionAnnotationParser.java:62-75 -->
```java
Propagation propagation = attributes.getEnum("propagation");
rbta.setPropagationBehavior(propagation.value());
Isolation isolation = attributes.getEnum("isolation");
rbta.setIsolationLevel(isolation.value());

rbta.setTimeout(attributes.getNumber("timeout").intValue());
String timeoutString = attributes.getString("timeoutString");
Assert.isTrue(!StringUtils.hasText(timeoutString) || rbta.getTimeout() < 0,
		"Specify 'timeout' or 'timeoutString', not both");
rbta.setTimeoutString(timeoutString);

rbta.setReadOnly(attributes.getBoolean("readOnly"));
rbta.setQualifier(attributes.getString("value"));
rbta.setLabels(Set.of(attributes.getStringArray("label")));
```

也可以按方法名集中写。多个模式命中时取最长的那个：

<!-- src: spring-tx/src/main/java/org/springframework/transaction/interceptor/NameMatchTransactionAttributeSource.java:119-135 -->
```java
// Look for direct name match.
String methodName = method.getName();
TransactionAttribute attr = this.nameMap.get(methodName);

if (attr == null) {
	// Look for most specific name match.
	String bestNameMatch = null;
	for (String mappedName : this.nameMap.keySet()) {
		if (isMatch(methodName, mappedName) &&
				(bestNameMatch == null || bestNameMatch.length() <= mappedName.length())) {
			attr = this.nameMap.get(mappedName);
			bestNameMatch = mappedName;
		}
	}
}

return attr;
```

## 写错了谁来拦

`timeout` 和 `timeoutString` 同时给，解析时抛错（上面第 69-70 行）。类型错误由编译器拦。

拦不住的几种：

- 漏标：找不到属性就没有事务，不报错。
- 类注解看的是**声明该方法的类**（第 171 行）。在子类上标注，不覆盖从父类继承且没重写的方法。
- 方法上的注解整条替换类上的。类上写了 `readOnly`，方法上再标一个空注解，只读就没了。
- 按名字配置时，名字模式写错就静默不匹配；两个同样长的模式都命中，取哪个看 `HashMap` 遍历次序。
- 代理模式下，同一对象内部直接调用不经过代理，属性不生效（`EnableTransactionManagement` 类注释）。
- 注解方式默认只认 `public`；用 `@EnableTransactionManagement` 装配时放开了这一限制（`new AnnotationTransactionAttributeSource(false)`）；私有方法代理照样拦不到（推断）。

## 照着写

规则：

1. 每个对外写操作都必须有一行；启动时扫一遍，缺的就失败。需要「不要事务」也显式写。
2. 查找次序写成一段代码，先中先用，不做字段级合并。
3. 继承来的方法按实际调用的类查，或禁止靠子类注解改行为。
4. 名字模式不用时就不要用；用了就要求每个模式至少匹配到一个方法。
5. 拦截只在一个入口做，业务内部需要另一种参数时，走另一个对象。

示意，已编译，未运行（Java）：

```text
record TxRow(boolean required, boolean readOnly, int timeoutSec) {}

final class OrderOps {
    enum Op { PLACE, QUERY, APPROVE }

    private static final Map<Op, TxRow> TABLE = new EnumMap<>(Map.of(
            Op.PLACE,   new TxRow(true,  false, 5),
            Op.QUERY,   new TxRow(true,  true,  2),
            Op.APPROVE, new TxRow(true,  false, 10)));

    static {
        for (Op op : Op.values())
            if (!TABLE.containsKey(op)) throw new IllegalStateException("缺事务声明: " + op);
    }

    static <T> T run(Op op, TxRunner tx, Supplier<T> body) {
        TxRow row = TABLE.get(op);
        return row.required() ? tx.inTx(row, body) : body.get();
    }
    interface TxRunner { <T> T inTx(TxRow row, Supplier<T> body); }
}
```

和规格卡不一样的地方：

- 只服务事务一个横切面，不是系统操作总表。
- 行里没有权限、参数规格，也没有「未知操作」的拒绝：没有行就照常执行。
- 行是分散声明、按需查找并缓存的。
