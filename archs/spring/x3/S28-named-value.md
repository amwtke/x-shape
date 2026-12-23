# 参数上声明名字、必填、默认值，通用代码统一取值校验（AbstractNamedValueArgumentResolver）

[← 返回](README.md) · [规格卡](../../../shapes/S28-declarative-field-table.md) · 实例 [`Z26-16`](cases/Z26-16.md)、[`Z24-09`](cases/Z24-09.md)，贴合 · [直接看「照着写」](#照着写)

## 什么时候照它写

很多入口的取参逻辑一样：取值、补默认、查必填、转类型。只想在每个字段上声明差异。
业务例子：订单查询接口的 `page`（默认 1）、`status`（可选）、`merchantId`（必填）。
出站方向（声明式 HTTP 客户端把参数写进请求头、路径）用同一套声明，见 `Z24-09` 卡。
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

读法：非必填又没默认值时，`boolean` 缺了给 `false`，其它基本类型抛 `IllegalStateException`（`handleNullValue`）。必填的（注解默认就是必填）缺了先报缺失。写了默认值，`required` 就不起作用。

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

Servlet 那份多一步：类型转换后变成 `null` 的必填参数再报缺失（见 `Z26-16` 卡）。

拦不住的几种：

- 传了空串、又没有默认值：走的是「取到了」这条路（第 103 行只在有默认值时替换）。必填的 `String` 会收到 `""`。`Integer`、`Long` 这类包装类型的空串被默认转换转成 `null`，再落到「取不到」那条路，必填就报缺失；`int` 这类基本类型直接报类型不匹配（读 `StringToNumberConverterFactory`、`TypeConverterDelegate` 得出，没有运行；自己注册了转换器的另说）。
- 名字拼错且非必填：永远是空或默认值，没有提示。
- 客户端多传的参数没人管。

## 照着写

### 规则

1. 每个参数在字段表里恰好一行：名字、类型、必填、默认值、范围。业务代码只拿校验过的值，不碰原始字符串。检查：业务方法里没有 `parseInt` 和判空取参。
2. 空串和纯空白按「没传」处理（框架里没有默认值时，空串会当成值交给业务）。检查：必填字段传 `""` 报缺失。
3. 默认值走同样的解析和范围校验，启动时就试一遍。检查：默认值写成 0，启动失败。
4. 必填和默认值不能同时写（框架里写了默认值，必填静默失效）。检查：这样的行启动失败。
5. 不认识的参数、同一参数传多次，都拒绝并点名（框架对前者不管）。检查：传 `pgae=2` 报错。
6. 字段名不重复，表建好不能改。检查：重名启动失败。
7. 错误带字段名和原因，一次收齐再返回。检查：两个字段都错，回两条。
8. 跨字段条件写在解析之后的一处，不塞进单个字段。检查：起止时间比较只出现一次。

### 骨架

示意，已编译，未运行（Java 21）。

<!-- skel -->
```java
import java.time.*;
import java.util.*;
import java.util.function.*;

record Field<T>(String name, Class<T> type, boolean required, String def,
                String expect, Function<String, T> parse) {
    Field {
        // 规则 4：必填和默认值二选一
        if (required && def != null) throw new IllegalStateException("必填又带默认值: " + name);
        // 规则 3：默认值启动时过一遍同样的解析和范围
        if (def != null) parse.apply(def);
    }
}
record FieldError(String field, String reason) {}
class BadInput extends RuntimeException {
    final List<FieldError> errors;
    BadInput(List<FieldError> errors) { super(errors.toString()); this.errors = List.copyOf(errors); }
}
final class Values {
    private final Map<Field<?>, Object> map;
    Values(Map<Field<?>, Object> map) { this.map = Map.copyOf(map); }
    <T> Optional<T> get(Field<T> f) { return Optional.ofNullable(f.type().cast(map.get(f))); }
}

final class FieldTable {
    private final Map<String, Field<?>> fields = new LinkedHashMap<>();

    // 规则 6：重名启动失败，之后没有任何增删方法
    FieldTable(List<Field<?>> list) {
        for (Field<?> f : list)
            if (fields.put(f.name(), f) != null) throw new IllegalStateException("字段重名: " + f.name());
    }

    // 规则 1：原始输入只在这里出现
    Values parse(Map<String, List<String>> raw) {
        Objects.requireNonNull(raw, "raw");
        List<FieldError> errors = new ArrayList<>();
        // 规则 5：未知参数点名拒绝
        for (String k : raw.keySet())
            if (!fields.containsKey(k)) errors.add(new FieldError(k, "未知参数"));
        Map<Field<?>, Object> out = new HashMap<>();
        for (Field<?> f : fields.values()) {
            List<String> given = raw.getOrDefault(f.name(), List.of());
            // 规则 5：传了多次也拒绝
            if (given.size() > 1) { errors.add(new FieldError(f.name(), "只能传一次")); continue; }
            String text = given.isEmpty() ? null : given.getFirst();
            // 规则 2：空白当没传
            if (text == null || text.isBlank()) text = f.def();
            if (text == null) {
                if (f.required()) errors.add(new FieldError(f.name(), "缺少，应为" + f.expect()));
                continue;
            }
            try {
                out.put(f, f.parse().apply(text.strip()));
            } catch (RuntimeException e) {
                errors.add(new FieldError(f.name(), "不合法，应为" + f.expect()));
            }
        }
        // 规则 7：全部收齐再抛
        if (!errors.isEmpty()) throw new BadInput(errors);
        return new Values(out);
    }
}

final class OrderQueryFields {   // 装配：清单只在这里
    static final Field<String> MERCHANT = new Field<>("merchantId", String.class, true, null,
            "1 到 32 个字符", s -> check(s, s.length() <= 32));
    static final Field<Integer> PAGE = new Field<>("page", Integer.class, false, "1",
            "从 1 到 10000 的整数", s -> { int n = Integer.parseInt(s); return check(n, n >= 1 && n <= 10_000); });
    static final Field<LocalDate> FROM = new Field<>("from", LocalDate.class, false, null,
            "yyyy-MM-dd", LocalDate::parse);
    static final Field<LocalDate> TO = new Field<>("to", LocalDate.class, false, null,
            "yyyy-MM-dd", LocalDate::parse);
    static final FieldTable TABLE = new FieldTable(List.of(MERCHANT, PAGE, FROM, TO));

    private static <T> T check(T v, boolean ok) {
        if (!ok) throw new IllegalArgumentException();
        return v;
    }
}
record OrderQuery(String merchantId, int page, Optional<LocalDate> from, Optional<LocalDate> to) {}
interface OrderRepository { List<String> search(OrderQuery q); }

final class OrderQueryService {   // 调用方：先校验，再查库
    private final OrderRepository repo;
    OrderQueryService(OrderRepository repo) { this.repo = repo; }

    List<String> search(Map<String, List<String>> params) {
        Values v = OrderQueryFields.TABLE.parse(params);
        OrderQuery q = new OrderQuery(v.get(OrderQueryFields.MERCHANT).orElseThrow(),
                v.get(OrderQueryFields.PAGE).orElseThrow(),
                v.get(OrderQueryFields.FROM), v.get(OrderQueryFields.TO));
        // 规则 8：跨字段检查只此一处
        if (q.from().isPresent() && q.to().isPresent() && q.from().get().isAfter(q.to().get()))
            throw new BadInput(List.of(new FieldError("from", "不能晚于 to")));
        return repo.search(q);
    }
}
```

### 边界情况

- 空输入或 null：整个参数表为 null 直接抛；参数值为空白按没传。
- 重复或重入：同名参数传多次拒绝。查询本身可重复调用。
- 并发：字段表建好只读，解析结果每次新建。
- 失败或超时后结果不明：解析没有副作用。查库超时由仓储层处理，骨架没有处理。
- 数量或时间上限：页码和长度有上限。参数个数、请求总大小要由网关限制，骨架没有处理。
- 长时间运行：不涉及，单次请求内完成。

### 和规格卡不一样的地方

- 框架把「行」写在各个方法参数上，没有一张可整体检查的表。**听规格卡**：一个接口一张表，启动时查重名和默认值。
- 框架对未知参数不管。**听规格卡**：默认拒绝；要兼容老客户端就在表上显式写「忽略并记日志」。
- 项目本来就用 Spring MVC 或 WebFlux，只有两三个参数，没有数据字典，也不要求拒绝未知字段、逐字段收齐报错时，**这里照本页**直接写 `@RequestParam`，理由是规格卡第 1 节要字段表的那几种情形一个都没出现。必填的字符串要自己判空白。上面任一要求出现，听规格卡。
