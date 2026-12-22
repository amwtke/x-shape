# 发响应头之前统一补做（`beforeCommit`）

[← 返回](README.md) · [规格卡](../../../shapes/S19-settle-at-boundary.md) · 实例 `Z23-14`，贴合

## 什么时候照它写

多处代码都想在结果「定稿发出」前最后改一次。先各自登记，由唯一的提交点按登记顺序做完，再发出。

例子：审批单提交前，依次盖流水号、写操作痕迹、保存会话。全部成功才对外发送。

什么时候别用：动作必须无论成败都执行（释放资源、记停表）。这里前一个失败，后面的全跳过。

## 框架固定的流程

登记只是入列：

<!-- src: spring-web/src/main/java/org/springframework/http/server/reactive/AbstractServerHttpResponse.java:145-148 -->
```java
@Override
public void beforeCommit(Supplier<? extends Mono<Void>> action) {
	this.commitActions.add(action);
}
```

提交点：

<!-- src: spring-web/src/main/java/org/springframework/http/server/reactive/AbstractServerHttpResponse.java:218-249 -->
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
}
```

读法：

- 状态机 `NEW → COMMITTING → COMMITTED`，用 CAS 保证只提交一次。
- 动作用 `concat` 串行。全部成功才写状态码、响应头、Cookie，再写正文。
- **任一动作出错，后面的动作全部跳过**，状态记 `COMMIT_ACTION_FAILED`。
- 重新提交（例如写错误页）时**所有动作都不再执行**。排在后面、从没跑过的也不会跑。

## 实现者写什么

登记一个返回 `Mono` 的动作。会话管理器是这样用的：

<!-- src: spring-web/src/main/java/org/springframework/web/server/session/DefaultWebSessionManager.java:74-78 -->
```java
public Mono<WebSession> getSession(ServerWebExchange exchange) {
	return Mono.defer(() -> retrieveSession(exchange)
			.switchIfEmpty(createWebSession())
			.doOnNext(session -> exchange.getResponse().beforeCommit(() -> save(exchange, session))));
}
```

## 写错了谁来拦

没有检查，只有约定。

| 写错 | 结果 |
|---|---|
| 提交后才登记 | 照样入列，永远不执行，不报错 |
| 某个动作抛错 | 后面的（可能包括会话保存）跳过；清掉内容头 |
| 动作返回永不结束的 `Mono` | 响应一直发不出去 |
| 调 `setComplete()` 却不订阅返回值 | 调用时状态已变为 `COMMITTING`，之后的提交返回空（按代码推断） |
| 动作执行中途被取消 | 状态停在 `COMMITTING`，不能再提交（按代码推断） |

加 Cookie 是少数会拦的：

<!-- src: spring-web/src/main/java/org/springframework/http/server/reactive/AbstractServerHttpResponse.java:128-131 -->
```java
if (this.state.get() == State.COMMITTED) {
	throw new IllegalStateException("Can't add the cookie " + cookie +
			"because the HTTP response has already been committed");
}
```

## 照着写

规则：

1. 登记动作放在请求处理早期。任何写正文的调用之后不再登记。
2. 可以失败但不该拖累别人的动作，自己吞掉错误并记录。
3. 必须执行的清理不放这里，放在结束回调里。
4. 不依赖别的动作先跑。要依赖就合成一个动作。
5. 返回的 `Mono` 一律接回调用链，并设超时。

示意，已编译，未运行（Java）：

```text
final class Submission {
    private final List<Runnable> beforeSend = new ArrayList<>();
    private boolean sealed;

    synchronized void beforeSend(Runnable action) {
        if (sealed) throw new IllegalStateException("已提交，不能再登记");
        beforeSend.add(action);
    }

    synchronized void send(Runnable transmit) {
        if (sealed) throw new IllegalStateException("重复提交");
        sealed = true;
        for (Runnable action : beforeSend) {
            action.run();
        }
        transmit.run();
    }

    static Runnable bestEffort(Runnable action, Consumer<RuntimeException> log) {
        return () -> {
            try { action.run(); }
            catch (RuntimeException ex) { log.accept(ex); }
        };
    }
}
```

和规格卡不一样的地方：

- 账本不封口：提交后登记不报错。上面骨架改成了报错。
- 失败后不续做、不重试剩余动作。
- 提交点由第一次写正文或 `setComplete` 触发，不是单独的调用。
