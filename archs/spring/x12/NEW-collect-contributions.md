# 各家各出一份，框架收齐合并（ModelInitializer）

[← 返回](README.md) · [构形说明](../../../shapes/X12-hooks.md) · 实例 `Z26-23`，贴合 · [直接看「照着写」](#照着写)

现有变体都不合适，差在这里：S20 不看回调的返回值，这里要的就是返回值。S22 收的是放行或拒绝，这里收的是数据。S41 是一层包一层，这里各家按返回值出数据、互不传值，框架收齐后一起用。

## 什么时候照它写

一个结果由好几个模块各出一部分，框架收齐、按名合并、再一次性使用。
例子：订单确认页的数据，优惠模块出优惠、物流模块出运费、账户模块出余额。
别什么时候用：后一个要看到前一个的结果（用 [接力改写](NEW-relay-rewrite.md)）；各家要长期挂着、合成一个生效值（用 X13 的约束聚合）。

## 框架固定的流程

先找出所有 `@ModelAttribute` 方法。全局通知类的排在前面，控制器自己的在后：

<!-- src: spring-webflux/src/main/java/org/springframework/web/reactive/result/method/annotation/ControllerMethodResolver.java:367-383 -->
```java
		// Global methods first
		this.modelAttributeAdviceCache.forEach((adviceBean, methods) -> {
			if (adviceBean.isApplicableToBeanType(handlerType)) {
				Object bean = adviceBean.resolveBean();
				methods.forEach(method -> result.add(createAttributeMethod(bean, method)));
			}
		});

		this.modelAttributeMethodCache
				.computeIfAbsent(handlerType,
						key -> MethodIntrospector.selectMethods(key, MODEL_ATTRIBUTE_METHODS))
				.forEach(method -> {
					Object bean = handlerMethod.getBean();
					result.add(createAttributeMethod(bean, method));
				});

		return result;
```

全部调用，各方法的调用结果都拿到后，再按清单顺序逐个收进模型（返回 `Mono` 的方法，这一步放进模型的是 `Mono` 本身，不等它出值）：

<!-- src: spring-webflux/src/main/java/org/springframework/web/reactive/result/method/annotation/ModelInitializer.java:97-106 -->
```java
		List<Mono<HandlerResult>> resultList = new ArrayList<>();
		modelMethods.forEach(invocable -> resultList.add(invocable.invoke(exchange, bindingContext)));

		return Mono
				.zip(resultList, objectArray ->
						Arrays.stream(objectArray)
								.map(object -> handleResult(((HandlerResult) object), bindingContext))
								.toList())
				.flatMap(Mono::when);
	}
```

合并规则：null 跳过，同名先到者留下。

<!-- src: spring-webflux/src/main/java/org/springframework/web/reactive/result/method/annotation/ModelInitializer.java:108-121 -->
```java
	private Mono<Void> handleResult(HandlerResult handlerResult, BindingContext bindingContext) {
		Object value = handlerResult.getReturnValue();
		if (value != null) {
			ResolvableType type = handlerResult.getReturnType();
			MethodParameter typeSource = handlerResult.getReturnTypeSource();
			ReactiveAdapter adapter = this.adapterRegistry.getAdapter(type.resolve(), value);
			if (adapter != null && isAsyncVoidType(type, typeSource, adapter)) {
				return Mono.from(adapter.toPublisher(value));
			}
			String name = getAttributeName(typeSource);
			bindingContext.getModel().asMap().putIfAbsent(name, value);
		}
		return Mono.empty();
	}
```

## 实现者写什么

写一个带 `@ModelAttribute` 的方法，返回值就是这一家出的那份；名字取注解值，没写就按返回类型推。放在 `@ControllerAdvice` 里对多个控制器生效。

同一流程的另一种用法是 AOT 构建期（实例 `Z02-25`、`Z02-26`）：先问所有处理器要贡献，null 跳过，收齐后再按顺序应用。

## 写错了谁来拦

- 处理方法要的会话属性在会话里没有：抛错。
- 两家用了同一个名字：后到的静默丢弃。已经从会话并进来的同名属性也会盖过方法的返回值。
- 返回 null：静默跳过，看不出是没数据还是写错了。
- 方法也能接一个 `Model` 参数直接往里写：这条路不走上面的合并规则，`addAttribute` 同名是后写盖前写，还能看到别家已写的（推断自各方法拿的是同一个模型）。
- 返回类型推出来的默认名撞车：同样静默丢弃（推断自 `putIfAbsent`）。

## 照着写

### 规则

1. 每家只返回自己那份，看不到别家的结果。检查：回调的入参是只读 record，没有累加器。
2. 同名键报错并点出两家。检查：两家都出 `shippingFee`，请求失败。
3. 没数据返回空表，返回 null 报错。检查：返回 null 时异常里有名字。
4. 按清单顺序合并，清单在启动时查重名、查空。检查：倒换清单，各家字段的先后跟着换。
5. 全部收齐、合并成功后才使用；任一家失败就整体失败。检查：第二家抛错时不渲染。
6. 收集阶段只读，不写库、不扣款。检查：回调拿到的依赖只有查询接口。

### 骨架

示意，已编译，未运行（Java 21）。顺序收集。

<!-- skel -->
```java
import java.util.*;
import java.util.function.Function;

// 规则 1：入参只读，看不到别家的结果
record OrderContext(String orderId, String userId, long cents) {
    OrderContext {
        Objects.requireNonNull(orderId, "orderId");
        Objects.requireNonNull(userId, "userId");
    }
}

interface PageContributor {
    String name();
    Map<String, Object> contribute(OrderContext context);
}

// 规则 6：依赖只给查询函数
record CouponContributor(String name, Function<String, List<String>> findCoupons) implements PageContributor {
    public Map<String, Object> contribute(OrderContext context) {
        List<String> coupons = findCoupons.apply(context.userId());
        // 规则 3：没数据返回空表
        return coupons.isEmpty() ? Map.of() : Map.of("coupons", coupons);
    }
}

record ShippingContributor(String name) implements PageContributor {
    public Map<String, Object> contribute(OrderContext context) {
        return Map.of("shippingFee", context.cents() >= 9900 ? 0L : 800L);
    }
}

final class ContributionCollector {
    private final List<PageContributor> contributors;

    ContributionCollector(List<PageContributor> list) {
        // 规则 4：启动时查空、查重名
        contributors = List.copyOf(list);
        if (contributors.isEmpty()
                || contributors.stream().map(PageContributor::name).distinct().count() != contributors.size())
            throw new IllegalStateException("清单为空或重名");
    }

    Map<String, Object> collect(OrderContext context) {
        Map<String, Object> merged = new LinkedHashMap<>();
        Map<String, String> owners = new HashMap<>();
        // 规则 4：按清单顺序
        for (PageContributor contributor : contributors) {
            Map<String, Object> part;
            // 规则 5：任一家失败整体失败，带上名字
            try {
                part = contributor.contribute(context);
            } catch (RuntimeException e) {
                throw new IllegalStateException(contributor.name() + " 取数失败", e);
            }
            // 规则 3：null 报错
            if (part == null) throw new IllegalStateException(contributor.name() + " 返回了 null");
            part.forEach((key, value) -> {
                // 规则 2：同名报错
                String first = owners.putIfAbsent(key, contributor.name());
                if (first != null)
                    throw new IllegalStateException(key + " 由 " + first + " 和 " + contributor.name() + " 重复给出");
                merged.put(key, Objects.requireNonNull(value, key));
            });
        }
        return Collections.unmodifiableMap(merged);
    }
}

interface PageRenderer { String render(Map<String, Object> model); }

final class OrderConfirmPage {
    private final ContributionCollector collector;
    private final PageRenderer renderer;

    OrderConfirmPage(Function<String, List<String>> findCoupons, PageRenderer renderer) {
        this.collector = new ContributionCollector(List.of(
                new CouponContributor("coupon", findCoupons),
                new ShippingContributor("shipping")));
        this.renderer = renderer;
    }

    String show(String orderId, String userId, long cents) {
        // 规则 5：全部收齐才使用
        Map<String, Object> model = collector.collect(new OrderContext(orderId, userId, cents));
        return renderer.render(model);
    }
}
```

### 边界情况

- 空输入或 null：订单号、用户号、某个值为 null 抛错；空清单启动失败。
- 重复或重入：同名键、重名回调都报错。重复请求无副作用。
- 字段顺序：各家之间按清单；一家给多个字段时，家内顺序看它给的是什么 `Map`（`Map.of` 不保证）。
- 并发：清单不可变，合并用的表每次新建。要并发收集时，并发只做取数，合并仍按清单顺序做；骨架没有处理。
- 失败或超时：任一家抛错整页失败。超时骨架没有处理，业务里要给每个查询设超时。有的数据缺了也能展示的，让那一家自己接住异常返回空表。
- 数量上限：不涉及，清单由代码写定。
- 长时间运行：不涉及，一次请求内结束。

### 和构形页不一样的地方

- 构形页的回调要么不看返回值，要么返回裁决。这里返回的是数据。听本页。
- Spring 同名时先到者静默胜出。听本页规则 2；确实要覆盖，在合并处写明谁盖谁。
- Spring 用 `Mono.zip` 汇合各方法的调用，但普通同步方法实际是挨个执行的（推断）。骨架也是顺序调。耗时高时业务里自己并发取数，合并规则不变。
