// -*- mode: Bluespec; -*-
// 构形 X13「限额与流控」的形式化描述。三个变体各一个模块：
//   HierarchicalCharge      S26 层级配额记账（用量逐层记到顶，任何一层超了就拒）
//   WatermarkBackpressure    S27 双水位背压（高水位停，低水位放）
//   ConstraintAggregation    S25 约束聚合（多方各提要求，取最严的）
//
// 这份文件和任何编程语言、框架、存储都无关。它只说三件事：
//   1. 业务要填什么（树结构、水位线、各方的要求）；
//   2. 框架按什么固定流程走；
//   3. 无论落地选择怎么定，哪些话必须一直成立（见各模块「规则」一节）。
//
// 三个变体里都把一次支付系统试做踩过的坑当成「落地时要定的事」显式建了模：
//   S26：查和记是不是一步（并发超卖）、多级记账失败后的回退遇到进程崩溃、
//        预占之后忘了确认或释放、同一笔业务重复预占/释放要不要去重。
//   S27：生产者是否真的服从「停」的信号、消费者是否记得在排空后叫醒生产者。
//   S25：撤回要求后要不要重新聚合、重新聚合是不是一步做完（否则会暴露一个比
//        任何一方都松的中间值）。
//
// 怎么跑见同目录 README.md。

// ═════════════════════════════════════════════════════════════════════════════
// 变体 S26：层级配额记账
//
// 额度按层级划分（这里用两层：叶子、根）。每用一笔，从自己一路记到最上层，
// 任何一层超限就整笔拒绝并把已经记上的下级退回；归还时原路减回。
// ═════════════════════════════════════════════════════════════════════════════

module HierarchicalCharge {

  // ───────────── 业务填的（扩展点） ─────────────

  // 这次要记账的业务单号集合（比如两笔并发的下单）
  const BIZ: Set[str]
  // 叶子一级、根一级的硬上限
  const HARD_LEAF: int
  const HARD_ROOT: int
  // 每笔业务占用的额度，统一按这个数
  const AMOUNT: int

  // ───────────── 落地时要定的事 ─────────────

  // 「推进到哪一步」这份账本放哪，进程崩溃时受影响的程度不同：
  //   "memory"      全放内存：崩溃后连「已经记过账」这件事都忘了（但用量数字本身也一起清零）
  //   "ledger-only" 用量数字落盘，但「预占/回退走到第几步了」只在内存：崩溃后用量还在，
  //                 但没人记得要继续回退或要去催确认，等于永久占着
  //   "full"        都落盘：崩溃后可以照着记录接着走完回退
  const STORAGE: str

  // 查「还够不够」和真正记账，是不是同一步做完。
  // 假：分两步（先查后记），两个请求都查到「还有空位」、再各自记账，会一起超限。
  const ATOMIC_CHECK_AND_CHARGE: bool

  // 同一笔业务重复预占、重复释放，要不要按业务单号去重（幂等）。
  const DEDUP: bool

  // 预占之后一直没人确认也没人释放，要不要有个期限由框架自动收回。
  const RECONCILE: bool
  const RECONCILE_DEADLINE: int

  // 崩溃、时间推进各自的预算（有界，穷举用）
  const CRASHES: int
  const TICKS: int

  // ───────────── 状态 ─────────────

  // 一笔业务当前走到哪一步
  type Intent = Idle | Reserved | Releasing | Released | Confirmed

  type BizRec = {
    intent: Intent,
    leafCount: int,       // 这笔业务记在叶子上的用量（正常只会是 0 或 AMOUNT）
    rootCount: int,       // 记在根上的用量
    age: int,             // 从预占起过了几个时间片，没确认也没释放时用来判断是否该收回
    releaseTarget: Intent,// 回退走完之后要落到哪个状态：Idle（当初被拒绝）或 Released（主动释放/被收回）
    checked: bool,        // 已经查过「还够不够」，等着真正记账（只有非原子模式才用）
    everConfirmed: bool,  // 观察用：这笔业务是不是真的确认过。一旦确认，视为外面已经发生了
                           // 不可逆的事（钱已经花出去），不随账本选择丢失，只用来做检查
  }

  type State = {
    biz: (str -> BizRec),
    crashesLeft: int,
    ticksLeft: int,
  }

  var s: State

  // ───────────── 小工具 ─────────────

  pure def sumLeaf(biz: (str -> BizRec)): int =
    BIZ.fold(0, (acc, b) => acc + biz.get(b).leafCount)
  pure def sumRoot(biz: (str -> BizRec)): int =
    BIZ.fold(0, (acc, b) => acc + biz.get(b).rootCount)
  pure def sumLeafExcl(biz: (str -> BizRec), who: str): int =
    BIZ.exclude(Set(who)).fold(0, (acc, b) => acc + biz.get(b).leafCount)
  pure def sumRootExcl(biz: (str -> BizRec), who: str): int =
    BIZ.exclude(Set(who)).fold(0, (acc, b) => acc + biz.get(b).rootCount)

  // ───────────── 框架：固定的流程 ─────────────

  action init = s' = {
    biz: BIZ.mapBy(b => { intent: Idle, leafCount: 0, rootCount: 0, age: 0,
                           releaseTarget: Idle, checked: false, everConfirmed: false }),
    crashesLeft: CRASHES,
    ticksLeft: TICKS,
  }

  // 查「还够不够」：只有非原子模式才有这一步，而且查到的结果只在当时成立——
  // 真正记账在下一步，中间状态可能已经变了。
  pure def enabledCheck(st: State, biz: str): bool = {
    val r = st.biz.get(biz)
    not(ATOMIC_CHECK_AND_CHARGE) and r.intent == Idle and not(r.checked) and
      sumLeafExcl(st.biz, biz) + AMOUNT <= HARD_LEAF and
      sumRootExcl(st.biz, biz) + AMOUNT <= HARD_ROOT
  }
  pure def doCheck(st: State, biz: str): State =
    { ...st, biz: st.biz.set(biz, { ...st.biz.get(biz), checked: true }) }

  // 真正记账：原子模式下，查和记是同一步，重新核对一遍；非原子模式下，
  // 只认「刚才查过」这件事，不再核对，这正是超卖的来源。
  pure def enabledCommit(st: State, biz: str): bool = {
    val r = st.biz.get(biz)
    (ATOMIC_CHECK_AND_CHARGE and r.intent == Idle) or
    (not(ATOMIC_CHECK_AND_CHARGE) and r.checked) or
    (not(DEDUP) and r.intent == Reserved)     // 不去重：同一笔业务被重复提交，照样再记一次
  }
  pure def doCommit(st: State, biz: str): State = {
    val r = st.biz.get(biz)
    val leafOk = if (ATOMIC_CHECK_AND_CHARGE) sumLeafExcl(st.biz, biz) + AMOUNT <= HARD_LEAF else true
    val rootOk = if (ATOMIC_CHECK_AND_CHARGE) sumRootExcl(st.biz, biz) + AMOUNT <= HARD_ROOT else true
    val newRec =
      if (not(leafOk))
        { ...r, checked: false }   // 叶子这一级就超了：整笔拒绝，什么都不记
      else if (rootOk)
        { ...r, intent: Reserved, leafCount: r.leafCount + AMOUNT,
          rootCount: r.rootCount + AMOUNT, checked: false, age: 0 }
      else
        // 叶子记上了，根超了：这一笔要被拒绝，但叶子已经记的账要退回去
        { ...r, intent: Releasing, leafCount: r.leafCount + AMOUNT, releaseTarget: Idle, checked: false }
    { ...st, biz: st.biz.set(biz, newRec) }
  }

  // 回退分两步：先退根、再退叶子，顺序固定。两步之间可能被进程崩溃打断。
  pure def enabledUndoRoot(st: State, biz: str): bool =
    st.biz.get(biz).intent == Releasing and st.biz.get(biz).rootCount > 0
  pure def doUndoRoot(st: State, biz: str): State = {
    val r = st.biz.get(biz)
    { ...st, biz: st.biz.set(biz, { ...r, rootCount: r.rootCount - AMOUNT }) }
  }
  pure def enabledUndoLeaf(st: State, biz: str): bool = {
    val r = st.biz.get(biz)
    r.intent == Releasing and r.rootCount == 0 and r.leafCount > 0
  }
  pure def doUndoLeaf(st: State, biz: str): State = {
    val r = st.biz.get(biz)
    { ...st, biz: st.biz.set(biz, { ...r, leafCount: r.leafCount - AMOUNT, intent: r.releaseTarget }) }
  }

  // 确认：这一笔业务的钱真花出去了，从此是不可逆的事实
  pure def enabledConfirm(st: State, biz: str): bool = st.biz.get(biz).intent == Reserved
  pure def doConfirm(st: State, biz: str): State = {
    val r = st.biz.get(biz)
    { ...st, biz: st.biz.set(biz, { ...r, intent: Confirmed, everConfirmed: true }) }
  }

  // 主动释放：业务决定不往下走了，开始归还（走和回退一样的两步）
  pure def enabledRelease(st: State, biz: str): bool = st.biz.get(biz).intent == Reserved
  pure def doRelease(st: State, biz: str): State = {
    val r = st.biz.get(biz)
    { ...st, biz: st.biz.set(biz, { ...r, intent: Releasing, releaseTarget: Released }) }
  }

  // 不去重时，同一笔业务被重复释放：已经 Released 了还能再被调一次，直接多减一次
  pure def enabledDoubleRelease(st: State, biz: str): bool =
    not(DEDUP) and st.biz.get(biz).intent == Released
  pure def doDoubleRelease(st: State, biz: str): State = {
    val r = st.biz.get(biz)
    { ...st, biz: st.biz.set(biz, { ...r, leafCount: r.leafCount - AMOUNT, rootCount: r.rootCount - AMOUNT }) }
  }

  // 时间推进一格：所有还在预占中的业务各自的「等了多久」加一；
  // 框架的对账是每一格都会跑的例行检查（不是靠运气被调用到的一个独立动作），
  // 一旦等的时间到了期限，有对账机制就立刻收回，没有就只是继续等下去。
  pure def doTick(st: State): State = {
    val newBiz = BIZ.mapBy(b => {
      val r = st.biz.get(b)
      if (r.intent != Reserved) r
      else {
        val aged = { ...r, age: r.age + 1 }
        if (RECONCILE and aged.age >= RECONCILE_DEADLINE)
          { ...aged, intent: Releasing, releaseTarget: Released }
        else aged
      }
    })
    { ...st, biz: newBiz, ticksLeft: st.ticksLeft - 1 }
  }

  // 进程崩溃：三种落地方式，账本受影响的范围不同
  pure def crashMemory(biz: (str -> BizRec)): (str -> BizRec) =
    BIZ.mapBy(b => { intent: Idle, leafCount: 0, rootCount: 0, age: 0,
                      releaseTarget: Idle, checked: false, everConfirmed: biz.get(b).everConfirmed })
  pure def crashLedgerOnly(biz: (str -> BizRec)): (str -> BizRec) =
    BIZ.mapBy(b => { ...biz.get(b), intent: Idle, age: 0, releaseTarget: Idle, checked: false })
  pure def crashFull(biz: (str -> BizRec)): (str -> BizRec) = biz

  action checkStep = { nondet biz = BIZ.oneOf(); all { enabledCheck(s, biz), s' = doCheck(s, biz) } }
  action commitStep = { nondet biz = BIZ.oneOf(); all { enabledCommit(s, biz), s' = doCommit(s, biz) } }
  action undoRootStep = { nondet biz = BIZ.oneOf(); all { enabledUndoRoot(s, biz), s' = doUndoRoot(s, biz) } }
  action undoLeafStep = { nondet biz = BIZ.oneOf(); all { enabledUndoLeaf(s, biz), s' = doUndoLeaf(s, biz) } }
  action confirmStep = { nondet biz = BIZ.oneOf(); all { enabledConfirm(s, biz), s' = doConfirm(s, biz) } }
  action releaseStep = { nondet biz = BIZ.oneOf(); all { enabledRelease(s, biz), s' = doRelease(s, biz) } }
  action doubleReleaseStep = { nondet biz = BIZ.oneOf(); all { enabledDoubleRelease(s, biz), s' = doDoubleRelease(s, biz) } }
  action tickStep = all { s.ticksLeft > 0, s' = doTick(s) }
  action crashStep = all {
    s.crashesLeft > 0,
    s' = { ...s, crashesLeft: s.crashesLeft - 1,
           biz: if (STORAGE == "memory") crashMemory(s.biz)
                else if (STORAGE == "ledger-only") crashLedgerOnly(s.biz)
                else crashFull(s.biz) },
  }

  action step = any {
    checkStep, commitStep, undoRootStep, undoLeafStep, confirmStep,
    releaseStep, doubleReleaseStep, tickStep, crashStep,
    all { s' = s },
  }

  // ───────────── 规则：必须一直成立的话 ─────────────

  /// 规则一、二：任何时候，叶子、根的总用量都不超过各自的硬上限。
  /// 对应 S26 第 2 步「从叶到根逐级试记」、第 3 步「越限即退」。
  val noOverLeafLimit = sumLeaf(s.biz) <= HARD_LEAF
  val noOverRootLimit = sumRoot(s.biz) <= HARD_ROOT

  /// 规则三：同一笔业务的记账只能是 0 或 AMOUNT，不会被重复预占、重复释放
  /// 记成两份或记成负的。对应 S26 的「记账与归还由同一个所有者、按同样的粒度成对完成」。
  val noDoubleApply = BIZ.forall(b => {
    val r = s.biz.get(b)
    (r.leafCount == 0 or r.leafCount == AMOUNT) and (r.rootCount == 0 or r.rootCount == AMOUNT)
  })

  /// 规则四：只要哪笔业务还占着额度（叶子或根的用量大于零），账本上就一定
  /// 记得它还没完事（intent 不是 Idle）。崩溃后账本「只丢进度、不丢用量」
  /// 时，这条会被推翻：额度占着，但框架已经忘了是谁占的、要不要收回。
  val ledgerMatchesIntent = BIZ.forall(b => {
    val r = s.biz.get(b)
    (r.leafCount > 0 or r.rootCount > 0) implies r.intent != Idle
  })

  /// 规则五：一笔业务一旦真正确认过（钱已经花出去，不可逆），它的用量就必须
  /// 一直留在账上，不会因为进程重启就凭空消失。
  val confirmedStaysCharged = BIZ.forall(b => {
    val r = s.biz.get(b)
    r.everConfirmed implies (r.leafCount > 0 and r.rootCount > 0)
  })

  /// 规则六：预占着不确认也不释放，不能永远占下去——如果没有对账机制，
  /// 等的时间可以一直增长；有对账机制，等到期限就会被收回。
  val reclaimedInTime = BIZ.forall(b => {
    val r = s.biz.get(b)
    r.intent == Reserved implies r.age < RECONCILE_DEADLINE
  })

  val allRules = and {
    noOverLeafLimit, noOverRootLimit, noDoubleApply,
    ledgerMatchesIntent, confirmedStaysCharged, reclaimedInTime,
  }
}

// ───────────── 几个具体的业务场景：商户、门店两级额度 ─────────────

module HcBiz {
  pure val twoOrders = Set("订单A", "订单B")
  pure val oneOrder = Set("订单A")
}

// 好的：查和记是同一步，去重，账本全落盘，有对账。
module S26_ok {
  import HcBiz.*
  import HierarchicalCharge(BIZ = twoOrders, HARD_LEAF = 2, HARD_ROOT = 2, AMOUNT = 1,
    STORAGE = "full", ATOMIC_CHECK_AND_CHARGE = true, DEDUP = true,
    RECONCILE = true, RECONCILE_DEADLINE = 1, CRASHES = 1, TICKS = 3).*
}
// 坏的：查和记分两步，两笔并发请求都查到「还有一个名额」，结果一起超限。
module S26_race {
  import HcBiz.*
  import HierarchicalCharge(BIZ = twoOrders, HARD_LEAF = 1, HARD_ROOT = 1, AMOUNT = 1,
    STORAGE = "full", ATOMIC_CHECK_AND_CHARGE = false, DEDUP = true,
    RECONCILE = true, RECONCILE_DEADLINE = 1, CRASHES = 0, TICKS = 2).*
}
// 坏的：不去重，同一笔业务的重试会被当成新的一次，重复预占、重复释放。
module S26_no_dedup {
  import HcBiz.*
  import HierarchicalCharge(BIZ = oneOrder, HARD_LEAF = 3, HARD_ROOT = 3, AMOUNT = 1,
    STORAGE = "full", ATOMIC_CHECK_AND_CHARGE = true, DEDUP = false,
    RECONCILE = true, RECONCILE_DEADLINE = 1, CRASHES = 0, TICKS = 2).*
}
// 坏的：只有用量落盘，推进到第几步没有落盘。根那一级超限触发回退，
// 叶子那一级还没退完进程就没了，框架重启后把这笔业务当成「没这回事」，
// 额度却一直占着，没人知道要收回。
module S26_ledger_only_crash {
  import HcBiz.*
  import HierarchicalCharge(BIZ = twoOrders, HARD_LEAF = 2, HARD_ROOT = 1, AMOUNT = 1,
    STORAGE = "ledger-only", ATOMIC_CHECK_AND_CHARGE = true, DEDUP = true,
    RECONCILE = true, RECONCILE_DEADLINE = 1, CRASHES = 1, TICKS = 2).*
}
// 好的对照：同样会触发回退、同样可能崩溃，但账本连「走到第几步」都落盘，
// 重启后能接着把回退做完。
module S26_full_storage_crash {
  import HcBiz.*
  import HierarchicalCharge(BIZ = twoOrders, HARD_LEAF = 2, HARD_ROOT = 1, AMOUNT = 1,
    STORAGE = "full", ATOMIC_CHECK_AND_CHARGE = true, DEDUP = true,
    RECONCILE = true, RECONCILE_DEADLINE = 1, CRASHES = 1, TICKS = 2).*
}
// 坏的：用量本身也只放内存。进程一崩溃，连「已经确认过」这件事都忘了——
// 钱已经花出去，账本却说没花。
module S26_memory_crash {
  import HcBiz.*
  import HierarchicalCharge(BIZ = twoOrders, HARD_LEAF = 2, HARD_ROOT = 2, AMOUNT = 1,
    STORAGE = "memory", ATOMIC_CHECK_AND_CHARGE = true, DEDUP = true,
    RECONCILE = true, RECONCILE_DEADLINE = 1, CRASHES = 1, TICKS = 2).*
}
// 坏的：没有对账机制，预占了既不确认也不释放，额度可以一直占着不收回。
module S26_no_reconcile {
  import HcBiz.*
  import HierarchicalCharge(BIZ = twoOrders, HARD_LEAF = 2, HARD_ROOT = 2, AMOUNT = 1,
    STORAGE = "full", ATOMIC_CHECK_AND_CHARGE = true, DEDUP = true,
    RECONCILE = false, RECONCILE_DEADLINE = 1, CRASHES = 0, TICKS = 3).*
}


// ═════════════════════════════════════════════════════════════════════════════
// 变体 S27：双水位背压
//
// 一个共享的缓冲区（这里用「积压量」表示），没有「谁」、不记账。积压到高水位
// 就让生产者停；要降到低水位才放行，停线和放线不是同一条，避免来回抖动。
// ═════════════════════════════════════════════════════════════════════════════

module WatermarkBackpressure {

  // ───────────── 业务填的（扩展点） ─────────────

  // 缓冲区的容量上限（物理极限，不等于高水位）
  const CAPACITY: int
  // 高水位：积压到这里就该停；低水位：降到这里才放
  const HIGH: int
  const LOW: int

  // ───────────── 落地时要定的事 ─────────────

  // 生产者是不是真的服从「停」的信号。假代表调用方不理会，硬塞。
  const ENFORCE_STOP: bool
  // 消费者排空之后，是不是真的去叫醒被停的生产者。假代表漏了这一步。
  const CONSUMER_WAKES_PRODUCER: bool
  // 框架是不是真的会在积压到高水位时发出停的信号（框架自己少做一步的情形）。
  const FRAMEWORK_DETECTS_HIGH: bool

  // ───────────── 状态 ─────────────

  type State = {
    backlog: int,
    producerStopped: bool,
  }

  var s: State

  // 业务填的表自己合不合规，启动时就能查：两条水位必须有序，且不超过容量。
  pure val wellFormed = and {
    0 <= LOW, LOW < HIGH, HIGH <= CAPACITY,
  }

  // ───────────── 框架：固定的流程 ─────────────

  action init = s' = { backlog: 0, producerStopped: false }

  // 生产者提交一件。框架是否放行看 ENFORCE_STOP；放行之后积压加一，
  // 并立刻看一眼是不是到了高水位（框架这一步可能被跳过，见 FRAMEWORK_DETECTS_HIGH）。
  action produce = all {
    s.backlog < CAPACITY,
    not(s.producerStopped) or not(ENFORCE_STOP),
    val newBacklog = s.backlog + 1
    val stopped = if (FRAMEWORK_DETECTS_HIGH and newBacklog >= HIGH) true else s.producerStopped
    s' = { backlog: newBacklog, producerStopped: stopped },
  }

  // 消费者处理掉一件。降到低水位以下时，按落地选择决定要不要叫醒生产者。
  action consume = all {
    s.backlog > 0,
    val newBacklog = s.backlog - 1
    val resumed = if (newBacklog <= LOW and CONSUMER_WAKES_PRODUCER) false else s.producerStopped
    s' = { backlog: newBacklog, producerStopped: resumed },
  }

  action step = any { produce, consume, all { s' = s } }

  // ───────────── 规则：必须一直成立的话 ─────────────

  /// 规则一：积压不会超过高水位太多——一旦到了高水位就该停，不该再往上冲。
  /// 对应 S27「生产者在最低水位之前被停」一类的停线约束；这里被推翻时，
  /// 就是生产者不理会「停」的信号、框架也没有在入口拦住它。
  val respectsHighWatermark = s.backlog <= HIGH

  /// 规则二：积压降到低水位以下时，被停的生产者一定已经放行，不会永远停着。
  /// 对应 S27「消费者完成后唤醒生产者，生产者不轮询」。
  val wakesAtLow = (s.backlog <= LOW) implies not(s.producerStopped)

  /// 规则三：积压到了高水位，框架一定已经发出「停」的信号。
  /// 对应 S27「跌破低水位先唤醒后台」一类的「框架必须真的检测水位」。
  val stopsAtHigh = (s.backlog >= HIGH) implies s.producerStopped

  val allRules = and { respectsHighWatermark, wakesAtLow, stopsAtHigh }
}

// ───────────── 几个具体的业务场景：推送消息积压 ─────────────

// 好的：生产者服从停的信号，消费者记得叫醒，框架真的检测高水位。
module S27_ok {
  import WatermarkBackpressure(CAPACITY = 6, HIGH = 4, LOW = 2,
    ENFORCE_STOP = true, CONSUMER_WAKES_PRODUCER = true, FRAMEWORK_DETECTS_HIGH = true).*
}
// 坏的：高水位和低水位设成一样，没有间隔，水位线本身就不合规。
module S27_bad_watermarks {
  import WatermarkBackpressure(CAPACITY = 6, HIGH = 4, LOW = 4,
    ENFORCE_STOP = true, CONSUMER_WAKES_PRODUCER = true, FRAMEWORK_DETECTS_HIGH = true).*
}
// 坏的：生产者不理会「停」的信号，直接硬塞，积压冲过高水位。
module S27_ignore_stop {
  import WatermarkBackpressure(CAPACITY = 6, HIGH = 4, LOW = 2,
    ENFORCE_STOP = false, CONSUMER_WAKES_PRODUCER = true, FRAMEWORK_DETECTS_HIGH = true).*
}
// 坏的：消费者排空了，但忘了叫醒生产者，生产者永远停着。
module S27_forget_wake {
  import WatermarkBackpressure(CAPACITY = 6, HIGH = 4, LOW = 2,
    ENFORCE_STOP = true, CONSUMER_WAKES_PRODUCER = false, FRAMEWORK_DETECTS_HIGH = true).*
}
// 坏的：框架自己没做「检测高水位、发出停信号」这一步。
module S27_framework_skips {
  import WatermarkBackpressure(CAPACITY = 6, HIGH = 4, LOW = 2,
    ENFORCE_STOP = true, CONSUMER_WAKES_PRODUCER = true, FRAMEWORK_DETECTS_HIGH = false).*
}

// ═════════════════════════════════════════════════════════════════════════════
// 变体 S25：约束聚合
//
// 多方各自对同一个量提出要求（这里只做「取最严 = 取最小」），引擎保存全部
// 有效请求，合出一个生效值；谁撤回要求，引擎就重新聚合。
// ═════════════════════════════════════════════════════════════════════════════

module ConstraintAggregation {

  // ───────────── 业务填的（扩展点） ─────────────

  // 对同一个量提要求的各方（比如风控、客户）
  const PARTIES: Set[str]
  // 没有任何一方提要求时的生效值（无约束值）
  const DEFAULT: int
  // 每一方这次可能提出的请求值，只是为了把状态空间限定住
  const VALUES: Set[int]

  // ───────────── 落地时要定的事 ─────────────

  // 撤回要求之后，是不是真的会触发重新聚合。假代表停在旧的生效值上不再更新。
  const RECOMPUTE_ON_WITHDRAW: bool
  // 撤回要求和重新聚合是不是同一步做完。假代表分两步：先把生效值清回默认值，
  // 下一步再按剩下的请求重新算——中间会暴露一个比任何一方都松的值。
  const ATOMIC_RECOMPUTE: bool

  // ───────────── 状态 ─────────────

  type State = {
    active: Set[str],       // 当前还有效的请求方
    requests: (str -> int), // 各方登记过的请求值（不在 active 里的值不算数）
    effective: int,         // 当前生效值
    recomputing: bool,      // 正在重新聚合的中途（只有非原子模式才会用到）
  }

  var s: State

  // 聚合方式固定为取最小（取最严）：在所有仍然有效的请求里，取最小的一个；
  // 没有任何有效请求时用默认值。
  pure def aggMin(active: Set[str], requests: (str -> int)): int =
    active.fold(DEFAULT, (acc, p) => if (requests.get(p) < acc) requests.get(p) else acc)

  // ───────────── 框架：固定的流程 ─────────────

  action init = s' = {
    active: Set(),
    requests: PARTIES.mapBy(p => DEFAULT),
    effective: DEFAULT,
    recomputing: false,
  }

  // 一方登记或修改自己的请求：这一步总是原子的，改完立刻按最新情况重新聚合。
  pure def doSetRequest(st: State, party: str, value: int): State = {
    val newActive = st.active.union(Set(party))
    val newRequests = st.requests.set(party, value)
    { ...st, active: newActive, requests: newRequests, effective: aggMin(newActive, newRequests) }
  }
  action setRequest = {
    nondet party = PARTIES.oneOf()
    nondet value = VALUES.oneOf()
    all { not(s.recomputing), s' = doSetRequest(s, party, value) }
  }

  // 一方撤回自己的请求。
  pure def doBeginWithdraw(st: State, party: str): State = {
    val newActive = st.active.exclude(Set(party))
    if (not(RECOMPUTE_ON_WITHDRAW))
      // 落地时没接「撤回要重新聚合」这一步：生效值停在旧的上面，不再更新
      { ...st, active: newActive }
    else if (ATOMIC_RECOMPUTE)
      // 撤回和重新聚合是同一步：不会暴露中间值
      { ...st, active: newActive, effective: aggMin(newActive, st.requests) }
    else
      // 分两步：先把生效值清回默认值（这一刻如果比别的在场请求都松，就是一个错误的中间态）
      { ...st, active: newActive, effective: DEFAULT, recomputing: true }
  }
  action withdraw = {
    nondet party = PARTIES.oneOf()
    all { party.in(s.active), not(s.recomputing), s' = doBeginWithdraw(s, party) }
  }

  // 非原子模式下，第二步才真正按剩下的请求重新聚合。
  action finishWithdraw = all {
    s.recomputing,
    s' = { ...s, effective: aggMin(s.active, s.requests), recomputing: false },
  }

  action step = any { setRequest, withdraw, finishWithdraw, all { s' = s } }

  // ───────────── 规则：必须一直成立的话 ─────────────

  /// 规则一：生效值永远不会比任何一个还在场的请求更松。
  /// 对应 S25「取最严」：这是必须一直守住的下限，不允许任何时刻（哪怕是
  /// 重新聚合的中途）出现一个比谁的要求都宽松的生效值。
  val neverLooserThanAnyRequest = s.active.forall(p => s.effective <= s.requests.get(p))

  /// 规则二：生效值随时都等于「当前在场请求取最严」的结果，不多不少。
  /// 对应 S25「谁撤回要求，框架就重新聚合」：撤回之后停在旧值上不动，
  /// 或者重新聚合分两步暴露中间值，都会让这条被推翻。
  val recomputesExactly = s.effective == aggMin(s.active, s.requests)

  /// 规则三：没有任何一方提要求时，生效值必须是声明好的默认值，不是碰巧
  /// 停在某个旧值上。对应 S25「没有请求时的无约束值显式声明」。
  val defaultWhenEmpty = (s.active == Set()) implies (s.effective == DEFAULT)

  val allRules = and { neverLooserThanAnyRequest, recomputesExactly, defaultWhenEmpty }
}

// ───────────── 几个具体的业务场景：提现限额由风控、客户两方共同限制 ─────────────

// 好的：撤回就重新聚合，而且是一步做完。
module S25_ok {
  import ConstraintAggregation(PARTIES = Set("风控", "客户"), DEFAULT = 5, VALUES = Set(1, 2, 3),
    RECOMPUTE_ON_WITHDRAW = true, ATOMIC_RECOMPUTE = true).*
}
// 坏的：撤回和重新聚合分两步，中途会暴露一个比谁的要求都松的生效值。
module S25_nonatomic_withdraw {
  import ConstraintAggregation(PARTIES = Set("风控", "客户"), DEFAULT = 5, VALUES = Set(1, 2, 3),
    RECOMPUTE_ON_WITHDRAW = true, ATOMIC_RECOMPUTE = false).*
}
// 坏的：撤回之后根本没有重新聚合这一步，生效值停在旧的最严值上，
// 即便所有人都撤回了也不会回到默认值。
module S25_stuck_on_withdraw {
  import ConstraintAggregation(PARTIES = Set("风控", "客户"), DEFAULT = 5, VALUES = Set(1, 2, 3),
    RECOMPUTE_ON_WITHDRAW = false, ATOMIC_RECOMPUTE = true).*
}

// ───────────── 检查清单：check.py 读这些行，逐条跑并和预期比对 ─────────────
// S26 层级配额记账
// @check S26_ok allRules ok
// @check S26_race noOverLeafLimit violation
// @check S26_race noOverRootLimit violation
// @check S26_no_dedup noDoubleApply violation
// @check S26_ledger_only_crash ledgerMatchesIntent violation
// @check S26_full_storage_crash allRules ok
// @check S26_memory_crash confirmedStaysCharged violation
// @check S26_no_reconcile reclaimedInTime violation
// S27 双水位背压
// @check S27_ok allRules ok
// @check S27_bad_watermarks wellFormed violation static
// @check S27_ignore_stop respectsHighWatermark violation
// @check S27_forget_wake wakesAtLow violation
// @check S27_framework_skips stopsAtHigh violation
// S25 约束聚合
// @check S25_ok allRules ok
// @check S25_nonatomic_withdraw neverLooserThanAnyRequest violation
// @check S25_nonatomic_withdraw recomputesExactly violation
// @check S25_stuck_on_withdraw recomputesExactly violation
// @check S25_stuck_on_withdraw defaultWhenEmpty violation
