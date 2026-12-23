# 内置一套，按同一个键换掉某几项（DefaultSockJsService）

[← 返回](README.md) · [规格卡](../../../shapes/S02-registry-match-table.md) · 实例 [`Z20-29`](cases/Z20-29.md)、[`Z02-02`](cases/Z02-02.md)，贴合 · [直接看「照着写」](#照着写)

## 什么时候照它写

平台给每个类别都备好了默认处理方，使用方只想换其中几个。
业务例子：订单通知有短信、邮件、站内信三种内置发法，某个项目要换掉短信那一种。
什么时候别用：没有内置项、重复就是配置错误时，改用 [键重复即拒绝](S02-sub-protocol-handler.md)。按租户各换各的，要每个租户一张表，见 [一个租户一份](../x2/README.md)。

## 框架固定的流程

先放全部内置处理器，再把使用方给的追加在后面。

<!-- src: spring-websocket/src/main/java/org/springframework/web/socket/sockjs/transport/handler/DefaultSockJsService.java:70-90 -->
```java
	private static Set<TransportHandler> getDefaultTransportHandlers(@Nullable Collection<TransportHandler> overrides) {
		Set<TransportHandler> result = new LinkedHashSet<>(8);
		result.add(new XhrPollingTransportHandler());
		result.add(new XhrReceivingTransportHandler());
		result.add(new XhrStreamingTransportHandler());
		result.add(new EventSourceTransportHandler());
		result.add(new HtmlFileTransportHandler());
		try {
			result.add(new WebSocketTransportHandler(new DefaultHandshakeHandler()));
		}
		catch (Exception ex) {
			Log logger = LogFactory.getLog(DefaultSockJsService.class);
			if (logger.isWarnEnabled()) {
				logger.warn("Failed to create a default WebSocketTransportHandler", ex);
			}
		}
		if (overrides != null) {
			result.addAll(overrides);
		}
		return result;
	}
```

父类按类型逐个 `put`，所以同一类型后放的顶掉先放的。没有日志。

<!-- src: spring-websocket/src/main/java/org/springframework/web/socket/sockjs/transport/TransportHandlingSockJsService.java:110-113 -->
```java
			for (TransportHandler handler : handlers) {
				handler.initialize(this);
				this.handlers.put(handler.getTransportType(), handler);
			}
```

查不到回 404，并打一条警告。

<!-- src: spring-websocket/src/main/java/org/springframework/web/socket/sockjs/transport/TransportHandlingSockJsService.java:245-253 -->
```java
		TransportHandler transportHandler = this.handlers.get(transportType);
		if (transportHandler == null) {
			if (logger.isWarnEnabled()) {
				logger.warn(LogFormatUtils.formatValue(
						"No TransportHandler for " + request.getURI().getRawPath(), -1, true));
			}
			response.setStatusCode(HttpStatus.NOT_FOUND);
			return;
		}
```

## 实现者写什么

实现 `TransportHandler`，报出自己的类型，经 `DefaultSockJsService` 的构造器传进去。

属性编辑器是另一种做法：内置和自定义分开放。先查自定义；没有、且配了 `ConversionService` 能转，就用它；还不行才查内置。内置那份也能用 `overrideDefaultEditor` 按类型换掉某项，查内置时换过的优先。

<!-- src: spring-beans/src/main/java/org/springframework/beans/TypeConverterDelegate.java:330-341 -->
```java
	private @Nullable PropertyEditor findDefaultEditor(@Nullable Class<?> requiredType) {
		PropertyEditor editor = null;
		if (requiredType != null) {
			// No custom editor -> check BeanWrapperImpl's default editors.
			editor = this.propertyEditorRegistry.getDefaultEditor(requiredType);
			if (editor == null && String.class != requiredType) {
				// No BeanWrapper default editor -> check standard JavaBean editor.
				editor = BeanUtils.findEditorByConvention(requiredType);
			}
		}
		return editor;
	}
```

自定义那层按类型精确查不到时，取第一个能赋值的父类型，顺序是登记顺序。

<!-- src: spring-beans/src/main/java/org/springframework/beans/PropertyEditorRegistrySupport.java:441-458 -->
```java
			if (editor == null) {
				// Find editor for superclass or interface.
				for (Map.Entry<Class<?>, PropertyEditor> entry : this.customEditors.entrySet()) {
					Class<?> key = entry.getKey();
					if (key.isAssignableFrom(requiredType)) {
						editor = entry.getValue();
						// Cache editor for search type, to avoid the overhead
						// of repeated assignable-from checks.
						if (this.customEditorCache == null) {
							this.customEditorCache = new HashMap<>();
						}
						this.customEditorCache.put(requiredType, editor);
						if (editor != null) {
							break;
						}
					}
				}
			}
```

## 写错了谁来拦

- 使用方给了两个同类型处理器：后一个生效，**没人知道**。
- 想换掉某项但类型填错：顶掉了另一项，原来想换的还是内置的，不报错（从 `put` 推断）。
- 查不到：运行时 404 加警告日志，启动时不查。
- 内置的 WebSocket 处理器建不出来：只打警告，照常启动，这一项就没了。
- 自定义编辑器按父类型登记了两个都匹配的：取先登记的那个。

## 照着写

### 规则

1. 内置和覆盖分两份清单传入，覆盖是明说的动作。检查：内置清单里重复仍然是错。
2. 同一份清单内键重复抛错。检查：给两个同键的覆盖项，启动失败。
3. 覆盖的键必须在内置里存在。检查：键拼错，启动失败。
4. 每一次覆盖记一条日志：哪个键、谁换了谁。检查：启动日志能列出所有覆盖。
5. 合并在启动时一次完成，之后只读。检查：没有运行中的登记方法。
6. 合并后核对业务要求的键都在。检查：内置漏一项，启动失败。
7. 查不到抛错，不退到任意一项。检查：传没见过的键得到异常。
8. 先找到处理方，再做落库、发送等副作用。检查：查不到时没有发送记录。

### 骨架

示意，已编译，未运行（Java 21）。

<!-- skel -->
```java
import java.util.*;

interface Sender {
    String channel();
    void send(String buyer, String text);
}

final class Senders {
    private final Map<String, Sender> table;

    // 规则 1：两份清单分开传
    Senders(List<Sender> builtIn, List<Sender> overrides, Set<String> required) {
        Map<String, Sender> merged = new LinkedHashMap<>(index(builtIn, "内置"));
        for (var e : index(overrides, "覆盖").entrySet()) {
            Sender replaced = merged.put(e.getKey(), e.getValue());
            // 规则 3：覆盖一个不存在的键，多半是拼错了
            if (replaced == null) throw new IllegalStateException("没有可覆盖的内置项 " + e.getKey());
            // 规则 4：覆盖要留痕
            System.getLogger("senders").log(System.Logger.Level.INFO,
                    "覆盖 {0}: {1} -> {2}", e.getKey(), replaced.getClass(), e.getValue().getClass());
        }
        // 规则 6：业务要求的键都要在
        for (String key : required)
            if (!merged.containsKey(key)) throw new IllegalStateException("缺发送方式 " + key);
        table = Collections.unmodifiableMap(merged);        // 规则 5：建好只读
    }

    private static Map<String, Sender> index(List<Sender> senders, String layer) {
        Map<String, Sender> out = new LinkedHashMap<>();
        for (Sender s : senders) {
            String key = s.channel();
            if (key == null || key.isBlank()) throw new IllegalStateException(layer + "项没有键 " + s);
            // 规则 2：同一层里重复就抛
            if (out.putIfAbsent(key, s) != null) throw new IllegalStateException(layer + "里键重复 " + key);
        }
        return out;
    }

    Sender require(String channel) {
        Sender s = channel == null ? null : table.get(channel);
        // 规则 7：查不到报错
        if (s == null) throw new IllegalArgumentException("无发送方式 " + channel + "，已登记 " + table.keySet());
        return s;
    }
}

record Shipment(String orderId, String buyer, String channel) {}

interface SendLog { boolean claim(String orderId); }        // 订单号唯一，已记过返回 false

final class ShipNotifier {
    private final Senders senders;
    private final SendLog log;
    ShipNotifier(Senders senders, SendLog log) { this.senders = senders; this.log = log; }

    void shipped(Shipment s) {
        Sender sender = senders.require(s.channel());       // 规则 8：先找到
        if (!log.claim(s.orderId())) return;                // 规则 8：后记录、再发
        sender.send(s.buyer(), "订单 " + s.orderId() + " 已发货");
    }
}

interface Out { void deliver(String kind, String to, String text); }

record Simple(String channel, Out out) implements Sender {
    public void send(String buyer, String text) { out.deliver(channel, buyer, text); }
}

final class Wiring {
    static ShipNotifier notifier(Out out, List<Sender> projectOverrides, SendLog log) {
        List<Sender> builtIn = List.of(new Simple("sms", out), new Simple("mail", out), new Simple("inbox", out));
        return new ShipNotifier(new Senders(builtIn, projectOverrides, Set.of("sms", "mail", "inbox")), log);
    }
}
```

### 边界情况

- 空输入或 null：键为 null、空白：登记时抛，查询时走「无发送方式」。覆盖清单为空就是全用内置。
- 重复或重入：同一订单第二次通知在 `claim` 处返回。
- 并发：表只读；去重靠存储的唯一键。
- 失败或结果不明：先记后发，发送失败或超时就**不会自动重发**。丢了不行的话要记成「待发」并另有任务补发，骨架没有处理。
- 数量或时间上限：不涉及：类别数量固定。
- 长时间运行：改覆盖要重启。
- 覆盖项想在内置基础上加点东西：在装配处把内置对象传给覆盖对象包一层，不要让实现者互相查表。
- 要新增内置里没有的键：加进内置清单，或另给一份「新增」清单，重复照样拒绝。

### 和规格卡不一样的地方

- 框架允许后登记者静默顶替。规格卡要求键重复被拒：同一层内听规格卡（规则 2）。
- 跨层覆盖这里照本页：内置项是给人换的。条件是覆盖单独传入、键必须已存在、记日志。
- 键的类型两边一致：规格卡写明只拿来查表、值从外部带进来的键用字符串，别处代码也认得的用枚举。这里是前一种：键从订单数据里来，拼错靠规则 3、6 和查不到报错挡住。类别完全写死、流程也认得它们的，换成枚举。
- 框架启动时不核对键齐不齐。业务代码听规格卡：启动时核对（规则 6）。
