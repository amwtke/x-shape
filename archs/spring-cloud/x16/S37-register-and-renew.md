# 登记后定时续约，不续就摘掉（TtlScheduler）

[← 返回](README.md) · [规格卡](../../../shapes/S37-heartbeat-lease.md) · 实例 [`Z08-01`](cases/Z08-01.md)，部分；同类 [`Z30-07`](cases/Z30-07.md)，部分 · [直接看「照着写」](#照着写) · 节点这一侧怎么和启停次序拼起来看 [一起用时](#一起用时)

缺什么：这两条实例都只有续约的一方。过期判定和摘除在仓库外（Consul 服务端、Kubernetes 客户端库、Spring Vault）。骨架把缺的一半补上了。

## 什么时候照它写

你的进程要让别人知道自己还活着，或手里的凭据要按租期续：定时续约，停了就失效。业务例子：对账节点向调度中心登记，30 秒租期，过期就不再派单。
什么时候别用：对方不会来报到、只能你去问，照 [定时探活](S37-active-probe.md)；过期只要下次访问时生效，照 [用到时查过期](../../spring/x16/S37-lazy-expiry.md)；几台里选一台当主、一直占着身份干活，照 [选一台当主](S37-hold-leadership.md)。

## 框架固定的流程

登记后按固定周期排心跳，同一实例号的旧任务取消：

<!-- src: spring-cloud-consul/spring-cloud-consul-discovery/src/main/java/org/springframework/cloud/consul/discovery/TtlScheduler.java:85-93 -->
```java
public void add(String instanceId) {
	ScheduledFuture task = this.scheduler.scheduleAtFixedRate(
			new ConsulHeartbeatTask(instanceId, this, () -> applicationStatusProvider.currentStatus()),
			this.heartbeatProperties.computeHeartbeatInterval().toMillis());
	ScheduledFuture previousTask = this.serviceHeartbeats.put(instanceId, task);
	if (previousTask != null) {
		previousTask.cancel(true);
	}
}
```

周期由租期乘比例算出（缺省 30 秒租期、三分之二），最晚租期减 1 秒：

<!-- src: spring-cloud-consul/spring-cloud-consul-discovery/src/main/java/org/springframework/cloud/consul/discovery/HeartbeatProperties.java:72-82 -->
```java
protected Duration computeHeartbeatInterval() {
	// heartbeat rate at ratio * ttl, but no later than ttl -1s and, (under lesser
	// priority), no sooner than 1s from now
	double interval = this.ttl.getSeconds() * this.intervalRatio;
	double max = Math.max(interval, 1);
	long ttlMinus1 = this.ttl.getSeconds() - 1;
	double min = Math.min(ttlMinus1, max);
	Duration heartbeatInterval = Duration.ofMillis(Math.round(1000 * min));
	log.debug("Computed heartbeatInterval: " + heartbeatInterval);
	return heartbeatInterval;
}
```

续约出错分两档：连不上只等下一轮；对方回了错误、开关打开且判定认可时，拿存下的登记内容重新登记。

<!-- src: spring-cloud-consul/spring-cloud-consul-discovery/src/main/java/org/springframework/cloud/consul/discovery/TtlScheduler.java:155-193 -->
```java
private void possiblyReregisterIfFails(Runnable consulClientCall) {
	try {
		consulClientCall.run();
	}
	catch (ResourceAccessException e) {
		log.warn("Unable to send heartbeat to Consul for service " + this.serviceId
				+ ". Will retry on the next heartbeat. Reason: " + e.getMessage());
		log.debug("Consul heartbeat failed for service " + this.serviceId, e);
	}
	catch (HttpStatusCodeException e) {
		if (this.ttlScheduler.heartbeatProperties.isReregisterServiceOnFailure()
				&& this.ttlScheduler.reregistrationPredicate.isEligible(e)) {
			log.warn(e.getMessage());
			NewService registeredService = this.ttlScheduler.registeredServices.get(this.serviceId);
			if (registeredService != null) {
				if (log.isInfoEnabled()) {
					log.info("Re-register " + registeredService);
				}
				try {
					this.ttlScheduler.client.agentServiceRegister(
							this.ttlScheduler.discoveryProperties.getAclToken(), registeredService);
				}
				catch (RestClientException registrationException) {
					log.warn("Unable to re-register service " + this.serviceId
							+ " with Consul. Will retry on the next heartbeat. Reason: "
							+ registrationException.getMessage());
					log.debug("Consul service re-registration failed for service " + this.serviceId,
							registrationException);
				}
			}
			else {
				log.warn("The service to re-register is not found.");
			}
		}
		else {
			throw e;
		}
	}
}
```

秘密租约（`Z30-07`）：续期和到期判断在 Spring Vault 的 `SecretLeaseContainer`，本仓库按后端声明租约模式。`renewable` 只续期，`rotating` 到期换一份新的。

<!-- src: spring-cloud-vault/spring-cloud-vault-config/src/main/java/org/springframework/cloud/vault/config/VaultConfigDataLoader.java:341-354 -->
```java
private RequestedSecret getRequestedSecret(SecretBackendMetadata accessor) {

	if (accessor instanceof LeasingSecretBackendMetadata) {

		LeasingSecretBackendMetadata leasingBackend = (LeasingSecretBackendMetadata) accessor;
		return RequestedSecret.from(leasingBackend.getLeaseMode(), accessor.getPath());
	}

	if (accessor instanceof KeyValueSecretBackendMetadata) {
		return RequestedSecret.rotating(accessor.getPath());
	}

	return RequestedSecret.renewable(accessor.getPath());
}
```

## 实现者写什么

心跳：给 `ApplicationStatusProvider`（报通过、告警还是失败）和 `ReregistrationPredicate`（哪种错误要重新登记，缺省 404 和 5xx）。

## 写错了谁来拦

启动时只校验比例在 0.1 到 0.9（要类路径上有校验实现）。过期判定在仓库外，这边没人检查。

- **心跳缺省是关的**，要显式开。
- **重新登记缺省也是关的。** 关着时，对方回的错误原样抛出，这一轮就结束了。
- 状态是「通过、告警、失败」之外的值时，这一轮什么都不发，时间长了就过期。

## 照着写

### 规则

1. 续约调用的时限小于续约间隔，间隔的 3 倍不超过失效期限（例：时限 5 秒、间隔 30 秒、期限 90 秒），启动时校验；到时限没回按「连不上」。检查：配错了起不来；让对方挂住，调用到时限就返回。
2. 过期只按中心自己的时钟判断，续约请求不带时间；过了期限的续约回「不认识」，不直接续上。检查：续约参数里没有时间；过期后续约拿到「不认识」。
3. 首次登记是单独的一步，不靠续约回「不认识」绕出来。失败了隔一会儿重试，有总时限；到时限按启动参数选：起不来，或照常起、稍后接着调「登记」（不是续约）。被拒（停用）不重试，直接起不来。后一句是本页的选择（停用多半是人为的，起来也领不到活）；另一种是和连不上一样处理、解除后自己上线：删掉 S15 页 `start` 里单独处理 `Rejected` 的那行，启动参数选「照常起」。「稍后补登记」由 S15 页的 `repair` 定时调 `register`（本页的续约定时只在登记成功后才开）。检查：中心不通时两种参数各跑一次，恢复后定时那一轮发的是登记；停用的号启动失败且只发一次登记。
4. 续约结果分四种，不用布尔：续上了；不认识（没登记过或过期了），马上重新登记；被停用，不登记，只照常续约（中心解除停用后会回「不认识」，再登记）；连不上，等下一轮，不当成已被摘掉。停用名单在中心单独存，登记和续约都查它。从没登记上的号也一样：补登记时回过一次停用，之后每轮先发续约打听，对方不再答停用了才发登记（撤销照常做）。检查：停用后节点回不来，停用期间不再发登记，解除后自己回来。
5. 续约任务整个包住异常，一次失败不能让定时停掉；自己不健康就不续并留日志。检查：让续约抛错一次，下一次照常发出；健康检查报错时到期被摘。
6. 注销先停续约，且和在途的续约互斥。超时放弃的请求仍可能迟到，所以登记带会话号。一个号管「头一次发登记」到「注销」这一段，被摘后重登（含重登超时、下一轮再发）都沿用；注销让它作废，中心拒收作废会话的登记，也只摘本会话的记录；注销之后再登记换新号。不能一次启动只用一个：首次登记没成时 S15 页会先撤一次、稍后补登记，旧号已作废，再用就永远登不上。也不要每发一次换一个：注销只带得走最后那个号，更早超时的请求迟到时会被收下。检查：注销和续约并发跑，注销后记录不再出现；补发旧会话的登记被拒；撤掉以后补登记能成功；同号新进程的记录不被旧进程注销掉。
7. 中心的登记、续约、停用、摘除前的过期复查在同一把锁（或同一个键的原子操作）里。检查：并发时不会出现摘掉或停用后又续上。
8. 节点从最后一次成功续约的**发出时刻**起，超过「失效期限 − 时限」还没续上，就当自己已经被摘了：靠「我在名单上」才能做的活（领派下来的批次、独占写）停手；只管自己的本地业务照常。前提是两边的钟走得一样快（只比时长，不比时刻）：节点从发出时刻起算，中心从收到时刻起算，节点比中心早停至少一个时限。虚拟机挂起、整机休眠时节点的单调时钟可能不走，中心的钟被人工拨快拨慢也会破坏前提，这些情形靠写入方按幂等键去重兜底。要抢独占身份、写操作带代次的，看 [选一台当主](S37-hold-leadership.md)。检查：断网时本地先停手。

### 骨架

示意，Java 21。第一块是中心一侧（登记、停用、摘除）；节点的续约是第二块，在下面 [一起用时](#一起用时)，启停次序用 S15 页的骨架。跑过哪些见该节末尾。

骨架分几块，哪些能省：

| 块（类名） | 管哪几条规则 | 能不能省 |
|---|---|---|
| `Center` | 2、4、6、7 | 总部已有服务端时省（这几条改由它保证，要逐条核对）；否则不能 |
| `Dispatcher` | 无（清扫和派活的示例） | 中心不按名单派活、清扫另有人调 `sweep` 时省 |
| `Membership`、`LeaseTimes`（第二块） | 1、3、4、5、6、8 | 不能；节点不领中心派的活时可只删 `trusted`（规则 8 随之不适用），连同 `ReconNode` 里领批次的定时 |
| `ReconNode` | 8 的调用方 | 换成自己的装配时省 |

<!-- skel -->
```java
import java.time.*;
import java.util.*;
import java.util.concurrent.*;

record Entry(String id, String service, String address) { }
enum Renewal { OK, UNKNOWN, DISABLED, UNREACHABLE }   // 最后一种只由节点一侧得出

final class Center {   // 调度中心一侧；对外的远程接口就是 register / renew / deregister
    private record Slot(Entry entry, String session, Instant lastSeen) { }
    private final Map<String, Slot> slots = new HashMap<>();
    private final Set<String> disabled = new HashSet<>();   // 真实系统里要落库，重启不能丢
    private final Set<String> gone = new HashSet<>();       // 已注销的登记会话
    private final Clock clock;
    private final Duration ttl;
    Center(Clock clock, Duration ttl) { this.clock = clock; this.ttl = ttl; }

    // 规则 7：下面几个方法同一把锁
    synchronized Renewal register(Entry e, String session) {
        // 规则 4：停用的号，登记也拒
        if (disabled.contains(e.id())) return Renewal.DISABLED;
        // 规则 6：注销过的会话，迟到的登记不能写回来
        if (gone.contains(session)) return Renewal.UNKNOWN;
        slots.put(e.id(), new Slot(e, session, clock.instant()));
        return Renewal.OK;
    }
    synchronized Renewal renew(String id) {
        if (disabled.contains(id)) return Renewal.DISABLED;
        Slot s = slots.get(id);
        // 规则 2：只收 id，时间用自己的时钟；过期了按不认识
        if (s == null || expired(s)) { slots.remove(id); return Renewal.UNKNOWN; }
        slots.put(id, new Slot(s.entry(), s.session(), clock.instant()));
        return Renewal.OK;
    }
    synchronized void deregister(String id, String session) {       // 本来就没有也算成功
        gone.add(session);
        Slot s = slots.get(id);
        if (s != null && s.session().equals(session)) slots.remove(id);   // 同号新进程的记录不动
    }
    synchronized void disable(String id) { disabled.add(id); slots.remove(id); }   // 人为停用
    synchronized void enable(String id) { disabled.remove(id); }
    synchronized void sweep() { slots.values().removeIf(this::expired); }
    synchronized List<Entry> alive() {
        return slots.values().stream().filter(s -> !expired(s)).map(Slot::entry).toList();
    }
    private boolean expired(Slot s) { return s.lastSeen().isBefore(clock.instant().minus(ttl)); }
}

final class Dispatcher implements AutoCloseable {   // 装配和调用方
    private final Center center;
    private final ScheduledExecutorService sweeper = Executors.newSingleThreadScheduledExecutor();
    Dispatcher(Clock clock, Duration ttl) {
        this.center = new Center(clock, ttl);
        sweeper.scheduleWithFixedDelay(center::sweep, 5, 5, TimeUnit.SECONDS);
    }
    Center center() { return center; }
    String assign(String batchId) {   // 只把对账批次派给还活着的节点
        List<Entry> alive = center.alive();
        if (alive.isEmpty()) throw new IllegalStateException("没有可用的对账节点");
        return alive.get(Math.floorMod(batchId.hashCode(), alive.size())).address();
    }
    public void close() { sweeper.shutdownNow(); }
}
```

### 一起用时

节点一侧要同时照本页和 [能接请求了才登记](../x10/S15-register-after-ready.md)，两块代码拼着用。分工：

| 谁 | 管什么 | 改哪份状态 |
|---|---|---|
| `Presence`（S15 页的骨架） | 起部件、首次登记和补登记、下线次序、停部件 | 起没起、停没停、哪几个号登记过 |
| `Membership`（下面这块） | 实现 `Registry` 的四个方法：调总部、定时续约、被摘了重新登记、时限 | 每个号的会话、「在不在名单上、上次成功时刻」、回过停用的号 |
| 总部的 `Center`（上面第一块） | 过期、停用、摘除 | 名单、停用名单、作废会话 |

整条线：部件就绪 → 首次登记（没成就由 `repair` 补）→ 续约 → 被摘了重登 → 注销 → 等传开 → 停部件。

**单个节点、只向一处登记**（最常见）时：

- `Center`、`Dispatcher` 是总部那头的，总部已有服务端就不写，只实现 `CenterClient`。
- `Membership` 和 `Presence` 照抄、不手工合并（合并最容易丢掉「从没登记上」这一支）。放进同一个文件时，`import` 合在一起，`Entry`、`Rejected`、`Registry` 各删掉一份。
- 多处登记的清单和补偿不用改，清单里只放一个。`repair` 只有启动参数固定选「起不来」时才能连同定时那行删掉。
- 只往外连、不开端口的节点：部件里没有 `server`，地址填它的标识，对方刷新周期和等传播怎么填见 S15 页规则 5。

装配照抄下面几行（`db`、`printer`、`server` 是自己的部件，`center` 是总部客户端，`ip`、`pullOneBatch` 来自配置和业务；这段不能单独编译，和两块节点骨架拼进一个文件编译、跑过）：

```text
Membership membership = ReconNode.join(center, () -> true, pullOneBatch);   // 有自检就换掉 () -> true
Presence presence = new Presence(membership, List.of(db, printer, server),
        () -> List.of(new Entry("recon-017", "recon", ip + ":" + server.port())),   // 号和 ReconNode.join 里查的一致
        false,                                          // 总时限到了照常起
        Duration.ofSeconds(5), Duration.ofSeconds(60),  // 重试间隔、首次登记总时限
        Duration.ofSeconds(5), Duration.ofSeconds(10),  // 对方刷新周期、等传播
        Duration.ofSeconds(10), Duration.ofSeconds(20), Duration.ofSeconds(45));  // 注销（两倍调用时限）、等在途、宽限
Runtime.getRuntime().addShutdownHook(new Thread(presence::stop));
presence.start();
Executors.newSingleThreadScheduledExecutor()   // 别用守护线程：不开端口的节点首次没登记上时，靠它进程才不退出
        .scheduleWithFixedDelay(presence::repair, 10, 10, TimeUnit.SECONDS);
```

<!-- skel -->
```java
import java.io.IOException;
import java.time.Duration;
import java.util.*;
import java.util.concurrent.*;
import java.util.function.BooleanSupplier;

record Entry(String id, String service, String address) { }
enum Renewal { OK, UNKNOWN, DISABLED, UNREACHABLE }
final class Rejected extends Exception { Rejected(String m) { super(m); } }   // 被停用，不许登记
interface CenterClient {                 // 总部的远程客户端；UNREACHABLE 由本端从超时和异常得出
    Renewal register(Entry e, String session) throws Exception;
    Renewal renew(String id) throws Exception;
    void deregister(String id, String session) throws Exception;     // 本来就没有也算成功
}
interface Registry {                     // 和 S15 页同名同签名
    void register(Entry e) throws Exception; void deregister(String id) throws Exception;
    void startHeartbeat(String id);
    void stopHeartbeat(String id);                   // 返回时，在跑的那一次已经结束
}
record LeaseTimes(Duration ttl, Duration beat, Duration timeout) {
    LeaseTimes {
        // 规则 1：装配时校验
        if (timeout.toMillis() <= 0 || timeout.compareTo(beat) >= 0)
            throw new IllegalArgumentException("调用时限要大于 0、小于续约间隔");
        if (beat.multipliedBy(3).compareTo(ttl) > 0)
            throw new IllegalArgumentException("续约间隔的 3 倍不能超过失效期限");
    }
}

final class Membership implements Registry, AutoCloseable {
    private static final class Slot {
        final Entry entry;
        final String session = UUID.randomUUID().toString();   // 规则 6：重登沿用；deregister 丢掉 Slot，再登记才换号
        ScheduledFuture<?> task;
        volatile boolean stopped;
        volatile boolean listed;             // 中心最后一次明确说我在名单上
        volatile long okAtNanos;
        Slot(Entry entry) { this.entry = entry; }
    }
    private final CenterClient center;
    private final LeaseTimes times;
    private final BooleanSupplier healthy;
    private final Map<String, Slot> slots = new ConcurrentHashMap<>();
    private final Set<String> refused = ConcurrentHashMap.newKeySet();   // 回过停用的号，deregister 不清
    private final ScheduledExecutorService timer = Executors.newSingleThreadScheduledExecutor();
    Membership(CenterClient center, LeaseTimes times, BooleanSupplier healthy) {
        this.center = center; this.times = times; this.healthy = healthy;
    }
    public void register(Entry e) throws Exception {
        Slot s = slots.computeIfAbsent(e.id(), k -> new Slot(e));
        synchronized (s) {
            // 规则 3、4：补登记走这里；回过停用的号先用续约打听，还停着就不发登记
            Renewal r = refused.contains(e.id()) ? send(s, false) : Renewal.UNKNOWN;
            if (r == Renewal.OK || r == Renewal.UNKNOWN) r = send(s, true);
            // 规则 4：停用单独报出来，和连不上分开
            if (r == Renewal.DISABLED) { refused.add(e.id()); throw new Rejected("总部已停用 " + e.id()); }
            if (r != Renewal.OK) throw new IOException("登记没成功: " + r);
            refused.remove(e.id());
        }
    }
    public void startHeartbeat(String id) {
        Slot s = slots.get(id);
        synchronized (s) {
            s.stopped = false;
            if (s.task != null) s.task.cancel(false);
            long ms = times.beat().toMillis();
            s.task = timer.scheduleAtFixedRate(() -> beat(s), ms, ms, TimeUnit.MILLISECONDS);
        }
    }
    private void beat(Slot s) {
        synchronized (s) {
            if (s.stopped) return;
            try {
                // 规则 5：不健康就不续，留下记录
                if (!healthy.getAsBoolean()) { System.err.println("不健康，本轮不续约 " + s.entry.id()); return; }
                Renewal r = send(s, false);
                // 规则 4：不认识就马上重新登记（规则 3：发“登记”，不是“续约”）；停用和连不上都不登记
                if (r == Renewal.UNKNOWN && !s.stopped) r = send(s, true);
                if (r != Renewal.OK) System.err.println("续约结果 " + r + " " + s.entry.id());
            } catch (Throwable e) {
                // 规则 5：定时任务不能停
                System.err.println("续约出错，下一轮再试 " + e);
            }
        }
    }
    private Renewal send(Slot s, boolean register) {
        long sentAt = System.nanoTime();
        Renewal r;
        try {
            r = within(() -> register ? center.register(s.entry, s.session) : center.renew(s.entry.id()));
        } catch (Exception e) {
            if (e instanceof InterruptedException) Thread.currentThread().interrupt();
            // 规则 4：连不上不改“在不在名单上”
            System.err.println("连不上总部 " + e);
            return Renewal.UNREACHABLE;
        }
        if (r == Renewal.OK) s.okAtNanos = sentAt;
        s.listed = r == Renewal.OK;
        return r;
    }
    private <T> T within(Callable<T> call) throws Exception {
        FutureTask<T> f = new FutureTask<>(call);
        Thread.ofVirtual().start(f);
        // 规则 1：到时限就不等了（远程客户端自己也应配超时）
        try { return f.get(times.timeout().toMillis(), TimeUnit.MILLISECONDS); }
        finally { f.cancel(true); }
    }
    boolean trusted(String id) {             // 不加锁，业务线程随时可问
        Slot s = slots.get(id);
        // 规则 8：太久没续上，就当自己已经被摘了
        return s != null && s.listed
                && System.nanoTime() - s.okAtNanos < times.ttl().minus(times.timeout()).toNanos();
    }
    public void stopHeartbeat(String id) {
        Slot s = slots.get(id);
        if (s == null) return;
        s.stopped = true;                    // 先打标记：在途的那一轮不再补发登记
        // 规则 6：和 beat 同一把锁，拿到锁时在途的那次已结束
        synchronized (s) { if (s.task != null) s.task.cancel(false); }
    }
    public void deregister(String id) throws Exception {
        Slot s = slots.remove(id);           // 之后 trusted 立刻为假
        if (s == null) return;               // 本进程没登记过
        within(() -> { center.deregister(id, s.session); return null; });
    }
    public void close() { timer.shutdown(); }
}

final class ReconNode {                      // 续约这一侧的装配和调用方
    static Membership join(CenterClient center, BooleanSupplier healthy, Runnable pullOneBatch) {
        LeaseTimes times = new LeaseTimes(Duration.ofSeconds(90), Duration.ofSeconds(30), Duration.ofSeconds(5));
        Membership membership = new Membership(center, times, healthy);
        Executors.newSingleThreadScheduledExecutor(Thread.ofPlatform().daemon().factory())
                .scheduleWithFixedDelay(() -> {
                    try {
                        // 规则 8：领总部派的批次前先问；本地业务不用问
                        if (membership.trusted("recon-017")) pullOneBatch.run();
                    } catch (Throwable e) { System.err.println("领批次出错 " + e); }
                }, 1, 1, TimeUnit.SECONDS);
        return membership;                   // 交给 S15 页的 Presence
    }
}
```

两页的三块骨架拼在一起用临时程序跑过（时间缩到毫秒级）：正常登记和续约、中心丢记录后重登、过期后重登、停用后不回来和解除后回来、停用的号启动失败、续约挂住到时限返回且定时不停、不健康到期被摘、断网时节点先于中心停手、首次登记失败后两种参数、登记重试中途停机、迟到的登记被拒、停机和续约撞在一起不再写回、部件起到一半失败、停部件抛错不挡后面的、下线次序、时间配错起不来、规则 3 的另一种停用选择、`ReconNode.join` 和 `Dispatcher` 接上；改过以后又跑了：上面的装配、首次没登记上后定时发登记、补登记时被停用后只续约和解除后回来、被摘重登沿用会话号、注销前后到达的迟到登记、不开端口的装配在中心不通时不退出、表里能省的几块删掉后编译。没跑：S15 页的 `PaymentCallbackApp.run`、停机时的中断。

### 边界情况

- 空输入或 null：节点号、地址来自配置，缺了应在装配处拦下，骨架没有处理。
- 重复或重入：同一节点号再次登记直接覆盖；两个进程用同一个号会互相顶替（续约只带节点号，分不出是谁），号要唯一。
- 并发：中心的操作同一把锁；节点这边续约和停续约同一把锁，停机最多多等在途的一个调用时限，再加注销的一个（S15 页的 `unregister` 就传两倍时限）；撞上停用过的号补登记（先续约、再登记）可能多等一个。续约任务只有一个线程，登记号很多时要加线程，否则一个慢的拖住全部。
- 失败或结果不明：超时按连不上，下一轮再发；登记、续约、注销都要可重复做。超时的登记在注销之后才到达中心的，因会话已作废被拒。注销没送到中心时它会被收下，记录靠过期清掉；它若晚于补登记成功才到，记录被改回旧会话号，本进程下线时摘不掉，同样靠过期。作废会话号骨架没有清理，保留时间超过请求最长迟到时间即可，并和停用名单一样要持久化。
- 取值：失效期限 90 秒、间隔 30 秒、时限 5 秒、清扫 5 秒都是示意值。期限按能忍受多久才发现节点死了定，要盖过网络抖动和长暂停。
- 停用：运行中被停用的节点不退出，只是 `trusted` 为假、不再上名单；启动时被停用则起不来，解除后要重启（另一种做法见规则 3）。从没登记上、补登记时才发现停用的，每轮发一次续约和一次撤销（中心每轮多记一个作废会话号）；几处登记里停了一处，整批撤掉（S15 页规则 2）。
- 停机时手上的批次：领批次的定时不在 `Presence` 的部件清单里，停机不等手上那一批就关库、退进程（S15 页规则 4 要求等）。要等就把它包成一个 `Part`（停收时停定时，`awaitIdle` 等当前批），排在它用到的部件后面。
- 凭据类租约续不动时要换一份新的并通知使用方：骨架没有处理。
- 时间上限：`trusted` 只在领活前问，长任务中途要自己再问；期间可能已被摘掉、活改派给别人，不能重做的写入要能去重。
- 长时间运行和多实例：登记表在内存里，中心重启后节点续约拿到「不认识」，自动重登；停用名单要持久化；中心判过期用墙钟，只能让对时服务渐进校正，不能跳变；多个中心要共享存储。

### 和规格卡不一样的地方

- 这几个框架只写续约一侧。调度中心那一半听规格卡。
- Consul 心跳的重新登记缺省关。听本页规则 4：默认就补登记；要让运维能手工摘除节点的，用中心的停用名单，不靠关掉补登记。
- 规格卡没讲续约方自己停手。照本页规则 8（规格卡第 5 节「选主或分布式锁」有同样要求）。
