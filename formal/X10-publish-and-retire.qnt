// -*- mode: Bluespec; -*-
// 构形 X10「发布与下线」的形式化描述。三个变体：
//   TwoPhaseLifecycle  S15 两段式生命周期（对象的生与死：建好了才露面；下线先摘牌、等用完、再拆）
//   GateAndDrain       S16 关闸排空（运行中暂停一下改个东西：先挡新来的、等在途的走完、改、再放行）
//   CooperativeStop    S55 协作式停止，记号、终态、续做、重起这一面（叫在途的长事提前收场）
//   StopWindDown       S55 看到记号以后：不开新活、子动作、清理与补偿
//   StopTiming         S55 几个时间数之间的关系（送达、自查间隔、收尾、停止等待、判死、停机宽限）
//
// 这份文件和任何编程语言、框架、存储都无关。规格卡（S15、S16、S55）本身是从内核总结出来的：
// 内核进程不会中途消失、也没有数据库事务，所以卡上很少提「状态放哪」「进程没了怎么办」。
// 这两件事恰恰是业务系统里最容易出错的地方，下面把它们当成「落地时要定的事」显式建模出来。
//
// 怎么跑见同目录 README.md 和 X10-publish-and-retire.md。

module TwoPhaseLifecycle {

  // ───────────── 业务填的（扩展点） ─────────────

  // 初始化这一步会不会失败（扩展点可能的表现，不写实现，只写「它可能怎样」）。
  const INIT_MAY_FAIL: bool

  // ───────────── 落地时要定的事 ─────────────

  // 会同时来用这个对象的参与者（比如两个下单请求）。这是「多个参与者同时来」这件事的规模。
  const ACTORS: Set[str]

  // 「正在发布 / 还有谁握着引用」这件事记在哪：
  //   "durable"  框架自己的记录落盘（或者等价的共享存储），进程重启后能恢复
  //   "memory"   框架自己的记录只在内存里，进程重启后就当什么都没发生过
  const STORE: str

  // 进程中途没了，最多考虑几次。0 表示不考虑。
  const CRASHES: int

  // 「查到」和「计数加一」是不是同一步（同一次检查）完成：
  //   true   原子完成：查到的同时就算进去了，查不到就什么都不会发生
  //   false  拆成两步：先看一眼在不在，再去加计数——中间对象可能被摘牌、被拆
  const ATOMIC_ACQUIRE: bool

  // ───────────── 框架有没有做该做的事（用来看少做一步会怎样） ─────────────

  // 建造阶段，对象是不是已经能被查到了。正确答案是不能（R1、R2）：
  //   true   「先登记后初始化」的错误做法：建造阶段也查得到
  //   false  正确做法：只有发布之后才查得到
  const REGISTER_BEFORE_INIT: bool

  // 发布之前，框架是不是真的检查了「初始化已经成功」（R1）。
  const PUBLISH_CHECKS_OUTCOME: bool

  // 拆除之后，允不允许同一个编号重新走一遍「建好再发布」。正确答案是不允许（R6）。
  const ALLOW_REPUBLISH: bool

  // ───────────── 对扩展点的假设 ─────────────
  // 初始化失败了就是失败了，这里不要求它可重做；release 整个流程只会被框架调用一次，
  // 业务代码不需要自己判断「调用了没有」。下面只建模「初始化成功还是失败」，
  // 不考虑结果不明（结果不明是 X07/X11 的事）。

  // ───────────── 状态 ─────────────

  // phase 的四个取值，所有这一类对象都一样：
  //   "Building"      暗处建造，还没发布（正常情况下查不到）
  //   "Published"     已发布，使用者能查到、能拿到引用
  //   "Unpublishing"  已摘牌，不再接受新引用，但还有人在用
  //   "Gone"          已经 release，彻底不存在
  type State = {
    phase: str,
    initOutcome: str,          // "pending" | "ok" | "fail"
    refcount: int,             // 框架自己记的「还有几个人握着引用」
    actorState: str -> str,    // 每个参与者自己的状态："idle" | "peeked" | "holding"（参与者自己记的，不会因为框架重启就丢）
    everGone: bool,            // 这个编号有没有被 release 过，用来查有没有「复活」
    crashesLeft: int,
  }

  var s: State

  // 这个对象现在查不查得到。REGISTER_BEFORE_INIT 为真，就是「先登记后初始化」的错误做法。
  pure def isVisible(ph: str): bool =
    if (REGISTER_BEFORE_INIT) (ph == "Building" or ph == "Published") else (ph == "Published")

  // ───────────── 框架：固定的流程 ─────────────

  action init = s' = {
    phase: "Building", initOutcome: "pending", refcount: 0,
    actorState: ACTORS.mapBy(_ => "idle"), everGone: false, crashesLeft: CRASHES,
  }

  // 初始化这一步有了结果：失败就直接丢弃（Gone）；成功就留在 Building，等发布。
  action decideInit = {
    nondet outcome = (if (INIT_MAY_FAIL) Set("ok", "fail") else Set("ok")).oneOf()
    all {
      s.phase == "Building", s.initOutcome == "pending",
      s' = if (outcome == "fail")
             { ...s, phase: "Gone", initOutcome: "fail", everGone: true }
           else
             { ...s, initOutcome: "ok" },
    }
  }

  // 发布：一个不会失败的动作。PUBLISH_CHECKS_OUTCOME 为假，就是框架少做了「确认已经建好」这一步校验。
  action publish = all {
    s.phase == "Building",
    if (PUBLISH_CHECKS_OUTCOME) (s.initOutcome == "ok") else true,
    s' = { ...s, phase: "Published" },
  }

  action beginUnpublish = all {
    s.phase == "Published",
    s' = { ...s, phase: "Unpublishing" },
  }

  action doRelease = all {
    s.phase == "Unpublishing", s.refcount == 0,
    s' = { ...s, phase: "Gone", everGone: true },
  }

  // 原子版「尝试进入」：查到的同时就把计数加上，查不到什么都不会发生。
  action acquireAtomic = {
    nondet a = ACTORS.oneOf()
    all {
      ATOMIC_ACQUIRE, s.actorState.get(a) == "idle",
      s' = if (isVisible(s.phase))
             { ...s, refcount: s.refcount + 1, actorState: s.actorState.set(a, "holding") }
           else
             s,
    }
  }

  // 拆成两步的版本：第一步只是看一眼在不在，不碰计数。
  action peek = {
    nondet a = ACTORS.oneOf()
    all {
      not(ATOMIC_ACQUIRE), s.actorState.get(a) == "idle", isVisible(s.phase),
      s' = { ...s, actorState: s.actorState.set(a, "peeked") },
    }
  }

  // 第二步：真的把计数加上。注意这里不会再查一次 phase——这正是两步拆开时的漏洞所在。
  action commit = {
    nondet a = ACTORS.oneOf()
    all {
      not(ATOMIC_ACQUIRE), s.actorState.get(a) == "peeked",
      s' = { ...s, refcount: s.refcount + 1, actorState: s.actorState.set(a, "holding") },
    }
  }

  action releaseRef = {
    nondet a = ACTORS.oneOf()
    all {
      s.actorState.get(a) == "holding",
      s' = { ...s, refcount: (if (s.refcount > 0) s.refcount - 1 else 0), actorState: s.actorState.set(a, "idle") },
    }
  }

  // 进程没了。标记只在内存里的话，框架醒来当作什么都没发生过；握着引用的参与者并不属于这个进程，
  // 它们自己的状态不会因为框架重启而丢。
  action crash = all {
    s.crashesLeft > 0, s.phase != "Gone",
    s' = if (STORE == "memory")
           { ...s, phase: "Building", initOutcome: "pending", refcount: 0, crashesLeft: s.crashesLeft - 1 }
         else
           { ...s, crashesLeft: s.crashesLeft - 1 },
  }

  // 同一个编号重新走一遍「建好再发布」。只有 ALLOW_REPUBLISH 为真（错误做法）才会发生。
  action republish = all {
    ALLOW_REPUBLISH, s.phase == "Gone",
    s' = { ...s, phase: "Building", initOutcome: "pending", refcount: 0 },
  }

  action step = any {
    decideInit, publish, beginUnpublish, doRelease,
    acquireAtomic, peek, commit, releaseRef,
    crash, republish,
    all { true, s' = s },
  }

  // ───────────── 规则：必须一直成立的话 ─────────────

  /// 规则一：发布之后，初始化一定是成功的（对应 R1：发布是不会失败的最后一步）。
  val publishRequiresOk = (s.phase == "Published") implies (s.initOutcome == "ok")

  /// 规则二：谁握着引用，这个对象就一定是建好了的（对应 R1、R2：没建好的东西不能被用）。
  val noAcquireBeforeBuilt = ACTORS.forall(a => (s.actorState.get(a) == "holding") implies (s.initOutcome == "ok"))

  /// 规则三：谁握着引用，这个对象就一定还没被 release（对应 R3、R5、R7：引用归零才能拆）。
  val noUseAfterRelease = ACTORS.forall(a => (s.actorState.get(a) == "holding") implies (s.phase != "Gone"))

  /// 规则四：被 release 过的编号不会再活过来（对应 R6）。
  val neverRevived = s.everGone implies (s.phase == "Gone")

  val allRules = and { publishRequiresOk, noAcquireBeforeBuilt, noUseAfterRelease, neverRevived }
}

// ───────────── S15 几种落地方式，各查一遍 ─────────────

// 好的：不先登记、发布前真的检查、原子进入、落盘、不允许复活。这是推荐的落地方式。
module S15_ok {
  import TwoPhaseLifecycle(INIT_MAY_FAIL = true, ACTORS = Set("buyerA", "buyerB"),
    STORE = "durable", CRASHES = 1, ATOMIC_ACQUIRE = true,
    REGISTER_BEFORE_INIT = false, PUBLISH_CHECKS_OUTCOME = true, ALLOW_REPUBLISH = false).*
}
// 坏的：先登记后初始化——建造阶段就能被人拿到引用。
module S15_register_before_init {
  import TwoPhaseLifecycle(INIT_MAY_FAIL = true, ACTORS = Set("buyerA", "buyerB"),
    STORE = "durable", CRASHES = 0, ATOMIC_ACQUIRE = true,
    REGISTER_BEFORE_INIT = true, PUBLISH_CHECKS_OUTCOME = true, ALLOW_REPUBLISH = false).*
}
// 坏的：框架发布前不检查初始化结果。
module S15_publish_skips_check {
  import TwoPhaseLifecycle(INIT_MAY_FAIL = true, ACTORS = Set("buyerA", "buyerB"),
    STORE = "durable", CRASHES = 0, ATOMIC_ACQUIRE = true,
    REGISTER_BEFORE_INIT = false, PUBLISH_CHECKS_OUTCOME = false, ALLOW_REPUBLISH = false).*
}
// 坏的：查到和加计数拆成两步，中间对象被摘牌并拆掉。
module S15_nonatomic_race {
  import TwoPhaseLifecycle(INIT_MAY_FAIL = true, ACTORS = Set("buyerA", "buyerB"),
    STORE = "durable", CRASHES = 0, ATOMIC_ACQUIRE = false,
    REGISTER_BEFORE_INIT = false, PUBLISH_CHECKS_OUTCOME = true, ALLOW_REPUBLISH = false).*
}
// 坏的：状态只在内存，进程没了，框架忘了谁还握着引用。
module S15_memory_crash {
  import TwoPhaseLifecycle(INIT_MAY_FAIL = true, ACTORS = Set("buyerA", "buyerB"),
    STORE = "memory", CRASHES = 1, ATOMIC_ACQUIRE = true,
    REGISTER_BEFORE_INIT = false, PUBLISH_CHECKS_OUTCOME = true, ALLOW_REPUBLISH = false).*
}
// 坏的：允许同一个编号拆完之后又重新走一遍。
module S15_allow_republish {
  import TwoPhaseLifecycle(INIT_MAY_FAIL = true, ACTORS = Set("buyerA", "buyerB"),
    STORE = "durable", CRASHES = 0, ATOMIC_ACQUIRE = true,
    REGISTER_BEFORE_INIT = false, PUBLISH_CHECKS_OUTCOME = true, ALLOW_REPUBLISH = true).*
}

// ═════════════════════════════════════════════════════════════════════════════
// 变体 S16：关闸排空
//
// 要改一个正在被使用的东西：先关闸不让新的进来，等已经进来的全部做完，再改，改完开闸。
// 和 S15 的区别：改完之后对象还在，闸还能再开；同一个对象可以反复关闸、开闸。
// ═════════════════════════════════════════════════════════════════════════════

module GateAndDrain {

  // ───────────── 业务填的（扩展点） ─────────────

  // 改动这一步会不会失败（扩展点可能的表现）。
  const MODIFY_MAY_FAIL: bool

  // ───────────── 落地时要定的事 ─────────────

  // 「正在暂停」这个标记放在哪：
  //   "durable"  落盘（或者等价的、所有实例都能看到的共享存储），所有实例立刻看到同一个结果
  //   "memory"   只在当前这个实例的内存里
  const GATE_STORE: str

  // 是不是部署了不止一个实例。只有 GATE_STORE 为 memory 时这件事才有影响：
  // 别的实例压根不知道这边正在关闸，继续放行。
  const MULTI_INSTANCE: bool

  // 排空最多等多久（几个时间片）。
  const DRAIN_BUDGET: int

  // 等到期了、在途的还没走完，怎么办：
  //   "abortReopen"   放弃这次改动，直接重新开闸（安全，但这次没改成）
  //   "forceProceed"  不等了，强行进入改动（可能和在途请求撞在一起）
  //   "keepWaiting"   什么都不做，继续等——这是没有明确结论的错误做法
  const ON_TIMEOUT: str

  // 改动失败之后，还开不开闸：
  //   true   失败也要开闸（正确答案）
  //   false  失败就不开了、一直挡着（忘了把「开闸」放进 finally）
  const REOPEN_ON_FAILURE: bool

  // 进程中途没了，最多考虑几次。
  const CRASHES: int

  // 最多同时放几个请求进来，纯粹是为了让状态空间有限。
  const CAP: int

  // ───────────── 框架有没有做该做的事（用来看少做一步会怎样） ─────────────

  // 「进入」这个动作是不是真的看了闸关没关。关掉它，就是「先挡新来的」这一步根本没做：
  // 不管关闸和排空谁先谁后，新请求总能溜进来。
  const ENTER_CHECKS_PHASE: bool

  // ───────────── 对扩展点的假设 ─────────────
  // 「进入」之后一定会有对应的「退出」，不会无限期占着不走：这条假设和 X05 的作用域资源一样，
  // 这里不重复建模，只假设它成立。改动函数本身不接触在途请求，框架保证调用它的时候在途计数已经是零。

  // ───────────── 状态 ─────────────

  // phase 三个取值：
  //   "Open"       闸开着，新请求正常进来
  //   "Draining"   已关闸，在等在途请求走完
  //   "Modifying"  在途请求已走完，正在做改动
  type State = {
    phase: str,
    closeRequested: bool,       // 这个实例自己知道的「闸关了没」
    operatorWantsClosed: bool,  // 操作者真正的意图：这次暂停有没有正式结束（独立于某个实例自己的内存）
    inFlight: int,              // 在途请求数
    ticksUsed: int,             // 排空已经等了几个时间片
    modifyOutcome: str,         // "none" | "success" | "fail"
    admittedAfterClose: bool,   // 曾经在「本该关闸」的时候还是放了一个新请求进来
    crashesLeft: int,
  }

  var s: State

  // ───────────── 框架：固定的流程 ─────────────

  action init = s' = {
    phase: "Open", closeRequested: false, operatorWantsClosed: false,
    inFlight: 0, ticksUsed: 0, modifyOutcome: "none", admittedAfterClose: false,
    crashesLeft: CRASHES,
  }

  // 操作者发起一次「关闸排空改动」。
  action beginClose = all {
    s.phase == "Open",
    s' = { ...s, phase: "Draining", closeRequested: true, operatorWantsClosed: true,
           ticksUsed: 0, modifyOutcome: "none" },
  }

  // 正常的新请求：真的看了闸（好的落地）。
  action enterGated = all {
    ENTER_CHECKS_PHASE, s.phase == "Open", s.inFlight < CAP,
    s' = { ...s, inFlight: s.inFlight + 1 },
  }

  // 新请求没被真的挡住：框架没做「看一眼闸」这一步该做的检查，不管闸看起来关没关，照样进。
  action enterUngated = all {
    not(ENTER_CHECKS_PHASE), s.inFlight < CAP,
    s' = { ...s, inFlight: s.inFlight + 1, admittedAfterClose: s.admittedAfterClose or s.closeRequested },
  }

  // 另一个不知道这边正在关闸的实例，放了一个新请求进来：只有「暂停标记放内存、而且是多实例」才会发生。
  action staleInstanceAdmit = all {
    MULTI_INSTANCE, GATE_STORE == "memory", s.phase != "Open", s.inFlight < CAP,
    s' = { ...s, inFlight: s.inFlight + 1, admittedAfterClose: true },
  }

  // 一个在途请求做完了，离开。
  action exit = all {
    s.inFlight > 0,
    s' = { ...s, inFlight: s.inFlight - 1 },
  }

  // 时间流逝。到期的那一刻，同一步就按 ON_TIMEOUT 定下的规矩处理，不留「到期了但没人管」的中间状态。
  action tick = all {
    s.phase == "Draining", s.ticksUsed < DRAIN_BUDGET,
    s' = if (s.ticksUsed + 1 < DRAIN_BUDGET)
           { ...s, ticksUsed: s.ticksUsed + 1 }
         else if (ON_TIMEOUT == "forceProceed")
           { ...s, ticksUsed: s.ticksUsed + 1, phase: "Modifying" }
         else if (ON_TIMEOUT == "abortReopen")
           { ...s, ticksUsed: s.ticksUsed + 1, phase: "Open", closeRequested: false, operatorWantsClosed: false }
         else
           // "keepWaiting"：到期了，但没有定下来怎么办，只好继续耗在 Draining 里
           { ...s, ticksUsed: s.ticksUsed + 1 },
  }

  // 在途请求正常走完了（没等到超时）。
  action drainComplete = all {
    s.phase == "Draining", s.inFlight == 0,
    s' = { ...s, phase: "Modifying" },
  }

  // 做改动，按结果决定开不开闸。
  action doModify = {
    nondet outcome = (if (MODIFY_MAY_FAIL) Set("success", "fail") else Set("success")).oneOf()
    all {
      s.phase == "Modifying", s.modifyOutcome == "none",
      s' = if (outcome == "success")
             { ...s, phase: "Open", closeRequested: false, operatorWantsClosed: false, modifyOutcome: "success" }
           else if (REOPEN_ON_FAILURE)
             { ...s, phase: "Open", closeRequested: false, operatorWantsClosed: false, modifyOutcome: "fail" }
           else
             // 忘了把「开闸」放进 finally：改失败了，闸就一直关着
             { ...s, modifyOutcome: "fail" },
    }
  }

  // 进程没了。暂停标记只在内存里的话，框架醒来当作什么都没发生过，闸就这么悄悄开了。
  action crash = all {
    s.crashesLeft > 0,
    s' = if (GATE_STORE == "memory")
           { ...s, phase: "Open", closeRequested: false, ticksUsed: 0, crashesLeft: s.crashesLeft - 1 }
         else
           { ...s, crashesLeft: s.crashesLeft - 1 },
  }

  action step = any {
    beginClose, enterGated, enterUngated, staleInstanceAdmit, exit, tick, drainComplete, doModify, crash,
    all { true, s' = s },
  }

  // ───────────── 规则：必须一直成立的话 ─────────────

  /// 规则一：闸「本该关着」的时候，不会有新请求被放进来（对应 R1、R5；多实例、内存标记也算数）。
  val noEntryAfterClose = not(s.admittedAfterClose)

  /// 规则二：真正动手改之前，在途请求已经归零（对应 R5）。
  val modifyOnlyWhenDrained = (s.phase == "Modifying") implies (s.inFlight == 0)

  /// 规则三：改动一旦有了结果（不管成功失败），闸必须开（对应 R7：必须保证执行）。
  val mustReopenAfterModify = (s.modifyOutcome != "none") implies (s.phase == "Open")

  /// 规则四：排空等到了期限，必须有个结论，不能一直耗在「正在排空」里（对应 R6：到期要有升级手段）。
  val drainHasDeadlineResolution = (s.ticksUsed >= DRAIN_BUDGET) implies (s.phase != "Draining")

  /// 规则五：进程没了再起来，「正在暂停」这件事不会被悄悄忘掉（落地选择「标记放哪」的后果）。
  val noSilentReopenAfterCrash = s.operatorWantsClosed implies (s.phase != "Open")

  val allRules = and {
    noEntryAfterClose, modifyOnlyWhenDrained, mustReopenAfterModify,
    drainHasDeadlineResolution, noSilentReopenAfterCrash,
  }
}

// ───────────── S16 几种落地方式，各查一遍 ─────────────

// 好的：真的看闸、排空有期限、到期放弃重开、改失败也开闸、标记落盘。这是推荐的落地方式。
module S16_ok {
  import GateAndDrain(MODIFY_MAY_FAIL = true, GATE_STORE = "durable", MULTI_INSTANCE = true,
    DRAIN_BUDGET = 2, ON_TIMEOUT = "abortReopen", REOPEN_ON_FAILURE = true,
    CRASHES = 1, CAP = 2, ENTER_CHECKS_PHASE = true).*
}
// 坏的：框架没真的做「看闸」这一步，新请求不管闸关没关都能进来。
module S16_entry_not_gated {
  import GateAndDrain(MODIFY_MAY_FAIL = true, GATE_STORE = "durable", MULTI_INSTANCE = false,
    DRAIN_BUDGET = 2, ON_TIMEOUT = "abortReopen", REOPEN_ON_FAILURE = true,
    CRASHES = 0, CAP = 2, ENTER_CHECKS_PHASE = false).*
}
// 坏的：暂停标记只在这个实例的内存里，别的实例还在放行。
module S16_multi_instance_memory {
  import GateAndDrain(MODIFY_MAY_FAIL = true, GATE_STORE = "memory", MULTI_INSTANCE = true,
    DRAIN_BUDGET = 2, ON_TIMEOUT = "abortReopen", REOPEN_ON_FAILURE = true,
    CRASHES = 0, CAP = 2, ENTER_CHECKS_PHASE = true).*
}
// 坏的：排空到期不等了，强行带着在途请求进入改动。
module S16_force_proceed {
  import GateAndDrain(MODIFY_MAY_FAIL = false, GATE_STORE = "durable", MULTI_INSTANCE = false,
    DRAIN_BUDGET = 1, ON_TIMEOUT = "forceProceed", REOPEN_ON_FAILURE = true,
    CRASHES = 0, CAP = 2, ENTER_CHECKS_PHASE = true).*
}
// 坏的：排空到期也不管，一直耗在「正在排空」里，没有明确结论。
module S16_keep_waiting {
  import GateAndDrain(MODIFY_MAY_FAIL = false, GATE_STORE = "durable", MULTI_INSTANCE = false,
    DRAIN_BUDGET = 1, ON_TIMEOUT = "keepWaiting", REOPEN_ON_FAILURE = true,
    CRASHES = 0, CAP = 2, ENTER_CHECKS_PHASE = true).*
}
// 坏的：改动失败之后忘了开闸，闸一直关着。
module S16_no_reopen_on_failure {
  import GateAndDrain(MODIFY_MAY_FAIL = true, GATE_STORE = "durable", MULTI_INSTANCE = false,
    DRAIN_BUDGET = 2, ON_TIMEOUT = "abortReopen", REOPEN_ON_FAILURE = false,
    CRASHES = 0, CAP = 2, ENTER_CHECKS_PHASE = true).*
}
// 坏的：暂停标记只在内存里，进程没了，回来之后框架忘了自己正在暂停，悄悄开闸了。
module S16_crash_forgets_pause {
  import GateAndDrain(MODIFY_MAY_FAIL = true, GATE_STORE = "memory", MULTI_INSTANCE = false,
    DRAIN_BUDGET = 2, ON_TIMEOUT = "abortReopen", REOPEN_ON_FAILURE = true,
    CRASHES = 1, CAP = 2, ENTER_CHECKS_PHASE = true).*
}

// ═════════════════════════════════════════════════════════════════════════════
// 变体 S55：协作式停止（一）记号、终态、续做、重起
//
// 一件长事分两个单元。每一轮有一个执行方；停止方只递记号；执行方在单元之间看记号。
// 续做是新的一轮（最多两轮）。一个单元里有一次对外调用（比如打款），调用和记进度是两步。
// ═════════════════════════════════════════════════════════════════════════════

module CooperativeStop {

  // ───────────── 业务填的（扩展点） ─────────────

  // 停和做完同时到认谁："stopped" | "completed"
  const TIE: str
  // 清理段会不会删掉「半成品」（认「已停」时它会跑）
  const CLEANUP_DELETES: bool
  // 记「做完」以后会不会自动接着开下一道
  const FOLLOW_UP: bool
  // 对外调用按单据号去重
  const IDEMPOTENT: bool
  // 单元可能报错；对外调用可能超时没回音
  const UNIT_MAY_FAIL: bool
  const CALL_MAY_TIMEOUT: bool

  // ───────────── 落地时要定的事 ─────────────

  // 记号放哪："durable" 落库 | "memory" 只在收到请求的那个实例的内存里
  const FLAG_STORE: str
  // 记号在内存时，干活的是不是就在那个实例里
  const SAME_INSTANCE: bool
  // 记号带不带轮次号
  const FLAG_PER_ROUND: bool
  // 记号是单独一个字段（状态改成别的以后还在），还是只靠状态取值「请停」表示
  const FLAG_KEPT: bool
  // 执行方判死、或被强杀时正卡在一个单元中间，记什么："unknown" 结果不明 | "interrupted" 中断待续
  const DEAD_MARK: str
  // 「结果不明」续做前要不要先查清
  const RECONCILE: bool
  // 自动拉起（巡检、重试）："off" | "none" 不看记号 | "stateList" 只拦卡上点名的几种状态
  //   | "roundFlag" 本轮请过停的一律不拉
  const PATROL: str
  // 停止方等不到时："none" | "kill" 确认杀掉再记 | "markOnly" 没确认死就记 | "markStopped" 杀了记已停
  //   | "retract" 撤回记号
  const ON_STUCK: str
  // 读记号连续失败后自己停下，记什么："off" | "stopped" | "interrupted"
  const READFAIL_MARK: str
  // 判死有没有可能判错（进程还活着，只是失联或卡顿）
  const FALSE_SUSPECT: bool
  // 旧轮次写进度要不要核对轮次号
  const FENCE: bool
  const CRASHES: int

  // ───────────── 框架有没有做该做的事 ─────────────

  const STOPPER_WRITES_STOPPED: bool   // 停止接口直接写「已停」
  const CHECK_AT_START: bool           // 开工前看记号
  const CHECK_ENDED: bool              // 停止接口只对「运行中」生效
  const CONDITIONAL_FINISH: bool       // 写终态是「状态仍是某值才更新」的一步
  const PROGRESS_FIRST: bool           // 单元还没做就先推进度

  // ───────────── 状态 ─────────────

  // status: "Running" "StopRequested" "Stopped" "Completed" "Failed" "Unknown" "Interrupted"
  // pc: "none" "starting" "ready" "calling" "returned" "finishing" "exited" "dead"
  type Exec = { pc: str, unit: int, saw: bool, snap: str, mid: bool }
  type State = {
    status: str,
    round: int,
    flag: int,          // 落库的记号属于哪一轮，0 = 没有
    memFlag: int,       // 只在内存的记号
    accepted: int,      // 实际受理过停止请求的最近轮次（旁观者视角）
    progress: int,
    effects: int -> int,
    ex: int -> Exec,
    unresolved: bool,   // 有一次对外调用结果还没查清
    crashesLeft: int,
    unitAfterStop: bool, autoRestarted: bool, overwrote: bool, oldFlagHit: bool,
    tieWrong: bool, productDeleted: bool, followedUp: bool,
  }
  var s: State

  pure val UNITS = 2
  pure val blank = { pc: "none", unit: 0, saw: false, snap: "", mid: false }

  pure def working(pc: str): bool = pc == "calling" or pc == "returned"
  pure def alive(pc: str): bool = pc == "starting" or pc == "ready" or working(pc) or pc == "finishing"
  pure def ended(st: str): bool = st != "Running" and st != "StopRequested"

  def seen(r: int): bool =
    if (FLAG_STORE == "durable") (if (FLAG_PER_ROUND) s.flag == r else s.flag > 0)
    else (SAME_INSTANCE and s.memFlag == r)

  action init = s' = {
    status: "Running", round: 1, flag: 0, memFlag: 0, accepted: 0, progress: 0,
    effects: Map(0 -> 0, 1 -> 0),
    ex: Map(1 -> { ...blank, pc: "starting" }, 2 -> blank),
    unresolved: false, crashesLeft: CRASHES,
    unitAfterStop: false, autoRestarted: false, overwrote: false, oldFlagHit: false,
    tieWrong: false, productDeleted: false, followedUp: false,
  }

  // ───────────── 停止方 ─────────────

  action requestStop = all {
    s.accepted != s.round,
    if (CHECK_ENDED) s.status == "Running" else s.status != "StopRequested",
    s' = if (FLAG_STORE == "memory")
           { ...s, memFlag: s.round, accepted: s.round }
         else
           { ...s, flag: s.round, accepted: s.round,
             status: if (STOPPER_WRITES_STOPPED) "Stopped" else "StopRequested",
             overwrote: s.overwrote or ended(s.status) },
  }

  pure def deadStatus(mid: bool, mark: str): str =
    if (mid and mark == "unknown") "Unknown" else "Interrupted"

  // 停止等待到点。时间在 StopTiming 里算，这里认为随时可能到点。
  action escalate = {
    val r = s.round
    val e = s.ex.get(r)
    val mid = working(e.pc)
    all {
      ON_STUCK != "none", s.status == "StopRequested", alive(e.pc),
      s' = if (ON_STUCK == "retract")
             { ...s, status: "Running", flag: 0, memFlag: 0 }
           else if (ON_STUCK == "markOnly")
             { ...s, status: deadStatus(mid, DEAD_MARK), unresolved: s.unresolved or mid }
           else
             { ...s, ex: s.ex.set(r, { ...e, pc: "dead", mid: mid }),
               status: if (ON_STUCK == "markStopped") "Stopped" else deadStatus(mid, DEAD_MARK),
               unresolved: s.unresolved or mid },
    }
  }

  // ───────────── 执行方 ─────────────

  // 开工：读进度位置；开工前看一眼记号。
  action start = {
    nondet r = Set(1, 2).oneOf()
    val e = s.ex.get(r)
    all {
      e.pc == "starting",
      s' = if (CHECK_AT_START and seen(r))
             { ...s, ex: s.ex.set(r, { ...e, pc: "finishing", saw: true, unit: s.progress }),
               oldFlagHit: s.oldFlagHit or s.accepted != r }
           else if (CHECK_AT_START or s.progress == UNITS)
             { ...s, ex: s.ex.set(r, { ...e, pc: "ready", unit: s.progress }) }
           else
             { ...s, ex: s.ex.set(r, { ...e, pc: "calling", unit: s.progress }),
               unitAfterStop: s.unitAfterStop or s.accepted == r },
    }
  }

  // 单元边界：看记号；没有记号且还有活就开下一个单元。
  action boundary = {
    nondet r = Set(1, 2).oneOf()
    val e = s.ex.get(r)
    all {
      e.pc == "ready",
      s' = if (seen(r))
             { ...s, ex: s.ex.set(r, { ...e, pc: "finishing", saw: true }),
               oldFlagHit: s.oldFlagHit or s.accepted != r }
           else if (e.unit >= UNITS)
             { ...s, ex: s.ex.set(r, { ...e, pc: "finishing" }) }
           else
             { ...s, ex: s.ex.set(r, { ...e, pc: "calling" }),
               progress: if (PROGRESS_FIRST) e.unit + 1 else s.progress,
               unitAfterStop: s.unitAfterStop or s.accepted == r },
    }
  }

  pure def bump(n: int, dedup: bool): int = if (dedup) 1 else if (n < 2) n + 1 else n

  action callReturns = {
    nondet r = Set(1, 2).oneOf()
    val e = s.ex.get(r)
    all {
      e.pc == "calling", e.unit < UNITS,
      s' = { ...s, ex: s.ex.set(r, { ...e, pc: "returned" }),
             effects: s.effects.set(e.unit, bump(s.effects.get(e.unit), IDEMPOTENT)) },
    }
  }

  // 超时没回音：对方可能做了，也可能没做。
  action callTimesOut = {
    nondet r = Set(1, 2).oneOf()
    nondet done = Set(true, false).oneOf()
    val e = s.ex.get(r)
    all {
      CALL_MAY_TIMEOUT, e.pc == "calling", e.unit < UNITS, r == s.round, not(ended(s.status)),
      s' = { ...s, ex: s.ex.set(r, { ...e, pc: "exited" }),
             effects: if (done) s.effects.set(e.unit, bump(s.effects.get(e.unit), IDEMPOTENT)) else s.effects,
             status: "Unknown", unresolved: true },
    }
  }

  action unitFails = {
    nondet r = Set(1, 2).oneOf()
    val e = s.ex.get(r)
    all {
      UNIT_MAY_FAIL, e.pc == "calling", r == s.round, not(ended(s.status)),
      s' = { ...s, ex: s.ex.set(r, { ...e, pc: "exited" }), status: "Failed" },
    }
  }

  action commit = {
    nondet r = Set(1, 2).oneOf()
    val e = s.ex.get(r)
    all {
      e.pc == "returned",
      s' = if (FENCE and r != s.round)
             { ...s, ex: s.ex.set(r, { ...e, pc: "exited" }) }
           else
             { ...s, ex: s.ex.set(r, { ...e, pc: "ready", unit: e.unit + 1 }),
               progress: if (e.unit + 1 > s.progress) e.unit + 1 else s.progress },
    }
  }

  // 写终态。非条件更新时分两步：先读状态（snap），再按读到的值写。
  action readForFinish = {
    nondet r = Set(1, 2).oneOf()
    val e = s.ex.get(r)
    all {
      not(CONDITIONAL_FINISH), e.pc == "finishing", e.snap == "",
      s' = { ...s, ex: s.ex.set(r, { ...e, snap: s.status }) },
    }
  }

  action finish = {
    nondet r = Set(1, 2).oneOf()
    val e = s.ex.get(r)
    val seenStatus = if (CONDITIONAL_FINISH) s.status else e.snap
    val allDone = e.unit >= UNITS
    val target =
      if (not(allDone)) "Stopped"
      else if (seenStatus == "StopRequested" or e.saw) (if (TIE == "stopped") "Stopped" else "Completed")
      else "Completed"
    val may = r == s.round and (not(CONDITIONAL_FINISH) or not(ended(s.status)))
    all {
      e.pc == "finishing", CONDITIONAL_FINISH or e.snap != "",
      s' = if (not(may))
             { ...s, ex: s.ex.set(r, { ...e, pc: "exited" }) }
           else
             { ...s, ex: s.ex.set(r, { ...e, pc: "exited" }), status: target,
               tieWrong: s.tieWrong or (allDone and s.status == "StopRequested"
                                        and target != (if (TIE == "stopped") "Stopped" else "Completed")),
               productDeleted: s.productDeleted or (CLEANUP_DELETES and allDone and target == "Stopped"),
               followedUp: s.followedUp or (FOLLOW_UP and target == "Completed" and s.accepted == r) },
    }
  }

  // 读记号连续失败超过上限，执行方自己收场。
  action stopOnReadFailure = {
    nondet r = Set(1, 2).oneOf()
    val e = s.ex.get(r)
    all {
      READFAIL_MARK != "off", e.pc == "ready", r == s.round, s.status == "Running", s.accepted != r,
      s' = { ...s, ex: s.ex.set(r, { ...e, pc: "exited" }),
             status: if (READFAIL_MARK == "stopped") "Stopped" else "Interrupted" },
    }
  }

  // ───────────── 进程没了、判死、查清、续做、自动拉起 ─────────────

  action crash = {
    nondet r = Set(1, 2).oneOf()
    val e = s.ex.get(r)
    all {
      s.crashesLeft > 0, alive(e.pc),
      s' = { ...s, ex: s.ex.set(r, { ...e, pc: "dead", mid: working(e.pc) }),
             memFlag: 0, crashesLeft: s.crashesLeft - 1 },
    }
  }

  action declareDead = {
    val e = s.ex.get(s.round)
    val mid = if (e.pc == "dead") e.mid else working(e.pc)
    all {
      e.pc == "dead" or (FALSE_SUSPECT and alive(e.pc)),
      not(ended(s.status)),
      s' = { ...s, status: deadStatus(mid, DEAD_MARK), unresolved: s.unresolved or mid,
             flag: if (FLAG_KEPT) s.flag else 0 },
    }
  }

  // 查清：问对方那一单到底做没做，按事实推进度，记成「中断待续」。
  action reconcile = all {
    RECONCILE, s.status == "Unknown", not(alive(s.ex.get(s.round).pc)),
    s' = { ...s, status: "Interrupted", unresolved: false,
           progress: if (s.progress < UNITS and s.effects.get(s.progress) > 0) s.progress + 1 else s.progress },
  }

  def newRound(auto: bool): State =
    { ...s, round: 2, status: "Running",
      ex: s.ex.set(2, { ...blank, pc: "starting" }),
      autoRestarted: s.autoRestarted or (auto and s.accepted == 1) }

  // 人显式发起续做。
  action resume = all {
    s.round == 1,
    s.status == "Stopped" or s.status == "Interrupted" or (not(RECONCILE) and s.status == "Unknown"),
    s' = newRound(false),
  }

  action patrolRestart = all {
    s.round == 1,
    PATROL != "off",
    s.status == "Interrupted" or s.status == "Failed",
    PATROL == "none"
      or (PATROL == "stateList" and not(s.status == "Interrupted" and s.flag == s.round))
      or (PATROL == "roundFlag" and s.flag != s.round),
    s' = newRound(true),
  }

  action step = any {
    requestStop, escalate, start, boundary, callReturns, callTimesOut, unitFails, commit,
    readForFinish, finish, stopOnReadFailure, crash, declareDead, reconcile, resume, patrolRestart,
    all { true, s' = s },
  }

  // ───────────── 规则 ─────────────

  /// 记「已停」时本轮执行方已经退出、手上没有活（R1、R8）。
  val stoppedMeansExited = (s.status == "Stopped") implies not(alive(s.ex.get(s.round).pc))
  /// 不会有两轮执行方同时在做单元（R1、R8、续做）。
  val noTwoWorking = not(working(s.ex.get(1).pc) and working(s.ex.get(2).pc))
  /// 对外的动作每个单元最多一次（R10）。
  val noUnitDoneTwice = s.effects.keys().forall(u => s.effects.get(u) <= 1)
  /// 进度之前的单元确实做过（R10）。
  val progressNotAhead = s.effects.keys().forall(u => (u < s.progress) implies s.effects.get(u) > 0)
  /// 受理了停止请求以后，本轮不再开新单元（R3、R5；送达耗时按 0 算）。
  val noUnitAfterAcceptedStop = not(s.unitAfterStop)
  /// 受理过停止请求的轮次，记录不会回到「运行中」也不会看着像没叫过（R1、R4、记号落库）。
  val requestStaysOnRecord = (s.accepted == s.round) implies (s.status != "Running")
  /// 「已停」一定是有人叫停过（R9、R15）。
  val stoppedImpliesRequested = (s.status == "Stopped") implies (s.accepted == s.round)
  /// 有一单还没查清时不记「已停」（R9）。
  val unresolvedNotStopped = (s.status == "Stopped") implies not(s.unresolved)
  /// 旧轮次的记号不作用于新轮次（R4、续跑）。
  val stopIsPerRound = not(s.oldFlagHit)
  /// 叫停过的任务不会被自动拉起（R12）。
  val noAutoRestartAfterStop = not(s.autoRestarted)
  /// 已经结束的记录不会被停止请求改写（R14）。
  val endedNotOverwritten = not(s.overwrote)
  /// 停和做完同时到，终态和定义一致（R13）。
  val tieFollowsDefinition = not(s.tieWrong)
  /// 做完了的产物不会被清理段当半成品删掉（R13 的后果）。
  val finishedProductKept = not(s.productDeleted)
  /// 叫停过的任务不会因为记了「做完」而自动开下一道（R13 的后果）。
  val noFollowUpAfterStop = not(s.followedUp)

  val allRules = and {
    stoppedMeansExited, noTwoWorking, noUnitDoneTwice, progressNotAhead, noUnitAfterAcceptedStop,
    requestStaysOnRecord, stoppedImpliesRequested, unresolvedNotStopped, stopIsPerRound,
    noAutoRestartAfterStop, endedNotOverwritten, tieFollowsDefinition, finishedProductKept,
    noFollowUpAfterStop,
  }
}

// 好的：认「已停」、清理段不删东西、做完不自动开下一道。
module S55_ok {
  import CooperativeStop(TIE = "stopped", CLEANUP_DELETES = false, FOLLOW_UP = false, IDEMPOTENT = false,
    UNIT_MAY_FAIL = true, CALL_MAY_TIMEOUT = true, FLAG_STORE = "durable", SAME_INSTANCE = false,
    FLAG_PER_ROUND = true, FLAG_KEPT = true, DEAD_MARK = "unknown", RECONCILE = true, PATROL = "roundFlag",
    ON_STUCK = "kill", READFAIL_MARK = "interrupted", FALSE_SUSPECT = false, FENCE = true, CRASHES = 1,
    STOPPER_WRITES_STOPPED = false, CHECK_AT_START = true, CHECK_ENDED = true,
    CONDITIONAL_FINISH = true, PROGRESS_FIRST = false).*
}
// 好的：认「做完」、清理段删半成品。
module S55_ok_completed_wins {
  import CooperativeStop(TIE = "completed", CLEANUP_DELETES = true, FOLLOW_UP = false, IDEMPOTENT = false,
    UNIT_MAY_FAIL = true, CALL_MAY_TIMEOUT = true, FLAG_STORE = "durable", SAME_INSTANCE = false,
    FLAG_PER_ROUND = true, FLAG_KEPT = true, DEAD_MARK = "unknown", RECONCILE = true, PATROL = "roundFlag",
    ON_STUCK = "kill", READFAIL_MARK = "interrupted", FALSE_SUSPECT = false, FENCE = true, CRASHES = 1,
    STOPPER_WRITES_STOPPED = false, CHECK_AT_START = true, CHECK_ENDED = true,
    CONDITIONAL_FINISH = true, PROGRESS_FIRST = false).*
}
// 坏的：停止接口直接写「已停」。
module S55_stopper_writes_stopped {
  import CooperativeStop(TIE = "stopped", CLEANUP_DELETES = false, FOLLOW_UP = false, IDEMPOTENT = false,
    UNIT_MAY_FAIL = false, CALL_MAY_TIMEOUT = false, FLAG_STORE = "durable", SAME_INSTANCE = false,
    FLAG_PER_ROUND = true, FLAG_KEPT = true, DEAD_MARK = "unknown", RECONCILE = true, PATROL = "off",
    ON_STUCK = "none", READFAIL_MARK = "off", FALSE_SUSPECT = false, FENCE = true, CRASHES = 0,
    STOPPER_WRITES_STOPPED = true, CHECK_AT_START = true, CHECK_ENDED = true,
    CONDITIONAL_FINISH = true, PROGRESS_FIRST = false).*
}
// 坏的：记号只在收到请求的实例内存里，干活的在另一台。
module S55_memory_flag_remote {
  import CooperativeStop(TIE = "stopped", CLEANUP_DELETES = false, FOLLOW_UP = false, IDEMPOTENT = false,
    UNIT_MAY_FAIL = false, CALL_MAY_TIMEOUT = false, FLAG_STORE = "memory", SAME_INSTANCE = false,
    FLAG_PER_ROUND = true, FLAG_KEPT = true, DEAD_MARK = "unknown", RECONCILE = true, PATROL = "off",
    ON_STUCK = "none", READFAIL_MARK = "off", FALSE_SUSPECT = false, FENCE = true, CRASHES = 0,
    STOPPER_WRITES_STOPPED = false, CHECK_AT_START = true, CHECK_ENDED = true,
    CONDITIONAL_FINISH = true, PROGRESS_FIRST = false).*
}
// 坏的：记号只在内存，同一个进程里，看到之前进程重启，巡检接着拉起来。
module S55_memory_flag_restart {
  import CooperativeStop(TIE = "stopped", CLEANUP_DELETES = false, FOLLOW_UP = false, IDEMPOTENT = false,
    UNIT_MAY_FAIL = false, CALL_MAY_TIMEOUT = false, FLAG_STORE = "memory", SAME_INSTANCE = true,
    FLAG_PER_ROUND = true, FLAG_KEPT = true, DEAD_MARK = "unknown", RECONCILE = true, PATROL = "roundFlag",
    ON_STUCK = "none", READFAIL_MARK = "off", FALSE_SUSPECT = false, FENCE = true, CRASHES = 1,
    STOPPER_WRITES_STOPPED = false, CHECK_AT_START = true, CHECK_ENDED = true,
    CONDITIONAL_FINISH = true, PROGRESS_FIRST = false).*
}
// 坏的：开工前不看记号。
module S55_no_check_at_start {
  import CooperativeStop(TIE = "stopped", CLEANUP_DELETES = false, FOLLOW_UP = false, IDEMPOTENT = false,
    UNIT_MAY_FAIL = false, CALL_MAY_TIMEOUT = false, FLAG_STORE = "durable", SAME_INSTANCE = false,
    FLAG_PER_ROUND = true, FLAG_KEPT = true, DEAD_MARK = "unknown", RECONCILE = true, PATROL = "off",
    ON_STUCK = "none", READFAIL_MARK = "off", FALSE_SUSPECT = false, FENCE = true, CRASHES = 0,
    STOPPER_WRITES_STOPPED = false, CHECK_AT_START = false, CHECK_ENDED = true,
    CONDITIONAL_FINISH = true, PROGRESS_FIRST = false).*
}
// 坏的：停止请求不看任务是不是已经结束。
module S55_request_on_ended {
  import CooperativeStop(TIE = "stopped", CLEANUP_DELETES = false, FOLLOW_UP = false, IDEMPOTENT = false,
    UNIT_MAY_FAIL = false, CALL_MAY_TIMEOUT = false, FLAG_STORE = "durable", SAME_INSTANCE = false,
    FLAG_PER_ROUND = true, FLAG_KEPT = true, DEAD_MARK = "unknown", RECONCILE = true, PATROL = "off",
    ON_STUCK = "none", READFAIL_MARK = "off", FALSE_SUSPECT = false, FENCE = true, CRASHES = 0,
    STOPPER_WRITES_STOPPED = false, CHECK_AT_START = true, CHECK_ENDED = false,
    CONDITIONAL_FINISH = true, PROGRESS_FIRST = false).*
}
// 坏的：记号不带轮次号。
module S55_flag_across_rounds {
  import CooperativeStop(TIE = "stopped", CLEANUP_DELETES = false, FOLLOW_UP = false, IDEMPOTENT = false,
    UNIT_MAY_FAIL = false, CALL_MAY_TIMEOUT = false, FLAG_STORE = "durable", SAME_INSTANCE = false,
    FLAG_PER_ROUND = false, FLAG_KEPT = true, DEAD_MARK = "unknown", RECONCILE = true, PATROL = "off",
    ON_STUCK = "none", READFAIL_MARK = "off", FALSE_SUSPECT = false, FENCE = true, CRASHES = 0,
    STOPPER_WRITES_STOPPED = false, CHECK_AT_START = true, CHECK_ENDED = true,
    CONDITIONAL_FINISH = true, PROGRESS_FIRST = false).*
}
// 坏的：写终态先读后写。
module S55_unconditional_finish {
  import CooperativeStop(TIE = "stopped", CLEANUP_DELETES = false, FOLLOW_UP = false, IDEMPOTENT = false,
    UNIT_MAY_FAIL = false, CALL_MAY_TIMEOUT = false, FLAG_STORE = "durable", SAME_INSTANCE = false,
    FLAG_PER_ROUND = true, FLAG_KEPT = true, DEAD_MARK = "unknown", RECONCILE = true, PATROL = "off",
    ON_STUCK = "none", READFAIL_MARK = "off", FALSE_SUSPECT = false, FENCE = true, CRASHES = 0,
    STOPPER_WRITES_STOPPED = false, CHECK_AT_START = true, CHECK_ENDED = true,
    CONDITIONAL_FINISH = false, PROGRESS_FIRST = false).*
}
// 坏的：认「已停」，而清理段会删半成品——做完了的也删。
module S55_stopped_wins_deletes {
  import CooperativeStop(TIE = "stopped", CLEANUP_DELETES = true, FOLLOW_UP = false, IDEMPOTENT = false,
    UNIT_MAY_FAIL = false, CALL_MAY_TIMEOUT = false, FLAG_STORE = "durable", SAME_INSTANCE = false,
    FLAG_PER_ROUND = true, FLAG_KEPT = true, DEAD_MARK = "unknown", RECONCILE = true, PATROL = "off",
    ON_STUCK = "none", READFAIL_MARK = "off", FALSE_SUSPECT = false, FENCE = true, CRASHES = 0,
    STOPPER_WRITES_STOPPED = false, CHECK_AT_START = true, CHECK_ENDED = true,
    CONDITIONAL_FINISH = true, PROGRESS_FIRST = false).*
}
// 坏的：认「做完」，而做完会自动开下一道——叫停被悄悄吞掉。
module S55_completed_wins_follow_up {
  import CooperativeStop(TIE = "completed", CLEANUP_DELETES = false, FOLLOW_UP = true, IDEMPOTENT = false,
    UNIT_MAY_FAIL = false, CALL_MAY_TIMEOUT = false, FLAG_STORE = "durable", SAME_INSTANCE = false,
    FLAG_PER_ROUND = true, FLAG_KEPT = true, DEAD_MARK = "unknown", RECONCILE = true, PATROL = "off",
    ON_STUCK = "none", READFAIL_MARK = "off", FALSE_SUSPECT = false, FENCE = true, CRASHES = 0,
    STOPPER_WRITES_STOPPED = false, CHECK_AT_START = true, CHECK_ENDED = true,
    CONDITIONAL_FINISH = true, PROGRESS_FIRST = false).*
}
// 坏的：单元还没做就推进度。
module S55_progress_first {
  import CooperativeStop(TIE = "stopped", CLEANUP_DELETES = false, FOLLOW_UP = false, IDEMPOTENT = false,
    UNIT_MAY_FAIL = true, CALL_MAY_TIMEOUT = false, FLAG_STORE = "durable", SAME_INSTANCE = false,
    FLAG_PER_ROUND = true, FLAG_KEPT = true, DEAD_MARK = "unknown", RECONCILE = true, PATROL = "off",
    ON_STUCK = "none", READFAIL_MARK = "off", FALSE_SUSPECT = false, FENCE = true, CRASHES = 0,
    STOPPER_WRITES_STOPPED = false, CHECK_AT_START = true, CHECK_ENDED = true,
    CONDITIONAL_FINISH = true, PROGRESS_FIRST = true).*
}
// 坏的：超时强杀以后记「已停」。
module S55_kill_marks_stopped {
  import CooperativeStop(TIE = "stopped", CLEANUP_DELETES = false, FOLLOW_UP = false, IDEMPOTENT = false,
    UNIT_MAY_FAIL = false, CALL_MAY_TIMEOUT = false, FLAG_STORE = "durable", SAME_INSTANCE = false,
    FLAG_PER_ROUND = true, FLAG_KEPT = true, DEAD_MARK = "unknown", RECONCILE = true, PATROL = "off",
    ON_STUCK = "markStopped", READFAIL_MARK = "off", FALSE_SUSPECT = false, FENCE = true, CRASHES = 0,
    STOPPER_WRITES_STOPPED = false, CHECK_AT_START = true, CHECK_ENDED = true,
    CONDITIONAL_FINISH = true, PROGRESS_FIRST = false).*
}
// 卡上写法的漏洞：杀在打款中间，按「执行方确认已死记中断待续」记，续做会再打一次。
module S55_kill_mid_call_interrupted {
  import CooperativeStop(TIE = "stopped", CLEANUP_DELETES = false, FOLLOW_UP = false, IDEMPOTENT = false,
    UNIT_MAY_FAIL = false, CALL_MAY_TIMEOUT = false, FLAG_STORE = "durable", SAME_INSTANCE = false,
    FLAG_PER_ROUND = true, FLAG_KEPT = true, DEAD_MARK = "interrupted", RECONCILE = true, PATROL = "off",
    ON_STUCK = "kill", READFAIL_MARK = "off", FALSE_SUSPECT = false, FENCE = true, CRASHES = 0,
    STOPPER_WRITES_STOPPED = false, CHECK_AT_START = true, CHECK_ENDED = true,
    CONDITIONAL_FINISH = true, PROGRESS_FIRST = false).*
}
// 同上，但对外调用按单据号去重：不会重复。
module S55_kill_mid_call_idempotent {
  import CooperativeStop(TIE = "stopped", CLEANUP_DELETES = false, FOLLOW_UP = false, IDEMPOTENT = true,
    UNIT_MAY_FAIL = false, CALL_MAY_TIMEOUT = false, FLAG_STORE = "durable", SAME_INSTANCE = false,
    FLAG_PER_ROUND = true, FLAG_KEPT = true, DEAD_MARK = "interrupted", RECONCILE = true, PATROL = "off",
    ON_STUCK = "kill", READFAIL_MARK = "off", FALSE_SUSPECT = false, FENCE = true, CRASHES = 0,
    STOPPER_WRITES_STOPPED = false, CHECK_AT_START = true, CHECK_ENDED = true,
    CONDITIONAL_FINISH = true, PROGRESS_FIRST = false).*
}
// 坏的：「结果不明」不查清就续做。
module S55_resume_without_reconcile {
  import CooperativeStop(TIE = "stopped", CLEANUP_DELETES = false, FOLLOW_UP = false, IDEMPOTENT = false,
    UNIT_MAY_FAIL = false, CALL_MAY_TIMEOUT = true, FLAG_STORE = "durable", SAME_INSTANCE = false,
    FLAG_PER_ROUND = true, FLAG_KEPT = true, DEAD_MARK = "unknown", RECONCILE = false, PATROL = "off",
    ON_STUCK = "none", READFAIL_MARK = "off", FALSE_SUSPECT = false, FENCE = true, CRASHES = 0,
    STOPPER_WRITES_STOPPED = false, CHECK_AT_START = true, CHECK_ENDED = true,
    CONDITIONAL_FINISH = true, PROGRESS_FIRST = false).*
}
// 坏的：没确认进程死了就记终态。
module S55_mark_without_kill {
  import CooperativeStop(TIE = "stopped", CLEANUP_DELETES = false, FOLLOW_UP = false, IDEMPOTENT = false,
    UNIT_MAY_FAIL = false, CALL_MAY_TIMEOUT = false, FLAG_STORE = "durable", SAME_INSTANCE = false,
    FLAG_PER_ROUND = true, FLAG_KEPT = true, DEAD_MARK = "interrupted", RECONCILE = true, PATROL = "off",
    ON_STUCK = "markOnly", READFAIL_MARK = "off", FALSE_SUSPECT = false, FENCE = true, CRASHES = 0,
    STOPPER_WRITES_STOPPED = false, CHECK_AT_START = true, CHECK_ENDED = true,
    CONDITIONAL_FINISH = true, PROGRESS_FIRST = false).*
}
// 坏的：超时撤回停止记号。
module S55_retract {
  import CooperativeStop(TIE = "stopped", CLEANUP_DELETES = false, FOLLOW_UP = false, IDEMPOTENT = false,
    UNIT_MAY_FAIL = false, CALL_MAY_TIMEOUT = false, FLAG_STORE = "durable", SAME_INSTANCE = false,
    FLAG_PER_ROUND = true, FLAG_KEPT = true, DEAD_MARK = "unknown", RECONCILE = true, PATROL = "off",
    ON_STUCK = "retract", READFAIL_MARK = "off", FALSE_SUSPECT = false, FENCE = true, CRASHES = 0,
    STOPPER_WRITES_STOPPED = false, CHECK_AT_START = true, CHECK_ENDED = true,
    CONDITIONAL_FINISH = true, PROGRESS_FIRST = false).*
}
// 卡上写法的漏洞：判死判错时，轮次号挡得住旧执行方写进度，挡不住它调对方。
module S55_false_suspect {
  import CooperativeStop(TIE = "stopped", CLEANUP_DELETES = false, FOLLOW_UP = false, IDEMPOTENT = true,
    UNIT_MAY_FAIL = false, CALL_MAY_TIMEOUT = false, FLAG_STORE = "durable", SAME_INSTANCE = false,
    FLAG_PER_ROUND = true, FLAG_KEPT = true, DEAD_MARK = "interrupted", RECONCILE = true, PATROL = "roundFlag",
    ON_STUCK = "none", READFAIL_MARK = "off", FALSE_SUSPECT = true, FENCE = true, CRASHES = 0,
    STOPPER_WRITES_STOPPED = false, CHECK_AT_START = true, CHECK_ENDED = true,
    CONDITIONAL_FINISH = true, PROGRESS_FIRST = false).*
}
// 卡上写法的漏洞：只按硬规则 12 点名的状态拦自动拉起，叫停后单元报错记了「失败」，重试机制又拉起来。
module S55_retry_after_failed {
  import CooperativeStop(TIE = "stopped", CLEANUP_DELETES = false, FOLLOW_UP = false, IDEMPOTENT = false,
    UNIT_MAY_FAIL = true, CALL_MAY_TIMEOUT = false, FLAG_STORE = "durable", SAME_INSTANCE = false,
    FLAG_PER_ROUND = true, FLAG_KEPT = true, DEAD_MARK = "unknown", RECONCILE = true, PATROL = "stateList",
    ON_STUCK = "none", READFAIL_MARK = "off", FALSE_SUSPECT = false, FENCE = true, CRASHES = 0,
    STOPPER_WRITES_STOPPED = false, CHECK_AT_START = true, CHECK_ENDED = true,
    CONDITIONAL_FINISH = true, PROGRESS_FIRST = false).*
}
// 卡上写法的漏洞：「请停」只是状态的一个取值，改记「中断待续」以后就看不出叫停过。
module S55_flag_only_in_status {
  import CooperativeStop(TIE = "stopped", CLEANUP_DELETES = false, FOLLOW_UP = false, IDEMPOTENT = false,
    UNIT_MAY_FAIL = false, CALL_MAY_TIMEOUT = false, FLAG_STORE = "durable", SAME_INSTANCE = false,
    FLAG_PER_ROUND = true, FLAG_KEPT = false, DEAD_MARK = "unknown", RECONCILE = true, PATROL = "stateList",
    ON_STUCK = "none", READFAIL_MARK = "off", FALSE_SUSPECT = false, FENCE = true, CRASHES = 1,
    STOPPER_WRITES_STOPPED = false, CHECK_AT_START = true, CHECK_ENDED = true,
    CONDITIONAL_FINISH = true, PROGRESS_FIRST = false).*
}
// 卡上写法的漏洞：读记号失败「按请停处理」，没人叫停却记了「已停」。
module S55_readfail_marks_stopped {
  import CooperativeStop(TIE = "stopped", CLEANUP_DELETES = false, FOLLOW_UP = false, IDEMPOTENT = false,
    UNIT_MAY_FAIL = false, CALL_MAY_TIMEOUT = false, FLAG_STORE = "durable", SAME_INSTANCE = false,
    FLAG_PER_ROUND = true, FLAG_KEPT = true, DEAD_MARK = "unknown", RECONCILE = true, PATROL = "off",
    ON_STUCK = "none", READFAIL_MARK = "stopped", FALSE_SUSPECT = false, FENCE = true, CRASHES = 0,
    STOPPER_WRITES_STOPPED = false, CHECK_AT_START = true, CHECK_ENDED = true,
    CONDITIONAL_FINISH = true, PROGRESS_FIRST = false).*
}

// ═════════════════════════════════════════════════════════════════════════════
// 变体 S55：协作式停止（二）看到记号以后——不开新活、子动作、清理与补偿
//
// 父任务先占着一份东西（库存预占），派出一个子动作；子动作做成了也占一份（面单）。
// ═════════════════════════════════════════════════════════════════════════════

module StopWindDown {

  // ───────────── 业务填的 ─────────────
  // 子动作取法："cancelWait" 跟着停并等确认 | "windDown" 请它自己收尾并等 | "abandon" 放任
  const POLICY: str
  // 子动作做出来的东西要不要撤
  const CHILD_UNDO: bool
  // 子动作可能迟迟不停；清理段可能卡住
  const CHILD_MAY_HANG: bool
  const CLEANUP_MAY_HANG: bool

  // ───────────── 落地时要定的事 ─────────────
  // 子动作的停由谁传："executor" 执行方收尾时传给手上所有子动作 | "stopper" 停止接口当场传一次
  const PROPAGATE: str
  // 收尾超时记什么："unknown" | "stopped" | "wait" 接着等
  const ON_EXPIRE: str
  // 执行方死在请停之后，恢复流程要不要把清理补做完
  const DEAD_CLEANUP: bool
  // 「已停」之后会不会续做（续做会再派同一个子动作）
  const RESUME: bool
  const CRASHES: int

  // ───────────── 框架有没有做该做的事 ─────────────
  const DISPATCH_CARRIES_STOP: bool   // 派出的那一步带上当时的记号
  const WORK_AFTER_SEEN: bool         // 看到记号以后还派新活
  const CLEANUP_SEES_FLAG: bool       // 清理段拿着带记号的上下文

  // pc: "work" "peeked" "winding" "cleaning" "exited" "dead"
  type State = {
    status: str, flag: bool, pc: str,
    child: str,               // "none" | "running" | "done"
    childStop: bool,
    parentHold: bool, childHold: bool,
    late: bool, newWork: bool, expired: bool, cleanupExpired: bool, redispatched: bool,
    crashesLeft: int,
  }
  var s: State

  def waits: bool = POLICY != "abandon"

  action init = s' = {
    status: "Running", flag: false, pc: "work", child: "none", childStop: false,
    parentHold: true, childHold: false, late: false, newWork: false, expired: false,
    cleanupExpired: false, redispatched: false, crashesLeft: CRASHES,
  }

  action requestStop = all {
    s.status == "Running",
    s' = { ...s, status: "StopRequested", flag: true,
           childStop: s.childStop or (PROPAGATE == "stopper" and waits and s.child == "running") },
  }

  // 派子动作分两步：先看记号，再派。
  action peek = all {
    s.pc == "work", not(s.flag), s.child == "none",
    s' = { ...s, pc: "peeked" },
  }

  action dispatch = all {
    s.pc == "peeked",
    s' = { ...s, pc: "work", child: "running",
           childStop: DISPATCH_CARRIES_STOP and s.flag,
           late: s.late or (s.flag and not(DISPATCH_CARRIES_STOP)) },
  }

  action seeStop = all {
    s.pc == "work", s.flag,
    s' = { ...s, pc: "winding",
           childStop: s.childStop or (PROPAGATE == "executor" and waits and s.child == "running") },
  }

  action dispatchWhileWinding = all {
    WORK_AFTER_SEEN, s.pc == "winding", s.child == "none",
    s' = { ...s, child: "running", newWork: true, childStop: true },
  }

  // 子动作自己做成了（停的请求可能晚到一步）。
  action childCompletes = all {
    s.child == "running",
    s' = { ...s, child: "done", childHold: true },
  }

  // 子动作看到了停：撤掉或自己收完，不留东西。
  action childStops = all {
    s.child == "running", s.childStop,
    s' = { ...s, child: "done" },
  }

  action toCleanup = all {
    s.pc == "winding", not(waits) or s.child != "running",
    s' = { ...s, pc: "cleaning" },
  }

  action childExpires = all {
    CHILD_MAY_HANG, s.pc == "winding", waits, s.child == "running", not(s.expired),
    s' = if (ON_EXPIRE == "wait") { ...s, expired: true }
         else { ...s, expired: true, pc: "cleaning" },
  }

  action cleanup = all {
    s.pc == "cleaning",
    s' = { ...s, pc: "exited",
           parentHold: if (CLEANUP_SEES_FLAG) s.parentHold else false,
           childHold: if (CLEANUP_SEES_FLAG or not(CHILD_UNDO)) s.childHold else false,
           status: if (s.expired and ON_EXPIRE == "unknown") "Unknown" else "Stopped" },
  }

  action cleanupExpires = all {
    CLEANUP_MAY_HANG, s.pc == "cleaning", s.status == "StopRequested", not(s.cleanupExpired),
    s' = if (ON_EXPIRE == "wait") { ...s, cleanupExpired: true }
         else { ...s, cleanupExpired: true, pc: "exited",
                status: if (ON_EXPIRE == "unknown") "Unknown" else "Stopped" },
  }

  action crash = all {
    s.crashesLeft > 0, s.pc != "exited", s.pc != "dead",
    s' = { ...s, pc: "dead", crashesLeft: s.crashesLeft - 1 },
  }

  // 按心跳判死。要补清理的话：先让子动作停下，停了才清、才改状态。
  action recoverStopChild = all {
    DEAD_CLEANUP, s.pc == "dead", s.flag, waits, s.child == "running", not(s.childStop),
    s' = { ...s, childStop: true },
  }

  action declareDead = all {
    s.pc == "dead", s.status == "StopRequested" or s.status == "Running",
    not(DEAD_CLEANUP and s.flag and waits and s.child == "running"),
    s' = { ...s, status: "Interrupted",
           parentHold: if (DEAD_CLEANUP and s.flag) false else s.parentHold,
           childHold: if (DEAD_CLEANUP and s.flag and CHILD_UNDO) false else s.childHold },
  }

  action resumeAndRedispatch = all {
    RESUME, s.status == "Stopped", s.child != "none", not(s.redispatched),
    s' = { ...s, redispatched: s.child == "running" },
  }

  action step = any {
    requestStop, peek, dispatch, seeStop, dispatchWhileWinding, childCompletes, childStops,
    toCleanup, childExpires, cleanup, cleanupExpires, crash, recoverStopChild, declareDead,
    resumeAndRedispatch,
    all { true, s' = s },
  }

  /// 看到记号以后不派新活（R5）。
  val noNewWorkAfterSeen = not(s.newWork)
  /// 停之后才派出的子动作也带着停（R6）。
  val lateChildCarriesStop = not(s.late)
  /// 要等的子动作没停下，父不记「已停」（R6、R8、R9）。
  val stoppedMeansChildSettled = (s.status == "Stopped" and waits) implies s.child != "running"
  /// 记了「已停」，该撤的都撤干净了，之后也不会再冒出来（R7、R9）。
  val nothingLeftAfterStopped =
    (s.status == "Stopped") implies (not(s.parentHold) and not(CHILD_UNDO and s.childHold))
  /// 续做不会在上一轮放任的子动作还在跑时又派一个。
  val noOverlappingChild = not(s.redispatched)
  /// 收尾到了时限一定有结论（R7）。
  val windDownResolves = and { s.expired implies s.pc != "winding",
                               s.cleanupExpired implies s.pc != "cleaning" }
  /// 叫停过、执行方又死了的任务，记「中断待续」时清理和补偿已经做完（R7）。
  val deadStoppedRunCleaned =
    (s.status == "Interrupted" and s.flag) implies (not(s.parentHold) and not(CHILD_UNDO and s.childHold))

  val allRules = and {
    noNewWorkAfterSeen, lateChildCarriesStop, stoppedMeansChildSettled, nothingLeftAfterStopped,
    noOverlappingChild, windDownResolves, deadStoppedRunCleaned,
  }
}

module S55W_ok_cancel_wait {
  import StopWindDown(POLICY = "cancelWait", CHILD_UNDO = true, CHILD_MAY_HANG = true,
    CLEANUP_MAY_HANG = false, PROPAGATE = "executor", ON_EXPIRE = "unknown", DEAD_CLEANUP = true,
    RESUME = true, CRASHES = 1, DISPATCH_CARRIES_STOP = true, WORK_AFTER_SEEN = false,
    CLEANUP_SEES_FLAG = false).*
}
module S55W_ok_wind_down {
  import StopWindDown(POLICY = "windDown", CHILD_UNDO = true, CHILD_MAY_HANG = false,
    CLEANUP_MAY_HANG = true, PROPAGATE = "executor", ON_EXPIRE = "unknown", DEAD_CLEANUP = true,
    RESUME = true, CRASHES = 1, DISPATCH_CARRIES_STOP = true, WORK_AFTER_SEEN = false,
    CLEANUP_SEES_FLAG = false).*
}
// 放任的子动作：做出来的东西不用撤、也不续做时，是安全的。
module S55W_ok_abandon {
  import StopWindDown(POLICY = "abandon", CHILD_UNDO = false, CHILD_MAY_HANG = false,
    CLEANUP_MAY_HANG = false, PROPAGATE = "executor", ON_EXPIRE = "unknown", DEAD_CLEANUP = true,
    RESUME = false, CRASHES = 1, DISPATCH_CARRIES_STOP = true, WORK_AFTER_SEEN = false,
    CLEANUP_SEES_FLAG = false).*
}
// 坏的：放任的子动作做出来的东西需要撤。
module S55W_abandon_needs_undo {
  import StopWindDown(POLICY = "abandon", CHILD_UNDO = true, CHILD_MAY_HANG = false,
    CLEANUP_MAY_HANG = false, PROPAGATE = "executor", ON_EXPIRE = "unknown", DEAD_CLEANUP = true,
    RESUME = false, CRASHES = 0, DISPATCH_CARRIES_STOP = true, WORK_AFTER_SEEN = false,
    CLEANUP_SEES_FLAG = false).*
}
// 卡上写法的漏洞：放任的子动作还在跑，父记了「已停」，续做又派一个。
module S55W_abandon_resume {
  import StopWindDown(POLICY = "abandon", CHILD_UNDO = false, CHILD_MAY_HANG = false,
    CLEANUP_MAY_HANG = false, PROPAGATE = "executor", ON_EXPIRE = "unknown", DEAD_CLEANUP = true,
    RESUME = true, CRASHES = 0, DISPATCH_CARRIES_STOP = true, WORK_AFTER_SEEN = false,
    CLEANUP_SEES_FLAG = false).*
}
// 坏的：停止接口当场传一次，派出那一步不带记号，晚派的漏了。
module S55W_late_child {
  import StopWindDown(POLICY = "cancelWait", CHILD_UNDO = true, CHILD_MAY_HANG = false,
    CLEANUP_MAY_HANG = false, PROPAGATE = "stopper", ON_EXPIRE = "unknown", DEAD_CLEANUP = true,
    RESUME = false, CRASHES = 0, DISPATCH_CARRIES_STOP = false, WORK_AFTER_SEEN = false,
    CLEANUP_SEES_FLAG = false).*
}
// 坏的：看到记号以后还派新活。
module S55W_work_after_seen {
  import StopWindDown(POLICY = "cancelWait", CHILD_UNDO = true, CHILD_MAY_HANG = false,
    CLEANUP_MAY_HANG = false, PROPAGATE = "executor", ON_EXPIRE = "unknown", DEAD_CLEANUP = true,
    RESUME = false, CRASHES = 0, DISPATCH_CARRIES_STOP = true, WORK_AFTER_SEEN = true,
    CLEANUP_SEES_FLAG = false).*
}
// 坏的：清理段跟着被打断。
module S55W_cleanup_interrupted {
  import StopWindDown(POLICY = "cancelWait", CHILD_UNDO = true, CHILD_MAY_HANG = false,
    CLEANUP_MAY_HANG = false, PROPAGATE = "executor", ON_EXPIRE = "unknown", DEAD_CLEANUP = true,
    RESUME = false, CRASHES = 0, DISPATCH_CARRIES_STOP = true, WORK_AFTER_SEEN = false,
    CLEANUP_SEES_FLAG = true).*
}
// 坏的：子动作没停下，到点照记「已停」。
module S55W_child_timeout_stopped {
  import StopWindDown(POLICY = "windDown", CHILD_UNDO = true, CHILD_MAY_HANG = true,
    CLEANUP_MAY_HANG = false, PROPAGATE = "executor", ON_EXPIRE = "stopped", DEAD_CLEANUP = true,
    RESUME = false, CRASHES = 0, DISPATCH_CARRIES_STOP = true, WORK_AFTER_SEEN = false,
    CLEANUP_SEES_FLAG = false).*
}
// 坏的：收尾超时了接着等。
module S55W_wind_down_waits {
  import StopWindDown(POLICY = "cancelWait", CHILD_UNDO = true, CHILD_MAY_HANG = true,
    CLEANUP_MAY_HANG = false, PROPAGATE = "executor", ON_EXPIRE = "wait", DEAD_CLEANUP = true,
    RESUME = false, CRASHES = 0, DISPATCH_CARRIES_STOP = true, WORK_AFTER_SEEN = false,
    CLEANUP_SEES_FLAG = false).*
}
// 卡上写法的漏洞：叫停以后执行方死了，记「中断待续」又不许自动续跑，补偿再没人做。
module S55W_dead_no_cleanup {
  import StopWindDown(POLICY = "cancelWait", CHILD_UNDO = true, CHILD_MAY_HANG = false,
    CLEANUP_MAY_HANG = false, PROPAGATE = "executor", ON_EXPIRE = "unknown", DEAD_CLEANUP = false,
    RESUME = false, CRASHES = 1, DISPATCH_CARRIES_STOP = true, WORK_AFTER_SEEN = false,
    CLEANUP_SEES_FLAG = false).*
}

// ═════════════════════════════════════════════════════════════════════════════
// 变体 S55：协作式停止（三）几个时间数
//
// 时间按整数拍走。t = 0 是记号写下的那一刻，执行方正处在某个单元（或一次退避睡眠）中间。
// 不花时间的动作（边界上看记号、换阶段）优先于时间前进。
// ═════════════════════════════════════════════════════════════════════════════

module StopTiming {

  const P: int              // 记号送达耗时
  const U: int              // 单元耗时，也是声明的自查最长间隔
  const C1: int             // 两个要等的子动作各自停下耗时
  const C2: int
  const SERIAL: bool        // 两个子动作串行停还是并发停
  const F: int              // 清理补偿耗时
  const W: int              // 停止等待时限
  const SLEEP: int          // 退避睡眠最长多久，0 = 没有
  const WAKE: bool          // 记号一到叫醒睡眠
  const CHECKS: bool        // 执行方看不看记号
  const ESCALATE: bool      // 停止方到点给没停名单并升级
  const LOST: bool          // 执行方和存储断开：读不到记号，心跳也发不出
  const READ_LIMIT: int     // 读记号连续失败几次按请停，0 = 没设
  const D: int              // 判死时限
  const HB_IN_WINDDOWN: bool // 收尾和等子动作期间照发心跳
  const DRAIN: int          // 停机：摘流量等待
  const KILL: int           // 升级手段耗时
  const RELEASE: int        // 释放耗时
  const TASKS: int          // 串行停几个任务
  const G: int              // 平台停机宽限

  type State = { phase: str, left: int, delay: int, t: int, fails: int, silent: int,
                 dead: bool, stuck: bool }
  var s: State

  pure def maxOf(a: int, b: int): int = if (a > b) a else b
  def childTime: int = if (SERIAL) C1 + C2 else maxOf(C1, C2)

  action init = {
    nondet d = 0.to(P).oneOf()
    nondet busyLeft = 0.to(U).oneOf()
    nondet sleepLeft = 0.to(SLEEP).oneOf()
    s' = { phase: if (sleepLeft > 0) "sleep" else "busy",
           left: if (sleepLeft > 0) sleepLeft else busyLeft,
           delay: d, t: 0, fails: 0,
           silent: if (sleepLeft > 0) 0 else U - busyLeft,
           dead: false, stuck: false }
  }

  def atBoundary: bool = (s.phase == "busy" or s.phase == "sleep") and s.left == 0
  def canWake: bool = WAKE and not(LOST) and s.phase == "sleep" and s.left > 0 and s.delay == 0

  action wake = all { canWake, s' = { ...s, left: 0 } }

  action boundary = {
    val visible = s.delay == 0 and not(LOST)
    val fails2 = if (LOST and s.fails < 3) s.fails + 1 else s.fails
    val stop = CHECKS and (visible or (LOST and READ_LIMIT > 0 and fails2 >= READ_LIMIT))
    all {
      atBoundary,
      s' = { ...s, fails: fails2,
             phase: if (stop) "children" else "busy",
             left: if (stop) childTime else U,
             silent: if (LOST) s.silent else 0 },
    }
  }

  action toCleanup = all {
    s.phase == "children", s.left == 0,
    s' = { ...s, phase: "windDown", left: F },
  }

  action exitNow = all {
    s.phase == "windDown", s.left == 0,
    s' = { ...s, phase: "exited" },
  }

  action tick = {
    val quiet = if (HB_IN_WINDDOWN and not(LOST) and (s.phase == "children" or s.phase == "windDown")) 0
                else s.silent + 1
    all {
      s.left > 0, not(canWake), s.t < W + 3,
      s' = { ...s, left: s.left - 1, delay: maxOf(s.delay - 1, 0), t: s.t + 1,
             silent: if (quiet > D) D else quiet,
             dead: s.dead or quiet >= D,
             stuck: s.stuck or (ESCALATE and s.t + 1 > W) },
    }
  }

  action step = any { wake, boundary, toCleanup, exitNow, tick, all { true, s' = s } }

  /// 记号写下以后，P + U 之内执行方一定已经看到（R2、R3）。
  val seenWithinBound = (not(LOST) and (s.phase == "busy" or s.phase == "sleep")) implies s.t <= P + U
  /// 过了停止等待时限还没停，停止方一定有说法（R11）。
  val stopWaitResolves = (s.t > W and s.phase != "exited") implies s.stuck
  /// 守规矩的执行方不会被报「停不下」（W ≥ P + U + C + F）。
  val compliantNotEscalated = CHECKS implies not(s.stuck)
  /// 读不到记号时，两次失败之内停下（R15；这里上限按 2 次）。
  val lostContactStops = (LOST and s.phase == "busy") implies s.fails < 2
  /// 还活着、还没退出的执行方不会被判死（D 要够长）。
  val aliveNotDeclaredDead = not(s.dead)
  /// 停机时整套停法塞得进平台宽限（只看业务填的数）。
  val shutdownFitsGrace = DRAIN + TASKS * W + KILL + RELEASE < G

  val allRules = and {
    seenWithinBound, stopWaitResolves, compliantNotEscalated, lostContactStops,
    aliveNotDeclaredDead, shutdownFitsGrace,
  }
}

// 好的：P=1 U=2 C=1 F=1，W=5；睡眠可叫醒；D=3；G 够。
module S55T_ok {
  import StopTiming(P = 1, U = 2, C1 = 1, C2 = 1, SERIAL = false, F = 1, W = 5, SLEEP = 4, WAKE = true,
    CHECKS = true, ESCALATE = true, LOST = false, READ_LIMIT = 2, D = 3, HB_IN_WINDDOWN = true,
    DRAIN = 1, KILL = 1, RELEASE = 1, TASKS = 1, G = 9).*
}
// 好的：两个子动作串行停，W 按求和配 6。
module S55T_ok_serial {
  import StopTiming(P = 1, U = 2, C1 = 1, C2 = 1, SERIAL = true, F = 1, W = 6, SLEEP = 0, WAKE = true,
    CHECKS = true, ESCALATE = true, LOST = false, READ_LIMIT = 2, D = 3, HB_IN_WINDDOWN = true,
    DRAIN = 1, KILL = 1, RELEASE = 1, TASKS = 1, G = 10).*
}
// 坏的：W 没把子动作算进去。
module S55T_wait_ignores_children {
  import StopTiming(P = 2, U = 2, C1 = 2, C2 = 1, SERIAL = false, F = 1, W = 5, SLEEP = 0, WAKE = true,
    CHECKS = true, ESCALATE = true, LOST = false, READ_LIMIT = 2, D = 3, HB_IN_WINDDOWN = true,
    DRAIN = 1, KILL = 1, RELEASE = 1, TASKS = 1, G = 9).*
}
// 坏的：子动作串行停，W 按取最大值配。
module S55T_serial_as_parallel {
  import StopTiming(P = 1, U = 2, C1 = 2, C2 = 2, SERIAL = true, F = 1, W = 6, SLEEP = 0, WAKE = true,
    CHECKS = true, ESCALATE = true, LOST = false, READ_LIMIT = 2, D = 3, HB_IN_WINDDOWN = true,
    DRAIN = 1, KILL = 1, RELEASE = 1, TASKS = 1, G = 9).*
}
// 坏的：退避睡眠比自查间隔长，记号到了也不叫醒。
module S55T_sleep_not_woken {
  import StopTiming(P = 1, U = 2, C1 = 1, C2 = 1, SERIAL = false, F = 1, W = 5, SLEEP = 5, WAKE = false,
    CHECKS = true, ESCALATE = true, LOST = false, READ_LIMIT = 2, D = 9, HB_IN_WINDDOWN = true,
    DRAIN = 1, KILL = 1, RELEASE = 1, TASKS = 1, G = 9).*
}
// 坏的：执行方不看记号，停止方无限等。
module S55T_wait_forever {
  import StopTiming(P = 1, U = 2, C1 = 1, C2 = 1, SERIAL = false, F = 1, W = 5, SLEEP = 0, WAKE = true,
    CHECKS = false, ESCALATE = false, LOST = false, READ_LIMIT = 2, D = 3, HB_IN_WINDDOWN = true,
    DRAIN = 1, KILL = 1, RELEASE = 1, TASKS = 1, G = 9).*
}
// 坏的：读记号失败没设上限。
module S55T_no_read_limit {
  import StopTiming(P = 1, U = 2, C1 = 1, C2 = 1, SERIAL = false, F = 1, W = 8, SLEEP = 0, WAKE = true,
    CHECKS = true, ESCALATE = true, LOST = true, READ_LIMIT = 0, D = 12, HB_IN_WINDDOWN = true,
    DRAIN = 1, KILL = 1, RELEASE = 1, TASKS = 1, G = 12).*
}
// 卡上写法的漏洞：D 比心跳间隔大（合卡上的式子），但短于「失联到自己停下」要的时间。
module S55T_dead_before_self_stop {
  import StopTiming(P = 1, U = 2, C1 = 1, C2 = 1, SERIAL = false, F = 1, W = 5, SLEEP = 0, WAKE = true,
    CHECKS = true, ESCALATE = true, LOST = true, READ_LIMIT = 2, D = 3, HB_IN_WINDDOWN = true,
    DRAIN = 1, KILL = 1, RELEASE = 1, TASKS = 1, G = 9).*
}
// 同样失联，D 按「失败上限 × 间隔 + 收尾」配够：不误判死，但停止方的 W 要另加。
module S55T_lost_long_d {
  import StopTiming(P = 1, U = 2, C1 = 1, C2 = 1, SERIAL = false, F = 1, W = 6, SLEEP = 0, WAKE = true,
    CHECKS = true, ESCALATE = true, LOST = true, READ_LIMIT = 2, D = 7, HB_IN_WINDDOWN = true,
    DRAIN = 1, KILL = 1, RELEASE = 1, TASKS = 1, G = 10).*
}
// 坏的：判死时限不大于单元耗时。
module S55T_dead_too_fast {
  import StopTiming(P = 1, U = 2, C1 = 1, C2 = 1, SERIAL = false, F = 1, W = 5, SLEEP = 0, WAKE = true,
    CHECKS = true, ESCALATE = true, LOST = false, READ_LIMIT = 2, D = 2, HB_IN_WINDDOWN = true,
    DRAIN = 1, KILL = 1, RELEASE = 1, TASKS = 1, G = 9).*
}
// 坏的：收尾期间不发心跳。
module S55T_silent_wind_down {
  import StopTiming(P = 1, U = 2, C1 = 2, C2 = 1, SERIAL = false, F = 2, W = 7, SLEEP = 0, WAKE = true,
    CHECKS = true, ESCALATE = true, LOST = false, READ_LIMIT = 2, D = 3, HB_IN_WINDDOWN = false,
    DRAIN = 1, KILL = 1, RELEASE = 1, TASKS = 1, G = 11).*
}
// 坏的：停机宽限装不下两个串行停的任务。
module S55T_grace_too_short {
  import StopTiming(P = 1, U = 2, C1 = 1, C2 = 1, SERIAL = false, F = 1, W = 5, SLEEP = 0, WAKE = true,
    CHECKS = true, ESCALATE = true, LOST = false, READ_LIMIT = 2, D = 3, HB_IN_WINDDOWN = true,
    DRAIN = 1, KILL = 1, RELEASE = 1, TASKS = 2, G = 9).*
}

// ───────────── 检查清单：check.py 读这些行，逐条跑并和预期比对 ─────────────
// S15 两段式生命周期
// @check S15_ok publishRequiresOk ok
// @check S15_ok noAcquireBeforeBuilt ok
// @check S15_ok noUseAfterRelease ok
// @check S15_ok neverRevived ok
// @check S15_ok allRules ok
// @check S15_register_before_init noAcquireBeforeBuilt violation
// @check S15_publish_skips_check publishRequiresOk violation
// @check S15_nonatomic_race noUseAfterRelease violation
// @check S15_memory_crash noUseAfterRelease violation
// @check S15_allow_republish neverRevived violation
// S16 关闸排空
// @check S16_ok noEntryAfterClose ok
// @check S16_ok modifyOnlyWhenDrained ok
// @check S16_ok mustReopenAfterModify ok
// @check S16_ok drainHasDeadlineResolution ok
// @check S16_ok noSilentReopenAfterCrash ok
// @check S16_ok allRules ok
// @check S16_entry_not_gated noEntryAfterClose violation
// @check S16_multi_instance_memory noEntryAfterClose violation
// @check S16_force_proceed modifyOnlyWhenDrained violation
// @check S16_keep_waiting drainHasDeadlineResolution violation
// @check S16_no_reopen_on_failure mustReopenAfterModify violation
// @check S16_crash_forgets_pause noSilentReopenAfterCrash violation
// S55 协作式停止（一）记号、终态、续做、重起
// @check S55_ok allRules ok
// @check S55_ok stoppedMeansExited ok
// @check S55_ok noTwoWorking ok
// @check S55_ok noUnitDoneTwice ok
// @check S55_ok progressNotAhead ok
// @check S55_ok noUnitAfterAcceptedStop ok
// @check S55_ok requestStaysOnRecord ok
// @check S55_ok stoppedImpliesRequested ok
// @check S55_ok unresolvedNotStopped ok
// @check S55_ok stopIsPerRound ok
// @check S55_ok noAutoRestartAfterStop ok
// @check S55_ok endedNotOverwritten ok
// @check S55_ok tieFollowsDefinition ok
// @check S55_ok finishedProductKept ok
// @check S55_ok noFollowUpAfterStop ok
// @check S55_ok_completed_wins allRules ok
// @check S55_stopper_writes_stopped stoppedMeansExited violation
// @check S55_stopper_writes_stopped noTwoWorking violation
// @check S55_stopper_writes_stopped noUnitDoneTwice violation
// @check S55_memory_flag_remote noUnitAfterAcceptedStop violation
// @check S55_memory_flag_remote requestStaysOnRecord violation
// @check S55_memory_flag_restart noAutoRestartAfterStop violation
// @check S55_no_check_at_start noUnitAfterAcceptedStop violation
// @check S55_request_on_ended endedNotOverwritten violation
// @check S55_flag_across_rounds stopIsPerRound violation
// @check S55_unconditional_finish tieFollowsDefinition violation
// @check S55_stopped_wins_deletes finishedProductKept violation
// @check S55_completed_wins_follow_up noFollowUpAfterStop violation
// @check S55_progress_first progressNotAhead violation
// @check S55_kill_marks_stopped unresolvedNotStopped violation
// @check S55_kill_mid_call_interrupted noUnitDoneTwice violation
// @check S55_resume_without_reconcile noUnitDoneTwice violation
// @check S55_mark_without_kill noTwoWorking violation
// @check S55_retract requestStaysOnRecord violation
// @check S55_retract noUnitAfterAcceptedStop violation
// @check S55_false_suspect noTwoWorking violation
// @check S55_retry_after_failed noAutoRestartAfterStop violation
// @check S55_flag_only_in_status noAutoRestartAfterStop violation
// @check S55_readfail_marks_stopped stoppedImpliesRequested violation
// @check S55_kill_mid_call_idempotent noUnitDoneTwice ok
// @check S55_false_suspect noUnitDoneTwice ok
// S55 协作式停止（二）收尾、子动作、清理
// @check S55W_ok_cancel_wait allRules ok
// @check S55W_ok_cancel_wait noNewWorkAfterSeen ok
// @check S55W_ok_cancel_wait lateChildCarriesStop ok
// @check S55W_ok_cancel_wait stoppedMeansChildSettled ok
// @check S55W_ok_cancel_wait nothingLeftAfterStopped ok
// @check S55W_ok_cancel_wait noOverlappingChild ok
// @check S55W_ok_cancel_wait windDownResolves ok
// @check S55W_ok_cancel_wait deadStoppedRunCleaned ok
// @check S55W_ok_wind_down allRules ok
// @check S55W_ok_abandon allRules ok
// @check S55W_abandon_needs_undo nothingLeftAfterStopped violation
// @check S55W_abandon_resume noOverlappingChild violation
// @check S55W_late_child lateChildCarriesStop violation
// @check S55W_work_after_seen noNewWorkAfterSeen violation
// @check S55W_cleanup_interrupted nothingLeftAfterStopped violation
// @check S55W_child_timeout_stopped stoppedMeansChildSettled violation
// @check S55W_wind_down_waits windDownResolves violation
// @check S55W_dead_no_cleanup deadStoppedRunCleaned violation
// S55 协作式停止（三）时间数
// @check S55T_ok allRules ok
// @check S55T_ok seenWithinBound ok
// @check S55T_ok stopWaitResolves ok
// @check S55T_ok compliantNotEscalated ok
// @check S55T_ok lostContactStops ok
// @check S55T_ok aliveNotDeclaredDead ok
// @check S55T_ok shutdownFitsGrace ok static
// @check S55T_ok_serial allRules ok
// @check S55T_wait_ignores_children compliantNotEscalated violation
// @check S55T_serial_as_parallel compliantNotEscalated violation
// @check S55T_sleep_not_woken seenWithinBound violation
// @check S55T_wait_forever stopWaitResolves violation
// @check S55T_no_read_limit lostContactStops violation
// @check S55T_dead_before_self_stop aliveNotDeclaredDead violation
// @check S55T_dead_too_fast aliveNotDeclaredDead violation
// @check S55T_silent_wind_down aliveNotDeclaredDead violation
// @check S55T_lost_long_d aliveNotDeclaredDead ok
// @check S55T_lost_long_d compliantNotEscalated ok
// @check S55T_grace_too_short shutdownFitsGrace violation static
