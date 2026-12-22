# 装配时让各家依次改同一个对象（ProxyFactoryCustomizer）

[← 返回](README.md) · [构形说明](../../../shapes/X12-hooks.md) · 实例 `Z24-12`，贴合

现有变体都不合适，差在这里：S20 只通知不改结果，这里回调就是来改东西的。S22 要裁决和合并规则，这里没有。S41 是一层包一层，这里是框架拿着清单挨个调，回调返回 `void`。

## 什么时候照它写

框架正在拼一个对象，快交货前，让别的模块往上面加配置。
例子：每建一个支付渠道客户端，让各模块往它的构造器上加超时、加打点、加验签。
别什么时候用：改的是每一笔请求的数据（并发下共享对象会串，用返回值接力或每次新建）；要能整个换掉对象（见 [接力改写](NEW-relay-rewrite.md)）。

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

这里拷贝发生在构造方法里，新工厂才看得到新登记的回调。

## 照着写

1. 只在装配期用。交货后对象不再改。检查：回调里不保存传入对象的引用。
2. 回调只「加」不「覆盖」。同一项被设两次，框架应当报错。Spring 没做这一步。
3. 顺序就是清单顺序，登记集中在一个地方写。
4. 任一回调抛错就整个装配失败，不交出半成品。不要在外面 `catch` 了继续用那个构造器。
5. 全部回调跑完后做一次整体校验（必填项齐不齐），再生成成品。
6. 登记要在 `build()` 之前完成。

示意，已编译，未运行（Java）：

```text
final class ChannelClientSpec {
    private final Map<String, String> options = new LinkedHashMap<>();

    void set(String key, String value) {
        if (options.putIfAbsent(key, value) != null)
            throw new IllegalStateException("重复设置: " + key);
    }
    Map<String, String> options() { return Map.copyOf(options); }
}

interface ChannelCustomizer { void customize(ChannelClientSpec spec, String channel); }

final class ChannelClientFactory {
    private final List<ChannelCustomizer> customizers;

    ChannelClientFactory(List<ChannelCustomizer> list) { customizers = List.copyOf(list); }

    Map<String, String> create(String channel) {
        var spec = new ChannelClientSpec();
        for (ChannelCustomizer c : customizers) c.customize(spec, channel);
        var options = spec.options();
        if (!options.containsKey("timeout"))
            throw new IllegalStateException("缺 timeout: " + channel);
        return options;
    }
}
```

和构形页不一样的地方：

- 回调没有返回值，但能改结果。「返回值算不算数」这个判断在这里不够用，要看它拿到的对象是不是成品的一部分。
- 只在装配期跑，不在每次请求时跑。
