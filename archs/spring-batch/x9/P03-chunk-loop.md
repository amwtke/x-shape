# 按块读、处理、写的主循环（ChunkOrientedStep）

[← 返回](README.md) · [规格卡](../../../shapes/examples/P03-pipeliner.md) · 实例 [`Z07-01`](cases/Z07-01.md)，部分（固定读、处理、写三个节点，没有连线图和队列）

## 什么时候照它写

一大批记录要分批过一遍：一次读 N 条、逐条处理、整批写出，每批一个事务，读到头结束。
业务例子：渠道对账文件入账，每 500 行一批，金额为零的行不记。
本页只管主循环和事务边界。

- 中途挂了要从停下的地方接着跑：加上[每批存位置](../x15/S53-checkpoint-per-chunk.md)。
- 个别坏条要跳过、超过几条才算失败：看[跳过配额](../x7/S46-skip-quota.md)。
- 工序三道以上、快慢差得多、要排队并行和背压：改用[数据分批流过几道工序](../../pipeliner/x9/P03-batch-graph.md)。

## 框架固定的流程

主循环：还有数据、没被要求停止，就开一个事务做一批。下面是循环体，事务被标记回滚时不保存进度。

<!-- src: spring-batch-core/src/main/java/org/springframework/batch/core/step/item/ChunkOrientedStep.java:442-473 -->
```java
	@Override
	protected void doExecute(StepExecution stepExecution) throws Exception {
		stepExecution.getExecutionContext().put(BATCH_STEP_TYPE, this.getClass().getName());
		while (this.chunkTracker.get().moreItems() && !interrupted(stepExecution)) {
			// process next chunk in its own transaction
			this.transactionTemplate.executeWithoutResult(transactionStatus -> {
				ChunkTransactionEvent chunkTransactionEvent = new ChunkTransactionEvent(stepExecution.getStepName(),
						stepExecution.getId());
				chunkTransactionEvent.begin();
				markUnknownIfOutcomeIsUnknown(stepExecution);
				restoreStateIfNotCommitted(stepExecution, StepExecutionState.of(stepExecution));
				StepContribution contribution = stepExecution.createStepContribution();
				ChunkTracker<I, O> tracker = this.chunkTracker.get();
				boolean scanning = tracker.isScanMode();
				processNextChunk(transactionStatus, contribution, stepExecution);

				// Skip update during rollback to avoid OptimisticLockingFailureException
				if (transactionStatus.isRollbackOnly()) {
					// Explicitly mark as locally rollback-only to prevent
					// UnexpectedRollbackException when the transaction manager
					// (eg JpaTransactionManager) has marked it as globally rollback-only
					// (eg after a JPA flush failure) but not locally rollback-only.
					transactionStatus.setRollbackOnly();
					chunkTransactionEvent.transactionStatus = BatchMetrics.STATUS_ROLLED_BACK;
					chunkTransactionEvent.commit();
					return;
				}

				saveState(stepExecution, tracker, scanning);
				chunkTransactionEvent.transactionStatus = BatchMetrics.STATUS_COMMITTED;
				chunkTransactionEvent.commit();
			});
```

一批之内：读满 `chunkSize` 条（或读到头）→ 逐条处理 → 整块写。写完和监听器回调完再查一次事务是否被标记回滚，是就按失败抛出。

<!-- src: spring-batch-core/src/main/java/org/springframework/batch/core/step/item/ChunkOrientedStep.java:769-783 -->
```java
			if (inputChunk.isEmpty()) {
				return;
			}
			compositeChunkListener.beforeChunk(inputChunk);
			processedChunk = processChunk(inputChunk, readPositions, contribution, scanItems);
			writeChunk(processedChunk, scanItems, contribution, status);
			compositeChunkListener.afterChunk(processedChunk);
			if (status.isRollbackOnly()) {
				throw new SilentlyRolledBackException(
						"A ChunkListener marked the chunk transaction rollback-only after the chunk was written");
			}
			stepExecution.incrementCommitCount();
		}
		catch (Exception e) {
			status.setRollbackOnly();
```

读取器返回 `null` 就是读完。非 `null` 的才进这一批。读到了东西但整批被过滤掉时，写出器照样被调，拿到空块，所以写出器要接得住空块。

<!-- src: spring-batch-core/src/main/java/org/springframework/batch/core/step/item/ChunkOrientedStep.java:854-862 -->
```java
		for (int i = 0; i < chunkSize && tracker.moreItems(); i++) {
			I item = readItem(contribution);
			if (item != null) {
				chunk.add(item);
				readPositions.add(tracker.getReadsSinceCheckpoint());
			}
		}
		return chunk;
	}
```

停止请求只在两批之间查：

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

两处缺省值要留意。事务管理器缺省是一个不带事务的实现：

<!-- src: spring-batch-core/src/main/java/org/springframework/batch/core/step/item/ChunkOrientedStep.java:143-143 -->
```java
	private PlatformTransactionManager transactionManager = new ResourcelessTransactionManager();
```

它这样做，所以业务代码要自己传真正的事务管理器。否则写到一半抛错，前面写进去的不会撤。批大小只查大于 0：

<!-- src: spring-batch-core/src/main/java/org/springframework/batch/core/step/item/ChunkOrientedStep.java:374-374 -->
```java
		Assert.isTrue(this.chunkSize > 0, "Chunk size must be greater than 0");
```

## 实现者写什么

- `ItemReader.read()`：一次一条，读完返回 `null`。
- `ItemProcessor.process()`：返回 `null` 表示过滤掉这一条，可以不写处理器。
- `ItemWriter.write()`：拿到整块，一次写完。
- 用 `ChunkOrientedStepBuilder` 装配，给批大小、读写器、事务管理器。

## 写错了谁来拦

- 编译器只查三个接口的类型。
- 装配时断言读写器非空、批大小大于 0。没传事务管理器不报错。
- 一批抛出不能跳过的异常：回滚这一批，整步失败。前面提交过的批留在库里。
- 读完忘了返回 `null`：步骤停不下来，无人检查。

## 照着写

### 规则

1. 只有 `null` 表示读完，过滤返回 `null` 只丢这一条。检查：第一批全被过滤，后面的批照样处理。
2. 一批一个事务，读、处理、写在里面，事务管理器必须显式传。检查：写到第二条抛错，这一批一条都没落库。
3. 批大小和部件在装配时查，批大小有上限。检查：传 0 启动失败。
4. 读、过滤、写的条数只在提交成功后累加。检查：第二批提交失败，已写条数等于第一批。
5. 写按业务键幂等，键从输入推出来。检查：同一个文件跑两遍，行数和金额不变。
6. 一批失败整步停，不接着读下一批。检查：第二批抛错，第三批的行没有被读。
7. 写的代码不吞异常；提交前事务已被标记只回滚的，按失败处理。检查：内层标记回滚后，步骤抛错而不是报完成。
8. 停止请求只在两批之间看，结果要和「跑完」区分开。检查：中途叫停，结果是 `STOPPED`，当前批完整提交。

### 骨架

示意，已编译（Java 21）。另用内存假库跑过：整批过滤、写到一半抛错、提交失败、内层标记回滚、两批之间叫停、重跑、条数恰好是批大小整数倍、空文件。没有接真实数据库。

<!-- skel -->
```java
import java.util.*;
import java.util.function.BooleanSupplier;
import java.util.function.Supplier;

record Line(String lineNo, String account, long cents) {}
record Posting(String key, String account, long cents) {}

/** 读到头返回 null，之后引擎不再调用。 */
interface Reader<I> extends AutoCloseable { I next() throws Exception; @Override void close(); }
/** 返回 null 表示这一条过滤掉。 */
interface Processor<I, O> { O apply(I item) throws Exception; }
/** 事务里的会话。内层任何一处可以把它标成只能回滚。 */
interface Session { boolean rollbackOnly(); }
interface LedgerSession extends Session {
    /** 按业务键插入，已经有了就什么都不做。 */
    void insertIfAbsent(Posting p) throws Exception;
}
interface TxBody<S> { void run(S session) throws Exception; }
/** body 正常返回就提交（被标只回滚的除外），抛错就回滚。提交失败要抛错。 */
interface Db<S extends Session> { void inTx(TxBody<S> body) throws Exception; }
interface ChunkWriter<O, S> { void write(List<O> chunk, S session) throws Exception; }

enum Outcome { COMPLETED, STOPPED }
record StepResult(Outcome outcome, long read, long filtered, long written, long commits) {}
final class ChunkFailed extends RuntimeException {
    ChunkFailed(String step, long chunkNo, long written, Throwable cause) {
        super(step + " 第 " + chunkNo + " 批失败，之前已提交 " + written + " 条", cause);
    }
}

final class ChunkStep<I, O, S extends Session> {
    static final int MAX_CHUNK = 10_000;
    private final String name;
    private final int chunkSize;
    private final Processor<I, O> processor;
    private final ChunkWriter<O, S> writer;
    private final Db<S> db;

    ChunkStep(String name, int chunkSize, Processor<I, O> processor, ChunkWriter<O, S> writer, Db<S> db) {
        // 规则 3：批大小和部件在装配时查
        if (chunkSize <= 0 || chunkSize > MAX_CHUNK) throw new IllegalArgumentException("批大小 " + chunkSize);
        this.name = Objects.requireNonNull(name);
        this.chunkSize = chunkSize;
        this.processor = Objects.requireNonNull(processor);
        this.writer = Objects.requireNonNull(writer);
        // 规则 2：没有缺省事务，必须传进来
        this.db = Objects.requireNonNull(db, "事务管理器");
    }

    /** 读取器带状态，每次运行新开一个。 */
    StepResult run(Supplier<Reader<I>> open, BooleanSupplier stopRequested) {
        long read = 0, filtered = 0, written = 0, commits = 0, chunkNo = 0;
        try (Reader<I> reader = open.get()) {
            boolean[] more = {true};
            while (more[0]) {
                // 规则 8：只在两批之间看停止请求
                if (stopRequested.getAsBoolean()) return new StepResult(Outcome.STOPPED, read, filtered, written, commits);
                chunkNo++;
                long[] n = new long[3];   // 本批的读、过滤、写
                // 规则 2：读、处理、整批写都在这一个事务里
                db.inTx(session -> {
                    List<O> out = new ArrayList<>();
                    for (int i = 0; i < chunkSize; i++) {
                        I item = reader.next();
                        // 规则 1：只有 null 表示读完
                        if (item == null) { more[0] = false; break; }
                        n[0]++;
                        O result = processor.apply(item);
                        // 规则 1：过滤掉的记数，整批被过滤也继续往下读
                        if (result == null) n[1]++; else out.add(result);
                    }
                    if (!out.isEmpty()) writer.write(Collections.unmodifiableList(out), session);
                    n[2] = out.size();
                    // 规则 7：被悄悄标了只回滚，按失败处理
                    if (session.rollbackOnly()) throw new IllegalStateException("事务被标记为只能回滚");
                });
                // 规则 4：提交返回了才累加
                read += n[0];
                filtered += n[1];
                written += n[2];
                if (n[0] > 0) commits++;
            }
            return new StepResult(Outcome.COMPLETED, read, filtered, written, commits);
        } catch (Exception e) {
            if (e instanceof InterruptedException) Thread.currentThread().interrupt();   // 中断标记补回去
            // 规则 6：一批失败整步停，读取器已经走过这批，不能接着读
            throw new ChunkFailed(name, chunkNo, written, e);
        }
    }
}

/** 调用方：对账文件入账。 */
final class ReconcileImport {
    private final ChunkStep<Line, Posting, LedgerSession> step;

    ReconcileImport(String fileId, Db<LedgerSession> db) {
        this.step = new ChunkStep<>("对账入账", 500,
                // 规则 5：业务键 = 文件号 + 行号，重跑时同一行算出同一个键
                line -> line.cents() == 0 ? null : new Posting(fileId + "#" + line.lineNo(), line.account(), line.cents()),
                (chunk, session) -> {
                    // 规则 5：按键插入，重跑不重复记账；规则 7：这里不吞异常
                    for (Posting p : chunk) session.insertIfAbsent(p);
                },
                db);
    }

    StepResult handle(Supplier<Reader<Line>> file, BooleanSupplier stopRequested) {
        StepResult r = step.run(file, stopRequested);
        // 规则 8：停下来不算完成，调用方不能接着做月结
        if (r.outcome() != Outcome.COMPLETED) System.out.println("未跑完，已提交 " + r.written());
        return r;
    }
}
```

### 边界情况

- 空输入：读一次得到 `null`，写出器不被调用，提交数 0。文件为空是否算异常，业务里自己判断。
- 重复或重入：整步重跑从头读，靠业务键不重复记账。已提交的行重跑时仍计入本次的「写」数。
- 并发：读取器每次运行新开。同一个文件被两处同时跑，骨架不挡，账靠唯一键兜住；要挡就在开跑前按文件号认领一次，见[重跑时跳过做完的步骤](../x15/S53-skip-finished-steps.md)。
- 失败或超时后结果不明：提交结果不明时 `Db` 抛错，整步失败；因为写是幂等的，可以重跑。写出目标不能按键去重时，要先人工核对。
- 数量上限：批大小最多 10000。内存只放一批。
- 长时间运行：处理在事务里，慢的外部调用会拖长事务、占住连接，不要放进处理器。骨架没有超时。

### 和规格卡不一样的地方

- 规格卡是声明出来的节点图，节点间有有界队列。这里只有三个固定环节，靠拉取限量。只有读、处理、写时照本页。
- 规格卡一批失败整批重试，次数用完进死信。本页不重试，直接停步。要重试、要死信就听规格卡。
- 规格卡要求节点不保留跨批状态。这里一致。写按业务键幂等是本页加的规则，听本页。
