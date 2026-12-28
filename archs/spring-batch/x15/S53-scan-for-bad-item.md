# 整批写失败就回滚，逐条重做找坏件（ChunkOrientedStep）

[← 返回](README.md) · [规格卡](../../../shapes/S53-progress-cursor-resume.md) · 实例 [`Z07-08`](cases/Z07-08.md)，部分 · [直接看「照着写」](#照着写)

属于 [S53 进度位点续做](../../../shapes/S53-progress-cursor-resume.md) 里「一批里有一条坏了怎么切」的第一种切法，逐条重做找坏条：整块一起写失败时不知道是哪一条，回滚后一条一个事务重做，好的照常进，坏的记下跳过。本页管整块失败后怎么拆、扫描到一半停了怎么接；累计坏几条该停、坏的那条记到哪，见 [坏件容忍额度](../x7/S46-skip-quota.md)；偶尔的死锁、超时见 [逐项重试](../x7/S44-retry-then-skip.md)。

## 什么时候照它写

为了快，按块写库；偶尔有一条违反约束，整块提交失败。业务例子：100 笔入账一起提交失败，回滚后一笔一笔重做，99 笔照常提交，1 笔记下。
什么时候别用：整个任务必须同生共死；写操作里有撤不回的外部动作（发短信、调付款接口）；下游能直接告诉你哪几条失败（按它的回答处置就行）。

## 框架固定的流程

开了 `faultTolerant()`，整块写失败（重试用完之后）且异常类型能跳，就把这一块排进扫描队列，然后把异常抛出去回滚整个块事务。

<!-- src: spring-batch-core/src/main/java/org/springframework/batch/core/step/item/ChunkOrientedStep.java:1100-1119 -->
```java
else if (this.faultTolerant && exception instanceof RetryException retryException
		&& this.skipPolicy.shouldSkip(retryException.getCause(), -1)) {
	// the write failed (after exhausting the retry policy, which may allow
	// no retry at all) with an exception the skip policy accepts: queue the
	// chunk for scanning so that the offending item can be identified and
	// skipped. This is an expected part of the skip algorithm and not a step
	// failure, so it is only reported at debug level, and with the exception
	// raised by the writer rather than the RetryException wrapping it.
	if (logger.isDebugEnabled()) {
		logger.debug("Chunk write failed with a skippable exception, entering scan mode "
				+ "for next transaction", retryException.getCause());
	}
	// Without synchronization the filter contribution is already retained on
	// rollback.
	long pendingFilterCount = TransactionSynchronizationManager.isSynchronizationActive()
			? contribution.getFilterCount() : 0;
	this.chunkTracker.get().enterScanMode(scanItems, pendingFilterCount);
}
else {
	logger.error("Chunk write failed with an exception that cannot be skipped");
```

之后每个事务只做一条。缺省先重新调处理器，再写单条；`processorNonTransactional()` 改成复用上次的处理结果。

<!-- src: spring-batch-core/src/main/java/org/springframework/batch/core/step/item/ChunkOrientedStep.java:1173-1180 -->
```java
private Chunk<O> scan(ScanItem<I, O> scanItem, StepContribution contribution, TransactionStatus status)
		throws Exception {
	O item = this.processorTransactional ? processItem(scanItem.input(), contribution) : scanItem.output();
	if (item == null) {
		// the item was filtered out or skipped while being re-processed: there is
		// nothing left to write
		return new Chunk<>();
	}
```

单条写失败：能跳就通知监听器、计数、回滚这一条；不能跳就让步骤失败。

<!-- src: spring-batch-core/src/main/java/org/springframework/batch/core/step/item/ChunkOrientedStep.java:1209-1223 -->
```java
if (this.skipPolicy.shouldSkip(exception, contribution.getStepSkipCount())) {
	this.compositeSkipListener.onSkipInWrite(item, exception);
	contribution.incrementWriteSkipCount();
	contribution.getStepExecution().incrementRollbackCount();
	status.setRollbackOnly();
	this.chunkTracker.get().scannedItemSkipped();
	notifyChunkError(exception, singleItemChunk);
	return singleItemChunk;
}
else {
	logger.error("Failed to write item: " + item, exception);
	this.compositeItemWriteListener.onWriteError(exception, singleItemChunk);
	notifyChunkError(exception, singleItemChunk);
	throw new NonSkippableWriteException("Skip policy rejected skipping item", exception);
}
```

被跳的那条事务回滚了，计数和位置另开一个事务落库：

<!-- src: spring-batch-core/src/main/java/org/springframework/batch/core/step/item/ChunkOrientedStep.java:479-488 -->
```java
if (tracker.consumeScannedItemSkip()) {
	this.transactionTemplate.executeWithoutResult(transactionStatus -> {
		markUnknownIfOutcomeIsUnknown(stepExecution);
		restoreStateIfNotCommitted(stepExecution, StepExecutionState.of(stepExecution));
		if (!tracker.isScanMode()) {
			stepExecution.incrementCommitCount();
		}
		saveState(stepExecution, tracker, true);
	});
}
```

扫描中途提交时不挪读取位置，只记「这一块里已经处理了几次读」。重启后读到那个位置再接着做。

## 实现者写什么

没有专门的扫描开关。要给的是：`faultTolerant()`、能跳的异常和额度（见 [坏件容忍额度](../x7/S46-skip-quota.md)）、能接受单条块的写出器、能重复调用的处理器。

## 写错了谁来拦

逐条重做时遇到不能跳的异常抛 `NonSkippableWriteException`，步骤失败；整块写时就不能跳的，不进扫描，步骤直接失败。下面这些只是约定：

- 扫描时处理器会对同一条再调一次，写出器会对同一块数据再写一次。库里的回滚了，发出去的消息撤不回。
- 扫描阶段的写直接调写出器，不走重试。扫描时遇到暂时性故障：类型不能跳就步骤失败，能跳就按坏件跳过。所以能跳名单只放数据类异常。
- 中途失败时，这一块里已扫过的条目已经提交，块不再是「全有或全无」。

## 照着写

### 和坏件容忍额度合着用

需求是「按块写、个别行坏了跳过、超过几条整步停」时，两页一起看。下文的「任务」指整个文件，「块」指一次提交的那些行；批次号（`batch`）是整个任务的编号。

- **以本页骨架为底。** 它收原始行，解析坏和写入坏都在里面处理。
- 从 [坏件容忍额度](../x7/S46-skip-quota.md) 取规则 1 到 7、9 到 13：错怎么分、额度怎么数、记录写什么。
- 名字两页一套：`BadData`、`QuotaExceeded`、`SkipStore.existing/save`、`SkipRecord`、`Entry`、`Ledger`，批次号是 `部件名-账期@内容指纹`。只有 `Ledger.post` 不同：本页一次收一块，去重键照样是 `"recon:" + serial`。
- 坏件记录要不要独立提交：额度页规则 3 说的「业务事务」指失败的那笔写入事务，它回滚了记录也要在。合用时记录和推位置在同一个事务里（本页规则 4）。
- 额度页规则 11 的告警，出口是骨架里的 `alarm`。发法不同：本页每记一行发一次，停下再发一次；额度页跑完汇总发一次。额度大时改成汇总，免得刷屏。
- 认不出的错两页一个说法：按暂时的处理，试够总次数再记下、占额度。停的类一出现就停。
- 说法不一样时：提交结果不明听本页规则 11（钉住，不重试）。位置和数据在同一个事务里，不知道提交没有就不能接着推位置。

### 规则

1. 停的类直接失败，整块已回滚，不拆、不记、不占额度。停的类指配置错、没权限、程序错、下游整个不可用，还有提交结果不明和停机中断。数据问题和认不出的错才拆成逐条。检查：抛连接异常（`UncheckedIOException`），没有逐条写，记录 0 条。
2. 逐条重做一笔一个事务；业务数据和「做到第几条」在同一事务里提交。检查：第 3 笔提交后停机，重启从第 4 笔起。
3. 被重做的处理和写必须能重复：按件自带的业务主键幂等（不用批次号加序号，换了内容的批次挡不住），事务里不发消息、不调外部接口。检查：同一个任务跑两次，账只记一遍。
4. 坏的那笔：先回滚它的事务，另开一个事务记坏件并推进位置。检查：坏件记录和位置要么都在要么都不在（超额那笔只记不推，见规则 5）。
5. 坏件按整个任务从记录里数，跨重启算数，记和数在同一事务、先锁任务那一行；超过 `min(额度, 文件总行数 − 1)` 就停，位置停在超额那笔之前。额度缺省 0。取小是因为一行都没做成的任务不能报成功：额度 50、30 行全坏时在第 30 行停。只有整个文件全坏才会比「超过 50 条才停」早停，别的情况完全一样。数法照 [坏件容忍额度](../x7/S46-skip-quota.md)。检查：原样重启，在同一笔再次停下；额度 50、30 行全坏，整步失败。
6. 逐条重做时分三种，和额度页规则 1 同一套。数据问题不重试，直接记。停的类立即失败，已提交的保留，位置停在它前面。认不出的按暂时的处理：这一笔试够总次数，再记下、占额度。检查：认不出的错，这一笔在逐条阶段正好试够次数；逐条时抛停的类，重启后从它开始。
7. 整个任务要求同生共死时不用本页（骨架里由调用方显式声明可拆）。
8. 用本框架时：能跳的异常只放数据类；处理器和写出器按「同一条可能被调两次」写；读取器保存位置（`ItemStream`），停机后才能接着扫。框架扫描阶段的写不走重试，做不到规则 6 的「试够次数」，认不出的错会让步骤直接失败。要照规则 6 就照本页骨架自己写循环。（不在骨架里）
9. 任务键带内容指纹和部件名；内容换了就是新任务，从头做。检查：改一笔金额，批次号变了。
10. 启动依次占任务、查状态、读位置、校验位置；别人占着的、结果不明的、位置超出数据末尾的都拒绝。检查：两个执行者同时启动，只有一个在做。
11. 提交结果不明就钉住任务，不自动续做，查清或转人工。检查：让提交抛结果不明，再启动被拒。
12. 重启时碰到已有坏件记录的那笔，不重做写：先过额度，过了只推进位置；要补做走重投。同一编号内容不一样就报错。检查：超额后外部原因修好了、原样重启，仍停在那笔。
13. `块大小 × 单件最长耗时 + 提交耗时 < 事务时限`，启动时算。检查：每块 1000 笔、单件 400 毫秒、时限 300 秒，启动失败。
14. 文件里同一个流水号出现两次，第二次起按坏件记，除非业务说重复行是正常的。开跑前把整份扫一遍认出来，不能靠写库时的唯一约束：内容一样的会当成重做放过。检查：两行完全相同，入账一次，记录 1 条。
15. 解析坏和写入坏按行号从小到大记和数：碰到解析不过或记过的行，先把它前面的好行提交掉，再处理它。检查：额度 1，第 3 行写不进、第 5 行解析不过，停在第 5 行，第 4 行已入账。

### 骨架

示意，已编译；另写 `main` 用带回滚的内存实现跑过：整个任务成功、解析坏和写入坏混合、坏件恰好等于额度、超额后原样重启、提高额度后续做、整个文件全坏、两行相同、认不出的错试几次后成功和试完记下、停的类、提交结果不明后再启动、扫描中停下后重启、两个执行者同时启动、改内容换批次号、记录写不进去、中断、算不拢的配置、记坏件和停下时的告警（Java 21）。没有接真的数据库。

各段能不能省（只导主数据、不涉及钱，能省的也只有表里这几样）：

| 段（类名） | 管哪几条规则 | 能不能省 |
|---|---|---|
| `BadData`、`QuotaExceeded`、`CommitUnknown`、`Entry`、`SkipRecord`、`State` | 5、11 | 不能。`Entry` 换成自己的记录类型 |
| `Tx`、`Ledger`、`Progress`、`SkipStore` | 2 到 5、10、11 | 不能，接到自己的库 |
| `BatchSpec` | 1、7、13 | 不能。次数、时限、停的名单按自己的填 |
| `BatchPoster` 的 `post`、`write`、`one`、`settle`、`check` | 1 到 6、10 到 12、15 | 不能 |
| `BatchPoster.repeatedLines` | 14 | 业务说重复行是正常的才省 |
| `BatchPoster.parse` | 15 | 换成自己的解析，解析不过照样抛 `BadData` |
| `SettlementJob` | 9 | 已有装配处时省。照样要做：任务号带内容指纹、任务停下时告警 |

<!-- skel -->
```java
import java.nio.charset.StandardCharsets;
import java.security.*;
import java.time.*;
import java.util.*;
import java.util.function.Consumer;

/** 这一条数据本身有问题。message 只放固定话，不带账号、原文。 */
class BadData extends RuntimeException { BadData(String message) { super(message); } }
class QuotaExceeded extends RuntimeException {
    QuotaExceeded(String batch, int bad, int limit, Throwable last) { super("任务 " + batch + " 坏行 " + bad + " 条，超过额度 " + limit, last); }
}
class CommitUnknown extends RuntimeException { CommitUnknown(Throwable cause) { super("提交结果不明", cause); } }

record Entry(String serial, String account, long cents) {}
enum State { PENDING, REPLAYING, REPLAYED, DISCARDED }
record SkipRecord(String batch, int line, String raw, String errorType, String reason, int attempts, Instant at, State state, long version) {}

/** work 正常返回就提交，抛异常就回滚并原样抛出；提交结果不明抛 CommitUnknown。 */
interface Tx { void run(Runnable work); }
/** 规则 3：按 "recon:"+serial 去重，同号同内容不多记；同号不同内容抛 BadData。加入当前事务。 */
interface Ledger { void post(List<Entry> rows); }
interface Progress {
    int claim(String batch);                   // 规则 10：占任务、查状态、读位置；占着或结果不明抛异常
    void advance(String batch, int done);      // 加入当前事务；只许增大。影响行数不对等任何失败都抛停的类
    void pin(String batch);                    // 单独提交
    void release(String batch);
}
/** (batch,line) 唯一。外面有记账事务就加入，没有就自己开、自己提交。条数指本任务里状态不是 REPLAYED 的。 */
interface SkipStore {
    OptionalInt existing(String batch, int line, String raw); // 没记录返回空；原文不同抛异常；否则返回条数
    int save(SkipRecord record);                              // 先锁任务那一行（一定存在的行）；有了就不新增不改；返回条数
}

record BatchSpec(int chunkSize, int limit, int attempts, Duration delay, Set<Class<? extends Throwable>> stop,
        Duration itemWorst, Duration commit, Duration txTimeout, boolean splittable) {
    BatchSpec {
        if (chunkSize < 1 || limit < 0 || attempts < 1 || delay.isNegative() || stop.isEmpty()) throw new IllegalArgumentException("配置不合法");
        if (!splittable) throw new IllegalArgumentException("要同生共死的任务不能用逐条重做"); // 规则 7
        if (itemWorst.multipliedBy(chunkSize).plus(commit).compareTo(txTimeout) >= 0) throw new IllegalArgumentException("一块做不完"); // 规则 13
    }
    boolean mustStop(Throwable error) {        // 规则 1：整条 cause 链查
        if (Thread.currentThread().isInterrupted()) return true;
        for (Throwable t = error; t != null; t = t.getCause()) {
            if (t instanceof CommitUnknown) return true;
            for (Class<?> c : stop) if (c.isInstance(t)) return true;
        }
        return false;
    }
}

/** alarm 是告警出口：自己接住异常，不长时间阻塞。 */
record BatchPoster(Tx tx, Ledger ledger, Progress progress, SkipStore store, BatchSpec spec, Consumer<String> alarm) {
    /** lines 对同一个批次号必须固定，位置就是做完了几行。 */
    void post(String batch, List<String> lines) {
        int from = progress.claim(batch);                        // 规则 2、10
        boolean unknown = false;
        Throwable failure = null;
        try {
            if (from > lines.size()) throw new IllegalStateException("位置超出数据末尾"); // 规则 10
            Set<Integer> repeated = repeatedLines(lines);
            while (from < lines.size()) {
                int line = from + 1;
                OptionalInt seen = store.existing(batch, line, lines.get(from));
                if (seen.isPresent()) {                          // 规则 12：记过的不再写
                    check(batch, lines.size(), seen.getAsInt(), null);
                    tx.run(() -> progress.advance(batch, line));
                    from = line;
                    continue;
                }
                List<Entry> chunk = new ArrayList<>();
                BadData unreadable = null;
                for (int i = from; i < lines.size() && chunk.size() < spec.chunkSize(); i++) {
                    try {
                        if (i > from && store.existing(batch, i + 1, lines.get(i)).isPresent()) break;
                        if (repeated.contains(i + 1)) throw new BadData("流水号在文件里重复"); // 规则 14
                        chunk.add(parse(lines.get(i)));
                    } catch (BadData e) {                        // 规则 15：前面的好行先提交，下一轮再记它
                        if (i == from) unreadable = e;
                        break;
                    }
                }
                if (unreadable != null) settle(batch, lines, line, unreadable, 1);
                else write(batch, lines, chunk, from);
                from += Math.max(1, chunk.size());
            }
        } catch (CommitUnknown e) {
            unknown = true;                                      // 规则 11：钉住，不释放
            try { progress.pin(batch); } catch (RuntimeException p) { e.addSuppressed(p); }
            throw e;
        } catch (RuntimeException | Error e) {
            failure = e;
            throw e;
        } finally {
            if (!unknown) release(batch, failure);
        }
    }

    private void release(String batch, Throwable failure) {      // 放占用失败不盖掉原来的异常
        try { progress.release(batch); }
        catch (RuntimeException r) {
            if (failure == null) throw r;
            failure.addSuppressed(r);
        }
    }

    private void write(String batch, List<String> lines, List<Entry> chunk, int from) {
        try {
            tx.run(() -> { ledger.post(chunk); progress.advance(batch, from + chunk.size()); }); // 规则 2
        } catch (RuntimeException e) {
            if (spec.mustStop(e)) throw e;                       // 规则 1
            for (int i = 0; i < chunk.size(); i++) one(batch, lines, chunk.get(i), from + i + 1);
        }
    }

    private void one(String batch, List<String> lines, Entry entry, int line) {
        for (int n = 1; ; n++) {
            try {
                tx.run(() -> { ledger.post(List.of(entry)); progress.advance(batch, line); }); // 规则 2：一笔一个事务
                return;
            } catch (RuntimeException e) {
                if (spec.mustStop(e)) throw e;                   // 规则 6：停的类
                if (e instanceof BadData || n >= spec.attempts()) { settle(batch, lines, line, e, n); return; } // 规则 4、6
                try { Thread.sleep(spec.delay()); }
                catch (InterruptedException i) { Thread.currentThread().interrupt(); throw e; }
            }
        }
    }

    private void settle(String batch, List<String> lines, int line, RuntimeException cause, int attempts) {
        String reason = cause instanceof BadData ? cause.getMessage() : "重试用完";
        SkipRecord record = new SkipRecord(batch, line, lines.get(line - 1), cause.getClass().getSimpleName(),
                reason, attempts, Instant.now(), State.PENDING, 0);
        int[] count = new int[1];
        tx.run(() -> {                                           // 规则 4、5：记、数、推位置一起提交
            count[0] = store.save(record);
            if (count[0] <= limit(lines.size())) progress.advance(batch, line); // 超额不推进
        });
        alarm.accept(batch + " 第 " + line + " 行记为坏件");     // 坏件容忍额度页要求的告警
        check(batch, lines.size(), count[0], cause);
    }

    private int limit(int total) { return Math.min(spec.limit(), total - 1); } // 规则 5

    private void check(String batch, int total, int bad, Throwable last) {
        if (bad > limit(total)) throw new QuotaExceeded(batch, bad, limit(total), last);
    }

    private static Set<Integer> repeatedLines(List<String> lines) { // 规则 14
        Set<String> serials = new HashSet<>();
        Set<Integer> repeated = new HashSet<>();
        for (int i = 0; i < lines.size(); i++) {
            try { if (!serials.add(parse(lines.get(i)).serial())) repeated.add(i + 1); }
            catch (BadData e) { /* 轮到这一行时再记 */ }
        }
        return repeated;
    }

    private static Entry parse(String raw) {
        String[] f = raw.split(",", -1);
        if (f.length != 3 || f[0].isBlank() || f[1].isBlank()) throw new BadData("字段数、流水号或账户不对");
        try { return new Entry(f[0].trim(), f[1].trim(), Long.parseLong(f[2].trim())); }
        catch (NumberFormatException e) { throw new BadData("金额不是整数"); }
    }
}

/** 装配与调用方。 */
final class SettlementJob {
    static String batchId(String fileDate, List<String> lines) { // 规则 9：部件名、账期、内容指纹
        try {
            byte[] hash = MessageDigest.getInstance("SHA-256").digest(String.join("\n", lines).getBytes(StandardCharsets.UTF_8));
            return "recon-" + fileDate + "@" + HexFormat.of().formatHex(hash);
        } catch (NoSuchAlgorithmException e) { throw new IllegalStateException(e); }
    }

    static void run(Tx tx, Ledger ledger, Progress progress, SkipStore store, Consumer<String> alarm, String fileDate, List<String> lines) {
        BatchSpec spec = new BatchSpec(100, 5, 4, Duration.ofSeconds(1), Set.of(java.io.UncheckedIOException.class,
                SecurityException.class, IllegalStateException.class, NullPointerException.class),
                Duration.ofMillis(400), Duration.ofSeconds(5), Duration.ofSeconds(120), true);
        String batch = batchId(fileDate, lines);
        try { new BatchPoster(tx, ledger, progress, store, spec, alarm).post(batch, lines); }
        catch (RuntimeException e) {
            alarm.accept(batch + " 整个任务停下：" + e.getClass().getSimpleName());
            throw e;
        }
    }
}
```

### 边界情况

- 空输入或 null：空列表只占一下任务就放开；null 直接抛空指针。
- 解析不过的行：轮到它时单独记，`attempts` 记 1。解析是自己写的纯计算，抛出 `BadData` 以外的异常算程序错，整步停。
- 重复或重入：已做完的任务再跑，位置等于总数，直接结束。自己重做不会造成重复行：位置和数据一起提交。改好的文件是新批次号，从头走，已入账的好行靠流水号放过。文件本身重复的行见规则 14。第二次出现的那行哪怕金额不同也按重复记。
- 导主数据：库里早就有一条一模一样的（以前别的任务导的），本页按「同号同内容不多记」算成功、不记坏件。需求方可能认为这违反唯一约束、该记坏件，要先问清。
- 并发：一个任务同时只有一个执行者，靠 `claim` 挡。进程被杀后任务还占着，确认原进程死了才能放开。
- 失败或超时后结果不明：提交结果不明就钉住。钉的那次写也失败时不释放占用，下次启动照样被拒。进度写失败要抛停的类：当认不出的错抛，好行会被记成坏件。
- 下游整个不可用：适配层要把它转成停的名单里的异常。转漏了会当认不出的错，好行试完也被记下，最多记到超额为止。
- 停机后从第几条接着扫：从 `done` 之后那条。重启后剩下的条目重新组块，先整块写，再失败才拆。框架怎么按读取次数定位见上文；每块提交读取位置的写法见 [按块存检查点](S53-checkpoint-per-chunk.md)。
- 和读、处理阶段的跳过合用时：坏件表就是那张跳过记录表，额度只在这一张表上数。记的先后照规则 15。
- 数量或时间上限：坏件有额度。最坏一块要开 `chunkSize × 总次数` 个事务，每块都有坏件时速度退到逐条。文件整份进内存，行数和单行长度没限（骨架没有处理）。
- 长时间运行：每块处理完即提交，不长持事务。
- 告警：记录提交后、告警发出前进程死掉，这一条的告警续跑时不补发。坏件表要另有人看。

### 和规格卡不一样的地方

- 卡里逐条重做这种切法要求扫描中读取位置不动、另按件的键记哪些已有定论（不记条数）。本页的位置直接是「做完几行」，一笔一推；前提是输入内容固定（批次号带指纹），行号就是这一行的键。用框架读取器按块读的听框架那套。
- 位置更新只要求增大（卡硬规则 12 要核对旧值等于本批起点、代次没变），没有带版本或代次，占用也没有租约，靠人确认后放开。多台机器会接手时听卡，照 [S37](../../../shapes/S37-heartbeat-lease.md)。
- 没有单独写终态，位置等于总数就算做完；只适合一次给全的列表。边读边来的源听卡。
- 结果不明只做了钉住，查证和转人工的入口没有写，听卡。卡上同一事务绑法三个前提都成立的可以换代后读回位置自己续（R13、硬规则 16）；本页一律钉住（规则 11），比卡严。
- 整块写的那一次不算进单笔的次数，认不出的错一笔最多被写「总次数 + 1」回。靠业务键幂等。
- 下游整个不可用时，[S46 规格卡](../../../shapes/S46-dead-letter.md) 要求暂停等恢复；本页是批任务，让整步失败、下次再跑，同样不占额度。需要在步骤里等的听卡。
- 坏件记录带次数和状态字段，次数只在内存里数；重投、放弃都没做；告警只留了出口。其余听 S46 规格卡，写法见 [S46 死信](../../spring-cloud/x7/S46-dead-letter.md)。
- S46 卡对同一批里业务号相同的，要求业务号连同出处和业务写同一事务记下、撞上别的出处才算重复。本页开跑前整份扫一遍按行号认（规则 14），不另记账，前提是这一批的内容固定、一次给全；分几次给的听卡。
- 框架在扫描中途提交时不挪读取位置；提交结果不明时标 `UNKNOWN`。框架的额度按一次步骤执行算、重跑清零，需求说按整个任务算时听卡。
