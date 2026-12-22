# 注解方法自动进查找表（AbstractHandlerMethodMapping）

[← 返回](README.md) · [规格卡](../../../shapes/S02-registry-match-table.md) · 实例 `Z26-07`，贴合

## 什么时候照它写

处理方很多，希望声明写在方法旁边，启动时自动汇总成表，请求按条件查。
业务例子：按「单据类型 + 动作」分派审批处理方法。
什么时候别用：处理方只有几个时，手写一个 `Map` 更清楚。

## 框架固定的流程

只有标了 `@Controller` 的类才会被扫。

<!-- src: spring-webmvc/src/main/java/org/springframework/web/servlet/mvc/method/annotation/RequestMappingHandlerMapping.java:166-168 -->
```java
	protected boolean isHandler(Class<?> beanType) {
		return AnnotatedElementUtils.hasAnnotation(beanType, Controller.class);
	}
```

登记前先查重。同一个映射给了两个方法，启动失败。

<!-- src: spring-webmvc/src/main/java/org/springframework/web/servlet/handler/AbstractHandlerMethodMapping.java:626-635 -->
```java
		private void validateMethodMapping(HandlerMethod handlerMethod, T mapping) {
			MappingRegistration<T> registration = this.registry.get(mapping);
			HandlerMethod existingHandlerMethod = (registration != null ? registration.getHandlerMethod() : null);
			if (existingHandlerMethod != null && !existingHandlerMethod.equals(handlerMethod)) {
				throw new IllegalStateException(
						"Ambiguous mapping. Cannot map '" + handlerMethod.getBean() + "' method \n" +
						handlerMethod + "\nto " + mapping + ": There is already '" +
						existingHandlerMethod.getBean() + "' bean method\n" + existingHandlerMethod + " mapped.");
			}
		}
```

查表：先按固定路径查；**只有一个都没匹配上**才扫全表。

<!-- src: spring-webmvc/src/main/java/org/springframework/web/servlet/handler/AbstractHandlerMethodMapping.java:383-390 -->
```java
		List<Match> matches = new ArrayList<>();
		List<T> directPathMatches = this.mappingRegistry.getMappingsByDirectPath(lookupPath);
		if (directPathMatches != null) {
			addMatchingMappings(directPathMatches, matches, request);
		}
		if (matches.isEmpty()) {
			addMatchingMappings(this.mappingRegistry.getRegistrations().keySet(), matches, request);
		}
```

匹配到多个就排序取第一个；前两名打平就报错（CORS 预检请求走另一支，不做这个检查）。

<!-- src: spring-webmvc/src/main/java/org/springframework/web/servlet/handler/AbstractHandlerMethodMapping.java:393-413 -->
```java
			if (matches.size() > 1) {
				Comparator<Match> comparator = new MatchComparator(getMappingComparator(request));
				matches.sort(comparator);
				bestMatch = matches.get(0);
				if (logger.isTraceEnabled()) {
					logger.trace(matches.size() + " matching mappings: " + matches);
				}
				if (CorsUtils.isPreFlightRequest(request)) {
					if (matches.stream().allMatch(Match::hasCorsConfig)) {
						return PREFLIGHT_AMBIGUOUS_MATCH;
					}
				}
				else {
					Match secondBestMatch = matches.get(1);
					if (comparator.compare(bestMatch, secondBestMatch) == 0) {
						Method m1 = bestMatch.getHandlerMethod().getMethod();
						Method m2 = secondBestMatch.getHandlerMethod().getMethod();
						String uri = request.getRequestURI();
						throw new IllegalStateException(
								"Ambiguous handler methods mapped for '" + uri + "': {" + m1 + ", " + m2 + "}");
					}
```

## 实现者写什么

子类回答「这个方法的键是什么」，类上的声明和方法上的声明在这里合并。没有声明返回 null。

<!-- src: spring-webmvc/src/main/java/org/springframework/web/servlet/mvc/method/annotation/RequestMappingHandlerMapping.java:192-199 -->
```java
		RequestMappingInfo info = createRequestMappingInfo(method);
		if (info != null) {
			RequestMappingInfo typeInfo = createRequestMappingInfo(handlerType);
			if (typeInfo != null) {
				info = typeInfo.combine(info);
			}
			if (info.isEmptyMapping()) {
				info = info.mutate().paths("", "/").options(this.config).build();
```

## 写错了谁来拦

- 两个方法的映射**完全相等**：启动时抛 `Ambiguous mapping`。
- 映射不相等但有重叠、又分不出高低：启动时不拦，请求到了才抛 `Ambiguous handler methods`。
- 解析某个方法的注解出错：启动失败，信息里带类名和方法。
- 忘了 `@Controller`：**静默忽略**，请求时找不到。
- Bean 的类型解析不出来：**静默跳过**整个类。

<!-- src: spring-webmvc/src/main/java/org/springframework/web/servlet/handler/AbstractHandlerMethodMapping.java:240-251 -->
```java
		try {
			beanType = obtainApplicationContext().getType(beanName);
		}
		catch (Throwable ex) {
			// An unresolvable bean type, probably from a lazy bean - let's ignore it.
			if (logger.isTraceEnabled()) {
				logger.trace("Could not resolve type for bean '" + beanName + "'", ex);
			}
		}
		if (beanType != null && isHandler(beanType)) {
			detectHandlerMethods(beanName);
		}
```

## 照着写

1. 键用值对象，实现好 `equals`/`hashCode`。重复键在启动时抛错，信息写出两个方法。
2. 启动后打印或断言登记总数和清单。测试里列出应有的键，少一个就失败，用来抓静默漏登。
3. 扫描时出错要让启动失败，不要吞掉。
4. 模糊匹配必须有固定的优先级；打平要报错，不许按扫描顺序取。
5. 有重叠的映射要写请求级测试，因为启动时查不出来。

示意，已编译，未运行（Java）：

```text
record Key(String docType, String action) {}

interface Handler { String handle(String docId); }

final class Dispatcher {
    private final Map<Key, Handler> table = new HashMap<>();

    void register(Key key, Handler h) {
        Handler old = table.putIfAbsent(key, h);
        if (old != null) throw new IllegalStateException("键重复 " + key + ": " + old + " / " + h);
    }
    void verify(Set<Key> expected) {          // 启动末尾调用
        Set<Key> missing = new HashSet<>(expected);
        missing.removeAll(table.keySet());
        if (!missing.isEmpty()) throw new IllegalStateException("没登记 " + missing);
    }
    String dispatch(Key key, String docId) {
        Handler h = table.get(key);
        if (h == null) throw new IllegalArgumentException("无处理方 " + key);
        return h.handle(docId);
    }
}
```

和规格卡不一样的地方：

- 键是一组条件，不是单个值。查表多了「按具体度排序」和「打平报错」。
- 登记不由实现者发起，由引擎扫描 Bean 完成。
