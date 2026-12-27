# 装配时让各家依次改同一个对象（ProxyFactoryCustomizer）

[← 返回](README.md) · [规格卡](../../../shapes/S43-defaults-then-customize.md) · 实例 `Z24-12`，贴合 · [直接看「照着写」](#照着写)

属于 S43 先缺省后定制：框架先把对象备好，再拿着清单挨个调回调，回调返回 `void`、直接改这个对象。和旁边几个变体的区别：S20 只通知不改结果；S22 要裁决和合并规则，这里没有；S41 是一层包一层。

## 什么时候照它写

框架正在拼一个对象，快交货前，让别的模块往上面加配置。
例子：每建一个支付渠道客户端，让各模块往它的构造器上加超时、加打点、加验签。
别什么时候用：要改的对象被多个请求共用（并发下会串；每个请求新建一个才行）；要能整个换掉对象（见 [接力改写](NEW-relay-rewrite.md)）。

## 框架固定的流程

建代理前，把清单里的每个回调都叫一遍，交给它同一个 `ProxyFactory`：

<!-- src: spring-web/src/main/java/org/springframework/web/service/invoker/HttpServiceProxyFactory.java:91-98 -->
```java
	private <S> S getProxy(Class<S> serviceType, List<HttpServiceMethod> httpServiceMethods) {
		MethodInterceptor interceptor = new HttpServiceMethodInterceptor(httpServiceMethods);
		ProxyFactory factory = new ProxyFactory(serviceType, interceptor);
		for (ProxyFactoryCustomizer customizer : this.proxyFactoryCustomizers) {
			customizer.customize(factory, serviceType);
		}
		return (S) factory.getProxy(serviceType.getClassLoader());
	}
```

读法：

- 按登记顺序调，不排序，`Ordered` 不起作用（清单只做了 `List.copyOf`，这里直接遍历）。
- 没有 `try`。一个抛错，后面的不调，`createClient` 直接失败。
- 每个服务接口建代理时都跑一遍，回调拿得到 `serviceType`，可以按接口区别对待。

## 实现者写什么

接口一个方法，返回 `void`：

<!-- src: spring-web/src/main/java/org/springframework/web/service/invoker/HttpServiceProxyFactory.java:333-342 -->
```java
	public interface ProxyFactoryCustomizer {

		/**
		 * Customize the {@link ProxyFactory} for the given HTTP service type.
		 * @param proxyFactory the proxy factory to customize
		 * @param serviceType the HTTP service interface type
		 */
		void customize(ProxyFactory proxyFactory, Class<?> serviceType);

	}
```

框架主代码里没有实现。下面是框架测试里的用法：加一个拦截器到最前面。

<!-- src: spring-web/src/test/java/org/springframework/web/service/invoker/HttpServiceProxyFactoryTests.java:41-45 -->
```java
		var proxyFactory = HttpServiceProxyFactory.builderFor(mock(HttpExchangeAdapter.class))
				.proxyFactoryCustomizer((factory, serviceType) -> factory.addAdvice(0, interceptor))
				.build();

		String result = proxyFactory.createClient(Service.class).execute();
```

## 写错了谁来拦

编译器查签名，此外没有。

- 后面的回调可以盖掉前面的设置，没有提示。次序也会被翻过来：两个都用 `addAdvice(0, …)`，后登记的排到最外面（推断自下标 0 的插入语义）。
- `build()` 时清单被拷贝一份。之后再往构造器上登记，对已经建好的工厂静默无效：

<!-- src: spring-web/src/main/java/org/springframework/web/service/invoker/HttpServiceProxyFactory.java:233-240 -->
```java
		public HttpServiceProxyFactory build() {
			Assert.notNull(this.exchangeAdapter, "HttpClientAdapter is required");
			HttpExchangeAdapter adapterToUse = this.exchangeAdapterDecorator.apply(this.exchangeAdapter);

			return new HttpServiceProxyFactory(
					adapterToUse, initArgumentResolvers(), this.requestValuesProcessors,
					this.embeddedValueResolver, this.proxyFactoryCustomizers);
		}
```

拷贝在构造方法里（第 70 行 `List.copyOf`）。要让新登记的回调生效，得重新 `build()`。

## 照着写

### 规则

1. 回调只在装配期写对象；交付以后再写要抛错。检查：回调偷存引用，事后调 `set` 抛异常。
2. 回调只「加」不「覆盖」，同一项设两次报错并点出两家。检查：两个回调都设超时，装配失败。
3. 调用顺序就是清单顺序，登记集中一处，重名在启动时抛错。检查：清单复制成不可变的。
4. 任一回调抛错就整个装配失败，不交出半成品，错误带回调名。检查：第二个抛错，拿不到客户端。
5. 全部回调跑完后做整体校验（必填项齐不齐），再生成成品。检查：清单为空时因缺超时而失败。
6. 每次装配新建一个待改对象，不复用、不并发共享。检查：`new` 出现在装配方法内部。
7. 空键、空值当场拒绝。检查：传 null 抛异常。

### 骨架

示意，已编译；主路径、同一项冲突、回调抛错等失败路径和并发装配另写测试跑过（Java 21）。

<!-- skel -->
```java
import java.util.*;

record ChannelClient(String channel, Map<String, String> options) {}

final class ClientSpec {
    private final Map<String, String> options = new LinkedHashMap<>();
    private final Map<String, String> owners = new HashMap<>();
    private String current;
    private boolean sealed;

    void enter(String customizer) { current = customizer; }

    void set(String key, String value) {
        // 规则 1：交付后不许再写
        if (sealed) throw new IllegalStateException("客户端已交付，不能再改: " + key);
        // 规则 7：空键空值拒绝
        if (key == null || key.isBlank() || value == null || value.isBlank())
            throw new IllegalArgumentException(current + " 给了空的键或值: " + key);
        // 规则 2：只加不覆盖
        String first = owners.putIfAbsent(key, current);
        if (first != null)
            throw new IllegalStateException(key + " 被 " + first + " 和 " + current + " 各设了一次");
        options.put(key, value);
    }

    Map<String, String> seal() {
        sealed = true;
        return Map.copyOf(options);
    }
}

interface ClientCustomizer {
    String name();
    void customize(ClientSpec spec, String channel);
}

final class ClientFactory {
    private final List<ClientCustomizer> customizers;

    ClientFactory(List<ClientCustomizer> list) {
        // 规则 3：复制一份，查重名
        customizers = List.copyOf(list);
        if (customizers.stream().map(ClientCustomizer::name).distinct().count() != customizers.size())
            throw new IllegalStateException("回调重名");
    }

    ChannelClient create(String channel) {
        Objects.requireNonNull(channel, "channel");
        // 规则 6：每次新建
        ClientSpec spec = new ClientSpec();
        for (ClientCustomizer c : customizers) {
            spec.enter(c.name());
            // 规则 4：不吞异常，带上名字往外抛
            try {
                c.customize(spec, channel);
            } catch (RuntimeException e) {
                throw new IllegalStateException("装配 " + channel + " 失败于 " + c.name(), e);
            }
        }
        Map<String, String> options = spec.seal();
        // 规则 5：整体校验
        for (String required : List.of("timeoutMs", "signKeyId"))
            if (!options.containsKey(required))
                throw new IllegalStateException(channel + " 缺 " + required);
        return new ChannelClient(channel, options);
    }
}

record TimeoutCustomizer(String name) implements ClientCustomizer {
    public void customize(ClientSpec spec, String channel) {
        spec.set("timeoutMs", channel.equals("bank") ? "8000" : "3000");
    }
}

record SigningCustomizer(String name, String keyId) implements ClientCustomizer {
    public void customize(ClientSpec spec, String channel) {
        spec.set("signKeyId", keyId);
    }
}

final class PaymentBootstrap {
    static Map<String, ChannelClient> clients() {
        var factory = new ClientFactory(List.of(
                new TimeoutCustomizer("timeout"),
                new SigningCustomizer("signing", "key-2026")));
        Map<String, ChannelClient> clients = new HashMap<>();
        for (String channel : List.of("bank", "wallet"))
            clients.put(channel, factory.create(channel));
        return Map.copyOf(clients);
    }
}

final class PaymentService {
    private final Map<String, ChannelClient> clients = PaymentBootstrap.clients();

    // 启动时装配一次，下单时只取用
    String timeoutOf(String channel) {
        ChannelClient client = clients.get(channel);
        if (client == null) throw new IllegalArgumentException("没有这个渠道: " + channel);
        return client.options().get("timeoutMs");
    }
}
```

### 边界情况

- 空输入或 null：清单为 null 或含 null 在构造时抛错；空清单因缺必填项失败；空键、空值拒绝。
- 重复或重入：同一项设两次报错；回调重名启动时报错。回调里反过来调 `create` 会无限递归，骨架没有处理，不要这么写。
- 并发：待改对象每次新建，只在一个线程里用；工厂的清单不可变。
- 失败或超时：任一回调失败则整个装配失败。回调里不要做远程调用，需要的数据先取好再建工厂。
- 数量上限：不涉及，清单由代码写定。
- 长时间运行：装配完就结束。`sealed` 保证之后没人能改。

### 和规格卡不一样的地方

- 规格卡硬规则 1 要求只跑缺省值也能通过校验。本页是清单为空时因缺超时而失败（规则 5 的检查照这个写）。**听规格卡**则超时这类项先填缺省（不记归属，回调能改），清单为空时不再缺超时；没法给缺省的项才当必填。
- 规格卡硬规则 3 按层定先后，从通用到具体。本页各家不分层，算同一层，撞了就报错（硬规则 7 允许的做法）。**照本页**：清单次序不决定谁赢。
- 规格卡 R10 要求记下每一项是谁设的，本页的归属表没带进成品。听规格卡：成品里一起带上。
- 框架按登记顺序调，后面的回调可以盖掉前面的设置，没有提示。**听规格卡** R8：不靠登记顺序定胜负（本页规则 2）。
