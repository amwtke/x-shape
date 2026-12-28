# 按「状态 + 结论」查转移表走流程（SimpleFlow）

[← 返回](README.md) · [规格卡](../../../shapes/examples/P02-statemachine.md) · 实例 [`Z03-10`](cases/Z03-10.md)，贴合

## 什么时候照它写

一个批次要走好几步，下一步去哪取决于这一步的结论，会分支、回头、停下等人。业务例子：批量代发（校验 → 扣款 → 出盘 → 回盘对账），扣款「部分成功」走人工复核。
别用：每次都按同一条直线走，用 [X05](../x5/README.md)；只有一两个提交点，用 [比较旧值再推进](../../spring/x8/P02-cas-advance.md)。

## 框架固定的流程

每个状态做完返回一个结论字符串。框架取这个状态名下的转移，按模式逐条比，第一条匹配的决定下一个状态；一条都不匹配就抛错：

<!-- src: spring-batch-core/src/main/java/org/springframework/batch/core/job/flow/support/SimpleFlow.java:206-232 -->
```java
String next = null;
String exitCode = status.getName();

for (StateTransition stateTransition : set) {
	if (stateTransition.matches(exitCode)
			|| (exitCode.equals("PENDING") && stateTransition.matches("STOPPED"))) {
		if (stateTransition.isEnd()) {
			// End of job
			return null;
		}
		next = stateTransition.getNext();
		break;
	}
}

if (next == null) {
	throw new FlowExecutionException(
			String.format("Next state not found in flow=%s for state=%s with exit status=%s", getName(),
					stateName, status.getName()));
}

if (!stateMap.containsKey(next)) {
	throw new FlowExecutionException(
			String.format("Next state not specified in flow=%s for next=%s", getName(), next));
}

return stateMap.get(next);
```

模式里 `*` 匹配任意串，`?` 匹配一个字符。比较先后不看书写顺序，由 `DefaultStateTransitionComparator.java:52-86` 定：没有 `*` 的先于有 `*` 的，裸 `*` 之类最后兜底。

装配时查：有没有转移、下一个状态在不在、有没有终点。起点就是第一条转移的状态。**不查从起点能否走到，也不查每个状态能否走到终点**，结论有没有人接要到运行时才知道：

<!-- src: spring-batch-core/src/main/java/org/springframework/batch/core/job/flow/support/SimpleFlow.java:284-320 -->
```java
	if (!stateTransition.isEnd()) {

		String next = stateTransition.getNext();

		if (!stateMap.containsKey(next)) {
			throw new IllegalArgumentException("Missing state for [" + stateTransition + "]");
		}

	}
	else {
		hasEndStep = true;
	}

	String name = state.getName();

	Set<StateTransition> set = transitionMap.get(name);
	if (set == null) {
		// If no comparator is provided, we will maintain the order of insertion
		if (stateTransitionComparator == null) {
			set = new LinkedHashSet<>();
		}
		else {
			set = new TreeSet<>(stateTransitionComparator).descendingSet();
		}

		transitionMap.put(name, set);
	}
	set.add(stateTransition);

}

if (!hasEndStep) {
	throw new IllegalArgumentException(
			"No end state was found.  You must specify at least one transition with no next state.");
}

startState = stateTransitions.get(0).getState();
```

`FlowBuilder` 会补缺省出口。`next(步骤)` 等于声明了 `COMPLETED` 去下一步、`*` 去失败。自己写 `on()` 时，补不补要看这个状态是怎么登记进去的：

<!-- src: spring-batch-core/src/main/java/org/springframework/batch/core/job/builder/FlowBuilder.java:336-346 -->
```java
for (String from : copy.keySet()) {
	currentState = copy.get(from);
	if (!currentState.isEndState()) {
		if (!hasFail(from)) {
			addTransition("*", failedState);
		}
		if (!hasCompleted(from)) {
			addTransition("*", completedState);
		}
	}
}
```

补缺省只针对被某条转移指向过的状态，和调 `from` 时正停在上面、即将离开的状态。两个后果（由代码推断）：接过上一步的状态只写 `on("PARTIAL")`，补上的是 `*` 去失败，连 `COMPLETED` 也落进失败；起步状态可能什么都没补，`COMPLETED` 没人接。所以写了 `on()` 的状态，把会出现的结论全写出来。

续跑时从起点重走：已完成的步骤不再执行，用它上次的结论走分支（`SimpleStepHandler.java:191-198`、`JobFlowExecutor.java:62-74`）；决策器每次都重新算。

## 实现者写什么

用 builder 写 `from(状态).on(模式).to(步骤或决策器)`，以及 `end`、`fail`、`stop`、`stopAndRestart`。结论有两个来源：

- 步骤的退出码。`StepExecutionListener.afterStep` 可以改它，自定义的码优先级高于 `FAILED`（`ExitStatus.java:129-164`）。步骤已经失败时返回 `PARTIAL`，走的就是部分成功分支。所以监听器只在步骤成功时返回业务结论，否则返回 `null`。
- `JobExecutionDecider.decide`，返回值就是结论。它要只根据落了库的数据判断，续跑时会再算一次。

同一个状态同一个模式只声明一次（写两次也只有一条起作用），装配时自己查重，重复就抛错。用过 `next()` 的状态，不要再对它写 `on("COMPLETED")` 或 `on("*")`。

## 写错了谁来拦

启动时：没有转移、指向不存在的状态、没有终点、终点状态带下一步，抛错。运行时：结论没有匹配的转移，抛 `FlowExecutionException`，作业失败。走不到的状态、漏接的结论、绕不出去的环，启动时没人拦。

## 照着写

### 规则

1. 每个非终态声明自己会给出哪些结论，装配时逐个查到有转移接得住；运行时给出没声明的结论就报错。检查：删掉一条边，启动失败。
2. 转移写成一张表，模式只用精确值和结尾 `*`；同一状态同一模式不许写两次；匹配先后由表定，不靠书写顺序。检查：重复写一条，启动失败。
3. 装配时查：起点有定义、非终态都有出口、终态没有出口、每个状态从起点走得到、也走得到终点。检查：加一个孤立状态，启动失败。
4. 没有匹配的转移就抛错，不许缺省走某条路；要兜底就在表里写 `*`，只写在去拒绝或人工的方向上。检查：扣款的出口里没有 `*`。
5. 动作按批次号做幂等：办完没来得及记位置时会重做一次。检查：同一批重跑，扣款不增加。
6. 位置落库，推进带旧值比较；办之前先认领，进程没了由人查清再放开。检查：并发推同一批，动作只跑一次。
7. 有回头路就设单次推进的步数上限。检查：动作一直给失败，最终停下报错而不是转圈。

### 骨架

示意，已编译（Java 21）。用临时程序跑过内存版：部分成功停下再通过、驳回冲正、过时的结论、50 路并发、动作抛错和 `Error` 后放开认领、没声明的结论、缺节点时启动失败；核对时又跑过重复转移、有状态从起点走不到、结论没人接时启动失败。没跑：数据库版、真实银行接口。

<!-- skel -->
```java
import java.util.*;
import java.util.concurrent.*;
import java.util.function.*;
enum State { VALIDATE, DEBIT, REVIEW, REVERSE, EXPORT, RECONCILE, DIFF, DONE, REJECTED }
record Rule(State from, String pattern, State to) { }
/** 非终态：会给出哪些结论；action 为 null 表示停下等外部送结论。 */
record Node(Set<String> conclusions, Function<String, String> action) { }
record Position(State state, long version, boolean busy) { }
final class Flow {
    private final State start;
    private final Set<State> terminals;
    private final Map<State, Node> nodes;
    private final Map<State, List<Rule>> table = new EnumMap<>(State.class);
    private final ConcurrentMap<String, Position> positions = new ConcurrentHashMap<>(); // 实际要落库

    Flow(State start, Set<State> terminals, Map<State, Node> nodes, List<Rule> rules) {
        this.start = start;
        this.terminals = Set.copyOf(terminals);
        this.nodes = Map.copyOf(nodes);
        for (Rule r : rules) {
            String p = r.pattern();
            // 规则 2：只认精确值和结尾一个 *
            require(!p.isEmpty() && (p.indexOf('*') < 0 || p.indexOf('*') == p.length() - 1), "模式写法不对 " + r);
            List<Rule> list = table.computeIfAbsent(r.from(), k -> new ArrayList<>());
            require(list.stream().noneMatch(x -> x.pattern().equals(p)), "同一状态同一模式写了两次 " + r);
            list.add(r);
        }
        // 规则 2：精确的先比，其次前缀长的，"*" 最后；和书写顺序无关
        table.values().forEach(l -> l.sort(Comparator.comparingInt((Rule r) -> r.pattern().endsWith("*") ? 1 : 0)
                .thenComparingInt(r -> -r.pattern().length())));
        validate();
    }
    private void validate() {                                   // 规则 3：装配时查完
        require(nodes.containsKey(start), "起点没有定义");
        for (State s : State.values()) {
            require(nodes.containsKey(s) != terminals.contains(s), s + " 要么有节点，要么是终态");
            require(table.containsKey(s) == nodes.containsKey(s), s + " 非终态要有出口，终态不许有");
        }
        nodes.forEach((s, n) -> n.conclusions().forEach(c -> next(s, c)));   // 规则 1：结论都接得住
        Set<State> reached = new HashSet<>(Set.of(start)), ends = new HashSet<>(terminals);
        for (int i = 0; i < State.values().length; i++) {
            table.forEach((from, list) -> list.forEach(r -> {
                if (reached.contains(from)) reached.add(r.to());
                if (ends.contains(r.to())) ends.add(from);
            }));
        }
        require(reached.size() == State.values().length, "有状态从起点走不到，走到的只有 " + reached);
        require(ends.size() == State.values().length, "有状态走不到终态，走得到的只有 " + ends);
    }
    private State next(State from, String conclusion) {
        for (Rule r : table.getOrDefault(from, List.of())) {
            String p = r.pattern();
            if (p.endsWith("*") ? conclusion.startsWith(p.substring(0, p.length() - 1)) : p.equals(conclusion))
                return r.to();
        }
        throw new IllegalStateException("没有匹配的转移 " + from + " / " + conclusion);   // 规则 4
    }
    private static void require(boolean ok, String message) { if (!ok) throw new IllegalStateException(message); }
    Position position(String batch) {
        return positions.computeIfAbsent(batch, b -> new Position(start, 0, false));
    }

    /** 从记下的位置往下走，走到终态或等待状态为止。重跑走完的步骤不会再做。 */
    State run(String batch) {
        for (int step = 0; step < 100; step++) {               // 规则 7：回头路要有上限
            Position p = position(batch);
            Node node = nodes.get(p.state());
            if (node == null || node.action() == null || p.busy()) return p.state();
            Position mine = new Position(p.state(), p.version() + 1, true);
            if (!positions.replace(batch, p, mine)) continue;   // 规则 6：先认领再办
            boolean moved = false;
            try {
                String conclusion = node.action().apply(batch); // 规则 5：可能重做，动作要幂等
                require(node.conclusions().contains(conclusion), p.state() + " 给了没声明的结论 " + conclusion);
                State to = next(p.state(), conclusion);
                moved = positions.replace(batch, mine, new Position(to, mine.version() + 1, false));
                require(moved, "位置被别人改过 " + batch);
            } finally {
                if (!moved) positions.replace(batch, mine, new Position(p.state(), mine.version() + 1, false));
            }
        }
        throw new IllegalStateException("步数超限，停下查 " + batch);
    }
    /** 人工复核、回盘文件到达时调。expected 是调用方看到的状态，过时的结论不收。 */
    State signal(String batch, State expected, String conclusion) {
        Position p = position(batch);
        Node node = nodes.get(p.state());
        require(p.state() == expected && node != null && node.action() == null, batch + " 现在是 " + p.state());
        require(node.conclusions().contains(conclusion), "不认识的结论 " + conclusion);
        State to = next(p.state(), conclusion);
        require(positions.replace(batch, p, new Position(to, p.version() + 1, false)), "刚被别人处理过");
        return run(batch);
    }
    /** 规则 6：进程中途没了，认领留着。查清旧进程已停再放开。 */
    void release(String batch, long version) {
        Position p = position(batch);
        require(p.busy() && p.version() == version
                && positions.replace(batch, p, new Position(p.state(), version + 1, false)), "记录变了");
    }
}
/** 业务动作。每个都按批次号做幂等：做过的直接给出上次的结论。 */
interface Payroll {
    String validate(String batch); String debit(String batch); String reverse(String batch); String export(String batch);
}
final class PayrollFlow {
    static Flow assemble(Payroll biz) {
        return new Flow(State.VALIDATE, Set.of(State.DONE, State.REJECTED), Map.of(
                State.VALIDATE, new Node(Set.of("OK", "BAD_FILE", "OVER_LIMIT"), biz::validate),
                State.DEBIT, new Node(Set.of("OK", "PARTIAL", "FAILED"), biz::debit),
                State.REVIEW, new Node(Set.of("APPROVED", "REFUSED"), null),
                State.REVERSE, new Node(Set.of("OK", "FAILED"), biz::reverse),
                State.EXPORT, new Node(Set.of("OK"), biz::export),
                State.RECONCILE, new Node(Set.of("MATCHED", "MISMATCH_AMOUNT", "MISMATCH_COUNT"), null),
                State.DIFF, new Node(Set.of("SETTLED"), null)),
            List.of(
                new Rule(State.VALIDATE, "OK", State.DEBIT),
                new Rule(State.VALIDATE, "*", State.REJECTED),
                new Rule(State.DEBIT, "OK", State.EXPORT),
                new Rule(State.DEBIT, "PARTIAL", State.REVIEW),
                new Rule(State.DEBIT, "FAILED", State.REJECTED),
                new Rule(State.REVIEW, "APPROVED", State.EXPORT),
                new Rule(State.REVIEW, "REFUSED", State.REVERSE),
                new Rule(State.REVERSE, "OK", State.REJECTED),
                new Rule(State.REVERSE, "FAILED", State.REVIEW),
                new Rule(State.EXPORT, "OK", State.RECONCILE),
                new Rule(State.RECONCILE, "MATCHED", State.DONE),
                new Rule(State.RECONCILE, "MISMATCH*", State.DIFF),
                new Rule(State.DIFF, "SETTLED", State.DONE)));
    }
}
/** 调用方：定时任务推流程，复核页面和回盘监听送结论。 */
final class PayrollService {
    private final Flow flow;
    PayrollService(Flow flow) { this.flow = flow; }
    State onSchedule(String batch) { return flow.run(batch); }
    State onReview(String batch, boolean pass) { return flow.signal(batch, State.REVIEW, pass ? "APPROVED" : "REFUSED"); }
    State onReturnFile(String batch, String result) { return flow.signal(batch, State.RECONCILE, result); }
}
```

### 边界情况

- 空输入或 null：批次号、动作返回 null 会抛异常（null 结论过不了声明检查）；认领随之放开。
- 重复、重入：走到终态或等待状态直接返回；迟到的复核因为状态对不上被拒。
- 并发：认领靠 `replace`；数据库版是 `update ... where batch=? and version=?`，看影响行数。
- 失败、结果不明：动作抛异常时位置不动、认领放开、异常抛给调用方，下次重做同一步。扣款结果不明时，动作里要先按请求号向银行查清，查不清就抛异常，不要给 `FAILED`。
- 上限：单次最多走 100 步。没有累计上限，反复冲正失败会反复回到复核，由人决定。
- 长时间运行：等复核、等回盘没有超时，要催办见 [X16](../x16/README.md)。认领没有租约，靠 `release`。
- 持久化：骨架的位置在内存里，上线必须落库。

### 和规格卡不一样的地方

- 规格卡的状态机按外部事件驱动、自己不保存状态。这里大部分状态做完自动往下走、位置要保存，只有等待状态靠外部送结论。**照本页**。
- 规格卡用事件加条件选边；这里用结论字符串的模式匹配选边。结论来自动作本身时照本页；事件由用户发起、同一事件要按数据分流时，听规格卡。
- 框架启动时不查可达性和结论覆盖。业务代码听规格卡：启动时查全（规则 1、3）。
