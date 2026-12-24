# 对外入口最后开、最先关（WebServerStartStopLifecycle）

[← 返回](README.md) · [规格卡](../../../shapes/S15-two-phase-lifecycle.md) · 实例 [`Z19-03`](cases/Z19-03.md)，贴合 · [`Z19-05`](cases/Z19-05.md)，部分 · [`Z15-15`](cases/Z15-15.md)，部分 · [直接看「照着写」](#照着写)

## 什么时候照它写

一个服务里有好几样东西要起来（连接池、缓存、消费者），最后才轮到对外的端口；停的时候反过来。消息消费者、定时任务和端口一样是入口。
业务例子：订单服务要先连上库、加载完价格表，才开始接下单请求；启动到一半失败，已经起的要停掉。
别用：难点在停机时等在途请求，看 [发布时老请求别断](S15-graceful-shutdown.md)。

## 框架固定的流程

刷新阶段只**创建**服务器，不开端口，另外登记两个启停组件，等其余部件建好后按阶段启动。

<!-- src: module/spring-boot-web-server/src/main/java/org/springframework/boot/web/server/servlet/context/ServletWebServerApplicationContext.java:182-184 -->
```java
getBeanFactory().registerSingleton("webServerGracefulShutdown",
		new WebServerGracefulShutdownLifecycle(webServer));
getBeanFactory().registerSingleton("webServerStartStop", new WebServerStartStopLifecycle(this, webServer));
```

Tomcat 为了先跑初始化器会启动引擎，但在启动事件里摘掉连接器，端口不打开（`TomcatWebServer.java:110-121`）。

启停组件 `start` 时才真正开端口，开成功才记为运行中、发事件。

<!-- src: module/spring-boot-web-server/src/main/java/org/springframework/boot/web/server/servlet/context/WebServerStartStopLifecycle.java:31-43 -->
```java
@Override
public void start() {
	this.webServer.start();
	this.running = true;
	this.applicationContext
		.publishEvent(new ServletWebServerInitializedEvent(this.webServer, this.applicationContext));
}

@Override
public void stop() {
	this.running = false;
	this.webServer.stop();
}
```

起到一半失败：整个刷新抛异常时，已建的服务器停掉再销毁，清理自己的异常挂在原异常上。别的启停组件起失败时，生命周期处理器先把已起的全部停掉再抛（Spring Framework `DefaultLifecycleProcessor.java:295-301`）。

<!-- src: module/spring-boot-web-server/src/main/java/org/springframework/boot/web/server/servlet/context/ServletWebServerApplicationContext.java:132-145 -->
```java
	super.refresh();
}
catch (RuntimeException ex) {
	WebServer webServer = this.webServer;
	if (webServer != null) {
		try {
			webServer.stop();
			webServer.destroy();
		}
		catch (RuntimeException stopOrDestroyEx) {
			ex.addSuppressed(stopOrDestroyEx);
		}
	}
	throw ex;
```

关的时候先宣布「不接客」，再走停机（先停收等在途，再停端口），最后销毁服务器。

<!-- src: module/spring-boot-web-server/src/main/java/org/springframework/boot/web/server/servlet/context/ServletWebServerApplicationContext.java:161-169 -->
```java
protected void doClose() {
	if (isActive()) {
		AvailabilityChangeEvent.publish(this, ReadinessState.REFUSING_TRAFFIC);
	}
	super.doClose();
	WebServer webServer = this.webServer;
	if (webServer != null) {
		webServer.destroy();
	}
```

端口开了不等于就绪：启动任务（runner）跑完之后才发布「可以接客」（`EventPublishingRunListener.java:98-101`）。

## 实现者写什么

自家组件实现启停接口，用阶段值说明次序：阶段小的先启、后停。端口相关的两个阶段接近最大值，但不是最大：阶段比它们小的组件在端口之前启动、之后停止；缺省阶段（最大值）的正好相反。管理端口跑在子上下文里时，建好才存进字段，父停它停、父关它关，父启动失败时监听事件把子的关掉（[`Z15-15`](cases/Z15-15.md)）。

## 写错了谁来拦

建服务器失败抛异常，启动失败；端口被占给出专门的异常。其余只靠约定：

- 缺省阶段的组件（比如消息监听器）启动在端口打开**之后**，停止在停收之前。要它先于端口启动、晚于端口停，得把阶段值设得比端口那两个阶段小。
- 端口在启动任务之前就打开了。预热放在启动任务里时，负载均衡器必须看就绪状态，只探端口会把流量放进半成品。
- 管理子上下文：父上下文不是 Web 类型时，启动直接返回，不提示。

## 照着写

### 规则

1. 装配时按名字点名要哪些部件，缺一个或重名就报错，并打印选中的顺序。检查：少装一个部件，启动失败且指出名字。
2. 部件全部启动成功后才开入口（端口、消费者、定时任务）。检查：任一部件启动抛错时入口从没被打开过。
3. 起到一半失败，走和停机同一套：停收、排空、倒序停已经起的（含起到一半的那个）。检查：第三个启动抛错，前两个收到停止。
4. 入口开了、预热做完才报就绪。检查：预热抛错时就绪从未为真。
5. 关的顺序：撤就绪；所有入口停收新的（端口等负载均衡摘掉再停）；然后一起等在途的。检查：开始等的时候没有入口还在接。
6. 部件停止超时，更早启动的跳过并报出来（它可能还在用它们）；停止抛错是已经结束，后面的照停。检查：`skippedParts` 里有它们的名字。
7. 只有一个总期限，从收到退出信号起算，含摘除等待和强停，每个停收最多等一个余量；全部排空才停部件，否则记下各入口还剩几个、部件一个不停，直接结束进程。检查：卡住一个请求，数据库没被关。
8. 启动和停止互斥，只能起一次，停两次不重复停；启动途中来了停机信号，打断启动、不再起后面的、不报就绪，停掉已起的。检查：某个部件启动时发 SIGTERM，很快退出且前面的部件收到停止。

### 骨架

示意，已编译；能做完、卡住到期、连着叫停、停到一半被中断、重复发信号、启动途中发 `SIGTERM` 都另写测试跑过（Java 21）。

<!-- skel -->
```java
import java.time.Duration; import java.util.*; import java.util.concurrent.*;
import java.util.concurrent.locks.ReentrantLock;

interface Part {
    String name();
    void start() throws Exception;
    void stop() throws Exception; // 没起成功时调用也要能行
}
/** 接活的入口：端口、消息消费者、定时任务。 */
interface Entry {
    String name();
    boolean behindBalancer();                                // 端口为 true
    void start() throws Exception;
    void stopAccepting() throws Exception;                   // 只停收，很快返回
    int drain(Duration wait) throws Exception;   // 最多 wait（含打断后的一小段）；打断前自己记下剩哪几个，返回打断后仍没停的个数
}
record StopReport(Map<String, Integer> unfinished, List<String> failedParts, List<String> skippedParts) { }

final class Service {
    private enum State { NEW, RUNNING, STOPPED }
    private final List<Part> parts;
    private final List<Entry> entries;
    private final Runnable warmUp;
    private final Duration total, balancerWait, reserve;
    private final Deque<Part> startedParts = new ArrayDeque<>();
    private final List<Entry> startedEntries = new ArrayList<>();
    private final ReentrantLock lifecycle = new ReentrantLock();   // 启动和停机互斥
    private final Object signal = new Object();                    // 保护 starter、end 和就绪的切换
    private Thread starter;                                        // 正在启动的线程
    private Long end;                                              // 停机到期时刻，非 null 表示要停了
    private State state = State.NEW;
    private StopReport report = new StopReport(Map.of(), List.of(), List.of());
    private volatile boolean ready;
    private boolean interrupted;

    Service(List<String> wanted, Map<String, Part> installed, List<Entry> entries, Runnable warmUp,
            Duration total, Duration balancerWait, Duration reserve) {
        List<Part> chosen = new ArrayList<>();
        // 规则 1：点名要的没装就报错；重名也报错
        if (new HashSet<>(wanted).size() != wanted.size()) throw new IllegalArgumentException("部件重名: " + wanted);
        for (String name : wanted) {
            Part part = installed.get(name);
            if (part == null) throw new IllegalStateException("没装部件 " + name + "，已装: " + installed.keySet());
            chosen.add(part);
        }
        if (total.compareTo(balancerWait.plus(reserve)) <= 0) throw new IllegalArgumentException("要求 摘除等待 + 余量 < 停机总期限");
        this.parts = List.copyOf(chosen); this.entries = List.copyOf(entries);
        this.warmUp = Objects.requireNonNull(warmUp, "warmUp");
        this.total = total; this.balancerWait = balancerWait; this.reserve = reserve;
        System.out.println("启动顺序 " + wanted + "，最后开 " + entries.stream().map(Entry::name).toList());
    }
    void start() {
        lifecycle.lock();
        try {
            synchronized (signal) {
                // 规则 8：只能起一次
                if (state != State.NEW || end != null) throw new IllegalStateException("起过了，或正在停机");
                starter = Thread.currentThread();
            }
            state = State.RUNNING;
            // 规则 3：先记账再启动，起到一半抛错的也要停
            for (Part part : parts) { notStopping(); startedParts.push(part); part.start(); }
            // 规则 2：入口最后开
            for (Entry entry : entries) { notStopping(); startedEntries.add(entry); entry.start(); }
            notStopping(); warmUp.run();
            // 规则 4：预热完才报就绪；和停机信号互斥
            synchronized (signal) { notStopping(); ready = true; starter = null; }
        } catch (Throwable ex) {
            synchronized (signal) { starter = null; }          // 此后 stop() 不再打断本线程
            boolean cut = Thread.interrupted() | ex instanceof InterruptedException;   // 规则 3：走同一套停机
            StopReport left = shutdown(deadline());
            if (cut) Thread.currentThread().interrupt();
            throw new IllegalStateException("启动失败" + (left.unfinished().isEmpty() ? "" : "，没排空 " + left.unfinished()), ex);
        } finally { lifecycle.unlock(); }
    }
    private void notStopping() { synchronized (signal) { if (end != null) throw new IllegalStateException("启动中收到停机"); } }
    private long deadline() {   // 规则 7：第一次收到信号时定下唯一的总期限；正在启动就打断它
        synchronized (signal) {
            ready = false;
            if (end == null) {
                end = System.nanoTime() + total.toNanos();
                if (starter != null && starter != Thread.currentThread()) starter.interrupt();
            }
            return end;
        }
    }
    boolean ready() { return ready; }
    StopReport stop() {
        long until = deadline();   boolean locked, cut = false;
        // 规则 8：等启动或先来的停机结束，也只等到总期限（多给 200 毫秒让它交结果）
        try { locked = lifecycle.tryLock(until - System.nanoTime() + 200_000_000L, TimeUnit.NANOSECONDS); }
        catch (InterruptedException e) { cut = true; locked = lifecycle.tryLock(); }
        if (cut) Thread.currentThread().interrupt();
        if (!locked) {   // 启动线程不理中断：部件一个不停，直接结束进程
            StopReport stuck = new StopReport(Map.of("启动或停机线程没退出", 1), List.of(), parts.stream().map(Part::name).toList());
            System.err.println("停机结束 " + stuck);
            return stuck;
        }
        try { return shutdown(until); } finally { lifecycle.unlock(); }
    }
    private StopReport shutdown(long end) {   // 只在拿着 lifecycle 时调
        // 规则 8：停两次只做一次，返回同一份结果
        if (state == State.STOPPED) return report;
        state = State.STOPPED;
        long drainEnd = end - reserve.toNanos();
        Map<String, Integer> left = new TreeMap<>();
        // 规则 5：撤就绪（deadline 里已撤）→ 不经负载均衡的入口先停收 → 等摘除 → 端口停收
        stopAccepting(false, left, end);
        long pause = Math.min(balancerWait.toNanos(), Math.max(0, drainEnd - System.nanoTime()));   // 规则 7：不超过剩下的
        try { TimeUnit.NANOSECONDS.sleep(pause); } catch (InterruptedException e) { interrupted = true; }
        stopAccepting(true, left, end);
        // 规则 5：全停收了才一起等，共用同一个到期时刻
        for (Entry entry : startedEntries) { int n = drain(entry, drainEnd); if (n != 0) left.put(entry.name(), n); }   // -1：问不出来
        List<String> failed = new ArrayList<>(), skipped = new ArrayList<>();
        // 规则 7：没排空就不停任何部件
        if (!left.isEmpty()) startedParts.forEach(p -> skipped.add(p.name()));
        else while (!startedParts.isEmpty()) {
            Part part = startedParts.pop();
            Step step = run("停 " + part.name(), () -> { part.stop(); return 0; }, end);
            if (step.ok()) continue;
            failed.add(part.name());
            // 规则 6：超时的可能还在用更早起的部件，后面的跳过；抛错的已经结束，接着停
            if (step.running()) { startedParts.forEach(p -> skipped.add(p.name())); break; }
        }
        report = new StopReport(left, failed, skipped);
        System.err.println("停机结束 " + report);   // 写标准错误：退出时日志系统可能已经关了
        if (interrupted) Thread.currentThread().interrupt();
        return report;
    }
    private void stopAccepting(boolean behindBalancer, Map<String, Integer> left, long end) {
        for (Entry e : startedEntries) {
            if (e.behindBalancer() != behindBalancer) continue;
            long until = System.nanoTime() + Math.min(reserve.toNanos(), end - System.nanoTime());   // 规则 7：卡住的停收不能吃掉整个期限
            if (!run("停收 " + e.name(), () -> { e.stopAccepting(); return 0; }, until).ok()) left.put(e.name() + " 没停住", 1);
        }
    }
    private int drain(Entry entry, long until) {   // 被中断按到期处理：不再等，只问一次
        Duration wait = Duration.ofNanos(interrupted ? 0 : Math.max(0, until - System.nanoTime()));
        Step step = run("排空 " + entry.name(), () -> entry.drain(wait), Math.max(until, System.nanoTime()) + 50_000_000L);
        return step.ok() ? step.value() : -1;
    }
    private record Step(boolean ok, boolean running, int value) { }
    private Step run(String what, Callable<Integer> call, long until) {
        FutureTask<Integer> task = new FutureTask<>(call);
        Thread thread = Thread.ofPlatform().daemon().name("stop-step").start(task);
        try {
            interrupted |= Thread.interrupted();
            return new Step(true, false, task.get(Math.max(0, until - System.nanoTime()), TimeUnit.NANOSECONDS));
        } catch (ExecutionException e) {
            System.err.println(what + " 失败: " + e.getCause());     // 规则 6
            return new Step(false, false, 0);
        } catch (TimeoutException e) { System.err.println(what + " 超时"); }
        catch (InterruptedException e) { interrupted = true; }
        task.cancel(true);
        return new Step(false, thread.isAlive(), 0);
    }
}

final class App {
    record Demo(String name, boolean behindBalancer) implements Part, Entry {
        public void start() { System.out.println("起 " + name); }   public void stop() { System.out.println("停 " + name); }
        public void stopAccepting() { System.out.println("停收 " + name); }
        public int drain(Duration wait) { return 0; }
    }
    public static void main(String[] args) {
        Service service = new Service(List.of("db", "prices"), Map.of("db", new Demo("db", false), "prices", new Demo("prices", false)),
                List.of(new Demo("mq", false), new Demo("http", true)), () -> System.out.println("预热"), Duration.ofSeconds(40), Duration.ofSeconds(5), Duration.ofSeconds(5));
        Runtime.getRuntime().addShutdownHook(new Thread(service::stop)); // 先挂钩子再启动
        service.start();
        System.out.println("就绪 " + service.ready() + "，结果 " + service.stop());
    }
}
```

### 边界情况

- 空输入或 null：部件名单里有没装的名字、期限不合理，构造时抛异常。空名单合法，只开入口。
- 重复或重入：`start` 第二次抛异常；`stop` 第二次返回同一份结果。部件和入口的方法里回调本服务会死锁或状态错乱，不要这么写。
- 并发：启动途中来停机，打断启动线程；它退得出来就由它自己收尾。吞掉中断的调用返回后也不再往下走。完全不理中断的，到总期限放弃：部件一个不停，入口也可能没停收，直接退进程。
- 启动没有自己的总期限，部件里的连接要自己设超时；要启动期限看 [启动任务](../x2/S32-startup-runners.md)。
- 失败或结果不明：超时的停止只被中断，线程可能还在。没排空时在途请求的结果不明，业务接口要能重查、可重做。
- 中断：按到期处理，不再等，最后还原中断标记。
- 上限：每一步只用总期限剩下的时间（问结果有几十到 200 毫秒宽限）。`drain` 要在给它的时间内做完打断和再等（做法见停机页）；`reserve` 留给停部件。总期限要小于平台强杀时限，骨架没查。「最多等 30 秒」指等在途：总期限 40 = 摘除 5 + 等在途 30 + 收尾 5，平台宽限 45；`drain` 里打断后的那一小段占 30 秒的尾巴。记剩余的做法见停机页。
- 进程结束：钩子里返回就行，不调 `System.exit`。结果写标准错误，原因见 [退出钩子里的日志](../x5/S09-process-shutdown-hook.md)。
- 长时间运行：运行中部件自己挂掉，骨架没有处理，业务里要接健康检查并撤就绪。

### 和规格卡不一样的地方

- 规格卡要求使用者「尝试进入」。这里只管上线和下线的次序，进门检查在入口里做，业务代码听规格卡，用停机页的 `tryEnter`。
- 框架超时只记日志就继续拆里面。业务代码听规格卡：入口没排空，部件不停（规则 7）。
