# 用类型声明「可在同步场合用」（`SyncHandlerMethodArgumentResolver`）

[← 返回](README.md) · [规格卡](../../../shapes/S31-context-contract.md) · 实例 [`Z26-18`](cases/Z26-18.md)，贴合 · [直接看「照着写」](#照着写)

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

### 规则

1. 当场能返回的校验器，一律实现 `SyncValidator`。检查：不发远程调用的实现没有只实现 `Validator` 的。
2. 只能同步的场合，清单的类型写子接口。检查：提交前那一步的字段类型是 `List<SyncValidator>`。
3. 提交前必须跑的校验要按名字点名，没到齐就启动失败。检查：点名一个只能异步的，装配抛异常。
4. 被过滤掉的校验器逐个记日志。检查：启动日志能看到它的名字。
5. 同步段里不许发远程调用。检查：在同步实现里调远程客户端，测试抛错。
6. 同步段拿到的结果必须已经完成且非空，否则抛错。检查：返回未完成或 `null` 时不会当作通过。
7. 同步实现不许覆盖 `validate`。检查：覆盖了它的实现装配时被拒。

### 骨架

示意，已编译，未运行（Java 21）。

<!-- skel -->
```java
import java.util.*;
import java.util.concurrent.*;

record Order(String id, long cents) {}
record Verdict(boolean pass, String reason) {
    static Verdict ok() { return new Verdict(true, ""); }
}
interface Validator {
    String name();
    CompletionStage<Verdict> validate(Order order);
}
// 规则 1：当场返回的实现走这个子接口
interface SyncValidator extends Validator {
    Verdict validateNow(Order order);
    default CompletionStage<Verdict> validate(Order order) {
        return CompletableFuture.completedFuture(validateNow(order));
    }
}
final class SyncSection {
    static final ThreadLocal<Boolean> ON = ThreadLocal.withInitial(() -> false);
    // 规则 5：远程客户端每个方法开头调它
    static void forbidRemote(String what) {
        if (ON.get()) throw new IllegalStateException("同步段里不许远程调用：" + what);
    }
}
final class RiskClient {
    CompletionStage<Verdict> query(Order order) {
        SyncSection.forbidRemote("风控");
        return CompletableFuture.supplyAsync(Verdict::ok);
    }
}
final class AmountValidator implements SyncValidator {
    public String name() { return "amount"; }
    public Verdict validateNow(Order o) {
        return o.cents() > 0 ? Verdict.ok() : new Verdict(false, "金额必须为正");
    }
}
final class RiskValidator implements Validator {
    private final RiskClient client = new RiskClient();
    public String name() { return "risk"; }
    public CompletionStage<Verdict> validate(Order o) { return client.query(o); }
}
final class Validators {
    private final List<Validator> all;
    // 规则 2：受限场合的清单只收子接口
    private final List<SyncValidator> atCommit = new ArrayList<>();
    Validators(List<Validator> all, Set<String> requiredAtCommit) {
        this.all = List.copyOf(all);
        Set<String> names = new HashSet<>();
        for (Validator v : this.all) {
            if (!names.add(v.name())) throw new IllegalStateException("重名：" + v.name());
            if (v instanceof SyncValidator s) {
                checkNotOverridden(s);
                atCommit.add(s);
            } else {
                // 规则 4：过滤掉的要留记录
                System.out.println("提交前不会执行：" + v.name());
            }
        }
        Set<String> missing = new HashSet<>(requiredAtCommit);
        atCommit.forEach(v -> missing.remove(v.name()));
        // 规则 3：点名的没到齐就启动失败，不补兜底实现
        if (!missing.isEmpty()) throw new IllegalStateException("提交前缺校验器：" + missing);
    }
    // 规则 7：不许改掉“包装同步结果”这一步
    private static void checkNotOverridden(SyncValidator v) {
        try {
            var m = v.getClass().getMethod("validate", Order.class);
            if (m.getDeclaringClass() != SyncValidator.class)
                throw new IllegalStateException(v.name() + " 覆盖了 validate");
        } catch (NoSuchMethodException e) {
            throw new IllegalStateException(e);
        }
    }
    CompletionStage<Verdict> precheck(Order order) {
        CompletionStage<Verdict> chain = CompletableFuture.completedFuture(Verdict.ok());
        for (Validator v : all)
            chain = chain.thenCompose(prev -> prev.pass() ? v.validate(order)
                    : CompletableFuture.completedFuture(prev));
        return chain;
    }
    Verdict checkBeforeCommit(Order order) {
        SyncSection.ON.set(true);
        try {
            for (SyncValidator v : atCommit) {
                CompletableFuture<Verdict> f = v.validate(order).toCompletableFuture();
                // 规则 6：没当场完成或为空，不能算通过
                if (!f.isDone()) throw new IllegalStateException(v.name() + " 没有当场完成");
                Verdict r = f.join();
                if (r == null) throw new IllegalStateException(v.name() + " 返回 null");
                if (!r.pass()) return r;
            }
            return Verdict.ok();
        } finally {
            SyncSection.ON.remove();
        }
    }
}
final class OrderService {
    private final Validators validators =
            new Validators(List.of(new AmountValidator(), new RiskValidator()), Set.of("amount"));
    CompletionStage<String> place(Order order) {
        Objects.requireNonNull(order, "order");
        return validators.precheck(order).thenApply(pre -> {
            if (!pre.pass()) return "拒绝：" + pre.reason();
            Verdict last = validators.checkBeforeCommit(order);
            return last.pass() ? "已提交 " + order.id() : "拒绝：" + last.reason();
        });
    }
}
```

### 边界情况

- 空输入或 null：`order` 为空直接抛错；校验器返回 `null` 当错误，不当通过。
- 重复或重入：重名装配失败。同一订单重复提交骨架没有处理，业务里要靠订单号唯一约束。
- 并发：清单装配后不再改；同步段标记按线程隔离。
- 换线程：标记不会带过去，同步实现自己另开线程调远程拦不住。`precheck` 之后的 `thenApply` 可能在别的线程跑，租户、事务这类线程变量要显式带过去。
- 失败或超时：异步校验抛错会让整个结果失败。骨架没有给远程调用设超时，业务里要用 `orTimeout`。
- 数量或时间上限：不涉及：校验器个数在装配时固定。
- 长时间运行：同步段标记在 `finally` 里清掉。

### 和规格卡不一样的地方

- 规格卡要求不满足前提时构建失败；本框架是把不合格的实现悄悄滤掉。听规格卡：点名的缺了就启动失败。
- 规格卡要求扩展点里不许出现远程调用，并要能测出来；接口类型只是声明，证明不了。听规格卡：加线程标记检查。
- 声明用接口类型而不是契约表。这里照本页，理由：只有“能不能当场返回”这一个前提时，编译器直接能查。前提超过一个就听规格卡。
