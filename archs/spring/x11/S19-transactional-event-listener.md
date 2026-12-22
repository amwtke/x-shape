# 事件等事务有了结果再处理（`@TransactionalEventListener`）

[← 返回](README.md) · [规格卡](../../../shapes/S19-settle-at-boundary.md) · 实例 `Z16-12`，贴合

## 什么时候照它写

业务里发一个事件，处理动作要等事务到某个点才做。发布方不知道谁在听，监听方只声明阶段。

例子：订单落库并提交后发短信；提交前写审计行；回滚后释放预占库存。

什么时候别用：动作**必须**成功（发账、扣款通知）。提交后失败只记日志、不重试，要改用发件箱表。

## 框架固定的流程

收到事件时，有实际事务才登记：

<!-- src: spring-tx/src/main/java/org/springframework/transaction/event/TransactionalApplicationListenerSynchronization.java:68-73 -->
```java
if (org.springframework.transaction.support.TransactionSynchronizationManager.isSynchronizationActive() &&
		org.springframework.transaction.support.TransactionSynchronizationManager.isActualTransactionActive()) {
	org.springframework.transaction.support.TransactionSynchronizationManager.registerSynchronization(
			new PlatformSynchronization<>(event, listener, callbacks));
	return true;
}
```

到点执行。注意 `AFTER_COMMIT` 挂在 `afterCompletion` 上：

<!-- src: spring-tx/src/main/java/org/springframework/transaction/event/TransactionalApplicationListenerSynchronization.java:96-115 -->
```java
@Override
public void beforeCommit(boolean readOnly) {
	if (getTransactionPhase() == TransactionPhase.BEFORE_COMMIT) {
		processEventWithCallbacks();
	}
}

@Override
public void afterCompletion(int status) {
	TransactionPhase phase = getTransactionPhase();
	if (phase == TransactionPhase.AFTER_COMMIT && status == STATUS_COMMITTED) {
		processEventWithCallbacks();
	}
	else if (phase == TransactionPhase.AFTER_ROLLBACK && status == STATUS_ROLLED_BACK) {
		processEventWithCallbacks();
	}
	else if (phase == TransactionPhase.AFTER_COMPLETION) {
		processEventWithCallbacks();
	}
}
```

`beforeCommit` 在 `triggerBeforeCommit` 里逐个调用，没有 `try`。`afterCompletion` 则逐个包了 `try`：

<!-- src: spring-tx/src/main/java/org/springframework/transaction/support/TransactionSynchronizationUtils.java:188-197 -->
```java
if (synchronizations != null) {
	for (TransactionSynchronization synchronization : synchronizations) {
		try {
			synchronization.afterCompletion(completionStatus);
		}
		catch (Throwable ex) {
			logger.error("TransactionSynchronization.afterCompletion threw exception", ex);
		}
	}
}
```

### 各阶段抛异常后，其余还做不做

| 抛错的阶段 | 同阶段后面的 | 事务 | 别的阶段 | 调用方看到 |
|---|---|---|---|---|
| `BEFORE_COMMIT` | **不做** | 回滚 | `AFTER_ROLLBACK`、`AFTER_COMPLETION` 做；`AFTER_COMMIT` 不做 | 异常 |
| `AFTER_COMMIT` | 做 | 已提交 | `AFTER_COMPLETION` 做 | 无，只记 error 日志 |
| `AFTER_ROLLBACK` | 做 | 已回滚 | `AFTER_COMPLETION` 做 | 这个异常看不到 |
| `AFTER_COMPLETION` | 做 | 不变 | 互不影响 | 这个异常看不到 |

`BEFORE_COMMIT` 抛错后的走向在这里：

<!-- src: spring-tx/src/main/java/org/springframework/transaction/support/AbstractPlatformTransactionManager.java:813-819 -->
```java
catch (RuntimeException | Error ex) {
	if (!beforeCompletionInvoked) {
		triggerBeforeCompletion(status);
	}
	doRollbackOnCommitException(status, ex);
	throw ex;
}
```

表里说的是线程绑定事务。响应式版的结构相同：`beforeCommit` 串行、出错即停，`afterCompletion` 用 `onErrorContinue`。

## 实现者写什么

线程绑定事务下，在方法上标阶段即可。响应式事务还要用 `TransactionalEventPublisher` 发布事件，直接 `publishEvent` 会被当成没有事务。没有事务时的行为由框架决定：

<!-- src: spring-tx/src/main/java/org/springframework/transaction/event/TransactionalApplicationListenerMethodAdapter.java:74-92 -->
```java
public void onApplicationEvent(ApplicationEvent event) {
	if (TransactionalApplicationListenerSynchronization.register(event, this, this.callbacks)) {
		if (logger.isDebugEnabled()) {
			logger.debug("Registered transaction synchronization for " + event);
		}
	}
	else if (isDefaultExecution()) {
		if (getTransactionPhase() == TransactionPhase.AFTER_ROLLBACK && logger.isWarnEnabled()) {
			logger.warn("Processing " + event + " as a fallback execution on AFTER_ROLLBACK phase");
		}
		processEvent(event);
	}
	else {
		// No transactional event execution at all
		if (logger.isDebugEnabled()) {
			logger.debug("No transaction is active - skipping " + event);
		}
	}
}
```

这条直接执行的路径不调 `SynchronizationCallback`。异常会直接抛给发布方。

## 写错了谁来拦

启动时只有一项检查：非 `BEFORE_COMMIT` 的监听者又标了 `@Transactional`。

<!-- src: spring-tx/src/main/java/org/springframework/transaction/annotation/RestrictedTransactionalEventListenerFactory.java:38-44 -->
```java
if (txAnn != null) {
	Propagation propagation = txAnn.propagation();
	if (propagation != Propagation.REQUIRES_NEW && propagation != Propagation.NOT_SUPPORTED) {
		throw new IllegalStateException("@TransactionalEventListener method must not be annotated with " +
				"@Transactional unless when declared as REQUIRES_NEW or NOT_SUPPORTED: " + method);
	}
}
```

它只在用 `@EnableTransactionManagement` 开启事务时装配；XML 的 `<tx:annotation-driven/>` 装的是不检查的版本。其余没人拦：

- 没有事务时默认丢弃事件，只打 debug 日志。
- 提交后写数据库，代码仍会「加入」原事务，但不会再提交。框架注释要求用 `REQUIRES_NEW`。

## 照着写

规则：

1. 「失败就不许提交」的放 `BEFORE_COMMIT`；其余放提交后。
2. 提交后的监听者自己捕获异常并落补偿记录。不要指望调用方发现。
3. 提交后要写库，标 `REQUIRES_NEW`。
4. 发布事件的方法必须在事务里。确实允许无事务时，显式写 `fallbackExecution = true`。
5. `BEFORE_COMMIT` 的监听者之间不要假设「都会执行」。

示意，已编译，未运行（Java）：

```text
final class Outcome {
    private final List<Runnable> beforeCommit = new ArrayList<>();
    private final List<Runnable> afterCommit = new ArrayList<>();
    private final List<Runnable> afterRollback = new ArrayList<>();

    void onBeforeCommit(Runnable a) { beforeCommit.add(a); }
    void onAfterCommit(Runnable a) { afterCommit.add(a); }
    void onAfterRollback(Runnable a) { afterRollback.add(a); }

    void run(Runnable work, Runnable commit, Runnable rollback) {
        try {
            work.run();
            beforeCommit.forEach(Runnable::run);
        } catch (RuntimeException | Error ex) {
            rollback.run();
            isolated(afterRollback);
            throw ex;
        }
        commit.run();              // 抛错时结果不明：不回滚，不跑回滚动作，留给核对
        isolated(afterCommit);
    }

    private void isolated(List<Runnable> actions) {
        for (Runnable a : actions) {
            try { a.run(); }
            catch (RuntimeException ex) { record(a, ex); }
        }
    }
    private void record(Runnable a, RuntimeException ex) { /* 写补偿表 */ }
}
```

和规格卡不一样的地方：

- 兑现点有四个可选，监听者用注解选。
- 账本不封口、没有重试：失败的动作记一条日志就没了。
- 没到边界（没有事务）时默认直接丢，不报错。
