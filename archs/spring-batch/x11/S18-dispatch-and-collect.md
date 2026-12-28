# 一块块发给工作机做，收齐了才算完（`ChunkMessageChannelItemWriter`）

[← 返回](README.md) · [规格卡](../../../shapes/S18-request-completion.md) · 实例 [`Z14-02`](cases/Z14-02.md)、[`Z14-05`](cases/Z14-05.md)、[`Z14-04`](cases/Z14-04.md)、[`Z14-06`](cases/Z14-06.md)、[`Z07-14`](cases/Z07-14.md)，部分 · [直接看「照着写」](#照着写)

## 什么时候照它写

读数据只能在一处，处理很慢，要分给别的进程。管理端把数据切块发出去，要记清发了几块、回了几块，全部回来才算完。例子：把对账明细按块发给多台工作机核对，管理端汇总差异笔数。

对应卡上的拆单汇总：份名是（批次号, 序号），收口条件是「全部回来」，合并是计数相加；够 K 份、先到的一份算数这两种看[规格卡](../../../shapes/S18-request-completion.md)。

什么时候别用：数据能按键值切开、每台机器自己读，看[切成几份分头做](S18-split-and-aggregate.md)，更省传输、重跑也简单。

## 框架固定的流程

管理端的写出器不写库，只发消息。在途超过上限就先收一个应答再发。

<!-- src: spring-batch-integration/src/main/java/org/springframework/batch/integration/chunk/ChunkMessageChannelItemWriter.java:109-123 -->
```java
// Block until expecting <= throttle limit
while (localState.getExpecting() > throttleLimit) {
	getNextResult();
}

if (!items.isEmpty()) {

	ChunkRequest<T> request = localState.getRequest(items);
	if (logger.isDebugEnabled()) {
		logger.debug("Dispatching chunk: " + request);
	}
	messagingGateway.send(new GenericMessage<>(request));
	localState.incrementExpected();

}
```

这个限量等待只看在途数。每次收等多久看发送模板的 `receiveTimeout`，整批最长等多久要业务自己定（规则 3）。

步骤正常走完后，在 `afterStep` 里收剩下的，再把各工作端带回的计数并进步骤。

<!-- src: spring-batch-integration/src/main/java/org/springframework/batch/integration/chunk/ChunkMessageChannelItemWriter.java:136-152 -->
```java
@Override
public ExitStatus afterStep(StepExecution stepExecution) {
	if (!(stepExecution.getStatus() == BatchStatus.COMPLETED)) {
		return ExitStatus.EXECUTING;
	}
	long expecting = localState.getExpecting();
	boolean timedOut;
	try {
		logger.debug("Waiting for results in step listener...");
		timedOut = !waitForResults();
		logger.debug("Finished waiting for results in step listener.");
	}
	catch (RuntimeException e) {
		logger.debug("Detected failure waiting for results in step listener.", e);
		stepExecution.setStatus(BatchStatus.FAILED);
		return ExitStatus.FAILED.addExitDescription(e.getClass().getName() + ": " + e.getMessage());
	}
```

<!-- src: spring-batch-integration/src/main/java/org/springframework/batch/integration/chunk/ChunkMessageChannelItemWriter.java:217-238 -->
```java
protected boolean waitForResults() throws AsynchronousFailureException {
	int count = 0;
	int maxCount = maxWaitTimeouts;
	Throwable failure = null;
	if (logger.isInfoEnabled()) {
		logger.info("Waiting for " + localState.getExpecting() + " results");
	}
	while (localState.getExpecting() > 0 && count++ < maxCount) {
		try {
			getNextResult();
		}
		catch (Throwable t) {
			logger.error("Detected error in remote result. Trying to recover " + localState.getExpecting()
					+ " outstanding results before completing.", t);
			failure = t;
		}
	}
	if (failure != null) {
		throw wrapIfNecessary(failure);
	}
	return count < maxCount;
}
```

`maxWaitTimeouts`（缺省 40）限的是收尾（和重启收积压）时收几次，收到和空等都算一次，所以要比 `throttleLimit + 1` 大出一截。每次最多等多久由发送模板的 `receiveTimeout` 定，它是负数时一直阻塞。

已发、已收两个数随步骤上下文落库，重启时 `open` 先按这两个数把积压收完，收不齐就报错。

<!-- src: spring-batch-integration/src/main/java/org/springframework/batch/integration/chunk/ChunkMessageChannelItemWriter.java:185-198 -->
```java
public void open(ExecutionContext executionContext) throws ItemStreamException {
	if (executionContext.containsKey(EXPECTED)) {
		localState.open(executionContext.getInt(EXPECTED), executionContext.getInt(ACTUAL));
		if (!waitForResults()) {
			throw new ItemStreamException("Timed out waiting for back log on open");
		}
	}
}

@Override
public void update(ExecutionContext executionContext) throws ItemStreamException {
	executionContext.putInt(EXPECTED, localState.expected.intValue());
	executionContext.putInt(ACTUAL, localState.actual.intValue());
}
```

工作端处理一块，回一条。跳过超限一类回失败应答；容错处理器抛的别的异常不回话，原样抛给中间件重投（`ChunkProcessorChunkRequestHandler.process`）。

## 实现者写什么

| 要写的 | 说明 |
|---|---|
| 管理端步骤 | `RemoteChunkingManagerBuilder` 给出应答通道、`throttleLimit`、`maxWaitTimeouts`，发送通道和发送模板二选一，再 `.chunk(n)` 配读取器 |
| 发送模板 | 要控制每次等多久就自己给 `MessagingTemplate`（设默认通道和 `receiveTimeout`），此时不再给发送通道 |
| 工作端 | `RemoteChunkingWorkerBuilder` 配 `ItemProcessor`、`ItemWriter` |
| 中间件 | 请求和应答两个方向都要持久化 |

同一类写法还有两个：

- 本机线程版 `ChunkTaskExecutorItemWriter`：每块提交给线程池，`afterStep` 里逐个 `get()`。任务只记在内存里，读取位置由步骤逐块提交时落库，两者不挂钩。要能按块重启的业务别用它。
- 远程分片 `MessageChannelPartitionHandler`：发的不是数据，是「步骤名 + 执行号」，工作端自己读。结果走应答通道聚合，或轮询仓库里还在跑的份数（`timeout` 缺省 -1，不限时，要设）。
- 整步交给别的进程 `RemoteStep`：发一条「步骤名 + 执行号」，轮询仓库到它不再运行（`timeout` 同样缺省 -1，要设）。工作步骤要能重做。

## 写错了谁来拦

| 写错 | 结果 |
|---|---|
| 工作端没带回作业实例号 | 只记一条警告，应答丢掉 |
| 同一条应答投递两次 | 按收到的条数记账，块序号不参与；业务要另按业务表核对 |
| 应答标记失败 | 抛异常，步骤失败 |
| 收尾等超时 | 步骤记 `FAILED` |
| 应答已经从中间件里消失，重启 | `open` 收不齐，步骤起不来 |
| 工作端写入不能重做 | 没有检查 |

## 照着写

### 规则

1. 发第一块之前把整张清单（批次号、序号、范围）落进登记表，每次发之前记下第几次发；重跑照这张清单，收没收齐只看它。检查：杀掉管理端重启，表里能看出哪几块没发、哪几块没回；重跑时传进别的切法，清单不变。
2. 应答按（批次号, 序号）认账，只记第一个成功的；认不出、重复的丢弃并告警。检查：应答投两次，总数不变。
3. 在途有上限；每次收有单次超时，整个批次有总时限，到点停发。总时限不小于「⌈块数上限 ÷ 在途上限⌉ × 单块时限 + 余量」，装配时就查。检查：丢掉一条应答，任务在总时限后失败，不挂死；总时限配小了装配失败。
4. 在步骤内部等齐，照清单点名，并核对成功块数、总条数都对得上，才算成功。检查：让一块失败，步骤是失败的；打乱应答顺序，结论相同。
5. 重跑先把队列里积压的应答记上账，再看登记表：成功过的不发；没发出的、确认失败的直接发；发过却没结论的记「未知」，先查单，查到做成了就记账，查明没做成才重发，查不明的不发、转人工。检查：应答丢了，重跑靠查单记上账，不重发；请求丢了，查明之前不重发。
6. 工作端按（批次号, 序号）幂等：业务写入和处理记录同一事务，重投只回上次结果。检查：同一请求投两次，业务表不变。
7. 工作端成败都回话；交给中间件重投的要限次数，超了进死信并告警。检查：让处理必失败，管理端拿到失败而不是超时。处理抛异常时业务写入整个回滚，失败应答才算确认没做成。（死信在中间件上配，不在骨架里）
8. 可能同时跑的批次，应答要分得开：批次号带业务日期和步骤名，或各用各的应答通道。检查：两个批次并行，数不串。
9. 收口条件是「全部回来」：每次运行只收口一次，之后到的应答只记进登记表，下次重跑时用。检查：总时限失败后才到的应答，下次重跑记得上账，不重发。
10. 清单不许为空，块数有上限，发第一块之前就查。检查：空清单、超过上限都抛异常，一块都没发。

### 骨架

示意，已编译；另写 `main` 用内存队列跑过：正常、应答重复；丢应答（超时后失败，重跑查单记账，不重发）；丢请求（重跑不重发，人工记一条「确认没做成」后才补发）；一块失败（收完其余再失败，重跑补发）；补发后旧的失败应答晚到不记账；重启时队列里有积压应答（先记上账）；两个线程同时跑同一批次；重跑时切法变了照旧清单；空清单、超上限、总时限过小都报错。

<!-- skel -->
```java
import java.time.*; import java.util.*; import java.util.concurrent.*; import java.util.stream.*;
record Block(long fromId, long toId) {}  record Request(String runId, int seq, int attempt, Block block) {}
record Reply(String runId, int seq, int attempt, boolean ok, long checked, long diffs, String error) {}
record Row(int seq, Block block, int sends, Reply reply) {}      // sends=0 没发过；发过而 reply=null 就是「未知」
record Totals(long blocks, long checked, long diffs) {}  record Checked(long checked, long diffs) {}
interface Ledger {                                               // 真实实现是一张表，主键 (run_id, seq)
    int plan(String runId, List<Block> blocks);                  // 第一次整张落库，以后照旧清单；返回块数
    Row row(String runId, int seq);                              // 读最新的一行
    int markSent(String runId, int seq);                         // 发的次数加一，清掉上次的失败结论
    boolean complete(String runId, int seq, Reply reply);        // 成功只记一次；失败只认最近那次发的
}
interface Transport {                                            // 两个方向都要持久化
    void send(Request r);
    Reply receive(String runId, Duration timeout) throws InterruptedException; // 到点返回 null
}
interface Inquiry { Reply inquire(String runId, int seq, int attempt); } // 扩展点：查单。成功应答=做成了；ok=false=查明没做成；null=说不清
final class MemoryLedger implements Ledger {
    private final Map<String, Map<Integer, Row>> runs = new ConcurrentHashMap<>();
    public int plan(String runId, List<Block> blocks) {
        return runs.computeIfAbsent(runId, k -> IntStream.range(0, blocks.size()).boxed().collect( // 规则 1：整张清单只落一次
                Collectors.toConcurrentMap(i -> i, i -> new Row(i, blocks.get(i), 0, null)))).size();
    }
    public Row row(String runId, int seq) { return runs.get(runId).get(seq); }
    public int markSent(String runId, int seq) {
        return runs.get(runId).computeIfPresent(seq, (k, r) -> new Row(seq, r.block(), r.sends() + 1, null)).sends();
    }
    public boolean complete(String runId, int seq, Reply reply) {
        boolean[] taken = {false}; // 清单外的序号不记
        runs.getOrDefault(runId, new HashMap<>()).computeIfPresent(seq, (k, row) -> {
            if (row.reply() != null && row.reply().ok()) return row;              // 规则 2
            if (!reply.ok() && reply.attempt() != row.sends()) return row;        // 旧的那次失败不算数
            taken[0] = true;
            return new Row(seq, row.block(), row.sends(), reply);
        });
        return taken[0];
    }
}
final class Manager {
    private final Ledger ledger; private final Transport transport; private final Inquiry inquiry;
    private final int maxBlocks, maxInFlight; private final Duration poll, total;
    private final Set<String> running = ConcurrentHashMap.newKeySet();
    Manager(Ledger ledger, Transport transport, Inquiry inquiry, int maxBlocks, int maxInFlight,
            Duration poll, Duration blockTimeout, Duration total) {
        if (maxBlocks < 1 || maxInFlight < 1 || poll.isNegative() || poll.isZero()            // 规则 3、10
                || total.compareTo(blockTimeout.multipliedBy((maxBlocks + maxInFlight - 1) / maxInFlight).plus(poll)) < 0)
            throw new IllegalArgumentException("上限和时限要配齐、算得拢");
        this.ledger = ledger; this.transport = transport; this.inquiry = inquiry; this.poll = poll; this.total = total; this.maxBlocks = maxBlocks; this.maxInFlight = maxInFlight;
    }
    Totals run(String runId, List<Block> blocks, long expected) throws InterruptedException {
        if (blocks.isEmpty() || blocks.size() > maxBlocks) throw new IllegalStateException("块数不对 " + blocks.size()); // 规则 10
        if (!running.add(runId)) throw new IllegalStateException("本批次正在跑 " + runId);
        try {
            Instant end = Instant.now().plus(total);
            int count = ledger.plan(runId, blocks);              // 规则 1：先落清单再发
            Set<Integer> waiting = new HashSet<>();
            for (Reply r; Instant.now().isBefore(end) && (r = transport.receive(runId, poll)) != null; )
                ledger.complete(runId, r.seq(), r);              // 规则 5：重启先收积压；清单外的不记
            for (int seq = 0; seq < count; seq++) {
                Row row = ledger.row(runId, seq);
                if (row.reply() != null && row.reply().ok()) continue; // 规则 5：成功过的不发
                if (row.reply() == null && row.sends() > 0) {    // 规则 5：发过没结论，先查单
                    Reply found = inquiry.inquire(runId, seq, row.sends());
                    if (found != null) ledger.complete(runId, seq, found);
                    if (found == null || found.ok()) continue;   // 说不清的不发
                }
                while (waiting.size() >= maxInFlight) collect(runId, waiting, end); // 规则 3
                checkTime(end, waiting.size());
                waiting.add(seq);
                transport.send(new Request(runId, seq, ledger.markSent(runId, seq), row.block()));
            }
            while (!waiting.isEmpty()) collect(runId, waiting, end);     // 规则 4：步骤里面等齐
            return verify(runId, count, expected);                       // 规则 9：只收口这一次
        } finally { running.remove(runId); }
    }
    private static void checkTime(Instant end, int inFlight) {           // 规则 3：到点停发
        if (Instant.now().isAfter(end)) throw new IllegalStateException("超过总时限，在途 " + inFlight + " 块"); }
    private void collect(String runId, Set<Integer> waiting, Instant end) throws InterruptedException {
        checkTime(end, waiting.size());
        Reply r = transport.receive(runId, poll);
        if (r == null) return;
        if (r.runId().equals(runId) && ledger.complete(runId, r.seq(), r)) waiting.remove(r.seq()); // 失败也记下了
        else System.getLogger("manager").log(System.Logger.Level.WARNING, "认不出、重复或过时的应答 " + r); // 规则 2
    }
    private Totals verify(String runId, int count, long expected) {     // 规则 4：照清单点名
        long ok = 0, checked = 0, diffs = 0; List<String> errors = new ArrayList<>();
        for (int seq = 0; seq < count; seq++) {
            Row row = ledger.row(runId, seq); Reply r = row.reply();
            if (r != null && r.ok()) { ok++; checked += r.checked(); diffs += r.diffs(); }
            else errors.add(seq + ":" + (r != null ? r.error() : row.sends() > 0 ? "未知" : "未发"));
        }
        if (ok != count || checked != expected)
            throw new IllegalStateException("没对齐 块 " + ok + "/" + count + " 条 " + checked + "/" + expected + " " + errors);
        return new Totals(ok, checked, diffs);
    }
}
interface Checker { Checked check(String runId, Block block); }  // 按主键覆盖写差异记录
final class Worker implements Inquiry {
    private final Checker checker;
    private final Map<String, Reply> done = new ConcurrentHashMap<>();   // 真实实现：和差异记录同事务落表
    Worker(Checker checker) { this.checker = checker; }
    Reply handle(Request q) {
        try {
            return done.computeIfAbsent(q.runId() + "/" + q.seq(), key -> {  // 规则 6：重发只回上次结果
                Checked c = checker.check(q.runId(), q.block());
                return new Reply(q.runId(), q.seq(), q.attempt(), true, c.checked(), c.diffs(), null);
            });
        } catch (RuntimeException e) {                                   // 规则 7：失败也要回话
            return new Reply(q.runId(), q.seq(), q.attempt(), false, 0, 0, e.toString());
        }
    }
    public Reply inquire(String runId, int seq, int attempt) { return done.get(runId + "/" + seq); } // 没记录可能还在队列里：说不清
}
final class ReconcileJob {                                              // 调用方；expected 是冻结后从业务表数出的条数
    static Totals reconcile(Manager manager, String date, long minId, long maxId, long expected) throws InterruptedException {
        List<Block> blocks = new ArrayList<>();
        for (long from = minId; from <= maxId; from += 500)
            blocks.add(new Block(from, Math.min(from + 499, maxId)));
        return manager.run("reconcile-" + date, blocks, expected);       // 规则 8：批次号带业务日期和步骤名
    }
}
```

用框架写时：框架只记两个总数，不记哪一块回了。要守规则 2、4，就在步骤之后加一个核对步骤，按业务表数条数和差异，对不上让作业失败。

### 边界情况

- 空输入：范围为空，清单为空，抛异常（规则 10）。
- 重复、重入：同一批次号在本进程里再进入报错（多进程靠批次号唯一锁，骨架没有处理）。重复应答见规则 2。
- 并发：内存登记表按序号原子更新；落库版用条件更新。
- 超时或结果不明：超过总时限抛异常，已发的块可能仍在做，下次重跑先查单。开跑时收积压要多等一个单次超时。
- 请求丢了：工作端没有记录，查单答不出。人查清队列里已经没有、也没在做之后，往登记表记一条这次发送的失败应答（`complete`），下次重跑才补发。
- 进程中途被杀：记过发送、没发成的块也按「未知」处理，同上。
- 数量上限：在途数和块数见规则 3、10。
- 长时间运行：登记表和工作端记录按批次清理，骨架没有处理。
- 明细在批次中途变化：重跑照第一次的清单，条数对不上会报错，业务上先冻结待对账的数据。

### 和规格卡不一样的地方

- 规格卡要求子请求个数和并发都有上限、父超时停发并取消在途。框架只有在途上限（缺省 6），发送途中没有总时限，也没有取消。**听规格卡**（规则 3、10）。发出去的消息撤不回，靠查单和工作端幂等。
- 规格卡要求份名清单落库、重跑照清单。框架落库的是发出和收回两个数。**听规格卡**（规则 1）。
- 规格卡要求重复应答不再进完成处理。框架按条数记账。**听规格卡**（规则 2）。
- 规格卡缺省把第一个错误记到父上。框架记最后一个。骨架把没成的块全列出来，**照本页**：批量要知道哪几块要处理。
- 框架重启时先收积压，收不齐步骤就起不来，卡上没有这一步。骨架保留「先收积压」，收不齐的走查单，**照本页**。
- 规格卡要求查单请求有总窗口、查不出转人工，取消不掉的份按结果未知查单。本页骨架只在重跑时查一次，没有定时和总窗口。**听规格卡**，这部分由调用方补。
