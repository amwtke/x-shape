# 异步发送的结果回来后通知大家（SendResultListener）

[← 返回](README.md) · [规格卡](../../../shapes/S20-notifier-chain.md) · 实例 [`Z23-15`](cases/Z23-15.md)，贴合

## 什么时候照它写

事情交出去时还不知道成败，结果稍后在别的线程回来，几个模块要各自知道。
例子：订单支付后给履约系统发「已支付」消息，发成没发成，要改发件记录、记指标、失败时告警。
什么时候别用：结果当场就知道，用 [一个出错不连累别人](../../spring/x12/S20-isolated-listeners.md)。

## 框架固定的流程

接口的说明把前提讲清了：默认发出去就不管；回调在完成发送的线程上跑，不许阻塞；要对上业务动作，自己带消息头。

<!-- src: spring-cloud-stream/core/spring-cloud-stream/src/main/java/org/springframework/cloud/stream/binder/SendResultListener.java:26-38 -->
```java
 * By default sending is "fire and forget": {@code StreamBridge.send(..)} only reports
 * whether the message was accepted by the binder. When a bean of this type is present
 * in the application context, binders that can report the outcome of the send
 * (currently the Kafka binder) invoke it once the broker has acknowledged the message
 * or the send has failed.
 * <p>
 * Implementations are invoked from the thread that completes the send (for example the
 * Kafka producer I/O thread), so they should return quickly and must not block. Any
 * exception thrown by an implementation is logged and otherwise ignored. The message
 * passed to the callbacks is the message as it was handed to the binder, that is, after
 * payload conversion and with the headers that were set for sending. To correlate a
 * result with the business action that produced it, set a header on the message that is
 * sent and read it back here.
```

建生产绑定时，从绑定器所用的容器里按次序收齐监听者，一个都没有就不建分发器：

<!-- src: spring-cloud-stream/core/spring-cloud-stream/src/main/java/org/springframework/cloud/stream/binder/AbstractMessageChannelBinder.java:297-301 -->
```java
	protected SendResultDispatcher sendResultDispatcher(String bindingName) {
		List<SendResultListener> listeners = getApplicationContext()
				.getBeanProvider(SendResultListener.class).orderedStream().toList();
		return listeners.isEmpty() ? null : new SendResultDispatcher(bindingName, listeners);
	}
```

有分发器时，成功、失败两条通道都包一层，原来的错误通道和元数据通道照样收到：

<!-- src: spring-cloud-stream/binders/kafka-binder/spring-cloud-stream-binder-kafka/src/main/java/org/springframework/cloud/stream/binder/kafka/KafkaMessageChannelBinder.java:482-486 -->
```java
		if (sendResultDispatcher != null) {
			// Notify the SendResultListeners and still honor the error channel and the recordMetadataChannel
			handler.setSendFailureChannel(sendFailureChannel(sendResultDispatcher, errorChannel));
			handler.setSendSuccessChannel(sendSuccessChannel(sendResultDispatcher, recordMetadataChannel));
		}
```

分发时每个监听者单独一个 `try`，抛错记警告，下一个照调：

<!-- src: spring-cloud-stream/core/spring-cloud-stream/src/main/java/org/springframework/cloud/stream/binder/SendResultDispatcher.java:58-68 -->
```java
	public void success(Message<?> message, @Nullable Object result) {
		for (SendResultListener listener : this.listeners) {
			try {
				listener.onSuccess(this.bindingName, message, result);
			}
			catch (Exception ex) {
				logger.warn("SendResultListener " + listener + " failed in onSuccess for binding '"
						+ this.bindingName + "'", ex);
			}
		}
	}
```

失败回调是同样的写法。只捕 `Exception`，`Error` 会穿出去。

框架文档另外写明两点（`producing-and-consuming-messages.adoc`）：发送当场就发现的错（如消息超过大小上限）仍从 `send(..)` 抛出，不走 `onError`；目前只有 Kafka 绑定器回报结果，别的绑定器忽略这些监听者。

## 实现者写什么

实现接口，两个方法都有空缺省，声明成 Bean：

<!-- src: spring-cloud-stream/core/spring-cloud-stream/src/main/java/org/springframework/cloud/stream/binder/SendResultListener.java:53-65 -->
```java
	default void onSuccess(String bindingName, Message<?> message, @Nullable Object result) {
	}

	/**
	 * Invoked when sending the message failed.
	 * @param bindingName the name of the producer binding the message was sent to
	 * @param message the message that could not be sent
	 * @param exception the cause of the failure
	 */
	default void onError(String bindingName, Message<?> message, Throwable exception) {
	}

}
```

## 写错了谁来拦

编译器只查签名。监听者抛错只记警告（`Error` 除外）。上线前发一条试验消息，确认监听者真的被调到。用了不回报结果的绑定器，监听者一次都不会被调，也没有提示。监听者里做慢事，拖住的是发送客户端的线程。

## 照着写

### 规则

1. 发之前先写一条「发送中」的记录，和业务数据在同一个事务里，消息带上记录号。检查：提交后、发送前杀掉进程，记录还在；回调里只凭消息就能找到记录。
2. `send` 返回只代表交出去了；只有回调确认才改成「已发」。检查：回调不来，记录一直是「发送中」。
3. 改状态带条件：只从「发送中」改走；迟到的失败盖不掉「已发」。检查：先成功后失败两次回调，结果是「已发」。
4. 回调线程只做一件事：把结果投进有界队列；队列满了丢掉并记日志。检查：监听者睡十秒，发送线程不受影响。
5. 一个监听者一个 `try`，抛错记下监听者名和记录号。检查：第一个抛错，第二个照收到。
6. `send` 当场抛异常也要记「失败」，和回调里的失败一样处理。检查：发送端抛错后记录不停在「发送中」。
7. 有后台扫描重发「失败」和超时的「发送中」，次数有上限，超了转人工。检查：把回调丢掉，扫描能补发。
8. 重发会重复，接收方按记录号去重。检查：同一记录号处理两次，只生效一次。（不在骨架里）
9. 启动时查发送端能不能回报结果，不能就启动失败。检查：换一个不回报的发送端，启动报错。
10. 业务事务提交之后再发。检查：发送的调用点在事务之外。

### 骨架

示意，已编译，未运行（Java 21）。

<!-- skel -->
```java
import java.time.Instant;
import java.util.*;
import java.util.concurrent.*;
import java.util.function.Consumer;
import java.util.function.Supplier;

enum State { SENDING, SENT, FAILED, MANUAL }
record Outgoing(String recordId, String orderId, String payload, int attempts) {}
interface Tx { <T> T inTransaction(Supplier<T> work); }
interface Orders { void markPaid(String orderId); }
interface Completion { void succeeded(); void failed(Throwable cause); }
interface Producer { boolean reportsResult(); void send(Outgoing message, Completion completion); }
interface Outbox {
    // 插入一条 SENDING；返回记录
    Outgoing insert(String orderId, String payload);
    // 条件更新：当前是 from 才改，改到了返回 true
    boolean move(String recordId, State from, State to);
    // 取出 FAILED 和早于 before 的 SENDING
    List<Outgoing> stuck(Instant before, int limit);
    // 状态和次数没变才改：次数加一、回到 SENDING、刷新时间；否则返回 empty
    Optional<Outgoing> claim(Outgoing old);
}
interface ResultListener {
    String name();
    default void onSuccess(Outgoing m) {}
    default void onError(Outgoing m, Throwable cause) {}
}
record ResultDispatcher(List<ResultListener> listeners, Executor pool, Consumer<String> log) {
    ResultDispatcher { listeners = List.copyOf(listeners); }
    Completion completionFor(Outgoing m) {
        return new Completion() {
            public void succeeded() { hand(m, l -> l.onSuccess(m)); }
            public void failed(Throwable cause) { hand(m, l -> l.onError(m, cause)); }
        };
    }
    private void hand(Outgoing m, Consumer<ResultListener> call) {
        // 规则 4：回调线程只投递
        try {
            pool.execute(() -> {
                for (ResultListener l : listeners) {
                    // 规则 5：一个一个接
                    try {
                        call.accept(l);
                    } catch (Exception ex) {
                        log.accept(l.name() + " 失败，记录 " + m.recordId() + ": " + ex);
                    }
                }
            });
        } catch (RejectedExecutionException full) {
            log.accept("结果队列满，丢弃通知，记录 " + m.recordId());
        }
    }
}

final class OutboxMarker implements ResultListener {
    private final Outbox outbox;
    OutboxMarker(Outbox outbox) { this.outbox = outbox; }
    public String name() { return "outbox"; }
    // 规则 2、3：只有确认才改「已发」，且只从 SENDING 改
    public void onSuccess(Outgoing m) { outbox.move(m.recordId(), State.SENDING, State.SENT); }
    public void onError(Outgoing m, Throwable cause) { outbox.move(m.recordId(), State.SENDING, State.FAILED); }
}

final class PaidPublisher {
    private static final int MAX_ATTEMPTS = 5;
    private final Producer producer;
    private final Outbox outbox;
    private final ResultDispatcher dispatcher;
    private final Tx tx; private final Orders orders;
    PaidPublisher(Tx tx, Orders orders, Producer producer, Outbox outbox, ResultDispatcher dispatcher) {
        this.tx = tx; this.orders = orders;
        // 规则 9：收不到结果就别启动
        if (!producer.reportsResult()) throw new IllegalStateException("发送端不回报结果");
        this.producer = producer;
        this.outbox = outbox;
        this.dispatcher = dispatcher;
    }
    void pay(String orderId) {
        // 规则 1：和订单同一个事务记下，记录号随消息走
        Outgoing m = tx.inTransaction(() -> {
            orders.markPaid(orderId);
            return outbox.insert(orderId, "PAID:" + orderId);
        });
        deliver(m);   // 规则 10：提交之后才发
    }
    void sweep(Instant before) {
        // 规则 7：补发，有上限
        for (Outgoing old : outbox.stuck(before, 100)) {
            if (old.attempts() >= MAX_ATTEMPTS) {
                if (!outbox.move(old.recordId(), State.FAILED, State.MANUAL))
                    outbox.move(old.recordId(), State.SENDING, State.MANUAL);
                continue;
            }
            outbox.claim(old).ifPresent(this::deliver);
        }
    }
    private void deliver(Outgoing m) {
        try {
            producer.send(m, dispatcher.completionFor(m));
        } catch (RuntimeException now) {
            // 规则 6：当场抛错，先直接记失败（队列满也不漏记），再通知
            outbox.move(m.recordId(), State.SENDING, State.FAILED);
            dispatcher.completionFor(m).failed(now);
        }
    }
}

final class Wiring {
    static PaidPublisher build(Tx tx, Orders orders, Producer producer, Outbox outbox,
                               ResultListener alarm, Consumer<String> log) {
        ExecutorService pool = new ThreadPoolExecutor(2, 2, 0, TimeUnit.SECONDS,
                new ArrayBlockingQueue<>(1000));
        ResultDispatcher dispatcher = new ResultDispatcher(
                List.of(new OutboxMarker(outbox), alarm), pool, log);
        return new PaidPublisher(tx, orders, producer, outbox, dispatcher);
    }
}
```

### 边界情况

- 空输入或 null：订单号为空骨架没有处理，业务入口要校验；清单含 null 构造失败。
- 重复：回调重复到达，条件更新只生效一次；告警这类监听者会重复收到，自己按记录号去重。
- 重复支付请求：会插两条记录。骨架没有处理，业务里要给订单号加唯一约束。
- 并发：多实例同时扫描靠 `claim` 的条件更新，只有一个抢到。旧的一次回调迟到时可能改到重发中的记录；成功改成「已发」没问题，失败改成「失败」只会多补发一次。
- 结果不明：回调没来就停在「发送中」，超时后重发；超时要明显大于发送客户端自己的投递超时。
- 数量上限：队列 1000，满了丢通知，靠扫描补；每次扫 100 条。
- 进程退出：提交后还没发，或队列里的通知丢失，同样靠扫描。线程池的关闭骨架没有处理。
- `pay` 外层已经有事务：返回时还没提交就发出去了。骨架没有处理，不要在事务里调 `pay`。

### 和规格卡不一样的地方

- 规格卡的订阅者在发出方线程里同步调用。这里换到自己的线程池，因为回调线程是发送客户端的。听本页。
- 框架里监听者直接在客户端线程上跑。业务按规则 4。
- 规格卡把待发表落盘列为「落地时要定」的事。本页定为要落盘。听本页。
