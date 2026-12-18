// -*- mode: Bluespec; -*-
// 构形 X03「表驱动」的形式化描述。五个变体各一个模块：
//   OperationTable   S24 操作定义表（一行是一个对外的操作）
//   FieldTable       S28 声明式字段表（一行是一个字段）
//   RuleTable        S23 规则表（一行是一条「条件→动作」的规则）
//   QuirkTable       S05 例外表（一行是一个例外）
//   SingleSource     S30 单一事实源（一份表生成多处）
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
