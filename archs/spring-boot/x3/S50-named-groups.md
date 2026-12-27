# 公共缺省加每组覆盖，组名要对账（HttpServiceClientProperties）

[← 返回](README.md) · [规格卡](../../../shapes/S50-layered-settings.md) · 实例 [`Z22-08`](cases/Z22-08.md)，部分；[`Z16-07`](cases/Z16-07.md)、[`Z04-06`](cases/Z04-06.md)，部分（这两条只是一组一行，没有逐层取值，仍记在 X03 的新写法里） · [直接看「照着写」](#照着写)

## 什么时候照它写

一组一行：组里有一批成员，整组一起设参数，没写的沿用公共缺省。
业务例子：调外部系统的接口分成「支付」「物流」几组，每组有自己的地址和超时。
什么时候别用：一个对接方一行、按编号查、带密钥和回调，用 [对接方参数表](../../spring-security/x3/NEW-counterparty-table.md)；只是单项开关，用 [总缺省加覆盖](S50-default-plus-override.md)。

## 框架固定的流程

按组名查行，叠在公共设置上；行里写了的项才设：

<!-- src: module/spring-boot-restclient/src/main/java/org/springframework/boot/restclient/autoconfigure/service/PropertiesRestClientHttpServiceGroupConfigurer.java:71-87 -->
```java
private void configureClient(HttpServiceGroup group, RestClient.Builder builder) {
	HttpClientProperties clientProperties = this.properties.get(group.name());
	HttpClientSettings clientSettings = this.clientSettingsPropertyMapper.map(clientProperties);
	builder.requestFactory(this.requestFactoryBuilder.build(clientSettings));
	if (clientProperties != null) {
		PropertyMapper map = PropertyMapper.get();
		map.from(clientProperties::getBaseUrl).whenHasText().to(builder::baseUrl);
		map.from(clientProperties::getDefaultHeader).as(this::putAllHeaders).to(builder::defaultHeaders);
		map.from(clientProperties::getApiversion)
			.as(ApiversionProperties::getDefaultVersion)
			.to(builder::defaultApiVersion);
		map.from(clientProperties::getApiversion)
			.as(ApiversionProperties::getInsert)
			.as(PropertiesApiVersionInserter::get)
			.to(builder::apiVersionInserter);
	}
}
```

健康分组是同一个思路：可见性、角色、状态顺序和状态码表为空就取顶层的值（成员名单和附加路径不沿用）。

<!-- src: module/spring-boot-health/src/main/java/org/springframework/boot/health/autoconfigure/actuate/endpoint/AutoConfiguredHealthEndpointGroups.java:80-86 -->
```java
groupProperties.forEach((groupName, group) -> {
	Status status = group.getStatus();
	Show showComponents = (group.getShowComponents() != null) ? group.getShowComponents()
			: defaultShowComponents;
	Show showDetails = (group.getShowDetails() != null) ? group.getShowDetails() : defaultShowDetails;
	Set<String> roles = !CollectionUtils.isEmpty(group.getRoles()) ? group.getRoles() : defaultRoles;
	StatusAggregator statusAggregator = getQualifiedBean(beanFactory, StatusAggregator.class, groupName,
```

日志组是「组名管多个成员」：组有成员就逐个设，否则把这个名字当普通记录器名。

<!-- src: core/spring-boot/src/main/java/org/springframework/boot/context/logging/LoggingApplicationListener.java:391-400 -->
```java
private void configureLogLevel(String name, LogLevel level, BiConsumer<String, @Nullable LogLevel> configurer) {
	if (this.loggerGroups != null) {
		LoggerGroup group = this.loggerGroups.get(name);
		if (group != null && group.hasMembers()) {
			group.configureLogLevel(level, configurer);
			return;
		}
	}
	configurer.accept(name, level);
}
```

## 实现者写什么

配置里一组一段。日志组另写成员列表；健康分组写包含、排除的成员名。

## 写错了谁来拦

- 组名拼错：HTTP 分组查不到行，`get` 返回 null，静默用公共设置；日志组名拼错被当成记录器名。
- 日志组不嵌套：成员里写别的组名不会展开，被当成记录器名（所以也不会成环）。组名和某个记录器同名时按组走。组里写了不存在的记录器没人查。
- 成员名写错：健康分组这一处启动时拦（默认开，可关掉；报第一个错就停）。启动时对账这个做法值得照抄：

<!-- src: module/spring-boot-health/src/main/java/org/springframework/boot/health/autoconfigure/contributor/HealthContributorMembershipValidator.java:68-84 -->
```java
private void validate(String property, @Nullable Set<String> names) {
	if (CollectionUtils.isEmpty(names)) {
		return;
	}
	for (String name : names) {
		if ("*".equals(name)) {
			return;
		}
		String[] path = name.split("/");
		if (!contributorExists(path)) {
			String description = "Health contributor '%s' defined in '%s' does not exist".formatted(name, property);
			String action = "Update your application to correct the invalid configuration.\nYou can also set '%s' to false to disable the validation."
				.formatted(this.disableValidationProperty);
			throw new FailureAnalyzedException(description, action);
		}
	}
}
```

## 照着写

### 规则

1. 代码声明有哪些组、有哪些成员；配置只能引用这些名字，拼错启动失败。检查：写 `paymnt` 启动报错。
2. 每一项的取值顺序固定：本组写的 → 公共缺省 → 报「缺」。检查：组里只写超时，地址仍要有来源。
3. 地址这类各组必然不同的项不允许来自公共缺省。检查：某组漏写地址，启动失败，不会打到别组。
4. 不认识的项名启动失败；所有错误收齐一次报。检查：`timout=3000` 和一个错组名，报两条。
5. 一个成员只属于一个组；没进任何组的成员启动失败。检查：同一成员写进两组，报错。
6. 启动时打印每组最终值和「哪些沿用了公共缺省」。检查：看日志能说出每组的超时从哪来。
7. 秘密值只放引用名。检查：打印整张表没有明文密钥。
8. 运行时按成员取设置，查不到抛错，不退回公共缺省。检查：传没声明的成员名得到异常。

### 骨架

示意，已编译；主路径、失败路径另写测试跑过（Java 21）。

<!-- skel -->
```java
import java.net.URI;
import java.time.Duration;
import java.util.*;
import java.util.function.Consumer;

// 规则 7：只放密钥引用名
record Settings(URI baseUrl, Duration timeout, String secretRef, Set<String> inherited) {}

final class GroupTable {
    private static final Set<String> KEYS = Set.of("members", "base-url", "timeout-ms", "secret-ref");
    private final Map<String, Settings> byMember;

    GroupTable(Set<String> declaredGroups, Set<String> declaredMembers, Map<String, String> defaults,
               Map<String, Map<String, String>> groups, Consumer<String> log) {
        List<String> errors = new ArrayList<>();
        // 规则 1：组名对账，两个方向都查
        for (String g : groups.keySet())
            if (!declaredGroups.contains(g)) errors.add("没有叫 " + g + " 的组");
        for (String g : declaredGroups)
            if (!groups.containsKey(g)) errors.add("组 " + g + " 没有配置");
        // 规则 4：项名对账；公共缺省里也不许放地址和成员
        for (String k : defaults.keySet())
            if (!KEYS.contains(k) || k.equals("members") || k.equals("base-url"))
                errors.add("公共缺省不认 " + k);   // 规则 3
        Map<String, Settings> members = new HashMap<>();
        Map<String, String> owner = new HashMap<>();
        for (var group : new TreeMap<>(groups).entrySet()) {
            String name = group.getKey();
            Map<String, String> own = group.getValue();
            for (String k : own.keySet())
                if (!KEYS.contains(k)) errors.add(name + ": 不认识的项 " + k);
            Set<String> inherited = new TreeSet<>();
            // 规则 2：本组 → 公共 → 缺
            String url = own.get("base-url");
            String timeout = pick(name, "timeout-ms", own, defaults, inherited, errors);
            String secret = pick(name, "secret-ref", own, defaults, inherited, errors);
            Settings s = null;
            try {
                URI uri = URI.create(Objects.requireNonNull(url));
                long ms = Long.parseLong(timeout);
                if (!"https".equals(uri.getScheme()) || uri.getHost() == null || uri.getUserInfo() != null
                        || ms < 1 || ms > 60_000) throw new IllegalArgumentException();
                s = new Settings(uri, Duration.ofMillis(ms), secret, Set.copyOf(inherited));
            } catch (RuntimeException e) {
                errors.add(name + ": base-url 要是 https 地址，timeout-ms 要在 1 到 60000");
            }
            for (String m : own.getOrDefault("members", "").split(",")) {
                String member = m.strip();
                if (!declaredMembers.contains(member)) errors.add(name + ": 没有叫 '" + member + "' 的成员");
                // 规则 5：认领一步完成
                String other = owner.putIfAbsent(member, name);
                if (other != null) errors.add("成员 " + member + " 同时在 " + other + " 和 " + name);
                if (s != null) members.put(member, s);
            }
            if (s != null) log.accept("组 " + name + " 地址=" + s.baseUrl() + " 超时=" + s.timeout().toMillis()
                    + "ms 沿用公共=" + inherited); // 规则 6
        }
        for (String m : declaredMembers)
            if (!owner.containsKey(m)) errors.add("成员 " + m + " 没进任何组");
        if (!errors.isEmpty()) throw new IllegalStateException(String.join("\n", errors));
        byMember = Map.copyOf(members);
    }

    private static String pick(String group, String key, Map<String, String> own, Map<String, String> defaults,
                               Set<String> inherited, List<String> errors) {
        String v = own.get(key);
        if (v == null && (v = defaults.get(key)) != null) inherited.add(key);
        if (v == null || v.isBlank()) errors.add(group + ": 缺 " + key);
        return v;
    }
    // 规则 8
    Settings forMember(String member) {
        Settings s = byMember.get(member);
        if (s == null) throw new IllegalArgumentException("没有这个成员: " + member);
        return s;
    }
}

final class Wiring {   // 装配：清单来自配置文件，这里写死示意
    static GroupTable build() {
        return new GroupTable(Set.of("payment", "logistics"), Set.of("charge", "refund", "track"),
                Map.of("timeout-ms", "3000"),
                Map.of("payment", Map.of("members", "charge,refund", "base-url", "https://pay.example.com",
                                "secret-ref", "partner/pay", "timeout-ms", "8000"),
                        "logistics", Map.of("members", "track", "base-url", "https://ship.example.com",
                                "secret-ref", "partner/ship")),
                System.out::println);
    }
}

interface Transport { String post(URI url, Duration timeout, String secretRef, String body); }

final class RefundService {   // 调用方：只报成员名，不知道有哪些组
    private final GroupTable table;
    private final Transport transport;
    RefundService(GroupTable table, Transport transport) { this.table = table; this.transport = transport; }

    String refund(String orderId) {
        Objects.requireNonNull(orderId, "orderId");
        Settings s = table.forMember("refund");
        // 不用 resolve("/refunds")：它会把地址里原有的路径前缀丢掉
        URI url = URI.create(s.baseUrl().toString().replaceAll("/+$", "") + "/refunds");
        return transport.post(url, s.timeout(), s.secretRef(), orderId);
    }
}
```

### 边界情况

- 空输入或 null：成员列表为空串时报「没有叫 '' 的成员」；`orderId` 为 null 直接抛。
- 同名与嵌套：组名和成员名是两套，同名不冲突；成员只能是声明过的成员名，组里套不了组。
- 重复或重入：一个成员写进两组报错，同组写两次也会报；退款重复调用靠对方按订单号幂等（骨架没有处理）。
- 并发：表建好只读。
- 失败或超时后结果不明：`post` 超时后退款结果不明，要先查询再决定重发（骨架没有处理）。
- 数量或时间上限：超时限 60 秒；组和成员是代码里声明的小清单。
- 长时间运行：改配置要整张重建再换引用，骨架没有处理。

### 和规格卡不一样的地方

- 规格卡没讲组和成员。成员归组、组名两头对账**照本页**（规则 1、5、8）：加一个组要改代码声明和配置两处，换来漏配和拼错在启动时就能发现。
- 规格卡 R12 要求必须一起换的项声明成一套。本页没声明：地址只能本组写，密钥引用名却能沿用公共缺省。**听规格卡**：两项都只许本组写。
- 规格卡硬规则 11 要每个最终值带层和出处。本页只记哪些项沿用了公共缺省（规则 6），不记出自哪个文件。**听规格卡**。
- 框架遇到没有对应行的组名，用公共设置。**听规格卡**硬规则 5：没登记的对象启动报错（本页规则 1）。
