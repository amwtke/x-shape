// -*- mode: Bluespec; -*-
// 构形 X09「数据流图」的形式化描述。只有一个变体 P03（pipeliner），没有规格卡，
// 内容取自 shapes/X09-dataflow-graph.md 和 shapes/examples/P03-pipeliner.md。
// 文件分两个模块：
//   GraphShape       图本身的规则：节点和连线怎么声明合规。这是「启动时就能查」的那一类，
//                     和运行时数据怎么流完全无关，所以单独一个模块，状态空间极小。
//   DataflowPipeline 框架按什么固定流程把数据从来源送到去向。三个节点：来源 S、处理 P、去向 K，
//                     外加「落地时要定的事」（进度放哪、崩了怎么办、满了怎么办、失败怎么办、
//                     怎么收尾）。这是这份描述的主体。
//
// 这份文件和任何编程语言、框架、存储都无关。
// 怎么跑见同目录 README.md。

// ═════════════════════════════════════════════════════════════════════════════
// 模块一：图本身的规则（节点和连线声明得对不对，启动时就能查）
// ═════════════════════════════════════════════════════════════════════════════

module GraphShape {

  // ───────────── 业务填的：图的声明（扩展点） ─────────────

  // 节点的名字。来源、处理、去向都在这张集合里。
  const NODES: Set[str]

  // 没有上游的节点，只能是这张表里声明过的几个（不许「莫名其妙就是来源」）。
  const SOURCES: Set[str]

  // 没有下游的节点，只能是这张表里声明过的几个。
  const SINKS: Set[str]

  // 连线：每条连线有起点、终点、这条边上缓冲区的上限。
  const EDGES: Set[{ from: str, to: str, cap: int }]

  // 每个节点「吃」什么形状的数据、「吐」什么形状的数据，用一个字符串代表数据的形状（schema）。
  // 连起来的两个节点，上家吐出来的形状必须是下家能吃的形状。
  const INSCHEMA: str -> str
  const OUTSCHEMA: str -> str

  // ───────────── 规则：启动时就能查，不看任何运行状态 ─────────────

  pure def hasIncoming(n: str): bool = EDGES.exists(e => e.to == n)
  pure def hasOutgoing(n: str): bool = EDGES.exists(e => e.from == n)

  // 从一个节点出发，一步能到哪些节点
  pure def succ1(frontier: Set[str]): Set[str] =
    frontier.fold(Set(), (acc, n) => acc.union(EDGES.filter(e => e.from == n).map(e => e.to)))

  // 从 n 出发、走够「节点总数」那么多步，能到哪些节点（节点数很少，这样足以盖住最长的链）
  pure def reachableFrom(n: str): Set[str] =
    range(0, NODES.size()).foldl(succ1(Set(n)), (acc, _i) => acc.union(succ1(acc)))

  // R-graph-1：自己连自己，一定是环，单独挑出来方便看反例
  pure val noSelfLoop = EDGES.forall(e => e.from != e.to)

  // R-graph-2：没有环。顺着连线走几步，走不回自己。
  pure val noCycle = NODES.forall(n => not(reachableFrom(n).contains(n)))

  // R-graph-3：除了声明过的来源，每个节点都至少接了一条上游连线（「输入都接上了」）。
  pure val inputsConnected = NODES.forall(n => SOURCES.contains(n) or hasIncoming(n))

  // R-graph-4：除了声明过的去向，每个节点都至少接了一条下游连线（算出来的东西有地方去）。
  pure val outputsConnected = NODES.forall(n => SINKS.contains(n) or hasOutgoing(n))

  // R-graph-5：「没有上游」和「是声明过的来源」必须是同一件事，不多不少。
  pure val exactlySources = NODES.forall(n => not(hasIncoming(n)) == SOURCES.contains(n))

  // R-graph-6：「没有下游」和「是声明过的去向」必须是同一件事，不多不少。
  pure val exactlySinks = NODES.forall(n => not(hasOutgoing(n)) == SINKS.contains(n))

  // R-graph-7：连起来的两端，数据形状要对得上。
  pure val typesMatch = EDGES.forall(e => OUTSCHEMA.get(e.from) == INSCHEMA.get(e.to))

  // R-graph-8：缓冲区上限必须是正数（0 表示放不下任何东西，没有意义）。
  pure val capsPositive = EDGES.forall(e => e.cap >= 1)

  // 合在一起：图本身合不合规。这是唯一要穷举的「不变式」，因为这个模块压根没有运行状态，
  // 穷举一次就等于把 and{...} 这句话求值一次。
  pure val wellFormed = and {
    noSelfLoop, noCycle, inputsConnected, outputsConnected,
    exactlySources, exactlySinks, typesMatch, capsPositive,
  }

  // 这个模块本身没有运行状态（wellFormed 只看上面几张表）。放一个用不到的变量，
  // 只是为了满足检查器「必须有 init/step」的要求，查的时候用模拟器求值一次就够了。
  var tick: int
  action init = tick' = 0
  action step = tick' = tick
}

// ───────────── 几张具体的图：对账场景 ─────────────

module ReconGraphs {
  // 好图一：一条链。读流水 → 按订单号对比 → 写差异表。
  pure val chainNodes = Set("读流水", "对比", "写差异表")
  pure val chainEdges = Set(
    { from: "读流水", to: "对比", cap: 2 },
    { from: "对比", to: "写差异表", cap: 2 },
  )
  pure val chainInSchema = Map("读流水" -> "无", "对比" -> "流水行", "写差异表" -> "差异行")
  pure val chainOutSchema = Map("读流水" -> "流水行", "对比" -> "差异行", "写差异表" -> "无")

  // 好图二：带分叉。读流水 → 清洗 → 分别写到「差异表」和「全量台账」两个去向。
  pure val branchNodes = Set("读流水", "清洗", "写差异表", "写台账")
  pure val branchEdges = Set(
    { from: "读流水", to: "清洗", cap: 2 },
    { from: "清洗", to: "写差异表", cap: 1 },
    { from: "清洗", to: "写台账", cap: 1 },
  )
  pure val branchInSchema = Map("读流水" -> "无", "清洗" -> "流水行", "写差异表" -> "干净行", "写台账" -> "干净行")
  pure val branchOutSchema = Map("读流水" -> "流水行", "清洗" -> "干净行", "写差异表" -> "无", "写台账" -> "无")

  // 坏图一：成环。「对比」又连回了「读流水」。
  pure val cycleEdges = Set(
    { from: "读流水", to: "对比", cap: 2 },
    { from: "对比", to: "写差异表", cap: 2 },
    { from: "写差异表", to: "读流水", cap: 1 },
  )

  // 坏图二：有个节点没接上游（「对比」的输入没人接）。
  pure val disconnectedEdges = Set(
    { from: "读流水", to: "写差异表", cap: 2 },
  )

  // 坏图三：形状对不上。「对比」吐出「差异行」，但声明的是「流水行」。
  pure val mismatchOutSchema = Map("读流水" -> "流水行", "对比" -> "流水行", "写差异表" -> "无")

  // 坏图四：多声明了一个「来源」。「对比」明明接了上游，却也被写进 SOURCES。
  pure val badSources = Set("读流水", "对比")
}

// 好的：三节点直链
module G_ok_chain {
  import ReconGraphs.*
  import GraphShape(NODES = chainNodes, SOURCES = Set("读流水"), SINKS = Set("写差异表"),
    EDGES = chainEdges, INSCHEMA = chainInSchema, OUTSCHEMA = chainOutSchema).*
}
// 好的：带分叉的四节点图（第二个实例，两个去向）
module G_ok_branch {
  import ReconGraphs.*
  import GraphShape(NODES = branchNodes, SOURCES = Set("读流水"), SINKS = Set("写差异表", "写台账"),
    EDGES = branchEdges, INSCHEMA = branchInSchema, OUTSCHEMA = branchOutSchema).*
}
// 坏的：连线成环
module G_bad_cycle {
  import ReconGraphs.*
  import GraphShape(NODES = chainNodes, SOURCES = Set("读流水"), SINKS = Set("写差异表"),
    EDGES = cycleEdges, INSCHEMA = chainInSchema, OUTSCHEMA = chainOutSchema).*
}
// 坏的：有节点没接上游
module G_bad_disconnected {
  import ReconGraphs.*
  import GraphShape(NODES = chainNodes, SOURCES = Set("读流水"), SINKS = Set("写差异表"),
    EDGES = disconnectedEdges, INSCHEMA = chainInSchema, OUTSCHEMA = chainOutSchema).*
}
// 坏的：数据形状对不上
module G_bad_type_mismatch {
  import ReconGraphs.*
  import GraphShape(NODES = chainNodes, SOURCES = Set("读流水"), SINKS = Set("写差异表"),
    EDGES = chainEdges, INSCHEMA = chainInSchema, OUTSCHEMA = mismatchOutSchema).*
}
// 坏的：把一个有上游的节点也声明成「来源」
module G_bad_extra_source {
  import ReconGraphs.*
  import GraphShape(NODES = chainNodes, SOURCES = badSources, SINKS = Set("写差异表"),
    EDGES = chainEdges, INSCHEMA = chainInSchema, OUTSCHEMA = chainOutSchema).*
}

// ═════════════════════════════════════════════════════════════════════════════
// 模块二：框架固定的流程——数据怎么从来源流到去向
//
// 图定死成三个节点：来源 S → 处理 P → 去向 K（P03 的一条最短链）。
// 这是对账场景的简化：S 读一行流水，P 做一步可能失败的加工（比如查汇率、判断是否异常），
// K 把结果写进差异表。S-P、P-K 之间各有一条带缓冲上限的连线。
// 规模很小：3 条数据（编号 0、1、2），每条边缓冲上限 1 或 2，进程最多崩 1 次。
// ═════════════════════════════════════════════════════════════════════════════

module DataflowPipeline {

  // ───────────── 业务填的（扩展点） ─────────────

  // 一共有几条数据要流过去，用编号 0..N-1 表示，编号本身代表到达的先后。
  const ORIG: List[int]

  // 节点 P 的处理会不会失败（扩展点的表现之一，另一种表现「成功」永远可能）。
  const CAN_FAIL: bool

  // ───────────── 落地时要定的事 ─────────────

  // 「进度放哪」：进了这条流的数据，当前processed到哪、缓冲区里剩什么，记在哪。
  //   "persisted"      每一步都落盘，进程重启后能精确恢复到崩溃前那一刻
  //   "memory-loss"    只在内存里，进程没了，缓冲区里还没送到的数据就丢了，且不会被记成「丢弃」
  //   "memory-replay"  只在内存里，进程没了之后来源会把全部数据重新读一遍（常见的「重新跑批」）
  const RECOVERY: str

  // 节点 P 处理失败的这一条，怎么办：
  //   "drop"   记下原因，丢掉这一条，继续处理后面的
  //   "retry"  原地重试，重试次数用完了再丢（记下原因）
  //   "halt"   整条流停下，后面的数据也不再处理（这是业务明确要的「一条错全停」）
  const ON_FAIL: str

  // 失败后退回重试时，是“原地”排在队首重试，还是先把它塞到缓冲区末尾、让后面的先走。
  // 为真表示后者：这是一个常见但错误的写法，会把顺序打乱。
  const REQUEUE_AT_BACK: bool

  // 每一条数据原地重试的次数上限（0 表示不重试，失败一次就按失败处理）。
  const RETRY_BUDGET: int

  // 边上的缓冲上限。
  const CAP_SP: int
  const CAP_PK: int

  // 进程最多崩几次。
  const CRASHES: int

  // ───────────── 框架有没有做该做的事（用来看少做一步会怎样） ─────────────

  // 上游提交时，缓冲区满了要不要真的停下来等（背压）。为假表示框架按规矩办；
  // 为真表示框架不理会「满了」这个信号，继续硬塞。
  const IGNORE_BACKPRESSURE: bool

  // 节点 P 处理成功后，框架要不要把这一条从自己的输入缓冲里挪走。
  // 为假表示框架忘了挪（一个「少做一步」的 bug）：同一条数据会被反复处理。
  const ADVANCE_ON_SUCCESS: bool

  // 框架忘了挪的时候，同一条数据最多被反复处理几次就不再处理了。
  // 这不是业务规则，纯粹是为了让「框架一直在原地转圈」这件坏事也只有有限种状态，
  // 检查器才能把所有情况穷举完（不加这个上限，这条坏路径会一直重复下去，穷举永远跑不完）。
  const MAX_REPROCESS: int

  // 宣布「这条流彻底结束」之前，框架要不要先确认去向那一侧的缓冲区也空了。
  // 为假表示框架只看来源是不是空了、P 是不是空了，漏查了最后一段缓冲区。
  const CHECK_DRAIN_BEFORE_FINISH: bool

  // 一条数据让整条流停下（ON_FAIL == "halt"）之后，框架是不是真的不再处理任何节点。
  // 为假表示框架的「停」只是一个标记，别的节点没理会，继续把后面的数据送到了去向。
  const ENGINE_RESPECTS_HALT: bool

  // ───────────── 对扩展点的假设（框架要求节点 P 的处理函数守什么） ─────────────
  //
  // · 不阻塞：处理函数每次要么成功要么失败，不会「挂起不返回」，所以这里不建模
  //   「处理中」这种中间态，每次调用一步到位。
  // · 处理谁、读什么只看这一条数据本身，不依赖别的节点还没处理完的东西（没有跨批次状态）。
  // · 处理函数本身不保证幂等：同一条数据被交给它两次，两次都可能成功并各自往下游发一条。
  //   这正是下面 noDoubleProcessing 规则要管的事：框架要保证「正常情况下不会把同一条数据
  //   交给处理函数两次」，而不是依赖处理函数自己去重。

  // ───────────── 状态 ─────────────

  type Mode = Running | Halted | Finished

  type Dropped = { id: int, reason: str }

  type State = {
    mode: Mode,
    srcLeft: List[int],     // 来源这边还没发出去的数据（按到达顺序）
    bufSP: List[int],       // S→P 的缓冲区，队首是下一个要被 P 处理的
    bufPK: List[int],       // P→K 的缓冲区，队首是下一个要被 K 取走的
    sinkOut: List[int],     // 去向收到的数据，按收到的先后
    dropped: List[Dropped], // 明确丢弃的数据，附带原因
    okLog: List[int],       // P 处理成功、交给下游的记录（用来查「是不是处理了两遍」）
    retriesLeft: int,       // 当前队首这条数据还能原地重试几次
    haltedAt: int,          // 因为哪一条数据的失败而整条流停下的（-1 表示没停）
    crashesLeft: int,
    reprocessLeft: int,     // 只在 ADVANCE_ON_SUCCESS 为假时才会减少，见上面的注释
  }

  var s: State

  // ───────────── 框架：固定的流程 ─────────────

  action init = s' = {
    mode: Running, srcLeft: ORIG, bufSP: [], bufPK: [], sinkOut: [], dropped: [],
    okLog: [], retriesLeft: RETRY_BUDGET, haltedAt: -1, crashesLeft: CRASHES,
    reprocessLeft: MAX_REPROCESS,
  }

  // 节点可以继续动的前提：要么正常在跑，要么流被停了但框架有 bug 没理会这个信号
  pure def nodesMayRun(st: State): bool = st.mode == Running or (st.mode == Halted and not(ENGINE_RESPECTS_HALT))

  // 来源往 S→P 的缓冲区发一条数据
  action emitFromSource = all {
    nodesMayRun(s), s.srcLeft.length() > 0,
    IGNORE_BACKPRESSURE or s.bufSP.length() < CAP_SP,
    s' = { ...s, srcLeft: s.srcLeft.tail(), bufSP: s.bufSP.append(s.srcLeft.head()) },
  }

  // 节点 P 处理 S→P 缓冲区队首那一条
  action processAtP = {
    nondet outcome = (if (CAN_FAIL) Set("ok", "fail") else Set("ok")).oneOf()
    val i = s.bufSP.head()
    all {
      nodesMayRun(s), s.bufSP.length() > 0,
      if (outcome == "ok")
        (IGNORE_BACKPRESSURE or s.bufPK.length() < CAP_PK) and (ADVANCE_ON_SUCCESS or s.reprocessLeft > 0)
      else true,
      s' =
        if (outcome == "ok")
          { ...s,
            bufSP: if (ADVANCE_ON_SUCCESS) s.bufSP.tail() else s.bufSP,
            bufPK: s.bufPK.append(i),
            okLog: s.okLog.append(i),
            retriesLeft: RETRY_BUDGET,
            reprocessLeft: if (ADVANCE_ON_SUCCESS) s.reprocessLeft else s.reprocessLeft - 1 }
        else if (ON_FAIL == "halt")
          { ...s, mode: Halted, haltedAt: i, dropped: s.dropped.append({ id: i, reason: "halt" }) }
        else if (ON_FAIL == "drop")
          { ...s, bufSP: s.bufSP.tail(), dropped: s.dropped.append({ id: i, reason: "process-failed" }),
            retriesLeft: RETRY_BUDGET }
        else
          // "retry"
          if (s.retriesLeft > 0)
            { ...s, retriesLeft: s.retriesLeft - 1,
              bufSP: if (REQUEUE_AT_BACK) s.bufSP.tail().append(i) else s.bufSP }
          else
            { ...s, bufSP: s.bufSP.tail(), retriesLeft: RETRY_BUDGET,
              dropped: s.dropped.append({ id: i, reason: "retries-exhausted" }) },
    }
  }

  // 去向取走 P→K 缓冲区队首那一条
  action deliverToSink = all {
    nodesMayRun(s), s.bufPK.length() > 0,
    s' = { ...s, bufPK: s.bufPK.tail(), sinkOut: s.sinkOut.append(s.bufPK.head()) },
  }

  // 整条流收尾：来源发完了、P 手里也没有积压了（去向那一侧要不要查，看 CHECK_DRAIN_BEFORE_FINISH）
  action finish = all {
    s.mode == Running, s.srcLeft.length() == 0, s.bufSP.length() == 0,
    CHECK_DRAIN_BEFORE_FINISH implies s.bufPK.length() == 0,
    s' = { ...s, mode: Finished },
  }

  // 进程没了，再起来。三种「进度放哪」的落地方式，后果完全不同。
  action crashAndRecover = all {
    s.crashesLeft > 0, s.mode == Running,
    s' =
      if (RECOVERY == "persisted")
        // 每一步都落了盘，恢复后和崩溃前那一刻一模一样
        { ...s, crashesLeft: s.crashesLeft - 1 }
      else if (RECOVERY == "memory-loss")
        // 只在内存里：两条缓冲区里还没送到的数据，随进程一起消失，而且没有人把它们记成「丢弃」
        { ...s, bufSP: [], bufPK: [], crashesLeft: s.crashesLeft - 1 }
      else
        // "memory-replay"：缓冲区清空，但来源从头开始重新发一遍全部数据——
        // 已经到过去向的那些，会被当成新的再送一遍
        { ...s, bufSP: [], bufPK: [], srcLeft: ORIG, crashesLeft: s.crashesLeft - 1 },
  }

  action step = any {
    emitFromSource, processAtP, deliverToSink, finish, crashAndRecover,
    all { s.mode == Finished, s' = s },
    all { s.mode == Halted, s' = s },
    // 兜底：reprocessLeft 用完以后，framework-bug 的那条坏路径会卡在原地，谁都动不了；
    // 加这一条纯粹是让检查器有地方可走，不至于报「走不动」，不代表这是个好结局。
    s' = s,
  }

  // ───────────── 规则：必须一直成立的话 ─────────────

  pure def idsOf(xs: List[Dropped]): Set[int] = xs.foldl(Set(), (acc, d) => acc.union(Set(d.id)))
  pure def countOf(xs: List[int], i: int): int = xs.select(x => x == i).length()
  // ORIG 是一张按到达顺序写的列表，规则大多只关心「这些编号的集合」，转成集合方便用 forall
  pure val ITEMS: Set[int] = ORIG.foldl(Set(), (acc, i) => acc.union(Set(i)))

  /// 规则一（不丢）：流结束时，每一条数据要么到了去向，要么被明确丢弃并记了原因，
  /// 不能两者都不是（悄悄没了）。
  val allAccountedFor = (s.mode == Finished) implies
    ITEMS.forall(i => s.sinkOut.select(x => x == i).length() > 0 or idsOf(s.dropped).contains(i))

  /// 规则二（不重）：到了去向的数据，同一条不会出现两次。
  val noDuplicateAtSink = ITEMS.forall(i => countOf(s.sinkOut, i) <= 1)

  /// 规则三（不乱序）：到了去向的数据，先后顺序和编号的大小一致（编号就是到达来源的先后）。
  val orderPreserved = s.sinkOut.indices().forall(k => s.sinkOut.indices().forall(m =>
    k < m implies s.sinkOut[k] < s.sinkOut[m]))

  /// 规则四（缓冲有上限）：任何时候，两条边上的缓冲区都不超过声明的上限。
  val boundedBuffer = s.bufSP.length() <= CAP_SP and s.bufPK.length() <= CAP_PK

  /// 规则五（不重复处理）：节点 P 把同一条数据算成功、交给下游，不会发生两次。
  val noDoubleProcessing = ITEMS.forall(i => countOf(s.okLog, i) <= 1)

  /// 规则六（收尾前必须排空）：宣布流结束的时候，两条边上都不能还有数据积压。
  val properShutdown = (s.mode == Finished) implies (s.bufSP.length() == 0 and s.bufPK.length() == 0)

  /// 规则七（停就是真停）：因为某一条数据失败而把整条流停下之后，排在它后面的数据不会
  /// 又跑到去向去（否则「停」就是一句空话）。
  val haltStopsFlow = (s.mode == Halted) implies
    ITEMS.forall(j => j > s.haltedAt implies s.sinkOut.select(x => x == j).length() == 0)

  val allRules = and {
    allAccountedFor, noDuplicateAtSink, orderPreserved, boundedBuffer,
    noDoubleProcessing, properShutdown, haltStopsFlow,
  }

  // ───────────── 探针：问「写节点处理函数的人能不能这样假设」 ─────────────

  /// 探针：「我这个节点一旦返回成功，这条数据就一定会到达去向，不会凭空消失。」
  /// 这句话在「进度只在内存、崩了就丢」的落地方式下会被推翻：P 已经说了「成功」，
  /// 数据进了下一条边的缓冲区，但进程这时候没了，内存里的缓冲区就跟着没了。
  val probeOkMeansDelivered = (s.mode == Finished) implies s.okLog.indices().forall(k =>
    s.sinkOut.select(x => x == s.okLog[k]).length() > 0 or idsOf(s.dropped).contains(s.okLog[k]))
}

// ───────────── 几种落地方式，各查一遍（场景：对账，3 条流水 0、1、2） ─────────────

// 好的：进度落盘、失败就丢并记原因、规矩地遵守背压，收尾前查两条边都空了。
module R_ok_basic {
  import DataflowPipeline(ORIG = [0, 1, 2], CAN_FAIL = true, RECOVERY = "persisted",
    ON_FAIL = "drop", REQUEUE_AT_BACK = false, RETRY_BUDGET = 1, CAP_SP = 2, CAP_PK = 2,
    CRASHES = 1, IGNORE_BACKPRESSURE = false, ADVANCE_ON_SUCCESS = true,
    MAX_REPROCESS = 2,
    CHECK_DRAIN_BEFORE_FINISH = true, ENGINE_RESPECTS_HALT = true).*
}
// 坏的：进度只在内存里，崩了缓冲区里的数据就没了，也没人记成「丢弃」。
module R_memory_loss {
  import DataflowPipeline(ORIG = [0, 1, 2], CAN_FAIL = true, RECOVERY = "memory-loss",
    ON_FAIL = "drop", REQUEUE_AT_BACK = false, RETRY_BUDGET = 1, CAP_SP = 2, CAP_PK = 2,
    CRASHES = 1, IGNORE_BACKPRESSURE = false, ADVANCE_ON_SUCCESS = true,
    MAX_REPROCESS = 2,
    CHECK_DRAIN_BEFORE_FINISH = true, ENGINE_RESPECTS_HALT = true).*
}
// 坏的：进度只在内存里，崩了之后来源从头重新发一遍——已经到过去向的数据会收到第二次。
module R_memory_replay {
  import DataflowPipeline(ORIG = [0, 1, 2], CAN_FAIL = false, RECOVERY = "memory-replay",
    ON_FAIL = "drop", REQUEUE_AT_BACK = false, RETRY_BUDGET = 1, CAP_SP = 2, CAP_PK = 2,
    CRASHES = 1, IGNORE_BACKPRESSURE = false, ADVANCE_ON_SUCCESS = true,
    MAX_REPROCESS = 2,
    CHECK_DRAIN_BEFORE_FINISH = true, ENGINE_RESPECTS_HALT = true).*
}
// 坏的：框架不理会「满了」这个信号，硬塞，缓冲区超过了声明的上限。
module R_ignore_backpressure {
  import DataflowPipeline(ORIG = [0, 1, 2], CAN_FAIL = false, RECOVERY = "persisted",
    ON_FAIL = "drop", REQUEUE_AT_BACK = false, RETRY_BUDGET = 1, CAP_SP = 1, CAP_PK = 1,
    CRASHES = 0, IGNORE_BACKPRESSURE = true, ADVANCE_ON_SUCCESS = true,
    MAX_REPROCESS = 2,
    CHECK_DRAIN_BEFORE_FINISH = true, ENGINE_RESPECTS_HALT = true).*
}
// 坏的：失败重试时把这条数据塞到队尾，后面的先走，顺序就乱了。
module R_requeue_back {
  import DataflowPipeline(ORIG = [0, 1, 2], CAN_FAIL = true, RECOVERY = "persisted",
    ON_FAIL = "retry", REQUEUE_AT_BACK = true, RETRY_BUDGET = 1, CAP_SP = 2, CAP_PK = 2,
    CRASHES = 0, IGNORE_BACKPRESSURE = false, ADVANCE_ON_SUCCESS = true,
    MAX_REPROCESS = 2,
    CHECK_DRAIN_BEFORE_FINISH = true, ENGINE_RESPECTS_HALT = true).*
}
// 坏的：收尾前没查去向那一侧的缓冲区，缓冲区里还有数据就宣布「结束了」。
module R_no_drain_check {
  import DataflowPipeline(ORIG = [0, 1, 2], CAN_FAIL = false, RECOVERY = "persisted",
    ON_FAIL = "drop", REQUEUE_AT_BACK = false, RETRY_BUDGET = 1, CAP_SP = 2, CAP_PK = 1,
    CRASHES = 0, IGNORE_BACKPRESSURE = false, ADVANCE_ON_SUCCESS = true,
    MAX_REPROCESS = 2,
    CHECK_DRAIN_BEFORE_FINISH = false, ENGINE_RESPECTS_HALT = true).*
}
// 坏的：选了「一条错全停」，但框架的停只是个标记，别的节点没理会，后面的数据照样送到了去向。
module R_halt_bug {
  import DataflowPipeline(ORIG = [0, 1, 2], CAN_FAIL = true, RECOVERY = "persisted",
    ON_FAIL = "halt", REQUEUE_AT_BACK = false, RETRY_BUDGET = 1, CAP_SP = 2, CAP_PK = 2,
    CRASHES = 0, IGNORE_BACKPRESSURE = false, ADVANCE_ON_SUCCESS = true,
    MAX_REPROCESS = 2,
    CHECK_DRAIN_BEFORE_FINISH = true, ENGINE_RESPECTS_HALT = false).*
}
// 好的：同样选了「一条错全停」，框架真的遵守，后面的数据不会再往前走。
module R_halt_ok {
  import DataflowPipeline(ORIG = [0, 1, 2], CAN_FAIL = true, RECOVERY = "persisted",
    ON_FAIL = "halt", REQUEUE_AT_BACK = false, RETRY_BUDGET = 1, CAP_SP = 2, CAP_PK = 2,
    CRASHES = 0, IGNORE_BACKPRESSURE = false, ADVANCE_ON_SUCCESS = true,
    MAX_REPROCESS = 2,
    CHECK_DRAIN_BEFORE_FINISH = true, ENGINE_RESPECTS_HALT = true).*
}
// 坏的：节点处理成功后框架忘了把这一条从输入缓冲里挪走，同一条数据被反复处理、反复发给下游。
module R_no_advance {
  import DataflowPipeline(ORIG = [0, 1, 2], CAN_FAIL = false, RECOVERY = "persisted",
    ON_FAIL = "drop", REQUEUE_AT_BACK = false, RETRY_BUDGET = 1, CAP_SP = 2, CAP_PK = 2,
    CRASHES = 0, IGNORE_BACKPRESSURE = false, ADVANCE_ON_SUCCESS = false,
    MAX_REPROCESS = 2,
    CHECK_DRAIN_BEFORE_FINISH = true, ENGINE_RESPECTS_HALT = true).*
}


// ───────────── 检查清单：check.py 读这些行，逐条跑并和预期比对 ─────────────
// GraphShape：图本身的规则，启动时就能查，不看任何运行状态
// @check G_ok_chain wellFormed ok static
// @check G_ok_branch wellFormed ok static
// @check G_bad_cycle wellFormed violation static
// @check G_bad_disconnected wellFormed violation static
// @check G_bad_type_mismatch wellFormed violation static
// @check G_bad_extra_source wellFormed violation static
// DataflowPipeline：数据怎么从来源流到去向
// @check R_ok_basic allRules ok
// @check R_ok_basic probeOkMeansDelivered ok
// @check R_memory_loss allAccountedFor violation
// @check R_memory_loss probeOkMeansDelivered violation
// @check R_memory_loss boundedBuffer ok
// @check R_memory_loss orderPreserved ok
// @check R_memory_loss noDuplicateAtSink ok
// @check R_memory_loss noDoubleProcessing ok
// @check R_memory_loss properShutdown ok
// @check R_memory_replay noDuplicateAtSink violation
// @check R_memory_replay orderPreserved violation
// @check R_memory_replay noDoubleProcessing violation
// @check R_memory_replay allAccountedFor ok
// @check R_memory_replay probeOkMeansDelivered ok
// @check R_ignore_backpressure boundedBuffer violation
// @check R_ignore_backpressure allAccountedFor ok
// @check R_requeue_back orderPreserved violation
// @check R_requeue_back allAccountedFor ok
// @check R_no_drain_check properShutdown violation
// @check R_no_drain_check allAccountedFor violation
// @check R_halt_bug haltStopsFlow violation
// @check R_halt_ok haltStopsFlow ok
// @check R_no_advance noDoubleProcessing violation
// @check R_no_advance boundedBuffer ok
