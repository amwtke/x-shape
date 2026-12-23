# 对象状态不对就拒绝调用（AbstractClientHttpRequest）

[← 返回](README.md) · [规格卡](../../../shapes/S31-context-contract.md) · 实例 [`Z22-15`](cases/Z22-15.md)，部分；同类 [`Z04-03`](cases/Z04-03.md)、[`Z22-17`](cases/Z22-17.md)，均部分 · [直接看「照着写」](#照着写)

缺什么：前提是方法里的手写断言，没有声明给工具查。

## 什么时候照它写

一个对象走到某一步之后，有些调用就是写错了代码：发出的请求不能再改，关掉的客户端不能再用。

业务例子：支付请求只能发一次，发出后金额不能改；网关客户端没启动或已关闭不许建请求。

什么时候别用：状态多、要按事件流转、要落库，用状态机。

## 框架固定的流程

公开方法是 `final`：先断言，再交给子类的内部方法。

<!-- src: spring-web/src/main/java/org/springframework/http/client/AbstractClientHttpRequest.java:66-80 -->
```java
@Override
public final ClientHttpResponse execute() throws IOException {
	assertNotExecuted();
	ClientHttpResponse result = executeInternal(this.headers);
	this.executed = true;
	return result;
}

/**
 * Assert that this request has not been {@linkplain #execute() executed} yet.
 * @throws IllegalStateException if this request has been executed
 */
protected void assertNotExecuted() {
	Assert.state(!this.executed, "ClientHttpRequest already executed");
}
```

长期对象分两种错误信息：关了，还是没启动。

<!-- src: spring-context/src/main/java/org/springframework/context/support/AbstractApplicationContext.java:1270-1279 -->
```java
protected void assertBeanFactoryActive() {
	if (!this.active.get()) {
		if (this.closed.get()) {
			throw new IllegalStateException(getDisplayName() + " has been closed already");
		}
		else {
			throw new IllegalStateException(getDisplayName() + " has not been refreshed yet");
		}
	}
}
```

## 实现者写什么

子类只填 `getBodyInternal`、`executeInternal`。同一对象上的两种写请求体方式二选一：

<!-- src: spring-web/src/main/java/org/springframework/http/client/AbstractStreamingClientHttpRequest.java:61-68 -->
```java
@Override
public final void setBody(Body body) {
	Assert.notNull(body, "Body must not be null");
	assertNotExecuted();
	Assert.state(this.bodyStream == null, "Invoke either getBody or setBody; not both");

	this.body = body;
}
```

只能读一次的响应体，用比较并设置占住第一个订阅者：

<!-- src: spring-web/src/main/java/org/springframework/http/client/reactive/AbstractClientHttpResponse.java:97-108 -->
```java
	@Override
	public void subscribe(Subscriber<? super T> subscriber) {
		Objects.requireNonNull(subscriber, "Subscriber must not be null");
		if (this.subscribed.compareAndSet(false, true)) {
			this.delegate.subscribe(subscriber);
		}
		else {
			subscriber.onSubscribe(NO_OP_SUBSCRIPTION);
			subscriber.onError(new IllegalStateException("The client response body can only be consumed once"));
		}
	}
}
```

上面这层在基类里，JDK、Jetty、HttpComponents 的响应实现继承它。`ReactorClientHttpResponse` 不继承：它只在响应体已因取消而释放后再订阅时抛错，第二次订阅 Spring 自己不拦（交给 Reactor Netty，未核实）。

只能做一次的动作同理：

<!-- src: spring-context/src/main/java/org/springframework/context/support/GenericApplicationContext.java:285-291 -->
```java
protected final void refreshBeanFactory() throws IllegalStateException {
	if (!this.refreshed.compareAndSet(false, true)) {
		throw new IllegalStateException(
				"GenericApplicationContext does not support multiple refresh attempts: just call 'refresh' once");
	}
	this.beanFactory.setSerializationId(getId());
}
```

## 写错了谁来拦

运行时抛 `IllegalStateException`，编译期和启动期都不查。要当心的几处：

- `executed` 是普通字段，先查再改，不防并发重复发送。
- `executeInternal` 抛错时 `executed` 还是 `false`，同一对象能再发一次，而对方可能已经收到了。
- 每个公开入口都要自己调断言，漏一个没人发现。测试用的 `StaticApplicationContext` 直接把断言覆盖成空。

## 照着写

### 规则

1. 启动、关闭这类一次性转换用比较并设置。检查：并发调两次 `start`，只有一次成功。
2. 每个会改请求或发请求的公开入口先查状态，检查收在一个方法里。检查：关闭后建请求、改字段、发送都抛错。
3. 发送只能一次，“查”和“占”是同一步。检查：两个线程同时发，只出去一个。
4. 错误信息分清没启动、已关闭、已发出。检查：三种情况信息不同。
5. 发出后不许改，读出的集合是副本。检查：拿到请求头改它会抛错。
6. 发送抛错记为结果不明，不许在同一对象上重发，按订单号查。检查：超时后再调 `send` 抛错。
7. 响应体只读一次；不读也要丢弃，归还连接。检查：每条返回路径都走到 `close`。

### 骨架

示意，已编译，未运行（Java 21）。

<!-- skel -->
```java
import java.util.*;
import java.util.concurrent.atomic.*;

interface Body {
    String text();
    void release();   // 排掉剩余内容，归还连接
}
interface Transport {
    // 实现要自带超时
    Body call(String orderId, long cents, Map<String, String> headers);
}
final class ResultUnknown extends RuntimeException {
    ResultUnknown(String orderId, Throwable cause) { super("结果不明，按订单号查：" + orderId, cause); }
}
final class PaymentClient implements AutoCloseable {
    private enum Phase { CREATED, RUNNING, CLOSED }
    private final AtomicReference<Phase> phase = new AtomicReference<>(Phase.CREATED);
    private final Transport transport;
    PaymentClient(Transport transport) { this.transport = Objects.requireNonNull(transport); }

    void start() {
        // 规则 1：只能启动一次
        if (!phase.compareAndSet(Phase.CREATED, Phase.RUNNING))
            throw new IllegalStateException("客户端只能启动一次，当前 " + phase.get());
    }
    public void close() { phase.set(Phase.CLOSED); }

    // 规则 4：分清没启动和已关闭
    Transport requireRunning() {
        Phase p = phase.get();
        if (p == Phase.CREATED) throw new IllegalStateException("客户端还没启动");
        if (p == Phase.CLOSED) throw new IllegalStateException("客户端已经关闭");
        return transport;
    }
    PaymentRequest newRequest(String orderId) {
        requireRunning();
        return new PaymentRequest(this, Objects.requireNonNull(orderId));
    }
}
final class Reply implements AutoCloseable {
    private final Body body;
    private final AtomicBoolean consumed = new AtomicBoolean();
    Reply(Body body) { this.body = body; }
    // 规则 7：只读一次
    String read() {
        if (!consumed.compareAndSet(false, true)) throw new IllegalStateException("响应已经读过或丢弃");
        try { return body.text(); }
        finally { release(); }
    }
    public void close() {
        if (consumed.compareAndSet(false, true)) release();
    }
    // 归还连接失败只记日志，别盖掉读到的结果或原始异常
    private void release() {
        try { body.release(); }
        catch (RuntimeException e) { System.err.println("归还连接失败 " + e); }
    }
}
final class PaymentRequest {
    private final PaymentClient client;
    private final String orderId;
    private final Map<String, String> headers = new HashMap<>();
    private long cents;
    private boolean sent;
    PaymentRequest(PaymentClient client, String orderId) {
        this.client = client;
        this.orderId = orderId;
    }
    // 规则 2：检查收在一处
    private void requireUnsent() {
        client.requireRunning();
        if (sent) throw new IllegalStateException("请求已经发出：" + orderId);
    }
    synchronized void amount(long value) {
        requireUnsent();
        if (value <= 0) throw new IllegalArgumentException("金额必须为正");
        cents = value;
    }
    synchronized void header(String name, String value) {
        requireUnsent();
        headers.put(Objects.requireNonNull(name), Objects.requireNonNull(value));
    }
    // 规则 5：给出去的是只读副本
    synchronized Map<String, String> headers() { return Map.copyOf(headers); }

    Reply send() {
        Transport transport;
        Map<String, String> snapshot;
        long amount;
        synchronized (this) {
            requireUnsent();
            if (cents <= 0) throw new IllegalStateException("还没填金额");
            // 规则 3：查和占在同一把锁里
            transport = client.requireRunning();
            snapshot = Map.copyOf(headers);
            amount = cents;
            sent = true;
        }
        // 规则 6：抛错也不放开 sent
        try { return new Reply(transport.call(orderId, amount, snapshot)); }
        catch (RuntimeException e) { throw new ResultUnknown(orderId, e); }
    }
}
final class OrderPayment {
    private final PaymentClient client;
    OrderPayment(PaymentClient client) { this.client = client; }

    String pay(String orderId, long cents) {
        PaymentRequest request = client.newRequest(orderId);
        request.amount(cents);
        request.header("Idempotency-Key", orderId);
        Reply reply;
        try { reply = request.send(); }
        catch (ResultUnknown e) { return pending(orderId, e); }
        // 规则 6：请求已经发出，读响应失败同样是结果不明
        try (reply) { return reply.read(); }
        catch (RuntimeException e) { return pending(orderId, e); }
    }
    private String pending(String orderId, RuntimeException cause) {
        System.err.println("结果不明 " + orderId + " " + cause + " " + cause.getCause());
        return "PENDING";   // 交给按订单号查单的任务
    }
}
final class App {
    static String run(Transport transport, String orderId, long cents) {
        try (PaymentClient client = new PaymentClient(transport)) {
            client.start();   // 装配：启动一次，停机时关闭
            return new OrderPayment(client).pay(orderId, cents);
        }
    }
}
```

### 边界情况

- 空输入或 null：订单号、请求头为空当场抛错；金额不为正或没填不发送。
- 重复或重入：同一对象只发一次。同一订单新建两个请求骨架不拦，靠幂等键和订单表唯一约束。
- 并发：改字段和占用发送权在同一把锁里；远程调用在锁外。
- 失败或超时：发送或读响应失败都记日志、返回 `PENDING`，不重发。超时由 `Transport` 实现负责，时长按对方接口的耗时定。查单任务骨架没有写。
- 数量或时间上限：不涉及：单个请求对象。
- 长时间运行：`close` 之后在途请求照常返回；骨架没有等在途做完，需要的话见下线排空。

### 和规格卡不一样的地方

- 规格卡让状态转换返回新类型，用错的调用写不出来。接口是自己设计的就听规格卡；要套在现成的可变对象上时照本页。
- Spring 的请求对象发送失败后还能再发。听本页规则 6：支付类调用结果不明时不许重发，理由是对方可能已经扣款。
- Spring 允许子类把检查覆盖为空。听规格卡：检查由引擎做，扩展点不能关掉。
