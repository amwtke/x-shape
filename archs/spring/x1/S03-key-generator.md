# 全局缺省策略，单处可按名换（KeyGenerator）

[← 返回](README.md) · [规格卡](../../../shapes/S03-switchable-policy.md) · 实例 `Z05-07`，部分

## 什么时候照它写

一件事有通用做法，个别使用点要换一种。
业务例子：订单查询缓存缺省按参数做键，报价查询要把租户号也算进去。
什么时候别用：需要运行中切换时。这里每个操作第一次用时就定下了。

## 框架固定的流程

点了名就按名字取，没点名用缺省。结果缓存起来，之后不再选。

<!-- src: spring-context/src/main/java/org/springframework/cache/interceptor/CacheAspectSupport.java:315-323 -->
```java
		CacheOperationMetadata metadata = this.metadataCache.get(cacheKey);
		if (metadata == null) {
			KeyGenerator operationKeyGenerator;
			if (StringUtils.hasText(operation.getKeyGenerator())) {
				operationKeyGenerator = getBean(operation.getKeyGenerator(), KeyGenerator.class);
			}
			else {
				operationKeyGenerator = getKeyGenerator();
			}
```

注解写了键表达式就不问策略。

<!-- src: spring-context/src/main/java/org/springframework/cache/interceptor/CacheAspectSupport.java:922-929 -->
```java
			if (StringUtils.hasText(this.metadata.operation.getKey())) {
				EvaluationContext evaluationContext = createEvaluationContext(result);
				this.key = evaluator.key(this.metadata.operation.getKey(), this.metadata.methodKey, evaluationContext);
			}
			else {
				this.key = this.metadata.keyGenerator.generate(this.target, this.metadata.method, this.args);
			}
			return this.key;
```

缺省是内置的那个。

<!-- src: spring-context/src/main/java/org/springframework/cache/interceptor/CacheAspectSupport.java:127-127 -->
```java
	private SingletonSupplier<KeyGenerator> keyGenerator = SingletonSupplier.of(SimpleKeyGenerator::new);
```

## 实现者写什么

内置实现：一个非空非数组参数就直接用它，其他情况包成组合键。

<!-- src: spring-context/src/main/java/org/springframework/cache/interceptor/SimpleKeyGenerator.java:43-54 -->
```java
	public static Object generateKey(@Nullable Object... params) {
		if (params.length == 0) {
			return SimpleKey.EMPTY;
		}
		if (params.length == 1) {
			Object param = params[0];
			if (param != null && !param.getClass().isArray()) {
				return param;
			}
		}
		return new SimpleKey(params);
	}
```

## 写错了谁来拦

注解里同时写 `key` 和 `keyGenerator`：解析注解时抛错。

<!-- src: spring-context/src/main/java/org/springframework/cache/annotation/SpringCacheAnnotationParser.java:188-193 -->
```java
		if (StringUtils.hasText(operation.getKey()) && StringUtils.hasText(operation.getKeyGenerator())) {
			throw new IllegalStateException("Invalid cache annotation configuration on '" +
					ae + "'. Both 'key' and 'keyGenerator' attributes have been set. " +
					"These attributes are mutually exclusive: either set the SpEL expression used to" +
					"compute the key at runtime or set the name of the KeyGenerator bean to use.");
		}
```

策略返回 null：运行时抛错。

<!-- src: spring-context/src/main/java/org/springframework/cache/interceptor/CacheAspectSupport.java:716-719 -->
```java
	private Object generateKey(CacheOperationContext context, @Nullable Object result) {
		Object key = context.generateKey(result);
		if (key == null) {
			throw new IllegalArgumentException("""
```

点名的 Bean 不存在：第一次调用这个方法时才报（按上面第一段推断时机）。

静默的坑：

- 缺省键**不含类名和方法名**。两个方法用同一个缓存名、同样的参数，会读到对方的结果。
- 单个参数直接当键。参数是可变的 List 或对象，之后改了就对不上。
- 参数没重写 `equals`/`hashCode`：内容相同的两个对象对不上，不命中，也不报错。

## 照着写

1. 缓存名一个方法一类结果。要共用就在键里写明结果类型。
2. 键只用不可变值。参数对象要有正确的 `equals`/`hashCode`。
3. 影响结果的东西都进键。租户、语言这类不在参数里的也要进。
4. 按名选策略时，启动时就把每个名字解析一遍，缺了启动失败。
5. 表达式和策略二选一，同时给就报错。

示意，已编译，未运行（Java）：

```text
interface KeyMaker { Object make(String operation, Object[] args); }

final class KeyMakers {
    private final Map<String, KeyMaker> byName;
    private final Map<String, KeyMaker> chosen = new HashMap<>();
    private final KeyMaker fallback = (op, args) -> List.of(op, Arrays.asList(args.clone()));  // 允许 null 参数

    KeyMakers(Map<String, KeyMaker> byName, Map<String, String> nameByOperation,
              Map<String, KeyMaker> expressionByOperation) {   // 单处写死的算法，相当于 key 表达式
        this.byName = byName;
        chosen.putAll(expressionByOperation);
        nameByOperation.forEach((op, name) -> {                // 启动时查
            if (chosen.put(op, require(name)) != null) throw new IllegalStateException("二选一 " + op);
        });
    }
    private KeyMaker require(String name) {
        KeyMaker m = byName.get(name);
        if (m == null) throw new IllegalStateException("没有键策略 " + name);
        return m;
    }
    Object key(String operation, Object... args) {
        Object k = chosen.getOrDefault(operation, fallback).make(operation, args);
        if (k == null) throw new IllegalStateException("键为空 " + operation);
        return k;
    }
}
```

和规格卡不一样的地方：

- 不是全局同一时刻一家。每个操作可以各点各的。
- 运行中换缺省，对已经调用过的操作不生效（选择结果已缓存）；也没有出错回退到缺省。
- 名字借 Bean 容器查，没有专门的策略注册表。
