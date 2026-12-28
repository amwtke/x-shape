# 写对账文件带页眉和汇总尾行（FlatFileFooterCallback）

[← 返回](README.md) · [构形页](../../../shapes/X12-hooks.md) · 实例 [`R12+1`](cases/R12+1.md)，部分 · [`Z12-06`](cases/Z12-06.md)，部分 · [直接看「照着写」](#照着写)

## 什么时候照它写

分块写出一个文件，开头和结尾各有一段业务内容：头里写批次，尾里写笔数和金额合计，对方据此判断文件是否完整。
例子：支付清算每天给渠道出对账文件。
什么时候别用：尾部只是固定结束语、没有要累加的值，直接填回调即可；几个模块都要在结束时知情，用 [收尾通知](S20-paired-before-after.md)。

## 框架固定的流程

打开写出器时，只有位点为 0 且不是追加模式才调页眉回调，回调后补换行：

<!-- src: spring-batch-infrastructure/src/main/java/org/springframework/batch/infrastructure/item/support/AbstractFileItemWriter.java:304-314 -->
```java
		if (outputState.lastMarkedByteOffsetPosition == 0 && !outputState.appending) {
			if (headerCallback != null) {
				try {
					headerCallback.writeHeader(outputState.outputBufferedWriter);
					outputState.write(lineSeparator);
				}
				catch (IOException e) {
					throw new ItemStreamException("Could not write headers.  The file may be corrupt.", e);
				}
			}
		}
```

每次提交前把写到的位置和行数记进步骤上下文，续跑时截回这个位置。只记这两样，业务的合计不在里面：

<!-- src: spring-batch-infrastructure/src/main/java/org/springframework/batch/infrastructure/item/support/AbstractFileItemWriter.java:329-339 -->
```java
		if (saveState) {

			try {
				executionContext.putLong(getExecutionContextKey(RESTART_DATA_NAME), state.position());
			}
			catch (IOException e) {
				throw new ItemStreamException("ItemStream does not return current position properly", e);
			}

			executionContext.putLong(getExecutionContextKey(WRITTEN_STATISTICS_NAME), state.linesWritten);
		}
```

页脚在关闭时写：

<!-- src: spring-batch-infrastructure/src/main/java/org/springframework/batch/infrastructure/item/support/AbstractFileItemWriter.java:250-260 -->
```java
		if (state != null) {
			try {
				if (footerCallback != null && state.outputBufferedWriter != null) {
					footerCallback.writeFooter(state.outputBufferedWriter);
					state.outputBufferedWriter.flush();
				}
			}
			catch (IOException e) {
				throw new ItemStreamException("Failed to write footer before closing", e);
			}
			finally {
```

步骤失败时也会关闭写出器，所以**失败那次留下的文件同样带页脚**，看起来像完整的。关闭排在步骤状态落库和 `afterStep` 之后，这时抛错只记日志和失败清单，步骤状态不变；`afterStep` 里也还看不到页脚。所以页脚写没写成不能看步骤状态，要下一步自己读回文件核对：

<!-- src: spring-batch-core/src/main/java/org/springframework/batch/core/step/AbstractStep.java:334-340 -->
```java
			try {
				close(stepExecution.getExecutionContext());
			}
			catch (Exception e) {
				logger.error(String.format("Exception while closing step execution resources in step %s in job %s",
						name, stepExecution.getJobExecution().getJobInstance().getJobName()), e);
				stepExecution.addFailureException(e);
```

另外几条：追加模式且目标文件已有内容时页眉不写，页脚每次关闭都写；开了「空文件删掉」时，只看正文行数，有页眉页脚也照删。XML 写出器同样是新文件才写页眉、关闭时先写页脚再写根结束标签。

## 实现者写什么

实现 `FlatFileHeaderCallback`、`FlatFileFooterCallback`（各一个方法，参数是 `Writer`，不用补换行给页眉），在写出器上设置，每种只有一个位置。页脚里的合计要续跑后还对，回调得把它存进步骤上下文（同时实现 `ItemStream` 并登记到步骤），或在写尾行时按批次号查库。

## 写错了谁来拦

回调抛 `IOException` 会包成 `ItemStreamException`。写了什么、合计对不对，没有任何检查。合计放在回调的内存字段里，续跑后只剩本次的部分。在 `write` 里累加，块回滚重做时还会重复计。

## 照着写

### 和续写那页合着用

又要头尾行、又要进程死了续写不重不缺：以 [先截掉多写的再续写](../x15/S53-truncate-output-on-restart.md#照着写) 的骨架为底。本页规则 6、7 和规则 9 里「临时文件没了不新建空文件」已经并进那页的规则 10、11、9，接口名、按主键续页、内容指纹、锁、分目录都听那页。本页骨架按偏移翻页、没有指纹和锁，只在本批数据定死、单实例有调度保证时单独用。

### 规则

1. 页眉只在新文件时写，内容只用开工前就确定的值。检查：续跑后页眉只有一行。
2. 续跑先截回上次提交的位置。检查：文件末尾手工加半行和一条假尾行，续跑后没有。
3. 合计和写出位置是同一条记录，行落盘后一起保存；不用进程内存累加。检查：中途抛错再续跑，尾行合计等于全量。
4. 写到临时名，全部做完才改成正式名；下游只认正式名。检查：中途失败时目录里没有正式文件。
5. 尾行只在正文全部写完后写。框架在失败时也写页脚，在框架里靠规则 4、6 挡住。检查：失败那次没有改名。
6. 改名前读回文件，笔数和金额同账上的总数对，不过就任务失败。框架里做成下一个步骤。检查：账上多一分钱，不出正式文件。
7. 金额用整数分，加法查溢出；带逗号或换行的字段拒绝。检查：订单号含逗号时报错。
8. 同一批次同时只有一个实例在写。检查：调度按批次号互斥。（不在骨架里）
9. 交付过没有认库里的「已交付」记录，不认文件在不在；对方取走正式文件是正常的。有位点而临时文件没了，不新建空文件重来：正式文件在就补记，不在就转人工。检查：取走正式文件再跑，不出新文件，也不新建临时文件。

### 骨架

示意，已编译并用另写的内存版测试跑过（Java 21）：写到一半抛错再续跑（先往临时文件补半行和假尾行）、重复执行、取走正式文件后重跑、改名后没记上进程中断（文件在和不在两种）、零笔、账面对不上、订单号含逗号。位点存储是内存版，没有测进程被杀和掉电。

<!-- skel -->
```java
import java.io.IOException;
import java.nio.ByteBuffer;
import java.nio.channels.FileChannel;
import java.nio.charset.StandardCharsets;
import java.nio.file.*;
import java.util.*;

record Entry(String orderId, long cents) {}
record Mark(long bytes, int count, long cents) {}     // 写到哪、累了多少，一起存

interface Marks {
    Optional<Mark> load(String batch);
    void save(String batch, Mark mark);
    boolean published(String batch);       // 和位点一样落库
    void markPublished(String batch);
}
interface Ledger {
    List<Entry> page(String batch, int offset, int size);   // 次序固定
    Mark totals(String batch);                              // bytes 不用
}

final class SettlementFile {
    private final Path part, done;
    private final String batch;
    private final Marks marks;

    SettlementFile(Path dir, String batch, Marks marks) {
        // 规则 7：批次号要进路径和页眉，先校验
        if (!batch.matches("[A-Za-z0-9_-]+")) throw new IllegalArgumentException("批次号非法");
        this.part = dir.resolve("settle-" + batch + ".part");
        this.done = dir.resolve("settle-" + batch + ".txt");
        this.batch = batch;
        this.marks = marks;
    }

    Path write(Ledger ledger, int chunk) throws IOException {
        if (chunk < 1) throw new IllegalArgumentException("chunk");
        // 规则 9：交付过的到此为止，正式文件在不在都不重做
        if (marks.published(batch)) return done;
        Mark mark = marks.load(batch).orElse(null);
        // 规则 9：有位点而临时文件没了，不能新建空文件重来
        if (mark != null && !Files.exists(part)) {
            if (!Files.exists(done))
                throw new IllegalStateException("两处都没有文件，可能已被取走，转人工: " + batch);
            marks.markPublished(batch);   // 改了名还没记上
            return done;
        }
        try (FileChannel file = FileChannel.open(part, StandardOpenOption.CREATE, StandardOpenOption.WRITE)) {
            if (mark != null && file.size() < mark.bytes())
                throw new IllegalStateException("文件比位点短，删掉位点和临时文件重来: " + part);
            // 规则 2：截回位点，丢掉上次多写的半截和尾行
            file.truncate(mark == null ? 0 : mark.bytes()).position(mark == null ? 0 : mark.bytes());
            if (mark == null) {
                // 规则 1：页眉只在没有位点时写，内容只用批次号
                append(file, "H," + batch);
                file.force(false);
                mark = new Mark(file.position(), 0, 0);
                marks.save(batch, mark);
            }
            for (List<Entry> page; !(page = ledger.page(batch, mark.count(), chunk)).isEmpty(); ) {
                long cents = mark.cents();
                for (Entry e : page) {
                    append(file, clean(e.orderId()) + "," + e.cents());
                    cents = Math.addExact(cents, e.cents());   // 规则 7：整数分
                }
                file.force(false);
                // 规则 3：行落盘以后，位置和合计才一起前进
                mark = new Mark(file.position(), mark.count() + page.size(), cents);
                marks.save(batch, mark);
            }
            // 规则 5：正文全写完才走得到写尾行
            append(file, "T," + mark.count() + "," + mark.cents());
            file.force(false);
        }
        // 规则 6：读回整个文件和账上对，过了才改名
        verify(part, ledger.totals(batch));
        // 规则 4：正式名只由改名产生
        Files.move(part, done, StandardCopyOption.ATOMIC_MOVE);
        // 规则 9：改名以后记已交付
        marks.markPublished(batch);
        return done;
    }

    static void verify(Path path, Mark expected) throws IOException {
        List<String> lines = Files.readAllLines(path, StandardCharsets.UTF_8);
        if (lines.size() < 2 || !lines.getFirst().startsWith("H,"))
            throw new IllegalStateException("缺页眉或尾行: " + path);
        long cents = 0;
        for (String line : lines.subList(1, lines.size() - 1))
            cents = Math.addExact(cents, Long.parseLong(line.substring(line.indexOf(',') + 1)));
        int count = lines.size() - 2;
        String footer = "T," + count + "," + cents;
        if (!lines.getLast().equals(footer) || count != expected.count() || cents != expected.cents())
            throw new IllegalStateException("尾行或合计对不上: " + path);
    }

    private static String clean(String field) {
        // 规则 7：带分隔符或换行的值直接拒绝
        if (field == null || field.isEmpty() || field.matches("(?s).*[,\r\n].*"))
            throw new IllegalArgumentException("订单号不能写进文件: " + field);
        return field;
    }

    private static void append(FileChannel file, String line) throws IOException {
        ByteBuffer bytes = ByteBuffer.wrap((line + "\n").getBytes(StandardCharsets.UTF_8));
        while (bytes.hasRemaining()) file.write(bytes);
    }
}

final class ExportStep {   // 装配与调用方
    static Path export(Path dir, String batch, Marks marks, Ledger ledger) throws IOException {
        // 同一批次同时只跑一个，由调度方保证
        return new SettlementFile(dir, batch, marks).write(ledger, 500);
    }
}
```

### 边界情况

- 空输入：零笔也出文件，尾行是 `T,0,0`。对方要求不出空文件时，本批 0 笔就直接记已交付、不生成（骨架没写）。别只删临时文件，删了再跑会报「两处都没有文件」。
- 重复执行：记了已交付的直接返回路径，文件可能已被对方取走。要重出，先向对方确认旧文件没入账，再删已交付记录、位点和正式文件。
- 目录：临时文件和正式文件在同一个目录，下游只能取 `*.txt`。对方按别的规则取时分两个目录，见续写那页规则 7。
- 并发：骨架不拦，见规则 8。
- 失败或结果不明：任何一步抛错都不改名。改了名还没记已交付就崩溃：正式文件还在，重跑补记；已被取走，报错转人工，不重出；查实对方收到了就记已交付。
- 读回校验没过：位点还在，重跑仍然不过；查清后删掉位点和临时文件重来。
- 账本在续跑之间变了：分页靠偏移，会漏或重，校验会拦下。业务里要先把本批记录定格。
- 数量上限：校验把整个文件读进内存，大文件改成逐行读。
- 时间：文件自己不设超时。

### 和规格卡不一样的地方

`NEW` 没有规格卡，对照构形页和 [S20](../../../shapes/S20-notifier-chain.md)：

- 每个点只有一个回调位置，不是登记多个；回调往框架给的写出器里写内容，不是收通知。听本页。
- S20 的事后通知抛错不该影响结果。这里尾行写不出来，文件就是废的，必须让任务失败。听本页。
- 框架在关闭时写页脚、直接写进目标文件。业务按规则 4、6，不把「有尾行」当作「文件完整」。听本页。
