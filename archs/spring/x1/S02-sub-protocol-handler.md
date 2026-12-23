# 键重复、查不到都报错（SubProtocolWebSocketHandler）

[← 返回](README.md) · [规格卡](../../../shapes/S02-registry-match-table.md) · 实例 `Z20-01`，贴合 · [直接看「照着写」](#照着写)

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

### 规则

1. 整张表在构造时一次建好，全部检查通过才有对象，建好只读。检查：类上没有公开的登记方法。
2. 实现没声明任何键、键是空串或空白、归一化后同一个键出现两次（同一个实现里只差大小写的两个也算），都抛错。检查：声明 `Set.of("")` 的实现和两种重复都让启动失败。
3. 登记、查表、落库用同一个归一化函数：库里存归一化后的编码，不存请求里的原串。查的键是 null 时走「查不到」的报错，不能是空指针异常。检查：传 `" alipay "`，库里是 `ALIPAY`；`require(null)` 抛自己的异常。
4. 查不到就抛错，带上这个键和已登记的键；不设默认处理方。检查：传没登记的编码，得到带清单的异常。
5. 启动时拿「应该支持的键」核对，这份清单单独写（配置或订单域常量），不从实现清单反推。检查：从装配里删掉一个实现，启动失败。
6. 查表放在落库、扣款等任何副作用之前。检查：传没登记的编码后，库里没有新记录。
7. 业务代码里没有按编码的 `if`/`switch`；加一家只新增实现类，并在装配清单和应支持清单各加一项。检查：调用方类里搜不到具体编码。
8. 扣款结果分清：确定没扣钱（渠道明确拒绝、请求没发出）记 `FAILED`，可以再付；结果不明（超时、断开、认不出的异常、查无此单）留在 `PAYING`，由查单任务收尾。每次扣款用新的支付单号，收尾带「`PAYING` 且单号相同」。重复请求返回库里现有的结果，不再扣。检查：余额不足后能再付；超时后不能再付；已成功的订单再请求，拿到原流水号。

键用什么类型，问一句：除了查表，别处代码认不认得这个键（按它分支、按它建字段）？认得（动作、状态），用枚举。不认得、只拿它查表、值从订单或回调里带进来（渠道编码，一个实现可认多个），用字符串，靠归一化（规则 3）和启动核对（规则 5）防写错。

### 骨架

示意，已编译，未运行（Java 21）。

<!-- skel -->
```java
import java.time.Duration;
import java.util.*;

enum Status { PAYING, PAID, FAILED }
record PayResult(Status status, String tradeNo) {}          // PAYING 表示结果还不知道
class NotCharged extends RuntimeException {}                // 只在确定没扣钱时抛：渠道明确拒绝、请求没发出

interface PayChannel {
    Set<String> codes();                                    // 一个实现可认多个编码
    String charge(String payNo, long amountFen);
    PayResult query(String payNo);                          // 查无此单、处理中都答 PAYING
}

final class UnknownChannel extends RuntimeException {
    UnknownChannel(String code, Set<String> known) { super("没有渠道认编码 [" + code + "]，已登记 " + known); }
}

final class Channels {
    private final Map<String, PayChannel> table;

    // 规则 1：构造里建表，任何一项不过整个对象就不存在
    Channels(List<PayChannel> channels, Set<String> required) {
        Map<String, PayChannel> building = new TreeMap<>();
        for (PayChannel c : channels) {
            // 规则 2：一个键都没有、键为空白、归一化后重复，抛错
            if (c.codes().isEmpty()) throw new IllegalStateException("没有声明编码 " + c);
            for (String raw : c.codes()) {                  // 逐个放，不先转成 Set，重复藏不住
                String code = norm(raw);
                if (code.isEmpty()) throw new IllegalStateException("空编码 " + c);
                PayChannel old = building.putIfAbsent(code, c);
                if (old != null) throw new IllegalStateException("编码重复 " + code + ": " + old + " / " + c);
            }
        }
        // 规则 5：应支持的编码逐个核对
        for (String code : required)
            if (!building.containsKey(norm(code))) throw new IllegalStateException("编码没登记 " + code);
        table = Collections.unmodifiableMap(building);
    }

    PayChannel require(String code) {
        PayChannel c = table.get(norm(code));
        // 规则 4：查不到报错，没有默认渠道
        if (c == null) throw new UnknownChannel(code, table.keySet());
        return c;
    }

    // 规则 3：登记、查表、落库共用；null 变成空串，而空串不可能登记成功
    static String norm(String k) { return k == null ? "" : k.strip().toUpperCase(Locale.ROOT); }
}

record Order(String id, String channelCode, long amountFen) {}
record Payment(String orderId, String channelCode, String payNo, Status status, String tradeNo) {}

/** 订单号唯一。每个方法自己提交。 */
interface Payments {
    // 没有记录就插入 PAYING；已是 FAILED 就带条件改回 PAYING，并换掉编码、金额、支付单号；其余返回 false
    boolean claim(String orderId, String channelCode, long amountFen, String payNo);
    // update ... set status=?, trade_no=? where order_id=? and pay_no=? and status='PAYING'
    void finish(String orderId, String payNo, Status to, String tradeNo);
    Payment find(String orderId);
    List<Payment> stuck(Duration olderThan, int limit);     // 停在 PAYING 超过这么久的
}

final class PayOrder {
    private final Channels channels;
    private final Payments payments;
    PayOrder(Channels channels, Payments payments) { this.channels = channels; this.payments = payments; }

    // 规则 7：这里没有任何具体编码。不要在事务里调用
    PayResult pay(Order order) {
        PayChannel channel = channels.require(order.channelCode());   // 规则 6：先认领，认不出什么都不写
        String payNo = UUID.randomUUID().toString().replace("-", "");
        // 规则 3：落库的是归一化后的编码
        if (!payments.claim(order.id(), Channels.norm(order.channelCode()), order.amountFen(), payNo))
            return current(order.id());                     // 规则 8：重复请求，返回原结果
        PayResult result;
        try {
            result = new PayResult(Status.PAID, channel.charge(payNo, order.amountFen()));
        } catch (NotCharged e) {                            // 规则 8：确定没扣，可以再付
            result = new PayResult(Status.FAILED, null);
        } catch (RuntimeException e) {                      // 规则 8：结果不明，留在 PAYING
            warn("扣款结果不明 " + order.id(), e);
            return new PayResult(Status.PAYING, null);
        }
        payments.finish(order.id(), payNo, result.status(), result.tradeNo());
        return current(order.id());
    }

    private PayResult current(String orderId) {
        Payment p = payments.find(orderId);
        return new PayResult(p.status(), p.tradeNo());
    }

    // 规则 8：查单收尾。时限要大于调渠道的超时
    void reconcile() {
        for (Payment p : payments.stuck(Duration.ofMinutes(2), 100)) {
            try {                                           // 一张单出错不挡后面的
                PayResult r = channels.require(p.channelCode()).query(p.payNo());
                if (r.status() != Status.PAYING) payments.finish(p.orderId(), p.payNo(), r.status(), r.tradeNo());
            } catch (RuntimeException e) {
                warn("查单失败 " + p.orderId(), e);
            }
        }
    }

    private static void warn(String msg, Exception e) {
        System.getLogger("pay").log(System.Logger.Level.WARNING, msg, e);
    }
}

interface Gateway {                                         // 实现里设超时；只有确定没扣钱才抛 NotCharged
    String charge(String merchant, String payNo, long amountFen);
    PayResult query(String merchant, String payNo);
}

final class Alipay implements PayChannel {
    private final Gateway gateway;
    Alipay(Gateway gateway) { this.gateway = gateway; }
    public Set<String> codes() { return Set.of("ALIPAY"); }
    public String charge(String payNo, long fen) { return gateway.charge("alipay", payNo, fen); }
    public PayResult query(String payNo) { return gateway.query("alipay", payNo); }
}

final class Wechat implements PayChannel {
    private final Gateway gateway;
    Wechat(Gateway gateway) { this.gateway = gateway; }
    public Set<String> codes() { return Set.of("WECHAT", "WECHAT_MINI"); }
    public String charge(String payNo, long fen) { return gateway.charge("wechat", payNo, fen); }
    public PayResult query(String payNo) { return gateway.query("wechat", payNo); }
}

final class Wiring {
    // 规则 5：业务承诺支持哪些，单独写在这里或读配置
    static final Set<String> REQUIRED = Set.of("ALIPAY", "WECHAT", "WECHAT_MINI");

    /** 返回后，定时任务每分钟调一次 reconcile()。 */
    static PayOrder payOrder(Gateway gateway, Payments payments) {
        // 规则 7：加一家在这里加一项；用容器时改为注入 List<PayChannel>
        List<PayChannel> all = List.of(new Alipay(gateway), new Wechat(gateway));
        return new PayOrder(new Channels(all, REQUIRED), payments);
    }
}
```

### 边界情况

- 空输入或 null：编码 null、空白走 `UnknownChannel`；实现清单为空而应支持清单非空时启动失败。
- 重复或重入：抢不到就返回库里现状：`PAID` 带原流水号，`PAYING` 让调用方等。重复请求换了金额或渠道也返回原结果，要拒绝的业务里自己比对。
- 并发：表建好只读，不加锁。扣款去重靠订单号唯一键和带条件的更新。查单和原请求同时收尾，后到的改不到行，以库里为准。
- 失败或结果不明：只有 `NotCharged` 记 `FAILED`。其余抛错、`finish` 失败、进程被杀都停在 `PAYING`，由 `reconcile` 查单。重试查询类调用见 [瞬时故障隔一会儿再试](../x7/NEW-retry-with-backoff.md)；状态推进和查单任务的完整写法（定时挂载、超时转人工）见 [用 CAS 推进提交状态](../x8/P02-cas-advance.md)。
- 数量或时间上限：调渠道的超时在 `Gateway` 实现里设。查单每轮 100 条；一直查不清的单会占住名额，也不会自己转人工，骨架没有处理，业务里要按上次查询时间排序、超期告警。
- 长时间运行：运行中不能加渠道，要重启。要在运行中追加编码，换成整张表一次替换，不要在旧表上改。
- 使用方要覆盖内置项：本页一律拒绝重复；需要覆盖见 [内置一套、按同一个键换掉](S02-overridable-defaults.md)。

### 和规格卡不一样的地方

- 框架没给键时允许默认处理器。业务代码听规格卡：未命中显式处理，且本页不设默认。
- 框架是先放后查，登记失败不回滚。业务代码听规格卡：全部通过才生效（规则 1）。
- 键的类型两边一致：规格卡写明只拿来查表、值从外部带进来的键用字符串，在登记处校验；别处代码也认得的才用枚举。渠道编码是前一种：只有查表用它，应支持清单还能改成读配置，不必动公共枚举；写错靠启动核对和查不到报错挡住。清单写死在代码里时，和枚举相比省不了多少，用枚举也对。
