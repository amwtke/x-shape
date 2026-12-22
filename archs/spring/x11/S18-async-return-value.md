# 返回值是异步的，完成后再处理（`AsyncHandlerMethodReturnValueHandler`）

[← 返回](README.md) · [规格卡](../../../shapes/S18-request-completion.md) · 实例 `Z19-19`，贴合

## 什么时候照它写

处理方法有时同步返回值，有时返回「将来才有的值」，两种要走同一套后续处理。框架认出异步值，挂一个完成回调，成功和失败各有固定去处。

例子：订单消息的处理方法返回 `CompletableFuture<审批结果>`，完成后回发给下单方；失败走同一套异常处理方法。

什么时候别用：需要超时、取消，或要保证消息按顺序处理完。这套流程都不管。

## 框架固定的流程

调用处理方法后分两路：

<!-- src: spring-messaging/src/main/java/org/springframework/messaging/handler/invocation/AbstractMethodMessageHandler.java:549-571 -->
```java
	Object returnValue = invocable.invoke(message);
	MethodParameter returnType = handlerMethod.getReturnType();
	if (void.class == returnType.getParameterType()) {
		return;
	}
	if (returnValue != null && this.returnValueHandlers.isAsyncReturnValue(returnValue, returnType)) {
		CompletableFuture<?> future = this.returnValueHandlers.toCompletableFuture(returnValue, returnType);
		if (future != null) {
			future.whenComplete(new ReturnValueCallback(invocable, message));
		}
	}
	else {
		this.returnValueHandlers.handleReturnValue(returnValue, returnType, message);
	}
}
catch (Exception ex) {
	processHandlerMethodException(handlerMethod, ex, message);
}
catch (Throwable ex) {
	Exception handlingException =
			new MessageHandlingException(message, "Unexpected handler method invocation error", ex);
	processHandlerMethodException(handlerMethod, handlingException, message);
}
```

完成回调：

<!-- src: spring-messaging/src/main/java/org/springframework/messaging/handler/invocation/AbstractMethodMessageHandler.java:699-718 -->
```java
public void accept(@Nullable Object result, @Nullable Throwable ex) {
	if (result != null) {
		try {
			MethodParameter returnType = this.handlerMethod.getAsyncReturnValueType(result);
			returnValueHandlers.handleReturnValue(result, returnType, this.message);
		}
		catch (Throwable throwable) {
			handleFailure(throwable);
		}
	}
	else if (ex != null) {
		handleFailure(ex);
	}
}

private void handleFailure(Throwable throwable) {
	Exception cause = (throwable instanceof Exception exception ? exception :
			new IllegalStateException(throwable));
	processHandlerMethodException(this.handlerMethod, cause, this.message);
}
```

读法：

- 有值：按**实际值的类型**再走一遍返回值处理器链。
- 处理值时抛错、或 future 失败：都进异常处理方法。非 `Exception` 的包成 `IllegalStateException`。
- 值和异常都是 `null`：什么都不做。
- future 永不完成：回调永不执行，没有超时。

## 实现者写什么

实现两个方法：认不认得、怎么转成 `CompletableFuture`。框架自带的实现：

<!-- src: spring-messaging/src/main/java/org/springframework/messaging/handler/invocation/CompletableFutureReturnValueHandler.java:23-31 -->
```java
@Override
public boolean supportsReturnType(MethodParameter returnType) {
	return CompletionStage.class.isAssignableFrom(returnType.getParameterType());
}

@Override
public CompletableFuture<?> toCompletableFuture(Object returnValue, MethodParameter returnType) {
	return ((CompletionStage<?>) returnValue).toCompletableFuture();
}
```

公共基类默认「我认得的都是异步值」，同步入口直接抛错：

<!-- src: spring-messaging/src/main/java/org/springframework/messaging/handler/invocation/AbstractAsyncReturnValueHandler.java:22-31 -->
```java
@Override
public boolean isAsyncReturnValue(Object returnValue, MethodParameter returnType) {
	return true;
}

@Override
public void handleReturnValue(@Nullable Object returnValue, MethodParameter returnType, Message<?> message) {
	// Should never be called since we return "true" from isAsyncReturnValue
	throw new IllegalStateException("Unexpected invocation");
}
```

响应式版本只把单值类型当异步值（`Flux` 这类多值类型不算）。

## 写错了谁来拦

编译器只管接口方法有没有实现。其余都是运行时，而且多半只剩一条日志。

| 写错 | 结果 |
|---|---|
| 声明返回 `CompletableFuture`，实际返回 `null` | 走同步入口，上面的基类抛 `IllegalStateException`，进异常处理方法 |
| 返回多值或无值的响应式类型（如 `Flux`、RxJava `Completable`） | 同样走到同步入口并抛错 |
| **异常处理方法**返回 future 或 `Mono` | 异常处理方法的返回值只走同步入口。抛错后只记 `Error while processing handler method exception` |
| 没有匹配的异常处理方法 | 只记 error 日志 |
| future 永不完成 | 无人发现 |

「异步异常可能是 `CompletionException` 包装」取决于 future 怎么完成的（推断）。异常处理里不要只用 `instanceof` 判断最外层。

## 照着写

规则：

1. 声明为异步返回的方法，任何分支都返回非空 future。没有结果就返回完成值为 `null` 的 future。
2. 异常处理方法只返回同步值或 `void`。
3. 返回前给 future 加超时，例如 `orTimeout`。
4. 多个结果先收成一个列表再返回。
5. 依赖「上一条处理完」的逻辑，不能靠「方法已经返回」来判断。

示意，已编译，未运行（Java）：

```text
final class ReplyDispatcher {
    private final Consumer<Object> send;
    private final Consumer<Throwable> onFailure;

    ReplyDispatcher(Consumer<Object> send, Consumer<Throwable> onFailure) {
        this.send = send;
        this.onFailure = onFailure;
    }

    void dispatch(Supplier<Object> handler) {
        try {
            Object value = handler.get();
            if (value instanceof CompletionStage<?> stage) {
                stage.toCompletableFuture().orTimeout(30, TimeUnit.SECONDS).whenComplete((v, ex) -> {
                    if (ex != null) onFailure.accept(ex);
                    else if (v != null) deliver(v);
                });
            } else if (value != null) {
                deliver(value);
            }
        } catch (RuntimeException ex) { onFailure.accept(ex); }
    }

    private void deliver(Object v) {
        try { send.accept(v); }
        catch (RuntimeException ex) { onFailure.accept(ex); }
    }
}
```

和规格卡不一样的地方：

- 没有请求对象，回调直接挂在返回的 future 上。不是恰好一次，是最多一次：`CompletableFuture` 只完成一次，永不完成就不回调。
- 没有取消和超时。
- 没有提交前检查：异步值一旦交出，出错只能走完成回调。
