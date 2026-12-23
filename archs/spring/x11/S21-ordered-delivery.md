# 同一会话一次只发一条（`OrderedMessageChannelDecorator`）

[← 返回](README.md) · [规格卡](../../../shapes/S21-event-bits-single-consumer.md) · 实例 `Z20-13`，贴合 · [直接看「照着写」](#照着写)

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

### 规则

1. 生产者只入队，不直接调处理方。检查：只有 `submit` 这一个入口。
2. 成功和失败都要让引擎知道：成功调 `done.accept(null)`；失败就抛出去，异步处理方则调 `done.accept(异常)`。检查：处理方没有「吞掉异常再报成功」的路径。
3. 信号认次数：同一次投递只生效一次。检查：`done` 调两次不会跳过下一条。
4. 每个订单的队列和同时在排的订单数都有上限。检查：超限抛异常。
5. 处理失败先写死信，再做下一条。检查：下一条开始时死信里已经能查到。
6. 超时不自动放行下一条，记下并告警，等迟到的信号或人工跳过（跳过只对已超时的队列有效）。检查：旧的没结束时下一条不会开始。
7. 下一条交给线程池执行，不在 `done` 里直接递归调。检查：同步回信积压一千条也不栈溢出。
8. 停机先拒新的，再等排空。检查：关闭后 `submit` 抛异常。

### 骨架

示意，已编译，未运行（Java 21）。

<!-- skel -->
```java
import java.util.*;
import java.util.concurrent.*;
import java.util.function.Consumer;

record OrderEvent(String orderId, String type) {}
interface Handler { void handle(OrderEvent event, Consumer<Throwable> done); }   // null 表示成功
interface DeadLetters { void save(OrderEvent event, String cause); }
interface Alarm { void raise(String what); }

final class OrderLanes {
    private static final class Lane {
        final Deque<OrderEvent> queue = new ArrayDeque<>();
        long ticket;
        boolean stalled;
        ScheduledFuture<?> deadline;
    }
    private final Map<String, Lane> lanes = new HashMap<>();     // 由 this 的锁保护
    private final Handler handler;
    private final DeadLetters dead;
    private final Alarm alarm;
    private final ExecutorService workers;
    private final ScheduledExecutorService timer;
    private boolean closed;

    OrderLanes(Handler handler, DeadLetters dead, Alarm alarm, ExecutorService workers, ScheduledExecutorService timer) {
        this.handler = Objects.requireNonNull(handler);
        this.dead = Objects.requireNonNull(dead);
        this.alarm = Objects.requireNonNull(alarm);
        this.workers = workers;
        this.timer = timer;
    }

    synchronized void submit(OrderEvent event) {                 // 规则 1
        if (closed) throw new IllegalStateException("已关闭");    // 规则 8
        Lane lane = lanes.get(event.orderId());
        if (lane == null) {
            if (lanes.size() >= 10_000) throw new RejectedExecutionException("订单数超限");   // 规则 4
            lane = new Lane();
            lanes.put(event.orderId(), lane);
            lane.queue.add(event);
            start(lane);
        } else {
            if (lane.queue.size() >= 1_000) throw new RejectedExecutionException("队列已满");  // 规则 4
            lane.queue.add(event);
        }
    }

    private void start(Lane lane) {                              // 调用时持锁
        long ticket = ++lane.ticket;
        OrderEvent head = lane.queue.peekFirst();
        lane.deadline = timer.schedule(() -> stalled(lane, head, ticket), 30, TimeUnit.SECONDS);
        // 规则 7；线程池拒绝时由超时告警兜底
        try { workers.execute(() -> run(lane, head, ticket)); }
        catch (RejectedExecutionException ex) { alarm.raise("派发被拒 " + head); }
    }

    private void run(Lane lane, OrderEvent head, long ticket) {
        Consumer<Throwable> done = error -> finish(lane, head, ticket, error);
        try { handler.handle(head, done); }                      // 规则 2
        catch (RuntimeException | Error ex) { done.accept(ex); }
    }

    private void finish(Lane lane, OrderEvent head, long ticket, Throwable error) {
        boolean current;
        synchronized (this) {
            current = lanes.get(head.orderId()) == lane && lane.ticket == ticket;   // 规则 3
            if (current) {
                lane.ticket++;
                lane.stalled = false;
                lane.deadline.cancel(false);
            }
        }
        try { if (error != null) record(head, error.toString()); }   // 规则 5：先写死信（锁外）
        finally { if (current) advance(lane, head.orderId()); }      // 再放行
    }

    private synchronized void advance(Lane lane, String orderId) {
        lane.queue.removeFirst();
        if (!lane.queue.isEmpty()) { start(lane); return; }
        lanes.remove(orderId);
        notifyAll();
    }

    private void stalled(Lane lane, OrderEvent head, long ticket) {
        synchronized (this) {
            if (lane.ticket != ticket) return;
            lane.stalled = true;
        }
        record(head, "超时");                                     // 规则 6：不放行
        alarm.raise("订单队列停住 " + head);
    }

    synchronized void skip(String orderId) {                     // 人工确认旧处理不会再写之后调用
        Lane lane = lanes.get(orderId);
        if (lane == null || !lane.stalled) return;               // 规则 6：只跳过已超时的
        lane.stalled = false;
        lane.ticket++;
        advance(lane, orderId);
    }

    private void record(OrderEvent event, String cause) {
        try { dead.save(event, cause); }
        catch (RuntimeException ex) { alarm.raise("死信写入失败 " + event + " " + cause); }
    }

    synchronized boolean close(long millis) throws InterruptedException {   // 规则 8
        closed = true;
        long end = System.currentTimeMillis() + millis;
        while (!lanes.isEmpty()) {
            long left = end - System.currentTimeMillis();
            if (left <= 0) return false;
            wait(left);
        }
        return true;
    }
}

interface Orders { String status(String orderId); void apply(String orderId, String currentStatus, String event); }
final class OrderEventHandler implements Handler {               // 调用方
    private final Orders orders;
    OrderEventHandler(Orders orders) { this.orders = orders; }
    public void handle(OrderEvent event, Consumer<Throwable> done) {
        String status = orders.status(event.orderId());          // 先重读当前状态
        orders.apply(event.orderId(), status, event.type());     // 按状态条件更新，重复事件无效
        done.accept(null);                                       // 规则 2：抛错时走不到这里，由引擎接
    }
}

final class OrderInbox {                                         // 装配和调用方
    private final OrderLanes lanes;
    OrderInbox(Orders orders, DeadLetters dead, Alarm alarm) {
        this.lanes = new OrderLanes(new OrderEventHandler(orders), dead, alarm,
                Executors.newFixedThreadPool(8), Executors.newSingleThreadScheduledExecutor());
    }
    void onMessage(String orderId, String type) {                // 抛异常时不要确认这条消息
        lanes.submit(new OrderEvent(Objects.requireNonNull(orderId), Objects.requireNonNull(type)));
    }
}
```

### 边界情况

- 空事件或空单号：入口 `onMessage` 拒绝 `null`。
- 线程池：停机时先 `close`，再由装配方关两个线程池（骨架没有写）。
- 重复事件：不合并，靠按状态条件更新。
- 并发：队列和标志全在一把锁里。上一条结束与下一条开始之间没有空隙。
- 超时后结果不明：见规则 6。`skip` 前要确认旧处理已停。
- 进程重启：内存队列丢失。骨架没有处理，丢不起就先落表再排队。
- 多实例：只保本进程内的顺序，同一订单要路由到同一节点。
- 异步处理方出错没调 `done`：靠超时告警发现。超时的事件已进死信，之后又成功的话，重放死信要能重复执行。

### 和规格卡不一样的地方

- 规格卡用事件位、重复合并。这里逐条排队不合并。事件各带内容时**这里照本页**；「只看最新状态」的听规格卡。
- 规格卡有固定的消费者线程。这里从线程池借线程，靠「队头未完成就不取下一个」保证单消费者。
- 规格卡要求处理函数先重读状态、幂等。框架不管；听规格卡，骨架在处理方里做。
- 框架没有超时、队列无上限、不排空；处理抛错只放行下一条，不留记录。骨架按规格卡和本页规则补上。
- 超时后停住是**本页的选择**，规格卡没写。框架对不回信的消息也是一直停着（它根本不计时），本页只多了死信和告警。理由：旧处理可能还在跑，放行下一条会让两条同时改一个订单。代价是这张订单要等人处理；能接受并行覆盖的场景才可以改成放行。
