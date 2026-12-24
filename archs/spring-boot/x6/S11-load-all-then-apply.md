# 几份配置全部读到、查完才一次生效（ConfigDataEnvironment）

[← 返回](README.md) · [规格卡](../../../shapes/S11-validate-then-commit.md) · 实例 [`Z02-01`](cases/Z02-01.md)，部分；[`Z04-09`](cases/Z04-09.md)，部分 · [直接看「照着写」](#照着写)

部分在哪：`Z02-01` 的检查项写死，属性源是逐个加进去的；`Z04-09` 只查「加载得出来」。

## 什么时候照它写

本页管的是**几份来源凑齐**：配置分在基础文件、环境文件、本地覆盖、配置中心几个地方，缺一份必需的就什么都别生效。业务例子：支付服务的渠道、超时、限额分三份放，少了环境那份不能拿着默认值上线。
什么时候别用：一张表在后台改完、整张换新（带版本号、并发发布、多实例），用[整张换新](../../own/x6/S11-swap-whole-table.md)。只有一批待改的数据，用 [副本上改、校验后换](../../spring/x6/S11-stage-then-commit.md)。换证书、路由表这类活对象，用 [先建好试过再换](S11-rebuild-then-swap.md)。

## 框架固定的流程

分轮展开，因为读哪些文件要看前面文件里写的平台和 profile。最后一步才碰 `Environment`。

<!-- src: core/spring-boot/src/main/java/org/springframework/boot/context/config/ConfigDataEnvironment.java:225-237 -->
```java
void processAndApply() {
	ConfigDataImporter importer = new ConfigDataImporter(this.logFactory, this.notFoundAction, this.resolvers,
			this.loaders);
	registerBootstrapBinder(this.contributors, null, DENY_INACTIVE_BINDING);
	ConfigDataEnvironmentContributors contributors = processInitial(this.contributors, importer);
	ConfigDataActivationContext activationContext = createActivationContext(
			contributors.getBinder(null, BinderOption.FAIL_ON_BIND_TO_INACTIVE_SOURCE));
	contributors = processWithoutProfiles(contributors, importer, activationContext);
	activationContext = withProfiles(contributors, activationContext);
	contributors = processWithProfiles(contributors, importer, activationContext);
	applyToEnvironment(contributors, activationContext, importer.getLoadedLocations(),
			importer.getOptionalLocations());
}
```

写入之前先做两项检查：有没有不许出现的属性，必需位置是不是都读到了。

<!-- src: core/spring-boot/src/main/java/org/springframework/boot/context/config/ConfigDataEnvironment.java:327-342 -->
```java
private void applyToEnvironment(ConfigDataEnvironmentContributors contributors,
		ConfigDataActivationContext activationContext, Set<ConfigDataLocation> loadedLocations,
		Set<ConfigDataLocation> optionalLocations) {
	checkForInvalidProperties(contributors);
	checkMandatoryLocations(contributors, activationContext, loadedLocations, optionalLocations);
	MutablePropertySources propertySources = this.environment.getPropertySources();
	applyContributor(contributors, activationContext, propertySources);
	DefaultPropertiesPropertySource.moveToEnd(propertySources);
	Profiles profiles = activationContext.getProfiles();
	Assert.state(profiles != null, "'profiles' must not be null");
	this.logger.trace(LogMessage.format("Setting default profiles: %s", profiles.getDefault()));
	this.environment.setDefaultProfiles(StringUtils.toStringArray(profiles.getDefault()));
	this.logger.trace(LogMessage.format("Setting active profiles: %s", profiles.getActive()));
	this.environment.setActiveProfiles(StringUtils.toStringArray(profiles.getActive()));
	this.environmentUpdateListener.onSetProfiles(profiles);
}
```

生效是逐个 `addLast` 并回调监听器，不是整体替换：

<!-- src: core/spring-boot/src/main/java/org/springframework/boot/context/config/ConfigDataEnvironment.java:347-362 -->
```java
for (ConfigDataEnvironmentContributor contributor : contributors) {
	PropertySource<?> propertySource = contributor.getPropertySource();
	if (contributor.getKind() == ConfigDataEnvironmentContributor.Kind.BOUND_IMPORT && propertySource != null) {
		if (!contributor.isActive(activationContext)) {
			this.logger
				.trace(LogMessage.format("Skipping inactive property source '%s'", propertySource.getName()));
		}
		else {
			this.logger
				.trace(LogMessage.format("Adding imported property source '%s'", propertySource.getName()));
			propertySources.addLast(propertySource);
			this.environmentUpdateListener.onPropertySourceAdded(propertySource, contributor.getLocation(),
					contributor.getResource());
		}
	}
}
```

找不到时怎么办：写了 `optional:` 的跳过；其余听全局设置，缺省是报错，`spring.config.on-not-found=ignore` 会让必需的缺了也放过。

<!-- src: core/spring-boot/src/main/java/org/springframework/boot/context/config/ConfigDataImporter.java:138-152 -->
```java
private void handle(ConfigDataNotFoundException ex, ConfigDataLocation location,
		@Nullable ConfigDataResource resource) {
	if (ex instanceof ConfigDataResourceNotFoundException notFoundException) {
		ex = notFoundException.withLocation(location);
	}
	getNotFoundAction(location, resource).handle(this.logger, ex);
}

private ConfigDataNotFoundAction getNotFoundAction(ConfigDataLocation location,
		@Nullable ConfigDataResource resource) {
	if (location.isOptional() || (resource != null && resource.isOptional())) {
		return ConfigDataNotFoundAction.IGNORE;
	}
	return this.notFoundAction;
}
```

日志配置的覆盖也是这个路子：全部建进列表，最后一次 `reconfigure`。

<!-- src: core/spring-boot/src/main/java/org/springframework/boot/logging/log4j2/Log4J2LoggingSystem.java:289-307 -->
```java
private void reconfigure(String location, List<String> overrides) {
	Assert.notNull(location, "'location' must not be null");
	try {
		List<Configuration> configurations = new ArrayList<>();
		ResourceLoader resourceLoader = ApplicationResourceLoader.get(getClassLoader());
		configurations.add(load(resourceLoader, location));
		for (String override : overrides) {
			Configuration overrideConfiguration = loadOverride(resourceLoader, override);
			if (overrideConfiguration != null) {
				configurations.add(overrideConfiguration);
			}
		}
		this.loggerContext.reconfigure(mergeConfigurations(configurations));
	}
	catch (Exception ex) {
		throw new IllegalStateException("Could not initialize Log4J2 logging from %s%s".formatted(location,
				(overrides.isEmpty() ? "" : " with overrides " + overrides)), ex);
	}
}
```

覆盖项的 `optional:` 只在资源 `exists()` 为假或抛 `FileNotFoundException` 时跳过（`loadOverride`）。本地文件在但写坏了照样抛错。

## 实现者写什么

在配置里列位置，可缺的加 `optional:`。要接别的来源，写位置解析器和加载器。阶段和写入前的检查不能加。

## 写错了谁来拦

- 必需的缺了：缺省在写入任何属性源之前报错。开了全局忽略就静默继续。
- 可选的缺了：跳过，只有 trace 级日志。拼错一个可选文件名，没人告诉你。
- 日志覆盖任一必需项加载失败：抛错，带位置，不换。
- 键名拼错（`timeout` 写成 `tiemout`）：这里的检查不管。
- 监听器在写入途中抛错：后面的属性源不再加。启动会因此失败。自己做热更新时不要照抄。

## 照着写

### 规则

1. 全部读进草稿，读完、查完才生效；有任何问题，现行配置一个键都不变。检查：第三份读失败，前两份的值查不到。
2. 只有写明 `optional:` 的、并且确实不存在，才跳过；跳过的逐条记下。在但读不了、解析不了一律失败。不提供「全局忽略缺失」开关。检查：可选文件写坏，装载失败。
3. 整体检查可以插入新项，问题收齐一次报出，带来源位置；不认识的键算错。检查：拼错键名，报错里有文件名和键名。
4. 生效是换一个不可变对象的引用；一笔业务只取一次。检查：处理途中换配置，同一笔订单读到的值来自同一版。
5. 同一时间只有一个装载；运行中装载失败保留旧的并告警；启动时第一次失败就启动不了。检查：推一份坏配置，服务照旧，告警一条。
6. 整次装载一个总期限，剩余时间传给加载器；被中断就还原中断标记并退出。检查：让第一份耗尽时间，后面的不再读。
7. 配置值不进日志、异常和 `toString`，报错只带键名、位置、异常类名。检查：日志里搜不到密钥值。
8. 通知放在生效之后，一个监听器抛错不影响其余，也不回滚。检查：第一个监听器抛错，第二个仍收到。

### 骨架

示意，已编译，运行过成功、拼错键、缺必需文件三条路（Java 21）。

<!-- skel -->
```java
import java.time.*;
import java.util.*;
import java.util.concurrent.atomic.*;
import java.util.function.*;
record Location(String name, boolean optional) {
    static Location parse(String s) {                         // "optional:local" 这种写法
        return s.startsWith("optional:") ? new Location(s.substring(9), true) : new Location(s, false);
    }
}
interface Loader {   // 只有「确实不存在」返回空；读不了、解析不了一律抛
    Optional<Map<String, String>> load(String name, Duration timeLeft) throws Exception;
}
interface Check { List<String> problems(Map<String, Entry> merged); }   // 只看，不改
record Entry(String value, String from) {
    @Override public String toString() { return "Entry[" + from + "]"; }          // 规则 7
}
record Settings(long version, Map<String, Entry> entries, List<String> skipped) {
    String get(String key) { Entry e = entries.get(key); return e == null ? null : e.value(); }
    @Override public String toString() { return "Settings[v" + version + ", " + entries.keySet() + "]"; }
}
final class ConfigRejected extends RuntimeException { ConfigRejected(List<String> p) { super("配置没有生效：" + String.join("；", p)); } }
final class ConfigCenter {
    private final List<Location> first;
    private final Function<Map<String, Entry>, List<Location>> next;  // 前一批的内容决定后一批读谁
    private final Loader loader;
    private final List<Check> checks;
    private final List<Consumer<Settings>> listeners;
    private final Duration budget;
    private final AtomicReference<Settings> current = new AtomicReference<>();
    ConfigCenter(List<String> first, Function<Map<String, Entry>, List<Location>> next, Loader loader,
                 List<Check> checks, List<Consumer<Settings>> listeners, Duration budget) {
        this.first = first.stream().map(Location::parse).toList();
        this.next = Objects.requireNonNull(next);
        this.loader = Objects.requireNonNull(loader);
        this.checks = List.copyOf(checks);
        this.listeners = List.copyOf(listeners);
        this.budget = Objects.requireNonNull(budget);
        if (this.first.isEmpty() || this.checks.isEmpty())
            throw new IllegalArgumentException("至少要有一个位置和一项检查");
    }
    synchronized Settings reload() {                          // 规则 5：一次只有一个在装
        long deadline = System.nanoTime() + budget.toNanos(); // 规则 6：总期限
        Map<String, Entry> staged = new LinkedHashMap<>();    // 规则 1：草稿，外面看不到
        List<String> problems = new ArrayList<>();
        List<String> skipped = new ArrayList<>();
        Set<String> seen = new HashSet<>();
        readAll(first, staged, problems, skipped, seen, deadline);
        if (problems.isEmpty())                               // 前一批有缺，就不靠它推下一批
            try { readAll(next.apply(Collections.unmodifiableMap(staged)), staged, problems, skipped, seen, deadline); }
            catch (ConfigRejected ex) { throw ex; }
            catch (RuntimeException ex) { problems.add("推不出下一批读谁 " + ex.getClass().getName()); }
        if (problems.isEmpty())
            for (Check c : checks) {                                       // 规则 3：问题收齐再报
                try { problems.addAll(c.problems(Collections.unmodifiableMap(staged))); }
                catch (RuntimeException ex) { problems.add("检查项自己出错 " + ex.getClass().getName()); }
            }
        if (!problems.isEmpty()) throw new ConfigRejected(problems);       // 规则 1：旧的原样
        long version = current.get() == null ? 1 : current.get().version() + 1;
        Settings settings = new Settings(version, Map.copyOf(staged), List.copyOf(skipped));
        current.set(settings);                                // 规则 4：唯一的生效点
        System.out.println(settings + " 生效，跳过：" + skipped);           // 规则 2：跳过要记
        for (Consumer<Settings> listener : listeners) {       // 规则 8：生效以后才通知，互不连累
            try { listener.accept(settings); }
            catch (RuntimeException ex) { System.err.println("配置监听器失败 " + ex.getClass().getName()); }
        }
        return settings;
    }
    private void readAll(List<Location> locations, Map<String, Entry> staged, List<String> problems,
                         List<String> skipped, Set<String> seen, long deadline) {
        for (Location l : locations) {
            if (!seen.add(l.name())) {                        // 同一位置只读一次
                if (!l.optional() && skipped.contains(l.name() + "（不存在）"))
                    problems.add(l.name() + "：必需，但不存在");   // 先按可选跳过了，后面又点名必需
                continue;
            }
            long left = deadline - System.nanoTime();
            if (left <= 0) { problems.add(l.name() + "：总时间用完，没读"); continue; }
            try {
                Optional<Map<String, String>> found = loader.load(l.name(), Duration.ofNanos(left));
                if (found.isPresent()) found.get().forEach((k, v) -> staged.put(k, new Entry(v, l.name())));
                else if (l.optional()) skipped.add(l.name() + "（不存在）");      // 规则 2
                else problems.add(l.name() + "：必需，但不存在");
            } catch (InterruptedException ex) {
                Thread.currentThread().interrupt();           // 规则 6：还原标记并退出
                throw new ConfigRejected(List.of("装载被中断"));
            } catch (Exception ex) {                          // 规则 2：可选也不许是坏的；规则 7
                problems.add(l.name() + "：读取或解析失败 " + ex.getClass().getName());
            }
        }
    }
    Settings current() { Settings s = current.get();
        if (s == null) throw new IllegalStateException("配置还没装载成功");
        return s;
    }
}
final class Checks {                                          // 装配：启动时列清楚查什么
    static Check known(Set<String> required, Set<String> optional) {
        return merged -> {
            List<String> out = new ArrayList<>();
            for (String key : required) if (!merged.containsKey(key)) out.add("缺少 " + key);
            merged.forEach((k, e) -> {                        // 规则 3：拼错的键要指出在哪
                if (!required.contains(k) && !optional.contains(k)) out.add(e.from() + " 里有不认识的键 " + k);
            });
            return out;
        };
    }
}
final class PaymentService {                                  // 调用方
    private final ConfigCenter config; PaymentService(ConfigCenter config) { this.config = config; }
    String pay(String orderId) {
        Settings s = config.current();                        // 规则 4：一笔订单只取一次
        return orderId + " 走 " + s.get("pay.channel") + "，超时 " + s.get("pay.timeout");
    }
    boolean onConfigPushed() {  /* 热更新入口 */
        try { config.reload(); return true; }
        catch (RuntimeException ex) { System.err.println("告警：" + (ex instanceof ConfigRejected ? ex.getMessage() : ex.getClass().getName())); return false; }  // 规则 5、7
    }
}
final class Wiring {                                          // 装配：启动时装第一版
    static PaymentService start(Loader loader) {
        Check keys = Checks.known(Set.of("pay.channel", "pay.timeout"), Set.of("pay.limit"));
        ConfigCenter config = new ConfigCenter(List.of("base", "env", "optional:local"), m -> List.of(), loader,
                List.of(keys), List.of(), Duration.ofSeconds(10));
        config.reload();                                      // 规则 5：第一次失败直接抛出去，启动不了
        return new PaymentService(config);
    }
}
```

### 边界情况

- 位置清单或检查清单为空：构造时报错。文件存在但为空：算读到了，缺键由检查发现。
- 同一位置写两次：只读一次；先按可选跳过、后面又按必需点名的，算缺失。同一个键在多份里：后读的盖前面的。
- 第二批位置由第一批内容推出；第一批有问题就不再往下读，报错可能不是全部。
- 并发：装载串行，读者无锁。
- 加载器卡住：骨架只能在两份之间查期限，加载器自己要按传入的时间设超时。
- 监听器慢：会占住装载锁。监听器里只发信号。
- 监听器失败后它自己可能还是旧值：骨架只记日志，业务里要补一个重试或让它每次现取。
- 多实例：各装各的，会有短暂新旧并存；要同时切换，骨架没有处理。

### 和规格卡不一样的地方

- 框架逐个写进 `Environment`。启动阶段没有读者，问题不大；运行中热更新听规格卡，一次换引用。
- 规格卡假定新状态已经在手里。这里多一步「收齐」，缺失和可选按本页规则 2。
- 框架有全局忽略开关。业务代码听规格卡：必需输入缺了就不提交。
