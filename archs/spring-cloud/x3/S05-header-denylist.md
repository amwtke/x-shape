# 转发和打日志前按名单剔掉敏感项（ProxyExchange）

[← 返回](README.md) · [规格卡](../../../shapes/S05-quirk-table.md) · 实例 [`M03+1`](cases/M03+1.md)、[`Z11-02`](cases/Z11-02.md)、[`Z10-18`](cases/Z10-18.md)，部分 · [直接看「照着写」](#照着写)

## 什么时候照它写

数据要从一处传到另一处（转发请求、回显响应头、写日志），有一批字段默认不许带过去，各应用还要再加几个。
业务例子：订单服务把用户请求转给风控服务，`cookie`、`authorization` 不带；打请求日志时身份证号、卡号打码。
什么时候别用：要的是「只放行名单上的」（按类型名还原对象），用 [类型名放行名单](../../spring-security/x3/S05-type-allowlist.md)。下游可信度低、头的种类不多时，也优先用放行名单。

## 框架固定的流程

代理转发：两份可配名单（敏感的、会出问题的）并成一份。哪一份配成空，那一份就不并进来：

<!-- src: spring-cloud-gateway/spring-cloud-gateway-proxyexchange-webmvc/src/main/java/org/springframework/cloud/gateway/mvc/config/ProxyResponseAutoConfiguration.java:81-88 -->
```java
Set<String> excludedHeaderNames = new HashSet<>();
if (!CollectionUtils.isEmpty(properties.getSensitive())) {
	excludedHeaderNames.addAll(properties.getSensitive());
}
if (!CollectionUtils.isEmpty(properties.getSkipped())) {
	excludedHeaderNames.addAll(properties.getSkipped());
}
resolver.setExcluded(excludedHeaderNames);
```

缺省值是属性字段的初值，所以使用者写了自己的名单，就**整份换掉**缺省的那份：

<!-- src: spring-cloud-gateway/spring-cloud-gateway-proxyexchange-webmvc/src/main/java/org/springframework/cloud/gateway/mvc/config/ProxyExchangeWebMvcProperties.java:68-74 -->
```java
private Set<String> sensitive = DEFAULT_SENSITIVE;

/**
 * A set of header names that will not be sent downstream because they could be
 * problematic.
 */
private Set<String> skipped = DEFAULT_SKIPPED;
```

查表时把实际头名转小写再比，命中的不发，不记日志：

<!-- src: spring-cloud-gateway/spring-cloud-gateway-proxyexchange-webmvc/src/main/java/org/springframework/cloud/gateway/mvc/ProxyExchange.java:442-447 -->
```java
private Set<String> filterHeaderKeys(Collection<String> headerNames) {
	final Set<String> excludedHeaders = this.excluded != null ? this.excluded : Collections.emptySet();
	return headerNames.stream()
		.filter(header -> !excludedHeaders.contains(header.toLowerCase(Locale.ROOT)))
		.collect(Collectors.toSet());
}
```

函数的 Web 模块是另一种合并语义：内置名单写死，使用者只能在后面追加；回显请求头时再多挡一份「只在请求里有意义」的：

<!-- src: spring-cloud-function/spring-cloud-function-web/src/main/java/org/springframework/cloud/function/web/util/HeaderUtils.java:137-146 -->
```java
public static HttpHeaders sanitize(HttpHeaders request, List<String> ignoredHeders, List<String> requestOnlyHeaders) {
	HttpHeaders result = new HttpHeaders();
	for (String name : request.headerNames()) {
		List<String> value = request.get(name);
		name = name.toLowerCase(Locale.ROOT);
		if (!IGNORED.containsHeader(name) && !REQUEST_ONLY.containsHeader(name) && !containsIgnoreCase(ignoredHeders, name) && !containsIgnoreCase(requestOnlyHeaders, name)) {
			result.put(name, value);
		}
	}
	return result;
```

日志打码：解析成树，键名命中就换成星号，递归进子对象和数组。不是 JSON 的字符串和字节原样返回：

<!-- src: spring-cloud-function/spring-cloud-function-context/src/main/java/org/springframework/cloud/function/utils/JsonMasker.java:70-77 -->
```java
public String mask(Object json) {
	if (!JsonMapper.isJsonString(json)) {
		return json instanceof byte[] bytes ? new String(bytes, StandardCharsets.UTF_8) : (String) json;
	}
	Object tree = this.mapper.fromJson(json, Object.class);
	this.maskIn(tree);
	return new String(this.mapper.toJson(tree), StandardCharsets.UTF_8);
}
```

## 实现者写什么

代理：配置 `sensitive`、`skipped`，或单次调用 `excluded(...)`（整份替换）。函数 Web：配置要追加的忽略头名。打码：类路径上放 `META-INF/mask.keys`，写键名。

## 写错了谁来拦

没人拦：名单写什么都收，拼错的名字静默不生效。整份替换时忘了把缺省项抄上，`authorization` 就照常发给下游。
打码的键名按原样比较，大小写不同不算命中。

## 照着写

### 规则

1. 内置名单和使用者名单分开，最终名单是并集；要放行某个内置项，得单独写「放行 + 理由」，启动时打印。检查：只追加一个头名，`authorization` 仍被剔掉。
2. 名单装入和比较都先归一（去首尾空白、转小写）。检查：配 `Authorization`，请求里是 `AUTHORIZATION`，剔掉。
3. 名单里的空项、带非法字符的名字，启动失败；放行了不在内置名单里的名字也失败。检查：写 `x api key` 启动报错。
4. 所有出口（抄来的头、代码手工设的头、回给客户端的头）都过同一张名单，日志走打码。检查：发送代码只有一处，且前面就是过滤。
5. 回显给客户端用更严的名单：发给下游不许带的，再加只在请求里有意义的。检查：`location` 出现在请求里，响应里没有。
6. 本系统内部用的头名前缀，从外面进来的一律丢，这一条不能被放行（自己代码设的可以发给下游）。检查：客户端带 `x-internal-user`，下游收不到。
7. 打日志前打码，键名不分大小写、递归到子对象和数组；认不出结构的内容只记类型和长度，不原样打。检查：传一段非 JSON，日志里搜不到原文。
8. 名单从文件读失败，启动失败，不当成空名单。检查：删掉名单文件，起不来。

### 骨架

示意，已编译，未运行（Java 21）。

<!-- skel -->
```java
import java.io.*;
import java.nio.file.*;
import java.util.*;
import java.util.function.Consumer;
import java.util.regex.Pattern;

record Release(String header, String reason) {}

final class HeaderPolicy {
    private static final Set<String> BUILTIN = Set.of("cookie", "authorization", "proxy-authorization",
            "host", "content-length", "transfer-encoding", "connection");
    private static final Set<String> ECHO_ONLY = Set.of("set-cookie", "location", "content-type", "www-authenticate");
    private static final String INTERNAL_PREFIX = "x-internal-";
    private static final Pattern NAME = Pattern.compile("[a-z0-9_-]+");

    private final Set<String> blocked;
    private final Set<String> maskKeys;

    private HeaderPolicy(Set<String> blocked, Set<String> maskKeys) {
        this.blocked = Set.copyOf(blocked); this.maskKeys = Set.copyOf(maskKeys);
    }

    // 装配：使用者的行来自配置文件
    static HeaderPolicy load(List<String> extra, List<Release> releases, Path maskFile, Consumer<String> log) {
        List<String> masks;
        // 规则 8：读不到就抛，不返回空名单
        try { masks = Files.readAllLines(maskFile); }
        catch (IOException e) { throw new UncheckedIOException("打码名单读不到", e); }
        // 规则 1：并集
        Set<String> blocked = new TreeSet<>(BUILTIN);
        for (String h : extra) blocked.add(checked(h));
        for (Release r : releases) {
            String h = norm(r.header());
            // 规则 3
            if (!BUILTIN.contains(h) || r.reason().isBlank())
                throw new IllegalStateException("放行项不在内置名单或没写理由: " + h);
            blocked.remove(h);
            log.accept("放行内置项 " + h + "：" + r.reason());
        }
        Set<String> keys = new TreeSet<>();
        for (String k : masks) if (!k.isBlank()) keys.add(norm(k));
        if (keys.isEmpty()) throw new IllegalStateException("打码名单是空的");
        log.accept("不转发: " + blocked + " 打码: " + keys);
        return new HeaderPolicy(blocked, keys);
    }

    // 规则 2：唯一的归一处
    private static String norm(String s) { return s.strip().toLowerCase(Locale.ROOT); }
    private static String checked(String raw) {
        String h = norm(raw);
        // 规则 3
        if (!NAME.matcher(h).matches()) throw new IllegalStateException("不是合法的头名: '" + raw + "'");
        return h;
    }

    private boolean forwardable(String header) {
        String h = norm(header);
        // 规则 6：内部前缀不看放行表
        return !h.startsWith(INTERNAL_PREFIX) && !blocked.contains(h);
    }
    Map<String, String> toDownstream(Map<String, String> incoming, Map<String, String> added) {
        Map<String, String> out = new TreeMap<>(String.CASE_INSENSITIVE_ORDER);
        incoming.forEach((k, v) -> { if (forwardable(k)) out.put(k, v); });
        // 规则 4：手工设的头也过同一张名单；内部前缀只拦外来的
        added.forEach((k, v) -> { if (!blocked.contains(norm(k))) out.put(k, v); });
        return out;
    }
    Map<String, String> toClient(Map<String, String> headers) {
        Map<String, String> out = new TreeMap<>(String.CASE_INSENSITIVE_ORDER);
        // 规则 5：回显更严
        headers.forEach((k, v) -> { if (forwardable(k) && !ECHO_ONLY.contains(norm(k))) out.put(k, v); });
        return out;
    }

    // 规则 7：body 是已解析好的 Map / List 树
    Object masked(Object body) {
        if (body instanceof Map<?, ?> map) {
            Map<String, Object> out = new LinkedHashMap<>();
            map.forEach((k, v) -> {
                String key = String.valueOf(k);
                out.put(key, maskKeys.contains(norm(key)) ? "***" : masked(v));
            });
            return out;
        }
        if (body instanceof Collection<?> list) return list.stream().map(this::masked).toList();
        if (body == null || body instanceof String || body instanceof Number || body instanceof Boolean) return body;
        // 规则 7：树里混进来的自定义对象、数组只记类型
        return "<" + body.getClass().getSimpleName() + ">";
    }
    String forLog(Object body) {
        // 规则 7：认不出结构的整段不打
        if (body instanceof Map<?, ?> || body instanceof List<?>) return String.valueOf(masked(body));
        if (body == null) return "null";
        return "<" + body.getClass().getSimpleName() + " " + body.toString().length() + " 字符>";
    }
}

interface RiskClient { Map<String, String> check(Map<String, String> headers, Object body); }

final class OrderRiskGateway {   // 调用方：下单前问风控
    private final HeaderPolicy policy;
    private final RiskClient risk;
    private final Consumer<String> log;

    OrderRiskGateway(HeaderPolicy policy, RiskClient risk, Consumer<String> log) {
        this.policy = policy; this.risk = risk; this.log = log;
    }
    Map<String, String> check(Map<String, String> requestHeaders, Object body, String traceId) {
        // 规则 4：发送只有这一处，先过滤
        Map<String, String> out = policy.toDownstream(requestHeaders, Map.of("x-trace-id", traceId));
        log.accept("问风控 " + out.keySet() + " " + policy.forLog(body));
        return policy.toClient(risk.check(out, body));
    }
}
```

### 边界情况

- 空输入或 null：使用者没加任何项时用内置名单；`body` 为 null 记 `null`；请求头为 null 由调用方保证不传。
- 重复或重入：名单是集合，重复项无影响；大小写不同的同名头后写的覆盖先写的，手工设的盖过抄来的。
- 并发：名单建好只读。
- 失败或超时后结果不明：风控调用抛错直接上抛，超时在 `RiskClient` 实现里设（骨架没有处理）。
- 数量或时间上限：打码递归没有限深；外来的超深结构要在解析时限住（骨架没有处理）。
- 长时间运行：改名单要重启；不涉及在线换表。
- 打码只看键名：字符串值里又套着一段 JSON 或卡号的，原样打出，骨架没有处理。
- 只打日志时打了头名，没打头值；URL 查询参数里的秘密骨架没有处理。

### 和规格卡不一样的地方

- 规格卡的表是「对象 → 多个行为标志」；本页只有一种行为（不带过去），行就是名字。**照本页**用集合，不用造标志枚举。
- 框架的代理名单是整份替换，且不查名字。**听规格卡**的「覆盖语义写明、装表时查」，这里定为追加，放行要单独写理由。
