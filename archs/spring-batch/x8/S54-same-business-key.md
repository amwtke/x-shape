# 同一件事再提交，看上次结局定办法（TaskExecutorJobLauncher）

[← 返回](README.md) · [构形说明](../../../shapes/X08-state-machine.md) · [规格卡 S54](../../../shapes/S54-idempotent-receipt.md) · 实例 [`Z04-01`](cases/Z04-01.md)，部分

部分在哪：处置是一串写死的 `if`，不是声明出来的图；没有「回原结果」。

## 什么时候照它写

一件批量任务会被提交不止一次：按账期的结算任务被运营点了两次；昨天失败的批量代发今天重新提交。要认出是同一件事，正在办的不再办，办完的不重做，失败的带着进度接着做。别用：只认一次、第二次一律拒绝的凭据，见 [规格卡 S42](../../../shapes/S42-one-time-credential.md)；合作方通知重发要回成功，见 [收件记录](../../own/x8/S54-callback-inbox.md)。按账期结算、只改自家库的，规则看完直接抄第二块骨架。

## 框架固定的流程

身份是「作业名 + 标识性参数算出的键」。缺省键生成器把参数按名字排序，只拼 `identifying` 的，取 MD5：

<!-- src: spring-batch-core/src/main/java/org/springframework/batch/core/job/DefaultJobKeyGenerator.java:38-46 -->
```java
	List<String> keys = parameters.stream().map(JobParameter::name).sorted().toList();
	for (String key : keys) {
		JobParameter<?> jobParameter = source.getParameter(key);
		if (jobParameter != null && jobParameter.identifying()) {
			stringBuffer.append(jobParameter);
		}
	}
	return DigestUtils.md5DigestAsHex(stringBuffer.toString().getBytes(StandardCharsets.UTF_8));
}
```

拼进去的是参数对象的 `toString`，含名字、值和类型。同一个账期一处传字符串、一处传日期类型，算出两个键（由代码推断）。库里靠 `(JOB_NAME, JOB_KEY)` 唯一约束（`JOB_INST_UN`）守住实例不重。

提交时先按键查实例，没有就校验参数后新建实例和第一次执行；有就看最后一次执行：

<!-- src: spring-batch-core/src/main/java/org/springframework/batch/core/launch/support/TaskExecutorJobLauncher.java:105-143 -->
```java
JobInstance jobInstance = jobRepository.getJobInstance(job.getName(), jobParameters);
if (jobInstance == null) { // fresh start
	logger.debug(
			"Creating a new job instance for job = " + job.getName() + " with parameters = " + jobParameters);
	// Check the validity of the parameters before creating anything
	// in the repository...
	job.getJobParametersValidator().validate(jobParameters);

	// the job instance and its first execution are created in a single
	// transaction: if this fails, no job instance should be left behind
	return jobRepository.createJobExecution(job.getName(), jobParameters);
}
else { // restart
	logger.debug(
			"Found existing job instance for job = " + job.getName() + " with parameters = " + jobParameters);
	JobExecution lastJobExecution = jobRepository.getLastJobExecution(jobInstance);
	if (lastJobExecution == null) {
		throw new IllegalStateException("Cannot find any job execution for job instance: " + jobInstance);
	}
	// A new execution is only created once these checks pass on the previous one,
	// so only the last execution can be running or complete.
	if (lastJobExecution.isRunning()) {
		throw new JobExecutionAlreadyRunningException(
				"A job execution for this job is already running: " + lastJobExecution);
	}
	BatchStatus status = lastJobExecution.getStatus();
	if (status == BatchStatus.UNKNOWN) {
		throw new JobRestartException("Cannot restart job from UNKNOWN status. "
				+ "The last execution ended with a failure that could not be rolled back, "
				+ "so it may be dangerous to proceed. Manual intervention is probably necessary.");
	}
	if (status == BatchStatus.COMPLETED || status == BatchStatus.ABANDONED) {
		JobParameters identifyingJobParameters = new JobParameters(
				lastJobExecution.getJobParameters().getIdentifyingParameters());
		throw new JobInstanceAlreadyCompleteException(
				"A job instance already exists and is complete for identifying parameters="
						+ identifyingJobParameters + ".  If you want to run this job again, "
						+ "change the parameters.");
	}
```

上次在跑抛 `JobExecutionAlreadyRunningException`；`UNKNOWN`（上次的事务结局说不清）拒绝，要人介入；`COMPLETED`、`ABANDONED` 拒绝。其余（失败、停止）往下走：作业声明不可重启的拒绝，步骤里有在跑或 `UNKNOWN` 的也拒绝，然后带上次的执行上下文新开一次：

<!-- src: spring-batch-core/src/main/java/org/springframework/batch/core/launch/support/TaskExecutorJobLauncher.java:152-177 -->
```java
for (StepExecution execution : lastJobExecution.getStepExecutions()) {
	BatchStatus stepStatus = execution.getStatus();
	if (stepStatus.isRunning()) {
		throw new JobExecutionAlreadyRunningException(
				"A job execution for this job is already running: " + lastJobExecution);
	}
	else if (stepStatus == BatchStatus.UNKNOWN) {
		throw new JobRestartException(
				"Cannot restart step [" + execution.getStepName() + "] from UNKNOWN status. "
						+ "The last execution ended with a failure that could not be rolled back, "
						+ "so it may be dangerous to proceed. Manual intervention is probably necessary.");
	}
}

// Check the validity of the parameters before creating anything
// in the repository...
job.getJobParametersValidator().validate(jobParameters);

/*
 * There is a very small probability that a non-restartable job can be
 * restarted, but only if another process or thread manages to launch
 * <i>and</i> fail a job execution for this instance between the last
 * assertion and the next method returning successfully.
 */
ExecutionContext executionContext = lastJobExecution.getExecutionContext();
return jobRepository.createJobExecution(jobInstance, jobParameters, executionContext);
```

续做用的是**本次**传来的参数，非标识参数和上次不同也照收。作业嵌作业时，子作业参数第一次算出后记进步骤的执行上下文，续跑时用记下的那份（`JobStep.java:109-118`）。

三条容易踩的：

- 作业配了 `JobParametersIncrementer`（如 `RunIdIncrementer`），`JobOperator.start` 会忽略传入的参数、直接开下一个实例（`SimpleJobOperator.java:186-193`），点两次就是两件事。
- 进程中途没了，记录停在在跑状态，之后一直被拒。出路是显式调 `JobOperator.recover`，把它改成 `FAILED`（`SimpleJobOperator.java:420-461`）。放弃用 `abandon`，只收状态不低于 `STOPPING` 的。
- `create*` 方法缺省 `REQUIRES_NEW` 加 `SERIALIZABLE`，调用方带着事务调会直接抛错。所以受理记录和业务改动是分开提交的。

## 实现者写什么

决定哪些参数 `identifying`（账期、批次号是；提交时间、操作人不是）；`Job.isRestartable`；`JobParametersValidator`；要换键算法实现 `JobKeyGenerator`。嵌套作业可换 `JobParametersExtractor`（缺省带上全部父参数）。

## 写错了谁来拦

运行时：在跑、已完成、不可重启、参数不合法各抛一种受检异常；两处同时首次提交同一个键，唯一约束兜底。启动时和编译时都不查「哪些参数该算进键」：把时间戳设成标识参数，每次提交都是新的一件事，没有任何提示。

## 照着写

### 规则

1. 键由显式声明的业务字段算，规范化后拼，缺字段就拒；提交时间、随机号、自增号不进键（用框架时：这类参数设 `identifying=false`，要防重复提交的作业不配 incrementer；子任务的键从父任务的键推出）。检查：同一件事提交两次，键逐字相同。
2. 查和登记是一步：内存用 `compute`，数据库靠唯一约束插入。检查：并发 50 次只有 1 次进到业务代码。
3. 失败后重提的认领也是一步：带着旧状态和旧尝试号的条件更新（用框架提交时，这一步也由业务在提交前自己做）。检查：失败后并发重提，只有 1 次开始续做。
4. 按上次结局处置：在办拒，办完拒（回上次的摘要），业务拒绝过的回「办过，被拒了」加原因（不回「已办」），结果不明停下，放弃拒，只有失败过的续做。检查：每种状态各有一条用例。
5. 同一个键、内容字段不同就拒，不许按新内容续做。指纹只取请求带来的业务内容；请求里除了键没有别的（按账期结算只给账期），显式写明不比对和理由，不拿办理时读到的笔数、金额凑指纹，否则补录一条流水，重提就成了冲突。检查：改总金额再提交，得到冲突；不比对又没写理由，装配时报错。
6. 进度记在受理记录里，带尝试号写；续做跳过做过的项；对外调用带由键和项推出的固定请求号。检查：中途失败再提交，做过的项没有第二次调用；旧尝试写进度被拒。
7. 记失败还是结果不明，看说不说得清哪些生效了。分批提交、业务和进度同一事务、批里没有事务管不到的动作：普通异常时本批确认回滚（提交还没发出、回滚自己成功返回），前面各批有进度对得上，算「办到一半、进度记下了」，记失败、续做（卡 R8、硬规则 5），不是不明。提交发出去没收到回音、`Error`：记不明。批里有对外调用：只有业务明确说「可以续做」的记失败，认不出的记不明。检查：第二批抛错后再提交能续做；超时、提交没回音后再提交不自动重做。
8. 占死的和结果不明的记录由人查清后显式处置，写明谁、为什么（唯一的例外见「和进度续做合着用」末条）；任何放开都换尝试号；办理里有对外调用的，在办的只能先放成不明，查清下游再改；不明的条数单独告警，停太久的在办也要告警。检查：缺省没有定时任务自动放开；放开后旧执行写不进；有外部调用时在办直接改失败被拒。
9. 过期判法要选定。账期、批次号这类选长期留键：键、状态、指纹不清，隔多久再来都按状态回话。检查：清理任务不删受理记录。
10. 只改自家库的任务：每批的业务改动和进度同一事务提交，进度只存末键、笔数、金额，不逐项记。检查：提交前抛错，分录和进度都没变。

### 骨架

两块：办理里要调外部系统（代发）用第一块；只改自家库、分批提交（结算）用第二块。各块能不能省：

| 块（类名） | 管哪几条规则 | 能不能省 |
|---|---|---|
| 第一块 | 1–9 | 办理里有对外调用时不能省；记录存在 `Launcher` 的 map 里，接真库要自己换；末尾 `Bank`、`PayrollApp` 是示例 |
| 第二块 `Receipt`、`Db`、`Settlement` | 1–10 | 只改自家库时不能省 |
| 第二块 `MemoryDb` | 2、3、6、10 的内存版 | 接真库时换成自己的 `Db` 实现 |

第一块示意，已编译（Java 21）。用临时程序跑过内存版：50 路并发首次提交和续做、办完和被拒后再提交、内容不同、不认识的异常、两步人工放开后续做、旧尝试写不进、`Error`。没跑：数据库版、多实例、进程被杀。

<!-- skel -->
```java
import java.util.*; import java.util.concurrent.*; import java.util.stream.*;
enum Status { RUNNING, SUCCEEDED, REJECTED, FAILED, UNKNOWN, ABANDONED }
enum Outcome { SUCCEEDED, REJECTED, FAILED, UNKNOWN, IN_PROGRESS, ALREADY_DONE, ABANDONED, CONFLICT }
record Entry(Status status, String fingerprint, int attempt, Map<String, String> progress, String note) {
    Entry with(Status next, String text) { return new Entry(next, fingerprint, attempt, progress, text); } }
record Reply(Outcome outcome, String key, String note) { }
/** 办到一半、但清楚哪些做了哪些没做，可以直接续做时才抛它。 */
class RetryableFailure extends RuntimeException { RetryableFailure(String message) { super(message); } }
/** 业务结论是不办，且什么都没做过时才抛它。 */
class Rejected extends RuntimeException { Rejected(String message) { super(message); } }
interface Task { String run(Run run); }
record JobDef(String name, List<String> keyFields, List<String> contentFields, String noPrintReason, Task task) {
    JobDef {                                              // 规则 1：键和指纹用哪些参数，装配时写明
        if (name.isBlank() || keyFields.isEmpty() || contentFields.isEmpty() == noPrintReason.isBlank()) // 规则 5
            throw new IllegalArgumentException("要声明作业名、业务键字段；内容字段和不比对的理由二选一");
        keyFields = List.copyOf(keyFields); contentFields = List.copyOf(contentFields);
    }
    static String encode(List<String> fields, Map<String, String> params) {
        return fields.stream().sorted().map(f -> {        // 规则 1：排序、去空白、带长度，拼不出歧义
            String v = params.get(f) == null ? "" : params.get(f).strip();
            if (v.isEmpty()) throw new IllegalArgumentException("缺参数 " + f);
            return f + "=" + v.length() + ":" + v;
        }).collect(Collectors.joining(";"));
    }
}
/** 一次执行。进度写进受理记录，带着尝试号写：被收走的旧执行写不进去。 */
record Run(Launcher launcher, String key, int attempt, Map<String, String> params) {
    String done(String item) { return launcher.entry(key).progress().get(item); }
    void checkpoint(String item, String value) {          // 规则 6
        launcher.change(key, attempt, e -> {
            Map<String, String> p = new HashMap<>(e.progress()); p.put(item, value);
            return new Entry(e.status(), e.fingerprint(), e.attempt(), Map.copyOf(p), e.note());
        });
    }
}
final class Launcher {
    private final ConcurrentMap<String, Entry> store = new ConcurrentHashMap<>();
    private final Map<String, JobDef> jobs;
    Launcher(List<JobDef> defs) {                         // 装配：同名作业启动时就报错
        jobs = defs.stream().collect(Collectors.toUnmodifiableMap(JobDef::name, d -> d)); }
    Entry entry(String key) { return store.get(key); }
    Reply submit(String jobName, Map<String, String> params) {
        JobDef job = jobs.get(jobName);
        if (job == null) throw new IllegalArgumentException("没有这个作业 " + jobName); Map<String, String> args = Map.copyOf(params);
        String key = jobName + "|" + JobDef.encode(job.keyFields(), args), content = JobDef.encode(job.contentFields(), args);
        Reply[] refused = new Reply[1];
        // 规则 2、3：查、判、认领在一次 compute 里做完。
        // 数据库版：首次靠唯一约束 (job_name, job_key) 插入；失败后续做用
        // update ... set status='RUNNING', attempt=attempt+1 where job_key=? and status='FAILED' and attempt=?，改到 1 行才算认领到。
        Entry mine = store.compute(key, (k, old) -> {
            if (old == null) return new Entry(Status.RUNNING, content, 1, Map.of(), "");
            // 规则 5：同一个键、内容不同，拒绝
            Outcome no = !old.fingerprint().equals(content) ? Outcome.CONFLICT : switch (old.status()) {
                case RUNNING -> Outcome.IN_PROGRESS;      // 规则 4
                case SUCCEEDED -> Outcome.ALREADY_DONE;
                case REJECTED -> Outcome.REJECTED;
                case UNKNOWN -> Outcome.UNKNOWN;
                case ABANDONED -> Outcome.ABANDONED;
                case FAILED -> null;                      // 只有失败过的能再认领，进度带着走
            };
            if (no != null) { refused[0] = new Reply(no, k, old.note()); return old; }
            return new Entry(Status.RUNNING, content, old.attempt() + 1, old.progress(), "");
        });
        if (refused[0] != null) return refused[0];
        return execute(job, new Run(this, key, mine.attempt(), args));
    }
    private Reply execute(JobDef job, Run run) {
        Status end = Status.UNKNOWN;                      // 规则 7：认不出的结局按不明
        String note = "异常退出，查清后人工处置";
        try {
            note = Objects.requireNonNullElse(job.task().run(run), ""); end = Status.SUCCEEDED;
        } catch (Rejected e) { end = Status.REJECTED; note = e.getMessage();
        } catch (RetryableFailure e) { end = Status.FAILED; note = e.getMessage();
        } catch (RuntimeException e) { note = e.toString();
            System.getLogger("job").log(System.Logger.Level.ERROR, "结果不明 " + run.key(), e);
        } finally {
            try { Status s = end; String n = note; change(run.key(), run.attempt(), e -> e.with(s, n));
            } catch (IllegalStateException takenOver) {
                System.getLogger("job").log(System.Logger.Level.WARNING, "本次已被收走，结果没有记下 " + run.key()); } }
        Entry now = store.get(run.key());
        return new Reply(Outcome.valueOf(now.status() == Status.RUNNING ? "IN_PROGRESS" : now.status().name()), run.key(), now.note());
    }
    void change(String key, int attempt, java.util.function.UnaryOperator<Entry> edit) {
        store.compute(key, (k, e) -> {
            if (e == null || e.attempt() != attempt || e.status() != Status.RUNNING)
                throw new IllegalStateException("这次执行已经不算数了 " + k);
            return edit.apply(e); }); }
    long unknownCount() { return store.values().stream().filter(e -> e.status() == Status.UNKNOWN).count(); } // 规则 8：拿去告警
    /** 规则 8：进程中途没了、或结果不明，只能由人处置。规则 9：长期留键，没有删记录的方法。 */
    void resolve(String key, int attempt, Status to, String operator, String reason) {
        if (to == Status.RUNNING || operator.isBlank() || reason.isBlank())
            throw new IllegalArgumentException("要写明改成什么、谁改的、为什么");
        store.compute(key, (k, e) -> {
            if (e == null || e.attempt() != attempt || !EnumSet.of(Status.RUNNING, Status.FAILED, Status.UNKNOWN).contains(e.status()))
                throw new IllegalStateException("记录变了或已经了结，重新查看 " + k);
            if (e.status() == Status.RUNNING && to != Status.UNKNOWN)
                throw new IllegalStateException("有对外调用，在办的先放成不明，查清下游再改 " + k);
            return new Entry(to, e.fingerprint(), attempt + 1, e.progress(), operator + "：" + reason); // 换尝试号
        });
    }
}
class NotSent extends RuntimeException { }
interface Bank { void pay(String requestId, String account, long cents); } // 按请求号去重
final class PayrollApp {
    static Launcher assemble(Bank bank, Map<String, List<String>> batches) {
        Task pay = run -> {
            String batch = run.params().get("batchNo");
            if (Long.parseLong(run.params().get("totalCents")) > 100_000_000) throw new Rejected("超过单批限额"); // 规则 4
            List<String> accounts = batches.getOrDefault(batch, List.of());
            if (accounts.isEmpty()) throw new RetryableFailure("名单还没到 " + batch); // 规则 7：什么都没做，不能记成办完
            for (String account : accounts) {
                if (run.done(account) != null) continue;  // 规则 6：续做时跳过做过的
                try {
                    bank.pay(run.key() + "|" + account, account, 100); // 规则 6：键带长度，两个批次撞不出同一个号
                } catch (NotSent e) { throw new RetryableFailure("银行没收到，停在 " + account); }
                run.checkpoint(account, "PAID");
            }
            return "代发完成 " + batch; };
        return new Launcher(List.of(new JobDef("payroll", List.of("payer", "batchNo"), List.of("fileSha256", "totalCents"), "", pay)));
    }
    /** 页面按钮和定时补提都走这里。 */
    static String onSubmit(Launcher launcher, Map<String, String> params) {
        Reply r = launcher.submit("payroll", params);
        return switch (r.outcome()) {
            case SUCCEEDED -> "已办完：" + r.note();
            case ALREADY_DONE -> "这批早就办完了：" + r.note();
            case REJECTED -> "办过，被拒了：" + r.note();
            case IN_PROGRESS -> "正在办，别重复点";
            case FAILED -> "没办完，可以重新提交：" + r.note();
            case UNKNOWN -> "结果待核对，已暂停受理";
            case ABANDONED -> "这批已作废";
            case CONFLICT -> {                               // 规则 5：内容对不上要告警
                System.getLogger("job").log(System.Logger.Level.WARNING, "同键内容不同 " + r.key()); yield "批次号用过但内容不一样，请核对"; }
        };
    }
}
```

第二块示意，已编译并跑过内存版（Java 21）：第二批抛错后续做、提交前抛错、中间批和写结论那批落库但没回音、记不明时撞上迟到的提交、`Error`、查停太久和不明的记录再放开、旧执行写不进、并发首次提交和续做。没跑：数据库、多实例、杀进程。

<!-- skel -->
```java
import java.time.*; import java.util.*;
enum Status { RUNNING, SUCCEEDED, FAILED, UNKNOWN, ABANDONED }
enum Outcome { SUCCEEDED, FAILED, UNKNOWN, IN_PROGRESS, ALREADY_DONE, ABANDONED, NOT_READY, SUPERSEDED }
record Reply(Outcome outcome, String note) { } record Item(long id, long cents) { }
/** 受理记录和进度行是同一行。没有指纹列：请求里只有账期。at 是最后推进时间，取应用时钟，只用来告警，不参与任何判断。 */
record Receipt(Status status, int attempt, long lastId, long upperId, long count, long cents, String note, Instant at) {
    Receipt to(Status s, int a, String n) { return new Receipt(s, a, lastId, upperId, count, cents, n, Instant.now()); } }
/** 提交发出去了，结果没收到。数据库版：提交这一步抛的任何异常都换成它。 */
class CommitUnknown extends RuntimeException { } class Superseded extends RuntimeException { }
/** 记录、分录、流水在同一个库。「还是 seen」指 where job_key=? and status=? and attempt=? and last_id=?。 */
interface Db {
    long upperId(LocalDate p);                    // 账期没截止（还能写流水）或没有流水返回 0
    List<Item> page(LocalDate p, long after, long upper, int size); // id > after and id <= upper order by id limit size
    Receipt load(String key);
    Receipt insertIfAbsent(String key, Receipt fresh);      // 原子：靠唯一键插入。插进去返回 null，撞键返回已有的行
    boolean update(String key, Receipt seen, Receipt next); // 原子：一条条件更新，行还是 seen 才改成 next
    /** 原子：一个事务。先按同样的条件把行改成 next（改到 0 行抛 Superseded），再插分录（账期键加流水号唯一）。 */
    void commit(String key, Receipt seen, Receipt next, List<Item> batch);
    /** 规则 8：status='UNKNOWN' 的，加上 status='RUNNING' and at < ? 的。定时查来告警，不明的条数单独报；键和尝试号就是 resolve 的参数。 */
    Map<String, Receipt> pending(Instant runningBefore);
}
class MemoryDb implements Db {
    final Map<String, Receipt> receipts = new HashMap<>(); final Map<String, Long> entries = new HashMap<>();
    final Map<LocalDate, NavigableMap<Long, Item>> items = new HashMap<>(); final Set<LocalDate> closed = new HashSet<>(); // 流水和已截止账期
    public synchronized long upperId(LocalDate p) { return closed.contains(p) && items.containsKey(p) ? items.get(p).lastKey() : 0; }
    public synchronized List<Item> page(LocalDate p, long after, long upper, int size) { return items.get(p).subMap(after, false, upper, true).values().stream().limit(size).toList(); }
    public synchronized Receipt load(String key) { return receipts.get(key); }
    public synchronized Receipt insertIfAbsent(String key, Receipt fresh) { return receipts.putIfAbsent(key, fresh); }
    public synchronized boolean update(String key, Receipt seen, Receipt next) { return receipts.replace(key, seen, next); }
    public synchronized void commit(String key, Receipt seen, Receipt next, List<Item> batch) {
        // 规则 6：尝试号、状态、位置有一样对不上，整批不写
        if (!seen.equals(receipts.get(key))) throw new Superseded();
        var staged = new HashMap<String, Long>();
        for (Item i : batch)
            if (entries.containsKey(key + ":" + i.id()) || staged.put(key + ":" + i.id(), i.cents()) != null) throw new IllegalStateException("分录已存在 " + i.id());
        entries.putAll(staged); receipts.put(key, next);  // 规则 10：分录和进度一起生效
    }
    public synchronized Map<String, Receipt> pending(Instant before) {
        var found = new HashMap<>(receipts); found.values().removeIf(r -> r.status() != Status.UNKNOWN && !(r.status() == Status.RUNNING && r.at().isBefore(before)));
        return found; }
}
final class Settlement {
    private final Db db; private final int size;
    Settlement(Db db, int size, long itemMillis, long commitMillis, long txTimeoutMillis) {
        if (size <= 0 || size * itemMillis + commitMillis >= txTimeoutMillis)
            throw new IllegalArgumentException("批大小和事务超时对不上");
        this.db = db; this.size = size; }
    static Settlement assemble(Db db) { return new Settlement(db, 500, 100, 5_000, 300_000); }
    /** 定时任务和按钮都走这里。规则 1：键只有账期。规则 5：请求里只有账期，不比对指纹。规则 9：长期留键。 */
    Reply submit(LocalDate period) {
        String key = "daily-settle|" + period;
        Receipt old = db.load(key);
        if (old == null) {
            long upper = db.upperId(period);              // 上界首次定死
            if (upper == 0) return new Reply(Outcome.NOT_READY, "账期没截止或没有流水");
            Receipt fresh = new Receipt(Status.RUNNING, 1, 0, upper, 0, 0, "", Instant.now());
            old = db.insertIfAbsent(key, fresh);          // 规则 2
            if (old == null) return run(key, period, fresh);
        }
        return switch (old.status()) {                    // 规则 4
            case RUNNING, UNKNOWN, ABANDONED -> reply(old);
            case SUCCEEDED -> new Reply(Outcome.ALREADY_DONE, "结过了：" + old.count() + " 笔 " + old.cents() + " 分");
            case FAILED -> {
                Receipt next = old.to(Status.RUNNING, old.attempt() + 1, ""); // 规则 3
                yield db.update(key, old, next) ? run(key, period, next) : submit(period); } }; }
    private Reply run(String key, LocalDate period, Receipt r) {
        int attempt = r.attempt();
        try {
            while (r.status() == Status.RUNNING) {
                List<Item> batch = db.page(period, r.lastId(), r.upperId(), size);
                Receipt next = advance(r, batch);
                db.commit(key, r, next, batch);
                r = next;
            }
            return reply(r);
        } catch (Superseded e) { return new Reply(Outcome.SUPERSEDED, "本次执行已被收走");
        } catch (CommitUnknown e) {                       // 规则 7
            return reply(mark(key, attempt, Status.UNKNOWN, "提交结果不明", e));
        } catch (RuntimeException e) {                    // 规则 7：本批确认回滚，前面各批有进度
            return reply(mark(key, attempt, Status.FAILED, e.toString(), e));
        } catch (Error e) { mark(key, attempt, Status.UNKNOWN, e.toString(), e); throw e; } }
    private static Receipt advance(Receipt r, List<Item> batch) { // 累计在业务里算，不放进存储层；空批写结论
        if (batch.isEmpty()) return r.to(Status.SUCCEEDED, r.attempt(), "");
        long cents = r.cents();
        for (Item i : batch) cents = Math.addExact(cents, i.cents());
        return new Receipt(Status.RUNNING, r.attempt(), batch.getLast().id(), r.upperId(), r.count() + batch.size(), cents, "", Instant.now()); }
    private static Reply reply(Receipt r) { // 按库里记下的状态回话：写结论那次提交可能落了库但没回音
        return switch (r.status()) {
            case SUCCEEDED -> new Reply(Outcome.SUCCEEDED, "结算完成：" + r.count() + " 笔 " + r.cents() + " 分");
            case FAILED -> new Reply(Outcome.FAILED, "结算中断，重新提交接着做");
            case UNKNOWN -> new Reply(Outcome.UNKNOWN, "结果待核对，已暂停受理");
            case RUNNING -> new Reply(Outcome.IN_PROGRESS, "正在结算，别重复点");
            case ABANDONED -> new Reply(Outcome.ABANDONED, "这个账期的结算已作废"); }; }
    /** 返回库里最终的记录：还是本次的在办才改，已经了结或换了尝试号就照原样返回。 */
    private Receipt mark(String key, int attempt, Status to, String note, Throwable cause) {
        try {
            while (true) {
                Receipt now = db.load(key);               // 进度用库里已提交的
                if (now.status() != Status.RUNNING || now.attempt() != attempt) return now;
                Receipt next = now.to(to, attempt, note);
                if (db.update(key, now, next)) return next;   // 没改到是迟到的那批刚落库，重读
            }
        } catch (RuntimeException second) {               // 记不上就停在在办，抛原异常
            cause.addSuppressed(second); if (cause instanceof Error error) throw error;
            throw (RuntimeException) cause; } }
    /** 规则 8：确认原进程已死、核过账后由人处置。没有对外调用，在办的可以直接改成失败。 */
    void resolve(String key, int attempt, Status to, String operator, String reason) {
        Receipt now = db.load(key);
        if (to == Status.RUNNING || operator.isBlank() || reason.isBlank() || now == null || now.attempt() != attempt
                || now.status() == Status.SUCCEEDED || now.status() == Status.ABANDONED
                || !db.update(key, now, now.to(to, attempt + 1, operator + "：" + reason))) // 换尝试号
            throw new IllegalStateException("不能这样处置，重新查看 " + key); }
}
```

### 和进度续做合着用

只照第二块骨架、按单调主键取数、账期截止后流水不再增改的，下面两页要取的规则已经在骨架里，不用打开。要和「分批提交页」[每批提交记位置](../x15/S53-checkpoint-per-chunk.md)、「排序键页」[按排序键续页](../x15/S53-resume-by-sort-key.md) 拼时，以本页第二块骨架为底：受理、认领、处置、放开和接口名听本页，取数和推位置听那两页。三页的规则各自从 1 编号，下面都带页名。

- 受理记录和进度行是同一行，上界、末键、笔数、金额都在上面。号只留尝试号（认领和放开时加一），不另留版本号；每批提交核对状态、尝试号和本批起点。
- 状态名用本页的：那两页的 `COMPLETED`、`DONE` 是这里的 `SUCCEEDED`；出错放回的 `IDLE` 是这里的 `FAILED`。认领不到按处置表回话，不抛异常了事。
- 从排序键页取它的规则 1 到 4（排序键、按键续页、上界、同一次提交）；从分批提交页取它的规则 4、7（唯一键、批大小）。结果不明照本页规则 7，不照分批提交页规则 5：那页在同一事务时允许换代、读回位置后自己续，这里记不明等人查。输入是文件、按条数定位的，取分批提交页规则 3，内容指纹填进本页的内容字段。
- 分批提交页规则 6（无人值守时自动续）缺省不取：第二块骨架没有锁或租约，机器判不了原执行者还在不在，照本页规则 8 等人放开。要取，只接手 `RUNNING`（`UNKNOWN` 仍等人），下面几条全做到，并在评审里写明：办理只改自家库，没有对外调用（发通知也算）；分录和进度同一事务；原执行者从开跑起就占着那页说的会话锁或租约，机器判得了它没了（租期长过一批最长耗时加时钟偏差，到期按库时钟）；接手是带旧状态、旧尝试号的条件更新，换尝试号，旧执行写不进。第二块骨架没写锁和接手，这条路没跑过。有对外调用的不走这条路，照规则 8。规格卡在下游按同一个键去重、且本库业务写和核对代次同一事务时还允许自动接手（要在评审里写明）；下游认不认、认多久本库核不了，本页不走，比卡严。

### 边界情况

- 空输入或 null：第一块缺键字段、内容字段或 `params` 含 null 都抛错，不留记录；第二块账期没截止或没有流水不建记录。
- 重复、并发：见规则 2、3。失败、结果不明：规则 7。有对外调用的，旧进程还活着就被放开，它写不进记录，但可能还在发请求，只靠对方按请求号去重挡住；放开前先停掉它。
- 参数和记结局：金额是不是数字这类格式，调 `submit` 之前查；进了办理才抛会记不明，改对了再提交又是内容冲突。第一块数据库版写结论失败时，异常挂到原异常上。第一块按账号记进度，同一账号两行只付一次，名单可能重账号的改用行号。
- 进程没了：记录停在在办，再提交一直回「正在办」。第二块定时调 `pending` 告警，「停太久」的阈值要大于事务超时；第一块记录没有时间字段，照第二块加。
- 上限、长时间运行：记录永久保留（规则 9）。要清理只删已了结记录的结果和进度明细。记录库出错或写满时回「稍后再来」，不放行，内存版没有这条路。第一块进度项很多时拆单独的表。
- 业务拒绝：结算那块没有这一种结论；要有就加状态，照第一块的 `REJECTED`。

### 和规格卡不一样的地方

对照[规格卡 S54](../../../shapes/S54-idempotent-receipt.md)、构形页和最接近的 S42。

- S54 要求键带调用方范围。第一块把 `payer` 算进键，但它来自请求参数；接口受理时**听卡**：调用方要取自登录身份或验签结果，和记录对不上按越权拒。第二块是系统内部任务，键前缀就是业务线。
- S42 的第二次一律拒绝；这里按上次结局分处置。**照本页**。
- 构形页讲声明出来的转移表；这里状态少，走法写在认领那段 `switch` 里。状态或分支变多，听构形页，看 [查转移表](P02-transition-table.md)。
- 框架把普通异常记成 `FAILED`、下次直接续做，`recover` 把在跑的直接改成失败。业务代码**听卡**（规则 7、8）：只有说得清哪些生效了才记失败；有对外调用的，在办的先落到不明。
- 卡硬规则 5：进度和业务同事务的，提交没回音先按不明；S53 同一事务绑法的三个前提（业务写和进度同一事务；代次条件写在改进度行的语句里或锁到提交；没有事务管不到的动作，或带去重键且没超过对方记键期限）都成立的，换掉代次、读主库的进度后可以改记失败续做或办成了（S53 的 R13；主备切换丢提交的库除外）。第二块骨架进度和分录同事务、条件在改进度行的语句里、没有对外调用，本页仍记不明后等人查（规则 7、8），比卡严；**照本页**。
- 卡硬规则 5 的记失败续做还有两条：撤不回又没有重做保护的对外动作，回滚后仍按不明；回滚自己没成功的不算确认回滚。第一块抛 `RetryableFailure` 前要确知对外动作没发出或重做无害，第二块回滚也报错时 `Db` 实现要换成 `CommitUnknown`。两样骨架都查不出，**听卡**，靠实现和评审。
