# 整张表缓存，收到事件在旁边重建再换（CachingRouteLocator）

[← 返回](README.md) · [规格卡](../../../shapes/S39-invalidate-on-change.md) · 实例 [`Z12-06`](cases/Z12-06.md)、[`Z13-12`](cases/Z13-12.md)，部分 · [直接看「照着写」](#照着写)

## 什么时候照它写

每个请求都要扫一遍的整张表（路由表、审批规则表、渠道列表）。来源变了能发事件。读的人不能停下来等重建，所以先在旁边建好新表，成功了一次换掉。

业务例子：支付路由表按金额和地区选渠道，运营改规则后几秒内生效，改错了继续用旧的。

和 [整张表换新](../../own/x6/S11-swap-whole-table.md) 的分工：那页管改表这一头（发布入口、版本号做主键、大改要确认、历史版本）；本页管跑着的服务这一头（事件或定时发现变化、旁边重建、校验引用、读不到怎么办）。

别用的时候：只按键读其中几条，照 [读时加载、改时作废](../../spring/x17/S38-load-and-evict.md)。重建很便宜、可以让下一个请求做，照 [只记过期](S39-mark-stale.md)。

## 框架固定的流程

收到刷新事件后先把新列表整个取齐。事件带元数据且已有旧表时，只重取匹配的那部分，和其余旧条目合并：

<!-- src: spring-cloud-gateway/spring-cloud-gateway-server-webflux/src/main/java/org/springframework/cloud/gateway/route/CachingRouteLocator.java:86-106 -->
```java
	@Override
	public void onApplicationEvent(RefreshRoutesEvent event) {
		try {
			if (this.cache.containsKey(CACHE_KEY) && event.isScoped()) {
				final Mono<List<Route>> scopedRoutes = fetch(event.getMetadata()).collect(Collectors.toList())
					.onErrorResume(s -> Mono.just(List.of()));

				scopedRoutes.subscribe(scopedRoutesList -> {
					updateCache(Flux.concat(Flux.fromIterable(scopedRoutesList), getNonScopedRoutes(event))
						.sort(AnnotationAwareOrderComparator.INSTANCE));
				}, this::handleRefreshError);
			}
			else {
				final Mono<List<Route>> allRoutes = fetch().collect(Collectors.toList());
				allRoutes.subscribe(list -> updateCache(Flux.fromIterable(list)), this::handleRefreshError);
			}
		}
		catch (Throwable e) {
			handleRefreshError(e);
		}
	}
```

取齐以后整体覆盖缓存项，再发“结果”事件：

<!-- src: spring-cloud-gateway/spring-cloud-gateway-server-webflux/src/main/java/org/springframework/cloud/gateway/route/CachingRouteLocator.java:108-118 -->
```java
	private synchronized void updateCache(Flux<Route> routes) {
		routes.materialize()
			.collect(Collectors.toList())
			.subscribe(this::publishRefreshEvent, this::handleRefreshError);
	}

	private void publishRefreshEvent(List<Signal<Route>> signals) {
		cache.put(CACHE_KEY, signals);
		Objects.requireNonNull(applicationEventPublisher, "ApplicationEventPublisher is required");
		applicationEventPublisher.publishEvent(new RefreshRoutesResultEvent(this));
	}
```

全量重取失败时不动缓存，只记日志并发带异常的结果事件：

<!-- src: spring-cloud-gateway/spring-cloud-gateway-server-webflux/src/main/java/org/springframework/cloud/gateway/route/CachingRouteLocator.java:125-131 -->
```java
	private void handleRefreshError(Throwable throwable) {
		if (log.isErrorEnabled()) {
			log.error("Refresh routes error !!!", throwable);
		}
		Objects.requireNonNull(applicationEventPublisher, "ApplicationEventPublisher is required");
		applicationEventPublisher.publishEvent(new RefreshRoutesResultEvent(this, throwable));
	}
```

派生表挂在结果事件上，当场按缓存里现有的路由表整份重算再换（失败的结果事件也会触发，这时算的还是旧表）：

<!-- src: spring-cloud-gateway/spring-cloud-gateway-server-webflux/src/main/java/org/springframework/cloud/gateway/filter/cors/CorsGatewayFilterApplicationListener.java:85-106 -->
```java
	@Override
	public void onApplicationEvent(RefreshRoutesResultEvent event) {
		routeLocator.getRoutes().collectList().subscribe(routes -> {
			// pre-populate with pre-existing global cors configurations to combine with.
			Map<String, CorsConfiguration> corsConfigurations = new LinkedHashMap<>();

			routes.forEach(route -> {
				Optional<CorsConfiguration> corsConfiguration = getCorsConfiguration(route);
				corsConfiguration.ifPresent(configuration -> {
					String pathPredicate = getPathPredicate(route);
					corsConfigurations.put(pathPredicate, configuration);
				});
			});

			globalCorsProperties.getCorsConfigurations().forEach((path, config) -> {
				if (!corsConfigurations.containsKey(path)) {
					corsConfigurations.put(path, config);
				}
			});
			routePredicateHandlerMapping.setCorsConfigurations(corsConfigurations);
		});
	}
```

- 来源变了要有人发刷新事件。框架在上下文刷新、刷新作用域重置、实例注册、心跳值变化时会发；别的改动要自己发，没人发就一直用旧表。
- 自己写时取数出错要整次作废，重建要串行。
- 另一张按路由缓存过滤器链的表是整表清空、用到再算，且开关缺省关闭。

## 实现者写什么

改了来源的一方发刷新事件；想知道成败的订阅结果事件。自己写时要给“取全量”和“读版本戳”两个函数，加一份可指向的处理方名单。

## 写错了谁来拦

缓存本身不做启动检查；权重路由断言启用时（缺省启用），它的过滤器在第一次刷新事件上阻塞取一遍路由，让路由有错时启动失败。之后的重建失败看日志和结果事件。

## 照着写

### 规则

1. 读的人拿一张不可变的整表，派生结果（分组、索引）放在同一张里。一次请求开头取一次引用，前后几次查、跨方法跨线程都传这个引用，不再回去取。检查：请求处理中途换表，这个请求前后一致。
2. 新表在旁边建全、全部过关，才一次赋值换上。要查：非空；每行必填项；键不重复；数值在范围内；每行指向的处理方（服务名、渠道名）在已登记的名单里（引用校验：表里写的，代码里得有）；应有的键都在（反过来：给一份必须存在的键清单，来自代码里已登记的类型或配置，表里缺一个也不过，防运营误删整行；清单是空的按配置缺项，启动失败）。任何一个来源取失败或任何一条不过，整张不换、留旧表，不拿空的补、不挑好的行用。告警一次列全，写清哪个来源、第几行、哪一项。检查：一张表放三处错，告警里有三条，查到的仍是旧表；删掉一个应有键的行，整张不换。
3. 旧结果不能盖掉新结果。本页的做法是重建只在一个线程上串行、途中来的事件合并成再建一轮：后一轮在前一轮换完以后才开始取数，取到的不会更旧，不需要编号。前提是换表只走这一个线程（第一版也在它上面建），取数读主库、不读有延迟的副本。串行加合并是缺省。只有重建排不了队（各自异步去取）时才改用编号：发起时、读任何数据之前领号，换上时原子地比较、只认更大的号，见第二块骨架。检查：取数途中数据又变了并发来事件，最后的表是新数据；连发 100 个事件，最多多建一轮。
4. 多久生效按需求定。有事件（自己的后台保存）：事务提交后发事件，收到就重建，不看版本戳。没有事件源（有人直接改库）：定时读版本戳（版本号或内容摘要），变了才重建。有事件也开着定时，兜住丢掉的、只送到一台实例的事件。间隔 I 从配置来。设单次读库最长 T、来源 K 个、每次读都成功，定时这条路最晚约 I + 3×K×T（正在跑的那轮刚好漏掉，它剩下的至多 K×T，再等一个间隔，再读版本戳、读全表），按“要求几秒内”倒推 I；读失败一次就多等一轮。版本号要和改表在同一个事务里加一（触发器或发布入口），保证不了就用内容摘要。验不过的表，版本戳没变就不反复重读。检查：不发事件，直接改库，期限内换上；什么都没改时只读版本戳。
5. 启动时同步建第一版，建不出来、或超过启动时限还没建出来，就启动失败，由部署方重启再试。不带空表起来：空表会让请求悄悄走缺省或全部报错。检查：来源坏了、表里有错、来源挂住，服务都在时限内起不来。
6. 读不到分两种。按条件挑一条（金额档、地区）：没有命中用业务定好的缺省，缺省项启动时也要在名单里。按键分派到处理方（订单类型、动作名、原单记的渠道）：没有就明确报错，不走缺省、不换一家试。用表里的键查处理方，照这一条就够；钥匙来自外部请求（路径、消息头）时，再看 [请求里的一段当钥匙](../x1/S02-request-segment-key.md)。检查：没见过的地区走缺省渠道；没见过的键报错，任何处理方都没被调用。
7. 调用方能查到当前版本戳、换上时间、上次读到来源的时间和最近一次错误。取数挂住时不会有错误，只看得到“上次读到”不再前进。检查：连续失败或挂住时监控可见。

### 骨架

骨架分几块，哪些能省：

| 块（类名） | 管哪几条规则 | 能不能省 |
|---|---|---|
| `Route`、`RouteSource`、`Snapshot`、`Status` | 1、4、7 | 不能；字段换成自己的 |
| `RouteTable` | 1–5、7 | 不能；里面的下三行可按条件拿掉 |
| ├ 多来源（来源列表、版本戳列表、循环） | 2 | 只有一个来源时省：留单个 `source`、单个版本戳 |
| ├ `required` 应有键清单 | 2 | 某个键整行没了也有业务认可的缺省可走时省 |
| └ `changed`、`queued` | 3、4 | 没有事件源、只靠定时时省，`Payments.onRulesSaved` 一起删 |
| `Gateway`、`Payments` | 5、6 | 不能；换成自己的处理方和调用方 |
| └ 按金额分档（`minAmount`、排序分组、`channelFor`、缺省渠道） | 1、6 | 按键分派时省：快照放“键→处理方名”，查不到由 `gateway` 报错 |
| `NumberedSwap`（第二块） | 3 | 重建能排到一个线程上时整块省（缺省如此）；各自异步去取、排不了队时才要，用它换掉 `snapshot` 赋值和事件的排队合并（启动限时和定时仍要自己开线程） |

示意，已编译并跑过下面“骨架跑过哪些”列的路径（Java 21）。

<!-- skel -->
```java
import java.time.Duration;
import java.time.Instant;
import java.util.*;
import java.util.concurrent.*;
import java.util.concurrent.atomic.AtomicBoolean;
import java.util.function.Consumer;
import java.util.stream.Collectors;

record Route(String region, long minAmount, String channel) {}
interface RouteSource {                                  // 两个方法都带超时、读主库；失败要抛错
    String stamp();                                      // 版本号或内容摘要，内容变了它必须变
    List<Route> loadAll();                               // 一次读出的行彼此一致（同一事务）
}
record Snapshot(List<String> stamps, Map<String, List<Route>> byRegion, Instant builtAt) {}   // 规则 1：整张不可变
record Status(Snapshot live, Instant lastRead, Optional<String> lastError) {}

final class RouteTable implements AutoCloseable {
    private static final class BadTable extends RuntimeException { BadTable(String m) { super(m); } }
    private final List<RouteSource> sources;
    private final Set<String> channels;                  // 已登记的处理方名单
    private final Set<String> required;                  // 规则 2：应有的键（这里是地区）
    private final Consumer<String> alarm;
    private final ScheduledExecutorService worker = Executors.newSingleThreadScheduledExecutor(     // 规则 3
            Thread.ofPlatform().daemon().name("route-table").factory());   // 挂住的读取不拖住进程退出
    private final AtomicBoolean queued = new AtomicBoolean();
    private volatile Snapshot snapshot;
    private volatile Instant lastRead;
    private volatile String lastError;
    private List<String> rejected;                       // 只在 worker 上读写

    RouteTable(List<RouteSource> sources, Set<String> channels, Set<String> required, Duration every,
               Duration startLimit, Consumer<String> alarm) {
        this.sources = List.copyOf(sources);
        this.channels = Set.copyOf(channels);
        this.required = Set.copyOf(required);
        if (this.required.isEmpty()) throw new IllegalStateException("应有键清单是空的");
        this.alarm = alarm;
        this.snapshot = first(startLimit);               // 规则 5
        this.lastRead = Instant.now();
        worker.scheduleWithFixedDelay(() -> refresh(false),      // 规则 4：间隔由配置给
                every.toMillis(), every.toMillis(), TimeUnit.MILLISECONDS);
    }

    /** 规则 5：等第一版建完才返回；抛错或超时都让启动失败。 */
    private Snapshot first(Duration limit) {
        Future<Snapshot> built = worker.submit(() -> build(stamps()));
        try {
            return built.get(limit.toMillis(), TimeUnit.MILLISECONDS);
        } catch (ExecutionException | TimeoutException e) {
            worker.shutdownNow();
            Throwable why = e instanceof ExecutionException ? e.getCause() : e;
            throw new IllegalStateException("第一版路由表没建出来: " + why, why);
        } catch (InterruptedException e) {
            worker.shutdownNow();
            Thread.currentThread().interrupt();
            throw new IllegalStateException("启动被打断", e);
        }
    }

    private List<String> stamps() {
        List<String> out = new ArrayList<>();
        for (int i = 0; i < sources.size(); i++) {
            try { out.add(Objects.requireNonNull(sources.get(i).stamp())); }
            catch (RuntimeException e) { throw new IllegalStateException("来源" + i + " 读版本戳失败: " + e, e); }
        }
        return List.copyOf(out);
    }

    /** stamps 要在读行之前取：读行途中又改了，下一轮会发现版本戳不同，再建一次。 */
    private Snapshot build(List<String> stamps) {
        List<Route> all = new ArrayList<>();
        List<String> problems = new ArrayList<>();       // 规则 2：问题收齐再报
        Set<String> keys = new HashSet<>();
        for (int i = 0; i < sources.size(); i++) {
            int n = 0;
            List<Route> rows;
            try { rows = Objects.requireNonNull(sources.get(i).loadAll()); }   // 规则 2：抛错就整次不成
            catch (RuntimeException e) { throw new IllegalStateException("来源" + i + " 取数失败: " + e, e); }
            for (Route r : rows) {
                String at = "来源" + i + " 第" + (++n) + "行 ";
                if (r == null) { problems.add(at + "是空行"); continue; }
                if (r.region() == null || r.region().isBlank()) problems.add(at + "region 没填");
                if (r.minAmount() < 0) problems.add(at + "minAmount 小于 0: " + r.minAmount());
                if (r.channel() == null || !channels.contains(r.channel()))
                    problems.add(at + "channel 没登记: " + r.channel());
                if (!keys.add(r.region() + "\n" + r.minAmount()))
                    problems.add(at + "region+minAmount 重复: " + r.region() + "/" + r.minAmount());
                all.add(r);
            }
        }
        if (all.isEmpty()) problems.add("表是空的");
        Set<String> present = all.stream().map(Route::region).collect(Collectors.toSet());
        for (String k : required)                        // 规则 2：应有的键缺一个也不换
            if (!present.contains(k)) problems.add("缺了应有的键: " + k);
        if (!problems.isEmpty()) throw new BadTable(String.join("；", problems));   // 规则 2：整张不换
        all.sort(Comparator.comparingLong(Route::minAmount).reversed());
        Map<String, List<Route>> byRegion = all.stream()         // 规则 1：派生结果同在快照里
                .collect(Collectors.groupingBy(Route::region, Collectors.toUnmodifiableList()));
        return new Snapshot(stamps, Map.copyOf(byRegion), Instant.now());
    }

    /** 来源变了的事件，事务提交后调，任意线程。 */
    void changed() {
        if (!queued.compareAndSet(false, true)) return;         // 规则 3：合并
        try { worker.execute(() -> refresh(true)); }
        catch (RejectedExecutionException closed) { queued.set(false); }
    }

    private void refresh(boolean event) {                // 只在 worker 上跑：规则 3
        if (event) queued.set(false);                    // 规则 3：先清标记，途中的事件再排一轮
        List<String> stamps = null;
        try {
            stamps = stamps();
            lastRead = Instant.now();                    // 规则 7
            if (!event && stamps.equals(snapshot.stamps())) { rejected = null; lastError = null; return; }  // 规则 4
            if (!event && stamps.equals(rejected)) return;      // 规则 4：坏表没改过，不重读
            snapshot = build(stamps);                    // 规则 2：一次赋值换上
            rejected = null;
            lastError = null;
        } catch (RuntimeException | Error ex) {          // 漏出去定时任务就停了
            if (ex instanceof BadTable) rejected = stamps;
            lastError = ex.getClass().getSimpleName() + ": " + ex.getMessage();   // 规则 7
            try { alarm.accept("路由表沿用旧版 " + snapshot.stamps() + "；" + lastError); }   // 规则 2
            catch (RuntimeException | Error broken) { System.err.println("告警发不出去 " + lastError); }
        }
    }

    Snapshot current() { return snapshot; }
    Status status() { return new Status(snapshot, lastRead, Optional.ofNullable(lastError)); }   // 规则 7
    @Override public void close() { worker.shutdownNow(); }
}

interface Gateway { String pay(String orderId, long amount); String refund(String orderId, long amount); }

/** 装配和调用方。 */
final class Payments implements AutoCloseable {
    private static final String DEFAULT_CHANNEL = "bank";
    private final Map<String, Gateway> gateways;
    private final RouteTable table;

    Payments(Map<String, Gateway> gateways, RouteSource database, RouteSource partnerRules,
             Set<String> requiredRegions, Duration refreshEvery, Duration startLimit, Consumer<String> alarm) {
        this.gateways = Map.copyOf(gateways);
        if (!this.gateways.containsKey(DEFAULT_CHANNEL))        // 规则 6：缺省项启动时就查
            throw new IllegalStateException("缺省渠道没登记");
        this.table = new RouteTable(List.of(database, partnerRules), this.gateways.keySet(),
                requiredRegions, refreshEvery, startLimit, alarm);
    }

    String pay(String orderId, String region, long amount) {
        Snapshot s = table.current();                           // 规则 1：只取一次，往下传 s
        return gateway(channelFor(s, region, amount)).pay(orderId, amount);
    }

    private String channelFor(Snapshot s, String region, long amount) {   // 规则 6：按条件挑，没有用缺省
        return s.byRegion().getOrDefault(Objects.requireNonNull(region), List.of()).stream()
                .filter(r -> amount >= r.minAmount())
                .map(Route::channel).findFirst().orElse(DEFAULT_CHANNEL);
    }

    String refund(String orderId, String paidChannel, long amount) {
        return gateway(paidChannel).refund(orderId, amount);
    }

    private Gateway gateway(String key) {                       // 规则 6：按键分派，没有就报错
        Gateway g = key == null ? null : gateways.get(key);
        if (g == null) throw new IllegalArgumentException("没有这个渠道的处理方：" + key);
        return g;
    }

    void onRulesSaved() { table.changed(); }                    // 规则 4：保存规则的事务提交后调
    Status routeStatus() { return table.status(); }
    @Override public void close() { table.close(); }
}
```

重建没法排到一个线程上时（各自异步去取），用下面的编号换上代替「单线程排队加 `queued` 合并」（启动限时和定时仍要自己开线程）。它不合并事件，100 个事件就建 100 次；最新那次失败时，先发起的旧一次仍可能换上，要靠下一个事件或定时补。

<!-- skel -->
```java
import java.util.concurrent.atomic.*;
import java.util.function.Supplier;

/** 快照 T 不可变；build 自己取数、校验，不过就抛错（旧表不动，异常交给调用方告警）。 */
final class NumberedSwap<T> {
    private record Versioned<T>(long seq, T value) {}
    private final AtomicLong seq = new AtomicLong();
    private final AtomicReference<Versioned<T>> live;

    NumberedSwap(T first) { live = new AtomicReference<>(new Versioned<>(0, first)); }

    /** 任意线程。返回 false：建完时已经有更晚发起的换上了，这份丢掉。 */
    boolean rebuild(Supplier<T> build) {
        long n = seq.incrementAndGet();                       // 规则 3：读任何数据之前领号
        Versioned<T> mine = new Versioned<>(n, build.get());
        return live.updateAndGet(old -> n > old.seq() ? mine : old) == mine;   // 规则 3：只认更大的号
    }

    T current() { return live.get().value(); }
}
```

### 骨架跑过哪些

从页面抽出骨架原样编译，配内存版来源运行（Java 21），测试代码没有进仓库：启动时来源抛错、空表、坏行都起不来；来源挂住时到启动时限起不来；缺省渠道没登记起不来；按条件命中和走缺省、按键分派和查不到报错；发事件换上新表；不发事件只改数据和版本戳，定时换上；版本戳没变不读全表；坏表（必填、重复键、引用不存在各一处，分别跑和一起跑）整张不换、告警列全、版本戳不变不重读、改好后换上；来源抛错沿用旧表、恢复后换上；定时这条路按最坏时序计时（一个、两个来源）；取数挂住时旧表照读、“上次读到”不前进、超时抛错后恢复；取数途中数据又变并连发 100 个事件，只多建一轮且最后是新表；告警本身抛错后定时仍在跑；`close()` 后发事件不抛错；编号换上里先发起后建完的被丢掉。加应有键清单后重跑了：启动时缺键起不来；运行中删掉应有键的行整张不换、版本戳不变不重读、改好后定时换上；条件命中、缺省、查不到键报错、编号换上一次。应有键清单为空启动失败。按上表分别拿掉多来源、`required`、`changed`、金额分档的四个版本，各编译并跑了主路径（启动、命中、查不到、改后换上、删掉一个键）。**没接过真实数据库，没测多实例。**

### 边界情况

- 空输入或 null：空表、空行、没填的项整张拒绝（业务上允许空表的要改掉这一条）。`region` 为 null 直接抛错；退款的渠道为 null 按查不到报错。
- 重复或重入：重复事件合并；重复的键整张拒绝。
- 并发：读无锁；重建在单线程上排队。多实例各换各的，一个期限内可能两版并存。
- 失败或超时：保留旧表，下一个事件或下一轮定时再试。`stamp`、`loadAll` 要自带超时，运行中卡住会挡住以后的重建（启动时另有总时限兜底）。告警回调也跑在重建线程上，要很快返回。支付本身超时算结果不明，不在这里换渠道重发（骨架没有处理查单）。
- 数量或时间上限：表整个放内存；大到放不下不适合本页。
- 长时间运行：停机调 `close`。来源一直读不到会每轮告警，告警端去重；连续失败多久算事故由监控定。处理方名单在运行中会变的，变了也调 `changed`（本页处理方名单和应有键清单启动时定死）。

### 和规格卡不一样的地方

- 规格卡要求回调只作废、下次用时填。这里当场重建，读的人继续用旧表。读路径不能等重建、允许短时旧值时听本页；否则听规格卡。
- 规格卡要按依赖登记。这里只有一张表、一个持有者，事件直接触发。持有者多了听规格卡。
- 框架支持只重取一部分。本页总是整份重建，取错了整次作废。听本页。
