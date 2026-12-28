// -*- mode: Bluespec; -*-
// 构形 X15「恢复与对账」的形式化描述。四个变体：前三个各一个模块，S53 分八个模块：
//   IntentLogReplay        S33 意图日志与重放（动手前记意图、做完记完成，重启后按类型重放）
//   DirtyMarkRedo           S34 待办标记与重做（动手前留记号、做完擦掉，重启后统一重做）
//   DesiredStateReconcile   S35 期望状态对账（只存期望，回来和现状一比，差什么补什么）
//   CursorBinding 等        S53 进度位点续做（一长串活只记一个位置，停了从那里接着做）
//
// 这份文件和任何编程语言、框架、存储都无关。它说的是同一件事的四种答法：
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
  // 查不到才重发（写这个模型时卡上典型场景「支付单卡在处理中」推荐的做法；卡 2026-12-28 改严了：
  // 对方明确答没做过才重发，查不到记录的转人工，未付的先让对方关单。模型没跟着改）。false 表示直接重发。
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

// ═════════════════════════════════════════════════════════════════════════════
// 变体 S53：进度位点续做
//
// 一长串活分小批做，进度只记一个位置；位置只走到「前面全做完」的地方，停了从那里接着做。
// 一个模块查一件事，免得状态乘在一起：
//   CursorBinding       位置和结果的三种绑法，任意时刻进程没了再起来（R1–R5、R8）
//   CursorFence         两个执行者、提交结果不明、迟到的提交和迟到的重做（R7、R13、R14）
//   CursorWindow        并发做、位置只推连续前缀、卡住的件、终态（R3、R6、R11、R16）
//   CursorBadItem       一批里有坏件：两种切法、做到一半进程没了（R12）
//   CursorSource        续读期间源数据变了（R10）
//   CursorIdentity      续做前校验、任务换了内容、部件重名（R9、R15、R17）
//   CursorDedupeWindow  重做量、去重记录的件数和保留期
//   CursorNumbers       事务时限、卡件时限、跨度和并发数
// 每个模块的 `any` 里都有一条原地不动，只是为了让做完的状态不算死锁。
// ═════════════════════════════════════════════════════════════════════════════

module CursorBinding {

  // ───────────── 业务填的、落地时要定的 ─────────────

  // 位置和结果怎么绑：
  //   "same-tx"        同一事务
  //   "result-first"   先结果落稳，再推位置
  //   "cursor-durable" 结果落稳、位置落稳，再做危险动作
  //   "unset"          没选，落到缺省：位置和结果各写各的，先写位置（先确认再做业务）
  const BINDING: str

  // 事务管不到的那次写靠什么做到重做无害：
  //   "atomic"      去重记号和效果一步写成
  //   "none"        没有保护
  //   "mark-first"  先写去重记号，再产生效果（两步）
  //   "mark-after"  先产生效果，再写去重记号（两步）
  const REDO_GUARD: str

  // 同一事务绑法里，处理动作是否还带一个事务管不到的动作（发短信、调支付）。
  const HAS_EXTERNAL: bool

  // 提交会不会失败（最多一次）；失败后内存里的位置退不退回。
  const COMMIT_MAY_FAIL: bool
  const RESTORE_ON_FAIL: bool

  // 危险动作（删掉源数据）："none" 没有；"after-durable" 位置落稳以后做；"before-durable" 落稳以前做
  const DANGER: str

  // 回调没做完就崩了，漏掉的危险动作靠什么补：
  //   "none"          不补
  //   "with-cursor"   待办和位置同一次提交
  //   "after-cursor"  位置落稳以后另写一次待办
  const TODO: str

  const CRASHES: int

  // ───────────── 状态 ─────────────

  pure val N = 4
  pure val BATCH = 2

  type State = {
    posD: int,           // 落稳的位置：它前面的都算做完
    posM: int,           // 内存里的位置
    phase: str,          // "idle" | "work" | "half" | "commit" | "todo" | "danger"
    i: int,              // 本批做到第几件
    tx: Set[int],        // 还没提交的事务里的结果
    db: Set[int],        // 已经落稳的库内结果
    ext: Set[int],       // 事务管不到的、已经发生的效果
    marks: Set[int],     // 去重记号
    src: Set[int],       // 源数据里还在的件
    todos: Set[int],     // 待补的危险动作
    dup: bool,           // 某件的效果做了两次
    corrupted: bool,     // 拿已经删掉的源数据覆盖了目标
    failsLeft: int,
    crashesLeft: int,
  }

  var s: State

  action init = s' = {
    posD: 0, posM: 0, phase: "idle", i: 0, tx: Set(), db: Set(), ext: Set(), marks: Set(),
    src: 0.to(N - 1), todos: Set(), dup: false, corrupted: false,
    failsLeft: if (COMMIT_MAY_FAIL) 1 else 0, crashesLeft: CRASHES,
  }

  pure def endOf(p: int): int = if (p + BATCH > N) N else p + BATCH
  pure def batchFrom(p: int): Set[int] = p.to(endOf(p) - 1)

  // 这件的处理动作有没有事务管不到的那一次写
  pure val outsideTx = BINDING != "same-tx" or HAS_EXTERNAL

  // ───────────── 框架：固定的流程 ─────────────

  // 领一批。没选绑法时缺省是先写位置再做业务。
  pure def startBatch(st: State): State =
    { ...st, phase: "work", i: st.posM,
      posD: if (BINDING == "unset") endOf(st.posM) else st.posD }

  pure def nextItem(st: State): State = {
    val j = st.i + 1
    { ...st, i: j, phase: if (j >= endOf(st.posM)) "commit" else "work" }
  }

  // 源数据已经删掉还再抄一遍，就是拿空的盖掉归档
  pure def readSource(st: State): State =
    { ...st, corrupted: st.corrupted or not(st.src.contains(st.i)) }

  pure def intoTx(st: State): State =
    if (BINDING == "same-tx") { ...st, tx: st.tx.union(Set(st.i)) } else st

  // 事务外的那次写：产生效果
  pure def effect(st: State): State =
    { ...st, ext: st.ext.union(Set(st.i)), dup: st.dup or st.ext.contains(st.i) }

  pure def mark(st: State): State = { ...st, marks: st.marks.union(Set(st.i)) }

  // 做一件
  pure def workItem(st: State): State = {
    val a = intoTx(readSource(st))
    if (not(outsideTx)) nextItem(a)
    else if (REDO_GUARD != "none" and a.marks.contains(a.i)) nextItem(a)
    else if (REDO_GUARD == "atomic") nextItem(mark(effect(a)))
    else if (REDO_GUARD == "none") nextItem(effect(a))
    else if (REDO_GUARD == "mark-first") { ...mark(a), phase: "half" }
    else { ...effect(a), phase: "half" }
  }

  pure def secondHalf(st: State): State =
    nextItem(if (REDO_GUARD == "mark-first") effect(st) else mark(st))

  pure def afterCommit(st: State, batch: Set[int]): State =
    if (DANGER == "after-durable") {
      if (TODO == "with-cursor") { ...st, phase: "danger", todos: st.todos.union(batch) }
      else if (TODO == "after-cursor") { ...st, phase: "todo" }
      else { ...st, phase: "danger" }
    } else { ...st, phase: "idle" }

  // 提交成功。同一事务：结果和位置一起落。
  pure def commit(st: State): State = {
    val end = endOf(st.posM)
    val batch = batchFrom(st.posM)
    val clash = BINDING == "same-tx" and st.tx.exists(k => st.db.contains(k))
    afterCommit({ ...st, db: st.db.union(st.tx), tx: Set(), dup: st.dup or clash,
                  posD: end, posM: end }, batch)
  }

  // 提交失败：事务回滚。内存里的位置该退回（本来就没动），偷懒的落地让它往前走了。
  pure def commitFail(st: State): State =
    { ...st, tx: Set(), phase: "idle", failsLeft: st.failsLeft - 1,
      posM: if (RESTORE_ON_FAIL) st.posM else endOf(st.posM) }

  // 危险动作。after-durable 时 posM 已经是本批末尾。
  pure def doDanger(st: State): State = {
    val done = st.posM - 1
    val batch = 0.to(done)
    { ...st, src: st.src.exclude(batch), todos: st.todos.exclude(batch), phase: "idle" }
  }

  // 进程没了再起来：内存全丢，位置以落稳的为准；有待办的先补。
  pure def restart(st: State): State =
    { ...st, phase: "idle", tx: Set(), posM: st.posD, i: 0,
      src: st.src.exclude(st.todos), todos: Set(), crashesLeft: st.crashesLeft - 1 }

  action step = any {
    all { s.phase == "idle", s.posM < N, s' = startBatch(s) },
    all { s.phase == "work", DANGER != "before-durable", s' = workItem(s) },
    // 落稳以前就做危险动作：每件抄完紧接着删
    all { s.phase == "work", DANGER == "before-durable",
          val t = workItem(s)
          s' = { ...t, src: t.src.exclude(Set(s.i)) } },
    all { s.phase == "half", s' = secondHalf(s) },
    all { s.phase == "commit", s' = commit(s) },
    all { s.phase == "commit", s.failsLeft > 0, s' = commitFail(s) },
    all { s.phase == "todo",
          s' = { ...s, todos: s.todos.union(0.to(s.posM - 1).intersect(s.src)), phase: "danger" } },
    all { s.phase == "danger", s' = doDanger(s) },
    all { s.crashesLeft > 0, s' = restart(s) },
    all { s' = s },
  }

  // ───────────── 规则 ─────────────

  /// R2：绑法显式三选一，没有缺省。
  val bindingDeclared = Set("same-tx", "result-first", "cursor-durable").contains(BINDING)

  /// R1、R4、R8：落稳的位置前面的件，效果都已经在。位置只许偏旧，不许偏新。
  val cursorNeverAhead = 0.to(s.posD - 1).forall(k =>
    (BINDING != "same-tx" or s.db.contains(k)) and (not(outsideTx) or s.ext.contains(k)))

  /// R3：同一事务时，库内结果恰好是位置前面那些件，不多不少。
  val cursorAtomicWithResult = BINDING == "same-tx" implies (s.db == 0.to(s.posD - 1))

  /// R4：重做无害，任何一件的效果不做两次。
  val redoHarmless = not(s.dup)

  /// R5：会让旧位置重做出错的动作，等位置落稳才做。
  val dangerOnlyAfterDurable = not(s.corrupted)

  /// 卡上说回调没做完就崩了不会再来。漏做有害时：整串做完，该做的危险动作都做过了。
  val dangerNeverMissed =
    (DANGER != "none" and s.posD == N and s.phase == "idle") implies s.src == Set()

  val allRules = and { bindingDeclared, cursorNeverAhead, cursorAtomicWithResult, redoHarmless,
                       dangerOnlyAfterDurable }
}

// 三种绑法的好实例
module S53_same_tx {
  import CursorBinding(BINDING = "same-tx", REDO_GUARD = "none", HAS_EXTERNAL = false,
    COMMIT_MAY_FAIL = true, RESTORE_ON_FAIL = true, DANGER = "none", TODO = "none", CRASHES = 2).*
}
module S53_result_first {
  import CursorBinding(BINDING = "result-first", REDO_GUARD = "atomic", HAS_EXTERNAL = false,
    COMMIT_MAY_FAIL = true, RESTORE_ON_FAIL = true, DANGER = "none", TODO = "none", CRASHES = 2).*
}
module S53_cursor_durable {
  import CursorBinding(BINDING = "cursor-durable", REDO_GUARD = "atomic", HAS_EXTERNAL = false,
    COMMIT_MAY_FAIL = true, RESTORE_ON_FAIL = true, DANGER = "after-durable", TODO = "none", CRASHES = 2).*
}
// 坏：没选绑法，缺省先写位置再做业务
module S53_binding_unset {
  import CursorBinding(BINDING = "unset", REDO_GUARD = "atomic", HAS_EXTERNAL = false,
    COMMIT_MAY_FAIL = false, RESTORE_ON_FAIL = true, DANGER = "none", TODO = "none", CRASHES = 1).*
}
// 坏：先结果后位置，但重做不是无害的
module S53_result_first_no_guard {
  import CursorBinding(BINDING = "result-first", REDO_GUARD = "none", HAS_EXTERNAL = false,
    COMMIT_MAY_FAIL = false, RESTORE_ON_FAIL = true, DANGER = "none", TODO = "none", CRASHES = 1).*
}
// 坏：去重记号和效果分两步，记号在前
module S53_mark_first {
  import CursorBinding(BINDING = "result-first", REDO_GUARD = "mark-first", HAS_EXTERNAL = false,
    COMMIT_MAY_FAIL = false, RESTORE_ON_FAIL = true, DANGER = "none", TODO = "none", CRASHES = 1).*
}
// 坏：去重记号和效果分两步，记号在后
module S53_mark_after {
  import CursorBinding(BINDING = "result-first", REDO_GUARD = "mark-after", HAS_EXTERNAL = false,
    COMMIT_MAY_FAIL = false, RESTORE_ON_FAIL = true, DANGER = "none", TODO = "none", CRASHES = 1).*
}
// 坏：同一事务里夹着发短信，没给去重
module S53_same_tx_external {
  import CursorBinding(BINDING = "same-tx", REDO_GUARD = "none", HAS_EXTERNAL = true,
    COMMIT_MAY_FAIL = false, RESTORE_ON_FAIL = true, DANGER = "none", TODO = "none", CRASHES = 1).*
}
// 坏：提交失败后内存里的位置不退回
module S53_memory_not_restored {
  import CursorBinding(BINDING = "same-tx", REDO_GUARD = "none", HAS_EXTERNAL = false,
    COMMIT_MAY_FAIL = true, RESTORE_ON_FAIL = false, DANGER = "none", TODO = "none", CRASHES = 0).*
}
// 坏：位置落稳以前就删源数据
module S53_delete_before_durable {
  import CursorBinding(BINDING = "result-first", REDO_GUARD = "atomic", HAS_EXTERNAL = false,
    COMMIT_MAY_FAIL = false, RESTORE_ON_FAIL = true, DANGER = "before-durable", TODO = "none", CRASHES = 1).*
}
// 补漏做：待办和位置同一次提交
module S53_todo_with_cursor {
  import CursorBinding(BINDING = "cursor-durable", REDO_GUARD = "atomic", HAS_EXTERNAL = false,
    COMMIT_MAY_FAIL = false, RESTORE_ON_FAIL = true, DANGER = "after-durable", TODO = "with-cursor", CRASHES = 2).*
}
// 坏：位置落稳以后才另记待办，中间崩了待办也没了
module S53_todo_after_cursor {
  import CursorBinding(BINDING = "cursor-durable", REDO_GUARD = "atomic", HAS_EXTERNAL = false,
    COMMIT_MAY_FAIL = false, RESTORE_ON_FAIL = true, DANGER = "after-durable", TODO = "after-cursor", CRASHES = 1).*
}

// ─────────────────────────────────────────────────────────────────────────────

module CursorFence {

  // 三件活是同一个键的三个版本（1、2、3），按顺序应用，做完目标应是 3。每批一件。

  const BINDING: str        // "same-tx" | "result-first"
  // 推位置时带的条件："none" 直接覆盖；"greater" 只要求新值比旧值大；"expected" 要求旧值等于本批起点
  const POS_GUARD: str
  const EPOCH_CHECK: bool   // 推位置时核对代次（占任务时代次加一）
  const RESULT_GUARD: str   // 先结果后位置时写结果的办法："overwrite" 覆盖；"versioned" 只许写更新的版本
  const ON_UNKNOWN: str     // 提交结果不明："pin" 钉住；"auto" 自动续做
  const PROBE: str          // 查证："read" 直接读位置；"fence-then-read" 先把代次加一再读
  const TAKEOVERS: int      // 原执行者还活着就被接手（租约过期）最多几次
  const UNKNOWNS: int       // 提交结果不明最多几次

  pure val N = 3

  type Ex = { phase: str, epoch: int, start: int }   // phase: "off" | "ready" | "apply" | "commit"

  type State = {
    pos: int,
    epoch: int,
    pinned: bool,
    ex: List[Ex],
    limbo: { live: bool, epoch: int, start: int },   // 发出去了、还不知道落没落的那次提交
    target: int,            // 目标里现在是第几版
    count: List[int],       // 同一事务里，每件的结果提交过几次（封顶 2）
    backward: bool,         // 位置往回走过
    staleMoved: bool,       // 被接手的旧执行者改动了进度行
    takeoversLeft: int,
    unknownsLeft: int,
  }

  var s: State

  action init = s' = {
    pos: 0, epoch: 0, pinned: false,
    ex: [{ phase: "off", epoch: 0, start: 0 }, { phase: "off", epoch: 0, start: 0 }],
    limbo: { live: false, epoch: 0, start: 0 }, target: 0, count: [0, 0, 0],
    backward: false, staleMoved: false, takeoversLeft: TAKEOVERS, unknownsLeft: UNKNOWNS,
  }

  pure def passes(st: State, ep: int, start: int): bool = and {
    not(EPOCH_CHECK) or ep == st.epoch,
    if (POS_GUARD == "expected") st.pos == start
    else if (POS_GUARD == "greater") start + 1 > st.pos
    else true,
  }

  // 一次提交落下去
  pure def land(st: State, ep: int, start: int): State = {
    val v = start + 1
    val st1 = { ...st, pos: v, backward: st.backward or v < st.pos,
                staleMoved: st.staleMoved or ep < st.epoch }
    if (BINDING == "same-tx")
      { ...st1, target: v,
        count: st.count.replaceAt(start, if (st.count[start] >= 1) 2 else 1) }
    else st1
  }

  action occupy = {
    nondet e = Set(0, 1).oneOf()
    val other = s.ex[1 - e]
    val takeover = other.phase != "off"
    all {
      s.ex[e].phase == "off",
      not(s.pinned),
      not(takeover) or s.takeoversLeft > 0,
      s.epoch < 4,
      s' = { ...s, epoch: s.epoch + 1,
             takeoversLeft: if (takeover) s.takeoversLeft - 1 else s.takeoversLeft,
             ex: s.ex.replaceAt(e, { phase: "ready", epoch: s.epoch + 1, start: 0 }) },
    }
  }

  action fetch = {
    nondet e = Set(0, 1).oneOf()
    all {
      s.ex[e].phase == "ready", s.pos < N,
      s' = { ...s, ex: s.ex.replaceAt(e, { ...s.ex[e], start: s.pos,
             phase: if (BINDING == "same-tx") "commit" else "apply" }) },
    }
  }

  action applyResult = {
    nondet e = Set(0, 1).oneOf()
    val v = s.ex[e].start + 1
    all {
      s.ex[e].phase == "apply",
      s' = { ...s, target: if (RESULT_GUARD == "versioned" and v < s.target) s.target else v,
             ex: s.ex.replaceAt(e, { ...s.ex[e], phase: "commit" }) },
    }
  }

  action commit = {
    nondet e = Set(0, 1).oneOf()
    val x = s.ex[e]
    all {
      x.phase == "commit",
      if (passes(s, x.epoch, x.start))
        s' = { ...land(s, x.epoch, x.start), ex: s.ex.replaceAt(e, { ...x, phase: "ready" }) }
      else
        s' = { ...s, ex: s.ex.replaceAt(e, { ...x, phase: "off" }) },
    }
  }

  action commitUnknown = {
    nondet e = Set(0, 1).oneOf()
    val x = s.ex[e]
    all {
      x.phase == "commit", s.unknownsLeft > 0, not(s.limbo.live),
      s' = { ...s, unknownsLeft: s.unknownsLeft - 1, pinned: ON_UNKNOWN == "pin",
             limbo: { live: true, epoch: x.epoch, start: x.start },
             ex: s.ex.replaceAt(e, { ...x, phase: "off" }) },
    }
  }

  // 那次提交后来落了，或者没落
  action limboLands = all {
    s.limbo.live,
    if (passes(s, s.limbo.epoch, s.limbo.start))
      s' = { ...land(s, s.limbo.epoch, s.limbo.start), limbo: { ...s.limbo, live: false } }
    else
      s' = { ...s, limbo: { ...s.limbo, live: false } },
  }
  action limboLost = all { s.limbo.live, s' = { ...s, limbo: { ...s.limbo, live: false } } }

  // 查证后解除钉住。先改代次再读，等于让那次提交要么已经落了、要么再也落不了。
  action probe = all {
    s.pinned, s.epoch < 4,
    s' = { ...s, pinned: false,
           epoch: if (PROBE == "fence-then-read") s.epoch + 1 else s.epoch },
  }

  action die = {
    nondet e = Set(0, 1).oneOf()
    all { s.ex[e].phase != "off",
          s' = { ...s, ex: s.ex.replaceAt(e, { ...s.ex[e], phase: "off" }) } }
  }

  action step = any {
    occupy, fetch, applyResult, commit, commitUnknown, limboLands, limboLost, probe, die,
    all { s' = s },
  }

  // ───────────── 规则 ─────────────

  /// R7：位置只增不减。
  val cursorMonotone = not(s.backward)

  /// R14：旧执行者写不进进度行。
  val staleWriterRejected = not(s.staleMoved)

  /// R13、R3：同一事务里每件的结果只提交一次。
  val committedOnce = 0.to(N - 1).forall(k => s.count[k] <= 1)

  /// R4：重做无害，包括迟到的重做——位置走到底以后，目标不能停在旧版本上。
  val targetNotRolledBack = s.pos == N implies s.target == N

  val allRules = and { cursorMonotone, staleWriterRejected, committedOnce, targetNotRolledBack }
}

module S53_fence_same_tx {
  import CursorFence(BINDING = "same-tx", POS_GUARD = "expected", EPOCH_CHECK = true,
    RESULT_GUARD = "overwrite", ON_UNKNOWN = "pin", PROBE = "fence-then-read",
    TAKEOVERS = 1, UNKNOWNS = 1).*
}
module S53_fence_result_first {
  import CursorFence(BINDING = "result-first", POS_GUARD = "expected", EPOCH_CHECK = true,
    RESULT_GUARD = "versioned", ON_UNKNOWN = "pin", PROBE = "fence-then-read",
    TAKEOVERS = 1, UNKNOWNS = 1).*
}
// 对照：同一事务、条件和代次都带着，结果不明时自动续做也不出事
module S53_unknown_auto_guarded {
  import CursorFence(BINDING = "same-tx", POS_GUARD = "expected", EPOCH_CHECK = true,
    RESULT_GUARD = "overwrite", ON_UNKNOWN = "auto", PROBE = "read", TAKEOVERS = 0, UNKNOWNS = 1).*
}
// 坏：结果不明时自动续做，推位置不带条件
module S53_unknown_auto_blind {
  import CursorFence(BINDING = "same-tx", POS_GUARD = "none", EPOCH_CHECK = false,
    RESULT_GUARD = "overwrite", ON_UNKNOWN = "auto", PROBE = "read", TAKEOVERS = 0, UNKNOWNS = 1).*
}
// 坏：钉住了，但查证只是读一下位置，提交时也不核对任何东西
module S53_probe_plain_read {
  import CursorFence(BINDING = "same-tx", POS_GUARD = "none", EPOCH_CHECK = false,
    RESULT_GUARD = "overwrite", ON_UNKNOWN = "pin", PROBE = "read", TAKEOVERS = 0, UNKNOWNS = 1).*
}
// 对照：直接读，但占任务时代次加一、提交时核对
module S53_probe_read_epoch {
  import CursorFence(BINDING = "same-tx", POS_GUARD = "expected", EPOCH_CHECK = true,
    RESULT_GUARD = "overwrite", ON_UNKNOWN = "pin", PROBE = "read", TAKEOVERS = 0, UNKNOWNS = 1).*
}
// 坏：进度行不带代次也不带条件，迟到的旧批次把位置写小
module S53_no_epoch {
  import CursorFence(BINDING = "same-tx", POS_GUARD = "none", EPOCH_CHECK = false,
    RESULT_GUARD = "overwrite", ON_UNKNOWN = "pin", PROBE = "read", TAKEOVERS = 1, UNKNOWNS = 0).*
}
// 坏：只挡「变小」，旧执行者照样能推位置
module S53_greater_only {
  import CursorFence(BINDING = "same-tx", POS_GUARD = "greater", EPOCH_CHECK = false,
    RESULT_GUARD = "overwrite", ON_UNKNOWN = "pin", PROBE = "read", TAKEOVERS = 1, UNKNOWNS = 0).*
}
// 坏：进度行守住了，结果是覆盖写——旧执行者迟到的那次覆盖把目标改回旧版本
module S53_stale_overwrite {
  import CursorFence(BINDING = "result-first", POS_GUARD = "expected", EPOCH_CHECK = true,
    RESULT_GUARD = "overwrite", ON_UNKNOWN = "pin", PROBE = "read", TAKEOVERS = 1, UNKNOWNS = 0).*
}

// ─────────────────────────────────────────────────────────────────────────────

module CursorWindow {

  // 四件活，每件单独算一批，可以同时在途。

  const BINDING: str       // "same-tx" | "result-first"
  const ADVANCE: str       // 先结果后位置时位置推到哪："prefix" 最早未完成件之前；"latest" 哪件完成就推到哪
  // 同一事务时的提交顺序："ordered" 按批顺序；"any-jump" 谁先完谁提交、位置推到自己；
  // "any-hold" 谁先完谁提交、位置只推到连续前缀
  const COMMIT_ORDER: str
  const SPAN: int          // 位置到最远在途件最多几件
  const STUCK: int         // 第几件卡住不返回；-1 表示没有
  // 卡件的出口："none" 一直等；"record-first" 先记到别处再让位置过去；
  // "advance-first" 先推位置再记；"drop" 不记直接过
  const MOVE: str
  const DEDUPE: bool       // 件的处理按业务主键去重
  const DONE_WHEN: str     // 终态什么时候写："exhausted" 源确实读完；"empty-fetch" 这次领到空
  const LATE_ARRIVAL: bool // 最后一件稍后才到上游
  const CRASHES: int

  pure val N = 4
  pure val REDO_BUDGET = 3   // 声明的可接受重做量（件），下面的实例里跨度上限取 3

  type State = {
    pos: int,
    next: int,              // 下一件要领的
    running: Set[int],
    ready: Set[int],        // 做完了、位置还没越过（同一事务时还没提交）
    applied: List[int],     // 效果生效几次（封顶 2）
    moved: Set[int],        // 落盘的卡件记录
    pendingRetry: Set[int], // 记下了、还没补做
    zombie: Set[int],       // 挪走以后原线程还在跑
    owed: int,              // 位置先过去了、记录还没写的那件；-1 表示没有
    len: int,               // 源里现在有几件
    done: bool,
    crashesLeft: int,
  }

  var s: State

  action init = s' = {
    pos: 0, next: 0, running: Set(), ready: Set(), applied: [0, 0, 0, 0], moved: Set(),
    pendingRetry: Set(), zombie: Set(), owed: -1, len: if (LATE_ARRIVAL) N - 1 else N,
    done: false, crashesLeft: CRASHES,
  }

  pure def apply(st: State, k: int): State =
    if (DEDUPE and st.applied[k] >= 1) st
    else { ...st, applied: st.applied.replaceAt(k, if (st.applied[k] >= 1) 2 else 1) }

  // 从位置起连续有定论的件推到哪
  pure def prefixOf(p: int, ok: Set[int]): int =
    range(0, N).foldl(p, (acc, k) => if (k == acc and ok.contains(k)) acc + 1 else acc)

  action claim = all {
    not(s.done), s.next < s.len, s.next - s.pos < SPAN,
    if (s.moved.contains(s.next)) s' = { ...s, next: s.next + 1 }
    else s' = { ...s, running: s.running.union(Set(s.next)), next: s.next + 1 },
  }

  action complete = {
    nondet k = 0.to(N - 1).oneOf()
    all {
      s.running.contains(k), k != STUCK,
      val st1 = { ...s, running: s.running.exclude(Set(k)), ready: s.ready.union(Set(k)) }
      s' = if (BINDING == "result-first") apply(st1, k) else st1,
    }
  }

  // 先结果后位置：单独推位置
  action advance = {
    val target =
      if (ADVANCE == "prefix") prefixOf(s.pos, s.ready.union(s.moved))
      else s.ready.union(s.moved).fold(s.pos, (acc, k) => if (k + 1 > acc) k + 1 else acc)
    all {
      BINDING == "result-first", target > s.pos,
      s' = { ...s, pos: target, ready: s.ready.filter(k => k >= target) },
    }
  }

  // 同一事务：结果和位置一起提交
  action commitTx = {
    nondet k = 0.to(N - 1).oneOf()
    val st1 = apply({ ...s, ready: s.ready.exclude(Set(k)) }, k)
    val newPos =
      if (COMMIT_ORDER == "any-jump") (if (k + 1 > s.pos) k + 1 else s.pos)
      else prefixOf(s.pos, st1.moved.union(0.to(N - 1).filter(j => st1.applied[j] >= 1)))
    all {
      BINDING == "same-tx", s.ready.contains(k),
      COMMIT_ORDER == "ordered" implies k == s.pos,
      s' = { ...st1, pos: newPos },
    }
  }

  // 同一事务里挪走的件记下以后，位置单独越过它
  action stepOverMoved = all {
    BINDING == "same-tx", s.moved.contains(s.pos), s' = { ...s, pos: s.pos + 1 },
  }

  // 卡件超时，走出口
  action moveStuck = all {
    s.running.contains(STUCK),
    any {
      all { MOVE == "record-first",
            s' = { ...s, running: s.running.exclude(Set(STUCK)), zombie: s.zombie.union(Set(STUCK)),
                   moved: s.moved.union(Set(STUCK)), pendingRetry: s.pendingRetry.union(Set(STUCK)) } },
      all { MOVE == "advance-first", s.pos == STUCK,
            s' = { ...s, running: s.running.exclude(Set(STUCK)), zombie: s.zombie.union(Set(STUCK)),
                   pos: STUCK + 1, owed: STUCK } },
      all { MOVE == "drop", s.pos == STUCK,
            s' = { ...s, running: s.running.exclude(Set(STUCK)), pos: STUCK + 1 } },
    },
  }

  action writeOwed = all {
    s.owed >= 0,
    s' = { ...s, moved: s.moved.union(Set(s.owed)), pendingRetry: s.pendingRetry.union(Set(s.owed)), owed: -1 },
  }

  // 接手的那一方补做；原线程也可能后来做完
  action retryMoved = {
    nondet k = 0.to(N - 1).oneOf()
    all { s.pendingRetry.contains(k),
          s' = apply({ ...s, pendingRetry: s.pendingRetry.exclude(Set(k)) }, k) }
  }
  action zombieFinishes = {
    nondet k = 0.to(N - 1).oneOf()
    all { s.zombie.contains(k), s' = apply({ ...s, zombie: s.zombie.exclude(Set(k)) }, k) }
  }

  action arrive = all { s.len < N, s' = { ...s, len: N } }

  action finish = all {
    not(s.done),
    if (DONE_WHEN == "exhausted") and { s.len == N, s.pos == N }
    else s.next == s.len,
    s' = { ...s, done: true },
  }

  action crash = all {
    s.crashesLeft > 0,
    s' = { ...s, running: Set(), ready: Set(), zombie: Set(), owed: -1, next: s.pos,
           crashesLeft: s.crashesLeft - 1 },
  }

  action step = any {
    claim, complete, advance, commitTx, stepOverMoved, moveStuck, writeOwed, retryMoved,
    zombieFinishes, arrive, finish, crash,
    all { s' = s },
  }

  // ───────────── 规则 ─────────────

  val settled = 0.to(N - 1).filter(k => s.applied[k] >= 1).union(s.moved)

  /// R6：位置前面的件，要么做过了，要么已经记到别处。
  /// 「先推后记」那两步之间（owed >= 0）不算；中间崩了，记录没了，这条就被推翻。
  val noItemLost = (s.owed < 0) implies 0.to(s.pos - 1).forall(k => settled.contains(k))

  /// R3：同一事务时，位置之外没有已经提交的结果（挪走后由别处补做的除外）。
  val noResultBeyondCursor = BINDING == "same-tx" implies
    s.pos.to(N - 1).forall(k => s.applied[k] == 0 or s.moved.contains(k))

  /// R4：一件的效果只生效一次。
  val appliedOnce = 0.to(N - 1).forall(k => s.applied[k] <= 1)

  /// R11 前半：卡住的件有出口——不会停在「再也没有动作能让位置前进」的地方。
  val cursorNotWedged = not(and {
    MOVE == "none", s.running == Set(STUCK), s.pos == STUCK,
    s.next == s.len or s.next - s.pos >= SPAN,
  })

  /// R11 后半：跨度有上限，位置之外已经生效的件不超过声明的可接受重做量。
  val redoWithinBudget =
    s.pos.to(N - 1).filter(k => s.applied[k] >= 1 and not(s.moved.contains(k))).size() <= REDO_BUDGET

  /// R16：写了终态，就是源读完了、每件都有定论。
  val doneMeansDone = s.done implies and { s.len == N, settled == 0.to(N - 1) }

  val allRules = and { noItemLost, noResultBeyondCursor, appliedOnce, cursorNotWedged,
                       redoWithinBudget, doneMeansDone }
}

module S53_window_result_first {
  import CursorWindow(BINDING = "result-first", ADVANCE = "prefix", COMMIT_ORDER = "ordered",
    SPAN = 3, STUCK = -1, MOVE = "none", DEDUPE = true, DONE_WHEN = "exhausted",
    LATE_ARRIVAL = true, CRASHES = 2).*
}
module S53_window_same_tx {
  import CursorWindow(BINDING = "same-tx", ADVANCE = "prefix", COMMIT_ORDER = "ordered",
    SPAN = 3, STUCK = -1, MOVE = "none", DEDUPE = false, DONE_WHEN = "exhausted",
    LATE_ARRIVAL = false, CRASHES = 2).*
}
module S53_stuck_moved {
  import CursorWindow(BINDING = "result-first", ADVANCE = "prefix", COMMIT_ORDER = "ordered",
    SPAN = 3, STUCK = 0, MOVE = "record-first", DEDUPE = true, DONE_WHEN = "exhausted",
    LATE_ARRIVAL = false, CRASHES = 2).*
}
// 坏：哪件完成就把位置推到哪
module S53_latest_wins {
  import CursorWindow(BINDING = "result-first", ADVANCE = "latest", COMMIT_ORDER = "ordered",
    SPAN = 3, STUCK = -1, MOVE = "none", DEDUPE = true, DONE_WHEN = "exhausted",
    LATE_ARRIVAL = false, CRASHES = 1).*
}
// 坏：同一事务、谁先完谁提交、位置推到自己
module S53_unordered_jump {
  import CursorWindow(BINDING = "same-tx", ADVANCE = "prefix", COMMIT_ORDER = "any-jump",
    SPAN = 3, STUCK = -1, MOVE = "none", DEDUPE = false, DONE_WHEN = "exhausted",
    LATE_ARRIVAL = false, CRASHES = 1).*
}
// 坏：同一事务、谁先完谁提交、位置留在前缀
module S53_unordered_hold {
  import CursorWindow(BINDING = "same-tx", ADVANCE = "prefix", COMMIT_ORDER = "any-hold",
    SPAN = 3, STUCK = -1, MOVE = "none", DEDUPE = false, DONE_WHEN = "exhausted",
    LATE_ARRIVAL = false, CRASHES = 1).*
}
// 坏：卡住的件没有出口
module S53_stuck_no_exit {
  import CursorWindow(BINDING = "result-first", ADVANCE = "prefix", COMMIT_ORDER = "ordered",
    SPAN = 3, STUCK = 0, MOVE = "none", DEDUPE = true, DONE_WHEN = "exhausted",
    LATE_ARRIVAL = false, CRASHES = 1).*
}
// 坏：先推位置再记卡件
module S53_move_advance_first {
  import CursorWindow(BINDING = "result-first", ADVANCE = "prefix", COMMIT_ORDER = "ordered",
    SPAN = 3, STUCK = 0, MOVE = "advance-first", DEDUPE = true, DONE_WHEN = "exhausted",
    LATE_ARRIVAL = false, CRASHES = 1).*
}
// 坏：卡件不记直接越过
module S53_move_drop {
  import CursorWindow(BINDING = "result-first", ADVANCE = "prefix", COMMIT_ORDER = "ordered",
    SPAN = 3, STUCK = 0, MOVE = "drop", DEDUPE = true, DONE_WHEN = "exhausted",
    LATE_ARRIVAL = false, CRASHES = 0).*
}
// 坏：挪走了、没给去重，原线程和补做各做一遍
module S53_moved_no_dedupe {
  import CursorWindow(BINDING = "result-first", ADVANCE = "prefix", COMMIT_ORDER = "ordered",
    SPAN = 3, STUCK = 0, MOVE = "record-first", DEDUPE = false, DONE_WHEN = "exhausted",
    LATE_ARRIVAL = false, CRASHES = 0).*
}
// 坏：跨度不设限
module S53_span_unlimited {
  import CursorWindow(BINDING = "result-first", ADVANCE = "prefix", COMMIT_ORDER = "ordered",
    SPAN = 100, STUCK = -1, MOVE = "none", DEDUPE = true, DONE_WHEN = "exhausted",
    LATE_ARRIVAL = false, CRASHES = 0).*
}
// 坏：领到空就写终态
module S53_empty_is_done {
  import CursorWindow(BINDING = "result-first", ADVANCE = "prefix", COMMIT_ORDER = "ordered",
    SPAN = 3, STUCK = -1, MOVE = "none", DEDUPE = true, DONE_WHEN = "empty-fetch",
    LATE_ARRIVAL = true, CRASHES = 0).*
}

// ─────────────────────────────────────────────────────────────────────────────

module CursorBadItem {

  // 源里按排序键有 1、3、5 三行，批大小 3，同一事务绑法。键 2 是续做期间可能插进来的行。

  const BAD: Set[int]          // 哪些键是坏件
  const CUT: str               // "none" 不切开；"one-by-one" 逐条重做；"prefix" 提交前缀、从坏条起重投
  // 逐条重做时「这批里做到哪了」怎么记："count" 已有定论几条；"key" 最后一条的排序键；"none" 不记
  const DECIDED: str
  const DECIDED_WITH_RESULT: bool  // 那条记录和这件的结果同一个事务
  const RECORD_ATOMIC: bool        // 坏件记录、额度、进度同一个事务
  const QUOTA_DURABLE: bool        // 额度跨重启
  const LIMIT: int                 // 整步最多跳几件
  const REPORT_TOO_HIGH: bool      // 提交前缀时处理函数把坏条的序号报大了一位
  const DELETE_DONE_ROW: bool      // 续做期间做完的行可能被删掉
  const CRASHES: int

  type State = {
    rows: Set[int],
    pos: int,               // 批位置（排序键）
    mode: str,              // "batch" | "one" | "failed" | "wedged"
    decidedN: int,
    decidedKey: int,
    half: int,              // 效果已提交、「做到哪」还没写的那件；0 表示没有
    halfBad: int,           // 坏件记录写了、额度和进度还没写的那件
    end: int,               // 逐条重做时本批的最后一个键
    applied: Set[int],
    everBad: Set[int],      // 记下过的坏件
    quota: int,
    dup: bool,
    recordedTwice: bool,
    deleted: bool,
    crashesLeft: int,
  }

  var s: State

  action init = s' = {
    rows: Set(1, 3, 5), pos: 0, mode: "batch", decidedN: 0, decidedKey: 0, half: 0, halfBad: 0,
    end: 0, applied: Set(), everBad: Set(), quota: 0, dup: false, recordedTwice: false,
    deleted: false, crashesLeft: CRASHES,
  }

  // 排好序的、位置之后的前三个键
  pure def batchKeys(st: State): List[int] = {
    val after = range(1, 6).select(k => st.rows.contains(k) and k > st.pos)
    if (after.length() > 3) after.slice(0, 3) else after
  }

  pure def lastOf(xs: List[int]): int = xs[xs.length() - 1]

  pure def applyKeys(st: State, ks: Set[int]): State =
    { ...st, applied: st.applied.union(ks), dup: st.dup or ks.exists(k => st.applied.contains(k)) }

  // 记一个坏件。超额整步失败。
  pure def recordBad(st: State, k: int): State =
    { ...st, everBad: st.everBad.union(Set(k)), recordedTwice: st.recordedTwice or st.everBad.contains(k) }

  pure def noteDecided(st: State, k: int): State =
    { ...st, decidedN: st.decidedN + 1, decidedKey: k }

  // 整批处理
  pure def runBatch(st: State): State = {
    val ks = batchKeys(st)
    val bads = ks.select(k => BAD.contains(k))
    if (bads.length() == 0)
      { ...applyKeys(st, ks.foldl(Set(), (a, k) => a.union(Set(k)))), pos: lastOf(ks) }
    else if (CUT == "none")
      { ...st, mode: "wedged" }
    else if (CUT == "one-by-one")
      { ...st, mode: "one", end: lastOf(ks) }
    else {
      // 提交前缀：处理函数报坏在第几个键
      val b = bads[0]
      val before = ks.select(k => k < b)
      if (before.length() > 0 or REPORT_TOO_HIGH) {
        val st1 = applyKeys(st, before.foldl(Set(), (a, k) => a.union(Set(k))))
        val upto = if (REPORT_TOO_HIGH) b else lastOf(before)
        { ...st1, pos: upto }
      } else if (st.quota + 1 > LIMIT)
        { ...st, mode: "failed" }
      else if (RECORD_ATOMIC)
        { ...recordBad(st, b), quota: st.quota + 1, pos: b }
      else
        { ...recordBad(st, b), halfBad: b }
    }
  }

  // 这批里还没定论的键
  pure def remaining(st: State): List[int] = {
    val ks = range(1, 6).select(k => st.rows.contains(k) and k > st.pos)
    val inBatch = if (ks.length() > 3) ks.slice(0, 3) else ks
    if (DECIDED == "count")
      (if (st.decidedN >= inBatch.length()) [] else inBatch.slice(st.decidedN, inBatch.length()))
    else if (DECIDED == "key") ks.select(k => k > st.decidedKey and k <= st.end)
    else inBatch
  }

  // 逐条重做：一件一个事务
  pure def runOne(st: State): State = {
    val rem = remaining(st)
    if (rem.length() == 0) {
      val upto = if (DECIDED == "count") lastOf(batchKeys(st)) else st.end
      { ...st, mode: "batch", pos: upto, decidedN: 0, decidedKey: 0, end: 0 }
    } else {
      val k = rem[0]
      if (not(BAD.contains(k))) {
        val st1 = applyKeys(st, Set(k))
        if (DECIDED == "none") {
          if (rem.length() == 1) { ...st1, mode: "batch", pos: k } else { ...st1, half: -k }
        } else if (DECIDED_WITH_RESULT) noteDecided(st1, k)
        else { ...st1, half: k }
      } else if (st.quota + 1 > LIMIT)
        { ...st, mode: "failed" }
      else if (RECORD_ATOMIC) noteDecided({ ...recordBad(st, k), quota: st.quota + 1 }, k)
      else { ...recordBad(st, k), halfBad: k }
    }
  }

  // DECIDED == "none" 时没有「做到哪」可记，进程活着时靠内存往下走
  pure def runOneInMemory(st: State): State = {
    val done = -st.half
    val rem = batchKeys(st).select(k => k > done)
    if (rem.length() == 0) { ...st, half: 0, mode: "batch", pos: done }
    else {
      val k = rem[0]
      if (not(BAD.contains(k))) { ...applyKeys(st, Set(k)), half: -k }
      else if (st.quota + 1 > LIMIT) { ...st, mode: "failed" }
      else { ...recordBad(st, k), quota: st.quota + 1, half: -k }
    }
  }

  action work = all {
    s.mode == "batch" or s.mode == "one",
    s.half == 0, s.halfBad == 0,
    s.mode == "batch" implies batchKeys(s).length() > 0,
    s' = if (s.mode == "batch") runBatch(s) else runOne(s),
  }

  action finishHalf = any {
    all { s.half > 0, s' = { ...noteDecided(s, s.half), half: 0 } },
    all { s.half < 0, s.mode == "one", s' = runOneInMemory(s) },
    all { s.halfBad > 0, CUT == "one-by-one",
          s' = { ...noteDecided(s, s.halfBad), quota: s.quota + 1, halfBad: 0 } },
    all { s.halfBad > 0, CUT == "prefix",
          s' = { ...s, quota: s.quota + 1, pos: s.halfBad, halfBad: 0 } },
  }

  // 进程没了再起来。逐条重做到一半的，靠落了盘的「做到哪」决定接着逐条做。
  action crash = all {
    s.crashesLeft > 0, s.mode != "wedged",
    s' = { ...s, half: 0, halfBad: 0, crashesLeft: s.crashesLeft - 1,
           quota: if (QUOTA_DURABLE) s.quota else 0,
           mode: if (s.decidedN > 0) "one" else "batch",
           end: if (s.decidedN > 0) s.end else 0 },
  }

  // 做完的一行被删掉（按排序键续读时，删行本来无妨）
  action deleteDone = all {
    DELETE_DONE_ROW, not(s.deleted), s.rows.contains(1), s.applied.contains(1),
    s' = { ...s, rows: s.rows.exclude(Set(1)), deleted: true },
  }

  action step = any { work, finishHalf, crash, deleteDone, all { s' = s } }

  // ───────────── 规则 ─────────────

  /// R12：坏件挑得出来，整步不会永远撞在同一条上。
  val badItemIsolated = s.mode != "wedged"

  /// R12、R6：位置越过的行，好的做过、坏的记过。
  val passedRowsSettled = s.rows.forall(k =>
    k <= s.pos implies (if (BAD.contains(k)) s.everBad.contains(k) else s.applied.contains(k)))

  /// R4、R8：好件只入账一次。
  val goodAppliedOnce = not(s.dup)

  /// R12：坏件只记一次，额度数等于记下的件数。
  val badRecordedOnce = not(s.recordedTwice)
  val quotaMatchesRecords = (s.halfBad == 0 and s.half >= 0) implies s.quota == s.everBad.size()

  /// R12：整步累计不超过额度。
  val quotaEnforced = s.everBad.size() <= LIMIT

  val allRules = and { badItemIsolated, passedRowsSettled, goodAppliedOnce, badRecordedOnce,
                       quotaMatchesRecords, quotaEnforced }
}

module S53_bad_one_by_one {
  import CursorBadItem(BAD = Set(3), CUT = "one-by-one", DECIDED = "key", DECIDED_WITH_RESULT = true,
    RECORD_ATOMIC = true, QUOTA_DURABLE = true, LIMIT = 1, REPORT_TOO_HIGH = false,
    DELETE_DONE_ROW = true, CRASHES = 2).*
}
module S53_bad_prefix {
  import CursorBadItem(BAD = Set(3), CUT = "prefix", DECIDED = "none", DECIDED_WITH_RESULT = true,
    RECORD_ATOMIC = true, QUOTA_DURABLE = true, LIMIT = 1, REPORT_TOO_HIGH = false,
    DELETE_DONE_ROW = true, CRASHES = 2).*
}
module S53_bad_no_cut {
  import CursorBadItem(BAD = Set(3), CUT = "none", DECIDED = "none", DECIDED_WITH_RESULT = true,
    RECORD_ATOMIC = true, QUOTA_DURABLE = true, LIMIT = 1, REPORT_TOO_HIGH = false,
    DELETE_DONE_ROW = false, CRASHES = 1).*
}
// 坏：按「已有定论几条」跳过，做完的行被删掉一条就错位
module S53_bad_decided_count {
  import CursorBadItem(BAD = Set(5), CUT = "one-by-one", DECIDED = "count", DECIDED_WITH_RESULT = true,
    RECORD_ATOMIC = true, QUOTA_DURABLE = true, LIMIT = 1, REPORT_TOO_HIGH = false,
    DELETE_DONE_ROW = true, CRASHES = 1).*
}
// 对照：同样按条数记，没有删行时不出事
module S53_bad_count_frozen_source {
  import CursorBadItem(BAD = Set(5), CUT = "one-by-one", DECIDED = "count", DECIDED_WITH_RESULT = true,
    RECORD_ATOMIC = true, QUOTA_DURABLE = true, LIMIT = 1, REPORT_TOO_HIGH = false,
    DELETE_DONE_ROW = false, CRASHES = 2).*
}
// 坏：逐条重做不记做到哪
module S53_bad_no_decided {
  import CursorBadItem(BAD = Set(3), CUT = "one-by-one", DECIDED = "none", DECIDED_WITH_RESULT = true,
    RECORD_ATOMIC = true, QUOTA_DURABLE = true, LIMIT = 1, REPORT_TOO_HIGH = false,
    DELETE_DONE_ROW = false, CRASHES = 1).*
}
// 坏：「做到哪」和这件的结果分两个事务
module S53_bad_decided_separate {
  import CursorBadItem(BAD = Set(3), CUT = "one-by-one", DECIDED = "key", DECIDED_WITH_RESULT = false,
    RECORD_ATOMIC = true, QUOTA_DURABLE = true, LIMIT = 1, REPORT_TOO_HIGH = false,
    DELETE_DONE_ROW = false, CRASHES = 1).*
}
// 坏：坏件记录和额度、进度分开写
module S53_bad_record_separate {
  import CursorBadItem(BAD = Set(3), CUT = "one-by-one", DECIDED = "key", DECIDED_WITH_RESULT = true,
    RECORD_ATOMIC = false, QUOTA_DURABLE = true, LIMIT = 2, REPORT_TOO_HIGH = false,
    DELETE_DONE_ROW = false, CRASHES = 1).*
}
// 坏：额度重启后从 0 起
module S53_bad_quota_in_memory {
  import CursorBadItem(BAD = Set(1, 5), CUT = "one-by-one", DECIDED = "key", DECIDED_WITH_RESULT = true,
    RECORD_ATOMIC = true, QUOTA_DURABLE = false, LIMIT = 1, REPORT_TOO_HIGH = false,
    DELETE_DONE_ROW = false, CRASHES = 1).*
}
// 坏：提交前缀时序号报大了
module S53_bad_report_too_high {
  import CursorBadItem(BAD = Set(3), CUT = "prefix", DECIDED = "none", DECIDED_WITH_RESULT = true,
    RECORD_ATOMIC = true, QUOTA_DURABLE = true, LIMIT = 1, REPORT_TOO_HIGH = true,
    DELETE_DONE_ROW = false, CRASHES = 0).*
}

// ─────────────────────────────────────────────────────────────────────────────

module CursorSource {

  // 源里先有四行（行号 0 到 3），第五行（行号 4）是续读期间可能变出来的。批大小 2。
  // 每行有一个排序键；定位办法决定「从位置起」是什么意思。

  const BY_COUNT: bool     // true 按条数跳过；false 按排序键续页
  const KEYS: List[int]    // 四行原有的排序键（可以重复，用来表示键不唯一）
  // 续读期间源怎么变："none" 不变；"append" 在末尾加一行；"insert-low" 在位置之前插一行
  // （晚提交的行、按时间或按自增号做排序键时都会出现）；"delete-low" 删掉一行做过的；
  // "key-raised" 一行做过的键被改大
  const CHANGE: str
  const LOOKBACK: int      // 续页时往回看几个键（配合按行号去重）
  const MAX_LATE: int      // 晚到的行出现时，位置最多已经越过它的键这么远（不含）
  const DEDUPE: bool

  type State = {
    key: List[int],
    present: Set[int],
    pos: int,              // 按条数时是条数，按键时是键
    count: List[int],
    changed: bool,
    done: bool,
  }

  var s: State

  action init = s' = {
    key: KEYS.append(0), present: Set(0, 1, 2, 3), pos: 0, count: [0, 0, 0, 0, 0],
    changed: false, done: false,
  }

  // 按 (键, 行号) 排好的行号
  pure def ordered(st: State): List[int] =
    range(0, 100).foldl([], (acc, x) => {
      val id = x % 5
      val k = x / 5
      if (st.present.contains(id) and st.key[id] == k) acc.append(id) else acc
    })

  pure def fetch(st: State): List[int] = {
    val rows = ordered(st)
    val rest =
      if (BY_COUNT) (if (st.pos >= rows.length()) [] else rows.slice(st.pos, rows.length()))
      else rows.select(id => st.key[id] > st.pos - LOOKBACK and
                            not(LOOKBACK > 0 and DEDUPE and st.count[id] > 0))
    if (rest.length() > 2) rest.slice(0, 2) else rest
  }

  action work = {
    val b = fetch(s)
    all {
      not(s.done), b.length() > 0,
      val c = b.foldl(s.count, (acc, id) =>
        if (DEDUPE and acc[id] > 0) acc else acc.replaceAt(id, if (acc[id] >= 1) 2 else 1))
      val top = s.key[b[b.length() - 1]]
      s' = { ...s, count: c,
             pos: if (BY_COUNT) s.pos + b.length() else (if (top > s.pos) top else s.pos) },
    }
  }

  // 源只变一次，发生在读过第一批之后
  action change = all {
    CHANGE != "none", not(s.changed), not(s.done), s.pos > 0,
    CHANGE == "insert-low" implies s.pos - 3 < MAX_LATE,
    val st1 = { ...s, changed: true }
    s' = if (CHANGE == "append") { ...st1, present: s.present.union(Set(4)), key: s.key.replaceAt(4, 9) }
         else if (CHANGE == "insert-low") { ...st1, present: s.present.union(Set(4)), key: s.key.replaceAt(4, 3) }
         else if (CHANGE == "delete-low") { ...st1, present: s.present.exclude(Set(0)) }
         else { ...st1, key: s.key.replaceAt(0, 9) },
  }

  // 源读完：没有可领的了，而且上游不会再变
  action finish = all {
    not(s.done), fetch(s).length() == 0, CHANGE == "none" or s.changed,
    s' = { ...s, done: true },
  }

  action step = any { work, change, finish, all { s' = s } }

  /// R10：做完时源里现有的行都做过。
  val noRowMissed = s.done implies s.present.forall(id => s.count[id] >= 1)
  /// R10：没有哪一行做两次。
  val noRowRepeated = 0.to(4).forall(id => s.count[id] <= 1)

  val allRules = and { noRowMissed, noRowRepeated }
}

module S53_source_stable {
  import CursorSource(BY_COUNT = false, KEYS = [2, 4, 6, 8], CHANGE = "append", LOOKBACK = 0, MAX_LATE = 100, DEDUPE = false).*
}
module S53_source_sort_key_delete {
  import CursorSource(BY_COUNT = false, KEYS = [2, 4, 6, 8], CHANGE = "delete-low", LOOKBACK = 0, MAX_LATE = 100, DEDUPE = false).*
}
// 坏：按条数跳过，前面插一行就重做一行
module S53_source_offset_insert {
  import CursorSource(BY_COUNT = true, KEYS = [2, 4, 6, 8], CHANGE = "insert-low", LOOKBACK = 0, MAX_LATE = 100, DEDUPE = false).*
}
// 坏：按条数跳过，前面删一行就漏一行
module S53_source_offset_delete {
  import CursorSource(BY_COUNT = true, KEYS = [2, 4, 6, 8], CHANGE = "delete-low", LOOKBACK = 0, MAX_LATE = 100, DEDUPE = false).*
}
// 坏：排序键唯一且不变，但新行的键可能小于位置
module S53_source_late_row {
  import CursorSource(BY_COUNT = false, KEYS = [2, 4, 6, 8], CHANGE = "insert-low", LOOKBACK = 0, MAX_LATE = 100, DEDUPE = false).*
}
// 好：往回看一段、按行去重
module S53_source_lookback {
  import CursorSource(BY_COUNT = false, KEYS = [2, 4, 6, 8], CHANGE = "insert-low", LOOKBACK = 2, MAX_LATE = 2, DEDUPE = true).*
}
// 坏：回看不够长
module S53_source_lookback_short {
  import CursorSource(BY_COUNT = false, KEYS = [2, 4, 6, 8], CHANGE = "insert-low", LOOKBACK = 1, MAX_LATE = 2, DEDUPE = true).*
}
// 坏：键不唯一，页边界丢行
module S53_source_dup_key {
  import CursorSource(BY_COUNT = false, KEYS = [2, 4, 4, 8], CHANGE = "none", LOOKBACK = 0, MAX_LATE = 100, DEDUPE = false).*
}
// 坏：键被改大，做过的又做一次
module S53_source_key_changed {
  import CursorSource(BY_COUNT = false, KEYS = [2, 4, 6, 8], CHANGE = "key-raised", LOOKBACK = 0, MAX_LATE = 100, DEDUPE = false).*
}

// ─────────────────────────────────────────────────────────────────────────────

module CursorIdentity {

  // 两个部件各读一个三行的输入，逐行做。部件 0 的输入在停机期间可能被换掉：
  // 新内容的第一行是新的，第二、三行和旧内容是同一笔业务（业务主键相同）。

  const REPLACE: str       // "none" 不换；"shorter" 换成更短的；"longer" 换成更长的
  const KEY_HAS_DIGEST: bool  // 任务键带内容指纹
  const CHECK_LENGTH: bool    // 续做前查位置没越过末尾
  const CHECK_DIGEST: bool    // 续做前查内容指纹
  const SAME_PART_NAME: bool  // 两个部件起了同一个名字
  const REJECT_SAME_NAME: bool
  const BIZ_KEY_DEDUPE: bool  // 按件自带的业务主键去重；false 按任务键加排序键

  pure val OLD = [1, 2, 3]

  type State = {
    content: int,           // 部件 0 现在的内容：0 原来的，1 换过的
    saved: List[int],       // 进度行里的位置：0、1 是部件 0 的旧键和新键，2 是部件 1
    doneNew: Set[int],      // 新内容里做过的行（按行号）
    done1: Set[int],        // 部件 1 做过的行
    effects: List[int],     // 每笔业务（业务主键 1 到 5）入账几次，封顶 2
    keys: Set[int],         // 已经用过的「任务键加排序键」
    resumedForeign: bool,   // 拿旧内容的位置续读了新内容
    refused: bool,
    crashed: bool,
  }

  var s: State

  action init = s' = {
    content: 0, saved: [0, 0, 0], doneNew: Set(), done1: Set(), effects: [0, 0, 0, 0, 0],
    keys: Set(), resumedForeign: false, refused: false, crashed: false,
  }

  pure def rowsOf(c: int): List[int] =
    if (c == 0) OLD
    else if (REPLACE == "shorter") [4]
    else [4, 2, 3, 5]

  pure def slotOf(st: State, part: int): int =
    if (SAME_PART_NAME) (if (KEY_HAS_DIGEST) st.content else 0)
    else if (part == 1) 2
    else if (KEY_HAS_DIGEST) st.content else 0

  pure val startRejected = SAME_PART_NAME and REJECT_SAME_NAME

  pure def post(st: State, biz: int, taskKey: int): State = {
    val seen = if (BIZ_KEY_DEDUPE) st.effects[biz - 1] > 0 else st.keys.contains(taskKey)
    if (seen) st
    else { ...st, keys: st.keys.union(Set(taskKey)),
           effects: st.effects.replaceAt(biz - 1, if (st.effects[biz - 1] >= 1) 2 else 1) }
  }

  action work0 = {
    val slot = slotOf(s, 0)
    val p = s.saved[slot]
    val rows = rowsOf(s.content)
    all {
      not(startRejected), not(s.refused), p < rows.length(),
      val st1 = post(s, rows[p], s.content * 10 + p)
      s' = { ...st1, saved: s.saved.replaceAt(slot, p + 1),
             doneNew: if (s.content == 1) s.doneNew.union(Set(p)) else s.doneNew },
    }
  }

  // 部件 1：输入固定是三笔别的业务，这里只记做过哪些行
  action work1 = {
    val slot = slotOf(s, 1)
    val p = s.saved[slot]
    all {
      not(startRejected), p < 3,
      s' = { ...s, saved: s.saved.replaceAt(slot, p + 1), done1: s.done1.union(Set(p)) },
    }
  }

  // 停机一次，期间部件 0 的输入可能被换掉。起来以后先校验再续做。
  action restart = {
    val c = if (REPLACE == "none") 0 else 1
    val st1 = { ...s, content: c, crashed: true }
    val p = st1.saved[slotOf(st1, 0)]
    val tooFar = CHECK_LENGTH and p > rowsOf(c).length()
    val changed = CHECK_DIGEST and not(KEY_HAS_DIGEST) and c == 1 and p > 0
    all {
      not(s.crashed),
      if (tooFar or changed) s' = { ...st1, refused: true }
      else s' = { ...st1, resumedForeign: c == 1 and not(KEY_HAS_DIGEST) and p > 0 },
    }
  }

  action step = any { work0, work1, restart, all { s' = s } }

  /// R9、R17：位置只用在它记录时的那份内容上。
  val positionBelongsToContent = not(s.resumedForeign)

  /// R17：内容换了、程序没拒绝，走到底时新内容的每一行都做过。
  val newContentAllDone =
    (s.content == 1 and not(s.refused) and s.saved[slotOf(s, 0)] >= rowsOf(1).length())
      implies s.doneNew.size() == rowsOf(1).length()

  /// R17 后半：旧任务写进去的业务，新任务不再写一遍。
  val noDoubleAcrossTasks = 0.to(4).forall(k => s.effects[k] <= 1)

  /// R15：两个部件各用各的位置：部件 1 的位置到头，它的三行都做过。
  val partsIndependent =
    (not(startRejected) and s.saved[slotOf(s, 1)] >= 3) implies s.done1 == Set(0, 1, 2)

  val allRules = and { positionBelongsToContent, newContentAllDone, noDoubleAcrossTasks, partsIndependent }
}

module S53_identity_good {
  import CursorIdentity(REPLACE = "longer", KEY_HAS_DIGEST = true, CHECK_LENGTH = true,
    CHECK_DIGEST = false, SAME_PART_NAME = false, REJECT_SAME_NAME = true, BIZ_KEY_DEDUPE = true).*
}
module S53_identity_refuse {
  import CursorIdentity(REPLACE = "longer", KEY_HAS_DIGEST = false, CHECK_LENGTH = true,
    CHECK_DIGEST = true, SAME_PART_NAME = false, REJECT_SAME_NAME = true, BIZ_KEY_DEDUPE = true).*
}
// 坏：只查长度，换成更长的文件查不出
module S53_identity_length_only {
  import CursorIdentity(REPLACE = "longer", KEY_HAS_DIGEST = false, CHECK_LENGTH = true,
    CHECK_DIGEST = false, SAME_PART_NAME = false, REJECT_SAME_NAME = true, BIZ_KEY_DEDUPE = true).*
}
// 坏：换了内容沿用旧位置，新行没人做
module S53_identity_shorter_unchecked {
  import CursorIdentity(REPLACE = "shorter", KEY_HAS_DIGEST = false, CHECK_LENGTH = false,
    CHECK_DIGEST = false, SAME_PART_NAME = false, REJECT_SAME_NAME = true, BIZ_KEY_DEDUPE = true).*
}
// 坏：新任务从头做，但去重键是任务键加排序键
module S53_identity_task_scoped_key {
  import CursorIdentity(REPLACE = "longer", KEY_HAS_DIGEST = true, CHECK_LENGTH = true,
    CHECK_DIGEST = false, SAME_PART_NAME = false, REJECT_SAME_NAME = true, BIZ_KEY_DEDUPE = false).*
}
// 坏：两个部件重名，没有拒绝启动
module S53_identity_same_name {
  import CursorIdentity(REPLACE = "none", KEY_HAS_DIGEST = true, CHECK_LENGTH = true,
    CHECK_DIGEST = false, SAME_PART_NAME = true, REJECT_SAME_NAME = false, BIZ_KEY_DEDUPE = true).*
}

// ─────────────────────────────────────────────────────────────────────────────

module CursorDedupeWindow {

  // 先结果后位置，串行，一件一个时间单位。位置每做 INTERVAL 件落一次盘。
  // 去重记录只留最近 KEEP 件，而且只保留 RETAIN 个时间单位。

  const INTERVAL: int
  const KEEP: int
  const RETAIN: int
  const DOWN: int          // 一次停机最长多久（含续做延迟）
  const CRASHES: int
  // 续做前看位置有多旧：超过去重保留期就拒绝续做，转人工
  const REFUSE_STALE: bool

  pure val N = 4

  type State = {
    now: int,
    pos: int,
    posAt: int,            // 位置最后一次落盘的时刻
    next: int,
    at: List[int],         // 每件去重记录写下的时刻，-1 表示没有
    high: int,             // 做到过的最远一件
    dup: bool,
    refused: bool,
    crashesLeft: int,
  }

  var s: State

  action init = s' = {
    now: 0, pos: 0, posAt: 0, next: 0, at: [-1, -1, -1, -1], high: -1, dup: false,
    refused: false, crashesLeft: CRASHES,
  }

  // 去重记录还在不在：件数没挤出去，时间没过期
  pure def remembered(st: State, k: int): bool =
    st.at[k] >= 0 and k > st.high - KEEP and st.now - st.at[k] < RETAIN

  action work = {
    val k = s.next
    all {
      not(s.refused), k < N, k - s.pos < INTERVAL,
      val seen = remembered(s, k)
      val redone = s.at[k] >= 0
      s' = { ...s, now: s.now + 1, next: k + 1, high: if (k > s.high) k else s.high,
             dup: s.dup or (redone and not(seen)),
             at: if (seen) s.at else s.at.replaceAt(k, s.now) },
    }
  }

  action flush = all {
    not(s.refused), s.next > s.pos, s.next - s.pos >= INTERVAL or s.next == N,
    s' = { ...s, pos: s.next, posAt: s.now },
  }

  action crash = {
    nondet d = 1.to(DOWN).oneOf()
    val t = s.now + d
    all {
      s.crashesLeft > 0, not(s.refused),
      s' = { ...s, now: t, next: s.pos, crashesLeft: s.crashesLeft - 1,
             refused: REFUSE_STALE and t - s.posAt + INTERVAL > RETAIN },
    }
  }

  action step = any { work, flush, crash, all { s' = s } }

  /// R4 加第 2 节的两个式子：重做的每一件，去重记录都还认得。
  val redoRecognised = not(s.dup)

  val allRules = and { redoRecognised }
}

// 落盘间隔 2、停机最长 3、保留期 8、保留 2 件，停一次
module S53_dedupe_fits {
  import CursorDedupeWindow(INTERVAL = 2, KEEP = 2, RETAIN = 8, DOWN = 3, CRASHES = 1, REFUSE_STALE = false).*
}
// 坏：保留件数小于一个落盘间隔的件数
module S53_dedupe_keep_short {
  import CursorDedupeWindow(INTERVAL = 3, KEEP = 1, RETAIN = 12, DOWN = 2, CRASHES = 1, REFUSE_STALE = false).*
}
// 坏：保留期短于停机
module S53_dedupe_retain_short {
  import CursorDedupeWindow(INTERVAL = 2, KEEP = 2, RETAIN = 4, DOWN = 4, CRASHES = 1, REFUSE_STALE = false).*
}
// 对照：同样停 4，只停一次
module S53_dedupe_one_outage {
  import CursorDedupeWindow(INTERVAL = 2, KEEP = 2, RETAIN = 8, DOWN = 4, CRASHES = 1, REFUSE_STALE = false).*
}
// 坏：按卡上的式子算得拢（8 > 2 + 4），但停了两次、中间位置没前进
module S53_dedupe_two_outages {
  import CursorDedupeWindow(INTERVAL = 2, KEEP = 2, RETAIN = 8, DOWN = 4, CRASHES = 2, REFUSE_STALE = false).*
}
// 好：同样停两次，续做前查位置年龄
module S53_dedupe_two_outages_refuse {
  import CursorDedupeWindow(INTERVAL = 2, KEEP = 2, RETAIN = 8, DOWN = 4, CRASHES = 2, REFUSE_STALE = true).*
}

// ─────────────────────────────────────────────────────────────────────────────

module CursorNumbers {

  // 几个时长之间的约束。每件实际耗时在 1 到 ITEM_WORST 之间任取。

  const BATCH: int
  const ITEM_WORST: int
  const COMMIT: int
  const TX_TIMEOUT: int
  const CONC: int           // 同时开着事务的批数，按批顺序开工、按批顺序提交
  const SPAN_LIMIT: int
  const STUCK_LIMIT: int
  const CLOCK_FROM_CLAIM: bool  // 卡件时限从领出算起（false 从开始执行算起）

  type State = {
    batch: int,          // 第几批
    item: int,           // 本批第几件
    busy: int,           // 本批处理累计耗时
    commitEnd: int,      // 上一批提交完的时刻（各批同时开工）
    timedOut: bool,
    healthyMoved: bool,
  }

  var s: State

  action init = s' = { batch: 0, item: 0, busy: 0, commitEnd: 0, timedOut: false, healthyMoved: false }

  action runItem = {
    nondet d = 1.to(ITEM_WORST).oneOf()
    val age = if (CLOCK_FROM_CLAIM) s.busy + d else d
    all {
      s.batch < CONC, s.item < BATCH,
      s' = { ...s, item: s.item + 1, busy: s.busy + d,
             healthyMoved: s.healthyMoved or age > STUCK_LIMIT },
    }
  }

  action commitBatch = {
    val end = (if (s.busy > s.commitEnd) s.busy else s.commitEnd) + COMMIT
    all {
      s.batch < CONC, s.item == BATCH,
      s' = { ...s, batch: s.batch + 1, item: 0, busy: 0, commitEnd: end,
             timedOut: s.timedOut or end >= TX_TIMEOUT },
    }
  }

  action step = any { runItem, commitBatch, all { s' = s } }

  /// 一批（连同等前批提交的时间）要在事务时限内做完。
  val batchFitsTx = not(s.timedOut)
  /// 正常执行的件不会被当成卡件挪走。
  val healthyNotMoved = not(s.healthyMoved)
  /// 跨度容得下并发：每个工人都领得到批。
  val spanFitsConcurrency = CONC * BATCH <= SPAN_LIMIT

  val allRules = and { batchFitsTx, healthyNotMoved, spanFitsConcurrency }
}

// 批 2、单件最长 2、提交 1、并发 3：最长 2×2 + 3×1 = 7 < 8
module S53_numbers_fit {
  import CursorNumbers(BATCH = 2, ITEM_WORST = 2, COMMIT = 1, TX_TIMEOUT = 8, CONC = 3,
    SPAN_LIMIT = 6, STUCK_LIMIT = 4, CLOCK_FROM_CLAIM = true).*
}
// 坏：单批算得拢（2×2 + 1 = 5 < 6），没算等前批提交
module S53_numbers_tx_concurrent {
  import CursorNumbers(BATCH = 2, ITEM_WORST = 2, COMMIT = 1, TX_TIMEOUT = 6, CONC = 3,
    SPAN_LIMIT = 6, STUCK_LIMIT = 4, CLOCK_FROM_CLAIM = true).*
}
// 坏：卡件时限长过单件最长耗时，但从领出算起、没加排队
module S53_numbers_stuck_from_claim {
  import CursorNumbers(BATCH = 2, ITEM_WORST = 2, COMMIT = 1, TX_TIMEOUT = 8, CONC = 3,
    SPAN_LIMIT = 6, STUCK_LIMIT = 3, CLOCK_FROM_CLAIM = true).*
}
// 坏：跨度装不下并发
module S53_numbers_span_small {
  import CursorNumbers(BATCH = 2, ITEM_WORST = 2, COMMIT = 1, TX_TIMEOUT = 8, CONC = 3,
    SPAN_LIMIT = 4, STUCK_LIMIT = 4, CLOCK_FROM_CLAIM = true).*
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
// S53 进度位点续做
// @check S53_same_tx allRules ok
// @check S53_result_first allRules ok
// @check S53_cursor_durable allRules ok
// @check S53_cursor_durable dangerNeverMissed violation
// @check S53_binding_unset bindingDeclared violation static
// @check S53_binding_unset cursorNeverAhead violation
// @check S53_result_first_no_guard redoHarmless violation
// @check S53_mark_first cursorNeverAhead violation
// @check S53_mark_after redoHarmless violation
// @check S53_same_tx_external redoHarmless violation
// @check S53_same_tx_external cursorAtomicWithResult ok
// @check S53_memory_not_restored cursorNeverAhead violation
// @check S53_memory_not_restored cursorAtomicWithResult violation
// @check S53_delete_before_durable dangerOnlyAfterDurable violation
// @check S53_todo_with_cursor allRules ok
// @check S53_todo_with_cursor dangerNeverMissed ok
// @check S53_todo_after_cursor dangerNeverMissed violation
// @check S53_fence_same_tx allRules ok
// @check S53_fence_result_first allRules ok
// @check S53_unknown_auto_guarded allRules ok
// @check S53_unknown_auto_blind committedOnce violation
// @check S53_probe_plain_read committedOnce violation
// @check S53_probe_read_epoch allRules ok
// @check S53_no_epoch cursorMonotone violation
// @check S53_greater_only staleWriterRejected violation
// @check S53_stale_overwrite targetNotRolledBack violation
// @check S53_stale_overwrite staleWriterRejected ok
// @check S53_window_result_first allRules ok
// @check S53_window_same_tx allRules ok
// @check S53_stuck_moved allRules ok
// @check S53_latest_wins noItemLost violation
// @check S53_unordered_jump noItemLost violation
// @check S53_unordered_hold noResultBeyondCursor violation
// @check S53_unordered_hold appliedOnce violation
// @check S53_unordered_hold noItemLost ok
// @check S53_stuck_no_exit cursorNotWedged violation
// @check S53_stuck_no_exit noItemLost ok
// @check S53_move_advance_first noItemLost violation
// @check S53_move_drop noItemLost violation
// @check S53_moved_no_dedupe appliedOnce violation
// @check S53_span_unlimited redoWithinBudget violation
// @check S53_empty_is_done doneMeansDone violation
// @check S53_bad_one_by_one allRules ok
// @check S53_bad_prefix allRules ok
// @check S53_bad_no_cut badItemIsolated violation
// @check S53_bad_decided_count passedRowsSettled violation
// @check S53_bad_count_frozen_source allRules ok
// @check S53_bad_no_decided goodAppliedOnce violation
// @check S53_bad_decided_separate goodAppliedOnce violation
// @check S53_bad_record_separate badRecordedOnce violation
// @check S53_bad_record_separate quotaMatchesRecords violation
// @check S53_bad_quota_in_memory quotaEnforced violation
// @check S53_bad_quota_in_memory quotaMatchesRecords violation
// @check S53_bad_report_too_high passedRowsSettled violation
// @check S53_source_stable allRules ok
// @check S53_source_sort_key_delete allRules ok
// @check S53_source_offset_insert noRowRepeated violation
// @check S53_source_offset_delete noRowMissed violation
// @check S53_source_late_row noRowMissed violation
// @check S53_source_lookback allRules ok
// @check S53_source_lookback_short noRowMissed violation
// @check S53_source_dup_key noRowMissed violation
// @check S53_source_key_changed noRowRepeated violation
// @check S53_identity_good allRules ok
// @check S53_identity_refuse allRules ok
// @check S53_identity_length_only positionBelongsToContent violation
// @check S53_identity_shorter_unchecked newContentAllDone violation
// @check S53_identity_task_scoped_key noDoubleAcrossTasks violation
// @check S53_identity_same_name partsIndependent violation
// @check S53_dedupe_fits allRules ok
// @check S53_dedupe_keep_short redoRecognised violation
// @check S53_dedupe_retain_short redoRecognised violation
// @check S53_dedupe_one_outage allRules ok
// @check S53_dedupe_two_outages redoRecognised violation
// @check S53_dedupe_two_outages_refuse allRules ok
// @check S53_numbers_fit allRules ok
// @check S53_numbers_tx_concurrent batchFitsTx violation
// @check S53_numbers_stuck_from_claim healthyNotMoved violation
// @check S53_numbers_span_small spanFitsConcurrency violation static
