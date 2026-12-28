# 重跑时做完的步骤和分片跳过（StepExecution）

[← 返回](README.md) · [构形说明](../../../shapes/X15-recovery-and-reconcile.md) · [规格卡](../../../shapes/S53-progress-cursor-resume.md) · 实例 [`Z03-08`](cases/Z03-08.md) 部分、[`Z08-02`](cases/Z08-02.md) 部分

## 什么时候照它写

一个任务有几步，或切成几份。中途失败，重新提交时做完的不重做。

业务例子：月结分「算息、入账、出报表」三步。第二步失败，重跑时不能再算一次息。

什么时候别用：要在一步里面接着上次的行做，看[每批连位置一起提交](S53-checkpoint-per-chunk.md)。两者常一起用：步骤按名跳过，步内靠位置续做。

几份要并行跑、一份失败不挡别的份、重跑只补没做成的，照[切成几份分头做](../x11/S18-split-and-aggregate.md#照着写)写。本页骨架把各份排成串行的步骤，一份失败整个停下，后面的份不跑（规则 7）。

## 框架固定的流程

同一套识别参数就是同一个任务实例。再次提交时，先看上一次能不能续：

<!-- src: spring-batch-core/src/main/java/org/springframework/batch/core/launch/support/TaskExecutorJobLauncher.java:126-143 -->
```java
			if (lastJobExecution.isRunning()) {
				throw new JobExecutionAlreadyRunningException(
						"A job execution for this job is already running: " + lastJobExecution);
			}
			BatchStatus status = lastJobExecution.getStatus();
			if (status == BatchStatus.UNKNOWN) {
				throw new JobRestartException("Cannot restart job from UNKNOWN status. "
						+ "The last execution ended with a failure that could not be rolled back, "
						+ "so it may be dangerous to proceed. Manual intervention is probably necessary.");
			}
			if (status == BatchStatus.COMPLETED || status == BatchStatus.ABANDONED) {
				JobParameters identifyingJobParameters = new JobParameters(
						lastJobExecution.getJobParameters().getIdentifyingParameters());
				throw new JobInstanceAlreadyCompleteException(
						"A job instance already exists and is complete for identifying parameters="
								+ identifyingJobParameters + ".  If you want to run this job again, "
								+ "change the parameters.");
			}
```

轮到每一步，按步名找这个实例里上一次的记录。结局不明的拒绝，做完的跳过：

<!-- src: spring-batch-core/src/main/java/org/springframework/batch/core/job/SimpleStepHandler.java:185-197 -->
```java
		if (stepStatus == BatchStatus.UNKNOWN) {
			throw new JobRestartException("Cannot restart step from UNKNOWN status. "
					+ "The last execution ended with a failure that could not be rolled back, "
					+ "so it may be dangerous to proceed. Manual intervention is probably necessary.");
		}

		if ((stepStatus == BatchStatus.COMPLETED && !step.isAllowStartIfComplete())
				|| stepStatus == BatchStatus.ABANDONED) {
			// step is complete, false should be returned, indicating that the
			// step should not be started
			if (logger.isInfoEnabled()) {
				logger.info("Step already complete or not restartable, so no action to execute: " + lastStepExecution);
			}
```

要重做的步骤，上次没成功就沿用上次的步骤上下文（里面有步内位置）：

<!-- src: spring-batch-core/src/main/java/org/springframework/batch/core/job/SimpleStepHandler.java:112-125 -->
```java
			boolean isRestart = (lastStepExecution != null
					&& !lastStepExecution.getStatus().equals(BatchStatus.COMPLETED));

			if (isRestart) {
				stepExecutionContext = new ExecutionContext(lastStepExecution.getExecutionContext());

				if (stepExecutionContext.containsKey(BATCH_EXECUTED)) {
					stepExecutionContext.remove(BATCH_EXECUTED);
				}
			}
			else {
				stepExecutionContext = new ExecutionContext(executionContext);
			}
			currentStepExecution = jobRepository.createStepExecution(step.getName(), execution, stepExecutionContext);
```

步骤的结局是在业务事务提交之后才单独落库的。中间进程没了，这一步会整步再进一次。按块的步骤有步内位置兜着，普通 `Tasklet` 要自己经得起重做。

失败后流程若走到别的步骤，失败的那步会被改成 `ABANDONED`。以后重跑，它按「跳过」处理：

<!-- src: spring-batch-core/src/main/java/org/springframework/batch/core/job/flow/JobFlowExecutor.java:82-88 -->
```java
	public void abandonStepExecution() {
		StepExecution lastStepExecution = stepExecutionHolder.get();
		if (lastStepExecution != null && lastStepExecution.getStatus().isGreaterThan(BatchStatus.STOPPING)) {
			lastStepExecution.upgradeStatus(BatchStatus.ABANDONED);
			jobRepository.update(lastStepExecution);
		}
	}
```

分片步骤一样，名字是「步骤名:分区键」。没记录的新建，有记录的看状态：

<!-- src: spring-batch-core/src/main/java/org/springframework/batch/core/partition/support/SimpleStepExecutionSplitter.java:123-137 -->
```java
			String stepName = this.stepName + STEP_NAME_SEPARATOR + context.getKey();
			StepExecution lastStepExecution = jobRepository.getLastStepExecution(jobExecution.getJobInstance(),
					stepName);
			if (lastStepExecution == null) { // fresh start
				StepExecution currentStepExecution = jobRepository.createStepExecution(stepName, jobExecution,
						context.getValue());
				set.add(currentStepExecution);
			}
			else { // restart
				if (shouldStart(allowStartIfComplete, stepExecution, lastStepExecution)) {
					StepExecution currentStepExecution = jobRepository.createStepExecution(stepName, jobExecution,
							lastStepExecution.getExecutionContext());
					set.add(currentStepExecution);
				}
			}
```

成功的份不重跑，但仍计入汇总。份数首次存下，之后沿用。

进程被杀时状态停在运行中，再提交会被拒。要人调 `JobOperator.recover` 改成 `FAILED`，它对下面几种状态原样返回：

<!-- src: spring-batch-core/src/main/java/org/springframework/batch/core/launch/support/SimpleJobOperator.java:430-439 -->
```java
		BatchStatus jobStatus = jobExecution.getStatus();
		if (jobStatus == BatchStatus.COMPLETED || jobStatus == BatchStatus.ABANDONED
				|| jobStatus == BatchStatus.UNKNOWN) {
			if (logger.isWarnEnabled()) {
				logger.warn(
						"JobExecution is already complete or abandoned or in an unknown state, and therefore cannot be recovered: "
								+ jobExecution);
			}
			return jobExecution;
		}
```

`recover` 不看原进程是否还活着。

## 实现者写什么

- 步骤名：每一步一个固定名字。
- 任务参数：账期等决定「是不是同一次月结」的设成识别参数。
- `Partitioner`：每次给出同样的份名。可另实现 `PartitionNameProvider`，重启时只报名字。
- 每次都要跑的步骤（如跑前校验）设 `allowStartIfComplete(true)`；重跑次数用 `startLimit` 限。
- 元数据仓库要落库，见[上一页的规则](S53-checkpoint-per-chunk.md#规则)。

## 写错了谁来拦

- 改了步名：认作新的一步，从头做。没人查。
- 两步重名：`FlowJob` 只打告警，步骤带作用域代理时连查都不查；`SimpleJob` 启动时不查。
- 份名变了：当新份，重做或漏做。没人查。
- `Tasklet` 重做会不会出错：没人查。
- `UNKNOWN`：拒绝续做，抛异常。

## 照着写

### 规则

1. 步名是常量，发布后不改，同一任务里不重名。有没做完的实例时不许改名删步。检查：启动时查重名；库里记过的步名都在当前清单里。
2. 账期这类做识别参数，时间戳、随机数不做。否则每次都是新实例，全部重做。检查：同一账期提交两次，第二次不再算息。
3. 不按块的步骤自身可重复执行：结果按「账户加账期」建唯一键。检查：业务提交后、记结局前强杀，重跑不多记一笔。
4. 份名按业务含义定（分行号），不按当时数据量切下标。检查：两次切分的名字集合相同。
5. 结局不明就停，等人核对，不许自动改状态续做。检查：`UNKNOWN` 时再提交被拒。
6. 进程被杀先确认原进程真死了，再收尾、核对状态、重新提交。检查：没确认时收尾被拒。
7. 不要把失败步骤接到「记日志、发告警」之类的下一步上，再指望重跑时重做它。检查：流程定义里没有从失败转到别的步骤的边；告警放在监听器里。

### 骨架

示意，已编译，并用内存表代替元数据仓库和业务库跑过（Java 21）：每步做事前后、记结局后逐个模拟进程中断，收尾重跑不多记一笔；做完的跳过，失败的重做；重名、改步名、删掉失败的步、结局不明、运行中都被拒；不同账期并行。同一账期多进程提交没有跑。

<!-- skel -->
```java
import java.util.*;
import java.util.concurrent.ConcurrentHashMap;
enum Status { RUNNING, FAILED, COMPLETED, UNKNOWN }

/** 提交发出去了，结果没收到。 */
class CommitUnknown extends RuntimeException {}
record Step(String name, Runnable work) {}

/** 落库的步骤结局：键是「任务实例/步名」。 */
final class Repo {
    // 不同账期可能同时跑，用并发容器
    final Map<String, Status> steps = new ConcurrentHashMap<>();
    final Set<String> running = ConcurrentHashMap.newKeySet();
}

final class Ledger {
    private final Map<String, Long> rows = new HashMap<>();

    // 规则 3：唯一键是「种类、账户、账期」，重做时第二次插入无效
    void insertOnce(String kind, String account, String period, long cents) {
        rows.putIfAbsent(kind + "|" + account + "|" + period, cents);
    }
    int size() { return rows.size(); }
}

final class MonthClose {
    private final Repo repo;
    private final List<Step> steps;

    MonthClose(Repo repo, List<Step> steps) {
        // 规则 1：装配时查重名
        var names = new HashSet<String>();
        for (Step s : steps)
            if (!names.add(s.name())) throw new IllegalStateException("步名重复：" + s.name());
        this.repo = repo;
        this.steps = List.copyOf(steps);
    }

    // 规则 4：份名由分行号决定，和当时有多少账户无关
    static List<Step> perBranch(String base, List<String> branches, java.util.function.Consumer<String> work) {
        return branches.stream().map(b -> new Step(base + ":" + b, () -> work.accept(b))).toList();
    }

    // 规则 2：实例只由账期决定，不掺时间戳
    static String instance(String period) { return "month-close/" + period; }

    void run(String period) {
        String inst = instance(period);
        synchronized (repo) {
            if (repo.running.contains(inst)) throw new IllegalStateException("在运行中，确认死了先 recover");
            checkStored(inst);
            repo.running.add(inst);
        }
        // 规则 7：某步失败就整个停下，不接别的步骤
        for (Step s : steps) {
            String key = inst + "/" + s.name();
            if (repo.steps.get(key) == Status.COMPLETED) continue;
            repo.steps.put(key, Status.RUNNING);
            try {
                s.work().run();
                repo.steps.put(key, Status.COMPLETED);
            } catch (CommitUnknown e) {
                repo.steps.put(key, Status.UNKNOWN);
                repo.running.remove(inst);
                throw e;
            } catch (RuntimeException e) {
                repo.steps.put(key, Status.FAILED);
                repo.running.remove(inst);
                throw e;
            }
        }
        repo.running.remove(inst);
    }
    private void checkStored(String inst) {
        var current = new HashSet<String>();
        for (Step s : steps) current.add(inst + "/" + s.name());
        boolean unfinished = current.stream().anyMatch(k -> repo.steps.get(k) != Status.COMPLETED)
                || repo.steps.entrySet().stream()
                        .anyMatch(e -> e.getKey().startsWith(inst + "/") && e.getValue() != Status.COMPLETED);
        for (var e : repo.steps.entrySet()) {
            if (!e.getKey().startsWith(inst + "/")) continue;
            // 规则 1：记过结局的步名现在找不到了，多半是改了名
            if (unfinished && !current.contains(e.getKey()))
                throw new IllegalStateException("步名对不上：" + e.getKey());
            // 规则 5：结局不明的拒绝续做
            if (e.getValue() == Status.UNKNOWN) throw new IllegalStateException("结局不明：" + e.getKey());
        }
    }

    // 规则 6：人确认原进程已退出后调用
    void recover(String period, boolean confirmedDead) {
        if (!confirmedDead) throw new IllegalStateException("没确认原进程已退出");
        String inst = instance(period);
        synchronized (repo) {
            repo.steps.replaceAll((k, v) -> k.startsWith(inst + "/") && v == Status.RUNNING ? Status.FAILED : v);
            repo.running.remove(inst);
        }
    }
}

final class Assembly {
    static MonthClose monthClose(Repo repo, Ledger ledger, String period, List<String> branches) {
        var steps = new ArrayList<Step>();
        steps.add(new Step("accrue-interest", () -> ledger.insertOnce("interest", "A1", period, 120)));
        steps.addAll(MonthClose.perBranch("post", branches,
                b -> ledger.insertOnce("post", b, period, 120)));
        steps.add(new Step("report", () -> ledger.insertOnce("report", "all", period, 0)));
        return new MonthClose(repo, steps);
    }
    /** 调用方：运营点「跑月结」或失败后点「重跑」，都走这里。 */
    static void runMonthClose(Repo repo, Ledger ledger, String period) {
        monthClose(repo, ledger, period, List.of("BJ", "SH")).run(period);
    }
}
```

### 边界情况

- 空步骤清单或没有分行：什么都不做；没有分行时「入账」整段消失。改了步名，骨架因记过的步名找不到而拒绝（框架会当新步从头做）。业务上不允许的话装配时要拒绝（骨架没有处理）。
- 重复提交：做完的步骤全跳过。框架对已完成的实例直接抛 `JobInstanceAlreadyCompleteException`。
- 并发：同一账期同时只许一个在跑。内存版用锁，真实环境靠元数据仓库。
- 失败：停在失败步，重跑从它开始。
- 结果不明：记 `UNKNOWN`，之后都拒绝，人核对后改记录（框架里怎么改见[上一页的边界情况](S53-checkpoint-per-chunk.md#边界情况)）。
- 新增了分行：实例没做完时，框架和骨架都新建这一份。实例做完后，框架整个拒绝提交，骨架会只跑新的这一份。分行撤掉且实例没做完时，骨架拒绝；框架不查。
- 长时间运行：停止请求要靠步骤内部在两批之间响应；骨架没有处理停止。

### 和规格卡不一样的地方

对照 [S53 进度位点续做](../../../shapes/S53-progress-cursor-resume.md)。

- 卡记一个位置，这里记的是每步的名字和结局。步名就是卡里的部件名，卡要求重名启动即拒；框架只告警。业务代码听卡。
- 步骤结局晚于业务提交单独落库，按卡的分法是「先结果后位置」，所以每一步重做要无害（规则 3）。听卡。
- 卡要求执行者唯一、写进度带版本号。骨架只用内存里的运行集合，多进程部署时听卡，版本号写法见[上一页骨架](S53-checkpoint-per-chunk.md#骨架)。
