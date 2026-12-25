# 启动时给每份配置认领一个工厂（SecretBackendMetadataFactory）

[← 返回](README.md) · [规格卡](../../../shapes/S04-claim-chain.md) · 实例 [`Z30-01`](cases/Z30-01.md)，贴合

## 什么时候照它写

启动时手里有一批配置项，每项要由某个工厂造出干活的对象；认不认由工厂自己写代码判断，加一种来源只加一个工厂。
业务例子：对账任务配了多个账单来源（文件服务器、接口），启动时给每个来源造一个拉取器。
什么时候别用：配置里有 `type` 字段、工厂声明自己处理哪个值时，按键查表（S02）。每次请求才挑的，看[先问谁支持再处理](../../spring/x1/S04-argument-resolver-composite.md)。

## 框架固定的流程

工厂清单有两个来路：旧的 bootstrap 方式取容器里这个类型的全部 Bean；配置数据方式从 `spring.factories` 加载：

<!-- src: spring-cloud-vault/spring-cloud-vault-config/src/main/java/org/springframework/cloud/vault/config/VaultConfigDataLocationResolver.java:251-255 -->
```java
@SuppressWarnings({ "unchecked", "rawtypes" })
private static List<SecretBackendMetadataFactory<? super VaultSecretBackendDescriptor>> getSecretBackendMetadataFactories() {
	return (List) SpringFactoriesLoader.loadFactories(SecretBackendMetadataFactory.class,
			VaultConfigDataLocationResolver.class.getClassLoader());
}
```

外层循环跳过没启用的项；没有工厂认领时记一条 warn，跳过这一项，启动照常。

<!-- src: spring-cloud-vault/spring-cloud-vault-config/src/main/java/org/springframework/cloud/vault/config/SecretBackendFactories.java:46-60 -->
```java
for (VaultSecretBackendDescriptor vaultSecretBackendDescriptor : vaultSecretBackendDescriptors) {

	if (!vaultSecretBackendDescriptor.isEnabled()) {
		continue;
	}

	SecretBackendMetadata metadata = createSecretBackendMetadata(factories, vaultSecretBackendDescriptor);

	if (metadata == null) {
		log.warn(String.format("Cannot create SecretBackendMetadata for %s", vaultSecretBackendDescriptor));
		continue;
	}

	accessors.add(metadata);
}
```

对一份配置按清单次序问 `supports`，第一个返回 true 的造对象并停止。后面的即使也认，也问不到。两个方法抛的异常这里不接，直接传出去。

<!-- src: spring-cloud-vault/spring-cloud-vault-config/src/main/java/org/springframework/cloud/vault/config/SecretBackendFactories.java:69-77 -->
```java
SecretBackendMetadata accessor = null;
for (SecretBackendMetadataFactory<? super VaultSecretBackendDescriptor> factory : factories) {

	if (factory.supports(vaultSecretBackendDescriptor)) {
		accessor = factory.createMetadata(vaultSecretBackendDescriptor);
		break;
	}
}
return accessor;
```

## 实现者写什么

一个工厂两个方法：`supports` 判断认不认，`createMetadata` 造对象。

<!-- src: spring-cloud-vault/spring-cloud-vault-config/src/main/java/org/springframework/cloud/vault/config/SecretBackendMetadataFactory.java:49-69 -->
```java
public interface SecretBackendMetadataFactory<T extends VaultSecretBackendDescriptor> {

	/**
	 * Converts a {@link VaultSecretBackendDescriptor} into a
	 * {@link SecretBackendMetadata}.
	 * @param backendDescriptor must not be {@literal null}.
	 * @return the {@link SecretBackendMetadata}.
	 * @see LeasingSecretBackendMetadata
	 */
	SecretBackendMetadata createMetadata(T backendDescriptor);

	/**
	 * Checks whether the {@link VaultSecretBackendDescriptor} is supported by this
	 * {@link SecretBackendMetadataFactory}.
	 * @param backendDescriptor must not be {@literal null}.
	 * @return {@literal true} if the given {@link VaultSecretBackendDescriptor} is
	 * supported.
	 */
	boolean supports(VaultSecretBackendDescriptor backendDescriptor);

}
```

数据库模块的实现按配置对象的类型认领：

<!-- src: spring-cloud-vault/spring-cloud-vault-config-databases/src/main/java/org/springframework/cloud/vault/config/databases/VaultConfigDatabaseBootstrapConfiguration.java:112-121 -->
```java
@Override
public SecretBackendMetadata createMetadata(DatabaseSecretProperties backendDescriptor) {
	return forDatabase(backendDescriptor);
}

@Override
public boolean supports(VaultSecretBackendDescriptor backendDescriptor) {
	return backendDescriptor instanceof DatabaseSecretProperties;
}

```

## 写错了谁来拦

- 编译器只查两个方法的签名。
- `supports` 回答 true 的类型和泛型 `T` 对不上：没有事先检查，到调用 `createMetadata` 时才强制转换失败。
- 漏登记工厂，或 `supports` 写错：只有一条 warn，这一项的秘密不会被取。
- 两个工厂都认：先问到的拿走，不提示。

## 照着写

### 规则

1. 每份启用的配置问遍全部工厂，恰好一个认领才算通过；零个或多个都启动失败，所有问题一次列全。检查：配两个认不出的来源，一条异常里有两个名字。
2. 没启用的跳过，并记下名字。检查：日志里看得到。
3. `supports` 只读配置，不连外部、不抛异常。检查：方法里没有网络调用，缺字段返回 false 或 true，不抛。
4. 认领了就要造得出来：缺必填项在 `create` 里抛错，不返回 null。检查：删掉地址，启动失败并指出来源名。
5. 工厂清单在装配处一次给全、只读；空清单、重名启动失败；结果不依赖清单次序。检查：打乱清单，结果一样。
6. 全部造完才对外发布；中途失败把已造出的关掉。检查：让第二个工厂抛错，第一个拉取器被关闭。
7. 记下「哪个配置由哪个工厂认领」，不打配置值（里面有口令）。检查：日志里只有名字。
8. 业务代码按名字取造好的对象，取不到抛错，不在运行时临时问工厂。检查：调用方拿不到工厂清单。

### 骨架

示意，已编译，未运行（Java 21）。

<!-- skel -->
```java
import java.util.*;

record SourceConfig(String name, boolean enabled, Map<String, String> props) {}

interface StatementFetcher extends AutoCloseable {
    List<String> fetch(String day);
    @Override void close();
}

interface FetcherFactory {
    String name();
    boolean supports(SourceConfig c);
    StatementFetcher create(SourceConfig c);
}

record PrefixFactory(String name, String prefix) implements FetcherFactory {
    // 规则 3：只读配置，缺字段当不认
    public boolean supports(SourceConfig c) {
        return c.props().getOrDefault("url", "").startsWith(prefix);
    }
    public StatementFetcher create(SourceConfig c) {
        // 规则 4：缺必填项就抛，不返回 null
        String account = c.props().get("account");
        if (account == null || account.isBlank())
            throw new IllegalArgumentException("缺 account");
        String url = c.props().get("url");
        return new StatementFetcher() {
            public List<String> fetch(String day) { return List.of(url + "/" + account + "/" + day); }
            public void close() { }
        };
    }
}

final class Fetchers implements AutoCloseable {
    private final Map<String, StatementFetcher> byName;
    private Fetchers(Map<String, StatementFetcher> byName) { this.byName = byName; }

    static Fetchers build(List<SourceConfig> configs, List<FetcherFactory> factories) {
        // 规则 5：清单只读，空或重名失败
        List<FetcherFactory> all = List.copyOf(factories);
        if (all.isEmpty() || all.stream().map(FetcherFactory::name).distinct().count() != all.size())
            throw new IllegalStateException("工厂清单为空或重名");
        Map<SourceConfig, FetcherFactory> plan = new LinkedHashMap<>();
        List<String> problems = new ArrayList<>();
        Set<String> names = new HashSet<>();
        for (SourceConfig c : configs) {
            if (!names.add(c.name())) problems.add(c.name() + ": 来源名重复");
            // 规则 2：停用的跳过并记名
            if (!c.enabled()) { System.out.println("跳过停用来源 " + c.name()); continue; }
            // 规则 1：问遍全部，恰好一个
            List<FetcherFactory> claimers = all.stream().filter(f -> f.supports(c)).toList();
            if (claimers.size() == 1) plan.put(c, claimers.getFirst());
            else problems.add(c.name() + ": 认领者 " + claimers.stream().map(FetcherFactory::name).toList());
        }
        if (!problems.isEmpty()) throw new IllegalStateException(String.join("; ", problems));

        Map<String, StatementFetcher> built = new LinkedHashMap<>();
        for (var e : plan.entrySet()) {
            String source = e.getKey().name();
            try {
                built.put(source, Objects.requireNonNull(e.getValue().create(e.getKey()), "工厂返回 null"));
            } catch (RuntimeException | Error ex) {
                // 规则 6：关掉已造出的
                closeAll(built.values(), ex);
                throw new IllegalStateException("造拉取器失败: " + source, ex);
            }
            // 规则 7：只记名字
            System.out.println(source + " <- " + e.getValue().name());
        }
        return new Fetchers(Map.copyOf(built));
    }

    private static void closeAll(Collection<StatementFetcher> fetchers, Throwable cause) {
        for (StatementFetcher f : fetchers) {
            try { f.close(); } catch (RuntimeException e) { cause.addSuppressed(e); }
        }
    }

    // 规则 8：按名字取，取不到抛错
    StatementFetcher get(String source) {
        StatementFetcher f = byName.get(source);
        if (f == null) throw new NoSuchElementException("没有这个来源: " + source);
        return f;
    }

    @Override public void close() {
        RuntimeException failed = new IllegalStateException("关闭拉取器出错");
        closeAll(byName.values(), failed);
        if (failed.getSuppressed().length > 0) throw failed;
    }
}

final class ReconcileJob {
    private final Fetchers fetchers;
    ReconcileJob(Fetchers fetchers) { this.fetchers = fetchers; }
    int run(String source, String day) {
        return fetchers.get(source).fetch(day).size();   // 之后和订单流水逐笔比对
    }
}

final class Wiring {
    static Fetchers fetchers(List<SourceConfig> configs) {   // 启动时调一次，停机时 close
        return Fetchers.build(configs, List.of(new PrefixFactory("sftp", "sftp://"),
                new PrefixFactory("http", "https://")));
    }
}
```

### 边界情况

- 空输入或 null：没有来源得到空表，业务要求至少一个时另加检查；缺 `url` 没人认领。
- 重复或重入：来源名、工厂名重复都启动失败。
- 并发：装配后只读；拉取器本身能否并发用，由实现保证。
- 失败或超时后结果不明：不涉及：装配阶段不连外部。
- 数量或时间上限：骨架没有处理，连接超时由各拉取器设。
- 长时间运行：配置改了要整个重建 `Fetchers`，旧的用完再关（骨架没有做）。

### 和规格卡不一样的地方

- 框架没人认领时只记 warn 并跳过；听规格卡「无人认领必须有处理」，这里启动失败。
- 规格卡是按序首个认领；本页问遍全部、要求恰好一个。这里照本页：启动时配置是有限的一批，多问几次没有代价，重叠能当场发现。
- 框架按次序停在第一个；业务里确实要有先后时，改回按序认领，并写明为什么谁在前。
