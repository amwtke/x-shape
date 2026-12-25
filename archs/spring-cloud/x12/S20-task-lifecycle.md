# 开始通知一次，结束带结局再通知（TaskExecutionListener）

[← 返回](README.md) · [规格卡](../../../shapes/S20-notifier-chain.md) · 实例 [`Z29-02`](cases/Z29-02.md)，贴合 · [`Z02-09`](cases/Z02-09.md)，部分

## 什么时候照它写

一个任务或一次请求有头有尾，几个旁听模块要在开头和结尾各做一件事，结尾还要知道成了没有。
例子：每晚的支付对账任务，开始时占运行标记、记审计，结束时不管成败都要放标记、记指标、失败时告警。
什么时候别用：只在事情做完后知会一声，用 [发事件通知大家](../../spring/x12/S20-application-event.md)；要在事情发生前说不，用 S22。

## 框架固定的流程

任务开始时拼一次监听者清单，之后三个点都用它：

<!-- src: spring-cloud-task/spring-cloud-task-core/src/main/java/org/springframework/cloud/task/listener/TaskLifecycleListener.java:260-265 -->
```java
				this.taskExecutionListeners = new ArrayList<>();
				this.taskListenerExecutorObjectFactory.getObject();
				if (!CollectionUtils.isEmpty(this.taskExecutionListenersFromContext)) {
					this.taskExecutionListeners.addAll(this.taskExecutionListenersFromContext);
				}
				this.taskExecutionListeners.add(this.taskListenerExecutorObjectFactory.getObject());
```

开始通知把清单倒过来调。整个循环外一个 `try`：一个抛错，后面的不再调，异常原样抛出，任务按失败收尾。

<!-- src: spring-cloud-task/spring-cloud-task-core/src/main/java/org/springframework/cloud/task/listener/TaskLifecycleListener.java:310-330 -->
```java
	private TaskExecution invokeOnTaskStartup(TaskExecution taskExecution) {
		this.taskObservations.onTaskStartup(taskExecution);
		TaskExecution listenerTaskExecution = getTaskExecutionCopy(taskExecution);
		List<TaskExecutionListener> startupListenerList = new ArrayList<>(this.taskExecutionListeners);
		if (!CollectionUtils.isEmpty(startupListenerList)) {
			try {
				Collections.reverse(startupListenerList);
				for (TaskExecutionListener taskExecutionListener : startupListenerList) {
					taskExecutionListener.onTaskStartup(listenerTaskExecution);
				}
			}
			catch (Throwable currentListenerException) {
				logger.error(currentListenerException);
				this.listenerFailed = true;
				this.taskExecution.setErrorMessage(currentListenerException.getMessage());
				this.listenerException = currentListenerException;
				throw currentListenerException;
			}
		}
		return listenerTaskExecution;
	}
```

收尾时先算好退出码，有失败原因就发「失败」，然后一定发「结束」，最后落库：

<!-- src: spring-cloud-task/spring-cloud-task-core/src/main/java/org/springframework/cloud/task/listener/TaskLifecycleListener.java:200-208 -->
```java
			this.taskExecution.setExitCode(calcExitStatus());
			if (this.applicationFailedException != null) {
				setExitMessage(invokeOnTaskError(this.taskExecution, this.applicationFailedException));
			}

			setExitMessage(invokeOnTaskEnd(this.taskExecution));
			this.taskRepository.completeTaskExecution(this.taskExecution.getExecutionId(),
					this.taskExecution.getExitCode(), this.taskExecution.getEndTime(),
					this.taskExecution.getExitMessage(), this.taskExecution.getErrorMessage());
```

两个要注意的地方：
- 开始阶段抛错也走这段收尾，所以没收到过「开始」的监听者同样可能收到「失败」和「结束」。监听者自己要受得住。
- 结束和失败按正序调，`try` 同样在循环外：

<!-- src: spring-cloud-task/spring-cloud-task-core/src/main/java/org/springframework/cloud/task/listener/TaskLifecycleListener.java:336-354 -->
```java
		TaskExecution listenerTaskExecution = getTaskExecutionCopy(taskExecution);
		if (this.taskExecutionListeners != null) {
			try {
				for (TaskExecutionListener taskExecutionListener : this.taskExecutionListeners) {
					taskExecutionListener.onTaskEnd(listenerTaskExecution);
				}
			}
			catch (Throwable listenerException) {
				String errorMessage = stackTraceToString(listenerException);
				if (StringUtils.hasText(listenerTaskExecution.getErrorMessage())) {
					errorMessage = String.format("%s :Task also threw this Exception: %s", errorMessage,
							listenerTaskExecution.getErrorMessage());
				}
				logger.error(errorMessage);
				listenerTaskExecution.setErrorMessage(errorMessage);
				this.listenerFailed = true;
			}
		}
		return listenerTaskExecution;
```

一个监听者抛错，排在后面的这一轮就收不到结束通知。自己写时要把 `try` 放进循环。

同样的「开头、结尾」写法，在负载均衡请求上多了第三种结局：挑实例返回空时，用 `DISCARD` 收尾：

<!-- src: spring-cloud-commons/spring-cloud-loadbalancer/src/main/java/org/springframework/cloud/loadbalancer/blocking/client/BlockingLoadBalancerClient.java:73-80 -->
```java
		supportedLifecycleProcessors.forEach(lifecycle -> lifecycle.onStart(lbRequest));
		ServiceInstance serviceInstance = choose(serviceId, lbRequest);
		if (serviceInstance == null) {
			supportedLifecycleProcessors.forEach(lifecycle -> lifecycle
				.onComplete(new CompletionContext<>(CompletionContext.Status.DISCARD, lbRequest, new EmptyResponse())));
			throw new IllegalStateException("No instances available for " + serviceId);
		}
		return execute(serviceId, serviceInstance, lbRequest);
```

那边的监听者收在 `Set` 里，没有次序；调用处也不接异常，一个抛错会打断请求。每个请求都走一遍，监听者被并发调用。

## 实现者写什么

任务监听者实现下面这个接口，三个方法都有空缺省，声明成 Bean 即可：
<!-- src: spring-cloud-task/spring-cloud-task-core/src/main/java/org/springframework/cloud/task/listener/TaskExecutionListener.java:27-55 -->
```java
public interface TaskExecutionListener {

	/**
	 * Invoked after the {@link TaskExecution} has been stored in the
	 * {@link TaskRepository}.
	 * @param taskExecution instance containing the information about the current task.
	 */
	default void onTaskStartup(TaskExecution taskExecution) {
	}

	/**
	 * Invoked before the {@link TaskExecution} has been updated in the
	 * {@link TaskRepository} upon task end.
	 * @param taskExecution instance containing the information about the current task.
	 */
	default void onTaskEnd(TaskExecution taskExecution) {
	}

	/**
	 * Invoked if an uncaught exception occurs during a task execution. This invocation
	 * will occur before the {@link TaskExecution} has been updated in the
	 * {@link TaskRepository} and before the onTaskEnd is called.
	 * @param taskExecution instance containing the information about the current task.
	 * @param throwable the uncaught exception that was thrown during task execution.
	 */
	default void onTaskFailed(TaskExecution taskExecution, Throwable throwable) {
	}

}
```

监听者拿到的是任务记录的副本，框架只从副本里取回退出消息。

## 写错了谁来拦

编译器只查方法签名。开始回调抛错，任务失败，看得见。结束回调抛错只记日志，后面的监听者静默跳过。监听者之间的先后只按收集顺序。

## 照着写

### 规则

1. 监听者清单是启动时定死的有序列表，名字不重复，并打印出来。检查：重名时启动失败。
2. 调 `onStart` 之前先把这个监听者记进本次名单；任一开始回调抛错，任务不执行，按失败收尾。检查：第二个抛错，任务体没跑，第一、二个收到结束通知。
3. 名单里的每一个恰好收到一次 `onFinish`，带结局（成功、跳过、失败）；没轮到开始的不发。检查：三种结局各数一次通知。
4. 结束通知按开始的反序发。检查：记下调用顺序。
5. `onFinish` 一个一个接异常，接住的写进运行记录，不只打日志。检查：第一个抛错，第二个照收到，记录里有第一个的名字。
6. 监听者改不了结局：`onFinish` 只能交回一句附注；任务自己的异常原样抛给调用方。检查：监听者全抛错，任务的成败和异常类型不变。
7. 结束通知发完才把记录改成终态，结局、附注、出错的监听者一次写进去。检查：终态记录三样齐全。
8. 监听者是各次运行共用的，本次的数据按运行号存、在 `onFinish` 里删；`onFinish` 要受得住 `onStart` 只做了一半。检查：两次运行并发，互不串数据。

### 骨架

示意，已编译，未运行（Java 21）。

<!-- skel -->
```java
import java.util.*;
import java.util.concurrent.ConcurrentHashMap;
import java.util.function.Consumer;

record Run(String runId, String job) {}
sealed interface Outcome {}
record Succeeded(int matched) implements Outcome {}
record Skipped(String reason) implements Outcome {}
record Failed(Throwable cause) implements Outcome {}
interface RunListener {
    String name();
    default void onStart(Run run) {}
    // 规则 6：只能交回附注
    default Optional<String> onFinish(Run run, Outcome outcome) { return Optional.empty(); }
}

interface RunStore {
    void create(Run run);                        // 状态：运行中
    void finish(String runId, Outcome outcome, List<String> notes, List<String> brokenListeners);
}
interface Job { Outcome run(Run run); }          // 返回 Succeeded 或 Skipped
final class JobRunner {
    private final List<RunListener> listeners;
    private final RunStore store;
    private final Consumer<String> log;

    JobRunner(List<RunListener> listeners, RunStore store, Consumer<String> log) {
        // 规则 1：定死、查重、打印
        this.listeners = List.copyOf(listeners);
        if (this.listeners.stream().map(RunListener::name).distinct().count() != this.listeners.size())
            throw new IllegalStateException("监听者重名");
        this.store = store;
        this.log = log;
        log.accept("任务监听者: " + this.listeners.stream().map(RunListener::name).toList());
    }

    Outcome execute(Run run, Job job) {
        store.create(run);
        List<RunListener> begun = new ArrayList<>();
        Outcome outcome;
        try {
            for (RunListener l : listeners) {
                // 规则 2：先记名单，再通知开始
                begun.add(l);
                l.onStart(run);
            }
            outcome = Objects.requireNonNull(job.run(run), "任务没有给结局");
        } catch (Throwable cause) {
            try {
                finish(run, begun, new Failed(cause));
            } catch (Throwable inFinish) {
                cause.addSuppressed(inFinish);
            }
            // 规则 6：原异常照抛
            throw cause;
        }
        finish(run, begun, outcome);
        return outcome;
    }

    private void finish(Run run, List<RunListener> begun, Outcome outcome) {
        List<String> notes = new ArrayList<>();
        List<String> broken = new ArrayList<>();
        // 规则 3、4：只发给名单里的，反序
        for (RunListener l : begun.reversed()) {
            // 规则 5：一个一个接
            try {
                l.onFinish(run, outcome).ifPresent(n -> notes.add(l.name() + ": " + n));
            } catch (Exception ex) {
                broken.add(l.name());
                log.accept(l.name() + " 结束回调失败，运行号 " + run.runId() + ": " + ex);
            }
        }
        // 规则 7：通知发完才写终态
        store.finish(run.runId(), outcome, notes, broken);
    }
}

final class TimingListener implements RunListener {
    // 规则 8：按运行号存，结束时删
    private final Map<String, Long> started = new ConcurrentHashMap<>();
    public String name() { return "timing"; }
    public void onStart(Run run) { started.put(run.runId(), System.nanoTime()); }
    public Optional<String> onFinish(Run run, Outcome outcome) {
        Long begin = started.remove(run.runId());
        if (begin == null) return Optional.empty();   // 规则 8：开始没做成也不出错
        return Optional.of("耗时毫秒 " + (System.nanoTime() - begin) / 1_000_000);
    }
}

final class AlarmListener implements RunListener {
    private final Consumer<String> pager;
    AlarmListener(Consumer<String> pager) { this.pager = pager; }
    public String name() { return "alarm"; }
    public Optional<String> onFinish(Run run, Outcome outcome) {
        if (outcome instanceof Failed f)
            pager.accept(run.job() + " 失败: " + f.cause().getClass().getSimpleName());
        return Optional.empty();
    }
}

final class ReconcileMain {   // 装配与调用方
    static Outcome nightly(RunStore store, Job reconcilePayments, Consumer<String> out) {
        JobRunner runner = new JobRunner(
                List.of(new TimingListener(), new AlarmListener(out)), store, out);
        return runner.execute(new Run(UUID.randomUUID().toString(), "支付对账"), reconcilePayments);
    }
}
```

### 边界情况

- 空输入或 null：清单为 null 或含 null 构造失败；空清单照常执行；任务返回 null 按失败收尾。
- 重复或重入：同一个任务同时跑两次，骨架不拦；要互斥就在运行记录上加唯一约束。
- 并发：清单不可变；监听者状态按运行号分开。
- 监听者抛 `Error`：开始阶段按失败收尾并抛出；结束阶段后面的监听者收不到、记录停在「运行中」，任务本来就失败时挂在原异常的 suppressed 里，任务成功时直接穿出。
- 进程中途被杀：没有任何结束通知。骨架没有处理，业务里要按超时扫「运行中」的记录，补记失败并释放占用。
- 时间上限：骨架不设。监听者和任务里的远程调用自己带超时。
- 落库失败：任务成功时异常抛给调用方；任务失败时挂在原异常的 suppressed 里。两种情况记录都停在「运行中」，同样靠扫描。

### 和规格卡不一样的地方

- 规格卡的事后事件是既成事实、不可拒绝。这里「开始」回调抛错可以让任务不执行。听本页：开始时要占标记、记审计，没做成就不该跑；`onFinish` 充当回滚事件。只想旁听的监听者自己接住异常。
- 规格卡的回滚事件不发给否决者本身。本页发给它，因为它可能做了一半。听本页。
- 规格卡允许按优先级排订阅者。本页只按清单顺序，次序在装配处一眼看全。听本页。
