# 键重复、查不到都报错（SubProtocolWebSocketHandler）

[← 返回](README.md) · [规格卡](../../../shapes/S02-registry-match-table.md) · 实例 `Z20-01`，贴合

和 [按键选目标库](S02-routing-data-source.md) 怎么选：缺省照本页写，查不到就报错。
只有「默认处理方对任何键都给得出正确结果」时，才考虑那一页的兜底写法。
订单、支付、租户数据这类走错一家就出事的，一律报错。

## 什么时候照它写

每个实现自己声明认哪几个键，引擎汇总成表，请求带着键来查。
业务例子：支付回调按渠道编码找处理器，一个处理器可认多个编码。
什么时候别用：键到实现的对应只有两三条且不会增加时，写 `switch`。

## 框架固定的流程

登记：逐个键放进表；同一个键已经属于别人就抛错。

<!-- src: spring-websocket/src/main/java/org/springframework/web/socket/messaging/SubProtocolWebSocketHandler.java:134-150 -->
```java
	public void addProtocolHandler(SubProtocolHandler handler) {
		List<String> protocols = handler.getSupportedProtocols();
		if (CollectionUtils.isEmpty(protocols)) {
			if (logger.isErrorEnabled()) {
				logger.error("No sub-protocols for " + handler);
			}
			return;
		}
		for (String protocol : protocols) {
			SubProtocolHandler replaced = this.protocolHandlerLookup.put(protocol, handler);
			if (replaced != null && replaced != handler) {
				throw new IllegalStateException("Cannot map " + handler +
						" to protocol '" + protocol + "': already mapped to " + replaced + ".");
			}
		}
		this.protocolHandlers.add(handler);
	}
```

分派：有键就查表，查不到抛错。没有键时用默认处理器，或唯一的那个，否则抛错。

<!-- src: spring-websocket/src/main/java/org/springframework/web/socket/messaging/SubProtocolWebSocketHandler.java:443-463 -->
```java
		SubProtocolHandler handler;
		if (StringUtils.hasLength(protocol)) {
			handler = this.protocolHandlerLookup.get(protocol);
			if (handler == null) {
				throw new IllegalStateException(
						"No handler for '" + protocol + "' among " + this.protocolHandlerLookup);
			}
		}
		else {
			if (this.defaultProtocolHandler != null) {
				handler = this.defaultProtocolHandler;
			}
			else if (this.protocolHandlers.size() == 1) {
				handler = this.protocolHandlers.iterator().next();
			}
			else {
				throw new IllegalStateException("Multiple protocol handlers configured and " +
						"no protocol was negotiated. Consider configuring a default SubProtocolHandler.");
			}
		}
		return handler;
```

设默认处理器时，只有表还是空的，它才顺带登记进表。

<!-- src: spring-websocket/src/main/java/org/springframework/web/socket/messaging/SubProtocolWebSocketHandler.java:164-169 -->
```java
	public void setDefaultProtocolHandler(@Nullable SubProtocolHandler defaultProtocolHandler) {
		this.defaultProtocolHandler = defaultProtocolHandler;
		if (this.protocolHandlerLookup.isEmpty()) {
			setProtocolHandlers(Collections.singletonList(defaultProtocolHandler));
		}
	}
```

## 实现者写什么

接口里声明键的方法。

<!-- src: spring-websocket/src/main/java/org/springframework/web/socket/messaging/SubProtocolHandler.java:35-38 -->
```java
	/**
	 * Return the list of sub-protocols supported by this handler (never {@code null}).
	 */
	List<String> getSupportedProtocols();
```

自带的 STOMP 实现认三个版本名。

<!-- src: spring-websocket/src/main/java/org/springframework/web/socket/messaging/StompSubProtocolHandler.java:206-209 -->
```java
	@Override
	public List<String> getSupportedProtocols() {
		return Arrays.asList("v10.stomp", "v11.stomp", "v12.stomp");
	}
```

## 写错了谁来拦

- 两个处理器认同一个键：登记时抛错。同一个对象重复登记不算错。
- 启动时一个处理器都没有：`start` 里断言失败。
- 键查不到、或没有键又定不出默认：**请求到了才**抛错。
- 处理器声明的键清单为空：只打一行错误日志就返回，**等于没登记**。
- 先 `put` 后检查：抛错时旧映射已被顶掉，前面几个键也已写进表。捕获后继续用，表是脏的。
- 大小写：查表不分大小写（表是 `TreeMap(String.CASE_INSENSITIVE_ORDER)`，只差大小写算同一个键）。但握手时把客户端的串转成小写，再到已登记清单里精确找。处理器声明的协议名带大写，就可能协商不上，随后按「没有键」走默认或唯一的那个（从两段代码推断，未实测）。

<!-- src: spring-websocket/src/main/java/org/springframework/web/socket/server/support/AbstractHandshakeHandler.java:289-292 -->
```java
		for (String protocol : requestedProtocols) {
			if (handlerProtocols.contains(protocol.toLowerCase(Locale.ROOT))) {
				return protocol;
			}
```

## 照着写

1. 先查完所有键有没有冲突，全部通过才写表。失败时表保持原样。
2. 键清单为空就抛错，不要只记日志。
3. 查不到键抛错，信息里带上这个键和已登记的键。
4. 键在登记和查表两处用同一种归一化（如都转小写）。
5. 启动末尾核对应支持的键都登记了，别等请求来了才发现。

示意，已编译，未运行（Java）：

```text
interface ChannelHandler {
    Set<String> channels();
    String handle(String payload);
}

final class Channels {
    private final Map<String, ChannelHandler> table = new HashMap<>();

    void register(ChannelHandler h) {
        Set<String> keys = h.channels().stream().map(Channels::norm).collect(Collectors.toSet());
        if (keys.isEmpty()) throw new IllegalStateException("没有声明渠道 " + h);
        for (String k : keys)
            if (table.containsKey(k)) throw new IllegalStateException("渠道重复 " + k);
        keys.forEach(k -> table.put(k, h));
    }
    void verify(Set<String> expected) {       // 启动末尾调用
        for (String k : expected)
            if (!table.containsKey(norm(k))) throw new IllegalStateException("渠道没登记 " + k);
    }
    String dispatch(String channel, String payload) {
        ChannelHandler h = table.get(norm(channel));
        if (h == null) throw new IllegalArgumentException(
                "无处理方 " + channel + "，已登记 " + table.keySet());
        return h.handle(payload);
    }
    private static String norm(String k) { return k.toLowerCase(Locale.ROOT); }
}
```

和规格卡不一样的地方：

- 没给键时允许默认处理器，规格卡要求键未命中显式处理；给了键但查不到仍然报错。
- 登记失败不回滚。
