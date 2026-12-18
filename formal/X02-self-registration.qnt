// -*- mode: Bluespec; -*-
// 构形 X02「自注册与装配」的形式化描述。三个变体各一个模块：
//   SelfRegistration           S32 自注册（清单不手写，由各部件就地声明，框架收集）
//   DeferredReadinessAggregate S14 依赖就绪与聚合装配（依赖没好就稍后再试；多部件到齐才整体启动）
//   PerTenantInstance          S17 每租户实例（每个租户各起一份，租户建、销时框架挨个调用）
//
// 这份文件和任何编程语言、框架、存储都无关。规格卡的内核场景没有「进程会不会
// 重启」「状态记在哪」「两件事同时发生」这些问题（内核不是这样用的），但业务
// 系统里这些是头等大事，这里把它们当成「落地时要定的事」显式建模：
//   - S32：收集到的清单要不要和声明完全一致；重名、重序号要不要在启动时报错；
//     清单收集完之后还能不能再变；某个部件初始化失败要不要报出来。
//   - S14：依赖没好就稍后再试，重试次数要不要有上限（循环依赖时不能一直等下去）；
//     多个部件到齐才整体启动，一个后来撤回整体要不要跟着停；「到齐」这件事要不要
//     落盘（进程重启后还记不记得哪些条件已经到了）。
//   - S17：新模块和新租户同时出现时，补开通会不会漏掉刚冒出来的那个租户；创建
//     失败要不要把已经成功的模块逆序退回去；销毁顺序要不要和创建顺序相反。
//
// 怎么跑见同目录 README.md。

module SelfRegistration {

  // ───────────── 业务填的：声明表（扩展点） ─────────────

  // 每个部件在自己的文件里声明：叫什么名字、顺序号多少、属于哪个级别、
  // 它的入口方法会不会失败。顺序号用来在重名/重序号时制造冲突。
  type Decl = { name: str, order: int, level: int, canFail: bool }

  const DECLS: List[Decl]

  // 声明里允许出现的合法级别集合，比如 Set(0, 1, 2) 对应「基础设施、业务、对外」。
  const LEVELS: Set[int]

  // ───────────── 落地时要定的事 ─────────────

  // 扫描收集时，有哪些部件因为落地缺陷（比如扫描器漏扫了一个包）始终没被找到。
  // 好的落地里这应该是空集；非空表示「收集到的清单和声明的不一致」。
  const MISSING: Set[int]

  // 重名或重序号时怎么办："error"（报错，不收）、"overwrite"（后一个悄悄盖掉前一个）、
  // "keep_first"（悄悄保留先到的，后一个悄悄丢掉）。后两种都是不该有的落地选择。
  const ON_DUPLICATE: str

  // 清单收集完成之后，还允不允许运行时再登记一个新部件。
  const FREEZE_AFTER_COLLECT: bool

  // 某个部件的入口方法失败时，框架要不要把这件事报出来（而不是悄悄吞掉，
  // 让系统带着一个缺口启动）。
  const REPORT_INIT_FAILURE: bool

  // ───────────── 对扩展点的假设 ─────────────
  // 入口方法只有两种表现：成功，或者（如果声明了 canFail）失败；不会阻塞，
  // 不会自己决定要不要被收集——收不收由框架的扫描决定，和入口方法的行为无关。

  // ───────────── 状态 ─────────────

  type Phase = Collecting | Collected | Starting | Started | Failed

  type State = {
    phase: Phase,
    collected: Set[int],       // 已经被收集器找到的声明（按 DECLS 的下标）
    registry: List[int],       // 收集完的清单，元素是 DECLS 的下标，按收集先后
    dupError: bool,            // 收集阶段发现重名/重序号并且落地选择是「报错」
    frozen: bool,              // 清单是否已经冻结
    lenAtFreeze: int,          // 冻结那一刻清单的长度，用来判断之后有没有偷偷变过
    pos: int,                  // 启动阶段，执行到清单里的第几个
    started: Set[int],         // 入口方法成功的部件
    failedInit: Set[int],      // 入口方法失败的部件
    reportedFailures: Set[int],// 框架实际上报了的失败
  }

  var s: State

  // ───────────── 小工具 ─────────────

  pure val N = DECLS.length()

  // 声明表自己合不合规，这是「启动时就能查」的一类：级别必须在合法集合里。
  // 重名、重序号不是这一类——它们要看收集器实际怎么处理，所以放进下面的动态规则。
  pure val wellFormed = DECLS.indices().forall(i => LEVELS.contains(DECLS[i].level))

  // 一个新声明和清单里已有的任何一项，是不是撞了名字或者撞了序号
  pure def clashesWith(registry: List[int], i: int): bool =
    registry.indices().exists(k => DECLS[registry[k]].name == DECLS[i].name or DECLS[registry[k]].order == DECLS[i].order)

  // 按重名策略，把第 i 个声明放进清单；"overwrite" 会把撞上的旧项踢掉再放新项，
  // 这正是规格卡要求禁止的「悄悄让后一个盖掉前一个」。
  pure def insertDecl(registry: List[int], i: int): List[int] =
    if (not(clashesWith(registry, i))) registry.append(i)
    else if (ON_DUPLICATE == "overwrite")
      registry.select(k => DECLS[k].name != DECLS[i].name and DECLS[k].order != DECLS[i].order).append(i)
    else registry // "keep_first"：撞上了就悄悄丢掉新的那个；"error" 由调用方单独处理

  // ───────────── 框架：固定的流程 ─────────────

  action init = s' = {
    phase: Collecting, collected: Set(), registry: [], dupError: false,
    frozen: false, lenAtFreeze: 0, pos: 0, started: Set(), failedInit: Set(), reportedFailures: Set(),
  }

  // 扫描收集一个还没找到的声明。MISSING 里的永远找不到（模拟扫描器漏扫）。
  val pending = DECLS.indices().exclude(s.collected).exclude(MISSING)
  action collectOne = {
    nondet i = (if (pending.size() > 0) pending else Set(0)).oneOf()
    val isDup = clashesWith(s.registry, i)
    all {
      pending.size() > 0,
      s' = if (isDup and ON_DUPLICATE == "error")
             { ...s, phase: Failed, dupError: true }
           else
             { ...s, collected: s.collected.union(Set(i)), registry: insertDecl(s.registry, i) },
    }
  }

  // 收集结束：该找的都找过了（MISSING 之外的全找到了），没有报错，清单冻结。
  action finishCollect = all {
    s.phase == Collecting,
    pending.size() == 0,
    s' = { ...s, phase: Collected, frozen: FREEZE_AFTER_COLLECT, lenAtFreeze: s.registry.length() },
  }

  // 运行时想再登记一个部件：只有「没冻结」这种落地选择才允许，这正是要暴露的坏做法。
  action lateRegister = all {
    not(s.frozen),
    s.phase == Collected or s.phase == Starting or s.phase == Started,
    s' = { ...s, registry: s.registry.append(s.registry.head()) },
  }

  // 启动阶段：按清单顺序逐个调用入口方法
  action startOne = {
    nondet outcome = (if (s.pos < s.registry.length() and DECLS[s.registry[s.pos]].canFail) Set("ok", "fail")
                       else Set("ok")).oneOf()
    val i = s.registry[s.pos]
    all {
      s.phase == Collected or s.phase == Starting, s.pos < s.registry.length(),
      s' = if (outcome == "ok")
             { ...s, phase: Starting, started: s.started.union(Set(i)), pos: s.pos + 1 }
           else
             { ...s, phase: Starting, failedInit: s.failedInit.union(Set(i)),
               reportedFailures: if (REPORT_INIT_FAILURE) s.reportedFailures.union(Set(i)) else s.reportedFailures,
               pos: s.pos + 1 },
    }
  }

  action finishStart = all {
    s.phase == Starting, s.pos == s.registry.length(),
    s' = { ...s, phase: Started },
  }

  action step = any {
    collectOne, finishCollect, lateRegister, startOne, finishStart,
    all { s.phase == Failed or s.phase == Started, s' = s },
  }

  // ───────────── 规则：必须一直成立的话 ─────────────

  /// 规则一：清单收集完成后，必须和声明的表完全一致，不多不少（对应 S32-R9、R12）。
  /// MISSING 非空（扫描器漏了）、ON_DUPLICATE 是 overwrite/keep_first（撞名悄悄丢人），
  /// 都会让这条被推翻。
  val collectionMatchesDecls = (s.phase == Collected or s.phase == Starting or s.phase == Started) implies
    (s.registry.length() == N and DECLS.indices().forall(i => s.registry.indices().exists(k => s.registry[k] == i)))

  /// 规则二：清单一旦收集完成，就不能再变（对应「集中收集完成后不能再登记」）。
  /// 这条不看「有没有冻结」这个落地选择本身，只看收集完成那一刻记下的长度，
  /// 之后是不是真的没再变过——FREEZE_AFTER_COLLECT 为假时，lateRegister 能把它改掉。
  val registryImmutableAfterFreeze =
    (s.phase == Collected or s.phase == Starting or s.phase == Started) implies
      (s.registry.length() == s.lenAtFreeze)

  /// 规则三：某个部件初始化失败，必须被框架报出来，不能悄悄吞掉（对应 S32-R5 的迁移要求）。
  val initFailuresReported = (s.phase == Started or s.phase == Failed) implies s.failedInit.subseteq(s.reportedFailures)

  val allRules = and { collectionMatchesDecls, registryImmutableAfterFreeze, initFailuresReported }
}

// ───────────── 几张具体的声明表：风控规则 ─────────────

module RiskRuleDecls {
  // 三条风控规则：限额、黑名单、设备指纹，各自声明级别
  pure val threeRules = [
    { name: "限额校验",   order: 10, level: 0, canFail: false },
    { name: "黑名单校验", order: 20, level: 0, canFail: true  },
    { name: "设备指纹校验", order: 30, level: 1, canFail: false },
  ]
  // 两条规则用了同一个名字（复制粘贴漏改）
  pure val duplicateName = [
    { name: "限额校验", order: 10, level: 0, canFail: false },
    { name: "限额校验", order: 20, level: 0, canFail: true  },
    { name: "设备指纹校验", order: 30, level: 1, canFail: false },
  ]
  // 级别写错了（3 不在合法级别集合里）
  pure val badLevel = [
    { name: "限额校验",   order: 10, level: 0, canFail: false },
    { name: "黑名单校验", order: 20, level: 3, canFail: true  },
  ]
}

// ───────────── 几种落地方式，各查一遍 ─────────────

// 好的：扫描全找到、撞名报错、冻结后不再登记、失败会上报。
module A_ok {
  import RiskRuleDecls.*
  import SelfRegistration(DECLS = threeRules, LEVELS = Set(0, 1), MISSING = Set(),
    ON_DUPLICATE = "error", FREEZE_AFTER_COLLECT = true, REPORT_INIT_FAILURE = true).*
}
// 坏的：扫描器漏掉了一个声明（比如类路径扫描漏扫了一个包）。
module B_scanner_misses_one {
  import RiskRuleDecls.*
  import SelfRegistration(DECLS = threeRules, LEVELS = Set(0, 1), MISSING = Set(2),
    ON_DUPLICATE = "error", FREEZE_AFTER_COLLECT = true, REPORT_INIT_FAILURE = true).*
}
// 坏的：撞了名字，落地选择是「悄悄让后一个盖掉前一个」。
module C_duplicate_overwrite {
  import RiskRuleDecls.*
  import SelfRegistration(DECLS = duplicateName, LEVELS = Set(0, 1), MISSING = Set(),
    ON_DUPLICATE = "overwrite", FREEZE_AFTER_COLLECT = true, REPORT_INIT_FAILURE = true).*
}
// 坏的：撞了名字，落地选择是「悄悄保留先到的，丢掉后到的」。
module D_duplicate_keep_first {
  import RiskRuleDecls.*
  import SelfRegistration(DECLS = duplicateName, LEVELS = Set(0, 1), MISSING = Set(),
    ON_DUPLICATE = "keep_first", FREEZE_AFTER_COLLECT = true, REPORT_INIT_FAILURE = true).*
}
// 好的：撞了名字，落地选择是「报错」，启动直接失败，不会带着一张错的清单往下走。
module E_duplicate_error_caught {
  import RiskRuleDecls.*
  import SelfRegistration(DECLS = duplicateName, LEVELS = Set(0, 1), MISSING = Set(),
    ON_DUPLICATE = "error", FREEZE_AFTER_COLLECT = true, REPORT_INIT_FAILURE = true).*
}
// 坏的：清单收集完之后没有冻结，运行时还能再登记。
module F_not_frozen {
  import RiskRuleDecls.*
  import SelfRegistration(DECLS = threeRules, LEVELS = Set(0, 1), MISSING = Set(),
    ON_DUPLICATE = "error", FREEZE_AFTER_COLLECT = false, REPORT_INIT_FAILURE = true).*
}
// 坏的：某条规则的入口方法失败了，框架没有报出来，系统带着缺口启动。
module G_init_failure_silent {
  import RiskRuleDecls.*
  import SelfRegistration(DECLS = threeRules, LEVELS = Set(0, 1), MISSING = Set(),
    ON_DUPLICATE = "error", FREEZE_AFTER_COLLECT = true, REPORT_INIT_FAILURE = false).*
}
// 坏的：声明表自己写错了，级别不在合法集合里（启动时就能查出来）。
module H_bad_level {
  import RiskRuleDecls.*
  import SelfRegistration(DECLS = badLevel, LEVELS = Set(0, 1), MISSING = Set(),
    ON_DUPLICATE = "error", FREEZE_AFTER_COLLECT = true, REPORT_INIT_FAILURE = true).*
}

// ═════════════════════════════════════════════════════════════════════════════
// 变体 S14：依赖就绪与聚合装配
//
// 两件事合在一个模型里：
//   A. 单元级延迟：每个启动单元声明依赖哪些别的单元；依赖没就绪就「稍后再试」，
//      重试次数有上限，超过上限就报错并说出在等谁（循环依赖时必然如此）。
//   B. 聚合装配：结算要等「对账完成」「费率就绪」等几个条件都到齐才能跑；
//      这些条件是不是落盘，决定了进程重启后框架还记不记得哪些已经到了。
// ═════════════════════════════════════════════════════════════════════════════

module DeferredReadinessAggregate {

  // ───────────── 业务填的：扩展点 ─────────────

  // 每个启动单元声明自己依赖哪些别的单元（按下标）。单元没有返回值类型要填，
  // 它的表现只有两种：依赖都齐了就启动成功；依赖没齐就「稍后再试」。
  type UnitDecl = { name: str, deps: Set[int] }
  const UNITS: List[UnitDecl]

  // 结算要等齐的那几个条件，比如「对账完成」「费率就绪」。
  const PARTS: Set[str]

  // ───────────── 落地时要定的事 ─────────────

  // 单元依赖没就绪时，最多重试几轮；超过就报错，不能无限等下去（循环依赖必超限）。
  const MAX_RETRIES: int

  // 条件到齐的进度要不要落盘：假的话，进程重启后框架会把已经到的条件忘掉，
  // 即使外面的世界（比如对账系统）并没有把这件事撤销。
  const PERSIST_ARRIVALS: bool

  // 最多模拟几次进程重启。
  const CRASHES: int

  // ───────────── 框架有没有做该做的事（用来看少做一步会怎样） ─────────────

  // 框架是不是真的检查了依赖，不检查就是「不管齐没齐都先启动再说」。
  const ENGINE_CHECKS_DEPS: bool

  // 停止的时候是不是按启动的相反顺序来；假的话按启动顺序停（先启动的先停）。
  const STOP_REVERSED: bool

  // 单元超过重试上限、放弃时，要不要把「在等谁」记下来。
  const RECORD_WAIT_REASON: bool

  // 超过重试上限之后，框架是不是真的把单元标记为「放弃」；假的话继续无限重试。
  const ENGINE_ENFORCES_RETRY_LIMIT: bool

  // 聚合体的某个条件后来被撤回（比如对账又被重新打开）时，框架要不要跟着
  // 把「已装配」这件事也撤销；假的话「已装配」的标记会一直賴着不放。
  const ENGINE_DISASSEMBLES_ON_LEAVE: bool

  // ───────────── 对扩展点的假设 ─────────────
  // 单元不自己睡眠或轮询等依赖，只会返回「稍后再试」；聚合体的每个部件只会
  // 「到达」或者「离开」，不会在同一时刻既到达又离开。

  // ───────────── 状态 ─────────────

  type State = {
    // 单元依赖部分
    started: Set[int],          // 已经启动成功的单元
    givenUp: Set[int],          // 重试超限、放弃的单元
    retries: List[int],         // 每个单元已经重试了几轮
    waitingOn: List[Set[int]],  // 放弃时记下「还在等谁」（按单元下标）
    startLog: List[int],        // 启动的先后顺序，只增不减
    active: List[int],          // 已启动、还没停止的单元，按启动先后排列（栈）
    stopLog: List[int],         // 停止的先后顺序

    // 聚合部分：外面的世界 vs 框架自己记的
    trueArrived: Set[str],      // 外部世界的事实（对账系统是不是真的说完成了），不受进程重启影响
    arrived: Set[str],          // 框架自己记的到达情况，进程重启后可能和事实脱节
    assembled: bool,            // 框架认为聚合体是不是已经装配好、可以对外服务

    crashesLeft: int,
  }

  var s: State

  // ───────────── 小工具 ─────────────

  pure val N = UNITS.length()

  // 声明表自己合不合规：依赖的下标必须在表里，且不能自己依赖自己。
  pure val wellFormed = UNITS.indices().forall(i =>
    UNITS[i].deps.forall(d => d >= 0 and d < N and d != i))

  pure def setAtInt(xs: List[int], i: int, v: int): List[int] =
    range(0, xs.length()).foldl([], (acc, k) => acc.append(if (k == i) v else xs[k]))

  pure def setAtSet(xs: List[Set[int]], i: int, v: Set[int]): List[Set[int]] =
    range(0, xs.length()).foldl([], (acc, k) => acc.append(if (k == i) v else xs[k]))

  // ───────────── 框架：固定的流程 ─────────────

  action init = s' = {
    started: Set(), givenUp: Set(),
    retries: range(0, N).foldl([], (acc, _i) => acc.append(0)),
    waitingOn: range(0, N).foldl([], (acc, _i) => acc.append(Set())),
    startLog: [], active: [], stopLog: [],
    trueArrived: Set(), arrived: Set(), assembled: false,
    crashesLeft: CRASHES,
  }

  val pendingUnits = (0.to(N - 1)).filter(k => not(s.started.contains(k)) and not(s.givenUp.contains(k)))

  // A. 单元级延迟：依赖齐了就启动；没齐就计一次重试，超限就放弃并说出在等谁。
  action tryStart = {
    nondet i = (if (pendingUnits.size() > 0) pendingUnits else Set(0)).oneOf()
    val depsReady = not(ENGINE_CHECKS_DEPS) or UNITS[i].deps.forall(d => s.started.contains(d))
    val overLimit = s.retries[i] + 1 > MAX_RETRIES
    all {
      pendingUnits.size() > 0,
      s' = if (depsReady)
             { ...s, started: s.started.union(Set(i)), startLog: s.startLog.append(i), active: s.active.append(i) }
           else if (overLimit and ENGINE_ENFORCES_RETRY_LIMIT)
             { ...s, givenUp: s.givenUp.union(Set(i)),
               waitingOn: if (RECORD_WAIT_REASON)
                            setAtSet(s.waitingOn, i, UNITS[i].deps.filter(d => not(s.started.contains(d))))
                          else s.waitingOn,
               retries: setAtInt(s.retries, i, s.retries[i] + 1) }
           else
             { ...s, retries: setAtInt(s.retries, i, s.retries[i] + 1) },
    }
  }

  // 停止一个已启动的单元：STOP_REVERSED 决定从栈顶（后启动的先停，正确）还是
  // 从栈底（先启动的先停，错误）摘。
  action stopOne = {
    val n = s.active.length()
    val i = if (STOP_REVERSED) s.active[n - 1] else s.active[0]
    all {
      // 只在启动阶段真正结束之后才开始停止，不然「先停了一个、别的单元还在陆续
      // 启动」这种交错没有意义——停止谈的是整体建好之后怎么拆，不是和启动抢跑。
      pendingUnits.size() == 0,
      n > 0,
      s' = { ...s,
             active: if (STOP_REVERSED) s.active.slice(0, n - 1) else s.active.tail(),
             stopLog: s.stopLog.append(i) },
    }
  }

  // B. 聚合装配：一个条件到达，外部事实和框架记的一起更新；凑齐就装配。
  action partArrives = {
    val missing = PARTS.exclude(s.trueArrived)
    nondet p = (if (missing.size() > 0) missing else Set("")).oneOf()
    val newArrived = s.arrived.union(Set(p))
    all {
      missing.size() > 0,
      s' = { ...s, trueArrived: s.trueArrived.union(Set(p)), arrived: newArrived,
             assembled: s.assembled or (newArrived == PARTS) },
    }
  }

  // 一个条件被撤回（比如对账被重新打开）：好的落地要跟着撤销「已装配」。
  action partLeaves = {
    nondet p = (if (s.trueArrived.size() > 0) s.trueArrived else Set("")).oneOf()
    val newArrived = s.arrived.exclude(Set(p))
    all {
      s.trueArrived.size() > 0,
      s' = { ...s, trueArrived: s.trueArrived.exclude(Set(p)), arrived: newArrived,
             assembled: if (ENGINE_DISASSEMBLES_ON_LEAVE) (newArrived == PARTS) else s.assembled },
    }
  }

  // 进程中途没了：没落盘的到达进度会被忘掉；外面的世界不受影响。
  action crash = {
    val newArrived = if (PERSIST_ARRIVALS) s.arrived else Set()
    all {
      s.crashesLeft > 0,
      s' = { ...s, arrived: newArrived, assembled: newArrived == PARTS, crashesLeft: s.crashesLeft - 1 },
    }
  }

  action step = any { tryStart, stopOne, partArrives, partLeaves, crash }

  // ───────────── 规则：必须一直成立的话 ─────────────

  // 单元 u 在启动序列里的位置（只在它确实已经启动过时才有意义）
  pure def posInStart(startLog0: List[int], u: int): int =
    startLog0.indices().filter(k => startLog0[k] == u).fold(0, (_acc, x) => x)

  /// 规则一：部件启动的顺序必须满足依赖顺序——一个单元启动时，它依赖的单元
  /// 必须已经先启动了。
  val startRespectsDependencies = s.startLog.indices().forall(k =>
    UNITS[s.startLog[k]].deps.forall(d => s.startLog.indices().exists(m => m < k and s.startLog[m] == d)))

  /// 规则二：停止的顺序和启动的顺序相反。
  val stopInReverseOrder = s.stopLog.indices().forall(a => s.stopLog.indices().forall(b =>
    a < b implies posInStart(s.startLog, s.stopLog[a]) > posInStart(s.startLog, s.stopLog[b])))

  /// 规则三：重试超过上限之后，必须有限步内转成「放弃」，不能一直重试下去
  /// （循环依赖时这是唯一能走出死等的办法）。
  val retriesCapped = (0.to(N - 1)).forall(i => s.retries[i] > MAX_RETRIES implies s.givenUp.contains(i))

  /// 规则四：放弃的单元必须说出自己还在等谁（除非它其实什么都不缺，那种情况不会发生在放弃路径上）。
  val givenUpReportsWaiting = (0.to(N - 1)).forall(i => s.givenUp.contains(i) implies s.waitingOn[i] != Set())

  /// 规则五：聚合体「已装配」这件事必须和「条件真的全齐了」一致；一个条件撤回后，
  /// 装配状态不能继续停留在「已装配」。
  val aggregateReflectsReality = s.assembled implies (s.arrived == PARTS)

  /// 规则六：进程重启不能让框架忘记外面已经发生的事实——框架记的到达情况
  /// 必须始终等于外部世界的真实情况。
  val arrivalsSurviveCrash = (s.arrived == s.trueArrived)

  val allRules = and { startRespectsDependencies, stopInReverseOrder, retriesCapped,
                       givenUpReportsWaiting, aggregateReflectsReality, arrivalsSurviveCrash }
}

// ───────────── 几张具体的依赖表：服务启动顺序加结算条件 ─────────────

module UnitDecls {
  // 线性依赖：先连数据库，再预热缓存，最后注册消费者
  pure val chain = [
    { name: "连数据库",   deps: Set() },
    { name: "预热缓存",   deps: Set(0) },
    { name: "注册消费者", deps: Set(1) },
  ]
  // 循环依赖：A 等 B，B 等 A，谁也先启动不了
  pure val cyclic = [
    { name: "服务A", deps: Set(1) },
    { name: "服务B", deps: Set(0) },
    { name: "独立服务", deps: Set() },
  ]
  // 声明写错了：依赖一个不存在的下标
  pure val badDeps = [
    { name: "服务A", deps: Set(5) },
  ]
  pure val settlementParts = Set("对账完成", "费率就绪")
}

// 好的：检查依赖、按相反顺序停、重试有上限、放弃记原因、装配跟着撤回、落盘。
module A14_ok {
  import UnitDecls.*
  import DeferredReadinessAggregate(UNITS = chain, PARTS = settlementParts, MAX_RETRIES = 2,
    PERSIST_ARRIVALS = true, CRASHES = 1, ENGINE_CHECKS_DEPS = true, STOP_REVERSED = true,
    RECORD_WAIT_REASON = true, ENGINE_ENFORCES_RETRY_LIMIT = true, ENGINE_DISASSEMBLES_ON_LEAVE = true).*
}
// 好的：循环依赖被正确处理——两个单元都会超限放弃，并各自说出在等谁。
module B14_cyclic_handled {
  import UnitDecls.*
  import DeferredReadinessAggregate(UNITS = cyclic, PARTS = settlementParts, MAX_RETRIES = 2,
    PERSIST_ARRIVALS = true, CRASHES = 0, ENGINE_CHECKS_DEPS = true, STOP_REVERSED = true,
    RECORD_WAIT_REASON = true, ENGINE_ENFORCES_RETRY_LIMIT = true, ENGINE_DISASSEMBLES_ON_LEAVE = true).*
}
// 坏的：框架根本不检查依赖，想启动就启动。
module C14_ignores_deps {
  import UnitDecls.*
  import DeferredReadinessAggregate(UNITS = chain, PARTS = settlementParts, MAX_RETRIES = 2,
    PERSIST_ARRIVALS = true, CRASHES = 0, ENGINE_CHECKS_DEPS = false, STOP_REVERSED = true,
    RECORD_WAIT_REASON = true, ENGINE_ENFORCES_RETRY_LIMIT = true, ENGINE_DISASSEMBLES_ON_LEAVE = true).*
}
// 坏的：停止的顺序和启动顺序一样，不是相反。
module D14_stop_same_order {
  import UnitDecls.*
  import DeferredReadinessAggregate(UNITS = chain, PARTS = settlementParts, MAX_RETRIES = 2,
    PERSIST_ARRIVALS = true, CRASHES = 0, ENGINE_CHECKS_DEPS = true, STOP_REVERSED = false,
    RECORD_WAIT_REASON = true, ENGINE_ENFORCES_RETRY_LIMIT = true, ENGINE_DISASSEMBLES_ON_LEAVE = true).*
}
// 坏的：循环依赖超限放弃了，但没有记下「在等谁」。
module E14_no_wait_reason {
  import UnitDecls.*
  import DeferredReadinessAggregate(UNITS = cyclic, PARTS = settlementParts, MAX_RETRIES = 2,
    PERSIST_ARRIVALS = true, CRASHES = 0, ENGINE_CHECKS_DEPS = true, STOP_REVERSED = true,
    RECORD_WAIT_REASON = false, ENGINE_ENFORCES_RETRY_LIMIT = true, ENGINE_DISASSEMBLES_ON_LEAVE = true).*
}
// 坏的：循环依赖，框架不执行重试上限，两个单元永远在「还没启动」里打转。
module F14_no_retry_limit {
  import UnitDecls.*
  import DeferredReadinessAggregate(UNITS = cyclic, PARTS = settlementParts, MAX_RETRIES = 2,
    PERSIST_ARRIVALS = true, CRASHES = 0, ENGINE_CHECKS_DEPS = true, STOP_REVERSED = true,
    RECORD_WAIT_REASON = true, ENGINE_ENFORCES_RETRY_LIMIT = false, ENGINE_DISASSEMBLES_ON_LEAVE = true).*
}
// 坏的：条件被撤回（对账重新打开），框架没有跟着撤销「已装配」。
module G14_sticky_assembled {
  import UnitDecls.*
  import DeferredReadinessAggregate(UNITS = chain, PARTS = settlementParts, MAX_RETRIES = 2,
    PERSIST_ARRIVALS = true, CRASHES = 0, ENGINE_CHECKS_DEPS = true, STOP_REVERSED = true,
    RECORD_WAIT_REASON = true, ENGINE_ENFORCES_RETRY_LIMIT = true, ENGINE_DISASSEMBLES_ON_LEAVE = false).*
}
// 坏的：到达进度只记在内存里，进程重启就忘了，即使外面的事实没变。
module H14_not_persisted {
  import UnitDecls.*
  import DeferredReadinessAggregate(UNITS = chain, PARTS = settlementParts, MAX_RETRIES = 2,
    PERSIST_ARRIVALS = false, CRASHES = 1, ENGINE_CHECKS_DEPS = true, STOP_REVERSED = true,
    RECORD_WAIT_REASON = true, ENGINE_ENFORCES_RETRY_LIMIT = true, ENGINE_DISASSEMBLES_ON_LEAVE = true).*
}
// 坏的：声明表自己写错了，依赖一个不存在的单元。
module I14_bad_decl {
  import UnitDecls.*
  import DeferredReadinessAggregate(UNITS = badDeps, PARTS = settlementParts, MAX_RETRIES = 2,
    PERSIST_ARRIVALS = true, CRASHES = 0, ENGINE_CHECKS_DEPS = true, STOP_REVERSED = true,
    RECORD_WAIT_REASON = true, ENGINE_ENFORCES_RETRY_LIMIT = true, ENGINE_DISASSEMBLES_ON_LEAVE = true).*
}

// ═════════════════════════════════════════════════════════════════════════════
// 变体 S17：每租户实例
//
// 两个模块（计费、权限）已经登记好；「报表」模块后来才登记，这时已经有租户存在，
// 要给它们补开通。关键问题：补开通和「建一个新租户」同时发生时，会不会漏掉刚冒
// 出来的那个租户；开通失败要不要把已经成功的模块逆序退回去；销毁要不要逆序。
// ═════════════════════════════════════════════════════════════════════════════

module PerTenantInstance {

  // ───────────── 业务填的：扩展点 ─────────────

  // 已经登记好的模块：名字、init 会不会失败。顺序就是登记顺序。
  type ModuleDecl = { name: str, canFail: bool }
  const MODULES: List[ModuleDecl]

  // 后来才登记的那个模块（比如「报表」）。
  const LATE_MODULE: ModuleDecl

  // 可以用来创建的租户 id。
  const TENANT_IDS: Set[int]

  // ───────────── 落地时要定的事 ─────────────

  // 建租户时是不是真的按登记顺序逐个 init；假的话顺序是乱的。
  const ENGINE_INITS_IN_ORDER: bool

  // 某个模块 init 失败时，要不要把已经成功的模块退回去，整个租户创建失败。
  const ENGINE_ROLLS_BACK_ON_FAILURE: bool

  // 退回去的时候，是不是按相反顺序退；补开通失败回滚、销毁租户时同样适用。
  const ENGINE_ROLLS_BACK_REVERSED: bool

  // 销毁租户时是不是按和创建相反的顺序逐个 exit。
  const ENGINE_DESTROYS_IN_REVERSE: bool

  // 新模块登记（补开通）和新租户创建是不是互斥：真的话两件事不会同时发生。
  const ENGINE_LOCKS_REGISTRATION: bool

  // 补开通过程中如果某个租户失败，要不要把已经成功的租户退回去、登记本身作废。
  const ENGINE_ROLLS_BACK_LATE_FAILURE: bool

  // ───────────── 对扩展点的假设 ─────────────
  // init、exit 只收租户句柄，不读取任何「当前租户」之类的全局状态；
  // init 失败时只影响这个模块自己，不会把别的模块的状态搞坏。

  // ───────────── 状态 ─────────────

  type Event = { tenant: int, mod: int }

  type LateReg = { active: bool, targets: Set[int], doneOrder: List[int] }

  type State = {
    registeredModules: Set[int],     // 当前登记着的模块下标；一开始是 0..N-1
    tenants: Set[int],               // 已经建好的租户
    everUsed: Set[int],              // 用过的租户 id（建过、不管后来有没有销毁），不重复使用
    failedTenants: Set[int],         // 创建失败、已经回滚过的租户 id，不再重试（避免同一个 id 反复尝试）
    tenantModules: int -> Set[int],  // 每个租户，已经 init 成功、还没 exit 的模块下标
    initLog: List[Event],
    exitLog: List[Event],
    lateReg: LateReg,
    lateAttempted: bool,             // 补开通只试一次：不管成不成，试过了就不再重来
  }

  var s: State

  // ───────────── 小工具 ─────────────

  pure val N = MODULES.length()
  pure val LATE_INDEX = N

  pure def moduleCanFail(m: int): bool = if (m < N) MODULES[m].canFail else LATE_MODULE.canFail

  pure def reverseList(xs: List[int]): List[int] = xs.foldl([], (acc, x) => [x].concat(acc))

  pure def toEventsByMod(t: int, mods: List[int]): List[Event] =
    mods.foldl([], (acc, m) => acc.append({ tenant: t, mod: m }))

  pure def toEventsByTenant(ts: List[int], m: int): List[Event] =
    ts.foldl([], (acc, t) => acc.append({ tenant: t, mod: m }))

  pure def succeededPrefix(order: List[int], failAt: int): List[int] =
    range(0, failAt).foldl([], (acc, k) => acc.append(order[k]))

  pure def toSet(xs: List[int]): Set[int] = xs.foldl(Set(), (acc, x) => acc.union(Set(x)))

  // 模块名字必须唯一，这是启动时就能查的：对象是声明表本身，和运行状态无关。
  pure val wellFormed = MODULES.indices().forall(i => MODULES.indices().forall(j =>
    i != j implies MODULES[i].name != MODULES[j].name))

  // ───────────── 框架：固定的流程 ─────────────

  action init = s' = {
    registeredModules: (0.to(N - 1)), tenants: Set(), everUsed: Set(), failedTenants: Set(),
    tenantModules: Map(), initLog: [], exitLog: [],
    lateReg: { active: false, targets: Set(), doneOrder: [] }, lateAttempted: false,
  }

  // 建一个新租户：按登记顺序（或者落地选择的错误顺序）逐个 init；哪一步失败由
  // 业务回调的不确定表现决定；失败时按 ENGINE_ROLLS_BACK_ON_FAILURE 决定退不退。
  action newTenant = {
    // 一个租户 id 一生只用一次：建过（不管后来有没有被销毁）或者创建失败过，就不再重用，
    // 这样同一个 id 的日志只会有一段，前后顺序才有意义——现实里新租户的 id 本来也是不重复分配的。
    val avail = TENANT_IDS.exclude(s.everUsed).exclude(s.failedTenants)
    nondet t = (if (avail.size() > 0) avail else Set(-1)).oneOf()
    val ascOrder = range(0, N + 1).select(m => s.registeredModules.contains(m))
    val order = if (ENGINE_INITS_IN_ORDER) ascOrder else reverseList(ascOrder)
    val validFailOptions = Set(order.length()).union(
      (0.to(order.length() - 1)).filter(k => moduleCanFail(order[k])))
    nondet failAt = validFailOptions.oneOf()
    val succ = succeededPrefix(order, failAt)
    all {
      avail.size() > 0,
      not(ENGINE_LOCKS_REGISTRATION) or not(s.lateReg.active),
      s' = if (failAt == order.length())
             { ...s, tenants: s.tenants.union(Set(t)), everUsed: s.everUsed.union(Set(t)),
               tenantModules: s.tenantModules.put(t, toSet(order)),
               initLog: s.initLog.concat(toEventsByMod(t, order)) }
           else if (ENGINE_ROLLS_BACK_ON_FAILURE)
             // 整个租户创建失败：已经成功的模块按（相反或原样，取决于落地选择）顺序退回去；
             // 这个租户 id 记成失败过，不再重试，不然同一个 id 会反复产生新的一轮日志
             { ...s, initLog: s.initLog.concat(toEventsByMod(t, succ)),
               exitLog: s.exitLog.concat(toEventsByMod(t, if (ENGINE_ROLLS_BACK_REVERSED) reverseList(succ) else succ)),
               failedTenants: s.failedTenants.union(Set(t)) }
           else
             // 坏的落地：失败不回滚，租户带着一个缺口的模块集合被建了出来
             { ...s, tenants: s.tenants.union(Set(t)), everUsed: s.everUsed.union(Set(t)),
               tenantModules: s.tenantModules.put(t, toSet(succ)),
               initLog: s.initLog.concat(toEventsByMod(t, succ)) },
    }
  }

  // 销毁一个租户：按（相反或原样，取决于落地选择）顺序逐个 exit。
  action destroyTenant = {
    val avail = s.tenants
    nondet t = (if (avail.size() > 0) avail else Set(-1)).oneOf()
    val mods = s.tenantModules.get(t)
    val ascOrder = range(0, N + 1).select(m => mods.contains(m))
    val order = if (ENGINE_DESTROYS_IN_REVERSE) reverseList(ascOrder) else ascOrder
    all {
      avail.size() > 0,
      // 登记和销毁共用同一把写锁（S17-R10）：锁上的话，补开通进行到一半时不能把
      // 正在被它处理的租户销毁掉，不然补开通会摸到一个已经不存在的租户。
      not(ENGINE_LOCKS_REGISTRATION) or not(s.lateReg.active),
      s' = { ...s, tenants: s.tenants.exclude(Set(t)), tenantModules: s.tenantModules.set(t, Set()),
             exitLog: s.exitLog.concat(toEventsByMod(t, order)) },
    }
  }

  // 新模块登记（补开通）开始：对当前存在的租户拍一张快照，逐个补 init。
  // 这里只让补开通尝试一次（成或者放弃），不建模重试，不然补开通失败又重来一遍
  // 会对同一个租户再记一次「补开通」，和「同一个租户只建一次」的建模假设冲突。
  action beginLateRegister = all {
    not(s.lateReg.active), not(s.lateAttempted),
    s' = { ...s, lateReg: { active: true, targets: s.tenants, doneOrder: [] }, lateAttempted: true },
  }

  action lateRegisterStep = {
    val doneSet = toSet(s.lateReg.doneOrder)
    val remaining = s.lateReg.targets.exclude(doneSet)
    nondet t = (if (remaining.size() > 0) remaining else Set(-1)).oneOf()
    nondet ok = (if (LATE_MODULE.canFail) Set(true, false) else Set(true)).oneOf()
    all {
      s.lateReg.active, remaining.size() > 0,
      s' = if (ok)
             { ...s, tenantModules: s.tenantModules.set(t, s.tenantModules.get(t).union(Set(LATE_INDEX))),
               lateReg: { ...s.lateReg, doneOrder: s.lateReg.doneOrder.append(t) },
               initLog: s.initLog.append({ tenant: t, mod: LATE_INDEX }) }
           else if (ENGINE_ROLLS_BACK_LATE_FAILURE)
             // 失败：把已经成功补开通的租户逆序退回去，这次登记整体作废
             { ...s,
               tenantModules: s.lateReg.doneOrder.foldl(s.tenantModules,
                 (tm, tt) => tm.set(tt, tm.get(tt).exclude(Set(LATE_INDEX)))),
               exitLog: s.exitLog.concat(toEventsByTenant(reverseList(s.lateReg.doneOrder), LATE_INDEX)),
               lateReg: { active: false, targets: Set(), doneOrder: [] } }
           else
             // 坏的落地：失败了也不回滚，已经补开通的租户悄悄留着这个模块的状态，
             // 但模块本身并没有正式登记成功——这正是不一致的来源
             { ...s, lateReg: { active: false, targets: Set(), doneOrder: [] } },
    }
  }

  action finishLateRegister = {
    val remaining = s.lateReg.targets.exclude(toSet(s.lateReg.doneOrder))
    all {
      s.lateReg.active, remaining.size() == 0,
      s' = { ...s, registeredModules: s.registeredModules.union(Set(LATE_INDEX)),
             lateReg: { active: false, targets: Set(), doneOrder: [] } },
    }
  }

  action step = any { newTenant, destroyTenant, beginLateRegister, lateRegisterStep, finishLateRegister }

  // ───────────── 规则：必须一直成立的话 ─────────────

  /// 规则一：建租户时，同一个租户的 init 必须按模块下标从小到大发生（登记顺序）。
  val initInRegistrationOrder = s.initLog.indices().forall(a => s.initLog.indices().forall(b =>
    (a < b and s.initLog[a].tenant == s.initLog[b].tenant) implies s.initLog[a].mod < s.initLog[b].mod))

  /// 规则二：退回去（创建失败回滚、补开通失败回滚、销毁租户）都必须按相反顺序，
  /// 同一个租户相邻的两条退出记录，后一条的模块下标必须更小。
  val exitsInReverseOrder = s.exitLog.indices().forall(a =>
    (a + 1 < s.exitLog.length() and s.exitLog[a].tenant == s.exitLog[a + 1].tenant)
      implies s.exitLog[a].mod > s.exitLog[a + 1].mod)

  /// 规则三：创建失败时不能留下一个带缺口的租户——活着的租户，原来登记的每个
  /// 模块都必须真的 init 成功过。
  val noGappyTenant = s.tenants.forall(t => (0.to(N - 1)).forall(m => s.tenantModules.get(t).contains(m)))

  /// 规则四：新模块登记完成之后，当时存在的每个租户都必须被补开通恰好一次——
  /// 不多（两份）不少（漏掉），尤其是和「建新租户」同时发生的那个租户。
  val lateRegistrationExactlyOnce = (not(s.lateReg.active) and s.registeredModules.contains(LATE_INDEX)) implies
    s.tenants.forall(t => s.initLog.select(e => e.tenant == t and e.mod == LATE_INDEX).length() == 1)

  /// 规则五：补开通失败、登记被拒绝之后，不能有租户还留着这个模块的半成品状态。
  val lateFailureFullyRolledBack = (not(s.lateReg.active) and not(s.registeredModules.contains(LATE_INDEX))) implies
    s.tenants.forall(t => not(s.tenantModules.get(t).contains(LATE_INDEX)))

  val allRules = and { initInRegistrationOrder, exitsInReverseOrder, noGappyTenant,
                       lateRegistrationExactlyOnce, lateFailureFullyRolledBack }
}

// ───────────── 几张具体的模块表：计费、权限，后来加报表 ─────────────

module TenantModuleDecls {
  pure val coreModules = [
    { name: "计费", canFail: false },
    { name: "权限", canFail: true  },
  ]
  pure val reporting = { name: "报表", canFail: true }
  pure val duplicateNameModules = [
    { name: "计费", canFail: false },
    { name: "计费", canFail: true  },
  ]
}

// 好的：顺序建、失败逆序回滚、销毁逆序、补开通加锁且失败会回滚。
module A17_ok {
  import TenantModuleDecls.*
  import PerTenantInstance(MODULES = coreModules, LATE_MODULE = reporting, TENANT_IDS = Set(0, 1),
    ENGINE_INITS_IN_ORDER = true, ENGINE_ROLLS_BACK_ON_FAILURE = true, ENGINE_ROLLS_BACK_REVERSED = true,
    ENGINE_DESTROYS_IN_REVERSE = true, ENGINE_LOCKS_REGISTRATION = true, ENGINE_ROLLS_BACK_LATE_FAILURE = true).*
}
// 坏的：建租户时不按登记顺序 init。
module B17_wrong_init_order {
  import TenantModuleDecls.*
  import PerTenantInstance(MODULES = coreModules, LATE_MODULE = reporting, TENANT_IDS = Set(0, 1),
    ENGINE_INITS_IN_ORDER = false, ENGINE_ROLLS_BACK_ON_FAILURE = true, ENGINE_ROLLS_BACK_REVERSED = true,
    ENGINE_DESTROYS_IN_REVERSE = true, ENGINE_LOCKS_REGISTRATION = true, ENGINE_ROLLS_BACK_LATE_FAILURE = true).*
}
// 坏的：回滚和销毁都按原样顺序退，不是相反顺序。
module C17_not_reversed {
  import TenantModuleDecls.*
  import PerTenantInstance(MODULES = coreModules, LATE_MODULE = reporting, TENANT_IDS = Set(0, 1),
    ENGINE_INITS_IN_ORDER = true, ENGINE_ROLLS_BACK_ON_FAILURE = true, ENGINE_ROLLS_BACK_REVERSED = false,
    ENGINE_DESTROYS_IN_REVERSE = false, ENGINE_LOCKS_REGISTRATION = true, ENGINE_ROLLS_BACK_LATE_FAILURE = true).*
}
// 坏的：某个模块 init 失败，框架不回滚，租户带着缺口建了出来。
module D17_no_rollback {
  import TenantModuleDecls.*
  import PerTenantInstance(MODULES = coreModules, LATE_MODULE = reporting, TENANT_IDS = Set(0, 1),
    ENGINE_INITS_IN_ORDER = true, ENGINE_ROLLS_BACK_ON_FAILURE = false, ENGINE_ROLLS_BACK_REVERSED = true,
    ENGINE_DESTROYS_IN_REVERSE = true, ENGINE_LOCKS_REGISTRATION = true, ENGINE_ROLLS_BACK_LATE_FAILURE = true).*
}
// 坏的：补开通和新建租户不加锁，可能同时发生，新冒出来的租户被漏掉。
module E17_race_misses_tenant {
  import TenantModuleDecls.*
  import PerTenantInstance(MODULES = coreModules, LATE_MODULE = reporting, TENANT_IDS = Set(0, 1),
    ENGINE_INITS_IN_ORDER = true, ENGINE_ROLLS_BACK_ON_FAILURE = true, ENGINE_ROLLS_BACK_REVERSED = true,
    ENGINE_DESTROYS_IN_REVERSE = true, ENGINE_LOCKS_REGISTRATION = false, ENGINE_ROLLS_BACK_LATE_FAILURE = true).*
}
// 坏的：补开通某个租户失败，框架不回滚，已经补开通的租户悄悄留着半成品状态。
module F17_late_failure_not_rolled_back {
  import TenantModuleDecls.*
  import PerTenantInstance(MODULES = coreModules, LATE_MODULE = reporting, TENANT_IDS = Set(0, 1),
    ENGINE_INITS_IN_ORDER = true, ENGINE_ROLLS_BACK_ON_FAILURE = true, ENGINE_ROLLS_BACK_REVERSED = true,
    ENGINE_DESTROYS_IN_REVERSE = true, ENGINE_LOCKS_REGISTRATION = true, ENGINE_ROLLS_BACK_LATE_FAILURE = false).*
}
// 坏的：声明表自己写错了，两个模块用了同一个名字。
module G17_duplicate_name {
  import TenantModuleDecls.*
  import PerTenantInstance(MODULES = duplicateNameModules, LATE_MODULE = reporting, TENANT_IDS = Set(0, 1),
    ENGINE_INITS_IN_ORDER = true, ENGINE_ROLLS_BACK_ON_FAILURE = true, ENGINE_ROLLS_BACK_REVERSED = true,
    ENGINE_DESTROYS_IN_REVERSE = true, ENGINE_LOCKS_REGISTRATION = true, ENGINE_ROLLS_BACK_LATE_FAILURE = true).*
}

// ───────────── 检查清单：check.py 读这些行，逐条跑并和预期比对 ─────────────

// S32 自注册
// @check A_ok allRules ok
// @check A_ok wellFormed ok static
// @check B_scanner_misses_one collectionMatchesDecls violation
// @check C_duplicate_overwrite collectionMatchesDecls violation
// @check D_duplicate_keep_first collectionMatchesDecls violation
// @check E_duplicate_error_caught allRules ok
// @check F_not_frozen registryImmutableAfterFreeze violation
// @check F_not_frozen collectionMatchesDecls violation
// @check G_init_failure_silent initFailuresReported violation
// @check G_init_failure_silent collectionMatchesDecls ok
// @check H_bad_level wellFormed violation static

// S14 依赖就绪与聚合装配
// @check A14_ok allRules ok
// @check A14_ok wellFormed ok static
// @check B14_cyclic_handled allRules ok
// @check C14_ignores_deps startRespectsDependencies violation
// @check D14_stop_same_order stopInReverseOrder violation
// @check D14_stop_same_order startRespectsDependencies ok
// @check E14_no_wait_reason givenUpReportsWaiting violation
// @check F14_no_retry_limit retriesCapped violation
// @check G14_sticky_assembled aggregateReflectsReality violation
// @check H14_not_persisted arrivalsSurviveCrash violation
// @check H14_not_persisted aggregateReflectsReality ok
// @check I14_bad_decl wellFormed violation static

// S17 每租户实例
// @check A17_ok allRules ok
// @check A17_ok wellFormed ok static
// @check B17_wrong_init_order initInRegistrationOrder violation
// @check C17_not_reversed exitsInReverseOrder violation
// @check D17_no_rollback noGappyTenant violation
// @check D17_no_rollback initInRegistrationOrder ok
// @check E17_race_misses_tenant lateRegistrationExactlyOnce violation
// @check F17_late_failure_not_rolled_back lateFailureFullyRolledBack violation
// @check G17_duplicate_name wellFormed violation static
