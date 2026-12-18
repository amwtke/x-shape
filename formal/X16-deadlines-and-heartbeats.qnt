// -*- mode: Bluespec; -*-
// 构形 X16「期限与心跳」的形式化描述。两个变体各一个模块：
//   RequestDeadline  S36 请求期限与超时处置（盯一次请求：发出去就计时，完成和到期只认先到的那个）
//   HeartbeatLease   S37 心跳与租约（盯一个长期存在的对方：定期报到，过期没动静就收回它占的东西）
//
// 这份文件和任何编程语言、框架、存储都无关。规格卡（S36、S37）写的是内核里的证据，内核进程不会
// 中途消失、没有数据库事务；业务系统里这些是头等大事，所以这份描述把「状态放哪」「进程没了怎么办」
// 「多个参与者同时来」都当成「落地时要定的事」显式列出来，让检查器告诉我们每种选择的后果。
//
// 时间不建模成真实时钟，只用一个很小的有界计数器（ticks）和「时间走了一格」这样的动作。
//
// 怎么跑见同目录 README.md。

module RequestDeadline {

  // ───────────── 业务填的：超时处置回调可能怎么表现（扩展点） ─────────────

  // 到期时，框架先调一次只读的检查（R2：先判断是不是已经完成了）。
  // 这里把检查简化成一个判定：对方其实已经办完了吗？业务填的是「这件事会不会发生」，
  // 不填判定逻辑本身——检查逻辑是业务的事，框架只关心判定结果，不关心怎么判定的。
  const CALLBACK_MAY_DISCOVER_HANDLED: bool

  // ───────────── 落地时要定的事 ─────────────

  // 到期时框架会不会在「写回处置结果」之前重新确认一遍请求还是不是 pending
  // （有没有真正做到「完成和到期只认先到的那个」，而不是先读后写、中间被完成抢了先）。
  const ENGINE_RECHECKS: bool

  // 期限和处置进度记在哪、先做后记还是先记后做：
  //   "memory"       只在内存里，不落盘
  //   "effect-first" 落盘，但先做处置动作（比如释放库存）、做完再记
  //   "intent-first" 落盘，并且先记「决定要处置了」、处置动作做完立刻记下来
  const JOURNAL: str

  // 进程中途没了，最多几次。
  const CRASHES: int

  // 已经处置完之后，迟到的「其实完成了」的信号（比如支付回调迟到）怎么办：
  //   "discard" 丢弃，只记一笔账，不改状态
  //   "reverse" 走冲正（比如退款），框架自己的状态不再变
  //   "naive"   错误示范：当成什么都没发生过，直接把请求标成完成——这是没想清楚的写法
  const LATE_POLICY: str

  // ───────────── 对扩展点的假设 ─────────────
  // · 「是否已完成」的只读检查不改任何状态，随时可以安全地调。
  // · 冲正（LATE_POLICY = "reverse"）本身不会失败、不会把已经处置的请求救活。
  //   这两条假设建模时直接当真，不作为规则检查。

  // ───────────── 状态 ─────────────

  type State = {
    status: str,          // "pending" | "completed" | "disposing" | "disposed"
    sub: str,              // 处置走到第几步："none" | "intent" | "effect"
    claimPending: bool,    // 到期检查已经读了状态、还没写回结果（竞态窗口）
    claimHandled: bool,    // 这次检查读到的结果：其实已经办完了？
    expired: bool,         // 到期了
    jKnown: bool,          // 落盘的：框架记得这个请求有期限、需要处置
    jIntent: bool,         // 落盘的：已经决定处置
    jEffect: bool,         // 落盘的：处置的副作用（释放资源）已经做了
    jDone: bool,           // 落盘的：处置已经收尾
    released: int,         // 处置的副作用（比如释放库存）实际执行了几次：正确应当 <= 1
    everCompleted: bool,   // 曾经走到「完成」这条路
    everChoseDispose: bool,// 曾经选择了「处置」这条路（R2：和完成只认一个）
    everReachedDisposed: bool, // 曾经真正走完处置、落定为 disposed
    lateHandled: bool,     // 迟到的完成信号处理过了没有
    crashesLeft: int,
  }

  var s: State

  // ───────────── 框架：固定的流程 ─────────────

  action init = s' = {
    status: "pending", sub: "none", claimPending: false, claimHandled: false,
    expired: false, jKnown: true, jIntent: false, jEffect: false, jDone: false,
    released: 0, everCompleted: false, everChoseDispose: false, everReachedDisposed: false,
    lateHandled: false, crashesLeft: CRASHES,
  }

  // 时间走了一格，到达期限。
  action tick = all {
    s.status == "pending", not(s.expired),
    s' = { ...s, expired: true },
  }

  // 请求按时完成（对方按时回了结果）。
  action completeNormally = all {
    s.status == "pending",
    s' = { ...s, status: "completed", everCompleted: true },
  }

  // 到期：框架先读状态、判断是不是已经完成（这一步本身不改状态，只记下读到的结果）。
  action startClaim = {
    nondet handled = (if (CALLBACK_MAY_DISCOVER_HANDLED) Set(true, false) else Set(false)).oneOf()
    all {
      s.status == "pending", s.expired, s.jKnown, not(s.claimPending),
      s' = { ...s, claimPending: true, claimHandled: handled },
    }
  }

  // 框架把判断结果写回去。R2 的关键在这里：如果落地时会重新确认一遍，
  // 读的时候状态已经被「完成」抢走了，这次处置就作废，不会覆盖完成的结果。
  action finishClaim = {
    val staleRead = ENGINE_RECHECKS and s.status != "pending"
    all {
      s.claimPending,
      s' =
        if (staleRead)
          { ...s, claimPending: false }
        else if (s.claimHandled)
          { ...s, claimPending: false, status: "completed", everCompleted: true }
        else
          { ...s, claimPending: false, status: "disposing", sub: "intent",
            jIntent: (if (JOURNAL == "intent-first") true else s.jIntent),
            everChoseDispose: true },
    }
  }

  // 处置的副作用：真正释放资源（比如释放库存、取消预订）。
  action doEffect = all {
    s.status == "disposing", s.sub == "intent",
    s' = { ...s, sub: "effect", released: s.released + 1,
           jEffect: (if (JOURNAL == "intent-first") true else s.jEffect) },
  }

  // 先做后记：效果做完之后才补一笔记录（只有 effect-first 才有这一步）。
  action recordEffect = all {
    JOURNAL == "effect-first", s.status == "disposing", s.sub == "effect", not(s.jEffect),
    s' = { ...s, jEffect: true },
  }

  action finishDispose = all {
    s.status == "disposing", s.sub == "effect",
    s' = { ...s, status: "disposed", sub: "none", everReachedDisposed: true,
           jDone: (if (JOURNAL != "memory") true else false) },
  }

  // 进程没了，再起来。内存里的全丢，只剩落盘的那部分。
  action crashAndRecover = {
    val memoryWipe = JOURNAL == "memory"
    val jKnown2 = if (memoryWipe) false else s.jKnown
    val jIntent2 = if (memoryWipe) false else s.jIntent
    val jEffect2 = if (memoryWipe) false else s.jEffect
    val jDone2 = if (memoryWipe) false else s.jDone
    val recovered =
      if (jDone2) { status: "disposed", sub: "none" }
      else if (jEffect2) { status: "disposing", sub: "effect" }
      else if (jIntent2) { status: "disposing", sub: "intent" }
      else { status: "pending", sub: "none" }
    all {
      s.crashesLeft > 0, (s.status == "disposing" or (s.status == "pending" and s.expired)),
      s' = { ...s, crashesLeft: s.crashesLeft - 1, claimPending: false,
             jKnown: jKnown2, jIntent: jIntent2, jEffect: jEffect2, jDone: jDone2,
             status: recovered.status, sub: recovered.sub },
    }
  }

  // 已经处置完之后，迟到的「其实完成了」的信号到了，三种落地方式各一个动作。
  action lateCompleteDiscard = all {
    LATE_POLICY == "discard", s.status == "disposed", not(s.lateHandled),
    s' = { ...s, lateHandled: true },
  }
  action lateCompleteReverse = all {
    LATE_POLICY == "reverse", s.status == "disposed", not(s.lateHandled),
    s' = { ...s, lateHandled: true },
  }
  action lateCompleteNaive = all {
    LATE_POLICY == "naive", s.status == "disposed", not(s.lateHandled),
    s' = { ...s, lateHandled: true, status: "completed", everCompleted: true },
  }

  action step = any {
    tick, completeNormally, startClaim, finishClaim, doEffect, recordEffect, finishDispose,
    crashAndRecover, lateCompleteDiscard, lateCompleteReverse, lateCompleteNaive,
    all { true, s' = s },
  }

  // ───────────── 规则：必须一直成立的话 ─────────────

  /// 规则一：完成和处置只能认一个（对应 S36 的 R2、R6）。
  val raceExclusive = not (s.everCompleted and s.everChoseDispose)

  /// 规则二：处置的副作用（释放资源）最多执行一次，进程中途没了也不会多做一次（落地新增，来自支付系统的教训）。
  val noDoubleRelease = s.released <= 1

  /// 规则三：到期未处置这件事一旦发生，框架必须还记得（期限落盘，不能全靠内存定时器，落地新增）。
  val deadlineSurvivesCrash = (s.expired and s.status == "pending") implies s.jKnown

  /// 规则四：一旦真正处置完，框架自己的状态不会又变回「完成」（迟到的完成信号必须有明确结论，落地新增）。
  val stayDisposedAfterDisposal = s.everReachedDisposed implies (s.status != "completed")

  val allRules = and { raceExclusive, noDoubleRelease, deadlineSurvivesCrash, stayDisposedAfterDisposal }

  // ───────────── 探针 ─────────────

  /// 探针：「处置回调的作者会假设，一旦判定放弃处置，现实世界就不会再传来『其实完成了』的信号。」
  /// 这句话几乎总是被推翻：迟到的信号现实里就是会来，所以必须有第 4 节里那种明确的处理策略，不能假装不会发生。
  val noLateSignalAssumed = s.everChoseDispose implies not(s.lateHandled)
}

// ───────────── 几种落地方式，各查一遍 ─────────────

// 好的：到期先复查一遍再写回；期限和处置进度落盘，先记后做且立刻记下效果；迟到信号走冲正。
module S36_ok {
  import RequestDeadline(CALLBACK_MAY_DISCOVER_HANDLED = true, ENGINE_RECHECKS = true,
    JOURNAL = "intent-first", CRASHES = 2, LATE_POLICY = "reverse").*
}
// 坏的：到期不复查，直接写回处置结果，哪怕请求这时候已经完成了。
module S36_no_recheck {
  import RequestDeadline(CALLBACK_MAY_DISCOVER_HANDLED = true, ENGINE_RECHECKS = false,
    JOURNAL = "intent-first", CRASHES = 2, LATE_POLICY = "reverse").*
}
// 坏的：先做处置动作、做完才记录。进程在「做完」和「记录」之间没了，重启后以为什么都没发生，重做一次。
module S36_effect_first {
  import RequestDeadline(CALLBACK_MAY_DISCOVER_HANDLED = false, ENGINE_RECHECKS = true,
    JOURNAL = "effect-first", CRASHES = 2, LATE_POLICY = "discard").*
}
// 坏的：期限只记在内存定时器上。进程一没，期限整个被忘掉，这个请求以后再也不会被处置。
module S36_memory_only {
  import RequestDeadline(CALLBACK_MAY_DISCOVER_HANDLED = false, ENGINE_RECHECKS = true,
    JOURNAL = "memory", CRASHES = 1, LATE_POLICY = "discard").*
}
// 坏的：迟到的完成信号被当成什么都没发生过，直接把已经处置过的请求标成完成。
module S36_naive_late {
  import RequestDeadline(CALLBACK_MAY_DISCOVER_HANDLED = false, ENGINE_RECHECKS = true,
    JOURNAL = "intent-first", CRASHES = 0, LATE_POLICY = "naive").*
}

// ═════════════════════════════════════════════════════════════════════════════
// 变体 S37：心跳与租约
//
// 盯的不是一次会结束的请求，而是一个长期存在的对方（持锁者、服务实例、会话）。
// 它要定期续约，或者留下「还在往前走」的记号；框架的检查者周期巡视，过期没动静
// 就统一处置（这里简化成「收回」）。
// ═════════════════════════════════════════════════════════════════════════════

module HeartbeatLease {

  // ───────────── 业务填的（扩展点） ─────────────

  // 多久没动静算过期的阈值。业务只填这个数，续约或者「有进展」怎么判断不影响这里的规则。
  const THRESHOLD: int

  // ───────────── 落地时要定的事 ─────────────

  // 收回之前，框架是不是用纪元号（每收回一次就加一）挡住旧持有者迟到的操作。
  const FENCING: bool

  // 真正执行收回动作之前，是不是重新确认一遍「现在还符合收回条件、还没被别人收走」。
  const RECHECK_BEFORE_APPLY: bool

  // 负责检查的一方自己在「收回做了一半」时没了，回来之后认不认得这个半成品、能不能接着做完。
  const CHECKER_RESUMES_INTERMEDIATE: bool

  // 同时有几个检查实例在跑（多个实例同时扫描，同一个过期只能被处置一次）。
  const SCANNERS: int

  // 检查者自己中途没了，最多几次。
  const CRASHES: int

  // ───────────── 对扩展点的假设 ─────────────
  // · 续约入口是幂等的只读刷新，不做业务动作，随时可以重复调用。
  // · 收回动作本身必须可以被重做（这里直接体现在：收回拆成两步，第二步可以在
  //   进程重启后单独补上，而不需要重新判断一次「该不该收回」）。

  // ───────────── 状态 ─────────────

  type State = {
    epoch: int,             // 纪元号，每收回一次加一
    ticks: int,             // 距上次续约过了几格（有界）
    status: str,            // "held" | "reclaiming" | "reclaimed"
    decided: int,           // 有几个检查实例已经决定要收回、还没真正动手（并发窗口）
    staleAccepted: bool,    // 旧持有者迟到的续约被错误地当真了
    reclaimCount: int,      // 收回的副作用真正执行了几次：正确应当 <= 1
    evictedLiveHolder: bool,// 明明刚续约过（没过期），却被收回了
    crashedMidReclaim: bool,// 检查者在「收回做了一半」时没了
    crashesLeft: int,
  }

  var s: State

  // ───────────── 框架：固定的流程 ─────────────

  action init = s' = {
    epoch: 0, ticks: 0, status: "held", decided: 0,
    staleAccepted: false, reclaimCount: 0, evictedLiveHolder: false,
    crashedMidReclaim: false, crashesLeft: CRASHES,
  }

  // 时间走了一格。
  action tick = all {
    s.status == "held", s.ticks < 3,
    s' = { ...s, ticks: s.ticks + 1 },
  }

  // 真正的持有者按时续约（或者留下了新的进展记号），计数清零。
  action renew = all {
    s.status == "held",
    s' = { ...s, ticks: 0 },
  }

  // 旧持有者迟到的续约请求送到了，带着老的纪元号（这里固定写成 0）。
  // 只有纪元号已经变了（说明真的被收回过）才谈得上「迟到」。
  action staleRenewAttempt = all {
    s.epoch != 0, not(s.staleAccepted),
    s' = if (FENCING)
           s  // 纪元号对不上，框架直接拒绝，什么都不改
         else
           { ...s, status: "held", ticks: 0, staleAccepted: true },  // 没检查纪元号，误当成有效续约
  }

  // 检查者发现看起来已经过期，决定要收回（这一步本身只是「决定」，还没真正动手）。
  action scannerDecide = all {
    s.status == "held", s.ticks >= THRESHOLD, s.decided < SCANNERS,
    s' = { ...s, decided: s.decided + 1 },
  }

  // 真正动手收回。R5、R6：动手之前要复查一遍是不是还符合条件、还没被抢先收走。
  action scannerApply = {
    val stillExpired = s.status == "held" and s.ticks >= THRESHOLD
    val proceed = if (RECHECK_BEFORE_APPLY) stillExpired else true
    all {
      s.decided > 0,
      s' = if (not(proceed))
             { ...s, decided: s.decided - 1 }  // 复查发现不该收了（已被续约，或已被别的实例收走），白跑一趟
           else
             { ...s, decided: s.decided - 1, status: "reclaiming", epoch: s.epoch + 1,
               reclaimCount: s.reclaimCount + 1,
               evictedLiveHolder: s.evictedLiveHolder or (s.ticks == 0) },
    }
  }

  // 收回动作本身是两步（动手、收尾），这样进程重启后能从「做了一半」接着做。
  action applyFinish = all {
    s.status == "reclaiming",
    not(s.crashedMidReclaim) or CHECKER_RESUMES_INTERMEDIATE,
    s' = { ...s, status: "reclaimed" },
  }

  // 检查者在「收回做了一半」时没了。
  action crash = all {
    s.crashesLeft > 0, s.status == "reclaiming",
    s' = { ...s, crashesLeft: s.crashesLeft - 1, crashedMidReclaim: true },
  }

  action step = any {
    tick, renew, staleRenewAttempt, scannerDecide, scannerApply, applyFinish, crash,
    all { true, s' = s },
  }

  // ───────────── 规则：必须一直成立的话 ─────────────

  /// 规则一：纪元号挡住旧持有者迟到的操作，不会出现两个人同时在用（对应 R1、R4）。
  val fencingRejectsStale = not(s.staleAccepted)

  /// 规则二：同一次过期只被收回一次，多个检查实例同时跑也一样（落地新增，并发场景）。
  val reclaimAtMostOnce = s.reclaimCount <= 1

  /// 规则三：检查者自己没了不会让收回永远卡在「做了一半」（对应 R3：检查者归框架持有，落地新增：crash 恢复）。
  val neverStuck = not (s.crashedMidReclaim and not(CHECKER_RESUMES_INTERMEDIATE) and s.status == "reclaiming")

  /// 规则四：刚续约过、没过期的对象不会被误收回（对应 R5：摘下之前必须复查）。
  val noEvictLiveHolder = not(s.evictedLiveHolder)

  val allRules = and { fencingRejectsStale, reclaimAtMostOnce, neverStuck, noEvictLiveHolder }
}

// ───────────── 几种落地方式，各查一遍 ─────────────

// 好的：纪元号校验、动手前复查、检查者认得「做了一半」的半成品。
module S37_ok {
  import HeartbeatLease(THRESHOLD = 2, FENCING = true, RECHECK_BEFORE_APPLY = true,
    CHECKER_RESUMES_INTERMEDIATE = true, SCANNERS = 2, CRASHES = 1).*
}
// 坏的：不校验纪元号，旧持有者迟到的续约被当真，出现两个人同时在用。
module S37_no_fencing {
  import HeartbeatLease(THRESHOLD = 2, FENCING = false, RECHECK_BEFORE_APPLY = true,
    CHECKER_RESUMES_INTERMEDIATE = true, SCANNERS = 2, CRASHES = 1).*
}
// 坏的：动手之前不复查。两个检查实例并发收回同一个对象，或者对方刚续约过也照收不误。
module S37_no_recheck {
  import HeartbeatLease(THRESHOLD = 2, FENCING = true, RECHECK_BEFORE_APPLY = false,
    CHECKER_RESUMES_INTERMEDIATE = true, SCANNERS = 2, CRASHES = 0).*
}
// 坏的：检查者自己没了的时候正好收回做了一半；它不认得这个半成品，收回永远卡住。
module S37_no_resume {
  import HeartbeatLease(THRESHOLD = 2, FENCING = true, RECHECK_BEFORE_APPLY = true,
    CHECKER_RESUMES_INTERMEDIATE = false, SCANNERS = 1, CRASHES = 1).*
}

// ───────────── 检查清单：check.py 读这些行，逐条跑并和预期比对 ─────────────
// S36 请求期限与超时处置
// @check S36_ok allRules ok
// @check S36_ok noLateSignalAssumed violation
// @check S36_no_recheck raceExclusive violation
// @check S36_no_recheck noDoubleRelease ok
// @check S36_no_recheck deadlineSurvivesCrash ok
// @check S36_no_recheck stayDisposedAfterDisposal ok
// @check S36_effect_first noDoubleRelease violation
// @check S36_effect_first raceExclusive violation
// @check S36_effect_first deadlineSurvivesCrash ok
// @check S36_effect_first stayDisposedAfterDisposal ok
// @check S36_memory_only deadlineSurvivesCrash violation
// @check S36_memory_only raceExclusive violation
// @check S36_memory_only noDoubleRelease ok
// @check S36_memory_only stayDisposedAfterDisposal ok
// @check S36_naive_late stayDisposedAfterDisposal violation
// @check S36_naive_late raceExclusive violation
// @check S36_naive_late noDoubleRelease ok
// @check S36_naive_late deadlineSurvivesCrash ok
// S37 心跳与租约
// @check S37_ok allRules ok
// @check S37_no_fencing fencingRejectsStale violation
// @check S37_no_fencing reclaimAtMostOnce violation
// @check S37_no_fencing neverStuck ok
// @check S37_no_fencing noEvictLiveHolder ok
// @check S37_no_recheck reclaimAtMostOnce violation
// @check S37_no_recheck noEvictLiveHolder violation
// @check S37_no_recheck fencingRejectsStale ok
// @check S37_no_recheck neverStuck ok
// @check S37_no_resume neverStuck violation
// @check S37_no_resume fencingRejectsStale ok
// @check S37_no_resume reclaimAtMostOnce ok
// @check S37_no_resume noEvictLiveHolder ok
