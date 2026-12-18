// -*- mode: Bluespec; -*-
// 构形 X05「步骤链与撤销」的形式化描述。三个变体各一个模块：
//   StepChain        S08 可逆步骤梯（带撤销，考虑进程重启）
//   SequentialChain  P01 顺序步骤链（只往前走）
//   ScopedResources  S09 作用域资源（边拿边登记，离开时全部归还）
//
// 这份文件和任何编程语言、框架、存储都无关。它只说三件事：
//   1. 业务要填什么（一张步骤表，见 STEPS）；
//   2. 框架按什么固定流程走（见「框架：固定的流程」一节的几个动作）；
//   3. 无论步骤怎么表现、进程什么时候没了，哪些话必须一直成立（见「规则」一节）。
// 检查器会把所有可能的执行顺序都走一遍，找出让规则不成立的那一条。
//
// 怎么跑见同目录 README.md。

module StepChain {

  // ───────────── 业务填的：步骤表（扩展点） ─────────────

  // 每一步必须写明怎么撤销，三选一，不许留空（规格卡 S08 的 R1）：
  //   "undoable"     做了以后可以撤销
  //   "none"         这一步不在外面留下任何东西，无需撤销（比如参数校验）
  //   "irreversible" 做了就收不回（比如钱已经付出去）。它是「不可回头点」
  type StepDecl = {
    name: str,
    undo: str,
    canFail: bool,        // 这一步会不会明确失败
    mayBeUnknown: bool,   // 这一步会不会「结果不明」：调出去了，不知道对方做没做（超时）
  }

  // 步骤的先后顺序只在这张表里声明（R3）。
  const STEPS: List[StepDecl]

  // ───────────── 落地时要定的事（不属于构形本身，但必须有人定） ─────────────

  // 「做到第几步了」记在哪：
  //   "memory"        只记在进程内存里
  //   "effect-first"  落盘，但是先做这一步、做完再记
  //   "intent-first"  落盘，并且先记「我要做这一步了」、再去做
  const JOURNAL: str

  // 要不要考虑进程中途没了；最多考虑几次。0 表示不考虑。
  const CRASHES: int

  // 结果不明的那一步，回退时要不要也撤销它。
  const UNDO_UNKNOWN: bool

  // 决定回退的那一刻，要不要把「已决定回退」也落盘。
  const RECORD_DECISION: bool

  // ───────────── 框架有没有做该做的事（用来看少做一步会怎样） ─────────────

  // 撤销按相反的顺序来。为假表示框架按做的顺序撤销。
  const UNDO_REVERSED: bool

  // 重启后看到「记了意图」的那一步，是当成「可能没做，重做」（假），还是当成「做过了，接着做下一步」（真）。
  const TRUST_INTENT: bool

  // ───────────── 状态 ─────────────

  type Mode = Forward | RollingBack | Succeeded | RolledBack

  // 框架对扩展点的一次调用。kind 取 "ok" "fail" "unknown" "undo"，另有 "crash" 表示进程在这里没了一次。
  type Call = { kind: str, step: int, hadEffect: bool }

  type State = {
    // 框架在内存里记的
    mode: Mode,
    next: int,                // 下一个要做的步骤
    undoStack: List[int],     // 已经做了、回退时要撤销的步骤，后做的在前
    sub: str,                 // "ready" | "await-do"（已记意图，还没做）| "await-record"（已做，还没记）
    // 落盘的
    jSteps: Set[int],
    jOutcome: Mode,           // Forward 表示还没有结论
    jRolling: bool,           // 已决定回退
    // 外面的世界里真实留下的东西：哪些步骤的效果还在
    world: Set[int],
    // 观察用
    calls: List[Call],
    crashesLeft: int,
    retriesLeft: int,
  }

  var s: State

  // ───────────── 小工具 ─────────────

  pure val N = STEPS.length()
  pure def hasEffect(i: int): bool = STEPS[i].undo != "none"
  pure def isIrreversible(i: int): bool = STEPS[i].undo == "irreversible"
  pure def pastNoReturn(done: Set[int]): bool = done.exists(i => isIrreversible(i))
  pure def desc(xs: Set[int]): List[int] =
    range(0, N).foldl([], (acc, i) => if (xs.contains(i)) [i].concat(acc) else acc)
  pure def maxOf(xs: Set[int]): int = xs.fold(0, (a, b) => if (b > a) b else a)

  // 步骤表自己合不合规。这是「启动时就能查」的那一类规则：
  //   R1 每步的撤销方式必须是三种之一；
  //   R7 不可回头点之后的步骤不许明确失败（否则前面收不回的东西就悬着了）。
  pure val wellFormed = and {
    STEPS.indices().forall(i => Set("undoable", "none", "irreversible").contains(STEPS[i].undo)),
    STEPS.indices().forall(i => STEPS.indices().forall(j =>
      (i < j and isIrreversible(i)) implies not(STEPS[j].canFail))),
  }

  // ───────────── 步骤可能怎么表现（对扩展点的假设） ─────────────

  // 一步被调用后可能的结果。两条假设写在这里：
  //   · 一步如果已经生效，再做一次不会得到「失败」，也不会生效两次（可重做）；
  //   · 「结果不明」不会无限次出现（查得清）。
  pure def outcomes(st: State): Set[str] =
    if (st.next >= N) Set("ok") else
    Set("ok")
      .union(if (STEPS[st.next].canFail and not(st.world.contains(st.next))) Set("fail") else Set())
      .union(if (STEPS[st.next].mayBeUnknown and st.retriesLeft > 0) Set("unknown") else Set())

  // ───────────── 框架：固定的流程 ─────────────

  // 先记意图（只有 intent-first 才有这一步）
  pure def begin(st: State): State =
    { ...st, jSteps: st.jSteps.union(Set(st.next)), sub: "await-do" }

  // 做一步，按结果决定往哪走。回退由框架决定，步骤自己不知道（R5）。
  pure def afterDo(st: State, outcome: str, happens: bool): State = {
    pure val i = st.next
    pure val effect = hasEffect(i) and (outcome == "ok" or (outcome == "unknown" and happens))
    pure val world2 = if (effect) st.world.union(Set(i)) else st.world
    pure val base = { ...st, world: world2,
                      calls: st.calls.append({ kind: outcome, step: i, hadEffect: world2.contains(i) }) }
    pure val noReturn = isIrreversible(i) or st.undoStack.select(j => isIrreversible(j)).length() > 0
    pure val decided = RECORD_DECISION and JOURNAL != "memory"
    if (outcome == "ok")
      { ...base, next: i + 1, undoStack: [i].concat(st.undoStack),
        sub: if (JOURNAL == "effect-first") "await-record" else "ready" }
    else if (outcome == "fail")
      // 明确失败：这一步自己没留下东西，撤销它之前的
      { ...base, mode: RollingBack, sub: "ready", jRolling: decided }
    else if (noReturn)
      // 结果不明，而且已经不能回头：留在这一步，重做到查清为止
      { ...base, retriesLeft: st.retriesLeft - 1 }
    else if (UNDO_UNKNOWN)
      // 结果不明，还能回头：连这一步一起撤销（它可能已经生效）
      { ...base, mode: RollingBack, undoStack: [i].concat(st.undoStack), sub: "ready", jRolling: decided }
    else
      // 把结果不明当成普通失败：不撤销这一步自己
      { ...base, mode: RollingBack, sub: "ready", jRolling: decided }
  }

  // 做完再记（只有 effect-first 才有这一步）
  pure def record(st: State): State =
    { ...st, jSteps: st.jSteps.union(Set(st.next - 1)), sub: "ready" }

  pure def finish(st: State): State =
    { ...st, mode: Succeeded, jOutcome: if (JOURNAL == "memory") st.jOutcome else Succeeded }

  // 撤销栈顶那一步。顺序由栈决定，所以一定和做的顺序相反。
  pure def undoTop(st: State): State = {
    pure val n = st.undoStack.length()
    pure val i = if (UNDO_REVERSED) st.undoStack.head() else st.undoStack[n - 1]
    pure val skip = STEPS[i].undo != "undoable"
    { ...st, undoStack: if (UNDO_REVERSED) st.undoStack.tail() else st.undoStack.slice(0, n - 1),
      world: if (skip) st.world else st.world.exclude(Set(i)),
      calls: if (skip) st.calls
             else st.calls.append({ kind: "undo", step: i, hadEffect: st.world.contains(i) }) }
  }

  pure def endRollback(st: State): State =
    { ...st, mode: RolledBack, jOutcome: if (JOURNAL == "memory") st.jOutcome else RolledBack }

  // 进程没了，再起来。内存里的全丢，只剩落盘的。
  pure def crashAndRecover(st: State): State = {
    pure val base = { ...st, crashesLeft: st.crashesLeft - 1,
                      calls: st.calls.append({ kind: "crash", step: -1, hadEffect: false }) }
    pure val last = maxOf(st.jSteps)
    if (JOURNAL == "memory")
      // 什么都没记：框架以为这件事没发生过
      { ...base, mode: RolledBack, next: 0, undoStack: [], sub: "ready" }
    else if (st.jRolling)
      // 记录里写着已决定回退：接着退
      { ...base, mode: RollingBack, next: 0, undoStack: desc(st.jSteps), sub: "ready" }
    else if (pastNoReturn(st.jSteps))
      // 记录里已经过了不可回头点：只能接着往前做
      if (JOURNAL == "intent-first" and not(TRUST_INTENT))
        { ...base, mode: Forward, next: last, undoStack: desc(st.jSteps.exclude(Set(last))), sub: "await-do" }
      else
        { ...base, mode: Forward, next: last + 1, undoStack: desc(st.jSteps), sub: "ready" }
    else
      // 还没过不可回头点：把记录里的全部撤销
      { ...base, mode: RollingBack, next: 0, undoStack: desc(st.jSteps), sub: "ready" }
  }

  // ───────────── 把上面的动作接成一台机器 ─────────────

  action init = s' = {
    mode: Forward, next: 0, undoStack: [], sub: "ready",
    jSteps: Set(), jOutcome: Forward, jRolling: false,
    world: Set(), calls: [], crashesLeft: CRASHES, retriesLeft: 2,
  }

  action doIt = {
    nondet outcome = outcomes(s).oneOf()
    nondet happens = Set(true, false).oneOf()
    all {
      s.mode == Forward, s.next < N,
      s.sub == (if (JOURNAL == "intent-first") "await-do" else "ready"),
      s' = afterDo(s, outcome, happens),
    }
  }

  action step = any {
    all { JOURNAL == "intent-first", s.mode == Forward, s.next < N, s.sub == "ready", s' = begin(s) },
    doIt,
    all { s.mode == Forward, s.sub == "await-record", s' = record(s) },
    all { s.mode == Forward, s.next == N, s.sub == "ready", s' = finish(s) },
    all { s.mode == RollingBack, s.undoStack.length() > 0, s' = undoTop(s) },
    all { s.mode == RollingBack, s.undoStack.length() == 0, s' = endRollback(s) },
    all { s.crashesLeft > 0, s.mode == Forward or s.mode == RollingBack, s' = crashAndRecover(s) },
    all { s.mode == Succeeded or s.mode == RolledBack, s' = s },
  }

  // ───────────── 规则：必须一直成立的话 ─────────────

  pure val effectful = STEPS.indices().filter(i => hasEffect(i))

  /// 规则一：整件事以「已回退」收场时，外面什么都不剩。
  val cleanAfterRollback = (s.mode == RolledBack) implies (s.world == Set())

  /// 规则二：整件事以「成功」收场时，每一步的效果都在。
  val completeAfterSuccess = (s.mode == Succeeded) implies (s.world == effectful)

  /// 规则三：步骤只按表里的顺序做，不跳步（R3）。
  val doInDeclaredOrder = s.calls.indices().forall(k =>
    (s.calls[k].kind == "ok" or s.calls[k].kind == "fail" or s.calls[k].kind == "unknown") implies
      0.to(s.calls[k].step - 1).forall(j =>
        0.to(k - 1).exists(m => s.calls[m].kind == "ok" and s.calls[m].step == j)))

  /// 规则四：撤销的顺序和做的顺序相反（R5）。进程重启前后各算各的。
  val undoInReverse = s.calls.indices().forall(k => s.calls.indices().forall(m =>
    (k < m and s.calls[k].kind == "undo" and s.calls[m].kind == "undo"
       and not((k + 1).to(m - 1).exists(x => s.calls[x].kind == "crash")))
    implies s.calls[k].step > s.calls[m].step))

  /// 四条合在一起。
  val allRules = and { cleanAfterRollback, completeAfterSuccess, doInDeclaredOrder, undoInReverse }

  // ───────────── 探针：用来问「步骤的作者能不能假设……」 ─────────────
  // 下面三句不是规则。把它们交给检查器，如果被推翻，就说明步骤的作者不能这样假设，
  // 也就是说对应的要求必须写进给步骤作者的约束里。

  /// 探针甲：「我的撤销最多被调一次。」
  val undoAtMostOnce = STEPS.indices().forall(i =>
    s.calls.select(c => c.kind == "undo" and c.step == i).length() <= 1)

  /// 探针乙：「我这一步最多成功一次。」
  val doAtMostOnce = STEPS.indices().forall(i =>
    s.calls.select(c => c.kind == "ok" and c.step == i).length() <= 1)

  /// 探针丙：「撤销被调用时，我这一步一定是做成了的。」
  val undoOnlyWhatHappened = s.calls.indices().forall(k =>
    s.calls[k].kind == "undo" implies s.calls[k].hadEffect)
}

// ───────────── 一张具体的步骤表：下单 ─────────────

module OrderSteps {
  pure val placeOrder = [
    { name: "占额度",   undo: "undoable",     canFail: true,  mayBeUnknown: false },
    { name: "落单",     undo: "undoable",     canFail: true,  mayBeUnknown: false },
    { name: "调渠道扣款", undo: "irreversible", canFail: true,  mayBeUnknown: true  },
    { name: "记账",     undo: "undoable",     canFail: false, mayBeUnknown: false },
  ]
  // 一张写错了的表：扣款之后还有一步可能失败
  pure val badOrder = [
    { name: "占额度",   undo: "undoable",     canFail: true,  mayBeUnknown: false },
    { name: "调渠道扣款", undo: "irreversible", canFail: true,  mayBeUnknown: false },
    { name: "落单",     undo: "undoable",     canFail: true,  mayBeUnknown: false },
  ]
  // 没有不可回头点、但有一步会结果不明的表（比如占用别的系统的库存）
  pure val reserveOnly = [
    { name: "占额度",   undo: "undoable", canFail: true, mayBeUnknown: false },
    { name: "占库存",   undo: "undoable", canFail: true, mayBeUnknown: true  },
    { name: "落单",     undo: "undoable", canFail: true, mayBeUnknown: false },
  ]
}

// ───────────── 几种落地方式，各查一遍 ─────────────

// 甲：状态只在内存，不考虑进程没了。
module A_memory_no_crash {
  import OrderSteps.*
  import StepChain(STEPS = placeOrder, JOURNAL = "memory", CRASHES = 0, UNDO_UNKNOWN = true, RECORD_DECISION = true, UNDO_REVERSED = true, TRUST_INTENT = false).*
}
// 乙：状态只在内存，进程可能没了。
module B_memory_crash {
  import OrderSteps.*
  import StepChain(STEPS = placeOrder, JOURNAL = "memory", CRASHES = 1, UNDO_UNKNOWN = true, RECORD_DECISION = true, UNDO_REVERSED = true, TRUST_INTENT = false).*
}
// 丙：落盘，但先做后记。
module C_effect_first_crash {
  import OrderSteps.*
  import StepChain(STEPS = placeOrder, JOURNAL = "effect-first", CRASHES = 1, UNDO_UNKNOWN = true, RECORD_DECISION = true, UNDO_REVERSED = true, TRUST_INTENT = false).*
}
// 丁：落盘，先记后做，但「已决定回退」没有落盘。
module D_intent_first_no_decision {
  import OrderSteps.*
  import StepChain(STEPS = placeOrder, JOURNAL = "intent-first", CRASHES = 2, UNDO_UNKNOWN = true, RECORD_DECISION = false, UNDO_REVERSED = true, TRUST_INTENT = false).*
}
// 丁二：落盘，先记后做，「已决定回退」也落盘。这是推荐的落地方式。
module D2_intent_first_full {
  import OrderSteps.*
  import StepChain(STEPS = placeOrder, JOURNAL = "intent-first", CRASHES = 2, UNDO_UNKNOWN = true, RECORD_DECISION = true, UNDO_REVERSED = true, TRUST_INTENT = false).*
}
// 戊：步骤表写错了（不可回头点之后还有会失败的步骤）。
module E_bad_table {
  import OrderSteps.*
  import StepChain(STEPS = badOrder, JOURNAL = "intent-first", CRASHES = 0, UNDO_UNKNOWN = true, RECORD_DECISION = true, UNDO_REVERSED = true, TRUST_INTENT = false).*
}
// 己：把「结果不明」当成普通失败，不撤销那一步。
module F_ignore_unknown {
  import OrderSteps.*
  import StepChain(STEPS = reserveOnly, JOURNAL = "intent-first", CRASHES = 0, UNDO_UNKNOWN = false, RECORD_DECISION = true, UNDO_REVERSED = true, TRUST_INTENT = false).*
}
// 庚：同一张表，结果不明的那一步也撤销。
module G_undo_unknown {
  import OrderSteps.*
  import StepChain(STEPS = reserveOnly, JOURNAL = "intent-first", CRASHES = 2, UNDO_UNKNOWN = true, RECORD_DECISION = true, UNDO_REVERSED = true, TRUST_INTENT = false).*
}
// 辛：框架按做的顺序撤销，没有倒过来。
module H_undo_same_order {
  import OrderSteps.*
  import StepChain(STEPS = placeOrder, JOURNAL = "memory", CRASHES = 0, UNDO_UNKNOWN = true, RECORD_DECISION = true, UNDO_REVERSED = false, TRUST_INTENT = false).*
}
// 壬：重启后把「记了意图」当成「做过了」，直接做下一步。
module I_trust_intent {
  import OrderSteps.*
  import StepChain(STEPS = placeOrder, JOURNAL = "intent-first", CRASHES = 1, UNDO_UNKNOWN = true, RECORD_DECISION = true, UNDO_REVERSED = true, TRUST_INTENT = true).*
}

// ═════════════════════════════════════════════════════════════════════════════
// 变体 P01：顺序步骤链（MyLuncher 是它在 Java 里的一份落地）
//
// 一段逻辑拆成有先后的几步 A→B→C，只往前走，不撤销。
// 这是使用范围最广的一个变体：一串校验、一串计算、报文的解析→校验→转换→落库。
// ═════════════════════════════════════════════════════════════════════════════

module SequentialChain {

  // ───────────── 业务填的：步骤（扩展点） ─────────────

  type Step = {
    name: str,
    order: int,          // 顺序号。顺序只由它决定，和步骤在代码里写在哪儿无关
    reads: Set[int],     // 这一步要读哪些步骤写进上下文的东西（写它们的顺序号）
    mayFail: bool,       // 这一步会不会抛异常
    mayFinish: bool,     // 这一步会不会宣布「到此为止，后面不用做了」
    outside: bool,       // 这一步会不会在外面留下收不回的东西（调了外部系统、发了消息）
  }

  // 步骤的集合。故意写成列表而且不要求按顺序号排好：排序是框架的事。
  const STEPS: List[Step]

  // 这一次调用要跳过哪些步骤（按顺序号）。由调用方放进上下文。
  const SKIP: Set[int]

  // ───────────── 框架有没有做该做的事（用来看少做一步会怎样） ─────────────

  const ENGINE_SORTS: bool            // 框架按顺序号排好再执行
  const ENGINE_STOPS_ON_ERROR: bool   // 某一步抛异常后，框架不再执行后面的步骤
  const ENGINE_HONORS_SKIP: bool      // 框架把要跳过的步骤去掉
  const ENGINE_RECORDS_ERROR: bool    // 某一步抛异常后，框架把它记进上下文

  // ───────────── 状态 ─────────────

  type Phase = Running | Done | Failed

  // 框架做的事的流水。kind 取 "run"（调用了一步）、"finish"（这一步宣布到此为止）、"error"（这一步抛了异常）
  type Event = { kind: str, order: int }

  type State = {
    phase: Phase,
    pos: int,                 // 执行到排好序的列表里的第几个
    written: Set[int],        // 上下文里已经有哪些步骤写下的东西
    finished: bool,           // 上下文里的「到此为止」标记
    errors: List[int],        // 上下文里记下的出错步骤
    world: Set[int],          // 外面真实留下的东西
    log: List[Event],
  }

  var s: State

  // ───────────── 小工具 ─────────────

  // 按顺序号从小到大排（插入排序，步骤很少）
  pure def insertSorted(xs: List[Step], x: Step): List[Step] =
    xs.select(y => y.order <= x.order).append(x).concat(xs.select(y => y.order > x.order))
  pure val sorted: List[Step] = STEPS.foldl([], (acc, x) => insertSorted(acc, x))

  // 框架实际要执行的序列：排序（如果框架做了这件事），再去掉要跳过的
  pure val plan: List[Step] =
    (if (ENGINE_SORTS) sorted else STEPS).select(x => not(ENGINE_HONORS_SKIP) or not(SKIP.contains(x.order)))

  // 步骤表自己合不合规，启动时就能查：
  //   · 至少有一步（MyLuncher 在构造管线时检查）；
  //   · 顺序号不重复（MyLuncher 目前不检查，重复时按类名排，顺序就不是声明出来的了）；
  //   · 一步只能读排在它前面的步骤写的东西；
  //   · 会在外面留下东西的步骤，后面不能再有会失败的步骤。
  //     只往前走的步骤链没有撤销，做不到这一条就该换 S08。
  pure val wellFormed = and {
    STEPS.length() > 0,
    STEPS.indices().forall(i => STEPS.indices().forall(j => i != j implies STEPS[i].order != STEPS[j].order)),
    STEPS.indices().forall(i => STEPS[i].reads.forall(r => r < STEPS[i].order)),
    STEPS.indices().forall(i => STEPS.indices().forall(j =>
      (STEPS[i].outside and STEPS[j].order > STEPS[i].order) implies not(STEPS[j].mayFail))),
  }

  // ───────────── 框架：固定的流程 ─────────────

  action init = s' = {
    phase: Running, pos: 0, written: Set(), finished: false, errors: [], world: Set(), log: [],
  }

  // 一步可能的表现：正常做完；做完并宣布到此为止；抛异常
  pure def behaviours(x: Step): Set[str] =
    Set("ok").union(if (x.mayFinish) Set("finish") else Set()).union(if (x.mayFail) Set("error") else Set())

  action runOne = {
    nondet b = (if (s.pos < plan.length()) behaviours(plan[s.pos]) else Set("ok")).oneOf()
    val x = plan[s.pos]
    val ran = s.log.append({ kind: "run", order: x.order })
    all {
      s.phase == Running, s.pos < plan.length(),
      s' = if (b == "error")
             // 抛异常：这一步什么都没写下。框架把它记进上下文，然后停
             { ...s, log: ran.append({ kind: "error", order: x.order }),
               errors: if (ENGINE_RECORDS_ERROR) s.errors.append(x.order) else s.errors,
               phase: if (ENGINE_STOPS_ON_ERROR) Failed else Running,
               pos: s.pos + 1 }
           else
             { ...s, log: if (b == "finish") ran.append({ kind: "finish", order: x.order }) else ran,
               written: s.written.union(Set(x.order)),
               world: if (x.outside) s.world.union(Set(x.order)) else s.world,
               finished: b == "finish",
               // 每做完一步，框架看一眼「到此为止」标记
               phase: if (b == "finish") Done else Running,
               pos: s.pos + 1 }
    }
  }

  action step = any {
    runOne,
    all { s.phase == Running, s.pos == plan.length(),
          s' = { ...s, phase: if (s.errors.length() > 0) Failed else Done, finished: true } },
    all { s.phase != Running, s' = s },
  }

  // ───────────── 规则 ─────────────

  pure def runs(log: List[Event]): List[int] = log.select(e => e.kind == "run").foldl([], (acc, e) => acc.append(e.order))

  /// 规则一：步骤按顺序号从小到大执行，每步最多一次。
  val runInOrder = runs(s.log).indices().forall(i => runs(s.log).indices().forall(j =>
    i < j implies runs(s.log)[i] < runs(s.log)[j]))

  /// 规则二：要跳过的步骤一次都不会被调用。
  val skippedNeverRun = runs(s.log).indices().forall(i => not(SKIP.contains(runs(s.log)[i])))

  /// 规则三：有一步宣布到此为止，或者抛了异常，后面的步骤就不再执行。
  val nothingAfterStop = s.log.indices().forall(i =>
    (s.log[i].kind == "finish" or s.log[i].kind == "error") implies
      s.log.indices().forall(j => j > i implies s.log[j].kind != "run"))

  /// 规则四：以失败收场时，出错的那一步记在上下文里；没人出错就不会以失败收场。
  val errorRecorded = and {
    (s.phase == Failed) iff (s.phase != Running and s.errors.length() > 0),
    s.log.indices().forall(i => s.log[i].kind == "error" implies s.errors.select(o => o == s.log[i].order).length() > 0),
  }

  /// 规则五：一步被调用时，它要读的东西已经在上下文里（写它的步骤被跳过的除外）。
  val inputsReady = s.log.indices().forall(i => s.log[i].kind == "run" implies
    STEPS.indices().forall(k => STEPS[k].order == s.log[i].order implies
      STEPS[k].reads.exclude(SKIP).forall(r =>
        0.to(i - 1).exists(j => s.log[j].kind == "run" and s.log[j].order == r))))

  /// 规则六：正常走完（没有提前结束、没有出错）时，没被跳过的步骤每个都做了。
  val allDoneOnSuccess = (s.phase == Done and not(s.log.indices().exists(i => s.log[i].kind == "finish")))
    implies (s.written == sorted.indices().map(i => sorted[i].order).exclude(SKIP))

  /// 规则七：以失败收场时，外面不留下东西。
  /// 这条规则划出了 P01 和 S08 的界线：P01 不会撤销，所以只有步骤表本身保证「留下东西之后不会再失败」才成立。
  val nothingLeftOnFailure = (s.phase == Failed) implies (s.world == Set())

  val allRules = and { runInOrder, skippedNeverRun, nothingAfterStop, errorRecorded,
                       inputsReady, allDoneOnSuccess, nothingLeftOnFailure }
}

// ───────────── 几张具体的步骤表：收到渠道报文之后 ─────────────

module MessageSteps {
  // 故意不按顺序写，看框架会不会排好
  pure val handleCallback = [
    { name: "转成内部格式", order: 30, reads: Set(20),     mayFail: false, mayFinish: false, outside: false },
    { name: "验签",       order: 10, reads: Set(),       mayFail: true,  mayFinish: false, outside: false },
    { name: "解析并查重",  order: 20, reads: Set(10),     mayFail: true,  mayFinish: true,  outside: false },
    { name: "落库",       order: 40, reads: Set(20, 30), mayFail: false, mayFinish: false, outside: false },
  ]
  // 两步用了同一个顺序号
  pure val duplicateOrder = [
    { name: "验签", order: 10, reads: Set(), mayFail: true,  mayFinish: false, outside: false },
    { name: "解析", order: 10, reads: Set(), mayFail: true,  mayFinish: false, outside: false },
  ]
  // 中间一步调了外部系统，后面还有会失败的步骤：这不是 P01 能管的，该用 S08
  pure val needsUndo = [
    { name: "校验",       order: 10, reads: Set(),   mayFail: true,  mayFinish: false, outside: false },
    { name: "调渠道扣款",  order: 20, reads: Set(10), mayFail: false, mayFinish: false, outside: true  },
    { name: "落单",       order: 30, reads: Set(20), mayFail: true,  mayFinish: false, outside: false },
  ]
}

// 好的：框架排序、出错就停。
module P01_ok {
  import MessageSteps.*
  import SequentialChain(STEPS = handleCallback, SKIP = Set(), ENGINE_SORTS = true, ENGINE_STOPS_ON_ERROR = true, ENGINE_HONORS_SKIP = true, ENGINE_RECORDS_ERROR = true).*
}
// 好的：调用方要求跳过「转成内部格式」这一步。
module P01_ok_with_skip {
  import MessageSteps.*
  import SequentialChain(STEPS = handleCallback, SKIP = Set(30), ENGINE_SORTS = true, ENGINE_STOPS_ON_ERROR = true, ENGINE_HONORS_SKIP = true, ENGINE_RECORDS_ERROR = true).*
}
// 坏的：框架不排序，按代码里写的先后执行。
module P01_engine_does_not_sort {
  import MessageSteps.*
  import SequentialChain(STEPS = handleCallback, SKIP = Set(), ENGINE_SORTS = false, ENGINE_STOPS_ON_ERROR = true, ENGINE_HONORS_SKIP = true, ENGINE_RECORDS_ERROR = true).*
}
// 坏的：某一步抛了异常，框架还接着往下做。
module P01_engine_ignores_error {
  import MessageSteps.*
  import SequentialChain(STEPS = handleCallback, SKIP = Set(), ENGINE_SORTS = true, ENGINE_STOPS_ON_ERROR = false, ENGINE_HONORS_SKIP = true, ENGINE_RECORDS_ERROR = true).*
}
// 坏的：顺序号重复。
module P01_duplicate_order {
  import MessageSteps.*
  import SequentialChain(STEPS = duplicateOrder, SKIP = Set(), ENGINE_SORTS = true, ENGINE_STOPS_ON_ERROR = true, ENGINE_HONORS_SKIP = true, ENGINE_RECORDS_ERROR = true).*
}
// 坏的：拿只往前走的步骤链去做需要撤销的事。
module P01_used_where_undo_needed {
  import MessageSteps.*
  import SequentialChain(STEPS = needsUndo, SKIP = Set(), ENGINE_SORTS = true, ENGINE_STOPS_ON_ERROR = true, ENGINE_HONORS_SKIP = true, ENGINE_RECORDS_ERROR = true).*
}
// 坏的：框架不理会「要跳过哪些步骤」。
module P01_engine_ignores_skip {
  import MessageSteps.*
  import SequentialChain(STEPS = handleCallback, SKIP = Set(30), ENGINE_SORTS = true, ENGINE_STOPS_ON_ERROR = true, ENGINE_HONORS_SKIP = false, ENGINE_RECORDS_ERROR = true).*
}
// 坏的：某一步抛了异常，框架停了，但没把它记进上下文。
module P01_engine_drops_error {
  import MessageSteps.*
  import SequentialChain(STEPS = handleCallback, SKIP = Set(), ENGINE_SORTS = true, ENGINE_STOPS_ON_ERROR = true, ENGINE_HONORS_SKIP = true, ENGINE_RECORDS_ERROR = false).*
}
// 坏的：框架把异常吞了，既不停也不记。出过错的这一趟会被当成正常走完。
module P01_engine_swallows_error {
  import MessageSteps.*
  import SequentialChain(STEPS = handleCallback, SKIP = Set(), ENGINE_SORTS = true, ENGINE_STOPS_ON_ERROR = false, ENGINE_HONORS_SKIP = true, ENGINE_RECORDS_ERROR = false).*
}

// ═════════════════════════════════════════════════════════════════════════════
// 变体 S09：作用域资源
//
// 事先不知道会拿到哪些资源，只能边拿边登记怎么还；离开这段流程时，不管成功失败，
// 框架按相反的顺序全部归还。
// ═════════════════════════════════════════════════════════════════════════════

module ScopedResources {

  // ───────────── 业务填的 ─────────────

  // 这段流程里可能会拿的资源。拿哪些、拿几个，运行时才知道。
  const RESOURCES: Set[str]

  // ───────────── 落地时要定的事 ─────────────

  // 「拿到资源」和「登记怎么还」是不是同一个动作。
  // 不是的话，两者之间流程可能出错离开（对应 S09 的 R4、R7）。
  const REGISTER_WITH_ACQUIRE: bool

  // 归还动作会不会失败。内核里一律不会（R6）；业务里远程退额度可能失败（R11）。
  const RELEASE_MAY_FAIL: bool

  // 一个归还失败以后，框架是接着还其余的，还是停下。
  const CONTINUE_AFTER_FAILED_RELEASE: bool

  // 业务代码会不会对已经登记过的资源再手动还一次（R10 禁止这样做）。
  const MANUAL_RELEASE: bool

  // ───────────── 状态 ─────────────

  type Phase = InBody | Leaving | Left

  type State = {
    phase: Phase,
    held: Set[str],            // 外面真实占着的资源
    pending: Set[str],         // 拿到了但还没登记的（只有两个动作分开时才会有）
    registered: List[str],     // 登记簿，后登记的在前
    acquired: List[str],       // 拿到的先后
    released: List[str],       // 框架归还的先后
    failedReleases: Set[str],  // 归还失败、记进了待处理表的
    doubleRelease: bool,       // 有没有哪个资源被还了两次
  }

  var s: State

  // ───────────── 框架：固定的流程 ─────────────

  action init = s' = {
    phase: InBody, held: Set(), pending: Set(), registered: [], acquired: [], released: [],
    failedReleases: Set(), doubleRelease: false,
  }

  // 业务拿一样资源。可能拿不到；拿到了，框架在同一个动作里登记（如果落地时是这样定的）。
  action acquire = {
    nondet r = RESOURCES.oneOf()
    nondet got = Set(true, false).oneOf()
    all {
      s.phase == InBody, not(s.acquired.select(x => x == r).length() > 0),
      s' = if (not(got)) s
           else if (REGISTER_WITH_ACQUIRE)
             { ...s, held: s.held.union(Set(r)), acquired: s.acquired.append(r), registered: [r].concat(s.registered) }
           else
             { ...s, held: s.held.union(Set(r)), acquired: s.acquired.append(r), pending: s.pending.union(Set(r)) },
    }
  }

  // 分开登记（只有 REGISTER_WITH_ACQUIRE 为假时才有这个动作）
  action registerLater = {
    nondet r = s.pending.oneOf()
    all {
      s.phase == InBody, s.pending.size() > 0,
      s' = { ...s, pending: s.pending.exclude(Set(r)), registered: [r].concat(s.registered) },
    }
  }

  // 业务手动归还一样已经登记过的资源
  action manualRelease = {
    nondet r = s.held.oneOf()
    all {
      MANUAL_RELEASE, s.phase == InBody, s.held.size() > 0,
      s' = { ...s, held: s.held.exclude(Set(r)) },
    }
  }

  // 离开这段流程：正常结束或者中途出错，框架走的是同一条路
  action leave = all { s.phase == InBody, s' = { ...s, phase: Leaving } }

  // 框架归还登记簿最上面那一样
  action releaseTop = {
    nondet fails = (if (RELEASE_MAY_FAIL) Set(true, false) else Set(false)).oneOf()
    val r = s.registered.head()
    all {
      s.phase == Leaving, s.registered.length() > 0,
      s' = if (fails and not(CONTINUE_AFTER_FAILED_RELEASE))
             // 停下：登记簿里剩下的都不还了
             { ...s, phase: Left, failedReleases: s.failedReleases.union(Set(r)) }
           else if (fails)
             { ...s, registered: s.registered.tail(), released: s.released.append(r),
               failedReleases: s.failedReleases.union(Set(r)) }
           else
             { ...s, registered: s.registered.tail(), released: s.released.append(r),
               doubleRelease: s.doubleRelease or not(s.held.contains(r)),
               held: s.held.exclude(Set(r)) },
    }
  }

  action step = any {
    acquire, registerLater, manualRelease, leave, releaseTop,
    all { s.phase == Leaving, s.registered.length() == 0, s' = { ...s, phase: Left } },
    all { s.phase == Left, s' = s },
  }

  // ───────────── 规则 ─────────────

  /// 规则一：离开以后，外面不再占着任何资源；还不掉的都记在待处理表里（对应 S09 的 R6、R7、R11）。
  val nothingLeaked = (s.phase == Left) implies (s.held.subseteq(s.failedReleases))

  /// 规则二：归还的顺序和拿到的顺序相反（设计旋钮「释放顺序」）。
  val releaseInReverse = s.released.indices().forall(i => s.released.indices().forall(j =>
    i < j implies s.acquired.indices().exists(a => s.acquired.indices().exists(b =>
      s.acquired[a] == s.released[i] and s.acquired[b] == s.released[j] and a > b))))

  /// 规则三：同一样资源不会被还两次（对应 R10）。
  val neverReleasedTwice = not(s.doubleRelease)

  /// 规则四：一个归还失败，不影响其余资源的归还（对应 R11）。
  val oneFailureDoesNotBlockOthers = (s.phase == Left) implies
    s.acquired.indices().forall(a => s.released.indices().exists(i => s.released[i] == s.acquired[a])
      or s.failedReleases.contains(s.acquired[a]) or s.pending.contains(s.acquired[a]))

  val allRules = and { nothingLeaked, releaseInReverse, neverReleasedTwice, oneFailureDoesNotBlockOthers }
}

// 好的：拿到就登记，归还不失败。
module S09_ok {
  import ScopedResources(RESOURCES = Set("分布式锁", "临时文件", "游标"),
    REGISTER_WITH_ACQUIRE = true, RELEASE_MAY_FAIL = false, CONTINUE_AFTER_FAILED_RELEASE = true, MANUAL_RELEASE = false).*
}
// 好的：归还可能失败，失败的记下来，接着还其余的。
module S09_ok_release_may_fail {
  import ScopedResources(RESOURCES = Set("优惠券", "积分", "满减额度"),
    REGISTER_WITH_ACQUIRE = true, RELEASE_MAY_FAIL = true, CONTINUE_AFTER_FAILED_RELEASE = true, MANUAL_RELEASE = false).*
}
// 坏的：先拿到，过一会儿再登记。两件事：中间离开就漏还；登记的先后可能和拿到的先后不一样，归还顺序就乱了。
module S09_register_later {
  import ScopedResources(RESOURCES = Set("分布式锁", "临时文件"),
    REGISTER_WITH_ACQUIRE = false, RELEASE_MAY_FAIL = false, CONTINUE_AFTER_FAILED_RELEASE = true, MANUAL_RELEASE = false).*
}
// 坏的：一个归还失败，框架就停下不还了。
module S09_stop_on_failed_release {
  import ScopedResources(RESOURCES = Set("优惠券", "积分", "满减额度"),
    REGISTER_WITH_ACQUIRE = true, RELEASE_MAY_FAIL = true, CONTINUE_AFTER_FAILED_RELEASE = false, MANUAL_RELEASE = false).*
}
// 坏的：业务代码对已登记的资源又手动还了一次。
module S09_manual_release {
  import ScopedResources(RESOURCES = Set("分布式锁", "临时文件"),
    REGISTER_WITH_ACQUIRE = true, RELEASE_MAY_FAIL = false, CONTINUE_AFTER_FAILED_RELEASE = true, MANUAL_RELEASE = true).*
}

// ───────────── 检查清单：check.py 读这些行，逐条跑并和预期比对 ─────────────
// @check A_memory_no_crash allRules ok
// @check A_memory_no_crash undoAtMostOnce ok
// @check A_memory_no_crash doAtMostOnce ok
// @check A_memory_no_crash undoOnlyWhatHappened ok
// @check A_memory_no_crash wellFormed ok static
// @check B_memory_crash cleanAfterRollback violation
// @check B_memory_crash completeAfterSuccess ok
// @check B_memory_crash doInDeclaredOrder ok
// @check B_memory_crash undoInReverse ok
// @check C_effect_first_crash cleanAfterRollback violation
// @check C_effect_first_crash completeAfterSuccess ok
// @check D_intent_first_no_decision cleanAfterRollback ok
// @check D_intent_first_no_decision completeAfterSuccess violation
// @check D2_intent_first_full allRules ok
// @check D2_intent_first_full undoAtMostOnce violation
// @check D2_intent_first_full doAtMostOnce violation
// @check D2_intent_first_full undoOnlyWhatHappened violation
// @check E_bad_table wellFormed violation static
// @check E_bad_table cleanAfterRollback violation
// @check F_ignore_unknown wellFormed ok static
// @check F_ignore_unknown cleanAfterRollback violation
// @check G_undo_unknown allRules ok
// @check H_undo_same_order undoInReverse violation
// @check H_undo_same_order doInDeclaredOrder ok
// @check I_trust_intent doInDeclaredOrder violation
// @check I_trust_intent completeAfterSuccess violation
// P01 顺序步骤链
// @check P01_engine_ignores_skip skippedNeverRun violation
// @check P01_engine_drops_error errorRecorded violation
// @check P01_engine_swallows_error allDoneOnSuccess violation
// @check P01_engine_swallows_error errorRecorded violation
// @check P01_ok wellFormed ok static
// @check P01_ok allRules ok
// @check P01_ok_with_skip allRules ok
// @check P01_engine_does_not_sort runInOrder violation
// @check P01_engine_does_not_sort inputsReady violation
// @check P01_engine_does_not_sort skippedNeverRun ok
// @check P01_engine_ignores_error nothingAfterStop violation
// @check P01_duplicate_order wellFormed violation static
// @check P01_duplicate_order runInOrder violation
// @check P01_used_where_undo_needed wellFormed violation static
// @check P01_used_where_undo_needed nothingLeftOnFailure violation
// @check P01_used_where_undo_needed runInOrder ok
// S09 作用域资源
// @check S09_ok allRules ok
// @check S09_ok_release_may_fail allRules ok
// @check S09_register_later nothingLeaked violation
// @check S09_register_later releaseInReverse violation
// @check S09_stop_on_failed_release nothingLeaked violation
// @check S09_stop_on_failed_release oneFailureDoesNotBlockOthers violation
// @check S09_manual_release neverReleasedTwice violation
