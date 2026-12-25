# 各入口的请求先抄成一份请求视图（RequestData）

[← 返回](README.md) · [规格卡](../../../shapes/S07-neutral-ir.md) · 实例 [`M04+1`](cases/M04+1.md)，部分 · [直接看「照着写」](#照着写)

## 什么时候照它写

同一个决定要对好几种来源的请求做：按灰度标记、会话粘住、接口版本挑处理节点。而各入口的请求对象互不相同。业务例子：支付单从开放接口、内部调用、补单任务三处进来，都要按同一套规则挑处理节点。
什么时候别用：要把各家报文翻成业务事件、还要往回发，改用[给每家包一层适配器](../../spring/x4/S07-provider-adapter.md)。只有一种入口时直接读原生请求。

## 框架固定的流程

中立表示只有五样：方法、URL、头、cookie、属性。头和 cookie 可以没有。

<!-- src: spring-cloud-commons/spring-cloud-commons/src/main/java/org/springframework/cloud/client/loadbalancer/RequestData.java:57-74 -->
```java
public RequestData(HttpMethod httpMethod, URI url, @Nullable HttpHeaders headers,
		MultiValueMap<String, String> cookies, Map<String, Object> attributes) {
	this.httpMethod = httpMethod;
	this.url = url;
	this.headers = headers;
	this.cookies = cookies;
	this.attributes = attributes;
}

public RequestData(ClientRequest request) {
	this(request.method(), request.url(), request.headers(), request.cookies(), request.attributes());
}

public RequestData(HttpRequest request) {
	this(request.getMethod(), request.getURI(), request.getHeaders(), buildCookiesFromHeaders(request.getHeaders()),
			new HashMap<>());
}

```

HTTP 客户端、网关、Feign 的接入点在挑实例之前先造出它，连同提示值包进请求上下文。

<!-- src: spring-cloud-commons/spring-cloud-commons/src/main/java/org/springframework/cloud/client/loadbalancer/reactive/ReactorLoadBalancerExchangeFilterFunction.java:82-88 -->
```java
Set<LoadBalancerLifecycle> supportedLifecycleProcessors = LoadBalancerLifecycleValidator
	.getSupportedLifecycleProcessors(loadBalancerFactory.getInstances(serviceId, LoadBalancerLifecycle.class),
			RequestDataContext.class, ResponseData.class, ServiceInstance.class);
String hint = getHint(serviceId, loadBalancerFactory.getProperties(serviceId).getHint());
RequestData requestData = new RequestData(clientRequest);
DefaultRequest<RequestDataContext> lbRequest = new DefaultRequest<>(new RequestDataContext(requestData, hint));
supportedLifecycleProcessors.forEach(lifecycle -> lifecycle.onStart(lbRequest));
```

按请求内容挑实例的规则从这种上下文里读。提示值先从请求头取，没有再用上下文自带的（这一步也认只带提示值的上下文）。

<!-- src: spring-cloud-commons/spring-cloud-loadbalancer/src/main/java/org/springframework/cloud/loadbalancer/core/HintBasedServiceInstanceListSupplier.java:63-75 -->
```java
private @Nullable String getHint(@Nullable Object requestContext) {
	if (requestContext == null) {
		return null;
	}
	String hint = null;
	if (requestContext instanceof RequestDataContext requestDataContext) {
		hint = getHintFromHeader(requestDataContext);
	}
	if (!StringUtils.hasText(hint) && requestContext instanceof HintRequestContext hintRequestContext) {
		hint = hintRequestContext.getHint();
	}
	return hint;
}
```

## 实现者写什么

接一种新客户端，就写一段把原生请求抄成 `RequestData` 的代码。没有翻译器接口，也没有登记处：各接入点自己调构造器。

## 写错了谁来拦

几乎没人拦。上下文类型不对（比如自己直接调负载均衡客户端、没带请求数据），会话保持这一步不报错，直接放过：

<!-- src: spring-cloud-commons/spring-cloud-loadbalancer/src/main/java/org/springframework/cloud/loadbalancer/core/RequestBasedStickySessionServiceInstanceListSupplier.java:66-75 -->
```java
Object context = request.getContext();
if (context instanceof RequestDataContext requestDataContext) {
	RequestData clientRequest = requestDataContext.getClientRequest();
	MultiValueMap<String, String> cookies = null;
	if (clientRequest != null) {
		cookies = clientRequest.getCookies();
	}
	if (cookies == null) {
		return delegate.get(request);
	}
```

上下文不是这种类型时，方法末尾同样原样返回全部实例。接口版本那一步不一样：上下文不对时按配置的默认版本筛，没配默认版本、也没开「匹配不到就退回全部」时得到空清单。翻译时漏抄头或 cookie，按提示值和会话保持挑实例就静默不生效，没有完整性检查。

还有一个要记住的缺省：提示值一个实例都没匹配上时，退回全部实例。

<!-- src: spring-cloud-commons/spring-cloud-loadbalancer/src/main/java/org/springframework/cloud/loadbalancer/core/HintBasedServiceInstanceListSupplier.java:87-105 -->
```java
private List<ServiceInstance> filteredByHint(List<ServiceInstance> instances, @Nullable String hint) {
	if (!StringUtils.hasText(hint)) {
		return instances;
	}
	List<ServiceInstance> filteredInstances = new ArrayList<>();
	for (ServiceInstance serviceInstance : instances) {
		if (serviceInstance.getMetadata() != null
				&& serviceInstance.getMetadata().getOrDefault("hint", "").equals(hint)) {
			filteredInstances.add(serviceInstance);
		}
	}
	if (!filteredInstances.isEmpty()) {
		return filteredInstances;
	}

	// If instances cannot be found based on hint,
	// we return all instances retrieved for given service id.
	return instances;
}
```

## 照着写

### 规则

1. 挑节点的规则只读请求视图，不认任何入口的原生类型。检查：规则代码里没有 `instanceof`。
2. 每种入口登记一个翻译器，没登记的来源直接报错，不跳过规则。检查：传一个陌生对象，抛异常。
3. 视图构造时就拷贝、定型：集合字段不为 `null`，造好后不可改。检查：翻译后改原始 Map，视图不变。
4. 头名不分大小写，原生格式（如整串 cookie）只在翻译器里拆一次。检查：传小写头名、两个 cookie，规则都读得到。
5. 翻译器必须给全必需字段；缺了当场拒绝，不让规则静默失效。检查：缺流水号的请求构造失败。
6. 要求隔离的标记（测试、灰度租户）没匹配到节点时拒绝，不退回全部节点。检查：带 `test` 标记且无测试节点，得到异常。
7. 只为优化的偏好（粘住上次节点）匹配不到时才退回全部。检查：粘住的节点下线，仍能挑到节点。
8. 启动时检查翻译器按来源类型不重复。检查：登记两个同类型的，构造失败。

### 骨架

示意，已编译，未运行（Java 21）。

<!-- skel -->
```java
import java.util.*;

// 规则 3、5：请求视图，造出来就完整、不可变
record RequestView(String requestId, Map<String, String> headers, Map<String, String> cookies) {
    RequestView {
        if (requestId == null || requestId.isBlank()) throw new IllegalArgumentException("缺流水号");
        var h = new TreeMap<String, String>(String.CASE_INSENSITIVE_ORDER);    // 规则 4
        if (headers != null) h.putAll(headers);
        headers = Collections.unmodifiableMap(h);
        cookies = cookies == null ? Map.of() : Map.copyOf(cookies);
    }
}

interface Translator<T> {
    Class<T> source();
    RequestView translate(T raw);
}

record ApiCall(String traceId, Map<String, String> header, String cookieLine) {}
record RepairJob(String jobId, String tag) {}

final class ApiTranslator implements Translator<ApiCall> {
    public Class<ApiCall> source() { return ApiCall.class; }
    public RequestView translate(ApiCall c) {
        var cookies = new HashMap<String, String>();                 // 规则 4：只在这里拆
        if (c.cookieLine() != null)
            for (String part : c.cookieLine().split(";")) {
                int eq = part.indexOf('=');
                if (eq > 0) cookies.put(part.substring(0, eq).strip(), part.substring(eq + 1).strip());
            }
        return new RequestView(c.traceId(), c.header(), cookies);
    }
}

final class RepairTranslator implements Translator<RepairJob> {
    public Class<RepairJob> source() { return RepairJob.class; }
    public RequestView translate(RepairJob j) {
        Map<String, String> h = j.tag() == null ? Map.of() : Map.of("X-Lane", j.tag());
        return new RequestView(j.jobId(), h, Map.of());
    }
}

record Node(String id, String lane) {}                               // lane 为 "" 表示生产

final class NodeChooser {                                            // 规则 1：只认视图
    Node choose(RequestView req, List<Node> nodes) {
        String lane = req.headers().getOrDefault("X-Lane", "");
        List<Node> pool = nodes.stream().filter(n -> n.lane().equals(lane)).toList();
        // 规则 6：隔离标记匹配不到就拒绝；生产请求也只进生产节点
        if (pool.isEmpty()) throw new IllegalStateException("泳道没有节点: '" + lane + "'");
        String sticky = req.cookies().get("node");
        for (Node n : pool)
            if (n.id().equals(sticky)) return n;
        return pool.get(Math.floorMod(req.requestId().hashCode(), pool.size()));   // 规则 7
    }
}

final class PayRouter {                                              // 调用方唯一入口
    private final Map<Class<?>, Translator<?>> translators = new HashMap<>();
    private final NodeChooser chooser = new NodeChooser();

    PayRouter(List<Translator<?>> all) {
        for (Translator<?> t : all)
            if (translators.put(t.source(), t) != null)              // 规则 8
                throw new IllegalStateException("翻译器重复: " + t.source());
    }

    Node route(Object raw, List<Node> nodes) {
        Objects.requireNonNull(raw);
        Translator<?> t = translators.get(raw.getClass());
        if (t == null) throw new IllegalArgumentException("没有翻译器: " + raw.getClass());   // 规则 2
        return chooser.choose(apply(t, raw), List.copyOf(nodes));
    }

    private static <T> RequestView apply(Translator<T> t, Object raw) {
        return t.translate(t.source().cast(raw));
    }
}

final class PayService {
    private final PayRouter router =
            new PayRouter(List.of(new ApiTranslator(), new RepairTranslator()));

    String dispatch(ApiCall call, List<Node> nodes) {
        Node node = router.route(call, nodes);                       // 先挑节点，再发扣款
        return node.id();
    }
}
```

### 边界情况

- 空输入或 null：原始请求 `null`、缺流水号直接抛异常；没有 cookie 或标记按空处理。
- 重复或重入：挑节点没有状态，同一请求挑到同一节点（节点清单不变时）。
- 并发：视图和清单拷贝都不可变，翻译器无状态。
- 失败或超时后结果不明：骨架只挑节点。扣款超时后按流水号查单，不换节点盲目重发。
- 上限：节点清单为空时抛异常；不重试。
- 长时间运行：翻译器表只在构造时写。
- 头里同名不同大小写的两个值：只留一个，留哪个取决于原始 Map 的遍历顺序；业务要严格时在翻译器里拒绝。

### 和规格卡不一样的地方

- 框架没有登记的翻译器接口，各接入点自己构造。规格卡要求来源只负责翻译、由 core 掌握表示。业务代码听本页：加接口和启动检查。
- 框架遇到不认识的上下文，提示值从请求头取不到、会话保持直接跳过，都不拒绝。规格卡要求带原因拒绝。业务代码听规格卡。
- 框架的提示值匹配不到时退回全部实例。做偏好可以，做隔离不行，隔离时听本页规则 6。
