# 每条连接一个处理器实例，断开就销毁（PerConnectionWebSocketHandler）

[← 返回](README.md) · [规格卡](../../../shapes/S17-per-tenant-instance.md) · 实例 `Z20-25`，部分 · [直接看「照着写」](#照着写)

## 什么时候照它写

处理器要攒这一条连接的状态，不想自己维护「连接到状态」的一堆 Map。
业务例子：客服审批会话，每条连接记着当前审批单、已收的分片、操作人。
别什么时候用：处理器无状态时用单例。状态要在重连后还在，就得存外部，不能放实例里。

## 框架固定的流程

连上时建一个新实例并记账，之后按会话取。

<!-- src: spring-websocket/src/main/java/org/springframework/web/socket/handler/PerConnectionWebSocketHandler.java:66-76 -->
```java
@Override
public void afterConnectionEstablished(WebSocketSession session) throws Exception {
	WebSocketHandler handler = this.provider.getHandler();
	this.handlers.put(session, handler);
	handler.afterConnectionEstablished(session);
}

@Override
public void handleMessage(WebSocketSession session, WebSocketMessage<?> message) throws Exception {
	getHandler(session).handleMessage(session, message);
}
```

关闭时先通知实例，`finally` 里销毁。

<!-- src: spring-websocket/src/main/java/org/springframework/web/socket/handler/PerConnectionWebSocketHandler.java:84-91 -->
```java
public void afterConnectionClosed(WebSocketSession session, CloseStatus closeStatus) throws Exception {
	try {
		getHandler(session).afterConnectionClosed(session, closeStatus);
	}
	finally {
		destroyHandler(session);
	}
}
```

取不到实例就抛错。

<!-- src: spring-websocket/src/main/java/org/springframework/web/socket/handler/PerConnectionWebSocketHandler.java:99-105 -->
```java
private WebSocketHandler getHandler(WebSocketSession session) {
	WebSocketHandler handler = this.handlers.get(session);
	if (handler == null) {
		throw new IllegalStateException("WebSocketHandler not found for " + session);
	}
	return handler;
}
```

## 实现者写什么

只给处理器的类。实例由容器创建和销毁，所以依赖注入和销毁回调照常生效。

<!-- src: spring-websocket/src/main/java/org/springframework/web/socket/handler/BeanCreatingHandlerProvider.java:45-49 -->
```java
public void destroy(T handler) {
	if (this.beanFactory != null) {
		this.beanFactory.destroyBean(handler);
	}
}
```
<!-- src: spring-websocket/src/main/java/org/springframework/web/socket/handler/BeanCreatingHandlerProvider.java:56-63 -->
```java
public T getHandler() {
	if (this.beanFactory != null) {
		return this.beanFactory.createBean(this.handlerType);
	}
	else {
		return BeanUtils.instantiateClass(this.handlerType);
	}
}
```

## 写错了谁来拦

会话没有对应实例时抛 `IllegalStateException`（上面第 101-102 行）。销毁抛错只记 warn：

<!-- src: spring-websocket/src/main/java/org/springframework/web/socket/handler/PerConnectionWebSocketHandler.java:107-119 -->
```java
private void destroyHandler(WebSocketSession session) {
	WebSocketHandler handler = this.handlers.remove(session);
	try {
		if (handler != null) {
			this.provider.destroy(handler);
		}
	}
	catch (Throwable ex) {
		if (logger.isWarnEnabled()) {
			logger.warn("Error while destroying " + handler, ex);
		}
	}
}
```

拦不住的几种：

- 代理对象没交给容器（自己 `new` 出来直接用）：拿不到 `BeanFactory`，实例是直接反射建的，没有注入，也不会调销毁回调。
- 处理器类自己的 `supportsPartialMessages()` 不起作用，以代理构造器参数为准（默认 `false`）。
- 建实例失败时没记账，随后的关闭回调会再报一次「找不到」（推断）。
- 关闭回调没来，实例就一直留在表里（推断，移除只发生在 `afterConnectionClosed`）。

## 照着写

### 规则

1. 会话状态只放会话实例的字段，不放静态变量和单例。检查：会话类没有静态可变字段。
2. 实例建成功才记账；关闭时从表里移除并调 `close()`。检查：工厂抛错后表里没有这条连接。
3. 关闭回调遇到「没有实例」直接返回。检查：连续关两次不抛错。
4. 实例占的资源在 `close()` 里释放，不靠垃圾回收。检查：关闭后缓冲区已清。
5. 加空闲超时清扫，兜住收不到关闭事件的连接。检查：不发关闭事件，超时后表里没有它。
6. 同一个实例上的处理消息和关闭不并发，关闭后不再处理。检查：关闭后再来消息抛错。
7. 某个实例关闭失败只记下，不耽误别的。检查：一个 `close()` 抛错，清扫继续。
8. 同一连接号重复打开要拒绝，且不动原来的实例。检查：第二次打开抛错后，第一条仍能用。

### 骨架

示意，已编译，未运行（Java 21）。

<!-- skel -->
```java
import java.util.*;
import java.util.concurrent.*;
import java.util.function.*;

interface Approvals { boolean approve(String approvalId, String operator, String comment); }

/** 一条连接一个实例。规则 1：状态全在实例字段里。 */
final class ReviewSession implements AutoCloseable {
    private final Approvals approvals;
    private final String approvalId, operator;
    private final StringBuilder comment = new StringBuilder();
    ReviewSession(Approvals approvals, String approvalId, String operator) {
        this.approvals = approvals;
        this.approvalId = Objects.requireNonNull(approvalId);
        this.operator = Objects.requireNonNull(operator);
    }
    String onMessage(String text) {
        if ("commit".equals(text))
            return approvals.approve(approvalId, operator, comment.toString()) ? "OK" : "ALREADY_DONE";
        if (comment.length() + text.length() > 4000) throw new IllegalArgumentException("意见超长");
        comment.append(text);
        return "MORE";
    }
    @Override public void close() { comment.setLength(0); }   // 规则 4：释放占用
}

final class SessionHost {
    private static final class Slot {
        final ReviewSession session;
        long seen = System.nanoTime();
        boolean closed;
        Slot(ReviewSession s) { session = s; }
    }
    private final Map<String, Slot> live = new ConcurrentHashMap<>();

    void onOpen(String connId, Supplier<ReviewSession> factory) {
        ReviewSession s = factory.get();              // 规则 2：建失败就抛，什么都没记
        if (live.putIfAbsent(connId, new Slot(s)) != null) {
            s.close();                                // 规则 8：只丢新的，原来的不动
            throw new IllegalStateException("连接重复: " + connId);
        }
    }
    String onMessage(String connId, String text) {
        Objects.requireNonNull(text, "text");
        Slot slot = live.get(connId);
        if (slot == null) throw new IllegalStateException("没有会话: " + connId);
        synchronized (slot) {                         // 规则 6：和关闭互斥
            if (slot.closed) throw new IllegalStateException("会话已关闭: " + connId);
            slot.seen = System.nanoTime();
            return slot.session.onMessage(text);
        }
    }
    void onClose(String connId) {
        Slot slot = live.remove(connId);
        if (slot == null) return;                     // 规则 3：重复关闭无害
        destroy(connId, slot);                        // 规则 2：移除后销毁
    }
    void sweep(long idleNanos) {                      // 规则 5：定时清扫
        live.forEach((id, slot) -> {
            synchronized (slot) {
                if (System.nanoTime() - slot.seen > idleNanos && live.remove(id, slot)) destroy(id, slot);
            }
        });
    }
    void shutdown() { List.copyOf(live.keySet()).forEach(this::onClose); }
    private void destroy(String id, Slot slot) {
        synchronized (slot) {
            slot.closed = true;
            try { slot.session.close(); }             // 规则 7：失败只记下
            catch (RuntimeException e) { System.err.println("关闭失败 " + id + ": " + e); }
        }
    }
}

final class InMemoryApprovals implements Approvals {
    private final Map<String, String> done = new ConcurrentHashMap<>();
    public boolean approve(String approvalId, String operator, String comment) {
        return done.putIfAbsent(approvalId, operator + ": " + comment) == null;   // 只批一次
    }
}

final class ReviewEndpoint implements AutoCloseable {   // 装配和调用方：接到 WebSocket 回调上
    private final SessionHost host = new SessionHost();
    private final Approvals approvals = new InMemoryApprovals();
    private final ScheduledExecutorService timer = Executors.newSingleThreadScheduledExecutor();

    ReviewEndpoint() {
        timer.scheduleWithFixedDelay(() -> host.sweep(TimeUnit.MINUTES.toNanos(10)),
                1, 1, TimeUnit.MINUTES);
    }
    void connected(String connId, String approvalId, String user) {
        host.onOpen(connId, () -> new ReviewSession(approvals, approvalId, user));
    }
    String received(String connId, String text) { return host.onMessage(connId, text); }
    void disconnected(String connId) { host.onClose(connId); }
    @Override public void close() { timer.shutdown(); host.shutdown(); }
}
```

### 边界情况

- 空输入或 null：审批单号、操作人、消息为 null 抛错。`connId` 为 null 时并发表抛 `NullPointerException`。
- 重复：重复打开被拒，重复关闭无害，重复提交返回 `ALREADY_DONE`。
- 并发：同一连接串行处理，不同连接并行。审批调用卡住会挡住本连接的关闭，清扫线程也会跟着卡住，业务里要给调用设超时。
- 超时后结果不明：`approve` 抛错时不知道批没批。重连后再提交一次，靠「只批一次」兜住。
- 上限与长时间运行：意见限 4000 字。连接总数没有上限，业务里要在 `onOpen` 前限制。
- 重连：状态随连接丢掉。要续传就存到外部。

### 和规格卡不一样的地方

- 按连接起实例，不按租户。需求是「每个租户一份」时听规格卡。
- 只有一个会话类，没有「多个模块各自登记建、拆动作」，也就没有逆序拆除和半途回滚。有两个以上模块参与开通时听规格卡。
- 规格卡要求状态由引擎按键分配。这里状态就是实例字段。**这里照本页**：单模块、生命周期跟着连接时，实例字段更直接。
