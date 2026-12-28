# 写文件续写：先截掉多写的（AbstractFileItemWriter）

[← 返回](README.md) · [构形说明](../../../shapes/X15-recovery-and-reconcile.md) · [规格卡](../../../shapes/S53-progress-cursor-resume.md) · 实例 [`Z09-04`](cases/Z09-04.md)，部分（含 `Z12-08` XML 写端）

## 什么时候照它写

一边分批处理一边往文件里追加，文件不受数据库事务管。例子：给银行生成批量代发文件，写到一半进程死了；重启后文件里不能有重复行，也不能缺行。

别用的情况：整个文件很小、重跑便宜，直接删掉从头生成；写的是数据库，业务写和位置一个事务就够，见 [每块提交时存位置](S53-checkpoint-per-chunk.md)。读的一方怎么续，见 [按排序键续页](S53-resume-by-sort-key.md)。

## 框架固定的流程

每块提交前，把「提交后文件应有多长」存进步骤上下文：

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

这个长度包含还在事务缓冲里、没落到文件上的字节。缓冲在事务提交前才写进文件：

<!-- src: spring-batch-infrastructure/src/main/java/org/springframework/batch/infrastructure/item/support/AbstractFileItemWriter.java:405-411 -->
```java
			outputBufferedWriter.flush();
			long pos = fileChannel.position();
			if (transactional) {
				pos += ((TransactionAwareBufferedWriter) outputBufferedWriter).getBufferSize();
			}

			return pos;
```

所以进程死在「文件已写、事务没提交」之间时，文件比记下的长。重启打开时先查后截：

<!-- src: spring-batch-infrastructure/src/main/java/org/springframework/batch/infrastructure/item/support/AbstractFileItemWriter.java:554-559 -->
```java
			Assert.state(outputBufferedWriter != null, "Unable to initialize buffered writer");
			// in case of restarting reset position to last committed point
			if (restarted) {
				checkFileSize();
				truncate();
			}
```

<!-- src: spring-batch-infrastructure/src/main/java/org/springframework/batch/infrastructure/item/support/AbstractFileItemWriter.java:609-618 -->
```java
		private void checkFileSize() throws IOException {
			long size;

			outputBufferedWriter.flush();
			size = fileChannel.size();

			if (size < lastMarkedByteOffsetPosition) {
				throw new ItemStreamException("Current file size is smaller than size at last commit");
			}
		}
```

页眉只在「没有已提交位置」时写：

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

页尾写在 `close()` 里。步骤成功和失败都会走 `close()`：

<!-- src: spring-batch-infrastructure/src/main/java/org/springframework/batch/infrastructure/item/support/AbstractFileItemWriter.java:250-261 -->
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
				state.close();
```

所以失败那次留下的文件也可能带页尾。下次重启截断时去掉它。

XML 写端 `StaxEventItemWriter` 同一种写法：`update` 存位置（`:648`），重启时直接截到该位置（`setPosition`，`:909-916`）。它没有上面「文件比位置短就报错」这一步。

## 实现者写什么

- 子类实现 `doWrite`，把一块数据拼成文本；常用现成的 `FlatFileItemWriter`。
- 部件名、输出路径；可选页眉和页尾回调。
- 开关：`transactional`、`saveState`、`append`、`shouldDeleteIfExists`、`forceSync`。
- 写端要注册为步骤的流（`stream(...)`）。直接当 writer 传给构建器且它是 `ItemStream` 时会自动注册；外面包了一层自己的类就要手工注册。

## 写错了谁来拦

- 没 `open` 就写：抛 `WriterNotOpenException`。
- 文件比记下的位置短：抛 `ItemStreamException`（XML 写端没有）。
- 目标文件已存在且不许覆盖：第一次打开时抛错。
- 写端没注册成流：框架不会替你 `open`，写时抛 `WriterNotOpenException`。自己手工 `open` 的，位置没人存。
- `saveState=false`：重启时没有位置，按缺省删掉重建，而读端可能从中间续读。没人拦。
- 文件内容被改过但长度够：没人发现。

## 照着写

### 和页眉尾行那页合着用

又要续写不重复，又要头尾行交给外部：以本页骨架为底，[写页眉和汇总尾行](../x12/NEW-header-footer-callback.md) 的读回对账（那页规则 6）、字段校验（那页规则 7）和「临时文件没了不新建空文件」（那页规则 9）已经并进本页规则 10、11、9，不用再抄那页的骨架。两页做法不同的，听下表：

| 事项 | 听谁的和为什么 |
|---|---|
| 续页 | 本页，按主键。偏移在本批数据有增删时会漏或重 |
| 内容指纹、锁 | 本页。那页骨架没有 |
| 接口名 | 本页的 `PaySource`、`ProgressStore`。那页的 `Ledger.totals` 对应 `PaySource.totals`，`Marks` 对应 `ProgressStore` |
| 分隔符和行格式 | 按对方约定。换分隔符时，写出、校验、读回三处一起改 |

### 规则

1. 输出路径只由任务的标识参数决定（账期、批次号），续跑时是同一个文件；不带时间戳、执行号。检查：两次执行算出的路径相同。
2. 写端注册成流、`saveState` 开着，读端写端的开关一致。检查：中途杀进程续跑，行数等于源数据条数。（不在骨架里）
3. 位置只在事务提交时算数；内容先落到盘上再提交位置（框架里开 `forceSync`，保持 `transactional`）。检查：代码顺序是写文件、`force`、提交。
4. 续写前比长度，再比已提交部分的内容指纹：短了、内容变了报错停下，长了截掉。框架两种写端都不比指纹，XML 写端连长度也不比，要自己补。已生成、还没交付的，改名前长度和指纹要一字不差。检查：删掉文件尾几行、或改掉中间一个字节再续跑，任务失败；生成完、改名前改也一样。
5. 页眉只在已提交长度为 0 时写；页尾只在全部数据提交完之后写。不把页尾的存在当完成标志。检查：中途失败后的文件不被下游取走。
6. 页尾的笔数和金额合计随位置一起提交、续跑时读回，不用内存里的累加器。检查：续跑得到的页尾和一次跑完的相同。
7. 临时文件和锁放工作目录，正式文件放下游取数的目录，两个目录在同一个文件系统。页尾写完、记下生成完、对过账以后才改名过去；交付是单独一步，可重复执行。检查：取数目录里任何时刻只有完整文件。
8. 一个任务同一时刻一个执行者：锁放在单独的、从不改名的锁文件上，生成和改名都在锁里。同一进程里先在内存登记，再打开锁文件：别的线程持锁时 `tryLock` 抛 `OverlappingFileLockException`，不返回 `null`；后到的关掉自己的通道还会放掉前一个的锁（在 macOS 上试出，别的系统没试）。检查：同进程、另一个进程的第二个执行者都被拒，被拒之后锁还在第一个手里。
9. 进度记三种状态：生成中、已生成、已交付。交付过没有认这条记录，不认文件在不在；已交付的不再生成。改了名还没记上进程就没了：正式文件还在就补记；两处都没有就转人工，不重出。记着进度而临时文件没了，也转人工，不新建空文件重来。检查：取走正式文件再跑，不出新文件；写到一半删掉临时文件再跑，报错且不新建。
10. 改名前读回整个文件，笔数和金额同账上总数对，不过就不交付。账上总数另外算（比如批次表里定批时存的数），不能用写出时累的数，否则少取了数据发现不了。检查：账上多一笔，取数目录里没有文件。
11. 写进文件的字段按白名单校验，带分隔符或换行的拒绝；异常消息只带主键，不带账号。检查：账号含 `|` 时任务失败。
12. 存进度是带条件的更新：库里那一行还等于刚读到的旧值才写，否则停下（真库用 `where` 带旧值或版本号，看影响行数）。检查：中途让别人改掉那一行，本次报错，别人写的值还在。
13. 上游全部算完、本批范围和账上总数定死以后才开始导出；没定死时读到空页不等于结束。输出行只用定批时已经固定的数据算，手续费这类不按导出那一刻的费率现算，不然续跑前后两套口径。检查：没定批就启动，报错、不出文件；两次运行之间改费率，结果和一次跑完相同。

用框架时，页尾由 `close()` 写，规则 5、7、10 靠下游一步做到：步骤写临时名，后一步核对页尾和合计再改名。

### 骨架

示意，已编译，并用另写的内存版测试跑过（Java 21，macOS）：写文件中途、每批落盘后、进度提交后、页尾前后、改名前后逐个模拟进程中断，续跑结果和一次跑完逐字节相同；取走正式文件后重跑不重出；改了名没记上又被取走时报错转人工；账上总数对不上、账号含分隔符时不交付；文件被截短、已提交部分被改时报错，尾部多出的内容被截掉；另一个进程持着锁时第二个执行者被拒；生成完、改名前改掉账号时不交付；中途别人改了进度时报错、不盖掉；没定批时不导出；写到一半临时文件没了时报错、不新建；同进程另一个线程被拒，之后另一个进程仍拿不到锁。两个进程同时抢着跑、真实数据库、多机共享存储、断电没有跑。

| 段（类名） | 管哪几条规则 | 能不能省 |
|---|---|---|
| 几个 record、`State`、接口 `ProgressStore` 和 `PaySource` | 6、9、10、12、13 | 不能，接口接到自己的库上 |
| `MemoryProgressStore`、`Main` | 只为跑示例 | 接上真库后删 |
| `PayFileJob` 的构造器和 `run` | 1、7、8、9、11、13 | 不能 |
| `generate` 和它下面的 `append`、`digestOfPrefix`、`hex` | 3 到 6、9、11 | 不能；对方不要页眉尾行时删写它们的几行，封存那次的长度改用 `p.length()` |
| `verify` | 4、10 | 不能；没有页眉尾行时只删对它们的比较 |

<!-- skel -->
```java
import java.io.*;
import java.nio.ByteBuffer;
import java.nio.channels.*;
import java.nio.charset.StandardCharsets;
import java.nio.file.*;
import java.security.MessageDigest;
import java.util.*;
import java.util.concurrent.ConcurrentHashMap;

record Pay(long id, String account, long cents) {}
record Totals(long count, long cents) {}
enum State { WRITING, SEALED, PUBLISHED } // 生成中、已生成、已交付

// 规则 6：合计、长度、已提交那一段的指纹放在同一条进度记录里
record Progress(long lastId, long length, long count, long cents, String hash, State state) {}

interface ProgressStore {
    Progress load(String key); // 按任务键读一行；没有记录返回 new Progress(0, 0, 0, 0, "", State.WRITING)
    // 规则 12：比较和写必须是一步。首次是 insert（任务键唯一），之后是 update ... where 任务键和旧值（或版本号），影响 0 行就抛异常
    void save(String key, Progress old, Progress next);
}

final class MemoryProgressStore implements ProgressStore {
    private final Map<String, Progress> rows = new HashMap<>();
    public synchronized Progress load(String key) { return rows.getOrDefault(key, new Progress(0, 0, 0, 0, "", State.WRITING)); }
    public synchronized void save(String key, Progress old, Progress next) {
        if (!load(key).equals(old)) throw new IllegalStateException("进度被别人改过，停下: " + key);
        rows.put(key, next);
    }
}

interface PaySource {
    boolean fixed(String batchNo); // 规则 13：上游算完、范围和总数定死了没有（读批次表状态）
    // select ... where batch_no = ? and id > ? order by id limit ?；行里的值是定批时写下的，不现算
    List<Pay> after(String batchNo, long lastId, int size);
    Totals totals(String batchNo); // 账上总数，定批时存在批次表里，不从导出过程里算
}

final class PayFileJob {
    private static final Set<Path> ACTIVE = ConcurrentHashMap.newKeySet(); // 本进程正在做的任务
    private final PaySource source;
    private final ProgressStore store;
    private final Path work, outbox; // 下游只看得到 outbox

    PayFileJob(PaySource source, ProgressStore store, Path work, Path outbox) {
        // 规则 7：两个目录分开
        if (work.equals(outbox)) throw new IllegalArgumentException("工作目录和取数目录不能相同");
        this.source = source;
        this.store = store;
        this.work = work;
        this.outbox = outbox;
    }

    Path run(String batchNo) throws Exception {
        // 规则 11：批次号要进路径和页眉
        if (!batchNo.matches("[A-Za-z0-9_-]+")) throw new IllegalArgumentException("批次号非法");
        // 规则 1：路径只由批次号决定
        Path part = work.resolve("pay-" + batchNo + ".part");
        Path target = outbox.resolve("pay-" + batchNo + ".txt");
        // 规则 8：锁在单独的、从不改名的文件上，生成和改名都在锁里；同进程先在内存里挡住
        Path lockFile = work.toRealPath().resolve("pay-" + batchNo + ".lock");
        if (!ACTIVE.add(lockFile)) throw new IllegalStateException("本进程已经在写: " + batchNo);
        try (FileChannel lc = FileChannel.open(lockFile, StandardOpenOption.CREATE, StandardOpenOption.WRITE);
             FileLock lock = lc.tryLock()) {
            if (lock == null) throw new IllegalStateException("另一个进程在写: " + batchNo);
            if (store.load(batchNo).state() == State.WRITING) { // 拿到锁以后再读进度
                if (!source.fixed(batchNo)) throw new IllegalStateException("还没定批，不导出: " + batchNo); // 规则 13
                generate(batchNo, part);
            }
            Progress p = store.load(batchNo);
            // 规则 9：交付过的到此为止，文件在不在都不重做
            if (p.state() == State.PUBLISHED) return target;
            if (Files.exists(part)) {
                // 规则 10：对过账才交付
                verify(batchNo, part, p);
                // 规则 7：完整了才进取数目录
                Files.move(part, target, StandardCopyOption.ATOMIC_MOVE);
            } else if (!Files.exists(target)) {
                // 规则 9：分不清是被取走还是被删，不重出
                throw new IllegalStateException("已生成但两处都没有文件，转人工: " + batchNo);
            }
            store.save(batchNo, p, new Progress(p.lastId(), p.length(), p.count(), p.cents(), p.hash(), State.PUBLISHED));
        } finally {
            ACTIVE.remove(lockFile);
        }
        return target;
    }

    private void verify(String batchNo, Path part, Progress p) throws Exception {
        // 规则 4：生成完以后被改过（哪怕笔数金额没变）也不交付
        try (FileChannel ch = FileChannel.open(part)) {
            if (ch.size() != p.length() || !hex(digestOfPrefix(ch, p.length())).equals(p.hash()))
                throw new IllegalStateException("生成完以后文件变了，不交付: " + batchNo);
        }
        long count = 0, cents = 0;
        String first = null, last = "";
        try (BufferedReader in = Files.newBufferedReader(part)) { // 逐行读，大文件也放得下
            for (String line; (line = in.readLine()) != null; last = line) {
                if (first == null) first = line;
                if (!line.startsWith("D|")) continue;
                count++;
                cents = Math.addExact(cents, Long.parseLong(line.substring(line.lastIndexOf('|') + 1)));
            }
        }
        // 规则 10：页眉、明细、尾行都要和账上对得上
        Totals t = source.totals(batchNo);
        if (!("H|" + batchNo).equals(first) || count != t.count() || cents != t.cents()
                || !last.equals("T|" + count + "|" + cents))
            throw new IllegalStateException("和账上总数对不上，不交付: " + batchNo);
    }

    private void generate(String batchNo, Path part) throws Exception {
        Progress p = store.load(batchNo);
        if (p.length() > 0 && !Files.exists(part)) // 规则 9：不新建空文件重来，要拦在 CREATE 之前
            throw new IllegalStateException("有进度没有临时文件，转人工: " + batchNo);
        try (FileChannel ch = FileChannel.open(part, StandardOpenOption.CREATE,
                StandardOpenOption.READ, StandardOpenOption.WRITE)) {
            // 规则 4：短了、内容对不上都报错，长了截掉
            if (ch.size() < p.length())
                throw new IllegalStateException("文件短于已提交长度 " + p.length() + "，可能被改过: " + part);
            MessageDigest sha = digestOfPrefix(ch, p.length());
            if (p.length() > 0 && !hex(sha).equals(p.hash()))
                throw new IllegalStateException("已提交部分的内容变了: " + part);
            ch.truncate(p.length()).position(p.length());
            while (true) {
                List<Pay> batch = source.after(batchNo, p.lastId(), 100);
                if (batch.isEmpty()) break;
                StringBuilder text = new StringBuilder();
                // 规则 5：已提交长度为 0 才写页眉
                if (p.length() == 0) text.append("H|").append(batchNo).append('\n');
                long sum = 0;
                for (Pay pay : batch) {
                    // 规则 11：账号直接拼进行里，先校验
                    if (pay.account() == null || !pay.account().matches("[0-9A-Za-z-]+"))
                        throw new IllegalArgumentException("账号不能写进文件，id=" + pay.id());
                    text.append("D|").append(pay.id()).append('|').append(pay.account())
                        .append('|').append(pay.cents()).append('\n');
                    sum = Math.addExact(sum, pay.cents());
                }
                long length = append(ch, sha, text.toString());
                // 规则 3：内容落盘之后才提交位置
                Progress next = new Progress(batch.get(batch.size() - 1).id(), length,
                        p.count() + batch.size(), Math.addExact(p.cents(), sum), hex(sha), State.WRITING);
                store.save(batchNo, p, next);
                p = next;
            }
            // 规则 5：页尾只在数据全部提交后写
            String head = p.length() == 0 ? "H|" + batchNo + "\n" : "";
            long length = append(ch, sha, head + "T|" + p.count() + "|" + p.cents() + "\n");
            store.save(batchNo, p, new Progress(p.lastId(), length, p.count(), p.cents(), hex(sha), State.SEALED));
        }
    }

    private static long append(FileChannel ch, MessageDigest sha, String text) throws IOException {
        byte[] bytes = text.getBytes(StandardCharsets.UTF_8);
        ByteBuffer buf = ByteBuffer.wrap(bytes);
        while (buf.hasRemaining()) ch.write(buf);
        ch.force(true);
        sha.update(bytes);
        return ch.position(); // 按字节算，不按字符
    }

    private static MessageDigest digestOfPrefix(FileChannel ch, long length) throws Exception {
        MessageDigest sha = MessageDigest.getInstance("SHA-256");
        ByteBuffer buf = ByteBuffer.allocate(8192);
        for (long at = 0; at < length; at += buf.limit()) {
            buf.clear().limit((int) Math.min(8192, length - at));
            if (ch.read(buf, at) < 0) throw new EOFException();
            sha.update(buf.flip());
        }
        return sha;
    }

    private static String hex(MessageDigest sha) throws CloneNotSupportedException {
        return HexFormat.of().formatHex(((MessageDigest) sha.clone()).digest());
    }
}

class Main {
    public static void main(String[] args) throws Exception {
        List<Pay> all = List.of(new Pay(1, "6222-01", 500), new Pay(2, "6222-02", 700));
        PaySource source = new PaySource() {
            public boolean fixed(String batchNo) { return true; }
            public List<Pay> after(String batchNo, long lastId, int size) {
                return all.stream().filter(p -> p.id() > lastId).limit(size).toList();
            }
            public Totals totals(String batchNo) { return new Totals(2, 1200); }
        };
        Path root = Files.createTempDirectory("pay");
        Path work = Files.createDirectory(root.resolve("work")), outbox = Files.createDirectory(root.resolve("outbox"));
        Path out = new PayFileJob(source, new MemoryProgressStore(), work, outbox).run("B01");
        System.out.print(Files.readString(out));
    }
}
```

### 边界情况

- 没有任何记录：文件只有页眉和笔数为 0 的页尾。银行不收空文件时，业务里改成不生成。
- 重复或重入：记了已交付的直接返回路径，不看文件，文件可能已被取走。只记到已生成的，再跑补做对账和改名。
- 改了名、没记上已交付进程就没了：正式文件还在就补记。已被银行取走就报错转人工；人去银行查到收了，再把记录改成已交付；查实没收到，才能删掉这一批的进度重出。
- 对账不过：状态停在已生成，再跑还是不过。查清是账上错还是明细错；要重出，删掉这一批的进度和临时文件。只有没交付的批次能这样做；有进度没临时文件的，也是查实没交付过才删进度重出。
- 账号不合规：当批不写不提交，任务失败。改了源数据再跑，从上一批接着写。
- 并发：见规则 8。同一进程里用两个类加载器各装一份这个类，`ACTIVE` 挡不住。
- 上游解开定批重算：`fixed` 只在开始生成前查一次。中途或生成完以后数据改了、总数没变，会带着旧行照常交付。骨架没有处理：让解开和导出在批次表上互斥（导出前条件更新记「导出中」，记着就不许解开）；解开重算过的批次，删掉进度和临时文件从头导。
- 多机共享存储：文件锁跨机生不生效没核实。不生效时，规则 12 只保得住进度记录，挡不住另一个执行者截掉、写坏临时文件，改名以后它手里打开的还是交出去的那份。骨架没有处理，多机先换成库里的租约，每个执行者写自己的临时文件（接手时复制已提交那一段）。
- 提交结果不明：骨架没有处理。下次以读回的进度为准，长度对不上就截或报错。
- 写盘失败：异常抛出，进度不动，下次截掉半截内容。
- 改名成功与否：`ATOMIC_MOVE` 要求工作目录和取数目录在同一文件系统，不在时直接抛异常，不会退成复制（依 JDK 文档，没跑）。
- 断电：文件内容已 `force`；新建文件和改名的目录项是否落盘，骨架没有处理。
- 长时间运行：进度每批一行覆盖写；批大小固定为 100；续跑要把已提交部分读一遍算指纹。

### 和规格卡不一样的地方

对照 [S53 进度位点续做](../../../shapes/S53-progress-cursor-resume.md)。

- 卡要求按字节续写时加内容指纹，框架的两种写端没有这一步。听卡，骨架已补。
- 框架在 `close()` 里写页尾，骨架只在全部提交后写。交给外部的文件听本页（规则 5、7），理由：别人看到页尾就当完整。
- 提交结果不明，卡只许同一事务绑法、三个前提都成立的自己续（R13、硬规则 16），别的记 `UNKNOWN`。文件在事务之外，不在此列；骨架单机靠文件锁，以读回的进度为准截文件自己续，读之前也不换代，比卡松。这里照本页，理由：读回进度就是查证，文件按它对齐。多机部署听卡：进度比旧值已做（规则 12），租约和代次没做。
