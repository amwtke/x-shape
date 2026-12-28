# 每批连读写位置一起提交（ItemStream）

[← 返回](README.md) · [构形说明](../../../shapes/X15-recovery-and-reconcile.md) · [规格卡](../../../shapes/S53-progress-cursor-resume.md) · 实例 [`Z07-02`](cases/Z07-02.md) 部分、[`Z07-03`](cases/Z07-03.md) 部分、[`Z09-03`](cases/Z09-03.md) 部分、[`Z11-11`](cases/Z11-11.md) 部分、[`Z14-03`](cases/Z14-03.md) 部分

## 什么时候照它写

一大批同类记录要分批做完，中途停了要从上次提交处接着做，做过的不重做。

业务例子：银行对账文件 50 万行，逐批入账。跑到第 31 万行机器重启，再跑时从第 31 万行附近接着做，前面的不能再入一次账。

什么时候别用：数据源能按排序键或偏移直接定位，看[按排序键续页](S53-resume-by-sort-key.md)。要续写输出文件，看[截掉多写的再续写](S53-truncate-output-on-restart.md)。要跳过整个做完的步骤或分片，看[按名字记结局](S53-skip-finished-steps.md)。

## 框架固定的流程

打开步骤时，先把上次存的位置交给每个登记过的 `ItemStream`。之后一批一个事务：读、处理、写，再让各个流把新位置放进上下文，连步骤计数一起存。

<!-- src: spring-batch-core/src/main/java/org/springframework/batch/core/step/item/ChunkOrientedStep.java:447-473 -->
```java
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

存位置在事务里、业务写之后：

<!-- src: spring-batch-core/src/main/java/org/springframework/batch/core/step/item/ChunkOrientedStep.java:507-516 -->
```java
		if (scanning && tracker.isScanMode()) {
			updateStreamsWhileScanning(executionContext, tracker);
		}
		else {
			this.compositeItemStream.update(executionContext);
			executionContext.remove(CHUNK_SCAN_OFFSET);
			tracker.readerCheckpointSaved();
		}
		getJobRepository().updateExecutionContext(stepExecution);
		getJobRepository().update(stepExecution);
```

要留意，「一起提交」只在事务管理器管得到业务库时成立。步骤缺省用的管理器不带事务：

<!-- src: spring-batch-core/src/main/java/org/springframework/batch/core/step/builder/ChunkOrientedStepBuilder.java:82-82 -->
```java
	private PlatformTransactionManager transactionManager = new ResourcelessTransactionManager();
```

元数据仓库缺省也是内存里的（`ResourcelessJobRepository`），进程一停进度就没了。

读器怎么回到原处，看它存什么。最普通的是只存「读了几条」，重开时跳过这么多条：

<!-- src: spring-batch-infrastructure/src/main/java/org/springframework/batch/infrastructure/item/support/AbstractItemCountingItemStreamItemReader.java:153-170 -->
```java
		int itemCount = 0;
		if (executionContext.containsKey(getExecutionContextKey(READ_COUNT))) {
			itemCount = executionContext.getInt(getExecutionContextKey(READ_COUNT));
		}
		else if (currentItemCount > 0) {
			itemCount = currentItemCount;
		}

		if (itemCount > 0 && itemCount < maxItemCount) {
			try {
				jumpToItem(itemCount);
			}
			catch (Exception e) {
				throw new ItemStreamException("Could not move to stored position on restart", e);
			}
		}

		currentItemCount = itemCount;
```

`jumpToItem` 缺省是一条条重读丢掉。所以两次运行读出的顺序和条数必须一样。文件换了、表里增删了行，它会跳到错的地方，不报错。多个文件串起来读时再多存一层「第几个文件」，文件清单变了同样没人查。

开了跳过、写这一批时抛了可跳过的异常，这一批会回滚后逐条重做。重做中途提交的事务，读器位置不能前移（读器早读完整批了），只另记「这批里有定论几条」，重启后先空读这么多条丢掉：

<!-- src: spring-batch-core/src/main/java/org/springframework/batch/core/step/item/ChunkOrientedStep.java:592-602 -->
```java
	private void updateStreamsWhileScanning(ExecutionContext executionContext, ChunkTracker<I, O> tracker) {
		ExecutionContext readerState = new ExecutionContext();
		this.readerItemStream.update(readerState);
		this.nonReaderItemStream.update(executionContext);
		if (readerState.isEmpty()) {
			executionContext.remove(CHUNK_SCAN_OFFSET);
		}
		else {
			executionContext.putInt(CHUNK_SCAN_OFFSET, tracker.getLastScannedReadPosition());
		}
	}
```

提交结果不明时（事务回调拿到 `STATUS_UNKNOWN`），步骤记成 `UNKNOWN` 并停下，之后拒绝续做。

接口 `ItemStream` 的 `open`、`update`、`close` 缺省都是空方法。自己写的读器漏了 `update`，编译通过，重跑时从头做。分块远程处理的管理端用同一办法存「发出几块、收到几块」，重启先把回音收齐。

## 实现者写什么

- 读器：实现 `ItemStream`（或用现成的 `FlatFileItemReader` 等），给它一个固定名字。上下文里的键是「名字.后缀」。
- 装配：读器、处理器、写器直接交给步骤的会自动登记。包在自己的类里的，用 `.stream(...)` 登记。
- 元数据仓库：`@EnableBatchProcessing` 加 `@EnableJdbcJobRepository`，步骤上写 `.transactionManager(同一个)`。

## 写错了谁来拦

- 没登记的流：框架不替它 `open`，位置也不存，步骤本身不查（文件写端一写就抛 `WriterNotOpenException`）。
- 两个流重名：只打一行告警，一个盖掉另一个。
- 事务管理器没配：不报错，位置和业务各写各的。
- 输入变了：没有任何检查。
- 进度行带版本号，两个执行者写同一步时后写的抛 `OptimisticLockingFailureException`。
- `UNKNOWN`：再提交抛 `JobRestartException`。

## 照着写

### 规则

1. 元数据仓库落库，和业务表同库，同一个事务管理器同时给仓库和步骤，不靠缺省。检查：配置里两处都显式写了；从空库开始，在第二批写完后强杀，账目里的流水号正好是文件前 N 行去重后的那些（N 是存下的位置）。
2. 每个记位置的读写器都要让步骤认得到，名字固定且各不相同。检查：跑一批后查步骤上下文，每个部件都有自己的键。
3. 按条数定位时，输入两次运行必须一模一样：文件名加内容指纹做识别参数，换内容就是新任务。会增删改的表不用条数定位。检查：改一行内容再提交，不沿用旧位置。
4. 事务管不到的动作（发短信、调接口）带幂等键，键优先用记录自带的业务主键（流水号），不用随机数；业务表也按它建唯一键。整批写时，在同一事务里批量插入、只忽略流水号撞键，再按流水号读回，逐行比金额，不同就抛错（本批内两行同号也查得出）。检查：让一批在发完后回滚，对方只收到一次；改了文件重跑，入过账的流水号不再入账。
5. 提交结果不明就停，不许拿内存里的位置往下走。续之前先查清，分两种。框架一律按第二种处理。检查：模拟「提交了但没收到结果」和「没提交上」两种，接手后账目都和一次跑完相同；钉成 `UNKNOWN` 的再提交被拒。
   - 代码可以自己续：位置和账目在同一个事务里。读出位置和版本号，再带着这个版本号做条件换代（版本号加一）；换成了，读到的位置就是定论。
   - 必须记 `UNKNOWN`：进度和业务不在一个事务里，或既换不了代又说不准旧事务结束没有。人查业务表和进度行，代码不许自动续做。
6. 进程被杀后状态停在运行中。确认原执行者没了才接手，接手的第一步是换代。走框架时，确认后调 `JobOperator.recover`，核对状态确实变成 `FAILED`，再用同样的参数提交。无人值守要选一种机器判得了的办法（骨架用第一种）。检查：原执行者还占着时接手被拒；杀掉它以后定时任务自己续上。
   - 随数据库会话存在的锁（PostgreSQL 的 `pg_try_advisory_lock`，MySQL 的 `GET_LOCK`）。前提（按一般知识写，没有在这两种库上验证）：单独占一条连接，跑完之前不还给连接池；中间没有按事务复用连接的代理。机器掉电后，数据库发现连接死了才放锁，多久发现看保活和超时设置，可能很久，在这之前拿不到，定时再试。连接断了、闲着被超时掐掉、数据库主备切换，进程还活着锁也会没，所以写进度仍要带版本号。
   - 租约加代次：进度行加到期时刻，每批提交时带版本条件续上，过期了别人才能接手，接手时加代。前提：到期按数据库时钟判；租期长过一批的最长耗时加提交，否则另起心跳；每个写都带代次。时间参数怎么算见 [S37 心跳与租约](../../../shapes/S37-heartbeat-lease.md) 第 2 节「几个数之间要算得拢」，代次怎么比见 [S56 代次隔离](../../../shapes/S56-generation-fencing.md) 第 2 节「落地时要定的事」。
   - 文件锁：只在永远单机、锁文件在本地磁盘时用。换一台机器接手，它挡不住。
7. 批大小乘单条最长耗时，加上提交耗时，要小于事务超时。否则每批都超时回滚，位置永远不动。检查：装配时算一遍。
8. 输入按行流式读：接一个可重开的行来源，指纹边读边算，续做时逐行读掉前面的，内存里最多留一批。检查：限小堆跑一个远大于堆的文件，能跑完。

### 骨架

示意，已编译，并用内存表（`MemoryDb`）代替数据库、内存锁代替会话锁跑过（Java 21）：在事务开头、提交前、提交后分别模拟进程中断和提交结果不明，接手后账目和一次跑完相同；记失败本身又抛错时，抛出的仍是原异常；旧执行者被接手后写不进；锁被占着时第二个线程被拒；限 32MB 堆读完 300 万行（只量读文件这一侧：流水号只用了 100 个。`MemoryDb` 把账本整个放在堆里，300 万个不同的流水号装不下，这是替身的限制，接真库没有）。另写 `Db` 的 JDBC 实现接内嵌库 H2（PostgreSQL 兼容模式，忽略冲突的插入）：旧事务停在写进度前、写进度后、提交前，新执行者同时接手，账目都不多不少；同批两行同号、金额不同，整批回滚。PostgreSQL、MySQL、真实会话锁和真实强杀进程没有跑。

| 部分 | 管哪几条规则 | 能不能省 |
|---|---|---|
| `Status`、`Progress`、`CommitUnknown`、`Db` | 1、4、5 | 不能。`Db` 照注释接自己的库 |
| `MemoryDb` | 替身 | 接真库就删 |
| `RunLock`、`Held` | 6 | 改用租约或文件锁时换掉，接手的把关不能没有 |
| `Lines`、`instanceKey` | 3、8 | 按条数定位就不能省 |
| `Notifier` | 4 | 没有事务管不到的动作时，连同 `send` 一起省 |
| `ReconcileJob` 其余部分 | 2、4、5、6、7 | 不能。`assemble` 里的数换成自己的 |

<!-- skel -->
```java
import java.io.*;
import java.nio.charset.StandardCharsets;
import java.security.*;
import java.util.*;

enum Status { RUNNING, FAILED, COMPLETED, UNKNOWN }  record Progress(Status status, int version, long position) {}
class CommitUnknown extends RuntimeException {}   // 提交发出去了，结果没收到
interface Notifier { void send(String idempotencyKey, long cents); }
// 可重开的行来源：每次 open 都从第一行起，内容一样。文件就传 () -> Files.newBufferedReader(path)
interface Lines { BufferedReader open() throws IOException; }
interface Held extends AutoCloseable { @Override void close(); }
// 随数据库会话存在的独占锁：进程没了、连接断了，数据库自己放掉。拿不到返回 null
interface RunLock { Held tryLock(String key); }

// 规则 1：账目表和进度表在同一个库、同一个事务管理器里。load、save、book 在 tx 里调就同属这个事务
interface Db {
    // 正常返回即提交，抛错即回滚；提交结果没收到抛 CommitUnknown。时限要设到真事务上
    void tx(long timeoutMillis, Runnable body);
    Progress load(String key);   // 没有返回 null
    // 原子的一条语句，写上才返回 true，不许先查再改。expected 大于 0：更新带「版本号 = expected」，看影响行数。
    // expected 为 0：忽略冲突的插入，撞唯一键返回 false，不抛错。插同一键的旧事务还没结束时，
    // 这条先等它：它提交了返回 false，它回滚了这条照常插入
    boolean save(String key, int expected, Progress next);
    // 流水号是唯一键。一步做完「没有就插入」，返回 null；已有的不动，返回原金额
    Long book(String serial, long cents);
}

final class MemoryDb implements Db {
    Map<String, Long> ledger = new HashMap<>();
    Map<String, Progress> progress = new HashMap<>();

    public synchronized void tx(long timeoutMillis, Runnable body) {   // 替身不计时
        var l = new HashMap<>(ledger);  var p = new HashMap<>(progress);
        try {
            body.run();
        } catch (CommitUnknown e) { throw e;          // 可能已经提交，不能当回滚处理
        } catch (RuntimeException | Error e) {
            ledger = l;  progress = p;
            throw e;
        }
    }
    public synchronized Progress load(String key) { return progress.get(key); }
    public synchronized boolean save(String key, int expected, Progress next) {
        Progress now = progress.get(key);
        if ((now == null ? 0 : now.version()) != expected) return false;
        progress.put(key, next);
        return true;
    }
    public synchronized Long book(String serial, long cents) { return ledger.putIfAbsent(serial, cents); }
}

final class ReconcileJob {
    // 规则 2：每个记位置的部件有自己固定的键（进度键 = 任务实例 + 部件名）
    private static final String READER = "/statement.read.count";
    private final Db db;  private final RunLock locks;  private final Notifier notifier;  private final int chunk;  private final long timeout;
    static ReconcileJob assemble(Db db, RunLock l, Notifier n) { /* 装配 */ return new ReconcileJob(db, l, n, 500, 100, 5_000, 300_000); }

    ReconcileJob(Db db, RunLock locks, Notifier notifier, int chunk, long lineMillis, long commitMillis, long txTimeoutMillis) {
        // 规则 7：一批最长耗时加提交耗时要装得进事务超时
        if (chunk <= 0 || chunk * lineMillis + commitMillis >= txTimeoutMillis)
            throw new IllegalArgumentException("批大小和事务超时对不上");
        this.db = db;  this.locks = locks;  this.notifier = notifier;  this.chunk = chunk;  this.timeout = txTimeoutMillis;
    }
    // 规则 3：任务标识带内容指纹，文件内容变了就是另一个任务。规则 8：指纹边读边算
    static String instanceKey(String file, Lines source) throws IOException {
        try (BufferedReader in = source.open()) {
            MessageDigest md = MessageDigest.getInstance("SHA-256");
            for (String line; (line = in.readLine()) != null; )
                md.update((line + "\n").getBytes(StandardCharsets.UTF_8));
            return file + "@" + HexFormat.of().formatHex(md.digest());
        } catch (NoSuchAlgorithmException e) { throw new IllegalStateException(e); }
    }

    /** 调用方：收到文件时、定时任务和开机自启都调它；同一个文件再调就是续做。每行是「流水号,金额分」。 */
    void run(String file, Lines source) throws IOException {
        String key = instanceKey(file, source) + READER;   // 规则 8、规则 3
        // 规则 6：拿到锁才接手。拿不到就退出，定时任务过一会儿再来
        try (Held held = locks.tryLock(key)) {
            if (held == null) throw new IllegalStateException("别的进程在跑");
            resume(key, source);
        }
    }

    private void resume(String key, Lines source) throws IOException {
        Progress old = db.load(key);
        if (old != null && old.status() == Status.COMPLETED) return;   // 完成的重复提交直接返回
        // 规则 5：UNKNOWN 留给查不清的情况，由人钉上，代码不动它
        if (old != null && old.status() == Status.UNKNOWN) throw new IllegalStateException("结果不明，先人工核对");
        long pos = old == null ? 0 : old.position();
        int[] version = { old == null ? 0 : old.version() };
        // 规则 5、规则 6：接手先换代，条件是版本号还等于刚读到的。成了就说明读之后没人提交过，
        // 上一个执行者没落稳的批也再提交不进来，pos 就是定论；不成就退出，下次重读
        commit(key, version, Status.RUNNING, pos, () -> {});
        try (BufferedReader in = source.open()) {
            // 规则 8：逐行读掉做过的，内存里只留一批
            for (long i = 0; i < pos; i++)
                if (in.readLine() == null) throw new IllegalStateException("位置超出文件，拒绝续做");
            List<String> batch = new ArrayList<>(chunk);
            while (true) {
                batch.clear();
                for (String line; batch.size() < chunk && (line = in.readLine()) != null; ) batch.add(line);
                if (batch.isEmpty()) break;
                pos += batch.size();
                commit(key, version, Status.RUNNING, pos, () -> batch.forEach(this::post));   // 位置和账目一起提交
            }
            commit(key, version, Status.COMPLETED, pos, () -> {});
        } catch (CommitUnknown e) {
            throw e;   // 规则 5：什么都不记就停。下次接手时换代、读回位置
        } catch (IOException | RuntimeException e) {
            try {      // 带版本条件：别人接手了就写不进；位置沿用库里已提交的，不用内存里的 pos
                db.tx(timeout, () -> db.save(key, version[0],
                        new Progress(Status.FAILED, version[0] + 1, db.load(key).position())));
            } catch (RuntimeException second) {
                e.addSuppressed(second);   // 记不上就停在 RUNNING，下次照接手走；原异常不能被盖掉
            }
            throw e;
        }
    }

    // 版本对不上就是别人接手了，本批整个回滚
    private void commit(String key, int[] version, Status status, long position, Runnable work) {
        db.tx(timeout, () -> {
            work.run();
            if (!db.save(key, version[0], new Progress(status, version[0] + 1, position)))
                throw new IllegalStateException("版本冲突");
        });
        version[0]++;
    }
    private void post(String line) {
        String[] f = line.split(",");
        String serial = f[0].trim();   // 缺列、金额不是数字、流水号为空都抛错，本批回滚
        if (serial.isEmpty()) throw new IllegalArgumentException("流水号为空");   // 空号会互相当成重复，钱就漏了
        long cents = Long.parseLong(f[1].trim());
        // 规则 4：账目和外部动作都按流水号去重，回滚重做、换了文件重跑都认得出
        Long old = db.book(serial, cents);
        if (old != null && old != cents) throw new IllegalStateException("同一流水号金额不同 " + serial);
        notifier.send(serial, cents);
    }
}
```

### 边界情况

- 空文件：一批都不做，直接记完成。
- 某行格式不对，或同一流水号金额不同：本批回滚，任务记 `FAILED`。改了文件就是新任务，入过账的流水号认得出，不再入账。
- 重复提交：完成的直接返回；别人正占着锁的拒绝。框架对完成的任务抛 `JobInstanceAlreadyCompleteException`。
- 并发：锁挡住同时开跑；锁随连接丢了也有版本号，旧执行者的下一批写不进去。框架另靠创建任务时的事务隔离。
- 进程被杀、机器重启：记录停在 `RUNNING`，定时任务或开机自启再调 `run`，拿到锁就接手。数据库还没发现旧连接死掉时拿不到，下一轮再试；一直拿不到要告警。
- 锁名：进度键带指纹，比较长，先压成数据库认的样子（PostgreSQL 收整数，MySQL 限长；没有验证）。
- 通知或调接口：骨架在事务里发，本批回滚时已发出的收不回，文件一直修不好就成了通知了、账没入。不能接受的改成提交后再发，崩了会丢就先记意图（[S33](../../../shapes/S33-intent-log-replay.md)）。停机超过对方记幂等键的期限，重做的那批会再发一次，这种要转人工。
- 事务超时：装配时拿它算账，每次 `tx` 又把它传下去。`MemoryDb` 不计时，真实现要设到事务上（秒为单位的接口向下取整）。
- 文件没传完或中途被改写：指纹和处理是分两次读的，这中间变了查不出。传完的文件先移到不会再改的地方再处理。
- 结果不明：骨架里位置和账目同一事务，停下什么都不记，下次接手时换代、读回位置。记失败状态的事务本身失败也一样，停在 `RUNNING` 走接手，原异常照抛。框架记 `UNKNOWN`，再提交被拒；框架里 `recover` 对它原样返回，`abandon` 之后它仍是 `UNKNOWN`。要人核对后改元数据，任务和步骤两条记录都要改（直接改库或写代码经 `JobRepository` 改；推断，没找到现成的运维接口，也没跑过）。
- 坏记录跳过、长时间运行中途停止：骨架都不做。框架在两批之间看停止请求；用它的跳过功能时，读的顺序必须稳定。

### 和规格卡不一样的地方

对照 [S53 进度位点续做](../../../shapes/S53-progress-cursor-resume.md)。

- 框架缺省不带事务，部件重名只告警。卡要求绑法显式写出、重名启动即拒。业务代码听卡：显式配事务管理器，自己保证名字不重。
- 提交结果不明，卡上是 R13、硬规则 16：同一事务绑法，代次（或版本）条件写在本事务改进度行的那条语句里（或先锁住进度行再比、锁到提交），事务外没有动作或动作带去重键（停机没超过对方记键的期限），三条都成立才换代后读主库的位置自己续，缺一条记 `UNKNOWN`；主备切换会丢已提交事务的库不能直接靠这一条。本页规则 5 的自己续只写了同一事务和换代，比卡松，业务代码听卡。骨架的版本条件在改进度行的语句里，通知带流水号当键；读主库要 `Db` 实现保证，主备丢提交没有处理；停机多久没有查，超期转人工要业务自己做。
- 死在一批中间，卡上是 R23、硬规则 19：对外动作带业务幂等键、对方认、保留期够的才自动续，撤不回又做不到的记结果不明；本轮被叫停过的不自动续。骨架接手一律续做，没有叫停，也不查对方认不认键：`Notifier` 的对方做不到的，听卡。
- 卡在多台机器时要代次和版本分两列；骨架用一个版本号兼两用（接手和每批都加一），旧执行者照样写不进。要分开记换过几次执行者的听卡。
- 框架的跳过额度只在一次运行内累计，重启后从 0 起。卡要求有明确批次的任务整步累计，数法照 S46 的 R16、硬规则 12（从坏件记录里数，不另设计数）。听卡：开了跳过时，坏记录自己落库，条数从记录里数。骨架一条都不跳。
- 按条数定位在卡里只许用于不会变的输入。照规则 3，会增删改的表换[按排序键续页](S53-resume-by-sort-key.md)。
