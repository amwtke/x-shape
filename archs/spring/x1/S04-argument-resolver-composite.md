# 先问谁支持再处理，并记住结果（HandlerMethodArgumentResolverComposite）

[← 返回](README.md) · [规格卡](../../../shapes/S04-claim-chain.md) · 实例 `Z19-16`（合并项，本页用 spring-web 版），贴合

## 什么时候照它写

一串处理者，「认不认」和「怎么做」能分开；认不认只取决于一个稳定的东西，可以缓存。
业务例子：审批单的每类字段由不同处理器取值，按字段定义认领。
什么时候别用：认不认要看本次请求的数据。那样缓存会错。

## 框架固定的流程

按列表顺序问，第一个说「支持」的胜出，并按参数缓存。

<!-- src: spring-web/src/main/java/org/springframework/web/method/support/HandlerMethodArgumentResolverComposite.java:118-130 -->
```java
	public @Nullable HandlerMethodArgumentResolver getArgumentResolver(MethodParameter parameter) {
		HandlerMethodArgumentResolver result = this.argumentResolverCache.get(parameter);
		if (result == null) {
			for (HandlerMethodArgumentResolver resolver : this.argumentResolvers) {
				if (resolver.supportsParameter(parameter)) {
					result = resolver;
					this.argumentResolverCache.put(parameter, result);
					break;
				}
			}
		}
		return result;
	}
```

调用方对每个还没有现成值的参数先问后做。没人认领就报错。

<!-- src: spring-web/src/main/java/org/springframework/web/method/support/InvocableHandlerMethod.java:209-213 -->
```java
			if (!this.resolvers.supportsParameter(parameter)) {
				throw new IllegalStateException(formatArgumentError(parameter, "No suitable resolver"));
			}
			try {
				args[i] = this.resolvers.resolveArgument(parameter, mavContainer, request, this.dataBinderFactory);
```

顺序由装配代码定：内置的在前，自定义居中，兜底在最后。

<!-- src: spring-webmvc/src/main/java/org/springframework/web/servlet/mvc/method/annotation/RequestMappingHandlerAdapter.java:672-682 -->
```java
		// Custom arguments
		if (getCustomArgumentResolvers() != null) {
			resolvers.addAll(getCustomArgumentResolvers());
		}

		// Catch-all
		resolvers.add(new PrincipalMethodArgumentResolver());
		resolvers.add(new RequestParamMethodArgumentResolver(getBeanFactory(), true));
		resolvers.add(new ServletModelAttributeMethodProcessor(true));

		return resolvers;
```

## 实现者写什么

两个方法。判定只看参数类型，没有副作用。

<!-- src: spring-web/src/main/java/org/springframework/web/method/annotation/SessionStatusMethodArgumentResolver.java:27-38 -->
```java
	@Override
	public boolean supportsParameter(MethodParameter parameter) {
		return SessionStatus.class == parameter.getParameterType();
	}

	@Override
	public Object resolveArgument(MethodParameter parameter, @Nullable ModelAndViewContainer mavContainer,
			NativeWebRequest webRequest, @Nullable WebDataBinderFactory binderFactory) throws Exception {

		Assert.state(mavContainer != null, "ModelAndViewContainer is required for session status exposure");
		return mavContainer.getSessionStatus();
	}
```

## 写错了谁来拦

- 没人支持：调用时抛 `No suitable resolver`。启动时不查。
- 自定义处理器认领了内置已认领的类型：**永远轮不到**，没有任何提示。
- `supportsParameter` 里看了请求内容或开关：缓存以后不再问，结果固定在第一次。
- `supportsParameter` 抛异常：后面的全部不问。
- 只缓存认领成功的。没人认领的参数每次都重问一遍。
- `addResolver` 不清缓存；`clear` 才清。启动后追加对已缓存的参数无效。

<!-- src: spring-web/src/main/java/org/springframework/web/method/support/HandlerMethodArgumentResolverComposite.java:81-84 -->
```java
	public void clear() {
		this.argumentResolvers.clear();
		this.argumentResolverCache.clear();
	}
```

## 照着写

1. 判定方法是纯函数：只看缓存键里的东西，同样输入永远同样回答。
2. 判定里不做读写、不抛异常；出错的事放到处理方法里。
3. 顺序在一处装配：专用的在前，兜底的最后。新增处理器要有测试证明它真的被选中。
4. 启动时把所有已知字段过一遍，没人认领就启动失败。
5. 运行中改链条必须同时清缓存。

示意，已编译，未运行（Java）：

```text
record Field(String form, String name, String type) {}

interface FieldHandler {
    boolean supports(Field f);                 // 只看 f
    Object value(Field f, Map<String, String> request);
}

final class Handlers {
    private final List<FieldHandler> chain;
    private final Map<Field, FieldHandler> cache = new ConcurrentHashMap<>();

    Handlers(List<FieldHandler> ordered, List<Field> knownFields) {
        this.chain = List.copyOf(ordered);
        knownFields.forEach(this::pick);       // 启动时查漏
    }
    private FieldHandler pick(Field f) {
        return cache.computeIfAbsent(f, key -> chain.stream()
                .filter(h -> h.supports(key)).findFirst()
                .orElseThrow(() -> new IllegalStateException("无人处理 " + key)));
    }
    Object value(Field f, Map<String, String> request) {
        return pick(f).value(f, request);
    }
}
```

和规格卡不一样的地方：

- 判定和处理拆成两个方法，规格卡是一个函数三种回答。
- 多了认领结果缓存。
- 重叠的认领条件没有检查。
