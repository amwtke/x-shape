// -*- mode: Bluespec; -*-
// 构形 X14「上下文契约」的形式化描述。只有一个变体 S31 上下文契约，但它要管的
// 落地问题有好几类不同的毛病，所以拆成两个模块：
//   ContextContract  场合声明 + 入口检查：事务、锁前置、锁禁止、提交后才能调、
//                     嵌套回调的场合要正确恢复
//   LockOrdering     两个参与者按相反顺序拿两把锁会不会卡死
//
// 这份文件和任何编程语言、框架、存储都无关。它说的是：
//   1. 业务要填什么（每个函数声明「我要求调用者处在什么场合」，见 DECLS）；
//   2. 框架按什么固定流程走（进入场合、离开场合、调用函数，见「框架：固定的流程」）；
//   3. 检查放在哪一层（只写文档、调用那一刻检查、靠调用表静态检查），
//      以及场合本身（进事务、拿锁、进提交后回调）有没有被正确维护；
//   4. 无论怎么选，哪些话必须一直成立（见「规则」）。
//
// 怎么跑见同目录 README.md。

module ContextContract {

  // ───────────── 业务填的：每个函数要求调用者处在什么场合（扩展点的声明） ─────────────

  // 场合三个维度：是否在事务里、持有哪些锁。
  type Context = { inTx: bool, locks: Set[str] }

  // 一个函数的声明。三选一的 needsInTx 对应规格卡「上下文种类」那一行：
  //   "require" 必须在事务里调用（比如状态机迁移、记账）
  //   "forbid"  必须不在事务里调用（比如调渠道、发通知——等事务提交之后再调）
  //   "any"     不要求
  // needsLocks：调用前必须已经拿到这些锁（比如已经占了订单的坑）。
  // forbidLocks：调用时不许持有这些锁（我会再去拿别的锁，或者会等很久，持锁调我容易互相等死）。
  // sideEffect：这次调用会不会在外部世界留下真实痕迹（真的发了通知、真的调了渠道）。
  type Decl = {
    name: str, needsInTx: str, needsLocks: Set[str], forbidLocks: Set[str], sideEffect: bool,
  }
  const DECLS: List[Decl]

  // 调用表：谁调谁，以及调用方是不是「等自己的事务提交之后」才调（deferred）。
  // 这张表只用来做启动时就能查的静态检查，不参与下面的真实执行。
  type CallEdge = { caller: str, callee: str, deferred: bool }
  const CALLS: List[CallEdge]

  // ───────────── 落地时要定的事 ─────────────

  // 调用的那一刻，框架是不是真的去核对声明、不满足就立刻报错（运行期检查）。
  // 为假时，声明只写在文档/注解里，调用照样发生，不满足也不会被拦下。
  const RUNTIME_CHECK: bool

  // 进入、离开「事务提交后的回调」时，框架有没有正确保存和恢复外层的场合。
  // 为假时，离开回调后场合可能停留在回调内部最后的样子，不会恢复成外层本该是的样子。
  const ENGINE_TRACKS_CONTEXT: bool

  // ───────────── 一次具体场景：一串动作（相当于一条调用轨迹） ─────────────

  // op 取值：
  //   "enterTx" / "commit" / "rollback"   进出事务
  //   "acquire" / "release"               拿锁、还锁（arg 是锁名）
  //   "enterPostCommit" / "exitPostCommit" 进出「事务提交后」的回调
  //   "call"                              调用一个函数（arg 是函数名）
  type Step = { op: str, arg: str }
  const PLAN: List[Step]

  // ───────────── 状态 ─────────────

  // 一次调用留下的记录：调用那一刻的场合是什么样、按声明算「合不合规」、有没有被当场拦下。
  type CallRec = { fn: str, ctxInTx: bool, locksHeld: Set[str], ok: bool, blocked: bool }

  type State = {
    pc: int,                 // 走到 PLAN 的第几步
    ctx: Context,             // 当前场合
    ctxStack: List[Context],  // 进入「提交后回调」时压栈保存的外层场合
    world: Set[str],          // 外部世界真实发生过的事（有副作用的函数名）
    calls: List[CallRec],     // 调用流水
    txOutcome: str,           // 最近一次事务的结局："pending" | "committed" | "rolledback"
    restoreBroken: bool,      // 有没有哪一次离开回调时，场合没有被正确恢复
    done: bool,
  }

  var s: State

  // ───────────── 小工具 ─────────────

  pure def declOf(name: str): Decl = DECLS.select(d => d.name == name).head()

  // 一次调用合不合声明：场合（事务）、前置锁、禁止锁三件事都要满足。
  pure def satisfies(d: Decl, c: Context): bool = and {
    d.needsInTx == "any" or (d.needsInTx == "require" and c.inTx) or (d.needsInTx == "forbid" and not(c.inTx)),
    d.needsLocks.subseteq(c.locks),
    d.forbidLocks.intersect(c.locks) == Set(),
  }

  // 步骤表自己合不合规，启动时就能查：
  //   每个函数的 needsInTx 必须是三选一之一；名字不重复；
  //   一个函数不能同时要求又禁止同一把锁；
  //   调用表上的直接调用（没有等提交之后）两端的事务要求不能互相矛盾。
  pure def needsInTxOf(name: str): str = declOf(name).needsInTx
  pure def compatible(a: str, b: str): bool = not(a == "require" and b == "forbid") and not(a == "forbid" and b == "require")
  pure val wellFormed = and {
    DECLS.indices().forall(i => Set("require", "forbid", "any").contains(DECLS[i].needsInTx)),
    DECLS.indices().forall(i => DECLS[i].needsLocks.intersect(DECLS[i].forbidLocks) == Set()),
    DECLS.indices().forall(i => DECLS.indices().forall(j => i != j implies DECLS[i].name != DECLS[j].name)),
    CALLS.indices().forall(i => not(CALLS[i].deferred) implies compatible(needsInTxOf(CALLS[i].caller), needsInTxOf(CALLS[i].callee))),
  }

  // ───────────── 框架：固定的流程 ─────────────

  action init = s' = {
    pc: 0, ctx: { inTx: false, locks: Set() }, ctxStack: [], world: Set(), calls: [],
    txOutcome: "pending", restoreBroken: false, done: false,
  }

  // 按 PLAN 里的这一步，推进状态。这是唯一改状态的地方：进出事务、拿锁还锁、
  // 进出「提交后回调」、调用一个函数。
  pure def applyStep(s: State, st: Step): State =
    if (st.op == "enterTx") { ...s, ctx: { ...s.ctx, inTx: true }, pc: s.pc + 1 }
    else if (st.op == "commit") { ...s, ctx: { ...s.ctx, inTx: false }, txOutcome: "committed", pc: s.pc + 1 }
    else if (st.op == "rollback") { ...s, ctx: { ...s.ctx, inTx: false }, txOutcome: "rolledback", pc: s.pc + 1 }
    else if (st.op == "acquire") { ...s, ctx: { ...s.ctx, locks: s.ctx.locks.union(Set(st.arg)) }, pc: s.pc + 1 }
    else if (st.op == "release") { ...s, ctx: { ...s.ctx, locks: s.ctx.locks.exclude(Set(st.arg)) }, pc: s.pc + 1 }
    else if (st.op == "enterPostCommit") { ...s, ctxStack: s.ctxStack.append(s.ctx), pc: s.pc + 1 }
    else if (st.op == "exitPostCommit") {
      // 离开「提交后回调」：好的框架把场合恢复成进入回调前的样子（snap）；
      // 坏的框架什么都不做，场合就停在回调里最后变成的样子，可能是错的。
      pure val n = s.ctxStack.length()
      pure val snap = s.ctxStack[n - 1]
      pure val restored = if (ENGINE_TRACKS_CONTEXT) snap else s.ctx
      { ...s, ctx: restored, ctxStack: s.ctxStack.slice(0, n - 1),
        restoreBroken: s.restoreBroken or not(restored == snap), pc: s.pc + 1 }
    }
    else {
      // 调用一个函数：先核对声明在不在场合下；RUNTIME_CHECK 为真时，不满足就当场拦下
      // （不产生副作用、这一趟到此为止），否则调用照常发生，不满足也带着错往下走。
      pure val d = declOf(st.arg)
      pure val ok = satisfies(d, s.ctx)
      pure val blocked = RUNTIME_CHECK and not(ok)
      pure val rec = { fn: st.arg, ctxInTx: s.ctx.inTx, locksHeld: s.ctx.locks, ok: ok, blocked: blocked }
      { ...s, calls: s.calls.append(rec),
        world: if (blocked or not(d.sideEffect)) s.world else s.world.union(Set(st.arg)),
        pc: if (blocked) PLAN.length() else s.pc + 1 }
    }

  action step = any {
    all { not(s.done), s.pc < PLAN.length(), s' = applyStep(s, PLAN[s.pc]) },
    all { s.done or s.pc >= PLAN.length(), s' = { ...s, done: true } },
  }

  // ───────────── 规则：必须一直成立的话 ─────────────

  /// 规则一：必须不在事务里才能调的函数，如果调用那一刻其实在事务里、这次调用真的
  /// 放行了，它留下的外部痕迹不该出现——这是结算模块那个真实教训：渠道调用没拦住，
  /// 事务回滚了，钱已经出去了。
  val noEffectInForbiddenCtx = s.calls.indices().forall(i =>
    (declOf(s.calls[i].fn).needsInTx == "forbid" and declOf(s.calls[i].fn).sideEffect and s.calls[i].ctxInTx)
      implies not(s.world.contains(s.calls[i].fn)))

  /// 规则二：必须在事务里才能调的函数，只要真的被放行执行了（没被拦下），
  /// 那一刻就确实在事务里；被拦下的不算，因为它压根没发生。
  val requiredInTxHonored = s.calls.indices().forall(i =>
    (declOf(s.calls[i].fn).needsInTx == "require" and not(s.calls[i].blocked)) implies s.calls[i].ctxInTx)

  /// 规则三：声明了前置锁的函数，只要真的被放行执行了，调用那一刻前置锁确实都在手上。
  val lockPrereqHonored = s.calls.indices().forall(i =>
    not(s.calls[i].blocked) implies declOf(s.calls[i].fn).needsLocks.subseteq(s.calls[i].locksHeld))

  /// 规则四：声明了禁止锁的函数，只要真的被放行执行了，调用那一刻手上没有那些锁。
  val forbidLocksHonored = s.calls.indices().forall(i =>
    not(s.calls[i].blocked) implies declOf(s.calls[i].fn).forbidLocks.intersect(s.calls[i].locksHeld) == Set())

  /// 规则五：只写文档不检查，违反声明的调用会带着错往下走；加了运行期检查，
  /// 每一次违反声明的调用都在那一刻被当场拦下，不会有「不合规但没人管」的调用。
  val noSilentViolation = s.calls.indices().forall(i => not(s.calls[i].ok) implies s.calls[i].blocked)

  /// 规则六：离开「事务提交后回调」时，场合必须正确恢复成进入回调之前的样子，
  /// 嵌套再深也一样——这是试做里「提交后回调里再发事件，框架误以为还在旧事务里」的教训。
  val contextRestoredOnLeave = not(s.restoreBroken)

  val allRules = and {
    noEffectInForbiddenCtx, requiredInTxHonored, lockPrereqHonored,
    forbidLocksHonored, noSilentViolation, contextRestoredOnLeave,
  }
}

// ───────────── 业务填的几个函数：支付场景 ─────────────

module PayDecls {
  pure val decls = [
    { name: "审批通过", needsInTx: "require", needsLocks: Set(), forbidLocks: Set(), sideEffect: false },
    { name: "记账",     needsInTx: "require", needsLocks: Set(), forbidLocks: Set(), sideEffect: false },
    { name: "调渠道",   needsInTx: "forbid",  needsLocks: Set(), forbidLocks: Set("订单锁"), sideEffect: true },
    { name: "发通知",   needsInTx: "forbid",  needsLocks: Set(), forbidLocks: Set(), sideEffect: true },
    { name: "改余额",   needsInTx: "any",     needsLocks: Set("订单锁"), forbidLocks: Set(), sideEffect: true },
  ]
  // 退款模块的写法：等审批那笔事务提交之后，再调渠道。
  pure val callsGood = [ { caller: "审批通过", callee: "调渠道", deferred: true } ]
  // 结算模块的写法：审批通过之后，在同一笔事务里直接调渠道。两端的事务要求矛盾，
  // 调用表上静态就能查出来。
  pure val callsBad = [ { caller: "审批通过", callee: "调渠道", deferred: false } ]
}

// ───────────── 场景一组：「提交之后才能调」被在事务里调了（结算模块的真实教训） ─────────────

// 好：退款模块的写法——先记账，提交，进提交后回调，再调渠道。
module Good_deferred_doc {
  import PayDecls.*
  import ContextContract(DECLS = decls, CALLS = callsGood,
    PLAN = [ { op: "enterTx", arg: "" }, { op: "call", arg: "记账" }, { op: "commit", arg: "" },
             { op: "enterPostCommit", arg: "" }, { op: "call", arg: "调渠道" }, { op: "exitPostCommit", arg: "" } ],
    RUNTIME_CHECK = false, ENGINE_TRACKS_CONTEXT = true).*
}

// 坏：结算模块的写法——记账之后，在同一笔事务里直接调渠道，事务后来回滚，
// 只写了文档、没有运行期检查，调用照样发生、钱已经出去了。
module Bad_settle_doc_only {
  import PayDecls.*
  import ContextContract(DECLS = decls, CALLS = callsBad,
    PLAN = [ { op: "enterTx", arg: "" }, { op: "call", arg: "记账" }, { op: "call", arg: "调渠道" },
             { op: "rollback", arg: "" } ],
    RUNTIME_CHECK = false, ENGINE_TRACKS_CONTEXT = true).*
}

// 同一个坏写法，但加了运行期检查：调渠道那一刻框架发现还在事务里，当场拦下，
// 不会带着错往下走，钱没有出去。
module Bad_settle_runtime_checked {
  import PayDecls.*
  import ContextContract(DECLS = decls, CALLS = callsBad,
    PLAN = [ { op: "enterTx", arg: "" }, { op: "call", arg: "记账" }, { op: "call", arg: "调渠道" },
             { op: "rollback", arg: "" } ],
    RUNTIME_CHECK = true, ENGINE_TRACKS_CONTEXT = true).*
}

// ───────────── 场景二组：「必须在事务里调」被在事务外调了（每步各自提交，半截状态） ─────────────

// 坏：记账必须在事务里调，这里压根没开事务就调了，只写了文档没有运行期检查。
module Required_in_tx_doc_only {
  import PayDecls.*
  import ContextContract(DECLS = decls, CALLS = [],
    PLAN = [ { op: "call", arg: "记账" } ],
    RUNTIME_CHECK = false, ENGINE_TRACKS_CONTEXT = true).*
}

// 同一个坏调用，加了运行期检查：当场拦下，不会留下一笔没有事务保护的半截记账。
module Required_in_tx_runtime_checked {
  import PayDecls.*
  import ContextContract(DECLS = decls, CALLS = [],
    PLAN = [ { op: "call", arg: "记账" } ],
    RUNTIME_CHECK = true, ENGINE_TRACKS_CONTEXT = true).*
}

// ───────────── 场景三组：调用前必须已经拿到的锁，没拿就调了（两个请求同时改） ─────────────

// 坏：改余额要求调用前已经拿到订单锁，这里没拿就调了，只写文档没有检查。
module Lock_prereq_missing_doc {
  import PayDecls.*
  import ContextContract(DECLS = decls, CALLS = [],
    PLAN = [ { op: "call", arg: "改余额" } ],
    RUNTIME_CHECK = false, ENGINE_TRACKS_CONTEXT = true).*
}

// 同一个坏调用，加了运行期检查：没拿到锁就当场拦下。
module Lock_prereq_missing_runtime {
  import PayDecls.*
  import ContextContract(DECLS = decls, CALLS = [],
    PLAN = [ { op: "call", arg: "改余额" } ],
    RUNTIME_CHECK = true, ENGINE_TRACKS_CONTEXT = true).*
}

// ───────────── 场景四组：持锁时调用了不许在持锁时调的函数（我会再去等别的） ─────────────

// 坏：调渠道声明「持订单锁时不许调我」，这里偏偏在持着订单锁时调了，只写文档。
module Forbid_lock_doc {
  import PayDecls.*
  import ContextContract(DECLS = decls, CALLS = [],
    PLAN = [ { op: "acquire", arg: "订单锁" }, { op: "call", arg: "调渠道" } ],
    RUNTIME_CHECK = false, ENGINE_TRACKS_CONTEXT = true).*
}

// 同一个坏调用，加了运行期检查：持着不该持的锁调用，当场拦下。
module Forbid_lock_runtime {
  import PayDecls.*
  import ContextContract(DECLS = decls, CALLS = [],
    PLAN = [ { op: "acquire", arg: "订单锁" }, { op: "call", arg: "调渠道" } ],
    RUNTIME_CHECK = true, ENGINE_TRACKS_CONTEXT = true).*
}

// ───────────── 场景五组：提交后回调里又开了新事务，离开回调时场合要恢复 ─────────────
// 事务提交，进入「提交后回调」，回调里又开了一笔新事务但忘了显式收尾，
// 离开回调时，框架应当把场合恢复成「不在事务里」（进入回调前的样子），
// 不能让回调内部的事务状态漏到外面。

// 坏：框架不维护场合，离开回调后场合停在回调内部最后的样子（还在事务里），
// 调渠道那一刻被错误地当成「在事务里」，而且因为没有运行期检查，调用照样发生。
module Restore_bad_engine_doc_only {
  import PayDecls.*
  import ContextContract(DECLS = decls, CALLS = [],
    PLAN = [ { op: "commit", arg: "" }, { op: "enterPostCommit", arg: "" }, { op: "enterTx", arg: "" },
             { op: "exitPostCommit", arg: "" }, { op: "call", arg: "调渠道" } ],
    RUNTIME_CHECK = false, ENGINE_TRACKS_CONTEXT = false).*
}

// 同样不维护场合，但加了运行期检查：调渠道那一刻被（错误地）当场拦下——
// 说明运行期检查能挡住这一次的坏后果，但挡不住场合本身没被正确恢复这件事。
module Restore_bad_engine_runtime_checked {
  import PayDecls.*
  import ContextContract(DECLS = decls, CALLS = [],
    PLAN = [ { op: "commit", arg: "" }, { op: "enterPostCommit", arg: "" }, { op: "enterTx", arg: "" },
             { op: "exitPostCommit", arg: "" }, { op: "call", arg: "调渠道" } ],
    RUNTIME_CHECK = true, ENGINE_TRACKS_CONTEXT = false).*
}

// 好：框架正确维护场合，离开回调后恢复成「不在事务里」，调渠道正常通过。
module Restore_good_engine {
  import PayDecls.*
  import ContextContract(DECLS = decls, CALLS = [],
    PLAN = [ { op: "commit", arg: "" }, { op: "enterPostCommit", arg: "" }, { op: "enterTx", arg: "" },
             { op: "exitPostCommit", arg: "" }, { op: "call", arg: "调渠道" } ],
    RUNTIME_CHECK = false, ENGINE_TRACKS_CONTEXT = true).*
}

// ═════════════════════════════════════════════════════════════════════════════
// 模块二：锁的顺序。两个函数各自按自己的顺序去拿两把锁，顺序相反就会卡死。
// 「声明拿锁顺序」本身就是一种上下文契约（调我之前/调我的时候锁要怎样），
// 而「两边顺序是否一致」在调用表上就能静态查出来，不用等它真的卡死。
// ═════════════════════════════════════════════════════════════════════════════

module LockOrdering {

  // 业务填的：两个参与者各自声明，自己会按什么顺序去拿这两把锁。
  const ORDER_P1: List[str]
  const ORDER_P2: List[str]

  type State = {
    heldBy: str -> str,      // 锁名 -> 占有者（"" 表示没人占）
    p1pos: int, p2pos: int,  // 各自按自己声明的顺序，已经拿到了几把
    p1Waiting: str, p2Waiting: str,  // 正在等哪把锁（"" 表示没在等）
  }
  var s: State

  action init = s' = {
    heldBy: Map("A" -> "", "B" -> ""), p1pos: 0, p2pos: 0, p1Waiting: "", p2Waiting: "",
  }

  // 两个参与者各走一步：轮到的那把锁空着或者自己已经占着，就拿下接着走；
  // 被对方占着，就记下自己在等它，原地不动。
  action p1Step = all {
    s.p1pos < ORDER_P1.length(),
    val target = ORDER_P1[s.p1pos]
    val owner = s.heldBy.get(target)
    s' = if (owner == "" or owner == "p1")
           { ...s, heldBy: s.heldBy.set(target, "p1"), p1pos: s.p1pos + 1, p1Waiting: "" }
         else
           { ...s, p1Waiting: target },
  }
  action p2Step = all {
    s.p2pos < ORDER_P2.length(),
    val target = ORDER_P2[s.p2pos]
    val owner = s.heldBy.get(target)
    s' = if (owner == "" or owner == "p2")
           { ...s, heldBy: s.heldBy.set(target, "p2"), p2pos: s.p2pos + 1, p2Waiting: "" }
         else
           { ...s, p2Waiting: target },
  }

  action step = any {
    p1Step, p2Step,
    all { s.p1pos >= ORDER_P1.length() and s.p2pos >= ORDER_P2.length(), s' = s },
  }

  // 卡死：两边都还没走完，并且都在等对方手里的那把锁。
  val deadlocked = and {
    s.p1pos < ORDER_P1.length(), s.p2pos < ORDER_P2.length(),
    s.p1Waiting != "", s.p2Waiting != "",
  }

  /// 规则：不会出现两边互相等死的状态。
  val noDeadlock = not(deadlocked)
  val allRules = noDeadlock

  // 两份顺序表自己合不合规，启动时就能查：一边说 A 在 B 前面，另一边说 B 在 A 前面，
  // 就是声明矛盾——这正是会卡死的那种组合，不用等它真的卡死。
  pure def conflicts(o1: List[str], o2: List[str]): bool =
    o1.indices().exists(i => o1.indices().exists(j => i < j and
      o2.indices().exists(a => o2.indices().exists(b => a < b and o2[a] == o1[j] and o2[b] == o1[i]))))
  pure val wellFormed = not(conflicts(ORDER_P1, ORDER_P2))
}

// 好：两边按同样的顺序拿锁，不会卡死。
module LO_same_order {
  import LockOrdering(ORDER_P1 = ["A", "B"], ORDER_P2 = ["A", "B"]).*
}

// 坏：两边按相反的顺序拿锁。声明表上就能看出矛盾（静态查出来），
// 真要穷举走一遍也确实能找到两边互相等死的状态。
module LO_opposite_order {
  import LockOrdering(ORDER_P1 = ["A", "B"], ORDER_P2 = ["B", "A"]).*
}

// ───────────── 检查清单：check.py 读这些行，逐条跑并和预期比对 ─────────────
// @check Good_deferred_doc allRules ok
// @check Good_deferred_doc wellFormed ok static
// @check Bad_settle_doc_only wellFormed violation static
// @check Bad_settle_doc_only noEffectInForbiddenCtx violation
// @check Bad_settle_doc_only noSilentViolation violation
// @check Bad_settle_runtime_checked wellFormed violation static
// @check Bad_settle_runtime_checked noEffectInForbiddenCtx ok
// @check Bad_settle_runtime_checked noSilentViolation ok
// @check Required_in_tx_doc_only requiredInTxHonored violation
// @check Required_in_tx_doc_only noSilentViolation violation
// @check Required_in_tx_runtime_checked requiredInTxHonored ok
// @check Required_in_tx_runtime_checked noSilentViolation ok
// @check Lock_prereq_missing_doc lockPrereqHonored violation
// @check Lock_prereq_missing_doc noSilentViolation violation
// @check Lock_prereq_missing_runtime lockPrereqHonored ok
// @check Lock_prereq_missing_runtime noSilentViolation ok
// @check Forbid_lock_doc forbidLocksHonored violation
// @check Forbid_lock_doc noSilentViolation violation
// @check Forbid_lock_runtime forbidLocksHonored ok
// @check Forbid_lock_runtime noSilentViolation ok
// @check Restore_bad_engine_doc_only contextRestoredOnLeave violation
// @check Restore_bad_engine_doc_only noEffectInForbiddenCtx violation
// @check Restore_bad_engine_runtime_checked contextRestoredOnLeave violation
// @check Restore_bad_engine_runtime_checked noEffectInForbiddenCtx ok
// @check Restore_good_engine allRules ok
// @check LO_same_order allRules ok
// @check LO_same_order wellFormed ok static
// @check LO_opposite_order wellFormed violation static
// @check LO_opposite_order noDeadlock violation
