# 公共过滤器和各接口自配的合成一条链（GatewayFilterChain）

[← 返回](README.md) · [规格卡](../../../shapes/S41-wrapper-stack.md) · 实例 [`Z13-01`](cases/Z13-01.md)，贴合

## 什么时候照它写

层有两个来源：平台给所有接口配的，和每个接口自己在配置里挑的。要合成一条按次序套起来，层里的事是异步的。
例子：订单接口前面，公共的鉴权、耗时记录，加上下单接口自己配的限流、查单接口自己配的缓存。
什么时候别用：只有一个来源、同步调用（用 [一层包一层](../../spring/x12/S41-web-filter-chain.md)）。

## 框架固定的流程

全局过滤器启动时包成和路由过滤器一样的类型，实现了排序接口或标了排序注解的带上次序号：

<!-- src: spring-cloud-gateway/spring-cloud-gateway-server-webflux/src/main/java/org/springframework/cloud/gateway/handler/FilteringWebHandler.java:74-89 -->
```java
	private static List<GatewayFilter> loadFilters(List<GlobalFilter> filters) {
		return filters.stream().map(filter -> {
			GatewayFilterAdapter gatewayFilter = new GatewayFilterAdapter(filter);
			if (filter instanceof Ordered ordered) {
				int order = ordered.getOrder();
				return new OrderedGatewayFilter(gatewayFilter, order);
			}
			else {
				Order order = AnnotationUtils.findAnnotation(filter.getClass(), Order.class);
				if (order != null) {
					return new OrderedGatewayFilter(gatewayFilter, order.value());
				}
			}
			return gatewayFilter;
		}).collect(Collectors.toList());
	}
```

两份清单接在一起，统一排一次：

<!-- src: spring-cloud-gateway/spring-cloud-gateway-server-webflux/src/main/java/org/springframework/cloud/gateway/handler/FilteringWebHandler.java:119-125 -->
```java
	protected List<GatewayFilter> getAllFilters(Route route) {
		List<GatewayFilter> gatewayFilters = route.getFilters();
		List<GatewayFilter> combined = new ArrayList<>(this.globalFilters);
		combined.addAll(gatewayFilters);
		AnnotationAwareOrderComparator.sort(combined);
		return combined;
	}
```

配置文件里写的路由过滤器没有自己的次序时，用它在配置列表里的位置编号（用 Java 代码加的缺省是 0）。缺省过滤器和本路由的过滤器是两张表，各自从 1 编起，再排到一起：

<!-- src: spring-cloud-gateway/spring-cloud-gateway-server-webflux/src/main/java/org/springframework/cloud/gateway/route/RouteDefinitionRouteLocator.java:185-196 -->
```java
		if (!this.gatewayProperties.getDefaultFilters().isEmpty()) {
			filters.addAll(loadGatewayFilters(routeDefinition.getId(),
					new ArrayList<>(this.gatewayProperties.getDefaultFilters())));
		}

		final List<FilterDefinition> definitionFilters = routeDefinition.getFilters();
		if (!CollectionUtils.isEmpty(definitionFilters)) {
			filters.addAll(loadGatewayFilters(routeDefinition.getId(), definitionFilters));
		}

		AnnotationAwareOrderComparator.sort(filters);
		return filters;
```

每一步给当前过滤器一个「从下一个开始」的链。`Mono.defer` 让整段到订阅时才执行，同步抛出的异常也变成失败信号：

<!-- src: spring-cloud-gateway/spring-cloud-gateway-server-webflux/src/main/java/org/springframework/cloud/gateway/handler/FilteringWebHandler.java:147-159 -->
```java
		@Override
		public Mono<Void> filter(ServerWebExchange exchange) {
			return Mono.defer(() -> {
				if (this.index < filters.size()) {
					GatewayFilter filter = filters.get(this.index);
					DefaultGatewayFilterChain chain = new DefaultGatewayFilterChain(this, this.index + 1);
					return filter.filter(exchange, chain);
				}
				else {
					return Mono.empty(); // complete
				}
			});
		}
```

## 实现者写什么

动手前的事写在调下一步之前；动手后的事要接在返回的结果上。写回响应的那层什么也不提前做，全在 `then` 里，出错和取消时另外清理：

<!-- src: spring-cloud-gateway/spring-cloud-gateway-server-webflux/src/main/java/org/springframework/cloud/gateway/filter/NettyWriteResponseFilter.java:89-95 -->
```java
		return chain.filter(exchange)
				.then(Mono.defer(() -> {
					Connection connection = exchange.getAttribute(CLIENT_RESPONSE_CONN_ATTR);

					if (connection == null) {
						return Mono.empty();
					}
```

层与层之间靠请求上的属性传话，比如算目标地址的层写进去，挑实例的层读出来再改写。

## 写错了谁来拦

编译器查签名，次序没有任何检查。

- 全局过滤器没给次序号，按最低优先级排，和真正发请求的那层同级。它写在调下一步之前的事可能在请求发出之后才做（读排序代码得出，没有运行）。
- 缺省过滤器和路由过滤器按号交错：缺省第 2 个排在路由第 1 个后面。
- 同号的先后取决于合并前的位置，改一处配置就可能换序。
- 「之后」的动作按次序倒着执行。想在返回后改响应头，得排在写回层的里面；排在外面时响应已经写出去了。
- 读前面层没放进去的属性，运行到那里才发现：可能报错，也可能那一步被悄悄跳过。
- 不调下一步又返回空，请求安静地结束。

## 照着写

### 规则

1. 每层显式给次序号，不靠配置里的位置；同号启动失败。检查：两层填同一个号，启动抛错。
2. 公共层和接口层合成一张表后排一次，装配时打印每个接口的最终链。检查：日志里能读出下单接口的全部层序。
3. 有先后要求的装配时查；真正干活的是链的末端，不参与排序。检查：没有鉴权层的接口启动失败。
4. 每个分支二选一：调一次下一步并返回它的结果，或返回写明原因的拒绝。检查：返回 null 或调两次得到失败结果。
5. 「之后」的动作接在下一步返回的结果上，不写在调用语句后面。检查：下游 1 秒后才完成，记下的耗时不少于 1 秒。
6. 收尾用 `whenComplete`，成功失败都跑，自己出错不盖结果。检查：下游失败，名额照样归还。
7. 层间传值用声明好的字段，读不到立即失败并带层名。检查：去掉写值的层，错误里指出缺什么。
8. 同步抛出和异步失败对外层是一个样子。检查：某层直接抛异常，外层的收尾仍执行。

### 骨架

示意，已编译，未运行（Java 21）。

<!-- skel -->
```java
import java.util.*;
import java.util.concurrent.*;
import java.util.concurrent.atomic.AtomicBoolean;

record Reply(int status, String body) {}

final class Call {
    final String api, userId;
    private String tenant;
    Call(String api, String userId) { this.api = api; this.userId = userId; }
    void setTenant(String value) { tenant = value; }
    // 规则 7：读不到立即失败
    String tenant(String reader) {
        if (tenant == null) throw new IllegalStateException(reader + " 要 tenant，前面没有层写过");
        return tenant;
    }
}

interface Next { CompletionStage<Reply> proceed(Call call); }
interface Filter { CompletionStage<Reply> apply(Call call, Next next); }
record Layer(String name, int order, Filter filter) {}

final class Chains {
    static Next build(String api, List<Layer> shared, List<Layer> own, Next target) {
        // 规则 2：合成一张表，排一次
        List<Layer> all = new ArrayList<>(shared);
        all.addAll(own);
        all.sort(Comparator.comparingInt(Layer::order));
        // 规则 1：号和名都不许重
        if (all.stream().map(Layer::order).distinct().count() != all.size()
                || all.stream().map(Layer::name).distinct().count() != all.size())
            throw new IllegalStateException(api + " 次序号或层名重复: " + all);
        // 规则 3：必须有鉴权，且在最外面两层里
        int auth = all.stream().map(Layer::name).toList().indexOf("auth");
        if (auth < 0 || auth > 1) throw new IllegalStateException(api + " 鉴权缺失或太靠里");
        System.out.println(api + " 层序: " + all.stream().map(Layer::name).toList());
        // 规则 8：末端同步抛出也变成失败结果
        Objects.requireNonNull(target, "target");
        Next chain = call -> guard("target", () -> target.proceed(call));
        for (Layer layer : all.reversed()) chain = link(layer, chain);
        return chain;
    }

    private static Next link(Layer layer, Next next) {
        return call -> {
            AtomicBoolean used = new AtomicBoolean();
            Next once = c -> {
                // 规则 4：下一步只许调一次
                if (!used.compareAndSet(false, true))
                    return CompletableFuture.failedFuture(new IllegalStateException(layer.name() + " 调了两次"));
                return next.proceed(c);
            };
            return guard(layer.name(), () -> layer.filter().apply(call, once));
        };
    }

    // 规则 8：同步抛出、返回 null 都变成失败结果
    private static CompletionStage<Reply> guard(String name, java.util.function.Supplier<CompletionStage<Reply>> step) {
        try {
            return Objects.requireNonNull(step.get(), name + " 返回了 null");
        } catch (RuntimeException e) {
            return CompletableFuture.failedFuture(e);
        }
    }
}

final class OrderGateway {
    private final Map<String, Next> chains;

    OrderGateway(Next orderService) {
        Layer timing = new Layer("timing", 100, (call, next) -> {
            long start = System.nanoTime();
            // 规则 5、规则 6：接在结果上；记录出错由 whenComplete 挂在原结果之外
            CompletionStage<Reply> result = next.proceed(call);
            result.whenComplete((reply, error) -> System.out.println(
                    call.api + " " + (System.nanoTime() - start) + "ns " + (error == null ? "ok" : "失败")));
            return result;
        });
        Layer auth = new Layer("auth", 200, (call, next) -> {
            // 规则 4：拒绝时写明原因
            if (call.userId == null) return CompletableFuture.completedFuture(new Reply(401, "未登录"));
            call.setTenant("t-" + call.userId);
            return next.proceed(call);
        });
        Semaphore permits = new Semaphore(50);
        Layer limit = new Layer("limit", 300, (call, next) -> {
            call.tenant("limit");   // 只是确认鉴权层写过
            if (!permits.tryAcquire()) return CompletableFuture.completedFuture(new Reply(429, "太频繁"));
            // 规则 6：成败都归还；next 不会同步抛出
            return next.proceed(call).whenComplete((reply, error) -> permits.release());
        });
        List<Layer> shared = List.of(timing, auth);
        this.chains = Map.of(
                "create", Chains.build("create", shared, List.of(limit), orderService),
                "query", Chains.build("query", shared, List.of(), orderService));
    }

    CompletionStage<Reply> handle(String api, String userId) {
        Next chain = chains.get(api);
        if (chain == null) return CompletableFuture.completedFuture(new Reply(404, "没有这个接口"));
        return chain.proceed(new Call(api, userId));
    }
}
```

### 边界情况

- 空输入或 null：没有登录人答 401；接口名不认识答 404。
- 重复或重入：同一层第二次调下一步得到失败结果；重复下单要靠下单服务按单号去重。
- 并发：链装配时建好不再变；`Call` 每次新建，不跨请求复用。
- 失败或超时：失败原样向外传。骨架没有处理超时，下单服务返回的结果要自带超时；超时后结果不明，要查单。
- 取消：调用方取消返回的结果，不会停掉下游。需要能取消时业务里另做。
- 数量上限：限流 50 是示例值。
- 配置变更：骨架不支持运行中改链。要支持就整张表重新装配、一次换掉引用。

### 和规格卡不一样的地方

- 框架按次序号排，允许不给号、允许同号。听规格卡「层序在一处定」：这里号必填且唯一，并打印结果。
- 规格卡要转发基类。这里接口只有一个操作，用不上，照本页。
- 规格卡有下层能力上报和按反序拆除。这里的层不持有要关的资源，没写；层持有资源时听规格卡。
- 规格卡要求不往下传的层在登记时声明次数（R10）。鉴权、限流层会直接拒绝，`Layer` 没有次数这一项。听规格卡：登记时写 0 到 1，没写的按恰好一次。
