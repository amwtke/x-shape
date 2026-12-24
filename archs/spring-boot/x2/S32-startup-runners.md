# 起来以后、就绪之前，按次序各跑一次（`ApplicationRunner`）

[← 返回](README.md) · [规格卡](../../../shapes/S32-self-registration.md) · 实例 [`Z01-11`](cases/Z01-11.md)，贴合

## 什么时候照它写

主体都建好了，对外说「可以接单」之前，还要做几件事：预热价格、补发上次没发出的支付通知、核对审批规则。各模块各加各的，一件失败就别上线。
什么时候别用：要在部件创建时做的事，放在装配里；要周期性跑的，见 [扫方法注解逐个登记](../../spring/x2/S32-annotated-method.md)。跑很久又不挡上线的，放后台任务，不要放这里。

## 框架固定的流程

位置在「已启动」事件之后、「已就绪」事件之前。任何一步抛出的东西都进同一个失败处理。

<!-- src: core/spring-boot/src/main/java/org/springframework/boot/SpringApplication.java:316-328 -->
```java
		listeners.started(context, timeTakenToStarted);
		callRunners(context, applicationArguments);
	}
	catch (Throwable ex) {
		throw handleRunFailure(context, ex, listeners);
	}
	try {
		listeners.ready(context, startup.ready());
	}
	catch (Throwable ex) {
		throw handleRunFailure(context, ex, null);
	}
	return context;
```

容器按类型取全部任务，按 `@Order` 一类的顺序值排好，挨个调用。没有超时，任务卡住启动就卡住。

<!-- src: core/spring-boot/src/main/java/org/springframework/boot/SpringApplication.java:754-767 -->
```java
private void callRunners(ConfigurableApplicationContext context, ApplicationArguments args) {
	if (!context.isRunning()) {
		return;
	}
	ConfigurableListableBeanFactory beanFactory = context.getBeanFactory();
	String[] beanNames = beanFactory.getBeanNamesForType(Runner.class);
	Map<Runner, String> instancesToBeanNames = new IdentityHashMap<>();
	for (String beanName : beanNames) {
		instancesToBeanNames.put(beanFactory.getBean(beanName, Runner.class), beanName);
	}
	Comparator<Object> comparator = getOrderComparator(beanFactory)
		.withSourceProvider(new FactoryAwareOrderSourceProvider(beanFactory, instancesToBeanNames));
	instancesToBeanNames.keySet().stream().sorted(comparator).forEach((runner) -> callRunner(runner, args));
}
```

同序号之间的先后不要依赖。容器没在运行时整批跳过，不提示。

## 实现者写什么

声明一个实现 `ApplicationRunner`（拿解析过的参数）或 `CommandLineRunner`（拿原始参数）的 bean。一个类两个接口都实现，两个方法都会被调一次。

<!-- src: core/spring-boot/src/main/java/org/springframework/boot/SpringApplication.java:776-784 -->
```java
private void callRunner(Runner runner, ApplicationArguments args) {
	if (runner instanceof ApplicationRunner) {
		callRunner(ApplicationRunner.class, runner, (applicationRunner) -> applicationRunner.run(args));
	}
	if (runner instanceof CommandLineRunner) {
		callRunner(CommandLineRunner.class, runner,
				(commandLineRunner) -> commandLineRunner.run(args.getSourceArgs()));
	}
}
```

## 写错了谁来拦

一个任务抛错，后面的不再跑，启动算失败：发失败事件、报告原因、关掉容器（销毁回调照常执行）。

<!-- src: core/spring-boot/src/main/java/org/springframework/boot/SpringApplication.java:805-811 -->
```java
finally {
	reportFailure(getExceptionReporters(context), exception);
	if (context != null) {
		context.close();
		shutdownHook.deregisterFailedApplicationContext(context);
	}
}
```

拦不住的：

- 前面任务已经做完的事不会撤销。重启后全部从头再跑。
- 关容器时抛错只记 warn，原来的异常照样抛出。
- 这时「就绪」还没发，但监听端口可能已经开了（推断，内嵌服务器在容器刷新时启动）。靠就绪探针挡流量，别靠端口。

## 照着写

### 规则

1. 就绪标记最后才置；没就绪时业务入口直接拒绝。检查：任务执行中发请求，被拒。
2. 次序写成数值，重复就启动失败。检查：两个任务同号，启动抛错。
3. 一个任务失败就停下后面的，整个启动失败；日志带任务名、异常类名、消息、原堆栈，口令按常见写法遮掉。检查：第二个抛错，第三个没跑，日志能查到原因。
4. 打开的东西当场登记；启动失败和停机都按反序关。准备或任务打断后还不退出的，一个都不关，点名后直接退进程；某项关闭超时，更早打开的跳过，抛错的接着关。检查：任务卡死时资源没收到 `close`。
5. 全部任务共用一个总期限（单调时钟上的一个时刻），到期算失败；任务要比它早一个关闭时限结束。框架没有期限，自己写要加。检查：放一个睡死的任务，启动按时失败。
6. 每个任务可以重复执行，用一步完成的「占位」防重。检查：连跑两次，通知只发一次。
7. 停机钩子在打开第一样东西之前挂上。检查：装配代码里它在第一个 `own` 上面。
8. 收到停机信号打断正在做的事，停下来了才倒序关；启动失败收尾后以非 0 退出，钩子里不调 `System.exit`（会死锁）。检查：任务中发 SIGTERM 资源已关；留个非守护线程让任务失败，进程照样退出。

### 骨架

示意，已编译；另写测试跑过（Java 21）。

<!-- skel -->
```java
import java.io.*; import java.time.*;
import java.util.*; import java.util.concurrent.*;
// 每个模块提供自己的启动任务。规则 2：order 全局唯一。
record StartupTask(String name, int order, Body body) { interface Body { void run() throws Exception; } }
interface Entry extends AutoCloseable {                      // 对外端口；close 要能在 open 之前或半途调
    void open() throws Exception;  default void close() throws Exception {}
}
final class BootLog {   // 兜底，只认常见写法，见边界情况「遮盖」
    static String mask(String s) {
        return s.replaceAll("://[^\\s\"']*@", "://***@").replaceAll("(?i)(authorization(?:\\\\*[\"'])?[ \t]*[:=][ \t]*)[^\\r\\n]+", "$1***")
                .replaceAll("(?i)((?:password|passwd|pwd|secret|token|api[-_]?key|密码)(?:\\\\*[\"'])?[ \t]*[=:：][ \t]*)"
                        + "(\\\\+[\"'][^\"'\\\\]*+|\"(?:[^\"\\\\\\r\\n]|\\\\.)*+\"|'[^'\\r\\n]*+'|\\{[^}\\r\\n]*+\\}|[^&;,\\s\"'}]++)", "$1***");
    }
    static void error(String what, Throwable e) {  StringWriter w = new StringWriter();  e.printStackTrace(new PrintWriter(w));   // 类名、消息、原堆栈都打
        System.err.println(mask(what + "\n" + w));
    }
}
final class AppRuntime implements AutoCloseable {
    private record Held(String name, AutoCloseable resource) {}
    private final Deque<Held> held = new ArrayDeque<>();     // 账本，用它自己当锁
    private final ExecutorService worker = Executors.newSingleThreadExecutor(Thread.ofPlatform().daemon().factory());
    private final CountDownLatch prepared = new CountDownLatch(1);
    private final Duration closeLimit;
    private volatile boolean ready;
    private volatile Thread starter;
    private volatile String running = "启动准备";            // 没停下来时点它的名
    private boolean started, closing;                        // 由 held 的锁保护
    AppRuntime(Duration closeLimit) { this.closeLimit = closeLimit; }
    <T extends AutoCloseable> T own(String name, T r) {
        synchronized (held) {
            if (!closing) { held.push(new Held(name, r)); return r; }   // 规则 4
        }
        closeWithin(new Held(name, r));                      // 停机中才打开的，当场关掉
        throw new IllegalStateException("正在停机，不再打开: " + name);
    }
    /** prepare 在本线程跑，要自己守期限、响应中断。deadline 是 System.nanoTime() 上的时刻。 */
    void start(StartupTask.Body prepare, List<StartupTask> tasks, long deadline) {
        synchronized (held) {
            if (started || closing) throw new IllegalStateException("只能启动一次，或正在停机");
            started = true;
            starter = Thread.currentThread();                // 不给 start 加 synchronized：停机要能插进来
        }
        boolean ok = false;
        try {
            try { prepare.run(); } finally { prepared.countDown(); }
            List<StartupTask> sorted = new ArrayList<>(tasks);
            sorted.sort(Comparator.comparingInt(StartupTask::order));
            for (int i = 1; i < sorted.size(); i++)          // 规则 2
                if (sorted.get(i - 1).order() == sorted.get(i).order())
                    throw new IllegalStateException("次序重复: " + sorted.get(i - 1).name() + " / " + sorted.get(i).name());
            for (StartupTask t : sorted) runOne(t, deadline - closeLimit.toNanos());   // 留一段等它退出
            synchronized (held) {                            // 规则 1：就绪是最后一步
                if (closing) throw new IllegalStateException("启动中收到停机"); else ready = true;
            }
            ok = true;
        } catch (RuntimeException e) { throw e; } catch (Exception e) { throw new IllegalStateException("启动准备失败", e);
        } finally {
            starter = null;  if (!ok) close();               // 规则 4
        }
    }
    private void runOne(StartupTask t, long deadline) {
        long left = deadline - System.nanoTime();            // 规则 5
        if (left <= 0) throw new IllegalStateException("启动超时，没轮到: " + t.name());
        running = t.name();
        Future<?> f = worker.submit(() -> { t.body().run(); return null; });   // 停机后提交会被拒，规则 8
        try {
            f.get(left, TimeUnit.NANOSECONDS);
        } catch (ExecutionException e) {                     // 规则 3
            throw new IllegalStateException("启动任务失败: " + t.name() + "（" + BootLog.mask(e.getCause().toString()) + "）", e.getCause());   // 原异常留着，入口打堆栈
        } catch (TimeoutException e) { f.cancel(true); throw new IllegalStateException("启动任务超时: " + t.name());
        } catch (InterruptedException e) {                   // 规则 8
            f.cancel(true);  Thread.currentThread().interrupt();
            throw new IllegalStateException("启动被中断: " + t.name(), e);
        }
    }
    void requireReady() { if (!ready) throw new IllegalStateException("还没就绪"); }   // 规则 1
    @Override public synchronized void close() {             // 后来的调用方等先来的关完
        synchronized (held) { if (closing) return; closing = true; ready = false; }   // 只关一遍
        Thread s = starter;
        worker.shutdownNow();
        boolean interrupted = Thread.interrupted(), stopped = true;
        try {                                                // 先等准备和任务退出，再关它们在用的资源
            if (s != null && s != Thread.currentThread()) {
                s.interrupt();                               // 规则 8
                stopped = prepared.await(closeLimit.toMillis(), TimeUnit.MILLISECONDS);
            }
            stopped &= worker.awaitTermination(closeLimit.toMillis(), TimeUnit.MILLISECONDS);
        } catch (InterruptedException e) { interrupted = true; stopped = false; }
        if (!stopped)                                        // 规则 4：它可能还在用，一个不关，交给进程退出
            synchronized (held) { System.err.println("没停下来: " + running + "，不关资源: " + held.stream().map(Held::name).toList()); }
        else for (Held next; (next = pop()) != null; )       // 规则 4：倒序
            if (!closeWithin(next)) { System.err.println("关闭超时，更早打开的跳过: " + next.name()); break; }
        if (interrupted) Thread.currentThread().interrupt();
    }  private Held pop() { synchronized (held) { return held.poll(); } }
    private boolean closeWithin(Held h) {             // 假：到时限还没关完
        FutureTask<Void> task = new FutureTask<>(() -> { h.resource().close(); return null; });
        Thread.ofPlatform().daemon().start(task);   // 不用虚拟线程：卡住的关闭会占住载体线程
        boolean interrupted = Thread.interrupted(), done = true;
        long end = System.nanoTime() + closeLimit.toNanos();
        while (true)
            try { task.get(end - System.nanoTime(), TimeUnit.NANOSECONDS); break; }
            catch (InterruptedException e) { interrupted = true; }
            catch (ExecutionException e) { BootLog.error("关闭失败 " + h.name(), e); break; }
            catch (TimeoutException e) { task.cancel(true); done = false; break; }
        if (interrupted) Thread.currentThread().interrupt();  return done;
    }
}
final class Outbox implements AutoCloseable {                // 待发的支付通知
    private final Set<String> pending = ConcurrentHashMap.newKeySet();
    void add(String orderId) { pending.add(Objects.requireNonNull(orderId)); }
    Set<String> pending() { return Set.copyOf(pending); }  public void close() {}
    boolean claim(String orderId) { return pending.remove(orderId); }   // 规则 6：摘走和占位是一步
}
interface Notifier { void send(String orderId); }
record ResendNotices(Outbox outbox, Notifier notifier) implements StartupTask.Body {
    public void run() throws InterruptedException {
        for (String id : outbox.pending()) {
            if (Thread.interrupted()) throw new InterruptedException();   // 超时后要停得下来
            if (!outbox.claim(id)) continue;                              // 规则 6
            try { notifier.send(id); } catch (RuntimeException e) { outbox.add(id); throw e; }  // 没发成，放回去
        }
    }
}
record OrderApi(AppRuntime app, Outbox outbox) { void paid(String id) { app.requireReady(); outbox.add(id); } }   // 调用方，规则 1
final class App {                                            // 装配
    static OrderApi boot(List<String> leftOver, Notifier notifier) {
        long deadline = System.nanoTime() + Duration.ofSeconds(60).toNanos();
        AppRuntime app = new AppRuntime(Duration.ofSeconds(5));
        Runtime.getRuntime().addShutdownHook(new Thread(app::close));   // 规则 7。钩子里不调 System.exit
        try {
            Outbox outbox = app.own("发件箱", new Outbox());  leftOver.forEach(outbox::add);
            app.start(() -> {}, List.of(new StartupTask("resend-notices", 200, new ResendNotices(outbox, notifier))), deadline);
            return new OrderApi(app, outbox);
        } catch (Throwable e) {
            BootLog.error("启动失败", e);
            app.close();  System.exit(1);                    // 规则 4；有非守护线程也要退得掉
            throw new AssertionError();
        }
    }
}
```

### 边界情况

- 空输入或 null：没有任务直接就绪；订单号 null 抛错。
- 重复和重入：`start` 第二次抛错，`close` 重复调无害。任务里不要调 `start`、`close`。
- 并发：任务串行跑。停机钩子和启动线程可同时进 `close`，后到的等先到的。
- 超时后结果不明：通知可能已发出。重启时从业务库重新装载、会再发，接收方要按订单号去重。不理中断的任务停不下来，资源一个不关，由进程退出回收；不经 `App.boot` 调 `start` 的，接到异常要自己退进程。等依赖时卡住的探测不算在内，它那个依赖照关。
- 打开途中收到停机：停机开始后 `own` 会当场关掉并抛错，但钩子可能已结束、进程已退，这次关闭跑不完；构造完到 `own` 之间同样关不到。连外部的东西先 `own` 再连。
- 遮盖是兜底，只认常见写法（链接里的账号口令、`password=`、`"password":"…"`、`Authorization` 等）；遮不住哪些见 [等依赖那页](S14-wait-for-dependencies.md#边界情况)。**任务不要把口令放进异常。** `requireReady` 对外只说没就绪。
- 上限：最坏停机时长 =（项数 + 2）× 关闭时限（多的两项是等准备、等任务退出），要小于平台的停机宽限。记录在内存里，业务里要落库。
- 停机：被信号打断按信号退出（143）。钩子正在跑时 `main` 里的 `System.exit` 只是卡住等结束，钩子不等 `main` 退出，不会互等。失败和信号撞在一起时退出码是 1 或 143。细节见 [退出钩子](../x5/S09-process-shutdown-hook.md)；`kill -9` 时什么都不会跑。

### 和规格卡不一样的地方

- 规格卡要求失败记进报告、按级别决定中不中止。这里一个失败整个启动失败。**这里照本页**：就绪前的必做事项，少一件就不该接流量。可有可无的任务自己接住异常。
- 规格卡按级别分组。这里是单一数值次序且不许重复。任务少时听本页，分多个阶段时听规格卡。

## 两页一起用时

还要先 [等依赖能用](S14-wait-for-dependencies.md) 时，只用本页这一套账本和关闭。三个文件放一个目录：本页骨架原样；那页骨架从分隔线删到末尾；下面的 `BothApp.java`。然后 `javac *.java && java BothApp`。

```text
import java.time.*;
import java.util.*;
final class BothApp {
    record Demo(String name) implements Dependency { public String probe() { return null; } }   // 换成真的
    public static void main(String[] args) {
        long deadline = System.nanoTime() + Duration.ofSeconds(60).toNanos();   // 三段共用
        AppRuntime app = new AppRuntime(Duration.ofSeconds(5));                 // 唯一的账本
        Runtime.getRuntime().addShutdownHook(new Thread(app::close));           // 最先挂
        try {
            Outbox outbox = new Outbox();
            Entry entry = () -> System.out.println("入口已开");                  // 换成真的
            app.start(() -> {
                Readiness.await(List.of(new Demo("db"), new Demo("redis")), Set.of(), deadline,
                        Duration.ofSeconds(1), app::own);
                app.own("发件箱", outbox);
                app.own("入口", entry);                                          // 最后登记、最先关
            }, List.of(new StartupTask("resend-notices", 200, new ResendNotices(outbox, id -> {})),
                    new StartupTask("open-entry", Integer.MAX_VALUE, entry::open)), deadline);
        } catch (Throwable e) {
            BootLog.error("启动失败", e);
            app.close();
            System.exit(1);
        }
    }
}
```

要排空在途请求，可借 [最后开、最先关](../x10/S15-start-last-stop-first.md) 的入口接口：改名 `Inlet`（和本页的 `Entry` 撞名），包成本页的 `Entry`，`open` 调 `start`；`close` 依次停接（端口先等负载均衡摘掉）、`drain`，还有剩就抛错，这些时间合起来要小于关闭时限。这样接只够一个入口，没排空时别的资源照关；要它的规则 5、7，改用它整套启停（没试过怎么接本页）。
