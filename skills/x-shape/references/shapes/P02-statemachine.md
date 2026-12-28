<!-- 由 tools/build_skill.py 从 shapes/examples/P02-statemachine.md 生成，不要手改。原文：https://github.com/amwtke/x-shape/blob/master/shapes/examples/P02-statemachine.md -->

# statemachine 审批流状态机：源码走读

> 仓库：https://github.com/amwtke/statemachine｜实例：仓库自带的企业采购审批流程（`statemachine-sample-procurement`）
> 下面的代码块逐字摘自所标位置，只统一去掉了缩进；块与块之间跳过的行没有贴出来。

## 这个构形是什么

把 BA 画的审批流程图一对一还原成声明式的状态（阶段）与转移，引擎负责检查定义、执行转移和自动推进。

<!-- gen:what:begin -->
- **生活里**：快递：已揽收→运输中→派送中→已签收，不能从「已揽收」直接跳到「已签收」。
- **业务里**：审批流、订单状态、工单流转、合同生命周期。
- **属于**：[X08 状态机](X08-state-machine.md)，对象在有限个状态之间按规定的路线流转。同一个构形下的其它变体：[S42 一次性凭据](S42-one-time-credential.md)、[S54 幂等受理](S54-idempotent-receipt.md)。
- **下面三节怎么读**：第 1 节看框架固定了什么流程；第 2 节看一个真实的实现者只写了哪些代码；第 3 节看写错的时候由谁拦下，这决定了哪些规则可以交给机器检查。
<!-- gen:what:end -->

什么时候用，业务文档里出现下面的信号：

- 有一张流程图，节点是「某某审批」「某某处理中」，边是「通过」「驳回」「提交」这类事件。
- 同一个节点在不同条件下去不同的地方（按金额分流、并行会签全部通过后再往下走）。
- 对象在节点上停留很久，等人触发下一个事件，期间不能走到图上没有的地方。

框架这边（固定的流程）：

- 一张不可变的转移表：（阶段，事件）对应唯一的目标阶段；
- 构建时的整体校验（初始阶段、终态、唯一性、可达性）；
- `fire`：按 guard、action、listener 的顺序执行一次转移；
- 阶段上的活动（activity）自动发下一个事件，引擎循环推进，设有步数上限。

业务这边（要填的扩展点）：

- 两个枚举：阶段 `PhaseEnum` 和事件 `EventEnum`；
- 每一条转移：从哪个阶段、收到哪个事件、去哪个阶段，可带 guard 和 action；
- 阶段活动：读业务数据，决定发哪个事件或者等人。

## 1. 框架这边：固定的流程
<!-- src: statemachine/statemachine-core/src/main/java/io/github/amwtke/statemachine/DefaultStateMachine.java:167-183 -->
```java
public P fire(P from, E event, C context) {
    Transition<P, E, C> t = requireTransition(from, event);
    TransitionContext<P, E, C> ctx = new TransitionContext<>(code, from, event, t.to(), context);
    if (!t.guard().test(ctx)) {
        for (StateMachineListener<P, E, C> listener : listeners) {
            listener.onGuardRejected(ctx);
        }
        throw new TransitionRejectedException(code, from.code(), event.code(), t.to().code());
    }
    for (Action<P, E, C> action : t.actions()) {
        action.execute(ctx);
    }
    for (StateMachineListener<P, E, C> listener : listeners) {
        listener.onTransition(ctx);
    }
    return t.to();
}
```
<!-- src: statemachine/statemachine-core/src/main/java/io/github/amwtke/statemachine/DefaultStateMachine.java:192-201 -->
```java
ActivityResult<E> result = activity.execute(new ActivityContext<>(code, phase, context));
if (result == null) {
    throw new StateMachineException("状态机[" + code + "] 阶段[" + phase.code()
            + "] 的活动返回了 null，应返回 ActivityResult.fire(..) 或 ActivityResult.waitForEvent()");
}
if (!result.hasEvent()) {
    return Optional.empty();
}
P to = fire(phase, result.event(), context);
return Optional.of(new Step<>(phase, result.event(), to));
```
<!-- src: statemachine/statemachine-core/src/main/java/io/github/amwtke/statemachine/DefaultStateMachine.java:218-229 -->
```java
private RunResult<P, E> runFrom(P start, C context, List<Step<P, E>> steps) {
    P current = start;
    for (int i = 0; i < maxAutoSteps; i++) {
        Optional<Step<P, E>> step = step(current, context);
        if (!step.isPresent()) {
            return new RunResult<>(current, isTerminal(current), steps);
        }
        steps.add(step.get());
        current = step.get().to();
    }
    throw new MaxStepsExceededException(code, maxAutoSteps, current.code());
}
```
读法：

- `fire` 先用 `requireTransition` 按（阶段，事件）取转移；取不到就抛 `NoTransitionException`（`statemachine/.../DefaultStateMachine.java:237`）。
- guard 为假：通知各 listener 的 `onGuardRejected`，再抛 `TransitionRejectedException`，状态不变；guard 为真才依次执行 `t.actions()`，最后通知 `onTransition`，返回目标阶段 `t.to()`。
- 摘录里的 `fire` 入参是 `from`，返回值是新阶段，没有保存当前阶段的代码。
- 阶段活动在 `step` 里执行：活动返回「发事件」就用 `fire` 走一步，返回「等事件」（`hasEvent()` 为假）就停下；活动返回 `null` 会抛 `StateMachineException`。
- `runFrom` 反复调用 `step` 直到停下，停下时 `RunResult` 带上是否终态 `isTerminal(current)`；循环次数上限 `maxAutoSteps`，超出抛 `MaxStepsExceededException`。

## 2. 业务这边：仓库里的例子写了什么

采购审批流程图：申请人提交，部门负责人审批，按金额分流；5 万及以上走并行会签、分管副总，50 万及以上加总经理，200 万及以上加董事会，最后执行归档；任一审批节点驳回都退回申请人。

<!-- src: statemachine/statemachine-sample-procurement/src/main/java/io/github/amwtke/statemachine/sample/procurement/PurchasePhase.java:8-16 -->
```java
DRAFT("申请人填写申请"),
DEPT_REVIEW("部门负责人审批"),
AMOUNT_ROUTING("按金额分流"),
COUNTERSIGN("并行会签"),
VP_REVIEW("分管副总审批"),
GM_REVIEW("总经理审批"),
BOARD_REVIEW("董事会审议"),
EXECUTION("采购执行"),
COMPLETED("已归档");
```
<!-- src: statemachine/statemachine-sample-procurement/src/main/java/io/github/amwtke/statemachine/sample/procurement/ProcurementStateMachine.java:78-96 -->
```java
StateMachineBuilder<PurchasePhase, PurchaseEvent, FlowContext> builder =
        StateMachineBuilder.<PurchasePhase, PurchaseEvent, FlowContext>create(CODE)
                .name("企业采购审批流程")
                .initState(DRAFT)
                .terminalState(COMPLETED)

                // 申请人提交采购申请 → 部门负责人审批（预算与必要性）
                .transition(DRAFT, SUBMIT, DEPT_REVIEW,
                        ctx -> orders.get(ctx.context().bizId()).isSubmittable())
                .transition(DEPT_REVIEW, DEPT_APPROVE, AMOUNT_ROUTING)

                // 按金额分流：5 万以下直接执行，5 万及以上进入完整审批链
                .activity(AMOUNT_ROUTING, ctx -> ActivityResult.fire(
                        below(orders, ctx.context().bizId(), COUNTERSIGN_THRESHOLD)
                                ? ROUTE_DIRECT : ROUTE_FULL))
                .transition(AMOUNT_ROUTING, ROUTE_DIRECT, EXECUTION,
                        amountBelow(orders, COUNTERSIGN_THRESHOLD))
                .transition(AMOUNT_ROUTING, ROUTE_FULL, COUNTERSIGN,
                        amountBelow(orders, COUNTERSIGN_THRESHOLD).negate(), clearSignOffs)
```
<!-- src: statemachine/statemachine-sample-procurement/src/main/java/io/github/amwtke/statemachine/sample/procurement/ProcurementStateMachine.java:105-108 -->
```java
// 总经理审批：仅 50 万及以上，否则自动跳过
.activity(GM_REVIEW, skipWhenBelow(orders, GM_THRESHOLD, GM_SKIP))
.transition(GM_REVIEW, GM_SKIP, BOARD_REVIEW, amountBelow(orders, GM_THRESHOLD))
.transition(GM_REVIEW, GM_APPROVE, BOARD_REVIEW)
```
<!-- src: statemachine/statemachine-sample-procurement/src/main/java/io/github/amwtke/statemachine/sample/procurement/ProcurementStateMachine.java:118-120 -->
```java
// 任一节点驳回（必须写明理由），退回申请人修改后重新提交；已有的会签签字作废
.transitionFrom(anyOf(DEPT_REVIEW, COUNTERSIGN, VP_REVIEW, GM_REVIEW, BOARD_REVIEW),
        REJECT, DRAFT, ctx -> hasText(ctx.context().comment()), clearSignOffs);
```
读法：

- 阶段扩展点：`PurchasePhase` 的九个枚举值对应流程图上的九个节点，括号里是节点的中文名。事件在 `PurchaseEvent` 里同样是枚举，对应图上的边。
- 起止扩展点：`initState(DRAFT)` 和 `terminalState(COMPLETED)` 声明起点和终点。
- 一条边一行：`.transition(DEPT_REVIEW, DEPT_APPROVE, AMOUNT_ROUTING)` 读作「部门审批阶段收到部门通过事件，去分流阶段」；第四个参数是 guard，第五个是 action（`ROUTE_FULL` 那一行的 `clearSignOffs`）。
- 条件分支落在活动上：`AMOUNT_ROUTING` 的活动按金额发 `ROUTE_DIRECT` 或 `ROUTE_FULL`，两条出边各带互补的 guard；图上每个（阶段，事件）仍只有一个目标。
- 金额门槛的跳过也是活动加一个事件：`GM_REVIEW` 的活动没到门槛就发 `GM_SKIP`，到了就等人发 `GM_APPROVE`。
- 驳回用 `transitionFrom(anyOf(...), REJECT, DRAFT, ...)` 一行为五个来源阶段声明同一条边，guard 要求驳回时带理由文字。

## 3. 检查：写错了谁来拦

定义期的错误在 `build()` 里被收集，一次性抛出，不会等到有人走到那条边才暴露。

<!-- src: statemachine/statemachine-core/src/main/java/io/github/amwtke/statemachine/StateMachineBuilder.java:246-253 -->
```java
Transition<P, E, C> existing = outgoing.get(event);
if (existing != null) {
    problems.add(existing.to().equals(to)
            ? "跳转 " + existing + " 重复定义"
            : "阶段[" + from.code() + "] 的事件[" + event.code() + "] 目标不唯一："
                    + existing.to().code() + "、" + to.code());
    return this;
}
```
<!-- src: statemachine/statemachine-core/src/main/java/io/github/amwtke/statemachine/StateMachineBuilder.java:195-210 -->
```java
Set<P> terminals = new LinkedHashSet<>();
for (P phase : phases) {
    boolean hasOutgoing = index.containsKey(phase);
    if (declaredTerminals.contains(phase)) {
        if (hasOutgoing) {
            errors.add("终态[" + phase.code() + "] 不能有出边：" + index.get(phase).values());
        }
        terminals.add(phase);
    } else if (!hasOutgoing) {
        if (declaredTerminals.isEmpty()) {
            terminals.add(phase);
        } else {
            errors.add("阶段[" + phase.code() + "] 没有出边，也没有声明为终态");
        }
    }
}
```
<!-- src: statemachine/statemachine-core/src/main/java/io/github/amwtke/statemachine/StateMachineBuilder.java:220-234 -->
```java
if (checkReachability && initialPhase != null) {
    Set<P> unreachable = new LinkedHashSet<>(phases);
    unreachable.removeAll(reachableFromInitial());
    if (!unreachable.isEmpty()) {
        errors.add("以下阶段从初始阶段[" + initialPhase.code() + "] 无法到达：" + codesOf(unreachable));
    }
}

if (!errors.isEmpty()) {
    StringBuilder message = new StringBuilder("状态机[" + code + "] 定义有 " + errors.size() + " 个问题：");
    for (int i = 0; i < errors.size(); i++) {
        message.append("\n  ").append(i + 1).append(". ").append(errors.get(i));
    }
    throw new StateMachineDefinitionException(message.toString());
}
```
读法：

- 同一（阶段，事件）声明第二次：`addTransition` 把问题记进 `problems`，目标相同报「重复定义」，目标不同报「目标不唯一」，此时不抛异常，继续收集。
- 终态有出边、非终态既没出边又没声明为终态，在 `build()` 里报错；声明了终态之后，没有出边的阶段必须是终态。
- 从初始阶段不可达的阶段报错，开关是 `checkReachability`。
- 所有问题汇总成一条 `StateMachineDefinitionException`，消息里列出全部序号。
- 运行期的补充：转移表里没有的（阶段，事件）在 `fire` 里抛 `NoTransitionException`，guard 为假抛 `TransitionRejectedException`（见第 1 节）。
- 摘录里没有出现的检查：同一阶段的几条出边，guard 是否互补（如 `ROUTE_DIRECT`、`ROUTE_FULL` 那一对）；guard 里的金额条件对不对。这两条在 `build()` 的摘录里看不到，是否只靠仓库里的测试（`ProcurementStateMachineTest.java`）覆盖，我没有逐项核实。

## 4. 元素对照

| 构形的元素 | 仓库里的位置 |
|---|---|
| 固定流程：转移表查找 | `statemachine/.../DefaultStateMachine.java:231-240` 的 `requireTransition` |
| 固定流程：guard、action、listener 顺序 | `statemachine/.../DefaultStateMachine.java:170-181` 的 `fire` |
| 固定流程：活动自动推进与步数上限 | `statemachine/.../DefaultStateMachine.java:218-229` 的 `runFrom`、`maxAutoSteps` |
| 固定流程：建图期校验 | `statemachine/.../StateMachineBuilder.java:186-238` 的 `build` |
| 扩展点：阶段枚举 | `statemachine/.../procurement/PurchasePhase.java:6` 的 `PurchasePhase implements PhaseEnum` |
| 扩展点：事件枚举 | `statemachine/.../procurement/PurchaseEvent.java:9` 的 `PurchaseEvent implements EventEnum` |
| 扩展点：起止声明 | `statemachine/.../procurement/ProcurementStateMachine.java:81-82` 的 `initState`、`terminalState` |
| 扩展点：转移（带 guard、action） | `statemachine/.../procurement/ProcurementStateMachine.java:93-96` 的 `.transition(AMOUNT_ROUTING, ...)` |
| 扩展点：阶段活动 | `statemachine/.../procurement/ProcurementStateMachine.java:90-92` 的 `.activity(AMOUNT_ROUTING, ...)` |
| 规则：（阶段，事件）目标唯一 | `statemachine/.../StateMachineBuilder.java:247-251` 的 `目标不唯一` |
| 规则：终态无出边、阶段可达 | `statemachine/.../StateMachineBuilder.java:199-200` 的 `终态[`；`:220-225` 的 `checkReachability` |
| 规则：guard 互补、业务条件正确 | 摘录里没有机器检查 |

## 5. 与内核构形的关系

- 内核里没有对应的状态机引擎，只有「一个状态变量加一个转移函数」的写法，普查见 [existing-shapes-in-kernel.md 第 2 章](https://github.com/amwtke/x-shape/blob/master/shapes/existing-shapes-in-kernel.md)。
- 最接近的是 SCSI、NVMe、mac80211 一类：转移集中在一个函数里，函数内按旧状态、新状态做白名单；转移关系写在代码里，不是一张可枚举的表。
- 差别在校验时机：该文档 2.4 节记录，内核多数状态机没有静态转移表，非法转移在运行期才暴露；这里在 `build()` 时检查唯一性、终态和可达性。
- 该文档 2.3 节另记录了内核有、这里没有的做法：延时转移、核心规划多步路径、状态上升可失败而下降不得失败。
- 相关规格卡：[S08 可逆步骤梯](S08-reversible-step-ladder.md)（回滚方向的规则）；两段式对象生命周期见 [S15](S15-two-phase-lifecycle.md)。
