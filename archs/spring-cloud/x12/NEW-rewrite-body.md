# 只给一个函数改报文，编解码归框架（RewriteFunction）

[← 返回](README.md) · [构形说明](../../../shapes/X12-hooks.md) · 实例 [`Z14-05`](cases/Z14-05.md)，贴合；[`Z14-06`](cases/Z14-06.md)，贴合；[`Z10-12`](cases/Z10-12.md)，贴合；[`Z16-05`](cases/Z16-05.md)，部分

现有变体都不合适，差在这里：S20 不看返回值，这里返回值就是新数据。S22 只交放行或拒绝。S41 要自己调下一步，这里函数手里没有下一步。S43 改的是启用前备好的对象，这里每个请求现场改在途的数据。

## 什么时候照它写

转发或处理一份报文前要改它的内容，改法各接口不同，而读字节、解码、编码、改长度头这些活每次都一样：前者交给业务填一个函数，后者由框架做。
例子：支付网关收到下单请求，转给渠道前把金额从元改成分、去掉手机号。
别什么时候用：几个模块要依次各改一点（用 [接力改写](../../spring/x12/NEW-relay-rewrite.md)）；只想拒绝、不改内容（用 S22）。

## 框架固定的流程

固定点是过滤器里。先按使用者声明的入类型解码，交给唯一的函数，返回值就是新请求体：

<!-- src: spring-cloud-gateway/spring-cloud-gateway-server-webflux/src/main/java/org/springframework/cloud/gateway/filter/factory/rewrite/ModifyRequestBodyGatewayFilterFactory.java:91-96 -->
```java
				// TODO: flux or mono
				Mono<?> modifiedBody = serverRequest.bodyToMono(inClass)
					.flatMap(originalBody -> rewriteFunction.apply(exchange, originalBody))
					.switchIfEmpty(Mono.defer(() -> (Mono) rewriteFunction.apply(exchange, null)));

				BodyInserter bodyInserter = BodyInserters.fromPublisher(modifiedBody, outClass);
```

注意第 94 行：不只是原请求没有体时用 `null` 调函数，前面那串**没产出值**也会走到这里。函数对一个正常请求返回空 `Mono`，会被用 `null` 再调一次。

然后框架编码新体、去掉旧长度头、换掉请求对象，再往下传：

<!-- src: spring-cloud-gateway/spring-cloud-gateway-server-webflux/src/main/java/org/springframework/cloud/gateway/filter/factory/rewrite/ModifyRequestBodyGatewayFilterFactory.java:96-117 -->
```java
				BodyInserter bodyInserter = BodyInserters.fromPublisher(modifiedBody, outClass);
				HttpHeaders headers = new HttpHeaders();
				headers.putAll(exchange.getRequest().getHeaders());

				// the new content type will be computed by bodyInserter
				// and then set in the request decorator
				headers.remove(HttpHeaders.CONTENT_LENGTH);

				// if the body is changing content types, set it here, to the bodyInserter
				// will know about it
				if (config.getContentType() != null) {
					headers.set(HttpHeaders.CONTENT_TYPE, config.getContentType());
				}
				CachedBodyOutputMessage outputMessage = new CachedBodyOutputMessage(exchange, headers);
				return bodyInserter.insert(outputMessage, new BodyInserterContext(exchangeStrategies))
					// .log("modify_request", Level.INFO)
					.then(Mono.defer(() -> {
						ServerHttpRequest decorator = decorate(exchange, headers, outputMessage);
						return chain.filter(exchange.mutate().request(decorator).build());
					}))
					.onErrorResume(
							(Function<Throwable, Mono<Void>>) throwable -> release(exchange, outputMessage, throwable));
```

写入或后续链出错时释放已缓存的缓冲区，原异常继续往外抛：

<!-- src: spring-cloud-gateway/spring-cloud-gateway-server-webflux/src/main/java/org/springframework/cloud/gateway/filter/factory/rewrite/ModifyRequestBodyGatewayFilterFactory.java:131-137 -->
```java
	protected Mono<Void> release(ServerWebExchange exchange, CachedBodyOutputMessage outputMessage,
			Throwable throwable) {
		if (outputMessage.isCached()) {
			return outputMessage.getBody().map(DataBufferUtils::release).then(Mono.error(throwable));
		}
		return Mono.error(throwable);
	}
```

响应方向（`Z14-06`）用装饰响应对象的办法接入，函数仍是同一个接口。它还多一个次序要求：必须排在真正往外写响应的过滤器之前，所以过滤器自己声明了次序：

<!-- src: spring-cloud-gateway/spring-cloud-gateway-server-webflux/src/main/java/org/springframework/cloud/gateway/filter/factory/rewrite/ModifyResponseBodyGatewayFilterFactory.java:192-195 -->
```java
		@Override
		public int getOrder() {
			return NettyWriteResponseFilter.WRITE_RESPONSE_FILTER_ORDER - 1;
		}
```

## 实现者写什么

一个函数：收请求上下文和解码好的对象（可能是 null），返回新对象的 `Publisher`。

<!-- src: spring-cloud-gateway/spring-cloud-gateway-server-webflux/src/main/java/org/springframework/cloud/gateway/filter/factory/rewrite/RewriteFunction.java:26-37 -->
```java
/**
 * This interface is BETA and may be subject to change in a future release.
 *
 * @param <T> the type of the request/response body (may be null when there is no body)
 * @param <R> the type of element signaled by the {@link Publisher}
 */
public interface RewriteFunction<T, R> extends BiFunction<ServerWebExchange, T, Publisher<R>> {

	@Override
	Publisher<R> apply(ServerWebExchange exchange, @Nullable T body);

}
```

装配时再给出入类型、出类型，可选新的内容类型。一个过滤器只放一个函数。阻塞版网关（`Z16-05`）是同样的形状，函数直接收对象、返回对象。

同一种写法的另一处是函数调用前后的钩子（`Z10-12`）：固定点上只有一个钩子，返回值替换在途消息。那里的缺省实现归一消息失败时只记 debug、原消息照用；使用者自己给一个钩子，缺省的协议处理就整个没了。

## 写错了谁来拦

- 泛型写法的装配方法由编译器核对函数和入出类型是否一致。
- 函数、入类型、出类型缺一个：装配时不报，第一个请求进来才抛空指针。
- 请求方向的函数抛异常：请求失败，下游收不到。
- 请求体整段进内存。太大时由 Spring 编解码器的缓冲上限拦下（推断，这段代码里看不到上限）。
- 响应方向的函数抛异常时，下游已经处理完这次请求了（推断自它在写响应时才跑）。调用方看到的是失败，钱可能已经扣了。

## 照着写

### 规则

1. 业务只写「对象进、对象出」的函数，不碰字节、长度头、内容类型。检查：函数签名里没有 `byte[]` 和请求头。
2. 读进内存前先卡上限，超了拒绝。检查：超限请求函数一次都没被调。
3. 解不开、写不出、不认识内容类型或压缩方式，一律报错，绝不把原文放行。检查：发一个 `text/plain`，下游没收到任何东西。
4. 函数每个请求只调一次；有没有请求体用 `Optional` 明说。检查：空体时调用次数是 1。
5. 函数返回 null 当错误处理，要拒绝就抛异常。检查：返回 null 时请求失败且下游没收到。
6. 长度和类型头由管道按最终字节重算。检查：改短金额后长度头等于新字节数。
7. 函数里不做扣款、记账这类动作，只改数据。检查：函数依赖里没有写接口。
8. 装配时缺函数、缺编解码就启动失败，不等第一个请求。检查：装配传 null，构造直接抛。

### 骨架

示意，已编译，未运行（Java 21）。

<!-- skel -->
```java
import java.util.*;

record Message(Map<String, String> headers, byte[] body) {
    Message {
        Map<String, String> lower = new LinkedHashMap<>(); // 头名统一小写
        headers.forEach((name, value) -> lower.put(name.toLowerCase(Locale.ROOT), value));
        headers = Collections.unmodifiableMap(lower);
        body = body.clone();
    }
}

interface Codec<T> {
    String contentType();
    T decode(byte[] bytes);   // 解不开就抛异常
    byte[] encode(T value);
}

// 规则 1：对象进、对象出
interface Rewrite<T, R> {
    R apply(String requestId, Optional<T> body);
}

final class RewriteRejected extends RuntimeException {
    RewriteRejected(String reason) { super(reason); }
}

final class BodyRewriter<T, R> {
    private final Codec<T> in;
    private final Codec<R> out;
    private final Rewrite<T, R> function;
    private final int maxBytes;

    BodyRewriter(Codec<T> in, Codec<R> out, Rewrite<T, R> function, int maxBytes) {
        // 规则 8：装配时就查
        this.in = Objects.requireNonNull(in, "in");
        this.out = Objects.requireNonNull(out, "out");
        this.function = Objects.requireNonNull(function, "function");
        if (maxBytes <= 0) throw new IllegalArgumentException("maxBytes");
        this.maxBytes = maxBytes;
    }

    Message rewrite(String requestId, Message request) {
        // 规则 2：先卡上限（真实服务要在读流时就截断）
        if (request.body().length > maxBytes) throw new RewriteRejected("请求体超过上限");
        Optional<T> decoded = Optional.empty();
        if (request.body().length > 0) {
            // 规则 3：类型或压缩方式不认识就拒绝
            if (!in.contentType().equals(request.headers().get("content-type"))
                    || request.headers().containsKey("content-encoding"))
                throw new RewriteRejected("内容类型或压缩方式不支持");
            decoded = Optional.of(in.decode(request.body()));
        }
        // 规则 4：只在这里调一次
        R result = function.apply(requestId, decoded);
        // 规则 5：空结果是错误
        if (result == null) throw new RewriteRejected("改写函数返回了 null");
        byte[] bytes = out.encode(result);
        // 规则 6：头按最终字节重算
        Map<String, String> headers = new LinkedHashMap<>(request.headers());
        headers.remove("transfer-encoding");
        headers.put("content-type", out.contentType());
        headers.put("content-length", Integer.toString(bytes.length));
        return new Message(headers, bytes);
    }
}

record ClientOrder(String orderId, String yuan, String phone) {}
record ChannelOrder(String orderId, long cents) {}

interface Channel { String send(Message request); }

final class OrderForwarder {
    private final BodyRewriter<ClientOrder, ChannelOrder> rewriter;
    private final Channel channel;

    OrderForwarder(Codec<ClientOrder> in, Codec<ChannelOrder> out, Channel channel) {
        this.rewriter = new BodyRewriter<>(in, out, OrderForwarder::toChannel, 64 * 1024);
        this.channel = channel;
    }

    // 规则 7：纯转换，不做任何写操作
    static ChannelOrder toChannel(String requestId, Optional<ClientOrder> body) {
        ClientOrder order = body.orElseThrow(() -> new RewriteRejected("下单请求没有内容"));
        Objects.requireNonNull(order.orderId(), "orderId");
        long cents = new java.math.BigDecimal(order.yuan()).movePointRight(2).longValueExact();
        if (cents <= 0) throw new RewriteRejected("金额不合法");
        return new ChannelOrder(order.orderId(), cents); // 手机号不带给渠道
    }

    String forward(String requestId, Message request) {
        // 规则 3、5：改写抛异常时走不到发送
        Message rewritten = rewriter.rewrite(requestId, request);
        return channel.send(rewritten);
    }
}
```

### 边界情况

- 空输入或 null：空体传 `Optional.empty()`，下单场景直接拒绝；函数返回 null 拒绝。金额小数超过两位由 `longValueExact` 抛异常。
- 重复或重入：改写是纯函数，重试再调一次结果一样。下单本身的幂等骨架没有处理，业务里用订单号做幂等键。
- 并发：改写器无可变状态，可共用；编解码器也要线程安全。
- 失败或超时：改写失败不会发给渠道。`send` 超时后结果不明，骨架没有处理，业务里记「待确认」再查单。
- 数量上限：请求体 64 KiB。骨架拿到的已是整段字节，读流时超限就截断要业务里做。
- 长时间运行：不涉及，一次请求内结束；函数里不要做远程调用。
- 改响应方向：下游已经执行过了，改写失败不能回「下单失败」，要回「结果待确认」。骨架只写了请求方向。

### 和构形页不一样的地方

- 构形页的变体里，没有「固定点上一个函数、返回值就是新数据」这一种。听本页。
- 构形页说回调按次序挨个调用。这里每个点只有一个函数；要串几步，在函数里自己组合，或改用接力改写。听本页。
- 框架里函数返回空会用 null 再调一次。听本页规则 4、5：只调一次，空结果就是错。
