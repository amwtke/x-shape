# 下游要了才收，不要就停收（AbstractListenerWebSocketSession）

[← 返回](README.md) · [构形说明](../../../shapes/X13-limits-and-backpressure.md) · 实例 [`Z27-14`](cases/Z27-14.md)，贴合 · [直接看「照着写」](#照着写)

现有变体都不合适：[S27](../../../shapes/S27-watermark-backpressure.md) 靠积压量的高低两条水位决定停放。这里没有水位，只看下游还要不要。[S25](../../../shapes/S25-constraint-aggregation.md)、[S26](../../../shapes/S26-hierarchical-charge.md) 管额度怎么定、怎么记，也对不上。

**到上限后怎么办：五种写法怎么选**

| 到上限后 | 什么时候选 | 页 |
|---|---|---|
| 让新来的有界地等，或当场拒；长任务受理后排队 | 限同时在场的个数，走一个腾一个 | [名额闸](NEW-concurrency-throttle.md) |
| 停收，下游再要时续收 | 下游要多少给多少，上游能暂停 | [按需放行](NEW-demand-backpressure.md) |
| 这一次直接失败 | 限单个请求自己的大小或步数，不跨请求记账 | [单次死上限](NEW-hard-cap.md) |
| 换个地方继续收，再越一条线才拒 | 内容必须收下，内存放不下 | [越线转存](NEW-spill-to-disk.md) |
| 丢最旧的，或断开对方 | 往慢的一方推消息，不能让它拖住自己 | [丢旧或断开](NEW-drop-or-disconnect.md) |

## 什么时候照它写

上游是「来了就推给你」，下游是「处理完一批再要」。中间不能无限堆，而上游有办法暂停。

业务例子：从消息队列拉订单做风控审核。审核端说「再给我 1 单」才拉下一单；没要就暂停拉取。

别用的时候：上游停不下来（比如别人主动回调你）。那只能定长缓冲加溢出处理，或丢旧、断开。

## 框架固定的流程

能暂停的适配器直接给出流；不能暂停的套一个 8192 条的缓冲。

<!-- src: spring-webflux/src/main/java/org/springframework/web/reactive/socket/adapter/AbstractListenerWebSocketSession.java:100-105 -->
```java
@Override
public Flux<WebSocketMessage> receive() {
	return (canSuspendReceiving() ?
			Flux.from(this.receivePublisher) :
			Flux.from(this.receivePublisher).onBackpressureBuffer(RECEIVE_BUFFER_SIZE));
}
```

读循环把需求额度用完就调 `readingPaused()`。停完还要再看一眼：停的过程中可能又来了需求。

<!-- src: spring-web/src/main/java/org/springframework/http/server/reactive/AbstractListenerReadPublisher.java:391-401 -->
```java
else {
	publisher.readingPaused();
	if (publisher.changeState(READING, NO_DEMAND)) {
		if (!publisher.handlePendingCompletionOrError()) {
			// Demand may have arrived since readAndPublish returned
			long r = publisher.demand;
			if (r > 0) {
				publisher.changeToDemandState(NO_DEMAND);
			}
		}
	}
```

续收在另一头：有了需求就调 `checkOnDataAvailable()`，这里先恢复，再取积压。

<!-- src: spring-webflux/src/main/java/org/springframework/web/reactive/socket/adapter/AbstractListenerWebSocketSession.java:244-259 -->
```java
@Override
protected void checkOnDataAvailable() {
	resumeReceiving();
	int size = this.pendingMessages.size();
	if (rsReadLogger.isTraceEnabled()) {
		rsReadLogger.trace(getLogPrefix() + "checkOnDataAvailable (" + size + " pending)");
	}
	if (size > 0) {
		onDataAvailable();
	}
}

@Override
protected void readingPaused() {
	suspendReceiving();
}
```

## 实现者写什么

接收方向三个方法：能不能暂停、暂停、恢复（发送另要实现 `sendMessage`）。Tomcat 版用一个标志位保证重复调用无害。

<!-- src: spring-webflux/src/main/java/org/springframework/web/reactive/socket/adapter/TomcatWebSocketSession.java:46-63 -->
```java
@Override
protected boolean canSuspendReceiving() {
	return true;
}

@Override
protected void suspendReceiving() {
	if (SUSPENDED.compareAndSet(this, 0, 1)) {
		((WsSession) getDelegate()).suspend();
	}
}

@Override
protected void resumeReceiving() {
	if (SUSPENDED.compareAndSet(this, 1, 0)) {
		((WsSession) getDelegate()).resume();
	}
}
```

父类 `StandardWebSocketSession` 的 `canSuspendReceiving()` 返回 false，暂停和恢复是空方法。
发送方向同理：写之前置「未就绪」，发送成功的回调里置「就绪」（同目录 `StandardWebSocketSession.java` 的 `SendProcessorCallback`）。

Jetty 版不走这套基类，按需求一条一条向容器要：

<!-- src: spring-webflux/src/main/java/org/springframework/web/reactive/socket/adapter/JettyWebSocketSession.java:103-124 -->
```java
boolean demand = false;
this.lock.lock();
try {
	if (!this.awaitingMessage) {
		throw new IllegalStateException();
	}
	this.awaitingMessage = false;
	if (this.requested > 0) {
		if (this.requested != Long.MAX_VALUE) {
			this.requested--;
		}
		this.awaitingMessage = true;
		demand = true;
	}
}
finally {
	this.lock.unlock();
}

if (demand) {
	getDelegate().demand();
}
```

## 写错了谁来拦

三个方法漏写，编译器报错。暂停写成空方法却返回「能暂停」：没人拦。收消息时入队失败才抛错：

<!-- src: spring-webflux/src/main/java/org/springframework/web/reactive/socket/adapter/AbstractListenerWebSocketSession.java:273-278 -->
```java
if (!this.pendingMessages.offer(message)) {
	discardData();
	throw new IllegalStateException(
			"Too many messages. Please ensure WebSocketSession.receive() is subscribed to.");
}
onDataAvailable();
```

要当心的几处：

- **积压再多也不会报上面这个错。** 队列是 `Queues.unbounded(...)` 建的（同文件 236 行），`offer` 不会因为满而失败（推断）。不能暂停又没人订阅 `receive()` 时，内存会一直涨（推断）。
- 接收流被取消或出错后，队列换成 `Queues.empty()`（284 行）。这之后再到的消息才会走到这个错（推断）。
- 8192 条缓冲只在「不能暂停」时套上。
- `send()` 只许调一次，第二次返回错误。Jetty 版没有这个限制。
- Jetty 版的 `handleError` 是空方法，出错不会传进接收流。

## 照着写

### 规则

1. 只有下游给了额度才向上游要数据；额度用完立即暂停。检查：没调 `request` 时一条也不投递。
2. 暂停和恢复只在状态真的变化时调一次。检查：连续两次 `request` 只恢复一次。
3. 判断额度和开关上游在同一把锁里做，中间插不进新额度。检查：开关只在一个持锁方法里。
4. 上游停不下来或暂停不立即生效时，多推来的放定长缓冲，满了抛错让上游重投。检查：缓冲有容量，没有无界队列。
5. 刚建好就处于暂停状态，等第一次要数据。检查：构造后、`request` 前上游是暂停的。
6. 一条处理抛错，记到失败处，额度照扣，后面的继续。检查：让下游抛错，上游仍能被暂停和恢复。
7. 装配时校验缓冲容量大于 0、失败处理不为空。检查：配错时启动失败。

### 骨架

示意，已编译，未运行（Java 21）。

<!-- skel -->
```java
import java.util.*;
import java.util.function.BiConsumer;
import java.util.function.Consumer;

record Order(String id, long cents) {}
/** 外部依赖：能暂停的消息队列。抛异常表示没收下，队列稍后重投。 */
interface OrderQueue {
    void pause();
    void resume();
    void onMessage(Consumer<Order> handler);
}

class BufferFullException extends RuntimeException {
    BufferFullException(String id) { super("缓冲已满，订单 " + id + " 请重投"); }
}

final class DemandBridge {
    private final OrderQueue queue;
    private final int capacity;
    private final Consumer<Order> downstream;
    private final BiConsumer<Order, RuntimeException> failed;
    private final Deque<Order> buffer = new ArrayDeque<>();
    private long demand;
    private boolean paused = true;
    private boolean draining;

    DemandBridge(OrderQueue queue, int capacity, Consumer<Order> downstream,
                 BiConsumer<Order, RuntimeException> failed) {
        // 规则 7：装配时查
        if (capacity <= 0) throw new IllegalArgumentException("capacity 必须大于 0");
        this.queue = Objects.requireNonNull(queue);
        this.capacity = capacity;
        this.downstream = Objects.requireNonNull(downstream);
        this.failed = Objects.requireNonNull(failed);
        queue.pause();                       // 规则 5：建好先暂停
    }

    void start() { queue.onMessage(this::push); }

    /** 下游说“再给我 n 单”。 */
    synchronized void request(long n) {
        if (n <= 0) throw new IllegalArgumentException("n 必须大于 0");
        long sum = demand + n;
        demand = sum < 0 ? Long.MAX_VALUE : sum;   // 防溢出
        drain();
    }

    synchronized void push(Order order) {
        Objects.requireNonNull(order);
        // 规则 4：定长缓冲，满了明确拒收
        if (buffer.size() >= capacity) {
            throw new BufferFullException(order.id());
        }
        buffer.addLast(order);
        drain();
    }

    // 只从持锁的方法里调。下游在处理里又调 request 时，由外层循环接着发，不递归
    private void drain() {
        if (draining) return;
        draining = true;
        try {
            // 规则 1：有额度才投递
            while (demand > 0 && !buffer.isEmpty()) {
                Order next = buffer.removeFirst();
                demand--;                    // 规则 6：先扣额度，处理抛错也扣过了
                try {
                    downstream.accept(next);
                } catch (RuntimeException e) {
                    failed.accept(next, e);  // 规则 6：记下，继续下一条
                }
            }
        } finally {
            draining = false;
            toggle();
        }
    }

    // 规则 3：和额度判断同一把锁
    private void toggle() {
        boolean wantMore = demand > 0 && buffer.isEmpty();
        if (wantMore && paused) {            // 规则 2：状态变了才动开关
            paused = false;
            queue.resume();
        } else if (!wantMore && !paused) {
            paused = true;                   // 规则 1、2：额度用完立即停
            queue.pause();
        }
    }
}

/** 调用方：风控审核，审完一单再要一单。 */
final class RiskReviewService {
    private DemandBridge bridge;
    private final List<String> deadLetters = new ArrayList<>();

    void start(OrderQueue queue) {
        bridge = new DemandBridge(queue, 100, this::review,
                (order, e) -> {
                    deadLetters.add(order.id());
                    bridge.request(1);       // 失败的也要补要下一单
                });
        bridge.start();
        bridge.request(1);
    }

    private void review(Order order) {
        if (order.cents() < 0) throw new IllegalArgumentException("金额为负");
        bridge.request(1);                   // 审完才要下一单
    }
}
```

### 边界情况

- 空输入或 null：订单为 null 抛错；`request` 的数不大于 0 抛错。
- 重复或重入：下游在处理里调 `request` 不会递归。队列重投造成的重复订单骨架没有处理，业务里按订单号去重。
- 并发：全部状态在一把锁里。下游处理时也持锁，慢的审核要交给别的线程，审完再调 `request(1)`。
- 失败或超时后结果不明：下游抛 `RuntimeException` 进失败处理。进程崩溃时缓冲里的订单是否丢，取决于队列什么时候确认，骨架没有处理确认。
- 数量或时间上限：缓冲定长。下游一直不要，上游就一直停着，骨架没有超时告警。
- 长时间运行：失败清单示意用内存列表，真实业务要落死信队列。

### 和规格卡不一样的地方

- 变体是 `NEW`，没有规格卡。和[构形页](../../../shapes/X13-limits-and-backpressure.md)的 S27 比：没有高低水位，停放只看下游的额度。下游是「要几条给几条」时照本页；下游只能看积压量时照 S27。
- 停不了的上游，Spring 退回 8192 条缓冲，会话内部队列还是无界的。业务代码照规则 4，不照 Spring。
