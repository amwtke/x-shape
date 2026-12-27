# 一个总缺省，逐项覆盖（OnEndpointElementCondition）

[← 返回](README.md) · [规格卡](../../../shapes/S50-layered-settings.md) · 实例 [`Z15-09`](cases/Z15-09.md)、[`Z18-03`](cases/Z18-03.md)，部分；[`Z16-06`](cases/Z16-06.md)，部分（它没有逐层回落，记在 [S05 例外表](../../../shapes/S05-quirk-table.md) 下） · [直接看「照着写」](#照着写)

## 什么时候照它写

一批同类的东西（通知渠道、风控检查项、状态码对应关系），大多数照一个总缺省，少数单独改：「全关只开两个」「全开只关一个」。
业务例子：下单流程有短信、邮件、风控若干检查项，各环境开的不一样。
什么时候别用：例外要换一整套实现时，见 [X01](../x1/README.md)；条件里带金额、时间这类随请求变的量时，用规则表（[构形页](../../../shapes/X03-table-driven.md) 的 S23）。

## 框架固定的流程

按元素开关：先看这一项自己有没有配，配了就用它。

<!-- src: module/spring-boot-actuator-autoconfigure/src/main/java/org/springframework/boot/actuate/autoconfigure/OnEndpointElementCondition.java:53-62 -->
```java
protected @Nullable ConditionOutcome getEndpointOutcome(ConditionContext context, String endpointName) {
	Environment environment = context.getEnvironment();
	String enabledProperty = this.prefix + endpointName + ".enabled";
	if (environment.containsProperty(enabledProperty)) {
		boolean match = environment.getProperty(enabledProperty, Boolean.class, true);
		return new ConditionOutcome(match, ConditionMessage.forCondition(this.annotationType)
			.because(this.prefix + endpointName + ".enabled is " + match));
	}
	return null;
}
```

没配才走总缺省。按名字配一批时，从全名开始一级级去掉最后一段往短找，都没有再看 `all`：

<!-- src: module/spring-boot-micrometer-observation/src/main/java/org/springframework/boot/micrometer/observation/autoconfigure/PropertiesObservationFilterPredicate.java:45-62 -->
```java
private static <T> T lookupWithFallbackToAll(Map<String, T> values, String name, T defaultValue) {
	if (values.isEmpty()) {
		return defaultValue;
	}
	return doLookup(values, name, () -> values.getOrDefault("all", defaultValue));
}

private static <T> T doLookup(Map<String, T> values, String name, Supplier<T> defaultValue) {
	while (StringUtils.hasLength(name)) {
		T result = values.get(name);
		if (result != null) {
			return result;
		}
		int lastDot = name.lastIndexOf('.');
		name = (lastDot != -1) ? name.substring(0, lastDot) : "";
	}
	return defaultValue.get();
}
```

指标过滤器（`PropertiesMeterFilter`）是同一个查法。

取值表（状态 → HTTP 码）要注意：使用者只要写了一行，内置表**整张被换掉**，不是合并。只写 `DEGRADED=200`，`DOWN` 就不再回 503 了。

<!-- src: module/spring-boot-health/src/main/java/org/springframework/boot/health/actuate/endpoint/HttpCodeStatusMapper.java:47-51 -->
```java
@SuppressWarnings("removal")
static HttpCodeStatusMapper of(@Nullable Map<String, Integer> mappings) {
	return CollectionUtils.isEmpty(mappings) ? SimpleHttpCodeStatusMapper.DEFAULT_MAPPINGS
			: new SimpleHttpCodeStatusMapper(mappings);
}
```

## 实现者写什么

每个元素声明名字；某一类元素可以声明「总缺省管不到我，只有点名才开」：

<!-- src: module/spring-boot-actuator-autoconfigure/src/main/java/org/springframework/boot/actuate/autoconfigure/info/OnEnabledInfoContributorCondition.java:26-34 -->
```java
@Override
protected ConditionOutcome getDefaultOutcome(ConditionContext context, AnnotationAttributes annotationAttributes) {
	InfoContributorFallback fallback = annotationAttributes.getEnum("fallback");
	if (fallback == InfoContributorFallback.DISABLE) {
		return new ConditionOutcome(false, ConditionMessage.forCondition(ConditionalOnEnabledInfoContributor.class)
			.because("management.info." + annotationAttributes.getString("value") + ".enabled is not true"));
	}
	return super.getDefaultOutcome(context, annotationAttributes);
}
```

其余是使用者在配置里写行。

## 写错了谁来拦

几乎没人拦，这是照抄时最要改的地方：

- 名字拼错（开关名、观测名、状态名）：查不到就走缺省，**静默不生效**。
- 状态对不上表：一律回 200，探活方以为一切正常：

<!-- src: module/spring-boot-health/src/main/java/org/springframework/boot/health/actuate/endpoint/SimpleHttpCodeStatusMapper.java:58-62 -->
```java
@Override
public int getStatusCode(Status status) {
	String code = getUniformCode(status.getCode());
	return this.mappings.getOrDefault(code, WebEndpointResponse.STATUS_OK);
}
```

（`SimpleHttpCodeStatusMapper` 这个类本身 4.1.0 起标了弃用，上面的 `of` 仍然用它。）

## 照着写

### 规则

1. 查找顺序固定且只写在一处：自己的全名 → 逐级缩短的前缀 → 使用者写的总缺省 → 内置缺省。检查：`notify=false` 加 `notify.sms=true`，只开短信。
2. 能配的名字先在代码里登记；配置里的键不是某个登记名、也不是它的点号前缀时，启动失败，一次列出全部错键（框架静默忽略，不要照抄）。检查：写 `notfy.sms` 启动报错。
3. 全表用同一个解析函数，开关只认 `true`、`false`，认不出就启动失败，不当成关。检查：写 `yes` 或空串启动报错。
4. 使用者的行叠在内置行上，逐行覆盖，不整张替换。检查：只追加一行状态码，原有的 503 还在。
5. 危险的项声明成「只认点名」，总缺省和前缀都开不了它。检查：总缺省写 `true`，该项仍是关。
6. 每行带来源（哪个文件、为什么），同一个键写两次启动失败。检查：复制一行，启动报错。
7. 启动时把每一项解析成最终值，打印「项、值、哪一行定的」；业务代码只问具名的项，拿到的表不可改。检查：业务方法里没有拼键名取配置。
8. 运行中换配置：新表整张建好、查过再换；失败留着旧表并报出来。检查：推一份带错键的配置，行为不变且有错误日志。

### 骨架

示意，已编译；主路径、失败路径另写测试跑过（Java 21）。

<!-- skel -->
```java
import java.util.*;
import java.util.concurrent.atomic.AtomicReference;
import java.util.function.*;

// 规则 6：每行带来源
record Row(String key, String value, String source) {}
// pinned 非 null：只认点名，没点名时就是这个值
record Item(String name, String pinned) {
    static Item of(String name) { return new Item(name, null); }
}
record Resolved<V>(V value, String decidedBy) {}

final class LayeredTable<V> {
    static final String ALL = "*";
    private final Map<String, Resolved<V>> values;

    private LayeredTable(Map<String, Resolved<V>> values) { this.values = Map.copyOf(values); }

    static <V> LayeredTable<V> build(List<Item> items, List<Row> builtin, List<Row> user,
                                     String builtinDefault, Function<String, V> parse) {
        List<String> errors = new ArrayList<>();
        Set<String> known = new HashSet<>(Set.of(ALL));
        for (Item item : items)
            for (String n = item.name(); !n.isEmpty(); n = parent(n)) known.add(n);
        // 规则 4：两层分开放，使用者层逐行盖内置层
        Map<String, Row> base = index(builtin, known, errors);
        Map<String, Row> mine = index(user, known, errors);
        Map<String, Row> merged = new HashMap<>(base);
        merged.putAll(mine);
        // 规则 3：同一个解析函数，内置行和缺省值也过一遍
        for (Row r : merged.values()) tryParse(parse, r, errors);
        Row fallback = new Row(ALL, builtinDefault, "内置缺省");
        tryParse(parse, fallback, errors);
        for (Item item : items)
            if (item.pinned() != null) tryParse(parse, new Row(item.name(), item.pinned(), "项声明"), errors);
        // 规则 2：错键、错值一次收齐
        if (!errors.isEmpty()) throw new IllegalStateException(String.join("\n", errors));

        Map<String, Resolved<V>> out = new HashMap<>();
        for (Item item : items) {
            Row hit;
            if (item.pinned() != null) {
                // 规则 5：只看全名
                hit = merged.getOrDefault(item.name(), new Row(item.name(), item.pinned(), "项声明"));
            } else {
                // 规则 1：先使用者（前缀链再总缺省），后内置
                hit = longest(mine, item.name());
                if (hit == null) hit = mine.get(ALL);
                if (hit == null) hit = longest(base, item.name());
                if (hit == null) hit = base.getOrDefault(ALL, fallback);
            }
            var resolved = new Resolved<>(parse.apply(hit.value()), hit.key() + " @ " + hit.source());
            if (out.put(item.name(), resolved) != null) throw new IllegalStateException("项重名: " + item.name());
        }
        return new LayeredTable<>(out);
    }

    private static Map<String, Row> index(List<Row> rows, Set<String> known, List<String> errors) {
        Map<String, Row> m = new HashMap<>();
        for (Row r : rows) {
            if (!known.contains(r.key())) errors.add(r.source() + ": 没有叫 " + r.key() + " 的项");
            // 规则 6：同一层同键两行报错
            if (m.putIfAbsent(r.key(), r) != null) errors.add(r.source() + ": 重复的键 " + r.key());
        }
        return m;
    }
    private static <V> void tryParse(Function<String, V> parse, Row r, List<String> errors) {
        try { Objects.requireNonNull(parse.apply(r.value())); }
        catch (RuntimeException e) { errors.add(r.source() + ": " + r.key() + " 的值认不出"); }
    }
    private static Row longest(Map<String, Row> rows, String name) {
        for (String n = name; !n.isEmpty(); n = parent(n))
            if (rows.containsKey(n)) return rows.get(n);
        return null;
    }
    private static String parent(String n) { return n.substring(0, Math.max(n.lastIndexOf('.'), 0)); }

    V get(String item) {
        Resolved<V> r = values.get(item);
        if (r == null) throw new IllegalArgumentException("没登记的项: " + item);
        return r.value();
    }
    // 规则 7：谁定的，打得出来
    void report(Consumer<String> log) {
        new TreeMap<>(values).forEach((k, r) -> log.accept(k + " = " + r.value() + "  (" + r.decidedBy() + ")"));
    }
}

final class Switches {   // 装配：清单只在这里
    static final Item SMS = Item.of("notify.sms");
    static final Item EMAIL = Item.of("notify.email");
    static final Item BLACKLIST = Item.of("risk.blacklist");
    static final Item DUMP = new Item("notify.dump", "false");   // 会打出报文，只认点名
    private final AtomicReference<LayeredTable<Boolean>> current = new AtomicReference<>();
    private final Consumer<String> log;

    Switches(List<Row> user, Consumer<String> log) {
        this.log = log;
        current.set(load(user));
        current.get().report(log);
    }
    static boolean strictBoolean(String s) {
        // 规则 3
        if (s.equals("true")) return true;
        if (s.equals("false")) return false;
        throw new IllegalArgumentException();
    }
    private static LayeredTable<Boolean> load(List<Row> user) {
        return LayeredTable.build(List.of(SMS, EMAIL, BLACKLIST, DUMP), List.of(), user, "true", Switches::strictBoolean);
    }
    // 规则 8：建好才换
    synchronized boolean reload(List<Row> user) {
        try {
            LayeredTable<Boolean> next = load(user);
            current.set(next);
            next.report(log);
            return true;
        } catch (IllegalStateException e) {
            log.accept("新开关表没生效，沿用旧表:\n" + e.getMessage());
            return false;
        }
    }
    LayeredTable<Boolean> snapshot() { return current.get(); }
}

enum Health { UP, DEGRADED, DOWN }

final class HealthCodes {   // 取值表：内置两行，使用者追加
    static LayeredTable<Integer> load(List<Row> user) {
        List<Item> items = Arrays.stream(Health.values()).map(h -> Item.of(h.name())).toList();
        List<Row> builtin = List.of(new Row("DOWN", "503", "内置"));
        return LayeredTable.build(items, builtin, user, "200", Integer::valueOf);
    }
}

interface Sender { void send(String orderId); }

final class OrderNotifier {   // 调用方：下单成功之后，一次下单只取一次快照
    private final Switches switches;
    private final Sender sms, email;

    OrderNotifier(Switches switches, Sender sms, Sender email) {
        this.switches = switches; this.sms = sms; this.email = email;
    }
    List<String> onPaid(String orderId) {
        Objects.requireNonNull(orderId, "orderId");
        LayeredTable<Boolean> on = switches.snapshot();
        List<String> failed = new ArrayList<>();
        // 规则 7：只问具名的项
        if (on.get(Switches.SMS.name())) trySend(sms, orderId, "sms", failed);
        if (on.get(Switches.EMAIL.name())) trySend(email, orderId, "email", failed);
        return failed;   // 一个渠道抛错不挡另一个，失败的交给调用方补发
    }
    private static void trySend(Sender s, String orderId, String channel, List<String> failed) {
        try { s.send(orderId); } catch (RuntimeException e) { failed.add(channel); }
    }
}
```

### 边界情况

- 空输入或 null：配置一行都没有时全走内置缺省；`orderId` 为 null 直接抛；值是空串按认不出报错。
- 总缺省和内置行：使用者写了 `*`，内置的具体行也被它盖掉（`*=200` 之后 `DOWN` 不再回 503）。不想要这样，就别让取值表接受 `*`（骨架没有拦）。
- 键是开放的（使用者能加新键，如扩展名对照表）：规则 2 和骨架的项清单不适用，改成只查键的格式和值，内置行上直接叠使用者行。
- 重复或重入：同层同键两行报错；`onPaid` 重复调用会重复发送，幂等由发送方按订单号做（骨架没有处理）。
- 并发：表建好只读；换表是整张换引用，一次下单只读一个快照；`reload` 互相串行。
- 失败或超时后结果不明：发送抛错记进返回值，不知道对方收没收到；超时要在 `Sender` 实现里设（骨架没有处理）。
- 数量或时间上限：不涉及：项和行都是启动时给定的小清单。
- 长时间运行：靠 `reload` 换表；谁来触发 `reload`（监听配置中心）骨架没有写。

### 和规格卡不一样的地方

- 规格卡没提按名字往短找，也没提只认点名的项。这里**照本页**（规则 1、5）：前者用来整组开关，后者防止危险的项被总缺省顺带打开；顺序仍只写在一处（规格卡 R1）。
- 规格卡 R4 不许用整份缺省盖掉下面各层，本页使用者写的 `*` 会盖掉内置的具体行。开关表的内置层没有行，**照本页**；取值表有内置行，**听规格卡**，不接受 `*`（骨架没有拦）。
- 规格卡的允许写的层、成套的项、跨项校验、必填项（R11、R12、R7、R13），本页没做：这里只有内置和使用者两层，每项都有内置缺省。用得到时**听规格卡**。
- 框架遇到表里没有的名字走缺省；使用者写了一行取值表，就整张用使用者的。**听规格卡** R10、R4：名字启动时查，内置行逐行叠（本页规则 2、4）。
