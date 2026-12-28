# 等别的服务能用了再继续（`ServiceReadinessChecks`）

[← 返回](README.md) · [规格卡](../../../shapes/S14-deferred-readiness.md) · 实例 [`Z07-08`](cases/Z07-08.md)，部分；[`Z07-05`](cases/Z07-05.md)，贴合；[`Z07-07`](../x5/cases/Z07-07.md)，部分

## 什么时候照它写

应用要等数据库、消息队列、支付网关模拟器能接请求了才往下走。进程起来了不等于能用，要探测、隔一会儿再试，并且不能无限等。本地开发和测试时，有些依赖是应用自己拉起来的，退出时也要自己停。
什么时候别用：依赖都在本进程、只需排先后，见 [按依赖排先后](../../spring/x2/S14-depends-on.md)，那一页不等就绪。运行中依赖挂了要处理，用健康检查和重试，不靠启动时这一次等待。

## 框架固定的流程

整批探一遍，全过就返回；否则看总期限，没到就睡 1 秒整批重来。到期抛错，带上每个没好的服务和原因。

<!-- src: core/spring-boot-docker-compose/src/main/java/org/springframework/boot/docker/compose/lifecycle/ServiceReadinessChecks.java:62-96 -->
```java
void waitUntilReady(List<RunningService> runningServices) {
	Duration timeout = this.properties.getTimeout();
	Instant start = this.clock.instant();
	while (true) {
		List<ServiceNotReadyException> exceptions = check(runningServices);
		if (exceptions.isEmpty()) {
			return;
		}
		Duration elapsed = Duration.between(start, this.clock.instant());
		if (elapsed.compareTo(timeout) > 0) {
			throw new ReadinessTimeoutException(timeout, exceptions);
		}
		this.sleep.accept(SLEEP_BETWEEN_READINESS_TRIES);
	}
}

private List<ServiceNotReadyException> check(List<RunningService> runningServices) {
	List<ServiceNotReadyException> exceptions = null;
	for (RunningService service : runningServices) {
		if (isDisabled(service)) {
			continue;
		}
		logger.trace(LogMessage.format("Checking readiness of service '%s'", service));
		try {
			this.check.check(service);
			logger.trace(LogMessage.format("Service '%s' is ready", service));
		}
		catch (ServiceNotReadyException ex) {
			logger.trace(LogMessage.format("Service '%s' is not ready", service), ex);
			exceptions = (exceptions != null) ? exceptions : new ArrayList<>();
			exceptions.add(ex);
		}
	}
	return (exceptions != null) ? exceptions : Collections.emptyList();
}
```

内置的探法只有 TCP（`TcpConnectServiceReadinessCheck`）：连上后读一下，立即断开算没好，读超时算好了。

拉起依赖时：默认只要有服务在跑就整个不执行启动命令。只有本次启动了、且允许停时，才登记停止动作。

<!-- src: core/spring-boot-docker-compose/src/main/java/org/springframework/boot/docker/compose/lifecycle/DockerComposeLifecycleManager.java:115-137 -->
```java
if (lifecycleManagement.shouldStart()) {
	Skip skip = this.properties.getStart().getSkip();
	if (skip.shouldSkip(runningServices)) {
		logger.info(skip.getLogMessage());
	}
	else {
		try {
			start.getCommand().applyTo(dockerCompose, start.getLogLevel(), start.getArguments());
		}
		catch (RuntimeException ex) {
			logDockerComposeLogs(dockerCompose, start);
			throw ex;
		}
		runningServices = dockerCompose.getRunningServices();
		if (wait == Wait.ONLY_IF_STARTED) {
			wait = Wait.ALWAYS;
		}
		if (lifecycleManagement.shouldStop()) {
			this.shutdownHandlers
				.add(() -> stop.getCommand().applyTo(dockerCompose, stop.getTimeout(), stop.getArguments()));
		}
	}
}
```

## 实现者写什么

用属性定总期限、单次连接和读超时、何时等；给服务打标签可跳过检查。测试容器则只要声明成 bean，框架在第一个建好时把全部取成一批来启动。缺省是一个个顺序启动，Boot 不看容器声明的依赖；把 `spring.testcontainers.beans.startup` 设成 `parallel` 才按依赖并行启动。

<!-- src: core/spring-boot-testcontainers/src/main/java/org/springframework/boot/testcontainers/lifecycle/TestcontainersLifecycleBeanPostProcessor.java:91-105 -->
```java
private void initializeStartables(Startable startableBean, String startableBeanName) {
	logger.trace(LogMessage.format("Initializing startables"));
	List<String> beanNames = new ArrayList<>(getBeanNames(Startable.class));
	beanNames.remove(startableBeanName);
	List<Object> beans = getBeans(beanNames);
	if (beans == null) {
		logger.trace(LogMessage.format("Failed to obtain startables %s", beanNames));
		this.startables.set(Startables.UNSTARTED);
		return;
	}
	beanNames.add(startableBeanName);
	beans.add(startableBean);
	logger.trace(LogMessage.format("Starting startables %s", beanNames));
	start(beans);
	this.startables.set(Startables.STARTED);
```

有一个还在创建中时，退回「没启动」，下一个建好时再试。关闭时，标了复用且环境支持复用的容器不停。

## 写错了谁来拦

启动失败、就绪超时都让应用启动失败。找不到 compose 文件报错；文件里没有服务只告警。

要留意的：

- 只在每轮结束后查总期限，单轮又是一个个串行探，实际耗时会超过设的值。
- 端口通了不代表库表建好、账号可用。需要时自己写业务级探测（如 `select 1`）。
- 打了跳过标签的服务不探，也不提示。
- 缺省的「有在跑就跳过启动」是整批的：原来只起了一部分时，缺的那些既不拉也不探。改成从不跳过（`start.skip=never`）后，原来就在跑的也会被登记，退出时停掉。
- 启动命令做到一半失败，可能留下起了一部分的东西（通用情形）。自己写时，发启动命令之前就记账。

## 照着写

### 规则

1. 「就绪」用业务能验证的探测，不用「进程在」。探测自带连接和读超时。检查：端口开着但登录失败时判为没好。
2. 每个依赖各探各的、各自隔一会儿再试，共用一个总期限；上一次探测没回来，不起新的。检查：一个卡死、另一个 0.3 秒后好，到期名单里只有卡死的那个。
3. 到期列出每个没好的和原因，分清失败、没回来、还没探完；日志带异常类名、消息、原堆栈，口令按常见写法遮掉。检查：有名字、有堆栈、搜不到口令。
4. 只停自己拉起来的；原来就在跑的不停。检查：先起好一个，退出后它还在。
5. 谁打开谁登记：打开连接、拉起依赖之前先记账，任何失败按反序全关。检查：就绪超时后，连接关了、拉起的停了。
6. 每个关闭各有时限，超时或抛错记下名字接着关。检查：让一个 `close` 睡死、一个抛错，其余照关。
7. 清单为空、重名、跳过了不存在的名字，启动报错；跳过要打日志。检查：放两个同名的，启动抛错。
8. 停机钩子最先挂，收到信号打断等待、倒序关；启动失败收尾后以非 0 退出，钩子里不调 `System.exit`（会死锁）。检查：等依赖时发 SIGTERM，连接已关；留个非守护线程让启动失败，进程照样退出。

### 骨架

示意，已编译；另写测试跑过（Java 21）。`Readiness.await` 只管等和报，打开的东西交给传进来的 `Owner` 记账、关闭；分隔线以下是单独用时的账本和入口。只想探端口时，`probe` 里用带超时的 `Socket.connect`，连上返回 null；这只证明端口通。

<!-- skel -->
```java
import java.io.*; import java.time.*;
import java.util.*; import java.util.concurrent.*;
interface Dependency extends AutoCloseable {
    String name();
    default boolean managed() { return false; }              // 真：没在跑时由本应用拉起
    default boolean running() { return true; }               // 不要留下打开的东西
    default void start() throws Exception {}
    default void stop() throws Exception {}                  // 要能对半成品调
    /** 规则 1：业务级探测，自带连接和读超时。好了返回 null，否则返回原因。 */
    String probe() throws Exception;
    default void close() throws Exception {}                 // 关探测留着的连接，没连上时也能调
}
interface Owner { void own(String name, AutoCloseable r); }  // 登记处；停机中来登记的，当场关掉并抛错（规则 5）
final class ReadyLog {   // 兜底，只认常见写法，见边界情况「遮盖」
    static String mask(String s) {
        return s.replaceAll("://[^\\s\"']*@", "://***@").replaceAll("(?i)(authorization(?:\\\\*[\"'])?[ \t]*[:=][ \t]*)[^\\r\\n]+", "$1***")
                .replaceAll("(?i)((?:password|passwd|pwd|secret|token|api[-_]?key|密码)(?:\\\\*[\"'])?[ \t]*[=:：][ \t]*)"
                        + "(\\\\+[\"'][^\"'\\\\]*+|\"(?:[^\"\\\\\\r\\n]|\\\\.)*+\"|'[^'\\r\\n]*+'|\\{[^}\\r\\n]*+\\}|[^&;,\\s\"'}]++)", "$1***");
    }
    static void error(String what, Throwable e) {            // 类名、消息、原堆栈都打
        StringWriter w = new StringWriter();  if (e != null) e.printStackTrace(new PrintWriter(w));
        System.err.println(mask(what + "\n" + w));
    }
}
final class Readiness {
    private record Status(String lastWhy, long probingSince) {}   // probingSince 为 0：没有在途探测
    /** 都好了就返回，否则抛异常。deadline 是 System.nanoTime() 上的时刻。打开过什么都记到 owner 里，这里不关。 */
    static void await(List<Dependency> list, Set<String> skip, long deadline, Duration interval, Owner owner) {
        Set<String> names = new HashSet<>();
        for (Dependency d : list)                            // 规则 7
            if (!names.add(d.name())) throw new IllegalStateException("依赖重名: " + d.name());
        if (list.isEmpty() || !names.containsAll(skip)) throw new IllegalStateException("清单为空，或跳过了不存在的依赖");
        Map<String, Status> pending = new ConcurrentHashMap<>();
        List<Dependency> todo = new ArrayList<>();
        for (Dependency d : list)
            if (skip.contains(d.name())) System.out.println("跳过依赖 " + d.name());   // 规则 7
            else { todo.add(d); pending.put(d.name(), new Status(null, 0)); }
        if (todo.isEmpty()) return;
        CompletableFuture<Void> done = new CompletableFuture<>();
        // 用平台线程：JDK 21 的虚拟线程卡在 synchronized 里会占住载体线程
        ExecutorService pool = Executors.newThreadPerTaskExecutor(Thread.ofPlatform().daemon().factory());
        try {
            for (Dependency d : todo) pool.execute(() -> watch(d, interval, owner, pending, done));   // 规则 2
            done.get(deadline - System.nanoTime(), TimeUnit.NANOSECONDS);
        } catch (TimeoutException e) {
            throw new IllegalStateException("依赖到期没就绪: " + report(pending));   // 规则 3
        } catch (ExecutionException e) {
            throw new IllegalStateException(e.getCause().getMessage(), e.getCause().getCause());
        } catch (InterruptedException e) {                   // 规则 8
            Thread.currentThread().interrupt();
            throw new IllegalStateException("等待依赖时被中断", e);
        } finally {
            pool.shutdownNow();
            boolean interrupted = Thread.interrupted();      // 尽量等探测退出，再让人关连接
            try { pool.awaitTermination(1, TimeUnit.SECONDS); } catch (InterruptedException e) { interrupted = true; }
            if (interrupted) Thread.currentThread().interrupt();
        }
    }
    private static void watch(Dependency d, Duration interval, Owner owner,
            Map<String, Status> pending, CompletableFuture<Void> done) {
        String name = d.name();
        try {
            if (d.managed() && !d.running()) {               // 规则 4：自己拉起的才记停止动作
                owner.own(name + " 的进程", d::stop);         // 规则 5：拉起前记账
                d.start();
            }
            owner.own(name, d);                              // 规则 5：打开连接前记账
            String last = null;
            while (true) {                                   // 规则 2：一个依赖一个循环，不会叠着探
                pending.put(name, new Status(last, System.nanoTime()));
                String why;
                Exception thrown = null;   // 在途超过 1 秒，report 才说「没回来」
                try { why = d.probe(); } catch (InterruptedException e) { return; }
                catch (Exception e) { thrown = e; why = ReadyLog.mask(e.toString()); }   // 规则 3
                if (why == null) break;
                why = ReadyLog.mask(why);
                if (!why.equals(last)) ReadyLog.error(name + " 没就绪: " + why, thrown);   // 原因变了才打
                last = why;
                pending.put(name, new Status(last, 0));
                Thread.sleep(interval);
            }
            pending.remove(name);
            if (pending.isEmpty()) done.complete(null);
        } catch (InterruptedException e) {                   // 收尾打断的，直接退出
        } catch (Throwable e) {
            done.completeExceptionally(new IllegalStateException("拉起或探测出错: " + name, e));
        }
    }
    private static Map<String, String> report(Map<String, Status> pending) {   // 规则 3
        long now = System.nanoTime();
        Map<String, String> out = new TreeMap<>();
        pending.forEach((name, s) -> {
            String last = s.lastWhy() == null ? "" : "，上一次: " + s.lastWhy();
            out.put(name, s.probingSince() != 0 && now - s.probingSince() >= 1_000_000_000L ? "探测一直没回来" + last
                    : s.lastWhy() != null ? "探测失败: " + s.lastWhy()
                    : s.probingSince() != 0 ? "还没探完" : "还没拉起来，没探过");
        });
        return out;
    }
}
// ---- 下面是单独用时的账本和入口。和启动任务那页一起用时，从这一行删到文件末尾。 ----
final class Ledger implements Owner, AutoCloseable {
    private record Held(String name, AutoCloseable resource) {}
    private final Deque<Held> held = new ArrayDeque<>();     // 用它自己当锁
    private boolean closing;
    public void own(String name, AutoCloseable r) {
        synchronized (held) { if (!closing) { held.push(new Held(name, r)); return; } }
        closeOne(new Held(name, r));
        throw new IllegalStateException("正在停机，不再打开: " + name);
    }
    @Override public synchronized void close() {             // 后来的调用方等先来的关完
        synchronized (held) { closing = true; }
        while (true) {                                       // 规则 5：倒序
            Held next; synchronized (held) { next = held.poll(); }
            if (next == null) return;
            closeOne(next);
        }
    }
    private static void closeOne(Held h) {                   // 规则 6：各有时限，失败记下接着关
        FutureTask<Void> task = new FutureTask<>(() -> { h.resource().close(); return null; });
        Thread.ofPlatform().daemon().start(task);
        try { task.get(5, TimeUnit.SECONDS); } catch (Exception e) { task.cancel(true); ReadyLog.error("关闭失败 " + h.name(), e); }
    }
}
final class WaitApp {                                        // 装配；then 是调用方：依赖全好了才开始的业务
    static void boot(List<Dependency> deps, Runnable then) {
        Ledger ledger = new Ledger();
        Thread main = Thread.currentThread();                // 规则 8：先挂钩子。钩子里不调 System.exit
        Runtime.getRuntime().addShutdownHook(new Thread(() -> { main.interrupt(); ledger.close(); }));
        try {
            Readiness.await(deps, Set.of(), System.nanoTime() + Duration.ofMinutes(1).toNanos(),
                    Duration.ofSeconds(1), ledger);
            then.run();
        } catch (Throwable e) {
            ReadyLog.error("启动失败", e);
            ledger.close();                                  // 规则 8：收尾做完，再以非 0 退出
            System.exit(1);
        }
    }
}
```

### 边界情况

- 空输入或 null：清单为空、跳过了不存在的名字都抛错；null 依赖直接空指针。
- 重复：重名抛错；`close` 重复调无害，后来的等先来的关完；探通过一次的不再复查（框架每轮整批重查）。
- 并发：两个进程同时启动、都看到没在跑时，都会记账，先退出的会停掉另一个在用的；共用的依赖设 `managed` 为假。
- 超时后结果不明：`await` 返回前最多等探测 1 秒。不理中断的探测线程（守护线程）留到进程结束，连接可能在关闭之后才建好。探测卡住时照样关它那个依赖：探测没有业务数据，关掉连接反而能让它解脱；业务任务没停下来才不关资源。`start` 不理中断时，可能在 `stop` 之后才起来，要可重复停或人工清理。
- 密码错这类不会自己好的：照样试到期限。要立刻退的做法见 [到期前反复问](../x16/S36-poll-until-deadline.md)。
- 遮盖是兜底，遮不住的不少：链接里带空格或引号的口令；不带引号、含 `&` `;` `,` 空格的值（露后半截）；`accessKey` 等名单以外的键名；没有 `=`、`:` 的（`-a 口令`）、值在下一行的、`账号/口令@`、裸写在句子里的。**探测和启动代码不要把口令放进异常。** 对外健康接口只答好没好，不带原因。
- 上限：关闭每项 5 秒，最坏是项数乘 5 秒，要小于平台的停机宽限。只在启动时等一次，运行中掉线不处理。拉起有先后要求的见 [按依赖排先后](../../spring/x2/S14-depends-on.md)。
- 停机：被信号打断时进程按信号退出（143）。启动失败时 `main` 调 `System.exit(1)`；若此时钩子正在跑，这次调用只是卡住等进程结束，钩子不等 `main`，不会互等；两事撞在一起时退出码是 1 或 143。钩子细节见 [退出钩子](../x5/S09-process-shutdown-hook.md)，入口和部件的停法见 [最后开、最先关](../x10/S15-start-last-stop-first.md)。`kill -9` 时什么都不会跑。

### 和规格卡不一样的地方

- 规格卡禁止睡眠轮询，要求返回「未就绪」挂起、依赖到了再重试。**这里照本页**：依赖在进程外、不会通知你、只在启动期等、有总期限。依赖能发事件通知时听规格卡。
- 规格卡要求部件撤回时整体收回。这里没有。运行中依赖会离开时听规格卡。
- 规格卡要求每个依赖写明最长要等多久（没有上限要写「无上限」），超时大于它，构建时比大小。这里只有一个总期限，依赖不报耗时，也不比。**定总期限时听规格卡**：它要大于最慢那个依赖的就绪时间，拉起它的时间也算在内。

## 两页一起用时

删掉分隔线以下的 `Ledger`、`WaitApp`，账本和关闭用启动任务那页的 `AppRuntime`（`app::own` 就是 `Owner`）。等依赖、预热、开入口**合用一个总期限**，设得比平台的启动宽限小，否则进程先被杀掉，「谁没好」打不出来。完整接线见 [启动任务那一页](S32-startup-runners.md#两页一起用时)。
