# 任何一个说排除就排除（BeanRegistrationExcludeFilter）

[← 返回](README.md) · [规格卡](../../../shapes/S22-hook-verdict-stack.md) · 实例 `Z02-27`，贴合

## 什么时候照它写

对每一个对象问一圈「要不要跳过」，各模块各管自己那部分，只要一个说跳过就跳过。没有前后处理，只要结论。
例子：批量结算前，黑名单模块、冻结模块、对账异常模块各自判断这笔订单要不要剔除。
别什么时候用：需要收尾（见 [带收尾的否决](S22-handler-interceptor.md)）；要改对象或自己调下一步。

分界：层自己调下一步归 S41；层只给结论、由框架决定往下走不走归 S22。

## 框架固定的流程

先过框架内置的隐含规则，再挨个问过滤器：

<!-- src: spring-beans/src/main/java/org/springframework/beans/factory/aot/BeanDefinitionMethodGeneratorFactory.java:105-120 -->
```java
	private boolean isExcluded(RegisteredBean registeredBean) {
		if (isImplicitlyExcluded(registeredBean)) {
			return true;
		}
		for (BeanRegistrationExcludeFilter excludeFilter : this.excludeFilters) {
			if (excludeFilter.isExcludedFromAotProcessing(registeredBean)) {
				logger.trace(LogMessage.format(
						"Excluding registered bean '%s' from bean factory %s due to %s",
						registeredBean.getBeanName(),
						ObjectUtils.identityToString(registeredBean.getBeanFactory()),
						excludeFilter.getClass().getName()));
				return true;
			}
		}
		return false;
	}
```

读法：

- 第一个返回 `true` 就结束，后面的过滤器不再被问。
- 全部返回 `false`，或者一个过滤器都没有：不排除。
- 没有 `try`。过滤器抛错，这次 AOT 处理直接失败，不会当成「不排除」。
- 过滤器之间看不到彼此的结论，只能让结果更严，不能把别人排除掉的拉回来。

## 实现者写什么

接口一个方法：

<!-- src: spring-beans/src/main/java/org/springframework/beans/factory/aot/BeanRegistrationExcludeFilter.java:18-29 -->
```java
@FunctionalInterface
public interface BeanRegistrationExcludeFilter {

	/**
	 * Return if the registered bean should be excluded from AOT processing and
	 * registration.
	 * @param registeredBean the registered bean
	 * @return if the registered bean should be excluded
	 */
	boolean isExcludedFromAotProcessing(RegisteredBean registeredBean);

}
```

框架主代码里没有自带实现。下面是框架测试里的实现（它同时实现了处理器接口和 `Ordered`）：

<!-- src: spring-beans/src/test/java/org/springframework/beans/factory/aot/BeanDefinitionMethodGeneratorFactoryTests.java:209-213 -->
```java
		@Override
		public boolean isExcludedFromAotProcessing(RegisteredBean registeredBean) {
			this.registeredBean = registeredBean;
			return this.excluded;
		}
```

## 写错了谁来拦

有一条启动时检查：以 Bean 方式提供的过滤器，必须同时实现某个 AOT 处理器接口，否则构造时抛错。

<!-- src: spring-beans/src/main/java/org/springframework/beans/factory/aot/BeanDefinitionMethodGeneratorFactory.java:57-66 -->
```java
		this.aotProcessors = loader.load(BeanRegistrationAotProcessor.class);
		this.excludeFilters = loader.load(BeanRegistrationExcludeFilter.class);
		for (BeanRegistrationExcludeFilter excludeFilter : this.excludeFilters) {
			if (this.excludeFilters.getSource(excludeFilter) == Source.BEAN_FACTORY) {
				Assert.state(excludeFilter instanceof BeanRegistrationAotProcessor ||
						excludeFilter instanceof BeanFactoryInitializationAotProcessor,
						() -> "BeanRegistrationExcludeFilter bean of type %s must also implement an AOT processor interface"
								.formatted(excludeFilter.getClass().getName()));
			}
		}
```

其余没人拦：判断条件写得太宽，一批 Bean 静默不生成代码，只在 trace 日志里留名字。过滤器里做副作用（计数、写库）会不准，因为后面的不一定被问到。

## 照着写

1. 过滤器返回布尔值，不改传入对象，不做副作用。
2. 合并规则写在框架里：任一 `true` 即排除。过滤器里不去读别家的结论。
3. 过滤器抛错让整批失败，或者按「排除」处理。绝不能当作放行。
4. 被排除时记下是哪一个过滤器说的，级别至少 info。Spring 这里只记 trace。
5. 空清单的含义要写明并测试。业务上若「没有任何检查就结算」不可接受，启动时报错。
6. 需要「查出所有原因」时改成全部问完再汇总，不要短路。

示意，已编译，未运行（Java）：

<!-- stub: record Order(String id) {} interface Log { void info(String f, Object... a); } static Log log; -->

```text
interface SettlementExcluder {
    boolean excludes(Order order);
    String reason();
}

final class Settlement {
    private final List<SettlementExcluder> excluders;

    Settlement(List<SettlementExcluder> excluders) {
        if (excluders.isEmpty()) throw new IllegalStateException("没有任何排除检查");
        this.excluders = List.copyOf(excluders);
    }

    Optional<String> excludedBy(Order order) {
        for (SettlementExcluder e : excluders) {
            if (e.excludes(order)) {
                log.info("订单 {} 被排除：{}", order, e.reason());
                return Optional.of(e.reason());
            }
        }
        return Optional.empty();
    }

    List<Order> settleable(List<Order> batch) {
        return batch.stream().filter(o -> excludedBy(o).isEmpty()).toList();
    }
}
```

和规格卡不一样的地方：

- 裁决是布尔值，不是具名枚举，也没有「接管」类裁决。
- 过滤器问的顺序按 `Ordered` 排，但只影响谁先说「排除」，不影响结果。
- 清单前面还有一层框架写死的规则。规则本身改不了，但它读的开关（bean 定义上的属性、处理器的 `isBeanExcludedFromAotProcessing`）别的模块能设。
