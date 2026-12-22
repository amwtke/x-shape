# 声明「必须在事务里」（`Propagation.MANDATORY` / `NEVER`）

[← 返回](README.md) · [规格卡](../../../shapes/S31-context-contract.md) · 实例 `Z16-18`，贴合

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

规则：

1. 只能当子步骤的写操作标 `MANDATORY`。
2. 远程调用、长耗时操作标 `NEVER`。
3. 带声明的方法放在单独的类里，经注入的引用调用。
4. 每个声明配一个「违反即抛错」的测试，顺带证明代理生效。
5. 提交后回调里要写库，用 `REQUIRES_NEW`。

示意，已编译，未运行（Java）：

```text
final class Tx {
    private static final ThreadLocal<Boolean> ACTIVE = ThreadLocal.withInitial(() -> false);

    static <T> T inTransaction(Supplier<T> work) {
        if (ACTIVE.get()) return work.get();
        ACTIVE.set(true);
        try { return work.get(); }
        finally { ACTIVE.set(false); }
    }

    static void requireActive(String op) {
        if (!ACTIVE.get()) throw new IllegalStateException(op + " 必须在事务里");
    }

    static void requireNone(String op) {
        if (ACTIVE.get()) throw new IllegalStateException(op + " 不许在事务里");
    }
}

final class Inventory {
    void deduct(String sku, int n) {
        Tx.requireActive("deduct");
        // 扣减
    }
}
```

和规格卡不一样的地方：

- 只有运行期检查，没有静态工具。
- 检查靠代理进门时做，不是写在方法体里，绕过代理就没有。
