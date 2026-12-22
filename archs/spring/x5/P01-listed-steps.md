# 步骤登记成清单逐个跑（InjectionMetadata）

[← 返回](README.md) · [规格卡](../../../shapes/examples/P01-myluncher.md) · 实例 `Z02-08`，贴合

## 什么时候照它写

**先选写法。** 默认直接写一个方法顺序调用，什么框架都别搭。步骤多、流程重要，都不是搭的理由。只有下表某一行的情况整条对得上，才按那一行搭；一行都对不上就别搭。

| 你的情况 | 写法 | 例子页 |
|---|---|---|
| 步骤会随需求增减，来自多个模块 | 步骤登记成清单逐个跑 | [listed-steps](P01-listed-steps.md) |
| 步骤稳定，少数几步按子类型不同 | 步骤写死，子类覆盖 | [fixed-steps-with-overrides](P01-fixed-steps-with-overrides.md) |
| 步骤稳定，差异由每次调用或装配时给，几种差异要自由组合 | 步骤写死，注入策略或回调 | [fixed-steps-with-callback](P01-fixed-steps-with-callback.md) |

本页是第一种。一件事由若干同类步骤组成，步骤个数和内容会变，但「挨个跑」这段循环不该跟着改。
业务例子：下单后的处理（扣库存、记积分、发通知），由库存、积分、通知几个模块各自登记自己的一步，以后还会加。如果这几步就在一个类里、改代码即可增减，直接顺序调用。
别用：步骤之间有复杂分支，或后一步强依赖前一步的返回值；或做到一半失败要撤销（那是 [S08](../../../shapes/S08-reversible-step-ladder.md)）。

## 框架固定的流程

循环只做一件事：按清单顺序逐个调 `inject`，没有 try。

<!-- src: spring-beans/src/main/java/org/springframework/beans/factory/annotation/InjectionMetadata.java:129-138 -->
```java
public void inject(Object target, @Nullable String beanName, @Nullable PropertyValues pvs) throws Throwable {
	Collection<InjectedElement> checkedElements = this.checkedElements;
	Collection<InjectedElement> elementsToIterate =
			(checkedElements != null ? checkedElements : this.injectedElements);
	if (!elementsToIterate.isEmpty()) {
		for (InjectedElement element : elementsToIterate) {
			element.inject(target, beanName, pvs);
		}
	}
}
```

每个步骤默认先问「该不该做」，再取值、赋值。

<!-- src: spring-beans/src/main/java/org/springframework/beans/factory/annotation/InjectionMetadata.java:250-271 -->
```java
protected void inject(Object target, @Nullable String requestingBeanName, @Nullable PropertyValues pvs)
		throws Throwable {

	if (!shouldInject(pvs)) {
		return;
	}
	if (this.isField) {
		Field field = (Field) this.member;
		ReflectionUtils.makeAccessible(field);
		field.set(target, getResourceToInject(target, requestingBeanName));
	}
	else {
		try {
			Method method = (Method) this.member;
			ReflectionUtils.makeAccessible(method);
			method.invoke(target, getResourceToInject(target, requestingBeanName));
		}
		catch (InvocationTargetException ex) {
			throw ex.getTargetException();
		}
	}
}
```

清单的顺序在收集时就定了：父类在前，同一个类里字段在前、方法在后。

<!-- src: spring-beans/src/main/java/org/springframework/beans/factory/annotation/AutowiredAnnotationBeanPostProcessor.java:589-595 -->
```java
	elements.addAll(0, sortMethodElements(methodElements, targetClass));
	elements.addAll(0, fieldElements);
	targetClass = targetClass.getSuperclass();
}
while (targetClass != null && targetClass != Object.class);

return InjectionMetadata.forElements(elements, clazz);
```

## 实现者写什么

继承 `InjectedElement`，覆盖 `inject` 或 `getResourceToInject`，装进清单。框架自带的字段步骤：

<!-- src: spring-beans/src/main/java/org/springframework/beans/factory/annotation/AutowiredAnnotationBeanPostProcessor.java:721-743 -->
```java
@Override
protected void inject(Object bean, @Nullable String beanName, @Nullable PropertyValues pvs) throws Throwable {
	Field field = (Field) this.member;
	Object value;
	if (this.cached) {
		try {
			value = resolveCachedArgument(beanName, this.cachedFieldValue);
		}
		catch (BeansException ex) {
			// Unexpected target bean mismatch for cached argument -> re-resolve
			this.cached = false;
			logger.debug("Failed to resolve cached argument", ex);
			value = resolveFieldValue(field, bean, beanName);
		}
	}
	else {
		value = resolveFieldValue(field, bean, beanName);
	}
	if (value != null) {
		ReflectionUtils.makeAccessible(field);
		field.set(bean, value);
	}
}
```

注意两处。它整个覆盖了 `inject`，所以默认实现里的 `shouldInject` 它不走。取到 `null` 时不赋值，字段保持原样，没有任何提示。

## 写错了谁来拦

类型对不上时，`checkResourceType` 抛异常。它要步骤自己调，循环不会替你调。框架里的 `@Resource`、JPA 步骤是在构造步骤对象时调的，`@Autowired` 步骤不调它。

<!-- src: spring-beans/src/main/java/org/springframework/beans/factory/annotation/InjectionMetadata.java:216-223 -->
```java
protected final void checkResourceType(Class<?> resourceType) {
	if (this.isField) {
		Class<?> fieldType = ((Field) this.member).getType();
		if (!(resourceType.isAssignableFrom(fieldType) || fieldType.isAssignableFrom(resourceType))) {
			throw new IllegalStateException("Specified field type [" + fieldType +
					"] is incompatible with resource type [" + resourceType.getName() + "]");
		}
	}
```

注入时某一步抛出的异常，外层这样处理：`BeanCreationException` 原样抛，其余包成它。

<!-- src: spring-beans/src/main/java/org/springframework/beans/factory/annotation/AutowiredAnnotationBeanPostProcessor.java:481-489 -->
```java
try {
	metadata.inject(bean, beanName, pvs);
}
catch (BeanCreationException ex) {
	throw ex;
}
catch (Throwable ex) {
	throw new BeanCreationException(beanName, "Injection of autowired dependencies failed", ex);
}
```

框架的坑：

- 一步抛错，后面的步骤全部不执行。前面已经做的不撤销。
- `checkConfigMembers` 之后，别的处理器已经认领过的成员会从本清单里去掉（`InjectionMetadata.java:118-123`），不报错。
- bean 定义（比如 XML）里已显式给了值的属性，对应的方法步骤被静默跳过。

## 照着写

规则：

1. 循环里不写任何具体步骤的名字。能查：加一步时循环文件零改动。
2. 每步带显式的顺序号，重号在装配时报错。不要靠扫描或反射的自然顺序。
3. 每步是幂等的，或清单整体放在一个事务里。能查：第 N 步抛错后重跑，结果一致。
4. 可以失败而不影响别人的步骤，在步骤内部自己 catch 并记录。循环不替你隔离。
5. 跳过一步必须留记录（步骤名和原因）。

示意，已编译，未运行（Java）：

```text
interface Step<C> {
    int order();
    String name();
    default Optional<String> skipReason(C ctx) { return Optional.empty(); }
    void run(C ctx);
}

final class StepList<C> {
    private final List<Step<C>> steps;

    StepList(Collection<Step<C>> all) {
        this.steps = all.stream()
                .sorted(Comparator.comparingInt((Step<C> s) -> s.order())).toList();
        if (all.stream().map(Step::order).distinct().count() != all.size()) {
            throw new IllegalStateException("步骤顺序号重复");
        }
    }

    void run(C ctx, Consumer<String> skipped) {
        for (Step<C> s : steps) {
            Optional<String> why = s.skipReason(ctx);
            if (why.isPresent()) { skipped.accept(s.name() + ": " + why.get()); continue; }
            try { s.run(ctx); }
            catch (RuntimeException e) { throw new IllegalStateException("步骤失败: " + s.name(), e); }
        }
    }
}
```

和规格卡不一样的地方：

- 顺序来自收集时的类层级，不是每步自带的排序号。
- 步骤之间没有专门的上下文对象，靠共享的目标对象和 `pvs` 传话。
- 跳过由步骤自己判断，框架不按忽略清单统一过滤。
