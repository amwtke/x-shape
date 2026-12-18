// -*- mode: Bluespec; -*-
// 构形 X08「状态机」的形式化描述。只有一个变体 P02 状态机（没有规格卡，依据是
// shapes/examples/P02-statemachine.md 和 shapes/X08-state-machine.md 里的「写错了谁来拦」表）。
//
// P02 自己的规格卡没有提「状态存哪」「并发」「进程没了怎么办」——statemachine 这个
// 框架本身是进程内、单线程跑的审批流引擎，这些问题不在它的职责范围。但业务系统里，
// 状态要落进数据库，而且随时可能有两个请求同时来改同一个对象（比如支付成功回调
// 撞上超时关单）。这份描述把这些「落地时要定的事」当成 const 显式摆出来，让检查器
// 告诉我们每种选择会出什么事——这正是一次支付系统试做踩过的坑。
//
// 怎么跑见同目录 README.md。

module PaymentStateMachine {

  // ───────────── 业务填的：转移表（扩展点） ─────────────

  // 一条边：从哪个状态，收到哪个事件，去哪个状态；guardMayFail 表示这条边上挂了一个
  // 业务条件（比如「金额已核实」），调用时可能通过也可能不通过。
  type Edge = { src: str, event: str, dst: str, guardMayFail: bool }

  const EDGES: List[Edge]
  const TERMINALS: Set[str]
  const INIT_PHASE: str

  // 两个会撞车的请求各自触发的事件，比如「支付成功回调」和「超时关单」同时到达。
  // 框架不关心事件从哪儿来，只按（当前状态，事件）查表。
  const EVENT_A: str
  const EVENT_B: str

  // ───────────── 落地时要定的事 ─────────────

  // 并发控制：两个请求同时要改同一个对象的状态，谁赢。
  //   "none" 先读出当前状态算出目标状态，然后直接写回去，不管写之前状态有没有被别人改过
  //   "cas"  写回去之前再查一遍：当前状态是不是还等于我读到的那个，不是就拒绝（带着旧状态做条件更新）
  const CONCURRENCY: str

  // 迁移成功后的动作（记账、发通知）和改状态谁先谁后：
  //   "before"  先做动作、后改状态（动作做了但进程没了，状态可能没改）
  //   "after"   先改状态、后做动作（状态改了但进程没了，动作可能没做）
  //   "same-tx" 动作和改状态放进同一个事务，要么都做、要么都不做
  const ACTION_ORDER: str

  // 迁移被拒绝（表里没有这条边、业务条件不满足、或者并发竞争输了）时，
  // 要不要把调用方正在进行的整个事务标记成「只能回滚」。
  // 这是一次支付系统试做里出过的真实 bug：拒绝一次状态迁移，不该连累调用方已经做的其他事。
  const REJECT_ABORTS_CALLER: bool

  // 框架是不是真的去查转移表再提交：为 false 表示框架少做了这一步，直接按调用方
  // 自己认定的目标状态写库，不管当前状态允不允许这个事件。用来看「框架少做一步」会怎样。
  const FRAMEWORK_CHECKS_TABLE: bool
  const BLIND_TARGET_A: str
  const BLIND_TARGET_B: str

  // 进程中途没了，最多模拟几次（0 表示不考虑）
  const CRASHES: int

  // ───────────── 对扩展点的假设 ─────────────
  // 框架假设：转移表在跑起来之前已经建好、不会再变；业务条件（guard）只看当时的数据，
  // 调用一次就有一个确定的通过或不通过，不要求可重入——这份描述里用一次性的非确定选择
  // 代表它，不展开成具体的金额、天数判断（那是「只能靠评审」的部分，见 X08 页面）。

  // ───────────── 框架：固定的流程 ─────────────

  // 观察用的一条调用记录：谁、做了什么、从哪个状态、因为什么事件、去了哪个状态
  type Call = { id: str, kind: str, src: str, event: str, dst: str }

  type State = {
    stored: str,              // 落在「数据库」里的当前状态，两个请求都读它
    actionDone: Set[str],     // 已经做过「成功后动作」的调用 id
    phaseCommitted: Set[str], // 已经把新状态写回去的调用 id
    abortOnly: Set[str],      // 被迁移拒绝连累、错误标成「只能回滚」的调用方 id
    subA: str, readA: str,    // A 请求的子阶段，以及它读到的状态快照
    subB: str, readB: str,
    crashesLeft: int,
    calls: List[Call],
    lastOk: bool,             // 临时标记：上一次 commitAttempt 算出来是不是成功了
  }

  var s: State

  pure def edgesFor(phase: str, event: str): List[Edge] =
    EDGES.select(e => e.src == phase and e.event == event)

  pure def isTerminalSub(x: str): bool = x == "finished" or x == "rejected" or x == "crashed"

  // 一次请求「提交」时框架做的事：查表（或者不查，按落地方式）、判条件、判并发，
  // 决定这次迁移算成功还是被拒绝。
  pure def commitAttempt(st: State, id: str, event: str, readPhase: str, guardPass: bool, blindTarget: str): State = {
    pure val edges = edgesFor(readPhase, event)
    pure val hasEdge = edges.length() > 0
    pure val edgeTo = if (hasEdge) edges.head().dst else ""
    pure val guardMayFail = if (hasEdge) edges.head().guardMayFail else false
    if (not(FRAMEWORK_CHECKS_TABLE))
      // 框架少做一步：不查表、不判条件，直接按调用方自己说的目标写库
      { ...st, stored: blindTarget, phaseCommitted: st.phaseCommitted.union(Set(id)),
        actionDone: if (ACTION_ORDER == "same-tx") st.actionDone.union(Set(id)) else st.actionDone,
        lastOk: true,
        calls: st.calls.append({ id: id, kind: "commit", src: readPhase, event: event, dst: blindTarget }) }
    else if (not(hasEdge))
      // 图上没有这条边：拒绝（对应 NoTransitionException）
      { ...st, lastOk: false,
        abortOnly: if (REJECT_ABORTS_CALLER) st.abortOnly.union(Set(id)) else st.abortOnly,
        calls: st.calls.append({ id: id, kind: "reject-no-edge", src: readPhase, event: event, dst: "" }) }
    else if (guardMayFail and not(guardPass))
      // 业务条件不满足：拒绝（对应 TransitionRejectedException）
      { ...st, lastOk: false,
        abortOnly: if (REJECT_ABORTS_CALLER) st.abortOnly.union(Set(id)) else st.abortOnly,
        calls: st.calls.append({ id: id, kind: "reject-guard", src: readPhase, event: event, dst: "" }) }
    else if (CONCURRENCY == "cas" and st.stored != readPhase)
      // 带着旧状态做条件更新：当前状态已经和我读到的不一样了，竞争输了，拒绝
      { ...st, lastOk: false,
        abortOnly: if (REJECT_ABORTS_CALLER) st.abortOnly.union(Set(id)) else st.abortOnly,
        calls: st.calls.append({ id: id, kind: "reject-race", src: readPhase, event: event, dst: "" }) }
    else
      // 成功：写回新状态（CONCURRENCY=="none" 时无论当前状态是什么都直接覆盖）
      { ...st, stored: edgeTo, phaseCommitted: st.phaseCommitted.union(Set(id)),
        actionDone: if (ACTION_ORDER == "same-tx") st.actionDone.union(Set(id)) else st.actionDone,
        lastOk: true,
        calls: st.calls.append({ id: id, kind: "commit", src: readPhase, event: event, dst: edgeTo }) }
  }

  action init = s' = {
    stored: INIT_PHASE, actionDone: Set(), phaseCommitted: Set(), abortOnly: Set(),
    subA: "idle", readA: "", subB: "idle", readB: "",
    crashesLeft: CRASHES, calls: [], lastOk: false,
  }

  // ───────────── 请求 A ─────────────
  action readA = all { s.subA == "idle", s' = { ...s, subA: "read", readA: s.stored } }
  action actBeforeA = all { ACTION_ORDER == "before", s.subA == "read",
    s' = { ...s, subA: "acted", actionDone: s.actionDone.union(Set("A")) } }
  action commitA = {
    nondet guardPass = Set(true, false).oneOf()
    val st2 = commitAttempt(s, "A", EVENT_A, s.readA, guardPass, BLIND_TARGET_A)
    all {
      (ACTION_ORDER == "before" and s.subA == "acted") or (ACTION_ORDER != "before" and s.subA == "read"),
      s' = { ...st2, subA: if (st2.lastOk)
               (if (ACTION_ORDER == "before" or ACTION_ORDER == "same-tx") "finished" else "committed")
             else "rejected" },
    }
  }
  action actAfterA = all { ACTION_ORDER == "after", s.subA == "committed",
    s' = { ...s, subA: "finished", actionDone: s.actionDone.union(Set("A")) } }
  action crashA = all { s.crashesLeft > 0, not(isTerminalSub(s.subA)),
    s' = { ...s, subA: "crashed", crashesLeft: s.crashesLeft - 1 } }

  // ───────────── 请求 B（和 A 一样的流程，撞的是同一个 stored） ─────────────
  action readB = all { s.subB == "idle", s' = { ...s, subB: "read", readB: s.stored } }
  action actBeforeB = all { ACTION_ORDER == "before", s.subB == "read",
    s' = { ...s, subB: "acted", actionDone: s.actionDone.union(Set("B")) } }
  action commitB = {
    nondet guardPass = Set(true, false).oneOf()
    val st2 = commitAttempt(s, "B", EVENT_B, s.readB, guardPass, BLIND_TARGET_B)
    all {
      (ACTION_ORDER == "before" and s.subB == "acted") or (ACTION_ORDER != "before" and s.subB == "read"),
      s' = { ...st2, subB: if (st2.lastOk)
               (if (ACTION_ORDER == "before" or ACTION_ORDER == "same-tx") "finished" else "committed")
             else "rejected" },
    }
  }
  action actAfterB = all { ACTION_ORDER == "after", s.subB == "committed",
    s' = { ...s, subB: "finished", actionDone: s.actionDone.union(Set("B")) } }
  action crashB = all { s.crashesLeft > 0, not(isTerminalSub(s.subB)),
    s' = { ...s, subB: "crashed", crashesLeft: s.crashesLeft - 1 } }

  action step = any {
    readA, actBeforeA, commitA, actAfterA, crashA,
    readB, actBeforeB, commitB, actAfterB, crashB,
    all { isTerminalSub(s.subA), isTerminalSub(s.subB), s' = s },
  }

  // ───────────── 规则一：表本身要满足的（启动时就能查，不看运行状态） ─────────────

  pure val allPhases: Set[str] = EDGES.foldl(Set(INIT_PHASE), (acc, e) => acc.union(Set(e.src, e.dst)))
  pure def closureStep(reached: Set[str]): Set[str] =
    EDGES.foldl(reached, (acc, e) => if (acc.contains(e.src)) acc.union(Set(e.dst)) else acc)
  pure val reachableFromInit: Set[str] = range(0, allPhases.size()).foldl(Set(INIT_PHASE), (acc, _i) => closureStep(acc))

  /// 同一个（状态，事件）不能有两条迁移。
  pure val uniqueTransition = EDGES.indices().forall(i => EDGES.indices().forall(j =>
    i != j implies not(EDGES[i].src == EDGES[j].src and EDGES[i].event == EDGES[j].event)))
  /// 终态没有出边。
  pure val terminalsHaveNoOutgoing = TERMINALS.forall(t => not(EDGES.indices().exists(i => EDGES[i].src == t)))
  /// 每个状态从初始状态可达。
  pure val allReachable = allPhases.forall(p => reachableFromInit.contains(p))
  pure val wellFormed = and { uniqueTransition, terminalsHaveNoOutgoing, allReachable }

  // ───────────── 规则二：运行起来之后要满足的 ─────────────

  /// 两个请求同时对同一个对象发起迁移，最多一个成功写回状态（不能都把状态改过去，
  /// 那样后写的会把先写的悄悄覆盖，谁都不知道）。这条规则不看落地方式选了什么，
  /// 就是要看「先读后写不加保护」和「框架跳过查表」这两种落地会不会让它被推翻。
  val atMostOneWins = not(s.phaseCommitted.contains("A") and s.phaseCommitted.contains("B"))

  /// 一次请求走到头（成功、被拒绝、或者进程没了）时，「做没做成功后动作」和
  /// 「状态改没改」必须一致：要么两件事都做了，要么都没做，不能一个做了一个没做。
  val actionAndStateInSync =
    (isTerminalSub(s.subA) implies (s.actionDone.contains("A") == s.phaseCommitted.contains("A")))
    and (isTerminalSub(s.subB) implies (s.actionDone.contains("B") == s.phaseCommitted.contains("B")))

  /// 迁移被拒绝，不会把调用方整个事务标记成「只能回滚」。
  val rejectionDoesNotAbortCaller = s.abortOnly == Set()

  /// 每一次真正写回去的状态，都对应转移表里声明过的一条边（框架确实查过表）。
  val onlyDeclaredEdgesTaken = s.calls.indices().forall(k =>
    s.calls[k].kind == "commit" implies EDGES.indices().exists(j =>
      EDGES[j].src == s.calls[k].src and EDGES[j].event == s.calls[k].event and EDGES[j].dst == s.calls[k].dst))

  val allRules = and { atMostOneWins, actionAndStateInSync, rejectionDoesNotAbortCaller, onlyDeclaredEdgesTaken }
}

// ───────────── 一张具体的转移表：支付单的状态 ─────────────
// PENDING（待支付）→ PAID（已支付，PAY_OK，带业务条件）
// PENDING（待支付）→ CLOSED（已关单，CLOSE_TIMEOUT，终态）
// PAID（已支付）    → REFUNDED（已退款，终态）

module EdgeTables {
  pure val goodEdges = [
    { src: "PENDING", event: "PAY_OK", dst: "PAID", guardMayFail: true },
    { src: "PENDING", event: "CLOSE_TIMEOUT", dst: "CLOSED", guardMayFail: false },
    { src: "PAID", event: "REFUND", dst: "REFUNDED", guardMayFail: false },
  ]
  // 坏表一：同一个（状态，事件）声明了两次，目标还不一样
  pure val dupEdges = goodEdges.append({ src: "PENDING", event: "PAY_OK", dst: "CLOSED", guardMayFail: false })
  // 坏表二：终态 CLOSED 上还挂着一条出边
  pure val terminalOutgoingEdges = goodEdges.append({ src: "CLOSED", event: "REOPEN", dst: "PENDING", guardMayFail: false })
  // 坏表三：加了一个状态 ARCHIVED，但没有任何一条边能走到它
  pure val unreachableEdges = goodEdges.append({ src: "ARCHIVED", event: "RESTORE", dst: "PENDING", guardMayFail: false })
}

// ───────────── 表本身的检查：好表一个，坏表三个 ─────────────

module T_good {
  import EdgeTables.*
  import PaymentStateMachine(EDGES = goodEdges, TERMINALS = Set("CLOSED", "REFUNDED"), INIT_PHASE = "PENDING",
    EVENT_A = "PAY_OK", EVENT_B = "CLOSE_TIMEOUT",
    CONCURRENCY = "cas", ACTION_ORDER = "same-tx", REJECT_ABORTS_CALLER = false,
    FRAMEWORK_CHECKS_TABLE = true, BLIND_TARGET_A = "PAID", BLIND_TARGET_B = "CLOSED", CRASHES = 0).*
}
module T_dup {
  import EdgeTables.*
  import PaymentStateMachine(EDGES = dupEdges, TERMINALS = Set("CLOSED", "REFUNDED"), INIT_PHASE = "PENDING",
    EVENT_A = "PAY_OK", EVENT_B = "CLOSE_TIMEOUT",
    CONCURRENCY = "cas", ACTION_ORDER = "same-tx", REJECT_ABORTS_CALLER = false,
    FRAMEWORK_CHECKS_TABLE = true, BLIND_TARGET_A = "PAID", BLIND_TARGET_B = "CLOSED", CRASHES = 0).*
}
module T_terminal_outgoing {
  import EdgeTables.*
  import PaymentStateMachine(EDGES = terminalOutgoingEdges, TERMINALS = Set("CLOSED", "REFUNDED"), INIT_PHASE = "PENDING",
    EVENT_A = "PAY_OK", EVENT_B = "CLOSE_TIMEOUT",
    CONCURRENCY = "cas", ACTION_ORDER = "same-tx", REJECT_ABORTS_CALLER = false,
    FRAMEWORK_CHECKS_TABLE = true, BLIND_TARGET_A = "PAID", BLIND_TARGET_B = "CLOSED", CRASHES = 0).*
}
module T_unreachable {
  import EdgeTables.*
  import PaymentStateMachine(EDGES = unreachableEdges, TERMINALS = Set("CLOSED", "REFUNDED"), INIT_PHASE = "PENDING",
    EVENT_A = "PAY_OK", EVENT_B = "CLOSE_TIMEOUT",
    CONCURRENCY = "cas", ACTION_ORDER = "same-tx", REJECT_ABORTS_CALLER = false,
    FRAMEWORK_CHECKS_TABLE = true, BLIND_TARGET_A = "PAID", BLIND_TARGET_B = "CLOSED", CRASHES = 0).*
}

// ───────────── 几种落地方式，各查一遍（都用 goodEdges） ─────────────

// 甲：带着旧状态做条件更新（cas），动作先做、后改状态。
module M1_cas_before {
  import EdgeTables.*
  import PaymentStateMachine(EDGES = goodEdges, TERMINALS = Set("CLOSED", "REFUNDED"), INIT_PHASE = "PENDING",
    EVENT_A = "PAY_OK", EVENT_B = "CLOSE_TIMEOUT",
    CONCURRENCY = "cas", ACTION_ORDER = "before", REJECT_ABORTS_CALLER = false,
    FRAMEWORK_CHECKS_TABLE = true, BLIND_TARGET_A = "PAID", BLIND_TARGET_B = "CLOSED", CRASHES = 0).*
}
// 乙：cas，先改状态、后做动作，考虑进程中途没了。
module M2_cas_after {
  import EdgeTables.*
  import PaymentStateMachine(EDGES = goodEdges, TERMINALS = Set("CLOSED", "REFUNDED"), INIT_PHASE = "PENDING",
    EVENT_A = "PAY_OK", EVENT_B = "CLOSE_TIMEOUT",
    CONCURRENCY = "cas", ACTION_ORDER = "after", REJECT_ABORTS_CALLER = false,
    FRAMEWORK_CHECKS_TABLE = true, BLIND_TARGET_A = "PAID", BLIND_TARGET_B = "CLOSED", CRASHES = 1).*
}
// 丙（推荐的落地）：cas，动作和改状态同一个事务。
module M3_same_tx_recommended {
  import EdgeTables.*
  import PaymentStateMachine(EDGES = goodEdges, TERMINALS = Set("CLOSED", "REFUNDED"), INIT_PHASE = "PENDING",
    EVENT_A = "PAY_OK", EVENT_B = "CLOSE_TIMEOUT",
    CONCURRENCY = "cas", ACTION_ORDER = "same-tx", REJECT_ABORTS_CALLER = false,
    FRAMEWORK_CHECKS_TABLE = true, BLIND_TARGET_A = "PAID", BLIND_TARGET_B = "CLOSED", CRASHES = 1).*
}
// 丁：先读后写不加保护（CONCURRENCY = "none"）。
module M4_none_lost_update {
  import EdgeTables.*
  import PaymentStateMachine(EDGES = goodEdges, TERMINALS = Set("CLOSED", "REFUNDED"), INIT_PHASE = "PENDING",
    EVENT_A = "PAY_OK", EVENT_B = "CLOSE_TIMEOUT",
    CONCURRENCY = "none", ACTION_ORDER = "same-tx", REJECT_ABORTS_CALLER = false,
    FRAMEWORK_CHECKS_TABLE = true, BLIND_TARGET_A = "PAID", BLIND_TARGET_B = "CLOSED", CRASHES = 0).*
}
// 戊：迁移被拒绝时，把调用方整个事务标记成「只能回滚」（真实踩过的 bug）。
module M5_reject_aborts_caller_bug {
  import EdgeTables.*
  import PaymentStateMachine(EDGES = goodEdges, TERMINALS = Set("CLOSED", "REFUNDED"), INIT_PHASE = "PENDING",
    EVENT_A = "PAY_OK", EVENT_B = "CLOSE_TIMEOUT",
    CONCURRENCY = "cas", ACTION_ORDER = "same-tx", REJECT_ABORTS_CALLER = true,
    FRAMEWORK_CHECKS_TABLE = true, BLIND_TARGET_A = "PAID", BLIND_TARGET_B = "CLOSED", CRASHES = 0).*
}
// 己：框架少做一步——提交前不查转移表，直接按调用方声称的目标写库。
module M6_framework_skips_table {
  import EdgeTables.*
  import PaymentStateMachine(EDGES = goodEdges, TERMINALS = Set("CLOSED", "REFUNDED"), INIT_PHASE = "PENDING",
    EVENT_A = "PAY_OK", EVENT_B = "CLOSE_TIMEOUT",
    CONCURRENCY = "cas", ACTION_ORDER = "same-tx", REJECT_ABORTS_CALLER = false,
    FRAMEWORK_CHECKS_TABLE = false, BLIND_TARGET_A = "PAID", BLIND_TARGET_B = "CLOSED", CRASHES = 0).*
}

// ───────────── 检查清单：check.py 读这些行，逐条跑并和预期比对 ─────────────
// @check T_good uniqueTransition ok static
// @check T_good terminalsHaveNoOutgoing ok static
// @check T_good allReachable ok static
// @check T_good wellFormed ok static
// @check T_dup uniqueTransition violation static
// @check T_dup wellFormed violation static
// @check T_terminal_outgoing terminalsHaveNoOutgoing violation static
// @check T_terminal_outgoing wellFormed violation static
// @check T_unreachable allReachable violation static
// @check T_unreachable wellFormed violation static
// @check M1_cas_before atMostOneWins ok
// @check M1_cas_before actionAndStateInSync violation
// @check M1_cas_before rejectionDoesNotAbortCaller ok
// @check M1_cas_before onlyDeclaredEdgesTaken ok
// @check M2_cas_after atMostOneWins ok
// @check M2_cas_after actionAndStateInSync violation
// @check M2_cas_after rejectionDoesNotAbortCaller ok
// @check M2_cas_after onlyDeclaredEdgesTaken ok
// @check M3_same_tx_recommended allRules ok
// @check M4_none_lost_update atMostOneWins violation
// @check M4_none_lost_update actionAndStateInSync ok
// @check M4_none_lost_update rejectionDoesNotAbortCaller ok
// @check M4_none_lost_update onlyDeclaredEdgesTaken ok
// @check M5_reject_aborts_caller_bug rejectionDoesNotAbortCaller violation
// @check M5_reject_aborts_caller_bug atMostOneWins ok
// @check M5_reject_aborts_caller_bug actionAndStateInSync ok
// @check M5_reject_aborts_caller_bug onlyDeclaredEdgesTaken ok
// @check M6_framework_skips_table onlyDeclaredEdgesTaken violation
// @check M6_framework_skips_table atMostOneWins violation
// @check M6_framework_skips_table actionAndStateInSync ok
// @check M6_framework_skips_table rejectionDoesNotAbortCaller ok
