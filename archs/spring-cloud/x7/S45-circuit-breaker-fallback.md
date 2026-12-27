# 下游连着出错就先不调，直接给备用结果（CircuitBreaker）

[← 返回](README.md) · [规格卡](../../../shapes/S45-circuit-breaker.md) · 实例 [`Z16-07`](cases/Z16-07.md)，部分 · [直接看「照着写」](#照着写)

属于 S45 熔断与回退：记住最近的失败，一段时间内干脆不调原目标，给一个备用结果。和旁边几个变体的区别：S12 是逐级换手段，每次请求都从头走；S13 靠版本凭据发现冲突，这里没有。

## 什么时候照它写

下游慢或者挂了的时候，继续调只会把自己的线程拖住，而业务又能接受一个备用结果。业务例子：下单页向运费服务要实时报价，运费服务连着超时，就先不调了，显示默认运费并标上「估算」，隔一阵放几个请求试试它好了没有。
什么时候别用：备用结果等于替下游说「办成了、通过了」，错了追不回（扣款、发货、审批通过），改为明确报「暂不可用」；错了还能补救的放行（库存先当有货），可以用，但要守规则 6。只是偶尔抖一下、重做就好，改用 [瞬时故障退避重试](../../spring/x7/S44-retry-with-backoff.md)。
本页讲熔断加回退怎么用；只想看状态机本身，看 [下游连续出错就暂停，过会儿试一笔](../x8/P02-timed-breaker.md)。两页都是关、开、半开，每个下游一份，记账一样（业务拒绝既不算成也不算败）；要接备用结果、要调用方掐时间的，照本页。

## 框架固定的流程

网关过滤器按 id 向工厂要一个熔断器，把下游调用放进去跑；配置里列出的状态码也当失败抛出。

<!-- src: spring-cloud-gateway/spring-cloud-gateway-server-webmvc/src/main/java/org/springframework/cloud/gateway/server/mvc/filter/CircuitBreakerFilterFunctions.java:85-101 -->
```java
CircuitBreaker circuitBreaker = circuitBreakerFactory.create(config.getId());
return circuitBreaker.run(() -> {
	try {
		ServerResponse serverResponse = next.handle(request);
		// on configured status code, throw exception
		if (failureStatuses.contains(serverResponse.statusCode())) {
			throw new CircuitBreakerStatusCodeException(serverResponse.statusCode());
		}
		return serverResponse;
	}
	catch (RuntimeException e) {
		throw e;
	}
	catch (Exception e) {
		throw new RuntimeException(e);
	}
}, throwable -> {
```

失败后走第二个函数。没配回退路径时按异常类别结束：超时 504，熔断打开 503，打开了「出错也放过」的回 200 空响应，其余 500。所以下游原来的状态码不会原样传回去。

<!-- src: spring-cloud-gateway/spring-cloud-gateway-server-webmvc/src/main/java/org/springframework/cloud/gateway/server/mvc/filter/CircuitBreakerFilterFunctions.java:103-121 -->
```java
if (!StringUtils.hasText(config.getFallbackPath())) {
	// if timeout exception, GATEWAY_TIMEOUT
	if (throwable instanceof TimeoutException) {
		throw new ResponseStatusException(HttpStatus.GATEWAY_TIMEOUT, throwable.getMessage(),
				throwable);
	}
	// if circuit breaker is open (CallNotPermittedException), raise
	// SERVICE_UNAVAILABLE
	if (throwable instanceof CallNotPermittedException) {
		throw new ResponseStatusException(HttpStatus.SERVICE_UNAVAILABLE, throwable.getMessage(),
				throwable);
	}
	// if resume without error, return ok response
	if (config.isResumeWithoutError()) {
		return ServerResponse.ok().build();
	}
	throw new ResponseStatusException(HttpStatus.INTERNAL_SERVER_ERROR,
			throwable != null ? throwable.getMessage() : null, throwable);
}
```

熔断器本体用 Resilience4j 实现时，执行中抛出的任何 `Throwable` 都交给回退函数：

<!-- src: spring-cloud-circuitbreaker/spring-cloud-circuitbreaker-resilience4j/src/main/java/org/springframework/cloud/circuitbreaker/resilience4j/Resilience4JCircuitBreaker.java:143-150 -->
```java
private static <T> T getAndApplyFallback(Supplier<T> supplier, Function<@Nullable Throwable, T> fallback) {
	try {
		return supplier.get();
	}
	catch (Throwable t) {
		return fallback.apply(t);
	}
}
```

状态按 id 存在注册表里，同一个 id 的所有请求共用一份：

<!-- src: spring-cloud-circuitbreaker/spring-cloud-circuitbreaker-resilience4j/src/main/java/org/springframework/cloud/circuitbreaker/resilience4j/Resilience4JCircuitBreaker.java:101-103 -->
```java
io.github.resilience4j.circuitbreaker.CircuitBreaker defaultCircuitBreaker = registry.circuitBreaker(this.id,
		this.circuitBreakerConfig, tags);
circuitBreakerCustomizer.ifPresent(customizer -> customizer.customize(defaultCircuitBreaker));
```

「失败多少算坏、打开多久、放几个试探」这套状态机在 Resilience4j 里，不在这几段代码里。

## 实现者写什么

熔断器的 id、要当失败的状态码、回退路径。接口本身只有「正常做」和「失败了给什么」两个函数：

<!-- src: spring-cloud-commons/spring-cloud-commons/src/main/java/org/springframework/cloud/client/circuitbreaker/CircuitBreaker.java:29-39 -->
```java
public interface CircuitBreaker {

	default <T> T run(Supplier<T> toRun) {
		return run(toRun, throwable -> {
			throw new NoFallbackAvailableException("No fallback available.", throwable);
		});
	}

	<T> T run(Supplier<T> toRun, Function<@Nullable Throwable, T> fallback);

}
```

## 写错了谁来拦

回退地址只许是网关内部转发，装配时断言：

<!-- src: spring-cloud-gateway/spring-cloud-gateway-server-webmvc/src/main/java/org/springframework/cloud/gateway/server/mvc/filter/CircuitBreakerFilterFunctions.java:177-187 -->
```java
public CircuitBreakerConfig setFallbackUri(@Nullable URI fallbackUri) {
	if (fallbackUri != null) {
		Assert.isTrue(fallbackUri.getScheme().equalsIgnoreCase("forward"),
				() -> "Scheme must be forward, but is " + fallbackUri.getScheme());
		fallbackPath = fallbackUri.getPath();
	}
	else {
		fallbackPath = null;
	}
	return this;
}
```

下面这些没人拦：

- 没有熔断器工厂的 Bean，要到请求进来时才报错。
- 回退函数收到的是任何异常，包括自己代码里的空指针；不看类型就回备用结果，程序错误会被盖住。
- 单独用 `run(toRun)` 不给回退时，抛的是 `NoFallbackAvailableException`，原异常在 cause 里。
- 回退路径做什么框架不管：它可以去调另一个同样慢的下游。

## 照着写

### 规则

1. 熔断状态按下游（或下游的一个接口）一份，所有请求共用，不能每次请求新建。检查：连续失败到阈值后，下一个请求不再发出。
2. 打开一段时间后进半开，只放固定个数的试探；全办成才关闭，有一个失败就重新打开；记「不算」的试探还回名额，会再放一个。检查：半开时并发来 100 个请求、下游还没回话，发出去的不超过试探数。
3. 每次放行恰好回报一次「成、败、不算」，放在所有出口上；状态换过代以后才回来的旧结果丢掉。检查：让调用抛任意异常或挂住，试探名额都会收回。
4. 只有真正办成才算成功。失败是：挂住到点、超时、连不上、5xx、系统繁忙、认不出的异常（这个照常抛，不给备用结果）。业务拒绝（参数不对、没权限、余额不足）记「不算」：原样报给调用者，不走兜底，不清零连续失败数，半开时不关熔断，试探名额还回去。检查：阈值 3，败、败、拒、败，熔断打开；半开撞上拒绝，下一笔还能试。
5. 时限由调用方强制，不靠下游接口上的约定：调用放到别的线程上限时等，到点算一次失败，迟到的结果丢掉。调用有副作用时，到点那一刻对方办没办并不知道，还可能一直不回话：当场按「结果未知」记下业务单号待对账，迟到结果回来再补记。纯查询可以不记，用限时等待就够（本页是查询，骨架只记迟到结果）。会卡死的外部调用用平台守护线程，不用虚拟线程（Java 21 上可能把载体线程钉住）；在途线程有上限，占满时这次不发，记「不算」，走备用。调用线程被中断也记「不算」，不给备用结果。检查：下游永不返回，请求按时拿到结果；半开试探挂住，到点回到打开。
6. 备用结果带「降级」标记，跟着业务数据一起存。备用结果是「放行」（当作有货、当作通过）时，放出去多少要有上限（任意一段窗口时长内都不超过，不能在整点清零），或事后逐笔补查，最好都有。上限的单位跟着损失走：每单亏得差不多就按笔数；亏多少随件数或金额变，就按件数或金额累计（加上本次超了就拒），单笔太大的另设限额。被本地校验、单笔限额、总额度拒掉的请求都不占额度，所以扣额度放在最后一步。扣款、放款、发货、权限和风控判断、审批通过，不能用放行兜底，只报暂不可用。检查：按标记能查出待补查的单；超过上限的请求被拒。
7. 备用结果在本地就能给出，不再调别的慢东西；取备用结果前记下原因。检查：下游全断时，备用路径不发网络请求。
8. 时限、阈值、打开时长、试探数、在途上限、放行上限和窗口，启动时一起校验；状态变化记日志。检查：任一项缺失、空、0、负数，启动失败。
9. 熔断打开、在途占满、超时的时候，下游没有给出判断，只有它知道的业务错（地址不配送、商品不存在、对方那边状态不对）报不出来，会走备用。本地能校验的，进熔断器之前校验完；校验不了的，备用是放行就靠降级标记事后补查：补查不走备用、不占放行额度，查出业务错要撤回。撤回不了的那一步（发货、出款）要等补查过了再做（那一步不在本页骨架里：它只取没有待核标记、也没被撤回的单）。检查：熔断打开时下一张只有下游认得出是错的单，下游恢复后补查把它撤掉。

### 骨架

骨架分几块，哪些能省：

| 块（类名） | 管哪几条规则 | 能不能省 |
|---|---|---|
| `Breaker` | 1–3 | 不能 |
| `TimeLimit` | 5 | 不能；线程池和限时等待都要留 |
| `LateSink`（连同 `TimeLimit` 里的 `CompletableFuture`） | 5 | 下游调用没有副作用、迟到结果不用管时省：`call` 改成 `Future<T> f = pool.submit(task)`，`f.get` 限时等，超时和中断都 `f.cancel(true)`，异常分支不变，记录器一起删 |
| `PassBudget` | 6 | 备用结果只拿来展示、不据此往下办事时省（`Config` 的两个 `pass` 项一起删）。固定值但照样下单的，仍算放行 |
| `recheck`（`FreightService`、`Checkout` 各一个）、`confirm`、`revoke` | 6、9 | 备用结果不是放行时省（`ask` 的 `mayDegrade` 一起删）。是放行、下游又有只有它能判断的业务错时不能省 |
| `Config.load`、`num` | 8 | 参数不从键值配置读时省（`wire` 改收 `Config`）；构造时的校验不能省 |
| `FreightService` | 4、6、7、9 | 不能 |
| `Checkout`、`OrderStore` | 6 | 换成自己的调用方；降级标记落库不能省 |

示意，已编译（Java 21）。用临时测试跑过：正常返回；连续失败打开、打开时不发请求；败败拒败打开；半开时撞业务拒绝后还能再试；100 个并发撞半开只发出试探数；下游挂住到点走备用、试探挂住到点重开、迟到结果被记下且不改状态；试探线程被中断后名额收回；在途线程占满；运行时异常和 `Error` 照常抛；放行上限在窗口交界处不翻倍；配置缺失、空、0、负数启动失败；时限线程是守护平台线程；熔断打开时只有下游认得出的错单走了备用，补查不占额度、下游没好时保留标记、恢复后撤回；表里几块分别省掉后仍能编译，换成 `Future.get` 的时限跑过超时。没跑：补查的定时扫描、真实网络客户端、长时间运行。这里按「连续失败次数」判断；框架背后的库一般按最近一批调用的失败率判断。

<!-- skel -->
```java
import java.time.Duration;
import java.util.*;
import java.util.concurrent.*;
import java.util.function.LongSupplier;
class Unhealthy extends Exception { Unhealthy(String m) { super(m); } }   // 超时、连不上、5xx、繁忙
class Rejected extends Exception { Rejected(String m) { super(m); } }     // 参数不对、没权限、余额不足
class Unavailable extends Exception { Unavailable(String m) { super(m); } } // 没有结果，也不能再放行
class Busy extends Exception {}  class Interrupted extends RuntimeException {}  // Busy：在途占满，没发出去
interface FreightApi { long quote(String address) throws Unhealthy, Rejected; }  // 实现里也要设连接、读超时
interface LateSink { void record(String what, Object value, Throwable error); }
record Quote(long cents, boolean degraded) {}          // 规则 6：降级看得出来
enum Verdict { OK, FAIL, NEUTRAL }
// 规则 8：启动时一起校验
record Config(Duration timeout, int threshold, Duration open, int probes,
              int maxInFlight, int passLimit, Duration passWindow) {
    Config {
        for (Duration d : new Duration[] {timeout, open, passWindow})
            if (d == null || !d.isPositive()) throw new IllegalStateException("时长必须大于 0");
        if (threshold < 1 || probes < 1 || maxInFlight < 1 || passLimit < 1)
            throw new IllegalStateException("个数必须大于 0");
    }
    static Config load(Map<String, String> p) {
        return new Config(Duration.ofMillis(num(p, "timeout-ms")), num(p, "threshold"),
                Duration.ofMillis(num(p, "open-ms")), num(p, "probes"), num(p, "max-in-flight"),
                num(p, "pass-limit"), Duration.ofMillis(num(p, "pass-window-ms")));
    }
    private static int num(Map<String, String> p, String key) {
        String v = p.get(key);
        if (v == null || v.isBlank()) throw new IllegalStateException("缺配置 " + key);
        return Integer.parseInt(v.trim());             // 不是数字也在启动时抛错
    }
}
final class Breaker {
    enum State { CLOSED, OPEN, HALF_OPEN }
    record Permit(long epoch) {}

    private final String name; private final Config cfg; private final LongSupplier clock;
    private State state = State.CLOSED;
    private long epoch, openedAt;
    private int failures, probesIssued, probesPassed;

    Breaker(String name, Config cfg, LongSupplier clock) { this.name = name; this.cfg = cfg; this.clock = clock; }
    /** 返回 null 表示现在不许调。 */
    synchronized Permit acquire() {
        if (state == State.OPEN && clock.getAsLong() - openedAt >= cfg.open().toNanos()) move(State.HALF_OPEN);
        if (state == State.OPEN) return null;
        if (state == State.HALF_OPEN) {
            if (probesIssued >= cfg.probes()) return null;   // 规则 2：试探有上限
            probesIssued++;
        }
        return new Permit(epoch);
    }
    synchronized void report(Permit p, Verdict v) {
        if (p.epoch() != epoch) return;                      // 规则 3：过期结果不算
        if (v == Verdict.NEUTRAL) {                          // 规则 4：不清零、不关熔断
            if (state == State.HALF_OPEN) probesIssued--;    // 规则 4：试探名额还回去
        } else if (state == State.HALF_OPEN) {
            if (v == Verdict.FAIL) move(State.OPEN);         // 规则 2：一个失败就重开
            else if (++probesPassed >= cfg.probes()) move(State.CLOSED);
        } else if (v == Verdict.OK) {
            failures = 0;
        } else if (++failures >= cfg.threshold()) {
            move(State.OPEN);
        }
    }
    private void move(State to) {
        System.getLogger("breaker").log(System.Logger.Level.WARNING, name + " " + state + " -> " + to);
        state = to;
        epoch++;
        failures = probesIssued = probesPassed = 0;
        if (to == State.OPEN) openedAt = clock.getAsLong();
    }
}
/** 规则 5：调用方自己掐时间。一个下游一个，和熔断器一起建。 */
final class TimeLimit {
    private final ExecutorService pool; private final Duration timeout;
    private final LateSink late;

    TimeLimit(String name, Config cfg, LateSink late) {
        // 规则 5：平台守护线程，数量有上限，不排队
        pool = new ThreadPoolExecutor(0, cfg.maxInFlight(), 60, TimeUnit.SECONDS, new SynchronousQueue<>(),
                Thread.ofPlatform().daemon().name(name + "-call-", 0).factory());
        this.timeout = cfg.timeout();
        this.late = late;
    }
    <T> T call(String what, Callable<T> task) throws Unhealthy, Rejected, Busy {
        CompletableFuture<T> out = new CompletableFuture<>();
        Future<?> worker;
        try {
            worker = pool.submit(() -> {
                try {
                    T value = task.call();
                    if (!out.complete(value)) late.record(what, value, null);   // 规则 5：迟到的记一笔
                } catch (Throwable e) {
                    if (!out.completeExceptionally(e) && !(e instanceof InterruptedException))
                        late.record(what, null, e);
                }
            });
        } catch (RejectedExecutionException e) {
            throw new Busy();
        }
        try {
            try {
                return out.get(timeout.toNanos(), TimeUnit.NANOSECONDS);
            } catch (TimeoutException e) {
                if (!out.cancel(false)) return out.get();    // 到点前一刻刚回来：认结果
                worker.cancel(true);
                throw new Unhealthy("超过 " + timeout.toMillis() + " 毫秒没返回");
            }
        } catch (InterruptedException e) {
            out.cancel(false);
            worker.cancel(true);
            Thread.currentThread().interrupt();
            throw new Interrupted();
        } catch (ExecutionException e) {
            switch (e.getCause()) {
                case Unhealthy u -> throw u;
                case Rejected r -> throw r;
                case RuntimeException r -> throw r;
                case Error err -> throw err;
                default -> throw new IllegalStateException(e.getCause());
            }
        }
    }
}
/** 规则 6：任意一个窗口时长内最多放行这么多笔（记下每笔的时刻）；拒掉的不记。 */
final class PassBudget {
    private final Config cfg; private final LongSupplier clock;
    private final ArrayDeque<Long> passed = new ArrayDeque<>();

    PassBudget(Config cfg, LongSupplier clock) { this.cfg = cfg; this.clock = clock; }
    synchronized boolean take() {
        long now = clock.getAsLong(), window = cfg.passWindow().toNanos();
        while (!passed.isEmpty() && now - passed.peekFirst() >= window) passed.removeFirst();
        if (passed.size() >= cfg.passLimit()) return false;
        passed.addLast(now);
        return true;
    }
}
final class FreightService {
    private static final long DEFAULT_CENTS = 1200;
    private final FreightApi api; private final TimeLimit limit; private final PassBudget budget;
    private final Breaker breaker;                     // 规则 1：整个服务共用一份

    FreightService(FreightApi api, Breaker breaker, TimeLimit limit, PassBudget budget) {
        this.api = api; this.breaker = breaker; this.limit = limit; this.budget = budget;
    }
    static FreightService wire(FreightApi api, Map<String, String> props) {   // 装配：启动时调一次
        Config cfg = Config.load(props);               // 规则 8：配错就起不来
        LateSink late = (what, value, error) -> System.getLogger("freight")
                .log(System.Logger.Level.WARNING, "迟到结果已丢弃 " + what + " " + value + " " + error);
        return new FreightService(api, new Breaker("freight", cfg, System::nanoTime),
                new TimeLimit("freight", cfg, late), new PassBudget(cfg, System::nanoTime));
    }
    Quote quote(String address) throws Rejected, Unavailable { return ask(address, true); }
    /** 规则 9：补查只认下游的回答，不走备用、不占额度。 */
    Quote recheck(String address) throws Rejected, Unavailable { return ask(address, false); }
    private Quote ask(String address, boolean mayDegrade) throws Rejected, Unavailable {
        if (address == null || address.isBlank()) throw new Rejected("地址为空");  // 规则 9：本地能校验的先校验
        Breaker.Permit permit = breaker.acquire();
        if (permit == null) return fallback("熔断打开", mayDegrade);
        Verdict verdict = Verdict.FAIL;                // 规则 4：认不出的异常按失败记，照常抛
        try {
            long cents = limit.call("运费 " + address, () -> api.quote(address));
            verdict = Verdict.OK;                      // 规则 4：办成了才算成功
            return new Quote(cents, false);
        } catch (Rejected e) {
            verdict = Verdict.NEUTRAL;                 // 规则 4：原样抛给调用者
            throw e;
        } catch (Busy e) {
            verdict = Verdict.NEUTRAL;                 // 规则 5：这次没发出去
            return fallback("在途调用占满", mayDegrade);
        } catch (Interrupted e) {
            verdict = Verdict.NEUTRAL;
            throw e;
        } catch (Unhealthy e) {                        // 规则 5：挂住到点也走这里
            return fallback(e.getMessage(), mayDegrade);
        } finally {
            breaker.report(permit, verdict);           // 规则 3：任何出口都回报一次
        }
    }
    private Quote fallback(String why, boolean mayDegrade) throws Unavailable {   // 规则 7：只用本地值，记下原因
        if (!mayDegrade) throw new Unavailable(why);
        System.getLogger("freight").log(System.Logger.Level.INFO, "运费降级：" + why);
        if (!budget.take()) throw new Unavailable("估算运费的额度用完了");   // 规则 6
        return new Quote(DEFAULT_CENTS, true);
    }
}
interface OrderStore {
    void save(String orderId, long freightCents, boolean needsRecheck);
    // 规则 9：发货、出款这类撤不回的步骤，只取没有待核标记、也没被撤回的单
    void confirm(String orderId, long freightCents);   // 这两个只改还标着待核的单，重复调无害
    void revoke(String orderId, String why);
}
/** 调用方：下单。 */
final class Checkout {
    private final FreightService freight; private final OrderStore orders;
    Checkout(FreightService freight, OrderStore orders) { this.freight = freight; this.orders = orders; }
    String place(String orderId, String address) throws Rejected {
        try {
            Quote q = freight.quote(address);
            orders.save(orderId, q.cents(), q.degraded());   // 规则 6：标记落库，事后按它补查
            return "运费 " + q.cents() + (q.degraded() ? "（估算）" : "");
        } catch (Unavailable e) {
            return "运费服务暂不可用，请稍后下单";
        }
    }
    /** 规则 9：补查任务对每张待核的单调一次。 */
    void recheck(String orderId, String address) {
        try {
            orders.confirm(orderId, freight.recheck(address).cents());   // 差价怎么算按业务定
        } catch (Rejected e) {
            orders.revoke(orderId, e.getMessage());
        } catch (Unavailable e) {
            // 下游还没好：标记留着，下次再查
        }
    }
}
```

时限这块只做「到点不等了」。`cancel(true)` 停不下不响应中断的调用，客户端自己的连接、读超时照样要设。用异步客户端、能中止底层连接的，照 [调下游挂时限](../x16/S36-timeout-per-route.md) 写，那页也讲多个下游各配各的时限。

### 边界情况

- 空输入或 null：在进熔断器之前拒掉，不占试探名额和放行额度，也不记账。
- 重复或重入：查运费没有副作用。用在写操作上，超时只能记「结果未知」、待核对，不能用本页的备用结果。
- 并发：状态和放行计数都在 `synchronized` 里改，调下游时不持锁。打开瞬间已经在路上的请求照常跑完，结果因代号过期被忽略。
- 挂住：到点后那个线程可能还卡着，一直占一个在途名额。占满后按规则 5 走备用；全部永久卡死时试探也发不出去（熔断停在半开），只能靠客户端超时或重启。在途上限要比正常高峰并发多留余量（刚返回的线程要过一瞬才能接下一笔），否则下游好好的也会降级。
- 停机：调用线程是守护线程，不挡进程退出，在途的查询直接丢下。请求总量本页没限，要另做限流。
- 长时间运行：熔断状态和放行记录只在内存里，重启后清零；多实例各记各的，放行总量要按实例数算。按下游分别建，别按订单号建。
- 补查的扫描（骨架没写、没跑）：自己加定时任务，比如每分钟一次，从库里查还标着待核的单。标记和地址随订单一次写入，重启后照样找得到，别只记在内存队列里。一张张调 `Checkout.recheck`，单张抛异常记下接着下一张；并发扫会和正常请求抢在途名额。待核太久要告警。
- 补查和正常请求共用熔断器，是有意的：打的是同一个下游，打开时补查也不发；半开时它占一个试探名额，结果照样决定开关。同一张单反复让下游超时，半开时可能一直把熔断打回打开：记次数，超了转人工。
- 补查任务自己缺权限、带错参数也可能得到 `Rejected`，照骨架会把好单撤掉：只在下游明确说这张单不对时撤。
- 失败很分散（夹着成功）时，连续计数永远到不了阈值；要改成按最近一批调用的失败率（骨架没有处理）。

### 和规格卡不一样的地方

- 框架的回退接住任何异常，没配回退路径时下游原来的状态码也不传回去。规格卡硬规则 4 要求业务拒绝原样抛给调用方、不走备用。听规格卡；认不出的异常再照本页规则 4 记失败并抛出，免得备用结果盖住程序错误。
- 规格卡把问闸、回报、回退做成固定流程，业务只填扩展点；本页骨架把它们写在 `FreightService` 里。听规格卡：下游不止一个时收成公共的一份。
- 本页规则 9 说得更细：熔断时下游独有的业务错报不出来，放行的单要补查，查出错要撤回。规格卡 R12 写了限总量、事后补查、撤不回的操作不许放行，没提这件事。照本页：这类错单要等下游恢复才认得出，只能靠补查撤掉。
- 规格卡要求调下游不夹在数据库事务里，降级标记和业务数据同一个事务写；本页规则没提事务。听规格卡。
