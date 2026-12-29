# 会签：几个人各办一份，够数就收口（`ParallelMultiInstanceBehavior`）

[← 返回](README.md) · [规格卡](../../../shapes/S18-request-completion.md) · 实例 [`Z08-02`](cases/Z08-02.md)，部分

## 什么时候照它写

一件事按名单分成几份各办各的，看着已到的结果判「通过、否决、还要等」，只往下走一次。例子：费用报销单由三人会签，两人同意即通过，剩下那位的待办撤掉。「全部通过才放行、任何一份否决立刻结束」也照本页（判断用「全部同意」）。份也可以是外部系统，结果靠回调送回来。

什么时候别用：有人否决了也要等全部回来再下结论，或某一路里面又分几路，看[并行分支汇合](S18-parallel-branch-join.md)。

## 框架固定的流程

按集合或次数算出份数。负数抛错，零份不建任何东西、直接离开这个节点。并行版一次建齐全部子执行，再挨个执行。

<!-- src: modules/flowable-engine/src/main/java/org/flowable/engine/impl/bpmn/behavior/ParallelMultiInstanceBehavior.java:65-76 -->
```java
        int nrOfInstances = resolveNrOfInstances(multiInstanceRootExecution);
        if (nrOfInstances < 0) {
            throw new FlowableIllegalArgumentException("Invalid number of instances: must be non-negative integer value" + ", but was " + nrOfInstances);
        } else if (nrOfInstances == 0) {
            // This is the same logic as with the Sequential multi instance behaviour.
            // Variables will not be created
            return nrOfInstances;
        }

        setLoopVariable(multiInstanceRootExecution, NUMBER_OF_INSTANCES, nrOfInstances);
        setLoopVariable(multiInstanceRootExecution, NUMBER_OF_COMPLETED_INSTANCES, ParallelMultiInstanceLoopVariable.completed(multiInstanceRootExecution.getId()));
        setLoopVariable(multiInstanceRootExecution, NUMBER_OF_ACTIVE_INSTANCES, ParallelMultiInstanceLoopVariable.active(multiInstanceRootExecution.getId()));
```

每办完一份：存这一份的聚合值，算完成条件。已完成数到了总数，或条件为真，当场离开。否则看开关 `parallelMultiInstanceAsyncLeave`，它默认开着：**不锁任何父记录**，另建一个排他作业，提交后再查一次能不能离开。

<!-- src: modules/flowable-engine/src/main/java/org/flowable/engine/impl/bpmn/behavior/ParallelMultiInstanceBehavior.java:218-242 -->
```java
            boolean asyncLeave = usesParallelMultiInstanceLoopVariable
                && processEngineConfiguration.isParallelMultiInstanceAsyncLeave()
                && !isAsyncWithoutWaitStates(processEngineConfiguration); // when using the 'no wait states' flag, the regular leave logic should be executed.

            if (!asyncLeave) {
                // If we are not leaving async then we have to lock the parent scope
                lockFirstParentScope(executionEntity);
            }

            // When leaving one of the child executions we need to aggregate the information for it
            // Aggregation of all variables will be done in MultiInstanceActivityBehavior#leave()
            aggregateVariablesForChildExecution(execution, miRootExecution);

            boolean isCompletionConditionSatisfied = completionConditionSatisfied(execution.getParent());
            if (nrOfCompletedInstances >= nrOfInstances || isCompletionConditionSatisfied) {
                leave(executionEntity, nrOfInstances, nrOfCompletedInstances, isCompletionConditionSatisfied);

            } else if (asyncLeave) {
                JobService jobService = processEngineConfiguration.getJobServiceConfiguration().getJobService();
                JobEntity job = JobUtil.createJob(executionEntity, ParallelMultiInstanceActivityCompletionJobHandler.TYPE, processEngineConfiguration);

                jobService.createAsyncJob(job, true);
                jobService.scheduleAsyncJob(job);

            }
```

两个人同时办完时，各自看不到对方还没提交的那份，可能都不离开，靠这个作业补判（推断）。所以异步执行器要开着。把开关关掉才改成先锁父作用域（给父记录做一次更新），撞车时靠版本号让其中一个事务失败（推断：调用方要重做）。

并行版每办完一份还会重取一次集合算份数。取到空集合，就按零份直接离开节点。

离开时把子执行整棵删掉，没办的那几份连同待办一起没了，不能改成别的处置。聚合值按实例下标排好，交给聚合器合成一个变量，和谁先办完无关。

<!-- src: modules/flowable-engine/src/main/java/org/flowable/engine/impl/bpmn/behavior/MultiInstanceActivityBehavior.java:241-248 -->
```java
            sortVariablesByCounter(varValues, counterVariables);

            Object value = aggregator.aggregateMultiVariables(multiInstanceRootExecution, varValues, BaseVariableAggregatorContext.complete(aggregation));
            if (aggregation.isStoreAsTransientVariable()) {
                multiInstanceRootExecution.getParent().setTransientVariable(varName, value);
            } else {
                multiInstanceRootExecution.getParent().setVariable(varName, value);
            }
```

串行版一次只起一份，名单不单独落库，每一步重新取集合按下标拿。所以会签途中改了集合，后面拿到的人就跟着变。

## 实现者写什么

| 要写的 | 说明 |
|---|---|
| 集合或次数 | 决定份数。框架认下标，不认人 |
| `completionCondition` | 例如「同意数 ≥ 2」。同意数要自己记成变量；框架只数办完几份，不分同意和驳回 |
| 变量聚合 | 可选。把各份的意见合成一个变量，聚合器可自写 `VariableAggregator` |
| 整体时限 | 另画一个边界定时事件。它走的是另一条出线，不是会签本身的出口 |

## 写错了谁来拦

完成条件算出来不是布尔值就抛异常：

<!-- src: modules/flowable-engine/src/main/java/org/flowable/engine/impl/bpmn/behavior/MultiInstanceActivityBehavior.java:390-394 -->
```java
            Object value = expressionManager.createExpression(activeCompletionCondition).getValue(execution);
            
            if (!(value instanceof Boolean booleanValue)) {
                throw new FlowableIllegalArgumentException("completionCondition '" + activeCompletionCondition + "' does not evaluate to a boolean value");
            }
```

| 写错 | 结果 |
|---|---|
| 集合是空的 | 直接离开节点，相当于没人审就过了 |
| 够几个的数大于份数 | 不查。条件永远不真，等全部办完后按总数离开 |
| 反对的人太多，已经凑不够 | 没有这个出口，仍等剩下的人 |
| 集合里同一个人出现两次 | 按下标算两份 |
| 会签途中把集合变量清空 | 下一个人办完时按零份处理，直接离开节点 |
| 默认开关下没开异步执行器 | 最后几个人同时办完时，补判作业没人执行，节点停着（推断） |

## 照着写

### 规则

1. 开单时把名单（份名用人员编号或系统代号）和收口判断一起落库：名单不许为空、不许重名、不超过上限；要够 K 份的，`1 ≤ K ≤ 份数`。检查：空名单、重名、三人要四票都在开单时抛错。
2. 每一份按份名记一次结果，分同意、驳回、出错（对方报错或没有结论）。出错算到达还是接着等，装配时必须写明，没有缺省。检查：同一份再回一次，结果不变；两种写法下回一次出错，一种收口、一种仍在等。
3. 收口判断由业务给，只看名单和已到的结果，答「通过、否决、还要等」；全到齐了不许再答「还要等」。收口只有一个出口。检查：「全部同意」下第一个驳回就结束；「够两票」下两人驳回时第三人不用投就结束；下一步只触发一次。
4. 记结果、判定、改状态放在同一个事务里，先锁住父单这一行（或带版本号条件更新，冲突就整笔重做）。检查：两人同时投出第二张同意票，只收口一次。
5. 提前收口时剩下的份怎么处置要写明。这里是「取消」：同一事务里撤掉没回的份的待办；收口后到的结果只记下来，不改结论。回调入口对重复、迟到、查无此单都正常返回（应答成功），只有没记上才抛错让对方重投。检查：通过后补回一张驳回，结论不变、调用不报错；查无此单的回调不报错。
6. 开单时定下截止时刻落库，定时扫描到期的单走同一个出口；过了时刻才到的结果先按超时收口，再记为迟到。超时对外算什么，在收口回调里写明。检查：把时钟拨过时限，结论是超时，待办全撤，对外发的是拒绝，另有一条告警作业。
7. 合并照名单点名，按名单顺序输出，没回的记「未回」。检查：到的是同样几份时，换到达顺序输出相同。
8. 收口时的回调只写本库（推进单据、落待发的结论和告警作业），和改状态是同一个事务；发消息、打款交给作业做。回调抛错，这一份结果连同收口整笔回滚。检查：让回调抛一次异常，单据仍是进行中，重投能成功。

### 骨架

份是人还是外部系统，引擎一样，接法不同：

| | 份是人 | 份是外部系统，结果靠回调 |
|---|---|---|
| `Todos.open` | 建待办 | 写一条「去问」的作业行，和开单同事务 |
| `Todos.cancel` | 撤待办 | 这条问询不用再发（作业行删掉或执行前核对单据状态） |
| 结果入口 | `vote`，名单外的人报错 | `onCallback`，正常返回就应答成功 |
| 收口后对外发结论 | 回调里落作业行 | 同左 |

作业行怎么认领、重试、带固定幂等键，照[业务改动和作业行同事务](../x15/S33-job-row-in-same-transaction.md)；收口和登记要发的事在同一个事务里（规则 8）。超时的告警也就是一行作业：和收口同事务写，按那一页的办法发，发不出去按那一页的次数和转人工处理。回调的验签骨架不管。

示意。Java 21 编译并用内存版跑过 34 项检查和 600 轮对撞，8 条规则都有用例，含 8 个线程同时交票（部分轮次夹着超时扫描）600 轮。没跑到：真数据库的行锁、死锁、待办表回滚；`ExpenseService` 只跑了通过这一条路，超时对外发拒绝和登记告警那两行没跑到。`tx` 用内存版冒充数据库事务；上线时换成一个数据库事务，事务开头 `select … for update` 锁父单行。

<!-- skel -->
```java
import java.time.*; import java.util.*; import java.util.function.*;
enum Opinion { AGREE, REJECT, FAILED, NO_REPLY }          // FAILED：对方报错或没有结论
enum Decision { PASS, REJECT, WAIT }
enum OnFailed { COUNT, KEEP_WAITING }                     // 出错算到达（不算同意）/ 不算到达，接着等
enum Verdict { PENDING, PASSED, REJECTED, EXPIRED }
interface Rule {   // 规则 3：业务给的判断，只看名单和已到结果；落库时存规则名和参数
    Decision judge(List<String> voters, Map<String, Opinion> votes);
    static Rule atLeast(int k) {                          // 够 k 份同意；剩下全同意也不够就否决
        return (v, votes) -> {
            long agree = votes.values().stream().filter(o -> o == Opinion.AGREE).count();
            if (agree >= k) return Decision.PASS;
            return agree + v.size() - votes.size() < k ? Decision.REJECT : Decision.WAIT;
        };
    }
    static Rule unanimous() { return (v, votes) -> atLeast(v.size()).judge(v, votes); } // 一份不同意立即否决
}
record Sheet(String id, List<String> voters, Rule rule, Instant deadline,
             Map<String, Opinion> votes, Map<String, Opinion> late, Verdict verdict) {}
record Outcome(String id, Verdict verdict, List<Map.Entry<String, Opinion>> opinions) {}
interface Todos { void open(String sheetId, String key); void cancel(String sheetId, String key); } // 同一个库
final class SheetStore {
    private Map<String, Sheet> rows = new HashMap<>();
    // 规则 4：一个事务；抛异常整笔回滚（内存版只回滚单据，待办表靠数据库事务一起回滚）
    synchronized <T> T tx(Supplier<T> work) {
        Map<String, Sheet> before = new HashMap<>(rows);
        try { return work.get(); } catch (RuntimeException | Error e) { rows = before; throw e; }
    }
    Sheet lock(String id) { return Objects.requireNonNull(rows.get(id), "没有这张单 " + id); }
    void save(Sheet s) { rows.put(s.id(), s); }  boolean exists(String id) { return rows.containsKey(id); }
    List<String> due(Instant now) {
        return rows.values().stream().filter(s -> s.verdict() == Verdict.PENDING && !now.isBefore(s.deadline())).map(Sheet::id).toList();
    }
}

final class Countersign {
    private final SheetStore store; private final Todos todos; private final Clock clock;
    private final int maxVoters; private final OnFailed onFailed; private final Consumer<Outcome> onClosed;
    Countersign(SheetStore store, Todos todos, Clock clock, int maxVoters, OnFailed onFailed, Consumer<Outcome> onClosed) {
        this.store = store; this.todos = todos; this.clock = clock; this.maxVoters = maxVoters;
        this.onFailed = Objects.requireNonNull(onFailed);  // 规则 2：没有缺省
        this.onClosed = Objects.requireNonNull(onClosed);
    }
    void open(String id, List<String> voters, Rule rule, Duration limit) {
        // 规则 1：名单非空、不重、不超上限，判断和名单配得上
        if (voters.isEmpty() || voters.size() > maxVoters || new HashSet<>(voters).size() != voters.size()
                || rule.judge(voters, Map.of()) != Decision.WAIT || limit.isNegative() || limit.isZero())
            throw new IllegalArgumentException("会签配置不对: " + id);
        store.tx(() -> {
            if (store.exists(id)) throw new IllegalStateException("重复开单 " + id);
            store.save(new Sheet(id, List.copyOf(voters), rule, clock.instant().plus(limit), Map.of(), Map.of(), Verdict.PENDING)); // 规则 6：截止时刻落库
            voters.forEach(u -> todos.open(id, u));
            return null;
        });
    }
    void onCallback(String id, String key, Opinion opinion) {  // 规则 5：正常返回＝应答成功，抛异常＝让对方重投
        if (store.tx(() -> store.exists(id) && store.lock(id).voters().contains(key))) vote(id, key, opinion);
        else System.getLogger("sign").log(System.Logger.Level.WARNING, "查无此单或份 " + id + "/" + key);
    }
    Verdict vote(String id, String user, Opinion opinion) {
        if (opinion == null || opinion == Opinion.NO_REPLY) throw new IllegalArgumentException("结果不对");
        return store.tx(() -> {
            Sheet s = store.lock(id);
            if (!s.voters().contains(user)) throw new IllegalArgumentException("不在名单里 " + user); // 规则 2
            if (s.verdict() == Verdict.PENDING && !clock.instant().isBefore(s.deadline()))
                s = close(s, Verdict.EXPIRED);                     // 规则 6
            if (s.votes().containsKey(user)) return s.verdict();   // 规则 2：重复的不改
            if (s.verdict() != Verdict.PENDING) {                  // 规则 5：迟到的只记录
                Map<String, Opinion> late = new HashMap<>(s.late()); late.putIfAbsent(user, opinion);
                store.save(new Sheet(id, s.voters(), s.rule(), s.deadline(), s.votes(), Map.copyOf(late), s.verdict()));
                return s.verdict();
            }
            if (opinion == Opinion.FAILED && onFailed == OnFailed.KEEP_WAITING) return Verdict.PENDING; // 规则 2
            Map<String, Opinion> votes = new HashMap<>(s.votes()); votes.put(user, opinion);
            todos.cancel(id, user);                                // 办完的待办收掉
            s = new Sheet(id, s.voters(), s.rule(), s.deadline(), Map.copyOf(votes), s.late(), Verdict.PENDING);
            store.save(s);
            Decision d = s.rule().judge(s.voters(), s.votes());    // 规则 3
            if (d == Decision.WAIT && votes.size() == s.voters().size()) throw new IllegalStateException("全到齐了还在等 " + id);
            if (d == Decision.WAIT) return Verdict.PENDING;
            return close(s, d == Decision.PASS ? Verdict.PASSED : Verdict.REJECTED).verdict();
        });
    }
    void expireDue() { // 定时任务调；一张单一个事务
        for (String id : store.tx(() -> store.due(clock.instant())))
            try {
                store.tx(() -> {
                    Sheet s = store.lock(id);
                    if (s.verdict() == Verdict.PENDING) close(s, Verdict.EXPIRED); // 规则 3、6：同一个出口
                    return null;
                });
            } catch (RuntimeException e) {             // 这一单回滚、下轮再扫，不挡别的单
                System.getLogger("sign").log(System.Logger.Level.ERROR, "超时收口失败 " + id, e);
            }
    }
    private Sheet close(Sheet s, Verdict verdict) {   // 规则 3：唯一出口，调用前已确认是 PENDING
        Sheet done = new Sheet(s.id(), s.voters(), s.rule(), s.deadline(), s.votes(), s.late(), verdict); store.save(done);
        s.voters().stream().filter(u -> !s.votes().containsKey(u))
                .forEach(u -> todos.cancel(s.id(), u));    // 规则 5：取消剩下的
        onClosed.accept(new Outcome(s.id(), verdict, s.voters().stream()   // 规则 7：照名单点名
                .map(u -> Map.entry(u, s.votes().getOrDefault(u, Opinion.NO_REPLY))).toList()));
        return done;
    }
}

interface Claims { void advance(String id, String result); void enqueueConclusion(String id, boolean pass); void enqueueAlert(String id); } // 后两个各插一行作业，和收口同事务
final class ExpenseService { // 装配和调用方；Claims 和单据、待办在同一个库
    private final Countersign sign;
    ExpenseService(Todos todos, Claims claims) {
        sign = new Countersign(new SheetStore(), todos, Clock.systemUTC(), 20, OnFailed.COUNT, o -> {
            claims.advance(o.id(), o.verdict().name());                        // 规则 8：回调只写本库
            claims.enqueueConclusion(o.id(), o.verdict() == Verdict.PASSED);   // 规则 6：超时对外按拒绝
            if (o.verdict() == Verdict.EXPIRED) claims.enqueueAlert(o.id());   // 规则 8：告警也交给作业
        });
    }
    void submit(String claimId, List<String> approvers) { sign.open(claimId, approvers, Rule.atLeast(2), Duration.ofDays(3)); }
    Verdict approve(String claimId, String user, boolean agree) {
        return sign.vote(claimId, user, agree ? Opinion.AGREE : Opinion.REJECT);
    }
    void onTimer() { sign.expireDue(); }
}
```

### 边界情况

- 空输入或 null：空名单开单时抛错；结果为 null 或「未回」报错；名单里有 null 报错。
- 重复、重入：同一单号开两次报错；同一份重复回返回当前结论。
- 并发：靠 `tx` 串行。换数据库后靠父单行锁，冲突或死锁要整笔重做。
- 失败、超时：回调抛错整笔回滚（规则 8）。对方出错见规则 2；选「接着等」时这次出错不落记录（超时后记「未回」），骨架不重问，对方不再回就等到超时，要重问另登记带退避的作业（[失败重试](../x7/README.md)）。扫描逐单接住异常、记日志，一单抛错不挡后面的单。
- 超时按拒绝：骨架记「超时」、对外发拒绝，之后到的结果只记录。只在各份是只读查询、对外动作都在收口之后做时这样定。有占用或扣款的份（如额度占用），超时时没回的份要查单或撤销；否决收口时，已经回了同意的占用份同样要撤。撤销动作和收口在同一个事务里登记成作业行、事务外执行（同超时告警，见[作业行那一页](../x15/S33-job-row-in-same-transaction.md)）；撤销接口照[补偿订阅](../x5/S08-compensation-by-subscription.md)规则 5 写（凭单号和份名就能撤、可重复、没做成也算成功、拒绝迟到的请求），那一页的 `cancel` 是当场撤它自己账本里的步骤，这里不直接用；骨架没有处理。
- 某个人能一票否决、其余够数即可：自己写一个 `Rule`，他驳回就答否决；他还没回之前不答通过。
- 数量上限：份数见规则 1。扫描一次取全部到期单，量大要分页。
- 长时间运行：单据和迟到结果的清理骨架没有处理。
- 加签、减签、转办：骨架没有处理。要做就在同一事务里改名单，并重新判一次。

### 和规格卡不一样的地方

- 规格卡要求份有名字、清单落库。框架认下标和个数，串行版每步重新取集合。**听规格卡**（规则 1、2、7）。
- 规格卡缺省只有成功的份计数，剩下的全成也不够时立即收口。框架数的是办完几份，没有「凑不够」的出口。**听规格卡**（规则 3）。
- 规格卡要求最后一份到达时就收口。框架默认情况下，并发到达的收口可能推迟到事后的作业里做。**听规格卡**（规则 4）：同一事务里锁父单当场判。
- 规格卡要求收口后到的结果落记录，合并照清单点名、缺的记「未回」。框架收口时删掉没办的待办，之后来办只会找不到任务；聚合里只有办完的那几份。**听规格卡**（规则 5、7）。
- 规格卡超时缺省按「未知」接查单（R10、硬规则 10）。业务明说「到时限按拒绝处理」时，相当于卡里草图的「超时按失败收场」：**这里照本页**，理由是各份只读、收口前没有对外动作；不满足这两条的仍**听规格卡**，记「未知」再查。
- 规格卡要求超时和收口走同一个出口、剩下怎么办要声明。框架的整体超时另画边界事件，提前收口固定删掉剩下的。**听规格卡**（规则 5、6）；本页声明的是「取消」。
