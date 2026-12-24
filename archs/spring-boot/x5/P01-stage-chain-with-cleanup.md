# 阶段挨个跑，停在哪说清，临时物必清（Lifecycle）

[← 返回](README.md) · [规格卡](../../../shapes/examples/P01-myluncher.md) · 实例 [`Z11-15`](cases/Z11-15.md)、[`Z11-14`](cases/Z11-14.md)、[`Z11-16`](cases/Z11-16.md)，都是部分

## 什么时候照它写

一串耗时的阶段按固定顺序跑，后一段吃前一段的产物；中间会造出一堆临时东西，成败都得清掉。
业务例子：商户日结，下载流水、核对、生成报表、上传，中间有工作目录和半成品文件。
别用：每一步都要能撤回时用[可逆步骤](../../spring/x5/S08-lifecycle-rollback-on-failure.md)。进程中途没了也要接着做完，看 [X15](../x15/README.md)。

## 框架固定的流程

阶段写死在一个方法里挨个跑，一个抛错后面全不跑。跳过某段要记日志说明原因：

<!-- src: buildpack/spring-boot-buildpack-platform/src/main/java/org/springframework/boot/buildpack/platform/build/Lifecycle.java:152-175 -->
```java
void execute() throws IOException {
	Assert.state(!this.executed, "Lifecycle has already been executed");
	this.executed = true;
	this.log.executingLifecycle(this.request, this.lifecycleVersion, this.buildCache);
	if (this.request.isCleanCache()) {
		deleteCache(this.buildCache);
	}
	if (this.request.isTrustBuilder()) {
		run(createPhase());
	}
	else {
		run(analyzePhase());
		run(detectPhase());
		if (!this.request.isCleanCache()) {
			run(restorePhase());
		}
		else {
			this.log.skippingPhase("restorer", "because 'cleanCache' is enabled");
		}
		run(buildPhase());
		run(exportPhase());
	}
	this.log.executedLifecycle(this.request);
}
```

每段建一个容器，退出码非零就抛带阶段名的异常，容器在 `finally` 里删：

<!-- src: buildpack/spring-boot-buildpack-platform/src/main/java/org/springframework/boot/buildpack/platform/build/Lifecycle.java:369-384 -->
```java
private void run(Phase phase) throws IOException {
	Consumer<LogUpdateEvent> logConsumer = this.log.runningPhase(this.request, phase.getName());
	ContainerConfig containerConfig = ContainerConfig.of(this.builder.getName(), phase::apply);
	ContainerReference reference = createContainer(containerConfig, phase.requiresApp());
	try {
		this.docker.container().start(reference);
		this.docker.container().logs(reference, logConsumer::accept);
		ContainerStatus status = this.docker.container().wait(reference);
		if (status.getStatusCode() != 0) {
			throw new BuilderException(phase.getName(), status.getStatusCode());
		}
	}
	finally {
		this.docker.container().remove(reference, true);
	}
}
```

外层：临时的构建镜像装进去之后，用完在 `finally` 里删。

<!-- src: buildpack/spring-boot-buildpack-platform/src/main/java/org/springframework/boot/buildpack/platform/build/Builder.java:167-182 -->
```java
private void executeLifecycle(BuildRequest request, EphemeralBuilder builder) throws IOException {
	try (Lifecycle lifecycle = new Lifecycle(this.log, this.docker, getDockerHost(), request, builder)) {
		executeLifecycle(builder, lifecycle);
	}
}

private void executeLifecycle(EphemeralBuilder builder, Lifecycle lifecycle) throws IOException {
	ImageArchive archive = builder.getArchive(lifecycle.getApplicationDirectory());
	this.docker.image().load(archive, UpdateListener.none());
	try {
		lifecycle.execute();
	}
	finally {
		this.docker.image().remove(builder.getName(), true);
	}
}
```

全部阶段跑完才打标签、推送：

<!-- src: buildpack/spring-boot-buildpack-platform/src/main/java/org/springframework/boot/buildpack/platform/build/Builder.java:119-123 -->
```java
executeLifecycle(request, ephemeralBuilder);
tagImage(request.getName(), request.getTags());
if (request.isPublish()) {
	pushImages(request.getName(), request.getTags());
}
```

## 实现者写什么

临时物挂在 `close()` 上，由 try-with-resources 保证调到。删哪些是手写的两行，新增一种临时物要记得自己加：

<!-- src: buildpack/spring-boot-buildpack-platform/src/main/java/org/springframework/boot/buildpack/platform/build/Lifecycle.java:405-417 -->
```java
public void close() throws IOException {
	deleteCache(this.layers);
	deleteCache(this.application);
}

private void deleteCache(Cache cache) throws IOException {
	if (cache.getVolume() != null) {
		deleteVolume(cache.getVolume().getVolumeName());
	}
	if (cache.getBind() != null) {
		deleteBind(cache.getBind());
	}
}
```

删本地目录失败只记一条警告，不让构建失败：

<!-- src: buildpack/spring-boot-buildpack-platform/src/main/java/org/springframework/boot/buildpack/platform/build/Lifecycle.java:423-430 -->
```java
private void deleteBind(LocalCache.Bind bind) {
	try {
		FileSystemUtils.deleteRecursively(Path.of(bind.getSource()));
	}
	catch (Exception ex) {
		this.log.failedCleaningWorkDir(bind, ex);
	}
}
```

## 写错了谁来拦

- 同一个 `Lifecycle` 跑第二次：`execute` 开头断言抛错。
- 阶段顺序、漏配清理：没人查。
- 已经落地的东西不撤：构建缓存和启动缓存是有意保留的；打标签或推送失败时，前面导出的镜像还在（推断：代码里没有删它的动作）。
- 清理不止一样时，自己写要每项单独 `try`，失败挂在原错下面（规则 4、5）。

## 照着写

### 规则

1. 阶段是一张有序清单，装配时查空清单和重名。检查：重名启动失败。
2. 阶段返回退出码，非零或抛错就停，错误里带阶段名、退出码和没跑的阶段。检查：第二段返回 3，结果里能看到这些。
3. 临时物先登记再创建，清理动作对“本来就没建出来”无害。检查：创建到一半抛错，仍被清掉。
4. 不管成败都清，按登记反序，每项单独 `try`。检查：让一项清理抛错，其余仍执行。
5. 清理失败不盖原错：挂成附带异常并列进结果；阶段全成功时清理失败只报告，不改成失败。检查：两边都抛错，看到的是阶段的错。
6. 已经落地的成果逐条记下，结果里写明保留了哪些。检查：上传后下一段失败，结果里有那个文件名。
7. 整条链一个总期限，用单调时钟；到期中断当前阶段、等它退出（有限时间），仍不退出就不删它的临时物并报出来。子进程不会因为线程被中断而结束：用 `exec` 起，输出写文件（管道没人读会卡死），退出前杀掉并等它死。检查：让一段睡很久，按时返回且子进程已不在。
8. 跳过某段要给原因并记下来，不悄悄跳。检查：结果里能看到跳过原因。

### 骨架

示意，已编译；主路径、失败路径另写测试跑过（Java 21）。

<!-- skel -->
```java
import java.util.*;
import java.util.concurrent.*;
interface Cleanup { void run() throws Exception; }
interface Work { int run(RunContext ctx) throws Exception; }
record Stage(String name, Work work, String skipReason) { }
record Report(boolean ok, String stoppedAt, int exitCode, List<String> notRun, List<String> kept,
              List<String> skipped, List<String> cleanupFailures, Throwable error) { }
final class RunContext {
    final Deque<Map.Entry<String, Cleanup>> temps = new ConcurrentLinkedDeque<>();
    final List<String> kept = new CopyOnWriteArrayList<>();
    // 规则 3：先登记，再让调用方去创建
    void temp(String name, Cleanup cleanup) { temps.push(Map.entry(name, cleanup)); }
    // 规则 6：落地的成果记下来
    void landed(String what) { kept.add(what); }
    // 规则 7：输出写文件不留管道；被中断时杀掉子进程并等它死，之后才轮到清理
    static int exec(java.nio.file.Path out, String... command) throws Exception {
        Process p = new ProcessBuilder(command).redirectErrorStream(true).redirectOutput(out.toFile()).start();
        try {
            p.getOutputStream().close(); return p.waitFor();
        } finally {
            if (p.isAlive()) {
                p.descendants().forEach(ProcessHandle::destroyForcibly); p.destroyForcibly().onExit().join();
            }
        }
    }
}
final class Pipeline {
    private final List<Stage> stages;
    private final long budgetNanos;
    private final long graceNanos;
    // 规则 1：装配时查
    Pipeline(List<Stage> stages, long budgetMillis, long graceMillis) {
        this.stages = List.copyOf(stages);
        if (this.stages.isEmpty()) throw new IllegalArgumentException("没有阶段");
        Set<String> names = new HashSet<>();
        for (Stage s : this.stages) if (!names.add(s.name())) throw new IllegalArgumentException("阶段重名: " + s.name());
        budgetNanos = TimeUnit.MILLISECONDS.toNanos(budgetMillis);
        graceNanos = TimeUnit.MILLISECONDS.toNanos(graceMillis);
    }
    Report run() {
        RunContext ctx = new RunContext();
        ExecutorService worker = Executors.newSingleThreadExecutor(Thread.ofPlatform().daemon().factory());
        long deadline = System.nanoTime() + budgetNanos;
        List<String> skipped = new ArrayList<>(), notRun = new ArrayList<>();
        String stoppedAt = null; Throwable error = null;
        int exit = 0; boolean interrupted = false;
        for (Stage s : stages) {
            if (stoppedAt != null) { notRun.add(s.name()); continue; }
            // 规则 8：跳过带原因
            if (s.skipReason() != null) { skipped.add(s.name() + ": " + s.skipReason()); continue; }
            try {
                // 规则 7：只给剩下的时间
                long left = deadline - System.nanoTime();
                if (left <= 0) throw new TimeoutException("总期限已到");
                Future<Integer> f = worker.submit(() -> s.work().run(ctx));
                exit = f.get(left, TimeUnit.NANOSECONDS);
                // 规则 2：非零即停
                if (exit != 0) {
                    stoppedAt = s.name();
                    error = new IllegalStateException("阶段 " + s.name() + " 退出码 " + exit);
                }
            } catch (ExecutionException | TimeoutException | InterruptedException e) {
                interrupted |= e instanceof InterruptedException;
                stoppedAt = s.name();
                error = e instanceof ExecutionException ? e.getCause() : e;
                exit = -1;
            }
        }
        // 规则 7：中断当前阶段并限时等它退出
        worker.shutdownNow();
        boolean stopped = false;
        long graceEnd = System.nanoTime() + graceNanos;
        while (!stopped && graceEnd - System.nanoTime() > 0) {
            try { stopped = worker.awaitTermination(graceEnd - System.nanoTime(), TimeUnit.NANOSECONDS); }
            catch (InterruptedException e) { interrupted = true; }
        }
        List<String> failures = stopped ? clean(ctx, error)
                : List.of("阶段还在跑，临时物没删: " + ctx.temps.stream().map(Map.Entry::getKey).toList());
        if (interrupted) Thread.currentThread().interrupt();
        return new Report(stoppedAt == null, stoppedAt, exit, notRun, List.copyOf(ctx.kept), skipped, failures, error);
    }
    private List<String> clean(RunContext ctx, Throwable primary) {
        List<String> failures = new ArrayList<>(); boolean wasInterrupted = Thread.interrupted();
        // 规则 4：反序，逐个 try
        for (Map.Entry<String, Cleanup> t = ctx.temps.poll(); t != null; t = ctx.temps.poll()) {
            try {
                t.getValue().run();
            } catch (Throwable e) {
                failures.add(t.getKey() + ": " + e.getClass().getSimpleName());
                // 规则 5：挂在原错下面
                if (primary != null && primary != e) primary.addSuppressed(e);
            }
        }
        if (wasInterrupted) Thread.currentThread().interrupt();
        return failures;
    }
}
interface SettlementGateway {
    void download(String merchant, java.nio.file.Path to) throws Exception;
    int reconcile(java.nio.file.Path file) throws Exception;
    void upload(java.nio.file.Path file) throws Exception;
}
// 装配和调用方：商户日结
final class DailySettlement {
    static Report settle(SettlementGateway gw, String merchant, boolean dryRun) {
        java.nio.file.Path dir = java.nio.file.Path.of(System.getProperty("java.io.tmpdir"), "settle-" + UUID.randomUUID());
        java.nio.file.Path file = dir.resolve("flow.csv");
        java.nio.file.Path sorted = dir.resolve("report.txt");
        List<Stage> stages = List.of(
                new Stage("下载", ctx -> {
                    ctx.temp("工作目录", () -> java.nio.file.Files.deleteIfExists(dir));
                    ctx.temp("流水文件", () -> java.nio.file.Files.deleteIfExists(file));
                    java.nio.file.Files.createDirectory(dir);
                    gw.download(merchant, file); return 0;
                }, null),
                new Stage("核对", ctx -> gw.reconcile(file), null),
                new Stage("生成报表", ctx -> {
                    ctx.temp("报表", () -> java.nio.file.Files.deleteIfExists(sorted)); return RunContext.exec(sorted, "sort", file.toString());
                }, null),
                new Stage("上传", ctx -> {
                    gw.upload(file); ctx.landed("渠道侧对账文件 " + merchant); return 0;
                }, dryRun ? "试跑不上传" : null));
        return new Pipeline(stages, 600_000, 5_000).run();
    }
}
```

### 边界情况

- 空输入或 null：空清单装配报错；阶段清单里有 null 时 `List.copyOf` 抛错。
- 重复或重入：每次 `run` 用新的上下文；同一商户同时跑两次，骨架没有处理，业务里要加按商户的唯一占位。
- 并发：阶段串行，只有一个工作线程。
- 失败或超时后结果不明：超时或抛错停在上传这类阶段时，对方可能已经收到，`kept` 里没有它；业务里要按业务号去对方查。
- 数量或时间上限：总期限加停止宽限；清理动作自己卡住没有期限，业务里要给每个清理设超时。
- 长时间运行：进程被杀，临时物留在原地，业务里要有启动时扫残留的动作。

### 和规格卡不一样的地方

- 规格卡步骤靠同一个上下文对象传话；框架靠挂载卷。这里照规格卡。
- 规格卡没管临时物和总期限。这里照本页：阶段链常带半成品和外部进程，不清会堆积。
- 规格卡没说清理失败和原错谁优先。听本页规则 5。
