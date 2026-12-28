# 配置项改名后旧写法怎么办（PropertiesMigrationReporter）

[← 返回](README.md) · [规格卡](../../../shapes/S29-extensible-contract.md) · 实例 [`Z05-13`](cases/Z05-13.md)，部分 · [`Z06-04`](cases/Z06-04.md)，部分 · [`R07+2`](cases/R07+2.md)，部分 · [`Z19-17`](../x1/cases/Z19-17.md)，部分 · [`Z13-20`](../x3/cases/Z13-20.md)，部分

## 什么时候照它写

配置项、命令、字段改了名或弃用了，用户手里还是旧写法，要给一段过渡期。
业务例子：支付读超时原来按毫秒整数配 `pay.timeout`，现在改成带单位的 `pay.read-timeout`。
什么时候别用：只是加新项、老数据缺它，见 [设置项开放可增](../../spring-security/x4/S29-open-settings-map.md)。

## 框架固定的流程

可选的迁移模块在启动时读各包附带的元数据，挑出标了弃用的项，在各配置来源里找；找到且能翻的，生成一层用新名的配置插进来源列表。不装这个模块就没有这一步。

<!-- src: core/spring-boot-properties-migrator/src/main/java/org/springframework/boot/context/properties/migrator/PropertiesMigrationReporter.java:60-73 -->
```java
PropertiesMigrationReport getReport() {
	PropertiesMigrationReport report = new PropertiesMigrationReport();
	Map<String, List<PropertyMigration>> properties = getPropertySourceMigrations(
			ConfigurationMetadataProperty::isDeprecated);
	if (properties.isEmpty()) {
		return report;
	}
	properties.forEach((name, candidates) -> {
		PropertySource<?> propertySource = mapPropertiesWithReplacement(report, name, candidates);
		if (propertySource != null) {
			this.environment.getPropertySources().addBefore(name, propertySource);
		}
	});
	return report;
```

能不能自动翻只看类型：类型相同，或原来是整数、新的是时长。没有换算函数，值原样搬过去；单位或写法变了，它看不出来。

<!-- src: core/spring-boot-properties-migrator/src/main/java/org/springframework/boot/context/properties/migrator/PropertyMigration.java:73-85 -->
```java
private static boolean determineCompatibleType(ConfigurationMetadataProperty metadata,
		@Nullable ConfigurationMetadataProperty replacementMetadata) {
	String currentType = determineType(metadata);
	String replacementType = determineType(replacementMetadata);
	if (currentType == null || replacementType == null) {
		return false;
	}
	if (replacementType.equals(currentType)) {
		return true;
	}
	return replacementType.equals(Duration.class.getName())
			&& (currentType.equals(Long.class.getName()) || currentType.equals(Integer.class.getName()));
}
```

翻不了的记进报告。默认只记日志、照常启动，要另外打开开关才让启动失败；失败时抛的话里不点名是哪一项，清单在日志里。

<!-- src: core/spring-boot-properties-migrator/src/main/java/org/springframework/boot/context/properties/migrator/PropertiesMigrationListener.java:58-64 -->
```java
private void onApplicationPreparedEvent(ApplicationPreparedEvent event) {
	ConfigurableEnvironment environment = event.getApplicationContext().getEnvironment();
	Fail fail = Binder.get(environment).bind(FAIL_PROPERTY, Fail.class).orElse(Fail.NEVER);
	PropertiesMigrationReport report = new PropertiesMigrationReporter(loadRepository(), environment).getReport();
	this.report = report;
	fail.check(report);
}
```

框架里另一处是手写的：新旧两个名字同时给就直接报错，只给旧的就翻成新值。

<!-- src: module/spring-boot-web-server/src/main/java/org/springframework/boot/web/server/autoconfigure/ForwardedHeaderStrategy.java:59-67 -->
```java
@SuppressWarnings("removal")
private static @Nullable ForwardedHeaderStrategy get(@Nullable ForwardedHeaderStrategy strategy,
		@Nullable ForwardHeadersStrategy deprecatedStrategy) {
	MutuallyExclusiveConfigurationPropertiesException.throwIfMultipleNonNullValuesIn((entries) -> {
		entries.put(DEPRECATED_STRATEGY_PROPERTY, deprecatedStrategy);
		entries.put(STRATEGY_PROPERTY, strategy);
	});
	return (strategy != null) ? strategy : adaptDeprecated(deprecatedStrategy);
}
```

类改名用的是「旧名=新名」文件。几个文件合成一张表，不查新名存不存在，同一旧名后读到的覆盖先读的。

<!-- src: core/spring-boot-autoconfigure/src/main/java/org/springframework/boot/autoconfigure/AutoConfigurationReplacements.java:82-93 -->
```java
static AutoConfigurationReplacements load(Class<?> annotation, @Nullable ClassLoader classLoader) {
	Assert.notNull(annotation, "'annotation' must not be null");
	ClassLoader classLoaderToUse = decideClassloader(classLoader);
	String location = String.format(LOCATION, annotation.getName());
	Enumeration<URL> urls = findUrlsInClasspath(classLoaderToUse, location);
	Map<String, String> replacements = new HashMap<>();
	while (urls.hasMoreElements()) {
		URL url = urls.nextElement();
		replacements.putAll(readReplacements(url));
	}
	return new AutoConfigurationReplacements(replacements);
}
```

另外两种做法：命令行子命令弃用后打一句告警和替代命令，照常执行；元数据格式扩字段时，写出时旧布尔和新对象都写，读入时先认新对象。

代码注解和元数据记的是从哪个版本起弃用；打算删除的版本写在部分代码的 Javadoc 里。推断：到期靠维护者删代码，没有按版本自动拒绝的机制。

## 实现者写什么

在元数据里给旧项写弃用原因和替代名。类改名就在 `.replacements` 文件加一行。

## 写错了谁来拦

同时给新旧名：手写互斥检查的地方直接报错；自己写时翻译前先查新名是否已给。替代名写错：迁移模块记为不支持；类改名表写错没人查。

## 照着写

### 规则

1. 改名全部登记在一张表：旧名、新名、换算、删除版本、给用户的话。只认自己前缀（`pay.`）的键，别的组件的键不看也不报。检查：业务代码只读新名；`server.port` 不报错。
2. 启动时查表本身：旧名不重复、不在现行清单里，新名存在；连环改名直接写到最新名。检查：新名打错字，启动失败。
3. 先在每一层内把旧名翻成新名，再按层级覆盖。高层的旧写法照样盖过低层的新写法。检查：环境里写旧名、文件里写新名，结果是环境的值。
4. 同一层新旧都写、或两个旧名翻到一处，报错，不替人挑。检查：值相同也报错。
5. 换算函数先检查输入的样子（旧键上可能已经按新写法写了）和旧范围。没有替代或换算失败，报出哪里的哪个键和怎么改，不许忽略，也不许连带报新键缺失或拿缺省值去比。旧值能用的，新范围和新缺省都得容得下。检查：`pay.timeout=3s` 不会变成 `3sms`；只写 `pay.timeout=1000` 加必填项能启动；已废弃的 `pay.auto-retry` 启动失败。
6. 问题一次收齐再失败，不认识的键也算问题；失败时改名告警一起给出。检查：两处错误和「哪些旧名该改」出现在同一条消息里。
7. 删除版本写在表里；到了版本旧名不再生效，但这行留着用来提示。检查：版本号调到 3.0，旧名报「已删除」。
8. 改名这一步的告警和错误只写行号和改名表里登记的旧名、新名，不写值，也不抄不认识的键名（里面可能粘着密钥）：这一步不知道哪个是秘密。检查：口令类配置改名时日志里搜不到值。

### 骨架

示意，已编译并跑过翻译成功、换算失败两条路径（Java 21）。要同时绑成对象、查类型和范围，见 [和配置对象那页一起用](#和配置对象那页一起用)。

<!-- skel -->
```java
import java.util.*;
import java.util.function.Function;

record Release(int major, int minor) implements Comparable<Release> {
    public int compareTo(Release o) { return major != o.major ? Integer.compare(major, o.major) : Integer.compare(minor, o.minor); }
}

// 规则 1：一行写全旧名、新名、换算、删除版本；newKey 为 null 表示没有替代
record Rename(String oldKey, String newKey, Function<String, String> convert, Release removeIn, String hint) {}

// value = 换算后的值，null 表示这一项已经报过错；where = 来源和行号（不带值）；key = 用户实际写的键名。和配置对象那页是同一个类型
record Entry(String value, String where, String key) {
    @Override public String toString() { return where; }   // 规则 8：值和键名都不带
}

record Loaded(Map<String, Entry> values, List<String> warnings) {}

final class RenameTable {
    private final Map<String, Rename> byOld = new LinkedHashMap<>();
    private final Set<String> known;
    private final String prefix;
    private final Release current;
    RenameTable(String prefix, Set<String> known, List<Rename> renames, Release current) {
        this.prefix = prefix;
        this.known = Set.copyOf(known);
        this.current = current;
        for (Rename r : renames) {
            // 规则 1、2：启动时查表本身；前缀外的旧名永远看不到
            if (!r.oldKey().startsWith(prefix)) throw new IllegalStateException("旧名不在前缀内: " + r.oldKey());
            if (byOld.putIfAbsent(r.oldKey(), r) != null) throw new IllegalStateException("旧名登记两次: " + r.oldKey());
            if (known.contains(r.oldKey())) throw new IllegalStateException("旧名还在现行清单里: " + r.oldKey());
            if (r.newKey() != null && !known.contains(r.newKey()))     // 连环改名也直接写到最新名
                throw new IllegalStateException("新名不存在: " + r.oldKey() + " -> " + r.newKey());
            if ((r.newKey() == null) != (r.convert() == null)) throw new IllegalStateException("换算和新名要成对: " + r.oldKey());
        }
    }

    // 只翻一层（一个文件）；不在表里的键原样放过，由调用方查认不认识
    Map<String, Entry> translate(Map<String, Entry> layer, List<String> errors, List<String> warnings) {
        Map<String, Entry> out = new LinkedHashMap<>();
        layer.forEach((key, e) -> {
            if (!key.startsWith(prefix)) return;                  // 规则 1：别的组件的键
            Rename r = byOld.get(key);
            if (r == null) { out.put(key, e); return; }
            String at = e.where() + " " + key;                    // 规则 8：这里的 key 是表里登记过的
            // 规则 5：旧键出错时占住新名，免得下游又报缺或套缺省
            Runnable hold = () -> {
                if (r.newKey() != null && !layer.containsKey(r.newKey()))
                    out.putIfAbsent(r.newKey(), new Entry(null, e.where(), key));
            };
            if (e.value() == null) { hold.run(); return; }        // 读取时已经报过
            if (current.compareTo(r.removeIn()) >= 0) {           // 规则 7：过期的行留着当路标
                errors.add(at + ": 已删除，" + r.hint()); hold.run(); return;
            }
            if (r.newKey() == null) { errors.add(at + ": 翻不了，" + r.hint()); return; }   // 规则 5
            Entry written = layer.get(r.newKey());
            if (written != null) {                                // 规则 4：同一层新旧都写了，不替人挑
                errors.add(at + ": 和 " + written.where() + " 的 " + r.newKey() + " 同时写了，删掉旧的"); return;
            }
            String converted;
            try {
                converted = r.convert().apply(e.value());
            } catch (RuntimeException ex) {                       // 规则 5、8：异常消息可能带值，不抄
                errors.add(at + ": 值换算不了，" + r.hint()); hold.run(); return;
            }
            if (out.put(r.newKey(), new Entry(converted, e.where(), key)) != null)   // 规则 4
                errors.add(at + ": 另一个旧名也翻成了 " + r.newKey());
            warnings.add(at + " 已改名为 " + r.newKey() + "，" + r.removeIn().major() + "." + r.removeIn().minor() + " 删除");
        });
        return out;
    }

    Loaded load(List<Map<String, Entry>> lowToHigh) {
        Map<String, Entry> merged = new HashMap<>();
        List<String> warnings = new ArrayList<>(), errors = new ArrayList<>();
        for (Map<String, Entry> layer : lowToHigh)
            merged.putAll(translate(layer, errors, warnings));    // 规则 3：每层先翻成新名，再按层级覆盖
        merged.forEach((key, e) -> { if (!known.contains(key)) errors.add(e.where() + ": 不认识的键"); });   // 规则 8：不抄键名
        // 规则 6：问题一次报全，有一条就不给结果；告警一起带上
        if (!errors.isEmpty()) throw new IllegalStateException("配置有问题:\n" + String.join("\n", errors)
                + (warnings.isEmpty() ? "" : "\n另有告警:\n" + String.join("\n", warnings)));
        return new Loaded(Map.copyOf(merged), List.copyOf(warnings));
    }
}

final class PayRenames {
    static final List<Rename> ALL = List.of(
            new Rename("pay.timeout", "pay.read-timeout", PayRenames::millis, new Release(3, 0),
                    "改用 pay.read-timeout，值要带单位（如 3000ms、3s）；旧写法是 1 到 60000 的毫秒整数"),
            new Rename("pay.auto-retry", null, null, new Release(3, 0), "改用 pay.max-retries 配次数"));

    // 规则 5：先认输入的样子再换算
    static String millis(String v) {
        if (v.matches("\\d{1,9}(ms|s)")) return v;            // 旧键上已经按新写法带了单位
        if (!v.matches("\\d{1,9}") || Integer.parseInt(v) < 1 || Integer.parseInt(v) > 60_000)
            throw new IllegalArgumentException();             // 和新键的范围一致
        return v + "ms";
    }
}

final class PaySettings {                                     // 单独使用时的装配和调用方
    static Loaded load(Map<String, Entry> file, Map<String, Entry> env) {
        RenameTable table = new RenameTable("pay.", Set.of("pay.read-timeout", "pay.max-retries"), PayRenames.ALL,
                new Release(2, 4));
        Loaded loaded = table.load(List.of(file, env));
        loaded.warnings().forEach(w -> System.err.println("告警: " + w));
        return loaded;                                        // 业务代码只读新名
    }
}
```

### 边界情况

- 空输入：层里没有键就什么都不做；条目不许为 null。值为 null 只表示「已经报过错」，有它就一定有错误，结果不会交给业务。
- 翻译后的值再校验不过：要报用户写的 `key` 和行号并提示新名，不带值，更不能报用户没写过的换算结果。本页不查类型和范围，接配置对象那页时由它做。
- 重复：见规则 2、4。同一层里同一个键写两行，读取处要拦（配置对象那页拦了）。
- 并发：启动时单线程，不涉及。
- 运行中改配置：新配置走同一个 `load`，抛错就留着旧的那份；骨架没有处理替换。
- 回调抛错：换算函数抛错记成一条错误，别的键继续查。
- 数量和时间上限：不涉及。过渡期多长由 `removeIn` 决定。
- 整组键（前缀下任意子键）改名骨架没有处理。
- 别的组件的键：`translate` 丢掉，不进结果。前缀内现行清单里没有的键报不认识。文件编码和行的写法归读取处管（配置对象那页）。前缀写错的旧名，`Pay.timeout` 读取处会告警，`pya.timeout` 认不出、悄悄用缺省。

### 和规格卡不一样的地方

- 本页就是规格卡第 2 节「改名怎么办」的改名表（硬规则 11），列上的差别：本页没有「从哪一版起弃用」和每行的来源说明（哪一版改的、为什么），听规格卡，补上；本页多一列换算，照本页，因为改名常连单位一起改。
- 规格卡要求现行清单和改名表里都没有的名字报错（第 7 节验收办法 (f)）。本页只查自己前缀里的（本页规则 1），前缀外的丢掉不报。照本页：别的组件的键不归这张表管。
- 翻不了的项框架默认只记日志，本页启动失败（本页规则 5）。听规格卡：没有替代、已经不起作用的旧名读到就报错，不等删除版本（第 2 节「改名怎么办」，通用规矩 G2）；硬规则 9 的到期前仍可解码只管还起作用的旧名。
- 规格卡要求删除版本的上线时间不早于「最后一个写出方停写旧名的时间加最长保留期」，说不准谁还在写就把删除版本留空（第 2 节，硬规则 9）。本页只按版本号判，每行都填了 `removeIn`。**听规格卡**：发删除版本前，确认回滚包、模板、归档里会被重新读入的配置都已改掉或过了保留期。骨架的 `removeIn` 没有处理留空。

### 和配置对象那页一起用

「配置错了一次报全」用 [整份配置绑成对象](../x3/S28-typed-config-object.md)。两份骨架放进同一个文件，合并 `import`，删掉本页的 `record Entry` 和 `PaySettings`，再加下面这段（三块拼成一个文件编译、跑过）。前缀、编码、`=` 写法和跨字段缺省都在那页的读取和绑定里。用不上热更换和调用方示例，可以删 `reload`、`PaymentService`（`suggest` 读取时还在用，别删）。翻译就发生在读完每个文件之后、合并之前，错误和告警进同一张单子。

```text
final class PayStartup {
    static ConfigHolder start(List<Path> files, Consumer<String> log) {
        Set<String> known = new HashSet<>();
        PayFields.ALL.forEach(f -> known.add(f.key()));   // 现行清单只有字段表这一份
        RenameTable renames = new RenameTable(PayFields.PREFIX, known, PayRenames.ALL, new Release(2, 4));
        return new ConfigHolder(files, renames::translate, log);   // 失败抛 BadConfig，别启动
    }
}
```
