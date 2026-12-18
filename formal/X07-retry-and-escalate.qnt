// -*- mode: Bluespec; -*-
// 构形 X07「重试与升级」的形式化描述。两个变体各一个模块：
//   OptimisticRetry   S13 乐观重试环（不加锁先做，撞车了整段重做，提交时比版本号）
//   EscalationLadder  S12 升级阶梯（轻的办法不行就换重的，逐级升级，最后收尾）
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
