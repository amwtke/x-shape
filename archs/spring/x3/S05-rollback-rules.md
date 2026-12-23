# 个别异常类型不按默认回滚（RuleBasedTransactionAttribute）

[← 返回](README.md) · [规格卡](../../../shapes/S05-quirk-table.md) · 实例 [`Z16-10`](cases/Z16-10.md)，贴合 · [直接看「照着写」](#照着写)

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

### 规则

1. 例外只用异常类型登记，不用名字字符串（框架按子串匹配，拼错静默走默认）。检查：表的键类型是 `Class`。
2. 默认判断只写一处：运行时异常和 `Error` 回滚，受检异常提交。检查：全项目只有一个方法做这个判断。
3. 表里只登记会改变结论的行（没有这行时按最近的父类行算，再没有就按默认）；不许登记 `Throwable`、`Exception`、`RuntimeException`、`Error` 这类根类型。检查：这样的行启动失败。
4. 同一类型登记两次就启动失败。检查：写两行同一类型。
5. 每行带理由。检查：理由为空启动失败。
6. 多条命中取离抛出类型最近的祖先。检查：父子两行，抛子类按子类那行。
7. 只在唯一的事务入口查表；事务体里不要把异常 `catch` 掉再指望回滚，要么往外抛，要么标记只回滚。检查：业务代码里没有吞异常的 `catch`。
8. 判为提交但事务已标记只回滚时，仍回滚，并换一个异常抛出，免得调用方当成已提交。检查：入口里两个条件都看。

### 骨架

示意，已编译，未运行（Java 21）。

<!-- skel -->
```java
import java.util.*;

record Exceptional(Class<? extends Throwable> type, boolean rollback, String reason) {}

final class RollbackTable {
    private static final Set<Class<?>> ROOTS =
            Set.of(Throwable.class, Exception.class, RuntimeException.class, Error.class);
    // 规则 1：键是类型
    private final Map<Class<?>, Exceptional> rows = new HashMap<>();

    RollbackTable(List<Exceptional> list) {
        for (Exceptional e : list) {
            // 规则 3：不许根类型
            if (ROOTS.contains(e.type()))
                throw new IllegalStateException("这行太宽: " + e.type().getName());
            // 规则 5：理由必填
            if (e.reason() == null || e.reason().isBlank())
                throw new IllegalStateException("缺理由: " + e.type().getName());
            // 规则 4：重复键失败
            if (rows.put(e.type(), e) != null)
                throw new IllegalStateException("重复: " + e.type().getName());
        }
        // 规则 3：全部登记完再查多余行，去掉它结论不变的就是多余
        for (Exceptional e : list)
            if (e.rollback() == decide(e.type().getSuperclass(), e.type()))
                throw new IllegalStateException("这行多余: " + e.type().getName());
    }

    // 规则 2：默认判断只在这里
    private static boolean byDefault(Class<?> type) {
        return RuntimeException.class.isAssignableFrom(type) || Error.class.isAssignableFrom(type);
    }

    boolean rollbackOn(Throwable ex) {
        return decide(ex.getClass(), ex.getClass());
    }

    private boolean decide(Class<?> from, Class<?> thrown) {
        // 规则 6：沿父类往上，最近的先中
        for (Class<?> c = from; c != Object.class; c = c.getSuperclass()) {
            Exceptional row = rows.get(c);
            if (row != null) return row.rollback();
        }
        return byDefault(thrown);
    }
}

interface Tx {
    void commit();
    void rollback();
    boolean rollbackOnly();
}
interface TxFactory { Tx begin(); }
interface Work<T> { T run(Tx tx) throws Exception; }

final class Transactions {
    private final TxFactory factory;
    private final RollbackTable table;
    Transactions(TxFactory factory, RollbackTable table) { this.factory = factory; this.table = table; }

    // 规则 7：全系统只在这里查表
    <T> T inTx(Work<T> work) throws Exception {
        Tx tx = factory.begin();
        T result;
        try {
            result = work.run(tx);
        } catch (Throwable ex) {
            try {
                boolean rollback = table.rollbackOn(ex);
                if (rollback) tx.rollback();
                else if (!tx.rollbackOnly()) tx.commit();
                else {
                    // 规则 8：已标记只回滚的不许提交，也不能抛原异常冒充已提交
                    tx.rollback();
                    throw new IllegalStateException("事务已回滚", ex);
                }
            } catch (RuntimeException | Error second) {
                second.addSuppressed(ex);
                throw second;
            }
            throw ex;
        }
        if (tx.rollbackOnly()) {
            tx.rollback();
            throw new IllegalStateException("事务已被标记回滚");
        }
        tx.commit();
        return result;
    }
}

class InsufficientBalance extends Exception {}
class CouponFailed extends RuntimeException {}

interface Orders {
    void insert(Tx tx, String orderId);
    void charge(Tx tx, String orderId) throws InsufficientBalance;
    void grantCoupon(Tx tx, String orderId);
}

final class Wiring {   // 装配
    static Transactions build(TxFactory factory) {
        return new Transactions(factory, new RollbackTable(List.of(
                new Exceptional(InsufficientBalance.class, true, "钱没扣成，整单撤"),
                new Exceptional(CouponFailed.class, false, "发券失败不影响订单，事后补发"))));
    }
}

final class PlaceOrder {   // 调用方
    private final Transactions tx;
    private final Orders orders;
    PlaceOrder(Transactions tx, Orders orders) { this.tx = tx; this.orders = orders; }

    void place(String orderId) throws Exception {
        if (orderId == null || orderId.isBlank()) throw new IllegalArgumentException("缺少订单号");
        try {
            tx.inTx(t -> {
                orders.insert(t, orderId);
                orders.charge(t, orderId);
                orders.grantCoupon(t, orderId);   // 放最后：它抛错时后面没有步骤被跳过
                return null;
            });
        } catch (CouponFailed e) {
            // 订单已提交；这里登记补发任务，不要当下单失败
        }
    }
}
```

### 边界情况

- 空输入或 null：订单号空在开事务前拒绝。
- 重复或重入：骨架没有处理，业务里要给订单号建唯一约束。
- 并发：表启动后只读。
- 失败或超时后结果不明：回滚本身抛错时带上原异常抛出。提交时断线结果不明，骨架没有处理，业务里要按订单号查实再决定。
- 数量或时间上限：骨架没有处理事务超时。
- 长时间运行：扣款要调外部支付时，不要包在数据库事务里。
- 判为提交的异常之后的步骤不会执行。所以这种步骤放最后，或在步骤内部单独处理。
- 判为提交时，出错步骤已经写进去的那一半也会一起提交。发券要写多处时，骨架没有处理，业务里要用保存点，或挪到事务提交后单独做。
- 订单提交后、补发任务登记前进程退出，补发会丢。骨架没有处理，一张都不能丢时把待补发记录和订单写进同一个事务。

### 和规格卡不一样的地方

- 框架多条命中取最近祖先；规格卡主例是多行标志位叠加。键是异常类型时**这里照本页**，理由是结论只有回滚和提交两个，不能叠加；规格卡也只要求合并规则在查表处规定一次。
- 框架每次抛异常现查；规格卡要求对象建档时绑定一次。客户、机型这类对象的例外，**听规格卡**。
- 框架允许按名字登记、也不要理由。**听规格卡**：不用子串匹配，每行带来源说明。
