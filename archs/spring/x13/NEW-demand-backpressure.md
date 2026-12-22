# 下游要了才收，不要就停收（AbstractListenerWebSocketSession）

[← 返回](README.md) · [构形说明](../../../shapes/X13-limits-and-backpressure.md) · 实例 `Z27-14`，贴合

现有变体都不合适：[S27](../../../shapes/S27-watermark-backpressure.md) 靠积压量的高低两条水位决定停放。这里没有水位，只看下游还要不要。[S25](../../../shapes/S25-constraint-aggregation.md)、[S26](../../../shapes/S26-hierarchical-charge.md) 管额度怎么定、怎么记，也对不上。

**到上限后怎么办：五种写法怎么选**

| 到上限后 | 什么时候选 | 页 |
|---|---|---|
| 让新来的等，或当场拒 | 限同时在场的个数，走一个腾一个 | [名额闸](NEW-concurrency-throttle.md) |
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

规则：

1. 只有下游给了额度才向上游要数据；额度用完立即暂停。
2. 暂停和恢复要能重复调用。用标志位比较后再动真开关。
3. 暂停之后再查一次额度，有就恢复。
4. 上游停不了时，缓冲必须定长，并写明满了怎么办。
5. 刚建好就处于暂停状态，等第一次要数据。

示意，已编译，未运行（Java）：

<!-- stub: record Order(String id) {} interface OrderQueue { void pause(); void resume(); } -->

```text
final class OrderPuller {
    private final OrderQueue queue;      // 支持 pause/resume
    private long demand;
    private boolean paused = true;

    OrderPuller(OrderQueue queue) {
        this.queue = queue;
        queue.pause();
    }

    synchronized void request(long n) {
        long sum = demand + n;
        demand = n > 0 && sum < demand ? Long.MAX_VALUE : sum;   // 防溢出
        if (demand > 0 && paused) {
            paused = false;
            queue.resume();
        }
    }

    // 整个方法持锁，判断额度和暂停之间插不进新额度（规则 3）
    synchronized void onOrder(Order order, Consumer<Order> review) {
        demand--;
        try { review.accept(order); }
        finally {                                   // 处理抛错也要能暂停
            if (demand <= 0 && !paused) {
                paused = true;
                queue.pause();
            }
        }
    }
}
```

骨架假定队列一次只推一条，且暂停立即生效。真实队列多推的几条要放进定长缓冲。

和构形页不一样的地方：

- 没有高低水位，停放只看需求额度。
- 停不了的上游退回定长缓冲。
