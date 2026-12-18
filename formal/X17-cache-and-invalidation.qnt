// -*- mode: Bluespec; -*-
// 构形 X17「缓存与失效」的形式化描述。三个变体各一个模块：
//   FillOnMiss          S38 未命中填充（没有就由框架去取，同一份同时只取一次）
//   InvalidateOnChange   S39 改时通知失效（改的一方找得到所有副本，改的时候通知作废）
//   ValidateOnUse        S40 用时校验（改的一方找不到副本，只管把版本号加一，用的人用之前自己比）
//
// 这份文件和任何编程语言、框架、存储都无关。重点不是把规格卡抄一遍，而是把卡上
// 没写、但落地时必须有人决定的几件事变成 const，让检查器告诉我们每种选择的后果：
//   · 源头变了和缓存填充完成，谁先谁后，会不会把旧值当成新值写回去；
//   · 缓存放在哪个进程、通知和提交谁先谁后；
//   · 过期时间能不能把「一直是旧的」变成「最多旧这么久」。
// 时间一律用「走了一格」的动作加一个很小的有界计数器表示，不用真实时钟。
//
// 怎么跑见同目录 README.md。

// ═════════════════════════════════════════════════════════════════════════════
// 变体 S38：未命中填充
//
// 真实教训（聚合支付试做）：甲去取（读到旧值）→ 乙改了源头并作废了缓存 →
// 甲把旧值填进缓存，旧值就一直留着。这是本模块要演示的头号竞态。
// ═════════════════════════════════════════════════════════════════════════════

module FillOnMiss {

  // ───────────── 业务填的：填充函数会怎么表现（扩展点） ─────────────
  // 填充函数只做一件事：读源头当时的版本号，把对应的值取回来。
  // 它可能成功（"ok"），也可能明确失败（"fail"）；不建模「结果不明」，
  // 因为单飞和失效竞态这两件事，光靠「成功/失败」已经能演示清楚。
  // 简化假设：取到的值和它读到的版本号相等（下面直接把 value 设成 version，
  // 这样「缓存里的值是不是旧的」就等价于「缓存里的版本号是不是旧的」，不用额外建一张值表）。

  // ───────────── 落地时要定的事 ─────────────

  // 框架是不是真的保证「同一个键同时只有一次填充在跑」。
  // 假的话，第二个请求会在还在填的时候自己又发起一次。
  const FRAMEWORK_SINGLEFLIGHT: bool

  // 源头变了、缓存失效之后，填充完成准备发布那一刻，怎么防止把旧值写回去：
  //   "none"    不防：填完就无条件写回缓存（这正是试做里出过的真实事故）
  //   "version" 发布前比一次版本号，跟当初读到的不一样就放弃这次填充
  //   "fence"   作废发生时在这一次填充上做一个「此后取到的不算」的标记，发布前看这个标记
  const DEFENSE: str

  // 填充那一方中途没了，等着的人要不要有个上限，过了就不再傻等。
  const HAS_TIMEOUT: bool

  // 填充失败之后，框架是不是真的把占位撤掉（撤了，位置才能让后面的人重新填）。
  const FRAMEWORK_RESETS_ON_FAIL: bool

  // 填充那一方中途没了，最多演示几次。
  const CRASHES: int

  // 等待超时前，最多允许「走」多少格（没有真实时钟，用格数代替时间）。
  const TIMEOUT_BOUND: int

  // ───────────── 落地选择自己合不合规（启动时就能查） ─────────────
  pure val wellFormed = Set("none", "version", "fence").contains(DEFENSE)

  // 穷举检查要跑得完，源头的版本号和同时在跑的填充数都得是有界的小数，
  // 不是真的业务限制。
  pure val MAX_VERSION = 3
  pure val MAX_FILLERS = 2

  // ───────────── 状态 ─────────────
  type Source = { value: int, version: int }
  type Cache = { value: int, version: int }

  type State = {
    source: Source,                 // 源头：真正的数据，只增版本号
    cacheState: str,                // "absent" | "filling" | "present"
    cache: Cache,                   // cacheState == "present" 时才有意义
    fillersActive: int,             // 正在填这个键的人数，正常应该不超过 1
    startVersion: int,              // 最近一次开始填充时读到的源头版本号
    tombstoned: bool,               // "fence" 防线：这一轮填充已经被源头的变化标记作废
    fillerCrashed: bool,            // 填充那一方中途没了
    ticksStuck: int,                // 没了之后，等待的人已经等了几格
    crashesLeft: int,
  }

  var s: State

  action init = s' = {
    source: { value: 0, version: 0 },
    cacheState: "absent",
    cache: { value: 0, version: 0 },
    fillersActive: 0,
    startVersion: 0,
    tombstoned: false,
    fillerCrashed: false,
    ticksStuck: 0,
    crashesLeft: CRASHES,
  }

  // ───────────── 框架：固定的流程 ─────────────

  // 没命中，开始填充。单飞成立时，只有「没有人在填」才能开始；
  // 单飞被关掉（框架少做了这一步）时，正在填也能再开始一次，制造并发填充。
  action startFill = all {
    not(s.fillerCrashed), s.fillersActive < MAX_FILLERS,
    if (FRAMEWORK_SINGLEFLIGHT) s.cacheState == "absent"
    else (s.cacheState == "absent" or s.cacheState == "filling"),
    s' = { ...s,
      fillersActive: s.fillersActive + 1,
      cacheState: "filling",
      startVersion: s.source.version,
      tombstoned: if (s.fillersActive == 0) false else s.tombstoned,
    },
  }

  // 源头变了（比如改价）：版本号加一；如果这时候缓存是「有」，直接作废成「没有」；
  // 如果这时候正好有一次填充在跑，给它打上「此后取到的不算」的标记（fence 防线用）。
  action changeSource = {
    nondet v = Set(1, 2).oneOf()
    all {
      s.source.version < MAX_VERSION,
      s' = { ...s,
        source: { value: v, version: s.source.version + 1 },
        cacheState: if (s.cacheState == "present") "absent" else s.cacheState,
        tombstoned: if (s.cacheState == "filling") true else s.tombstoned,
      },
    }
  }

  // 填充结束，按结果决定发布还是放弃。
  action finishFill = {
    nondet outcome = Set("ok", "fail").oneOf()
    val pass =
      if (DEFENSE == "version") s.source.version == s.startVersion
      else if (DEFENSE == "fence") not(s.tombstoned)
      else true
    all {
      s.cacheState == "filling", s.fillersActive > 0, not(s.fillerCrashed),
      s' = if (outcome == "fail")
             { ...s, fillersActive: s.fillersActive - 1,
               cacheState:
                 if (not(FRAMEWORK_RESETS_ON_FAIL)) "filling"
                 else (if (s.fillersActive - 1 == 0) "absent" else "filling") }
           else if (pass)
             { ...s, fillersActive: s.fillersActive - 1, cacheState: "present",
               cache: { value: s.startVersion, version: s.startVersion } }
           else
             // 发布前发现守不住：放弃这次填充，不写回去，交给下一次重新来
             { ...s, fillersActive: s.fillersActive - 1, cacheState: "absent" },
    }
  }

  // 填充那一方中途没了。
  action crashFiller = all {
    s.cacheState == "filling", s.fillersActive > 0, s.crashesLeft > 0, not(s.fillerCrashed),
    s' = { ...s, fillerCrashed: true, crashesLeft: s.crashesLeft - 1 },
  }

  // 走一格：没了之后，等待的人多等一格；到了声明的上限，有超时就强制放人，没有就一直卡住。
  action tick = all {
    s.fillerCrashed, s.ticksStuck < TIMEOUT_BOUND,
    s' = if (s.ticksStuck + 1 >= TIMEOUT_BOUND and HAS_TIMEOUT)
           { ...s, cacheState: "absent", fillerCrashed: false, fillersActive: 0,
             ticksStuck: 0, tombstoned: false }
         else
           { ...s, ticksStuck: s.ticksStuck + 1 },
  }

  action step = any {
    startFill, changeSource, finishFill, crashFiller, tick,
    all { true, s' = s },
  }

  // ───────────── 规则 ─────────────

  /// 对应 S38 的 R3：占位期间，同一个键同时只有一份在填。
  val singleFlight = s.fillersActive <= 1

  /// 对应 S38 的 R2：占位不能悬空——「正在填」这个状态必须对应真有人在填。
  val noOrphanPlaceholder = (s.cacheState == "filling") implies (s.fillersActive > 0)

  /// 对应 S38 的 R7（填充失败/过期不能被当成最终结果）：缓存里「有」的那一份，
  /// 版本号必须跟源头现在的版本号一致——这正是「甲读到旧值、乙改完源头作废、
  /// 甲把旧值填回去，旧值就再也出不来」这条真实事故的检查版。
  val cacheNeverStale = (s.cacheState == "present") implies (s.cache.version == s.source.version)

  /// 对应 S38 的 R4、R8：填充那一方没了，等待的人不能永远等下去。
  val noPermanentStuck = not (s.fillerCrashed and s.ticksStuck >= TIMEOUT_BOUND and s.cacheState == "filling")

  val allRules = and { singleFlight, noOrphanPlaceholder, cacheNeverStale, noPermanentStuck }
}

// 好的：单飞成立，发布前比版本号，超时放人，失败正确撤占位。
module F_good_version {
  import FillOnMiss(FRAMEWORK_SINGLEFLIGHT = true, DEFENSE = "version", HAS_TIMEOUT = true,
    FRAMEWORK_RESETS_ON_FAIL = true, CRASHES = 1, TIMEOUT_BOUND = 2).*
}
// 好的：换一种挡法——作废时打「此后取到的不算」的标记，不比版本号。
module F_good_fence {
  import FillOnMiss(FRAMEWORK_SINGLEFLIGHT = true, DEFENSE = "fence", HAS_TIMEOUT = true,
    FRAMEWORK_RESETS_ON_FAIL = true, CRASHES = 1, TIMEOUT_BOUND = 2).*
}
// 坏的：框架没做单飞这一步。
module F_bad_singleflight {
  import FillOnMiss(FRAMEWORK_SINGLEFLIGHT = false, DEFENSE = "version", HAS_TIMEOUT = true,
    FRAMEWORK_RESETS_ON_FAIL = true, CRASHES = 1, TIMEOUT_BOUND = 2).*
}
// 坏的：失败之后框架没把占位撤掉。
module F_bad_orphan {
  import FillOnMiss(FRAMEWORK_SINGLEFLIGHT = true, DEFENSE = "version", HAS_TIMEOUT = true,
    FRAMEWORK_RESETS_ON_FAIL = false, CRASHES = 0, TIMEOUT_BOUND = 2).*
}
// 坏的：发布前什么都不比，就是那条真实事故。
module F_bad_race {
  import FillOnMiss(FRAMEWORK_SINGLEFLIGHT = true, DEFENSE = "none", HAS_TIMEOUT = true,
    FRAMEWORK_RESETS_ON_FAIL = true, CRASHES = 0, TIMEOUT_BOUND = 2).*
}
// 坏的：等待没有超时，填充那一方一没，等待的人永远卡住。
module F_bad_timeout {
  import FillOnMiss(FRAMEWORK_SINGLEFLIGHT = true, DEFENSE = "version", HAS_TIMEOUT = false,
    FRAMEWORK_RESETS_ON_FAIL = true, CRASHES = 1, TIMEOUT_BOUND = 2).*
}
// 坏的：挡法这一项写错了，不是三选一里的任何一个。
module F_bad_table {
  import FillOnMiss(FRAMEWORK_SINGLEFLIGHT = true, DEFENSE = "bogus", HAS_TIMEOUT = true,
    FRAMEWORK_RESETS_ON_FAIL = true, CRASHES = 0, TIMEOUT_BOUND = 2).*
}

// ───────────── 检查清单（S38 部分） ─────────────
// @check F_good_version wellFormed ok static
// @check F_good_version allRules ok
// @check F_good_fence wellFormed ok static
// @check F_good_fence allRules ok
// @check F_bad_singleflight singleFlight violation
// @check F_bad_singleflight cacheNeverStale ok
// @check F_bad_orphan noOrphanPlaceholder violation
// @check F_bad_race cacheNeverStale violation
// @check F_bad_race singleFlight ok
// @check F_bad_timeout noPermanentStuck violation
// @check F_bad_timeout cacheNeverStale ok
// @check F_bad_table wellFormed violation static

// ═════════════════════════════════════════════════════════════════════════════
// 变体 S39：改时通知失效
//
// 真实教训（聚合支付试做）：费率和商户状态的缓存，事务提交后在回调里作废一次，
// 没有过期时间。多实例下，提交和发通知之间进程没了，刚被冻结的商户可能继续被放行。
// 本模块把「缓存放在哪个进程」「通知放在提交前还是后」「有没有过期时间兜底」
// 都做成落地选择，看哪种组合能救回这条事故。
// ═════════════════════════════════════════════════════════════════════════════

module InvalidateOnChange {

  // ───────────── 业务填的：失效回调（扩展点） ─────────────
  // 回调只做一件事：把自己这份标记为「和源头一致」。按 S39 的硬规则，
  // 回调里不许重建、不许再读源头，所以这里不给它这个能力——它要么被调到、要么没被调到，
  // 没有「调到了但做错了」这种中间状态，由下面的框架流程保证。

  // ───────────── 落地时要定的事 ─────────────

  // 通知放在改源头的事务提交之前，还是之后。
  const NOTIFY_TIMING: str        // "before_commit" | "after_commit"

  // 缓存放在哪：和改源头的代码同一个进程，还是别的进程/别的实例。
  // 同一个进程时，进程没了缓存也跟着没了，不会留下旧值；在别处就不一定。
  const CACHE_LOCATION: str       // "same_process" | "other_process"

  // 除了推送通知，缓存项要不要再给一个过期时间兜底。
  const HAS_TTL: bool

  // 过期时间，用「走了几格」表示。
  const TTL_BOUND: int

  // 提交和发通知之间，进程最多演示没了几次。
  const CRASHES: int

  pure val wellFormed =
    Set("before_commit", "after_commit").contains(NOTIFY_TIMING) and
    Set("same_process", "other_process").contains(CACHE_LOCATION)

  // ───────────── 状态 ─────────────
  type State = {
    phase: str,            // "idle" | "pending" | "committed"
    sourceFrozen: bool,    // 源头的真相：商户是不是已经被冻结
    cacheFrozen: bool,     // 这一份缓存认为的商户状态
    cacheAge: int,         // 这份缓存和源头不一致，已经「走」了几格
    notifySent: bool,      // 这一次改动的失效通知有没有发出去
    notifyLost: bool,      // 通知在半路丢了（进程没了），这辈子不会再补发
    crashesLeft: int,
  }

  var s: State

  action init = s' = {
    phase: "idle", sourceFrozen: false, cacheFrozen: false, cacheAge: 0,
    notifySent: false, notifyLost: false, crashesLeft: CRASHES,
  }

  // ───────────── 框架：固定的流程 ─────────────

  action begin = all {
    s.phase == "idle",
    s' = { ...s, phase: "pending" },
  }

  // 通知放在提交之前：先把缓存清成「跟现在的源头一致」（这时候源头还没提交，
  // 所以清出来的其实还是旧状态），随后提交生效。提交之后没有人会再通知一次，
  // 这一份「旧状态」就这样被当成了最终结果——这是「提交前作废」的真实风险。
  action commitBeforeNotify = all {
    s.phase == "pending", NOTIFY_TIMING == "before_commit",
    s' = { ...s, phase: "committed", sourceFrozen: true,
           cacheFrozen: false, cacheAge: 0, notifySent: true },
  }

  // 通知放在提交之后：先提交生效，这一刻还没来得及发通知，留出一个窗口。
  action commitAfterNotifyGap = all {
    s.phase == "pending", NOTIFY_TIMING == "after_commit",
    s' = { ...s, phase: "committed", sourceFrozen: true },
  }

  // 窗口期内把通知发出去：缓存变得和源头一致。
  action sendNotify = all {
    s.phase == "committed", not(s.notifySent), not(s.notifyLost),
    s' = { ...s, notifySent: true, cacheFrozen: true, cacheAge: 0 },
  }

  // 窗口期内进程没了，通知发不出去了。缓存在同一个进程的话，进程没了缓存也跟着没了，
  // 相当于自动变得和源头一致（下次自然用新值）；缓存在别的进程/别的实例，
  // 原样留着，谁都不知道它已经是旧的。
  action crashBeforeNotify = all {
    s.phase == "committed", not(s.notifySent), not(s.notifyLost), s.crashesLeft > 0,
    s' = { ...s, crashesLeft: s.crashesLeft - 1, notifyLost: true,
           cacheFrozen: if (CACHE_LOCATION == "same_process") true else s.cacheFrozen },
  }

  // 走一格：缓存和源头不一致时多等一格；到了声明的过期时间，有兜底就直接拉齐，
  // 没有就一直卡在「走了这么多格还是不对」。
  action tick = all {
    s.cacheFrozen != s.sourceFrozen, s.cacheAge < TTL_BOUND,
    s' = if (s.cacheAge + 1 >= TTL_BOUND and HAS_TTL)
           { ...s, cacheFrozen: s.sourceFrozen, cacheAge: 0 }
         else
           { ...s, cacheAge: s.cacheAge + 1 },
  }

  action step = any {
    begin, commitBeforeNotify, commitAfterNotifyGap, sendNotify, crashBeforeNotify, tick,
    all { true, s' = s },
  }

  // ───────────── 规则 ─────────────

  /// 对应 S39 的 R2、R7：改完源头之后，缓存和源头不一致最多只能持续到声明的
  /// 过期时间；没有过期时间兜底，又没收到通知，就会一直不对，没有上限。
  val boundedStaleness = (s.cacheAge >= TTL_BOUND) implies (s.cacheFrozen == s.sourceFrozen)

  val allRules = boundedStaleness
}

// 坏的（检查器推翻了一个想当然的假设）：缓存就在改源头的同一个进程里，
// 没有过期时间兜底。本以为「同进程，进程没了缓存也跟着没了」就够安全，
// 但检查器找到的反例是：进程压根不崩溃，通知也一直没被调度到去发，
// 这条轨迹同样合法——「同进程」只在真的崩溃发生时才帮上忙，不崩溃、
// 又没有过期时间，照样可能一直不一致。
module N_same_process_no_ttl {
  import InvalidateOnChange(NOTIFY_TIMING = "after_commit", CACHE_LOCATION = "same_process",
    HAS_TTL = false, TTL_BOUND = 2, CRASHES = 1).*
}
// 好的（推荐落地）：缓存在别的实例上，但有过期时间兜底，能把「一直旧」变成「最多旧这么久」。
module N_good_ttl_rescue {
  import InvalidateOnChange(NOTIFY_TIMING = "after_commit", CACHE_LOCATION = "other_process",
    HAS_TTL = true, TTL_BOUND = 2, CRASHES = 1).*
}
// 好的：提交前作废这条路即使出问题，过期时间照样能救回来。
module N_good_ttl_rescue_before {
  import InvalidateOnChange(NOTIFY_TIMING = "before_commit", CACHE_LOCATION = "other_process",
    HAS_TTL = true, TTL_BOUND = 2, CRASHES = 0).*
}
// 坏的：聚合支付试做里的真实事故——提交后、通知前进程没了，缓存在别的实例上，没有过期时间。
module N_bad_crash_other_process {
  import InvalidateOnChange(NOTIFY_TIMING = "after_commit", CACHE_LOCATION = "other_process",
    HAS_TTL = false, TTL_BOUND = 2, CRASHES = 1).*
}
// 坏的：通知放在提交之前，没有过期时间兜底。
module N_bad_before_commit_race {
  import InvalidateOnChange(NOTIFY_TIMING = "before_commit", CACHE_LOCATION = "other_process",
    HAS_TTL = false, TTL_BOUND = 2, CRASHES = 0).*
}
// 坏的：通知时机这一项写错了。
module N_bad_table {
  import InvalidateOnChange(NOTIFY_TIMING = "sometimes", CACHE_LOCATION = "other_process",
    HAS_TTL = true, TTL_BOUND = 2, CRASHES = 0).*
}

// ═════════════════════════════════════════════════════════════════════════════
// 变体 S40：用时校验
//
// 规格卡的遗留问题点出：比版本和真正使用之间，源头可能又变了，能容忍多久的
// 旧值要有明确说法。本模块把「用之前是不是真的经过统一入口比对」「声明的容忍
// 上限是不是真被框架卡住」「版本来源连不上时怎么办」都做成落地选择。
// ═════════════════════════════════════════════════════════════════════════════

module ValidateOnUse {

  // ───────────── 业务填的：版本来源（扩展点） ─────────────
  // 版本来源只回答两件事：现在的版本号是多少；连不连得上。
  // 连不上是它唯一可能的「表现」，用 SOURCE_MAY_BE_UNAVAILABLE 这个开关的
  // 非确定选择来表达，不用额外建类型。

  // ───────────── 落地时要定的事 ─────────────

  // 使用是不是真的经过框架的统一入口去比版本号；为假表示业务绕过入口直接用缓存里的原始值。
  const CHECK_BEFORE_USE: bool

  // 声明的容忍上限：比对之后到真正使用之前，最多允许源头再变几次（用「走了几格」代替时间）。
  const GAP_TICKS: int

  // 框架是不是真的把这个声明的上限卡住；假的话，比完之后源头爱变几次就变几次。
  const FRAMEWORK_ENFORCES_GAP_BOUND: bool

  // 版本来源连不上时的声明：直接报错不用，还是先用手上这份旧的。
  const UNAVAILABLE_FALLBACK: str   // "fail" | "use_old"

  // 框架是不是真的照着声明的那种做；假的话，不管声明的是哪种，都当成「连上了」继续走。
  const FRAMEWORK_HONORS_FALLBACK: bool

  // 这次环境里，版本来源会不会连不上（环境特性，不是兜底策略本身）。
  const SOURCE_MAY_BE_UNAVAILABLE: bool

  pure val wellFormed = Set("fail", "use_old").contains(UNAVAILABLE_FALLBACK) and GAP_TICKS >= 0

  pure val MAX_VERSION = 4

  // ───────────── 状态 ─────────────
  type State = {
    phase: str,              // "idle"（可以发起新一轮比对） | "checked"（已经比过，等着被用）
    sourceVersion: int,      // 源头只增的版本号
    cacheVersion: int,       // 缓存项记下的版本号
    checkedAtVersion: int,   // 最近一次比对时，源头的版本号
    bumpsInGap: int,         // 比对完成之后，源头又变了几次
    staleness: int,          // 上一次真正使用时，比它比对那一刻多走了几格
    unavailableNow: bool,    // 最近一次尝试比对，版本来源连没连上
  }

  var s: State

  action init = s' = {
    phase: "idle", sourceVersion: 0, cacheVersion: 0, checkedAtVersion: 0,
    bumpsInGap: 0, staleness: 0, unavailableNow: false,
  }

  // ───────────── 框架：固定的流程 ─────────────

  // 源头变化：只管把版本号加一，不找任何缓存（R1）。
  // 已经比对完、还没被使用的这段窗口里，源头还能不能继续变，由声明的上限
  // 和框架是否真的卡住它共同决定。
  action bumpSource = all {
    s.sourceVersion < MAX_VERSION,
    (s.phase == "idle") or
      (s.phase == "checked" and FRAMEWORK_ENFORCES_GAP_BOUND and s.bumpsInGap < GAP_TICKS) or
      (s.phase == "checked" and not(FRAMEWORK_ENFORCES_GAP_BOUND)),
    s' = { ...s, sourceVersion: s.sourceVersion + 1,
           bumpsInGap: if (s.phase == "checked") s.bumpsInGap + 1 else s.bumpsInGap },
  }

  // 使用之前的比对（框架统一入口）。版本来源可能连不上，按声明的兜底处理；
  // 框架没照做时，不管声明的是哪种，都当成连上了继续往下走。
  action compare = {
    nondet unavail = (if (SOURCE_MAY_BE_UNAVAILABLE) Set(true, false) else Set(false)).oneOf()
    all {
      CHECK_BEFORE_USE, s.phase == "idle",
      s' =
        if (not(unavail))
          { ...s, phase: "checked", cacheVersion: s.sourceVersion,
            checkedAtVersion: s.sourceVersion, bumpsInGap: 0, unavailableNow: false }
        else if (not(FRAMEWORK_HONORS_FALLBACK))
          { ...s, phase: "checked", cacheVersion: s.sourceVersion,
            checkedAtVersion: s.sourceVersion, bumpsInGap: 0, unavailableNow: true }
        else if (UNAVAILABLE_FALLBACK == "fail")
          { ...s, unavailableNow: true }
        else
          // 声明的是「连不上就先用旧的」：不刷新版本号，带着旧记号继续往下走。
          { ...s, phase: "checked", bumpsInGap: 0, unavailableNow: true },
    }
  }

  // 经过入口真正使用一次：用到的值是不是比上一次比对时的版本更旧，记下来。
  action useWithGate = all {
    CHECK_BEFORE_USE, s.phase == "checked",
    s' = { ...s, phase: "idle", staleness: s.sourceVersion - s.checkedAtVersion, bumpsInGap: 0 },
  }

  // 业务绕开框架入口，直接读缓存里从没刷新过的原始值。
  action useBypass = all {
    not(CHECK_BEFORE_USE),
    s' = { ...s, staleness: s.sourceVersion - s.cacheVersion },
  }

  action step = any {
    bumpSource, compare, useWithGate, useBypass,
    all { true, s' = s },
  }

  // ───────────── 规则 ─────────────

  /// 对应 S40 的 R2、R3、R4（用之前必须经统一入口比对，比对完还不能比上次的更旧）：
  /// 用到的值不会比上一次比对时的版本更旧，旧多少不超过声明的上限。
  val boundedStalenessAtUse = s.staleness <= GAP_TICKS

  /// 对应 S40 的 R8：版本来源连不上时，必须照声明的那种处理，不能不声不响地照常放行。
  val fallbackHonored = (s.unavailableNow and UNAVAILABLE_FALLBACK == "fail") implies (s.phase == "idle")

  val allRules = and { boundedStalenessAtUse, fallbackHonored }
}

// 好的：经统一入口比对，声明的容忍上限被真正卡住，连不上就报错。
module V_good {
  import ValidateOnUse(CHECK_BEFORE_USE = true, GAP_TICKS = 1, FRAMEWORK_ENFORCES_GAP_BOUND = true,
    UNAVAILABLE_FALLBACK = "fail", FRAMEWORK_HONORS_FALLBACK = true, SOURCE_MAY_BE_UNAVAILABLE = true).*
}
// 坏的（检查器推翻了另一个想当然的假设）：换一种兜底策略——连不上就先用旧的，
// 框架也真照做。本以为「框架照做声明」就等于「安全」，但检查器的反例是：
// 选了这种兜底，就是显式放弃了「不超过声明上限」这条承诺——旧到多久完全看
// 运气，不再有界。这条规则在这种策略下本该被推翻；选它就要接受这个代价。
module V_good_use_old_policy {
  import ValidateOnUse(CHECK_BEFORE_USE = true, GAP_TICKS = 1, FRAMEWORK_ENFORCES_GAP_BOUND = true,
    UNAVAILABLE_FALLBACK = "use_old", FRAMEWORK_HONORS_FALLBACK = true, SOURCE_MAY_BE_UNAVAILABLE = true).*
}
// 坏的：业务绕开统一入口，直接用缓存里从没刷新过的原始值。
module V_bad_bypass {
  import ValidateOnUse(CHECK_BEFORE_USE = false, GAP_TICKS = 1, FRAMEWORK_ENFORCES_GAP_BOUND = true,
    UNAVAILABLE_FALLBACK = "fail", FRAMEWORK_HONORS_FALLBACK = true, SOURCE_MAY_BE_UNAVAILABLE = false).*
}
// 坏的：声明了容忍上限，框架却没有真正卡住它。
module V_bad_gap_unenforced {
  import ValidateOnUse(CHECK_BEFORE_USE = true, GAP_TICKS = 1, FRAMEWORK_ENFORCES_GAP_BOUND = false,
    UNAVAILABLE_FALLBACK = "fail", FRAMEWORK_HONORS_FALLBACK = true, SOURCE_MAY_BE_UNAVAILABLE = false).*
}
// 坏的：声明的是连不上就报错，框架却不照做，照常放行。
module V_bad_fallback_ignored {
  import ValidateOnUse(CHECK_BEFORE_USE = true, GAP_TICKS = 1, FRAMEWORK_ENFORCES_GAP_BOUND = true,
    UNAVAILABLE_FALLBACK = "fail", FRAMEWORK_HONORS_FALLBACK = false, SOURCE_MAY_BE_UNAVAILABLE = true).*
}
// 坏的：兜底策略这一项写错了。
module V_bad_table {
  import ValidateOnUse(CHECK_BEFORE_USE = true, GAP_TICKS = 1, FRAMEWORK_ENFORCES_GAP_BOUND = true,
    UNAVAILABLE_FALLBACK = "maybe", FRAMEWORK_HONORS_FALLBACK = true, SOURCE_MAY_BE_UNAVAILABLE = false).*
}

// ───────────── 检查清单（S39、S40 部分） ─────────────
// @check N_same_process_no_ttl wellFormed ok static
// @check N_same_process_no_ttl boundedStaleness violation
// @check N_good_ttl_rescue boundedStaleness ok
// @check N_good_ttl_rescue_before boundedStaleness ok
// @check N_bad_crash_other_process boundedStaleness violation
// @check N_bad_before_commit_race boundedStaleness violation
// @check N_bad_table wellFormed violation static
// @check V_good wellFormed ok static
// @check V_good boundedStalenessAtUse ok
// @check V_good fallbackHonored ok
// @check V_good_use_old_policy boundedStalenessAtUse violation
// @check V_good_use_old_policy fallbackHonored ok
// @check V_bad_bypass boundedStalenessAtUse violation
// @check V_bad_gap_unenforced boundedStalenessAtUse violation
// @check V_bad_fallback_ignored fallbackHonored violation
// @check V_bad_table wellFormed violation static
