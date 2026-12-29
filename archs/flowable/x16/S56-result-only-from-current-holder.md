# 收回改派后，旧的一方交结果要拒（ExternalWorkerJob）
[← 返回](README.md) · [规格卡](../../../shapes/S56-generation-fencing.md) · 实例 [`Z12-03`](cases/Z12-03.md)，部分

## 什么时候照它写

活派给系统外面的人或系统去办，超时收回改派，原来那位的结果可能晚到。例子：审核任务派给外包系统，超时收回改派给另一家，原来那家晚到的结果不能再写进来。

什么时候别用：没有换人，只是同一个人拿旧页面提交，改用 [S11 校验后原子提交](../../../shapes/S11-validate-then-commit.md)；决定「多久没动静就收回」看 [S37](S37.md)。

Flowable 只做到一部分：比的是工作者名字，没有每次认领都变大的号。「照着写」按规格卡补齐。

## 框架固定的流程

工作者认领作业时，在作业行上写自己的名字和锁过期时刻。

<!-- src: modules/flowable-job-service/src/main/java/org/flowable/job/service/impl/cmd/AcquireExternalWorkerJobsCmd.java:93-99 -->
```java
    protected void lockJob(CommandContext commandContext, JobInfoEntity job, int lockTimeInMillis) {
        GregorianCalendar gregorianCalendar = new GregorianCalendar();
        gregorianCalendar.setTime(jobServiceConfiguration.getClock().getCurrentTime());
        gregorianCalendar.add(Calendar.MILLISECOND, lockTimeInMillis);
        job.setLockOwner(workerId);
        job.setLockExpirationTime(gregorianCalendar.getTime());
    }
```

锁过期后，异步执行器的复位线程把名字和过期时刻清空，作业才能被再次认领。

<!-- src: modules/flowable-job-service/src/main/java/org/flowable/job/service/impl/asyncexecutor/DefaultJobManager.java:373-383 -->
```java
        } else if (job instanceof ExternalWorkerJobEntity) {
            ExternalWorkerJobEntity jobEntity = jobServiceConfiguration.getExternalWorkerJobEntityManager().findById(job.getId());

            if (jobEntity == null) {
                LOGGER.debug("External Worker Job {} does not exist anymore and will not be unacquired. It has most likely been deleted "
                        + "e.g. as part of another concurrent part of a process / case instance.", job.getId());
                return;
            }

            jobEntity.setLockExpirationTime(null);
            jobEntity.setLockOwner(null);
```

交结果（成功或业务错误）走一个 `final` 的 `execute`：先取作业并核对，再跑子类逻辑，排他作业顺带解开实例锁。

<!-- src: modules/flowable-engine/src/main/java/org/flowable/engine/impl/cmd/AbstractExternalWorkerJobCmd.java:46-61 -->
```java
    @Override
    public final Void execute(CommandContext commandContext) {
        ExternalWorkerJobEntity externalWorkerJob = resolveJob(commandContext);
        if (externalWorkerJob.getProcessInstanceId() == null) {
            throw new FlowableException(externalWorkerJob + " is not bpmn scoped. This command can only handle bpmn scoped external worker jobs");
        }

        runJobLogic(externalWorkerJob, commandContext);
        if (externalWorkerJob.isExclusive()) {
            // Part of the same transaction to avoid a race condition with the
            // potentially new jobs (wrt process instance locking) that are created
            // during the execution of the original job
            new UnlockExclusiveJobCmd(externalWorkerJob, jobServiceConfiguration).execute(commandContext);
        }
        return null;
    }
```

核对只有一条：传来的名字等于作业行上的名字。这里不看过期时刻，所以过期了但还没被复位的，原持有者照样能交。

改行时另带行版本号 `REV_`。交成功时外部作业行被删掉、换成可执行作业，删除语句如下；更新语句（`ExternalWorkerJob.xml` 第 536 到 582 行）也带同样的条件。

<!-- src: modules/flowable-job-service/src/main/resources/org/flowable/job/service/db/mapping/entity/ExternalWorkerJob.xml:301-303 -->
```xml
    <delete id="deleteExternalWorkerJob" parameterType="org.flowable.job.service.impl.persistence.entity.ExternalWorkerJobEntityImpl">
        delete from ${prefix}ACT_RU_EXTERNAL_JOB where ID_ = #{id, jdbcType=NVARCHAR} and REV_ = #{revision, jdbcType=INTEGER}
    </delete>
```

这个版本号是本次命令读行时拿到的，工作者手里不带它。它管的是「核对之后、提交之前行被别人改过」；「你是不是旧的那一位」只靠名字判断。

## 实现者写什么

- 工作者：认领时报名字和锁多久；交结果时带作业编号和同一个名字。
- 子类 `runJobLogic`：完成时按 `outParameters` 写变量，业务错误时记下错误码，然后把作业搬回可执行队列，由异步执行器接着推流程。
- 名字由调用方自己给。要让旧请求能被认出来，不同工作者、同一工作者的重启实例不要复用名字（这是由比对方式推出的）。即便如此，同一个名字先后两次认领同一件作业，仍分不出是哪一次。

## 写错了谁来拦

<!-- src: modules/flowable-engine/src/main/java/org/flowable/engine/impl/cmd/AbstractExternalWorkerJobCmd.java:82-94 -->
```java
        ExternalWorkerJobEntityManager externalWorkerJobEntityManager = jobServiceConfiguration.getExternalWorkerJobEntityManager();

        ExternalWorkerJobEntity job = externalWorkerJobEntityManager.findById(externalJobId);

        if (job == null) {
            throw new FlowableObjectNotFoundException("No External Worker job found for id: " + externalJobId, ExternalWorkerJobEntity.class);
        }

        if (!Objects.equals(workerId, job.getLockOwner())) {
            throw new FlowableIllegalArgumentException(workerId + " does not hold a lock on the requested job");
        }

        return job;
```

- 交结果时名字对不上（含已清空、已被别人认领）：抛 `FlowableIllegalArgumentException`，和参数写错是同一个类型。
- 作业已经办完、删掉：抛 `FlowableObjectNotFoundException`。
- 这段代码只抛异常，不落拒收记录。要追查得由调用方自己记。

## 照着写

### 规则

1. 每次认领和每次收回都把这件活的号加一，和改状态写在同一条语句里；号是 64 位整数，只增不减。检查：没有别的代码能改负责人却不加号。
2. 认领提交成功后才把任务和号发给外包；号随这件活带到底，交之前不许查当前号来用。检查：发送在提交之后，回调的号来自回调报文。
3. 外包发起的所有写（交结果、报失败、退回、续期）都带号，是带号条件的单条写，看改了几行。检查：仓储层没有不带号的写方法。
4. 查不到单子、号对不上、厂商不是当前这家，一律拒，返回专门的「已收回」，不用通用的参数错误。检查：旧号提交后数据没变、返回值是 `FENCED`。
5. 每次拒收记一条：单号、谁、带来的号、当时的号。检查：拒收分支里有记录。
6. 收到「已收回」的一方丢掉结果，不原样重发，也不换个新号重发。检查：拒收分支里没有循环和再次写入。
7. 超时收回也是条件写：带着扫描时看到的号和「已过期」条件，和交结果只成一个。检查：并发跑两者，只有一个改到行。
8. 超时提醒带号入队，醒来号不对就丢并记一条；重新认领时带新号重排。检查：改派后旧提醒不发，新提醒会发。
9. 旧的一方能往库外写（产物文件、对象存储）时，库外的写没法比号：按单号加号分开放，交结果时把这条路径带号写进库，读的人只认库里登记的那一条。对方存储能按号做条件写时，也可以让写入方带号给它比。禁止各代写同一条路径。清旧产物时，只删「号小于库里当前号、并且不是库里登记的那一份」的目录，当前号的可能正在写，不碰。检查：旧一代在新一代交完以后再传一次文件，读到的仍是新的。

### 骨架

示意，Java 21。用内存实现跑过 23 个用例（含收回分别和交结果、退回并发各 500 轮，两家并发认领 2000 轮，旧代路径和旧号交结果、退回，提醒发送抛错）。没跑到：真表上的单条条件更新（规则 3、7）；发送和提交分属两个事务时的情形（规则 2）；真对象存储（规则 9 只核对了登记的路径）。

<!-- skel -->
```java
import java.time.*;
import java.util.*;
import java.util.function.Consumer;

enum Status { WAITING, ASSIGNED, DONE }
enum Outcome { APPLIED, ALREADY_DONE, FENCED }
record ReviewTask(String id, Status status, String vendor, long epoch, Instant deadline, String result) {}
record Claim(String taskId, String vendor, long epoch) {}
record Reminder(String taskId, long epoch, Instant at) {}

// 内存实现，synchronized 代替数据库事务。上线时换成表，每个方法是一个事务，if 里的条件写进 UPDATE 的 WHERE。
class ReviewStore {
    private final Map<String, ReviewTask> rows = new HashMap<>();
    final List<Reminder> reminders = new ArrayList<>();
    final List<String> audit = new ArrayList<>();
    synchronized void add(String id) { rows.putIfAbsent(id, new ReviewTask(id, Status.WAITING, null, 0L, null, null)); }
    synchronized List<ReviewTask> all() { return List.copyOf(rows.values()); }
    // 规则 1、8：认领时号加一，同一事务里按新号排提醒。UPDATE ... SET epoch = epoch + 1 WHERE id = ? AND status = 'WAITING'
    synchronized Optional<Claim> claim(String id, String vendor, Instant now, Duration lease) {
        ReviewTask t = rows.get(id);
        if (t == null || t.status() != Status.WAITING) return Optional.empty();
        long epoch = t.epoch() + 1;
        rows.put(id, new ReviewTask(id, Status.ASSIGNED, vendor, epoch, now.plus(lease), null));
        reminders.add(new Reminder(id, epoch, now.plus(lease.dividedBy(2))));
        return Optional.of(new Claim(id, vendor, epoch));
    }
    // 规则 3：写带号。UPDATE ... SET status = 'DONE', result = ? WHERE id = ? AND epoch = ? AND vendor = ? AND status = 'ASSIGNED'
    synchronized Outcome submit(Claim c, String result) {
        Objects.requireNonNull(result, "result");
        ReviewTask t = rows.get(c.taskId());
        if (current(t, c)) {
            rows.put(t.id(), new ReviewTask(t.id(), Status.DONE, t.vendor(), t.epoch(), null, result));
            return Outcome.APPLIED;
        }
        if (t != null && t.status() == Status.DONE && t.epoch() == c.epoch()
                && c.vendor().equals(t.vendor()) && result.equals(t.result())) return Outcome.ALREADY_DONE;
        return reject(t, c);
    }
    // 规则 3：退回和交结果一样带号；收回本身就换代（规则 1）。
    synchronized Outcome release(Claim c) {
        ReviewTask t = rows.get(c.taskId());
        if (!current(t, c)) return reject(t, c);
        takeBack(t);
        return Outcome.APPLIED;
    }
    // 规则 7：UPDATE ... SET epoch = epoch + 1 WHERE id = ? AND epoch = ? AND status = 'ASSIGNED' AND deadline < ?
    synchronized boolean reclaim(String id, long seenEpoch, Instant now) {
        ReviewTask t = rows.get(id);
        if (t == null || t.status() != Status.ASSIGNED || t.epoch() != seenEpoch || !t.deadline().isBefore(now)) return false;
        takeBack(t);
        return true;
    }
    synchronized List<Reminder> takeDue(Instant now) {
        List<Reminder> due = reminders.stream().filter(r -> !r.at().isAfter(now)).toList();
        reminders.removeAll(due);
        return due;
    }
    // 规则 8：提醒醒来先比号。
    synchronized boolean stillWaiting(Reminder r) {
        ReviewTask t = rows.get(r.taskId());
        boolean live = t != null && t.status() == Status.ASSIGNED && t.epoch() == r.epoch();
        if (!live) audit.add("过时提醒已丢弃 " + r);
        return live;
    }
    private boolean current(ReviewTask t, Claim c) {
        return t != null && t.status() == Status.ASSIGNED && t.epoch() == c.epoch() && c.vendor().equals(t.vendor());
    }
    private void takeBack(ReviewTask t) {
        rows.put(t.id(), new ReviewTask(t.id(), Status.WAITING, null, t.epoch() + 1, null, null));
    }
    // 规则 4、5：查不到也拒；记下带来的号和当时的号。
    private Outcome reject(ReviewTask t, Claim c) {
        audit.add("拒收 " + c + " 当前号=" + (t == null ? "无此单" : t.epoch()));
        return Outcome.FENCED;
    }
}

interface VendorGateway { void send(Claim claim); }

class Dispatcher {
    private final ReviewStore store;
    private final Map<String, VendorGateway> vendors;
    private final Duration lease;
    Dispatcher(ReviewStore store, Map<String, VendorGateway> vendors, Duration lease) {
        if (vendors.isEmpty() || lease.isZero() || lease.isNegative()) throw new IllegalStateException("厂商或租期没配好");
        this.store = store; this.vendors = Map.copyOf(vendors); this.lease = lease;
    }
    void dispatch(String id, String vendor, Instant now) {
        VendorGateway gateway = Objects.requireNonNull(vendors.get(vendor), "未登记的厂商 " + vendor);
        // 规则 2：claim 返回即已提交，然后才发；发失败等超时收回。
        store.claim(id, vendor, now, lease).ifPresent(gateway::send);
    }
    // 规则 8：定时调用。到点的提醒先比号，过时的不发。
    void remind(Instant now, Consumer<Reminder> notify) {
        for (Reminder r : store.takeDue(now)) if (store.stillWaiting(r)) {
            try { notify.accept(r); }   // 一条发失败，后面的照发
            catch (RuntimeException e) { System.err.println("提醒发送失败 " + r + " " + e); }
        }
    }
    void sweep(Instant now) {
        for (ReviewTask t : store.all()) store.reclaim(t.id(), t.epoch(), now);
    }
}

class VendorCallback {
    private final ReviewStore store;
    VendorCallback(ReviewStore store) { this.store = store; }
    // 规则 9：每一代一个目录，外包把报告传到这下面；库里登记的那一条才算数。
    static String uploadPrefix(String taskId, long epoch) { return "reviews/" + taskId + "/e" + epoch + "/"; }
    // vendor 取自鉴权身份；taskId、epoch 取自回调报文。规则 2：这里不去查当前号。
    int onResult(String vendor, String taskId, long epoch, String reportKey) {
        if (!reportKey.startsWith(uploadPrefix(taskId, epoch)) || reportKey.contains("..")) return 400;   // 规则 9
        Outcome o = store.submit(new Claim(taskId, vendor, epoch), reportKey);
        // 规则 6：FENCED 只回「已收回」，不重试，不换号再写。
        return o == Outcome.FENCED ? 409 : 200;
    }
}
```

`result` 是审核报告的存放路径。发任务时把 `uploadPrefix(taskId, epoch)` 一起给外包。

### 和过期放回合着用

自己的机器抢活、旧机器晚到要拒：以 [S37 那一页](S37-claim-with-expiry-and-reset.md)的骨架为底（认领、续约、收回、停手都在那边），不要把两块骨架拼在一起。本页的接口在那边的对应：

| 本页 | S37 页 |
|---|---|
| `claim`、`Claim(taskId, vendor, epoch)` | `claim`、`Claim(jobId, owner, epoch)` |
| `submit`、`release`、`reclaim` | 同名；另有 `renew`、`fail` |
| `Outcome` 的三个值 | 同 |
| 超时提醒（规则 8） | 那边没有，需要时照本页加 |

本页规则 1 到 6、9 在合用时照做。失败次数本页不记；合用时认领那一刻加一，过期被收回不退也不再加，听 [S46](../x7/S46-dead-letter-and-move-back.md) 规则 1。

### 边界情况

- 空输入或 null：`result` 为空直接抛错；单号不存在按旧号拒。路径不在本代目录下或带 `..` 回 400（不记拒收）。厂商身份和单号为空由接口层挡，骨架没有处理。
- 重复或重入：同一号、同一内容再交返回 `ALREADY_DONE`；内容不同则拒。退回重复提交第二次被拒。
- 并发：内存版靠 `synchronized`；上线靠单条条件更新。认领和收回两条路都加号。
- 结果不明：外包没收到回应，带原号原内容重发，得到「已受理」或「已收回」。发任务给外包失败，等超时收回。
- 时间上限：租期过了但扫描还没收回的，原厂商仍能交。要「到点即作废」，在 `submit` 条件里加 `deadline`。报失败、续期、改派次数上限骨架没有处理，业务里要另加；报失败和续期同样带号。
- 库外残留：被换掉那几代传上去的文件没人引用，骨架没有处理，业务里按规则 9 的判法定期清。
- 长时间运行：`reminders` 到点取走，`audit` 只增不清；上线换成表并定保留期。提醒先取走再发，发失败就丢了，一条发失败不挡后面的；一条都不许丢时改成发成功再删。收回后改派给哪一家由业务再调 `dispatch`。单子行的保留期要长过旧回调能迟到的时间，删了行就按无此单拒。
- 从旧备份恢复会让旧号复活：骨架没有处理，恢复后要整体换号段或加纪元前缀。

### 和规格卡不一样的地方

- Flowable 不发号，比工作者名字：名字清空或换人后旧请求被拒，同名再次认领后旧请求能通过。业务代码听规格卡，用只增的号（规则 1）。
- Flowable 用通用参数异常拒收，代码里不落记录。业务代码听规格卡：专门的结果加一条记录（规则 4、5）。
- Flowable 的 `REV_` 是命令内部读到的行版本，不随任务发给工作者，不能当代次用。业务代码听规格卡：号随任务发出、随结果带回（规则 2、3）。
