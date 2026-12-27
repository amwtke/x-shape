// -*- mode: Bluespec; -*-
// 构形 X16「期限与心跳」的形式化描述。两个变体各一个模块：
//   RequestDeadline  S36 请求期限与超时处置（盯一次请求：发出去就计时，完成和到期只认先到的那个）
//   HeartbeatLease   S37 心跳与租约（盯一个长期存在的对方：定期报到，过期没动静就收回它占的东西）
//   SelfRenew        S37 的另一种站位「自己去续」（被盯的一方自己定时续约）
//   ActiveProbe      S37 的另一种站位「主动去探」（盯的一方自己定时去问）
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

// ═════════════════════════════════════════════════════════════════════════════
// S37 的另一种站位：自己去续（卡上 R9–R13，硬规则 9、10）
//
// 「我」是被盯的一方，定时向对方发续约。对方按自己收到的时刻计时，过期就不认。
// 时间是有界的小计数，「我」和对方的钟走得一样快。一次只有一个调用在路上。
// 正常的消息一格之内到；「挂住」的调用永远不回，只能靠单次时限放弃。
// ═════════════════════════════════════════════════════════════════════════════

module SelfRenew {

  // ───────────── 业务填的 ─────────────
  const TTL: int                    // 对方认定过期要多少格
  const INTERVAL: int               // 隔几格发一次续约
  const CALL_LIMIT: int             // 单次调用的时限
  const MARGIN: int                 // 离上次续成超过 TTL - MARGIN 就自己停手

  // ───────────── 落地时要定的事 ─────────────
  const BASIS_IS_SEND: bool         // 续成的起点按发出时刻记（否则按收到回答的时刻）
  const SELF_STOP: bool             // 续不上会不会自己停手
  const UNREACHABLE_IS_EVICTED: bool  // 错误写法：连不上当成已被摘
  const UNKNOWN_IS_UNREACHABLE: bool  // 错误写法：「不认识」当成一次连不上
  const REREGISTER_FIRST: bool      // 被告知不认识后，登记成功之前不干身份活
  const DISABLED_IS_UNKNOWN: bool   // 错误写法：「被停用」当成「不认识」去重新登记
  const DISABLED_STOPS_WORK: bool   // 被告知停用，当下就停身份活
  const WRITER_CHECKS_IDENTITY: bool  // 身份活落下去的那一步，核对对方现在认不认这个身份

  // ───────────── 环境：最多坏几次 ─────────────
  const HANGS: int                  // 最多几个调用挂住
  const FORGETS: int                // 对方最多忘掉我几次（重启、被人手工摘掉）
  const DISABLES: int               // 对方最多停用我几次（停用后可以解除）

  type State = {
    // 对方
    cKnown: bool, cAge: int, cEpoch: int, cDisabled: bool,
    // 我
    registered: bool, myEpoch: int, sAge: int, needReg: bool,
    toldUnknown: bool, toldDisabled: bool, sinceSend: int,
    // 在路上的调用
    call: str,          // "none" | "sent" | "replied" | "hung"
    kind: str,          // "register" | "renew"
    answer: str,        // "ok" | "unknown" | "disabled" | ""
    ansEpoch: int, callAge: int,
    // 身份活：查过「我还有效」、还没落下去
    working: bool, workEpoch: int,
    // 坏事记号
    expiredAlive: bool, gaveUpEarly: bool, regWhileDisabled: bool, badWrite: bool,
    hangsLeft: int, forgetsLeft: int, disablesLeft: int,
  }

  var s: State

  def minOf(a: int, b: int): int = if (a < b) a else b

  /// 「我现在还算数吗」：身份活开工前问这一句。
  def believesIn(x: State): bool = and {
    x.registered,
    not(x.needReg and REREGISTER_FIRST),
    not(SELF_STOP) or x.sAge < TTL - MARGIN,
    not(x.toldDisabled and DISABLED_STOPS_WORK),
  }
  val cValid = s.cKnown and s.cAge < TTL

  action init = s' = {
    cKnown: false, cAge: TTL, cEpoch: 0, cDisabled: false,
    registered: false, myEpoch: 0, sAge: TTL, needReg: true,
    toldUnknown: false, toldDisabled: false, sinceSend: INTERVAL,
    call: "none", kind: "register", answer: "", ansEpoch: 0, callAge: 0,
    working: false, workEpoch: 0,
    expiredAlive: false, gaveUpEarly: false, regWhileDisabled: false, badWrite: false,
    hangsLeft: HANGS, forgetsLeft: FORGETS, disablesLeft: DISABLES,
  }

  // 时间走一格。定时器到点了要先发；正常消息一格内要到；到了时限要先放弃。
  action tick = all {
    not(s.call == "none" and s.sinceSend >= INTERVAL),
    not((s.call == "sent" or s.call == "replied") and s.callAge >= 1),
    not(s.call != "none" and s.callAge >= CALL_LIMIT),
    s' = { ...s,
      cAge: minOf(s.cAge + 1, TTL), sAge: minOf(s.sAge + 1, TTL),
      callAge: if (s.call == "none") 0 else minOf(s.callAge + 1, CALL_LIMIT),
      sinceSend: minOf(s.sinceSend + 1, INTERVAL),
      expiredAlive: s.expiredAlive or (s.cKnown and s.cAge + 1 == TTL),
    },
  }

  // 定时发。要登记还是续约由手上的记号决定；被停用期间只续约打听。
  action send = {
    val k = if (s.needReg and not(s.toldDisabled and not(DISABLED_IS_UNKNOWN))) "register" else "renew"
    all {
      s.call == "none", s.sinceSend >= INTERVAL,
      s' = { ...s, call: "sent", kind: k, answer: "", callAge: 0, sinceSend: 0,
             regWhileDisabled: s.regWhileDisabled or (k == "register" and s.toldDisabled) },
    }
  }

  // 对方收到并处理。计时从它收到的这一刻起。
  action centerHandle = all {
    s.call == "sent",
    s' =
      if (s.cDisabled) { ...s, call: "replied", answer: "disabled" }
      else if (s.kind == "register")
        { ...s, call: "replied", answer: "ok", cKnown: true, cAge: 0,
          cEpoch: s.cEpoch + 1, ansEpoch: s.cEpoch + 1 }
      else if (s.cKnown and s.cAge < TTL)
        { ...s, call: "replied", answer: "ok", cAge: 0, ansEpoch: s.cEpoch }
      else { ...s, call: "replied", answer: "unknown", cKnown: false },
  }

  // 回答到了，框架按回答分派。
  action receive = {
    val basis = if (BASIS_IS_SEND) s.callAge else 0
    val done = { ...s, call: "none", answer: "", callAge: 0, ansEpoch: 0 }
    all {
      s.call == "replied",
      s' =
        if (s.answer == "ok")
          { ...done, sAge: basis, toldDisabled: false,
            registered: true,
            myEpoch: if (s.kind == "register") s.ansEpoch else s.myEpoch,
            needReg: if (s.kind == "register") false else s.needReg,
            toldUnknown: if (s.kind == "register") false else s.toldUnknown }
        else if (s.answer == "unknown")
          { ...done, toldUnknown: true, toldDisabled: false,
            needReg: s.needReg or not(UNKNOWN_IS_UNREACHABLE) }
        else
          { ...done, toldDisabled: true, needReg: s.needReg or DISABLED_IS_UNKNOWN },
    }
  }

  // 调用挂住：再也不会有回答（请求丢了，或回答丢了）。
  action hang = all {
    s.hangsLeft > 0, s.call == "sent" or s.call == "replied",
    s' = { ...s, call: "hung", answer: "", ansEpoch: 0, hangsLeft: s.hangsLeft - 1 },
  }

  // 到了单次时限，按「连不上」处理。
  action giveUp = all {
    s.call == "hung", s.callAge >= CALL_LIMIT,
    s' = { ...s, call: "none", callAge: 0,
           needReg: s.needReg or UNREACHABLE_IS_EVICTED,
           gaveUpEarly: s.gaveUpEarly or
             (UNREACHABLE_IS_EVICTED and cValid and believesIn(s)) },
  }

  // 身份活分两步：查「我还算数」，过一会儿写下去。中间可能卡很久。
  action startWork = all {
    not(s.working), believesIn(s),
    s' = { ...s, working: true, workEpoch: s.myEpoch },
  }
  action finishWork = {
    val current = cValid and not(s.cDisabled) and s.workEpoch == s.cEpoch
    all {
      s.working,
      s' = { ...s, working: false, workEpoch: 0,
             badWrite: s.badWrite or (not(WRITER_CHECKS_IDENTITY) and not(current)) },
    }
  }

  action centerForgets = all {
    s.forgetsLeft > 0, s.cKnown,
    s' = { ...s, cKnown: false, forgetsLeft: s.forgetsLeft - 1 },
  }
  action centerDisables = all {
    s.disablesLeft > 0, not(s.cDisabled),
    s' = { ...s, cDisabled: true, cKnown: false, disablesLeft: s.disablesLeft - 1 },
  }
  action centerEnables = all {
    s.cDisabled,
    s' = { ...s, cDisabled: false },
  }

  action step = any {
    tick, send, centerHandle, receive, hang, giveUp, startWork, finishWork,
    centerForgets, centerDisables, centerEnables,
    all { true, s' = s },
  }

  // ───────────── 规则 ─────────────

  /// R9、硬规则 9：最多挂住一次调用时，活着又连得上的我不会被对方判过期。
  val aliveNotExpired = (HANGS - s.hangsLeft <= 1) implies not(s.expiredAlive)

  /// R10、R13：对方那边已经到期，我这边就不能还认为自己有效。
  val notTrustedPastExpiry = believesIn(s) implies s.cAge < TTL

  /// R11：只是连不上，对方还认我、时间也没到，不能就当自己被摘了。
  val noNeedlessGiveUp = not(s.gaveUpEarly)

  /// R11、R12：被告知不认识以后，登记成功之前不干身份活。
  val noWorkAfterToldUnknown = s.toldUnknown implies not(believesIn(s))

  /// 硬规则 10：知道自己被停用，就不发登记。
  val noRegisterWhileDisabled = not(s.regWhileDisabled)

  /// 知道自己被停用，就不干身份活（卡上没写）。
  val noWorkWhileDisabled = s.toldDisabled implies not(believesIn(s))

  /// 固定流程第 6 步：旧身份下的活不能接着算数。
  val noBadWrite = not(s.badWrite)

  val allRules = and {
    aliveNotExpired, notTrustedPastExpiry, noNeedlessGiveUp, noWorkAfterToldUnknown,
    noRegisterWhileDisabled, noWorkWhileDisabled, noBadWrite,
  }

  // ───────────── 探针 ─────────────

  /// 「干活的人会假设：我认为自己有效，对方就一定还认我。」
  val believingMeansKnown = believesIn(s) implies s.cKnown
}

module S37R_ok {
  import SelfRenew(TTL = 6, INTERVAL = 2, CALL_LIMIT = 1, MARGIN = 1, BASIS_IS_SEND = true,
    SELF_STOP = true, UNREACHABLE_IS_EVICTED = false, UNKNOWN_IS_UNREACHABLE = false,
    REREGISTER_FIRST = true, DISABLED_IS_UNKNOWN = false, DISABLED_STOPS_WORK = true,
    WRITER_CHECKS_IDENTITY = true, HANGS = 3, FORGETS = 1, DISABLES = 1).*
}
// 坏的：间隔不短于有效期。
module S37R_interval_too_long {
  import SelfRenew(TTL = 6, INTERVAL = 6, CALL_LIMIT = 1, MARGIN = 1, BASIS_IS_SEND = true,
    SELF_STOP = true, UNREACHABLE_IS_EVICTED = false, UNKNOWN_IS_UNREACHABLE = false,
    REREGISTER_FIRST = true, DISABLED_IS_UNKNOWN = false, DISABLED_STOPS_WORK = true,
    WRITER_CHECKS_IDENTITY = true, HANGS = 0, FORGETS = 0, DISABLES = 0).*
}
// 间隔取有效期的三分之二（NFS 的取法），连不上就等下一轮：丢一次就过期。
module S37R_interval_two_thirds {
  import SelfRenew(TTL = 6, INTERVAL = 4, CALL_LIMIT = 1, MARGIN = 1, BASIS_IS_SEND = true,
    SELF_STOP = true, UNREACHABLE_IS_EVICTED = false, UNKNOWN_IS_UNREACHABLE = false,
    REREGISTER_FIRST = true, DISABLED_IS_UNKNOWN = false, DISABLED_STOPS_WORK = true,
    WRITER_CHECKS_IDENTITY = true, HANGS = 1, FORGETS = 0, DISABLES = 0).*
}
// 坏的：单次时限比间隔长，一个挂住的调用堵住后面的续约。
module S37R_long_timeout {
  import SelfRenew(TTL = 6, INTERVAL = 2, CALL_LIMIT = 5, MARGIN = 1, BASIS_IS_SEND = true,
    SELF_STOP = true, UNREACHABLE_IS_EVICTED = false, UNKNOWN_IS_UNREACHABLE = false,
    REREGISTER_FIRST = true, DISABLED_IS_UNKNOWN = false, DISABLED_STOPS_WORK = true,
    WRITER_CHECKS_IDENTITY = true, HANGS = 1, FORGETS = 0, DISABLES = 0).*
}
// 坏的：起点按收到回答的时刻记（余量为 0 时露出来）。
module S37R_reply_basis {
  import SelfRenew(TTL = 6, INTERVAL = 2, CALL_LIMIT = 1, MARGIN = 0, BASIS_IS_SEND = false,
    SELF_STOP = true, UNREACHABLE_IS_EVICTED = false, UNKNOWN_IS_UNREACHABLE = false,
    REREGISTER_FIRST = true, DISABLED_IS_UNKNOWN = false, DISABLED_STOPS_WORK = true,
    WRITER_CHECKS_IDENTITY = true, HANGS = 3, FORGETS = 0, DISABLES = 0).*
}
// 坏的：续不上也不停手。
module S37R_no_self_stop {
  import SelfRenew(TTL = 6, INTERVAL = 2, CALL_LIMIT = 1, MARGIN = 1, BASIS_IS_SEND = true,
    SELF_STOP = false, UNREACHABLE_IS_EVICTED = false, UNKNOWN_IS_UNREACHABLE = false,
    REREGISTER_FIRST = true, DISABLED_IS_UNKNOWN = false, DISABLED_STOPS_WORK = true,
    WRITER_CHECKS_IDENTITY = true, HANGS = 3, FORGETS = 0, DISABLES = 0).*
}
// 坏的：连不上当成已被摘。
module S37R_unreachable_is_evicted {
  import SelfRenew(TTL = 6, INTERVAL = 2, CALL_LIMIT = 1, MARGIN = 1, BASIS_IS_SEND = true,
    SELF_STOP = true, UNREACHABLE_IS_EVICTED = true, UNKNOWN_IS_UNREACHABLE = false,
    REREGISTER_FIRST = true, DISABLED_IS_UNKNOWN = false, DISABLED_STOPS_WORK = true,
    WRITER_CHECKS_IDENTITY = true, HANGS = 1, FORGETS = 0, DISABLES = 0).*
}
// 坏的：「不认识」当成连不上。
module S37R_unknown_is_unreachable {
  import SelfRenew(TTL = 6, INTERVAL = 2, CALL_LIMIT = 1, MARGIN = 1, BASIS_IS_SEND = true,
    SELF_STOP = true, UNREACHABLE_IS_EVICTED = false, UNKNOWN_IS_UNREACHABLE = true,
    REREGISTER_FIRST = true, DISABLED_IS_UNKNOWN = false, DISABLED_STOPS_WORK = true,
    WRITER_CHECKS_IDENTITY = true, HANGS = 0, FORGETS = 1, DISABLES = 0).*
}
// 坏的：被告知不认识了，先接着干活，登记放在后面。
module S37R_work_before_reregister {
  import SelfRenew(TTL = 6, INTERVAL = 2, CALL_LIMIT = 1, MARGIN = 1, BASIS_IS_SEND = true,
    SELF_STOP = true, UNREACHABLE_IS_EVICTED = false, UNKNOWN_IS_UNREACHABLE = false,
    REREGISTER_FIRST = false, DISABLED_IS_UNKNOWN = false, DISABLED_STOPS_WORK = true,
    WRITER_CHECKS_IDENTITY = true, HANGS = 0, FORGETS = 1, DISABLES = 0).*
}
// 坏的：「被停用」当成「不认识」，马上去重新登记。
module S37R_disabled_is_unknown {
  import SelfRenew(TTL = 6, INTERVAL = 2, CALL_LIMIT = 1, MARGIN = 1, BASIS_IS_SEND = true,
    SELF_STOP = true, UNREACHABLE_IS_EVICTED = false, UNKNOWN_IS_UNREACHABLE = false,
    REREGISTER_FIRST = true, DISABLED_IS_UNKNOWN = true, DISABLED_STOPS_WORK = true,
    WRITER_CHECKS_IDENTITY = true, HANGS = 0, FORGETS = 0, DISABLES = 1).*
}
// 照卡上写的做：被停用只照常续约，身份活等「超过有效期减余量」才停。
module S37R_disabled_keeps_working {
  import SelfRenew(TTL = 6, INTERVAL = 2, CALL_LIMIT = 1, MARGIN = 1, BASIS_IS_SEND = true,
    SELF_STOP = true, UNREACHABLE_IS_EVICTED = false, UNKNOWN_IS_UNREACHABLE = false,
    REREGISTER_FIRST = true, DISABLED_IS_UNKNOWN = false, DISABLED_STOPS_WORK = false,
    WRITER_CHECKS_IDENTITY = true, HANGS = 0, FORGETS = 0, DISABLES = 1).*
}
// 只靠自己停手，写下去的那一步不核对身份。
module S37R_no_writer_check {
  import SelfRenew(TTL = 6, INTERVAL = 2, CALL_LIMIT = 1, MARGIN = 1, BASIS_IS_SEND = true,
    SELF_STOP = true, UNREACHABLE_IS_EVICTED = false, UNKNOWN_IS_UNREACHABLE = false,
    REREGISTER_FIRST = true, DISABLED_IS_UNKNOWN = false, DISABLED_STOPS_WORK = true,
    WRITER_CHECKS_IDENTITY = false, HANGS = 3, FORGETS = 0, DISABLES = 0).*
}

// ═════════════════════════════════════════════════════════════════════════════
// S37 的另一种站位：主动去探（卡上 R14–R17，硬规则 11）
//
// 名单上只有一个对象，所以「它被摘了」就是「全部摘光」。探测和真实请求都记在
// 同一张「在路上」的表里，按发出先后排；回来的先后不限。对方什么时候作答和
// 结果什么时候送到是两步，中间对方可能已经变了。到了时限还没送到的要么送到、
// 要么按不通算。
// ═════════════════════════════════════════════════════════════════════════════

module ActiveProbe {

  // ───────────── 业务填的 ─────────────
  const INTERVAL: int               // 隔几格探一次
  const TIMEOUT: int                // 单次探测和请求的时限
  const THRESHOLD: int              // 连着几次不通才摘

  // ───────────── 落地时要定的事 ─────────────
  const CLEAR_ON_SUCCESS: bool      // 通一次把失败计数清零
  const PROBE_EJECTED: bool         // 摘掉的照样探
  const FALLBACK_WHEN_EMPTY: bool   // 错误写法：全部摘光时退回全名单
  const VOID_STALE: str             // 比已记下的结果发得早、结论又相反的："none" 照记 | "probes" 只作废探测的 | "all" 都作废
  const SKIP_PROBE: str             // 到点时省掉探测："never" | "recent_ok" 近期成功过 | "recent_traffic" 近期发过请求
  const TRAFFIC_COUNTS: bool        // 真实请求的结果记不记进同一份状态

  // ───────────── 环境 ─────────────
  const TRAFFIC: bool               // 有没有真实请求
  const FLIPS: int                  // 对方最多变几次（好变坏、坏变好）
  const BLIPS: int                  // 对方好好的、却回一次不通，最多几次

  // res: "sent"|"ok"|"fail"|"hung"
  // beaten：比它发得晚的调用已经记下的结果（""|"ok"|"fail"）
  type Item = { kind: str, res: str, age: int, beaten: str }

  type State = {
    up: bool,
    fails: int, ejected: bool,
    streak: int,                    // 真实的「连续不通」次数
    items: List[Item],
    sinceProbe: int, sinceOk: int, sinceTraffic: int,
    goodFor: int,                   // 对方好着、且没记到任何不通，有多久了
    deadFor: int,                   // 对方坏着有多久了
    earlyEject: bool, staleApplied: bool, sentToEjected: bool,
    flipsLeft: int, blipsLeft: int,
  }

  var s: State

  def minOf(a: int, b: int): int = if (a < b) a else b

  // 够长的时间：连摘带放都该做完了
  pure val SETTLE = (THRESHOLD + 2) * INTERVAL + minOf(TIMEOUT, INTERVAL * 2)
  def countOf(k: str): int = s.items.select(x => x.kind == k).length()
  val probeDue = s.sinceProbe >= INTERVAL and countOf("probe") < 2 and (PROBE_EJECTED or not(s.ejected))

  action init = s' = {
    up: true, fails: 0, ejected: false, streak: 0, items: List(),
    sinceProbe: INTERVAL, sinceOk: INTERVAL, sinceTraffic: INTERVAL, goodFor: 0, deadFor: 0,
    earlyEject: false, staleApplied: false, sentToEjected: false,
    flipsLeft: FLIPS, blipsLeft: BLIPS,
  }

  action tick = all {
    not(probeDue),
    s.items.indices().forall(i => s.items[i].age < TIMEOUT),
    s' = { ...s,
      items: s.items.foldl(List(), (acc, x) => acc.append({ ...x, age: minOf(x.age + 1, TIMEOUT) })),
      sinceProbe: minOf(s.sinceProbe + 1, INTERVAL),
      sinceOk: minOf(s.sinceOk + 1, INTERVAL),
      sinceTraffic: minOf(s.sinceTraffic + 1, INTERVAL),
      goodFor: if (s.up) minOf(s.goodFor + 1, SETTLE) else 0,
      deadFor: if (s.up) 0 else minOf(s.deadFor + 1, SETTLE),
    },
  }

  // 定时器到点：发探测，或者按省探测的规矩跳过这一次。
  action probe = {
    val skip = or {
      SKIP_PROBE == "recent_ok" and s.sinceOk < INTERVAL and not(s.ejected),
      SKIP_PROBE == "recent_traffic" and s.sinceTraffic < INTERVAL,
    }
    all {
      probeDue,
      s' = { ...s, sinceProbe: 0,
             items: if (skip) s.items
                    else s.items.append({ kind: "probe", res: "sent", age: 0, beaten: "" }) },
    }
  }

  // 发一个真实请求。只从可用名单里挑；名单空了要么报错（什么都不发），要么退回全名单。
  action request = all {
    TRAFFIC, countOf("request") < 1, s.sinceTraffic >= 1,
    not(s.ejected) or FALLBACK_WHEN_EMPTY,
    s' = { ...s, sinceTraffic: 0, sentToEjected: s.sentToEjected or s.ejected,
           items: s.items.append({ kind: "request", res: "sent", age: 0, beaten: "" }) },
  }

  // 对方作答（或者不作答）。
  action answer = {
    nondet i = 0.to(2).oneOf()
    nondet r = Set("ok", "fail", "hung").oneOf()
    all {
      i < s.items.length(), s.items[i].res == "sent",
      if (s.up) (r == "ok" or (r == "fail" and s.blipsLeft > 0))
      else (r == "fail" or r == "hung"),
      s' = { ...s, items: s.items.replaceAt(i, { ...s.items[i], res: r }),
             blipsLeft: if (s.up and r == "fail") s.blipsLeft - 1 else s.blipsLeft },
    }
  }

  // 把第 i 个调用的结果记下来，并给比它发得早、还没回来的调用记上这个结论。
  def record(i: int, ok: bool): State = {
    val x = s.items[i]
    val counts = x.kind == "probe" or TRAFFIC_COUNTS
    val value = if (ok) "ok" else "fail"
    val outdated = x.beaten != "" and x.beaten != value      // 过时，而且和较新的结论相反
    val voided = outdated and (VOID_STALE == "all" or (VOID_STALE == "probes" and x.kind == "probe"))
    val older = s.items.slice(0, i).foldl(List(), (acc, y) =>
      acc.append(if (counts and not(voided)) { ...y, beaten: value } else y))
    val rest = older.concat(s.items.slice(i + 1, s.items.length()))
    val base = { ...s, items: rest }
    if (not(counts) or voided) base
    else if (ok)
      { ...base, fails: if (CLEAR_ON_SUCCESS) 0 else s.fails, streak: 0, ejected: false, sinceOk: 0,
        staleApplied: s.staleApplied or outdated }
    else {
      val f = minOf(s.fails + 1, THRESHOLD)
      val k = minOf(s.streak + 1, 2)
      val out = f >= THRESHOLD
      { ...base, fails: f, streak: k, ejected: s.ejected or out, goodFor: 0,
        earlyEject: s.earlyEject or (out and not(s.ejected) and k < 2),
        staleApplied: s.staleApplied or outdated }
    }
  }

  action deliver = {
    nondet i = 0.to(2).oneOf()
    all {
      i < s.items.length(), s.items[i].res == "ok" or s.items[i].res == "fail",
      s' = record(i, s.items[i].res == "ok"),
    }
  }

  // 到了时限还没回话，按不通算。
  action timeOut = {
    nondet i = 0.to(2).oneOf()
    all {
      i < s.items.length(), s.items[i].age >= TIMEOUT,
      s.items[i].res == "sent" or s.items[i].res == "hung",
      s' = record(i, false),
    }
  }

  action flip = all {
    s.flipsLeft > 0,
    s' = { ...s, up: not(s.up), flipsLeft: s.flipsLeft - 1, goodFor: 0, deadFor: 0 },
  }

  action step = any {
    tick, probe, request, answer, deliver, timeOut, flip,
    all { true, s' = s },
  }

  // ───────────── 规则 ─────────────

  /// R14：对方坏得够久，一定已经摘掉。
  val deadGetsEjected = s.deadFor >= SETTLE implies s.ejected

  /// R16：对方好得够久（这期间没记到任何不通），一定已经放回。
  val healedComesBack = s.goodFor >= SETTLE implies not(s.ejected)

  /// R15：只有连着两次以上不通才摘。
  val ejectOnlyAfterStreak = not(s.earlyEject)

  /// 固定流程第 6 步：同一份状态，发得早的结果不能把发得晚的结论翻回去。
  val noStaleApplied = not(s.staleApplied)

  /// 硬规则 11：全部摘光时明确报错，不偷偷退回全名单。
  val noSendToEjected = not(s.sentToEjected)

  val allRules = and {
    deadGetsEjected, healedComesBack, ejectOnlyAfterStreak, noStaleApplied, noSendToEjected,
  }
}

module S37P_ok {
  import ActiveProbe(INTERVAL = 2, TIMEOUT = 1, THRESHOLD = 2, CLEAR_ON_SUCCESS = true,
    PROBE_EJECTED = true, FALLBACK_WHEN_EMPTY = false, VOID_STALE = "all", SKIP_PROBE = "never",
    TRAFFIC_COUNTS = true, TRAFFIC = true, FLIPS = 2, BLIPS = 1).*
}
// 好的：近期刚成功过就省掉这次探测。
module S37P_skip_recent_ok {
  import ActiveProbe(INTERVAL = 2, TIMEOUT = 1, THRESHOLD = 2, CLEAR_ON_SUCCESS = true,
    PROBE_EJECTED = true, FALLBACK_WHEN_EMPTY = false, VOID_STALE = "all", SKIP_PROBE = "recent_ok",
    TRAFFIC_COUNTS = true, TRAFFIC = true, FLIPS = 2, BLIPS = 1).*
}
// 坏的：探测没有时限。
module S37P_no_timeout {
  import ActiveProbe(INTERVAL = 2, TIMEOUT = 99, THRESHOLD = 2, CLEAR_ON_SUCCESS = true,
    PROBE_EJECTED = true, FALLBACK_WHEN_EMPTY = false, VOID_STALE = "all", SKIP_PROBE = "never",
    TRAFFIC_COUNTS = true, TRAFFIC = false, FLIPS = 1, BLIPS = 0).*
}
// 坏的：一次不通就摘。
module S37P_one_strike {
  import ActiveProbe(INTERVAL = 2, TIMEOUT = 1, THRESHOLD = 1, CLEAR_ON_SUCCESS = true,
    PROBE_EJECTED = true, FALLBACK_WHEN_EMPTY = false, VOID_STALE = "all", SKIP_PROBE = "never",
    TRAFFIC_COUNTS = true, TRAFFIC = false, FLIPS = 0, BLIPS = 1).*
}
// 坏的：通了不清零，两次不相干的抖动加起来就摘。
module S37P_no_clear {
  import ActiveProbe(INTERVAL = 2, TIMEOUT = 1, THRESHOLD = 2, CLEAR_ON_SUCCESS = false,
    PROBE_EJECTED = true, FALLBACK_WHEN_EMPTY = false, VOID_STALE = "all", SKIP_PROBE = "never",
    TRAFFIC_COUNTS = true, TRAFFIC = false, FLIPS = 0, BLIPS = 2).*
}
// 坏的：摘了就不再探。
module S37P_no_probe_ejected {
  import ActiveProbe(INTERVAL = 2, TIMEOUT = 1, THRESHOLD = 2, CLEAR_ON_SUCCESS = true,
    PROBE_EJECTED = false, FALLBACK_WHEN_EMPTY = false, VOID_STALE = "all", SKIP_PROBE = "never",
    TRAFFIC_COUNTS = true, TRAFFIC = false, FLIPS = 2, BLIPS = 0).*
}
// 坏的：全部摘光时退回全名单。
module S37P_fallback_all {
  import ActiveProbe(INTERVAL = 2, TIMEOUT = 1, THRESHOLD = 2, CLEAR_ON_SUCCESS = true,
    PROBE_EJECTED = true, FALLBACK_WHEN_EMPTY = true, VOID_STALE = "all", SKIP_PROBE = "never",
    TRAFFIC_COUNTS = true, TRAFFIC = true, FLIPS = 2, BLIPS = 1).*
}
// 坏的：时限比间隔长，两次探测叠在一起，回来的结果照记。
module S37P_overlap {
  import ActiveProbe(INTERVAL = 2, TIMEOUT = 3, THRESHOLD = 2, CLEAR_ON_SUCCESS = true,
    PROBE_EJECTED = true, FALLBACK_WHEN_EMPTY = false, VOID_STALE = "none", SKIP_PROBE = "never",
    TRAFFIC_COUNTS = true, TRAFFIC = false, FLIPS = 1, BLIPS = 0).*
}
// 好的：时限比间隔长、两次探测叠着，但过时的相反结果一律作废。
module S37P_overlap_voided {
  import ActiveProbe(INTERVAL = 2, TIMEOUT = 3, THRESHOLD = 2, CLEAR_ON_SUCCESS = true,
    PROBE_EJECTED = true, FALLBACK_WHEN_EMPTY = false, VOID_STALE = "all", SKIP_PROBE = "never",
    TRAFFIC_COUNTS = true, TRAFFIC = true, FLIPS = 1, BLIPS = 0).*
}
// 时限短于间隔，但有真实请求一起改这份状态，回来的结果照记。
module S37P_traffic_overtakes {
  import ActiveProbe(INTERVAL = 2, TIMEOUT = 1, THRESHOLD = 2, CLEAR_ON_SUCCESS = true,
    PROBE_EJECTED = true, FALLBACK_WHEN_EMPTY = false, VOID_STALE = "none", SKIP_PROBE = "never",
    TRAFFIC_COUNTS = true, TRAFFIC = true, FLIPS = 1, BLIPS = 0).*
}
// 只作废过时的探测结果，过时的真实请求结果照记。
module S37P_void_probes_only {
  import ActiveProbe(INTERVAL = 2, TIMEOUT = 1, THRESHOLD = 2, CLEAR_ON_SUCCESS = true,
    PROBE_EJECTED = true, FALLBACK_WHEN_EMPTY = false, VOID_STALE = "probes", SKIP_PROBE = "never",
    TRAFFIC_COUNTS = true, TRAFFIC = true, FLIPS = 1, BLIPS = 0).*
}
// 坏的：近期发过请求就不探了，而请求的结果又不记进状态。
module S37P_skip_on_traffic {
  import ActiveProbe(INTERVAL = 2, TIMEOUT = 1, THRESHOLD = 2, CLEAR_ON_SUCCESS = true,
    PROBE_EJECTED = true, FALLBACK_WHEN_EMPTY = false, VOID_STALE = "all", SKIP_PROBE = "recent_traffic",
    TRAFFIC_COUNTS = false, TRAFFIC = true, FLIPS = 1, BLIPS = 0).*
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
// S37 自己去续
// @check S37R_ok allRules ok
// @check S37R_ok believingMeansKnown violation
// @check S37R_interval_too_long aliveNotExpired violation
// @check S37R_interval_two_thirds aliveNotExpired violation
// @check S37R_long_timeout aliveNotExpired violation
// @check S37R_reply_basis notTrustedPastExpiry violation
// @check S37R_no_self_stop notTrustedPastExpiry violation
// @check S37R_unreachable_is_evicted noNeedlessGiveUp violation
// @check S37R_unknown_is_unreachable noWorkAfterToldUnknown violation
// @check S37R_work_before_reregister noWorkAfterToldUnknown violation
// @check S37R_disabled_is_unknown noRegisterWhileDisabled violation
// @check S37R_disabled_keeps_working noWorkWhileDisabled violation
// @check S37R_no_writer_check noBadWrite violation
// @check S37R_no_writer_check notTrustedPastExpiry ok
// S37 主动去探
// @check S37P_ok allRules ok
// @check S37P_skip_recent_ok allRules ok
// @check S37P_no_timeout deadGetsEjected violation
// @check S37P_one_strike ejectOnlyAfterStreak violation
// @check S37P_no_clear ejectOnlyAfterStreak violation
// @check S37P_no_probe_ejected healedComesBack violation
// @check S37P_fallback_all noSendToEjected violation
// @check S37P_overlap noStaleApplied violation
// @check S37P_overlap_voided allRules ok
// @check S37P_traffic_overtakes noStaleApplied violation
// @check S37P_void_probes_only noStaleApplied violation
// @check S37P_skip_on_traffic deadGetsEjected violation
