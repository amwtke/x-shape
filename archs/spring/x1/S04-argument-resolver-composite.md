# 先问谁支持再处理，并记住结果（HandlerMethodArgumentResolverComposite）

[← 返回](README.md) · [规格卡](../../../shapes/S04-claim-chain.md) · 实例 [`Z19-16`](cases/Z19-16.md)（合并项，本页用 spring-web 版），贴合 · [直接看「照着写」](#照着写)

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

### 规则

1. 判定方法是纯函数：只看缓存键里的东西，同样输入永远同样回答。检查：`supports` 只读参数。
2. 判定里不做读写、不抛异常；出错的事放到处理方法里。检查：`supports` 里没有外部调用。
3. 顺序在一处装配：专用的在前，兜底的最后；装配后不可改。检查：链是不可变列表。
4. 启动时把所有已知字段过一遍，没人认领就启动失败。检查：加一个无人认领的字段时启动报错。
5. 每个处理器在启动检查里至少认领到一个字段，否则说明被前面的挡住了。检查：同上，启动报错。
6. 结果带上是谁认领的；无人认领要计数。检查：返回值里有处理器名，计数可读。
7. 只缓存认领成功的结果；链要改就整个重建。检查：没有往链里追加的方法。

### 骨架

示意，已编译，未运行（Java 21）。

<!-- skel -->
```java
import java.util.*;
import java.util.concurrent.*;
import java.util.concurrent.atomic.LongAdder;

record Field(String form, String name, String type) {}

interface FieldHandler {
    String name();
    // 规则 1、规则 2：只看字段定义，无副作用，不抛异常
    boolean supports(Field f);
    Object value(Field f, Map<String, String> request);
}

record Resolved(Object value, String claimedBy) {}

final class Handlers {
    private final List<FieldHandler> chain;
    private final Map<Field, FieldHandler> cache = new ConcurrentHashMap<>();
    final LongAdder unclaimed = new LongAdder();

    Handlers(List<FieldHandler> ordered, List<Field> knownFields) {
        // 规则 3、规则 7：拷成不可变列表，没有追加方法
        this.chain = List.copyOf(ordered);
        if (chain.isEmpty()) throw new IllegalStateException("处理器为空");
        // 规则 6：名字就是认领者记录，重名会让下面的遮挡检查漏报
        if (chain.stream().map(FieldHandler::name).distinct().count() != chain.size()) {
            throw new IllegalStateException("处理器重名");
        }
        Set<String> winners = new HashSet<>();
        // 规则 4：启动时查漏
        for (Field f : knownFields) winners.add(pick(f).name());
        // 规则 5：没赢过任何字段的处理器是配错了
        for (FieldHandler h : chain) {
            if (!winners.contains(h.name())) throw new IllegalStateException("处理器从未认领 " + h.name());
        }
    }

    private FieldHandler pick(Field f) {
        // 规则 7：返回 null 时 computeIfAbsent 不缓存
        FieldHandler h = cache.computeIfAbsent(f,
                key -> chain.stream().filter(c -> c.supports(key)).findFirst().orElse(null));
        if (h == null) {
            // 规则 6：无人认领计数
            unclaimed.increment();
            throw new IllegalStateException("无人处理 " + f);
        }
        return h;
    }

    Resolved resolve(Field f, Map<String, String> request) {
        FieldHandler h = pick(f);
        // 规则 6：带上认领者
        return new Resolved(h.value(f, request), h.name());
    }
}

final class AmountHandler implements FieldHandler {
    public String name() { return "amount"; }
    public boolean supports(Field f) { return f.type().equals("amount"); }
    public Object value(Field f, Map<String, String> request) {
        String raw = request.get(f.name());
        if (raw == null) throw new IllegalArgumentException("缺金额 " + f.name());
        return new java.math.BigDecimal(raw);
    }
}

final class TextHandler implements FieldHandler {
    public String name() { return "text"; }
    public boolean supports(Field f) { return f.type().equals("text"); }
    public Object value(Field f, Map<String, String> request) {
        return request.getOrDefault(f.name(), "");
    }
}

final class ApprovalService {
    private final Handlers handlers;
    private final List<Field> fields;
    ApprovalService(Handlers handlers, List<Field> fields) { this.handlers = handlers; this.fields = fields; }

    Map<String, Object> read(Map<String, String> request) {
        Objects.requireNonNull(request, "request");
        Map<String, Object> form = new LinkedHashMap<>();
        for (Field f : fields) form.put(f.name(), handlers.resolve(f, request).value());
        return form;            // 全部取到值以后，调用方再开事务写审批单
    }
}

final class App {
    static ApprovalService wire() {
        List<Field> fields = List.of(new Field("expense", "amount", "amount"), new Field("expense", "reason", "text"));
        // 规则 3：顺序只写在这里
        Handlers handlers = new Handlers(List.of(new AmountHandler(), new TextHandler()), fields);
        return new ApprovalService(handlers, fields);
    }
}
```

### 边界情况

- 空输入或 null：链为空启动失败；请求为 null 报错；缺必填值由处理器报错。
- 重复或重入：取值只读，重复调用结果相同。
- 并发：链不可变，缓存是并发表。处理器要无状态。
- 失败或超时后结果不明：处理器抛错就整单失败，还没写任何东西。
- 数量或时间上限：缓存按字段定义增长。字段定义来自用户输入、数量无界时，骨架没有处理，业务里要限定或不缓存。
- 长时间运行：表单定义改了要重建 `Handlers`。

### 和规格卡不一样的地方

- 规格卡要求一个函数三种回答，不用布尔。这里照本页：判定单独拆出来，才能缓存结果、启动时查漏。「认领了但内容坏」由 `value` 抛异常。
- 规格卡要求重叠的候选写明排前面的原因。业务代码听规格卡：骨架只能查出完全被挡住的处理器，部分重叠要在装配处写注释和测试。
- 认领者记录和无人认领计数，框架没有；业务代码听规格卡，骨架里已加。
