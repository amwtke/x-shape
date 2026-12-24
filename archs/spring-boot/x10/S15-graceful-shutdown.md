# 发布时老请求别断：停收、等完、到点强停（GracefulShutdown）

[← 返回](README.md) · [规格卡](../../../shapes/S15-two-phase-lifecycle.md) · 实例 [`Z19-04`](cases/Z19-04.md)，部分 · [`Z20-01`](cases/Z20-01.md)，部分 · [`Z20-02`](cases/Z20-02.md)，部分 · [直接看「照着写」](#照着写)

## 什么时候照它写

对外接请求的服务要发版、缩容：新请求不再收，手上的做完再退，但不能无限等。
业务例子：订单接口发版时，正在扣款的请求要做完并把结果回给客户端。
**入口不只是网络端口**：消息消费者、定时任务也在接活，要一起停收、一起等。取消息那一侧的细节看 [消费者怎么停](../../own/x10/S16-consumer-shutdown.md)。
别用：停的是自己手里的任务队列（线程池），照 [线程池停机](../../spring/x10/S15-executor-lifecycle.md)。
有要确认的消息消费者时，**以那一页的骨架为主体**，不要和本页拼两套；两页的期限算法一致，停机结果只差一个字段名（没退出的：本页 `stuckIntakes`，那页 `stuckThreads`）。

## 框架固定的流程

容器停机按「阶段」分批。停收并等待是一个阶段，真正停服务器是后面另一个阶段。前一段只发起，做完靠回调通知。注意结果 `result` 在这里被丢掉了，外层分不出「干净停了」和「没等完」，只有日志里有。

<!-- src: module/spring-boot-web-server/src/main/java/org/springframework/boot/web/server/context/WebServerGracefulShutdownLifecycle.java:42-46 -->
```java
@Override
public void stop(Runnable callback) {
	this.running = false;
	this.webServer.shutDownGracefully((result) -> callback.run());
}
```

**总期限不在服务器的停机类里**，在 Spring 的生命周期处理器手里（Spring Framework `DefaultLifecycleProcessor.java:645-678`）：每个阶段用一个门闩限时等，Boot 缺省 30 秒（`spring.lifecycle.timeout-per-shutdown-phase`；Framework 自己的缺省是 10 秒）。限时只管等回调；组件在 `stop` 里自己堵住，这个期限管不到。到点只记一条 info 日志，接着停下一个阶段。所以它是「每阶段」的期限，不是整个停机的总期限。

Tomcat：另起线程，先关入口，再每 50 毫秒看一次还有没有在途请求。被中断，或被叫停且开始时有在途，就带着「还有请求」退出。

<!-- src: module/spring-boot-tomcat/src/main/java/org/springframework/boot/tomcat/GracefulShutdown.java:54-70 -->
```java
private void doShutdown(GracefulShutdownCallback callback, CountDownLatch shutdownUnderway) {
	try {
		List<Connector> connectors = getConnectors();
		connectors.forEach(this::close);
		GracefulShutdownResult result = awaitInactiveOrAborted(shutdownUnderway);
		if (result == GracefulShutdownResult.REQUESTS_ACTIVE) {
			logger.info("Graceful shutdown aborted with one or more requests still active");
		}
		else {
			logger.info("Graceful shutdown complete");
		}
		callback.shutdownComplete(result);
	}
	finally {
		shutdownUnderway.countDown();
	}
}
```

<!-- src: module/spring-boot-tomcat/src/main/java/org/springframework/boot/tomcat/GracefulShutdown.java:85-101 -->
```java
private GracefulShutdownResult awaitInactiveOrAborted(CountDownLatch shutdownUnderway) {
	boolean active = isActive();
	shutdownUnderway.countDown();
	try {
		while (!this.aborted && isActive()) {
			Thread.sleep(50);
		}
		if (this.aborted && active) {
			return GracefulShutdownResult.REQUESTS_ACTIVE;
		}
		return GracefulShutdownResult.IDLE;
	}
	catch (InterruptedException ex) {
		Thread.currentThread().interrupt();
		return GracefulShutdownResult.REQUESTS_ACTIVE;
	}
}
```

「叫停」发生在后一个阶段：停服务器时先置标志让等待线程退出，再摘连接器。所以前一阶段超时后，是靠下一阶段把等待线程叫出来的。

<!-- src: module/spring-boot-tomcat/src/main/java/org/springframework/boot/tomcat/TomcatWebServer.java:343-347 -->
```java
this.started = false;
if (this.gracefulShutdown != null) {
	this.gracefulShutdown.abort();
}
removeServiceConnectors();
```

Jetty 不问服务器内部，只轮询最外层处理器数出来的在途数（`spring-boot-jetty` 的 `GracefulShutdown.java:60-72`）。

Netty 自己不数请求，后台线程无限期地阻塞等，外面靠中断线程打断它（`GracefulShutdown.java:68-76`）。

## 实现者写什么

使用者只配 `server.shutdown`（缺省就是 graceful）和每阶段超时。自家服务器要接进来，实现 `shutDownGracefully(callback)`；不实现时缺省立即回 `IMMEDIATE`，也就是不等。其他要在停机中插队的组件用阶段值排序：阶段大的先停。缺省阶段的组件（如消息监听器）比网络入口停得还早（启动时则晚于端口打开）。

## 写错了谁来拦

几乎没有人拦。

- Jetty：处理链里找不到数在途数的那一层时，直接按「立即停」处理，不等请求，也不报错。
- 超时后不抛异常，进程照样往下停。
- 回调只给三种结果（空闲、还有请求、立即），不告诉还剩几个。
- 直接调无参的 `stop()` 做优雅停机会抛 `UnsupportedOperationException`。

## 照着写

### 规则

1. 端口、消费者、定时任务都是入口：先让所有入口停收新的，再一起等在途的做完。检查：停收之后进来的活一定被拒。
2. 进入和退出成对，用 try-with-resources；重复关闭不多减。检查：业务代码里没有手写的减计数。
3. 从退出钩子里调，就在当前线程等到期限，不要回调；只有框架分阶段停机（不许堵住它的线程）才用 `stop(callback)`。检查：钩子线程返回时停机已经结束。
4. 端口先撤就绪（让负载均衡看不到），照常接一段再停收。需求说「最多等 30 秒」指停收后**等在途**的时间；总期限 = 撤就绪后的等待 5 + 等在途 30 + 强停后收尾 5 = 40 秒，从收到信号起算，平台宽限设 45 秒（必须大于总期限）。检查：宽限不大于总期限时启动失败；请求永不返回时停机用时不超过总期限。
5. 到点或停机线程被中断，**先记下**还没做完的是哪几个（个数和业务编号），**再打断**；到点的在收尾时间里再等，被中断的不再等。日志和返回值的「剩余」都是这一刻的，之后做完的、仍没做完的分开报。检查：能响应中断的请求到点后也被数进剩余。
6. 全部排空了才按启动的反序关共用资源。没排空就一个都不关，直接结束进程让系统回收；记录写标准错误并刷新（见 [退出钩子里的日志](../x5/S09-process-shutdown-hook.md)）。某个资源关超时，更早打开的跳过。检查：卡住一个请求，连接池没被关。
7. 停两次只做一次；一步抛错不影响别的步骤；回调模式下每个回调恰好一次结果。检查：第一个回调抛异常，第二个照样收到。
8. 每个接活的处理入口都经过 `tryEnter`，启动时接不上就报错。（不在骨架里）

### 骨架

示意，已编译；另写测试跑过（Java 21，期限缩短）：子进程发 `SIGTERM` 做能做完、到点打断（剩 2 个）、打断后仍做完、不理中断、发两次；进程内并发停两次、停到一半被中断、回调模式。钩子里直接 `stopper::stop`。

<!-- skel -->
```java
import java.time.Duration; import java.util.*; import java.util.concurrent.*; import java.util.function.Consumer;

/** 一个入口：网络端口、消息消费者、定时任务。stopAccepting 只发起停收，要很快返回。 */
interface Intake {
    String kind(); void stopAccepting();
    boolean behindBalancer();   // 端口为 true：撤就绪后还要接几秒
    default boolean awaitStopped(Duration wait) throws InterruptedException { return true; } // 有自己线程的：线程退了没有
}
/** 让就绪检查开始失败（或到注册中心注销），负载均衡才看不到本实例；端口这时照常接。 */
interface Readiness { void withdrawReady() throws Exception; }
record Resource(String name, AutoCloseable closer) { }
/** leftAtDeadline：到点那一刻的剩余（个数就是它的大小）；它分成打断后仍做完的 doneLate 和仍没做完的 cut（中断了或还在跑）。 */
record Report(List<String> leftAtDeadline, List<String> doneLate, List<String> cut,
        List<String> stuckIntakes, boolean resourcesClosed) { }

final class Gate {
    final class Permit implements AutoCloseable {
        private final String kind, name; private volatile boolean done;
        private final Thread thread = Thread.currentThread();
        private Permit(String kind, String id) { this.kind = kind; this.name = kind + ":" + id; }
        void done() { done = true; }                          // 业务成功后才调
        // 规则 2：重复 close 不多减
        @Override public void close() { synchronized (Gate.this) { if (running.remove(this)) Gate.this.notifyAll(); } }
    }
    private final Set<Permit> running = new LinkedHashSet<>(); private final Set<String> refused = new HashSet<>();
    /** 返回空表示这一类已经停收：端口回 503，消费者把消息退回。 */
    synchronized Optional<Permit> tryEnter(String kind, String id) {
        if (refused.contains(kind)) return Optional.empty();   // 规则 1：停收之后一律拒绝
        Permit permit = new Permit(kind, id); running.add(permit);
        return Optional.of(permit);
    }
    synchronized void refuse(String kind) { refused.add(kind); }
    synchronized boolean awaitIdle(long end) throws InterruptedException {
        for (long left; !running.isEmpty() && (left = end - System.nanoTime()) > 0; )
            TimeUnit.NANOSECONDS.timedWait(this, left);
        return running.isEmpty();
    }
    synchronized boolean idle() { return running.isEmpty(); }
    /** 规则 5：同一把锁里先记下还没做完的，再打断。 */
    synchronized List<Permit> interruptRunning() {
        List<Permit> late = List.copyOf(running);
        System.err.println("[停机] 到点没做完 " + late.size() + " 个: " + late.stream().map(p -> p.name).toList());
        late.forEach(p -> p.thread.interrupt());
        return late;
    }
    static List<String> names(List<Permit> list, Boolean done) {   // done 传 null 表示不筛
        return list.stream().filter(p -> done == null || p.done == done).map(p -> p.name).toList(); }
}

final class Stopper {
    private final Gate gate; private final Readiness readiness; private final List<Intake> intakes;
    private final List<Resource> resources; private final Duration balancerWait, afterForce, total;   // resources 按启动顺序给
    private Report report; private boolean interrupted;
    Stopper(Gate gate, Readiness readiness, List<Intake> intakes, List<Resource> resources,
            Duration balancerWait, Duration drainWait, Duration afterForce, Duration platformGrace) {
        // 规则 4：总期限 = 摘除等待 + 等在途 + 强停后收尾，要小于平台宽限期
        this.total = balancerWait.plus(drainWait).plus(afterForce);
        if (balancerWait.isNegative() || !drainWait.isPositive() || !afterForce.isPositive()
                || total.compareTo(platformGrace) >= 0)
            throw new IllegalArgumentException("期限不对：总期限 " + total + "，平台宽限期 " + platformGrace);
        this.gate = gate; this.readiness = readiness; this.balancerWait = balancerWait; this.afterForce = afterForce;
        this.intakes = List.copyOf(intakes); this.resources = List.copyOf(resources);
    }
    /** 规则 3：在调用它的线程上做完才返回。规则 7：停两次只做一次，后来的等着拿同一份结果。 */
    synchronized Report stop() { if (report != null) return report;
        long end = System.nanoTime() + total.toNanos();   // 规则 4：从收到信号起算，只有这一个期限
        Set<String> stuck = new LinkedHashSet<>();
        stopIntakes(false, stuck, end);                   // 规则 1：不经负载均衡的入口立刻停收
        bounded("撤就绪", readiness::withdrawReady, step(end));   // 规则 4：先让负载均衡看不到
        try { TimeUnit.NANOSECONDS.sleep(Math.min(balancerWait.toNanos(), end - System.nanoTime())); } catch (InterruptedException e) { interrupted = true; }
        stopIntakes(true, stuck, end);                    // 规则 4：摘掉之后端口才停收
        List<Gate.Permit> late = List.of();               // 到点那一刻的剩余
        if (!drain(end - afterForce.toNanos())) {         // 规则 1：全停收了才开始一起等
            late = gate.interruptRunning();               // 规则 5：先记后打断，在余量里再等
            drain(end);
        }
        for (Intake in : intakes) if (!exited(in, end)) stuck.add(in.kind());
        // 规则 6：全部排空才关共用资源，反序关；没排空就不关，交给进程退出
        boolean closed = gate.idle() && stuck.isEmpty() && closeAll(end);
        report = new Report(Gate.names(late, null), Gate.names(late, true), Gate.names(late, false), List.copyOf(stuck), closed);
        log("停机结束，到点剩 " + late.size() + " 个：之后做完 " + report.doneLate() + "，仍没做完 " + report.cut()
                + "，没停住的入口 " + stuck + "，资源" + (closed ? "已关" : "没关全"));   // 规则 6：写标准错误
        if (interrupted) Thread.currentThread().interrupt();
        return report;
    }
    /** 规则 3：只有框架分阶段停机（不许堵住调用线程）才用它。 */
    void stop(Consumer<Report> callback) {
        Thread.ofPlatform().name("drain").start(() -> {
            Report result = new Report(List.of(), List.of(), List.of(), List.of("停机出错"), false);
            try { result = stop(); } catch (Throwable t) { log("停机出错: " + t); }
            try { callback.accept(result); } catch (Throwable t) { log("停机回调出错: " + t); }   // 规则 7：只回一次
        });
    }
    private void stopIntakes(boolean behindBalancer, Set<String> stuck, long end) {
        for (Intake in : intakes) { if (in.behindBalancer() != behindBalancer) continue;
            gate.refuse(in.kind());
            if (bounded("停收 " + in.kind(), in::stopAccepting, step(end)) != null) stuck.add(in.kind());
        }
    }
    private long step(long end) { return Math.min(end, System.nanoTime() + afterForce.toNanos()); } // 前几步卡住不许吃光期限
    private boolean drain(long until) {   // 规则 5：被中断按到期处理
        try { return !interrupted && gate.awaitIdle(until); } catch (InterruptedException e) { interrupted = true; return false; } }
    private boolean exited(Intake in, long end) {
        try { return in.awaitStopped(Duration.ofNanos(Math.max(0, end - System.nanoTime()))); }
        catch (InterruptedException e) { interrupted = true; return false; } catch (Throwable t) { log("查 " + in.kind() + " 出错: " + t); return false; } }
    private boolean closeAll(long end) {
        boolean all = true;
        for (int i = resources.size() - 1; i >= 0; i--) {
            Thread worker = bounded("关 " + resources.get(i).name(), resources.get(i).closer()::close, end);
            if (worker == null) continue;
            all = false;
            // 规则 6：超时的可能还在用更早打开的资源，后面的跳过；抛错的已经结束，接着关
            if (worker.isAlive()) { log("跳过 " + i + " 个更早打开的资源"); break; }
        }
        return all; }
    /** 限时做一步。成功返回 null，否则返回执行它的线程（超时的话它还活着）。 */
    private Thread bounded(String what, AutoCloseable action, long end) {
        FutureTask<Void> task = new FutureTask<>(() -> { action.close(); return null; });
        Thread worker = Thread.ofPlatform().daemon().name("stop-step").start(task);
        try { task.get(Math.max(0, end - System.nanoTime()), TimeUnit.NANOSECONDS); return null; }
        catch (ExecutionException e) {
            log(what + " 失败: " + e.getCause());     // 规则 7：记下，别的步骤照做
            try { worker.join(100); } catch (InterruptedException x) { interrupted = true; }
        } catch (TimeoutException e) { log(what + " 超时"); } catch (InterruptedException e) { interrupted = true; }
        return worker; }
    private static void log(String line) { System.err.println("[停机] " + line); System.err.flush(); }
}
record Demo(String kind, boolean behindBalancer) implements Intake { public void stopAccepting() { System.out.println("停收 " + kind); } }
final class App {
    public static void main(String[] args) {
        Gate gate = new Gate();
        Stopper stopper = new Stopper(gate, () -> System.out.println("撤就绪"),
                List.of(new Demo("http", true), new Demo("mq", false), new Demo("timer", false)),
                List.of(new Resource("连接池", () -> System.out.println("关连接池"))),   // 需求「最多等 30 秒」填第二个：总期限 5+30+5=40 秒，平台宽限 45 秒
                Duration.ofSeconds(5), Duration.ofSeconds(30), Duration.ofSeconds(5), Duration.ofSeconds(45));
        Runtime.getRuntime().addShutdownHook(new Thread(stopper::stop, "app-shutdown"));   // 装配：先挂钩子
        Optional<Gate.Permit> permit = gate.tryEnter("http", "O-1");   // 调用方：订单接口
        if (permit.isEmpty()) return;                                  // 回 503，让客户端换一台
        try (Gate.Permit p = permit.get()) { System.out.println("扣款 O-1"); p.done(); }
    }
}
```

### 边界情况

- 空输入或 null：期限配得不合理，启动失败；没有入口或资源时照常走完。
- 类别写错：`tryEnter` 的类别要和入口的 `kind()` 一字不差，写错的永远不会被拒，骨架没有查（用常量或枚举）。
- 重复或重入：第二次 `stop` 等第一次做完，拿同一份结果。请求处理里调 `stop()` 会等自己直到被打断，业务里只从外部发起。
- 消费者：停收时要叫醒阻塞的取消息调用；叫醒后才返回的消息 `tryEnter` 会拒，退回队列。消费线程没退出算没排空（`awaitStopped`）。
- 失败或结果不明：`cut` 里的请求结果不明（可能已扣款）。业务接口要能按订单号查结果、可重做。业务成功后才调 `done()`，漏调的会被报成中断。
- 强停：只是打断线程。不理中断的调用会一直在，靠进程退出收掉。
- 上限：40 秒里含 5 秒摘除和 5 秒收尾，等在途 30 秒；不经负载均衡的入口收到信号就停收，实际能等 35 秒。撤就绪和停收之间的步骤慢了，占的是等在途的时间。很多平台默认宽限正好 30 秒（常识，查你的平台），要调大；调不了就缩「等在途」，并告诉提需求的人。
- 撤就绪抛错或超时：记日志，照样往下停；撤就绪、停收每步最多等一个「收尾」时间（5 秒）。
- 进程结束：钩子里返回就行，不要调 `System.exit`。不是从钩子里调的，拿到结果后自己结束进程；别的库自带的退出钩子仍会并发跑，会关共用资源的要关掉它。
- 长时间运行：长连接、流式响应永远做不完，停机时要主动通知它们收尾，骨架没有处理。

### 和规格卡不一样的地方

- 规格卡要求还有人握着就不释放。框架超时后照样往下停。业务代码听规格卡（规则 6）。
- 框架的期限按阶段算，回调也不带剩余数。这里照本页：一个总期限、报到点时剩哪几个，因为平台只给一个宽限期。
