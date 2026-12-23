# 没指定就按依赖探测缺省实现（DefaultRestClientBuilder）

[← 返回](README.md) · [规格卡](../../../shapes/S03-switchable-policy.md) · 实例 [`Z24-34`](cases/Z24-34.md)，部分 · [直接看「照着写」](#照着写)

## 什么时候照它写

同一件事有几家实现，装了哪家随部署包变化，希望零配置能跑，显式指定优先。
业务例子：电子发票 SDK 装了哪家就用哪家。
什么时候别用：选错一家会出钱或合规问题时（支付通道）。这时必须显式配置。

## 框架固定的流程

类加载时各查一个标志类在不在。

<!-- src: spring-web/src/main/java/org/springframework/web/client/DefaultRestClientBuilder.java:68-71 -->
```java
		HTTP_COMPONENTS_CLIENT_PRESENT = ClassUtils.isPresent("org.apache.hc.client5.http.classic.HttpClient", loader);
		JETTY_CLIENT_PRESENT = ClassUtils.isPresent("org.eclipse.jetty.client.HttpClient", loader);
		REACTOR_NETTY_CLIENT_PRESENT = ClassUtils.isPresent("reactor.netty.http.client.HttpClient", loader);
		JDK_CLIENT_PRESENT = ClassUtils.isPresent("java.net.http.HttpClient", loader);
```

构建时决定：显式给的优先，否则按写死的顺序取第一个。

<!-- src: spring-web/src/main/java/org/springframework/web/client/DefaultRestClientBuilder.java:431-451 -->
```java
	private ClientHttpRequestFactory initRequestFactory() {
		if (this.requestFactory != null) {
			return this.requestFactory;
		}
		else if (HTTP_COMPONENTS_CLIENT_PRESENT) {
			return new HttpComponentsClientHttpRequestFactory();
		}
		else if (JETTY_CLIENT_PRESENT) {
			return new JettyClientHttpRequestFactory();
		}
		else if (REACTOR_NETTY_CLIENT_PRESENT) {
			return new ReactorClientHttpRequestFactory();
		}
		else if (JDK_CLIENT_PRESENT) {
			// java.net.http module might not be loaded, so we can't default to the JDK HttpClient
			return new JdkClientHttpRequestFactory();
		}
		else {
			return new SimpleClientHttpRequestFactory();
		}
	}
```

构建出的客户端拿着这个对象，之后不换。

<!-- src: spring-web/src/main/java/org/springframework/web/client/DefaultRestClientBuilder.java:416-416 -->
```java
		ClientHttpRequestFactory requestFactory = initRequestFactory();
```

## 实现者写什么

使用者的填空就是这个 setter。（从 `RestTemplate` 建构建器时，会把它现有的工厂带过来。）

<!-- src: spring-web/src/main/java/org/springframework/web/client/DefaultRestClientBuilder.java:346-350 -->
```java
	@Override
	public RestClient.Builder requestFactory(ClientHttpRequestFactory requestFactory) {
		this.requestFactory = requestFactory;
		return this;
	}
```

## 写错了谁来拦

没有。具体是：

- 类路径上同时有几个库：静默按顺序取，不打日志（`initRequestFactory` 里没有日志）。
- 升级依赖时间接带进一个库：行为跟着变，超时、代理等设置也可能变（后半句是推断）。
- 只查一个类名。版本不兼容要到构造或调用时才暴露（推断）。
- 新的一家登记不进候选链，只能走 setter。
- 同一框架的另一处缺省并不一样（`RestTemplate` 的父类，7.1 起已废弃）：

<!-- src: spring-web/src/main/java/org/springframework/http/client/support/HttpAccessor.java:51-51 -->
```java
	private ClientHttpRequestFactory requestFactory = new SimpleClientHttpRequestFactory();
```

## 照着写

### 规则

1. 生产环境显式指定通道；探测只当开箱缺省。指定的名字不认识就启动失败，不落回探测。检查：配错名字时启动报错。
2. 没指定时，可用的通道必须恰好一家；零家或多家都启动失败。检查：类路径上放两家时启动报错。
3. 候选清单只在一处声明，名字不重复。检查：重名时启动报错。
4. 启动时记一行日志：选了哪家、显式还是探测。检查：日志里能看到。
5. 启动时把实现建好，之后不换；建不出来就启动失败。检查：字段是 final，建造返回 null 时报错。
6. 发送带业务幂等键（订单号）。超时后结果不明，只能用同一家、同一键查询或重发。检查：没有「换一家再发」的代码。
7. 开票在订单事务提交之后做，不在事务里调外部接口。检查：调用方的顺序。

### 骨架

示意，已编译，未运行（Java 21）。

<!-- skel -->
```java
import java.util.*;
import java.util.function.Supplier;

interface InvoiceSender { void send(String orderNo, long cents); }

record Candidate(String name, String markerClass, Supplier<InvoiceSender> create) {}

final class InvoiceSenders {
    static InvoiceSender choose(String configured, List<Candidate> candidates) {
        // 规则 3：候选只从这一个清单来，重名启动失败
        Map<String, Candidate> byName = new LinkedHashMap<>();
        for (Candidate c : candidates) {
            if (byName.put(c.name(), c) != null) throw new IllegalStateException("通道重名 " + c.name());
        }
        Candidate chosen;
        String how;
        if (configured != null && !configured.isBlank()) {
            // 规则 1：显式指定优先，名字不认识或依赖没装都失败，不落回探测
            chosen = byName.get(configured.strip());
            if (chosen == null || !present(chosen.markerClass())) {
                throw new IllegalStateException("发票通道不可用：" + configured + "，已知 " + byName.keySet());
            }
            how = "显式指定";
        } else {
            // 规则 2：探测结果必须恰好一家
            List<Candidate> found = byName.values().stream().filter(c -> present(c.markerClass())).toList();
            if (found.size() != 1) throw new IllegalStateException("请显式指定发票通道，探测到 " + found.size() + " 家");
            chosen = found.get(0);
            how = "探测";
        }
        // 规则 5：启动时建好
        InvoiceSender sender = Objects.requireNonNull(chosen.create().get(), "通道建造返回 null");
        // 规则 4：记下选了哪家、怎么选的
        System.getLogger("invoice").log(System.Logger.Level.INFO, "发票通道 " + chosen.name() + "（" + how + "）");
        return sender;
    }

    private static boolean present(String className) {
        try {
            Class.forName(className, false, InvoiceSenders.class.getClassLoader());
            return true;
        } catch (ClassNotFoundException | LinkageError e) {
            return false;
        }
    }
}

record Order(String orderNo, long cents) {}

interface OrderStore { void markPaid(String orderNo); }   // 实现内部开事务并提交

final class PaymentService {
    private final OrderStore orders;
    private final InvoiceSender invoices;   // 规则 5：final，运行中不换

    PaymentService(OrderStore orders, InvoiceSender invoices) {
        this.orders = orders;
        this.invoices = invoices;
    }

    void paid(Order order) {
        Objects.requireNonNull(order, "order");
        // 规则 7：先提交订单状态，再调外部开票
        orders.markPaid(order.orderNo());
        // 规则 6：订单号就是幂等键；这里抛错时不换通道
        invoices.send(order.orderNo(), order.cents());
    }
}

final class App {
    // 装配：清单和配置在这里，启动时调一次
    static PaymentService wire(Map<String, String> config, OrderStore orders) {
        List<Candidate> candidates = List.of(
                new Candidate("alpha", "com.example.alpha.InvoiceClient", () -> (no, cents) -> {}),
                new Candidate("beta", "com.example.beta.InvoiceClient", () -> (no, cents) -> {}));
        return new PaymentService(orders, InvoiceSenders.choose(config.get("invoice.channel"), candidates));
    }
}
```

### 边界情况

- 空输入或 null：配置缺失或空白走探测；订单为 null 直接报错。
- 重复或重入：骨架只传订单号当幂等键；对方要按它去重，支付回调重复到达时靠这个。
- 并发：启动时选一次，之后只读。发送实现要自己保证线程安全。
- 失败或超时后结果不明：异常抛给调用方，订单已是已支付。骨架没有处理补发，业务里要记「待开票」并按同一订单号补偿。记录要和订单状态同一事务写，并记下通道名；重启后通道变了不许直接补发。超时时间在通道实现里设。
- 数量或时间上限：不涉及：候选是固定的几家。
- 长时间运行：不换通道。要换就改配置重启。

### 和规格卡不一样的地方

- 规格卡要求内置默认策略、按名字在线切换、出错回退。这里启动时定死一家。这里照本页：发票通道换错或自动换家会重复开票。需求明确要在线切换时听规格卡。
- 规格卡说名字用枚举或常量。候选名来自配置，照规格卡的意思把清单集中一处声明并查重；代码里要引用通道名时用常量。
- 规格卡要求切换和回退写审计。这里没有切换，只记启动日志。
