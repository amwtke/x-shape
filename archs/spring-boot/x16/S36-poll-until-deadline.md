# 隔一会儿问一次，到期就收场（StartMojo）

[← 返回](README.md) · [规格卡](../../../shapes/S36-request-deadline.md) · 实例 [`Z12-08`](cases/Z12-08.md)，部分；同类 [`Z13-17`](cases/Z13-17.md)、[`Z11-13`](cases/Z11-13.md)，部分；[`Z07-08`](../x2/cases/Z07-08.md)，部分 · [直接看「照着写」](#照着写)

缺什么：到点做什么写死在循环外面，没有给实现者的处置回调。

## 什么时候照它写

对方做完不会通知你，只能隔一会儿去问；问多久有上限。业务例子：发布时拉起新版风控服务，等它就绪才切支付流量；起不来就停掉它并告警。
什么时候别用：对方能回调，照 [请求期限](../../spring/x16/S36-async-timeout.md)；正卡在一个调用里出不来，照 [看门狗](S36-watchdog-for-blocking-call.md)。

## 框架固定的流程

插件起子进程后反复问「好了吗」。回调返回 `null` 表示还没好，次数用完抛异常：

<!-- src: build-plugin/spring-boot-maven-plugin/src/main/java/org/springframework/boot/maven/StartMojo.java:255-276 -->
```java
public <T> T execute(long wait, int maxAttempts, Callable<@Nullable T> callback) throws Exception {
	getLog().debug("Waiting for spring application to start...");
	for (int i = 0; i < maxAttempts; i++) {
		T result = callback.call();
		if (result != null) {
			return result;
		}
		String message = "Spring application is not ready yet, waiting " + wait + "ms (attempt " + (i + 1) + ")";
		getLog().debug(message);
		synchronized (this.lock) {
			try {
				this.lock.wait(wait);
			}
			catch (InterruptedException ex) {
				Thread.currentThread().interrupt();
				throw new IllegalStateException("Interrupted while waiting for Spring Boot app to start.");
			}
		}
	}
	throw new MojoExecutionException(
			"Spring application did not start before the configured timeout (" + (wait * maxAttempts) + "ms");
}
```

超时上限是「次数 × 间隔」算出来的，每次问花掉的时间不算在里面。这个循环前后跑两轮（先连管理端口，再问是否就绪），各算各的次数。
没等到就请子进程退出，再抛：

<!-- src: build-plugin/spring-boot-maven-plugin/src/main/java/org/springframework/boot/maven/StartMojo.java:131-141 -->
```java
protected void run(JavaProcessExecutor processExecutor, File workingDirectory, List<String> args,
		Map<String, String> environmentVariables) throws MojoExecutionException, MojoFailureException {
	RunProcess runProcess = processExecutor.runAsync(workingDirectory, args, environmentVariables);
	try {
		waitForSpringApplication();
	}
	catch (MojoExecutionException | MojoFailureException ex) {
		runProcess.kill();
		throw ex;
	}
}
```

只接这两类异常。等待方法会把别的 `Exception` 包成这两类（`StartMojo.java:207-228`），`Error` 会漏过去。`kill()` 只调 `destroy()`（请它退出，不强杀），然后不限时等它退出（`RunProcess.java:145-159`）。自己写时收尾要放在所有失败出口上，并补上限时和强杀。

另一种写法按时间算期限（远端重启后刷新浏览器）：

<!-- src: module/spring-boot-devtools/src/main/java/org/springframework/boot/devtools/remote/client/DelayedLiveReloadTrigger.java:74-91 -->
```java
public void run() {
	try {
		Thread.sleep(this.shutdownTime);
		long start = System.currentTimeMillis();
		while (!isUp()) {
			long runTime = System.currentTimeMillis() - start;
			if (runTime > this.timeout) {
				return;
			}
			Thread.sleep(this.sleepTime);
		}
		logger.info("Remote server has changed, triggering LiveReload");
		this.liveReloadServer.triggerReload();
	}
	catch (InterruptedException ex) {
		Thread.currentThread().interrupt();
	}
}
```

到点直接 `return`，不记日志，调用方分不出「好了」和「放弃了」。期限只在两次探测之间看。

等几个依赖服务的端口可用，整批共用一个期限，超时带上每个服务的原因：

<!-- src: core/spring-boot-docker-compose/src/main/java/org/springframework/boot/docker/compose/lifecycle/ServiceReadinessChecks.java:62-76 -->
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
```

反过来等对方退出也是这个形状：按 Ctrl-C 后每 500 毫秒看一次子进程，最多 5 秒，还活着就 `destroy()`（同样只是请它退出），再不限时等（`RunProcess.java:113-159`）。

上面两段按时间算期限的写法和 `RunProcess` 都用墙上时钟（`clock.instant()`、`currentTimeMillis`），系统校时会让期限变长或变短。

## 实现者写什么

`StartMojo` 的使用者调等待长短靠 `wait`、`maxAttempts`；怎样算就绪由应用里的管理接口回答，「接口还不存在」算没好，其余错误直接抛（`SpringApplicationAdminClient.java:52-68`）。
依赖服务那一路只能调时长，或给服务打标签跳过检查。

## 写错了谁来拦

- 次数用完：`StartMojo` 抛异常；`wait`、`maxAttempts` 的值不校验。
- 依赖服务超时：抛 `ReadinessTimeoutException`。
- 远端重启探测超时：没有任何提示。
- 打了跳过标签的服务不检查，只当它已就绪。
- 单次探测的超时靠各家客户端自己配，循环不管。

## 照着写

### 规则

1. 期限是一个时刻，用单调时钟算剩余时间，不用「次数 × 间隔」。单次探测超时和每次睡眠都取它与剩余时间里小的那个；探测放在另一个线程里限时等，它不守超时也拖不住调用方。检查：探测故意永不返回，仍按期限收场。
2. 探测答三种：好了、还没、确定不会好了。只有认得出的「还没起来」算「还没」，认不出的异常按确定失败。检查：配错密码，立刻失败，不等满期限。
3. 问之前先看对方死没死；死了就再问最后一次，不好就立刻收场。检查：对方启动即崩，几秒内报错。
4. 到期、确定失败、对方已死、被中断，走同一个收尾：先停掉对方，再告警，最后抛错。检查：四种情况跑完都没有残留进程。
5. 停对方分两步：先请它退出，限时等；不退就强杀，再限时等；仍在就告警。检查：对方忽略退出信号，收尾照样结束。
6. 只有「好了」才正常返回；放弃一定抛异常，带原因、已等多久。检查：没有静默 `return`。
7. 被中断要还原中断标记；收尾里的限时等待不能被这个标记打断。检查：中断后对方被停掉，线程标记仍在。
8. 参数启动时校验；同一个对象同时只许一个人在等，用一步操作占住。检查：间隔配 0 启动失败；并发调两次，第二次立刻报错。

### 骨架

示意，已编译；主路径、失败路径另写测试跑过（Java 21）。

<!-- skel -->
```java
import java.time.*;
import java.util.*;
import java.util.concurrent.*;

enum Status { READY, NOT_YET, FAILED }
interface Target {
    String name();
    boolean alive();
    // 规则 2：三种回答；应当遵守传入的超时，自己超时了回 NOT_YET
    Status probe(Duration timeout) throws InterruptedException;
    void stop(Duration grace);   // 放弃时停掉对方；停不了的留空，靠告警和核对
}
interface Alerts { void raise(String message); }
final class NotReadyException extends RuntimeException {
    NotReadyException(String message, Throwable cause) { super(message, cause); }
}
record Waiting(Duration budget, Duration interval, Duration probeTimeout, Duration grace) {
    Waiting {                                        // 规则 8：启动时校验
        if (!budget.isPositive() || !interval.isPositive() || !probeTimeout.isPositive()
                || !grace.isPositive() || interval.compareTo(budget) >= 0)
            throw new IllegalArgumentException("等待参数不合法");
    }
}
final class ReadinessGate {
    private final Waiting cfg;
    private final Alerts alerts;
    private final Set<String> inFlight = ConcurrentHashMap.newKeySet();
    ReadinessGate(Waiting cfg, Alerts alerts) { this.cfg = cfg; this.alerts = alerts; }
    // 规则 6：正常返回就是好了，其余一律抛
    void await(Target target) {
        // 规则 8：一步占住
        if (!inFlight.add(target.name())) throw new IllegalStateException("已经有人在等 " + target.name());
        try {
            poll(target);
        } finally {
            inFlight.remove(target.name());
        }
    }
    private void poll(Target target) {
        long start = System.nanoTime();              // 规则 1：单调时钟
        String why;
        Throwable cause = null;
        try {
            if ((why = ask(target, start + cfg.budget().toNanos())) == null) return;
        } catch (InterruptedException e) {
            why = "等待被中断";
            cause = e;
            Thread.currentThread().interrupt();      // 规则 7
        } catch (ExecutionException e) {
            why = "探测出错";                        // 规则 2：认不出的按确定失败
            cause = e.getCause();
        } catch (RuntimeException | Error e) {       // 规则 4：Error 也要走收尾
            why = "探测出错";
            cause = e;
        }
        throw giveUp(target, start, why, cause);
    }
    private String ask(Target target, long deadline) throws InterruptedException, ExecutionException {   // 好了返回 null
        while (true) {
            long left = deadline - System.nanoTime();
            if (left <= 0) return "到期，一直没好";
            boolean alive = target.alive();          // 规则 3：先看死活再问，免得漏掉刚做完就退出的
            Status status = probe(target, min(cfg.probeTimeout(), left));  // 规则 1
            if (status == Status.READY) return null;
            if (status == Status.FAILED) return "对方明确失败";
            if (!alive) return "对方已经退出";
            left = deadline - System.nanoTime();
            if (left > 0) Thread.sleep(min(cfg.interval(), left));         // 规则 1：不睡过头
        }
    }
    // 规则 1：另起线程限时等；不理会取消的探测会留下一个后台线程
    private static Status probe(Target target, Duration timeout) throws InterruptedException, ExecutionException {
        FutureTask<Status> task = new FutureTask<>(() -> target.probe(timeout));
        Thread.ofPlatform().daemon().name("probe-" + target.name()).start(task);
        try {
            return task.get(timeout.toNanos(), TimeUnit.NANOSECONDS);
        } catch (TimeoutException e) {
            return Status.NOT_YET;
        } finally {
            task.cancel(true);
        }
    }
    // 规则 4：唯一的收尾：停、告警、交回异常
    private NotReadyException giveUp(Target target, long start, String why, Throwable cause) {
        long waited = Duration.ofNanos(System.nanoTime() - start).toMillis();
        NotReadyException failure = new NotReadyException(
                target.name() + " 未就绪：" + why + "，已等 " + waited + "ms", cause);
        boolean interrupted = Thread.interrupted();  // 规则 7：清掉标记，限时等待才等得住
        attempt(failure, () -> target.stop(cfg.grace()));
        attempt(failure, () -> alerts.raise(failure.getMessage()));
        if (interrupted) Thread.currentThread().interrupt();
        return failure;
    }
    private static void attempt(Exception failure, Runnable step) {
        try {
            step.run();
        } catch (RuntimeException e) {
            failure.addSuppressed(e);
        }
    }
    private static Duration min(Duration a, long nanos) {
        return a.toNanos() <= nanos ? a : Duration.ofNanos(nanos);
    }
}
interface HealthCheck { Status ask(Duration timeout) throws InterruptedException; }
record ProcessTarget(String name, Process process, HealthCheck health) implements Target {
    public boolean alive() { return process.isAlive(); }
    public Status probe(Duration timeout) throws InterruptedException { return health.ask(timeout); }
    // 规则 5：先请退出，再强杀，两步都限时
    public void stop(Duration grace) {
        try {
            process.destroy();
            if (process.waitFor(grace.toMillis(), TimeUnit.MILLISECONDS)) return;
            process.destroyForcibly();
            if (!process.waitFor(grace.toMillis(), TimeUnit.MILLISECONDS))
                throw new IllegalStateException("杀不掉，pid " + process.pid());
        } catch (InterruptedException e) {
            process.destroyForcibly();
            Thread.currentThread().interrupt();
        }
    }
}
final class Release {
    private final ReadinessGate gate;
    Release(ReadinessGate gate) { this.gate = gate; }
    static Release wire(Alerts alerts) {
        return new Release(new ReadinessGate(new Waiting(Duration.ofSeconds(60), Duration.ofMillis(500),
                Duration.ofSeconds(2), Duration.ofSeconds(5)), alerts));
    }
    void rollOut(Target newRiskService, Runnable switchPaymentTraffic) {
        gate.await(newRiskService);                  // 抛了就不会走到切流量
        switchPaymentTraffic.run();
    }
}
```

### 边界情况

- 空输入或 null：骨架没有处理，装配时要保证对象非空。
- 重复或重入：同名对象正在等，第二个调用立刻报错。
- 并发：占位是一步操作，只管本进程；多实例发布要在库里占。
- 失败或超时后结果不明：停不掉的对方（别人的系统在办的退款）`stop` 留空，业务里记「结果不明」去核对，不能当失败。
- 数量或时间上限：总时间约是期限加两倍收尾宽限（`ProcessTarget`）。自己写的 `stop`、`alerts.raise` 要自带超时，骨架不限它们。
- 期限那一刻：期限前发出的探测回「好了」算成功；睡到期限后不再补问，这时刚好就绪也算超时。
- 探测卡死：调用方按时收场；探测线程若不理会中断会留着，反复发布会越积越多，客户端超时仍要配。
- 启动脚本：`destroy`、`destroyForcibly` 只管直接子进程，脚本再拉起的进程会留下。脚本里用 `exec`，或在 `stop` 里连 `process.descendants()` 一起收。
- 等多个依赖：逐个 `await` 会各拿一份期限；要整批共用就做成一个 `Target`，`probe` 里全问一遍并记下谁没好。
- 长时间运行：占着当前线程。分钟级以上、重启后还要接着等的，落库交给定时任务（骨架没有处理）。

### 和规格卡不一样的地方

- 规格卡要框架持有定时器、到点调回调；这里是调用线程自己问。对方不会回调时照本页。
- 规格卡允许回调答「再等等」；本页到期就收场，要多等就调大期限。听本页：少一个无限延长的口子。
- 框架到点的处置写死。听规格卡：处置由实现者写（`stop`）。
