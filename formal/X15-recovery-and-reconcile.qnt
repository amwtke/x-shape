// -*- mode: Bluespec; -*-
// 构形 X15「恢复与对账」的形式化描述。三个变体各一个模块：
//   IntentLogReplay        S33 意图日志与重放（动手前记意图、做完记完成，重启后按类型重放）
//   DirtyMarkRedo           S34 待办标记与重做（动手前留记号、做完擦掉，重启后统一重做）
//   DesiredStateReconcile   S35 期望状态对账（只存期望，回来和现状一比，差什么补什么）
//
// 这份文件和任何编程语言、框架、存储都无关。它说的是同一件事的三种答法：
// 「进程做到一半没了，回来怎么知道还差什么、怎么补」。
//
// 和 X05 步骤链与撤销的关系：X05 管进程还活着时失败了怎么往回退，进度记在内存里就够。
// 这里管进程本身没了，靠的是重启后还在的痕迹。X05 的 StepChain 里「落盘、先记后做」
// 那部分，和这里的 S33 其实是同一件事——那是进程活着时的步骤编排顺带需要扛重启，
// 这里是把「扛重启」单独当成构形来写。细节见本目录的 X15-recovery-and-reconcile.md。
//
// 怎么跑见同目录 README.md。

module IntentLogReplay {

  // ───────────── 业务填的：操作类型表（扩展点） ─────────────

  // 每种操作一行。idempotent 表示业务是否真的按规格卡 R5/R9 的要求，
  // 把执行函数写成了「重复调用效果不变」（比如带上由意图编号派生的幂等键）。
  // 这是业务应该遵守的假设，这里特意允许它被业务填错，好让检查器指出后果。
  type OpDecl = { name: str, idempotent: bool }

  const OPS: List[OpDecl]

  // 每种操作类型是否登记了重放函数（对应 R4：没登记的类型不能静默跳过）。
  // 按 OPS 的下标对应。
  const HAS_REPLAY: List[bool]

  // ───────────── 落地时要定的事 ─────────────

  // 记意图和真正动手的先后：
  //   "intent-first"  先把意图落盘，确认落盘后再去做（卡上要求的做法）
  //   "effect-first"  先做，做完才落一条记录（意图和完成记录合在一起写）
  const JOURNAL: str

  // 进程中途没了，最多考虑几次（0 表示不考虑）。
  const CRASHES: int

  // 日志里出现没登记重放函数的操作类型时，框架是不是选择静默跳过（而不是拒绝启动）。
  // 卡上 R4 要求选 false；这里允许选 true，好让检查器指出后果。
  const SILENT_SKIP_UNKNOWN: bool

  // ───────────── 对扩展点的假设 ─────────────

  // 这里只假设：执行函数的入参、是否幂等，由 OPS 表直接声明（idempotent 字段），
  // 不额外建模超时或失败——那是 X07 重试与升级管的事。

  // ───────────── 状态 ─────────────

  // 框架调用扩展点的一次记录。kind 取：
  //   "intent"  写意图
  //   "do"      第一次执行（框架认为这个操作还没开始过）
  //   "replay"  重启后发现有意图没完成，调重放函数
  //   "done"    写完成记录
  //   "crash"   进程在这里没了一次
  // alreadyApplied 记录这次调用发生时，这个操作的外部效果是不是已经在世界上真实发生过。
  type Call = { kind: str, step: int, alreadyApplied: bool }

  type State = {
    next: int,            // 框架在内存里记的：接下来该处理第几个操作
    sub: str,             // "ready" | "await-do" | "await-replay" | "await-done"
    mode: str,            // "Forward" | "Finished" | "Stuck"
    jIntent: Set[int],    // 落盘的意图记录
    jDone: Set[int],      // 落盘的完成记录
    exec: List[bool],     // 外部世界里这个操作的效果有没有真的发生过（不随进程没了而丢）
    duplicated: List[bool], // 外部效果有没有被不该有地做了两次
    calls: List[Call],
    crashesLeft: int,
  }

  var s: State

  pure val N = OPS.length()
  pure def isIdempotent(i: int): bool = OPS[i].idempotent
  pure def hasReplay(i: int): bool = HAS_REPLAY[i]

  pure def setAt(xs: List[bool], i: int, v: bool): List[bool] =
    range(0, xs.length()).foldl([], (acc, k) => acc.append(if (k == i) v else xs[k]))

  // 步骤表自己合不合规，启动时就能查：操作类型表和重放登记表长度要对得上。
  pure val wellFormed = HAS_REPLAY.length() == N

  // ───────────── 框架：固定的流程 ─────────────

  action init = s' = {
    next: 0, sub: "ready", mode: "Forward",
    jIntent: Set(), jDone: Set(),
    exec: range(0, N).foldl([], (acc, _i) => acc.append(false)),
    duplicated: range(0, N).foldl([], (acc, _i) => acc.append(false)),
    calls: [], crashesLeft: CRASHES,
  }

  // 先记意图（只有 intent-first 才有这一步），确认落盘才进入下一步。
  pure def writeIntent(st: State): State = {
    val i = st.next
    { ...st, jIntent: st.jIntent.union(Set(i)), sub: "await-do" }
  }

  // 真正调用一次执行函数。kind 是 "do"（框架认为头一次做）还是 "replay"
  // （框架认为是重启后接着做），由调用方（下面的动作）指定。
  pure def callOp(st: State, kind: str): State = {
    val i = st.next
    val already = st.exec[i]
    val exec2 = setAt(st.exec, i, true)
    // 没有幂等：已经发生过的效果，再调一次就是多做了一遍。
    val dup2 = if (already and not(isIdempotent(i))) setAt(st.duplicated, i, true) else st.duplicated
    { ...st, exec: exec2, duplicated: dup2,
      calls: st.calls.append({ kind: kind, step: i, alreadyApplied: already }),
      sub: "await-done" }
  }

  // 写完成记录；effect-first 的「意图」和「完成」是同一次写入。
  pure def recordDone(st: State): State = {
    val i = st.next
    val next2 = i + 1
    { ...st, jIntent: st.jIntent.union(Set(i)), jDone: st.jDone.union(Set(i)),
      next: next2, sub: "ready",
      mode: if (next2 >= N) "Finished" else "Forward",
      calls: st.calls.append({ kind: "done", step: i, alreadyApplied: true }) }
  }

  // 进程没了，再起来：内存里的 next/sub 全丢，只剩落盘的 jIntent、jDone 和外部世界的 exec。
  // 从头找第一个还没完成的操作，按它的情况决定下一步怎么走。
  pure def crashAndRecover(st: State): State = {
    val calls2 = st.calls.append({ kind: "crash", step: -1, alreadyApplied: false })
    val base = { ...st, calls: calls2, crashesLeft: st.crashesLeft - 1 }
    val pending = range(0, N).select(i => not(st.jDone.contains(i)))
    if (pending.length() == 0)
      { ...base, mode: "Finished", next: N, sub: "ready" }
    else {
      val i = pending[0]
      if (st.jIntent.contains(i))
        // 有意图没完成：按操作类型找重放函数
        if (hasReplay(i))
          { ...base, mode: "Forward", next: i, sub: "await-replay" }
        else if (SILENT_SKIP_UNKNOWN)
          // 错误的落地：日志里有没登记重放函数的类型，框架假装它做完了
          { ...base, mode: "Forward", next: i + 1, jDone: st.jDone.union(Set(i)) }
        else
          // 正确的落地：拒绝启动，不静默跳过
          { ...base, mode: "Stuck", next: i, sub: "ready" }
      else
        // 没有意图记录：框架认为这个操作还没开始过
        { ...base, mode: "Forward", next: i, sub: "ready" }
    }
  }

  action step = any {
    all { JOURNAL == "intent-first", s.mode == "Forward", s.next < N, s.sub == "ready",
          s' = writeIntent(s) },
    all { JOURNAL == "intent-first", s.mode == "Forward", s.next < N, s.sub == "await-do",
          s' = callOp(s, "do") },
    all { s.mode == "Forward", s.next < N, s.sub == "await-replay",
          s' = callOp(s, "replay") },
    all { JOURNAL == "effect-first", s.mode == "Forward", s.next < N, s.sub == "ready",
          s' = callOp(s, "do") },
    all { s.mode == "Forward", s.next < N, s.sub == "await-done",
          s' = recordDone(s) },
    all { s.crashesLeft > 0, s.mode == "Forward", s' = crashAndRecover(s) },
    all { s.mode == "Finished" or s.mode == "Stuck", s' = s },
  }

  // ───────────── 规则：必须一直成立的话 ─────────────

  /// 规则一：对应卡上 R1「先写意图，落盘后才动手」。
  /// 写成：框架从没把一个操作当「头一次做」（kind="do"）去调用，而它其实已经在
  /// 外部世界发生过效果。effect-first 先做后记，没法分清「真的没做过」和
  /// 「做过但记录没写上」，就会把已经发生过的操作当头一次重做一遍。
  val doOnlyWhenFresh = s.calls.indices().forall(k =>
    s.calls[k].kind == "do" implies not(s.calls[k].alreadyApplied))

  /// 规则二：对应卡上 R5、R9：重放必须可以重复执行，外部调用要带幂等键。
  /// 这是本构形最要紧的一条：一旦进度落盘、进程可能重启，这条就不是可选项。
  val noDuplicateEffect = 0.to(N - 1).forall(i => not(s.duplicated[i]))

  /// 规则三：对应卡上 R4 的前半句：有意图没完成的操作，最终都会被做完、记完成。
  val allOpsEventuallyDone = (s.mode == "Finished") implies
    0.to(N - 1).forall(i => s.jDone.contains(i) and s.exec[i])

  /// 规则四：对应卡上 R4 的后半句：写完成记录的操作，必须是真的做过的，
  /// 不能因为「类型没登记重放函数」就假装它做完了（静默跳过）。
  val doneImpliesExecuted = 0.to(N - 1).forall(i => s.jDone.contains(i) implies s.exec[i])

  val allRules = and { doOnlyWhenFresh, noDuplicateEffect, allOpsEventuallyDone, doneImpliesExecuted }

  // ───────────── 探针：写重放函数的人能不能这样假设？ ─────────────

  /// 探针：「我这个操作的重放函数，重启后最多被调一次。」
  /// 只要允许的进程崩溃次数够多，这条假设会被推翻——重放途中又崩一次，
  /// 回来还会再调一次重放。这说明重放函数必须能被反复调用，不能只扛一次。
  val replayAtMostOnce = 0.to(N - 1).forall(i =>
    s.calls.select(c => c.kind == "replay" and c.step == i).length() <= 1)
}

// ───────────── 一组具体的操作类型表：下单 ─────────────

module PayOps {
  // 好的：每种操作都老老实实带了幂等键，重放多少次都安全。
  pure val goodOps = [
    { name: "扣库存", idempotent: true },
    { name: "建订单", idempotent: true },
  ]
  // 坏的：调渠道扣款没有带幂等键（业务没守住 R5/R9 的假设）。
  pure val riskyOps = [
    { name: "扣库存",   idempotent: true },
    { name: "调渠道扣款", idempotent: false },
  ]
}

// ───────────── 几种落地方式，各查一遍 ─────────────

// 好：先记后做，每种操作都幂等，两种类型都登记了重放函数。
module S33_good {
  import PayOps.*
  import IntentLogReplay(OPS = goodOps, HAS_REPLAY = [true, true],
    JOURNAL = "intent-first", CRASHES = 2, SILENT_SKIP_UNKNOWN = false).*
}
// 好：完全不考虑进程重启（对照组）。
module S33_no_crash {
  import PayOps.*
  import IntentLogReplay(OPS = goodOps, HAS_REPLAY = [true, true],
    JOURNAL = "intent-first", CRASHES = 0, SILENT_SKIP_UNKNOWN = false).*
}
// 坏：先做后记（效果先于记录），R1 被破坏。
module S33_effect_first {
  import PayOps.*
  import IntentLogReplay(OPS = goodOps, HAS_REPLAY = [true, true],
    JOURNAL = "effect-first", CRASHES = 2, SILENT_SKIP_UNKNOWN = false).*
}
// 坏：调渠道扣款没带幂等键，重放把它多扣了一次。
module S33_not_idempotent {
  import PayOps.*
  import IntentLogReplay(OPS = riskyOps, HAS_REPLAY = [true, true],
    JOURNAL = "intent-first", CRASHES = 2, SILENT_SKIP_UNKNOWN = false).*
}
// 坏：第二种操作类型没登记重放函数，框架选择了静默跳过（假装做完）。
module S33_silent_skip {
  import PayOps.*
  import IntentLogReplay(OPS = goodOps, HAS_REPLAY = [true, false],
    JOURNAL = "intent-first", CRASHES = 1, SILENT_SKIP_UNKNOWN = true).*
}
// 坏：第一种操作类型没登记重放函数、被静默跳过，后面的操作照常做完、整件事「结束」了，
// 但被跳过的那一种其实从没真的执行过。
module S33_silent_skip_then_finish {
  import PayOps.*
  import IntentLogReplay(OPS = goodOps, HAS_REPLAY = [false, true],
    JOURNAL = "intent-first", CRASHES = 1, SILENT_SKIP_UNKNOWN = true).*
}
// 好：同样没登记重放函数，但框架老老实实拒绝启动，不假装做完。
module S33_stuck_not_silent {
  import PayOps.*
  import IntentLogReplay(OPS = goodOps, HAS_REPLAY = [true, false],
    JOURNAL = "intent-first", CRASHES = 1, SILENT_SKIP_UNKNOWN = false).*
}

// ═════════════════════════════════════════════════════════════════════════════
// 变体 S34：待办标记与重做
//
// 不记每一步做了什么，只在动手前给对象留一个「可能没做完」的标记，做完擦掉；
// 重启后把还留着标记的对象统一重做一遍，不管当时做到了哪一步。
// ═════════════════════════════════════════════════════════════════════════════

module DirtyMarkRedo {

  // ───────────── 业务填的（扩展点） ─────────────

  // 要处理的对象，比如一批订单号。按下标编号，不关心具体业务数据。
  const OBJS: List[str]

  // ───────────── 落地时要定的事 ─────────────

  // 标记要不要在动手之前落盘并确认（卡上 R1 要求的做法）。
  // false 表示落地时偷懒了：先动手，动手之后才（或者干脆没有）补登记。
  const MARK_BEFORE_ACT: bool

  // 重做（或恢复后首次发起动作）时，要不要先向外部系统查证这笔是否已经生效，
  // 查不到才重发（卡上典型场景「支付单卡在处理中」推荐的做法）。false 表示直接重发。
  const CHECK_BEFORE_REDO: bool

  // 外部系统自己会不会按业务给的单号去重（有的渠道支持，有的不支持）。
  const CHANNEL_DEDUPES: bool

  // 擦标记是不是必须等外部系统确认效果已经发生才做（卡上 R2「清标记晚于做完；
  // 拿不准是否做完就当没做完」）。false 表示请求一发出去就擦，不等答复。
  const CLEAR_ONLY_AFTER_CONFIRM: bool

  // 进程中途没了，最多考虑几次。
  const CRASHES: int

  // 答复一直不确定时，最多查证几次就放弃并告警（不然状态空间无限大，穷举跑不完）。
  const RETRIES: int

  // ───────────── 状态 ─────────────

  // 对象的生命周期（框架在内存里记的，不随进程重启保留）：
  //   "idle"                还没动手
  //   "marked"               已登记，还没发出外部请求
  //   "dispatched-unknown"   外部请求已发出，答复还没确认
  //   "dispatched-confirmed" 已经确认外部效果发生了
  //   "cleared"              已经划掉标记，流程结束
  //   "gave-up"              查证次数用完，放弃并告警（流程也结束，但不算做完）
  //
  // 不记完整的调用历史（那会让状态空间随步数无限增长，穷举跑不完），只记规则
  // 用得到的两个摘要：有没有在没登记标记的情况下发过请求（badDispatch），
  // 以及每个对象的外部请求各发过几次（dispatchCount，有界整数）。
  type State = {
    phase: List[str],        // 每个对象现在的阶段，只在内存里，重启就丢
    marked: Set[int],        // 持久的标记：这个对象可能还没做完
    cleared: Set[int],       // 持久的：已经确认做完、划掉了标记
    acted: Set[int],         // 外部世界里真实的状态：这个对象是不是真的已经生效
    duplicated: Set[int],    // 是不是被不该有地重复生效了（比如重复出款）
    badDispatch: Set[int],   // 发请求那一刻，标记其实还没登记上
    dispatchCount: List[int], // 每个对象的外部请求发过几次
    retriesLeft: List[int],  // 每个对象还能查证几次，持久（不随重启重置）
    crashesLeft: int,
  }

  var s: State

  pure val K = OBJS.length()

  pure def setStrAt(xs: List[str], i: int, v: str): List[str] =
    range(0, xs.length()).foldl([], (acc, k) => acc.append(if (k == i) v else xs[k]))
  pure def setIntAt(xs: List[int], i: int, v: int): List[int] =
    range(0, xs.length()).foldl([], (acc, k) => acc.append(if (k == i) v else xs[k]))

  // ───────────── 框架：固定的流程 ─────────────

  action init = s' = {
    phase: range(0, K).foldl([], (acc, _i) => acc.append("idle")),
    marked: Set(), cleared: Set(), acted: Set(), duplicated: Set(), badDispatch: Set(),
    dispatchCount: range(0, K).foldl([], (acc, _i) => acc.append(0)),
    retriesLeft: range(0, K).foldl([], (acc, _i) => acc.append(RETRIES)),
    crashesLeft: CRASHES,
  }

  // 动手前登记标记（正确做法：确认落盘之后，下一步才允许发出外部请求）。
  pure def mark(st: State, o: int): State =
    { ...st, marked: st.marked.union(Set(o)), phase: setStrAt(st.phase, o, "marked") }

  // 发出一次外部请求。was 记录发出请求这一刻，持久的标记里有没有这个对象。
  // 正确的落地（MARK_BEFORE_ACT=true）里这永远是 true；偷懒的落地允许先斩后奏。
  // outcome=="confirmed" 表示框架当场就知道生效了；outcome=="unknown" 表示框架当场
  // 不知道，reallyHappened 是外部世界真实发生了什么（框架自己还蒙在鼓里，要靠查证才知道）。
  pure def dispatch(st: State, o: int, outcome: str, reallyHappened: bool): State = {
    val was = st.marked.contains(o)
    val already = st.acted.contains(o)
    val nowActs = if (outcome == "confirmed") true else reallyHappened
    val dup2 = if (nowActs and already and not(CHANNEL_DEDUPES)) st.duplicated.union(Set(o)) else st.duplicated
    val acted2 = if (nowActs) st.acted.union(Set(o)) else st.acted
    { ...st, acted: acted2, duplicated: dup2,
      badDispatch: if (was) st.badDispatch else st.badDispatch.union(Set(o)),
      dispatchCount: setIntAt(st.dispatchCount, o, st.dispatchCount[o] + 1),
      phase: setStrAt(st.phase, o, if (outcome == "confirmed") "dispatched-confirmed" else "dispatched-unknown") }
  }

  // 划掉标记：确认完成之后划，或者（偷懒的落地）请求一发出去就划。
  pure def clear(st: State, o: int): State =
    { ...st, marked: st.marked.exclude(Set(o)), cleared: st.cleared.union(Set(o)),
      phase: setStrAt(st.phase, o, "cleared") }

  // 向外部系统查证一次：如实读外部世界里这个对象是不是已经生效，不是另外猜一个结论。
  // 查不到就回去准备重发；查证次数用完还查不到，就放弃并告警，不再无限重试下去。
  pure def query(st: State, o: int): State =
    if (st.acted.contains(o))
      { ...st, phase: setStrAt(st.phase, o, "dispatched-confirmed") }
    else if (st.retriesLeft[o] > 0)
      { ...st, phase: setStrAt(st.phase, o, "marked"), retriesLeft: setIntAt(st.retriesLeft, o, st.retriesLeft[o] - 1) }
    else
      { ...st, phase: setStrAt(st.phase, o, "gave-up") }

  // 进程没了，再起来：内存里的 phase 全丢，只剩持久的 marked、cleared 和外部世界的 acted。
  pure def crashAndRecover(st: State): State = {
    val base = { ...st, crashesLeft: st.crashesLeft - 1 }
    range(0, K).foldl(base, (acc, o) =>
      if (acc.cleared.contains(o))
        { ...acc, phase: setStrAt(acc.phase, o, "cleared") }
      else if (acc.marked.contains(o))
        // 还留着标记：按 CHECK_BEFORE_REDO 决定回来先查证还是直接重发
        { ...acc, phase: setStrAt(acc.phase, o, if (CHECK_BEFORE_REDO) "dispatched-unknown" else "marked") }
      else
        // 没有标记：框架认为这个对象还没动过（MARK_BEFORE_ACT=false 时，
        // 可能其实已经发过请求、只是还没来得及登记标记）
        { ...acc, phase: setStrAt(acc.phase, o, "idle") })
  }

  // 动手前先登记标记（正确落地），或者 —— 落地偷懒时 —— 跳过登记直接发请求。
  action markOrSkipMark = {
    nondet o = 0.to(K - 1).oneOf()
    nondet outcome = Set("confirmed", "unknown").oneOf()
    nondet reallyHappened = Set(true, false).oneOf()
    any {
      all { MARK_BEFORE_ACT, s.phase[o] == "idle", s' = mark(s, o) },
      all { not(MARK_BEFORE_ACT), s.phase[o] == "idle", s' = dispatch(s, o, outcome, reallyHappened) },
    }
  }

  // 已经登记过标记的对象，发出外部请求。
  action dispatchMarked = {
    nondet o = 0.to(K - 1).oneOf()
    nondet outcome = Set("confirmed", "unknown").oneOf()
    nondet reallyHappened = Set(true, false).oneOf()
    all { s.phase[o] == "marked", s' = dispatch(s, o, outcome, reallyHappened) }
  }

  // 答复不确定的对象，去外部系统查证一次。
  action queryObj = {
    nondet o = 0.to(K - 1).oneOf()
    all { s.phase[o] == "dispatched-unknown", s' = query(s, o) }
  }

  // 已确认生效的对象，划掉标记。
  action clearConfirmedObj = {
    nondet o = 0.to(K - 1).oneOf()
    all { s.phase[o] == "dispatched-confirmed", s' = clear(s, o) }
  }

  // 落地偷懒时：答复还不确定，就已经把标记划掉了（不等确认）。
  action clearEarlyObj = {
    nondet o = 0.to(K - 1).oneOf()
    all { s.phase[o] == "dispatched-unknown", not(CLEAR_ONLY_AFTER_CONFIRM), s' = clear(s, o) }
  }

  action crashStep = all { s.crashesLeft > 0, s' = crashAndRecover(s) }

  action stutter = all {
    0.to(K - 1).forall(o => s.phase[o] == "cleared" or s.phase[o] == "gave-up"),
    s' = s,
  }

  action step = any {
    markOrSkipMark, dispatchMarked, queryObj, clearConfirmedObj, clearEarlyObj, crashStep, stutter,
  }

  // ───────────── 规则：必须一直成立的话 ─────────────

  /// 规则一：对应卡上 R1「标记在动手之前落盘；登记不上，动作就不开始」。
  /// 写成：框架从没在标记还没登记上的时候就发出过外部请求。
  val markBeforeDispatch = s.badDispatch == Set()

  /// 规则二：对应卡上 R2「清标记晚于做完；拿不准是否做完就当没做完」。
  /// 写成：一个对象一旦被划掉标记（cleared），外部世界里它必须真的已经生效。
  val clearImpliesHappened = 0.to(K - 1).forall(o => s.cleared.contains(o) implies s.acted.contains(o))

  /// 规则三：本构形最要紧的一条，卡上典型场景里真实出过的事故：
  /// 不管哪种落地选择导致的，外部效果都不应该被重复触发（比如重复出款）。
  val noDuplicatePayout = 0.to(K - 1).forall(o => not(s.duplicated.contains(o)))

  val allRules = and { markBeforeDispatch, clearImpliesHappened, noDuplicatePayout }

  // ───────────── 探针：写重做函数的人能不能这样假设？ ─────────────

  /// 探针：「我这个对象的重做（发出外部请求）最多被调一次。」
  /// 只要允许的进程崩溃次数够多，这条假设会被推翻——和 S33 的探针是同一个道理：
  /// 一旦要扛重启，重做函数就必须能被反复调用。
  val dispatchAtMostOnce = 0.to(K - 1).forall(o => s.dispatchCount[o] <= 1)
}

// ───────────── 一组具体的对象：待补偿的支付单 ─────────────

module PayObjs {
  pure val orders = ["order-A", "order-B"]
}

// ───────────── 几种落地方式，各查一遍 ─────────────

// 好：先登记再动手，重做前先查证，渠道不支持去重也不怕。
module S34_good {
  import PayObjs.*
  import DirtyMarkRedo(OBJS = orders, MARK_BEFORE_ACT = true, CHECK_BEFORE_REDO = true,
    CHANNEL_DEDUPES = false, CLEAR_ONLY_AFTER_CONFIRM = true, CRASHES = 2, RETRIES = 1).*
}
// 好：对照组，不考虑进程重启。
module S34_no_crash {
  import PayObjs.*
  import DirtyMarkRedo(OBJS = orders, MARK_BEFORE_ACT = true, CHECK_BEFORE_REDO = true,
    CHANNEL_DEDUPES = false, CLEAR_ONLY_AFTER_CONFIRM = true, CRASHES = 0, RETRIES = 1).*
}
// 坏：先动手后登记标记，R1 被破坏，而且崩溃窗口里发生的效果会跟丢。
module S34_act_before_mark {
  import PayObjs.*
  import DirtyMarkRedo(OBJS = orders, MARK_BEFORE_ACT = false, CHECK_BEFORE_REDO = true,
    CHANNEL_DEDUPES = false, CLEAR_ONLY_AFTER_CONFIRM = true, CRASHES = 2, RETRIES = 1).*
}
// 坏：恢复时不查证、直接重发，渠道又不认同一个单号，重复出款。
module S34_naive_redo {
  import PayObjs.*
  import DirtyMarkRedo(OBJS = orders, MARK_BEFORE_ACT = true, CHECK_BEFORE_REDO = false,
    CHANNEL_DEDUPES = false, CLEAR_ONLY_AFTER_CONFIRM = true, CRASHES = 2, RETRIES = 1).*
}
// 好（对照）：同样直接重发不查证，但渠道自己按单号去重，兜住了。
module S34_naive_redo_channel_dedupes {
  import PayObjs.*
  import DirtyMarkRedo(OBJS = orders, MARK_BEFORE_ACT = true, CHECK_BEFORE_REDO = false,
    CHANNEL_DEDUPES = true, CLEAR_ONLY_AFTER_CONFIRM = true, CRASHES = 2, RETRIES = 1).*
}
// 坏：请求一发出去、答复还没确认就把标记划掉了。
module S34_clear_too_early {
  import PayObjs.*
  import DirtyMarkRedo(OBJS = orders, MARK_BEFORE_ACT = true, CHECK_BEFORE_REDO = true,
    CHANNEL_DEDUPES = false, CLEAR_ONLY_AFTER_CONFIRM = false, CRASHES = 2, RETRIES = 1).*
}

// ═════════════════════════════════════════════════════════════════════════════
// 变体 S35：期望状态对账
//
// 不记过程，只保存「应该是什么样」。一个同步函数读现状、和期望比，差什么补什么；
// 期望变了、现状变了、进程重启，都只是再触发一次这个函数，重复调用结果不变。
// 这里只建模一个对象（比如一个商品的库存是否「已上架」），workers 建模并发触发。
// ═════════════════════════════════════════════════════════════════════════════

module DesiredStateReconcile {

  // ───────────── 落地时要定的事 ─────────────

  // 同一个对象的同步要不要串行（卡上 R6）；false 表示允许两个工人同时跑。
  const SERIALIZE: bool

  // 「设成这样」是不是在拿到目标值之后立刻去读一遍最新期望、以最新的为准落地
  // （true，正确做法）；还是一开始捕获一份期望快照，中途哪怕期望又被改了，
  // 也只认这份旧快照（false，错误做法——对应「期望在对比的过程中又被改了，
  // 不能把旧的期望当成新的补上去」）。
  const STALE_READ: bool

  // 「设成这样」是不是真的做成「设成绝对值」（true，重复调用结果不变）；
  // 还是写成「在当前现状基础上翻转一次」（false，不是真正的绝对赋值，
  // 两个工人同时翻转就会翻回原样——对应「两个对账的工人同时跑不能补两次」）。
  const CONVERGE_IDEMPOTENT: bool

  // 比对、落地之前要不要先判断有没有差，没有差就什么都不做（卡上 R3）。
  const COMPARE_BEFORE_WRITE: bool

  // 落地动作会不会失败。
  const APPLY_MAY_FAIL: bool

  // 最多同时有几个工人在跑同步。
  const WORKERS: int

  // 进程中途没了，最多考虑几次。
  const CRASHES: int

  // ───────────── 状态 ─────────────

  // 每个在跑的工人，进入时捕获的一份快照（desired、observed 各一份）。
  type Snap = { d: bool, o: bool }

  // 不记完整的调用历史（那会让状态空间随触发次数无限增长，穷举跑不完），
  // 只记规则用得到的两个摘要，而且都是有界的：
  //   badWrite           有没有哪一次真的调用了「设成这样」，而当时其实没有差
  //   writesSinceSettled 距离上一次「认为已经同步好了」，已经真的落地写过几次
  //                      （封顶在 2，够判断「有没有超过一次」就行，不需要精确计数）
  type State = {
    desired: bool,       // 期望，持久
    observed: bool,      // 现状，持久（只在「设成这样」成功之后才更新）
    settled: bool,       // 持久：框架认为现在还需不需要再同步一次
    inFlight: List[Snap], // 正在跑的工人，各自捕获的快照；只在内存里，重启就丢
    badWrite: bool,
    writesSinceSettled: int,
    crashesLeft: int,
  }

  var s: State

  pure def removeAt(xs: List[Snap], i: int): List[Snap] =
    range(0, xs.length()).select(k => k != i).foldl([], (acc, k) => acc.append(xs[k]))
  pure def capInc(x: int): int = if (x >= 2) 2 else x + 1

  action init = s' = {
    desired: false, observed: false, settled: true, inFlight: [],
    badWrite: false, writesSinceSettled: 0, crashesLeft: CRASHES,
  }

  // ───────────── 框架：固定的流程 ─────────────

  // 改期望的接口只改期望，再触发同步；不直接动现状（R1）。
  action changeDesired = {
    nondet v = Set(true, false).oneOf()
    all { v != s.desired, s' = { ...s, desired: v, settled: false } }
  }

  // 现状被外面的人直接改掉了（比如平台被人手工改过库存）。
  action changeObserved = {
    nondet v = Set(true, false).oneOf()
    all { v != s.observed, s' = { ...s, observed: v, settled: false } }
  }

  // 一个工人开始一轮同步：捕获当前的期望和现状各一份快照。
  // 触发的人只说「去对一下」，不传「变了什么」（R2）——这里随时允许触发，
  // 多触发不会错，因为「没有差就什么都不做」兜底（R3，见 applySync）。
  action startSync = all {
    s.inFlight.length() < WORKERS,
    not(SERIALIZE) or s.inFlight.length() == 0,
    s' = { ...s, inFlight: s.inFlight.append({ d: s.desired, o: s.observed }) },
  }

  // 某个在跑的工人完成这一轮：读现状、和期望比、只做差的那一部分。
  action applySync = {
    nondet idx = 0.to(s.inFlight.length() - 1).oneOf()
    nondet outcome = (if (APPLY_MAY_FAIL) Set("ok", "fail") else Set("ok")).oneOf()
    all {
      s.inFlight.length() > 0,
      val snap = s.inFlight[idx]
      // 目标值：正确做法现在重新读一遍期望；错误做法只认开始时那份旧快照。
      val target = if (STALE_READ) snap.d else s.desired
      val diffNow = not(target == s.observed)
      if (COMPARE_BEFORE_WRITE and not(diffNow))
        // 没有差，什么都不做，直接认为已经同步好了
        s' = { ...s, inFlight: removeAt(s.inFlight, idx), settled: true, writesSinceSettled: 0 }
      else if (outcome == "fail")
        // 落地失败：期望不丢、现状也不假装到位，下次触发再比（R5）
        s' = { ...s, inFlight: removeAt(s.inFlight, idx), settled: false }
      else
        val newObserved =
          if (CONVERGE_IDEMPOTENT) target
          // 错误做法：不是「设成绝对值」，是「按开始时算出的方向翻转一次」，
          // 两个工人同时算出要翻转、同时翻，就翻回了原样
          else (if (snap.d != snap.o) not(s.observed) else s.observed)
        val settled2 =
          // 正确做法：此刻拿「最新的期望」再比一遍才能说「settled」；
          // 错误做法：只要我做完了我自己那份快照要做的事，就当作已经同步好了
          if (STALE_READ) true else (newObserved == s.desired)
        s' = { ...s, observed: newObserved, inFlight: removeAt(s.inFlight, idx), settled: settled2,
               badWrite: if (diffNow) s.badWrite else true,
               writesSinceSettled: if (settled2) 0 else capInc(s.writesSinceSettled) },
    }
  }

  // 进程没了，再起来：丢掉所有正在跑的工人（相当于那一轮同步白跑了），
  // 期望、现状、settled 都是持久的，不受影响。重启后能做的，就是再触发一次同步，
  // 不需要专门的恢复代码路径。
  action crashAndRecover = all {
    s.crashesLeft > 0,
    s' = { ...s, inFlight: [], crashesLeft: s.crashesLeft - 1 },
  }

  action step = any { changeDesired, changeObserved, startSync, applySync, crashAndRecover }

  // ───────────── 规则：必须一直成立的话 ─────────────

  /// 规则一：本构形最要紧的一条。框架一旦认为「不用再同步了」，现状就必须真的
  /// 等于期望——不能把「我按旧快照做完了」误当成「现在和最新的期望一致」。
  /// 对应卡上「期望在对比的过程中又被改了，不能把旧的期望当成新的补上去」。
  val convergedMeansMatching = s.settled implies (s.observed == s.desired)

  /// 规则二：对应卡上 R3「没有差就什么都不做；只处理差项」。
  /// 写成：从没有哪一次真的调用「设成这样」时，目标值和当时的现状其实是一样的。
  val writeOnlyWhenDiff = not(s.badWrite)

  val allRules = and { convergedMeansMatching, writeOnlyWhenDiff }

  // ───────────── 探针：改期望的人能不能这样假设？ ─────────────

  /// 探针：「我改一次期望，在下一次真正「同步好了」之前，『设成这样』最多替我
  /// 调用一次。」只要落地动作真的是幂等的「设成绝对值」，这条反而一直成立——
  /// 多调用几次也没关系，因为每次都会立刻重新判断「同步好了」。一旦落地动作
  /// 不是真正幂等的（写成「翻转一次」那种），这条假设才会被推翻：这说明「调用
  /// 几次都无所谓」这件事，前提是落地动作本身真的幂等，不是 S35 白送的。
  val writeAtMostOncePerChange = s.writesSinceSettled <= 1
}

// ───────────── 几种落地方式，各查一遍 ─────────────
// 场景：期望是「ERP 里这个商品是否应该在电商平台上架」，现状是平台上的真实状态。

// 好：每次都读最新期望、落地是绝对赋值、同一对象串行、落地前先比对。
module S35_good {
  import DesiredStateReconcile(SERIALIZE = true, STALE_READ = false,
    CONVERGE_IDEMPOTENT = true, COMPARE_BEFORE_WRITE = true, APPLY_MAY_FAIL = false,
    WORKERS = 2, CRASHES = 2).*
}
// 好：允许并发工人，但落地动作真的是幂等的绝对赋值，不串行也没事。
module S35_good_concurrent {
  import DesiredStateReconcile(SERIALIZE = false, STALE_READ = false,
    CONVERGE_IDEMPOTENT = true, COMPARE_BEFORE_WRITE = true, APPLY_MAY_FAIL = true,
    WORKERS = 2, CRASHES = 2).*
}
// 坏：落地时只认开始时捕获的那份期望快照，期望在对比的过程中又被改了也不管。
module S35_stale_read {
  import DesiredStateReconcile(SERIALIZE = true, STALE_READ = true,
    CONVERGE_IDEMPOTENT = true, COMPARE_BEFORE_WRITE = true, APPLY_MAY_FAIL = false,
    WORKERS = 2, CRASHES = 2).*
}
// 坏：落地写成「翻转一次」而不是「设成绝对值」，两个工人并发、互不串行，互相翻了回去。
module S35_not_idempotent_concurrent {
  import DesiredStateReconcile(SERIALIZE = false, STALE_READ = false,
    CONVERGE_IDEMPOTENT = false, COMPARE_BEFORE_WRITE = false, APPLY_MAY_FAIL = false,
    WORKERS = 2, CRASHES = 0).*
}
// 好（对照）：同样写成「翻转一次」，但要求同一对象串行、落地前先比对，
// 两个工人互相翻车的窗口就没有了。
module S35_not_idempotent_serialized {
  import DesiredStateReconcile(SERIALIZE = true, STALE_READ = false,
    CONVERGE_IDEMPOTENT = false, COMPARE_BEFORE_WRITE = true, APPLY_MAY_FAIL = false,
    WORKERS = 2, CRASHES = 2).*
}
// 坏：从不检查有没有差，每次触发都真的调用一次「设成这样」。
module S35_always_write {
  import DesiredStateReconcile(SERIALIZE = true, STALE_READ = false,
    CONVERGE_IDEMPOTENT = true, COMPARE_BEFORE_WRITE = false, APPLY_MAY_FAIL = false,
    WORKERS = 1, CRASHES = 0).*
}
// 坏：操作类型表和重放登记表对不上长度，启动时就能查出来。
module S33_bad_table {
  import PayOps.*
  import IntentLogReplay(OPS = goodOps, HAS_REPLAY = [true],
    JOURNAL = "intent-first", CRASHES = 0, SILENT_SKIP_UNKNOWN = false).*
}

// ───────────── 检查清单：check.py 读这些行，逐条跑并和预期比对 ─────────────
// S33 意图日志与重放
// @check S33_good allRules ok
// @check S33_good wellFormed ok static
// @check S33_good replayAtMostOnce violation
// @check S33_no_crash allRules ok
// @check S33_no_crash replayAtMostOnce ok
// @check S33_effect_first doOnlyWhenFresh violation
// @check S33_not_idempotent noDuplicateEffect violation
// @check S33_silent_skip doneImpliesExecuted violation
// @check S33_silent_skip_then_finish allOpsEventuallyDone violation
// @check S33_stuck_not_silent allRules ok
// @check S33_bad_table wellFormed violation static
// S34 待办标记与重做
// @check S34_good allRules ok
// @check S34_no_crash allRules ok
// @check S34_act_before_mark markBeforeDispatch violation
// @check S34_naive_redo noDuplicatePayout violation
// @check S34_naive_redo_channel_dedupes noDuplicatePayout ok
// @check S34_clear_too_early clearImpliesHappened violation
// @check S34_good dispatchAtMostOnce violation
// S35 期望状态对账
// @check S35_good allRules ok
// @check S35_good_concurrent allRules ok
// @check S35_stale_read convergedMeansMatching violation
// @check S35_not_idempotent_concurrent writeOnlyWhenDiff violation
// @check S35_not_idempotent_concurrent convergedMeansMatching ok
// @check S35_not_idempotent_serialized allRules ok
// @check S35_always_write writeOnlyWhenDiff violation
// @check S35_not_idempotent_concurrent writeAtMostOncePerChange violation
