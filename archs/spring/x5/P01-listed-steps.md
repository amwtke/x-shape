# 步骤登记成清单逐个跑（InjectionMetadata）

[← 返回](README.md) · [规格卡](../../../shapes/examples/P01-myluncher.md) · 实例 [`Z02-08`](cases/Z02-08.md)，部分（没有顺序号，步骤间不传话） · [直接看「照着写」](#照着写)

## 什么时候照它写

**先选写法。** 默认[直接写一个方法顺序调用](P01-plain-sequence.md)，什么框架都别搭。步骤多、流程重要，都不是搭的理由。只有下表某一行的情况整条对得上，才按那一行搭；一行都对不上就别搭。

| 你的情况 | 写法 | 例子页 |
|---|---|---|
| 步骤会随需求增减，或来自多个模块；或要按单跳过某几步、好几处会提前得出结论、要统一记录每步的结果 | 步骤登记成清单逐个跑 | [listed-steps](P01-listed-steps.md) |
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

### 规则

1. 循环里不写任何具体步骤的名字。检查：加一步时引擎类零改动。
2. 每步带显式顺序号，重号和空清单在装配时报错，不靠扫描或注入的自然顺序。检查：打乱传入顺序，执行顺序不变。
3. 步骤之间只通过上下文对象传话，不互相调用。检查：步骤类里没有对另一个步骤的引用。
4. 每步按业务号幂等。检查：第 N 步抛错后整条重跑，结果和一次跑通一样。
5. 可以失败而不影响别人的步骤，在步骤内部自己接住并记到上下文。循环不替你隔离。检查：让通知抛错，整条仍正常结束。
6. 跳过一步要留记录（步骤名和原因）。检查：结果里查得到。
7. 要提前结束就置上下文里的结束标志，由循环统一判断。检查：置标志后后面的步骤不执行。

### 骨架

示意，已编译，未运行（Java 21）。

<!-- skel -->
```java
import java.util.*;

// 规则 3：步骤之间只靠它传话
final class OrderContext {
    final String orderNo;
    final long cents;
    long points;
    boolean finished;
    final List<String> skipped = new ArrayList<>();
    final List<String> warnings = new ArrayList<>();

    OrderContext(String orderNo, long cents) {
        this.orderNo = Objects.requireNonNull(orderNo);
        this.cents = cents;
    }
}

interface Step {
    int order();
    String name();
    default Optional<String> skipReason(OrderContext ctx) { return Optional.empty(); }
    void run(OrderContext ctx);
}

final class StepList {
    private final List<Step> steps;

    StepList(Collection<? extends Step> all) {
        this.steps = all.stream().<Step>map(s -> s)
                .sorted(Comparator.comparingInt(Step::order)).toList();
        // 规则 2：装配时查空和重号
        if (steps.isEmpty()) throw new IllegalStateException("没有任何步骤");
        if (steps.stream().map(Step::order).distinct().count() != steps.size()) {
            throw new IllegalStateException("步骤顺序号重复");
        }
    }

    // 规则 1：循环里没有具体步骤
    void run(OrderContext ctx) {
        for (Step s : steps) {
            Optional<String> why = s.skipReason(ctx);
            if (why.isPresent()) {
                // 规则 6：跳过留记录
                ctx.skipped.add(s.name() + ": " + why.get());
                continue;
            }
            try {
                s.run(ctx);
            }
            catch (RuntimeException e) {
                throw new IllegalStateException("步骤失败: " + s.name() + " 订单 " + ctx.orderNo, e);
            }
            // 规则 7：统一判断提前结束
            if (ctx.finished) break;
        }
    }
}

// 规则 4：三个接口的实现都按订单号幂等
interface Stock {
    /** 只有缺货返回 false；这张订单以前扣过也返回 true，重跑才不会被当成缺货。 */
    boolean deductOnce(String orderNo);
}
interface PointsBook { void grantOnce(String orderNo, long points); }
interface Notifier { void orderPlaced(String orderNo); }

record DeductStock(Stock stock) implements Step {
    public int order() { return 10; }
    public String name() { return "扣库存"; }
    public void run(OrderContext ctx) {
        if (!stock.deductOnce(ctx.orderNo)) {
            ctx.warnings.add("缺货");
            ctx.finished = true;
        }
    }
}

record GrantPoints(PointsBook book) implements Step {
    public int order() { return 20; }
    public String name() { return "记积分"; }
    public Optional<String> skipReason(OrderContext ctx) {
        return ctx.cents < 100 ? Optional.of("金额不足 1 元") : Optional.empty();
    }
    public void run(OrderContext ctx) {
        ctx.points = ctx.cents / 100;
        book.grantOnce(ctx.orderNo, ctx.points);
    }
}

record NotifyBuyer(Notifier notifier) implements Step {
    public int order() { return 30; }
    public String name() { return "发通知"; }
    public void run(OrderContext ctx) {
        // 规则 5：这一步失败不影响别人，自己接住
        try {
            notifier.orderPlaced(ctx.orderNo);
        }
        catch (RuntimeException e) {
            ctx.warnings.add("通知失败待补: " + e.getMessage());
        }
    }
}

final class OrderAfterProcessing {
    private final StepList steps;
    // 清单由装配处给：各模块交出自己的步骤
    OrderAfterProcessing(List<Step> fromAllModules) { this.steps = new StepList(fromAllModules); }

    OrderContext handle(String orderNo, long cents) {
        OrderContext ctx = new OrderContext(orderNo, cents);
        steps.run(ctx);
        return ctx;
    }
}
```

### 边界情况

- 空输入或 null：订单号 null 直接抛；空清单装配时报错。
- 重复或重入：整条可重跑，靠每步按订单号幂等。
- 并发：清单装配后不可变，每次处理新建上下文。
- 失败或超时后结果不明：异常带步骤名和订单号抛出，由调用方重跑。通知失败只记在 `warnings` 里、不落盘，调用方要自己存下来补发。骨架没有自动重试，也没有持久记录进度。
- 数量或时间上限：骨架没有单步超时，外部调用在步骤实现里设。
- 长时间运行：不涉及：上下文随请求结束丢弃。进程中途退出时靠上游（消息重投、任务补跑）重新触发。

### 和规格卡不一样的地方

- 框架（`InjectionMetadata`）的顺序来自类层级扫描，没有顺序号。业务代码听规格卡：每步带顺序号。重号报错比规格卡严（规格卡的实现不查重），这里照本页，免得两步先后靠类名决定。
- 框架没有上下文对象和提前结束。业务代码听规格卡。
- 规格卡按上下文里的忽略清单统一跳过。这里照本页：跳过由步骤自己的 `skipReason` 判断并留记录，原因能写清楚。要按单关停步骤时再加忽略清单。
