# 按键限速：单位时间最多几次（RateLimiter / KeyResolver）

[← 返回](README.md) · [规格卡](../../../shapes/S47-rate-limit.md) · 实例 [`Z13-09`](cases/Z13-09.md)、[`Z16-08`](cases/Z16-08.md)，均部分 · [直接看「照着写」](#照着写)

属于 S47 按键限速：额度随时间自己补回来。和旁边几个变体的区别：[S25](../../../shapes/S25-constraint-aggregation.md) 管多方取最严；[S26](../../../shapes/S26-hierarchical-charge.md) 记占用，要归还；[S27](../../../shapes/S27-watermark-backpressure.md) 看积压量停和放。限「同时在跑几个」是 S48，不是这一页：那种跑完就还，看[限同时在场个数](../../spring/x13/S48-concurrency-throttle.md)。

## 什么时候照它写

同一个调用方在一段时间内只许做这么多次，超了当场拒。请求做完，次数也不回来，只能等。
业务例子：同一商户每秒最多下 50 笔支付单；开放平台对每个合作方、每个接口单独限流；同一手机号每分钟最多申请 1 次退款验证码。
什么时候别用：限累计金额、部门额度用 S26。
和[自己写的限流页](../../own/x13/S47-rate-limit.md)的分工：本页管「一个键一条限额」，多台机器共用键值存储，接口清单对限额表。多个维度要全过才算、发不出去要退次数、拿数据库表计数，看那一页。

## 框架固定的流程

网关过滤器分三步：算键、问限流器、放行或拒绝。算不出键（解析器返回空的 `Mono`）时默认拒绝，回 403。解析器返回空字符串则当成一个普通的键。

<!-- src: spring-cloud-gateway/spring-cloud-gateway-server-webflux/src/main/java/org/springframework/cloud/gateway/filter/factory/RequestRateLimiterGatewayFilterFactory.java:119-131 -->
```java
return (exchange, chain) -> resolver.resolve(exchange).defaultIfEmpty(EMPTY_KEY).flatMap(key -> {
	if (EMPTY_KEY.equals(key)) {
		if (denyEmpty) {
			setResponseStatus(exchange, emptyKeyStatus);
			return exchange.getResponse().setComplete();
		}
		return chain.filter(exchange);
	}
	String routeId = config.getRouteId();
	if (routeId == null) {
		Route route = exchange.getAttribute(ServerWebExchangeUtils.GATEWAY_ROUTE_ATTR);
		routeId = Objects.requireNonNull(route, "Route not found").getId();
	}
```

限流器回「不许」时回配置的状态码（缺省 429），不往下游走。

<!-- src: spring-cloud-gateway/spring-cloud-gateway-server-webflux/src/main/java/org/springframework/cloud/gateway/filter/factory/RequestRateLimiterGatewayFilterFactory.java:138-148 -->
```java
if (response.isAllowed()) {
	return chain.filter(exchange);
}

if (throwLimit) {
	return Mono.error(HttpClientErrorException.create(config.getStatusCode(), "Too Many Requests",
			exchange.getResponse().getHeaders(), null, null));
}

setResponseStatus(exchange, config.getStatusCode());
return exchange.getResponse().setComplete();
```

计数和扣减放在 Redis 脚本里一次做完：按过去的秒数补令牌，不超过容量，够才扣。时间只精确到秒。

<!-- src: spring-cloud-gateway/spring-cloud-gateway-server-webflux/src/main/resources/META-INF/scripts/request_rate_limiter.lua:14-25 -->
```text
local last_tokens = tonumber(redis.call("get", tokens_key)) or capacity
local last_refreshed = tonumber(redis.call("get", timestamp_key)) or 0

local delta = math.max(0, now-last_refreshed)
local filled_tokens = math.min(capacity, last_tokens+(delta*rate))
local allowed = filled_tokens >= requested
local new_tokens = allowed and filled_tokens - requested or filled_tokens

if ttl > 0 then
  redis.call("setex", tokens_key, ttl, new_tokens)
  redis.call("setex", timestamp_key, ttl, now)
end
```

**限流存储出错时走哪条路，是实现自己定的。** 内置的两个实现选得相反。Redis 版放行：

<!-- src: spring-cloud-gateway/spring-cloud-gateway-server-webflux/src/main/java/org/springframework/cloud/gateway/filter/ratelimit/RedisRateLimiter.java:271-274 -->
```java
return flux.onErrorResume(throwable -> {
	log.error("Error calling rate limiter lua", throwable);
	return Flux.just(Arrays.asList(1L, -1L));
}).reduce(new ArrayList<Long>(), (longs, l) -> {
```

Bucket4j 版拒绝：

<!-- src: spring-cloud-gateway/spring-cloud-gateway-server-webflux/src/main/java/org/springframework/cloud/gateway/filter/ratelimit/Bucket4jRateLimiter.java:74-77 -->
```java
return Mono.fromFuture(bucketFuture).onErrorResume(throwable -> {
	if (log.isDebugEnabled()) {
		log.debug("Error calling Bucket4J rate limiter", throwable);
	}
```

MVC 版网关另有一个限流过滤器函数，键为空回 403：

<!-- src: spring-cloud-gateway/spring-cloud-gateway-server-webmvc/src/main/java/org/springframework/cloud/gateway/server/mvc/filter/Bucket4jFilterFunctions.java:79-82 -->
```java
if (!StringUtils.hasText(key)) {
	// TODO: configurable empty key status code
	return ServerResponse.status(HttpStatus.FORBIDDEN).build();
}
```

## 实现者写什么

- 一个 `KeyResolver`：从请求里取出「限谁」。缺省取登录名，没登录就是空键。
- 限流器的参数。Redis 版是每秒补多少 `replenishRate`、桶多大 `burstCapacity`、一次扣几个 `requestedTokens`。「每分钟 1 次」写成补 1、桶 60、扣 60。
- 要换算法就实现 `RateLimiter.isAllowed(routeId, key)`。
- MVC 版的过滤器函数给容量、周期和键函数；等扣减结果的超时是可选项。

## 写错了谁来拦

- 配置绑定时检查个别数值范围（如每次扣的个数至少 1）。
- 键取错（所有人算成一个键，或每个请求一个新键）没人拦。
- 存储出错时放行的实现，只记一条错误日志。限流失效要靠你自己的告警发现。
- MVC 版没设超时就一直等扣减结果。
- Redis 版按路由找限额配置，找不到时运行期抛异常。

## 照着写

### 规则

1. 「够不够」和「扣掉」对同一个键是一步，几台机器之间也是。内存版用 `compute`；共享版用比较后写入（或存储端脚本），时间取存储端的。检查：多个线程、两个网关实例抢同一个容量 10 的桶（测试里时钟停住），恰好 10 个成功。
2. 取不到键（含空字符串）时拒绝。检查：匿名请求被拒，没有共用一个空键的桶。
3. 存储里的键带上限额名（接口名）。限额名不许含 `:`。检查：下单和退款用同一个合作方号，余量互不影响。
4. 启动时按接口清单对照限额表。清单就是路由表自己的键，不另抄一份。缺项、错值、拼错的项一次报全，启动失败。检查：新加一个接口不配限额，起不来。
5. 共享存储出错时放行还是拒绝，按接口在配置里写 `allow` 或 `deny`，漏写启动失败，没有缺省值。放行要记错误日志并接告警。拒绝时回「限流暂时不可用」（503），不要说成「太频繁」。检查：停掉存储，两类接口各走哪条。（内存版没有这种错）
6. 一次判断访问存储有总时限，超时按存储出错处理。超时的那次写可能已经生效，不退。时限只管得住立刻返回 future 的存储实现。检查：让存储不返回，请求在时限内结束。（内存版不涉及）
7. 超了回 429，响应头 `Retry-After` 写还要等几秒，不往下走；次数不归还，业务失败也不退。秒数由桶的状态算：`max(回满时刻, 现在) − 现在 − refillEvery × (burst − 1)`，向上取整到秒。错误体只放固定的说明和这个秒数，不放键、余量和别的合作方的信息。存储出错而拒绝的是 503，不带秒数，和超限分开。检查：被拒时支付渠道没被调用；两种拒绝的状态码不同。
8. 计数项会自己消失，而且只在回满以后消失。共享版写入时带过期时间，不短于回满要的时间；内存版有条数上限，到上限才清，只清回满的。键只由认证过的身份和登记过的接口拼成：调用方自报的值能换着填绕过限额，也能填别人的把别人限掉。检查：停一阵后存储里的键没了；没回满的还在。

### 参数怎么换算

本页每个键两个数：`burst`（桶容量，瞬间最多放几个）和 `refillEvery`（多久补回一个，配置项 `refill-ms`）。「每秒 N 次」就是 `refillEvery = 1 秒 ÷ N`。配置是整数毫秒：除不尽就向上取整（偏严，如每秒 30 写 34）；每秒超过 1000 次这两块骨架表达不了。

任意长为 T 的一段时间（含头不含尾）里，最多放过 `burst + ⌈T ÷ refillEvery⌉ − 1` 次。所以**上限不是 `burst`**：攒满的放完，这一秒里还在继续补。

| 需求怎么说 | burst | refillEvery | 任意一秒最多 | 长期每秒 |
|---|---|---|---|---|
| 每秒 20，允许短时冲到 40（瞬间 40 个） | 40 | 50 毫秒 | **59** | 20 |
| 任意一秒绝不超过 40，长期 20 | 21 | 50 毫秒 | 40 | 20 |
| 任意一秒绝不超过 20 | 1 | 50 毫秒 | 20（匀速，一个都不能攒） | 20 |
| 每分钟 1 次 | 1 | 1 分钟 | 1 | 1/60 |

第一、二行差别很大。只说「冲到 40」时按第一行做，同时向提需求的人确认「任意一秒里可能到 59 个，行不行」。同一件事在框架里叫什么：

| 本页 | Redis 版（`RedisRateLimiter`） | MVC 版过滤器函数（缺省的桶配置） |
|---|---|---|
| `burst` | `burstCapacity` | `capacity`（40） |
| `1 秒 ÷ refillEvery` | `replenishRate`（20） | `capacity ÷ period`，所以 `period` 填 2 秒 |
| 每次扣 1 | `requestedTokens`（1） | `tokens`（1） |

Redis 版按整秒补（推断：读脚本算的，没运行）：桶满时，某一秒末尾放 40 个、下一秒开头再放 20 个，不到一秒里过了 `burstCapacity + replenishRate` = 60 个。

### 骨架

两块，各是一个完整文件。**服务多于一台用第一块**；只有一台、重启清零可以接受，用第二块。各块能不能省：

| 块（类名） | 管哪几条规则 | 能不能省 |
|---|---|---|
| 第一块 `Limit`、`OnStoreError`、`LimitTable` | 3、4、5 | 不能 |
| 第一块 `SharedRateGate`、`BucketStore`、`Snapshot`、`StoreDown` | 1–3、5–8 | 只有一台机器、重启清零可以接受时，第一块整块不用，换第二块 |
| `Rejected` 和它的子类（两块都有） | 2、5、7 | 不能 |
| 第一块 `ApiHandler`、`OpenApi` | 4、6、7、8 的接线 | 已有自己的路由或过滤器时省。照样要做：用路由表的键调 `LimitTable.load`、定总时限、调用方身份取认证结果、进业务前调 `pass`、没登记的接口名不进存储 |
| 第二块 `Limit`、`MemoryCounter`、`RateGate` | 1–4、7、8 | 不能 |
| 第二块 `PayChannel`、`PaymentApi` | 4、7、8 的接线 | 已有自己的接口层时省。照样要做：用路由表的键当接口清单建 `RateGate`、键取认证结果、进业务前调 `pass` |

第一块：共享存储版。已编译，用内存里的假存储跑过（见下面「骨架跑过哪些」），没有接真实存储（Java 21）。

`BucketStore` 要自己接到 Redis、数据库或别的键值存储上。内存假存储测不出接错，实现必须做到：

- 两个方法都立刻返回 future，不在调用线程里阻塞。阻塞式客户端放到自己的有界线程池上跑，否则总时限不起作用。
- `compareAndSet` 对同一个键在所有机器之间是原子的；`expected` 为 null 表示「没有这个键才写」。做成读一次、无条件写一次，并发请求会一起放行。
- `read` 读最新值（读主，不读副本），带回存储端的当前时间。改用调用方的时间，快 d 的机器会多放约 `d ÷ refillEvery` 个。
- 写入带过期时间，可以晚删，不能早删（键没了等于桶满；内存淘汰删键也算）。常见错法：拿 `refillEvery` 当过期时间，换算单位时向下取整。
- 客户端自己设连接和读超时。骨架到点就不等了，挂住的连接要靠客户端收回。

下面两段是做法提纲，**没有编译，没有运行**；其中 `gap = refillEvery`，`ahead = gap × (burst − 1)`。接好后对真存储测一次：`burst=10`、1 分钟补 1 个，两个进程并发抢，应恰好 10 个；键有过期时间的，剩余时间不短于回满时间。

键值存储，脚本在存储端整段原子执行（前提：脚本里取了时间还能再写；Redis 5 以前要先调 `redis.replicate_commands()`）。一次做完，用一个返回等待时间的方法换掉 `read`、`compareAndSet` 和 `take` 里的循环；`await` 的总时限照旧包在外面。

```text
脚本(键, gap, ahead)                 # 单位微秒
  now  = 存储端当前时间              # 不由调用方传
  base = max(读(键)，没有就当 now；now)
  if base - now > ahead: 返回 base - now - ahead      # 不写
  写(键, base + gap，过期 = (base + gap - now) 按存储的时间单位向上取整，再加余量)
  返回 0
```

数据库一行。想保留骨架的 `take`：`read` 查 `full_at` 和库时间（没有这一行也要带回时间）；`compareAndSet` 在 `expected` 为 null 时插入（主键冲突算 false），否则 `UPDATE … WHERE k = :key AND full_at = :expected`，改到 1 行算 true。想少跑几趟就用带条件的更新换掉 `take`。它靠的是：同一行的并发更新排队，拿到锁后按最新值重算条件和新值（PostgreSQL 的读已提交、MySQL InnoDB 是这样，别的库先查清）。PostgreSQL 更高的隔离级别下会改为报错，照规则 5 走，`allow` 的接口一抢就放行。

```text
表 bucket(k 主键, full_at 微秒)；NOW 是库的当前时间（微秒）。每句自动提交，不放进长事务（有的库事务里时间不走）
1. UPDATE bucket SET full_at = GREATEST(full_at, NOW) + :gap
    WHERE k = :key AND GREATEST(full_at, NOW) - NOW <= :ahead      -- 改到 1 行：占到了
2. 0 行：插入 (k, NOW + gap)，冲突就什么都不做。插进去了：占到了
   （别用 MySQL 的 ON DUPLICATE KEY UPDATE 看行数：有的驱动设置下，已存在的行也回 1）
3. 没插进去：再做一次 1（别人刚建的行）
4. 还是 0 行：超了。查 full_at，等待 = full_at - NOW - :ahead，至少给 1（返回 0 会被当成占到了）
清理：定时删 full_at < NOW 的行（已回满，删了和没有一样）
```

<!-- skel -->
```java
import java.time.*;   import java.time.temporal.ChronoUnit;
import java.util.*;   import java.util.concurrent.*;   import java.util.function.*;
enum OnStoreError { ALLOW, DENY }
record Limit(String name, int burst, Duration refillEvery, OnStoreError onStoreError) {
    Limit {   // 规则 3、4
        if (name.isBlank() || name.contains(":") || burst < 1 || burst > 1_000_000 || onStoreError == null
                || refillEvery.toNanos() < 1000 || refillEvery.compareTo(Duration.ofDays(1)) > 0) {
            throw new IllegalStateException("限额配置不对: " + name);
        }
    }
}
record Snapshot(Long fullAtMicros, long storeNowMicros) {}   // fullAt：桶什么时候回满；null 是没有这个键
interface BucketStore {
    CompletableFuture<Snapshot> read(String key);
    CompletableFuture<Boolean> compareAndSet(String key, Long expected, long fullAtMicros, Duration ttl);
}
// 规则 7：接口层只接 Rejected：回 status；retryAfterSeconds 大于 0 才写 Retry-After 头；错误体用固定的 message
class Rejected extends RuntimeException {
    final int status;   final long retryAfterSeconds;
    Rejected(int s, long after, String message) { super(message);  status = s;  retryAfterSeconds = after; }
}
class TooFrequent extends Rejected {
    TooFrequent(long micros) { super(429, Math.max(1, (micros + 999_999) / 1_000_000), "请求太频繁"); }
}
class LimiterUnavailable extends Rejected { LimiterUnavailable() { super(503, 0, "限流暂时不可用"); } }
class Forbidden extends Rejected { Forbidden() { super(403, 0, "认不出调用方"); } }
class StoreDown extends RuntimeException { StoreDown(Throwable cause) { super(cause); } }
final class SharedRateGate {
    private static final System.Logger LOG = System.getLogger("limit");
    private final BucketStore store;   private final Duration budget;   // 规则 6：一次判断总共最多等这么久
    SharedRateGate(BucketStore store, Duration budget) { this.store = store; this.budget = budget; }
    void pass(Limit limit, String caller) {
        if (caller == null || caller.isBlank()) throw new Forbidden();     // 规则 2
        long wait;
        try {
            wait = take(limit.name() + ":" + caller, limit);               // 规则 3
        } catch (StoreDown e) {                                            // 规则 5
            LOG.log(System.Logger.Level.ERROR, "限流存储出错 " + limit.name() + " " + limit.onStoreError(), e);
            if (limit.onStoreError() == OnStoreError.ALLOW) return;
            throw new LimiterUnavailable();
        }
        if (wait > 0) throw new TooFrequent(wait);                         // 规则 7
    }
    /** 返回 0 是占到了，否则是还要等的微秒数。 */
    private long take(String key, Limit limit) {
        long gap = limit.refillEvery().toNanos() / 1000, ahead = gap * (limit.burst() - 1);
        long deadline = System.nanoTime() + budget.toNanos();
        boolean lost = false;          // 写输过：说明存储是通的，是别人抢先了
        for (int i = 0; i < limit.burst() + 10; i++) {
            if (lost && System.nanoTime() - deadline >= 0) break;
            try {
                Snapshot s = await(() -> store.read(key), deadline);
                long now = s.storeNowMicros();                             // 规则 1：存储端的时间
                long base = s.fullAtMicros() == null ? now : Math.max(s.fullAtMicros(), now);
                if (base - now > ahead) return base - now - ahead;
                long next = base + gap;
                Duration ttl = Duration.of(next - now, ChronoUnit.MICROS).plusSeconds(1);   // 规则 8
                // 规则 1：值没被别人改过才写得进
                if (await(() -> store.compareAndSet(key, s.fullAtMicros(), next, ttl), deadline)) return 0;
                lost = true;
            } catch (StoreDown e) {
                if (lost && System.nanoTime() - deadline >= 0) break;   // 抢不过别人耗掉了时间：不能当故障放行
                throw e;               // 时限内存储自己报错，照规则 5 走
            }
        }
        LOG.log(System.Logger.Level.WARNING, "限流键争抢过多 " + limit.name());
        return gap;
    }
    private static <T> T await(Supplier<CompletableFuture<T>> call, long deadline) {   // 规则 6
        CompletableFuture<T> f = null;
        try {
            f = call.get();
            return f.get(Math.max(0, deadline - System.nanoTime()), TimeUnit.NANOSECONDS);
        } catch (InterruptedException e) {
            Thread.currentThread().interrupt();
            throw new LimiterUnavailable();                                // 被中断：直接拒，不走放行
        } catch (TimeoutException | ExecutionException | RuntimeException e) {
            if (f != null) f.cancel(true);
            throw new StoreDown(e);
        }
    }
}
final class LimitTable {
    /** 规则 4、5：配置项 limit.<接口>.burst / refill-ms / on-store-error。问题一次报全。 */
    static Map<String, Limit> load(Set<String> apis, Map<String, String> props) {
        List<String> errors = new ArrayList<>();   Set<String> unknown = new TreeSet<>();
        props.keySet().stream().filter(k -> k.startsWith("limit.")).forEach(unknown::add);
        for (String api : new TreeSet<>(apis)) {          // 第一遍：只收问题
            String p = "limit." + api + ".";
            List.of("burst", "refill-ms", "on-store-error").forEach(f -> unknown.remove(p + f));
            if (api.isBlank() || api.contains(":")) errors.add("接口名不合法: " + api);
            number(props, p + "burst", 1_000_000, errors);
            number(props, p + "refill-ms", 86_400_000, errors);
            if (!Set.of("allow", "deny").contains(props.getOrDefault(p + "on-store-error", "")))
                errors.add(p + "on-store-error 要写 allow 或 deny");
        }
        unknown.forEach(k -> errors.add("不认识的配置项: " + k));
        if (!errors.isEmpty()) throw new IllegalStateException("限流配置错误: " + String.join("; ", errors));
        Map<String, Limit> table = new HashMap<>();
        for (String api : apis) {                         // 第二遍：都没问题才建表
            String p = "limit." + api + ".";
            table.put(api, new Limit(api, (int) number(props, p + "burst", 1_000_000, errors),
                    Duration.ofMillis(number(props, p + "refill-ms", 86_400_000, errors)),
                    "allow".equals(props.get(p + "on-store-error")) ? OnStoreError.ALLOW : OnStoreError.DENY));
        }
        return Map.copyOf(table);
    }
    private static long number(Map<String, String> props, String key, long max, List<String> errors) {
        try {
            long v = Long.parseLong(props.getOrDefault(key, "").strip());
            if (v >= 1 && v <= max) return v;
        } catch (NumberFormatException e) { /* 下面记 */ }
        errors.add(key + " 要写 1 到 " + max + " 的整数");
        return 1;
    }
}
interface ApiHandler { String handle(String partnerId, String body); }
/** 装配和调用方：路由表就是接口清单，进业务之前一定过限流。 */
final class OpenApi {
    private final Map<String, ApiHandler> routes;  private final Map<String, Limit> limits;  private final SharedRateGate gate;
    OpenApi(Map<String, ApiHandler> routes, Map<String, String> props, BucketStore store) {
        this.routes = Map.copyOf(routes);
        this.limits = LimitTable.load(this.routes.keySet(), props);       // 规则 4
        this.gate = new SharedRateGate(store, Duration.ofMillis(100));    // 规则 6
    }
    /** partnerId 取验签后的身份，不取请求里自报的值。 */
    String handle(String partnerId, String api, String body) {
        ApiHandler handler = routes.get(api);
        if (handler == null) throw new NoSuchElementException("没有这个接口");   // 规则 8：乱写的接口名不进存储
        gate.pass(limits.get(api), partnerId);                                   // 规则 7：被拒到不了下一行
        return handler.handle(partnerId, body);
    }
}
```

第二块，单实例内存版。已编译，跑过（Java 21）。示例里 `burst=50`、每 20 毫秒补一个：任意一秒最多放过 99 个。

<!-- skel -->
```java
import java.time.*;   import java.util.*;
import java.util.concurrent.*;   import java.util.stream.*;
record Limit(String name, int burst, Duration refillEvery) {
    Limit {   // 规则 3、4
        if (name.isBlank() || name.contains(":") || burst < 1 || refillEvery.toMillis() < 1
                || refillEvery.toNanos() % 1_000_000 != 0) {   // 只认整数毫秒，零头会被截掉、放得更多
            throw new IllegalStateException("限额配置不对: " + name);
        }
    }
}
final class MemoryCounter {
    private final ConcurrentHashMap<String, Long> fullAt = new ConcurrentHashMap<>();   // 桶什么时候回满
    private final Clock clock;   private final int maxKeys;
    MemoryCounter(Clock clock, int maxKeys) { this.clock = clock; this.maxKeys = maxKeys; }

    /** 返回 0 是占到了，否则是还要等的毫秒数。 */
    long take(String bucket, Limit limit) {
        long gap = limit.refillEvery().toMillis();
        if (fullAt.size() >= maxKeys) fullAt.values().removeIf(v -> v <= clock.millis());   // 规则 8：只删回满的
        long[] wait = {0};
        fullAt.compute(bucket, (k, old) -> {          // 规则 1：判断和扣减在同一步
            long now = clock.millis();
            if (old == null && fullAt.size() >= maxKeys) { wait[0] = 1000; return null; }   // 规则 8：满了拒新键
            long base = old == null ? now : Math.max(old, now);
            long over = base - now - gap * (limit.burst() - 1);
            if (over > 0) { wait[0] = over; return old; }
            return base + gap;
        });
        return wait[0];
    }
}
class Rejected extends RuntimeException {   // 规则 7：对外只回 status、Retry-After（大于 0 才写）、固定的说明
    final int status;   final long retryAfterSeconds;
    Rejected(int s, long after, String message) { super(message);  status = s;  retryAfterSeconds = after; }
}
class Forbidden extends Rejected { Forbidden() { super(403, 0, "认不出调用方"); } }
class TooFrequent extends Rejected { TooFrequent(long millis) { super(429, (millis + 999) / 1000, "请求太频繁"); } }
/** 固定的门：业务方法只给键，拿不到放行就走不下去。 */
final class RateGate {
    private final MemoryCounter counter;   private final Map<String, Limit> limits;
    RateGate(MemoryCounter counter, Set<String> apis, List<Limit> configured) {
        this.counter = counter;
        this.limits = configured.stream().collect(Collectors.toMap(Limit::name, l -> l));   // 重名直接抛
        Set<String> missing = new TreeSet<>(apis), extra = new TreeSet<>(limits.keySet());
        missing.removeAll(limits.keySet());  extra.removeAll(apis);
        if (!missing.isEmpty() || !extra.isEmpty()) {   // 规则 4：缺的、多的一次报全
            throw new IllegalStateException("限额表和接口清单对不上，缺 " + missing + "，多 " + extra);
        }
    }
    void pass(String api, String key) {
        if (key == null || key.isBlank()) throw new Forbidden();          // 规则 2：没有键就拒
        Limit limit = Objects.requireNonNull(limits.get(api), "没有这个接口");
        long wait = counter.take(limit.name() + ":" + key, limit);        // 规则 3
        if (wait > 0) throw new TooFrequent(wait);                        // 规则 7：没有归还动作
    }
}
interface PayChannel { String pay(String merchantId, String orderId, long cents); }
/** 装配和调用方：先过门，再碰渠道。merchantId 取认证结果，不取请求体里自报的值。 */
final class PaymentApi {
    private final RateGate gate = new RateGate(new MemoryCounter(Clock.systemUTC(), 100_000),
            Set.of("pay"),                                   // 本服务要限的接口清单
            List.of(new Limit("pay", 50, Duration.ofMillis(20))));
    private final PayChannel channel;   PaymentApi(PayChannel channel) { this.channel = channel; }
    String pay(String merchantId, String orderId, long cents) {
        gate.pass("pay", merchantId);                        // 规则 7：被拒就到不了下一行
        return channel.pay(merchantId, orderId, cents);
    }
}
```

### 骨架跑过哪些

两块从页面里抽出来原样编译，另写测试运行（Java 21，测试代码没进仓库），存储是内存假实现。删掉表里可省的接线类型后仍能编译。

- 共享版：两个网关实例、64 线程抢 `burst=10` 恰好 10 个（时钟停住）；429 的秒数等够就能过，403、503 不带秒数；存储抛错和不返回时 `deny` 回 503、`allow` 放行；一直抢输回 429；等待中被中断回 503；回满后键过期；启动时缺项、错值、拼错一次报全。
- 内存版：32 线程抢 `burst=10` 恰好 10 个；空键 403；表满拒新键；接口和限额对不上启动失败。
- 没跑：真实的 Redis 或数据库（含上面两段提纲）、多个进程、存储主从切换。

### 边界情况

- 空键或 null：两版都回 403。验签没过的请求到不了限流，挡它们要另做。重复提交每次都扣一次；不想重复扣款另做幂等。
- 并发：内存版 `compute` 保证不交错，表满时条数可能多出几个。共享版写输了就重读，超过次数或时限仍抢不到按超限拒（不走 `allow`），此时桶里可能还有余量。很热的键改用存储端脚本。
- 失败或超时后结果不明：次数照扣，不退。`allow` 的接口在存储故障期间等于不限流，每个请求还先等满时限，要靠告警发现。想退而用本机限，见自己写的限流页。存储主从切换丢掉刚写的几笔、或新主时钟偏快时也会多放。
- 数量上限：共享版键数不超过「合作方数 × 接口数」。内存表最多约 `maxKeys` 个键；满了新键全被拒，要报警；表满且没有可清的项时，每次请求都扫一遍全表。
- 长时间运行和重启：内存版重启后全部回满；共享版网关重启不影响计数。改限额要重启，没做热更新。合作方分档：骨架按接口一档，要分档就按「接口 + 档位」查表，启动时对照全部组合。

### 和规格卡不一样的地方

- 规格卡 R8、硬规则 10 要求记下被挡的次数、有指标。本页规则没提，骨架也不记超限次数。听规格卡：接口层接到 `Rejected` 时按接口和状态码计数。
- 规格卡硬规则 3 要求补额度用不会回拨的时间。本页内存版拿 `Clock.systemUTC()` 的读数直接相减。听规格卡：注入一个按 `System.nanoTime()` 走的 `Clock`。
- 规格卡第 2 节超了可以拒，也可以延后放行；本页只做当场拒，每次只过一个键。照本页：在线接口排队会占住连接；几道限额要一起过，看自己写的限流页。
- 框架的 Redis 版在存储出错时放行。规格卡 R10 要按接口写明、没有缺省。听规格卡（即本页规则 5），花钱、改数据的接口选 `deny`。
