# 读、处理、写三个接口和空值约定（ItemReader 等）

[← 返回](README.md) · [规格卡](../../../shapes/S01-ops-table.md) · 实例 [`Z09-01`](cases/Z09-01.md)，部分 · [直接看「照着写」](#照着写)

「部分」差在：三个接口各只有一个必填方法，没有可选方法和缺省行为；null 是什么意思只靠约定，没人检查。

## 什么时候照它写

逐条读、逐条加工、成批写的作业。
业务例子：对账文件入账，一行一条流水，冲正的不入账，每 500 条写一次库。
什么时候别用：整个活就是一条 SQL 或一次调用，写成一个普通步骤。文件里混着几种行，读这一步另看 [按行分派解析器](S02-dispatch-by-line-pattern.md)。

## 框架固定的流程

读：一次一条。返回 null 就是读完了。

<!-- src: spring-batch-infrastructure/src/main/java/org/springframework/batch/infrastructure/item/ItemReader.java:33-41 -->
```java
	/**
	 * Reads a piece of input data and advance to the next one. Implementations
	 * <strong>must</strong> return <code>null</code> at the end of the input data set. In
	 * a transactional setting, caller might get the same item twice from successive calls
	 * (or otherwise), if the first call was in a transaction that rolled back.
	 * @throws Exception if an error occurs.
	 * @return T the item to be processed or {@code null} if the data source is exhausted
	 */
	@Nullable T read() throws Exception;
```

步骤读到 null 就记下「没有了」，这次执行不会再叫它读。

<!-- src: spring-batch-core/src/main/java/org/springframework/batch/core/step/item/ChunkOrientedStep.java:878-886 -->
```java
			item = doRead();
			if (item == null) {
				this.chunkTracker.get().reset();
			}
			else {
				contribution.incrementReadCount();
				this.chunkTracker.get().recordRead();
				this.compositeItemReadListener.afterRead(item);
			}
```

一批读满（或读完）才开始处理，处理完整批交给写。批是空的直接返回；但只要读到过东西，**处理结果全被过滤时，写照样会被调到，拿到一个空批**。

<!-- src: spring-batch-core/src/main/java/org/springframework/batch/core/step/item/ChunkOrientedStep.java:768-775 -->
```java
			inputChunk = readChunk(contribution, readPositions);
			if (inputChunk.isEmpty()) {
				return;
			}
			compositeChunkListener.beforeChunk(inputChunk);
			processedChunk = processChunk(inputChunk, readPositions, contribution, scanItems);
			writeChunk(processedChunk, scanItems, contribution, status);
			compositeChunkListener.afterChunk(processedChunk);
```

缺省值要知道三个：

- 处理器可以不给，缺省原样传下去。
- 事务管理器缺省是 `ResourcelessTransactionManager`，等于**没有事务**：写到一半抛错，已经写进库的不会回滚。
- 缺省不跳过、不重试：任何一处抛错，这一步就失败。前面已提交的批保留。

## 实现者写什么

处理：返回 null 表示这条不再往下走，框架记进过滤数。传进来的永远不是 null。

<!-- src: spring-batch-infrastructure/src/main/java/org/springframework/batch/infrastructure/item/ItemProcessor.java:27-44 -->
```java
	/**
	 * Process the provided item, returning a potentially modified or new item for
	 * continued processing. If the returned result is {@code null}, it is assumed that
	 * processing of the item should not continue.
	 * <p>
	 * A {@code null} item will never reach this method because the only possible sources
	 * are:
	 * <ul>
	 * <li>an {@link ItemReader} (which indicates no more items)</li>
	 * <li>a previous {@link ItemProcessor} in a composite processor (which indicates a
	 * filtered item)</li>
	 * </ul>
	 * @param item to be processed, never {@code null}.
	 * @return potentially modified or new item for continued processing, {@code null} if
	 * processing of the provided item should not continue.
	 * @throws Exception thrown if exception occurs during processing.
	 */
	@Nullable O process(I item) throws Exception;
```

写：收一整批。可能是空批。

<!-- src: spring-batch-infrastructure/src/main/java/org/springframework/batch/infrastructure/item/ItemWriter.java:31-40 -->
```java
	/**
	 * Process the supplied data element. Will not be called with any null items in normal
	 * operation but might be called with an empty chunk, for example when all items have
	 * been filtered by an {@link ItemProcessor} or skipped by the fault-tolerant step
	 * processing. Implementations are expected to handle empty chunks gracefully.
	 * @param chunk of items to be written. Never {@code null} but may be empty.
	 * @throws Exception if there are errors. The framework will catch the exception and
	 * convert or rethrow it as appropriate.
	 */
	void write(Chunk<? extends T> chunk) throws Exception;
```

要能从中断处接着跑，读取器还得实现 `ItemStream`（打开时取回位置，每次提交时保存位置）。步骤只认直接交给它的那个对象。

<!-- src: spring-batch-core/src/main/java/org/springframework/batch/core/step/item/ChunkOrientedStep.java:375-383 -->
```java
		if (this.itemReader instanceof ItemStream itemStream) {
			registerItemStream(itemStream);
		}
		if (this.itemWriter instanceof ItemStream itemStream) {
			registerItemStream(itemStream);
		}
		if (this.itemProcessor instanceof ItemStream itemStream) {
			registerItemStream(itemStream);
		}
```

所以：读取器外面包了一层自己的类或 lambda，里面那个的位置就**不会再被保存**。要么外层也实现 `ItemStream` 转给里面，要么用步骤构建器的 `stream(...)` 单独登记。写和处理器同理。

已有的业务对象不实现这些接口时，写一个 lambda 转一下（三个接口都是单方法接口），优先于按方法名反射调用。

## 写错了谁来拦

- 签名错：编译器拦。
- null 的意思用错：**没人拦**。读取器遇到坏行返回 null，步骤当作读完，以「成功」结束，后面的数据没处理。
- 处理器里写库或调外部：没人拦。开了容错、写抛的又是可跳过的异常时，会回滚后逐条重做，处理器默认再调一次；重试、重启也会让同一条再走一遍。
- 同一条数据读到两次：接口注释明说事务回滚后可能发生，要由写的一方兜住。
- 解析失败、读文件失败：抛异常，步骤失败。跳过多少条坏数据另看 [x7](../x7/README.md)。

## 照着写

### 规则

1. 读取器只有数据取完才返回 null；坏行、读失败抛异常。检查：文件中间放一条坏行，步骤状态是失败，不是完成。
2. 处理器返回 null 只用于「业务上就该丢掉」的数据，丢的时候记下是哪条、为什么；校验不过要追查的抛异常。检查：过滤数能和日志逐条对上。
3. 处理器只做计算和转换，不写库、不扣款、不发消息；对外的动作放在写里。检查：处理器同一条调两次，外部没有任何变化。
4. 写按一批来（批量语句），返回前落到目标上，不在对象里攒着；空批直接返回。检查：传空列表不报错、不发语句。
5. 写按业务键幂等；键相同内容不同要报错。检查：同一批写两次，行数不变；改了金额再写，抛错。
6. 装配时给步骤一个真实的事务管理器，业务写和作业进度在同一个事务里；做不到同一事务（写文件、调接口）就只靠规则 5。检查：批中间抛错，这一批一行都没留下。
7. 读取器能记位置；被包过一层时，位置接口一起转出去或单独登记。检查：跑到一半杀掉再启动，从上次提交处继续。
8. 读取器只在一个线程里用；处理器不在字段里存跨条状态。检查：类里没有可变字段参与判断。

### 骨架

示意，已编译；另用一个内存版 `main` 跑过：整批过滤、坏行失败后修好续跑、重跑已完成的文件、同流水号金额不同时整批回滚。没有在 Spring Batch 里跑。（Java 21）

<!-- skel -->
```java
import java.util.*;

interface ResumableReader<T> {
    void open(int done);                        // 规则 7：从已提交的位置接着读
    T read() throws Exception;                  // 规则 1：null 只表示数据取完了
    int position();
}
interface Processor<I, O> { O process(I item) throws Exception; }   // 规则 2：null 表示有意过滤
interface Writer<O> { void write(List<O> chunk) throws Exception; } // 规则 4：一次一批，可能是空批

record Entry(String serial, long fen) {}

// 内存版账库：业务行和读取位置在同一个事务里
final class Ledger {
    private Map<String, Long> rows = new HashMap<>();
    private Map<String, Integer> positions = new HashMap<>();

    void inTransaction(Callback work) throws Exception {
        var rowsBefore = new HashMap<>(rows);
        var positionsBefore = new HashMap<>(positions);
        try { work.run(); }
        catch (Exception | Error e) { rows = rowsBefore; positions = positionsBefore; throw e; }
    }
    interface Callback { void run() throws Exception; }

    void insert(Entry e) {
        Long old = rows.putIfAbsent(e.serial(), e.fen());   // 规则 5：按银行流水号幂等
        if (old != null && old != e.fen()) throw new IllegalStateException("同一流水号金额不同：" + e.serial());
    }
    int position(String key) { return positions.getOrDefault(key, 0); }
    void savePosition(String key, int position) { positions.put(key, position); }
    Map<String, Long> rows() { return Map.copyOf(rows); }
}

final class ChunkStep<I, O> {
    private final String key;
    private final ResumableReader<I> reader;
    private final Processor<I, O> processor;
    private final Writer<O> writer;
    private final Ledger ledger;
    private final int size;

    ChunkStep(String key, ResumableReader<I> reader, Processor<I, O> processor, Writer<O> writer, Ledger ledger, int size) {
        if (size <= 0) throw new IllegalArgumentException("批大小必须大于 0");
        this.key = key; this.reader = reader; this.processor = processor;
        this.writer = writer; this.ledger = ledger; this.size = size;
    }

    void run() throws Exception {
        reader.open(ledger.position(key));
        boolean end = false;
        while (!end) {
            List<I> items = new ArrayList<>();
            while (items.size() < size && !end) {       // 规则 8：读只在这一个线程里
                I item = reader.read();
                if (item == null) end = true; else items.add(item);
            }
            if (items.isEmpty()) return;
            List<O> out = new ArrayList<>();
            for (I item : items) {
                O result = processor.process(item);     // 抛错：本批作废，前面已提交的批保留
                if (result != null) out.add(result);
            }
            ledger.inTransaction(() -> {                // 规则 6：写和进度一起提交
                writer.write(out);
                ledger.savePosition(key, reader.position());
            });
        }
    }
}

final class LineReader implements ResumableReader<String> {
    private final List<String> lines;
    private int next;
    LineReader(List<String> lines) { this.lines = lines; }
    public void open(int done) { next = done; }
    public String read() { return next < lines.size() ? lines.get(next++) : null; }  // 规则 1
    public int position() { return next; }
}

// 行格式：流水号,金额分,状态
final class ToEntry implements Processor<String, Entry> {          // 规则 3：只算不写，不调外部
    public Entry process(String line) {
        String[] f = line.split(",", -1);
        if (f.length != 3 || f[0].isBlank()) throw new IllegalArgumentException("坏行：" + line);  // 规则 1、2
        if (f[2].equals("REVERSED")) {
            System.out.println("过滤冲正流水 " + f[0]);             // 规则 2：过滤要留原因
            return null;
        }
        if (!f[2].equals("OK")) throw new IllegalArgumentException("不认识的状态：" + line);
        return new Entry(f[0], Long.parseLong(f[1]));
    }
}

final class EntryWriter implements Writer<Entry> {
    private final Ledger ledger;
    EntryWriter(Ledger ledger) { this.ledger = ledger; }
    public void write(List<Entry> chunk) {
        if (chunk.isEmpty()) return;                    // 规则 4：整批被过滤时照样会调到
        chunk.forEach(ledger::insert);                  // 真库里换成一条批量语句
    }
}

final class StatementJob {
    static void post(String fileId, List<String> lines, Ledger ledger) throws Exception {
        var step = new ChunkStep<>("post:" + fileId, new LineReader(lines), new ToEntry(),
                new EntryWriter(ledger), ledger, 500);
        step.run();                                     // 失败就抛给调度方；修好后用同一个 fileId 重跑
    }
}
```

换到 Spring Batch：三个接口换成 `ItemReader` / `ItemProcessor` / `ItemWriter`（写的参数是 `Chunk`）；`ResumableReader` 换成 `ItemStreamReader`；`ChunkStep` 由步骤构建器给出，事务管理器要自己传（规则 6）。

### 边界情况

- 空输入或 null：空文件直接结束；空批在写里返回；坏行和空行抛错。
- 重复或重入：已完成的文件再跑，位置在末尾，什么也不做；同一流水号靠写幂等。
- 并发：同一个 fileId 同时跑两份，骨架没有处理，框架里靠作业实例拦，自己写时要加唯一约束或锁。
- 失败后结果不明：提交时断线，不知道成没成。重跑靠规则 5。
- 数量上限：一批 500 条在内存里；单条很大时调小。
- 长时间运行：位置按行数记，续跑期间文件不能增删行。修坏行只改那一行。

### 和规格卡不一样的地方

- 规格卡要求返回值是封闭的结果类型，不用异常控制流程。这里照本页：框架的接口就是「null 加异常」，另造一套结果类型接不进步骤。
- 规格卡要求空语义在引擎里只定义一处。框架做到了（读、处理各一个意思），两边一致；业务代码听规格卡，别在自己的包装层里另给 null 别的含义。
