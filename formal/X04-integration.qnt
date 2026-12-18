// -*- mode: Bluespec; -*-
// 构形 X04「对接：各家不一样，先抹平再处理」的形式化描述。三个变体各一个模块：
//   ChannelAdapter          S07 中立中间表示（各家格式不同，先翻译成统一的内部结果）
//   CapabilityNegotiation   S06 能力协商与回退（各家能力不同，求交集，缺的框架兜底）
//   ExtensibleContract      S29 可扩展接口契约（版本不同，接口只增不改）
//
// 这份文件和任何编程语言、框架、存储都无关。背景一次支付系统试做留下的教训，
// 写进了这三个模块的「落地时要定的事」和「规则」里：各家渠道的返回码先翻译成统一结果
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
