# 每个状态只写它允许的动作（AbstractListenerReadPublisher）

[← 返回](README.md) · [规格卡](../../../shapes/examples/P02-statemachine.md) · 实例 `Z23-16`，部分（没有声明出来的转移图）

## 什么时候照它写

状态不多，但每个状态对同一个动作反应不同，而且有并发：回调线程和调用线程会同时推它。
业务例子：支付单「待支付、支付中、已完成」，对「发起支付」「渠道回调」「取消」各有各的反应。
别用：业务审批流这类要给人看图、要校验可达性的，用规格卡的声明式状态机。

## 框架固定的流程

事件进来，一律转给当前状态对象。

<!-- src: spring-web/src/main/java/org/springframework/http/server/reactive/AbstractListenerReadPublisher.java:265-265 -->
```java
state.get().request(AbstractListenerReadPublisher.this, n);
```

默认实现写在枚举上：订阅和要数据直接抛错。

<!-- src: spring-web/src/main/java/org/springframework/http/server/reactive/AbstractListenerReadPublisher.java:461-467 -->
```java
<T> void subscribe(AbstractListenerReadPublisher<T> publisher, Subscriber<? super T> subscriber) {
	throw new IllegalStateException(toString());
}

<T> void request(AbstractListenerReadPublisher<T> publisher, long n) {
	throw new IllegalStateException(toString());
}
```

默认实现里，取消、完成、出错这类终结事件用 CAS 推到终态；抢输了就交给新状态重新处理。

<!-- src: spring-web/src/main/java/org/springframework/http/server/reactive/AbstractListenerReadPublisher.java:469-480 -->
```java
<T> void cancel(AbstractListenerReadPublisher<T> publisher) {
	if (publisher.changeState(this, COMPLETED)) {
		publisher.discardData();
	}
	else {
		publisher.state.get().cancel(publisher);
	}
}

<T> void onDataAvailable(AbstractListenerReadPublisher<T> publisher) {
	// ignore
}
```

## 实现者写什么

每个状态只覆盖和默认不同的动作。`NO_DEMAND` 只改写 `request`，取消、完成、出错走默认实现：

<!-- src: spring-web/src/main/java/org/springframework/http/server/reactive/AbstractListenerReadPublisher.java:362-370 -->
```java
NO_DEMAND {
	@Override
	<T> void request(AbstractListenerReadPublisher<T> publisher, long n) {
		if (Operators.validate(n)) {
			Operators.addCap(DEMAND_FIELD_UPDATER, publisher, n);
			publisher.changeToDemandState(this);
		}
	}
},
```

`DEMAND` 收到「有数据」时先 CAS 占住 `READING`，占不到就什么都不做。

<!-- src: spring-web/src/main/java/org/springframework/http/server/reactive/AbstractListenerReadPublisher.java:383-391 -->
```java
<T> void onDataAvailable(AbstractListenerReadPublisher<T> publisher) {
	if (publisher.changeState(this, READING)) {
		try {
			boolean demandAvailable = publisher.readAndPublish();
			if (demandAvailable) {
				publisher.changeToDemandState(READING);
				publisher.handlePendingCompletionOrError();
			}
			else {
```

读的过程中到的完成和错误不当场处理，先记下，回到稳定状态再补。

<!-- src: spring-web/src/main/java/org/springframework/http/server/reactive/AbstractListenerReadPublisher.java:422-432 -->
```java
@Override
<T> void onAllDataRead(AbstractListenerReadPublisher<T> publisher) {
	publisher.completionPending = true;
	publisher.handlePendingCompletionOrError();
}

@Override
<T> void onError(AbstractListenerReadPublisher<T> publisher, Throwable ex) {
	publisher.errorPending = ex;
	publisher.handlePendingCompletionOrError();
}
```

## 写错了谁来拦

I/O 子类漏实现 `read` 等抽象方法，编译不过。非法的 `subscribe`、`request` 抛 `IllegalStateException`。

框架的坑：

- 默认实现并不一律拒绝：`onDataAvailable` 默认静默忽略；`COMPLETED` 对后来的要数据、取消、完成、出错也都忽略（442-459 行），只有再次订阅仍抛错。
- 转移写在各方法体里，没有地方能列出全部走法，漏一条边没有检查。
- `DEMAND` 里只捕获 `IOException`（404 行）。读或下游抛运行时异常时，状态可能停在 `READING`（推断）。

## 照着写

规则：

1. 默认实现全部抛错；允许忽略的动作逐个显式写出，并记日志。
2. 换状态只走一个 CAS 方法，禁止直接赋值。能查：搜索状态字段的写入点只有一处。
3. CAS 失败必须有下文：重读状态再分派，或明确返回「未生效」。
4. 进了处理中状态，确定没做成的要退回；超时这类结果不确定的留在处理中，等回调或核对。
5. 处理中到达的终结事件不能丢：记下来离开时补做，或直接抛错让对方重试。

示意，已编译，未运行（Java）：

```text
enum PayState {
    UNPAID {
        @Override void pay(Payment p) {
            if (!p.move(this, PAYING)) { p.current().pay(p); return; }
            try { p.callChannel(); }
            catch (NotSentException e) { p.move(PAYING, UNPAID); throw e; }
        }
        @Override void cancel(Payment p) {
            if (!p.move(this, CLOSED)) p.current().cancel(p);
        }
    },
    PAYING {
        @Override void paid(Payment p) {
            if (!p.move(this, CLOSED)) p.current().paid(p);
        }
    },
    CLOSED;

    void pay(Payment p)    { throw new IllegalStateException(this + " 不能支付"); }
    void cancel(Payment p) { throw new IllegalStateException(this + " 不能取消"); }
    void paid(Payment p)   { throw new IllegalStateException(this + " 不能记账"); }
}
class NotSentException extends RuntimeException { }  // 只在确定渠道没收到时抛
abstract class Payment {
    private final AtomicReference<PayState> state = new AtomicReference<>(PayState.UNPAID);
    PayState current() { return state.get(); }
    boolean move(PayState from, PayState to) { return state.compareAndSet(from, to); }
    abstract void callChannel();
}
```

和规格卡不一样的地方：

- 没有转移表和 `build()` 时的检查，规则分散在枚举常量里。
- 没有守卫、动作、监听者这些分开的位置，全写在状态方法里。
- 状态在内存里靠 CAS。业务落库时要换成带旧状态条件的更新语句。
