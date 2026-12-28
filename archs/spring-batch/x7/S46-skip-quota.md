# 坏几条先记下跳过，超过额度才算失败（SkipPolicy）

[← 返回](README.md) · [规格卡](../../../shapes/S46-dead-letter.md) · 实例 [`Z07-07`](cases/Z07-07.md)，部分；同组 [`Z13-04`](cases/Z13-04.md)，部分、[`Z12-04`](cases/Z12-04.md)，部分 · [直接看「照着写」](#照着写)

属于 [S46 死信转存](../../../shapes/S46-dead-letter.md) 里「坏件额度」那一半：累计坏几条该停、坏的那条记到哪。存原件、重投、放弃那一半见 [S46 死信](../../spring-cloud/x7/S46-dead-letter.md)。整块写失败后怎么拆、扫描到一半停了怎么接，见 [逐条重做找坏件](../x15/S53-scan-for-bad-item.md)。偶尔的死锁、超时怎么原地再试，见 [逐项重试](S44-retry-then-skip.md)。

## 什么时候照它写

一大批数据里个别条是坏的，不能因为一条让整个任务白跑；但坏得太多说明文件或上游出了问题，必须停。业务例子：对账文件 10 万行入账，格式错的行记下跳过，超过 20 行整步失败。
什么时候别用：整个任务要么全成要么全不成（代发总额要对平）。不知道整块写失败是哪一条引起的，还要配上 [逐条重做找坏件](../x15/S53-scan-for-bad-item.md)。

## 框架固定的流程

读、处理某一条最终失败时，步骤带着累计跳过数问 `SkipPolicy`。答是就通知监听器、计数、做下一条；答否就让步骤失败。处理阶段：

<!-- src: spring-batch-core/src/main/java/org/springframework/batch/core/step/item/ChunkOrientedStep.java:1034-1043 -->
```java
private void doSkipInProcess(I item, RetryException retryException, StepContribution contribution) {
	Throwable cause = retryException.getCause();
	if (this.skipPolicy.shouldSkip(cause, contribution.getStepSkipCount())) {
		this.compositeSkipListener.onSkipInProcess(item, retryException.getCause());
		contribution.incrementProcessSkipCount();
	}
	else {
		throw new NonSkippableProcessException("Skip policy rejected skipping item", cause);
	}
}
```

默认策略：先判异常能不能跳，再判额度。恰好 `skipLimit` 条放行，下一条抛 `SkipLimitExceededException`。判类型时顺着 cause 链找，任何一层对上就算。

<!-- src: spring-batch-core/src/main/java/org/springframework/batch/core/step/skip/LimitCheckingExceptionHierarchySkipPolicy.java:41-66 -->
```java
public boolean shouldSkip(Throwable t, long skipCount) throws SkipLimitExceededException {
	boolean skippable = isSkippable(t);
	if (skipCount < 0) {
		return skippable;
	}
	if (!skippable) {
		return false;
	}
	if (skipCount >= this.skipLimit) {
		throw new SkipLimitExceededException(this.skipLimit, t);
	}
	return true;
}

private boolean isSkippable(Throwable t) {
	Throwable current = t;
	while (current != null) {
		for (Class<? extends Throwable> skippableException : this.skippableExceptions) {
			if (skippableException.isInstance(current)) {
				return true;
			}
		}
		current = current.getCause();
	}
	return false;
}
```

额度按一次步骤执行累计：读、处理、写三处的跳过数加在一起。任务失败后重跑是新的步骤执行，从 0 数起。

老式的重复模板（非本步骤）另有按异常类别的额度：吞掉这次异常做下一件，超过该类额度才抛；没配到的类别额度是 0。失败那件不重做，也不单独记下。

<!-- src: spring-batch-infrastructure/src/main/java/org/springframework/batch/infrastructure/repeat/exception/RethrowOnThresholdExceptionHandler.java:76-88 -->
```java
public void handleException(RepeatContext context, Throwable throwable) throws Throwable {

	IntegerHolder key = exceptionClassifier.classify(throwable);

	RepeatContextCounter counter = getCounter(context, key);
	counter.increment();
	int count = counter.getCount();
	int threshold = key.getValue();
	if (count > threshold) {
		throw throwable;
	}

}
```

批量发邮件是第三种：部分失败时逐封交给 `MailErrorHandler`，它正常返回就算这一块写成功。框架不计数。缺省实现在第一封就抛。

<!-- src: spring-batch-infrastructure/src/main/java/org/springframework/batch/infrastructure/item/mail/SimpleMailMessageItemWriter.java:83-91 -->
```java
try {
	mailSender.send(chunk.getItems().toArray(new SimpleMailMessage[0]));
}
catch (MailSendException e) {
	Map<Object, Exception> failedMessages = e.getFailedMessages();
	for (Entry<Object, Exception> entry : failedMessages.entrySet()) {
		mailErrorHandler.handle((SimpleMailMessage) entry.getKey(), entry.getValue());
	}
}
```

## 实现者写什么

能跳的异常和额度，交给步骤装配器；装配器在没给 `skipPolicy` 时这样拼：

<!-- src: spring-batch-core/src/main/java/org/springframework/batch/core/step/builder/ChunkOrientedStepBuilder.java:474-483 -->
```java
if (this.skipPolicy == null) {
	if (!this.skippableExceptions.isEmpty() || this.skipLimit > 0) {
		this.skipPolicy = new LimitCheckingExceptionHierarchySkipPolicy(this.skippableExceptions,
				this.skipLimit);
	}
	else {
		this.skipPolicy = new NeverSkipItemSkipPolicy();
	}
}
chunkOrientedStep.setSkipPolicy(this.skipPolicy);
```

`skipLimit` 缺省是 10，能跳的异常缺省是空的。给了 `skipPolicy`，`skip()` 和 `skipLimit()` 就不起作用。要「除了某几类都能跳」或按比例算额度，自己实现 `shouldSkip`；它会收到 `skipCount = -1`，意思是只问类型。

记录跳过的条目用 `SkipListener`：`onSkipInRead` 只给异常，`onSkipInProcess`、`onSkipInWrite` 给条目和异常。

## 写错了谁来拦

`skipLimit` 不是正数当场断言（需求是一条都不许坏时，不配 `skip`）。超额运行时抛异常。下面这些没人拦：

- 没调 `faultTolerant()`，跳过配置不起作用，第一条坏数据就让步骤失败。
- `onSkipInRead`、`onSkipInProcess` 在块事务里调用，块回滚时监听器写的库记录一起没了（`SkipListener` 的注释写明）；处理阶段跳掉的条目本次执行里不会再重做，也就不会再通知。
- `onSkipInWrite` 在单条事务里调用，这个事务紧接着回滚。
- 超额的那一条抛在通知跳过监听器之前，`SkipListener` 收不到它。
- `skip(Exception.class)` 会把数据库断连、空指针都当坏数据跳掉。

## 照着写

### 和逐条重做找坏件合着用

按块写库时（一块一个事务，整块失败了再找坏的那笔），两页一起看。下文的「任务」指整个文件，「块」指一次提交的那些行；批次号是整个任务的编号。

- **以 [逐条重做找坏件](../x15/S53-scan-for-bad-item.md) 的骨架为底**，不要在本页骨架外面套分块。本页骨架一行一个事务，没有块，也没有位置。
- 本页取规则 1 到 7、9 到 13。
- **解析坏和写入坏按行号从小到大记和数。** 不能先把一块全解析完、把解析坏的记了，再整块写：后面的坏行会先占额度，停得比应该的早。碰到解析坏的行，先把它前面的好行提交掉。写法见那一页规则 15。
- 名字两页一套：`BadData`、`QuotaExceeded`、`SkipStore.existing/save`、`SkipRecord`、`Entry`、`Ledger`，批次号是 `部件名-账期@内容指纹`。只有 `Ledger.post` 不同：那一页一次收一块。
- 认不出的错两页一个说法，就是本页规则 1。整块写的那一次不算进次数。
- 记录要不要独立提交：本页规则 3 说的「业务事务」指失败的那笔写入事务，它回滚了记录也要在。合用时记录和推位置在同一个事务里（那一页规则 4）。
- 说法不一样时：提交结果不明听那一页规则 11（钉住，不重试）。本页单用时按认不出的错重试，靠流水号幂等；有了进度位置就不能这样，不知道提交没有就不能接着推。

### 规则

1. 错分三类。确定做不成的（这一条数据本身有问题）不重试，直接记下；配置错、没权限、程序错、下游整个不可用，一出现就整步停，不记也不占额度，这类优先；认不出的按暂时的处理，试够总次数再记下、占额度。检查：坏行只处理一次；认不出的错正好试够次数；抛配置错误，记录 0 条。
2. 额度显式给值，启动时校验；本任务坏件数等于额度放行，超过才停。0 表示一条都不许坏。检查：额度 2 时，2 条坏的跑完，3 条坏的失败。
3. 每条被挪走的（含让它超额的那条）都留记录：批次号、行号、原文、异常类名、固定说明、次数、时间、状态、版本。记录独立提交，不随业务事务回滚。检查：让入账事务回滚，记录还在。
4. 记录编号是批次号加行号，批次号带文件内容指纹。同一编号再写不新增、不改状态；原文和记录里的不一样，当场报错。检查：同一文件跑两次，记录条数不变；换了内容是新批次号。
5. 坏件数按任务（批次号）从记录里数，跨重跑算数，已重投的不算，待处理、重投中、已放弃都算。记一条和数一次是一步：同一事务，先锁任务那一行。检查：两个线程在只剩一个名额时同时记坏件，必有一个失败。
6. 记录写不下去就让整步失败，不许没记就跳。检查：让存记录抛错，任务失败。
7. 超额停下时抛专门的异常，带批次号和条数。已入账的保留，所以入账按行里自带的业务流水号幂等，不能用批次号加行号（改好的文件批次号会变）。检查：改一行坏数据后整个文件重跑，原来的好行不重复入账。
8. 用本框架时：`faultTolerant()` 加自己的 `SkipPolicy`，要停的几类答否，`skipCount` 为 -1 时只按类型答；认不出的配重试。框架的计数重跑清零、超额那条不通知监听器，所以 `skipLimit` 只当兜底（给得比任务额度大），任务的数在监听器里自己记、自己数（`REQUIRES_NEW`），超了抛异常；处理器先查记录表，已有记录的过额度后返回 `null`。读、处理阶段超过兜底上限的那条在 `onReadError`、`onProcessError` 里另记。额度要精确时不配 `taskExecutor`。整块写失败后的逐条扫描框架不重试，见 [逐条重做找坏件](../x15/S53-scan-for-bad-item.md) 规则 8。（不在骨架里）
9. 重跑时碰到已有记录的行，不再处理：先过额度，过了才算确认、往下走。要补做走重投。检查：超额后原样重跑仍然失败；重投成功一条后能过。
10. 生效额度是 `min(额度, 文件总行数 − 1)`。取小是因为一行都没做成的任务不能报成功：额度 100、文件只有 80 行、上游换了列顺序全坏，不取小就报成功，一笔没入账。只有整个文件全坏才会比需求说的「超过 N 条才停」早停（额度 50、30 行全坏时在第 30 行停），别的情况完全一样，可以照这句话跟需求方解释。检查：额度 100、文件 2 行全坏，整步失败。
11. 有行进了记录、整步停下都要告警；说明和告警里不放账号和原文。检查：跑完带坏行，告警出口收到一条。
12. 停机中断不算失败：不记，原样抛出。检查：处理中中断线程，记录 0 条。
13. 文件里同一个流水号出现两次，第二次起按坏件记，除非业务说重复行是正常的。开跑前把整份扫一遍认出来，不能靠入账时的唯一约束：内容一样的会当成自己重做放过。检查：两行完全相同，入账一次，记录 1 条。

### 骨架

示意，已编译；另写 `main` 用内存实现跑过：额度恰好用完、超额停下、原样重跑、重投一条后重跑、改好文件换批次号重跑、两个线程抢最后一个名额（跑 2000 轮）、同一编号换原文、认不出的错重试、配置错、下游不可用、中断、存记录抛错、整个文件全坏、额度为 0、两行相同（Java 21）。没有接真的数据库。

各段能不能省（和逐条重做找坏件合着用时，本页骨架整个不抄）：

| 段（类名） | 管哪几条规则 | 能不能省 |
|---|---|---|
| `BadData`、`QuotaExceeded`、`Rules` | 1、2、12 | 不能 |
| `SkipRecord`、`State`、`SkipStore` | 3 到 6 | 不能，接到自己的库 |
| `Entry`、`Ledger`、`ReconImport.parse` | 7 | 换成自己的记录、写入口和解析 |
| `ReconImport` 的 `run`、`one`、`check`、`pause` | 1、3、6、7、9、10、12 | 不能 |
| `ReconImport.repeatedLines` | 13 | 业务说重复行是正常的才省 |
| `ReconJob` | 4、11 | 已有装配处时省。照样要做：任务号带内容指纹、有坏行和停下时告警 |

<!-- skel -->
```java
import java.nio.charset.StandardCharsets;
import java.security.*;
import java.time.*;
import java.util.*;
import java.util.function.Consumer;

/** 这一条数据本身有问题。message 只放自己写的固定话，不带账号、原文。 */
class BadData extends RuntimeException { BadData(String message) { super(message); } }

class QuotaExceeded extends RuntimeException {
    QuotaExceeded(String batch, int bad, int limit, Throwable last) { super("任务 " + batch + " 坏行 " + bad + " 条，超过额度 " + limit, last); }
}

record Rules(Set<Class<? extends Throwable>> permanent, Set<Class<? extends Throwable>> stop, int attempts, Duration delay, int limit) {
    Rules {                                                     // 规则 2：启动时校验
        if (limit < 0 || attempts < 1 || delay.isNegative() || permanent.isEmpty() || stop.isEmpty()) throw new IllegalArgumentException("配置不合法");
        if (permanent.stream().anyMatch(c -> c.isAssignableFrom(RuntimeException.class))) throw new IllegalArgumentException("确定做不成的名单过宽");
    }
    static boolean matches(Set<Class<? extends Throwable>> types, Throwable error) { // 整条 cause 链查
        for (Throwable t = error; t != null; t = t.getCause()) {
            for (Class<?> c : types) if (c.isInstance(t)) return true;
        }
        return false;
    }
}

enum State { PENDING, REPLAYING, REPLAYED, DISCARDED }

record SkipRecord(String batch, int line, String raw, String errorType, String reason, int attempts, Instant at, State state, long version) {}

/** (batch,line) 唯一。外面有记账事务就加入，没有就自己开、自己提交。条数指本任务里状态不是 REPLAYED 的。 */
interface SkipStore {
    OptionalInt existing(String batch, int line, String raw); // 没记录返回空；原文不同抛异常；否则返回条数
    int save(SkipRecord record);                              // 规则 4、5：先锁任务那一行（一定存在的行）；有了就不新增不改；返回条数
}

record Entry(String serial, String account, long cents) {}
/** key 唯一，入账和去重在同一事务；同一 key 内容不同抛 BadData。 */
interface Ledger { void post(String key, Entry entry); }
record Summary(int posted, int skipped) {}

final class ReconImport {
    private final Ledger ledger;
    private final SkipStore store;
    private final Rules rules;

    ReconImport(Ledger ledger, SkipStore store, Rules rules) { this.ledger = ledger; this.store = store; this.rules = rules; }

    Summary run(String batch, List<String> lines) {
        int posted = 0;
        Set<Integer> repeated = repeatedLines(lines);
        for (int i = 0; i < lines.size(); i++) if (one(batch, lines.size(), i + 1, lines.get(i), repeated.contains(i + 1))) posted++;
        return new Summary(posted, lines.size() - posted);
    }

    /** 返回 true 表示入账，false 表示这行在坏件记录里。 */
    boolean one(String batch, int total, int line, String raw, boolean repeated) {
        OptionalInt seen = store.existing(batch, line, raw);
        if (seen.isPresent()) { check(batch, total, seen.getAsInt(), null); return false; } // 规则 9
        for (int n = 1; ; n++) {
            try {
                if (repeated) throw new BadData("流水号在文件里重复");                        // 规则 13
                Entry entry = parse(raw);
                ledger.post("recon:" + entry.serial(), entry);                              // 规则 7
                return true;
            } catch (RuntimeException e) {
                if (Rules.matches(rules.stop(), e) || Thread.currentThread().isInterrupted()) throw e; // 规则 1、12
                boolean sure = Rules.matches(rules.permanent(), e);
                if (!sure && n < rules.attempts()) { pause(e); continue; }                  // 规则 1：认不出的重试
                String reason = e instanceof BadData ? e.getMessage() : sure ? "数据不合格" : "重试用完";
                int bad = store.save(new SkipRecord(batch, line, raw, e.getClass().getSimpleName(), // 规则 3、6：抛错就整步失败
                        reason, n, Instant.now(), State.PENDING, 0));
                check(batch, total, bad, e);
                return false;
            }
        }
    }

    private void check(String batch, int total, int bad, Throwable last) {
        int limit = Math.min(rules.limit(), total - 1);                                     // 规则 10
        if (bad > limit) throw new QuotaExceeded(batch, bad, limit, last);                  // 规则 2、5
    }

    private void pause(RuntimeException cause) {
        try { Thread.sleep(rules.delay()); }
        catch (InterruptedException i) { Thread.currentThread().interrupt(); throw cause; } // 规则 12
    }

    static Set<Integer> repeatedLines(List<String> lines) {                                // 规则 13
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
final class ReconJob {
    static ReconImport wire(Ledger ledger, SkipStore store, int limit) {
        return new ReconImport(ledger, store, new Rules(Set.of(BadData.class), Set.of(java.io.UncheckedIOException.class,
                SecurityException.class, IllegalStateException.class, NullPointerException.class), 4, Duration.ofSeconds(1), limit));
    }

    static String batchId(String fileDate, List<String> lines) {                            // 规则 4：内容指纹
        try {
            byte[] hash = MessageDigest.getInstance("SHA-256").digest(String.join("\n", lines).getBytes(StandardCharsets.UTF_8));
            return "recon-" + fileDate + "@" + HexFormat.of().formatHex(hash);
        } catch (NoSuchAlgorithmException e) { throw new IllegalStateException(e); }
    }

    static Summary nightly(ReconImport job, String fileDate, List<String> lines, Consumer<String> alarm) {
        String batch = batchId(fileDate, lines);
        try {
            Summary s = job.run(batch, lines);
            if (s.skipped() > 0) alarm.accept(batch + " 有 " + s.skipped() + " 行在坏件记录里，请处理"); // 规则 11
            return s;
        } catch (RuntimeException e) {
            alarm.accept(batch + " 整步停下：" + e.getClass().getSimpleName());             // 规则 11
            throw e;
        }
    }
}
```

### 边界情况

- 空输入或 null：空文件返回 0、0。`lines` 为 null 直接抛空指针。空文件是否算异常要业务判断，骨架没有处理。
- 重复或重入：原样重跑是同一个批次号，已有记录的行只过额度，好行靠流水号不重复入账。文件本身重复的行见规则 13，第二次出现的那行哪怕金额不同也按重复记。
- 改好文件：批次号变了，从 0 数；旧任务留下的待处理记录由人放弃。原件本身没错、外面的原因修好了的，走重投，不改文件。
- 并发：几个线程可以共用一个批次号（各拿一段行调 `one`，总行数和重复行号都按整个文件算）。记和数一步，不会漏判；已经在处理的几行仍会记下，记录最多到额度加线程数。任何一段失败，整步按失败算，这个汇总骨架没有写。
- 失败或超时后结果不明：入账超时按认不出的错重试，靠流水号幂等；试完记下并占额度，实际可能已经入账，重投时靠同一个流水号挡住。
- 数量或时间上限：坏件有额度。文件行数和单行长度没限，要照 S49 另设（骨架没有处理）。
- 长时间运行：逐行一个事务慢。要按块提交就配 [逐条重做找坏件](../x15/S53-scan-for-bad-item.md)。

### 和规格卡不一样的地方

- 骨架只做额度这一半：重投、放弃、改状态带版本号、列表、容量和堆积告警都没有。要做听 [S46 规格卡](../../../shapes/S46-dead-letter.md)，写法见 [S46 死信](../../spring-cloud/x7/S46-dead-letter.md)。
- 额度只做了按个数，按比例的没做。
- 次数只在内存里数，重启从头；单次处理没有超时；卡第 2 节几个数的式子（比如额度要装得进存放处）没有算。这几样听卡。
- 下游整个不可用时，卡要求暂停等恢复；本页是批任务，让整步失败、下次再跑，同样不占额度。需要在步骤里等的听卡。
- 本页没有进度位置，重跑从第一行走，超额时停在第一条有记录的坏行上，不是上次超额那条。要从停下处接着做，照 [逐条重做找坏件](../x15/S53-scan-for-bad-item.md) 记位置。
- 卡对同一批里业务号相同的，要求业务号连同出处和业务写同一事务记下、撞上别的出处才算重复。本页开跑前整份扫一遍按行号认（规则 13），不另记账，前提是这一批的内容固定、一次给全；分几次给的听卡。
- [逐项重试](S44-retry-then-skip.md) 页把暂时错误试完当整步失败；本页照卡记下并占额度。听卡。某类错宁可整步停，就写进停的名单。
- 框架多做的：按异常类别各给额度、发邮件逐封处置。框架少做的：额度按一次步骤执行算，重跑清零，超额那条不通知跳过监听器，坏件不存原件、没有重投。需求说「整个任务最多坏 N 条」时听卡。
