# 调下游挂时限，到点掐断（NettyRoutingFilter）

[← 返回](README.md) · [规格卡](../../../shapes/S36-request-deadline.md) · 实例 [`Z13-04`](cases/Z13-04.md)，部分；同类 [`Z04-12`](cases/Z04-12.md)，部分 · [直接看「照着写」](#照着写)

缺什么：到点只能按失败处理，没有给实现者的处置回调，也不能「再等等」。

## 什么时候照它写

自己发出一个调用，对方迟迟连不上或不回应，要到点掐断，给调用方一个确定的结果。业务例子：支付服务把扣款、查单转给渠道，每个渠道的时限不同；扣款超时只能答「处理中」。
什么时候别用：对方做完会回调、到点还要查单或再等，照 [请求期限](../../spring/x16/S36-async-timeout.md)；调用没有超时参数、取消也停不下来，照 [看门狗](../../spring-boot/x16/S36-watchdog-for-blocking-call.md)。

## 框架固定的流程

网关转发时先挑响应时限：路由元数据 `response-timeout` 优先，没有才用全局值。

<!-- src: spring-cloud-gateway/spring-cloud-gateway-server-webflux/src/main/java/org/springframework/cloud/gateway/filter/NettyRoutingFilter.java:290-306 -->
```java
private @Nullable Duration getResponseTimeout(Route route) {
	try {
		if (route.getMetadata().containsKey(RESPONSE_TIMEOUT_ATTR)) {
			Long routeResponseTimeout = getLong(route.getMetadata().get(RESPONSE_TIMEOUT_ATTR));
			if (routeResponseTimeout != null && routeResponseTimeout >= 0) {
				return Duration.ofMillis(routeResponseTimeout);
			}
			else {
				return null;
			}
		}
	}
	catch (NumberFormatException e) {
		// ignore number format and use global default
	}
	return properties.getResponseTimeout();
}
```

有时限才挂到响应流上。到点抛 `TimeoutException`，统一转成 504：

<!-- src: spring-cloud-gateway/spring-cloud-gateway-server-webflux/src/main/java/org/springframework/cloud/gateway/filter/NettyRoutingFilter.java:202-210 -->
```java
Duration responseTimeout = getResponseTimeout(route);
if (responseTimeout != null) {
	responseFlux = responseFlux
		.timeout(responseTimeout,
				Mono.defer(() -> Mono
					.error(new TimeoutException("Response took longer than timeout: " + responseTimeout))))
		.onErrorMap(TimeoutException.class,
				th -> new ResponseStatusException(HttpStatus.GATEWAY_TIMEOUT, th.getMessage(), th));
}
```

连接时限是另一个数，交给 Netty 计时：

<!-- src: spring-cloud-gateway/spring-cloud-gateway-server-webflux/src/main/java/org/springframework/cloud/gateway/filter/NettyRoutingFilter.java:268-276 -->
```java
protected HttpClient getHttpClient(Route route, ServerWebExchange exchange) {
	Object connectTimeoutAttr = route.getMetadata().get(CONNECT_TIMEOUT_ATTR) != null
			? route.getMetadata().get(CONNECT_TIMEOUT_ATTR) : properties.getConnectTimeout();
	if (connectTimeoutAttr != null) {
		Integer connectTimeout = java.util.Objects.requireNonNull(getInteger(connectTimeoutAttr),
				"connectTimeout must not be null");
		return this.httpClient.option(ChannelOption.CONNECT_TIMEOUT_MILLIS, connectTimeout);
	}
	return httpClient;
```

熔断器接入（`Z04-12`）同一个路数：按 id、组名挑时限，到点记一次失败，给了回退函数就走回退。下面是响应式版；阻塞版是在调用提交到线程池时用 `TimeLimiter` 限时。

<!-- src: spring-cloud-circuitbreaker/spring-cloud-circuitbreaker-resilience4j/src/main/java/org/springframework/cloud/circuitbreaker/resilience4j/ReactiveResilience4JCircuitBreaker.java:99-110 -->
```java
if (tuple.getT2().isPresent()) {
	final Duration timeoutDuration = tuple.getT2().get().getTimeLimiterConfig().getTimeoutDuration();
	toReturn = toReturn.timeout(timeoutDuration)
		// Since we are using the Mono timeout we need to tell the circuit
		// breaker
		// about the error
		.doOnError(TimeoutException.class,
				t -> tuple.getT1().onError(timeoutDuration.toMillis(), TimeUnit.MILLISECONDS, t));
}
if (fallback != null) {
	toReturn = toReturn.onErrorResume(fallback);
}
```

## 实现者写什么

网关：只写配置。两个路由元数据键 `response-timeout`、`connect-timeout`（毫秒），或全局的 `HttpClientProperties`。
熔断器：给 `TimeLimiterConfig`，`run` 时给回退函数；`disable-time-limiter` 开关能整个关掉时限。

## 写错了谁来拦

几乎全在运行时，有的根本不拦：

- `connect-timeout` 不是数字：处理请求时解析抛错。
- **`response-timeout` 不是数字：静默退回全局值。**
- **`response-timeout` 写负数：这条路由不设时限**，全局值也不再生效。全局也没配时同样不设。
- **响应时限只管到响应头回来。** 它只挂在取响应这一步，响应体在之后由 `NettyWriteResponseFilter` 写出（按代码顺序推断）。
- 熔断器按 id、组名都查不到 `TimeLimiterConfig`：用默认配置（没用 `configureDefault` 改过就是库的缺省值，数值在 Resilience4j 里，本仓库看不到），只记一条日志。
- 响应式版用在 `Flux` 上时，时限管的是等下一个元素的间隔，不是整条流的总时长。
- 熔断器的回退函数接住的是一切异常，超时、下游报错、熔断打开都进同一个函数，要自己按类型分。

## 照着写

### 规则

1. 每个目标都有正数时限：单独配的优先，否则用全局默认；没有「不设时限」，配错在启动时失败。检查：配 0、负数、超过上限都起不来。
2. 时限覆盖从发出到结果读完整。检查：对方只回头部、体迟迟不发，到点照样结束。
3. 连接时限单独配，且小于总时限。检查：连接时限大于总时限时启动失败。
4. 到点要取消底层调用；取消只是通知，对方可能已经做了。检查：超时后传输层收到取消。
5. 超时和返回只认先到的；迟到的结果记下来。检查：超时后到达的结果能查到。
6. 超时、对方报错、成功分成不同结果；有副作用的调用超时只能答「结果未知」，请求带幂等号。检查：扣款超时的答复既不是成功也不是失败。
7. 兜底值只给只读调用，且兜底不再发远程调用。检查：给扣款配兜底时启动失败。

### 骨架

示意，已编译，未运行（Java 21）。

<!-- skel -->
```java
import java.time.*;
import java.util.*;
import java.util.concurrent.*;
import java.util.function.*;

record Request(String idempotencyKey, String body) {}
record Response(int status, String body) {}
sealed interface Outcome {
    record Ok(Response response) implements Outcome {}
    record Failed(String reason) implements Outcome {}
    record Unknown(String key) implements Outcome {}
    record Fallback(Response response) implements Outcome {}
}
// result 在响应体读完时才完成。abort 请求中止底层连接：中止成了 result 以 CancellationException 结束，
// 没中止成、响应还是回来了就照常给响应（所以不能用 result.cancel 代替 abort，那样迟到的响应会丢）
record Call(CompletableFuture<Response> result, Runnable abort) {}
interface Transport {
    // 只发起、立即返回
    Call send(String target, Request request, Duration connectTimeout);
}
interface LateSink { void record(String target, String key, Response response, Throwable error); }
record Route(String target, boolean readOnly, Duration connectTimeout, Duration timeout,
             Supplier<Response> fallback) {}   // timeout 为 null 表示用全局默认

final class Downstream {
    private static final Duration MAX = Duration.ofSeconds(60);
    private final Map<String, Route> routes = new HashMap<>();
    private final Transport transport;
    private final LateSink late;

    Downstream(List<Route> configured, Duration defaultTimeout, Transport transport, LateSink late) {
        this.transport = Objects.requireNonNull(transport);
        this.late = Objects.requireNonNull(late);
        for (Route r : configured) {
            Duration timeout = r.timeout() != null ? r.timeout() : defaultTimeout;
            // 规则 1：装配时校验，不许“不设时限”
            if (timeout == null || timeout.toMillis() <= 0 || timeout.compareTo(MAX) > 0)
                throw new IllegalStateException(r.target() + " 时限不对 " + timeout);
            // 规则 3：连接时限小于总时限
            if (r.connectTimeout() == null || r.connectTimeout().toMillis() <= 0
                    || r.connectTimeout().compareTo(timeout) >= 0)
                throw new IllegalStateException(r.target() + " 连接时限不对");
            // 规则 7：有副作用的调用不许配兜底
            if (!r.readOnly() && r.fallback() != null)
                throw new IllegalStateException(r.target() + " 不是只读，不能配兜底");
            Route full = new Route(r.target(), r.readOnly(), r.connectTimeout(), timeout, r.fallback());
            if (routes.put(r.target(), full) != null)
                throw new IllegalStateException("重复配置 " + r.target());
        }
    }
    CompletableFuture<Outcome> call(String target, Request request) {
        Route route = routes.get(target);
        if (route == null) throw new IllegalArgumentException("没配置的目标 " + target);
        Objects.requireNonNull(request.idempotencyKey(), "幂等号");
        Call wire;
        try { wire = transport.send(target, request, route.connectTimeout()); }
        catch (RuntimeException e) { wire = new Call(CompletableFuture.failedFuture(e), () -> {}); }
        Call sent = wire;
        CompletableFuture<Outcome> out = new CompletableFuture<>();
        // 规则 2：raw 在响应体读完才完成，所以时限盖住整段
        CompletableFuture<Void> timer = CompletableFuture.runAsync(() -> {
            // 规则 5：complete 只成功一次
            if (out.complete(onTimeout(route, request))) {
                // 规则 4：抢到超时才取消底层调用
                sent.abort().run();
            }
        }, CompletableFuture.delayedExecutor(route.timeout().toMillis(), TimeUnit.MILLISECONDS));
        sent.result().whenComplete((response, error) -> {
            Outcome result = error != null ? onError(route, request, error) : onResponse(route, request, response);
            if (out.complete(result)) timer.cancel(false);
            // 规则 5：迟到的记下来；自己取消引起的异常不算
            else if (!(error instanceof CancellationException)) late.record(target, request.idempotencyKey(), response, error);
        });
        return out;
    }
    // 规则 6：三种结果分开
    private Outcome onResponse(Route route, Request request, Response response) {
        if (response.status() < 500) return new Outcome.Ok(response);
        return route.readOnly() ? degrade(route, "对方返回 " + response.status())
                : new Outcome.Unknown(request.idempotencyKey());
    }
    private Outcome onError(Route route, Request request, Throwable error) {
        // 规则 6：写操作出错时分不清对方做没做，一律按未知
        return route.readOnly() ? degrade(route, error.toString()) : new Outcome.Unknown(request.idempotencyKey());
    }
    private Outcome onTimeout(Route route, Request request) {
        return route.readOnly() ? degrade(route, "超时") : new Outcome.Unknown(request.idempotencyKey());
    }
    private Outcome degrade(Route route, String reason) {
        if (route.fallback() == null) return new Outcome.Failed(reason);
        // 规则 7：兜底只取本地值
        try { return new Outcome.Fallback(route.fallback().get()); }
        catch (RuntimeException e) { return new Outcome.Failed(reason + "，兜底也失败"); }
    }
}
final class PaymentService {
    private final Downstream downstream;
    PaymentService(Downstream downstream) { this.downstream = downstream; }

    // 装配：清单来自配置，启动时就校验完
    static PaymentService wire(Transport transport, LateSink late) {
        List<Route> routes = List.of(
                new Route("pay", false, Duration.ofSeconds(1), Duration.ofSeconds(5), null),
                new Route("rate", true, Duration.ofMillis(200), null, () -> new Response(200, "上次费率")));
        return new PaymentService(new Downstream(routes, Duration.ofSeconds(2), transport, late));
    }
    String charge(String orderId, String amount) {
        Outcome outcome = downstream.call("pay", new Request(orderId, amount)).join();
        return switch (outcome) {
            case Outcome.Ok ok -> ok.response().status() == 200 ? "已支付" : "被拒绝";
            case Outcome.Unknown unknown -> "处理中";   // 之后按订单号查单，不要直接再扣
            case Outcome.Failed failed -> "处理中";
            case Outcome.Fallback fallback -> throw new IllegalStateException("扣款没有兜底");
        };
    }
}
```

### 边界情况

- 空输入或 null：没配置的目标、缺幂等号直接抛错。
- 重复或重入：同一订单号重发靠渠道按幂等号去重；重复配置启动失败。
- 并发：超时和返回靠 `complete` 只成功一次。
- 失败或结果不明：扣款一律答「处理中」，业务里要接着查单或对账。
- 取值：连接 1 秒和 200 毫秒、总时限 5 秒和 2 秒、上限 60 秒都是示意值。总时限按对方正常耗时的高位定，且小于自己调用方的时限；连接时限按网络往返定。
- 数量或时间上限：骨架没限在途个数，业务里要限并发。
- 长时间运行：计时任务随完成取消；流式下载这类长响应不适合一个总时限，要另加「多久没数据」的时限，骨架没有处理。

### 和规格卡不一样的地方

- 网关和熔断器到点只能按失败收场。规格卡要实现者给处置回调。要查单或再等的听规格卡；只是转发、到点放弃的照本页，因为没有可做的处置。
- 网关允许用负数关掉时限。听规格卡：期限必填。
- 网关配错的响应时限退回全局值。听本页规则 1：启动失败。
