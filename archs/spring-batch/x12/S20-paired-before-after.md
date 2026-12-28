# 任务开始登记、结束不论成败都收尾（JobExecutionListener）

[← 返回](README.md) · [规格卡](../../../shapes/S20-notifier-chain.md) · 实例 [`Z03-03`](cases/Z03-03.md)，贴合 · [`Z07-10`](cases/Z07-10.md)，贴合 · [`Z08-06`](cases/Z08-06.md)，贴合 · [`Z13-05`](cases/Z13-05.md)，贴合 · [直接看「照着写」](#照着写)

## 什么时候照它写

批量任务有头有尾，几个模块要在开头和结尾各做一件事，结尾不论成败都要做。
例子：代发任务开始前占住批次、登记，结束后发结果通知、释放占用。
什么时候别用：结果好坏决定任务算不算成功的事（对账、传文件），写成任务的最后一个步骤；只在提交后知会一声，用 [发事件通知大家](../../spring/x12/S20-application-event.md)。

## 框架固定的流程

任务级：参数校验通过后，按次序调 `beforeJob`，再跑步骤。校验和 `beforeJob` 抛的异常，和步骤抛的走同一个 `catch`：任务记为失败，步骤不跑。

<!-- src: spring-batch-core/src/main/java/org/springframework/batch/core/job/AbstractJob.java:273-282 -->
```java
			jobParametersValidator.validate(execution.getJobParameters());

			if (execution.getStatus() != BatchStatus.STOPPING) {

				execution.setStartTime(LocalDateTime.now());
				updateStatus(execution, BatchStatus.STARTED);

				listener.beforeJob(execution);

				doExecute(execution);
```

收尾在 `finally` 里：先落状态，再调 `afterJob`，它抛的 `Exception` 只记日志。

<!-- src: spring-batch-core/src/main/java/org/springframework/batch/core/job/AbstractJob.java:312-343 -->
```java
		catch (Exception t) {
			logger.error("Encountered fatal error executing job", t);
			execution.setExitStatus(getDefaultExitStatusForFailure(t));
			execution.setStatus(BatchStatus.FAILED);
			execution.addFailureException(t);
		}
		finally {
			try {
				if (execution.getStatus().isLessThanOrEqualTo(BatchStatus.STOPPED)
						&& execution.getStepExecutions().isEmpty()) {
					ExitStatus exitStatus = execution.getExitStatus();
					ExitStatus newExitStatus = ExitStatus.NOOP
						.addExitDescription("All steps already completed or no steps configured for this job.");
					execution.setExitStatus(exitStatus.and(newExitStatus));
				}
				stopObservation(execution, observation);
				jobExecutionEvent.exitStatus = execution.getExitStatus().getExitCode();
				jobExecutionEvent.commit();
				execution.setEndTime(LocalDateTime.now());

				// save status in job repository before calling listeners
				jobRepository.update(execution);

				try {
					listener.afterJob(execution);
				}
				catch (Exception e) {
					logger.error("Exception encountered in afterJob callback", e);
				}

				jobRepository.update(execution);
			}
```

这里能读出四件事：
- `afterJob` 不看 `beforeJob` 跑没跑到。参数校验失败、第一个 `beforeJob` 就抛错，全部监听器的 `afterJob` 照样调。
- `catch` 的是 `Exception`。步骤里抛的 `Error` 由步骤自己接住记为失败；`beforeJob` 或步骤以外的地方抛 `Error` 时，任务状态没来得及改，`afterJob` 看到的还是 `STARTED`。
- 第 333 行落状态失败，`afterJob` 一个都不调。进程被杀也一样。
- `afterJob` 抛错不改任务成败。

组合器里进来按正序、出去按倒序，循环里没有逐个 `try`：

<!-- src: spring-batch-core/src/main/java/org/springframework/batch/core/listener/CompositeJobExecutionListener.java:44-63 -->
```java
	@Override
	public void afterJob(JobExecution jobExecution) {
		for (Iterator<JobExecutionListener> iterator = listeners.reverse(); iterator.hasNext();) {
			JobExecutionListener listener = iterator.next();
			listener.afterJob(jobExecution);
		}
	}

	/**
	 * Call the registered listeners in order, respecting and prioritising those that
	 * implement {@link Ordered}.
	 * @see JobExecutionListener#beforeJob(JobExecution)
	 */
	@Override
	public void beforeJob(JobExecution jobExecution) {
		for (Iterator<JobExecutionListener> iterator = listeners.iterator(); iterator.hasNext();) {
			JobExecutionListener listener = iterator.next();
			listener.beforeJob(jobExecution);
		}
	}
```

所以一个 `beforeJob` 抛错，后面的 `beforeJob` 不再调；一个 `afterJob` 抛错，排在它后面（也就是登记在它前面）的 `afterJob` 全部静默跳过。

次序：实现了 `Ordered` 或类上标了 `@Order` 的排在前面，其余按登记先后；相等的对象只收一次。倒序时 `Ordered` 的那批最后调。

步骤级同样的形状：`beforeStep` 抛错，步骤不执行；`afterStep` 照调，抛错只记日志：

<!-- src: spring-batch-core/src/main/java/org/springframework/batch/core/step/AbstractStep.java:305-311 -->
```java
			try {
				exitStatus = exitStatus.and(getCompositeListener().afterStep(stepExecution));
			}
			catch (Exception e) {
				logger.error(String.format("Exception in afterStep callback in step %s in job %s", name,
						stepExecution.getJobExecution().getJobInstance().getJobName()), e);
			}
```

`afterStep` 在步骤的读写器关闭之前调，能返回一个退出状态并进步骤结果。

逐条、分块级不一样：回调就在处理的 `try` 里，抛错按处理失败往外抛：

<!-- src: spring-batch-core/src/main/java/org/springframework/batch/core/step/item/ChunkOrientedStep.java:973-990 -->
```java
		try (var scope = observation.openScope()) {
			this.compositeItemProcessListener.beforeProcess(item);
			processedItem = doProcess(item);
			if (processedItem == null) {
				contribution.incrementFilterCount();
			}
			this.compositeItemProcessListener.afterProcess(item, processedItem);
			itemProcessEvent.itemProcessStatus = BatchMetrics.STATUS_SUCCESS;
			observation.lowCardinalityKeyValue(fullyQualifiedMetricName + ".status", BatchMetrics.STATUS_SUCCESS);
		}
		catch (Exception exception) {
			this.compositeItemProcessListener.onProcessError(item, exception);
			if (this.faultTolerant && exception instanceof RetryException retryException) {
				doSkipInProcess(item, retryException, contribution);
			}
			else {
				throw exception;
			}
```

读、处理、写的监听器抛普通异常，不走重试和跳过（只有业务调用本身包在重试里），当前块回滚，步骤失败。写监听器和 `ChunkListener.afterChunk` 在本块事务里，还能把事务标成只能回滚。多线程步骤里 `ChunkListener` 不调，处理监听器在工作线程上并发调。重复模板的 `RepeatListener` 同样是进正序、出倒序，不隔离：`open`、`before`、`close` 抛的直接外传。

## 实现者写什么

实现 `JobExecutionListener`、`StepExecutionListener` 等接口（方法都有空缺省），或在任意对象的方法上标 `@BeforeJob`、`@AfterJob`，用构建器的 `.listener(...)` 登记。读写处理组件自己实现了监听接口的会自动登记。

## 写错了谁来拦

编译器只查方法签名。`beforeJob` 抛错看得见（任务失败）。`afterJob`、`afterStep` 抛错只有一行错误日志，任务照样成功，通知没发、占用没放都没人知道。

## 照着写

### 规则

1. 每个 `afterJob` 自己接住全部 `Exception`，记下监听器名和运行号。检查：让任一个收尾抛错，其余照跑。
2. 收尾要受得住开始回调没跑或只做了一半：只释放记在本次运行号名下的东西，可重复调用。检查：占用失败的那次运行，收尾不删别人的占用。
3. 只有状态是 `COMPLETED` 才算成功，其余一律按没成处理。检查：任务体抛 `Error`，发出的是「未成功」。
4. 监听器清单在一处写全，次序看得见；收尾倒着来，最后要做的登记在最前。不混用 `Ordered`。检查：占用在发通知之前释放。
5. 结果决定任务成败的事写成步骤，不放进 `afterJob`。检查：对账不过时任务是失败。
6. `beforeJob` 抛错只用来表示「不许开工」；可有可无的旁听自己接住异常。检查：占不到批次，任务体一行都没跑。
7. 通知只落一条待发记录，以运行号为键，另有后台发送。检查：同一次运行收尾两次，只有一条。
8. 逐条、分块监听器里只放能跟本块事务一起回滚的写；会抛错的外部调用不放这里。检查：监听器里没有远程调用。（不在骨架里）

### 骨架

示意，已编译并用另写的内存版测试跑过（Java 21）：正常、步骤抛异常、占用被别人拿着、释放抛错、步骤抛 `Error` 五种情形。`Job` 是照框架次序写的最小版本，在框架里由 `AbstractJob` 担任。

<!-- skel -->
```java
import java.util.*;
import java.util.function.Consumer;

enum Status { STARTED, COMPLETED, FAILED }

final class Run {
    final String runId, batchNo;
    Status status = Status.STARTED;
    Run(String runId, String batchNo) { this.runId = runId; this.batchNo = batchNo; }
}

// 框架那一侧的接口：两个回调都可以不写
interface JobListener {
    default void beforeJob(Run run) {}
    default void afterJob(Run run) {}
}

// 照框架的调用次序写的最小版本，用来装监听器
final class Job {
    private final List<JobListener> listeners;
    Job(List<JobListener> listeners) { this.listeners = List.copyOf(listeners); }

    void execute(Run run, Runnable steps, Consumer<String> log) {
        try {
            for (JobListener l : listeners) l.beforeJob(run);
            steps.run();
            run.status = Status.COMPLETED;
        } catch (Exception e) {
            run.status = Status.FAILED;
            log.accept("任务失败 " + run.runId + ": " + e);
        } finally {
            try {
                for (JobListener l : listeners.reversed()) l.afterJob(run);
            } catch (Exception e) {
                log.accept("afterJob 抛错，后面的没调: " + e);
            }
        }
    }
}

// 规则 1：业务监听器一律继承它，结束回调自己接住异常
abstract class Guarded implements JobListener {
    final Consumer<String> log;
    Guarded(Consumer<String> log) { this.log = log; }
    @Override public final void afterJob(Run run) {
        try {
            finish(run);
        } catch (Exception e) {
            log.accept(getClass().getSimpleName() + " 收尾失败 " + run.runId + ": " + e);
        }
    }
    abstract void finish(Run run);
}

interface Leases {
    boolean acquire(String batchNo, String owner);
    void release(String batchNo, String owner);   // 只删自己的
}
interface Outbox { void addIfAbsent(String key, String text); }

final class BatchLease extends Guarded {
    private final Leases leases;
    BatchLease(Leases leases, Consumer<String> log) { super(log); this.leases = leases; }
    // 规则 6：占不到就抛，任务不开工
    @Override public void beforeJob(Run run) {
        if (!leases.acquire(run.batchNo, run.runId))
            throw new IllegalStateException("批次正在处理: " + run.batchNo);
    }
    // 规则 2：按运行号释放；没占到时什么也删不掉
    @Override void finish(Run run) { leases.release(run.batchNo, run.runId); }
}

final class Notify extends Guarded {
    private final Outbox outbox;
    Notify(Outbox outbox, Consumer<String> log) { super(log); this.outbox = outbox; }
    @Override void finish(Run run) {
        // 规则 3：只有 COMPLETED 算成功
        String result = run.status == Status.COMPLETED ? "成功" : "未成功";
        // 规则 7：只落一条待发记录，按运行号去重
        outbox.addIfAbsent(run.runId, run.batchNo + " " + result);
    }
}

final class Wiring {   // 装配与调用方
    static Job payoutJob(Leases leases, Outbox outbox, Consumer<String> log) {
        // 规则 4：一处清单定次序；收尾倒着来，所以先释放占用，最后发通知
        return new Job(List.of(new Notify(outbox, log), new BatchLease(leases, log)));
    }

    static Run payout(Job job, String batchNo, Runnable pay, Runnable checkTotals, Consumer<String> log) {
        Run run = new Run(UUID.randomUUID().toString(), batchNo);
        // 规则 5：结果取决于它的事是步骤，不放进 afterJob
        job.execute(run, () -> { pay.run(); checkTotals.run(); }, log);
        return run;
    }
}
```

### 边界情况

- 空输入或 null：清单含 null 构造失败；空清单照常执行。
- 重复或重入：同一批次第二个运行占不到，按失败收尾，不动第一个的占用。通知按运行号去重。
- 并发：监听器是各次运行共用的，本例不存本次数据；要存就按运行号存、收尾时删。
- 失败或结果不明：收尾失败只记日志，占用可能留下。骨架没有处理，业务里要给占用设过期时间并续期。
- 进程被杀、落状态失败：没有任何收尾。骨架没有处理，业务里要定时扫「还在 STARTED」的运行，确认进程已死后补放占用、补发通知。
- 时间上限：骨架不设。监听器里的远程调用自己带超时。
- 长时间运行：占用有过期时间时，任务超时未续会被别人抢走，见 X16 的租约写法。

### 和规格卡不一样的地方

- 规格卡要求订阅者别假设前面的都成功，没要求逐个隔离。这里**照本页**每个收尾自己隔离：框架一个抛错后面全跳过。
- 规格卡的事后事件是既成事实。这里开始回调抛错能让任务不执行。听本页，只用于占用这类开工条件；要做带理由的准入检查，用 S22。
- 规格卡的回滚事件只发给已经同意的前缀。框架把结束回调发给全部监听器，业务照规则 2 写。
