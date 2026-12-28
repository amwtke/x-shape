# 写的东西先攒着，提交前一次写出（`TransactionAwareBufferedWriter`）

[← 返回](README.md) · [规格卡](../../../shapes/S19-settle-at-boundary.md) · 实例 [`Z13-11`](cases/Z13-11.md)、[`Z10-09`](cases/Z10-09.md)，贴合 · [直接看「照着写」](#照着写)

## 什么时候照它写

要写的东西不归数据库事务管（文件、另一种存储），又希望事务回滚时什么都没写出去。例子：清算结果分批导出到文件，同一个事务里更新处理标记；回滚了文件里不许留半批。

什么时候别用：要发消息给别的系统且一条都不许丢，看[事务提交后才发消息](../../spring/x11/S19-transactional-event-listener.md)里的发件箱。目标就是同一个数据库，直接写，事务自己会回滚。

## 框架固定的流程

第一次写时给事务绑一个缓冲，登记一个事务同步。提交前写出，结束时解绑。

<!-- src: spring-batch-infrastructure/src/main/java/org/springframework/batch/infrastructure/support/transaction/TransactionAwareBufferedWriter.java:82-122 -->
```java
if (!TransactionSynchronizationManager.hasResource(bufferKey)) {

	TransactionSynchronizationManager.bindResource(bufferKey, new StringBuilder());

	TransactionSynchronizationManager.registerSynchronization(new TransactionSynchronization() {
		@Override
		public void afterCompletion(int status) {
			clear();
		}

		@Override
		public void beforeCommit(boolean readOnly) {
			try {
				if (!readOnly) {
					complete();
				}
			}
			catch (IOException e) {
				throw new FlushFailedException("Could not write to output buffer", e);
			}
		}

		private void complete() throws IOException {
			StringBuilder buffer = (StringBuilder) TransactionSynchronizationManager.getResource(bufferKey);
			if (buffer != null) {
				String string = buffer.toString();
				byte[] bytes = string.getBytes(encoding);
				int bufferLength = bytes.length;
				ByteBuffer bb = ByteBuffer.wrap(bytes);
				int bytesWritten = channel.write(bb);
				if (bytesWritten != bufferLength) {
					throw new IOException("All bytes to be written were not successfully written");
				}
				if (forceSync) {
					channel.force(false);
				}
				if (TransactionSynchronizationManager.hasResource(closeKey)) {
					closeCallback.run();
				}
			}
		}
```

事务里调 `close()`，缓冲非空就只记下，写出之后再关。没有事务时直接写出，不缓冲。

<!-- src: spring-batch-infrastructure/src/main/java/org/springframework/batch/infrastructure/support/transaction/TransactionAwareBufferedWriter.java:186-199 -->
```java
if (!transactionActive()) {
	byte[] bytes = new String(cbuf, off, len).getBytes(encoding);
	int length = bytes.length;
	ByteBuffer bb = ByteBuffer.wrap(bytes);
	int bytesWritten = channel.write(bb);
	if (bytesWritten != length) {
		throw new IOException(
				"Unable to write all data.  Bytes to write: " + len + ".  Bytes written: " + bytesWritten);
	}
	return;
}

StringBuilder buffer = getCurrentBuffer();
buffer.append(cbuf, off, len);
```

`MongoItemWriter` 是同一个写法，攒的是对象，提交前批量写：

<!-- src: spring-batch-infrastructure/src/main/java/org/springframework/batch/infrastructure/item/data/MongoItemWriter.java:301-319 -->
```java
TransactionSynchronizationManager.registerSynchronization(new TransactionSynchronization() {
	@Override
	public void beforeCommit(boolean readOnly) {
		Chunk<T> chunk = (Chunk<T>) TransactionSynchronizationManager.getResource(bufferKey);

		if (chunk != null && !chunk.isEmpty()) {
			if (!readOnly) {
				doWrite(chunk);
			}
		}
	}

	@Override
	public void afterCompletion(int status) {
		if (TransactionSynchronizationManager.hasResource(bufferKey)) {
			TransactionSynchronizationManager.unbindResource(bufferKey);
		}
	}
});
```

文件写出器缺省就是事务性的。重启时按上次提交记下的位置截掉多余的尾巴：

<!-- src: spring-batch-infrastructure/src/main/java/org/springframework/batch/infrastructure/item/support/AbstractFileItemWriter.java:555-559 -->
```java
// in case of restarting reset position to last committed point
if (restarted) {
	checkFileSize();
	truncate();
}
```

## 实现者写什么

现成的写出器不用写代码：`FlatFileItemWriter`、`StaxEventItemWriter` 缺省 `transactional=true`，可开 `forceSync`。`MongoItemWriter` 选 `Mode` 和主键字段。自己写时照下面的骨架。

## 写错了谁来拦

| 写错 | 结果 |
|---|---|
| 不在事务里写 | 直接写出，回滚无从谈起，不提示 |
| 事务是只读的 | 缓冲不写出，不报错 |
| 写出失败 | 提交失败；文件那边抛 `FlushFailedException` |
| 坏数据到提交时才被存储拒绝 | 错误在提交时抛出，步骤的跳过和重试管不到单条 |
| 文件写完了，数据库提交失败 | 文件里已经有这批，要靠重启截断 |
| `saveState(false)` | 不记位置，重启不能按位置截断 |
| `forceSync` 没开 | 机器掉电可能丢掉已提交批次的尾部 |

## 照着写

### 规则

1. 缓冲挂在当前事务上，每个事务每个写出器只登记一次，结束时丢掉。检查：回滚后下一个事务里缓冲是空的。
2. 没有事务、只读事务里调写入直接报错。检查：两种情况都抛异常。
3. 数据能查的错在交给缓冲之前查完。检查：坏数据在写调用处抛出，不是在提交时。
4. 单个事务攒的量有上限。检查：超过上限报错。
5. 写出位置和业务数据同事务落库；重启按它截尾；提交没成功的写出器不再接着用。检查：让提交失败，重新打开后文件里没有那一批。
6. 提交前写全、落盘，失败就让提交失败。检查：写出抛错时事务没有提交。
7. 文件由拥有者在事务结束后关。检查：事务里调关闭会报错。

### 骨架

示意，已编译；另写 `main` 跑过：同一事务写两次，提交前文件不变、提交后两行都在；事务体抛错回滚，文件不变；超限那批不进缓冲；提交失败后再写被拒，重新打开截掉尾巴。`Tx` 代替事务管理器。

<!-- skel -->
```java
import java.io.*;
import java.nio.*;
import java.nio.channels.*;
import java.nio.charset.StandardCharsets;
import java.nio.file.*;
import java.util.*;
interface TxHook { void beforeCommit() throws IOException; void afterCompletion(boolean committed); }
final class Tx {                                        // 代替真实的事务管理器
    private static final ThreadLocal<Tx> CURRENT = new ThreadLocal<>();
    private final Map<Object, TxHook> hooks = new LinkedHashMap<>();
    private final boolean readOnly;
    private Tx(boolean readOnly) { this.readOnly = readOnly; }
    static Tx current() { return CURRENT.get(); }
    boolean readOnly() { return readOnly; }
    @SuppressWarnings("unchecked")
    <H extends TxHook> H hook(Object key, java.util.function.Supplier<H> make) {
        return (H) hooks.computeIfAbsent(key, k -> make.get());   // 规则 1：每个事务每个写出器只登记一次
    }
    interface Body { void run() throws IOException; }
    static void run(boolean readOnly, Body body, Body commit) throws IOException {
        if (CURRENT.get() != null) throw new IllegalStateException("示意不支持嵌套事务");
        Tx tx = new Tx(readOnly);
        CURRENT.set(tx);
        boolean ok = false;
        try {
            body.run();
            for (TxHook h : tx.hooks.values()) h.beforeCommit();  // 写出失败，提交就不发生
            commit.run();
            ok = true;
        } finally {
            CURRENT.remove();
            for (TxHook h : tx.hooks.values()) h.afterCompletion(ok);
        }
    }
}
record Line(String payNo, long cents) {
    String format() {
        if (payNo == null || payNo.isBlank() || payNo.contains(",") || payNo.contains("\n") || cents <= 0)
            throw new IllegalArgumentException("坏数据 " + payNo);  // 规则 3：交给缓冲之前查完
        return payNo + "," + cents + "\n";
    }
}
final class BufferedExport implements Closeable {
    private final FileChannel channel;
    private final int maxChars;
    private final java.util.function.LongConsumer savePosition; // 写进当前事务
    private boolean broken;
    BufferedExport(Path file, long savedPosition, int maxChars, java.util.function.LongConsumer savePosition)
            throws IOException {
        this.channel = FileChannel.open(file, StandardOpenOption.CREATE, StandardOpenOption.WRITE);
        this.maxChars = maxChars;
        this.savePosition = savePosition;
        if (channel.size() < savedPosition) throw new IllegalStateException("文件比记录的位置短，需人工处理");
        channel.truncate(savedPosition);                // 规则 5：重启先截掉没提交的尾巴
        channel.position(savedPosition);
    }
    void write(List<Line> lines) throws IOException {
        Tx tx = Tx.current();
        if (broken) throw new IllegalStateException("上次提交没成功，重新打开再写"); // 规则 5
        if (tx == null) throw new IllegalStateException("必须在事务里写");  // 规则 2
        if (tx.readOnly()) throw new IllegalStateException("只读事务里不会写出"); // 规则 2
        StringBuilder text = new StringBuilder();
        for (Line l : lines) text.append(l.format());   // 规则 3
        Pending p = tx.hook(this, Pending::new);
        if (p.buffer.length() + text.length() > maxChars)        // 规则 4：先查再进缓冲，超限这批一行不进
            throw new IllegalStateException("单个事务攒得太多，调小每批条数");
        p.buffer.append(text);
    }
    private final class Pending implements TxHook {
        private final StringBuilder buffer = new StringBuilder();   // 规则 1：缓冲挂在事务上
        private boolean flushing;
        public void beforeCommit() throws IOException {
            flushing = true;
            ByteBuffer bb = ByteBuffer.wrap(buffer.toString().getBytes(StandardCharsets.UTF_8));
            while (bb.hasRemaining()) channel.write(bb);            // 规则 6：写全
            channel.force(false);                                   // 规则 6：落盘后才让事务提交
            savePosition.accept(channel.position());                // 规则 5：位置和业务数据一起提交
        }
        public void afterCompletion(boolean ok) {
            if (!ok && flushing) broken = true;     // 提交成没成不一定知道，不在这里截，重开时按库里的位置截
        }
    }
    @Override public void close() throws IOException {  // 规则 7：事务结束后由拥有者关
        if (Tx.current() != null) throw new IllegalStateException("事务没结束不能关");
        channel.close();
    }
}
interface PositionStore { long load(String job); void save(String job, long position); } // save 在当前事务里
final class ExportJob {                                  // 调用方
    private final PositionStore positions;
    ExportJob(PositionStore positions) { this.positions = positions; }
    void export(String job, Path file, List<List<Line>> batches) throws IOException {
        try (BufferedExport out = new BufferedExport(file, positions.load(job), 1 << 20,
                position -> positions.save(job, position))) {
            for (List<Line> batch : batches)
                Tx.run(false, () -> out.write(batch), () -> { });   // 第三个参数代替数据库提交
        }
    }
}
```

### 边界情况

- 空批次：写出零字节，位置不变。null 行在格式化时抛空指针，整批回滚。
- 重复、重入：同一事务里多次写进同一个缓冲（规则 1）。嵌套事务骨架直接拒绝。
- 并发：一个写出器只给一个线程用，多线程要在外面串行，或每份一个文件。
- 攒着的时候又有人读：同一事务里去读文件，看不到缓冲里的行，要用就读手上的数据。
- 失败后结果不明：提交抛错时不当场截，按库里的位置截（规则 5）。
- 数量上限：见规则 4。
- 长时间运行：缓冲按事务释放。
- 文件被别人改短：打开时报错。

### 和规格卡不一样的地方

- 规格卡讲的是「登记动作」。这里登记的是待写的数据，动作只有一个「写出」。提交前兑现、回滚即丢这两点相同。
- 规格卡倾向提交后再对外做事，失败可重试。框架在**提交前**写：写失败能拦住提交，代价是提交失败时已经写出去了。写文件且能按位置截断时**照本页**；对外发消息、调接口时**听规格卡**。
- 框架对只读事务静默不写。规格卡要求登记了就要兑现或报错。**听规格卡**（规则 2）。
