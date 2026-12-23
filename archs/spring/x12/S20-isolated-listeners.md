# 通知时一个出错不连累别人（ApplicationContextFailureProcessor）

[← 返回](README.md) · [规格卡](../../../shapes/S20-notifier-chain.md) · 实例 `Z30-18`，贴合 · [直接看「照着写」](#照着写)

## 什么时候照它写

要通知好几家，每一家都是「顺手做点事」，谁坏了都不该影响别人，更不该盖住正在处理的那件事。
例子：支付有了结果（成功或失败）后，通知告警、客服工单、风控留痕；工单系统挂了，告警照样要发，原始的支付错误照样要抛出去。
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

### 规则

1. `try`/`catch` 放在循环里面，每个监听者一个。检查：让第一个抛错，第二个仍被调到。
2. 吞掉的异常记 warn 以上，带监听者名字和订单号。检查：抛错后日志里两样都有。
3. 只捕 `Exception`，让 `OutOfMemoryError` 这类 `Error` 继续往外走。检查：`catch` 后面不是 `Throwable`。这一条和框架不同。
4. 通知不改变结局：监听者返回 `void`，原来该抛的异常照抛，原来成功的照样成功。检查：监听者全抛错，支付结果不变。
5. 监听者拿到的是不可变快照，按「字段可能没有」来写。检查：可缺的字段类型是 `Optional`。
6. 名字启动时查重，清单之后不变。检查：登记两个同名的，启动失败。
7. 结果先落库，再通知。检查：监听者里查订单，看到的是新状态。
8. 不在数据库事务里通知。检查：调用点在事务之外。（不在骨架里）

没人订是合法的：清单为空时什么都不发，不报错。

### 骨架

示意，已编译，未运行（Java 21）。

<!-- skel -->
```java
import java.util.*;

// 规则 5：不可变快照，失败原因可能没有
record PaymentResult(String orderId, boolean paid, Optional<String> failureReason) {}

// 规则 4：只返回 void
interface PaymentListener {
    void on(PaymentResult result);
}

record NamedListener(String name, PaymentListener listener) {}

interface Log {
    void warn(String message, Throwable cause);
}

interface PaymentStore {
    void markPaid(String orderId);

    void markFailed(String orderId, String reason);
}

// 只有渠道明确答复「没扣成」才抛它；超时、断网抛别的异常
final class ChargeDeclined extends RuntimeException {
    ChargeDeclined(String message) { super(message); }
}

interface Gateway {
    void charge(String orderId, long amountCents);
}

final class PaymentNotifier {
    private final List<NamedListener> listeners;
    private final Log log;

    PaymentNotifier(List<NamedListener> listeners, Log log) {
        // 规则 6：定死清单，查重名
        this.listeners = List.copyOf(listeners);
        this.log = Objects.requireNonNull(log);
        Set<String> names = new HashSet<>();
        for (NamedListener l : this.listeners) {
            if (!names.add(l.name())) throw new IllegalStateException("监听者重名：" + l.name());
        }
    }

    void publish(PaymentResult result) {
        for (NamedListener l : listeners) {
            // 规则 1：一个监听者一个 try
            try {
                l.listener().on(result);
            } catch (Exception ex) {
                // 规则 3：只捕 Exception；规则 2：带名字和订单号
                log.warn("监听者 " + l.name() + " 失败，订单 " + result.orderId(), ex);
            }
        }
    }
}

final class PaymentService {
    private final Gateway gateway;
    private final PaymentStore store;
    private final PaymentNotifier notifier;

    PaymentService(Gateway gateway, PaymentStore store, PaymentNotifier notifier) {
        this.gateway = gateway;
        this.store = store;
        this.notifier = notifier;
    }

    void pay(String orderId, long amountCents) {
        try {
            gateway.charge(orderId, amountCents);
        } catch (ChargeDeclined cause) {
            String reason = String.valueOf(cause.getMessage());
            // 规则 7：先落库再通知
            try {
                store.markFailed(orderId, reason);
            } catch (RuntimeException dbError) {
                cause.addSuppressed(dbError);
                throw cause;
            }
            notifier.publish(new PaymentResult(orderId, false, Optional.of(reason)));
            // 规则 4：原异常照抛
            throw cause;
        }
        // 规则 7：先落库再通知
        store.markPaid(orderId);
        notifier.publish(new PaymentResult(orderId, true, Optional.empty()));
    }
}

final class Wiring {
    static PaymentService build(Gateway gateway, PaymentStore store, Log log,
                                PaymentListener alarm, PaymentListener ticket) {
        PaymentNotifier notifier = new PaymentNotifier(
                List.of(new NamedListener("alarm", alarm), new NamedListener("ticket", ticket)), log);
        return new PaymentService(gateway, store, notifier);
    }
}
```

### 边界情况

- 空清单：直接返回。订单号为空：骨架没有处理，业务里要在入口校验。
- 重复支付请求：会重复通知。骨架没有处理，业务里要在扣款处做幂等。
- 并发：清单不可变，安全；监听者自身状态自己保护。
- 扣款超时、结果不明：只有 `ChargeDeclined` 记失败并通知；别的异常原样抛出，不改状态、不通知。骨架没有查单任务，业务里要补。
- 落库失败：不通知。扣款被拒时仍抛原来的支付错误，落库错误挂在它的 suppressed 里；扣款已成功而落库失败，异常穿出，要靠对账补。
- 监听者很慢：拖慢支付接口，骨架不设超时。要异步就换成落表加后台任务。
- 进程在通知前挂掉：通知丢失。一条都不许丢时用待发表（骨架没有）。

### 和规格卡不一样的地方

- 规格卡没要求逐个隔离，只要求订阅者别假设前面的都成功。这里**照本页**隔离：通知的是互不相干的几家，一家的故障不该让别家收不到。
- 规格卡的可否决事件和回滚事件，本页没有。事前要否决用 S22；进门就占、做完由引擎收尾的也是 S22；检查者本来就是事件的订阅方、当场做了准备、被否决后要靠事件通知撤回时，才用规格卡的那一套。
- 框架只用 debug 记监听者错误；业务按规则 2。

和默认事件机制的区别：[发事件通知大家](S20-application-event.md) 默认不隔离，一个抛错后面全收不到。只在发布处整个套一层 `try` 也不算隔离：发起方没事了，排在后面的监听者照样收不到（框架发 WebSocket 会话事件就是这样，`StompSubProtocolHandler` 第 433-442 行）。
