# 几个来源各交一批，按优先级拼成一份（CompositeEnvironmentRepository）

[← 返回](README.md) · [规格卡](../../../shapes/S50-layered-settings.md) · 实例 [`Z06-03`](cases/Z06-03.md)，部分；[`Z12-04`](../x12/cases/Z12-04.md)，贴合；[`Z03-02`](cases/Z03-02.md)，部分；[`Z19-10`](cases/Z19-10.md)，部分

属于 S50 分层取值：层是几个来源，同名的条目按来源优先级盖掉。这一页原来记在 X12 钩子与拦截下（来源是登记进来的回调），和那边几个变体的区别：S20 不看返回值。S22 收的是放行或拒绝。S41 是一层包一层。S43 改的是同一个备好的对象，这里各来源互相看不到对方交了什么，框架拿到后才拼。路由来源汇总（`Z12-04`）是把各家的路由拼在一起，没有同名盖掉这一步，仍记在 X12 下。

## 什么时候照它写

同一张表的数据来自好几个地方，有先后之分，重了要定听谁的，某个地方挂了要定整体失败还是跳过。
例子：结算费率表来自运营手工配置、合同系统、随程序发布的缺省文件三处，合同系统连不上时程序也要能起来。
别什么时候用：几家各出不同字段、重名算错（用 [各出一份合并](../../spring/x12/NEW-collect-contributions.md)）；后一个要看着前一个的结果改（用 [接力改写](../../spring/x12/NEW-relay-rewrite.md)）。

## 框架固定的流程

配置服务器的组合仓库（`Z06-03`）构造时把来源按 `Ordered` 排好：

<!-- src: spring-cloud-config/spring-cloud-config-server/src/main/java/org/springframework/cloud/config/server/environment/CompositeEnvironmentRepository.java:69-75 -->
```java
		// Sort the environment repositories by the priority
		Collections.sort(environmentRepositories, OrderComparator.INSTANCE);
		this.environmentRepositories = observationRegistry.isNoop() ? environmentRepositories
				: environmentRepositories.stream()
					.map(e -> ObservationEnvironmentRepositoryWrapper.wrap(observationRegistry, e, convention))
					.collect(Collectors.toList());
		this.failOnError = failOnError;
```

有多家时，取配置挨个问，结果往后追加，靠前的优先（只有一家时直接转交，不看下面的开关）。某一家抛异常时看一个开关（缺省整体失败）：开着就抛出去，关了就记一条 info、跳过这家：

<!-- src: spring-cloud-config/spring-cloud-config-server/src/main/java/org/springframework/cloud/config/server/environment/CompositeEnvironmentRepository.java:104-116 -->
```java
			for (EnvironmentRepository repo : environmentRepositories) {
				try {
					env.addAll(repo.findOne(application, profile, label, includeOrigin).getPropertySources());
				}
				catch (Exception e) {
					if (failOnError) {
						throw e;
					}
					else {
						log.info("Error adding environment for " + repo);
					}
				}
			}
```

网关的路由来源（`Z12-04`）同样把各家的定义汇成一串（`flatMapSequential` 按清单顺序接各家），不按键去重，没写 id 的补一个随机 id。建成路由缓存时再按每条路由的次序号排一遍，匹配先后看这个号：

<!-- src: spring-cloud-gateway/spring-cloud-gateway-server-webflux/src/main/java/org/springframework/cloud/gateway/route/CompositeRouteDefinitionLocator.java:50-65 -->
```java
	@Override
	public Flux<RouteDefinition> getRouteDefinitions() {
		return this.delegates.flatMapSequential(RouteDefinitionLocator::getRouteDefinitions)
			.flatMap(routeDefinition -> {
				if (routeDefinition.getId() == null) {
					return randomId().map(id -> {
						routeDefinition.setId(id);
						if (log.isDebugEnabled()) {
							log.debug("Id set on route definition: " + routeDefinition);
						}
						return routeDefinition;
					});
				}
				return Mono.just(routeDefinition);
			});
	}
```

单条定义构建不出来时，缺省让错误往外冒，关掉开关才丢掉这条继续：

<!-- src: spring-cloud-gateway/spring-cloud-gateway-server-webflux/src/main/java/org/springframework/cloud/gateway/route/RouteDefinitionRouteLocator.java:113-121 -->
```java
		if (!gatewayProperties.isFailOnRouteDefinitionError()) {
			// instead of letting error bubble up, continue
			routes = routes.onErrorContinue((error, obj) -> {
				if (logger.isWarnEnabled()) {
					logger.warn("RouteDefinition id " + ((RouteDefinition) obj).getId()
							+ " will be ignored. Definition has invalid configs, " + error.getMessage());
				}
			});
		}
```

拼好的结果缓存起来用。整张表重新装载失败时只记错误日志、发一个带异常的事件，这条路上不更新缓存：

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

## 实现者写什么

实现「给我你那一批」的接口，登记成 bean，再声明先后：配置服务器的来源实现 `Ordered` 接口，启动期的远程属性源标 `@Order` 一类次序声明。来源看不到别家。配置服务器的 Kubernetes 后端（`Z19-10`）和启动期的远程属性源（`Z03-02`）也是这个形状；前者的供给者之间没有声明次序，后者取回后按几个覆盖开关决定插在本地配置的前面还是后面。

## 写错了谁来拦

几乎只靠约定。

- 两个来源次序相同、同一个键两边都给了：没人查，先到的那份生效。
- 路由号撞车：拼接时不查。
- 跳过了一家：拿到的结果和正常结果长得一样，只能从日志看出来。
- 汇总结果为空：配置服务器缺省照常返回空结果（见 `Z06-03` 卡片）。

## 照着写

### 规则

1. 每个来源只交自己那一批，拿不到别家的；每一项自带出处（文件名加行号、对方的版本号、后台是谁什么时候改的）。检查：没有出处的项构造不出来。
2. 优先级是每个来源声明的数字，装配时查重。检查：两个来源同号或重名，启动失败。
3. 每个来源对「启动时」和「刷新时」分别声明失败怎么办，三档见下表。检查：缺省文件不在、解析出错、内容为空，三种都起不来，运行中出现则旧值不丢。前两种靠 `load()` 抛异常（不许吞掉后交空批或半批）；空批算不算失败由来源的 `mayBeEmpty` 声明（规则 5）。合同系统断掉后刷新，值还是上次的，结果里标着「已旧」和上次成功的时间。
4. 每次取数有时限，由调用方强制，不指望来源自己返回；到点和报错一样按那一档处置；上一次取数还没返回时不再开新的。检查：来源一直不返回，`refresh` 仍在时限附近结束。
5. 返回 null、批内重键、不认识的键、缺键缺出处、数值越界，还有不该空的来源交了空批，都算这个来源这一轮失败，不补随机键、不部分采用。检查：合同系统忽然返回空清单，旧值不丢。
6. 跨来源同键时优先级高的生效；结果的每一项都带来源和出处，并列出被它盖掉的各家；被跳过的来源不会出现在里面，所以查询时连各来源状态一起给。检查：问任意一项「谁定的」，一次查表答得出，也看得出谁这轮没给、谁给的是旧批。
7. 整份换新：全部合并好、验过（必需的键都在、不是空表）才一次换上，验不过留旧表并告警；`refresh` 串行，取数也在锁里，所以后拿到锁的后取、后换，旧数据盖不掉新数据。检查：刷新中途读到的全是旧表。
8. 降级要有人知道：跳过、沿用旧批、某一项因来源没给上而换了人定，都要告警，来源状态写进结果；从没装载成功过就拒绝服务。检查：断掉合同系统，告警里有来源名、原因、旧了多久。

三档的意思和选法：

| 档 | 失败时 | 启动时能选吗 | 适合 |
|---|---|---|---|
| 必需 | 这一轮整次不换；启动时就是起不来 | 能 | 没有它算出来就是错的：启动时的缺省文件 |
| 可跳过 | 当它这轮没给，低优先级的顶上 | 能 | 没了也对：可有可无的补充项 |
| 沿用上次 | 用它上次进了表的那批，记下已旧多久；超过上限后，二选一：继续用并告警，或改按可跳过 | 不能（启动时没有「上次」） | 远处的系统：合同系统、运营后台 |

- 两个时刻分开选。缺省文件常见的是「启动必需、刷新沿用上次」：运行中文件被改坏，不该连别家的新值一起挡住。刷新选「必需」则会挡住。
- 刷新选「沿用上次」的来源，启动时另选必需或可跳过。选了可跳过、又从没成功过：按没给处理，每次刷新都告警，直到第一次成功。
- **启动时选「可跳过」的后果**：内存里的「上次」重启就没了。重启时运营后台正好不可用，还在生效的临时调整会悄悄失效，按低优先级的值算钱，只剩告警。退回的值可以接受（差额能事后补）、告警有人当场处理时，才选可跳过。调整是用来改正错费率、算错补不回来时，选「必需」，代价是后台挂着程序就起不来；不想一挂就退出，可在「必需」之上让启动等一等：第一次 `refresh()` 抛错后隔一会儿再调，成功前不接业务（等待循环骨架没写，`Assembly.start` 是直接抛出）。也可以把成功的批次落盘（骨架没写）。
- 超过上限怎么办，看旧值错了的后果：合同费率通常继续用（退回缺省更错）；运营的临时调整通常改按可跳过（撤销了的调整不该一直生效）。

### 骨架

示意，已编译（Java 21）。跑过：来源的合并和盖掉记录；启动时必需来源失败、可跳过来源超时；刷新时超时、挂住不返回、报错、空批；超过旧值上限的两种处置；校验不过留旧表；连续两个并发 `refresh` 的先后；启动和刷新各档逐格、从没成功过的来源、过了时限才返回的结果、连着刷新两万次、配置缺项；缺省文件（真文件）不在、解析出错、为空；启动必需来源失败后再调 `refresh()` 直到成功；下表六种省法各单独改过，编译并跑了主路径和超时。没跑过：定时调度本身和长时间运行。

骨架分几块，哪些能省：

| 块（类名） | 管哪几条规则 | 能不能省 |
|---|---|---|
| `Rate`、`merge` | 1、6 | 不能 |
| `Spec`、两个分档枚举、构造器检查、`rebuild` 里按时刻选档 | 2、3 | 不能 |
| `check`、`refresh` 串行、验过再换 | 5、7 | 不能 |
| 降级和换人告警、`table()` 拒绝 | 8 | 不能 |
| 旧值上限（`tooOld` 那几行） | 3 的三档 | 沿用的旧值多旧都照用时省 |
| 同时开取（开线程的循环挪进取结果的循环开头） | 4 | 各时限加起来的等待可以接受时省 |
| 迟到结果不收（任务里比 `deadline` 那行） | 4 | 过了时限才到的数据照收也没事时省 |
| 挂住线程的登记（`running`） | 4 | 来源不会挂住时省，如都是本机磁盘文件（网络盘会挂） |
| 整套时限（改成直接 `s.source().load()`，四个 `catch` 并成一个 `catch (Exception e)`） | 4 | 来源都是本机磁盘文件时省，上面三行一起去掉，规则 4 不适用 |
| 定时器（`Assembly.start` 只留第一次 `refresh()`） | 7 | 来源只在有人改时才变、改完会调 `refresh()` 时省。省掉后失败的来源不会自动再取，旧值上限也只在下次调用时判断 |

<!-- skel -->
```java
import java.time.*;
import java.util.*;
import java.util.concurrent.*;
import java.util.function.Predicate;

record Rate(String merchantId, int basisPoints, String ref) {
    Rate {
        // 规则 1、5：缺键、缺出处、越界，当场抛
        if (merchantId == null || merchantId.isBlank() || ref == null || ref.isBlank())
            throw new IllegalArgumentException("缺商户号或出处");
        if (basisPoints < 0 || basisPoints > 10_000) throw new IllegalArgumentException("费率越界 " + ref);
    }
}

// 规则 1：只交自己的一批
interface RateSource { List<Rate> load() throws Exception; }
interface Alerts { void warn(String message); }   // 自己不抛异常：抛了定时刷新会停

enum OnStart { REQUIRED, SKIP }
enum OnRefresh { REQUIRED, SKIP, KEEP_LAST }

// priority 小的优先；maxStale、dropWhenStale 只对 KEEP_LAST 有用
record Spec(String name, int priority, RateSource source, Duration timeout, boolean mayBeEmpty,
            OnStart onStart, OnRefresh onRefresh, Duration maxStale, boolean dropWhenStale) {}

enum Status { FRESH, STALE, ABSENT }
record SourceState(Status status, Instant lastSuccess, String error) {}   // lastSuccess 为 null：从没成功过
record Shadowed(String source, int basisPoints, String ref) {}
record Decided(int basisPoints, String source, String ref, List<Shadowed> shadowed) {}
// 规则 6：谁定的、盖掉了谁、各来源状态，从同一张表里一次查出
record RateTable(Map<String, Decided> rates, Map<String, SourceState> sources, Instant builtAt) {}
record Batch(Map<String, Rate> rates, Instant at) {}

final class RateRegistry {
    private final List<Spec> specs;
    private final Set<String> mustHave;
    private final Predicate<String> knownKey;
    private final Alerts alerts;
    private final Clock clock;
    private final Map<String, Batch> lastGood = new HashMap<>();   // 只在 refresh 里读写
    private final Map<String, Thread> running = new HashMap<>();   // 同上
    private volatile RateTable current;

    RateRegistry(List<Spec> list, Set<String> mustHave, Predicate<String> knownKey, Alerts alerts, Clock clock) {
        specs = list.stream().sorted(Comparator.comparingInt(Spec::priority)).toList();
        this.mustHave = Set.copyOf(mustHave);
        this.knownKey = knownKey;
        this.alerts = alerts;
        this.clock = clock;
        // 规则 2、3、4：同号、重名、没给时限或档、沿用上次却没给正的上限，启动失败
        if (specs.isEmpty()
                || specs.stream().map(Spec::priority).distinct().count() != specs.size()
                || specs.stream().map(Spec::name).distinct().count() != specs.size()
                || specs.stream().anyMatch(s -> !s.timeout().isPositive()
                        || s.onStart() == null || s.onRefresh() == null
                        || (s.onRefresh() == OnRefresh.KEEP_LAST
                                && (s.maxStale() == null || !s.maxStale().isPositive()))))
            throw new IllegalStateException("来源配置不对");
    }

    // 规则 7：串行；后拿到锁的后取后换
    synchronized void refresh() {
        boolean starting = current == null;
        Map<String, FutureTask<List<Rate>>> calls = new HashMap<>();
        try {
            rebuild(starting, calls);
        } finally {
            calls.values().forEach(call -> call.cancel(true));   // 中途抛错也不留着没取消的
        }
    }

    private void rebuild(boolean starting, Map<String, FutureTask<List<Rate>>> calls) {
        Map<String, Long> deadlines = new HashMap<>();
        for (Spec s : specs) {
            Thread previous = running.get(s.name());
            if (previous != null && previous.isAlive()) continue;   // 规则 4：上次还挂着，不再开
            long deadline = System.nanoTime() + s.timeout().toNanos();
            FutureTask<List<Rate>> call = new FutureTask<>(() -> {
                List<Rate> got = s.source().load();
                if (System.nanoTime() - deadline > 0) throw new TimeoutException("返回时已超时");   // 规则 4
                return got;
            });
            calls.put(s.name(), call);
            deadlines.put(s.name(), deadline);
            running.put(s.name(), Thread.ofVirtual().start(call));
        }
        Instant now = clock.instant();
        Map<String, Batch> fresh = new HashMap<>(), use = new HashMap<>();
        Map<String, SourceState> states = new LinkedHashMap<>();
        for (Spec s : specs) {
            FutureTask<List<Rate>> call = calls.get(s.name());
            String error;
            try {
                if (call == null) throw new IllegalStateException("上一次取数还没返回");
                // 规则 4：时限由这里强制
                List<Rate> got = call.get(deadlines.get(s.name()) - System.nanoTime(), TimeUnit.NANOSECONDS);
                running.remove(s.name());   // 已经返回；线程可能还没退完，不能算「挂着」
                Batch batch = new Batch(check(s, got), now);
                fresh.put(s.name(), batch);
                use.put(s.name(), batch);
                states.put(s.name(), new SourceState(Status.FRESH, now, null));
                continue;
            } catch (InterruptedException e) {
                Thread.currentThread().interrupt();
                throw new IllegalStateException("刷新被打断", e);
            } catch (TimeoutException e) {
                error = "超时 " + s.timeout();
            } catch (ExecutionException e) {
                running.remove(s.name());
                error = "报错 " + e.getCause();
            } catch (RuntimeException e) {
                error = e.toString();
            }
            if (call != null) call.cancel(true);   // 迟到的结果不要
            // 规则 3：按时刻选档
            if (starting ? s.onStart() == OnStart.REQUIRED : s.onRefresh() == OnRefresh.REQUIRED)
                throw new IllegalStateException("必需来源 " + s.name() + " 失败：" + error);
            Batch last = lastGood.get(s.name());
            Status status = Status.ABSENT;
            String note = last == null ? "还从没成功过，当它没给" : "跳过";
            if (last != null && s.onRefresh() == OnRefresh.KEEP_LAST) {
                Duration age = Duration.between(last.at(), now);
                boolean tooOld = age.compareTo(s.maxStale()) > 0;
                if (tooOld && s.dropWhenStale()) {
                    note = "旧值超过上限，不再用，已旧 " + age;
                } else {
                    use.put(s.name(), last);
                    status = Status.STALE;
                    note = (tooOld ? "旧值超过上限仍在用，已旧 " : "沿用上次，已旧 ") + age;
                }
            }
            states.put(s.name(), new SourceState(status, last == null ? null : last.at(), error));
            // 规则 8：每一轮降级都告警
            alerts.warn(s.name() + " " + note + "：" + error);
        }
        Map<String, Decided> merged = merge(use);
        // 规则 7：验过才换
        if (merged.isEmpty() || !merged.keySet().containsAll(mustHave))
            throw new IllegalStateException("新表为空或缺必需的键");
        // 规则 8：因为来源没给上而换了人定的项，逐个说出来
        if (!starting) current.rates().forEach((id, was) -> {
            Decided is = merged.get(id);
            if (states.get(was.source()).status() != Status.FRESH
                    && (is == null || !is.source().equals(was.source())))
                alerts.warn(id + " 原由 " + was.source() + " 定为 " + was.basisPoints()
                        + (is == null ? "，现在没有值" : "，现在由 " + is.source() + " 定为 " + is.basisPoints()));
        });
        lastGood.putAll(fresh);   // 进了表的批次才算「上次」
        current = new RateTable(Map.copyOf(merged), Map.copyOf(states), now);
    }

    // 规则 5：任何一项不对，整批不要
    private Map<String, Rate> check(Spec s, List<Rate> list) {
        if (list == null || (list.isEmpty() && !s.mayBeEmpty())) throw new IllegalStateException("返回了 null 或空批");
        Map<String, Rate> batch = new LinkedHashMap<>();
        for (Rate rate : list) {
            if (!knownKey.test(rate.merchantId())) throw new IllegalStateException("不认识的键 " + rate.ref());
            if (batch.put(rate.merchantId(), rate) != null)
                throw new IllegalStateException("批内重键 " + rate.ref());
        }
        return batch;
    }

    // 规则 6：按优先级从高到低走，先到的生效，后到的记成被盖掉
    private Map<String, Decided> merge(Map<String, Batch> use) {
        Map<String, Decided> merged = new LinkedHashMap<>();
        for (Spec s : specs) {
            if (!use.containsKey(s.name())) continue;
            for (Rate r : use.get(s.name()).rates().values()) {
                Decided win = merged.get(r.merchantId());
                if (win == null) merged.put(r.merchantId(),
                        new Decided(r.basisPoints(), s.name(), r.ref(), new ArrayList<>()));
                else win.shadowed().add(new Shadowed(s.name(), r.basisPoints(), r.ref()));
            }
        }
        merged.replaceAll((id, d) -> new Decided(d.basisPoints(), d.source(), d.ref(), List.copyOf(d.shadowed())));
        return merged;
    }

    RateTable table() {
        RateTable table = current;
        // 规则 8：没装载过就拒绝
        if (table == null) throw new IllegalStateException("费率表还没装载");
        return table;
    }
}

final class Assembly {
    // 规则 2、3：次序和两个时刻的档只在这里定
    static RateRegistry registry(RateSource ops, RateSource contract, RateSource file,
                                 Set<String> merchants, Alerts alerts) {
        return new RateRegistry(List.of(
                new Spec("ops", 1, ops, Duration.ofSeconds(2), true,
                        OnStart.SKIP, OnRefresh.KEEP_LAST, Duration.ofMinutes(10), true),
                new Spec("contract", 2, contract, Duration.ofSeconds(3), false,
                        OnStart.SKIP, OnRefresh.KEEP_LAST, Duration.ofHours(1), false),
                new Spec("file", 3, file, Duration.ofSeconds(1), false,
                        OnStart.REQUIRED, OnRefresh.KEEP_LAST, Duration.ofDays(1), false)),
                merchants, merchants::contains, alerts, Clock.systemUTC());
    }

    // 启动时调一次；运营改完也可以直接调 registry.refresh()
    static ScheduledExecutorService start(RateRegistry registry, Duration every, Alerts alerts) {
        registry.refresh();   // 规则 3：这里抛错，进程就别起来
        ScheduledExecutorService timer = Executors.newSingleThreadScheduledExecutor();
        timer.scheduleWithFixedDelay(() -> {
            // 规则 7：换不成就留旧表、告警；异常漏出去定时任务会停
            try { registry.refresh(); }
            catch (Throwable e) { alerts.warn("刷新失败，旧表继续用：" + e); }
        }, every.toMillis(), every.toMillis(), TimeUnit.MILLISECONDS);
        return timer;
    }
}

final class SettlementService {
    private final RateRegistry registry;

    SettlementService(RateRegistry registry) { this.registry = registry; }

    long fee(String merchantId, long cents) {
        // 规则 7：一次结算只取一次表
        Decided rate = registry.table().rates().get(merchantId);
        if (rate == null) throw new IllegalStateException("没有费率：" + merchantId);
        return Math.multiplyExact(cents, rate.basisPoints()) / 10_000;
    }
}
```

### 边界情况

- 空输入、重复、并发：来源清单为空启动失败；整张表为空不换；运营没有任何调整是正常的空批；重复 `refresh` 结果一样。读方拿整张不可变表，换表是一次引用赋值。
- 失败或超时：按档处置。超时后发中断，来源不理中断的话那个线程还在，每个来源最多挂一个；它一直不返回，这个来源就一直取不到。各来源同时开取，一轮大约等最长的那个时限。网络客户端自己的超时照样要设。
- 数量上限：骨架没有处理，来源可能返回超大批量时业务里要设上限。
- 长时间运行：超过旧值上限只在刷新时判断（年龄大于上限才算，按本机时钟，时钟回拨会推迟）。改按可跳过时，如果某个必需的键只有它给，整张表验不过，旧表连同这个过期值继续用，只靠告警。整次刷新一直失败时，表和来源状态停在上一次，业务要对 `builtAt` 太旧告警。告警每轮都发，去重、升级交给告警系统。
- 费率项清单运行中会增减时，`mustHave` 和 `knownKey` 要改成从清单来源读（骨架没有处理）。

### 和规格卡不一样的地方

- 规格卡 R15 说刷新时取不到一律保留现在这份。本页规则 3 还让刷新选跳过，沿用的旧值超过上限也可以丢掉。刷新一失败就跳过这一档**听规格卡**（骨架三个来源都没选它，是另一种做法）。超上限丢掉**照本页**，只用在退回低优先级的值可以接受的来源上（骨架的运营来源）：临时调整可能已经撤销，来源断着时看不出来。
- 规格卡硬规则 8 说沿用上次而手里没有上次的，按必需办。本页启动时另选一档，骨架里运营和合同两个来源选了可跳过。费率算钱，**听规格卡**。
- 规格卡的允许写的层、成套的项、跨项校验（R11、R12、R7）本页没做，一个键只有一个费率。一个键带几项时**听规格卡**。
- 框架的配置服务器同键取排在前面的、跳过记一条 info、一个开关管所有来源；网关给缺 id 的条目补随机 id。这里**听规格卡**硬规则 7、8：不编值，每个来源各声明档位，跳过要告警。

几处来源合并，只读本页就够。[几层设置叠起来](S50-layered-override.md) 管的是另一件事：同一张设置表里分全局、按组、单项几层，它不处理来源挂掉。
