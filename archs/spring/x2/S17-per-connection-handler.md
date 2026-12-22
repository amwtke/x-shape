# 每条连接一个处理器实例，断开就销毁（PerConnectionWebSocketHandler）

[← 返回](README.md) · [规格卡](../../../shapes/S17-per-tenant-instance.md) · 实例 `Z20-25`，部分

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

规则：

1. 会话状态只放实例字段，不放静态变量和单例。
2. 建和销成对：建成功才记账，关闭时在 `finally` 里移除。
3. 关闭回调对「没有实例」要能容忍，不能再抛错盖住原始原因。
4. 实例里占的资源在销毁方法里释放，不依赖垃圾回收。
5. 加空闲超时，兜住收不到关闭事件的连接。

示意，已编译，未运行（Java）：

```text
interface ReviewSession { void onMessage(String text); void close(); }   // 两者可能并发，实现自己挡
final class SessionHost {
    private record Slot(ReviewSession s, AtomicLong seen) {}
    private final Map<String, Slot> live = new ConcurrentHashMap<>();
    private final Supplier<ReviewSession> factory;
    SessionHost(Supplier<ReviewSession> factory) { this.factory = factory; }

    void onOpen(String connId) {
        ReviewSession s = factory.get();          // 失败就直接抛，什么都没记
        if (live.putIfAbsent(connId, new Slot(s, new AtomicLong(System.nanoTime()))) != null) {
            s.close();
            throw new IllegalStateException("连接重复: " + connId);
        }
    }
    void onMessage(String connId, String text) {
        Slot slot = live.get(connId);
        if (slot == null) throw new IllegalStateException("没有会话: " + connId);
        slot.seen().set(System.nanoTime());
        slot.s().onMessage(text);
    }
    void onClose(String connId) {
        Slot slot = live.remove(connId);          // 重复关闭无害
        if (slot != null) slot.s().close();
    }
    void sweep(long idleNanos) {                  // 定时调用，兜住没来的关闭事件
        live.forEach((id, slot) -> {
            if (System.nanoTime() - slot.seen().get() > idleNanos && live.remove(id, slot)) {
                try { slot.s().close(); }         // 一个关不掉不耽误别的
                catch (RuntimeException e) { System.err.println("关闭失败 " + id + ": " + e); }
            }
        });
    }
}
```

和规格卡不一样的地方：

- 按连接起实例，不按租户。
- 只有一个处理器类，没有「多个模块各自登记建、拆动作」，也就没有逆序拆除和半途回滚。
