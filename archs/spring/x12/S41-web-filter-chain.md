# 一层包一层，自己决定往不往下传（WebFilter）

[← 返回](README.md) · [规格卡](../../../shapes/S41-wrapper-stack.md) · 实例 `Z23-05`，贴合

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

1. 每一层的每条分支都必须二选一：返回「下一步的结果」，或自己写好答复。检查：每个分支都有测试。
2. 不往下传时写清状态码和原因。
3. 除专门的重试层外，下一步最多调一次。重试单独做一层，并确认里面的动作可重做。
4. 层的顺序只在一处声明，加一个测试固定顺序（鉴权必须在审计和业务之前）。
5. 层里不存请求级的字段，链和层是所有请求共用的。
6. 「前面做的事」要撤销时，挂在完成、失败、取消三条路上（响应式里请求可能被取消）。

示意，已编译，未运行（Java）（同步写法）：

<!-- stub: record Order(String id, String userId) {} record Reply(String body) { static Reply rejected(String why) { return new Reply(why); } } -->
<!-- stub: interface AuditLog { void write(String id); } static AuditLog auditLog; -->
<!-- stub: interface OrderService { Reply create(Order o); } static OrderService orderService; -->

```text
interface OrderHandler { Reply handle(Order o); }
interface OrderLayer { Reply handle(Order o, OrderHandler next); }

static OrderHandler wrap(List<OrderLayer> layers, OrderHandler target) {
    OrderHandler chain = target;
    for (int i = layers.size() - 1; i >= 0; i--) {
        OrderLayer layer = layers.get(i);
        OrderHandler next = chain;
        chain = o -> layer.handle(o, next);
    }
    return chain;
}

OrderLayer auth = (o, next) ->
        o.userId() == null ? Reply.rejected("未登录") : next.handle(o);

OrderLayer audit = (o, next) -> {
    try {
        return next.handle(o);
    } finally {
        try { auditLog.write(o.id()); }             // 审计失败不能盖掉下单结果
        catch (RuntimeException e) { System.err.println("审计没写上 " + o.id() + ": " + e); }
    }
};

OrderHandler handler = wrap(List.of(auth, audit), orderService::create);
```

和规格卡不一样的地方：

- 没拦的调用不能由框架代转：接口只有一个方法，每层都得自己写转发。
- 规格卡里的层数上限、下层能力上报，这里没有。
- 返回的是异步结果，漏接返回值就等于没调。
