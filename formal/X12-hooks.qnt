// -*- mode: Bluespec; -*-
// 构形 X12「钩子」的形式化描述。三个变体各一个模块：
//   NotifierChain      S20 事件通知链（只想知情：回调不能改变结果）
//   HookVerdictStack   S22 钩子点与裁决栈（想有否决权：任一拒绝即拒绝）
//   WrapperStack       S41 同接口套层（包一层，调用前后都能做事，能改入参结果）
//
// 这份文件和任何编程语言、框架、存储都无关。它只说三件事：
//   1. 业务要填什么（订阅者表 / 检查者表 / 层表）；
//   2. 框架按什么固定流程走；
//   3. 无论回调怎么表现、落地方式怎么选，哪些话必须一直成立（见每个模块「规则」一节）。
//
// 三个变体里都把「规格卡没写但业务系统里是头等大事」的落地决定做成了 const，
// 具体是：
//   S20：通知在主流程提交之前发还是之后发；要不要用落盘的「待发表」扛住进程重启；
//        订阅者在回调里再发事件（嵌套）怎么处理。
//   S22：检查者抛异常算放行还是拒绝；没人登记检查者时算放行还是拒绝；
//        有人拒绝之后，后面的检查者还跑不跑。
//   S41：这个构形是「同一次调用、同一个线程里」层层转发，没有落盘、没有进程重启、
//        没有多个参与者同时来，所以这三项「落地要定的事」在这里不适用，模块里会说明。
//
// 怎么跑见同目录 README.md 与同名 .md 文件。

module NotifierChain {

  // ───────────── 业务填的：订阅者表（扩展点） ─────────────

  // 每个订阅者：名字、这次通知会不会抛异常、收到通知时会不会自己又发一个新事件（嵌套）。
  type SubscriberDecl = {
    name: str,
    throws: bool,
    republish: bool,
  }

  const SUBSCRIBERS: List[SubscriberDecl]

  // ───────────── 落地时要定的事（规格卡没写，业务系统里必须定） ─────────────

  // 主流程是先发通知再提交事务，还是先提交再发通知。
  //   "before-commit"  通知先发，提交可能后来才失败
  //   "after-commit"   提交先成功，通知后发
  const COMMIT_TIMING: str

  // 「还有一批通知没发出去」这件事要不要也落盘（只有 after-commit 时才谈得上）。
  // 落了盘，进程没了也能接着发；只在内存里，进程没了这批通知就丢了。
  const USE_OUTBOX: bool

  // 进程中途没了，最多考虑几次。
  const CRASHES: int

  // 订阅者在回调里又发了一个新事件，框架怎么处理：
  //   "queued"    排到队尾，等当前这一批订阅者都通知完再处理（推荐）
  //   "immediate" 马上插队处理，不等当前这批通知完（有问题的做法）
  //   "rejected"  框架直接拒绝这次嵌套发布，要求订阅者自己另开一个事务再发（也是可行的做法）
  const NEST_MODE: str

  // 最多嵌几层，防止无限循环。
  const NEST_BUDGET: int

  // ───────────── 框架有没有做该做的事（用来看少做一步会怎样） ─────────────

  // 一个订阅者抛异常，框架是不是把异常截住、照样接着通知下一个。为假表示没做到。
  const ISOLATE_FAILURES: bool

  // ───────────── 对扩展点的假设 ─────────────
  // 订阅者只认事件名字和事件带的数据，不引用、不依赖发出事件的那个模块（S20-R3、硬规则 5）。
  // 这里只有一种事件，所以不单独建模「对不认识的事件返回不关心」。

  // ───────────── 状态 ─────────────

  type Mode = Deciding | Notifying | Committing | Done | RolledBack | Aborted

  // 一条通知记录：第几轮（0 是主事件，大于 0 是嵌套出来的）、第几个订阅者、结果。
  type LogEntry = { round: int, step: int, kind: str }   // kind: "called" | "error"

  type State = {
    mode: Mode,
    queue: List[int],        // 排队等着被通知的各轮事件，队头是正在处理的那一轮
    idx: int,                 // 队头这一轮通知到第几个订阅者了
    log: List[LogEntry],
    rejected: List[int],      // 因为 NEST_MODE = "rejected" 被拒绝的嵌套轮次号
    nestBudget: int,
    nextRound: int,
    committed: bool,
    crashesLeft: int,
    round0Started: bool,      // 主事件这一轮有没有被排上队（哪怕后来又被冲掉）
  }

  var s: State

  pure val N = SUBSCRIBERS.length()

  // 启动时就能查：订阅者名字不能重复（和内核「同一节点重复登记被拒绝」对应，S20-R 的登记环节）。
  pure val wellFormed = and {
    N > 0,
    SUBSCRIBERS.indices().forall(i => SUBSCRIBERS.indices().forall(j =>
      i != j implies SUBSCRIBERS[i].name != SUBSCRIBERS[j].name)),
  }

  // ───────────── 小工具 ─────────────

  pure def behaviours(sub: SubscriberDecl): Set[str] =
    Set("ok").union(if (sub.throws) Set("throw") else Set())

  // nondet 的求值不受动作守卫保护，所以这里要自己挡住越界。
  pure def behavioursAt(st: State): Set[str] =
    if (N == 0 or st.idx >= N) Set("ok") else behaviours(SUBSCRIBERS[st.idx])

  pure def invokedAll(log: List[LogEntry], r: int): bool =
    0.to(N - 1).forall(i => log.indices().exists(k => log[k].round == r and log[k].step == i))

  // 嵌套"立即插队"时的简化处理：整批订阅者当场一次性跑完，不再产生更深一层嵌套，
  // 也不会失败。这是为了不让状态空间爆炸；它足够暴露"顺序被打乱"这条规则。
  pure def runRoundOnce(log: List[LogEntry], roundId: int): List[LogEntry] =
    range(0, N).foldl(log, (acc, i) => acc.append({ round: roundId, step: i, kind: "called" }))

  // ───────────── 框架：固定的流程 ─────────────

  action init = s' = {
    mode: Deciding, queue: [], idx: 0, log: [], rejected: [],
    nestBudget: NEST_BUDGET, nextRound: 1, committed: false, crashesLeft: CRASHES,
    round0Started: false,
  }

  // 主流程决定要不要往下走（比如要不要真的扣款）。
  action decide = {
    nondet proceed = Set(true, false).oneOf()
    all {
      s.mode == Deciding,
      s' = if (not(proceed)) { ...s, mode: Aborted }
           else if (COMMIT_TIMING == "before-commit")
             { ...s, mode: Notifying, queue: [0], round0Started: true }
           else { ...s, mode: Committing },
    }
  }

  // 提交事务。前置通知（before-commit）时，这是"通知已经发完之后"的最终提交；
  // 后置通知（after-commit）时，这是"发通知之前"的第一次提交。
  action commitStep = {
    nondet ok = Set(true, false).oneOf()
    all {
      s.mode == Committing,
      s' = if (not(ok)) { ...s, mode: RolledBack, committed: false }
           else if (COMMIT_TIMING == "after-commit" and not(s.round0Started))
             { ...s, mode: Notifying, queue: [0], committed: true, round0Started: true }
           else { ...s, mode: Done, committed: true },
    }
  }

  // 进程没了：落了盘的待发表还在，接着发；只在内存里的，这一批通知就丢了。
  action crash = all {
    s.mode == Notifying, s.crashesLeft > 0,
    s' = if (USE_OUTBOX) { ...s, crashesLeft: s.crashesLeft - 1 }
         else { ...s, crashesLeft: s.crashesLeft - 1, queue: [], idx: 0, mode: Done },
  }

  pure def afterNotify(st: State, outcome: str): State = {
    pure val r = st.queue.head()
    pure val sub = SUBSCRIBERS[st.idx]
    pure val baseLog = st.log.append({ round: r, step: st.idx, kind: if (outcome == "throw") "error" else "called" })
    pure val advanced = { ...st, log: baseLog, idx: st.idx + 1 }
    if (outcome == "throw" and not(ISOLATE_FAILURES))
      // 框架没做隔离：一个订阅者的异常把剩下没通知到的全冲掉
      { ...st, log: baseLog, queue: [], idx: 0, mode: Done }
    else if (sub.republish and st.nestBudget > 0)
      (
        if (NEST_MODE == "queued")
          { ...advanced, queue: st.queue.append(st.nextRound), nestBudget: st.nestBudget - 1, nextRound: st.nextRound + 1 }
        else if (NEST_MODE == "immediate")
          { ...advanced, log: runRoundOnce(baseLog, st.nextRound), nestBudget: st.nestBudget - 1, nextRound: st.nextRound + 1 }
        else
          { ...advanced, rejected: st.rejected.append(st.nextRound), nextRound: st.nextRound + 1 }
      )
    else advanced
  }

  action doNotifyStep = {
    nondet outcome = behavioursAt(s).oneOf()
    all {
      s.mode == Notifying, s.queue.length() > 0, s.idx < N,
      s' = afterNotify(s, outcome),
    }
  }

  // 队头这一轮通知完了：还有别的轮次就接着处理，没有了就看落地方式决定去哪。
  action roundDone = all {
    s.mode == Notifying, s.queue.length() > 0, s.idx == N,
    s' = if (s.queue.tail().length() > 0) { ...s, queue: s.queue.tail(), idx: 0 }
         else if (COMMIT_TIMING == "before-commit") { ...s, queue: [], idx: 0, mode: Committing }
         else { ...s, queue: [], idx: 0, mode: Done },
  }

  action step = any {
    decide, commitStep, crash, doNotifyStep, roundDone,
    all { s.mode == Done or s.mode == RolledBack or s.mode == Aborted, s' = s },
  }

  // ───────────── 规则：必须一直成立的话 ─────────────

  /// 规则一：主流程最终「做完」时，如果主事件这一轮曾经排上过队，
  /// 那么全部订阅者都必须被调用过（不管是正常调到还是报错）。
  /// 这条规则同时抓住了两类坏情况：进程没了把没落盘的通知冲没了；一个订阅者抛异常
  /// 却没有把剩下的也通知到。
  val allRound0Invoked = (s.mode == Done and s.round0Started) implies invokedAll(s.log, 0)

  /// 规则二：只要主事件这一轮已经通知出去过，主流程最终就不能是回滚。
  /// 对应「通知在提交前发，主流程后来回滚了，订阅者却已经当真了」。
  val notifyMatchesCommit = (s.mode == Done or s.mode == RolledBack) implies
    (s.log.indices().exists(k => s.log[k].round == 0) implies s.committed)

  /// 规则三：日志里轮次号只能不减：一旦处理到了某一轮，就不会再回去处理更早的一轮。
  /// 嵌套事件要么排队等现在这一轮做完，要么干脆不让现场插队；"立即插队"打破了这一条。
  val nestedRoundsFifo = s.log.indices().forall(k => s.log.indices().forall(m =>
    (k < m and s.log[k].round != s.log[m].round) implies s.log[k].round < s.log[m].round))

  val allRules = and { allRound0Invoked, notifyMatchesCommit, nestedRoundsFifo }

  // ───────────── 探针：问订阅者的作者能不能这样假设 ─────────────

  /// 探针：「我被调用时，排在我前面的订阅者一定都成功了，没有抛异常。」
  /// 这条在"框架正确隔离异常"的推荐做法下恰恰会被推翻：框架要求的就是——即使前面的
  /// 订阅者抛了异常，后面的也照样被调用——所以后面的订阅者不能假设前面的都成功了。
  val noAssumePredecessorsSucceeded = s.log.indices().forall(k => s.log[k].kind == "called" implies
    not(s.log.indices().exists(m => m < k and s.log[m].round == s.log[k].round and s.log[m].kind == "error")))
}

// ═════════════════════════════════════════════════════════════════════════════
// 变体 S22：钩子点与裁决栈
//
// 主流程在固定的点上依次问所有登记的检查者，每个给出放行或拒绝，任一拒绝即拒绝。
// 和 S20 的区别：S20 只通知、不能改结果；S22 的回调能决定主流程能不能往下走。
// ═════════════════════════════════════════════════════════════════════════════

module HookVerdictStack {

  // ───────────── 业务填的：检查者表（扩展点） ─────────────

  // 每个检查者：名字、会不会给出拒绝、会不会抛异常、执行时会不会留下收不回的副作用
  // （正确的检查者不该有副作用，这里故意留一个开关，用来证明"不许有副作用"这条有意义）。
  type CheckerDecl = {
    name: str,
    mayReject: bool,
    mayThrow: bool,
    hasSideEffect: bool,
  }

  const CHECKERS: List[CheckerDecl]

  // ───────────── 落地时要定的事（规格卡没写，业务系统里必须定） ─────────────

  // 有人拒绝之后，后面的检查者还调不调：真跑假跑，最终的放行/拒绝结论必须一致。
  const SHORT_CIRCUIT: bool

  // 检查者抛异常，算放行还是算拒绝。正确的落地必须是 "reject"（缺省必须拒绝）。
  const ON_EXCEPTION: str   // "reject" | "pass"

  // 一个检查者都没登记时，钩子点自己定的缺省结果。
  const EMPTY_DEFAULT: str  // "pass" | "reject"

  // ───────────── 框架有没有做该做的事（用来看少做一步会怎样） ─────────────

  // 引擎有没有把"任一拒绝就拒绝"这条合并规则做对；为真表示做错了——
  // 变成了"取最后一个跑完的检查者的裁决"，这样顺序就会影响结论。
  const BAD_MERGE: bool

  // 引擎有没有尊重钩子点自己定的空栈缺省；为假表示做错了（硬编码成放行）。
  const ENGINE_RESPECTS_EMPTY_DEFAULT: bool

  // ───────────── 对扩展点的假设 ─────────────
  // 检查者只返回放行或拒绝，不越权直接操作业务对象；检查者之间互相看不到对方的裁决。

  // ───────────── 状态 ─────────────

  type Entry = { step: int, verdict: str }   // verdict: "pass" | "reject" | "throw"

  type State = {
    mode: str,          // "running" | "done"
    idx: int,
    log: List[Entry],
    ran: Set[int],
    finalVerdict: str,  // "" | "pass" | "reject"
  }

  var s: State

  pure val N = CHECKERS.length()

  // 启动时就能查：检查者名字不能重复（对应 S22-R6「名字在同一钩子点内唯一」）。
  pure val wellFormed =
    CHECKERS.indices().forall(i => CHECKERS.indices().forall(j =>
      i != j implies CHECKERS[i].name != CHECKERS[j].name))

  action init = s' = { mode: "running", idx: 0, log: [], ran: Set(), finalVerdict: "" }

  pure def behaviours(c: CheckerDecl): Set[str] =
    Set("pass")
      .union(if (c.mayReject) Set("reject") else Set())
      .union(if (c.mayThrow) Set("throw") else Set())

  // nondet 的求值不受动作守卫保护，所以这里要自己挡住越界（包括 N == 0 的情形）。
  pure def behavioursAt(st: State): Set[str] =
    if (N == 0 or st.idx >= N) Set("pass") else behaviours(CHECKERS[st.idx])

  pure def effectiveVerdict(raw: str): str = if (raw == "throw") ON_EXCEPTION else raw

  pure def afterCheck(st: State, raw: str): State = {
    pure val eff = effectiveVerdict(raw)
    pure val newLog = st.log.append({ step: st.idx, verdict: raw })
    pure val newRan = st.ran.union(Set(st.idx))
    pure val newFinal = if (BAD_MERGE) eff else if (st.finalVerdict == "reject") "reject" else eff
    pure val stop = not(BAD_MERGE) and SHORT_CIRCUIT and eff == "reject"
    { mode: if (stop or st.idx + 1 == N) "done" else "running",
      idx: st.idx + 1, log: newLog, ran: newRan, finalVerdict: newFinal }
  }

  action runChecker = {
    nondet raw = behavioursAt(s).oneOf()
    all {
      N > 0, s.mode == "running", s.idx < N,
      s' = afterCheck(s, raw),
    }
  }

  // 一个检查者都没登记：引擎直接返回缺省值，不进入遍历（S22-R4：空栈缺省写在钩子点定义里）。
  action emptyFinish = all {
    N == 0, s.mode == "running",
    s' = { ...s, mode: "done",
           finalVerdict: if (ENGINE_RESPECTS_EMPTY_DEFAULT) EMPTY_DEFAULT else "pass" },
  }

  action step = any {
    runChecker, emptyFinish,
    all { s.mode == "done", s' = s },
  }

  // ───────────── 规则：必须一直成立的话 ─────────────

  pure def existsEffectiveReject(log: List[Entry]): bool =
    log.indices().exists(k => effectiveVerdict(log[k].verdict) == "reject")

  /// 规则一：最终裁决是拒绝，当且仅当确实有检查者给出了（算上异常换算之后的）拒绝。
  /// 这条管住了"短路还是全跑，结论必须一致"：不管 SHORT_CIRCUIT 是真是假，
  /// 只要合并规则本身写对了，这条就一直成立；合并规则写错了（BAD_MERGE）才会被推翻。
  val consistentMerge = (s.mode == "done" and N > 0) implies
    ((s.finalVerdict == "reject") == existsEffectiveReject(s.log))

  /// 规则二：只要有检查者真的抛过异常，最终裁决必须是拒绝——不管 ON_EXCEPTION 这个
  /// 落地决定选的是什么。这条专门用来验证"抛异常的缺省必须算拒绝"这个要求。
  val exceptionIsReject = (s.mode == "done") implies
    (s.log.indices().exists(k => s.log[k].verdict == "throw") implies s.finalVerdict == "reject")

  /// 规则三：一个检查者都没登记时，最终裁决必须等于钩子点自己声明的缺省值。
  val emptyDefaultRespected = (s.mode == "done" and N == 0) implies s.finalVerdict == EMPTY_DEFAULT

  /// 规则四：最终裁决是拒绝时，被引擎真的调用过的检查者里，不能有声明了副作用的。
  /// 违反这条，说明检查者表写错了：副作用已经发生，而且被别人否决了，收不回来。
  val sideEffectSafety = (s.mode == "done" and s.finalVerdict == "reject") implies
    not(s.ran.exists(i => CHECKERS[i].hasSideEffect))

  val allRules = and { consistentMerge, exceptionIsReject, emptyDefaultRespected, sideEffectSafety }
}

// ═════════════════════════════════════════════════════════════════════════════
// 变体 S41：同接口套层
//
// 一层包着同一个接口的下一层，大多数调用原样往下传，只拦自己关心的那几个；
// 每层自己决定往不往里传、传几次；层的顺序只在一个地方声明，进去的顺序和出来的
// 顺序相反。和 S22 的区别：S22 的检查者互相看不到、只返回一个裁决，往不往下走由
// 框架按合并规则决定；S41 的每一层自己拿着"下一层"，能传两次、能不传、能改结果。
// ═════════════════════════════════════════════════════════════════════════════

module WrapperStack {

  // ───────────── 业务填的：层表（扩展点） ─────────────

  // 每一层：名字、会不会"不往里传、自己给结果"、会不会在"往里传"之前抛异常、
  // 会不会"往里传两次"（这是一种错误写法，留着是为了证明"恰好一次"这条规则不是空话）。
  type LayerDecl = {
    name: str,
    canSkip: bool,
    canThrowBefore: bool,
    canDouble: bool,
  }

  const LAYERS: List[LayerDecl]

  // ───────────── 框架有没有做该做的事（用来看少做一步会怎样） ─────────────

  // 某一层在"往里传"之前抛异常，框架是不是照样让外面几层的"调用后"部分执行
  // （比如释放它们在"调用前"拿到的东西）。为假表示框架把这一步漏掉了。
  const ENGINE_UNWINDS_ON_THROW: bool

  // 框架做"调用后"部分时是不是按"进去的反过来"；为真表示做错了（按进去的顺序做）。
  const ENGINE_UNWINDS_SAME_ORDER: bool

  // ───────────── 落地时要定的事 ─────────────
  // 这个构形是"同一次调用、同一个线程里"层层转发：调用方发起一次调用，各层按声明的
  // 顺序进去又出来，整件事在一次方法调用的生命周期里做完。没有要落盘的状态、没有
  // 进程中途重启的问题、不存在"提交前后"的先后关系、也不是多个参与者同时跑同一段
  // 代码（并发调用各自有各自的一份调用栈）。所以规格卡模板里"落地时要定的事"那四项
  // 在这里都用不上，这里不硬加。

  // ───────────── 对扩展点的假设 ─────────────
  // 每一层只覆盖自己要拦的方法，其余方法由转发基类代做，这里不建模（它是结构性的，
  // 不是运行时的行为，建模的重点是"调不调下一层、调几次、顺序对不对"）。

  // ───────────── 状态 ─────────────

  type Phase = Entering | Returning | Done

  type State = {
    phase: Phase,
    pos: int,                  // 正在进第几层（0 = 最外层）
    baseCallCount: int,        // 真正干活的那个实现被调用了几次
    thrown: bool,
    enteredBefore: List[int],  // 已经做完"调用前"部分的层，按进入顺序
    exitedAfter: List[int],    // 已经做完"调用后"部分的层，按处理顺序
    toUnwind: List[int],       // 还排队等着做"调用后"部分的层
  }

  var s: State

  pure val N = LAYERS.length()

  // 启动时就能查：层数至少一层；层名不能重复（对应 S41-R9：重名在构建时就该报错）。
  pure val wellFormed = and {
    N > 0,
    LAYERS.indices().forall(i => LAYERS.indices().forall(j =>
      i != j implies LAYERS[i].name != LAYERS[j].name)),
  }

  action init = s' = {
    phase: Entering, pos: 0, baseCallCount: 0, thrown: false,
    enteredBefore: [], exitedAfter: [], toUnwind: [],
  }

  pure def behaviours(l: LayerDecl): Set[str] =
    Set("delegate")
      .union(if (l.canSkip) Set("skip") else Set())
      .union(if (l.canThrowBefore) Set("throw") else Set())
      .union(if (l.canDouble) Set("double") else Set())

  // nondet 的求值不受动作守卫保护，所以这里要自己挡住越界。
  pure def behavioursAt(st: State): Set[str] =
    if (N == 0 or st.pos >= N) Set("delegate") else behaviours(LAYERS[st.pos])

  pure def reverseList(xs: List[int]): List[int] = xs.foldl([], (acc, x) => [x].concat(acc))

  pure def unwindOrder(upTo: int): List[int] =
    if (ENGINE_UNWINDS_SAME_ORDER) range(0, upTo) else reverseList(range(0, upTo))

  // 某一层"往里传两次"的简化处理：直接记两次 baseCallCount，不逐层展开第二次调用
  // 经过的每一层（那需要完整的调用栈，这里只关心"恰好一次"这条规则会不会被推翻）。
  pure def afterEnter(st: State, behaviour: str): State = {
    pure val entered = st.enteredBefore.append(st.pos)
    if (behaviour == "throw")
      { ...st, enteredBefore: entered, thrown: true, phase: Returning,
        toUnwind: if (ENGINE_UNWINDS_ON_THROW) unwindOrder(st.pos) else [] }
    else if (behaviour == "skip")
      { ...st, enteredBefore: entered, phase: Returning, toUnwind: unwindOrder(st.pos + 1) }
    else if (behaviour == "double")
      { ...st, enteredBefore: entered, baseCallCount: st.baseCallCount + 2,
        phase: Returning, toUnwind: unwindOrder(st.pos + 1) }
    else { ...st, enteredBefore: entered, pos: st.pos + 1 }
  }

  action enterLayer = {
    nondet b = behavioursAt(s).oneOf()
    all {
      s.phase == Entering, s.pos < N,
      s' = afterEnter(s, b),
    }
  }

  // 走到最里面，调用真正干活的那个实现。
  action callBase = all {
    s.phase == Entering, s.pos == N,
    s' = { ...s, baseCallCount: s.baseCallCount + 1, phase: Returning, toUnwind: unwindOrder(N) },
  }

  action unwindStep = all {
    s.phase == Returning, s.toUnwind.length() > 0,
    s' = { ...s, exitedAfter: s.exitedAfter.append(s.toUnwind.head()), toUnwind: s.toUnwind.tail() },
  }

  action finish = all {
    s.phase == Returning, s.toUnwind.length() == 0,
    s' = { ...s, phase: Done },
  }

  action step = any {
    enterLayer, callBase, unwindStep, finish,
    all { s.phase == Done, s' = s },
  }

  // ───────────── 规则：必须一直成立的话 ─────────────

  /// 规则一：真正干活的那个实现，一次调用里最多被叫一次。
  val baseCalledAtMostOnce = s.baseCallCount <= 1

  /// 规则二：某一层在"往里传"之前抛异常时，外面那几层（排在它前面、已经做完
  /// "调用前"部分的层）的"调用后"部分必须都执行到。
  val cleanupRunsOnThrow = (s.phase == Done and s.thrown) implies
    0.to(s.pos - 1).forall(j => s.exitedAfter.indices().exists(k => s.exitedAfter[k] == j))

  /// 规则三："调用后"部分执行的顺序和"调用前"部分进入的顺序正好相反。
  val exitsInReverseOrder = s.exitedAfter.indices().forall(i => s.exitedAfter.indices().forall(j =>
    i < j implies s.exitedAfter[i] > s.exitedAfter[j]))

  val allRules = and { baseCalledAtMostOnce, cleanupRunsOnThrow, exitsInReverseOrder }
}

// ───────────── 几张具体的表：支付成功后的订阅者 ─────────────

module PaymentSubscribers {
  pure val afterPaid = [
    { name: "积分", throws: false, republish: false },
    { name: "短信", throws: false, republish: false },
  ]
  // 其中一个订阅者会抛异常，用来看框架隔不隔离失败
  pure val withThrowingSubscriber = [
    { name: "积分", throws: true, republish: false },
    { name: "短信", throws: false, republish: false },
  ]
  // 积分发完之后自己又发一个"积分已到账"事件（嵌套）
  pure val withRepublish = [
    { name: "积分", throws: false, republish: true },
    { name: "审计", throws: false, republish: false },
  ]
  // 两个订阅者重名
  pure val duplicateNames = [
    { name: "积分", throws: false, republish: false },
    { name: "积分", throws: false, republish: false },
  ]
}

// ───────────── 几种落地方式，各查一遍（S20） ─────────────

// 好的：提交之后才发通知，待发表落盘，异常隔离做到了。
module S20_ok {
  import PaymentSubscribers.*
  import NotifierChain(SUBSCRIBERS = afterPaid, COMMIT_TIMING = "after-commit", USE_OUTBOX = true,
    CRASHES = 1, NEST_MODE = "rejected", NEST_BUDGET = 1, ISOLATE_FAILURES = true).*
}
// 坏的：先发通知再提交，提交后来失败（回滚），订阅者已经当真了。
module S20_before_commit_rollback {
  import PaymentSubscribers.*
  import NotifierChain(SUBSCRIBERS = afterPaid, COMMIT_TIMING = "before-commit", USE_OUTBOX = true,
    CRASHES = 0, NEST_MODE = "rejected", NEST_BUDGET = 0, ISOLATE_FAILURES = true).*
}
// 坏的：提交后才发通知，但待发表只在内存里，进程没了通知就丢了。
module S20_after_commit_no_outbox_crash {
  import PaymentSubscribers.*
  import NotifierChain(SUBSCRIBERS = afterPaid, COMMIT_TIMING = "after-commit", USE_OUTBOX = false,
    CRASHES = 1, NEST_MODE = "rejected", NEST_BUDGET = 0, ISOLATE_FAILURES = true).*
}
// 坏的：积分订阅者抛异常，框架没有隔离，短信订阅者收不到通知了。
module S20_no_isolation {
  import PaymentSubscribers.*
  import NotifierChain(SUBSCRIBERS = withThrowingSubscriber, COMMIT_TIMING = "after-commit", USE_OUTBOX = true,
    CRASHES = 0, NEST_MODE = "rejected", NEST_BUDGET = 0, ISOLATE_FAILURES = false).*
}
// 好的：同样有订阅者会抛异常，但框架做了隔离，短信照样收到。
module S20_isolation_ok {
  import PaymentSubscribers.*
  import NotifierChain(SUBSCRIBERS = withThrowingSubscriber, COMMIT_TIMING = "after-commit", USE_OUTBOX = true,
    CRASHES = 0, NEST_MODE = "rejected", NEST_BUDGET = 0, ISOLATE_FAILURES = true).*
}
// 坏的：订阅者发的嵌套事件被马上插队处理，打乱了处理顺序。
module S20_nest_immediate {
  import PaymentSubscribers.*
  import NotifierChain(SUBSCRIBERS = withRepublish, COMMIT_TIMING = "after-commit", USE_OUTBOX = true,
    CRASHES = 0, NEST_MODE = "immediate", NEST_BUDGET = 1, ISOLATE_FAILURES = true).*
}
// 好的：嵌套事件排到队尾，等这一批通知完再处理。
module S20_nest_queued {
  import PaymentSubscribers.*
  import NotifierChain(SUBSCRIBERS = withRepublish, COMMIT_TIMING = "after-commit", USE_OUTBOX = true,
    CRASHES = 0, NEST_MODE = "queued", NEST_BUDGET = 1, ISOLATE_FAILURES = true).*
}
// 坏的：订阅者表里两个名字重复。
module S20_bad_table {
  import PaymentSubscribers.*
  import NotifierChain(SUBSCRIBERS = duplicateNames, COMMIT_TIMING = "after-commit", USE_OUTBOX = true,
    CRASHES = 0, NEST_MODE = "rejected", NEST_BUDGET = 0, ISOLATE_FAILURES = true).*
}

// ───────────── 几张具体的表：提现前的检查者 ─────────────

module WithdrawalCheckers {
  pure val normal = [
    { name: "黑名单", mayReject: true, mayThrow: false, hasSideEffect: false },
    { name: "风控",   mayReject: true, mayThrow: false, hasSideEffect: false },
  ]
  // 黑名单检查者会抛异常，用来看"异常算不算拒绝"这个落地决定选错了会怎样
  pure val withThrowingChecker = [
    { name: "黑名单", mayReject: false, mayThrow: true, hasSideEffect: false },
    { name: "风控",   mayReject: false, mayThrow: false, hasSideEffect: false },
  ]
  // 第一个检查者有副作用（写流水），第二个可能拒绝
  pure val withSideEffect = [
    { name: "写流水", mayReject: false, mayThrow: false, hasSideEffect: true },
    { name: "风控",   mayReject: true,  mayThrow: false, hasSideEffect: false },
  ]
  pure val duplicateNames = [
    { name: "黑名单", mayReject: true, mayThrow: false, hasSideEffect: false },
    { name: "黑名单", mayReject: true, mayThrow: false, hasSideEffect: false },
  ]
}

// ───────────── 几种落地方式，各查一遍（S22） ─────────────

// 好的：短路执行，异常算拒绝，没人登记时拒绝，合并规则写对了。
module S22_ok {
  import WithdrawalCheckers.*
  import HookVerdictStack(CHECKERS = normal, SHORT_CIRCUIT = true, ON_EXCEPTION = "reject",
    EMPTY_DEFAULT = "reject", BAD_MERGE = false, ENGINE_RESPECTS_EMPTY_DEFAULT = true).*
}
// 好的：同一张表，但全部跑完不短路——结论必须和短路时一致。
module S22_ok_run_all {
  import WithdrawalCheckers.*
  import HookVerdictStack(CHECKERS = normal, SHORT_CIRCUIT = false, ON_EXCEPTION = "reject",
    EMPTY_DEFAULT = "reject", BAD_MERGE = false, ENGINE_RESPECTS_EMPTY_DEFAULT = true).*
}
// 坏的：引擎的合并规则写错了，变成"取最后一个检查者的裁决"。
module S22_bad_merge {
  import WithdrawalCheckers.*
  import HookVerdictStack(CHECKERS = normal, SHORT_CIRCUIT = true, ON_EXCEPTION = "reject",
    EMPTY_DEFAULT = "reject", BAD_MERGE = true, ENGINE_RESPECTS_EMPTY_DEFAULT = true).*
}
// 坏的：检查者抛异常被当成放行处理了（应该是拒绝）。
module S22_exception_as_pass {
  import WithdrawalCheckers.*
  import HookVerdictStack(CHECKERS = withThrowingChecker, SHORT_CIRCUIT = true, ON_EXCEPTION = "pass",
    EMPTY_DEFAULT = "reject", BAD_MERGE = false, ENGINE_RESPECTS_EMPTY_DEFAULT = true).*
}
// 坏的：一个检查者都没登记，钩子点定义里写的是"拒绝"，引擎却硬编码成放行。
module S22_empty_default_broken {
  import HookVerdictStack(CHECKERS = [], SHORT_CIRCUIT = true, ON_EXCEPTION = "reject",
    EMPTY_DEFAULT = "reject", BAD_MERGE = false, ENGINE_RESPECTS_EMPTY_DEFAULT = false).*
}
// 坏的：第一个检查者写流水（副作用），第二个检查者后来拒绝了，流水收不回来。
module S22_side_effect {
  import WithdrawalCheckers.*
  import HookVerdictStack(CHECKERS = withSideEffect, SHORT_CIRCUIT = false, ON_EXCEPTION = "reject",
    EMPTY_DEFAULT = "reject", BAD_MERGE = false, ENGINE_RESPECTS_EMPTY_DEFAULT = true).*
}
// 坏的：检查者表里两个名字重复。
module S22_bad_table {
  import WithdrawalCheckers.*
  import HookVerdictStack(CHECKERS = duplicateNames, SHORT_CIRCUIT = true, ON_EXCEPTION = "reject",
    EMPTY_DEFAULT = "reject", BAD_MERGE = false, ENGINE_RESPECTS_EMPTY_DEFAULT = true).*
}

// ───────────── 几张具体的表：支付渠道客户端套的层 ─────────────

module ChannelGatewayLayers {
  pure val normal = [
    { name: "打点", canSkip: false, canThrowBefore: false, canDouble: false },
    { name: "限流", canSkip: true,  canThrowBefore: false, canDouble: false },
  ]
  // 重试层会不小心往里传两次
  pure val withDoubleCall = [
    { name: "重试", canSkip: false, canThrowBefore: false, canDouble: true },
    { name: "限流", canSkip: false, canThrowBefore: false, canDouble: false },
  ]
  // 打点层（最外层）正常进入；鉴权层（排在它里面）在往里传之前会抛异常，
  // 这样才能测出"打点层已经做完的调用前部分，要不要在这次异常里得到清理"。
  pure val withThrow = [
    { name: "打点", canSkip: false, canThrowBefore: false, canDouble: false },
    { name: "鉴权", canSkip: false, canThrowBefore: true,  canDouble: false },
  ]
  pure val threeLayers = [
    { name: "a", canSkip: false, canThrowBefore: false, canDouble: false },
    { name: "b", canSkip: false, canThrowBefore: false, canDouble: false },
    { name: "c", canSkip: false, canThrowBefore: false, canDouble: false },
  ]
  pure val duplicateNames = [
    { name: "a", canSkip: false, canThrowBefore: false, canDouble: false },
    { name: "a", canSkip: false, canThrowBefore: false, canDouble: false },
  ]
}

// ───────────── 几种落地方式，各查一遍（S41） ─────────────

// 好的：框架正确地在抛异常时做善后，按反过来的顺序做"调用后"部分。
module S41_ok {
  import ChannelGatewayLayers.*
  import WrapperStack(LAYERS = normal, ENGINE_UNWINDS_ON_THROW = true, ENGINE_UNWINDS_SAME_ORDER = false).*
}
// 坏的：重试层把"往里传"当成了可以传两次。
module S41_double_call {
  import ChannelGatewayLayers.*
  import WrapperStack(LAYERS = withDoubleCall, ENGINE_UNWINDS_ON_THROW = true, ENGINE_UNWINDS_SAME_ORDER = false).*
}
// 坏的：鉴权层抛异常，框架没有让外层做"调用后"的善后。
module S41_throw_no_unwind {
  import ChannelGatewayLayers.*
  import WrapperStack(LAYERS = withThrow, ENGINE_UNWINDS_ON_THROW = false, ENGINE_UNWINDS_SAME_ORDER = false).*
}
// 好的：同样是鉴权层抛异常，但框架正确地让打点层的"调用后"部分执行了。
module S41_throw_ok {
  import ChannelGatewayLayers.*
  import WrapperStack(LAYERS = withThrow, ENGINE_UNWINDS_ON_THROW = true, ENGINE_UNWINDS_SAME_ORDER = false).*
}
// 坏的：三层都往里传到底，但框架做"调用后"部分时顺序和进去的顺序一样（没有反过来）。
module S41_reverse_bug {
  import ChannelGatewayLayers.*
  import WrapperStack(LAYERS = threeLayers, ENGINE_UNWINDS_ON_THROW = true, ENGINE_UNWINDS_SAME_ORDER = true).*
}
// 坏的：层表里两个名字重复。
module S41_bad_table {
  import ChannelGatewayLayers.*
  import WrapperStack(LAYERS = duplicateNames, ENGINE_UNWINDS_ON_THROW = true, ENGINE_UNWINDS_SAME_ORDER = false).*
}

// ───────────── 检查清单：check.py 读这些行，逐条跑并和预期比对 ─────────────
// S20 事件通知链
// @check S20_ok allRules ok
// @check S20_ok wellFormed ok static
// @check S20_before_commit_rollback notifyMatchesCommit violation
// @check S20_before_commit_rollback allRound0Invoked ok
// @check S20_after_commit_no_outbox_crash allRound0Invoked violation
// @check S20_after_commit_no_outbox_crash notifyMatchesCommit ok
// @check S20_no_isolation allRound0Invoked violation
// @check S20_isolation_ok allRound0Invoked ok
// @check S20_isolation_ok noAssumePredecessorsSucceeded violation
// @check S20_nest_immediate nestedRoundsFifo violation
// @check S20_nest_queued nestedRoundsFifo ok
// @check S20_nest_queued allRound0Invoked ok
// @check S20_bad_table wellFormed violation static
// S22 钩子点与裁决栈
// @check S22_ok allRules ok
// @check S22_ok wellFormed ok static
// @check S22_ok_run_all consistentMerge ok
// @check S22_bad_merge consistentMerge violation
// @check S22_exception_as_pass exceptionIsReject violation
// @check S22_exception_as_pass consistentMerge ok
// @check S22_empty_default_broken emptyDefaultRespected violation
// @check S22_side_effect sideEffectSafety violation
// @check S22_bad_table wellFormed violation static
// S41 同接口套层
// @check S41_ok allRules ok
// @check S41_ok wellFormed ok static
// @check S41_double_call baseCalledAtMostOnce violation
// @check S41_throw_no_unwind cleanupRunsOnThrow violation
// @check S41_throw_ok cleanupRunsOnThrow ok
// @check S41_reverse_bug exitsInReverseOrder violation
// @check S41_bad_table wellFormed violation static
