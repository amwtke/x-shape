// -*- mode: Bluespec; -*-
// 构形 X08「状态机」的形式化描述。三个变体：
//   P02 状态机（没有规格卡，依据是 shapes/examples/P02-statemachine.md 和
//     shapes/X08-state-machine.md 里的「写错了谁来拦」表）
//   S42 一次性凭据（依据是 shapes/S42-one-time-credential.md），在中段
//   S54 幂等受理（依据是 shapes/S54-idempotent-receipt.md），在后段，四个核心模块：
//     IdempotentReceipt（认领、处置表、提交和放开）、ReceiptExpiry（保留期和过期判法）、
//     ReceiptCapacity（记录满了）、ReceiptTimers（接手时限、等待时限）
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

// ═════════════════════════════════════════════════════════════════════════════
// 变体 S42：一次性凭据
//
// 验证码、重置链接、授权码这类东西只认一次：回来时先验真、核对发给谁办什么事，再用一步
// 「没用过才标成已用」认领下来，认领成功才办事。和 P02 的区别：图是固定的（没用过 → 已用，
// 不能回头），业务不画图；要紧的是并发下只有一次能成、第二次来怎么处置。
// ═════════════════════════════════════════════════════════════════════════════

module OneTimeCredential {

  // ───────────── 业务填的：一种凭据的定义（扩展点） ─────────────

  // ttl：有效期，0 表示没声明。bindSubject / bindPurpose：声明了绑给谁、办哪件事。
  // revokeOnReplay：第二次来要不要连带作废第一次发出的东西。
  type Def = { ttl: int, bindSubject: bool, bindPurpose: bool, revokeOnReplay: bool }

  const DEF: Def

  // 一个回来用凭据的请求。genuine：验真（验签、比对值）过不过。
  type Request = { genuine: bool, subject: str, purpose: str }

  // 请求 A 固定是真主人。请求 B 开跑时从这个集合里挑一个：可以还是真主人（重放、并发点两次），
  // 可以是伪造的，可以是别人拿着真凭据来的。
  const REQS_B: Set[Request]

  // ───────────── 落地时要定的事 ─────────────

  // 记哪一边："issued" 记下发出去的，查不到就不认；
  //           "seen"   记下见过的（对方自带编号，或签名链接配一张「用过」表），查不到就当没用过
  const RECORD_KIND: str
  // 认领是不是一步完成。false = 先查「用没用过」，再另起一步写「已用」
  const ATOMIC_CLAIM: bool
  // 是不是先验真再标记
  const VERIFY_BEFORE_MARK: bool
  // 回来时核不核对发给谁、办什么事
  const CHECK_BINDING: bool
  // 过期在哪儿判："none" 不判，只靠清理任务删记录；"verify" 在验真那一步判；
  //               "claim" 验真时判，认领那一步里再判一次
  const EXPIRY_CHECK: str
  // 清理任务从第几个时刻起可以删记录（发出时刻是 0）
  const RETENTION: int
  // 两台机器是不是共用一份记录
  const SHARED_STORE: bool
  // 认领和办事是不是在同一个事务里
  const SAME_TX: bool
  // 认领之后、办事之前进程死掉，最多模拟几次
  const CRASHES: int
  // 进程死了、事没办成时，让不让对方重新申请一张
  const REISSUE_AFTER_CRASH: bool
  // 连带作废怎么做："none" 只拒绝不作废；"issued-only" 只作废此刻已经发出的东西；
  //   "by-id" 按办事前就定好的编号作废，之后才发出来的也算作废
  const REVOKE_IMPL: str

  // ───────────── 对扩展点的假设 ─────────────
  // 验真没有副作用，只看请求本身；办的事认领一次调一次，这里一步做完、不会自己失败
  // （办事失败的处置 R7 没建模）。作废接口本身不会失败。

  // ───────────── 框架：固定的流程 ─────────────

  pure val OWNER: Request = { genuine: true, subject: "甲", purpose: "重置密码" }
  pure val IDS = Set("A", "B")
  pure val MAX_CLOCK = 3

  type State = {
    reqB: Request,
    clock: int,
    recs: int -> str,         // 每台机器上的记录："unused" 发出未用、"used" 已用、"none" 没有记录
    phase: str -> str,        // idle / checked / claimed / done / rejected / crashed
    checkedAt: str -> int,    // 这个请求验真那一刻的时间
    acted: Set[str],          // 办过事的请求
    live: Set[str],           // 办事发出去的东西里，现在还有效的
    revokedId: bool,          // 那个事先定好的编号已经被作废
    secondSeen: bool,         // 框架认出过「第二次来」
    burned: bool,             // 凭据被标过「已用」
    markedByInvalid: bool,    // 被不该认的请求标过
    reissued: bool,
    crashesLeft: int,
  }

  var s: State

  pure def nodeOf(id: str): int = if (id == "A") 1 else 2
  pure def storeOf(id: str): int = if (SHARED_STORE) 1 else nodeOf(id)
  pure def reqOf(st: State, id: str): Request = if (id == "A") OWNER else st.reqB

  // 事实上该不该认（不看框架查了什么）：值是真的，人和事也对得上
  pure def legit(r: Request): bool =
    r.genuine and r.subject == OWNER.subject and r.purpose == OWNER.purpose

  // 框架实际做的验真、绑定核对、过期判断
  pure def passes(st: State, r: Request): bool = and {
    r.genuine,
    (CHECK_BINDING and DEF.bindSubject) implies r.subject == OWNER.subject,
    (CHECK_BINDING and DEF.bindPurpose) implies r.purpose == OWNER.purpose,
    EXPIRY_CHECK != "none" implies st.clock < DEF.ttl,
  }

  // 记发出的那一边，「查得到」本身就是验真的一部分
  pure def found(rec: str): bool = RECORD_KIND == "seen" or rec != "none"
  // 这条记录还能不能认领
  pure def free(rec: str): bool = if (RECORD_KIND == "issued") rec == "unused" else rec == "none"

  pure def toPhase(st: State, id: str, p: str): State = { ...st, phase: st.phase.set(id, p) }

  pure def markUsed(st: State, id: str): State = { ...st,
    recs: st.recs.set(storeOf(id), "used"), burned: true,
    markedByInvalid: st.markedByInvalid or not(legit(reqOf(st, id))) }

  // 办事：用事先定好的编号发东西；这个编号已经作废了，发出来的也是无效的
  pure def act(st: State, id: str): State = { ...st,
    phase: st.phase.set(id, "done"), acted: st.acted.union(Set(id)),
    live: if (st.revokedId) st.live else st.live.union(Set(id)) }

  // 认领成功：同一个事务就当场办完，否则停在「已认领」
  pure def claimed(st: State, id: str): State = {
    pure val marked = markUsed(st, id)
    if (SAME_TX) act(marked, id) else toPhase(marked, id, "claimed")
  }

  // 第二次来：不办事，记一笔；声明了连带作废的按落地方式作废
  pure def second(st: State, id: str): State = {
    pure val r = { ...toPhase(st, id, "rejected"), secondSeen: true }
    if (not(DEF.revokeOnReplay) or REVOKE_IMPL == "none") r
    else if (REVOKE_IMPL == "issued-only") { ...r, live: Set() }
    else { ...r, live: Set(), revokedId: true }
  }

  action init = {
    nondet b = REQS_B.oneOf()
    s' = {
      reqB: b, clock: 0,
      recs: Set(1, 2).mapBy(_n => if (RECORD_KIND == "issued") "unused" else "none"),
      phase: IDS.mapBy(_i => "idle"), checkedAt: IDS.mapBy(_i => 0),
      acted: Set(), live: Set(), revokedId: false, secondSeen: false,
      burned: false, markedByInvalid: false, reissued: false, crashesLeft: CRASHES,
    }
  }

  // 第 2 步：验真（先验后标时才单独有这一步）
  action verify(id: str): bool = {
    val rec = s.recs.get(storeOf(id))
    val st = { ...s, checkedAt: s.checkedAt.set(id, s.clock) }
    all {
      VERIFY_BEFORE_MARK, s.phase.get(id) == "idle",
      s' = if (not(passes(s, reqOf(s, id))) or not(found(rec))) toPhase(st, id, "rejected")
           // 分两步的写法：在这里就读「用没用过」，读到没用过才往下走
           else if (not(ATOMIC_CLAIM) and not(free(rec))) second(st, id)
           else toPhase(st, id, "checked"),
    }
  }

  // 第 3 步：认领
  action claim(id: str): bool = {
    val rec = s.recs.get(storeOf(id))
    all {
      s.phase.get(id) == "checked",
      s' = if (not(ATOMIC_CLAIM)) claimed(s, id)          // 不带条件地写「已用」
           else if (EXPIRY_CHECK == "claim" and s.clock >= DEF.ttl) toPhase(s, id, "rejected")
           else if (free(rec)) claimed(s, id)
           else if (found(rec)) second(s, id)
           else toPhase(s, id, "rejected"),
    }
  }

  // 做错的顺序：先把记录标成已用，再验真；验不过也不把记录改回去
  action markThenVerify(id: str): bool = {
    val rec = s.recs.get(storeOf(id))
    val st = { ...s, checkedAt: s.checkedAt.set(id, s.clock) }
    val ok = passes(s, reqOf(s, id))
    all {
      not(VERIFY_BEFORE_MARK), s.phase.get(id) == "idle",
      s' = if (free(rec)) (if (ok) claimed(st, id) else toPhase(markUsed(st, id), id, "rejected"))
           else if (ok and found(rec)) second(st, id)
           else toPhase(st, id, "rejected"),
    }
  }

  // 第 4 步：办事（认领和办事不在一个事务里时）
  action doIt(id: str): bool = all { s.phase.get(id) == "claimed", s' = act(s, id) }

  action crash(id: str): bool = all {
    s.crashesLeft > 0, s.phase.get(id) == "claimed",
    s' = { ...toPhase(s, id, "crashed"), crashesLeft: s.crashesLeft - 1 },
  }

  action tick = all { s.clock < MAX_CLOCK, s' = { ...s, clock: s.clock + 1 } }

  // 第 6 步：清理任务。什么时候跑不一定，也可能一直没跑到
  action sweep(n: int): bool = all {
    s.clock >= RETENTION, s.recs.get(n) != "none",
    s' = { ...s, recs: s.recs.set(n, "none") },
  }

  val bothEnded = IDS.forall(i => Set("done", "rejected", "crashed").contains(s.phase.get(i)))
  val canReissue = and {
    REISSUE_AFTER_CRASH, bothEnded, not(s.reissued), s.acted == Set(),
    IDS.exists(i => s.phase.get(i) == "crashed"),
  }
  action reissue = all { canReissue, s' = { ...s, reissued: true } }

  action step = any {
    verify("A"), verify("B"), claim("A"), claim("B"),
    markThenVerify("A"), markThenVerify("B"),
    doIt("A"), doIt("B"), crash("A"), crash("B"),
    tick, sweep(1), sweep(2), reissue,
    all { bothEnded, not(canReissue), s' = s },
  }

  // ───────────── 规则一：定义本身要满足的（启动时就能查） ─────────────

  /// 必须声明有效期和两个绑定项（R3、R5；卡第 2 节「扩展点」必填项）。
  pure val wellFormed = and { DEF.ttl > 0, DEF.bindSubject, DEF.bindPurpose }

  // ───────────── 规则二：运行起来之后要满足的 ─────────────

  /// R1、R6、R11：同一张凭据，事最多办一次。
  val actedAtMostOnce = s.acted.size() <= 1

  /// R2、R3：不该认的请求（伪造的、别人拿来的）不能把凭据占掉。
  val invalidNeverMarks = not(s.markedByInvalid)

  /// R3：办了事的请求，值是真的、人和事都对得上。
  val onlyBoundActs = s.acted.forall(i => legit(reqOf(s, i)))

  /// R5：办了事的请求，用的那一刻（验真时）凭据还没过期。
  val notUsedAfterExpiry = s.acted.forall(i => s.checkedAt.get(i) < DEF.ttl)

  /// 「落地时要定的事」第 1 条：都走完以后，凭据用掉了就得事办成了，或者对方能重新申请。
  val burnedMeansDone = (bothEnded and not(canReissue) and s.burned) implies
    (s.acted != Set() or s.reissued)

  /// R9：声明了连带作废的，认出第二次来以后，第一次发出的东西最终是作废的。
  val revokedAfterReplay = (DEF.revokeOnReplay and s.secondSeen and bothEnded) implies s.live == Set()

  val allRules = and { actedAtMostOnce, invalidNeverMarks, onlyBoundActs, notUsedAfterExpiry,
    burnedMeansDone, revokedAfterReplay }
}

// ───────────── 几种具体的定义和请求：重置密码链接、授权码 ─────────────

module CredentialDefs {
  pure val code = { ttl: 2, bindSubject: true, bindPurpose: true, revokeOnReplay: true }
  pure val link = { ttl: 2, bindSubject: true, bindPurpose: true, revokeOnReplay: false }
  // 坏定义一：没声明有效期
  pure val noTtl = { ttl: 0, bindSubject: true, bindPurpose: true, revokeOnReplay: false }
  // 坏定义二：没声明绑给谁（谁拿来都行）
  pure val noBinding = { ttl: 2, bindSubject: false, bindPurpose: true, revokeOnReplay: false }

  pure val owner = { genuine: true, subject: "甲", purpose: "重置密码" }
  pure val forger = { genuine: false, subject: "甲", purpose: "重置密码" }
  pure val stranger = { genuine: true, subject: "乙", purpose: "重置密码" }
}

// ───────────── 几种落地方式，各查一遍（S42） ─────────────

// 好的（推荐）：记发出的，一步认领，先验真，认领和办事同一个事务，共用一份记录。
module S42_ok {
  import CredentialDefs.*
  import OneTimeCredential(DEF = code, REQS_B = Set(owner, forger, stranger), RECORD_KIND = "issued",
    ATOMIC_CLAIM = true, VERIFY_BEFORE_MARK = true, CHECK_BINDING = true, EXPIRY_CHECK = "verify",
    RETENTION = 2, SHARED_STORE = true, SAME_TX = true, CRASHES = 1, REISSUE_AFTER_CRASH = false,
    REVOKE_IMPL = "by-id").*
}
// 好的：记见过的，保留期等于有效期，过期放进认领那一步里再判一次。
module S42_seen_ok {
  import CredentialDefs.*
  import OneTimeCredential(DEF = link, REQS_B = Set(owner, forger, stranger), RECORD_KIND = "seen",
    ATOMIC_CLAIM = true, VERIFY_BEFORE_MARK = true, CHECK_BINDING = true, EXPIRY_CHECK = "claim",
    RETENTION = 2, SHARED_STORE = true, SAME_TX = true, CRASHES = 1, REISSUE_AFTER_CRASH = false,
    REVOKE_IMPL = "none").*
}
// 坏的：先查后改分两步。
module S42_check_then_mark {
  import CredentialDefs.*
  import OneTimeCredential(DEF = link, REQS_B = Set(owner), RECORD_KIND = "issued",
    ATOMIC_CLAIM = false, VERIFY_BEFORE_MARK = true, CHECK_BINDING = true, EXPIRY_CHECK = "verify",
    RETENTION = 2, SHARED_STORE = true, SAME_TX = true, CRASHES = 0, REISSUE_AFTER_CRASH = false,
    REVOKE_IMPL = "none").*
}
// 坏的：先标记后验真，伪造的请求占掉真主人的凭据。
module S42_mark_before_verify {
  import CredentialDefs.*
  import OneTimeCredential(DEF = link, REQS_B = Set(forger), RECORD_KIND = "issued",
    ATOMIC_CLAIM = true, VERIFY_BEFORE_MARK = false, CHECK_BINDING = true, EXPIRY_CHECK = "verify",
    RETENTION = 2, SHARED_STORE = true, SAME_TX = true, CRASHES = 0, REISSUE_AFTER_CRASH = false,
    REVOKE_IMPL = "none").*
}
// 坏的：不核对发给谁。
module S42_no_binding_check {
  import CredentialDefs.*
  import OneTimeCredential(DEF = link, REQS_B = Set(stranger), RECORD_KIND = "issued",
    ATOMIC_CLAIM = true, VERIFY_BEFORE_MARK = true, CHECK_BINDING = false, EXPIRY_CHECK = "verify",
    RETENTION = 2, SHARED_STORE = true, SAME_TX = true, CRASHES = 0, REISSUE_AFTER_CRASH = false,
    REVOKE_IMPL = "none").*
}
// 坏的：使用时不判过期，只靠清理任务删记录。
module S42_sweep_only_expiry {
  import CredentialDefs.*
  import OneTimeCredential(DEF = link, REQS_B = Set(owner), RECORD_KIND = "issued",
    ATOMIC_CLAIM = true, VERIFY_BEFORE_MARK = true, CHECK_BINDING = true, EXPIRY_CHECK = "none",
    RETENTION = 2, SHARED_STORE = true, SAME_TX = true, CRASHES = 0, REISSUE_AFTER_CRASH = false,
    REVOKE_IMPL = "none").*
}
// 坏的：记见过的，清理任务在过期之前就删了记录。
module S42_early_sweep {
  import CredentialDefs.*
  import OneTimeCredential(DEF = link, REQS_B = Set(owner), RECORD_KIND = "seen",
    ATOMIC_CLAIM = true, VERIFY_BEFORE_MARK = true, CHECK_BINDING = true, EXPIRY_CHECK = "claim",
    RETENTION = 1, SHARED_STORE = true, SAME_TX = true, CRASHES = 0, REISSUE_AFTER_CRASH = false,
    REVOKE_IMPL = "none").*
}
// 对照：同样提前删，但记的是发出的——查不到就不认，不会用第二次。
module S42_early_sweep_issued {
  import CredentialDefs.*
  import OneTimeCredential(DEF = link, REQS_B = Set(owner), RECORD_KIND = "issued",
    ATOMIC_CLAIM = true, VERIFY_BEFORE_MARK = true, CHECK_BINDING = true, EXPIRY_CHECK = "verify",
    RETENTION = 1, SHARED_STORE = true, SAME_TX = true, CRASHES = 0, REISSUE_AFTER_CRASH = false,
    REVOKE_IMPL = "none").*
}
// 坏的：保留期等于有效期，但过期只在验真那一步判。验真和认领之间记录被清掉，又认领成功一次。
module S42_sweep_mid_claim {
  import CredentialDefs.*
  import OneTimeCredential(DEF = link, REQS_B = Set(owner), RECORD_KIND = "seen",
    ATOMIC_CLAIM = true, VERIFY_BEFORE_MARK = true, CHECK_BINDING = true, EXPIRY_CHECK = "verify",
    RETENTION = 2, SHARED_STORE = true, SAME_TX = true, CRASHES = 0, REISSUE_AFTER_CRASH = false,
    REVOKE_IMPL = "none").*
}
// 坏的：认领和办事分开，中间进程死掉，也不让重新申请。
module S42_crash_burned {
  import CredentialDefs.*
  import OneTimeCredential(DEF = link, REQS_B = Set(owner), RECORD_KIND = "issued",
    ATOMIC_CLAIM = true, VERIFY_BEFORE_MARK = true, CHECK_BINDING = true, EXPIRY_CHECK = "verify",
    RETENTION = 2, SHARED_STORE = true, SAME_TX = false, CRASHES = 1, REISSUE_AFTER_CRASH = false,
    REVOKE_IMPL = "none").*
}
// 好的：同样分开，但死后允许重新申请。
module S42_crash_reissue {
  import CredentialDefs.*
  import OneTimeCredential(DEF = link, REQS_B = Set(owner), RECORD_KIND = "issued",
    ATOMIC_CLAIM = true, VERIFY_BEFORE_MARK = true, CHECK_BINDING = true, EXPIRY_CHECK = "verify",
    RETENTION = 2, SHARED_STORE = true, SAME_TX = false, CRASHES = 1, REISSUE_AFTER_CRASH = true,
    REVOKE_IMPL = "none").*
}
// 坏的：两台机器各记各的。
module S42_per_node_store {
  import CredentialDefs.*
  import OneTimeCredential(DEF = link, REQS_B = Set(owner), RECORD_KIND = "issued",
    ATOMIC_CLAIM = true, VERIFY_BEFORE_MARK = true, CHECK_BINDING = true, EXPIRY_CHECK = "verify",
    RETENTION = 2, SHARED_STORE = false, SAME_TX = true, CRASHES = 0, REISSUE_AFTER_CRASH = false,
    REVOKE_IMPL = "none").*
}
// 坏的：声明了连带作废，框架只拒绝不作废。
module S42_reject_only {
  import CredentialDefs.*
  import OneTimeCredential(DEF = code, REQS_B = Set(owner), RECORD_KIND = "issued",
    ATOMIC_CLAIM = true, VERIFY_BEFORE_MARK = true, CHECK_BINDING = true, EXPIRY_CHECK = "verify",
    RETENTION = 2, SHARED_STORE = true, SAME_TX = true, CRASHES = 0, REISSUE_AFTER_CRASH = false,
    REVOKE_IMPL = "none").*
}
// 坏的：只作废「此刻已经发出的」，第二次来时第一次还没办完，之后发出来的东西漏掉了。
module S42_revoke_issued_only {
  import CredentialDefs.*
  import OneTimeCredential(DEF = code, REQS_B = Set(owner), RECORD_KIND = "issued",
    ATOMIC_CLAIM = true, VERIFY_BEFORE_MARK = true, CHECK_BINDING = true, EXPIRY_CHECK = "verify",
    RETENTION = 2, SHARED_STORE = true, SAME_TX = false, CRASHES = 0, REISSUE_AFTER_CRASH = false,
    REVOKE_IMPL = "issued-only").*
}
// 坏定义：没声明有效期。
module S42_bad_no_ttl {
  import CredentialDefs.*
  import OneTimeCredential(DEF = noTtl, REQS_B = Set(owner), RECORD_KIND = "issued",
    ATOMIC_CLAIM = true, VERIFY_BEFORE_MARK = true, CHECK_BINDING = true, EXPIRY_CHECK = "verify",
    RETENTION = 2, SHARED_STORE = true, SAME_TX = true, CRASHES = 0, REISSUE_AFTER_CRASH = false,
    REVOKE_IMPL = "none").*
}
// 坏定义：没声明绑给谁。
module S42_bad_no_binding {
  import CredentialDefs.*
  import OneTimeCredential(DEF = noBinding, REQS_B = Set(stranger), RECORD_KIND = "issued",
    ATOMIC_CLAIM = true, VERIFY_BEFORE_MARK = true, CHECK_BINDING = true, EXPIRY_CHECK = "verify",
    RETENTION = 2, SHARED_STORE = true, SAME_TX = true, CRASHES = 0, REISSUE_AFTER_CRASH = false,
    REVOKE_IMPL = "none").*
}

// ═════════════════════════════════════════════════════════════════════════════
// 变体 S54：幂等受理
//
// 对方没收到回音会把同一个请求再发一次。受理方按身份键一步占一条记录，占到才办；
// 占不到的按上一次办到哪了回话。和 S42 的分界：这里第二次来是正常重发，要给交代。
// ═════════════════════════════════════════════════════════════════════════════

module IdempotentReceipt {

  // caller 调用方，num 对方给的编号，content 定内容的字段，trace 追踪号，order 事实上是哪一件事
  type Req = { caller: str, num: str, content: str, trace: str, order: str }
  type Key = { caller: str, num: str, trace: str }
  type Print = { content: str, trace: str }
  // st: "none" 没有记录 / "busy" 在办 / "done" 成功 / "rejected" 业务拒绝（这两种合起来是处置表的
  //     「已完成」）/ "failed" 失败过 / "unknown" 结局不明
  type Entry = { st: str, owner: str, fp: Print, holder: str, gen: int, res: str }
  // ph: idle / looked / redo / claimed / handled / half / end / dead
  type Proc = { ph: str, gen: int, out: str, reply: str, gotOwner: str, got: str, before: Entry }

  // ───────────── 业务填的（扩展点） ─────────────
  // 第二个请求可以是什么；第三个请求 C 是不是也来（C 和 A 一模一样）
  const REQS_B: Set[Req]
  const USE_C: bool
  // 身份键带不带调用方范围；有没有把追踪号算进键
  const KEY_SCOPED: bool
  const KEY_HAS_TRACE: bool
  // 内容指纹："content" 比定内容的字段 / "none" 不比 / "with-trace" 连追踪号一起比
  const FINGERPRINT: str
  // 处置表四格
  const ON_BUSY: str        // "reject-busy" / "execute" / "success"
  const ON_DONE: str        // "replay" / "already-any" 一律回已办过 / "already-ok-only" 拒绝的照回拒绝 / "redo"
  const ON_FAILED: str      // "redo" / "replay"
  const ON_UNKNOWN: str     // "escalate" / "redo" / "success"
  // 办理函数可能的结局："ok" / "reject" 业务拒绝 / "noeffect" 确定没产生效果 /
  // "lost-done" 没应答但其实做了 / "lost-not" 没应答也确实没做
  const OUTCOMES: Set[str]
  // 失败归类：各种结局记成什么（"delete" 表示删记录）
  const REJECT_AS: str      // "rejected" / "delete"
  const NOEFFECT_AS: str    // "failed" / "delete"
  const UNKNOWN_AS: str     // "unknown" / "failed"

  // ───────────── 落地时要定的事 ─────────────
  const ORDER: str                // "claim-first" 先登记后办 / "do-first" 先办后登记
  const CLAIM_ATOMIC: bool        // 查和插是不是一步
  const REDO_ATOMIC: bool         // 失败改回在办是不是带旧状态条件的一步
  const CONCLUDE_ATOMIC: bool     // 状态和结果是不是一次写全
  const SAME_TX: bool             // 记录和业务是不是同一个事务
  const EXTERNAL: bool            // 办理函数的效果在外部系统（调出去就撤不回）
  const DOWNSTREAM_DEDUP: bool    // 外部系统按同一个键去重
  // 记录单独提交时，「在办」卡住了怎么放开："none" / "manual-failed" 人工改成失败 /
  // "manual-checked" 人工查过下游再改成已完成或失败 / "to-unknown" 到点转结局不明 / "takeover" 到点自动接手
  const RELEASE: str
  const HOLDER_MAY_BE_ALIVE: bool // 放开时原来那一个可能还在办
  const RELEASE_BUMPS_GEN: bool   // 放开（含接手）时换不换代次
  // "none" 写结论不核对代次 / "record-only" 只挡结论那一行，业务写另外提交 / "with-business" 同事务一起挡
  const FENCE: str
  const GEN_SURVIVES_DELETE: bool // 删记录后代次接着数
  const CRASHES: int
  const STORE_ERRORS: int
  const ON_STORE_ERROR: str       // "retry-later" / "run"

  // ───────────── 框架：固定的流程 ─────────────

  pure val REQ_A: Req = { caller: "甲", num: "1", content: "100", trace: "t1", order: "甲单" }
  pure val IDS = Set("A", "B", "C")
  pure val NOPRINT: Print = { content: "", trace: "" }
  pure val NOENTRY: Entry = { st: "none", owner: "", fp: NOPRINT, holder: "", gen: 0, res: "" }

  type State = {
    reqB: Req,
    recs: Key -> Entry,
    procs: str -> Proc,
    effects: str -> int,          // 每件事实际做成了几次
    verdict: str -> str,          // 下游对这件事已经给过的结论（它去重时再问还是这个）
    ran: Set[{ k: Key, content: str }],
    crashes: int,
    errors: int,
    releases: int,
    staleWrote: bool,             // 不是当前持有者的结论写进去了
    redidUnknown: bool,
    blindRun: bool,               // 没占到记录就办了
  }

  var s: State

  pure def reqOf(st: State, id: str): Req = if (id == "B") st.reqB else REQ_A
  pure def keyOf(r: Req): Key = {
    caller: if (KEY_SCOPED) r.caller else "*", num: r.num, trace: if (KEY_HAS_TRACE) r.trace else "" }
  pure def printOf(r: Req): Print = {
    content: if (FINGERPRINT == "none") "" else r.content,
    trace: if (FINGERPRINT == "with-trace") r.trace else "" }
  pure def recOf(st: State, id: str): Entry = st.recs.get(keyOf(reqOf(st, id)))
  pure def putRec(st: State, id: str, r: Entry): State = { ...st, recs: st.recs.set(keyOf(reqOf(st, id)), r) }
  pure def putProc(st: State, id: str, p: Proc): State = { ...st, procs: st.procs.set(id, p) }
  pure def finish(st: State, id: str, reply: str): State =
    putProc(st, id, { ...st.procs.get(id), ph: "end", reply: reply })
  pure def phaseTo(st: State, id: str, ph: str): State = putProc(st, id, { ...st.procs.get(id), ph: ph })

  // 占住记录：改成在办，代次加一
  pure def take(st: State, id: str): State = {
    pure val old = recOf(st, id)
    pure val r = reqOf(st, id)
    pure val gen = old.gen + 1
    pure val nxt = putRec(st, id, { st: "busy", owner: r.caller, fp: printOf(r), holder: id, gen: gen, res: "" })
    putProc(nxt, id, { ...st.procs.get(id), ph: "claimed", gen: gen, before: old })
  }

  pure def redo(st: State, id: str): State =
    if (REDO_ATOMIC) take(st, id) else phaseTo(st, id, "redo")

  // 第 4、5 步：撞上已有记录
  pure def answer(st: State, id: str): State = {
    pure val rec = recOf(st, id)
    pure val r = reqOf(st, id)
    pure val p = st.procs.get(id)
    if ((KEY_SCOPED and rec.owner != r.caller) or rec.fp != printOf(r)) finish(st, id, "mismatch")
    else if (rec.st == "busy") {
      if (ON_BUSY == "reject-busy") finish(st, id, "busy")
      else if (ON_BUSY == "success") finish(st, id, "already")
      else putProc(st, id, { ...p, ph: "claimed", gen: rec.gen, before: rec })
    }
    else if (rec.st == "done") {
      if (ON_DONE == "replay") putProc(st, id, { ...p, ph: "end", reply: "ok", gotOwner: rec.owner, got: rec.res })
      else if (ON_DONE == "redo") redo(st, id)
      else finish(st, id, "already")
    }
    else if (rec.st == "rejected") {
      if (ON_DONE == "replay" or ON_DONE == "already-ok-only") finish(st, id, "reject")
      else if (ON_DONE == "redo") redo(st, id)
      else finish(st, id, "already")
    }
    else if (rec.st == "failed") {
      if (ON_FAILED == "redo") redo(st, id) else finish(st, id, "final-fail")
    }
    else {
      if (ON_UNKNOWN == "escalate") finish(st, id, "unknown")
      else if (ON_UNKNOWN == "success") finish(st, id, "already")
      else redo({ ...st, redidUnknown: true }, id)
    }
  }

  action init = {
    nondet b = REQS_B.oneOf()
    val p0 = { ph: "idle", gen: 0, out: "", reply: "", gotOwner: "", got: "", before: NOENTRY }
    s' = {
      reqB: b,
      recs: Set(keyOf(REQ_A), keyOf(b)).mapBy(_k => NOENTRY),
      procs: IDS.mapBy(i => if (i == "C" and not(USE_C)) { ...p0, ph: "end" } else p0),
      effects: Set("甲单", "乙单").mapBy(_o => 0),
      verdict: Set("甲单", "乙单").mapBy(_o => ""),
      ran: Set(), crashes: CRASHES, errors: STORE_ERRORS, releases: 1,
      staleWrote: false, redidUnknown: false, blindRun: false,
    }
  }

  // 第 3 步：查和插。一步做完时撞上就直接按记录回话
  action receive(id: str): bool = all {
    s.procs.get(id).ph == "idle",
    s' = if (recOf(s, id).st != "none") answer(s, id)
         else if (ORDER == "claim-first" and CLAIM_ATOMIC) take(s, id)
         else phaseTo(s, id, "looked"),
  }
  // 查和插分两步：刚才查到没有，现在直接插，不带条件
  action insert(id: str): bool = all {
    ORDER == "claim-first", s.procs.get(id).ph == "looked", s' = take(s, id),
  }
  // 重做分两步：刚才读到可以重做，现在直接改成在办
  action grab(id: str): bool = all { s.procs.get(id).ph == "redo", s' = take(s, id) }

  // 记录库出错（第 14 条规则）
  action storeDown(id: str): bool = all {
    s.procs.get(id).ph == "idle", s.errors > 0,
    val st = { ...s, errors: s.errors - 1 }
    s' = if (ON_STORE_ERROR == "retry-later") finish(st, id, "retry-later")
         else { ...phaseTo(st, id, "claimed"), blindRun: true },
  }

  // 第 6 步：办理。外部效果在这一步就发生
  action handle(id: str): bool = {
    val p = s.procs.get(id)
    val r = reqOf(s, id)
    val told = s.verdict.get(r.order)
    val possible = if (not(DOWNSTREAM_DEDUP) or told == "") OUTCOMES
                   else OUTCOMES.filter(o => if (told == "ok") (o == "ok" or o == "lost-done") else o == "reject")
    all {
      p.ph == "claimed" or (ORDER == "do-first" and p.ph == "looked"),
      possible.size() > 0,
      nondet out = possible.oneOf()
      val did = EXTERNAL and (out == "ok" or out == "lost-done")
      val again = DOWNSTREAM_DEDUP and s.effects.get(r.order) > 0
      s' = { ...s,
        procs: s.procs.set(id, { ...p, ph: "handled", out: out }),
        effects: if (did and not(again)) s.effects.set(r.order, s.effects.get(r.order) + 1) else s.effects,
        verdict: if (EXTERNAL and (out == "ok" or out == "lost-done")) s.verdict.set(r.order, "ok")
                 else if (EXTERNAL and out == "reject") s.verdict.set(r.order, "reject")
                 else s.verdict,
      },
    }
  }

  pure def classify(out: str): str =
    if (out == "ok") "done"
    else if (out == "reject") REJECT_AS
    else if (out == "noeffect") NOEFFECT_AS
    else UNKNOWN_AS

  // 第 7 步：结论和本库的业务改动一起落
  pure def conclude(st: State, id: str): State = {
    pure val p = st.procs.get(id)
    pure val r = reqOf(st, id)
    pure val rec = recOf(st, id)
    pure val accept = ORDER == "do-first" or FENCE == "none" or rec.gen == p.gen
    // 本库的业务改动：结论被拒时，只有「分开提交」的写法还会落下去
    pure val local = not(EXTERNAL) and p.out == "ok" and (accept or FENCE == "record-only")
    pure val st1 = { ...st, effects: if (local) st.effects.set(r.order, st.effects.get(r.order) + 1) else st.effects }
    pure val nxt = classify(p.out)
    pure val written =
      if (nxt == "delete") { ...NOENTRY, gen: if (GEN_SURVIVES_DELETE) rec.gen else 0 }
      else { st: nxt, owner: r.caller, fp: printOf(r), holder: "",
             gen: if (ORDER == "do-first") rec.gen + 1 else rec.gen,
             res: if (nxt == "done" and CONCLUDE_ATOMIC) r.content else "" }
    pure val reply = if (p.out == "ok") "ok" else if (p.out == "reject") "reject"
                     else if (p.out == "noeffect") "retry-later" else "unknown"
    if (not(accept)) finish(st1, id, "busy")
    else {
      pure val st2 = { ...putRec(st1, id, written),
        ran: st1.ran.union(Set({ k: keyOf(r), content: r.content })),
        staleWrote: st1.staleWrote or (ORDER == "claim-first" and not(SAME_TX) and rec.holder != id) }
      putProc(st2, id, { ...p, ph: if (nxt == "done" and not(CONCLUDE_ATOMIC)) "half" else "end",
        reply: reply, gotOwner: r.caller, got: r.content })
    }
  }
  action commit(id: str): bool = all {
    s.procs.get(id).ph == "handled",
    s' = if (ORDER == "claim-first" and s.procs.get(id).gen == 0)
           // 没占到记录办的那一个：只落业务改动
           { ...finish(s, id, "ok"),
             effects: if (not(EXTERNAL) and s.procs.get(id).out == "ok")
                        s.effects.set(reqOf(s, id).order, s.effects.get(reqOf(s, id).order) + 1) else s.effects }
         else conclude(s, id),
  }
  // 结果另一步才写上
  action fill(id: str): bool = all {
    s.procs.get(id).ph == "half",
    s' = phaseTo(putRec(s, id, { ...recOf(s, id), res: reqOf(s, id).content }), id, "end"),
  }

  // 进程中途没了。同一事务的，没提交的记录跟着回滚
  action crash(id: str): bool = all {
    s.crashes > 0, Set("claimed", "handled", "half").contains(s.procs.get(id).ph),
    val dead = { ...phaseTo(s, id, "dead"), crashes: s.crashes - 1 }
    s' = if (SAME_TX) putRec(dead, id, s.procs.get(id).before) else dead,
  }

  pure def holderGone(st: State, rec: Entry): bool = rec.holder != "" and st.procs.get(rec.holder).ph == "dead"
  pure def mayRelease(st: State, rec: Entry): bool =
    rec.st == "busy" and (HOLDER_MAY_BE_ALIVE or holderGone(st, rec))

  // 放开办法：人工或定时任务改「在办」
  action release(id: str): bool = {
    val rec = recOf(s, id)
    val r = reqOf(s, id)
    val happened = s.effects.get(r.order) > 0
    val nxt = if (RELEASE == "manual-failed") "failed"
               else if (RELEASE == "to-unknown") "unknown"
               else if (happened) "done" else "failed"
    all {
      Set("manual-failed", "manual-checked", "to-unknown").contains(RELEASE),
      s.releases > 0, mayRelease(s, rec),
      s' = { ...putRec(s, id, { ...rec, st: nxt, holder: "",
               gen: if (RELEASE_BUMPS_GEN) rec.gen + 1 else rec.gen,
               res: if (nxt == "done") rec.fp.content else "" }),
             releases: s.releases - 1 },
    }
  }
  // 自动接手：撞上超过接手时限的「在办」，换一个代次自己办
  action takeover(id: str): bool = {
    val rec = recOf(s, id)
    val r = reqOf(s, id)
    all {
      RELEASE == "takeover", s.procs.get(id).ph == "idle", s.releases > 0, mayRelease(s, rec),
      rec.fp == printOf(r), rec.owner == r.caller,
      val st = take(s, id)
      val kept = if (RELEASE_BUMPS_GEN) st else putRec(st, id, { ...recOf(st, id), gen: rec.gen })
      s' = { ...kept, releases: s.releases - 1 },
    }
  }

  val allEnded = IDS.forall(i => Set("end", "dead").contains(s.procs.get(i).ph))

  action step = any {
    nondet id = IDS.oneOf()
    any {
      receive(id), insert(id), grab(id), storeDown(id), handle(id), commit(id), fill(id),
      crash(id), release(id), takeover(id),
    },
    all { allEnded, s' = s },
  }

  // ───────────── 规则 ─────────────

  pure val SUCCESS = Set("ok", "already")

  /// R1、R2、R7、R8、R13、R14、R15：同一件事最多做成一次。
  val onceOnly = s.effects.keys().forall(o => s.effects.get(o) <= 1)
  /// R2、R3：回了成功（含对方认作成功的「已办过」），事情真的做成了。
  val successMeansDone = IDS.forall(i =>
    SUCCESS.contains(s.procs.get(i).reply) implies s.effects.get(reqOf(s, i).order) > 0)
  /// R3、R8：业务拒绝是结论，回出去以后这件事不会又做成。
  val rejectIsFinal = IDS.forall(i =>
    s.procs.get(i).reply == "reject" implies s.effects.get(reqOf(s, i).order) == 0)
  /// 处置表「失败过」：没产生效果的失败不能当最终结论回给对方。
  val noEffectFailureNotFinal = IDS.forall(i => s.procs.get(i).reply != "final-fail")
  /// R5、R6：回的结果是这个调用方、这份内容办出来的。
  val onlyOwnResult = IDS.forall(i => {
    val p = s.procs.get(i)
    (p.reply == "ok" and p.ph == "end" and p.got != "") implies
      (p.gotOwner == reqOf(s, i).caller and p.got == reqOf(s, i).content) })
  /// R4：不给半截结果。
  val wholeResultOnly = IDS.forall(i => {
    val p = s.procs.get(i)
    (p.reply == "ok" and p.ph == "end") implies p.got != "" })
  /// R5：同一个键下只有一种内容办出过结论（回滚掉的不算）。
  val oneContentPerKey = s.ran.forall(x => s.ran.forall(y => x.k == y.k implies x.content == y.content))
  /// R12：被当成「内容不同」拒掉的，事实上确实和原请求内容不同。
  val legitNotRefused = IDS.forall(i =>
    s.procs.get(i).reply == "mismatch" implies s.reqB.content != REQ_A.content)
  /// R15：不是当前持有者的结论写不进去。
  val staleCannotWrite = not(s.staleWrote)
  /// R7、R15：持有者死了的「在办」有放开的路。
  val noStuck = s.recs.keys().forall(k =>
    holderGone(s, s.recs.get(k)) and s.recs.get(k).st == "busy" implies RELEASE != "none")
  /// R14：没占到记录不办。
  val noBlindRun = not(s.blindRun)
  /// R9：结局不明的不自动重做。
  val unknownNotRedone = not(s.redidUnknown)

  val allRules = and { onceOnly, successMeansDone, rejectIsFinal, noEffectFailureNotFinal, onlyOwnResult,
    wholeResultOnly, oneContentPerKey, legitNotRefused, staleCannotWrite, noStuck, noBlindRun, unknownNotRedone }
}

// ───────────── 几种请求 ─────────────

module ReceiptRequests {
  pure val resend = { caller: "甲", num: "1", content: "100", trace: "t1", order: "甲单" }
  pure val newTrace = { caller: "甲", num: "1", content: "100", trace: "t2", order: "甲单" }
  pure val otherAmount = { caller: "甲", num: "1", content: "200", trace: "t1", order: "甲单" }
  pure val newNumber = { caller: "甲", num: "2", content: "100", trace: "t1", order: "甲单" }
  pure val otherCaller = { caller: "乙", num: "1", content: "100", trace: "t1", order: "乙单" }
  pure val ALL_OUT = Set("ok", "reject", "noeffect", "lost-done", "lost-not")
}

// ───────────── 几种落地方式（S54 认领和处置） ─────────────

// 好的：记录和业务同一事务（只改本库），进程可能死一次，之后还有第三次重发。
module S54_same_tx_ok {
  import ReceiptRequests.*
  import IdempotentReceipt(
    REQS_B = Set(resend, otherAmount, otherCaller, newTrace),
    USE_C = true,
    KEY_SCOPED = true,
    KEY_HAS_TRACE = false,
    FINGERPRINT = "content",
    ORDER = "claim-first",
    CLAIM_ATOMIC = true,
    REDO_ATOMIC = true,
    CONCLUDE_ATOMIC = true,
    SAME_TX = true,
    EXTERNAL = false,
    DOWNSTREAM_DEDUP = false,
    ON_BUSY = "reject-busy",
    ON_DONE = "replay",
    ON_FAILED = "redo",
    ON_UNKNOWN = "escalate",
    OUTCOMES = Set("ok", "reject", "noeffect"),
    REJECT_AS = "rejected",
    NOEFFECT_AS = "failed",
    UNKNOWN_AS = "unknown",
    RELEASE = "none",
    HOLDER_MAY_BE_ALIVE = false,
    RELEASE_BUMPS_GEN = true,
    FENCE = "with-business",
    GEN_SURVIVES_DELETE = true,
    CRASHES = 1,
    STORE_ERRORS = 0,
    ON_STORE_ERROR = "retry-later").*
}

// 好的：记录单独提交、要调外部；卡住的到点转结局不明，原来那个可能还活着，放开时代次加一。
module S54_separate_ok {
  import ReceiptRequests.*
  import IdempotentReceipt(
    REQS_B = Set(resend, otherAmount),
    USE_C = true,
    KEY_SCOPED = true,
    KEY_HAS_TRACE = false,
    FINGERPRINT = "content",
    ORDER = "claim-first",
    CLAIM_ATOMIC = true,
    REDO_ATOMIC = true,
    CONCLUDE_ATOMIC = true,
    SAME_TX = false,
    EXTERNAL = true,
    DOWNSTREAM_DEDUP = false,
    ON_BUSY = "reject-busy",
    ON_DONE = "replay",
    ON_FAILED = "redo",
    ON_UNKNOWN = "escalate",
    OUTCOMES = ALL_OUT,
    REJECT_AS = "rejected",
    NOEFFECT_AS = "failed",
    UNKNOWN_AS = "unknown",
    RELEASE = "to-unknown",
    HOLDER_MAY_BE_ALIVE = true,
    RELEASE_BUMPS_GEN = true,
    FENCE = "with-business",
    GEN_SURVIVES_DELETE = true,
    CRASHES = 1,
    STORE_ERRORS = 0,
    ON_STORE_ERROR = "retry-later").*
}

// 好的：自动接手，原来那个还活着；下游按同一个键去重，代次连业务写一起挡，删记录不清代次。
module S54_takeover_dedup_ok {
  import ReceiptRequests.*
  import IdempotentReceipt(
    REQS_B = Set(resend),
    USE_C = true,
    KEY_SCOPED = true,
    KEY_HAS_TRACE = false,
    FINGERPRINT = "content",
    ORDER = "claim-first",
    CLAIM_ATOMIC = true,
    REDO_ATOMIC = true,
    CONCLUDE_ATOMIC = true,
    SAME_TX = false,
    EXTERNAL = true,
    DOWNSTREAM_DEDUP = true,
    ON_BUSY = "reject-busy",
    ON_DONE = "replay",
    ON_FAILED = "redo",
    ON_UNKNOWN = "escalate",
    OUTCOMES = ALL_OUT,
    REJECT_AS = "rejected",
    NOEFFECT_AS = "delete",
    UNKNOWN_AS = "unknown",
    RELEASE = "takeover",
    HOLDER_MAY_BE_ALIVE = true,
    RELEASE_BUMPS_GEN = true,
    FENCE = "with-business",
    GEN_SURVIVES_DELETE = true,
    CRASHES = 1,
    STORE_ERRORS = 0,
    ON_STORE_ERROR = "retry-later").*
}

// 好的：先查下游再放开，而且确认原来那个已经停了才放。
module S54_release_checked_dead_ok {
  import ReceiptRequests.*
  import IdempotentReceipt(
    REQS_B = Set(resend),
    USE_C = true,
    KEY_SCOPED = true,
    KEY_HAS_TRACE = false,
    FINGERPRINT = "content",
    ORDER = "claim-first",
    CLAIM_ATOMIC = true,
    REDO_ATOMIC = true,
    CONCLUDE_ATOMIC = true,
    SAME_TX = false,
    EXTERNAL = true,
    DOWNSTREAM_DEDUP = false,
    ON_BUSY = "reject-busy",
    ON_DONE = "replay",
    ON_FAILED = "redo",
    ON_UNKNOWN = "escalate",
    OUTCOMES = ALL_OUT,
    REJECT_AS = "rejected",
    NOEFFECT_AS = "failed",
    UNKNOWN_AS = "unknown",
    RELEASE = "manual-checked",
    HOLDER_MAY_BE_ALIVE = false,
    RELEASE_BUMPS_GEN = true,
    FENCE = "with-business",
    GEN_SURVIVES_DELETE = true,
    CRASHES = 1,
    STORE_ERRORS = 0,
    ON_STORE_ERROR = "retry-later").*
}

// 同一事务里办理函数抛错、记录跟着回滚：和删记录一样，指纹没了，同键换内容照办。
module S54_same_tx_throw {
  import ReceiptRequests.*
  import IdempotentReceipt(
    REQS_B = Set(otherAmount),
    USE_C = false,
    KEY_SCOPED = true,
    KEY_HAS_TRACE = false,
    FINGERPRINT = "content",
    ORDER = "claim-first",
    CLAIM_ATOMIC = true,
    REDO_ATOMIC = true,
    CONCLUDE_ATOMIC = true,
    SAME_TX = true,
    EXTERNAL = false,
    DOWNSTREAM_DEDUP = false,
    ON_BUSY = "reject-busy",
    ON_DONE = "replay",
    ON_FAILED = "redo",
    ON_UNKNOWN = "escalate",
    OUTCOMES = Set("ok", "noeffect"),
    REJECT_AS = "rejected",
    NOEFFECT_AS = "delete",
    UNKNOWN_AS = "unknown",
    RELEASE = "none",
    HOLDER_MAY_BE_ALIVE = false,
    RELEASE_BUMPS_GEN = true,
    FENCE = "with-business",
    GEN_SURVIVES_DELETE = true,
    CRASHES = 0,
    STORE_ERRORS = 0,
    ON_STORE_ERROR = "retry-later").*
}

// 坏的：先查有没有，再另起一步插「在办」。
module S54_check_then_insert {
  import ReceiptRequests.*
  import IdempotentReceipt(
    REQS_B = Set(resend),
    USE_C = false,
    KEY_SCOPED = true,
    KEY_HAS_TRACE = false,
    FINGERPRINT = "content",
    ORDER = "claim-first",
    CLAIM_ATOMIC = false,
    REDO_ATOMIC = true,
    CONCLUDE_ATOMIC = true,
    SAME_TX = false,
    EXTERNAL = true,
    DOWNSTREAM_DEDUP = false,
    ON_BUSY = "reject-busy",
    ON_DONE = "replay",
    ON_FAILED = "redo",
    ON_UNKNOWN = "escalate",
    OUTCOMES = ALL_OUT,
    REJECT_AS = "rejected",
    NOEFFECT_AS = "failed",
    UNKNOWN_AS = "unknown",
    RELEASE = "to-unknown",
    HOLDER_MAY_BE_ALIVE = false,
    RELEASE_BUMPS_GEN = true,
    FENCE = "with-business",
    GEN_SURVIVES_DELETE = true,
    CRASHES = 0,
    STORE_ERRORS = 0,
    ON_STORE_ERROR = "retry-later").*
}

// 坏的：失败过的重做时，读到「失败」和改回「在办」分两步。
module S54_redo_two_step {
  import ReceiptRequests.*
  import IdempotentReceipt(
    REQS_B = Set(resend),
    USE_C = true,
    KEY_SCOPED = true,
    KEY_HAS_TRACE = false,
    FINGERPRINT = "content",
    ORDER = "claim-first",
    CLAIM_ATOMIC = true,
    REDO_ATOMIC = false,
    CONCLUDE_ATOMIC = true,
    SAME_TX = false,
    EXTERNAL = true,
    DOWNSTREAM_DEDUP = false,
    ON_BUSY = "reject-busy",
    ON_DONE = "replay",
    ON_FAILED = "redo",
    ON_UNKNOWN = "escalate",
    OUTCOMES = Set("ok", "noeffect"),
    REJECT_AS = "rejected",
    NOEFFECT_AS = "failed",
    UNKNOWN_AS = "unknown",
    RELEASE = "to-unknown",
    HOLDER_MAY_BE_ALIVE = false,
    RELEASE_BUMPS_GEN = true,
    FENCE = "with-business",
    GEN_SURVIVES_DELETE = true,
    CRASHES = 0,
    STORE_ERRORS = 0,
    ON_STORE_ERROR = "retry-later").*
}

// 坏的：先把状态改成已完成，结果另一步写。
module S54_half_result {
  import ReceiptRequests.*
  import IdempotentReceipt(
    REQS_B = Set(resend),
    USE_C = false,
    KEY_SCOPED = true,
    KEY_HAS_TRACE = false,
    FINGERPRINT = "content",
    ORDER = "claim-first",
    CLAIM_ATOMIC = true,
    REDO_ATOMIC = true,
    CONCLUDE_ATOMIC = false,
    SAME_TX = false,
    EXTERNAL = true,
    DOWNSTREAM_DEDUP = false,
    ON_BUSY = "reject-busy",
    ON_DONE = "replay",
    ON_FAILED = "redo",
    ON_UNKNOWN = "escalate",
    OUTCOMES = ALL_OUT,
    REJECT_AS = "rejected",
    NOEFFECT_AS = "failed",
    UNKNOWN_AS = "unknown",
    RELEASE = "to-unknown",
    HOLDER_MAY_BE_ALIVE = false,
    RELEASE_BUMPS_GEN = true,
    FENCE = "with-business",
    GEN_SURVIVES_DELETE = true,
    CRASHES = 0,
    STORE_ERRORS = 0,
    ON_STORE_ERROR = "retry-later").*
}

// 坏的：在办的重复照样调办理函数。
module S54_busy_execute {
  import ReceiptRequests.*
  import IdempotentReceipt(
    REQS_B = Set(resend),
    USE_C = false,
    KEY_SCOPED = true,
    KEY_HAS_TRACE = false,
    FINGERPRINT = "content",
    ORDER = "claim-first",
    CLAIM_ATOMIC = true,
    REDO_ATOMIC = true,
    CONCLUDE_ATOMIC = true,
    SAME_TX = false,
    EXTERNAL = true,
    DOWNSTREAM_DEDUP = false,
    ON_BUSY = "execute",
    ON_DONE = "replay",
    ON_FAILED = "redo",
    ON_UNKNOWN = "escalate",
    OUTCOMES = ALL_OUT,
    REJECT_AS = "rejected",
    NOEFFECT_AS = "failed",
    UNKNOWN_AS = "unknown",
    RELEASE = "to-unknown",
    HOLDER_MAY_BE_ALIVE = false,
    RELEASE_BUMPS_GEN = true,
    FENCE = "with-business",
    GEN_SURVIVES_DELETE = true,
    CRASHES = 0,
    STORE_ERRORS = 0,
    ON_STORE_ERROR = "retry-later").*
}

// 坏的：在办的重复回成功。
module S54_busy_success {
  import ReceiptRequests.*
  import IdempotentReceipt(
    REQS_B = Set(resend),
    USE_C = false,
    KEY_SCOPED = true,
    KEY_HAS_TRACE = false,
    FINGERPRINT = "content",
    ORDER = "claim-first",
    CLAIM_ATOMIC = true,
    REDO_ATOMIC = true,
    CONCLUDE_ATOMIC = true,
    SAME_TX = false,
    EXTERNAL = true,
    DOWNSTREAM_DEDUP = false,
    ON_BUSY = "success",
    ON_DONE = "replay",
    ON_FAILED = "redo",
    ON_UNKNOWN = "escalate",
    OUTCOMES = ALL_OUT,
    REJECT_AS = "rejected",
    NOEFFECT_AS = "failed",
    UNKNOWN_AS = "unknown",
    RELEASE = "to-unknown",
    HOLDER_MAY_BE_ALIVE = false,
    RELEASE_BUMPS_GEN = true,
    FENCE = "with-business",
    GEN_SURVIVES_DELETE = true,
    CRASHES = 0,
    STORE_ERRORS = 0,
    ON_STORE_ERROR = "retry-later").*
}

// 坏的：已完成的重做。
module S54_done_redo {
  import ReceiptRequests.*
  import IdempotentReceipt(
    REQS_B = Set(resend),
    USE_C = false,
    KEY_SCOPED = true,
    KEY_HAS_TRACE = false,
    FINGERPRINT = "content",
    ORDER = "claim-first",
    CLAIM_ATOMIC = true,
    REDO_ATOMIC = true,
    CONCLUDE_ATOMIC = true,
    SAME_TX = false,
    EXTERNAL = true,
    DOWNSTREAM_DEDUP = false,
    ON_BUSY = "reject-busy",
    ON_DONE = "redo",
    ON_FAILED = "redo",
    ON_UNKNOWN = "escalate",
    OUTCOMES = ALL_OUT,
    REJECT_AS = "rejected",
    NOEFFECT_AS = "failed",
    UNKNOWN_AS = "unknown",
    RELEASE = "to-unknown",
    HOLDER_MAY_BE_ALIVE = false,
    RELEASE_BUMPS_GEN = true,
    FENCE = "with-business",
    GEN_SURVIVES_DELETE = true,
    CRASHES = 0,
    STORE_ERRORS = 0,
    ON_STORE_ERROR = "retry-later").*
}

// 坏的：已完成这一格回「已办过」（对方认作成功），业务拒绝也落在这一格。
module S54_already_any {
  import ReceiptRequests.*
  import IdempotentReceipt(
    REQS_B = Set(resend),
    USE_C = false,
    KEY_SCOPED = true,
    KEY_HAS_TRACE = false,
    FINGERPRINT = "content",
    ORDER = "claim-first",
    CLAIM_ATOMIC = true,
    REDO_ATOMIC = true,
    CONCLUDE_ATOMIC = true,
    SAME_TX = false,
    EXTERNAL = true,
    DOWNSTREAM_DEDUP = false,
    ON_BUSY = "reject-busy",
    ON_DONE = "already-any",
    ON_FAILED = "redo",
    ON_UNKNOWN = "escalate",
    OUTCOMES = ALL_OUT,
    REJECT_AS = "rejected",
    NOEFFECT_AS = "failed",
    UNKNOWN_AS = "unknown",
    RELEASE = "to-unknown",
    HOLDER_MAY_BE_ALIVE = false,
    RELEASE_BUMPS_GEN = true,
    FENCE = "with-business",
    GEN_SURVIVES_DELETE = true,
    CRASHES = 0,
    STORE_ERRORS = 0,
    ON_STORE_ERROR = "retry-later").*
}

// 好的：回「已办过」，但记录里分得清成败，拒绝的照回拒绝。
module S54_already_ok_only_ok {
  import ReceiptRequests.*
  import IdempotentReceipt(
    REQS_B = Set(resend),
    USE_C = false,
    KEY_SCOPED = true,
    KEY_HAS_TRACE = false,
    FINGERPRINT = "content",
    ORDER = "claim-first",
    CLAIM_ATOMIC = true,
    REDO_ATOMIC = true,
    CONCLUDE_ATOMIC = true,
    SAME_TX = false,
    EXTERNAL = true,
    DOWNSTREAM_DEDUP = false,
    ON_BUSY = "reject-busy",
    ON_DONE = "already-ok-only",
    ON_FAILED = "redo",
    ON_UNKNOWN = "escalate",
    OUTCOMES = ALL_OUT,
    REJECT_AS = "rejected",
    NOEFFECT_AS = "failed",
    UNKNOWN_AS = "unknown",
    RELEASE = "to-unknown",
    HOLDER_MAY_BE_ALIVE = false,
    RELEASE_BUMPS_GEN = true,
    FENCE = "with-business",
    GEN_SURVIVES_DELETE = true,
    CRASHES = 0,
    STORE_ERRORS = 0,
    ON_STORE_ERROR = "retry-later").*
}

// 坏的：失败过的直接把上次的失败当结论回。
module S54_failed_replay {
  import ReceiptRequests.*
  import IdempotentReceipt(
    REQS_B = Set(resend),
    USE_C = false,
    KEY_SCOPED = true,
    KEY_HAS_TRACE = false,
    FINGERPRINT = "content",
    ORDER = "claim-first",
    CLAIM_ATOMIC = true,
    REDO_ATOMIC = true,
    CONCLUDE_ATOMIC = true,
    SAME_TX = false,
    EXTERNAL = true,
    DOWNSTREAM_DEDUP = false,
    ON_BUSY = "reject-busy",
    ON_DONE = "replay",
    ON_FAILED = "replay",
    ON_UNKNOWN = "escalate",
    OUTCOMES = ALL_OUT,
    REJECT_AS = "rejected",
    NOEFFECT_AS = "failed",
    UNKNOWN_AS = "unknown",
    RELEASE = "to-unknown",
    HOLDER_MAY_BE_ALIVE = false,
    RELEASE_BUMPS_GEN = true,
    FENCE = "with-business",
    GEN_SURVIVES_DELETE = true,
    CRASHES = 0,
    STORE_ERRORS = 0,
    ON_STORE_ERROR = "retry-later").*
}

// 坏的：结局不明的自动重做。
module S54_unknown_redo {
  import ReceiptRequests.*
  import IdempotentReceipt(
    REQS_B = Set(resend),
    USE_C = false,
    KEY_SCOPED = true,
    KEY_HAS_TRACE = false,
    FINGERPRINT = "content",
    ORDER = "claim-first",
    CLAIM_ATOMIC = true,
    REDO_ATOMIC = true,
    CONCLUDE_ATOMIC = true,
    SAME_TX = false,
    EXTERNAL = true,
    DOWNSTREAM_DEDUP = false,
    ON_BUSY = "reject-busy",
    ON_DONE = "replay",
    ON_FAILED = "redo",
    ON_UNKNOWN = "redo",
    OUTCOMES = ALL_OUT,
    REJECT_AS = "rejected",
    NOEFFECT_AS = "failed",
    UNKNOWN_AS = "unknown",
    RELEASE = "to-unknown",
    HOLDER_MAY_BE_ALIVE = false,
    RELEASE_BUMPS_GEN = true,
    FENCE = "with-business",
    GEN_SURVIVES_DELETE = true,
    CRASHES = 0,
    STORE_ERRORS = 0,
    ON_STORE_ERROR = "retry-later").*
}

// 坏的：结局不明的回成功。
module S54_unknown_success {
  import ReceiptRequests.*
  import IdempotentReceipt(
    REQS_B = Set(resend),
    USE_C = false,
    KEY_SCOPED = true,
    KEY_HAS_TRACE = false,
    FINGERPRINT = "content",
    ORDER = "claim-first",
    CLAIM_ATOMIC = true,
    REDO_ATOMIC = true,
    CONCLUDE_ATOMIC = true,
    SAME_TX = false,
    EXTERNAL = true,
    DOWNSTREAM_DEDUP = false,
    ON_BUSY = "reject-busy",
    ON_DONE = "replay",
    ON_FAILED = "redo",
    ON_UNKNOWN = "success",
    OUTCOMES = ALL_OUT,
    REJECT_AS = "rejected",
    NOEFFECT_AS = "failed",
    UNKNOWN_AS = "unknown",
    RELEASE = "to-unknown",
    HOLDER_MAY_BE_ALIVE = false,
    RELEASE_BUMPS_GEN = true,
    FENCE = "with-business",
    GEN_SURVIVES_DELETE = true,
    CRASHES = 0,
    STORE_ERRORS = 0,
    ON_STORE_ERROR = "retry-later").*
}

// 坏的：认不出的错按「没产生效果」记成失败。
module S54_unknown_as_failed {
  import ReceiptRequests.*
  import IdempotentReceipt(
    REQS_B = Set(resend),
    USE_C = false,
    KEY_SCOPED = true,
    KEY_HAS_TRACE = false,
    FINGERPRINT = "content",
    ORDER = "claim-first",
    CLAIM_ATOMIC = true,
    REDO_ATOMIC = true,
    CONCLUDE_ATOMIC = true,
    SAME_TX = false,
    EXTERNAL = true,
    DOWNSTREAM_DEDUP = false,
    ON_BUSY = "reject-busy",
    ON_DONE = "replay",
    ON_FAILED = "redo",
    ON_UNKNOWN = "escalate",
    OUTCOMES = ALL_OUT,
    REJECT_AS = "rejected",
    NOEFFECT_AS = "failed",
    UNKNOWN_AS = "failed",
    RELEASE = "to-unknown",
    HOLDER_MAY_BE_ALIVE = false,
    RELEASE_BUMPS_GEN = true,
    FENCE = "with-business",
    GEN_SURVIVES_DELETE = true,
    CRASHES = 0,
    STORE_ERRORS = 0,
    ON_STORE_ERROR = "retry-later").*
}

// 坏的：业务拒绝按没办过删掉记录，重发又办，这次成了。
module S54_reject_deleted {
  import ReceiptRequests.*
  import IdempotentReceipt(
    REQS_B = Set(resend),
    USE_C = false,
    KEY_SCOPED = true,
    KEY_HAS_TRACE = false,
    FINGERPRINT = "content",
    ORDER = "claim-first",
    CLAIM_ATOMIC = true,
    REDO_ATOMIC = true,
    CONCLUDE_ATOMIC = true,
    SAME_TX = false,
    EXTERNAL = true,
    DOWNSTREAM_DEDUP = false,
    ON_BUSY = "reject-busy",
    ON_DONE = "replay",
    ON_FAILED = "redo",
    ON_UNKNOWN = "escalate",
    OUTCOMES = ALL_OUT,
    REJECT_AS = "delete",
    NOEFFECT_AS = "failed",
    UNKNOWN_AS = "unknown",
    RELEASE = "to-unknown",
    HOLDER_MAY_BE_ALIVE = false,
    RELEASE_BUMPS_GEN = true,
    FENCE = "with-business",
    GEN_SURVIVES_DELETE = true,
    CRASHES = 0,
    STORE_ERRORS = 0,
    ON_STORE_ERROR = "retry-later").*
}

// 坏的（卡上 R8 允许的写法）：没产生效果就删记录，指纹跟着没了，同键换内容照办。
module S54_delete_loses_print {
  import ReceiptRequests.*
  import IdempotentReceipt(
    REQS_B = Set(otherAmount),
    USE_C = false,
    KEY_SCOPED = true,
    KEY_HAS_TRACE = false,
    FINGERPRINT = "content",
    ORDER = "claim-first",
    CLAIM_ATOMIC = true,
    REDO_ATOMIC = true,
    CONCLUDE_ATOMIC = true,
    SAME_TX = false,
    EXTERNAL = true,
    DOWNSTREAM_DEDUP = false,
    ON_BUSY = "reject-busy",
    ON_DONE = "replay",
    ON_FAILED = "redo",
    ON_UNKNOWN = "escalate",
    OUTCOMES = ALL_OUT,
    REJECT_AS = "rejected",
    NOEFFECT_AS = "delete",
    UNKNOWN_AS = "unknown",
    RELEASE = "to-unknown",
    HOLDER_MAY_BE_ALIVE = false,
    RELEASE_BUMPS_GEN = true,
    FENCE = "with-business",
    GEN_SURVIVES_DELETE = true,
    CRASHES = 0,
    STORE_ERRORS = 0,
    ON_STORE_ERROR = "retry-later").*
}

// 好的对照：记成可重做、指纹留着。
module S54_failed_keeps_print {
  import ReceiptRequests.*
  import IdempotentReceipt(
    REQS_B = Set(otherAmount),
    USE_C = false,
    KEY_SCOPED = true,
    KEY_HAS_TRACE = false,
    FINGERPRINT = "content",
    ORDER = "claim-first",
    CLAIM_ATOMIC = true,
    REDO_ATOMIC = true,
    CONCLUDE_ATOMIC = true,
    SAME_TX = false,
    EXTERNAL = true,
    DOWNSTREAM_DEDUP = false,
    ON_BUSY = "reject-busy",
    ON_DONE = "replay",
    ON_FAILED = "redo",
    ON_UNKNOWN = "escalate",
    OUTCOMES = ALL_OUT,
    REJECT_AS = "rejected",
    NOEFFECT_AS = "failed",
    UNKNOWN_AS = "unknown",
    RELEASE = "to-unknown",
    HOLDER_MAY_BE_ALIVE = false,
    RELEASE_BUMPS_GEN = true,
    FENCE = "with-business",
    GEN_SURVIVES_DELETE = true,
    CRASHES = 0,
    STORE_ERRORS = 0,
    ON_STORE_ERROR = "retry-later").*
}

// 坏的：不比指纹，换了金额的请求拿到上一次的结果。
module S54_no_fingerprint {
  import ReceiptRequests.*
  import IdempotentReceipt(
    REQS_B = Set(otherAmount),
    USE_C = false,
    KEY_SCOPED = true,
    KEY_HAS_TRACE = false,
    FINGERPRINT = "none",
    ORDER = "claim-first",
    CLAIM_ATOMIC = true,
    REDO_ATOMIC = true,
    CONCLUDE_ATOMIC = true,
    SAME_TX = false,
    EXTERNAL = true,
    DOWNSTREAM_DEDUP = false,
    ON_BUSY = "reject-busy",
    ON_DONE = "replay",
    ON_FAILED = "redo",
    ON_UNKNOWN = "escalate",
    OUTCOMES = ALL_OUT,
    REJECT_AS = "rejected",
    NOEFFECT_AS = "failed",
    UNKNOWN_AS = "unknown",
    RELEASE = "to-unknown",
    HOLDER_MAY_BE_ALIVE = false,
    RELEASE_BUMPS_GEN = true,
    FENCE = "with-business",
    GEN_SURVIVES_DELETE = true,
    CRASHES = 0,
    STORE_ERRORS = 0,
    ON_STORE_ERROR = "retry-later").*
}

// 坏的：键不带调用方，乙用同样的编号拿到甲的结果。
module S54_unscoped_key {
  import ReceiptRequests.*
  import IdempotentReceipt(
    REQS_B = Set(otherCaller),
    USE_C = false,
    KEY_SCOPED = false,
    KEY_HAS_TRACE = false,
    FINGERPRINT = "content",
    ORDER = "claim-first",
    CLAIM_ATOMIC = true,
    REDO_ATOMIC = true,
    CONCLUDE_ATOMIC = true,
    SAME_TX = false,
    EXTERNAL = true,
    DOWNSTREAM_DEDUP = false,
    ON_BUSY = "reject-busy",
    ON_DONE = "replay",
    ON_FAILED = "redo",
    ON_UNKNOWN = "escalate",
    OUTCOMES = ALL_OUT,
    REJECT_AS = "rejected",
    NOEFFECT_AS = "failed",
    UNKNOWN_AS = "unknown",
    RELEASE = "to-unknown",
    HOLDER_MAY_BE_ALIVE = false,
    RELEASE_BUMPS_GEN = true,
    FENCE = "with-business",
    GEN_SURVIVES_DELETE = true,
    CRASHES = 0,
    STORE_ERRORS = 0,
    ON_STORE_ERROR = "retry-later").*
}

// 坏的：追踪号进了指纹，正常重发被当成内容不同。
module S54_trace_in_print {
  import ReceiptRequests.*
  import IdempotentReceipt(
    REQS_B = Set(newTrace),
    USE_C = false,
    KEY_SCOPED = true,
    KEY_HAS_TRACE = false,
    FINGERPRINT = "with-trace",
    ORDER = "claim-first",
    CLAIM_ATOMIC = true,
    REDO_ATOMIC = true,
    CONCLUDE_ATOMIC = true,
    SAME_TX = false,
    EXTERNAL = true,
    DOWNSTREAM_DEDUP = false,
    ON_BUSY = "reject-busy",
    ON_DONE = "replay",
    ON_FAILED = "redo",
    ON_UNKNOWN = "escalate",
    OUTCOMES = ALL_OUT,
    REJECT_AS = "rejected",
    NOEFFECT_AS = "failed",
    UNKNOWN_AS = "unknown",
    RELEASE = "to-unknown",
    HOLDER_MAY_BE_ALIVE = false,
    RELEASE_BUMPS_GEN = true,
    FENCE = "with-business",
    GEN_SURVIVES_DELETE = true,
    CRASHES = 0,
    STORE_ERRORS = 0,
    ON_STORE_ERROR = "retry-later").*
}

// 坏的：追踪号进了键。
module S54_trace_in_key {
  import ReceiptRequests.*
  import IdempotentReceipt(
    REQS_B = Set(newTrace),
    USE_C = false,
    KEY_SCOPED = true,
    KEY_HAS_TRACE = true,
    FINGERPRINT = "content",
    ORDER = "claim-first",
    CLAIM_ATOMIC = true,
    REDO_ATOMIC = true,
    CONCLUDE_ATOMIC = true,
    SAME_TX = false,
    EXTERNAL = true,
    DOWNSTREAM_DEDUP = false,
    ON_BUSY = "reject-busy",
    ON_DONE = "replay",
    ON_FAILED = "redo",
    ON_UNKNOWN = "escalate",
    OUTCOMES = ALL_OUT,
    REJECT_AS = "rejected",
    NOEFFECT_AS = "failed",
    UNKNOWN_AS = "unknown",
    RELEASE = "to-unknown",
    HOLDER_MAY_BE_ALIVE = false,
    RELEASE_BUMPS_GEN = true,
    FENCE = "with-business",
    GEN_SURVIVES_DELETE = true,
    CRASHES = 0,
    STORE_ERRORS = 0,
    ON_STORE_ERROR = "retry-later").*
}

// 坏的：对方重发换了编号（R13 的约定没守住，受理方挡不住）。
module S54_new_number {
  import ReceiptRequests.*
  import IdempotentReceipt(
    REQS_B = Set(newNumber),
    USE_C = false,
    KEY_SCOPED = true,
    KEY_HAS_TRACE = false,
    FINGERPRINT = "content",
    ORDER = "claim-first",
    CLAIM_ATOMIC = true,
    REDO_ATOMIC = true,
    CONCLUDE_ATOMIC = true,
    SAME_TX = false,
    EXTERNAL = true,
    DOWNSTREAM_DEDUP = false,
    ON_BUSY = "reject-busy",
    ON_DONE = "replay",
    ON_FAILED = "redo",
    ON_UNKNOWN = "escalate",
    OUTCOMES = ALL_OUT,
    REJECT_AS = "rejected",
    NOEFFECT_AS = "failed",
    UNKNOWN_AS = "unknown",
    RELEASE = "to-unknown",
    HOLDER_MAY_BE_ALIVE = false,
    RELEASE_BUMPS_GEN = true,
    FENCE = "with-business",
    GEN_SURVIVES_DELETE = true,
    CRASHES = 0,
    STORE_ERRORS = 0,
    ON_STORE_ERROR = "retry-later").*
}

// 坏的：先登记后办，办之前进程没了，没有放开的路。
module S54_claim_then_die {
  import ReceiptRequests.*
  import IdempotentReceipt(
    REQS_B = Set(resend),
    USE_C = false,
    KEY_SCOPED = true,
    KEY_HAS_TRACE = false,
    FINGERPRINT = "content",
    ORDER = "claim-first",
    CLAIM_ATOMIC = true,
    REDO_ATOMIC = true,
    CONCLUDE_ATOMIC = true,
    SAME_TX = false,
    EXTERNAL = true,
    DOWNSTREAM_DEDUP = false,
    ON_BUSY = "reject-busy",
    ON_DONE = "replay",
    ON_FAILED = "redo",
    ON_UNKNOWN = "escalate",
    OUTCOMES = ALL_OUT,
    REJECT_AS = "rejected",
    NOEFFECT_AS = "failed",
    UNKNOWN_AS = "unknown",
    RELEASE = "none",
    HOLDER_MAY_BE_ALIVE = false,
    RELEASE_BUMPS_GEN = true,
    FENCE = "with-business",
    GEN_SURVIVES_DELETE = true,
    CRASHES = 1,
    STORE_ERRORS = 0,
    ON_STORE_ERROR = "retry-later").*
}

// 坏的：先办后登记，办完、登记前进程没了，重发又办一遍。
module S54_do_then_record {
  import ReceiptRequests.*
  import IdempotentReceipt(
    REQS_B = Set(resend),
    USE_C = false,
    KEY_SCOPED = true,
    KEY_HAS_TRACE = false,
    FINGERPRINT = "content",
    ORDER = "do-first",
    CLAIM_ATOMIC = true,
    REDO_ATOMIC = true,
    CONCLUDE_ATOMIC = true,
    SAME_TX = false,
    EXTERNAL = true,
    DOWNSTREAM_DEDUP = false,
    ON_BUSY = "reject-busy",
    ON_DONE = "replay",
    ON_FAILED = "redo",
    ON_UNKNOWN = "escalate",
    OUTCOMES = ALL_OUT,
    REJECT_AS = "rejected",
    NOEFFECT_AS = "failed",
    UNKNOWN_AS = "unknown",
    RELEASE = "none",
    HOLDER_MAY_BE_ALIVE = false,
    RELEASE_BUMPS_GEN = true,
    FENCE = "none",
    GEN_SURVIVES_DELETE = true,
    CRASHES = 1,
    STORE_ERRORS = 0,
    ON_STORE_ERROR = "retry-later").*
}

// 坏的：调了外部系统却当成同一事务，回滚撤不掉外面的效果。
module S54_external_same_tx {
  import ReceiptRequests.*
  import IdempotentReceipt(
    REQS_B = Set(resend),
    USE_C = false,
    KEY_SCOPED = true,
    KEY_HAS_TRACE = false,
    FINGERPRINT = "content",
    ORDER = "claim-first",
    CLAIM_ATOMIC = true,
    REDO_ATOMIC = true,
    CONCLUDE_ATOMIC = true,
    SAME_TX = true,
    EXTERNAL = true,
    DOWNSTREAM_DEDUP = false,
    ON_BUSY = "reject-busy",
    ON_DONE = "replay",
    ON_FAILED = "redo",
    ON_UNKNOWN = "escalate",
    OUTCOMES = ALL_OUT,
    REJECT_AS = "rejected",
    NOEFFECT_AS = "failed",
    UNKNOWN_AS = "unknown",
    RELEASE = "none",
    HOLDER_MAY_BE_ALIVE = false,
    RELEASE_BUMPS_GEN = true,
    FENCE = "with-business",
    GEN_SURVIVES_DELETE = true,
    CRASHES = 1,
    STORE_ERRORS = 0,
    ON_STORE_ERROR = "retry-later").*
}

// 坏的：记录库报错时放行。
module S54_store_down_run {
  import ReceiptRequests.*
  import IdempotentReceipt(
    REQS_B = Set(resend),
    USE_C = false,
    KEY_SCOPED = true,
    KEY_HAS_TRACE = false,
    FINGERPRINT = "content",
    ORDER = "claim-first",
    CLAIM_ATOMIC = true,
    REDO_ATOMIC = true,
    CONCLUDE_ATOMIC = true,
    SAME_TX = false,
    EXTERNAL = true,
    DOWNSTREAM_DEDUP = false,
    ON_BUSY = "reject-busy",
    ON_DONE = "replay",
    ON_FAILED = "redo",
    ON_UNKNOWN = "escalate",
    OUTCOMES = ALL_OUT,
    REJECT_AS = "rejected",
    NOEFFECT_AS = "failed",
    UNKNOWN_AS = "unknown",
    RELEASE = "to-unknown",
    HOLDER_MAY_BE_ALIVE = false,
    RELEASE_BUMPS_GEN = true,
    FENCE = "with-business",
    GEN_SURVIVES_DELETE = true,
    CRASHES = 0,
    STORE_ERRORS = 1,
    ON_STORE_ERROR = "run").*
}

// 坏的：照 Spring Batch 那样把卡住的改成「失败」，处置表里失败是重做。
module S54_release_to_failed {
  import ReceiptRequests.*
  import IdempotentReceipt(
    REQS_B = Set(resend),
    USE_C = false,
    KEY_SCOPED = true,
    KEY_HAS_TRACE = false,
    FINGERPRINT = "content",
    ORDER = "claim-first",
    CLAIM_ATOMIC = true,
    REDO_ATOMIC = true,
    CONCLUDE_ATOMIC = true,
    SAME_TX = false,
    EXTERNAL = true,
    DOWNSTREAM_DEDUP = false,
    ON_BUSY = "reject-busy",
    ON_DONE = "replay",
    ON_FAILED = "redo",
    ON_UNKNOWN = "escalate",
    OUTCOMES = ALL_OUT,
    REJECT_AS = "rejected",
    NOEFFECT_AS = "failed",
    UNKNOWN_AS = "unknown",
    RELEASE = "manual-failed",
    HOLDER_MAY_BE_ALIVE = false,
    RELEASE_BUMPS_GEN = true,
    FENCE = "with-business",
    GEN_SURVIVES_DELETE = true,
    CRASHES = 1,
    STORE_ERRORS = 0,
    ON_STORE_ERROR = "retry-later").*
}

// 坏的：先查了下游说没有就放开，可原来那个还活着、还没调出去。
module S54_release_checked_alive {
  import ReceiptRequests.*
  import IdempotentReceipt(
    REQS_B = Set(resend),
    USE_C = false,
    KEY_SCOPED = true,
    KEY_HAS_TRACE = false,
    FINGERPRINT = "content",
    ORDER = "claim-first",
    CLAIM_ATOMIC = true,
    REDO_ATOMIC = true,
    CONCLUDE_ATOMIC = true,
    SAME_TX = false,
    EXTERNAL = true,
    DOWNSTREAM_DEDUP = false,
    ON_BUSY = "reject-busy",
    ON_DONE = "replay",
    ON_FAILED = "redo",
    ON_UNKNOWN = "escalate",
    OUTCOMES = ALL_OUT,
    REJECT_AS = "rejected",
    NOEFFECT_AS = "failed",
    UNKNOWN_AS = "unknown",
    RELEASE = "manual-checked",
    HOLDER_MAY_BE_ALIVE = true,
    RELEASE_BUMPS_GEN = true,
    FENCE = "with-business",
    GEN_SURVIVES_DELETE = true,
    CRASHES = 0,
    STORE_ERRORS = 0,
    ON_STORE_ERROR = "retry-later").*
}

// 坏的：放开时不换代次（卡上只要求自动接手带代次），旧持有者迟到的结论照样写进去。
module S54_release_no_bump {
  import ReceiptRequests.*
  import IdempotentReceipt(
    REQS_B = Set(resend),
    USE_C = false,
    KEY_SCOPED = true,
    KEY_HAS_TRACE = false,
    FINGERPRINT = "content",
    ORDER = "claim-first",
    CLAIM_ATOMIC = true,
    REDO_ATOMIC = true,
    CONCLUDE_ATOMIC = true,
    SAME_TX = false,
    EXTERNAL = true,
    DOWNSTREAM_DEDUP = false,
    ON_BUSY = "reject-busy",
    ON_DONE = "replay",
    ON_FAILED = "redo",
    ON_UNKNOWN = "escalate",
    OUTCOMES = ALL_OUT,
    REJECT_AS = "rejected",
    NOEFFECT_AS = "failed",
    UNKNOWN_AS = "unknown",
    RELEASE = "to-unknown",
    HOLDER_MAY_BE_ALIVE = true,
    RELEASE_BUMPS_GEN = false,
    FENCE = "with-business",
    GEN_SURVIVES_DELETE = true,
    CRASHES = 0,
    STORE_ERRORS = 0,
    ON_STORE_ERROR = "retry-later").*
}

// 坏的：自动接手加代次核对，但下游不去重：旧的那个照样把钱扣出去。
module S54_takeover_external {
  import ReceiptRequests.*
  import IdempotentReceipt(
    REQS_B = Set(resend),
    USE_C = false,
    KEY_SCOPED = true,
    KEY_HAS_TRACE = false,
    FINGERPRINT = "content",
    ORDER = "claim-first",
    CLAIM_ATOMIC = true,
    REDO_ATOMIC = true,
    CONCLUDE_ATOMIC = true,
    SAME_TX = false,
    EXTERNAL = true,
    DOWNSTREAM_DEDUP = false,
    ON_BUSY = "reject-busy",
    ON_DONE = "replay",
    ON_FAILED = "redo",
    ON_UNKNOWN = "escalate",
    OUTCOMES = ALL_OUT,
    REJECT_AS = "rejected",
    NOEFFECT_AS = "failed",
    UNKNOWN_AS = "unknown",
    RELEASE = "takeover",
    HOLDER_MAY_BE_ALIVE = true,
    RELEASE_BUMPS_GEN = true,
    FENCE = "with-business",
    GEN_SURVIVES_DELETE = true,
    CRASHES = 0,
    STORE_ERRORS = 0,
    ON_STORE_ERROR = "retry-later").*
}

// 坏的：接手后写结论不核对代次。
module S54_takeover_no_fence {
  import ReceiptRequests.*
  import IdempotentReceipt(
    REQS_B = Set(resend),
    USE_C = false,
    KEY_SCOPED = true,
    KEY_HAS_TRACE = false,
    FINGERPRINT = "content",
    ORDER = "claim-first",
    CLAIM_ATOMIC = true,
    REDO_ATOMIC = true,
    CONCLUDE_ATOMIC = true,
    SAME_TX = false,
    EXTERNAL = true,
    DOWNSTREAM_DEDUP = true,
    ON_BUSY = "reject-busy",
    ON_DONE = "replay",
    ON_FAILED = "redo",
    ON_UNKNOWN = "escalate",
    OUTCOMES = ALL_OUT,
    REJECT_AS = "rejected",
    NOEFFECT_AS = "failed",
    UNKNOWN_AS = "unknown",
    RELEASE = "takeover",
    HOLDER_MAY_BE_ALIVE = true,
    RELEASE_BUMPS_GEN = true,
    FENCE = "none",
    GEN_SURVIVES_DELETE = true,
    CRASHES = 0,
    STORE_ERRORS = 0,
    ON_STORE_ERROR = "retry-later").*
}

// 坏的：代次只挡结论那一行，本库的业务写另外提交。
module S54_fence_record_only {
  import ReceiptRequests.*
  import IdempotentReceipt(
    REQS_B = Set(resend),
    USE_C = false,
    KEY_SCOPED = true,
    KEY_HAS_TRACE = false,
    FINGERPRINT = "content",
    ORDER = "claim-first",
    CLAIM_ATOMIC = true,
    REDO_ATOMIC = true,
    CONCLUDE_ATOMIC = true,
    SAME_TX = false,
    EXTERNAL = false,
    DOWNSTREAM_DEDUP = false,
    ON_BUSY = "reject-busy",
    ON_DONE = "replay",
    ON_FAILED = "redo",
    ON_UNKNOWN = "escalate",
    OUTCOMES = Set("ok"),
    REJECT_AS = "rejected",
    NOEFFECT_AS = "failed",
    UNKNOWN_AS = "unknown",
    RELEASE = "takeover",
    HOLDER_MAY_BE_ALIVE = true,
    RELEASE_BUMPS_GEN = true,
    FENCE = "record-only",
    GEN_SURVIVES_DELETE = true,
    CRASHES = 0,
    STORE_ERRORS = 0,
    ON_STORE_ERROR = "retry-later").*
}

// 好的对照：业务写和核对代次在同一事务，只改本库时接手是安全的。
module S54_fence_with_business_ok {
  import ReceiptRequests.*
  import IdempotentReceipt(
    REQS_B = Set(resend),
    USE_C = true,
    KEY_SCOPED = true,
    KEY_HAS_TRACE = false,
    FINGERPRINT = "content",
    ORDER = "claim-first",
    CLAIM_ATOMIC = true,
    REDO_ATOMIC = true,
    CONCLUDE_ATOMIC = true,
    SAME_TX = false,
    EXTERNAL = false,
    DOWNSTREAM_DEDUP = false,
    ON_BUSY = "reject-busy",
    ON_DONE = "replay",
    ON_FAILED = "redo",
    ON_UNKNOWN = "escalate",
    OUTCOMES = Set("ok", "reject", "noeffect"),
    REJECT_AS = "rejected",
    NOEFFECT_AS = "failed",
    UNKNOWN_AS = "unknown",
    RELEASE = "takeover",
    HOLDER_MAY_BE_ALIVE = true,
    RELEASE_BUMPS_GEN = true,
    FENCE = "with-business",
    GEN_SURVIVES_DELETE = true,
    CRASHES = 0,
    STORE_ERRORS = 0,
    ON_STORE_ERROR = "retry-later").*
}

// 坏的：删记录后代次从头数，停着的旧持有者对上了新记录的代次。
module S54_gen_reset {
  import ReceiptRequests.*
  import IdempotentReceipt(
    REQS_B = Set(resend),
    USE_C = true,
    KEY_SCOPED = true,
    KEY_HAS_TRACE = false,
    FINGERPRINT = "content",
    ORDER = "claim-first",
    CLAIM_ATOMIC = true,
    REDO_ATOMIC = true,
    CONCLUDE_ATOMIC = true,
    SAME_TX = false,
    EXTERNAL = true,
    DOWNSTREAM_DEDUP = true,
    ON_BUSY = "reject-busy",
    ON_DONE = "replay",
    ON_FAILED = "redo",
    ON_UNKNOWN = "escalate",
    OUTCOMES = Set("ok", "noeffect"),
    REJECT_AS = "rejected",
    NOEFFECT_AS = "delete",
    UNKNOWN_AS = "unknown",
    RELEASE = "takeover",
    HOLDER_MAY_BE_ALIVE = true,
    RELEASE_BUMPS_GEN = true,
    FENCE = "with-business",
    GEN_SURVIVES_DELETE = false,
    CRASHES = 0,
    STORE_ERRORS = 0,
    ON_STORE_ERROR = "retry-later").*
}

// ───────────── S54 保留期和过期判法 ─────────────
//
// 一件事、一个键。首次请求在时刻 0 到达并占到记录；之后某个时刻同一个请求又来一次
// （可能在对方的重发窗口里，也可能是很久以后的人工重放、队列积压）。清理任务什么时候跑不一定。
module ReceiptExpiry {

  const EXPIRY: str           // "none" / "first-sent" 首次发起时刻 / "watermark" 水位 / "long-key" 长期留键
  const RETENTION: int
  const RESEND_WINDOW: int    // 对方最晚一次重发距首次
  const SKEW: int             // 两边时钟偏差
  const ACCEPT: int           // 可接受窗口（按首次发起时刻判时）
  const HANDLE_TIME: int      // 首次最晚什么时候有结论
  const JUDGE_IN_CLAIM: bool  // 过期判断和占记录是不是一步
  const RESTAMP: bool         // 对方重发时换了「首次发起时刻」
  const WM_SAME_TX: bool      // 删记录和推水位是不是同一事务
  const WHOLE_DELETE: bool    // 长期留键时到期是不是把整条删了
  const LONG_REPLY: str       // 结果删掉后回什么："already" 一律已办过 / "by-state" 按记录的状态回
  const FIRST_OUTS: Set[str]  // 首次的结局："done" / "rejected" / "failed"（没产生效果）

  pure val MAX_CLOCK = 7

  type State = {
    now: int,
    ahead: int,               // 对方的钟比受理方快多少
    st: str,                  // "none" / "busy" / "done" / "rejected" / "failed"
    concl: int,
    hasRes: bool,
    wm: bool,                 // 水位已经推过这个编号
    wmLag: bool,              // 记录删了、水位还没推
    effects: int,
    ph: str,                  // 重发：idle / judged / end
    stamp: int,               // 重发带来的首次发起时刻
    reply: str,
    at: int,                  // 重发占记录（或被拒）那一刻
  }
  var s: State

  action init = {
    nondet ahead = Set(0 - SKEW, 0, SKEW).oneOf()
    s' = { now: 0, ahead: ahead, st: "busy", concl: 0, hasRes: false, wm: false, wmLag: false,
           effects: 0, ph: "idle", stamp: 0, reply: "", at: 0 }
  }

  action concludeFirst = {
    nondet out = FIRST_OUTS.oneOf()
    all {
      s.st == "busy", s.effects == 0, s.concl == 0, s.now <= HANDLE_TIME,
      s' = { ...s, st: out, concl: s.now, hasRes: true, effects: if (out == "done") 1 else 0 },
    }
  }

  pure def tooOld(st: State, stamp: int): bool =
    if (EXPIRY == "first-sent") stamp < st.now - ACCEPT or stamp > st.now + SKEW
    else if (EXPIRY == "watermark") st.st == "none" and st.wm
    else false

  pure def done(st: State, reply: str): State = { ...st, ph: "end", reply: reply, at: st.now }

  pure def claim(st: State): State =
    if (st.st == "none") done({ ...st, st: "busy", effects: st.effects + 1 }, "ran")
    else if (st.st == "busy") done(st, "busy")
    else if (st.st == "failed" and (st.hasRes or LONG_REPLY == "by-state"))
      done({ ...st, st: "busy", effects: st.effects + 1 }, "ran")
    else if (not(st.hasRes) and LONG_REPLY == "already") done(st, "already")
    else if (st.st == "rejected") done(st, "reject")
    else done(st, if (st.hasRes) "ok" else "already")

  action arrive = {
    val stamp = if (RESTAMP) s.now + s.ahead else s.ahead
    all {
      s.ph == "idle",
      s' = if (JUDGE_IN_CLAIM) (if (tooOld(s, stamp)) done(s, "too-old") else claim({ ...s, stamp: stamp }))
           else if (tooOld(s, stamp)) done(s, "too-old")
           else { ...s, ph: "judged", stamp: stamp },
    }
  }
  action claimLater = all { s.ph == "judged", s' = claim(s) }

  // 第 8 步：有结论的记录过了保留期才清
  action sweep = all {
    Set("done", "rejected", "failed").contains(s.st), s.now > s.concl + RETENTION,
    s' = if (EXPIRY == "long-key" and not(WHOLE_DELETE)) { ...s, hasRes: false }
         else if (EXPIRY != "watermark") { ...s, st: "none", hasRes: false }
         else if (WM_SAME_TX) { ...s, st: "none", hasRes: false, wm: true }
         else { ...s, st: "none", hasRes: false, wmLag: true },
  }
  action pushWm = all { s.wmLag, s' = { ...s, wm: true, wmLag: false } }

  action tick = all {
    s.now < MAX_CLOCK,
    s.st == "busy" and s.concl == 0 and s.effects == 0 implies s.now < HANDLE_TIME,
    s' = { ...s, now: s.now + 1 },
  }

  action step = any {
    concludeFirst, arrive, claimLater, sweep, pushWm, tick,
    all { s.now == MAX_CLOCK, s' = s },
  }

  /// R10、R11、R13：过期、清理之后同一件事不会又做一次。
  val expiredNotRedone = s.effects <= 1
  /// R11：回「已办过」的，事情真的做成过。
  val alreadyMeansDone = s.reply == "already" implies s.effects > 0
  /// 保留期和可接受窗口盖得住重发窗口：窗口内的重发不会被当成过期拒掉。
  val inWindowNotTooOld = s.reply == "too-old" implies s.at > RESEND_WINDOW
  /// 第 2 节「几个数之间要算得拢」前两条：启动时就能算。
  pure val wellFormed = and {
    EXPIRY != "long-key" implies RETENTION >= RESEND_WINDOW + SKEW,
    EXPIRY == "first-sent" implies (RESEND_WINDOW + SKEW <= ACCEPT and ACCEPT <= RETENTION - SKEW),
  }

  val allRules = and { expiredNotRedone, alreadyMeansDone, inWindowNotTooOld }
}

// ───────────── S54 记录满了 ─────────────
//
// 三个键，记录库最多放 CAPACITY 条。键没有清掉之前对方随时可能重发。
module ReceiptCapacity {

  const CAPACITY: int
  // 满了怎么办："refuse" 回稍后再来 / "evict-done" 挤掉有结论的 / "evict-busy" 挤掉在办的 /
  // "evict-to-mark" 挤掉有结论的、留一个记号（按窗口记结果）
  const WHEN_FULL: str
  const UNKNOWN_EXIT: bool    // 结局不明的经人工处理后能不能改成有结论

  pure val KEYS = Set(1, 2, 3)

  // "none" 没来过 / "busy" / "done" / "unknown" / "evicted" 保留期内被挤掉 / "gone" 挤掉但留了记号 /
  // "expired" 过了保留期清掉（对方已经不会再发）
  type State = { rec: int -> str, effects: int -> int, lostResult: bool }
  var s: State

  pure def held(st: State): int = KEYS.filter(k => Set("busy", "done", "unknown").contains(st.rec.get(k))).size()

  action init = s' = { rec: KEYS.mapBy(_k => "none"), effects: KEYS.mapBy(_k => 0), lostResult: false }

  pure def doRun(st: State, k: int): State =
    { ...st, rec: st.rec.set(k, "busy"), effects: st.effects.set(k, st.effects.get(k) + 1) }

  // 一个键的请求到达，可能是第一次，也可能是重发
  action arrive(k: int): bool = any {
    all { Set("none", "evicted").contains(s.rec.get(k)), s.effects.get(k) < 2, held(s) < CAPACITY,
      s' = doRun(s, k) },
    all { s.rec.get(k) == "gone", s' = { ...s, lostResult: true } },
    all {
      Set("none", "evicted").contains(s.rec.get(k)), s.effects.get(k) < 2, held(s) >= CAPACITY,
      WHEN_FULL != "refuse",
      nondet victim = KEYS.oneOf()
      all {
        if (WHEN_FULL == "evict-busy") s.rec.get(victim) == "busy" else s.rec.get(victim) == "done",
        val mark = if (WHEN_FULL == "evict-to-mark") "gone" else "evicted"
        s' = doRun({ ...s, rec: s.rec.set(victim, mark) }, k),
      },
    },
  }
  action finishOk(k: int): bool = all { s.rec.get(k) == "busy", s' = { ...s, rec: s.rec.set(k, "done") } }
  action finishLost(k: int): bool = all { s.rec.get(k) == "busy", s' = { ...s, rec: s.rec.set(k, "unknown") } }
  action resolve(k: int): bool = all { UNKNOWN_EXIT, s.rec.get(k) == "unknown",
    s' = { ...s, rec: s.rec.set(k, "done") } }
  action expire(k: int): bool = all { s.rec.get(k) == "done", s' = { ...s, rec: s.rec.set(k, "expired") } }

  action step = any {
    nondet k = KEYS.oneOf()
    any { arrive(k), finishOk(k), finishLost(k), resolve(k), expire(k) },
    s' = s,
  }

  /// R10、R14：记录满了不会导致同一个键做第二次。
  val fullNotRedone = KEYS.forall(k => s.effects.get(k) <= 1)
  /// R10 和「窗口装得下对方的在途数」：保留期内的重发拿得到结果。
  val resultKept = not(s.lostResult)
  /// 记录库不会被永远清不掉的记录占死。
  val notWedged = not(not(UNKNOWN_EXIT) and KEYS.filter(k => s.rec.get(k) == "unknown").size() >= CAPACITY)

  /// 第 2 节「容量装得下保留期里的量」：新键不会因为记录满了被挡回去。
  val newKeyTakenIn = not(held(s) >= CAPACITY and KEYS.exists(k => s.rec.get(k) == "none"))
  /// 启动时就能算：保留期里会有的键数就是这三个。
  pure val wellFormed = CAPACITY >= KEYS.size()

  val allRules = and { fullNotRedone, resultKept, notWedged }
}

// ───────────── S54 接手时限和等待时限 ─────────────
//
// 原来那一个在时刻 0 占到记录（记下的时刻可能偏早 SKEW），最多办 HANDLE 个时刻；
// 别的实例看「现在 − 记录时刻」超过接手时限就接过去。对方每 CALLER_TIMEOUT 个时刻重发一次，
// 撞上在办的连接最多等 WAIT 个时刻。
module ReceiptTimers {

  const HANDLE: int
  const HANDLE_ENFORCED: bool   // 办理时限到了是不是真的停得下来
  const TAKEOVER: int
  const SKEW: int
  const WAIT: int
  const CALLER_TIMEOUT: int

  pure val MAX_T = 7

  type State = { t: int, running: bool, taken: bool, effects: int, conns: Set[int] }
  var s: State

  action init = s' = { t: 0, running: true, taken: false, effects: 0, conns: Set() }

  action finishFirst = all { s.running, s' = { ...s, running: false, effects: s.effects + 1, conns: Set() } }
  action takeover = all {
    s.running, not(s.taken), s.t + SKEW >= TAKEOVER,
    s' = { ...s, taken: true, effects: s.effects + 1 },
  }
  action resend = all {
    s.running, s.t > 0, s.t % CALLER_TIMEOUT == 0, not(s.conns.contains(s.t)),
    s' = { ...s, conns: s.conns.union(Set(s.t)) },
  }
  action tick = all {
    s.t < MAX_T,
    HANDLE_ENFORCED and s.running implies s.t < HANDLE,
    s' = { ...s, t: s.t + 1, conns: s.conns.filter(a => s.t + 1 - a < WAIT) },
  }

  action step = any { finishFirst, takeover, resend, tick, all { s.t == MAX_T, s' = s } }

  /// R15：原来那一个还在办的时候不会被别人接过去又办一遍。
  val noOverlap = s.effects <= 1
  /// 等的时间短过对方的耐心：每个在等的连接都在对方超时前放掉。
  val answeredInTime = s.conns.forall(a => s.t - a < CALLER_TIMEOUT)
  /// 第 2 节「几个数之间要算得拢」第三、四条。
  pure val wellFormed = and { TAKEOVER > HANDLE + SKEW, WAIT < CALLER_TIMEOUT }

  val allRules = and { noOverlap, answeredInTime }
}

// 好的：首次发起时刻，判过期和占记录一步做完。3 + 1 ≤ 4 ≤ 5 − 1。
module S54_first_sent_ok {
  import ReceiptExpiry(
    EXPIRY = "first-sent",
    RETENTION = 5,
    RESEND_WINDOW = 3,
    SKEW = 1,
    ACCEPT = 4,
    HANDLE_TIME = 1,
    JUDGE_IN_CLAIM = true,
    RESTAMP = false,
    WM_SAME_TX = true,
    WHOLE_DELETE = false,
    LONG_REPLY = "by-state",
    FIRST_OUTS = Set("done", "rejected", "failed")).*
}

// 坏的（数和上面一样，满足卡上的式子）：第 2 步判过期、第 3 步占记录，中间记录被清掉。
module S54_first_sent_judge_apart {
  import ReceiptExpiry(
    EXPIRY = "first-sent",
    RETENTION = 5,
    RESEND_WINDOW = 3,
    SKEW = 1,
    ACCEPT = 4,
    HANDLE_TIME = 1,
    JUDGE_IN_CLAIM = false,
    RESTAMP = false,
    WM_SAME_TX = true,
    WHOLE_DELETE = false,
    LONG_REPLY = "by-state",
    FIRST_OUTS = Set("done", "rejected", "failed")).*
}

// 坏的：对方重发时换了首次发起时刻。
module S54_first_sent_restamp {
  import ReceiptExpiry(
    EXPIRY = "first-sent",
    RETENTION = 5,
    RESEND_WINDOW = 3,
    SKEW = 1,
    ACCEPT = 4,
    HANDLE_TIME = 1,
    JUDGE_IN_CLAIM = true,
    RESTAMP = true,
    WM_SAME_TX = true,
    WHOLE_DELETE = false,
    LONG_REPLY = "by-state",
    FIRST_OUTS = Set("done", "rejected", "failed")).*
}

// 坏的：可接受窗口比保留期长。
module S54_first_sent_wide {
  import ReceiptExpiry(
    EXPIRY = "first-sent",
    RETENTION = 5,
    RESEND_WINDOW = 3,
    SKEW = 1,
    ACCEPT = 6,
    HANDLE_TIME = 1,
    JUDGE_IN_CLAIM = true,
    RESTAMP = false,
    WM_SAME_TX = true,
    WHOLE_DELETE = false,
    LONG_REPLY = "by-state",
    FIRST_OUTS = Set("done", "rejected", "failed")).*
}

// 坏的：可接受窗口没给时钟偏差留量，窗口内的重发被拒。
module S54_first_sent_narrow {
  import ReceiptExpiry(
    EXPIRY = "first-sent",
    RETENTION = 5,
    RESEND_WINDOW = 3,
    SKEW = 1,
    ACCEPT = 3,
    HANDLE_TIME = 1,
    JUDGE_IN_CLAIM = true,
    RESTAMP = false,
    WM_SAME_TX = true,
    WHOLE_DELETE = false,
    LONG_REPLY = "by-state",
    FIRST_OUTS = Set("done", "rejected", "failed")).*
}

// 坏的：不判过期，保留期刚好盖住重发窗口：更晚到的（人工重放、队列积压）又做一遍。
module S54_no_expiry_judge {
  import ReceiptExpiry(
    EXPIRY = "none",
    RETENTION = 4,
    RESEND_WINDOW = 3,
    SKEW = 1,
    ACCEPT = 4,
    HANDLE_TIME = 1,
    JUDGE_IN_CLAIM = true,
    RESTAMP = false,
    WM_SAME_TX = true,
    WHOLE_DELETE = false,
    LONG_REPLY = "by-state",
    FIRST_OUTS = Set("done", "rejected", "failed")).*
}

// 保留期短于重发窗口，按首次发起时刻判且窗口跟着缩：不重做，但窗口内的重发被拒。
module S54_short_keep_first_sent {
  import ReceiptExpiry(
    EXPIRY = "first-sent",
    RETENTION = 2,
    RESEND_WINDOW = 3,
    SKEW = 1,
    ACCEPT = 1,
    HANDLE_TIME = 1,
    JUDGE_IN_CLAIM = true,
    RESTAMP = false,
    WM_SAME_TX = true,
    WHOLE_DELETE = false,
    LONG_REPLY = "by-state",
    FIRST_OUTS = Set("done", "rejected", "failed")).*
}

// 保留期短于重发窗口，记水位：不重做，但窗口内的重发只能被拒。
module S54_short_keep_watermark {
  import ReceiptExpiry(
    EXPIRY = "watermark",
    RETENTION = 1,
    RESEND_WINDOW = 3,
    SKEW = 1,
    ACCEPT = 4,
    HANDLE_TIME = 1,
    JUDGE_IN_CLAIM = true,
    RESTAMP = false,
    WM_SAME_TX = true,
    WHOLE_DELETE = false,
    LONG_REPLY = "by-state",
    FIRST_OUTS = Set("done", "rejected", "failed")).*
}

// 保留期短于重发窗口，长期留键：照样挡得住。
module S54_short_keep_long_key {
  import ReceiptExpiry(
    EXPIRY = "long-key",
    RETENTION = 1,
    RESEND_WINDOW = 3,
    SKEW = 1,
    ACCEPT = 4,
    HANDLE_TIME = 1,
    JUDGE_IN_CLAIM = true,
    RESTAMP = false,
    WM_SAME_TX = true,
    WHOLE_DELETE = false,
    LONG_REPLY = "by-state",
    FIRST_OUTS = Set("done", "rejected", "failed")).*
}

// 好的：水位，判水位和插记录一步，删记录和推水位同一事务。
module S54_watermark_ok {
  import ReceiptExpiry(
    EXPIRY = "watermark",
    RETENTION = 4,
    RESEND_WINDOW = 3,
    SKEW = 1,
    ACCEPT = 4,
    HANDLE_TIME = 1,
    JUDGE_IN_CLAIM = true,
    RESTAMP = false,
    WM_SAME_TX = true,
    WHOLE_DELETE = false,
    LONG_REPLY = "by-state",
    FIRST_OUTS = Set("done", "rejected", "failed")).*
}

// 坏的：判水位和插记录分两步。
module S54_watermark_unlocked {
  import ReceiptExpiry(
    EXPIRY = "watermark",
    RETENTION = 4,
    RESEND_WINDOW = 3,
    SKEW = 1,
    ACCEPT = 4,
    HANDLE_TIME = 1,
    JUDGE_IN_CLAIM = false,
    RESTAMP = false,
    WM_SAME_TX = true,
    WHOLE_DELETE = false,
    LONG_REPLY = "by-state",
    FIRST_OUTS = Set("done", "rejected", "failed")).*
}

// 坏的：先删记录，水位另一步推。
module S54_watermark_two_tx {
  import ReceiptExpiry(
    EXPIRY = "watermark",
    RETENTION = 4,
    RESEND_WINDOW = 3,
    SKEW = 1,
    ACCEPT = 4,
    HANDLE_TIME = 1,
    JUDGE_IN_CLAIM = true,
    RESTAMP = false,
    WM_SAME_TX = false,
    WHOLE_DELETE = false,
    LONG_REPLY = "by-state",
    FIRST_OUTS = Set("done", "rejected", "failed")).*
}

// 坏的（照卡上原话）：结果删掉后再来一律回「已办过」，当初是业务拒绝或没产生效果的失败也这么回。
module S54_long_key_already {
  import ReceiptExpiry(
    EXPIRY = "long-key",
    RETENTION = 4,
    RESEND_WINDOW = 3,
    SKEW = 1,
    ACCEPT = 4,
    HANDLE_TIME = 1,
    JUDGE_IN_CLAIM = true,
    RESTAMP = false,
    WM_SAME_TX = true,
    WHOLE_DELETE = false,
    LONG_REPLY = "already",
    FIRST_OUTS = Set("done", "rejected", "failed")).*
}

// 对照：首次一定是成功时，回「已办过」没问题。
module S54_long_key_done_only_ok {
  import ReceiptExpiry(
    EXPIRY = "long-key",
    RETENTION = 4,
    RESEND_WINDOW = 3,
    SKEW = 1,
    ACCEPT = 4,
    HANDLE_TIME = 1,
    JUDGE_IN_CLAIM = true,
    RESTAMP = false,
    WM_SAME_TX = true,
    WHOLE_DELETE = false,
    LONG_REPLY = "already",
    FIRST_OUTS = Set("done")).*
}

// 坏的：长期留键却把整条删了。
module S54_long_key_whole_delete {
  import ReceiptExpiry(
    EXPIRY = "long-key",
    RETENTION = 4,
    RESEND_WINDOW = 3,
    SKEW = 1,
    ACCEPT = 4,
    HANDLE_TIME = 1,
    JUDGE_IN_CLAIM = true,
    RESTAMP = false,
    WM_SAME_TX = true,
    WHOLE_DELETE = true,
    LONG_REPLY = "by-state",
    FIRST_OUTS = Set("done", "rejected", "failed")).*
}

// 好的：满了回稍后再来，结局不明的处理完能清。
module S54_full_refuse_ok {
  import ReceiptCapacity(
    CAPACITY = 2,
    WHEN_FULL = "refuse",
    UNKNOWN_EXIT = true).*
}

// 好的：容量装得下保留期里的键数。
module S54_capacity_enough_ok {
  import ReceiptCapacity(
    CAPACITY = 3,
    WHEN_FULL = "refuse",
    UNKNOWN_EXIT = true).*
}

// 坏的：挤掉保留期内有结论的。
module S54_evict_done {
  import ReceiptCapacity(
    CAPACITY = 2,
    WHEN_FULL = "evict-done",
    UNKNOWN_EXIT = true).*
}

// 坏的：挤掉在办的。
module S54_evict_busy {
  import ReceiptCapacity(
    CAPACITY = 2,
    WHEN_FULL = "evict-busy",
    UNKNOWN_EXIT = true).*
}

// 坏的：按窗口记结果，窗口 2、对方在途 3。
module S54_window_small {
  import ReceiptCapacity(
    CAPACITY = 2,
    WHEN_FULL = "evict-to-mark",
    UNKNOWN_EXIT = true).*
}

// 好的：窗口装得下在途数。
module S54_window_enough_ok {
  import ReceiptCapacity(
    CAPACITY = 3,
    WHEN_FULL = "evict-to-mark",
    UNKNOWN_EXIT = true).*
}

// 坏的（卡上没给结局不明的出口）：不明的占满记录库，以后什么都收不进来。
module S54_unknown_no_exit {
  import ReceiptCapacity(
    CAPACITY = 2,
    WHEN_FULL = "refuse",
    UNKNOWN_EXIT = false).*
}

// 好的：5 > 3 + 1，等 1 < 对方超时 2。
module S54_timers_ok {
  import ReceiptTimers(
    HANDLE = 3,
    HANDLE_ENFORCED = true,
    TAKEOVER = 5,
    SKEW = 1,
    WAIT = 1,
    CALLER_TIMEOUT = 2).*
}

// 坏的：接手时限只等于办理时限加偏差。
module S54_takeover_early {
  import ReceiptTimers(
    HANDLE = 3,
    HANDLE_ENFORCED = true,
    TAKEOVER = 4,
    SKEW = 1,
    WAIT = 1,
    CALLER_TIMEOUT = 2).*
}

// 坏的：式子算得拢，但办理时限到了停不下来（停顿、下游不返回）。
module S54_handle_unenforced {
  import ReceiptTimers(
    HANDLE = 3,
    HANDLE_ENFORCED = false,
    TAKEOVER = 5,
    SKEW = 1,
    WAIT = 1,
    CALLER_TIMEOUT = 2).*
}

// 坏的：等的时间长过对方单次超时。
module S54_wait_too_long {
  import ReceiptTimers(
    HANDLE = 6,
    HANDLE_ENFORCED = true,
    TAKEOVER = 8,
    SKEW = 1,
    WAIT = 4,
    CALLER_TIMEOUT = 2).*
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
// S42 一次性凭据
// @check S42_ok wellFormed ok static
// @check S42_ok allRules ok
// @check S42_seen_ok allRules ok
// @check S42_check_then_mark actedAtMostOnce violation
// @check S42_mark_before_verify invalidNeverMarks violation
// @check S42_mark_before_verify burnedMeansDone violation
// @check S42_no_binding_check onlyBoundActs violation
// @check S42_no_binding_check invalidNeverMarks violation
// @check S42_sweep_only_expiry notUsedAfterExpiry violation
// @check S42_early_sweep actedAtMostOnce violation
// @check S42_early_sweep_issued actedAtMostOnce ok
// @check S42_sweep_mid_claim actedAtMostOnce violation
// @check S42_crash_burned burnedMeansDone violation
// @check S42_crash_reissue allRules ok
// @check S42_per_node_store actedAtMostOnce violation
// @check S42_reject_only revokedAfterReplay violation
// @check S42_revoke_issued_only revokedAfterReplay violation
// @check S42_bad_no_ttl wellFormed violation static
// @check S42_bad_no_binding wellFormed violation static
// S54 幂等受理：认领、处置表、提交和放开
// @check S54_same_tx_ok allRules ok
// @check S54_separate_ok allRules ok
// @check S54_takeover_dedup_ok allRules ok
// @check S54_release_checked_dead_ok allRules ok
// @check S54_same_tx_throw oneContentPerKey violation
// @check S54_same_tx_throw onceOnly ok
// @check S54_check_then_insert onceOnly violation
// @check S54_redo_two_step onceOnly violation
// @check S54_half_result wholeResultOnly violation
// @check S54_busy_execute onceOnly violation
// @check S54_busy_success successMeansDone violation
// @check S54_busy_success onceOnly ok
// @check S54_done_redo onceOnly violation
// @check S54_already_any successMeansDone violation
// @check S54_already_ok_only_ok allRules ok
// @check S54_failed_replay noEffectFailureNotFinal violation
// @check S54_failed_replay onceOnly ok
// @check S54_unknown_redo unknownNotRedone violation
// @check S54_unknown_redo onceOnly violation
// @check S54_unknown_success successMeansDone violation
// @check S54_unknown_as_failed onceOnly violation
// @check S54_reject_deleted rejectIsFinal violation
// @check S54_delete_loses_print oneContentPerKey violation
// @check S54_delete_loses_print onceOnly ok
// @check S54_failed_keeps_print oneContentPerKey ok
// @check S54_failed_keeps_print allRules ok
// @check S54_no_fingerprint onlyOwnResult violation
// @check S54_unscoped_key onlyOwnResult violation
// @check S54_trace_in_print legitNotRefused violation
// @check S54_trace_in_key onceOnly violation
// @check S54_new_number onceOnly violation
// @check S54_claim_then_die noStuck violation
// @check S54_claim_then_die onceOnly ok
// @check S54_do_then_record onceOnly violation
// @check S54_external_same_tx onceOnly violation
// @check S54_store_down_run noBlindRun violation
// @check S54_store_down_run onceOnly violation
// @check S54_release_to_failed onceOnly violation
// @check S54_release_checked_alive onceOnly violation
// @check S54_release_no_bump staleCannotWrite violation
// @check S54_takeover_external onceOnly violation
// @check S54_takeover_external staleCannotWrite ok
// @check S54_takeover_no_fence staleCannotWrite violation
// @check S54_fence_record_only onceOnly violation
// @check S54_fence_record_only staleCannotWrite ok
// @check S54_fence_with_business_ok allRules ok
// @check S54_gen_reset staleCannotWrite violation
// S54 保留期、容量、时限
// @check S54_first_sent_ok wellFormed ok static
// @check S54_first_sent_ok allRules ok
// @check S54_first_sent_judge_apart wellFormed ok static
// @check S54_first_sent_judge_apart expiredNotRedone violation
// @check S54_first_sent_restamp expiredNotRedone violation
// @check S54_first_sent_wide wellFormed violation static
// @check S54_first_sent_wide expiredNotRedone violation
// @check S54_first_sent_narrow wellFormed violation static
// @check S54_first_sent_narrow inWindowNotTooOld violation
// @check S54_first_sent_narrow expiredNotRedone ok
// @check S54_no_expiry_judge wellFormed ok static
// @check S54_no_expiry_judge expiredNotRedone violation
// @check S54_short_keep_first_sent wellFormed violation static
// @check S54_short_keep_first_sent expiredNotRedone ok
// @check S54_short_keep_first_sent inWindowNotTooOld violation
// @check S54_short_keep_watermark wellFormed violation static
// @check S54_short_keep_watermark expiredNotRedone ok
// @check S54_short_keep_watermark inWindowNotTooOld violation
// @check S54_short_keep_long_key allRules ok
// @check S54_watermark_ok wellFormed ok static
// @check S54_watermark_ok allRules ok
// @check S54_watermark_unlocked expiredNotRedone violation
// @check S54_watermark_two_tx expiredNotRedone violation
// @check S54_long_key_already alreadyMeansDone violation
// @check S54_long_key_already expiredNotRedone ok
// @check S54_long_key_done_only_ok allRules ok
// @check S54_long_key_whole_delete expiredNotRedone violation
// @check S54_full_refuse_ok allRules ok
// @check S54_full_refuse_ok wellFormed violation static
// @check S54_full_refuse_ok newKeyTakenIn violation
// @check S54_capacity_enough_ok wellFormed ok static
// @check S54_capacity_enough_ok newKeyTakenIn ok
// @check S54_capacity_enough_ok allRules ok
// @check S54_evict_done fullNotRedone violation
// @check S54_evict_busy fullNotRedone violation
// @check S54_window_small resultKept violation
// @check S54_window_small fullNotRedone ok
// @check S54_window_enough_ok allRules ok
// @check S54_unknown_no_exit notWedged violation
// @check S54_unknown_no_exit fullNotRedone ok
// @check S54_timers_ok wellFormed ok static
// @check S54_timers_ok allRules ok
// @check S54_takeover_early wellFormed violation static
// @check S54_takeover_early noOverlap violation
// @check S54_handle_unenforced wellFormed ok static
// @check S54_handle_unenforced noOverlap violation
// @check S54_wait_too_long wellFormed violation static
// @check S54_wait_too_long answeredInTime violation
