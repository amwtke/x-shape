# 参数上声明名字、必填、默认值，通用代码统一取值校验（AbstractNamedValueArgumentResolver）

[← 返回](README.md) · [规格卡](../../../shapes/S28-declarative-field-table.md) · 实例 `Z26-16`，贴合

## 什么时候照它写

很多入口的取参逻辑一样：取值、补默认、查必填、转类型。只想在每个字段上声明差异。
业务例子：订单查询接口的 `page`（默认 1）、`status`（可选）、`merchantId`（必填）。
别什么时候用：校验要跨字段（起止时间先后）时，这张表表达不了，另写整体校验。

## 框架固定的流程

读声明、解析名字、取值、空串换默认、转类型。取不到走另一条路。

<!-- src: spring-webflux/src/main/java/org/springframework/web/reactive/result/method/annotation/AbstractNamedValueArgumentResolver.java:90-111 -->
```java
NamedValueInfo namedValueInfo = getNamedValueInfo(parameter);
MethodParameter nestedParameter = parameter.nestedIfOptional();

Object resolvedName = resolveEmbeddedValuesAndExpressions(namedValueInfo.name);
if (resolvedName == null) {
	return Mono.error(new IllegalArgumentException(
			"Specified name must not resolve to null: [" + namedValueInfo.name + "]"));
}

Model model = bindingContext.getModel();

return resolveName(resolvedName.toString(), nestedParameter, exchange)
		.flatMap(arg -> {
			if ("".equals(arg) && namedValueInfo.defaultValue != null) {
				arg = resolveEmbeddedValuesAndExpressions(namedValueInfo.defaultValue);
			}
			arg = applyConversion(arg, namedValueInfo, parameter, bindingContext, exchange);
			handleResolvedValue(arg, namedValueInfo.name, parameter, model, exchange);
			return Mono.justOrEmpty(arg);
		})
		.switchIfEmpty(getDefaultValue(
				namedValueInfo, resolvedName.toString(), parameter, bindingContext, model, exchange));
```

取不到时：有默认值就用默认值，否则查必填。

<!-- src: spring-webflux/src/main/java/org/springframework/web/reactive/result/method/annotation/AbstractNamedValueArgumentResolver.java:218-226 -->
```java
if (namedValueInfo.defaultValue != null) {
	value = resolveEmbeddedValuesAndExpressions(namedValueInfo.defaultValue);
}
else if (namedValueInfo.required && !parameter.isOptional()) {
	handleMissingValue(resolvedName, parameter, exchange);
}
if (!hasDefaultValue) {
	value = handleNullValue(resolvedName, value, parameter.getNestedParameterType());
}
```

读法：`boolean` 缺了给 `false`；其它基本类型缺了且非必填，抛 `IllegalStateException`（`handleNullValue`）。写了默认值，`required` 就不起作用。

## 实现者写什么

接一种新来源主要写三件事：认哪些参数（`supportsParameter`）、把注解读成一行声明、按名字取原始值。下面是请求头实现的后两件。

<!-- src: spring-webflux/src/main/java/org/springframework/web/reactive/result/method/annotation/RequestHeaderMethodArgumentResolver.java:64-79 -->
```java
@Override
protected NamedValueInfo createNamedValueInfo(MethodParameter parameter) {
	RequestHeader ann = parameter.getParameterAnnotation(RequestHeader.class);
	Assert.state(ann != null, "No RequestHeader annotation");
	return new RequestHeaderNamedValueInfo(ann);
}

@Override
protected @Nullable Object resolveNamedValue(String name, MethodParameter parameter, ServerWebExchange exchange) {
	List<String> headerValues = exchange.getRequest().getHeaders().get(name);
	Object result = null;
	if (headerValues != null) {
		result = (headerValues.size() == 1 ? headerValues.get(0) : headerValues);
	}
	return result;
}
```

## 写错了谁来拦

没写名字、编译又没带 `-parameters`：抛 `IllegalArgumentException`。

<!-- src: spring-webflux/src/main/java/org/springframework/web/reactive/result/method/annotation/AbstractNamedValueArgumentResolver.java:142-150 -->
```java
if (info.name.isEmpty()) {
	name = parameter.getParameterName();
	if (name == null) {
		throw new IllegalArgumentException("""
				Name for argument of type [%s] not specified, and parameter name information not \
				available via reflection. Ensure that the compiler uses the '-parameters' flag."""
					.formatted(parameter.getNestedParameterType().getName()));
	}
}
```

类型转换失败变成输入错误：

<!-- src: spring-webflux/src/main/java/org/springframework/web/reactive/result/method/annotation/AbstractNamedValueArgumentResolver.java:195-204 -->
```java
try {
	value = binder.convertIfNecessary(value, parameterType, parameter);
}
catch (ConversionNotSupportedException ex) {
	throw new ServerErrorException("Conversion not supported.", parameter, ex);
}
catch (TypeMismatchException ex) {
	ex.initPropertyName(namedValueInfo.name);
	throw new ServerWebInputException("Type mismatch.", parameter, ex);
}
```

缺必填抛 `MissingRequestValueException`；路径变量缺失按服务端错误处理。这些都在处理请求时才发现，启动时不查。

拦不住的几种：

- 传了空串、又没有默认值：走的是「取到了」这条路（第 103 行只在有默认值时替换）。必填的 `String` 会收到 `""`。数字类空串会转成 `null`，再落到「取不到」那条路（推断）。
- 名字拼错且非必填：永远是空或默认值，没有提示。
- 客户端多传的参数没人管。

## 照着写

规则：

1. 每个字段一行：名字、类型、必填、默认值。业务代码不再自己取参和判空。
2. 明确空串算缺失还是算值，并写测试。
3. 默认值也要经过同样的类型转换和范围校验。
4. 有默认值就不要再标必填。
5. 报错带上字段名和原因；未知字段拒绝或记日志，不静默。

示意，已编译，未运行（Java）：

```text
record Field<T>(String name, boolean required, String def, Function<String, T> parse) {}

final class Args {
    static void rejectUnknown(Set<String> known, Map<String, String> in) {
        for (String k : in.keySet())
            if (!known.contains(k)) throw new IllegalArgumentException("未知参数 " + k);
    }
    static <T> T read(Field<T> f, Map<String, String> in) {
        String raw = in.get(f.name());
        if (raw == null || raw.isBlank()) raw = f.def();     // 空串按缺失处理
        if (raw == null) {
            if (f.required()) throw new IllegalArgumentException("缺少参数 " + f.name());
            return null;
        }
        try {
            return f.parse().apply(raw);
        } catch (RuntimeException e) {
            throw new IllegalArgumentException("参数格式错误 " + f.name() + "=" + raw, e);
        }
    }
}
final class OrderQuery {
    static final Field<Integer> PAGE = new Field<>("page", false, "1", s -> {
        int n = Integer.parseInt(s);
        if (n < 1) throw new IllegalArgumentException("页码从 1 起");
        return n;
    });
    static final Field<String> MERCHANT = new Field<>("merchantId", true, null, s -> s);
    static final Field<String> STATUS = new Field<>("status", false, null, s -> s);
}
```

和规格卡不一样的地方：

- 没有集中的一张表，「行」就写在用它的参数上。
- 不查未知字段。
- 同一张声明不在这条流程里反向导出成文档。
- Servlet 栈有一个对应的 `AbstractNamedValueMethodArgumentResolver`（本页只核对了响应式这份）。
