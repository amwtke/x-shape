# 慢调用放事务外，做完再开事务落结果（非事务作业）

[← 返回](README.md) · [规格卡](../../../shapes/examples/P01-myluncher.md) · 实例 [`Z26-02`](cases/Z26-02.md)，部分（只有两步、顺序写死、不撤销） · [直接看「照着写」](#照着写)

## 什么时候照它写

一步要调外部接口，几十秒才回来，不能一直占着数据库连接和行锁。
业务例子：合同审批通过后调电子签章服务盖章，回来后把章件号写进审批单、流转到下一步。
别用：调用很快又只写本库，一个事务做完就行。对方只会过很久回调你，用等回调的订阅（[X12](../x12/README.md)）。

## 框架固定的流程

作业线程按类型找处理器。实现了 `NonTransactionalJobHandler` 的走两段分支，其余的整个包在一个事务里。

<!-- src: modules/flowable-job-service/src/main/java/org/flowable/job/service/impl/asyncexecutor/ExecuteAsyncRunnable.java:134-146 -->
```java
            boolean jobHandled = false;
            if (job instanceof JobEntity) { // only instances of JobEntity can be made non-transactional
                Map<String, JobHandler> jobHandlers = jobServiceConfiguration.getJobHandlers();
                JobHandler jobHandler = jobHandlers.get(job.getJobHandlerType());

                if (jobHandler instanceof NonTransactionalJobHandler nonTransactionalJobHandler) {
                    jobHandled = handleNontransactionalJob(nonTransactionalJobHandler, unlock);
                }
            }

            if (!jobHandled) {
                handleTransactionalJob(unlock);
            }
```

两段分支：事务外做事，派发成功事件，再开一个命令把收尾、解除排他锁、删作业放进同一个事务。

<!-- src: modules/flowable-job-service/src/main/java/org/flowable/job/service/impl/asyncexecutor/ExecuteAsyncRunnable.java:180-212 -->
```java
    protected boolean handleNontransactionalJob(NonTransactionalJobHandler<Object> jobHandler, boolean unlock) {

        JobProcessorUtil.callJobProcessors(jobServiceConfiguration, JobProcessorContext.Phase.BEFORE_EXECUTE, (JobEntity) job);

        // If an exception is thrown during job handler exception, it goes up and will be caught in the general exception handling.
        // The delete at the end won't happen in that case.

        Object nonTransactionalOutput = jobHandler.executeNonTransactionally((JobEntity) job, job.getJobHandlerConfiguration());

        FlowableEventDispatcher eventDispatcher = jobServiceConfiguration.getEventDispatcher();
        if (eventDispatcher != null && eventDispatcher.isEnabled()) {
            eventDispatcher.dispatchEvent(FlowableJobEventBuilder.createEntityEvent(FlowableEngineEventType.JOB_EXECUTION_SUCCESS, job),
                    jobServiceConfiguration.getEngineName());
        }

        // The delete still needs to happen in a new transaction
        jobServiceConfiguration.getCommandExecutor().execute(commandContext -> {
            jobHandler.afterExecute((JobEntity) job, job.getJobHandlerConfiguration(), nonTransactionalOutput, commandContext);

            if (unlock) {
                // Part of the same transaction to avoid a race condition with the
                // potentially new jobs (wrt process instance locking) that are created
                // during the execution of the original job
                new UnlockExclusiveJobCmd((Job) job, jobServiceConfiguration).execute(commandContext);
            }

            jobServiceConfiguration.getJobEntityManager().delete((JobEntity) job);
            return null;
        });

        return true;

    }
```

任何一段抛错都进失败处理，后面的全不跑，走不到删作业。

<!-- src: modules/flowable-job-service/src/main/java/org/flowable/job/service/impl/asyncexecutor/ExecuteAsyncRunnable.java:165-171 -->
```java
        } catch (Throwable exception) {
            try {
                handleFailedJob(exception);
            } finally {
                observation.executionError(exception);
            }
        }
```

事务外做成、收尾之前进程没了，作业还在，之后会再执行一次。所以事务外那段要能重做。

## 实现者写什么

事务外的方法只拿到作业和配置串，没有 `CommandContext`，结果用返回值交给 `afterExecute`。`afterExecute` 默认什么也不做。

<!-- src: modules/flowable-job-service/src/main/java/org/flowable/job/service/impl/nontx/NonTransactionalJobHandler.java:30-57 -->
```java
    @Override
    default void execute(JobEntity job, String configuration, VariableScope variableScope, CommandContext commandContext) {
        throw new UnsupportedOperationException();
    }

    /**
     * Execute the job handler logic outside a transaction.
     * If the handler needs to execute certain login transactionally,
     * it can return some output and that use that in the {@link #afterExecute(JobEntity, String, Object, CommandContext)} (which gets executed in a transaction).
     *
     * @param job the job that is being executed
     * @param configuration the job handler configuration
     * @return the result of the non-transactional execution
     */
    Output executeNonTransactionally(JobEntity job, String configuration);

    /**
     * Method invoked with the result from {@link #executeNonTransactionally(JobEntity, String)}.
     * This should be used when the result of the non-transactional execution should be executed in a transaction.
     *
     * @param job The job that is being executed
     * @param configuration the job configuration
     * @param output the output from the non-transactional execution
     * @param commandContext the command context of the current transaction
     */
    default void afterExecute(JobEntity job, String configuration, Output output, CommandContext commandContext) {
        // Nothing to do by default
    }
```

处理器按类型名登记，和普通作业处理器一样。框架主代码里没有现成实现。

## 写错了谁来拦

- 走了普通的 `execute`：抛 `UnsupportedOperationException`。手工执行作业的接口走的就是普通 `execute`。
- 事务外那段不能重做、自己去开库操作、或跑得超过作业锁期限：没有检查。

## 照着写

### 规则

1. 触发方在同一个事务里只改状态、插一条作业，不调外部。检查：审批事务里没有网络调用。
2. 认领作业是一个短事务：写上认领号和到期时刻，到期别人能接走。检查：两个线程同时取，只有一个拿到。
3. 外部调用在事务外，超时明显短于租约。检查：超时配得不小于租约时启动失败。
4. 外部调用带固定的幂等号（作业号），重做拿同一个号。检查：收尾前停掉进程再跑，只盖一次章。
5. 事务外那段只拿入参、用返回值交结果，拿不到库操作对象。检查：`call` 的参数里没有表。
6. 收尾在一个事务里：先核对认领号还是自己的，再落结果、删作业；不是自己的整个丢弃。检查：租约过期被别人接走后，旧线程什么也写不进去。
7. 收尾时重查业务状态，已撤回的单子不许往下流转。检查：调用期间撤回，单子仍是撤回。
8. 失败记次数、退避后重来，超限转人工；超时算结果不明，不记成业务失败。检查：连续失败到上限，作业停下并能查到。

### 骨架

示意（Java 21）。已编译运行：内存表上跑了 17 个用例，规则 1 到 4、6 到 8 和下面已处理的边界走到，含 16 线程抢同一条作业；规则 5 由类型保证，没有单独用例。进程中断是用抛异常模拟的；真数据库的事务回滚和行锁没有跑。

<!-- skel -->
```java
import java.time.*;
import java.util.*;
import java.util.function.*;
enum FormState { SEALING, SEALED, WITHDRAWN, MANUAL }
final class Form { FormState state = FormState.SEALING; String sealNo; }
final class Job {
    final String id, type, formId; // id 同时当幂等号
    String owner; Instant until = Instant.MIN; int failures; boolean dead;
    Job(String id, String type, String formId) { this.id = id; this.type = type; this.formId = formId; }
}
final class Tables { final Map<String, Form> forms = new HashMap<>(); final Map<String, Job> jobs = new LinkedHashMap<>(); }
// 内存版不回滚，写法上先查后改；上线换成数据库事务
final class Db { private final Tables tables = new Tables();
    synchronized <T> T tx(Function<Tables, T> work) { return work.apply(tables); }
}
interface SlowJob { // 规则 5：事务外只拿入参，结果用返回值交出去
    String call(String idempotencyKey, String formId, Duration timeout) throws Exception;
    void apply(Form form, String output);
}
final class SlowJobRunner {
    private final Db db;
    private final Clock clock; private final Duration lease, timeout;
    private final int maxFailures;
    private final Map<String, SlowJob> handlers = new HashMap<>();

    SlowJobRunner(Db db, Clock clock, Duration lease, Duration timeout, int maxFailures,
                  Map<String, SlowJob> byType) {
        // 规则 3：超时要短于租约，留出收尾的时间
        if (timeout.multipliedBy(2).compareTo(lease) > 0) throw new IllegalArgumentException("超时太长");
        if (maxFailures < 1 || byType.isEmpty()) throw new IllegalArgumentException("配置不全");
        this.db = db; this.clock = clock; this.lease = lease; this.timeout = timeout; this.maxFailures = maxFailures;
        handlers.putAll(byType);
    }
    private static void log(String what) { System.getLogger("seal").log(System.Logger.Level.WARNING, what); }
    private record Claim(String jobId, String type, String formId, String token) {}
    boolean runOne() {
        // 规则 2：认领是一个短事务
        Claim c = db.tx(t -> { Instant now = clock.instant();
            for (Job j : t.jobs.values()) {
                // 规则 7：已撤回的单子不再调外部
                if (j.dead || j.until.isAfter(now) || t.forms.get(j.formId).state != FormState.SEALING) continue;
                j.owner = UUID.randomUUID().toString(); j.until = now.plus(lease);
                return new Claim(j.id, j.type, j.formId, j.owner);
            }
            return null;
        });
        if (c == null) return false;
        try {
            SlowJob handler = handlers.get(c.type());
            if (handler == null) throw new IllegalStateException("没有处理器: " + c.type());
            // 规则 3、4：事务外调用，带超时；幂等号固定用作业号
            finish(c, handler, handler.call(c.jobId(), c.formId(), timeout));
        } catch (Exception | Error e) {
            if (e instanceof InterruptedException) Thread.currentThread().interrupt();
            // 规则 8：超时也走这里，只记次数
            log("作业失败 " + c.jobId() + " " + e);
            fail(c);
        }
        return true;
    }
    private void finish(Claim c, SlowJob handler, String out) {
        db.tx(t -> {
            // 规则 6：认领号对不上就整个丢弃；落结果和删作业同一个事务
            Job j = t.jobs.get(c.jobId());
            if (j == null || !c.token().equals(j.owner)) return false;
            // 规则 7：收尾时重查业务状态
            Form form = t.forms.get(c.formId());
            if (form != null && form.state == FormState.SEALING) handler.apply(form, out); else log("单子已不在盖章中，章件号 " + out);
            t.jobs.remove(c.jobId());
            return true;
        });
    }
    private void fail(Claim c) {
        db.tx(t -> {
            Job j = t.jobs.get(c.jobId());
            if (j == null || !c.token().equals(j.owner)) return false;
            // 规则 8：退避重来，超限转人工
            j.owner = null; j.failures++;
            j.until = clock.instant().plusSeconds(30L * j.failures);
            if (j.failures >= maxFailures) {
                j.dead = true;
                Form form = t.forms.get(j.formId);
                if (form != null && form.state == FormState.SEALING) form.state = FormState.MANUAL;
            }
            return true;
        });
    }
}
interface SealService { // 同一个 key 重复调用返回同一个章件号
    String seal(String key, String formId, Duration timeout) throws Exception;
}
final class ContractApproval {
    private final Db db; ContractApproval(Db db) { this.db = db; }
    void approve(String formId) {
        // 规则 1：同一个事务里只改状态、插作业
        db.tx(t -> {
            if (t.forms.putIfAbsent(formId, new Form()) != null) return false;
            t.jobs.put("seal-" + formId, new Job("seal-" + formId, "seal", formId));
            return true;
        });
    }
    boolean withdraw(String formId) {
        // 规则 7：撤回在事务里改状态，盖章中的单子才撤得掉
        return db.tx(t -> {
            Form form = t.forms.get(formId);
            boolean ok = form != null && form.state == FormState.SEALING;
            if (ok) form.state = FormState.WITHDRAWN;
            return ok;
        });
    }
    static SlowJobRunner runner(Db db, SealService seals) {
        SlowJob job = new SlowJob() {
            public String call(String key, String formId, Duration timeout) throws Exception {
                return seals.seal(key, formId, timeout); }
            public void apply(Form form, String sealNo) { // 空章件号当失败
                form.sealNo = Objects.requireNonNull(sealNo); form.state = FormState.SEALED; }
        };
        return new SlowJobRunner(db, Clock.systemUTC(), Duration.ofMinutes(5), Duration.ofSeconds(90), 5, Map.of("seal", job));
    }
}
```

### 边界情况

- 空输入或 null：骨架没有处理单号校验，放在 `approve` 开头；外部返回空章件号在 `apply` 里拒收。
- 重复或重入：同一单重复 `approve` 只插一次作业；重做靠作业号当幂等号。
- 并发：认领是一个事务，收尾和记失败都先比认领号。撤回走 `withdraw`，在事务里改状态。换成数据库时，收尾重查单子要锁住那一行或带状态条件更新。
- 失败或超时后结果不明：按失败重试（`Error` 和线程中断也计一次，中断标记保留），同一个幂等号；对方不支持幂等时，重做前先按单号查一次（骨架没有处理）。转人工的单子可能其实已经盖了章。
- 数量或时间上限：失败有上限；超时靠 `SealService` 实现遵守。进程反复被杀时次数不增加，要另加认领次数上限（骨架没有处理）。
- 长时间运行：调用超过租约时旧结果被丢弃、别人重做。要跑很久的调用得续租（骨架没有处理）。已撤回单子盖出的章要业务里安排作废。

### 和规格卡不一样的地方

- 规格卡是按顺序号登记的一串步骤、用上下文传话；这里只有写死的两段，用返回值传话。这里照本页：分段的目的是划事务边界，不是为了增减步骤。
- 规格卡异常记进上下文后中止；这里照本页：抛错走统一的失败处理，重试或转人工。
- 框架靠约定要求事务外那段可重做、不撤销。业务代码照本页的规则 4、6、7。
