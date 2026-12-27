// -*- mode: Bluespec; -*-
// 构形 X13「限额与流控」的形式化描述。七个变体，各有自己的模块：
//   HierarchicalCharge      S26 层级配额记账（用量逐层记到顶，任何一层超了就拒）
//   WatermarkBackpressure    S27 双水位背压（高水位停，低水位放）
//   ConstraintAggregation    S25 约束聚合（多方各提要求，取最严的）
//   RateLimitByKey           S47 按键限速（额度随时间自己补回来）
//   ConcurrencyPermits       S48 并发名额（同时最多几个，做完归还）
//   HardCap                  S49 硬上限（单次操作边做边数，超了整次作废）
//   WeightedShare*           S51 按权重分配（三个模块：权重表、累计账、发出去）
//
// S47、S48、S49、S51 的模块和实例在文件后半段，实例名带变体前缀。
//
// 这份文件和任何编程语言、框架、存储都无关。它只说三件事：
//   1. 业务要填什么（树结构、水位线、各方的要求）；
//   2. 框架按什么固定流程走；
//   3. 无论落地选择怎么定，哪些话必须一直成立（见各模块「规则」一节）。
//
// 前三个变体里都把一次支付系统试做踩过的坑当成「落地时要定的事」显式建了模：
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

// ═════════════════════════════════════════════════════════════════════════════
// 变体 S47：按键限速
//
// 每个键一份额度，随时间自己补回来，封顶在容量上；「够不够」和「扣掉」是一步，
// 不够就拒或让它等；放行之后不归还。额度用「还剩几个」表示，每过 INTERVAL 个时刻
// 补一个。旁边另记一本「理想的账」（shadow）：按真实时间、按真实调用方算，用来
// 判断框架放多了还是拒错了。
// ═════════════════════════════════════════════════════════════════════════════

module RateLimitByKey {

  // ───────────── 业务填的（扩展点） ─────────────

  const CAP: int                  // 容量（最多攒几个）
  const INTERVAL: int             // 几个时刻补一个
  const APIS: Set[str]            // 接口清单
  const TABLE_APIS: Set[str]      // 限额表里配了哪些接口
  const FAIL_POLICY_DECLARED: bool // 存储出错时放行还是拒绝，写了没有
  const SENDERS: Set[str]         // 真实的调用方；"匿名" 表示没有认证身份
  const CLAIMS: Set[str]          // 调用方可以在请求里自报的标识
  const COSTS: Set[int]           // 一次请求要扣几个

  // ───────────── 落地时要定的事 ─────────────

  const ATOMIC: bool              // 补、判、扣是不是一步
  const CAPPED: bool              // 补额度封不封顶
  const NEW_FULL: bool            // 新记录是不是满的
  const CHARGE_REJECTED: bool     // 被拒的请求扣不扣
  // 补完之后「上次补到什么时候」记成什么：
  //   "aligned"    按补出去的整数个往前推；补满时记成现在
  //   "always-now" 每次都记成现在（不足一个的零头丢掉）
  //   "always-step" 每次都按整数个往前推（补满时零头也留着）
  const MARK: str
  const KEY_FROM: str             // "auth"：认证身份；"claimed"：用请求里自报的值
  const MISSING_KEY: str          // "reject"：取不到键就拒；"shared-empty"：共用一个空键
  const ON_SHORT: str             // "reject"；"wait-recheck"：醒来重新判扣；"wait-go"：醒来直接放行并记账
  const TOO_BIG: str              // 一次要扣的超过容量："reject" 或 "queue"
  const NODES: Set[str]           // 几个实例
  const SHARED: bool              // 额度记录是不是各实例共用一份
  const CLOCK: str                // "store"：用存储端时间；"local"：各实例用自己的墙上时间
  const SKEW: int                 // 第二个实例的钟快几个时刻
  const ROLLBACKS: int            // 墙上时间往回拨几次
  const ON_BACKWARD: str          // 时间变小时："subtract" 照减；"clamp-move" 当作 0 并记下新时间；"clamp-keep" 当作 0 且不改上次时间
  const RESTARTS: int
  const DURABLE: bool             // 重启后额度记录还在不在
  const TTL: int                  // 闲置几个时刻后记录可以删
  const PRESSURE_EVICT: bool      // 记录太多时不管满没满就删
  const TXN: str                  // "own"：扣额度单独提交；"joined"：和业务同一个事务
  const RELOAD: str               // 运行中重装限额："none" 不重装；"reset-full" 已有记录整个回满；"keep" 保留余量
  const COUNT_REJECTS: bool       // 挡掉的记不记数
  const ARRIVALS: int
  const TICKS: int

  // ───────────── 状态 ─────────────

  type Bucket = { present: bool, tokens: int, last: int, touched: int }
  type Slot = { phase: str, sender: str, node: str, key: str, cost: int, snap: Bucket, wakeAt: int }
  type State = {
    now: int,
    back: int,                    // 墙上时间一共被拨回了多少
    rollbacksLeft: int,
    restartsLeft: int,
    reloaded: bool,
    arrivalsLeft: int,
    records: ((str, str) -> Bucket), // (放在哪, 键) -> 记录
    slots: (str -> Slot),
    shadow: (str -> int),         // 理想的账，单位是 1/INTERVAL 个
    falseReject: bool,
    anonPassed: bool,
    rejected: int,
    counted: int,
  }

  var s: State

  pure val SLOTS = Set("请求1", "请求2")
  pure val scopes = NODES.union(Set("共享"))
  pure val allKeys = SENDERS.union(CLAIMS).union(Set(""))
  pure val noBucket = { present: false, tokens: 0, last: 0, touched: 0 }
  pure val idle = { phase: "idle", sender: "", node: "", key: "", cost: 0, snap: noBucket, wakeAt: 0 }

  pure val wellFormed = and {
    CAP >= 1, INTERVAL >= 1, APIS.subseteq(TABLE_APIS), FAIL_POLICY_DECLARED,
  }

  // ───────────── 框架：固定的流程 ─────────────

  pure def scopeOf(node: str): str = if (SHARED) "共享" else node
  pure def clockOf(st: State, node: str): int =
    if (CLOCK == "store") st.now
    else st.now + (if (node == "实例二") SKEW else 0) - st.back

  pure def lookup(st: State, node: str, key: str): Bucket = {
    val r = st.records.get((scopeOf(node), key))
    val t = clockOf(st, node)
    if (r.present) r
    else { present: true, tokens: if (NEW_FULL) CAP else 0, last: t, touched: st.now }
  }

  pure def refill(r: Bucket, t: int): Bucket = {
    val passed = t - r.last
    if (passed < 0) {
      if (ON_BACKWARD == "subtract") { ...r, tokens: r.tokens + passed / INTERVAL, last: t }
      else if (ON_BACKWARD == "clamp-move") { ...r, last: t }
      else r
    } else {
      val add = passed / INTERVAL
      val raw = r.tokens + add
      val stepped = r.last + add * INTERVAL
      if (CAPPED and raw >= CAP)
        { ...r, tokens: CAP, last: if (MARK == "always-step") stepped else t }
      else
        { ...r, tokens: raw, last: if (MARK == "always-now") t else stepped }
    }
  }

  pure def admit(st: State, sender: str, cost: int, failed: bool): State = {
    ...st,
    shadow: st.shadow.set(sender, st.shadow.get(sender) - cost * INTERVAL),
    anonPassed: st.anonPassed or sender == "匿名",
  }

  pure def reject(st: State): State = {
    ...st, rejected: st.rejected + 1,
    counted: if (COUNT_REJECTS) st.counted + 1 else st.counted,
  }

  // 判断和扣减。base 是「读到的那份记录」：一步做完时就是现在的记录；分两步时是早先读到的旧记录
  pure def decide(st: State, slot: str, sender: str, node: str, key: str, cost: int,
                  base: Bucket, failed: bool): State = {
    val r = refill(base, clockOf(st, node))
    val where = (scopeOf(node), key)
    if (r.tokens >= cost) {
      // 扣额度和业务在同一个事务里时，业务失败一回滚，扣掉的也回来了
      val kept = if (failed and TXN == "joined") r.tokens else r.tokens - cost
      admit({ ...st, records: st.records.set(where, { ...r, tokens: kept, touched: st.now }),
              slots: st.slots.set(slot, idle) }, sender, cost, failed)
    } else {
      val left = if (CHARGE_REJECTED) r.tokens - cost else r.tokens
      val st1 = { ...st, records: st.records.set(where, { ...r, tokens: left, touched: st.now }) }
      val wrong = st.shadow.get(sender) >= cost * INTERVAL
      if (ON_SHORT == "reject")
        reject({ ...st1, falseReject: st.falseReject or wrong, slots: st.slots.set(slot, idle) })
      else
        { ...st1, slots: st1.slots.set(slot, { phase: "waiting", sender: sender, node: node, key: key,
                  cost: cost, snap: noBucket, wakeAt: st.now + (cost - r.tokens) * INTERVAL }) }
    }
  }

  action init = s' = {
    now: 0, back: 0, rollbacksLeft: ROLLBACKS, restartsLeft: RESTARTS, reloaded: false,
    arrivalsLeft: ARRIVALS,
    records: tuples(scopes, allKeys).mapBy(k => noBucket),
    slots: SLOTS.mapBy(x => idle),
    shadow: SENDERS.mapBy(p => CAP * INTERVAL),
    falseReject: false, anonPassed: false, rejected: 0, counted: 0,
  }

  action arrive = {
    nondet slot = SLOTS.oneOf()
    nondet sender = SENDERS.oneOf()
    nondet claim = CLAIMS.oneOf()
    nondet node = NODES.oneOf()
    nondet cost = COSTS.oneOf()
    nondet failed = Set(false, true).oneOf()
    val key = if (KEY_FROM == "claimed") claim else if (sender == "匿名") "" else sender
    val st = { ...s, arrivalsLeft: s.arrivalsLeft - 1 }
    all {
      s.arrivalsLeft > 0,
      s.slots.get(slot).phase == "idle",
      s' = if (key == "" and MISSING_KEY == "reject") reject(st)
           else if (cost > CAP) {
             if (TOO_BIG == "reject") reject(st)
             else { ...st, slots: st.slots.set(slot, { phase: "waiting", sender: sender, node: node,
                      key: key, cost: cost, snap: noBucket, wakeAt: TICKS + 1 }) }
           }
           else if (ATOMIC) decide(st, slot, sender, node, key, cost, lookup(st, node, key), failed)
           else { ...st, slots: st.slots.set(slot, { phase: "read", sender: sender, node: node,
                    key: key, cost: cost, snap: lookup(st, node, key), wakeAt: 0 }) },
    }
  }

  // 分两步时的第二步：拿早先读到的旧记录来判、来写
  action writeBack = {
    nondet slot = SLOTS.oneOf()
    val q = s.slots.get(slot)
    all {
      q.phase == "read",
      s' = decide(s, slot, q.sender, q.node, q.key, q.cost, q.snap, false),
    }
  }

  // 等到点了
  action wake = {
    nondet slot = SLOTS.oneOf()
    val q = s.slots.get(slot)
    all {
      q.phase == "waiting", s.now >= q.wakeAt,
      s' = if (ON_SHORT == "wait-go") {
             val r = refill(lookup(s, q.node, q.key), clockOf(s, q.node))
             admit({ ...s, records: s.records.set((scopeOf(q.node), q.key),
                           { ...r, tokens: r.tokens - q.cost, touched: s.now }),
                     slots: s.slots.set(slot, idle) }, q.sender, q.cost, false)
           }
           else decide(s, slot, q.sender, q.node, q.key, q.cost, lookup(s, q.node, q.key), false),
    }
  }

  action tick = all {
    s.now < TICKS,
    s' = { ...s, now: s.now + 1,
           shadow: SENDERS.mapBy(p => if (s.shadow.get(p) < CAP * INTERVAL) s.shadow.get(p) + 1
                                      else s.shadow.get(p)) },
  }

  action rollback = all {
    s.rollbacksLeft > 0,
    s' = { ...s, rollbacksLeft: s.rollbacksLeft - 1, back: s.back + 2 },
  }

  // 拨回去的钟后来又被校准回来
  action resync = all { s.back > 0, s' = { ...s, back: 0 } }

  action restart = all {
    s.restartsLeft > 0,
    s' = { ...s, restartsLeft: s.restartsLeft - 1,
           records: if (DURABLE) s.records else s.records.keys().mapBy(k => noBucket),
           slots: SLOTS.mapBy(x => idle) },
  }

  action evict = {
    nondet where = tuples(scopes, allKeys).oneOf()
    val r = s.records.get(where)
    all {
      r.present, PRESSURE_EVICT or s.now - r.touched >= TTL,
      s' = { ...s, records: s.records.set(where, noBucket) },
    }
  }

  action reload = all {
    RELOAD != "none", not(s.reloaded),
    s' = { ...s, reloaded: true,
           records: if (RELOAD == "reset-full")
                      s.records.keys().mapBy(k => {
                        val r = s.records.get(k)
                        if (r.present) { ...r, tokens: CAP } else r })
                    else s.records },
  }

  action step = any { arrive, writeBack, wake, tick, rollback, resync, restart, evict, reload, all { s' = s } }

  // ───────────── 规则 ─────────────

  /// R1、R2、R7、R9、R11：任何一段时间里放过的次数不超过「容量 + 这段时间该补的」
  val neverOverAdmit = SENDERS.forall(p => s.shadow.get(p) >= 0)
  /// R3、R2：理想的账里明明够，不该拒
  val noFalseReject = not(s.falseReject)
  /// R4：取不到键的请求不放
  val noKeyNoPass = not(s.anonPassed)
  /// R6：要扣的超过容量的，不许排进队里
  val noHopelessWait = SLOTS.forall(x =>
    s.slots.get(x).phase == "waiting" implies s.slots.get(x).cost <= CAP)
  /// R8：挡掉几次记几次
  val rejectsCounted = s.counted == s.rejected

  val allRules = and { neverOverAdmit, noFalseReject, noKeyNoPass, noHopelessWait, rejectsCounted }
}

// ───────────── 几种落地方式，各查一遍（S47） ─────────────

// 推荐落地：一步判扣、按认证身份、共享存储并用存储端时间、扣额度单独提交
module S47_ok {
  import RateLimitByKey(
    CAP = 1, INTERVAL = 2, APIS = Set("发短信"), TABLE_APIS = Set("发短信"), FAIL_POLICY_DECLARED = true,
    SENDERS = Set("甲", "匿名"), CLAIMS = Set("甲"), COSTS = Set(1), ATOMIC = true, CAPPED = true,
    NEW_FULL = true, CHARGE_REJECTED = false, MARK = "aligned", KEY_FROM = "auth",
    MISSING_KEY = "reject", ON_SHORT = "reject", TOO_BIG = "reject", NODES = Set("实例一", "实例二"),
    SHARED = true, CLOCK = "store", SKEW = 0, ROLLBACKS = 0, ON_BACKWARD = "clamp-keep",
    RESTARTS = 1, DURABLE = true, TTL = 2, PRESSURE_EVICT = false, TXN = "own", RELOAD = "keep",
    COUNT_REJECTS = true, ARRIVALS = 4, TICKS = 4).*
}

// 超了让它等，醒来重新判扣
module S47_wait_ok {
  import RateLimitByKey(
    CAP = 1, INTERVAL = 1, APIS = Set("发短信"), TABLE_APIS = Set("发短信"), FAIL_POLICY_DECLARED = true,
    SENDERS = Set("甲"), CLAIMS = Set("甲"), COSTS = Set(1, 2), ATOMIC = true, CAPPED = true,
    NEW_FULL = true, CHARGE_REJECTED = false, MARK = "aligned", KEY_FROM = "auth",
    MISSING_KEY = "reject", ON_SHORT = "wait-recheck", TOO_BIG = "reject",
    NODES = Set("实例一", "实例二"), SHARED = true, CLOCK = "store", SKEW = 0, ROLLBACKS = 0,
    ON_BACKWARD = "clamp-keep", RESTARTS = 0, DURABLE = true, TTL = 1, PRESSURE_EVICT = false,
    TXN = "own", RELOAD = "none", COUNT_REJECTS = true, ARRIVALS = 4, TICKS = 4).*
}

// 坏的：先读余量，过一会儿再写回
module S47_check_then_write {
  import RateLimitByKey(
    CAP = 1, INTERVAL = 1, APIS = Set("发短信"), TABLE_APIS = Set("发短信"), FAIL_POLICY_DECLARED = true,
    SENDERS = Set("甲"), CLAIMS = Set("甲"), COSTS = Set(1), ATOMIC = false, CAPPED = true,
    NEW_FULL = true, CHARGE_REJECTED = false, MARK = "aligned", KEY_FROM = "auth",
    MISSING_KEY = "reject", ON_SHORT = "reject", TOO_BIG = "reject", NODES = Set("实例一", "实例二"),
    SHARED = true, CLOCK = "store", SKEW = 0, ROLLBACKS = 0, ON_BACKWARD = "clamp-keep",
    RESTARTS = 0, DURABLE = true, TTL = 1, PRESSURE_EVICT = false, TXN = "own", RELOAD = "none",
    COUNT_REJECTS = true, ARRIVALS = 4, TICKS = 4).*
}

// 坏的：补额度不封顶
module S47_no_cap {
  import RateLimitByKey(
    CAP = 1, INTERVAL = 1, APIS = Set("发短信"), TABLE_APIS = Set("发短信"), FAIL_POLICY_DECLARED = true,
    SENDERS = Set("甲"), CLAIMS = Set("甲"), COSTS = Set(1), ATOMIC = true, CAPPED = false,
    NEW_FULL = true, CHARGE_REJECTED = false, MARK = "aligned", KEY_FROM = "auth",
    MISSING_KEY = "reject", ON_SHORT = "reject", TOO_BIG = "reject", NODES = Set("实例一", "实例二"),
    SHARED = true, CLOCK = "store", SKEW = 0, ROLLBACKS = 0, ON_BACKWARD = "clamp-keep",
    RESTARTS = 0, DURABLE = true, TTL = 1, PRESSURE_EVICT = false, TXN = "own", RELOAD = "none",
    COUNT_REJECTS = true, ARRIVALS = 4, TICKS = 4).*
}

// 坏的：新记录是空的
module S47_new_empty {
  import RateLimitByKey(
    CAP = 1, INTERVAL = 1, APIS = Set("发短信"), TABLE_APIS = Set("发短信"), FAIL_POLICY_DECLARED = true,
    SENDERS = Set("甲"), CLAIMS = Set("甲"), COSTS = Set(1), ATOMIC = true, CAPPED = true,
    NEW_FULL = false, CHARGE_REJECTED = false, MARK = "aligned", KEY_FROM = "auth",
    MISSING_KEY = "reject", ON_SHORT = "reject", TOO_BIG = "reject", NODES = Set("实例一", "实例二"),
    SHARED = true, CLOCK = "store", SKEW = 0, ROLLBACKS = 0, ON_BACKWARD = "clamp-keep",
    RESTARTS = 0, DURABLE = true, TTL = 1, PRESSURE_EVICT = false, TXN = "own", RELOAD = "none",
    COUNT_REJECTS = true, ARRIVALS = 4, TICKS = 4).*
}

// 坏的：被拒的也扣
module S47_charge_rejected {
  import RateLimitByKey(
    CAP = 1, INTERVAL = 2, APIS = Set("发短信"), TABLE_APIS = Set("发短信"), FAIL_POLICY_DECLARED = true,
    SENDERS = Set("甲"), CLAIMS = Set("甲"), COSTS = Set(1), ATOMIC = true, CAPPED = true,
    NEW_FULL = true, CHARGE_REJECTED = true, MARK = "aligned", KEY_FROM = "auth",
    MISSING_KEY = "reject", ON_SHORT = "reject", TOO_BIG = "reject", NODES = Set("实例一", "实例二"),
    SHARED = true, CLOCK = "store", SKEW = 0, ROLLBACKS = 0, ON_BACKWARD = "clamp-keep",
    RESTARTS = 0, DURABLE = true, TTL = 4, PRESSURE_EVICT = false, TXN = "own", RELOAD = "none",
    COUNT_REJECTS = true, ARRIVALS = 4, TICKS = 4).*
}

// 坏的：每次补完都把「上次时间」记成现在
module S47_mark_now {
  import RateLimitByKey(
    CAP = 1, INTERVAL = 2, APIS = Set("发短信"), TABLE_APIS = Set("发短信"), FAIL_POLICY_DECLARED = true,
    SENDERS = Set("甲"), CLAIMS = Set("甲"), COSTS = Set(1), ATOMIC = true, CAPPED = true,
    NEW_FULL = true, CHARGE_REJECTED = false, MARK = "always-now", KEY_FROM = "auth",
    MISSING_KEY = "reject", ON_SHORT = "reject", TOO_BIG = "reject", NODES = Set("实例一", "实例二"),
    SHARED = true, CLOCK = "store", SKEW = 0, ROLLBACKS = 0, ON_BACKWARD = "clamp-keep",
    RESTARTS = 0, DURABLE = true, TTL = 2, PRESSURE_EVICT = false, TXN = "own", RELOAD = "none",
    COUNT_REJECTS = true, ARRIVALS = 4, TICKS = 4).*
}

// 坏的：补满时零头还留着
module S47_mark_step {
  import RateLimitByKey(
    CAP = 1, INTERVAL = 2, APIS = Set("发短信"), TABLE_APIS = Set("发短信"), FAIL_POLICY_DECLARED = true,
    SENDERS = Set("甲"), CLAIMS = Set("甲"), COSTS = Set(1), ATOMIC = true, CAPPED = true,
    NEW_FULL = true, CHARGE_REJECTED = false, MARK = "always-step", KEY_FROM = "auth",
    MISSING_KEY = "reject", ON_SHORT = "reject", TOO_BIG = "reject", NODES = Set("实例一", "实例二"),
    SHARED = true, CLOCK = "store", SKEW = 0, ROLLBACKS = 0, ON_BACKWARD = "clamp-keep",
    RESTARTS = 0, DURABLE = true, TTL = 4, PRESSURE_EVICT = false, TXN = "own", RELOAD = "none",
    COUNT_REJECTS = true, ARRIVALS = 4, TICKS = 4).*
}

// 坏的：取不到键的请求共用一个空键
module S47_empty_key_shared {
  import RateLimitByKey(
    CAP = 1, INTERVAL = 1, APIS = Set("发短信"), TABLE_APIS = Set("发短信"), FAIL_POLICY_DECLARED = true,
    SENDERS = Set("匿名"), CLAIMS = Set("甲"), COSTS = Set(1), ATOMIC = true, CAPPED = true,
    NEW_FULL = true, CHARGE_REJECTED = false, MARK = "aligned", KEY_FROM = "auth",
    MISSING_KEY = "shared-empty", ON_SHORT = "reject", TOO_BIG = "reject",
    NODES = Set("实例一", "实例二"), SHARED = true, CLOCK = "store", SKEW = 0, ROLLBACKS = 0,
    ON_BACKWARD = "clamp-keep", RESTARTS = 0, DURABLE = true, TTL = 1, PRESSURE_EVICT = false,
    TXN = "own", RELOAD = "none", COUNT_REJECTS = true, ARRIVALS = 4, TICKS = 4).*
}

// 坏的：用请求里自报的标识当键
module S47_claimed_key {
  import RateLimitByKey(
    CAP = 1, INTERVAL = 1, APIS = Set("发短信"), TABLE_APIS = Set("发短信"), FAIL_POLICY_DECLARED = true,
    SENDERS = Set("甲"), CLAIMS = Set("甲", "乙"), COSTS = Set(1), ATOMIC = true, CAPPED = true,
    NEW_FULL = true, CHARGE_REJECTED = false, MARK = "aligned", KEY_FROM = "claimed",
    MISSING_KEY = "reject", ON_SHORT = "reject", TOO_BIG = "reject", NODES = Set("实例一", "实例二"),
    SHARED = true, CLOCK = "store", SKEW = 0, ROLLBACKS = 0, ON_BACKWARD = "clamp-keep",
    RESTARTS = 0, DURABLE = true, TTL = 1, PRESSURE_EVICT = false, TXN = "own", RELOAD = "none",
    COUNT_REJECTS = true, ARRIVALS = 4, TICKS = 4).*
}

// 坏的：一次要扣的超过容量也排进队里
module S47_queue_too_big {
  import RateLimitByKey(
    CAP = 1, INTERVAL = 1, APIS = Set("发短信"), TABLE_APIS = Set("发短信"), FAIL_POLICY_DECLARED = true,
    SENDERS = Set("甲"), CLAIMS = Set("甲"), COSTS = Set(2), ATOMIC = true, CAPPED = true,
    NEW_FULL = true, CHARGE_REJECTED = false, MARK = "aligned", KEY_FROM = "auth",
    MISSING_KEY = "reject", ON_SHORT = "reject", TOO_BIG = "queue", NODES = Set("实例一", "实例二"),
    SHARED = true, CLOCK = "store", SKEW = 0, ROLLBACKS = 0, ON_BACKWARD = "clamp-keep",
    RESTARTS = 0, DURABLE = true, TTL = 1, PRESSURE_EVICT = false, TXN = "own", RELOAD = "none",
    COUNT_REJECTS = true, ARRIVALS = 4, TICKS = 4).*
}

// 坏的：等的人醒来不重新判，直接放行
module S47_wake_no_recheck {
  import RateLimitByKey(
    CAP = 1, INTERVAL = 1, APIS = Set("发短信"), TABLE_APIS = Set("发短信"), FAIL_POLICY_DECLARED = true,
    SENDERS = Set("甲"), CLAIMS = Set("甲"), COSTS = Set(1), ATOMIC = true, CAPPED = true,
    NEW_FULL = true, CHARGE_REJECTED = false, MARK = "aligned", KEY_FROM = "auth",
    MISSING_KEY = "reject", ON_SHORT = "wait-go", TOO_BIG = "reject", NODES = Set("实例一", "实例二"),
    SHARED = true, CLOCK = "store", SKEW = 0, ROLLBACKS = 0, ON_BACKWARD = "clamp-keep",
    RESTARTS = 0, DURABLE = true, TTL = 1, PRESSURE_EVICT = false, TXN = "own", RELOAD = "none",
    COUNT_REJECTS = true, ARRIVALS = 4, TICKS = 4).*
}

// 坏的：两个实例各记各的
module S47_per_node {
  import RateLimitByKey(
    CAP = 1, INTERVAL = 1, APIS = Set("发短信"), TABLE_APIS = Set("发短信"), FAIL_POLICY_DECLARED = true,
    SENDERS = Set("甲"), CLAIMS = Set("甲"), COSTS = Set(1), ATOMIC = true, CAPPED = true,
    NEW_FULL = true, CHARGE_REJECTED = false, MARK = "aligned", KEY_FROM = "auth",
    MISSING_KEY = "reject", ON_SHORT = "reject", TOO_BIG = "reject", NODES = Set("实例一", "实例二"),
    SHARED = false, CLOCK = "store", SKEW = 0, ROLLBACKS = 0, ON_BACKWARD = "clamp-keep",
    RESTARTS = 0, DURABLE = true, TTL = 1, PRESSURE_EVICT = false, TXN = "own", RELOAD = "none",
    COUNT_REJECTS = true, ARRIVALS = 4, TICKS = 4).*
}

// 坏的：共用记录，但各用自己的钟，第二个快 2 格
module S47_local_clock_skew {
  import RateLimitByKey(
    CAP = 1, INTERVAL = 1, APIS = Set("发短信"), TABLE_APIS = Set("发短信"), FAIL_POLICY_DECLARED = true,
    SENDERS = Set("甲"), CLAIMS = Set("甲"), COSTS = Set(1), ATOMIC = true, CAPPED = true,
    NEW_FULL = true, CHARGE_REJECTED = false, MARK = "aligned", KEY_FROM = "auth",
    MISSING_KEY = "reject", ON_SHORT = "reject", TOO_BIG = "reject", NODES = Set("实例一", "实例二"),
    SHARED = true, CLOCK = "local", SKEW = 2, ROLLBACKS = 0, ON_BACKWARD = "clamp-keep",
    RESTARTS = 0, DURABLE = true, TTL = 1, PRESSURE_EVICT = false, TXN = "own", RELOAD = "none",
    COUNT_REJECTS = true, ARRIVALS = 4, TICKS = 4).*
}

// 坏的：墙上时间回拨，差值为负照样减
module S47_back_subtract {
  import RateLimitByKey(
    CAP = 2, INTERVAL = 1, APIS = Set("发短信"), TABLE_APIS = Set("发短信"), FAIL_POLICY_DECLARED = true,
    SENDERS = Set("甲"), CLAIMS = Set("甲"), COSTS = Set(1), ATOMIC = true, CAPPED = true,
    NEW_FULL = true, CHARGE_REJECTED = false, MARK = "aligned", KEY_FROM = "auth",
    MISSING_KEY = "reject", ON_SHORT = "reject", TOO_BIG = "reject", NODES = Set("实例一", "实例二"),
    SHARED = true, CLOCK = "local", SKEW = 0, ROLLBACKS = 1, ON_BACKWARD = "subtract", RESTARTS = 0,
    DURABLE = true, TTL = 2, PRESSURE_EVICT = false, TXN = "own", RELOAD = "none",
    COUNT_REJECTS = true, ARRIVALS = 4, TICKS = 4).*
}

// 坏的：负差值当 0，但「上次时间」跟着拨回去
module S47_back_move {
  import RateLimitByKey(
    CAP = 1, INTERVAL = 1, APIS = Set("发短信"), TABLE_APIS = Set("发短信"), FAIL_POLICY_DECLARED = true,
    SENDERS = Set("甲"), CLAIMS = Set("甲"), COSTS = Set(1), ATOMIC = true, CAPPED = true,
    NEW_FULL = true, CHARGE_REJECTED = false, MARK = "aligned", KEY_FROM = "auth",
    MISSING_KEY = "reject", ON_SHORT = "reject", TOO_BIG = "reject", NODES = Set("实例一"),
    SHARED = true, CLOCK = "local", SKEW = 0, ROLLBACKS = 1, ON_BACKWARD = "clamp-move",
    RESTARTS = 0, DURABLE = true, TTL = 1, PRESSURE_EVICT = false, TXN = "own", RELOAD = "none",
    COUNT_REJECTS = true, ARRIVALS = 4, TICKS = 4).*
}

// 坏的：负差值当 0、不改「上次时间」，回拨期间新建的记录仍带着旧时间
module S47_back_keep {
  import RateLimitByKey(
    CAP = 1, INTERVAL = 1, APIS = Set("发短信"), TABLE_APIS = Set("发短信"), FAIL_POLICY_DECLARED = true,
    SENDERS = Set("甲"), CLAIMS = Set("甲"), COSTS = Set(1), ATOMIC = true, CAPPED = true,
    NEW_FULL = true, CHARGE_REJECTED = false, MARK = "aligned", KEY_FROM = "auth",
    MISSING_KEY = "reject", ON_SHORT = "reject", TOO_BIG = "reject", NODES = Set("实例一"),
    SHARED = true, CLOCK = "local", SKEW = 0, ROLLBACKS = 1, ON_BACKWARD = "clamp-keep",
    RESTARTS = 0, DURABLE = true, TTL = 1, PRESSURE_EVICT = false, TXN = "own", RELOAD = "none",
    COUNT_REJECTS = true, ARRIVALS = 4, TICKS = 4).*
}

// 坏的：记录只在内存，重启后全部回满
module S47_memory_restart {
  import RateLimitByKey(
    CAP = 1, INTERVAL = 1, APIS = Set("发短信"), TABLE_APIS = Set("发短信"), FAIL_POLICY_DECLARED = true,
    SENDERS = Set("甲"), CLAIMS = Set("甲"), COSTS = Set(1), ATOMIC = true, CAPPED = true,
    NEW_FULL = true, CHARGE_REJECTED = false, MARK = "aligned", KEY_FROM = "auth",
    MISSING_KEY = "reject", ON_SHORT = "reject", TOO_BIG = "reject", NODES = Set("实例一", "实例二"),
    SHARED = true, CLOCK = "store", SKEW = 0, ROLLBACKS = 0, ON_BACKWARD = "clamp-keep",
    RESTARTS = 1, DURABLE = false, TTL = 1, PRESSURE_EVICT = false, TXN = "own", RELOAD = "none",
    COUNT_REJECTS = true, ARRIVALS = 4, TICKS = 4).*
}

// 坏的：没回满就回收
module S47_early_evict {
  import RateLimitByKey(
    CAP = 2, INTERVAL = 1, APIS = Set("发短信"), TABLE_APIS = Set("发短信"), FAIL_POLICY_DECLARED = true,
    SENDERS = Set("甲"), CLAIMS = Set("甲"), COSTS = Set(1), ATOMIC = true, CAPPED = true,
    NEW_FULL = true, CHARGE_REJECTED = false, MARK = "aligned", KEY_FROM = "auth",
    MISSING_KEY = "reject", ON_SHORT = "reject", TOO_BIG = "reject", NODES = Set("实例一", "实例二"),
    SHARED = true, CLOCK = "store", SKEW = 0, ROLLBACKS = 0, ON_BACKWARD = "clamp-keep",
    RESTARTS = 0, DURABLE = true, TTL = 1, PRESSURE_EVICT = false, TXN = "own", RELOAD = "none",
    COUNT_REJECTS = true, ARRIVALS = 4, TICKS = 4).*
}

// 坏的：记录太多时不管满没满就删
module S47_pressure_evict {
  import RateLimitByKey(
    CAP = 1, INTERVAL = 1, APIS = Set("发短信"), TABLE_APIS = Set("发短信"), FAIL_POLICY_DECLARED = true,
    SENDERS = Set("甲"), CLAIMS = Set("甲"), COSTS = Set(1), ATOMIC = true, CAPPED = true,
    NEW_FULL = true, CHARGE_REJECTED = false, MARK = "aligned", KEY_FROM = "auth",
    MISSING_KEY = "reject", ON_SHORT = "reject", TOO_BIG = "reject", NODES = Set("实例一", "实例二"),
    SHARED = true, CLOCK = "store", SKEW = 0, ROLLBACKS = 0, ON_BACKWARD = "clamp-keep",
    RESTARTS = 0, DURABLE = true, TTL = 1, PRESSURE_EVICT = true, TXN = "own", RELOAD = "none",
    COUNT_REJECTS = true, ARRIVALS = 4, TICKS = 4).*
}

// 坏的：扣额度并进业务事务，失败回滚连次数一起退
module S47_joined_txn {
  import RateLimitByKey(
    CAP = 1, INTERVAL = 1, APIS = Set("发短信"), TABLE_APIS = Set("发短信"), FAIL_POLICY_DECLARED = true,
    SENDERS = Set("甲"), CLAIMS = Set("甲"), COSTS = Set(1), ATOMIC = true, CAPPED = true,
    NEW_FULL = true, CHARGE_REJECTED = false, MARK = "aligned", KEY_FROM = "auth",
    MISSING_KEY = "reject", ON_SHORT = "reject", TOO_BIG = "reject", NODES = Set("实例一", "实例二"),
    SHARED = true, CLOCK = "store", SKEW = 0, ROLLBACKS = 0, ON_BACKWARD = "clamp-keep",
    RESTARTS = 0, DURABLE = true, TTL = 1, PRESSURE_EVICT = false, TXN = "joined", RELOAD = "none",
    COUNT_REJECTS = true, ARRIVALS = 4, TICKS = 4).*
}

// 坏的：重装限额时已有记录整个回满
module S47_reload_full {
  import RateLimitByKey(
    CAP = 1, INTERVAL = 1, APIS = Set("发短信"), TABLE_APIS = Set("发短信"), FAIL_POLICY_DECLARED = true,
    SENDERS = Set("甲"), CLAIMS = Set("甲"), COSTS = Set(1), ATOMIC = true, CAPPED = true,
    NEW_FULL = true, CHARGE_REJECTED = false, MARK = "aligned", KEY_FROM = "auth",
    MISSING_KEY = "reject", ON_SHORT = "reject", TOO_BIG = "reject", NODES = Set("实例一", "实例二"),
    SHARED = true, CLOCK = "store", SKEW = 0, ROLLBACKS = 0, ON_BACKWARD = "clamp-keep",
    RESTARTS = 0, DURABLE = true, TTL = 1, PRESSURE_EVICT = false, TXN = "own",
    RELOAD = "reset-full", COUNT_REJECTS = true, ARRIVALS = 4, TICKS = 4).*
}

// 坏的：挡掉的不记数
module S47_silent_reject {
  import RateLimitByKey(
    CAP = 1, INTERVAL = 1, APIS = Set("发短信"), TABLE_APIS = Set("发短信"), FAIL_POLICY_DECLARED = true,
    SENDERS = Set("甲"), CLAIMS = Set("甲"), COSTS = Set(1), ATOMIC = true, CAPPED = true,
    NEW_FULL = true, CHARGE_REJECTED = false, MARK = "aligned", KEY_FROM = "auth",
    MISSING_KEY = "reject", ON_SHORT = "reject", TOO_BIG = "reject", NODES = Set("实例一", "实例二"),
    SHARED = true, CLOCK = "store", SKEW = 0, ROLLBACKS = 0, ON_BACKWARD = "clamp-keep",
    RESTARTS = 0, DURABLE = true, TTL = 1, PRESSURE_EVICT = false, TXN = "own", RELOAD = "none",
    COUNT_REJECTS = false, ARRIVALS = 4, TICKS = 4).*
}

// 坏的：有个接口没配限额
module S47_bad_table {
  import RateLimitByKey(
    CAP = 1, INTERVAL = 1, APIS = Set("发短信", "登录"), TABLE_APIS = Set("发短信"),
    FAIL_POLICY_DECLARED = true, SENDERS = Set("甲"), CLAIMS = Set("甲"), COSTS = Set(1),
    ATOMIC = true, CAPPED = true, NEW_FULL = true, CHARGE_REJECTED = false, MARK = "aligned",
    KEY_FROM = "auth", MISSING_KEY = "reject", ON_SHORT = "reject", TOO_BIG = "reject",
    NODES = Set("实例一", "实例二"), SHARED = true, CLOCK = "store", SKEW = 0, ROLLBACKS = 0,
    ON_BACKWARD = "clamp-keep", RESTARTS = 0, DURABLE = true, TTL = 1, PRESSURE_EVICT = false,
    TXN = "own", RELOAD = "none", COUNT_REJECTS = true, ARRIVALS = 4, TICKS = 4).*
}

// ═════════════════════════════════════════════════════════════════════════════
// 变体 S48：并发名额
//
// 同一时刻最多 N 个在做：占名额、做事、归还、把名额交给等着的下一个。
// 「在做」指真的还在执行（含调出去还没停的那一段），不是库里记着几行。
// ═════════════════════════════════════════════════════════════════════════════

module ConcurrencyPermits {

  // ───────────── 业务填的（扩展点） ─────────────

  const LIMIT: int                // 名额数
  const NEW_LIMIT: int            // 运行中改成几；0 表示不改
  const TASKS: Set[str]           // 几件要做的事
  const NODES: Set[str]           // 几个实例
  const ON_FULL: str              // "reject"：当场拒；"wait"：排队（限时）
  const MAX_WAITERS: int          // 排队上限；-1 表示不限
  const WAIT_LIMITED: bool        // 等待有没有时限
  const REENTRANT: bool           // 被保护的操作里会不会又进同一个闸

  // ───────────── 落地时要定的事 ─────────────

  const ATOMIC_ACQUIRE: bool      // 判断有没有空和占上是不是一步
  const COUNT_SHARED: bool        // 名额数在各实例间共用一份，还是各算各的
  const RELEASE_ON_FAIL: bool     // 做失败了还不还
  const RELEASE_ON_REJECT: bool   // 没占到的那条路会不会也去归还
  const RELEASE_BY_OWNER: bool    // 归还时认不认「这个名额是不是我的、还在不在」
  const RELEASE_AT: str           // "work-done"：活做完才还；"submit"：交出去就还
  const GIVEUP_CHECKS_GRANT: bool // 等的人放弃时，和「已经交给它了」是不是一起判
  const WAKE_ON_GROW: bool        // 名额调大时叫不叫醒排队的
  const WAKE_ON_RECLAIM: bool     // 过期收回名额时叫不叫醒排队的
  const HANDOFF_CHECKS_LIMIT: bool // 归还时交给下一个之前，比不比现在的上限
  const COMPARE: str              // "below"：在用数小于上限才放；"not-equal"：不等于上限就放
  const OVERDUE_RECLAIMS: bool    // 超时的活是不是直接把名额收回来给别人
  const CRASHES: int
  const DURABLE: bool             // 名额记录在进程没了之后还在不在
  const LEASE: bool               // 占位带不带期限
  const REMOTE_OUTLIVES: bool     // 进程没了，它调出去的事还会不会接着跑
  const FENCE: bool               // 过期后旧持有者的写入挡不挡得住
  const SAME_TXN: bool            // 占名额和业务写在同一个事务里（提交前别人看不见）

  // ───────────── 状态 ─────────────

  // phase: new 还没来；checked 查过有空、还没占；waiting 排队；giving-up 决定不等了、还没走掉；
  //        running 在做；done 做完；rejected 没占到走了；dead 进程没了
  type Task = { phase: str, node: str, row: bool, holds: bool, exec: bool, stale: bool }
  type State = {
    t: (str -> Task),
    used: (str -> int),           // 放名额数的地方 -> 在用几个
    limit: int,
    crashesLeft: int,
    overStart: bool,              // 有一件事在「已经满了」的时候开做
    selfWait: bool,
    staleWrote: bool,
  }

  var s: State

  pure val scopes = NODES.union(Set("共享"))
  pure val wellFormed = and {
    LIMIT >= 1, ON_FULL == "wait" implies (MAX_WAITERS >= 0 and WAIT_LIMITED),
  }

  // ───────────── 框架：固定的流程 ─────────────

  pure def scopeOf(node: str): str = if (COUNT_SHARED) "共享" else node
  pure def executing(t: (str -> Task)): int = TASKS.filter(j => t.get(j).exec).size()
  pure def waiters(st: State, scope: str): Set[str] =
    TASKS.filter(j => Set("waiting", "giving-up").contains(st.t.get(j).phase)
                      and scopeOf(st.t.get(j).node) == scope)
  pure def hasRoom(st: State, scope: str): bool =
    if (COMPARE == "below") st.used.get(scope) < st.limit else st.used.get(scope) != st.limit

  // 开始执行，顺手记下有没有超过上限
  pure def startExec(st: State, j: str): State = {
    val t1 = st.t.set(j, { ...st.t.get(j), exec: true,
                           phase: if (st.t.get(j).phase == "giving-up") "giving-up" else "running" })
    { ...st, t: t1, overStart: st.overStart or executing(t1) > st.limit }
  }

  // 占上一个名额。同一个事务里占的，提交前别人看不见，所以看得见的在用数不变
  pure def take(st: State, j: str): State = {
    val sc = scopeOf(st.t.get(j).node)
    { ...st,
      t: st.t.set(j, { ...st.t.get(j), holds: true, row: not(SAME_TXN) }),
      used: if (SAME_TXN) st.used else st.used.set(sc, st.used.get(sc) + 1) }
  }

  // 有空就把名额交给一个排着的（direct handoff）。交给正在放弃的人时，它还没开做
  pure def handOff(st: State, scope: str, heir: str): State =
    if (not(waiters(st, scope).contains(heir))) st
    else if (HANDOFF_CHECKS_LIMIT and st.used.get(scope) >= st.limit) st
    else {
      val st1 = take(st, heir)
      if (st.t.get(heir).phase == "giving-up") st1 else startExec(st1, heir)
    }

  pure def release(st: State, j: str, heir: str): State = {
    val r = st.t.get(j)
    val sc = scopeOf(r.node)
    if (RELEASE_BY_OWNER and not(r.row))
      { ...st, t: st.t.set(j, { ...r, holds: false }) }
    else
      handOff({ ...st, t: st.t.set(j, { ...r, holds: false, row: false }),
                used: st.used.set(sc, st.used.get(sc) - 1) }, sc, heir)
  }

  // 归还时交给谁：有人排着就从里面任挑一个
  pure def pickable(st: State, node: str, heir: str): bool = {
    val w = waiters(st, scopeOf(node))
    w == Set() or w.contains(heir)
  }

  action init = s' = {
    t: TASKS.mapBy(j => { phase: "new", node: "", row: false, holds: false, exec: false, stale: false }),
    used: scopes.mapBy(x => 0),
    limit: LIMIT,
    crashesLeft: CRASHES,
    overStart: false, selfWait: false, staleWrote: false,
  }

  action arrive = {
    nondet j = TASKS.oneOf()
    nondet node = NODES.oneOf()
    nondet heir = TASKS.oneOf()
    val r = s.t.get(j)
    val st = { ...s, t: s.t.set(j, { ...r, node: node }) }
    val sc = scopeOf(node)
    all {
      r.phase == "new",
      pickable(st, node, heir),
      s' = if (hasRoom(st, sc)) {
             if (not(ATOMIC_ACQUIRE))
               { ...st, t: st.t.set(j, { ...st.t.get(j), phase: "checked" }) }
             else if (RELEASE_AT == "submit")
               release(startExec(take(st, j), j), j, heir)
             else startExec(take(st, j), j)
           }
           else if (ON_FULL == "wait" and (MAX_WAITERS < 0 or waiters(st, sc).size() < MAX_WAITERS))
             { ...st, t: st.t.set(j, { ...st.t.get(j), phase: "waiting" }) }
           else {
             val st1 = { ...st, t: st.t.set(j, { ...st.t.get(j), phase: "rejected" }) }
             if (RELEASE_ON_REJECT) release(st1, j, heir) else st1
           },
    }
  }

  action takeStep = {
    nondet j = TASKS.oneOf()
    all { s.t.get(j).phase == "checked", s' = startExec(take(s, j), j) }
  }

  // 做完（或做失败）。活交出去就还的写法里，这里不再还
  action complete = {
    nondet j = TASKS.oneOf()
    nondet ok = Set(true, false).oneOf()
    nondet heir = TASKS.oneOf()
    val r = s.t.get(j)
    val st = { ...s, t: s.t.set(j, { ...r, phase: "done", exec: false }) }
    all {
      r.phase == "running",
      pickable(st, r.node, heir),
      s' = if (RELEASE_AT == "work-done" and not(SAME_TXN) and (ok or RELEASE_ON_FAIL))
             release(st, j, heir)
           else st,
    }
  }

  // 超时发现。只告警时什么都不变；直接收回时把名额放出去，原来那个还在跑
  action overdue = {
    nondet j = TASKS.oneOf()
    nondet heir = TASKS.oneOf()
    val r = s.t.get(j)
    all {
      OVERDUE_RECLAIMS, r.phase == "running", r.holds,
      pickable(s, r.node, heir),
      s' = release(s, j, heir),
    }
  }

  // 排着的人等够了，决定不等
  action giveUp = {
    nondet j = TASKS.oneOf()
    all {
      WAIT_LIMITED, s.t.get(j).phase == "waiting",
      s' = { ...s, t: s.t.set(j, { ...s.t.get(j), phase: "giving-up" }) },
    }
  }
  // 走人。走之前名额可能已经交到它手里了
  action leave = {
    nondet j = TASKS.oneOf()
    nondet heir = TASKS.oneOf()
    val r = s.t.get(j)
    val st = { ...s, t: s.t.set(j, { ...r, phase: "rejected" }) }
    all {
      r.phase == "giving-up",
      pickable(st, r.node, heir),
      s' = if (r.holds and GIVEUP_CHECKS_GRANT) release(st, j, heir)
           else if (RELEASE_ON_REJECT) release(st, j, heir)
           else st,
    }
  }

  action crash = {
    nondet node = NODES.oneOf()
    val gone = TASKS.filter(j => s.t.get(j).node == node
                 and Set("checked", "waiting", "giving-up", "running").contains(s.t.get(j).phase))
    all {
      s.crashesLeft > 0, gone != Set(),
      s' = { ...s, crashesLeft: s.crashesLeft - 1,
             t: TASKS.mapBy(j => {
               val r = s.t.get(j)
               if (gone.contains(j))
                 { ...r, phase: "dead", holds: false, exec: r.exec and REMOTE_OUTLIVES,
                   row: r.row and DURABLE }
               else if (r.node == node and not(DURABLE)) { ...r, row: false }
               else r }),
             // 放内存的：这个实例的在用数跟着进程一起没了
             used: if (DURABLE) s.used else s.used.set(scopeOf(node), 0) },
    }
  }

  // 进程没了，调出去的那件事后来自己结束了
  action remoteDone = {
    nondet j = TASKS.oneOf()
    val r = s.t.get(j)
    all { r.phase == "dead", r.exec, s' = { ...s, t: s.t.set(j, { ...r, exec: false }) } }
  }

  // 占位过期。持有者可能已经没了，也可能只是卡住了
  action expire = {
    nondet j = TASKS.oneOf()
    nondet heir = TASKS.oneOf()
    val r = s.t.get(j)
    val sc = scopeOf(r.node)
    val st = { ...s, t: s.t.set(j, { ...r, row: false, stale: r.phase == "running" }),
               used: s.used.set(sc, s.used.get(sc) - 1) }
    all {
      LEASE, r.row,
      pickable(st, r.node, heir),
      s' = if (WAKE_ON_RECLAIM) handOff(st, sc, heir) else st,
    }
  }

  // 被收回名额的旧持有者醒来写数据
  action staleWrite = {
    nondet j = TASKS.oneOf()
    val r = s.t.get(j)
    all {
      r.phase == "running", r.stale, not(FENCE), not(s.staleWrote),
      s' = { ...s, staleWrote: true },
    }
  }

  action resize = {
    nondet a = TASKS.oneOf()
    nondet b = TASKS.oneOf()
    val st = { ...s, limit: NEW_LIMIT }
    val st1 = if (WAKE_ON_GROW and NEW_LIMIT > s.limit)
                TASKS.fold(st, (acc, j) => handOff(acc, scopeOf(acc.t.get(j).node), j))
              else st
    all { NEW_LIMIT > 0, s.limit != NEW_LIMIT, s' = st1 }
  }

  // 被保护的操作里又进同一个闸：满了就是拿着名额等名额
  action reenter = {
    nondet j = TASKS.oneOf()
    val r = s.t.get(j)
    all {
      REENTRANT, r.phase == "running", not(hasRoom(s, scopeOf(r.node))),
      s' = { ...s, selfWait: true },
    }
  }

  action step = any {
    arrive, takeStep, complete, overdue, giveUp, leave, crash, remoteDone, expire,
    staleWrite, resize, reenter, all { s' = s },
  }

  // ───────────── 规则 ─────────────

  /// R1、R4、R7、R8、R10：已经有上限那么多件在做时，不再让新的开做
  val neverStartOverLimit = not(s.overStart)
  /// R2、R3：在用数不会比真正占着的少（多还、错还都会让它变少）
  val countNotBelowHolders = scopes.forall(x =>
    s.used.get(x) >= TASKS.filter(j => s.t.get(j).row and scopeOf(s.t.get(j).node) == x).size())
  /// R3、R4、R13：走了的（做完、被拒）不再占着；进程没了还占着的，得有期限能收回
  val noLeakedPermit = TASKS.forall(j => {
    val r = s.t.get(j)
    and {
      Set("done", "rejected").contains(r.phase) implies not(r.row),
      (r.phase == "dead" and r.row) implies LEASE,
    }
  })
  /// R5：有空名额时没有人在干等
  val noIdleSlotWithWaiter = scopes.forall(x =>
    s.used.get(x) < s.limit implies
      waiters(s, x).filter(j => s.t.get(j).phase == "waiting") == Set())
  /// R9：排队的不超过 1 个（这里业务填的上限就是 1）
  val queueBounded = scopes.forall(x => waiters(s, x).size() <= 1)
  /// R12：不会自己等自己
  val noSelfWait = not(s.selfWait)
  /// R13：名额被收回的旧持有者写不进去
  val staleCannotWrite = not(s.staleWrote)

  val allRules = and {
    neverStartOverLimit, countNotBelowHolders, noLeakedPermit, noIdleSlotWithWaiter,
    queueBounded, noSelfWait, staleCannotWrite,
  }
}

// ───────────── 几种落地方式，各查一遍（S48） ─────────────

// 推荐落地：两个实例共用一份、一步占上、每条出口归还、限时排队
module S48_ok {
  import ConcurrencyPermits(
    LIMIT = 1, NEW_LIMIT = 0, TASKS = Set("事1", "事2", "事3"), NODES = Set("实例一", "实例二"),
    ON_FULL = "wait", MAX_WAITERS = 1, WAIT_LIMITED = true, REENTRANT = false,
    ATOMIC_ACQUIRE = true, COUNT_SHARED = true, RELEASE_ON_FAIL = true, RELEASE_ON_REJECT = false,
    RELEASE_BY_OWNER = true, RELEASE_AT = "work-done", GIVEUP_CHECKS_GRANT = true,
    WAKE_ON_GROW = true, WAKE_ON_RECLAIM = true, HANDOFF_CHECKS_LIMIT = true, COMPARE = "below",
    OVERDUE_RECLAIMS = false, CRASHES = 0, DURABLE = true, LEASE = false, REMOTE_OUTLIVES = false,
    FENCE = true, SAME_TXN = false).*
}

// 运行中把上限从 2 调到 1
module S48_resize_ok {
  import ConcurrencyPermits(
    LIMIT = 2, NEW_LIMIT = 1, TASKS = Set("事1", "事2", "事3"), NODES = Set("实例一"), ON_FULL = "wait",
    MAX_WAITERS = 1, WAIT_LIMITED = true, REENTRANT = false, ATOMIC_ACQUIRE = true,
    COUNT_SHARED = true, RELEASE_ON_FAIL = true, RELEASE_ON_REJECT = false, RELEASE_BY_OWNER = true,
    RELEASE_AT = "work-done", GIVEUP_CHECKS_GRANT = true, WAKE_ON_GROW = true,
    WAKE_ON_RECLAIM = true, HANDOFF_CHECKS_LIMIT = true, COMPARE = "below",
    OVERDUE_RECLAIMS = false, CRASHES = 0, DURABLE = true, LEASE = false, REMOTE_OUTLIVES = false,
    FENCE = true, SAME_TXN = false).*
}

// 运行中把上限从 1 调到 2，调大时叫醒排队的
module S48_grow_ok {
  import ConcurrencyPermits(
    LIMIT = 1, NEW_LIMIT = 2, TASKS = Set("事1", "事2", "事3"), NODES = Set("实例一"), ON_FULL = "wait",
    MAX_WAITERS = 1, WAIT_LIMITED = true, REENTRANT = false, ATOMIC_ACQUIRE = true,
    COUNT_SHARED = true, RELEASE_ON_FAIL = true, RELEASE_ON_REJECT = false, RELEASE_BY_OWNER = true,
    RELEASE_AT = "work-done", GIVEUP_CHECKS_GRANT = true, WAKE_ON_GROW = true,
    WAKE_ON_RECLAIM = true, HANDOFF_CHECKS_LIMIT = true, COMPARE = "below",
    OVERDUE_RECLAIMS = false, CRASHES = 0, DURABLE = true, LEASE = false, REMOTE_OUTLIVES = false,
    FENCE = true, SAME_TXN = false).*
}

// 占位带期限、按持有者归还、收回时叫醒、挡住旧持有者的写入（不查超额：过期不证明停了）
module S48_lease_ok {
  import ConcurrencyPermits(
    LIMIT = 1, NEW_LIMIT = 0, TASKS = Set("事1", "事2", "事3"), NODES = Set("实例一", "实例二"),
    ON_FULL = "wait", MAX_WAITERS = 1, WAIT_LIMITED = true, REENTRANT = false,
    ATOMIC_ACQUIRE = true, COUNT_SHARED = true, RELEASE_ON_FAIL = true, RELEASE_ON_REJECT = false,
    RELEASE_BY_OWNER = true, RELEASE_AT = "work-done", GIVEUP_CHECKS_GRANT = true,
    WAKE_ON_GROW = true, WAKE_ON_RECLAIM = true, HANDOFF_CHECKS_LIMIT = true, COMPARE = "below",
    OVERDUE_RECLAIMS = false, CRASHES = 1, DURABLE = true, LEASE = true, REMOTE_OUTLIVES = false,
    FENCE = true, SAME_TXN = false).*
}

// 坏的：先数有几个在用，再占
module S48_check_then_take {
  import ConcurrencyPermits(
    LIMIT = 1, NEW_LIMIT = 0, TASKS = Set("事1", "事2", "事3"), NODES = Set("实例一"), ON_FULL = "reject",
    MAX_WAITERS = 1, WAIT_LIMITED = true, REENTRANT = false, ATOMIC_ACQUIRE = false,
    COUNT_SHARED = true, RELEASE_ON_FAIL = true, RELEASE_ON_REJECT = false, RELEASE_BY_OWNER = true,
    RELEASE_AT = "work-done", GIVEUP_CHECKS_GRANT = true, WAKE_ON_GROW = true,
    WAKE_ON_RECLAIM = true, HANDOFF_CHECKS_LIMIT = true, COMPARE = "below",
    OVERDUE_RECLAIMS = false, CRASHES = 0, DURABLE = true, LEASE = false, REMOTE_OUTLIVES = false,
    FENCE = true, SAME_TXN = false).*
}

// 坏的：两个实例各算各的（两个入口各建一把闸是同一回事）
module S48_per_node {
  import ConcurrencyPermits(
    LIMIT = 1, NEW_LIMIT = 0, TASKS = Set("事1", "事2", "事3"), NODES = Set("实例一", "实例二"),
    ON_FULL = "reject", MAX_WAITERS = 1, WAIT_LIMITED = true, REENTRANT = false,
    ATOMIC_ACQUIRE = true, COUNT_SHARED = false, RELEASE_ON_FAIL = true, RELEASE_ON_REJECT = false,
    RELEASE_BY_OWNER = true, RELEASE_AT = "work-done", GIVEUP_CHECKS_GRANT = true,
    WAKE_ON_GROW = true, WAKE_ON_RECLAIM = true, HANDOFF_CHECKS_LIMIT = true, COMPARE = "below",
    OVERDUE_RECLAIMS = false, CRASHES = 0, DURABLE = true, LEASE = false, REMOTE_OUTLIVES = false,
    FENCE = true, SAME_TXN = false).*
}

// 坏的：只有做成功才还
module S48_no_release_on_fail {
  import ConcurrencyPermits(
    LIMIT = 1, NEW_LIMIT = 0, TASKS = Set("事1", "事2", "事3"), NODES = Set("实例一"), ON_FULL = "reject",
    MAX_WAITERS = 1, WAIT_LIMITED = true, REENTRANT = false, ATOMIC_ACQUIRE = true,
    COUNT_SHARED = true, RELEASE_ON_FAIL = false, RELEASE_ON_REJECT = false,
    RELEASE_BY_OWNER = true, RELEASE_AT = "work-done", GIVEUP_CHECKS_GRANT = true,
    WAKE_ON_GROW = true, WAKE_ON_RECLAIM = true, HANDOFF_CHECKS_LIMIT = true, COMPARE = "below",
    OVERDUE_RECLAIMS = false, CRASHES = 0, DURABLE = true, LEASE = false, REMOTE_OUTLIVES = false,
    FENCE = true, SAME_TXN = false).*
}

// 坏的：没占到的那条路也归还
module S48_release_on_reject {
  import ConcurrencyPermits(
    LIMIT = 1, NEW_LIMIT = 0, TASKS = Set("事1", "事2", "事3"), NODES = Set("实例一"), ON_FULL = "reject",
    MAX_WAITERS = 1, WAIT_LIMITED = true, REENTRANT = false, ATOMIC_ACQUIRE = true,
    COUNT_SHARED = true, RELEASE_ON_FAIL = true, RELEASE_ON_REJECT = true, RELEASE_BY_OWNER = false,
    RELEASE_AT = "work-done", GIVEUP_CHECKS_GRANT = true, WAKE_ON_GROW = true,
    WAKE_ON_RECLAIM = true, HANDOFF_CHECKS_LIMIT = true, COMPARE = "below",
    OVERDUE_RECLAIMS = false, CRASHES = 0, DURABLE = true, LEASE = false, REMOTE_OUTLIVES = false,
    FENCE = true, SAME_TXN = false).*
}

// 坏的：超时处理还一次，做完又还一次，不认是不是自己的
module S48_double_release {
  import ConcurrencyPermits(
    LIMIT = 2, NEW_LIMIT = 0, TASKS = Set("事1", "事2", "事3"), NODES = Set("实例一"), ON_FULL = "reject",
    MAX_WAITERS = 1, WAIT_LIMITED = true, REENTRANT = false, ATOMIC_ACQUIRE = true,
    COUNT_SHARED = true, RELEASE_ON_FAIL = true, RELEASE_ON_REJECT = false,
    RELEASE_BY_OWNER = false, RELEASE_AT = "work-done", GIVEUP_CHECKS_GRANT = true,
    WAKE_ON_GROW = true, WAKE_ON_RECLAIM = true, HANDOFF_CHECKS_LIMIT = true, COMPARE = "below",
    OVERDUE_RECLAIMS = true, CRASHES = 0, DURABLE = true, LEASE = false, REMOTE_OUTLIVES = false,
    FENCE = true, SAME_TXN = false).*
}

// 坏的：超时就把名额收回给别人
module S48_overdue_reclaim {
  import ConcurrencyPermits(
    LIMIT = 1, NEW_LIMIT = 0, TASKS = Set("事1", "事2", "事3"), NODES = Set("实例一"), ON_FULL = "reject",
    MAX_WAITERS = 1, WAIT_LIMITED = true, REENTRANT = false, ATOMIC_ACQUIRE = true,
    COUNT_SHARED = true, RELEASE_ON_FAIL = true, RELEASE_ON_REJECT = false, RELEASE_BY_OWNER = true,
    RELEASE_AT = "work-done", GIVEUP_CHECKS_GRANT = true, WAKE_ON_GROW = true,
    WAKE_ON_RECLAIM = true, HANDOFF_CHECKS_LIMIT = true, COMPARE = "below", OVERDUE_RECLAIMS = true,
    CRASHES = 0, DURABLE = true, LEASE = false, REMOTE_OUTLIVES = false, FENCE = true,
    SAME_TXN = false).*
}

// 坏的：活交出去就归还
module S48_release_at_submit {
  import ConcurrencyPermits(
    LIMIT = 1, NEW_LIMIT = 0, TASKS = Set("事1", "事2", "事3"), NODES = Set("实例一"), ON_FULL = "reject",
    MAX_WAITERS = 1, WAIT_LIMITED = true, REENTRANT = false, ATOMIC_ACQUIRE = true,
    COUNT_SHARED = true, RELEASE_ON_FAIL = true, RELEASE_ON_REJECT = false, RELEASE_BY_OWNER = true,
    RELEASE_AT = "submit", GIVEUP_CHECKS_GRANT = true, WAKE_ON_GROW = true, WAKE_ON_RECLAIM = true,
    HANDOFF_CHECKS_LIMIT = true, COMPARE = "below", OVERDUE_RECLAIMS = false, CRASHES = 0,
    DURABLE = true, LEASE = false, REMOTE_OUTLIVES = false, FENCE = true, SAME_TXN = false).*
}

// 坏的：排队不设上限、等待不限时
module S48_unbounded_queue {
  import ConcurrencyPermits(
    LIMIT = 1, NEW_LIMIT = 0, TASKS = Set("事1", "事2", "事3"), NODES = Set("实例一"), ON_FULL = "wait",
    MAX_WAITERS = -1, WAIT_LIMITED = false, REENTRANT = false, ATOMIC_ACQUIRE = true,
    COUNT_SHARED = true, RELEASE_ON_FAIL = true, RELEASE_ON_REJECT = false, RELEASE_BY_OWNER = true,
    RELEASE_AT = "work-done", GIVEUP_CHECKS_GRANT = true, WAKE_ON_GROW = true,
    WAKE_ON_RECLAIM = true, HANDOFF_CHECKS_LIMIT = true, COMPARE = "below",
    OVERDUE_RECLAIMS = false, CRASHES = 0, DURABLE = true, LEASE = false, REMOTE_OUTLIVES = false,
    FENCE = true, SAME_TXN = false).*
}

// 坏的：等的人放弃时不看名额是否已经交给它
module S48_giveup_after_grant {
  import ConcurrencyPermits(
    LIMIT = 1, NEW_LIMIT = 0, TASKS = Set("事1", "事2", "事3"), NODES = Set("实例一"), ON_FULL = "wait",
    MAX_WAITERS = 1, WAIT_LIMITED = true, REENTRANT = false, ATOMIC_ACQUIRE = true,
    COUNT_SHARED = true, RELEASE_ON_FAIL = true, RELEASE_ON_REJECT = false, RELEASE_BY_OWNER = true,
    RELEASE_AT = "work-done", GIVEUP_CHECKS_GRANT = false, WAKE_ON_GROW = true,
    WAKE_ON_RECLAIM = true, HANDOFF_CHECKS_LIMIT = true, COMPARE = "below",
    OVERDUE_RECLAIMS = false, CRASHES = 0, DURABLE = true, LEASE = false, REMOTE_OUTLIVES = false,
    FENCE = true, SAME_TXN = false).*
}

// 坏的：调大上限不叫醒排队的
module S48_grow_no_wake {
  import ConcurrencyPermits(
    LIMIT = 1, NEW_LIMIT = 2, TASKS = Set("事1", "事2", "事3"), NODES = Set("实例一"), ON_FULL = "wait",
    MAX_WAITERS = 1, WAIT_LIMITED = true, REENTRANT = false, ATOMIC_ACQUIRE = true,
    COUNT_SHARED = true, RELEASE_ON_FAIL = true, RELEASE_ON_REJECT = false, RELEASE_BY_OWNER = true,
    RELEASE_AT = "work-done", GIVEUP_CHECKS_GRANT = true, WAKE_ON_GROW = false,
    WAKE_ON_RECLAIM = true, HANDOFF_CHECKS_LIMIT = true, COMPARE = "below",
    OVERDUE_RECLAIMS = false, CRASHES = 0, DURABLE = true, LEASE = false, REMOTE_OUTLIVES = false,
    FENCE = true, SAME_TXN = false).*
}

// 坏的：调小以后归还时照样直接交给下一个
module S48_handoff_ignores_limit {
  import ConcurrencyPermits(
    LIMIT = 2, NEW_LIMIT = 1, TASKS = Set("事1", "事2", "事3"), NODES = Set("实例一"), ON_FULL = "wait",
    MAX_WAITERS = 1, WAIT_LIMITED = true, REENTRANT = false, ATOMIC_ACQUIRE = true,
    COUNT_SHARED = true, RELEASE_ON_FAIL = true, RELEASE_ON_REJECT = false, RELEASE_BY_OWNER = true,
    RELEASE_AT = "work-done", GIVEUP_CHECKS_GRANT = true, WAKE_ON_GROW = true,
    WAKE_ON_RECLAIM = true, HANDOFF_CHECKS_LIMIT = false, COMPARE = "below",
    OVERDUE_RECLAIMS = false, CRASHES = 0, DURABLE = true, LEASE = false, REMOTE_OUTLIVES = false,
    FENCE = true, SAME_TXN = false).*
}

// 坏的：判满用「不等于上限」
module S48_compare_not_equal {
  import ConcurrencyPermits(
    LIMIT = 2, NEW_LIMIT = 1, TASKS = Set("事1", "事2", "事3"), NODES = Set("实例一"), ON_FULL = "reject",
    MAX_WAITERS = 1, WAIT_LIMITED = true, REENTRANT = false, ATOMIC_ACQUIRE = true,
    COUNT_SHARED = true, RELEASE_ON_FAIL = true, RELEASE_ON_REJECT = false, RELEASE_BY_OWNER = true,
    RELEASE_AT = "work-done", GIVEUP_CHECKS_GRANT = true, WAKE_ON_GROW = true,
    WAKE_ON_RECLAIM = true, HANDOFF_CHECKS_LIMIT = true, COMPARE = "not-equal",
    OVERDUE_RECLAIMS = false, CRASHES = 0, DURABLE = true, LEASE = false, REMOTE_OUTLIVES = false,
    FENCE = true, SAME_TXN = false).*
}

// 坏的：名额只在内存，进程没了，调出去的事还在跑
module S48_memory_crash {
  import ConcurrencyPermits(
    LIMIT = 1, NEW_LIMIT = 0, TASKS = Set("事1", "事2", "事3"), NODES = Set("实例一", "实例二"),
    ON_FULL = "reject", MAX_WAITERS = 1, WAIT_LIMITED = true, REENTRANT = false,
    ATOMIC_ACQUIRE = true, COUNT_SHARED = true, RELEASE_ON_FAIL = true, RELEASE_ON_REJECT = false,
    RELEASE_BY_OWNER = true, RELEASE_AT = "work-done", GIVEUP_CHECKS_GRANT = true,
    WAKE_ON_GROW = true, WAKE_ON_RECLAIM = true, HANDOFF_CHECKS_LIMIT = true, COMPARE = "below",
    OVERDUE_RECLAIMS = false, CRASHES = 1, DURABLE = false, LEASE = false, REMOTE_OUTLIVES = true,
    FENCE = true, SAME_TXN = false).*
}

// 坏的：名额落盘但不带期限
module S48_no_lease {
  import ConcurrencyPermits(
    LIMIT = 1, NEW_LIMIT = 0, TASKS = Set("事1", "事2", "事3"), NODES = Set("实例一"), ON_FULL = "reject",
    MAX_WAITERS = 1, WAIT_LIMITED = true, REENTRANT = false, ATOMIC_ACQUIRE = true,
    COUNT_SHARED = true, RELEASE_ON_FAIL = true, RELEASE_ON_REJECT = false, RELEASE_BY_OWNER = true,
    RELEASE_AT = "work-done", GIVEUP_CHECKS_GRANT = true, WAKE_ON_GROW = true,
    WAKE_ON_RECLAIM = true, HANDOFF_CHECKS_LIMIT = true, COMPARE = "below",
    OVERDUE_RECLAIMS = false, CRASHES = 1, DURABLE = true, LEASE = false, REMOTE_OUTLIVES = false,
    FENCE = true, SAME_TXN = false).*
}

// 带期限：过期时原来那个可能还在做，实际在做的超过上限
module S48_lease_expires_live {
  import ConcurrencyPermits(
    LIMIT = 1, NEW_LIMIT = 0, TASKS = Set("事1", "事2", "事3"), NODES = Set("实例一"), ON_FULL = "reject",
    MAX_WAITERS = 1, WAIT_LIMITED = true, REENTRANT = false, ATOMIC_ACQUIRE = true,
    COUNT_SHARED = true, RELEASE_ON_FAIL = true, RELEASE_ON_REJECT = false, RELEASE_BY_OWNER = true,
    RELEASE_AT = "work-done", GIVEUP_CHECKS_GRANT = true, WAKE_ON_GROW = true,
    WAKE_ON_RECLAIM = true, HANDOFF_CHECKS_LIMIT = true, COMPARE = "below",
    OVERDUE_RECLAIMS = false, CRASHES = 0, DURABLE = true, LEASE = true, REMOTE_OUTLIVES = false,
    FENCE = true, SAME_TXN = false).*
}

// 坏的：过期后旧持有者醒来照样归还，不认编号
module S48_lease_release_any {
  import ConcurrencyPermits(
    LIMIT = 1, NEW_LIMIT = 0, TASKS = Set("事1", "事2", "事3"), NODES = Set("实例一"), ON_FULL = "reject",
    MAX_WAITERS = 1, WAIT_LIMITED = true, REENTRANT = false, ATOMIC_ACQUIRE = true,
    COUNT_SHARED = true, RELEASE_ON_FAIL = true, RELEASE_ON_REJECT = false,
    RELEASE_BY_OWNER = false, RELEASE_AT = "work-done", GIVEUP_CHECKS_GRANT = true,
    WAKE_ON_GROW = true, WAKE_ON_RECLAIM = true, HANDOFF_CHECKS_LIMIT = true, COMPARE = "below",
    OVERDUE_RECLAIMS = false, CRASHES = 0, DURABLE = true, LEASE = true, REMOTE_OUTLIVES = false,
    FENCE = true, SAME_TXN = false).*
}

// 坏的：过期收回名额但不叫醒排队的
module S48_reclaim_no_wake {
  import ConcurrencyPermits(
    LIMIT = 1, NEW_LIMIT = 0, TASKS = Set("事1", "事2", "事3"), NODES = Set("实例一"), ON_FULL = "wait",
    MAX_WAITERS = 1, WAIT_LIMITED = true, REENTRANT = false, ATOMIC_ACQUIRE = true,
    COUNT_SHARED = true, RELEASE_ON_FAIL = true, RELEASE_ON_REJECT = false, RELEASE_BY_OWNER = true,
    RELEASE_AT = "work-done", GIVEUP_CHECKS_GRANT = true, WAKE_ON_GROW = true,
    WAKE_ON_RECLAIM = false, HANDOFF_CHECKS_LIMIT = true, COMPARE = "below",
    OVERDUE_RECLAIMS = false, CRASHES = 0, DURABLE = true, LEASE = true, REMOTE_OUTLIVES = false,
    FENCE = true, SAME_TXN = false).*
}

// 坏的：旧持有者的写入挡不住
module S48_no_fence {
  import ConcurrencyPermits(
    LIMIT = 1, NEW_LIMIT = 0, TASKS = Set("事1", "事2", "事3"), NODES = Set("实例一"), ON_FULL = "reject",
    MAX_WAITERS = 1, WAIT_LIMITED = true, REENTRANT = false, ATOMIC_ACQUIRE = true,
    COUNT_SHARED = true, RELEASE_ON_FAIL = true, RELEASE_ON_REJECT = false, RELEASE_BY_OWNER = true,
    RELEASE_AT = "work-done", GIVEUP_CHECKS_GRANT = true, WAKE_ON_GROW = true,
    WAKE_ON_RECLAIM = true, HANDOFF_CHECKS_LIMIT = true, COMPARE = "below",
    OVERDUE_RECLAIMS = false, CRASHES = 0, DURABLE = true, LEASE = true, REMOTE_OUTLIVES = false,
    FENCE = false, SAME_TXN = false).*
}

// 坏的：占名额和业务写在同一个事务里，又没有锁挡并发
module S48_same_txn {
  import ConcurrencyPermits(
    LIMIT = 1, NEW_LIMIT = 0, TASKS = Set("事1", "事2", "事3"), NODES = Set("实例一"), ON_FULL = "reject",
    MAX_WAITERS = 1, WAIT_LIMITED = true, REENTRANT = false, ATOMIC_ACQUIRE = true,
    COUNT_SHARED = true, RELEASE_ON_FAIL = true, RELEASE_ON_REJECT = false, RELEASE_BY_OWNER = true,
    RELEASE_AT = "work-done", GIVEUP_CHECKS_GRANT = true, WAKE_ON_GROW = true,
    WAKE_ON_RECLAIM = true, HANDOFF_CHECKS_LIMIT = true, COMPARE = "below",
    OVERDUE_RECLAIMS = false, CRASHES = 0, DURABLE = true, LEASE = false, REMOTE_OUTLIVES = false,
    FENCE = true, SAME_TXN = true).*
}

// 坏的：被保护的操作里又进同一个闸
module S48_reentrant {
  import ConcurrencyPermits(
    LIMIT = 1, NEW_LIMIT = 0, TASKS = Set("事1", "事2", "事3"), NODES = Set("实例一"), ON_FULL = "reject",
    MAX_WAITERS = 1, WAIT_LIMITED = true, REENTRANT = true, ATOMIC_ACQUIRE = true,
    COUNT_SHARED = true, RELEASE_ON_FAIL = true, RELEASE_ON_REJECT = false, RELEASE_BY_OWNER = true,
    RELEASE_AT = "work-done", GIVEUP_CHECKS_GRANT = true, WAKE_ON_GROW = true,
    WAKE_ON_RECLAIM = true, HANDOFF_CHECKS_LIMIT = true, COMPARE = "below",
    OVERDUE_RECLAIMS = false, CRASHES = 0, DURABLE = true, LEASE = false, REMOTE_OUTLIVES = false,
    FENCE = true, SAME_TXN = false).*
}

// ═════════════════════════════════════════════════════════════════════════════
// 变体 S49：硬上限
//
// 一次操作处理一份外来的内容：两个小清单，加起来几条。上限管两个清单的总条数。
// 做完全部、检查全过，结果才让外面看见。
// ═════════════════════════════════════════════════════════════════════════════

module HardCap {

  // ───────────── 业务填的（扩展点） ─────────────

  const LIMIT: int                // 总条数上限
  // 可能送来的内容：第一个清单几条、第二个几条、对方声明总共几条（-1 表示没声明）
  const INPUTS: Set[{ a: int, b: int, declared: int }]
  const OPS: int                  // 连着来几次操作
  const NODE_LIMITS: Set[int]     // 各实例实际配的上限

  // ───────────── 落地时要定的事 ─────────────

  const PRECHECK: bool            // 开工前拿声明的条数先查
  const TRUST_DECLARED: bool      // 声明的没超就不边做边数了
  const EQUAL_PASSES: bool        // 恰好等于上限算过
  const COUNTER: str              // "per-op"：一次操作一个；"per-list"：每个清单重新数；"never-reset"：跨操作接着数
  const ON_OVER: str              // "reject" 整次作废；"truncate" 截断照做
  const EFFECT: str               // "after-all"：全过了才让外面看见；"as-you-go"：做一条生效一条
  const UNDO_ON_REJECT: bool      // 超限时把已生效的撤掉
  const SWITCH_ATOMIC: bool       // 暂存的结果一步切换成生效
  const CALLER_SWALLOWS: bool     // 调用方把超限当成「条件不成立」继续往下走
  const RETRY_OVER: bool          // 任务重试超限的操作
  // 长操作中途存什么（进程没了从哪接着做）：
  //   "nothing"  什么都不存，整次重来
  //   "progress" 只存做到第几条
  //   "count-then-progress" / "progress-then-count"  两样分两步存
  //   "together" 两样一步存
  const SAVE: str
  const CRASHES: int

  // ───────────── 状态 ─────────────

  type Input = { a: int, b: int, declared: int }
  type State = {
    phase: str,          // idle / running / saving / switching / ok / over
    opsLeft: int,
    input: Input,
    cap: int,            // 这次用的上限
    pos: int,            // 做到第几条
    count: int,          // 计数器
    visible: int,        // 外面看得见几条
    savedPos: int,
    savedCount: int,
    crashesLeft: int,
    advanced: bool,      // 调用方是否继续往下走了
    retried: bool,
    verdicts: Set[(Input, str)],
  }

  var s: State

  pure val wellFormed = LIMIT > 0 and NODE_LIMITS.forall(x => x > 0)

  // ───────────── 框架：固定的流程 ─────────────

  pure def total(i: Input): int = i.a + i.b
  pure def isOver(n: int, cap: int): bool = if (EQUAL_PASSES) n > cap else n >= cap

  action init = s' = {
    phase: "idle", opsLeft: OPS, input: { a: 0, b: 0, declared: -1 }, cap: LIMIT,
    pos: 0, count: 0, visible: 0, savedPos: 0, savedCount: 0,
    crashesLeft: CRASHES, advanced: false, retried: false, verdicts: Set(),
  }

  pure def rejectOp(st: State): State = {
    ...st, phase: "over",
    visible: if (UNDO_ON_REJECT or EFFECT == "after-all") 0 else st.visible,
    advanced: CALLER_SWALLOWS,
    verdicts: st.verdicts.union(Set((st.input, "over"))),
  }

  // 一次新的操作（上一次已经结束）
  action start = {
    nondet input = INPUTS.oneOf()
    nondet cap = NODE_LIMITS.oneOf()
    val st = { ...s, phase: "running", opsLeft: s.opsLeft - 1, input: input, cap: cap,
               pos: 0, count: if (COUNTER == "never-reset") s.count else 0,
               visible: 0, savedPos: 0, savedCount: 0, advanced: false, retried: false }
    all {
      s.opsLeft > 0, Set("idle", "ok", "over").contains(s.phase),
      s' = if (PRECHECK and input.declared >= 0 and isOver(input.declared, cap)) rejectOp(st)
           else st,
    }
  }

  // 做一条：最底层的必经点
  action work = {
    val base = if (COUNTER == "per-list" and s.pos == s.input.a) 0 else s.count
    val n = base + 1
    val skip = TRUST_DECLARED and s.input.declared >= 0 and not(isOver(s.input.declared, s.cap))
    all {
      s.phase == "running", s.pos < total(s.input),
      s' = if (not(skip) and isOver(n, s.cap)) {
             if (ON_OVER == "reject") rejectOp(s)
             else // 截断：把做过的这些当成全部结果
               { ...s, phase: "ok", visible: s.pos, advanced: true,
                 verdicts: s.verdicts.union(Set((s.input, "ok"))) }
           }
           else { ...s, pos: s.pos + 1, count: n,
                  visible: if (EFFECT == "as-you-go") s.visible + 1 else s.visible,
                  phase: if (SAVE == "nothing") "running" else "saving" },
    }
  }

  // 存进度。分两步存的写法，先存一样，再存另一样
  action save = all {
    s.phase == "saving",
    s' = if (SAVE == "progress") { ...s, savedPos: s.pos, phase: "running" }
         else if (SAVE == "together") { ...s, savedPos: s.pos, savedCount: s.count, phase: "running" }
         else if (SAVE == "count-then-progress") {
           if (s.savedCount != s.count) { ...s, savedCount: s.count }
           else { ...s, savedPos: s.pos, phase: "running" }
         }
         else {
           if (s.savedPos != s.pos) { ...s, savedPos: s.pos }
           else { ...s, savedCount: s.count, phase: "running" }
         },
  }

  pure def done(st: State): State = {
    ...st, phase: "ok", advanced: true, visible: total(st.input),
    verdicts: st.verdicts.union(Set((st.input, "ok"))),
  }

  // 全部通过，让结果生效
  action finish = all {
    s.phase == "running", s.pos == total(s.input),
    s' = if (EFFECT == "as-you-go") { ...done(s), visible: s.visible }
         else if (SWITCH_ATOMIC) done(s)
         else { ...s, phase: "switching" },
  }
  action switchOne = all {
    s.phase == "switching",
    s' = if (s.visible < total(s.input)) { ...s, visible: s.visible + 1 } else done(s),
  }

  action crash = all {
    s.crashesLeft > 0, Set("running", "saving", "switching").contains(s.phase),
    s' = { ...s, crashesLeft: s.crashesLeft - 1, phase: "running",
           pos: s.savedPos, count: s.savedCount },
  }

  action retry = all {
    RETRY_OVER, s.phase == "over", not(s.retried),
    s' = { ...s, phase: "running", retried: true, pos: 0, count: 0, savedPos: 0, savedCount: 0 },
  }

  action step = any { start, work, save, finish, switchOne, crash, retry, all { s' = s } }

  // ───────────── 规则 ─────────────

  /// R3、R4、R10、R12：一次操作里实际做过的条数不超过上限
  val workWithinLimit = s.pos <= s.cap
  /// R6：成功就是全部做完，超限就一条都不剩
  val allOrNothing = and {
    s.phase == "ok" implies s.visible == total(s.input),
    s.phase == "over" implies s.visible == 0,
  }
  /// R7：全部通过之前外面什么都看不见
  val noEffectBeforeAllPass = s.visible > 0 implies s.phase == "ok"
  /// R1：没超的不许拒
  val legalAccepted = s.phase == "over" implies total(s.input) > s.cap
  /// R2：声明的大小已经超了的，一条都不做
  val declaredOverDoesNoWork =
    (s.phase == "over" and s.input.declared > s.cap) implies s.pos == 0
  /// R11：超限的单子不往下走
  val overStopsCaller = s.phase == "over" implies not(s.advanced)
  /// 硬规则 9：超限不重试
  val overNotRetried = not(s.retried)
  /// 同样的内容，结果一样
  val sameInputSameVerdict = s.verdicts.forall(v =>
    not(s.verdicts.contains((v._1, "ok")) and s.verdicts.contains((v._1, "over"))))

  val allRules = and {
    workWithinLimit, allOrNothing, noEffectBeforeAllPass, legalAccepted,
    declaredOverDoesNoWork, overStopsCaller, overNotRetried, sameInputSameVerdict,
  }
}

// ───────────── 几种落地方式，各查一遍（S49） ─────────────

// 推荐落地：先查声明、边做边数、一次一个计数器、全过才一步生效
module S49_ok {
  import HardCap(
    LIMIT = 3,
    INPUTS = Set({ a: 2, b: 1, declared: 3 }, { a: 2, b: 2, declared: 4 }, { a: 2, b: 2, declared: -1 }, { a: 2, b: 2, declared: 1 }, { a: 1, b: 1, declared: 2 }),
    OPS = 2, NODE_LIMITS = Set(3), PRECHECK = true, TRUST_DECLARED = false, EQUAL_PASSES = true,
    COUNTER = "per-op", ON_OVER = "reject", EFFECT = "after-all", UNDO_ON_REJECT = true,
    SWITCH_ATOMIC = true, CALLER_SWALLOWS = false, RETRY_OVER = false, SAVE = "nothing",
    CRASHES = 1).*
}

// 长操作分批：进度和计数一步存
module S49_resume_ok {
  import HardCap(
    LIMIT = 3,
    INPUTS = Set({ a: 2, b: 1, declared: 3 }, { a: 2, b: 2, declared: 4 }, { a: 2, b: 2, declared: -1 }, { a: 2, b: 2, declared: 1 }, { a: 1, b: 1, declared: 2 }),
    OPS = 2, NODE_LIMITS = Set(3), PRECHECK = true, TRUST_DECLARED = false, EQUAL_PASSES = true,
    COUNTER = "per-op", ON_OVER = "reject", EFFECT = "after-all", UNDO_ON_REJECT = true,
    SWITCH_ATOMIC = true, CALLER_SWALLOWS = false, RETRY_OVER = false, SAVE = "together",
    CRASHES = 2).*
}

// 坏的：声明的没超就不再数
module S49_trust_declared {
  import HardCap(
    LIMIT = 3,
    INPUTS = Set({ a: 2, b: 1, declared: 3 }, { a: 2, b: 2, declared: 4 }, { a: 2, b: 2, declared: -1 }, { a: 2, b: 2, declared: 1 }, { a: 1, b: 1, declared: 2 }),
    OPS = 2, NODE_LIMITS = Set(3), PRECHECK = true, TRUST_DECLARED = true, EQUAL_PASSES = true,
    COUNTER = "per-op", ON_OVER = "reject", EFFECT = "after-all", UNDO_ON_REJECT = true,
    SWITCH_ATOMIC = true, CALLER_SWALLOWS = false, RETRY_OVER = false, SAVE = "nothing",
    CRASHES = 0).*
}

// 坏的：声明超了也照样开工
module S49_no_precheck {
  import HardCap(
    LIMIT = 3,
    INPUTS = Set({ a: 2, b: 1, declared: 3 }, { a: 2, b: 2, declared: 4 }, { a: 2, b: 2, declared: -1 }, { a: 2, b: 2, declared: 1 }, { a: 1, b: 1, declared: 2 }),
    OPS = 2, NODE_LIMITS = Set(3), PRECHECK = false, TRUST_DECLARED = false, EQUAL_PASSES = true,
    COUNTER = "per-op", ON_OVER = "reject", EFFECT = "after-all", UNDO_ON_REJECT = true,
    SWITCH_ATOMIC = true, CALLER_SWALLOWS = false, RETRY_OVER = false, SAVE = "nothing",
    CRASHES = 0).*
}

// 坏的：恰好等于上限被拒
module S49_equal_rejected {
  import HardCap(
    LIMIT = 3,
    INPUTS = Set({ a: 2, b: 1, declared: 3 }, { a: 2, b: 2, declared: 4 }, { a: 2, b: 2, declared: -1 }, { a: 2, b: 2, declared: 1 }, { a: 1, b: 1, declared: 2 }),
    OPS = 2, NODE_LIMITS = Set(3), PRECHECK = true, TRUST_DECLARED = false, EQUAL_PASSES = false,
    COUNTER = "per-op", ON_OVER = "reject", EFFECT = "after-all", UNDO_ON_REJECT = true,
    SWITCH_ATOMIC = true, CALLER_SWALLOWS = false, RETRY_OVER = false, SAVE = "nothing",
    CRASHES = 0).*
}

// 坏的：嵌套的每个清单重新从零数
module S49_counter_per_list {
  import HardCap(
    LIMIT = 3,
    INPUTS = Set({ a: 2, b: 1, declared: 3 }, { a: 2, b: 2, declared: 4 }, { a: 2, b: 2, declared: -1 }, { a: 2, b: 2, declared: 1 }, { a: 1, b: 1, declared: 2 }),
    OPS = 2, NODE_LIMITS = Set(3), PRECHECK = true, TRUST_DECLARED = false, EQUAL_PASSES = true,
    COUNTER = "per-list", ON_OVER = "reject", EFFECT = "after-all", UNDO_ON_REJECT = true,
    SWITCH_ATOMIC = true, CALLER_SWALLOWS = false, RETRY_OVER = false, SAVE = "nothing",
    CRASHES = 0).*
}

// 坏的：计数器跨操作不清零
module S49_counter_reused {
  import HardCap(
    LIMIT = 3,
    INPUTS = Set({ a: 2, b: 1, declared: 3 }, { a: 2, b: 2, declared: 4 }, { a: 2, b: 2, declared: -1 }, { a: 2, b: 2, declared: 1 }, { a: 1, b: 1, declared: 2 }),
    OPS = 2, NODE_LIMITS = Set(3), PRECHECK = true, TRUST_DECLARED = false, EQUAL_PASSES = true,
    COUNTER = "never-reset", ON_OVER = "reject", EFFECT = "after-all", UNDO_ON_REJECT = true,
    SWITCH_ATOMIC = true, CALLER_SWALLOWS = false, RETRY_OVER = false, SAVE = "nothing",
    CRASHES = 0).*
}

// 坏的：超了只截断，当成成功
module S49_truncate {
  import HardCap(
    LIMIT = 3,
    INPUTS = Set({ a: 2, b: 1, declared: 3 }, { a: 2, b: 2, declared: 4 }, { a: 2, b: 2, declared: -1 }, { a: 2, b: 2, declared: 1 }, { a: 1, b: 1, declared: 2 }),
    OPS = 2, NODE_LIMITS = Set(3), PRECHECK = true, TRUST_DECLARED = false, EQUAL_PASSES = true,
    COUNTER = "per-op", ON_OVER = "truncate", EFFECT = "after-all", UNDO_ON_REJECT = true,
    SWITCH_ATOMIC = true, CALLER_SWALLOWS = false, RETRY_OVER = false, SAVE = "nothing",
    CRASHES = 0).*
}

// 坏的：做一条生效一条，超限时再撤
module S49_as_you_go {
  import HardCap(
    LIMIT = 3,
    INPUTS = Set({ a: 2, b: 1, declared: 3 }, { a: 2, b: 2, declared: 4 }, { a: 2, b: 2, declared: -1 }, { a: 2, b: 2, declared: 1 }, { a: 1, b: 1, declared: 2 }),
    OPS = 2, NODE_LIMITS = Set(3), PRECHECK = true, TRUST_DECLARED = false, EQUAL_PASSES = true,
    COUNTER = "per-op", ON_OVER = "reject", EFFECT = "as-you-go", UNDO_ON_REJECT = true,
    SWITCH_ATOMIC = true, CALLER_SWALLOWS = false, RETRY_OVER = false, SAVE = "nothing",
    CRASHES = 0).*
}

// 坏的：做一条生效一条，超了也不撤
module S49_as_you_go_no_undo {
  import HardCap(
    LIMIT = 3,
    INPUTS = Set({ a: 2, b: 1, declared: 3 }, { a: 2, b: 2, declared: 4 }, { a: 2, b: 2, declared: -1 }, { a: 2, b: 2, declared: 1 }, { a: 1, b: 1, declared: 2 }),
    OPS = 2, NODE_LIMITS = Set(3), PRECHECK = true, TRUST_DECLARED = false, EQUAL_PASSES = true,
    COUNTER = "per-op", ON_OVER = "reject", EFFECT = "as-you-go", UNDO_ON_REJECT = false,
    SWITCH_ATOMIC = true, CALLER_SWALLOWS = false, RETRY_OVER = false, SAVE = "nothing",
    CRASHES = 0).*
}

// 坏的：暂存结果一条一条搬过去
module S49_switch_one_by_one {
  import HardCap(
    LIMIT = 3,
    INPUTS = Set({ a: 2, b: 1, declared: 3 }, { a: 2, b: 2, declared: 4 }, { a: 2, b: 2, declared: -1 }, { a: 2, b: 2, declared: 1 }, { a: 1, b: 1, declared: 2 }),
    OPS = 2, NODE_LIMITS = Set(3), PRECHECK = true, TRUST_DECLARED = false, EQUAL_PASSES = true,
    COUNTER = "per-op", ON_OVER = "reject", EFFECT = "after-all", UNDO_ON_REJECT = true,
    SWITCH_ATOMIC = false, CALLER_SWALLOWS = false, RETRY_OVER = false, SAVE = "nothing",
    CRASHES = 0).*
}

// 坏的：调用方把超限当成条件不成立，接着走
module S49_swallow {
  import HardCap(
    LIMIT = 3,
    INPUTS = Set({ a: 2, b: 1, declared: 3 }, { a: 2, b: 2, declared: 4 }, { a: 2, b: 2, declared: -1 }, { a: 2, b: 2, declared: 1 }, { a: 1, b: 1, declared: 2 }),
    OPS = 2, NODE_LIMITS = Set(3), PRECHECK = true, TRUST_DECLARED = false, EQUAL_PASSES = true,
    COUNTER = "per-op", ON_OVER = "reject", EFFECT = "after-all", UNDO_ON_REJECT = true,
    SWITCH_ATOMIC = true, CALLER_SWALLOWS = true, RETRY_OVER = false, SAVE = "nothing", CRASHES = 0).*
}

// 坏的：超限的任务照样重试
module S49_retry {
  import HardCap(
    LIMIT = 3,
    INPUTS = Set({ a: 2, b: 1, declared: 3 }, { a: 2, b: 2, declared: 4 }, { a: 2, b: 2, declared: -1 }, { a: 2, b: 2, declared: 1 }, { a: 1, b: 1, declared: 2 }),
    OPS = 2, NODE_LIMITS = Set(3), PRECHECK = true, TRUST_DECLARED = false, EQUAL_PASSES = true,
    COUNTER = "per-op", ON_OVER = "reject", EFFECT = "after-all", UNDO_ON_REJECT = true,
    SWITCH_ATOMIC = true, CALLER_SWALLOWS = false, RETRY_OVER = true, SAVE = "nothing", CRASHES = 0).*
}

// 坏的：两个实例配的上限不一样
module S49_node_limits_differ {
  import HardCap(
    LIMIT = 3,
    INPUTS = Set({ a: 2, b: 1, declared: 3 }, { a: 2, b: 2, declared: 4 }, { a: 2, b: 2, declared: -1 }, { a: 2, b: 2, declared: 1 }, { a: 1, b: 1, declared: 2 }),
    OPS = 2, NODE_LIMITS = Set(3, 4), PRECHECK = true, TRUST_DECLARED = false, EQUAL_PASSES = true,
    COUNTER = "per-op", ON_OVER = "reject", EFFECT = "after-all", UNDO_ON_REJECT = true,
    SWITCH_ATOMIC = true, CALLER_SWALLOWS = false, RETRY_OVER = false, SAVE = "nothing",
    CRASHES = 0).*
}

// 坏的：只存进度，计数重启后从零数
module S49_resume_progress_only {
  import HardCap(
    LIMIT = 3,
    INPUTS = Set({ a: 2, b: 1, declared: 3 }, { a: 2, b: 2, declared: 4 }, { a: 2, b: 2, declared: -1 }, { a: 2, b: 2, declared: 1 }, { a: 1, b: 1, declared: 2 }),
    OPS = 2, NODE_LIMITS = Set(3), PRECHECK = true, TRUST_DECLARED = false, EQUAL_PASSES = true,
    COUNTER = "per-op", ON_OVER = "reject", EFFECT = "after-all", UNDO_ON_REJECT = true,
    SWITCH_ATOMIC = true, CALLER_SWALLOWS = false, RETRY_OVER = false, SAVE = "progress",
    CRASHES = 1).*
}

// 坏的：先存进度后存计数，中间进程没了
module S49_resume_progress_first {
  import HardCap(
    LIMIT = 3,
    INPUTS = Set({ a: 2, b: 1, declared: 3 }, { a: 2, b: 2, declared: 4 }, { a: 2, b: 2, declared: -1 }, { a: 2, b: 2, declared: 1 }, { a: 1, b: 1, declared: 2 }),
    OPS = 2, NODE_LIMITS = Set(3), PRECHECK = true, TRUST_DECLARED = false, EQUAL_PASSES = true,
    COUNTER = "per-op", ON_OVER = "reject", EFFECT = "after-all", UNDO_ON_REJECT = true,
    SWITCH_ATOMIC = true, CALLER_SWALLOWS = false, RETRY_OVER = false, SAVE = "progress-then-count",
    CRASHES = 1).*
}

// 坏的：先存计数后存进度，重做的那条数两遍
module S49_resume_count_first {
  import HardCap(
    LIMIT = 3,
    INPUTS = Set({ a: 2, b: 1, declared: 3 }, { a: 2, b: 2, declared: 4 }, { a: 2, b: 2, declared: -1 }, { a: 2, b: 2, declared: 1 }, { a: 1, b: 1, declared: 2 }),
    OPS = 2, NODE_LIMITS = Set(3), PRECHECK = true, TRUST_DECLARED = false, EQUAL_PASSES = true,
    COUNTER = "per-op", ON_OVER = "reject", EFFECT = "after-all", UNDO_ON_REJECT = true,
    SWITCH_ATOMIC = true, CALLER_SWALLOWS = false, RETRY_OVER = false, SAVE = "count-then-progress",
    CRASHES = 1).*
}

// 坏的：上限配成 0
module S49_zero_limit {
  import HardCap(
    LIMIT = 0,
    INPUTS = Set({ a: 2, b: 1, declared: 3 }, { a: 2, b: 2, declared: 4 }, { a: 2, b: 2, declared: -1 }, { a: 2, b: 2, declared: 1 }, { a: 1, b: 1, declared: 2 }),
    OPS = 2, NODE_LIMITS = Set(3), PRECHECK = true, TRUST_DECLARED = false, EQUAL_PASSES = true,
    COUNTER = "per-op", ON_OVER = "reject", EFFECT = "after-all", UNDO_ON_REJECT = true,
    SWITCH_ATOMIC = true, CALLER_SWALLOWS = false, RETRY_OVER = false, SAVE = "nothing",
    CRASHES = 0).*
}

// ═════════════════════════════════════════════════════════════════════════════
// 变体 S51：按权重分配
//
// 分三个模块：
//   WeightedShareTable   权重表、区间、按键选一方、改表和换版
//   WeightedShareLedger  按「欠得最多」轮着分时的累计账
//   WeightedShareSend    分完之后发给对方，中途进程没了
// ═════════════════════════════════════════════════════════════════════════════

module WeightedShareTable {

  // ───────────── 业务填的（扩展点） ─────────────

  // 管理员可能提交的权重表。三方：新版、旧版、第三方（多数实例里第三方权重是 0）
  const TABLES: Set[{ xin: int, jiu: int, san: int }]
  const START: { xin: int, jiu: int, san: int }
  const KEYS: Set[int]            // 几个用户（哈希值，0 到 11）

  // ───────────── 落地时要定的事 ─────────────

  const VALIDATE: bool            // 改表时校验：不为负、总和大于 0
  const REBUILD: bool             // 权重或可用状态一变就重算区间
  const SWAP_ATOMIC: bool         // 区间表整张换上，还是一方一方地改
  const VERSION_IN_TABLE: bool    // 版本号和区间放在同一份里一起读到
  const UNAVAILABLE: str          // "reshare"：剩下的按比例重分；"next"：顺给下一方
  const WHEN_NOBODY: str          // "report"：明确返回没有；"default"：给第一个；"divide"：照样去除
  const MAPPING: str              // "range"：键落在固定值域上按比例划区间；"mod-total"：键对权重总和取余
  const INSTANCES: Set[str]
  const REFRESH_EACH: bool        // 各实例自己缓存一份、各刷各的
  const STABLE_HASH: bool         // 重启后同一个键的哈希还一样
  const STICKY: str               // "none"；"first-wins"：第一次分配记下来（唯一键）；"check-then-write"：先查后写分两步
  const UPDATES: int
  const TOGGLES: int              // 可用状态变化几次
  const RESTARTS: int

  // ───────────── 状态 ─────────────

  type W = { xin: int, jiu: int, san: int }
  // hiXin、hiJiu：前两方区间的上沿（次序固定：新版、旧版、第三方；第三方的上沿就是 total）
  type Table = { w: W, hiXin: int, hiJiu: int, total: int, ver: int }
  type State = {
    cur: Table,                   // 发布出来的那张
    cache: (str -> Table),        // 各实例手里的
    want: Table,                  // 一方一方改的时候，要改成的样子
    half: bool,
    history: (int -> W),          // 版本号 -> 那一版的权重
    avail: Set[str],
    updatesLeft: int,
    togglesLeft: int,
    restartsLeft: int,
    salt: int,
    reading: (str -> { busy: bool, key: int, result: str }),
    // 每个用户上一次分到哪：party、当时发布的版本、当时可用的方
    lastParty: (int -> str),
    lastVer: (int -> int),
    lastAvail: (int -> Set[str]),
    stuck: (int -> str),          // 记下来的分配（STICKY 时用）
    badPick: bool,
    versionLie: bool,
    divided: bool,
    silentDefault: bool,
    unstable: bool,
    leftNew: bool,
  }

  var s: State

  pure val DOMAIN = 12
  pure val ALL = Set("新版", "旧版", "第三")
  pure val VERS = 0.to(UPDATES)

  pure val wellFormed = and {
    START.xin >= 0, START.jiu >= 0, START.san >= 0, START.xin + START.jiu + START.san > 0,
  }

  // ───────────── 框架：固定的流程 ─────────────

  pure def eff(w: W, avail: Set[str]): W =
    if (UNAVAILABLE == "reshare")
      { xin: if (avail.contains("新版")) w.xin else 0, jiu: if (avail.contains("旧版")) w.jiu else 0,
        san: if (avail.contains("第三")) w.san else 0 }
    else w

  // 由权重和可用状态算出区间
  pure def build(w: W, avail: Set[str], ver: int): Table = {
    val e = eff(w, avail)
    { w: w, hiXin: e.xin, hiJiu: e.xin + e.jiu, total: e.xin + e.jiu + e.san, ver: ver }
  }

  pure def inRange(point: int, hi: int, total: int): bool =
    if (MAPPING == "mod-total") point % total < hi else point * total < hi * DOMAIN

  // 拿一张区间表挑一方。总和为 0 时不做除法
  pure def pick(t: Table, avail: Set[str], point: int): str =
    if (t.total <= 0) (if (WHEN_NOBODY == "default") "新版" else "无")
    else {
      val first = if (inRange(point, t.hiXin, t.total)) "新版"
                  else if (inRange(point, t.hiJiu, t.total)) "旧版"
                  else if (inRange(point, t.total, t.total)) "第三" else "无"
      // 固定的下一方、再下一方
      val second = if (first == "新版") "旧版" else if (first == "旧版") "第三" else "新版"
      val third = if (first == "新版") "第三" else if (first == "旧版") "新版" else "旧版"
      if (UNAVAILABLE == "next" and not(avail.contains(first))) {
        if (avail.contains(second)) second else if (avail.contains(third)) third else "无"
      } else first
    }

  // 这一版权重在这种可用状态下本该挑出谁
  pure def ideal(w: W, avail: Set[str], point: int): str = pick(build(w, avail, 0), avail, point)

  pure def weightOf(w: W, p: str): int = if (p == "新版") w.xin else if (p == "旧版") w.jiu else w.san

  action init = {
    val t = build(START, ALL, 0)
    s' = {
      cur: t, cache: INSTANCES.mapBy(i => t), want: t, half: false,
      history: VERS.mapBy(v => START), avail: ALL,
      updatesLeft: UPDATES, togglesLeft: TOGGLES, restartsLeft: RESTARTS, salt: 0,
      reading: INSTANCES.mapBy(i => { busy: false, key: 0, result: "" }),
      lastParty: KEYS.mapBy(k => ""), lastVer: KEYS.mapBy(k => 0),
      lastAvail: KEYS.mapBy(k => ALL), stuck: KEYS.mapBy(k => ""),
      badPick: false, versionLie: false, divided: false, silentDefault: false,
      unstable: false, leftNew: false,
    }
  }

  // 改权重表
  action update = {
    nondet w = TABLES.oneOf()
    val ok = not(VALIDATE) or (w.xin >= 0 and w.jiu >= 0 and w.san >= 0 and w.xin + w.jiu + w.san > 0)
    val ver = s.cur.ver + 1
    val t = build(w, s.avail, ver)
    all {
      s.updatesLeft > 0, not(s.half),
      s' = if (not(ok)) { ...s, updatesLeft: s.updatesLeft - 1 }
           else {
             val st = { ...s, updatesLeft: s.updatesLeft - 1, history: s.history.set(ver, w) }
             if (SWAP_ATOMIC)
               { ...st, cur: t, cache: if (REFRESH_EACH) st.cache else INSTANCES.mapBy(i => t) }
             else { // 先改新版的上沿，下一步再改其余的
               val h = { ...st.cur, hiXin: t.hiXin }
               { ...st, cur: h, cache: INSTANCES.mapBy(i => h), want: t, half: true }
             }
           },
    }
  }
  action finishUpdate = all {
    s.half,
    s' = { ...s, cur: s.want, cache: INSTANCES.mapBy(i => s.want), half: false },
  }

  action refresh = {
    nondet i = INSTANCES.oneOf()
    all {
      REFRESH_EACH, s.cache.get(i) != s.cur,
      s' = { ...s, cache: s.cache.set(i, s.cur) },
    }
  }

  // 可用状态变化
  action toggle = {
    nondet p = ALL.oneOf()
    val av = if (s.avail.contains(p)) s.avail.exclude(Set(p)) else s.avail.union(Set(p))
    val t = if (REBUILD) build(s.cur.w, av, s.cur.ver) else s.cur
    all {
      s.togglesLeft > 0, not(s.half),
      s' = { ...s, avail: av, togglesLeft: s.togglesLeft - 1, cur: t,
             cache: INSTANCES.mapBy(i =>
               if (REBUILD) build(s.cache.get(i).w, av, s.cache.get(i).ver) else s.cache.get(i)) },
    }
  }

  action restart = all {
    s.restartsLeft > 0,
    s' = { ...s, restartsLeft: s.restartsLeft - 1, salt: if (STABLE_HASH) 0 else 5 },
  }

  // 记下这次分配，顺手看哪条话被违反了。used 是这次实际用的表
  pure def record(st: State, key: int, used: Table, ver: int, res: str): State = {
    val prev = st.lastParty.get(key)
    val nobody = ALL.filter(p => st.avail.contains(p) and weightOf(st.cur.w, p) > 0) == Set()
    val bad = not(st.half) and res != "无" and used.ver == st.cur.ver and
              (not(st.avail.contains(res)) or weightOf(used.w, res) <= 0)
    val shareOld = st.history.get(st.lastVer.get(key))
    val sameWorld = prev != "" and st.lastVer.get(key) == st.cur.ver and st.lastAvail.get(key) == st.avail
    // 加量：新版占比没有变小
    val grew = st.cur.w.xin * (shareOld.xin + shareOld.jiu + shareOld.san) >=
               shareOld.xin * (st.cur.w.xin + st.cur.w.jiu + st.cur.w.san)
    { ...st,
      lastParty: st.lastParty.set(key, res),
      lastVer: st.lastVer.set(key, st.cur.ver),
      lastAvail: st.lastAvail.set(key, st.avail),
      badPick: st.badPick or bad,
      versionLie: st.versionLie or res != ideal(st.history.get(ver), st.avail, (key + st.salt) % DOMAIN),
      silentDefault: st.silentDefault or (nobody and res != "无"),
      divided: st.divided or (used.total <= 0 and WHEN_NOBODY == "divide"),
      unstable: st.unstable or (sameWorld and prev != res),
      leftNew: st.leftNew or (prev == "新版" and res == "旧版" and grew
                              and st.lastAvail.get(key) == st.avail),
    }
  }

  // 分配。没有记录要求时一步做完；记下来的写法里，先看有没有记过
  action dispatch = {
    nondet i = INSTANCES.oneOf()
    nondet key = KEYS.oneOf()
    val t = s.cache.get(i)
    val res = pick(t, s.avail, (key + s.salt) % DOMAIN)
    all {
      not(s.reading.get(i).busy),
      // 版本号另外读的写法：这一步只拿到区间表，版本号下一步再读
      s' = if (not(VERSION_IN_TABLE))
             { ...s, reading: s.reading.set(i, { busy: true, key: key, result: res }) }
           else if (STICKY == "none") record(s, key, t, t.ver, res)
           else if (s.stuck.get(key) != "")
             { ...record(s, key, t, t.ver, s.stuck.get(key)), versionLie: s.versionLie,
               badPick: s.badPick, unstable: s.unstable }
           else if (STICKY == "first-wins")
             record({ ...s, stuck: s.stuck.set(key, res) }, key, t, t.ver, res)
           else { ...s, reading: s.reading.set(i, { busy: true, key: key, result: res }) },
    }
  }

  action dispatchDone = {
    nondet i = INSTANCES.oneOf()
    val r = s.reading.get(i)
    val t = s.cache.get(i)
    val free = s.reading.set(i, { busy: false, key: 0, result: "" })
    all {
      r.busy,
      s' = if (not(VERSION_IN_TABLE)) record({ ...s, reading: free }, r.key, t, t.ver, r.result)
           else // 先查后写：刚才查到没记过，现在直接写、直接用自己算的
             record({ ...s, reading: free, stuck: s.stuck.set(r.key, r.result) }, r.key, t, t.ver, r.result),
    }
  }

  action step = any {
    update, finishUpdate, refresh, toggle, restart, dispatch, dispatchDone, all { s' = s },
  }

  // ───────────── 规则 ─────────────

  /// R2：发布出来的表都是合法的
  val tableLegal = and {
    s.cur.w.xin >= 0, s.cur.w.jiu >= 0, s.cur.w.san >= 0, s.cur.w.xin + s.cur.w.jiu + s.cur.w.san > 0,
  }
  /// R3、R5：分到的那一方权重大于 0 而且可用
  val pickedIsEligible = not(s.badPick)
  /// R3：总和为 0 时不做除法
  val noDivideByZero = not(s.divided)
  /// R6：一方都选不出来时，结果是「没有」
  val nobodyIsVisible = not(s.silentDefault)
  /// R5、第 5 步：可用各方拿到的值域和权重成比例
  val shareProportional = {
    val t = s.cur
    val pts = 0.to(DOMAIN - 1)
    val nX = pts.filter(x => pick(t, s.avail, x) == "新版").size()
    val nJ = pts.filter(x => pick(t, s.avail, x) == "旧版").size()
    val nS = pts.filter(x => pick(t, s.avail, x) == "第三").size()
    val wX = if (s.avail.contains("新版")) t.w.xin else 0
    val wJ = if (s.avail.contains("旧版")) t.w.jiu else 0
    val wS = if (s.avail.contains("第三")) t.w.san else 0
    (not(s.half) and wX >= 0 and wJ >= 0 and wS >= 0) implies and {
      nX * wJ == nJ * wX, nJ * wS == nS * wJ, nX * wS == nS * wX,
      wX + wJ + wS > 0 implies nX + nJ + nS == DOMAIN,
    }
  }
  /// R4、R9：记下的版本号能解释这次结果
  val pickMatchesVersion = not(s.versionLie)
  /// R7：权重和可用状态没变，同一个用户落到同一方
  val sameKeySameParty = not(s.unstable)
  /// R8：加量时已经在新版的不退回去
  val noOneLeavesNew = not(s.leftNew)

  val allRules = and {
    tableLegal, pickedIsEligible, noDivideByZero, nobodyIsVisible, shareProportional,
    pickMatchesVersion, sameKeySameParty, noOneLeavesNew,
  }
}

// 轮着分：每次给「已分量 ÷ 权重」最小的那一方。甲权重 2、乙权重 1
module WeightedShareLedger {

  const SIZES: Set[int]           // 一单的量
  const INSTANCES: Set[str]
  const SHARED_LEDGER: bool       // 累计量各实例共用一份
  const ATOMIC_PICK: bool         // 看累计量、挑人、记账是一步
  const BY_USAGE: bool            // 按实际的量记账，还是按单数
  const ACCOUNT_AT: str           // "pick"：挑的时候就记；"finish"：做完才记
  const RESET_ON_REJOIN: bool     // 一方回来时把累计量清齐
  const COUNT_IN_TXN: bool        // 单子回滚时累计量跟着回滚
  const RESTARTS: int
  const DURABLE: bool             // 重启后累计量还在
  const TOGGLES: int
  const ROLLBACKS: int
  const ORDERS: int

  type Flight = { busy: bool, party: str, qty: int }
  type State = {
    ledger: ((str, str) -> int),  // (放在哪, 哪一方) -> 累计量
    real: (str -> int),           // 自从大家都在以来，各方真正分到且没回滚的量
    runParty: str,
    streak: int,
    avail: Set[str],
    flights: (str -> Flight),
    ordersLeft: int,
    restartsLeft: int,
    togglesLeft: int,
    rollbacksLeft: int,
  }

  var s: State

  pure val PARTIES = Set("甲", "乙")
  pure def weight(p: str): int = if (p == "甲") 2 else 1
  pure val scopes = INSTANCES.union(Set("共享"))
  pure val MAXSIZE = SIZES.fold(1, (m, x) => if (x > m) x else m)

  pure def scopeOf(i: str): str = if (SHARED_LEDGER) "共享" else i

  // 甲的 已分量/2 不大于 乙的 已分量/1 就给甲
  pure def choose(st: State, i: str): str =
    if (not(st.avail.contains("甲"))) "乙"
    else if (not(st.avail.contains("乙"))) "甲"
    else if (st.ledger.get((scopeOf(i), "甲")) <= 2 * st.ledger.get((scopeOf(i), "乙"))) "甲"
    else "乙"

  pure def charge(st: State, i: str, p: str, qty: int): State = {
    val k = (scopeOf(i), p)
    { ...st, ledger: st.ledger.set(k, st.ledger.get(k) + (if (BY_USAGE) qty else 1)) }
  }

  // 真的分出去了：记在「真实情况」上
  pure def hand(st: State, p: str, qty: int): State =
    if (st.avail != PARTIES) st
    else { ...st, real: st.real.set(p, st.real.get(p) + qty),
           runParty: p, streak: if (st.runParty == p) st.streak + 1 else 1 }

  action init = s' = {
    ledger: tuples(scopes, PARTIES).mapBy(k => 0),
    real: PARTIES.mapBy(p => 0), runParty: "", streak: 0, avail: PARTIES,
    flights: INSTANCES.mapBy(i => { busy: false, party: "", qty: 0 }),
    ordersLeft: ORDERS, restartsLeft: RESTARTS, togglesLeft: TOGGLES, rollbacksLeft: ROLLBACKS,
  }

  action dispatch = {
    nondet i = INSTANCES.oneOf()
    nondet qty = SIZES.oneOf()
    val p = choose(s, i)
    val st = { ...s, ordersLeft: s.ordersLeft - 1,
               flights: s.flights.set(i, { busy: true, party: p, qty: qty }) }
    all {
      s.ordersLeft > 0, not(s.flights.get(i).busy),
      s' = if (ATOMIC_PICK and ACCOUNT_AT == "pick") hand(charge(st, i, p, qty), p, qty)
           else hand(st, p, qty),
    }
  }

  // 单子做完；分两步记账的，这里才记上
  action finish = {
    nondet i = INSTANCES.oneOf()
    val f = s.flights.get(i)
    val st = { ...s, flights: s.flights.set(i, { busy: false, party: "", qty: 0 }) }
    all {
      f.busy,
      s' = if (ATOMIC_PICK and ACCOUNT_AT == "pick") st else charge(st, i, f.party, f.qty),
    }
  }

  // 单子回滚了：没有真的分出去
  action rollback = {
    nondet i = INSTANCES.oneOf()
    val f = s.flights.get(i)
    val st = { ...s, rollbacksLeft: s.rollbacksLeft - 1,
               flights: s.flights.set(i, { busy: false, party: "", qty: 0 }),
               real: s.real.set(f.party, s.real.get(f.party) - f.qty), streak: 0, runParty: "" }
    val k = (scopeOf(i), f.party)
    all {
      s.rollbacksLeft > 0, f.busy, s.avail == PARTIES, ATOMIC_PICK and ACCOUNT_AT == "pick",
      s' = if (COUNT_IN_TXN)
             { ...st, ledger: st.ledger.set(k, st.ledger.get(k) - (if (BY_USAGE) f.qty else 1)) }
           else st,
    }
  }

  // 一方下线或回来。比例从这时起重新数
  action toggle = {
    val down = not(s.avail.contains("乙"))
    val av = if (down) PARTIES else Set("甲")
    all {
      s.togglesLeft > 0, PARTIES.forall(p => true),
      INSTANCES.forall(i => not(s.flights.get(i).busy)),
      s' = { ...s, togglesLeft: s.togglesLeft - 1, avail: av,
             real: PARTIES.mapBy(p => 0), streak: 0, runParty: "",
             ledger: if (down and RESET_ON_REJOIN) s.ledger.keys().mapBy(k => 0) else s.ledger },
    }
  }

  action restart = all {
    s.restartsLeft > 0,
    s' = { ...s, restartsLeft: s.restartsLeft - 1,
           ledger: if (DURABLE) s.ledger else s.ledger.keys().mapBy(k => 0),
           flights: INSTANCES.mapBy(i => { busy: false, party: "", qty: 0 }) },
  }

  action step = any { dispatch, finish, rollback, toggle, restart, all { s' = s } }

  /// 第 5 步：两方分到的量和 2:1 的偏差不超过一单的量级
  val proportionHolds = {
    val d = s.real.get("甲") - 2 * s.real.get("乙")
    d <= 2 * MAXSIZE and -d <= 2 * MAXSIZE
  }
  /// 一方回来以后不连着补欠账
  val noCatchUpBurst = s.runParty != "" implies s.streak <= weight(s.runParty)

  /// 落地时要定的事第 4 条：账上记的不比真正分出去的多（回滚要跟着退）
  val noPhantomUsage = (s.togglesLeft == TOGGLES) implies
    PARTIES.forall(p => s.ledger.get(("共享", p)) <= s.real.get(p))

  val allRules = and { proportionHolds, noCatchUpBurst, noPhantomUsage }
}

// 分完发给对方。进程可能在任何两步之间没了，回来后这张单重做
module WeightedShareSend {

  // "record-first"：先把分给谁记进单据再发；"send-first"：先发再记；"never"：不记
  const RECORD: str
  const CRASHES: int

  type State = {
    phase: str,          // todo / picked / recorded / sent / done
    pick: str,
    saved: str,
    received: Set[str],  // 哪几家收到过这张单
    crashesLeft: int,
  }

  var s: State

  action init = s' = { phase: "todo", pick: "", saved: "", received: Set(), crashesLeft: CRASHES }

  action choose = {
    nondet p = Set("甲", "乙").oneOf()
    all {
      s.phase == "todo",
      s' = { ...s, phase: "picked", pick: if (s.saved != "") s.saved else p },
    }
  }
  action record = all {
    s.phase == "picked", RECORD == "record-first",
    s' = { ...s, phase: "recorded", saved: s.pick },
  }
  action send = all {
    (s.phase == "recorded") or (s.phase == "picked" and RECORD != "record-first"),
    s' = { ...s, phase: "sent", received: s.received.union(Set(s.pick)) },
  }
  action close = all {
    s.phase == "sent",
    s' = { ...s, phase: "done", saved: if (RECORD == "send-first") s.pick else s.saved },
  }
  action crash = all {
    s.crashesLeft > 0, s.phase != "done",
    s' = { ...s, crashesLeft: s.crashesLeft - 1, phase: "todo", pick: "" },
  }

  action step = any { choose, record, send, close, crash, all { s' = s } }

  /// 一张单只发给一家
  val oneOrderOneParty = s.received.size() <= 1

  val allRules = and { oneOrderOneParty }
}

// ───────────── 几种落地方式，各查一遍（S51） ─────────────

// 推荐落地：整张换、剩下的按比例重分、固定值域划区间、全部实例同时看到新版
module S51_ok {
  import WeightedShareTable(
    TABLES = Set({ xin: 2, jiu: 2, san: 0 }, { xin: 3, jiu: 3, san: 0 }, { xin: 0, jiu: 4, san: 0 }, { xin: 0, jiu: 0, san: 0 }, { xin: -1, jiu: 4, san: 0 }),
    START = { xin: 1, jiu: 3, san: 0 }, KEYS = Set(0, 4, 7), VALIDATE = true, REBUILD = true,
    SWAP_ATOMIC = true, VERSION_IN_TABLE = true, UNAVAILABLE = "reshare", WHEN_NOBODY = "report",
    MAPPING = "range", INSTANCES = Set("实例一", "实例二"), REFRESH_EACH = false, STABLE_HASH = true,
    STICKY = "none", UPDATES = 2, TOGGLES = 2, RESTARTS = 1).*
}

// 三方都有权重，一方下线时剩下两方按原比例分
module S51_three_ok {
  import WeightedShareTable(
    TABLES = Set({ xin: 2, jiu: 2, san: 0 }, { xin: 3, jiu: 3, san: 0 }, { xin: 0, jiu: 4, san: 0 }, { xin: 0, jiu: 0, san: 0 }, { xin: -1, jiu: 4, san: 0 }),
    START = { xin: 1, jiu: 1, san: 2 }, KEYS = Set(0, 4, 7), VALIDATE = true, REBUILD = true,
    SWAP_ATOMIC = true, VERSION_IN_TABLE = true, UNAVAILABLE = "reshare", WHEN_NOBODY = "report",
    MAPPING = "range", INSTANCES = Set("实例一", "实例二"), REFRESH_EACH = false, STABLE_HASH = true,
    STICKY = "none", UPDATES = 0, TOGGLES = 2, RESTARTS = 0).*
}

// 各实例各刷各的，但第一次分配记下来、以记下的为准
module S51_sticky_ok {
  import WeightedShareTable(
    TABLES = Set({ xin: 2, jiu: 2, san: 0 }, { xin: 3, jiu: 3, san: 0 }, { xin: 0, jiu: 4, san: 0 }, { xin: 0, jiu: 0, san: 0 }, { xin: -1, jiu: 4, san: 0 }),
    START = { xin: 1, jiu: 3, san: 0 }, KEYS = Set(0, 4, 7), VALIDATE = true, REBUILD = true,
    SWAP_ATOMIC = true, VERSION_IN_TABLE = true, UNAVAILABLE = "reshare", WHEN_NOBODY = "report",
    MAPPING = "range", INSTANCES = Set("实例一", "实例二"), REFRESH_EACH = true, STABLE_HASH = true,
    STICKY = "first-wins", UPDATES = 1, TOGGLES = 0, RESTARTS = 0).*
}

// 坏的：改表不校验，权重可以是负数、总和可以是 0
module S51_no_validate {
  import WeightedShareTable(
    TABLES = Set({ xin: 2, jiu: 2, san: 0 }, { xin: 3, jiu: 3, san: 0 }, { xin: 0, jiu: 4, san: 0 }, { xin: 0, jiu: 0, san: 0 }, { xin: -1, jiu: 4, san: 0 }),
    START = { xin: 1, jiu: 3, san: 0 }, KEYS = Set(0, 4, 7), VALIDATE = false, REBUILD = true,
    SWAP_ATOMIC = true, VERSION_IN_TABLE = true, UNAVAILABLE = "reshare", WHEN_NOBODY = "report",
    MAPPING = "range", INSTANCES = Set("实例一", "实例二"), REFRESH_EACH = false, STABLE_HASH = true,
    STICKY = "none", UPDATES = 1, TOGGLES = 0, RESTARTS = 0).*
}

// 坏的：全部不可用时照样拿总和去除
module S51_divide_by_zero {
  import WeightedShareTable(
    TABLES = Set({ xin: 2, jiu: 2, san: 0 }, { xin: 3, jiu: 3, san: 0 }, { xin: 0, jiu: 4, san: 0 }, { xin: 0, jiu: 0, san: 0 }, { xin: -1, jiu: 4, san: 0 }),
    START = { xin: 1, jiu: 3, san: 0 }, KEYS = Set(0, 4, 7), VALIDATE = true, REBUILD = true,
    SWAP_ATOMIC = true, VERSION_IN_TABLE = true, UNAVAILABLE = "reshare", WHEN_NOBODY = "divide",
    MAPPING = "range", INSTANCES = Set("实例一", "实例二"), REFRESH_EACH = false, STABLE_HASH = true,
    STICKY = "none", UPDATES = 1, TOGGLES = 2, RESTARTS = 0).*
}

// 坏的：选不出来就悄悄给第一个
module S51_default_first {
  import WeightedShareTable(
    TABLES = Set({ xin: 2, jiu: 2, san: 0 }, { xin: 3, jiu: 3, san: 0 }, { xin: 0, jiu: 4, san: 0 }, { xin: 0, jiu: 0, san: 0 }, { xin: -1, jiu: 4, san: 0 }),
    START = { xin: 1, jiu: 3, san: 0 }, KEYS = Set(0, 4, 7), VALIDATE = true, REBUILD = true,
    SWAP_ATOMIC = true, VERSION_IN_TABLE = true, UNAVAILABLE = "reshare", WHEN_NOBODY = "default",
    MAPPING = "range", INSTANCES = Set("实例一", "实例二"), REFRESH_EACH = false, STABLE_HASH = true,
    STICKY = "none", UPDATES = 1, TOGGLES = 2, RESTARTS = 0).*
}

// 坏的：可用状态变了不重算区间
module S51_no_rebuild {
  import WeightedShareTable(
    TABLES = Set({ xin: 2, jiu: 2, san: 0 }, { xin: 3, jiu: 3, san: 0 }, { xin: 0, jiu: 4, san: 0 }, { xin: 0, jiu: 0, san: 0 }, { xin: -1, jiu: 4, san: 0 }),
    START = { xin: 1, jiu: 3, san: 0 }, KEYS = Set(0, 4, 7), VALIDATE = true, REBUILD = false,
    SWAP_ATOMIC = true, VERSION_IN_TABLE = true, UNAVAILABLE = "reshare", WHEN_NOBODY = "report",
    MAPPING = "range", INSTANCES = Set("实例一", "实例二"), REFRESH_EACH = false, STABLE_HASH = true,
    STICKY = "none", UPDATES = 1, TOGGLES = 2, RESTARTS = 0).*
}

// 坏的：不可用那一段顺给下一方
module S51_next_in_line {
  import WeightedShareTable(
    TABLES = Set({ xin: 2, jiu: 2, san: 0 }, { xin: 3, jiu: 3, san: 0 }, { xin: 0, jiu: 4, san: 0 }, { xin: 0, jiu: 0, san: 0 }, { xin: -1, jiu: 4, san: 0 }),
    START = { xin: 1, jiu: 1, san: 2 }, KEYS = Set(0, 4, 7), VALIDATE = true, REBUILD = true,
    SWAP_ATOMIC = true, VERSION_IN_TABLE = true, UNAVAILABLE = "next", WHEN_NOBODY = "report",
    MAPPING = "range", INSTANCES = Set("实例一", "实例二"), REFRESH_EACH = false, STABLE_HASH = true,
    STICKY = "none", UPDATES = 0, TOGGLES = 2, RESTARTS = 0).*
}

// 坏的：区间上沿一方一方地改，改到一半被读到
module S51_half_written {
  import WeightedShareTable(
    TABLES = Set({ xin: 2, jiu: 2, san: 0 }, { xin: 3, jiu: 3, san: 0 }, { xin: 0, jiu: 4, san: 0 }, { xin: 0, jiu: 0, san: 0 }, { xin: -1, jiu: 4, san: 0 }),
    START = { xin: 1, jiu: 3, san: 0 }, KEYS = Set(0, 4, 7), VALIDATE = true, REBUILD = true,
    SWAP_ATOMIC = false, VERSION_IN_TABLE = true, UNAVAILABLE = "reshare", WHEN_NOBODY = "report",
    MAPPING = "range", INSTANCES = Set("实例一", "实例二"), REFRESH_EACH = false, STABLE_HASH = true,
    STICKY = "none", UPDATES = 1, TOGGLES = 0, RESTARTS = 0).*
}

// 坏的：区间表和版本号分两次读
module S51_version_read_apart {
  import WeightedShareTable(
    TABLES = Set({ xin: 2, jiu: 2, san: 0 }, { xin: 3, jiu: 3, san: 0 }, { xin: 0, jiu: 4, san: 0 }, { xin: 0, jiu: 0, san: 0 }, { xin: -1, jiu: 4, san: 0 }),
    START = { xin: 1, jiu: 3, san: 0 }, KEYS = Set(0, 4, 7), VALIDATE = true, REBUILD = true,
    SWAP_ATOMIC = true, VERSION_IN_TABLE = false, UNAVAILABLE = "reshare", WHEN_NOBODY = "report",
    MAPPING = "range", INSTANCES = Set("实例一", "实例二"), REFRESH_EACH = false, STABLE_HASH = true,
    STICKY = "none", UPDATES = 1, TOGGLES = 0, RESTARTS = 0).*
}

// 坏的：各实例各缓存一份、各刷各的
module S51_refresh_each {
  import WeightedShareTable(
    TABLES = Set({ xin: 2, jiu: 2, san: 0 }, { xin: 3, jiu: 3, san: 0 }, { xin: 0, jiu: 4, san: 0 }, { xin: 0, jiu: 0, san: 0 }, { xin: -1, jiu: 4, san: 0 }),
    START = { xin: 1, jiu: 3, san: 0 }, KEYS = Set(0, 4, 7), VALIDATE = true, REBUILD = true,
    SWAP_ATOMIC = true, VERSION_IN_TABLE = true, UNAVAILABLE = "reshare", WHEN_NOBODY = "report",
    MAPPING = "range", INSTANCES = Set("实例一", "实例二"), REFRESH_EACH = true, STABLE_HASH = true,
    STICKY = "none", UPDATES = 1, TOGGLES = 0, RESTARTS = 0).*
}

// 坏的：哈希随进程重启变化
module S51_hash_per_process {
  import WeightedShareTable(
    TABLES = Set({ xin: 2, jiu: 2, san: 0 }, { xin: 3, jiu: 3, san: 0 }, { xin: 0, jiu: 4, san: 0 }, { xin: 0, jiu: 0, san: 0 }, { xin: -1, jiu: 4, san: 0 }),
    START = { xin: 1, jiu: 3, san: 0 }, KEYS = Set(0, 4, 7), VALIDATE = true, REBUILD = true,
    SWAP_ATOMIC = true, VERSION_IN_TABLE = true, UNAVAILABLE = "reshare", WHEN_NOBODY = "report",
    MAPPING = "range", INSTANCES = Set("实例一", "实例二"), REFRESH_EACH = false, STABLE_HASH = false,
    STICKY = "none", UPDATES = 0, TOGGLES = 0, RESTARTS = 1).*
}

// 坏的：键对权重总和取余
module S51_mod_total {
  import WeightedShareTable(
    TABLES = Set({ xin: 2, jiu: 2, san: 0 }, { xin: 3, jiu: 3, san: 0 }, { xin: 0, jiu: 4, san: 0 }, { xin: 0, jiu: 0, san: 0 }, { xin: -1, jiu: 4, san: 0 }),
    START = { xin: 1, jiu: 3, san: 0 }, KEYS = Set(0, 4, 7), VALIDATE = true, REBUILD = true,
    SWAP_ATOMIC = true, VERSION_IN_TABLE = true, UNAVAILABLE = "reshare", WHEN_NOBODY = "report",
    MAPPING = "mod-total", INSTANCES = Set("实例一", "实例二"), REFRESH_EACH = false, STABLE_HASH = true,
    STICKY = "none", UPDATES = 1, TOGGLES = 0, RESTARTS = 0).*
}

// 坏的：记分配时先查后写分两步
module S51_sticky_check_then_write {
  import WeightedShareTable(
    TABLES = Set({ xin: 2, jiu: 2, san: 0 }, { xin: 3, jiu: 3, san: 0 }, { xin: 0, jiu: 4, san: 0 }, { xin: 0, jiu: 0, san: 0 }, { xin: -1, jiu: 4, san: 0 }),
    START = { xin: 1, jiu: 3, san: 0 }, KEYS = Set(0, 4, 7), VALIDATE = true, REBUILD = true,
    SWAP_ATOMIC = true, VERSION_IN_TABLE = true, UNAVAILABLE = "reshare", WHEN_NOBODY = "report",
    MAPPING = "range", INSTANCES = Set("实例一", "实例二"), REFRESH_EACH = true, STABLE_HASH = true,
    STICKY = "check-then-write", UPDATES = 1, TOGGLES = 0, RESTARTS = 0).*
}

// 坏的：装载的表总和是 0
module S51_bad_start {
  import WeightedShareTable(
    TABLES = Set({ xin: 2, jiu: 2, san: 0 }, { xin: 3, jiu: 3, san: 0 }, { xin: 0, jiu: 4, san: 0 }, { xin: 0, jiu: 0, san: 0 }, { xin: -1, jiu: 4, san: 0 }),
    START = { xin: 0, jiu: 0, san: 0 }, KEYS = Set(0, 4, 7), VALIDATE = true, REBUILD = true,
    SWAP_ATOMIC = true, VERSION_IN_TABLE = true, UNAVAILABLE = "reshare", WHEN_NOBODY = "report",
    MAPPING = "range", INSTANCES = Set("实例一", "实例二"), REFRESH_EACH = false, STABLE_HASH = true,
    STICKY = "none", UPDATES = 1, TOGGLES = 2, RESTARTS = 0).*
}

// 共用一份累计账、挑和记一步、按实际的量记、回来时清齐
module S51_ledger_ok {
  import WeightedShareLedger(
    SIZES = Set(1), INSTANCES = Set("实例一", "实例二"), SHARED_LEDGER = true, ATOMIC_PICK = true,
    BY_USAGE = true, ACCOUNT_AT = "pick", RESET_ON_REJOIN = true, COUNT_IN_TXN = true, RESTARTS = 1,
    DURABLE = true, TOGGLES = 2, ROLLBACKS = 0, ORDERS = 6).*
}

// 单子会回滚，累计账在同一个事务里跟着回滚（回滚后比例暂时偏，靠后面的单补回）
module S51_rollback_ok {
  import WeightedShareLedger(
    SIZES = Set(1), INSTANCES = Set("实例一", "实例二"), SHARED_LEDGER = true, ATOMIC_PICK = true,
    BY_USAGE = true, ACCOUNT_AT = "pick", RESET_ON_REJOIN = true, COUNT_IN_TXN = true, RESTARTS = 0,
    DURABLE = true, TOGGLES = 0, ROLLBACKS = 2, ORDERS = 5).*
}

// 一单大小不同，按实际的量记
module S51_by_usage_ok {
  import WeightedShareLedger(
    SIZES = Set(1, 3), INSTANCES = Set("实例一", "实例二", "实例三"), SHARED_LEDGER = true,
    ATOMIC_PICK = true, BY_USAGE = true, ACCOUNT_AT = "pick", RESET_ON_REJOIN = true,
    COUNT_IN_TXN = true, RESTARTS = 0, DURABLE = true, TOGGLES = 0, ROLLBACKS = 0, ORDERS = 5).*
}

// 坏的：大单小单都记 1
module S51_by_count {
  import WeightedShareLedger(
    SIZES = Set(1, 3), INSTANCES = Set("实例一", "实例二", "实例三"), SHARED_LEDGER = true,
    ATOMIC_PICK = true, BY_USAGE = false, ACCOUNT_AT = "pick", RESET_ON_REJOIN = true,
    COUNT_IN_TXN = true, RESTARTS = 0, DURABLE = true, TOGGLES = 0, ROLLBACKS = 0, ORDERS = 5).*
}

// 坏的：做完才记账，在途的没算进去
module S51_account_at_finish {
  import WeightedShareLedger(
    SIZES = Set(1, 3), INSTANCES = Set("实例一", "实例二", "实例三"), SHARED_LEDGER = true,
    ATOMIC_PICK = true, BY_USAGE = true, ACCOUNT_AT = "finish", RESET_ON_REJOIN = true,
    COUNT_IN_TXN = true, RESTARTS = 0, DURABLE = true, TOGGLES = 0, ROLLBACKS = 0, ORDERS = 5).*
}

// 坏的：看累计量和记账分两步
module S51_pick_two_steps {
  import WeightedShareLedger(
    SIZES = Set(1, 3), INSTANCES = Set("实例一", "实例二", "实例三"), SHARED_LEDGER = true,
    ATOMIC_PICK = false, BY_USAGE = true, ACCOUNT_AT = "pick", RESET_ON_REJOIN = true,
    COUNT_IN_TXN = true, RESTARTS = 0, DURABLE = true, TOGGLES = 0, ROLLBACKS = 0, ORDERS = 5).*
}

// 坏的：各实例各记各的
module S51_per_instance {
  import WeightedShareLedger(
    SIZES = Set(3), INSTANCES = Set("实例一", "实例二", "实例三"), SHARED_LEDGER = false, ATOMIC_PICK = true,
    BY_USAGE = true, ACCOUNT_AT = "pick", RESET_ON_REJOIN = true, COUNT_IN_TXN = true, RESTARTS = 0,
    DURABLE = true, TOGGLES = 0, ROLLBACKS = 0, ORDERS = 5).*
}

// 坏的：累计账只在内存，连着重启
module S51_memory_restart {
  import WeightedShareLedger(
    SIZES = Set(3), INSTANCES = Set("实例一", "实例二", "实例三"), SHARED_LEDGER = true, ATOMIC_PICK = true,
    BY_USAGE = true, ACCOUNT_AT = "pick", RESET_ON_REJOIN = true, COUNT_IN_TXN = true, RESTARTS = 3,
    DURABLE = false, TOGGLES = 0, ROLLBACKS = 0, ORDERS = 5).*
}

// 坏的：单子回滚了，累计账没跟着回滚
module S51_count_outside_txn {
  import WeightedShareLedger(
    SIZES = Set(1), INSTANCES = Set("实例一", "实例二"), SHARED_LEDGER = true, ATOMIC_PICK = true,
    BY_USAGE = true, ACCOUNT_AT = "pick", RESET_ON_REJOIN = true, COUNT_IN_TXN = false,
    RESTARTS = 0, DURABLE = true, TOGGLES = 0, ROLLBACKS = 2, ORDERS = 5).*
}

// 坏的：下线的一方回来后按欠账补
module S51_catch_up {
  import WeightedShareLedger(
    SIZES = Set(1), INSTANCES = Set("实例一"), SHARED_LEDGER = true, ATOMIC_PICK = true,
    BY_USAGE = true, ACCOUNT_AT = "pick", RESET_ON_REJOIN = false, COUNT_IN_TXN = true,
    RESTARTS = 0, DURABLE = true, TOGGLES = 2, ROLLBACKS = 0, ORDERS = 6).*
}

// 先把分给谁记进单据，再发
module S51_send_ok {
  import WeightedShareSend(
    RECORD = "record-first", CRASHES = 1).*
}

// 坏的：先发再记
module S51_send_first {
  import WeightedShareSend(
    RECORD = "send-first", CRASHES = 1).*
}

// 坏的：不记，重做时重新分
module S51_not_recorded {
  import WeightedShareSend(
    RECORD = "never", CRASHES = 1).*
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
// S47 按键限速
// @check S47_ok allRules ok
// @check S47_wait_ok neverOverAdmit ok
// @check S47_wait_ok noHopelessWait ok
// @check S47_check_then_write neverOverAdmit violation
// @check S47_no_cap neverOverAdmit violation
// @check S47_new_empty noFalseReject violation
// @check S47_charge_rejected noFalseReject violation
// @check S47_mark_now noFalseReject violation
// @check S47_mark_step neverOverAdmit violation
// @check S47_empty_key_shared noKeyNoPass violation
// @check S47_claimed_key neverOverAdmit violation
// @check S47_queue_too_big noHopelessWait violation
// @check S47_wake_no_recheck neverOverAdmit violation
// @check S47_per_node neverOverAdmit violation
// @check S47_local_clock_skew neverOverAdmit violation
// @check S47_back_subtract noFalseReject violation
// @check S47_back_move neverOverAdmit violation
// @check S47_back_keep neverOverAdmit violation
// @check S47_back_keep noFalseReject violation
// @check S47_memory_restart neverOverAdmit violation
// @check S47_early_evict neverOverAdmit violation
// @check S47_pressure_evict neverOverAdmit violation
// @check S47_joined_txn neverOverAdmit violation
// @check S47_reload_full neverOverAdmit violation
// @check S47_silent_reject rejectsCounted violation
// @check S47_bad_table wellFormed violation static
// S48 并发名额
// @check S48_ok allRules ok
// @check S48_resize_ok allRules ok
// @check S48_grow_ok allRules ok
// @check S48_lease_ok countNotBelowHolders ok
// @check S48_lease_ok noLeakedPermit ok
// @check S48_lease_ok noIdleSlotWithWaiter ok
// @check S48_lease_ok staleCannotWrite ok
// @check S48_check_then_take neverStartOverLimit violation
// @check S48_per_node neverStartOverLimit violation
// @check S48_no_release_on_fail noLeakedPermit violation
// @check S48_release_on_reject countNotBelowHolders violation
// @check S48_double_release countNotBelowHolders violation
// @check S48_overdue_reclaim neverStartOverLimit violation
// @check S48_release_at_submit neverStartOverLimit violation
// @check S48_unbounded_queue queueBounded violation
// @check S48_unbounded_queue wellFormed violation static
// @check S48_giveup_after_grant noLeakedPermit violation
// @check S48_grow_no_wake noIdleSlotWithWaiter violation
// @check S48_handoff_ignores_limit neverStartOverLimit violation
// @check S48_compare_not_equal neverStartOverLimit violation
// @check S48_memory_crash neverStartOverLimit violation
// @check S48_no_lease noLeakedPermit violation
// @check S48_lease_expires_live neverStartOverLimit violation
// @check S48_lease_release_any countNotBelowHolders violation
// @check S48_reclaim_no_wake noIdleSlotWithWaiter violation
// @check S48_no_fence staleCannotWrite violation
// @check S48_same_txn neverStartOverLimit violation
// @check S48_reentrant noSelfWait violation
// S49 硬上限
// @check S49_ok allRules ok
// @check S49_resume_ok allRules ok
// @check S49_trust_declared workWithinLimit violation
// @check S49_no_precheck declaredOverDoesNoWork violation
// @check S49_equal_rejected legalAccepted violation
// @check S49_counter_per_list workWithinLimit violation
// @check S49_counter_reused legalAccepted violation
// @check S49_truncate allOrNothing violation
// @check S49_as_you_go noEffectBeforeAllPass violation
// @check S49_as_you_go_no_undo allOrNothing violation
// @check S49_switch_one_by_one noEffectBeforeAllPass violation
// @check S49_swallow overStopsCaller violation
// @check S49_retry overNotRetried violation
// @check S49_node_limits_differ sameInputSameVerdict violation
// @check S49_resume_progress_only workWithinLimit violation
// @check S49_resume_progress_first workWithinLimit violation
// @check S49_resume_count_first legalAccepted violation
// @check S49_zero_limit wellFormed violation static
// S51 按权重分配
// @check S51_ok allRules ok
// @check S51_three_ok shareProportional ok
// @check S51_three_ok pickedIsEligible ok
// @check S51_sticky_ok sameKeySameParty ok
// @check S51_sticky_ok noOneLeavesNew ok
// @check S51_no_validate tableLegal violation
// @check S51_divide_by_zero noDivideByZero violation
// @check S51_default_first nobodyIsVisible violation
// @check S51_no_rebuild pickedIsEligible violation
// @check S51_next_in_line shareProportional violation
// @check S51_half_written pickMatchesVersion violation
// @check S51_version_read_apart pickMatchesVersion violation
// @check S51_refresh_each sameKeySameParty violation
// @check S51_hash_per_process sameKeySameParty violation
// @check S51_mod_total noOneLeavesNew violation
// @check S51_sticky_check_then_write sameKeySameParty violation
// @check S51_bad_start wellFormed violation static
// @check S51_ledger_ok allRules ok
// @check S51_rollback_ok noPhantomUsage ok
// @check S51_by_usage_ok proportionHolds ok
// @check S51_by_count proportionHolds violation
// @check S51_account_at_finish proportionHolds violation
// @check S51_pick_two_steps proportionHolds violation
// @check S51_per_instance proportionHolds violation
// @check S51_memory_restart proportionHolds violation
// @check S51_count_outside_txn noPhantomUsage violation
// @check S51_catch_up noCatchUpBurst violation
// @check S51_send_ok allRules ok
// @check S51_send_first oneOrderOneParty violation
// @check S51_not_recorded oneOrderOneParty violation
