# 一份设置翻给几家库：必须与尽量（HttpClientSettings）

[← 返回](README.md) · [规格卡](../../../shapes/S07-neutral-ir.md) · 实例 [`Z22-02`](cases/Z22-02.md)，贴合 · [`R07+4`](cases/R07+4.md)，部分

## 什么时候照它写

超时、证书、压缩这类设置只想配一遍，底下可能换几家客户端库或服务器，能力不齐。
业务例子：支付模块的出站请求客户端可换实现；银行证书必须生效，HTTP/2 有最好、没有也行。
什么时候别用：缺的功能可以由平台自己补做，见 [有能力走快路](../../spring/x4/S06-optional-capability-interface.md)。进出两个方向翻报文，见 [每家包一层适配器](../../spring/x4/S07-provider-adapter.md)。

## 框架固定的流程

中立设置是一个值对象，每项都可空。固定的构建方法把它交给各家翻译。

<!-- src: module/spring-boot-http-client/src/main/java/org/springframework/boot/http/client/AbstractClientHttpRequestFactoryBuilder.java:56-62 -->
```java
@Override
@SuppressWarnings("unchecked")
public final T build(@Nullable HttpClientSettings settings) {
	T factory = createClientHttpRequestFactory((settings != null) ? settings : HttpClientSettings.defaults());
	LambdaSafe.callbacks(Consumer.class, this.customizers, factory).invoke((consumer) -> consumer.accept(factory));
	return factory;
}
```

做不到时各家自己决定。有的断言拒绝：

<!-- src: module/spring-boot-http-client/src/main/java/org/springframework/boot/http/client/SimpleClientHttpRequestFactoryBuilder.java:70-77 -->
```java
Assert.state(settings.cookieHandling() != HttpCookieHandling.ENABLE,
		"Simple HTTP request factory does not support HTTP cookie handling");
Assert.state(settings.inetAddressFilter() == null,
		"Simple HTTP request factory does not support InetAddress filtering");
SslBundle sslBundle = settings.sslBundle();
SimpleClientHttpRequestFactory requestFactory = new SimpleClientHttpsRequestFactory(settings);
Assert.state(sslBundle == null || !sslBundle.getOptions().isSpecified(),
		"SSL Options cannot be specified with Java connections");
```

有的抛参数异常：

<!-- src: module/spring-boot-http-client/src/main/java/org/springframework/boot/http/client/ReactorHttpClientBuilder.java:148-154 -->
```java
httpClient = map.from(settings::redirects)
	.orFrom(() -> HttpRedirects.FOLLOW_WHEN_POSSIBLE)
	.as(this::followRedirects)
	.to(httpClient, HttpClient::followRedirect);
if (HttpCookieHandling.ENABLE.equals(settings.cookieHandling())) {
	throw new IllegalArgumentException("Reactor Netty HTTP client does not support cookie handling");
}
```

反射兜底的那一个除两个超时外基本都拒绝，但放过「能开就开」这一档。

<!-- src: module/spring-boot-http-client/src/main/java/org/springframework/boot/http/client/ReflectiveComponentsClientHttpRequestFactoryBuilder.java:66-74 -->
```java
private void configure(ClientHttpRequestFactory requestFactory, HttpClientSettings settings) {
	Assert.state(settings.sslBundle() == null, "Unable to set SSL bundle using reflection");
	Assert.state(settings.redirects() == null || settings.redirects() == HttpRedirects.FOLLOW_WHEN_POSSIBLE,
			"Unable to set redirect follow using reflection");
	Assert.state(
			settings.cookieHandling() == null
					|| settings.cookieHandling() == HttpCookieHandling.ENABLE_WHEN_POSSIBLE,
			"Unable to set HTTP cookie handling using reflection");
	Assert.state(settings.inetAddressFilter() == null, "Unable to set InetAddress filter using reflection");
```

「尽量」是设置值本身的一档（`ENABLE_WHEN_POSSIBLE`、`FOLLOW_WHEN_POSSIBLE`）。做不到就按库的默认，**不告警**。

服务器一侧也是同样写法：个别翻不了的项在建服务器时手写断言。

<!-- src: module/spring-boot-jetty/src/main/java/org/springframework/boot/jetty/JettyWebServerFactory.java:197-202 -->
```java
protected void customizeSsl(Server server, InetSocketAddress address) {
	Ssl ssl = getSsl();
	Assert.state(ssl != null, "'ssl' must not be null");
	Assert.state(ssl.getServerNameBundles().isEmpty(), "Server name SSL bundles are not supported with Jetty");
	new SslServerCustomizer(getHttp2(), address, ssl.getClientAuth(), getSslBundle()).customize(server);
}
```

框架不核对某一家有没有漏掉某项。漏了就是设置写了不生效。

## 实现者写什么

每家一个构建器，读设置对象，逐项调本库的方法；做不到的项自己写拒绝。往设置对象里加一项时，要逐家去改。

<!-- src: module/spring-boot-http-client/src/main/java/org/springframework/boot/http/client/JdkHttpClientBuilder.java:158-166 -->
```java
private Redirect asHttpClientRedirect(@Nullable HttpRedirects redirects) {
	if (redirects == null) {
		return Redirect.NORMAL;
	}
	return switch (redirects) {
		case FOLLOW_WHEN_POSSIBLE, FOLLOW -> Redirect.NORMAL;
		case DONT_FOLLOW -> Redirect.NEVER;
	};
}
```

## 写错了谁来拦

显式写了断言的项：构建客户端时抛错。「尽量」项没生效、某家漏翻一项：没人拦。

## 照着写

### 规则

1. 分清两类项：基本项（超时、证书校验）每家都必须支持，缺了的实现不让登记，也不许设成「尽量」。检查：注册一个不支持证书的实现，启动失败。
2. 中立设置不含任何厂商的类型和叫法，只放用户给了的项。检查：设置类的 import 里没有客户端库。
3. 每家对每一项都要表态：给翻译函数，或声明做不到。检查：设置项加一个值，没改的实现启动失败。
4. 必须项做不到时，动手翻译之前一次报全并拒绝。检查：两项做不到，错误里两项都在，没有产生任何对象。
5. 尽量项没生效要告警，并随结果返回清单。检查：日志和返回值里都有 `HTTP2`。
6. 安全和超时由业务写成必须；只影响快慢的才写尽量。检查：评审看设置的组装处。
7. 点名的厂商没装就报错，不换一家。检查：要 `netty` 而只装了别的，启动失败。

### 骨架

示意，已编译并跑过一条告警、一条拒绝路径（Java 21）。

<!-- skel -->
```java
import java.time.Duration;
import java.util.*;
import java.util.function.BiConsumer;

enum Item {
    CONNECT_TIMEOUT(true), TLS_TRUST(true), COOKIES(false), HTTP2(false);
    final boolean core;                                      // 规则 1：core 项每一家都必须做得到
    Item(boolean core) { this.core = core; }
}

enum Need { REQUIRED, BEST_EFFORT }

record Wish(Object value, Need need) {}

// 规则 2：与厂商无关的一份设置，只放用户给了的项
record HttpSettings(Map<Item, Wish> wishes) {
    HttpSettings {
        wishes = Map.copyOf(wishes);
        wishes.forEach((item, wish) -> {
            if (item.core && wish.need() != Need.REQUIRED)
                throw new IllegalArgumentException(item + " 只能是必须");
        });
    }
}

final class Draft {                                          // 某一家库的配置草稿
    final Map<String, Object> options = new LinkedHashMap<>();
}

record Vendor(String name, Map<Item, BiConsumer<Draft, Object>> appliers, Set<Item> unsupported) {
    Vendor {
        appliers = Map.copyOf(appliers);
        unsupported = Set.copyOf(unsupported);
        for (Item item : Item.values()) {
            // 规则 3：每一项都要表态，做得到或做不到，二选一
            if (appliers.containsKey(item) == unsupported.contains(item))
                throw new IllegalStateException(name + " 对 " + item + " 没表态或表了两次");
            if (item.core && unsupported.contains(item))     // 规则 1：登记时就拒绝
                throw new IllegalStateException(name + " 缺必备能力 " + item);
        }
    }
}

record Built(String vendor, Draft draft, List<Item> ignored) {}

final class ClientBuilder {
    private final Map<String, Vendor> vendors = new HashMap<>();
    ClientBuilder(List<Vendor> list) {
        for (Vendor v : list)
            if (vendors.putIfAbsent(v.name(), v) != null) throw new IllegalStateException("厂商重名: " + v.name());
    }
    Built build(String name, HttpSettings settings) {
        Vendor vendor = vendors.get(name);                   // 规则 7：点名的没有就报错，不换一家
        if (vendor == null) throw new IllegalStateException("没装 " + name + "，现有 " + vendors.keySet());
        List<Item> refused = new ArrayList<>(), ignored = new ArrayList<>();
        for (Item item : Item.values()) {
            Wish wish = settings.wishes().get(item);
            if (wish == null || !vendor.unsupported().contains(item)) continue;
            (wish.need() == Need.REQUIRED ? refused : ignored).add(item);
        }
        // 规则 4：动手之前判完，一次报出全部做不到的必须项
        if (!refused.isEmpty()) throw new IllegalStateException(name + " 做不到: " + refused);
        // 规则 5：尽量项没生效要告警，并带回给调用方
        for (Item item : ignored) System.err.println("告警: " + name + " 不支持 " + item + "，该设置没有生效");
        Draft draft = new Draft();
        for (Item item : Item.values()) {                    // 固定次序
            Wish wish = settings.wishes().get(item);
            if (wish != null && vendor.appliers().containsKey(item))
                vendor.appliers().get(item).accept(draft, wish.value());   // 抛错就整个失败，草稿丢掉
        }
        return new Built(name, draft, List.copyOf(ignored));
    }
}

final class PaymentClients {                                 // 装配和调用方
    static Built forPayment(String vendorName) {
        Vendor basic = new Vendor("basic", Map.of(
                Item.CONNECT_TIMEOUT, (d, v) -> d.options.put("connectMillis", ((Duration) v).toMillis()),
                Item.TLS_TRUST, (d, v) -> d.options.put("trustStore", v)),
                Set.of(Item.COOKIES, Item.HTTP2));
        // 规则 6：安全和超时写成必须；只影响快慢的写成尽量
        HttpSettings settings = new HttpSettings(Map.of(
                Item.CONNECT_TIMEOUT, new Wish(Duration.ofSeconds(2), Need.REQUIRED),
                Item.TLS_TRUST, new Wish("bank-ca", Need.REQUIRED),
                Item.HTTP2, new Wish(true, Need.BEST_EFFORT)));
        return new ClientBuilder(List.of(basic)).build(vendorName, settings);
    }
}
```

### 边界情况

- 空输入：没给的项不翻，用库的默认；`Wish` 的值为 null 骨架没有处理，业务里要拦。
- 重复登记：厂商重名启动失败。
- 并发：登记表建好后只读；每次构建用新草稿。
- 翻译函数抛错：整次构建失败，半成品草稿丢掉；函数里开了线程或连接的话要自己关。
- 什么时候查：`build` 时。`forPayment` 要在启动时调一次；放到第一笔请求里才调，缺项就到那时才报。
- 告警次数：每构建一次打一次，不去重。
- 数量上限、超时：不涉及，超时只是被传递的值；值的范围骨架没有查。
- 长时间运行：设置变更时整份重建，建成功才换掉旧客户端，骨架没有处理。

### 和规格卡不一样的地方

- 规格卡要求表达不了的一律拒绝。这里允许用户把某项标成「尽量」，没生效时告警放行。**这里照本页**：有些项没有只是慢一点。基本项仍听规格卡。
- 框架的「尽量」不出声。**听本页**：必须告警。
