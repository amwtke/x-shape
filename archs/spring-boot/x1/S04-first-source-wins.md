# 同一设置多个来源，按次序取第一个（Binder）

[← 返回](README.md) · [规格卡](../../../shapes/S04-claim-chain.md) · 实例 [`R04+1`](cases/R04+1.md)，贴合；[`Z25-01`](cases/Z25-01.md)、[`Z11-21`](cases/Z11-21.md)，部分 · [直接看「照着写」](#照着写)

## 什么时候照它写

同一个设置能从命令行、环境变量、配置文件、缺省值几处来。要有一张写死的先后表，还要能回答「这个值是哪来的」。
业务例子：对账任务连哪个库、用哪个账号、超时多少。
什么时候别用：几处的值要合并（如名单取并集），那是归并，不是认领。运行中要推送新值，看配置热更新那一类。

## 框架固定的流程

按来源清单逐个问，第一个非 `null` 胜出。

<!-- src: core/spring-boot/src/main/java/org/springframework/boot/context/properties/bind/Binder.java:468-474 -->
```java
		for (ConfigurationPropertySource source : context.getSources()) {
			ConfigurationProperty property = source.getConfigurationProperty(name);
			if (property != null) {
				return property;
			}
		}
		return null;
```

每个来源返回值的同时带上出处。注意：查这个来源时抛错（映射名字或取值）会被忽略，当作它没有。

<!-- src: core/spring-boot/src/main/java/org/springframework/boot/context/properties/source/SpringConfigurationPropertySource.java:77-92 -->
```java
		}
		for (PropertyMapper mapper : this.mappers) {
			try {
				for (String candidate : mapper.map(name)) {
					Object value = getPropertySourceProperty(candidate);
					if (value != null) {
						Origin origin = PropertySourceOrigin.get(this.propertySource, candidate);
						return ConfigurationProperty.of(this, name, value, origin);
					}
				}
			}
			catch (Exception ex) {
				// Ignore
			}
		}
		return null;
```

迁移工具选数据源是同一个写法，候选是固定的几步：专用对象、专用地址、只换账号、主库。

<!-- src: module/spring-boot-flyway/src/main/java/org/springframework/boot/flyway/autoconfigure/FlywayAutoConfiguration.java:159-179 -->
```java
		private DataSource getMigrationDataSource(@Nullable DataSource flywayDataSource,
				@Nullable DataSource dataSource, FlywayConnectionDetails connectionDetails) {
			if (flywayDataSource != null) {
				return flywayDataSource;
			}
			String url = connectionDetails.getJdbcUrl();
			if (url != null) {
				DataSourceBuilder<?> builder = DataSourceBuilder.create().type(SimpleDriverDataSource.class);
				builder.url(url);
				applyConnectionDetails(connectionDetails, builder);
				return builder.build();
			}
			String user = connectionDetails.getUsername();
			if (user != null && dataSource != null) {
				DataSourceBuilder<?> builder = DataSourceBuilder.derivedFrom(dataSource)
					.type(SimpleDriverDataSource.class);
				applyConnectionDetails(connectionDetails, builder);
				return builder.build();
			}
			Assert.state(dataSource != null, "Flyway migration DataSource missing");
			return dataSource;
```

构建工具连 Docker 的来源交错排列：环境变量和构建配置轮着问。地址和证书整套取自同一来源。

<!-- src: buildpack/spring-boot-buildpack-platform/src/main/java/org/springframework/boot/buildpack/platform/docker/configuration/ResolvedDockerHost.java:89-109 -->
```java
		if (environment.get(DOCKER_CONTEXT) != null) {
			DockerContext context = environmentConfiguration.forContext(environment.get(DOCKER_CONTEXT));
			return new ResolvedDockerHost(context.getDockerHost(), context.isTlsVerify(), context.getTlsPath());
		}
		if (connectionConfiguration instanceof DockerConnectionConfiguration.Context contextConfiguration) {
			DockerContext context = environmentConfiguration.forContext(contextConfiguration.context());
			return new ResolvedDockerHost(context.getDockerHost(), context.isTlsVerify(), context.getTlsPath());
		}
		if (environment.get(DOCKER_HOST) != null) {
			return new ResolvedDockerHost(environment.get(DOCKER_HOST), isTrue(environment.get(DOCKER_TLS_VERIFY)),
					environment.get(DOCKER_CERT_PATH));
		}
		if (connectionConfiguration instanceof DockerConnectionConfiguration.Host addressConfiguration) {
			return new ResolvedDockerHost(addressConfiguration.address(), addressConfiguration.secure(),
					addressConfiguration.certificatePath());
		}
		if (environmentConfiguration.getContext().getDockerHost() != null) {
			DockerContext context = environmentConfiguration.getContext();
			return new ResolvedDockerHost(context.getDockerHost(), context.isTlsVerify(), context.getTlsPath());
		}
		return new ResolvedDockerHost(getDefaultAddress());
```

## 实现者写什么

实现一个来源接口，或把来源按想要的次序传进去。后两个例子的来源写死在方法里，加一家要改方法。

## 写错了谁来拦

- 名字拼错等于没配，默认不查。要显式打开「不许有认不得的字段」才在绑定时报错。
- 判断是「不是 `null`」。空串也算有值，会盖住后面的来源。
- 来源是固定步骤时，不记录最后用了哪一步；出问题只能自己推。
- 迁移地址和账号都没给时，落到业务主库。这是合理缺省，但要在日志里说出来。

## 照着写

### 规则

1. 先后表只写在一处，第一个有值的胜出。检查：一个有序列表。
2. 空白串当作没设，全系统一条规定；需要「清空」时另约定专门的词（骨架没有做）。检查：空环境变量不会盖住配置文件。
3. 成套的设置（地址、账号、口令）整套取自同一来源；缺一件，或更优先的来源只给了账号口令，都报错。检查：不会出现甲库地址配乙库口令。
4. 每个值带出处，启动时打出来源和被盖住的来源，秘密值不打。检查：日志里看得到来源名，看不到口令。
5. 某个来源读失败就启动失败，不当成它没有。检查：没有吞异常的 `catch`。
6. 胜出的值格式不对就报错并带出处，不退到下一个来源。检查：超时写成字母时启动失败。
7. 认不得的键（多半是拼错）启动时报错。检查：有已知键清单。
8. 启动时解析一次，装进不可变对象。检查：业务代码拿不到来源对象。

### 骨架

示意，已编译；主路径、失败路径另写测试跑过（Java 21）。

<!-- skel -->
```java
import java.util.*;

record Source(String name, Map<String, String> values) {
    public String toString() { return "Source[" + name + "]"; }   // 规则 4：默认的会打出全部值
}

record Found(String value, String origin, List<String> shadowed) {
    public String toString() { return "来自 " + origin + "，盖住 " + shadowed; }   // 规则 4：不带值
}

record DbTarget(String url, String user, String password, String origin) {
    public String toString() { return "DbTarget[来自 " + origin + "]"; }
}

record ReconSettings(DbTarget db, int timeoutSeconds) {}

final class Settings {
    private static final System.Logger LOG = System.getLogger("settings");
    private static final Set<String> KNOWN = Set.of("recon.db.url", "recon.db.user", "recon.db.password",
            "recon.timeout-seconds");
    private final List<Source> sources;   // 规则 1：次序就是列表次序

    Settings(List<Source> sources) {
        this.sources = List.copyOf(sources);
        for (Source s : this.sources) {
            for (String key : s.values().keySet()) {
                // 规则 7
                if (key.startsWith("recon.") && !KNOWN.contains(key)) {
                    throw new IllegalStateException(s.name() + " 里有认不得的键 " + key);
                }
            }
        }
    }

    Optional<Found> find(String key) {
        String value = null;
        String origin = null;
        List<String> shadowed = new ArrayList<>();
        for (Source s : sources) {
            String v = s.values().get(key);
            if (v == null || v.isBlank()) continue;   // 规则 2
            if (value == null) {
                value = v.strip();
                origin = s.name();
            } else {
                shadowed.add(s.name());
            }
        }
        if (value == null) return Optional.empty();
        Found found = new Found(value, origin, shadowed);
        LOG.log(System.Logger.Level.INFO, key + " " + found);   // 规则 4
        return Optional.of(found);
    }

    // 规则 3：地址在哪个来源胜出，账号口令就从那个来源拿
    DbTarget db() {
        Found url = find("recon.db.url").orElseThrow(() -> new IllegalStateException("缺 recon.db.url"));
        Source from = sources.stream().filter(s -> s.name().equals(url.origin())).findFirst().orElseThrow();
        for (Source s : sources) {
            if (s == from) break;
            for (String key : List.of("recon.db.user", "recon.db.password")) {
                String v = s.values().get(key);
                if (v != null && !v.isBlank()) {   // 不能悄悄丢掉更优先的账号口令
                    throw new IllegalStateException(s.name() + " 给了 " + key + "，地址却来自 " + from.name()
                            + "：三项要一起给");
                }
            }
        }
        return new DbTarget(url.value(), same(from, "recon.db.user"), same(from, "recon.db.password"), from.name());
    }

    private static String same(Source from, String key) {
        String v = from.values().get(key);
        if (v == null || v.isBlank()) throw new IllegalStateException(from.name() + " 给了地址但缺 " + key);
        return v.strip();
    }

    int timeoutSeconds() {
        Found f = find("recon.timeout-seconds").orElseThrow(() -> new IllegalStateException("缺超时设置"));
        // 规则 6：错了就报错，带出处，不带值
        try {
            int n = Integer.parseInt(f.value());
            if (n > 0) return n;
        } catch (NumberFormatException e) {
            LOG.log(System.Logger.Level.DEBUG, "超时不是整数");
        }
        throw new IllegalStateException("recon.timeout-seconds 要是正整数，来自 " + f.origin());
    }
}

interface Ledger { int reconcile(DbTarget db, String day, int timeoutSeconds); }

final class ReconJob {
    private final ReconSettings settings;   // 规则 8：只拿解析好的不可变对象
    private final Ledger ledger;

    ReconJob(ReconSettings settings, Ledger ledger) { this.settings = settings; this.ledger = ledger; }

    int run(String day) {
        return ledger.reconcile(settings.db(), Objects.requireNonNull(day, "day"), settings.timeoutSeconds());
    }
}

final class App {
    // 装配。规则 5：读文件的代码抛错就直接向上，不要换成空 Map
    static ReconJob wire(Map<String, String> commandLine, Map<String, String> env,
            Map<String, String> file, Ledger ledger) {
        Settings settings = new Settings(List.of(
                new Source("命令行", commandLine),
                new Source("环境变量", env),
                new Source("配置文件", file),
                new Source("内置缺省", Map.of("recon.timeout-seconds", "30"))));
        return new ReconJob(new ReconSettings(settings.db(), settings.timeoutSeconds()), ledger);
    }
}
```

### 边界情况

- 空输入或 null：空白当没设；必填项到最后都没有就启动失败。
- 重复或重入：解析无副作用，可重复做。
- 并发：解析在启动线程做完，结果不可变。
- 失败或超时后结果不明：对账超时由 `Ledger` 实现处理；重跑同一天要幂等，骨架没有处理。
- 数量或时间上限：超时要求正整数。
- 拼错的键：只查 `recon.` 开头的；前缀本身拼错查不出来。
- 长时间运行：不重读。要热更新得另做「先校验再整体换」。
- 一个回调抛错：来源读取抛错则启动失败，后面的来源不再读。
- 环境变量名一般不能带点和横线，读环境变量时要先做名字转换。骨架没有处理。

### 和规格卡不一样的地方

- 规格卡的认领者可以各自执行动作。这里只取值，没有副作用。听规格卡的次序和「无人认领统一处理」。
- 规格卡要求认领结果带上是谁认领的。这里落到出处上，照做，并多记被盖住的来源。
