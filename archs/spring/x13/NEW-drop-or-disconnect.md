# 对方收得慢：丢最旧的或断开（ConcurrentWebSocketSessionDecorator）

[← 返回](README.md) · [构形说明](../../../shapes/X13-limits-and-backpressure.md) · 实例 `Z20-14`，部分

现有变体都不合适：[S27](../../../shapes/S27-watermark-backpressure.md) 让生产方停下来等。这里发送方不能停，只能扔掉积压或扔掉对方。说它「部分」，是因为处置只有两项枚举，没有可填的回调。

**到上限后怎么办：五种写法怎么选**

| 到上限后 | 什么时候选 | 页 |
|---|---|---|
| 让新来的等，或当场拒 | 限同时在场的个数，走一个腾一个 | [名额闸](NEW-concurrency-throttle.md) |
| 停收，下游再要时续收 | 下游要多少给多少，上游能暂停 | [按需放行](NEW-demand-backpressure.md) |
| 这一次直接失败 | 限单个请求自己的大小或步数，不跨请求记账 | [单次死上限](NEW-hard-cap.md) |
| 换个地方继续收，再越一条线才拒 | 内容必须收下，内存放不下 | [越线转存](NEW-spill-to-disk.md) |
| 丢最旧的，或断开对方 | 往慢的一方推消息，不能让它拖住自己 | [丢旧或断开](NEW-drop-or-disconnect.md) |

## 什么时候照它写

一份数据推给很多接收方，个别接收方很慢。给每个接收方设积压上限和单次发送时限，超了就处置它。

业务例子：订单状态实时推到客户页面。某个页面网络极差时，丢掉它的旧状态，或断开让它重连后重查。

别用的时候：每条都不能丢（支付结果、记账指令）。要落盘排队，不是这个写法。

## 框架固定的流程

发送先入队。抢到锁的线程负责发；抢不到的线程顺手检查上限。

<!-- src: spring-websocket/src/main/java/org/springframework/web/socket/handler/ConcurrentWebSocketSessionDecorator.java:146-170 -->
```java
public void sendMessage(WebSocketMessage<?> message) throws IOException {
	if (shouldNotSend()) {
		return;
	}

	this.buffer.add(message);
	this.bufferSize.addAndGet(message.getPayloadLength());

	if (this.preSendCallback != null) {
		this.preSendCallback.accept(message);
	}

	do {
		if (!tryFlushMessageBuffer()) {
			if (logger.isTraceEnabled()) {
				logger.trace(String.format("Another send already in progress: " +
						"session id '%s':, \"in-progress\" send time %d (ms), buffer size %d bytes",
						getId(), getTimeSinceSendStarted(), getBufferSize()));
			}
			checkSessionLimits();
			break;
		}
	}
	while (!this.buffer.isEmpty() && !shouldNotSend());
}
```

先查发送耗时，超了一律终止；再查积压字节，超了按策略走。

<!-- src: spring-websocket/src/main/java/org/springframework/web/socket/handler/ConcurrentWebSocketSessionDecorator.java:199-212 -->
```java
private void checkSessionLimits() {
	if (!shouldNotSend()) {
		if (getTimeSinceSendStarted() > getSendTimeLimit()) {
			String format = "Send time %d (ms) for session '%s' exceeded the allowed limit %d";
			String reason = String.format(format, getTimeSinceSendStarted(), getId(), getSendTimeLimit());
			limitExceeded(reason);
		}
		else if (getBufferSize() > getBufferSizeLimit()) {
			switch (this.overflowStrategy) {
				case TERMINATE -> {
					String format = "Buffer size %d bytes for session '%s' exceeds the allowed limit %d";
					String reason = String.format(format, getBufferSize(), getId(), getBufferSizeLimit());
					limitExceeded(reason);
				}
```

丢弃策略从最旧的开始丢，丢到不超限为止：

<!-- src: spring-websocket/src/main/java/org/springframework/web/socket/handler/ConcurrentWebSocketSessionDecorator.java:213-225 -->
```java
case DROP -> {
	int i = 0;
	while (getBufferSize() > getBufferSizeLimit()) {
		WebSocketMessage<?> message = this.buffer.poll();
		if (message == null) {
			break;
		}
		this.bufferSize.addAndGet(-message.getPayloadLength());
		i++;
	}
	if (logger.isDebugEnabled()) {
		logger.debug("Dropped " + i + " messages, buffer size: " + getBufferSize());
	}
```

## 实现者写什么

默认装饰器用两个参数的上限，策略是 `TERMINATE`。要换 `DROP`，得覆盖这个方法：

<!-- src: spring-websocket/src/main/java/org/springframework/web/socket/messaging/SubProtocolWebSocketHandler.java:424-426 -->
```java
protected WebSocketSession decorateSession(WebSocketSession session) {
	return new ConcurrentWebSocketSessionDecorator(session, getSendTimeLimit(), getSendBufferSizeLimit());
}
```

## 写错了谁来拦

超限抛 `SessionLimitExceededException`。框架的处理器接住后，先清理会话，再关连接：

<!-- src: spring-websocket/src/main/java/org/springframework/web/socket/messaging/SubProtocolWebSocketHandler.java:375-386 -->
```java
catch (SessionLimitExceededException ex) {
	try {
		if (logger.isDebugEnabled()) {
			logger.debug("Terminating '" + session + "'", ex);
		}
		else if (logger.isWarnEnabled()) {
			logger.warn("Terminating '" + session + "': " + ex.getMessage());
		}
		this.stats.incrementLimitExceededCount();
		clearSession(session, ex.getStatus()); // clear first, session may be unresponsive
		session.close(ex.getStatus());
	}
```

要当心的几处：

- **只有别的线程来发、或有人调 `close` 时才检查。** 唯一的发送线程卡在网络上，且没有别人发、没有人调 `close`，超时不会被发现（推断）。
- **超限后再发会静默忽略**，不抛错也不返回失败。
- `DROP` 只记调试日志。发送方和接收方都不知道丢了哪条。
- `DROP` 只管积压字节；发送超时照样终止。
- `DROP` 不看消息种类。别人正在发时，单条就超限的消息自己也会被丢掉；没人在发时照常发出。
- 自己直接用装饰器时，要自己接异常并关会话。

## 照着写

规则：

1. 每个接收方单独一个队列和上限，慢的不拖快的。
2. 同时设两个上限：积压量、单次发送时长。
3. 只有「后一条能覆盖前一条」的消息才许丢旧。其余超限就断开。
4. 丢弃要计数并能看到。
5. 断开后先摘掉订阅再关连接；对方重连后自己重查全量。

示意，已编译，未运行（Java）：

```text
final class Subscriber {
    private final Deque<String> pending = new ArrayDeque<>();
    private final boolean droppable;
    private boolean dead;
    private int dropped;
    private long sendingSince;                  // 0 表示没在发

    Subscriber(boolean droppable) { this.droppable = droppable; }
    synchronized boolean offer(String status) {
        if (dead) return false;                 // 明确告诉发送方
        pending.addLast(status);
        while (pending.size() > 100) {
            if (!droppable) return kill();      // 调用方：摘订阅、关连接
            pending.removeFirst();
            dropped++;
        }
        return true;
    }
    synchronized String startSend(long now) {
        String next = pending.pollFirst();
        sendingSince = next == null ? 0 : now;
        return next;
    }
    synchronized void sendDone() { sendingSince = 0; }  synchronized int dropped() { return dropped; }
    synchronized boolean stuck(long now) {      // 定时巡检调，true 就摘订阅、关连接
        if (sendingSince == 0 || now - sendingSince <= 5_000) return false;
        kill(); return true;
    }
    private boolean kill() { dead = true; pending.clear(); return false; }
}
```

发送时长由定时巡检调 `stuck` 来查，不靠下一条消息顺带查。

和构形页不一样的地方：

- 不让上游变慢，直接牺牲积压或这个接收方。
- 处置是固定的两选一。
