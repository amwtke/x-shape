# 按次序挑一家，点名的优先（CacheType 等）

[← 返回](README.md) · [规格卡](../../../shapes/S03-switchable-policy.md) · 实例 [`Z22-01`](cases/Z22-01.md)、[`Z28-01`](cases/Z28-01.md)、[`Z24-02`](cases/Z24-02.md)、[`Z24-15`](cases/Z24-15.md)，部分 · [直接看「照着写」](#照着写)

## 什么时候照它写

同一件事有两家以上做法，装了哪些随部署包变化。要零配置能跑，也要能点名。几家都装了时，按一张事先定好的先后表取。
业务例子：对账文件的存储，可能是对象存储、SFTP 或本地盘。
什么时候别用：几家都装了时，应该停下来问人、而不是按次序挑的，照 [按依赖探测缺省实现](../../spring/x1/S03-classpath-detect.md)。选错会出钱或合规问题的，必须点名。

## 框架固定的流程

先后表写死在一串 `if` 里，从上往下第一个装了的胜出。

<!-- src: module/spring-boot-http-client/src/main/java/org/springframework/boot/http/client/ClientHttpRequestFactoryBuilder.java:208-223 -->
```java
	static ClientHttpRequestFactoryBuilder<? extends ClientHttpRequestFactory> detect(
			@Nullable ClassLoader classLoader) {
		if (HttpComponentsClientHttpRequestFactoryBuilder.Classes.present(classLoader)) {
			return httpComponents();
		}
		if (JettyClientHttpRequestFactoryBuilder.Classes.present(classLoader)) {
			return jetty();
		}
		if (ReactorClientHttpRequestFactoryBuilder.Classes.present(classLoader)) {
			return reactor();
		}
		if (JdkClientHttpRequestFactoryBuilder.Classes.present(classLoader)) {
			return jdk();
		}
		return simple();
	}
```

点了名就完全不探测。

<!-- src: module/spring-boot-http-client/src/main/java/org/springframework/boot/http/client/autoconfigure/imperative/ImperativeHttpClientAutoConfiguration.java:56-62 -->
```java
		ClientHttpRequestFactoryBuilder<?> builder = (properties.getFactory() != null)
				? properties.getFactory().builder()
				: ClientHttpRequestFactoryBuilder.detect(resourceLoader.getClassLoader());
		if (builder instanceof JdkClientHttpRequestFactoryBuilder jdk && Threading.VIRTUAL.isActive(this.environment)) {
			builder = jdk.withExecutor(new VirtualThreadTaskExecutor("httpclient-"));
		}
		return customize(builder, clientHttpRequestFactoryBuilderCustomizers.orderedStream().toList());
```

缓存的先后表是枚举 `CacheType` 的声明次序：按这个次序挨个导入配置类，前面的装上了，后面的让位（`CacheAutoConfiguration`）。

连接池靠属性条件点名。没写属性时 `matchIfMissing` 放行，写了别家就不装。

<!-- src: module/spring-boot-jdbc/src/main/java/org/springframework/boot/jdbc/autoconfigure/DataSourceConfiguration.java:99-104 -->
```java
	@Configuration(proxyBeanMethods = false)
	@ConditionalOnClass(HikariDataSource.class)
	@ConditionalOnMissingBean(DataSource.class)
	@ConditionalOnProperty(name = "spring.datasource.type", havingValue = "com.zaxxer.hikari.HikariDataSource",
			matchIfMissing = true)
	static class Hikari {
```

同一件事有两种写法（写在地址里，或用专门的配置项）时，两种都给就报错。点了池化却没装库，有专门的异常。

<!-- src: module/spring-boot-r2dbc/src/main/java/org/springframework/boot/r2dbc/autoconfigure/ConnectionFactoryConfigurations.java:146-154 -->
```java
			if (hasPoolUrl(context.getEnvironment())) {
				if (pool.isBound()) {
					throw new MultipleConnectionPoolConfigurationsException();
				}
				return ConditionOutcome.noMatch("URL-based pooling has been configured");
			}
			if (pool.isBound() && !ClassUtils.isPresent("io.r2dbc.pool.ConnectionPool", context.getClassLoader())) {
				throw new MissingR2dbcPoolDependencyException();
			}
```

## 实现者写什么

使用者做三件事：引依赖、写一个点名属性、或自己给一个实现整个顶掉。往先后表里加新的一家做不到，表写死在框架里。

## 写错了谁来拦

- 缓存点了名但没建出来，启动时由一个专门的校验器拦下，消息里带所选类型：

<!-- src: module/spring-boot-cache/src/main/java/org/springframework/boot/cache/autoconfigure/CacheAutoConfiguration.java:99-104 -->
```java
		@Override
		public void afterPropertiesSet() {
			Assert.state(this.cacheManager.getIfAvailable() != null,
					() -> "No cache manager could be auto-configured, check your configuration (caching type is '"
							+ this.cacheProperties.getType() + "')");
		}
```

- 缓存没点名时，一个缓存库都没装也不报错，落到进程内的 Map 实现。用的是哪套，默认日志里看不出（开 `--debug` 看条件报告）。
- 依赖升级间接带进一个排在更前面的库，选中的实现会跟着变（推断，来自「第一个装了的胜出」）。
- 阻塞客户端探测不到任何库时退到最简实现；响应式那一侧的探测会抛错，但自动配置的条件接住它，整块不装（`ConditionalOnClientHttpConnectorBuilderDetection`）。同一类选择，两处兜底行为不同。
- 连接池另有一张给建造器用的次序表，和自动配置那张分开维护，内容不完全一样。自己写时只留一张表。

## 照着写

### 规则

1. 内置的几家写在一张有先后的表里，只在一处声明，名字不重复。`META-INF/services/` 清单只留给使用者，内置适配器不许登记进去，否则会被当成使用者的实现：装两家报「只能有一个」，装一家就绕过了点名和次序。检查：内置件被登记时启动失败。
2. 点名优先。名字不认识、认识但依赖没装，分别报错，不落回探测。检查：两种配错各有一条能看懂的消息。
3. 没点名时按表的次序取第一个装了的；装了不止一家要在日志里列出全部、说出选了谁。检查：放两家时日志里两个名字都在。
4. 一家都没装就启动失败，开发用的兜底要显式打开（或点名）才用；选中的那家建不出来（抛错或返回空）也启动失败，不换下一家。检查：默认配置下没有静默落到本地盘；建造异常没有被 `catch` 后继续。
5. 同一个选择有两种写法时（配置项和地址前缀），同时给就报错。检查：同时给时启动失败。使用者自己写的实现不算「两处」。
6. 启动时选一次，之后只读。每次启动都打一行：用的是谁、内置还是使用者的、在哪里找过使用者的实现、装着哪些内置的。不记带口令的地址。检查：日志里有这一行，里面没有地址。
7. 使用者写了类却忘了登记清单（或清单文件名写错），程序看不出来，会照常用内置的。给一个配置项（本例 `store.require-own=true`）让客户声明「必须用我自己的」，声明了却没收到就启动失败。检查：打开它、去掉清单，启动失败。
8. 每家列几个缺一不可的类，分没装、装全了、只装了一半；任何一家装一半都启动失败并说出缺哪个类。配置和装配的错（半装、名字写错、使用者给了两个、两种写法都给）收在一起一次报全。检查：同时制造三处错，一条异常里三处都有。

### 骨架

示意，已编译；主路径、失败路径另写测试跑过（Java 21）。

<!-- skel -->
```java
import java.util.*;
import java.util.function.Supplier;

// FileStore 实际项目里要 public、单独成文件，使用者的包才实现得了
interface FileStore { void put(String key, byte[] data); }
interface BuiltIn {}   // 规则 1：内置适配器都实现它；使用者的实现不实现

// ── 通用部分：换业务时改类型名和日志里的叫法；devOnly、allowDev 用不上就删 ──
enum Install { FULL, HALF, NONE }
record Probe(Install install, List<String> missing) {}
record Candidate(String name, Supplier<Probe> probe, Supplier<FileStore> create, boolean devOnly) {}
record Named(String key, String name) {}   // 哪条配置点了哪家
record Chosen(String name, FileStore store) {}

final class FileStores {
    private static final System.Logger LOG = System.getLogger("store");
    // errors：调用前已经查出的错，和这里查出的一起报
    static Chosen choose(Named named, boolean allowDev, boolean requireOwn, List<Candidate> ordered,
            List<FileStore> provided, String searched, List<String> errors) {
        // 规则 1：一张有序表，重名报错
        Map<String, Candidate> table = new LinkedHashMap<>();
        for (Candidate c : ordered) {
            if (table.putIfAbsent(c.name(), c) != null) errors.add("存储重名 " + c.name());
        }
        // 规则 8：每家都探一遍；装一半的，不论最后用谁都算错
        Map<String, Install> state = new LinkedHashMap<>();
        for (Candidate c : table.values()) {
            Probe p = c.probe().get();
            state.put(c.name(), p.install());
            if (p.install() == Install.HALF) errors.add(c.name() + " 只装了一半，缺 " + p.missing() + "，补齐或整个删掉");
        }
        List<String> installed = table.keySet().stream().filter(n -> state.get(n) == Install.FULL).toList();
        // 规则 2：名字不认识，不论最后用谁都报
        if (named != null && !table.containsKey(named.name()))
            errors.add(named.key() + " 写了不认识的 " + named.name() + "，可选 " + table.keySet());
        if (provided.size() > 1) errors.add("使用者的实现只能有一个：" + provided.stream().map(s -> s.getClass().getName()).toList());
        Candidate pick = null;
        String how = null;
        if (provided.isEmpty()) {
            if (requireOwn) {
                // 规则 7：声明了必须用自己的，不落到内置
                errors.add("要求用使用者自己的实现，但没收到。找过：" + searched);
            } else if (named != null) {
                // 规则 2：点名了没装就报错，不落回探测
                pick = table.get(named.name());
                how = "点名";
                if (pick != null && state.get(pick.name()) == Install.NONE)
                    errors.add("点名了 " + pick.name() + " 但没装对应的依赖包，请加依赖或改 " + named.key());
            } else {
                // 规则 3 和规则 4：按表序取第一个装全了的，开发兜底要显式打开
                List<String> usable = installed.stream().filter(n -> allowDev || !table.get(n).devOnly()).toList();
                if (usable.isEmpty()) errors.add("没有可用的存储，可选 " + table.keySet());
                else pick = table.get(usable.get(0));
                how = "按次序探测，可用的有 " + usable;
            }
        }
        if (!errors.isEmpty()) throw new IllegalStateException("存储装配失败：\n - " + String.join("\n - ", errors));
        boolean custom = !provided.isEmpty();
        if (custom && named != null) LOG.log(System.Logger.Level.WARNING, named.key() + " 点名的 " + named.name() + " 没用上");
        // 规则 4：建不出来就失败，异常原样向上
        FileStore store = custom ? provided.get(0)
                : Objects.requireNonNull(pick.create().get(), "建造返回空：" + pick.name());
        String name = custom ? "custom:" + store.getClass().getName() : pick.name();
        how = custom ? "使用者的" : "内置，" + how;
        // 规则 6：每次都打，只记名字和选法
        LOG.log(System.Logger.Level.INFO, "对账文件存储 " + name + "（" + how + "）；使用者实现找过：" + searched
                + "；装着的内置 " + installed);
        return new Chosen(name, store);
    }

    // 使用者的实现只从这两处来：代码直接传的、清单登记的
    static List<FileStore> userImpls(FileStore own, ClassLoader loader, List<String> errors) {
        List<FileStore> found = new ArrayList<>();
        if (own != null) found.add(own);
        var listed = ServiceLoader.load(FileStore.class, loader).iterator();
        for (int bad = 0; bad < 100; ) {   // 一项坏了接着读后面的；上限防清单一直读不出
            try {
                if (!listed.hasNext()) break;
                FileStore s = listed.next();
                // 规则 1：内置件混进清单就报错
                if (s instanceof BuiltIn) errors.add("内置适配器不能登记到清单：" + s.getClass().getName());
                else found.add(s);
            } catch (ServiceConfigurationError | LinkageError e) {   // 类名写错、类不是 public、缺父类等
                errors.add("清单加载失败：" + e.getMessage()); bad++;
            }
        }
        return found;
    }

    // 规则 8：全在才算装全，全不在才算没装，其余都是一半
    static Supplier<Probe> requires(ClassLoader loader, String... classes) {
        return () -> {
            List<String> missing = new ArrayList<>();
            boolean broken = false;
            for (String name : classes) {
                try {
                    Class.forName(name, false, loader);
                } catch (ClassNotFoundException e) {
                    missing.add(name);
                } catch (LinkageError e) {   // 类在，父类或接口缺了
                    broken = true;
                    missing.add(name + "（" + e + "）");
                }
            }
            if (missing.isEmpty()) return new Probe(Install.FULL, missing);
            boolean none = !broken && missing.size() == classes.length;
            return new Probe(none ? Install.NONE : Install.HALF, missing);
        };
    }
}

// ── 以下是本例特有的：配置项的写法、业务类、具体几家 ──
final class SampleStore implements FileStore, BuiltIn {   // 占位；真实项目每家一个类
    public void put(String key, byte[] data) {}
}
final class ReconciliationExport {
    private final Chosen chosen;   // 规则 7：final，运行中不换

    ReconciliationExport(Chosen chosen) { this.chosen = chosen; }

    String export(String batchNo, byte[] content) {
        Objects.requireNonNull(batchNo, "batchNo");
        String key = "recon/" + batchNo + ".csv";   // 批次号定键，重跑覆盖同一个文件
        chosen.store().put(key, content);           // 抛错就向上，不换一家再写
        return chosen.name() + ":" + key;           // 调用方记下写到了哪家
    }
}

final class App {
    // 规则 5：store.url 形如 sftp:地址 时也算点名，和 store.type 只能给一个
    static Named named(Map<String, String> config, List<String> errors) {
        String type = config.getOrDefault("store.type", "").strip();
        String url = config.getOrDefault("store.url", "").strip();
        int colon = url.indexOf(':');
        if (!type.isEmpty() && colon > 0) errors.add("store.type 和 store.url 的前缀只能给一个");
        if (!type.isEmpty()) return new Named("store.type", type);
        if (url.isEmpty()) return null;
        if (colon > 0) return new Named("store.url", url.substring(0, colon));
        errors.add("认不出 store.url 是哪家：写成 名字:地址，或另给 store.type");
        return null;
    }

    // 启动时调一次。own 是代码里直接传进来的，没有传 null
    static ReconciliationExport wire(Map<String, String> config, FileStore own, ClassLoader loader) {
        List<String> errors = new ArrayList<>();
        List<FileStore> provided = FileStores.userImpls(own, loader, errors);
        String searched = "代码传入、META-INF/services/" + FileStore.class.getName();
        // 规则 7：拼错的值不能当 false
        String require = config.getOrDefault("store.require-own", "false").strip();
        if (!require.equals("true") && !require.equals("false")) errors.add("store.require-own 只能是 true 或 false");
        List<Candidate> ordered = List.of(
                new Candidate("oss", FileStores.requires(loader, "com.example.oss.Client", "com.example.oss.Signer"),
                        SampleStore::new, false),
                new Candidate("sftp", FileStores.requires(loader, "com.example.sftp.Client", "com.example.sftp.Session"),
                        SampleStore::new, false),
                new Candidate("local", FileStores.requires(loader), SampleStore::new, true));
        return new ReconciliationExport(FileStores.choose(named(config, errors),
                "true".equals(config.get("store.allow-dev")), require.equals("true"),
                ordered, provided, searched, errors));
    }
}
```

### 边界情况

- 空输入或 null：空白的 `store.type`、`store.url` 当没给，`store.require-own` 给了就只能是 `true` 或 `false`；批次号为空直接报错。
- 重复或重入：同一批次重跑写同一个键。并发：启动后只读；存储实现自己保证线程安全。
- 失败或超时后结果不明：异常抛给调用方，用同一家、同一个键重写。超时在存储实现里设。数量或时间上限：不涉及：候选固定几家。长时间运行：不换实现。换了要重启，旧文件还在旧存储里，所以返回值带上是哪家。
- 一个回调抛错：`probe`、`create` 抛错，启动失败；使用者类构造抛错会收进那一次报全的消息；前面没有建过别的东西，无需收拾。清单里有坏项会报出来并接着读后面的；坏的那项若正是使用者唯一的实现，开了 `store.require-own` 会同时报「没收到」。
- 适配器引用 SDK 类型：每家单独一个类，只在 `create` 里 `new` 它；`choose` 和装配处的字段、参数、返回值不出现 SDK 类型，免得缺包时在报出友好消息之前就 `NoClassDefFoundError`。
- 使用者没登记：代码分不出「没写」和「忘了登记」。部署时看规则 6 那行是不是「使用者的」，或打开 `store.require-own`。
- 探测抓不到：没写进清单、只在方法体里调用或只出现在方法参数、返回值、字段类型里的依赖类（`Class.forName` 加载这家的类时不会去找它们，会算装全了，用到时才 `NoClassDefFoundError`；要查就把它们也列进清单）、版本不配（调用时才 `NoSuchMethodError`）、本地库、静态初始化出错、地址口令配错。必需类全缺时算「没装」，哪怕这家别的包还在。

### 两页一起用时

和 [使用者自己给了，默认整组退让](S03-back-off-when-provided.md) 合用，就是本页的骨架：`userImpls` 收使用者的（代码直接传，或放一个包进来、包里带清单），`choose` 先问使用者给没给，没给才走候选表。使用者给了、配置又点名了内置的，用使用者的并告警。只装了一半和名字写错照样启动失败：使用者用不上那家也一样，因为半装多半是依赖出了问题，放过去以后换回内置才发现。`store.type`、`store.url` 只用来点内置的几家；使用者的实现要地址就另起配置键，否则 `store.url=https://…` 会报「写了不认识的 https」。不要把 `choose` 包进那一页的 `DefaultGroup.build`：使用者给了时 `build` 不会跑，半装和错名就查不到。

### 和规格卡不一样的地方

- 本页是规格卡「启动时挑定」那一档，照 R14、硬规则 9 和 10：使用者给的优先于点名，点名优先于表序；使用者给两个启动失败；生产上一家正式实现都没装也启动失败，本地盘要显式打开或点名才用；定了以后只读，日志记下用的是谁、怎么选的。照本页：换一家本来就要改依赖或配置后重启；需求要在线切换时听规格卡。
- 规格卡硬规则 3 要求名字用枚举或常量。骨架里 `"oss"`、`"sftp"`、`"local"` 是字面量。听规格卡：定义成常量，配置值仍按这些名字对。
- 规格卡 R13 要求每家接入前过同一套契约测试，本页没写。听规格卡：每个存储实现用同一组写入、同键重写的样本测一遍。
