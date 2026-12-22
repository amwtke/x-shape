# 个别异常类型不按默认回滚（RuleBasedTransactionAttribute）

[← 返回](README.md) · [规格卡](../../../shapes/S05-quirk-table.md) · 实例 `Z16-10`，贴合

## 什么时候照它写

有一个对所有情况都成立的默认判断，个别类型要反过来。例外写成表，主流程只问一句。
业务例子：扣款方法里「余额不足」是受检异常但要回滚；「优惠券发放失败」是运行时异常但订单照样提交。
别什么时候用：判断要看金额、次数等随请求变化的量时，那是规则表，不是例外表。

## 框架固定的流程

抛异常后，回滚还是提交只由 `rollbackOn` 定。同步、响应式等几条路径各有调用点，下面是同步主路径。

<!-- src: spring-tx/src/main/java/org/springframework/transaction/interceptor/TransactionAspectSupport.java:694-697 -->
```java
if (txInfo.transactionAttribute != null && txInfo.transactionAttribute.rollbackOn(ex)) {
	invocation.onRollback(ex, txInfo.getTransactionStatus());
	try {
		txInfo.getTransactionManager().rollback(txInfo.getTransactionStatus());
```

在所有规则里取离抛出类型继承层数最近的一条。一条都不中就走默认。

<!-- src: spring-tx/src/main/java/org/springframework/transaction/interceptor/RuleBasedTransactionAttribute.java:112-131 -->
```java
public boolean rollbackOn(Throwable ex) {
	RollbackRuleAttribute winner = null;
	int deepest = Integer.MAX_VALUE;

	if (this.rollbackRules != null) {
		for (RollbackRuleAttribute rule : this.rollbackRules) {
			int depth = rule.getDepth(ex);
			if (depth >= 0 && depth < deepest) {
				deepest = depth;
				winner = rule;
			}
		}
	}

	// User superclass behavior (rollback on unchecked) if no rule matches.
	if (winner == null) {
		return super.rollbackOn(ex);
	}

	return !(winner instanceof NoRollbackRuleAttribute);
```

默认判断在 `DefaultTransactionAttribute.rollbackOn`（第 169-170 行）：运行时异常和 `Error` 回滚，受检异常提交。

## 实现者写什么

写 `rollbackFor` / `noRollbackFor`。解析器把它们按这个次序排进表里：

<!-- src: spring-tx/src/main/java/org/springframework/transaction/annotation/SpringTransactionAnnotationParser.java:77-90 -->
```java
List<RollbackRuleAttribute> rollbackRules = new ArrayList<>();
for (Class<?> rbRule : attributes.getClassArray("rollbackFor")) {
	rollbackRules.add(new RollbackRuleAttribute(rbRule));
}
for (String rbRule : attributes.getStringArray("rollbackForClassName")) {
	rollbackRules.add(new RollbackRuleAttribute(rbRule));
}
for (Class<?> rbRule : attributes.getClassArray("noRollbackFor")) {
	rollbackRules.add(new NoRollbackRuleAttribute(rbRule));
}
for (String rbRule : attributes.getStringArray("noRollbackForClassName")) {
	rollbackRules.add(new NoRollbackRuleAttribute(rbRule));
}
rbta.setRollbackRules(rollbackRules);
```

全局默认可以用 `@EnableTransactionManagement(rollbackOn=...)` 加一条兜底规则：

<!-- src: spring-tx/src/main/java/org/springframework/transaction/annotation/AbstractTransactionManagementConfiguration.java:75-79 -->
```java
AnnotationTransactionAttributeSource tas = new AnnotationTransactionAttributeSource(false);
// Apply default rollback rule, as of 6.2
if (this.enableTx != null && this.enableTx.getEnum("rollbackOn") == RollbackOn.ALL_EXCEPTIONS) {
	tas.addDefaultRollbackRule(RollbackRuleAttribute.ROLLBACK_ON_ALL_EXCEPTIONS);
}
```

## 写错了谁来拦

按类给、又不是 `Throwable` 时抛错（注解里编译器已经拦住，这条只对代码里构造规则有用）：

<!-- src: spring-tx/src/main/java/org/springframework/transaction/interceptor/RollbackRuleAttribute.java:99-102 -->
```java
if (!Throwable.class.isAssignableFrom(exceptionType)) {
	throw new IllegalArgumentException(
			"Cannot construct rollback rule from [" + exceptionType.getName() + "]: it's not a Throwable");
}
```

按名字给（`rollbackForClassName`）没人拦。它对类名做**子串**匹配，逐级往父类找：

<!-- src: spring-tx/src/main/java/org/springframework/transaction/interceptor/RollbackRuleAttribute.java:159-175 -->
```java
private int getDepth(Class<?> exceptionType, int depth) {
	if (this.exceptionType != null) {
		if (this.exceptionType.equals(exceptionType)) {
			// Found it!
			return depth;
		}
	}
	else if (exceptionType.getName().contains(this.exceptionPattern)) {
		// Found it!
		return depth;
	}
	// If we've gone as far as we can go and haven't found it...
	if (exceptionType == Throwable.class) {
		return -1;
	}
	return getDepth(exceptionType.getSuperclass(), depth + 1);
}
```

- 写 `"Exception"` 几乎匹配所有异常；写错一个字母则永远不中，静默走默认。
- 同一层数两条都中时，排在前面的赢（用的是 `<`）。同一个类同时写进两个列表，结果是回滚。
- 异常在方法里面被 `catch` 掉，这张表根本不会被问到。
- 判为「提交」时，如果事务已被标记只能回滚，最后仍回滚（源码注释，第 710-711 行）。

## 照着写

规则：

1. 例外只用类型登记，不用名字字符串。
2. 默认判断写在一处；表里只放和默认相反的项，每项注明原因。
3. 多条命中取最近的祖先类型；同一类型出现两个相反结论时启动失败。
4. 主流程只在一个固定点查表。
5. 每条例外配一个测试：抛子类，断言提交或回滚。

示意，已编译，未运行（Java）：

```text
final class RollbackTable {
    private final Map<Class<? extends Throwable>, Boolean> rules = new HashMap<>();

    RollbackTable add(Class<? extends Throwable> type, boolean rollback) {
        Boolean old = rules.putIfAbsent(type, rollback);
        if (old != null && old != rollback)
            throw new IllegalStateException("结论冲突: " + type.getName());
        return this;
    }

    boolean rollbackOn(Throwable ex) {
        for (Class<?> c = ex.getClass(); c != Object.class; c = c.getSuperclass()) {
            Boolean r = rules.get(c);          // 最近的祖先先命中
            if (r != null) return r;
        }
        return ex instanceof RuntimeException || ex instanceof Error;
    }
}

class InsufficientBalance extends Exception {}
class CouponFailed extends RuntimeException {}
// new RollbackTable().add(InsufficientBalance.class, true)    // 钱没扣成，整单撤
//                    .add(CouponFailed.class, false);         // 发券失败不影响订单
```

和规格卡不一样的地方：

- 键是类型层级，多条命中按最近祖先裁决；规格卡主实例是标志位累加。
- 不在绑定时把结果写进对象，每次抛异常现查。
- 按名字的键是子串匹配。
