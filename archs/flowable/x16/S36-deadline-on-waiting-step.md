# 等人办的一步挂期限，到点走另一条路（定时边界事件）

[← 返回](README.md) · [规格卡](../../../shapes/S36-request-deadline.md) · 实例 [`Z07-02`](cases/Z07-02.md)，部分 · [直接看「照着写」](#照着写)

缺什么：到点处置不回「已处理、再等等、放弃」；不限再等几次和总时长；处置本身没有时限。

## 什么时候照它写

流程停在某一步等人办，同时要挂一个期限：到点催办、转上级或自动通过；人先办完就撤掉期限。业务例子：审批超过 3 天没人办，自动转给上级。
什么时候别用：等的是自己发出的调用，照 [调下游挂时限](../../spring-cloud/x16/S36-timeout-per-route.md)；请求挂着等回调、几秒内要答复，照 [请求期限](../../spring/x16/S36-async-timeout.md)。

## 框架固定的流程

进入那一步时，算出到期时刻，写一行定时作业到库里。期限可以是时长、日期或周期。

<!-- src: modules/flowable-engine/src/main/java/org/flowable/engine/impl/bpmn/behavior/BoundaryTimerEventActivityBehavior.java:48-53 -->
```java
        TimerJobEntity timerJob = TimerUtil.createTimerEntityForTimerEventDefinition(timerEventDefinition, execution.getCurrentFlowElement(),
                interrupting, executionEntity, TriggerTimerEventJobHandler.TYPE, TimerEventHandler.createConfiguration(execution.getCurrentActivityId(), 
                        timerEventDefinition.getEndDate(), timerEventDefinition.getCalendarName()));
        if (timerJob != null) {
            CommandContextUtil.getTimerJobService().scheduleTimerJob(timerJob);
        }
```

到点后由异步执行器触发（定时作业缺省每 10 秒取一轮，实际会晚一点）。先看是否超过了结束时间，超过就直接删掉、不执行。然后执行处置、删掉这行作业，周期定时再排下一次。

<!-- src: modules/flowable-job-service/src/main/java/org/flowable/job/service/impl/asyncexecutor/DefaultJobManager.java:517-535 -->
```java
            jobServiceConfiguration.getInternalJobManager().preTimerJobDelete(timerEntity, variableScope);
        }

        if (timerEntity.getDuedate() != null && !isValidTime(timerEntity, timerEntity.getDuedate(), variableScope)) {
            if (LOGGER.isDebugEnabled()) {
                LOGGER.debug("Timer {} fired. but the dueDate is after the endDate.  Deleting timer.", timerEntity.getId());
            }
            jobServiceConfiguration.getJobEntityManager().delete(timerEntity);
            return;
        }

        executeJobHandler(timerEntity);
        jobServiceConfiguration.getJobEntityManager().delete(timerEntity);

        if (LOGGER.isDebugEnabled()) {
            LOGGER.debug("Timer {} fired. Deleting timer.", timerEntity.getId());
        }

        jobServiceConfiguration.getTimerJobScheduler().rescheduleTimerJobAfterExecution(timerEntity, variableScope);
```

人先办完：这一步的执行记录被删，挂在它下面的定时作业在同一事务里一起删掉。

<!-- src: modules/flowable-engine/src/main/java/org/flowable/engine/impl/persistence/entity/ExecutionEntityManagerImpl.java:1012-1021 -->
```java
        if (!enableExecutionRelationshipCounts
                || (enableExecutionRelationshipCounts && ((CountingExecutionEntity) executionEntity).getTimerJobCount() > 0)) {
            engineConfiguration.getJobServiceConfiguration().getTimerJobService().deleteTimerJobsByExecutionId(executionEntity.getId());
        }

        JobService jobService = engineConfiguration.getJobServiceConfiguration().getJobService();
        if (!enableExecutionRelationshipCounts
                || (enableExecutionRelationshipCounts && ((CountingExecutionEntity) executionEntity).getJobCount() > 0)) {
            jobService.deleteJobsByExecutionId(executionEntity.getId());
        }
```

**到点和办完同时到，认先提交的事务。** 带版本号的行，删的时候带版本条件，删到 0 行就抛乐观锁异常，整个事务回滚。

<!-- src: modules/flowable-engine-common/src/main/java/org/flowable/common/engine/impl/db/DbSqlSession.java:685-691 -->
```java
            // It only makes sense to check for optimistic locking exceptions
            // for objects that actually have a revision
            if (entity instanceof HasRevision) {
                int nrOfRowsDeleted = sqlSession.delete(deleteStatement, entity);
                if (nrOfRowsDeleted == 0) {
                    throw new FlowableOptimisticLockingException(entity + " was updated by another transaction concurrently");
                }
```

- 办完先提交：到点那个事务删自己的作业行删到 0 行，回滚。催办、转交都不生效。
- 打断式的到点先提交：办理那个事务要删的任务和执行记录已经没了或变了，办理人收到异常。
- 不打断（只催办）：任务还在，之后照常能办。

过了期限但定时作业还没跑时，人照样能办。期限不会自己让任务失效。

边界事件分打断和不打断两种，定义流程时写死。周期定时只有不打断的会重复。没给次数和结束时间时一直重复。

## 实现者写什么

流程作者填：时长、日期或周期表达式，日历，结束时间，打断与否，超时后的出线。「转给上级」「自动通过」就是出线后面接的节点。三种时间一个都没给，或算不出到期时刻，进入这一步时抛异常。

## 写错了谁来拦

- 定时定义缺时间，或表达式算出的类型不认识：进入这一步时抛异常。
- 办完和到点撞车：版本号拦下后提交的一方。办理接口要能把这个异常翻成「这张单已经被处理」。
- 处置里发出去的催办消息不随事务回滚。
- 到点那一步自己抛异常：作业按剩余重试次数隔一会儿再试，用完进死信表，之后不再自动触发。要有人盯死信。
- 升级链没有层数上限、周期催办没给次数：框架不拦。

## 照着写

### 规则

1. 期限和待办写在同一张表、同一个事务里，到点靠扫库，不靠内存定时器。检查：重启后仍会转交。
2. 办理和到点都用条件更新：仍在待办、版本没变才改。到点一方改到 0 行就什么都不做；办理人改到 0 行要重读，单子已不在待办才回「已被处理」（只是被扫描认领过就再改一次）。检查：并发一千次，每张单只有一个结果，待办中的单子不会回绝办理人。
3. 到点处置只回三种结果：已处理、再等等、放弃。处置函数不改单子，改单子由框架做。检查：回调拿到的是不可变记录。
4. 定义里写全：每一级的首期限和总时限，以及最多再等几次、每次再等上限、处置时限。每一级都要满足：总时限 ≥ 首期限 + 次数 × 再等上限 +（次数 + 1）× 处置时限。检查：任一级算不拢就启动报错。
5. 处置带时限，超时按放弃；总时限由扫描线程判，不管处置在不在跑。检查：让处置挂住，单子仍按时转走。
6. 转上级 = 关旧待办 + 开新待办 + 插一行给新责任人的通知，一个事务；到顶或没有上级转人工，通知值班台；缺省每一级都有期限、到顶转人工；业务明说最后一级不再计时才配成不计时，并且要有报表或告警盯着。转交写不进去：第 n 次失败隔 n × 基数再试，到次数上限就停止计时、告警，单子仍归原办理人，修好后人工放回。检查：上级查询一直出错时，重试次数到顶就停，不会每轮都试。
7. 对外发的消息都带幂等键：催办用「单号 + 第几次」，转交通知用新单号，停止计时的告警带版本号（放回后再停下是另一条）；事务外发，发成才删通知行。宕机后会再发一次。检查：同键只发一条。
8. 对外承诺「几天内转交」按级算：「首期限 + 次数 × 再等上限 +（次数 + 1）×（扫描间隔 + 处置时限）」，每次到点都要等下一轮扫描。检查：承诺的数不小于这个和。

### 骨架

到点的动作有两种，用同一份代码：

| | 到点要先判断（催一下、查外部系统、再等） | 到点只有一个固定动作：转上级，只改本库 |
|---|---|---|
| 处置函数 | 自己写，在事务外跑 | 传 `ESCALATE_ONLY`：扫描线程直接做条件更新，不认领、不另起线程 |
| 次数、时限 | 按实际配 | 次数填 0；处置时限填事务超时；总时限填「首期限 + 事务超时」 |
| 规则 | 全部要守 | 1、2、6、7、8 照旧；3 用不上；4 按次数 0 算；5 换成事务自带超时 |

只做固定转上级时可以删掉的（照下面删完编译、运行过）：

- 类型：`Verdict`；`State.HANDLED`。
- 字段：`Step.waits`、`Step.hardDeadline`（`with` 和调它的地方、`create` 跟着少传）；`Level.total`（没了它，规则 4 的检查整段删，规则 8 按次数 0 留一行：`promised ≥ first + scanEvery + handlerTimeout`）；`Policy.maxWaits`、`Policy.maxWait`。
- `ApprovalFlow` 里：`ESCALATE_ONLY`、`onTimeout`（含构造参数）、`pool`、`apply`；`fire` 只剩两步：不在待办或没有期限就返回，到了 `nextFire` 就调 `giveUp`。
- `main` 里：处置函数和 `sent`。分页扫描也只按 `nextFire` 查。

示意，Java 21。复核时用内存表和可拨的时钟跑了逐级升级主路径，完整版（传 `ESCALATE_ONLY`）和按上面删过的版本各一遍：4 小时升一级、再 2 小时升一级、到点前办了不升、换一个实例接着扫期限还在、办理和两个扫描线程对撞 300 轮每轮 20 张单；停机 10 小时的两种起算各跑一次。处置函数那一路这次只验了认领后的下一级起算时刻，超时、再等、重试到顶和放回没有重跑。没跑到：真表上的事务和事务超时（规则 1、5、6）、多进程、进程强杀；`main` 只编译。

<!-- skel -->
```java
import java.time.*; import java.util.*;
import java.util.concurrent.*; import java.util.function.*;
enum State { PENDING, APPROVED, ESCALATED, NEEDS_HUMAN, HANDLED }
sealed interface Verdict { record Handled() implements Verdict {} record WaitMore(Duration extra) implements Verdict {}
    record GiveUp() implements Verdict {} }
record Step(String id, String assignee, int level, State state, Instant nextFire, Instant hardDeadline, int waits, int fails, long version) {
    Step with(State s, Instant next, int w, int f) { return new Step(id, assignee, level, s, next, hardDeadline, w, f, version + 1); }
}
record Level(Duration first, Duration total, Duration promised) {}
record Policy(List<Level> levels, boolean topUntimed, int maxWaits, Duration maxWait, // topUntimed：levels 之上还有一级，由人拿着、不计时
              Duration handlerTimeout, Duration scanEvery, int maxFails, Duration retryAfter) {
    Policy {
        levels = List.copyOf(levels);
        if (levels.isEmpty() || maxFails < 1 || !retryAfter.isPositive()) throw new IllegalStateException("缺级别期限或重试设置");
        for (Level l : levels) { // 规则 4：每一级各自算得拢
            Duration need = l.first().plus(maxWait.multipliedBy(maxWaits)).plus(handlerTimeout.multipliedBy(maxWaits + 1L));
            if (l.total().compareTo(need) < 0) throw new IllegalStateException("总时限至少要 " + need);
            if (l.promised().compareTo(need.plus(scanEvery.multipliedBy(maxWaits + 1L))) < 0) throw new IllegalStateException("承诺的时长做不到"); // 规则 8
        }
    }
    int top() { return topUntimed ? levels.size() : levels.size() - 1; }
}
final class Steps { // 规则 1：上线换成待办表和通知表，期限是待办表的列
    final Map<String, Step> rows = new ConcurrentHashMap<>();
    final Map<String, String> outbox = new ConcurrentHashMap<>(); // 通知键 → 收件人
    // 规则 6：一个事务。带 version 条件改旧行，改到了才插新行和通知行
    synchronized boolean change(Step old, Step next, Step opened, String key, String to) {
        if (!rows.replace(old.id(), old, next)) return false;
        if (opened != null) rows.put(opened.id(), opened); if (key != null) outbox.put(key, to);
        return true;
    }
    boolean replace(Step old, Step next) { return change(old, next, null, null, null); }
}
final class ApprovalFlow {
    static final Function<Step, Verdict> ESCALATE_ONLY = s -> new Verdict.GiveUp(); // 固定动作、只改本库时传它
    private final Steps steps; private final Policy policy; private final Clock clock;
    private final UnaryOperator<String> bossOf; private final Function<Step, Verdict> onTimeout; // bossOf 的实现要带超时
    private final ExecutorService pool = Executors.newVirtualThreadPerTaskExecutor(); // 挂住的处置不占别人的线程
    ApprovalFlow(Steps steps, Policy policy, Clock clock, UnaryOperator<String> bossOf, Function<Step, Verdict> onTimeout) {
        this.steps = steps; this.policy = policy; this.clock = clock; this.bossOf = bossOf; this.onTimeout = Objects.requireNonNull(onTimeout);
    }
    private Step create(String id, String assignee, int level) {
        Level l = level < policy.levels().size() ? policy.levels().get(level) : null; // null：这一级不计时
        Instant now = clock.instant();
        return new Step(id, assignee, level, State.PENDING, l == null ? null : now.plus(l.first()), l == null ? null : now.plus(l.total()), 0, 0, 0);
    }
    void open(String id, String assignee) { if (steps.rows.putIfAbsent(id, create(id, assignee, 0)) != null) throw new IllegalStateException("重复开单 " + id); }
    boolean approve(String id, String who) {
        while (true) {
            Step s = steps.rows.get(id);
            if (s == null || s.state() != State.PENDING || !s.assignee().equals(who)) return false;
            if (steps.replace(s, s.with(State.APPROVED, null, s.waits(), s.fails()))) return true; // 规则 2：抢同一个条件更新；只是被认领过就重读
        }
    }
    void scan() {
        Instant now = clock.instant(); for (Step s : List.copyOf(steps.rows.values()))
            try { fire(s, now); } catch (RuntimeException e) { System.err.println(s.id() + " 处理失败：" + e); } // 一张出错不挡后面的
    }
    private void fire(Step s, Instant now) {
        if (s.state() != State.PENDING || s.nextFire() == null) return; // 不计时的级别、停下的单
        boolean due = !now.isBefore(s.nextFire());
        if (s.fails() > 0) { if (due) giveUp(s); return; } // 上次没写进去：到了重试时刻才再做
        if (!now.isBefore(s.hardDeadline())) { giveUp(s); return; } // 规则 5：总时限在这里判，不等处置函数
        if (!due) return;
        if (onTimeout == ESCALATE_ONLY) { giveUp(s); return; }
        Step claimed = s.with(State.PENDING, now.plus(policy.handlerTimeout().multipliedBy(2)), s.waits(), 0); // 先认领；进程死了会重新扫到
        if (!steps.replace(s, claimed)) return;
        CompletableFuture.supplyAsync(() -> onTimeout.apply(claimed), pool) // 规则 5：处置带时限，超时或抛异常按放弃
                .orTimeout(policy.handlerTimeout().toMillis(), TimeUnit.MILLISECONDS)
                .exceptionally(e -> new Verdict.GiveUp()).thenAccept(v -> apply(claimed, v))
                .whenComplete((ok, e) -> { if (e != null) System.err.println(claimed.id() + " 收尾失败：" + e); });
    }
    private void apply(Step s, Verdict v) { // 规则 3：只有这里按结果改单子；版本对不上说明人已经办了
        switch (v) {
            case Verdict.Handled h -> steps.replace(s, s.with(State.HANDLED, null, s.waits(), 0));
            case Verdict.WaitMore w when s.waits() < policy.maxWaits() -> {
                Duration d = w.extra().compareTo(policy.maxWait()) > 0 ? policy.maxWait() : w.extra();
                steps.replace(s, s.with(State.PENDING, clock.instant().plus(d), s.waits() + 1, 0));
            }
            default -> giveUp(s);
        }
    }
    private void giveUp(Step s) {
        try {
            String boss = s.level() < policy.top() ? bossOf.apply(s.assignee()) : null;
            Step next = boss == null ? null : create(s.id() + "/" + (s.level() + 1), boss, s.level() + 1);
            // 规则 6、7：到顶或没有上级就转人工；通知行和状态一起提交
            steps.change(s, s.with(next == null ? State.NEEDS_HUMAN : State.ESCALATED, null, s.waits(), s.fails()),
                    next, next == null ? s.id() + ":human" : next.id(), next == null ? "值班台" : boss);
        } catch (RuntimeException e) { // 规则 6：间隔逐次加长；次数用完停止计时、告警
            int f = s.fails() + 1; boolean stop = f >= policy.maxFails();
            Instant retry = stop ? null : clock.instant().plus(policy.retryAfter().multipliedBy(f));
            steps.change(s, s.with(State.PENDING, retry, s.waits(), f), null, stop ? s.id() + ":stuck:" + s.version() : null, "值班台"); // 规则 7：放回后再停下要能再告警
        }
    }
    boolean resume(String id) { // 修好原因后人工放回
        Step s = steps.rows.get(id); return s != null && s.state() == State.PENDING && s.fails() >= policy.maxFails() && steps.replace(s, s.with(State.PENDING, clock.instant(), s.waits(), 0));
    }
    void sendNotices(BiConsumer<String, String> send) { // 规则 7：事务外发，发成才删行
        steps.outbox.forEach((key, to) -> { try { send.accept(key, to); steps.outbox.remove(key, to); } catch (RuntimeException e) { System.err.println(key + " 没发出：" + e); } });
    }
}
class ApprovalApp {
    public static void main(String[] args) { // 组长 3 天、经理 1 天；业务明说再往上的总监不计时
        var 组长级 = new Level(Duration.ofDays(3), Duration.ofDays(5), Duration.ofDays(5));
        var 经理级 = new Level(Duration.ofDays(1), Duration.ofDays(3), Duration.ofDays(3));
        Policy p = new Policy(List.of(组长级, 经理级), true, 1, Duration.ofDays(1), Duration.ofSeconds(10), Duration.ofMinutes(1), 5, Duration.ofMinutes(5));
        Set<String> sent = ConcurrentHashMap.newKeySet(); // 上线换成落库的去重
        ApprovalFlow flow = new ApprovalFlow(new Steps(), p, Clock.systemUTC(), who -> Map.of("组长", "经理", "经理", "总监").get(who), step -> {
            if (step.waits() > 0) return new Verdict.GiveUp();
            if (sent.add(step.id() + ":" + step.waits())) System.out.println("催办 " + step.assignee()); // 规则 7：单号加第几次做幂等键
            return new Verdict.WaitMore(Duration.ofDays(1));
        });
        flow.open("leave-42", "组长");
        Executors.newSingleThreadScheduledExecutor().scheduleWithFixedDelay(() -> {
            try { flow.scan(); flow.sendNotices((key, to) -> System.out.println("通知 " + to + " " + key)); } catch (RuntimeException e) { System.err.println("本轮扫描失败：" + e); }
        }, 0, p.scanEvery().toMillis(), TimeUnit.MILLISECONDS);
        System.out.println(flow.approve("leave-42", "组长") ? "已通过" : "单子已被处理");
    }
}
```

### 边界情况

- 空输入或 null：没有处置函数构造即失败；单子不存在或办理人不对，`approve` 返回假。找不到上级转人工。
- 重复或重入：重复单号开单抛异常；重复点通过，第二次返回假。
- 并发：办理、扫描、处置结果都抢同一行的版本。扫描和处置结果输了就不做事；办理输给认领会重读再改。
- 处置自己失败：处置函数超时或抛异常按放弃，所以催办发不出、又不想因此转交的，在处置里自己接住。转交写不进去按规则 6 退避，示例是隔 5、10、15、20 分钟再试，第 5 次失败停下告警；这段时间可能超出对外承诺。连失败次数都写不进（库挂了）只记日志，下一轮再来。
- 通知发不出：骨架留着通知行每轮重发，不计次数。上线照 [死信与挪回](../x7/S46-dead-letter-and-move-back.md) 记次数、超限挪走告警；通知行怎么和状态同事务写见 [待发记录](../x15/S33-job-row-in-same-transaction.md)。
- 超时只是不再等处置函数，线程可能还在跑，里面的外部调用自己要带超时。
- 数量或时间上限：再等次数、总时限、升级层数、失败次数都有上限。总时限按每一级各算，整条链最长是各级之和。不计时的末级和转人工的单没有任何自动动作，要有报表盯着。
- 长时间运行：期限在库里，重启不丢。骨架扫全表，上线分页查待办且 `nextFire` 非空的单：`nextFire` 到了，或没失败过且 `hardDeadline` 到了；停下的单 `nextFire` 为空，不占页。`sent` 在内存里，上线换成落库的去重。
- 停机期间过期的链：骨架的下一级从实际升级的时刻起算。停 10 小时、客服限 4 小时、主管限 2 小时，开机第一轮升给主管，主管仍有完整 2 小时。要按原定时刻算：`create` 多收一个起算时刻，`giveUp` 传上一级的原定到期时刻（固定转上级、没重试过时就是 `s.nextFire()`；走处置函数的单认领时改过 `nextFire`，再等、重试过的也改过，要在 `Step` 上另记一列）；这样主管那张一开就过期，下一轮接着往上走。
- 工作时间：首期限和总时限都在 `create` 里算，按工作时间只换掉这里算到期时刻的算法（抽成一个函数），别处不动；骨架按自然时间。

### 和规格卡不一样的地方

- 框架到点直接走建模时画好的出线，不分三种结果，不限再等次数和总时限。**听规格卡**。
- 框架的处置和删定时作业在一个事务里，撞车靠版本号整体回滚。骨架在处置要调外部系统时放在事务外跑、结果回来再条件更新；固定动作且只改本库时照框架放进同一事务（`ESCALATE_ONLY`）。规格卡的几个数仍要配，按上表退化。**听规格卡**。
- 框架里过了期限、作业还没跑时仍可办理。骨架相同：以谁先改到状态为准。业务要求「过点一律不收」时，在 `approve` 里加时间判断，那是业务规则。
- 规格卡要求每个请求都有总时限、到点必须有结论。骨架有两种单不再计时：配了不计时的末级、转交写不进去到次数上限的。业务代码缺省听规格卡：每一级都有期限、到顶转人工；业务明说最后一级不再计时才配成不计时（同规则 6）。这种单和停止计时的单都要有报表或告警盯着。
