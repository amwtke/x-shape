# 链上的步骤：前面要先算好，响应没发出才能改（GlobalFilter）

[← 返回](README.md) · [规格卡](../../../shapes/S31-context-contract.md) · 实例 [`R20+2`](cases/R20+2.md)、[`Z14-14`](cases/Z14-14.md)，均部分 · [直接看「照着写」](#照着写)

缺什么：两个前提都没有写成声明。一个靠排序号加取值时断言，一个靠每处手写 `if`。

## 什么时候照它写

一次请求走一串步骤。后面的步骤要用前面算好的东西；返回路上还有步骤想改结果。
业务例子：下单流水线先定出收款渠道，再调渠道扣款；返回时给回执补手续费说明，回执已经发给客户就不能再改。
什么时候别用：前提只是一个对象自己走到哪一步，看[对象状态不对就拒绝](../../spring/x14/S31-state-guard.md)；前提是「必须在事务里」，看[声明事务前提](../../spring/x14/S31-transaction-required.md)。

## 框架固定的流程

路由匹配成功后，把路由放进这次请求的属性里。

<!-- src: spring-cloud-gateway/spring-cloud-gateway-server-webflux/src/main/java/org/springframework/cloud/gateway/handler/RoutePredicateHandlerMapping.java:99-100 -->
```java
exchange.getAttributes().put(GATEWAY_ROUTE_ATTR, r);
return webHandler;
```

地址改写过滤器读路由、写目标地址。它前面没有路由时直接放行，什么都不写。

<!-- src: spring-cloud-gateway/spring-cloud-gateway-server-webflux/src/main/java/org/springframework/cloud/gateway/filter/RouteToRequestUrlFilter.java:63-67 -->
```java
public Mono<Void> filter(ServerWebExchange exchange, GatewayFilterChain chain) {
	Route route = exchange.getAttribute(GATEWAY_ROUTE_ATTR);
	if (route == null) {
		return chain.filter(exchange);
	}
```

转发过滤器用 `getRequiredAttribute` 取目标地址：没有就当场抛异常。

<!-- src: spring-cloud-gateway/spring-cloud-gateway-server-webflux/src/main/java/org/springframework/cloud/gateway/filter/NettyRoutingFilter.java:115-122 -->
```java
public Mono<Void> filter(ServerWebExchange exchange, GatewayFilterChain chain) {
	URI requestUrl = exchange.getRequiredAttribute(GATEWAY_REQUEST_URL_ATTR);

	String scheme = requestUrl.getScheme();
	if (isAlreadyRouted(exchange) || (!"http".equalsIgnoreCase(scheme) && !"https".equalsIgnoreCase(scheme))) {
		return chain.filter(exchange);
	}
	setAlreadyRouted(exchange);
```

先后只靠排序号。全局过滤器和路由过滤器合在一起排序。

<!-- src: spring-cloud-gateway/spring-cloud-gateway-server-webflux/src/main/java/org/springframework/cloud/gateway/handler/FilteringWebHandler.java:119-124 -->
```java
protected List<GatewayFilter> getAllFilters(Route route) {
	List<GatewayFilter> gatewayFilters = route.getFilters();
	List<GatewayFilter> combined = new ArrayList<>(this.globalFilters);
	combined.addAll(gatewayFilters);
	AnnotationAwareOrderComparator.sort(combined);
	return combined;
```

返回路上改响应头的几个过滤器工厂，动手前查响应是否已提交（已经开始发给客户端），已提交就跳过。

<!-- src: spring-cloud-gateway/spring-cloud-gateway-server-webflux/src/main/java/org/springframework/cloud/gateway/filter/factory/SetResponseHeaderGatewayFilterFactory.java:39-47 -->
```java
public Mono<Void> filter(ServerWebExchange exchange, GatewayFilterChain chain) {
	String value = ServerWebExchangeUtils.expand(exchange, config.getValue());
	String name = Objects.requireNonNull(config.name, "name must not be null");
	return chain.filter(exchange).then(Mono.fromRunnable(() -> {
		if (!exchange.getResponse().isCommitted()) {
			exchange.getResponse().getHeaders().set(name, value);
		}
	}));
}
```

改状态码有公共方法，改不成返回 `false` 并记警告。

<!-- src: spring-cloud-gateway/spring-cloud-gateway-server-webflux/src/main/java/org/springframework/cloud/gateway/support/ServerWebExchangeUtils.java:216-222 -->
```java
public static boolean setResponseStatus(ServerWebExchange exchange, HttpStatus httpStatus) {
	boolean response = exchange.getResponse().setStatusCode(httpStatus);
	if (!response && log.isWarnEnabled()) {
		log.warn("Unable to set status code to " + httpStatus + ". Response already committed.");
	}
	return response;
}
```

## 实现者写什么

- 过滤器实现 `getOrder()`，要读目标地址的排在地址改写（顺序 10000）之后。路由上配置的过滤器自己没带顺序时，按书写位置编号 1、2、3…，排在地址改写之前。
- 读前一步的结果用 `getRequiredAttribute`。
- 返回路上的改动写在 `chain.filter(exchange).then(…)` 里，里面先判 `isCommitted()`。

## 写错了谁来拦

- 顺序排错：启动时不报，请求进来才在取值处抛异常。
- 用允许缺省的取法读前一步的结果：拿到 null，错在更后面。
- 全局过滤器不给顺序号：按最低优先级排，和同样没给号的谁先谁后别依赖。
- 返回路上忘了判是否已提交：没有工具拦。判了但已提交时静默跳过，改动丢了没有痕迹。

## 照着写

### 规则

1. 每个步骤声明自己要什么、产出什么，是数据，不靠排序号暗示。检查：读步骤清单就能看出依赖。
2. 启动时按实际顺序核对：每一项要的，前面的步骤已经产出；不满足就启动失败。检查：调换两个步骤，启动失败并点名缺什么。
3. 取前一步的结果只有一个入口，取不到当场抛异常并带上缺的名字；不用默认值顶替。检查：没有「取不到就当空」的代码。
4. 步骤承诺产出的东西，正常返回时一定放了；不适用的请求在进流水线前分开。检查：步骤返回后框架核对产出。
5. 结果发出之后不许改。改动只走一个入口，改不成返回 `false`，调用方记下来。检查：发出后再改，日志里有一条。
6. 改不成时业务上丢不起的内容（如扣款流水号），不放在返回路上补。检查：返回路上的步骤只做展示性补充。
7. 步骤清单装配完就冻结。检查：运行中没有增删步骤的方法。

### 骨架

示意，已编译，未运行（Java 21）。

<!-- skel -->
```java
import java.util.*;

record Slot<T>(String name, Class<T> type) {}

final class Ctx {
    private final Map<Slot<?>, Object> values = new HashMap<>();
    <T> void put(Slot<T> slot, T value) {   // 一个槽只放一次
        if (values.putIfAbsent(slot, Objects.requireNonNull(value, slot.name())) != null) {
            throw new IllegalStateException("重复产出: " + slot.name());
        }
    }
    <T> T require(Slot<T> slot) {   // 规则 3：唯一的读取入口
        Object v = values.get(slot);
        if (v == null) throw new IllegalStateException("前面的步骤没有给出: " + slot.name());
        return slot.type().cast(v);
    }
    boolean has(Slot<?> slot) { return values.containsKey(slot); }
}

interface Step {
    Set<Slot<?>> needs();      // 规则 1
    Set<Slot<?>> gives();      // 规则 1
    void run(Ctx ctx);
}

final class Receipt {
    private final Map<String, String> notes = new LinkedHashMap<>();
    private boolean sent;
    boolean tryAddNote(String key, String value) {   // 规则 5：唯一的改动入口
        if (sent) return false;
        notes.put(key, value);
        return true;
    }
    Map<String, String> send() { sent = true; return Map.copyOf(notes); }
}

record Order(String id, long cents) {}

final class Slots {
    static final Slot<Order> ORDER = new Slot<>("订单", Order.class);
    static final Slot<String> CHANNEL = new Slot<>("收款渠道", String.class);
    static final Slot<String> PAID_REF = new Slot<>("扣款流水号", String.class);
}

final class Pipeline {
    private final List<Step> steps;
    Pipeline(List<Step> steps, Set<Slot<?>> initial) {
        Set<Slot<?>> have = new HashSet<>(initial);
        for (Step s : steps) {                       // 规则 2：装配时按顺序核对
            for (Slot<?> need : s.needs()) {
                if (!have.contains(need)) {
                    throw new IllegalStateException(s.getClass().getName() + " 缺少前置: " + need.name());
                }
            }
            for (Slot<?> g : s.gives()) {            // 两步产出同一项，规则 4 的核对就失效
                if (!have.add(g)) throw new IllegalStateException("重复产出: " + g.name());
            }
        }
        this.steps = List.copyOf(steps);             // 规则 7
    }
    void run(Ctx ctx) {
        for (Step s : steps) {
            s.run(ctx);
            for (Slot<?> g : s.gives()) {            // 规则 4：承诺的要兑现
                if (!ctx.has(g)) throw new IllegalStateException("步骤没有产出: " + g.name());
            }
        }
    }
}

final class PickChannel implements Step {
    public Set<Slot<?>> needs() { return Set.of(Slots.ORDER); }
    public Set<Slot<?>> gives() { return Set.of(Slots.CHANNEL); }
    public void run(Ctx ctx) {
        ctx.put(Slots.CHANNEL, ctx.require(Slots.ORDER).cents() > 100_000 ? "bank" : "wallet");
    }
}

interface Charger { String charge(String channel, Order order); }

final class Charge implements Step {
    private final Charger charger;
    Charge(Charger charger) { this.charger = charger; }
    public Set<Slot<?>> needs() { return Set.of(Slots.ORDER, Slots.CHANNEL); }
    public Set<Slot<?>> gives() { return Set.of(Slots.PAID_REF); }
    public void run(Ctx ctx) {
        ctx.put(Slots.PAID_REF, charger.charge(ctx.require(Slots.CHANNEL), ctx.require(Slots.ORDER)));
    }
}

/** 装配和调用方。 */
final class CheckoutService {
    private final Pipeline pipeline;
    CheckoutService(Charger charger) {
        pipeline = new Pipeline(List.of(new PickChannel(), new Charge(charger)), Set.of(Slots.ORDER));
    }
    Map<String, String> checkout(Order order) {
        Ctx ctx = new Ctx();
        ctx.put(Slots.ORDER, order);
        Receipt receipt = new Receipt();
        pipeline.run(ctx);
        receipt.tryAddNote("ref", ctx.require(Slots.PAID_REF));   // 规则 6：流水号在发出前写好
        Map<String, String> sent = receipt.send();
        if (!receipt.tryAddNote("promo", "下次立减")) {            // 规则 5、6：可丢的补充，丢了要有记录
            System.getLogger("checkout").log(System.Logger.Level.INFO, "回执已发出，补充说明没加上 " + order.id());
        }
        return sent;
    }
}
```

### 边界情况

- 空值：放 null 进上下文直接抛；订单为 null 放不进去。
- 重复：同一个槽放第二次当场抛；两个步骤声明产出同一项，装配时就失败。步骤读了没写进 `needs()` 的槽，装配时查不出，到 `require` 才抛。
- 并发：流水线只读；每次请求一个 `Ctx` 和 `Receipt`，它们不跨线程用。异步返回的场景，「查是否已发」和「改」要在同一把锁里。
- 失败或超时后结果不明：扣款超时要查证，不能当没扣。这里不处理。
- 数量上限：步骤清单装配时固定。
- 长时间运行：不涉及：随请求结束丢弃。

### 和规格卡不一样的地方

- 框架只靠排序号，取值时才发现。业务代码听规格卡：前提写成声明，装配时查（规则 1、2）。
- 框架改响应头时已提交就静默跳过。业务代码照规则 5：改不成要让调用方知道。
