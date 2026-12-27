# 配置里写一个值选现成做法，每个下游可单配（LoadBalancer）

[← 返回](README.md) · [规格卡](../../../shapes/S03-switchable-policy.md) · 实例 [`Z04-03`](cases/Z04-03.md)、[`Z04-05`](cases/Z04-05.md)，部分 · [直接看「照着写」](#照着写)

## 什么时候照它写

框架或平台备好几套现成做法，使用者改一个配置值就换，个别下游可以单独指定。
业务例子：订单服务调支付网关的多个节点，默认轮流挑，跨机房的下游改成优先同区。
什么时候别用：要运营在线换算法时听[规格卡](../../../shapes/S03-switchable-policy.md)。没有现成几套、只是让人整个换掉一步时，照 [默认插槽](../../spring/x1/S03-default-slot.md)。

## 框架固定的流程

每个值配一套装配好的链，靠条件决定装哪套。使用者自己声明了同类 Bean，全部预置让位。

<!-- src: spring-cloud-commons/spring-cloud-loadbalancer/src/main/java/org/springframework/cloud/loadbalancer/annotation/LoadBalancerClientConfiguration.java:208-219 -->
```java
		@Bean
		@ConditionalOnBean(DiscoveryClient.class)
		@ConditionalOnMissingBean
		@Conditional(ZonePreferenceConfigurationCondition.class)
		public ServiceInstanceListSupplier zonePreferenceDiscoveryClientServiceInstanceListSupplier(
				ConfigurableApplicationContext context) {
			return ServiceInstanceListSupplier.builder()
				.withBlockingDiscoveryClient()
				.withCaching()
				.withZonePreference()
				.build(context);
		}
```

先读这个下游自己的值，没有才读全局值。两处都没写时缺省那套也成立，明写 `default` 同样成立。

<!-- src: spring-cloud-commons/spring-cloud-loadbalancer/src/main/java/org/springframework/cloud/loadbalancer/support/LoadBalancerEnvironmentPropertyUtils.java:44-55 -->
```java
	public static boolean equalToOrMissingForClientOrDefault(Environment environment, String propertySuffix,
			String expectedPropertyValue) {
		String defaultValue = getDefaultPropertyValue(environment, propertySuffix);
		String clientValue = getClientPropertyValue(environment, propertySuffix);
		if (clientValue != null && clientValue.equalsIgnoreCase(expectedPropertyValue)) {
			return true;
		}
		if (clientValue == null && defaultValue != null && defaultValue.equalsIgnoreCase(expectedPropertyValue)) {
			return true;
		}
		return clientValue == null && defaultValue == null;
	}
```

挑节点的算法是另一个槽：子容器和它的父容器里都没人声明，才装轮询。

<!-- src: spring-cloud-commons/spring-cloud-loadbalancer/src/main/java/org/springframework/cloud/loadbalancer/annotation/LoadBalancerClientConfiguration.java:71-78 -->
```java
	@Bean
	@ConditionalOnMissingBean
	public ReactorLoadBalancer<ServiceInstance> reactorServiceInstanceLoadBalancer(Environment environment,
			LoadBalancerClientFactory loadBalancerClientFactory) {
		String name = environment.getProperty(LoadBalancerClientFactory.PROPERTY_NAME);
		return new RoundRobinLoadBalancer(
				loadBalancerClientFactory.getLazyProvider(name, ServiceInstanceListSupplier.class), name);
	}
```

一套链都没装上时，轮询实现退到一个永远返回空列表的实现。

<!-- src: spring-cloud-commons/spring-cloud-loadbalancer/src/main/java/org/springframework/cloud/loadbalancer/core/RoundRobinLoadBalancer.java:72-73 -->
```java
		this.serviceInstanceListSingletonSupplier = SingletonSupplier
			.of(() -> serviceInstanceListSupplierProvider.getIfAvailable(NoopServiceInstanceListSupplier::new));
```

## 实现者写什么

多数人只写配置：`spring.cloud.loadbalancer.configurations`，或 `spring.cloud.loadbalancer.clients.<服务名>.configurations`。要换算法，在这个下游的配置类里声明一个负载均衡器 Bean。

## 写错了谁来拦

没有启动检查。

- 值拼错：哪套链都不匹配，缺省那套也不装，运行时只看到「没有可用实例」的告警。
- 下游名拼错：那一行配置没人读，这个下游静默用全局值或缺省。
- 每个下游的子容器建好时定一次，之后改配置不换。

## 照着写

### 规则

1. 现成做法登记在一张表里，名字不重复。检查：表只有一处。
2. 配置值不认识就启动失败，列出可选值；写错了不回落缺省。检查：拼错时启动报错。
3. 下游自己的值盖过全局值，两处都没写才用缺省。检查：三种组合各测一次。
4. 启动时把每个下游都装好；配置里出现不认识的下游名启动失败。检查：名字拼错时启动报错。
5. 使用者给某个下游交了自己的实现就用它的；同时又给这个下游写了配置值就报错。检查：两个都给启动失败。
6. 装好不变；启动记下每个下游用的哪套。检查：表是只读的。
7. 挑不出节点返回明确的「没有」，调用方不发请求。检查：空列表时没有外呼。
8. 扣款超时后结果不明，只能带同一幂等键查询或重发到同一网关，不换节点再扣一笔。检查：超时分支没有第二次扣款。

### 骨架

示意，已编译，未运行（Java 21）。

<!-- skel -->
```java
import java.util.*;
import java.util.concurrent.atomic.AtomicInteger;
import java.util.function.Supplier;

record Node(String url, String zone) {}

interface NodePicker { Optional<Node> pick(List<Node> nodes); }

final class RoundRobin implements NodePicker {
    private final AtomicInteger position = new AtomicInteger();
    public Optional<Node> pick(List<Node> nodes) {
        if (nodes.isEmpty()) return Optional.empty();
        return Optional.of(nodes.get((position.getAndIncrement() & Integer.MAX_VALUE) % nodes.size()));
    }
}

final class SameZoneFirst implements NodePicker {
    private final String zone;
    private final NodePicker next = new RoundRobin();
    SameZoneFirst(String zone) { this.zone = zone; }
    public Optional<Node> pick(List<Node> nodes) {
        List<Node> near = nodes.stream().filter(n -> n.zone().equals(zone)).toList();
        return next.pick(near.isEmpty() ? nodes : near);
    }
}

final class Pickers {
    private static final String DEFAULT = "round-robin";
    private final Map<String, NodePicker> byService;
    private Pickers(Map<String, NodePicker> byService) { this.byService = byService; }

    // 规则 4：启动时为每个下游装好
    static Pickers assemble(Set<String> services, String zone, String global,
            Map<String, String> perService, Map<String, NodePicker> custom) {
        // 规则 1：唯一的一张表；每个下游各建一个实例
        Map<String, Supplier<NodePicker>> presets = Map.of(
                DEFAULT, RoundRobin::new,
                "same-zone", () -> new SameZoneFirst(zone));
        // 规则 4：不认识的下游名
        for (Set<String> named : List.of(perService.keySet(), custom.keySet())) {
            for (String name : named) {
                if (!services.contains(name)) throw new IllegalStateException("不认识的下游 " + name);
            }
        }
        // 规则 2：全局值即使暂时没人用，写错也报
        if (global != null) require(presets, global);
        Map<String, NodePicker> table = new HashMap<>();
        for (String service : services) {
            String own = perService.get(service);
            NodePicker mine = custom.get(service);
            // 规则 5：自己的实现和配置值只能给一样
            if (mine != null && own != null) throw new IllegalStateException(service + " 既给了实现又给了配置值");
            // 规则 3：下游值、全局值、缺省
            String name = own != null ? own : global != null ? global : DEFAULT;
            NodePicker chosen = mine != null ? mine : require(presets, name).get();
            table.put(service, chosen);
            // 规则 6：启动记一行
            System.getLogger("lb").log(System.Logger.Level.INFO,
                    service + " 使用 " + (mine != null ? "自定义实现" : name));
        }
        return new Pickers(Map.copyOf(table));
    }
    private static Supplier<NodePicker> require(Map<String, Supplier<NodePicker>> presets, String name) {
        Supplier<NodePicker> found = presets.get(name);
        // 规则 2：不回落缺省
        if (found == null) throw new IllegalStateException("未知做法 " + name + "，可选 " + new TreeSet<>(presets.keySet()));
        return found;
    }
    Optional<Node> pick(String service, List<Node> nodes) {
        return Objects.requireNonNull(byService.get(service), service).pick(nodes);
    }
}

enum ChargeResult { PAID, DECLINED, UNKNOWN, NOT_SENT }

interface Registry { List<Node> nodes(String service); }
interface PayClient { ChargeResult charge(Node node, String orderNo, long cents); }  // 超时返回 UNKNOWN

final class OrderPayment {
    private final Pickers pickers;
    private final Registry registry;
    private final PayClient client;
    OrderPayment(Pickers pickers, Registry registry, PayClient client) {
        this.pickers = pickers;
        this.registry = registry;
        this.client = client;
    }
    ChargeResult pay(String orderNo, long cents) {
        Optional<Node> node = pickers.pick("pay-gateway", registry.nodes("pay-gateway"));
        // 规则 7：没有节点就不发
        if (node.isEmpty()) return ChargeResult.NOT_SENT;
        // 规则 8：只发一次，订单号作幂等键；UNKNOWN 交给对账去查
        return client.charge(node.get(), orderNo, cents);
    }
}

final class App {
    static OrderPayment wire(Map<String, String> perService, String global, Registry registry, PayClient client) {
        Pickers pickers = Pickers.assemble(Set.of("pay-gateway"), "zone-a", global, perService, Map.of());
        return new OrderPayment(pickers, registry, client);
    }
}
```

### 边界情况

- 空输入或 null：节点列表空返回 `NOT_SENT`；没写配置用缺省；配置值是空串按写错处理。
- 重复或重入：同一订单重复调用靠网关按订单号去重。
- 并发：表只读；轮询计数是原子的，溢出后取非负值。
- 失败或超时后结果不明：返回 `UNKNOWN`，订单保持待确认，由对账查询；查询骨架没有写。
- 数量或时间上限：下游固定几个，不涉及。节点列表的缓存和健康检查骨架没有处理。
- 长时间运行：节点列表每次现取；改做法要重启。

### 和规格卡不一样的地方

- 本页是规格卡「启动时挑定」那一档，照 R14、硬规则 9：每个下游各定一份，挑选只写在 `assemble` 一处；使用者的实现或下游自己的值优先（两样都给启动失败），其次全局值，最后内置默认；写错启动失败，表只读。照本页：改配置后重启就能换；需求要在线切换时听规格卡。
- 规格卡硬规则 10 要求启动时记下选了谁、为什么。骨架记了下游用哪套，没记这个值来自下游配置、全局配置还是缺省。听规格卡：日志带上来源。
- 规格卡硬规则 3 要求名字用枚举或常量。骨架只把缺省名定义成了常量，`"same-zone"` 还是字面量。听规格卡。
- 规格卡 R13 要求每套做法接入前过同一套契约测试，本页没写。听规格卡：每套做法和使用者自己的实现，都用空列表、单节点、多区节点测一遍。
