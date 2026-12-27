// -*- mode: Bluespec; -*-
// 构形 X04「对接：各家不一样，先抹平再处理」的形式化描述。三个变体各一个模块：
//   ChannelAdapter          S07 中立中间表示（各家格式不同，先翻译成统一的内部结果）
//   CapabilityNegotiation   S06 能力协商与回退（各家能力不同，求交集，缺的框架兜底）
//   ExtensibleContract      S29 可扩展接口契约（版本不同，接口只增不改）
//   RenameTable、RenameRollout  S29 的改名表（旧名读入时改写成新名）
//
// 这份文件和任何编程语言、框架、存储都无关。背景一次支付系统试做留下的教训，
// 写进了前三个模块的「落地时要定的事」和「规则」里：各家渠道的返回码先翻译成统一结果
// （成功、明确失败、处理中、结果不明），没见过的码必须翻译成「结果不明」；
// 「请求没发出去」和「发出去没应答」是两种不同的处境，不能混为一谈；
// 能力缺了要么框架兜底要么明确拒绝，不能调下去才发现；
// 接口只增不改，新老双方遇到不认识的字段或枚举值，必须有明确的处理方式。
//
// 怎么跑见同目录 README.md。

module ChannelAdapter {

  // ───────────── 业务填的：渠道返回码怎么翻译（扩展点） ─────────────

  // 某个操作下，某个渠道返回码，翻译成框架认的哪种结果。
  // outcome 只能是三选一，翻译之后核心流程只看这三种，再也看不到渠道的原始码：
  //   "ok"      明确成功
  //   "fail"    明确失败
  //   "unknown" 结果不明：请求发出去了，但不知道渠道那边到底做没做
  // 同一个状态码在不同操作下可以查到不同的 outcome（比如支付的 PENDING 和退款的 PENDING）。
  type TableRow = { op: str, code: str, outcome: str }

  const TABLE: List[TableRow]

  // 这一次调用的是哪个操作（比如 "pay" 或 "refund"）。
  const OP: str

  // 业务声明「这个码渠道压根没出现在翻译表里」，用来模拟「渠道突然回了个没见过的状态」。
  const UNMAPPED_CODE: str

  // ───────────── 落地时要定的事 ─────────────

  // 查表时要不要把 op 也当成 key。为真是正确做法；为假会让同一个状态码不管在哪个
  // 操作下出现都被当成同一件事（查表时拿列表里第一条匹配的码，不管它是哪个操作声明的）。
  const TABLE_BY_CODE_ONLY: bool

  // 渠道返回了一个翻译表里没有的码，查不到条目时翻译成什么。正确答案只能是 "unknown"：
  // 当成失败会把其实成功的支付关掉，当成成功会白送钱。
  const UNTRANSLATED_DEFAULT: str

  // 请求根本没发出去（比如连接没建立成功）。渠道那边什么都没发生，翻译成什么都行，
  // 常见选择是直接当失败处理（因为反正没有副作用）。
  const NOT_SENT_DEFAULT: str

  // 请求发出去了，但没收到应答（超时）。渠道那边可能已经处理了，正确答案只能是 "unknown"。
  const SENT_NO_RESPONSE_DEFAULT: str

  // 落地时要不要把「发出去没应答」和「根本没发出去」合并成一种处理。合并是错的：
  // 没发出去的，渠道那边一定没效果；发出去没应答的，渠道那边可能已经生效。
  const MERGE_TIMEOUT_KINDS: bool

  // 核心流程遇到「结果不明」，要不要去查一遍渠道的真实状态（对账查询），
  // 还是图省事直接当失败处理。
  const CORE_RESOLVES_UNKNOWN_VIA_QUERY: bool

  // ───────────── 对扩展点的假设 ─────────────
  // 翻译之后，核心流程的类型里只有 "ok"/"fail"/"unknown" 三种，渠道私有的状态码不会
  // 出现在核心流程能摸到的任何地方——这份描述里核心流程的状态和动作全部只认 outcome，
  // 不是疏漏，是故意不给核心流程接触原始码的机会（对应 S07 的 R1）。

  // ───────────── 状态 ─────────────

  type State = {
    phase: str,          // "idle" | "pending" | "done"
    truth: bool,          // 隐藏的真相：渠道那边到底有没有真的生效，翻译不一定猜得对
    outcome: str,          // 这一次调用翻译出来的结果
    finalResult: str,      // "" | "success" | "failed" | "manualReview"
    retriesLeft: int,
  }

  var s: State

  // ───────────── 小工具：查表 ─────────────

  pure def knownCodesForOp(op: str): Set[str] =
    TABLE.foldl(Set(), (acc, row) => if (row.op == op) acc.union(Set(row.code)) else acc)

  pure def matches(op: str, code: str): List[TableRow] =
    TABLE.select(e => e.code == code and (TABLE_BY_CODE_ONLY or e.op == op))

  pure def lookup(op: str, code: str): str = {
    pure val hit = matches(op, code)
    if (hit.length() > 0) hit.head().outcome else UNTRANSLATED_DEFAULT
  }

  // 步骤表自己合不合规，启动时就能查：
  //   · 每条翻译表里的 outcome 必须是三选一；
  //   · 三个落地默认值也必须是三选一；
  //   · 本次操作至少有一个翻译表里的已知码可用；
  //   · UNMAPPED_CODE 真的不在本次操作的已知码里；
  //   · 查表必须按（操作，码）来，不能只按码查（对应 S07「同一状态码不同操作含义不同」）。
  pure val wellFormed = and {
    TABLE.indices().forall(i => Set("ok", "fail", "unknown").contains(TABLE[i].outcome)),
    Set("ok", "fail", "unknown").contains(UNTRANSLATED_DEFAULT),
    Set("ok", "fail", "unknown").contains(NOT_SENT_DEFAULT),
    Set("ok", "fail", "unknown").contains(SENT_NO_RESPONSE_DEFAULT),
    knownCodesForOp(OP).size() > 0,
    not(knownCodesForOp(OP).contains(UNMAPPED_CODE)),
    TABLE.indices().forall(i => lookup(TABLE[i].op, TABLE[i].code) == TABLE[i].outcome),
  }

  // ───────────── 框架：固定的流程 ─────────────

  pure val behaviours: Set[str] = Set("known", "unknownCode", "notSent", "sentNoResponse")

  pure def classify(behaviour: str, code: str): str =
    if (behaviour == "known") lookup(OP, code)
    else if (behaviour == "unknownCode") UNTRANSLATED_DEFAULT
    else if (behaviour == "notSent") NOT_SENT_DEFAULT
    else if (MERGE_TIMEOUT_KINDS) NOT_SENT_DEFAULT // 落地选错：把两种超时合并处理
    else SENT_NO_RESPONSE_DEFAULT

  // 调用一次渠道之后，框架按翻译结果往下走。这一段完全不摸渠道的原始码，只看 outcome。
  pure def afterCall(st: State, behaviour: str, code: str, truthIfUnclear: bool): State = {
    pure val classification = classify(behaviour, code)
    pure val realTruth =
      if (behaviour == "known") (classification == "ok")
      else if (behaviour == "notSent") false // 没发出去，渠道那边一定没做
      else truthIfUnclear // unknownCode / sentNoResponse：外面到底怎样，猜不到
    if (classification == "ok")
      { ...st, truth: realTruth, outcome: classification, finalResult: "success", phase: "done" }
    else if (classification == "fail")
      { ...st, truth: realTruth, outcome: classification, finalResult: "failed", phase: "done" }
    else if (not(CORE_RESOLVES_UNKNOWN_VIA_QUERY))
      // 核心没有去查，图省事把「结果不明」直接当失败处理
      { ...st, truth: realTruth, outcome: classification, finalResult: "failed", phase: "done" }
    else
      { ...st, truth: realTruth, outcome: classification, finalResult: "", phase: "pending" }
  }

  action init = s' = { phase: "idle", truth: false, outcome: "", finalResult: "", retriesLeft: 2 }

  action call = {
    nondet behaviour = behaviours.oneOf()
    nondet code = knownCodesForOp(OP).oneOf()
    nondet truthIfUnclear = Set(true, false).oneOf()
    all {
      s.phase == "idle",
      s' = afterCall(s, behaviour, code, truthIfUnclear),
    }
  }

  // 结果不明时去查一遍渠道的真实状态（对账）。查得到就按真相收场；查不到就少一次重试机会。
  action reconcileQuery = {
    nondet revealed = Set(true, false).oneOf()
    all {
      s.phase == "pending", s.retriesLeft > 0,
      s' = if (revealed)
             { ...s, finalResult: if (s.truth) "success" else "failed", phase: "done" }
           else
             { ...s, retriesLeft: s.retriesLeft - 1 },
    }
  }

  // 查了几次还是查不清，转人工对账，不瞎猜成功或失败。
  action giveUp = all {
    s.phase == "pending", s.retriesLeft == 0,
    s' = { ...s, finalResult: "manualReview", phase: "done" },
  }

  action step = any {
    call, reconcileQuery, giveUp,
    all { s.phase == "done", s' = s },
  }

  // ───────────── 规则 ─────────────

  /// 规则一：收场是「成功」，渠道那边就一定真的生效了——不会白送钱。
  val noGiveMoney = (s.finalResult == "success") implies s.truth

  /// 规则二：收场是「失败」，渠道那边就一定没生效——不会把其实成功的支付关掉。
  val noLoseMoney = (s.finalResult == "failed") implies not(s.truth)

  val allRules = and { noGiveMoney, noLoseMoney }
}

// ───────────── 一张具体的翻译表：退款 ─────────────
// 同一个码 "P_PENDING" 在支付和退款两个操作下含义不同：支付语境里是「处理中」，
// 退款语境里渠道其实把它当「失败」处理。这正是「同一状态码不同操作含义不同」要分开查的原因。
module RefundTable {
  pure val rows = [
    { op: "pay",    code: "P_OK",      outcome: "ok" },
    { op: "pay",    code: "P_FAIL",    outcome: "fail" },
    { op: "pay",    code: "P_PENDING", outcome: "unknown" },
    { op: "refund", code: "P_PENDING", outcome: "fail" },
    { op: "refund", code: "R_OK",      outcome: "ok" },
  ]
}

// 好的：翻译表按（操作，码）查，没见过的码和「发出去没应答」都翻译成「结果不明」，
// 核心流程会去对账查清楚。
module G_ok {
  import RefundTable.*
  import ChannelAdapter(TABLE = rows, OP = "refund", UNMAPPED_CODE = "R_WEIRD",
    TABLE_BY_CODE_ONLY = false, UNTRANSLATED_DEFAULT = "unknown", NOT_SENT_DEFAULT = "fail",
    SENT_NO_RESPONSE_DEFAULT = "unknown", MERGE_TIMEOUT_KINDS = false,
    CORE_RESOLVES_UNKNOWN_VIA_QUERY = true).*
}
// 坏的：没见过的码被当成「失败」——会把其实成功的退款关掉。
module B_unmapped_as_fail {
  import RefundTable.*
  import ChannelAdapter(TABLE = rows, OP = "refund", UNMAPPED_CODE = "R_WEIRD",
    TABLE_BY_CODE_ONLY = false, UNTRANSLATED_DEFAULT = "fail", NOT_SENT_DEFAULT = "fail",
    SENT_NO_RESPONSE_DEFAULT = "unknown", MERGE_TIMEOUT_KINDS = false,
    CORE_RESOLVES_UNKNOWN_VIA_QUERY = true).*
}
// 坏的：没见过的码被当成「成功」——会白送钱。
module C_unmapped_as_ok {
  import RefundTable.*
  import ChannelAdapter(TABLE = rows, OP = "refund", UNMAPPED_CODE = "R_WEIRD",
    TABLE_BY_CODE_ONLY = false, UNTRANSLATED_DEFAULT = "ok", NOT_SENT_DEFAULT = "fail",
    SENT_NO_RESPONSE_DEFAULT = "unknown", MERGE_TIMEOUT_KINDS = false,
    CORE_RESOLVES_UNKNOWN_VIA_QUERY = true).*
}
// 坏的：「发出去没应答」被当成「根本没发出去」处理——渠道其实可能已经生效。
module D_merge_timeouts {
  import RefundTable.*
  import ChannelAdapter(TABLE = rows, OP = "refund", UNMAPPED_CODE = "R_WEIRD",
    TABLE_BY_CODE_ONLY = false, UNTRANSLATED_DEFAULT = "unknown", NOT_SENT_DEFAULT = "fail",
    SENT_NO_RESPONSE_DEFAULT = "unknown", MERGE_TIMEOUT_KINDS = true,
    CORE_RESOLVES_UNKNOWN_VIA_QUERY = true).*
}
// 坏的：「发出去没应答」直接当成「成功」——白送钱。
module E_timeout_as_ok {
  import RefundTable.*
  import ChannelAdapter(TABLE = rows, OP = "refund", UNMAPPED_CODE = "R_WEIRD",
    TABLE_BY_CODE_ONLY = false, UNTRANSLATED_DEFAULT = "unknown", NOT_SENT_DEFAULT = "fail",
    SENT_NO_RESPONSE_DEFAULT = "ok", MERGE_TIMEOUT_KINDS = false,
    CORE_RESOLVES_UNKNOWN_VIA_QUERY = true).*
}
// 坏的：核心遇到「结果不明」图省事直接当失败，不去对账查清楚。
module F_no_query {
  import RefundTable.*
  import ChannelAdapter(TABLE = rows, OP = "refund", UNMAPPED_CODE = "R_WEIRD",
    TABLE_BY_CODE_ONLY = false, UNTRANSLATED_DEFAULT = "unknown", NOT_SENT_DEFAULT = "fail",
    SENT_NO_RESPONSE_DEFAULT = "unknown", MERGE_TIMEOUT_KINDS = false,
    CORE_RESOLVES_UNKNOWN_VIA_QUERY = false).*
}
// 坏的：查表只按码查，不看是哪个操作——退款语境里的 P_PENDING 被当成支付语境里的含义。
module H_ignore_operation {
  import RefundTable.*
  import ChannelAdapter(TABLE = rows, OP = "refund", UNMAPPED_CODE = "R_WEIRD",
    TABLE_BY_CODE_ONLY = true, UNTRANSLATED_DEFAULT = "unknown", NOT_SENT_DEFAULT = "fail",
    SENT_NO_RESPONSE_DEFAULT = "unknown", MERGE_TIMEOUT_KINDS = false,
    CORE_RESOLVES_UNKNOWN_VIA_QUERY = true).*
}

// ═════════════════════════════════════════════════════════════════════════════
// 变体 S06：能力协商与回退
//
// 各家渠道声明自己支持哪些能力；框架求「渠道支持的、调用方想要的、平台允许的」交集；
// 缺的能力要么走框架登记好的兜底，要么明确拒绝，不能调下去才发现。
// ═════════════════════════════════════════════════════════════════════════════

module CapabilityNegotiation {

  // ───────────── 业务填的（扩展点） ─────────────

  // 能力的名字空间（业务枚举，比如「部分退款」「分账」「代付」）。
  const CAPS: Set[str]

  // 这次新加的能力（比如刚上线的「代付」），用来检验「老渠道没声明的新能力，默认不支持」。
  const NEW_CAPS: Set[str]

  // 渠道声明自己支持哪些能力——这是渠道接入时填的配置数据，不是代码分支。
  const CHANNEL_DECLARED: Set[str]

  // 渠道真的有原生实现的能力（内部真相：这家是不是真的接了这个接口）。
  const CHANNEL_IMPLEMENTED: Set[str]

  // 这次调用方想要的能力、平台或商户允许开通的能力。
  const WANTED: Set[str]
  const ALLOWED: Set[str]

  // 哪些能力登记了框架兜底实现（比如渠道不支持部分退款，就整单退款再重新收款）。
  const HAS_FALLBACK: Set[str]

  // ───────────── 落地时要定的事 ─────────────

  // 启动时要不要校验「渠道声明支持的，都真的有原生实现」。
  const STARTUP_CHECKS_IMPLEMENTATION: bool

  // 渠道没声明某个新能力时，默认当支持还是不支持。正确答案是「不支持」（"off"）。
  const NEW_CAP_DEFAULT: str

  // 能力缺失时，框架要不要真的去调登记好的兜底，还是图省事直接拒绝（即便登记了兜底也不用）。
  const USE_FALLBACK_WHEN_AVAILABLE: bool

  // 核心流程调用能力前，要不要先求交集再决定；为假表示直接把请求转给渠道，
  // 渠道没实现就当场出错——这是「调下去才发现」的那种写法。
  const CALL_WITHOUT_CHECK: bool

  // ───────────── 状态 ─────────────

  type State = {
    phase: str,          // "negotiated" | "rejectedAtStartup" | "executed"
    effective: Set[str],  // 这次协商出来真正可用的能力
    executedCap: str,
    outcome: str,          // "" | "native" | "fallback" | "rejectedNoFallback" | "brokenAtCallTime"
  }

  var s: State

  // ───────────── 框架：固定的流程 ─────────────

  // 没声明的新能力，按落地选择补成「默认支持」或者什么都不补（正确是什么都不补）。
  pure val effectiveDeclared: Set[str] =
    CHANNEL_DECLARED.union(if (NEW_CAP_DEFAULT == "on") NEW_CAPS else Set())

  // 声明有没有撒谎：声明支持的是不是都真的有原生实现。
  pure val declarationHonest: bool = CHANNEL_DECLARED.subseteq(CHANNEL_IMPLEMENTED)

  pure val wellFormed = and {
    WANTED.size() > 0,
    CHANNEL_DECLARED.subseteq(CAPS), CHANNEL_IMPLEMENTED.subseteq(CAPS),
    NEW_CAPS.subseteq(CAPS), WANTED.subseteq(CAPS), ALLOWED.subseteq(CAPS), HAS_FALLBACK.subseteq(CAPS),
    Set("on", "off").contains(NEW_CAP_DEFAULT),
  }

  // 启动时一次性求值：声明撒谎又没人查，就只能等调用那一刻才炸；查了就直接拒绝注册。
  action init = s' = {
    phase:
      if (STARTUP_CHECKS_IMPLEMENTATION and not(declarationHonest)) "rejectedAtStartup"
      else "negotiated",
    effective:
      if (STARTUP_CHECKS_IMPLEMENTATION and not(declarationHonest)) Set()
      else effectiveDeclared.intersect(WANTED).intersect(ALLOWED),
    executedCap: "",
    outcome: "",
  }

  action execute = {
    nondet cap = WANTED.oneOf()
    all {
      s.phase == "negotiated",
      s' = { ...s, phase: "executed", executedCap: cap,
        outcome:
          if (CALL_WITHOUT_CHECK)
            // 不先求交集，直接调下去，渠道没实现就当场炸
            (if (CHANNEL_IMPLEMENTED.contains(cap)) "native" else "brokenAtCallTime")
          else if (s.effective.contains(cap))
            (if (CHANNEL_IMPLEMENTED.contains(cap)) "native" else "brokenAtCallTime")
          else if (HAS_FALLBACK.contains(cap) and USE_FALLBACK_WHEN_AVAILABLE)
            "fallback"
          else
            "rejectedNoFallback",
      },
    }
  }

  action step = any {
    execute,
    all { s.phase == "rejectedAtStartup", s' = s },
    all { s.phase == "executed", s' = s },
  }

  // ───────────── 规则 ─────────────

  /// 规则一：永远不会「调下去才发现」——要么走原生实现，要么走登记好的兜底，
  /// 要么明确拒绝，不会在调用那一刻才暴露「其实没实现」。
  val noSurpriseFailure = s.outcome != "brokenAtCallTime"

  /// 规则二：没声明过的新能力，不会被当成「支持」——新能力默认关。
  val newCapNotAssumedSupported =
    NEW_CAPS.exclude(CHANNEL_DECLARED).forall(c => not(s.effective.contains(c)))

  /// 规则三：登记了兜底的能力缺失时，真的走兜底，不是明明有兜底却还报「不支持」。
  val fallbackUsedWhenAvailable =
    (s.phase == "executed" and not(CALL_WITHOUT_CHECK)
      and HAS_FALLBACK.contains(s.executedCap) and not(s.effective.contains(s.executedCap)))
      implies (s.outcome == "fallback")

  val allRules = and { noSurpriseFailure, newCapNotAssumedSupported, fallbackUsedWhenAvailable }
}

// ───────────── 几种具体的渠道配置：退款分账场景 ─────────────

module CapScenario {
  pure val caps = Set("PARTIAL_REFUND", "SPLIT_PAYMENT", "PRE_AUTH")
  pure val newCaps = Set("PRE_AUTH")               // 后加的能力
  pure val declaredHonest = Set("PARTIAL_REFUND")  // 老渠道只声明了这一个
  pure val implementedHonest = Set("PARTIAL_REFUND") // 声明的都真有实现
  pure val declaredLiar = Set("PARTIAL_REFUND", "SPLIT_PAYMENT") // 多声明了一个
  pure val wanted = Set("PARTIAL_REFUND", "SPLIT_PAYMENT")
  pure val allowed = Set("PARTIAL_REFUND", "SPLIT_PAYMENT", "PRE_AUTH")
  pure val hasFallback = Set("SPLIT_PAYMENT")      // 分账有兜底，退款没有
}

// 好的：诚实声明、启动时查过、能力缺了走登记好的兜底。
module S06_ok {
  import CapScenario.*
  import CapabilityNegotiation(CAPS = caps, NEW_CAPS = newCaps, CHANNEL_DECLARED = declaredHonest,
    CHANNEL_IMPLEMENTED = implementedHonest, WANTED = wanted, ALLOWED = allowed, HAS_FALLBACK = hasFallback,
    STARTUP_CHECKS_IMPLEMENTATION = true, NEW_CAP_DEFAULT = "off",
    USE_FALLBACK_WHEN_AVAILABLE = true, CALL_WITHOUT_CHECK = false).*
}
// 坏的：渠道声明撒谎（多声明了分账），启动时没查，调用那一刻才炸。
module S06_liar_no_check {
  import CapScenario.*
  import CapabilityNegotiation(CAPS = caps, NEW_CAPS = newCaps, CHANNEL_DECLARED = declaredLiar,
    CHANNEL_IMPLEMENTED = implementedHonest, WANTED = wanted, ALLOWED = allowed, HAS_FALLBACK = hasFallback,
    STARTUP_CHECKS_IMPLEMENTATION = false, NEW_CAP_DEFAULT = "off",
    USE_FALLBACK_WHEN_AVAILABLE = true, CALL_WITHOUT_CHECK = false).*
}
// 好的对照：同一个撒谎的声明，启动时查了，直接拒绝注册，不会等到调用才炸。
module S06_liar_with_check {
  import CapScenario.*
  import CapabilityNegotiation(CAPS = caps, NEW_CAPS = newCaps, CHANNEL_DECLARED = declaredLiar,
    CHANNEL_IMPLEMENTED = implementedHonest, WANTED = wanted, ALLOWED = allowed, HAS_FALLBACK = hasFallback,
    STARTUP_CHECKS_IMPLEMENTATION = true, NEW_CAP_DEFAULT = "off",
    USE_FALLBACK_WHEN_AVAILABLE = true, CALL_WITHOUT_CHECK = false).*
}
// 坏的：新能力没声明也当成支持——老渠道突然「被支持」了代付。
module S06_new_cap_default_on {
  import CapScenario.*
  import CapabilityNegotiation(CAPS = caps, NEW_CAPS = newCaps, CHANNEL_DECLARED = declaredHonest,
    CHANNEL_IMPLEMENTED = implementedHonest, WANTED = Set("PARTIAL_REFUND", "PRE_AUTH"), ALLOWED = caps,
    HAS_FALLBACK = hasFallback,
    STARTUP_CHECKS_IMPLEMENTATION = true, NEW_CAP_DEFAULT = "on",
    USE_FALLBACK_WHEN_AVAILABLE = true, CALL_WITHOUT_CHECK = false).*
}
// 坏的：分账明明登记了兜底，却不用，直接报不支持。
module S06_fallback_not_used {
  import CapScenario.*
  import CapabilityNegotiation(CAPS = caps, NEW_CAPS = newCaps, CHANNEL_DECLARED = declaredHonest,
    CHANNEL_IMPLEMENTED = implementedHonest, WANTED = wanted, ALLOWED = allowed, HAS_FALLBACK = hasFallback,
    STARTUP_CHECKS_IMPLEMENTATION = true, NEW_CAP_DEFAULT = "off",
    USE_FALLBACK_WHEN_AVAILABLE = false, CALL_WITHOUT_CHECK = false).*
}
// 坏的：核心流程不求交集，直接把请求转给渠道，渠道没实现就当场炸。
module S06_call_without_check {
  import CapScenario.*
  import CapabilityNegotiation(CAPS = caps, NEW_CAPS = newCaps, CHANNEL_DECLARED = declaredHonest,
    CHANNEL_IMPLEMENTED = implementedHonest, WANTED = wanted, ALLOWED = allowed, HAS_FALLBACK = hasFallback,
    STARTUP_CHECKS_IMPLEMENTATION = true, NEW_CAP_DEFAULT = "off",
    USE_FALLBACK_WHEN_AVAILABLE = true, CALL_WITHOUT_CHECK = true).*
}
// 坏的：NEW_CAP_DEFAULT 写了个表外的值，启动时就该查出来。
module S06_bad_config {
  import CapScenario.*
  import CapabilityNegotiation(CAPS = caps, NEW_CAPS = newCaps, CHANNEL_DECLARED = declaredHonest,
    CHANNEL_IMPLEMENTED = implementedHonest, WANTED = wanted, ALLOWED = allowed, HAS_FALLBACK = hasFallback,
    STARTUP_CHECKS_IMPLEMENTATION = true, NEW_CAP_DEFAULT = "yes",
    USE_FALLBACK_WHEN_AVAILABLE = true, CALL_WITHOUT_CHECK = false).*
}

// ═════════════════════════════════════════════════════════════════════════════
// 变体 S29：可扩展接口契约
//
// 接口只增不改：老的一方收到带新字段的数据要能忽略不认识的字段继续工作；
// 新的一方收到没有新字段的老数据要有缺省值；改了老字段的含义会让老调用方出错；
// 枚举加了新值，老的一方遇到不认识的值必须有明确处理，不能什么都不做就继续跑。
// ═════════════════════════════════════════════════════════════════════════════

module ExtensibleContract {

  // ───────────── 业务填的（扩展点） ─────────────

  // 接口每一版新增字段的声明：字段名、从第几版开始有。只应该往后追加。
  const SCHEMA: List[{ name: str, versionAdded: int }]

  // ───────────── 落地时要定的事 ─────────────

  // 收到消息的这一方认不认识新加的「优惠券」字段（新字段的接收方是不是已经升级过）。
  const RECEIVER_KNOWS_COUPON_FIELD: bool

  // 老的一方（没升级过）遇到不认识的字段，是「忽略」还是「直接出错/崩溃」。正确答案是忽略。
  const FIELD_UNKNOWN_POLICY: str

  // 新的一方收到老消息（没有优惠券字段），是不是补了一个等于旧行为的缺省值。
  const MISSING_FIELD_DEFAULT_OK: bool

  // 落地时犯的错：有没有人悄悄改了老字段（比如「金额」）的含义，而不是只追加新字段。
  const OLD_FIELD_MEANING_CHANGED: bool

  // 当前这个接收方是不是还停留在老版本的理解上（没跟着改含义走）。
  const RECEIVER_IS_OLD: bool

  // 通知状态码加了新值，老订阅方遇到不认识的值怎么处理：
  //   "ignore"    不认识就先放着，不往下处理（安全，但这条通知相当于没生效）
  //   "default"   映射成一个声明好的默认状态继续走
  //   "error"     明确报错/进死信队列，不装作什么都没发生
  //   "unhandled" 代码里压根没有这个分支，出来什么全看运气（禁止）
  const CODE_UNKNOWN_POLICY: str

  // ───────────── 状态 ─────────────

  type State = {
    phase: str,          // "idle" | "done"
    couponResult: str,
    amountResult: str,
    codeResult: str,
  }

  var s: State

  // 步骤表自己合不合规，启动时就能查：每一版的字段只能往后追加，不能把旧版本号写在新版本号后面。
  pure val wellFormed =
    SCHEMA.indices().forall(i => SCHEMA.indices().forall(j =>
      i < j implies SCHEMA[i].versionAdded <= SCHEMA[j].versionAdded))

  // ───────────── 框架：固定的流程 ─────────────

  pure def couponOutcome(hasCoupon: bool): str =
    if (hasCoupon)
      (if (RECEIVER_KNOWS_COUPON_FIELD) "read"
       else if (FIELD_UNKNOWN_POLICY == "ignore") "ignoredFieldOk"
       else "crash")
    else
      (if (RECEIVER_KNOWS_COUPON_FIELD)
        (if (MISSING_FIELD_DEFAULT_OK) "defaultedOk" else "missingNoDefaultError")
       else "notApplicable")

  pure val amountOutcome: str =
    if (OLD_FIELD_MEANING_CHANGED and RECEIVER_IS_OLD) "corrupted" else "correct"

  pure def codeOutcome(codeIsNew: bool): str =
    if (not(codeIsNew)) "notApplicable"
    else if (CODE_UNKNOWN_POLICY == "ignore") "ignoredCodeOk"
    else if (CODE_UNKNOWN_POLICY == "default") "defaultedCodeOk"
    else if (CODE_UNKNOWN_POLICY == "error") "erroredCodeOk"
    else "unhandledCorruption"

  action init = s' = { phase: "idle", couponResult: "", amountResult: "", codeResult: "" }

  // 来一条消息：有没有带优惠券字段、状态码是不是新加的那两个值之一，都不由框架控制。
  action receive = {
    nondet hasCoupon = Set(true, false).oneOf()
    nondet codeIsNew = Set(true, false).oneOf()
    all {
      s.phase == "idle",
      s' = { phase: "done",
        couponResult: couponOutcome(hasCoupon),
        amountResult: amountOutcome,
        codeResult: codeOutcome(codeIsNew) },
    }
  }

  action step = any { receive, all { s.phase == "done", s' = s } }

  // ───────────── 规则 ─────────────

  /// 规则一：老的一方遇到不认识的新字段，绝不会崩溃——忽略它继续工作。
  val fieldNeverCrashes = (s.phase == "done") implies (s.couponResult != "crash")

  /// 规则二：新的一方遇到老消息（没有新字段），一定有缺省值可用，不会平白报错。
  val newReceiverHandlesMissing = (s.phase == "done") implies (s.couponResult != "missingNoDefaultError")

  /// 规则三：老字段的含义不会被悄悄改掉——老接收方按老含义读永远是对的。
  val fieldMeaningStable = (s.phase == "done") implies (s.amountResult == "correct")

  /// 规则四：遇到不认识的枚举新值，必须有明确处理（忽略、给缺省值、报错三选一都行），
  /// 不许「代码里压根没这个分支」。
  val enumHandledExplicitly = (s.phase == "done") implies (s.codeResult != "unhandledCorruption")

  val allRules = and { fieldNeverCrashes, newReceiverHandlesMissing, fieldMeaningStable, enumHandledExplicitly }
}

// ───────────── 一份具体的接口版本声明：订单通知 ─────────────

module OrderNotifySchema {
  pure val schema = [
    { name: "orderId",     versionAdded: 1 },
    { name: "amountCents", versionAdded: 1 },
    { name: "couponId",    versionAdded: 2 },   // 第 2 版新增，老消费者不认识
  ]
  // 写错了的版本声明：字段顺序和版本号对不上（后声明的字段版本号反而更小）
  pure val badSchema = [
    { name: "orderId",     versionAdded: 1 },
    { name: "couponId",    versionAdded: 2 },
    { name: "amountCents", versionAdded: 1 },
  ]
}

// 好的：老的一方忽略不认识的字段，新的一方给老消息补缺省值，老字段含义没变，
// 新枚举值明确报错进死信队列。
module S29_ok_error {
  import OrderNotifySchema.*
  import ExtensibleContract(SCHEMA = schema, RECEIVER_KNOWS_COUPON_FIELD = false,
    FIELD_UNKNOWN_POLICY = "ignore", MISSING_FIELD_DEFAULT_OK = true,
    OLD_FIELD_MEANING_CHANGED = false, RECEIVER_IS_OLD = true, CODE_UNKNOWN_POLICY = "error").*
}
// 好的对照：同样合规，但新枚举值选择「忽略」而不是报错——同样不算违规，只是这条通知相当于没生效。
module S29_ok_ignore {
  import OrderNotifySchema.*
  import ExtensibleContract(SCHEMA = schema, RECEIVER_KNOWS_COUPON_FIELD = true,
    FIELD_UNKNOWN_POLICY = "ignore", MISSING_FIELD_DEFAULT_OK = true,
    OLD_FIELD_MEANING_CHANGED = false, RECEIVER_IS_OLD = false, CODE_UNKNOWN_POLICY = "ignore").*
}
// 好的对照：新枚举值选择「映射成默认状态」。
module S29_ok_default {
  import OrderNotifySchema.*
  import ExtensibleContract(SCHEMA = schema, RECEIVER_KNOWS_COUPON_FIELD = true,
    FIELD_UNKNOWN_POLICY = "ignore", MISSING_FIELD_DEFAULT_OK = true,
    OLD_FIELD_MEANING_CHANGED = false, RECEIVER_IS_OLD = false, CODE_UNKNOWN_POLICY = "default").*
}
// 坏的：老的一方遇到不认识的字段直接崩溃，而不是忽略。
module S29_field_crash {
  import OrderNotifySchema.*
  import ExtensibleContract(SCHEMA = schema, RECEIVER_KNOWS_COUPON_FIELD = false,
    FIELD_UNKNOWN_POLICY = "crash", MISSING_FIELD_DEFAULT_OK = true,
    OLD_FIELD_MEANING_CHANGED = false, RECEIVER_IS_OLD = true, CODE_UNKNOWN_POLICY = "error").*
}
// 坏的：新的一方收到老消息（没有优惠券字段），没有缺省值可用，平白报错。
module S29_missing_no_default {
  import OrderNotifySchema.*
  import ExtensibleContract(SCHEMA = schema, RECEIVER_KNOWS_COUPON_FIELD = true,
    FIELD_UNKNOWN_POLICY = "ignore", MISSING_FIELD_DEFAULT_OK = false,
    OLD_FIELD_MEANING_CHANGED = false, RECEIVER_IS_OLD = false, CODE_UNKNOWN_POLICY = "error").*
}
// 坏的：有人悄悄改了「金额」这个老字段的含义，老接收方按老含义读就读错了。
module S29_meaning_changed {
  import OrderNotifySchema.*
  import ExtensibleContract(SCHEMA = schema, RECEIVER_KNOWS_COUPON_FIELD = false,
    FIELD_UNKNOWN_POLICY = "ignore", MISSING_FIELD_DEFAULT_OK = true,
    OLD_FIELD_MEANING_CHANGED = true, RECEIVER_IS_OLD = true, CODE_UNKNOWN_POLICY = "error").*
}
// 坏的：通知状态码加了新值，老订阅方的代码里压根没有对应分支，出来什么全看运气。
module S29_enum_unhandled {
  import OrderNotifySchema.*
  import ExtensibleContract(SCHEMA = schema, RECEIVER_KNOWS_COUPON_FIELD = false,
    FIELD_UNKNOWN_POLICY = "ignore", MISSING_FIELD_DEFAULT_OK = true,
    OLD_FIELD_MEANING_CHANGED = false, RECEIVER_IS_OLD = true, CODE_UNKNOWN_POLICY = "unhandled").*
}
// 坏的：版本声明写错了，字段顺序和版本号对不上。
module S29_bad_schema {
  import OrderNotifySchema.*
  import ExtensibleContract(SCHEMA = badSchema, RECEIVER_KNOWS_COUPON_FIELD = false,
    FIELD_UNKNOWN_POLICY = "ignore", MISSING_FIELD_DEFAULT_OK = true,
    OLD_FIELD_MEANING_CHANGED = false, RECEIVER_IS_OLD = true, CODE_UNKNOWN_POLICY = "error").*
}

// ═════════════════════════════════════════════════════════════════════════════
// 变体 S29 的改名表（卡第 2 节「改名怎么办」、硬规则 9 和 11、验收办法 (f)）
//
// 改名登记成一张表：旧名、新名（或「已删除」加原因）、从哪一版起弃用、哪一版删除。
// 读入时框架先查表改写，主流程只认新名。下面两个模块：
//   RenameTable    一个程序：启动查表、读入改写、分层合并、版本往前走
//   RenameRollout  几个实例滚动发布、回滚，同一份配置新老程序一起读
// ═════════════════════════════════════════════════════════════════════════════

module RenameTable {

  // ───────────── 业务填的 ─────────────

  // 改名表一行。new 为 "" 表示「已删除」，这时 note 是原因；否则 note 是来源说明。
  type Row = { old: str, new: str, since: int, removeIn: int, note: str }
  // 使用者写下的一项：名字和所在的层（数字大的优先）。值跟着这一项走。
  type Entry = { name: str, layer: int }

  const TABLE: List[Row]
  const CURRENT: Set[str]          // 现行清单：现在认得的名字
  const ENTRIES: Set[Entry]        // 使用者可能写下的项；实际配置是它的任意子集

  // ───────────── 落地时要定的事 ─────────────

  const START_VERSION: int
  const MAX_VERSION: int
  const MAX_JUMP: int              // 一次升级最多跨几版
  const PREFLIGHT: bool            // 升级前先用目标版本的表查一遍存着的配置，会失败就不升

  // 启动时怎么查表：
  //   "full"    新名认得、旧名不重复、旧名不在现行清单里、删除版本晚于弃用版本
  //   "newOnly" 只查卡上写明的：新名认得、旧名不重复
  //   "lazy"    不查，用到哪一行算哪一行
  const TABLE_CHECK: str
  // 真：每一层各自改写，再按层合并。假：先按原名跨层合并，再改写（层的信息丢了）。
  const REWRITE_BEFORE_MERGE: bool
  // 两个名字落到同一个新名上："error" 报错 | "newWins" 新名赢 | "lastRead" 后读到的赢
  const BOTH_POLICY: str
  const TELL_IGNORED: bool         // 有一项因为撞上而不生效时，说不说
  const UNKNOWN_POLICY: str        // 两张单子都没有的名字："error" | "ignore"
  const REMOVED_POLICY: str        // 读到「已删除」的行："error" | "warnIgnore"
  // 从哪一版起报错："atRemoveIn" 删除版本起 | "late" 晚一版 | "early" 早一版
  const EXPIRY_POLICY: str
  const KEEP_EXPIRED_ROWS: bool    // 过了删除版本，这一行还留不留在表里
  // 旧名告警："perName" 每个名字每个进程一次 | "perRead" 每次读入都打 |
  //           "perProcess" 整个进程只打一回 | "firstOnly" 每次只列一个 | "never"
  const WARN_MODE: str
  const REWRITE_KEEPS_VALUE: bool  // 改写时值原样带过去

  // ───────────── 对扩展点的假设 ─────────────
  // 一行只换名字，不换含义和单位。换了含义的不该进改名表。

  // ───────────── 状态 ─────────────

  type Win = { target: str, name: str, layer: int, changed: bool }
  type Hint = { name: str, tip: str }

  type State = {
    phase: str,            // "idle" | "ready" | "failed"
    ver: int,
    cfg: Set[Entry],       // 配置中心里存着的配置
    eff: Set[Win],         // 主流程拿到的值；同一个新名有两项，说明谁赢没有定
    hints: Set[Hint],      // 报错里带的新名或原因
    ignored: Set[str],     // 告知过「这一项没生效」的名字
    told: Set[str],        // 本进程已经告警过的旧名
    knows: Set[str],       // 使用者从历次告警里知道会删掉的旧名（跨进程）
    repeated: bool,        // 同一进程里同一个旧名告警过两次
    reloads: int,
    surprise: bool,        // 升级后起不来，而之前从没提过这个名字
  }

  var s: State

  // ───────────── 按卡面写的参照答案（规则用它，不受落地选择影响） ─────────────

  pure def isRenamed(n: str): bool = TABLE.indices().exists(i => TABLE[i].old == n and TABLE[i].new != "")
  pure def isRemoved(n: str): bool = TABLE.indices().exists(i => TABLE[i].old == n and TABLE[i].new == "")
  pure def known(n: str): bool = CURRENT.contains(n) or isRenamed(n) or isRemoved(n)
  pure def specTarget(n: str): str =
    if (CURRENT.contains(n) or not(isRenamed(n))) n
    else TABLE[TABLE.indices().filter(i => TABLE[i].old == n).fold(0, (a, i) => if (i > a) i else a)].new
  pure def specExpired(n: str, v: int): bool =
    not(CURRENT.contains(n)) and TABLE.indices().exists(i => TABLE[i].old == n and TABLE[i].new != "" and v >= TABLE[i].removeIn)
  pure def specDeprecated(n: str, v: int): bool =
    not(CURRENT.contains(n)) and TABLE.indices().exists(i => TABLE[i].old == n and TABLE[i].new != "" and v >= TABLE[i].since)

  // 现在认得的新名、旧名不重复、旧名没被重新启用、删除版本晚于弃用版本（G2 撞名、写了不生效）
  pure val newNamesKnown = TABLE.indices().forall(i => TABLE[i].new == "" or CURRENT.contains(TABLE[i].new))
  pure val oldNamesUnique = TABLE.indices().forall(i => TABLE.indices().forall(j => TABLE[i].old == TABLE[j].old implies i == j))
  pure val oldNamesRetired = TABLE.indices().forall(i => not(CURRENT.contains(TABLE[i].old)))
  pure val hasWindow = TABLE.indices().forall(i => TABLE[i].removeIn > TABLE[i].since)
  pure val wellFormed = and {
    newNamesKnown, oldNamesUnique, oldNamesRetired, hasWindow,
    Set("full", "newOnly", "lazy").contains(TABLE_CHECK),
    Set("error", "newWins", "lastRead").contains(BOTH_POLICY),
    Set("error", "ignore").contains(UNKNOWN_POLICY),
    Set("error", "warnIgnore").contains(REMOVED_POLICY),
    Set("atRemoveIn", "late", "early").contains(EXPIRY_POLICY),
    Set("perName", "perRead", "perProcess", "firstOnly", "never").contains(WARN_MODE),
  }

  pure val tableAccepted: bool =
    if (TABLE_CHECK == "full") newNamesKnown and oldNamesUnique and oldNamesRetired and hasWindow
    else if (TABLE_CHECK == "newOnly") newNamesKnown and oldNamesUnique
    else true

  // ───────────── 框架：固定的流程 ─────────────

  // 框架手里的表：查一个名字，在版本 v 上看得见哪一行（下标；-1 表示没有）。
  pure def rowOf(n: str, v: int): int =
    TABLE.indices().filter(i => TABLE[i].old == n and (KEEP_EXPIRED_ROWS or v < TABLE[i].removeIn))
      .fold(-1, (a, i) => if (a == -1 or i < a) i else a)

  pure def expiredAt(r: Row, v: int): bool =
    if (EXPIRY_POLICY == "atRemoveIn") v >= r.removeIn
    else if (EXPIRY_POLICY == "late") v > r.removeIn
    else v >= r.removeIn - 1

  // 一项怎么分类："pass" 放行 | "drop" 悄悄或带告警地丢掉 | "unknown" | "removed" | "expired"
  pure def kind(n: str, v: int): str = {
    val i = rowOf(n, v)
    if (i >= 0) {
      if (TABLE[i].new == "") (if (REMOVED_POLICY == "error") "removed" else "drop")
      else if (expiredAt(TABLE[i], v)) "expired"
      else "pass"
    } else if (CURRENT.contains(n)) "pass"
    else if (UNKNOWN_POLICY == "error") "unknown"
    else "drop"
  }

  pure def rewrite(e: Entry, v: int): Win = {
    val i = rowOf(e.name, v)
    val t = if (i >= 0) TABLE[i].new else e.name
    { target: t, name: e.name, layer: e.layer, changed: t != e.name and not(REWRITE_KEEPS_VALUE) }
  }

  // 参与撞名判断和合并的项
  pure def candidates(cfg: Set[Entry], v: int): Set[Win] = {
    val passed = cfg.filter(e => kind(e.name, v) == "pass").map(e => rewrite(e, v))
    if (REWRITE_BEFORE_MERGE) passed
    else passed.filter(w => not(passed.exists(x => x.name == w.name and x.layer > w.layer)))
  }

  // 同一层（先合并后改写时不分层）里两个名字落到同一个新名
  pure def collides(a: Win, b: Win): bool =
    a.target == b.target and a.name != b.name and (not(REWRITE_BEFORE_MERGE) or a.layer == b.layer)

  // 一组撞在一起的项里，哪些可能赢。多于一个就是谁赢没有定。
  pure def resolve(g: Set[Win]): Set[Win] = {
    val fresh = g.filter(w => w.name == w.target)
    if (BOTH_POLICY == "newWins" and fresh.size() > 0) fresh else g
  }

  pure def winners(cs: Set[Win]): Set[Win] =
    cs.map(c => c.target).map(t => {
      val g = cs.filter(w => w.target == t)
      val top = if (REWRITE_BEFORE_MERGE) g.filter(w => not(g.exists(x => x.layer > w.layer))) else g
      resolve(top)
    }).flatten()

  // 告警里列哪些旧名（只列已经到了弃用版本的）
  pure def deprecatedIn(cfg: Set[Entry], v: int): Set[str] =
    cfg.map(e => e.name).filter(n => {
      val i = rowOf(n, v)
      i >= 0 and v >= TABLE[i].since
    })

  pure def notices(dep: Set[str], told: Set[str]): Set[Set[str]] =
    if (WARN_MODE == "perName") Set(dep.exclude(told))
    else if (WARN_MODE == "perRead") Set(dep)
    else if (WARN_MODE == "perProcess") Set(if (told.size() == 0) dep else Set())
    else if (WARN_MODE == "firstOnly") (if (dep.size() == 0) Set(Set()) else dep.map(n => Set(n)))
    else Set(Set())

  // 读入一份配置。表没过启动检查就什么都不读。
  pure def load(st: State, cfg: Set[Entry], v: int, note: Set[str]): State = {
    val cs = candidates(cfg, v)
    val clash = cs.exists(a => cs.exists(b => collides(a, b)))
    val bad = cfg.filter(e => Set("unknown", "removed", "expired").contains(kind(e.name, v)))
    val failed = not(tableAccepted) or bad.size() > 0 or (clash and BOTH_POLICY == "error")
    val hints = cfg.filter(e => Set("removed", "expired").contains(kind(e.name, v))).map(e => {
      val i = rowOf(e.name, v)
      { name: e.name, tip: if (TABLE[i].new == "") TABLE[i].note else TABLE[i].new }
    })
    val lost = cs.exclude(winners(cs)).filter(w => cs.exists(x => collides(w, x))).map(w => w.name)
    { ...st,
      phase: if (failed) "failed" else "ready",
      ver: v,
      cfg: cfg,
      eff: if (failed) Set() else winners(cs),
      hints: hints,
      ignored: if (TELL_IGNORED) lost else Set(),
      told: st.told.union(note),
      knows: st.knows.union(note),
      repeated: st.repeated or note.intersect(st.told).size() > 0 }
  }

  action init = s' = { phase: "idle", ver: START_VERSION, cfg: Set(), eff: Set(), hints: Set(),
    ignored: Set(), told: Set(), knows: Set(), repeated: false, reloads: 0, surprise: false }

  action startup = {
    nondet cfg = ENTRIES.powerset().oneOf()
    nondet note = notices(deprecatedIn(cfg, s.ver), s.told).oneOf()
    all { s.phase == "idle", s' = load(s, cfg, s.ver, note) }
  }

  // 同一个进程里配置变了，重新读一次
  action reload = {
    nondet cfg = ENTRIES.powerset().oneOf()
    nondet note = notices(deprecatedIn(cfg, s.ver), s.told).oneOf()
    all { s.phase != "idle", s.reloads < 1, s' = { ...load(s, cfg, s.ver, note), reloads: s.reloads + 1 } }
  }

  // 升级程序：新进程，配置中心里还是原来那份
  action upgrade = {
    nondet j = 1.to(MAX_JUMP).oneOf()
    val v = s.ver + j
    nondet note = notices(deprecatedIn(s.cfg, v), Set()).oneOf()
    val dead = s.cfg.map(e => e.name).filter(n => specExpired(n, v))
    all {
      s.phase != "idle",
      v <= MAX_VERSION,
      not(PREFLIGHT) or dead.size() == 0,
      val fresh = { ...s, told: Set(), reloads: 0 }
      val after = load(fresh, s.cfg, v, note)
      s' = { ...after,
        surprise: s.surprise or (after.phase == "failed" and not(dead.subseteq(s.knows))) },
    }
  }

  action stay = s' = s

  action step = any { startup, reload, upgrade, stay }

  // ───────────── 规则 ─────────────

  val written = s.cfg.map(e => e.name)
  // 这份配置没有任何毛病：名字都认得、没有已删除和过期的、没有两个名字指同一件事
  val clean = and {
    written.forall(n => known(n) and not(isRemoved(n) and not(CURRENT.contains(n))) and not(specExpired(n, s.ver))),
    written.forall(a => written.forall(b => specTarget(a) == specTarget(b) implies a == b)),
  }
  val sameLayerClash = s.cfg.exists(a => s.cfg.exists(b =>
    a.layer == b.layer and a.name != b.name and specTarget(a.name) == specTarget(b.name)))

  /// 硬规则 11：主流程只见到现行清单里的名字。
  val mainSeesOnlyCurrent = s.eff.forall(w => CURRENT.contains(w.target))

  /// 第 2 节「读入时先查表改写」、硬规则 9「到期前仍可解码」、验收 (f) 前两例：
  /// 配置没毛病就能读进来，每一项都落到它该落的名字上。
  val namesLandCorrectly = (s.phase != "idle" and clean and tableAccepted) implies and {
    s.phase == "ready",
    s.cfg.forall(e => s.eff.exists(w => w.target == specTarget(e.name))),
  }

  /// G2-5「覆盖顺序写进定义」：生效的那一项在最高的层上，改名不改变层的先后。
  val higherLayerWins = s.eff.forall(w =>
    not(s.cfg.exists(e => specTarget(e.name) == w.target and e.layer > w.layer)))

  /// 第 2 节「新旧两个名字同时给了」：结果不随读入顺序变。
  val orderIndependent = s.eff.forall(a => s.eff.forall(b => a.target == b.target implies a == b))

  /// 同上、G2「写了不生效」、验收 (f) 第三例：同一层撞上了，要么报错，要么新名赢并说出哪项没生效。
  val conflictNotSilent = (s.phase == "ready" and sameLayerClash) implies s.cfg.forall(a => s.cfg.forall(b =>
    (a.layer == b.layer and a.name != b.name and specTarget(a.name) == specTarget(b.name)) implies
      ((a.name == specTarget(a.name) or s.ignored.contains(a.name)) and
       (CURRENT.contains(a.name) or CURRENT.contains(b.name)))))

  /// G2-3、验收 (f) 第四例：两张单子都没有的名字报错。
  val unknownRejected = written.exists(n => not(known(n))) implies s.phase != "ready"

  /// 第 2 节「已经不起作用的旧名读到就报错并写出原因，不等删除版本」。
  val removedRejected = (s.phase != "idle" and tableAccepted) implies
    written.forall(n => (isRemoved(n) and not(CURRENT.contains(n))) implies (
      s.phase == "failed" and
      TABLE.indices().exists(i => TABLE[i].old == n and s.hints.contains({ name: n, tip: TABLE[i].note }))))

  /// 第 2 节「过了删除期限，旧名变成报错并给出新名」。
  val expiredNamesNewName = (s.phase != "idle" and tableAccepted) implies
    written.forall(n => specExpired(n, s.ver) implies
      (s.phase == "failed" and s.hints.contains({ name: n, tip: specTarget(n) })))

  /// 第 2 节「要不要告诉使用者」「一次列全」：用着旧名并且起来了，每个旧名都提过。
  val userTold = s.phase == "ready" implies
    written.forall(n => specDeprecated(n, s.ver) implies s.told.contains(n))

  /// 第 2 节「建议告警一次」。
  val notRepeated = not(s.repeated)

  /// 第 6 节「一行只把旧名换成新名，不改变行为」。
  val valueUnchanged = s.eff.forall(w => not(w.changed))

  /// 落地新增：升级后因为旧名过期起不来的，之前一定提过这个名字。
  val noUpgradeSurprise = not(s.surprise)

  /// 第 2 节「启动时查整张表」：表有毛病，启动就过不去。
  val badTableStopsStartup = not(newNamesKnown and oldNamesUnique and oldNamesRetired and hasWindow) implies s.phase != "ready"

  val allRules = and {
    mainSeesOnlyCurrent, namesLandCorrectly, higherLayerWins, orderIndependent, conflictNotSilent,
    unknownRejected, removedRejected, expiredNamesNewName, userTold, notRepeated, valueUnchanged,
    noUpgradeSurprise, badTableStopsStartup,
  }

  // ───────────── 探针（不在 allRules 里） ─────────────

  /// 写配置的人想这样假设：低层还留着旧名时，在高层用新名盖掉它（或反过来），系统能起来。
  val crossLayerOverrideStarts =
    (s.phase != "idle" and tableAccepted and not(sameLayerClash) and
     written.forall(n => known(n) and not(isRemoved(n)) and not(specExpired(n, s.ver))))
      implies s.phase == "ready"
}

// ───────────── 几个实例滚动发布时的改名 ─────────────

module RenameRollout {

  // ───────────── 落地时要定的事 ─────────────

  // 配置什么时候从旧名改成新名：
  //   "anytime"     随时
  //   "allUpgraded" 所有实例升级完
  //   "noRollback"  所有实例升级完，并且宣布不再回滚
  //   "writeBoth"   发布期间两个名字都写上
  const SWITCH_WHEN: str
  const OLD_PROGRAM_UNKNOWN: str   // 老程序遇到新名："ignore" | "error"
  const NEW_PROGRAM_BOTH: str      // 新程序两个都读到："error" | "newWins"

  type State = { upgraded: int, committed: bool, names: Set[str] }

  var s: State

  pure val INSTANCES = 2
  pure val wellFormed = and {
    Set("anytime", "allUpgraded", "noRollback", "writeBoth").contains(SWITCH_WHEN),
    Set("ignore", "error").contains(OLD_PROGRAM_UNKNOWN),
    Set("error", "newWins").contains(NEW_PROGRAM_BOTH),
  }

  // 一个实例读这份配置的结果："value" 拿到使用者给的值 | "default" 悄悄用了缺省 | "fail" 起不来
  pure def oldReads(names: Set[str]): str =
    if (names.contains("new") and OLD_PROGRAM_UNKNOWN == "error") "fail"
    else if (names.contains("old")) "value"
    else "default"

  pure def newReads(names: Set[str]): str =
    if (names.size() > 1 and NEW_PROGRAM_BOTH == "error") "fail" else "value"

  action init = s' = { upgraded: 0, committed: false, names: Set("old") }

  action upgradeOne = all { s.upgraded < INSTANCES, s' = { ...s, upgraded: s.upgraded + 1 } }
  action rollbackOne = all { s.upgraded > 0, not(s.committed), s' = { ...s, upgraded: s.upgraded - 1 } }
  action commit = all { s.upgraded == INSTANCES, s' = { ...s, committed: true } }

  action switchName = all {
    s.names == Set("old"),
    SWITCH_WHEN == "anytime" or
      (SWITCH_WHEN == "allUpgraded" and s.upgraded == INSTANCES) or
      (SWITCH_WHEN == "noRollback" and s.committed),
    s' = { ...s, names: Set("new") },
  }
  action addSecondName = all {
    SWITCH_WHEN == "writeBoth", s.names == Set("old"), s' = { ...s, names: Set("old", "new") } }

  action stay = s' = s

  action step = any { upgradeOne, rollbackOne, commit, switchName, addSecondName, stay }

  val results: Set[str] =
    (if (s.upgraded < INSTANCES) Set(oldReads(s.names)) else Set())
      .union(if (s.upgraded > 0) Set(newReads(s.names)) else Set())

  /// 硬规则 9「到期前仍可解码」放到多个实例上：没有实例因为配置里的名字起不来。
  val noInstanceFails = not(results.contains("fail"))

  /// G2「写了不生效」：没有实例悄悄用了缺省值。
  val noSilentDefault = not(results.contains("default"))

  val allRules = and { noInstanceFails, noSilentDefault }
}

// ───────────── 改名表的具体数据 ─────────────

module RenameData {
  pure val current = Set("readTimeoutMs", "retryMax")
  pure def row(o, n, note) = { old: o, new: n, since: 2, removeIn: 3, note: note }
  pure val table = [
    row("timeout", "readTimeoutMs", "第 2 版：名字里带上单位"),
    row("retries", "retryMax", "第 2 版：和其他上限项对齐"),
    row("enableX", "", "功能已下线"),
  ]
  // 两个旧名并到一个新名上
  pure val twoOld = [
    row("timeout", "readTimeoutMs", "第 2 版"),
    row("socketTimeout", "readTimeoutMs", "第 2 版"),
  ]
  // 新名写错
  pure val typo = [ row("timeout", "readTimeoutMS", "第 2 版"), row("retries", "retryMax", "第 2 版") ]
  // 链式改名只接了一步：httpTimeout -> timeout，timeout 后来又改了名
  pure val chain = [ row("httpTimeout", "timeout", "第 1 版"), row("timeout", "readTimeoutMs", "第 2 版") ]
  // 旧名 retryMax 后来又被新功能启用
  pure val reused = [ row("retryMax", "readTimeoutMs", "第 2 版") ]
  // 弃用和删除在同一版
  pure val noWindow = [ { old: "timeout", new: "readTimeoutMs", since: 3, removeIn: 3, note: "第 3 版" } ]

  pure val entries = Set(
    { name: "timeout", layer: 1 }, { name: "timeout", layer: 2 },
    { name: "readTimeoutMs", layer: 1 }, { name: "readTimeoutMs", layer: 2 },
    { name: "retries", layer: 1 }, { name: "enableX", layer: 1 }, { name: "zzz", layer: 1 })
  pure val twoOldEntries = Set(
    { name: "timeout", layer: 1 }, { name: "socketTimeout", layer: 1 }, { name: "readTimeoutMs", layer: 1 })
  pure val chainEntries = Set({ name: "httpTimeout", layer: 1 }, { name: "timeout", layer: 1 })
  pure val reusedEntries = Set({ name: "retryMax", layer: 1 }, { name: "readTimeoutMs", layer: 1 })
}

// 好的：启动查整张表，每层先改写再合并，同层撞名报错，每个旧名告警一次，删除版本起报错并给新名。
module S29r_ok {
  import RenameData.*
  import RenameTable(
    TABLE = table,
    CURRENT = current,
    ENTRIES = entries,
    START_VERSION = 1,
    MAX_VERSION = 3,
    MAX_JUMP = 1,
    PREFLIGHT = false,
    TABLE_CHECK = "full",
    REWRITE_BEFORE_MERGE = true,
    BOTH_POLICY = "error",
    TELL_IGNORED = true,
    UNKNOWN_POLICY = "error",
    REMOVED_POLICY = "error",
    EXPIRY_POLICY = "atRemoveIn",
    KEEP_EXPIRED_ROWS = true,
    WARN_MODE = "perName",
    REWRITE_KEEPS_VALUE = true).*
}
// 好的：同层撞名时指定新名赢，并说出旧名没生效。
module S29r_ok_new_wins {
  import RenameData.*
  import RenameTable(
    TABLE = table,
    CURRENT = current,
    ENTRIES = entries,
    START_VERSION = 1,
    MAX_VERSION = 3,
    MAX_JUMP = 1,
    PREFLIGHT = false,
    TABLE_CHECK = "full",
    REWRITE_BEFORE_MERGE = true,
    BOTH_POLICY = "newWins",
    TELL_IGNORED = true,
    UNKNOWN_POLICY = "error",
    REMOVED_POLICY = "error",
    EXPIRY_POLICY = "atRemoveIn",
    KEEP_EXPIRED_ROWS = true,
    WARN_MODE = "perName",
    REWRITE_KEEPS_VALUE = true).*
}
// 好的：允许跨版本升级，但升级前先拿目标版本的表查存着的配置。
module S29r_ok_preflight {
  import RenameData.*
  import RenameTable(
    TABLE = table,
    CURRENT = current,
    ENTRIES = entries,
    START_VERSION = 1,
    MAX_VERSION = 3,
    MAX_JUMP = 2,
    PREFLIGHT = true,
    TABLE_CHECK = "full",
    REWRITE_BEFORE_MERGE = true,
    BOTH_POLICY = "error",
    TELL_IGNORED = true,
    UNKNOWN_POLICY = "error",
    REMOVED_POLICY = "error",
    EXPIRY_POLICY = "atRemoveIn",
    KEEP_EXPIRED_ROWS = true,
    WARN_MODE = "perName",
    REWRITE_KEEPS_VALUE = true).*
}
// 坏的：先按原名跨层合并，再改写；指定新名赢。高层的旧名被低层（比如随包缺省）的新名盖掉。
module S29r_bad_merge_first {
  import RenameData.*
  import RenameTable(
    TABLE = table,
    CURRENT = current,
    ENTRIES = entries,
    START_VERSION = 1,
    MAX_VERSION = 3,
    MAX_JUMP = 1,
    PREFLIGHT = false,
    TABLE_CHECK = "full",
    REWRITE_BEFORE_MERGE = false,
    BOTH_POLICY = "newWins",
    TELL_IGNORED = true,
    UNKNOWN_POLICY = "error",
    REMOVED_POLICY = "error",
    EXPIRY_POLICY = "atRemoveIn",
    KEEP_EXPIRED_ROWS = true,
    WARN_MODE = "perName",
    REWRITE_KEEPS_VALUE = true).*
}
// 先合并后改写、撞名报错：不会取错值，但跨层覆盖的写法起不来（探针）。
module S29r_merge_first_error {
  import RenameData.*
  import RenameTable(
    TABLE = table,
    CURRENT = current,
    ENTRIES = entries,
    START_VERSION = 1,
    MAX_VERSION = 3,
    MAX_JUMP = 1,
    PREFLIGHT = false,
    TABLE_CHECK = "full",
    REWRITE_BEFORE_MERGE = false,
    BOTH_POLICY = "error",
    TELL_IGNORED = true,
    UNKNOWN_POLICY = "error",
    REMOVED_POLICY = "error",
    EXPIRY_POLICY = "atRemoveIn",
    KEEP_EXPIRED_ROWS = true,
    WARN_MODE = "perName",
    REWRITE_KEEPS_VALUE = true).*
}
// 坏的：两个名字都给时后读到的赢。
module S29r_bad_last_read {
  import RenameData.*
  import RenameTable(
    TABLE = table,
    CURRENT = current,
    ENTRIES = entries,
    START_VERSION = 1,
    MAX_VERSION = 3,
    MAX_JUMP = 1,
    PREFLIGHT = false,
    TABLE_CHECK = "full",
    REWRITE_BEFORE_MERGE = true,
    BOTH_POLICY = "lastRead",
    TELL_IGNORED = true,
    UNKNOWN_POLICY = "error",
    REMOVED_POLICY = "error",
    EXPIRY_POLICY = "atRemoveIn",
    KEEP_EXPIRED_ROWS = true,
    WARN_MODE = "perName",
    REWRITE_KEEPS_VALUE = true).*
}
// 坏的：新名赢，但不说旧名没生效。
module S29r_bad_silent_new_wins {
  import RenameData.*
  import RenameTable(
    TABLE = table,
    CURRENT = current,
    ENTRIES = entries,
    START_VERSION = 1,
    MAX_VERSION = 3,
    MAX_JUMP = 1,
    PREFLIGHT = false,
    TABLE_CHECK = "full",
    REWRITE_BEFORE_MERGE = true,
    BOTH_POLICY = "newWins",
    TELL_IGNORED = false,
    UNKNOWN_POLICY = "error",
    REMOVED_POLICY = "error",
    EXPIRY_POLICY = "atRemoveIn",
    KEEP_EXPIRED_ROWS = true,
    WARN_MODE = "perName",
    REWRITE_KEEPS_VALUE = true).*
}
// 坏的：只定了「新名赢」，两个旧名并到一个新名上、又没写新名时，谁赢没定。
module S29r_bad_two_old {
  import RenameData.*
  import RenameTable(
    TABLE = twoOld,
    CURRENT = current,
    ENTRIES = twoOldEntries,
    START_VERSION = 1,
    MAX_VERSION = 3,
    MAX_JUMP = 1,
    PREFLIGHT = false,
    TABLE_CHECK = "full",
    REWRITE_BEFORE_MERGE = true,
    BOTH_POLICY = "newWins",
    TELL_IGNORED = true,
    UNKNOWN_POLICY = "error",
    REMOVED_POLICY = "error",
    EXPIRY_POLICY = "atRemoveIn",
    KEEP_EXPIRED_ROWS = true,
    WARN_MODE = "perName",
    REWRITE_KEEPS_VALUE = true).*
}
// 两个旧名同时给了按撞名报错。
module S29r_two_old_error {
  import RenameData.*
  import RenameTable(
    TABLE = twoOld,
    CURRENT = current,
    ENTRIES = twoOldEntries,
    START_VERSION = 1,
    MAX_VERSION = 3,
    MAX_JUMP = 1,
    PREFLIGHT = false,
    TABLE_CHECK = "full",
    REWRITE_BEFORE_MERGE = true,
    BOTH_POLICY = "error",
    TELL_IGNORED = true,
    UNKNOWN_POLICY = "error",
    REMOVED_POLICY = "error",
    EXPIRY_POLICY = "atRemoveIn",
    KEEP_EXPIRED_ROWS = true,
    WARN_MODE = "perName",
    REWRITE_KEEPS_VALUE = true).*
}
// 坏的：两张单子都没有的名字悄悄忽略。
module S29r_bad_unknown_ignored {
  import RenameData.*
  import RenameTable(
    TABLE = table,
    CURRENT = current,
    ENTRIES = entries,
    START_VERSION = 1,
    MAX_VERSION = 3,
    MAX_JUMP = 1,
    PREFLIGHT = false,
    TABLE_CHECK = "full",
    REWRITE_BEFORE_MERGE = true,
    BOTH_POLICY = "error",
    TELL_IGNORED = true,
    UNKNOWN_POLICY = "ignore",
    REMOVED_POLICY = "error",
    EXPIRY_POLICY = "atRemoveIn",
    KEEP_EXPIRED_ROWS = true,
    WARN_MODE = "perName",
    REWRITE_KEEPS_VALUE = true).*
}
// 坏的：「已删除」的行只告警，收下不起作用。
module S29r_bad_removed_ignored {
  import RenameData.*
  import RenameTable(
    TABLE = table,
    CURRENT = current,
    ENTRIES = entries,
    START_VERSION = 1,
    MAX_VERSION = 3,
    MAX_JUMP = 1,
    PREFLIGHT = false,
    TABLE_CHECK = "full",
    REWRITE_BEFORE_MERGE = true,
    BOTH_POLICY = "error",
    TELL_IGNORED = true,
    UNKNOWN_POLICY = "error",
    REMOVED_POLICY = "warnIgnore",
    EXPIRY_POLICY = "atRemoveIn",
    KEEP_EXPIRED_ROWS = true,
    WARN_MODE = "perName",
    REWRITE_KEEPS_VALUE = true).*
}
// 坏的：删除版本当版还照收。
module S29r_bad_expiry_late {
  import RenameData.*
  import RenameTable(
    TABLE = table,
    CURRENT = current,
    ENTRIES = entries,
    START_VERSION = 1,
    MAX_VERSION = 3,
    MAX_JUMP = 1,
    PREFLIGHT = false,
    TABLE_CHECK = "full",
    REWRITE_BEFORE_MERGE = true,
    BOTH_POLICY = "error",
    TELL_IGNORED = true,
    UNKNOWN_POLICY = "error",
    REMOVED_POLICY = "error",
    EXPIRY_POLICY = "late",
    KEEP_EXPIRED_ROWS = true,
    WARN_MODE = "perName",
    REWRITE_KEEPS_VALUE = true).*
}
// 坏的：没到删除版本就报错。
module S29r_bad_expiry_early {
  import RenameData.*
  import RenameTable(
    TABLE = table,
    CURRENT = current,
    ENTRIES = entries,
    START_VERSION = 1,
    MAX_VERSION = 3,
    MAX_JUMP = 1,
    PREFLIGHT = false,
    TABLE_CHECK = "full",
    REWRITE_BEFORE_MERGE = true,
    BOTH_POLICY = "error",
    TELL_IGNORED = true,
    UNKNOWN_POLICY = "error",
    REMOVED_POLICY = "error",
    EXPIRY_POLICY = "early",
    KEEP_EXPIRED_ROWS = true,
    WARN_MODE = "perName",
    REWRITE_KEEPS_VALUE = true).*
}
// 坏的：到了删除版本把表里那一行也删了，报错给不出新名。
module S29r_bad_row_dropped {
  import RenameData.*
  import RenameTable(
    TABLE = table,
    CURRENT = current,
    ENTRIES = entries,
    START_VERSION = 1,
    MAX_VERSION = 3,
    MAX_JUMP = 1,
    PREFLIGHT = false,
    TABLE_CHECK = "full",
    REWRITE_BEFORE_MERGE = true,
    BOTH_POLICY = "error",
    TELL_IGNORED = true,
    UNKNOWN_POLICY = "error",
    REMOVED_POLICY = "error",
    EXPIRY_POLICY = "atRemoveIn",
    KEEP_EXPIRED_ROWS = false,
    WARN_MODE = "perName",
    REWRITE_KEEPS_VALUE = true).*
}
// 坏的：改写了但从不告诉使用者。
module S29r_bad_warn_never {
  import RenameData.*
  import RenameTable(
    TABLE = table,
    CURRENT = current,
    ENTRIES = entries,
    START_VERSION = 1,
    MAX_VERSION = 3,
    MAX_JUMP = 1,
    PREFLIGHT = false,
    TABLE_CHECK = "full",
    REWRITE_BEFORE_MERGE = true,
    BOTH_POLICY = "error",
    TELL_IGNORED = true,
    UNKNOWN_POLICY = "error",
    REMOVED_POLICY = "error",
    EXPIRY_POLICY = "atRemoveIn",
    KEEP_EXPIRED_ROWS = true,
    WARN_MODE = "never",
    REWRITE_KEEPS_VALUE = true).*
}
// 坏的：每次读入都告警。
module S29r_bad_warn_every_read {
  import RenameData.*
  import RenameTable(
    TABLE = table,
    CURRENT = current,
    ENTRIES = entries,
    START_VERSION = 1,
    MAX_VERSION = 3,
    MAX_JUMP = 1,
    PREFLIGHT = false,
    TABLE_CHECK = "full",
    REWRITE_BEFORE_MERGE = true,
    BOTH_POLICY = "error",
    TELL_IGNORED = true,
    UNKNOWN_POLICY = "error",
    REMOVED_POLICY = "error",
    EXPIRY_POLICY = "atRemoveIn",
    KEEP_EXPIRED_ROWS = true,
    WARN_MODE = "perRead",
    REWRITE_KEEPS_VALUE = true).*
}
// 坏的：「告警一次」做成整个进程一个开关，重新读入新冒出来的旧名没人提。
module S29r_bad_warn_per_process {
  import RenameData.*
  import RenameTable(
    TABLE = table,
    CURRENT = current,
    ENTRIES = entries,
    START_VERSION = 1,
    MAX_VERSION = 3,
    MAX_JUMP = 1,
    PREFLIGHT = false,
    TABLE_CHECK = "full",
    REWRITE_BEFORE_MERGE = true,
    BOTH_POLICY = "error",
    TELL_IGNORED = true,
    UNKNOWN_POLICY = "error",
    REMOVED_POLICY = "error",
    EXPIRY_POLICY = "atRemoveIn",
    KEEP_EXPIRED_ROWS = true,
    WARN_MODE = "perProcess",
    REWRITE_KEEPS_VALUE = true).*
}
// 坏的：每次只列碰到的第一个旧名。
module S29r_bad_warn_first_only {
  import RenameData.*
  import RenameTable(
    TABLE = table,
    CURRENT = current,
    ENTRIES = entries,
    START_VERSION = 1,
    MAX_VERSION = 3,
    MAX_JUMP = 1,
    PREFLIGHT = false,
    TABLE_CHECK = "full",
    REWRITE_BEFORE_MERGE = true,
    BOTH_POLICY = "error",
    TELL_IGNORED = true,
    UNKNOWN_POLICY = "error",
    REMOVED_POLICY = "error",
    EXPIRY_POLICY = "atRemoveIn",
    KEEP_EXPIRED_ROWS = true,
    WARN_MODE = "firstOnly",
    REWRITE_KEEPS_VALUE = true).*
}
// 坏的：改写时顺手换了值（比如换单位）。
module S29r_bad_value_changed {
  import RenameData.*
  import RenameTable(
    TABLE = table,
    CURRENT = current,
    ENTRIES = entries,
    START_VERSION = 1,
    MAX_VERSION = 3,
    MAX_JUMP = 1,
    PREFLIGHT = false,
    TABLE_CHECK = "full",
    REWRITE_BEFORE_MERGE = true,
    BOTH_POLICY = "error",
    TELL_IGNORED = true,
    UNKNOWN_POLICY = "error",
    REMOVED_POLICY = "error",
    EXPIRY_POLICY = "atRemoveIn",
    KEEP_EXPIRED_ROWS = true,
    WARN_MODE = "perName",
    REWRITE_KEEPS_VALUE = false).*
}
// 坏的：允许从弃用之前直接跳到删除版本，升级前不查。
module S29r_bad_skip_version {
  import RenameData.*
  import RenameTable(
    TABLE = table,
    CURRENT = current,
    ENTRIES = entries,
    START_VERSION = 1,
    MAX_VERSION = 3,
    MAX_JUMP = 2,
    PREFLIGHT = false,
    TABLE_CHECK = "full",
    REWRITE_BEFORE_MERGE = true,
    BOTH_POLICY = "error",
    TELL_IGNORED = true,
    UNKNOWN_POLICY = "error",
    REMOVED_POLICY = "error",
    EXPIRY_POLICY = "atRemoveIn",
    KEEP_EXPIRED_ROWS = true,
    WARN_MODE = "perName",
    REWRITE_KEEPS_VALUE = true).*
}
// 坏的：启动不查表，新名写错了要到有人用那一行才出事。
module S29r_bad_lazy_typo {
  import RenameData.*
  import RenameTable(
    TABLE = typo,
    CURRENT = current,
    ENTRIES = entries,
    START_VERSION = 1,
    MAX_VERSION = 3,
    MAX_JUMP = 1,
    PREFLIGHT = false,
    TABLE_CHECK = "lazy",
    REWRITE_BEFORE_MERGE = true,
    BOTH_POLICY = "error",
    TELL_IGNORED = true,
    UNKNOWN_POLICY = "error",
    REMOVED_POLICY = "error",
    EXPIRY_POLICY = "atRemoveIn",
    KEEP_EXPIRED_ROWS = true,
    WARN_MODE = "perName",
    REWRITE_KEEPS_VALUE = true).*
}
// 同一张写错的表，启动时查整张表：起不来。
module S29r_typo_checked {
  import RenameData.*
  import RenameTable(
    TABLE = typo,
    CURRENT = current,
    ENTRIES = entries,
    START_VERSION = 1,
    MAX_VERSION = 3,
    MAX_JUMP = 1,
    PREFLIGHT = false,
    TABLE_CHECK = "full",
    REWRITE_BEFORE_MERGE = true,
    BOTH_POLICY = "error",
    TELL_IGNORED = true,
    UNKNOWN_POLICY = "error",
    REMOVED_POLICY = "error",
    EXPIRY_POLICY = "atRemoveIn",
    KEEP_EXPIRED_ROWS = true,
    WARN_MODE = "perName",
    REWRITE_KEEPS_VALUE = true).*
}
// 坏的：链式改名只翻一步，翻出来的还是旧名。
module S29r_bad_chain_lazy {
  import RenameData.*
  import RenameTable(
    TABLE = chain,
    CURRENT = current,
    ENTRIES = chainEntries,
    START_VERSION = 1,
    MAX_VERSION = 3,
    MAX_JUMP = 1,
    PREFLIGHT = false,
    TABLE_CHECK = "lazy",
    REWRITE_BEFORE_MERGE = true,
    BOTH_POLICY = "error",
    TELL_IGNORED = true,
    UNKNOWN_POLICY = "error",
    REMOVED_POLICY = "error",
    EXPIRY_POLICY = "atRemoveIn",
    KEEP_EXPIRED_ROWS = true,
    WARN_MODE = "perName",
    REWRITE_KEEPS_VALUE = true).*
}
// 同一张链式表，「新名必须现在认得」在启动时拦下。
module S29r_chain_checked {
  import RenameData.*
  import RenameTable(
    TABLE = chain,
    CURRENT = current,
    ENTRIES = chainEntries,
    START_VERSION = 1,
    MAX_VERSION = 3,
    MAX_JUMP = 1,
    PREFLIGHT = false,
    TABLE_CHECK = "newOnly",
    REWRITE_BEFORE_MERGE = true,
    BOTH_POLICY = "error",
    TELL_IGNORED = true,
    UNKNOWN_POLICY = "error",
    REMOVED_POLICY = "error",
    EXPIRY_POLICY = "atRemoveIn",
    KEEP_EXPIRED_ROWS = true,
    WARN_MODE = "perName",
    REWRITE_KEEPS_VALUE = true).*
}
// 坏的：旧名又当新功能的名字启用，只查新名认得拦不住。
module S29r_bad_reused {
  import RenameData.*
  import RenameTable(
    TABLE = reused,
    CURRENT = current,
    ENTRIES = reusedEntries,
    START_VERSION = 1,
    MAX_VERSION = 3,
    MAX_JUMP = 1,
    PREFLIGHT = false,
    TABLE_CHECK = "newOnly",
    REWRITE_BEFORE_MERGE = true,
    BOTH_POLICY = "error",
    TELL_IGNORED = true,
    UNKNOWN_POLICY = "error",
    REMOVED_POLICY = "error",
    EXPIRY_POLICY = "atRemoveIn",
    KEEP_EXPIRED_ROWS = true,
    WARN_MODE = "perName",
    REWRITE_KEEPS_VALUE = true).*
}
// 同一张表，启动时还查旧名不在现行清单里：起不来。
module S29r_reused_checked {
  import RenameData.*
  import RenameTable(
    TABLE = reused,
    CURRENT = current,
    ENTRIES = reusedEntries,
    START_VERSION = 1,
    MAX_VERSION = 3,
    MAX_JUMP = 1,
    PREFLIGHT = false,
    TABLE_CHECK = "full",
    REWRITE_BEFORE_MERGE = true,
    BOTH_POLICY = "error",
    TELL_IGNORED = true,
    UNKNOWN_POLICY = "error",
    REMOVED_POLICY = "error",
    EXPIRY_POLICY = "atRemoveIn",
    KEEP_EXPIRED_ROWS = true,
    WARN_MODE = "perName",
    REWRITE_KEEPS_VALUE = true).*
}
// 坏的：弃用和删除写在同一版，只查新名认得拦不住。
module S29r_bad_no_window {
  import RenameData.*
  import RenameTable(
    TABLE = noWindow,
    CURRENT = current,
    ENTRIES = entries,
    START_VERSION = 1,
    MAX_VERSION = 3,
    MAX_JUMP = 1,
    PREFLIGHT = false,
    TABLE_CHECK = "newOnly",
    REWRITE_BEFORE_MERGE = true,
    BOTH_POLICY = "error",
    TELL_IGNORED = true,
    UNKNOWN_POLICY = "error",
    REMOVED_POLICY = "error",
    EXPIRY_POLICY = "atRemoveIn",
    KEEP_EXPIRED_ROWS = true,
    WARN_MODE = "perName",
    REWRITE_KEEPS_VALUE = true).*
}
// 好的：配置一直留旧名，全部升级完并且不再回滚后才改成新名。
module S29r_roll_ok {
  import RenameRollout(SWITCH_WHEN = "noRollback", OLD_PROGRAM_UNKNOWN = "error",
    NEW_PROGRAM_BOTH = "error").*
}
// 坏的：发布中途就把配置改成新名，老程序不认识的名字直接忽略。
module S29r_bad_roll_anytime {
  import RenameRollout(SWITCH_WHEN = "anytime", OLD_PROGRAM_UNKNOWN = "ignore",
    NEW_PROGRAM_BOTH = "error").*
}
// 坏的：同上，老程序遇到不认识的名字报错。
module S29r_bad_roll_anytime_strict {
  import RenameRollout(SWITCH_WHEN = "anytime", OLD_PROGRAM_UNKNOWN = "error",
    NEW_PROGRAM_BOTH = "error").*
}
// 坏的：全部升级完就改名，之后又回滚了一台。
module S29r_bad_roll_rollback {
  import RenameRollout(SWITCH_WHEN = "allUpgraded", OLD_PROGRAM_UNKNOWN = "ignore",
    NEW_PROGRAM_BOTH = "error").*
}
// 坏的：为了两边都认，发布期间两个名字都写上，新程序按撞名报错。
module S29r_bad_roll_write_both {
  import RenameRollout(SWITCH_WHEN = "writeBoth", OLD_PROGRAM_UNKNOWN = "ignore",
    NEW_PROGRAM_BOTH = "error").*
}

// ───────────── 检查清单：check.py 读这些行，逐条跑并和预期比对 ─────────────
// S07 中立中间表示
// @check G_ok allRules ok
// @check G_ok wellFormed ok static
// @check B_unmapped_as_fail allRules violation
// @check B_unmapped_as_fail noLoseMoney violation
// @check C_unmapped_as_ok allRules violation
// @check C_unmapped_as_ok noGiveMoney violation
// @check D_merge_timeouts allRules violation
// @check D_merge_timeouts noLoseMoney violation
// @check E_timeout_as_ok allRules violation
// @check E_timeout_as_ok noGiveMoney violation
// @check F_no_query allRules violation
// @check F_no_query noLoseMoney violation
// @check H_ignore_operation allRules ok
// @check H_ignore_operation wellFormed violation static
// S06 能力协商与回退
// @check S06_ok allRules ok
// @check S06_ok wellFormed ok static
// @check S06_liar_no_check allRules violation
// @check S06_liar_no_check noSurpriseFailure violation
// @check S06_liar_with_check allRules ok
// @check S06_new_cap_default_on allRules violation
// @check S06_new_cap_default_on newCapNotAssumedSupported violation
// @check S06_fallback_not_used allRules violation
// @check S06_fallback_not_used fallbackUsedWhenAvailable violation
// @check S06_call_without_check allRules violation
// @check S06_call_without_check noSurpriseFailure violation
// @check S06_bad_config wellFormed violation static
// S29 可扩展接口契约
// @check S29_ok_error allRules ok
// @check S29_ok_error wellFormed ok static
// @check S29_ok_ignore allRules ok
// @check S29_ok_default allRules ok
// @check S29_field_crash allRules violation
// @check S29_field_crash fieldNeverCrashes violation
// @check S29_missing_no_default allRules violation
// @check S29_missing_no_default newReceiverHandlesMissing violation
// @check S29_meaning_changed allRules violation
// @check S29_meaning_changed fieldMeaningStable violation
// @check S29_enum_unhandled allRules violation
// @check S29_enum_unhandled enumHandledExplicitly violation
// @check S29_bad_schema wellFormed violation static
// S29 改名表
// @check S29r_ok allRules ok
// @check S29r_ok wellFormed ok static
// @check S29r_ok_new_wins allRules ok
// @check S29r_ok_preflight allRules ok
// @check S29r_bad_merge_first allRules violation
// @check S29r_bad_merge_first higherLayerWins violation
// @check S29r_merge_first_error higherLayerWins ok
// @check S29r_merge_first_error crossLayerOverrideStarts violation
// @check S29r_ok crossLayerOverrideStarts ok
// @check S29r_bad_last_read allRules violation
// @check S29r_bad_last_read orderIndependent violation
// @check S29r_bad_silent_new_wins allRules violation
// @check S29r_bad_silent_new_wins conflictNotSilent violation
// @check S29r_bad_two_old allRules violation
// @check S29r_bad_two_old orderIndependent violation
// @check S29r_bad_two_old conflictNotSilent violation
// @check S29r_two_old_error allRules ok
// @check S29r_bad_unknown_ignored allRules violation
// @check S29r_bad_unknown_ignored unknownRejected violation
// @check S29r_bad_removed_ignored allRules violation
// @check S29r_bad_removed_ignored removedRejected violation
// @check S29r_bad_expiry_late allRules violation
// @check S29r_bad_expiry_late expiredNamesNewName violation
// @check S29r_bad_expiry_early allRules violation
// @check S29r_bad_expiry_early namesLandCorrectly violation
// @check S29r_bad_row_dropped allRules violation
// @check S29r_bad_row_dropped expiredNamesNewName violation
// @check S29r_bad_warn_never allRules violation
// @check S29r_bad_warn_never userTold violation
// @check S29r_bad_warn_every_read allRules violation
// @check S29r_bad_warn_every_read notRepeated violation
// @check S29r_bad_warn_per_process allRules violation
// @check S29r_bad_warn_per_process userTold violation
// @check S29r_bad_warn_first_only allRules violation
// @check S29r_bad_warn_first_only userTold violation
// @check S29r_bad_value_changed allRules violation
// @check S29r_bad_value_changed valueUnchanged violation
// @check S29r_bad_skip_version allRules violation
// @check S29r_bad_skip_version noUpgradeSurprise violation
// @check S29r_bad_lazy_typo allRules violation
// @check S29r_bad_lazy_typo badTableStopsStartup violation
// @check S29r_bad_lazy_typo mainSeesOnlyCurrent violation
// @check S29r_bad_lazy_typo wellFormed violation static
// @check S29r_typo_checked allRules ok
// @check S29r_bad_chain_lazy allRules violation
// @check S29r_bad_chain_lazy mainSeesOnlyCurrent violation
// @check S29r_bad_chain_lazy badTableStopsStartup violation
// @check S29r_chain_checked allRules ok
// @check S29r_bad_reused allRules violation
// @check S29r_bad_reused namesLandCorrectly violation
// @check S29r_bad_reused badTableStopsStartup violation
// @check S29r_reused_checked allRules ok
// @check S29r_bad_no_window allRules violation
// @check S29r_bad_no_window badTableStopsStartup violation
// @check S29r_roll_ok allRules ok
// @check S29r_roll_ok wellFormed ok static
// @check S29r_bad_roll_anytime allRules violation
// @check S29r_bad_roll_anytime noSilentDefault violation
// @check S29r_bad_roll_anytime_strict allRules violation
// @check S29r_bad_roll_anytime_strict noInstanceFails violation
// @check S29r_bad_roll_rollback allRules violation
// @check S29r_bad_roll_rollback noSilentDefault violation
// @check S29r_bad_roll_write_both allRules violation
// @check S29r_bad_roll_write_both noInstanceFails violation
