# 每个 jar 带一份清单，启动时合并（SpringFactoriesLoader）

[← 返回](README.md) · [规格卡](../../../shapes/S32-self-registration.md) · 实例 `Z11-11`，贴合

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

规则：

1. 清单的键用代码里的类对象取名（`PayChannel.class.getName()`），并写一个测试断言加载结果非空。
2. 加载失败一律抛错。确实要跳过的，用 warn 级记下类名和原因。
3. 谁先谁后有业务含义时，每个实现都显式给顺序值；兜底实现给最低优先级。
4. 实现类用无参构造器；要传参就由加载方统一提供，拿到 `null` 要报错。
5. 按业务键选实现时，发现两个实现认领同一个键就启动失败。

示意，已编译，未运行（Java）：

```text
interface PayChannel {
    String code();
    int order();                       // 越小越靠前
}

final class Channels {
    static Map<String, PayChannel> load(List<String> classNames) {
        List<PayChannel> found = new ArrayList<>();
        for (String name : classNames) {           // 已合并、去重
            try {
                found.add((PayChannel) Class.forName(name)
                        .getDeclaredConstructor().newInstance());
            } catch (ReflectiveOperationException | ClassCastException e) {
                throw new IllegalStateException("渠道加载失败: " + name, e);
            }
        }
        found.sort(Comparator.comparingInt(PayChannel::order));
        Map<String, PayChannel> byCode = new LinkedHashMap<>();
        for (PayChannel c : found) {
            if (byCode.put(c.code(), c) != null)
                throw new IllegalStateException("渠道编码重复: " + c.code());
        }
        if (byCode.isEmpty()) throw new IllegalStateException("一个渠道都没装");
        return byCode;
    }
}
```

和规格卡不一样的地方：

- 清单不是构建工具收集的，而是每个 jar 手写一份，运行时合并。加一个实现要改自己 jar 里的那份文件。
- 没有「级别」，只有排序值。
- 默认一个失败整批加载就抛错；规格卡主实例是忽略返回值、继续下一个。
