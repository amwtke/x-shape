# 分阶段启动，每个阶段通知一次（SpringApplicationRunListener）

[← 返回](README.md) · [规格卡](../../../shapes/S20-notifier-chain.md) · 实例 [`Z01-02`](cases/Z01-02.md)，贴合 · [`Z01-06`](cases/Z01-06.md)，部分 · [`Z19-12`](cases/Z19-12.md)，部分 · [直接看「照着写」](#照着写)

## 什么时候照它写

服务启动分几步，别的模块要在每一步插手知情；启动成没成，它们必须知道。还要回答探针「活着吗」「能接请求吗」。
例子：支付网关启动时，预热模块、监控、注册中心分别在「配置读完」「端口起来」「可接单」时做事；启动失败要撤掉占位登记。
什么时候别用：业务事件（订单已支付）的广播，用 [发事件通知大家](../../spring/x12/S20-application-event.md)。

## 框架固定的流程

启动主流程在固定的点上喊监听者。从 `try` 开头到启动任务（`callRunners`）跑完，抛错都走「失败」通知；`ready` 单独包一层，它抛错时传的是 `null`，不再喊「失败」：

<!-- src: core/spring-boot/src/main/java/org/springframework/boot/SpringApplication.java:301-327 -->
```java
		SpringApplicationRunListeners listeners = getRunListeners(args);
		listeners.starting(bootstrapContext, this.mainApplicationClass);
		try {
			ApplicationArguments applicationArguments = new DefaultApplicationArguments(args);
			ConfigurableEnvironment environment = prepareEnvironment(listeners, bootstrapContext, applicationArguments);
			Banner printedBanner = printBanner(environment);
			context = createApplicationContext();
			context.setApplicationStartup(this.applicationStartup);
			prepareContext(bootstrapContext, context, environment, listeners, applicationArguments, printedBanner);
			refreshContext(context);
			afterRefresh(context, applicationArguments);
			Duration timeTakenToStarted = startup.started();
			if (this.properties.isLogStartupInfo()) {
				new StartupInfoLogger(this.mainApplicationClass, environment).logStarted(getApplicationLog(), startup);
			}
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
```

`starting` 在 `try` 外面，它抛错直接传出去，也没有「失败」通知。`ready` 在启动任务做完之后才喊；端口则在刷新容器时就开了，比启动任务早。

每个阶段就是按清单挨个调，没有 `try`。一个抛错，后面的收不到：

<!-- src: core/spring-boot/src/main/java/org/springframework/boot/SpringApplicationRunListeners.java:109-121 -->
```java
	private void doWithListeners(String stepName, Consumer<SpringApplicationRunListener> listenerAction) {
		doWithListeners(stepName, listenerAction, null);
	}

	private void doWithListeners(String stepName, Consumer<SpringApplicationRunListener> listenerAction,
			@Nullable Consumer<StartupStep> stepAction) {
		StartupStep step = this.applicationStartup.start(stepName);
		this.listeners.forEach(listenerAction);
		if (stepAction != null) {
			stepAction.accept(step);
		}
		step.end();
	}
```

只有「失败」阶段逐个接异常，只记日志，不盖掉原始错误：

<!-- src: core/spring-boot/src/main/java/org/springframework/boot/SpringApplicationRunListeners.java:89-107 -->
```java
	private void callFailedListener(SpringApplicationRunListener listener,
			@Nullable ConfigurableApplicationContext context, Throwable exception) {
		try {
			listener.failed(context, exception);
		}
		catch (Throwable ex) {
			if (exception == null) {
				ReflectionUtils.rethrowRuntimeException(ex);
			}
			if (this.log.isDebugEnabled()) {
				this.log.error("Error handling failed", ex);
			}
			else {
				String message = ex.getMessage();
				message = (message != null) ? message : "no error message";
				this.log.warn("Error handling failed (" + message + ")");
			}
		}
	}
```

「活着」「可接流量」是阶段走到哪一步顺手发出的状态：

<!-- src: core/spring-boot/src/main/java/org/springframework/boot/context/event/EventPublishingRunListener.java:91-101 -->
```java
	@Override
	public void started(ConfigurableApplicationContext context, @Nullable Duration timeTaken) {
		context.publishEvent(new ApplicationStartedEvent(this.application, this.args, context, timeTaken));
		AvailabilityChangeEvent.publish(context, LivenessState.CORRECT);
	}

	@Override
	public void ready(ConfigurableApplicationContext context, @Nullable Duration timeTaken) {
		context.publishEvent(new ApplicationReadyEvent(this.application, this.args, context, timeTaken));
		AvailabilityChangeEvent.publish(context, ReadinessState.ACCEPTING_TRAFFIC);
	}
```

还没人发过时，读到的缺省是「坏了」和「拒绝流量」：

<!-- src: core/spring-boot/src/main/java/org/springframework/boot/availability/ApplicationAvailability.java:30-40 -->
```java
	default LivenessState getLivenessState() {
		return getState(LivenessState.class, LivenessState.BROKEN);
	}

	/**
	 * Return the {@link ReadinessState} of the application.
	 * @return the readiness state
	 */
	default ReadinessState getReadinessState() {
		return getState(ReadinessState.class, ReadinessState.REFUSING_TRAFFIC);
	}
```

这两个状态谁都能改，没人查。端口可能是随机的，服务器起来之后才发带端口的事件：

<!-- src: module/spring-boot-web-server/src/main/java/org/springframework/boot/web/server/servlet/context/WebServerStartStopLifecycle.java:31-38 -->
```java
	@Override
	public void start() {
		this.webServer.start();
		this.running = true;
		this.applicationContext
			.publishEvent(new ServletWebServerInitializedEvent(this.webServer, this.applicationContext));
	}

```

## 实现者写什么

实现监听接口或订阅对应事件。回调没有返回值，要拦下启动只能抛异常。

## 写错了谁来拦

几乎没人拦。「开始」发过之后，不保证一定等到「就绪」或「失败」（见上面两处；`started`、`ready` 还只在上下文运行时才通知）。一个监听者抛错，同一阶段排在后面的收不到。自己写时不要照抄这几条。

## 照着写

### 规则

1. 阶段是一个固定的枚举，每个阶段对每个监听者最多通知一次，只按固定次序前进。检查：第二次 `start` 抛异常。
2. 通知「开始」之前先把这个监听者记进名单；名单里的每一个，最后收到且只收到「就绪」或「失败」之一。检查：任意阶段注入异常，数两种通知。
3. 就绪之前任何一步抛错（含主流程和监听者，含 `Error`）都算启动失败，原样抛给启动方。检查：端口监听者抛错，进程启动失败。
4. 「失败」和「就绪」两个通知逐个接异常，只记日志；「就绪」之后不再翻成失败。必须做成的事放在就绪之前的阶段。检查：第一个抛错，第二个照样收到。
5. 「活着」「可接流量」只从阶段算出来，没有单独的 set；启动任务全部做完才可接流量，停机排空时仍算活着。检查：类里没有写这两个状态的方法。
6. 某阶段才有的东西（如端口）从那个阶段起随事件给出。检查：就绪事件带端口，开始事件不带。
7. 启动有总期限，用单调时钟，每喊一个监听者前检查剩余时间，超了按启动失败处理。检查：期限设 0，启动失败。
8. 监听者清单启动时定死、名字唯一，并打印出来。检查：重名时构造失败。

### 骨架

示意，已编译；主路径、失败路径另写测试跑过（Java 21）。

<!-- skel -->
```java
import java.time.Duration;
import java.util.*;
import java.util.function.Consumer;
enum Phase { NEW, STARTING, CONFIGURED, STARTED, READY, FAILED, STOPPED }
// 规则 6：port 在 STARTED 起才大于 0
record Stage(Phase phase, int port) {}
interface StartupListener {
    String name();
    default void on(Stage stage) {}                  // STARTING、CONFIGURED、STARTED
    default void ready(Stage stage) {}
    default void failed(Phase at, Throwable cause) {}
}
// close 在任何阶段失败时都会被调，没开过的东西也要能关
interface Gateway { void loadConfig(); int openPort(); default void runStartupTasks() {} void close(); }
final class Startup {
    private final List<StartupListener> listeners;
    private final List<StartupListener> begun = new ArrayList<>();
    private final Consumer<String> log;
    private final long budgetNanos;
    private long startNanos;
    // 规则 5：探针线程只读这一个字段
    private volatile Phase phase = Phase.NEW;
    Startup(List<StartupListener> listeners, Duration budget, Consumer<String> log) {
        // 规则 8：定死、查重、打印
        this.listeners = List.copyOf(listeners);
        if (this.listeners.stream().map(StartupListener::name).distinct().count() != this.listeners.size())
            throw new IllegalStateException("监听者重名");
        this.budgetNanos = budget.toNanos();
        this.log = log;
        log.accept("启动监听者: " + this.listeners.stream().map(StartupListener::name).toList());
    }
    // 规则 5：状态从阶段推出来
    boolean alive() { return phase == Phase.STARTED || phase == Phase.READY || phase == Phase.STOPPED; }
    boolean acceptingTraffic() { return phase == Phase.READY; }
    synchronized void start(Gateway gateway) {
        // 规则 1：只能启动一次
        if (phase != Phase.NEW) throw new IllegalStateException("已经启动过: " + phase);
        startNanos = System.nanoTime();
        int port = 0;
        try {
            enter(Phase.STARTING, port);
            gateway.loadConfig();
            enter(Phase.CONFIGURED, port);
            port = gateway.openPort();
            enter(Phase.STARTED, port);
            // 规则 3、5：启动任务失败也是启动失败，做完才就绪
            gateway.runStartupTasks();
            checkDeadline();
        } catch (Throwable cause) {
            // 规则 3：就绪前任何错都是启动失败
            fail(gateway, cause);
            throw cause;
        }
        phase = Phase.READY;
        Stage ready = new Stage(Phase.READY, port);
        // 规则 4：已经就绪，抛错只记日志
        for (StartupListener l : begun) quietly(l, "ready", () -> l.ready(ready));
    }
    private void enter(Phase next, int port) {
        phase = next;
        Stage stage = new Stage(next, port);
        for (StartupListener l : listeners) {
            checkDeadline();
            // 规则 2：先记名单，再通知开始
            if (next == Phase.STARTING) begun.add(l);
            l.on(stage);
        }
    }
    private void checkDeadline() {
        // 规则 7：单调时钟
        if (System.nanoTime() - startNanos >= budgetNanos)
            throw new IllegalStateException("启动超过总期限，停在 " + phase);
    }
    private void fail(Gateway gateway, Throwable cause) {
        Phase at = phase;
        phase = Phase.FAILED;
        // 规则 2、4：名单里的每一个都收到失败，互不连累
        for (StartupListener l : begun) quietly(l, "failed", () -> l.failed(at, cause));
        try {
            gateway.close();
        } catch (Throwable t) {
            if (t != cause) cause.addSuppressed(t);   // 同一个对象不能自己压自己
        }
    }
    private void quietly(StartupListener l, String what, Runnable call) {
        try {
            call.run();
        } catch (Throwable t) {
            log.accept(l.name() + " 处理 " + what + " 通知失败: " + t.getClass().getName());
        }
    }
    synchronized void stop(Gateway gateway) {
        if (phase != Phase.READY) return;
        phase = Phase.STOPPED;       // 先摘流量，再关端口
        gateway.close();
    }
}
final class Warmup implements StartupListener {
    public String name() { return "warmup"; }
    public void on(Stage stage) { if (stage.phase() == Phase.CONFIGURED) { /* 预热支付渠道 */ } }
}
final class Registry implements StartupListener {
    private boolean placeholder;
    public String name() { return "registry"; }
    public void on(Stage stage) { if (stage.phase() == Phase.STARTING) placeholder = true; }
    public void ready(Stage stage) { System.out.println("注册上线，端口 " + stage.port()); }
    public void failed(Phase at, Throwable cause) {
        if (placeholder) System.out.println("撤掉占位登记，失败于 " + at);
    }
}
final class PaymentGatewayMain {   // 装配与调用方
    static Startup boot(Gateway gateway) {
        Startup startup = new Startup(List.of(new Registry(), new Warmup()),
                Duration.ofSeconds(60), System.out::println);
        startup.start(gateway);
        return startup;
    }
}
```

### 边界情况

- 空输入或 null：清单为 null 或含 null 构造失败；空清单正常启动。
- 重入与重复：第二次 `start` 抛异常；监听者里回调 `start` 同样抛异常（锁可重入，阶段已不是 NEW）。监听者里不要调 `stop`。
- 并发：`start`、`stop` 加锁串行；探针只读 `volatile` 字段，不会被启动过程卡住。
- 失败或超时：期限只在两个监听者之间检查，一个监听者自己卡住拦不下来；启动任务做完后再查一次，但卡住同样拦不下来；会卡的调用自己带超时。失败通知本身不受期限限制。
- 中断：骨架没有处理，监听者里等待时被中断要还原中断标记并抛异常，按启动失败走。数量上限：不涉及。
- 长时间运行：就绪后只剩两个状态可读。启动阶段本身不需要「活着」为真：部署平台的存活探针要等启动探针通过后再开，否则慢启动会被杀掉。运行中出故障要摘流量，骨架没有处理。

### 和规格卡不一样的地方

- 规格卡的事前事件可否决、配回滚事件。这里监听者抛异常就是启动失败，「失败」通知充当回滚事件，发给所有被通知过「开始」的（包括抛错的那个）。听本页：启动时拿没拿到资源说不清，撤回要做成可重复调用。
- 规格卡允许按优先级排订阅者；本页按清单顺序，业务不得依赖先后。
- Spring Boot 在 `ready` 抛错时让启动失败。本页改为只记日志，好让每个监听者只收到一个结局。听本页。
