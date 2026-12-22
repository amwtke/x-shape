# 各处来的配置统一成按键取值（PropertySource）

[← 返回](README.md) · [规格卡](../../../shapes/S07-neutral-ir.md) · 实例 `Z11-01`，贴合

## 什么时候照它写

同一类数据来自好几个地方，写法各不相同，核心逻辑只想问一句「这个键是多少」。业务例子：审批流的超时时长，可能来自租户配置表、部门默认值、系统默认值，每处的键名写法都不一样。
什么时候别用：只有一个来源时别用。要拿整份结构化对象、要做跨字段校验时也别用，这个接口一次只给一个键。

## 框架固定的流程

解析器按列表顺序逐个问来源，第一个给出非 `null` 的就算数，后面的不再问。找到以后才做占位符替换和类型转换。

<!-- src: spring-core/src/main/java/org/springframework/core/env/PropertySourcesPropertyResolver.java:62-84 -->
```java
protected <T> @Nullable T getProperty(String key, Class<T> targetValueType, boolean resolveNestedPlaceholders) {
	if (this.propertySources != null) {
		for (PropertySource<?> propertySource : this.propertySources) {
			if (logger.isTraceEnabled()) {
				logger.trace("Searching for key '" + key + "' in PropertySource '" +
						propertySource.getName() + "'");
			}
			Object value = propertySource.getProperty(key);
			if (value != null) {
				if (resolveNestedPlaceholders) {
					if (value instanceof String string) {
						value = resolveNestedPlaceholders(string);
					}
					else if ((value instanceof CharSequence cs) && (String.class.equals(targetValueType) ||
							CharSequence.class.equals(targetValueType))) {
						value = resolveNestedPlaceholders(cs.toString());
					}
				}
				logKeyFound(key, propertySource, value);
				return convertValueIfNecessary(value, targetValueType);
			}
		}
	}
```

中间表示就是「名字 + `getProperty(键)`」。`null` 的意思是「我没有」，会继续问下一个。

## 实现者写什么

每个来源在自己里面抹平差异。环境变量不能带 `.` 和 `-`，于是换成 `_`，再试一遍大写。解析器完全不知道这件事。

<!-- src: spring-core/src/main/java/org/springframework/core/env/SystemEnvironmentPropertySource.java:96-109 -->
```java
protected final String resolvePropertyName(String name) {
	Assert.notNull(name, "Property name must not be null");
	String resolvedName = checkPropertyName(name);
	if (resolvedName != null) {
		return resolvedName;
	}
	String uppercasedName = name.toUpperCase(Locale.ROOT);
	if (!name.equals(uppercasedName)) {
		resolvedName = checkPropertyName(uppercasedName);
		if (resolvedName != null) {
			return resolvedName;
		}
	}
	return name;
```

命令行参数同一个选项可以给多次。基类把它们拼成一个逗号分隔的字符串，子类只回答「这个选项有哪些值」。

<!-- src: spring-core/src/main/java/org/springframework/core/env/CommandLinePropertySource.java:257-275 -->
```java
@Override
public final @Nullable String getProperty(String name) {
	if (this.nonOptionArgsPropertyName.equals(name)) {
		Collection<String> nonOptionArguments = getNonOptionArgs();
		if (nonOptionArguments.isEmpty()) {
			return null;
		}
		else {
			return StringUtils.collectionToCommaDelimitedString(nonOptionArguments);
		}
	}
	Collection<String> optionValues = getOptionValues(name);
	if (optionValues == null) {
		return null;
	}
	else {
		return StringUtils.collectionToCommaDelimitedString(optionValues);
	}
}
```

由此推出（从代码看）：`--debug` 不带值时，值列表是空的而不是 `null`，取到的是空串。空串不是「没有」，后面的来源不会再被问。

## 写错了谁来拦

编译器要求实现 `getProperty`。构造器只查名字和数据对象：

<!-- src: spring-core/src/main/java/org/springframework/core/env/PropertySource.java:65-70 -->
```java
public PropertySource(String name, T source) {
	Assert.hasText(name, "Property source name must contain at least one character");
	Assert.notNull(source, "Property source must not be null");
	this.name = name;
	this.source = source;
}
```

来源的相等性只看名字：

<!-- src: spring-core/src/main/java/org/springframework/core/env/PropertySource.java:128-132 -->
```java
@Override
public boolean equals(@Nullable Object other) {
	return (this == other || (other instanceof PropertySource<?> that &&
			ObjectUtils.nullSafeEquals(getName(), that.getName())));
}
```

于是有一个静默的坑：往列表里加一个同名来源，旧的先被删掉，不报错。

<!-- src: spring-core/src/main/java/org/springframework/core/env/MutablePropertySources.java:102-107 -->
```java
public void addLast(PropertySource<?> propertySource) {
	synchronized (this.propertySourceList) {
		removeIfPresent(propertySource);
		this.propertySourceList.add(propertySource);
	}
}
```

另外几个没人拦的地方：

- `CompositePropertySource` 内部用 `Set` 存子来源。用 `addPropertySource` 再加一个同名的，**保留旧的，丢掉新的**（`CompositePropertySource.java:95-97`）。和上面的列表正好相反。
- `CompositePropertySource` 列键时，只要有一个子来源不可列举，就抛 `IllegalStateException`（`:77-80`）。
- `MapPropertySource` 里键存在、值是 `null`：`containsProperty` 说有，`getProperty` 返回 `null`，解析时会落到下一个来源。
- 优先级只由在列表里的位置决定。两个来源有同一个键，后面的那个被盖住，只在 debug 日志里能看出取的是谁。

## 照着写

1. 核心代码只依赖「名字 + 按键取值」这一个接口。检查：核心里没有 `instanceof` 某个具体来源。
2. 键名写法的差异在适配器里转。检查：调用方传的永远是同一种写法。
3. 「没有」只用 `null` 表示，空串是有效值。检查：每个适配器有一条「键不存在返回 `null`」的测试。
4. 来源名全局唯一。组装时遇到重名直接抛错，不要学框架那样静默替换或丢弃。
5. 优先级在一个地方按固定顺序组装，不要各模块自己往里插。

示意，已编译，未运行（Java）：

```text
interface ConfigSource {
    String name();
    String get(String key);              // 没有就返回 null
}
final class TenantSource implements ConfigSource {
    private final Map<String, String> rows;
    TenantSource(Map<String, String> rows) { this.rows = Objects.requireNonNull(rows); }
    public String name() { return "tenant"; }
    public String get(String key) {      // 表里用大写下划线，在这里转
        return rows.get(key.toUpperCase(Locale.ROOT).replace('.', '_'));
    }
}
final class Config {
    private final Map<String, ConfigSource> sources = new LinkedHashMap<>();
    Config(List<ConfigSource> ordered) { // 顺序即优先级
        for (ConfigSource s : ordered)
            if (sources.put(s.name(), s) != null)
                throw new IllegalStateException("来源重名: " + s.name());
    }
    String require(String key) {
        for (ConfigSource s : sources.values()) {
            String v = s.get(key);
            if (v != null) return v;
        }
        throw new IllegalStateException("缺少配置: " + key);
    }
}
```

和规格卡不一样的地方：

- 这里只有来源一侧的翻译。去向只有一个（解析器），没有多个后端。
- 没有「表达不了就带原因拒绝」这一步。表示太薄，一个键一个值，装不下的东西适配器只能自己拼（如逗号分隔）。
- 翻译是取值时现查的视图，不是先拷出一份中间数据。
