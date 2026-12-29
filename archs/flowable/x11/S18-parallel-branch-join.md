# 分几路同时办，全部回来才往下走（`ParallelGatewayActivityBehavior`）

[← 返回](README.md) · [规格卡](../../../shapes/S18-request-completion.md) · 实例 [`Z08-03`](cases/Z08-03.md)，部分 · [`Z07-06`](cases/Z07-06.md)，部分 · [`Z06-08`](cases/Z06-08.md)，部分

## 什么时候照它写

一张单分给几路同时处理，路数在分出时就定了，全部回来才进下一步。例子：采购申请由财务、法务、采购三个部门同时审，三家都回来才能下单。

什么时候别用：够几份同意就算过，或任何一份否决就要立刻结束、不等其余的（「全部通过才放行、一个拒绝马上拒绝」），看[会签](S18-multi-instance-vote.md)；本页是有一路没通过也等全部回来。份是外部系统、结果靠回调送回来的，回调怎么应答也看会签页。

## 框架固定的流程

**并行网关**：到达的那条执行先失活，锁住上层作用域，再查库里停在这个网关的失活执行有几条。条数等于入线条数就放行。它只数个数，不认是从哪条线来的：同一条线到两次也算两份，照样放行（类注释自己写明）。

<!-- src: modules/flowable-engine/src/main/java/org/flowable/engine/impl/bpmn/behavior/ParallelGatewayActivityBehavior.java:79-86 -->
```java
        ExecutionEntityManager executionEntityManager = CommandContextUtil.getExecutionEntityManager();
        Collection<ExecutionEntity> joinedExecutions = executionEntityManager.findInactiveExecutionsByActivityIdAndProcessInstanceId(execution.getCurrentActivityId(), execution.getProcessInstanceId());
        if (multiInstanceExecution != null) {
            joinedExecutions = cleanJoinedExecutions(joinedExecutions, multiInstanceExecution);
        }

        int nbrOfExecutionsToJoin = parallelGateway.getIncomingFlows().size();
        int nbrOfExecutionsCurrentlyJoined = joinedExecutions.size();
```

放行时删掉其余到达者，让当前这条走全部出线，出线上的条件不看。

<!-- src: modules/flowable-engine/src/main/java/org/flowable/engine/impl/bpmn/behavior/ParallelGatewayActivityBehavior.java:115-116 -->
```java
            // TODO: potential optimization here: reuse more then 1 execution, only 1 currently
            CommandContextUtil.getAgenda().planTakeOutgoingSequenceFlowsOperation((ExecutionEntity) execution, false); // false -> ignoring conditions on parallel gw
```

**包容网关**：分出时按条件走若干条。汇合处不记应到几路，每次按流程图现算：同一父执行下还有没有人能走到这里。没有了就放行。

<!-- src: modules/flowable-engine/src/main/java/org/flowable/engine/impl/bpmn/behavior/InclusiveGatewayActivityBehavior.java:72-81 -->
```java
        while (!oneExecutionCanReachGatewayInstance && executionIterator.hasNext()) {
            ExecutionEntity executionEntity = executionIterator.next();
            if (!executionEntity.getActivityId().equals(execution.getCurrentActivityId())) {
                if (ExecutionGraphUtil.isReachable(execution.getProcessDefinitionId(), executionEntity.getActivityId(), execution.getCurrentActivityId())) {
                    //Now check if they are in the same "execution path"
                    if (executionEntity.getParentId().equals(execution.getParentId())) {
                        oneExecutionCanReachGatewayInstance = true;
                        break;
                    }
                }
```

**子流程和流程实例收尾**是同一个意思的嵌套版：一条分支结束，现数同一父执行下还在的子执行（停在汇合点的也算，边界事件的不算），为零才向上一层收尾。

<!-- src: modules/flowable-engine/src/main/java/org/flowable/engine/impl/agenda/EndExecutionOperation.java:273-285 -->
```java
        if (getNumberOfActiveChildExecutionsForExecution(executionEntityManager, parentExecution.getId()) == 0) {

            ExecutionEntity executionToContinue = null;

            if (subProcess != null) {

                // In case of ending a subprocess: go up in the scopes and continue via the parent scope
                // unless its a compensation, then we don't need to do anything and can just end it

                if (subProcess.isForCompensation()) {
                    agenda.planEndExecutionOperation(parentExecution);
                } else {
                    executionToContinue = handleSubProcessEnd(executionEntityManager, parentExecution, subProcess);
```

到达记录落库，跨事务累计。两路同时到时，锁父作用域让其中一个事务因版本号失败（推断：调用方要重做）。

## 实现者写什么

在流程图上画入线和出线。条数就是汇合数。没有代码扩展点，没有地方合并各路结果（各路写流程变量，下一个节点自己读）。

## 写错了谁来拦

部署时的流程校验不查汇合能不能到齐。运行时只有行为挂错节点类型才抛异常。

| 写错 | 结果 |
|---|---|
| 某条入线永远到不了（上游是排他分支） | 并行网关一直停着，没有超时 |
| 某一路审批没人办 | 一直停着，要另画定时事件 |
| 某一路出了错 | 网关没有「这一路失败」的入口 |

## 照着写

### 规则

1. 分出时就把应到的几路（份名，如部门代码）落库，不空、不重；有条件分支的，在这时按条件算定，汇合时不再推算。检查：改了金额门槛，已分出的单应到几路不变。
2. 到达按份名记，一路只认第一次。检查：财务回两次，仍等法务和采购；名单外的份名报错。
3. 全部回来才收口，有一路没通过整体就没通过。下一步只触发一次。检查：财务驳回后仍等另外两家；三家到齐只触发一次。
4. 记到达、判定、改状态和收口回调在同一个事务里，锁父行；回调只写本库（推进单据、落待发作业），抛错整笔回滚。检查：最后两路同时到，只收口一次；回调抛错后这一路的到达也没记上，重试能成功。
5. 处理出错也是一种到达（记「失败」），不能让这一路永远不来。检查：让法务系统报错并回「失败」，单子能收口。
6. 每组有总时限，到点走同一个出口：没回的记「未回」、撤掉待办，之后到的只记录。检查：时钟拨过时限，结论是超时；补到的意见不改结论。
7. 合并照份名清单点名，按清单顺序。检查：换到达顺序，结果相同。
8. 某一路里面又分几路时，一路只挂一个里层，这一路只能由里层收口来记，且在同一事务里；里层时限不晚于外层；外层收口时还没完的里层一并取消。检查：直接回这一路报错；里层到齐后外层少一路；外层超时后里层待办全撤。

### 骨架

示意。Java 21 编译并用内存版跑过 27 个用例，8 条规则都有用例，含 16 个线程抢收口 500 轮。没跑到：真数据库的行锁、死锁、待办表回滚；`PurchaseService` 只编译。内存版的 `tx` 冒充数据库事务；上线时换成数据库事务，锁组记录行。

<!-- skel -->
```java
import java.time.*;
import java.util.*;
import java.util.function.*;

enum Reply { APPROVED, REJECTED, FAILED, NO_REPLY }
enum State { OPEN, APPROVED, NOT_APPROVED, EXPIRED, CANCELLED }
record Upper(String group, String key) {}                  // 这一组算作外层哪一组的哪一路
record Group(String id, List<String> keys, Upper upper, Instant deadline,
             Map<String, Reply> replies, State state) {}
record Result(String id, State state, List<Map.Entry<String, Reply>> replies) {}
interface Todos { void open(String group, String key); void cancel(String group, String key); } // 同一个库

final class JoinEngine {
    private Map<String, Group> rows = new HashMap<>();
    private final Todos todos; private final Clock clock; private final Consumer<Result> onClosed;
    JoinEngine(Todos todos, Clock clock, Consumer<Result> onClosed) {
        this.todos = todos; this.clock = clock; this.onClosed = Objects.requireNonNull(onClosed);
    }
    // 规则 4：一个事务，抛异常整笔回滚
    private synchronized <T> T tx(Supplier<T> work) {
        Map<String, Group> before = new HashMap<>(rows);
        try { return work.get(); } catch (RuntimeException | Error e) { rows = before; throw e; }
    }
    void open(String id, List<String> keys, Upper upper, Duration limit) {
        if (keys.isEmpty() || new HashSet<>(keys).size() != keys.size()    // 规则 1
                || limit.isNegative() || limit.isZero())
            throw new IllegalArgumentException("应到清单为空、重名或时限不对 " + id);
        tx(() -> {
            if (rows.containsKey(id)) throw new IllegalStateException("重复分出 " + id);
            Instant deadline = clock.instant().plus(limit);
            if (upper != null) {                                           // 规则 8
                Group up = Objects.requireNonNull(rows.get(upper.group()));
                if (up.state() != State.OPEN || !up.keys().contains(upper.key()) || up.replies().containsKey(upper.key())
                        || deadline.isAfter(up.deadline())
                        || rows.values().stream().anyMatch(g -> upper.equals(g.upper())))   // 一路只挂一个里层
                    throw new IllegalStateException("挂不到外层 " + id);
                todos.cancel(upper.group(), upper.key());                   // 规则 8：这一路改由里层办
            }
            rows.put(id, new Group(id, List.copyOf(keys), upper, deadline, Map.of(), State.OPEN)); // 规则 1、6
            keys.forEach(k -> todos.open(id, k));
            return null;
        });
    }
    State arrive(String id, String key, Reply reply) {
        if (reply == null || reply == Reply.NO_REPLY) throw new IllegalArgumentException("意见不对");
        return tx(() -> {
            if (rows.values().stream().anyMatch(g -> g.state() == State.OPEN && new Upper(id, key).equals(g.upper())))
                throw new IllegalStateException("这一路由里层收口 " + key);     // 规则 8
            return record(id, key, reply);
        });
    }
    private State record(String id, String key, Reply reply) {
        Group g = Objects.requireNonNull(rows.get(id), "没有这一组 " + id);
        if (!g.keys().contains(key)) throw new IllegalArgumentException("清单里没有 " + key); // 规则 2
        if (g.state() == State.OPEN && !clock.instant().isBefore(g.deadline())) {
            close(g, State.EXPIRED);                                        // 规则 6
            g = rows.get(id);
        }
        if (g.state() != State.OPEN) {                                      // 规则 6：收口后只记日志
            System.getLogger("join").log(System.Logger.Level.INFO, "迟到 " + id + "/" + key + " " + reply);
            return g.state();
        }
        if (g.replies().containsKey(key)) return State.OPEN;                // 规则 2：一路只认一次
        Map<String, Reply> replies = new HashMap<>(g.replies());
        replies.put(key, reply);                                            // 规则 5：失败也是到达
        todos.cancel(id, key);
        g = new Group(id, g.keys(), g.upper(), g.deadline(), Map.copyOf(replies), State.OPEN);
        rows.put(id, g);
        if (replies.size() < g.keys().size()) return State.OPEN;            // 规则 3：全部回来才收口
        boolean ok = replies.values().stream().allMatch(r -> r == Reply.APPROVED);
        close(g, ok ? State.APPROVED : State.NOT_APPROVED);
        return rows.get(id).state();
    }
    private void close(Group g, State state) {                              // 规则 3、6：唯一出口
        rows.put(g.id(), new Group(g.id(), g.keys(), g.upper(), g.deadline(), g.replies(), state));
        for (String key : g.keys()) {
            if (g.replies().containsKey(key)) continue;
            todos.cancel(g.id(), key);                                      // 规则 6
            for (Group inner : List.copyOf(rows.values()))                  // 规则 8：连里层一起撤
                if (inner.state() == State.OPEN && new Upper(g.id(), key).equals(inner.upper()))
                    close(rows.get(inner.id()), State.CANCELLED);
        }
        if (g.upper() == null)                                              // 规则 4、7：最外层才回调业务
            onClosed.accept(new Result(g.id(), state, g.keys().stream()
                    .map(k -> Map.entry(k, g.replies().getOrDefault(k, Reply.NO_REPLY))).toList()));
        else if (state != State.CANCELLED)                                  // 规则 8：给外层记一份
            record(g.upper().group(), g.upper().key(), state == State.APPROVED ? Reply.APPROVED
                    : state == State.NOT_APPROVED ? Reply.REJECTED : Reply.FAILED);
    }
    void expireDue() {                                                      // 定时任务调
        List<String> due = tx(() -> rows.values().stream()
                .filter(g -> g.state() == State.OPEN && !clock.instant().isBefore(g.deadline()))
                .map(Group::id).toList());
        for (String id : due)
            try {
                tx(() -> { if (rows.get(id).state() == State.OPEN) close(rows.get(id), State.EXPIRED); return null; });
            } catch (RuntimeException e) {                                  // 这一组回滚、下轮再扫
                System.getLogger("join").log(System.Logger.Level.ERROR, "超时收口失败 " + id, e);
            }
    }
}

interface Orders { void advance(String id, State state); }                 // 同一个库
final class PurchaseService {                                              // 装配和调用方
    private final JoinEngine engine;
    PurchaseService(Todos todos, Orders orders) {
        engine = new JoinEngine(todos, Clock.systemUTC(), r -> orders.advance(r.id(), r.state())); // 规则 4
    }
    void submit(String orderId, long amount) {
        List<String> keys = new ArrayList<>(List.of("finance", "purchasing"));
        if (amount > 100_000) keys.add("legal");                            // 规则 1：分出时算定
        engine.open(orderId, keys, null, Duration.ofDays(5));
    }
    void splitFinance(String orderId) {                                     // 财务内部再分两路
        engine.open(orderId + "/finance", List.of("budget", "tax"), new Upper(orderId, "finance"), Duration.ofDays(3));
    }
    State review(String group, String dept, Reply reply) { return engine.arrive(group, dept, reply); }
    void onTimer() { engine.expireDue(); }
}
```

### 边界情况

- 空输入或 null：空清单分出时抛错；意见为 null 报错。
- 重复、重入：同一组分出两次报错；同一路到两次按第一次算。
- 并发：靠 `tx` 串行。换数据库后锁组记录；嵌套时里层到外层要锁两行，外层超时是反着锁的，死锁要整笔重做。
- 失败、超时：见规则 4、5、6。扫描逐组接住异常、记日志，一组抛错不挡后面的组；告警要自己接。里层分出时限要留在外层之内，外层快到期时里层会被拒。
- 数量上限：路数和嵌套层数骨架没有限制，业务定上限。
- 长时间运行：已收口的组清理、迟到意见落表（骨架只记日志），没有处理。

### 和规格卡不一样的地方

- 规格卡要求份有名字、父对象持清单。框架只数到达个数，同一路到两次算两份，包容网关连应到几路都不记。**听规格卡**（规则 1、2）。
- 规格卡要求超时、出错都走同一个出口。网关没有超时和失败入口，收口后到的结果也没有记录的地方。**听规格卡**（规则 5、6）。
- 规格卡要求合并点名、父超时盖住子请求。框架没有合并，嵌套收尾只现数还在的子执行。**听规格卡**（规则 7、8）。
