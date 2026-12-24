# 等目录里的文件拷完了再处理（FileSystemWatcher）

[← 返回](README.md) · [规格卡](../../../shapes/S21-event-bits-single-consumer.md) · 实例 [`Z13-07`](cases/Z13-07.md)，部分

## 什么时候照它写

别人往一个目录里丢文件，要等文件完整了才能处理，处理过的不能再处理一遍。业务例子：合作方每天把对账文件拷进共享目录，拷完后逐个入账。

什么时候别用：只是内存里的东西被连着改、处理时读最新数据就行（价目缓存重建），改用[改动停下来了才处理一次](S21-quiet-period.md)。

**先选怎么判断「拷完」**，从可靠到不可靠：

| 办法 | 靠什么 | 可靠吗 |
|---|---|---|
| 对方拷完后最后放一个清单（`x.ok`：文件名、笔数） | 清单里的都到齐、笔数都对才处理 | 可靠，要和对方约定 |
| 对方先拷成临时名（`a.csv.tmp`），拷完改名 | 临时名一律不看 | 可靠，要约定；改名要在同一个盘上 |
| 大小和修改时间连着几次不变，再查文件末行笔数 | 猜，末行兜底 | 谈不成清单时用；文件自己要带笔数或校验和 |

**要整批齐了才做**（几个文件缺一个都不能开始）：

- **什么时候算齐**：对方最后放清单。没有清单只能看整个目录是否安静够久，两次拷贝隔得太久，一批会被拆成两批；下面骨架不做这种猜，没有清单就单个文件独立处理。
- **认领**：先把清单改名挪进处理目录的批次子目录（一步，只有一个实例挪得成），再照清单逐个挪。中途宕机，重启照清单补挪。
- **清单何时删**：文件全挪进批次目录后。之后目录里还剩什么就做什么。
- **入账**：一个文件一个文件地做，靠流水号防重复。只保证齐了才开始，**不保证整批全成或全败**；要那样得把整批放进一个事务（骨架没有处理）。

**为什么定时比快照，不用系统的文件事件**（通用经验，不出自框架源码）：拷贝中的文件一直在变，事件只说「又变了」，不说「拷完了」，照样要自己等；网络盘上别的机器写入常常收不到事件；事件太多时会丢。定时列目录只看现状，漏不掉，代价是晚一个间隔、文件很多时扫得慢。

## 框架固定的流程

单个监视线程先睡一段，拍一次目录快照，睡一个安静期，再拍，直到相邻两次一样；再和上次的基线比，有差别才通知。

<!-- src: module/spring-boot-devtools/src/main/java/org/springframework/boot/devtools/filewatch/FileSystemWatcher.java:261-274 -->
```java
private void scan() throws InterruptedException {
	Thread.sleep(this.pollInterval - this.quietPeriod);
	Map<File, DirectorySnapshot> previous;
	Map<File, DirectorySnapshot> current = this.directories;
	do {
		previous = current;
		current = getCurrentSnapshots();
		Thread.sleep(this.quietPeriod);
	}
	while (isDifferent(previous, current));
	if (isDifferent(this.directories, current)) {
		updateSnapshots(current.values());
	}
}
```

「一样」指每个文件的是否存在、大小、修改时间都相同（`FileSnapshot.equals`）。

通知前基线已经换成新的，监听者在监视线程上依次调用：

<!-- src: module/spring-boot-devtools/src/main/java/org/springframework/boot/devtools/filewatch/FileSystemWatcher.java:299-322 -->
```java
private void updateSnapshots(Collection<DirectorySnapshot> snapshots) {
	Map<File, DirectorySnapshot> updated = new LinkedHashMap<>();
	Set<ChangedFiles> changeSet = new LinkedHashSet<>();
	for (DirectorySnapshot snapshot : snapshots) {
		DirectorySnapshot previous = this.directories.get(snapshot.getDirectory());
		updated.put(snapshot.getDirectory(), snapshot);
		Assert.state(previous != null, "'previous' must not be null");
		ChangedFiles changedFiles = previous.getChangedFiles(snapshot, this.triggerFilter);
		if (!changedFiles.getFiles().isEmpty()) {
			changeSet.add(changedFiles);
		}
	}
	this.directories = updated;
	this.snapshotStateRepository.save(updated);
	if (!changeSet.isEmpty()) {
		fireListeners(Collections.unmodifiableSet(changeSet));
	}
}

private void fireListeners(Set<ChangedFiles> changeSet) {
	for (FileChangeListener listener : this.listeners) {
		listener.onChange(changeSet);
	}
}
```

自己写处理文件时有三处不能照搬：

- **比的是整个目录。** 有一个文件一直在变，整批都不通知，循环里也没有最长等待。自己写时靠清单认批，或按单个文件判断；等太久要告警。
- **基线只在内存里（默认），通知完就算看过了。** 自己写时用「文件挪走了没有」当记号，处理成功才挪进 `done/`。
- **回调没有包异常。** 自己写时逐个接住，别让一个坏文件停掉整个线程。

停机（`stopAfter`）是打断监视线程再无限期 `join`。自己写时不要直接打断正在处理的文件，`join` 要有期限。

## 实现者写什么

框架里只填「盯哪些目录」和「变了做什么」。两个时间在构造时给，并要求轮询间隔大于安静期：

<!-- src: module/spring-boot-devtools/src/main/java/org/springframework/boot/devtools/filewatch/FileSystemWatcher.java:91-94 -->
```java
Assert.isTrue(pollInterval.toMillis() > 0, "'pollInterval' must be positive");
Assert.isTrue(quietPeriod.toMillis() > 0, "'quietPeriod' must be positive");
Assert.isTrue(pollInterval.toMillis() > quietPeriod.toMillis(),
		"'pollInterval' must be greater than QuietPeriod");
```

它的默认值（1 秒轮询、0.4 秒安静期）是给编译输出用的。跨网络拷大文件，停顿几十秒很常见，安静期要按对方实际节奏配。

## 写错了谁来拦

- 间隔或安静期配错，构造时抛异常；启动后再加目录或监听者抛 `IllegalStateException`。
- 安静期太短、读到半个文件：没有东西会拦。业务上认领**之前**用文件尾的笔数、合计或校验和查一遍。
- 处理函数不能重做：没有东西会拦，重启后重复入账。

## 照着写

### 规则

1. 能谈就让对方最后放清单，或先拷成临时名再改名；临时名、隐藏文件不当数据。检查：放一个 `.tmp` 文件，多久都不处理。
2. **先查齐不齐，再认领。** 有清单：清单写完整、列的文件都在且笔数对。没有清单：大小和修改时间连着几次不变，再读末行校验。不齐就留在收件目录接着等，不算失败、不耗重试次数。检查：写一半停住很久，文件还在 `inbox/`，没有入账，补齐后照常处理一次。
3. 在收件目录里超过上限（按对方节奏定，例如几小时）：只告警，文件留着；别的照常处理。检查：超过上限，日志有告警，文件还在。
4. 用一次改名认领。整批先挪清单，再逐个挪文件，全挪完才删清单。检查：挪到一半杀进程，重启后每个文件恰好做完一次；两个实例扫同一目录，一批只归一个。
5. 处理必须能重做，没做完要抛异常，不许正常返回；上次没做完的先做。检查：处理到一半杀进程，重启后结果和一次做完相同。
6. 每个实例有自己的 `processing/<实例名>/`，实例名重启后不变、同时不重复。检查：同一进程里、另一个进程里用重复的名字启动，都失败并说清是重名。
7. 失败次数落在盘上，到上限挪进 `failed/` 并记错误日志；一个文件出错不停线程。检查：让处理抛 `Error`，三次后进 `failed/`，别的照常处理。
8. 停机不再认领新的，手上这个做完，有期限；到期打断，文件留在 `processing/`，下次启动先做它。检查：处理中停机，目录里没有丢文件。

### 骨架

示意，已编译，用真实临时目录跑过，含整批挪到一半强杀后重启（Java 21）。

<!-- skel -->
```java
import java.io.IOException; import java.nio.channels.FileChannel; import java.nio.file.*; import java.time.Duration; import java.util.*; import java.util.concurrent.*;
/** count：末行笔数对得上就返回笔数，没拷完返回 -1，只读不写。handle：必须能重做，没做完就抛异常。 */
interface FileHandler { int count(Path file) throws Exception; void handle(Path file) throws Exception; }
final class DirectoryInbox {
    private static final System.Logger LOG = System.getLogger("dir-inbox");
    private static final Set<Path> HELD = ConcurrentHashMap.newKeySet();    // 本进程里已占用的处理目录
    private record Seen(long size, long modified, int same, long first, boolean warned) {}
    private final Path inbox, mine, done, failed;
    private final Duration poll, maxWait; private final int stableScans, maxAttempts;
    private final boolean manifest;                    // true：对方最后放清单 *.ok；false：单个文件独立处理
    private final FileHandler handler;
    private final Map<Path, Seen> seen = new HashMap<>();
    private final Map<Path, String> reported = new HashMap<>();    // 同一个错只记一次
    private final FileChannel lock;                    // 用字段拿着：通道被回收，锁就没了
    private final CountDownLatch stopping = new CountDownLatch(1);
    private final Thread worker = new Thread(this::run, "dir-inbox");
    DirectoryInbox(Path root, String instance, Duration poll, int stableScans, Duration maxWait, int maxAttempts, boolean manifest, FileHandler handler) throws IOException {
        if (poll.toMillis() < 1 || stableScans < 2 || maxAttempts < 1 || !instance.matches("[\\w-]+") || maxWait.compareTo(poll.multipliedBy(stableScans)) <= 0) throw new IllegalArgumentException("间隔、次数、实例名或最长等待不对");
        inbox = root.resolve("inbox");
        if (!Files.isDirectory(inbox)) throw new IOException("收件目录不存在：" + inbox);    // 盘没挂上要报错
        mine = Files.createDirectories(root.resolve("processing").resolve(instance)).toRealPath();
        done = Files.createDirectories(root.resolve("done")); failed = Files.createDirectories(root.resolve("failed"));
        for (Path d : List.of(mine, done, failed)) if (!Files.getFileStore(d).equals(Files.getFileStore(inbox))) throw new IOException("和收件目录不在一个盘上：" + d);    // 改名挪文件要求同一个盘
        // 规则 6：先查本进程。同进程再开一个通道去 tryLock 会抛 OverlappingFileLockException，关掉它还可能把先前的锁一起放了
        if (!HELD.add(mine)) throw new IOException("实例名重复（本进程里已经起过）：" + instance);
        lock = FileChannel.open(mine.resolve(".lock"), StandardOpenOption.CREATE, StandardOpenOption.WRITE);
        if (lock.tryLock() == null) { lock.close(); HELD.remove(mine); throw new IOException("实例名重复（另一个进程占着）：" + instance); }
        this.poll = poll; this.stableScans = stableScans; this.maxWait = maxWait; this.maxAttempts = maxAttempts; this.manifest = manifest; this.handler = Objects.requireNonNull(handler);
        worker.setDaemon(true); LOG.log(System.Logger.Level.INFO, instance + (manifest ? " 按清单整批处理" : " 单个文件处理，靠安静期加末行校验"));
    }
    void start() { worker.start(); }   private boolean stopped() { return stopping.getCount() == 0; }
    private void run() {
        try { do {
                try { round(); } catch (Exception e) { LOG.log(System.Logger.Level.ERROR, "本轮扫描出错", e); }    // 规则 7：盘暂时读不了，下一轮再来
            } while (!stopping.await(poll.toNanos(), TimeUnit.NANOSECONDS)); }
        catch (InterruptedException e) { Thread.currentThread().interrupt(); }
        finally { try { lock.close(); HELD.remove(mine); } catch (IOException e) { LOG.log(System.Logger.Level.WARNING, "放锁失败", e); } } }
    private void round() throws IOException {
        List<Path> batches = list(mine, true), files = list(inbox, false);
        seen.keySet().retainAll(files); files.forEach(this::watch); reported.keySet().removeIf(p -> !files.contains(p) && !batches.contains(p));
        for (Path batch : batches) { if (stopped()) return;    // 规则 5：上次没做完的批次先做
            try { resume(batch); reported.remove(batch); } catch (Throwable e) { report(batch, e); } }
        for (Path f : files) { if (stopped()) return;  // 规则 8：停了不再认领
            try { if ((!manifest || f.toString().endsWith(".ok")) && ready(f) && !stopped()) resume(claim(f)); }
            catch (Throwable e) { report(f, e); } }    // 规则 7：不挡后面的
    }
    private void report(Path p, Throwable e) {
        if (!e.toString().equals(reported.put(p, e.toString()))) LOG.log(System.Logger.Level.ERROR, "先跳过，之后每轮再试：" + p, e);
    }
    private void watch(Path f) {
        Seen old = seen.get(f);
        long now = System.nanoTime(), size = f.toFile().length(), modified = f.toFile().lastModified();
        int same = old != null && old.size == size && old.modified == modified ? old.same + 1 : 0; long first = old == null ? now : old.first;
        boolean late = now - first >= maxWait.toNanos();
        if (late && !old.warned) LOG.log(System.Logger.Level.WARNING, "在收件目录里等太久了：" + f);    // 规则 3：只告警
        seen.put(f, new Seen(size, modified, same, first, late));
    }
    private boolean ready(Path f) throws Exception {
        if (manifest) {                                // 规则 2：清单里的文件到齐、笔数都对，才认这一批
            List<String[]> members = members(f);
            for (String[] m : members) if (!Files.isRegularFile(inbox.resolve(m[0]), LinkOption.NOFOLLOW_LINKS) || handler.count(inbox.resolve(m[0])) != Integer.parseInt(m[1])) return false;
            return !members.isEmpty();
        }
        Seen s = seen.get(f);                          // 规则 2：先稳定，再查末行，查完再看一眼没变
        return s.same >= stableScans && handler.count(f) >= 0 && f.toFile().length() == s.size && f.toFile().lastModified() == s.modified;
    }
    private static List<String[]> members(Path list) throws IOException {    // 清单每行“文件名,笔数”，末行“END,<行数>”；清单自己没写完返回空。
        List<String> lines = Files.readAllLines(list);
        if (lines.isEmpty() || !lines.getLast().equals("END," + (lines.size() - 1))) return List.of();
        var members = lines.subList(0, lines.size() - 1).stream().map(l -> l.split(",")).toList();
        for (String[] m : members) if (m.length != 2 || !m[1].matches("\\d{1,9}") || !m[0].matches("(?!\\.)(?!.*\\.(tmp|part|ok)$)[^/\\\\]+")) throw new IOException("清单内容不对：" + list);
        return members;
    }
    private Path claim(Path f) throws IOException {    // 规则 4：一次改名认领；两个实例只有一个挪得成
        Path batch = Files.createTempDirectory(mine, "batch-"); Files.move(f, batch.resolve(manifest ? ".members" : f.getFileName().toString()), StandardCopyOption.ATOMIC_MOVE); return batch;
    }
    private void resume(Path batch) throws IOException {
        Path members = batch.resolve(".members");
        if (Files.exists(members)) {                   // 规则 4：照清单补挪，挪到一半宕机重启接着挪
            var listed = members(members);
            if (listed.isEmpty()) throw new IOException("认领到的清单不完整，要人工处理：" + members);
            for (String[] m : listed) {
                Path from = inbox.resolve(m[0]), to = batch.resolve(m[0]);
                if (!Files.exists(to) && Files.exists(from)) Files.move(from, to, StandardCopyOption.ATOMIC_MOVE);
                if (!Files.exists(to)) throw new IOException("清单里的文件不见了，整批先不做：" + from);
            }
            Files.delete(members);                     // 全挪完才删清单，之后只看批次目录里还剩什么
        }
        for (Path file : list(batch, false)) { if (stopped()) return; process(file); }
        if (list(batch, false).isEmpty()) Files.delete(batch);
    }
    private void process(Path file) throws IOException {
        Path tries = file.resolveSibling("." + file.getFileName() + ".tries");
        int n = Files.exists(tries) ? Integer.parseInt(Files.readString(tries).trim()) : 0;
        if (n >= maxAttempts) { finish(file, failed, tries); return; }    // 规则 7：连进程一起带崩的也算数
        count(tries, n + 1);
        try { handler.handle(file); }
        catch (Throwable e) {
            Thread.interrupted(); LOG.log(System.Logger.Level.ERROR, "处理失败（第 " + (n + 1) + " 次）：" + file, e);
            if (stopped()) count(tries, n);                                 // 停机打断的不算次数
            else if (n + 1 >= maxAttempts) finish(file, failed, tries);     // 规则 7
            return;
        } finally { Thread.interrupted(); }            // 清掉处理函数留下的中断标记
        finish(file, done, tries);
    }
    private void count(Path tries, int n) throws IOException {    // 写临时文件再改名：强杀也不会留下半个计数
        Path tmp = tries.resolveSibling(tries.getFileName() + ".new");
        Files.writeString(tmp, Integer.toString(n)); Files.move(tmp, tries, StandardCopyOption.ATOMIC_MOVE);
    }
    private void finish(Path file, Path dir, Path tries) throws IOException {
        if (dir == failed) LOG.log(System.Logger.Level.ERROR, "放弃，要人工处理：" + file);
        Files.deleteIfExists(tries); Files.move(file, dir.resolve(UUID.randomUUID() + "-" + file.getFileName()), StandardCopyOption.ATOMIC_MOVE);
    }
    private static List<Path> list(Path dir, boolean dirs) throws IOException {
        try (var s = Files.list(dir)) {                // 规则 1：隐藏文件、临时名都不算
            return s.filter(p -> dirs ? Files.isDirectory(p) : Files.isRegularFile(p, LinkOption.NOFOLLOW_LINKS)).filter(p -> !p.getFileName().toString().matches("\\..*|.*\\.(tmp|part)")).sorted().toList();
        }
    }
    boolean stop(Duration timeout) {    // 规则 8：等手上这一个做完；到期打断并返回 false，文件留在 processing。
        stopping.countDown();
        try { if (worker.join(timeout)) return true; worker.interrupt(); worker.join(Duration.ofSeconds(1)); }
        catch (InterruptedException e) { worker.interrupt(); Thread.currentThread().interrupt(); }
        LOG.log(System.Logger.Level.WARNING, "停机超时，没做完的留在 " + mine); return false;
    }
}
/** 入账：按业务流水号去重，去重记录和记账在同一个事务里。 */
interface Ledger { void insertIfAbsent(String txnId, String line); }
final class ReconcileApp {   // 装配和调用方
    static DirectoryInbox start(Path root, String instance, Ledger ledger) throws IOException {
        var handler = new FileHandler() {
            public int count(Path file) throws IOException {       // 和对方约定末行写 END,<笔数>
                var lines = Files.readAllLines(file); return !lines.isEmpty() && lines.getLast().equals("END," + (lines.size() - 1)) ? lines.size() - 1 : -1;
            }
            public void handle(Path file) throws Exception {
                int n = count(file); if (n < 0) throw new IllegalStateException("笔数对不上");
                for (String line : Files.readAllLines(file).subList(0, n)) {
                    if (Thread.currentThread().isInterrupted()) throw new InterruptedException("没做完");
                    ledger.insertIfAbsent(line.split(",")[0], line);    // 规则 5：重做不重复入账
                }
            }
        };
        var box = new DirectoryInbox(root, instance, Duration.ofSeconds(5), 6, Duration.ofHours(4), 3, true, handler);    // 对方不给清单就传 false
        box.start(); Runtime.getRuntime().addShutdownHook(new Thread(() -> box.stop(Duration.ofSeconds(20)))); return box;
    }
}
```

### 边界情况

- 空文件、没有末行的文件：算没拷完，留在收件目录，超过上限告警。目录不存在：启动失败。
- 处理期间来新文件、清单比文件先到：下一轮补上。同名文件再来：另起一个批次目录，`done/` 里加随机前缀，不覆盖。
- 清单格式错（笔数不是非负整数；文件名带 `/`、`\`，以点开头，以 `.tmp` `.part` `.ok` 结尾）、末行校验抛异常（如编码坏、汉字刚写一半）：留在原处，每轮重试，同一个错只记一次，不挡别的。软链接不当数据。清单没列到的文件一直留着，超过上限告警。
- 清单里的文件一直不来：清单留着，超过上限告警一次（重启后再告一次）。认领后发现缺文件（被人删了、被另一份清单拿走）：整批停在 `processing/` 不做，记一次错误；把文件放回 `inbox/` 就接着做。
- 两个实例：清单（或单个文件）的改名只有一个成功。两份清单列了同一个文件：骨架没有处理。某个实例永久下线：用同一个名字起一个顶上；人工挪回时，清单模式下要连清单一起补。
- 同一进程重名：先查进程内的表。直接第二次 `tryLock` 抛的是 `OverlappingFileLockException`，不返回 null。
- 网络盘：改名、文件锁、修改时间的保证随盘而异，上线前实测。收件和归档目录要在同一个盘上，启动时查。
- 查完笔数、挪走之后对方又接着写（不守约定）：改名不会打断写入。处理时再查一次笔数，对不上按失败算。
- 目录暂时读不到：列目录抛异常，本轮作罢、下一轮再来，不会当成没有文件。
- 停机超时：只能发中断，再等 1 秒；处理函数不理就杀不掉。被强杀的那次已经记进失败次数。
- 处理很慢或卡死：扫描和处理在同一个线程，新文件全部排队；处理函数要自己限时。文件数没有上限，每轮对稳定而没齐的文件都重读一遍。

### 和规格卡不一样的地方

- 规格卡要求生产者登记事件并唤醒消费者。这里对方只会丢文件，改用定时扫。这里照本页。
- 规格卡停机要「排空」。这里不处理完剩下的：它们已经在盘上，丢不了。丢得起、能补回的事到期可以打断；丢不起的先落地再做，本页就是后者。这里照本页。
- 「做到一半重启」：改自己库的，照[对方的通知：重发只办一次](../../own/x8/NEW-callback-inbox.md)里「去重记录和业务改动同一个事务」；处理时要调外部系统（打款）的，照[意图日志与重放](../../own/x15/S33-bank-payout.md)。

失败次数有限（规则 7）是因为坏文件重试多少次都一样。靠记号一直重做直到成功的写法（S34）适合会自己恢复的故障；入账库长时间不可用时，把次数调大或修好后从 `failed/` 挪回来。
