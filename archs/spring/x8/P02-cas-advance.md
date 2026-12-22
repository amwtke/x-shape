# 用 CAS 推进提交状态（AbstractServerHttpResponse）

[← 返回](README.md) · [规格卡](../../../shapes/examples/P02-statemachine.md) · 实例 `Z23-15`，部分（手写流转，没有声明的转移图）

## 什么时候照它写

有一个「过了就回不了头」的点：只许一个人做，过点之后数据只读，做砸了还能再试。
业务例子：订单结算单提交，并发点两次只能提交一次；提交后金额不可改；提交前校验失败可以重交。
别用：状态超过五六个、分支多时，手写 CAS 会看不清，用规格卡的状态机。

## 框架固定的流程

四个状态，一个原子引用。

<!-- src: spring-web/src/main/java/org/springframework/http/server/reactive/AbstractServerHttpResponse.java:47-47 -->
```java
private enum State {NEW, COMMITTING, COMMIT_ACTION_FAILED, COMMITTED}
```

提交时先抢状态。`NEW` 抢到才跑提交前动作；动作失败退到 `COMMIT_ACTION_FAILED`。

<!-- src: spring-web/src/main/java/org/springframework/http/server/reactive/AbstractServerHttpResponse.java:218-235 -->
```java
protected Mono<Void> doCommit(@Nullable Supplier<? extends Mono<Void>> writeAction) {
	Flux<Void> allActions = Flux.empty();
	if (this.state.compareAndSet(State.NEW, State.COMMITTING)) {
		if (!this.commitActions.isEmpty()) {
			allActions = Flux.concat(Flux.fromIterable(this.commitActions).map(Supplier::get))
					.doOnError(ex -> {
						if (this.state.compareAndSet(State.COMMITTING, State.COMMIT_ACTION_FAILED)) {
							getHeaders().clearContentHeaders();
						}
					});
		}
	}
	else if (this.state.compareAndSet(State.COMMIT_ACTION_FAILED, State.COMMITTING)) {
		// Skip commit actions
	}
	else {
		return Mono.empty();
	}
```

抢到之后写状态码、头、Cookie，最后置 `COMMITTED`，再写正文。

<!-- src: spring-web/src/main/java/org/springframework/http/server/reactive/AbstractServerHttpResponse.java:237-248 -->
```java
allActions = allActions.concatWith(Mono.fromRunnable(() -> {
	applyStatusCode();
	applyHeaders();
	applyCookies();
	this.state.set(State.COMMITTED);
}));

if (writeAction != null) {
	allActions = allActions.concatWith(writeAction.get());
}

return allActions.then();
```

## 实现者写什么

服务器适配类只实现「写到底层」的几个方法，不碰状态。

<!-- src: spring-web/src/main/java/org/springframework/http/server/reactive/AbstractServerHttpResponse.java:264-268 -->
```java
/**
 * Write the status code to the underlying response.
 * This method is called once only.
 */
protected abstract void applyStatusCode();
```

## 写错了谁来拦

提交后改状态码返回 `false`，加 Cookie 抛异常，头变成只读。

<!-- src: spring-web/src/main/java/org/springframework/http/server/reactive/AbstractServerHttpResponse.java:84-91 -->
```java
public boolean setStatusCode(@Nullable HttpStatusCode status) {
	if (this.state.get() == State.COMMITTED) {
		return false;
	}
	else {
		this.statusCode = status;
		return true;
	}
```

<!-- src: spring-web/src/main/java/org/springframework/http/server/reactive/AbstractServerHttpResponse.java:128-134 -->
```java
if (this.state.get() == State.COMMITTED) {
	throw new IllegalStateException("Can't add the cookie " + cookie +
			"because the HTTP response has already been committed");
}
else {
	getCookies().add(cookie.getName(), cookie);
}
```

框架的坑：

- 抢输的调用返回 `Mono.empty()`，看起来成功了，传进来的正文没有被写。
- `setStatusCode` 返回的 `false` 很容易没人看。
- CAS 发生在调用 `doCommit` 时，不是订阅时。`setComplete()` 拿到返回值不订阅，状态就停在 `COMMITTING`（按代码推断）。
- `apply*` 抛错时没有回退分支，状态同样停在 `COMMITTING`（按代码推断）。
- `COMMITTING` 期间状态码和头仍可改（这是有意的，给提交前动作用）。

## 照着写

规则：

1. 抢不到提交权要返回明确结果（`ALREADY`），不能和成功一样。
2. 过了提交点，所有写入口抛异常，不要只返回 `false`。
3. 提交中的每条失败路径都把状态退回可重试的状态。能查：没有路径停在提交中。
4. 外部副作用发出之后的失败不许退回，记为待核对。
5. 状态只用 `compareAndSet` 或提交者自己写。

示意，已编译，未运行（Java）：

```text
final class Settlement {
    enum State { NEW, COMMITTING, FAILED, COMMITTED }
    enum Outcome { DONE, ALREADY }

    private final AtomicReference<State> state = new AtomicReference<>(State.NEW);
    private long amount;

    synchronized void setAmount(long v) {
        if (state.get() != State.NEW && state.get() != State.FAILED) {
            throw new IllegalStateException("结算单已在提交，金额不可改");
        }
        amount = v;
    }

    Outcome commit(LongConsumer validate, LongConsumer save) {
        synchronized (this) {
            if (!state.compareAndSet(State.NEW, State.COMMITTING)
                    && !state.compareAndSet(State.FAILED, State.COMMITTING)) return Outcome.ALREADY;
        }
        State next = State.FAILED;
        try {
            validate.accept(amount);
            save.accept(amount);
            next = State.COMMITTED;
        }
        finally { state.set(next); }
        return Outcome.DONE;
    }
}
```

骨架里 `save` 假定是一个本地事务：抛错等于没写。调远程，或者连提交成没成功都说不准时，按规则 4 处理，不能退回 `FAILED`。

和规格卡不一样的地方：

- 转移写在 `compareAndSet` 分支里，没有可枚举的表，也没有定义期检查。
- 重试时跳过提交前动作（230-231 行）；业务骨架里我让校验每次都跑。
- 非法操作有的返回 `false`、有的抛异常、有的返回空，不统一。
