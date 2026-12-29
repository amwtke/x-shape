# 失败扣次数，用完进死信表，可挪回（DefaultJobManager）

[← 返回](README.md) · [规格卡 S46](../../../shapes/S46-dead-letter.md) · [规格卡 S44](../../../shapes/S44-backoff-retry.md) · 实例 [`Z27-18`](cases/Z27-18.md)，部分；[`Z14-02`](cases/Z14-02.md)、[`Z28-06`](cases/Z28-06.md)，部分

属于 S46 死信转存，前半段是「次数记在任务行上」的 S44。本页只讲落库的次数、挪表、人工挪回。消息队列上「写成了才确认原消息」见 [转死信](../../spring-cloud/x7/S46-dead-letter.md)，失败的不堵后面见 [延时重试队列](../../own/x7/S46-delayed-retry-queue.md)。

## 什么时候照它写

后台任务失败了隔一会儿再跑，进程重启也要接着数；次数用完挪到一边，人看过以后再给几次机会。业务例子：报销单审批通过后调付款系统，连续失败的进死信表，财务查清账户问题后点「重新执行」。
什么时候别用：有人当场等结果（直接返回错误）；撞车重做，改用 [重读重做](S13-retry-on-version-conflict.md)。

## 框架固定的流程

作业失败后，另起一个事务记账，业务事务回滚不影响它：

<!-- src: modules/flowable-job-service/src/main/java/org/flowable/job/service/impl/asyncexecutor/DefaultAsyncRunnableExecutionExceptionHandler.java:54-59 -->
```java
                CommandConfig commandConfig = jobServiceConfiguration.getCommandExecutor().getDefaultConfig().transactionRequiresNew();
                FailedJobCommandFactory failedJobCommandFactory = jobServiceConfiguration.getFailedJobCommandFactory();
                Command<Object> cmd = failedJobCommandFactory.getCommand(job.getId(), exception);

                LOGGER.trace("Using FailedJobCommandFactory '{}' and command of type '{}'", failedJobCommandFactory.getClass(), cmd.getClass());
                jobServiceConfiguration.getCommandExecutor().execute(commandConfig, cmd);
```

节点没配重试周期时：还有次数就变成定时作业，否则挪进死信；次数减一。缺省共 3 次。异步作业缺省 10 秒后再跑；定时器作业是在原到期时间上加 10 秒。

<!-- src: modules/flowable-engine/src/main/java/org/flowable/engine/impl/cmd/JobRetryCmd.java:102-108 -->
```java
            if (job.getRetries() <= 1 || isUnrecoverableException()) {
                newJobEntity = jobService.moveJobToDeadLetterJob(job);
            } else {
                newJobEntity = timerJobService.moveJobToTimerJob(job);
            }

            newJobEntity.setRetries(job.getRetries() - 1);
```

服务任务配了 `failedJobRetryTimeCycle`（如 `R3/PT10M`）时，总次数和间隔从它取。挪进死信是插一行、删原行：

<!-- src: modules/flowable-job-service/src/main/java/org/flowable/job/service/impl/asyncexecutor/DefaultJobManager.java:237-245 -->
```java
    public DeadLetterJobEntity moveJobToDeadLetterJob(AbstractRuntimeJobEntity job) {
        DeadLetterJobEntity deadLetterJob = createDeadLetterJobFromOtherJob(job);
        jobServiceConfiguration.getDeadLetterJobEntityManager().insert(deadLetterJob);
        if (job instanceof TimerJobEntity) {
            jobServiceConfiguration.getTimerJobEntityManager().delete((TimerJobEntity) job);

        } else if (job instanceof JobEntity) {
            jobServiceConfiguration.getJobEntityManager().delete((JobEntity) job);
        } else if (job instanceof ExternalWorkerJobEntity) {
```

人工挪回时由调用者给新次数，插成功了才删死信行。插不进去（作业挂的执行已经不在）返回 `null`，死信留着：

<!-- src: modules/flowable-job-service/src/main/java/org/flowable/job/service/impl/asyncexecutor/DefaultJobManager.java:281-288 -->
```java
            JobEntity executableJob = createExecutableJobFromOtherJob(deadLetterJobEntity);
            executableJob.setRetries(retries);
            boolean insertSuccessful = jobServiceConfiguration.getJobEntityManager().insertJobEntity(executableJob);
            if (insertSuccessful) {
                jobServiceConfiguration.getDeadLetterJobEntityManager().delete(deadLetterJobEntity);
                triggerExecutorIfNeeded(executableJob);
                return executableJob;
            }
```

外部工作者报失败时，次数和间隔由工作者给（次数给负数就是现值减一，不给间隔就马上可再领）：

<!-- src: modules/flowable-job-service/src/main/java/org/flowable/job/service/impl/cmd/ExternalWorkerJobFailCmd.java:57-62 -->
```java
        if (newRetries > 0) {
            externalWorkerJob.setRetries(newRetries);
            externalWorkerJob.setLockOwner(null);
            if (retryTimeout == null) {
                externalWorkerJob.setLockExpirationTime(null);
            } else {
```

## 实现者写什么

业务代码抛 `FlowableUnrecoverableJobException` 表示别再试；配次数和间隔；订阅 `JOB_MOVED_TO_DEADLETTER` 事件（它在挪表的事务里发出）；运维用 `ManagementService` 查、挪回、批量挪回、删除。历史作业只能挪回历史表，异步历史作业扣次数时不设间隔。

放弃就是删行，发取消事件和通用的实体删除事件，不记谁、为什么：

<!-- src: modules/flowable-job-service/src/main/java/org/flowable/job/service/impl/cmd/DeleteDeadLetterJobCmd.java:49-55 -->
```java
    public Object execute(CommandContext commandContext) {
        DeadLetterJobEntity jobToDelete = getJobToDelete(commandContext);

        sendCancelEvent(jobToDelete);

        jobServiceConfiguration.getDeadLetterJobEntityManager().delete(jobToDelete);
        return null;
```

## 写错了谁来拦

死信删除带版本条件（`DeadLetterJob.xml:35`），两人同时挪同一条，后一个事务回滚。没人拦的：传进来的次数是否合理；挪回返回 `null` 时调用者有没有看；死信没人看、越堆越多（没有状态、容量、堆积告警）；可否重试只认那一个专用异常，撞车也扣次数。

## 照着写

### 规则

1. 次数、下次时间、持有凭据（版本号）、租期到期时间都是任务行的列。失败次数只在认领时加一并提交，然后才执行：失败时不再加；租期过了被收回或接手，不退也不再加；认领后占不到并发名额而放回，退掉这一次。和 [过期放回](../x16/S37-claim-with-expiry-and-reset.md)、[按单子占位](../x13/S48-exclusive-lock-per-instance.md) 合着用时，次数听本条。检查：处理到一半杀进程，反复几次后进死信。
2. 记结果是独立事务，带认领时的版本号；改到 0 行说明已被别人接手，本次结果作废。检查：过期被接手后，旧持有者写不进去。
3. 进死信时插死信、删任务在同一事务；提交后才告警，堆积过线也告警。写不进去就留着任务、告警，不再调业务。检查：死信表满时任务没丢。
4. 确定做不成的直接进死信；下游整体不可用、停机打断要退还次数；配置错停下不再取任务；认不出的按暂时的算。检查：下游停一小时，死信不增加。
5. 死信行不删，带状态（待处理、重投中、已重投、已放弃）、固定原因、操作历史；认不出的异常只留类名。检查：重投成功后仍查得到。
6. 挪回只对「待处理」，插任务行和改「重投中」同一事务；次数在 1 到 10 之间；没挪成要告诉操作人。检查：两人同时点，只生成一个任务。
7. 放弃只对「待处理」，记操作人和原因。检查：重投中的放弃不了。
8. 业务按任务号幂等，外部调用带超时；租期长过单次超时加时钟差，启动时校验。检查：同一任务执行两次，只付一笔。

### 骨架

示意（Java 21）。分两块：第一块是任务行、死信和内存存储 `JobStore`；第二块是接着它的另一个文件，放在同一个包里，加了三种异常、付款接口、配置和执行器。下面两块作为同一个目录里的两个文件编译，用内存存储跑过 33 项检查：次数用完进死信、进过死信的再排不生效、人工挪回后从 0 记起、再次进死信、重投成功、下游不可用反复退次数、认领后放回退次数（直接调存储，骨架里没有并发名额）。这次没跑：过期接手、死信表满、堆积告警、放弃成功、配置错、打断、认不出的异常、租期配短、并发挪回和认领、规则 8 里付款方按幂等键去重和调用超时、真数据库的事务、进程真被杀掉。

<!-- skel -->
```java
import java.time.*;
import java.util.*;
import java.util.function.*;

record Job(String id, String claimNo, int attempts, int maxAttempts, Instant due, Instant lockedUntil, long version) {}
enum DeadState { PENDING, REPLAYING, REPLAYED, DISCARDED }
record Dead(Job job, String reason, DeadState state, List<String> history) {
    Dead to(DeadState s, String what) {
        var h = new ArrayList<>(history);
        h.add(Instant.now() + " " + what);
        return new Dead(job, reason, s, List.copyOf(h));
    }
}
/** 每个方法是一个数据库事务；上线换成任务表和死信表，写语句带 where version=?。 */
final class JobStore {
    private final Map<String, Job> jobs = new LinkedHashMap<>();
    private final Map<String, Dead> dead = new LinkedHashMap<>();
    private final int capacity;
    private long claims;
    JobStore(int capacity) { this.capacity = capacity; }
    /** 上线时和「审批通过」同一事务插入。 */
    synchronized void add(Job j) {
        if (!dead.containsKey(j.id())) jobs.putIfAbsent(j.id(), j);               // 规则 6、7：进过死信的只能走挪回
    }
    synchronized Optional<Job> claim(Instant now, Duration lease) {
        for (Job j : jobs.values()) {
            if (j.due().isAfter(now) || (j.lockedUntil() != null && j.lockedUntil().isAfter(now))) continue;
            Job held = new Job(j.id(), j.claimNo(), j.attempts() + 1, j.maxAttempts(), j.due(),
                    now.plus(lease), Math.max(++claims, j.version() + 1));         // 规则 1：只在认领时记次数，接手过期的不另加；凭据不重复
            jobs.put(j.id(), held);
            return Optional.of(held);
        }
        return Optional.empty();
    }
    private boolean holds(Job h) {                                                // 规则 2
        Job now = jobs.get(h.id());
        return now != null && now.version() == h.version();
    }
    synchronized boolean done(Job h) {
        if (!holds(h)) return false;
        jobs.remove(h.id());
        dead.computeIfPresent(h.id(), (k, d) -> d.to(DeadState.REPLAYED, "重投成功"));  // 规则 5：不删
        return true;
    }
    synchronized boolean release(Job h, Instant due, boolean refund) {
        if (!holds(h)) return false;
        jobs.put(h.id(), new Job(h.id(), h.claimNo(), h.attempts() - (refund ? 1 : 0), h.maxAttempts(),
                due, null, h.version() + 1));
        return true;
    }
    /** 死信写不进去时用：次数标成用完，下次认领只补挪表。 */
    synchronized boolean park(Job h, Instant due) {
        if (!holds(h)) return false;
        jobs.put(h.id(), new Job(h.id(), h.claimNo(), h.attempts(), h.attempts(), due, null, h.version() + 1));
        return true;
    }
    synchronized boolean bury(Job h, String reason) {
        if (!holds(h) || (!dead.containsKey(h.id()) && dead.size() >= capacity)) return false;
        Dead old = dead.getOrDefault(h.id(), new Dead(h, reason, DeadState.PENDING, List.of()));
        dead.put(h.id(), new Dead(h, reason, DeadState.PENDING, old.history())
                .to(DeadState.PENDING, "进死信：" + reason));
        jobs.remove(h.id());                                                      // 规则 3：同一事务
        return true;
    }
    synchronized boolean replay(String id, int tries, String operator) {
        if (tries < 1 || tries > 10) throw new IllegalArgumentException("次数要在 1 到 10 之间");
        Dead d = dead.get(id);
        if (d == null || d.state() != DeadState.PENDING) return false;            // 规则 6
        Job old = d.job();
        jobs.put(id, new Job(id, old.claimNo(), 0, tries, Instant.now(), null, old.version() + 1));
        dead.put(id, d.to(DeadState.REPLAYING, operator + " 重投 " + tries + " 次"));
        return true;
    }
    synchronized boolean discard(String id, String operator, String why) {
        Dead d = dead.get(id);
        if (d == null || d.state() != DeadState.PENDING) return false;            // 规则 7
        dead.put(id, d.to(DeadState.DISCARDED, operator + " 放弃：" + why));
        return true;
    }
    synchronized long pending() {
        return dead.values().stream().filter(d -> d.state() == DeadState.PENDING).count();
    }
}
```

<!-- skel+ -->
```java
import java.time.*;
import java.util.function.*;

class Permanent extends RuntimeException { Permanent(String m) { super(m); } }   // 说明是自己写的固定话
class Unavailable extends RuntimeException {}
class Misconfigured extends RuntimeException {}
interface Payments { void pay(String claimNo, String idempotencyKey); }          // 实现要带超时
record Config(int maxAttempts, Duration delay, Duration lease, Duration callTimeout, Duration clockSkew, int pendingLine) {
    Config {
        if (maxAttempts < 1 || maxAttempts > 10 || delay.toMillis() < 1 || pendingLine < 1
                || lease.compareTo(callTimeout.plus(clockSkew)) <= 0)             // 规则 8
            throw new IllegalArgumentException("任务配置不合法");
    }
}

final class PayoutRunner {                       // 调用方：定时器反复调 runOne
    private final JobStore store;
    private final Payments payments;
    private final Config cfg;
    private final Consumer<String> alarm;
    private volatile boolean halted;
    PayoutRunner(JobStore store, Payments payments, Config cfg, Consumer<String> alarm) {
        this.store = store; this.payments = payments; this.cfg = cfg; this.alarm = alarm;
    }
    /** 审批通过时调。 */
    void schedule(String claimNo) {
        store.add(new Job("pay-" + claimNo, claimNo, 0, cfg.maxAttempts(), Instant.now(), null, 0));
    }
    boolean runOne() {
        if (halted) return false;
        Job j = store.claim(Instant.now(), cfg.lease()).orElse(null);
        if (j == null) return false;
        if (j.attempts() > j.maxAttempts()) { bury(j, "次数用完"); return true; }   // 规则 1、3
        try {
            payments.pay(j.claimNo(), j.id());                                    // 规则 8
        } catch (Permanent e) {
            bury(j, e.getMessage());                                              // 规则 4
            return true;
        } catch (Unavailable e) {
            store.release(j, later(1), true);                                     // 规则 4
            return true;
        } catch (Misconfigured e) {
            store.release(j, later(1), true);
            halted = true;
            alarm.accept("付款配置错误，停止取任务");
            return false;
        } catch (RuntimeException e) {
            if (Thread.currentThread().isInterrupted()) store.release(j, Instant.now(), true);
            else if (j.attempts() >= j.maxAttempts()) bury(j, e.getClass().getName()); // 规则 5：只留类名
            else store.release(j, later(j.attempts()), false);
            return true;
        }
        if (!store.done(j)) alarm.accept("租期已过，结果作废 " + j.id());           // 规则 2
        return true;
    }
    private Instant later(int n) { return Instant.now().plus(cfg.delay().multipliedBy(n)); }
    private void bury(Job j, String reason) {
        if (!store.bury(j, reason)) {
            if (store.park(j, later(1))) alarm.accept("死信写不进去 " + j.id());    // 规则 3
            else alarm.accept("租期已过，结果作废 " + j.id());                      // 规则 2
            return;
        }
        alarm.accept("任务进死信 " + j.id());
        if (store.pending() >= cfg.pendingLine()) alarm.accept("死信堆积");
    }
}
```

### 边界情况

- 单号为 null、挪回不存在的编号：前者业务入口要拦（骨架没有处理），后者返回 `false`。
- 重复排同一单：任务号相同，只有一行。进过死信的（含已重投、已放弃）再排不生效，只能走挪回。从没进过死信、做完删行后再排会重新建，靠付款系统按幂等键去重。
- 死信写不进去之后补挪：原因记成「次数用完」，原来的原因没留下。
- 并发：认领和记结果靠版本号；两人同时挪回只有一个返回 `true`。
- 超时、结果不明：按暂时失败处理，带同一个幂等键再调。付款系统不认幂等键时，要先查结果，骨架没有处理。
- 进程中途死掉：租期过了别人接手，次数已经记过。每次都让进程崩的任务，认领满次数以后，下一次认领直接进死信，不再调业务。
- 长时间运行：间隔按次数线性加长，没有抖动和总时限，需要的按 S44 补。总占用告警线、已处理死信的清理、敏感字段、列表和权限骨架没有处理。
- 配置错停下后：排除故障，重启执行器。

### 和规格卡不一样的地方

- 框架在失败后扣次数，挪回即删死信、放弃即删行、没有状态。也没有容量和堆积告警，下游整体不可用、配置错同样扣次数。业务代码听规格卡：认领时记次数，死信行带状态留着。
- 规格卡的重投占位有期限。本页挪回后走任务表，接手靠任务行的租期，不另设占位期限。**这里照本页**，因为死信和任务同库，一个事务就能换过去。
- 框架按 S44 看也缺递增间隔、抖动和总时限。业务代码听 S44 规格卡。
