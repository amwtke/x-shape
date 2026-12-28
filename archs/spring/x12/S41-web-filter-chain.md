# 一层包一层，自己决定往不往下传（WebFilter）

[← 返回](README.md) · [规格卡](../../../shapes/S41-wrapper-stack.md) · 实例 `Z23-05`，贴合 · [直接看「照着写」](#照着写)

## 什么时候照它写

要把整个处理过程包起来：前后都能做事，能改入参，能不往下走直接答复。
例子：订单接口外面依次套限流、鉴权、审计；预检请求在某一层就答掉。
别什么时候用：只要一个「过不过」的结论（用 S22，层不必拿着下一步，也就漏不掉）。

分界：层自己调下一步归 S41；层只给结论、由框架决定往下走不走归 S22。

## 框架固定的流程

启动时从后往前把过滤器串起来，串好后不再变，所有请求共用：

<!-- src: spring-web/src/main/java/org/springframework/web/server/handler/DefaultWebFilterChain.java:60-67 -->
```java
	private static DefaultWebFilterChain initChain(List<WebFilter> filters, WebHandler handler) {
		DefaultWebFilterChain chain = new DefaultWebFilterChain(filters, handler, null, null);
		ListIterator<? extends WebFilter> iterator = filters.listIterator(filters.size());
		while (iterator.hasPrevious()) {
			chain = new DefaultWebFilterChain(filters, handler, iterator.previous(), chain);
		}
		return chain;
	}
```

每一环把「后面的整条链」交给本层，走到头才调真正的处理器：

<!-- src: spring-web/src/main/java/org/springframework/web/server/handler/DefaultWebFilterChain.java:91-101 -->
```java
	@Override
	public Mono<Void> filter(ServerWebExchange exchange) {
		return Mono.defer(() ->
				this.currentFilter != null && this.chain != null ?
						invokeFilter(this.currentFilter, this.chain, exchange) :
						this.handler.handle(exchange));
	}

	private Mono<Void> invokeFilter(WebFilter filter, DefaultWebFilterChain chain, ServerWebExchange exchange) {
		return filter.filter(exchange, chain).checkpoint(filter.toString());
	}
```

层的先后在一个地方定：从容器收集时按顺序注解排好。

<!-- src: spring-web/src/main/java/org/springframework/web/server/adapter/WebHttpHandlerBuilder.java:168-172 -->
```java
		List<WebFilter> webFilters = context
				.getBeanProvider(WebFilter.class)
				.orderedStream()
				.toList();
		builder.filters(filters -> filters.addAll(webFilters));
```

手工用 `filters(...)` 改清单时，清单什么顺序就什么顺序。

## 实现者写什么

框架自带的跨域过滤器：不合规或是预检请求就返回空，不往下传；否则调 `chain.filter`。

<!-- src: spring-web/src/main/java/org/springframework/web/cors/reactive/CorsWebFilter.java:64-73 -->
```java
	@Override
	public Mono<Void> filter(ServerWebExchange exchange, WebFilterChain chain) {
		ServerHttpRequest request = exchange.getRequest();
		CorsConfiguration corsConfiguration = this.configSource.getCorsConfiguration(exchange);
		boolean isValid = this.processor.process(corsConfiguration, exchange);
		if (!isValid || CorsUtils.isPreFlightRequest(request)) {
			return Mono.empty();
		}
		return chain.filter(exchange);
	}
```

不往下传的那一层要自己把响应写好（这里由 `processor.process` 负责）。

## 写错了谁来拦

编译器管方法签名，此外没有。

- 忘了调 `chain.filter`，或者调了但没把返回的 `Mono` 接到返回值上：后面全部静默跳过，没有报错。
- 响应式里「调用」不等于「执行」。`chain.filter(exchange); return Mono.empty();` 是典型错误。
- 订阅两次下游就执行两次（推断：链节点无状态，没有防重）。写操作接口上做重试要小心。
- 一层出错，错误信号向外传，外层能接住。它还没往下传就出错的话，里层不会执行。

## 照着写

### 规则

1. 每一层的每条分支二选一：返回下一步的结果，或返回带状态码和原因的答复。不返回 null。检查：链对每层的返回值判空，报层名。
2. 下一步最多调一次，所以这条链里做不了重试。要重发用 [出站过滤器](S41-exchange-filter.md) 那种链。检查：第二次调用抛异常。
3. 层的顺序只在装配处写一次，有先后要求的在装配时查。检查：把鉴权挪到审计后面，启动失败。
4. 层有名字，重名、空名、超过层数上限，装配时抛错。检查：重复登记一层，启动失败。
5. 层和链里不存请求级字段。检查：层类的字段全是 final，且并发安全。
6. 「前面做了、后面要撤」的事放进 `finally`；收尾自己失败不能盖掉业务结果。检查：让审计抛错，下单结果不变。

### 骨架

示意，已编译，未运行（Java 21）。同步写法。

<!-- skel -->
```java
import java.util.*;
import java.util.concurrent.Semaphore;
import java.util.concurrent.atomic.AtomicBoolean;
import java.util.function.Consumer;

record OrderRequest(String orderId, String userId) {
    OrderRequest { Objects.requireNonNull(orderId, "orderId"); }
}
record Reply(int status, String body) {}

interface OrderHandler { Reply handle(OrderRequest request); }

interface OrderFilter {
    String name();
    Reply filter(OrderRequest request, OrderHandler next);
}

final class OrderChain {
    static final int MAX_DEPTH = 8;

    static OrderHandler build(List<OrderFilter> filters, OrderHandler target) {
        List<OrderFilter> copy = List.copyOf(filters);
        // 规则 4：层数、名字在装配时查
        if (copy.size() > MAX_DEPTH) throw new IllegalStateException("层数超过 " + MAX_DEPTH);
        List<String> names = copy.stream().map(OrderFilter::name).toList();
        if (names.stream().anyMatch(String::isBlank) || new HashSet<>(names).size() != names.size())
            throw new IllegalStateException("层名为空或重复: " + names);
        // 规则 3：有先后要求的层在这里查
        int auth = names.indexOf("auth"), audit = names.indexOf("audit");
        if (auth < 0 || audit < 0 || auth > audit)
            throw new IllegalStateException("必须有 auth、audit，且 auth 在外: " + names);
        OrderHandler chain = Objects.requireNonNull(target, "target");
        for (int i = copy.size() - 1; i >= 0; i--) chain = link(copy.get(i), chain);
        return chain;
    }

    private static OrderHandler link(OrderFilter filter, OrderHandler next) {
        return request -> {
            AtomicBoolean called = new AtomicBoolean();
            // 规则 2：守卫是每次请求新建的
            OrderHandler once = r -> {
                if (!called.compareAndSet(false, true))
                    throw new IllegalStateException(filter.name() + " 调了两次下一步");
                return next.handle(r);
            };
            // 规则 1：不许返回 null
            return Objects.requireNonNull(filter.filter(request, once), () -> filter.name() + " 返回了 null");
        };
    }
}

// 规则 5：字段只放全局共享、并发安全的东西
record AuthFilter(String name) implements OrderFilter {
    public Reply filter(OrderRequest request, OrderHandler next) {
        // 规则 1：拦下时写清状态码和原因
        if (request.userId() == null || request.userId().isBlank()) return new Reply(401, "未登录");
        return next.handle(request);
    }
}

record LimitFilter(String name, Semaphore permits) implements OrderFilter {
    public Reply filter(OrderRequest request, OrderHandler next) {
        if (!permits.tryAcquire()) return new Reply(429, "下单太多，稍后再试");
        // 规则 6：拿到的名额一定归还
        try { return next.handle(request); }
        finally { permits.release(); }
    }
}

record AuditFilter(String name, Consumer<String> log) implements OrderFilter {
    public Reply filter(OrderRequest request, OrderHandler next) {
        String outcome = "异常";
        try {
            Reply reply = next.handle(request);
            outcome = String.valueOf(reply.status());
            return reply;
        } finally {
            // 规则 6：审计失败只记下来
            try { log.accept(request.orderId() + " " + outcome); }
            catch (RuntimeException e) { System.err.println("审计没写上 " + request.orderId() + ": " + e); }
        }
    }
}

final class OrderApi {
    private final OrderHandler handler;

    OrderApi(OrderHandler createOrder, Consumer<String> auditLog) {
        // 规则 3：顺序只写在这里，先写的在外层
        this.handler = OrderChain.build(List.of(
                new LimitFilter("limit", new Semaphore(100)),
                new AuthFilter("auth"),
                new AuditFilter("audit", auditLog)), createOrder);
    }

    Reply post(String orderId, String userId) {
        return handler.handle(new OrderRequest(orderId, userId));
    }
}
```

### 边界情况

- 空输入或 null：`orderId` 为 null 在建请求时抛错；`userId` 为空答 401；层返回 null 抛错并带层名。
- 重复或重入：同一层第二次调下一步抛错；此时第一次已经执行过（订单可能已建）。层不调下一步又返回成功状态码，骨架查不出。同一订单号提交两次，骨架没有处理，业务里要在 `createOrder` 里按订单号做幂等。
- 并发：链建好后不变，所有请求共用；守卫每次请求新建；限流用 `Semaphore`。
- 失败或超时：异常原样穿出各层，`finally` 照常执行。下游超时、结果不明，骨架没有处理，业务里要在 `createOrder` 里给下游设超时并记「待确认」。
- 数量上限：层数上限 8，同时处理上限 100，都是示例值。
- 长时间运行：名额在 `finally` 归还，不泄漏；某层卡住会一直占名额，超时要放在最里层。

### 和规格卡不一样的地方

- 规格卡要求不拦的方法由转发基类代做。这里接口只有一个操作，每层自己调 `next`，没有基类。听本页的：单操作接口用不上基类；接口有多个方法时听规格卡，见 [同接口装饰](S41-delegating-decorator.md)。
- 规格卡有下层能力上报、按相反顺序拆除。这里的层不持有要关闭的资源，骨架没写。层持有资源时听规格卡。
- Spring 的链不拦「调两次」，也不显式判返回值（返回 null 只会在链接着调 `checkpoint` 时空指针）。听本页的（也符合规格卡「往里传」要可控的要求）：骨架加了守卫。
- 规格卡要求不往下传的层在登记时声明次数（R10）。限流层、鉴权层会直接答复，骨架只拦调两次，没有这项声明。听规格卡：装配时一起登记。
