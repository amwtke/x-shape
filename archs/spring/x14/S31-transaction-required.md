# 声明「必须在事务里」（`Propagation.MANDATORY` / `NEVER`）

[← 返回](README.md) · [规格卡](../../../shapes/S31-context-contract.md) · 实例 [`Z16-18`](cases/Z16-18.md)，贴合 · [直接看「照着写」](#照着写)

## 什么时候照它写

一段代码单独执行会写出半截数据，或者放在事务里会长时间占连接。把前提写在方法声明上，进门时检查，不满足当场抛错。

例子：「扣库存」只能作为下单事务的一步，标 `MANDATORY`；「调支付网关」不许在事务里，标 `NEVER`。

什么时候别用：方法自己能开事务就行（用默认的 `REQUIRED`）。

## 框架固定的流程

当前没有事务时：

<!-- src: spring-tx/src/main/java/org/springframework/transaction/support/AbstractPlatformTransactionManager.java:381-385 -->
```java
// No existing transaction found -> check propagation behavior to find out how to proceed.
if (def.getPropagationBehavior() == TransactionDefinition.PROPAGATION_MANDATORY) {
	throw new IllegalTransactionStateException(
			"No existing transaction found for transaction marked with propagation 'mandatory'");
}
```

当前已有事务时：

<!-- src: spring-tx/src/main/java/org/springframework/transaction/support/AbstractPlatformTransactionManager.java:419-422 -->
```java
if (definition.getPropagationBehavior() == TransactionDefinition.PROPAGATION_NEVER) {
	throw new IllegalTransactionStateException(
			"Existing transaction found for transaction marked with propagation 'never'");
}
```

检查发生在进入方法体之前。响应式事务管理器做同样两项检查，错误走 `Mono.error`。

加入已有事务时还可以校验隔离级别和只读。这项**默认关闭**（`validateExistingTransaction = false`）：

<!-- src: spring-tx/src/main/java/org/springframework/transaction/support/AbstractPlatformTransactionManager.java:488-505 -->
```java
if (isValidateExistingTransaction()) {
	if (definition.getIsolationLevel() != TransactionDefinition.ISOLATION_DEFAULT) {
		Integer currentIsolationLevel = TransactionSynchronizationManager.getCurrentTransactionIsolationLevel();
		if (currentIsolationLevel == null || currentIsolationLevel != definition.getIsolationLevel()) {
			throw new IllegalTransactionStateException("Participating transaction with definition [" +
					definition + "] specifies isolation level which is incompatible with existing transaction: " +
					(currentIsolationLevel != null ?
							DefaultTransactionDefinition.getIsolationLevelName(currentIsolationLevel) :
							"(unknown)"));
		}
	}
	if (!definition.isReadOnly()) {
		if (TransactionSynchronizationManager.isCurrentTransactionReadOnly()) {
			throw new IllegalTransactionStateException("Participating transaction with definition [" +
					definition + "] is not marked as read-only but existing transaction is");
		}
	}
}
```

## 实现者写什么

只写声明：`@Transactional(propagation = Propagation.MANDATORY)`。需要兼容性校验时，在事务管理器上打开开关。

不用注解时，可以靠现成调用的断言。例如登记提交回调：

<!-- src: spring-tx/src/main/java/org/springframework/transaction/support/TransactionSynchronizationManager.java:325-330 -->
```java
Assert.notNull(synchronization, "TransactionSynchronization must not be null");
Set<TransactionSynchronization> synchs = synchronizations.get();
if (synchs == null) {
	throw new IllegalStateException("Transaction synchronization is not active");
}
synchs.add(synchronization);
```

它查的是「同步是否激活」，不等于「有实际事务」。要问后者，用 `isActualTransactionActive()`。

## 写错了谁来拦

运行时抛 `IllegalTransactionStateException`。编译期和启动期都不查。下面几种会**静默不查**：

| 写错 | 结果 |
|---|---|
| 同一个类里自己调自己 | 默认代理模式下不经过代理，声明无效 |
| AspectJ 织入方式下，切面没配事务管理器 | 跳过检查，只打 debug 日志（按代码推断） |
| 直接 `new` 出对象调用 | 没有代理，不查 |

拿到的事务管理器为 `null` 时走这段。注解代理方式下没有事务管理器 Bean 不会静默，第一次调用就抛 `NoSuchBeanDefinitionException`。

<!-- src: spring-tx/src/main/java/org/springframework/transaction/interceptor/TransactionAspectSupport.java:614-625 -->
```java
TransactionStatus status = null;
if (txAttr != null) {
	if (tm != null) {
		status = tm.getTransaction(txAttr);
	}
	else {
		if (logger.isDebugEnabled()) {
			logger.debug("Skipping transactional joinpoint [" + joinpointIdentification +
					"] because no transaction manager has been configured");
		}
	}
}
```

推断：在提交后回调里调 `MANDATORY` 方法，原事务资源还绑着，检查可能通过，但写入不会再提交。

## 照着写

### 规则

1. 只能当子步骤的写操作声明 `MANDATORY`，单独调用当场抛错。检查：事务外调一次，必须抛异常。
2. 远程支付这类慢调用声明 `NEVER`。检查：事务里调一次，必须抛异常。
3. 接口上每个方法都要有声明，漏一个就启动失败。检查：删掉一个注解，装配抛异常。
4. 带声明的对象只把代理交出去；方法之间要经注入的引用调用，不在类里 `this.` 调。检查：实现类里没有对带声明方法的自调用。
5. 里层抛过错，外层就算接住了异常也不能提交。检查：接住里层异常后，事务仍然回滚。
6. 提交后的动作里要写库，另开新事务（`REQUIRES_NEW`），不能沿用 `MANDATORY`。检查：提交后动作里调 `MANDATORY` 方法会抛错。
7. 装配完跑一次自检：不在事务里调子步骤必须抛错，顺带证明代理生效。检查：启动日志前这一步不能被删。

### 骨架

示意，已编译，未运行（Java 21）。用 Spring 时第 1、2、6 条直接写 `@Transactional(propagation = …)`，下面是不带框架时的等价写法。

<!-- skel -->
```java
import java.lang.annotation.*;
import java.lang.reflect.*;
import java.util.*;

enum Propagation { REQUIRED, REQUIRES_NEW, MANDATORY, NEVER }
@Retention(RetentionPolicy.RUNTIME) @Target(ElementType.METHOD)
@interface TxRule { Propagation value(); }
interface Work { Object run() throws Throwable; }
final class TxState {
    boolean rollbackOnly;
    final List<String> writes = new ArrayList<>();
    final List<Runnable> afterCommit = new ArrayList<>();
}
final class Tx {
    private static final ThreadLocal<TxState> CURRENT = new ThreadLocal<>();
    static final List<String> DB = Collections.synchronizedList(new ArrayList<>());
    static TxState current() {
        TxState s = CURRENT.get();
        if (s == null) throw new IllegalStateException("当前没有事务");
        return s;
    }
    static Object run(Propagation p, String op, Work body) throws Throwable {
        TxState outer = CURRENT.get();
        // 规则 1：要求在事务里
        if (p == Propagation.MANDATORY && outer == null) throw new IllegalStateException(op + " 必须在事务里");
        // 规则 2：不许在事务里
        if (p == Propagation.NEVER) {
            if (outer != null) throw new IllegalStateException(op + " 不许在事务里");
            return body.run();
        }
        if (outer != null && p != Propagation.REQUIRES_NEW) {
            try { return body.run(); }
            // 规则 5：里层失败，整个事务只能回滚
            catch (Throwable e) { outer.rollbackOnly = true; throw e; }
        }
        TxState mine = new TxState();
        CURRENT.set(mine);
        try {
            Object result = body.run();
            if (mine.rollbackOnly) throw new IllegalStateException(op + " 里层失败过，事务已回滚");
            DB.addAll(mine.writes);
            CURRENT.remove();   // 提交后动作看不到旧事务
            for (Runnable hook : mine.afterCommit) {
                try { hook.run(); }
                catch (RuntimeException e) { System.err.println("提交后动作失败，待对账：" + e); }
            }
            return result;
        } finally {
            if (outer == null) CURRENT.remove(); else CURRENT.set(outer);
        }
    }
    static <T> T wrap(Class<T> api, T target) {
        for (Method m : api.getMethods())
            // 规则 3：漏声明启动失败
            if (!m.isAnnotationPresent(TxRule.class))
                throw new IllegalStateException(api.getSimpleName() + "." + m.getName() + " 没有声明事务前提");
        InvocationHandler h = (proxy, m, args) -> {
            if (m.getDeclaringClass() == Object.class) return m.invoke(target, args);
            return run(m.getAnnotation(TxRule.class).value(), m.getName(), () -> {
                try { return m.invoke(target, args); }
                catch (InvocationTargetException e) { throw e.getCause(); }
            });
        };
        return api.cast(Proxy.newProxyInstance(api.getClassLoader(), new Class<?>[] {api}, h));
    }
}
interface Inventory { @TxRule(Propagation.MANDATORY) void deduct(String orderId, String sku, int n); }
interface PayGateway { @TxRule(Propagation.NEVER) void charge(String idempotencyKey, long cents); }
// 规则 6：提交后写库用 REQUIRES_NEW
interface PayLog { @TxRule(Propagation.REQUIRES_NEW) void charged(String orderId); }
interface Orders { @TxRule(Propagation.REQUIRED) void place(String orderId, String sku, int n, long cents); }
final class OrderService implements Orders {
    private final Inventory inventory;
    private final PayGateway gateway;
    private final PayLog payLog;
    // 规则 4：拿到的都是代理
    OrderService(Inventory i, PayGateway g, PayLog l) { inventory = i; gateway = g; payLog = l; }
    public void place(String orderId, String sku, int n, long cents) {
        if (orderId == null || sku == null || n <= 0 || cents <= 0) throw new IllegalArgumentException("订单参数不对");
        Tx.current().writes.add("order " + orderId);
        inventory.deduct(orderId, sku, n);
        Tx.current().afterCommit.add(() -> {
            gateway.charge(orderId, cents);
            payLog.charged(orderId);
        });
    }
}
final class App {
    static Orders assemble() {
        Inventory inv = Tx.wrap(Inventory.class, (o, sku, n) -> Tx.current().writes.add("stock " + sku + " -" + n));
        PayGateway gw = Tx.wrap(PayGateway.class, (key, cents) -> System.out.println("扣款 " + key));
        PayLog log = Tx.wrap(PayLog.class, o -> Tx.current().writes.add("paid " + o));
        // 规则 7：自检，代理没生效就启动失败
        boolean rejected = false;
        try { inv.deduct("probe", "probe", 1); }
        // 要认准是前提检查抛的：没套代理时 Tx.current() 也抛 IllegalStateException
        catch (IllegalStateException e) { rejected = e.getMessage().endsWith("必须在事务里"); }
        if (!rejected) throw new IllegalStateException("事务前提检查没有生效");
        return Tx.wrap(Orders.class, new OrderService(inv, gw, log));
    }
}
```

### 边界情况

- 空输入或 null：`place` 开头拒绝，事务里什么都没写。
- 重复或重入：嵌套调用加入同一事务；同一订单重复提交骨架没有处理，业务里要加订单号唯一约束。
- 并发：事务状态按线程隔离。换线程执行的步骤看不到事务，`MANDATORY` 会抛错；库存并发扣减要靠数据库条件更新。
- 失败或结果不明：提交前抛错全部回滚。提交后扣款失败只打日志，业务里要落一张待办表再对账；扣款用订单号做幂等键。
- 数量或时间上限：骨架没有处理事务超时，业务里要在事务管理器上设。
- 长时间运行：线程变量在 `finally` 里清掉，线程池复用不串。

### 和规格卡不一样的地方

- 规格卡要求引擎把类型凭证传给扩展点；这里是线程变量加进门检查。扩展点由别人写、签名能改时听规格卡；项目本来用 Spring 事务时照本页，理由是事务由框架开和查，再造凭证是两套东西。
- 规格卡要求一张契约表，构建时核对；本页的注解就是那张表，只查“有没有声明”。要核对每个扩展点的完整前提（锁、能否阻塞），听规格卡。
- 只有运行期检查：绕过代理（`new` 出来直接调、类内自调用）就没有检查。测试里要覆盖，这点听规格卡的验收办法。
