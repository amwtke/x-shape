# 每个 jar 带一份清单，启动时合并（SpringFactoriesLoader）

[← 返回](README.md) · [规格卡](../../../shapes/S32-self-registration.md) · 实例 `Z11-11`，贴合 · [直接看「照着写」](#照着写)

## 什么时候照它写

实现分散在多个 jar 里，加一个 jar 就该多一种实现，不想改任何总清单。而且这时还没有容器，或不想依赖容器。
业务例子：支付核心只定义 `PayChannel` 接口。每个渠道一个 jar，jar 里自带一份清单写上自己的实现类。
别什么时候用：实现都在同一个应用里、又有依赖注入时，直接向容器按类型要（见 [按类型收集](S32-collect-by-type.md)）。

## 框架固定的流程

第一步：类路径上所有同名清单文件都读出来，同一个接口名的实现拼在一起，再去重。

<!-- src: spring-core/src/main/java/org/springframework/core/io/support/SpringFactoriesLoader.java:318-332 -->
```java
protected static Map<String, List<String>> loadFactoriesResource(ClassLoader classLoader, String resourceLocation) {
	Map<String, List<String>> result = new LinkedHashMap<>();
	try {
		Enumeration<URL> urls = classLoader.getResources(resourceLocation);
		while (urls.hasMoreElements()) {
			UrlResource resource = new UrlResource(urls.nextElement());
			Properties properties = PropertiesLoaderUtils.loadProperties(resource);
			properties.forEach((name, value) -> {
				String[] factoryImplementationNames = StringUtils.commaDelimitedListToStringArray((String) value);
				List<String> implementations = result.computeIfAbsent(((String) name).trim(),
						key -> new ArrayList<>(factoryImplementationNames.length));
				Arrays.stream(factoryImplementationNames).map(String::trim).forEach(implementations::add);
			});
		}
		result.replaceAll(SpringFactoriesLoader::toDistinctUnmodifiableList);
```

第二步：逐个实例化。某一个失败交给 `FailureHandler`。最后按 `@Order` / `Ordered` 排序。

<!-- src: spring-core/src/main/java/org/springframework/core/io/support/SpringFactoriesLoader.java:181-197 -->
```java
public <T> List<T> load(Class<T> factoryType, @Nullable ArgumentResolver argumentResolver,
		@Nullable FailureHandler failureHandler) {

	Assert.notNull(factoryType, "'factoryType' must not be null");
	List<String> implementationNames = loadFactoryNames(factoryType);
	logger.trace(LogMessage.format("Loaded [%s] names: %s", factoryType.getName(), implementationNames));
	List<T> result = new ArrayList<>(implementationNames.size());
	FailureHandler failureHandlerToUse = (failureHandler != null) ? failureHandler : THROWING_FAILURE_HANDLER;
	for (String implementationName : implementationNames) {
		T factory = instantiateFactory(implementationName, factoryType, argumentResolver, failureHandlerToUse);
		if (factory != null) {
			result.add(factory);
		}
	}
	AnnotationAwareOrderComparator.sort(result);
	return result;
}
```

读法：清单按类加载器和文件位置缓存（`forResourceLocation`），别指望运行中改文件会生效。缓存是软引用，内存紧张时可能被回收后重读。

## 实现者写什么

自带的 r2dbc 模块这样登记。等号左边是接口的二进制名（内部接口用 `$`），右边是实现类。

<!-- src: spring-r2dbc/src/main/resources/META-INF/spring.factories:1-1 -->
```properties
org.springframework.r2dbc.core.binding.BindMarkersFactoryResolver$BindMarkerFactoryProvider=org.springframework.r2dbc.core.binding.BindMarkersFactoryResolver.BuiltInBindMarkersFactoryProvider
```

使用方拿到列表，按顺序问，第一个给出答案的算数。

<!-- src: spring-r2dbc/src/main/java/org/springframework/r2dbc/core/binding/BindMarkersFactoryResolver.java:32-33 -->
```java
private static final List<BindMarkerFactoryProvider> DETECTORS = SpringFactoriesLoader.loadFactories(
		BindMarkerFactoryProvider.class, BindMarkersFactoryResolver.class.getClassLoader());
```
<!-- src: spring-r2dbc/src/main/java/org/springframework/r2dbc/core/binding/BindMarkersFactoryResolver.java:44-52 -->
```java
for (BindMarkerFactoryProvider detector : DETECTORS) {
	BindMarkersFactory bindMarkersFactory = detector.getBindMarkers(connectionFactory);
	if (bindMarkersFactory != null) {
		return bindMarkersFactory;
	}
}
throw new NoBindMarkersFactoryException(String.format(
		"Cannot determine a BindMarkersFactory for %s using %s",
		connectionFactory.getMetadata().getName(), connectionFactory));
```

## 写错了谁来拦

类找不到、类型不对、构造不出来，都走同一个出口。不给 `FailureHandler` 时抛 `IllegalArgumentException`。

<!-- src: spring-core/src/main/java/org/springframework/core/io/support/SpringFactoriesLoader.java:206-216 -->
```java
try {
	Class<?> factoryImplementationClass = ClassUtils.forName(implementationName, this.classLoader);
	Assert.isTrue(type.isAssignableFrom(factoryImplementationClass), () ->
			"Class [%s] is not assignable to factory type [%s]".formatted(implementationName, type.getName()));
	FactoryInstantiator<T> factoryInstantiator = FactoryInstantiator.forClass(factoryImplementationClass);
	return factoryInstantiator.instantiate(argumentResolver);
}
catch (Throwable ex) {
	failureHandler.handleFailure(type, implementationName, ex);
	return null;
}
```

拦不住的几种：

- 等号左边的接口名写错（比如内部接口用了 `.`）：查不到就是空列表，没有任何提示。取名用的是 `getName()`（`loadFactoryNames`）。
- 用了 `FailureHandler.logging(...)`：失败只打 **trace** 级日志，默认看不见，该实现静默缺席。
- 构造器参数：不给 `ArgumentResolver` 时，每个参数都传 `null`（`resolveArgs`）。
- 没写 `@Order` 的实现都排在最低一级，彼此先后取决于 jar 的读取顺序，不保证。上面 r2dbc 的内置实现就没有标顺序，第三方要抢在它前面必须自己标更高优先级。

## 照着写

Java 自带的 `ServiceLoader` 就是这个写法：每个 jar 在 `META-INF/services/接口全名` 里列自己的实现类。业务代码用它，不用自己读文件，也不依赖 Spring。

和上面 Spring 的做法差在：

- 文件：每个接口一个文件，一行一个类名。不是一个 `spring.factories` 里放多个键。
- 顺序：`ServiceLoader` 不看 `@Order`，要自己排（规则 4）。
- 构造：类路径上的实现要是 `public` 类、有 `public` 无参构造。没有 `ArgumentResolver`，参数另用 `configure` 传（规则 6）。
- 失败：抛 `ServiceConfigurationError`，没有可换的 `FailureHandler`。

已经依赖 Spring、要沿用 `spring.factories` 时，用 `SpringFactoriesLoader` 读，规则 2 到 7 照样适用（它默认不查空清单和重复编码）。

### 规则

1. 清单按接口的类对象查（`ServiceLoader.load(PayChannel.class)`），并写一个测试断言结果非空。检查：代码里没有手写的清单文件名。
2. 任一实现加载失败就启动失败，报出原因。检查：清单里写错一个类名，启动抛错。
3. 一个实现都没有就启动失败。检查：去掉全部渠道 jar，启动抛错。
4. 先后有业务含义时每个实现显式给顺序值，兜底给最大值；同值按类名排。检查：换 jar 顺序，列表顺序不变。
5. 按业务键选实现时，两个实现认领同一个键就启动失败。检查：复制一个渠道，启动抛错。
6. 实现用无参构造器，参数由加载方统一传入；缺参数就抛错。检查：少配密钥时启动失败。
7. 启动时加载一次，结果不可变，请求里不再扫描。检查：业务方法里没有 `ServiceLoader`。

### 骨架

示意，已编译，未运行（Java 21）。

<!-- skel -->
```java
import java.util.*;
import java.util.concurrent.*;

interface PayChannel {
    String code();
    int order();                                      // 展示顺序，越小越靠前
    void configure(Map<String, String> config);       // 缺参数就抛错
    String charge(String orderId, long cents);        // 返回渠道流水号；orderId 作幂等键
}

// 真实工程里每个实现是各自 jar 里的 public 类，并在该 jar 的 META-INF/services/ 下登记
final class CardChannel implements PayChannel {
    private String key;
    public String code() { return "card"; }
    public int order() { return 100; }
    public void configure(Map<String, String> config) {
        // 规则 6：参数由加载方传入，缺了报错
        key = Objects.requireNonNull(config.get("card.key"), "缺配置 card.key");
    }
    public String charge(String orderId, long cents) { return "card-" + orderId; }
}
final class OfflineChannel implements PayChannel {
    public String code() { return "offline"; }
    public int order() { return Integer.MAX_VALUE; }  // 规则 4：兜底排最后
    public void configure(Map<String, String> config) { }
    public String charge(String orderId, long cents) { return "offline-" + orderId; }
}

final class Channels {
    static Map<String, PayChannel> load(ClassLoader loader, Map<String, String> config) {
        List<PayChannel> found = new ArrayList<>();
        try {
            // 规则 1：按类对象查清单
            for (PayChannel c : ServiceLoader.load(PayChannel.class, loader)) found.add(c);
        } catch (ServiceConfigurationError e) {
            throw new IllegalStateException("支付渠道加载失败", e);   // 规则 2
        }
        return index(found, config);
    }
    static Map<String, PayChannel> index(List<PayChannel> found, Map<String, String> config) {
        if (found.isEmpty()) throw new IllegalStateException("一个支付渠道都没装");   // 规则 3
        found = new ArrayList<>(found);               // 不改调用方的列表
        // 规则 4：顺序值相同按类名，结果可复现
        found.sort(Comparator.comparingInt(PayChannel::order)
                .thenComparing(c -> c.getClass().getName()));
        Map<String, PayChannel> byCode = new LinkedHashMap<>();
        for (PayChannel c : found) {
            c.configure(config);
            PayChannel old = byCode.put(Objects.requireNonNull(c.code(), "渠道编码为空"), c);
            // 规则 5：同一个键两家认领
            if (old != null) throw new IllegalStateException("渠道编码重复 " + c.code() + ": "
                    + old.getClass().getName() + " / " + c.getClass().getName());
        }
        return Collections.unmodifiableMap(byCode);   // 规则 7：不可变
    }
}

final class PaymentService {                          // 调用方
    record Payment(String state, String channelRef) {}
    private final Map<String, PayChannel> channels;
    private final Map<String, Payment> payments = new ConcurrentHashMap<>();
    PaymentService(Map<String, PayChannel> channels) { this.channels = channels; }

    List<String> options() { return List.copyOf(channels.keySet()); }

    Payment pay(String orderId, String code, long cents) {
        if (orderId == null || orderId.isBlank() || cents <= 0)
            throw new IllegalArgumentException("订单号或金额不对");
        PayChannel channel = code == null ? null : channels.get(code);
        if (channel == null) throw new IllegalArgumentException("没有这个渠道: " + code);
        Payment old = payments.putIfAbsent(orderId, new Payment("PENDING", null));
        if (old != null) return old;                  // 同一单不扣第二次
        Payment result = new Payment("UNKNOWN", null);   // 可能已扣款，不自动重试
        try {
            result = new Payment("PAID", channel.charge(orderId, cents));
        } catch (RuntimeException e) {
            System.err.println("扣款结果不明 " + orderId + ": " + e);
            e.printStackTrace();
        } finally {
            payments.put(orderId, result);            // 抛 Error 也不停在 PENDING
        }
        return result;
    }
}

final class App {                                     // 装配：启动时加载一次
    static PaymentService boot(Map<String, String> config) {
        Map<String, PayChannel> channels =
                Channels.load(Thread.currentThread().getContextClassLoader(), config);
        System.out.println("支付渠道: " + channels.keySet());
        return new PaymentService(channels);
    }
}
```

### 边界情况

- 空输入或 null：订单号空、金额不为正、渠道不存在都抛错。
- 重复支付：同一订单号返回第一次的记录，包括 `UNKNOWN`。
- 并发：`putIfAbsent` 保证只有一个线程去扣款，另一个看到 `PENDING`。
- 超时后结果不明：记为 `UNKNOWN`。骨架没有处理查单，业务里要定时向渠道查清再改状态。
- 上限与长时间运行：扣款记录在内存里，重启就丢。业务里要落库，并用订单号做唯一键。
- 运行中加 jar：不生效，要重启。

### 和规格卡不一样的地方

- 规格卡禁止在配置文件里写类名清单。这里每个 jar 写一份清单文件。**这里照本页**：实现分在多个 jar、又没有容器时，这份文件跟实现放在同一个 jar 里，不是总清单。实现都在一个应用内时听规格卡。
- 规格卡要求能按名字屏蔽部件。骨架没做。**听规格卡**，需要时在 `index` 里按渠道编码过滤，并对名单里不存在的编码告警。
- Spring 的 `FailureHandler.logging`（只记 trace 级日志后跳过）不要学。**听规格卡**：加载失败即启动失败。
