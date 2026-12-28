# 一层层筛候选名单（ServiceInstanceListSupplier）

[← 返回](README.md) · [规格卡](../../../shapes/S41-wrapper-stack.md) · 实例 [`Z04-02`](cases/Z04-02.md)，贴合

## 什么时候照它写

先拿到一份候选名单，再按几条要求逐层加工，每条要求能单独开关。取名单和加工用同一个接口。
例子：选支付渠道。渠道清单缓存一份，停用的剔掉，优先同地区，重试时避开上次那家。
什么时候别用：只要判一笔单能不能做（用 S22）；每层要改写请求或决定往不往下调（用 [过滤器链](../../spring/x12/S41-web-filter-chain.md)）。

## 框架固定的流程

建造器先造最里层，再按调用 `with…` 的先后一层层包上去，后登记的在外面：

<!-- src: spring-cloud-commons/spring-cloud-loadbalancer/src/main/java/org/springframework/cloud/loadbalancer/core/ServiceInstanceListSupplierBuilder.java:384-394 -->
```java
	public ServiceInstanceListSupplier build(ConfigurableApplicationContext context) {
		Assert.notNull(baseCreator, "A baseCreator must not be null");

		ServiceInstanceListSupplier supplier = baseCreator.apply(context);

		for (DelegateCreator creator : creators) {
			supplier = creator.apply(context, supplier);
		}

		return supplier;
	}
```

选中了谁要告诉里层。基类负责往里传，里层没实现回调接口就到此为止：

<!-- src: spring-cloud-commons/spring-cloud-loadbalancer/src/main/java/org/springframework/cloud/loadbalancer/core/DelegatingServiceInstanceListSupplier.java:51-56 -->
```java
	@Override
	public void selectedServiceInstance(ServiceInstance serviceInstance) {
		if (delegate instanceof SelectedInstanceCallback selectedInstanceCallbackDelegate) {
			selectedInstanceCallbackDelegate.selectedServiceInstance(serviceInstance);
		}
	}
```

## 实现者写什么

继承基类，拿里层的名单来加工。偏好型的条件筛空了就退回原名单：

<!-- src: spring-cloud-commons/spring-cloud-loadbalancer/src/main/java/org/springframework/cloud/loadbalancer/core/ZonePreferenceServiceInstanceListSupplier.java:89-103 -->
```java
		if (zone != null) {
			List<ServiceInstance> filteredInstances = new ArrayList<>();
			for (ServiceInstance serviceInstance : serviceInstances) {
				String instanceZone = getZone(serviceInstance);
				if (zone.equalsIgnoreCase(instanceZone)) {
					filteredInstances.add(serviceInstance);
				}
			}
			if (!filteredInstances.isEmpty()) {
				return filteredInstances;
			}
		}
		// If the zone is not set or there are no zone-specific instances available,
		// we return all instances retrieved for given service id.
		return serviceInstances;
```

缓存层命中就不调里层。注意它向里要数据时调的是不带请求的 `get()`：

<!-- src: spring-cloud-commons/spring-cloud-loadbalancer/src/main/java/org/springframework/cloud/loadbalancer/core/CachingServiceInstanceListSupplier.java:62-68 -->
```java
			else {
				List<ServiceInstance> list = cache.get(serviceId, List.class);
				if (list != null && !list.isEmpty()) {
					return Flux.just(list);
				}
			}
			return delegate.get().take(1).doOnNext(instances -> {
```

最里层向服务发现要名单，超时和出错都换成空名单：

<!-- src: spring-cloud-commons/spring-cloud-loadbalancer/src/main/java/org/springframework/cloud/loadbalancer/core/DiscoveryClientServiceInstanceListSupplier.java:83-90 -->
```java
		this.serviceInstances = Flux
			.defer(() -> delegate.getInstances(serviceId).collectList().flux().timeout(timeout, Flux.defer(() -> {
				logTimeout();
				return Flux.just(new ArrayList<>());
			})).onErrorResume(error -> {
				logException(error);
				return Flux.just(new ArrayList<>());
			}));
```

## 写错了谁来拦

缺最里层、里层为 null 时装配断言失败。层的次序没有检查。

- 看请求内容的层放在缓存里面，拿不到请求，等于没开。带请求的 `get` 缺省实现就是丢掉请求调 `get()`，缓存层和健康检查层都用的这个缺省。
- 缓存放在筛选外面还是里面，缓存的内容不一样。
- 取名单失败和「一个都没有」长得一样，都是空名单。
- 有的条件筛空了退回全部，有的（如健康检查）就是空。写新层要自己定是哪一种。
- 直接实现接口、不继承基类、又没自己实现回调和生命周期接口的层，会让选中回调和启动关闭在这一层断掉。

## 照着写

### 规则

1. 不看请求的层（取数、缓存）和看请求的层分成两个接口，后者只能包在外面。检查：把按请求筛的层塞进缓存里面，编译不过。
2. 每层登记时说清是硬条件还是偏好：硬条件筛空就空，偏好筛空退回原名单。检查：全部停用时得到空名单，没有同地区时得到全部。
3. 退回原名单要记日志。检查：日志里有层名。
4. 取数失败要抛出来，不换成空名单；空名单不进缓存。检查：配置中心超时得到异常，下一次重新取。
5. 层不改传进来的名单，返回新的。检查：名单都是不可变的。
6. 选中回调和关闭由基类往里传，层覆盖时必须调父类。检查：最里层能收到两者。
7. 层序写在一处，偏好层排在硬条件层外面。检查：把硬条件写到偏好外面，装配时抛错。
8. 层里不存上一次请求的东西；要记就放进请求对象。检查：看请求的层字段全是 final。

### 骨架

示意，已编译，未运行（Java 21）。

<!-- skel -->
```java
import java.time.*;
import java.util.*;
import java.util.function.*;

record Channel(String id, String region, boolean enabled) {}
record PayRequest(String orderId, String region, String previousChannel) {}

/** 规则 1：这一类层看不到请求，所以可以缓存。 */
interface ChannelSource { List<Channel> load(); }

final class CachedSource implements ChannelSource {
    private final ChannelSource inner;
    private final Duration ttl;
    private final Clock clock;
    private List<Channel> cached = List.of();
    private Instant expires = Instant.MIN;

    CachedSource(ChannelSource inner, Duration ttl, Clock clock) {
        this.inner = inner; this.ttl = ttl; this.clock = clock;
    }
    public synchronized List<Channel> load() {
        if (!cached.isEmpty() && clock.instant().isBefore(expires)) return cached;
        // 规则 4：inner 抛错原样抛出；空结果下次仍会重取
        cached = List.copyOf(inner.load());
        expires = clock.instant().plus(ttl);
        return cached;
    }
}

interface ChannelSupplier extends AutoCloseable {
    List<Channel> get(PayRequest request);
    default void selected(PayRequest request, Channel channel) {}
    default void close() {}
}

abstract class Forwarding implements ChannelSupplier {
    protected final ChannelSupplier delegate;
    Forwarding(ChannelSupplier delegate) { this.delegate = Objects.requireNonNull(delegate); }
    public List<Channel> get(PayRequest request) { return delegate.get(request); }
    // 规则 6：基类往里传
    public void selected(PayRequest request, Channel channel) { delegate.selected(request, channel); }
    public void close() { delegate.close(); }
}

enum Kind { REQUIRED, PREFERRED }

// 规则 8：字段全是 final
final class Narrow extends Forwarding {
    private final String name;
    private final Kind kind;
    private final BiPredicate<PayRequest, Channel> keep;

    Narrow(ChannelSupplier delegate, String name, Kind kind, BiPredicate<PayRequest, Channel> keep) {
        super(delegate);
        this.name = name; this.kind = kind; this.keep = keep;
    }
    @Override public List<Channel> get(PayRequest request) {
        List<Channel> all = delegate.get(request);
        // 规则 5：返回新名单
        List<Channel> kept = all.stream().filter(c -> keep.test(request, c)).toList();
        // 规则 2：偏好筛空才退回
        if (kept.isEmpty() && kind == Kind.PREFERRED && !all.isEmpty()) {
            // 规则 3
            System.out.println(name + " 没有符合的，退回 " + all.size() + " 家，订单 " + request.orderId());
            return all;
        }
        return kept;
    }
}

record Rule(String name, Kind kind, BiPredicate<PayRequest, Channel> keep) {}

final class Suppliers {
    /** 规则 7：清单从里到外，硬条件全部在偏好前面。 */
    static ChannelSupplier build(ChannelSource source, List<Rule> rules) {
        ChannelSupplier supplier = request -> source.load();
        boolean preferring = false;
        for (Rule rule : rules) {
            if (rule.kind() == Kind.PREFERRED) preferring = true;
            else if (preferring) throw new IllegalStateException("硬条件不能排在偏好外面: " + rule.name());
            supplier = new Narrow(supplier, rule.name(), rule.kind(), rule.keep());
        }
        return supplier;
    }
}

final class PaymentRouter {
    private final ChannelSupplier supplier;

    PaymentRouter(ChannelSource config) {
        this.supplier = Suppliers.build(new CachedSource(config, Duration.ofSeconds(30), Clock.systemUTC()), List.of(
                new Rule("enabled", Kind.REQUIRED, (r, c) -> c.enabled()),
                new Rule("region", Kind.PREFERRED, (r, c) -> c.region().equals(r.region())),
                new Rule("not-previous", Kind.PREFERRED, (r, c) -> !c.id().equals(r.previousChannel()))));
    }

    Channel route(PayRequest request) {
        List<Channel> candidates = supplier.get(request);
        if (candidates.isEmpty()) throw new IllegalStateException("没有可用渠道: " + request.orderId());
        Channel chosen = candidates.get(Math.floorMod(request.orderId().hashCode(), candidates.size()));
        supplier.selected(request, chosen);
        return chosen;
    }

    // 规则 6：应用停机时从最外层关起
    void shutdown() { supplier.close(); }
}
```

### 边界情况

- 空输入或 null：名单里有 null 在 `List.copyOf` 抛错；没有上次渠道时 `previousChannel` 为 null，全部保留。
- 重复或重入：同一订单同样的名单选到同一家。
- 并发：层没有可变状态；缓存用 `synchronized`，取数慢时其他请求跟着等。
- 失败或超时：取数异常原样抛出。取数要自带超时。缓存过期后取数失败，骨架不用旧名单；能接受旧名单就在缓存层里写明最长用多久。
- 两个偏好的先后有影响：地区筛完只剩上次那家时，避开层会退回，重试还是那家。避开更重要就把它排在地区里面。
- 重试换渠道：上一笔结果不明时不能换渠道重扣，先查单。这件事骨架没有处理。
- 数量上限：名单是几家渠道的量级，逐层复制没问题。
- 长时间运行：停用某渠道最多 30 秒后生效。要立刻生效就别缓存这个字段。

### 和规格卡不一样的地方

- 规格卡的套层是同一个接口。这里取数和筛选分成两个接口（听本页）：带请求和不带请求混在一个接口里，放错位置不报错。
- 框架里后登记的在外面，次序不检查。这里照规格卡在装配处查。
- 规格卡要按反序关闭。这里只由基类从外往里传，层持有资源时听规格卡：先关自己再调父类。
- 规格卡要求不往里传的层在登记时声明次数（R10）。`CachedSource` 缓存没过期时不调里层，是直接 new 出来的，没有登记。听规格卡：装配处写明它调 0 到 1 次。
