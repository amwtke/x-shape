# 各处来的配置统一成按键取值（PropertySource）

[← 返回](README.md) · [规格卡](../../../shapes/S07-neutral-ir.md) · 实例 `Z11-01`，贴合 · [直接看「照着写」](#照着写)

## 什么时候照它写

同一类数据来自好几个地方，写法各不相同，核心逻辑只想问一句「这个键是多少」。业务例子：审批流的超时时长，可能来自租户配置表、部门默认值、系统默认值，每处的键名写法都不一样。
什么时候别用：只有一个来源，或要拿整份结构化对象、做跨字段校验时（这个接口一次只给一个键）。各家是主动推报文、要收发的，改用[给每家包一层适配器](S07-provider-adapter.md)。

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

### 规则

1. 核心代码只依赖「名字 + 按键取值」这一个接口。检查：核心里没有 `instanceof` 某个具体来源。
2. 键名写法的差异在来源适配器里转。检查：调用方传的永远是同一种写法。
3. 「没有」只用 `null` 表示；空串是一个值，不往下一层落。检查：上层配了空串时报解析错误，而不是悄悄用默认值。
4. 来源名唯一，重名直接抛错，不静默替换也不丢弃。检查：放两个同名来源，构造失败。
5. 优先级只在装配这一处按固定顺序排好，之后不可改。检查：别处拿不到来源列表。
6. 启动时核对每个必填键在默认层有值且能解析。检查：默认层删一个键，启动失败。
7. 值解析不了就报错，报错里写键和来源名，不退到下一层。检查：错误信息里能看出是哪张表填错了。
8. 来源里不放键存在而值是 `null` 的条目。检查：装载时遇到 `null` 值就失败。

### 骨架

示意，已编译，未运行（Java 21）。

<!-- skel -->
```java
import java.time.Duration;
import java.time.format.DateTimeParseException;
import java.util.*;
import java.util.function.Function;

// 规则 1：核心只认这个接口
interface ConfigSource {
    String name();
    String get(String key);                  // 没有返回 null
}

// 租户表：键写成大写下划线，在这里转
final class TenantSource implements ConfigSource {
    private final Map<String, String> rows;
    TenantSource(Map<String, String> rows) {
        this.rows = Map.copyOf(rows);        // 规则 8：有 null 值直接抛异常
    }
    public String name() { return "tenant"; }
    public String get(String key) {          // 规则 2
        return rows.get(key.toUpperCase(Locale.ROOT).replace('.', '_'));
    }
}

// 部门表和系统默认值：键就是标准写法
final class MapSource implements ConfigSource {
    private final String name;
    private final Map<String, String> rows;
    MapSource(String name, Map<String, String> rows) {
        this.name = Objects.requireNonNull(name);
        this.rows = Map.copyOf(rows);        // 规则 8
    }
    public String name() { return name; }
    public String get(String key) { return rows.get(key); }
}

final class Config {
    private final List<ConfigSource> sources;    // 规则 5：私有、不可变

    Config(List<ConfigSource> ordered) {         // 顺序即优先级
        Set<String> names = new HashSet<>();
        for (ConfigSource s : ordered)
            if (!names.add(s.name()))            // 规则 4
                throw new IllegalStateException("来源重名: " + s.name());
        sources = List.copyOf(ordered);
    }

    <T> T require(String key, Function<String, T> parse) {
        for (ConfigSource s : sources) {
            String v = s.get(key);
            if (v == null) continue;             // 规则 3：只有 null 才往下问
            try {
                return parse.apply(v);
            } catch (DateTimeParseException | IllegalArgumentException e) {
                // 规则 7：不退到下一层
                throw new IllegalStateException("配置 " + key + " 在来源 " + s.name() + " 里写错了: '" + v + "'", e);
            }
        }
        throw new IllegalStateException("缺少配置: " + key);
    }
}

// 装配：固定 租户 > 部门 > 默认
final class ConfigFactory {
    static final String TIMEOUT = "approval.timeout";
    private final MapSource defaults;

    ConfigFactory(Map<String, String> defaultRows) {
        defaults = new MapSource("default", defaultRows);
        // 规则 6：启动时核对必填键
        new Config(List.of(defaults)).require(TIMEOUT, ConfigFactory::positive);
    }

    Config forTicket(Map<String, String> tenantRows, Map<String, String> deptRows) {
        return new Config(List.of(               // 规则 5
                new TenantSource(tenantRows),
                new MapSource("dept", deptRows),
                defaults));
    }

    static Duration positive(String text) {
        Duration d = Duration.parse(text);       // 形如 PT48H
        if (d.isZero() || d.isNegative()) throw new IllegalArgumentException("时长必须为正");
        return d;
    }
}

record Ticket(String id, String tenantId, String deptId, java.time.Instant submittedAt) {}

interface ConfigRows {
    Map<String, String> tenant(String tenantId);     // 没配返回空 Map
    Map<String, String> dept(String deptId);
}

final class ApprovalService {                        // 调用方
    private final ConfigFactory factory;
    private final ConfigRows rows;
    ApprovalService(ConfigFactory factory, ConfigRows rows) {
        this.factory = factory;
        this.rows = rows;
    }

    // 提交审批时算出截止时间并存下来，之后改配置不影响在途单
    java.time.Instant deadline(Ticket t) {
        Config c = factory.forTicket(rows.tenant(t.tenantId()), rows.dept(t.deptId()));
        return t.submittedAt().plus(c.require(ConfigFactory.TIMEOUT, ConfigFactory::positive));
    }
}
```

### 边界情况

- 空输入或 null：某层没配就传空 `Map`；传 `null` 当场抛异常。空串当作写错了，报错。
- 重复或重入：来源重名启动失败。取值只读，可以重入。
- 并发：`Config` 和来源都是拷贝出来的不可变对象，可以多线程读。
- 失败或超时后结果不明：读配置表失败由 `ConfigRows` 抛出，不退回默认值。超时设置在实现里。
- 上限：时长只查了为正，没有查最大值；业务里要按需要加。
- 长时间运行：`Config` 按单构造，是那一刻的快照。要缓存的话怎么失效，见 [X17](../x17/README.md)。

### 和规格卡不一样的地方

- 只有来源一侧的翻译，去向只有一个。业务代码听本页：没有第二个去向就不要造出口适配器。
- 没有「表达不了就带原因拒绝」这一步。框架对写错的值在类型转换时才报错。业务代码听规格卡：报错要带键和来源。
- 翻译是取值时现查的视图，不先拷成中间数据。规格卡要求规范对象不可变。业务代码听规格卡：骨架先把各来源的行拷成不可变快照。
