# 子类只写检查，基类把异常翻成结论（AbstractHealthIndicator）

[← 返回](README.md) · [规格卡](../../../shapes/S01-ops-table.md) · 实例 [`Z16-02`](cases/Z16-02.md)，贴合 · [直接看「照着写」](#照着写)

## 什么时候照它写

每个对象各有各的做法，但计时、兜异常、翻成统一结论这套外壳要一模一样。
业务例子：订单系统的健康检查接口，本机磁盘、订单库、支付网关各写一项，任何一项抛错都只算它自己坏了。
**做健康检查接口以本页为主**：检查、汇总、总期限、不重复起都在这一页。要缓存几秒，再加 [一个槽的缓存](../x17/S40-short-ttl-result.md#只有一个键时)。
什么时候别用：只有一步可换、没有共同外壳时，改用 [传一个单方法接口](../../spring/x1/S01-single-method-callback.md)。

## 框架固定的流程

基类的入口是 `final`：新建结果，调子类检查，抓住 `Exception` 记成 DOWN。

<!-- src: module/spring-boot-health/src/main/java/org/springframework/boot/health/contributor/AbstractHealthIndicator.java:65-76 -->
```java
	@Override
	public final Health health() {
		Health.Builder builder = new Health.Builder();
		try {
			doHealthCheck(builder);
		}
		catch (Exception ex) {
			builder.down(ex);
		}
		logExceptionIfPresent(builder.getException());
		return builder.build();
	}
```

结果的起点是 `UNKNOWN`（`Health.java:181-184`），子类什么都没设就返回，得到的就是它。阻塞版端点一项一项顺序调（响应式版是并发调），阻塞版的循环里和单项调用处都没有 `catch`，只在返回之后看耗时、超过阈值打一条告警。

<!-- src: module/spring-boot-health/src/main/java/org/springframework/boot/health/actuate/endpoint/HealthEndpointSupport.java:172-177 -->
```java
	private @Nullable D getDescriptorAndLogIfSlow(Contributor<H, D> contributor, String name, boolean showDetails) {
		Instant start = Instant.now();
		try {
			return contributor.getDescriptor(showDetails);
		}
		finally {
```
汇总时只认排序表里有的状态，表外的状态直接滤掉（`SimpleStatusAggregator.java:61-73`）。

## 实现者写什么

继承基类，只写 `doHealthCheck`，里面可以直接抛异常。自带的磁盘检查如下（节选前半段）。

<!-- src: module/spring-boot-health/src/main/java/org/springframework/boot/health/application/DiskSpaceHealthIndicator.java:48-59 -->
```java
	@Override
	protected void doHealthCheck(Health.Builder builder) throws Exception {
		long diskFreeInBytes = this.path.getUsableSpace();
		if (diskFreeInBytes >= this.threshold.toBytes()) {
			builder.up();
		}
		else {
			logger.warn(LogMessage.format(
					"Free disk space at path '%s' below threshold. Available: %d bytes (threshold: %s)",
					this.path.getAbsolutePath(), diskFreeInBytes, this.threshold));
			builder.down();
		}
```

## 写错了谁来拦

- 子类没写检查方法：编译不过。
- 检查抛 `Exception`：这一项记 DOWN，别家照常。
- **直接实现 `HealthIndicator` 接口、不用基类**：没有这层兜底，抛出的异常会让整个健康请求失败。
- **抛 `Error`**（如缺类）：基类不抓，同样整个请求失败。
- **忘了设状态**：结果是 `UNKNOWN`。默认只有 DOWN、OUT_OF_SERVICE 返回 503，`UNKNOWN` 返回 200；和别家的 UP 汇总还是 UP。
- **自定义状态没配进排序表**：汇总时当它不存在。
- **一项卡住**：没有超时，整个请求跟着卡，慢项告警要等它返回才打。
- 异常的类名和消息会进明细，整个异常（含消息和堆栈）还会记一条告警日志。消息里带连接串时，日志里就有，打开明细对外也看得到。

## 照着写

### 规则

1. 入口和兜底在基类的 `final` 方法里，实现者只写 `check()`。检查：子类覆盖不了 `run()`；清单的元素类型是基类，裸实现放不进来。
2. 一项抛异常或 `Error`，只把这一项记 DOWN；虚拟机错误往外抛；返回 null 按 DOWN，没有「未知即健康」。检查：让一项抛 `NoClassDefFoundError`，其余照常返回。
3. 整次检查有一个总期限，用单调时钟算剩余时间；到期没回来的记 DOWN「超时」。等待中被中断要还原中断标记。检查：放一个睡很久的项，请求在期限内返回。
4. 同一项上一次还没回来，不起第二个；它已经超过期限的，直接判超时，不再等。超时不中断任务，只有停机时中断。检查：卡住的项连查十次，只调用一次，后九次立刻返回。
5. 总状态如实报：关键项坏了是 DOWN，非关键项坏了或任何一项降级是 DEGRADED。检查：订单库坏，总状态是 DOWN。
6. 摘不摘流量不看总状态，只看**本机项**：把这台摘掉，请求到别的机器上会好，才算本机项。所有实例共用的依赖（订单库、支付网关）一律不算。存活和可接流量分两个地址，存活地址不查任何依赖。检查：订单库坏，两个地址仍回 200；本机磁盘满，`/ready` 回 503。
7. 对外结果和日志只给项名与异常类名，不带异常消息。检查：异常消息里放假密码，输出里搜不到。
8. 启动时核对名字不重复、应有的项都在，打出每项是不是关键、是不是本机；停机时关检查线程，带期限地等。检查：从装配里删掉订单库项，启动失败。

**时间怎么配**（探测方 2 秒探一次时直接用这组）。从小到大一条链：**单项 800 毫秒 < 总期限 1 秒 < 单槽等待 1.2 秒 < 探测超时 1.5 秒 < 探测间隔 2 秒**。

| 项 | 取值 | 必须满足 |
|---|---|---|
| 单项期限（客户端探一次，连接加读合计） | 800 毫秒 | 小于总期限 |
| 总期限 | 1 秒 | 小于探测超时 |
| 单槽等待上限（加了缓存时） | 1.2 秒 | 大于总期限，小于探测超时 |
| 探测超时 | 1.5 秒 | 小于探测间隔 |
| 探测间隔 | 2 秒 | |
| 连续几次失败才摘 | 3 次 | 至少 2 次 |
| 结果缓存 | 1 秒 | 加上总期限后小于 间隔 ×（次数 − 1），否则一次坏结果就能凑够次数 |

按这组数，本机项出故障到判定摘掉最长约 9 秒（推算：缓存 + 间隔 × 次数 + 两个总期限；前提是探测按固定间隔发，不含负载均衡生效的延迟）。只有一个探测方在查时约 7 秒。探测超时、间隔、次数配在负载均衡或编排系统上。

### 骨架

示意，已编译；主路径、失败路径、卡在 `synchronized` 里另写测试跑过（Java 21）。

<!-- skel -->
```java
import java.time.Duration;
import java.util.*;
import java.util.concurrent.*;
enum State { UP, DEGRADED, DOWN }
record Result(State state, String note) { Result { Objects.requireNonNull(state); } }   // 规则 2：没有状态当场出错，记 DOWN
abstract class Check {
    final String name;
    final boolean critical;                     // 坏了整个服务算不算坏
    final boolean local;                        // 本机项：摘掉这台，别的机器上会好
    Check(String name, boolean critical, boolean local) { this.name = name; this.critical = critical; this.local = local; }
    // 规则 1：外壳是 final，子类只写 check()
    final Result run() {
        try {
            Result r = check();
            // 规则 2：没给结论按坏处理
            return r != null ? r : new Result(State.DOWN, "没有给出结论");
        } catch (VirtualMachineError e) {
            throw e;
        } catch (Throwable e) {                 // 规则 2：连 Error 一起兜住
            if (e instanceof InterruptedException) Thread.currentThread().interrupt();
            return failed(e);
        }
    }
    Result failed(Throwable e) {
        // 规则 7：只记类名，不记消息
        System.getLogger("health").log(System.Logger.Level.WARNING, name + " 检查失败 " + e.getClass().getName());
        return new Result(State.DOWN, e.getClass().getSimpleName());
    }
    protected abstract Result check() throws Exception;
}

record Report(State overall, boolean ready, Map<String, Result> items) {}
final class HealthPage implements AutoCloseable {
    private record Running(Future<Result> task, long startedAt) {}
    private final List<Check> checks;
    private final long budgetNanos;
    // 用平台守护线程：Java 21 的虚拟线程卡在 synchronized 或本地代码里会占住底层线程；每项最多一个在跑
    private final ExecutorService pool = Executors.newCachedThreadPool(Thread.ofPlatform().daemon().name("health-", 0).factory());
    private final ConcurrentMap<String, Running> running = new ConcurrentHashMap<>();
    HealthPage(List<Check> checks, Set<String> required, Duration budget) {
        // 规则 8：重名、缺项在启动时失败，并打出清单
        Map<String, String> listed = new LinkedHashMap<>();
        for (Check c : checks)
            if (listed.put(c.name, (c.critical ? "关键" : "非关键") + (c.local ? "/本机" : "/共用")) != null)
                throw new IllegalStateException("检查项重名 " + c.name);
        if (!listed.keySet().containsAll(required)) throw new IllegalStateException("缺检查项，要 " + required + " 有 " + listed.keySet());
        System.getLogger("health").log(System.Logger.Level.INFO, "健康检查项 " + listed + "，总期限 " + budget);
        this.checks = List.copyOf(checks);
        this.budgetNanos = budget.toNanos();
    }
    Report report() {
        Map<String, Running> started = new LinkedHashMap<>();
        // 规则 4：上一次没回来就复用它，compute 是一步
        for (Check c : checks)
            started.put(c.name, running.compute(c.name, (k, old) -> old != null && !old.task().isDone()
                    ? old : new Running(pool.submit(c::run), System.nanoTime())));
        // 规则 3：所有项共用一个期限
        long deadline = System.nanoTime() + budgetNanos;
        Map<String, Result> items = new LinkedHashMap<>();
        State overall = State.UP;
        boolean ready = true;
        for (Check c : checks) {
            Result r = await(c, started.get(c.name), deadline);
            items.put(c.name, r);
            // 规则 5：非关键项最多让总状态降级
            State effect = r.state() == State.DOWN && !c.critical ? State.DEGRADED : r.state();
            if (effect.compareTo(overall) > 0) overall = effect;
            // 规则 6：只有本机项能让这台不接流量
            if (c.local && r.state() == State.DOWN) ready = false;
        }
        return new Report(overall, ready, Collections.unmodifiableMap(items));
    }
    private Result await(Check c, Running r, long deadline) {
        // 规则 4：早就超过期限的旧任务，剩余时间不大于 0，当场判超时
        long now = System.nanoTime();
        long left = Math.min(deadline - now, r.startedAt() + budgetNanos - now);
        try {
            // 规则 4：超时不 cancel；cancel 后它看着结束、线程可能还在跑
            return r.task().get(Math.max(0, left), TimeUnit.NANOSECONDS);
        } catch (TimeoutException e) { return new Result(State.DOWN, "超时");
        } catch (InterruptedException e) {
            Thread.currentThread().interrupt();          // 规则 3：还原标记
            return new Result(State.DOWN, "检查被中断");
        } catch (ExecutionException e) {
            if (e.getCause() instanceof VirtualMachineError v) throw v;   // 规则 2：线程池接住了，这里再抛出去
            return c.failed(e.getCause());
        }
    }
    // 规则 8
    @Override public void close() {
        pool.shutdownNow();
        try {
            if (!pool.awaitTermination(5, TimeUnit.SECONDS))
                System.getLogger("health").log(System.Logger.Level.WARNING, "还有检查没退出");
        } catch (InterruptedException e) { Thread.currentThread().interrupt(); }
    }
}
interface OrderDb { boolean ping() throws Exception; }          // 超时设在实现里，合计 800 毫秒内
interface PayGateway { boolean ping() throws Exception; }       // 同上
interface Disk { long freeBytes() throws Exception; }
final class Ops {
    interface Body { boolean ok() throws Exception; }
    static Check check(String name, boolean critical, boolean local, Body body) {
        return new Check(name, critical, local) {
            protected Result check() throws Exception { return new Result(body.ok() ? State.UP : State.DOWN, ""); }
        };
    }
    static HealthPage healthPage(Disk disk, OrderDb db, PayGateway gateway) {
        return new HealthPage(List.of(
                check("disk", true, true, () -> disk.freeBytes() > 500_000_000L),
                check("orderDb", true, false, db::ping),
                check("payGateway", false, false, gateway::ping)),
                Set.of("disk", "orderDb", "payGateway"), Duration.ofSeconds(1));
    }
    static int live() { return 200; }   // 规则 6：/live 不查依赖，能回话就是活着
    // 规则 6：/ready 只按本机项回码；总状态放在响应体里给监控告警
    static int ready(Report report) { return report.ready() ? 200 : 503; }
}
```

#### 接上缓存：完整接线

和上面骨架、[S40 的单槽那块](../x17/S40-short-ttl-result.md#只有一个键时) 放在同一个包里（三块一起已编译运行，JDBC 那段只编译）。`HealthEndpoint` 建单槽、接手 `HealthPage`，两个都由它关。

```text
import java.sql.*;
import java.time.Duration;
import javax.sql.DataSource;
final class HealthEndpoint implements AutoCloseable {
    private final HealthPage page;
    private final OneSlot<Report> slot;
    private volatile boolean stopping;

    HealthEndpoint(HealthPage page) {
        this.page = page;
        this.slot = new OneSlot<>(page::report, Duration.ofSeconds(1), Duration.ofMillis(1200), System::nanoTime);
    }
    int live() { return Ops.live(); }                 // 不碰单槽，任何时候都是 200
    void stopReady() { stopping = true; }             // 停机第一步
    int ready() {
        if (stopping) return 503;
        try { return Ops.ready(slot.get()); }
        catch (RuntimeException e) {                // 等超时、等的时候被中断（标记已还原）、汇总抛错、已关
            System.getLogger("health").log(System.Logger.Level.WARNING, "没有结论 " + e.getClass().getSimpleName());
            return 503;
        }
    }
    @Override public void close() {
        stopping = true;
        slot.close();                                 // 先关槽：它的线程正在调 page.report()
        page.close();                                 // 后关检查线程
    }
    /** pingPool 是探活专用的小池，取连接最多等 250 毫秒。 */
    static OrderDb orderDb(DataSource pingPool) {
        return () -> {
            try (Connection c = pingPool.getConnection()) {
                c.setNetworkTimeout(Runnable::run, 500);      // 读超时，毫秒
                try (Statement s = c.createStatement()) { return s.execute("select 1"); }
            }
        };
    }
}
```
- 用法：启动时 `new HealthEndpoint(Ops.healthPage(disk, db, gateway))`。停机时先 `stopReady()`，等负载均衡摘掉（上面这组数至少 6 秒，留到 8 秒），再 `close()`，最后关业务的连接池。单槽线程要等检查线程，两个池都要留。
- **没有结论时**：`/live` 回 200，`/ready` 回 503。依赖卡住不会走到这里：`report()` 1 秒就给出结论，订单库记 DOWN，`ready` 仍是 200。等满 1.2 秒还没结论，说明本进程自己出了问题（停顿太久、起不了线程、正在关），摘掉这台、别的机器会好，按规则 6 算本机项。偶发一次摘不掉，要连续 3 次。`slot.get()` 抛出的 `Error` 不接，交给 HTTP 层回 500，同样算失败。

**JDBC 上每一步的超时**（参数名按各库文档，没有连真库实测）：

| 哪一步 | 怎么设 | 取值 |
|---|---|---|
| 取连接的等待 | 池上设，如 HikariCP `connectionTimeout`（默认 30 秒）和借出前验活的 `validationTimeout`（默认 5 秒），单位毫秒、最小 250 | 两个都 250 毫秒；只设前一个，网络卡住时仍会等约 5 秒 |
| 连接超时 | 驱动参数 `connectTimeout`：PostgreSQL 单位秒，MySQL 单位毫秒 | 2 秒 / 2000；池在后台建连接用，探活只等上一行 |
| 读超时 | `setNetworkTimeout`（毫秒）；驱动参数 `socketTimeout` 兜底（单位同上，默认不限） | 500 毫秒；兜底 1 秒 |

支付网关走 `HttpClient` 时设 `connectTimeout` 和 `HttpRequest.timeout`。`setQueryTimeout` 靠服务端取消，网络不通时不顶用。

**对方永远不返回**（超时漏设或驱动没遵守）：规则 4 复用那一次没结束的调用，这一项**一直是 DOWN，对方恢复了也不重查**；中断叫不醒阻塞中的套接字读。恢复办法：从外面关掉那条连接或客户端让调用抛错，做不到就重启进程。给「同一项连续超时」配告警；不要让 `/live` 查它来触发重启。磁盘检查（如网络盘）设不了超时，卡住时 `/ready` 一直 503，同样靠重启。

### 边界情况

- 空输入或 null：`check()` 返回 null 或状态为 null 记 DOWN；清单为空时整体是 UP，应有项清单不要留空。
- 重复与并发：`compute` 保证同一项只有一个在跑，期限从它发起时算；清单建好只读。加缓存后并发请求只查一次。
- 失败或超时：单项超时必须设在客户端上，永不返回的后果和恢复见上一节。
- 订单库坏的原因只在本机（如本机连接池耗尽）：另写一个本机项查连接池，不要把订单库改成本机项。
- 数量或时间上限：每项最多一个在跑；平台线程数约等于项数（刚跑完的线程还没回池时会多建，空闲 60 秒回收）；下游连接池要另外限。
- 长时间运行：`running` 每个名字只留一条，不增长。停机顺序见接线一节。 对外匿名访问时只返回 `overall`（明细权限骨架没有处理）。

### 和规格卡不一样的地方

- 规格卡把横切动作放在引擎的唯一调用处；这里放在基类的 `final` 方法里，超时放在引擎里。业务代码听本页：兜异常跟着实现走，清单只收基类类型就漏不掉。
- 框架不设超时（阻塞版还是顺序跑）。业务代码听本页（规则 3、4）：健康接口被探针定时调，卡住会连累整个实例。
- 框架的「未知」按健康返回 200。业务代码听规格卡的「缺省要说得清」：没结论就是坏（规则 2）。
