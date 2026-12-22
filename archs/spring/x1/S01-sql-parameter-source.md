# 用接口表接不同来源的参数（SqlParameterSource）

[← 返回](README.md) · [规格卡](../../../shapes/S01-ops-table.md) · 实例 `Z15-16`，贴合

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

1. 缺值必须抛异常，不许返回 null。null 只表示「值就是空」。
2. `hasValue` 和 `getValue` 要一致：true 时能取到，false 时取值抛异常。用测试逐个参数名核对。
3. 抛出的异常类型固定为引擎认的那一种（这里是 `IllegalArgumentException`）。
4. 可选能力写成接口缺省方法，缺省值表示「不知道」，不要强迫每个实现都填。
5. 批量处理时，各条数据的集合长度要一致；不一致就分批。

示意，已编译，未运行（Java）：

```text
interface ValueSource {
    boolean has(String name);
    Object get(String name);                  // 没有就抛 IllegalArgumentException
    default String typeOf(String name) { return null; }   // null = 不知道
}

final class MapSource implements ValueSource {
    private final Map<String, Object> values;
    MapSource(Map<String, Object> values) { this.values = values; }
    public boolean has(String n) { return values.containsKey(n); }
    public Object get(String n) {
        if (!has(n)) throw new IllegalArgumentException("缺参数 " + n);
        return values.get(n);
    }
}

final class Renderer {                        // 流程归引擎
    List<Object> bind(List<String> names, ValueSource src) {
        List<Object> out = new ArrayList<>();
        for (String n : names) out.add(src.get(n));
        return out;
    }
}
```

和规格卡不一样的地方：

- 没有登记步骤。实现对象每次调用时直接传进来，所以也没有登记时校验。
- 没有能力位和私有数据区。可选项只靠接口缺省方法。
