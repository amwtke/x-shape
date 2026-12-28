# 给出站调用套认证打点等层（ExchangeFilterFunction）

[← 返回](README.md) · [规格卡](../../../shapes/S41-wrapper-stack.md) · 实例 `Z27-06`，贴合 · [直接看「照着写」](#照着写)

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

### 规则

1. 请求对象不可变，层里要改就复制一份往下传。检查：请求是 record，里面的集合做了只读复制。
2. 层的顺序只写一处，重试层必须在签名层外面（每次重发都重新签名）。检查：顺序写反，装配失败。
3. 不打算交给外层的响应，丢弃前先关掉。检查：重试三次，前两次的响应都被关。
4. 只有带幂等键的请求才重试，次数有上限。检查：不带键时最里层只被调一次。
5. 超时或断线说明结果不明，返回「未知」，不当成失败，也不返回 null。检查：让最里层抛超时，拿到 `UNKNOWN`。
6. 密钥之类在建层时传入，层里不存请求级状态。检查：层的字段全是 final。

### 骨架

示意，已编译，未运行（Java 21）。同步写法。

<!-- skel -->
```java
import java.io.UncheckedIOException;
import java.util.*;
import java.util.function.Function;

enum PayStatus { OK, DECLINED, BUSY, UNKNOWN }

// 规则 1：不可变，改就复制
record PayCall(String orderId, long cents, Map<String, String> headers) {
    PayCall {
        Objects.requireNonNull(orderId, "orderId");
        if (cents <= 0) throw new IllegalArgumentException("金额必须大于 0");
        headers = Map.copyOf(headers);
    }
    PayCall header(String key, String value) {
        Map<String, String> copy = new HashMap<>(headers);
        copy.put(key, value);
        return new PayCall(orderId, cents, copy);
    }
}

record PayReply(PayStatus status, AutoCloseable body) implements AutoCloseable {
    static PayReply of(PayStatus status) { return new PayReply(status, () -> {}); }
    @Override public void close() {
        try { body.close(); } catch (Exception e) { System.err.println("响应没关掉: " + e); }
    }
}

interface Gateway { PayReply send(PayCall call); }

interface GatewayLayer {
    String name();
    PayReply send(PayCall call, Gateway next);
}

// 规则 6：字段只有建层时传入的东西
record IdempotencyLayer(String name) implements GatewayLayer {
    public PayReply send(PayCall call, Gateway next) {
        return next.send(call.header("Idempotency-Key", call.orderId()));
    }
}

record RetryLayer(String name, int maxAttempts) implements GatewayLayer {
    public PayReply send(PayCall call, Gateway next) {
        // 规则 4：没有幂等键只发一次
        int limit = call.headers().containsKey("Idempotency-Key") ? maxAttempts : 1;
        PayReply reply = next.send(call);
        for (int i = 1; i < limit && reply.status() == PayStatus.BUSY; i++) {
            // 规则 3：丢弃旧响应前先关掉
            reply.close();
            reply = next.send(call);
        }
        return reply;
    }
}

record SignLayer(String name, Function<PayCall, String> signer) implements GatewayLayer {
    public PayReply send(PayCall call, Gateway next) {
        return next.send(call.header("Signature", signer.apply(call)));
    }
}

final class Gateways {
    static Gateway build(List<GatewayLayer> layers, Gateway real) {
        List<String> names = layers.stream().map(GatewayLayer::name).toList();
        // 规则 2：顺序在装配时查
        int retry = names.indexOf("retry"), sign = names.indexOf("sign");
        if (new HashSet<>(names).size() != names.size() || sign < 0 || retry > sign)
            throw new IllegalStateException("层重名、缺 sign，或 retry 不在 sign 外面: " + names);
        // 规则 5：最里层把超时、断线转成「未知」，null 直接报错
        Gateway chain = call -> {
            try {
                return Objects.requireNonNull(real.send(call), "渠道实现返回了 null");
            } catch (UncheckedIOException e) {
                return PayReply.of(PayStatus.UNKNOWN);
            }
        };
        for (int i = layers.size() - 1; i >= 0; i--) {
            GatewayLayer layer = layers.get(i);
            Gateway next = chain;
            chain = call -> Objects.requireNonNull(layer.send(call, next), () -> layer.name() + " 返回了 null");
        }
        return chain;
    }
}

final class PaymentService {
    private final Gateway gateway;

    PaymentService(Gateway real, Function<PayCall, String> signer) {
        // 规则 2：顺序只写在这里，先写的在外层
        this.gateway = Gateways.build(List.of(
                new IdempotencyLayer("idempotency"),
                new RetryLayer("retry", 3),
                new SignLayer("sign", signer)), real);
    }

    PayStatus pay(String orderId, long cents) {
        // 在数据库事务外面调
        try (PayReply reply = gateway.send(new PayCall(orderId, cents, Map.of()))) {
            return reply.status();
        }
    }
}
```

### 边界情况

- 空输入或 null：订单号为 null、金额不为正在建请求时抛错；任何一层返回 null 抛错并带层名。
- 重复或重入：除重试层外，每层只许调一次 `next`，调两次就发两次，骨架不拦。幂等层要排在重试层外面，放反了会静默变成不重试。
- 层抛错：发出之前抛，请求没出去。拿到响应之后抛，这一层要先 `close`，结果按不明处理。
- 重复提交：幂等键用订单号，渠道要认这个键。一个订单分多笔支付时，键要换成支付单号。
- 并发：链和层无可变状态，可共用。同一订单并发调用，骨架没有处理，业务里要先抢占支付单状态。
- 失败或超时：超时返回 `UNKNOWN`，不自动重发；业务里要记「待确认」，再查单或对账。只有渠道明确说「忙」才重发。真实客户端抛的超时、断线要包成 `UncheckedIOException` 才会变成 `UNKNOWN`；别的异常原样抛出，也可能已经发出去了。
- 数量上限：最多发 3 次。重发之间没有退避，业务里要加间隔，见 [重试](../x7/S44-retry-with-backoff.md)。
- 长时间运行：超时要设在真实客户端上，骨架没有处理。

### 和规格卡不一样的地方

- 规格卡让层实现和下层相同的接口。这里层是「过滤器接口加 `next`」，套好后才变回 `Gateway`。听本页的：单操作接口这样写省掉每层一个转发基类。
- Spring 把观测层固定放在最里面，重试再调 `next` 时里层全部重跑，也不问是否幂等。听本页的规则 4。
- 规格卡要求层数上限、按相反顺序拆除。骨架没写（层数由装配处的固定清单决定，层不持有资源）。清单来自配置时听规格卡，加上限。
- 规格卡要求往里传默认恰好一次，重试这类传多次的层要在登记时声明次数（R10）。这里次数只是 `RetryLayer` 自己的 `maxAttempts`，装配时不收也不查。听规格卡：装配处登记每层次数；以后加限流层，限速值乘它里面各层最多次数不能超过渠道限值，放在重试里面最省事。
