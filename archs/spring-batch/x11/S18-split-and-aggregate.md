# 切成几份分头做，回来汇总成一个结论（`PartitionStep`）

[← 返回](README.md) · [规格卡](../../../shapes/S18-request-completion.md) · 实例 [`Z08-01`](cases/Z08-01.md)，部分 · [`Z03-11`](cases/Z03-11.md)，部分 · [直接看「照着写」](#照着写)

## 什么时候照它写

一份大活能按键值切成互不重叠的几份，各份单独跑、单独记成败，全部回来后给一个总结论。例子：月结按商户号段切成 16 份并行算，再汇总出商户数和差异笔数。

对应卡上的切分和合并两个扩展点。收口条件是「全部回来」；够 K 份、先到的一份算数这两种看[规格卡](../../../shapes/S18-request-completion.md)。

什么时候别用：只是一块里的条目处理得慢，给分块步骤配 `taskExecutor` 就够，不用切份；读和切只能在一处做、计算分给别的机器，看[一块块发给工作机做](S18-dispatch-and-collect.md)。几段不同的子流程并行（对账、生成报表、发通知），用 `split(taskExecutor).add(flow…)`：汇总规则同样是取最重的状态，子流程全部回来才往下走。

## 框架固定的流程

管理步骤做三件事：交给处理器切分并分发，把以前成功过的份补回来，汇总。汇总不成功就抛异常。

<!-- src: spring-batch-core/src/main/java/org/springframework/batch/core/partition/PartitionStep.java:118-134 -->
```java
Collection<StepExecution> executions = partitionHandler.handle(stepExecutionSplitter, stepExecution);
partitionSplitEvent.partitionCount = executions.size();
stepExecution.upgradeStatus(BatchStatus.COMPLETED);
partitionSplitEvent.commit();

// aggregate the results of the executions, including the partitions that have
// already completed in a previous run of the same job instance
PartitionAggregateEvent partitionAggregateEvent = new PartitionAggregateEvent(stepExecution.getStepName(),
		stepExecution.getId());
partitionAggregateEvent.begin();
stepExecutionAggregator.aggregate(stepExecution, withCompletedPartitions(stepExecution, executions));
partitionAggregateEvent.commit();

// If anything failed or had a problem we need to crap out
if (stepExecution.getStatus().isUnsuccessful()) {
	throw new JobExecutionException("Partition handler returned an unsuccessful step");
}
```

每一份是一条独立的步骤执行，名字是「步骤名:份名」。同一个作业实例里按名字认旧账：没跑过就新建，跑过没成功的沿用上次的上下文重建，成功过的跳过。

<!-- src: spring-batch-core/src/main/java/org/springframework/batch/core/partition/support/SimpleStepExecutionSplitter.java:120-138 -->
```java
for (Entry<String, ExecutionContext> context : contexts.entrySet()) {

	// Make the step execution name unique and repeatable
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
}
```

卡要求份名清单第一次算好就落库，重跑照清单。框架存下来的是份数和每一份的步骤执行记录；重跑时份名向分区器重新要，分区器会被**再调一次**（实现了 `PartitionNameProvider` 就只问名字；见同一个类的 `getContexts`）。重跑时靠份名认「是不是同一份」：这次给出名字的份才可能执行；补进汇总的，是同一作业实例里这个步骤名下所有成功过的份，不按这次的清单筛。上次没成功、这次没给出名字的份，不执行，也不在汇总里。所以业务代码听卡的：清单第一次算好就落业务表，分区器只读它，不按当时的数据现算（规则 1）。

默认汇总：状态取最重的，退出状态合并，各项计数相加。这是卡上「合并」扩展点的一种写法：到手的是同样几份结果时，换到达顺序结论相同。

<!-- src: spring-batch-core/src/main/java/org/springframework/batch/core/partition/support/DefaultStepExecutionAggregator.java:42-54 -->
```java
for (StepExecution stepExecution : executions) {
	BatchStatus status = stepExecution.getStatus();
	result.setStatus(BatchStatus.max(result.getStatus(), status));
	result.setExitStatus(result.getExitStatus().and(stepExecution.getExitStatus()));
	result.setFilterCount(result.getFilterCount() + stepExecution.getFilterCount());
	result.setProcessSkipCount(result.getProcessSkipCount() + stepExecution.getProcessSkipCount());
	result.setCommitCount(result.getCommitCount() + stepExecution.getCommitCount());
	result.setRollbackCount(result.getRollbackCount() + stepExecution.getRollbackCount());
	result.setReadCount(result.getReadCount() + stepExecution.getReadCount());
	result.setReadSkipCount(result.getReadSkipCount() + stepExecution.getReadSkipCount());
	result.setWriteCount(result.getWriteCount() + stepExecution.getWriteCount());
	result.setWriteSkipCount(result.getWriteSkipCount() + stepExecution.getWriteSkipCount());
}
```

本机并发版：逐份交给执行器，然后逐个 `get()` 等。`get()` 不带超时，要限时得在外面做；执行器拒收的份记 `FAILED`。

<!-- src: spring-batch-core/src/main/java/org/springframework/batch/core/partition/support/TaskExecutorPartitionHandler.java:125-148 -->
```java
for (StepExecution stepExecution : partitionStepExecutions) {
	final FutureTask<StepExecution> task = createTask(step, stepExecution);

	try {
		taskExecutor.execute(task);
		tasks.add(task);
	}
	catch (TaskRejectedException e) {
		// couldn't execute one of the tasks
		ExitStatus exitStatus = ExitStatus.FAILED
			.addExitDescription("TaskExecutor rejected the task for this step.");
		/*
		 * Set the status in case the caller is tracking it through the
		 * JobExecution.
		 */
		stepExecution.setStatus(BatchStatus.FAILED);
		stepExecution.setExitStatus(exitStatus);
		result.add(stepExecution);
	}
}

for (Future<StepExecution> task : tasks) {
	result.add(task.get());
}
```

重跑时，停在 `FAILED`、`STOPPED` 的份会重做；停在 `STARTED`、`UNKNOWN` 这些说不清的状态的份，切分器抛异常，要人先查清楚。续做细节看[跳过已完成的步骤](../x15/S53-skip-finished-steps.md)。

## 实现者写什么

| 要写的 | 说明 |
|---|---|
| `Partitioner`（怎么切） | 返回「份名 → 这一份的参数」。份名和号段要稳定。`gridSize` 只是建议值，缺省 6 |
| 工作步骤 | 普通步骤。读取器做成 `@StepScope`，从 `#{stepExecutionContext['minNo']}` 取自己那段 |
| `taskExecutor` | 缺省是同步执行器，也就是一份接一份串行 |
| `StepExecutionAggregator`（怎么合） | 可选。要汇总金额、差异笔数这类业务数时写：先调默认的，再从各份的 `ExecutionContext` 累加 |
| `PartitionHandler` | 只有放到别的进程跑时才写或换 |

## 写错了谁来拦

启动时只查切分器和处理器非空。其余看下面。

| 写错 | 结果 |
|---|---|
| 没给 `taskExecutor` | 串行跑，不报错 |
| 分区器返回空表 | 框架不单独查；卡要求当场抛错，业务代码自己查（规则 2） |
| 号段重叠或漏了一段 | 没有检查 |
| 份名每次不一样 | 重跑按名字对账，新名字当成全新的份，旧名字没成功的份不再跑 |
| 上次进程被杀，某份停在 `STARTED` | 重跑直接抛异常，要人先确认旧进程已死再改状态 |
| 某份迟迟不结束 | 管理步骤等它返回才汇总，时限由业务定（规则 7） |

## 照着写

### 规则

1. 切分清单第一次算好就落库，重跑照清单；份名不重、区间不叠、合起来盖满整个范围。检查：改了数据再重跑，清单不变；故意漏一段号，运行报错。
2. 清单不许为空，份数有上限。检查：空清单、超过上限都抛异常。
3. 执行器显式给，并发有上限，队列装得下全部份。检查：并发峰值不超过上限，没有任务被拒。
4. 汇总照清单点名：缺结果的记「未知」，状态取最重的，计数相加；有一份没成功就不许往下走。检查：删掉一份结果，总结论不是成功；打乱完成顺序，结论相同。
5. 重跑按份的记录分三种：成功的不做，仍计入总数；确认失败的和没发出的直接补；发出去了却没有结论的（超时没回、进程被杀时正在跑）记「未知」，先查单，查明没做成才补，查不明不发（查单怎么写见规则 11）。检查：失败一份后重跑，只调用一次处理函数，总数和一次跑成一样；让一份停在「未知」后重跑，查明之前它不被再次发出。
6. 业务数字写在每份自己的结果记录里，汇总从记录相加，不在共享变量里累加。检查：换一个进程重跑，总数不变。
7. 父这一层有总时限，不小于「⌈份数上限 ÷ 并发⌉ × 单份时限 + 余量」，装配时就查；到点停发、取消。这个式子按线程池这一刻只跑一个批次算：两个账期同时跑，或旧任务不理中断还占着线程，排队会超出，父到点时没轮到的份下次直接补。检查：总时限配小了装配失败。
8. 单份时限传给处理函数自己查；每份的写入按（账期, 商户号）覆盖写，被取消的份晚一步写完也不记两遍；已记成功的结果不许被晚到的旧任务改掉。检查：同一号段跑两次，业务表行数和金额不变；旧任务不理中断、还在跑时立刻重跑，这一份不被再次发出。（业务表覆盖写在扩展点实现里，骨架只写了约定）
9. 收口条件是「全部回来」：每次运行只收口一次，收口之后到的单份结果只落记录，不改这次的结论；账期已经发了新尝试号的，记录也写不进，留给下次重跑：同库时那一笔整笔回滚，直接重做；不同库时先查单，查到做成了只补记，不重发（规则 11）。检查：父到点返回后旧任务才做完，返回过的结论不变，记录里能看到它。
10. 开工前在库里占住这个账期，拿一个只增不减的尝试号；写结果和业务表时带着它，账期上又发过新号的，旧号一律写不进，还没轮到的份也一样。进程没了占用会留着，人确认原进程真死了才解开。检查：两个进程同时开跑只有一个进得去；解开接手后，旧执行写不进结果，也写不进业务表。
11. 结果行和业务表能在同一个库，就让写业务和核对尝试号在同一个事务里，做完的那一笔用同一个 `writeAs` 带上成功结果，之后不用再 `save`。查单就不用问别人：记成功就是做成了；没记成功就把记录上的尝试号换成自己的，旧任务从此写不进，当场算没做成，可以补。不同库，或做的是撤不回的外部动作，才记「未知」再向对方查单；对方没有这一份的记录不等于没做成，要等过了它的最长处理时间和消息保留期，等不起的转人工。检查：同库时让一份抛普通异常，重跑能补上；旧任务晚到的写入被拒。
12. 按一组固定的键切（分行、渠道）时没有号段可盖：份名就是键；需求给了期望份数（如 40 个分行）就在切的时候核对。关账前拿当时的主数据和清单的键集合再对一次，多了少了都不关账，交人决定这期补跑还是下期做；新增的键不自动塞进清单。检查：期望 40 个只切出 39 个，运行报错；落库后新增一个分行，关账被拦。

### 骨架

示意，已编译；另写 `main` 用内存版跑过：乱序完成结论相同；一份确认失败、一份说不清、一份不理中断迟迟不回，父在总时限到点返回，结论不是成功；立刻重跑只补确认失败的那份，另两份不重发；查单说做成了就直接记账，查明没做成才重发；两个线程同时跑同一账期，后到的报错；两个调度对象共用一个存储（当两个进程用）同时跑，后到的报错；解开占用接手后，旧执行写不进结果和业务表，新执行还没轮到的份也写不进；40 份里 3 份确认失败，重跑只发这 3 份；一份写到一半抛普通异常，重跑时靠换尝试号查单补上；做完的事务里已记成功、返回时抛异常，仍记成功；改了分区结果再重跑，清单不变；40 个分行少切一个时运行报错，落库后增减分行时关账被拦；按下表删掉查单部分后，同库重跑和挡旧写入照样成立；总时限过小装配失败；号段有空洞时报错。存储是内存版，真实数据库、真的两个进程、强杀进程没有跑。

| 块（类名、方法名） | 管哪几条规则 | 能不能省 |
|---|---|---|
| `checkedSplit`、`claim`/`release`/`breakClaim`、`run`、`aggregate` 和记录类型 | 1–10（5 里查单的部分见下） | 不能 |
| `byRange`、`assemble`；`byCount`、`Segment.of`、`plannedKeys`、`closeByKeys`、`assembleByBranch` | 1；12 | 按固定键切删前一个，按号段切删后一组 |
| `inquire`、`fence`、`runOne` 里先查单那段和「先记下已发出」那句 | 5 和 11 里查单的部分 | 结果和业务同库、业务写入全走 `writeAs`、没有库外动作时删：开跑换的新尝试号已经挡住旧任务 |
| `writeAs` | 11 | 不同库时删，`settle` 做完调 `save` |

<!-- skel -->
```java
import java.time.*;
import java.util.*; import java.util.concurrent.*;
enum PartStatus { COMPLETED, FAILED, UNKNOWN }        // 从轻到重；UNKNOWN = 发出去了但没有结论
record Segment(String key, long fromNo, long toNo) { // 一份 = 一个商户号段（两端都含），或一个固定键（规则 12，用 of）
    static Segment of(String key) { return new Segment(key, -1, -1); } }
record PartResult(String key, PartStatus status, long merchants, long diffs) {
    static PartResult of(String key, PartStatus status) { return new PartResult(key, status, 0, 0); } }
record Summary(PartStatus status, int done, int total, long merchants, long diffs) {}
final class SegmentFailed extends Exception { SegmentFailed(String why) { super(why); } } // 确认没做成，而且已经停手
interface Splitter { List<Segment> split(String period, int parts); }        // 扩展点：怎么切
interface SegmentSettler {                                                   // 扩展点：一份怎么做、怎么查
    // 按（账期, 商户号）覆盖写；每处理一个商户前检查 deadline 和中断，到了就抛异常。返回前自己记下成功：
    // 规则 11：同库时业务写入都走 store.writeAs，中间几笔带 UNKNOWN，最后一笔带 COMPLETED；不同库做完调 store.save（忘了调不算成功，这一份停在「未知」）
    void settle(String period, Segment s, long attempt, Instant deadline) throws Exception;
    // 查单：做成了返回 COMPLETED；查明没做成、旧任务已停返回 FAILED；说不清返回 UNKNOWN
    // 规则 11：同库时整个实现就一句 return store.fence(period, s.key(), attempt)
    PartResult inquire(String period, Segment s, long attempt) throws Exception;
}
interface PlanStore {                              // 真实实现：占用表、清单表、结果表
    long claim(String period);                     // 规则 10：条件更新占住，尝试号加一；已被占就抛异常
    void release(String period, long attempt);
    void breakClaim(String period, boolean confirmedDead);
    List<Segment> planOnce(String period, java.util.function.Supplier<List<Segment>> make);
    Map<String, PartResult> results(String period);
    boolean save(String period, long attempt, PartResult r);
    // 规则 11：同一事务里核对尝试号、跑业务写入、把结果行插入或改成 r；旧号或已成功就抛异常、整笔回滚
    void writeAs(String period, long attempt, PartResult r, Runnable business);
    PartResult fence(String period, String key, long attempt);
}
final class MemoryPlanStore implements PlanStore { // 用一把锁当事务；落库版不锁全表，只锁这一份的结果行
    private record Row(long attempt, PartResult result) {}
    private final Map<String, Long> holders = new HashMap<>(), attempts = new HashMap<>();
    private final Map<String, List<Segment>> plans = new HashMap<>();
    private final Map<String, Row> rows = new HashMap<>();    // 键是「账期/份名」
    public synchronized long claim(String p) {
        if (holders.containsKey(p)) throw new IllegalStateException("账期被占着 " + p);
        long n = attempts.merge(p, 1L, Long::sum);
        holders.put(p, n);
        return n;
    }
    public synchronized void release(String p, long attempt) { holders.remove(p, attempt); }
    public synchronized void breakClaim(String p, boolean confirmedDead) {   // 规则 10：人确认后才解开
        if (!confirmedDead) throw new IllegalStateException("没确认原进程已退出"); else holders.remove(p);
    }
    public synchronized List<Segment> planOnce(String p, java.util.function.Supplier<List<Segment>> make) {
        return plans.computeIfAbsent(p, x -> List.copyOf(make.get()));       // 规则 1：只算一次
    }
    public synchronized Map<String, PartResult> results(String p) {
        Map<String, PartResult> out = new HashMap<>();
        rows.forEach((k, v) -> { if (k.startsWith(p + "/")) out.put(v.result().key(), v.result()); });
        return out;
    }
    public synchronized boolean save(String p, long attempt, PartResult r) {
        Row old = rows.get(p + "/" + r.key());     // 规则 8、10：已成功的不改，账期上发过新号的旧号写不进
        if (attempt != attempts.get(p) || old != null && old.result().status() == PartStatus.COMPLETED) return false;
        rows.put(p + "/" + r.key(), new Row(attempt, r));
        return true;
    }
    public synchronized void writeAs(String p, long attempt, PartResult r, Runnable business) {
        Row old = rows.get(p + "/" + r.key());     // 落库版：先给占用行加共享锁核对尝试号
        if (attempt != attempts.get(p) || old != null && old.result().status() == PartStatus.COMPLETED)
            throw new IllegalStateException("这次执行不算数了 " + r.key());
        business.run(); save(p, attempt, r);
    }
    public synchronized PartResult fence(String p, String key, long attempt) {   // 规则 11
        Row old = rows.get(p + "/" + key);
        if (old != null && old.result().status() == PartStatus.COMPLETED) return old.result();
        boolean mine = save(p, attempt, PartResult.of(key, PartStatus.UNKNOWN));
        return PartResult.of(key, mine ? PartStatus.FAILED : PartStatus.UNKNOWN);
    }
}
final class SplitAndAggregate implements AutoCloseable {
    private final Splitter splitter; private final SegmentSettler settler; private final PlanStore store;
    private final int parts, maxParts;
    private final java.util.function.Consumer<List<Segment>> cover; private final Duration partTimeout, parentTimeout;
    private final ThreadPoolExecutor pool;
    private final Set<String> busy = ConcurrentHashMap.newKeySet();
    SplitAndAggregate(Splitter splitter, SegmentSettler settler, PlanStore store, java.util.function.Consumer<List<Segment>> cover,
                      int parts, int maxParts, int concurrency, Duration partTimeout, Duration parentTimeout) {
        if (parts < 1 || parts > maxParts || concurrency < 1) throw new IllegalArgumentException("份数、并发超限"); // 规则 2
        Duration least = partTimeout.multipliedBy((maxParts + concurrency - 1) / concurrency).plusSeconds(1);
        if (parentTimeout.compareTo(least) < 0) throw new IllegalArgumentException("总时限至少 " + least); // 规则 7
        this.splitter = splitter; this.settler = settler; this.store = store; this.cover = cover;
        this.parts = parts; this.maxParts = maxParts; this.partTimeout = partTimeout; this.parentTimeout = parentTimeout;
        this.pool = new ThreadPoolExecutor(concurrency, concurrency, 0, TimeUnit.SECONDS,
                new LinkedBlockingQueue<>());          // 规则 3：并发有上限，排队不拒绝
    }
    private List<Segment> checkedSplit(String period) {
        List<Segment> plan = splitter.split(period, parts).stream()
                .sorted(Comparator.comparingLong(Segment::fromNo)).toList();
        if (plan.isEmpty() || plan.size() > maxParts) throw new IllegalStateException("份数不对 " + plan.size()); // 规则 2
        if (plan.stream().map(Segment::key).distinct().count() != plan.size()) throw new IllegalStateException("份名重了"); // 规则 1
        cover.accept(plan);
        return plan;
    }
    static java.util.function.Consumer<List<Segment>> byRange(long lastNo) {  // 规则 1：区间不叠、合起来盖满
        return plan -> { long next = 0;
            for (Segment s : plan) {
                if (s.fromNo() != next || s.toNo() < s.fromNo()) throw new IllegalStateException("号段重叠或空洞: " + s);
                next = s.toNo() + 1;
            }
            if (next != lastNo + 1) throw new IllegalStateException("号段没盖满");
        };
    }
    static java.util.function.Consumer<List<Segment>> byCount(int expected) { // 规则 12：核对期望份数
        return plan -> { if (plan.size() != expected) throw new IllegalStateException("应有 " + expected + " 份，切出 " + plan.size()); }; }
    Set<String> plannedKeys(String period) {                                  // 规则 12：读落库的清单
        return store.planOnce(period, () -> checkedSplit(period)).stream().map(Segment::key).collect(java.util.stream.Collectors.toSet());
    }
    Summary run(String period) throws InterruptedException {
        long attempt = store.claim(period);                                          // 规则 10
        try {
            List<Segment> plan = store.planOnce(period, () -> checkedSplit(period));
            Map<String, PartResult> before = store.results(period);
            Instant end = Instant.now().plus(parentTimeout);
            List<Callable<Void>> todo = new ArrayList<>();
            for (Segment s : plan) {
                PartResult old = before.get(s.key());
                if (old == null || old.status() != PartStatus.COMPLETED)             // 规则 5
                    todo.add(() -> { runOne(period, attempt, s, old, end); return null; });
            }
            pool.invokeAll(todo, parentTimeout.toMillis(), TimeUnit.MILLISECONDS);   // 规则 7：到点停发、取消
            return aggregate(plan, store.results(period));                           // 规则 9：只收口这一次
        } finally { store.release(period, attempt); }
    }
    private void runOne(String period, long attempt, Segment s, PartResult old, Instant parentEnd) {
        String id = period + "/" + s.key();
        if (!busy.add(id)) return;                     // 规则 5：本进程里旧任务还没停，保持「未知」
        try {
            if (old != null && old.status() == PartStatus.UNKNOWN) {                 // 规则 5：先查单
                PartResult found = settler.inquire(period, s, attempt);
                if (found.status() != PartStatus.FAILED) { store.save(period, attempt, found); return; }
            }
            if (!store.save(period, attempt, PartResult.of(s.key(), PartStatus.UNKNOWN))) return; // 规则 5：先记下已发出
            Instant own = Instant.now().plus(partTimeout), end = own.isBefore(parentEnd) ? own : parentEnd;
            settler.settle(period, s, attempt, end);       // 规则 6、8、11：成功由它自己记下
        } catch (SegmentFailed e) { store.save(period, attempt, PartResult.of(s.key(), PartStatus.FAILED));
        } catch (Exception e) {
            System.getLogger("split").log(System.Logger.Level.WARNING, id + " 结果未知：" + e.getClass().getName()); // 只记类名，消息里可能带账号金额。超时、中断、断连：不改记录
        } finally { busy.remove(id); }
    }
    private static Summary aggregate(List<Segment> plan, Map<String, PartResult> results) {
        PartStatus worst = PartStatus.COMPLETED;
        int done = 0; long merchants = 0, diffs = 0;
        for (Segment s : plan) {                       // 规则 4：照清单点名，缺的记 UNKNOWN
            PartResult r = results.get(s.key());
            PartStatus st = r == null ? PartStatus.UNKNOWN : r.status();
            if (st.compareTo(worst) > 0) worst = st;
            if (st == PartStatus.COMPLETED) { done++; merchants += r.merchants(); diffs += r.diffs(); } // 规则 6
        }
        return new Summary(worst, done, plan.size(), merchants, diffs);
    }
    @Override public void close() { pool.shutdownNow(); }
}
final class MonthEndService {                          // 调用方
    static Summary close(SplitAndAggregate job, String period) throws InterruptedException {
        Summary s = job.run(Objects.requireNonNull(period)); // 账期为 null 直接报错
        if (s.status() != PartStatus.COMPLETED || s.done() != s.total())   // 规则 4：没齐不许关账
            throw new IllegalStateException("月结未完成，重跑只补确认没成的份: " + s);
        return s;
    }
    static Summary closeByKeys(SplitAndAggregate job, String period, java.util.function.Supplier<List<String>> master) throws InterruptedException { // 规则 12
        Summary s = close(job, period);
        Set<String> now = new HashSet<>(master.get()), planned = job.plannedKeys(period);
        if (!now.equals(planned)) throw new IllegalStateException("主数据和清单对不上，交人决定。现在: " + now + "，清单: " + planned);
        return s;
    }
    static SplitAndAggregate assembleByBranch(SegmentSettler settler, PlanStore store, java.util.function.Supplier<List<String>> master) {
        return new SplitAndAggregate((period, n) -> master.get().stream().map(Segment::of).toList(),
                settler, store, SplitAndAggregate.byCount(40), 40, 40, 8, Duration.ofMinutes(10), Duration.ofMinutes(51));
    }
    static SplitAndAggregate assemble(SegmentSettler settler, PlanStore store) {
        long lastNo = 1_599_999;
        Splitter bySegment = (period, n) -> java.util.stream.IntStream.range(0, n).mapToObj(i -> new Segment(
                "seg" + i, i * ((lastNo + 1) / n), i == n - 1 ? lastNo : (i + 1) * ((lastNo + 1) / n) - 1)).toList();
        return new SplitAndAggregate(bySegment, settler, store, SplitAndAggregate.byRange(lastNo), 16, 16, 4, Duration.ofMinutes(10), Duration.ofMinutes(45));
    }
}
```

接到 Spring Batch 上时的对应关系：`Splitter` 写成 `Partitioner`（清单先落业务表，分区器只读它）；`SegmentSettler` 写成工作步骤；`PlanStore` 的结果由步骤执行记录承担，占用由作业实例承担；`inquire` 对应人工确认旧进程已死、核对业务表后改执行状态；点名和业务数相加写在自定义 `StepExecutionAggregator` 里；总时限和取消框架不提供，要在调度层加。

### 边界情况

- 空输入或 null：账期为 null 报错；清单为空报错（规则 2）。某个号段里没有商户，该份成功、计 0。
- 按分行这类固定键切：见规则 12。落库后新增分行不自动跑，关账拦住、交人决定：本页要汇总，清单定了就不能悄悄多一份（串行步骤的续跑每步独立，新增的份直接跑，这里不要照搬）。定了下期做，人确认后改用 `close` 关这一期；定了这期补跑，要人改清单表，骨架没有给办法。
- 重复、重入：同一账期再次进入，不论同一个进程还是另一个，都在占用那一步报错（规则 10）。占用没有超时，进程死了要人调 `breakClaim`；要自动接手得加心跳，骨架没有做。
- 结果和业务同库与否：同库时照规则 11，结果行就是结论，普通异常（约束冲突、事务已回滚）下次重跑换掉尝试号直接补。`settle` 分几笔事务写时，每一笔都走 `writeAs`（只有最后一笔带成功），前面已提交的靠覆盖写重做。落库版的 `save` 和 `writeAs` 一样，先给占用行加共享锁、核对尝试号；`fence` 是一条条件更新（状态不是成功才换号，改到 0 行再读状态），不许先普通查询再改。旧事务还拿着行锁时它会等，要设锁等待超时，超时抛异常，这一份仍是「未知」。`fence` 只挡得住走 `writeAs` 的写入，挡不住已经发出去的短信、打款，这类实现 `inquire` 时去问对方。版本号的另一种写法见[每批连位置一起提交的骨架](../x15/S53-checkpoint-per-chunk.md#骨架)。
- 并发：清单只算一次靠 `computeIfAbsent`，落库版用唯一键插入。
- 超时或结果不明：`invokeAll` 到点只是中断线程，处理函数不理中断就会继续写，还占着线程池的名额。本进程里旧任务没停时，重跑不发这一份；换了进程靠查单挡，同库时换尝试号就挡住了（规则 11），不同库时查单的实现要真能看出旧任务停没停。
- 进程中途被杀：记着已发出、没结论的份下次先查单；没有记录的份当没发出，直接补。照框架跑时会停在 `STARTED`，要人先改状态。
- 数量上限：份数、并发见规则 2、3。
- 长时间运行：清单和结果按账期清理，骨架没有处理。

### 和规格卡不一样的地方

- 规格卡要求完成回调、超时策略、取消模式三样都声明。框架是父线程同步等，不要求声明这三样。**听规格卡**：至少补上总时限（规则 7）。
- 规格卡的子请求个数上限、并发上限、父超时停发并取消在途，框架都不管：`gridSize` 是建议值，不是上限；并发全看执行器。**听规格卡**（规则 2、3、7）。
- 规格卡要求份名清单落库、重跑照清单，空清单当场抛错。框架落库的是份数和各份的执行记录，重跑时份名向分区器重新要。**听规格卡**（规则 1、2）。
- 规格卡要求合并照份名清单点名。框架汇总的是这次返回的执行加上以前成功过的。**听规格卡**（规则 4）。
- 规格卡要求超时记「未知」的接查单请求、定总窗口，查不出转人工。框架靠拒绝重启让人介入；本页骨架只在下次重跑时查单，没有定时、总窗口和转人工。**听规格卡**，这三样由调用方补。
- 过了对方最长处理时间和消息保留期才认定没做成，卡上有例外（R12、硬规则 11）：结果行和业务写同库，下面几条也都成立的，换掉尝试号就可以立刻重发；缺一样照卡等够。本页同库时走这个例外（本进程旧任务没停时仍不重发，比卡严），逐条是：
  - 每次业务写同事务核对尝试号、号那一行锁到提交：`writeAs` 做核对、写业务、记结果，内存版靠一把锁；落库版要给占用行加共享锁（见边界情况），靠 `PlanStore` 实现。绕过 `writeAs` 的写骨架拦不住，靠评审。
  - 记成功和最后一笔业务写同一事务：`writeAs` 带 `COMPLETED` 做得到；`settle` 改用 `save` 单记成功骨架拦不住，靠评审。
  - 换号用「结果不是成功才换」的条件更新，没改到就读结果行：骨架的号是账期一级的，`claim` 时加一、不看单份结果；靠 `save`、`writeAs` 拒改已成功的行，开跑时成功的份跳过，`fence` 先读结果行、成功的记做成不重发。
  - 按键覆盖或唯一键插入；一份分几笔提交的只用覆盖；重做可能比上次少写几行的先按号段删旧行（不能往余额上累加）。都在扩展点实现里，靠评审。
  - 没有库外动作（发消息、调别的系统）：骨架拦不住，靠评审；有的让 `inquire` 去问对方，照卡等够。
