# 向容器按类型要一遍，排好序串成链（WebHttpHandlerBuilder）

[← 返回](README.md) · [规格卡](../../../shapes/S32-self-registration.md) · 实例 `Z23-09`，贴合 · [直接看「照着写」](#照着写)

## 什么时候照它写

部件本来就是容器里的对象。想做到「声明一个就自动进链」，先后由排序值定。
业务例子：下单请求要过黑名单、限流、风控几道过滤器。各团队各写一个类，装配器按类型全部收来。
别什么时候用：步骤只有三四个、顺序本身就是业务规则时，在一处手写清单更清楚。

## 框架固定的流程

「可以有多个」的部件按类型收集，并排序。

<!-- src: spring-web/src/main/java/org/springframework/web/server/adapter/WebHttpHandlerBuilder.java:168-182 -->
```java
List<WebFilter> webFilters = context
		.getBeanProvider(WebFilter.class)
		.orderedStream()
		.toList();
builder.filters(filters -> filters.addAll(webFilters));

List<WebExceptionHandler> exceptionHandlers = context
		.getBeanProvider(WebExceptionHandler.class)
		.orderedStream()
		.toList();
builder.exceptionHandlers(handlers -> handlers.addAll(exceptionHandlers));

context.getBeanProvider(HttpHandlerDecoratorFactory.class)
		.orderedStream()
		.forEach(builder::httpHandlerDecorator);
```

可选的「只能有一个」部件，多数按固定名字取。没有就静默用默认值。

<!-- src: spring-web/src/main/java/org/springframework/web/server/adapter/WebHttpHandlerBuilder.java:195-201 -->
```java
try {
	builder.codecConfigurer(
			context.getBean(SERVER_CODEC_CONFIGURER_BEAN_NAME, ServerCodecConfigurer.class));
}
catch (NoSuchBeanDefinitionException ex) {
	// Fall back on default
}
```

套层次序写死：过滤器在里，异常处理包在外面，所以它能接住过滤器抛的错。

<!-- src: spring-web/src/main/java/org/springframework/web/server/adapter/WebHttpHandlerBuilder.java:416-420 -->
```java
public HttpHandler build() {
	WebHandler decorated = new FilteringWebHandler(this.webHandler, this.filters);
	decorated = new ExceptionHandlingWebHandler(decorated, this.exceptionHandlers);

	HttpWebHandlerAdapter adapted = new HttpWebHandlerAdapter(decorated);
```

排序规则：先分 `PriorityOrdered` 和其它，再比数值；没写顺序的算最低优先级。

<!-- src: spring-core/src/main/java/org/springframework/core/OrderComparator.java:66-79 -->
```java
private int doCompare(@Nullable Object o1, @Nullable Object o2, @Nullable OrderSourceProvider sourceProvider) {
	boolean p1 = (o1 instanceof PriorityOrdered);
	boolean p2 = (o2 instanceof PriorityOrdered);
	if (p1 && !p2) {
		return -1;
	}
	else if (p2 && !p1) {
		return 1;
	}

	int i1 = getOrder(o1, sourceProvider);
	int i2 = getOrder(o2, sourceProvider);
	return Integer.compare(i1, i2);
}
```

## 实现者写什么

声明一个对应类型的 Bean 即可。必需的那一个还要叫固定名字 `webHandler`。框架自带的配置就是这样写的。

<!-- src: spring-webflux/src/main/java/org/springframework/web/reactive/config/WebFluxConfigurationSupport.java:114-123 -->
```java
@Bean
public DispatcherHandler webHandler() {
	return new DispatcherHandler();
}

@Bean
@Order(0)
public WebExceptionHandler responseStatusExceptionHandler() {
	return new WebFluxResponseStatusExceptionHandler();
}
```

## 写错了谁来拦

缺 `webHandler`，启动时抛错（第 165-166 行）：

<!-- src: spring-web/src/main/java/org/springframework/web/server/adapter/WebHttpHandlerBuilder.java:165-166 -->
```java
WebHttpHandlerBuilder builder = new WebHttpHandlerBuilder(
		context.getBean(WEB_HANDLER_BEAN_NAME, WebHandler.class), context);
```

拦不住的几种：

- 可选部件的 Bean 名字拼错：按名字取不到，走默认值，不报错。
- `ObservationRegistry` 有多个又分不出主次时，`ifUnique` 什么都不做（第 184 行），静默不接。
- 过滤器没写顺序：排到最低一级。同级之间保持取到 Bean 名的次序，通常是登记次序，不要依赖它。
- 过滤器一个都没有也能启动。少装了一道风控，框架不会发现。

## 照着写

### 规则

1. 链上的每一环都显式给顺序值，常量集中定义在一处。检查：实现类里没有裸数字。
2. 名字和顺序值都不能重复，重复就启动失败。检查：两环给同一个值，装配抛错。
3. 必须存在的环节按清单核对，缺了启动失败。检查：从容器里拿掉风控，装配抛错。
4. 可选部件用了默认实现时打一条日志。检查：不提供审计实现时日志里有「用默认审计」。
5. 装配结束打印最终链的顺序，并写测试断言它。检查：启动日志里有整条链。
6. 异常兜底由装配器固定套在链外面，不做成链上可排序的一环。检查：任一环抛错都得到拒绝结果。
7. 链装配完不可改。检查：链用不可变列表保存。

### 骨架

示意，已编译，未运行（Java 21）。

<!-- skel -->
```java
import java.util.*;
import java.util.concurrent.*;

record Order(String id, String userId, long cents) {}
record Result(boolean accepted, String reason) {}

interface OrderCheck {
    String name();
    int order();
    Optional<String> reject(Order o);                 // 空表示放行
}
interface AuditSink { void record(String line); }     // 可选部件

final class Orders {                                  // 规则 1：顺序值只在这里定
    static final int BLACKLIST = 100, RATE = 200, RISK = 300;
}

final class BlacklistCheck implements OrderCheck {
    private final Set<String> banned;
    BlacklistCheck(Set<String> banned) { this.banned = Set.copyOf(banned); }
    public String name() { return "blacklist"; }
    public int order() { return Orders.BLACKLIST; }
    public Optional<String> reject(Order o) {
        return banned.contains(o.userId()) ? Optional.of("BANNED") : Optional.empty();
    }
}
final class RateCheck implements OrderCheck {
    private final Map<String, Integer> count = new ConcurrentHashMap<>();
    public String name() { return "rate"; }
    public int order() { return Orders.RATE; }
    public Optional<String> reject(Order o) {         // 示意：没有按时间窗清零
        return count.merge(o.userId(), 1, Integer::sum) > 100 ? Optional.of("TOO_MANY") : Optional.empty();
    }
}
final class RiskCheck implements OrderCheck {
    public String name() { return "risk"; }
    public int order() { return Orders.RISK; }
    public Optional<String> reject(Order o) {
        return o.cents() > 1_000_000 ? Optional.of("NEED_REVIEW") : Optional.empty();
    }
}

/** 代替依赖注入容器；有 Spring 时直接注入 List<OrderCheck>。 */
record Container(List<Object> beans) {
    <T> List<T> ofType(Class<T> type) {
        return beans.stream().filter(type::isInstance).map(type::cast).toList();
    }
}

final class OrderPipeline {
    private final List<OrderCheck> checks;
    private final AuditSink audit;
    private OrderPipeline(List<OrderCheck> checks, AuditSink audit) { this.checks = checks; this.audit = audit; }

    static OrderPipeline assemble(Container c, Set<String> mustHave) {
        List<OrderCheck> sorted = c.ofType(OrderCheck.class).stream()
                .sorted(Comparator.comparingInt(OrderCheck::order))
                .toList();                            // 规则 7：不可变
        Set<String> names = new HashSet<>();
        Set<Integer> values = new HashSet<>();
        for (OrderCheck check : sorted) {
            // 规则 2：重名、重值都启动失败
            if (!names.add(check.name()) || !values.add(check.order()))
                throw new IllegalStateException("检查重名或顺序值重复: " + check.name());
        }
        Set<String> missing = new HashSet<>(mustHave);
        missing.removeAll(names);
        // 规则 3：缺必需环节启动失败
        if (!missing.isEmpty()) throw new IllegalStateException("缺少必需检查: " + missing);
        List<AuditSink> sinks = c.ofType(AuditSink.class);
        if (sinks.size() > 1) throw new IllegalStateException("审计实现不唯一");
        if (sinks.isEmpty()) System.out.println("用默认审计：打到标准输出");   // 规则 4
        AuditSink sink = sinks.isEmpty() ? System.out::println : sinks.get(0);
        // 规则 5：打印最终链
        System.out.println("检查链: " + sorted.stream().map(OrderCheck::name).toList());
        return new OrderPipeline(sorted, sink);
    }

    Result check(Order o) {
        Objects.requireNonNull(o, "order");
        try {                                         // 规则 6：兜底固定套在链外
            for (OrderCheck check : checks) {
                Optional<String> why = check.reject(o);
                if (why.isPresent()) return new Result(false, why.get());
            }
            return new Result(true, "OK");
        } catch (RuntimeException e) {
            audit.record("订单 " + o.id() + " 检查出错: " + e);
            return new Result(false, "SYSTEM_ERROR"); // 出错按拒绝处理
        }
    }
}

final class OrderService {                            // 调用方
    private final OrderPipeline pipeline;
    private final Map<String, Order> saved = new ConcurrentHashMap<>();
    OrderService(OrderPipeline pipeline) { this.pipeline = pipeline; }

    Result submit(Order o) {
        if (saved.containsKey(o.id())) return new Result(true, "ALREADY_ACCEPTED");
        Result r = pipeline.check(o);                 // 检查放在落库之前
        if (r.accepted()) saved.putIfAbsent(o.id(), o);
        return r;
    }
}

final class App {
    static OrderService boot() {
        Container c = new Container(List.of(
                new RiskCheck(), new BlacklistCheck(Set.of("u-bad")), new RateCheck()));
        return new OrderService(OrderPipeline.assemble(c, Set.of("blacklist", "rate", "risk")));
    }
}
```

### 边界情况

- 空输入或 null：订单为 null 抛 `NullPointerException`。一个检查都没收到时，必需清单非空就启动失败。
- 重复提交：已接受的订单号直接返回。两个线程同时提交同一单，检查可能跑两遍，落库只有一份；有计数副作用的检查（限流）会多算一次。
- 并发：链不可变。有状态的检查自己保证线程安全。
- 失败或超时：检查抛错按拒绝处理。检查调远端卡住，骨架没有超时，业务里要在那一环自己设。
- 上限与长时间运行：限流计数只增不清，内存随用户数涨。业务里要换成带时间窗的计数。

### 和规格卡不一样的地方

- 规格卡用级别枚举，同级不保证先后。这里用数值顺序值，且不许重复。**这里照本页**：链上各团队各写一环，而先后有业务含义，数值能插队又能查重。环节只有三四个且很少变时，听规格卡，手写顺序清单。
- 规格卡要求记录每个入口的耗时、能按名字屏蔽。骨架没做。**听规格卡**，需要运营开关时在 `assemble` 里加屏蔽名单，必需环节不许被屏蔽。
- 规格卡要求启动时校验清单完整性。骨架照做了。框架本身对缺可选部件是静默的，**听规格卡**。
