// -*- mode: Bluespec; -*-
// 构形 X16「期限与心跳」的形式化描述。三个变体：
//   RequestDeadline  S36 请求期限与超时处置（盯一次请求：发出去就计时，完成和到期只认先到的那个）
//   HeartbeatLease   S37 心跳与租约（盯一个长期存在的对方：定期报到，过期没动静就收回它占的东西）
//   SelfRenew        S37 的另一种站位「自己去续」（被盯的一方自己定时续约）
//   ActiveProbe      S37 的另一种站位「主动去探」（盯的一方自己定时去问）
//   Fence*           S56 代次隔离（换了负责人或改了单以后，旧的一方的操作在落账处被拒），六个模块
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


// ═════════════════════════════════════════════════════════════════════════════
// 变体 S56：代次隔离（卡上 R1–R15，硬规则 1–10）
//
// 接着上面「自己续租的一方：写入处还要核对身份」往下写：SelfRenew 只用一个开关说「写的地方核对
// 身份」，这里展开号怎么发、怎么比、被拒以后怎么办、下游不认号怎么办。租约什么时候到期不重复建模。
//
//   FenceIssue       发号和生效：换代、接手者并发、回应丢了、进程没了、从备份恢复、墙钟当号
//   FenceWrite       写入处比号，以及旧的一方被拒以后干什么
//   FenceResolve     写超时、结果不明时怎么得出定论
//   FenceReceive     接收方见到超前号；号在什么时刻绑到活上；迟到的拒绝回应
//   FenceTask        延后动作醒来比号、带号记录的保留期
//   FenceDownstream  下游不认号的三种兜底
// ═════════════════════════════════════════════════════════════════════════════

// 发号。"A" 是现任（手里是 1 号），"B"、"C" 是两个想接手的。写入处只认「生效的号」。
module FenceIssue {

  // ───────────── 落地时要定的事 ─────────────
  // 换代那条写怎么写："cas" 带着看到的旧号做条件；"increment" 不带条件的号加一；
  // "readThenSet" 先读号、算好加一、再整个写回
  const CHANGE_MODE: str
  const BUMP_WITH_CHANGE: bool    // 号和引起换代的业务变更在同一次提交里
  const PERSIST_FIRST: bool       // 提交成功才把新号交出去、才生效（否则先交出去后落盘）
  const RETRY_KEYED: bool         // 记下是哪一次请求换的代，同一请求重来拿回同一个号
  const CLOCK_AS_NUMBER: bool     // 拿墙钟当号
  const RESTORE_POLICY: str       // 从旧备份恢复之后："none" 照用 | "jump" 整体跳 JUMP 格 | "era" 换纪元前缀
  const JUMP: int

  // ───────────── 环境：最多坏几次 ─────────────
  const CRASHES: int              // 发号方进程没了
  const LOSSES: int               // 换代的回应丢了
  const RESTORES: int             // 数据从换代之前的备份恢复
  const CLOCK_BACKS: int          // 墙钟回拨

  type Taker = {
    phase: str,      // "idle" | "read" | "handed"（号交出去了还没落盘） | "committed" | "done" | "lost"
    seen: int,       // 换代前读到的号
    num: int,        // 手里拿到的号，0 表示还没拿到
    got: int,        // 落盘时实际写进去的号
  }

  type State = {
    epoch: int, owner: str, lastReq: str,   // 落盘的
    mem: int,                                // 发号方内存里已经生效的号
    clock: int,
    b: Taker, c: Taker,
    maxLive: int,                            // 生效过的最大号
    wentBack: bool,
    lossesLeft: int, crashesLeft: int, restoresLeft: int, backsLeft: int,
    restored: bool,
    staleAlive: bool,                        // 恢复之后，恢复前发出的某个号又能通过比较
  }

  var s: State

  def effective(x: State): int = if (PERSIST_FIRST) x.epoch else x.mem
  pure val fresh: Taker = { phase: "idle", seen: 0, num: 0, got: 0 }

  action init = s' = {
    epoch: 1, owner: "A", lastReq: "", mem: 1, clock: 2,
    b: fresh, c: fresh, maxLive: 1, wentBack: false,
    lossesLeft: LOSSES, crashesLeft: CRASHES, restoresLeft: RESTORES, backsLeft: CLOCK_BACKS,
    restored: false, staleAlive: false,
  }

  // 落下一个新状态时顺带记：生效的号有没有倒退。
  def noted(x: State): State =
    { ...x,
      wentBack: x.wentBack or effective(x) < x.maxLive,
      maxLive: if (effective(x) > x.maxLive) effective(x) else x.maxLive }

  def nextNum(x: State, t: Taker): int =
    if (CLOCK_AS_NUMBER) x.clock
    else if (CHANGE_MODE == "increment") x.epoch + 1
    else t.seen + 1

  def setT(x: State, who: str, t: Taker): State = if (who == "B") { ...x, b: t } else { ...x, c: t }
  def getT(x: State, who: str): Taker = if (who == "B") x.b else x.c

  // 接手者先读现在的号。
  action read(who: str): bool = all {
    getT(s, who).phase == "idle",
    s' = setT(s, who, { ...getT(s, who), phase: "read", seen: s.epoch }),
  }

  // 错误写法：号先交给接手者、在内存里生效，落盘是后面的事。
  action handOut(who: str): bool = {
    val t = getT(s, who)
    val n = nextNum(s, t)
    all {
      not(PERSIST_FIRST), t.phase == "read",
      s' = noted(setT({ ...s, mem: n }, who, { ...t, phase: "handed", num: n, got: n })),
    }
  }
  action persist(who: str): bool = {
    val t = getT(s, who)
    all {
      t.phase == "handed",
      s' = noted(setT({ ...s, epoch: t.got, owner: who }, who, { ...t, phase: "done" })),
    }
  }

  // 正确顺序：先提交。
  action commit(who: str): bool = {
    val t = getT(s, who)
    val n = nextNum(s, t)
    val retried = RETRY_KEYED and s.lastReq == who
    all {
      PERSIST_FIRST, t.phase == "read",
      s' =
        if (retried)
          setT(s, who, { ...t, phase: "committed", got: s.epoch })
        else if (CHANGE_MODE == "cas" and s.epoch != t.seen)
          setT(s, who, { ...t, phase: "lost" })
        else
          noted(setT({ ...s, epoch: if (BUMP_WITH_CHANGE) n else s.epoch, mem: n,
                      owner: who, lastReq: who },
                    who, { ...t, phase: "committed", got: n })),
    }
  }

  // 业务变更和加号分成两次提交时的第二次。
  action bumpLater(who: str): bool = {
    val t = getT(s, who)
    all {
      not(BUMP_WITH_CHANGE), t.phase == "committed", s.epoch < t.got,
      s' = noted({ ...s, epoch: t.got, mem: t.got }),
    }
  }

  // 回应到了接手者手里。
  action respond(who: str): bool = {
    val t = getT(s, who)
    all {
      t.phase == "committed",
      BUMP_WITH_CHANGE or s.epoch >= t.got,
      s' = setT(s, who, { ...t, phase: "done", num: t.got }),
    }
  }
  // 回应丢了：接手者不知道成没成，带着原来看到的号重来。
  action loseResponse(who: str): bool = {
    val t = getT(s, who)
    all {
      s.lossesLeft > 0, t.phase == "committed",
      s' = setT({ ...s, lossesLeft: s.lossesLeft - 1 }, who, { ...t, phase: "read" }),
    }
  }

  // 进程没了：内存里的号丢了，只剩落盘的。已经交出去的号还在接手者手里。
  def dropHanded(t: Taker): Taker = if (t.phase == "handed") { ...t, phase: "done" } else t
  action crash = {
    all {
      s.crashesLeft > 0, not(PERSIST_FIRST),
      s' = noted({ ...s, mem: s.epoch, b: dropHanded(s.b), c: dropHanded(s.c), crashesLeft: s.crashesLeft - 1 }),
    }
  }

  // 数据从换代之前的备份恢复（号回到 1、现任回到 A），然后按策略处理。
  action restore = {
    val n = if (RESTORE_POLICY == "jump") 1 + JUMP
            else if (RESTORE_POLICY == "era") 101
            else 1
    val after = noted({ ...s, epoch: n, mem: n, owner: "A", lastReq: "", restored: true,
                        restoresLeft: s.restoresLeft - 1 })
    all {
      s.restoresLeft > 0, s.b.phase == "done", s.c.phase != "committed", s.c.phase != "handed",
      // 恢复前发出过的号（A 的 1 号已经被换掉，加上接手者拿到的号）现在又能通过比较
      s' = { ...after, staleAlive: n == 1 or s.b.num == n or s.c.num == n },
    }
  }

  action clockTick = all { s.clock < 4, s' = { ...s, clock: s.clock + 1 } }
  action clockBack = all { s.backsLeft > 0, s.clock > 2, s' = { ...s, clock: s.clock - 2, backsLeft: s.backsLeft - 1 } }

  action step = any {
    read("B"), read("C"), handOut("B"), handOut("C"), persist("B"), persist("C"),
    commit("B"), commit("C"), bumpLater("B"), bumpLater("C"), respond("B"), respond("C"),
    loseResponse("B"), loseResponse("C"), crash, restore, clockTick, clockBack,
    all { true, s' = s },
  }

  // ───────────── 规则 ─────────────

  /// R1：生效的号从不倒退。
  val epochNeverGoesBack = not(s.wentBack)
  /// R1：两个接手者手里不会是同一个号（号不复用）。
  val noSharedNumber = not(s.b.num != 0 and s.b.num == s.c.num)
  /// R1、硬规则 4：从备份恢复后，恢复前发出去的号全部作废。
  val restoreVoidsOld = not(s.staleAlive)
  /// R2：业务上现任已经换了人，旧的 1 号就不能还通得过。
  val changedMeansFenced = (s.owner != "A") implies effective(s) != 1
  /// R3：交到别人手里的号一定已经落了盘。
  val handedIsDurable = not(s.restored) implies (s.b.num <= s.epoch and s.c.num <= s.epoch)
  /// R12：看着同一个旧号换代的两个接手者，只成一个。
  val oneTakerPerRound = not(s.b.got != 0 and s.c.got != 0 and s.b.seen == s.c.seen)
  /// R13：换代成功、号还是现行的那个接手者，不会被告知失败。
  val retryRecognized =
    not((s.b.phase == "lost" and s.lastReq == "B") or (s.c.phase == "lost" and s.lastReq == "C"))

  val allRules = and {
    epochNeverGoesBack, noSharedNumber, restoreVoidsOld, changedMeansFenced,
    handedIsDurable, oneTakerPerRound, retryRecognized,
  }
}

// ───────────── 几种落地方式，各查一遍 ─────────────

// 好的：带旧号做条件、号和业务变更同一次提交、先落盘再交出去、认得重试、恢复后换纪元。
module S56I_ok {
  import FenceIssue(CHANGE_MODE = "cas", BUMP_WITH_CHANGE = true, PERSIST_FIRST = true,
    RETRY_KEYED = true, CLOCK_AS_NUMBER = false, RESTORE_POLICY = "era", JUMP = 0, CRASHES = 1,
    LOSSES = 1, RESTORES = 1, CLOCK_BACKS = 0).*
}
// 坏的：换代不带条件，只做号加一。两个都成功。
module S56I_blind_increment {
  import FenceIssue(CHANGE_MODE = "increment", BUMP_WITH_CHANGE = true, PERSIST_FIRST = true,
    RETRY_KEYED = false, CLOCK_AS_NUMBER = false, RESTORE_POLICY = "era", JUMP = 0, CRASHES = 1,
    LOSSES = 0, RESTORES = 0, CLOCK_BACKS = 0).*
}
// 坏的：先读号、算好加一、整个写回。两个接手者拿到同一个号。
module S56I_read_then_set {
  import FenceIssue(CHANGE_MODE = "readThenSet", BUMP_WITH_CHANGE = true, PERSIST_FIRST = true,
    RETRY_KEYED = false, CLOCK_AS_NUMBER = false, RESTORE_POLICY = "era", JUMP = 0, CRASHES = 1,
    LOSSES = 0, RESTORES = 0, CLOCK_BACKS = 0).*
}
// 坏的：业务变更先提交，号另外再加。
module S56I_bump_separate {
  import FenceIssue(CHANGE_MODE = "cas", BUMP_WITH_CHANGE = false, PERSIST_FIRST = true,
    RETRY_KEYED = true, CLOCK_AS_NUMBER = false, RESTORE_POLICY = "era", JUMP = 0, CRASHES = 1,
    LOSSES = 0, RESTORES = 0, CLOCK_BACKS = 0).*
}
// 坏的：号先交出去、先生效，后落盘；中间进程没了。
module S56I_effect_first {
  import FenceIssue(CHANGE_MODE = "cas", BUMP_WITH_CHANGE = true, PERSIST_FIRST = false,
    RETRY_KEYED = true, CLOCK_AS_NUMBER = false, RESTORE_POLICY = "era", JUMP = 0, CRASHES = 1,
    LOSSES = 0, RESTORES = 0, CLOCK_BACKS = 0).*
}
// 坏的：回应丢了，重来时认不出是同一次请求。
module S56I_retry_forgotten {
  import FenceIssue(CHANGE_MODE = "cas", BUMP_WITH_CHANGE = true, PERSIST_FIRST = true,
    RETRY_KEYED = false, CLOCK_AS_NUMBER = false, RESTORE_POLICY = "era", JUMP = 0, CRASHES = 1,
    LOSSES = 1, RESTORES = 0, CLOCK_BACKS = 0).*
}
// 坏的：从旧备份恢复后照常用。
module S56I_restore_as_is {
  import FenceIssue(CHANGE_MODE = "cas", BUMP_WITH_CHANGE = true, PERSIST_FIRST = true,
    RETRY_KEYED = true, CLOCK_AS_NUMBER = false, RESTORE_POLICY = "none", JUMP = 0, CRASHES = 1,
    LOSSES = 1, RESTORES = 1, CLOCK_BACKS = 0).*
}
// 坏的：恢复后跳号，跳的格数不比备份之后发过的号多。
module S56I_restore_small_jump {
  import FenceIssue(CHANGE_MODE = "cas", BUMP_WITH_CHANGE = true, PERSIST_FIRST = true,
    RETRY_KEYED = true, CLOCK_AS_NUMBER = false, RESTORE_POLICY = "jump", JUMP = 1, CRASHES = 1,
    LOSSES = 1, RESTORES = 1, CLOCK_BACKS = 0).*
}
// 跳的格数大过备份之后发过的号：成立（前提是知道发过多少）。
module S56I_restore_big_jump {
  import FenceIssue(CHANGE_MODE = "cas", BUMP_WITH_CHANGE = true, PERSIST_FIRST = true,
    RETRY_KEYED = true, CLOCK_AS_NUMBER = false, RESTORE_POLICY = "jump", JUMP = 5, CRASHES = 1,
    LOSSES = 1, RESTORES = 1, CLOCK_BACKS = 0).*
}
// 坏的：拿墙钟当号，钟回拨过。
module S56I_wall_clock {
  import FenceIssue(CHANGE_MODE = "cas", BUMP_WITH_CHANGE = true, PERSIST_FIRST = true,
    RETRY_KEYED = true, CLOCK_AS_NUMBER = true, RESTORE_POLICY = "era", JUMP = 0, CRASHES = 1,
    LOSSES = 0, RESTORES = 0, CLOCK_BACKS = 1).*
}

// 写入处。A 手里是 1 号；换代由别人做（改派给 B，或改单但仍归 A）。
// basis 是 A 算结果时读到的数据是第几版；业务数据的版本随换代走。
module FenceWrite {

  // ───────────── 业务填的：受保护的写 ─────────────
  const UNGUARDED_ENTRY: bool     // 还留着一个不带号的写入口

  // ───────────── 落地时要定的事 ─────────────
  // 比号写在哪："cas" 条件写在写语句里，一步；"readThenWrite" 先查后写；
  // "subquery" 号和数据分两行、只在条件里带子查询（假定子查询是不加锁的快照读，于是和先查后写同形）；
  // "lockRow" 分两行、先锁号那一行再比再写
  const COMPARE: str
  const CACHED: bool              // 比的是缓存里的号
  const TOLERANCE: int            // 容忍落后几格
  const MODULUS: int              // 号能表示几个值（绕回）
  const MISSING_PASSES: bool      // 查不到号就放行
  const SILENT_REJECT: bool       // 拒了但告诉对方成功
  // 被拒以后："stop" | "retrySame" 原样重试 | "swapNumber" 换个新号照写旧结果
  //   | "reclaimStale" 确认自己还是负责人、领新号，但拿旧结果写
  //   | "reclaimReread" 确认、领新号、重读重算 | "reclaimBlind" 不确认就领号
  const ON_REJECT: str

  // ───────────── 环境 ─────────────
  const CHANGES: int              // 别人换代几次
  const NUMBER_LOSSES: int        // 号丢了几次（号那一行被删、缓存被清）

  type State = {
    epoch: int, present: bool, cache: int, assignee: str,
    num: int, basis: int,
    phase: str,        // "idle" | "computed" | "checked" | "locked" | "rejected" | "done"
    rejected: bool,    // 被拒过
    badLanded: bool,   // 落下去的写不属于现任现版
    silentLoss: bool,  // 没落下去却被告知成功
    retried: bool,     // 原样重试过
    staleAfterReject: bool,  // 被拒以后又把被拒之前算的结果写进去了
    usurped: bool,     // 已经不是负责人，却又领了号
    changesLeft: int, lossesLeft: int,
    old: bool,         // 手里的结果是被拒之前算的
  }

  var s: State

  action init = s' = {
    epoch: 1, present: true, cache: 1, assignee: "A",
    num: 1, basis: 0, phase: "idle", rejected: false,
    badLanded: false, silentLoss: false, retried: false, staleAfterReject: false, usurped: false,
    changesLeft: CHANGES, lossesLeft: NUMBER_LOSSES, old: false,
  }

  def matches(x: State): bool = {
    val cur = if (CACHED) x.cache else x.epoch
    if (not(x.present)) MISSING_PASSES
    else {
      val lag = cur % MODULUS - x.num % MODULUS
      0 <= lag and lag <= TOLERANCE
    }
  }

  def landed(x: State): State =
    { ...x, phase: "done",
      badLanded: x.badLanded or x.assignee != "A" or x.basis != x.epoch,
      staleAfterReject: x.staleAfterReject or x.old }

  def refused(x: State): State =
    if (SILENT_REJECT) { ...x, phase: "done", silentLoss: true }
    else { ...x, phase: "rejected", rejected: true }

  // A 读数据、算出结果（这一步可以花很久）。
  action compute = all {
    s.phase == "idle",
    s' = { ...s, phase: "computed", basis: s.epoch, old: false },
  }

  // 别人换代：改派给 B，或改单但负责人不变。号那一行被 A 锁住时换不了。
  action change = {
    nondet dest = Set("A", "B").oneOf()
    all {
      s.changesLeft > 0, s.phase != "locked",
      s' = { ...s, epoch: s.epoch + 1, present: true, assignee: dest, changesLeft: s.changesLeft - 1 },
    }
  }
  action refreshCache = all { s.cache != s.epoch, s' = { ...s, cache: s.epoch } }
  action loseNumber = all {
    s.lossesLeft > 0, s.present, s.phase != "locked",
    s' = { ...s, present: false, lossesLeft: s.lossesLeft - 1 },
  }

  action writeCas = all {
    COMPARE == "cas", s.phase == "computed",
    s' = if (matches(s)) landed(s) else refused(s),
  }
  action check = all {
    COMPARE == "readThenWrite" or COMPARE == "subquery", s.phase == "computed",
    s' = if (matches(s)) { ...s, phase: "checked" } else refused(s),
  }
  action writeChecked = all { s.phase == "checked", s' = landed(s) }
  action lockAndCheck = all {
    COMPARE == "lockRow", s.phase == "computed",
    s' = if (matches(s)) { ...s, phase: "locked" } else refused(s),
  }
  action writeLocked = all { s.phase == "locked", s' = landed(s) }
  action writeUnguarded = all { UNGUARDED_ENTRY, s.phase == "computed", s' = landed(s) }

  // ── 被拒以后 ──
  action retrySame = all {
    ON_REJECT == "retrySame", s.phase == "rejected", not(s.retried),
    s' = { ...s, phase: "computed", retried: true, old: true },
  }
  action swapNumber = all {
    ON_REJECT == "swapNumber", s.phase == "rejected", s.present,
    s' = { ...s, phase: "computed", num: s.epoch, old: true },
  }
  // 领新号本身是一次换代（号加一）。
  action reclaim = {
    val confirm = ON_REJECT != "reclaimBlind"
    val keep = ON_REJECT == "reclaimStale"
    all {
      ON_REJECT == "reclaimStale" or ON_REJECT == "reclaimReread" or ON_REJECT == "reclaimBlind",
      s.phase == "rejected", s.present, s.num < s.epoch,
      s' =
        if (confirm and s.assignee != "A") { ...s, phase: "done" }
        else { ...s, epoch: s.epoch + 1, num: s.epoch + 1, assignee: "A",
               usurped: s.usurped or s.assignee != "A",
               phase: if (keep) "computed" else "idle",
               basis: if (keep) s.basis else 0,
               old: keep },
    }
  }

  action step = any {
    compute, change, refreshCache, loseNumber, writeCas, check, writeChecked,
    lockAndCheck, writeLocked, writeUnguarded, retrySame, swapNumber, reclaim,
    all { true, s' = s },
  }

  // ───────────── 规则 ─────────────

  /// R4、R5、R7：落下去的写一定出自现任负责人、按现行版本算的。
  val onlyCurrentLands = not(s.badLanded)
  /// R6：没落下去就不能告诉对方成功。
  val rejectionIsVisible = not(s.silentLoss)
  /// R8：被拒后不原样重试。
  val noRetryAfterFenced = not(s.retried)
  /// R8、R9：被拒之前算的结果，不再写进去。
  val noOldResultAfterFenced = not(s.staleAfterReject)
  /// R8：已经不是负责人的一方不会靠领新号把现任顶掉。
  val newOwnerNotUsurped = not(s.usurped)

  val allRules = and {
    onlyCurrentLands, rejectionIsVisible, noRetryAfterFenced, noOldResultAfterFenced,
    newOwnerNotUsurped,
  }
}

// ───────────── 几种落地方式，各查一遍 ─────────────

// 好的：一步条件写，比存储里的当前号，不容忍落后，查不到就拒，拒了就停。
module S56W_ok {
  import FenceWrite(UNGUARDED_ENTRY = false, COMPARE = "cas", CACHED = false, TOLERANCE = 0,
    MODULUS = 64, MISSING_PASSES = false, SILENT_REJECT = false, ON_REJECT = "stop", CHANGES = 2,
    NUMBER_LOSSES = 1).*
}
// 好的另一种：确认自己还是负责人、领新号、重读重算。
module S56W_reread_ok {
  import FenceWrite(UNGUARDED_ENTRY = false, COMPARE = "cas", CACHED = false, TOLERANCE = 0,
    MODULUS = 64, MISSING_PASSES = false, SILENT_REJECT = false, ON_REJECT = "reclaimReread",
    CHANGES = 2, NUMBER_LOSSES = 1).*
}
// 号和数据分两行，先锁号行再比再写：成立。
module S56W_lock_row_ok {
  import FenceWrite(UNGUARDED_ENTRY = false, COMPARE = "lockRow", CACHED = false, TOLERANCE = 0,
    MODULUS = 64, MISSING_PASSES = false, SILENT_REJECT = false, ON_REJECT = "stop", CHANGES = 2,
    NUMBER_LOSSES = 1).*
}
// 坏的：先查后写，换代插在中间。
module S56W_read_then_write {
  import FenceWrite(UNGUARDED_ENTRY = false, COMPARE = "readThenWrite", CACHED = false,
    TOLERANCE = 0, MODULUS = 64, MISSING_PASSES = false, SILENT_REJECT = false, ON_REJECT = "stop",
    CHANGES = 2, NUMBER_LOSSES = 0).*
}
// 坏的：分两行只带子查询（前提见 COMPARE 的说明）。
module S56W_subquery {
  import FenceWrite(UNGUARDED_ENTRY = false, COMPARE = "subquery", CACHED = false, TOLERANCE = 0,
    MODULUS = 64, MISSING_PASSES = false, SILENT_REJECT = false, ON_REJECT = "stop", CHANGES = 2,
    NUMBER_LOSSES = 0).*
}
// 坏的：留着不带号的写入口。
module S56W_unguarded {
  import FenceWrite(UNGUARDED_ENTRY = true, COMPARE = "cas", CACHED = false, TOLERANCE = 0,
    MODULUS = 64, MISSING_PASSES = false, SILENT_REJECT = false, ON_REJECT = "stop", CHANGES = 2,
    NUMBER_LOSSES = 1).*
}
// 坏的：拿缓存里的号比。
module S56W_cached {
  import FenceWrite(UNGUARDED_ENTRY = false, COMPARE = "cas", CACHED = true, TOLERANCE = 0,
    MODULUS = 64, MISSING_PASSES = false, SILENT_REJECT = false, ON_REJECT = "stop", CHANGES = 2,
    NUMBER_LOSSES = 0).*
}
// 坏的：容忍落后一格。
module S56W_tolerate_one {
  import FenceWrite(UNGUARDED_ENTRY = false, COMPARE = "cas", CACHED = false, TOLERANCE = 1,
    MODULUS = 64, MISSING_PASSES = false, SILENT_REJECT = false, ON_REJECT = "stop", CHANGES = 2,
    NUMBER_LOSSES = 0).*
}
// 坏的：号只有 2 个值，旧消息活着的时间里换代 2 次。
module S56W_narrow_number {
  import FenceWrite(UNGUARDED_ENTRY = false, COMPARE = "cas", CACHED = false, TOLERANCE = 0,
    MODULUS = 2, MISSING_PASSES = false, SILENT_REJECT = false, ON_REJECT = "stop", CHANGES = 2,
    NUMBER_LOSSES = 0).*
}
// 号的个数 3 大于最多换代次数 2：成立。
module S56W_wide_enough {
  import FenceWrite(UNGUARDED_ENTRY = false, COMPARE = "cas", CACHED = false, TOLERANCE = 0,
    MODULUS = 3, MISSING_PASSES = false, SILENT_REJECT = false, ON_REJECT = "stop", CHANGES = 2,
    NUMBER_LOSSES = 0).*
}
// 坏的：查不到号就放行。
module S56W_missing_passes {
  import FenceWrite(UNGUARDED_ENTRY = false, COMPARE = "cas", CACHED = false, TOLERANCE = 0,
    MODULUS = 64, MISSING_PASSES = true, SILENT_REJECT = false, ON_REJECT = "stop", CHANGES = 2,
    NUMBER_LOSSES = 1).*
}
// 坏的：拒了当成功返回。
module S56W_silent {
  import FenceWrite(UNGUARDED_ENTRY = false, COMPARE = "cas", CACHED = false, TOLERANCE = 0,
    MODULUS = 64, MISSING_PASSES = false, SILENT_REJECT = true, ON_REJECT = "stop", CHANGES = 2,
    NUMBER_LOSSES = 1).*
}
// 原样重试：条件写下数据不会错，只是违反 R8。
module S56W_retry_same {
  import FenceWrite(UNGUARDED_ENTRY = false, COMPARE = "cas", CACHED = false, TOLERANCE = 0,
    MODULUS = 64, MISSING_PASSES = false, SILENT_REJECT = false, ON_REJECT = "retrySame",
    CHANGES = 2, NUMBER_LOSSES = 0).*
}
// 原样重试叠上查不到就放行：第一次被拒，重试时号丢了，写进去了。
module S56W_retry_after_loss {
  import FenceWrite(UNGUARDED_ENTRY = false, COMPARE = "cas", CACHED = false, TOLERANCE = 0,
    MODULUS = 64, MISSING_PASSES = true, SILENT_REJECT = false, ON_REJECT = "retrySame",
    CHANGES = 2, NUMBER_LOSSES = 1).*
}
// 坏的：换个新号照写旧结果。
module S56W_swap_number {
  import FenceWrite(UNGUARDED_ENTRY = false, COMPARE = "cas", CACHED = false, TOLERANCE = 0,
    MODULUS = 64, MISSING_PASSES = false, SILENT_REJECT = false, ON_REJECT = "swapNumber",
    CHANGES = 2, NUMBER_LOSSES = 0).*
}
// 坏的：确认过自己还是负责人，但拿旧快照写。
module S56W_reclaim_stale {
  import FenceWrite(UNGUARDED_ENTRY = false, COMPARE = "cas", CACHED = false, TOLERANCE = 0,
    MODULUS = 64, MISSING_PASSES = false, SILENT_REJECT = false, ON_REJECT = "reclaimStale",
    CHANGES = 2, NUMBER_LOSSES = 0).*
}
// 坏的：不确认就领号。
module S56W_reclaim_blind {
  import FenceWrite(UNGUARDED_ENTRY = false, COMPARE = "cas", CACHED = false, TOLERANCE = 0,
    MODULUS = 64, MISSING_PASSES = false, SILENT_REJECT = false, ON_REJECT = "reclaimBlind",
    CHANGES = 2, NUMBER_LOSSES = 0).*
}

// 写超时、结果不明（卡上第 2 节「落地时要定的事」）。那条写还在路上，接手方要得出「它到底生效没有」。
module FenceResolve {

  const BUMP_BEFORE_READ: bool    // 先换代再读现状
  const ATOMIC_COMPARE: bool      // 写入处比号和落账是一步

  type State = { epoch: int, phase: str, applied: bool, verdict: str }
  var s: State

  action init = s' = { epoch: 1, phase: "flying", applied: false, verdict: "" }

  action arriveAtomic = all {
    ATOMIC_COMPARE, s.phase == "flying",
    s' = { ...s, phase: "over", applied: s.epoch == 1 },
  }
  action arriveCheck = all {
    not(ATOMIC_COMPARE), s.phase == "flying",
    s' = { ...s, phase: if (s.epoch == 1) "checked" else "over" },
  }
  action arriveWrite = all { s.phase == "checked", s' = { ...s, phase: "over", applied: true } }
  action bump = all { BUMP_BEFORE_READ, s.epoch == 1, s' = { ...s, epoch: 2 } }
  action readState = all {
    s.verdict == "", not(BUMP_BEFORE_READ) or s.epoch == 2,
    s' = { ...s, verdict: if (s.applied) "applied" else "notApplied" },
  }

  action step = any { arriveAtomic, arriveCheck, arriveWrite, bump, readState, all { true, s' = s } }

  /// 读出来的结论以后不会被推翻。
  val verdictHolds = (s.verdict == "notApplied") implies not(s.applied)
  val allRules = and { verdictHolds }
}

// ───────────── 几种落地方式，各查一遍 ─────────────

// 好的：先换代再读，写入处一步比号。
module S56Q_ok {
  import FenceResolve(BUMP_BEFORE_READ = true, ATOMIC_COMPARE = true).*
}
// 坏的：不换代直接读，旧写稍后才到。
module S56Q_read_only {
  import FenceResolve(BUMP_BEFORE_READ = false, ATOMIC_COMPARE = true).*
}
// 坏的：换了代，但写入处先查后写，查在换代之前。
module S56Q_two_step {
  import FenceResolve(BUMP_BEFORE_READ = true, ATOMIC_COMPARE = false).*
}

// 落账处和发号处分开时：落账处手里没有号的库，只记着自己见过的最大号（Kafka 分区那种）。
// A 是旧负责人（1 号），B 是接手的（2 号）。另带一段：A 重新领到号以后，迟到的旧拒绝回应到了。
module FenceReceive {

  // ───────────── 落地时要定的事 ─────────────
  const FOLLOW: bool              // 见到超前号就跟上（否则照办但不跟上）
  const PUSH_BEFORE_EFFECT: bool  // 换代要先把新号推到落账处，推到了才算接手生效
  const STEP_DOWN: bool           // 一方得知更大的号时，丢掉旧身份下排着的活
  const STAMP_AT_READ: bool       // 号在读数据、定下这件活的时候绑上（否则发出时现取）
  const ACCEPT_AHEAD: bool        // 发号方自己收到超前号也放过（条件写成了「不小于」）
  const IGNORE_OLD_REJECT: bool   // 针对更早号的拒绝回应不动当前状态

  type State = {
    seen: int,                    // 落账处见过的最大号
    effective: bool,              // B 已经被告知接手生效
    aNum: int,                    // A 进程里「当前的号」
    aWork: int,                   // A 排着的那件旧活绑的号，0 表示现取，-1 表示没有
    bLanded: bool,
    oldAfterNew: bool, oldAfterEffective: bool,
    reclaimed: bool, late: bool, stoppedWrongly: bool,
    aheadAccepted: bool,
  }

  var s: State

  action init = s' = {
    seen: 1, effective: false, aNum: 1, aWork: if (STAMP_AT_READ) 1 else 0,
    bLanded: false, oldAfterNew: false, oldAfterEffective: false,
    reclaimed: false, late: false, stoppedWrongly: false, aheadAccepted: false,
  }

  action takeOver = all {
    not(s.effective),
    s' = { ...s, effective: true, seen: if (PUSH_BEFORE_EFFECT) 2 else s.seen },
  }
  // B 带 2 号的写到了落账处。
  action bWrites = all {
    s.effective, not(s.bLanded),
    s' = { ...s, bLanded: true, seen: if (FOLLOW) 2 else s.seen },
  }
  // A 从别处得知现在是 2 号了（心跳回应、广播）。
  action aLearns = all {
    s.effective, s.aNum == 1,
    s' = { ...s, aNum: 2, aWork: if (STEP_DOWN) -1 else s.aWork },
  }
  // A 把排着的旧活发出去。
  action aSends = {
    val n = if (s.aWork == 0) s.aNum else s.aWork
    val accept = n >= s.seen
    all {
      s.aWork != -1, not(s.reclaimed),
      s' = { ...s, aWork: -1,
             oldAfterNew: s.oldAfterNew or (accept and s.bLanded),
             oldAfterEffective: s.oldAfterEffective or (accept and s.effective) },
    }
  }
  // 发号方收到一个比自己还大的号。
  action aheadArrives = all {
    not(s.aheadAccepted),
    s' = { ...s, aheadAccepted: ACCEPT_AHEAD },
  }
  // A 后来又合法地拿到了 3 号；1 号时代的一个写的拒绝回应这时才到。
  action aReclaims = all {
    s.effective, s.bLanded, not(s.reclaimed),
    s' = { ...s, reclaimed: true, aNum: 3, aWork: -1 },
  }
  action lateReject = all {
    s.reclaimed, not(s.late),
    s' = { ...s, late: true, stoppedWrongly: not(IGNORE_OLD_REJECT) },
  }

  action step = any {
    takeOver, bWrites, aLearns, aSends, aheadArrives, aReclaims, lateReject,
    all { true, s' = s },
  }

  // ───────────── 规则 ─────────────

  /// R11：落账处见过新号以后，旧号落不下去。
  val noOldAfterNewSeen = not(s.oldAfterNew)
  /// R3、R5：接手方被告知生效以后，旧的一方的写落不下去。
  val noOldAfterEffective = not(s.oldAfterEffective)
  /// R11：超前号不当成合法的放过（发号方）。
  val aheadNotAccepted = not(s.aheadAccepted)
  /// R14：迟到的、针对更早号的拒绝，不让现任停手。
  val currentNotStopped = not(s.stoppedWrongly)

  val allRules = and { noOldAfterNewSeen, noOldAfterEffective, aheadNotAccepted, currentNotStopped }
}

// ───────────── 几种落地方式，各查一遍 ─────────────

// 好的。
module S56R_ok {
  import FenceReceive(FOLLOW = true, PUSH_BEFORE_EFFECT = true, STEP_DOWN = true,
    STAMP_AT_READ = true, ACCEPT_AHEAD = false, IGNORE_OLD_REJECT = true).*
}
// 坏的：见到新号照办但不跟上。
module S56R_no_follow {
  import FenceReceive(FOLLOW = false, PUSH_BEFORE_EFFECT = false, STEP_DOWN = true,
    STAMP_AT_READ = true, ACCEPT_AHEAD = false, IGNORE_OLD_REJECT = true).*
}
// 跟上了，但换代时没人把新号推给落账处：新写到达之前旧写照样落。
module S56R_follow_only {
  import FenceReceive(FOLLOW = true, PUSH_BEFORE_EFFECT = false, STEP_DOWN = true,
    STAMP_AT_READ = true, ACCEPT_AHEAD = false, IGNORE_OLD_REJECT = true).*
}
// 坏的：号在发出时现取，得知新号后旧活穿着新号发出去。
module S56R_stamp_late {
  import FenceReceive(FOLLOW = true, PUSH_BEFORE_EFFECT = true, STEP_DOWN = false,
    STAMP_AT_READ = false, ACCEPT_AHEAD = false, IGNORE_OLD_REJECT = true).*
}
// 号现取，但得知新号时丢掉旧活：成立。
module S56R_step_down_only {
  import FenceReceive(FOLLOW = true, PUSH_BEFORE_EFFECT = true, STEP_DOWN = true,
    STAMP_AT_READ = false, ACCEPT_AHEAD = false, IGNORE_OLD_REJECT = true).*
}
// 坏的：发号方把超前号放过。
module S56R_accept_ahead {
  import FenceReceive(FOLLOW = true, PUSH_BEFORE_EFFECT = true, STEP_DOWN = true,
    STAMP_AT_READ = true, ACCEPT_AHEAD = true, IGNORE_OLD_REJECT = true).*
}
// 坏的：迟到的旧拒绝回应让现任停手。
module S56R_late_reject {
  import FenceReceive(FOLLOW = true, PUSH_BEFORE_EFFECT = true, STEP_DOWN = true,
    STAMP_AT_READ = true, ACCEPT_AHEAD = false, IGNORE_OLD_REJECT = false).*
}

// 延后动作（R10、保留期）。订单 1 版时排了一个任务（第 3 格到点）。之后可能：改期（换代并排新任务，
// 第 4 格到点）、转派（换代，但原定任务还该做）、退订（换代，什么都不该做了）。
module FenceTask {

  // ───────────── 业务填的 ─────────────
  const RESCHEDULE_BUMPS: bool    // 改期列进了换代事件
  const REQUEUE_ON_CHANGE: bool   // 不改期的换代（转派）也把还该做的任务带新号重排
  const RECORD_STALE: bool        // 丢弃过时任务时记一条
  const ON_STALE: str             // "drop" | "retry" 当失败重试 | "alert" 告警

  // ───────────── 落地时要定的事 ─────────────
  const CHECK: str                // "inWrite" 比号落在任务要做的那条写上 | "beforeWrite" 醒来先比、再做 | "none"
  const ENQUEUE_WITH_CHANGE: bool // 换代和排新任务在同一次提交里
  const MISSING_RUNS: bool        // 查不到记录当成没过时
  const RETAIN: int               // 带号的记录建好后保留几格
  const BACKLOG: int              // 到点后最多积压几格

  // ───────────── 环境 ─────────────
  const CRASHES: int

  type Task = { queued: bool, num: int, due: int, checked: bool }

  type State = {
    now: int, epoch: int, exists: bool,
    want: int,                    // 现在该到点做事的是第几格，0 表示什么都不该做
    t1: Task, t2: Task,
    changed: str,                 // "" | "reschedule" | "transfer" | "cancel"
    pendingEnqueue: bool,
    done: int,                    // 任务实际做事做成了几次
    wrong: bool,                  // 做了不该做的
    badHandling: bool,            // 过时任务进了重试或告警
    unrecorded: bool,
    crashesLeft: int,
  }

  var s: State

  pure val none: Task = { queued: false, num: 0, due: 0, checked: false }

  action init = s' = {
    now: 0, epoch: 1, exists: true, want: 3,
    t1: { queued: true, num: 1, due: 3, checked: false }, t2: none,
    changed: "", pendingEnqueue: false, done: 0, wrong: false, badHandling: false,
    unrecorded: false, crashesLeft: CRASHES,
  }

  def overdue(t: Task, now: int): bool = t.queued and now >= t.due + BACKLOG

  action tick = all {
    s.now < 6, not(overdue(s.t1, s.now)), not(overdue(s.t2, s.now)), not(s.pendingEnqueue),
    s' = { ...s, now: s.now + 1, exists: s.exists and s.now + 1 < RETAIN },
  }

  // 改单。撤原定时器撤不掉已经出队的任务，这里就当撤不掉。
  action change = {
    nondet kind = Set("reschedule", "transfer", "cancel").oneOf()
    val bumps = kind != "reschedule" or RESCHEDULE_BUMPS
    val epoch2 = if (bumps) s.epoch + 1 else s.epoch
    val want2 = if (kind == "reschedule") 4 else if (kind == "cancel") 0 else s.want
    val dueNew = if (kind == "reschedule") 4 else s.t1.due
    val enqueue = kind == "reschedule" or (kind == "transfer" and REQUEUE_ON_CHANGE)
    val task = { queued: true, num: epoch2, due: dueNew, checked: false }
    all {
      s.changed == "", s.exists, s.now < 4, s.done == 0, s.t1.queued,
      s' = { ...s, changed: kind, epoch: epoch2, want: want2,
             t2: if (enqueue and ENQUEUE_WITH_CHANGE) task else s.t2,
             pendingEnqueue: enqueue and not(ENQUEUE_WITH_CHANGE) },
    }
  }
  action enqueueLater = all {
    s.pendingEnqueue,
    s' = { ...s, pendingEnqueue: false,
           t2: { queued: true, num: s.epoch,
                 due: if (s.changed == "reschedule") 4 else s.t1.due, checked: false } },
  }
  action crash = all {
    s.crashesLeft > 0, s.pendingEnqueue,
    s' = { ...s, pendingEnqueue: false, crashesLeft: s.crashesLeft - 1 },
  }

  def current(x: State, t: Task): bool =
    if (not(x.exists)) MISSING_RUNS else t.num == x.epoch

  // 任务做事。按版本该做的时刻做成一次才算对。
  def effect(x: State, t: Task): State =
    { ...x, done: x.done + 1, wrong: x.wrong or t.due != x.want or x.done >= 1 }

  def dropped(x: State): State =
    { ...x,
      badHandling: x.badHandling or ON_STALE != "drop",
      unrecorded: x.unrecorded or not(RECORD_STALE) }

  def putTask(x: State, i: int, t: Task): State = if (i == 1) { ...x, t1: t } else { ...x, t2: t }
  def task(x: State, i: int): Task = if (i == 1) x.t1 else x.t2

  action wake(i: int): bool = {
    val t = task(s, i)
    val gone = putTask(s, i, { ...t, queued: false })
    all {
      t.queued, not(t.checked), s.now >= t.due,
      s' =
        if (CHECK == "none") effect(gone, t)
        else if (not(current(s, t))) dropped(gone)
        else if (CHECK == "inWrite") effect(gone, t)
        else putTask(s, i, { ...t, checked: true }),
    }
  }
  action actAfterCheck(i: int): bool = {
    val t = task(s, i)
    all { t.queued, t.checked, s' = effect(putTask(s, i, { ...t, queued: false }), t) }
  }

  action step = any {
    tick, change, enqueueLater, crash, wake(1), wake(2), actAfterCheck(1), actAfterCheck(2),
    all { true, s' = s },
  }

  // ───────────── 规则 ─────────────

  /// R10：过时的延后动作不产生效果。
  val staleTaskNoEffect = not(s.wrong)
  /// R10、保留期：该做的那件事到了积压上限一定做成了（没有被当过时丢掉，也没有丢失）。
  val dueTaskNotLost = (s.want != 0 and s.now > s.want + BACKLOG) implies s.done >= 1
  /// R10：过时不算失败，不重试、不告警。
  val staleNotFailure = not(s.badHandling)
  /// R10：丢弃要记一条。
  val staleRecorded = not(s.unrecorded)

  val allRules = and { staleTaskNoEffect, dueTaskNotLost, staleNotFailure, staleRecorded }
}

// ───────────── 几种落地方式，各查一遍 ─────────────

// 好的。保留 6 格，最长延后 4、积压 1。
module S56T_ok {
  import FenceTask(RESCHEDULE_BUMPS = true, REQUEUE_ON_CHANGE = true, RECORD_STALE = true,
    ON_STALE = "drop", CHECK = "inWrite", ENQUEUE_WITH_CHANGE = true, MISSING_RUNS = false,
    RETAIN = 6, BACKLOG = 1, CRASHES = 1).*
}
// 坏的：醒来不比号就做。
module S56T_no_compare {
  import FenceTask(RESCHEDULE_BUMPS = true, REQUEUE_ON_CHANGE = true, RECORD_STALE = true,
    ON_STALE = "drop", CHECK = "none", ENQUEUE_WITH_CHANGE = true, MISSING_RUNS = false, RETAIN = 6,
    BACKLOG = 1, CRASHES = 1).*
}
// 坏的：醒来先比号、再做，改单插在中间。
module S56T_check_then_act {
  import FenceTask(RESCHEDULE_BUMPS = true, REQUEUE_ON_CHANGE = true, RECORD_STALE = true,
    ON_STALE = "drop", CHECK = "beforeWrite", ENQUEUE_WITH_CHANGE = true, MISSING_RUNS = false,
    RETAIN = 6, BACKLOG = 1, CRASHES = 1).*
}
// 坏的：改期漏列在换代事件里，旧的那一次到点照做。
module S56T_reschedule_not_listed {
  import FenceTask(RESCHEDULE_BUMPS = false, REQUEUE_ON_CHANGE = true, RECORD_STALE = true,
    ON_STALE = "drop", CHECK = "inWrite", ENQUEUE_WITH_CHANGE = true, MISSING_RUNS = false,
    RETAIN = 6, BACKLOG = 1, CRASHES = 1).*
}
// 转派换了代，原定任务没重排：醒来被当过时丢掉。
module S56T_transfer_drops_task {
  import FenceTask(RESCHEDULE_BUMPS = true, REQUEUE_ON_CHANGE = false, RECORD_STALE = true,
    ON_STALE = "drop", CHECK = "inWrite", ENQUEUE_WITH_CHANGE = true, MISSING_RUNS = false,
    RETAIN = 6, BACKLOG = 1, CRASHES = 1).*
}
// 坏的：换代提交后才排新任务，中间进程没了。
module S56T_enqueue_separate {
  import FenceTask(RESCHEDULE_BUMPS = true, REQUEUE_ON_CHANGE = true, RECORD_STALE = true,
    ON_STALE = "drop", CHECK = "inWrite", ENQUEUE_WITH_CHANGE = false, MISSING_RUNS = false,
    RETAIN = 6, BACKLOG = 1, CRASHES = 1).*
}
// 坏的：记录在任务到点前就删了；查不到就丢。
module S56T_retention_short {
  import FenceTask(RESCHEDULE_BUMPS = true, REQUEUE_ON_CHANGE = true, RECORD_STALE = true,
    ON_STALE = "drop", CHECK = "inWrite", ENQUEUE_WITH_CHANGE = true, MISSING_RUNS = false,
    RETAIN = 3, BACKLOG = 1, CRASHES = 1).*
}
// 坏的：记录删了，查不到就当没过时。
module S56T_retention_short_runs {
  import FenceTask(RESCHEDULE_BUMPS = true, REQUEUE_ON_CHANGE = true, RECORD_STALE = true,
    ON_STALE = "drop", CHECK = "inWrite", ENQUEUE_WITH_CHANGE = true, MISSING_RUNS = true,
    RETAIN = 3, BACKLOG = 1, CRASHES = 1).*
}
// 保留期刚好等于最长延后加积压：仍会漏。
module S56T_retention_equal {
  import FenceTask(RESCHEDULE_BUMPS = true, REQUEUE_ON_CHANGE = true, RECORD_STALE = true,
    ON_STALE = "drop", CHECK = "inWrite", ENQUEUE_WITH_CHANGE = true, MISSING_RUNS = false,
    RETAIN = 5, BACKLOG = 1, CRASHES = 1).*
}
// 坏的：过时当失败重试。
module S56T_stale_retried {
  import FenceTask(RESCHEDULE_BUMPS = true, REQUEUE_ON_CHANGE = true, RECORD_STALE = true,
    ON_STALE = "retry", CHECK = "inWrite", ENQUEUE_WITH_CHANGE = true, MISSING_RUNS = false,
    RETAIN = 6, BACKLOG = 1, CRASHES = 1).*
}
// 坏的：丢得无声。
module S56T_stale_silent {
  import FenceTask(RESCHEDULE_BUMPS = true, REQUEUE_ON_CHANGE = true, RECORD_STALE = false,
    ON_STALE = "drop", CHECK = "inWrite", ENQUEUE_WITH_CHANGE = true, MISSING_RUNS = false,
    RETAIN = 6, BACKLOG = 1, CRASHES = 1).*
}

// 下游不认号（卡上第 2 节的三种兜底）。A 要付一笔款，发完整个重试序列要 (ATTEMPTS-1)*GAP+TIMEOUT 格。
// 第 0 格换代，B 接手。下游过了单次时限就不再执行（HARD_LIMIT），否则可能晚很久才执行。
// A 每次只在发出那一刻起算；A 可能卡住，换代之后很久才开始发。
module FenceDownstream {

  // ───────────── 业务填的：不认号的下游选哪种兜底 ─────────────
  const FALLBACK: str             // "none" | "drain" 排空旧的 | "key" 只靠下游按键去重 | "reconcile" 事后对账

  // ───────────── 兜底的参数和前提 ─────────────
  const WAIT: int                 // 排空：接手后等几格
  const QUERY_FIRST: bool         // 排空：等够后先查旧请求的结果
  const KEY_WITH_EPOCH: bool      // 幂等键里拼上号
  const KEY_RETENTION: int        // 下游记住幂等键几格
  const HARD_LIMIT: bool          // 下游过了单次时限就不再执行
  const LATE_START: int           // A 最晚在换代后第几格才开始它的发送序列（卡住、不知道已换代）
  const RECON_UNTIL: int          // 对账：到第几格那次对完就结案（99 表示一直对）
  const SELECT_UNRECORDED: bool   // 对账：只冲正本地账上没认领的（否则按号冲正所有旧号的操作）
  const CAN_REVERT: bool

  pure val TIMEOUT = 2
  pure val ATTEMPTS = 2
  pure val GAP = 1
  pure val HORIZON = 9

  type State = {
    now: int,
    sent: int,              // A 已经发了几次
    fly: int,               // A 在路上的请求数
    flyAt: int,             // 最近一次在路上的请求的发出时刻
    aPaid: int,             // A 的请求在下游生效、还没冲正的笔数
    aRecorded: bool,        // A 在换代前已经拿到成功并记进本地账（那次记账比号通过）
    bPhase: str,            // "waiting" | "done"
    bPaid: int,
    keyAt: int,             // 下游记下业务键的时刻，-1 表示没有
    keyOwner: str,          // 占着业务键的是谁
    absorbedOld: bool,      // B 的请求被旧的键吸收，拿回的是 A 那一笔
    reversedLegit: bool,
    switched: bool,         // 换代已经发生
  }

  var s: State

  action init = s' = {
    now: 0, sent: 0, fly: 0, flyAt: 0, aPaid: 0, aRecorded: false,
    bPhase: "waiting", bPaid: 0, keyAt: -1, keyOwner: "", absorbedOld: false,
    reversedLegit: false, switched: false,
  }

  // 时间从换代起算；换代前时间停在 0。
  action switchOwner = all { not(s.switched), s' = { ...s, switched: true } }

  def keyLive(x: State): bool = x.keyAt >= 0 and x.now - x.keyAt <= KEY_RETENTION
  val usesBusinessKey = FALLBACK == "key" and not(KEY_WITH_EPOCH)

  // A 发一次（首发或按间隔重试）。重试固定在开始后的第 sent*(GAP) 格之后。
  action aSend = all {
    s.sent < ATTEMPTS, s.fly == 0, s.aPaid == 0,
    // 重试只在排定的那一刻发
    if (s.sent == 0) s.now <= LATE_START else s.now == s.flyAt + TIMEOUT + GAP,
    s' = { ...s, sent: s.sent + 1, fly: 1, flyAt: s.now },
  }

  def applyA(x: State): State =
    if (usesBusinessKey and keyLive(x)) { ...x, fly: 0 }
    else { ...x, fly: 0, aPaid: x.aPaid + 1,
           keyAt: x.now, keyOwner: "A" }

  action aApplies = all {
    s.fly == 1, not(HARD_LIMIT) or s.now <= s.flyAt + TIMEOUT,
    s' = applyA(s),
  }
  // 下游没执行（丢了，或过了时限不再执行）。
  action aExpires = all {
    s.fly == 1, s.now >= s.flyAt + TIMEOUT,
    HARD_LIMIT or s.now >= HORIZON,
    s' = { ...s, fly: 0 },
  }
  // A 在换代前收到成功、记进本地账。
  action aRecords = all {
    not(s.switched), s.aPaid > 0, not(s.aRecorded),
    s' = { ...s, aRecorded: true },
  }

  // 现在对一次账能冲掉 A 的那笔
  val fixable = and {
    FALLBACK == "reconcile", CAN_REVERT, s.bPhase == "done", s.aPaid > 0,
    not(SELECT_UNRECORDED and s.aRecorded),
  }

  action tick = all {
    s.switched, s.now < HORIZON,
    // 有硬时限时，在路上的请求过时前必须有结论
    not(HARD_LIMIT and s.fly == 1 and s.now >= s.flyAt + TIMEOUT),
    // 不卡住的话，序列按固定节奏发
    not(s.fly == 0 and s.aPaid == 0 and s.sent > 0 and s.sent < ATTEMPTS and s.now >= s.flyAt + TIMEOUT + GAP),
    not(s.fly == 0 and s.sent == 0 and s.now >= LATE_START and LATE_START == 0),
    // 结案那一刻的最后一次对账做完了才过得去
    not(s.now == RECON_UNTIL and fixable),
    // B 到时候就动手
    not(s.bPhase == "waiting" and s.now >= (if (FALLBACK == "drain") WAIT else 0)),
    s' = { ...s, now: s.now + 1 },
  }

  // B 动手：本地账上已经记着成功就不发。
  action bActs = {
    val found = QUERY_FIRST and s.aPaid > 0
    all {
      s.switched, s.bPhase == "waiting", FALLBACK != "drain" or s.now >= WAIT,
      s' =
        if (s.aRecorded or (FALLBACK == "drain" and found)) { ...s, bPhase: "done" }
        else if (usesBusinessKey and keyLive(s))
          { ...s, bPhase: "done", absorbedOld: s.keyOwner == "A" }
        else { ...s, bPhase: "done", bPaid: 1,
               keyAt: if (usesBusinessKey) s.now else s.keyAt,
               keyOwner: if (usesBusinessKey) "B" else s.keyOwner },
    }
  }

  // 对账：把旧号发出的操作找出来冲正。结案以后不再对。
  action reconcile = all {
    s.switched, s.now <= RECON_UNTIL, fixable,
    s' = { ...s, aPaid: s.aPaid - 1, reversedLegit: s.reversedLegit or s.aRecorded },
  }

  action step = any {
    switchOwner, aSend, aApplies, aExpires, aRecords, tick, bActs, reconcile,
    all { true, s' = s },
  }

  // ───────────── 规则 ─────────────

  val bDone = s.bPhase == "done"
  val exposed = s.aPaid + s.bPaid > 1
  // 对账还能不能把这笔多付冲掉
  val stillFixable = fixable and s.now <= RECON_UNTIL

  /// R15、三种兜底：这笔业务最终只生效一次。对账允许中途多付，但结案时（或之后）不能还多着。
  val paidOnce = exposed implies stillFixable
  /// 冲正不冲掉换代前已经认领过的正当操作。
  val legitNotReversed = not(s.reversedLegit)
  /// 接手方以为付的是自己这一版的内容，落下去的就得是（改期、改金额时内容不同）。
  val effectIsCurrent = not(s.absorbedOld)

  val allRules = and { paidOnce, legitNotReversed, effectIsCurrent }
}

// ───────────── 几种落地方式，各查一遍 ─────────────

// 排空：最长在途 = 2 次 × 2 格 + 间隔 1 = 5，等 6 格、先查、下游有硬时限、旧方换代时就开始发。
module S56D_drain_ok {
  import FenceDownstream(FALLBACK = "drain", WAIT = 6, QUERY_FIRST = true, KEY_WITH_EPOCH = false,
    KEY_RETENTION = 9, HARD_LIMIT = true, LATE_START = 0, RECON_UNTIL = 99,
    SELECT_UNRECORDED = true, CAN_REVERT = true).*
}
// 坏的：不认号的下游什么兜底都没配。
module S56D_no_fallback {
  import FenceDownstream(FALLBACK = "none", WAIT = 6, QUERY_FIRST = true, KEY_WITH_EPOCH = false,
    KEY_RETENTION = 9, HARD_LIMIT = true, LATE_START = 0, RECON_UNTIL = 99,
    SELECT_UNRECORDED = true, CAN_REVERT = true).*
}
// 坏的：只等 2 格。
module S56D_wait_short {
  import FenceDownstream(FALLBACK = "drain", WAIT = 2, QUERY_FIRST = true, KEY_WITH_EPOCH = false,
    KEY_RETENTION = 9, HARD_LIMIT = true, LATE_START = 0, RECON_UNTIL = 99,
    SELECT_UNRECORDED = true, CAN_REVERT = true).*
}
// 等的时间刚好等于最长在途：下游在时限那一刻还执行。
module S56D_wait_equal {
  import FenceDownstream(FALLBACK = "drain", WAIT = 5, QUERY_FIRST = true, KEY_WITH_EPOCH = false,
    KEY_RETENTION = 9, HARD_LIMIT = true, LATE_START = 0, RECON_UNTIL = 99,
    SELECT_UNRECORDED = true, CAN_REVERT = true).*
}
// 坏的：等够就重发，不先查。
module S56D_no_query {
  import FenceDownstream(FALLBACK = "drain", WAIT = 6, QUERY_FIRST = false, KEY_WITH_EPOCH = false,
    KEY_RETENTION = 9, HARD_LIMIT = true, LATE_START = 0, RECON_UNTIL = 99,
    SELECT_UNRECORDED = true, CAN_REVERT = true).*
}
// 坏的：单次时限只是调用方的读超时。
module S56D_no_hard_limit {
  import FenceDownstream(FALLBACK = "drain", WAIT = 6, QUERY_FIRST = true, KEY_WITH_EPOCH = false,
    KEY_RETENTION = 9, HARD_LIMIT = false, LATE_START = 0, RECON_UNTIL = 99,
    SELECT_UNRECORDED = true, CAN_REVERT = true).*
}
// 坏的：旧方换代后第 3 格才开始发。
module S56D_late_start {
  import FenceDownstream(FALLBACK = "drain", WAIT = 6, QUERY_FIRST = true, KEY_WITH_EPOCH = false,
    KEY_RETENTION = 9, HARD_LIMIT = true, LATE_START = 3, RECON_UNTIL = 99,
    SELECT_UNRECORDED = true, CAN_REVERT = true).*
}
// 不带号的业务键：只付一次。
module S56D_key_business_ok {
  import FenceDownstream(FALLBACK = "key", WAIT = 6, QUERY_FIRST = true, KEY_WITH_EPOCH = false,
    KEY_RETENTION = 9, HARD_LIMIT = true, LATE_START = 0, RECON_UNTIL = 99,
    SELECT_UNRECORDED = true, CAN_REVERT = true).*
}
// 坏的：键里拼上号，新旧是两个键。
module S56D_key_with_epoch {
  import FenceDownstream(FALLBACK = "key", WAIT = 6, QUERY_FIRST = true, KEY_WITH_EPOCH = true,
    KEY_RETENTION = 9, HARD_LIMIT = true, LATE_START = 0, RECON_UNTIL = 99,
    SELECT_UNRECORDED = true, CAN_REVERT = true).*
}
// 坏的：下游记键的时间短过旧请求能活的时间。
module S56D_key_expires {
  import FenceDownstream(FALLBACK = "key", WAIT = 6, QUERY_FIRST = true, KEY_WITH_EPOCH = false,
    KEY_RETENTION = 1, HARD_LIMIT = false, LATE_START = 0, RECON_UNTIL = 99,
    SELECT_UNRECORDED = true, CAN_REVERT = true).*
}
// 对账一直跑、只冲没认领的。
module S56D_reconcile_ok {
  import FenceDownstream(FALLBACK = "reconcile", WAIT = 6, QUERY_FIRST = true,
    KEY_WITH_EPOCH = false, KEY_RETENTION = 9, HARD_LIMIT = true, LATE_START = 0, RECON_UNTIL = 99,
    SELECT_UNRECORDED = true, CAN_REVERT = true).*
}
// 坏的：换代后立刻对一次就结案。
module S56D_reconcile_once {
  import FenceDownstream(FALLBACK = "reconcile", WAIT = 6, QUERY_FIRST = true,
    KEY_WITH_EPOCH = false, KEY_RETENTION = 9, HARD_LIMIT = true, LATE_START = 0, RECON_UNTIL = 0,
    SELECT_UNRECORDED = true, CAN_REVERT = true).*
}
// 结案晚过最长在途 5（旧方按时开始、下游有硬时限）：成立。
module S56D_reconcile_after_life {
  import FenceDownstream(FALLBACK = "reconcile", WAIT = 6, QUERY_FIRST = true,
    KEY_WITH_EPOCH = false, KEY_RETENTION = 9, HARD_LIMIT = true, LATE_START = 0, RECON_UNTIL = 6,
    SELECT_UNRECORDED = true, CAN_REVERT = true).*
}
// 坏的：同上的结案时刻，旧方卡住后才发。
module S56D_reconcile_late_start {
  import FenceDownstream(FALLBACK = "reconcile", WAIT = 6, QUERY_FIRST = true,
    KEY_WITH_EPOCH = false, KEY_RETENTION = 9, HARD_LIMIT = true, LATE_START = 7, RECON_UNTIL = 6,
    SELECT_UNRECORDED = true, CAN_REVERT = true).*
}
// 坏的：同上的结案时刻，下游没有硬时限。
module S56D_reconcile_no_hard_limit {
  import FenceDownstream(FALLBACK = "reconcile", WAIT = 6, QUERY_FIRST = true,
    KEY_WITH_EPOCH = false, KEY_RETENTION = 9, HARD_LIMIT = false, LATE_START = 0, RECON_UNTIL = 6,
    SELECT_UNRECORDED = true, CAN_REVERT = true).*
}
// 坏的：按号冲正所有旧号的操作。
module S56D_reconcile_by_number {
  import FenceDownstream(FALLBACK = "reconcile", WAIT = 6, QUERY_FIRST = true,
    KEY_WITH_EPOCH = false, KEY_RETENTION = 9, HARD_LIMIT = true, LATE_START = 0, RECON_UNTIL = 99,
    SELECT_UNRECORDED = false, CAN_REVERT = true).*
}
// 坏的：撤不回的动作也选对账。
module S56D_reconcile_irreversible {
  import FenceDownstream(FALLBACK = "reconcile", WAIT = 6, QUERY_FIRST = true,
    KEY_WITH_EPOCH = false, KEY_RETENTION = 9, HARD_LIMIT = true, LATE_START = 0, RECON_UNTIL = 99,
    SELECT_UNRECORDED = true, CAN_REVERT = false).*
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

// @check S56I_ok allRules ok
// @check S56I_blind_increment oneTakerPerRound violation
// @check S56I_blind_increment noSharedNumber ok
// @check S56I_read_then_set noSharedNumber violation
// @check S56I_read_then_set oneTakerPerRound violation
// @check S56I_bump_separate changedMeansFenced violation
// @check S56I_bump_separate noSharedNumber violation
// @check S56I_effect_first handedIsDurable violation
// @check S56I_effect_first epochNeverGoesBack violation
// @check S56I_effect_first noSharedNumber violation
// @check S56I_retry_forgotten retryRecognized violation
// @check S56I_retry_forgotten noSharedNumber ok
// @check S56I_retry_forgotten oneTakerPerRound ok
// @check S56I_restore_as_is restoreVoidsOld violation
// @check S56I_restore_as_is epochNeverGoesBack violation
// @check S56I_restore_small_jump restoreVoidsOld violation
// @check S56I_restore_small_jump epochNeverGoesBack violation
// @check S56I_restore_big_jump restoreVoidsOld ok
// @check S56I_restore_big_jump epochNeverGoesBack ok
// @check S56I_wall_clock epochNeverGoesBack violation
// @check S56I_wall_clock noSharedNumber violation
// @check S56W_ok allRules ok
// @check S56W_reread_ok allRules ok
// @check S56W_lock_row_ok allRules ok
// @check S56W_read_then_write onlyCurrentLands violation
// @check S56W_subquery onlyCurrentLands violation
// @check S56W_unguarded onlyCurrentLands violation
// @check S56W_cached onlyCurrentLands violation
// @check S56W_tolerate_one onlyCurrentLands violation
// @check S56W_narrow_number onlyCurrentLands violation
// @check S56W_wide_enough allRules ok
// @check S56W_missing_passes onlyCurrentLands violation
// @check S56W_silent rejectionIsVisible violation
// @check S56W_silent onlyCurrentLands ok
// @check S56W_retry_same noRetryAfterFenced violation
// @check S56W_retry_same onlyCurrentLands ok
// @check S56W_retry_after_loss noOldResultAfterFenced violation
// @check S56W_swap_number onlyCurrentLands violation
// @check S56W_swap_number noOldResultAfterFenced violation
// @check S56W_reclaim_stale onlyCurrentLands violation
// @check S56W_reclaim_stale noOldResultAfterFenced violation
// @check S56W_reclaim_stale newOwnerNotUsurped ok
// @check S56W_reclaim_blind newOwnerNotUsurped violation
// @check S56W_reclaim_blind onlyCurrentLands ok
// @check S56Q_ok allRules ok
// @check S56Q_read_only verdictHolds violation
// @check S56Q_two_step verdictHolds violation
// @check S56R_ok allRules ok
// @check S56R_no_follow noOldAfterNewSeen violation
// @check S56R_follow_only noOldAfterEffective violation
// @check S56R_follow_only noOldAfterNewSeen ok
// @check S56R_stamp_late noOldAfterEffective violation
// @check S56R_stamp_late noOldAfterNewSeen violation
// @check S56R_step_down_only allRules ok
// @check S56R_accept_ahead aheadNotAccepted violation
// @check S56R_late_reject currentNotStopped violation
// @check S56T_ok allRules ok
// @check S56T_no_compare staleTaskNoEffect violation
// @check S56T_check_then_act staleTaskNoEffect violation
// @check S56T_reschedule_not_listed staleTaskNoEffect violation
// @check S56T_transfer_drops_task dueTaskNotLost violation
// @check S56T_transfer_drops_task staleTaskNoEffect ok
// @check S56T_enqueue_separate dueTaskNotLost violation
// @check S56T_enqueue_separate staleTaskNoEffect ok
// @check S56T_retention_short dueTaskNotLost violation
// @check S56T_retention_short staleTaskNoEffect ok
// @check S56T_retention_short_runs staleTaskNoEffect violation
// @check S56T_retention_equal dueTaskNotLost violation
// @check S56T_stale_retried staleNotFailure violation
// @check S56T_stale_silent staleRecorded violation
// @check S56D_drain_ok allRules ok
// @check S56D_no_fallback paidOnce violation
// @check S56D_wait_short paidOnce violation
// @check S56D_wait_equal paidOnce violation
// @check S56D_no_query paidOnce violation
// @check S56D_no_hard_limit paidOnce violation
// @check S56D_late_start paidOnce violation
// @check S56D_key_business_ok effectIsCurrent violation
// @check S56D_key_business_ok paidOnce ok
// @check S56D_key_with_epoch paidOnce violation
// @check S56D_key_expires paidOnce violation
// @check S56D_reconcile_ok allRules ok
// @check S56D_reconcile_once paidOnce violation
// @check S56D_reconcile_after_life paidOnce ok
// @check S56D_reconcile_late_start paidOnce violation
// @check S56D_reconcile_no_hard_limit paidOnce violation
// @check S56D_reconcile_by_number legitNotReversed violation
// @check S56D_reconcile_by_number paidOnce ok
// @check S56D_reconcile_irreversible paidOnce violation
