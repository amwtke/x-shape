# 每家渠道包一层，业务只见一套（WebSocketSession）

[← 返回](README.md) · [规格卡](../../../shapes/S07-neutral-ir.md) · 实例 [`Z20-23`](cases/Z20-23.md)，贴合 · [直接看「照着写」](#照着写)

## 什么时候照它写

接了几家渠道，回调的字段和状态码各不相同，发出去的请求格式也不同，业务想两个方向都只写一遍。业务例子：聚合支付，各渠道的支付回调翻成一种内部事件，一条退款指令翻成各家的报文。
什么时候别用：只是各家抛的异常不同，改用[异常翻译](S07-exception-translator.md)。只是同一个值有几处来源，改用[按键取值](S07-property-source.md)。

## 框架固定的流程

每种容器配一个适配器。进来方向：适配器接原生回调，翻成 `TextMessage`、`BinaryMessage`、`PongMessage`，交给业务的 `WebSocketHandler`。建连和收消息时业务抛异常，就关连接（关闭回调里抛的只记告警）。

<!-- src: spring-websocket/src/main/java/org/springframework/web/socket/adapter/jetty/JettyWebSocketHandlerAdapter.java:76-88 -->
```java
@Override
public void onWebSocketBinary(ByteBuffer payload, Callback callback) {
	Assert.state(this.nativeSession != null, "No native session available");
	BinaryMessage message = new BinaryMessage(BufferUtil.copy(payload), true);
	callback.succeed();
	try {
		this.webSocketHandler.handleMessage(this.wsSession, message);
		this.nativeSession.demand();
	}
	catch (Throwable ex) {
		tryCloseWithError(ex);
	}
}
```

注意顺序：先把原生缓冲区拷一份，再 `callback.succeed()` 交还。

出去方向：业务只调 `sendMessage`。基类的 `sendMessage` 是 `final` 的，按四种消息类型分给子类的钩子，不认识的类型运行时抛异常。

<!-- src: spring-websocket/src/main/java/org/springframework/web/socket/adapter/AbstractWebSocketSession.java:88-111 -->
```java
@Override
public final void sendMessage(WebSocketMessage<?> message) throws IOException {
	checkNativeSessionInitialized();

	if (logger.isTraceEnabled()) {
		logger.trace("Sending " + message + ", " + this);
	}

	if (message instanceof TextMessage textMessage) {
		sendTextMessage(textMessage);
	}
	else if (message instanceof BinaryMessage binaryMessage) {
		sendBinaryMessage(binaryMessage);
	}
	else if (message instanceof PingMessage pingMessage) {
		sendPingMessage(pingMessage);
	}
	else if (message instanceof PongMessage pongMessage) {
		sendPongMessage(pongMessage);
	}
	else {
		throw new IllegalStateException("Unexpected WebSocketMessage type: " + message);
	}
}
```

## 实现者写什么

每种容器写两样：接回调的适配器，继承 `AbstractWebSocketSession` 填发送和关闭钩子。Jetty 的钩子只有一行转调：

<!-- src: spring-websocket/src/main/java/org/springframework/web/socket/adapter/jetty/JettyWebSocketSession.java:190-198 -->
```java
@Override
protected void sendTextMessage(TextMessage message) throws IOException {
	useSession((session, callback) -> session.sendText(message.getPayload(), callback));
}

@Override
protected void sendBinaryMessage(BinaryMessage message) throws IOException {
	useSession((session, callback) -> session.sendBinary(message.getPayload(), callback));
}
```

这里有一个静默丢字段的坑。文本和二进制消息都带着 `isLast`（这是不是最后一段），Jetty 这两个钩子都没有读它。同一个字段，标准 Jakarta 会话是传下去的（`StandardWebSocketSession.java:194-201`）。内部表示里有、某一家适配器没接上的东西，没有任何地方拒绝。

进来方向两家也不对称（从代码看）：标准适配器在处理器声明 `supportsPartialMessages()` 时按段交付（`StandardWebSocketHandlerAdapter.java:55-68`），Jetty 适配器没有问这个开关。两个适配器都没有把收到的 ping 交给处理器。

## 写错了谁来拦

编译器只要求抽象方法实现。消息类型不认识、会话还没初始化，是运行时异常。处理器抛异常时，记错误日志，用 `SERVER_ERROR` 关连接；关的时候再出错直接吞掉：

<!-- src: spring-websocket/src/main/java/org/springframework/web/socket/handler/ExceptionWebSocketHandlerDecorator.java:77-88 -->
```java
public static void tryCloseWithError(WebSocketSession session, Throwable exception, Log logger) {
	if (logger.isErrorEnabled()) {
		logger.error("Closing session due to exception for " + session, exception);
	}
	if (session.isOpen()) {
		try {
			session.close(CloseStatus.SERVER_ERROR);
		}
		catch (Throwable ignored) {
		}
	}
}
```

Jetty 适配器里还有一条静默路：处理器抛异常时原生会话已经不是打开状态，就只断开连接，不记这个异常（`JettyWebSocketHandlerAdapter.java:129-138`）。

连接建好后的出错回调和关闭回调里再抛异常，Jetty 适配器只记告警（`JettyWebSocketHandlerAdapter.java:103-127`）。

发送被中断时，Jetty 会话只恢复中断标记就正常返回，调用方以为发出去了：

<!-- src: spring-websocket/src/main/java/org/springframework/web/socket/adapter/jetty/JettyWebSocketSession.java:221-235 -->
```java
catch (ExecutionException ex) {
	Throwable cause = ex.getCause();
	if (cause instanceof IOException ioEx) {
		throw ioEx;
	}
	else if (cause instanceof UncheckedIOException uioEx) {
		throw uioEx.getCause();
	}
	else {
		throw new IOException(ex.getMessage(), cause);
	}
}
catch (InterruptedException ex) {
	Thread.currentThread().interrupt();
}
```

另外两点没人拦：

- `sendMessage` 不能并发调用。接口注释要求调用方自己同步，或套 `ConcurrentWebSocketSessionDecorator`（`WebSocketSession.java:109-118`）。
- 适配器是否把所有原生事件都转了，没有检查。漏一个回调，业务就永远收不到。

## 照着写

### 规则

1. 核心只见中立类型，渠道的原生字段名和状态码不出适配器。检查：核心里搜不到任何渠道字段名。
2. 中立事件和指令是封闭类型，核心分支不写 `default`。检查：加一种事件，编译不过。
3. 不认识的状态或缺字段，带原因拒绝，不默认成某个状态。检查：传陌生状态，返回拒绝，订单不变。
4. 出去方向装不下的字段，带原因拒绝，不静默丢。框架不拦这个。检查：给不支持附言的渠道传附言，抛异常。
5. 中立对象里不持有原生对象的引用，会被复用的数据先拷贝。检查：翻译后改原始 Map，事件不变。
6. 业务处理的异常只在入口一处接住，回「稍后重推」。检查：处理器抛异常时，渠道收到的不是成功。
7. 同一回调重复到达只生效一次；处理中的重复回「稍后重推」，不回成功。检查：同一事件并发投两次，业务只执行一次。
8. 渠道在启动时登记，重名启动失败。检查：注册两个同名适配器，构造失败。

### 骨架

示意，已编译，未运行（Java 21）。

<!-- skel -->
```java
import java.util.*;
import java.util.concurrent.ConcurrentHashMap;

// 规则 1、2：中立类型，封闭
sealed interface PayEvent permits Paid, Failed {
    String eventId();
    String orderId();
}
record Paid(String eventId, String orderId, long cents) implements PayEvent {
    Paid {
        Objects.requireNonNull(eventId);
        Objects.requireNonNull(orderId);
        if (cents <= 0) throw new IllegalArgumentException("金额必须为正");
    }
}
record Failed(String eventId, String orderId, String reason) implements PayEvent {
    Failed { Objects.requireNonNull(eventId); Objects.requireNonNull(orderId); }
}
record Refund(String refundId, String orderId, long cents, String note) {    // note 可为 null
    Refund {
        Objects.requireNonNull(refundId);
        Objects.requireNonNull(orderId);
        if (cents <= 0) throw new IllegalArgumentException("金额必须为正");
    }
}

final class Untranslatable extends RuntimeException {
    Untranslatable(String reason) { super(reason); }
}

interface ChannelAdapter {
    String channel();
    PayEvent decode(Map<String, String> raw);          // 翻不了抛 Untranslatable
    Map<String, String> encode(Refund refund);         // 装不下抛 Untranslatable
}

final class AcmeAdapter implements ChannelAdapter {    // 这家不支持退款附言
    public String channel() { return "acme"; }
    public PayEvent decode(Map<String, String> raw) {
        Map<String, String> m = new HashMap<>(raw);    // 规则 5：拷一份；null 值按缺字段处理
        String id = need(m, "notify_id"), order = need(m, "out_no");
        return switch (need(m, "st")) {
            case "S" -> new Paid(id, order, Long.parseLong(need(m, "fen")));
            case "F" -> new Failed(id, order, m.getOrDefault("msg", "未说明"));
            default -> throw new Untranslatable("不认识的状态 st=" + m.get("st"));   // 规则 3
        };
    }
    public Map<String, String> encode(Refund r) {
        if (r.note() != null) throw new Untranslatable("acme 不支持退款附言");    // 规则 4
        return Map.of("out_no", r.orderId(), "refund_no", r.refundId(), "fen", Long.toString(r.cents()));
    }
    private static String need(Map<String, String> m, String k) {
        String v = m.get(k);
        if (v == null || v.isBlank()) throw new Untranslatable("缺字段 " + k);    // 规则 3
        return v;
    }
}

interface Orders {
    void markPaid(String orderId, long cents);         // 自己要校验状态和金额
    void markFailed(String orderId, String reason);
}

enum Ack { OK, RETRY_LATER, REJECTED }
enum Seen { PROCESSING, DONE }

final class PayHub {                                   // 唯一入口
    private static final System.Logger LOG = System.getLogger("pay");
    private final Map<String, ChannelAdapter> adapters = new HashMap<>();   // 只在构造器里写
    private final Map<String, Seen> seen = new ConcurrentHashMap<>();       // 生产换成唯一键表
    private final Orders orders;

    PayHub(List<ChannelAdapter> all, Orders orders) {
        for (ChannelAdapter a : all)
            if (adapters.put(a.channel(), a) != null)                       // 规则 8
                throw new IllegalStateException("渠道重名: " + a.channel());
        this.orders = Objects.requireNonNull(orders);
    }

    Ack onCallback(String channel, Map<String, String> raw) {
        if (raw == null) return Ack.REJECTED;
        PayEvent event;
        try {
            event = adapter(channel).decode(raw);
        } catch (Untranslatable | IllegalArgumentException e) {   // 规则 3：报文本身不对
            LOG.log(System.Logger.Level.WARNING, "回调翻不了: " + channel, e);
            return Ack.REJECTED;
        } catch (RuntimeException e) {                  // 规则 6：适配器自己的故障，让渠道重推
            LOG.log(System.Logger.Level.ERROR, "翻译出错: " + channel, e);
            return Ack.RETRY_LATER;
        }
        String key = channel + ":" + event.eventId();
        Seen before = seen.putIfAbsent(key, Seen.PROCESSING);               // 规则 7
        if (before != null) return before == Seen.DONE ? Ack.OK : Ack.RETRY_LATER;
        boolean done = false;
        try {
            handle(event);
            done = true;
            return Ack.OK;
        } catch (RuntimeException e) {                  // 规则 6
            LOG.log(System.Logger.Level.ERROR, "处理失败: " + key, e);
            return Ack.RETRY_LATER;
        } finally {
            if (done) seen.put(key, Seen.DONE);
            else seen.remove(key);
        }
    }

    private void handle(PayEvent event) {
        switch (event) {                                // 规则 2：没有 default
            case Paid p -> orders.markPaid(p.orderId(), p.cents());
            case Failed f -> orders.markFailed(f.orderId(), f.reason());
        }
    }

    Map<String, String> refundRequest(String channel, Refund refund) {      // 发出去之前先翻
        return adapter(channel).encode(Objects.requireNonNull(refund));
    }

    private ChannelAdapter adapter(String channel) {
        ChannelAdapter a = adapters.get(channel);
        if (a == null) throw new Untranslatable("没有这个渠道: " + channel);
        return a;
    }
}
```

### 边界情况

- 空输入或 null：原始报文为 `null` 或缺字段、金额解析不了，都回 `REJECTED`。
- 重复或重入：按「渠道加事件号」去重。进程重启后记录丢失，生产要用数据库唯一键，和改订单放在同一事务。
- 并发：处理中的重复回 `RETRY_LATER`。同一订单的「成功」和「失败」两个事件先后乱到，骨架没有处理，`Orders` 里按状态机挡住；挡住时记下来后正常返回，抛异常会让渠道一直重推。
- 失败或超时后结果不明：处理失败会删掉记录等重推，所以 `Orders` 的操作要能重做。退款请求发出后超时，用 `refundId` 查单再决定。
- 上限：`seen` 只增不减，换成库表时加保留期。
- 长时间运行：回调入口里不要做慢事，渠道会超时重推。
- 验签：骨架没有处理。要放在适配器里，翻译之前做。

### 和规格卡不一样的地方

- 框架里 Jetty 适配器没接的字段（`isLast`）直接忽略。规格卡要求带原因拒绝。业务代码听规格卡。
- 框架的适配器包着原生会话，发送时现翻。规格卡要求规范对象不可变、不持有来源类型。业务代码听规格卡：报文类数据拷成不可变对象；只有长连接这种本身就是「活的对象」时，照本页包一层接口。
- 框架里业务抛异常就关连接。回调场景不适用。业务代码听本页骨架：回「稍后重推」。
