# 一行一个数据来源，按声明顺序叠起来（CommonPropertySourceLocator）

[← 返回](README.md) · [规格卡](../../../shapes/S50-layered-settings.md) · 实例 [`Z18-01`](cases/Z18-01.md)，部分 · [直接看「照着写」](#照着写)

## 什么时候照它写

要用的数据分散在好几处，从哪几处读由使用者列清单，每行只写和默认不同的部分，读回来按清单顺序叠成一份，后面的盖前面的。
业务例子：对账前装手续费率表：总部公共表、区域表、商户特批表，有的可以没有，有的缺了就不许对账。
什么时候别用：层和次序是固定的、不由使用者列，用 [几层设置叠起来](S50-layered-override.md)；来源种类不同要各写一套读法且由模块自己登记，见 [X01](../x1/README.md)。

## 框架固定的流程

一行都没写时，按应用名生成一条缺省来源；全局标签非空再加一条按标签的：

<!-- src: spring-cloud-kubernetes/spring-cloud-kubernetes-commons/src/main/java/org/springframework/cloud/kubernetes/commons/config/SourceConfigProperties.java:114-129 -->
```java
if (sources().isEmpty()) {
	List<NormalizedSource> result = new ArrayList<>(2);
	String name = getApplicationName(environment, name(), sourceType.name());
	NormalizedSource normalizedSource;
	if (sourceType == SourceType.CONFIGMAP) {
		normalizedSource = new NamedConfigMapNormalizedSource(name, namespace(), failFast(),
				includeProfileSpecificSources());
	}
	else {
		normalizedSource = new NamedSecretNormalizedSource(name, this.namespace, this.failFast,
				this.includeProfileSpecificSources);
	}
	result.add(normalizedSource);

	if (!labels().isEmpty()) {
		NormalizedSource labeledSource;
```

每一行先用全局值补齐空项：

<!-- src: spring-cloud-kubernetes/spring-cloud-kubernetes-commons/src/main/java/org/springframework/cloud/kubernetes/commons/config/SourceConfigProperties.java:169-173 -->
```java
String normalizedName = hasLength(name) ? name : defaultName;
String normalizedNamespace = hasLength(namespace) ? namespace : defaultNamespace;
Map<String, String> normalizedLabels = labels.isEmpty() ? defaultLabels : labels;

String sourceName = getApplicationName(environment, normalizedName, sourceType.name());
```

补齐后放进 `LinkedHashSet`，重复的来源不报错地合成一条，顺序保留首次出现的位置：

<!-- src: spring-cloud-kubernetes/spring-cloud-kubernetes-commons/src/main/java/org/springframework/cloud/kubernetes/commons/config/CommonPropertySourceLocator.java:59-63 -->
```java
List<NormalizedSource> sources = properties.determineSources(sourceType, environment);
Set<NormalizedSource> uniqueSources = new LinkedHashSet<>(sources);
LOG.debug(sourceType.name() + " normalized sources : " + uniqueSources);
CompositePropertySource composite = new CompositePropertySource(
		"composite-" + sourceType.name().toLowerCase(Locale.ROOT));
```

逐条读。读失败带着标记返回的只告警跳过；读到的放到最前面，所以后声明的优先：

<!-- src: spring-cloud-kubernetes/spring-cloud-kubernetes-commons/src/main/java/org/springframework/cloud/kubernetes/commons/config/CommonPropertySourceLocator.java:65-76 -->
```java
uniqueSources.forEach(secretSource -> {
	MapPropertySource propertySource = getPropertySource(env, secretSource, properties.readType());

	if ("true".equals(propertySource.getProperty(Constants.ERROR_PROPERTY))) {
		LOG.warn(() -> "Failed to load source: " + secretSource);
	}
	else {
		LOG.debug("Adding " + sourceType.name().toLowerCase(Locale.ROOT) + " property source "
				+ propertySource.getName());
		composite.addFirstPropertySource(propertySource);
	}
});
```

读取出异常时，`failFast` 开着才抛出；否则返回那个带失败标记的空来源：

<!-- src: spring-cloud-kubernetes/spring-cloud-kubernetes-commons/src/main/java/org/springframework/cloud/kubernetes/commons/config/NamedSourceData.java:95-102 -->
```java
onException(failFast, e);
String names = data.data()
	.keySet()
	.stream()
	.sorted()
	.collect(Collectors.joining(PROPERTY_SOURCE_NAME_SEPARATOR));
return new SourceData(generateSourceName(target, names, namespace, activeProfiles),
		Map.of(ERROR_PROPERTY, "true"));
```

## 实现者写什么

使用者一行一个来源（名字、命名空间、标签、前缀写法、是否按环境取）。接入新客户端库的人只实现「读一条」，清单处理、去重、叠加都在基类。

## 写错了谁来拦

- 字段类型写错：启动时绑定报错。
- 名字写错：**不报错**，读到一个空来源。
- 读取异常：是否中断看 `failFast`（缺省关，不中断）；不中断时这一份的键整批不在结果里，后面用到的是更早来源的值或没有值。
- `failFast` 是整组一个开关，不能逐行标「这一份必须有」。

## 照着写

### 规则

1. 行里只写和默认不同的项，先补齐默认值，之后的查重和读取只看补齐后的行。检查：读取实现里没有 `if (region == null)`。
2. 两行指向同一个来源，启动失败。检查：复制一行，启动报错。
3. 覆盖次序就是清单顺序，后面的盖前面的，只在一个函数里实现。检查：交换两行，同名键的结果跟着换。
4. 每行标必需还是可选；必需的读失败、不存在、读到空，整次装载失败。检查：写错必需来源的名字，报错而不是空跑。
5. 可选来源没读到要记下名字和原因，跟结果一起交给调用方。检查：停掉区域表，对账报告里能看到缺了它。
6. 全部读完、合并、查过之后才整份换上；任何一步失败沿用旧的那份。检查：推一个坏来源，正在用的费率不变。
7. 每个键记着它来自哪一行，盖掉别人时打日志。检查：任取一个费率能指到来源。
8. 来源条数和每份的键数设上限。检查：超限启动失败。

### 骨架

示意，已编译，未运行（Java 21）。

<!-- skel -->
```java
import java.math.BigDecimal;
import java.util.*;
import java.util.concurrent.atomic.AtomicReference;
import java.util.function.Consumer;

// 使用者写的行，null 表示沿用默认
record Declared(String name, String region, Boolean required) {}
record Source(String name, String region, boolean required) {}
record Rate(BigDecimal value, String from) {}
record RateBook(Map<String, Rate> rates, List<String> skipped) {}

interface Reader { Map<String, String> read(String name, String region); }   // 找不到返回空表，出错抛异常

final class RateLoader {
    static final int MAX_SOURCES = 20, MAX_KEYS = 5_000;
    private final List<Source> sources;
    private final Reader reader;
    private final Consumer<String> log;
    private final AtomicReference<RateBook> current = new AtomicReference<>();

    // 装配：清单在启动时定下
    RateLoader(List<Declared> declared, String defaultRegion, Reader reader, Consumer<String> log) {
        this.reader = reader;
        this.log = log;
        List<Declared> rows = declared.isEmpty() ? List.of(new Declared("rates", null, true)) : declared;
        // 规则 8
        if (rows.size() > MAX_SOURCES) throw new IllegalStateException("来源超过上限");
        List<Source> out = new ArrayList<>();
        Set<String> seen = new HashSet<>();
        for (Declared d : rows) {
            // 规则 1：先补默认
            Source s = new Source(Objects.requireNonNull(d.name(), "来源名"),
                    d.region() == null ? defaultRegion : d.region(),
                    d.required() == null || d.required());
            // 规则 2：补齐后按身份查重
            if (!seen.add(s.region() + "/" + s.name())) throw new IllegalStateException("重复的来源 " + s.name());
            out.add(s);
        }
        this.sources = List.copyOf(out);
        current.set(load());   // 启动时第一次装不成就起不来
    }

    private RateBook load() {
        Map<String, Rate> merged = new TreeMap<>();
        List<String> skipped = new ArrayList<>();
        // 规则 3：清单顺序即覆盖顺序
        for (Source s : sources) {
            String label = s.region() + "/" + s.name();
            Map<String, String> raw;
            try {
                raw = reader.read(s.name(), s.region());
            } catch (RuntimeException e) {
                // 规则 4：必需的失败就整次失败
                if (s.required()) throw new IllegalStateException("必需来源读不到: " + label, e);
                // 规则 5
                skipped.add(label + "（" + e.getClass().getSimpleName() + "）");
                continue;
            }
            // 可选只管“没读到”；读到了但内容不合法，必需可选都整次失败
            Map<String, Rate> part = parse(raw, label);
            if (part.isEmpty()) {
                // 规则 4：不存在和空一样对待
                if (s.required()) throw new IllegalStateException("必需来源是空的: " + label);
                skipped.add(label + "（空）");
                continue;
            }
            part.forEach((key, rate) -> {
                Rate old = merged.put(key, rate);
                // 规则 7
                if (old != null) log.accept(key + ": " + rate.from() + " 盖掉 " + old.from());
            });
        }
        if (merged.isEmpty()) throw new IllegalStateException("一个费率都没读到");
        return new RateBook(Collections.unmodifiableMap(merged), List.copyOf(skipped));
    }

    private static Map<String, Rate> parse(Map<String, String> raw, String label) {
        // 规则 8
        if (raw.size() > MAX_KEYS) throw new IllegalStateException(label + " 键数超限");
        Map<String, Rate> out = new HashMap<>();
        raw.forEach((k, v) -> {
            BigDecimal n;
            try { n = new BigDecimal(v.strip()); }
            catch (NumberFormatException e) { throw new IllegalStateException(label + " 的 " + k + " 不是数字", e); }
            if (n.signum() < 0 || n.compareTo(BigDecimal.ONE) >= 0)
                throw new IllegalStateException(label + " 的 " + k + " 费率越界");
            out.put(k, new Rate(n, label));
        });
        return out;
    }

    // 规则 6：建好才换，失败留旧
    synchronized boolean reload() {
        try {
            current.set(load());
            return true;
        } catch (IllegalStateException e) {
            log.accept("费率表没换上，沿用旧表: " + e.getMessage());
            return false;
        }
    }
    RateBook snapshot() { return current.get(); }
}

final class Settlement {   // 调用方：一批对账只取一次快照
    private final RateLoader loader;
    Settlement(RateLoader loader) { this.loader = loader; }

    List<String> run(Map<String, BigDecimal> amountByMerchant) {
        RateBook book = loader.snapshot();
        List<String> report = new ArrayList<>();
        // 规则 5：缺了哪份写进报告
        book.skipped().forEach(s -> report.add("缺来源 " + s));
        amountByMerchant.forEach((merchant, amount) -> {
            Rate r = book.rates().get(merchant);
            report.add(r == null ? merchant + " 没有费率，本批不结"
                    : merchant + " 手续费 " + amount.multiply(r.value()) + " 按 " + r.from());
        });
        return report;
    }
}
```

### 边界情况

- 空输入或 null：清单为空时用一条缺省来源；来源名为 null 启动失败；空的必需来源报错。
- 重复或重入：重复来源报错；`reload` 互相串行；`run` 重复执行只重新算报告，不落账。
- 并发：`RateBook` 只读，换表是换引用。
- 失败或超时后结果不明：读取只读不写，超时按读失败处理；超时值要在 `Reader` 实现里设（骨架没有处理）。
- 数量或时间上限：来源 20、每份 5000 键（规则 8）。
- 长时间运行：可选来源持续读不到时，每次换上的表都带 `skipped`，它管的键退回更早来源的值（不能接受这一点的来源要标必需）；要不要告警由业务定（骨架只写进报告）。
- 只想整份替换不想叠加的键没有办法表达，需要时另加一列。

### 和规格卡不一样的地方

- 规格卡 R15 说刷新时某个来源取不到，可跳过的也保留现在这份。本页的 `reload` 会跳过它、换上新表。**听规格卡**。
- 规格卡硬规则 8、9 要跳过时告警、会挂的来源有时限。本页跳过只记进结果（规则 5），时限留给 `Reader` 实现。**听规格卡**。
- 规格卡 R10、R13 要项名事先登记、必填项没给就启动失败。本页不查键名，只要求合并结果不空。商户清单明确时**听规格卡**。
- 规格卡要层不重复（第 5 节构建期检查），这里一行来源就是一层。框架把指向同一来源的行合成一条，名字写错读到空来源。**听规格卡**：重复行启动报错（本页规则 2），必需来源读到空整次失败（规则 4）。
