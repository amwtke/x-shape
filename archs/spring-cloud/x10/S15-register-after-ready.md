# 能接请求了才登记，下线先注销（AbstractAutoServiceRegistration）

[← 返回](README.md) · [规格卡](../../../shapes/S15-two-phase-lifecycle.md) · 实例 [`Z01-08`](cases/Z01-08.md)，部分 · [`Z21-01`](cases/Z21-01.md)，部分 · [直接看「照着写」](#照着写)

## 什么时候照它写

服务要让别的进程能找到它：往注册中心、路由目录、值班表写一条「我在这里，可以叫我」。
业务例子：支付回调服务起好端口后才登记到目录，网关据此转发；发版时先从目录撤下，再停端口。
别用：只有本进程内部的几样部件要按次序起停，看 [对外入口最后开、最先关](../../spring-boot/x10/S15-start-last-stop-first.md)；停机时怎么等在途请求，看 [发布时老请求别断](../../spring-boot/x10/S15-graceful-shutdown.md)。本页讲什么时候露面、撤下时先撤露面；关心成对的启停顺序看 [`../x5/P01-register-run-deregister.md`](../x5/P01-register-run-deregister.md)。
登记以后还要定时续约、被摘了要重新登记的：两页的代码怎么拼成从启动到下线的整条线，看 [登记后定时续约 · 一起用时](../x16/S37-register-and-renew.md#一起用时)。

## 框架固定的流程

Web 服务器就绪事件带来实际端口（管理端口那次忽略），然后才 `start`。

<!-- src: spring-cloud-commons/spring-cloud-commons/src/main/java/org/springframework/cloud/client/serviceregistry/AbstractAutoServiceRegistration.java:114-124 -->
```java
@Override
public void onApplicationEvent(WebServerInitializedEvent event) {
	ApplicationContext context = event.getApplicationContext();
	if (context instanceof ConfigurableWebServerApplicationContext configurableWebServerApplicationContext) {
		if ("management".equals(configurableWebServerApplicationContext.getServerNamespace())) {
			return;
		}
	}
	this.port.compareAndSet(0, event.getWebServer().getPort());
	this.start();
}
```

`start`：发事件、跑钩子、`register`，需要时再登记管理端口那一份，全部做完才置 `running`。任何一步抛异常直接向外抛。

<!-- src: spring-cloud-commons/spring-cloud-commons/src/main/java/org/springframework/cloud/client/serviceregistry/AbstractAutoServiceRegistration.java:140-171 -->
```java
public void start() {
	if (!isEnabled()) {
		if (logger.isDebugEnabled()) {
			logger.debug("Discovery Lifecycle disabled. Not starting");
		}
		return;
	}

	// only initialize if nonSecurePort is greater than 0 and it isn't already running
	// because of containerPortInitializer below
	if (!this.running.get()) {
		this.context.publishEvent(new InstancePreRegisteredEvent(this, getRegistration()));
		registrationLifecycles.forEach(
				registrationLifecycle -> registrationLifecycle.postProcessBeforeStartRegister(getRegistration()));
		register();
		this.registrationLifecycles.forEach(
				registrationLifecycle -> registrationLifecycle.postProcessAfterStartRegister(getRegistration()));
		if (shouldRegisterManagement()) {
			this.registrationManagementLifecycles
				.forEach(registrationManagementLifecycle -> registrationManagementLifecycle
					.postProcessBeforeStartRegisterManagement(getManagementRegistration()));
			this.registerManagement();
			registrationManagementLifecycles
				.forEach(registrationManagementLifecycle -> registrationManagementLifecycle
					.postProcessAfterStartRegisterManagement(getManagementRegistration()));

		}
		this.context.publishEvent(new InstanceRegisteredEvent<>(this, getConfiguration()));
		this.running.compareAndSet(false, true);
	}

}
```

Consul 的登记：失败时只有开了它自己的 `failFast`（Consul 缺省开）才抛出，关掉就记一条警告继续往下走，之后状态照样算「已登记」。

<!-- src: spring-cloud-consul/spring-cloud-consul-discovery/src/main/java/org/springframework/cloud/consul/serviceregistry/ConsulServiceRegistry.java:62-80 -->
```java
public void register(ConsulRegistration reg) {
	log.info("Registering service with consul: " + reg.getService());
	try {
		this.client.agentServiceRegister(this.properties.getAclToken(), reg.getService());
	}
	catch (RuntimeException e) {
		if (this.properties.isFailFast()) {
			log.error("Error registering service with consul: " + reg.getService(), e);
			ReflectionUtils.rethrowRuntimeException(e);
		}
		log.warn("Failfast is false. Error registering service with consul: " + reg.getService(), e);
	}

	NewService service = reg.getService();
	if (this.heartbeatProperties.isEnabled() && this.ttlScheduler != null && service.getCheck() != null
			&& service.getCheck().getTtl() != null) {
		this.ttlScheduler.add(service);
	}
}
```

撤下：先把 `running` 换成假（重复调用只有一次生效），再注销。入口是 `@PreDestroy`，本类不等在途请求，也不等调用方看到。Consul 的注销先停 TTL 心跳再撤实例。

<!-- src: spring-cloud-commons/spring-cloud-commons/src/main/java/org/springframework/cloud/client/serviceregistry/AbstractAutoServiceRegistration.java:292-311 -->
```java
public void stop() {
	if (this.getRunning().compareAndSet(true, false) && isEnabled()) {

		this.registrationLifecycles.forEach(
				registrationLifecycle -> registrationLifecycle.postProcessBeforeStopRegister(getRegistration()));
		deregister();
		this.registrationLifecycles.forEach(
				registrationLifecycle -> registrationLifecycle.postProcessAfterStopRegister(getRegistration()));
		if (shouldRegisterManagement()) {
			this.registrationManagementLifecycles
				.forEach(registrationManagementLifecycle -> registrationManagementLifecycle
					.postProcessBeforeStopRegisterManagement(getManagementRegistration()));
			deregisterManagement();
			this.registrationManagementLifecycles
				.forEach(registrationManagementLifecycle -> registrationManagementLifecycle
					.postProcessAfterStopRegisterManagement(getManagementRegistration()));
		}
		this.serviceRegistry.close();
	}
}
```

Eureka 不继承这个基类。它的「摘牌」是把状态改成 `DOWN`，上下文关闭时触发（`ContextClosedEvent`，生命周期的 `stop` 也会调到）；请求发给服务端是客户端库后台做的事。

<!-- src: spring-cloud-netflix/spring-cloud-netflix-eureka-client/src/main/java/org/springframework/cloud/netflix/eureka/serviceregistry/EurekaServiceRegistry.java:87-101 -->
```java
public void deregister(EurekaRegistration reg) {
	if (reg.getApplicationInfoManager().getInfo() != null) {

		if (log.isInfoEnabled()) {
			log.info("Unregistering application " + reg.getApplicationInfoManager().getInfo().getAppName()
					+ " with eureka with status DOWN");
		}

		reg.getApplicationInfoManager().setInstanceStatus(InstanceInfo.InstanceStatus.DOWN);

		// shutdown of eureka client should happen with EurekaRegistration.close()
		// auto registration will create a bean which will be properly disposed
		// manual registrations will need to call close()
	}
}
```

## 实现者写什么

继承基类，交出登记内容和开关（`getRegistration`、`getManagementRegistration`、`getConfiguration`、`isEnabled`），或给 `ServiceRegistry` 换一个实现；登记、注销前后可挂钩子。

## 写错了谁来拦

几乎没有人拦。容器里没有自动登记的 bean 时，只有开了 `spring.cloud.service-registry.auto-registration.fail-fast`（缺省关）才启动失败。其余是约定：

- 开关关着时 `start` 直接返回，只在 debug 级别留一行，服务看起来正常但没人找得到。
- 注销之后调用方手里可能还缓存着旧地址，多久看不到由注册中心和调用方决定。
- 钩子抛异常，后面的登记步骤全跳过。

## 照着写

### 规则

1. 能干活了才登记：开端口的等端口能接请求，端口用实际监听到的值；不开端口的（终端、拉任务的进程）等要用的部件全起好。部件按依赖顺序起，一个起不来，已起的倒着停掉，不登记。检查：让第二个部件启动抛错，第一个被关掉，登记一次没调。
2. 有几处登记就记下哪几处成功；任一步失败，把已成功的撤掉再抛出。检查：让第二处登记抛错，第一处被注销。
3. 首次登记是显式的一步：失败隔一会儿重试，有总时限；到时限按启动参数决定停止启动，或继续跑并告警、稍后补登记。被对方拒绝（停用）不重试，停止启动（这是本页的选择，另一种见 [续约页规则 3](../x16/S37-register-and-renew.md#规则)）。不许只记日志当成功。补登记发的是「登记」不是续约；停用过的号怎么办由 `Registry` 实现管（[续约页规则 4](../x16/S37-register-and-renew.md#规则)）。检查：注册中心不通时两种参数各跑一次；继续跑时 `registered()` 为假。
4. 下线次序固定：停心跳 → 注销 → 等调用方看到 → 停收 → 限时等在途 → 释放资源。不要只靠销毁回调触发（它一般在生命周期组件停完之后才跑，推断）。没有调用方来连的节点，「停收」指不再开新单、不再拉新活，「在途」指手上那一单。检查：注销发生在停收之前。
5. 等调用方看到的时长要大于对方刷新地址列表的周期；停心跳和注销的最长用时、这段等待、等在途三者之和要小于平台的强杀宽限。只往外连的节点（如收银终端）看注销后还有没有人能把活塞给它：对方缓存名单、经它建的长连接或专属队列派活的，照上面填派发方的刷新周期，等的时候照常处理；名单只用来报活，或活由它自己拉、拉之前问「我还在名单上吗」的，刷新周期和等传播都填 0（还没领走的活由派发方改派）。刷新周期只要大于 0，等传播就不能省。检查：启动时校验；填 0 能起，刷新 5 秒、等待 0 起不来。
6. 某一处注销、某个部件停收或关闭时抛错（含 `Error`）只记日志，其余照撤照停。检查：注销和第一个部件的停收抛错时，其余部件仍停收并关闭。
7. 停两次只做一次；停过的不再登记。检查：停后调 `start` 抛异常。
8. 调用方要能容忍拿到刚下线的地址：连不上就换一个实例重试，写操作带幂等键。检查：调用方代码有换实例重试。（不在骨架里）

### 骨架

示意，Java 21。跑过哪些见骨架后面那一句。续约、重新登记、停用藏在 `Registry` 的实现里，写法见 [一起用时](../x16/S37-register-and-renew.md#一起用时)。

骨架分几块，哪些能省：

| 块（类名） | 管哪几条规则 | 能不能省 |
|---|---|---|
| `Presence` | 1 到 7 | 不能；只登记一处时清单里放一个，代码不改 |
| `Presence.repair` | 3 的补登记 | 启动参数固定选「起不来」时省（连同定时调它的那行） |
| `Entry`、`Rejected`、`Registry`、`Part` | 接口 | 不能；和续约页拼时重名的留一份 |
| `Server` | 1 的实际端口 | 不开端口时省（`PaymentCallbackApp` 一起换掉） |
| `PaymentCallbackApp` | 装配示例 | 换成自己的装配时省 |

<!-- skel -->
```java
import java.time.Duration;
import java.util.*;
import java.util.concurrent.*;
import java.util.function.Supplier;
record Entry(String id, String service, String address) { }
final class Rejected extends Exception { Rejected(String m) { super(m); } }   // 被对方停用
interface Registry {
    void register(Entry e) throws Exception; void deregister(String id) throws Exception;
    void startHeartbeat(String id);
    void stopHeartbeat(String id);               // 返回时，在跑的那一次心跳已经结束
}

interface Part {                                  // 端口、本地库、打印机、支付模块
    void start() throws Exception;                // 返回时已经可用；失败时自己收拾干净
    default void stopAccepting() { }
    default boolean awaitIdle(Duration limit) throws InterruptedException { return true; }
    void close();
}
interface Server extends Part { int port(); }     // start 返回后是实际监听端口

final class Presence {
    private final Registry registry;
    private final List<Part> parts;               // 按依赖顺序
    private final Supplier<List<Entry>> entries;  // 部件都起好后才取
    private final Duration retryEvery, joinWithin, propagate, drain;
    private final boolean failFast;
    private final Deque<Part> running = new ArrayDeque<>();
    private final Deque<String> done = new ArrayDeque<>();
    private List<Entry> wanted;
    private boolean started, stopped;

    Presence(Registry registry, List<Part> parts, Supplier<List<Entry>> entries, boolean failFast,
             Duration retryEvery, Duration joinWithin,
             Duration refresh, Duration propagate, Duration unregister, Duration drain, Duration grace) {
        // 规则 5：有人缓存名单时等传播要长过刷新周期，没有（refresh 填 0）才可以不等；三段之和小于平台宽限
        boolean enough = refresh.isZero() ? !propagate.isNegative() : propagate.compareTo(refresh) > 0;
        if (refresh.isNegative() || !enough) throw new IllegalArgumentException("等传播的时间不够对方刷新一次");
        if (unregister.plus(propagate).plus(drain).compareTo(grace) >= 0) throw new IllegalArgumentException("停机总时长超过平台宽限");
        this.registry = registry; this.parts = List.copyOf(parts); this.entries = entries;
        this.failFast = failFast; this.retryEvery = retryEvery; this.joinWithin = joinWithin;
        this.propagate = propagate; this.drain = drain;
    }

    synchronized void start() throws Exception {
        // 规则 7：停过就不再登记
        if (stopped) throw new IllegalStateException("已下线，不能再启动");
        if (started) return;
        try {
            // 规则 1：全部起好才往下走
            for (Part p : parts) { p.start(); running.push(p); }
            wanted = List.copyOf(entries.get());
            if (wanted.isEmpty()) throw new IllegalArgumentException("没有要登记的服务名");
        } catch (Throwable ex) {                  // Error 也要收拾
            stopped = true;
            closeParts();                          // 规则 1：倒着停，不登记
            throw ex;
        }
        started = true;
        long deadline = System.nanoTime() + joinWithin.toNanos();
        // 规则 3：首次登记显式做，重试到总时限
        while (!stopped) {
            try { registerAll(); return; }
            catch (Rejected ex) { stop(); throw ex; }
            catch (Exception ex) {
                if (System.nanoTime() >= deadline) {
                    if (failFast) { stop(); throw ex; }
                    System.err.println("ERROR 登记失败，服务在跑但没人找得到，稍后补登记: " + ex);
                    return;
                }
                wait(retryEvery.toMillis());       // 放开锁，停机能插进来
            }
        }
    }
    // 规则 3：调用方定时调，发的是登记（停用过的号由 Registry 实现改用续约打听）；不往外抛，免得定时任务停掉
    synchronized void repair() {
        if (stopped || !started || registered()) return;
        try { registerAll(); }
        catch (Throwable ex) { System.err.println("ERROR 补登记失败: " + ex); }
    }
    private void registerAll() throws Exception {
        try {
            for (Entry e : wanted) {
                // 规则 2：先记下再登记；抛错时不知道对方写没写，也要撤一次
                done.push(e.id());
                registry.register(e);
                registry.startHeartbeat(e.id());
            }
        } catch (Throwable ex) {
            withdraw();                            // 规则 2：撤掉已登记的
            throw ex;
        }
    }
    synchronized boolean registered() { return wanted != null && done.size() == wanted.size(); }
    synchronized void stop() {
        // 规则 7：只做一次
        if (stopped) return;
        stopped = true;                            // 没启动过也记下，之后不许再启动
        if (!started) return;
        // 规则 4：先停心跳和注销，再等传播，再停收，再等在途，最后释放
        withdraw();
        boolean interrupted = false;
        try { Thread.sleep(propagate); }           // 规则 5：还在接活，旧地址的请求照常处理
        catch (InterruptedException ex) { interrupted = true; }
        for (Part p : running) {                   // 规则 6：一个出错不挡其余
            try { p.stopAccepting(); }
            catch (Throwable ex) { System.err.println("停收失败: " + ex); }
        }
        long end = System.nanoTime() + drain.toNanos();
        for (Part p : running) {
            try {
                if (!interrupted && !p.awaitIdle(Duration.ofNanos(Math.max(0, end - System.nanoTime()))))
                    System.err.println("到时限仍有在途请求");
            } catch (InterruptedException ex) { interrupted = true; }
            catch (Throwable ex) { System.err.println("等在途出错: " + ex); }
        }
        closeParts();
        if (interrupted) Thread.currentThread().interrupt();
    }
    private void withdraw() {
        while (!done.isEmpty()) {
            String id = done.pop();
            // 规则 6：一处出错不挡其余
            try {
                registry.stopHeartbeat(id);        // 规则 4：心跳先停，免得又把自己写回去
                registry.deregister(id);
            } catch (Throwable ex) {
                System.err.println("注销失败，靠注册中心过期清理: " + id + " " + ex);
            }
        }
    }
    private void closeParts() {
        while (!running.isEmpty()) {
            // 规则 6：一个停不掉不挡其余
            try { running.pop().close(); }
            catch (Throwable ex) { System.err.println("停部件失败: " + ex); }
        }
    }
}
final class PaymentCallbackApp {
    static void run(Registry registry, Part db, Server server) throws Exception {
        Presence presence = new Presence(registry, List.of(db, server),
                () -> List.of(new Entry("pay-callback@10.0.0.8:" + server.port(), "pay-callback",
                        "10.0.0.8:" + server.port())),
                false, Duration.ofSeconds(2), Duration.ofSeconds(30),
                Duration.ofSeconds(5), Duration.ofSeconds(10),     // 对方刷新周期、等传播
                Duration.ofSeconds(10), Duration.ofSeconds(20), Duration.ofSeconds(45));   // 注销、等在途、宽限
        Runtime.getRuntime().addShutdownHook(new Thread(presence::stop));
        presence.start();
        Executors.newSingleThreadScheduledExecutor(Thread.ofPlatform().daemon().factory())
                .scheduleWithFixedDelay(presence::repair, 10, 10, TimeUnit.SECONDS);
    }
}
```

用临时程序跑过（时间缩到毫秒级）：正常启停的次序、第二个部件起不来、第二处登记失败撤第一处、首次登记失败的两种参数和 `repair` 补上、被拒不重试、重试中途停机、注销和停部件抛错照常停、部件启动抛 `Error` 时已起的关掉、时间配错起不来；和续约页的 `Membership` 拼在一起也跑过，含刷新周期和等传播都填 0 的下线、几种配错起不来。没跑：`PaymentCallbackApp.run`、停机时的中断。

### 边界情况

- 空输入或 null：服务名清单为空，启动时抛异常并关掉部件；地址由装配处保证。
- 重复或重入：`start`、`stop` 第二次什么都不做。
- 并发：启停同一把锁，重试的间隙放开，停机能插进来。停机要等几十秒，期间 `registered()` 会阻塞，健康检查别调它。
- 失败或结果不明：登记抛错时对方可能已写入，所以照样注销；注销要能接受「本来就没有」。
- 上限：登记有总时限（单次调用的时限由 `Registry` 实现保证）；传播时长和对方刷新周期比过，注销、传播、在途三段之和和宽限比过。注销时长按名字个数算总数；停机撞上正在进行的登记，还要等那次 `register` 返回（一般一个调用时限；续约页里停用过的号先续约后登记，最多两个）。
- 长时间运行：启动时没登记上的由 `repair` 补；登记成功之后注册中心重启把它丢了，由心跳处理：续约回「不认识」就重新登记，见 [续约页规则 4](../x16/S37-register-and-renew.md#规则)。

### 和规格卡不一样的地方

- 规格卡的撤下是本进程里摘掉查找入口，立刻生效。这里的「牌」在别的进程缓存着，只能多等一会儿，业务代码照本页，理由是没有办法确认对方已经看到。
- 规格卡要求引用清零才拆。跨进程没有计数，骨架只在本机限时等在途；到点照样关。
