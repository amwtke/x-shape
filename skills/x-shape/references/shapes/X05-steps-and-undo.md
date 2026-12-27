<!-- 由 tools/build_skill.py 从 shapes/X05-steps-and-undo.md 生成，不要手改。原文：https://github.com/amwtke/x-shape/blob/master/shapes/X05-steps-and-undo.md -->

# X05 步骤链与撤销：按固定顺序一步步做，失败按相反顺序退回

<!-- gen:head:begin -->
> **回答的问题**：一件事要分好几步完成：步骤的顺序谁定？中途失败时已经做了的怎么办？
> **变体**：[P01 顺序步骤链](P01-myluncher.md)、[S08 可逆步骤梯](S08-reversible-step-ladder.md)、[S09 作用域资源](S09-scoped-resource.md)
> **对应的设计模式**：模板方法、命令（部分）；备忘录（相关）
> **也叫**：管线（pipeline）、Saga（S08 的分布式版本）、RAII、try-with-resources、defer（S09）
<!-- gen:head:end -->

## 这个构形是什么

<!-- gen:what:begin -->
把一件事拆成有固定顺序的步骤，由框架挨个执行；需要回退时，每一步配一个撤销动作，框架按相反的顺序把已经做过的撤掉。业务只写每一步做什么、怎么撤。

**生活里的例子**

- 搭脚手架：一层层搭上去，拆的时候从最上面往下拆。
- 体检：按体检单上的顺序一项项做。
- 装修工序：拆旧、水电、泥瓦、木工、油漆，顺序不能乱。

**业务里的例子**

- 下单：校验→锁库存→扣余额→建订单→发通知，扣余额失败要放回库存。
- 开户的多步开通与失败回退。
- 发布流水线。
- 一次请求里打开的连接、加的锁、建的临时文件，结束时全部清理。

**业务文档里出现这些说法，就该想到它**：「步骤」「流程」「先……再……最后」「回滚」「补偿」「释放」「失败时恢复」
<!-- gen:what:end -->

> **机器能检查的描述**：[formal/X05-steps-and-undo.md](https://github.com/amwtke/x-shape/blob/master/formal/X05-steps-and-undo.md)。这个构形的规则在那里写成了检查器能跑的形式，和编程语言无关；落地时要定哪几件事、每种选择会有什么后果，也在那一页。

## 来历

这个构形的三个变体，一部分先有作者的仓库，再回内核里找对应物，一部分直接从内核里总结。P01 顺序步骤链来自作者的 MyLuncher 仓库，内核里的对应物是蓝牙驱动的初始化阶段表和 CPU 热插拔的向前部分。S08 可逆步骤梯主要从 CPU 热插拔（内核里管 CPU 核心上线下线的那一套）和 ALSA PCM（音频子系统里管播放启停的那一层）总结出来。S09 作用域资源取自设备驱动模型的资源托管和 DRM（图形显卡子系统）的同类做法。

| 取自哪个系统 | 它在那里解决什么问题 | 总结成了哪个变体 |
|---|---|---|
| 作者的 MyLuncher 仓库 | 一件事拆成几步，按优先级排好逐个跑，步骤之间靠同一个上下文对象传话 | P01 顺序步骤链 |
| 蓝牙初始化，`net/bluetooth/hci_sync.c:3625-3639` | 蓝牙设备初始化要分很多阶段，按表顺序一步步跑，出错就停 | P01 顺序步骤链 |
| CPU 热插拔，`kernel/cpu.c:1027-1037` | 一个 CPU 核心上线要经过很多状态，中途失败要掉头，把做过的逐个退回去 | S08 可逆步骤梯 |
| ALSA PCM，`sound/core/pcm_native.c:1230-1239` | 音频流的启动、暂停、恢复要涉及多个对象，一个失败其余要退回 | S08 可逆步骤梯 |
| 设备驱动模型的资源托管，`drivers/base/devres.c:496-537` | 驱动初始化时要拿很多资源，设备拔掉或初始化失败，要全部放回去，还不能漏 | S09 作用域资源 |
| DRM 的资源托管，`drivers/gpu/drm/drm_managed.c:65-81` | 显卡设备对象的生命周期比一次绑定更长，资源要跟着对象走，对象销毁时再放 | S09 作用域资源 |

带撤销的 S08 在内核里有 5 个独立子系统是表驱动的（CPU 热插拔、ALSA PCM、ASoC trigger、mac80211 状态阶梯、Rust pin-init），S09 在 5 个以上独立子系统里出现，所以它们是反复出现的做法，不是某一个子系统的特例。逐个变体的细节见下面「Linux 内核里」一节。

## 使用场景

需求里一件事被写成「先……再……最后……」，或者写着「失败要退回去」「用完必须释放」，就该想到它。需求写成「依次检查……任何一项不通过就结束」也算，那一类没有东西要撤销，但同样该排成步骤表，见下面「没有东西可撤销，照样该用它」。

- **下单（S08）**。需求写「下单要校验、锁库存、扣余额、建订单，哪一步失败，前面做的都要退回去」。不用它时，每一步后面跟一段手写的 `catch`，退回的顺序靠记忆，新加一步就漏一处。用了之后，框架定下「失败从失败点按相反顺序退」，业务只写每一步的做和撤销。以后加一步「扣积分」，在表里加一行并写好撤销，别处不用动。
- **租户开通与注销（S08）**。需求写「新租户入驻要建库、建账号、配权限、开通计费，注销就是倒着做一遍」。不用它时，开通和注销各写一份清单，时间长了两份对不上，注销后总剩些东西没清。用了之后，上线和下线共用同一张表，框架保证下线时同一张表倒着走。以后加一项开通动作，只在这张表里加一行；Spring 的 `SmartLifecycle` 按 phase 启动、按相反顺序停止，就是这个做法。
- **设备固件升级（S08）**。需求写「网关升级要停服务、备份配置、写新固件、重启，写失败要恢复原样」。不用它时，每种设备型号各写一段升级脚本，回退逻辑散在各处。用了之后，顺序和逆序回退由框架定，业务只写每一步做什么、怎么撤。以后支持新型号，填一张新表即可。
- **报表导出里的临时资源（S09）**。需求写「导出时要加分布式锁、建临时文件、开几个数据库游标，不管成功失败都要清理」，游标个数看用户选了几个维度。不用它时，到处是 `try/finally`，嵌套很深，漏一个就泄漏。用了之后，每拿一样东西就在同一次调用里登记归还动作，离开时框架按相反顺序全部归还。以后多拿一种资源，只多写一行带归还动作的获取调用；Spring 的 `TransactionTemplate.execute()` 由模板包办收尾，思路相同。
- **营销活动的多项预占（S09）**。需求写「下单可同时用优惠券、积分、满减额度，任何一项出问题，已经占用的都要退」，用了几项取决于用户的选择。不用它时，每种组合写一套回退分支，组合一多就写不下去。用了之后，每占一项就登记它的退回动作，框架负责退。以后新增一种可抵扣的权益，写一个带退回动作的占用调用就行。
- **开放平台的报文处理（P01）**。需求写「渠道报文进来，先验签，再解析，再校验字段，再转成内部格式，最后落库」。不用它时，一个大方法里堆满 `if`，每个渠道各抄一份。用了之后，顺序由步骤声明决定，步骤之间只通过一个上下文对象传话，业务只写每一步。以后加一个渠道，只补它独有的步骤；Spring 的 `AbstractApplicationContext.refresh()` 顺序写死、子类只填空方法，也是这种做法。
- **信贷申请的审核检查（P01）**。需求写「申请要依次检查身份、黑名单、收入、负债，任何一项不通过就结束」。不用它时，检查之间互相调用，改一项要读全部代码。用了之后，每项检查是一个步骤，提前结束和跳过某几项由框架统一处理。以后加一项检查，新写一个步骤并给它一个位置。
- **数据库变更发布（S08）**。需求写「版本发布要依次改表结构、刷数据、切流量，出问题能回退」。不用它时，回退脚本和发布脚本分开维护，经常对不上。用了之后，每个变更动作带着自己的撤销，回滚时按相反顺序执行；Django 迁移的 `database_forwards()` 与 `database_backwards()` 就是这样配对的。以后加一个变更，写好这一对方法并放进序列。

**它是业务逻辑的默认骨架**

一段逻辑只要能拆成有先后的几步，比如一个大的处理拆成 A→B→C，就可以用这个构形来写。这样的逻辑到处都是：一串校验、一串计算、报文的解析和转换、下单、退款、开户、发布。所以它是 17 个构形里使用范围最广的一个，拿到一段业务逻辑，先用它排一张步骤表，再往表上挂别的构形。

分两档用：

- **只往前走的，用 P01 顺序步骤链就够。** MyLuncher 是它在 Java 里的一份落地：每步一个类、标一个顺序号，引擎按顺序号排好挨个调用，步骤之间只通过一个上下文对象传话。整件事在一个数据库事务里时也用这一档，回滚交给事务。
- **中途失败要把前面做的退回去的，用 S08。** 在上一档的基础上，每一步在三种里选一种写明：做了可以撤销；不留下东西，无需撤销；做了就收不回。收不回的步骤放在表的最后，它后面不能再有会失败的步骤。跨了事务边界的操作（中间调了外部系统，或者分成了几个事务）属于这一档。

**P01 这一档在代码里有两种落法，先选轻的。** 步骤表是先把顺序想清楚的工具，不等于一定要写步骤类和引擎：

| | 一个方法顺序调用（默认） | 登记成清单，由引擎挨个跑 |
|---|---|---|
| 什么时候用 | 步骤就固定那几个，都由你这个模块自己写 | 有一条成立就用它：步骤会随需求增减；别的模块要往里加步骤；一串判断里好几处会提前得出结论；要按单跳过某几步；要统一记录每一步的结果 |
| 长什么样 | 每一步一个小方法，主方法里只有一行行调用，读这个方法就等于看步骤表 | 每步一个类或一行登记，带顺序号，引擎负责排序、跳过、提前结束 |
| 照着写 | [一个方法顺序调用](https://github.com/amwtke/x-shape/blob/master/archs/spring/x5/P01-plain-sequence.md) | [步骤登记成清单](https://github.com/amwtke/x-shape/blob/master/archs/spring/x5/P01-listed-steps.md)、[MyLuncher](P01-myluncher.md) |

两种都不是「一个大方法从头写到尾」：每一步仍然是独立的一小块，顺序仍然只写在一处。以后出现右边那一列的情形，再从左边换到右边，步骤的内容不用重写。

排成步骤表是好的做法，哪怕只有三步（后两条是登记成清单之后才有的）：

- 每一步很小，各管一件事，可以单独测。
- 顺序只写在一处。想知道这段逻辑先做什么后做什么，看一张表，不用读完一个大方法。
- 加一步、删一步、调顺序，不用动别的步骤，因为步骤之间不互相调用。
- 跳过某几步、提前结束、出错记录，由框架统一做，不用每一步各写一遍判断。
- 不同的人、不同的模型写出来是同一个样子：一步一个单元，名字和位置都有定规。

用别的语言时照同样的结构做：一个步骤接口、一处集中的顺序声明、一个上下文对象、一个不含业务逻辑的引擎。不需要照搬 MyLuncher 的代码。

聚合支付平台的试做里有一组数字可以参考。业务代码里一共找出 28 个多步操作，其中 13 个跨了事务边界。这 13 个里只有下单相关的 3 个排成了步骤表；退款、分账、结算出款的 7 个流程，结构和下单几乎一样（占坑、登记待办、调渠道、按结果分支收尾），却各自手写了一遍一百多行的补偿分支。补偿本身没有查出遗漏，但同一套逻辑写了四遍，而且哪一步配哪个撤销要读完整个方法才看得出来。

这个构形不依赖语言和存储。落地时要定的几件事（进度记在哪、进程没了怎么接着走、结果不明的步骤怎么办），以及每种选择的后果，见 [formal/README.md](https://github.com/amwtke/x-shape/blob/master/formal/README.md)，那里有一份机器检查过的描述。

**没有东西可撤销，照样该用它**

这个构形的名字里有「撤销」，容易让人以为只有「做了要能退回去」的流程才用得上。不是的。撤销是 S08 那一档才需要的东西。**只要一段逻辑能排出先后顺序，哪怕它什么都不改、只是一连串判断，就该用 P01 排成步骤表。** 用一个方法还是登记成清单，照上面那张表选。这时候用它图的不是回退，是让人一眼看清这段逻辑先看什么后看什么。

最容易漏掉的就是这一类：**一串判断，中间随时可能得出结论直接返回**。风控定性、准入审核、资格校验、路由选择、报价计算，都是这个形状。它们不写数据库，没有东西要撤，所以一不留神就被写成一个长方法。

**怎么认出来**。看到一个方法同时有这几个特征，它就该拆成步骤表，而且该登记成清单：

- 方法里有 `// 1.` `// 2.` `// 3.` 这样的编号注释 —— 作者自己已经认定它是分步骤的了，只是没把步骤变成代码结构；
- 有好几个 `return`，每个前面都带一段准备工作，而且这些准备工作长得很像；
- 方法长到要翻屏才看得完，但每一段其实互不相干。

**一个真实例子**。下面这段来自一个聚合支付平台的风控定性方法，`RiskGuardService.assess`，一个方法 113 行，作者自己在注释里标了 7 步。先看原样（略去与此处无关的赋值）：

```java
public RiskAssessment assess(RiskCommand command) {
    // …参数校验…

    // 1. Idempotency: an existing decision is final and is returned without any side effect.
    Optional<RiskDecision> existing = decisionRepository.findByOrderNo(orderNo);
    if (existing.isPresent()) {
        return toAssessment(existing.get());
    }

    // …从 command 里取出 settle、amount、cardNoHash、device、clientIp、ipGeo 等十来个局部变量…

    // 2. Merchant lookup.
    MerchantDirectory.MerchantSnapshot merchant = merchantDirectory.require(merchantId);
    if (merchant == null) {
        throw new BusinessException(ErrorCode.MERCHANT_NOT_FOUND, "商户不存在: " + merchantId);
    }
    RiskEvalContext ctx = new RiskEvalContext(command, merchant, now, settle, cardNoHash, device);

    // 3. Black list first: direct rejection.
    List<RiskListEntry> blackHits = matchEntries(RiskListType.BLACK, merchantId, device, clientIp, cardNo, cardNoHash);
    if (!blackHits.isEmpty()) {
        Map<String, Object> details = new LinkedHashMap<>();
        details.put("listType", RiskListType.BLACK.name());
        details.put("entries", blackHits.stream().map(this::entrySummary).toList());
        Map<String, Object> hit = hit(RULE_BLACKLIST, "黑名单", RULE_BLACKLIST, 100,
                RiskDecisionType.REJECT, RULE_BLACKLIST, details);
        String json = hitDetailsJson(List.of(), List.of(hit), 100, null);
        return persistDecision(command, orderNo, merchantId, amount, settle, cardNoHash, device, clientIp,
                ipGeo, 100, RiskDecisionType.REJECT, RULE_BLACKLIST, json, now, false);
    }

    // 4. Merchant paused by risk growth alert: direct reject, never creates another review.
    if (merchant.riskPaused()) {
        Map<String, Object> details = new LinkedHashMap<>();
        details.put("merchantId", merchantId);
        details.put("riskPaused", true);
        Map<String, Object> hit = hit(RULE_MERCHANT_RISK_PAUSED, "商户风控暂停", RULE_MERCHANT_RISK_PAUSED,
                100, RiskDecisionType.REJECT, RULE_MERCHANT_RISK_PAUSED, details);
        String json = hitDetailsJson(List.of(), List.of(hit), 100, null);
        return persistDecision(command, orderNo, merchantId, amount, settle, cardNoHash, device, clientIp,
                ipGeo, 100, RiskDecisionType.REJECT, RULE_MERCHANT_RISK_PAUSED, json, now, false);
    }

    // 5. White list: skip scoring/frequency, but HIGH_RISK_MERCHANT_CAP is still enforced.
    //    （又是一段三十行的 if 块，里面再次构造 details、hit、json，然后两处 persistDecision）

    // 6. Evaluate all ACTIVE rules by ascending priority through the registry.
    // 7. Aggregate. → 第四次 persistDecision
}
```

毛病不在哪一段写得不好，而在整体：

- 第 3、4、5、7 步各有一遍「构造 `details` → 构造 `hit` → 转 `json` → 调 `persistDecision`」。那个 `persistDecision` 有 15 个参数，在这一个方法里被调了 4 次，每次 3 行。
- 想知道「命中白名单时到底还跑不跑限额规则」，得读到第 5 步中间；想知道「黑名单和商户暂停哪个优先」，得通读前四步。
- 第 2 步之后那十几个局部变量（`settle`、`cardNoHash`、`device`…）要一路带到方法末尾，所以后面每一段都看得见它们，哪一段真正用到了哪几个，看不出来。
- 想单独测「商户被暂停时直接拒绝」，没有别的办法，只能构造一整个 `RiskCommand` 把整个方法跑一遍。

排成步骤表之后是这样：

| 顺序 | 步骤 | 做什么 | 可能直接结束吗 |
|---|---|---|---|
| 10 | 已有结论直接返回 | 查历史决策 | 是，返回原结论 |
| 20 | 取商户 | 查商户快照放进上下文 | 否（查不到抛异常） |
| 30 | 黑名单 | 命中就定性为拒绝 | 是 |
| 40 | 商户风控暂停 | 暂停就定性为拒绝 | 是 |
| 50 | 白名单 | 命中就只留封顶规则 | 否，改写上下文里的待跑规则 |
| 60 | 跑规则 | 按优先级逐条评估，命中项记进上下文 | 否 |
| 70 | 汇总定性 | 按命中项和阈值得出结论 | 否 |
| 80 | 落决策 | 把上下文里的结论写库 | 否 |

代码上长这样。先是上下文——原来那十几个局部变量和「当前有没有结论」都放在这里，步骤之间只通过它传话：

```java
public class RiskContext {
    final RiskCommand command;
    MerchantSnapshot merchant;
    List<Map<String, Object>> evaluated = new ArrayList<>();
    List<Map<String, Object>> hits = new ArrayList<>();
    List<RiskRule> rulesToRun;          // 第 50 步可能把它缩小到只剩封顶规则
    RiskDecisionType decision;          // 定性结果，由某一步填上
    String reason;
    int score;
    RiskAssessment result;              // 第 10 步命中幂等时直接放这里
    boolean finished;                   // 置上就不再往下走

    void decide(RiskDecisionType d, String reason, int score) {
        this.decision = d; this.reason = reason; this.score = score;
    }
    void finishWith(RiskAssessment r) { this.result = r; this.finished = true; }
}
```

每一步是一个小类，只管一件事。黑名单这一步，原来 11 行塞在大方法里，现在是：

```java
@Order(30)
class BlacklistStep implements Step<RiskContext> {
    public String name() { return "黑名单"; }

    public void execute(RiskContext ctx) {
        List<RiskListEntry> hits = matchEntries(RiskListType.BLACK, ctx);
        if (hits.isEmpty()) return;                   // 没命中就什么都不做，交给下一步

        Map<String, Object> details = Map.of(
                "listType", RiskListType.BLACK.name(),
                "entries", hits.stream().map(this::entrySummary).toList());
        ctx.hits.add(hit(RULE_BLACKLIST, "黑名单", RULE_BLACKLIST, 100,
                RiskDecisionType.REJECT, RULE_BLACKLIST, details));
        ctx.decide(RiskDecisionType.REJECT, RULE_BLACKLIST, 100);
    }
}
```

注意它**不落库、不返回、不知道自己是第几步**，只是在上下文里留下「我认为该拒绝」。商户暂停那一步同理，原来那 11 行几乎原样搬过来，只把结尾的 `persistDecision(...)` 换成 `ctx.decide(...)`。

落库收成表的最后一步，整个链里只有这一处：

```java
@Order(80)
class PersistDecisionStep implements Step<RiskContext> {
    public String name() { return "落决策"; }

    public void execute(RiskContext ctx) {
        RiskDecision entity = toEntity(ctx);          // 原来 15 个参数，现在从上下文里取
        decisionRepository.save(entity);
        if (ctx.decision == RiskDecisionType.REVIEW) {
            reviewService.createReview(entity);
        }
        ctx.finishWith(toAssessment(entity));
    }
}
```

幂等那一步是唯一会半路结束整条链的（最后一步也置 `finished`，但那是正常走到头）：

```java
@Order(10)
class ExistingDecisionStep implements Step<RiskContext> {
    public String name() { return "已有结论直接返回"; }

    public void execute(RiskContext ctx) {
        decisionRepository.findByOrderNo(ctx.command.orderNo())
                .ifPresent(d -> ctx.finishWith(toAssessment(d)));   // 置上 finished，后面都不跑
    }
}
```

顺序只写在一处，`assess` 本身缩成三行：

```java
public RiskAssessment assess(RiskCommand command) {
    RiskContext ctx = new RiskContext(command);
    ladder.run(ctx);           // 引擎按 @Order 排好挨个跑，看到 finished 就停
    return ctx.result;
}
```

关键在于**第 80 步只写一次**。原来四处重复的「构造明细、转 JSON、落库」，现在是表的最后一步，前面的步骤只往上下文里放结论，不自己落库。于是：

- 想知道这段逻辑的顺序，看那张表就够了，不用读代码。
- 「白名单命中时跑不跑限额规则」变成第 50 步里 `ctx.rulesToRun = …` 一行的事，写在哪一眼就看见。
- 加一条新的定性规则，就是加一个带 `@Order` 的小类，别的步骤一行都不用改。
- 每一步可以单独测：造一个 `RiskContext`，跑这一步，看它有没有填 `decision`、填成什么。原来要构造整个 `RiskCommand` 把 113 行跑一遍。
- 十几个局部变量不再一路带到方法末尾。每一步用到什么就从上下文里取什么，用不到的看不见。

上面「改写后」的代码是为这一页写的示意，不是从某个仓库里摘的；「原样」那段是真实代码。两段放在一起是为了说明拆法，不是说必须照这个命名来。

这里需要的框架能力只有一个：**某一步得出结论后能结束整条链**。P01 里就是 `processContext.isFinished()`，引擎每跑完一步看一眼，为真就不再往下走（见 [P01 顺序步骤链](P01-myluncher.md)）。Spring Security 的过滤器链是同一个做法：每个过滤器要么放行给下一个，要么自己把响应写掉、整条链就结束了。

**另一个真实例子：这次有东西要撤**

同一个仓库里的结算出款，`SettlementService.payoutSettlement`，161 行。它和上面那个风控方法的区别在于：**每一步都真的改了东西**，有的改在自己库里，有的改在外面。先看它的步骤和各步留下了什么：

| 它的第几段 | 做什么 | 留下了什么 | 撤得回吗 |
|---|---|---|---|
| 1 | 已成功就直接返回 | 什么都没留 | — |
| 2 | 校验单据状态、商户状态 | 什么都没留 | — |
| 3 | 按最新已验证账户刷新收款账户 | 改了单据字段、写了事件日志、写了审计 | 能，存下旧值即可 |
| 4 | 状态改成「出款中」并保存 | 改了单据状态、写了事件日志 | 能，改回去 |
| 5 | 待结算余额预检 | 什么都没留 | — |
| 6 | **调代付渠道** | **钱出去了** | **撤不回** |
| 7 | 记账 | 账务分录 | 能，冲正 |
| 8 | 状态改成「成功」并保存 | 改了单据状态 | 能 |
| 9 | 建风险保证金 | 多了一条保证金记录 | 能 |
| 10 | 发结算结果通知 | 投递了通知 | 撤不回，但无害 |

**问题出在第 6 步的位置。** 原代码在调完代付渠道之后，还有第 7 步记账：

```java
// Call the payout gateway (external system simulation)
PayoutGateway.PayoutResult result;
try {
    result = payoutGateway.payout(new PayoutGateway.PayoutRequest(
            settlementNo, merchantId, order.getAccountBankName(), order.getAccountAccountNo(),
            order.getAccountAccountName(), order.getPayoutAmount(), SettlementConstants.CURRENCY));
} catch (Exception e) { … }
if (!result.success()) {
    return failPayout(order, failCode, failMessage, now);
}

// Ledger posting (same transaction): if it throws, the exception propagates and rolls back the
// PAYING_OUT state to GENERATED/FAILED so the payout can be retried.
ledgerPort.postSettlementPayout(new LedgerPort.SettlementPayoutPosting(
        merchantId, settlementNo, order.getPayoutAmount(), order.getReserveAmount(), order.getSettlementAmount()));
```

注释自己写明了：记账抛异常时，事务回滚，单据状态退回 `GENERATED/FAILED`，**好让这笔出款可以重试**。可是钱在上一步已经打出去了。单据退回可重试状态，下一次重试会**再调一次代付渠道**。这个仓库里的代付网关没有任何按单号去重的逻辑，每次调用都生成一个新的流水号：

```java
public PayoutResult payout(PayoutRequest request) {
    …
    return PayoutResult.ok(txnNo, "MOCK_PAYOUT_OK txnNo=" + txnNo + …);   // 每次都是新流水号
}
```

也就是说，只要记账失败一次，商户就可能收到两笔钱。

S08 的规矩正是为了堵这一类：**撤不回的步骤放在表的最后，它后面不能再有会失败的步骤。** 把表重排，第 6 步往后挪：

| 顺序 | 步骤 | 这一步属于哪种 |
|---|---|---|
| 10 | 已成功直接返回 | 不留痕 |
| 20 | 校验单据与商户状态 | 不留痕 |
| 30 | 刷新收款账户 | 可撤销 |
| 40 | 置为出款中 | 可撤销 |
| 50 | 余额预检 | 不留痕 |
| 60 | 记账（先扣） | 可撤销 |
| 70 | 建风险保证金 | 可撤销 |
| 80 | **调代付渠道** | **不可撤销，放最后** |
| 90 | 置为成功、发通知 | 不留痕（通知失败不影响出款） |

每一步写成一对动作，`execute` 和 `undo`：

```java
@Order(60)
class LedgerPostingStep implements Step<PayoutContext> {
    public String name() { return "记账"; }

    public void execute(PayoutContext ctx) {
        ledgerPort.postSettlementPayout(new SettlementPayoutPosting(
                ctx.merchantId, ctx.settlementNo, ctx.payoutAmount,
                ctx.reserveAmount, ctx.settlementAmount));
    }

    public void undo(PayoutContext ctx) {                 // 第 80 步失败时框架会调它
        ledgerPort.reverseSettlementPayout(ctx.settlementNo);   // 冲正，不是删分录
    }
}

@Order(80)
class CallPayoutGatewayStep implements Step<PayoutContext> {
    public String name() { return "调代付渠道"; }

    public void execute(PayoutContext ctx) {
        PayoutResult r = payoutGateway.payout(ctx.toRequest());
        if (!r.success()) {
            throw new StepFailed(r.failCode(), r.failMessage());   // 抛出去，框架按相反顺序撤前面的
        }
        ctx.payoutTxnNo = r.payoutTxnNo();
    }

    // 不写 undo：这一步撤不回，所以它必须是最后一个会失败的步骤
}
```

这样一来，记账失败发生在打款之前，框架按相反顺序把第 40、30 步撤掉，钱一分没出，重试是安全的；而第 80 步一旦成功，后面只剩置状态和发通知，都不会让整件事失败。**「撤不回的放最后」这条规矩，在表上是一眼能看出来的；写在一个 161 行的方法里，就得读完全文才知道顺序对不对。**

**两个例子的区别**

| | 风控定性（P01） | 结算出款（S08） |
|---|---|---|
| 每一步做什么 | 只看、只判断 | 真的改了东西 |
| 失败了要做什么 | 什么都不用做 | 把前面做过的按相反顺序撤回 |
| 步骤要写几个方法 | 一个 `execute` | 一对 `execute` + `undo` |
| 为什么要用步骤表 | 让人看清顺序、好加好测 | 同左，**外加**保证撤销不漏、顺序不错 |
| 最要紧的一条规矩 | 某步得出结论能结束整条链 | 撤不回的步骤放最后，后面不能再有会失败的 |

判断用哪一档，看一件事：**这段逻辑里有没有步骤留下了外面看得见的东西**（打了款、发了短信、改了别人的库、调了外部系统）。有，用 S08，每步配撤销；没有，或者整件事在一个数据库事务里、回滚交给事务，用 P01 就够。

**所以判断该不该用它，只问一句话**：这段逻辑能不能排出「先做什么、再做什么」？能，就排成表。有没有东西要撤销，决定的是用 P01 还是 S08 这一档，不决定用不用。

**不适合的场景**

- 要先问各方「能不能」，全体同意再真做，没确认之前什么都不能动：用 X06 先验后提交，不要先做再撤。
- 下一步去哪儿要看事件和条件，会分支、会回头：用 X08 状态机。
- 成批的数据、要缓冲和并行处理：用 X09 数据流图。
- 对外已经生效、撤不回来的动作（发短信、打款到外部账户）：不要放在需要撤销的步骤中间，放在表的最后，或者另外设计补偿。
- 按顺序执行、失败后只走一条固定的清理路径，没有逐步撤销：用 P01 就够，不需要 S08。

## 你早就见过它

<!-- gen:seen:begin -->
**Linux 内核里**：CPU 热插拔的状态阶梯、`devm_*` 资源托管。详见下面「Linux 内核里」一节。

**业界软件里最常见的几处**（每一行都对照官方文档或官方源码核对过）：

| 软件 | 在哪里 | 怎么对上的 | 变体 |
|---|---|---|---|
| [Node.js 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/nodejs.md) | Koa `app.use((ctx, next) => …)`、Express `app.use()` | 中间件成栈，每个靠 `next()` 把请求交给下游。 | P01 |
| [Python 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/python.md) | Django `MIDDLEWARE` 设置 | 请求按列表自上而下经过各中间件，响应按相反顺序回来。 | P01 |
| [Spring](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spring.md) | `AbstractApplicationContext.refresh()` | 步骤顺序由框架写死，子类只覆盖 `onRefresh()` 等空方法；中途失败则销毁已建 bean 并取消刷新。 | P01 |
| [Python 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/python.md) | Django 迁移的 `database_forwards()` 与 `database_backwards()` | 每个 operation 有做和撤销两个方法，回滚迁移时按相反顺序逐个调用撤销。 | S08 |
| [MySQL](https://github.com/amwtke/x-shape/blob/master/shapes/compare/mysql.md) | InnoDB undo log、`ROLLBACK TO SAVEPOINT` | undo 记录说明如何撤销对聚簇索引记录的最近一次修改；回滚到保存点只撤销保存点之后的修改。 | S08 |
| [Python 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/python.md) | 标准库 `contextlib.ExitStack` | 边做边登记清理回调，离开 `with` 块时按登记的相反顺序全部执行。 | S09 |

<details>
<summary>全部 30 处对照：Spring 5、Spring Boot 2、Redis 1、Kafka 2、MySQL 4、Node.js 5、Python 5、Spark 3、Elasticsearch 3（点开看）</summary>

写着「部分对应」的行，是只对上一部分，差在哪里写在同一格里。出处链接在各软件的对照页。

| 软件 | 在哪里 | 怎么对上的 | 变体 |
|---|---|---|---|
| [Spring](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spring.md) | Spring Batch：`SimpleJobBuilder` 的 `start(step).next(step)` | 步骤按声明顺序执行；步骤间共享数据靠 `ExecutionContextPromotionListener` 提升到 job 的 `ExecutionContext`。 | P01 |
| [Spring](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spring.md) | `AbstractApplicationContext.refresh()` | 步骤顺序由框架写死，子类只覆盖 `onRefresh()` 等空方法；中途失败则销毁已建 bean 并取消刷新。 | P01 |
| [Spring](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spring.md) | `SmartLifecycle.getPhase()` | 启动按 phase 从小到大 `start()`，停止按相反顺序；默认 phase 是 `Integer.MAX_VALUE`，最晚启动最先停。 | S08 |
| [Spring](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spring.md) | `JdbcTemplate`、`TransactionTemplate.execute()` | 部分对应：连接的归还、事务的提交或回滚都由模板包办，业务只写回调，成败都会收尾。 | S09 |
| [Spring](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spring.md) | `HandlerInterceptor.afterCompletion()` | 部分对应：只对 `preHandle` 已返回 true 的拦截器调用，且按相反顺序；返回 false 的那个自己不调。处理成功时也照样调，所以是收尾，不是失败才做的撤销。 | S09 |
| [Spring Boot](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spring-boot.md) | `SpringApplication.run()` + `SpringApplicationRunListener` | 准备环境、建上下文、刷新、调 runners，顺序写死在 run 里，各阶段有 started、ready 等回调。 | P01 |
| [Spring Boot](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spring-boot.md) | 优雅停机：`SmartLifecycle` 的停止阶段 | 部分对应：停止时最早一步先让 web server 拒新请求并等在途请求，再停其它 SmartLifecycle。 | S08 |
| [Redis](https://github.com/amwtke/x-shape/blob/master/shapes/compare/redis.md) | `MULTI`、`EXEC` | 命令先入队，`EXEC` 时按顺序逐条执行；某条出错，其余照常执行，文档明说不支持回滚。 | P01 |
| [Kafka](https://github.com/amwtke/x-shape/blob/master/shapes/compare/kafka.md) | Connect 的 `transforms` 配置与 `Transformation` | 每条记录按 transforms 里列出的名字依次经过各个转换。 | P01 |
| [Kafka](https://github.com/amwtke/x-shape/blob/master/shapes/compare/kafka.md) | `Producer`、`Consumer` 接口都继承 `Closeable` | 部分对应：可放进 try-with-resources，由 close() 统一收尾，但不登记每项资源的归还动作。 | S09 |
| [MySQL](https://github.com/amwtke/x-shape/blob/master/shapes/compare/mysql.md) | `Sql_cmd_dml::execute()`、`execute_inner()` | execute() 固定依次做 prepare、开表、查权限、锁表、execute_inner（先优化后执行），子类填 precheck、prepare_inner 等虚方法。 | P01 |
| [MySQL](https://github.com/amwtke/x-shape/blob/master/shapes/compare/mysql.md) | InnoDB undo log、`ROLLBACK TO SAVEPOINT` | undo 记录说明如何撤销对聚簇索引记录的最近一次修改；回滚到保存点只撤销保存点之后的修改。 | S08 |
| [MySQL](https://github.com/amwtke/x-shape/blob/master/shapes/compare/mysql.md) | 原子 DDL，`mysql.innodb_ddl_log` | DDL 分准备、执行、提交、善后四步，准备时写的日志定义了前滚和回滚的办法，崩溃后据此收场。 | S08 |
| [MySQL](https://github.com/amwtke/x-shape/blob/master/shapes/compare/mysql.md) | `MEM_ROOT`、`THD::mem_root` | 部分对应：生命期相近的小块内存都从 arena 里分，命令处理完整块释放，没有逐项的归还动作。 | S09 |
| [Node.js 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/nodejs.md) | Koa `app.use((ctx, next) => …)`、Express `app.use()` | 中间件成栈，每个靠 `next()` 把请求交给下游。 | P01 |
| [Node.js 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/nodejs.md) | npm 脚本 `preinstall`、`install`、`postinstall` | 安装流程里固定顺序的步骤，每一步可以有也可以没有。 | P01 |
| [Node.js 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/nodejs.md) | Knex 迁移文件的 `exports.up`、`exports.down` | 每个迁移一对做与撤销的函数，`migrate:rollback` 撤销最近一批。 | S08 |
| [Node.js 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/nodejs.md) | Node 核心 `stream.pipeline()` | 出错时对其余尚未结束的流调用 `destroy(err)`，不留下没关的流。 | S09 |
| [Node.js 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/nodejs.md) | `using` 声明与 `Symbol.dispose`（Node 24.0.0 起） | 离开作用域时，按声明的相反顺序调用各资源的释放方法。 | S09 |
| [Python 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/python.md) | scikit-learn `Pipeline(steps)` | `steps` 是（名字，估计器）的列表，数据按这个顺序依次经过每一步。 | P01 |
| [Python 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/python.md) | Django `MIDDLEWARE` 设置 | 请求按列表自上而下经过各中间件，响应按相反顺序回来。 | P01 |
| [Python 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/python.md) | Django 迁移的 `database_forwards()` 与 `database_backwards()` | 每个 operation 有做和撤销两个方法，回滚迁移时按相反顺序逐个调用撤销。 | S08 |
| [Python 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/python.md) | 标准库 `contextlib.ExitStack` | 边做边登记清理回调，离开 `with` 块时按登记的相反顺序全部执行。 | S09 |
| [Python 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/python.md) | pytest fixture 中 `yield` 之后的清理代码 | 测试结束后按 fixture 建立的相反顺序，逐个执行各自 `yield` 之后的代码。 | S09 |
| [Spark](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spark.md) | `Pipeline` 的 `stages` | 各阶段按声明的顺序执行，Estimator 先 fit，Transformer 直接 transform。 | P01 |
| [Spark](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spark.md) | `QueryExecution`：`analyzed`、`optimizedPlan`、`sparkPlan`、`executedPlan` | 每条查询按同一顺序经过分析、优化、物理计划、执行这几个阶段。 | P01 |
| [Spark](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spark.md) | `TaskContext.addTaskCompletionListener()` | 任务里登记清理回调，任务成功、失败或被取消时都会执行。 | S09 |
| [Elasticsearch](https://github.com/amwtke/x-shape/blob/master/shapes/compare/elasticsearch.md) | ingest `Pipeline`、`on_failure` | 处理器按声明顺序处理文档，出错时转去 on_failure 里的处理器。 | P01 |
| [Elasticsearch](https://github.com/amwtke/x-shape/blob/master/shapes/compare/elasticsearch.md) | 分析器：字符过滤器、分词器、词元过滤器 | 文本按固定顺序依次经过三类组件，组合起来就是一个自定义分析器。 | P01 |
| [Elasticsearch](https://github.com/amwtke/x-shape/blob/master/shapes/compare/elasticsearch.md) | `Releasables.close(…)` | 部分对应：一次释放一批 `Releasable`，其中一个出错也继续释放其余，但不保证相反顺序。 | S09 |

</details>
<!-- gen:seen:end -->

## 用起来是什么样

### 框架管什么

- 步骤的执行顺序由声明决定，业务代码不写循环，也不自己决定下一步是谁。
- 逐个调用每一步，一步抛错就按已经约定的方式处理：要么整体中止（P01），要么掉头逆序撤销（S08、S09）。
- （S08）失败时从失败点开始，对已经做完的步骤按相反顺序调用各自的撤销动作，直到回到出发状态。
- （S08）正常下线时，同一张步骤表倒着走一遍，不需要另写一份下线清单。
- （S09）资源一旦登记了归还动作，不管流程是正常走完还是中途失败，离开这段流程时都会被归还，归还顺序和申请顺序相反。
- 步骤之间只通过一个共享的上下文对象传话，框架不允许某一步直接调用另一步。

### 你写什么

- 每个步骤一个实现：一个类或一个回调函数，写这一步该做的事，大概几行到几十行。
- （P01、S08）步骤在声明顺序或顺序编号上占一个位置；位置由声明决定，不在运行时拼凑。
- （S08）如果这一步要能撤销，再写一个撤销函数；如果这一步天生做不了撤销或者不需要撤销，要显式写明「不需要撤销」，不能把这一项空着。
- （S09）每申请一样资源，在申请的同一次调用里就带上它的归还动作，不另外登记。
- 需要在步骤之间传递的数据（账户号、订单号、已经算出来的中间结果），写在共享的上下文对象的字段里。

### 写错了谁来拦
| 写错的情况 | 谁来拦 | 内核里的做法 |
|---|---|---|
| 某一步没写撤销也没写「不需要撤销」 | 运行时检查 | `kernel/cpu.c:953` 的 `cpuhp_step_empty` 把没有回调的台阶直接跳过，不报错，仅约定；真被调用到空台阶时 `kernel/cpu.c:184-186` 只 `WARN_ON_ONCE(1)` 后返回 0 |
| 撤销函数自己又抛错 | 运行时检查 | `kernel/cpu.c:1035` 的 `WARN_ON(cpuhp_invoke_callback_range(false, ...))` 只告警不重试；`include/linux/device/devres.h:19` 的 `dr_release_t` 和 `include/drm/drm_managed.h:13` 的 `drmres_release_t` 都是无返回值的函数类型，从类型上就不给失败留出口 |
| 资源申请成功但登记归还动作失败 | 运行时检查 | `include/linux/device/devres.h:169-181` 的 `__devm_add_action_or_reset` 在登记失败时立刻就地调用一次归还动作，不留下没登记的资源 |
| 对外生效、不可撤销的动作写到了步骤表中间 | 只能靠评审 | ALSA 的 `snd_pcm_action_stop` 这张表（`sound/core/pcm_native.c:1554`）本身没有 `undo_action` 字段，表示这类操作设计成不可回滚；内核没有机器检查「不可回滚的动作必须放在最后」，只靠约定 |
| 步骤顺序写在步骤自己身上，而不是由声明顺序决定 | 编译器 | `enum cpuhp_state` 的枚举值固定了顺序，使用者只能占枚举里留出的动态区，例如 `include/linux/cpuhotplug.h:123-124` 的 `CPUHP_BP_PREPARE_DYN`，没有另写数字的入口 |
| 表没有覆盖所有应该覆盖的类型 | 编译器 | `sound/soc/soc-dapm.c:1781-1782` 用 `BUILD_BUG_ON(ARRAY_SIZE(dapm_up_seq) != SND_SOC_DAPM_TYPE_COUNT)` 在编译期保证表的长度和类型数量一致 |

这张表里「编译器」「启动时校验」「运行时检查」三类，落地成业务框架时应当做成步骤表或资源定义 `build()` 时的检查，或者至少做成一个单元测试，不要留到代码评审才发现。

## 变体：怎么选

<!-- gen:variants:begin -->
先回答这个问题：**要不要撤销？撤销清单是事先定好的，还是边做边记的？**

| 变体 | 什么时候用它 | 它规定了什么 | 详细 |
|---|---|---|---|
| **P01 顺序步骤链** | 只往前走，不撤销：步骤按声明的顺序执行，靠上下文传话。 | 一件事拆成几个步骤，框架按声明的顺序挨个执行，步骤之间只通过一个共享的上下文对象传话。 | [源码走读](P01-myluncher.md) |
| **S08 可逆步骤梯** | 步骤事先就能列成一张表，失败时要把已经做过的撤回来。 | 一串有固定顺序的步骤，每步配一个撤销。做到一半失败，框架从失败点按相反顺序把已做的撤掉；正常下线就是同一张表倒着走。 | [规格卡](S08-reversible-step-ladder.md) · [源码走读](https://github.com/amwtke/x-shape/blob/master/shapes/examples/S08-reversible-step-ladder.md) |
| **S09 作用域资源** | 事先不知道会拿到哪些资源，只能边拿边登记，离开时统一归还。 | 每拿到一样资源，就顺手登记它的归还动作；离开这段流程时，不管成功还是失败，框架按相反顺序全部归还。 | [规格卡](S09-scoped-resource.md) · [源码走读](https://github.com/amwtke/x-shape/blob/master/shapes/examples/S09-scoped-resource.md) |
<!-- gen:variants:end -->

## Linux 内核里

静态声明的有序步骤在内核里到处都是，几乎每个子系统的初始化、安装、提交流程都是这个样子；真正带撤销、失败逆序回滚的可逆步骤梯证据更集中，目前找到 5 个独立子系统有表驱动实现（CPU 热插拔、ALSA PCM、ASoC trigger、mac80211 状态阶梯、Rust pin-init），另有若干子系统是手写的阶梯形态而不是表驱动。

| 变体 | 内核里的哪一块 | 框架是谁 | 接进来的各家要写什么 |
|---|---|---|---|
| P01 | 蓝牙 `hci_sync` 初始化阶段表 | `net/bluetooth/hci_sync.c:3625-3639` 的 `hci_init_stage_sync` 按下标顺序跑表，首错即停 | 每一步写成表里一行，函数签名只接收设备对象 `hdev`，不接收独立的上下文 |
| P01 | CPU 热插拔状态阶梯（只看向前走的部分） | `kernel/cpu.c` 的遍历函数按 `enum cpuhp_state` 的枚举序逐步调用 | 每个子系统在固定锚点之后的动态区占一个位置（`include/linux/cpuhotplug.h:123-124` 的 `CPUHP_BP_PREPARE_DYN`） |
| S08 | CPU 热插拔（带回滚的完整形态） | `kernel/cpu.c:1027-1037` 的 `cpuhp_up_callbacks` 失败后调 `cpuhp_reset_state` 翻转方向，逆序调用撤销 | 每个状态位登记一对 `startup`/`teardown` 回调，撤销回调不得返回错误 |
| S08 | ALSA PCM 的启动、暂停、恢复 | `sound/core/pcm_native.c` 用静态 `const` 的 `struct action_ops` 表描述每类操作的做、撤销、收尾三段 | 填一张四段式的表；不可回滚的操作（如 stop）表里不填 `undo_action` 这一项 |
| S09 | 设备驱动模型的资源托管 | `drivers/base/devres.c:496-537` 在设备解绑时反向遍历登记链，逐个调用归还动作 | 调用 `devm_` 开头的某个获取函数，或者自定义资源时用 `include/linux/device/devres.h:169-181` 的 `devm_add_action_or_reset` 登记一个归还函数 |
| S09 | DRM 所有者对象的资源托管 | `drivers/gpu/drm/drm_managed.c:65-81` 在引用计数归零时正向遍历登记链释放，作用域比设备绑定期更长 | 调用 `drmm_kzalloc` 之类的入口，或用 `drmm_add_action_or_reset` 登记释放动作 |

每个变体各有一页源码走读，见上面「变体：怎么选」表格的最后一列。

## 对应的设计模式

<!-- gen:gof:begin -->
| 模式 | 关系 | 说明 | 业界软件里的例证 |
|---|---|---|---|
| 模板方法 Template Method | 部分 | 步骤的骨架固定在框架里，每一步的内容留给业务。它也是所有构形共同的底层做法，所以没有单独立为构形。 | [Spring](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spring.md)：`AbstractApplicationContext.refresh()`<br>[Spring Boot](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spring-boot.md)：`SpringApplication.run()` + `SpringApplicationRunListener`<br>[Spring](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spring.md)：`JdbcTemplate`、`TransactionTemplate.execute()`<br>[MySQL](https://github.com/amwtke/x-shape/blob/master/shapes/compare/mysql.md)：`Sql_cmd_dml::execute()`、`execute_inner()` |
| 命令 Command | 部分 | 带撤销的步骤就是带 undo 的命令。 | [Python](https://github.com/amwtke/x-shape/blob/master/shapes/compare/python.md)：Django 迁移的 `database_forwards()` 与 `database_backwards()`<br>[Node.js](https://github.com/amwtke/x-shape/blob/master/shapes/compare/nodejs.md)：Knex 迁移文件的 `exports.up`、`exports.down` |
| 备忘录 Memento | 相关 | 撤销时需要的现场要在做的时候存下来。 |  |

23 个模式的完整对照见 [compare/design-patterns.md](https://github.com/amwtke/x-shape/blob/master/shapes/compare/design-patterns.md)，例证的出处在各软件的对照页里。
<!-- gen:gof:end -->

## 别用错

<!-- gen:confuse:begin -->
- 和 X06 先验后提交：已经做了再撤回来（补偿），用 X05；没确认之前不真做（预留），用 X06。
- 和 X08 状态机：每次都按同一个顺序走，用步骤链；下一步去哪儿取决于事件和条件，用状态机。
- 和 X09 数据流图：一次处理一个请求，用步骤链；成批的数据、要缓冲和并行，用数据流图。
- 和 X15 恢复与对账：X05 的撤销清单在内存里，进程中途没了就丢了；要扛得住重启，动手前把意图记到持久的地方，用 X15。
- 用一个方法还是登记成清单：步骤固定、都由自己写，一个方法顺序调用几个小方法就够；步骤会增减、别的模块要加、要按单跳过某几步、好几处会提前得出结论、要统一记录每步的结果，有一条才登记成清单（P01）。
<!-- gen:confuse:end -->

## 最小示意

下面是示意，没有编译过，类名和方法名都不是定稿。

```java
enum OrderStep { LOCK_STOCK, DEBIT_BALANCE, CREATE_ORDER, NOTIFY_CUSTOMER }

static final StepLadder<OrderCtx> ORDER_LADDER = StepLadder.<OrderCtx>builder("place-order")
    .step(OrderStep.LOCK_STOCK,     ctx -> stock.lock(ctx.sku(), ctx.qty()),
                                    ctx -> stock.unlock(ctx.sku(), ctx.qty()))
    .step(OrderStep.DEBIT_BALANCE,  ctx -> ctx.debitId(balance.debit(ctx.account(), ctx.amount())),
                                    ctx -> balance.credit(ctx.account(), ctx.debitId()))
    .step(OrderStep.CREATE_ORDER,   ctx -> ctx.orderId(orders.create(ctx.req())),
                                    ctx -> orders.cancel(ctx.orderId()))
    .irreversibleTail()                        // 之后的步骤不可失败、不可撤销
    .step(OrderStep.NOTIFY_CUSTOMER, ctx -> mailer.sendBestEffort(ctx.orderId()))
    .build();                                  // 顺序、覆盖、撤销缺失在这里检查，错误一次性抛出

Outcome o = ORDER_LADDER.run(new OrderCtx(req));   // 扣余额失败：框架自动把锁定的库存放回去
```

扣余额这一步失败时，框架从失败点往回走，只对已经做完的「锁库存」调用它的撤销动作把库存放回去，不涉及还没走到的「建订单」和「发通知」。这是 S08 可逆步骤梯的写法，参考 S08 卡第 5 节的落地草图改写成下单场景。

如果这件事不需要撤销，只是按顺序往前走、失败就整体中止，那就是 P01 顺序步骤链，作者的 MyLuncher 仓库里已经有这个写法的真实实现。如果撤销清单事先定不下来，要在流程里边拿资源边登记归还动作、数量取决于运行时数据，那就是 S09 作用域资源。

- **框架规定死的**：步骤的执行顺序、失败后逆序撤销的调用方式、不可回头段只能在表的最后。
- **业务自由填的**：每一步具体做什么、怎么撤销，以及要不要撤销。
- **build() 会拒绝的**：某一步既没写撤销函数也没有显式声明「不需要撤销」；`irreversibleTail()` 之前出现了不带撤销的步骤；整张表一个步骤都没有。
