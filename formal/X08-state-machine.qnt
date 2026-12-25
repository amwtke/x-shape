// -*- mode: Bluespec; -*-
// 构形 X08「状态机」的形式化描述。两个变体：
//   P02 状态机（没有规格卡，依据是 shapes/examples/P02-statemachine.md 和
//     shapes/X08-state-machine.md 里的「写错了谁来拦」表）
//   S42 一次性凭据（依据是 shapes/S42-one-time-credential.md），在文件后半段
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
