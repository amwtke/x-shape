# 全局缺省策略，单处可按名换（KeyGenerator）

[← 返回](README.md) · [规格卡](../../../shapes/S03-switchable-policy.md) · 实例 [`Z05-07`](cases/Z05-07.md)，部分 · [直接看「照着写」](#照着写)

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

### 规则

1. 一个缓存名只放一个操作的结果。检查：缓存名写在操作枚举上，启动时查重。
2. 键只用不可变值：字符串、整数、布尔、枚举、字段都不可变的 record；数组和列表先转成这些。检查：键里没有调用方还能改的对象。
3. 影响结果的东西都进键，租户这类不在参数里的也要进。检查：换租户同参数得到不同的键。
4. 每个操作的键算法在启动时解析齐；点的名字不存在就启动失败。检查：配错名字时启动报错。
5. 单处写死的算法和按名字点，二选一。检查：同一操作两者都给时启动报错。
6. 算出的键为 null 就报错，不拿 null 当键。检查：有测试。
7. 业务代码只经缓存入口读，不自己拼键。检查：缓存的 Map 是私有字段。

### 骨架

示意，已编译，未运行（Java 21）。

<!-- skel -->
```java
import java.util.*;
import java.util.concurrent.*;
import java.util.function.Supplier;

// 规则 1：操作和缓存名一一对应
enum Op {
    ORDER_QUERY("order"), QUOTE_QUERY("quote");
    final String cacheName;
    Op(String cacheName) { this.cacheName = cacheName; }
}

interface KeyMaker { Object make(String tenant, List<Object> args); }

final class KeyMakers {
    private final Map<Op, KeyMaker> chosen = new EnumMap<>(Op.class);

    KeyMakers(Map<String, KeyMaker> byName, Map<Op, String> nameByOp, Map<Op, KeyMaker> inline) {
        // 规则 2：args 是拷贝出来的不可变列表；规则 3：租户进键
        KeyMaker fallback = (tenant, args) -> List.of(tenant, args);
        for (Op op : Op.values()) {
            String name = nameByOp.get(op);
            KeyMaker fixed = inline.get(op);
            // 规则 5：二选一
            if (name != null && fixed != null) throw new IllegalStateException("键算法给了两个 " + op);
            // 规则 4：启动时解析，缺了就失败
            if (name != null) {
                fixed = byName.get(name);
                if (fixed == null) throw new IllegalStateException("没有键算法 " + name);
            }
            chosen.put(op, fixed != null ? fixed : fallback);
        }
        // 规则 1：缓存名不许两个操作共用
        if (Arrays.stream(Op.values()).map(o -> o.cacheName).distinct().count() != Op.values().length) {
            throw new IllegalStateException("缓存名重复");
        }
    }

    Object key(Op op, String tenant, Object... args) {
        Objects.requireNonNull(tenant, "tenant");
        // 规则 2：只收不可变类型（record 的字段也要不可变）；List.of 会拷贝，也拒绝 null 参数
        for (Object a : args) {
            if (!(a instanceof String || a instanceof Integer || a instanceof Long || a instanceof Boolean
                    || a instanceof Enum<?> || a instanceof Record)) {
                throw new IllegalArgumentException("参数不能直接进键 " + op);
            }
        }
        Object key = chosen.get(op).make(tenant, List.of(args));
        // 规则 6：null 键报错
        if (key == null) throw new IllegalStateException("键为空 " + op);
        return key;
    }
}

final class QueryCache {
    // 规则 7：只有这个类能碰缓存
    private final Map<String, Map<Object, Object>> caches = new ConcurrentHashMap<>();
    private final KeyMakers keys;

    QueryCache(KeyMakers keys) { this.keys = keys; }

    <T> T get(Class<T> type, Op op, String tenant, Supplier<T> load, Object... args) {
        Map<Object, Object> cache = caches.computeIfAbsent(op.cacheName, n -> new ConcurrentHashMap<>());
        Object key = keys.key(op, tenant, args);
        Object hit = cache.get(key);
        if (hit != null) return type.cast(hit);
        T value = load.get();                 // 不在锁里查库
        if (value != null) cache.putIfAbsent(key, value);
        return value;
    }

    // 规则 7：失效也走这里，用同一套键算法
    void evict(Op op, String tenant, Object... args) {
        Map<Object, Object> cache = caches.get(op.cacheName);
        if (cache != null) cache.remove(keys.key(op, tenant, args));
    }
}

record Quote(String sku, int quantity, long cents) {}

final class QuoteService {
    private final QueryCache cache;
    QuoteService(QueryCache cache) { this.cache = cache; }

    Quote quote(String tenant, String sku, int quantity) {
        return cache.get(Quote.class, Op.QUOTE_QUERY, tenant,
                () -> new Quote(sku, quantity, 100L * quantity), sku, quantity);
    }

    // 报价改了（事务提交后）删缓存
    void changed(String tenant, String sku, int quantity) {
        cache.evict(Op.QUOTE_QUERY, tenant, sku, quantity);
    }
}

final class App {
    // 装配：按名字的算法、每个操作点了谁、单处写死的算法
    static QuoteService wire() {
        Map<String, KeyMaker> byName = Map.of("byOrderNo", (tenant, args) -> List.of(tenant, args.get(0)));
        KeyMakers keys = new KeyMakers(byName, Map.of(Op.ORDER_QUERY, "byOrderNo"), Map.of());
        return new QuoteService(new QueryCache(keys));
    }
}
```

### 边界情况

- 空输入或 null：租户或参数为 null 直接报错；查询结果为 null 不缓存，下次还会查。
- 重复或重入：同一键重复查命中缓存。
- 并发：同一键同时未命中时会各查一次库，先写入的留下。要只查一次得另做。
- 失败或超时后结果不明：查库抛错就不写缓存。查询是只读的，可以重试。
- 数量或时间上限：骨架没有处理。业务里要给缓存设容量和过期时间。
- 长时间运行：数据改了要调 `evict`。删之前已开始的查询可能把旧值写回来，骨架没有处理，业务里靠过期时间兜底。

### 和规格卡不一样的地方

- 本页骨架是规格卡「启动时挑定」那一档，照 R14、硬规则 9：挑选只写在 `KeyMakers` 构造器里，点名和单处写死都给或名字不存在就启动失败，没给用内置默认，定了以后没有改它的入口。框架是在操作第一次用时才定，自己写时照本页规则 4：名字写错在启动时就能发现。
- 规格卡硬规则 10 要求启动时记下选了谁、为什么，R13 要求每个实现过同一套契约测试，本页两样都没写。听规格卡：每个操作记一行，每种键算法用同一组参数样本测一遍。
- 规格卡硬规则 3 要求名字用枚举或常量。骨架里的 `byOrderNo` 是字面量。听规格卡：定义成常量。
