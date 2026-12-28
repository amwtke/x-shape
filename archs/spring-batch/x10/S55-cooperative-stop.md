# 叫停正在跑的长任务（JobOperator.stop）

[← 返回](README.md) · [构形页](../../../shapes/X10-publish-and-retire.md) · [规格卡](../../../shapes/S55-cooperative-stop.md) · 实例 [`Z04-02`](cases/Z04-02.md)，部分；[`Z13-06`](cases/Z13-06.md)，部分 · [直接看「照着写」](#照着写)

## 什么时候照它写

一件长事正在跑，有人要它提前收场，停完还要能接着做。停止方不杀线程，只在执行记录上写「请停」；干活的在每批之间读回来，做完手上这批，记下位置再退出。
业务例子：批量代发跑到一半，运营发现名单有错，要停下来，改完接着发。
什么时候别用：只是不再收新任务、在跑的自然做完，用[暂停进新的、等在跑的做完](../../spring/x10/S16-pause-and-drain.md)。S16 拦的是新来的；本页叫停的是正在做的。两样都要时先关闸，再发停。已发的款要追回是补偿，不是停止。

## 框架固定的流程

停止方：只接受 `STARTING`、`STARTED`，写 `STOPPING` 和结束时间落库，然后返回。它不等干活方。

<!-- src: spring-batch-core/src/main/java/org/springframework/batch/core/launch/support/SimpleJobOperator.java:333-346 -->
```java
BatchStatus status = jobExecution.getStatus();
if (!(status == BatchStatus.STARTED || status == BatchStatus.STARTING)) {
	throw new JobExecutionNotRunningException(
			"JobExecution must be running so that it can be stopped: " + jobExecution);
}
if (logger.isInfoEnabled()) {
	logger.info("Stopping job execution: " + jobExecution);
}
jobExecution.setStatus(BatchStatus.STOPPING); // will be upgraded to STOPPED in
												// JobRepository.update
jobExecution.setExitStatus(ExitStatus.STOPPED);
jobExecution.setEndTime(LocalDateTime.now());
jobRepository.update(jobExecution);
jobRepository.updateExecutionContext(jobExecution);
```

业务规则：停止方只写「请停」，「已停」只能由干活的一方退出时自己写；要知道停没停，查干活方写的回执。

干活方：每次保存步骤记录时顺带读回作业状态，发现在停就在自己这份对象上置「只许收尾」。别的进程发的停止靠这一条送到。

<!-- src: spring-batch-core/src/main/java/org/springframework/batch/core/repository/support/SimpleJobRepository.java:174-182 -->
```java
JobExecution jobExecution = stepExecution.getJobExecution();
this.jobExecutionDao.synchronizeStatus(jobExecution);

if (jobExecution.isStopped() || jobExecution.isStopping()) {
	this.stepExecutionDao.synchronizeStatus(stepExecution);
	stepExecution.setTerminateOnly();
}

stepExecutionDao.updateStepExecution(stepExecution);
```

分块步骤在循环条件里看这个记号，也认线程中断：

<!-- src: spring-batch-core/src/main/java/org/springframework/batch/core/step/item/ChunkOrientedStep.java:831-842 -->
```java
private boolean interrupted(StepExecution stepExecution) {
	// check internal interruption via user defined policy
	try {
		this.interruptionPolicy.checkInterrupted(stepExecution);
	}
	catch (JobInterruptedException exception) {
		stepExecution.setTerminateOnly();
		return true;
	}
	// check external interruption via job operator
	return stepExecution.isTerminateOnly();
}
```

`TaskletStep` 在每次调用 `tasklet.execute` 的事务前后各看一次：

<!-- src: spring-batch-core/src/main/java/org/springframework/batch/core/step/tasklet/TaskletStep.java:269-288 -->
```java
// Before starting a new transaction, check for
// interruption.
interruptionPolicy.checkInterrupted(stepExecution);

RepeatStatus result;
try {
	result = new TransactionTemplate(transactionManager, transactionAttribute)
		.execute(new ChunkTransactionCallback(chunkContext, semaphore));
}
catch (UncheckedTransactionException e) {
	// Allow checked exceptions to be thrown inside callback
	throw (Exception) e.getCause();
}

chunkListener.afterChunk(chunkContext);

// Check for interruption after transaction as well, so that
// the interrupted exception is correctly propagated up to
// caller
interruptionPolicy.checkInterrupted(stepExecution);
```

看到记号后抛 `JobInterruptedException`，步骤记 `STOPPED`。最后一批刚做完才看到，也按停止记（`AbstractStep.java` 248-251 行）。手上这一批：照常做完、提交。配了线程池并发处理时，步骤线程在等处理结果时被中断则不同：回滚这一批（`ChunkOrientedStep.java` 689-695 行）。

同一次 `stop` 还会调步骤的停止回调（`StoppableStep.stop`，缺省置记号）。回调在**发停止请求的那个进程里**执行，改的是停止方读出来的对象。跨进程时它碰不到正在跑的那个实例。

## 实现者写什么

- 普通分块步骤不用写；`Tasklet` 要每次做一批就返回 `CONTINUABLE`。
- 一次调用要跑很久的 `Tasklet`：实现 `StoppableTasklet.stop` 去打断手里的活（只在同进程有效），并在内部自己查记号。
- 进程收到关闭信号时停作业：自己注册 `JobExecutionShutdownHook`。停下后续做：重启这次执行，从每批提交时存的位置接着走，见[每批存检查点](../x15/S53-checkpoint-per-chunk.md)。

## 写错了谁来拦

- 作业没在跑：`stop` 抛 `JobExecutionNotRunningException`。第二次调用读到的已不是在跑状态，同样会抛。
- 长 `Tasklet` 不返回、也不查记号：停不下来，没人拦。
- 停没停下来：`stop` 返回 `true` 只说明记号写进去了。框架不等，也没有停止时限。
- 进程已经死了：记号没人应。要用 `JobOperator.recover` 把它改成 `FAILED` 再续（先确认真死了）。
- 某批事务提交结果不明：记 `UNKNOWN`，拒绝续跑，要人工查。

## 照着写

### 规则

1. 停止方只递记号，不改进度、不改业务数据；对没在跑的给明确回答，重复发结果一致。检查：连发两次停，账本和叫停时刻不变，不出错。
2. 「请停」和「已停」分成两个状态，终态只由干活方退出时写。业务要另有干活方自己写的回执（比如步骤结束时的监听器里写一笔），不拿框架记录当回执。检查：干活方卡住时，查到的是「请停」而不是「已停」。
3. 开工前查一次，每批开头查一次；一批要短，长事切成批，不在一次调用里做完。线程被中断、没人请停的，也在批间停下，记「中断待续」，不记「已停」（卡上是 R9、硬规则 2；请停在先又被中断、没有在途调用悬着的仍记「已停」）。检查：发停后最多再做一批；只中断线程，记的是「中断待续」，能续做。
4. 看到记号后不开新批；手上这批做完。进度记到确实做完的那一笔，和结果一起提交。外部调用结果不明就记「不明」，不记「已停」。检查：停下后账本和实际做成的笔数一致。
5. 停止方带时限地等回执，到点报出是哪一批、停在哪；时限不小于「一整批最长耗时＋收尾＋轮询间隔」。检查：时限配小了启动失败；干活方卡住时停止方按时报错。
   对规格卡的 `W ≥ P+U+C+F`：`stopWait` 是 W；U 是两次自查之间，调银行占 `batchSize × callTimeout`，每批开头读名单、核对和逐笔记账也在这一段，本页把它们和收尾 F 一起填进 `wrapUp`；P 是记号写下到干活方能看见，这里直接读库当 0，读写慢就并进 `wrapUp`；没有子动作，C 是 0；`poll` 是停止方查回执的间隔，卡的式子里没有。
6. 续做要人显式发起，只从「已停」「失败」「中断待续」接，开新一轮并记下是谁发起的，旧轮次写不进来。检查：巡检和定时任务走的开跑入口拉不起停下的批次。
7. 干活方不管怎么退出都写终态。检查：批里抛 `Error`，记录不停在「请停」。
8. 停止和做完同时到，认谁写死在代码里；本页认停，续做发现没有剩余就记完成。检查：最后一批期间发停，结果确定。
9. 一笔一记，不只记一个位置：调外部之前记「要发」和发的内容，成了马上记「已发」，明确被拒才删掉。检查：批里第 2 笔超时，第 1 笔在账本上是「已发」。
10. 名单能改的，开新批之前拿整份名单和账本核对。已发单据改了内容、被撤掉、换了单号，都列给人看，一笔也不再发；追回、补差或认下以后，由人逐笔登记才放行。检查：停下后改掉已发一笔的金额，续做被拒并指出是哪一笔。
11. 结果不明要有改状态的入口：人查清后逐笔定「已付」或「没付」，留经办人和凭证；定「没付」要有银行的拒付或作废确认，光是「查不到」不算。定完仍要另外发起续做。检查：定论前续做被拒；定「已付」后续做不重发。
12. 「请停」的人、时刻、原因单独落库（重复发不改第一次的），另有独立的定时巡检按它报超时没停的。检查：没有任何调用在等，把时钟拨过时限，巡检照样报出，三样都在。

### 骨架

示意，已编译；停下续做、请停原因、线程中断、改名单和撤单后续做、停不下和巡检、停和做完撞上、超时不明和人工定论、拒付、中途 `Error` 几条路径另写内存版 `main` 跑过（Java 21，多线程），没接数据库和框架，没杀过进程。

| 块（类名） | 管哪几条规则 | 能不能省 |
|---|---|---|
| **只叫停的核心**：`Status`、`StopAnswer`、`Stop`、`Run`、`Payout`、`Sent`、`NotPaid`、`PayoutSource`、`Bank`、`RunStore` 和 `MemoryRunStore`（`resolve`、`accept` 除外）、`PayoutWorker.run` | 1–4、6–9、12 | 不能。上线时内存实现换成数据库实现 |
| **只叫停的核心**：`StopConfig`、`PayoutControl`、`StopTimedOut` | 5、12 | 不能 |
| `resolve` | 11 | 可选：调外部可能结果不明时要（打款、发货）；单元和记账在同一个本地事务里的省 |
| `differences`、`Diff`，和 `run`、`resume` 里的调用 | 10 | 可选：停下后或跑着时名单能改才要 |
| `accept` | 10 | 可选：名单对不上、处理完还要同一批接着发时才要；删 `differences` 时一起删 |
| `PayoutApp` | 6 的接线 | 已有装配时省。照样要做：续做单独一个入口、`patrol` 挂独立定时器 |

<!-- skel -->
```java
import java.time.*;
import java.util.*;
import java.util.function.Consumer;
import java.util.stream.Collectors;
// 规则 2：「请停」和「已停」是两个状态
enum Status { RUNNING, STOP_REQUESTED, STOPPED, DONE, FAILED, INTERRUPTED, UNKNOWN }   // INTERRUPTED 即「中断待续」
enum StopAnswer { ACCEPTED, ALREADY_REQUESTED, NOT_RUNNING }
record Stop(String by, String reason, Instant at) {}
/** stop 为 null 表示本轮没人叫停过；checkedAt 是干活方最后一次自查的时刻。上线时一轮一行，旧轮次留着。 */
record Run(String batchId, int round, Status status, Stop stop, Instant checkedAt, String note) {}
record Payout(String itemId, String payee, long cents) { String content() { return payee + " " + cents; } }
/** 账本的一笔。content 是和名单核对用的内容：发的时候记下，人工认下差异时才改。 */
record Sent(String content, boolean confirmed) {}
record Diff(String itemId, String sent, String listNow) {}
final class NotPaid extends RuntimeException { NotPaid(String message) { super(message); } }   // 银行明确答复没付
/** 执行记录（按批次号唯一）和逐笔账本。每个方法是一个事务；「条件更新」指 where 里带原状态、轮次，看影响行数。 */
interface RunStore {
    Run open(String batchId);                       // 首次开跑，定时任务只能走这里：insert，批次号唯一键挡重复
    // 规则 6：续做只从已停、失败、中断待续接，要写明谁发起。条件更新：round+1，账本沿用
    Run reopen(String batchId, String operator);
    // 规则 1、12：停止方只写记号。update 状态、停的人、原因、时刻 where status = RUNNING；重复发不改第一次的；人或原因为空抛错
    StopAnswer requestStop(String batchId, String operator, String reason);
    Run read(String batchId);
    List<Run> all();
    Map<String, Sent> ledger(String batchId);
    boolean checkIn(String batchId, int round);     // 干活方自查：一条条件更新写自查时刻，带回记号
    // 规则 9：调银行之前记「要发」。同一事务里锁住执行记录核对轮次，再写账本
    void intend(String batchId, int round, Payout p);
    void settle(String batchId, String itemId, boolean paid);   // 付了改「已发」，明确没付才删
    // 规则 2、8：终态只有干活方退出时写。一条条件更新里裁决：已经「请停」的，「做完」「中断待续」也记「已停」
    void exit(String batchId, int round, Status end, String note);
    // 规则 11（可选）：update 执行记录 where status = UNKNOWN，和账本那一笔同一事务，改记「失败」，定论只定一次
    void resolve(String batchId, String itemId, boolean paid, String operator, String proof);
    // 规则 10（可选）：update 账本 where 内容 = 看到的旧内容 and 已发
    void accept(String batchId, Diff seen, String operator, String how);
}
/** 内存版。 */
final class MemoryRunStore implements RunStore {
    private final Map<String, Run> runs = new HashMap<>();
    private final Map<String, Map<String, Sent>> ledgers = new HashMap<>();
    private final InstantSource clock;
    MemoryRunStore(InstantSource clock) { this.clock = clock; }
    public synchronized Run open(String batchId) {
        if (runs.containsKey(batchId))
            throw new IllegalStateException(batchId + " 开过了，现在是 " + runs.get(batchId).status());
        return put(new Run(batchId, 1, Status.RUNNING, null, null, ""));
    }
    public synchronized Run reopen(String batchId, String operator) {
        Run old = runs.get(batchId);
        if (operator.isBlank() || old == null || (old.status() != Status.STOPPED && old.status() != Status.FAILED && old.status() != Status.INTERRUPTED))
            throw new IllegalStateException(batchId + " 不能续做：" + (old == null ? "没开过" : old.status()));
        return put(new Run(batchId, old.round() + 1, Status.RUNNING, null, null, operator + " 续做"));
    }
    public synchronized StopAnswer requestStop(String batchId, String operator, String reason) {
        if (operator.isBlank() || reason.isBlank()) throw new IllegalArgumentException("叫停要写明谁、为什么");
        Run run = runs.get(batchId);
        if (run != null && run.status() == Status.STOP_REQUESTED) return StopAnswer.ALREADY_REQUESTED;   // 不重新计时
        if (run == null || run.status() != Status.RUNNING) return StopAnswer.NOT_RUNNING;
        // 规则 12：谁、何时、为什么单独落库，之后改状态都带着它
        put(new Run(batchId, run.round(), Status.STOP_REQUESTED, new Stop(operator, reason, clock.instant()), run.checkedAt(), run.note()));
        return StopAnswer.ACCEPTED;
    }
    public synchronized Run read(String batchId) { return runs.get(batchId); }
    public synchronized List<Run> all() { return List.copyOf(runs.values()); }
    public synchronized Map<String, Sent> ledger(String batchId) { return Map.copyOf(ledgers.getOrDefault(batchId, Map.of())); }
    public synchronized boolean checkIn(String batchId, int round) {      // 干活方自查：记下时刻，带回记号
        Run run = current(batchId, round);
        put(new Run(batchId, round, run.status(), run.stop(), clock.instant(), run.note()));
        return run.status() == Status.STOP_REQUESTED;
    }
    public synchronized void intend(String batchId, int round, Payout p) {
        current(batchId, round);
        ledgers.computeIfAbsent(batchId, k -> new HashMap<>()).put(p.itemId(), new Sent(p.content(), false));
    }
    public synchronized void settle(String batchId, String itemId, boolean paid) {
        if (paid) ledgers.get(batchId).computeIfPresent(itemId, (k, s) -> new Sent(s.content(), true));
        else ledgers.get(batchId).remove(itemId);
    }
    public synchronized void exit(String batchId, int round, Status end, String note) {
        Run run = current(batchId, round);
        if ((end == Status.DONE || end == Status.INTERRUPTED) && run.status() == Status.STOP_REQUESTED) {   // 请停可能刚好落在自查之后
            end = Status.STOPPED;
            note = "退出时已有停止请求：" + note;
        }
        put(new Run(batchId, round, end, run.stop(), run.checkedAt(), note));
    }
    public synchronized void resolve(String batchId, String itemId, boolean paid, String operator, String proof) {
        Run run = runs.get(batchId);
        Sent sent = ledger(batchId).get(itemId);
        if (run == null || run.status() != Status.UNKNOWN || sent == null || sent.confirmed()
                || operator.isBlank() || proof.isBlank())
            throw new IllegalStateException(batchId + " " + itemId + " 不是待定论的单据，或没填经办人、凭证");
        settle(batchId, itemId, paid);      // 定完记「失败」，续做要另外发起
        put(new Run(batchId, run.round(), Status.FAILED, run.stop(), run.checkedAt(),
                operator + " 定论 " + itemId + (paid ? " 已付 " : " 没付 ") + proof));
    }
    public synchronized void accept(String batchId, Diff seen, String operator, String how) {
        Sent sent = ledger(batchId).get(seen.itemId());
        if (sent == null || !sent.confirmed() || !sent.content().equals(seen.sent())
                || operator.isBlank() || how.isBlank())
            throw new IllegalStateException(seen.itemId() + " 不能登记：重新取差异，填经办人和处理办法");
        ledgers.get(batchId).put(seen.itemId(), new Sent(seen.listNow(), true));
        System.getLogger("payout").log(System.Logger.Level.INFO, operator + " 认下 " + seen + "：" + how);
    }
    private Run put(Run run) { runs.put(run.batchId(), run); return run; }
    private Run current(String batchId, int round) {
        Run run = runs.get(batchId);
        if (run == null || run.round() != round
                || (run.status() != Status.RUNNING && run.status() != Status.STOP_REQUESTED))
            throw new IllegalStateException(batchId + " 第 " + round + " 轮已经不归本执行方");
        return run;
    }
}
/** 返回当前整份名单。改内容不换单号。 */
interface PayoutSource { List<Payout> load(String batchId); }
interface Bank {
    /** 同一个 key 只付一次；明确没付抛 NotPaid；必须在 timeout 内返回，不知道结果就抛别的异常。 */
    void pay(String key, String payee, long cents, Duration timeout);
}
/** wrapUp：每批读名单、核对、逐笔记账，加上写终态。 */
record StopConfig(int batchSize, Duration callTimeout, Duration wrapUp, Duration poll, Duration stopWait) {
    StopConfig {
        // 规则 5：等待时限装得下「一整批 + 收尾 + 一次轮询」
        Duration worst = callTimeout.multipliedBy(batchSize).plus(wrapUp).plus(poll);
        if (batchSize <= 0 || !callTimeout.isPositive() || !poll.isPositive() || stopWait.compareTo(worst) < 0)
            throw new IllegalArgumentException("停止等待时限至少要 " + worst);
    }
}
final class PayoutWorker {
    private final RunStore store;
    private final PayoutSource source;
    private final Bank bank;
    private final StopConfig cfg;
    PayoutWorker(RunStore store, PayoutSource source, Bank bank, StopConfig cfg) { this.store = store; this.source = source; this.bank = bank; this.cfg = cfg; }
    // 规则 10：名单和账本逐笔比。改了内容、撤掉、改了单号的已发单据都列出来
    List<Diff> differences(String batchId, List<Payout> list) {
        Map<String, String> now = list.stream().collect(Collectors.toMap(Payout::itemId, Payout::content));   // 单号重复直接抛错
        return store.ledger(batchId).entrySet().stream()
                .filter(e -> e.getValue().confirmed())   // 没定论的走 resolve；混进来的话续做被拒，resolve 又进不去
                .map(e -> new Diff(e.getKey(), e.getValue().content(), now.getOrDefault(e.getKey(), "已撤掉")))
                .filter(d -> !d.sent().equals(d.listNow())).toList();
    }
    List<Diff> differences(String batchId) { return differences(batchId, source.load(batchId)); }
    void run(Run opened) {
        String id = opened.batchId();
        int round = opened.round();
        Status end = Status.FAILED;           // 规则 7：怎么退出都要写终态，停止方才等得到
        String note = "异常退出";
        try {
            while (true) {
                if (store.ledger(id).values().stream().anyMatch(s -> !s.confirmed())) {
                    end = Status.UNKNOWN;     // 规则 11：有没定论的单据，先查清，不往下发
                    note = "账本里有没定论的单据";
                    return;
                }
                // 规则 3：开工前和每批开头都查；被中断而没人请停的记「中断待续」
                boolean asked = store.checkIn(id, round);
                if (asked || Thread.currentThread().isInterrupted()) {
                    end = asked ? Status.STOPPED : Status.INTERRUPTED;    // 规则 8：认停；续做发现没有剩余即完成
                    note = (asked ? "按请求停下" : "线程中断") + "，账本里 " + store.ledger(id).size() + " 笔";
                    return;
                }
                List<Payout> list = source.load(id);       // 每批重读，跑着的时候被改了也核得出来
                List<Diff> diffs = differences(id, list);
                if (!diffs.isEmpty()) {                    // 规则 10：对不上就一笔都不再发
                    note = "名单和已发对不上：" + diffs;
                    throw new IllegalStateException(note);
                }
                Set<String> done = store.ledger(id).keySet();
                List<Payout> batch = list.stream().filter(p -> !done.contains(p.itemId())).limit(cfg.batchSize()).toList();
                if (batch.isEmpty()) {
                    end = Status.DONE;
                    note = "全部发完";
                    return;
                }
                // 规则 4：看到记号后不开新批；已经开的这一批做完
                for (Payout p : batch) {
                    store.intend(id, round, p);            // 规则 9
                    end = Status.UNKNOWN;                  // 规则 4：从这里到记下结论，怎么抛错都算结果不明，不记「已停」
                    note = p.itemId() + " 结果不明";
                    try {
                        bank.pay(id + ":" + p.itemId(), p.payee(), p.cents(), cfg.callTimeout());
                    } catch (NotPaid e) {
                        store.settle(id, p.itemId(), false);
                        end = Status.FAILED;
                        note = p.itemId() + " 银行拒付：" + e.getMessage();
                        throw e;
                    }
                    store.settle(id, p.itemId(), true);    // 规则 9
                    end = Status.FAILED;
                    note = "异常退出";
                }
            }
        } finally {
            store.exit(id, round, end, note);
        }
    }
}
final class StopTimedOut extends RuntimeException {
    StopTimedOut(Run run) { super(run.batchId() + " 到时限还没停下：" + run); }
}
/** 运营后台。 */
final class PayoutControl {
    private final RunStore store;
    private final StopConfig cfg;
    private final InstantSource clock;
    PayoutControl(RunStore store, StopConfig cfg, InstantSource clock) { this.store = store; this.cfg = cfg; this.clock = clock; }
    // 规则 5：带时限地等干活方自己写下终态；等不到就报出来，不替它改状态
    Run stopAndWait(String batchId, String operator, String reason) throws InterruptedException {
        if (store.requestStop(batchId, operator, reason) == StopAnswer.NOT_RUNNING)
            throw new IllegalStateException(batchId + " 没在跑");
        long deadline = System.nanoTime() + cfg.stopWait().toNanos();
        while (true) {
            Run run = store.read(batchId);
            if (run.status() != Status.STOP_REQUESTED) return run;   // 可能是 STOPPED、FAILED、UNKNOWN
            if (System.nanoTime() - deadline >= 0) throw new StopTimedOut(run);
            Thread.sleep(cfg.poll());
        }
    }
    // 规则 12：定时巡检只看落库的记录，发起停止的页面关了、进程重启了也报得出来
    void patrol(Consumer<String> alert) {
        for (Run run : store.all())
            if (run.status() == Status.STOP_REQUESTED && clock.instant().isAfter(run.stop().at().plus(cfg.stopWait())))
                alert.accept("叫停超时还没停下：" + run);
    }
}
/** 装配。patrol 由调用方挂到定时器上，和干活线程分开。 */
record PayoutApp(PayoutWorker worker, PayoutControl control, RunStore store) {
    static PayoutApp wire(PayoutSource source, Bank bank, StopConfig cfg, InstantSource clock) {
        RunStore store = new MemoryRunStore(clock);
        return new PayoutApp(new PayoutWorker(store, source, bank, cfg), new PayoutControl(store, cfg, clock), store);
    }
    Thread start(String batchId) { return launch(store.open(batchId)); }
    // 规则 6：续做是另一个入口，由人显式发起
    Thread resume(String batchId, String operator) {
        List<Diff> diffs = worker.differences(batchId);      // 规则 10：当场报给发起续做的人
        if (!diffs.isEmpty()) throw new IllegalStateException("名单和已发对不上，先处理：" + diffs);
        return launch(store.reopen(batchId, operator));
    }
    private Thread launch(Run opened) {
        return Thread.ofPlatform().name("payout-" + opened.batchId()).start(() -> worker.run(opened));
    }
}
```

### 和 S33 页合着用

本页骨架已含[意图日志与重放](../../own/x15/S33-bank-payout.md)规则 1、3、4 的大部分，接数据库或要自动查证时再看它。以本页骨架为底：停、等、续做、轮次、接口名都以本页为准。从那页取规则 1（记意图的事务提交了才调银行，调银行不放在事务里）、2（幂等键和发的内容以库里存的为准，单号不复用）、3（只有明确结论才动钱）、4（改状态和动钱同一个事务，定论只定一次）。要自动查证和处理进程宕机，再取它的 `Bank.query` 和规则 6。规则 2 在本页只管账本里还记着的单据；拒付或定「没付」删掉以后，要改内容重发的换新单号，旧键配新内容银行认的还是第一次那份。

那页的 `runOnce` 定时捡起所有没做完的单子，整段搬过来会绕过「请停」和「人显式续做」。要用它查旧单，只许查结果，不许对叫停过的批次发新请求或重发；这一点听本页和规格卡硬规则 15。

### 边界情况

- 空名单：直接记完成。线程被中断见规则 3。参数为 null：骨架没有处理。长时间睡眠：骨架没有；业务里批间要等的，等待条件带上记号，停止时叫醒。
- 重复请停：回「已经请过」，叫停时刻不变；对没在跑的回「没在跑」。重复开跑：第二次被挡住。
- 名单改动：新加的单据不管单号大小都会发；撤掉没发的就不发了。骨架认不出换号，新号当新单据发：认下旧号之前，没追回又不想再付的，先把新号撤掉。认下以后旧号不再发，追回后要重发的换新单号。已发的改了内容、撤掉或换号，续做当场被拒，跑着的时候改的在下一批开头停下并记「失败」。单号重复直接抛错。
- 记完「完成」以后才改的名单：没有人触发核对。改名单的后台要调 `differences` 给人看；这时新加的单据也不会发。
- 名单很大：骨架每批读整份名单和账本。上线时改成数据库里按单号关联查差异和未发的。
- 并发：状态和账本的读改写在 `RunStore` 的锁里。上线时照 `RunStore` 各方法的注释写。两个人同时续做只有一个成。`finally` 里写终态自己抛错（库断了）会盖掉原来的异常，记录停在「运行中」或「请停」；上线时接住，把两个都记下来。
- 批中间进程死掉：记录停在「运行中」或「请停」，后者巡检会报，前者骨架发现不了。业务里要靠心跳或租约判死（S37）。账本里有「要发」没结论的，记「结果不明」走规则 11；没有的记「中断待续」（状态有了，判死和改写它的代码骨架没有）。都不记「已停」，本轮请过停的不许自动续。`settle` 不带轮次条件，前提是一轮只由干活方自己的 `exit` 结束；加了判死接手，`settle` 也要按轮次条件更新，免得旧执行方晚到的结论改到新一轮的账。
- 单笔超时不知道成没成：记「不明」，不许续跑，查清后走 `resolve`。`resolve` 只查凭证非空，拦不住拿「查不到」当凭证，这个入口要限权。定「没付」后续做用旧键和名单上现在的内容发：键已作废或内容要改的，先给它换新单号。经办人、凭证和 `accept` 的处理办法，上线时单独落库（骨架只写在备注和日志里）。
- 银行拒付：本轮记「失败」，账本删掉这一笔。整轮停下是本页的选择；代发里也常见记下这一笔、接着发别的，那就在账本里留「拒付」不删（删了下一批又挑到它），额度和记法见 [S46 坏几条先记下跳过](../x7/S46-skip-quota.md)。同一个键银行多半还回拒付（推断），要重发就换新单号，不发就从名单撤掉。
- 时限：靠 `bank.pay` 守超时。它不守，停止方仍按时报 `StopTimedOut`，巡检也会报，但干活线程还占着。巡检只报停在「请停」的，「不明」要另接告警；多台机器时叫停时刻和巡检用数据库的钟。
- 子任务（分区、线程池）：骨架没有处理。每个子任务查同一个记号，停止方等全部回执。

### 和规格卡不一样的地方

本页对照[规格卡 S55](../../../shapes/S55-cooperative-stop.md)。

- 卡要求「已停」只由执行方退出时写。用框架时听卡：另建干活方自己写的回执（规则 2）。
- 框架不等回执、没有时限；卡要求停止方限时等并列出没停的。听卡（规则 5、12）。
- 框架对不在跑的作业、重复请求抛异常；卡建议重复请求结果一致。业务自己的接口听卡；直接调 `stop` 时把这个异常当「没在跑」处理。
- 没停名单要带实例（硬规则 11），骨架只有批次和最后自查时间。
- 下面这些骨架里没有，有对应场景时听卡补上（第 7 节硬规则号）：叫醒正在睡或在等的干活方（4）；子动作取法（7，扩展点表「子动作取法」）；清理和补偿段（6、16、17）；停机宽限等时限的式子（13，第 2 节「几个数之间要算得拢」）；读记号单次有时限、连续失败按请停（14）；跨机器的判死时限（18）；进程死了记哪个终态（2、12，R18）。
- 卡还要求停不下时能升级（强杀、转人工）。骨架只报出来，不强杀，听卡（硬规则 11）：接住 `StopTimedOut` 和巡检告警后按自己的预案处理。
- 终态怎么定（硬规则 2）：卡要写终态的条件更新里核对请停字段。骨架是这一种：`exit` 一步裁决，已请停的「做完」「中断待续」都记「已停」。卡另要清理和写终态前清掉中断标志、做完补回，骨架没做，接数据库时听卡。中断让读名单、读写库抛错的，骨架记「失败」而不是「中断待续」，这里也听卡。
- 在途调用没拿到结果：卡看重做保护，成立（业务幂等键、对方认、保留期够）的记「中断待续」续做、请过停的不自动续，不成立的记「结果不明」。骨架不分，除银行明确拒付外一律记「结果不明」等人定论，进程死了留下「要发」的也按这个办（见边界情况），比卡严；**照本页**，理由：打的是钱，`Bank` 也没声明键的保留期。
