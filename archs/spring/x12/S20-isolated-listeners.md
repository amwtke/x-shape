# 通知时一个出错不连累别人（ApplicationContextFailureProcessor）

[← 返回](README.md) · [规格卡](../../../shapes/S20-notifier-chain.md) · 实例 `Z30-18`，贴合

## 什么时候照它写

要通知好几家，每一家都是「顺手做点事」，谁坏了都不该影响别人，更不该盖住正在处理的那件事。
例子：支付失败后，通知告警、客服工单、风控留痕；工单系统挂了，告警照样要发，原始的支付错误照样要抛出去。
别什么时候用：某一家失败必须让整件事失败（那就别放进通知链，直接调）。

## 框架固定的流程

Spring 测试框架加载容器失败时，走这一段：

<!-- src: spring-test/src/main/java/org/springframework/test/context/cache/DefaultCacheAwareContextLoaderDelegate.java:169-184 -->
```java
						Throwable cause = ex;
						if (ex instanceof ContextLoadException cle) {
							cause = cle.getCause();
							for (ApplicationContextFailureProcessor contextFailureProcessor : this.contextFailureProcessors) {
								try {
									contextFailureProcessor.processLoadFailure(cle.getApplicationContext(), cause);
								}
								catch (Throwable throwable) {
									if (logger.isDebugEnabled()) {
										logger.debug("Ignoring exception thrown from ApplicationContextFailureProcessor [%s]: %s"
												.formatted(contextFailureProcessor, throwable));
									}
								}
							}
						}
						throw new IllegalStateException("Failed to load ApplicationContext for " + key, cause);
```

读法：

- `try` 写在 `for` 里面，一家一个。某家抛错，只记 debug，下一家继续。
- 全部通知完，照样抛 `IllegalStateException`，里面挂的还是原来的失败原因。处理器改不了结局。
- 只有异常是 `ContextLoadException` 时才通知（它带着半成品容器）。其他加载异常不会通知任何人。

## 实现者写什么

接口只有一个方法，注释写明「不许抛异常」：

<!-- src: spring-test/src/main/java/org/springframework/test/context/ApplicationContextFailureProcessor.java:26-35 -->
```java
	/**
	 * Invoked when a failure was encountered while attempting to load an
	 * {@link ApplicationContext}.
	 * <p>Implementations of this method must not throw any exceptions. Consequently,
	 * any exception thrown by an implementation of this method will be ignored, though
	 * potentially logged.
	 * @param context the application context that did not load successfully
	 * @param exception the exception thrown while loading the application context
	 */
	void processLoadFailure(ApplicationContext context, @Nullable Throwable exception);
```

用 `spring.factories` 登记。框架主代码里没有实现，下面是框架测试代码里的实现，只把失败记下来：

<!-- src: spring-test/src/test/java/org/springframework/test/context/failures/TrackingApplicationContextFailureProcessor.java:25-37 -->
```java
public class TrackingApplicationContextFailureProcessor implements ApplicationContextFailureProcessor {

	public static final List<LoadFailure> loadFailures = Collections.synchronizedList(new ArrayList<>());


	@Override
	public void processLoadFailure(ApplicationContext context, @Nullable Throwable exception) {
		loadFailures.add(new LoadFailure(context, exception));
	}

	public record LoadFailure(ApplicationContext context, @Nullable Throwable exception) {}

}
```

## 写错了谁来拦

没有人拦。实现里抛什么都被吞掉，连 `Error` 也吞（`catch (Throwable`），只在打开 debug 日志时能看到一行。
后果（推断）：处理器里写错了，线上表现就是「它好像没被调过」。

拿到的容器是加载失败的半成品。里面哪些 Bean 可用没有保证（推断）。

## 照着写

1. `try`/`catch` 放在循环里面，每个监听者一个。检查：让第一个抛错，第二个仍被调到。
2. 吞掉的异常至少记 warn，带上监听者名字和业务单号。不要学这里只记 debug。
3. 只捕 `Exception`，让 `OutOfMemoryError` 这类 `Error` 继续往外走。这一条和框架不同。
4. 通知不改变结局：原来该抛的异常照抛，监听者返回 `void`。
5. 监听者拿到的是出事现场，只读。取数据时按「可能是空的、可能不完整」来写。

示意，已编译，未运行（Java）：

<!-- stub: interface Log { void warn(String f, Object... a); } static Log log; -->

```text
interface PaymentFailureListener {
    void onFailure(String orderId, Exception cause);
}

final class PaymentService {
    private final List<PaymentFailureListener> listeners;

    PaymentService(List<PaymentFailureListener> listeners) {
        this.listeners = List.copyOf(listeners);
    }

    void pay(String orderId, Runnable charge) {
        try {
            charge.run();
        } catch (RuntimeException cause) {
            for (PaymentFailureListener l : listeners) {
                try {
                    l.onFailure(orderId, cause);
                } catch (Exception ex) {
                    log.warn("listener {} failed, order {}", l, orderId, ex);
                }
            }
            throw cause; // 原异常照抛
        }
    }
}
```

和规格卡不一样的地方：

- 通知发生在失败路径上，通知完还要抛原异常，通知链只是插在中间的一段。
- 框架只用 debug 级别记监听者错误，业务代码应当提高。

和默认事件机制的区别：[发事件通知大家](S20-application-event.md) 默认不隔离，一个抛错后面全收不到。
