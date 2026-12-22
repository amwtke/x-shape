# 没指定就按依赖探测缺省实现（DefaultRestClientBuilder）

[← 返回](README.md) · [规格卡](../../../shapes/S03-switchable-policy.md) · 实例 `Z24-34`，部分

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

1. 生产代码显式指定实现，探测只当开箱缺省。
2. 启动时记一行日志：选了哪家，是显式还是探测。
3. 有两家以上可用又没指定，对要紧的业务就启动失败。
4. 探测顺序只写在一处，并有测试固定它。
5. 启动时选一次，对象建好后不换。

示意，已编译，未运行（Java）：

<!-- stub: interface Logger { void info(String s); } -->

```text
interface InvoiceSender { void send(String invoice); }

record Candidate(String name, String markerClass, Supplier<InvoiceSender> create) {}

static InvoiceSender choose(InvoiceSender explicit, List<Candidate> ordered, Logger log) {
    if (explicit != null) {
        log.info("发票通道：显式指定 " + explicit.getClass().getName());
        return explicit;
    }
    List<Candidate> found = ordered.stream()
            .filter(c -> present(c.markerClass())).toList();
    if (found.size() != 1) {
        throw new IllegalStateException("请显式指定发票通道，探测到 " + found.size() + " 家");
    }
    log.info("发票通道：探测到 " + found.get(0).name());
    return found.get(0).create().get();
}

static boolean present(String className) {
    try { Class.forName(className, false, Thread.currentThread().getContextClassLoader()); return true; }
    catch (ClassNotFoundException e) { return false; }
}
```

和规格卡不一样的地方：

- 没有按名字的注册表，候选和顺序写死在 `if` 链里。
- 选一次就固定，不能在线切换，出错不回退。
