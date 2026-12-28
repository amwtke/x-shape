# 返回值是异步的，完成后再处理（`AsyncHandlerMethodReturnValueHandler`）

[← 返回](README.md) · [规格卡](../../../shapes/S18-request-completion.md) · 实例 `Z19-19`，贴合 · [直接看「照着写」](#照着写)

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

### 规则

1. 异步处理方法任何分支都返回非空 future；没有要回的内容，让 future 的值为 `null`。检查：返回 `null` 本身按失败处理。
2. 异常处理只返回同步值。检查：它的返回类型是 `String`，不是 future。
3. 每个 future 加超时；超时回「处理中」，不回「失败」。检查：超时回复让对方按单号查。
4. 每条消息只回一次：成功、失败、超时三选一。检查：回复只从一个出口发。
5. 「上一条处理完」以返回的完成信号为准，不以方法返回为准。检查：确认消息写在完成回调里。
6. 在途数量有上限，满了就拒收。检查：第 N+1 条得到拒绝。
7. 回复发不出去要落死信。检查：发送抛错后能查到这条。

### 骨架

示意，已编译，未运行（Java 21）。

<!-- skel -->
```java
import java.util.*;
import java.util.concurrent.*;

enum MessageType { SUBMIT_ORDER, CANCEL_ORDER }
record OrderMessage(MessageType type, String orderId) {}
interface Handler { CompletionStage<String> handle(OrderMessage message); }
interface ErrorHandler { String onError(OrderMessage message, Throwable error); }   // 规则 2：同步值
interface Replier { void reply(String orderId, String body); }
interface DeadLetters { void save(String orderId, String body, String cause); }

final class ReplyDispatcher {
    private static final System.Logger LOG = System.getLogger("reply");
    private final Map<MessageType, Handler> handlers;
    private final ErrorHandler errors;
    private final Replier replier;
    private final DeadLetters dead;
    private final Semaphore inFlight;
    private final long timeoutSeconds;

    ReplyDispatcher(Map<MessageType, Handler> handlers, ErrorHandler errors, Replier replier,
            DeadLetters dead, int maxInFlight, long timeoutSeconds) {
        for (MessageType type : MessageType.values()) {
            if (handlers.get(type) == null) throw new IllegalStateException("缺处理方法: " + type);
        }
        this.handlers = Map.copyOf(handlers);
        this.errors = errors;
        this.replier = replier;
        this.dead = dead;
        this.inFlight = new Semaphore(maxInFlight);
        this.timeoutSeconds = timeoutSeconds;
    }

    CompletionStage<Void> dispatch(OrderMessage message) {
        // 规则 6
        if (!inFlight.tryAcquire()) return CompletableFuture.failedFuture(new RejectedExecutionException("在途已满"));
        CompletableFuture<String> result;
        try {
            CompletionStage<String> stage = handlers.get(message.type()).handle(message);
            if (stage == null) throw new IllegalStateException("处理方法返回了 null");   // 规则 1
            result = stage.toCompletableFuture().copy();       // 超时不改动业务自己的 future
        } catch (RuntimeException | Error ex) {                // Error 漏掉的话在途名额永远不还
            result = CompletableFuture.failedFuture(ex);
        }
        return result.orTimeout(timeoutSeconds, TimeUnit.SECONDS)   // 规则 3
                // 超时发生在 JDK 全局唯一的定时线程上，回复会阻塞，要换线程
                .<Void>handleAsync((body, error) -> {
                    // 规则 4：唯一的回复出口
                    String reply = error == null ? body : failureBody(message, error);
                    if (reply != null) send(message.orderId(), reply);
                    return null;
                })
                .whenComplete((x, ex) -> inFlight.release());
    }

    private String failureBody(OrderMessage message, Throwable error) {
        Throwable cause = error instanceof CompletionException && error.getCause() != null ? error.getCause() : error;
        if (cause instanceof TimeoutException) return "PROCESSING";    // 规则 3：结果不明
        try { return errors.onError(message, cause); }
        catch (RuntimeException ex) {
            LOG.log(System.Logger.Level.ERROR, "异常处理方法也失败了 " + message, ex);
            return "ERROR";
        }
    }

    private void send(String orderId, String body) {
        try { replier.reply(orderId, body); }
        catch (RuntimeException ex) {
            try { dead.save(orderId, body, ex.toString()); }           // 规则 7
            catch (RuntimeException again) {
                LOG.log(System.Logger.Level.ERROR, "回复和死信都失败 " + orderId + " " + body, again);
                throw again;                                           // 不能确认，让队列重投
            }
        }
    }
}

interface Acker { void ack(); void nack(); }
interface Approvals { CompletionStage<String> submit(String orderId); CompletionStage<String> cancel(String orderId); }
final class OrderListener {                              // 装配和调用方
    private final ReplyDispatcher dispatcher;
    OrderListener(Approvals approvals, Replier replier, DeadLetters dead) {
        Map<MessageType, Handler> handlers = Map.of(
                MessageType.SUBMIT_ORDER, m -> approvals.submit(m.orderId()),
                MessageType.CANCEL_ORDER, m -> approvals.cancel(m.orderId()));
        this.dispatcher = new ReplyDispatcher(handlers, (m, e) -> "REJECTED", replier, dead, 100, 30);
    }
    void onMessage(OrderMessage message, Acker acker) {
        dispatcher.dispatch(message).whenComplete((x, ex) -> {   // 规则 5
            if (ex == null) acker.ack(); else acker.nack();
        });
    }
}
```

### 边界情况

- future 的值是 `null`：不回复，照样确认。
- 重复投递：骨架不去重，`Approvals` 要按单号幂等。
- 超时：业务仍可能做完，迟到结果被丢掉；结论要由处理方法自己落库，供按单号查。
- 数量上限：见规则 6。超时后名额立刻放掉，底层实际在跑的可能多于上限。
- 长时间运行：超过超时时间的任务改用「返回任务号、稍后查」。
- 进程停机：骨架没有处理，业务里要停收后等在途归零。

### 和规格卡不一样的地方

- 规格卡要求完成回调恰好一次、超时和取消要声明。框架没有超时，future 永不完成就永不回调。听规格卡，所以骨架加了超时。
- 规格卡要求能取消。框架和骨架都没有取消；需要时听规格卡另加。
- 规格卡要求提交失败只抛异常、不回调。框架和骨架都把同步抛错也转给异常处理方法，让对方总能收到回复，**这里照本页**。
- 规格卡现在要求超时记「未知」的接查单请求，迟到结果要落记录（R10、硬规则 10）。这里超时只回 `PROCESSING`，迟到结果丢掉。听规格卡：处理方法自己把结论落库，另接查单查到有结论为止；骨架没有做。
