// -*- mode: Bluespec; -*-
// 构形 X03「表驱动」的形式化描述。七个变体，前五个各一个模块，S50 分四个，S52 分两个：
//   OperationTable   S24 操作定义表（一行是一个对外的操作）
//   FieldTable       S28 声明式字段表（一行是一个字段）
//   RuleTable        S23 规则表（一行是一条「条件→动作」的规则）
//   QuirkTable       S05 例外表（一行是一个例外）
//   SingleSource     S30 单一事实源（一份表生成多处）
//   LayeredMerge、LayerLoad、SnapshotSwap、ConcurrentReload   S50 分层取值
//   PeerBind、PeerRefresh   S52 对接方参数表（一行是一个对接方的整套参数）
//
// 这份文件和任何编程语言、框架、存储都无关。它只说三件事：
//   1. 业务要填什么（一张表，不同变体表的形状不同）；
//   2. 框架按什么固定流程走（分发、解析、求值、绑定、展开）；
//   3. 不管落地怎么选，哪些话必须一直成立（见各模块「规则」一节）。
// 检查器会把所有可能的执行顺序都走一遍，找出让规则不成立的那一条。
//
// 怎么跑见同目录 README.md 与 X03-table-driven.md。

module OperationTable {

  // ───────────── 业务填的：操作表（扩展点） ─────────────

  // 每个对外操作一行：这一行要求框架查哪些前置检查、会不会改数据、是不是还没开放的占位行。
  type OpRow = {
    name: str,
    requires: Set[str],   // 要求框架在调用处理函数之前查过哪些检查种类
    mutates: bool,        // 会不会改数据
    placeholder: bool,    // 还没开放，统一返回「不支持」
  }

  // 全系统唯一一张操作表，下标就是操作码。
  const OPS: List[OpRow]

  // 框架认识的检查种类的全集，比如「要登录」「要某个权限」。
  const CHECKS: Set[str]

  // ───────────── 落地时要定的事 ─────────────

  // 框架实际会去查的检查种类。「框架少查一项」就是把某个检查种类从这里拿掉。
  const ENGINE_CHECKS: Set[str]

  // 框架会不会对改数据的操作做幂等去重：同一个幂等键，处理函数只真正跑一次。
  const ENGINE_DEDUPS: bool

  // 框架会不会把「未知操作」和「占位行」统一拦在处理函数之前。
  const ENGINE_BLOCKS_UNKNOWN: bool

  // ───────────── 对扩展点的假设 ─────────────
  // 处理函数不检查任何前置条件，全部交给框架；处理函数本身只做业务，这份描述不建模它的内部。

  // ───────────── 状态 ─────────────

  // 一次调用的记录：点的是哪个操作码（-1 表示表里根本没有这个操作名）、带着哪些已满足的
  // 检查、用的哪个幂等键、最终结果。
  type Call = { op: int, idemKey: int, satisfied: Set[str], outcome: str }

  type State = {
    calls: List[Call],
    requestsLeft: int,   // 还能发起几次请求，用来限制状态空间
  }

  var s: State

  pure val N = OPS.length()

  // 表自己合不合规，启动时就能查：每一行声明的检查种类必须是框架认识的种类之一。
  pure val wellFormed = OPS.indices().forall(i => OPS[i].requires.subseteq(CHECKS))

  // 下面几个小工具对任何 op（包括越界、负数）都安全，避免直接用 OPS[op] 时越界。
  pure def rowPlaceholder(op: int): bool = if (op < 0 or op >= N) true else OPS[op].placeholder
  pure def rowRequires(op: int): Set[str] = if (op < 0 or op >= N) Set() else OPS[op].requires
  pure def rowMutates(op: int): bool = if (op < 0 or op >= N) false else OPS[op].mutates
  pure def isBlocked(op: int): bool = op < 0 or rowPlaceholder(op)
  pure def actuallyChecked(op: int): Set[str] = rowRequires(op).intersect(ENGINE_CHECKS)

  // ───────────── 框架：固定的流程 ─────────────

  pure def outcomeFor(op: int, idemKey: int, satisfied: Set[str], calls: List[Call]): str =
    if (ENGINE_BLOCKS_UNKNOWN and isBlocked(op))
      "unsupported"                                              // D3、D7：未知操作和占位行统一走这条
    else if (isBlocked(op))
      "handled"                                                   // 框架本该拦住、却没拦：这是「框架少做一步」的后果
    else if (not(actuallyChecked(op).subseteq(satisfied)))
      "rejected"                                                  // 框架真的去查了、没查过就拒绝
    else if (rowMutates(op) and ENGINE_DEDUPS and
             calls.select(c => c.op == op and c.idemKey == idemKey and c.outcome == "handled").length() > 0)
      "deduped"                                                   // 幂等命中，处理函数不会再跑一次
    else
      "handled"

  action init = s' = { calls: [], requestsLeft: 2 }

  action request = {
    nondet op = Set(-1, 0, 1, 2).oneOf()
    nondet idemKey = Set(0, 1).oneOf()
    nondet hasLogin = Set(true, false).oneOf()
    nondet hasPerm = Set(true, false).oneOf()
    val satisfied = (if (hasLogin) Set("login") else Set()).union(if (hasPerm) Set("perm") else Set())
    all {
      s.requestsLeft > 0,
      s' = { calls: s.calls.append({ op: op, idemKey: idemKey, satisfied: satisfied,
                                      outcome: outcomeFor(op, idemKey, satisfied, s.calls) }),
             requestsLeft: s.requestsLeft - 1 },
    }
  }

  action step = any {
    request,
    all { s.requestsLeft == 0, s' = s },
  }

  // ───────────── 规则 ─────────────

  /// 规则一：表外的操作码、占位行，一律返回「不支持」，不会进入处理函数（对应 S24 的 D3、D7）。
  val unknownAndPlaceholderRejected = s.calls.indices().forall(i =>
    isBlocked(s.calls[i].op) implies s.calls[i].outcome == "unsupported")

  /// 规则二：处理函数被真正调用（handled 或 deduped）时，这一行声明过的检查必须全部满足；
  /// 不能因为框架漏查了某一项就放行（对应 D1：处理函数只能假定声明过的前置已满足）。
  val handlerOnlyAfterAllChecks = s.calls.indices().forall(i =>
    (s.calls[i].outcome == "handled" or s.calls[i].outcome == "deduped")
      implies rowRequires(s.calls[i].op).subseteq(s.calls[i].satisfied))

  /// 规则三：会改数据的操作，同一个幂等键最多真正执行一次处理函数（deduped 那次不算）。
  val mutatesAtMostOncePerIdemKey = s.calls.indices().forall(i => s.calls.indices().forall(j =>
    (i != j and s.calls[i].op == s.calls[j].op and s.calls[i].idemKey == s.calls[j].idemKey
       and rowMutates(s.calls[i].op) and s.calls[i].outcome == "handled" and s.calls[j].outcome == "handled")
    implies false))

  val allRules = and { unknownAndPlaceholderRejected, handlerOnlyAfterAllChecks, mutatesAtMostOncePerIdemKey }
}

// ───────────── 一张具体的操作表：下单系统对外开放的几个接口 ─────────────

module OrderOps {
  pure val ops = [
    { name: "创建订单", requires: Set("login", "perm"), mutates: true,  placeholder: false },
    { name: "查询订单", requires: Set("login"),          mutates: false, placeholder: false },
    { name: "导出账单", requires: Set(),                 mutates: false, placeholder: true  },
  ]
  // 写错的表：有一行要求框架查一种框架根本不认识的检查
  pure val badOps = [
    { name: "创建订单", requires: Set("login", "出厂许可"), mutates: true, placeholder: false },
  ]
}

// 甲：好的落地。框架查全部检查、做幂等去重、拦住未知操作和占位行。
module A_ok {
  import OrderOps.*
  import OperationTable(OPS = ops, CHECKS = Set("login", "perm"),
    ENGINE_CHECKS = Set("login", "perm"), ENGINE_DEDUPS = true, ENGINE_BLOCKS_UNKNOWN = true).*
}
// 乙：框架少查一项——权限检查漏了，没权限的调用也能跑到处理函数。
module B_missing_perm_check {
  import OrderOps.*
  import OperationTable(OPS = ops, CHECKS = Set("login", "perm"),
    ENGINE_CHECKS = Set("login"), ENGINE_DEDUPS = true, ENGINE_BLOCKS_UNKNOWN = true).*
}
// 丙：框架不做幂等去重——重复请求会把处理函数调用两次（聚合支付试做里真实出现过的重复扣款）。
module C_no_dedup {
  import OrderOps.*
  import OperationTable(OPS = ops, CHECKS = Set("login", "perm"),
    ENGINE_CHECKS = Set("login", "perm"), ENGINE_DEDUPS = false, ENGINE_BLOCKS_UNKNOWN = true).*
}
// 丁：框架不拦未知操作和占位行，点错名字或点到未开放的接口也会被当成合法调用处理。
module D_does_not_block_unknown {
  import OrderOps.*
  import OperationTable(OPS = ops, CHECKS = Set("login", "perm"),
    ENGINE_CHECKS = Set("login", "perm"), ENGINE_DEDUPS = true, ENGINE_BLOCKS_UNKNOWN = false).*
}
// 戊：表写错了——声明了一种框架不认识的检查种类。
module E_bad_table {
  import OrderOps.*
  import OperationTable(OPS = badOps, CHECKS = Set("login", "perm"),
    ENGINE_CHECKS = Set("login", "perm"), ENGINE_DEDUPS = true, ENGINE_BLOCKS_UNKNOWN = true).*
}

// ═════════════════════════════════════════════════════════════════════════════
// 变体 S28：声明式字段表
//
// 外面送来的报文按字段表转成内部对象（入方向）；内部对象再按（可能是另一张）字段表
// 转成要输出的报文、顺带脱敏（出方向）。试做里真实踩过的坑：字段表只登记了入方向，
// 新加的敏感字段出方向漏登记，输出时原样泄漏。
// ═════════════════════════════════════════════════════════════════════════════

module FieldTable {

  // ───────────── 业务填的：字段表（扩展点） ─────────────

  // key 用 0..N-1 的下标表示；-1 代表报文里出现了一个表里完全没有的键。
  type FieldRow = { required: bool, sensitive: bool, inRegistered: bool, outRegistered: bool }

  const FIELDS: List[FieldRow]

  // ───────────── 落地时要定的事 ─────────────

  // 未知字段怎么办：拒绝整个请求，还是忽略这个字段继续处理。
  const UNKNOWN_POLICY: str   // "reject" | "ignore"

  // 入方向和出方向是不是共用同一张表、同一次登记：true 时结构上保证两个方向不会漂移。
  const SHARED_TABLE: bool

  // 输出报文怎么拼：allowlist 只收录登记过出方向的字段，顺带脱敏；
  // denylist 是把内部对象里所有字段都输出，只对登记过的敏感字段脱敏——
  // 这正是试做里出事的那种写法：没登记出方向的敏感字段会原样露出去。
  const OUTPUT_MODE: str   // "allowlist" | "denylist"

  // 框架有没有真的执行这几步该做的事（用来看少做一步会怎样）：
  const ENGINE_ENFORCES_UNKNOWN: bool    // 真的按 UNKNOWN_POLICY 处理未知字段
  const ENGINE_ENFORCES_REQUIRED: bool   // 真的检查必填字段是否齐全
  const ENGINE_FILTERS_UNKNOWN_INTO_INTERNAL: bool  // ignore 未知字段时，真的把它挡在内部对象之外，
                                                     // 而不是「反正不报错就原样塞进去」

  // ───────────── 状态 ─────────────

  type State = {
    raw: Set[int],           // 这次请求带来的键的集合
    rejected: bool,
    internal: Set[int],      // 校验通过后，内部对象里实际存了哪些字段
    outputRaw: Set[int],     // 输出报文里出现的字段（无论是否脱敏）
    outputMasked: Set[int],  // 输出报文里被脱敏的字段
    phase: str,              // "idle" | "parsed" | "done"
  }

  var s: State

  pure val N = FIELDS.length()
  pure def inRegistered(k: int): bool = if (k < 0 or k >= N) false else FIELDS[k].inRegistered
  pure def outRegistered(k: int): bool = if (k < 0 or k >= N) false else FIELDS[k].outRegistered
  pure def isSensitive(k: int): bool = if (k < 0 or k >= N) false else FIELDS[k].sensitive
  pure val requiredKeys = FIELDS.indices().filter(i => FIELDS[i].required)

  // 表自己合不合规，启动时就能查：两个方向共用一张表时，结构上就不可能出现「只登记了一个方向」。
  pure val wellFormed =
    if (SHARED_TABLE) FIELDS.indices().forall(i => FIELDS[i].inRegistered == FIELDS[i].outRegistered)
    else true

  // ───────────── 框架：固定的流程 ─────────────

  action init = s' = { raw: Set(), rejected: false, internal: Set(), outputRaw: Set(), outputMasked: Set(), phase: "idle" }

  action receiveRequest = {
    nondet has0 = Set(true, false).oneOf()
    nondet has1 = Set(true, false).oneOf()
    nondet has2 = Set(true, false).oneOf()
    nondet hasUnknown = Set(true, false).oneOf()
    val raw = (if (has0) Set(0) else Set())
      .union(if (has1) Set(1) else Set())
      .union(if (has2) Set(2) else Set())
      .union(if (hasUnknown) Set(-1) else Set())
    val unknownKeys = raw.filter(k => not(inRegistered(k)))
    val missingRequired = requiredKeys.filter(k => not(raw.contains(k)))
    val rejected =
      (ENGINE_ENFORCES_UNKNOWN and UNKNOWN_POLICY == "reject" and unknownKeys.size() > 0)
        or (ENGINE_ENFORCES_REQUIRED and missingRequired.size() > 0)
    val internal =
      if (rejected) Set()
      else if (ENGINE_FILTERS_UNKNOWN_INTO_INTERNAL) raw.filter(k => inRegistered(k))
      else raw   // 偷懒的实现：没报错就把原始键全部塞进内部对象，不管表里有没有登记
    all {
      s.phase == "idle",
      s' = { ...s, raw: raw, rejected: rejected, internal: internal, phase: "parsed" },
    }
  }

  action produceOutput = {
    val outputRaw = if (OUTPUT_MODE == "allowlist") s.internal.filter(k => outRegistered(k)) else s.internal
    val outputMasked = outputRaw.filter(k => outRegistered(k) and isSensitive(k))
    all {
      s.phase == "parsed", not(s.rejected),
      s' = { ...s, outputRaw: outputRaw, outputMasked: outputMasked, phase: "done" },
    }
  }

  action rejectEnds = all { s.phase == "parsed", s.rejected, s' = { ...s, phase: "done" } }

  action step = any { receiveRequest, produceOutput, rejectEnds, all { s.phase == "done", s' = s } }

  // ───────────── 规则 ─────────────

  /// 规则一：策略是「拒绝未知字段」时，带了表外键的请求必须被拒绝（对应 S28-R3）。
  val unknownFieldPolicy = (s.phase == "done" and UNKNOWN_POLICY == "reject")
    implies (s.raw.filter(k => not(inRegistered(k))).size() == 0 or s.rejected)

  /// 规则二：必填字段缺失的请求必须被拒绝。
  val requiredFieldsEnforced = (s.phase == "done" and requiredKeys.filter(k => not(s.raw.contains(k))).size() > 0)
    implies s.rejected

  /// 规则三：没被拒绝的请求，内部对象只保留表里登记过入方向的字段，不多不少。
  val internalMatchesInDirection = (s.phase == "done" and not(s.rejected))
    implies (s.internal == s.raw.filter(k => inRegistered(k)))

  /// 规则四（最重要）：敏感字段永远不会原样出现在输出报文里——不管它有没有登记过出方向。
  val noSensitiveLeak = (s.phase == "done" and not(s.rejected))
    implies (s.outputRaw.filter(k => isSensitive(k)).subseteq(s.outputMasked))

  val allRules = and { unknownFieldPolicy, requiredFieldsEnforced, internalMatchesInDirection, noSensitiveLeak }
}

// ───────────── 几张具体的字段表：下单请求的入参 ─────────────

module OrderFields {
  // 0 = 订单号（必填，不敏感）；1 = 金额（必填，不敏感）；2 = 身份证号（不必填，敏感）
  pure val sharedFields = [
    { required: true,  sensitive: false, inRegistered: true, outRegistered: true },
    { required: true,  sensitive: false, inRegistered: true, outRegistered: true },
    { required: false, sensitive: true,  inRegistered: true, outRegistered: true },
  ]
  // 两个方向分开维护，新加的身份证号字段只登记了入方向，忘了登记出方向——试做里真实出过的坑
  pure val driftedFields = [
    { required: true,  sensitive: false, inRegistered: true, outRegistered: true },
    { required: true,  sensitive: false, inRegistered: true, outRegistered: true },
    { required: false, sensitive: true,  inRegistered: true, outRegistered: false },
  ]
  // 坏表：SHARED_TABLE 场景下却两个方向写得不一致
  pure val badShared = [
    { required: true, sensitive: true, inRegistered: true, outRegistered: false },
  ]
}

// 甲：两个方向共用同一张表，结构上就不会漂移。
module F_ok_shared {
  import OrderFields.*
  import FieldTable(FIELDS = sharedFields, UNKNOWN_POLICY = "reject", SHARED_TABLE = true,
    OUTPUT_MODE = "denylist", ENGINE_ENFORCES_UNKNOWN = true, ENGINE_ENFORCES_REQUIRED = true,
    ENGINE_FILTERS_UNKNOWN_INTO_INTERNAL = true).*
}
// 乙：两个方向分开登记、出现了漂移，而且输出走的是「全部内部字段都输出、只脱敏登记过的」——敏感字段原样泄漏。
module F_leak_denylist {
  import OrderFields.*
  import FieldTable(FIELDS = driftedFields, UNKNOWN_POLICY = "reject", SHARED_TABLE = false,
    OUTPUT_MODE = "denylist", ENGINE_ENFORCES_UNKNOWN = true, ENGINE_ENFORCES_REQUIRED = true,
    ENGINE_FILTERS_UNKNOWN_INTO_INTERNAL = true).*
}
// 丙：同样的漂移表，但输出换成 allowlist（只收录登记过出方向的字段）——漂移不再导致泄漏，只是那个字段不出现。
module G_drifted_but_allowlist_safe {
  import OrderFields.*
  import FieldTable(FIELDS = driftedFields, UNKNOWN_POLICY = "reject", SHARED_TABLE = false,
    OUTPUT_MODE = "allowlist", ENGINE_ENFORCES_UNKNOWN = true, ENGINE_ENFORCES_REQUIRED = true,
    ENGINE_FILTERS_UNKNOWN_INTO_INTERNAL = true).*
}
// 丁：框架没有真的执行「拒绝未知字段」这一步。
module H_unknown_not_enforced {
  import OrderFields.*
  import FieldTable(FIELDS = sharedFields, UNKNOWN_POLICY = "reject", SHARED_TABLE = true,
    OUTPUT_MODE = "denylist", ENGINE_ENFORCES_UNKNOWN = false, ENGINE_ENFORCES_REQUIRED = true,
    ENGINE_FILTERS_UNKNOWN_INTO_INTERNAL = true).*
}
// 戊：框架没有真的检查必填字段。
module I_required_not_enforced {
  import OrderFields.*
  import FieldTable(FIELDS = sharedFields, UNKNOWN_POLICY = "reject", SHARED_TABLE = true,
    OUTPUT_MODE = "denylist", ENGINE_ENFORCES_UNKNOWN = true, ENGINE_ENFORCES_REQUIRED = false,
    ENGINE_FILTERS_UNKNOWN_INTO_INTERNAL = true).*
}
// 己：策略是「忽略未知字段」，但偷懒的实现没有真的把未知字段挡在内部对象之外。
module J_raw_passthrough {
  import OrderFields.*
  import FieldTable(FIELDS = sharedFields, UNKNOWN_POLICY = "ignore", SHARED_TABLE = true,
    OUTPUT_MODE = "denylist", ENGINE_ENFORCES_UNKNOWN = true, ENGINE_ENFORCES_REQUIRED = true,
    ENGINE_FILTERS_UNKNOWN_INTO_INTERNAL = false).*
}
// 庚：表写错了——声明要共用一张表，却给出了方向不一致的行。
module K_bad_table {
  import OrderFields.*
  import FieldTable(FIELDS = badShared, UNKNOWN_POLICY = "reject", SHARED_TABLE = true,
    OUTPUT_MODE = "denylist", ENGINE_ENFORCES_UNKNOWN = true, ENGINE_ENFORCES_REQUIRED = true,
    ENGINE_FILTERS_UNKNOWN_INTO_INTERNAL = true).*
}

// ═════════════════════════════════════════════════════════════════════════════
// 变体 S23：规则表
//
// 规则按顺序求值；一条都没命中时必须有缺省动作；规则表在运营手里会被改，一次求值
// 必须自始至终用同一版规则；新版规则表必须整体校验通过才能生效（和 X06 的 S11「先
// 校验、后提交」是同一件事）。
// ═════════════════════════════════════════════════════════════════════════════

module RuleTable {

  // ───────────── 业务填的：规则表（扩展点） ─────────────

  // cond 取 "A"、"B" 或通配 "*"；action 是这一行命中后要做的动作。
  type Rule = { cond: str, act: str }

  const RULES_OLD: List[Rule]
  const RULES_NEW: List[Rule]   // 运营准备上线的新版本
  const DEFAULT_ACTION: str     // 一条都没命中时的缺省动作，必须显式给出
  const ACTIONS: Set[str]       // 引擎认识的合法动作名全集

  // ───────────── 落地时要定的事 ─────────────

  // 第一条命中就生效，还是全部命中的都生效（取并集）。
  const EVAL_MODE: str   // "first" | "all"

  // 运维切换规则表是不是整体原子的：true 时一次求值从头到尾只会看到旧表或只会看到新表。
  const ATOMIC_SWAP: bool

  // 新规则表要不要先校验通过才能切换成生效版本。
  const ENGINE_CHECKS_BEFORE_SWAP: bool

  // 一条规则都没命中时，框架是不是真的把缺省动作用上了（而不是什么都不做）。
  const ENGINE_HAS_DEFAULT_FALLBACK: bool

  pure def tableValid(rows: List[Rule]): bool =
    rows.indices().forall(i => ACTIONS.contains(rows[i].act)) and ACTIONS.contains(DEFAULT_ACTION)

  // 表自己合不合规，启动时就能查：当前生效表（上线时的那一份）里的动作都是引擎认识的。
  pure val wellFormed = tableValid(RULES_OLD)

  pure def matches(row: Rule, ev: str): bool = row.cond == ev or row.cond == "*"
  pure def rowAt(rows: List[Rule], pos: int): Rule = if (pos < rows.length()) rows[pos] else { cond: "*", act: DEFAULT_ACTION }

  // ───────────── 状态 ─────────────

  type State = {
    activeIsNew: bool,      // 当前生效的是不是新表
    phase: str,             // "idle" | "evaling" | "done"
    pos: int,
    snapshotIsNew: bool,    // 求值开始那一刻锁定的版本（ATOMIC_SWAP 时才用得上）
    rowsSeenNew: Set[bool], // 这一次求值实际读到过哪些版本的行：应该只有一种
    hits: Set[str],
    result: Set[str],
    eventCond: str,
    updated: bool,
  }

  var s: State

  action init = s' = { activeIsNew: false, phase: "idle", pos: 0, snapshotIsNew: false,
                        rowsSeenNew: Set(), hits: Set(), result: Set(), eventCond: "A", updated: false }

  action startEval = {
    nondet ev = Set("A", "B").oneOf()
    all {
      s.phase == "idle",
      s' = { ...s, phase: "evaling", pos: 0, snapshotIsNew: s.activeIsNew, rowsSeenNew: Set(),
             hits: Set(), result: Set(), eventCond: ev },
    }
  }

  action evalStep = {
    val usingNew = if (ATOMIC_SWAP) s.snapshotIsNew else s.activeIsNew
    val rows = if (usingNew) RULES_NEW else RULES_OLD
    val n = rows.length()
    val row = rowAt(rows, s.pos)
    val hit = matches(row, s.eventCond)
    all {
      s.phase == "evaling", s.pos < n,
      s' = if (hit and EVAL_MODE == "first")
             { ...s, phase: "done", rowsSeenNew: s.rowsSeenNew.union(Set(usingNew)),
               hits: Set(row.act), result: Set(row.act) }
           else if (hit)
             { ...s, pos: s.pos + 1, rowsSeenNew: s.rowsSeenNew.union(Set(usingNew)),
               hits: s.hits.union(Set(row.act)) }
           else
             { ...s, pos: s.pos + 1, rowsSeenNew: s.rowsSeenNew.union(Set(usingNew)) },
    }
  }

  action evalFinish = {
    val usingNew = if (ATOMIC_SWAP) s.snapshotIsNew else s.activeIsNew
    val rows = if (usingNew) RULES_NEW else RULES_OLD
    val n = rows.length()
    val fallback = if (ENGINE_HAS_DEFAULT_FALLBACK) Set(DEFAULT_ACTION) else Set()
    all {
      s.phase == "evaling", s.pos >= n,
      s' = { ...s, phase: "done",
             result: if (EVAL_MODE == "first") fallback else (if (s.hits == Set()) fallback else s.hits) },
    }
  }

  // 运营改规则表：切换到新版本。可以在求值开始前、求值中途、求值之后发生。
  action updateRules = all {
    not(s.activeIsNew), not(s.updated),
    if (ENGINE_CHECKS_BEFORE_SWAP) tableValid(RULES_NEW) else true,
    s' = { ...s, activeIsNew: true, updated: true },
  }

  action step = any {
    startEval, evalStep, evalFinish, updateRules,
    all { s.phase == "done", s' = s },
  }

  // ───────────── 规则 ─────────────

  /// 规则一：一条规则都没命中时，结果必须是明确的缺省动作，不能是空结果（覆盖「规则表是空表」的情形）。
  val defaultOnNoMatch = (s.phase == "done" and s.hits == Set()) implies (s.result == Set(DEFAULT_ACTION))

  /// 规则二：一次求值自始至终只能用同一版规则表，不能前半截用旧版、后半截用新版。
  val oneVersionPerEval = s.rowsSeenNew.size() <= 1

  /// 规则三：没有校验通过的新规则表不能生效（和 X06 的 S11「先校验、后提交」是同一件事）。
  val newTableValidatedBeforeLive = s.activeIsNew implies tableValid(RULES_NEW)

  val allRules = and { defaultOnNoMatch, oneVersionPerEval, newTableValidatedBeforeLive }
}

// ───────────── 几张具体的规则表：风控复核规则 ─────────────

module RiskRules {
  pure val oldRules = [ { cond: "A", act: "pass" }, { cond: "B", act: "review" } ]
  pure val newRules = [ { cond: "A", act: "pass" }, { cond: "*", act: "review" } ]
  pure val emptyRules: List[{ cond: str, act: str }] = []
  pure val oneRule = [ { cond: "*", act: "pass" } ]
  pure val badNewRules = [ { cond: "A", act: "不存在的动作" } ]
  pure val badOldRules = [ { cond: "A", act: "不存在的动作" } ]
}

// 甲：好的落地——原子切换、新表先校验、没命中有缺省、第一条命中生效。
module L_ok {
  import RiskRules.*
  import RuleTable(RULES_OLD = oldRules, RULES_NEW = newRules, DEFAULT_ACTION = "review",
    ACTIONS = Set("pass", "review", "block"), EVAL_MODE = "first", ATOMIC_SWAP = true,
    ENGINE_CHECKS_BEFORE_SWAP = true, ENGINE_HAS_DEFAULT_FALLBACK = true).*
}
// 乙：同样的落地，换成「全部命中都生效」的求值模式，照样成立。
module L_ok_all_mode {
  import RiskRules.*
  import RuleTable(RULES_OLD = oldRules, RULES_NEW = newRules, DEFAULT_ACTION = "review",
    ACTIONS = Set("pass", "review", "block"), EVAL_MODE = "all", ATOMIC_SWAP = true,
    ENGINE_CHECKS_BEFORE_SWAP = true, ENGINE_HAS_DEFAULT_FALLBACK = true).*
}
// 丙：规则表上线时是空表（忘了导数据），但框架确实实现了缺省兜底——结果明确是缺省动作。
module M_empty_table_ok {
  import RiskRules.*
  import RuleTable(RULES_OLD = emptyRules, RULES_NEW = oneRule, DEFAULT_ACTION = "review",
    ACTIONS = Set("pass", "review", "block"), EVAL_MODE = "first", ATOMIC_SWAP = true,
    ENGINE_CHECKS_BEFORE_SWAP = true, ENGINE_HAS_DEFAULT_FALLBACK = true).*
}
// 丁：同样是空表，但框架根本没实现缺省兜底——没有规则命中时什么结果都没有。
module N_no_default_fallback {
  import RiskRules.*
  import RuleTable(RULES_OLD = emptyRules, RULES_NEW = oneRule, DEFAULT_ACTION = "review",
    ACTIONS = Set("pass", "review", "block"), EVAL_MODE = "first", ATOMIC_SWAP = true,
    ENGINE_CHECKS_BEFORE_SWAP = true, ENGINE_HAS_DEFAULT_FALLBACK = false).*
}
// 戊：切换不是原子的——求值求到一半，运营把表换了，前半截和后半截可能来自不同版本。
module O_non_atomic_swap {
  import RiskRules.*
  import RuleTable(RULES_OLD = oldRules, RULES_NEW = newRules, DEFAULT_ACTION = "review",
    ACTIONS = Set("pass", "review", "block"), EVAL_MODE = "all", ATOMIC_SWAP = false,
    ENGINE_CHECKS_BEFORE_SWAP = true, ENGINE_HAS_DEFAULT_FALLBACK = true).*
}
// 己：框架切换前不校验新表，新表里写了一个不存在的动作名也照样生效。
module P_swap_without_validation {
  import RiskRules.*
  import RuleTable(RULES_OLD = oldRules, RULES_NEW = badNewRules, DEFAULT_ACTION = "review",
    ACTIONS = Set("pass", "review", "block"), EVAL_MODE = "first", ATOMIC_SWAP = true,
    ENGINE_CHECKS_BEFORE_SWAP = false, ENGINE_HAS_DEFAULT_FALLBACK = true).*
}
// 庚：表写错了——当前生效的旧表里就有一个引擎不认识的动作名。
module Q_bad_old_table {
  import RiskRules.*
  import RuleTable(RULES_OLD = badOldRules, RULES_NEW = newRules, DEFAULT_ACTION = "review",
    ACTIONS = Set("pass", "review", "block"), EVAL_MODE = "first", ATOMIC_SWAP = true,
    ENGINE_CHECKS_BEFORE_SWAP = true, ENGINE_HAS_DEFAULT_FALLBACK = true).*
}

// ═════════════════════════════════════════════════════════════════════════════
// 变体 S05：例外表
//
// 对象绑定时查一次例外表，命中的标志合并进对象自己的字段，主流程往后只读标志。
// 唯一写法规则：同一个钥匙的例外不能互相矛盾；例外只能改变声明过的那几种行为，
// 不能变成任意代码。运行中追加的覆盖如果不受限制，这两条都可能被打破。
// ═════════════════════════════════════════════════════════════════════════════

module QuirkTable {

  // ───────────── 业务填的：例外表（扩展点） ─────────────

  type Row = { key: int, flag: str }

  const QUIRKS: List[Row]           // 静态例外表：钥匙 → 标志，一个钥匙可能有多行
  const ALLOWED_FLAGS: Set[str]     // 声明过的、主流程认识的行为标志全集
  const CONFLICTS: Set[(str, str)]  // 互相矛盾的标志对

  // ───────────── 落地时要定的事 ─────────────

  // 运行时覆盖和静态表算出来的标志集合怎么合并。
  const MERGE_MODE: str   // "union"：并集；"xor"：按位翻转（R12 指出这是反例，不建议）

  // 框架应用运行时覆盖前，要不要先检查会不会造出互相矛盾的标志组合。
  const ENGINE_VALIDATES_OVERRIDE: bool

  // 运行时覆盖要不要先被限制在声明过的标志集合里，还是任由运营填什么字符串。
  const ENGINE_RESTRICTS_OVERRIDE_TO_ALLOWED: bool

  // 这次运维操作想要应用的覆盖标志（可能越界，用来演示「变成任意代码」的风险）。
  const RUNTIME_OVERRIDE: Set[str]

  pure val KEYS = Set(0, 1)   // 两个对象，够用来演示合并与冲突

  pure def conflicting(a: str, b: str): bool = CONFLICTS.contains((a, b)) or CONFLICTS.contains((b, a))
  pure def noConflictWithin(flags: Set[str]): bool =
    flags.forall(a => flags.forall(b => a != b implies not(conflicting(a, b))))
  pure def flagsOfKey(k: int): Set[str] =
    QUIRKS.select(r => r.key == k).foldl(Set(), (acc, r) => acc.union(Set(r.flag)))

  // 表自己合不合规，启动时就能查：
  //   · 每一行的标志必须是声明过的几种之一（不能变成任意代码）；
  //   · 同一个钥匙的几行静态标志里，不能有互相矛盾的一对。
  pure val wellFormed = and {
    QUIRKS.indices().forall(i => ALLOWED_FLAGS.contains(QUIRKS[i].flag)),
    KEYS.forall(k => noConflictWithin(flagsOfKey(k))),
  }

  pure def mergeOne(cur: Set[str], override: Set[str]): Set[str] =
    if (MERGE_MODE == "union") cur.union(override) else cur.union(override).exclude(cur.intersect(override))

  pure val effectiveOverride = if (ENGINE_RESTRICTS_OVERRIDE_TO_ALLOWED) RUNTIME_OVERRIDE.intersect(ALLOWED_FLAGS) else RUNTIME_OVERRIDE

  // ───────────── 状态 ─────────────

  type State = {
    bound: Set[int],
    resolved: int -> Set[str],
    overrideApplied: bool,
    overrideRejected: bool,
  }

  var s: State

  action init = s' = { bound: Set(), resolved: KEYS.mapBy(k => Set()), overrideApplied: false, overrideRejected: false }

  // 对象建档时查一次表：所有命中行按固定的合并规则（并集）累加成这个对象的标志集合。
  action bindObject = {
    nondet key = KEYS.oneOf()
    all {
      not(s.bound.contains(key)),
      s' = { ...s, bound: s.bound.union(Set(key)), resolved: s.resolved.set(key, flagsOfKey(key)) },
    }
  }

  // 运维做一次运行时覆盖，只在全部对象都建档之后发生一次。
  action applyOverride = {
    val eff = effectiveOverride
    val wouldBeBad = s.bound.exists(k => not(noConflictWithin(mergeOne(s.resolved.get(k), eff))))
    val rejected = ENGINE_VALIDATES_OVERRIDE and wouldBeBad
    val newResolved = s.bound.fold(s.resolved, (m, k) => m.set(k, mergeOne(m.get(k), eff)))
    all {
      s.bound == KEYS, not(s.overrideApplied),
      s' = if (rejected) { ...s, overrideApplied: true, overrideRejected: true }
           else { ...s, overrideApplied: true, resolved: newResolved },
    }
  }

  action step = any {
    bindObject, applyOverride,
    all { s.bound == KEYS, s.overrideApplied, s' = s },
  }

  // ───────────── 规则 ─────────────

  /// 规则一：任何时候，已解析出来的标志集合里都不会同时出现一对互相矛盾的标志。
  val noConflictEver = s.bound.forall(k => noConflictWithin(s.resolved.get(k)))

  /// 规则二：解析出来的标志永远只能是声明过的那几种，运行时覆盖不会把任意字符串塞进去。
  val onlyAllowedFlags = s.bound.forall(k => s.resolved.get(k).subseteq(ALLOWED_FLAGS))

  val allRules = and { noConflictEver, onlyAllowedFlags }
}

// ───────────── 一张具体的例外表：合作方接口的已知问题 ─────────────

module PartnerQuirks {
  // 钥匙 0 = 合作方 A：回调会重复，延迟重试；钥匙 1 = 合作方 B：签名有问题，跳过校验
  pure val quirks = [
    { key: 0, flag: "DELAY_RETRY" },
    { key: 1, flag: "SKIP_VERIFY" },
  ]
  // 坏表：同一个钥匙的两行标志互相矛盾（又要求延迟重试，又要求立刻重试）
  pure val conflictingQuirks = [
    { key: 0, flag: "DELAY_RETRY" },
    { key: 0, flag: "FAST_RETRY" },
  ]
  pure val allowedFlags = Set("DELAY_RETRY", "SKIP_VERIFY", "FAST_RETRY")
  pure val conflicts = Set(("DELAY_RETRY", "FAST_RETRY"))
}

// 甲：好的落地——覆盖受限于声明过的标志，应用前先检查会不会造出矛盾。
module R_ok {
  import PartnerQuirks.*
  import QuirkTable(QUIRKS = quirks, ALLOWED_FLAGS = allowedFlags, CONFLICTS = conflicts,
    MERGE_MODE = "union", ENGINE_VALIDATES_OVERRIDE = true, ENGINE_RESTRICTS_OVERRIDE_TO_ALLOWED = true,
    RUNTIME_OVERRIDE = Set("FAST_RETRY")).*
}
// 乙：运维紧急覆盖时，框架没有检查会不会造出矛盾的标志组合——合作方 A 同时背上互相矛盾的两个标志。
module S_override_creates_conflict {
  import PartnerQuirks.*
  import QuirkTable(QUIRKS = quirks, ALLOWED_FLAGS = allowedFlags, CONFLICTS = conflicts,
    MERGE_MODE = "union", ENGINE_VALIDATES_OVERRIDE = false, ENGINE_RESTRICTS_OVERRIDE_TO_ALLOWED = true,
    RUNTIME_OVERRIDE = Set("FAST_RETRY")).*
}
// 丙：运维覆盖的标志压根没有限制在声明过的集合里——例外变成了任意字符串，主流程测不了它。
module T_override_arbitrary_flag {
  import PartnerQuirks.*
  import QuirkTable(QUIRKS = quirks, ALLOWED_FLAGS = allowedFlags, CONFLICTS = conflicts,
    MERGE_MODE = "union", ENGINE_VALIDATES_OVERRIDE = false, ENGINE_RESTRICTS_OVERRIDE_TO_ALLOWED = false,
    RUNTIME_OVERRIDE = Set("ARBITRARY_CODE")).*
}
// 丁：表写错了——同一个钥匙的两行静态标志自己就互相矛盾。
module U_bad_table {
  import PartnerQuirks.*
  import QuirkTable(QUIRKS = conflictingQuirks, ALLOWED_FLAGS = allowedFlags, CONFLICTS = conflicts,
    MERGE_MODE = "union", ENGINE_VALIDATES_OVERRIDE = true, ENGINE_RESTRICTS_OVERRIDE_TO_ALLOWED = true,
    RUNTIME_OVERRIDE = Set()).*
}

// ═════════════════════════════════════════════════════════════════════════════
// 变体 S30：单一事实源
//
// 一份清单只写一次，枚举、名字、文档这些展开点都应该从它生成。手改了某一处生成物而
// 没改清单，各处就对不上。规则只有一句话：各处任何时候都和清单一致。
// 这个变体里没有真正的运行过程（清单是不是一致，构建期就能查出来），所以写成
// pure val，不建模状态和动作；检查器用模拟器跑即可。
// ═════════════════════════════════════════════════════════════════════════════

module SingleSource {

  // ───────────── 业务填的：唯一的清单（扩展点） ─────────────

  type Item = { id: int, name: str }

  const ITEMS: List[Item]   // 唯一事实源：比如单据类型清单

  // ───────────── 落地时要定的事 ─────────────

  // 各处展开点是不是真的从 ITEMS 生成；false 时至少有一处是手写的、可能和清单不一致。
  const GENERATED: bool
  const HANDWRITTEN_ENUM: Set[int]       // 手写的「枚举」展开点（只在 GENERATED = false 时有意义）
  const HANDWRITTEN_DOC: Set[int]        // 手写的「文档」展开点
  const HANDWRITTEN_NAMES: int -> str    // 手写的「名字」展开点

  pure val ids = ITEMS.indices().fold(Set(), (acc, i) => acc.union(Set(ITEMS[i].id)))
  pure def nameOf(id: int): str = ITEMS.indices().fold("", (acc, i) => if (ITEMS[i].id == id) ITEMS[i].name else acc)

  // 表自己合不合规，启动时就能查：清单里的编号不重复。
  pure val wellFormed = ITEMS.indices().forall(i => ITEMS.indices().forall(j => i != j implies ITEMS[i].id != ITEMS[j].id))

  pure val actualEnum = if (GENERATED) ids else HANDWRITTEN_ENUM
  pure val actualDoc = if (GENERATED) ids else HANDWRITTEN_DOC
  pure val namesConsistent = if (GENERATED) true else ids.forall(id => HANDWRITTEN_NAMES.get(id) == nameOf(id))

  // ───────────── 规则（全部只看业务填的常量，不看运行状态） ─────────────

  /// 规则一：枚举这一处任何时候都和清单一致，不多不少（对应 S30-R2「每个展开点必须处理清单的每一项」）。
  val enumMatchesList = actualEnum == ids

  /// 规则二：文档这一处任何时候都和清单一致。
  val docMatchesList = actualDoc == ids

  /// 规则三：名字这一处任何时候都和清单一致。
  val namesMatchList = namesConsistent

  val allRules = and { enumMatchesList, docMatchesList, namesMatchList }

  // 走检查器的流程需要一个最小的状态机；这里没有真正的过程，放一个自环凑数。
  type State = { done: bool }
  var s: State
  action init = s' = { done: false }
  action step = any { all { not(s.done), s' = { done: true } }, all { s.done, s' = s } }
}

// ───────────── 一份具体的清单：单据类型 ─────────────

module DocTypeList {
  pure val items = [ { id: 10, name: "普通发票" }, { id: 20, name: "增值税专票" }, { id: 30, name: "红字冲销单" } ]
  pure val dupItems = [ { id: 10, name: "普通发票" }, { id: 10, name: "重复编号" } ]
  pure val correctEnum = Set(10, 20, 30)
  pure val missingEnum = Set(10, 20)              // 漏了 30，枚举没跟上清单
  pure val correctDoc = Set(10, 20, 30)
  pure val staleDoc = Set(10, 20, 30, 40)         // 文档里多了一个清单里已经删掉的编号
  pure val correctNames = Map(10 -> "普通发票", 20 -> "增值税专票", 30 -> "红字冲销单")
  pure val staleNames = Map(10 -> "普通发票", 20 -> "专票（旧名字）", 30 -> "红字冲销单")
}

// 甲：各处都从清单生成，结构上保证一致。
module V_ok_generated {
  import DocTypeList.*
  import SingleSource(ITEMS = items, GENERATED = true,
    HANDWRITTEN_ENUM = correctEnum, HANDWRITTEN_DOC = correctDoc, HANDWRITTEN_NAMES = correctNames).*
}
// 乙：枚举是手写的，加了一种单据类型却忘了把编号加进枚举。
module W_enum_drift {
  import DocTypeList.*
  import SingleSource(ITEMS = items, GENERATED = false,
    HANDWRITTEN_ENUM = missingEnum, HANDWRITTEN_DOC = correctDoc, HANDWRITTEN_NAMES = correctNames).*
}
// 丙：文档是手写的，清单里删掉的编号文档没跟着删。
module X_doc_drift {
  import DocTypeList.*
  import SingleSource(ITEMS = items, GENERATED = false,
    HANDWRITTEN_ENUM = correctEnum, HANDWRITTEN_DOC = staleDoc, HANDWRITTEN_NAMES = correctNames).*
}
// 丁：名字是手写的，清单里改了名字、手写的那一份名字没跟着改。
module Y_names_drift {
  import DocTypeList.*
  import SingleSource(ITEMS = items, GENERATED = false,
    HANDWRITTEN_ENUM = correctEnum, HANDWRITTEN_DOC = correctDoc, HANDWRITTEN_NAMES = staleNames).*
}
// 戊：清单自己写错了——两行用了同一个编号。
module Z_bad_table {
  import DocTypeList.*
  import SingleSource(ITEMS = dupItems, GENERATED = true,
    HANDWRITTEN_ENUM = correctEnum, HANDWRITTEN_DOC = correctDoc, HANDWRITTEN_NAMES = correctNames).*
}

// ═════════════════════════════════════════════════════════════════════════════
// 变体 S50：分层取值
//
// 同一项设置几层都能给，按写死的次序决定用谁的，能查出是哪层定的。分成四个模块：
//   LayeredMerge     一次合并：没设怎么表示、合并后校验、来源记录、各种启动检查
//   LayerLoad        某一层取不到、空批、重启、落盘
//   SnapshotSwap     合好以后怎么换上、业务处理中途换了版本、多个实例
//   ConcurrentReload 两次重新合并同时进行、各层分开读
// ═════════════════════════════════════════════════════════════════════════════

module LayeredMerge {

  // ───────────── 业务填的：项的登记和各层的内容（扩展点） ─────────────

  // 三层，编号越大越优先：0 全公司、1 渠道组、2 商户。
  // 一层交上来的一批：项名 → 值，-1 表示这层没给这一项。
  type Batch = str -> int

  const ITEMS: Set[str]                 // 登记过的项
  const BATCHES: Set[Batch]             // 每一层可能交上来的内容
  const BUILTIN: str -> int             // 内置缺省，-1 表示没有缺省（必填）
  const WRITABLE: str -> Set[int]       // 每一项许哪些层写
  const TOGETHER: Set[str]              // 必须出自同一层的一套项
  const TYPO_LAYERS: Set[int]           // 哪些层可能写错项名

  // ───────────── 落地时要定的事 ─────────────

  // 「是谁定的」这个查询里又写了一遍层的次序（从低到高）。和合并用的次序一致才对。
  const ORIGIN_ORDER: List[int]
  const ZERO_IS_UNSET: bool             // 把 0（空值）当成「没给」
  const LAYER_PADS_DEFAULTS: bool       // 一层没给的项，拿内置缺省填满再交上来
  // 跨项校验放在哪：
  //   "merged"    对合并后的整份做
  //   "per-layer" 每一层单独配上缺省各查一遍
  //   "none"      不做
  const VALIDATE: str
  // 两项互相矛盾时：
  //   "by-source"    都是显式写的就报错，有一项是缺省带来的就让缺省让步
  //   "always-yield" 一律悄悄让步
  //   "always-error" 一律报错
  const CONFLICT_POLICY: str
  const MARK_YIELD: bool                // 被让步改掉的项，来源记成「让步」而不是「内置缺省」
  const CHECK_NAMES: bool               // 没登记的项名要拒绝
  const REPORT_ALL: bool                // 启动时的问题一次列全
  const CHECK_WRITABLE: bool            // 越层写要拒绝
  const CHECK_TOGETHER: bool            // 成套的项缺了要拒绝
  const FILL_REQUIRED: bool             // 必填项没人给时编一个空值顶上
  const READ_DIRECT: bool               // 业务代码绕过合并结果，直接读最宽那一层

  pure val LAYERS = [0, 1, 2]
  pure val LAYER_SET = Set(0, 1, 2)
  pure val NONE = -1                    // 值：没给；来源：内置缺省
  pure val YIELDED = -2                 // 来源：缺省让步

  // ───────────── 状态 ─────────────

  type Result = {
    ok: bool,
    value: str -> int,
    origin: str -> int,
    winner: str -> int,
    used: str -> int,      // 业务代码实际拿去用的值
    errors: Set[str],
  }
  type State = { layers: int -> Batch, typo: Set[int], done: bool, out: Result }

  var s: State

  // ───────────── 事实（不看框架做了什么） ─────────────

  pure def said(ls: int -> Batch, l: int, i: str): bool = ls.get(l).get(i) != NONE
  pure def topSaid(ls: int -> Batch, i: str): int =
    LAYERS.foldl(NONE, (acc, l) => if (said(ls, l, i)) l else acc)
  pure def truth(ls: int -> Batch, i: str): int =
    val t = topSaid(ls, i)
    if (t == NONE) BUILTIN.get(i) else ls.get(t).get(i)

  pure val HAS_NUMS = ITEMS.contains("timeout") and ITEMS.contains("attempts")
  pure val HAS_FLAGS = ITEMS.contains("batch") and ITEMS.contains("sync")

  // 跨项约束：超时乘次数不超过总时限
  pure def tooLong(v: str -> int): bool = HAS_NUMS and v.get("timeout") * v.get("attempts") > 10
  pure def clash(v: str -> int): bool = HAS_FLAGS and v.get("batch") == 1 and v.get("sync") == 1
  pure def truthMap(ls: int -> Batch): str -> int = ITEMS.mapBy(i => truth(ls, i))
  pure def explicitClash(ls: int -> Batch): bool =
    clash(truthMap(ls)) and topSaid(ls, "batch") != NONE and topSaid(ls, "sync") != NONE
  // 缺省开着的「攒批」本来就该给显式写的「逐笔落盘」让步
  pure def shouldYield(ls: int -> Batch, i: str): bool =
    i == "batch" and clash(truthMap(ls)) and topSaid(ls, "batch") == NONE

  // 启动时本该挑出来的毛病
  pure def nameProblems(typo: Set[int]): Set[str] =
    typo.map(l => if (l == 0) "项名0" else if (l == 1) "项名1" else "项名2")
  pure def writeProblems(ls: int -> Batch): Set[str] =
    ITEMS.filter(i => LAYER_SET.exists(l => said(ls, l, i) and not(WRITABLE.get(i).contains(l))))
      .map(i => if (i == "url") "越层url" else if (i == "key") "越层key" else "越层其它")
  pure def togetherProblems(ls: int -> Batch): Set[str] =
    if (LAYER_SET.exists(l => TOGETHER.exists(i => said(ls, l, i)) and TOGETHER.exists(i => not(said(ls, l, i)))))
      Set("成套缺项") else Set()
  pure def requiredProblems(ls: int -> Batch): Set[str] =
    ITEMS.filter(i => BUILTIN.get(i) == NONE and topSaid(ls, i) == NONE)
      .map(i => if (i == "url") "必填url" else if (i == "key") "必填key" else "必填其它")
  pure def allProblems(ls: int -> Batch, typo: Set[int]): Set[str] =
    nameProblems(typo).union(writeProblems(ls)).union(togetherProblems(ls)).union(requiredProblems(ls))

  // 表自己合不合规，启动时就能查（R10~R13 的定义部分）：必填项至少有一层许写；
  // 成套的几项，缺省要么都有要么都没有，许写的层一致。
  pure val wellFormed = and {
    ITEMS.forall(i => BUILTIN.get(i) == NONE implies WRITABLE.get(i) != Set()),
    TOGETHER.forall(a => TOGETHER.forall(b => and {
      (BUILTIN.get(a) == NONE) iff (BUILTIN.get(b) == NONE),
      WRITABLE.get(a) == WRITABLE.get(b),
    })),
  }

  // ───────────── 框架：固定的流程 ─────────────

  // 一层交上来的内容
  pure def submitted(ls: int -> Batch, l: int, i: str): int =
    val v = ls.get(l).get(i)
    if (v == NONE and LAYER_PADS_DEFAULTS) BUILTIN.get(i) else v
  pure def counts(ls: int -> Batch, l: int, i: str): bool =
    val v = submitted(ls, l, i)
    v != NONE and not(ZERO_IS_UNSET and v == 0)

  pure def merge(ls: int -> Batch, typo: Set[int]): Result = {
    val winner = ITEMS.mapBy(i => LAYERS.foldl(NONE, (acc, l) => if (counts(ls, l, i)) l else acc))
    val plain = ITEMS.mapBy(i =>
      val w = winner.get(i)
      if (w != NONE) submitted(ls, w, i)
      else if (BUILTIN.get(i) == NONE and FILL_REQUIRED) 0
      else BUILTIN.get(i))
    val explicit = clash(plain) and winner.get("batch") != NONE and winner.get("sync") != NONE
    val yieldItem =
      if (not(clash(plain))) "无"
      else if (CONFLICT_POLICY == "always-yield") "batch"
      else if (CONFLICT_POLICY == "by-source" and not(explicit)) "batch"
      else "无"
    val value = ITEMS.mapBy(i => if (i == yieldItem) 0 else plain.get(i))
    val origin = ITEMS.mapBy(i =>
      if (i == yieldItem and MARK_YIELD) YIELDED
      else ORIGIN_ORDER.foldl(NONE, (acc, l) => if (counts(ls, l, i)) l else acc))
    val nameErr = if (CHECK_NAMES) nameProblems(typo) else Set()
    val writeErr = if (CHECK_WRITABLE) writeProblems(ls) else Set()
    val setErr = if (CHECK_TOGETHER) togetherProblems(ls) else Set()
    val reqErr = if (FILL_REQUIRED) Set() else requiredProblems(ls)
    // 只报第一类就停
    val basic =
      if (REPORT_ALL) nameErr.union(writeErr).union(setErr).union(reqErr)
      else if (nameErr != Set()) nameErr
      else if (writeErr != Set()) writeErr
      else if (setErr != Set()) setErr
      else reqErr
    val perLayerBad = HAS_NUMS and LAYER_SET.exists(l =>
      tooLong(ITEMS.mapBy(i => if (said(ls, l, i)) ls.get(l).get(i) else BUILTIN.get(i))))
    val crossBad = if (VALIDATE == "merged") tooLong(value) else if (VALIDATE == "per-layer") perLayerBad else false
    val conflictBad = clash(value)
    val errors = basic.union(if (crossBad) Set("跨项超时限") else Set())
      .union(if (conflictBad) Set("两项矛盾") else Set())
    {
      ok: errors == Set(),
      value: value,
      origin: origin,
      winner: winner,
      used: ITEMS.mapBy(i =>
        if (READ_DIRECT) (if (said(ls, 0, i)) ls.get(0).get(i) else BUILTIN.get(i)) else value.get(i)),
      errors: errors,
    }
  }

  pure val EMPTY_RESULT = { ok: false, value: ITEMS.mapBy(i => -1), origin: ITEMS.mapBy(i => -1),
    winner: ITEMS.mapBy(i => -1), used: ITEMS.mapBy(i => -1), errors: Set() }

  action init = {
    nondet b0 = BATCHES.oneOf()
    nondet b1 = BATCHES.oneOf()
    nondet b2 = BATCHES.oneOf()
    nondet typo = TYPO_LAYERS.powerset().oneOf()
    s' = { layers: Map(0 -> b0, 1 -> b1, 2 -> b2), typo: typo, done: false, out: EMPTY_RESULT }
  }

  action doMerge = all {
    not(s.done),
    s' = { ...s, done: true, out: merge(s.layers, s.typo) },
  }

  action step = any { doMerge, all { s.done, s' = s } }

  // ───────────── 规则 ─────────────

  val accepted = s.done and s.out.ok

  /// R1、R3、R4：最优先的、真的给了这一项的那层说了算（0 也算给了）；没人给才轮到缺省。
  val highestGivenWins = accepted implies ITEMS.forall(i =>
    s.out.value.get(i) == (if (shouldYield(s.layers, i)) 0 else truth(s.layers, i)))

  /// R1、R9：记下来的「哪层定的」，和实际生效的值对得上。
  val originMatchesValue = accepted implies ITEMS.forall(i =>
    val o = s.out.origin.get(i)
    if (o >= 0) s.layers.get(o).get(i) == s.out.value.get(i)
    else if (o == NONE) s.out.value.get(i) == BUILTIN.get(i)
    else true)

  /// R2：业务拿到的就是合并结果。
  val businessSeesResolved = accepted implies ITEMS.forall(i => s.out.used.get(i) == s.out.value.get(i))

  /// R7：生效的整份满足跨项约束。
  val crossCheckHolds = accepted implies not(tooLong(s.out.value))

  /// R7、R8：合起来本来合法的设置不该被拒绝。
  val validSettingsAccepted = (s.done and allProblems(s.layers, s.typo) == Set()
    and not(tooLong(truthMap(s.layers))) and not(explicitClash(s.layers))) implies s.out.ok

  /// R10：写错项名启动失败。
  val badNamesRejected = accepted implies s.typo == Set()

  /// R10：被拒绝时，该挑的毛病一次列全。
  val allProblemsReported = (s.done and not(s.out.ok))
    implies allProblems(s.layers, s.typo).subseteq(s.out.errors)

  /// R11：越层写启动失败。
  val onlyAllowedLayersWrite = accepted implies writeProblems(s.layers) == Set()

  /// R12：成套的几项出自同一层。
  val togetherFromOneLayer = accepted implies
    TOGETHER.forall(a => TOGETHER.forall(b => s.out.winner.get(a) == s.out.winner.get(b)))

  /// R13：必填项没人给就启动失败，不编值。
  val requiredNeverMadeUp = accepted implies requiredProblems(s.layers) == Set()

  val allRules = and {
    highestGivenWins, originMatchesValue, businessSeesResolved, crossCheckHolds, validSettingsAccepted,
    badNamesRejected, allProblemsReported, onlyAllowedLayersWrite, togetherFromOneLayer, requiredNeverMadeUp,
  }
}

// ───────────── 三套具体的项：支付渠道参数 ─────────────

module PaySettings {
  // 超时和次数：超时乘次数不超过 10。超时可以显式写 0。
  pure val numItems = Set("timeout", "attempts")
  pure val numBatches = tuples(Set(-1, 0, 4, 9), Set(-1, 1, 3))
    .map(p => Map("timeout" -> p._1, "attempts" -> p._2))
  pure val numBuiltin = Map("timeout" -> 4, "attempts" -> 2)
  pure val numWritable = Map("timeout" -> Set(0, 1, 2), "attempts" -> Set(0, 1, 2))
  // 地址和密钥：都必填、必须成套、商户层不许写
  pure val pairItems = Set("url", "key")
  pure val pairBatches = tuples(Set(-1, 1), Set(-1, 1)).map(p => Map("url" -> p._1, "key" -> p._2))
  pure val pairBuiltin = Map("url" -> -1, "key" -> -1)
  pure val pairWritable = Map("url" -> Set(0, 1), "key" -> Set(0, 1))
  // 攒批（缺省开）和逐笔落盘（缺省关），两个不能同时开
  pure val flagItems = Set("batch", "sync")
  pure val flagBatches = tuples(Set(-1, 0, 1), Set(-1, 0, 1)).map(p => Map("batch" -> p._1, "sync" -> p._2))
  pure val flagBuiltin = Map("batch" -> 1, "sync" -> 0)
  pure val flagWritable = Map("batch" -> Set(0, 1, 2), "sync" -> Set(0, 1, 2))
}

// 全做对：超时和次数两项。
module S50_ok_num {
  import PaySettings.*
  import LayeredMerge(
    ITEMS = numItems,
    BATCHES = numBatches,
    BUILTIN = numBuiltin,
    WRITABLE = numWritable,
    TOGETHER = Set(),
    TYPO_LAYERS = Set(),
    ORIGIN_ORDER = [0, 1, 2],
    ZERO_IS_UNSET = false,
    LAYER_PADS_DEFAULTS = false,
    VALIDATE = "merged",
    CONFLICT_POLICY = "by-source",
    MARK_YIELD = true,
    CHECK_NAMES = true,
    REPORT_ALL = true,
    CHECK_WRITABLE = true,
    CHECK_TOGETHER = true,
    FILL_REQUIRED = false,
    READ_DIRECT = false).*
}
// 全做对：地址和密钥两项，渠道组和商户层可能写错项名。
module S50_ok_pair {
  import PaySettings.*
  import LayeredMerge(
    ITEMS = pairItems,
    BATCHES = pairBatches,
    BUILTIN = pairBuiltin,
    WRITABLE = pairWritable,
    TOGETHER = Set("url", "key"),
    TYPO_LAYERS = Set(1, 2),
    ORIGIN_ORDER = [0, 1, 2],
    ZERO_IS_UNSET = false,
    LAYER_PADS_DEFAULTS = false,
    VALIDATE = "merged",
    CONFLICT_POLICY = "by-source",
    MARK_YIELD = true,
    CHECK_NAMES = true,
    REPORT_ALL = true,
    CHECK_WRITABLE = true,
    CHECK_TOGETHER = true,
    FILL_REQUIRED = false,
    READ_DIRECT = false).*
}
// 全做对：攒批和逐笔落盘两项。
module S50_ok_flag {
  import PaySettings.*
  import LayeredMerge(
    ITEMS = flagItems,
    BATCHES = flagBatches,
    BUILTIN = flagBuiltin,
    WRITABLE = flagWritable,
    TOGETHER = Set(),
    TYPO_LAYERS = Set(),
    ORIGIN_ORDER = [0, 1, 2],
    ZERO_IS_UNSET = false,
    LAYER_PADS_DEFAULTS = false,
    VALIDATE = "merged",
    CONFLICT_POLICY = "by-source",
    MARK_YIELD = true,
    CHECK_NAMES = true,
    REPORT_ALL = true,
    CHECK_WRITABLE = true,
    CHECK_TOGETHER = true,
    FILL_REQUIRED = false,
    READ_DIRECT = false).*
}
// 「是谁定的」另写了一遍次序，写反了两层。
module S50_origin_order {
  import PaySettings.*
  import LayeredMerge(
    ITEMS = numItems,
    BATCHES = numBatches,
    BUILTIN = numBuiltin,
    WRITABLE = numWritable,
    TOGETHER = Set(),
    TYPO_LAYERS = Set(),
    ORIGIN_ORDER = [0, 2, 1],
    ZERO_IS_UNSET = false,
    LAYER_PADS_DEFAULTS = false,
    VALIDATE = "merged",
    CONFLICT_POLICY = "by-source",
    MARK_YIELD = true,
    CHECK_NAMES = true,
    REPORT_ALL = true,
    CHECK_WRITABLE = true,
    CHECK_TOGETHER = true,
    FILL_REQUIRED = false,
    READ_DIRECT = false).*
}
// 把显式写的 0 当成没给。
module S50_zero_unset {
  import PaySettings.*
  import LayeredMerge(
    ITEMS = numItems,
    BATCHES = numBatches,
    BUILTIN = numBuiltin,
    WRITABLE = numWritable,
    TOGETHER = Set(),
    TYPO_LAYERS = Set(),
    ORIGIN_ORDER = [0, 1, 2],
    ZERO_IS_UNSET = true,
    LAYER_PADS_DEFAULTS = false,
    VALIDATE = "merged",
    CONFLICT_POLICY = "by-source",
    MARK_YIELD = true,
    CHECK_NAMES = true,
    REPORT_ALL = true,
    CHECK_WRITABLE = true,
    CHECK_TOGETHER = true,
    FILL_REQUIRED = false,
    READ_DIRECT = false).*
}
// 每层没给的项拿内置缺省填满再交。
module S50_pads_defaults {
  import PaySettings.*
  import LayeredMerge(
    ITEMS = numItems,
    BATCHES = numBatches,
    BUILTIN = numBuiltin,
    WRITABLE = numWritable,
    TOGETHER = Set(),
    TYPO_LAYERS = Set(),
    ORIGIN_ORDER = [0, 1, 2],
    ZERO_IS_UNSET = false,
    LAYER_PADS_DEFAULTS = true,
    VALIDATE = "merged",
    CONFLICT_POLICY = "by-source",
    MARK_YIELD = true,
    CHECK_NAMES = true,
    REPORT_ALL = true,
    CHECK_WRITABLE = true,
    CHECK_TOGETHER = true,
    FILL_REQUIRED = false,
    READ_DIRECT = false).*
}
// 业务代码直接读全公司层。
module S50_read_direct {
  import PaySettings.*
  import LayeredMerge(
    ITEMS = numItems,
    BATCHES = numBatches,
    BUILTIN = numBuiltin,
    WRITABLE = numWritable,
    TOGETHER = Set(),
    TYPO_LAYERS = Set(),
    ORIGIN_ORDER = [0, 1, 2],
    ZERO_IS_UNSET = false,
    LAYER_PADS_DEFAULTS = false,
    VALIDATE = "merged",
    CONFLICT_POLICY = "by-source",
    MARK_YIELD = true,
    CHECK_NAMES = true,
    REPORT_ALL = true,
    CHECK_WRITABLE = true,
    CHECK_TOGETHER = true,
    FILL_REQUIRED = false,
    READ_DIRECT = true).*
}
// 不做跨项校验。
module S50_no_cross {
  import PaySettings.*
  import LayeredMerge(
    ITEMS = numItems,
    BATCHES = numBatches,
    BUILTIN = numBuiltin,
    WRITABLE = numWritable,
    TOGETHER = Set(),
    TYPO_LAYERS = Set(),
    ORIGIN_ORDER = [0, 1, 2],
    ZERO_IS_UNSET = false,
    LAYER_PADS_DEFAULTS = false,
    VALIDATE = "none",
    CONFLICT_POLICY = "by-source",
    MARK_YIELD = true,
    CHECK_NAMES = true,
    REPORT_ALL = true,
    CHECK_WRITABLE = true,
    CHECK_TOGETHER = true,
    FILL_REQUIRED = false,
    READ_DIRECT = false).*
}
// 跨项校验放在合并前，每层配上缺省各查一遍。
module S50_per_layer_check {
  import PaySettings.*
  import LayeredMerge(
    ITEMS = numItems,
    BATCHES = numBatches,
    BUILTIN = numBuiltin,
    WRITABLE = numWritable,
    TOGETHER = Set(),
    TYPO_LAYERS = Set(),
    ORIGIN_ORDER = [0, 1, 2],
    ZERO_IS_UNSET = false,
    LAYER_PADS_DEFAULTS = false,
    VALIDATE = "per-layer",
    CONFLICT_POLICY = "by-source",
    MARK_YIELD = true,
    CHECK_NAMES = true,
    REPORT_ALL = true,
    CHECK_WRITABLE = true,
    CHECK_TOGETHER = true,
    FILL_REQUIRED = false,
    READ_DIRECT = false).*
}
// 两项矛盾时一律悄悄让步。
module S50_always_yield {
  import PaySettings.*
  import LayeredMerge(
    ITEMS = flagItems,
    BATCHES = flagBatches,
    BUILTIN = flagBuiltin,
    WRITABLE = flagWritable,
    TOGETHER = Set(),
    TYPO_LAYERS = Set(),
    ORIGIN_ORDER = [0, 1, 2],
    ZERO_IS_UNSET = false,
    LAYER_PADS_DEFAULTS = false,
    VALIDATE = "merged",
    CONFLICT_POLICY = "always-yield",
    MARK_YIELD = true,
    CHECK_NAMES = true,
    REPORT_ALL = true,
    CHECK_WRITABLE = true,
    CHECK_TOGETHER = true,
    FILL_REQUIRED = false,
    READ_DIRECT = false).*
}
// 两项矛盾时一律报错。
module S50_always_error {
  import PaySettings.*
  import LayeredMerge(
    ITEMS = flagItems,
    BATCHES = flagBatches,
    BUILTIN = flagBuiltin,
    WRITABLE = flagWritable,
    TOGETHER = Set(),
    TYPO_LAYERS = Set(),
    ORIGIN_ORDER = [0, 1, 2],
    ZERO_IS_UNSET = false,
    LAYER_PADS_DEFAULTS = false,
    VALIDATE = "merged",
    CONFLICT_POLICY = "always-error",
    MARK_YIELD = true,
    CHECK_NAMES = true,
    REPORT_ALL = true,
    CHECK_WRITABLE = true,
    CHECK_TOGETHER = true,
    FILL_REQUIRED = false,
    READ_DIRECT = false).*
}
// 缺省让步了，来源仍记成「内置缺省」。
module S50_yield_unmarked {
  import PaySettings.*
  import LayeredMerge(
    ITEMS = flagItems,
    BATCHES = flagBatches,
    BUILTIN = flagBuiltin,
    WRITABLE = flagWritable,
    TOGETHER = Set(),
    TYPO_LAYERS = Set(),
    ORIGIN_ORDER = [0, 1, 2],
    ZERO_IS_UNSET = false,
    LAYER_PADS_DEFAULTS = false,
    VALIDATE = "merged",
    CONFLICT_POLICY = "by-source",
    MARK_YIELD = false,
    CHECK_NAMES = true,
    REPORT_ALL = true,
    CHECK_WRITABLE = true,
    CHECK_TOGETHER = true,
    FILL_REQUIRED = false,
    READ_DIRECT = false).*
}
// 不认识的项名静默忽略。
module S50_no_name_check {
  import PaySettings.*
  import LayeredMerge(
    ITEMS = pairItems,
    BATCHES = pairBatches,
    BUILTIN = pairBuiltin,
    WRITABLE = pairWritable,
    TOGETHER = Set("url", "key"),
    TYPO_LAYERS = Set(1, 2),
    ORIGIN_ORDER = [0, 1, 2],
    ZERO_IS_UNSET = false,
    LAYER_PADS_DEFAULTS = false,
    VALIDATE = "merged",
    CONFLICT_POLICY = "by-source",
    MARK_YIELD = true,
    CHECK_NAMES = false,
    REPORT_ALL = true,
    CHECK_WRITABLE = true,
    CHECK_TOGETHER = true,
    FILL_REQUIRED = false,
    READ_DIRECT = false).*
}
// 报出第一类问题就停。
module S50_report_first {
  import PaySettings.*
  import LayeredMerge(
    ITEMS = pairItems,
    BATCHES = pairBatches,
    BUILTIN = pairBuiltin,
    WRITABLE = pairWritable,
    TOGETHER = Set("url", "key"),
    TYPO_LAYERS = Set(1, 2),
    ORIGIN_ORDER = [0, 1, 2],
    ZERO_IS_UNSET = false,
    LAYER_PADS_DEFAULTS = false,
    VALIDATE = "merged",
    CONFLICT_POLICY = "by-source",
    MARK_YIELD = true,
    CHECK_NAMES = true,
    REPORT_ALL = false,
    CHECK_WRITABLE = true,
    CHECK_TOGETHER = true,
    FILL_REQUIRED = false,
    READ_DIRECT = false).*
}
// 越层写不拦。
module S50_no_writable_check {
  import PaySettings.*
  import LayeredMerge(
    ITEMS = pairItems,
    BATCHES = pairBatches,
    BUILTIN = pairBuiltin,
    WRITABLE = pairWritable,
    TOGETHER = Set("url", "key"),
    TYPO_LAYERS = Set(1, 2),
    ORIGIN_ORDER = [0, 1, 2],
    ZERO_IS_UNSET = false,
    LAYER_PADS_DEFAULTS = false,
    VALIDATE = "merged",
    CONFLICT_POLICY = "by-source",
    MARK_YIELD = true,
    CHECK_NAMES = true,
    REPORT_ALL = true,
    CHECK_WRITABLE = false,
    CHECK_TOGETHER = true,
    FILL_REQUIRED = false,
    READ_DIRECT = false).*
}
// 成套缺项不拦。
module S50_no_together_check {
  import PaySettings.*
  import LayeredMerge(
    ITEMS = pairItems,
    BATCHES = pairBatches,
    BUILTIN = pairBuiltin,
    WRITABLE = pairWritable,
    TOGETHER = Set("url", "key"),
    TYPO_LAYERS = Set(1, 2),
    ORIGIN_ORDER = [0, 1, 2],
    ZERO_IS_UNSET = false,
    LAYER_PADS_DEFAULTS = false,
    VALIDATE = "merged",
    CONFLICT_POLICY = "by-source",
    MARK_YIELD = true,
    CHECK_NAMES = true,
    REPORT_ALL = true,
    CHECK_WRITABLE = true,
    CHECK_TOGETHER = false,
    FILL_REQUIRED = false,
    READ_DIRECT = false).*
}
// 必填项没人给时编一个空值。
module S50_fill_required {
  import PaySettings.*
  import LayeredMerge(
    ITEMS = pairItems,
    BATCHES = pairBatches,
    BUILTIN = pairBuiltin,
    WRITABLE = pairWritable,
    TOGETHER = Set("url", "key"),
    TYPO_LAYERS = Set(1, 2),
    ORIGIN_ORDER = [0, 1, 2],
    ZERO_IS_UNSET = false,
    LAYER_PADS_DEFAULTS = false,
    VALIDATE = "merged",
    CONFLICT_POLICY = "by-source",
    MARK_YIELD = true,
    CHECK_NAMES = true,
    REPORT_ALL = true,
    CHECK_WRITABLE = true,
    CHECK_TOGETHER = true,
    FILL_REQUIRED = true,
    READ_DIRECT = false).*
}
// 定义写错：必填的地址没有任何层许写。
module S50_bad_def {
  import PaySettings.*
  import LayeredMerge(
    ITEMS = pairItems,
    BATCHES = pairBatches,
    BUILTIN = pairBuiltin,
    WRITABLE = Map("url" -> Set(), "key" -> Set(0, 1)),
    TOGETHER = Set("url", "key"),
    TYPO_LAYERS = Set(),
    ORIGIN_ORDER = [0, 1, 2],
    ZERO_IS_UNSET = false,
    LAYER_PADS_DEFAULTS = false,
    VALIDATE = "merged",
    CONFLICT_POLICY = "by-source",
    MARK_YIELD = true,
    CHECK_NAMES = true,
    REPORT_ALL = true,
    CHECK_WRITABLE = true,
    CHECK_TOGETHER = true,
    FILL_REQUIRED = false,
    READ_DIRECT = false).*
}

// ═════════════════════════════════════════════════════════════════════════════
// S50 之二：某一层取不到、空批、重启
// ═════════════════════════════════════════════════════════════════════════════

module LayerLoad {

  // 一项和钱有关的设置「单笔限额」。下层是随程序发布的缺省（100，永远读得到），
  // 上层是远端后台（会挂）。运营在后台只会做两种操作：把限额收紧到 5，或清除自己的设置。

  // ───────────── 业务填的：这一层声明的失败档位（扩展点） ─────────────

  const MODE: str                 // "required" 必需 | "skip" 可跳过 | "keep-last" 沿用上次

  // ───────────── 落地时要定的事 ─────────────

  const ERROR_AS_ABSENT: bool     // 取数出错当成「这层没给」
  const RECORD_SKIP: bool         // 没读到远端时，结果里有没有留下记号
  const HAS_TIMEOUT: bool         // 取数有没有时限
  const RANGE_CHECK: bool         // 取回来的值超范围算不算这层失败
  // 远端交回空批怎么认：
  //   "failure"   一律算这层失败
  //   "absent"    一律当成这层没给
  //   "confirmed" 来源另给「确实一项都没有」的记号：带记号的算没给，不带的算失败
  const EMPTY_MEANS: str
  const PATCH_IN_PLACE: bool      // 远端删掉一项时只改交上来的项，旧值留在原处
  const NOLAST: str               // 沿用上次，但手里没有上次："fail" 不启动 | "skip" 当可跳过
  const ON_REFRESH_SKIP: str      // 可跳过的层刷新时取不到："keep-old" 保留现在这份 | "drop" 跳过它重新合
  // 上次成功的那批存不存盘："none" 只在内存 | "after-use" 先启用后存 | "before-use" 先存后启用
  const PERSIST: str
  const CRASHES: int              // 进程最多死几次

  pure val BASE = 100
  pure val CLEARED = -1           // 远端确实没有这一项
  pure val NOTHING = -2           // 手里没有任何一批
  pure val BAD = 999              // 超范围的值

  // ───────────── 状态 ─────────────

  // 版本：远端每改一次加一。-1 表示这份结果里没有用到远端的任何内容。
  type Batch = { v: int, ver: int }
  type State = {
    src: int, srcVer: int,        // 远端此刻的内容
    limit: int, ver: int,         // 现在生效的限额和它依据的远端版本；limit 为 0 表示没在服务
    mem: Batch, disk: Batch,
    fetching: bool, hung: bool, waited: int,
    persisting: bool, applying: bool, pending: Batch,   // 两步之间
    degraded: bool,               // 结果里记着「远端没读到」
    lastFault: bool,              // 事实：最近一次取数是坏的
    sawCleared: bool,             // 事实：最近一次取数如实读到「已清除」
    maxApplied: int,              // 事实：真正生效过的最新远端版本
    changes: int, fetches: int, crashes: int,
  }

  var s: State

  pure val NO_BATCH = { v: -2, ver: -1 }

  pure def effective(v: int): int = if (v == CLEARED) BASE else v

  action init = s' = {
    src: 10, srcVer: 0, limit: 0, ver: -1, mem: NO_BATCH, disk: NO_BATCH,
    fetching: false, hung: false, waited: 0, persisting: false, applying: false, pending: NO_BATCH,
    degraded: false, lastFault: false, sawCleared: false, maxApplied: -1,
    changes: 2, fetches: 3, crashes: CRASHES,
  }

  action adminChange = {
    nondet v = Set(5, CLEARED).oneOf()
    all {
      s.changes > 0, v != s.src,
      s' = { ...s, src: v, srcVer: s.srcVer + 1, changes: s.changes - 1 },
    }
  }

  val busy = s.fetching or s.persisting or s.applying

  // 启动或刷新：开始取远端这一层
  action startFetch = {
    nondet hang = Set(true, false).oneOf()
    all {
      not(busy), s.fetches > 0,
      s' = { ...s, fetching: true, hung: hang, waited: 0, fetches: s.fetches - 1 },
    }
  }

  action tick = all {
    s.fetching, s.hung, s.waited < 3,
    HAS_TIMEOUT implies s.waited < 2,
    s' = { ...s, waited: s.waited + 1 },
  }

  // 生效这一步
  pure def use(st: State, limit: int, ver: int, deg: bool): State =
    { ...st, limit: limit, ver: ver, degraded: deg,
      maxApplied: if (ver > st.maxApplied) ver else st.maxApplied }

  // 读到了一批：按落盘顺序启用
  pure def succeed(st: State, b: Batch): State = {
    val keepOld = PATCH_IN_PLACE and b.v == CLEARED and st.limit != 0
    val lim = if (keepOld) st.limit else effective(b.v)
    val withMem = { ...st, mem: b }
    if (PERSIST == "before-use") { ...withMem, persisting: true, pending: b }
    else if (PERSIST == "after-use") { ...use(withMem, lim, b.ver, false), persisting: true, pending: b }
    else use(withMem, lim, b.ver, false)
  }

  // 这层取不到：按声明的档位办
  pure def onFail(st: State): State = {
    val last = if (st.mem.v != NOTHING) st.mem else st.disk
    val running = st.limit != 0
    if (MODE == "required") { ...st, degraded: running }   // 启动时不起来；运行中保留现在这份
    else if (MODE == "skip")
      if (running and ON_REFRESH_SKIP == "keep-old") { ...st, degraded: RECORD_SKIP }
      else use(st, BASE, -1, RECORD_SKIP)
    else
      if (last.v != NOTHING) use(st, effective(last.v), last.ver, RECORD_SKIP)
      else if (NOLAST == "skip") use(st, BASE, -1, RECORD_SKIP)
      else { ...st, degraded: running }
  }

  action completeFetch = {
    // 远端这次的表现：如实回答、报错、出毛病交回空批、交回超范围的值
    nondet how = Set("ok", "error", "bogus-empty", "bad").oneOf()
    val timedOut = s.hung and s.waited >= 2
    val kind = if (timedOut) "error" else how
    val realClear = kind == "ok" and s.src == CLEARED
    val fault = kind != "ok"
    val got: Batch =
      if (kind == "ok" and s.src != CLEARED) { v: s.src, ver: s.srcVer }
      else if (realClear and EMPTY_MEANS != "failure") { v: CLEARED, ver: s.srcVer }
      else if (kind == "bogus-empty" and EMPTY_MEANS == "absent") { v: CLEARED, ver: -1 }
      else if (kind == "bad" and not(RANGE_CHECK)) { v: BAD, ver: s.srcVer }
      else if (kind == "error" and ERROR_AS_ABSENT) { v: CLEARED, ver: -1 }
      else NO_BATCH
    val st = { ...s, fetching: false, lastFault: fault, sawCleared: realClear }
    all {
      s.fetching,
      timedOut or not(s.hung),
      s' = if (got.v == NOTHING) onFail(st) else succeed(st, got),
    }
  }

  // 落盘那一步。先存后启用时，存完再启用。
  action persist = all {
    s.persisting,
    s' = if (PERSIST == "before-use") { ...s, persisting: false, applying: true, disk: s.pending }
         else { ...s, persisting: false, disk: s.pending },
  }

  action apply = {
    val keepOld = PATCH_IN_PLACE and s.pending.v == CLEARED and s.limit != 0
    all {
      s.applying,
      s' = { ...use(s, if (keepOld) s.limit else effective(s.pending.v), s.pending.ver, false),
             applying: false },
    }
  }

  // 进程死掉重启：内存全没，盘和远端还在
  action crash = all {
    s.crashes > 0,
    s' = { ...s, limit: 0, ver: -1, mem: NO_BATCH, fetching: false, hung: false, waited: 0,
           persisting: false, applying: false, pending: NO_BATCH, degraded: false,
           lastFault: false, sawCleared: false, crashes: s.crashes - 1 },
  }

  action step = any {
    adminChange, startFetch, tick, completeFetch, persist, apply, crash,
    all { s.fetches == 0, not(busy), s' = s },
  }

  // ───────────── 规则 ─────────────

  val serving = s.limit != 0

  /// R5：取数出了问题还在服务，结果里要看得出远端没读到。
  val failureNotSilent = (serving and s.lastFault and not(busy)) implies s.degraded

  /// R6：声明了「必需」的层，没读到过就不服务。
  val requiredNeverRunsWithout = (MODE == "required" and serving) implies s.ver >= 0

  /// R14：取数有时限，挂住的来源不能让启动一直等。
  val fetchNeverHangs = s.waited < 3

  /// R14：超范围的值不生效。
  val activeInRange = s.limit <= BASE

  /// R15 和落地时要定的事：生效过的远端设置，不会因为取不到或重启而退回更旧的。
  val neverRollsBack = serving implies s.ver >= s.maxApplied

  /// 第 2 节「删掉某层的一项」：如实读到远端已清除，之后生效的就是下一层的值。
  val deletionTakesEffect = (serving and s.sawCleared and not(busy)) implies s.limit == BASE

  val allRules = and {
    failureNotSilent, requiredNeverRunsWithout, fetchNeverHangs, activeInRange, neverRollsBack,
    deletionTakesEffect,
  }
}

// 全做对：远端层必需。
module S50_load_required_ok {
  import LayerLoad(
    MODE = "required",
    ERROR_AS_ABSENT = false,
    RECORD_SKIP = true,
    HAS_TIMEOUT = true,
    RANGE_CHECK = true,
    EMPTY_MEANS = "confirmed",
    PATCH_IN_PLACE = false,
    NOLAST = "fail",
    ON_REFRESH_SKIP = "keep-old",
    PERSIST = "before-use",
    CRASHES = 1).*
}
// 全做对：远端层沿用上次，上次的那批先存盘再启用，什么都没有就不启动。
module S50_load_keep_ok {
  import LayerLoad(
    MODE = "keep-last",
    ERROR_AS_ABSENT = false,
    RECORD_SKIP = true,
    HAS_TIMEOUT = true,
    RANGE_CHECK = true,
    EMPTY_MEANS = "confirmed",
    PATCH_IN_PLACE = false,
    NOLAST = "fail",
    ON_REFRESH_SKIP = "keep-old",
    PERSIST = "before-use",
    CRASHES = 1).*
}
// 沿用上次、只放内存，但手里没有上次时不启动。
module S50_load_keep_memory {
  import LayerLoad(
    MODE = "keep-last",
    ERROR_AS_ABSENT = false,
    RECORD_SKIP = true,
    HAS_TIMEOUT = true,
    RANGE_CHECK = true,
    EMPTY_MEANS = "confirmed",
    PATCH_IN_PLACE = false,
    NOLAST = "fail",
    ON_REFRESH_SKIP = "keep-old",
    PERSIST = "none",
    CRASHES = 1).*
}
// 可跳过的层，刷新时取不到保留现在这份，进程不死。
module S50_load_skip_no_restart {
  import LayerLoad(
    MODE = "skip",
    ERROR_AS_ABSENT = false,
    RECORD_SKIP = true,
    HAS_TIMEOUT = true,
    RANGE_CHECK = true,
    EMPTY_MEANS = "confirmed",
    PATCH_IN_PLACE = false,
    NOLAST = "fail",
    ON_REFRESH_SKIP = "keep-old",
    PERSIST = "before-use",
    CRASHES = 0).*
}
// 同上，但进程会重启。
module S50_load_skip_restart {
  import LayerLoad(
    MODE = "skip",
    ERROR_AS_ABSENT = false,
    RECORD_SKIP = true,
    HAS_TIMEOUT = true,
    RANGE_CHECK = true,
    EMPTY_MEANS = "confirmed",
    PATCH_IN_PLACE = false,
    NOLAST = "fail",
    ON_REFRESH_SKIP = "keep-old",
    PERSIST = "before-use",
    CRASHES = 1).*
}
// 可跳过的层刷新时取不到，就跳过它重新合。
module S50_load_skip_on_refresh {
  import LayerLoad(
    MODE = "skip",
    ERROR_AS_ABSENT = false,
    RECORD_SKIP = true,
    HAS_TIMEOUT = true,
    RANGE_CHECK = true,
    EMPTY_MEANS = "confirmed",
    PATCH_IN_PLACE = false,
    NOLAST = "fail",
    ON_REFRESH_SKIP = "drop",
    PERSIST = "before-use",
    CRASHES = 0).*
}
// 取数出错当成这层没给。
module S50_load_error_as_absent {
  import LayerLoad(
    MODE = "required",
    ERROR_AS_ABSENT = true,
    RECORD_SKIP = true,
    HAS_TIMEOUT = true,
    RANGE_CHECK = true,
    EMPTY_MEANS = "confirmed",
    PATCH_IN_PLACE = false,
    NOLAST = "fail",
    ON_REFRESH_SKIP = "keep-old",
    PERSIST = "before-use",
    CRASHES = 1).*
}
// 跳过了但不留记号。
module S50_load_skip_unrecorded {
  import LayerLoad(
    MODE = "skip",
    ERROR_AS_ABSENT = false,
    RECORD_SKIP = false,
    HAS_TIMEOUT = true,
    RANGE_CHECK = true,
    EMPTY_MEANS = "confirmed",
    PATCH_IN_PLACE = false,
    NOLAST = "fail",
    ON_REFRESH_SKIP = "keep-old",
    PERSIST = "before-use",
    CRASHES = 1).*
}
// 取数没有时限。
module S50_load_no_timeout {
  import LayerLoad(
    MODE = "required",
    ERROR_AS_ABSENT = false,
    RECORD_SKIP = true,
    HAS_TIMEOUT = false,
    RANGE_CHECK = true,
    EMPTY_MEANS = "confirmed",
    PATCH_IN_PLACE = false,
    NOLAST = "fail",
    ON_REFRESH_SKIP = "keep-old",
    PERSIST = "before-use",
    CRASHES = 1).*
}
// 取回来的值不查范围。
module S50_load_no_range {
  import LayerLoad(
    MODE = "required",
    ERROR_AS_ABSENT = false,
    RECORD_SKIP = true,
    HAS_TIMEOUT = true,
    RANGE_CHECK = false,
    EMPTY_MEANS = "confirmed",
    PATCH_IN_PLACE = false,
    NOLAST = "fail",
    ON_REFRESH_SKIP = "keep-old",
    PERSIST = "before-use",
    CRASHES = 1).*
}
// 空批一律算失败（R14 现在的说法）。
module S50_load_empty_is_failure {
  import LayerLoad(
    MODE = "keep-last",
    ERROR_AS_ABSENT = false,
    RECORD_SKIP = true,
    HAS_TIMEOUT = true,
    RANGE_CHECK = true,
    EMPTY_MEANS = "failure",
    PATCH_IN_PLACE = false,
    NOLAST = "fail",
    ON_REFRESH_SKIP = "keep-old",
    PERSIST = "before-use",
    CRASHES = 1).*
}
// 空批一律当没给（第 2 节扩展点表现在的说法）。
module S50_load_empty_is_absent {
  import LayerLoad(
    MODE = "required",
    ERROR_AS_ABSENT = false,
    RECORD_SKIP = true,
    HAS_TIMEOUT = true,
    RANGE_CHECK = true,
    EMPTY_MEANS = "absent",
    PATCH_IN_PLACE = false,
    NOLAST = "fail",
    ON_REFRESH_SKIP = "keep-old",
    PERSIST = "before-use",
    CRASHES = 1).*
}
// 删项时在原处打补丁。
module S50_load_patch_in_place {
  import LayerLoad(
    MODE = "required",
    ERROR_AS_ABSENT = false,
    RECORD_SKIP = true,
    HAS_TIMEOUT = true,
    RANGE_CHECK = true,
    EMPTY_MEANS = "confirmed",
    PATCH_IN_PLACE = true,
    NOLAST = "fail",
    ON_REFRESH_SKIP = "keep-old",
    PERSIST = "before-use",
    CRASHES = 1).*
}
// 沿用上次、只放内存，没有上次时当可跳过。
module S50_load_keep_memory_skip {
  import LayerLoad(
    MODE = "keep-last",
    ERROR_AS_ABSENT = false,
    RECORD_SKIP = true,
    HAS_TIMEOUT = true,
    RANGE_CHECK = true,
    EMPTY_MEANS = "confirmed",
    PATCH_IN_PLACE = false,
    NOLAST = "skip",
    ON_REFRESH_SKIP = "keep-old",
    PERSIST = "none",
    CRASHES = 1).*
}
// 先启用，后存盘。
module S50_load_persist_after_use {
  import LayerLoad(
    MODE = "keep-last",
    ERROR_AS_ABSENT = false,
    RECORD_SKIP = true,
    HAS_TIMEOUT = true,
    RANGE_CHECK = true,
    EMPTY_MEANS = "confirmed",
    PATCH_IN_PLACE = false,
    NOLAST = "fail",
    ON_REFRESH_SKIP = "keep-old",
    PERSIST = "after-use",
    CRASHES = 1).*
}

// ═════════════════════════════════════════════════════════════════════════════
// S50 之三：合好以后怎么换上
// ═════════════════════════════════════════════════════════════════════════════

module SnapshotSwap {

  // 一份配置有两项。远端依次出第 1 版（合法）和第 2 版（跨项校验不过）、第 3 版（合法）。
  // 两项的值就用版本号代表：两项版本不同就是「半份」。两台机器各自持有一份。
  // 一笔业务分两步读：先读第一项，再读第二项。

  // ───────────── 落地时要定的事 ─────────────

  const WHOLE_SWAP: bool        // 整份换引用；false 是在原对象上一项一项改
  const VALIDATE_FIRST: bool    // 验过才换
  // 一笔业务怎么保证前后一致：
  //   "none"     每一步读那台机器当前的值
  //   "ref"      开头取一份引用用到底（只在本进程里有效）
  //   "version"  开头记下版本号，后面各步按这个版本号取
  const PIN: str
  const CROSS_MACHINE: bool     // 第二步会不会落到另一台机器上

  pure val BADVER = 2
  pure val NODES = Set(1, 2)

  type Snap = { a: int, b: int }
  type State = {
    latest: int,                 // 远端出到第几版
    node: int -> Snap,
    half: int -> int,            // 原地改到一半时，正在改成哪一版；0 表示没在改
    phase: str,                  // "idle" | "mid" | "done"
    readA: int, readB: int,
  }

  var s: State

  action init = s' = { latest: 0, node: NODES.mapBy(n => { a: 0, b: 0 }), half: NODES.mapBy(n => 0),
                       phase: "idle", readA: 0, readB: 0 }

  action publish = all { s.latest < 3, s' = { ...s, latest: s.latest + 1 } }

  action reload = {
    nondet n = NODES.oneOf()
    val v = s.latest
    all {
      v > s.node.get(n).a, s.half.get(n) == 0,
      VALIDATE_FIRST implies v != BADVER,
      s' = if (WHOLE_SWAP) { ...s, node: s.node.set(n, { a: v, b: v }) }
           else { ...s, node: s.node.set(n, { ...s.node.get(n), a: v }), half: s.half.set(n, v) },
    }
  }

  action finishPatch = {
    nondet n = NODES.oneOf()
    all {
      s.half.get(n) != 0,
      s' = { ...s, node: s.node.set(n, { ...s.node.get(n), b: s.half.get(n) }), half: s.half.set(n, 0) },
    }
  }

  action readFirst = all {
    s.phase == "idle",
    s' = { ...s, phase: "mid", readA: s.node.get(1).a },
  }

  action readSecond = {
    val n = if (CROSS_MACHINE) 2 else 1
    val v =
      if (PIN == "version") s.readA
      else if (PIN == "ref" and not(CROSS_MACHINE)) s.readA     // 引用还是开头那份对象
      else s.node.get(n).b
    all { s.phase == "mid", s' = { ...s, phase: "done", readB: v } }
  }

  action step = any { publish, reload, finishPatch, readFirst, readSecond, s' = s }

  // ───────────── 规则 ─────────────

  /// R15：任何时刻读到的都是整份，不是改到一半的。
  val neverHalfApplied = NODES.forall(n => s.node.get(n).a == s.node.get(n).b)

  /// R7、R15：没验过的一版不会被任何人读到。
  val invalidNeverVisible = NODES.forall(n => s.node.get(n).a != BADVER and s.node.get(n).b != BADVER)

  /// 落地时要定的事：同一笔业务前后用同一版。
  val oneVersionPerOrder = s.phase == "done" implies s.readA == s.readB

  val allRules = and { neverHalfApplied, invalidNeverVisible, oneVersionPerOrder }
}

// 全做对：整份换、验过才换、业务按版本号取。
module S50_swap_ok {
  import SnapshotSwap(
    WHOLE_SWAP = true,
    VALIDATE_FIRST = true,
    PIN = "version",
    CROSS_MACHINE = true).*
}
// 全做对（单进程）：开头取引用用到底。
module S50_swap_ref_local {
  import SnapshotSwap(
    WHOLE_SWAP = true,
    VALIDATE_FIRST = true,
    PIN = "ref",
    CROSS_MACHINE = false).*
}
// 在原对象上一项一项改。
module S50_swap_in_place {
  import SnapshotSwap(
    WHOLE_SWAP = false,
    VALIDATE_FIRST = true,
    PIN = "version",
    CROSS_MACHINE = true).*
}
// 不验就换。
module S50_swap_no_validate {
  import SnapshotSwap(
    WHOLE_SWAP = true,
    VALIDATE_FIRST = false,
    PIN = "version",
    CROSS_MACHINE = true).*
}
// 整份换了，但业务每一步各读一次当前值。
module S50_swap_no_pin {
  import SnapshotSwap(
    WHOLE_SWAP = true,
    VALIDATE_FIRST = true,
    PIN = "none",
    CROSS_MACHINE = false).*
}
// 取引用用到底，但第二步落在另一台机器上。
module S50_swap_ref_cross {
  import SnapshotSwap(
    WHOLE_SWAP = true,
    VALIDATE_FIRST = true,
    PIN = "ref",
    CROSS_MACHINE = true).*
}

// ═════════════════════════════════════════════════════════════════════════════
// S50 之四：两次重新合并同时进行
// ═════════════════════════════════════════════════════════════════════════════

module ConcurrentReload {

  // 两层各有一项。改配置的人在一个事务里同时改两层（两项版本号一起加一），并通知重新合并。
  // 重新合并分三步：读下层、读上层、换上。最多两个合并同时在跑。

  // ───────────── 落地时要定的事 ─────────────

  const SAME_MOMENT: bool    // 两层在同一个只读事务里读
  // 同时来两次重新合并怎么办：
  //   "none"          各做各的，做完就换
  //   "start-order"   按开始的先后编号，编号小的不许盖掉编号大的
  //   "version"       来源给版本号，读到的版本比现在旧就不换
  //   "serial-drop"   同时只做一个，做的时候来的通知丢掉
  //   "serial-rerun"  同时只做一个，做的时候来的通知记下，做完再做一次
  const GUARD: str

  pure val WORKERS = Set(1, 2)

  type Worker = { phase: str, lo: int, hi: int, ticket: int }
  type State = {
    src: int,
    pending: int,              // 还没开始处理的通知
    w: int -> Worker,
    lo: int, hi: int,          // 现在生效的两项
    ticket: int, applied: int, // 已发出的编号、已换上的编号
    newest: int,               // 事实：换上过的最新版本
  }

  var s: State

  pure val FREE = { phase: "free", lo: 0, hi: 0, ticket: 0 }

  val serial = GUARD == "serial-drop" or GUARD == "serial-rerun"
  val running = WORKERS.exists(k => s.w.get(k).phase != "free")

  action init = s' = { src: 0, pending: 0, w: WORKERS.mapBy(k => FREE), lo: 0, hi: 0,
                       ticket: 0, applied: 0, newest: 0 }

  action change = all {
    s.src < 3,
    s' = { ...s, src: s.src + 1,
           pending: if (GUARD == "serial-drop" and running) s.pending
                    else if (GUARD == "serial-rerun") 1
                    else s.pending + 1 },
  }

  action start = {
    nondet k = WORKERS.oneOf()
    all {
      s.pending > 0, s.w.get(k).phase == "free",
      serial implies not(running),
      s' = { ...s, pending: s.pending - 1, ticket: s.ticket + 1,
             w: s.w.set(k, { phase: "readLo", lo: 0, hi: 0, ticket: s.ticket + 1 }) },
    }
  }

  action readLo = {
    nondet k = WORKERS.oneOf()
    val me = s.w.get(k)
    all {
      me.phase == "readLo",
      s' = { ...s, w: s.w.set(k,
        if (SAME_MOMENT) { ...me, phase: "publish", lo: s.src, hi: s.src }
        else { ...me, phase: "readHi", lo: s.src }) },
    }
  }

  action readHi = {
    nondet k = WORKERS.oneOf()
    val me = s.w.get(k)
    all { me.phase == "readHi", s' = { ...s, w: s.w.set(k, { ...me, phase: "publish", hi: s.src }) } }
  }

  action swap = {
    nondet k = WORKERS.oneOf()
    val me = s.w.get(k)
    val allowed =
      if (GUARD == "start-order") me.ticket > s.applied
      else if (GUARD == "version") me.hi >= s.hi
      else true
    all {
      me.phase == "publish",
      s' = if (allowed)
             { ...s, lo: me.lo, hi: me.hi, applied: me.ticket, w: s.w.set(k, FREE),
               newest: if (me.hi > s.newest) me.hi else s.newest }
           else { ...s, w: s.w.set(k, FREE) },
    }
  }

  action step = any { change, start, readLo, readHi, swap, s' = s }

  // ───────────── 规则 ─────────────

  /// 落地时要定的事：合进一份里的几层是同一时刻的。
  val mergedFromOneMoment = s.lo == s.hi

  /// R15 要补的：旧的合并结果不能盖掉新的。
  val neverGoesBack = s.hi >= s.newest

  /// R15 要补的：都忙完了、没有待处理的通知时，生效的就是来源现在的内容。
  val latestEventuallyApplied = (not(running) and s.pending == 0) implies (s.hi == s.src and s.lo == s.src)

  val allRules = and { mergedFromOneMoment, neverGoesBack, latestEventuallyApplied }
}

// 全做对：同时只做一个，中途来的通知做完补做。
module S50_reload_rerun_ok {
  import ConcurrentReload(
    SAME_MOMENT = true,
    GUARD = "serial-rerun").*
}
// 全做对：两层同一时刻读，旧版本不许盖新版本。
module S50_reload_version_ok {
  import ConcurrentReload(
    SAME_MOMENT = true,
    GUARD = "version").*
}
// 两层分两次读。
module S50_reload_split_read {
  import ConcurrentReload(
    SAME_MOMENT = false,
    GUARD = "serial-rerun").*
}
// 各做各的，做完就换。
module S50_reload_unguarded {
  import ConcurrentReload(
    SAME_MOMENT = true,
    GUARD = "none").*
}
// 按开始先后编号挡旧结果：后开始的那次可能读得更早，仍能盖掉先开始、后读到的新内容。
module S50_reload_start_order {
  import ConcurrentReload(
    SAME_MOMENT = true,
    GUARD = "start-order").*
}
// 同时只做一个，忙时的通知丢掉。
module S50_reload_serial_drop {
  import ConcurrentReload(
    SAME_MOMENT = true,
    GUARD = "serial-drop").*
}

// ═════════════════════════════════════════════════════════════════════════════
// S52 对接方参数表之一：装表和接入
// ═════════════════════════════════════════════════════════════════════════════

module PeerBind {

  // 一行是一个对接方的整套参数。列只留几种有代表性的：
  //   gateway 必填列；sign 验签方式、keys 挂几把密钥（两列有搭配：rsa 最多 2 把）；
  //   fee 有缺省的列（不填取 3，范围 0..10）；secret 是引用名还是明文；extra 认不出的列。
  // 有一个预置行（公开参数），行可以在它上面只盖自己给了的项。

  type Entry = { id: int, key: str, usesPreset: bool, gateway: str, sign: str, keys: int, fee: int,
                 secret: str, extra: bool }
  type Column = { name: str, required: bool, hasDefault: bool }
  type Preset = { sign: str, keys: int }

  // ───────────── 业务填的：列定义、表、运行中要加的行（扩展点） ─────────────

  const COLUMNS: Set[Column]
  const TABLE: List[Entry]          // id 从 1 起按位置编号
  const ADDS: Set[Entry]            // 运行中加进来的行，id 用 9

  // ───────────── 落地时要定的事 ─────────────

  // 查不到行："reject" 拒绝 | "default-row" 套一个缺省行 | "first-row" 套别家的行
  const ON_MISS: str
  // 行在哪儿查："load" 装表时整表查完再启用 | "first-use" 第一次用到才查 | "never" 不查
  const VALIDATE_AT: str
  const DUP_CHECK: bool             // 装表时查重键
  const COMBO_CHECK: bool           // 查几列之间的搭配
  const CHECK_AFTER_OVERRIDE: bool  // 查的是盖完覆盖的整行；false 只查预置底稿
  const SECRET_CHECK: bool          // 密钥列里出现明文算错
  const REPORT_ALL: bool            // 错误一次列全
  const COPY_ON_OVERRIDE: bool      // 在预置行的副本上盖；false 直接改预置行
  const OWN_FIRST: bool             // 行里自己给的值优先于预置
  const RUNTIME_CHECK: bool         // 运行中加行走同一套检查
  const BRANCH_ON_KEY: bool         // 流程代码里有按对接方名字走的分支

  pure val PRESET: Preset = { sign: "rsa", keys: 1 }
  pure val NOPRESET: Preset = { sign: "", keys: -1 }
  pure val DEFAULT_FEE = 3
  pure val ASKED = Set("a", "b", "ghost")      // ghost 是没登记过的来源

  pure val NOROW: Entry = { id: 0, key: "", usesPreset: false, gateway: "", sign: "", keys: -1, fee: -1,
                            secret: "ref", extra: false }
  pure val FALLBACK: Entry = { ...NOROW, gateway: "gw-default", sign: "hmac", keys: 1, fee: 0 }

  // ───────────── 合成一行：预置打底，行里给了的项盖上去 ─────────────

  pure def pickS(own: str, base: str, ownFirst: bool): str =
    if (ownFirst) (if (own != "") own else base) else (if (base != "") base else own)
  pure def pickI(own: int, base: int, ownFirst: bool): int =
    if (ownFirst) (if (own != -1) own else base) else (if (base != -1) base else own)

  pure def compose(e: Entry, base: Preset, ownFirst: bool): Entry =
    { ...e, sign: pickS(e.sign, base.sign, ownFirst), keys: pickI(e.keys, base.keys, ownFirst),
      fee: if (e.fee == -1) DEFAULT_FEE else e.fee }

  // 一行本身有哪些毛病（把全部检查都做上时）
  pure def faults(r: Entry): Set[str] =
    Set("missing", "range", "combo", "unknown", "secret").filter(w => or {
      w == "missing" and r.gateway == "",
      w == "range" and (r.fee > 10 or r.keys < 1 or r.keys > 3 or not(Set("rsa", "hmac").contains(r.sign))),
      w == "combo" and r.sign == "rsa" and r.keys > 2,
      w == "unknown" and r.extra,
      w == "secret" and r.secret == "plain",
    })

  // 这套落地实际查出来的毛病
  pure def found(r: Entry): Set[str] =
    faults(r).filter(w => (w != "combo" or COMBO_CHECK) and (w != "secret" or SECRET_CHECK))

  // 装表：按表里的次序一行一行合成。不抄副本时，前一行的覆盖会留在预置行上。
  type Built = { preset: Preset, rows: List[Entry], views: List[Entry] }

  pure val built: Built = TABLE.foldl({ preset: PRESET, rows: List(), views: List() }, (acc, e) => {
    val base = if (e.usesPreset) acc.preset else NOPRESET
    val row = compose(e, base, OWN_FIRST)
    // 查的是哪一份：盖完的整行，还是只有预置底稿
    val view = if (CHECK_AFTER_OVERRIDE or not(e.usesPreset)) row
               else { ...row, sign: PRESET.sign, keys: PRESET.keys }
    val kept = if (COPY_ON_OVERRIDE or not(e.usesPreset)) acc.preset
               else { sign: row.sign, keys: row.keys }
    { preset: kept, rows: acc.rows.append(row), views: acc.views.append(view) }
  })

  pure val ROWS: Set[Entry] = built.rows.indices().map(i => built.rows[i])

  pure def dupIn(rows: Set[Entry], r: Entry): bool =
    rows.exists(o => o.id != r.id and o.key == r.key)

  // 装表时报得出的坏行
  pure val detected: Set[int] =
    built.views.indices()
      .filter(i => found(built.views[i]) != Set() or (DUP_CHECK and dupIn(ROWS, built.views[i])))
      .map(i => built.views[i].id)

  pure val reported: Set[int] =
    if (REPORT_ALL) detected
    else detected.filter(i => detected.forall(j => i <= j))

  // 真正的坏行（和落地选择无关）
  pure val badIds: Set[int] = ROWS.filter(r => faults(r) != Set() or dupIn(ROWS, r)).map(r => r.id)

  // ───────────── 状态 ─────────────

  type Out = { sign: str, fee: int }
  type State = {
    phase: str,               // "new" | "up" | "failed"
    live: Set[Entry],
    presetNow: Preset,
    errors: Set[int],
    added: bool,
    req: str,                 // "idle" | "served" | "rejected"
    asked: str, row: Entry, out: Out,
  }

  var s: State

  action init = s' = {
    phase: "new", live: Set(), presetNow: PRESET, errors: Set(), added: false,
    req: "idle", asked: "", row: NOROW, out: { sign: "", fee: 0 },
  }

  action load = all {
    s.phase == "new",
    s' = if (VALIDATE_AT == "load" and detected != Set())
           { ...s, phase: "failed", errors: reported, presetNow: built.preset }
         else { ...s, phase: "up", live: ROWS, presetNow: built.preset },
  }

  action addRow = {
    nondet e = ADDS.oneOf()
    val row = compose(e, if (e.usesPreset) PRESET else NOPRESET, true)
    val pass = found(row) == Set() and not(dupIn(s.live, row))
    all {
      s.phase == "up", not(s.added),
      s' = if (not(RUNTIME_CHECK) or pass) { ...s, added: true, live: s.live.union(Set(row)) }
           else { ...s, added: true },
    }
  }

  // 流程：正常只读行里的参数
  pure def flow(k: str, r: Entry): Out =
    if (BRANCH_ON_KEY and k == "a") { sign: "hmac", fee: r.fee } else { sign: r.sign, fee: r.fee }

  pure def onMiss(live: Set[Entry]): Set[Entry] =
    if (ON_MISS == "default-row") Set(FALLBACK)
    else if (ON_MISS == "first-row" and live != Set()) live.filter(r => live.forall(o => r.id <= o.id))
    else Set(NOROW)

  action request = {
    nondet k = ASKED.oneOf()
    val hit = s.live.filter(r => r.key == k)
    nondet r = (if (hit != Set()) hit else onMiss(s.live)).oneOf()
    val refused = r == NOROW or (VALIDATE_AT == "first-use" and found(r) != Set())
    all {
      s.phase == "up", s.req == "idle",
      s' = if (refused) { ...s, req: "rejected", asked: k }
           else { ...s, req: "served", asked: k, row: r, out: flow(k, r) },
    }
  }

  action step = any { load, addRow, request, s' = s }

  // ───────────── 规则 ─────────────

  /// R1、R3、R5、R11，启动时查：必填列不带缺省、列名和键不重复、每一行合成后都过。
  val wellFormed = and {
    COLUMNS.forall(c => c.required implies not(c.hasDefault)),
    COLUMNS.forall(c => COLUMNS.forall(d => c.name == d.name implies c == d)),
    TABLE.indices().forall(i => TABLE[i].id == i + 1),
    TABLE.indices().forall(i => TABLE.indices().forall(j => i != j implies TABLE[i].key != TABLE[j].key)),
    TABLE.indices().forall(i =>
      faults(compose(TABLE[i], if (TABLE[i].usesPreset) PRESET else NOPRESET, true)) == Set()),
  }

  /// R3：启用着的表里，一个键只有一行。
  val liveKeysUnique = s.live.forall(r => not(dupIn(s.live, r)))

  /// R4：办了业务的请求，用的是它自己那个键的行。没有行就接不进来。
  val onlyOwnRowServes = s.req == "served" implies (s.row.key == s.asked and s.live.contains(s.row))

  /// R5：进了流程的行是整行校验过的。
  val servedRowsChecked = s.req == "served" implies faults(s.row) == Set()

  /// R5、R12：通过了才启用，启用着的表里没有坏行。
  val enabledTableChecked = s.live.filter(r => r.id != 9).forall(r => faults(r) == Set())

  /// R12：装表失败时，坏行一次列全。
  val peerProblemsReported = s.phase == "failed" implies s.errors == badIds

  /// R11：启用着的行里没有密钥明文（打印整行时就看不到）。
  val noPlaintextSecret = s.live.forall(r => r.secret != "plain")

  /// R6：同样的行内容，换一个键名，流程的结果不变。
  val keyNameIrrelevant = s.req == "served" implies ASKED.forall(k => flow(k, s.row) == s.out)

  /// R7：预置行没有被哪一家的覆盖改掉。
  val presetUntouched = s.presetNow == PRESET

  /// R8：行里自己给了的项用自己的，没给的用预置的。
  val ownValuesWin = s.live.filter(r => r.id != 9).forall(r => {
    val e = TABLE[r.id - 1]
    r == compose(e, if (e.usesPreset) PRESET else NOPRESET, true)
  })

  /// R10：运行中加进来的行，和装表时过同样的检查。
  val runtimeRowsChecked =
    s.live.filter(r => r.id == 9).forall(r => faults(r) == Set() and not(dupIn(s.live, r)))

  val allRules = and {
    liveKeysUnique, onlyOwnRowServes, servedRowsChecked, enabledTableChecked, peerProblemsReported,
    noPlaintextSecret, keyNameIrrelevant, presetUntouched, ownValuesWin, runtimeRowsChecked,
  }
}

// 业务填的表：好的一份和几份填错的。
module PeerData {
  pure val COLS = Set(
    { name: "gateway", required: true, hasDefault: false },
    { name: "sign", required: true, hasDefault: false },
    { name: "fee", required: false, hasDefault: true })
  pure val COLS_REQUIRED_WITH_DEFAULT = Set({ name: "gateway", required: true, hasDefault: true })

  // 甲：用预置，什么都不盖。乙：在预置上盖成 hmac、2 把。
  pure val A = { id: 1, key: "a", usesPreset: true, gateway: "gw-a", sign: "", keys: -1, fee: -1,
                 secret: "ref", extra: false }
  pure val B = { id: 2, key: "b", usesPreset: true, gateway: "gw-b", sign: "hmac", keys: 2, fee: 5,
                 secret: "ref", extra: false }
  pure val GOOD = List(A, B)
  // 覆盖方在前：不抄副本时，后面那行会拿到它盖过的预置
  pure val GOOD_B_FIRST = List({ ...B, id: 1 }, { ...A, id: 2 })
  // 两行都坏：缺必填列；覆盖出一个违反搭配的值（rsa 挂 3 把）
  pure val TWO_BAD = List({ ...A, gateway: "" }, { ...B, sign: "", keys: 3 })
  // 只有一行坏，坏在搭配上：单列都在范围内
  pure val COMBO_BAD = List(A, { ...B, sign: "", keys: 3 })
  pure val DUP = List(A, { ...B, key: "a" })
  pure val PLAIN = List(A, { ...B, secret: "plain" })

  pure val NEW_GOOD = { id: 9, key: "c", usesPreset: true, gateway: "gw-c", sign: "", keys: -1, fee: -1,
                        secret: "ref", extra: false }
  pure val NEW_BAD = { ...NEW_GOOD, keys: 3 }
  pure val ADD_GOOD = Set(NEW_GOOD)
  pure val ADD_ANY = Set(NEW_GOOD, NEW_BAD, { ...NEW_GOOD, key: "a" })
}

// 全做对，业务填的表也对。
module S52_ok {
  import PeerData.*
  import PeerBind(
    COLUMNS = COLS,
    TABLE = GOOD,
    ADDS = ADD_ANY,
    ON_MISS = "reject",
    VALIDATE_AT = "load",
    DUP_CHECK = true,
    COMBO_CHECK = true,
    CHECK_AFTER_OVERRIDE = true,
    SECRET_CHECK = true,
    REPORT_ALL = true,
    COPY_ON_OVERRIDE = true,
    OWN_FIRST = true,
    RUNTIME_CHECK = true,
    BRANCH_ON_KEY = false).*
}
// 全做对，业务交上来的表有两行坏：整张不启用，两行一次报出。
module S52_ok_bad_input {
  import PeerData.*
  import PeerBind(
    COLUMNS = COLS,
    TABLE = TWO_BAD,
    ADDS = ADD_ANY,
    ON_MISS = "reject",
    VALIDATE_AT = "load",
    DUP_CHECK = true,
    COMBO_CHECK = true,
    CHECK_AFTER_OVERRIDE = true,
    SECRET_CHECK = true,
    REPORT_ALL = true,
    COPY_ON_OVERRIDE = true,
    OWN_FIRST = true,
    RUNTIME_CHECK = true,
    BRANCH_ON_KEY = false).*
}
// 查不到行时套一个缺省行。
module S52_default_row {
  import PeerData.*
  import PeerBind(
    COLUMNS = COLS,
    TABLE = GOOD,
    ADDS = ADD_ANY,
    ON_MISS = "default-row",
    VALIDATE_AT = "load",
    DUP_CHECK = true,
    COMBO_CHECK = true,
    CHECK_AFTER_OVERRIDE = true,
    SECRET_CHECK = true,
    REPORT_ALL = true,
    COPY_ON_OVERRIDE = true,
    OWN_FIRST = true,
    RUNTIME_CHECK = true,
    BRANCH_ON_KEY = false).*
}
// 查不到行时套别家的行。
module S52_first_row {
  import PeerData.*
  import PeerBind(
    COLUMNS = COLS,
    TABLE = GOOD,
    ADDS = ADD_ANY,
    ON_MISS = "first-row",
    VALIDATE_AT = "load",
    DUP_CHECK = true,
    COMBO_CHECK = true,
    CHECK_AFTER_OVERRIDE = true,
    SECRET_CHECK = true,
    REPORT_ALL = true,
    COPY_ON_OVERRIDE = true,
    OWN_FIRST = true,
    RUNTIME_CHECK = true,
    BRANCH_ON_KEY = false).*
}
// 第一次用到某一行时才查它。
module S52_first_use {
  import PeerData.*
  import PeerBind(
    COLUMNS = COLS,
    TABLE = TWO_BAD,
    ADDS = ADD_ANY,
    ON_MISS = "reject",
    VALIDATE_AT = "first-use",
    DUP_CHECK = true,
    COMBO_CHECK = true,
    CHECK_AFTER_OVERRIDE = true,
    SECRET_CHECK = true,
    REPORT_ALL = true,
    COPY_ON_OVERRIDE = true,
    OWN_FIRST = true,
    RUNTIME_CHECK = true,
    BRANCH_ON_KEY = false).*
}
// 装表不查，用时也不查。
module S52_no_validate {
  import PeerData.*
  import PeerBind(
    COLUMNS = COLS,
    TABLE = TWO_BAD,
    ADDS = ADD_ANY,
    ON_MISS = "reject",
    VALIDATE_AT = "never",
    DUP_CHECK = true,
    COMBO_CHECK = true,
    CHECK_AFTER_OVERRIDE = true,
    SECRET_CHECK = true,
    REPORT_ALL = true,
    COPY_ON_OVERRIDE = true,
    OWN_FIRST = true,
    RUNTIME_CHECK = true,
    BRANCH_ON_KEY = false).*
}
// 只查单列，不查搭配。
module S52_no_combo {
  import PeerData.*
  import PeerBind(
    COLUMNS = COLS,
    TABLE = COMBO_BAD,
    ADDS = ADD_ANY,
    ON_MISS = "reject",
    VALIDATE_AT = "load",
    DUP_CHECK = true,
    COMBO_CHECK = false,
    CHECK_AFTER_OVERRIDE = true,
    SECRET_CHECK = true,
    REPORT_ALL = true,
    COPY_ON_OVERRIDE = true,
    OWN_FIRST = true,
    RUNTIME_CHECK = true,
    BRANCH_ON_KEY = false).*
}
// 覆盖之前查预置底稿，覆盖后的值没查。
module S52_check_preset_only {
  import PeerData.*
  import PeerBind(
    COLUMNS = COLS,
    TABLE = COMBO_BAD,
    ADDS = ADD_ANY,
    ON_MISS = "reject",
    VALIDATE_AT = "load",
    DUP_CHECK = true,
    COMBO_CHECK = true,
    CHECK_AFTER_OVERRIDE = false,
    SECRET_CHECK = true,
    REPORT_ALL = true,
    COPY_ON_OVERRIDE = true,
    OWN_FIRST = true,
    RUNTIME_CHECK = true,
    BRANCH_ON_KEY = false).*
}
// 碰到第一行坏的就停。
module S52_report_first {
  import PeerData.*
  import PeerBind(
    COLUMNS = COLS,
    TABLE = TWO_BAD,
    ADDS = ADD_ANY,
    ON_MISS = "reject",
    VALIDATE_AT = "load",
    DUP_CHECK = true,
    COMBO_CHECK = true,
    CHECK_AFTER_OVERRIDE = true,
    SECRET_CHECK = true,
    REPORT_ALL = false,
    COPY_ON_OVERRIDE = true,
    OWN_FIRST = true,
    RUNTIME_CHECK = true,
    BRANCH_ON_KEY = false).*
}
// 装表不查重键。
module S52_no_dup_check {
  import PeerData.*
  import PeerBind(
    COLUMNS = COLS,
    TABLE = DUP,
    ADDS = ADD_ANY,
    ON_MISS = "reject",
    VALIDATE_AT = "load",
    DUP_CHECK = false,
    COMBO_CHECK = true,
    CHECK_AFTER_OVERRIDE = true,
    SECRET_CHECK = true,
    REPORT_ALL = true,
    COPY_ON_OVERRIDE = true,
    OWN_FIRST = true,
    RUNTIME_CHECK = true,
    BRANCH_ON_KEY = false).*
}
// 业务把密钥明文填进了行，框架不查。
module S52_plain_secret {
  import PeerData.*
  import PeerBind(
    COLUMNS = COLS,
    TABLE = PLAIN,
    ADDS = ADD_ANY,
    ON_MISS = "reject",
    VALIDATE_AT = "load",
    DUP_CHECK = true,
    COMBO_CHECK = true,
    CHECK_AFTER_OVERRIDE = true,
    SECRET_CHECK = false,
    REPORT_ALL = true,
    COPY_ON_OVERRIDE = true,
    OWN_FIRST = true,
    RUNTIME_CHECK = true,
    BRANCH_ON_KEY = false).*
}
// 流程代码里写了「如果是甲家」。
module S52_branch_on_key {
  import PeerData.*
  import PeerBind(
    COLUMNS = COLS,
    TABLE = GOOD,
    ADDS = ADD_ANY,
    ON_MISS = "reject",
    VALIDATE_AT = "load",
    DUP_CHECK = true,
    COMBO_CHECK = true,
    CHECK_AFTER_OVERRIDE = true,
    SECRET_CHECK = true,
    REPORT_ALL = true,
    COPY_ON_OVERRIDE = true,
    OWN_FIRST = true,
    RUNTIME_CHECK = true,
    BRANCH_ON_KEY = true).*
}
// 覆盖直接改在预置行上。
module S52_patch_preset {
  import PeerData.*
  import PeerBind(
    COLUMNS = COLS,
    TABLE = GOOD_B_FIRST,
    ADDS = ADD_ANY,
    ON_MISS = "reject",
    VALIDATE_AT = "load",
    DUP_CHECK = true,
    COMBO_CHECK = true,
    CHECK_AFTER_OVERRIDE = true,
    SECRET_CHECK = true,
    REPORT_ALL = true,
    COPY_ON_OVERRIDE = false,
    OWN_FIRST = true,
    RUNTIME_CHECK = true,
    BRANCH_ON_KEY = false).*
}
// 预置值盖过了使用者自己填的值。
module S52_preset_wins {
  import PeerData.*
  import PeerBind(
    COLUMNS = COLS,
    TABLE = GOOD,
    ADDS = ADD_ANY,
    ON_MISS = "reject",
    VALIDATE_AT = "load",
    DUP_CHECK = true,
    COMBO_CHECK = true,
    CHECK_AFTER_OVERRIDE = true,
    SECRET_CHECK = true,
    REPORT_ALL = true,
    COPY_ON_OVERRIDE = true,
    OWN_FIRST = false,
    RUNTIME_CHECK = true,
    BRANCH_ON_KEY = false).*
}
// 运行中加行不走装表那套检查。
module S52_add_unchecked {
  import PeerData.*
  import PeerBind(
    COLUMNS = COLS,
    TABLE = GOOD,
    ADDS = ADD_ANY,
    ON_MISS = "reject",
    VALIDATE_AT = "load",
    DUP_CHECK = true,
    COMBO_CHECK = true,
    CHECK_AFTER_OVERRIDE = true,
    SECRET_CHECK = true,
    REPORT_ALL = true,
    COPY_ON_OVERRIDE = true,
    OWN_FIRST = true,
    RUNTIME_CHECK = false,
    BRANCH_ON_KEY = false).*
}
// 业务给必填列配了缺省。
module S52_bad_required {
  import PeerData.*
  import PeerBind(
    COLUMNS = COLS_REQUIRED_WITH_DEFAULT,
    TABLE = GOOD,
    ADDS = ADD_GOOD,
    ON_MISS = "reject",
    VALIDATE_AT = "load",
    DUP_CHECK = true,
    COMBO_CHECK = true,
    CHECK_AFTER_OVERRIDE = true,
    SECRET_CHECK = true,
    REPORT_ALL = true,
    COPY_ON_OVERRIDE = true,
    OWN_FIRST = true,
    RUNTIME_CHECK = true,
    BRANCH_ON_KEY = false).*
}
// 业务填了两行同一个键。
module S52_bad_dup {
  import PeerData.*
  import PeerBind(
    COLUMNS = COLS,
    TABLE = DUP,
    ADDS = ADD_GOOD,
    ON_MISS = "reject",
    VALIDATE_AT = "load",
    DUP_CHECK = true,
    COMBO_CHECK = true,
    CHECK_AFTER_OVERRIDE = true,
    SECRET_CHECK = true,
    REPORT_ALL = true,
    COPY_ON_OVERRIDE = true,
    OWN_FIRST = true,
    RUNTIME_CHECK = true,
    BRANCH_ON_KEY = false).*
}

// ═════════════════════════════════════════════════════════════════════════════
// S52 对接方参数表之二：运行中刷新、在途请求、多实例、重启
// ═════════════════════════════════════════════════════════════════════════════

module PeerRefresh {

  // 两家对接方 a、b。表的来源依次出三版（一行的内容用数字代表，0 是没有这一行，9 是坏行）：
  //   第 1 版  a=1 b=1
  //   第 2 版  a=2 b=9   一行改了、一行填错了，整张应当不启用
  //   第 3 版  a=3 b=0   b 下线
  // 两台实例。一笔业务分两步：发出去（取行），回调回来（再用行）。

  // ───────────── 落地时要定的事 ─────────────

  const WHOLE_SWAP: bool       // 新表查过了整张换上；false 是查一行换一行
  const CLEAR_ON_FAIL: bool    // 刷新失败时清空旧表；false 是留着
  // 在途请求跨了换表或删行："keep-ref" 用进来时取到的那份引用 | "version" 单据记版本号、旧版本留着
  //   "reject" 行变了或没了就明确拒绝 | "refetch" 回调时重新取行
  const INFLIGHT: str
  const CROSS_NODE: bool       // 回调会不会落到另一台实例
  const SHARED: bool           // 各实例读同一份表；false 是各装各的
  // 启动时来源取不到或新表不过："refuse" 不启动 | "last-good" 用上次落盘的 | "builtin" 用随程序带的第 1 版
  const BOOT_FALLBACK: str
  const PERSIST_FIRST: bool    // 上次成功的版本先落盘后启用
  const CRASHES: int           // 进程最多死几次

  pure val NODES = Set(1, 2)

  type Table = { a: int, b: int }
  pure val EMPTY: Table = { a: 0, b: 0 }
  pure def version(v: int): Table =
    if (v == 1) { a: 1, b: 1 } else if (v == 2) { a: 2, b: 9 } else if (v == 3) { a: 3, b: 0 } else EMPTY
  pure def valid(v: int): bool = version(v).b != 9
  pure def cell(t: Table, k: str): int = if (k == "a") t.a else t.b

  type Node = {
    table: Table, ver: int,     // 启用着的表；ver 是完整启用过的版本
    up: bool,
    disk: int,                  // 落盘的版本
    pend: int,                  // 换表的两步之间
    half: int,                  // 一行一行换到一半时的目标版本
    removed: bool,              // 事实：这台（或这份共享表）启用过「b 已下线」
  }
  type Req = { phase: str, key: str, node: int, row: int, ver: int, memLost: bool, used: int }
  type State = { src: int, srcUp: bool, node: int -> Node, req: Req, crashes: int }

  var s: State

  // 谁持有表：共享时只有一份，记在 1 号上
  pure def holder(n: int): int = if (SHARED) 1 else n
  pure val HOLDERS = NODES.map(n => holder(n))

  action init = s' = {
    src: 1, srcUp: true,
    node: NODES.mapBy(n => { table: version(1), ver: 1, up: true, disk: 1, pend: 0, half: 0, removed: false }),
    req: { phase: "idle", key: "", node: 0, row: 0, ver: 0, memLost: false, used: 0 },
    crashes: CRASHES,
  }

  action publish = all { s.src < 3, s' = { ...s, src: s.src + 1 } }
  action sourceFlaps = s' = { ...s, srcUp: not(s.srcUp) }

  pure def enable(x: Node, v: int): Node =
    { ...x, table: version(v), ver: v, up: true, removed: x.removed or version(v).b == 0 }

  // 换表第一步。先落盘：写盘；后落盘：启用。
  pure def begin(x: Node, v: int): Node =
    if (PERSIST_FIRST) { ...x, disk: v, pend: v } else { ...enable(x, v), pend: v }
  // 第二步
  pure def finish(x: Node): Node =
    if (PERSIST_FIRST) { ...enable(x, x.pend), pend: 0 } else { ...x, disk: x.pend, pend: 0 }

  pure def withNode(st: State, h: int, x: Node): State = { ...st, node: st.node.set(h, x) }

  action refresh = {
    nondet h = HOLDERS.oneOf()
    val x = s.node.get(h)
    val ok = s.srcUp and valid(s.src)
    all {
      x.up, x.pend == 0, x.half == 0,
      not(s.srcUp) or s.src > x.ver,
      s' = if (not(WHOLE_SWAP) and s.srcUp)
             withNode(s, h, { ...x, table: { ...x.table, a: version(s.src).a }, half: s.src })
           else if (ok) withNode(s, h, begin(x, s.src))
           else if (CLEAR_ON_FAIL) withNode(s, h, { ...x, table: EMPTY, ver: 0 })
           else s,
    }
  }

  // 一行一行换：换第二行时才发现它是坏的
  action refreshNextRow = {
    nondet h = HOLDERS.oneOf()
    val x = s.node.get(h)
    val t = version(x.half)
    all {
      x.half != 0,
      s' = if (valid(x.half))
             withNode(s, h, begin({ ...x, half: 0 }, x.half))
           else if (CLEAR_ON_FAIL) withNode(s, h, { ...x, table: EMPTY, ver: 0, half: 0 })
           else withNode(s, h, { ...x, half: 0 }),
    }
  }

  action persistStep = {
    nondet h = HOLDERS.oneOf()
    all { s.node.get(h).pend != 0, s' = withNode(s, h, finish(s.node.get(h))) }
  }

  // 进程死掉：内存里的表和在途请求手上的引用都没了。共享表在进程外面，不受影响。
  action crash = {
    nondet n = NODES.oneOf()
    val x = s.node.get(n)
    val down = { ...x, table: EMPTY, ver: 0, up: false, pend: 0, half: 0 }
    val lost = s.req.phase == "sent" and s.req.node == n
    all {
      s.crashes > 0,
      s' = { ...s, crashes: s.crashes - 1, req: { ...s.req, memLost: s.req.memLost or lost },
             node: if (SHARED) s.node else s.node.set(n, down) },
    }
  }

  action boot = {
    nondet n = NODES.oneOf()
    val x = s.node.get(n)
    val from =
      if (s.srcUp and valid(s.src)) s.src
      else if (BOOT_FALLBACK == "last-good") x.disk
      else if (BOOT_FALLBACK == "builtin") 1
      else 0
    all {
      not(x.up), from != 0,
      s' = withNode(s, n, if (from == s.src and s.srcUp) begin({ ...x, up: true }, from) else enable(x, from)),
    }
  }

  def tableOf(n: int): Table = s.node.get(holder(n)).table

  action send = {
    nondet n = NODES.oneOf()
    nondet k = Set("a", "b").oneOf()
    val x = s.node.get(holder(n))
    val r = cell(x.table, k)
    all {
      s.req.phase == "idle", x.up, x.half == 0, x.pend == 0, r != 0, r != 9,
      s' = { ...s, req: { ...s.req, phase: "sent", key: k, node: n, row: r, ver: x.ver } },
    }
  }

  action callback = {
    nondet m = NODES.oneOf()
    val q = s.req
    val x = s.node.get(holder(m))
    val cur = cell(x.table, q.key)
    val hasRef = m == q.node and not(q.memLost)
    val used =
      if (INFLIGHT == "keep-ref" and hasRef) q.row
      else if (INFLIGHT == "version") cell(version(q.ver), q.key)
      else cur
    val refused = INFLIGHT == "reject" and cur != q.row
    all {
      q.phase == "sent", CROSS_NODE or m == q.node, x.up, x.half == 0, x.pend == 0,
      s' = { ...s, req: { ...q, used: used,
                          phase: if (refused) "rejected" else if (used == 0) "lost" else "done" } },
    }
  }

  action step = any {
    publish, sourceFlaps, refresh, refreshNextRow, persistStep, crash, boot, send, callback, s' = s,
  }

  // ───────────── 规则 ─────────────

  /// R12：任何时候启用着的都是某一版查过的整张表（或者空的），没有新旧掺半。
  val wholeCheckedTable =
    NODES.forall(n => Set(EMPTY, version(1), version(3)).contains(tableOf(n)))

  /// R12：刷新不过，旧表照常可用。a 在每一版里都在，所以在跑的实例总认得它。
  val oldTableSurvives = NODES.forall(n => s.node.get(holder(n)).up implies tableOf(n).a != 0)

  /// R13：删行之后挡得住，重启也不会把下线的一家放回来。
  val deletedStaysDeleted =
    NODES.forall(n => s.node.get(holder(n)).removed implies tableOf(n).b == 0)

  /// 落地时要定的事（多实例）：在跑的实例看到同一张表。
  val sameTableEverywhere =
    (s.node.get(holder(1)).up and s.node.get(holder(2)).up) implies tableOf(1) == tableOf(2)

  /// R7、R13：办完的请求，从头到尾用的是同一行。
  val oneRowPerRequest = s.req.phase == "done" implies s.req.used == s.req.row

  /// R13：在途请求要么办完、要么明确拒绝，不会走到一半发现没有行可用。
  val inflightSettled = s.req.phase != "lost"

  val allRules = and {
    wholeCheckedTable, oldTableSurvives, deletedStaysDeleted, sameTableEverywhere,
    oneRowPerRequest, inflightSettled,
  }
}

// 全做对：整张换、失败留旧表、各实例读同一份、单据记版本号。
module S52_refresh_ok {
  import PeerRefresh(
    WHOLE_SWAP = true,
    CLEAR_ON_FAIL = false,
    INFLIGHT = "version",
    CROSS_NODE = true,
    SHARED = true,
    BOOT_FALLBACK = "last-good",
    PERSIST_FIRST = true,
    CRASHES = 1).*
}
// 全做对的另一种：行变了或没了就明确拒绝。
module S52_reject_inflight {
  import PeerRefresh(
    WHOLE_SWAP = true,
    CLEAR_ON_FAIL = false,
    INFLIGHT = "reject",
    CROSS_NODE = true,
    SHARED = true,
    BOOT_FALLBACK = "last-good",
    PERSIST_FIRST = true,
    CRASHES = 1).*
}
// 进来时取引用用到底，回调在本进程、进程不死。
module S52_keep_ref_local {
  import PeerRefresh(
    WHOLE_SWAP = true,
    CLEAR_ON_FAIL = false,
    INFLIGHT = "keep-ref",
    CROSS_NODE = false,
    SHARED = true,
    BOOT_FALLBACK = "last-good",
    PERSIST_FIRST = true,
    CRASHES = 0).*
}
// 同样取引用，但进程重启过。
module S52_keep_ref_restart {
  import PeerRefresh(
    WHOLE_SWAP = true,
    CLEAR_ON_FAIL = false,
    INFLIGHT = "keep-ref",
    CROSS_NODE = false,
    SHARED = true,
    BOOT_FALLBACK = "last-good",
    PERSIST_FIRST = true,
    CRASHES = 1).*
}
// 同样取引用，但回调落在另一台实例。
module S52_keep_ref_cross {
  import PeerRefresh(
    WHOLE_SWAP = true,
    CLEAR_ON_FAIL = false,
    INFLIGHT = "keep-ref",
    CROSS_NODE = true,
    SHARED = true,
    BOOT_FALLBACK = "last-good",
    PERSIST_FIRST = true,
    CRASHES = 0).*
}
// 回调时按键重新取行。
module S52_refetch {
  import PeerRefresh(
    WHOLE_SWAP = true,
    CLEAR_ON_FAIL = false,
    INFLIGHT = "refetch",
    CROSS_NODE = true,
    SHARED = true,
    BOOT_FALLBACK = "last-good",
    PERSIST_FIRST = true,
    CRASHES = 1).*
}
// 新表查一行换一行。
module S52_row_by_row {
  import PeerRefresh(
    WHOLE_SWAP = false,
    CLEAR_ON_FAIL = false,
    INFLIGHT = "version",
    CROSS_NODE = true,
    SHARED = true,
    BOOT_FALLBACK = "last-good",
    PERSIST_FIRST = true,
    CRASHES = 1).*
}
// 刷新失败时把旧表清掉。
module S52_clear_on_fail {
  import PeerRefresh(
    WHOLE_SWAP = true,
    CLEAR_ON_FAIL = true,
    INFLIGHT = "version",
    CROSS_NODE = true,
    SHARED = true,
    BOOT_FALLBACK = "last-good",
    PERSIST_FIRST = true,
    CRASHES = 1).*
}
// 各实例各装各的表。
module S52_own_tables {
  import PeerRefresh(
    WHOLE_SWAP = true,
    CLEAR_ON_FAIL = false,
    INFLIGHT = "version",
    CROSS_NODE = true,
    SHARED = false,
    BOOT_FALLBACK = "last-good",
    PERSIST_FIRST = true,
    CRASHES = 1).*
}
// 各装各的；启动时装不出表就不启动。
module S52_own_refuse {
  import PeerRefresh(
    WHOLE_SWAP = true,
    CLEAR_ON_FAIL = false,
    INFLIGHT = "version",
    CROSS_NODE = true,
    SHARED = false,
    BOOT_FALLBACK = "refuse",
    PERSIST_FIRST = true,
    CRASHES = 1).*
}
// 各装各的；启动时装不出表就用随程序带的旧表。
module S52_own_builtin {
  import PeerRefresh(
    WHOLE_SWAP = true,
    CLEAR_ON_FAIL = false,
    INFLIGHT = "version",
    CROSS_NODE = true,
    SHARED = false,
    BOOT_FALLBACK = "builtin",
    PERSIST_FIRST = true,
    CRASHES = 1).*
}
// 各装各的；上次成功的版本先启用、后落盘。
module S52_persist_after_use {
  import PeerRefresh(
    WHOLE_SWAP = true,
    CLEAR_ON_FAIL = false,
    INFLIGHT = "version",
    CROSS_NODE = true,
    SHARED = false,
    BOOT_FALLBACK = "last-good",
    PERSIST_FIRST = false,
    CRASHES = 1).*
}

// ───────────── 检查清单：check.py 读这些行，逐条跑并和预期比对 ─────────────
// S24 操作定义表
// @check A_ok wellFormed ok static
// @check A_ok allRules ok
// @check B_missing_perm_check handlerOnlyAfterAllChecks violation
// @check B_missing_perm_check unknownAndPlaceholderRejected ok
// @check C_no_dedup mutatesAtMostOncePerIdemKey violation
// @check C_no_dedup handlerOnlyAfterAllChecks ok
// @check D_does_not_block_unknown unknownAndPlaceholderRejected violation
// @check D_does_not_block_unknown mutatesAtMostOncePerIdemKey ok
// @check E_bad_table wellFormed violation static
// S28 声明式字段表
// @check F_ok_shared wellFormed ok static
// @check F_ok_shared allRules ok
// @check F_leak_denylist noSensitiveLeak violation
// @check F_leak_denylist unknownFieldPolicy ok
// @check F_leak_denylist requiredFieldsEnforced ok
// @check F_leak_denylist internalMatchesInDirection ok
// @check G_drifted_but_allowlist_safe allRules ok
// @check H_unknown_not_enforced unknownFieldPolicy violation
// @check I_required_not_enforced requiredFieldsEnforced violation
// @check J_raw_passthrough internalMatchesInDirection violation
// @check K_bad_table wellFormed violation static
// S23 规则表
// @check L_ok wellFormed ok static
// @check L_ok allRules ok
// @check L_ok_all_mode allRules ok
// @check M_empty_table_ok defaultOnNoMatch ok
// @check M_empty_table_ok allRules ok
// @check N_no_default_fallback defaultOnNoMatch violation
// @check N_no_default_fallback oneVersionPerEval ok
// @check O_non_atomic_swap oneVersionPerEval violation
// @check P_swap_without_validation newTableValidatedBeforeLive violation
// @check Q_bad_old_table wellFormed violation static
// S05 例外表
// @check R_ok wellFormed ok static
// @check R_ok allRules ok
// @check S_override_creates_conflict noConflictEver violation
// @check S_override_creates_conflict onlyAllowedFlags ok
// @check T_override_arbitrary_flag onlyAllowedFlags violation
// @check U_bad_table wellFormed violation static
// S30 单一事实源
// @check V_ok_generated wellFormed ok static
// @check V_ok_generated allRules ok static
// @check W_enum_drift enumMatchesList violation static
// @check X_doc_drift docMatchesList violation static
// @check Y_names_drift namesMatchList violation static
// @check Z_bad_table wellFormed violation static
// S50 分层取值：一次合并
// @check S50_ok_num wellFormed ok static
// @check S50_ok_num allRules ok
// @check S50_ok_pair allRules ok
// @check S50_ok_flag allRules ok
// @check S50_origin_order originMatchesValue violation
// @check S50_origin_order highestGivenWins ok
// @check S50_zero_unset highestGivenWins violation
// @check S50_pads_defaults highestGivenWins violation
// @check S50_read_direct businessSeesResolved violation
// @check S50_no_cross crossCheckHolds violation
// @check S50_per_layer_check crossCheckHolds violation
// @check S50_per_layer_check validSettingsAccepted violation
// @check S50_always_yield highestGivenWins violation
// @check S50_always_error validSettingsAccepted violation
// @check S50_yield_unmarked originMatchesValue violation
// @check S50_no_name_check badNamesRejected violation
// @check S50_report_first allProblemsReported violation
// @check S50_no_writable_check onlyAllowedLayersWrite violation
// @check S50_no_together_check togetherFromOneLayer violation
// @check S50_fill_required requiredNeverMadeUp violation
// @check S50_bad_def wellFormed violation static
// S50 分层取值：取层、空批、重启
// @check S50_load_required_ok allRules ok
// @check S50_load_keep_ok allRules ok
// @check S50_load_keep_memory neverRollsBack ok
// @check S50_load_skip_no_restart neverRollsBack ok
// @check S50_load_skip_restart failureNotSilent ok
// @check S50_load_skip_restart neverRollsBack violation
// @check S50_load_skip_on_refresh neverRollsBack violation
// @check S50_load_error_as_absent failureNotSilent violation
// @check S50_load_error_as_absent requiredNeverRunsWithout violation
// @check S50_load_skip_unrecorded failureNotSilent violation
// @check S50_load_no_timeout fetchNeverHangs violation
// @check S50_load_no_range activeInRange violation
// @check S50_load_empty_is_failure deletionTakesEffect violation
// @check S50_load_empty_is_absent failureNotSilent violation
// @check S50_load_patch_in_place deletionTakesEffect violation
// @check S50_load_keep_memory_skip neverRollsBack violation
// @check S50_load_persist_after_use neverRollsBack violation
// S50 分层取值：换上与并发
// @check S50_swap_ok allRules ok
// @check S50_swap_ref_local allRules ok
// @check S50_swap_in_place neverHalfApplied violation
// @check S50_swap_no_validate invalidNeverVisible violation
// @check S50_swap_no_pin oneVersionPerOrder violation
// @check S50_swap_ref_cross oneVersionPerOrder violation
// @check S50_reload_rerun_ok allRules ok
// @check S50_reload_version_ok allRules ok
// @check S50_reload_split_read mergedFromOneMoment violation
// @check S50_reload_unguarded neverGoesBack violation
// @check S50_reload_unguarded latestEventuallyApplied violation
// @check S50_reload_start_order neverGoesBack violation
// @check S50_reload_serial_drop latestEventuallyApplied violation

// S52 对接方参数表：装表和接入
// @check S52_ok wellFormed ok static
// @check S52_ok allRules ok
// @check S52_ok_bad_input allRules ok
// @check S52_default_row onlyOwnRowServes violation
// @check S52_first_row onlyOwnRowServes violation
// @check S52_first_use enabledTableChecked violation
// @check S52_first_use servedRowsChecked ok
// @check S52_no_validate servedRowsChecked violation
// @check S52_no_combo enabledTableChecked violation
// @check S52_no_combo servedRowsChecked violation
// @check S52_check_preset_only enabledTableChecked violation
// @check S52_report_first peerProblemsReported violation
// @check S52_no_dup_check liveKeysUnique violation
// @check S52_plain_secret noPlaintextSecret violation
// @check S52_branch_on_key keyNameIrrelevant violation
// @check S52_patch_preset presetUntouched violation
// @check S52_patch_preset ownValuesWin violation
// @check S52_preset_wins ownValuesWin violation
// @check S52_add_unchecked runtimeRowsChecked violation
// @check S52_bad_required wellFormed violation static
// @check S52_bad_dup wellFormed violation static
// S52 对接方参数表：刷新、在途请求、多实例、重启
// @check S52_refresh_ok allRules ok
// @check S52_reject_inflight allRules ok
// @check S52_keep_ref_local oneRowPerRequest ok
// @check S52_keep_ref_restart oneRowPerRequest violation
// @check S52_keep_ref_cross oneRowPerRequest violation
// @check S52_refetch oneRowPerRequest violation
// @check S52_refetch inflightSettled violation
// @check S52_row_by_row wholeCheckedTable violation
// @check S52_clear_on_fail oldTableSurvives violation
// @check S52_own_tables sameTableEverywhere violation
// @check S52_own_tables deletedStaysDeleted ok
// @check S52_own_tables wholeCheckedTable ok
// @check S52_own_refuse deletedStaysDeleted ok
// @check S52_own_refuse wholeCheckedTable ok
// @check S52_own_builtin deletedStaysDeleted violation
// @check S52_persist_after_use deletedStaysDeleted violation
