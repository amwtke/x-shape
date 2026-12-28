# 替别人转发的请求，按方法和返回结果决定重发（Retry 过滤器）

[← 返回](README.md) · [规格卡](../../../shapes/S44-backoff-retry.md) · 实例 [`Z14-02`](cases/Z14-02.md)，部分 · [直接看「照着写」](#照着写)

属于 S44 退避重试里替别人转发的那一种：原样重发同一个请求，没有版本凭据（非 S13），不换手段（非 S12）。和自己发起业务调用的退避重试相比：这里不懂业务，只能按方法、状态码、异常类型判断，试完要把最后一次的结果原样还回去。

## 什么时候照它写

网关、代理、中转服务把上游的请求转给下游，希望瞬时故障对上游不可见。业务例子：开放平台把合作方的「查订单」请求转给订单服务，订单服务发版瞬间回 503，中转层隔一会儿再发。
什么时候别用：是自己的业务动作（支付后建运单），能生成幂等键、能查结果，改用 [瞬时故障退避重试](../../spring/x7/S44-retry-with-backoff.md)；要换一台实例，看 [换实例重试](S12-next-instance.md)。

## 框架固定的流程

下游链外面套两层：抛异常走 `retryWhen`，状态码走 `repeatWhen`，两路共用一个轮次计数。

<!-- src: spring-cloud-gateway/spring-cloud-gateway-server-webflux/src/main/java/org/springframework/cloud/gateway/filter/factory/RetryGatewayFilterFactory.java:92-109 -->
```java
// chain.filter returns a Mono<Void>
Publisher<Void> publisher = chain.filter(exchange)
	// .log("retry-filter", Level.INFO)
	.doOnSuccess(aVoid -> updateIteration(exchange))
	.doOnError(throwable -> updateIteration(exchange));

if (hasExceptionRetry) {
	// retryWhen returns a Mono<Void>
	// retry needs to go before repeat
	publisher = ((Mono<Void>) publisher).retryWhen(buildExceptionRetry(exchange, retryConfig));
}
if (hasStatusCodeRepeat) {
	// repeatWhen returns a Flux<Void>
	// so this needs to be last and the variable a Publisher<Void>
	publisher = ((Mono<Void>) publisher).repeatWhen(buildStatusCodeRepeat(exchange, retryConfig));
}

return Mono.fromDirect(publisher);
```

状态码这一路：次数、状态、方法、剩余时间全过才继续，重发前先清场。

<!-- src: spring-cloud-gateway/spring-cloud-gateway-server-webflux/src/main/java/org/springframework/cloud/gateway/filter/factory/RetryGatewayFilterFactory.java:241-248 -->
```java
return companion -> companion.map(ignored -> nextIteration(exchange))
	.map(iteration -> Tuples.of(iteration, nextDelay(iteration, retryConfig)))
	.takeWhile(tuple -> !exceedsMaxIterations(exchange, retryConfig)
			&& isRetryableStatusCode(exchange, retryConfig) && isRetryableMethod(exchange, retryConfig)
			&& withinTimeout(start, retryConfig.getTimeout(), tuple.getT2()))
	.doOnNext(tuple -> reset(exchange))
	.concatMap(tuple -> tuple.getT2().isZero() ? Mono.just(tuple.getT1())
			: Mono.delay(tuple.getT2()).thenReturn(tuple.getT1()));
```

清场：关掉上一次的下游连接，去掉上一次加到响应上的头，撤掉「已经路由过」的记号。

<!-- src: spring-cloud-gateway/spring-cloud-gateway-server-webflux/src/main/java/org/springframework/cloud/gateway/support/ServerWebExchangeUtils.java:224-240 -->
```java
public static void reset(ServerWebExchange exchange) {
	// TODO: what else to do to reset exchange?
	// Dispose and clean up client connection to prevent connection leaks
	Connection conn = exchange.getAttribute(CLIENT_RESPONSE_CONN_ATTR);
	if (conn != null) {
		conn.dispose();
		exchange.getAttributes().remove(CLIENT_RESPONSE_CONN_ATTR);
	}

	// Clean up client response
	exchange.getAttributes().remove(CLIENT_RESPONSE_ATTR);

	// Remove added response headers
	Set<String> addedHeaders = exchange.getAttributeOrDefault(CLIENT_RESPONSE_HEADER_NAMES, Collections.emptySet());
	addedHeaders.forEach(header -> exchange.getResponse().getHeaders().remove(header));
	removeAlreadyRouted(exchange);
}
```

缺省值：3 次重试（加首次共 4 次）、只对 GET、5xx 和读写异常、超时异常；间隔和总时限缺省没有。

<!-- src: spring-cloud-gateway/spring-cloud-gateway-server-webflux/src/main/java/org/springframework/cloud/gateway/filter/factory/RetryGatewayFilterFactory.java:376-390 -->
```java
private int retries = 3;

private List<Series> series = toList(Series.SERVER_ERROR);

private List<HttpStatus> statuses = new ArrayList<>();

private List<HttpMethod> methods = toList(HttpMethod.GET);

private List<Class<? extends Throwable>> exceptions = toList(IOException.class, TimeoutException.class);

private @Nullable BackoffConfig backoff;

private @Nullable JitterConfig jitter;

private @Nullable Duration timeout;
```

## 实现者写什么

每条路由配 `retries`、`series`、`statuses`、`methods`、`exceptions`、`backoff`、`jitter`、`timeout`。过滤器装配时会给所在路由声明缓存请求体，好让重发时能重读。

## 写错了谁来拦

装配时校验次数大于 0、可重试条件不能全空、方法清单非空：

<!-- src: spring-cloud-gateway/spring-cloud-gateway-server-webflux/src/main/java/org/springframework/cloud/gateway/filter/factory/RetryGatewayFilterFactory.java:396-410 -->
```java
public void validate() {
	Assert.isTrue(this.retries > 0, "retries must be greater than 0");
	Assert.isTrue(!this.series.isEmpty() || !this.statuses.isEmpty() || !this.exceptions.isEmpty(),
			"series, status and exceptions may not all be empty");
	Assert.notEmpty(this.methods, "methods may not be empty");
	if (this.backoff != null) {
		this.backoff.validate();
	}
	if (this.jitter != null) {
		this.jitter.validate();
	}
	if (this.timeout != null) {
		Assert.isTrue(!timeout.isNegative(), "timeout should be >= 0");
	}
}
```

下面这些没人拦：

- 把 POST 配进 `methods`，框架照做，不问能不能做两遍。
- 不配 `backoff` 就是立刻重发；`timeout` 只决定还发不发下一次，不打断正在等的那次。
- 异常只看它本身和直接原因，包得更深的匹配不上。
- 直接传自定义 `Retry`、`repeat` 的入口不做上面的校验。

## 照着写

### 规则

1. 方法清单缺省只放读请求；写请求只有「带幂等键且这个下游按键去重」才重发，键原样透传，中转层不许自己每次换一个。检查：不带键的 POST 超时后只发一次。
2. 只对清单里的状态码和异常重发；其余原样返回或抛出。检查：400 只发一次。
3. 重发前丢掉上一次的响应：关连接，不把它的头和半截内容混进下一次。检查：第二次成功时，返回里没有第一次的东西。
4. 请求体要能重读：先整份缓存并设大小上限，超过上限的请求只发一次。检查：大请求失败后不重发。
5. 次数、总时限、单次超时都有值；睡完会超总时限就不睡。检查：下游一直挂住，整体按时返回。
6. 间隔递增加抖动。检查：相邻间隔越来越长且不完全相同。
7. 试完把最后一次的响应原样还给上游（状态码、内容都不改）；最后一次是异常就抛那个异常。检查：下游一直 503，上游看到 503。
8. 配置在启动时校验；整条链路只在一层重试。检查：配 0 次或空清单，启动失败（「只在一层」不在骨架里）。

### 骨架

示意，已编译，未运行（Java 21）。

<!-- skel -->
```java
import java.io.IOException;
import java.time.Duration;
import java.util.*;
import java.util.concurrent.ThreadLocalRandom;

record Request(String method, String path, Map<String, String> headers, byte[] body) {}

interface Response extends AutoCloseable {
    int status();
    @Override void close();
}

interface Upstream {
    /** 按 timeout 结束；超时、断开抛 IOException。每次返回一个新的 Response。 */
    Response send(Request request, Duration timeout) throws IOException;
}

record Rule(int retries, Set<String> safeMethods, boolean dedupesByKey, Set<Integer> statuses,
        int maxReplayBytes, Duration budget, Duration callTimeout, Duration firstDelay) {
    Rule {                                         // 规则 8：启动时校验
        if (retries < 1 || safeMethods.isEmpty() || statuses.isEmpty() || maxReplayBytes < 0
                || !budget.isPositive() || !callTimeout.isPositive() || firstDelay.toMillis() < 2)
            throw new IllegalArgumentException("路由重试配置不合法");
    }

    boolean replayable(Request r) {
        boolean safe = safeMethods.contains(r.method())
                || (dedupesByKey && r.headers().containsKey("Idempotency-Key"));   // 规则 1
        return safe && r.body().length <= maxReplayBytes;                          // 规则 4
    }
}

final class Forwarder {
    private final Upstream upstream;
    private final Rule rule;

    Forwarder(Upstream upstream, Rule rule) {
        this.upstream = upstream;
        this.rule = rule;
    }

    /** 返回的 Response 由调用方关闭。 */
    Response forward(Request request) throws IOException {
        long deadline = System.nanoTime() + rule.budget().toNanos();
        int retries = rule.replayable(request) ? rule.retries() : 0;
        long delay = rule.firstDelay().toMillis();
        for (int n = 0; ; n++) {
            Response response = null;
            IOException failure = null;
            Duration left = Duration.ofNanos(Math.max(1, deadline - System.nanoTime()));
            try {                                   // 规则 5：单次超时不超过剩余时间
                response = upstream.send(request,
                        left.compareTo(rule.callTimeout()) < 0 ? left : rule.callTimeout());
            } catch (IOException e) {               // 规则 2：只接清单里的异常
                failure = e;
            }
            if (response != null && !rule.statuses().contains(response.status())) return response;
            long sleep = delay + ThreadLocalRandom.current().nextLong(delay / 2);   // 规则 6
            boolean last = n >= retries || sleep * 1_000_000 >= deadline - System.nanoTime();  // 规则 5
            if (!last && pause(sleep)) {
                if (response != null) response.close();   // 规则 3：丢掉上一次
                delay *= 2;
                continue;
            }
            if (response != null) return response;  // 规则 7：原样交回
            throw failure;
        }
    }

    private static boolean pause(long millis) {
        try {
            Thread.sleep(millis);
            return true;
        } catch (InterruptedException e) {
            Thread.currentThread().interrupt();
            return false;
        }
    }
}

final class Wiring {
    static Forwarder orderRoute(Upstream orderService) {
        Rule rule = new Rule(2, Set.of("GET", "HEAD"), true, Set.of(502, 503, 504), 64 * 1024,
                Duration.ofSeconds(5), Duration.ofSeconds(2), Duration.ofMillis(100));
        return new Forwarder(orderService, rule);
    }
}

/** 调用方：开放平台的订单接口。 */
final class OrderEndpoint {
    static int handle(Forwarder forwarder, Request incoming) {
        try (Response response = forwarder.forward(incoming)) {
            return response.status();
        } catch (IOException e) {
            return 504;                             // 结果不明，交给合作方按同一个键重交
        }
    }
}
```

### 边界情况

- 空输入或 null：骨架没有处理，接入层要保证 `body` 不为 null（空体用长度 0 的数组），请求头名大小写统一。
- 重复或重入：上游自己重交时带同一个键，靠下游去重。
- 并发：`Forwarder` 没有共享可变状态。
- 失败或超时后结果不明：抛异常给接入层，回 504；不代替上游判断做没做。
- 数量或时间上限：次数、总时限、单次超时、缓存大小都有。单次超时靠 `Upstream` 实现遵守。
- 长时间运行：等待占着线程，间隔要短。流式响应一旦开始往外写就不能再重发（骨架在写出之前返回）。
- 下游大面积故障时，重试会把流量放大到最多 `retries+1` 倍；要另配熔断或重试配额（骨架没有处理）。

### 和规格卡不一样的地方

- 框架缺省不等间隔；规格卡 R3、硬规则 5 要求递增、封顶、带抖动，本页规则 6 没写封顶。听规格卡：再加一个间隔上限。
- 规格卡 R6：对方说了过多久再来，至少等那么久。本页不读下游给的等待时间。听规格卡：照它等，等完再发一次放不进总时限就把这次响应交回去。
- 规格卡 R7：停机或调用方放弃时，等待要能取消。本页规则没写，骨架只响应线程中断。听规格卡：上游断开后也不再重发。
- 规格卡硬规则 1 要求失败分三类。本页只按清单决定发不发。照本页：中转层不懂业务，做没做留给上游和下游按幂等键处理。
- 规格卡 R15、硬规则 4：发之前算上单次超时，放不进总时限就不发。本页规则 5 只看睡完超不超，骨架把单次超时压到剩余时间再发。听规格卡。
- 规格卡要求总时限装得下全部次数和间隔，让总时限先到要显式声明。`Wiring` 里 3 次各 2 秒加间隔最长约 6.45 秒，总时限只有 5 秒。听规格卡：调大总时限、减次数，或写明总时限先到。
- 规格卡第 2 节、R5：声明对方去重要带保留期，不声明就当对方不去重。本页的 `dedupesByKey` 只是个开关。听规格卡：配置里给保留期。
