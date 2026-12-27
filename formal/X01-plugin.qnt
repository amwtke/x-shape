// -*- mode: Bluespec; -*-
// 构形 X01「插件」的形式化描述。四个变体，五个模块（S03 分「运行中切换」和「启动时挑定」两档）：
//   OpsTable          S01 接口表：一个接口，各家各填一张表，哪些方法必须实现、哪些可以不实现
//   Registry          S02 注册与匹配表：按钥匙查到实现，重复钥匙、查不到、渠道下线时正在处理的请求
//   SwitchablePolicy  S03 可切换策略：全局同一时刻只有一家生效，切换不能有空档，一个请求首尾用同一家
//   BootPick          S03 启动时挑定：结果与登记先后无关，定了不换，一家都没有时有明确的处理
//   ClaimChain        S04 认领链：按声明的顺序挨个问「是不是你的」，第一个认领的负责到底
//
// 这份文件和任何编程语言、框架、存储都无关。它只说三件事：
//   1. 业务要填什么（渠道的方法表、注册表里的钥匙、候选链的声明顺序）；
//   2. 框架按什么固定流程走；
//   3. 无论业务怎么填、落地怎么选，哪些话必须一直成立（见各模块「规则」一节）。
// 检查器会把所有可能的执行顺序都走一遍，找出让规则不成立的那一条。
//
// 怎么跑见同目录 README.md；本构形的交付说明见 X01-plugin.md。

module OpsTable {
  // S01 接口表：框架定接口（哪些方法必填、哪些选填），各家交一张填好的表再登记。

  // ───────────── 业务填的：接口和每个渠道的实现表（扩展点） ─────────────

  // 接口里一共有哪些方法（扩展点），以及哪些是必填的。REQUIRED 应当是 OPS 的子集。
  const OPS: Set[str]
  const REQUIRED: Set[str]

  // 一个渠道交的表：它实现了哪些方法（必填和选填都可能在这个集合里）。
  type ChannelDecl = { name: str, implements: Set[str] }
  const CHANNELS: List[ChannelDecl]

  // ───────────── 落地时要定的事 ─────────────

  // 必填方法缺了，框架是不是在登记（启动）时就拒绝。
  // 为假时，模拟「拖到第一次调用才报错」——试做支付系统时真实踩过的坑。
  const VALIDATE_AT_REGISTRATION: bool

  // 可选方法没实现时，框架有没有统一的兜底（返回「不支持」）。
  // 为假时，模拟「调用了一个不存在的方法」——同一次试做踩过的另一个坑。
  const HAS_DEFAULT_FOR_OPTIONAL: bool

  // ───────────── 对扩展点的假设 ─────────────
  // 渠道交的表在整个过程里不会变：业务不会在运行中偷偷改自己已登记的实现表；
  // 框架调用只看这张表，不看渠道内部还藏着什么别的状态。

  // ───────────── 状态 ─────────────

  // 一次调用的结果：正常做了；框架给的「不支持」；没有定义的行为
  // （相当于调用了一个框架自己都不知道该怎么处理的方法）。
  type CallResult = Ok | Unsupported | Undefined

  type State = {
    registered: Set[str],      // 通过注册的渠道名
    rejected: Set[str],        // 注册时被拒绝的渠道名
    calls: List[{ channel: str, op: str, result: CallResult }],
    callsLeft: int,            // 还能调用几次，只是用来让状态空间有限，不是构形本身的规则
  }

  var s: State

  // ───────────── 小工具 ─────────────

  pure def declOf(name: str): ChannelDecl = CHANNELS.select(c => c.name == name).head()

  // 启动时就能查的那一类规则：渠道表自己合不合规，不看任何运行状态。
  pure val wellFormed = and {
    REQUIRED.subseteq(OPS),
    CHANNELS.indices().forall(i => CHANNELS[i].implements.subseteq(OPS)),
    CHANNELS.indices().forall(i => CHANNELS.indices().forall(j =>
      i != j implies CHANNELS[i].name != CHANNELS[j].name)),
  }

  // ───────────── 框架：固定的流程 ─────────────

  action init = s' = { registered: Set(), rejected: Set(), calls: [], callsLeft: 3 }

  // 登记一个还没处理过的渠道。
  action register = {
    nondet i = CHANNELS.indices().filter(i =>
      not(s.registered.contains(CHANNELS[i].name) or s.rejected.contains(CHANNELS[i].name))).oneOf()
    val decl = CHANNELS[i]
    val ok = REQUIRED.subseteq(decl.implements)
    all {
      s' = if (not(VALIDATE_AT_REGISTRATION) or ok)
             { ...s, registered: s.registered.union(Set(decl.name)) }
           else
             { ...s, rejected: s.rejected.union(Set(decl.name)) },
    }
  }

  // 调用一个已登记渠道的某个方法。
  action invoke = {
    nondet name = s.registered.oneOf()
    nondet op = OPS.oneOf()
    val decl = declOf(name)
    val result =
      if (decl.implements.contains(op)) Ok
      // 必填却没实现：只有「登记时没校验、放了行」才会走到这里。
      else if (REQUIRED.contains(op)) Undefined
      else if (HAS_DEFAULT_FOR_OPTIONAL) Unsupported
      else Undefined
    all {
      s.callsLeft > 0,
      s' = { ...s, calls: s.calls.append({ channel: name, op: op, result: result }), callsLeft: s.callsLeft - 1 },
    }
  }

  action step = any {
    all {
      CHANNELS.indices().exists(i =>
        not(s.registered.contains(CHANNELS[i].name) or s.rejected.contains(CHANNELS[i].name))),
      register,
    },
    all { s.registered.size() > 0, s.callsLeft > 0, invoke },
    all { true, s' = s },
  }

  // ───────────── 规则 ─────────────

  /// 规则一：必填方法没实现的渠道，不会出现在已登记的名单里
  /// （对应「登记时拒绝，不能拖到第一次调用才报错」）。
  val requiredCheckedAtRegistration = s.registered.forall(name => REQUIRED.subseteq(declOf(name).implements))

  /// 规则二：任何一次调用都不会落到「没有定义的行为」——该报不支持就得报不支持，
  /// 不能出现「调了一个不存在的方法」这种情况。
  val noUndefinedCalls = s.calls.indices().forall(i => s.calls[i].result != Undefined)

  val allRules = and { requiredCheckedAtRegistration, noUndefinedCalls }
}

// ───────────── 几张具体的渠道表：支付渠道接入 ─────────────

module PayChannels {
  // 下单、查询、退款必填，分账选填（和 X01 页面首页示意一致）。
  pure val payOps = Set("pay", "query", "refund", "split")
  pure val payRequired = Set("pay", "query", "refund")

  pure val goodChannels = [
    { name: "wechat", implements: Set("pay", "query", "refund") },            // 分账没填，走框架兜底
    { name: "alipay", implements: Set("pay", "query", "refund", "split") },   // 全填
  ]
  // 银联这一份表缺了必填的退款。
  pure val withBadChannel = goodChannels.append(
    { name: "unionpay", implements: Set("pay", "query") })
  // 必填集合里混进了一个接口之外的方法名，启动时就不合规。
  pure val malformedRequired = Set("pay", "query", "refund", "bogus_op")
}

// 好的：登记时校验必填，可选方法有统一兜底。
module S01_ok {
  import PayChannels.*
  import OpsTable(OPS = payOps, REQUIRED = payRequired, CHANNELS = goodChannels,
    VALIDATE_AT_REGISTRATION = true, HAS_DEFAULT_FOR_OPTIONAL = true).*
}
// 好的：银联的表缺必填方法，但登记时校验把它挡住了，没进名单。
module S01_registration_rejects_bad {
  import PayChannels.*
  import OpsTable(OPS = payOps, REQUIRED = payRequired, CHANNELS = withBadChannel,
    VALIDATE_AT_REGISTRATION = true, HAS_DEFAULT_FOR_OPTIONAL = true).*
}
// 坏的：登记时不校验必填，银联的表混了进去，调用退款时没人兜底。
module S01_no_registration_check {
  import PayChannels.*
  import OpsTable(OPS = payOps, REQUIRED = payRequired, CHANNELS = withBadChannel,
    VALIDATE_AT_REGISTRATION = false, HAS_DEFAULT_FOR_OPTIONAL = true).*
}
// 坏的：登记校验了必填，但可选方法没有统一兜底，调用分账等于调了个不存在的方法。
module S01_no_default_for_optional {
  import PayChannels.*
  import OpsTable(OPS = payOps, REQUIRED = payRequired, CHANNELS = goodChannels,
    VALIDATE_AT_REGISTRATION = true, HAS_DEFAULT_FOR_OPTIONAL = false).*
}
// 坏的：接口表本身写错了，必填集合里有一个接口之外的方法名。
module S01_malformed_table {
  import PayChannels.*
  import OpsTable(OPS = payOps, REQUIRED = malformedRequired, CHANNELS = goodChannels,
    VALIDATE_AT_REGISTRATION = true, HAS_DEFAULT_FOR_OPTIONAL = true).*
}

// ═════════════════════════════════════════════════════════════════════════════
// 变体 S02：注册与匹配表
//
// 每个实现者登记「我能处理哪些钥匙」，框架按请求里的钥匙查表，查到谁就交给谁。
// 这里额外建模一个真实的落地难题：渠道下线（摘掉一家）时，正在处理中的请求要
// 能做完，摘掉之后的新请求不能再拿到它。
// ═════════════════════════════════════════════════════════════════════════════

module Registry {

  // ───────────── 业务填的：登记表（扩展点） ─────────────

  // 一条登记：钥匙（渠道编码、单据类型、消息码）绑定一个实现的名字。
  type Entry = { key: str, name: str }
  const ENTRIES: List[Entry]

  // 请求里可能带的钥匙全集，包含至少一个没人登记过的钥匙，用来测试「查不到」。
  const KEYS: Set[str]

  // ───────────── 落地时要定的事 ─────────────

  // 同一把钥匙被两家登记时，框架是不是在登记时就拒绝后来者。
  const REJECT_DUPLICATE_KEY: bool

  // 请求带的钥匙查不到实现时，框架给不给一个明确的「找不到」结果（而不是悄悄落到某个缺省实现上）。
  const UNMATCHED_HAS_EXPLICIT_RESULT: bool

  // 渠道下线（摘掉一家）时，正在处理中的请求是不是能做完。
  const INFLIGHT_SURVIVES_UNREGISTER: bool

  // ───────────── 对扩展点的假设 ─────────────
  // 登记表在整个过程里只增不改：一个名字一旦登记完成，钥匙不会再变；
  // 「摘掉一家」只会让它在表里查不到，不会凭空修改其它条目。

  // ───────────── 状态 ─────────────

  type OnlineEntry = { key: str, name: str }
  type InflightReq = { key: str, name: str, valid: bool }

  type State = {
    online: Set[OnlineEntry],        // 当前在表里、查得到的条目
    registeredNames: Set[str],       // 已经处理过注册流程的条目名字（不管是否被拒绝）
    rejectedNames: Set[str],         // 因为撞键被拒绝的条目名字
    inflight: List[InflightReq],     // 正在处理中的请求：钥匙、绑定到的实现名、绑定是否还有效
    results: List[str],              // 已经了结的请求的结果："handled" "broken" "not_found" "silently_defaulted"
    requestsLeft: int,
    unregistersLeft: int,
  }

  var s: State

  // ───────────── 小工具 ─────────────

  pure def onlineNames(online: Set[OnlineEntry], key: str): Set[str] =
    online.filter(e => e.key == key).map(e => e.name)

  pure def removeInflightAt(xs: List[InflightReq], idx: int): List[InflightReq] =
    range(0, xs.length()).foldl([], (acc, i) => if (i == idx) acc else acc.append(xs[i]))

  // 启动时就能查的那一类规则：登记表本身的名字不重复（钥匙允许重复，那是运行时的事）。
  pure val wellFormed = ENTRIES.indices().forall(i => ENTRIES.indices().forall(j =>
    i != j implies ENTRIES[i].name != ENTRIES[j].name))

  // ───────────── 框架：固定的流程 ─────────────

  action init = s' = {
    online: Set(), registeredNames: Set(), rejectedNames: Set(),
    inflight: [], results: [], requestsLeft: 2, unregistersLeft: 1,
  }

  // 登记一条还没处理过的条目。
  action register = {
    nondet i = ENTRIES.indices().filter(i =>
      not(s.registeredNames.contains(ENTRIES[i].name) or s.rejectedNames.contains(ENTRIES[i].name))).oneOf()
    val e = ENTRIES[i]
    val dup = onlineNames(s.online, e.key).size() > 0
    all {
      s' = if (dup and REJECT_DUPLICATE_KEY)
             { ...s, rejectedNames: s.rejectedNames.union(Set(e.name)),
                     registeredNames: s.registeredNames.union(Set(e.name)) }
           else
             { ...s, online: s.online.union(Set({ key: e.key, name: e.name })),
                     registeredNames: s.registeredNames.union(Set(e.name)) },
    }
  }

  // 一个请求带着钥匙进来：查到就绑定并转入「处理中」，查不到就按落地方式给结果。
  action dispatch = {
    nondet key = KEYS.oneOf()
    nondet nameChoice = (if (onlineNames(s.online, key).size() > 0) onlineNames(s.online, key) else Set("")).oneOf()
    all {
      s.requestsLeft > 0,
      s' = if (onlineNames(s.online, key).size() == 0)
             { ...s, requestsLeft: s.requestsLeft - 1,
               results: s.results.append(if (UNMATCHED_HAS_EXPLICIT_RESULT) "not_found" else "silently_defaulted") }
           else
             { ...s, requestsLeft: s.requestsLeft - 1,
               inflight: s.inflight.append({ key: key, name: nameChoice, valid: true }) },
    }
  }

  // 一个处理中的请求做完了，了结它。
  action finishInflight = {
    nondet idx = s.inflight.indices().oneOf()
    all {
      s.inflight.length() > 0,
      s' = { ...s,
        inflight: removeInflightAt(s.inflight, idx),
        results: s.results.append(if (s.inflight[idx].valid) "handled" else "broken") },
    }
  }

  // 摘掉一家：把它从「查得到」的表里去掉；正在处理中的请求按落地方式决定还能不能做完。
  action unregister = {
    nondet e = s.online.oneOf()
    all {
      s.unregistersLeft > 0, s.online.size() > 0,
      s' = { ...s,
        online: s.online.exclude(Set(e)),
        unregistersLeft: s.unregistersLeft - 1,
        inflight: if (INFLIGHT_SURVIVES_UNREGISTER) s.inflight
                  else range(0, s.inflight.length()).foldl([], (acc, i) =>
                    acc.append(if (s.inflight[i].key == e.key and s.inflight[i].name == e.name)
                                 { ...s.inflight[i], valid: false }
                               else s.inflight[i])) },
    }
  }

  action step = any {
    all {
      ENTRIES.indices().exists(i =>
        not(s.registeredNames.contains(ENTRIES[i].name) or s.rejectedNames.contains(ENTRIES[i].name))),
      register,
    },
    all { s.requestsLeft > 0, dispatch },
    all { s.inflight.length() > 0, finishInflight },
    all { s.unregistersLeft > 0, s.online.size() > 0, unregister },
    all { true, s' = s },
  }

  // ───────────── 规则 ─────────────

  /// 规则一：任何时刻，同一把钥匙最多对应一个「查得到」的实现（对应「撞键在登记时报错」）。
  val atMostOneImplPerKey = KEYS.forall(k => onlineNames(s.online, k).size() <= 1)

  /// 规则二：查不到钥匙的请求，结果必须是明确的「找不到」，不会悄悄落到某个缺省实现上。
  val unmatchedExplicit = s.results.indices().forall(i => s.results[i] != "silently_defaulted")

  /// 规则三：正在处理中的请求最终都能做完，不会因为渠道中途下线而被腰斩。
  val inflightCompletesCleanly = s.results.indices().forall(i => s.results[i] != "broken")

  val allRules = and { atMostOneImplPerKey, unmatchedExplicit, inflightCompletesCleanly }
}

// ───────────── 几张具体的登记表：渠道编码查表 ─────────────

module ChannelEntries {
  pure val baseEntries = [
    { key: "alipay_code", name: "alipay" },
    { key: "wechat_code", name: "wechat" },
  ]
  pure val baseKeys = Set("alipay_code", "wechat_code", "unknown_code")

  // 两个实现登记了同一把钥匙。
  pure val dupKeyEntries = [
    { key: "alipay_code", name: "alipay" },
    { key: "alipay_code", name: "alipay_backup" },
  ]

  // 两条登记用了同一个名字，启动时就不合规。
  pure val dupNameEntries = [
    { key: "alipay_code", name: "x" },
    { key: "wechat_code", name: "x" },
  ]
}

// 好的：撞键拒绝、查不到报明确的「找不到」、下线不腰斩处理中的请求。
module S02_ok {
  import ChannelEntries.*
  import Registry(ENTRIES = baseEntries, KEYS = baseKeys,
    REJECT_DUPLICATE_KEY = true, UNMATCHED_HAS_EXPLICIT_RESULT = true, INFLIGHT_SURVIVES_UNREGISTER = true).*
}
// 坏的：撞键不拒绝，同一把钥匙同时对应两个实现，查到谁全凭运气。
module S02_duplicate_key_allowed {
  import ChannelEntries.*
  import Registry(ENTRIES = dupKeyEntries, KEYS = Set("alipay_code"),
    REJECT_DUPLICATE_KEY = false, UNMATCHED_HAS_EXPLICIT_RESULT = true, INFLIGHT_SURVIVES_UNREGISTER = true).*
}
// 坏的：查不到钥匙时没有明确结果，悄悄落到了某个缺省处理上。
module S02_unmatched_silent {
  import ChannelEntries.*
  import Registry(ENTRIES = baseEntries, KEYS = baseKeys,
    REJECT_DUPLICATE_KEY = true, UNMATCHED_HAS_EXPLICIT_RESULT = false, INFLIGHT_SURVIVES_UNREGISTER = true).*
}
// 坏的：渠道下线会腰斩正在处理中的请求。
module S02_offline_kills_inflight {
  import ChannelEntries.*
  import Registry(ENTRIES = baseEntries, KEYS = baseKeys,
    REJECT_DUPLICATE_KEY = true, UNMATCHED_HAS_EXPLICIT_RESULT = true, INFLIGHT_SURVIVES_UNREGISTER = false).*
}
// 坏的：登记表本身写错了，两条登记用了同一个名字。
module S02_malformed_table {
  import ChannelEntries.*
  import Registry(ENTRIES = dupNameEntries, KEYS = baseKeys,
    REJECT_DUPLICATE_KEY = true, UNMATCHED_HAS_EXPLICIT_RESULT = true, INFLIGHT_SURVIVES_UNREGISTER = true).*
}

// ═════════════════════════════════════════════════════════════════════════════
// 变体 S03：可切换策略
//
// 同一个决策点有好几套算法登记在册，全局同一时刻只有一套生效，由运营按名字切换。
// 这里重点建模三件落地上的事：切换过程中不能有「一家都没有」的空档；一次请求从头
// 到尾只用它开始时拿到的那一家；新策略初始化失败要留在旧的一家上，不能两头落空。
// ═════════════════════════════════════════════════════════════════════════════

module SwitchablePolicy {

  // ───────────── 业务填的：候选策略（扩展点） ─────────────

  const POLICIES: Set[str]          // 候选策略名的全集，含内置默认
  const DEFAULT_POLICY: str         // 内置默认策略，必须在 POLICIES 里，且不可卸载
  const INSTANCE_LIST: List[str]    // 参与的实例（服务进程）名字，各实例可能切换得不同步

  // ───────────── 落地时要定的事 ─────────────

  // 「生效的是哪家」放在各实例内存里（"per_instance"：每个实例自己切、自己记），
  // 还是放在共享的地方（"shared"：全局只有一份，切换只发生一次，所有实例读的是同一份）。
  // 这不是一个摆设：两种取值在下面的动作里走的是不同的路径，见 beginSwitch/beginSharedSwitch。
  const STORE: str

  // 「shared」时，实例是不是把共享值读一次就缓存在本地，而不是每次都去读最新的。
  // 缓存意味着共享值已经换了、本地还没刷新这段时间里，缓存是旧的——这和 X17 缓存与失效
  // 是同一件事，这里只做最小建模：缓存只能靠显式的 refreshCache 动作刷新。
  const CACHES_LOCALLY: bool

  // 新策略初始化失败时，是不是老老实实回退到旧策略。
  const REVERT_ON_FAIL: bool

  // 切换时，是不是先把当前生效的那家清空、再设成新的一家（这样会出现空档）。
  const CLEAR_BEFORE_SET: bool

  // 框架处理一个请求「后半截」的时候，是不是又重新读了一遍当前生效策略
  // （好的做法应该是请求一开始拿到哪家，后面全程就用那家）。
  const REBIND_ON_SECOND_READ: bool

  // 新策略初始化会不会失败。
  const INIT_MAY_FAIL: bool

  // ───────────── 对扩展点的假设 ─────────────
  // 策略只是一个名字加一份决策逻辑，不持有跨切换的状态；切换是否成功只取决于
  // 这次初始化本身，和请求的多少无关。

  // ───────────── 状态 ─────────────

  // STORE = "per_instance" 时用：每个实例自己的生效策略和切换进度。
  type InstState = { instance: str, active: str, switching: bool, pendingNew: str, savedOld: str }
  // STORE = "shared" 且 CACHES_LOCALLY 时用：每个实例本地缓存的「我以为生效的是哪家」。
  type CacheEntry = { instance: str, value: str }
  type ReqRecord = { instance: str, firstPolicy: str, secondPolicy: str, secondSet: bool, done: bool }

  type State = {
    instances: List[InstState],       // 只在 STORE = "per_instance" 时有意义
    sharedActive: str,                 // 只在 STORE = "shared" 时有意义：全局唯一的生效策略
    sharedSwitching: bool,
    sharedPendingNew: str,
    sharedSavedOld: str,
    cache: List[CacheEntry],           // 只在 STORE = "shared" 且 CACHES_LOCALLY 时有意义
    requests: List[ReqRecord],
    switchLog: List[{ instance: str, result: str }],   // result: "ok" | "reverted" | "stuck"
    switchesLeft: int,
    requestsLeft: int,
  }

  var s: State

  // ───────────── 小工具 ─────────────

  pure val instanceSet: Set[str] = INSTANCE_LIST.foldl(Set(), (acc, x) => acc.union(Set(x)))

  pure def findInst(xs: List[InstState], name: str): InstState = xs.select(r => r.instance == name).head()
  pure def findCache(xs: List[CacheEntry], name: str): CacheEntry = xs.select(c => c.instance == name).head()

  pure def updateInst(xs: List[InstState], name: str, f: InstState => InstState): List[InstState] =
    range(0, xs.length()).foldl([], (acc, i) => acc.append(if (xs[i].instance == name) f(xs[i]) else xs[i]))

  pure def updateCache(xs: List[CacheEntry], name: str, v: str): List[CacheEntry] =
    range(0, xs.length()).foldl([], (acc, i) => acc.append(if (xs[i].instance == name) { ...xs[i], value: v } else xs[i]))

  pure def updateReq(xs: List[ReqRecord], idx: int, f: ReqRecord => ReqRecord): List[ReqRecord] =
    range(0, xs.length()).foldl([], (acc, i) => acc.append(if (i == idx) f(xs[i]) else xs[i]))

  // 一个实例此刻实际看到的生效策略：取决于 STORE 和是否缓存。
  pure def activeFor(st: State, inst: str): str =
    if (STORE == "per_instance") findInst(st.instances, inst).active
    else if (CACHES_LOCALLY) findCache(st.cache, inst).value
    else st.sharedActive

  // 启动时就能查的那一类规则：默认策略必须是候选之一，实例名不重复，STORE 取值合法。
  pure val wellFormed = and {
    POLICIES.contains(DEFAULT_POLICY),
    POLICIES.size() > 0,
    INSTANCE_LIST.length() > 0,
    INSTANCE_LIST.indices().forall(i => INSTANCE_LIST.indices().forall(j =>
      i != j implies INSTANCE_LIST[i] != INSTANCE_LIST[j])),
    Set("per_instance", "shared").contains(STORE),
    STORE == "per_instance" implies not(CACHES_LOCALLY),   // 本地缓存只对「共享存储」这个选择有意义
  }

  // ───────────── 框架：固定的流程 ─────────────

  action init = s' = {
    instances: INSTANCE_LIST.foldl([], (acc, nm) =>
      acc.append({ instance: nm, active: DEFAULT_POLICY, switching: false, pendingNew: "", savedOld: "" })),
    sharedActive: DEFAULT_POLICY, sharedSwitching: false, sharedPendingNew: "", sharedSavedOld: "",
    cache: INSTANCE_LIST.foldl([], (acc, nm) => acc.append({ instance: nm, value: DEFAULT_POLICY })),
    requests: [], switchLog: [], switchesLeft: 2, requestsLeft: 2,
  }

  // STORE = "per_instance"：运营对某一个实例发起切换，其它实例的生效策略不受影响。
  action beginSwitch = {
    nondet inst = instanceSet.oneOf()
    nondet newPolicy = POLICIES.oneOf()
    val cur = findInst(s.instances, inst)
    all {
      STORE == "per_instance", s.switchesLeft > 0, not(cur.switching), newPolicy != cur.active,
      s' = { ...s,
        instances: updateInst(s.instances, inst, r => { ...r,
          switching: true, pendingNew: newPolicy, savedOld: r.active,
          active: if (CLEAR_BEFORE_SET) "" else r.active }),
        switchesLeft: s.switchesLeft - 1 },
    }
  }

  action completeSwitch = {
    nondet inst = instanceSet.oneOf()
    nondet initOk = (if (INIT_MAY_FAIL) Set(true, false) else Set(true)).oneOf()
    val cur = findInst(s.instances, inst)
    all {
      STORE == "per_instance", cur.switching,
      s' = { ...s,
        instances: updateInst(s.instances, inst, r => { ...r,
          switching: false, pendingNew: "", savedOld: "",
          active: if (initOk) r.pendingNew else (if (REVERT_ON_FAIL) r.savedOld else "") }),
        switchLog: s.switchLog.append({ instance: inst,
          result: if (initOk) "ok" else (if (REVERT_ON_FAIL) "reverted" else "stuck") }) },
    }
  }

  // STORE = "shared"：切换只发生一次，一旦生效，所有实例立刻看到（除非它们本地缓存着旧值）。
  action beginSharedSwitch = {
    nondet newPolicy = POLICIES.oneOf()
    all {
      STORE == "shared", s.switchesLeft > 0, not(s.sharedSwitching), newPolicy != s.sharedActive,
      s' = { ...s,
        sharedSwitching: true, sharedPendingNew: newPolicy, sharedSavedOld: s.sharedActive,
        sharedActive: if (CLEAR_BEFORE_SET) "" else s.sharedActive,
        switchesLeft: s.switchesLeft - 1 },
    }
  }

  action completeSharedSwitch = {
    nondet initOk = (if (INIT_MAY_FAIL) Set(true, false) else Set(true)).oneOf()
    all {
      STORE == "shared", s.sharedSwitching,
      s' = { ...s,
        sharedSwitching: false, sharedPendingNew: "", sharedSavedOld: "",
        sharedActive: if (initOk) s.sharedPendingNew else (if (REVERT_ON_FAIL) s.sharedSavedOld else ""),
        switchLog: s.switchLog.append({ instance: "shared",
          result: if (initOk) "ok" else (if (REVERT_ON_FAIL) "reverted" else "stuck") }) },
    }
  }

  // STORE = "shared" 且 CACHES_LOCALLY：某个实例把本地缓存刷新成当前的共享值。
  // 不刷新，缓存就停在上一次读到的值上——即使共享值早就换了。
  action refreshCache = {
    nondet inst = instanceSet.oneOf()
    all {
      STORE == "shared", CACHES_LOCALLY,
      s' = { ...s, cache: updateCache(s.cache, inst, s.sharedActive) },
    }
  }

  // 一个请求进来：拿到这一刻该实例看到的生效策略，绑定在请求上。
  action startRequest = {
    nondet inst = instanceSet.oneOf()
    all {
      s.requestsLeft > 0, activeFor(s, inst) != "",
      s' = { ...s,
        requests: s.requests.append(
          { instance: inst, firstPolicy: activeFor(s, inst), secondPolicy: "", secondSet: false, done: false }),
        requestsLeft: s.requestsLeft - 1 },
    }
  }

  // 请求走到「后半截」：好的做法沿用一开始绑定的那家；坏的落地会重新去读一遍当前生效策略。
  action continueRequest = {
    nondet idx = (0.to(s.requests.length() - 1)).filter(i => not(s.requests[i].secondSet) and not(s.requests[i].done)).oneOf()
    val r = s.requests[idx]
    all {
      s.requests.length() > 0,
      s' = { ...s, requests: updateReq(s.requests, idx, x =>
        { ...x, secondSet: true, secondPolicy: if (REBIND_ON_SECOND_READ) activeFor(s, r.instance) else x.firstPolicy }) },
    }
  }

  // 请求结束。
  action finishRequest = {
    nondet idx = (0.to(s.requests.length() - 1)).filter(i => s.requests[i].secondSet and not(s.requests[i].done)).oneOf()
    all {
      s.requests.length() > 0,
      s' = { ...s, requests: updateReq(s.requests, idx, x => { ...x, done: true }) },
    }
  }

  action step = any {
    all { STORE == "per_instance", instanceSet.exists(i => not(findInst(s.instances, i).switching)), s.switchesLeft > 0, beginSwitch },
    all { STORE == "per_instance", s.instances.indices().exists(i => s.instances[i].switching), completeSwitch },
    all { STORE == "shared", s.switchesLeft > 0, not(s.sharedSwitching), beginSharedSwitch },
    all { STORE == "shared", s.sharedSwitching, completeSharedSwitch },
    all { STORE == "shared", CACHES_LOCALLY, refreshCache },
    all { s.requestsLeft > 0, instanceSet.exists(i => activeFor(s, i) != ""), startRequest },
    all { (0.to(s.requests.length() - 1)).exists(i => not(s.requests[i].secondSet) and not(s.requests[i].done)), continueRequest },
    all { (0.to(s.requests.length() - 1)).exists(i => s.requests[i].secondSet and not(s.requests[i].done)), finishRequest },
    all { true, s' = s },
  }

  // ───────────── 规则 ─────────────

  /// 规则一：一个请求从开始到结束，自始至终只用它拿到那一刻生效的那一家
  /// （不会前半截用旧的，后半截用新的）。
  val requestConsistent = s.requests.indices().forall(i =>
    s.requests[i].done implies s.requests[i].firstPolicy == s.requests[i].secondPolicy)

  /// 规则二：任何时刻，每个实例都有一家正生效（不会出现「一家都没有」的空档）。
  val activeNeverEmpty = instanceSet.forall(i => activeFor(s, i) != "")

  /// 规则三：新策略初始化失败时，必须老老实实回到旧策略，不能两头落空。
  val failedSwitchesRevert = s.switchLog.indices().forall(i => s.switchLog[i].result != "stuck")

  /// 规则四：任何时刻，所有实例看到的生效策略必须一样。
  /// "per_instance" 下各实例各切各的，这条规则本来就不该成立；"shared" 下如果还靠本地
  /// 缓存、不及时刷新，也会不成立——这正是 X17 缓存与失效要解决的问题。
  val allInstancesSeeSamePolicy = instanceSet.forall(i => instanceSet.forall(j => activeFor(s, i) == activeFor(s, j)))

  val allRules = and { requestConsistent, activeNeverEmpty, failedSwitchesRevert, allInstancesSeeSamePolicy }
}

// ───────────── 一张具体的策略表：多租户定价算法 ─────────────

module PricingPolicies {
  pure val policies = Set("standard", "tiered", "promo")
  pure val instances = ["node1", "node2"]
}

// 好的：放共享存储、不缓存，失败回退旧策略，切换不清空，请求绑定一次用到底。
module S03_ok {
  import PricingPolicies.*
  import SwitchablePolicy(POLICIES = policies, DEFAULT_POLICY = "standard", INSTANCE_LIST = instances,
    STORE = "shared", CACHES_LOCALLY = false, REVERT_ON_FAIL = true, CLEAR_BEFORE_SET = false,
    REBIND_ON_SECOND_READ = false, INIT_MAY_FAIL = true).*
}
// 坏的（其实是另一种合法但代价不同的落地）：放各实例自己内存里，各切各的，互不同步。
module S03_per_instance_diverges {
  import PricingPolicies.*
  import SwitchablePolicy(POLICIES = policies, DEFAULT_POLICY = "standard", INSTANCE_LIST = instances,
    STORE = "per_instance", CACHES_LOCALLY = false, REVERT_ON_FAIL = true, CLEAR_BEFORE_SET = false,
    REBIND_ON_SECOND_READ = false, INIT_MAY_FAIL = true).*
}
// 坏的：共享存储，但各实例读一次就本地缓存，共享值换了也不主动刷新。
module S03_shared_cached_stale {
  import PricingPolicies.*
  import SwitchablePolicy(POLICIES = policies, DEFAULT_POLICY = "standard", INSTANCE_LIST = instances,
    STORE = "shared", CACHES_LOCALLY = true, REVERT_ON_FAIL = true, CLEAR_BEFORE_SET = false,
    REBIND_ON_SECOND_READ = false, INIT_MAY_FAIL = false).*
}
// 坏的：切换时先清空再设新的，中间出现「一家都没有」的空档。
module S03_clear_before_set {
  import PricingPolicies.*
  import SwitchablePolicy(POLICIES = policies, DEFAULT_POLICY = "standard", INSTANCE_LIST = instances,
    STORE = "shared", CACHES_LOCALLY = false, REVERT_ON_FAIL = true, CLEAR_BEFORE_SET = true,
    REBIND_ON_SECOND_READ = false, INIT_MAY_FAIL = true).*
}
// 坏的：请求后半截重新读了一遍当前策略，切换发生在请求处理中间就会前后不一致。
module S03_rebind_mid_request {
  import PricingPolicies.*
  import SwitchablePolicy(POLICIES = policies, DEFAULT_POLICY = "standard", INSTANCE_LIST = instances,
    STORE = "shared", CACHES_LOCALLY = false, REVERT_ON_FAIL = true, CLEAR_BEFORE_SET = false,
    REBIND_ON_SECOND_READ = true, INIT_MAY_FAIL = false).*
}
// 坏的：新策略初始化失败，但框架没有回退，两头都落空。
module S03_no_revert_on_fail {
  import PricingPolicies.*
  import SwitchablePolicy(POLICIES = policies, DEFAULT_POLICY = "standard", INSTANCE_LIST = instances,
    STORE = "shared", CACHES_LOCALLY = false, REVERT_ON_FAIL = false, CLEAR_BEFORE_SET = false,
    REBIND_ON_SECOND_READ = false, INIT_MAY_FAIL = true).*
}
// 坏的：默认策略根本不在候选集合里，启动时就不合规。
module S03_bad_default {
  import PricingPolicies.*
  import SwitchablePolicy(POLICIES = policies, DEFAULT_POLICY = "unknown", INSTANCE_LIST = instances,
    STORE = "shared", CACHES_LOCALLY = false, REVERT_ON_FAIL = true, CLEAR_BEFORE_SET = false,
    REBIND_ON_SECOND_READ = false, INIT_MAY_FAIL = true).*
}

// ═════════════════════════════════════════════════════════════════════════════
// 变体 S03 的另一档：启动时挑定一次
//
// 候选有几家，用哪一家在启动时定下来，运行中不换（卡第 1 节末尾、R14、硬规则 9 和 10）。
// 这里建模三件事：挑出来的结果与登记的先后无关；定了以后不再变；一家都没有时有
// 明确的处理。登记的先后由检查器任意排：同一组候选独立启动两次（a 和 b），两次各排
// 各的次序，规则要求两次结果相同。
// ═════════════════════════════════════════════════════════════════════════════

module BootPick {

  // ───────────── 业务填的：候选（扩展点） ─────────────

  // 每个候选带名字和声明的优先级，数大的优先。
  type Candidate = { name: str, priority: int }
  const CANDIDATES: List[Candidate]

  // ───────────── 落地时要定的事 ─────────────

  // 两家都想当时怎么定："priority" 按声明的优先级取；"reject" 报错、启动失败；
  // "first" 谁先登记用谁（后来的被拒，启动照常）。
  const ON_CONFLICT: str

  // 一家都没有时怎么办："builtin" 用内置缺省；"fail" 启动失败；"disabled" 明确声明
  // 这个功能不启用；"empty" 位置空着，照常对外服务。
  const ON_NONE: str

  // 启动完成以后，是不是还留着改生效者的入口。
  const ALLOW_SWAP_AFTER_BOOT: bool

  // ───────────── 对扩展点的假设 ─────────────
  // 这次部署里哪几家想当（装了、配了）在启动前就定了，两次启动看到的是同一组；
  // 候选在登记时只交名字和优先级，不会因为自己排第几而改主意。

  // ───────────── 状态 ─────────────

  // 一次启动。slot 是登记过程中暂时占着位置的候选下标，-1 是没有。
  // status："booting" | "serving" | "failed" | "disabled"。
  // picked 是启动完成那一刻定下的名字，active 是此刻实际在用的名字。
  type Boot = { registered: Set[int], slot: int, status: str, picked: str, active: str }

  type State = {
    present: Set[int],     // 这次部署里想当的那几家（下标）
    a: Boot,
    b: Boot,
    swapsLeft: int,
  }

  var s: State

  // ───────────── 小工具 ─────────────

  pure val BUILTIN = "builtin"      // 内置缺省的名字，候选不许占用

  pure val indexSet: Set[int] = CANDIDATES.indices()
  pure val names: Set[str] = indexSet.map(i => CANDIDATES[i].name)

  pure val freshBoot: Boot = { registered: Set(), slot: -1, status: "booting", picked: "", active: "" }

  // 登记一家。位置空着就占上；已经有人，按 ON_CONFLICT 处理。
  pure def registerOne(bt: Boot, i: int): Boot = {
    val after = { ...bt, registered: bt.registered.union(Set(i)) }
    if (bt.slot == -1) { ...after, slot: i }
    else if (ON_CONFLICT == "reject") { ...after, status: "failed" }
    else if (ON_CONFLICT == "priority" and CANDIDATES[i].priority > CANDIDATES[bt.slot].priority) { ...after, slot: i }
    else after
  }

  pure def settle(bt: Boot, status: str, name: str): Boot = { ...bt, status: status, picked: name, active: name }

  // 想当的都登记完了，启动收尾。
  pure def finish(bt: Boot): Boot =
    if (bt.slot != -1) settle(bt, "serving", CANDIDATES[bt.slot].name)
    else if (ON_NONE == "builtin") settle(bt, "serving", BUILTIN)
    else if (ON_NONE == "fail") settle(bt, "failed", "")
    else if (ON_NONE == "disabled") settle(bt, "disabled", "")
    else settle(bt, "serving", "")

  // 启动时就能查的那一类规则：名字不重复、不占用内置缺省的名字；
  // 按优先级定时，优先级不许并列。
  pure val wellFormed = and {
    indexSet.forall(i => indexSet.forall(j => i != j implies CANDIDATES[i].name != CANDIDATES[j].name)),
    not(names.contains(BUILTIN)),
    Set("priority", "reject", "first").contains(ON_CONFLICT),
    Set("builtin", "fail", "disabled", "empty").contains(ON_NONE),
    ON_CONFLICT == "priority" implies
      indexSet.forall(i => indexSet.forall(j => i != j implies CANDIDATES[i].priority != CANDIDATES[j].priority)),
  }

  // ───────────── 框架：固定的流程 ─────────────

  action init = {
    nondet present = indexSet.powerset().oneOf()
    s' = { present: present, a: freshBoot, b: freshBoot, swapsLeft: 1 }
  }

  // 次序任意：还没登记的里面随便挑一家。
  action registerA = {
    nondet i = s.present.exclude(s.a.registered).oneOf()
    all { s.a.status == "booting", s' = { ...s, a: registerOne(s.a, i) } }
  }

  action registerB = {
    nondet i = s.present.exclude(s.b.registered).oneOf()
    all { s.b.status == "booting", s' = { ...s, b: registerOne(s.b, i) } }
  }

  action finishA = all { s.a.status == "booting", s.a.registered == s.present, s' = { ...s, a: finish(s.a) } }
  action finishB = all { s.b.status == "booting", s.b.registered == s.present, s' = { ...s, b: finish(s.b) } }

  // 启动完成后有人改生效者（改配置即时生效、管理接口、后来的登记顶替）。
  action swapAfterBoot = {
    nondet n = names.oneOf()
    all {
      ALLOW_SWAP_AFTER_BOOT, s.swapsLeft > 0, s.a.status == "serving", n != s.a.active,
      s' = { ...s, a: { ...s.a, active: n }, swapsLeft: s.swapsLeft - 1 },
    }
  }

  action step = any {
    registerA,
    registerB,
    finishA,
    finishB,
    swapAfterBoot,
    all { true, s' = s },
  }

  // ───────────── 规则 ─────────────

  /// 规则一（R14「撞了的结果是定好的……不静默覆盖」，硬规则 9「构建时得出唯一结果」）：
  /// 同一组候选，不管按什么次序登记，结果相同：挑中同一家，或者都启动失败。
  val sameResultAnyOrder =
    (s.a.status != "booting" and s.b.status != "booting") implies
      (s.a.status == s.b.status and s.a.picked == s.b.picked)

  /// 规则二（R14「定了以后只读」，硬规则 10「选定结果只读，不提供换的入口」）：
  /// 启动完成后，在用的始终是启动时定下的那一家。
  val bootPickNeverChanges = s.a.active == s.a.picked and s.b.active == s.b.picked

  /// 规则三（硬规则 9「一家都没有按声明处理（内置默认、启动失败、功能不启用）」）：
  /// 启动完成后，要么有一家生效，要么启动明确失败，要么明确声明功能不启用；
  /// 不许位置空着照常对外服务。
  pure def settledExplicitly(bt: Boot): bool =
    bt.status == "serving" implies bt.active != ""

  val noBlankWhileServing = settledExplicitly(s.a) and settledExplicitly(s.b)

  val allRules = and { sameResultAnyOrder, bootPickNeverChanges, noBlankWhileServing }
}

// ───────────── 一组具体的候选：短信通道 ─────────────

module SmsGateways {
  pure val gateways = [
    { name: "vendor_a", priority: 10 },
    { name: "vendor_b", priority: 20 },
    { name: "vendor_c", priority: 30 },
  ]
  pure val tiedGateways = [{ name: "vendor_a", priority: 10 }, { name: "vendor_b", priority: 10 }]
  pure val dupNameGateways = [{ name: "vendor_a", priority: 10 }, { name: "vendor_a", priority: 20 }]
}

// 好的：撞了按声明的优先级，一家都没有用内置缺省，启动后只读。
module S03_boot_ok {
  import SmsGateways.*
  import BootPick(CANDIDATES = gateways, ON_CONFLICT = "priority", ON_NONE = "builtin",
    ALLOW_SWAP_AFTER_BOOT = false).*
}
// 好的：另一种定法——撞了就启动失败，一家都没有也启动失败。
module S03_boot_reject_ok {
  import SmsGateways.*
  import BootPick(CANDIDATES = gateways, ON_CONFLICT = "reject", ON_NONE = "fail",
    ALLOW_SWAP_AFTER_BOOT = false).*
}
// 好的：一家都没有时明确声明这个功能不启用。
module S03_boot_disabled_ok {
  import SmsGateways.*
  import BootPick(CANDIDATES = gateways, ON_CONFLICT = "priority", ON_NONE = "disabled",
    ALLOW_SWAP_AFTER_BOOT = false).*
}
// 坏的：谁先登记用谁。后来的虽然被拒了，结果仍由登记先后决定。
module S03_boot_first_wins {
  import SmsGateways.*
  import BootPick(CANDIDATES = gateways, ON_CONFLICT = "first", ON_NONE = "builtin",
    ALLOW_SWAP_AFTER_BOOT = false).*
}
// 坏的：启动完成后还留着改生效者的入口。
module S03_boot_swappable {
  import SmsGateways.*
  import BootPick(CANDIDATES = gateways, ON_CONFLICT = "priority", ON_NONE = "builtin",
    ALLOW_SWAP_AFTER_BOOT = true).*
}
// 坏的：一家都没有时位置空着，照常对外服务。
module S03_boot_left_empty {
  import SmsGateways.*
  import BootPick(CANDIDATES = gateways, ON_CONFLICT = "priority", ON_NONE = "empty",
    ALLOW_SWAP_AFTER_BOOT = false).*
}
// 坏的：按优先级定，但两家优先级并列。
module S03_boot_tied_priority {
  import SmsGateways.*
  import BootPick(CANDIDATES = tiedGateways, ON_CONFLICT = "priority", ON_NONE = "builtin",
    ALLOW_SWAP_AFTER_BOOT = false).*
}
// 坏的：两个候选同名。
module S03_boot_dup_name {
  import SmsGateways.*
  import BootPick(CANDIDATES = dupNameGateways, ON_CONFLICT = "priority", ON_NONE = "builtin",
    ALLOW_SWAP_AFTER_BOOT = false).*
}

// ═════════════════════════════════════════════════════════════════════════════
// 变体 S04：认领链
//
// 请求里没有钥匙，框架按声明的顺序挨个问候选「这是不是你的」，第一个认领的负责
// 到底，都不认领就报统一的结果。这里重点建模三件事：顺序必须是声明出来的、不是
// 登记的先后碰巧决定的；都不认领时结果必须明确；「看一眼认不认得」不许有副作用。
// ═════════════════════════════════════════════════════════════════════════════

module ClaimChain {

  // ───────────── 业务填的：候选链（扩展点） ─────────────

  const CANDIDATES: List[str]            // 声明出来的顺序，这就是业务要填的「顺序」本身
  const REGISTRATION_ORDER: List[str]    // 各候选登记进来的先后顺序，可能和声明顺序不同
  const REQUESTS: Set[str]               // 可能出现的请求

  // 每个请求，哪些候选会认领它：可以是 0 个（没人认得）、1 个（干净）、或多个（两家都认得，
  // 谁赢由顺序决定）。这代替了真实的判定函数——判定函数本身不用写，只用它的表现来说话。
  type ClaimEntry = { req: str, claimers: Set[str] }
  const CLAIM_TABLE: List[ClaimEntry]

  // ───────────── 落地时要定的事 ─────────────

  // 框架挨个问的时候，是不是真的按声明的顺序问，而不是按候选登记进来的先后。
  const RESPECTS_DECLARED_ORDER: bool

  // 都没人认领时，框架是不是给一个明确的结果（而不是悄悄算到某个候选头上）。
  const UNCLAIMED_HAS_EXPLICIT_RESULT: bool

  // 「看一眼认不认得」这个判断动作本身，会不会给不认领的候选也留下痕迹。
  const PEEK_HAS_SIDE_EFFECT: bool

  // ───────────── 对扩展点的假设 ─────────────
  // 候选只回答「认领 / 不是我的」二选一（这里不单独建模「认领但出错」，出错当作一种
  // 特殊的认领，交给认领者自己处理）；候选只看当前请求，不看别的候选是谁、答了什么。

  // ───────────── 状态 ─────────────

  type Processed = { req: str, claimedBy: str }     // claimedBy 为 "" 表示明确地「无人认领」
  type Touch = { candidate: str, req: str }         // 「不是我的」那一刻留下的痕迹，好的落地应该一直是空的

  type State = {
    processed: List[Processed],
    touched: List[Touch],
    requestsLeft: int,
  }

  var s: State

  // ───────────── 小工具 ─────────────

  pure def claimersOf(req: str): Set[str] = CLAIM_TABLE.select(e => e.req == req).head().claimers

  pure def candidateSet(xs: List[str]): Set[str] = xs.foldl(Set(), (acc, x) => acc.union(Set(x)))

  pure val chainOrder: List[str] = if (RESPECTS_DECLARED_ORDER) CANDIDATES else REGISTRATION_ORDER

  // 按给定顺序找第一个认领这个请求的候选，没有就是 ""。
  pure def firstClaimer(order: List[str], req: str): str =
    order.foldl("", (acc, c) => if (acc != "") acc else (if (claimersOf(req).contains(c)) c else acc))

  // 按给定顺序，列出「被问过」的候选：一路问到认领为止（含认领的那个），或者全问完都没人认领。
  pure def visitedUpto(order: List[str], req: str): List[str] =
    order.foldl({ stopped: false, acc: [] }, (st, c) =>
      if (st.stopped) st
      else if (claimersOf(req).contains(c)) { stopped: true, acc: st.acc.append(c) }
      else { stopped: false, acc: st.acc.append(c) }
    ).acc

  // 启动时就能查的那一类规则：候选链自己合不合规。
  pure val wellFormed = and {
    CANDIDATES.length() > 0,
    CANDIDATES.indices().forall(i => CANDIDATES.indices().forall(j =>
      i != j implies CANDIDATES[i] != CANDIDATES[j])),
    candidateSet(REGISTRATION_ORDER) == candidateSet(CANDIDATES),
    CLAIM_TABLE.indices().forall(i => claimersOf(CLAIM_TABLE[i].req).subseteq(candidateSet(CANDIDATES))),
    REQUESTS.forall(r => CLAIM_TABLE.indices().exists(i => CLAIM_TABLE[i].req == r)),
  }

  // ───────────── 框架：固定的流程 ─────────────

  action init = s' = { processed: [], touched: [], requestsLeft: 2 }

  // 处理一个还没处理过的请求：按链上的顺序问下去，第一个认领的负责到底。
  action handle = {
    nondet req = REQUESTS.filter(r => not(s.processed.indices().exists(i => s.processed[i].req == r))).oneOf()
    val claimer = firstClaimer(chainOrder, req)
    val visited = visitedUpto(chainOrder, req)
    val nonClaimerVisited = visited.select(c => c != claimer)
    val finalClaimer =
      if (claimer != "") claimer
      else if (UNCLAIMED_HAS_EXPLICIT_RESULT) ""
      // 坏的兜底：谁都没认领，却悄悄算到了最后一个候选头上。
      else CANDIDATES[CANDIDATES.length() - 1]
    all {
      s.requestsLeft > 0,
      s' = { ...s,
        processed: s.processed.append({ req: req, claimedBy: finalClaimer }),
        touched: if (PEEK_HAS_SIDE_EFFECT)
                   nonClaimerVisited.foldl(s.touched, (acc, c) => acc.append({ candidate: c, req: req }))
                 else s.touched,
        requestsLeft: s.requestsLeft - 1 },
    }
  }

  action step = any {
    all {
      s.requestsLeft > 0,
      REQUESTS.exists(r => not(s.processed.indices().exists(i => s.processed[i].req == r))),
      handle,
    },
    all { true, s' = s },
  }

  // ───────────── 规则 ─────────────

  /// 规则一：两家都认得同一个请求时，谁赢由声明出来的顺序决定——不是登记的先后碰巧决定的。
  val ambiguousResolvedByDeclaredOrder = s.processed.indices().forall(i =>
    claimersOf(s.processed[i].req).size() > 1 implies
      s.processed[i].claimedBy == firstClaimer(CANDIDATES, s.processed[i].req))

  /// 规则二：一个都不认得时，结果必须是明确的「无人认领」，不会悄悄算到某个候选头上。
  val unclaimedExplicit = s.processed.indices().forall(i =>
    claimersOf(s.processed[i].req).size() == 0 implies s.processed[i].claimedBy == "")

  /// 规则三：「看一眼认不认得」不许有副作用——不认领的候选不会留下任何痕迹。
  val noPeekSideEffects = s.touched.length() == 0

  val allRules = and { ambiguousResolvedByDeclaredOrder, unclaimedExplicit, noPeekSideEffects }
}

// ───────────── 一条具体的认领链：上传文件识别 ─────────────

module UploadRecognizers {
  pure val candidates = ["xlsx", "pdf", "csv"]           // 声明的顺序：xlsx 排在 csv 前面
  pure val registrationOrder = ["pdf", "csv", "xlsx"]    // 登记进来的先后顺序，和声明顺序不同

  pure val requests = Set("file_a", "file_b", "file_c", "file_d")
  pure val claimTable = [
    { req: "file_a", claimers: Set("xlsx") },           // 干净：只有一家认得
    { req: "file_b", claimers: Set() },                  // 没人认得
    { req: "file_c", claimers: Set("xlsx", "csv") },     // 两家都认得，按声明顺序该 xlsx 赢
    { req: "file_d", claimers: Set("csv") },             // 只有 csv 认得，前面的 xlsx、pdf 都得先说「不是我」
  ]
}

// 好的：按声明顺序问、无人认领有明确结果、「看一眼」没有副作用。
module S04_ok {
  import UploadRecognizers.*
  import ClaimChain(CANDIDATES = candidates, REGISTRATION_ORDER = registrationOrder, REQUESTS = requests,
    CLAIM_TABLE = claimTable, RESPECTS_DECLARED_ORDER = true,
    UNCLAIMED_HAS_EXPLICIT_RESULT = true, PEEK_HAS_SIDE_EFFECT = false).*
}
// 坏的：框架按登记的先后问，而不是按声明的顺序，两家都认得时谁赢就变了。
module S04_registration_order_used {
  import UploadRecognizers.*
  import ClaimChain(CANDIDATES = candidates, REGISTRATION_ORDER = registrationOrder, REQUESTS = requests,
    CLAIM_TABLE = claimTable, RESPECTS_DECLARED_ORDER = false,
    UNCLAIMED_HAS_EXPLICIT_RESULT = true, PEEK_HAS_SIDE_EFFECT = false).*
}
// 坏的：没人认领时，框架悄悄把它算到了最后一个候选头上。
module S04_silent_fallback {
  import UploadRecognizers.*
  import ClaimChain(CANDIDATES = candidates, REGISTRATION_ORDER = registrationOrder, REQUESTS = requests,
    CLAIM_TABLE = claimTable, RESPECTS_DECLARED_ORDER = true,
    UNCLAIMED_HAS_EXPLICIT_RESULT = false, PEEK_HAS_SIDE_EFFECT = false).*
}
// 坏的：「看一眼」会留痕，说「不是我的」的候选也被动了手脚。
module S04_peek_side_effect {
  import UploadRecognizers.*
  import ClaimChain(CANDIDATES = candidates, REGISTRATION_ORDER = registrationOrder, REQUESTS = requests,
    CLAIM_TABLE = claimTable, RESPECTS_DECLARED_ORDER = true,
    UNCLAIMED_HAS_EXPLICIT_RESULT = true, PEEK_HAS_SIDE_EFFECT = true).*
}
// 坏的：候选链本身写错了，有个请求压根没在认领表里登记。
module S04_malformed_chain {
  import UploadRecognizers.*
  import ClaimChain(CANDIDATES = candidates, REGISTRATION_ORDER = registrationOrder,
    REQUESTS = requests.union(Set("file_e")), CLAIM_TABLE = claimTable, RESPECTS_DECLARED_ORDER = true,
    UNCLAIMED_HAS_EXPLICIT_RESULT = true, PEEK_HAS_SIDE_EFFECT = false).*
}

// ───────────── 检查清单：check.py 读这些行，逐条跑并和预期比对 ─────────────
// S01 接口表
// @check S01_ok wellFormed ok static
// @check S01_ok requiredCheckedAtRegistration ok
// @check S01_ok noUndefinedCalls ok
// @check S01_registration_rejects_bad requiredCheckedAtRegistration ok
// @check S01_registration_rejects_bad noUndefinedCalls ok
// @check S01_no_registration_check requiredCheckedAtRegistration violation
// @check S01_no_registration_check noUndefinedCalls violation
// @check S01_no_default_for_optional requiredCheckedAtRegistration ok
// @check S01_no_default_for_optional noUndefinedCalls violation
// @check S01_malformed_table wellFormed violation static
// S02 注册与匹配表
// @check S02_ok wellFormed ok static
// @check S02_ok atMostOneImplPerKey ok
// @check S02_ok unmatchedExplicit ok
// @check S02_ok inflightCompletesCleanly ok
// @check S02_duplicate_key_allowed atMostOneImplPerKey violation
// @check S02_unmatched_silent unmatchedExplicit violation
// @check S02_offline_kills_inflight inflightCompletesCleanly violation
// @check S02_malformed_table wellFormed violation static
// S03 可切换策略
// @check S03_ok wellFormed ok static
// @check S03_ok requestConsistent ok
// @check S03_ok activeNeverEmpty ok
// @check S03_ok failedSwitchesRevert ok
// @check S03_ok allInstancesSeeSamePolicy ok
// @check S03_per_instance_diverges allInstancesSeeSamePolicy violation
// @check S03_shared_cached_stale allInstancesSeeSamePolicy violation
// @check S03_clear_before_set activeNeverEmpty violation
// @check S03_rebind_mid_request requestConsistent violation
// @check S03_no_revert_on_fail failedSwitchesRevert violation
// @check S03_bad_default wellFormed violation static
// S03 启动时挑定
// @check S03_boot_ok wellFormed ok static
// @check S03_boot_ok sameResultAnyOrder ok
// @check S03_boot_ok bootPickNeverChanges ok
// @check S03_boot_ok noBlankWhileServing ok
// @check S03_boot_reject_ok wellFormed ok static
// @check S03_boot_reject_ok sameResultAnyOrder ok
// @check S03_boot_reject_ok bootPickNeverChanges ok
// @check S03_boot_reject_ok noBlankWhileServing ok
// @check S03_boot_disabled_ok wellFormed ok static
// @check S03_boot_disabled_ok sameResultAnyOrder ok
// @check S03_boot_disabled_ok bootPickNeverChanges ok
// @check S03_boot_disabled_ok noBlankWhileServing ok
// @check S03_boot_first_wins sameResultAnyOrder violation
// @check S03_boot_swappable bootPickNeverChanges violation
// @check S03_boot_left_empty noBlankWhileServing violation
// @check S03_boot_tied_priority wellFormed violation static
// @check S03_boot_tied_priority sameResultAnyOrder violation
// @check S03_boot_dup_name wellFormed violation static
// S04 认领链
// @check S04_ok wellFormed ok static
// @check S04_ok ambiguousResolvedByDeclaredOrder ok
// @check S04_ok unclaimedExplicit ok
// @check S04_ok noPeekSideEffects ok
// @check S04_registration_order_used ambiguousResolvedByDeclaredOrder violation
// @check S04_silent_fallback unclaimedExplicit violation
// @check S04_peek_side_effect noPeekSideEffects violation
// @check S04_malformed_chain wellFormed violation static
