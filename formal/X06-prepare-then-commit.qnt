// -*- mode: Bluespec; -*-
// 构形 X06「先验后提交」的形式化描述。两个变体各一个模块：
//   ValidateThenCommit  S11 校验后原子提交（只有一方，在副本上改完整体校验，一次切换）
//   ThreePhaseNegotiation S10 三段式协商（有多方，先逐个问「行不行」，全同意才逐个「做」）
//
// 和 X05「步骤链与撤销」的区别：X05 是先真的做、失败了再倒着撤销；
// X06 在「确认」之前什么都不真做——校验不过就丢草稿，协商不成就什么都没发生过，
// 所以 X06 不需要「撤销」这个扩展点（S10 的「取消」只是归还预留，预留本身不是真做的事）。
//
// 这份文件和任何编程语言、框架、存储都无关。它只说三件事：
//   1. 业务要填什么（S11 的校验规则表、S10 的参与方协议）；
//   2. 框架按什么固定流程走；
//   3. 无论业务怎么填、落地时怎么选、进程什么时候没了，哪些话必须一直成立。
// 检查器会把所有可能的执行顺序都走一遍，找出让规则不成立的那一条。
//
// 怎么跑见同目录 README.md 和 X06-prepare-then-commit.md。

module ValidateThenCommit {

  // ═══════════ 业务填的：校验规则表（扩展点） ═══════════

  // 一条规则只有名字和「会不会拒绝」两件事——不写规则具体怎么算，
  // 用非确定选择表达「它可能通过、也可能不通过」，就像 X05 的 StepDecl.canFail。
  type RuleDecl = { name: str, mayFail: bool }
  const RULES: List[RuleDecl]

  // ═══════════ 落地时要定的事（不属于构形本身，但必须有人定） ═══════════

  // 草稿放哪、读的人能不能在校验通过之前看到它：
  //   "draft-only"          草稿只在框架自己的区域，校验通过并提交之前读的人看不到
  //   "shared-unvalidated"  草稿和线上数据放一处，校验通过之前就可能被读到（坏做法）
  const JOURNAL: str

  // 进程中途没了；最多考虑几次。
  const CRASHES: int

  // 同时有几个人各自准备新版本（落地要定的事之一：多个参与者同时来）。
  const PREPARERS: Set[int]

  // 提交时发现版本已经变了（别人先切换了）怎么办：
  //   "reject-stale"     直接拒绝，返回「已过期」，不覆盖
  //   "revalidate-retry" 基于最新版本重新校验，再试
  //   "none"             不检查版本，直接覆盖（坏做法）
  const OVERWRITE_GUARD: str

  // 切换是不是一步完成：
  //   "atomic"    值和版本号在同一步一起换上去
  //   "two-step"  先换值、再换版本号，中间有一个读的人可能看到「半新半旧」的窗口（坏做法）
  const SWITCH_STYLE: str

  // 提交时要不要用最新状态重新跑一遍校验，而不是直接信任之前「只校验」时的结果：
  //   false（好）提交前重新校验一遍；true（坏）直接信任旧结果，哪怕世界已经变了
  const SKIP_REVALIDATE_AT_COMMIT: bool

  // 提交后通知有没有放在提交点之后：
  //   false（好）提交成功之后才通知；true（坏）校验通过就通知，提交还没真正生效
  const NOTIFY_BEFORE_COMMIT: bool

  // 丢弃草稿时，有没有把已经暴露出去的内容（见 JOURNAL）一并清掉：
  //   true（好）丢弃时清掉；false（坏）丢弃后残留
  const CLEANUP_ON_DISCARD: bool

  // 一个坏做法的开关：校验函数本身越权直接改了线上数据（R1 要求校验不得有外部可见效果）
  const VALIDATE_TOUCHES_LIVE: bool

  // ═══════════ 对扩展点的假设 ═══════════
  // 框架要求：
  //   · 校验规则是纯检查，只看草稿，不产生外部可见效果（VALIDATE_TOUCHES_LIVE 就是用来
  //     检验「万一有人违反这条」会怎样的开关，不是扩展点本身允许的行为）；
  //   · 规则函数可以被多次调用（预览一次、提交前再来一次），结果只取决于当时的草稿内容，
  //     这里用「每次调用都重新非确定选一次」来模拟「世界可能已经变了」。

  // ═══════════ 状态 ═══════════

  // 每个准备者（preparer）自己的进度。
  //   "idle"       还没开始准备
  //   "preparing"  正在草稿上改
  //   "validated"  校验通过，还没提交
  //   "stale"      提交时发现版本已变，被拒绝
  //   "discarded"  校验没通过，或者提交时重新校验没通过，草稿已丢弃
  //   "committed"  已经生效
  type Prep = { mode: str, draft: int, baseVersion: int }

  // 框架做的事的流水，用来给规则当证据看。
  type Event = { kind: str, who: int, baseVersion: int, priorVersion: int }

  type State = {
    live: { value: int, version: int },   // 线上生效的状态
    preps: int -> Prep,
    exposed: Set[int],      // 哪些准备者的草稿内容眼下能被外面读到（只有 shared-unvalidated 才会非空）
    notified: Set[int],
    switching: bool,        // 正在两步切换的中途（只有 SWITCH_STYLE = "two-step" 才会用到）
    switchWho: int,
    history: List[{ value: int, version: int }],  // 线上状态经历过的每一个「真实存在过」的快照
    log: List[Event],
    crashesLeft: int,
  }

  var s: State

  // ═══════════ 小工具 ═══════════

  pure val anyMayFail = RULES.indices().exists(i => RULES[i].mayFail)
  pure val ruleOutcomes: Set[str] = if (anyMayFail) Set("pass", "fail") else Set("pass")
  pure val VALUES = Set(0, 1, 2)

  // 规则表自己合不合规，启动时就能查：至少有一条规则，名字不重复。
  pure val wellFormed = and {
    RULES.length() > 0,
    RULES.indices().forall(i => RULES.indices().forall(j => i != j implies RULES[i].name != RULES[j].name)),
  }

  // ═══════════ 框架：固定的流程 ═══════════

  pure val idlePrep: Prep = { mode: "idle", draft: 0, baseVersion: 0 }

  action init = s' = {
    live: { value: 0, version: 0 },
    preps: PREPARERS.mapBy(_ => idlePrep),
    exposed: Set(),
    notified: Set(),
    switching: false,
    switchWho: -1,
    history: [{ value: 0, version: 0 }],
    log: [],
    crashesLeft: CRASHES,
  }

  // 开始准备：拿一份线上状态的副本，业务只在副本（草稿）上改。
  action begin = {
    nondet p = PREPARERS.oneOf()
    all {
      s.preps.get(p).mode == "idle",
      s' = { ...s, preps: s.preps.set(p, { mode: "preparing", draft: s.live.value, baseVersion: s.live.version }) },
    }
  }

  // 业务在草稿上改值。只有落地选了 shared-unvalidated，这一步才会把草稿暴露出去。
  action edit = {
    nondet p = PREPARERS.oneOf()
    nondet v = VALUES.oneOf()
    val pr = s.preps.get(p)
    all {
      pr.mode == "preparing",
      s' = { ...s, preps: s.preps.set(p, { ...pr, draft: v }),
             exposed: if (JOURNAL == "shared-unvalidated") s.exposed.union(Set(p)) else s.exposed },
    }
  }

  // 对整个草稿做一遍整体校验，不过就丢弃（也是「放弃」的唯一路径，不需要任何取消动作）。
  action validate = {
    nondet p = PREPARERS.oneOf()
    nondet outcome = ruleOutcomes.oneOf()
    val pr = s.preps.get(p)
    all {
      pr.mode == "preparing",
      s' = if (outcome == "pass")
             { ...s, preps: s.preps.set(p, { ...pr, mode: "validated" }),
               // 坏做法：校验函数本身越权直接写了线上状态
               live: if (VALIDATE_TOUCHES_LIVE) { ...s.live, value: pr.draft } else s.live }
           else
             { ...s, preps: s.preps.set(p, { ...pr, mode: "discarded" }),
               exposed: if (CLEANUP_ON_DISCARD) s.exposed.exclude(Set(p)) else s.exposed },
    }
  }

  // 提交：先比对基线版本，再（视落地选择）重新校验一遍，最后切换。
  // ghost 是一个「真相」：如果此刻重新校验，结果会是什么——用来戳穿「提交时信任旧结果」的坏做法。
  pure def doCommit(st: State, p: int, ghost: str): State = {
    pure val pr = st.preps.get(p)
    pure val stale = pr.baseVersion != st.live.version
    pure val bypassed = SKIP_REVALIDATE_AT_COMMIT and ghost == "fail"
    pure val baseLog = if (bypassed)
      st.log.append({ kind: "commitGhostBypassedFailure", who: p, baseVersion: pr.baseVersion, priorVersion: st.live.version })
    else st.log
    pure val newLiveAtomic = { value: pr.draft, version: st.live.version + 1 }
    if (stale and OVERWRITE_GUARD == "reject-stale")
      { ...st, preps: st.preps.set(p, { ...pr, mode: "stale" }),
        log: st.log.append({ kind: "commitStale", who: p, baseVersion: pr.baseVersion, priorVersion: st.live.version }) }
    else if (stale and OVERWRITE_GUARD == "revalidate-retry")
      { ...st, preps: st.preps.set(p, { ...pr, mode: "preparing", baseVersion: st.live.version }),
        log: st.log.append({ kind: "retryStale", who: p, baseVersion: pr.baseVersion, priorVersion: st.live.version }) }
    else if (not(SKIP_REVALIDATE_AT_COMMIT) and ghost == "fail")
      // 提交前重新校验，这次没过：丢弃草稿，线上状态不受影响
      { ...st, preps: st.preps.set(p, { ...pr, mode: "discarded" }),
        exposed: if (CLEANUP_ON_DISCARD) st.exposed.exclude(Set(p)) else st.exposed,
        log: st.log.append({ kind: "commitRevalidateFail", who: p, baseVersion: pr.baseVersion, priorVersion: st.live.version }) }
    else if (SWITCH_STYLE == "atomic")
      // 好做法：值和版本号一步换上去，读的人不会看到一半
      { ...st, live: newLiveAtomic, history: st.history.append(newLiveAtomic),
        preps: st.preps.set(p, { ...pr, mode: "committed" }),
        log: baseLog.append({ kind: "commitOk", who: p, baseVersion: pr.baseVersion, priorVersion: st.live.version }) }
    else
      // 坏做法：先换值，版本号留到下一步 finishSwitch 才换——这中间就是半生效的窗口
      { ...st, live: { ...st.live, value: pr.draft }, switching: true, switchWho: p,
        log: baseLog.append({ kind: "commitStep1", who: p, baseVersion: pr.baseVersion, priorVersion: st.live.version }) }
  }

  action commit = {
    nondet p = PREPARERS.oneOf()
    nondet ghost = ruleOutcomes.oneOf()
    all {
      not(s.switching),
      s.preps.get(p).mode == "validated",
      s' = doCommit(s, p, ghost),
    }
  }

  // 两步切换的第二步：把版本号补上。只有 SWITCH_STYLE = "two-step" 才会走到这里。
  action finishSwitch = {
    val p = s.switchWho
    val pr = s.preps.get(p)
    val newLive = { value: s.live.value, version: s.live.version + 1 }
    all {
      s.switching,
      s' = { ...s, live: newLive, switching: false, switchWho: -1, history: s.history.append(newLive),
             preps: s.preps.set(p, { ...pr, mode: "committed" }),
             log: s.log.append({ kind: "commitOk", who: p, baseVersion: pr.baseVersion, priorVersion: s.live.version }) },
    }
  }

  // 提交后通知：按落地选择，要么只能在真正生效之后调，要么（坏做法）校验通过就能调。
  action notify = {
    nondet p = PREPARERS.oneOf()
    val pr = s.preps.get(p)
    all {
      if (NOTIFY_BEFORE_COMMIT) pr.mode == "validated" else pr.mode == "committed",
      not(s.notified.contains(p)),
      s' = { ...s, notified: s.notified.union(Set(p)) },
    }
  }

  // 进程在切换中途没了：没人能把 finishSwitch 补上，线上状态就一直半生效地卡住。
  action crash = all {
    s.crashesLeft > 0,
    s.switching,
    s' = { ...s, crashesLeft: s.crashesLeft - 1,
           log: s.log.append({ kind: "crash", who: s.switchWho, baseVersion: -1, priorVersion: -1 }) },
  }

  action step = any {
    begin, edit, validate, commit, finishSwitch, notify, crash,
    all { true, s' = s },
  }

  // ═══════════ 规则：必须一直成立的话 ═══════════

  /// 规则一：校验没通过的草稿，不能被外面读到（卡上没有，是落地时的硬要求）。
  val unvalidatedNeverExposed = s.exposed.forall(p => s.preps.get(p).mode != "preparing")

  /// 规则二：线上状态任何时候都必须是「历史上真实存在过」的一整份快照，不能是半新半旧的拼凑
  /// （对应 S11 的 R1「校验不得有外部可见效果」和 R4「一步切换，读者要么全旧要么全新」）。
  val liveIsAlwaysConsistentSnapshot =
    s.history.indices().exists(i => s.history[i].value == s.live.value and s.history[i].version == s.live.version)

  /// 规则三：真正生效的那一刻，必须是对着最新版本生效的，不能悄悄盖掉别人已经提交的结果（对应 R10）。
  val commitAgainstLatestVersion = s.log.indices().forall(i =>
    (s.log[i].kind == "commitOk" or s.log[i].kind == "commitStep1") implies s.log[i].baseVersion == s.log[i].priorVersion)

  /// 规则四：提交不得信任「只校验」阶段的旧结果；真要生效时发现其实不该过，就不能硬闯（对应 R2、R9）。
  val commitNeverBypassesFailedRecheck = not(s.log.indices().exists(i => s.log[i].kind == "commitGhostBypassedFailure"))

  /// 规则五：通知只能在真正生效之后发（对应 R5）。
  val notifyOnlyAfterCommit = s.notified.forall(p => s.preps.get(p).mode == "committed")

  /// 规则六：丢弃草稿时，之前暴露出去的内容要一并清掉，不能留痕迹（对应 R6）。
  val discardClearsExposure = PREPARERS.forall(p => s.preps.get(p).mode == "discarded" implies not(s.exposed.contains(p)))

  val allRules = and {
    unvalidatedNeverExposed, liveIsAlwaysConsistentSnapshot, commitAgainstLatestVersion,
    commitNeverBypassesFailedRecheck, notifyOnlyAfterCommit, discardClearsExposure,
  }

  // ═══════════ 探针：用来问「只测过一个人准备、没测过几个人同时准备，能不能放心」 ═══════════

  /// 准备者想假设：「我校验通过了，提交就一定会成功，不会因为版本变了被打回。」
  /// 只有一个人在准备时这条成立；一旦有人并发地准备新版本，就不成立了。
  val probeNeverGoesStale = not(PREPARERS.exists(p => s.preps.get(p).mode == "stale"))
}

// ───────────── 几张具体的规则表：批量改价 ─────────────

module PriceRules {
  pure val goodRules = [
    { name: "毛利达标", mayFail: true },
    { name: "活动不冲突", mayFail: false },
  ]
  // 一条规则都没有：不该让这样的定义通过
  pure val emptyRules: List[{ name: str, mayFail: bool }] = []
  // 同一条规则登记了两次
  pure val dupRules = [
    { name: "毛利达标", mayFail: true },
    { name: "毛利达标", mayFail: false },
  ]
}

// ───────────── 几种落地方式，各查一遍 ─────────────

// 甲：推荐的落地——草稿不暴露、原子切换、拒绝过期提交、提交前重新校验、提交后才通知、丢弃即清干净。
module S11_good {
  import PriceRules.*
  import ValidateThenCommit(RULES = goodRules, JOURNAL = "draft-only", CRASHES = 1, PREPARERS = Set(0, 1),
    OVERWRITE_GUARD = "reject-stale", SWITCH_STYLE = "atomic", SKIP_REVALIDATE_AT_COMMIT = false,
    NOTIFY_BEFORE_COMMIT = false, CLEANUP_ON_DISCARD = true, VALIDATE_TOUCHES_LIVE = false).*
}
// 乙：只有一个人准备，不会碰到并发，用来和甲对照「假设我不会变成 stale」这条探针。
module S11_single_preparer {
  import PriceRules.*
  import ValidateThenCommit(RULES = goodRules, JOURNAL = "draft-only", CRASHES = 1, PREPARERS = Set(0),
    OVERWRITE_GUARD = "reject-stale", SWITCH_STYLE = "atomic", SKIP_REVALIDATE_AT_COMMIT = false,
    NOTIFY_BEFORE_COMMIT = false, CLEANUP_ON_DISCARD = true, VALIDATE_TOUCHES_LIVE = false).*
}
// 丙：坏做法——草稿和线上数据放一处，校验通过之前就可能被读到。
module S11_shared_unvalidated {
  import PriceRules.*
  import ValidateThenCommit(RULES = goodRules, JOURNAL = "shared-unvalidated", CRASHES = 0, PREPARERS = Set(0, 1),
    OVERWRITE_GUARD = "reject-stale", SWITCH_STYLE = "atomic", SKIP_REVALIDATE_AT_COMMIT = false,
    NOTIFY_BEFORE_COMMIT = false, CLEANUP_ON_DISCARD = true, VALIDATE_TOUCHES_LIVE = false).*
}
// 丁：坏做法——校验函数自己越权直接写了线上状态。
module S11_validate_touches_live {
  import PriceRules.*
  import ValidateThenCommit(RULES = goodRules, JOURNAL = "draft-only", CRASHES = 0, PREPARERS = Set(0, 1),
    OVERWRITE_GUARD = "reject-stale", SWITCH_STYLE = "atomic", SKIP_REVALIDATE_AT_COMMIT = false,
    NOTIFY_BEFORE_COMMIT = false, CLEANUP_ON_DISCARD = true, VALIDATE_TOUCHES_LIVE = true).*
}
// 戊：坏做法——切换分两步做，中间有半新半旧的窗口。
module S11_two_step_switch {
  import PriceRules.*
  import ValidateThenCommit(RULES = goodRules, JOURNAL = "draft-only", CRASHES = 1, PREPARERS = Set(0, 1),
    OVERWRITE_GUARD = "reject-stale", SWITCH_STYLE = "two-step", SKIP_REVALIDATE_AT_COMMIT = false,
    NOTIFY_BEFORE_COMMIT = false, CLEANUP_ON_DISCARD = true, VALIDATE_TOUCHES_LIVE = false).*
}
// 己：坏做法——提交时不比对版本号，后提交的悄悄盖掉先提交的。
module S11_overwrite_none {
  import PriceRules.*
  import ValidateThenCommit(RULES = goodRules, JOURNAL = "draft-only", CRASHES = 0, PREPARERS = Set(0, 1),
    OVERWRITE_GUARD = "none", SWITCH_STYLE = "atomic", SKIP_REVALIDATE_AT_COMMIT = false,
    NOTIFY_BEFORE_COMMIT = false, CLEANUP_ON_DISCARD = true, VALIDATE_TOUCHES_LIVE = false).*
}
// 庚：好做法的另一种——发现过期不是直接拒绝，而是基于最新版本重新校验再试。
module S11_overwrite_retry {
  import PriceRules.*
  import ValidateThenCommit(RULES = goodRules, JOURNAL = "draft-only", CRASHES = 0, PREPARERS = Set(0, 1),
    OVERWRITE_GUARD = "revalidate-retry", SWITCH_STYLE = "atomic", SKIP_REVALIDATE_AT_COMMIT = false,
    NOTIFY_BEFORE_COMMIT = false, CLEANUP_ON_DISCARD = true, VALIDATE_TOUCHES_LIVE = false).*
}
// 辛：坏做法——提交时不重新校验，直接信任「只校验」阶段的旧结果。
module S11_skip_revalidate {
  import PriceRules.*
  import ValidateThenCommit(RULES = goodRules, JOURNAL = "draft-only", CRASHES = 0, PREPARERS = Set(0, 1),
    OVERWRITE_GUARD = "reject-stale", SWITCH_STYLE = "atomic", SKIP_REVALIDATE_AT_COMMIT = true,
    NOTIFY_BEFORE_COMMIT = false, CLEANUP_ON_DISCARD = true, VALIDATE_TOUCHES_LIVE = false).*
}
// 壬：坏做法——校验通过就通知下游，这时候还没真正生效。
module S11_notify_before_commit {
  import PriceRules.*
  import ValidateThenCommit(RULES = goodRules, JOURNAL = "draft-only", CRASHES = 0, PREPARERS = Set(0, 1),
    OVERWRITE_GUARD = "reject-stale", SWITCH_STYLE = "atomic", SKIP_REVALIDATE_AT_COMMIT = false,
    NOTIFY_BEFORE_COMMIT = true, CLEANUP_ON_DISCARD = true, VALIDATE_TOUCHES_LIVE = false).*
}
// 癸：坏做法——草稿暴露出去之后被丢弃，但暴露的痕迹没清掉。
module S11_no_cleanup_on_discard {
  import PriceRules.*
  import ValidateThenCommit(RULES = goodRules, JOURNAL = "shared-unvalidated", CRASHES = 0, PREPARERS = Set(0, 1),
    OVERWRITE_GUARD = "reject-stale", SWITCH_STYLE = "atomic", SKIP_REVALIDATE_AT_COMMIT = false,
    NOTIFY_BEFORE_COMMIT = false, CLEANUP_ON_DISCARD = false, VALIDATE_TOUCHES_LIVE = false).*
}
// 子：规则表写错了——一条规则都没有。
module S11_empty_rules {
  import PriceRules.*
  import ValidateThenCommit(RULES = emptyRules, JOURNAL = "draft-only", CRASHES = 0, PREPARERS = Set(0, 1),
    OVERWRITE_GUARD = "reject-stale", SWITCH_STYLE = "atomic", SKIP_REVALIDATE_AT_COMMIT = false,
    NOTIFY_BEFORE_COMMIT = false, CLEANUP_ON_DISCARD = true, VALIDATE_TOUCHES_LIVE = false).*
}
// 丑：规则表写错了——同一条规则登记了两次。
module S11_dup_rules {
  import PriceRules.*
  import ValidateThenCommit(RULES = dupRules, JOURNAL = "draft-only", CRASHES = 0, PREPARERS = Set(0, 1),
    OVERWRITE_GUARD = "reject-stale", SWITCH_STYLE = "atomic", SKIP_REVALIDATE_AT_COMMIT = false,
    NOTIFY_BEFORE_COMMIT = false, CLEANUP_ON_DISCARD = true, VALIDATE_TOUCHES_LIVE = false).*
}

// ═════════════════════════════════════════════════════════════════════════════
// 变体 S10：三段式协商
//
// 一件事牵涉多个互相独立的参与方（库存、优惠券、额度）：先逐个问「行不行」，
// 全都行才逐个「做」；有一个不行，就对排在它之前、已经答应的各方逐个「取消」。
// 和 S11 的区别：S11 只有一个所有者、失败只丢一份副本；S10 有多方，失败时要通知
// 已经同意的各方把预留还回去。
// ═════════════════════════════════════════════════════════════════════════════

module ThreePhaseNegotiation {

  // ═══════════ 业务填的：参与方登记表（扩展点） ═══════════

  // 全部参与方，以及「问」的固定顺序（取消也按这个顺序，只取排在拒绝者之前的）。
  const PARTIES: Set[int]
  const ORDER: List[int]

  // 哪些参与方可能会拒绝——不写拒绝的具体理由，用非确定选择表达「它可能说不行」。
  const REJECT_CAPABLE: Set[int]

  // ═══════════ 落地时要定的事 ═══════════

  // 「全都同意了」这个决定何时落盘：
  //   "disk-before-notify"  决定的同时就落盘，然后才去通知各方「做」（好做法）
  //   "disk-after-notify"   先通知第一个参与方「做」，等它真正做完才补记这个决定（坏做法）
  //   "memory"              这个决定只记在内存里，从不落盘（坏做法）
  const DECISION_JOURNAL: str

  // 进程中途没了；最多考虑几次。
  const CRASHES: int

  // 探针开关：「做」这一步会不会失败（框架假设它不会；这里打开它看看后果）。
  const CONFIRM_MAY_FAIL: bool

  // 坏做法开关：「问」阶段预留的东西，取消时并没有真的还回去（残留）。
  const BAD_TRY_IRREVERSIBLE: bool

  // 坏做法开关：取消时把拒绝者自己也发了一份取消（拒绝者本不该收到取消，它自己负责清理）。
  const CANCEL_INCLUDES_REJECTER: bool

  // ═══════════ 对扩展点的假设 ═══════════
  // 框架要求：「问」除了做预留之外没有别的外部可见效果；「做」不得失败（CONFIRM_MAY_FAIL 这个
  // 开关就是用来验证「万一有人违反这条假设」会怎样，不是说框架允许它失败）；参与方之间互不知晓，
  // 各自只看得到自己的预留和自己的三个函数。

  // ═══════════ 状态 ═══════════

  // 每个参与方的进度："notAsked" "reserved" "confirmed" "cancelled" "rejected"
  type Event = { kind: str, who: int }

  type State = {
    partyMode: int -> str,
    phase: str,          // "trying" | "agreed" | "confirming" | "cancelling" | "done-ok" | "done-cancel"
    pos: int,             // 问到 ORDER 的第几个（也是拒绝者的位置）
    cpos: int,            // 确认到第几个
    canPos: int,          // 取消到第几个
    decisionJournaled: bool,
    reserved: Set[int],   // 外面真实占着预留的参与方
    crashesLeft: int,
    log: List[Event],
  }

  var s: State

  // 取消要做到第几个为止：正常做法只取消排在拒绝者之前的；坏做法（CANCEL_INCLUDES_REJECTER）
  // 连拒绝者自己也发一份取消。
  pure def cancelEndOf(pos: int): int = if (CANCEL_INCLUDES_REJECTER) pos + 1 else pos

  // 越界时给个安全的占位值——只在动作的守卫本来就不成立时才会用到，不影响结果。
  pure def safeIdx(xs: List[int], i: int): int = if (i >= 0 and i < xs.length()) xs[i] else 0

  pure val wellFormed = and {
    ORDER.length() == PARTIES.size(),
    ORDER.indices().forall(i => PARTIES.contains(ORDER[i])),
    ORDER.indices().forall(i => ORDER.indices().forall(j => i != j implies ORDER[i] != ORDER[j])),
    REJECT_CAPABLE.subseteq(PARTIES),
  }

  // ═══════════ 框架：固定的流程 ═══════════

  action init = s' = {
    partyMode: PARTIES.mapBy(_ => "notAsked"),
    phase: "trying", pos: 0, cpos: 0, canPos: 0,
    decisionJournaled: false, reserved: Set(), crashesLeft: CRASHES, log: [],
  }

  // 逐个问「行不行」：只做预留，可以拒绝。
  action tryOne = {
    val party = safeIdx(ORDER, s.pos)
    nondet reject = (if (REJECT_CAPABLE.contains(party)) Set(true, false) else Set(false)).oneOf()
    all {
      s.phase == "trying", s.pos < ORDER.length(),
      s' = if (reject)
             { ...s, partyMode: s.partyMode.set(party, "rejected"), phase: "cancelling", canPos: 0 }
           else {
             val reserved2 = s.reserved.union(Set(party))
             val pos2 = s.pos + 1
             { ...s, partyMode: s.partyMode.set(party, "reserved"), reserved: reserved2, pos: pos2,
               phase: if (pos2 == ORDER.length()) "agreed" else "trying" }
           },
    }
  }

  // 全体通过，进入提交点：决定「要做了」，按落地选择决定这一刻要不要落盘。
  action decide = all {
    s.phase == "agreed",
    s' = { ...s, phase: "confirming", cpos: 0,
           decisionJournaled: DECISION_JOURNAL == "disk-before-notify" },
  }

  // 逐个调「做」，正常不该失败；CONFIRM_MAY_FAIL 打开时用来看「万一它失败了」的后果。
  action confirmOne = {
    val party = safeIdx(ORDER, s.cpos)
    nondet fails = (if (CONFIRM_MAY_FAIL) Set(true, false) else Set(false)).oneOf()
    all {
      s.phase == "confirming", s.cpos < ORDER.length(),
      s' = if (fails)
             // 「做」失败了：框架没有为这一步准备任何退路。排在前面的已经真的生效，
             // 排在这一个和后面的永远不会生效，而且没有「取消」能把前面的人退回去——
             // 这就卡成了一个既不是「全体同意」也不是「全体取消」的终态。
             { ...s, phase: "done-broken", log: s.log.append({ kind: "confirmFail", who: party }) }
           else {
             val cpos2 = s.cpos + 1
             val journaled2 = s.decisionJournaled or (DECISION_JOURNAL == "disk-after-notify")
             { ...s, partyMode: s.partyMode.set(party, "confirmed"), reserved: s.reserved.exclude(Set(party)),
               cpos: cpos2, decisionJournaled: journaled2,
               phase: if (cpos2 == ORDER.length()) "done-ok" else "confirming" }
           },
    }
  }

  // 对排在拒绝者之前、已经答应的各方逐个取消，归还预留。
  action cancelOne = {
    val party = safeIdx(ORDER, s.canPos)
    val end = cancelEndOf(s.pos)
    all {
      s.phase == "cancelling", s.canPos < end,
      s' = {
        ...s,
        partyMode: s.partyMode.set(party, "cancelled"),
        reserved: if (BAD_TRY_IRREVERSIBLE) s.reserved else s.reserved.exclude(Set(party)),
        canPos: s.canPos + 1,
        phase: if (s.canPos + 1 == end) "done-cancel" else "cancelling",
      },
    }
  }

  // 进程在「全都同意」和「通知各方真做」之间（或确认过程中）没了。
  // 决定有没有落盘，决定了回来之后是接着做，还是把这件事忘得干干净净。
  action crash = all {
    s.crashesLeft > 0, s.phase == "confirming",
    s' = if (s.decisionJournaled)
           { ...s, crashesLeft: s.crashesLeft - 1, log: s.log.append({ kind: "crash", who: -1 }) }
         else
           { ...s, crashesLeft: s.crashesLeft - 1, phase: "trying", pos: 0, cpos: 0,
             log: s.log.append({ kind: "crash", who: -1 }) },
  }

  action step = any {
    tryOne, decide, confirmOne, cancelOne, crash,
    all { true, s' = s },
  }

  // ═══════════ 规则：必须一直成立的话 ═══════════

  /// 规则一：框架一旦从头问起（phase 回到 "trying" 且 pos 为 0），各参与方必须也都还没被问过。
  /// 如果进程把「已经决定要做」这件事忘了、从头问起，但各方其实已经被问过甚至已经预留，
  /// 框架和世界就对不上了（对应落地要求：决定要不要落盘、落在哪一刻；是 X06 从真实教训里补的
  /// 要求，S10 卡上没有）。
  val consistentAfterCrash =
    (s.phase == "trying" and s.pos == 0) implies PARTIES.forall(p => s.partyMode.get(p) == "notAsked")

  /// 规则二：取消只落在排在拒绝者之前、已经答应的各方身上；拒绝者自己的状态不被取消动作改写（对应 R3、R4）。
  val cancelScopeCorrect = (s.phase == "done-cancel") implies and {
    0.to(s.pos - 1).forall(i => s.partyMode.get(ORDER[i]) == "cancelled"),
    (s.pos + 1).to(ORDER.length() - 1).forall(i => s.partyMode.get(ORDER[i]) == "notAsked"),
    s.partyMode.get(ORDER[s.pos]) == "rejected",
  }

  /// 规则三：要么全体都确认，要么没有任何一个人确认，不会出现一半确认一半没有（对应 R9）。
  /// 「系统歇下来」不止看两个正常收场状态：done-broken 本身就是再没有任何动作能往前推进
  /// 的终态（见 confirmOne），一旦到达它，就说明真的出现过「一半确认、一半没确认」且无法挽回。
  val allOrNothing = and {
    (s.phase == "done-ok") implies ORDER.indices().forall(i => s.partyMode.get(ORDER[i]) == "confirmed"),
    (s.phase == "done-cancel") implies not(PARTIES.exists(p => s.partyMode.get(p) == "confirmed")),
    not(s.phase == "done-broken"),
  }

  /// 规则四：协商一旦结束（不管哪种结局），外面不再有任何参与方占着预留（对应 R1、R6）。
  /// done-broken 也要算在内：卡在半成品状态，还占着预留的人也永远不会被还。
  val noResidueAtEnd =
    (s.phase == "done-ok" or s.phase == "done-cancel" or s.phase == "done-broken") implies (s.reserved == Set())

  /// 探针：「『做』这一步不会失败」是框架对扩展点的假设，不是规则本身。
  /// 这里不只看日志里有没有记一笔失败，而是看后果：允许它失败，会不会真的卡出一个
  /// 「排在前面的参与方已经真的生效（比如库存已经真扣了），排在后面的永远不会生效
  /// （比如优惠券没核销）」的局面——这才是允许失败要付出的代价。
  val probeConfirmNeverFails = not(
    s.phase == "done-broken" and
    ORDER.indices().exists(i => s.partyMode.get(ORDER[i]) == "confirmed") and
    ORDER.indices().exists(i => s.partyMode.get(ORDER[i]) == "reserved")
  )

  val allRules = and { consistentAfterCrash, cancelScopeCorrect, allOrNothing, noResidueAtEnd }
}

// ───────────── 几张具体的登记表：下单要库存、优惠券、额度三方都同意 ─────────────

module PartyTables {
  pure val order3 = [0, 1, 2]           // 库存 0、优惠券 1、额度 2，固定按这个顺序问
  pure val orderMissing = [0, 1]        // 写错了：PARTIES 里的 2 没出现在登记表里
  pure val orderDup = [0, 0, 2]         // 写错了：0 登记了两次
}

// ───────────── 几种落地方式，各查一遍 ─────────────

// 甲：推荐的落地——决定的同时落盘，额度方（2）可能拒绝。
module S10_good {
  import PartyTables.*
  import ThreePhaseNegotiation(PARTIES = Set(0, 1, 2), ORDER = order3, REJECT_CAPABLE = Set(2),
    DECISION_JOURNAL = "disk-before-notify", CRASHES = 1, CONFIRM_MAY_FAIL = false,
    BAD_TRY_IRREVERSIBLE = false, CANCEL_INCLUDES_REJECTER = false).*
}
// 乙：坏做法——「全都同意了」这个决定只记在内存里，进程没了就彻底忘记。
module S10_memory_journal {
  import PartyTables.*
  import ThreePhaseNegotiation(PARTIES = Set(0, 1, 2), ORDER = order3, REJECT_CAPABLE = Set(2),
    DECISION_JOURNAL = "memory", CRASHES = 1, CONFIRM_MAY_FAIL = false,
    BAD_TRY_IRREVERSIBLE = false, CANCEL_INCLUDES_REJECTER = false).*
}
// 丙：坏做法——决定落盘落得太晚，先通知第一个参与方做了，才补记决定。
module S10_late_journal {
  import PartyTables.*
  import ThreePhaseNegotiation(PARTIES = Set(0, 1, 2), ORDER = order3, REJECT_CAPABLE = Set(2),
    DECISION_JOURNAL = "disk-after-notify", CRASHES = 1, CONFIRM_MAY_FAIL = false,
    BAD_TRY_IRREVERSIBLE = false, CANCEL_INCLUDES_REJECTER = false).*
}
// 丁：坏做法——预留的东西收不回，取消也救不回来。
module S10_irreversible_try {
  import PartyTables.*
  import ThreePhaseNegotiation(PARTIES = Set(0, 1, 2), ORDER = order3, REJECT_CAPABLE = Set(2),
    DECISION_JOURNAL = "disk-before-notify", CRASHES = 0, CONFIRM_MAY_FAIL = false,
    BAD_TRY_IRREVERSIBLE = true, CANCEL_INCLUDES_REJECTER = false).*
}
// 戊：坏做法——取消时连拒绝者自己也发了一份取消，覆盖了它本该保留的「已拒绝」状态。
module S10_cancel_includes_rejecter {
  import PartyTables.*
  import ThreePhaseNegotiation(PARTIES = Set(0, 1, 2), ORDER = order3, REJECT_CAPABLE = Set(2),
    DECISION_JOURNAL = "disk-before-notify", CRASHES = 0, CONFIRM_MAY_FAIL = false,
    BAD_TRY_IRREVERSIBLE = false, CANCEL_INCLUDES_REJECTER = true).*
}
// 己：探针——如果放任「做」这一步会失败，会卡在什么状态。
module S10_confirm_may_fail {
  import PartyTables.*
  import ThreePhaseNegotiation(PARTIES = Set(0, 1, 2), ORDER = order3, REJECT_CAPABLE = Set(2),
    DECISION_JOURNAL = "disk-before-notify", CRASHES = 0, CONFIRM_MAY_FAIL = true,
    BAD_TRY_IRREVERSIBLE = false, CANCEL_INCLUDES_REJECTER = false).*
}
// 庚：登记表写错了——PARTIES 里的一个参与方没有出现在登记表里。
module S10_bad_order_missing {
  import PartyTables.*
  import ThreePhaseNegotiation(PARTIES = Set(0, 1, 2), ORDER = orderMissing, REJECT_CAPABLE = Set(2),
    DECISION_JOURNAL = "disk-before-notify", CRASHES = 0, CONFIRM_MAY_FAIL = false,
    BAD_TRY_IRREVERSIBLE = false, CANCEL_INCLUDES_REJECTER = false).*
}
// 辛：登记表写错了——同一个参与方登记了两次。
module S10_bad_order_dup {
  import PartyTables.*
  import ThreePhaseNegotiation(PARTIES = Set(0, 1, 2), ORDER = orderDup, REJECT_CAPABLE = Set(2),
    DECISION_JOURNAL = "disk-before-notify", CRASHES = 0, CONFIRM_MAY_FAIL = false,
    BAD_TRY_IRREVERSIBLE = false, CANCEL_INCLUDES_REJECTER = false).*
}

// ───────────── 检查清单：check.py 读这些行，逐条跑并和预期比对 ─────────────
// S11 校验后原子提交
// @check S11_good allRules ok
// @check S11_good wellFormed ok static
// @check S11_good probeNeverGoesStale violation
// @check S11_single_preparer probeNeverGoesStale ok
// @check S11_shared_unvalidated unvalidatedNeverExposed violation
// @check S11_validate_touches_live liveIsAlwaysConsistentSnapshot violation
// @check S11_two_step_switch liveIsAlwaysConsistentSnapshot violation
// @check S11_overwrite_none commitAgainstLatestVersion violation
// @check S11_overwrite_retry allRules ok
// @check S11_skip_revalidate commitNeverBypassesFailedRecheck violation
// @check S11_notify_before_commit notifyOnlyAfterCommit violation
// @check S11_no_cleanup_on_discard discardClearsExposure violation
// @check S11_empty_rules wellFormed violation static
// @check S11_dup_rules wellFormed violation static
// S10 三段式协商
// @check S10_good allRules ok
// @check S10_good wellFormed ok static
// @check S10_good allOrNothing ok
// @check S10_memory_journal consistentAfterCrash violation
// @check S10_memory_journal allOrNothing ok
// @check S10_late_journal consistentAfterCrash violation
// @check S10_late_journal allOrNothing ok
// @check S10_irreversible_try noResidueAtEnd violation
// @check S10_cancel_includes_rejecter cancelScopeCorrect violation
// @check S10_confirm_may_fail allOrNothing violation
// @check S10_confirm_may_fail probeConfirmNeverFails violation
// @check S10_bad_order_missing wellFormed violation static
// @check S10_bad_order_dup wellFormed violation static


