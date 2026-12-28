# 按清单给同一接口套几层（OperationInvokerAdvisor）

[← 返回](README.md) · [规格卡](../../../shapes/S41-wrapper-stack.md) · 实例 [`Z14-06`](cases/Z14-06.md)，贴合；[`R17+1`](cases/R17+1.md)，部分；[`Z24-16`](cases/Z24-16.md)，贴合

## 什么时候照它写

同一个接口的操作要加缓存、计时、审计、切租户这些事，层由清单决定，有的层只套某些操作。
例子：订单服务的「查单」要缓存加审计，「退款」要审计但绝不缓存。
什么时候别用：接口方法很多、只固定改一两个（用 [包住原实现](../../spring/x12/S41-delegating-decorator.md)）；入口处一串过滤器能拦请求（用 [过滤器链](../../spring/x12/S41-web-filter-chain.md)）。

## 框架固定的流程

建每个操作时，按清单顺序逐层套。后套的在外面，所以清单里**排前面的反而在里层**：

<!-- src: module/spring-boot-actuator/src/main/java/org/springframework/boot/actuate/endpoint/annotation/DiscoveredOperationsFactory.java:90-99 -->
```java
	private OperationInvoker applyAdvisors(EndpointId endpointId, OperationMethod operationMethod,
			OperationInvoker invoker) {
		if (this.invokerAdvisors != null) {
			for (OperationInvokerAdvisor advisor : this.invokerAdvisors) {
				invoker = advisor.apply(endpointId, operationMethod.getOperationType(), operationMethod.getParameters(),
						invoker);
			}
		}
		return invoker;
	}
```

连接工厂的装饰器是同一个循环：

<!-- src: module/spring-boot-r2dbc/src/main/java/org/springframework/boot/r2dbc/ConnectionFactoryBuilder.java:194-201 -->
```java
	public ConnectionFactory build() {
		ConnectionFactoryOptions options = buildOptions();
		ConnectionFactory connectionFactory = optionsCapableWrapper.buildAndWrap(options);
		for (ConnectionFactoryDecorator decorator : this.decorators) {
			connectionFactory = decorator.decorate(connectionFactory);
		}
		return connectionFactory;
	}
```

线程任务装饰器只收集清单再合成一个，逐层套的循环在 Spring Framework：

<!-- src: core/spring-boot-autoconfigure/src/main/java/org/springframework/boot/autoconfigure/task/TaskExecutorConfigurations.java:55-61 -->
```java
	private static @Nullable TaskDecorator getTaskDecorator(ObjectProvider<TaskDecorator> taskDecorator) {
		List<TaskDecorator> taskDecorators = taskDecorator.orderedStream().toList();
		if (taskDecorators.size() == 1) {
			return taskDecorators.get(0);
		}
		return (!taskDecorators.isEmpty()) ? new CompositeTaskDecorator(taskDecorators) : null;
	}
```

缓存层命中时不调里层。它是先查、再调、再放，两个并发请求会各调一次（自己写时不要照抄）：

<!-- src: module/spring-boot-actuator/src/main/java/org/springframework/boot/actuate/endpoint/invoker/cache/CachingOperationInvoker.java:81-88 -->
```java
		CacheKey cacheKey = getCacheKey(context);
		CachedResponse cached = this.cachedResponses.get(cacheKey);
		if (cached == null || cached.isStale(accessTime, this.timeToLive)) {
			Object response = this.invoker.invoke(context);
			cached = createCachedResponse(response, accessTime);
			this.cachedResponses.put(cacheKey, cached);
		}
		return cached.getResponse();
```

## 实现者写什么

每层拿到操作信息和里层，决定套或原样返回：

<!-- src: module/spring-boot-actuator/src/main/java/org/springframework/boot/actuate/endpoint/invoker/cache/CachingOperationInvokerAdvisor.java:32-42 -->
```java
	@Override
	public OperationInvoker apply(EndpointId endpointId, OperationType operationType, OperationParameters parameters,
			OperationInvoker invoker) {
		if (operationType == OperationType.READ && CachingOperationInvoker.isApplicable(parameters)) {
			Long timeToLive = this.endpointIdTimeToLive.apply(endpointId);
			if (timeToLive != null && timeToLive > 0) {
				return new CachingOperationInvoker(invoker, timeToLive);
			}
		}
		return invoker;
	}
```

## 写错了谁来拦

编译器查接口。层序只看清单顺序，不打印、不检查；里面某层漏调里层没人查。连接工厂的层没实现可解包接口时，从外面找回原始配置会抛错：

<!-- src: module/spring-boot-r2dbc/src/main/java/org/springframework/boot/r2dbc/ConnectionFactoryBuilder.java:94-101 -->
```java
	public static ConnectionFactoryBuilder derivedFrom(ConnectionFactory connectionFactory) {
		ConnectionFactoryOptions options = extractOptionsIfPossible(connectionFactory);
		if (options == null) {
			throw new IllegalArgumentException(
					"ConnectionFactoryOptions could not be extracted from " + connectionFactory);
		}
		return withOptions(options.mutate());
	}
```

## 照着写

### 规则

1. 层序写成一张「从外到内」的名字清单，只在一处。检查：换清单顺序，不改任何层的代码。
2. 清单里有不认识的名字、重名就启动失败；登记了没启用的打出来。检查：拼错层名，启动抛错。
3. 有先后要求的在装配时查（审计必须在缓存外面）。检查：颠倒两层，启动失败。
4. 每层对每个操作说套或不套，启动时按操作打印实际的层序。检查：日志里退款没有缓存层。
5. 写操作不缓存；缓存键带调用人和租户。检查：两个租户查同一单号各调一次下层。
6. 同一个键的并发请求只调一次下层，失败的结果不留在缓存；等待有期限。检查：下层抛错后下一次重新调。
7. 改线程上下文的层在 `finally` 里恢复原值。检查：里层抛错后，上下文和调用前一样。
8. 记账类的后置动作自己接住异常，不盖掉里层的结果或异常。检查：审计写失败，退款结果不变。

### 骨架

示意，已编译；主路径、失败路径另写测试跑过（Java 21）。

<!-- skel -->
```java
import java.util.*;
import java.util.concurrent.*;

record Op(String name, boolean readOnly) {}

record Call(String tenant, String user, String orderId) {}

interface Invoker {
    String invoke(Call call);
}

interface Layer {
    String name();

    // 规则 4：不适用就返回空
    Optional<Invoker> wrap(Op op, Invoker next);
}

final class Audit implements Layer {
    public String name() { return "audit"; }

    public Optional<Invoker> wrap(Op op, Invoker next) {
        return Optional.of(call -> {
            boolean ok = false;
            try {
                String result = next.invoke(call);
                ok = true;
                return result;
            } finally {
                // 规则 8：审计失败不影响结果
                try {
                    System.out.println("审计 " + op.name() + " " + call.user() + " " + call.orderId() + " " + ok);
                } catch (RuntimeException e) {
                    System.err.println("审计写失败：" + e);
                }
            }
        });
    }
}

final class Tenant implements Layer {
    static final ThreadLocal<String> CURRENT = new ThreadLocal<>();

    public String name() { return "tenant"; }

    public Optional<Invoker> wrap(Op op, Invoker next) {
        return Optional.of(call -> {
            String before = CURRENT.get();
            CURRENT.set(call.tenant());
            try {
                return next.invoke(call);
            } finally {
                // 规则 7：恢复原值
                if (before == null) CURRENT.remove(); else CURRENT.set(before);
            }
        });
    }
}

final class Cache implements Layer {
    private record Entry(FutureTask<String> task, long born) {}

    private static final long TTL = TimeUnit.SECONDS.toNanos(5);

    public String name() { return "cache"; }

    public Optional<Invoker> wrap(Op op, Invoker next) {
        // 规则 5：只缓存读操作
        if (!op.readOnly()) return Optional.empty();
        Map<Call, Entry> entries = new ConcurrentHashMap<>();
        return Optional.of(call -> {
            // 规则 5：Call 整个做键，含租户和调用人
            // 规则 6：「查了再放」一步完成，下层调用在锁外；还没返回的不算过期
            Entry e = entries.compute(call, (k, old) -> old != null
                    && (!old.task().isDone() || System.nanoTime() - old.born() < TTL)
                    ? old : new Entry(new FutureTask<>(() -> next.invoke(call)), System.nanoTime()));
            e.task().run();
            try {
                // 规则 6：等待有期限
                return e.task().get(2, TimeUnit.SECONDS);
            } catch (ExecutionException ex) {
                entries.remove(call, e);
                if (ex.getCause() instanceof RuntimeException r) throw r;
                if (ex.getCause() instanceof Error err) throw err;
                throw new IllegalStateException(ex.getCause());
            } catch (TimeoutException ex) {
                throw new IllegalStateException("等同一请求的结果超时", ex);
            } catch (InterruptedException ex) {
                Thread.currentThread().interrupt();
                throw new IllegalStateException("等待被中断", ex);
            }
        });
    }
}

final class Stacks {
    // 规则 1、2、3：清单从外到内，装配时查
    static Invoker build(Op op, Invoker target, List<String> outerFirst, List<Layer> available) {
        Map<String, Layer> byName = new LinkedHashMap<>();
        for (Layer l : available) {
            if (byName.put(l.name(), l) != null) throw new IllegalStateException("层重名：" + l.name());
        }
        if (!byName.keySet().containsAll(outerFirst) || new HashSet<>(outerFirst).size() != outerFirst.size()) {
            throw new IllegalStateException("清单有未知或重复的层：" + outerFirst + "，已登记：" + byName.keySet());
        }
        int audit = outerFirst.indexOf("audit");
        int cache = outerFirst.indexOf("cache");
        if (cache >= 0 && (audit < 0 || audit > cache)) {
            throw new IllegalStateException("audit 必须在 cache 外面");
        }
        Invoker invoker = target;
        List<String> used = new ArrayList<>();
        for (String name : outerFirst.reversed()) {
            Optional<Invoker> wrapped = byName.get(name).wrap(op, invoker);
            if (wrapped.isPresent()) {
                invoker = wrapped.get();
                used.addFirst(name);
            }
        }
        // 规则 2、4：打印实际层序和没启用的层
        Set<String> unused = new LinkedHashSet<>(byName.keySet());
        unused.removeAll(outerFirst);
        System.out.println(op.name() + " 层序（外到内）：" + used + "；未启用：" + unused);
        return invoker;
    }
}

final class OrderService {
    private final Invoker query;
    private final Invoker refund;

    OrderService(Invoker queryTarget, Invoker refundTarget) {
        List<Layer> layers = List.of(new Audit(), new Tenant(), new Cache());
        List<String> order = List.of("audit", "tenant", "cache");
        this.query = Stacks.build(new Op("query", true), queryTarget, order, layers);
        this.refund = Stacks.build(new Op("refund", false), refundTarget, order, layers);
    }

    String query(Call call) { return query.invoke(call); }

    String refund(Call call) { return refund.invoke(call); }
}
```

### 边界情况

- 空输入或 null：清单或层为 null 抛错。`Call` 里的字段不查 null，业务里要先校验。
- 重复或重入：退款层不做幂等，靠下层用单号去重。
- 并发：层链装配后不变；缓存见规则 6。执行下层的线程就是第一个拿到任务的请求。
- 失败或超时：里层异常原样抛出。2 秒只限制跟着等的请求，执行下层的那个请求不受限，下层调用要自带超时。超时的写操作结果不明，要查单，不能直接重发。
- 缓存与写：退款不清查单缓存，之后最多 5 秒内查单可能拿到旧结果。要立即看到新值就别缓存，或写完后清掉对应的键。
- 计时层的位置：放缓存外面量的是调用方看到的耗时（含命中），放里面只量下层真正被调用的那些。
- 数量上限：缓存条目没有上限，过期的也只在同键再来时换掉。业务里要换成有上限的缓存。
- 长时间运行：层要持有连接、线程时，骨架没有处理关闭，按从外到内的顺序关。

### 和规格卡不一样的地方

- 框架的清单是「前面的在里层」，也不打印。这里照规格卡：装配处写明次序并查；清单方向照本页写成从外到内，读起来和执行顺序一致。
- 规格卡要下层变化能上报、按反序拆除，这里的层不持有资源，没写。层持有资源时听规格卡。
- 规格卡要求不往里传的层在登记时声明次数（R10）。缓存层命中时不调里层，清单里只有名字。听规格卡：缓存层登记成 0 到 1 次。
