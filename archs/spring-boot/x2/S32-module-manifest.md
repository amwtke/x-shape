# 每个模块包自带清单，核心按条件装配（`.imports` 自动配置）

[← 返回](README.md) · [规格卡](../../../shapes/S32-self-registration.md) · 实例 [`Z06-02`](cases/Z06-02.md)，贴合；[`Z06-05`](cases/Z06-05.md)，部分；[`Z06-03`](../x3/cases/Z06-03.md)，贴合；[`Z06-09`](../x12/cases/Z06-09.md)，部分；`Z06-12`（条件报告）

## 什么时候照它写

支付渠道、风控、通知这些能力各做成一个包。装上哪个包就用哪个，配置不全的不装，公司没装时用内置缺省。模块之间有先后，运维要能点名关掉某个，出问题要查得出「为什么没装」。
什么时候别用：清单收上来就全装、没有条件和先后，见 [每个 jar 一份清单](../../spring/x2/S32-spring-factories.md)。这一页比它多四样：条件、先后、排除、报告。

## 框架固定的流程

清单是每个 jar 里的 `META-INF/spring/<注解全名>.imports`，一行一个类名。读齐以后走固定几步：去重、查排除名单、删掉排除项、快速过滤。

<!-- src: core/spring-boot-autoconfigure/src/main/java/org/springframework/boot/autoconfigure/AutoConfigurationImportSelector.java:131-144 -->
```java
protected AutoConfigurationEntry getAutoConfigurationEntry(AnnotationMetadata annotationMetadata) {
	if (!isEnabled(annotationMetadata)) {
		return EMPTY_ENTRY;
	}
	AnnotationAttributes attributes = getAttributes(annotationMetadata);
	List<String> configurations = getCandidateConfigurations(annotationMetadata, attributes);
	configurations = removeDuplicates(configurations);
	Set<String> exclusions = getExclusions(annotationMetadata, attributes);
	checkExcludedClasses(configurations, exclusions);
	configurations.removeAll(exclusions);
	configurations = getConfigurationClassFilter().filter(configurations);
	fireAutoConfigurationImportEvents(configurations, exclusions);
	return new AutoConfigurationEntry(configurations, exclusions);
}
```

排序三步：类名字母序，再按 `@AutoConfigureOrder`，最后按 before / after 做拓扑排序。

<!-- src: core/spring-boot-autoconfigure/src/main/java/org/springframework/boot/autoconfigure/AutoConfigurationSorter.java:54-71 -->
```java
List<String> getInPriorityOrder(Collection<String> classNames) {
	// Initially sort alphabetically
	List<String> alphabeticallyOrderedClassNames = new ArrayList<>(classNames);
	Collections.sort(alphabeticallyOrderedClassNames);
	// Then sort by order
	AutoConfigurationClasses classes = new AutoConfigurationClasses(this.metadataReaderFactory,
			this.autoConfigurationMetadata, alphabeticallyOrderedClassNames);
	List<String> orderedClassNames = new ArrayList<>(classNames);
	Collections.sort(orderedClassNames);
	orderedClassNames.sort((o1, o2) -> {
		int i1 = classes.get(o1).getOrder();
		int i2 = classes.get(o2).getOrder();
		return Integer.compare(i1, i2);
	});
	// Then respect @AutoConfigureBefore @AutoConfigureAfter
	orderedClassNames = sortByAnnotation(new LinkedHashSet<>(orderedClassNames), classes);
	return orderedClassNames;
}
```

为什么要排序：「容器里还没有某个东西时才装我」这类条件，只看得到排在前面已经登记的。顺序错了，条件看到的就是半成品现场。

逐个判条件。每个条件只回答「过不过、为什么」，记日志、记报告、包装异常由基类统一做。

<!-- src: core/spring-boot-autoconfigure/src/main/java/org/springframework/boot/autoconfigure/condition/SpringBootCondition.java:32-51 -->
```java
@Override
public final boolean matches(ConditionContext context, AnnotatedTypeMetadata metadata) {
	String classOrMethodName = getClassOrMethodName(metadata);
	try {
		ConditionOutcome outcome = getMatchOutcome(context, metadata);
		logOutcome(classOrMethodName, outcome);
		recordEvaluation(context, classOrMethodName, outcome);
		return outcome.isMatch();
	}
	catch (NoClassDefFoundError ex) {
		throw new IllegalStateException("Could not evaluate condition on " + classOrMethodName + " due to "
				+ ex.getMessage() + " not found. Make sure your own configuration does not rely on "
				+ "that class. This can also happen if you are "
				+ "@ComponentScanning a springframework package (e.g. if you "
				+ "put a @ComponentScan in the default package by mistake)", ex);
	}
	catch (RuntimeException ex) {
		throw new IllegalStateException("Error processing condition on " + getName(metadata), ex);
	}
}
```

结论进了 `ConditionEvaluationReport`（按「类或方法名」记），排除项另记一份。读报告时，外层类没过会给嵌套类补一条否决。

## 实现者写什么

模块只声明：排在谁后面、什么条件下装。清单文件里写上自己的类名。

<!-- src: module/spring-boot-data-r2dbc/src/main/java/org/springframework/boot/data/r2dbc/autoconfigure/DataR2dbcRepositoriesAutoConfiguration.java:29-37 -->
```java
@AutoConfiguration(after = DataR2dbcAutoConfiguration.class)
@ConditionalOnClass({ ConnectionFactory.class, R2dbcRepository.class })
@ConditionalOnBean(DatabaseClient.class)
@ConditionalOnBooleanProperty(name = "spring.data.r2dbc.repositories.enabled", matchIfMissing = true)
@ConditionalOnMissingBean(R2dbcRepositoryFactoryBean.class)
@Import(DataR2dbcRepositoriesAutoConfigureRegistrar.class)
public final class DataR2dbcRepositoriesAutoConfiguration {

}
```

使用者用 `exclude`、`excludeName` 或属性 `spring.autoconfigure.exclude` 点名关掉。

## 写错了谁来拦

先后成环：启动失败，报出撞上的两个类。

<!-- src: core/spring-boot-autoconfigure/src/main/java/org/springframework/boot/autoconfigure/AutoConfigurationSorter.java:104-107 -->
```java
private void checkForCycles(Set<String> processing, String current, String after) {
	Assert.state(!processing.contains(after),
			() -> "AutoConfigure cycle detected between " + current + " and " + after);
}
```

排除项写错：只有「类路径上有、但不在清单里」的名字报错。拼错的名字在类路径上找不到，直接放过，想关的模块照样装上。

<!-- src: core/spring-boot-autoconfigure/src/main/java/org/springframework/boot/autoconfigure/AutoConfigurationImportSelector.java:201-212 -->
```java
private void checkExcludedClasses(List<String> configurations, Set<String> exclusions) {
	List<String> invalidExcludes = new ArrayList<>(exclusions.size());
	ClassLoader classLoader = (this.beanClassLoader != null) ? this.beanClassLoader : getClass().getClassLoader();
	for (String exclusion : exclusions) {
		if (ClassUtils.isPresent(exclusion, classLoader) && !configurations.contains(exclusion)) {
			invalidExcludes.add(exclusion);
		}
	}
	if (!invalidExcludes.isEmpty()) {
		handleInvalidExcludes(invalidExcludes);
	}
}
```

还有这些拦不住或要留意的：

- `after` / `before` 里写了不存在的类名：静默忽略。
- 同一个类名在清单里登记了两次：静默去重。
- 条件不过：静默不装。报告默认打在 DEBUG 级，平时看不见。
- 整份清单为空会报错；单个 jar 漏写清单文件没有检查。
- 条件判断里抛异常：整个启动失败，带上类名。不是跳过这一个。

## 照着写

### 规则

1. 清单跟实现放在同一个包里，核心代码不出现任何模块名。检查：加一个模块不改核心。
2. 同名模块两份定义、两个模块占同一个位置，都启动失败。检查：复制一个模块，启动抛错。
3. 排除名单里有不存在的名字就启动失败。框架会放过拼错的名字，自己写不要照抄。检查：名单写错一个字母，启动抛错。
4. 先排完序、查完环再装；环要报出整条路径。引用了没装的模块名，记进报告。检查：造一个环，没有任何工厂被调用。
5. 缺省实现标成兜底：排在同一位置所有实现之后（不靠列它们的名字），位置还空着才装；一个位置只许一个兜底。应用自带的实现先放进位置。检查：加一个名字排在缺省后面的新渠道，装上的是新渠道。
6. 每个模块装没装、为什么，启动时全部打出来；原因里只写配置键名，不写值。检查：日志里能查到每个名字，且没有密钥。
7. 点名必须有的位置是空的就启动失败，错误里带报告。检查：少配必需项，启动抛错。
8. 条件或工厂抛错就整体失败，已建好的倒序关掉，外面拿不到半成品。检查：最后一个工厂抛错，前面的都收到 `close`。

### 骨架

示意，已编译；自带的 `main` 跑过一条成功和一条失败路径（Java 21）。

<!-- skel -->
```java
import java.util.*; import java.util.function.*;
interface PayPort extends AutoCloseable { String charge(String orderId, long cents); default void close() {} }
record Ctx(Map<String, String> config, Map<String, PayPort> slots) {
    @Override public String toString() { return "Ctx" + config.keySet() + slots.keySet(); }   // 规则 6：不带配置值
}
interface Condition { String check(Ctx ctx); }   // null 表示通过，否则是没过的原因
record ModuleDef(String name, String slot, List<String> after, List<String> before,
                 List<Condition> when, boolean fallback, Function<Ctx, PayPort> factory) {}
/** 规则 1：每个模块包实现一个，在自己的 META-INF/services/ 下登记。 */
interface ModuleManifest { List<ModuleDef> modules(); }
final class Conditions {
    static Condition hasKey(String key) {       // 规则 6：原因只带键名
        return c -> c.config().getOrDefault(key, "").isBlank() ? "缺配置 " + key : null;
    }
    static Condition slotEmpty(String slot) {   // 规则 5
        return c -> c.slots().containsKey(slot) ? "位置 " + slot + " 已有实现" : null;
    }
}
record Assembly(Map<String, PayPort> slots, List<String> report, List<PayPort> built) implements AutoCloseable {
    public void close() { Assembler.closeReverse(built); }
}
final class Assembler {
    static Assembly assemble(List<ModuleManifest> manifests, Map<String, String> config,
                             Map<String, PayPort> own, Set<String> exclude, Set<String> required) {
        Map<String, ModuleDef> all = new TreeMap<>();   // 同等条件下按名字排，结果可复现
        for (ModuleManifest m : manifests)
            for (ModuleDef d : m.modules())
                if (all.put(d.name(), d) != null) throw new IllegalStateException("模块重名: " + d.name()); // 规则 2
        for (String x : exclude) /* 规则 3 */ if (!all.containsKey(x)) throw new IllegalStateException("排除了不存在的模块: " + x);
        List<String> report = new ArrayList<>();
        Map<String, Set<String>> after = new HashMap<>();
        all.keySet().forEach(n -> after.put(n, new TreeSet<>()));
        for (ModuleDef d : all.values()) {              // before 反向记成对方的 after
            for (String a : d.after()) edge(after, d.name(), a, report);
            for (String b : d.before()) edge(after, b, d.name(), report);
        }
        Set<String> fallbackSlots = new HashSet<>();
        for (ModuleDef d : all.values()) {              // 规则 5：兜底排到同位置所有实现之后
            if (!d.fallback()) continue;
            if (!fallbackSlots.add(d.slot())) throw new IllegalStateException("同一位置两个兜底: " + d.slot());
            for (ModuleDef o : all.values())
                if (!o.fallback() && o.slot().equals(d.slot())) edge(after, d.name(), o.name(), report);
        }
        List<String> order = new ArrayList<>();
        all.keySet().forEach(n -> visit(n, after, new ArrayList<>(), order));   // 规则 4
        Map<String, PayPort> slots = new LinkedHashMap<>(own);   // 规则 5：应用自带的先占位
        own.keySet().forEach(s -> report.add("应用自带 " + s));
        List<PayPort> built = new ArrayList<>();
        Ctx ctx = new Ctx(Map.copyOf(config), Collections.unmodifiableMap(slots));
        try {
            for (String name : order) {
                ModuleDef d = all.get(name);
                if (exclude.contains(name)) { report.add("未装 " + name + ": 被排除"); continue; }
                PayPort bean;
                try {
                    String why = null;
                    for (Condition c : d.when()) if ((why = c.check(ctx)) != null) break;
                    if (why != null) { report.add("未装 " + name + ": " + why); continue; }
                    if (slots.containsKey(d.slot()))    // 规则 2：不悄悄覆盖
                        throw new IllegalStateException("要占的位置已被占: " + d.slot());
                    bean = Objects.requireNonNull(d.factory().apply(ctx), "工厂建出了 null");
                } catch (RuntimeException | LinkageError e) {   // 规则 8：说清是哪个模块
                    throw new IllegalStateException("装配模块出错: " + name, e);
                }
                built.add(bean); slots.put(d.slot(), bean);
                report.add("装上 " + name + " -> " + d.slot());
            }
            for (String s : required)                   // 规则 7
                if (!slots.containsKey(s))
                    throw new IllegalStateException("必需位置为空: " + s + "\n" + String.join("\n", report));
        } catch (RuntimeException | Error e) {          // 规则 8
            closeReverse(built);
            throw e;
        }
        return new Assembly(Collections.unmodifiableMap(slots), List.copyOf(report), List.copyOf(built));
    }
    private static void edge(Map<String, Set<String>> after, String later, String earlier, List<String> report) {
        if (after.containsKey(later) && after.containsKey(earlier)) after.get(later).add(earlier);
        else report.add("先后声明引用了没装的模块: " + earlier + " -> " + later);   // 规则 4
    }
    private static void visit(String n, Map<String, Set<String>> after, List<String> path, List<String> order) {
        if (order.contains(n)) return;
        if (path.contains(n)) throw new IllegalStateException("先后成环: " + path + " -> " + n);
        path.add(n);
        after.get(n).forEach(a -> visit(a, after, path, order));
        path.remove(path.size() - 1);
        order.add(n);
    }
    static void closeReverse(List<PayPort> built) {
        for (PayPort p : built.reversed()) {
            try { p.close(); } catch (RuntimeException | Error e) { System.err.println("关闭失败: " + e.getClass().getName()); }
        }
    }
}
/** 真实工程里这两个类在不同的 jar 里，都是 public。 */
final class CardModule implements ModuleManifest {
    public List<ModuleDef> modules() { return List.of(new ModuleDef("card", "pay", List.of(), List.of(),
                List.of(Conditions.hasKey("card.key")), false, c -> (order, cents) -> "card-" + order)); }
}
final class OfflineModule implements ModuleManifest {
    public List<ModuleDef> modules() { return List.of(new ModuleDef("offline", "pay", List.of(), List.of(),
                List.of(Conditions.slotEmpty("pay")), true, c -> (order, cents) -> "offline-" + order)); }
}
final class PaymentService {                             // 调用方
    private final PayPort pay; PaymentService(Assembly a) { this.pay = Objects.requireNonNull(a.slots().get("pay")); }
    String pay(String orderId, long cents) {
        if (orderId == null || orderId.isBlank() || cents <= 0) throw new IllegalArgumentException("订单号或金额不对");
        return pay.charge(orderId, cents);
    }
}
final class App {                                        // 装配：启动时一次
    static Assembly boot(Map<String, String> config, Set<String> exclude) {
        List<ModuleManifest> found = new ArrayList<>();
        ServiceLoader.load(ModuleManifest.class).forEach(found::add);
        if (found.isEmpty()) throw new IllegalStateException("一个模块清单都没读到");
        Assembly a = Assembler.assemble(found, config, Map.of(), exclude, Set.of("pay"));
        a.report().forEach(System.out::println);         // 规则 6
        return a;                                        // 停机时调 a.close()
    }
}
```

### 边界情况

- 空输入或 null：订单号、金额不合法抛错；`boot` 读不到任何清单就失败；工厂返回 null 按失败处理。
- 重复：同名模块、同一位置两个实现、同一位置两个兜底都启动失败。
- 配置缺了：渠道不装、兜底顶上，只在报告里说。不许顶替的位置不要放兜底，让规则 7 拦住。
- 并发：装配在启动线程里做一次，装完不可改，请求里只读。
- 超时：骨架没有处理。工厂里要连外部系统时，业务里给它设超时，或改用 [等依赖就绪](S14-wait-for-dependencies.md)。
- 扣款结果不明：不涉及装配。业务里按订单号做幂等，见 [每个 jar 一份清单](../../spring/x2/S32-spring-factories.md) 的调用方。
- 数量：依赖链用递归和列表查找，几百个模块以内没问题。
- 运行中加包：不生效，要重启。

### 和规格卡不一样的地方

- 规格卡禁止在配置文件里写类名清单。这里每个包带一份清单。**这里照本页**：清单和实现同包，不是总清单。
- 规格卡按固定级别定先后。这里是模块两两声明「先于、后于」。**这里照本页**：模块来自不同的包、谁也不知道有几级时更好用；模块全在一个应用里时听规格卡。
- 规格卡要求能按名字屏蔽，名字不存在时告警。这里直接失败。**这里照本页**：要关的常是支付一类模块，拼错了、没关掉，比起不来更糟。
