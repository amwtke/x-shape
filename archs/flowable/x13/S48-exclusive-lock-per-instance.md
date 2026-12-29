# 同一张单子同时只跑一个后台作业（LockExclusiveJobCmd）

[← 返回](README.md) · [规格卡](../../../shapes/S48-concurrency-permits.md) · 实例 [`Z27-14`](cases/Z27-14.md)，贴合 · [直接看「照着写」](#照着写)

属于 S48 并发名额，名额数是 1，按单子分组。占位写在单子（流程实例）那一行上，带过期时刻。占不到就不做，把作业放回去等下次取。

## 什么时候照它写

一张单子会同时冒出几个后台作业，它们改的是同一份数据，并发做会互相撞。业务例子：同一张报销单的两步自动处理（验票、算税额）不能同时改它。多台机器都在取作业，所以光用进程内的锁不够。

什么时候别用：

- 只要「全系统同一时刻只许一台做某件事」（夜间对账、建表升级），不按单子分，照[按任务名占位](../../spring-cloud/x13/S48-one-per-name.md)。
- 要长期占着身份循环干活、挂了别人接手，照[选主](../../spring-cloud/x16/S37-hold-leadership.md)。
- 两个人抢同一个待办，是长期归属，不是做完就放的名额，照[进门先查状态](../x8/P02-entry-guard-by-state.md)。

机器挂了以后，占位过期能放出来，**那件作业本身不会自己回到队列**。要这一点，连着照 [过期放回](../x16/S37-claim-with-expiry-and-reset.md)，接法见本页 [和过期放回合着用](#和过期放回合着用)。

和 X16/S37 相邻：占位一过期，别人就能接手。这一面按规格卡办。第 1 节只管「同时几个、做完归还」。第 6 节说：几台机器共用一个名额时，占位就是一份租约（S37），挡住旧持有者写入用 [S56](../../../shapes/S56-generation-fencing.md)。所以：需求只是「别同时改」，照本页。需求问的是「多久没动静算死了、谁来发现、接手后旧的怎么办」，主要矛盾就在 S37，去读那张卡。

### 和「库里一行当命名锁」的差别

框架里另有一种占位：属性表里按锁名一行（实例 [`Z22-12`](cases/Z22-12.md)），建表升级、自动部署、全局取作业用它。

| | 单子行上的占位（本页） | 命名锁 |
|---|---|---|
| 有几把 | 每张单子一把 | 每个锁名一把 |
| 占不到 | 立刻放弃，作业退回 | 按轮询间隔重试，到最长等待报错 |
| 过期 | 写入时就带到期时刻 | 记的是抢到的时刻；另配了强占时限才能抢过去 |

<!-- src: modules/flowable-engine-common/src/main/java/org/flowable/common/engine/impl/cmd/LockCmd.java:82-97 -->
```java
        } else if (forceAcquireAfter != null) {
            // If the lock is held longer than the force acquire duration we have to force the lock acquire
            // e.g. if the lock was acquired at 17:00
            // When the forceAcquireAfter is 10 minutes it means that the lock should be force acquired
            // when the time is after 17:10, i.e. acquireLock + forceAcquire < now (17:10)
            String value = property.getValue();
            Instant lockAcquireTime = Instant.parse(value.substring(0, value.indexOf('Z') + 1));
            if (lockAcquireTime.plus(forceAcquireAfter).isBefore(Instant.now())) {
                property.setValue(Instant.now().toString() + hostLockDescription);
                return true;
            }

            return false;
        } else {
            return false;
        }
```

## 框架固定的流程

作业线程先看作业是不是排他的。是就先用单独一个命令占实例，占上了才执行。

<!-- src: modules/flowable-job-service/src/main/java/org/flowable/job/service/impl/asyncexecutor/ExecuteAsyncRunnable.java:113-123 -->
```java
        if (job instanceof AbstractRuntimeJobEntity) {

            boolean lockingNeeded = ((AbstractRuntimeJobEntity) job).isExclusive();
            boolean executeJob = true;
            if (lockingNeeded) {
                executeJob = lockJob(observation);
            }
            if (executeJob) {
                executeJob(lockingNeeded, observation);
            }

```

占不到（任何异常）就把作业的认领清掉，这次不执行。取作业的查询只看作业行有没有人认领（认领到期时刻是否为空），不看实例上的占位，下一轮还可能取到它。

<!-- src: modules/flowable-job-service/src/main/java/org/flowable/job/service/impl/asyncexecutor/ExecuteAsyncRunnable.java:239-258 -->
```java
    protected boolean lockJob(JobExecutionObservation observation) {
        Job job = (Job) this.job; // This method is only called for a regular Job
        try (JobExecutionObservation.Scope ignored = observation.lockScope()) {
            jobServiceConfiguration.getCommandExecutor().execute(new LockExclusiveJobCmd(job, jobServiceConfiguration));

        } catch (Throwable lockException) {
            if (LOGGER.isDebugEnabled()) {
                LOGGER.debug("Could not lock exclusive job. Unlocking job so it can be acquired again. Caught exception: {}", lockException.getMessage());
            }

            // Release the job again so it can be acquired later or by another node
            unacquireJob();

            observation.lockError(lockException);

            return false;
        }

        return true;
    }
```

占位本身是一条带条件的更新：原来没人占，或占位的到期时刻早于现在，才写得进。改到 0 行就抛乐观锁异常。

<!-- src: modules/flowable-engine/src/main/resources/org/flowable/db/mapping/entity/Execution.xml:281-288 -->
```xml
  <update id="updateProcessInstanceLockTime" parameterType="java.util.Map">
    update ${prefix}ACT_RU_EXECUTION
    set
      LOCK_TIME_ = #{lockTime, jdbcType=TIMESTAMP},
      LOCK_OWNER_ = #{lockOwner, jdbcType=NVARCHAR}
    where ID_ = #{id, jdbcType=NVARCHAR}
      and (LOCK_TIME_ is null OR LOCK_TIME_ &lt; #{expirationTime, jdbcType=TIMESTAMP})
  </update>
```

到期时刻沿用这个作业认领时的到期时刻。作业上没有才现算（认领时长缺省 1 小时）。执行中没有续期。

<!-- src: modules/flowable-engine/src/main/java/org/flowable/engine/impl/cfg/DefaultInternalJobManager.java:196-206 -->
```java
            if (lockOwner == null || lockExpirationTime == null) {
                int lockMillis = processEngineConfiguration.getAsyncExecutor().getAsyncJobLockTimeInMillis();
                GregorianCalendar lockCal = new GregorianCalendar();
                lockCal.setTime(processEngineConfiguration.getClock().getCurrentTime());
                lockCal.add(Calendar.MILLISECOND, lockMillis);

                lockOwner = processEngineConfiguration.getAsyncExecutor().getLockOwner();
                lockExpirationTime = lockCal.getTime();
            }

            executionEntityManager.updateProcessInstanceLockTime(execution.getProcessInstanceId(), lockOwner, lockExpirationTime);
```

成功时，解锁和「执行完」写在同一个事务里。解锁只按单子编号清占位，不核对是谁占的（`Execution.xml` 的 `clearProcessInstanceLockTime`）。

<!-- src: modules/flowable-job-service/src/main/java/org/flowable/job/service/impl/cmd/ExecuteAsyncRunnableJobCmd.java:96-101 -->
```java
        if (unlock) {
            // Part of the same transaction to avoid a race condition with the
            // potentially new jobs (wrt process instance locking) that are created
            // during the execution of the original job
            new UnlockExclusiveJobCmd((Job) job, jobServiceConfiguration).execute(commandContext);
        }
```

失败时，原事务回滚，某个失败处理器接手以后再单开事务解锁；解锁出错只记日志。引擎正常关闭时按持有者（本节点的执行器）清掉它占着的实例。

## 实现者写什么

- 建模时给节点设排他。BPMN 缺省就是排他；CMMN 任务缺省不排他。
- 锁什么由各引擎实现的 `lockJobScope`、`clearJobScopeLock` 决定，业务不写抢和放。
- 认领时长在异步执行器的配置里改。它同时是实例占位的有效期。

## 写错了谁来拦

- 占不到：条件更新改到 0 行，抛异常，作业退回。不记失败次数，也不告警。
- 排他只管标了排他的作业之间。人在页面上办任务不经过这个占位，靠版本号挡。
- 活比认领时长长：占位过期，别的节点可以占。推断：这时两边可能同时在跑，只能靠版本号让后提交的那边失败。
- 进程被杀：占位留到过期才可再占，缺省最长 1 小时。

## 照着写

### 规则

1. 占位是单子那一行上的三列：持有者、代次、到期时刻。抢、续、放各是一次带条件的写入，时间用存储的时钟；每抢到一次代次加 1，永不回退。检查：两台同时抢恰好一台成功。
2. 占不到不做事、不归还占位、不算失败次数（认领作业时记的那一次，在放回的同一条写里退掉）；作业带延迟放回去。同一件作业累计放回超过定好的次数要告警。检查：占着单子时投第二个作业，它回到队列里，失败次数没变。
3. 抢到了才进 `try`，`finally` 里按单号、持有者、代次释放。释放出错只记日志，等过期。检查：让步骤抛 `Error`，下一个作业马上占得到；旧持有者调释放，新占位还在。
4. 占位要续约，不靠把有效期配长。启动时校验 `(容得下丢的次数 + 1) × 续约间隔 + 余量 ≤ 有效期`，单次续约时限短于续约间隔。检查：配错起不来。
5. 离上次续成超过「有效期减余量」，或续约返回「不是你的」，视为丢了，停手，之后续成也不算数。占用超过时限只告警，照样续。检查：断开续约，这一步不再写入。
6. 业务结果和「这个作业做完」在同一事务里写，并核对代次；先比作业代次，不对一律拒；代次对、作业已完成、结果相同才算已经做过。库外调用带作业号做幂等号（一件活一个号）；「单号加步骤」只在一张单子每种步骤只会做一次时才能用。检查：旧持有者卡住后醒来得到被拒，即使新持有者已经做完；同一作业投两次只生效一次。
7. 占着单子的步骤里不再为同一张单子走这个闸，它不可重入。要连做两步就排成两个作业。检查：步骤代码里看不到对闸的调用。（不在骨架里）
8. 会改这张单子的入口（后台作业、人工操作、对外接口）要么都走这个闸，要么写入时都比版本号。闸按单号建，不按调用点建。检查：列出所有改单子的地方，逐个对上。

### 骨架

示意（Java 21）。用自己另写的内存实现跑过：30 个检查点，覆盖规则 1 到 6 和「边界情况」里能在内存里构造的几条，含两个线程抢同一张单子的两件作业 400 轮。没有跑：规则 7、8（靠写法和评审）、真数据库上的条件写入和时钟。和 S37 页合编见后面那一节。

<!-- skel -->
```java
import java.time.*;
import java.util.*;
import java.util.concurrent.*;

record LockTimes(Duration ttl, Duration renewEvery, int tolerated, Duration margin,
                 Duration callTimeout, Duration holdLimit) {
    LockTimes {   // 规则 4
        if (renewEvery.toMillis() < 1 || tolerated < 0 || margin.isNegative() || callTimeout.compareTo(renewEvery) >= 0
                || renewEvery.multipliedBy(tolerated + 1L).plus(margin).compareTo(ttl) > 0)
            throw new IllegalStateException("占位的几个时间算不拢");
    }
}
record Job(String id, String reportId, String step) {}
record Claim(String jobId, String owner, long epoch) {}          // 和 S37 页同一个：认领到作业拿到的
enum Outcome { APPLIED, ALREADY_DONE, FENCED }
/** 上线换成数据库：占位是报销单那一行的 lock_owner、lock_token、lock_expires_at。 */
interface ReportStore {
    // 规则 1：update 报销单 set owner, token=token+1, expires_at=now+ttl where id=? and (owner is null or expires_at<=now)
    OptionalLong tryLock(String reportId, String owner, Duration ttl);
    // 规则 1：一个事务里续作业和占位两样，各自的持有者、代次都对上才算续上；实现里带单次超时
    boolean renew(Claim c, String reportId, String owner, long token, Duration ttl);
    // 规则 3：where id, owner, token 都对上才清 owner，token 不动
    void unlock(String reportId, String owner, long token);
    // 规则 6：一个事务里锁住单子行，按顺序判：作业代次不是当前值→FENCED；作业已完成→结果相同 ALREADY_DONE、不同 FENCED；
    // 占位代次不是当前值→FENCED；否则写结果、记作业完成
    Outcome submit(Claim c, String reportId, long token, String result);
}
interface JobQueue {
    // 规则 2：带认领凭据放回，代次加一，认领时记的那次退掉；返回这件作业累计放回几次（记在作业行上）
    int release(Claim c, Duration delay);
}
// 只算结果和调库外接口，不直接改单子；每推进一步前问一次 canContinue
interface Step { String run(Job job, String idempotencyKey, java.util.function.BooleanSupplier canContinue); }
interface Alerts { void raise(String text); }

final class ReportGate {
    private final ReportStore store;
    private final JobQueue queue;
    private final LockTimes times;
    private final ScheduledExecutorService renewer;   // 单独的线程池，不和干活的共用
    private final Map<String, Step> steps;
    private final Alerts alerts;
    ReportGate(ReportStore store, JobQueue queue, LockTimes times, ScheduledExecutorService renewer,
               Map<String, Step> steps, Alerts alerts) {   // 装配
        if (steps.isEmpty()) throw new IllegalStateException("一个步骤都没登记");
        this.store = store; this.queue = queue; this.times = times; this.renewer = renewer;
        this.steps = Map.copyOf(steps); this.alerts = alerts;
    }
    /** 调用方：作业线程认领到一个作业就调它。规则 8：同一个单号只走这一个闸。 */
    void handle(Claim c, Job job) {
        Step step = Objects.requireNonNull(steps.get(job.step()), () -> "没有这个步骤 " + job.step());
        String owner = UUID.randomUUID().toString();   // 规则 3：每次一个新编号
        long sentAt = System.nanoTime();
        OptionalLong got;
        try { got = store.tryLock(job.reportId(), owner, times.ttl()); }
        catch (RuntimeException e) {   // 结果不明按没占到办；要是实际写成了，等过期
            alerts.raise("占位出错 " + job.reportId() + " " + e);
            got = OptionalLong.empty();
        }
        if (got.isEmpty()) {   // 规则 2
            if (queue.release(c, Duration.ofSeconds(5)) > 20)
                alerts.raise("作业一直占不到单子 " + job.id() + " " + job.reportId());
            return;
        }
        long token = got.getAsLong();
        var lastRenewed = new java.util.concurrent.atomic.AtomicLong(sentAt);
        var lost = new java.util.concurrent.atomic.AtomicBoolean();
        java.util.function.BooleanSupplier alive = () -> {   // 规则 5：不靠续约回调；判过丢了就不再变回来
            if (System.nanoTime() - lastRenewed.get() >= times.ttl().minus(times.margin()).toNanos()) lost.set(true);
            return !lost.get();
        };
        ScheduledFuture<?> beat = null;
        try {
            long every = times.renewEvery().toMillis();
            beat = renewer.scheduleAtFixedRate(() -> renew(c, job, owner, token, sentAt, lastRenewed, lost, alive),
                    every, every, TimeUnit.MILLISECONDS);
            String result = step.run(job, job.id(), alive);   // 规则 6：幂等号用作业号
            if (!alive.getAsBoolean()) alerts.raise("续约没跟上，结果不写，等过期收回 " + job.id());
            else if (store.submit(c, job.reportId(), token, result) == Outcome.FENCED)   // 规则 6
                alerts.raise("代次旧了或结果对不上，没有写入 " + job.id());
        } finally {   // 规则 3
            if (beat != null) beat.cancel(false);
            try { store.unlock(job.reportId(), owner, token); }
            catch (RuntimeException e) { alerts.raise("释放失败，等过期 " + job.reportId() + " " + e); }
        }
    }
    private void renew(Claim c, Job job, String owner, long token, long startedAt,
                       java.util.concurrent.atomic.AtomicLong lastRenewed,
                       java.util.concurrent.atomic.AtomicBoolean lost, java.util.function.BooleanSupplier alive) {
        try {
            if (System.nanoTime() - startedAt > times.holdLimit().toNanos())   // 规则 5：只告警，照样续
                alerts.raise("占用超时限 " + job.reportId() + " " + job.id());
            long before = System.nanoTime();
            if (!alive.getAsBoolean()) return;   // 规则 5：丢了不捡回
            if (store.renew(c, job.reportId(), owner, token, times.ttl())) lastRenewed.set(before);   // 规则 4
            else lost.set(true);   // 规则 5：库里说已经不是自己的，马上停
        } catch (Throwable e) {   // 吞住，定时续约不能停
            alerts.raise("续约出错 " + job.reportId() + " " + e);
        }
    }
}
```

`step.run` 抛异常时，占位照样释放，异常交给外面的失败处理（退避、转人工；次数认领时已经记过，不再加）。

### 和过期放回合着用

以 [S37 那一页](../x16/S37-claim-with-expiry-and-reset.md)的骨架为底：认领、续约、收回、停手、停机都用它的。本页只添「按单子占位」这一层，取规则 1、2、3、6、8。本页的 `ReportGate`、`LockTimes`、`Job` 不搬过去：闸并进 `JobRunner.run`，时间用那边的 `Timing`，超时限告警由那边的总时长上限代替。

| 时机 | 做什么 |
|---|---|
| 建作业 | S37 的 `Job` 记录加两列：单号 `reportId`、步骤名 |
| S37 的 `claim` 拿到作业 | `Claim` 里没有单号。`JobStore` 加一个按作业号读行的方法，`JobRunner.run` 开头读出单号，再 `tryLock` |
| 占不到 | `Job` 再加一列 `releases`。实现本页的 `JobQueue.release`：一个事务里做 S37 的 `release(claim, true, 延迟, 上限)`，成功才把这列加一，返回它；过线告警。停机归还仍走 S37 那个，不动这列 |
| 占到了 | 单号、占位持有者、占位代次合成一个不可变对象记在 `Lease` 上。闸包住处理器、交结果、记失败、归还，全写完才释放 |
| 调步骤 | S37 的处理器按步骤名找 `Step`，传 `claim().jobId()` 当幂等号、`Work::canContinue`。要能中止的步骤改收 `Work` |
| 每次续约 | `renewAll` 里 `Lease` 上有占位就调本页的 `renew`（一个事务续作业和占位），没有才调 S37 的。任一样没续上就停手 |
| 交结果 | 用本页的 `submit(claim, 单号, 占位代次, 结果)` 代替 S37 的两参数那个；结果不明照 S37 原样重发 |
| 结束 | `finally` 里按单号、持有者、占位代次释放 |
| 机器挂了 | 作业由 S37 的 `reclaim` 收回；占位不用扫，过期后下一个 `tryLock` 写得进 |

按这张表把两页骨架合起来编译，用内存实现跑过 14 个检查（两台做同一张单子的两件活 150 轮；占着单子的机器挂了，两件活都被接走，它晚到被拒；旧代次晚到、原样重发、同代次不同结果、占位被别人接手各并发 400 轮；只丢占位就停手重做；丢回应重发；停机归还）。合出来的代码不在本页；真数据库上的事务没跑。

两边用同一个有效期。作业先收回、占位还差一点没过期时，接手的人占不到，退次数放回，下一轮再取。

次数三页一个说法：认领时加一；占不到并发名额退掉；过期被收回不退也不再加。几页合着用时听 [S46](../x7/S46-dead-letter-and-move-back.md) 规则 1。

### 边界情况

- 空输入或 null：步骤名对不上直接抛错。单号不存在时 `tryLock` 返回空，会一直放回直到告警，实现里应单独报「单子不存在」。
- 重复或重入：同一认领投两次，第二次占不到，或提交时得到 `ALREADY_DONE`（结果不同则 `FENCED`）。
- 先后：放回带延迟，不保证次序，后投的可能一直抢在前面。要按提交顺序做，取作业时每张单子只取最早没做完的那件。步骤本身可能跑两遍，库外调用靠幂等号。
- 并发：只靠存储的条件写入分胜负。放回带延迟，避免同一个作业空转。
- 失败或结果不明：`tryLock` 抛错按没占到办，若实际写成了，等过期。`submit` 结果不明时，本页不重发：写成了作业就是完成状态，没写成靠收回后重做。合用时 S37 页原样重发，写成过的得 `ALREADY_DONE`。
- 停手的范围：离上次续成太久或续约被拒，步骤下一次问 `canContinue` 得到否，最后那次写入也挡住。卡在一个调用里的要能中止，照 S37 页规则 9。已经发出的库外调用靠幂等号。续约丢了或代次旧了，本页不放回作业，留给收回。
- 别的入口：骨架只有后台作业这一个调用方。人工操作、对外接口要按规则 8 自己接进来。
- 时间上限：放回 5 秒、告警 20 次是示意值。持有者死了，占位过一个有效期可再占；作业要靠 S37 页的收回才回到队列。
- 长时间运行：续约撑着。超时限一直告警，每个续约周期一次，上线时要合并。步骤卡死且续约仍成功时没人接手，步骤自己要有调用超时。

### 和规格卡不一样的地方

- 框架占不到就退回作业，没有次数上限。规格卡 R9 要求等待和排队都有上限。听规格卡：本页规则 2 超过次数告警（作业不丢）。
- 框架的占位用认领时长当有效期，执行中不续。规格卡 R13 要求活跑多久续多久、续不上停手。听规格卡（本页规则 4、5）。
- 框架占不到时抛乐观锁异常，作业线程单独接住、不算执行失败。规格卡 R11 要求两者分得开。本页用空返回值分开。
- 框架放位只按单子编号清，不核对持有者，也没有代次挡住过期的旧持有者写入占位以外的数据；过期按执行节点的时钟比。规格卡 R13 要求释放对得上编号、接手后旧的写不进。听规格卡（本页规则 1、3、6）。
