# 给出站调用套认证打点等层（ExchangeFilterFunction）

[← 返回](README.md) · [规格卡](../../../shapes/S41-wrapper-stack.md) · 实例 `Z27-06`，贴合

## 什么时候照它写

调外部系统时要统一加点东西，调用处的代码不想改。每层能改请求、看响应、重试或干脆不发。
例子：调支付渠道时套上签名、限流、超时、错误转换。
别什么时候用：只想在发之前否决（用 S22 更难写错）。

分界：层自己调下一步归 S41；层只给结论、由框架决定往下走不走归 S22。

## 框架固定的流程

层与层怎么叠：`a.andThen(b)` 里 `a` 在外、`b` 在内。

<!-- src: spring-webflux/src/main/java/org/springframework/web/reactive/function/client/ExchangeFilterFunction.java:48-63 -->
```java
	default ExchangeFilterFunction andThen(ExchangeFilterFunction afterFilter) {
		Assert.notNull(afterFilter, "ExchangeFilterFunction must not be null");
		return (request, next) ->
				filter(request, afterRequest -> afterFilter.filter(afterRequest, next));
	}

	/**
	 * Apply this filter to the given {@linkplain ExchangeFunction}, resulting
	 * in a filtered exchange function.
	 * @param exchange the exchange function to filter
	 * @return the filtered exchange function
	 */
	default ExchangeFunction apply(ExchangeFunction exchange) {
		Assert.notNull(exchange, "ExchangeFunction must not be null");
		return request -> this.filter(request, exchange);
	}
```

构建客户端时按登记顺序叠成一个，先登记的在最外层：

<!-- src: spring-webflux/src/main/java/org/springframework/web/reactive/function/client/DefaultWebClientBuilder.java:295-297 -->
```java
		ExchangeFilterFunction filterFunctions = (this.filters != null ? this.filters.stream()
				.reduce(ExchangeFilterFunction::andThen)
				.orElse(null) : null);
```

每次请求再把观测层接到最里面，最里层才是真正发请求的实现：

<!-- src: spring-webflux/src/main/java/org/springframework/web/reactive/function/client/DefaultWebClient.java:439-442 -->
```java
				ExchangeFilterFunction filterFunction = new ObservationFilterFunction(observation.getContext());
				if (filterFunctions != null) {
					filterFunction = filterFunctions.andThen(filterFunction);
				}
```

最外面兜一个「一个响应都没给」的错误：

<!-- src: spring-webflux/src/main/java/org/springframework/web/reactive/function/client/DefaultWebClient.java:451-456 -->
```java
				Mono<ClientResponse> responseMono = Mono.defer(
								() -> finalFilterFunction.apply(exchangeFunction).exchange(request))
						.checkpoint("Request to " +
								WebClientUtils.getRequestDescription(request.method(), request.url()) +
								" [DefaultWebClient]")
						.switchIfEmpty(NO_HTTP_CLIENT_RESPONSE_ERROR);
```

推断自叠放顺序：某一层不往里传，观测层和真正的发送都不会执行。

## 实现者写什么

框架自带的基本认证层。请求对象不可变，改头要复制一份再往里传：

<!-- src: spring-webflux/src/main/java/org/springframework/web/reactive/function/client/ExchangeFilterFunctions.java:98-104 -->
```java
	public static ExchangeFilterFunction basicAuthentication(String username, String password, @Nullable Charset charset) {
		String encodedCredentials = HttpHeaders.encodeBasicAuth(username, password, charset);
		return (request, next) ->
				next.exchange(ClientRequest.from(request)
						.headers(headers -> headers.setBasicAuth(encodedCredentials))
						.build());
	}
```

## 写错了谁来拦

- 编译器查类型。
- 整条链返回空：抛 `IllegalStateException`（上面的 `switchIfEmpty`）。
- 拿到响应后既不读掉也不往外交：没人拦。接口注释要求必须处理掉响应内容。重试前丢弃旧响应也算。
- 重试就是再调一次 `next.exchange`，里层全部重跑，请求体重新写一遍（推断）。非幂等接口会重复扣款，没有任何保护。

## 照着写

1. 请求对象做成不可变，层里改就复制。
2. 层的顺序写在一处。要想清楚：重试层在签名层外面，每次重试才会重新签名。
3. 拿了响应就必须二选一：原样或转换后交给外层，或者读完/释放掉再报错。
4. 重试只包幂等调用；扣款类要带幂等键。
5. 不往里传时返回一个明确的结果或错误，不返回空。
6. 凭证之类在建层时传入，层里不存请求级状态。

示意，已编译，未运行（Java）（同步写法）：

<!-- stub: record PayResult(boolean ok) {} -->

```text
record PayCall(String orderId, Map<String, String> headers) {
    PayCall { headers = Map.copyOf(headers); }
    PayCall header(String k, String v) {
        var m = new LinkedHashMap<>(headers);
        m.put(k, v);
        return new PayCall(orderId, m);
    }
}

interface Gateway { PayResult send(PayCall call); }
interface GatewayLayer { PayResult send(PayCall call, Gateway next); }

static Gateway apply(List<GatewayLayer> layers, Gateway real) {
    Gateway chain = real;
    for (int i = layers.size() - 1; i >= 0; i--) {
        GatewayLayer layer = layers.get(i);
        Gateway next = chain;
        chain = call -> layer.send(call, next);
    }
    return chain;
}

GatewayLayer idempotency = (call, next) ->
        next.send(call.header("Idempotency-Key", call.orderId()));
```

和规格卡不一样的地方：

- 层不是「实现下一层的接口」，而是单独的过滤器接口加一个 `next`；套好以后才又变回同一个接口。
- 观测层由框架固定放在最里面，用 `filter` 登记的层排不到它里面去。
- 整个换掉最里层实现是允许的（`exchangeFunction`）。
