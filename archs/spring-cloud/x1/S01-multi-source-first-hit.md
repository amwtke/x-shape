# 几家实现同一接口，按序问到有货为止（DiscoveryClient）

[← 返回](README.md) · [规格卡](../../../shapes/S01-ops-table.md) · 实例 [`Z01-01`](cases/Z01-01.md)，贴合 · [直接看「照着写」](#照着写)

## 什么时候照它写

同一种查询有几个来源，各实现一张接口表，调用方只想问一次：按先后挨个问，第一个答得出的算数。
业务例子：查订单的支付流水，先问新支付中台，没有再问老网关，再没有查本地补录表。
什么时候别用：每一家的结果都要，改用 [合并加可选能力](S01-merge-optional-capability.md)；请求里带着渠道编码、一查就知道归谁，用按键查表（S02）。

## 框架固定的流程

接口里 `description()`、`getServices()`、`getInstances()` 必须实现；`probe()` 和 `getOrder()` 有缺省。`probe()` 缺省就是查一遍服务名单。

<!-- src: spring-cloud-commons/spring-cloud-commons/src/main/java/org/springframework/cloud/client/discovery/DiscoveryClient.java:66-77 -->
```java
	default void probe() {
		getServices();
	}

	/**
	 * Default implementation for getting order of discovery clients.
	 * @return order
	 */
	@Override
	default int getOrder() {
		return DEFAULT_ORDER;
	}
```

容器里所有实现被收进一个组合客户端，它标了 `@Primary`，使用方按类型注入拿到的就是它。

<!-- src: spring-cloud-commons/spring-cloud-commons/src/main/java/org/springframework/cloud/client/discovery/composite/CompositeDiscoveryClientAutoConfiguration.java:38-42 -->
```java
	@Bean
	@Primary
	public CompositeDiscoveryClient compositeDiscoveryClient(List<DiscoveryClient> discoveryClients) {
		return new CompositeDiscoveryClient(discoveryClients);
	}
```

构造时按顺序值排好。查实例时挨个问，第一个返回非空列表的算数，后面的不再问。

<!-- src: spring-cloud-commons/spring-cloud-commons/src/main/java/org/springframework/cloud/client/discovery/composite/CompositeDiscoveryClient.java:40-61 -->
```java
	public CompositeDiscoveryClient(List<DiscoveryClient> discoveryClients) {
		AnnotationAwareOrderComparator.sort(discoveryClients);
		this.discoveryClients = discoveryClients;
	}

	@Override
	public String description() {
		return "Composite Discovery Client";
	}

	@Override
	public List<ServiceInstance> getInstances(String serviceId) {
		if (this.discoveryClients != null) {
			for (DiscoveryClient discoveryClient : this.discoveryClients) {
				List<ServiceInstance> instances = discoveryClient.getInstances(serviceId);
				if (instances != null && !instances.isEmpty()) {
					return instances;
				}
			}
		}
		return Collections.emptyList();
	}
```

由此得出两点（从代码看）：

- 阻塞版这里没有 `try`。排在前面的一家抛异常，整次查询失败，后面有货的也问不到。
- 名单是各家的并集（`getServices()`），实例只取第一家的。名单里有的名字，实例不一定来自你以为的那一家。

响应式组合开了「合并各家结果」时做法不同：单家出错记一条 warn，当作空。

<!-- src: spring-cloud-commons/spring-cloud-commons/src/main/java/org/springframework/cloud/client/discovery/composite/reactive/ReactiveCompositeDiscoveryClient.java:104-109 -->
```java
	private Flux<ServiceInstance> getInstancesFromClient(ReactiveDiscoveryClient client, String serviceId) {
		return Flux.defer(() -> client.getInstances(serviceId)).onErrorResume(error -> {
			logger.warn("Error retrieving instances from " + client.description() + " for service " + serviceId, error);
			return Flux.empty();
		});
	}
```

响应式组合没开「合并」也没开「按序等待」时，几家同时订阅，最先发出数据或错误的那家胜出，顺序值不作数。

## 实现者写什么

实现这三个方法，声明成 Bean；要排在别人前面就覆盖 `getOrder()`。最简单的一家是查配置表，没配过返回空列表，不返回 null。

<!-- src: spring-cloud-commons/spring-cloud-commons/src/main/java/org/springframework/cloud/client/discovery/simple/SimpleDiscoveryClient.java:46-54 -->
```java
	@Override
	public List<ServiceInstance> getInstances(String serviceId) {
		List<ServiceInstance> serviceInstances = new ArrayList<>();
		List<InstanceProperties> instanceProperties = this.simpleDiscoveryProperties.getInstances().get(serviceId);
		if (instanceProperties != null) {
			instanceProperties.stream().map(InstanceProperties::toServiceInstance).forEach(serviceInstances::add);
		}
		return serviceInstances;
	}
```

## 写错了谁来拦

- 必填方法没写：编译器拦。
- `getOrder()` 漏写：没人拦，大家都是 0，先后退成装配顺序（推断）。在类上标 `@Order` 也不起作用：接口自带 `getOrder()`，排序先认它。
- 返回 null：实例查询的组合里当作空处理，接着问下一家。直接使用某一家时没人替你挡。
- 健康检查缺省查一遍服务名单；关掉 `use-services-query` 才只调 `probe()`。组合的这两个方法都挨个调，一家抛错整个就算失败。

## 照着写

### 规则

1. 查不到返回空列表，不返回 null，也不抛异常；抛异常只表示「这次没查成」。检查：每个实现查一个不存在的单号，得到空列表。
2. 先后是写明的数值，启动时查重名和同序。检查：两家序号相同启动失败。
3. 一家抛错怎么办要显式选定：缺省整次失败；只有「后面的来源同样权威」时才跳过。检查：让第一家抛错，结果和选定的一致。
4. 跳过过任何一家以后仍然查空，要报「结果不明」，不能报「没有」。检查：第一家抛错、第二家为空，调用方拿到异常。
5. 结果带上是哪一家答的。检查：日志或返回值里能看到来源名。
6. 组合对象和单个实现是同一个接口类型时，组合不把自己收进清单。检查：组合的成员里没有组合类。
7. 据查空结果去做补单、重新扣款之类的动作前，先确认问过了全部来源。检查：动作只在 `answeredBy` 为空且 `failed` 为空时发生。

### 骨架

示意，已编译，未运行（Java 21）。

<!-- skel -->
```java
import java.util.*;

record Txn(String orderId, long amountFen, String status) {}

interface PaymentSource {
    String name();
    int order();                                            // 规则 2：必填，不给缺省
    // 规则 1：查不到返回空列表，查不成才抛异常
    List<Txn> find(String orderId);
}

/** 后面的来源能不能顶替前面的，由装配处决定。 */
enum OnError { FAIL, SKIP }

record Found(String answeredBy, List<Txn> txns, List<String> failed) {}

final class SourceFailed extends RuntimeException {
    SourceFailed(String what, Throwable cause) { super(what, cause); }
}

final class PaymentLookup {
    private final List<PaymentSource> sources;
    private final OnError onError;

    PaymentLookup(List<PaymentSource> list, OnError onError) {
        List<PaymentSource> sorted = new ArrayList<>(list);
        sorted.sort(Comparator.comparingInt(PaymentSource::order));
        Set<String> names = new HashSet<>();
        Set<Integer> orders = new HashSet<>();
        for (PaymentSource s : sorted) {
            // 规则 2：重名、同序在启动时报
            if (!names.add(s.name()) || !orders.add(s.order()))
                throw new IllegalStateException("来源重名或同序: " + s.name());
        }
        if (sorted.isEmpty()) throw new IllegalStateException("一个来源也没有");
        // 规则 6：成员是 PaymentSource，本类不实现它，装不进自己
        this.sources = List.copyOf(sorted);
        this.onError = Objects.requireNonNull(onError);
    }

    Found find(String orderId) {
        Objects.requireNonNull(orderId, "orderId");
        List<String> failed = new ArrayList<>();
        RuntimeException first = null;
        for (PaymentSource s : sources) {
            try {
                List<Txn> txns = Objects.requireNonNull(s.find(orderId), s.name() + " 返回了 null");
                // 规则 5：带上来源
                if (!txns.isEmpty()) return new Found(s.name(), List.copyOf(txns), List.copyOf(failed));
            } catch (RuntimeException e) {
                // 规则 3：选了 FAIL 就立刻失败
                if (onError == OnError.FAIL) throw new SourceFailed("查询失败: " + s.name(), e);
                failed.add(s.name());
                if (first == null) first = e; else first.addSuppressed(e);
            }
        }
        // 规则 4：有人没答上来，就不能说「没有」
        if (first != null) throw new SourceFailed("结果不明，没查成: " + failed, first);
        return new Found("", List.of(), List.of());
    }
}

interface Refunds { void markForReview(String orderId, String reason); }

final class ReconcileService {                              // 调用方：对账任务
    private final PaymentLookup lookup;
    private final Refunds refunds;
    ReconcileService(PaymentLookup lookup, Refunds refunds) { this.lookup = lookup; this.refunds = refunds; }

    void check(String orderId) {
        Found f = lookup.find(orderId);                     // 抛异常就留给下一轮
        // 规则 7：全部问过且都没有，才当作缺单
        if (f.answeredBy().isEmpty() && f.failed().isEmpty())
            refunds.markForReview(orderId, "各来源都没有流水");
    }
}

final class Wiring {
    static ReconcileService reconcile(PaymentSource hub, PaymentSource legacy, Refunds refunds) {
        return new ReconcileService(new PaymentLookup(List.of(hub, legacy), OnError.FAIL), refunds);
    }
}
```

### 边界情况

- 空输入或 null：订单号为 null 立即抛；实现返回 null 当作这一家没查成（按 `OnError` 处理）。
- 重复或重入：只读查询，重复调用无副作用；`markForReview` 要按订单号去重，骨架没有处理。
- 并发：来源清单构造后只读；各实现自己保证线程安全。
- 失败或超时后结果不明：`FAIL` 立即抛；`SKIP` 查到了就用，查空且有人失败则抛。超时设在各来源客户端里，骨架没有处理。
- 上限：按序串行，最长耗时是各家超时之和；来源多时业务里要加总期限。
- 长时间运行：不涉及：没有缓存和常驻状态。

### 和规格卡不一样的地方

- 规格卡的落地草图是「按键选一家」；本页是按先后挨个问。请求里没有键时听本页，有键听规格卡。
- 规格卡要求扩展点返回封闭的结果码、不用异常控制流程；本页查到返回数据、查不成抛异常。这里照本页，理由是「没有」和「没查成」要分开；要跳过时按规则 4，别把没查成当成没有。
- 规格卡要求调用经唯一包装层打点鉴权。业务代码听规格卡：就加在组合类里（骨架里的 `PaymentLookup`，本页没写打点和鉴权）。
