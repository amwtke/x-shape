// -*- mode: Bluespec; -*-
// 构形 X10「发布与下线」的形式化描述。两个变体各一个模块：
//   TwoPhaseLifecycle  S15 两段式生命周期（对象的生与死：建好了才露面；下线先摘牌、等用完、再拆）
//   GateAndDrain       S16 关闸排空（运行中暂停一下改个东西：先挡新来的、等在途的走完、改、再放行）
//
// 这份文件和任何编程语言、框架、存储都无关。规格卡（S15、S16）本身是从内核总结出来的：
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
