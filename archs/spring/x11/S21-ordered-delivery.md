# 同一会话一次只发一条（`OrderedMessageChannelDecorator`）

[← 返回](README.md) · [规格卡](../../../shapes/S21-event-bits-single-consumer.md) · 实例 `Z20-13`，贴合

## 什么时候照它写

下游是线程池，但同一个对象的事情必须按先后做。每个对象配一个队列和一个标志：谁抢到标志谁发，发一条，等「处理完」的信号再发下一条。不占常驻线程。

例子：同一订单的「已支付、已发货、已签收」依次处理；不同订单并行。

什么时候别用：重复事件可以合并成一次（用事件位）；或处理方给不出可靠的完成信号。

## 框架固定的流程

生产者只入队；CAS 保证单消费者：

<!-- src: spring-messaging/src/main/java/org/springframework/messaging/simp/broker/OrderedMessageChannelDecorator.java:62-78 -->
```java
@Override
public boolean send(Message<?> message, long timeout) {
	this.messages.add(message);
	trySend();
	return true;
}

private void trySend() {
	// Take sendInProgress flag only if queue is not empty
	if (this.messages.isEmpty()) {
		return;
	}

	if (this.sendInProgress.compareAndSet(false, true)) {
		sendNextMessage();
	}
}
```

发队首，成功就返回，等回信；队列空了放标志后**再查一次**：

<!-- src: spring-messaging/src/main/java/org/springframework/messaging/simp/broker/OrderedMessageChannelDecorator.java:80-103 -->
```java
private void sendNextMessage() {
	while (true) {
		Message<?> message = this.messages.peek();
		if (message != null) {
			try {
				setTaskHeader(message, new PostHandleTask(message));
				if (this.channel.send(message)) {
					return;
				}
			}
			catch (Throwable ex) {
				if (logger.isErrorEnabled()) {
					logger.error("Failed to send " + message, ex);
				}
			}
			removeMessage(message);
		}
		else {
			this.sendInProgress.set(false);
			trySend();
			break;
		}
	}
}
```

读法：

- 消息留在队首直到完成任务把它移走。
- 放标志和新消息入队之间有空隙，第二次 `trySend` 补上。
- 发送抛错记 error 日志，返回 `false` 则这里不记日志；两种都**丢掉这条**，接着发下一条。

## 实现者写什么

打开保序开关，并让处理方在做完时运行消息头里的任务。线程池通道用拦截器：

<!-- src: spring-messaging/src/main/java/org/springframework/messaging/simp/broker/OrderedMessageChannelDecorator.java:197-204 -->
```java
public void afterMessageHandled(
		Message<?> message, MessageChannel ch, MessageHandler handler, @Nullable Exception ex) {

	Runnable task = getNextMessageTask(message);
	if (task != null) {
		task.run();
	}
}
```

处理器抛异常时通道仍会调它，所以失败也放行下一条。向 WebSocket 发送时另有一个信号点：

<!-- src: spring-websocket/src/main/java/org/springframework/web/socket/messaging/StompSubProtocolHandler.java:497-501 -->
```java
Runnable task = OrderedMessageChannelDecorator.getNextMessageTask(message);
if (task != null) {
	Assert.isInstanceOf(ConcurrentWebSocketSessionDecorator.class, session);
	((ConcurrentWebSocketSessionDecorator) session).setMessageCallback(m -> task.run());
}
```

这个回调在消息进入发送缓冲时就触发，不代表客户端已收到。

## 写错了谁来拦

接线错误会断言失败：

<!-- src: spring-messaging/src/main/java/org/springframework/messaging/simp/broker/OrderedMessageChannelDecorator.java:136-142 -->
```java
if (preserveOrder) {
	Assert.isInstanceOf(ExecutorSubscribableChannel.class, channel,
			"An ExecutorSubscribableChannel is required for 'preservePublishOrder'");
	ExecutorSubscribableChannel execChannel = (ExecutorSubscribableChannel) channel;
	if (execChannel.getInterceptors().stream().noneMatch(CallbackTaskInterceptor.class::isInstance)) {
		execChannel.addInterceptor(0, new CallbackTaskInterceptor());
	}
```

会话没套 `ConcurrentWebSocketSessionDecorator`，运行时也会断言失败。消息头不可变时，断言抛在 `sendNextMessage` 的 `try` 里，只记 error 日志并丢掉这条。以下没人拦：

| 写错 | 结果 |
|---|---|
| 完成信号永远不来（处理器卡住、线程池静默丢任务） | 这个会话永久停住，队列只增不减 |
| 队列没有上限 | 慢消费时内存持续增长 |
| 停机 | 没有排空步骤 |
| 多个订阅者 | 要全部回信才放行；订阅者数在构造时取一次 |

线程池**拒绝**任务时通道会在当前线程执行，不会丢。

## 照着写

规则：

1. 生产者只入队，不直接调处理方。
2. 完成信号放在 `finally` 里，成功失败都发。
3. 信号要认消息：只有队首还是这条时才移除，重复信号无效。
4. 给队列设上限，给单条处理设超时。框架两样都没有。
5. 失败要丢弃时，先写死信记录。

示意，已编译，未运行（Java）：

```text
final class OrderLane<E> {
    private final Queue<E> queue = new LinkedBlockingQueue<>(1000);
    private final AtomicBoolean busy = new AtomicBoolean();
    private final BiConsumer<E, Runnable> handler;

    private final ScheduledExecutorService timer;

    OrderLane(BiConsumer<E, Runnable> handler, ScheduledExecutorService timer) {
        this.handler = handler;
        this.timer = timer;
    }

    void submit(E event) { queue.add(event); trySend(); }  // 队列满时抛错

    private void trySend() {
        if (!queue.isEmpty() && busy.compareAndSet(false, true)) sendNext();
    }

    private void sendNext() {
        E head = queue.peek();
        if (head == null) { busy.set(false); trySend(); return; }
        AtomicBoolean done = new AtomicBoolean();
        Runnable ack = () -> {
            if (done.compareAndSet(false, true)) { queue.remove(); sendNext(); }
        };
        timer.schedule(() -> { if (!done.get()) { /* 写死信 */ ack.run(); } }, 30, TimeUnit.SECONDS);
        try { handler.accept(head, ack); }
        catch (RuntimeException ex) { /* 写死信 */ ack.run(); }
    }
}
```

同步回信会递归，积压很长时要改成循环或交给线程池。

和规格卡不一样的地方：

- 用队列代替事件位，重复事件不合并，逐条保序。
- 没有专门的工人线程，抢到标志的调用方线程临时充当。
- 一次只取一条，要等外部回信，不是「一次取走全部」。
