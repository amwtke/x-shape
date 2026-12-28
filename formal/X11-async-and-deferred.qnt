// -*- mode: Bluespec; -*-
// 构形 X11「异步与延后」的形式化描述。四个变体，前三个各一个模块，S57 分四个：
//   RequestCompletion   S18 请求对象与完成回调（交给别人做，做完要有回音，结果只认一次）
//   SettleAtBoundary    S19 边界兑现（自己稍后做，等流程走到固定的安全点）
//   EventBitsSingleConsumer S21 事件位与单消费者（交给专门的工人串行做，重复的触发自动合并）
//   Schedule*               S57 按时刻表触发（时间到了就做，模块见文件后部 S57 那一段的开头）
//
// 这份文件和任何编程语言、框架、存储都无关。规格卡（S18/S19/S21）是从 Linux 内核总结的，内核进程
// 不会中途消失、没有数据库事务，所以卡上常常不提「状态放哪」「进程没了怎么办」。这份描述把这些
// 落地时才会冒出来的选择当成显式的 const，让检查器告诉我们每种选择的后果——尤其是一次支付系统
// 试做里真实出过的三个教训：
//   S18：同一笔支付的结果会从三条路来（同步返回、渠道回调、主动查单），标记放内存还是落库，
//        后果不同。
//   S19：提交之后、动作做之前进程没了，动作就丢了；新事务如果用了旧事务的登记簿，通知会发错对象
//        甚至丢失。
//   S21：处理开始之后才来的触发不能被合并丢掉；也不能同时跑两个消费者。
//
// 怎么跑见同目录 README.md。

module RequestCompletion {

  // ═════════════════════ 业务填的（扩展点） ═════════════════════

  // 完成回调是否写了（S18 R2：缺回调，框架在提交时就该拒绝，回调永远不会被调用）
  const HAS_CALLBACK: bool

  // 结果可能从哪些入口到达：同步返回、渠道回调、主动查单——这是本构形最典型的「来源不止一条」
  const CHANNELS: Set[str]

  // ═════════════════════ 落地时要定的事 ═════════════════════

  // 判断「这笔请求是否已经有结论」的标记放哪：
  //   "memory"  只放进程内存，进程重启就没了
  //   "db"      跟着业务数据落盘，进程重启也还在
  const MARKER_STORE: str

  // 进程中途会不会没了；最多几次
  const CRASHES: int

  // 判重是「查和写一步做」（true，唯一键或条件更新）还是「先查、再写，两步」（false，中间能被
  // 别的渠道插进来，形成两条路同时到的竞态窗口）。
  const ATOMIC_MARK: bool

  // 写记号和做业务处理（记账、发通知）是不是在同一个事务里，捆在一起、不会被进程崩溃从中间切开。
  const SAME_TX: bool

  // 只在 SAME_TX = false 时有意义：true 表示先做业务处理、后写记号（process-then-mark）；
  // false 表示先写记号、后做业务处理（mark-then-process）。
  const PROCESS_FIRST: bool

  // ═════════════════════ 对扩展点的假设 ═════════════════════
  // 完成回调只写业务结论（例如把订单标记为已支付、发通知），不做远程调用、不做长事务。假设：
  // 外部各渠道可能重复上报同一个结果，也可能在进程重启之后才迟到，框架不能假设「同一个结果只会
  // 来一次」；一旦记号和业务处理被拆成两步，还要假设业务处理必须「可重做」——重做一次和只做
  // 一次，效果必须一样，否则 process-then-mark 这条路线没法走。

  // 步骤表自己合不合规，启动时就能查（S18 R2）：完成回调必须写，否则提交应当被直接拒绝。
  pure val wellFormed = HAS_CALLBACK

  // ═════════════════════ 状态 ═════════════════════

  type State = {
    // 用来判断「已有结论」的那个标记。它是不是扛得住进程重启，取决于 MARKER_STORE。
    marked: bool,
    // 「已经查到没标记、但还没真正写标记」的在途数量——只有 ATOMIC_MARK = false 时才会用到，
    // 这个数量 > 1 就是两条路同时到、判重出现了竞态窗口。
    checkedCount: int,
    // 记号已经写了、业务处理还没做（mark-then-process 顺序下，进程可能在这里被打断）。
    markedPendingProcess: bool,
    // 业务已经处理了、记号还没写（process-then-mark 顺序下，进程可能在这里被打断）。
    processedPendingMark: bool,
    // 业务代码里「处理这笔请求」这个动作被真正执行了几次。
    processed: bool,
    processCount: int,
    // 有没有发生过至少一次渠道上报（用来判断「系统真的歇下来、却从没人处理过」）。
    anyArrived: bool,
    // 观察用：每次有渠道报告结果，记一笔「这次报告有没有被真正采纳」
    calls: List[{ channel: str, applied: bool }],
    crashesLeft: int,
    attemptsLeft: int,   // 还能有几次渠道上报（用来限制状态空间，不是业务概念）
  }
  var s: State

  action init = s' = {
    marked: false, checkedCount: 0, markedPendingProcess: false, processedPendingMark: false,
    processed: false, processCount: 0, anyArrived: false,
    calls: [], crashesLeft: CRASHES, attemptsLeft: 2,
  }

  // 某个渠道报告了一次结果。已经有结论的，框架必须丢弃这次报告（不管是重复还是迟到）；
  // 没有结论的，按 PROCESS_FIRST、ATOMIC_MARK 决定接下来走哪条路。
  action deliver = {
    nondet c = CHANNELS.oneOf()
    all {
      HAS_CALLBACK, s.attemptsLeft > 0,
      s' = if (s.marked)
             { ...s, calls: s.calls.append({ channel: c, applied: false }),
               attemptsLeft: s.attemptsLeft - 1, anyArrived: true }
           else if (PROCESS_FIRST and not(SAME_TX))
             // 先处理、后写记号：记号这时候还没写，别的渠道这一刻还查不到「已有结论」
             { ...s, processed: true, processCount: s.processCount + 1, processedPendingMark: true,
               calls: s.calls.append({ channel: c, applied: true }),
               attemptsLeft: s.attemptsLeft - 1, anyArrived: true }
           else if (ATOMIC_MARK)
             // 查和写记号是一步：谁先查到没标记，立刻把标记写上，别人都查不到这个窗口了
             (if (SAME_TX)
                { ...s, marked: true, processed: true, processCount: s.processCount + 1,
                  calls: s.calls.append({ channel: c, applied: true }),
                  attemptsLeft: s.attemptsLeft - 1, anyArrived: true }
              else
                { ...s, marked: true, markedPendingProcess: true,
                  calls: s.calls.append({ channel: c, applied: true }),
                  attemptsLeft: s.attemptsLeft - 1, anyArrived: true })
           else
             // 查和写记号是两步：这一步只是「查到没标记」，记下来，真正写标记是下一步 commitMark，
             // 中间能被别的渠道插进来
             { ...s, checkedCount: s.checkedCount + 1,
               calls: s.calls.append({ channel: c, applied: true }),
               attemptsLeft: s.attemptsLeft - 1, anyArrived: true }
    }
  }

  // 把「查到没标记」兑现成真正写标记（只有 ATOMIC_MARK = false 且不是 process-then-mark 时用到）。
  action commitMark = all {
    s.checkedCount > 0,
    s' = if (SAME_TX)
           { ...s, marked: true, processed: true, processCount: s.processCount + 1,
             checkedCount: s.checkedCount - 1 }
         else
           { ...s, marked: true, markedPendingProcess: true, checkedCount: s.checkedCount - 1 }
  }

  // mark-then-process 顺序下，补做业务处理。
  action doProcessAfterMark = all {
    s.markedPendingProcess,
    s' = { ...s, processed: true, processCount: s.processCount + 1, markedPendingProcess: false }
  }

  // process-then-mark 顺序下，补写记号。
  action writeMarkAfterProcess = all {
    s.processedPendingMark,
    s' = { ...s, marked: true, processedPendingMark: false }
  }

  // 进程没了又起来。「已经写盘的东西」按 MARKER_STORE 决定还在不在；「还没来得及做下一步」的
  // 中间状态（记号已写但业务还没处理、业务已处理但记号还没写）只在进程内存里记着，进程一没就丢了，
  // 没人会回来接着做。
  action crash = all {
    s.crashesLeft > 0,
    s' = { ...s, crashesLeft: s.crashesLeft - 1,
           marked: if (MARKER_STORE == "memory") false else s.marked,
           markedPendingProcess: false, processedPendingMark: false, checkedCount: 0 }
  }

  // 真的歇下来：没有渠道还能再报告、没有崩溃预算、也没有任何悬而未决的中间步骤。
  pure def quiescent(st: State): bool =
    st.attemptsLeft == 0 and st.crashesLeft == 0 and st.checkedCount == 0
      and not(st.markedPendingProcess) and not(st.processedPendingMark)

  action step = any {
    deliver, commitMark, doProcessAfterMark, writeMarkAfterProcess, crash,
    all { not(HAS_CALLBACK) or quiescent(s), s' = s },
  }

  // ═════════════════════ 规则 ═════════════════════

  /// 规则一：业务代码「处理这笔请求」这件事最多做一次——不管结果从哪条路来、来几次、进程中途
  /// 有没有重启过（对应 S18 的 R1、R9、R10：恰好一次、丢弃重复、丢弃迟到）。两条路同时查到
  /// 「没标记」（ATOMIC_MARK = false 的竞态窗口）会把这条规则推翻；process-then-mark 顺序下
  /// 进程中途没了也会把它推翻——但这不是丢东西，而是业务处理被做了不止一次，所以要求业务处理
  /// 必须可重做（这是探针式的用法：被推翻恰恰说明这条要求必须加）。
  val exactlyOnce = s.processCount <= 1

  /// 规则二：只要真的有结果到达过，系统歇下来之后，业务处理一定已经做过（对应试做里的教训：
  /// 先写记号、后处理，中间进程没了，记号挡住了所有后来者，却没人把处理这件事真正做完）。
  val resultNotLost = (quiescent(s) and s.anyArrived) implies s.processed

  val allRules = and { exactlyOnce, resultNotLost }
}

// 三条真实的请求定义：支付结果（三条路都可能来）、导出任务结果（只有查单一条路）
module RequestScenarios {
  pure val paymentChannels = Set("同步返回", "渠道回调", "主动查单")
  pure val exportChannels = Set("查进度")
}

// 好的：标记落盘，写记号和业务处理捆在同一个事务里，进程可能重启，结果仍然只认一次、也不会丢。
module S18_db_marker {
  import RequestScenarios.*
  import RequestCompletion(HAS_CALLBACK = true, CHANNELS = paymentChannels, MARKER_STORE = "db", CRASHES = 2,
    ATOMIC_MARK = true, SAME_TX = true, PROCESS_FIRST = false).*
}
// 坏的：标记只放内存，进程重启后标记丢了，迟到或重复的结果会被再采纳一次。
// 这正是聚合支付试做里出现的问题：三条路谁先到不一定，进程一旦重启，内存标记就没了。
module S18_memory_marker_crash {
  import RequestScenarios.*
  import RequestCompletion(HAS_CALLBACK = true, CHANNELS = paymentChannels, MARKER_STORE = "memory", CRASHES = 1,
    ATOMIC_MARK = true, SAME_TX = true, PROCESS_FIRST = false).*
}
// 坏的：请求定义里没写完成回调，提交在这里就该被拒绝。
module S18_missing_callback {
  import RequestScenarios.*
  import RequestCompletion(HAS_CALLBACK = false, CHANNELS = exportChannels, MARKER_STORE = "db", CRASHES = 0,
    ATOMIC_MARK = true, SAME_TX = true, PROCESS_FIRST = false).*
}
// 坏的：判重是「先查、再写」两步，标记落了盘也没用——两条路都在「查到没标记」的窗口里，
// 都接着往下走，业务处理被做了两次。
module S18_check_then_set_race {
  import RequestScenarios.*
  import RequestCompletion(HAS_CALLBACK = true, CHANNELS = paymentChannels, MARKER_STORE = "db", CRASHES = 0,
    ATOMIC_MARK = false, SAME_TX = true, PROCESS_FIRST = false).*
}
// 坏的：先写记号、后处理，记号和处理不在同一个事务里；记号写完、业务处理还没做，进程没了。
// 记号落了盘，挡住了所有后来者，但业务处理永远没有被真正做完——这笔支付再也没人处理。
module S18_mark_then_process_crash {
  import RequestScenarios.*
  import RequestCompletion(HAS_CALLBACK = true, CHANNELS = paymentChannels, MARKER_STORE = "db", CRASHES = 1,
    ATOMIC_MARK = true, SAME_TX = false, PROCESS_FIRST = false).*
}
// 坏的（但不是丢东西）：先处理、后写记号；业务处理完、记号还没写，进程没了。记号没能落盘，
// 后来的渠道报告查不到「已有结论」，又把业务处理重做了一遍——没丢，但做了两次，
// 所以这条路线要求业务处理必须可以安全地重做。
module S18_process_then_mark_crash {
  import RequestScenarios.*
  import RequestCompletion(HAS_CALLBACK = true, CHANNELS = paymentChannels, MARKER_STORE = "db", CRASHES = 1,
    ATOMIC_MARK = true, SAME_TX = false, PROCESS_FIRST = true).*
}

// ═════════════════════════════════════════════════════════════════════════════
// 变体 S19：边界兑现
//
// 场景：两笔订单 A、B 依次提交。每笔订单提交成功后，都要「记一笔」待发的通知，
// 挂在事务提交这个边界上，由框架在提交成功之后统一兑现；回滚就整批丢弃。
//
// 这里刻意建两个真实教训：
//   · 登记簿该用谁的——如果框架把「这次事务该写进哪个登记簿」这件事做错了（比如用了上一个
//     事务留下的登记簿引用），B 的通知会被记到 A 的登记簿里，B 自己的登记簿永远是空的。
//   · 提交之后、动作做之前进程没了——登记簿如果只在内存里，没有跟着业务数据落盘，进程一
//     没，这笔待发的通知就彻底丢了，没人会去补。
// ═════════════════════════════════════════════════════════════════════════════

module SettleAtBoundary {

  // ═════════════════════ 落地时要定的事 ═════════════════════

  // 「记一笔」的内容是不是跟着业务数据落盘（比如同一张表、同一个事务里的发件箱行）。
  // 不是的话，只是进程内存里的一个列表。
  const RECORDS_PERSISTED: bool

  // 进程在「提交成功」和「边界处理把这笔记录兑现」之间，会不会没了；最多几次。
  const CRASHES: int

  // 新事务开始登记时，用的登记簿是不是和上一个事务共用了同一个引用（真实出现过的 bug：
  // 登记簿挂在线程本地或请求作用域对象上，新请求开始时没有换成自己的那一份）。
  const LEDGER_REUSE_BUG: bool

  // 事务回滚时，框架是不是真的把本次登记的记录从登记簿里拿掉了。
  const DISCARD_ON_ROLLBACK: bool

  // ═════════════════════ 对扩展点的假设 ═════════════════════
  // 「记一笔」只做登记，不执行；边界处理函数只认登记簿里实际有什么，不信「谁登记过」这件事本身。
  // 假设：同一笔订单只登记一次通知（这里只建模一条记录，不是本构形要查的点）。

  // ═════════════════════ 状态 ═════════════════════

  pure def orderOf(i: int): str = if (i == 0) "A" else "B"
  pure def noticeOf(i: int): str = if (i == 0) "A通知" else "B通知"

  type State = {
    idx: int,                    // 0：轮到 A 提交；1：轮到 B 提交；2：两笔都处理完
    phase: str,                  // "idle" | "open" | "committed" | "rolledback"
    activeLedgerKey: str,        // 这次事务登记时，实际写进了哪本登记簿（可能因为 bug 而不等于 orderOf(idx)）
    recorded: bool,              // 这次事务是不是已经登记过
    ledgerA: Set[str],
    ledgerB: Set[str],
    committed: Set[str],         // 提交成功过的订单
    rolledBack: Set[str],        // 回滚过的订单
    notified: Set[str],          // 边界处理时真的把通知发出去了的订单
    prevOwner: str,              // 上一次事务是谁的（"none" 表示还没有过）
    crashesLeft: int,
  }
  var s: State

  pure def ledgerOf(st: State, key: str): Set[str] = if (key == "A") st.ledgerA else st.ledgerB
  pure def withLedger(st: State, key: str, v: Set[str]): State =
    if (key == "A") { ...st, ledgerA: v } else { ...st, ledgerB: v }

  action init = s' = {
    idx: 0, phase: "idle", activeLedgerKey: "", recorded: false,
    ledgerA: Set(), ledgerB: Set(), committed: Set(), rolledBack: Set(), notified: Set(),
    prevOwner: "none", crashesLeft: CRASHES,
  }

  // 开始这笔订单的事务。登记簿该用谁的：正常是用自己的（订单名），bug 的话用上一次事务留下的那个。
  action beginTx = all {
    s.phase == "idle", s.idx < 2,
    val key = if (LEDGER_REUSE_BUG and s.prevOwner != "none") s.prevOwner else orderOf(s.idx)
    s' = { ...s, phase: "open", activeLedgerKey: key, recorded: false },
  }

  // 「记一笔」：只登记，不执行。
  action recordNotice = all {
    s.phase == "open", not(s.recorded),
    s' = withLedger({ ...s, recorded: true }, s.activeLedgerKey,
                    ledgerOf(s, s.activeLedgerKey).union(Set(noticeOf(s.idx)))),
  }

  action commitTx = all {
    s.phase == "open", s.recorded,
    s' = { ...s, phase: "committed", committed: s.committed.union(Set(orderOf(s.idx))) },
  }

  // 回滚：框架应当把这次登记的记录从登记簿里拿掉（设计旋钮 DISCARD_ON_ROLLBACK 决定做没做）。
  action rollbackTx = all {
    s.phase == "open", s.recorded,
    val notice = noticeOf(s.idx)
    val cleared = if (DISCARD_ON_ROLLBACK)
                    withLedger(s, s.activeLedgerKey, ledgerOf(s, s.activeLedgerKey).exclude(Set(notice)))
                  else s
    s' = { ...cleared, phase: "rolledback", rolledBack: s.rolledBack.union(Set(orderOf(s.idx))) },
  }

  action afterRollbackAdvance = all {
    s.phase == "rolledback",
    s' = { ...s, phase: "idle", idx: s.idx + 1, prevOwner: orderOf(s.idx) },
  }

  // 提交之后、边界处理之前，进程没了。记录是不是还在，取决于有没有跟着业务数据落盘。
  action crashAfterCommit = all {
    s.phase == "committed", s.crashesLeft > 0,
    s' = if (RECORDS_PERSISTED)
           { ...s, crashesLeft: s.crashesLeft - 1 }   // 落盘：恢复后还在原地，等着被兑现
         else
           withLedger({ ...s, crashesLeft: s.crashesLeft - 1, phase: "idle",
                        idx: s.idx + 1, prevOwner: orderOf(s.idx) },
                      s.activeLedgerKey, Set()),      // 只在内存：进程一没，这笔待发的通知就丢了
  }

  // 边界处理：兑现登记簿里属于这笔订单的记录。只认登记簿里实际有什么。
  action drainTx = all {
    s.phase == "committed",
    val notice = noticeOf(s.idx)
    val sent = ledgerOf(s, orderOf(s.idx)).contains(notice)
    s' = withLedger({ ...s, notified: if (sent) s.notified.union(Set(orderOf(s.idx))) else s.notified,
                      phase: "idle", idx: s.idx + 1, prevOwner: orderOf(s.idx) },
                    orderOf(s.idx), Set()),
  }

  action step = any {
    beginTx, recordNotice, commitTx, rollbackTx, afterRollbackAdvance, crashAfterCommit, drainTx,
    all { s.idx >= 2, s' = s },
  }

  // ═════════════════════ 规则 ═════════════════════

  /// 规则一：提交成功的订单，最终一定会被通知到（对应 S19 的 R11 前半：挂在提交后边界的记录会被兑现）。
  /// 只在真正的终态（两笔都走完）才看，避免把「还没轮到处理」的中间状态误判成违反。
  val committedGetNotifiedAtEnd = (s.idx >= 2) implies s.committed.subseteq(s.notified)

  /// 规则二：回滚过的订单，登记簿里不会留着它的记录（对应 S19 的 R11 后半：回滚整批丢弃）。
  val rollbackDiscard = (s.phase == "rolledback") implies
    not(ledgerOf(s, s.activeLedgerKey).contains(noticeOf(s.idx)))

  val allRules = and { committedGetNotifiedAtEnd, rollbackDiscard }
}

// 好的：登记簿各用各的、落盘、就算中途重启也能恢复，回滚也真的丢弃。
module S19_ok {
  import SettleAtBoundary(RECORDS_PERSISTED = true, CRASHES = 2, LEDGER_REUSE_BUG = false, DISCARD_ON_ROLLBACK = true).*
}
// 坏的：新事务用了旧事务的登记簿。B 的通知被记到了 A 的登记簿里，B 自己提交成功却永远不被通知。
module S19_ledger_reuse_bug {
  import SettleAtBoundary(RECORDS_PERSISTED = true, CRASHES = 0, LEDGER_REUSE_BUG = true, DISCARD_ON_ROLLBACK = true).*
}
// 坏的：登记只在内存里。提交成功之后、边界处理之前进程重启，这笔待发的通知彻底丢了。
module S19_memory_only_crash {
  import SettleAtBoundary(RECORDS_PERSISTED = false, CRASHES = 1, LEDGER_REUSE_BUG = false, DISCARD_ON_ROLLBACK = true).*
}
// 坏的：框架忘了在回滚时把记录从登记簿里拿掉。
module S19_no_discard_on_rollback {
  import SettleAtBoundary(RECORDS_PERSISTED = true, CRASHES = 0, LEDGER_REUSE_BUG = false, DISCARD_ON_ROLLBACK = false).*
}

// ═════════════════════════════════════════════════════════════════════════════
// 变体 S21：事件位与单消费者
//
// 场景：库存在多处变动，各处只标脏（置位）并唤醒，唯一的工人一次取走全部标志，
// 重新读取真实库存再推送给渠道。这里刻意建两个真实教训：
//   · 「合并」不能把处理开始之后才来的触发吞掉——工人取位、处理、清位的时机如果做错
//     （处理完才清，而不是进场时先原子取走再清），处理期间又来的变动会被当成「反正
//     马上要处理」而悄悄合并掉，结果渠道上停留在一个旧值，永远不会再被推一次。
//   · 不能同时跑两个工人——如果框架少做了「同一时刻至多一个在跑」这一步，两个工人可能
//     同时在处理同一个对象。
// ═════════════════════════════════════════════════════════════════════════════

module EventBitsSingleConsumer {

  // ═════════════════════ 落地时要定的事 ═════════════════════

  // 取位、处理、清位的时机：true 表示进场时先原子取走并清零（R3 的写法，处理期间又来的
  // 触发会重新置位，工人结束前会再看一眼）；false 表示处理完才清零，不管处理期间有没有
  // 再来过触发，一律当作「已经处理掉了」。
  const CLEAR_BEFORE_PROCESS: bool

  // 「同一时刻至多一个在跑」这件事，框架是不是真的做了（R4）。
  const GUARDED_START: bool

  // ═════════════════════ 对扩展点的假设 ═════════════════════
  // 生产者只置位并唤醒，不直接改真实状态，也不自己调用处理函数（R1）；消费者在处理每一类
  // 事件之前，先重新读取一遍真实状态，不相信事件本身带的内容（R2）。这里用一个单调递增的
  // 版本号代表「真实库存改了一次」，处理函数在进场时读一次这个版本号，当作这一轮要推送给
  // 渠道的值。

  // ═════════════════════ 状态 ═════════════════════

  type State = {
    pending: bool,        // 事件位：有没有「需要再看一眼」待处理
    running: int,         // 同一时刻有几个工人在处理这个对象（正常应当 <= 1）
    realVersion: int,     // 真实库存改了几次（每次变动加一）
    lastPushed: int,      // 工人最近一次推给渠道的版本号
    triggersLeft: int,    // 还能有几次变动（限制状态空间，不是业务概念）
  }
  var s: State

  action init = s' = { pending: false, running: 0, realVersion: 0, lastPushed: 0, triggersLeft: 2 }

  // 库存变动：各处只管置位，不管工人在不在跑。
  action trigger = all {
    s.triggersLeft > 0,
    s' = { ...s, realVersion: s.realVersion + 1, pending: true, triggersLeft: s.triggersLeft - 1 },
  }

  // 工人开始一轮：GUARDED_START 决定要不要先检查「没有别人在跑」。
  // 取位时机：CLEAR_BEFORE_PROCESS 为真就立刻原子清零（这一轮的工作已经被这次进场带走了）。
  action startRound = all {
    s.pending,
    if (GUARDED_START) s.running == 0 else true,
    s' = { ...s, running: s.running + 1, lastPushed: s.realVersion,
           pending: if (CLEAR_BEFORE_PROCESS) false else s.pending },
  }

  // 工人结束一轮。
  //   · 取位时机正确：处理期间如果 pending 又被置位，说明又有新的变动，不退出，继续处理
  //     （重新读一次真实版本号再推送一次，原地再来一轮，工人数不变）。
  //   · 取位时机错误：处理完直接退出并清位，不管处理期间是不是又来过新的变动。
  action finishRound = all {
    s.running > 0,
    s' = if (CLEAR_BEFORE_PROCESS)
           (if (s.pending) { ...s, lastPushed: s.realVersion, pending: false }
            else { ...s, running: s.running - 1 })
         else
           { ...s, running: s.running - 1, pending: false },
  }

  action step = any {
    trigger, startRound, finishRound,
    all { s.triggersLeft == 0 and s.running == 0, s' = s },
  }

  // ═════════════════════ 规则 ═════════════════════

  /// 规则一：真的歇下来之后（没有变动在等、没有工人在跑），推给渠道的值必须等于最新的真实版本号。
  /// 换句话说：处理开始之后才来的变动，不能被合并掉、从此没人再推一次（对应 S21 的 R2、R3）。
  /// 只在「没有待处理事件」时看，避免把「变动已经发生、工人还没来得及去看」的正常中间状态
  /// 误判成违反。
  val syncEventuallyFresh =
    (s.triggersLeft == 0 and s.running == 0 and not(s.pending)) implies (s.lastPushed == s.realVersion)

  /// 规则二：同一个对象，同一时刻至多一个工人在处理它（对应 S21 的 R4）。
  val singleRunner = s.running <= 1

  val allRules = and { syncEventuallyFresh, singleRunner }
}

// 好的：原子取位、唯一消费者都做到了。
module S21_ok {
  import EventBitsSingleConsumer(CLEAR_BEFORE_PROCESS = true, GUARDED_START = true).*
}
// 坏的：处理完才清位。处理期间又来的库存变动被悄悄合并掉，渠道上停在旧值，没人再推一次。
module S21_clear_after_process {
  import EventBitsSingleConsumer(CLEAR_BEFORE_PROCESS = false, GUARDED_START = true).*
}
// 坏的：框架少做了「同一时刻至多一个在跑」这一步，两个工人可能同时处理同一个对象。
module S21_no_guard {
  import EventBitsSingleConsumer(CLEAR_BEFORE_PROCESS = true, GUARDED_START = false).*
}

// ═════════════════════════════════════════════════════════════════════════════
// 变体 S57：按时刻表触发
//
// 场景：没有人请求，时间到了就做，做完还有下一次（日终对账、按月出账）。分四个核心模块，各查一件事：
//   ScheduleDurability  推进和派发的次序、进程没了、运行键、中断办法（R11、R12，第 2 节扩展点）
//   ScheduleOwnership   两台机器认领、租期接手、代次、改期（R7、R8、R10）
//   ScheduleBacklog     错过、重叠、几个数之间的关系（R2、R3、R5、R6、R7，数值表）
//   ScheduleRearm       固定间隔的下一次、停任务（第 2 节第 7 步、R9）
// ═════════════════════════════════════════════════════════════════════════════

// 只看一个计划时刻，进程在任意两步之间都可能没了再起来。
module ScheduleDurability {
  const ORDER: str               // "advance_first" | "dispatch_first" | "same_commit"
  const KEY: str                 // "planned"：键从计划时刻算；"fresh"：每次派发新生成（里面用了当前时间）
  const KEY_HIT: str             // 再派时撞上已有记录："resume" 记录还没开跑就接着交给执行者；"drop" 当作派过了
  const PENDING_SCANNED: bool    // 待开跑的运行记录，别的进程扫不扫得到、认领不认领
  const INTERRUPTED: str         // 跑到一半进程没了："abandon" | "rerun" | "check"
  const CHECK_CONCLUSIVE: bool   // 查的结果是不是定论：false 表示发出去还在路上的请求，查不到
  const EFFECT_IDEM: bool        // 对方是否按运行键去重
  const CRASHES: int

  type State = {
    advanced: bool,      // 下一次时刻是否已经推进（落盘）
    trig: str,           // 触发方走到哪："idle" | "claimed" | "advanced" | "handed"（进程内）
    rec: str,            // 运行记录（落盘）："none" | "pending" | "running" | "done" | "abandoned"
    inMem: bool,         // 执行者手里有没有这个活（进程内）
    exec: str,           // 执行者："idle" | "running" | "sent"（进程内）
    sent: int,           // 发出去还没到对方的请求数（进程没了它照样会到）
    effects: int,        // 对方实际做了几次
    keyDone: bool,       // 对方是否已经按当前这个键做过
    crashesLeft: int,
  }
  var s: State

  action init = s' = { advanced: false, trig: "idle", rec: "none", inMem: false, exec: "idle",
                       sent: 0, effects: 0, keyDone: false, crashesLeft: CRASHES }

  // 登记运行记录并交给执行者
  pure def dispatched(st: State): State =
    if (st.rec == "none") { ...st, rec: "pending", inMem: true }
    else if (KEY == "fresh") { ...st, rec: "pending", inMem: true, keyDone: false }
    else if (KEY_HIT == "resume" and st.rec == "pending") { ...st, inMem: true }
    else st

  action claim = all { not(s.advanced), s.trig == "idle", s' = { ...s, trig: "claimed" } }

  action advanceFirst = all { ORDER == "advance_first", s.trig == "claimed",
    s' = { ...s, advanced: true, trig: "advanced" } }
  action thenDispatch = all { s.trig == "advanced",
    val d = dispatched(s)
    s' = { ...d, trig: "idle" } }

  action dispatchFirst = all { ORDER == "dispatch_first", s.trig == "claimed",
    val d = dispatched(s)
    s' = { ...d, trig: "handed" } }
  action thenAdvance = all { s.trig == "handed", s' = { ...s, advanced: true, trig: "idle" } }

  action sameCommit = all { ORDER == "same_commit", s.trig == "claimed",
    val d = dispatched(s)
    s' = { ...d, advanced: true, trig: "idle" } }

  action start = all { s.rec == "pending", s.exec == "idle", s.inMem or PENDING_SCANNED,
    s' = { ...s, rec: "running", exec: "running", inMem: false } }
  action send = all { s.exec == "running", s' = { ...s, exec: "sent", sent: s.sent + 1 } }
  action land = all { s.sent > 0,
    s' = { ...s, sent: s.sent - 1, keyDone: true,
           effects: if (EFFECT_IDEM and s.keyDone) s.effects else s.effects + 1 } }
  action finish = all { s.exec == "sent", s.sent == 0, s' = { ...s, rec: "done", exec: "idle" } }

  // 别的进程接手：记录停在 running，而执行者已经不在了
  action takeOver = all { s.rec == "running", s.exec == "idle",
    INTERRUPTED != "check" or not(CHECK_CONCLUSIVE) or s.sent == 0,
    s' = if (INTERRUPTED == "abandon") { ...s, rec: "abandoned" }
         else if (INTERRUPTED == "check" and s.effects > 0) { ...s, rec: "done" }
         else { ...s, rec: "pending", inMem: true } }

  action crash = all { s.crashesLeft > 0,
    s' = { ...s, trig: "idle", exec: "idle", inMem: false, crashesLeft: s.crashesLeft - 1 } }

  action step = any { claim, advanceFirst, thenDispatch, dispatchFirst, thenAdvance, sameCommit,
                      start, send, land, finish, takeOver, crash, s' = s }

  // 再没有任何进程能把事情往前推
  pure def settled(st: State): bool =
    st.advanced and st.trig == "idle" and st.exec == "idle" and st.sent == 0 and st.rec != "running"
      and not(st.rec == "pending" and (st.inMem or PENDING_SCANNED))

  /// 这一个计划时刻，对方最多做一次
  val atMostOnce = s.effects <= 1
  /// 这一个计划时刻，不会没人做
  val notLost = settled(s) implies s.effects >= 1

  val allRules = and { atMostOnce, notLost }
}

// 两台机器，一个计划时刻；认领和运行的租期可以在持有者还活着时到期（它只是慢）。
module ScheduleOwnership {
  const ATOMIC_CLAIM: bool       // 认领是一步条件写，还是先查后改
  const UNIQUE_KEY: bool         // 运行记录按键唯一
  const RECHECK: str             // 推进和派发时核认领与版本："in_write" 写在条件里 | "separate" 先核、下一步再写 | "none"
  const VOID_PENDING: bool       // 改期时把还没开跑的旧记录作废
  const START_RECHECK: bool      // 开跑时（和占住记录同一步）核版本
  const VOID_RELEASES_KEY: bool  // 作废的记录是否让出键
  const FENCING: bool            // 写结果时比代次
  const EFFECT_IDEM: bool        // 对方按运行键去重
  const CLAIM_EXPIRIES: int
  const RUN_EXPIRIES: int
  const RESCHEDULES: int

  pure val MACHINES = Set("甲", "乙")

  type Local = { ph: str, ver: int, gen: int }
  type State = {
    ver: int,                   // 时刻表版本
    nextT: str,                 // 下一次时刻："due" 到点 | "advanced" 已推进 | "new" 改期后的新时刻 | "newDone" 新时刻也触发过
    owner: str, expired: bool, gen: int,
    local: str -> Local,
    rec: str, recVer: int,      // 运行记录
    records: int,               // 一共登记过几条
    runGen: int, runExpired: bool,
    active: str -> int,         // 每台机器正在执行时手里的代次，0 表示没在执行
    effects: int,
    claimExp: int, runExp: int, resched: int,
    newNextLost: bool, staleStart: bool, staleAccepted: bool,
  }
  var s: State

  action init = s' = {
    ver: 0, nextT: "due", owner: "none", expired: false, gen: 0,
    local: MACHINES.mapBy(_ => { ph: "idle", ver: 0, gen: 0 }),
    rec: "none", recVer: 0, records: 0, runGen: 0, runExpired: false,
    active: MACHINES.mapBy(_ => 0), effects: 0,
    claimExp: CLAIM_EXPIRIES, runExp: RUN_EXPIRIES, resched: RESCHEDULES,
    newNextLost: false, staleStart: false, staleAccepted: false,
  }

  pure def take(st: State, m: str): State =
    { ...st, owner: m, expired: false, gen: st.gen + 1,
      local: st.local.set(m, { ph: "held", ver: st.ver, gen: st.gen + 1 }) }
  pure def drop(st: State, m: str): State =
    { ...st, local: st.local.set(m, { ph: "idle", ver: 0, gen: 0 }) }
  pure def mine(st: State, m: str): bool =
    st.owner == m and st.local.get(m).gen == st.gen and st.local.get(m).ver == st.ver

  action claimRead(m: str): bool = all {
    s.local.get(m).ph == "idle", s.nextT == "due", s.owner == "none" or s.expired,
    s' = if (ATOMIC_CLAIM) take(s, m)
         else { ...s, local: s.local.set(m, { ph: "saw", ver: s.ver, gen: 0 }) },
  }
  action claimWrite(m: str): bool = all { s.local.get(m).ph == "saw", s' = take(s, m) }

  action recheck(m: str): bool = all {
    RECHECK == "separate", s.local.get(m).ph == "held",
    s' = if (mine(s, m)) { ...s, local: s.local.set(m, { ...s.local.get(m), ph: "checked" }) }
         else drop(s, m),
  }

  // 推进下一次时刻并登记运行记录（同一次提交）
  action fire(m: str): bool = all {
    s.local.get(m).ph == (if (RECHECK == "separate") "checked" else "held"),
    val l = s.local.get(m)
    val d = drop(s, m)
    s' = if (RECHECK == "in_write" and not(mine(s, m))) d
         else {
           val w = { ...d, owner: "none", nextT: "advanced",
                     newNextLost: s.newNextLost or s.nextT == "new" or s.nextT == "newDone" }
           if (UNIQUE_KEY and s.rec != "none") w
           else { ...w, rec: "pending", recVer: l.ver, records: s.records + 1 }
         },
  }

  // 改期：版本加一，下一次时刻按新时刻表重算
  action reschedule = all {
    s.resched > 0,
    s' = { ...s, resched: s.resched - 1, ver: s.ver + 1, nextT: "new",
           rec: if (VOID_PENDING and s.rec == "pending") "void" else s.rec },
  }

  // 新时刻到点。它属于同一个账期，算出的运行键和旧的一样
  action fireNew = all {
    s.nextT == "new",
    val free = s.rec == "none" or (s.rec == "void" and VOID_RELEASES_KEY)
    s' = if (free or not(UNIQUE_KEY))
           { ...s, nextT: "newDone", rec: "pending", recVer: s.ver, records: s.records + 1 }
         else { ...s, nextT: "newDone" },
  }

  action voidStale = all { START_RECHECK, s.rec == "pending", s.recVer < s.ver, s' = { ...s, rec: "void" } }

  action start(m: str): bool = all {
    s.rec == "pending", s.active.get(m) == 0, not(START_RECHECK) or s.recVer == s.ver,
    s' = { ...s, rec: "running", runGen: s.runGen + 1, active: s.active.set(m, s.runGen + 1),
           staleStart: s.staleStart or s.recVer < s.ver },
  }

  action expireClaim = all { s.owner != "none", s.claimExp > 0, not(s.expired),
    s' = { ...s, expired: true, claimExp: s.claimExp - 1 } }
  action expireRun = all { s.rec == "running", s.runExp > 0, not(s.runExpired),
    s' = { ...s, runExpired: true, runExp: s.runExp - 1 } }
  action takeOverRun(m: str): bool = all {
    s.rec == "running", s.runExpired, s.active.get(m) == 0,
    s' = { ...s, runExpired: false, runGen: s.runGen + 1, active: s.active.set(m, s.runGen + 1) },
  }

  action finish(m: str): bool = all {
    s.active.get(m) > 0,
    val current = s.active.get(m) == s.runGen
    s' = { ...s, active: s.active.set(m, 0),
           effects: if (EFFECT_IDEM and s.effects > 0) s.effects else s.effects + 1,
           rec: if (current or not(FENCING)) "done" else s.rec,
           staleAccepted: s.staleAccepted or (not(current) and not(FENCING)) },
  }

  action step = any {
    nondet m = MACHINES.oneOf()
    any { claimRead(m), claimWrite(m), recheck(m), fire(m), start(m), takeOverRun(m), finish(m) },
    reschedule, fireNew, voidStale, expireClaim, expireRun,
    s' = s,
  }

  val holders = MACHINES.filter(m => Set("held", "checked").contains(s.local.get(m).ph)).size()
  val settled = and {
    s.nextT == "advanced" or s.nextT == "newDone",
    s.rec != "pending" and s.rec != "running",
    MACHINES.forall(m => s.local.get(m).ph == "idle" and s.active.get(m) == 0),
  }

  /// R10：认领只有一台成功（租期没到期时）
  val singleClaimWinner = holders <= 1
  /// R10、R12：一个计划时刻只登记一条运行记录
  val dispatchOnce = s.records <= 1
  /// R8：改期以后，新的下一次时刻不被旧持有者盖掉
  val newNextKept = not(s.newNextLost)
  /// R8：旧版本的记录不会开跑
  val staleNeverStarts = not(s.staleStart)
  /// 改期不能把这个账期弄丢
  val periodRuns = settled implies s.effects >= 1
  /// R6：同一时刻只有一台在执行
  val noConcurrentRun = MACHINES.filter(m => s.active.get(m) > 0).size() <= 1
  /// R7：被接手的旧执行者写结果要被拒
  val staleResultRejected = not(s.staleAccepted)
  /// 对方只做一次
  val effectOnce = s.effects <= 1

  val allRules = and { singleClaimWinner, dispatchOnce, newNextKept, staleNeverStarts, periodRuns,
                       noConcurrentRun, staleResultRejected, effectOnce }
}

// 离散时间。第 i 个计划时刻是 i * PERIOD；时间一格一格走，先收在跑的，再扫描。
module ScheduleBacklog {
  const PERIOD: int
  const SCAN: int              // 扫描间隔
  const LAST: int              // 一共几个计划时刻
  const OUTAGE: int            // 开头停机几格
  const MISFIRE: str           // "coalesce" | "catch_up" | "skip"
  const JUDGE: str             // 一批到点的怎么判错过："oldest" 最早那个超了整批按错过办 | "each" 逐个判
  const THRESHOLD: int
  const CAP: int               // 补跑上限，0 表示不设
  const OVERLAP: str           // "skip" | "keep_one" | "queue" | "replace"
  const QCAP: int              // 队长上限，0 表示不设
  const DURATION: int
  const TIMEOUT: int           // 单次时限，0 表示不设
  const TOLERATE: int          // 容得下连续跳过几次
  const RUN_LEASE: int         // 运行租期且不续约；0 表示正常续约
  const CLAIMER_DIES: bool     // 认领的那台可能认领完就死
  const CLAIM_LEASE: int
  const NEXT_PERSISTED: bool   // 下一次时刻落盘
  const RECORD_DROPS: bool     // 丢掉的记不记
  const FENCING: bool          // 被顶掉的旧运行写入时比代次
  const DEADLINE: int          // 追平期限，0 表示没声明

  pure val RUNLEN = if (TIMEOUT > 0 and TIMEOUT < DURATION) TIMEOUT else DURATION
  pure val END = OUTAGE + LAST * PERIOD + LAST * RUNLEN + CLAIM_LEASE + SCAN

  type State = {
    now: int, phase: int, next: int, running: int, age: int, queue: int,
    ran: int, dropped: int, merged: int, skipped: int, replaced: int, zombies: int,
    claimUntil: int, died: bool, restarted: bool,
    maxBurst: int, consec: int, maxConsec: int,
    onTimeDropped: bool, doubleRun: bool, staleAccepted: bool,
  }
  var s: State

  action init = {
    nondet p = 0.to(SCAN - 1).oneOf()
    s' = { now: 0, phase: p, next: 1, running: 0, age: 0, queue: 0,
           ran: 0, dropped: 0, merged: 0, skipped: 0, replaced: 0, zombies: 0,
           claimUntil: 0, died: false, restarted: false,
           maxBurst: 0, consec: 0, maxConsec: 0,
           onTimeDropped: false, doubleRun: false, staleAccepted: false }
  }

  pure def progress(st: State): State =
    if (st.running == 0) st
    else if (st.running > 1) {
      val a = st.age + 1
      { ...st, running: st.running - 1, age: a, doubleRun: st.doubleRun or (RUN_LEASE > 0 and a >= RUN_LEASE) }
    } else {
      val e = { ...st, running: 0, age: 0, ran: st.ran + 1 }
      if (e.queue > 0) { ...e, queue: e.queue - 1, running: RUNLEN } else e
    }

  // 过重叠
  pure def overlap(st: State): State =
    if (st.running == 0 and st.queue == 0) { ...st, running: RUNLEN, age: 0, consec: 0 }
    else if (OVERLAP == "replace")
      { ...st, running: RUNLEN, age: 0, replaced: st.replaced + 1, zombies: st.zombies + 1 }
    else if ((OVERLAP == "keep_one" and st.queue == 0)
             or (OVERLAP == "queue" and (QCAP == 0 or st.queue < QCAP)))
      { ...st, queue: st.queue + 1 }
    else {
      val c = st.consec + 1
      { ...st, skipped: st.skipped + 1, consec: c, maxConsec: if (c > st.maxConsec) c else st.maxConsec }
    }

  // 处理一批到点的计划时刻：next 到 next+n-1
  pure def process(st: State, t: int, n: int): State = {
    val late = st.next.to(st.next + n - 1).filter(i => t - i * PERIOD > THRESHOLD).size()
    val batch = if (late == 0) 0 else if (JUDGE == "oldest") n else late
    val onTime = n - batch
    val runMissed =
      if (batch == 0) 0
      else if (MISFIRE == "coalesce") 1
      else if (MISFIRE == "skip") 0
      else if (CAP > 0 and batch > CAP) CAP
      else batch
    val gone = if (MISFIRE == "coalesce") 0 else batch - runMissed
    val total = runMissed + onTime
    val base = { ...st, next: st.next + n,
                 merged: st.merged + (if (MISFIRE == "coalesce" and batch > 0) batch - 1 else 0),
                 dropped: st.dropped + (if (RECORD_DROPS) gone else 0),
                 onTimeDropped: st.onTimeDropped or (MISFIRE == "skip" and batch > late),
                 maxBurst: if (total > st.maxBurst) total else st.maxBurst }
    range(0, total).foldl(base, (acc, _) => overlap(acc))
  }

  action tick = all {
    s.now < END,
    val t = s.now + 1
    val a = progress({ ...s, now: t })
    val scanning = t >= OUTAGE and t % SCAN == s.phase and t >= a.claimUntil
    // 下一次时刻只在内存时，重启后从当前时间重新算，中间的点没有人知道
    val b = if (scanning and not(NEXT_PERSISTED) and OUTAGE > 0 and not(a.restarted))
              { ...a, restarted: true, next: (t / PERIOD) + 1 }
            else a
    val top = if (t / PERIOD < LAST) t / PERIOD else LAST
    val n = top - b.next + 1
    if (not(scanning) or n <= 0) s' = b
    else if (CLAIMER_DIES and not(b.died))
      any {
        s' = { ...b, died: true, claimUntil: t + CLAIM_LEASE },
        s' = process(b, t, n),
      }
    else s' = process(b, t, n),
  }

  // 被顶掉的那次停不下来，晚些时候醒来写结果
  action zombieWrite = all { s.zombies > 0,
    s' = { ...s, zombies: s.zombies - 1, staleAccepted: s.staleAccepted or not(FENCING) } }

  action step = any { tick, zombieWrite, s' = s }

  val consumed = s.next - 1
  pure val burstBound =
    (if (MISFIRE == "catch_up") (if (CAP > 0) CAP else 2) else 1) + (if (JUDGE == "each") 1 else 0)

  /// R3、R10：走过的每个计划时刻都有去处（跑了、在排、记为丢掉/合并/跳过/顶掉）
  val allAccounted =
    s.ran + (if (s.running > 0) 1 else 0) + s.queue + s.dropped + s.merged + s.skipped + s.replaced == consumed
  /// 没晚过阈值的计划时刻，不会被当成错过丢掉
  val onTimeNotDropped = not(s.onTimeDropped)
  /// R5：一次扫描发出的数量受错过办法约束
  val burstBounded = s.maxBurst <= burstBound
  /// 没停过机就不该有任何点因错过被丢
  val healthyNotDropped = (OUTAGE == 0) implies s.dropped == 0
  /// 账期一个不能漏
  val noPeriodLost = s.dropped == 0 and s.skipped == 0 and s.replaced == 0
  /// R5 后半：逐次补出来的不会被重叠办法吃掉
  val catchUpNotThinned = (MISFIRE == "catch_up") implies (s.skipped == 0 and s.replaced == 0)
  /// R6：待跑的有上限
  val queueBounded = s.queue <= 2
  /// 顶掉旧的也得有一次能做完
  val notStarved = not(s.replaced >= 3 and s.ran == 0)
  /// 连续跳过次数在业务容得下的范围内
  val skipsWithinTolerance = s.maxConsec <= TOLERATE
  /// 活着的执行者不会被别人接手
  val noLiveTakeover = not(s.doubleRun)
  /// R7：被顶掉的旧运行晚到的写入被拒
  val replacedWriteRejected = not(s.staleAccepted)
  /// 积压在声明的期限内追平
  val caughtUpInTime = (DEADLINE > 0 and s.now >= OUTAGE + DEADLINE) implies s.queue == 0

  val allRules = and { allAccounted, onTimeNotDropped, burstBounded, healthyNotDropped, noPeriodLost,
                       catchUpNotThinned, queueBounded, notStarved, skipsWithinTolerance, noLiveTakeover,
                       replacedWriteRejected, caughtUpInTime }
}

// 固定间隔：下一次要到这一次结束才算得出。
module ScheduleRearm {
  const REARM_ALL_EXITS: bool      // 超时、放弃、接手收拾这些出口也算下一次
  const REARM_CHECKS_STOPPED: bool // 算下一次时看任务是否已停
  const STOP_WAITS: bool           // 停任务等在跑的结束才返回

  type State = { enabled: bool, armed: bool, running: bool, stopReturned: bool, fires: int }
  var s: State

  action init = s' = { enabled: true, armed: true, running: false, stopReturned: false, fires: 2 }

  action fire = all { s.armed, s.fires > 0, s' = { ...s, armed: false, running: true, fires: s.fires - 1 } }
  pure def arm(st: State): bool = not(REARM_CHECKS_STOPPED) or st.enabled
  action finishOk = all { s.running, s' = { ...s, running: false, armed: arm(s) } }
  action finishOtherwise = all { s.running, s' = { ...s, running: false, armed: REARM_ALL_EXITS and arm(s) } }
  action stop = all { s.enabled,
    s' = { ...s, enabled: false, armed: false, stopReturned: not(STOP_WAITS) } }
  action stopDone = all { not(s.enabled), not(s.running), s' = { ...s, stopReturned: true } }

  action step = any { fire, finishOk, finishOtherwise, stop, stopDone, s' = s }

  /// 启用着的任务，要么排着下一次，要么正在跑
  val neverStalls = s.enabled implies (s.armed or s.running)
  /// R9：停了的任务不会又给自己排上
  val stoppedStays = not(s.enabled) implies not(s.armed)
  /// R9：停任务返回时，没有还在跑的
  val stopMeansDone = s.stopReturned implies not(s.running)

  val allRules = and { neverStalls, stoppedStays, stopMeansDone }
}

// 好的：运行记录和推进同一次提交、待开跑的别人认领、重跑、对方按运行键去重。
module S57_same_commit_ok {
  import ScheduleDurability(ORDER = "same_commit", KEY = "planned", KEY_HIT = "resume", PENDING_SCANNED = true,
    INTERRUPTED = "rerun", CHECK_CONCLUSIVE = false, EFFECT_IDEM = true, CRASHES = 2).*
}

// 好的：先派发后推进，待开跑的记录扫得到，对方按键去重。
module S57_dispatch_first_ok {
  import ScheduleDurability(ORDER = "dispatch_first", KEY = "planned", KEY_HIT = "resume", PENDING_SCANNED =
    true, INTERRUPTED = "rerun", CHECK_CONCLUSIVE = false, EFFECT_IDEM = true, CRASHES = 2).*
}

// 宁可漏：先推进、放弃不重跑。不会多做；少做一次是声明过的代价。
module S57_advance_first_abandon {
  import ScheduleDurability(ORDER = "advance_first", KEY = "planned", KEY_HIT = "resume", PENDING_SCANNED =
    false, INTERRUPTED = "abandon", CHECK_CONCLUSIVE = false, EFFECT_IDEM = false, CRASHES = 2).*
}

// 坏的：宁可漏却配 RERUN，对方又不去重。
module S57_advance_first_rerun {
  import ScheduleDurability(ORDER = "advance_first", KEY = "planned", KEY_HIT = "resume", PENDING_SCANNED =
    true, INTERRUPTED = "rerun", CHECK_CONCLUSIVE = false, EFFECT_IDEM = false, CRASHES = 2).*
}

// 坏的：宁可漏配 CHECK，但发出去还在路上的请求查不到，查完又发一遍。
module S57_advance_first_check_inflight {
  import ScheduleDurability(ORDER = "advance_first", KEY = "planned", KEY_HIT = "resume", PENDING_SCANNED =
    true, INTERRUPTED = "check", CHECK_CONCLUSIVE = false, EFFECT_IDEM = false, CRASHES = 2).*
}

// 好的：查到的是定论（在路上的请求有了结果才下结论）。
module S57_advance_first_check_conclusive {
  import ScheduleDurability(ORDER = "advance_first", KEY = "planned", KEY_HIT = "resume", PENDING_SCANNED =
    true, INTERRUPTED = "check", CHECK_CONCLUSIVE = true, EFFECT_IDEM = false, CRASHES = 2).*
}

// 坏的：运行键里用了当前时间，再派一次就是一个新键。
module S57_dispatch_first_fresh_key {
  import ScheduleDurability(ORDER = "dispatch_first", KEY = "fresh", KEY_HIT = "resume", PENDING_SCANNED = true,
    INTERRUPTED = "rerun", CHECK_CONCLUSIVE = false, EFFECT_IDEM = true, CRASHES = 2).*
}

// 坏的：撞键就当派过了，而上一次交给的执行者已经跟着进程没了。
module S57_dispatch_first_hit_means_done {
  import ScheduleDurability(ORDER = "dispatch_first", KEY = "planned", KEY_HIT = "drop", PENDING_SCANNED =
    false, INTERRUPTED = "rerun", CHECK_CONCLUSIVE = false, EFFECT_IDEM = true, CRASHES = 2).*
}

// 坏的：撞键会接着交，但推进完了、还没开跑时进程没了，待开跑的记录没人扫。
module S57_dispatch_first_memory_handoff {
  import ScheduleDurability(ORDER = "dispatch_first", KEY = "planned", KEY_HIT = "resume", PENDING_SCANNED =
    false, INTERRUPTED = "rerun", CHECK_CONCLUSIVE = false, EFFECT_IDEM = true, CRASHES = 2).*
}

// 坏的：宁可重不能漏，却配 ABANDON。
module S57_dispatch_first_abandon {
  import ScheduleDurability(ORDER = "dispatch_first", KEY = "planned", KEY_HIT = "resume", PENDING_SCANNED =
    true, INTERRUPTED = "abandon", CHECK_CONCLUSIVE = false, EFFECT_IDEM = true, CRASHES = 2).*
}

// 坏的：SAME_COMMIT 的前提不满足，待开跑的记录别人认领不到。
module S57_same_commit_not_scanned {
  import ScheduleDurability(ORDER = "same_commit", KEY = "planned", KEY_HIT = "resume", PENDING_SCANNED = false,
    INTERRUPTED = "rerun", CHECK_CONCLUSIVE = false, EFFECT_IDEM = true, CRASHES = 2).*
}

// 坏的：以为 SAME_COMMIT 就能不多不少，重跑时对方不去重。
module S57_same_commit_not_idem {
  import ScheduleDurability(ORDER = "same_commit", KEY = "planned", KEY_HIT = "resume", PENDING_SCANNED = true,
    INTERRUPTED = "rerun", CHECK_CONCLUSIVE = false, EFFECT_IDEM = false, CRASHES = 2).*
}

// 好的：两台机器、一步认领。
module S57_two_machines_ok {
  import ScheduleOwnership(ATOMIC_CLAIM = true, UNIQUE_KEY = true, RECHECK = "in_write", VOID_PENDING = true,
    START_RECHECK = true, VOID_RELEASES_KEY = true, FENCING = true, EFFECT_IDEM = true, CLAIM_EXPIRIES = 0,
    RUN_EXPIRIES = 0, RESCHEDULES = 0).*
}

// 好的：改期和认领租期到期交错；核对写进条件，作废的记录让出键。
module S57_reschedule_ok {
  import ScheduleOwnership(ATOMIC_CLAIM = true, UNIQUE_KEY = true, RECHECK = "in_write", VOID_PENDING = true,
    START_RECHECK = true, VOID_RELEASES_KEY = true, FENCING = true, EFFECT_IDEM = true, CLAIM_EXPIRIES = 1,
    RUN_EXPIRIES = 0, RESCHEDULES = 1).*
}

// 坏的：认领先查后改。两台都以为认到了；运行记录键唯一，所以还只有一条。
module S57_check_then_claim {
  import ScheduleOwnership(ATOMIC_CLAIM = false, UNIQUE_KEY = true, RECHECK = "in_write", VOID_PENDING = true,
    START_RECHECK = true, VOID_RELEASES_KEY = true, FENCING = true, EFFECT_IDEM = true, CLAIM_EXPIRIES = 0,
    RUN_EXPIRIES = 0, RESCHEDULES = 0).*
}

// 坏的：先查后改，记录又不按键唯一，两台都派、都跑。
module S57_check_then_claim_no_key {
  import ScheduleOwnership(ATOMIC_CLAIM = false, UNIQUE_KEY = false, RECHECK = "none", VOID_PENDING = true,
    START_RECHECK = true, VOID_RELEASES_KEY = true, FENCING = true, EFFECT_IDEM = true, CLAIM_EXPIRIES = 0,
    RUN_EXPIRIES = 0, RESCHEDULES = 0).*
}

// 坏的：同上，对方也不去重，实际做了两次。
module S57_check_then_claim_no_key_no_idem {
  import ScheduleOwnership(ATOMIC_CLAIM = false, UNIQUE_KEY = false, RECHECK = "none", VOID_PENDING = true,
    START_RECHECK = true, VOID_RELEASES_KEY = true, FENCING = true, EFFECT_IDEM = false, CLAIM_EXPIRIES = 0,
    RUN_EXPIRIES = 0, RESCHEDULES = 0).*
}

// 好的：认领租期到了、原持有者只是慢；核认领写在更新条件里，单靠它就挡住第二次派发。
module S57_claim_expired_in_write {
  import ScheduleOwnership(ATOMIC_CLAIM = true, UNIQUE_KEY = false, RECHECK = "in_write", VOID_PENDING = true,
    START_RECHECK = true, VOID_RELEASES_KEY = true, FENCING = true, EFFECT_IDEM = true, CLAIM_EXPIRIES = 1,
    RUN_EXPIRIES = 0, RESCHEDULES = 0).*
}

// 坏的：先核一次、下一步再写，中间租期到了被别人认走。
module S57_claim_expired_check_then_write {
  import ScheduleOwnership(ATOMIC_CLAIM = true, UNIQUE_KEY = false, RECHECK = "separate", VOID_PENDING = true,
    START_RECHECK = true, VOID_RELEASES_KEY = true, FENCING = true, EFFECT_IDEM = true, CLAIM_EXPIRIES = 1,
    RUN_EXPIRIES = 0, RESCHEDULES = 0).*
}

// 坏的：核完版本、还没写时改了时间表，旧持有者把新的下一次时刻盖掉。开跑前那一核挡得住旧记录，挡不住这个。
module S57_reschedule_check_then_write {
  import ScheduleOwnership(ATOMIC_CLAIM = true, UNIQUE_KEY = true, RECHECK = "separate", VOID_PENDING = true,
    START_RECHECK = true, VOID_RELEASES_KEY = true, FENCING = true, EFFECT_IDEM = true, CLAIM_EXPIRIES = 0,
    RUN_EXPIRIES = 0, RESCHEDULES = 1).*
}

// 坏的：派发前不核、改期不作废旧记录、开跑前也不核。
module S57_reschedule_no_recheck {
  import ScheduleOwnership(ATOMIC_CLAIM = true, UNIQUE_KEY = true, RECHECK = "none", VOID_PENDING = false,
    START_RECHECK = false, VOID_RELEASES_KEY = true, FENCING = true, EFFECT_IDEM = true, CLAIM_EXPIRIES = 0,
    RUN_EXPIRIES = 0, RESCHEDULES = 1).*
}

// 坏的：改期作废了旧记录，但它还占着这个账期的键，新时刻到点撞键，这个账期再没人做。
module S57_reschedule_void_keeps_key {
  import ScheduleOwnership(ATOMIC_CLAIM = true, UNIQUE_KEY = true, RECHECK = "in_write", VOID_PENDING = true,
    START_RECHECK = true, VOID_RELEASES_KEY = false, FENCING = true, EFFECT_IDEM = true, CLAIM_EXPIRIES = 0,
    RUN_EXPIRIES = 0, RESCHEDULES = 1).*
}

// 坏的：运行被接手后，旧的醒来照样写得进去。
module S57_run_takeover_no_fencing {
  import ScheduleOwnership(ATOMIC_CLAIM = true, UNIQUE_KEY = true, RECHECK = "in_write", VOID_PENDING = true,
    START_RECHECK = true, VOID_RELEASES_KEY = true, FENCING = false, EFFECT_IDEM = true, CLAIM_EXPIRIES = 0,
    RUN_EXPIRIES = 1, RESCHEDULES = 0).*
}

// 比代次：旧的写不进去，但两台确实同时在跑。
module S57_run_takeover_fenced {
  import ScheduleOwnership(ATOMIC_CLAIM = true, UNIQUE_KEY = true, RECHECK = "in_write", VOID_PENDING = true,
    START_RECHECK = true, VOID_RELEASES_KEY = true, FENCING = true, EFFECT_IDEM = true, CLAIM_EXPIRIES = 0,
    RUN_EXPIRIES = 1, RESCHEDULES = 0).*
}

// 坏的：只靠代次，对外的调用还是做了两次。
module S57_run_takeover_fenced_no_idem {
  import ScheduleOwnership(ATOMIC_CLAIM = true, UNIQUE_KEY = true, RECHECK = "in_write", VOID_PENDING = true,
    START_RECHECK = true, VOID_RELEASES_KEY = true, FENCING = true, EFFECT_IDEM = false, CLAIM_EXPIRIES = 0,
    RUN_EXPIRIES = 1, RESCHEDULES = 0).*
}

// 好的：不停机，做得比周期快。
module S57_healthy_ok {
  import ScheduleBacklog(PERIOD = 2, SCAN = 1, LAST = 4, OUTAGE = 0, MISFIRE = "coalesce", JUDGE = "each",
    THRESHOLD = 1, CAP = 2, OVERLAP = "queue", QCAP = 2, DURATION = 1, TIMEOUT = 0, TOLERATE = 1, RUN_LEASE = 0,
    CLAIMER_DIES = false, CLAIM_LEASE = 0, NEXT_PERSISTED = true, RECORD_DROPS = true, FENCING = true, DEADLINE
    = 0).*
}

// 停机跨过 4 个点：错过的 3 个合并成一次，没晚过阈值的那个照常。
module S57_outage_coalesce_ok {
  import ScheduleBacklog(PERIOD = 2, SCAN = 1, LAST = 4, OUTAGE = 9, MISFIRE = "coalesce", JUDGE = "each",
    THRESHOLD = 1, CAP = 2, OVERLAP = "queue", QCAP = 2, DURATION = 1, TIMEOUT = 0, TOLERATE = 1, RUN_LEASE = 0,
    CLAIMER_DIES = false, CLAIM_LEASE = 0, NEXT_PERSISTED = true, RECORD_DROPS = true, FENCING = true, DEADLINE
    = 0).*
}

// 停机跨过 4 个点：丢掉，有记录。
module S57_outage_skip {
  import ScheduleBacklog(PERIOD = 2, SCAN = 1, LAST = 4, OUTAGE = 9, MISFIRE = "skip", JUDGE = "each", THRESHOLD
    = 1, CAP = 2, OVERLAP = "queue", QCAP = 2, DURATION = 1, TIMEOUT = 0, TOLERATE = 1, RUN_LEASE = 0,
    CLAIMER_DIES = false, CLAIM_LEASE = 0, NEXT_PERSISTED = true, RECORD_DROPS = true, FENCING = true, DEADLINE
    = 0).*
}

// 停机错过 3 个点、补跑上限 2：丢最早的 1 个。账期一个不能漏时这就是漏账。
module S57_outage_catchup_capped {
  import ScheduleBacklog(PERIOD = 2, SCAN = 1, LAST = 4, OUTAGE = 9, MISFIRE = "catch_up", JUDGE = "each",
    THRESHOLD = 1, CAP = 2, OVERLAP = "queue", QCAP = 2, DURATION = 1, TIMEOUT = 0, TOLERATE = 1, RUN_LEASE = 0,
    CLAIMER_DIES = false, CLAIM_LEASE = 0, NEXT_PERSISTED = true, RECORD_DROPS = true, FENCING = true, DEADLINE
    = 0).*
}

// 好的：上限和队长都盖住停机会漏的个数。
module S57_outage_catchup_enough {
  import ScheduleBacklog(PERIOD = 2, SCAN = 1, LAST = 4, OUTAGE = 9, MISFIRE = "catch_up", JUDGE = "each",
    THRESHOLD = 1, CAP = 4, OVERLAP = "queue", QCAP = 4, DURATION = 1, TIMEOUT = 0, TOLERATE = 1, RUN_LEASE = 0,
    CLAIMER_DIES = false, CLAIM_LEASE = 0, NEXT_PERSISTED = true, RECORD_DROPS = true, FENCING = true, DEADLINE
    = 0).*
}

// 坏的：逐次补不设上限。
module S57_outage_catchup_uncapped {
  import ScheduleBacklog(PERIOD = 2, SCAN = 1, LAST = 4, OUTAGE = 9, MISFIRE = "catch_up", JUDGE = "each",
    THRESHOLD = 1, CAP = 0, OVERLAP = "queue", QCAP = 0, DURATION = 1, TIMEOUT = 0, TOLERATE = 1, RUN_LEASE = 0,
    CLAIMER_DIES = false, CLAIM_LEASE = 0, NEXT_PERSISTED = true, RECORD_DROPS = true, FENCING = true, DEADLINE
    = 0).*
}

// 坏的：丢掉的不记。
module S57_outage_silent_drop {
  import ScheduleBacklog(PERIOD = 2, SCAN = 1, LAST = 4, OUTAGE = 9, MISFIRE = "skip", JUDGE = "each", THRESHOLD
    = 1, CAP = 2, OVERLAP = "queue", QCAP = 2, DURATION = 1, TIMEOUT = 0, TOLERATE = 1, RUN_LEASE = 0,
    CLAIMER_DIES = false, CLAIM_LEASE = 0, NEXT_PERSISTED = true, RECORD_DROPS = false, FENCING = true, DEADLINE
    = 0).*
}

// 坏的：下一次时刻只在内存，重启后漏了几次没人知道。
module S57_next_in_memory {
  import ScheduleBacklog(PERIOD = 2, SCAN = 1, LAST = 4, OUTAGE = 9, MISFIRE = "coalesce", JUDGE = "each",
    THRESHOLD = 1, CAP = 2, OVERLAP = "queue", QCAP = 2, DURATION = 1, TIMEOUT = 0, TOLERATE = 1, RUN_LEASE = 0,
    CLAIMER_DIES = false, CLAIM_LEASE = 0, NEXT_PERSISTED = false, RECORD_DROPS = true, FENCING = true, DEADLINE
    = 0).*
}

// 坏的：按最早那个判整批错过，SKIP 把正好到点的那个也丢了。
module S57_judge_oldest_skip {
  import ScheduleBacklog(PERIOD = 2, SCAN = 1, LAST = 4, OUTAGE = 8, MISFIRE = "skip", JUDGE = "oldest",
    THRESHOLD = 1, CAP = 2, OVERLAP = "queue", QCAP = 2, DURATION = 1, TIMEOUT = 0, TOLERATE = 1, RUN_LEASE = 0,
    CLAIMER_DIES = false, CLAIM_LEASE = 0, NEXT_PERSISTED = true, RECORD_DROPS = true, FENCING = true, DEADLINE
    = 0).*
}

// 坏的：错过阈值大于周期，停机回来几个点都不算错过，逐个发出去。
module S57_threshold_over_period {
  import ScheduleBacklog(PERIOD = 2, SCAN = 1, LAST = 4, OUTAGE = 9, MISFIRE = "skip", JUDGE = "each", THRESHOLD
    = 10, CAP = 2, OVERLAP = "queue", QCAP = 2, DURATION = 1, TIMEOUT = 0, TOLERATE = 1, RUN_LEASE = 0,
    CLAIMER_DIES = false, CLAIM_LEASE = 0, NEXT_PERSISTED = true, RECORD_DROPS = true, FENCING = true, DEADLINE
    = 0).*
}

// 坏的：阈值小于扫描间隔，机器好好的也判错过。
module S57_threshold_under_scan {
  import ScheduleBacklog(PERIOD = 8, SCAN = 4, LAST = 2, OUTAGE = 0, MISFIRE = "skip", JUDGE = "each", THRESHOLD
    = 1, CAP = 2, OVERLAP = "queue", QCAP = 2, DURATION = 1, TIMEOUT = 0, TOLERATE = 1, RUN_LEASE = 0,
    CLAIMER_DIES = false, CLAIM_LEASE = 0, NEXT_PERSISTED = true, RECORD_DROPS = true, FENCING = true, DEADLINE
    = 0).*
}

// 好的：阈值大于认领租期加扫描间隔，接手照常做。
module S57_takeover_ok {
  import ScheduleBacklog(PERIOD = 8, SCAN = 2, LAST = 2, OUTAGE = 0, MISFIRE = "skip", JUDGE = "each", THRESHOLD
    = 6, CAP = 2, OVERLAP = "queue", QCAP = 2, DURATION = 1, TIMEOUT = 0, TOLERATE = 1, RUN_LEASE = 0,
    CLAIMER_DIES = true, CLAIM_LEASE = 3, NEXT_PERSISTED = true, RECORD_DROPS = true, FENCING = true, DEADLINE =
    0).*
}

// 坏的：认领的那台死了，别人认走时已超过阈值，丢掉。
module S57_takeover_judged_missed {
  import ScheduleBacklog(PERIOD = 8, SCAN = 2, LAST = 2, OUTAGE = 0, MISFIRE = "skip", JUDGE = "each", THRESHOLD
    = 3, CAP = 2, OVERLAP = "queue", QCAP = 2, DURATION = 1, TIMEOUT = 0, TOLERATE = 1, RUN_LEASE = 0,
    CLAIMER_DIES = true, CLAIM_LEASE = 3, NEXT_PERSISTED = true, RECORD_DROPS = true, FENCING = true, DEADLINE =
    0).*
}

// 好的：做得比周期长，跳过，连续跳过 1 次。
module S57_overlap_skip_ok {
  import ScheduleBacklog(PERIOD = 2, SCAN = 1, LAST = 5, OUTAGE = 0, MISFIRE = "coalesce", JUDGE = "each",
    THRESHOLD = 1, CAP = 2, OVERLAP = "skip", QCAP = 2, DURATION = 3, TIMEOUT = 0, TOLERATE = 1, RUN_LEASE = 0,
    CLAIMER_DIES = false, CLAIM_LEASE = 0, NEXT_PERSISTED = true, RECORD_DROPS = true, FENCING = true, DEADLINE
    = 0).*
}

// 坏的：卡死的一次要过三个周期才被时限切掉。
module S57_overlap_skip_long_timeout {
  import ScheduleBacklog(PERIOD = 2, SCAN = 1, LAST = 5, OUTAGE = 0, MISFIRE = "coalesce", JUDGE = "each",
    THRESHOLD = 1, CAP = 2, OVERLAP = "skip", QCAP = 2, DURATION = 20, TIMEOUT = 7, TOLERATE = 1, RUN_LEASE = 0,
    CLAIMER_DIES = false, CLAIM_LEASE = 0, NEXT_PERSISTED = true, RECORD_DROPS = true, FENCING = true, DEADLINE
    = 0).*
}

// 只留一个：待跑的不会多。
module S57_overlap_keep_one {
  import ScheduleBacklog(PERIOD = 2, SCAN = 1, LAST = 6, OUTAGE = 0, MISFIRE = "coalesce", JUDGE = "each",
    THRESHOLD = 1, CAP = 2, OVERLAP = "keep_one", QCAP = 2, DURATION = 5, TIMEOUT = 0, TOLERATE = 1, RUN_LEASE =
    0, CLAIMER_DIES = false, CLAIM_LEASE = 0, NEXT_PERSISTED = true, RECORD_DROPS = true, FENCING = true,
    DEADLINE = 0).*
}

// 坏的：做得比周期长、队长不设限。
module S57_overlap_queue_unbounded {
  import ScheduleBacklog(PERIOD = 2, SCAN = 1, LAST = 6, OUTAGE = 0, MISFIRE = "coalesce", JUDGE = "each",
    THRESHOLD = 1, CAP = 2, OVERLAP = "queue", QCAP = 0, DURATION = 5, TIMEOUT = 0, TOLERATE = 1, RUN_LEASE = 0,
    CLAIMER_DIES = false, CLAIM_LEASE = 0, NEXT_PERSISTED = true, RECORD_DROPS = true, FENCING = true, DEADLINE
    = 0).*
}

// 坏的：顶掉旧的，而每次都做得比周期长，前面几次没有一次做得完。
module S57_overlap_replace {
  import ScheduleBacklog(PERIOD = 2, SCAN = 1, LAST = 5, OUTAGE = 0, MISFIRE = "coalesce", JUDGE = "each",
    THRESHOLD = 1, CAP = 2, OVERLAP = "replace", QCAP = 2, DURATION = 3, TIMEOUT = 0, TOLERATE = 1, RUN_LEASE =
    0, CLAIMER_DIES = false, CLAIM_LEASE = 0, NEXT_PERSISTED = true, RECORD_DROPS = true, FENCING = true,
    DEADLINE = 0).*
}

// 坏的：顶掉的旧运行停不下来，晚到的写入没人拒。
module S57_overlap_replace_no_fencing {
  import ScheduleBacklog(PERIOD = 2, SCAN = 1, LAST = 5, OUTAGE = 0, MISFIRE = "coalesce", JUDGE = "each",
    THRESHOLD = 1, CAP = 2, OVERLAP = "replace", QCAP = 2, DURATION = 3, TIMEOUT = 0, TOLERATE = 1, RUN_LEASE =
    0, CLAIMER_DIES = false, CLAIM_LEASE = 0, NEXT_PERSISTED = true, RECORD_DROPS = true, FENCING = false,
    DEADLINE = 0).*
}

// 坏的：逐次补配 SKIP，补出来的第二个被当成撞车丢掉。
module S57_catchup_with_skip {
  import ScheduleBacklog(PERIOD = 2, SCAN = 1, LAST = 4, OUTAGE = 9, MISFIRE = "catch_up", JUDGE = "each",
    THRESHOLD = 1, CAP = 2, OVERLAP = "skip", QCAP = 2, DURATION = 1, TIMEOUT = 0, TOLERATE = 1, RUN_LEASE = 0,
    CLAIMER_DIES = false, CLAIM_LEASE = 0, NEXT_PERSISTED = true, RECORD_DROPS = true, FENCING = true, DEADLINE
    = 0).*
}

// 坏的：逐次补配 KEEP_ONE。
module S57_catchup_with_keep_one {
  import ScheduleBacklog(PERIOD = 2, SCAN = 1, LAST = 4, OUTAGE = 9, MISFIRE = "catch_up", JUDGE = "each",
    THRESHOLD = 1, CAP = 3, OVERLAP = "keep_one", QCAP = 2, DURATION = 1, TIMEOUT = 0, TOLERATE = 1, RUN_LEASE =
    0, CLAIMER_DIES = false, CLAIM_LEASE = 0, NEXT_PERSISTED = true, RECORD_DROPS = true, FENCING = true,
    DEADLINE = 0).*
}

// 坏的：逐次补配 REPLACE，前一个补跑刚开始就被后一个顶掉。
module S57_catchup_with_replace {
  import ScheduleBacklog(PERIOD = 2, SCAN = 1, LAST = 4, OUTAGE = 9, MISFIRE = "catch_up", JUDGE = "each",
    THRESHOLD = 1, CAP = 2, OVERLAP = "replace", QCAP = 2, DURATION = 1, TIMEOUT = 0, TOLERATE = 1, RUN_LEASE =
    0, CLAIMER_DIES = false, CLAIM_LEASE = 0, NEXT_PERSISTED = true, RECORD_DROPS = true, FENCING = true,
    DEADLINE = 0).*
}

// 坏的：队长小于补跑上限。
module S57_catchup_queue_short {
  import ScheduleBacklog(PERIOD = 2, SCAN = 1, LAST = 4, OUTAGE = 9, MISFIRE = "catch_up", JUDGE = "each",
    THRESHOLD = 1, CAP = 4, OVERLAP = "queue", QCAP = 1, DURATION = 1, TIMEOUT = 0, TOLERATE = 1, RUN_LEASE = 0,
    CLAIMER_DIES = false, CLAIM_LEASE = 0, NEXT_PERSISTED = true, RECORD_DROPS = true, FENCING = true, DEADLINE
    = 0).*
}

// 好的：补跑 3 个，3 × 2 ≤ 12 ×（1 − 2/4）。
module S57_catchup_in_time {
  import ScheduleBacklog(PERIOD = 4, SCAN = 1, LAST = 8, OUTAGE = 17, MISFIRE = "catch_up", JUDGE = "each",
    THRESHOLD = 1, CAP = 3, OVERLAP = "queue", QCAP = 0, DURATION = 2, TIMEOUT = 0, TOLERATE = 1, RUN_LEASE = 0,
    CLAIMER_DIES = false, CLAIM_LEASE = 0, NEXT_PERSISTED = true, RECORD_DROPS = true, FENCING = true, DEADLINE
    = 12).*
}

// 坏的：追平期限短于补跑要连着跑的时间。
module S57_catchup_too_slow {
  import ScheduleBacklog(PERIOD = 4, SCAN = 1, LAST = 8, OUTAGE = 17, MISFIRE = "catch_up", JUDGE = "each",
    THRESHOLD = 1, CAP = 3, OVERLAP = "queue", QCAP = 0, DURATION = 2, TIMEOUT = 0, TOLERATE = 1, RUN_LEASE = 0,
    CLAIMER_DIES = false, CLAIM_LEASE = 0, NEXT_PERSISTED = true, RECORD_DROPS = true, FENCING = true, DEADLINE
    = 3).*
}

// 坏的：运行租期不续约又短于耗时，活着就被接手。
module S57_run_lease_short {
  import ScheduleBacklog(PERIOD = 8, SCAN = 1, LAST = 2, OUTAGE = 0, MISFIRE = "coalesce", JUDGE = "each",
    THRESHOLD = 1, CAP = 2, OVERLAP = "queue", QCAP = 2, DURATION = 3, TIMEOUT = 0, TOLERATE = 1, RUN_LEASE = 2,
    CLAIMER_DIES = false, CLAIM_LEASE = 0, NEXT_PERSISTED = true, RECORD_DROPS = true, FENCING = true, DEADLINE
    = 0).*
}

// 好的：不续约但租期长过耗时。
module S57_run_lease_long {
  import ScheduleBacklog(PERIOD = 8, SCAN = 1, LAST = 2, OUTAGE = 0, MISFIRE = "coalesce", JUDGE = "each",
    THRESHOLD = 1, CAP = 2, OVERLAP = "queue", QCAP = 2, DURATION = 3, TIMEOUT = 0, TOLERATE = 1, RUN_LEASE = 4,
    CLAIMER_DIES = false, CLAIM_LEASE = 0, NEXT_PERSISTED = true, RECORD_DROPS = true, FENCING = true, DEADLINE
    = 0).*
}

// 好的：每个出口都算下一次，停了就不再排，停任务等在跑的结束。
module S57_rearm_ok {
  import ScheduleRearm(REARM_ALL_EXITS = true, REARM_CHECKS_STOPPED = true, STOP_WAITS = true).*
}

// 坏的：只有正常做完才算下一次。
module S57_rearm_missing_exit {
  import ScheduleRearm(REARM_ALL_EXITS = false, REARM_CHECKS_STOPPED = true, STOP_WAITS = true).*
}

// 坏的：在跑的那次做完又给停掉的任务排上。
module S57_rearm_after_stop {
  import ScheduleRearm(REARM_ALL_EXITS = true, REARM_CHECKS_STOPPED = false, STOP_WAITS = true).*
}

// 坏的：停任务不等在跑的结束就返回。
module S57_stop_no_wait {
  import ScheduleRearm(REARM_ALL_EXITS = true, REARM_CHECKS_STOPPED = true, STOP_WAITS = false).*
}

// ───────────── 检查清单：check.py 读这些行，逐条跑并和预期比对 ─────────────
// S18 请求对象与完成回调
// @check S18_db_marker wellFormed ok static
// @check S18_db_marker exactlyOnce ok
// @check S18_memory_marker_crash wellFormed ok static
// @check S18_memory_marker_crash exactlyOnce violation
// @check S18_missing_callback wellFormed violation static
// @check S18_missing_callback exactlyOnce ok
// @check S18_db_marker resultNotLost ok
// @check S18_memory_marker_crash resultNotLost ok
// @check S18_check_then_set_race exactlyOnce violation
// @check S18_check_then_set_race resultNotLost ok
// @check S18_mark_then_process_crash exactlyOnce ok
// @check S18_mark_then_process_crash resultNotLost violation
// @check S18_process_then_mark_crash exactlyOnce violation
// @check S18_process_then_mark_crash resultNotLost ok
// S19 边界兑现
// @check S19_ok allRules ok
// @check S19_ledger_reuse_bug committedGetNotifiedAtEnd violation
// @check S19_ledger_reuse_bug rollbackDiscard ok
// @check S19_memory_only_crash committedGetNotifiedAtEnd violation
// @check S19_memory_only_crash rollbackDiscard ok
// @check S19_no_discard_on_rollback committedGetNotifiedAtEnd ok
// @check S19_no_discard_on_rollback rollbackDiscard violation
// S21 事件位与单消费者
// @check S21_ok allRules ok
// @check S21_clear_after_process syncEventuallyFresh violation
// @check S21_clear_after_process singleRunner ok
// @check S21_no_guard syncEventuallyFresh ok
// @check S21_no_guard singleRunner violation
// S57 按时刻表触发
// @check S57_same_commit_ok allRules ok
// @check S57_dispatch_first_ok allRules ok
// @check S57_advance_first_abandon atMostOnce ok
// @check S57_advance_first_abandon notLost violation
// @check S57_advance_first_rerun atMostOnce violation
// @check S57_advance_first_check_inflight atMostOnce violation
// @check S57_advance_first_check_conclusive atMostOnce ok
// @check S57_dispatch_first_fresh_key atMostOnce violation
// @check S57_dispatch_first_hit_means_done notLost violation
// @check S57_dispatch_first_memory_handoff notLost violation
// @check S57_dispatch_first_abandon notLost violation
// @check S57_same_commit_not_scanned notLost violation
// @check S57_same_commit_not_idem atMostOnce violation
// @check S57_two_machines_ok allRules ok
// @check S57_reschedule_ok newNextKept ok
// @check S57_reschedule_ok staleNeverStarts ok
// @check S57_reschedule_ok periodRuns ok
// @check S57_reschedule_ok effectOnce ok
// @check S57_check_then_claim singleClaimWinner violation
// @check S57_check_then_claim dispatchOnce ok
// @check S57_check_then_claim_no_key dispatchOnce violation
// @check S57_check_then_claim_no_key effectOnce ok
// @check S57_check_then_claim_no_key_no_idem effectOnce violation
// @check S57_claim_expired_in_write dispatchOnce ok
// @check S57_claim_expired_check_then_write dispatchOnce violation
// @check S57_reschedule_check_then_write newNextKept violation
// @check S57_reschedule_check_then_write staleNeverStarts ok
// @check S57_reschedule_no_recheck staleNeverStarts violation
// @check S57_reschedule_void_keeps_key periodRuns violation
// @check S57_run_takeover_no_fencing staleResultRejected violation
// @check S57_run_takeover_fenced staleResultRejected ok
// @check S57_run_takeover_fenced noConcurrentRun violation
// @check S57_run_takeover_fenced effectOnce ok
// @check S57_run_takeover_fenced_no_idem effectOnce violation
// @check S57_healthy_ok allRules ok
// @check S57_outage_coalesce_ok allAccounted ok
// @check S57_outage_coalesce_ok burstBounded ok
// @check S57_outage_coalesce_ok noPeriodLost ok
// @check S57_outage_skip allAccounted ok
// @check S57_outage_skip burstBounded ok
// @check S57_outage_skip noPeriodLost violation
// @check S57_outage_skip onTimeNotDropped ok
// @check S57_outage_catchup_capped burstBounded ok
// @check S57_outage_catchup_capped catchUpNotThinned ok
// @check S57_outage_catchup_capped noPeriodLost violation
// @check S57_outage_catchup_enough noPeriodLost ok
// @check S57_outage_catchup_enough catchUpNotThinned ok
// @check S57_outage_catchup_enough allAccounted ok
// @check S57_outage_catchup_uncapped burstBounded violation
// @check S57_outage_catchup_uncapped queueBounded violation
// @check S57_outage_silent_drop allAccounted violation
// @check S57_next_in_memory allAccounted violation
// @check S57_judge_oldest_skip onTimeNotDropped violation
// @check S57_threshold_over_period burstBounded violation
// @check S57_threshold_under_scan healthyNotDropped violation
// @check S57_takeover_ok healthyNotDropped ok
// @check S57_takeover_judged_missed healthyNotDropped violation
// @check S57_overlap_skip_ok skipsWithinTolerance ok
// @check S57_overlap_skip_ok queueBounded ok
// @check S57_overlap_skip_ok allAccounted ok
// @check S57_overlap_skip_long_timeout skipsWithinTolerance violation
// @check S57_overlap_keep_one queueBounded ok
// @check S57_overlap_keep_one allAccounted ok
// @check S57_overlap_queue_unbounded queueBounded violation
// @check S57_overlap_replace notStarved violation
// @check S57_overlap_replace replacedWriteRejected ok
// @check S57_overlap_replace_no_fencing replacedWriteRejected violation
// @check S57_catchup_with_skip catchUpNotThinned violation
// @check S57_catchup_with_keep_one catchUpNotThinned violation
// @check S57_catchup_with_replace catchUpNotThinned violation
// @check S57_catchup_queue_short catchUpNotThinned violation
// @check S57_catchup_in_time caughtUpInTime ok
// @check S57_catchup_too_slow caughtUpInTime violation
// @check S57_run_lease_short noLiveTakeover violation
// @check S57_run_lease_long noLiveTakeover ok
// @check S57_rearm_ok allRules ok
// @check S57_rearm_missing_exit neverStalls violation
// @check S57_rearm_after_stop stoppedStays violation
// @check S57_stop_no_wait stopMeansDone violation
