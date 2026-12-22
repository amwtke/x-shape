# 向容器按类型要一遍，排好序串成链（WebHttpHandlerBuilder）

[← 返回](README.md) · [规格卡](../../../shapes/S32-self-registration.md) · 实例 `Z23-09`，贴合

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

规则：

1. 链上的每一环都显式给顺序值，并在一处定义这些常量。
2. 必须存在的环节，装配时按清单核对一遍，缺了启动失败。
3. 可选部件取默认值时打一条日志，写明用的是默认。
4. 装配结束后把最终链的顺序打印出来，或写测试断言它。
5. 外层包装（统一异常处理）由装配器固定套，不做成链上可排序的一环。

示意，已编译，未运行（Java）：

```text
interface OrderCheck {
    String name();  int order();
    void check(Order o);               // 不通过就抛异常
}
record Order(String id, long cents) {}
final class Orders { static final int BLACKLIST = 100, RATE = 200, RISK = 300; }  // 顺序值只在这里定

final class OrderPipeline {
    private final List<OrderCheck> checks;

    OrderPipeline(Collection<OrderCheck> found, Set<String> mustHave) {
        checks = found.stream()
                .sorted(Comparator.comparingInt(OrderCheck::order)
                        .thenComparing(OrderCheck::name))
                .toList();
        Set<String> missing = new HashSet<>(mustHave);
        checks.forEach(c -> missing.remove(c.name()));
        if (!missing.isEmpty())
            throw new IllegalStateException("缺少必需检查: " + missing);
        System.out.println("检查链: " + checks.stream().map(OrderCheck::name).toList());
    }
    String submit(Order o) {
        try {                          // 固定套在外层
            for (OrderCheck c : checks) c.check(o);
            return "ACCEPTED";
        } catch (RuntimeException e) {
            System.err.println("订单 " + o.id() + " 检查抛错: " + e);   // 原因别丢
            return "REJECTED: " + e.getMessage();
        }
    }
}
```

和规格卡不一样的地方：

- 没有编译期或链接期的收集，清单是启动时向容器要的。
- 次序是数值排序加固定套层，不是分级。
- 有些位置是单例且按名字取，不是清单。
