// -*- mode: Bluespec; -*-
// 构形 X07「重试与升级」的形式化描述。五个变体各一个模块：
//   OptimisticRetry   S13 乐观重试环（不加锁先做，撞车了整段重做，提交时比版本号）
//   EscalationLadder  S12 升级阶梯（轻的办法不行就换重的，逐级升级，最后收尾）
//   BackoffRetry      S44 退避重试（隔一会儿把同一件事原样再做一遍）
//   CircuitBreaker    S45 熔断与回退（一个下游连着失败就先不调，过一阵放试探）
//   DeadLetter        S46 死信转存（试到头还做不成，存起来，之后重投或放弃）
//
// 这份文件和任何编程语言、框架、存储都无关。规格卡的内核场景没有「进程会不会
// 重启」「状态记在哪」这些问题（内核进程不会中途消失），但业务系统里这些是
// 头等大事，而且是一次真实的支付系统试做里反复踩的坑，所以这里把它们当成
// 「落地时要定的事」显式建模，让检查器告诉我们每种选择的后果：
//   - S13：可重做的循环体里混进副作用，会不会重复发生；没有版本号比较会不会
//     丢更新；重试次数只记在内存里、进程重启后会不会形同虚设。
//   - S12：阶梯有没有一个明确的终局；引擎信不信某一级自己报的「已解决」；
//     升级能不能回头再升上去；级数记在哪里、重启后会不会把不可逆的一级重做一遍。
//
// 怎么跑见同目录 README.md。

module OptimisticRetry {

  // ───────────── 落地时要定的事 ─────────────

  // 重试上限。规格卡 R5：必须有上限，不允许「无限」。
  const MAX_RETRIES: int

  // 可重做的循环体里有没有混进对外的副作用（调渠道、发通知）。
  // 规格卡 R2 要求这类调用只能出现在提交之后；这里反过来建模「混进去了会怎样」。
  const SIDE_EFFECT_IN_BODY: bool

  // 提交时要不要比较版本号。假的话就是「直接覆盖」，两个人同时改会丢更新。
  const CHECK_VERSION_ON_COMMIT: bool

  // 已经试了第几次，这个计数要不要扛得住进程重启。
  // 假的话：进程一没,这次正在进行的尝试就被当成没试过,计数清零重来。
  const PERSIST_ATTEMPTS: bool

  // 进程中途没了，最多考虑几次。
  const CRASHES: int

  // ───────────── 状态 ─────────────

  // 一次具体的提交冲突或者商户通知，这里用两个参与者 A、B 表示「同时改同一条记录」
  // （比如两个终端同时给会员积分入账）。
  type ActorState = {
    status: str,          // "idle"（可以发起下一次尝试）| "computed"（算完,还没提交）| "committed" | "gaveup"
    localVersion: int,    // 读到的版本号
    localValue: int,      // 循环体算出来的新值(私有副本,还没写回)
    attempts: int,        // 已经试了几次（会被进程重启清零，取决于 PERSIST_ATTEMPTS）
    totalAttempts: int,   // 真实一共试了几次（不会被清零，只用来给检查器当裁判，不代表框架自己知道）
    notifies: int,        // 对外发生了几次副作用（这里抽象成"发了几次通知"）
  }

  type State = {
    a: ActorState,
    b: ActorState,
    value: int,       // 这条记录真实的值（比如积分余额）
    version: int,      // 这条记录的版本号，提交时用来判断有没有被别人改过
    crashesLeft: int,
  }

  var s: State

  // ───────────── 落地时要定的事：只看常量、不看运行状态的检查 ─────────────

  // 规格卡 R5：重试必须有上限，不能「无限」。这条启动时就能查。
  pure val wellFormed = MAX_RETRIES > 0

  // ───────────── 小工具 ─────────────

  pure def getActor(st: State, who: str): ActorState = if (who == "A") st.a else st.b
  pure def setActor(st: State, who: str, actor: ActorState): State =
    if (who == "A") { ...st, a: actor } else { ...st, b: actor }

  // ───────────── 框架：固定的流程 ─────────────

  action init = s' = {
    a: { status: "idle", localVersion: 0, localValue: 0, attempts: 0, totalAttempts: 0, notifies: 0 },
    b: { status: "idle", localVersion: 0, localValue: 0, attempts: 0, totalAttempts: 0, notifies: 0 },
    value: 0, version: 0, crashesLeft: CRASHES,
  }

  // 第 1 步：记下凭据，执行循环体（只读只算）。SIDE_EFFECT_IN_BODY 为真时，
  // 这里就已经对外发了一次通知——这正是规格卡 R2 禁止的事：循环体会被重做，
  // 混进去的副作用就会跟着重做的次数一起发生。
  action attempt = {
    nondet who = Set("A", "B").oneOf()
    val st = getActor(s, who)
    all {
      st.status == "idle",
      s' = setActor(s, who, { ...st,
             localVersion: s.version, localValue: s.value, status: "computed",
             notifies: if (SIDE_EFFECT_IN_BODY) st.notifies + 1 else st.notifies }),
    }
  }

  // 第 3、5 步：到校验点比版本号；没冲突就提交，冲突就放掉本轮重做（第 4 步）。
  // 好的设计里，对外的通知只在提交成功这一刻才发生一次。
  action commit = {
    nondet who = Set("A", "B").oneOf()
    val st = getActor(s, who)
    val ok = if (CHECK_VERSION_ON_COMMIT) st.localVersion == s.version else true
    all {
      st.status == "computed",
      s' = if (ok)
             setActor({ ...s, value: st.localValue + 1, version: s.version + 1 }, who,
                      { ...st, status: "committed",
                        notifies: if (SIDE_EFFECT_IN_BODY) st.notifies else st.notifies + 1 })
           else if (st.attempts + 1 >= MAX_RETRIES)
             // 第 6 步：到了上限，明确放弃（不是继续无限重试）。
             setActor(s, who, { ...st, status: "gaveup",
                      attempts: st.attempts + 1, totalAttempts: st.totalAttempts + 1 })
           else
             setActor(s, who, { ...st, status: "idle",
                      attempts: st.attempts + 1, totalAttempts: st.totalAttempts + 1 }),
    }
  }

  // 进程中途没了：正在进行、还没提交的这一轮全部作废，必须重新开始。
  // 「已经试了几次」这个计数扛不扛得住，取决于 PERSIST_ATTEMPTS。
  action crash = {
    nondet who = Set("A", "B").oneOf()
    val st = getActor(s, who)
    val wasWorking = st.status == "computed"
    val newAttempts = if (not(wasWorking)) st.attempts
                       else if (PERSIST_ATTEMPTS) st.attempts + 1
                       else 0
    val newTotal = if (wasWorking) st.totalAttempts + 1 else st.totalAttempts
    val newStatus =
      if (wasWorking and PERSIST_ATTEMPTS and st.attempts + 1 >= MAX_RETRIES) "gaveup" else "idle"
    all {
      s.crashesLeft > 0, st.status == "idle" or st.status == "computed",
      s' = setActor({ ...s, crashesLeft: s.crashesLeft - 1 }, who,
             { ...st, status: newStatus, attempts: newAttempts, totalAttempts: newTotal }),
    }
  }

  action step = any {
    attempt, commit, crash,
    all { (s.a.status == "committed" or s.a.status == "gaveup")
          and (s.b.status == "committed" or s.b.status == "gaveup"),
          s' = s },
  }

  // ───────────── 规则：必须一直成立的话 ─────────────

  /// 规则一：重做的段里混了副作用，提交成功后对外的副作用不会只发生一次
  /// （对应 S13 第 2 节「业务这边」循环体不得有副作用的要求）。
  val committedEffectOnce =
    (s.a.status == "committed" implies s.a.notifies == 1) and
    (s.b.status == "committed" implies s.b.notifies == 1)

  /// 规则二：真实一共试的次数不会超过声明的上限（对应 R5）。
  /// 这条专门用来戳穿「计数只在内存里」的坑：计数被进程重启清零之后，
  /// 框架自己以为还没到上限，但其实已经试过的次数早就超了。
  val retryLimitEffective = s.a.totalAttempts <= MAX_RETRIES and s.b.totalAttempts <= MAX_RETRIES

  /// 规则三：两个参与者都提交成功时，两次增加都要算数，不能有一次被覆盖丢掉
  /// （迁移里加的要求：规格卡的内核场景没有「两个人」，业务系统里这是头等大事）。
  val noLostUpdate = (s.a.status == "committed" and s.b.status == "committed") implies (s.value == 2)

  val allRules = and { committedEffectOnce, retryLimitEffective, noLostUpdate }
}

// ═════════════════════════════════════════════════════════════════════════════
// 几种落地方式，各查一遍：会员积分同时被两个终端增加
// ═════════════════════════════════════════════════════════════════════════════

// 好的落地：版本号比较、副作用放在提交之后、重试次数扛得住重启。
module S13_ok {
  import OptimisticRetry(MAX_RETRIES = 2, SIDE_EFFECT_IN_BODY = false,
    CHECK_VERSION_ON_COMMIT = true, PERSIST_ATTEMPTS = true, CRASHES = 1).*
}
// 坏的落地：可重做的循环体里混进了对外发通知的调用。
module S13_bad_side_effect_in_body {
  import OptimisticRetry(MAX_RETRIES = 2, SIDE_EFFECT_IN_BODY = true,
    CHECK_VERSION_ON_COMMIT = true, PERSIST_ATTEMPTS = true, CRASHES = 0).*
}
// 坏的落地：提交时不比较版本号，直接覆盖，两个人同时改会丢更新。
module S13_bad_no_version_check {
  import OptimisticRetry(MAX_RETRIES = 2, SIDE_EFFECT_IN_BODY = false,
    CHECK_VERSION_ON_COMMIT = false, PERSIST_ATTEMPTS = true, CRASHES = 0).*
}
// 坏的落地：重试次数只放内存里，进程重启后清零，次数上限形同虚设。
module S13_bad_attempts_not_persisted {
  import OptimisticRetry(MAX_RETRIES = 1, SIDE_EFFECT_IN_BODY = false,
    CHECK_VERSION_ON_COMMIT = true, PERSIST_ATTEMPTS = false, CRASHES = 2).*
}
// 坏的表：重试上限写成了 0（没有上限这个说法，等于一冲突就立刻放弃，也等于没给上限）。
module S13_bad_zero_retries {
  import OptimisticRetry(MAX_RETRIES = 0, SIDE_EFFECT_IN_BODY = false,
    CHECK_VERSION_ON_COMMIT = true, PERSIST_ATTEMPTS = true, CRASHES = 0).*
}

// ═════════════════════════════════════════════════════════════════════════════
// 变体 S12：升级阶梯
//
// 处理故障的手段按代价由轻到重排成阶梯。框架从最轻的一级试起，每级之后重新
// 检查目标是否达成，没达成才升一级；最后一级是明确的终局动作。
// ═════════════════════════════════════════════════════════════════════════════

module EscalationLadder {

  // ───────────── 业务填的：阶梯（扩展点） ─────────────

  // 每一级：叫什么、代价多大、是不是不可逆、不可逆时需要调用方声明哪个约束位、
  // 是不是终局（必须且只能是列表最后一级）。
  type RungDecl = {
    name: str,
    cost: int,
    irreversible: bool,
    requiresCap: str,     // "" 表示不需要任何约束位就能用
    isTerminal: bool,
  }

  const RUNGS: List[RungDecl]

  // 调用方声明自己允许走到哪些手段（约束位的集合）。
  const CALLER_CAPS: Set[str]

  // ───────────── 落地时要定的事 ─────────────

  // 引擎信不信某一级自己报的「已解决」，还是始终以独立的目标检查为准（R4）。
  const TRUST_SELF_REPORT: bool

  // 进入某一级之前，要不要真的检查调用方有没有对应的约束位（R8）。
  const CHECK_ADMISSION: bool

  // 调用方能不能直接指定要跳到哪一级（R2 禁止的事：调用方只能给约束，不能选级别）。
  const CALLER_CAN_JUMP: bool

  // 「走到第几级了」这个进度，要不要扛得住进程重启。
  const PERSIST_PROGRESS: bool

  const CRASHES: int

  // ───────────── 落地时要定的事：只看阶梯表、不看运行状态的检查 ─────────────

  pure val N = RUNGS.length()

  // 启动时就能查的几条（对应 R1、R5、R7、R8、R10）：
  //   · 至少一级，且只有最后一级是终局；
  //   · 代价序列不下降（只能往重的方向走）；
  //   · 不可逆的一级必须挂约束位，不能「缺省允许」；
  //   · 级别名字不重复（不然「顺序只在一处声明」就无从谈起）。
  pure val wellFormed = and {
    N > 0,
    RUNGS.indices().forall(i => (i == N - 1) == RUNGS[i].isTerminal),
    RUNGS.indices().forall(i => RUNGS.indices().forall(j => (i < j) implies RUNGS[i].cost <= RUNGS[j].cost)),
    // 终局那一级即使标了不可逆，也必须人人都能走到（不然全部手段用尽后没有收尾），
    // 所以只要求非终局的不可逆级别挂约束位。
    RUNGS.indices().forall(i => (RUNGS[i].irreversible and not(RUNGS[i].isTerminal)) implies RUNGS[i].requiresCap != ""),
    RUNGS.indices().forall(i => RUNGS.indices().forall(j => (i != j) implies RUNGS[i].name != RUNGS[j].name)),
  }

  // 这一级能不能进：没约束就随便进；有约束就要调用方声明过；
  // CHECK_ADMISSION 为假时代表「引擎其实没真的检查」，这是故意留的坏开关。
  pure def admitted(i: int): bool =
    RUNGS[i].requiresCap == "" or CALLER_CAPS.contains(RUNGS[i].requiresCap) or not(CHECK_ADMISSION)

  // ───────────── 状态 ─────────────

  type Status = Running | Solved | Terminal

  // 一次调用：进入了某一级，或者跳过它，或者进程没了一次，或者调用方硬跳了一级。
  type Call = { kind: str, idx: int }

  type State = {
    idx: int,
    status: Status,
    goalAchieved: bool,   // 目标检查给出的最新结果（独立于某一级自己怎么报）
    calls: List[Call],
    crashesLeft: int,
  }

  var s: State

  // ───────────── 框架：固定的流程 ─────────────

  action init = s' = { idx: 0, status: Running, goalAchieved: false, calls: [], crashesLeft: CRASHES }

  // 这一级不被允许进（约束位不够），框架跳过它，不是调用方越过它（第 3 步）。
  action skipRung = all {
    s.status == Running, s.idx < N, not(admitted(s.idx)), s.idx + 1 < N,
    s' = { ...s, idx: s.idx + 1, calls: s.calls.append({ kind: "skip", idx: s.idx }) },
  }

  // 执行这一级，然后无论它自己怎么报，框架都重新检查目标（第 4、5 步）。
  action enterRung = {
    nondet claim = Set("solved", "unsolved", "giveup").oneOf()  // 这一级自己报的结果
    nondet goalNow = Set(true, false).oneOf()                   // 独立的目标检查给出的真实结果
    val reallySolved = if (TRUST_SELF_REPORT) claim == "solved" else goalNow
    val giveUp = claim == "giveup"
    val isLast = RUNGS[s.idx].isTerminal
    all {
      s.status == Running, s.idx < N, admitted(s.idx),
      s' = { ...s,
        calls: s.calls.append({ kind: "enter", idx: s.idx }),
        goalAchieved: goalNow,
        status: if (reallySolved) Solved else if (giveUp or isLast) Terminal else Running,
        idx: if (reallySolved or giveUp or isLast) s.idx else s.idx + 1,
      },
    }
  }

  // 坏开关：调用方本不该能选级别，这里让它直接跳（用来检验「调用方只给约束」这条）。
  action jump = {
    nondet target = 0.to(N - 1).oneOf()
    all {
      CALLER_CAN_JUMP, s.status == Running,
      s' = { ...s, idx: target, calls: s.calls.append({ kind: "jump", idx: target }) },
    }
  }

  // 进程中途没了：PERSIST_PROGRESS 决定「走到第几级了」这个进度回不回得来。
  action crash = all {
    s.crashesLeft > 0, s.status == Running,
    s' = { ...s, crashesLeft: s.crashesLeft - 1,
           idx: if (PERSIST_PROGRESS) s.idx else 0,
           calls: s.calls.append({ kind: "crash", idx: s.idx }) },
  }

  action step = any {
    skipRung, enterRung, jump, crash,
    all { s.status == Solved or s.status == Terminal, s' = s },
  }

  // ───────────── 规则：必须一直成立的话 ─────────────

  /// 规则一：以「已解决」收场，目标检查必须真的认为达成了，不能只信某一级自己的报告
  /// （对应 R4：不论级自己怎么说，引擎都重新检查目标，以检查结果为准）。
  val solvedOnlyWhenGoalReallyMet = (s.status == Solved) implies s.goalAchieved

  /// 规则二：不可逆的一级最多只被真正执行一次（迁移新增，呼应「进程重启后
  /// 已经升到第几级如果只在内存里，会从头再来」——如果从头再来，不可逆的那
  /// 一级就可能被做第二遍）。
  val irreversibleAtMostOnce = RUNGS.indices().forall(i => RUNGS[i].irreversible implies
    s.calls.select(c => c.kind == "enter" and c.idx == i).length() <= 1)

  /// 规则三：不可逆的一级被真正执行时，调用方确实声明过对应的约束位
  /// （对应 R8，不看 CHECK_ADMISSION 这个开关有没有真的去查，只看结果）。
  val admissionRespected = s.calls.indices().forall(k =>
    (s.calls[k].kind == "enter" and RUNGS[s.calls[k].idx].irreversible) implies
      (RUNGS[s.calls[k].idx].requiresCap == "" or CALLER_CAPS.contains(RUNGS[s.calls[k].idx].requiresCap)))

  /// 规则四：升级只能往重的方向走，同一次处理里不会先到了重的一级，后面又回到
  /// 更轻的一级（对应 R7；也是来自真实试做的教训：级数只记在内存里，重启后
  /// 从头再来，就等于偷偷把「升到第几级了」降回去又升上来）。
  val neverDeEscalate = s.calls.indices().forall(i => s.calls.indices().forall(j =>
    (i < j and s.calls[i].kind == "enter" and s.calls[j].kind == "enter") implies
      s.calls[i].idx <= s.calls[j].idx))

  val allRules = and { solvedOnlyWhenGoalReallyMet, irreversibleAtMostOnce, admissionRespected, neverDeEscalate }
}

// ═════════════════════════════════════════════════════════════════════════════
// 几张具体的阶梯表：退款失败怎么处理
// ═════════════════════════════════════════════════════════════════════════════

module RefundLadders {
  pure val goodLadder = [
    { name: "原通道重试", cost: 1, irreversible: false, requiresCap: "",               isTerminal: false },
    { name: "换备用通道", cost: 5, irreversible: true,  requiresCap: "SWITCH_CHANNEL", isTerminal: false },
    { name: "转人工",     cost: 9, irreversible: true,  requiresCap: "",               isTerminal: true  },
  ]
  // 坏表：终局标在了中间一级，最后一级没有标 isTerminal。
  pure val noTerminalLadder = [
    { name: "原通道重试", cost: 1, irreversible: false, requiresCap: "",               isTerminal: false },
    { name: "换备用通道", cost: 5, irreversible: true,  requiresCap: "SWITCH_CHANNEL", isTerminal: true  },
    { name: "转人工",     cost: 9, irreversible: true,  requiresCap: "",               isTerminal: false },
  ]
  // 坏表：代价不是单调递增的（换通道比转人工代价还大）。
  pure val notMonotonicLadder = [
    { name: "原通道重试", cost: 1, irreversible: false, requiresCap: "",               isTerminal: false },
    { name: "换备用通道", cost: 9, irreversible: true,  requiresCap: "SWITCH_CHANNEL", isTerminal: false },
    { name: "转人工",     cost: 5, irreversible: true,  requiresCap: "",               isTerminal: true  },
  ]
  // 坏表：换通道这个不可逆的一级没有挂约束位。
  pure val noCapLadder = [
    { name: "原通道重试", cost: 1, irreversible: false, requiresCap: "", isTerminal: false },
    { name: "换备用通道", cost: 5, irreversible: true,  requiresCap: "", isTerminal: false },
    { name: "转人工",     cost: 9, irreversible: true,  requiresCap: "", isTerminal: true  },
  ]
}

// 好的落地：引擎真的检查约束、不信自读、不许跳级、进度扛得住重启。
module S12_ok {
  import RefundLadders.*
  import EscalationLadder(RUNGS = goodLadder, CALLER_CAPS = Set("SWITCH_CHANNEL"),
    TRUST_SELF_REPORT = false, CHECK_ADMISSION = true, CALLER_CAN_JUMP = false,
    PERSIST_PROGRESS = true, CRASHES = 2).*
}
// 坏表：没有标对终局的位置。
module S12_bad_no_terminal {
  import RefundLadders.*
  import EscalationLadder(RUNGS = noTerminalLadder, CALLER_CAPS = Set("SWITCH_CHANNEL"),
    TRUST_SELF_REPORT = false, CHECK_ADMISSION = true, CALLER_CAN_JUMP = false,
    PERSIST_PROGRESS = true, CRASHES = 0).*
}
// 坏表：代价序列不是单调递增。
module S12_bad_not_monotonic {
  import RefundLadders.*
  import EscalationLadder(RUNGS = notMonotonicLadder, CALLER_CAPS = Set("SWITCH_CHANNEL"),
    TRUST_SELF_REPORT = false, CHECK_ADMISSION = true, CALLER_CAN_JUMP = false,
    PERSIST_PROGRESS = true, CRASHES = 0).*
}
// 坏表：不可逆的一级没挂约束位。
module S12_bad_no_cap {
  import RefundLadders.*
  import EscalationLadder(RUNGS = noCapLadder, CALLER_CAPS = Set(),
    TRUST_SELF_REPORT = false, CHECK_ADMISSION = true, CALLER_CAN_JUMP = false,
    PERSIST_PROGRESS = true, CRASHES = 0).*
}
// 坏落地：表是对的，但引擎没真的检查约束位——调用方没声明换通道的权限，照样被放进去。
module S12_bad_skip_admission_check {
  import RefundLadders.*
  import EscalationLadder(RUNGS = goodLadder, CALLER_CAPS = Set(),
    TRUST_SELF_REPORT = false, CHECK_ADMISSION = false, CALLER_CAN_JUMP = false,
    PERSIST_PROGRESS = true, CRASHES = 0).*
}
// 坏落地：引擎只信某一级自己报的「已解决」，不做独立的目标检查。
module S12_bad_trust_self_report {
  import RefundLadders.*
  import EscalationLadder(RUNGS = goodLadder, CALLER_CAPS = Set("SWITCH_CHANNEL"),
    TRUST_SELF_REPORT = true, CHECK_ADMISSION = true, CALLER_CAN_JUMP = false,
    PERSIST_PROGRESS = true, CRASHES = 0).*
}
// 坏落地：调用方能直接指定跳到哪一级。
module S12_bad_jump {
  import RefundLadders.*
  import EscalationLadder(RUNGS = goodLadder, CALLER_CAPS = Set("SWITCH_CHANNEL"),
    TRUST_SELF_REPORT = false, CHECK_ADMISSION = true, CALLER_CAN_JUMP = true,
    PERSIST_PROGRESS = true, CRASHES = 0).*
}
// 坏落地：升到第几级这个进度只记在内存里，进程重启后从头再来。
module S12_bad_no_persist_crash {
  import RefundLadders.*
  import EscalationLadder(RUNGS = goodLadder, CALLER_CAPS = Set("SWITCH_CHANNEL"),
    TRUST_SELF_REPORT = false, CHECK_ADMISSION = true, CALLER_CAN_JUMP = false,
    PERSIST_PROGRESS = false, CRASHES = 1).*
}

// ═════════════════════════════════════════════════════════════════════════════
// 变体 S44：退避重试
//
// 对方暂时不行，隔一会儿把同一件事原样再做一遍。框架固定「做一次、归类、看次数和
// 总时限、算间隔、原样再做、用完有结局」。这里一件事（建一张运单）、一到两个实例。
// 间隔抖动（R4）是分布问题，不建模。
// ═════════════════════════════════════════════════════════════════════════════

module BackoffRetry {

  // ───────────── 业务填的 ─────────────
  const MAX_ATTEMPTS: int        // 次数上限，0 表示没填
  const DEADLINE: int            // 总时限（时钟刻度），0 表示没填
  const UNLIMITED_DECLARED: bool // 明确声明「不限」
  const BASE: int                // 起步间隔
  const CAP: int                 // 间隔上限
  const DEDUP: bool              // 对方按幂等键去重
  const HAS_QUERY: bool          // 能查对方做没做

  // ───────────── 落地时要定的事 ─────────────
  const SAME_KEY: bool           // 每次重发带同一个键
  const TIMEOUT_AS_NOTDONE: bool // 超时当成「确定没做」
  const RESEND_ON_NOT_FOUND: bool // 对方不去重，但查到「没做过」就重发
  const RETRY_REJECTED: bool     // 确定做不成的也重试
  const HONOR_SERVER_DELAY: bool // 照对方给的间隔
  const CHECK_CANCEL: bool       // 发之前看有没有被叫停
  const DISCARD_PARTIAL: bool    // 重发前丢掉上一次的半截响应
  const LAYERS: int              // 一次尝试实际发出几个请求（下面还有一层在重试时大于 1）
  const PERSIST_COUNT: bool      // 次数落盘
  const PERSIST_START: bool      // 第一次开始的时刻落盘（总时限从它算起）
  const COUNT_BEFORE_SEND: bool  // 次数在发出去之前记（否则回应回来才记）
  const ON_ORPHAN: str           // 进程没了留下的「进行中」："unknown" 扫成结果不明 | "resend" 放回可重发 | "leave" 不扫
  const SWEEP_ONLY_DEAD: bool    // 扫描时限够长，只扫到真没人做的
  const ATOMIC_CLAIM: bool       // 认领（改成进行中）和读状态是一步
  const IN_TX: bool              // 占位、调用、写结果放在同一个事务里
  const MARK_BEFORE_HANDLE: bool // 用完时先记终态再调处置（否则先处置后记）
  const WORKERS: Set[str]
  const CRASHES: int

  pure val MAXT = 3

  // 启动时就能查：R2、R3（第 5 节「定义构建期应检查的规则」）
  pure val wellFormed = and {
    MAX_ATTEMPTS > 0 or DEADLINE > 0 or UNLIMITED_DECLARED,
    BASE > 0,
    CAP >= BASE,
  }

  type Worker = { phase: str, seen: int }   // idle | peeked | sending | handled | marked

  type State = {
    st: str,          // new | waiting | running | unknown | done | rejected | exhausting | exhausted | manual | cancelled
    owner: str,
    count: int,       // 框架记着的次数
    start: int,       // 框架记着的开始时刻
    nextAt: int,
    clock: int,
    orphanAt: int,    // 主人没了的时刻
    w: str -> Worker,
    applied: int,     // 对方实际做了几次
    late: bool,       // 有一个请求还在路上，可能以后才到
    sends: int,       // 对方实际会收到的请求数
    firstSend: int,
    notBefore: int,   // 对方说最早什么时候再来
    cancelled: bool,
    partial: bool,    // 缓冲里有上一次的半截响应
    handled: int,     // 「用完后的处置」被调了几次
    lateSend: bool, sentAfterReject: bool, sentAfterCancel: bool, sentEarly: bool, dirtyResult: bool,
    wasRejected: bool,
    crashesLeft: int,
  }

  var s: State

  pure def cap3(n: int): int = if (n > 4) 4 else n

  action init = s' = {
    st: "new", owner: "", count: 0, start: -1, nextAt: 0, clock: 0, orphanAt: -1,
    w: WORKERS.mapBy(x => { phase: "idle", seen: 0 }),
    applied: 0, late: false, sends: 0, firstSend: -1, notBefore: 0, cancelled: false, partial: false,
    handled: 0, lateSend: false, sentAfterReject: false, sentAfterCancel: false, sentEarly: false,
    dirtyResult: false, wasRejected: false, crashesLeft: CRASHES,
  }

  pure def apply(n: int): int = if (DEDUP and SAME_KEY and n > 0) n else cap3(n + 1)

  // 第 2 步：次数和总时限还剩不剩
  pure def hasBudget(count: int, start: int, at: int): bool = and {
    MAX_ATTEMPTS == 0 or count < MAX_ATTEMPTS,
    DEADLINE == 0 or start < 0 or at - start < DEADLINE,
  }

  // 发出去这一下（第 1、4 步），x 是发起的实例
  pure def send(t: State, x: str, count: int): State = {
    val first = if (t.firstSend < 0) t.clock else t.firstSend
    { ...t, st: "running", owner: x,
      count: if (COUNT_BEFORE_SEND) cap3(count + 1) else count,
      start: if (t.start < 0) t.clock else t.start,
      w: t.w.set(x, { phase: "sending", seen: count }),
      sends: cap3(t.sends + LAYERS), firstSend: first,
      lateSend: t.lateSend or (DEADLINE > 0 and t.clock - first >= DEADLINE),
      sentAfterReject: t.sentAfterReject or t.wasRejected,
      sentAfterCancel: t.sentAfterCancel or t.cancelled,
      sentEarly: t.sentEarly or t.clock < t.notBefore }
  }

  pure def ready(t: State): bool = (t.st == "new" or t.st == "waiting") and t.clock >= t.nextAt

  action claim = {
    nondet x = WORKERS.oneOf()
    all {
      s.w.get(x).phase == "idle", ready(s),
      s' = if (CHECK_CANCEL and s.cancelled) { ...s, st: "cancelled" }
           else if (not(hasBudget(s.count, s.start, s.clock))) { ...s, st: "exhausting" }
           else if (ATOMIC_CLAIM) send(s, x, s.count)
           else { ...s, w: s.w.set(x, { phase: "peeked", seen: s.count }) },
    }
  }

  // 坏写法：刚才读到「可以做」，现在不看状态直接发
  action goAfterPeek = {
    nondet x = WORKERS.oneOf()
    all { s.w.get(x).phase == "peeked", s' = send(s, x, s.w.get(x).seen) }
  }

  // 第 2、3 步：这次没做成，安排下一次或者收场
  pure def again(t: State, delay: int): State = {
    val at = t.clock + delay
    if (hasBudget(t.count, t.start, at)) { ...t, st: "waiting", nextAt: at }
    else { ...t, st: "exhausting" }
  }

  action reply = {
    nondet x = WORKERS.oneOf()
    nondet r = Set("ok", "busy", "later", "rejected", "lostReply", "stillOnWay", "lostRequest").oneOf()
    val me = s.w.get(x)
    // 回应回来才记次数的写法，在这里记
    val base = { ...s, w: s.w.set(x, { ...me, phase: "idle" }),
                 count: if (COUNT_BEFORE_SEND) s.count else cap3(me.seen + 1) }
    val unknownReply = r == "lostReply" or r == "stillOnWay" or r == "lostRequest"
    val world = { ...base,
                  applied: if (r == "ok" or r == "lostReply") apply(s.applied) else s.applied,
                  late: s.late or r == "stillOnWay" }
    all {
      me.phase == "sending",
      s' = if (r == "ok")
             { ...world, st: "done", dirtyResult: s.partial }
           else if (r == "rejected")
             (if (RETRY_REJECTED) again({ ...world, wasRejected: true }, 1)
              else { ...world, st: "rejected", wasRejected: true })
           else if (r == "busy")
             // 回了半截内容才说忙
             again({ ...world, partial: not(DISCARD_PARTIAL) }, 1)
           else if (r == "later")
             again({ ...world, notBefore: s.clock + 2 }, if (HONOR_SERVER_DELAY) 2 else 1)
           else if (TIMEOUT_AS_NOTDONE)
             again(world, 1)
           else
             { ...world, st: "unknown" },
    }
  }

  // 第 4 步：结果不明的先查，再决定发不发
  action resolve = {
    val found = HAS_QUERY and s.applied > 0
    val safe = (DEDUP and SAME_KEY) or (HAS_QUERY and RESEND_ON_NOT_FOUND)
    all {
      s.st == "unknown",
      s' = if (found) { ...s, st: "done" }
           else if (safe) again(s, 1)
           else { ...s, st: "manual" },
    }
  }

  action lateArrival = all {
    s.late,
    s' = { ...s, late: false, applied: apply(s.applied) },
  }

  // 扫描任务：处理主人没了的「进行中」
  pure def ownerGone(t: State): bool = t.st == "running" and t.w.get(t.owner).phase != "sending"

  action sweep = all {
    s.st == "running", ON_ORPHAN != "leave",
    ownerGone(s) or not(SWEEP_ONLY_DEAD),
    s' = { ...s, st: if (ON_ORPHAN == "unknown") "unknown" else "waiting" },
  }

  // 第 5 步：用完了。「调处置」和「记终态」是两步，先后是个选择
  action exhaustFirstStep = {
    nondet x = WORKERS.oneOf()
    all {
      s.st == "exhausting", s.w.get(x).phase == "idle",
      WORKERS.forall(y => s.w.get(y).phase != "handled"),
      s' = if (MARK_BEFORE_HANDLE)
             { ...s, st: "exhausted", w: s.w.set(x, { phase: "marked", seen: 0 }) }
           else
             { ...s, handled: cap3(s.handled + 1), w: s.w.set(x, { phase: "handled", seen: 0 }) },
    }
  }

  action exhaustSecondStep = {
    nondet x = WORKERS.oneOf()
    val p = s.w.get(x).phase
    all {
      p == "marked" or p == "handled",
      s' = if (p == "marked")
             { ...s, handled: cap3(s.handled + 1), w: s.w.set(x, { phase: "idle", seen: 0 }) }
           else
             { ...s, st: "exhausted", w: s.w.set(x, { phase: "idle", seen: 0 }) },
    }
  }

  action crash = {
    nondet x = WORKERS.oneOf()
    nondet onWay = Set(true, false).oneOf()     // 进程没时请求可能已经发出去了
    val me = s.w.get(x)
    val mine = s.st == "running" and s.owner == x and me.phase == "sending"
    val rolledBack = IN_TX and mine
    all {
      s.crashesLeft > 0,
      me.phase != "idle" or s.st == "waiting",
      s' = { ...s,
        crashesLeft: s.crashesLeft - 1,
        w: s.w.set(x, { phase: "idle", seen: 0 }),
        late: s.late or (mine and onWay),
        orphanAt: if (mine) s.clock else s.orphanAt,
        st: if (rolledBack) "new" else s.st,
        count: if (rolledBack or not(PERSIST_COUNT)) 0 else s.count,
        start: if (rolledBack or not(PERSIST_START)) -1 else s.start,
        partial: false },
    }
  }

  action cancel = all {
    not(s.cancelled), s.st == "new" or s.st == "waiting" or s.st == "running",
    s' = { ...s, cancelled: true },
  }

  // 时间往前走。有该扫而没扫的「进行中」时先让扫描任务跑
  action tick = all {
    s.clock < MAXT,
    not(ON_ORPHAN != "leave" and ownerGone(s)),
    s' = { ...s, clock: s.clock + 1 },
  }

  action step = any {
    claim, goAfterPeek, reply, resolve, lateArrival, sweep,
    exhaustFirstStep, exhaustSecondStep, crash, cancel, tick,
    s' = s,
  }

  // ───────────── 规则 ─────────────

  /// R5、R10：同一件事对方最多做一次
  val atMostOneEffect = s.applied <= 1
  /// R2、R13：对方收到的请求数不超过这一层配的次数
  val sendsWithinLimit = MAX_ATTEMPTS == 0 or s.sends <= MAX_ATTEMPTS
  /// R2、硬规则 4：过了总时限不再发
  val withinDeadline = not(s.lateSend)
  /// R1：对方说确定做不成之后不再发
  val noSendAfterRejected = not(s.sentAfterReject)
  /// R6：对方说过多久再来，不早发
  val respectsServerDelay = not(s.sentEarly)
  /// R7、硬规则 8：叫停以后不再发
  val noSendAfterCancel = not(s.sentAfterCancel)
  /// R14：成功结果里不带上一次的东西
  val cleanResult = not(s.dirtyResult)
  /// 第 2 节「多个实例」：同一时刻只有一个在发
  val oneSender = WORKERS.filter(x => s.w.get(x).phase == "sending").size() <= 1
  /// R11：对方可能做过的事，本地一定有记录
  val appliedHasRecord = (s.applied > 0 or s.late) implies s.st != "new"
  /// 硬规则 7、R12：没有记录一直停在「进行中」
  val noStuckRunning = not(ownerGone(s) and s.orphanAt >= 0 and s.clock > s.orphanAt and ON_ORPHAN == "leave")
  /// R8：记成「用完了」的，处置一定调过（或正要调）
  val exhaustedIsHandled =
    (s.st == "exhausted" and WORKERS.forall(x => s.w.get(x).phase != "marked")) implies s.handled >= 1
  /// 第 2 节扩展点「只调一次」。单独查，不放进 allRules
  val handlerAtMostOnce = s.handled <= 1

  val allRules = and {
    atMostOneEffect, sendsWithinLimit, withinDeadline, noSendAfterRejected, respectsServerDelay,
    noSendAfterCancel, cleanResult, oneSender, appliedHasRecord, noStuckRunning, exhaustedIsHandled,
  }
}

// S44 的实例。S44_ok 是卡上全做对的写法；每个坏实例只改一处（外加让毛病露出来需要的前提）。
module S44_ok {
  import BackoffRetry(MAX_ATTEMPTS = 2, DEADLINE = 3, UNLIMITED_DECLARED = false, BASE = 1, CAP = 2,
    DEDUP = true, HAS_QUERY = true, SAME_KEY = true, TIMEOUT_AS_NOTDONE = false,
    RESEND_ON_NOT_FOUND = false, RETRY_REJECTED = false, HONOR_SERVER_DELAY = true,
    CHECK_CANCEL = true, DISCARD_PARTIAL = true, LAYERS = 1, PERSIST_COUNT = true,
    PERSIST_START = true, COUNT_BEFORE_SEND = true, ON_ORPHAN = "unknown", SWEEP_ONLY_DEAD = true,
    ATOMIC_CLAIM = true, IN_TX = false, MARK_BEFORE_HANDLE = false,
    WORKERS = Set("w1", "w2"), CRASHES = 2).*
}
module S44_ok_nodedup {
  import BackoffRetry(MAX_ATTEMPTS = 2, DEADLINE = 3, UNLIMITED_DECLARED = false, BASE = 1, CAP = 2,
    DEDUP = false, HAS_QUERY = true, SAME_KEY = true, TIMEOUT_AS_NOTDONE = false,
    RESEND_ON_NOT_FOUND = false, RETRY_REJECTED = false, HONOR_SERVER_DELAY = true,
    CHECK_CANCEL = true, DISCARD_PARTIAL = true, LAYERS = 1, PERSIST_COUNT = true,
    PERSIST_START = true, COUNT_BEFORE_SEND = true, ON_ORPHAN = "unknown", SWEEP_ONLY_DEAD = true,
    ATOMIC_CLAIM = true, IN_TX = false, MARK_BEFORE_HANDLE = false,
    WORKERS = Set("w1", "w2"), CRASHES = 2).*
}
module S44_bad_no_limit {
  import BackoffRetry(MAX_ATTEMPTS = 0, DEADLINE = 0, UNLIMITED_DECLARED = false, BASE = 1, CAP = 2,
    DEDUP = true, HAS_QUERY = true, SAME_KEY = true, TIMEOUT_AS_NOTDONE = false,
    RESEND_ON_NOT_FOUND = false, RETRY_REJECTED = false, HONOR_SERVER_DELAY = true,
    CHECK_CANCEL = true, DISCARD_PARTIAL = true, LAYERS = 1, PERSIST_COUNT = true,
    PERSIST_START = true, COUNT_BEFORE_SEND = true, ON_ORPHAN = "unknown", SWEEP_ONLY_DEAD = true,
    ATOMIC_CLAIM = true, IN_TX = false, MARK_BEFORE_HANDLE = false,
    WORKERS = Set("w1", "w2"), CRASHES = 0).*
}
module S44_bad_zero_base {
  import BackoffRetry(MAX_ATTEMPTS = 2, DEADLINE = 3, UNLIMITED_DECLARED = false, BASE = 0, CAP = 2,
    DEDUP = true, HAS_QUERY = true, SAME_KEY = true, TIMEOUT_AS_NOTDONE = false,
    RESEND_ON_NOT_FOUND = false, RETRY_REJECTED = false, HONOR_SERVER_DELAY = true,
    CHECK_CANCEL = true, DISCARD_PARTIAL = true, LAYERS = 1, PERSIST_COUNT = true,
    PERSIST_START = true, COUNT_BEFORE_SEND = true, ON_ORPHAN = "unknown", SWEEP_ONLY_DEAD = true,
    ATOMIC_CLAIM = true, IN_TX = false, MARK_BEFORE_HANDLE = false,
    WORKERS = Set("w1", "w2"), CRASHES = 2).*
}
module S44_timeout_as_notdone {
  import BackoffRetry(MAX_ATTEMPTS = 2, DEADLINE = 3, UNLIMITED_DECLARED = false, BASE = 1, CAP = 2,
    DEDUP = false, HAS_QUERY = true, SAME_KEY = true, TIMEOUT_AS_NOTDONE = true,
    RESEND_ON_NOT_FOUND = false, RETRY_REJECTED = false, HONOR_SERVER_DELAY = true,
    CHECK_CANCEL = true, DISCARD_PARTIAL = true, LAYERS = 1, PERSIST_COUNT = true,
    PERSIST_START = true, COUNT_BEFORE_SEND = true, ON_ORPHAN = "unknown", SWEEP_ONLY_DEAD = true,
    ATOMIC_CLAIM = true, IN_TX = false, MARK_BEFORE_HANDLE = false,
    WORKERS = Set("w1"), CRASHES = 0).*
}
module S44_new_key_each_send {
  import BackoffRetry(MAX_ATTEMPTS = 2, DEADLINE = 3, UNLIMITED_DECLARED = false, BASE = 1, CAP = 2,
    DEDUP = true, HAS_QUERY = true, SAME_KEY = false, TIMEOUT_AS_NOTDONE = false,
    RESEND_ON_NOT_FOUND = true, RETRY_REJECTED = false, HONOR_SERVER_DELAY = true,
    CHECK_CANCEL = true, DISCARD_PARTIAL = true, LAYERS = 1, PERSIST_COUNT = true,
    PERSIST_START = true, COUNT_BEFORE_SEND = true, ON_ORPHAN = "unknown", SWEEP_ONLY_DEAD = true,
    ATOMIC_CLAIM = true, IN_TX = false, MARK_BEFORE_HANDLE = false,
    WORKERS = Set("w1"), CRASHES = 0).*
}
module S44_resend_on_not_found {
  import BackoffRetry(MAX_ATTEMPTS = 2, DEADLINE = 3, UNLIMITED_DECLARED = false, BASE = 1, CAP = 2,
    DEDUP = false, HAS_QUERY = true, SAME_KEY = true, TIMEOUT_AS_NOTDONE = false,
    RESEND_ON_NOT_FOUND = true, RETRY_REJECTED = false, HONOR_SERVER_DELAY = true,
    CHECK_CANCEL = true, DISCARD_PARTIAL = true, LAYERS = 1, PERSIST_COUNT = true,
    PERSIST_START = true, COUNT_BEFORE_SEND = true, ON_ORPHAN = "unknown", SWEEP_ONLY_DEAD = true,
    ATOMIC_CLAIM = true, IN_TX = false, MARK_BEFORE_HANDLE = false,
    WORKERS = Set("w1"), CRASHES = 0).*
}
module S44_retry_rejected {
  import BackoffRetry(MAX_ATTEMPTS = 2, DEADLINE = 3, UNLIMITED_DECLARED = false, BASE = 1, CAP = 2,
    DEDUP = true, HAS_QUERY = true, SAME_KEY = true, TIMEOUT_AS_NOTDONE = false,
    RESEND_ON_NOT_FOUND = false, RETRY_REJECTED = true, HONOR_SERVER_DELAY = true,
    CHECK_CANCEL = true, DISCARD_PARTIAL = true, LAYERS = 1, PERSIST_COUNT = true,
    PERSIST_START = true, COUNT_BEFORE_SEND = true, ON_ORPHAN = "unknown", SWEEP_ONLY_DEAD = true,
    ATOMIC_CLAIM = true, IN_TX = false, MARK_BEFORE_HANDLE = false,
    WORKERS = Set("w1"), CRASHES = 0).*
}
module S44_ignore_server_delay {
  import BackoffRetry(MAX_ATTEMPTS = 2, DEADLINE = 3, UNLIMITED_DECLARED = false, BASE = 1, CAP = 2,
    DEDUP = true, HAS_QUERY = true, SAME_KEY = true, TIMEOUT_AS_NOTDONE = false,
    RESEND_ON_NOT_FOUND = false, RETRY_REJECTED = false, HONOR_SERVER_DELAY = false,
    CHECK_CANCEL = true, DISCARD_PARTIAL = true, LAYERS = 1, PERSIST_COUNT = true,
    PERSIST_START = true, COUNT_BEFORE_SEND = true, ON_ORPHAN = "unknown", SWEEP_ONLY_DEAD = true,
    ATOMIC_CLAIM = true, IN_TX = false, MARK_BEFORE_HANDLE = false,
    WORKERS = Set("w1"), CRASHES = 0).*
}
module S44_no_cancel_check {
  import BackoffRetry(MAX_ATTEMPTS = 2, DEADLINE = 3, UNLIMITED_DECLARED = false, BASE = 1, CAP = 2,
    DEDUP = true, HAS_QUERY = true, SAME_KEY = true, TIMEOUT_AS_NOTDONE = false,
    RESEND_ON_NOT_FOUND = false, RETRY_REJECTED = false, HONOR_SERVER_DELAY = true,
    CHECK_CANCEL = false, DISCARD_PARTIAL = true, LAYERS = 1, PERSIST_COUNT = true,
    PERSIST_START = true, COUNT_BEFORE_SEND = true, ON_ORPHAN = "unknown", SWEEP_ONLY_DEAD = true,
    ATOMIC_CLAIM = true, IN_TX = false, MARK_BEFORE_HANDLE = false,
    WORKERS = Set("w1"), CRASHES = 0).*
}
module S44_keep_partial {
  import BackoffRetry(MAX_ATTEMPTS = 2, DEADLINE = 3, UNLIMITED_DECLARED = false, BASE = 1, CAP = 2,
    DEDUP = true, HAS_QUERY = true, SAME_KEY = true, TIMEOUT_AS_NOTDONE = false,
    RESEND_ON_NOT_FOUND = false, RETRY_REJECTED = false, HONOR_SERVER_DELAY = true,
    CHECK_CANCEL = true, DISCARD_PARTIAL = false, LAYERS = 1, PERSIST_COUNT = true,
    PERSIST_START = true, COUNT_BEFORE_SEND = true, ON_ORPHAN = "unknown", SWEEP_ONLY_DEAD = true,
    ATOMIC_CLAIM = true, IN_TX = false, MARK_BEFORE_HANDLE = false,
    WORKERS = Set("w1"), CRASHES = 0).*
}
module S44_two_layers {
  import BackoffRetry(MAX_ATTEMPTS = 2, DEADLINE = 3, UNLIMITED_DECLARED = false, BASE = 1, CAP = 2,
    DEDUP = true, HAS_QUERY = true, SAME_KEY = true, TIMEOUT_AS_NOTDONE = false,
    RESEND_ON_NOT_FOUND = false, RETRY_REJECTED = false, HONOR_SERVER_DELAY = true,
    CHECK_CANCEL = true, DISCARD_PARTIAL = true, LAYERS = 2, PERSIST_COUNT = true,
    PERSIST_START = true, COUNT_BEFORE_SEND = true, ON_ORPHAN = "unknown", SWEEP_ONLY_DEAD = true,
    ATOMIC_CLAIM = true, IN_TX = false, MARK_BEFORE_HANDLE = false,
    WORKERS = Set("w1"), CRASHES = 0).*
}
module S44_memory_count {
  import BackoffRetry(MAX_ATTEMPTS = 2, DEADLINE = 0, UNLIMITED_DECLARED = false, BASE = 1, CAP = 2,
    DEDUP = true, HAS_QUERY = true, SAME_KEY = true, TIMEOUT_AS_NOTDONE = false,
    RESEND_ON_NOT_FOUND = false, RETRY_REJECTED = false, HONOR_SERVER_DELAY = true,
    CHECK_CANCEL = true, DISCARD_PARTIAL = true, LAYERS = 1, PERSIST_COUNT = false,
    PERSIST_START = true, COUNT_BEFORE_SEND = true, ON_ORPHAN = "unknown", SWEEP_ONLY_DEAD = true,
    ATOMIC_CLAIM = true, IN_TX = false, MARK_BEFORE_HANDLE = false,
    WORKERS = Set("w1"), CRASHES = 2).*
}
module S44_memory_start {
  import BackoffRetry(MAX_ATTEMPTS = 0, DEADLINE = 3, UNLIMITED_DECLARED = false, BASE = 1, CAP = 2,
    DEDUP = true, HAS_QUERY = true, SAME_KEY = true, TIMEOUT_AS_NOTDONE = false,
    RESEND_ON_NOT_FOUND = false, RETRY_REJECTED = false, HONOR_SERVER_DELAY = true,
    CHECK_CANCEL = true, DISCARD_PARTIAL = true, LAYERS = 1, PERSIST_COUNT = true,
    PERSIST_START = false, COUNT_BEFORE_SEND = true, ON_ORPHAN = "unknown", SWEEP_ONLY_DEAD = true,
    ATOMIC_CLAIM = true, IN_TX = false, MARK_BEFORE_HANDLE = false,
    WORKERS = Set("w1"), CRASHES = 2).*
}
module S44_count_after_reply {
  import BackoffRetry(MAX_ATTEMPTS = 2, DEADLINE = 0, UNLIMITED_DECLARED = false, BASE = 1, CAP = 2,
    DEDUP = true, HAS_QUERY = true, SAME_KEY = true, TIMEOUT_AS_NOTDONE = false,
    RESEND_ON_NOT_FOUND = false, RETRY_REJECTED = false, HONOR_SERVER_DELAY = true,
    CHECK_CANCEL = true, DISCARD_PARTIAL = true, LAYERS = 1, PERSIST_COUNT = true,
    PERSIST_START = true, COUNT_BEFORE_SEND = false, ON_ORPHAN = "unknown", SWEEP_ONLY_DEAD = true,
    ATOMIC_CLAIM = true, IN_TX = false, MARK_BEFORE_HANDLE = false,
    WORKERS = Set("w1"), CRASHES = 2).*
}
module S44_orphan_resend {
  import BackoffRetry(MAX_ATTEMPTS = 2, DEADLINE = 3, UNLIMITED_DECLARED = false, BASE = 1, CAP = 2,
    DEDUP = false, HAS_QUERY = true, SAME_KEY = true, TIMEOUT_AS_NOTDONE = false,
    RESEND_ON_NOT_FOUND = false, RETRY_REJECTED = false, HONOR_SERVER_DELAY = true,
    CHECK_CANCEL = true, DISCARD_PARTIAL = true, LAYERS = 1, PERSIST_COUNT = true,
    PERSIST_START = true, COUNT_BEFORE_SEND = true, ON_ORPHAN = "resend", SWEEP_ONLY_DEAD = true,
    ATOMIC_CLAIM = true, IN_TX = false, MARK_BEFORE_HANDLE = false,
    WORKERS = Set("w1"), CRASHES = 2).*
}
module S44_orphan_left {
  import BackoffRetry(MAX_ATTEMPTS = 2, DEADLINE = 3, UNLIMITED_DECLARED = false, BASE = 1, CAP = 2,
    DEDUP = true, HAS_QUERY = true, SAME_KEY = true, TIMEOUT_AS_NOTDONE = false,
    RESEND_ON_NOT_FOUND = false, RETRY_REJECTED = false, HONOR_SERVER_DELAY = true,
    CHECK_CANCEL = true, DISCARD_PARTIAL = true, LAYERS = 1, PERSIST_COUNT = true,
    PERSIST_START = true, COUNT_BEFORE_SEND = true, ON_ORPHAN = "leave", SWEEP_ONLY_DEAD = true,
    ATOMIC_CLAIM = true, IN_TX = false, MARK_BEFORE_HANDLE = false,
    WORKERS = Set("w1"), CRASHES = 2).*
}
module S44_early_sweep {
  import BackoffRetry(MAX_ATTEMPTS = 2, DEADLINE = 3, UNLIMITED_DECLARED = false, BASE = 1, CAP = 2,
    DEDUP = false, HAS_QUERY = true, SAME_KEY = true, TIMEOUT_AS_NOTDONE = false,
    RESEND_ON_NOT_FOUND = false, RETRY_REJECTED = false, HONOR_SERVER_DELAY = true,
    CHECK_CANCEL = true, DISCARD_PARTIAL = true, LAYERS = 1, PERSIST_COUNT = true,
    PERSIST_START = true, COUNT_BEFORE_SEND = true, ON_ORPHAN = "resend", SWEEP_ONLY_DEAD = false,
    ATOMIC_CLAIM = true, IN_TX = false, MARK_BEFORE_HANDLE = false,
    WORKERS = Set("w1", "w2"), CRASHES = 0).*
}
module S44_early_sweep_dedup {
  import BackoffRetry(MAX_ATTEMPTS = 2, DEADLINE = 3, UNLIMITED_DECLARED = false, BASE = 1, CAP = 2,
    DEDUP = true, HAS_QUERY = true, SAME_KEY = true, TIMEOUT_AS_NOTDONE = false,
    RESEND_ON_NOT_FOUND = false, RETRY_REJECTED = false, HONOR_SERVER_DELAY = true,
    CHECK_CANCEL = true, DISCARD_PARTIAL = true, LAYERS = 1, PERSIST_COUNT = true,
    PERSIST_START = true, COUNT_BEFORE_SEND = true, ON_ORPHAN = "unknown", SWEEP_ONLY_DEAD = false,
    ATOMIC_CLAIM = true, IN_TX = false, MARK_BEFORE_HANDLE = false,
    WORKERS = Set("w1", "w2"), CRASHES = 0).*
}
module S44_check_then_claim {
  import BackoffRetry(MAX_ATTEMPTS = 2, DEADLINE = 3, UNLIMITED_DECLARED = false, BASE = 1, CAP = 2,
    DEDUP = true, HAS_QUERY = true, SAME_KEY = true, TIMEOUT_AS_NOTDONE = false,
    RESEND_ON_NOT_FOUND = false, RETRY_REJECTED = false, HONOR_SERVER_DELAY = true,
    CHECK_CANCEL = true, DISCARD_PARTIAL = true, LAYERS = 1, PERSIST_COUNT = true,
    PERSIST_START = true, COUNT_BEFORE_SEND = true, ON_ORPHAN = "unknown", SWEEP_ONLY_DEAD = true,
    ATOMIC_CLAIM = false, IN_TX = false, MARK_BEFORE_HANDLE = false,
    WORKERS = Set("w1", "w2"), CRASHES = 0).*
}
module S44_one_tx {
  import BackoffRetry(MAX_ATTEMPTS = 2, DEADLINE = 3, UNLIMITED_DECLARED = false, BASE = 1, CAP = 2,
    DEDUP = false, HAS_QUERY = true, SAME_KEY = true, TIMEOUT_AS_NOTDONE = false,
    RESEND_ON_NOT_FOUND = false, RETRY_REJECTED = false, HONOR_SERVER_DELAY = true,
    CHECK_CANCEL = true, DISCARD_PARTIAL = true, LAYERS = 1, PERSIST_COUNT = true,
    PERSIST_START = true, COUNT_BEFORE_SEND = true, ON_ORPHAN = "unknown", SWEEP_ONLY_DEAD = true,
    ATOMIC_CLAIM = true, IN_TX = true, MARK_BEFORE_HANDLE = false,
    WORKERS = Set("w1"), CRASHES = 2).*
}
module S44_mark_first {
  import BackoffRetry(MAX_ATTEMPTS = 2, DEADLINE = 3, UNLIMITED_DECLARED = false, BASE = 1, CAP = 2,
    DEDUP = true, HAS_QUERY = true, SAME_KEY = true, TIMEOUT_AS_NOTDONE = false,
    RESEND_ON_NOT_FOUND = false, RETRY_REJECTED = false, HONOR_SERVER_DELAY = true,
    CHECK_CANCEL = true, DISCARD_PARTIAL = true, LAYERS = 1, PERSIST_COUNT = true,
    PERSIST_START = true, COUNT_BEFORE_SEND = true, ON_ORPHAN = "unknown", SWEEP_ONLY_DEAD = true,
    ATOMIC_CLAIM = true, IN_TX = false, MARK_BEFORE_HANDLE = true,
    WORKERS = Set("w1"), CRASHES = 2).*
}

// ═════════════════════════════════════════════════════════════════════════════
// 变体 S45：熔断与回退
//
// 对一个下游连着失败到阈值就先不调，打开一段时间后放少量试探。框架固定「问闸、调、
// 回报、打开、走备用、半开、定案」。这里三到四次调用、一到两台机器。「打开满一段时间」
// 是一个随时可能发生的动作。打开间隔递增（R7）只在启动时查有没有上限。
// ═════════════════════════════════════════════════════════════════════════════

module CircuitBreaker {

  // ───────────── 业务填的 ─────────────
  const THRESHOLD: int       // 连续失败几次打开
  const PROBES: int          // 半开放几个
  const TIMEOUT: int         // 时限，0 表示没填
  const OPEN_FOR: int        // 打开多久
  const IRREVERSIBLE: bool   // 被保护的是撤不回的操作（扣款、发货）
  const FALLBACK_AS_DONE: bool // 备用结果是「当作成功」

  // ───────────── 落地时要定的事 ─────────────
  const SHARED: bool            // 几台机器共用一份闸状态（否则各记各的、在内存里）
  const FRESH_EACH_CALL: bool   // 每次请求新建一个熔断器
  const CHECK_GATE: bool        // 调用前看闸
  const ATOMIC_ADMIT: bool      // 查名额和占名额是一步
  const CHECK_GENERATION: bool  // 丢掉闸换过状态以后才回来的旧结果
  const REJECT_COUNTS_AS: str   // 业务拒绝记成 "neutral" 不算 | "fail" | "ok"
  const FAIL_SEEN_AS_OK: bool   // 备用结果包在熔断器里面，失败的调用在闸看来是成功
  const RETURN_SLOT: bool       // 试探记「不算」时还名额
  const ENFORCE_TIMEOUT: bool   // 调用方自己掐时间
  const REPORT_ON_TIMEOUT: bool // 超时这个出口也回报
  const DROP_LATE: bool         // 超时记过败以后，迟到的结果丢掉
  const SLOT_TTL: bool          // 试探名额带过期时间
  const TTL_AFTER_TIMEOUT: bool // 过期时间长于时限，只收得到没人拿着的名额
  const ALL_PROBES_MUST_PASS: bool // 全部试探成功才关（否则先回来的那个定案）
  const CALLS: Set[str]
  const NODES: Set[str]
  const CRASHES: int

  // R13、R12
  pure val wellFormed = and {
    THRESHOLD > 0, PROBES > 0, TIMEOUT > 0, OPEN_FOR > 0,
    IRREVERSIBLE implies not(FALLBACK_AS_DONE),
  }

  type Breaker = { mode: str, fails: int, gen: int, slots: int, oks: int }  // closed | open | half
  type Call = { phase: str, node: str, gen: int, probe: bool, seen: int }
    // new | asked | out | hung | timedout | done | fallback

  type State = {
    br: str -> Breaker,
    c: str -> Call,
    failRun: int,            // 裁判记的：这个下游自上次真成功、上次打开以来真失败了几次
    falseOpen: bool,
    badClose: bool,
    sentWhileOpen: bool,
    ignoredProbeFail: bool,
    crashesLeft: int,
  }

  var s: State

  pure val closedBreaker = { mode: "closed", fails: 0, gen: 0, slots: 0, oks: 0 }

  action init = s' = {
    br: NODES.mapBy(n => closedBreaker),
    c: CALLS.mapBy(x => { phase: "new", node: "n1", gen: 0, probe: false, seen: 0 }),
    failRun: 0, falseOpen: false, badClose: false, sentWhileOpen: false, ignoredProbeFail: false,
    crashesLeft: CRASHES,
  }

  pure def key(node: str): str = if (SHARED) "n1" else node

  pure def send(t: State, x: str, node: str, gen: int, probe: bool, seen: int): State = {
    val b = t.br.get(key(node))
    val b2 = if (probe) { ...b, slots: seen + 1 } else b
    { ...t, br: t.br.set(key(node), b2),
      c: t.c.set(x, { phase: "out", node: node, gen: gen, probe: probe, seen: 0 }),
      sentWhileOpen: t.sentWhileOpen or b.mode == "open" }
  }

  // 第 1 步：问闸。开着走备用（第 4 步）；半开只放固定个数
  action ask = {
    nondet x = CALLS.oneOf()
    nondet node = NODES.oneOf()
    val b = s.br.get(key(node))
    val probe = b.mode == "half"
    val refused = CHECK_GATE and (b.mode == "open" or (probe and b.slots >= PROBES))
    all {
      s.c.get(x).phase == "new",
      s' = if (refused)
             { ...s, c: s.c.set(x, { ...s.c.get(x), phase: "fallback" }) }
           else if (ATOMIC_ADMIT) send(s, x, node, b.gen, probe, b.slots)
           else { ...s, c: s.c.set(x, { phase: "asked", node: node, gen: b.gen, probe: probe, seen: b.slots }) },
    }
  }

  // 坏写法：按刚才看到的名额数去占
  action goAfterAsk = {
    nondet x = CALLS.oneOf()
    val me = s.c.get(x)
    all { me.phase == "asked", s' = send(s, x, me.node, me.gen, me.probe, me.seen) }
  }

  // 第 2、3、6 步：回报。real 是按卡上归类应得的结果："ok" | "fail" | "reject"
  pure def report(t: State, x: str, real: str): State = {
    val me = t.c.get(x)
    val k = key(me.node)
    val b = t.br.get(k)
    val stale = me.gen != b.gen
    // 闸看到的结果
    val seen = if (real == "reject") REJECT_COUNTS_AS
               else if (real == "fail" and FAIL_SEEN_AS_OK) "ok"
               else if (real == "fail") "fail" else "ok"
    val failRun = if (stale or b.mode != "closed") t.failRun
              else if (real == "fail") t.failRun + 1
              else if (real == "ok") 0
              else t.failRun
    val t1 = { ...t, failRun: failRun,
               ignoredProbeFail: t.ignoredProbeFail
                 or (stale and me.probe and real == "fail" and b.mode == "closed") }
    val fails = (if (FRESH_EACH_CALL) 0 else b.fails) + 1
    val reopened = { mode: "open", fails: 0, gen: b.gen + 1, slots: 0, oks: 0 }
    val closed = { ...closedBreaker, gen: b.gen + 1 }
    if (CHECK_GENERATION and stale) t1
    else if (seen == "neutral")
      (if (me.probe and RETURN_SLOT and b.mode == "half" and b.slots > 0)
         { ...t1, br: t1.br.set(k, { ...b, slots: b.slots - 1 }) }
       else t1)
    else if (seen == "ok")
      (if (b.mode == "closed") { ...t1, br: t1.br.set(k, { ...b, fails: 0 }) }
       else if (ALL_PROBES_MUST_PASS and b.mode == "half" and b.oks + 1 < PROBES)
         { ...t1, br: t1.br.set(k, { ...b, oks: b.oks + 1 }) }
       else { ...t1, br: t1.br.set(k, closed), badClose: t1.badClose or not(me.probe), failRun: 0 })
    else
      (if (b.mode == "closed")
         (if (fails >= THRESHOLD)
            { ...t1, br: t1.br.set(k, reopened), falseOpen: t1.falseOpen or failRun < THRESHOLD, failRun: 0 }
          else { ...t1, br: t1.br.set(k, { ...b, fails: fails }) })
       else if (b.mode == "half") { ...t1, br: t1.br.set(k, reopened), failRun: 0 }
       else t1)
  }

  pure def setPhase(t: State, x: str, p: str): State =
    { ...t, c: t.c.set(x, { ...t.c.get(x), phase: p }) }

  action reply = {
    nondet x = CALLS.oneOf()
    nondet r = Set("ok", "fail", "reject").oneOf()
    all {
      s.c.get(x).phase == "out",
      s' = setPhase(report(s, x, r), x, "done"),
    }
  }

  // 下游不回话
  action hang = {
    nondet x = CALLS.oneOf()
    all { s.c.get(x).phase == "out", s' = setPhase(s, x, "hung") }
  }

  action timeout = {
    nondet x = CALLS.oneOf()
    all {
      ENFORCE_TIMEOUT, s.c.get(x).phase == "hung",
      s' = setPhase(if (REPORT_ON_TIMEOUT) report(s, x, "fail")
                    // 没回报：闸不知道，裁判照记
                    else { ...s, failRun: s.failRun + (if (s.c.get(x).gen == s.br.get(key(s.c.get(x).node)).gen
                                                         and s.br.get(key(s.c.get(x).node)).mode == "closed") 1 else 0) },
                    x, "timedout"),
    }
  }

  // 超过时限以后结果又回来了
  action lateReply = {
    nondet x = CALLS.oneOf()
    all {
      not(DROP_LATE), s.c.get(x).phase == "timedout",
      // 按卡上它已经记过败了，裁判不因为它清零
      s' = setPhase({ ...report(s, x, "ok"), failRun: s.failRun }, x, "done"),
    }
  }

  // 第 5 步：打开满一段时间
  action cooldown = {
    nondet n = NODES.oneOf()
    val b = s.br.get(n)
    all {
      b.mode == "open",
      s' = { ...s, br: s.br.set(n, { mode: "half", fails: 0, gen: b.gen + 1, slots: 0, oks: 0 }) },
    }
  }

  // 一个名额还有没有人拿着、并且迟早会交回来
  pure def holders(t: State, k: str): Set[str] = CALLS.filter(x => {
    val me = t.c.get(x)
    and {
      me.probe, key(me.node) == k, me.gen == t.br.get(k).gen,
      me.phase == "out" or (me.phase == "hung" and ENFORCE_TIMEOUT),
    }
  })

  action expireSlot = {
    nondet n = NODES.oneOf()
    val b = s.br.get(n)
    all {
      SLOT_TTL, b.mode == "half", b.slots > 0,
      b.slots > holders(s, n).size() or not(TTL_AFTER_TIMEOUT),
      s' = { ...s, br: s.br.set(n, { ...b, slots: b.slots - 1 }) },
    }
  }

  // 拿着调用的那个进程没了：不回报。内存里的闸跟着归零
  action crash = {
    nondet x = CALLS.oneOf()
    val me = s.c.get(x)
    val k = key(me.node)
    all {
      s.crashesLeft > 0, me.phase == "out" or me.phase == "hung",
      s' = { ...setPhase(s, x, "done"), crashesLeft: s.crashesLeft - 1,
             br: if (SHARED) s.br
                 else s.br.set(k, { ...closedBreaker, gen: s.br.get(k).gen + 1 }),
             // 内存里的闸重启即忘（卡上明说的取舍），裁判也从零数
             failRun: if (SHARED) s.failRun else 0 },
    }
  }

  action step = any {
    ask, goAfterAsk, reply, hang, timeout, lateReply, cooldown, expireSlot, crash,
    s' = s,
  }

  // ───────────── 规则 ─────────────

  /// R1、R4、R5：下游真失败累计到阈值，闸一定打开过
  val opensAfterThreshold = s.failRun < THRESHOLD
  /// R4：不是下游的错不该把闸打开
  val opensOnlyOnRealFailure = not(s.falseOpen)
  /// R2：开着时不发
  val noSendWhileOpen = not(s.sentWhileOpen)
  /// R10：在途的试探不超过定好的个数（算上所有机器）
  val probeBound = CALLS.filter(x => {
    val me = s.c.get(x)
    and { me.probe, me.phase == "out" or me.phase == "hung", me.gen == s.br.get(key(me.node)).gen }
  }).size() <= PROBES
  /// R8：只有试探的结果能关闸
  val onlyProbeCloses = not(s.badClose)
  /// 第 6 步「试探败了，重新打开」：不能有败了的试探被当旧结果丢掉而闸照样关上
  val noIgnoredProbeFailure = not(s.ignoredProbeFail)
  /// R6、R10、「进程中途没了」：半开不会永远卡住
  val notStuckHalfOpen = NODES.forall(n => {
    val b = s.br.get(n)
    not(b.mode == "half" and b.slots >= PROBES and holders(s, n).size() == 0 and not(SLOT_TTL))
  })
  /// R11：下游不回话时，时限总能到点（问题出在没人掐时间）
  val hungCallsGetCut = ENFORCE_TIMEOUT or CALLS.forall(x => s.c.get(x).phase != "hung")

  val allRules = and {
    opensAfterThreshold, opensOnlyOnRealFailure, noSendWhileOpen, probeBound, onlyProbeCloses,
    noIgnoredProbeFailure, notStuckHalfOpen, hungCallsGetCut,
  }
}

// S45 的实例。S45_ok 各记各的、单机；S45_ok_shared 两台机器共用一份。
module S45_ok {
  import CircuitBreaker(THRESHOLD = 2, PROBES = 1, TIMEOUT = 1, OPEN_FOR = 1, IRREVERSIBLE = true,
    FALLBACK_AS_DONE = false, SHARED = false, FRESH_EACH_CALL = false, CHECK_GATE = true,
    ATOMIC_ADMIT = true, CHECK_GENERATION = true, REJECT_COUNTS_AS = "neutral",
    FAIL_SEEN_AS_OK = false, RETURN_SLOT = true, ENFORCE_TIMEOUT = true, REPORT_ON_TIMEOUT = true,
    DROP_LATE = true, SLOT_TTL = false, TTL_AFTER_TIMEOUT = true, ALL_PROBES_MUST_PASS = false,
    CALLS = Set("c1", "c2", "c3"), NODES = Set("n1"), CRASHES = 1).*
}
module S45_ok_shared {
  import CircuitBreaker(THRESHOLD = 2, PROBES = 1, TIMEOUT = 1, OPEN_FOR = 1, IRREVERSIBLE = true,
    FALLBACK_AS_DONE = false, SHARED = true, FRESH_EACH_CALL = false, CHECK_GATE = true,
    ATOMIC_ADMIT = true, CHECK_GENERATION = true, REJECT_COUNTS_AS = "neutral",
    FAIL_SEEN_AS_OK = false, RETURN_SLOT = true, ENFORCE_TIMEOUT = true, REPORT_ON_TIMEOUT = true,
    DROP_LATE = true, SLOT_TTL = true, TTL_AFTER_TIMEOUT = true, ALL_PROBES_MUST_PASS = false,
    CALLS = Set("c1", "c2", "c3"), NODES = Set("n1", "n2"), CRASHES = 1).*
}
module S45_bad_no_timeout_value {
  import CircuitBreaker(THRESHOLD = 2, PROBES = 1, TIMEOUT = 0, OPEN_FOR = 1, IRREVERSIBLE = true,
    FALLBACK_AS_DONE = false, SHARED = false, FRESH_EACH_CALL = false, CHECK_GATE = true,
    ATOMIC_ADMIT = true, CHECK_GENERATION = true, REJECT_COUNTS_AS = "neutral",
    FAIL_SEEN_AS_OK = false, RETURN_SLOT = true, ENFORCE_TIMEOUT = true, REPORT_ON_TIMEOUT = true,
    DROP_LATE = true, SLOT_TTL = false, TTL_AFTER_TIMEOUT = true, ALL_PROBES_MUST_PASS = false,
    CALLS = Set("c1", "c2", "c3"), NODES = Set("n1"), CRASHES = 1).*
}
module S45_bad_fallback_done {
  import CircuitBreaker(THRESHOLD = 2, PROBES = 1, TIMEOUT = 1, OPEN_FOR = 1, IRREVERSIBLE = true,
    FALLBACK_AS_DONE = true, SHARED = false, FRESH_EACH_CALL = false, CHECK_GATE = true,
    ATOMIC_ADMIT = true, CHECK_GENERATION = true, REJECT_COUNTS_AS = "neutral",
    FAIL_SEEN_AS_OK = false, RETURN_SLOT = true, ENFORCE_TIMEOUT = true, REPORT_ON_TIMEOUT = true,
    DROP_LATE = true, SLOT_TTL = false, TTL_AFTER_TIMEOUT = true, ALL_PROBES_MUST_PASS = false,
    CALLS = Set("c1", "c2", "c3"), NODES = Set("n1"), CRASHES = 1).*
}
module S45_fresh_each_call {
  import CircuitBreaker(THRESHOLD = 2, PROBES = 1, TIMEOUT = 1, OPEN_FOR = 1, IRREVERSIBLE = true,
    FALLBACK_AS_DONE = false, SHARED = false, FRESH_EACH_CALL = true, CHECK_GATE = true,
    ATOMIC_ADMIT = true, CHECK_GENERATION = true, REJECT_COUNTS_AS = "neutral",
    FAIL_SEEN_AS_OK = false, RETURN_SLOT = true, ENFORCE_TIMEOUT = true, REPORT_ON_TIMEOUT = true,
    DROP_LATE = true, SLOT_TTL = false, TTL_AFTER_TIMEOUT = true, ALL_PROBES_MUST_PASS = false,
    CALLS = Set("c1", "c2", "c3"), NODES = Set("n1"), CRASHES = 0).*
}
module S45_per_node {
  import CircuitBreaker(THRESHOLD = 2, PROBES = 1, TIMEOUT = 1, OPEN_FOR = 1, IRREVERSIBLE = true,
    FALLBACK_AS_DONE = false, SHARED = false, FRESH_EACH_CALL = false, CHECK_GATE = true,
    ATOMIC_ADMIT = true, CHECK_GENERATION = true, REJECT_COUNTS_AS = "neutral",
    FAIL_SEEN_AS_OK = false, RETURN_SLOT = true, ENFORCE_TIMEOUT = true, REPORT_ON_TIMEOUT = true,
    DROP_LATE = true, SLOT_TTL = false, TTL_AFTER_TIMEOUT = true, ALL_PROBES_MUST_PASS = false,
    CALLS = Set("c1", "c2", "c3"), NODES = Set("n1", "n2"), CRASHES = 0).*
}
module S45_no_gate {
  import CircuitBreaker(THRESHOLD = 2, PROBES = 1, TIMEOUT = 1, OPEN_FOR = 1, IRREVERSIBLE = true,
    FALLBACK_AS_DONE = false, SHARED = false, FRESH_EACH_CALL = false, CHECK_GATE = false,
    ATOMIC_ADMIT = true, CHECK_GENERATION = true, REJECT_COUNTS_AS = "neutral",
    FAIL_SEEN_AS_OK = false, RETURN_SLOT = true, ENFORCE_TIMEOUT = true, REPORT_ON_TIMEOUT = true,
    DROP_LATE = true, SLOT_TTL = false, TTL_AFTER_TIMEOUT = true, ALL_PROBES_MUST_PASS = false,
    CALLS = Set("c1", "c2", "c3"), NODES = Set("n1"), CRASHES = 0).*
}
module S45_check_then_probe {
  import CircuitBreaker(THRESHOLD = 1, PROBES = 1, TIMEOUT = 1, OPEN_FOR = 1, IRREVERSIBLE = true,
    FALLBACK_AS_DONE = false, SHARED = false, FRESH_EACH_CALL = false, CHECK_GATE = true,
    ATOMIC_ADMIT = false, CHECK_GENERATION = true, REJECT_COUNTS_AS = "neutral",
    FAIL_SEEN_AS_OK = false, RETURN_SLOT = true, ENFORCE_TIMEOUT = true, REPORT_ON_TIMEOUT = true,
    DROP_LATE = true, SLOT_TTL = false, TTL_AFTER_TIMEOUT = true, ALL_PROBES_MUST_PASS = false,
    CALLS = Set("c1", "c2", "c3"), NODES = Set("n1"), CRASHES = 0).*
}
module S45_old_results_count {
  import CircuitBreaker(THRESHOLD = 2, PROBES = 1, TIMEOUT = 1, OPEN_FOR = 1, IRREVERSIBLE = true,
    FALLBACK_AS_DONE = false, SHARED = false, FRESH_EACH_CALL = false, CHECK_GATE = true,
    ATOMIC_ADMIT = true, CHECK_GENERATION = false, REJECT_COUNTS_AS = "neutral",
    FAIL_SEEN_AS_OK = false, RETURN_SLOT = true, ENFORCE_TIMEOUT = true, REPORT_ON_TIMEOUT = true,
    DROP_LATE = true, SLOT_TTL = false, TTL_AFTER_TIMEOUT = true, ALL_PROBES_MUST_PASS = false,
    CALLS = Set("c1", "c2", "c3"), NODES = Set("n1"), CRASHES = 0).*
}
module S45_reject_as_fail {
  import CircuitBreaker(THRESHOLD = 2, PROBES = 1, TIMEOUT = 1, OPEN_FOR = 1, IRREVERSIBLE = true,
    FALLBACK_AS_DONE = false, SHARED = false, FRESH_EACH_CALL = false, CHECK_GATE = true,
    ATOMIC_ADMIT = true, CHECK_GENERATION = true, REJECT_COUNTS_AS = "fail",
    FAIL_SEEN_AS_OK = false, RETURN_SLOT = true, ENFORCE_TIMEOUT = true, REPORT_ON_TIMEOUT = true,
    DROP_LATE = true, SLOT_TTL = false, TTL_AFTER_TIMEOUT = true, ALL_PROBES_MUST_PASS = false,
    CALLS = Set("c1", "c2", "c3"), NODES = Set("n1"), CRASHES = 0).*
}
module S45_reject_as_ok {
  import CircuitBreaker(THRESHOLD = 2, PROBES = 1, TIMEOUT = 1, OPEN_FOR = 1, IRREVERSIBLE = true,
    FALLBACK_AS_DONE = false, SHARED = false, FRESH_EACH_CALL = false, CHECK_GATE = true,
    ATOMIC_ADMIT = true, CHECK_GENERATION = true, REJECT_COUNTS_AS = "ok",
    FAIL_SEEN_AS_OK = false, RETURN_SLOT = true, ENFORCE_TIMEOUT = true, REPORT_ON_TIMEOUT = true,
    DROP_LATE = true, SLOT_TTL = false, TTL_AFTER_TIMEOUT = true, ALL_PROBES_MUST_PASS = false,
    CALLS = Set("c1", "c2", "c3"), NODES = Set("n1"), CRASHES = 0).*
}
module S45_fallback_as_success {
  import CircuitBreaker(THRESHOLD = 2, PROBES = 1, TIMEOUT = 1, OPEN_FOR = 1, IRREVERSIBLE = true,
    FALLBACK_AS_DONE = false, SHARED = false, FRESH_EACH_CALL = false, CHECK_GATE = true,
    ATOMIC_ADMIT = true, CHECK_GENERATION = true, REJECT_COUNTS_AS = "neutral",
    FAIL_SEEN_AS_OK = true, RETURN_SLOT = true, ENFORCE_TIMEOUT = true, REPORT_ON_TIMEOUT = true,
    DROP_LATE = true, SLOT_TTL = false, TTL_AFTER_TIMEOUT = true, ALL_PROBES_MUST_PASS = false,
    CALLS = Set("c1", "c2", "c3"), NODES = Set("n1"), CRASHES = 0).*
}
module S45_neutral_keeps_slot {
  import CircuitBreaker(THRESHOLD = 2, PROBES = 1, TIMEOUT = 1, OPEN_FOR = 1, IRREVERSIBLE = true,
    FALLBACK_AS_DONE = false, SHARED = false, FRESH_EACH_CALL = false, CHECK_GATE = true,
    ATOMIC_ADMIT = true, CHECK_GENERATION = true, REJECT_COUNTS_AS = "neutral",
    FAIL_SEEN_AS_OK = false, RETURN_SLOT = false, ENFORCE_TIMEOUT = true, REPORT_ON_TIMEOUT = true,
    DROP_LATE = true, SLOT_TTL = false, TTL_AFTER_TIMEOUT = true, ALL_PROBES_MUST_PASS = false,
    CALLS = Set("c1", "c2", "c3"), NODES = Set("n1"), CRASHES = 0).*
}
module S45_no_timeout {
  import CircuitBreaker(THRESHOLD = 2, PROBES = 1, TIMEOUT = 1, OPEN_FOR = 1, IRREVERSIBLE = true,
    FALLBACK_AS_DONE = false, SHARED = false, FRESH_EACH_CALL = false, CHECK_GATE = true,
    ATOMIC_ADMIT = true, CHECK_GENERATION = true, REJECT_COUNTS_AS = "neutral",
    FAIL_SEEN_AS_OK = false, RETURN_SLOT = true, ENFORCE_TIMEOUT = false, REPORT_ON_TIMEOUT = true,
    DROP_LATE = true, SLOT_TTL = false, TTL_AFTER_TIMEOUT = true, ALL_PROBES_MUST_PASS = false,
    CALLS = Set("c1", "c2", "c3"), NODES = Set("n1"), CRASHES = 0).*
}
module S45_timeout_not_reported {
  import CircuitBreaker(THRESHOLD = 2, PROBES = 1, TIMEOUT = 1, OPEN_FOR = 1, IRREVERSIBLE = true,
    FALLBACK_AS_DONE = false, SHARED = false, FRESH_EACH_CALL = false, CHECK_GATE = true,
    ATOMIC_ADMIT = true, CHECK_GENERATION = true, REJECT_COUNTS_AS = "neutral",
    FAIL_SEEN_AS_OK = false, RETURN_SLOT = true, ENFORCE_TIMEOUT = true, REPORT_ON_TIMEOUT = false,
    DROP_LATE = true, SLOT_TTL = false, TTL_AFTER_TIMEOUT = true, ALL_PROBES_MUST_PASS = false,
    CALLS = Set("c1", "c2", "c3"), NODES = Set("n1"), CRASHES = 0).*
}
module S45_late_counted {
  import CircuitBreaker(THRESHOLD = 2, PROBES = 1, TIMEOUT = 1, OPEN_FOR = 1, IRREVERSIBLE = true,
    FALLBACK_AS_DONE = false, SHARED = false, FRESH_EACH_CALL = false, CHECK_GATE = true,
    ATOMIC_ADMIT = true, CHECK_GENERATION = true, REJECT_COUNTS_AS = "neutral",
    FAIL_SEEN_AS_OK = false, RETURN_SLOT = true, ENFORCE_TIMEOUT = true, REPORT_ON_TIMEOUT = true,
    DROP_LATE = false, SLOT_TTL = false, TTL_AFTER_TIMEOUT = true, ALL_PROBES_MUST_PASS = false,
    CALLS = Set("c1", "c2", "c3"), NODES = Set("n1"), CRASHES = 0).*
}
module S45_shared_no_ttl {
  import CircuitBreaker(THRESHOLD = 2, PROBES = 1, TIMEOUT = 1, OPEN_FOR = 1, IRREVERSIBLE = true,
    FALLBACK_AS_DONE = false, SHARED = true, FRESH_EACH_CALL = false, CHECK_GATE = true,
    ATOMIC_ADMIT = true, CHECK_GENERATION = true, REJECT_COUNTS_AS = "neutral",
    FAIL_SEEN_AS_OK = false, RETURN_SLOT = true, ENFORCE_TIMEOUT = true, REPORT_ON_TIMEOUT = true,
    DROP_LATE = true, SLOT_TTL = false, TTL_AFTER_TIMEOUT = true, ALL_PROBES_MUST_PASS = false,
    CALLS = Set("c1", "c2", "c3"), NODES = Set("n1", "n2"), CRASHES = 1).*
}
module S45_shared_short_ttl {
  import CircuitBreaker(THRESHOLD = 1, PROBES = 1, TIMEOUT = 1, OPEN_FOR = 1, IRREVERSIBLE = true,
    FALLBACK_AS_DONE = false, SHARED = true, FRESH_EACH_CALL = false, CHECK_GATE = true,
    ATOMIC_ADMIT = true, CHECK_GENERATION = true, REJECT_COUNTS_AS = "neutral",
    FAIL_SEEN_AS_OK = false, RETURN_SLOT = true, ENFORCE_TIMEOUT = true, REPORT_ON_TIMEOUT = true,
    DROP_LATE = true, SLOT_TTL = true, TTL_AFTER_TIMEOUT = false, ALL_PROBES_MUST_PASS = false,
    CALLS = Set("c1", "c2", "c3"), NODES = Set("n1", "n2"), CRASHES = 0).*
}
module S45_two_probes_first_wins {
  import CircuitBreaker(THRESHOLD = 1, PROBES = 2, TIMEOUT = 1, OPEN_FOR = 1, IRREVERSIBLE = true,
    FALLBACK_AS_DONE = false, SHARED = false, FRESH_EACH_CALL = false, CHECK_GATE = true,
    ATOMIC_ADMIT = true, CHECK_GENERATION = true, REJECT_COUNTS_AS = "neutral",
    FAIL_SEEN_AS_OK = false, RETURN_SLOT = true, ENFORCE_TIMEOUT = true, REPORT_ON_TIMEOUT = true,
    DROP_LATE = true, SLOT_TTL = false, TTL_AFTER_TIMEOUT = true, ALL_PROBES_MUST_PASS = false,
    CALLS = Set("c1", "c2", "c3"), NODES = Set("n1"), CRASHES = 0).*
}
module S45_two_probes_all_pass {
  import CircuitBreaker(THRESHOLD = 1, PROBES = 2, TIMEOUT = 1, OPEN_FOR = 1, IRREVERSIBLE = true,
    FALLBACK_AS_DONE = false, SHARED = false, FRESH_EACH_CALL = false, CHECK_GATE = true,
    ATOMIC_ADMIT = true, CHECK_GENERATION = true, REJECT_COUNTS_AS = "neutral",
    FAIL_SEEN_AS_OK = false, RETURN_SLOT = true, ENFORCE_TIMEOUT = true, REPORT_ON_TIMEOUT = true,
    DROP_LATE = true, SLOT_TTL = false, TTL_AFTER_TIMEOUT = true, ALL_PROBES_MUST_PASS = true,
    CALLS = Set("c1", "c2", "c3"), NODES = Set("n1"), CRASHES = 0).*
}
module S45_per_node_probes {
  import CircuitBreaker(THRESHOLD = 1, PROBES = 1, TIMEOUT = 1, OPEN_FOR = 1, IRREVERSIBLE = true,
    FALLBACK_AS_DONE = false, SHARED = false, FRESH_EACH_CALL = false, CHECK_GATE = true,
    ATOMIC_ADMIT = true, CHECK_GENERATION = true, REJECT_COUNTS_AS = "neutral",
    FAIL_SEEN_AS_OK = false, RETURN_SLOT = true, ENFORCE_TIMEOUT = true, REPORT_ON_TIMEOUT = true,
    DROP_LATE = true, SLOT_TTL = false, TTL_AFTER_TIMEOUT = true, ALL_PROBES_MUST_PASS = false,
    CALLS = Set("c1", "c2", "c3", "c4"), NODES = Set("n1", "n2"), CRASHES = 0).*
}

// ═════════════════════════════════════════════════════════════════════════════
// 变体 S46：死信转存
//
// 一条试到头还做不成，连原件和原因写进专门的存放处，写成了才确认原件；存放处里的
// 可以重投、放弃。这里一个分区两条消息（按顺序），两个经办人。记录里带什么字段、
// 告警和脱敏（R4、R7、R13）不影响执行顺序，不建模。
// ═════════════════════════════════════════════════════════════════════════════

module DeadLetter {

  // ───────────── 业务填的 ─────────────
  const MAX_TRIES: int          // 总次数（含第一次）
  const HAS_STORE: bool         // 给了存放处（不是只写日志）
  const CAPACITY: int           // 存放处容量

  // ───────────── 落地时要定的事 ─────────────
  const ACK_FIRST: bool         // 先确认原件，再写死信
  const MEMORY_STORE: bool      // 存放处在内存里
  const SAME_TX: bool           // 写死信和失败了的业务处理在同一个事务（跟着回滚）
  const SKIP_ON_WRITE_FAIL: bool // 写不进去就跳过这条
  const DROP_ON_FULL: bool      // 满了就丢
  const KEY_BY_SOURCE: bool     // 编号由出处组成
  const KEEP_STATE: bool        // 同一编号再写不改状态
  const RETRY_PERMANENT: bool   // 确定做不成的也重试
  const INTERRUPT_IS_FAILURE: bool // 停机打断算一次失败
  const PERSIST_TRIES: bool     // 次数跨重启
  const CHECK_STORE_FIRST: bool // 原件再来时，存放处已有这个出处就直接确认、不再处理
  const IDEMPOTENT: bool        // 业务按单号去重
  const CLAIM: str              // 重投占位："versioned" 一步 | "check_then_act" 两步 | "none" 不占
  const CLAIM_EXPIRES: bool     // 占位有期限
  const EXPIRY_ONLY_DEAD: bool  // 期限够长，只接手没人做的
  const RESULT_CHECKS_VERSION: bool // 重投做完写结果时核对版本号
  const FAIL_BACK: bool         // 重投失败改回待处理
  const DISCARD_ONLY_PENDING: bool // 只有待处理的能放弃
  const CRASHES: int

  pure val wellFormed = and { MAX_TRIES >= 1, HAS_STORE, CAPACITY > 0 }

  type Entry = { st: str, ver: int, copies: int }   // none | pending | replaying | replayed | discarded
  type Op = { phase: str, msg: str, ver: int }       // idle | peeked | running

  type State = {
    cursor: int,               // 已确认到第几条
    ph: str,                   // idle | failed（该写死信）| written（写完待确认）| acked（先确认了，还没写）
    tries: int,
    real: str -> int,          // 裁判记的真实尝试次数
    booked: str -> int,
    mainOk: str -> bool,
    e: str -> Entry,
    op: str -> Op,
    sawPermanent: bool,
    retriedPermanent: bool,
    deadByInterrupt: bool,
    regressed: bool,
    bookedAfterDiscard: bool,
    crashesLeft: int,
  }

  var s: State

  pure val MSGS = Set("m1", "m2")
  pure val OPS = Set("x", "y")
  pure def msgAt(i: int): str = if (i == 0) "m1" else "m2"
  pure def idx(m: str): int = if (m == "m1") 0 else 1
  pure def cap(n: int): int = if (n > 3) 3 else n
  pure val none = { st: "none", ver: 0, copies: 0 }

  action init = s' = {
    cursor: 0, ph: "idle", tries: 0,
    real: MSGS.mapBy(m => 0), booked: MSGS.mapBy(m => 0), mainOk: MSGS.mapBy(m => false),
    e: MSGS.mapBy(m => none), op: OPS.mapBy(o => { phase: "idle", msg: "m1", ver: 0 }),
    sawPermanent: false, retriedPermanent: false, deadByInterrupt: false, regressed: false,
    bookedAfterDiscard: false, crashesLeft: CRASHES,
  }

  pure def book(t: State, m: str): State = {
    val n = t.booked.get(m)
    { ...t, booked: t.booked.set(m, if (IDEMPOTENT and n > 0) n else cap(n + 1)) }
  }

  pure def advance(t: State): State = { ...t, cursor: t.cursor + 1, ph: "idle", tries: 0, sawPermanent: false }

  // 一次失败之后：还能试就留在原地，否则去写死信（ACK_FIRST 时先确认）
  pure def failed(t: State, tries: int, giveUp: bool): State =
    if (giveUp or tries >= MAX_TRIES)
      (if (ACK_FIRST) { ...advance(t), ph: "acked" } else { ...t, ph: "failed", tries: tries })
    else { ...t, tries: tries }

  // 第 1 步
  action process = {
    nondet r = Set("ok", "fail", "bookedButError", "permanent", "interrupted").oneOf()
    val m = msgAt(s.cursor)
    val n = s.tries + 1
    val t = { ...s, real: s.real.set(m, cap(s.real.get(m) + 1)),
              retriedPermanent: s.retriedPermanent or s.sawPermanent }
    all {
      s.ph == "idle", s.cursor < 2, s.tries < MAX_TRIES,
      not(CHECK_STORE_FIRST and s.e.get(m).st != "none"),
      s' = if (r == "ok") advance({ ...book(t, m), mainOk: t.mainOk.set(m, true) })
           else if (r == "fail") failed(t, n, false)
           else if (r == "bookedButError") failed(book(t, m), n, false)
           else if (r == "permanent") failed({ ...t, sawPermanent: true }, n, not(RETRY_PERMANENT))
           else if (INTERRUPT_IS_FAILURE)
             failed({ ...t, deadByInterrupt: t.deadByInterrupt or n >= MAX_TRIES }, n, false)
           else s,
    }
  }

  // 原件再来时发现已经存过了
  action ackKnown = {
    val m = msgAt(s.cursor)
    all {
      CHECK_STORE_FIRST, s.ph == "idle", s.cursor < 2, s.e.get(m).st != "none",
      s' = advance(s),
    }
  }

  // 第 2 步：写死信
  action writeDead = {
    nondet writeOk = Set(true, false).oneOf()
    val m = if (s.ph == "acked") msgAt(s.cursor - 1) else msgAt(s.cursor)
    val old = s.e.get(m)
    val full = old.st == "none" and MSGS.filter(x => s.e.get(x).st != "none").size() >= CAPACITY
    val done = if (s.ph == "acked") { ...s, ph: "idle" } else { ...s, ph: "written" }
    val skip = if (s.ph == "acked") { ...s, ph: "idle" } else advance(s)
    val entry =
      if (old.st == "none") { st: "pending", ver: 0, copies: 1 }
      else if (not(KEY_BY_SOURCE)) { ...old, copies: 2 }
      else if (not(KEEP_STATE)) { ...old, st: "pending" }
      else old
    all {
      s.ph == "failed" or s.ph == "acked",
      s' = if (full) (if (DROP_ON_FULL) skip else s)
           else if (not(writeOk)) (if (SKIP_ON_WRITE_FAIL) skip else s)
           else if (SAME_TX) done
           else { ...done, e: done.e.set(m, entry),
                  regressed: s.regressed
                    or (entry.st == "pending" and (old.st == "replayed" or old.st == "discarded")) },
    }
  }

  // 第 3、4 步：写成了才确认
  action ack = all { s.ph == "written", s' = advance(s) }

  // 消费进程没了。处理到一半死的那次尝试也算数
  action crash = {
    nondet midAttempt = Set(true, false).oneOf()
    val m = msgAt(s.cursor)
    val inAttempt = midAttempt and s.ph == "idle" and s.cursor < 2 and s.tries < MAX_TRIES
    val tries = if (not(PERSIST_TRIES)) 0 else if (inAttempt) s.tries + 1 else s.tries
    all {
      s.crashesLeft > 0, s.cursor < 2 or s.ph == "acked",
      s' = { ...s,
        crashesLeft: s.crashesLeft - 1,
        real: if (inAttempt) s.real.set(m, cap(s.real.get(m) + 1)) else s.real,
        ph: if (s.cursor < 2 and tries >= MAX_TRIES) "failed" else "idle",
        tries: tries, sawPermanent: false,
        e: if (MEMORY_STORE) MSGS.mapBy(x => none) else s.e },
    }
  }

  pure def liveHolder(t: State, m: str): bool = OPS.exists(o => {
    val p = t.op.get(o)
    and { p.phase == "running", p.msg == m, p.ver == t.e.get(m).ver }
  })

  pure def claimable(t: State, m: str): bool = or {
    t.e.get(m).st == "pending",
    and {
      t.e.get(m).st == "replaying", CLAIM_EXPIRES,
      not(liveHolder(t, m)) or not(EXPIRY_ONLY_DEAD),
    },
  }

  pure def take(t: State, o: str, m: str): State = {
    val old = t.e.get(m)
    val v = old.ver + 1
    { ...t, e: t.e.set(m, { ...old, st: "replaying", ver: v }),
      op: t.op.set(o, { phase: "running", msg: m, ver: v }),
      regressed: t.regressed or old.st == "replayed" or old.st == "discarded" }
  }

  // 第 6 步：重投先占位
  action claim = {
    nondet o = OPS.oneOf()
    nondet m = MSGS.oneOf()
    all {
      s.op.get(o).phase == "idle", claimable(s, m), s.e.get(m).ver < 3,
      s' = if (CLAIM == "versioned") take(s, o, m)
           else if (CLAIM == "check_then_act")
             { ...s, op: s.op.set(o, { phase: "peeked", msg: m, ver: 0 }) }
           else { ...s, op: s.op.set(o, { phase: "running", msg: m, ver: s.e.get(m).ver }) },
    }
  }

  action goAfterPeek = {
    nondet o = OPS.oneOf()
    val p = s.op.get(o)
    all { p.phase == "peeked", s.e.get(p.msg).ver < 3, s' = take(s, o, p.msg) }
  }

  action replay = {
    nondet o = OPS.oneOf()
    nondet r = Set("ok", "fail", "bookedButError").oneOf()
    val p = s.op.get(o)
    val old = s.e.get(p.msg)
    val t = if (r == "fail") s
            else { ...book(s, p.msg),
                   bookedAfterDiscard: s.bookedAfterDiscard or old.st == "discarded" }
    val newSt = if (r == "ok") "replayed" else if (FAIL_BACK) "pending" else old.st
    val write = not(RESULT_CHECKS_VERSION) or p.ver == old.ver
    val after = if (write) { ...t, e: t.e.set(p.msg, { ...old, st: newSt }),
                             regressed: t.regressed
                               or (newSt == "pending" and (old.st == "replayed" or old.st == "discarded")) }
                else t
    all {
      p.phase == "running",
      s' = { ...after, op: after.op.set(o, { phase: "idle", msg: "m1", ver: 0 }) },
    }
  }

  // 经办人那边的进程没了
  action replayCrash = {
    nondet o = OPS.oneOf()
    all {
      s.crashesLeft > 0, s.op.get(o).phase == "running",
      s' = { ...s, crashesLeft: s.crashesLeft - 1,
             op: s.op.set(o, { phase: "idle", msg: "m1", ver: 0 }) },
    }
  }

  action discard = {
    nondet m = MSGS.oneOf()
    val old = s.e.get(m)
    all {
      old.st == "pending" or (not(DISCARD_ONLY_PENDING) and old.st == "replaying"),
      s' = { ...s, e: s.e.set(m, { ...old, st: "discarded", ver: cap(old.ver + 1) }) },
    }
  }

  action step = any {
    process, ackKnown, writeDead, ack, crash, claim, goAfterPeek, replay, replayCrash, discard,
    s' = s,
  }

  // ───────────── 规则 ─────────────

  /// R1、R2、R5、硬规则 1、2：确认掉的原件，要么做成了，要么在存放处里
  val notLost = MSGS.forall(m =>
    (idx(m) < s.cursor and not(s.ph == "acked" and idx(m) == s.cursor - 1))
      implies (s.booked.get(m) > 0 or s.e.get(m).st != "none"))
  /// R10：一件事只做成一次
  val bookedOnce = MSGS.forall(m => s.booked.get(m) <= 1)
  /// 硬规则 3：次数有上限
  val triesBounded = MSGS.forall(m => s.real.get(m) <= MAX_TRIES)
  /// R3：确定做不成的不重试
  val permanentNotRetried = not(s.retriedPermanent)
  /// R12：停机打断不进死信
  val interruptNotDead = not(s.deadByInterrupt)
  /// R9：同一出处只有一条
  val oneEntryPerSource = MSGS.forall(m => s.e.get(m).copies <= 1)
  /// R9：已重投、已放弃的不会退回去
  val stateNeverRegresses = not(s.regressed)
  /// R11：同一条同一时刻只有一个在重投
  val oneReplayer = MSGS.forall(m =>
    OPS.filter(o => s.op.get(o).phase == "running" and s.op.get(o).msg == m).size() <= 1)
  /// 「重投到一半死」：不会永远停在重投中
  val notStuckReplaying = MSGS.forall(m =>
    not(s.e.get(m).st == "replaying" and not(liveHolder(s, m)) and not(CLAIM_EXPIRES)))
  /// 第 5、6 步：放弃掉的事不会之后又被做了
  val notBookedAfterDiscard = not(s.bookedAfterDiscard)
  /// 「写完、确认之前死」：主流程已经做成的，不该还挂着待处理。单独查，不放进 allRules
  val noStalePending = MSGS.forall(m => not(s.mainOk.get(m) and s.e.get(m).st == "pending"))

  val allRules = and {
    notLost, bookedOnce, triesBounded, permanentNotRetried, interruptNotDead, oneEntryPerSource,
    stateNeverRegresses, oneReplayer, notStuckReplaying, notBookedAfterDiscard,
  }
}

// S46 的实例。S46_ok 是卡上全做对的写法（外加下面查出来的两条：写结果核对版本号、只放弃待处理的）。
module S46_ok {
  import DeadLetter(MAX_TRIES = 2, HAS_STORE = true, CAPACITY = 2, ACK_FIRST = false,
    MEMORY_STORE = false, SAME_TX = false, SKIP_ON_WRITE_FAIL = false, DROP_ON_FULL = false,
    KEY_BY_SOURCE = true, KEEP_STATE = true, RETRY_PERMANENT = false, INTERRUPT_IS_FAILURE = false,
    PERSIST_TRIES = true, CHECK_STORE_FIRST = false, IDEMPOTENT = true, CLAIM = "versioned",
    CLAIM_EXPIRES = true, EXPIRY_ONLY_DEAD = true, RESULT_CHECKS_VERSION = true, FAIL_BACK = true,
    DISCARD_ONLY_PENDING = true, CRASHES = 1).*
}
module S46_bad_log_only {
  import DeadLetter(MAX_TRIES = 2, HAS_STORE = false, CAPACITY = 2, ACK_FIRST = false,
    MEMORY_STORE = false, SAME_TX = false, SKIP_ON_WRITE_FAIL = false, DROP_ON_FULL = false,
    KEY_BY_SOURCE = true, KEEP_STATE = true, RETRY_PERMANENT = false, INTERRUPT_IS_FAILURE = false,
    PERSIST_TRIES = true, CHECK_STORE_FIRST = false, IDEMPOTENT = true, CLAIM = "versioned",
    CLAIM_EXPIRES = true, EXPIRY_ONLY_DEAD = true, RESULT_CHECKS_VERSION = true, FAIL_BACK = true,
    DISCARD_ONLY_PENDING = true, CRASHES = 1).*
}
module S46_ack_first {
  import DeadLetter(MAX_TRIES = 2, HAS_STORE = true, CAPACITY = 2, ACK_FIRST = true,
    MEMORY_STORE = false, SAME_TX = false, SKIP_ON_WRITE_FAIL = false, DROP_ON_FULL = false,
    KEY_BY_SOURCE = true, KEEP_STATE = true, RETRY_PERMANENT = false, INTERRUPT_IS_FAILURE = false,
    PERSIST_TRIES = true, CHECK_STORE_FIRST = false, IDEMPOTENT = true, CLAIM = "versioned",
    CLAIM_EXPIRES = true, EXPIRY_ONLY_DEAD = true, RESULT_CHECKS_VERSION = true, FAIL_BACK = true,
    DISCARD_ONLY_PENDING = true, CRASHES = 1).*
}
module S46_memory_store {
  import DeadLetter(MAX_TRIES = 2, HAS_STORE = true, CAPACITY = 2, ACK_FIRST = false,
    MEMORY_STORE = true, SAME_TX = false, SKIP_ON_WRITE_FAIL = false, DROP_ON_FULL = false,
    KEY_BY_SOURCE = true, KEEP_STATE = true, RETRY_PERMANENT = false, INTERRUPT_IS_FAILURE = false,
    PERSIST_TRIES = true, CHECK_STORE_FIRST = false, IDEMPOTENT = true, CLAIM = "versioned",
    CLAIM_EXPIRES = true, EXPIRY_ONLY_DEAD = true, RESULT_CHECKS_VERSION = true, FAIL_BACK = true,
    DISCARD_ONLY_PENDING = true, CRASHES = 1).*
}
module S46_same_tx {
  import DeadLetter(MAX_TRIES = 2, HAS_STORE = true, CAPACITY = 2, ACK_FIRST = false,
    MEMORY_STORE = false, SAME_TX = true, SKIP_ON_WRITE_FAIL = false, DROP_ON_FULL = false,
    KEY_BY_SOURCE = true, KEEP_STATE = true, RETRY_PERMANENT = false, INTERRUPT_IS_FAILURE = false,
    PERSIST_TRIES = true, CHECK_STORE_FIRST = false, IDEMPOTENT = true, CLAIM = "versioned",
    CLAIM_EXPIRES = true, EXPIRY_ONLY_DEAD = true, RESULT_CHECKS_VERSION = true, FAIL_BACK = true,
    DISCARD_ONLY_PENDING = true, CRASHES = 0).*
}
module S46_skip_on_write_fail {
  import DeadLetter(MAX_TRIES = 2, HAS_STORE = true, CAPACITY = 2, ACK_FIRST = false,
    MEMORY_STORE = false, SAME_TX = false, SKIP_ON_WRITE_FAIL = true, DROP_ON_FULL = false,
    KEY_BY_SOURCE = true, KEEP_STATE = true, RETRY_PERMANENT = false, INTERRUPT_IS_FAILURE = false,
    PERSIST_TRIES = true, CHECK_STORE_FIRST = false, IDEMPOTENT = true, CLAIM = "versioned",
    CLAIM_EXPIRES = true, EXPIRY_ONLY_DEAD = true, RESULT_CHECKS_VERSION = true, FAIL_BACK = true,
    DISCARD_ONLY_PENDING = true, CRASHES = 0).*
}
module S46_drop_on_full {
  import DeadLetter(MAX_TRIES = 2, HAS_STORE = true, CAPACITY = 1, ACK_FIRST = false,
    MEMORY_STORE = false, SAME_TX = false, SKIP_ON_WRITE_FAIL = false, DROP_ON_FULL = true,
    KEY_BY_SOURCE = true, KEEP_STATE = true, RETRY_PERMANENT = false, INTERRUPT_IS_FAILURE = false,
    PERSIST_TRIES = true, CHECK_STORE_FIRST = false, IDEMPOTENT = true, CLAIM = "versioned",
    CLAIM_EXPIRES = true, EXPIRY_ONLY_DEAD = true, RESULT_CHECKS_VERSION = true, FAIL_BACK = true,
    DISCARD_ONLY_PENDING = true, CRASHES = 0).*
}
module S46_full_stops {
  import DeadLetter(MAX_TRIES = 2, HAS_STORE = true, CAPACITY = 1, ACK_FIRST = false,
    MEMORY_STORE = false, SAME_TX = false, SKIP_ON_WRITE_FAIL = false, DROP_ON_FULL = false,
    KEY_BY_SOURCE = true, KEEP_STATE = true, RETRY_PERMANENT = false, INTERRUPT_IS_FAILURE = false,
    PERSIST_TRIES = true, CHECK_STORE_FIRST = false, IDEMPOTENT = true, CLAIM = "versioned",
    CLAIM_EXPIRES = true, EXPIRY_ONLY_DEAD = true, RESULT_CHECKS_VERSION = true, FAIL_BACK = true,
    DISCARD_ONLY_PENDING = true, CRASHES = 1).*
}
module S46_new_id_each_write {
  import DeadLetter(MAX_TRIES = 2, HAS_STORE = true, CAPACITY = 2, ACK_FIRST = false,
    MEMORY_STORE = false, SAME_TX = false, SKIP_ON_WRITE_FAIL = false, DROP_ON_FULL = false,
    KEY_BY_SOURCE = false, KEEP_STATE = true, RETRY_PERMANENT = false, INTERRUPT_IS_FAILURE = false,
    PERSIST_TRIES = true, CHECK_STORE_FIRST = false, IDEMPOTENT = true, CLAIM = "versioned",
    CLAIM_EXPIRES = true, EXPIRY_ONLY_DEAD = true, RESULT_CHECKS_VERSION = true, FAIL_BACK = true,
    DISCARD_ONLY_PENDING = true, CRASHES = 1).*
}
module S46_overwrite_state {
  import DeadLetter(MAX_TRIES = 2, HAS_STORE = true, CAPACITY = 2, ACK_FIRST = false,
    MEMORY_STORE = false, SAME_TX = false, SKIP_ON_WRITE_FAIL = false, DROP_ON_FULL = false,
    KEY_BY_SOURCE = true, KEEP_STATE = false, RETRY_PERMANENT = false, INTERRUPT_IS_FAILURE = false,
    PERSIST_TRIES = true, CHECK_STORE_FIRST = false, IDEMPOTENT = true, CLAIM = "versioned",
    CLAIM_EXPIRES = true, EXPIRY_ONLY_DEAD = true, RESULT_CHECKS_VERSION = true, FAIL_BACK = true,
    DISCARD_ONLY_PENDING = true, CRASHES = 1).*
}
module S46_retry_permanent {
  import DeadLetter(MAX_TRIES = 2, HAS_STORE = true, CAPACITY = 2, ACK_FIRST = false,
    MEMORY_STORE = false, SAME_TX = false, SKIP_ON_WRITE_FAIL = false, DROP_ON_FULL = false,
    KEY_BY_SOURCE = true, KEEP_STATE = true, RETRY_PERMANENT = true, INTERRUPT_IS_FAILURE = false,
    PERSIST_TRIES = true, CHECK_STORE_FIRST = false, IDEMPOTENT = true, CLAIM = "versioned",
    CLAIM_EXPIRES = true, EXPIRY_ONLY_DEAD = true, RESULT_CHECKS_VERSION = true, FAIL_BACK = true,
    DISCARD_ONLY_PENDING = true, CRASHES = 0).*
}
module S46_interrupt_counts {
  import DeadLetter(MAX_TRIES = 2, HAS_STORE = true, CAPACITY = 2, ACK_FIRST = false,
    MEMORY_STORE = false, SAME_TX = false, SKIP_ON_WRITE_FAIL = false, DROP_ON_FULL = false,
    KEY_BY_SOURCE = true, KEEP_STATE = true, RETRY_PERMANENT = false, INTERRUPT_IS_FAILURE = true,
    PERSIST_TRIES = true, CHECK_STORE_FIRST = false, IDEMPOTENT = true, CLAIM = "versioned",
    CLAIM_EXPIRES = true, EXPIRY_ONLY_DEAD = true, RESULT_CHECKS_VERSION = true, FAIL_BACK = true,
    DISCARD_ONLY_PENDING = true, CRASHES = 0).*
}
module S46_memory_tries {
  import DeadLetter(MAX_TRIES = 2, HAS_STORE = true, CAPACITY = 2, ACK_FIRST = false,
    MEMORY_STORE = false, SAME_TX = false, SKIP_ON_WRITE_FAIL = false, DROP_ON_FULL = false,
    KEY_BY_SOURCE = true, KEEP_STATE = true, RETRY_PERMANENT = false, INTERRUPT_IS_FAILURE = false,
    PERSIST_TRIES = false, CHECK_STORE_FIRST = false, IDEMPOTENT = true, CLAIM = "versioned",
    CLAIM_EXPIRES = true, EXPIRY_ONLY_DEAD = true, RESULT_CHECKS_VERSION = true, FAIL_BACK = true,
    DISCARD_ONLY_PENDING = true, CRASHES = 2).*
}
module S46_check_store_first {
  import DeadLetter(MAX_TRIES = 2, HAS_STORE = true, CAPACITY = 2, ACK_FIRST = false,
    MEMORY_STORE = false, SAME_TX = false, SKIP_ON_WRITE_FAIL = false, DROP_ON_FULL = false,
    KEY_BY_SOURCE = true, KEEP_STATE = true, RETRY_PERMANENT = false, INTERRUPT_IS_FAILURE = false,
    PERSIST_TRIES = true, CHECK_STORE_FIRST = true, IDEMPOTENT = true, CLAIM = "versioned",
    CLAIM_EXPIRES = true, EXPIRY_ONLY_DEAD = true, RESULT_CHECKS_VERSION = true, FAIL_BACK = true,
    DISCARD_ONLY_PENDING = true, CRASHES = 1).*
}
module S46_not_idempotent {
  import DeadLetter(MAX_TRIES = 2, HAS_STORE = true, CAPACITY = 2, ACK_FIRST = false,
    MEMORY_STORE = false, SAME_TX = false, SKIP_ON_WRITE_FAIL = false, DROP_ON_FULL = false,
    KEY_BY_SOURCE = true, KEEP_STATE = true, RETRY_PERMANENT = false, INTERRUPT_IS_FAILURE = false,
    PERSIST_TRIES = true, CHECK_STORE_FIRST = false, IDEMPOTENT = false, CLAIM = "versioned",
    CLAIM_EXPIRES = true, EXPIRY_ONLY_DEAD = true, RESULT_CHECKS_VERSION = true, FAIL_BACK = true,
    DISCARD_ONLY_PENDING = true, CRASHES = 0).*
}
module S46_check_then_claim {
  import DeadLetter(MAX_TRIES = 2, HAS_STORE = true, CAPACITY = 2, ACK_FIRST = false,
    MEMORY_STORE = false, SAME_TX = false, SKIP_ON_WRITE_FAIL = false, DROP_ON_FULL = false,
    KEY_BY_SOURCE = true, KEEP_STATE = true, RETRY_PERMANENT = false, INTERRUPT_IS_FAILURE = false,
    PERSIST_TRIES = true, CHECK_STORE_FIRST = false, IDEMPOTENT = true, CLAIM = "check_then_act",
    CLAIM_EXPIRES = true, EXPIRY_ONLY_DEAD = true, RESULT_CHECKS_VERSION = true, FAIL_BACK = true,
    DISCARD_ONLY_PENDING = true, CRASHES = 0).*
}
module S46_no_claim {
  import DeadLetter(MAX_TRIES = 2, HAS_STORE = true, CAPACITY = 2, ACK_FIRST = false,
    MEMORY_STORE = false, SAME_TX = false, SKIP_ON_WRITE_FAIL = false, DROP_ON_FULL = false,
    KEY_BY_SOURCE = true, KEEP_STATE = true, RETRY_PERMANENT = false, INTERRUPT_IS_FAILURE = false,
    PERSIST_TRIES = true, CHECK_STORE_FIRST = false, IDEMPOTENT = true, CLAIM = "none",
    CLAIM_EXPIRES = true, EXPIRY_ONLY_DEAD = true, RESULT_CHECKS_VERSION = true, FAIL_BACK = true,
    DISCARD_ONLY_PENDING = true, CRASHES = 0).*
}
module S46_claim_forever {
  import DeadLetter(MAX_TRIES = 2, HAS_STORE = true, CAPACITY = 2, ACK_FIRST = false,
    MEMORY_STORE = false, SAME_TX = false, SKIP_ON_WRITE_FAIL = false, DROP_ON_FULL = false,
    KEY_BY_SOURCE = true, KEEP_STATE = true, RETRY_PERMANENT = false, INTERRUPT_IS_FAILURE = false,
    PERSIST_TRIES = true, CHECK_STORE_FIRST = false, IDEMPOTENT = true, CLAIM = "versioned",
    CLAIM_EXPIRES = false, EXPIRY_ONLY_DEAD = true, RESULT_CHECKS_VERSION = true, FAIL_BACK = true,
    DISCARD_ONLY_PENDING = true, CRASHES = 1).*
}
module S46_claim_short {
  import DeadLetter(MAX_TRIES = 2, HAS_STORE = true, CAPACITY = 2, ACK_FIRST = false,
    MEMORY_STORE = false, SAME_TX = false, SKIP_ON_WRITE_FAIL = false, DROP_ON_FULL = false,
    KEY_BY_SOURCE = true, KEEP_STATE = true, RETRY_PERMANENT = false, INTERRUPT_IS_FAILURE = false,
    PERSIST_TRIES = true, CHECK_STORE_FIRST = false, IDEMPOTENT = true, CLAIM = "versioned",
    CLAIM_EXPIRES = true, EXPIRY_ONLY_DEAD = false, RESULT_CHECKS_VERSION = true, FAIL_BACK = true,
    DISCARD_ONLY_PENDING = true, CRASHES = 0).*
}
module S46_result_unversioned {
  import DeadLetter(MAX_TRIES = 2, HAS_STORE = true, CAPACITY = 2, ACK_FIRST = false,
    MEMORY_STORE = false, SAME_TX = false, SKIP_ON_WRITE_FAIL = false, DROP_ON_FULL = false,
    KEY_BY_SOURCE = true, KEEP_STATE = true, RETRY_PERMANENT = false, INTERRUPT_IS_FAILURE = false,
    PERSIST_TRIES = true, CHECK_STORE_FIRST = false, IDEMPOTENT = true, CLAIM = "versioned",
    CLAIM_EXPIRES = true, EXPIRY_ONLY_DEAD = false, RESULT_CHECKS_VERSION = false, FAIL_BACK = true,
    DISCARD_ONLY_PENDING = true, CRASHES = 0).*
}
module S46_fail_stays_replaying {
  import DeadLetter(MAX_TRIES = 2, HAS_STORE = true, CAPACITY = 2, ACK_FIRST = false,
    MEMORY_STORE = false, SAME_TX = false, SKIP_ON_WRITE_FAIL = false, DROP_ON_FULL = false,
    KEY_BY_SOURCE = true, KEEP_STATE = true, RETRY_PERMANENT = false, INTERRUPT_IS_FAILURE = false,
    PERSIST_TRIES = true, CHECK_STORE_FIRST = false, IDEMPOTENT = true, CLAIM = "versioned",
    CLAIM_EXPIRES = false, EXPIRY_ONLY_DEAD = true, RESULT_CHECKS_VERSION = true, FAIL_BACK = false,
    DISCARD_ONLY_PENDING = true, CRASHES = 0).*
}
module S46_discard_while_replaying {
  import DeadLetter(MAX_TRIES = 2, HAS_STORE = true, CAPACITY = 2, ACK_FIRST = false,
    MEMORY_STORE = false, SAME_TX = false, SKIP_ON_WRITE_FAIL = false, DROP_ON_FULL = false,
    KEY_BY_SOURCE = true, KEEP_STATE = true, RETRY_PERMANENT = false, INTERRUPT_IS_FAILURE = false,
    PERSIST_TRIES = true, CHECK_STORE_FIRST = false, IDEMPOTENT = true, CLAIM = "versioned",
    CLAIM_EXPIRES = true, EXPIRY_ONLY_DEAD = true, RESULT_CHECKS_VERSION = true, FAIL_BACK = true,
    DISCARD_ONLY_PENDING = false, CRASHES = 0).*
}

// ───────────── 检查清单：check.py 读这些行，逐条跑并和预期比对 ─────────────
// S13 乐观重试环
// @check S13_ok wellFormed ok static
// @check S13_ok allRules ok
// @check S13_bad_side_effect_in_body wellFormed ok static
// @check S13_bad_side_effect_in_body committedEffectOnce violation
// @check S13_bad_no_version_check wellFormed ok static
// @check S13_bad_no_version_check noLostUpdate violation
// @check S13_bad_attempts_not_persisted wellFormed ok static
// @check S13_bad_attempts_not_persisted retryLimitEffective violation
// @check S13_bad_zero_retries wellFormed violation static
// S12 升级阶梯
// @check S12_ok wellFormed ok static
// @check S12_ok allRules ok
// @check S12_bad_no_terminal wellFormed violation static
// @check S12_bad_not_monotonic wellFormed violation static
// @check S12_bad_no_cap wellFormed violation static
// @check S12_bad_skip_admission_check wellFormed ok static
// @check S12_bad_skip_admission_check admissionRespected violation
// @check S12_bad_trust_self_report wellFormed ok static
// @check S12_bad_trust_self_report solvedOnlyWhenGoalReallyMet violation
// @check S12_bad_jump wellFormed ok static
// @check S12_bad_jump neverDeEscalate violation
// @check S12_bad_no_persist_crash wellFormed ok static
// @check S12_bad_no_persist_crash neverDeEscalate violation
// @check S12_bad_no_persist_crash irreversibleAtMostOnce violation
// S44 退避重试
// @check S44_ok wellFormed ok static
// @check S44_ok allRules ok
// @check S44_ok handlerAtMostOnce violation
// @check S44_ok_nodedup wellFormed ok static
// @check S44_ok_nodedup allRules ok
// @check S44_bad_no_limit wellFormed violation static
// @check S44_bad_zero_base wellFormed violation static
// @check S44_timeout_as_notdone wellFormed ok static
// @check S44_timeout_as_notdone atMostOneEffect violation
// @check S44_new_key_each_send wellFormed ok static
// @check S44_new_key_each_send atMostOneEffect violation
// @check S44_resend_on_not_found wellFormed ok static
// @check S44_resend_on_not_found atMostOneEffect violation
// @check S44_retry_rejected wellFormed ok static
// @check S44_retry_rejected noSendAfterRejected violation
// @check S44_ignore_server_delay wellFormed ok static
// @check S44_ignore_server_delay respectsServerDelay violation
// @check S44_no_cancel_check wellFormed ok static
// @check S44_no_cancel_check noSendAfterCancel violation
// @check S44_keep_partial wellFormed ok static
// @check S44_keep_partial cleanResult violation
// @check S44_two_layers wellFormed ok static
// @check S44_two_layers sendsWithinLimit violation
// @check S44_memory_count wellFormed ok static
// @check S44_memory_count sendsWithinLimit violation
// @check S44_memory_start wellFormed ok static
// @check S44_memory_start withinDeadline violation
// @check S44_count_after_reply wellFormed ok static
// @check S44_count_after_reply sendsWithinLimit violation
// @check S44_orphan_resend wellFormed ok static
// @check S44_orphan_resend atMostOneEffect violation
// @check S44_orphan_left wellFormed ok static
// @check S44_orphan_left noStuckRunning violation
// @check S44_early_sweep wellFormed ok static
// @check S44_early_sweep oneSender violation
// @check S44_early_sweep atMostOneEffect violation
// @check S44_early_sweep_dedup wellFormed ok static
// @check S44_early_sweep_dedup oneSender violation
// @check S44_check_then_claim wellFormed ok static
// @check S44_check_then_claim oneSender violation
// @check S44_one_tx wellFormed ok static
// @check S44_one_tx appliedHasRecord violation
// @check S44_one_tx atMostOneEffect violation
// @check S44_mark_first wellFormed ok static
// @check S44_mark_first exhaustedIsHandled violation
// @check S44_mark_first handlerAtMostOnce ok
// S45 熔断与回退
// @check S45_ok wellFormed ok static
// @check S45_ok allRules ok
// @check S45_ok_shared wellFormed ok static
// @check S45_ok_shared allRules ok
// @check S45_bad_no_timeout_value wellFormed violation static
// @check S45_bad_fallback_done wellFormed violation static
// @check S45_fresh_each_call wellFormed ok static
// @check S45_fresh_each_call opensAfterThreshold violation
// @check S45_per_node wellFormed ok static
// @check S45_per_node opensAfterThreshold violation
// @check S45_per_node_probes wellFormed ok static
// @check S45_per_node_probes probeBound violation
// @check S45_no_gate wellFormed ok static
// @check S45_no_gate noSendWhileOpen violation
// @check S45_check_then_probe wellFormed ok static
// @check S45_check_then_probe probeBound violation
// @check S45_old_results_count wellFormed ok static
// @check S45_old_results_count onlyProbeCloses violation
// @check S45_reject_as_fail wellFormed ok static
// @check S45_reject_as_fail opensOnlyOnRealFailure violation
// @check S45_reject_as_ok wellFormed ok static
// @check S45_reject_as_ok opensAfterThreshold violation
// @check S45_fallback_as_success wellFormed ok static
// @check S45_fallback_as_success opensAfterThreshold violation
// @check S45_neutral_keeps_slot wellFormed ok static
// @check S45_neutral_keeps_slot notStuckHalfOpen violation
// @check S45_no_timeout wellFormed ok static
// @check S45_no_timeout hungCallsGetCut violation
// @check S45_timeout_not_reported wellFormed ok static
// @check S45_timeout_not_reported opensAfterThreshold violation
// @check S45_timeout_not_reported notStuckHalfOpen violation
// @check S45_late_counted wellFormed ok static
// @check S45_late_counted opensAfterThreshold violation
// @check S45_shared_no_ttl wellFormed ok static
// @check S45_shared_no_ttl notStuckHalfOpen violation
// @check S45_shared_short_ttl wellFormed ok static
// @check S45_shared_short_ttl probeBound violation
// @check S45_two_probes_first_wins wellFormed ok static
// @check S45_two_probes_first_wins noIgnoredProbeFailure violation
// @check S45_two_probes_all_pass wellFormed ok static
// @check S45_two_probes_all_pass allRules ok
// S46 死信转存
// @check S46_ok wellFormed ok static
// @check S46_ok allRules ok
// @check S46_ok noStalePending violation
// @check S46_bad_log_only wellFormed violation static
// @check S46_ack_first wellFormed ok static
// @check S46_ack_first notLost violation
// @check S46_memory_store wellFormed ok static
// @check S46_memory_store notLost violation
// @check S46_same_tx wellFormed ok static
// @check S46_same_tx notLost violation
// @check S46_skip_on_write_fail wellFormed ok static
// @check S46_skip_on_write_fail notLost violation
// @check S46_drop_on_full wellFormed ok static
// @check S46_drop_on_full notLost violation
// @check S46_full_stops wellFormed ok static
// @check S46_full_stops allRules ok
// @check S46_new_id_each_write wellFormed ok static
// @check S46_new_id_each_write oneEntryPerSource violation
// @check S46_overwrite_state wellFormed ok static
// @check S46_overwrite_state stateNeverRegresses violation
// @check S46_retry_permanent wellFormed ok static
// @check S46_retry_permanent permanentNotRetried violation
// @check S46_interrupt_counts wellFormed ok static
// @check S46_interrupt_counts interruptNotDead violation
// @check S46_memory_tries wellFormed ok static
// @check S46_memory_tries triesBounded violation
// @check S46_memory_tries noStalePending violation
// @check S46_check_store_first wellFormed ok static
// @check S46_check_store_first allRules ok
// @check S46_check_store_first noStalePending ok
// @check S46_not_idempotent wellFormed ok static
// @check S46_not_idempotent bookedOnce violation
// @check S46_check_then_claim wellFormed ok static
// @check S46_check_then_claim oneReplayer violation
// @check S46_no_claim wellFormed ok static
// @check S46_no_claim oneReplayer violation
// @check S46_claim_forever wellFormed ok static
// @check S46_claim_forever notStuckReplaying violation
// @check S46_claim_short wellFormed ok static
// @check S46_claim_short oneReplayer violation
// @check S46_result_unversioned wellFormed ok static
// @check S46_result_unversioned stateNeverRegresses violation
// @check S46_fail_stays_replaying wellFormed ok static
// @check S46_fail_stays_replaying notStuckReplaying violation
// @check S46_discard_while_replaying wellFormed ok static
// @check S46_discard_while_replaying notBookedAfterDiscard violation
