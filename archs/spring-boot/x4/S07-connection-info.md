# 几处给的连接信息翻成一个接口（ConnectionDetails）

[← 返回](README.md) · [规格卡](../../../shapes/S07-neutral-ir.md) · 实例 [`R07+1`](cases/R07+1.md)，贴合 · [`Z07-01`](../x1/cases/Z07-01.md)，贴合 · [`Z24-06`](cases/Z24-06.md)，部分

## 什么时候照它写

数据库、消息队列的地址和口令有时写在配置文件，有时由容器环境给，有时从注册中心拿。建连接的代码只想认一种。
业务例子：订单服务建连接池，本地开发连容器里的库，线上从注册中心拿地址。
什么时候别用：普通配置项按层覆盖、逐项取值，见 [按键取值](../../spring/x4/S07-property-source.md)。连接信息运行中会变、要换连接池，本页不管。

## 框架固定的流程

每种服务定一个接口，建客户端的代码只读它。配置文件也只是其中一种实现，没有别人提供时才装上。

<!-- src: module/spring-boot-jdbc/src/main/java/org/springframework/boot/jdbc/autoconfigure/DataSourceAutoConfiguration.java:70-74 -->
```java
@Bean
@ConditionalOnMissingBean(JdbcConnectionDetails.class)
PropertiesJdbcConnectionDetails jdbcConnectionDetails(DataSourceProperties properties) {
	return new PropertiesJdbcConnectionDetails(properties);
}
```

配置文件版只是转给配置对象的几个 `determine` 方法；地址没写时，那里可能推出一个内嵌库地址。

<!-- src: module/spring-boot-jdbc/src/main/java/org/springframework/boot/jdbc/autoconfigure/PropertiesJdbcConnectionDetails.java:23-36 -->
```java
@Override
public @Nullable String getUsername() {
	return this.properties.determineUsername();
}

@Override
public @Nullable String getPassword() {
	return this.properties.determinePassword();
}

@Override
public String getJdbcUrl() {
	return this.properties.determineUrl();
}
```

外部来源（容器、测试容器）按来源对象找工厂，逐个问。同一个来源对象上给出两份同类信息就抛错。

<!-- src: core/spring-boot-autoconfigure/src/main/java/org/springframework/boot/autoconfigure/service/connection/ConnectionDetailsFactories.java:74-87 -->
```java
Map<Class<?>, ConnectionDetails> result = new LinkedHashMap<>();
for (Registration<S, ?> registration : registrations) {
	ConnectionDetails connectionDetails = registration.factory().getConnectionDetails(source);
	if (connectionDetails != null) {
		Class<?> connectionDetailsType = registration.connectionDetailsType();
		ConnectionDetails previous = result.put(connectionDetailsType, connectionDetails);
		Assert.state(previous == null, () -> "Duplicate connection details supplied for %s"
			.formatted(connectionDetailsType.getName()));
	}
}
if (required && result.isEmpty()) {
	throw new ConnectionDetailsNotFoundException(source);
}
return Map.copyOf(result);
```

这个检查只管**一个来源对象**。两个容器各给一份，会登记成两个同类对象；推断：要到注入时才因为不唯一而失败。工厂加载失败只记日志，那种连接信息就像没人给过。

连接池另有一段配置是按池的类型绑定的，里面也能写地址账号。为了让外部来源盖过它，框架在建好以后再写一遍。

<!-- src: module/spring-boot-jdbc/src/main/java/org/springframework/boot/jdbc/autoconfigure/JdbcConnectionDetailsBeanPostProcessor.java:40-48 -->
```java
public Object postProcessBeforeInitialization(Object bean, String beanName) throws BeansException {
	if (this.dataSourceClass.isInstance(bean) && "dataSource".equals(beanName)) {
		JdbcConnectionDetails connectionDetails = this.connectionDetailsProvider.getObject();
		if (!(connectionDetails instanceof PropertiesJdbcConnectionDetails)) {
			return processDataSource((T) bean, connectionDetails);
		}
	}
	return bean;
}
```

<!-- src: module/spring-boot-jdbc/src/main/java/org/springframework/boot/jdbc/autoconfigure/HikariJdbcConnectionDetailsBeanPostProcessor.java:26-36 -->
```java
@Override
protected Object processDataSource(HikariDataSource dataSource, JdbcConnectionDetails connectionDetails) {
	dataSource.setJdbcUrl(connectionDetails.getJdbcUrl());
	dataSource.setUsername(connectionDetails.getUsername());
	dataSource.setPassword(connectionDetails.getPassword());
	String driverClassName = connectionDetails.getDriverClassName();
	if (driverClassName != null) {
		dataSource.setDriverClassName(driverClassName);
	}
	return dataSource;
}
```

只有名叫 `dataSource`、类型是那四种池之一的对象会被改写，别的静默不动。

## 实现者写什么

新来源写一个工厂，把自己的东西翻成接口的几个取值方法，并登记。接口本身不管口令怎么打印；工厂接口只在文档里要求**来源对象**有可读的 `toString`。

<!-- src: core/spring-boot-docker-compose/src/main/java/org/springframework/boot/docker/compose/service/connection/DockerComposeServiceConnectionsApplicationListener.java:59-67 -->
```java
for (RunningService runningService : runningServices) {
	DockerComposeConnectionSource source = new DockerComposeConnectionSource(runningService, environment);
	this.factories.getConnectionDetails(source, false).forEach((connectionDetailsType, connectionDetails) -> {
		register(registry, runningService, connectionDetailsType, connectionDetails);
		this.factories.getConnectionDetails(connectionDetails, false)
			.forEach((adaptedType, adaptedDetails) -> register(registry, runningService, adaptedType,
					adaptedDetails));
	});
}
```

## 写错了谁来拦

少实现没有默认值的取值方法：编译不过。一个来源给两份：启动时抛错。两个来源各给一份：上面那处不查。工厂加载失败、池改名：没人拦。

## 照着写

### 规则

1. 建连接的代码只接收一个中立类型，看不到来源。检查：建池处没有按来源分支。
2. 优先级写死：容器和注册中心是外部来源，盖过配置文件；同一档两处都给，启动失败。检查：容器和注册中心同时给，起不来。
3. 一套连接信息整套来自一处，不按字段拼。检查：外部给地址时，不会配上文件里的口令。
4. 启动日志打出选了哪个来源、忽略了哪个。检查：日志里能看到「忽略了 配置文件」。
5. 口令用专门类型，打印、异常消息里都没有它；地址只打协议、主机和端口，认不准就整个不打。检查：打印任一对象和建池失败的异常都搜不到口令。
6. 谁都没给就启动失败，不猜默认地址。检查：空配置时错误里列出问过的来源。
7. 连接信息在建池时一次给全，不在建好以后按名字或类型去改。检查：全库没有对已建连接池改地址口令的代码。

### 骨架

示意，已编译并跑过选中、盖过、冲突三条路径（Java 21）。

<!-- skel -->
```java
import java.util.*;
import java.util.regex.*;

// 规则 5：口令有自己的类型，打印出来是占位符
record Secret(String value) {
    Secret { Objects.requireNonNull(value, "password"); }
    @Override public String toString() { return "****"; }
}

// 规则 1：装配只认这一个类型；规则 3：一套信息要么齐全，要么建不出来
record DbConnection(String url, String user, Secret password, String origin) {
    DbConnection {
        if (url == null || url.isBlank()) throw new IllegalArgumentException(origin + ": 缺地址");
        if (user == null || user.isBlank()) throw new IllegalArgumentException(origin + ": 缺账号");
        Objects.requireNonNull(password, origin + ": 缺口令");
    }
    // 规则 5：各家地址把口令放的位置不同（账号段、查询串、分号参数），只放行认得的「协议//主机:端口」
    private static final Pattern HOST = Pattern.compile("^((?:[a-z0-9]+:)+//[A-Za-z0-9._-]+(?::\\d+)?)(?:[/?;].*)?$");
    @Override public String toString() {
        Matcher m = HOST.matcher(url);
        String safe = !url.contains("@") && m.matches() ? m.group(1) : "(地址不打印)";
        return "DbConnection[" + safe + ", user=" + user + ", from=" + origin + "]";
    }
}

enum Kind { EXTERNAL, FILE }

interface ConnectionSource {
    String name();
    Kind kind();
    Optional<DbConnection> find(String service);             // 这里没有就返回空；读错了抛异常
}

record FileSource(Map<String, String> props) implements ConnectionSource {
    public String name() { return "配置文件"; }
    public Kind kind() { return Kind.FILE; }
    public Optional<DbConnection> find(String service) {
        String url = props.get(service + ".url");
        if (url == null) {                                   // 规则 3：只给了一半要报出来，不当作没给
            if (props.containsKey(service + ".user") || props.containsKey(service + ".password"))
                throw new IllegalStateException("配置文件里 " + service + " 有账号或口令，缺 url");
            return Optional.empty();
        }
        String password = props.get(service + ".password");
        if (password == null) throw new IllegalStateException("配置文件里 " + service + " 缺 password");
        return Optional.of(new DbConnection(url, props.get(service + ".user"), new Secret(password), name()));
    }
    @Override public String toString() { return name(); }    // 规则 5：不打整张配置表
}

record Endpoint(String host, int port, String user, Secret password) {}

// 容器和注册中心各自的翻译件，形状一样：拿到端点，翻成 DbConnection
record EndpointSource(String name, Map<String, Endpoint> endpoints) implements ConnectionSource {
    public Kind kind() { return Kind.EXTERNAL; }
    public Optional<DbConnection> find(String service) {
        return Optional.ofNullable(endpoints.get(service)).map(e -> new DbConnection(
                "jdbc:postgresql://" + e.host() + ":" + e.port() + "/" + service, e.user(), e.password(), name));
    }
}

final class ConnectionResolver {
    private final List<ConnectionSource> sources;
    ConnectionResolver(List<ConnectionSource> sources) {
        this.sources = List.copyOf(sources);
        Set<String> names = new HashSet<>();
        for (ConnectionSource s : this.sources)
            if (!names.add(s.name())) throw new IllegalStateException("来源重名: " + s.name());
    }
    DbConnection resolve(String service) {
        List<DbConnection> external = new ArrayList<>(), file = new ArrayList<>();
        for (ConnectionSource s : sources)                    // 规则 2：全部问一遍，不是先到先得
            s.find(service).ifPresent((c) -> (s.kind() == Kind.EXTERNAL ? external : file).add(c));
        if (external.size() > 1 || file.size() > 1)           // 规则 2：同一档两处都给了，拒绝启动
            throw new IllegalStateException(service + " 有多处连接信息: " + external + " " + file);
        DbConnection chosen = !external.isEmpty() ? external.get(0) : file.isEmpty() ? null : file.get(0);
        if (chosen == null)                                   // 规则 6：没有就停，不猜本机默认地址
            throw new IllegalStateException("没有 " + service + " 的连接信息，问过: " + sources.stream().map(ConnectionSource::name).toList());
        // 规则 4：选了谁、盖掉了谁都打出来
        System.out.println(service + " 使用 " + chosen + (!external.isEmpty() && !file.isEmpty() ? "，忽略了 " + file.get(0).origin() : ""));
        return chosen;
    }
}

interface Pool extends AutoCloseable {
    @Override void close();
}

interface PoolFactory {
    Pool open(DbConnection connection);                       // 规则 7：连接信息在建池时一次给全
}

final class OrderDatabase {                                   // 装配和调用方
    static ConnectionResolver resolver(Map<String, String> file, Map<String, Endpoint> containers,
                                       Map<String, Endpoint> registry) {
        return new ConnectionResolver(List.of(new FileSource(Map.copyOf(file)),
                new EndpointSource("容器", Map.copyOf(containers)),
                new EndpointSource("注册中心", Map.copyOf(registry))));
    }
    static Pool open(ConnectionResolver resolver, PoolFactory pools) {
        DbConnection connection = resolver.resolve("orders");
        try {
            return pools.open(connection);
        } catch (RuntimeException e) {                        // 规则 5：驱动的异常消息可能带口令，不外传
            throw new IllegalStateException("建连接池失败: " + connection + " (" + e.getClass().getSimpleName() + ")");
        }
    }
}
```

### 边界情况

- 空输入：地址或账号空白、口令缺失，建对象时失败；空串口令允许。配置文件里有账号或口令、没有地址，也失败，即使外部来源齐全。
- 异常：建池失败只带出异常类名，原异常不往上抛，免得带出口令；排查看驱动自己的日志。
- 重复：来源重名启动失败；同一档两份失败，内容相同也失败。
- 并发：只在启动时单线程解析，不涉及。
- 来源读取失败或超时：异常向上抛，启动失败，不当作「没给」退到文件。远程来源要自带超时，骨架没有处理；它抛的异常消息里有没有口令要自己查。
- 数量上限：不涉及。
- 长时间运行：口令轮换、地址变更骨架没有处理。

### 和规格卡不一样的地方

- 规格卡要求翻不了的内容带原因拒绝。框架对不认识的池静默跳过。**听规格卡**。
- 框架的优先级靠「有外部的就不装文件版」加事后改写两处拼出来。**听本页**：一处按固定规则挑，因为这样才能打出盖掉了谁。
