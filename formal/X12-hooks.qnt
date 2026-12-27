// -*- mode: Bluespec; -*-
// 构形 X12「钩子」的形式化描述。四个变体各一个模块：
//   NotifierChain      S20 事件通知链（只想知情：回调不能改变结果）
//   HookVerdictStack   S22 钩子点与裁决栈（想有否决权：任一拒绝即拒绝）
//   WrapperStack       S41 同接口套层（包一层，调用前后都能做事，能改入参结果）
//   DefaultsThenCustomize  S43 先缺省后定制（框架备好对象，回调在公开前按层改它）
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
//        挂着的检查者全都说「没意见」时按什么算；有人拒绝之后，后面的检查者还跑不跑。
//   S41：这个构形是「同一次调用、同一个线程里」层层转发，没有落盘、没有进程重启、
//        没有多个参与者同时来，所以这三项「落地要定的事」在这里不适用，模块里会说明。
//   S43：同一层两方改同一项怎么办；回调出错时改了一半的对象怎么办；
//        回调存下引用、启用之后再改怎么办。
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
  // （正确的检查者不该有副作用，这里故意留一个开关，用来证明"不许有副作用"这条有意义）、
  // 会不会答「没意见」（这一次不归它管）。
  type CheckerDecl = {
    name: str,
    mayReject: bool,
    mayThrow: bool,
    hasSideEffect: bool,
    mayAbstain: bool,
  }

  const CHECKERS: List[CheckerDecl]

  // ───────────── 落地时要定的事（规格卡没写，业务系统里必须定） ─────────────

  // 有人拒绝之后，后面的检查者还调不调：真跑假跑，最终的放行/拒绝结论必须一致。
  const SHORT_CIRCUIT: bool

  // 检查者抛异常，算放行还是算拒绝。正确的落地必须是 "reject"（缺省必须拒绝）。
  const ON_EXCEPTION: str   // "reject" | "pass"

  // 一个检查者都没登记时，钩子点自己定的缺省结果。
  const EMPTY_DEFAULT: str  // "pass" | "reject"

  // 清单行里声明的「全员没意见时的结论」，和空栈缺省是两个字段（S22-R11）。
  // "undeclared" 是没写：引擎手上没有结论可用，这里建模成借用空栈缺省（两种情况同一个值）。
  const NO_OPINION: str  // "reject" | "pass" | "undeclared"

  // 清单行里显式写了「放行」的情形，可以含 "empty"（没人挂）、"abstain"（全员没意见）。
  // 放行值没出现在这里，说明它是顺带得来的，没有人明确写过（S22-R11、硬规则 10）。
  const ALLOW_WRITTEN: Set[str]

  // ───────────── 框架有没有做该做的事（用来看少做一步会怎样） ─────────────

  // 引擎有没有把"任一拒绝就拒绝"这条合并规则做对；为真表示做错了——
  // 变成了"取最后一个跑完的检查者的裁决"，这样顺序就会影响结论。
  const BAD_MERGE: bool

  // 引擎有没有尊重钩子点自己定的空栈缺省；为假表示做错了（硬编码成放行）。
  const ENGINE_RESPECTS_EMPTY_DEFAULT: bool

  // 引擎怎么处理一个「没意见」。正确的做法是 "skip"：不参与合并。
  // "as-pass"：当成一张「通过」票（有拒绝时仍然拒绝）；"overwrite"：当成「通过」并盖掉已有结论。
  const ABSTAIN_MERGE: str  // "skip" | "as-pass" | "overwrite"

  // 引擎在全员没意见时有没有去读那个单独的字段；为假表示做错了（和空栈缺省共用一个值）。
  const ENGINE_READS_NO_OPINION: bool

  // ───────────── 对扩展点的假设 ─────────────
  // 检查者只返回放行、拒绝或没意见，不越权直接操作业务对象；检查者之间互相看不到对方的裁决。

  // ───────────── 状态 ─────────────

  type Entry = { step: int, verdict: str }   // verdict: "pass" | "reject" | "throw" | "abstain"

  type State = {
    mode: str,          // "running" | "done"
    idx: int,
    log: List[Entry],
    ran: Set[int],
    finalVerdict: str,  // "" | "pass" | "reject"
  }

  var s: State

  pure val N = CHECKERS.length()

  pure val someMayAbstain = CHECKERS.indices().exists(i => CHECKERS[i].mayAbstain)

  // 启动时就能查：检查者名字不能重复（硬规则 5「同钩子点内不得重复」）；
  // 有检查者会答「没意见」，清单行就必须声明全员没意见时的结论（硬规则 10、S22-R11）。
  pure val wellFormed = and {
    CHECKERS.indices().forall(i => CHECKERS.indices().forall(j =>
      i != j implies CHECKERS[i].name != CHECKERS[j].name)),
    someMayAbstain implies NO_OPINION != "undeclared",
  }

  // 引擎在全员没意见时实际拿来用的值。空栈缺省当参数传入，好问「换掉它，这里变不变」。
  pure def noOpinionResult(emptyDefault: str): str =
    if (ENGINE_READS_NO_OPINION and NO_OPINION != "undeclared") NO_OPINION else emptyDefault

  action init = s' = { mode: "running", idx: 0, log: [], ran: Set(), finalVerdict: "" }

  pure def behaviours(c: CheckerDecl): Set[str] =
    Set("pass")
      .union(if (c.mayReject) Set("reject") else Set())
      .union(if (c.mayThrow) Set("throw") else Set())
      .union(if (c.mayAbstain) Set("abstain") else Set())

  // nondet 的求值不受动作守卫保护，所以这里要自己挡住越界（包括 N == 0 的情形）。
  pure def behavioursAt(st: State): Set[str] =
    if (N == 0 or st.idx >= N) Set("pass") else behaviours(CHECKERS[st.idx])

  pure def effectiveVerdict(raw: str): str = if (raw == "throw") ON_EXCEPTION else raw

  pure def afterCheck(st: State, raw: str): State = {
    pure val eff = effectiveVerdict(raw)
    pure val newLog = st.log.append({ step: st.idx, verdict: raw })
    pure val newRan = st.ran.union(Set(st.idx))
    pure val merged =
      if (eff == "abstain") {
        if (ABSTAIN_MERGE == "overwrite") "pass"
        else if (ABSTAIN_MERGE == "as-pass" and st.finalVerdict != "reject") "pass"
        else st.finalVerdict
      } else if (BAD_MERGE) eff
      else if (st.finalVerdict == "reject") "reject"
      else eff
    pure val stop = not(BAD_MERGE) and SHORT_CIRCUIT and eff == "reject"
    pure val done = stop or st.idx + 1 == N
    // 遍历完还没有任何结论，就是全员没意见。
    pure val newFinal = if (done and merged == "") noOpinionResult(EMPTY_DEFAULT) else merged
    { mode: if (done) "done" else "running",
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

  pure def allAbstained(log: List[Entry]): bool =
    N > 0 and log.length() == N and log.indices().forall(k => log[k].verdict == "abstain")

  /// 规则一：只要有人表了态，最终裁决是拒绝当且仅当确实有检查者给出了（算上异常换算之后的）拒绝。
  /// 这条管住了"短路还是全跑，结论必须一致"：不管 SHORT_CIRCUIT 是真是假，
  /// 只要合并规则本身写对了，这条就一直成立；合并规则写错了（BAD_MERGE）才会被推翻。
  /// 全员没意见时结论来自声明，归规则五管。
  val consistentMerge = (s.mode == "done" and N > 0 and not(allAbstained(s.log))) implies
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

  /// 规则五（S22-R11「全员没意见的结论要事先定好、写在声明里」）：
  /// 挂着检查者、全都没意见时，结果等于声明的那个结论。没声明的归 wellFormed 和规则六管。
  val abstainConclusionRespected =
    (s.mode == "done" and allAbstained(s.log) and NO_OPINION != "undeclared") implies
      s.finalVerdict == NO_OPINION

  /// 规则六（S22-R11「这个结论和空栈缺省分开写」）：把空栈缺省换成另一个值，
  /// 全员没意见时的结果不跟着变。只看清单行和引擎读哪个字段，启动时就能查。
  /// 反过来的方向（没人挂时用的是空栈缺省本身）由规则三管。
  pure val separateDeclarations =
    someMayAbstain implies noOpinionResult("pass") == noOpinionResult("reject")

  /// 规则七（S22-R11「两者都写拒绝，要放宽得在清单行里显式写」、硬规则 10）：
  /// 决定放不放行的钩子点，没人挂或全员没意见时放行了，清单行里必须显式写过这一种放行。
  val noSilentAllow = (s.mode == "done" and s.finalVerdict == "pass") implies and {
    N == 0 implies ALLOW_WRITTEN.contains("empty"),
    allAbstained(s.log) implies ALLOW_WRITTEN.contains("abstain"),
  }

  /// 规则八（S22-R11：「没意见」不是一张票；合并仍按硬规则 1 声明的规则）：
  /// 有人明确拒绝时，别人没意见冲不掉它。
  val abstainNeverWashes =
    (s.mode == "done" and existsEffectiveReject(s.log)
      and s.log.indices().exists(k => s.log[k].verdict == "abstain")) implies
      s.finalVerdict == "reject"

  /// 探针：「走不到全员没意见」。好的实例里应该被推翻，说明上面几条不是因为走不到才成立。
  val probeNeverAllAbstain = not(s.mode == "done" and allAbstained(s.log))

  val allRules = and { consistentMerge, exceptionIsReject, emptyDefaultRespected, sideEffectSafety,
    abstainConclusionRespected, separateDeclarations, noSilentAllow, abstainNeverWashes }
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

// ═════════════════════════════════════════════════════════════════════════════
// 变体 S43：先缺省后定制
//
// 框架先把对象建好、填上缺省值，在交给使用者之前按层的次序挨个调回调，各回调只改
// 自己关心的几项；全部跑完由框架收口（算推出来的值、校验），通过了才启用。
// 和 S22 的区别：这里的回调不表决，改的是框架备好的同一个对象。
// 和 S41 的区别：只在启用之前跑一遍，不包裹之后的调用。
// 例子：出站 HTTP 客户端的配置，三个可改项——超时、连接数、TLS 版本（通常锁定）。
// ═════════════════════════════════════════════════════════════════════════════

module DefaultsThenCustomize {

  // ───────────── 业务填的：缺省值、层、锁定项、回调表（扩展点） ─────────────

  type Write = { item: str, value: int }
  // 每个回调：名字、在哪一层、要改哪几项（按顺序改）、会不会抛异常（抛的时候只改了
  // 前面几项，最后一项还没改）、会不会把草稿的引用存下来、启用之后再改一次。
  type CallbackDecl = {
    name: str,
    layer: str,
    writes: List[Write],
    mayThrow: bool,
    holdsRef: bool,
  }

  const DEFAULTS: str -> int          // 缺省值函数：项 → 缺省值
  const LAYERS: List[str]             // 层的次序，从通用到具体，只在这里写一次
  const LOCKED: Set[str]              // 回调不许改的项
  const CALLBACKS: List[CallbackDecl]

  // ───────────── 落地时要定的事 ─────────────

  // 同一层的两个回调改了同一项："error" 收口时报错；"last-wins" 静默地后跑的盖住先跑的。
  const ON_CONFLICT: str
  // 回调抛异常："discard" 整个对象不启用；"swallow" 吞掉异常，接着往下走。
  const ON_ERROR: str
  // 启用时是不是复制出一份不可变的结果。为假：启用的就是草稿本身。
  const FREEZE_ON_ENABLE: bool

  // ───────────── 框架有没有做该做的事（用来看少做一步会怎样） ─────────────

  // 缺省值是不是在回调之前设。为假：回调先跑，缺省值后设，盖在上面。
  const DEFAULTS_FIRST: bool
  // 回调的次序："layer" 按层（同层内按登记先后）；"registration" 只按登记先后。
  const RUN_ORDER: str
  // 是不是在回调跑完之前就把对象公开给使用者。
  const PUBLISH_EARLY: bool
  // 收口时做不做取值校验。
  const VALIDATE: bool
  // 收口时核不核对锁定项。
  const CHECK_LOCKED: bool
  // 推出来的值是不是在回调之前就算。
  const DERIVE_EARLY: bool
  // 来源记录："last" 记最后改它的；"first" 记第一个改它的回调；"none" 不记。
  const ORIGIN_MODE: str

  // ───────────── 对扩展点的假设 ─────────────
  // 回调只改传进来的草稿，不另建对象（R4），这是结构性要求，这里不建模。
  // 唯一故意放开的"不守规矩"是存下引用（holdsRef），用来检验框架挡不挡得住。

  // ───────────── 状态 ─────────────

  type Phase = Registering | Running | Enabled | Rejected

  // 来源的取值：回调在表里的下标；-1 表示缺省值；-2 表示没记。
  type State = {
    phase: Phase,
    registered: List[int],          // 按登记先后
    queue: List[int],               // 还没跑的回调
    draft: str -> int,
    derived: int,
    lastWriter: str -> int,         // 事实：这一项现在的值是谁给的
    origin: str -> int,             // 框架记下来的来源
    applied: Set[(int, str)],       // 事实：哪个回调真的改过哪一项
    threw: bool,
    published: bool,
    sawUnfinished: bool,            // 使用者看到过没做完的对象
    atEnable: str -> int,           // 启用那一刻对象的内容
    lateDone: bool,
  }

  var s: State

  pure val ITEMS = Set("超时", "连接数", "TLS版本")
  pure val N = CALLBACKS.length()

  pure def defaultOf(x: str): int = if (DEFAULTS.keys().contains(x)) DEFAULTS.get(x) else 0

  pure def valid(v: str -> int): bool = and {
    v.get("超时") >= 1, v.get("超时") <= 8,
    v.get("连接数") >= 1, v.get("连接数") <= 8,
    v.get("TLS版本") >= 1, v.get("TLS版本") <= 3,
  }

  // 由可改项推出来的值。
  pure def derive(v: str -> int): int = v.get("超时") * 10 + v.get("连接数")

  // 层的名次；不在清单里的是 -1。
  pure def rank(layer: str): int =
    LAYERS.indices().fold(-1, (acc, k) => if (LAYERS[k] == layer) k else acc)

  // 启动时就能查：缺省值齐全且自己能通过校验；层不重名；回调不重名、声明的层在
  // 清单里、只改认识的项；锁定项是认识的项。
  pure val wellFormed = and {
    ITEMS.forall(x => DEFAULTS.keys().contains(x)),
    valid(ITEMS.mapBy(x => defaultOf(x))),
    LAYERS.indices().forall(i => LAYERS.indices().forall(j => i != j implies LAYERS[i] != LAYERS[j])),
    LOCKED.subseteq(ITEMS),
    CALLBACKS.indices().forall(i => and {
      rank(CALLBACKS[i].layer) >= 0,
      CALLBACKS[i].writes.indices().forall(k => ITEMS.contains(CALLBACKS[i].writes[k].item)),
      CALLBACKS.indices().forall(j => i != j implies CALLBACKS[i].name != CALLBACKS[j].name),
    }),
  }

  action init = {
    pure val empty = ITEMS.mapBy(x => 0)
    s' = {
      phase: Registering, registered: [], queue: [], draft: empty, derived: 0,
      lastWriter: ITEMS.mapBy(x => -1), origin: ITEMS.mapBy(x => -2), applied: Set(),
      threw: false, published: false, sawUnfinished: false, atEnable: empty, lateDone: false,
    }
  }

  // ───────────── 框架：固定的流程 ─────────────

  // 登记：先后顺序任意（模拟扫描顺序、类路径顺序这类靠不住的东西）。
  action register = {
    nondet i = (if (N == 0) Set(0) else 0.to(N - 1)).oneOf()
    all {
      s.phase == Registering, i < N,
      not(s.registered.indices().exists(k => s.registered[k] == i)),
      s' = { ...s, registered: s.registered.append(i) },
    }
  }

  pure def runOrder(registered: List[int]): List[int] =
    if (RUN_ORDER == "registration") registered
    else range(0, LAYERS.length()).foldl([], (acc, l) =>
      acc.concat(registered.select(i => rank(CALLBACKS[i].layer) == l)))

  pure def defaultOrigin(old: int): int = if (ORIGIN_MODE == "none") old else -1

  pure def writeOrigin(old: int, i: int): int =
    if (ORIGIN_MODE == "none") old
    else if (ORIGIN_MODE == "first" and old >= 0) old
    else i

  // 第 1 步：建对象、填缺省值。
  action create = {
    val filled = if (DEFAULTS_FIRST) ITEMS.mapBy(x => defaultOf(x)) else s.draft
    all {
      s.phase == Registering, s.registered.length() == N,
      s' = { ...s,
        phase: Running,
        queue: runOrder(s.registered),
        draft: filled,
        origin: if (DEFAULTS_FIRST) ITEMS.mapBy(x => defaultOrigin(s.origin.get(x))) else s.origin,
        derived: if (DERIVE_EARLY) derive(filled) else 0,
        published: PUBLISH_EARLY,
      },
    }
  }

  pure def applyWrite(st: State, i: int, w: Write): State = { ...st,
    draft: st.draft.set(w.item, w.value),
    lastWriter: st.lastWriter.set(w.item, i),
    origin: st.origin.set(w.item, writeOrigin(st.origin.get(w.item), i)),
    applied: st.applied.union(Set((i, w.item))),
  }

  // 第 2、3 步：按次序跑一个回调。抛异常时最后一项还没来得及改。
  pure def afterCallback(st: State, throws: bool): State = {
    pure val i = st.queue.head()
    pure val ws = CALLBACKS[i].writes
    pure val done = if (throws) ws.length() - 1 else ws.length()
    pure val changed = range(0, done).foldl(st, (acc, k) => applyWrite(acc, i, ws[k]))
    if (not(throws)) { ...changed, queue: st.queue.tail() }
    else if (ON_ERROR == "discard") { ...changed, threw: true, queue: [], phase: Rejected }
    else { ...changed, threw: true, queue: st.queue.tail() }
  }

  action runCallback = {
    nondet throws = Set(false, true).oneOf()
    all {
      s.phase == Running, s.queue.length() > 0,
      throws implies CALLBACKS[s.queue.head()].mayThrow,
      s' = afterCallback(s, throws),
    }
  }

  // 同一层的两个回调改过同一项。
  pure def sameLayerClash(applied: Set[(int, str)]): bool =
    applied.exists(a => applied.exists(b => and {
      a._1 != b._1, a._2 == b._2, CALLBACKS[a._1].layer == CALLBACKS[b._1].layer,
    }))

  // 第 4、5 步：收口，通过了才启用。
  action finish = {
    val v = if (DEFAULTS_FIRST) s.draft else ITEMS.mapBy(x => defaultOf(x))
    val pass = and {
      ON_CONFLICT == "error" implies not(sameLayerClash(s.applied)),
      CHECK_LOCKED implies LOCKED.forall(x => v.get(x) == defaultOf(x)),
      VALIDATE implies valid(v),
    }
    all {
      s.phase == Running, s.queue.length() == 0,
      s' = { ...s,
        phase: if (pass) Enabled else Rejected,
        draft: v,
        lastWriter: if (DEFAULTS_FIRST) s.lastWriter else ITEMS.mapBy(x => -1),
        origin: if (DEFAULTS_FIRST) s.origin else ITEMS.mapBy(x => defaultOrigin(s.origin.get(x))),
        derived: if (DERIVE_EARLY) s.derived else derive(v),
        published: s.published or pass,
        atEnable: if (pass) v else s.atEnable,
      },
    }
  }

  // 使用者只要够得着对象，随时可能去读。
  action userRead = all {
    s.published, s.phase != Enabled, not(s.sawUnfinished),
    s' = { ...s, sawUnfinished: true },
  }

  // 存下了引用的回调，在启用之后又改草稿（改它写过的第一项）。
  action lateWrite = {
    nondet i = (if (N == 0) Set(0) else 0.to(N - 1)).oneOf()
    all {
      s.phase == Enabled, not(s.lateDone), i < N,
      CALLBACKS[i].holdsRef,
      s' = { ...s, draft: s.draft.set(CALLBACKS[i].writes[0].item, 1), lateDone: true },
    }
  }

  action step = any {
    register, create, runCallback, finish, userRead, lateWrite,
    all { s.phase == Enabled or s.phase == Rejected, s' = s },
  }

  // 使用者手里的对象现在是什么内容。
  val view = if (FREEZE_ON_ENABLE) s.atEnable else s.draft

  // ───────────── 规则：必须一直成立的话 ─────────────

  val isEnabled = s.phase == Enabled

  // 某一项被哪些回调改过。
  def writersOf(x: str): Set[int] = s.applied.filter(a => a._2 == x).map(a => a._1)

  /// R1 回调改过的项，启用时的值来自回调，不能被缺省值盖回去；没人改的项是缺省值。
  val defaultsNeverClobber = isEnabled implies ITEMS.forall(x =>
    if (writersOf(x) == Set()) s.atEnable.get(x) == defaultOf(x) else s.lastWriter.get(x) >= 0)

  /// R2 使用者看不到没做完的对象。
  val neverSeenUnfinished = not(s.sawUnfinished)

  /// R3 一项的值如果来自回调，那个回调所在的层不比任何改过这一项的层靠前。
  val moreSpecificLayerWins = isEnabled implies ITEMS.forall(x =>
    s.lastWriter.get(x) >= 0 implies writersOf(x).forall(i =>
      rank(CALLBACKS[i].layer) <= rank(CALLBACKS[s.lastWriter.get(x)].layer)))

  /// R5 有回调出过错，对象就不启用。
  val failedMeansNotEnabled = s.threw implies not(isEnabled)

  /// R6 启用的对象是合法的。
  val enabledIsValid = isEnabled implies valid(s.atEnable)

  /// R7 推出来的值和启用时的可改项对得上。
  val derivedMatches = isEnabled implies s.derived == derive(s.atEnable)

  /// R8 启用的对象里，没有哪一项是同一层两个回调抢着改过的。
  val noSameLayerOverwrite = isEnabled implies not(sameLayerClash(s.applied))

  // 标准答案：按层、同层按回调表里的先后，挨个改在缺省值上。它和登记先后无关。
  pure val canonical = range(0, LAYERS.length()).foldl(ITEMS.mapBy(x => defaultOf(x)), (acc, l) =>
    range(0, N).select(i => rank(CALLBACKS[i].layer) == l).foldl(acc, (m, i) =>
      CALLBACKS[i].writes.foldl(m, (m2, w) => m2.set(w.item, w.value))))

  /// R3、R8 同一批回调，不管登记先后，启用出来的对象都一样。
  val sameResultWhateverRegistration = isEnabled implies s.atEnable == canonical

  /// R9 启用的对象里，锁定项还是缺省值。
  val lockedUnchanged = isEnabled implies LOCKED.forall(x => s.atEnable.get(x) == defaultOf(x))

  /// R10 每一项记的来源，就是最后给它值的那一方。
  val originTellsLastWriter = isEnabled implies ITEMS.forall(x => s.origin.get(x) == s.lastWriter.get(x))

  /// R11 启用之后，使用者手里的对象不再变。
  val enabledNeverChanges = isEnabled implies view == s.atEnable

  val allRules = and {
    defaultsNeverClobber, neverSeenUnfinished, moreSpecificLayerWins, failedMeansNotEnabled,
    enabledIsValid, derivedMatches, noSameLayerOverwrite, sameResultWhateverRegistration,
    lockedUnchanged, originTellsLastWriter, enabledNeverChanges,
  }

  // ───────────── 探针：想这样假设，让检查器说行不行 ─────────────

  /// 用来确认好实例真的走得到"启用"，不是因为什么都启用不了才没违规。应该被推翻。
  val probeNeverEnabled = not(isEnabled)

  /// "过了锁定项核对，就说明没有回调改过锁定项"。
  val probeLockedNeverWritten = isEnabled implies LOCKED.forall(x => writersOf(x) == Set())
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
    { name: "黑名单", mayReject: true, mayThrow: false, hasSideEffect: false, mayAbstain: false },
    { name: "风控",   mayReject: true, mayThrow: false, hasSideEffect: false, mayAbstain: false },
  ]
  // 黑名单检查者会抛异常，用来看"异常算不算拒绝"这个落地决定选错了会怎样
  pure val withThrowingChecker = [
    { name: "黑名单", mayReject: false, mayThrow: true, hasSideEffect: false, mayAbstain: false },
    { name: "风控",   mayReject: false, mayThrow: false, hasSideEffect: false, mayAbstain: false },
  ]
  // 第一个检查者有副作用（写流水），第二个可能拒绝
  pure val withSideEffect = [
    { name: "写流水", mayReject: false, mayThrow: false, hasSideEffect: true, mayAbstain: false },
    { name: "风控",   mayReject: true,  mayThrow: false, hasSideEffect: false, mayAbstain: false },
  ]
  // 两个检查者都可能答「没意见」（这一单不归它管），也都可能明确拒绝
  pure val withAbstaining = [
    { name: "黑名单", mayReject: true, mayThrow: false, hasSideEffect: false, mayAbstain: true },
    { name: "风控",   mayReject: true, mayThrow: false, hasSideEffect: false, mayAbstain: true },
  ]
  pure val duplicateNames = [
    { name: "黑名单", mayReject: true, mayThrow: false, hasSideEffect: false, mayAbstain: false },
    { name: "黑名单", mayReject: true, mayThrow: false, hasSideEffect: false, mayAbstain: false },
  ]
}

// ───────────── 几种落地方式，各查一遍（S22） ─────────────

// 好的：短路执行，异常算拒绝，没人登记时拒绝，合并规则写对了。
module S22_ok {
  import WithdrawalCheckers.*
  import HookVerdictStack(CHECKERS = normal, SHORT_CIRCUIT = true, ON_EXCEPTION = "reject",
    EMPTY_DEFAULT = "reject", BAD_MERGE = false, ENGINE_RESPECTS_EMPTY_DEFAULT = true,
    NO_OPINION = "undeclared", ALLOW_WRITTEN = Set(), ABSTAIN_MERGE = "skip", ENGINE_READS_NO_OPINION = true).*
}
// 好的：同一张表，但全部跑完不短路——结论必须和短路时一致。
module S22_ok_run_all {
  import WithdrawalCheckers.*
  import HookVerdictStack(CHECKERS = normal, SHORT_CIRCUIT = false, ON_EXCEPTION = "reject",
    EMPTY_DEFAULT = "reject", BAD_MERGE = false, ENGINE_RESPECTS_EMPTY_DEFAULT = true,
    NO_OPINION = "undeclared", ALLOW_WRITTEN = Set(), ABSTAIN_MERGE = "skip", ENGINE_READS_NO_OPINION = true).*
}
// 坏的：引擎的合并规则写错了，变成"取最后一个检查者的裁决"。
module S22_bad_merge {
  import WithdrawalCheckers.*
  import HookVerdictStack(CHECKERS = normal, SHORT_CIRCUIT = true, ON_EXCEPTION = "reject",
    EMPTY_DEFAULT = "reject", BAD_MERGE = true, ENGINE_RESPECTS_EMPTY_DEFAULT = true,
    NO_OPINION = "undeclared", ALLOW_WRITTEN = Set(), ABSTAIN_MERGE = "skip", ENGINE_READS_NO_OPINION = true).*
}
// 坏的：检查者抛异常被当成放行处理了（应该是拒绝）。
module S22_exception_as_pass {
  import WithdrawalCheckers.*
  import HookVerdictStack(CHECKERS = withThrowingChecker, SHORT_CIRCUIT = true, ON_EXCEPTION = "pass",
    EMPTY_DEFAULT = "reject", BAD_MERGE = false, ENGINE_RESPECTS_EMPTY_DEFAULT = true,
    NO_OPINION = "undeclared", ALLOW_WRITTEN = Set(), ABSTAIN_MERGE = "skip", ENGINE_READS_NO_OPINION = true).*
}
// 坏的：一个检查者都没登记，钩子点定义里写的是"拒绝"，引擎却硬编码成放行。
module S22_empty_default_broken {
  import HookVerdictStack(CHECKERS = [], SHORT_CIRCUIT = true, ON_EXCEPTION = "reject",
    EMPTY_DEFAULT = "reject", BAD_MERGE = false, ENGINE_RESPECTS_EMPTY_DEFAULT = false,
    NO_OPINION = "undeclared", ALLOW_WRITTEN = Set(), ABSTAIN_MERGE = "skip", ENGINE_READS_NO_OPINION = true).*
}
// 坏的：第一个检查者写流水（副作用），第二个检查者后来拒绝了，流水收不回来。
module S22_side_effect {
  import WithdrawalCheckers.*
  import HookVerdictStack(CHECKERS = withSideEffect, SHORT_CIRCUIT = false, ON_EXCEPTION = "reject",
    EMPTY_DEFAULT = "reject", BAD_MERGE = false, ENGINE_RESPECTS_EMPTY_DEFAULT = true,
    NO_OPINION = "undeclared", ALLOW_WRITTEN = Set(), ABSTAIN_MERGE = "skip", ENGINE_READS_NO_OPINION = true).*
}
// 坏的：检查者表里两个名字重复。
module S22_bad_table {
  import WithdrawalCheckers.*
  import HookVerdictStack(CHECKERS = duplicateNames, SHORT_CIRCUIT = true, ON_EXCEPTION = "reject",
    EMPTY_DEFAULT = "reject", BAD_MERGE = false, ENGINE_RESPECTS_EMPTY_DEFAULT = true,
    NO_OPINION = "undeclared", ALLOW_WRITTEN = Set(), ABSTAIN_MERGE = "skip", ENGINE_READS_NO_OPINION = true).*
}
// 好的：检查者会答「没意见」，没人挂和全员没意见两项都写拒绝，没意见不参与合并。
module S22_abstain_ok {
  import WithdrawalCheckers.*
  import HookVerdictStack(CHECKERS = withAbstaining, SHORT_CIRCUIT = true, ON_EXCEPTION = "reject",
    EMPTY_DEFAULT = "reject", BAD_MERGE = false, ENGINE_RESPECTS_EMPTY_DEFAULT = true,
    NO_OPINION = "reject", ALLOW_WRITTEN = Set(), ABSTAIN_MERGE = "skip", ENGINE_READS_NO_OPINION = true).*
}
// 好的：全员没意见这一项放宽成放行，并且在清单行里显式写了。
module S22_abstain_allow_written {
  import WithdrawalCheckers.*
  import HookVerdictStack(CHECKERS = withAbstaining, SHORT_CIRCUIT = false, ON_EXCEPTION = "reject",
    EMPTY_DEFAULT = "reject", BAD_MERGE = false, ENGINE_RESPECTS_EMPTY_DEFAULT = true,
    NO_OPINION = "pass", ALLOW_WRITTEN = Set("abstain"), ABSTAIN_MERGE = "skip", ENGINE_READS_NO_OPINION = true).*
}
// 好的：只改空栈缺省（显式写成放行），全员没意见仍然拒绝。
module S22_abstain_empty_allow_written {
  import WithdrawalCheckers.*
  import HookVerdictStack(CHECKERS = withAbstaining, SHORT_CIRCUIT = true, ON_EXCEPTION = "reject",
    EMPTY_DEFAULT = "pass", BAD_MERGE = false, ENGINE_RESPECTS_EMPTY_DEFAULT = true,
    NO_OPINION = "reject", ALLOW_WRITTEN = Set("empty"), ABSTAIN_MERGE = "skip", ENGINE_READS_NO_OPINION = true).*
}
// 好的：全员没意见写了放行，但一个检查者都没挂时仍按空栈缺省拒绝。
module S22_abstain_no_checkers {
  import HookVerdictStack(CHECKERS = [], SHORT_CIRCUIT = true, ON_EXCEPTION = "reject",
    EMPTY_DEFAULT = "reject", BAD_MERGE = false, ENGINE_RESPECTS_EMPTY_DEFAULT = true,
    NO_OPINION = "pass", ALLOW_WRITTEN = Set("abstain"), ABSTAIN_MERGE = "skip", ENGINE_READS_NO_OPINION = true).*
}
// 坏的：引擎把「没意见」当成一张通过票，全员没意见就放行了。
module S22_abstain_as_pass {
  import WithdrawalCheckers.*
  import HookVerdictStack(CHECKERS = withAbstaining, SHORT_CIRCUIT = true, ON_EXCEPTION = "reject",
    EMPTY_DEFAULT = "reject", BAD_MERGE = false, ENGINE_RESPECTS_EMPTY_DEFAULT = true,
    NO_OPINION = "reject", ALLOW_WRITTEN = Set(), ABSTAIN_MERGE = "as-pass", ENGINE_READS_NO_OPINION = true).*
}
// 坏的：后面一个「没意见」把前面的拒绝盖掉了。
module S22_abstain_overwrite {
  import WithdrawalCheckers.*
  import HookVerdictStack(CHECKERS = withAbstaining, SHORT_CIRCUIT = false, ON_EXCEPTION = "reject",
    EMPTY_DEFAULT = "reject", BAD_MERGE = false, ENGINE_RESPECTS_EMPTY_DEFAULT = true,
    NO_OPINION = "reject", ALLOW_WRITTEN = Set(), ABSTAIN_MERGE = "overwrite", ENGINE_READS_NO_OPINION = true).*
}
// 坏的：清单行没写全员没意见的结论，引擎借用空栈缺省，而空栈缺省是放行。
module S22_abstain_undeclared {
  import WithdrawalCheckers.*
  import HookVerdictStack(CHECKERS = withAbstaining, SHORT_CIRCUIT = true, ON_EXCEPTION = "reject",
    EMPTY_DEFAULT = "pass", BAD_MERGE = false, ENGINE_RESPECTS_EMPTY_DEFAULT = true,
    NO_OPINION = "undeclared", ALLOW_WRITTEN = Set("empty"), ABSTAIN_MERGE = "skip", ENGINE_READS_NO_OPINION = true).*
}
// 坏的：清单行写对了，引擎却没读那个字段，两种情况共用空栈缺省。
module S22_abstain_shared_field {
  import WithdrawalCheckers.*
  import HookVerdictStack(CHECKERS = withAbstaining, SHORT_CIRCUIT = true, ON_EXCEPTION = "reject",
    EMPTY_DEFAULT = "pass", BAD_MERGE = false, ENGINE_RESPECTS_EMPTY_DEFAULT = true,
    NO_OPINION = "reject", ALLOW_WRITTEN = Set("empty"), ABSTAIN_MERGE = "skip", ENGINE_READS_NO_OPINION = false).*
}
// 坏的：空栈缺省是放行，但清单行里没人显式写过这个放宽。
module S22_empty_allow_unwritten {
  import HookVerdictStack(CHECKERS = [], SHORT_CIRCUIT = true, ON_EXCEPTION = "reject",
    EMPTY_DEFAULT = "pass", BAD_MERGE = false, ENGINE_RESPECTS_EMPTY_DEFAULT = true,
    NO_OPINION = "reject", ALLOW_WRITTEN = Set(), ABSTAIN_MERGE = "skip", ENGINE_READS_NO_OPINION = true).*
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

// ───────────── 几张具体的表：出站 HTTP 客户端的定制回调 ─────────────

module HttpCustomizers {
  pure val defaults = Map("超时" -> 2, "连接数" -> 3, "TLS版本" -> 3)
  pure val layers = ["平台", "模块", "应用"]
  pure val locked = Set("TLS版本")
  // 三层都有，模块层有两个回调但改的项不同
  pure val normal = [
    { name: "公共超时", layer: "平台", writes: [{ item: "超时", value: 4 }], mayThrow: false, holdsRef: false },
    { name: "支付", layer: "模块", writes: [{ item: "连接数", value: 4 }], mayThrow: false, holdsRef: false },
    { name: "风控", layer: "模块", writes: [{ item: "超时", value: 5 }], mayThrow: false, holdsRef: false },
    { name: "对账", layer: "应用", writes: [{ item: "超时", value: 6 }], mayThrow: false, holdsRef: false },
  ]
  // 支付和风控同在模块层，都改连接数
  pure val clash = [
    { name: "公共超时", layer: "平台", writes: [{ item: "超时", value: 4 }], mayThrow: false, holdsRef: false },
    { name: "支付", layer: "模块", writes: [{ item: "连接数", value: 4 }], mayThrow: false, holdsRef: false },
    { name: "风控", layer: "模块", writes: [{ item: "连接数", value: 5 }], mayThrow: false, holdsRef: false },
  ]
  // 支付改两项，改完第一项可能抛异常
  pure val throwing = [
    { name: "公共超时", layer: "平台", writes: [{ item: "超时", value: 4 }], mayThrow: false, holdsRef: false },
    { name: "支付", layer: "模块", writes: [{ item: "超时", value: 5 }, { item: "连接数", value: 4 }], mayThrow: true, holdsRef: false },
    { name: "对账", layer: "应用", writes: [{ item: "超时", value: 6 }], mayThrow: false, holdsRef: false },
  ]
  // 应用把连接数设成不合法的值
  pure val invalid = [
    { name: "公共超时", layer: "平台", writes: [{ item: "超时", value: 4 }], mayThrow: false, holdsRef: false },
    { name: "对账", layer: "应用", writes: [{ item: "连接数", value: 9 }], mayThrow: false, holdsRef: false },
  ]
  // 支付去改锁定的 TLS 版本
  pure val touchLocked = [
    { name: "公共超时", layer: "平台", writes: [{ item: "超时", value: 4 }], mayThrow: false, holdsRef: false },
    { name: "支付", layer: "模块", writes: [{ item: "TLS版本", value: 1 }], mayThrow: false, holdsRef: false },
  ]
  // 支付把锁定项又写了一遍，值和缺省值一样
  pure val sameLocked = [
    { name: "支付", layer: "模块", writes: [{ item: "TLS版本", value: 3 }], mayThrow: false, holdsRef: false },
  ]
  // 支付把草稿的引用存了下来
  pure val keepsRef = [
    { name: "公共超时", layer: "平台", writes: [{ item: "超时", value: 4 }], mayThrow: false, holdsRef: false },
    { name: "支付", layer: "模块", writes: [{ item: "连接数", value: 4 }], mayThrow: false, holdsRef: true },
  ]
  // 声明的层不在清单里
  pure val unknownLayer = [
    { name: "支付", layer: "租户", writes: [{ item: "连接数", value: 4 }], mayThrow: false, holdsRef: false },
  ]
}

// ───────────── 几种落地方式，各查一遍（S43） ─────────────
// 好的：缺省先设、按层跑、公开在最后、出错丢弃、收口校验、启用时复制。
module S43_ok {
  import HttpCustomizers.*
  import DefaultsThenCustomize(
    DEFAULTS = defaults, LAYERS = layers, LOCKED = locked, CALLBACKS = normal,
    ON_CONFLICT = "error", ON_ERROR = "discard", FREEZE_ON_ENABLE = true, DEFAULTS_FIRST = true,
    RUN_ORDER = "layer", PUBLISH_EARLY = false, VALIDATE = true, CHECK_LOCKED = true,
    DERIVE_EARLY = false, ORIGIN_MODE = "last").*
}

// 好的：一个回调都不登记，对象带着缺省值启用。
module S43_no_callbacks {
  import HttpCustomizers.*
  import DefaultsThenCustomize(
    DEFAULTS = defaults, LAYERS = layers, LOCKED = locked, CALLBACKS = [],
    ON_CONFLICT = "error", ON_ERROR = "discard", FREEZE_ON_ENABLE = true, DEFAULTS_FIRST = true,
    RUN_ORDER = "layer", PUBLISH_EARLY = false, VALIDATE = true, CHECK_LOCKED = true,
    DERIVE_EARLY = false, ORIGIN_MODE = "last").*
}

// 坏的：回调先跑，缺省值后设，把使用者改的盖掉了。
module S43_defaults_last {
  import HttpCustomizers.*
  import DefaultsThenCustomize(
    DEFAULTS = defaults, LAYERS = layers, LOCKED = locked, CALLBACKS = normal,
    ON_CONFLICT = "error", ON_ERROR = "discard", FREEZE_ON_ENABLE = true, DEFAULTS_FIRST = false,
    RUN_ORDER = "layer", PUBLISH_EARLY = false, VALIDATE = true, CHECK_LOCKED = true,
    DERIVE_EARLY = false, ORIGIN_MODE = "last").*
}

// 坏的：只按登记先后跑，平台层可能盖住应用层。
module S43_registration_order {
  import HttpCustomizers.*
  import DefaultsThenCustomize(
    DEFAULTS = defaults, LAYERS = layers, LOCKED = locked, CALLBACKS = normal,
    ON_CONFLICT = "error", ON_ERROR = "discard", FREEZE_ON_ENABLE = true, DEFAULTS_FIRST = true,
    RUN_ORDER = "registration", PUBLISH_EARLY = false, VALIDATE = true, CHECK_LOCKED = true,
    DERIVE_EARLY = false, ORIGIN_MODE = "last").*
}

// 坏的：先把对象公开，再跑回调。
module S43_publish_early {
  import HttpCustomizers.*
  import DefaultsThenCustomize(
    DEFAULTS = defaults, LAYERS = layers, LOCKED = locked, CALLBACKS = normal,
    ON_CONFLICT = "error", ON_ERROR = "discard", FREEZE_ON_ENABLE = true, DEFAULTS_FIRST = true,
    RUN_ORDER = "layer", PUBLISH_EARLY = true, VALIDATE = true, CHECK_LOCKED = true,
    DERIVE_EARLY = false, ORIGIN_MODE = "last").*
}

// 坏的：吞掉回调的异常，接着往下走。
module S43_swallow {
  import HttpCustomizers.*
  import DefaultsThenCustomize(
    DEFAULTS = defaults, LAYERS = layers, LOCKED = locked, CALLBACKS = throwing,
    ON_CONFLICT = "error", ON_ERROR = "swallow", FREEZE_ON_ENABLE = true, DEFAULTS_FIRST = true,
    RUN_ORDER = "layer", PUBLISH_EARLY = false, VALIDATE = true, CHECK_LOCKED = true,
    DERIVE_EARLY = false, ORIGIN_MODE = "last").*
}

// 好的：同样会抛异常，整个对象丢弃。
module S43_throw_ok {
  import HttpCustomizers.*
  import DefaultsThenCustomize(
    DEFAULTS = defaults, LAYERS = layers, LOCKED = locked, CALLBACKS = throwing,
    ON_CONFLICT = "error", ON_ERROR = "discard", FREEZE_ON_ENABLE = true, DEFAULTS_FIRST = true,
    RUN_ORDER = "layer", PUBLISH_EARLY = false, VALIDATE = true, CHECK_LOCKED = true,
    DERIVE_EARLY = false, ORIGIN_MODE = "last").*
}

// 坏的：收口不做取值校验。
module S43_no_validate {
  import HttpCustomizers.*
  import DefaultsThenCustomize(
    DEFAULTS = defaults, LAYERS = layers, LOCKED = locked, CALLBACKS = invalid,
    ON_CONFLICT = "error", ON_ERROR = "discard", FREEZE_ON_ENABLE = true, DEFAULTS_FIRST = true,
    RUN_ORDER = "layer", PUBLISH_EARLY = false, VALIDATE = false, CHECK_LOCKED = true,
    DERIVE_EARLY = false, ORIGIN_MODE = "last").*
}

// 好的：同样的不合法值，校验时拒绝。
module S43_validate_ok {
  import HttpCustomizers.*
  import DefaultsThenCustomize(
    DEFAULTS = defaults, LAYERS = layers, LOCKED = locked, CALLBACKS = invalid,
    ON_CONFLICT = "error", ON_ERROR = "discard", FREEZE_ON_ENABLE = true, DEFAULTS_FIRST = true,
    RUN_ORDER = "layer", PUBLISH_EARLY = false, VALIDATE = true, CHECK_LOCKED = true,
    DERIVE_EARLY = false, ORIGIN_MODE = "last").*
}

// 坏的：推出来的值在回调之前就算好了。
module S43_derive_early {
  import HttpCustomizers.*
  import DefaultsThenCustomize(
    DEFAULTS = defaults, LAYERS = layers, LOCKED = locked, CALLBACKS = normal,
    ON_CONFLICT = "error", ON_ERROR = "discard", FREEZE_ON_ENABLE = true, DEFAULTS_FIRST = true,
    RUN_ORDER = "layer", PUBLISH_EARLY = false, VALIDATE = true, CHECK_LOCKED = true,
    DERIVE_EARLY = true, ORIGIN_MODE = "last").*
}

// 坏的：同层两方改同一项，静默地后跑的盖住先跑的。
module S43_last_wins {
  import HttpCustomizers.*
  import DefaultsThenCustomize(
    DEFAULTS = defaults, LAYERS = layers, LOCKED = locked, CALLBACKS = clash,
    ON_CONFLICT = "last-wins", ON_ERROR = "discard", FREEZE_ON_ENABLE = true, DEFAULTS_FIRST = true,
    RUN_ORDER = "layer", PUBLISH_EARLY = false, VALIDATE = true, CHECK_LOCKED = true,
    DERIVE_EARLY = false, ORIGIN_MODE = "last").*
}

// 好的：同层两方改同一项，收口时报错。
module S43_conflict_error {
  import HttpCustomizers.*
  import DefaultsThenCustomize(
    DEFAULTS = defaults, LAYERS = layers, LOCKED = locked, CALLBACKS = clash,
    ON_CONFLICT = "error", ON_ERROR = "discard", FREEZE_ON_ENABLE = true, DEFAULTS_FIRST = true,
    RUN_ORDER = "layer", PUBLISH_EARLY = false, VALIDATE = true, CHECK_LOCKED = true,
    DERIVE_EARLY = false, ORIGIN_MODE = "last").*
}

// 坏的：收口不核对锁定项。
module S43_no_lock_check {
  import HttpCustomizers.*
  import DefaultsThenCustomize(
    DEFAULTS = defaults, LAYERS = layers, LOCKED = locked, CALLBACKS = touchLocked,
    ON_CONFLICT = "error", ON_ERROR = "discard", FREEZE_ON_ENABLE = true, DEFAULTS_FIRST = true,
    RUN_ORDER = "layer", PUBLISH_EARLY = false, VALIDATE = true, CHECK_LOCKED = false,
    DERIVE_EARLY = false, ORIGIN_MODE = "last").*
}

// 好的：改了锁定项，收口时拒绝。
module S43_lock_ok {
  import HttpCustomizers.*
  import DefaultsThenCustomize(
    DEFAULTS = defaults, LAYERS = layers, LOCKED = locked, CALLBACKS = touchLocked,
    ON_CONFLICT = "error", ON_ERROR = "discard", FREEZE_ON_ENABLE = true, DEFAULTS_FIRST = true,
    RUN_ORDER = "layer", PUBLISH_EARLY = false, VALIDATE = true, CHECK_LOCKED = true,
    DERIVE_EARLY = false, ORIGIN_MODE = "last").*
}

// 探针用：锁定项被写了一遍但值没变，核对值查不出来。
module S43_lock_same_value {
  import HttpCustomizers.*
  import DefaultsThenCustomize(
    DEFAULTS = defaults, LAYERS = layers, LOCKED = locked, CALLBACKS = sameLocked,
    ON_CONFLICT = "error", ON_ERROR = "discard", FREEZE_ON_ENABLE = true, DEFAULTS_FIRST = true,
    RUN_ORDER = "layer", PUBLISH_EARLY = false, VALIDATE = true, CHECK_LOCKED = true,
    DERIVE_EARLY = false, ORIGIN_MODE = "last").*
}

// 坏的：启用的就是草稿本身，存了引用的回调事后还能改。
module S43_alias {
  import HttpCustomizers.*
  import DefaultsThenCustomize(
    DEFAULTS = defaults, LAYERS = layers, LOCKED = locked, CALLBACKS = keepsRef,
    ON_CONFLICT = "error", ON_ERROR = "discard", FREEZE_ON_ENABLE = false, DEFAULTS_FIRST = true,
    RUN_ORDER = "layer", PUBLISH_EARLY = false, VALIDATE = true, CHECK_LOCKED = true,
    DERIVE_EARLY = false, ORIGIN_MODE = "last").*
}

// 好的：启用时复制一份，事后改草稿影响不到。
module S43_freeze_ok {
  import HttpCustomizers.*
  import DefaultsThenCustomize(
    DEFAULTS = defaults, LAYERS = layers, LOCKED = locked, CALLBACKS = keepsRef,
    ON_CONFLICT = "error", ON_ERROR = "discard", FREEZE_ON_ENABLE = true, DEFAULTS_FIRST = true,
    RUN_ORDER = "layer", PUBLISH_EARLY = false, VALIDATE = true, CHECK_LOCKED = true,
    DERIVE_EARLY = false, ORIGIN_MODE = "last").*
}

// 坏的：来源记成第一个改它的回调。
module S43_origin_first {
  import HttpCustomizers.*
  import DefaultsThenCustomize(
    DEFAULTS = defaults, LAYERS = layers, LOCKED = locked, CALLBACKS = normal,
    ON_CONFLICT = "error", ON_ERROR = "discard", FREEZE_ON_ENABLE = true, DEFAULTS_FIRST = true,
    RUN_ORDER = "layer", PUBLISH_EARLY = false, VALIDATE = true, CHECK_LOCKED = true,
    DERIVE_EARLY = false, ORIGIN_MODE = "first").*
}

// 坏的：不记来源。
module S43_origin_none {
  import HttpCustomizers.*
  import DefaultsThenCustomize(
    DEFAULTS = defaults, LAYERS = layers, LOCKED = locked, CALLBACKS = normal,
    ON_CONFLICT = "error", ON_ERROR = "discard", FREEZE_ON_ENABLE = true, DEFAULTS_FIRST = true,
    RUN_ORDER = "layer", PUBLISH_EARLY = false, VALIDATE = true, CHECK_LOCKED = true,
    DERIVE_EARLY = false, ORIGIN_MODE = "none").*
}

// 坏的：回调声明的层不在清单里（启动时就能查）。
module S43_bad_layer {
  import HttpCustomizers.*
  import DefaultsThenCustomize(
    DEFAULTS = defaults, LAYERS = layers, LOCKED = locked, CALLBACKS = unknownLayer,
    ON_CONFLICT = "error", ON_ERROR = "discard", FREEZE_ON_ENABLE = true, DEFAULTS_FIRST = true,
    RUN_ORDER = "layer", PUBLISH_EARLY = false, VALIDATE = true, CHECK_LOCKED = true,
    DERIVE_EARLY = false, ORIGIN_MODE = "last").*
}

// 坏的：没有缺省值函数（启动时就能查）。
module S43_no_defaults {
  import HttpCustomizers.*
  import DefaultsThenCustomize(
    DEFAULTS = Map(), LAYERS = layers, LOCKED = locked, CALLBACKS = normal,
    ON_CONFLICT = "error", ON_ERROR = "discard", FREEZE_ON_ENABLE = true, DEFAULTS_FIRST = true,
    RUN_ORDER = "layer", PUBLISH_EARLY = false, VALIDATE = true, CHECK_LOCKED = true,
    DERIVE_EARLY = false, ORIGIN_MODE = "last").*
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
// @check S22_abstain_ok allRules ok
// @check S22_abstain_ok wellFormed ok static
// @check S22_abstain_ok probeNeverAllAbstain violation
// @check S22_abstain_allow_written allRules ok
// @check S22_abstain_allow_written probeNeverAllAbstain violation
// @check S22_abstain_empty_allow_written allRules ok
// @check S22_abstain_no_checkers allRules ok
// @check S22_abstain_as_pass abstainConclusionRespected violation
// @check S22_abstain_as_pass noSilentAllow violation
// @check S22_abstain_overwrite abstainNeverWashes violation
// @check S22_abstain_undeclared wellFormed violation static
// @check S22_abstain_undeclared separateDeclarations violation static
// @check S22_abstain_undeclared noSilentAllow violation
// @check S22_abstain_shared_field separateDeclarations violation static
// @check S22_abstain_shared_field abstainConclusionRespected violation
// @check S22_empty_allow_unwritten noSilentAllow violation
// @check S22_empty_allow_unwritten emptyDefaultRespected ok
// S41 同接口套层
// @check S41_ok allRules ok
// @check S41_ok wellFormed ok static
// @check S41_double_call baseCalledAtMostOnce violation
// @check S41_throw_no_unwind cleanupRunsOnThrow violation
// @check S41_throw_ok cleanupRunsOnThrow ok
// @check S41_reverse_bug exitsInReverseOrder violation
// @check S41_bad_table wellFormed violation static
// S43 先缺省后定制
// @check S43_ok allRules ok
// @check S43_ok wellFormed ok static
// @check S43_ok probeNeverEnabled violation
// @check S43_no_callbacks allRules ok
// @check S43_no_callbacks probeNeverEnabled violation
// @check S43_defaults_last defaultsNeverClobber violation
// @check S43_registration_order moreSpecificLayerWins violation
// @check S43_registration_order sameResultWhateverRegistration violation
// @check S43_publish_early neverSeenUnfinished violation
// @check S43_swallow failedMeansNotEnabled violation
// @check S43_throw_ok allRules ok
// @check S43_no_validate enabledIsValid violation
// @check S43_validate_ok allRules ok
// @check S43_derive_early derivedMatches violation
// @check S43_last_wins noSameLayerOverwrite violation
// @check S43_last_wins sameResultWhateverRegistration violation
// @check S43_conflict_error allRules ok
// @check S43_no_lock_check lockedUnchanged violation
// @check S43_lock_ok allRules ok
// @check S43_lock_same_value allRules ok
// @check S43_lock_same_value probeLockedNeverWritten violation
// @check S43_alias enabledNeverChanges violation
// @check S43_freeze_ok allRules ok
// @check S43_origin_first originTellsLastWriter violation
// @check S43_origin_none originTellsLastWriter violation
// @check S43_bad_layer wellFormed violation static
// @check S43_no_defaults wellFormed violation static
