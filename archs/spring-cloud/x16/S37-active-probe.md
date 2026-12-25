# 定时探活，探不通就摘下（HealthCheckServiceInstanceListSupplier）

[← 返回](README.md) · [规格卡](../../../shapes/S37-heartbeat-lease.md) · 实例 [`Z04-07`](cases/Z04-07.md)，部分；同类 [`Z19-01`](cases/Z19-01.md)，部分 · [直接看「照着写」](#照着写)

缺什么：没有对方续约，也没有续约时间戳；判断依据是本端这一轮探到了什么。

## 什么时候照它写

对方不会来报到，你手里有名单，要定时挨个问，只用问得通的。业务例子：支付路由维护一组渠道节点，扣款只发给最近探得通的节点。
什么时候别用：对方能主动报到，照 [登记续约](S37-register-and-renew.md)；只是问一件事办完没有、有总期限，照 [轮询到期限](../../spring-boot/x16/S36-poll-until-deadline.md)。

## 框架固定的流程

取名单、探活、保留最近一份结果，初始延迟后开始；初始化时就订阅，没有请求也在跑。

<!-- src: spring-cloud-commons/spring-cloud-loadbalancer/src/main/java/org/springframework/cloud/loadbalancer/core/HealthCheckServiceInstanceListSupplier.java:73-79 -->
```java
Flux<List<ServiceInstance>> aliveInstancesFlux = Flux.defer(delegate)
	.repeatWhen(completed -> completed.takeWhile(emitted -> this.healthCheck.getRefetchInstances())
		.delayElements(healthCheck.getRefetchInstancesInterval()))
	.switchMap(serviceInstances -> healthCheckFlux(serviceInstances).map(List::copyOf));
aliveInstancesReplay = aliveInstancesFlux.delaySubscription(healthCheck.getInitialDelay())
	.replay(1)
	.refCount(1);
```

每个实例探一次，出错或超过一个间隔没回应就不放进结果：

<!-- src: spring-cloud-commons/spring-cloud-loadbalancer/src/main/java/org/springframework/cloud/loadbalancer/core/HealthCheckServiceInstanceListSupplier.java:95-113 -->
```java
Mono<ServiceInstance> alive = isAlive(instance).onErrorResume(error -> {
	if (LOG.isDebugEnabled()) {
		LOG.debug(String.format(
				"Exception occurred during health check of the instance for service %s: %s",
				instance.getServiceId(), instance.getUri()), error);
	}
	return Mono.empty();
}).timeout(healthCheck.getInterval(), Mono.defer(() -> {
	if (LOG.isDebugEnabled()) {
		LOG.debug(String.format(
				"The instance for service %s: %s did not respond for %s during health check",
				instance.getServiceId(), instance.getUri(), healthCheck.getInterval()));
	}
	return Mono.empty();
})).handle((isHealthy, sink) -> {
	if (isHealthy) {
		sink.next(instance);
	}
});
```

缺省每探通一个就发一次目前的名单；一轮完了隔一个间隔再来：

<!-- src: spring-cloud-commons/spring-cloud-loadbalancer/src/main/java/org/springframework/cloud/loadbalancer/core/HealthCheckServiceInstanceListSupplier.java:117-127 -->
```java
	List<ServiceInstance> result = new ArrayList<>();
	if (healthCheck.isUpdateResultsList()) {
		return Flux.merge(checks).map(alive -> {
			result.add(alive);
			return result;
		}).defaultIfEmpty(result);
	}
	return Flux.merge(checks).collectList();
})
	.repeatWhen(completed -> completed.takeWhile(emitted -> healthCheck.getRepeatHealthCheck())
		.delayElements(healthCheck.getInterval()));
```

记录式选主（`Z19-01`）也是定时去查：领导者记在一份记录上，它的 Pod 就绪就沿用，否则撤掉或抢占。

<!-- src: spring-cloud-kubernetes/spring-cloud-kubernetes-fabric8-leader/src/main/java/org/springframework/cloud/kubernetes/fabric8/leader/Fabric8LeadershipController.java:68-80 -->
```java
	if (leader != null && isPodReady(leader.getId())) {
		handleLeaderChange(leader);
		return;
	}

	if (leader != null && leader.isCandidate(candidate)) {
		revoke(configMap);
	}
	else {
		acquire(configMap);
	}
});

```

## 实现者写什么

给探活函数（现成的有三种 HTTP 客户端版），按服务配路径，或覆盖 `isAlive`。配 `interval`、`initial-delay`、`refetch-instances`、`update-results-list`。

## 写错了谁来拦

运行时只把探测的异步异常和超时当不健康。探活函数写错没人检查。

- **间隔和单次超时是同一个值**（缺省 25 秒）。
- **一次探不通就摘**，没有连续次数。
- **名单缺省不重取**（`refetch-instances` 为 false）。下层不会自己推新名单时，新实例看不到。
- **缺省边探边发**：每一轮刚开始时名单只有先探通的几个，请求会挤到它们上面。改 `update-results-list=false`。
- 某服务的路径配成空串，等于不探，直接算通过。

## 照着写

### 规则

1. 探测由装配处启动并按固定间隔跑，不靠请求触发；结果太旧就不再信。检查：停掉巡检后路由报错而不是一直用旧名单。
2. 单次探测有自己的超时，短于间隔，启动时校验。检查：配大了起不来。
3. 一个节点的探测抛任何异常（含当场抛出）只算它不通过。检查：让探针直接抛错，其余节点照常、下一轮照跑。
4. 一轮全部查完再把结果一次记进去。检查：读名单的人看不到只记了一半的一轮。
5. 连续失败几次才摘要显式配置，通一次即放回。检查：阈值 2 时单次抖动不摘。
6. 节点名单每轮重新取。检查：新增节点在下一轮出现。
7. 没有可用节点时明确报「全都不通」并告警，不退回全名单、也不硬放一个出来试；探测对摘掉的节点照跑，通了自己回来。检查：全部探不通时扣款失败且不发请求，恢复后下一轮能用。
8. 办事的真实请求也是证据：连不上和结果不明记一次失败，收到回话（含明确回绝）记一次通；一个节点只有一份状态，探活和真实请求走同一个入口改。一轮探活开始后又来了相反的真实结果，这一轮对该节点的结果作废。检查：阈值 2 时一次探活失败加一次连不上就摘掉；探活途中被真实请求摘掉的节点，不被这一轮的「通」放回。

### 骨架

骨架分几块，哪些能省：

| 块（类名） | 管哪几条规则 | 能不能省 |
|---|---|---|
| `HealthyNodes` 的 `start`、`round`、`check`、`mark`、`current` | 1、3、4、5 | 不能 |
| `ProbeConfig` | 2、5 | 不能（启动校验） |
| `HealthyNodes` 的 `source` | 6 | 地址写死时可换成固定的 `List<Node>`，规则 6 不适用 |
| `report`、`reports`、`Report`、`seq` | 8 | 真实请求不经过本端、只有探活时省 |
| `Channel`、`PaymentRouter` | 7、8 的调用方 | 发请求另有代码时省；那段代码要接着做：名单空就告警不发，结果交给 `report` |

示意，已编译（Java 21）。跑过 `HealthyNodes`：探不通摘下和放回、探针当场抛错和卡住不返回、真实请求失败和探活合着计数、过时的探活结果作废、取名单卡住后结果过旧。`PaymentRouter`、长时间运行没有跑。

<!-- skel -->
```java
import java.time.*;
import java.util.*;
import java.util.concurrent.*;
import java.util.concurrent.atomic.*;
import java.util.function.*;

record Node(String id, String url) {}
interface Probe { CompletableFuture<Boolean> ping(Node node); }   // 自带超时，超时只是丢结果、不关连接
record ProbeConfig(Duration interval, Duration timeout, int failuresToRemove) {
    ProbeConfig {
        // 规则 2：单次超时短于间隔
        if (timeout.toMillis() <= 0 || timeout.compareTo(interval) >= 0)
            throw new IllegalArgumentException("探测超时要大于 0 且短于间隔");
        // 规则 5：次数显式给
        if (failuresToRemove < 1) throw new IllegalArgumentException("失败次数至少 1");
    }
}
final class HealthyNodes implements AutoCloseable {
    private final Supplier<List<Node>> source;
    private final Probe probe;
    private final ProbeConfig config;
    private final ScheduledExecutorService timer = Executors.newSingleThreadScheduledExecutor();
    private final ExecutorService pings = Executors.newVirtualThreadPerTaskExecutor();
    // 规则 8：每个节点一份状态。下面这些字段都只在本对象的锁里读写
    private final Map<Node, Integer> failures = new HashMap<>();
    private final Set<Node> healthy = new HashSet<>();
    private List<Node> listed = List.of();
    private long checkedAtNanos = System.nanoTime();
    private final Map<Node, Report> reports = new HashMap<>();   // 最近一次真实请求的结果
    private long seq;
    private record Report(long seq, boolean ok) {}

    HealthyNodes(Supplier<List<Node>> source, Probe probe, ProbeConfig config) {
        this.source = source;
        this.probe = probe;
        this.config = config;
    }
    // 规则 1：装配处必须调，和有没有请求无关
    void start() {
        timer.scheduleWithFixedDelay(this::round, 0, config.interval().toMillis(), TimeUnit.MILLISECONDS);
    }
    private void round() {
        try {
            // 规则 6：每轮重取名单
            List<Node> nodes = source.get().stream().map(Objects::requireNonNull).distinct().toList();
            long startedAt;
            synchronized (this) { startedAt = seq; }
            Map<Node, CompletableFuture<Boolean>> checks = new LinkedHashMap<>();
            for (Node node : nodes) checks.put(node, check(node));
            Map<Node, Boolean> results = new LinkedHashMap<>();
            checks.forEach((node, result) -> results.put(node, result.join()));   // 锁外等
            synchronized (this) {                       // 规则 4：整轮查完一次记进去
                listed = nodes;
                results.forEach((node, ok) -> {         // 规则 8：比真实结果旧且相反的作废
                    Report r = reports.get(node);
                    if (r == null || r.seq() <= startedAt || r.ok() == ok) mark(node, ok);
                });
                reports.keySet().retainAll(nodes);
                failures.keySet().retainAll(nodes);
                healthy.retainAll(nodes);
                checkedAtNanos = System.nanoTime();
            }
        } catch (Throwable e) {
            // 本轮作废、保留上一份；抛出去定时任务会停
            System.err.println("本轮探活失败 " + e);
        }
    }
    private CompletableFuture<Boolean> check(Node node) {
        // 规则 2、3：在别的线程里发起，当场抛错或卡住不返回，都只算这一个不通过
        return CompletableFuture.supplyAsync(() -> probe.ping(node), pings)
                .thenCompose(Function.identity())
                .orTimeout(config.timeout().toMillis(), TimeUnit.MILLISECONDS)
                .handle((ok, error) -> error == null && Boolean.TRUE.equals(ok));
    }
    // 规则 8：改状态的唯一入口
    private synchronized void mark(Node node, boolean ok) {
        if (ok) {                                       // 规则 5：通一次清零、放回
            failures.remove(node);
            healthy.add(node);
        } else if (failures.merge(node, 1, Integer::sum) >= config.failuresToRemove()) {
            healthy.remove(node);
        }
    }
    /** 真实请求的结果。不刷新 checkedAtNanos，巡检停了照样能发现。 */
    synchronized void report(Node node, boolean ok) {
        if (!listed.contains(node)) return;
        reports.put(node, new Report(++seq, ok));
        mark(node, ok);
    }
    synchronized List<Node> current() {
        // 规则 1：超过三个间隔没巡检，当作不可用
        if (System.nanoTime() - checkedAtNanos > config.interval().multipliedBy(3).toNanos())
            return List.of();
        return listed.stream().filter(healthy::contains).toList();
    }
    public void close() { timer.shutdownNow(); pings.shutdownNow(); }
}
// 按订单号幂等，自带超时；连不上或没等到回话抛 UncheckedIOException，回绝用返回值表达
interface Channel { String charge(Node node, String orderId); }

final class PaymentRouter {
    private final HealthyNodes nodes;
    private final Channel channel;
    private final AtomicInteger turn = new AtomicInteger();
    PaymentRouter(HealthyNodes nodes, Channel channel) { this.nodes = nodes; this.channel = channel; }

    static PaymentRouter wire(Supplier<List<Node>> source, Probe probe, Channel channel) {
        HealthyNodes nodes = new HealthyNodes(source, probe,
                new ProbeConfig(Duration.ofSeconds(10), Duration.ofSeconds(2), 2));
        nodes.start();
        return new PaymentRouter(nodes, channel);
    }
    String charge(String orderId) {
        List<Node> usable = nodes.current();
        // 规则 7：全都不通就报错，不发请求
        if (usable.isEmpty()) {
            System.err.println("告警：支付节点全都不通");        // 换成业务的告警
            throw new IllegalStateException("支付节点全都不通");
        }
        Node node = usable.get(Math.floorMod(turn.getAndIncrement(), usable.size()));
        try {
            String reply = channel.charge(node, orderId);
            nodes.report(node, true);                   // 规则 8：有回话就是通
            return reply;
        } catch (java.io.UncheckedIOException e) {
            nodes.report(node, false);                  // 规则 8：连不上、结果不明记一次
            throw e;
        }
    }
}
```

### 一起用时

固定几个地址，一个不通换下一个（[换地址重试](../x7/S12-next-instance.md)），坏的先摘掉、后台探通再放回（本页）。

谁管什么：

- 打乱还是按顺序：有主备（配置里的先后就是优先级）按配置顺序；只是几个对等地址时打乱或轮转，避免流量全压第一个（本页 `PaymentRouter` 是轮转）。下面的接线用参数 `primaryStandby` 选：`true` 按顺序，`false` 每笔打乱。
- 本页的 `HealthyNodes` 只回答「现在哪些地址能接新请求」，状态只在它里面，改状态只走 `mark`。
- 换地址那页的 `StockClient` 只管这一笔请求换不换、查不查单，不自己记谁坏了。
- 两边只在两个口上接：`Registry.instances` 读健康名单；包一层 `Stock`，把每次真实调用的结果交给 `report`。

定死的几条：

- 计数：真实请求连不上和探活失败记在同一个计数上。
- 清零：办事的请求收到回话（成功或明确回绝）、探活成功，任一个都清零并放回。查单既不记失败也不清零：挂住的地址常常查得通，拿它清零就永远摘不掉；查单紧跟在刚记过失败的那次请求后面，再记一次失败，一个请求就把阈值 2 用完了。探活通而业务口不通时，低流量下可能总攒不够次数；探活要探能代表业务口的东西。
- 结果不明：对地址算一次不通（挂住的节点就是这个样子）。这笔请求本身仍按换地址那页规则 4 查单，两件事分开。
- 对方说忙且保证没受理（`Busy`）：换下一个，不计数、不清零，也不占换地址的名额（换地址那页规则 5）。一直忙的地址不会被摘掉，按顺序试时每笔仍先碰它一次，但挡不住后面的地址；不另加「忙多久算不通」，因为它探活照样通，摘了下一轮又放回。不保证没受理的「忙」按结果不明记（换地址那页规则 2）。
- 全部被摘掉：不放一个出来试。新请求得到「没做成（全都不通）」并告警；探活对摘掉的地址照跑，通了自己回来。扣款这类请求不适合拿来试探。
- 查单不看健康名单：发给过的地址即使被摘了也要能问（`Registry.known`）。

下面这段不是独立文件，所以标成 `text`，仓库脚本不单独查它。接在两页骨架后面（合成一个文件，`import` 合并到一处）能编译（Java 21）；改了两页骨架要重拼一次。本页骨架里的 `Channel`、`PaymentRouter` 用不上。拼好的整份跑过：连不上换下一个并摘除、忙不计数、超时计数且查单（查单不清零）、认不出的异常也计数、全部摘掉后返回「没做成」、探通后放回、地址写死且全挂住时按总时限结束、上限换一次且前两个忙时第三个办成、按顺序和打乱两种接线。

```text
final class ReportingStock implements Stock {
    private final Stock real;
    private final HealthyNodes health;
    ReportingStock(Stock real, HealthyNodes health) { this.real = real; this.health = health; }

    static Node node(Instance i) { return new Node(i.id(), i.url()); }

    @Override
    public void reserve(Instance at, Request r, Duration timeout) throws NotDone, Rejected, Unsure {
        try {
            real.reserve(at, r, timeout);
            health.report(node(at), true);
        } catch (Rejected e) {
            health.report(node(at), true);       // 回绝也是通的
            throw e;
        } catch (Busy e) {
            throw e;                             // 忙：不计数
        } catch (NotDone | Unsure | RuntimeException e) {    // 认不出的异常也是结果不明
            health.report(node(at), false);
            throw e;
        }
    }

    @Override
    public Found query(Instance at, String key, Duration timeout) throws NotDone, Unsure {
        return real.query(at, key, timeout);     // 查单不记账
    }
}

record HealthyRegistry(List<Instance> fixed, HealthyNodes health) implements Registry {
    public List<Instance> instances(String service) {
        List<Node> usable = health.current();
        return fixed.stream().filter(i -> usable.contains(ReportingStock.node(i))).toList();   // 保持配置顺序
    }
    public List<Instance> known(String service) { return fixed; }
}

final class FixedAddressWiring {
    // primaryStandby：有主备传 true（按配置顺序），对等地址传 false（打乱）。maxSwitches：业务的换地址上限
    static StockClient wire(List<Instance> fixed, boolean primaryStandby, int maxSwitches, Stock real,
                            Probe probe, Journal journal, Alarm alarm, ScheduledExecutorService timer) {
        HealthyNodes health = new HealthyNodes(() -> fixed.stream().map(ReportingStock::node).toList(),
                probe, new ProbeConfig(Duration.ofSeconds(10), Duration.ofSeconds(2), 2));
        Ladder ladder = new Ladder(0, Math.min(maxSwitches, fixed.size() - 1), primaryStandby,   // 原地不重试
                Duration.ofSeconds(5), Duration.ofSeconds(1), Duration.ofMillis(100));
        health.start();                          // 配置校验过了才启动；停机时调 close()
        StockClient client = new StockClient(new HealthyRegistry(fixed, health),
                new ReportingStock(real, health), journal, alarm, ladder, true);   // true：对方书面承诺共用去重记录才填
        timer.scheduleWithFixedDelay(() -> {
            try { client.recheck(); }
            catch (Throwable e) { alarm.raise("recheck", e.toString()); }
        }, 30, 30, TimeUnit.SECONDS);
        return client;
    }
}
```

固定几个地址时，哪些层能拿掉（要压行数时照这张表，不会丢规则）：

| 层 | 能不能拿掉 | 拿掉以后规则落在哪（S12 指换地址那页） |
|---|---|---|
| `Registry`、`HealthyRegistry` | 能 | `StockClient` 直接持有 `fixed` 和 `health`：`candidates()` 按 `health.current()` 过滤（S12 规则 5、本页 7）；`lookUp`、`resendTargets` 用全部 `fixed`（S12 规则 4） |
| `ReportingStock` | 能 | `health.report` 写进 `send` 的各个分支：成功、回绝记通，`Busy` 不记，其余记失败；`lookUp` 不记（本页规则 8） |
| `Ladder` | 能 | 次数、时限做成 `StockClient` 的字段，校验搬进构造器（S12 规则 6） |
| `Channel`、`PaymentRouter` | 能 | 名单空的告警在 `send` 开头（本页规则 7） |
| `Node` 或 `Instance` | 能合成一个 | 计数按它区分，两边用同一个类型（本页规则 8） |
| `HealthyNodes`、`ProbeConfig` | 不能 | 本页规则 1–5、8 |
| `Journal`、`lookUp`、`recheck` | 写请求不能 | S12 规则 3、4；只有读请求时见那页的表 |

### 边界情况

- 空输入或 null：名单为空时扣款报错；名单里有 null 时整轮作废、保留上一份。
- 重复：完全相同的节点在取名单时去重，只探一次。
- 并发：状态只在对象锁里读写；探测在锁外等，锁里只做记账。
- 迟到的旧失败：节点刚放回，摘掉前发出的请求才超时，仍记一次；一批这样的请求凑够次数会再摘一轮。同时在途的几个请求一起失败也各记一次。
- 巡检卡住：探针卡住只算那一个不通过；`source.get()` 卡住则整轮停住，三个间隔后全部报不通且不会自己恢复，取名单要自带时限。
- 失败或超时：探不通计一次；扣款本身超时的处置见 [调下游挂时限](S36-timeout-per-route.md)。
- 启动：第一轮完成前名单为空，扣款报错（此时真实请求的结果也不收）；要等名单就绪再接流量，骨架没有处理。
- 取值：间隔 10 秒、超时 2 秒、连续 2 次、过旧按 3 个间隔都是示意值。最晚约「次数乘（间隔加超时）」才摘掉坏节点，按能忍受多久定；节点很多时要限同时探测的个数。
- 长时间运行：停机调 `close()`；下线节点的计数每轮清掉。

### 和规格卡不一样的地方

- 规格卡是对方续约、框架看时间戳；这里是本端去问。对方能主动报到时听规格卡，只能去问时照本页。
- 框架一次探不通就摘。照本页规则 5：次数显式配，理由是一次网络抖动不该摘掉节点。
- 规格卡要求摘除前复查刚有没有动静。这里「动静」就是真实请求的回话，它走同一个入口清零，锁内判断和摘除是一步，不用另外复查。听本页。
