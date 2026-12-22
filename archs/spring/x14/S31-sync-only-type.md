# 用类型声明「可在同步场合用」（`SyncHandlerMethodArgumentResolver`）

[← 返回](README.md) · [规格卡](../../../shapes/S31-context-contract.md) · 实例 `Z26-18`，贴合

## 什么时候照它写

同一类插件，有的要等待，有的当场返回；某些场合只能用后者。做一个子接口表示「我当场返回」，该场合的参数类型只收子接口。

例子：订单校验器里，查远程风控的只能用在异步下单；提交事务前的那一步只收 `SyncValidator`。

什么时候别用：所有实现本来都同步；或者「能不能等」要看运行时参数，类型表达不了。

## 框架固定的流程

子接口把异步方法写死为包装同步结果：

<!-- src: spring-webflux/src/main/java/org/springframework/web/reactive/result/method/SyncHandlerMethodArgumentResolver.java:22-34 -->
```java
public interface SyncHandlerMethodArgumentResolver extends HandlerMethodArgumentResolver {

	/**
	 * {@inheritDoc}
	 * <p>By default this simply delegates to {@link #resolveArgumentValue} for
	 * synchronous resolution.
	 */
	@Override
	default Mono<Object> resolveArgument(
			MethodParameter parameter, BindingContext bindingContext, ServerWebExchange exchange) {

		return Mono.justOrEmpty(resolveArgumentValue(parameter, bindingContext, exchange));
	}
```

装配 `@InitBinder` 用的解析器时按类型过滤：

<!-- src: spring-webflux/src/main/java/org/springframework/web/reactive/result/method/annotation/ControllerMethodResolver.java:160-168 -->
```java
private List<SyncHandlerMethodArgumentResolver> initBinderResolvers(
		ArgumentResolverConfigurer customResolvers, ReactiveAdapterRegistry adapterRegistry,
		ConfigurableApplicationContext context) {

	return initResolvers(customResolvers, adapterRegistry, context, false, Collections.emptyList()).stream()
			.filter(SyncHandlerMethodArgumentResolver.class::isInstance)
			.map(SyncHandlerMethodArgumentResolver.class::cast)
			.toList();
}
```

调用后再查一次是否已经完成：

<!-- src: spring-webflux/src/main/java/org/springframework/web/reactive/result/method/SyncInvocableHandlerMethod.java:92-98 -->
```java
CompletableFuture<@Nullable HandlerResult> future =
		this.delegate.invoke(exchange, bindingContext, providedArgs).toFuture();

if (!future.isDone()) {
	throw new IllegalStateException(
			"SyncInvocableHandlerMethod should have completed synchronously.");
}
```

编译器这一层：`setArgumentResolvers` 只收 `List<SyncHandlerMethodArgumentResolver>`。

## 实现者写什么

实现子接口的两个方法。框架自带的一个（节选开头）：

<!-- src: spring-webflux/src/main/java/org/springframework/web/reactive/result/method/annotation/ApiVersionMethodArgumentResolver.java:27-32 -->
```java
public class ApiVersionMethodArgumentResolver implements SyncHandlerMethodArgumentResolver {

	@Override
	public boolean supportsParameter(MethodParameter parameter) {
		return (SemanticApiVersionParser.Version.class == parameter.nestedIfOptional().getNestedParameterType());
	}
```

## 写错了谁来拦

**未实现标记的解析器会被静默滤掉**：上面的 `filter` 不记日志、不报错。自定义解析器在普通请求方法里正常，在 `@InitBinder` 里不起作用。之后这个参数怎么办：

| 参数情况 | 结果 |
|---|---|
| 简单类型（`String`、数字等），没有别的解析器认领 | **被兜底的请求参数解析器接走**：按参数名取查询参数，没有就给 `null`（`boolean` 给 `false`，其他基本类型抛错）。值的来源错了，不报这件事 |
| 别的内置同步解析器认得 | 按内置规则解析 |
| 没人认得 | 请求执行到时抛 `No suitable resolver`，启动时发现不了 |

兜底解析器排在自定义解析器后面，并且是同步的，所以过滤后还在：

<!-- src: spring-webflux/src/main/java/org/springframework/web/reactive/result/method/annotation/ControllerMethodResolver.java:239-248 -->
```java
// Custom...
result.addAll(customResolvers.getCustomResolvers());

// Catch-all...
result.add(new RequestParamMethodArgumentResolver(beanFactory, adapterRegistry, true));
if (supportDataBinding) {
	result.add(new ModelAttributeMethodArgumentResolver(adapterRegistry, true));
}

return result;
```

声称同步、实际没当场完成的，运行时抛 `should have completed synchronously`。用基类 `checkXxxNoReactiveWrapper` 判断的同步解析器，遇到响应式包装会抛 `IllegalStateException`。`RequestAttributeMethodArgumentResolver` 是例外，会把属性值包成响应式类型。

## 照着写

规则：

1. 当场能返回的插件，一律实现同步子接口。
2. 只能同步的入口，参数类型写子接口。
3. 装配时被过滤掉的插件要列出来记日志，或直接启动失败。
4. 过滤之后不要留「按类型猜」的兜底实现。
5. 实现同步子接口的类里不许阻塞等远程结果。类型只表示声明，不证明做到了。

示意，已编译，未运行（Java）：

```text
interface Resolver {
    boolean supports(Class<?> type);
    CompletionStage<Object> resolve(Class<?> type);
}

interface SyncResolver extends Resolver {
    Object resolveNow(Class<?> type);

    default CompletionStage<Object> resolve(Class<?> type) {
        return CompletableFuture.completedFuture(resolveNow(type));
    }
}

final class Resolvers {
    static List<SyncResolver> syncOnly(List<Resolver> all, Consumer<String> log) {
        List<SyncResolver> result = new ArrayList<>();
        for (Resolver r : all) {
            if (r instanceof SyncResolver s) result.add(s);
            else log.accept("同步场合不可用：" + r.getClass().getName());
        }
        return result;
    }
}
```

和规格卡不一样的地方：

- 声明是接口类型，不是注解；编译器直接能查。
- 不满足声明的实现是被剔除，不是报错。
