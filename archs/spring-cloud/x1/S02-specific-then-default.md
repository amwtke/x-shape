# 有专属处理方用专属，没有用通用（@HttpServiceFallback）

[← 返回](README.md) · [规格卡](../../../shapes/S02-registry-match-table.md) · 实例 [`Z02-04`](cases/Z02-04.md)，贴合 · [直接看「照着写」](#照着写)

## 什么时候照它写

大多数类别用同一套处理，个别类别要自己的一套：表里有专属项和一个通用项。
业务例子：下单时调库存、运费等外部服务，失败后的兜底：运费试算有自己的估算办法，其余接口统一答「稍后再试」。
什么时候别用：每个类别都必须各写各的，没有说得通的通用做法时，改用 [键重复即拒绝](../../spring/x1/S02-sub-protocol-handler.md)。想按同一个键换掉内置项，改用 [内置一套、换掉几项](../../spring/x1/S02-overridable-defaults.md)。

## 框架固定的流程

登记：注解没点名接口的记在固定键 `default` 下，点了名的按接口名记；同一个键第二次登记抛错。

<!-- src: spring-cloud-commons/spring-cloud-commons/src/main/java/org/springframework/cloud/client/circuitbreaker/httpservice/CircuitBreakerConfigurerUtils.java:96-113 -->
```java
	private static void addFallbackEntries(Class<?> fallbackBeanClass, Class<?>[] services,
			Map<String, Class<?>> fallbackClasses) {
		if (services.length == 0) {
			addFallbackEntry(fallbackClasses, DEFAULT_FALLBACK_KEY, fallbackBeanClass);
		}
		else {
			for (Class<?> serviceClass : services) {
				addFallbackEntry(fallbackClasses, serviceClass.getName(), fallbackBeanClass);
			}
		}
	}

	private static void addFallbackEntry(Map<String, Class<?>> map, String key, Class<?> fallbackClass) {
		if (map.containsKey(key)) {
			throw new IllegalStateException("Duplicate fallback key: " + key);
		}
		map.put(key, fallbackClass);
	}
```

查找：先按声明这个方法的接口名取类（顶层接口能这样对上），没有才取 `default`。**这一步只按接口选类，选定后不再回头**：专属类里缺某个方法，不会去通用类里找。

<!-- src: spring-cloud-commons/spring-cloud-commons/src/main/java/org/springframework/cloud/client/circuitbreaker/httpservice/CircuitBreakerConfigurerUtils.java:164-182 -->
```java
	static Object getFallback(HttpRequestValues requestValues, Throwable throwable, Map<String, Object> fallbackProxies,
			Map<String, Class<?>> fallbackClasses) {
		Map<String, Object> attributes = requestValues.getAttributes();
		String declaringClassName = (String) attributes.get(DECLARING_CLASS_ATTRIBUTE_NAME);
		Class<?> fallbackClass = fallbackClasses.getOrDefault(declaringClassName,
				fallbackClasses.get(DEFAULT_FALLBACK_KEY));
		Method fallback = resolveFallbackMethod(attributes, false, fallbackClass);
		Method fallbackWithCause = resolveFallbackMethod(attributes, true, fallbackClass);
		Object fallbackProxy = fallbackProxies.getOrDefault(declaringClassName,
				fallbackProxies.get(DEFAULT_FALLBACK_KEY));
		if (fallback != null) {
			return invokeFallback(fallback, attributes, null, fallbackProxy);
		}
		else if (fallbackWithCause != null) {
			return invokeFallback(fallbackWithCause, attributes, throwable, fallbackProxy);
		}
		else {
			throw new NoFallbackAvailableException("No fallback available.", throwable);
		}
```

降级对象在第一次降级时用无参构造统一造出来，不是容器里的 Bean。

<!-- src: spring-cloud-commons/spring-cloud-commons/src/main/java/org/springframework/cloud/client/circuitbreaker/httpservice/CircuitBreakerConfigurerUtils.java:185-203 -->
```java
	static Map<String, Object> createProxies(Map<String, Class<?>> fallbackClasses) {
		return fallbackClasses.entrySet()
			.stream()
			.collect(Collectors.toMap(Map.Entry::getKey, entry -> createProxy(entry.getValue())));
	}

	static Object createProxy(Class<?> fallbackClass) {
		try {
			Object target = fallbackClass.getConstructor().newInstance();
			ProxyFactory proxyFactory = new ProxyFactory(target);
			proxyFactory.setProxyTargetClass(true);
			return proxyFactory.getProxy();
		}
		catch (ReflectiveOperationException exception) {
			if (LOG.isErrorEnabled()) {
				LOG.error("Error instantiating fallback proxy for class: " + fallbackClass.getName() + ", exception: "
						+ exception.getMessage(), exception);
			}
			throw new FallbackProxyCreationException("Could not create fallback proxy", exception);
```

## 实现者写什么

在任一 Bean 上标注「降级类、管哪些接口、哪个分组」。降级类写与接口方法同名同参的公开方法，或在参数最前面多收一个 `Throwable`。分组有自己的声明时整张用分组的，一条都没有才用无分组的那张，两张不合并。

## 写错了谁来拦

- 同一个键声明两次：启动时抛错。
- **方法签名写错、漏写**：启动不核对，到降级时才抛「没有可用降级」。
- **降级类没有无参构造**：第一次降级时抛错，而且造对象是为整张表一起做的，别的接口降级也跟着失败。
- 降级类里注入的依赖拿不到：对象是另造的。
- 从父接口继承来的方法，按父接口查，不按子接口。
- 本分组只声明了一个专属项时，无分组的通用项对这个分组不再生效。

## 照着写

### 规则

1. 同一个接口、或通用项登记两次，启动失败。检查：两个通用项起不来。
2. 启动时把每个操作解析到唯一一个处理方（专属认就用专属，否则通用认就用），有一个解析不到就启动失败。检查：删掉通用项，起不来并列出缺哪些操作。
3. 处理方声明认哪些操作，用枚举值，不靠方法名和参数对。检查：新增操作而没人认，启动失败。
4. 处理方由装配层造好再传进来，能拿到缓存等依赖。检查：代码里没有按类反射造对象。
5. 启动日志打出「操作 → 处理方」整张表。检查：日志能看出谁走通用。
6. 会改数据的操作，兜底只能答「结果不明」，不能答成功。检查：让兜底对下单返回成功，调用方抛错。
7. 只有主调用失败才走兜底；兜底自己抛错时带上原始异常。检查：两个异常在堆栈里都能看到。

### 骨架

示意，已编译，未运行（Java 21）。

<!-- skel -->
```java
import java.util.*;

enum Api { SHIPPING, STOCK }
// 规则 3：操作是枚举
enum Op {
    QUOTE_FREIGHT(Api.SHIPPING, false), QUERY_STOCK(Api.STOCK, false), RESERVE_STOCK(Api.STOCK, true);
    final Api api;
    final boolean writes;
    Op(Api api, boolean writes) { this.api = api; this.writes = writes; }
}

enum Outcome { OK, RETRY_LATER, UNKNOWN }
record Call(Op op, String orderId, String requestId) {}
record Reply(Outcome outcome, String detail) {}

interface Fallback {
    Optional<Api> api();                                       // 空表示通用
    Set<Op> handles();
    Reply handle(Call call, Exception cause);
}

final class Fallbacks {
    private final Map<Op, Fallback> resolved = new EnumMap<>(Op.class);

    // 规则 4：收的是造好的对象
    Fallbacks(List<Fallback> list) {
        Map<Api, Fallback> specific = new EnumMap<>(Api.class);
        Fallback general = null;
        for (Fallback f : list) {
            // 规则 1：专属、通用都不许两份
            if (f.api().isPresent()) {
                if (specific.put(f.api().get(), f) != null)
                    throw new IllegalStateException("专属兜底重复 " + f.api().get());
            } else {
                if (general != null) throw new IllegalStateException("通用兜底重复");
                general = f;
            }
        }
        // 规则 2：逐个操作解析
        List<Op> missing = new ArrayList<>();
        for (Op op : Op.values()) {
            Fallback own = specific.get(op.api);
            if (own != null && own.handles().contains(op)) resolved.put(op, own);
            else if (general != null && general.handles().contains(op)) resolved.put(op, general);
            else missing.add(op);
        }
        if (!missing.isEmpty()) throw new IllegalStateException("没有兜底的操作 " + missing);
        // 规则 5
        resolved.forEach((op, f) -> System.getLogger("fallback")
                .log(System.Logger.Level.INFO, op + " -> " + f.getClass().getSimpleName()));
    }

    Reply recover(Call call, Exception cause) {
        Reply reply;
        try {
            reply = Objects.requireNonNull(resolved.get(call.op()).handle(call, cause), "兜底返回了 null");
        } catch (RuntimeException e) {
            if (e != cause) e.addSuppressed(cause);            // 规则 7；原样抛回原因时不能挂自己
            throw e;
        }
        // 规则 6：写操作不许假成功
        if (call.op().writes && reply.outcome() != Outcome.UNKNOWN)
            throw new IllegalStateException(call.op() + " 的兜底只能答结果不明", cause);
        return reply;
    }
}

interface Remote { Reply invoke(Call call) throws Exception; }  // 实现里设超时

final class Outbound {
    private final Remote remote;
    private final Fallbacks fallbacks;
    Outbound(Remote remote, Fallbacks fallbacks) { this.remote = remote; this.fallbacks = fallbacks; }

    Reply call(Call call) {
        try {
            return remote.invoke(call);
        } catch (Exception cause) {                            // 规则 7：成功不进兜底
            if (cause instanceof InterruptedException) Thread.currentThread().interrupt();
            return fallbacks.recover(call, cause);
        }
    }
}

interface FreightCache { Optional<String> lastQuote(String orderId); }

final class FreightFallback implements Fallback {
    private final FreightCache cache;
    FreightFallback(FreightCache cache) { this.cache = cache; }
    public Optional<Api> api() { return Optional.of(Api.SHIPPING); }
    public Set<Op> handles() { return Set.of(Op.QUOTE_FREIGHT); }
    public Reply handle(Call call, Exception cause) {
        return cache.lastQuote(call.orderId())
                .map(q -> new Reply(Outcome.OK, "按上次报价 " + q))
                .orElse(new Reply(Outcome.RETRY_LATER, "暂时算不出运费"));
    }
}

final class GeneralFallback implements Fallback {
    public Optional<Api> api() { return Optional.empty(); }
    public Set<Op> handles() { return Set.of(Op.QUERY_STOCK, Op.RESERVE_STOCK); }
    public Reply handle(Call call, Exception cause) {
        return call.op().writes
                ? new Reply(Outcome.UNKNOWN, "结果不明，请按请求号查询")
                : new Reply(Outcome.RETRY_LATER, "稍后再试");
    }
}

final class Wiring {
    static Outbound outbound(Remote remote, FreightCache cache) {
        return new Outbound(remote, new Fallbacks(List.of(new FreightFallback(cache), new GeneralFallback())));
    }
}
```

### 边界情况

- 空输入或 null：`Call` 和字段由调用方保证；兜底返回 null 当场抛错，原始异常挂在上面。
- 重复或重入：写操作结果不明后重试要带同一个请求号，由对方去重。
- 并发：表建好只读。
- 超时后结果不明：超时设在 `Remote` 实现里；写操作答 `UNKNOWN`，另有查询任务收尾（骨架没有处理，业务里要补）。
- 时间上限：兜底只读本地缓存，不要在里面再发远程调用。
- 长时间运行：缓存过期由 `FreightCache` 实现决定，太旧的值应当返回空。

### 和规格卡不一样的地方

- 规格卡要求未命中显式处理，通用项是一种显式声明。业务代码听本页：通用项也要逐个写明认哪些操作（规则 2、3），新操作不会无声落到它头上。
- 框架按类选、缺方法到运行时才报。业务代码听本页：按操作解析，启动时核对。
- 规格卡要求键重复即拒绝，两边一致。
