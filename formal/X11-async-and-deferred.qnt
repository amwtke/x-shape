// -*- mode: Bluespec; -*-
// 构形 X11「异步与延后」的形式化描述。三个变体各一个模块：
//   RequestCompletion   S18 请求对象与完成回调（交给别人做，做完要有回音，结果只认一次）
//   SettleAtBoundary    S19 边界兑现（自己稍后做，等流程走到固定的安全点）
//   EventBitsSingleConsumer S21 事件位与单消费者（交给专门的工人串行做，重复的触发自动合并）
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
