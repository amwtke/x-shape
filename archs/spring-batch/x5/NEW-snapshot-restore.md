# 内存状态跟着事务结局退回（StepExecutionState）

[← 返回](README.md) · [构形说明](../../../shapes/X05-steps-and-undo.md) · 实例 [`Z07-04`](cases/Z07-04.md)，部分 · [`Z06-04`](cases/Z06-04.md)，部分

## 什么时候照它写

事务里一边写库，一边在内存里累加。事务回滚只撤得掉库里的，内存还停在加过的值上。做法是动手前拍一份快照，事务没提交成就用快照盖回。
业务例子：批量入账，内存里记着累计笔数、金额和版本号。一批处理到一半回滚，三样都要退回去。
只有局部变量、回滚后整个对象就丢掉的，不用写这套。

和撤销步骤的写法差在这里：

| | 本页 | [S08 可逆步骤](../../spring/x5/S08-lifecycle-rollback-on-failure.md) | [S09 登记归还](../../spring/x5/S09-request-destruction-callback.md) |
|---|---|---|---|
| 记什么 | 动手前整份旧值 | 每做成一步记一个撤销动作 | 每拿一样记一个归还动作 |
| 什么时候用上 | 事务没提交成 | 某一步失败 | 范围结束，成败都做 |
| 能撤什么 | 只有内存里的值 | 自己写得出撤法的动作 | 借来的资源 |

## 框架固定的流程

每批进事务后先拍快照，并挂一个事务结局回调：

<!-- src: spring-batch-core/src/main/java/org/springframework/batch/core/step/item/ChunkOrientedStep.java:550-567 -->
```java
	private void restoreStateIfNotCommitted(StepExecution stepExecution, StepExecutionState stateBeforeTransaction) {
		ChunkTracker<I, O> tracker = this.chunkTracker.get();
		registerSynchronization(new TransactionSynchronization() {
			@Override
			public void afterCompletion(int status) {
				if (status == STATUS_COMMITTED) {
					tracker.filtersCommitted();
					return;
				}
				if (logger.isDebugEnabled()) {
					logger.debug("Chunk transaction not committed, "
							+ "restoring the step execution to its state before the transaction");
				}
				stateBeforeTransaction.restore(stepExecution);
				stepExecution.incrementRollbackCount();
			}
		});
	}
```

快照里放什么是写死的：版本号、写数、过滤数、提交数、回滚数、执行上下文的一份拷贝。读数和跳过数故意不放，注释写明读过就是读过。

<!-- src: spring-batch-core/src/main/java/org/springframework/batch/core/step/item/ChunkOrientedStep.java:1288-1295 -->
```java
	private record StepExecutionState(@Nullable Integer version, long writeCount, long filterCount, long commitCount,
			long rollbackCount, ExecutionContext executionContext) {

		static StepExecutionState of(StepExecution stepExecution) {
			return new StepExecutionState(stepExecution.getVersion(), stepExecution.getWriteCount(),
					stepExecution.getFilterCount(), stepExecution.getCommitCount(), stepExecution.getRollbackCount(),
					new ExecutionContext(stepExecution.getExecutionContext()));
		}
```

盖回时，事务里新增的键删掉，原有的键放回旧值：

<!-- src: spring-batch-core/src/main/java/org/springframework/batch/core/step/item/ChunkOrientedStep.java:1309-1315 -->
```java
			ExecutionContext context = stepExecution.getExecutionContext();
			for (var entry : context.entrySet()) {
				if (!this.executionContext.containsKey(entry.getKey())) {
					context.remove(entry.getKey());
				}
			}
			this.executionContext.entrySet().forEach(entry -> context.put(entry.getKey(), entry.getValue()));
```

拷贝是浅的：上下文里放一个列表，事务中往里追加，快照里是同一个列表，盖不回来。它这样做，所以放进去的值要不可变，改就整个换掉。

盖回是在原对象上逐项改，事务进行中这些字段已经是新值。别的线程要看进度，读库里提交过的值。

`TaskletStep` 的范围窄一些：`tasklet` 正常返回、之后存进度或提交没成，才用旧值盖回版本号、写数、过滤数、提交数和执行上下文。`tasklet` 自己抛错时不盖回，它改过的执行上下文留在内存里，步骤结束时照样存库。所以在 `Tasklet` 里，执行上下文要等本次的活做成了再改。提交结果不明时，另把步骤标成 `UNKNOWN` 并要求停下：

<!-- src: spring-batch-core/src/main/java/org/springframework/batch/core/step/tasklet/TaskletStep.java:374-379 -->
```java
				if (status == TransactionSynchronization.STATUS_UNKNOWN) {
					logger.error("Rolling back with transaction in unknown state");
					rollback(stepExecution);
					stepExecution.upgradeStatus(BatchStatus.UNKNOWN);
					stepExecution.setTerminateOnly();
				}
```

标成 `UNKNOWN` 的步骤和作业不许重启，要人工处理。

## 实现者写什么

什么都不用写，快照没有扩展点。要做的只有两件：需要跟着事务走的状态放进步骤执行上下文（`Tasklet` 里盖回的范围见上一节）；放进去的值不可变。

## 写错了谁来拦

- 放在自己字段里的计数，框架不知道，回滚后不退。无人检查。
- 快照靠事务同步回调；事务管理器配成从不同步时，回调不登记，也就不盖回。
- 给内存状态加了字段、忘了进快照，无人检查。
- 回滚后读取器的位置不退。框架在这种失败后让整步失败（按条跳过的重扫另算）。

## 照着写

### 规则

1. 任何改动之前先拍快照，乐观锁版本号也在里面。检查：让第一次写库就抛错，版本号和之前相等。
2. 要跟着事务走的状态全放进一个不可变值，集合用 `Map.copyOf`。检查：往快照里的集合写入会抛错。
3. 故意不回退的单独放，并写明原因。检查：快照以外的每个可变字段旁边有注释。
4. 盖回挂在事务结局上，只有「已提交」才保留新值。检查：提交这一步抛错，内存回到旧值。
5. 结局不明：内存退回，之后拒绝一切处理，等人核对。检查：再调一次抛错。
6. 一批没提交成就整步失败，不接着读下一批。检查：第二批回滚，数据源没有被取第三批。
7. 发通知、写文件、调外部这类收不回的动作，确认提交后才做。检查：回滚的批没有通知。
8. 同一份状态一次只许一个线程改，别的线程只读已提交的值。检查：事务进行中从外面读到的是上一批的值；回调里重入调用抛错。

### 骨架

示意，已编译（Java 21）。另用内存假事务跑过：中途抛错、提交时抛错、只标记回滚、结果不明、通知抛错、重入、事务进行中另一个线程读。没有接真实的事务管理器。

<!-- skel -->
```java
import java.math.BigDecimal;
import java.util.*;
import java.util.concurrent.atomic.AtomicBoolean;
import java.util.function.Consumer;

record Entry(String key, String account, BigDecimal amount) {}
enum TxOutcome { COMMITTED, ROLLED_BACK, UNKNOWN }

/** 事务里能做的事。 */
interface Tx {
    boolean insertIfAbsent(Entry e);
    /** 版本对不上要抛错。 */
    void saveProgress(Totals t, long expectedVersion);
    void onCompletion(Consumer<TxOutcome> callback);
}
/** 约定：回调对每个事务恰好调一次，提交本身失败也调；没提交成的除“标记回滚”外都抛错。 */
interface TxManager { void execute(Consumer<Tx> body); }
interface Notifier { void posted(Totals t); }

// 规则 2：要跟着事务走的内存状态只有这一个不可变值，加字段自动进快照
record Totals(long count, BigDecimal amount, Map<String, BigDecimal> byAccount, long version) {
    Totals { byAccount = Map.copyOf(byAccount); }
    static final Totals EMPTY = new Totals(0, BigDecimal.ZERO, Map.of(), 0);

    Totals plus(Entry e) {
        Map<String, BigDecimal> m = new HashMap<>(byAccount);
        m.merge(e.account(), e.amount(), BigDecimal::add);
        return new Totals(count + 1, amount.add(e.amount()), m, version);
    }
    Totals nextVersion() { return new Totals(count, amount, byAccount, version + 1); }
}

final class PostingRun {
    private final TxManager tx;
    private final Notifier notifier;
    private Totals totals;               // 工作值，只有正在处理的线程碰
    // 规则 8：别的线程只读这个，提交之后才换
    private volatile Totals committedTotals;
    // 规则 3：这两项故意不回退：读进来过就是读过，回滚本身也要数得到
    private volatile long attempted;
    private volatile long rollbacks;
    private boolean unknown;
    private final AtomicBoolean busy = new AtomicBoolean();

    PostingRun(TxManager tx, Notifier notifier, Totals startFrom) {
        this.tx = Objects.requireNonNull(tx);
        this.notifier = Objects.requireNonNull(notifier);
        this.totals = Objects.requireNonNull(startFrom);
        this.committedTotals = startFrom;
    }

    /** 返回 true 表示已提交；false 或抛错都表示这批没进账。 */
    boolean post(List<Entry> chunk) {
        // 规则 8：同一份状态一次只许一个线程改
        if (!busy.compareAndSet(false, true)) throw new IllegalStateException("上一批还没结束");
        try {
            // 规则 5：结果不明之后不再干活
            if (unknown) throw new IllegalStateException("上次提交结果不明，人工核对后重建本对象");
            boolean[] committed = {false};
            tx.execute(t -> {
                // 规则 1：任何改动之前先拍，版本号也在里面
                Totals before = totals;
                // 规则 4：看事务结局，不靠 catch；提交时才失败也走得到
                t.onCompletion(outcome -> {
                    if (outcome == TxOutcome.COMMITTED) { committedTotals = totals; committed[0] = true; return; }
                    totals = before;
                    rollbacks++;
                    // 规则 5：结果不明，内存退回，整个运行停下
                    if (outcome == TxOutcome.UNKNOWN) unknown = true;
                });
                for (Entry e : chunk) {
                    attempted++;
                    if (t.insertIfAbsent(e)) totals = totals.plus(e);
                }
                long expected = totals.version();
                totals = totals.nextVersion();
                t.saveProgress(totals, expected);
            });
            // 规则 7：收不回的动作只在确认提交后做
            if (committed[0]) {
                try { notifier.posted(committedTotals); }
                catch (RuntimeException e) { System.err.println("通知失败，账已入：" + e); }
            }
            return committed[0];
        } finally {
            busy.set(false);
        }
    }

    Totals totals() { return committedTotals; }
    long attempted() { return attempted; }
    long rollbacks() { return rollbacks; }
}

interface ChunkSource { List<Entry> nextChunk(); }

/** 调用方：批量入账这一步。 */
final class PostingStep {
    static Totals run(ChunkSource source, PostingRun run) {
        for (List<Entry> chunk = source.nextChunk(); !chunk.isEmpty(); chunk = source.nextChunk()) {
            // 规则 6：没提交成就整步失败，数据源已经往前走了，不能接着读下一批
            if (!run.post(chunk)) throw new IllegalStateException("本批被回滚，停在这里");
        }
        return run.totals();
    }
}
```

### 边界情况

- 空输入：空批调用方不会传进来。直接传空列表只把版本加一。
- 重复：同一笔按业务键插不进去，不计入累计。整步重跑时，`startFrom` 要从库里读上次提交的值，不能从零开始。
- 并发：一个实例同时只许一批。事务进行中 `totals()` 给的还是上次提交的值，不会读到后来被撤掉的数。多个进程靠版本号挡，版本对不上时这批回滚。
- 失败或超时后结果不明：见规则 5。库里可能已经进账，核对完用库里的值重建对象。
- 数量上限：`byAccount` 每次复制，账户很多时开销大。那时只存本批增量，提交后并进总数。
- 长时间运行：快照只留一份引用，事务结束就丢。进程中途退出时内存全没，靠库里的进度重建。

### 和规格卡不一样的地方

这是规格卡以外的写法，对照构形页和最接近的卡：

- 构形页的撤销是每步配一个撤销动作、反序执行。这里不记动作，整份盖回。只撤内存值时听本页；要撤库外的动作时听 S08。
- 构形页没讲结局不明。这里照本页：盖回内存，同时停下。
- 框架用可变对象加逐项拷贝。业务代码听本页规则 2：用一个不可变值，加字段不会漏。
