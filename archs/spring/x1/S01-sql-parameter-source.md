# 用接口表接不同来源的参数（SqlParameterSource）

[← 返回](README.md) · [规格卡](../../../shapes/S01-ops-table.md) · 实例 `Z15-16`，贴合 · [直接看「照着写」](#照着写)

## 什么时候照它写

同一套流程要从不同形状的数据里按名字取值。流程归引擎，数据源只回答「有没有」和「是什么」。
业务例子：对账单模板要填字段，值可能来自订单对象、支付回调的 Map、审批表单。
什么时候别用：数据只有一种形状时，直接传对象就行。

## 框架固定的流程

接口里两个方法必填，类型信息有缺省实现。

<!-- src: spring-jdbc/src/main/java/org/springframework/jdbc/core/namedparam/SqlParameterSource.java:48-67 -->
```java
	boolean hasValue(String paramName);

	/**
	 * Return the parameter value for the requested named parameter.
	 * @param paramName the name of the parameter
	 * @return the value of the specified parameter
	 * @throws IllegalArgumentException if there is no value for the requested parameter
	 */
	@Nullable Object getValue(String paramName) throws IllegalArgumentException;

	/**
	 * Determine the SQL type for the specified named parameter.
	 * @param paramName the name of the parameter
	 * @return the SQL type of the specified parameter,
	 * or {@code TYPE_UNKNOWN} if not known
	 * @see #TYPE_UNKNOWN
	 */
	default int getSqlType(String paramName) {
		return TYPE_UNKNOWN;
	}
```

引擎按 SQL 里的参数名逐个取值。取值抛 `IllegalArgumentException`，就翻成数据访问异常。

<!-- src: spring-jdbc/src/main/java/org/springframework/jdbc/core/namedparam/NamedParameterUtils.java:351-370 -->
```java
		List<String> paramNames = parsedSql.parameterNames;
		for (int i = 0; i < paramNames.size(); i++) {
			String paramName = paramNames.get(i);
			try {
				Object paramValue = paramSource.getValue(paramName);
				if (paramValue instanceof SqlParameterValue) {
					paramArray[i] = paramValue;
				}
				else {
					SqlParameter param = findParameter(declaredParams, paramName, i);
					paramArray[i] = (param != null ? new SqlParameterValue(param, paramValue) :
							SqlParameterSourceUtils.getTypedValue(paramSource, paramName));
				}
			}
			catch (IllegalArgumentException ex) {
				throw new InvalidDataAccessApiUsageException(
						"No value supplied for the SQL parameter '" + paramName + "': " + ex.getMessage());
			}
		}
		return paramArray;
```

注意：这之前还有一步，按 `hasValue` 决定写几个 `?`。集合值会展开成多个。

<!-- src: spring-jdbc/src/main/java/org/springframework/jdbc/core/namedparam/NamedParameterUtils.java:291-297 -->
```java
			if (paramSource != null && paramSource.hasValue(paramName)) {
				Object value = paramSource.getValue(paramName);
				if (value instanceof SqlParameterValue sqlParameterValue) {
					value = sqlParameterValue.getValue();
				}
				if (value instanceof Iterable<?> iterable) {
					int k = 0;
```

## 实现者写什么

框架自带的 Map 版本。缺键时抛异常，不返回 null。

<!-- src: spring-jdbc/src/main/java/org/springframework/jdbc/core/namedparam/MapSqlParameterSource.java:170-181 -->
```java
	@Override
	public boolean hasValue(String paramName) {
		return this.values.containsKey(paramName);
	}

	@Override
	public @Nullable Object getValue(String paramName) {
		if (!hasValue(paramName)) {
			throw new IllegalArgumentException("No value registered for key '" + paramName + "'");
		}
		return this.values.get(paramName);
	}
```

## 写错了谁来拦

- 必填方法没写：编译器拦。
- 缺值且 `getValue` 抛 `IllegalArgumentException`：上面的循环拦。
- 缺值但 `getValue` 返回 null：**没人拦**，直接绑成 NULL。
- 命名参数和 `?` 混用：运行时抛错。

<!-- src: spring-jdbc/src/main/java/org/springframework/jdbc/core/namedparam/NamedParameterUtils.java:344-350 -->
```java
		if (parsedSql.getNamedParameterCount() > 0 && parsedSql.getUnnamedParameterCount() > 0) {
			throw new InvalidDataAccessApiUsageException(
					"Not allowed to mix named and traditional ? placeholders. You have " +
					parsedSql.getNamedParameterCount() + " named parameter(s) and " +
					parsedSql.getUnnamedParameterCount() + " traditional placeholder(s) in statement: " +
					parsedSql.originalSql);
		}
```

两个静默的坑：

- `hasValue` 返回 false 而 `getValue` 给了集合：占位符按一个写，和实际值对不上。报错位置离原因很远（后半句是推断）。
- 批量更新只用第一条数据生成 SQL。各条的 `IN` 列表长度不同就会错。

<!-- src: spring-jdbc/src/main/java/org/springframework/jdbc/core/namedparam/NamedParameterJdbcTemplate.java:402-404 -->
```java
		ParsedSql parsedSql = getParsedSql(sql);
		SqlParameterSource paramSource = batchArgs[0];
		PreparedStatementCreatorFactory pscf = getPreparedStatementCreatorFactory(parsedSql, paramSource);
```

## 照着写

### 规则

1. 缺值抛约定的那一种异常，不返回 null；null 只表示「值就是空」。检查：取一个没有的名字，测试期望异常。
2. `has` 和 `get` 一致：true 时能取到，false 时取值抛异常。检查：对每个实现逐个参数名核对。
3. 引擎先把需要的值全部取齐，再做发送、落库这类事。检查：缺一个值时下游一次也没被调。
4. 可选能力写成接口的 `default` 方法，缺省值表示「不知道」，不强迫每个实现都填。检查：最简单的实现只写两个方法。
5. 模板要哪些名字在启动时解析出来，花括号写错、名字不在允许清单里，启动就报。检查：模板里写 `{ a}` 或 `{amout}` 启动失败。
6. 引擎里不按实现的类型分支。检查：引擎类里没有 `instanceof MapSource` 这类判断。
7. 拿它拼批量 SQL 的 `IN` 列表时，同一个名字在各条里的集合长度要一致，不一致就分批。检查：有长度不同的测试。（不在骨架里）

### 骨架

示意，已编译，未运行（Java 21）。

<!-- skel -->
```java
import java.util.*;
import java.util.regex.*;

interface ValueSource {
    boolean has(String name);
    Object get(String name);                              // 没有就抛 IllegalArgumentException
    // 规则 4：可选能力给缺省，"" 表示不知道单位
    default String unitOf(String name) { return ""; }
}

final class MapSource implements ValueSource {
    private final Map<String, Object> values;
    MapSource(Map<String, ?> values) { this.values = new HashMap<>(values); }
    // 规则 2：两个方法读同一张表
    public boolean has(String n) { return values.containsKey(n); }
    public Object get(String n) {
        // 规则 1：缺值抛异常；键在、值为 null 才返回 null
        if (!has(n)) throw new IllegalArgumentException("缺参数 " + n);
        return values.get(n);
    }
}

record Order(String id, long amountFen, String buyer) {}

final class OrderSource implements ValueSource {
    private final Order order;
    OrderSource(Order order) { this.order = Objects.requireNonNull(order); }
    public boolean has(String n) { return Set.of("id", "amount", "buyer").contains(n); }
    public Object get(String n) {
        return switch (n) {
            case "id" -> order.id();
            case "amount" -> order.amountFen();
            case "buyer" -> order.buyer();
            default -> throw new IllegalArgumentException("订单没有 " + n);
        };
    }
    @Override public String unitOf(String n) { return n.equals("amount") ? "分" : ""; }
}

/** 流程归引擎：它只认 ValueSource。 */
final class Template {
    private static final Pattern SLOT = Pattern.compile("\\{([a-z]+)}");
    private final String text;
    private final List<String> names = new ArrayList<>();

    Template(String text, Set<String> allowed) {
        this.text = text;
        // 规则 5：构造时解析占位符，剩下的花括号就是写错了
        Matcher m = SLOT.matcher(text);
        while (m.find()) {
            if (!allowed.contains(m.group(1))) throw new IllegalStateException("没有这个字段 " + m.group(1));
            names.add(m.group(1));
        }
        if (SLOT.matcher(text).replaceAll("").matches("(?s).*[{}].*"))
            throw new IllegalStateException("模板占位符写错 " + text);
    }

    String render(ValueSource src) {
        Map<String, String> values = new HashMap<>();
        // 规则 3：先全部取齐，缺任何一个在这里就抛
        // 规则 6：不看 src 是哪个类
        for (String n : names) values.put(n, String.valueOf(src.get(n)) + src.unitOf(n));
        return SLOT.matcher(text).replaceAll(r -> Matcher.quoteReplacement(values.get(r.group(1))));
    }
}

interface Mailer { void send(String to, String body); }

final class StatementService {
    private final Template template;
    private final Mailer mailer;
    StatementService(Template template, Mailer mailer) { this.template = template; this.mailer = mailer; }

    void send(String to, ValueSource source) {
        String body = template.render(source);            // 规则 3：渲染成功才发
        mailer.send(to, body);
    }
}

final class Wiring {
    static StatementService statements(Mailer mailer) {
        return new StatementService(new Template("订单 {id}，买家 {buyer}，金额 {amount}",
                Set.of("id", "buyer", "amount")), mailer);
    }
}
```

调用方按手上是什么数据选实现：订单对象传 `new OrderSource(order)`，支付回调传 `new MapSource(body)`。

### 边界情况

- 空输入或 null：值为 null 照样渲染成 `null`；业务上不允许空值要在模板前校验，骨架没有处理。
- 重复或重入：同名占位符出现两次取同一个值；渲染没有副作用。
- 并发：`Template` 构造后只读；`MapSource` 复制了一份，每次请求现建。
- 失败或结果不明：缺值在发送前抛。发送超时后是否已发不明，业务里要按订单号去重。
- 数量或时间上限：不涉及：一次渲染一份，占位符个数由模板定。
- 长时间运行：不涉及：没有缓存和常驻状态。

### 和规格卡不一样的地方

- 没有登记步骤，实现对象每次调用时直接传进来，所以也没有登记时校验。这里照本页：数据来源是每次请求才有的。
- 没有能力位和私有数据区，可选项只靠接口缺省方法。业务代码照本页即可。
- 框架里缺值返回 null 会被静默当成 NULL 绑定。业务代码听本页：缺失必须显式报错（规则 1）。
