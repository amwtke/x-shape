# 对方收得慢：丢最旧的或断开（ConcurrentWebSocketSessionDecorator）

[← 返回](README.md) · [构形说明](../../../shapes/X13-limits-and-backpressure.md) · 实例 [`Z20-14`](cases/Z20-14.md)，部分 · [直接看「照着写」](#照着写)

现有变体都不合适：[S27](../../../shapes/S27-watermark-backpressure.md) 让生产方停下来等。这里发送方不能停，只能扔掉积压或扔掉对方。说它「部分」，是因为处置只有两项枚举，没有可填的回调。

**到上限后怎么办：五种写法怎么选**

| 到上限后 | 什么时候选 | 页 |
|---|---|---|
| 让新来的有界地等，或当场拒；长任务受理后排队 | 限同时在场的个数，走一个腾一个 | [名额闸](NEW-concurrency-throttle.md) |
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

### 规则

1. 每个接收方单独一个队列和上限。检查：一个接收方卡住，别人照常收到。
2. 同时设两个上限：积压条数、单次发送时长。时长由定时巡检查，不靠下一条消息顺带查。检查：只发一条且卡住，巡检能发现。
3. 只丢「后一条能覆盖前一条」的消息（如进度状态）。没有可丢的就断开。检查：支付结果这类消息从不被丢。
4. 丢弃要计数并能看到。检查：有接口读出丢了几条。
5. 已断开后再发要返回失败，不静默忽略。检查：发送方拿得到 false。
6. 断开时先摘掉订阅再关连接；对方重连后自己重查全量。检查：摘掉后发布不再碰它。
7. 装配时校验两个上限大于 0。检查：配错时启动失败。

### 骨架

示意，已编译，未运行（Java 21）。

<!-- skel -->
```java
import java.util.*;
import java.util.concurrent.*;

record Update(String orderId, String status, boolean droppable) {}
/** 外部依赖：到一个客户页面的连接。send 异步，发完完成 future。 */
interface Connection {
    CompletableFuture<Void> send(Update update);
    void close(String reason);
}
record Limits(int maxPending, long maxSendMillis) {
    Limits {   // 规则 7：启动时查
        if (maxPending <= 0 || maxSendMillis <= 0) throw new IllegalArgumentException("上限必须大于 0");
    }
}
/** 规则 1：每个接收方一份队列。 */
final class Subscriber {
    private final Connection connection;
    private final Limits limits;
    private final Runnable unsubscribe;
    private final Deque<Update> pending = new ArrayDeque<>();
    private boolean dead;
    private boolean sending;
    private long sendingSince;
    private long dropped;

    Subscriber(Connection connection, Limits limits, Runnable unsubscribe) {
        this.connection = connection; this.limits = limits; this.unsubscribe = unsubscribe;
    }

    synchronized boolean offer(Update update) {
        if (dead) return false;               // 规则 5：明确告诉发送方
        pending.addLast(update);
        while (pending.size() > limits.maxPending()) {    // 规则 2：积压上限
            if (!dropOldestDroppable()) {
                kill("积压超限");              // 规则 3：没有可丢的就断开
                return false;
            }
        }
        pump();
        return !dead;
    }

    private boolean dropOldestDroppable() {
        for (Iterator<Update> it = pending.iterator(); it.hasNext(); ) {
            Update old = it.next();
            if (old.droppable() && hasNewer(old)) {   // 规则 3：只丢能被后面覆盖的
                it.remove();
                dropped++;                    // 规则 4：计数
                return true;
            }
        }
        return false;
    }

    private boolean hasNewer(Update old) {   // 同一订单后面还排着更新的
        return pending.stream().dropWhile(u -> u != old).skip(1)
                .anyMatch(u -> u.orderId().equals(old.orderId()));
    }

    private void pump() {
        if (dead || sending || pending.isEmpty()) return;
        Update next = pending.removeFirst();
        sending = true;
        sendingSince = System.currentTimeMillis();
        try { connection.send(next).whenComplete((ok, error) -> sent(error)); }
        catch (RuntimeException e) { kill("发送失败"); }   // 当场抛错也算发送失败
    }

    private synchronized void sent(Throwable error) {
        sending = false;
        if (error != null) kill("发送失败"); else pump();
    }

    /** 规则 2：巡检查发送时长。 */
    synchronized void checkStuck(long now) {
        if (!dead && sending && now - sendingSince > limits.maxSendMillis()) kill("发送超时");
    }

    synchronized long dropped() { return dropped; }
    synchronized void kill(String reason) {
        if (dead) return;
        dead = true;
        pending.clear();
        unsubscribe.run();                    // 规则 6：先摘订阅
        connection.close(reason);             // 再关；客户端重连后重查全量
    }
}

/** 装配：连接进来时登记，定时巡检。 */
final class StatusHub implements AutoCloseable {
    private final Map<String, Subscriber> subscribers = new ConcurrentHashMap<>();
    private final ScheduledExecutorService sweeper = Executors.newSingleThreadScheduledExecutor();
    private final Limits limits;
    StatusHub(Limits limits) {
        this.limits = Objects.requireNonNull(limits);
        sweeper.scheduleWithFixedDelay(this::sweep, 1, 1, TimeUnit.SECONDS);
    }

    private void sweep() {
        for (Subscriber s : subscribers.values()) {
            try {
                s.checkStuck(System.currentTimeMillis());
            } catch (RuntimeException e) {    // 抛出去定时任务就不再跑了
                System.getLogger("hub").log(System.Logger.Level.WARNING, "巡检失败", e);
            }
        }
    }

    /** 返回值在连接关闭时调，把登记摘掉。 */
    Runnable connect(String customerId, Connection connection) {
        Subscriber[] self = new Subscriber[1];
        self[0] = new Subscriber(connection, limits, () -> subscribers.remove(customerId, self[0]));
        Subscriber old = subscribers.put(customerId, self[0]);
        if (old != null) old.kill("被新连接顶掉");
        return () -> self[0].kill("连接已断");
    }

    /** 调用方：订单状态变化提交后调。false 表示对方不在线，它上线后会重查。 */
    boolean publish(String customerId, Update update) {
        Subscriber s = subscribers.get(customerId);
        return s != null && s.offer(update);
    }

    long dropped(String customerId) {         // 规则 4：能看到
        Subscriber s = subscribers.get(customerId);
        return s == null ? 0 : s.dropped();
    }
    public void close() { sweeper.shutdownNow(); }
}
```

### 边界情况

- 空输入或 null：`limits` 为 null 启动失败；不在线的接收方 `publish` 返回 false。
- 重复或重入：同一客户重连会顶掉旧的登记，旧连接当场关。一个客户开多个页面的，登记键要换成连接号。
- 并发：每个接收方一把锁。`connection.send` 和 `close` 在锁里调，都必须立刻返回，否则巡检线程会被卡住。
- 失败或超时后结果不明：发送超时时对方可能已收到。靠重连后重查全量兜住。
- 数量或时间上限：积压按条数计；消息大小差别大时改按字节计。接收方总数没有限。
- 长时间运行：断开的接收方从表里摘掉（容器要在连接关闭时调 `connect` 返回的回调），它的丢弃计数也随之没了。进程停时调 `close`，积压直接丢。

### 和规格卡不一样的地方

- 变体是 `NEW`，没有规格卡。和[构形页](../../../shapes/X13-limits-and-backpressure.md)的 S27 比：不让上游变慢，直接牺牲积压或这个接收方。一条都不许丢的需求不能用本页。
- Spring 的 `DROP` 不看消息种类，超限后发送静默忽略。业务代码照规则 3 和 5，不照 Spring。
