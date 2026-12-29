# 要另做的事和业务一起落成作业行（AsyncExecutor）

[← 返回](README.md) · [规格卡](../../../shapes/S33-intent-log-replay.md) · 实例 [`Z06-06`](cases/Z06-06.md)、[`Z28-08`](cases/Z28-08.md)、[`Z08-11`](cases/Z08-11.md)、[`Z14-07`](cases/Z14-07.md)，均部分 · [直接看「照着写」](#照着写)

缺什么：没有启动时先扫完再服务这一步（靠认领的锁过期后重新取）；处理器里做库外动作时，没有幂等键的要求。

## 什么时候照它写

业务改动提交了，还有一件事「一定要做」，但不能放在当前请求里做：它慢、会失败，或事务回滚了就不该做。

业务例子：审批通过以后要通知下游系统。通知不能丢，也不能因为下游慢拖住审批。

什么时候别用：要做的事全在同一个库里又很快，直接放进审批的事务。丢了能从别处补回的消息，[事务提交后才发](../../spring/x11/S19-transactional-event-listener.md)的第一块骨架就够：提交后只记在内存里，进程在两步之间没了就丢；本页落了行，丢不了（那页的发件箱版没有超龄查证，对方靠键认重复时照本页）。钱这类做了撤不回、结果可能查不清的动作，看[批量打款](../../own/x15/S33-bank-payout.md)，那页有冻结、状态定论、对账，本页不重复。

## 框架固定的流程

异步节点处只建一行作业，和当前的流程改动同一个事务。异步执行器开着、类别对得上时，这一行插入时就带着认领人和锁到期时间，事务提交后直接交给本机线程；否则不带锁，由取作业线程取走。

<!-- src: modules/flowable-job-service/src/main/java/org/flowable/job/service/impl/asyncexecutor/DefaultJobManager.java:76-92 -->
```java
    @Override
    public void createAsyncJob(JobEntity jobEntity, boolean exclusive) {
        // When the async executor is activated, the job is directly passed on to the async executor thread
        if (isJobApplicableForExecutorExecution(jobEntity)) {
            internalCreateLockedAsyncJob(jobEntity, exclusive);

        } else {
            internalCreateAsyncJob(jobEntity, exclusive);
        }
    }

    @Override
    public void scheduleAsyncJob(JobEntity jobEntity) {
        callJobProcessors(JobProcessorContext.Phase.BEFORE_CREATE, jobEntity);
        jobServiceConfiguration.getJobEntityManager().insert(jobEntity);
        triggerExecutorIfNeeded(jobEntity);
    }
```

执行时先按编号重读，行不在就跳过。处理器和删行在同一个事务里（非事务处理器另走三段，见 `Z26-02`）：

<!-- src: modules/flowable-job-service/src/main/java/org/flowable/job/service/impl/asyncexecutor/DefaultJobManager.java:492-497 -->
```java
    protected void executeMessageJob(JobEntity jobEntity) {
        executeJobHandler(jobEntity);
        if (jobEntity.getId() != null) {
            jobServiceConfiguration.getJobEntityManager().delete(jobEntity);
        }
    }
```

进程中途没了，行还在，只是带着锁。另有线程定时找锁已到期的行，把锁清掉，让它能再被取到：

<!-- src: modules/flowable-job-service/src/main/java/org/flowable/job/service/impl/asyncexecutor/ResetExpiredJobsCmd.java:40-49 -->
```java
    @Override
    public Void execute(CommandContext commandContext) {
        for (String jobId : jobIds) {
            JobInfoEntity job = jobEntityManager.findById(jobId);
            if (job !=  null) {
                jobServiceConfiguration.getJobManager().unacquire(job);
            }
        }
        return null;
    }
```

几个要知道的点：

- 启动时不先扫完。`AsyncJobExecutorConfiguration` 里锁时长缺省 1 小时，复位线程每 1 分钟看一次，所以宕机时手里那批作业可能要等约一小时。
- 复位只清认领人和到期时间，不减重试次数。次数在执行抛错、走失败处理时才减，缺省共 3 次，用完进死信表。
- 处理器抛错时整个事务回滚，删行也回滚。库外已经发出的请求收不回。

## 实现者写什么

实现者写处理器，按类型名登记。发事件节点是一个例子：没要求同步发送时不当场发，只建作业（可触发的另订阅回执事件）就返回，作业执行时再进这个节点才真正发出。

<!-- src: modules/flowable-engine/src/main/java/org/flowable/engine/impl/bpmn/behavior/SendEventTaskActivityBehavior.java:90-100 -->
```java
        boolean executedAsAsyncJob = Boolean.TRUE.equals(commandContext.getAttribute(AsyncSendEventJobHandler.TYPE));
        boolean sendSynchronously = sendEventServiceTask.isSendSynchronously() || executedAsAsyncJob;
        if (!sendSynchronously) {
            JobService jobService = processEngineConfiguration.getJobServiceConfiguration().getJobService();

            JobEntity job = JobUtil.createJob(executionEntity, sendEventServiceTask, AsyncSendEventJobHandler.TYPE, processEngineConfiguration);

            jobService.createAsyncJob(job, true);
            jobService.scheduleAsyncJob(job);

        } else {
```

异步设变量（`Z14-07`）是同一个结构：请求线程把变量存成暂存行，同一事务建作业；作业取出这个执行的全部暂存行，写成正式变量后删掉。暂存行没有序号。

## 写错了谁来拦

编译和启动时不查。执行时发现类型没登记处理器，抛错，按失败处理走重试和死信。

<!-- src: modules/flowable-job-service/src/main/java/org/flowable/job/service/impl/asyncexecutor/DefaultJobManager.java:552-562 -->
```java
                JobHandler jobHandler = jobHandlers.get(jobEntity.getJobHandlerType());
                if (jobHandler != null) {
                    jobHandler.execute(jobEntity, jobEntity.getJobHandlerConfiguration(), variableScope, getCommandContext());
                } else {
                    throw new FlowableException("No job handler registered for type " + jobEntity.getJobHandlerType() + 
                                    " in job config for engine: " + jobServiceConfiguration.getEngineName() + " for " + jobEntity);
                }

            } else {
                throw new FlowableException("No job handler registered for type " + jobEntity.getJobHandlerType() +
                                " in job config for engine: " + jobServiceConfiguration.getEngineName() + " for " + jobEntity);
```

## 照着写

### 规则

1. 业务改动和作业行在同一个本地事务里写；提交以后才执行，执行的只是从库里读出来的行。检查：让审批事务回滚，下游收不到请求。
2. 类型在启动时登记齐，库里有没登记的类型就启动失败。每个类型写明：调用、查证办法（查不了就回「查不清」）、放弃时怎么收拾（可写「无需」）、对方记幂等键多久（不认重复写 0；永久记、如靠唯一约束认重复的写 `Handler.FOREVER`）、一次调用时限、告警时限；认重复的类型要 `告警时限 + 一轮耗时 + 调用时限 < 保留期`，一轮耗时按一轮行数上限 × 最长调用时限算。检查：少填一项或式子不成立，装配失败。
3. 认领时写下令牌和锁到期时间，同时记一次尝试；锁时长大于调用时限；收尾和记失败都要带令牌，对不上就什么也不写。检查：锁过期被别人接手后，旧执行者的收尾不生效；让进程每次在调用中被杀，尝试次数照样增加并最终转人工。
4. 库外调用放在事务外。幂等键由作业行主键得出（加固定前缀；主键不许回收重用），重做、人工处理后都不换键；接收方要记下见过的键，重复的回原结果。检查：调完、删行前杀进程，重启后下游收到同一个键。
5. 每次调用前先定能不能直接调：认重复的，`现在 − 建行时刻 + 调用时限 < 保留期` 才直接调（永久记键的恒成立，行多旧都不用先查证就能重发，次数上限仍按规则 6）；不认重复的，只有从没可能发出过（第一次尝试）才直接调。否则先查证：做过就收尾，明确没做过才重发，查不清转人工；「查无记录」算查不清。转人工后人确认对方确实没做过的，走单独的重发入口：记下谁、什么时候确认的，键不换，次数清零、年龄从确认时刻重新算，下一次直接调；再失败照本条和规则 6 处理，可能又回到待人工。检查：放一行超龄作业，没有直接调用；不认重复的超时一次后，不再直接调用；超龄转人工的行确认后重发，直接调用，调成功就删行。
6. 失败分三种：确定没送到（连不上、熔断、维护中）退还这次次数，隔一会儿再来；确定做不成直接转人工；其余记次数，间隔翻倍、封顶。声明要扛多久的停机，启动时算：各次间隔之和不小于它。次数用完标「待人工」，行不删；告警发出去了才算通知到。成功时删行和后续作业在同一事务里写。检查：下游连不上停半天（没超过保留期），没有一行转人工；把次数调小到撑不过声明的时长，装配失败。
7. 启动先校验再立即跑一轮，之后定时跑。提交后的催办只是加快：队列有界、满了就丢，靠定时那轮捞。超过告警时限还没做完的要告警；告警单独一步、单独线程，不排在调用后面。检查：卡住下游连续审批很多单，排队的任务不超过 1 个，告警照常发出。
8. 同一张单子的几件事要按次序生效时，行带序号，每张单子只认领最早的那一行。检查：连写两次变更，前一次没做完时后一次不开始。

### 骨架

示意（Java 21）。已编译，并用内存实现跑过 58 项检查，规则 1 到 8、多线程认领、永久记键、人工重发（含并发、再失败）、调用卡住时告警照发都打到了；每 5 秒的定时轮、真实数据库没有跑，进程被杀只用「认领后不收尾」模拟。`Db` 是内存实现，上线换成数据库：`tx` 是一个本地事务，审批单和作业表在同一个库，时间用数据库的钟。

<!-- skel -->
```java
import java.time.Duration; import java.util.*;
import java.util.concurrent.*; import java.util.function.*;
enum Seen { DONE, NOT_DONE, UNKNOWN }  record Next(String type, String ref) {}  // 查无记录回 UNKNOWN：对方也可能忘了；Next 是后续作业
class Unavailable extends RuntimeException {} class Rejected extends RuntimeException {}  // 确定没送到；确定做不成
record Job(long seq, String type, String ref, long createdAt, long dueAt, String token, int attempts, boolean human, boolean alerted) {
    Job with(long due, String tok, int n, boolean h, boolean a) { return new Job(seq, type, ref, createdAt, due, tok, n, h, a); }
}
// 规则 2：一个类型要声明的东西；keyKept 为 0 表示对方不认重复
record Handler(BiConsumer<String, Job> call, Function<String, Seen> probe, Function<Job, List<Next>> then,
               Consumer<Job> cancel, Duration keyKept, Duration timeout, Duration alertAfter) {
    static final Duration FOREVER = Duration.ofMillis(Long.MAX_VALUE);   // 对方永久记键
    Handler { for (Object o : new Object[] {call, probe, then, cancel, keyKept, timeout, alertAfter}) Objects.requireNonNull(o); }
}
record Retry(int maxAttempts, Duration base, Duration cap, Duration mustRide) {
    Retry {                                               // 规则 6：间隔之和撑不过声明的停机时长就不启动
        long ride = 0; for (int n = 1; n < maxAttempts; n++) ride += delayMillis(n, base, cap);
        if (ride < mustRide.toMillis()) throw new IllegalStateException("重试撑不过停机，只有毫秒 " + ride);
    }
    static long delayMillis(int n, Duration base, Duration cap) { return Math.min(cap.toMillis(), base.toMillis() << Math.min(n - 1, 20)); }
}
final class Db {
    final Map<String, String> approvals = new HashMap<>();
    final Map<Long, Job> jobs = new TreeMap<>(); private long seq; final List<String> confirmed = new ArrayList<>();  // 谁、何时确认重发
    synchronized <T> T tx(Supplier<T> work) {
        var a = new HashMap<>(approvals); var j = new TreeMap<>(jobs);
        try { return work.get(); }
        catch (RuntimeException e) { approvals.clear(); approvals.putAll(a); jobs.clear(); jobs.putAll(j); throw e; }
    }
    void add(Next n, long now) { jobs.put(++seq, new Job(seq, n.type(), n.ref(), now, now, null, 0, false, false)); }  // 只在 tx 里调
}
final class Outbox {
    static final Duration LEASE = Duration.ofMinutes(1), AWAY = Duration.ofSeconds(30); static final int BATCH = 50;
    private final Db db; private final Map<String, Handler> handlers; private final Retry retry; private final LongSupplier clock; private final Consumer<String> alarm;
    Outbox(Db db, Map<String, Handler> handlers, Retry retry, LongSupplier clock, Consumer<String> alarm) {
        this.db = db; this.handlers = Map.copyOf(handlers); this.retry = retry; this.clock = clock; this.alarm = alarm;
        Duration round = handlers.values().stream().map(Handler::timeout).max(Duration::compareTo).orElse(Duration.ZERO).multipliedBy(BATCH);
        handlers.forEach((type, h) -> {          // 规则 2、3：时间参数要算得拢，一轮耗时从余量里扣
            if (h.timeout().compareTo(LEASE) >= 0 || (!h.keyKept().isZero() && h.alertAfter().plus(round).plus(h.timeout()).compareTo(h.keyKept()) >= 0))
                throw new IllegalStateException("时间参数不成立: " + type);
        });
        db.tx(() -> List.copyOf(db.jobs.values())).forEach(j -> { if (!handlers.containsKey(j.type())) throw new IllegalStateException("没登记的作业类型: " + j.type()); });
    }
    void runOnce() {
        Job c; for (int i = 0; i < BATCH && (c = claim()) != null; i++) run(c); }
    void alertOnce() {                               // 规则 7：单独一步，不等调用
        for (Job j : db.tx(() -> db.jobs.values().stream().filter(this::stuck).limit(100).toList()))
            try {                                // 规则 6、7：告警发出去才记已告警；一条发不出去不挡别的
                alarm.accept((j.human() ? "待人工 " : "超时未完成 ") + j.ref() + " #" + j.seq());
                db.tx(() -> db.jobs.computeIfPresent(j.seq(), (k, x) -> x.human() == j.human() ? x.with(x.dueAt(), x.token(), x.attempts(), x.human(), true) : x));
            } catch (RuntimeException e) { System.err.println("告警没发出去 " + e); }
    }
    private boolean stuck(Job j) { return !j.alerted() && (j.human() || clock.getAsLong() - j.createdAt() > handlers.get(j.type()).alertAfter().toMillis()); }
    private Job claim() {
        long now = clock.getAsLong(); return db.tx(() -> {
            Set<String> seen = new HashSet<>();
            for (Job j : db.jobs.values()) {              // 按 seq 从小到大
                if (!seen.add(j.ref()) || j.human() || j.dueAt() > now) continue;   // 规则 8
                Job c = j.with(now + LEASE.toMillis(), UUID.randomUUID().toString(), j.attempts() + 1, false, j.alerted());  // 规则 3：令牌、锁、次数一起写
                db.jobs.put(c.seq(), c); return c;
            }
            return null; });
    }
    private void run(Job j) {
        Handler h = handlers.get(j.type()); String key = "job-" + j.seq(); boolean done = false;   // 规则 4：同一行永远同一个键；done：对方已做成
        if (j.attempts() > retry.maxAttempts()) { release(j, 0, j.attempts(), true); return; }   // 规则 3：前几次都没走到记失败
        try {
            boolean mustProbe = h.keyKept().isZero() ? j.attempts() > 1        // 规则 5：以前可能发出过
                    : clock.getAsLong() - j.createdAt() + h.timeout().toMillis() >= h.keyKept().toMillis();  // 键可能已被忘了
            Seen s = mustProbe ? h.probe().apply(key) : Seen.NOT_DONE;
            if (s == Seen.UNKNOWN) { release(j, 0, j.attempts(), true); return; }
            if (s == Seen.NOT_DONE) h.call().accept(key, j);        // 规则 4：此时不在事务里
            done = true; finish(j, h.then().apply(j));              // 查到做过的，后续作业照样写
        } catch (Rejected e) { release(j, 0, j.attempts(), true);
        } catch (RuntimeException e) {   // 规则 6：做成之前的「没送到」才退还次数
            if (e instanceof Unavailable && !done) release(j, AWAY.toMillis(), j.attempts() - 1, false);
            else release(j, Retry.delayMillis(j.attempts(), retry.base(), retry.cap()), j.attempts(), j.attempts() >= retry.maxAttempts());
        }
    }
    private void finish(Job j, List<Next> next) {         // 规则 6：删行和后续作业在一个事务里
        for (Next n : next) if (!handlers.containsKey(n.type())) throw new IllegalStateException("没登记的作业类型: " + n.type());
        db.tx(() -> {
            if (!mine(j)) return false;                   // 规则 3：已被别人接手
            db.jobs.remove(j.seq()); next.forEach(n -> db.add(n, clock.getAsLong())); return true; });
    }
    private boolean mine(Job j) { Job cur = db.jobs.get(j.seq()); return cur != null && cur.human() == j.human() && Objects.equals(cur.token(), j.token()); }
    private void release(Job j, long delay, int attempts, boolean human) {   // 新转人工的要再告警一次
        db.tx(() -> mine(j) ? db.jobs.put(j.seq(), j.with(clock.getAsLong() + delay, null, attempts, human, !human && db.jobs.get(j.seq()).alerted())) : null);
    }
    void resend(long seq, String who) {                  // 规则 5：人已确认对方没做过；键不换，按刚建的行重新算
        Objects.requireNonNull(who); long now = clock.getAsLong(); db.tx(() -> {
            Job j = db.jobs.get(seq); if (j == null || !j.human()) throw new IllegalStateException("不是待人工的作业: " + seq);
            db.jobs.put(seq, new Job(seq, j.type(), j.ref(), now, now, null, 0, false, false)); return db.confirmed.add(seq + " " + who + " " + now);
        });
    }
    void giveUp(long seq) {                               // 人工放弃：先做这个类型声明的收拾，再删行
        Job j = db.tx(() -> db.jobs.get(seq)); if (j == null || !j.human()) throw new IllegalStateException("不是待人工的作业: " + seq);
        handlers.get(j.type()).cancel().accept(j); finish(j, List.of()); }
}
interface Downstream { void send(String idemKey, String approvalId); Seen lookup(String idemKey); }  // 实现要自带超时，超时抛异常
final class ApprovalService {                             // 装配和调用方
    private final Db db; private final Outbox outbox; private final ExecutorService after = new ThreadPoolExecutor(1, 1, 0, TimeUnit.SECONDS,   // 规则 7：最多排 1 个，满了丢
            new ArrayBlockingQueue<>(1), new ThreadPoolExecutor.DiscardPolicy());
    ApprovalService(Db db, Downstream downstream) {
        this.db = db;
        Handler notify = new Handler((key, job) -> downstream.send(key, job.ref()), downstream::lookup,
                job -> List.of(), job -> {}, Duration.ofHours(24), Duration.ofSeconds(10), Duration.ofHours(1));  // 没有后续，放弃时无需收拾
        Retry retry = new Retry(21, Duration.ofSeconds(2), Duration.ofMinutes(10), Duration.ofHours(2));  // 间隔之和约 2 小时 7 分
        outbox = new Outbox(db, Map.of("notify", notify), retry, System::currentTimeMillis, System.err::println);
        var timers = Executors.newScheduledThreadPool(2);   // 规则 7：调用、告警各占一个线程，启动立即各跑一轮，之后每 5 秒
        for (Runnable step : List.<Runnable>of(outbox::runOnce, outbox::alertOnce))  // 连 Error 也接住，免得定时器停掉
            timers.scheduleWithFixedDelay(() -> { try { step.run(); } catch (Throwable e) { System.err.println("本轮失败 " + e); } }, 0, 5, TimeUnit.SECONDS);
    }
    boolean approve(String id) {
        boolean changed = db.tx(() -> {
            if (!db.approvals.replace(id, "PENDING", "APPROVED")) return false;   // 重复点通过不再建行
            db.add(new Next("notify", id), System.currentTimeMillis()); return true; });  // 规则 1
        if (changed) after.execute(outbox::runOnce); return changed;   // 规则 1：提交以后才提示后台线程
    }
}
```

### 边界情况

- 空单号或单子不是待审批：`approve` 返回 `false`，不建行。没有作业时一轮什么也不做。
- 重复点通过：状态条件挡住，只有一行。重复执行同一行：同一个幂等键。接收方怎么认重复是对方那一侧的事，见 [收件记录](../../own/x8/S54-callback-inbox.md)的认重复部分。
- 对方不认重复：`keyKept` 填 `Duration.ZERO`。超时一次后不再直接发，先查；查也查不了的，`probe` 固定回 `UNKNOWN`，即转人工。
- 多实例：靠认领时的令牌；内存版用一把锁代替，数据库里用带条件的更新，看影响行数。
- 下游超时、结果不明：按失败记，带原键再发；超过保留期改走查证。查到做过的不再调用，后续作业照样写（所以后续作业由 `then` 从作业行算出，不靠调用返回值）。
- 下游整体不可用：`send` 抛 `Unavailable`，次数不扣，每 30 秒再试，保留期以内停多久都不转人工，超过告警时限告警。停过了保留期后恢复，先查证；从没送到的行对方查无记录，会转人工。分不清送没送到的异常（读超时）不能抛 `Unavailable`。调用做成之后的步骤抛它，照普通失败记次数。
- 单独一件一直抛 `Unavailable`：次数到不了上限，只告警一次，同一单子后面的行停住；认重复且有期限的过了保留期、查证回「查不清」才转人工，永久记键的不转。
- 认不出是停机的失败：21 次、2 秒起翻倍封顶 10 分钟，间隔合计 7622 秒，扛得住 2 小时；超过就转人工。
- 后续作业的类型没登记：整个收尾回滚，按失败处理。告警发送抛错：跳过这条，下一轮再发。
- 数量：锁 1 分钟，调用时限 10 秒。一轮最多串行 50 次调用，对方慢时一轮约 50 × 10 秒 ≈ 8 分钟：告警走另一个线程不等它（最多晚 5 秒扫描间隔），但到点的重试要排到这一轮之后，扛停机和保留期的余量要先扣掉这一段。告警一次最多 100 条，量大就多开实例。数据库里认领和挑告警用带条件和 `limit` 的查询，别整表读出来。停机类型的行每 30 秒轮回来、按序号排在前面，积到几百行会挤住后建的行（推断）。
- 长时间运行：成功即删行，表里只剩没做完和待人工的。要留发送记录，在 `finish` 的同一事务里另写历史表。
- 进程每次在调用中被杀：次数在认领时已记，超过上限就不再调用，直接转人工。
- 待人工这里只是行上的 `human` 标记。要状态、历史、挪回给新次数，换成 [死信表](../x7/S46-dead-letter-and-move-back.md)，代替本页的转人工和 `giveUp`，不要两套并存。配置错（密钥失效这类）要停下不取任务，也见那一页。
- 人工确认没做过要重发：`resend(行号, 谁)`，确认记录在 `confirmed`；不能凭猜，确认错了就重复生效。查实已经做过、只需删行的入口业务里要加。两人同时调 `giveUp`，收拾动作可能做两次，`cancel` 要可重复；同一行的 `giveUp` 和 `resend` 业务里要互斥。
- 只有一张单子最早的一行能被认领：它待人工时，同一单子后面的行一起停住。
- 内存版的 `tx` 只回滚这两张表，也没有落盘，不能原样上线。

### 和规格卡不一样的地方

- 规格卡要求恢复完才对外服务。这里照本页：启动立即跑一轮，但不挡请求。单子状态已经定了，新请求改不了待发的内容。要做的事会和新请求抢同一份数据时，听规格卡。
- 规格卡写两条记录（意图、完成）。这里照本页：完成就是在事务里删掉这一行。前提是靠业务状态挡重复提交；挡不住的要留完成记录。
- Flowable 把处理器放在删行的同一事务里。只改本库的处理器可以这么写；有库外调用时听规格卡和本页骨架：调用在事务外，带幂等键。
- Flowable 靠锁到期复位、复位不计次数，库外调用不要求幂等键，重做前不比作业年龄；下游不可用同样扣次数。业务代码听规格卡和本页规则 3 到 6。
- 规格卡要求未登记的类型启动就失败、每种类型声明取消办法。Flowable 执行到时才报没有处理器，走重试和死信；没有按类型声明的取消办法。业务代码听规格卡和本页规则 2。
