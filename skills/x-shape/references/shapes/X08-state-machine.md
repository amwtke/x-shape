<!-- 由 tools/build_skill.py 从 shapes/X08-state-machine.md 生成，不要手改。原文：https://github.com/amwtke/x-shape/blob/master/shapes/X08-state-machine.md -->

# X08 状态机：对象在有限个状态之间按规定的路线流转

<!-- gen:head:begin -->
> **回答的问题**：一个业务对象有明确的几个状态：什么状态下允许什么操作？谁能把它推到下一个状态？
> **变体**：[P02 状态机](P02-statemachine.md)、[S42 一次性凭据](S42-one-time-credential.md)、[S54 幂等受理](S54-idempotent-receipt.md)
> **对应的设计模式**：状态（直接）
> **也叫**：有限状态机（FSM）、工作流引擎（BPMN）、审批流、一次性令牌（OTT）、防重放（nonce、序号窗口）、幂等键（Idempotency-Key）、收件箱（Inbox）、去重表
<!-- gen:head:end -->

## 这个构形是什么

<!-- gen:what:begin -->
把状态、事件、允许的转移、转移的条件和动作声明成一张图，交给框架执行。图上没有的走法一律被拒绝，业务代码里不再到处写「如果当前状态是……」。有一种最小的状态机单独拿出来说：发出去的凭据，或者对方请求里带的编号，只认一次。它的图只有「没用过、用过」一条不能回头的路，难处在「没用过才标成已用」这一步必须一次做完，以及第二次来了怎么处置。还有一种挨着它：同一件事对方照约定可能再发一遍，受理的一方按键认出来，不办两遍，按上一次办到哪一步给个交代。

**生活里的例子**

- 快递：已揽收→运输中→派送中→已签收。
- 红绿灯。
- 请假单：提交→主管审批→人事备案，驳回就退给申请人。

**业务里的例子**

- 审批流。
- 订单、支付单、退款单的状态。
- 工单流转。
- 合同和账户的生命周期。
- 验证码、重置链接、授权码的核销。
- 支付请求超时后商户按原订单号重发、第三方回调重复推送：同一笔只办一次。

**业务文档里出现这些说法，就该想到它**：「状态」「流转」「审批」「驳回」「只有……状态才能」「生命周期」「只能用一次」「防重放」「幂等」「重复提交」「重发」
<!-- gen:what:end -->

> **机器能检查的描述**：[formal/X08-state-machine.md](https://github.com/amwtke/x-shape/blob/master/formal/X08-state-machine.md)。这个构形的规则在那里写成了检查器能跑的形式，和编程语言无关；落地时要定哪几件事、每种选择会有什么后果，也在那一页。

## 来历

这个构形先来自作者自己的仓库 statemachine：一个把审批流程图声明成状态、事件和转移，交给引擎执行的小框架。有了它之后，才回到 Linux 内核里找对应物，结果是内核里状态机很多，但几乎没有状态机引擎，常见写法是一个状态变量加一个修改它的函数。所以下表里标 P02 的内核行只是同类做法的对照，不是 P02 的来源；标 S42 的三行是 S42 的内核证据，见表后第二段。

| 取自哪个系统 | 它在那里解决什么问题 | 总结成了哪个变体 |
|---|---|---|
| 作者的仓库 statemachine | 采购、请假这类审批流程，要保证只走图上画过的路，写错的定义在构建时就报错 | P02 状态机 |
| USB Type-C 的 TCPM（端口协商），`drivers/usb/typec/tcpm/tcpm.c:1411` | 步骤多、分支多，约 138 个状态，几乎所有转移都从 `tcpm_set_state` 一处进出 | P02 状态机（对照） |
| SCSI 设备（内核里的存储设备层），`drivers/scsi/scsi_lib.c:2509` | 设备状态只许按白名单改，不在白名单就拒绝 | P02 状态机（对照） |
| USB 设备，`drivers/usb/core/hub.c:2194` | 设备插上、枚举、拔掉，状态集中在一个函数里改，到了终态就不再变 | P02 状态机（对照） |
| conntrack 的 TCP（连接跟踪，内核防火墙用来记录每条连接走到哪一步），`net/netfilter/nf_conntrack_proto_tcp.c:134` | 根据收到的包判断连接下一步该到哪个状态，非法的包要标出来 | P02 状态机（对照） |
| IPsec 收包的防重放，`net/xfrm/xfrm_input.c:689`（`xfrm_replay_advance`） | 开着防重放窗口时，同一条安全关联下每个序号只认一次；先校验（ESP 还要解密），通过了才把序号记成见过 | S42 一次性凭据 |
| DRM 的认证号，`drivers/gpu/drm/drm_auth.c:113`（`drm_authmagic`） | 客户端领一个号交给显示服务器核销，核销一次就划掉，再来返回错误 | S42 一次性凭据 |
| 密钥环的请求授权，`security/keys/key.c:467`（`key_invalidate`） | 内核发给辅助程序一把授权钥匙，建指定的那一把钥匙要凭它，这件事办完（建成或拒绝）它就作废 | S42 一次性凭据 |
| NFS 服务端的重复应答缓存，`fs/nfsd/nfscache.c:466`（`nfsd_cache_lookup`） | 客户端没收到应答会把请求原样重发，创建、删除不能做两次；在办的丢掉，办完的回存下的应答 | S54 幂等受理 |

P02 没有规格卡，它在内核一侧的依据是普查：`existing-shapes-in-kernel.md` 第 2 章查了 14 个内核状态机，多数是枚举加 `switch` 或一张白名单，只有 conntrack 的 TCP 是一张真正的转移表，连它也没有构建期检查，所以这里不说「内核里反复出现状态机引擎」。更早的源头是协议状态机：TCP 的连接状态在 1981 年的 RFC 793 里就已定义，见 [compare/linux-and-industry.md](https://github.com/amwtke/x-shape/blob/master/shapes/compare/linux-and-industry.md)。逐个内核实例的细节见下面「Linux 内核里」一节。

第二个变体 S42 是 2026-12-25 加的。它先在对照 Spring Security 时反复出现（一次性登录令牌、授权码、轮换的刷新令牌、防重放），再回内核找到对应做法。它的状态图小到不用画，只有「没用过、用过」，所以 P02 那套声明和校验用不上；要紧的是「没用过才标成已用」这一步一次做完，这一点内核里有 4 家的证据，见 [S42 规格卡](S42-one-time-credential.md) 第 4 节。

第三个变体 S54 是 2026-12-28 加的。它和 S42 认领的手法一样，都是一步占住；分开它们的是第二次来的是谁。S42 当它是误用，拒绝就完了；S54 当它是照约定重发，要按上一次办到哪了给个交代。所以它的记录不止「用过、没用过」，有在办、已完成、失败过、结局不明四种。内核里能对上的是「认出重复就不再做」和记录有上限这两条，记录和业务一起落盘、结局不明停下这些内核里没有，见 [S54 规格卡](S54-idempotent-receipt.md) 第 8 节。

## 使用场景

需求里出现「只有处于某某状态才能做某某」「做完某步就变成某某状态」，或者附了一张带分支的流程图，就该想到它，用 P02。需求里出现「只能用一次」「用过就作废」「不能被重放」，用 S42。需求里出现「重复提交只生效一次」「超时重试不能扣两次」「回调重推照样回成功」，用 S54。用户连点、刷新重交也算重复提交，但第二次只要报「页面已失效请刷新」就够的，用 S42。如果这个对象除了「没用过、用过」还有别的状态和走法（比如优惠券还能过期、能转赠），仍用 P02，核销那一步照 S42 一次做完。

- **订单状态流转（P02）**。需求写「已发货的订单不能再改收货地址，已签收七天内才能申请售后」。不用它时，每个接口开头都有一串 `if (status == ...)`，加一个状态要翻遍所有接口。用了之后，框架定下「当前状态加事件只能去唯一的下一个状态」，业务只写状态枚举、事件枚举和每条边。以后加一个「部分发货」状态，改转移表，漏掉的走法在构建时报错。

- **退款单的流转（P02）**。需求写「退款申请先审核，通过后打款，打款失败可以重试，已到账的不能再改」。不用它时，打款回调、人工审核、定时补偿各自改状态字段，同一张单偶尔被两路同时改成矛盾的状态。用了之后，所有改状态都走 `fire`，图上没有的走法抛 `NoTransitionException`，终态上不许挂出边，业务只写条件和动作。以后加「部分退款」，多画几条边。

- **风控审核申请（P02）**。需求写「申请额度先机审，金额超过阈值转人工，人工可以驳回，申请人审核期间可以撤回」。不用它时，金额分流和驳回藏在 service 里的嵌套判断，评审时看不出有哪些走法。用了之后，分流写成一个活动加两条条件互补的边，撤回和驳回一眼可见。以后调整金额门槛，只改常量。

- **会员账户的生命周期（P02）**。需求写「账户冻结后不能下单，可以解冻，注销后不可恢复」。不用它时，「是否冻结」「是否注销」是几个布尔字段，组合出本不该存在的状态，比如既冻结又已注销。用了之后，状态是一个枚举，注销是终态，没有出边，业务只写每条边上的条件，例如「欠款为零才能注销」。以后加「休眠」状态，加一个枚举值和几条边。

- **优惠券的使用状态（P02）**。需求写「券领取后才能使用，使用后不能再用，过期的不能使用也不能退回」。不用它时，核销、过期、退回三处代码各判一遍状态，漏判就出现一张券用两次。用了之后，核销是「已领取」上的一个事件，过期由定时任务发事件，终态拒绝一切后续事件。以后加「已转赠」，只加边。

- **重置密码的链接（S42）**。需求写「链接 15 分钟内有效，只能用一次，只能改发起人自己的密码」。不用它时，代码先查「这个链接用过没有」，再改密码，最后标记已用；两个请求同时到，都查到没用过，密码被改两次。用了之后，框架定下顺序：先核对链接是发给谁的、过没过期，再用一条同时带「未用」「未过期」两个条件的更新把它认领下来，认领成功才改密码；业务只写怎么生成、绑给谁、有效期和要办的事。以后加「短信验证码登录」，再写一份定义，核销的代码不用重写；短信码位数少，还要另外限错误次数和发送次数，重新发送时作废旧码。

- **第三方支付回调的防重放（S42）**。需求写「同一条通知只处理一次，有人把旧通知重新发过来要拒绝」。不用它时，各个回调接口各自查一遍流水表，有的先入账再查。用了之后，框架先验签、看时间戳，再把「渠道加通知编号」用唯一键记下，记成功才入账；业务只写验签和入账。这里的前提是渠道从不原样重发。渠道没收到成功就自动重推，或要求「重复通知也回成功」的，那是幂等受理，用 S54，见下面「别用错」。

- **支付请求按商户订单号防重（S54）**。需求写「商户超时会用同一订单号重发，不能扣两次，重发要拿得到原来的支付单号」。不用它时，接口先查订单号在不在，不在就扣款；两次请求同时到，都查到不在，扣两次。用了之后，框架先用唯一键插一条「在办」，插进了才扣款；撞上的按记录状态回话：在办拒绝，已完成回原结果，结局不明转人工。业务只写订单号、金额这几个比对字段和扣款本身。以后加一个退款接口，再写一份定义。

- **同一账期的结算任务（S54）**。需求写「同一账期只能跑一次，运营点两次要说清是在跑、跑完了还是上次失败了」。不用它时，靠一个内存标志或一次查表，重启或两台机器就挡不住。用了之后，键是业务线加账期，记录长期留着；第二次按状态回「正在跑」「已办过」，上次失败的从进度接着做（S53）。以后加别的批任务，只换键和办理函数。

- **发布单的流转（P02）**。需求写「发布单先审批，灰度没问题才能全量，出问题可以回滚」。不用它时，发布平台里每种动作按钮各有一套状态判断，按钮该不该亮靠前端猜。用了之后，当前状态下允许哪些事件就是转移表里的查询结果，页面和接口共用同一张表。以后加一个「预发验证」环节，改转移表即可。

- **设备的在线状态（P02）**。需求写「设备激活后才能下发指令，离线时指令排队，报废后不再接收任何消息」。不用它时，消息处理函数里先判一堆设备状态，每加一种消息就要再判一遍。用了之后，消息进来先作为事件交给状态机，不允许的直接拒绝，业务只写动作，例如「上线时下发排队的指令」。以后加一种设备状态，只加枚举值和边。

- **客户工单的流转（P02）**。需求写「工单由一线受理，需要时转专家，客户确认解决后才能关闭，关闭后可以重开一次」。不用它时，转派、关闭、重开各写一份状态判断，「重开一次」这类条件散在三个类里。用了之后，每条边带条件和动作，「重开一次」写成一个 guard；框架本身不保存当前状态，由业务存进自己的工单表（Spring 的 Statemachine 也是把流程声明成一张图）。以后加一个「待客户补充材料」状态，在图上加边，其余不动。

**只拿它当校验表，等于只用了一成**

这是实测中最常见的半途而废：状态机建起来了，业务也真的在用，但只用了「查表、不许乱走」这一层，把它当成 `if-else` 的替代品。X08 真正省事的地方——**条件、动作、监听者挂在边上**——一个没碰，于是每个状态变化的方法里，前后还是各抄一遍同样的七步。

**怎么认出来**：状态机的调用长这样，`transition` 返回一个新状态，然后下面全是手写的活儿。

```java
PlannedOrderStatus to = stateMachine.transition(from, RELEASE);   // 只判了合法性
scheduledReceiptService.createGenerated(...);                      // 真正的活儿在外面
order.setStatus(to);
orderRepository.save(order);
writeAudit(order.getId(), "RELEASE", from, to, user.username(), now, remark);
```

只要 `transition` 的返回值被赋给一个变量、接着在方法体里继续干活，就说明动作没有挂到边上。

**一个真实例子。** 一份物料需求计划系统，计划订单有三个动作：确认、释放、撤销释放。它没有按 `StateMachine<P, E, C>` 接口来，而是自己写了一个同名的小类型，只有三个方法：`next`、`transition`、`table`。转移表本身写得很规矩——不可变、重复声明在构建时报错、图上没有的走法抛状态冲突：

```java
private final StateMachine<PlannedOrderStatus, PlannedOrderAction> machine =
        StateMachine.<PlannedOrderStatus, PlannedOrderAction>builder()
                .add(PLANNED,  FIRM,           FIRMED)
                .add(FIRMED,   RELEASE,        RELEASED)
                .add(RELEASED, CANCEL_RELEASE, FIRMED)
                .build();
```

问题出在用它的地方。三个服务方法原样如下（已略去备注赋值）：

```java
public PlannedOrderResponse firm(String id, String remark) {
    AuthUser user = CurrentUserContext.require();
    return gate.locked(() -> gate.inTransaction(() -> {
        PlannedOrderEntity order = requireOrder(id);
        PlannedOrderStatus from = order.getStatus();
        PlannedOrderStatus to = stateMachine.transition(from, PlannedOrderAction.FIRM);
        Instant now = Instant.now();
        order.setStatus(to);
        order.setFirmedBy(user.username());
        order.setFirmedAt(now);
        order.setUpdatedAt(now);
        orderRepository.save(order);
        writeAudit(order.getId(), "FIRM", from, to, user.username(), now, remark);
        dirtyMarker.markItem(order.getItemCode());
        return toResponse(order);
    }));
}

public PlannedOrderResponse release(String id, String remark) {
    AuthUser user = CurrentUserContext.require();
    return gate.locked(() -> gate.inTransaction(() -> {
        PlannedOrderEntity order = requireOrder(id);
        PlannedOrderStatus from = order.getStatus();
        PlannedOrderStatus to = stateMachine.transition(from, PlannedOrderAction.RELEASE);
        Instant now = Instant.now();
        scheduledReceiptService.createGenerated(order.getItemCode(), order.getReceiptPeriod(),
                order.getQty(), order.getId());          // ← 这一行是 release 独有的
        order.setStatus(to);
        order.setReleasedBy(user.username());
        order.setReleasedAt(now);
        order.setUpdatedAt(now);
        orderRepository.save(order);
        writeAudit(order.getId(), "RELEASE", from, to, user.username(), now, remark);
        dirtyMarker.markItem(order.getItemCode());
        return toResponse(order);
    }));
}

public PlannedOrderResponse cancelRelease(String id, String remark) {
    AuthUser user = CurrentUserContext.require();
    return gate.locked(() -> gate.inTransaction(() -> {
        PlannedOrderEntity order = requireOrder(id);
        PlannedOrderStatus from = order.getStatus();
        PlannedOrderStatus to = stateMachine.transition(from, PlannedOrderAction.CANCEL_RELEASE);
        Instant now = Instant.now();
        scheduledReceiptService.removeGeneratedForOrder(order.getId());   // ← 这一行是它独有的
        order.setStatus(to);
        order.setReleasedBy(null);
        order.setReleasedAt(null);
        order.setUpdatedAt(now);
        orderRepository.save(order);
        writeAudit(order.getId(), "CANCEL_RELEASE", from, to, user.username(), now, remark);
        dirtyMarker.markItem(order.getItemCode());
        return toResponse(order);
    }));
}
```

三个方法各二十行，**真正不同的只有一行**：释放时登记一笔在途订单，撤销释放时把它撤掉；确认时一行都没有。其余十九行在三处一字不差地重复：取锁、开事务、查单、读旧状态、查表、取时间、改状态、改经办人字段、存库、写审计、标脏、转响应。

**另写一个小类型，丢掉的不只是动作。** 现成的实现摆在那里，`build()` 一调就能拿到十八个方法，它却从零写了一个只有 `next`、`transition`、`table` 三个方法的类——连同接口上另外那十几个方法带来的便利一起扔了：`acceptedEvents` 没了，页面上哪个按钮该亮只能前端自己判断，判断逻辑和转移表迟早对不上；`canFire` 没了，想「先问能不能做」只能真做一次再回滚；`phaseOf`／`eventOf` 没了，接口收到的字符串要自己 `valueOf` 加 try-catch；`isTerminal` 没了，终态判断变成一串 `==`；活动那一套压根无处可挂，将来真要分流就得推倒重写。

照着构形该怎么改：

- **先按 `StateMachine<P, E, C>` 接口来**，别自己造一个只会查表的小类型。
- **登记和撤销在途订单是「动作」**，挂到那条边上。X08 的骨架写着「转移成功才依次执行动作」，这两件事正是边上的动作，不该出现在服务方法里。
- **写审计是「监听者」**，一次注册，所有转移都走它。现在三处各调一遍 `writeAudit`，动作名 `"FIRM"`、`"RELEASE"`、`"CANCEL_RELEASE"` 还是手敲的字符串——而事件枚举里本来就有这三个名字，抄一遍纯属多余，敲错了也没人拦。
- **标脏同样是监听者**，三个方法都调了 `dirtyMarker.markItem`，没有一次是例外。
- 剩下的取锁、开事务、查单、存库，是每条边都一样的外壳，收进一个 `fire(id, 事件, 备注)` 里。

改完之后，三个方法各剩一行：

```java
public PlannedOrderResponse firm(String id, String remark) {
    return fire(id, PlannedOrderAction.FIRM, remark);
}
public PlannedOrderResponse release(String id, String remark) {
    return fire(id, PlannedOrderAction.RELEASE, remark);
}
public PlannedOrderResponse cancelRelease(String id, String remark) {
    return fire(id, PlannedOrderAction.CANCEL_RELEASE, remark);
}
```

那些重复的活儿，回到它们该在的地方——转移表上。下面按仓库现有 API 写，条件、动作、活动、监听者四样都用上了：

```java
enum PoPhase implements PhaseEnum {
    PLANNED, FIRMED, RELEASED, SOURCING_ROUTING,
    PURCHASE_REQUESTED, WORK_ORDER_CREATED, CANCELLED }
enum PoEvent implements EventEnum {
    FIRM, RELEASE, CANCEL_RELEASE, OBSOLETE,
    ROUTE_BUY, ROUTE_MAKE }                      // 后两个由活动自动发出

record PoCtx(String orderId, String itemCode, int qty,
             int releasePeriod, int receiptPeriod,
             int currentPeriod, SourceType source) {}

StateMachine<PoPhase, PoEvent, PoCtx> plannedOrder =
    StateMachineBuilder.<PoPhase, PoEvent, PoCtx>create("planned-order")
        .name("计划订单")
        .initState(PLANNED)
        .terminalState(PURCHASE_REQUESTED, WORK_ORDER_CREATED, CANCELLED)

        .transition(PLANNED, FIRM, FIRMED)

        // 条件：下达期没到，不许提前释放；动作：登记一笔在途订单
        .transition(FIRMED, RELEASE, RELEASED,
            ctx -> ctx.context().releasePeriod() <= ctx.context().currentPeriod(),
            ctx -> scheduledReceipts.createGenerated(ctx.context().itemCode(),
                       ctx.context().receiptPeriod(), ctx.context().qty(),
                       ctx.context().orderId()))

        // 动作：撤销释放必须把那笔在途一并撤掉，不能只改状态
        .transition(RELEASED, CANCEL_RELEASE, FIRMED, null,
            ctx -> scheduledReceipts.removeGeneratedForOrder(ctx.context().orderId()))

        // 条件：只有还没被确认过的建议订单，才允许被新一轮运算作废
        .transition(PLANNED, OBSOLETE, CANCELLED,
            ctx -> ctx.context().releasePeriod() > ctx.context().currentPeriod())

        // 活动：释放后按物料来源自动分流，采购件开采购申请，自制件开生产工单
        .activity(SOURCING_ROUTING, Activity.decide(
            po -> po.source() == SourceType.PURCHASED ? ROUTE_BUY : ROUTE_MAKE))
        .transition(RELEASED, ROUTE_BUY,  SOURCING_ROUTING)
        .transition(SOURCING_ROUTING, ROUTE_BUY,  PURCHASE_REQUESTED,
            null, ctx -> purchaseRequests.create(ctx.context()))
        .transition(SOURCING_ROUTING, ROUTE_MAKE, WORK_ORDER_CREATED,
            null, ctx -> workOrders.create(ctx.context()))

        // 监听者：每条边都要做的两件事，注册一次，不再在方法里各抄一遍
        .listener(this::writeAudit)                                   // 用 ctx.event() 当动作名
        .listener(ctx -> dirtyMarker.markItem(ctx.context().itemCode()))
        .build();                       // 定义有错在这里一次性抛出
```

调用方只发事件，活动会把分流自动走完，走到该等人了才停：

```java
plannedOrder.fireAndRun(RELEASED, ROUTE_BUY, ctx);
```

四样东西各管一摊，别混：

| | 它负责什么 | 这个例子里是 |
|---|---|---|
| **条件** guard | 这条边**能不能走**，返回布尔值 | 下达期没到不许释放；确认过的不许被作废 |
| **动作** action | 这条边走通后**顺带做什么**，只在这条边上发生 | 登记在途订单、撤掉在途订单、开采购申请 |
| **活动** activity | 到了这个状态后**该往哪儿走**，返回要发的事件或「等人」 | 按物料来源分流到采购或自制 |
| **监听者** listener | **每条边**都要做的事，注册一次全局生效 | 写审计流水、标记物料需要重算 |

常见的三处错位，照着自查：

- 把本该是动作的事写在服务方法里 —— 就是上面那份真实代码的毛病，一行业务换来十九行重复。
- 把本该是条件的判断写成动作里的 `if` —— 条件为假时状态不该变，写在动作里状态已经改完了,再回滚就晚了。
- 把本该是活动的分流写成两个接口 —— 「同一个状态加同一个事件只能有一个目标」是框架定死的，要分叉就加一个中转状态挂活动，而不是让调用方自己判断该调哪个接口。

**检验标准：再加一个动作要改几处。** 改之前，新增一个「作废已确认订单」要把那二十行再抄一遍，审计字符串再手敲一个；少写一行 `dirtyMarker.markItem`，重算时就会漏掉这个物料，而且不报错、不崩溃，只是算出来的数字悄悄不对。改之后只多一行转移表，审计和标脏自动跟上。

**活动不是必选项，但别因为用不上就把另外三样一起丢了。** 那份真实代码里的三个动作全是人点出来的，不挂活动是对的；错在条件、动作、监听者同样一个没用。四样里用几样看业务，但凡有「这条边走通后要顺带做点什么」就该有动作，但凡有「每次状态变化都要做」就该有监听者。

上面这段改写是为这一页写的示意，没有编译过；本节开头那三个服务方法则是真实代码的原样摘录。采购自制分流在原需求里没有，是为了说明活动而补的一条常见后续需求。

**不适合的场景**

- 每次都走同一条直线，没有分支也没有回头路：用 X05 步骤链，不必画状态图。
- 所有对象都要经历的固定四步（建好、发布、摘牌、释放）：这是 X10 发布与下线，状态机留给业务自己的状态。
- 能来回切换的两态开关，例如启用与停用：一个布尔字段加一处判断就够，用状态机反而多出两个枚举和一张表。只许走一次的两态（用过就作废）见 S42。
- 需要「三天没处理就自动催办」这类超时：状态机本身不内建，要用定时任务去触发事件。

## 你早就见过它

<!-- gen:seen:begin -->
**Linux 内核里**：TCP 连接状态、USB Type-C 的 TCPM、SCSI 设备状态；只认一次的凭据见 IPsec 的防重放窗口、DRM 的认证号。详见下面「Linux 内核里」一节。

**业界软件里最常见的几处**（每一行都对照官方文档或官方源码核对过）：

| 软件 | 在哪里 | 怎么对上的 | 变体 |
|---|---|---|---|
| [Spring](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spring.md) | Statemachine：`withExternal().source().target().event()` | 状态、事件、转移、条件、动作都声明成一张图交给框架执行。 | P02 |
| [Kafka](https://github.com/amwtke/x-shape/blob/master/shapes/compare/kafka.md) | `KafkaStreams.State` 的 `isValidTransition()` | 每个状态在枚举里写明能转到哪些状态，不合法的转移会被拒绝。 | P02 |
| [Node.js 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/nodejs.md) | Promise 的三种状态 | 只有 pending、fulfilled、rejected 三态，落定后不能再改。 | P02 |
| [Node.js 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/nodejs.md) | XState `createMachine()` | 把状态、事件和转移写成一份声明，由库来驱动。 | P02 |
| [MySQL](https://github.com/amwtke/x-shape/blob/master/shapes/compare/mysql.md) | XA 状态 `ACTIVE`、`IDLE`、`PREPARED`、`ER_XAER_RMFAIL` | 状态有固定的推进路线，在不允许的状态下发命令会返回 XAER_RMFAIL。 | P02 |
| [Elasticsearch](https://github.com/amwtke/x-shape/blob/master/shapes/compare/elasticsearch.md) | `ShardRoutingState`（`UNASSIGNED`、`INITIALIZING`、`STARTED`、`RELOCATING`） | 分片状态是集群状态的一部分，源码注释写明每个状态能转到哪些状态。 | P02 |

<details>
<summary>全部 37 处对照：Spring 5、Spring Boot 1、Redis 2、Kafka 5、MySQL 3、Node.js 7、Python 7、Spark 3、Elasticsearch 4（点开看）</summary>

写着「部分对应」的行，是只对上一部分，差在哪里写在同一格里。出处链接在各软件的对照页。

| 软件 | 在哪里 | 怎么对上的 | 变体 |
|---|---|---|---|
| [Spring](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spring.md) | Statemachine：`withExternal().source().target().event()` | 状态、事件、转移、条件、动作都声明成一张图交给框架执行。 | P02 |
| [Spring](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spring.md) | Spring Batch：`BatchStatus`、`upgradeTo()` | 部分对应：作业状态是固定枚举，只能按顺序向上升级，`ABANDONED` 的不能重启；没有用户声明的转移图。 | P02 |
| [Spring](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spring.md) | `OneTimeTokenService.generate()`、`consume()` | Spring Security 的一次性登录令牌：生成时记下令牌值、用户和过期时刻；`consume` 把记录取走，只有一个请求取得到（内存版是一次 `remove`，数据库版是先查再删、删到 0 行按没取到算），取到了还要没过期才算数，同一个值第二次来取到的是空。 | S42 |
| [Spring](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spring.md) | Spring Integration：`IdempotentReceiverInterceptor`、`MetadataStoreSelector` | 部分对应：只记键不记结果，重复来了给不出上次的结果，缺省也不拦。从消息里取键，`putIfAbsent` 进 `MetadataStore`，已经有了就算重复：缺省打上 `duplicateMessage` 头照样交给处理器，办不办由处理器看；也可转丢弃通道或抛异常。键在处理前就记下，处理失败拦截器不撤；缺省存储在内存里。 | S54 |
| [Spring](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spring.md) | Spring Batch：`JobInstance`、`JobOperator.start()` | 部分对应：已完成的只回异常，不回上次结果。作业名加标识参数认出同一个 `JobInstance`：上次还在跑抛 `JobExecutionAlreadyRunningException`，已完成抛 `JobInstanceAlreadyCompleteException`，失败或停下的另起一次执行接着做。作业配了 `JobParametersIncrementer` 时，`start` 不看传入的参数、另开新实例。跨重启要用持久化的 `JobRepository`。 | S54 |
| [Spring Boot](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spring-boot.md) | `LivenessState`、`ReadinessState`、`AvailabilityChangeEvent` | 部分对应：可用性是显式的枚举状态，靠事件切换；但没有转移图，任何状态都能被直接发布。 | P02 |
| [Redis](https://github.com/amwtke/x-shape/blob/master/shapes/compare/redis.md) | `REPL_STATE_NONE` 到 `REPL_STATE_CONNECTED`（`server.repl_state`） | 部分对应：副本复制过程有一组显式状态，转移写在 `syncWithMaster()` 里，没有集中的转移图。 | P02 |
| [Redis](https://github.com/amwtke/x-shape/blob/master/shapes/compare/redis.md) | `XADD` 的 `IDMP <生产者号> <条目号>`、`IDMPAUTO`（8.6 起） | 生产者没收到回音就带同一对号重发，服务端认出来不再追加，回原来那条的 ID；记录随 RDB、AOF 落盘。部分对应：只保一段时间和一定条数（默认 100 秒、每个生产者 100 个），超出就当新的；只管往流里追加这一个动作。 | S54 |
| [Kafka](https://github.com/amwtke/x-shape/blob/master/shapes/compare/kafka.md) | `KafkaStreams.State` 的 `isValidTransition()` | 每个状态在枚举里写明能转到哪些状态，不合法的转移会被拒绝。 | P02 |
| [Kafka](https://github.com/amwtke/x-shape/blob/master/shapes/compare/kafka.md) | `ClassicGroupState`：Empty、PreparingRebalance、CompletingRebalance、Stable、Dead | 每个状态注明合法的前一状态，以及在该状态下怎样回应加入、同步、心跳、离开请求。 | P02 |
| [Kafka](https://github.com/amwtke/x-shape/blob/master/shapes/compare/kafka.md) | `ConsumerGroupState`：Empty、Assigning、Reconciling、Stable、Dead | 新消费者组协议的状态集合与旧协议不同，同样是协调器按状态流转。 | P02 |
| [Kafka](https://github.com/amwtke/x-shape/blob/master/shapes/compare/kafka.md) | 事务协调器的 `TransactionState` | 每个状态登记合法的前置状态集合，协调器只允许表里写明的转移。 | P02 |
| [Kafka](https://github.com/amwtke/x-shape/blob/master/shapes/compare/kafka.md) | 幂等生产者 `enable.idempotence`：生产者编号加序号，`findDuplicateBatch` | 重发的批次按生产者编号、代次和序号范围认出来，不再追加，把第一次写入的位点回给生产者。部分对应：每个分区每个生产者只留最近 5 批，换了生产者实例认不出。 | S54 |
| [MySQL](https://github.com/amwtke/x-shape/blob/master/shapes/compare/mysql.md) | XA 状态 `ACTIVE`、`IDLE`、`PREPARED`、`ER_XAER_RMFAIL` | 状态有固定的推进路线，在不允许的状态下发命令会返回 XAER_RMFAIL。 | P02 |
| [MySQL](https://github.com/amwtke/x-shape/blob/master/shapes/compare/mysql.md) | `ALTER USER ... FINISH REGISTRATION SET CHALLENGE_RESPONSE`、`requires_registration` | 部分对应：`INITIATE REGISTRATION` 生成随机挑战记在账户的这个认证因子上；`FINISH REGISTRATION` 时在权限缓存写锁里先查该因子还在待注册状态，把应答和存下的挑战交给 WebAuthn 插件验，通过了才换成公钥凭据并清掉待注册标志，第二、第三因子再来一次报 `ER_PLUGIN_REGISTRATION_DONE`。差别是开源代码里没看到挑战的有效期，注册成功前重复发起拿到的还是同一个；验应答的服务器端插件只在企业版里，没有看到。 | S42 |
| [MySQL](https://github.com/amwtke/x-shape/blob/master/shapes/compare/mysql.md) | GTID 自动跳过（`gtid_next`、`gtid_executed`） | 带着已经提交过的 GTID 的事务再来，服务器不执行，也不报错；认事务靠的就是这个号。部分对应：回的只是成功，不带第一次的结果；GTID 是复制和回放日志用的，不是给业务请求带的键。 | S54 |
| [Node.js 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/nodejs.md) | Promise 的三种状态 | 只有 pending、fulfilled、rejected 三态，落定后不能再改。 | P02 |
| [Node.js 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/nodejs.md) | XState `createMachine()` | 把状态、事件和转移写成一份声明，由库来驱动。 | P02 |
| [Node.js 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/nodejs.md) | Better Auth 的 `magicLink()` 插件、`consumeVerificationValue()` | 点登录链接时先确认查到的记录确实是登录链接用的，再一步取走认领；并发的几个请求只有一个拿得到，拿不到或取到的已过期，就按无效令牌拒绝。 | S42 |
| [Node.js 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/nodejs.md) | node-oidc-provider 的授权码换令牌、适配器的 `consume()` | 部分对应：核对客户端、过期时间、PKCE 和回调地址后才把授权码标成已用，用过的码再来就拒绝，并撤销同一次授权发出的令牌。差在「只成功一次」交给适配器的 `consume()` 保证：库自己是先看 `consumed` 再调它，自己写适配器时要把这一步做成原子的。 | S42 |
| [Node.js 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/nodejs.md) | `@node-saml/node-saml` 的 `rejectReplayedAssertions`、`cacheProvider.saveIfAbsentAsync()` | 部分对应：打开这个选项后，断言验过签名就用一步「不存在才写入」记下它的编号，再来一次报重放错误。差在缺省是关的，而且记下之后才做有效时间等其余检查。 | S42 |
| [Node.js 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/nodejs.md) | Auth.js（`@auth/core`）邮件登录的 `useVerificationToken()` | 部分对应：适配器按账号标识和令牌摘要把记录取出并删掉，取到了还要没过期、标识对得上才登录。差在接口只要求取出并删掉，自己写适配器时要把这两件事做成一步。 | S42 |
| [Node.js 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/nodejs.md) | BullMQ 的 `jobId` 选项 | 同一个队列里编号唯一，用已有的编号再 `add` 会被忽略，不会多做一遍。部分对应：只是忽略，不回第一次的结果；任务一旦被删掉（含 `removeOnComplete`），同一编号又能加进来。 | S54 |
| [Python 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/python.md) | 标准库 `asyncio.Future` | 部分对应：状态只有未完成、已完成（结果或异常）、已取消，已完成后再 `set_result()` 抛 `InvalidStateError`。 | P02 |
| [Python 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/python.md) | `transitions` 的 `Machine`；django-fsm-2 的 `django_fsm.transition` | 状态和允许的转移声明出来，图上没有的走法被拒绝，抛 `MachineError` 或 `TransitionNotAllowed`。 | P02 |
| [Python 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/python.md) | django-otp 的 `verify_token()`、`TOTPDevice`、`StaticDevice` | 按指定设备核验一次性口令时，在事务里用 `select_for_update()` 锁住设备行，验对了当场记下用过的时间步（TOTP，只认更大的）或删掉那枚备用码（static，不设有效期），同一个码再来返回失败；要走 `django_otp.verify_token()` 或自带表单才加锁，直接调设备的 `verify_token()` 不加，SQLite 这类不支持行锁的数据库上锁也不生效。 | S42 |
| [Python 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/python.md) | Django OAuth Toolkit 的授权码换令牌（`invalidate_authorization_code()`） | 部分对应：先核对授权码属于这个客户端、没过期、回调地址对得上，再按条件删掉授权记录，删到 0 行就报 `invalid_grant`，所以一个码只有一个请求能拿到令牌。差在重复使用时不连带作废第一次发出的令牌。 | S42 |
| [Python 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/python.md) | Django `PasswordResetTokenGenerator`、`PasswordResetConfirmView` | 部分对应：重置链接是用账号当前的密码哈希、上次登录时间等算出来的带时限签名，改完密码这些值变了，旧链接就验不过。差在没有单独的「认领」一步，只认一次靠的是改完密码后签名跟着失效。 | S42 |
| [Python 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/python.md) | Authlib `AuthorizationCodeGrant` 的 `delete_authorization_code()` | 部分对应：授权码的查询和删除由使用者实现，框架要求删除一步完成、已被别人删掉就抛 `InvalidGrantError`，这时或查不到码时框架调撤销钩子并拒绝。差在原子性和过期判断都靠使用者的实现，撤销钩子缺省什么都不做。 | S42 |
| [Python 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/python.md) | Powertools for AWS Lambda（Python）的 `@idempotent` | 按请求内容算键，先记「在办」，做完存结果；同一键再来直接回存下的结果，还在办的抛 `IdempotencyAlreadyInProgressError`；函数抛出没接住的异常就删掉记录，下次重做。部分对应：记录缺省一小时过期，过期后当新请求；面向 Lambda 函数。 | S54 |
| [Spark](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spark.md) | `SparkAppHandle.State`、`isFinal()` | 应用状态是显式枚举，FINISHED、FAILED、KILLED、LOST 标为终态，其余不是。 | P02 |
| [Spark](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spark.md) | `TaskState`、`isFinished()` | 任务状态集合（LAUNCHING、RUNNING 等）和哪些算结束，都写在这一处。 | P02 |
| [Spark](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spark.md) | `FileStreamSink.addBatch(batchId, …)` | 重启可能把同一批再交给输出端一次；批号不大于已提交日志里最新批号的直接跳过，当作做成返回。部分对应：只核了这一个内置输出端；`foreachBatch` 缺省只保证至少一次，要使用者自己按批号判重。 | S54 |
| [Elasticsearch](https://github.com/amwtke/x-shape/blob/master/shapes/compare/elasticsearch.md) | `ShardRoutingState`（`UNASSIGNED`、`INITIALIZING`、`STARTED`、`RELOCATING`） | 分片状态是集群状态的一部分，源码注释写明每个状态能转到哪些状态。 | P02 |
| [Elasticsearch](https://github.com/amwtke/x-shape/blob/master/shapes/compare/elasticsearch.md) | `Lifecycle.State`（`INITIALIZED`、`STARTED`、`STOPPED`、`CLOSED`）、`canMoveToStarted()` | 组件生命周期只许 INITIALIZED→STARTED→STOPPED→CLOSED，非法转移会抛异常。 | P02 |
| [Elasticsearch](https://github.com/amwtke/x-shape/blob/master/shapes/compare/elasticsearch.md) | ILM 的 phase、action、step | 部分对应：索引按阶段里的动作和步骤逐步前进，阶段定义缓存在索引元数据里。 | P02 |
| [Elasticsearch](https://github.com/amwtke/x-shape/blob/master/shapes/compare/elasticsearch.md) | `POST /_security/oauth2/token`（`grant_type=refresh_token`）、`TokenService.refreshToken` | 部分对应：先查到令牌记录，核对没过期、没作废、来的还是原来那个客户端，再用带 `if_seq_no`、`if_primary_term` 条件的更新把记录标成已刷新，更新成功才发新的一对令牌。差别是标记后 30 秒内同一个客户端再带旧刷新令牌来（并发撞上的也算），拿回的是同一对新令牌，超过 30 秒才拒绝，也不连带作废已发出的令牌。 | S42 |

</details>
<!-- gen:seen:end -->

## 用起来是什么样

### 框架管什么

- 转移表一经构建就不可变：每个（状态，事件）只对应唯一的一个目标状态，运行中没有人能偷偷加一条边。
- 一次转移的顺序固定：先查表，再判条件，条件通过才依次执行动作，最后通知监听者，返回新状态。条件不满足时状态不变，抛出明确的异常。
- 图上没有的走法一律拒绝。调用方发一个当前状态下不该出现的事件，不会被悄悄吞掉。
- 构建时整体检查定义：起点和终点、有没有状态走不到、终态有没有出边、同一个（状态，事件）有没有声明两次。所有问题汇总成一条错误一次抛出。
- 状态上可以挂一个「活动」，活动读业务数据后替业务自动发下一个事件，由框架循环推进，直到该等人了才停下。循环有步数上限，防止图画成了死循环。
- 框架本身不保存「当前状态」，调用方把当前状态和 Context 交进来，拿回新状态。状态存在哪张表里由业务自己决定。
- （S42）凭据回来时的顺序固定：先验真、核对绑定和有效期，再一步完成「没用过才标成已用」，认领成功才调业务要办的事。验不过的请求不动凭据的状态（短码另外记错误次数和发送次数，见规格卡 R12）。
- （S42）第二次来不办事，记一笔；过期的不认；用过的记录留到这张凭据不可能再被接受为止。声明了连带作废的，记录还要留到第一次发出的东西全部失效，用过的凭据过了期再来也算第二次。
- （S54）请求进来的顺序固定：取身份键，挡掉记录可能已清掉的老请求，一步插入「在办」，插进了才调办理函数，结论和业务改动一起落（要调外部系统的做不到同一事务，须声明放开办法）。
- （S54）撞上已有记录时，先核对调用方和内容指纹，再按处置表回话。在办的不许再办，也不许回成功；结局不明的不自动重做。记不下记录就不办，回「稍后再来」。

### 业务拿到的是哪个类型

`build()` 交出来的是一个接口，不是某个具体类。**每一处用到状态机的业务，默认都按这个接口来**，不要另外写一个自己的小类型：

```java
public interface StateMachine<P extends PhaseEnum, E extends EventEnum, C>
```

三个类型参数分别是阶段、事件、业务上下文；上下文原样传给条件、动作、活动。这个接口是无状态的——它不记「当前在哪」，调用方给出当前阶段和事件，它回答下一个阶段。所以**一个实例可以被任意多个业务对象、任意多个线程同时使用**，建一次存成常量即可，不要每个单据 new 一个。

**接口不用自己实现，实现已经有了。** 仓库里的 `DefaultStateMachine` 是这个接口唯一的实现，`build()` 直接把它交给你，大部分开发到此为止，不必再写一行：

```java
// 建一次，存成常量，全程就用它
static final StateMachine<PoPhase, PoEvent, PoCtx> PLANNED_ORDER =
    StateMachineBuilder.<PoPhase, PoEvent, PoCtx>create("planned-order")
        .name("计划订单")
        .initState(PLANNED)
        .transition(PLANNED, FIRM, FIRMED)
        // ……其余的边
        .build();        // 返回类型就是 StateMachine<P, E, C>
```

它是包级私有的，业务代码里根本写不出 `new DefaultStateMachine(...)`，只能从 builder 拿——这是故意的：所有的定义检查都在 `build()` 里，绕过它就绕过了检查。构造完成后全部字段只读，所以线程安全，存成 `static final` 没有问题。

**所以「按接口来」的意思是用它，不是实现它。** 业务要写的只有两个枚举、一个 Context、几行转移表，外加条件、动作、活动这些回调。真需要自己实现这个接口的场合极少（比如要包一层做埋点），绝不该因为「想要一个状态机」就动手写实现。

接口上的方法分四组，照着用就不会漏：

| 组 | 方法 | 什么时候用 |
|---|---|---|
| 走一步 | `fire`、`canFire`、`nextPhase` | `fire` 真的走（查边→条件→动作）；`canFire` 只问能不能走，会执行条件但不执行动作；`nextPhase` 纯查表，连条件都不碰 |
| 自动推进 | `step`、`run`、`fireAndRun` | 挂了活动时用。`step` 推一步，`run` 一直推到该等人或到终态，`fireAndRun` 先发一个事件再推 |
| 问这张图 | `acceptedEvents`、`isTerminal`、`findTransition`、`activity`、`phases`、`events`、`transitions`、`initialPhase` | 页面上哪些按钮该亮，问 `acceptedEvents(当前状态)`；要不要显示「已结束」，问 `isTerminal` |
| 编码互转 | `phaseOf`、`eventOf`、`code`、`name` | 接口收到的是字符串，用它换成枚举，换不出来直接抛异常，不用自己写 `valueOf` 加 try-catch |

照这个接口来，有几件事是白拿的：**页面和接口共用同一张转移表**（按钮该不该亮不用前端猜）、**先问后做**（`canFire` 让调用方不必先 try 一次再回滚）、**字符串转枚举有统一的报错**。自己另写一个只有「查表」一个方法的小类型，这些就全没有了，而且将来要加活动时无处可挂。

### 你写什么

- 两个枚举：状态枚举和事件枚举，业务名字都落在这里，比如 `DRAFT`、`SUBMIT`。每个枚举十行以内。
- 转移表里的几行：「从哪个状态，收到哪个事件，去哪个状态」，一条边一行。同一个事件要从多个状态出发时，用一行声明多个来源。
- 条件（guard）：某条边在什么业务条件下才允许走，例如「请假天数大于零」。一个返回布尔值的回调，写在这条边的后面。
- 动作（action）：转移成功时顺带做的事，例如「清掉会签签字」。一个回调，同样挂在这条边上。
- 活动：需要按数据自动分流的状态，写一个回调，返回要发的事件，或者返回「等人」。按金额、天数分叉的逻辑就写在这里。
- 监听者（listener）：每条边转移成功后都要做的事，例如写审计流水、发通知、标记缓存失效。注册一次，对所有转移生效。**凡是在多个状态变化处重复出现的代码，都该是监听者或边上的动作，而不是在每个服务方法里再抄一遍。**
- 一个 Context 类：把业务单号、金额、天数这些数据放进去，让条件、动作、活动从里面取。
- （S42）一份凭据定义：怎么生成、绑给谁和哪件事、有效期多长、第二次来只拒绝还是连带作废；编号是对方带来的，不用写怎么生成，要写怎么验签或解密、窗口多大。连带作废、带时间戳、短码这几种各自还要多给几个数，见规格卡第 2 节。再加认领成功后要办的事。不写状态枚举，也不写转移表。S42 目前没有现成的框架实现，示意接口见规格卡第 5 节，没有编译过。
- （S54）身份键取哪些字段、过期怎么判、哪些字段参与比对、办理函数、四种状态各回什么、失败怎么归类，再加保留期、容量和对方重发窗口这几个数。同样没有现成的框架实现，示意接口见 [S54 规格卡](S54-idempotent-receipt.md) 第 5 节，没有编译过。

### 写错了谁来拦

| 写错的情况 | 谁来拦 | 内核里的做法 |
|---|---|---|
| 同一个（状态，事件）声明了两次，或者指向了两个不同的目标 | `启动时校验` | 内核里也只靠约定：就算有转移表，也没有唯一性检查，`tcp_conntracks` 这张三维表的表项是否填全无人核对，见 `net/netfilter/nf_conntrack_proto_tcp.c:134` |
| 收到当前状态下图上没有的事件 | `运行时检查` | `scsi_device_set_state` 在白名单之外跳到 `illegal`，返回 `-EINVAL`，见 `drivers/scsi/scsi_lib.c:2617` |
| 业务条件不满足，转移被拒绝 | `运行时检查` | `nvme_change_ctrl_state` 只返回 `bool`，调用方自己决定怎么处理，如 `nvme_reset_ctrl` 返回 `-EBUSY`，见 `drivers/nvme/host/core.c:217` |
| 对象已经到了终态，还有人想改它 | `运行时检查` | 内核对 `USB_STATE_NOTATTACHED` 这个终态只是忽略后续转移，见 `drivers/usb/core/hub.c:2201` |
| 同一状态的几条出边，条件互相不互补，或者金额门槛写错 | `只能靠评审` | 内核里也只靠约定：`tcpm_set_state` 的调用散在整个文件里，状态能去哪些地方只能读代码，见 `drivers/usb/typec/tcpm/tcpm.c:1411` |
| 新增了一个状态，处理的地方漏掉了它 | `只能靠评审` | `_phy_state_machine` 里的 `switch` 没有 `default`，漏了也没有告警，见 `drivers/net/phy/phy.c:1515` |
| （S42）同一张凭据来了第二次 | `运行时检查` | DRM 的 `drm_authmagic` 查不到就返回 `-EINVAL`，见 `drivers/gpu/drm/drm_auth.c:128`；IPsec 在 `net/xfrm/xfrm_replay.c:251` 计数，在 `net/xfrm/xfrm_replay.c:253` 写审计（`xfrm_audit_state_replay`） |
| （S42）先查「用过没有」、后标记，分成了两步 | `只能靠评审` | 内核里靠把两步放进同一把锁：WireGuard 的 `test_and_set_bit` 在 `counter->lock` 里，见 `drivers/net/wireguard/receive.c:325`；另有自测，只验同一个编号顺序来第二次会被拒，验不了并发。业务侧要做成存储的一次原子操作，并写并发测试 |
| （S42）还没验真就把编号记成了见过 | `只能靠评审` | 内核里只靠代码顺序：IPsec 先调 `x->type->input` 解密验真，见 `net/xfrm/xfrm_input.c:660`，通过了才 `xfrm_replay_advance` |
| （S54）查重和登记分成两步 | `只能靠评审` | nfsd 在同一把桶锁里查或插，见 `fs/nfsd/nfscache.c:493-494`；业务侧用唯一键插入，并写并发测试 |
| （S54）同一个键、内容变了 | `运行时检查` | v4.1 比缓存开关、操作数和凭证，对不上回 `nfserr_seq_false_retry`，见 `fs/nfsd/nfs4state.c:4439`；nfsd 的应答缓存把校验和放进键，当另一个请求办，见 `fs/nfsd/nfscache.c:394`，业务侧不照这个 |
| （S54）保留期短过对方的重发窗口 | `启动时校验` | 内核里是常量 `RC_EXPIRE`，见 `fs/nfsd/cache.h:76`，没有这项检查 |

表里「谁来拦」是编译器、启动时校验、运行时检查的行，落地成业务框架时应当做成 `build()` 时的检查或者测试；标「只能靠评审」的前两行，最好至少补一个把每条出边走一遍的单元测试；S42 的两行要补并发提交和伪造请求的测试；S54 要补同一个键并发发送、四种状态各重发一次、办理中杀进程再重发的测试。

## 变体：怎么选

<!-- gen:variants:begin -->
先回答这个问题：**状态和走法是业务自己定的一张图，还是只有「没用过、用过」一条不能回头的路；只有一条路时，第二次来是拒绝，还是要给个交代？**

| 变体 | 什么时候用它 | 它规定了什么 | 详细 |
|---|---|---|---|
| **P02 状态机** | 业务自己定的一张图：状态与转移都能事先画出来的，用它。 | 业务对象有有限个状态。状态之间能怎么走、由什么事件触发、要满足什么条件，全部声明成一张图，框架拒绝图上没有的走法。 | [源码走读](P02-statemachine.md) |
| **S42 一次性凭据** | 只有一条路、只许走一次：发出去的凭据回来核销，或者对方带来的编号只认一次；第二次来要拒绝，发出去的凭据还可以连第一次发出的东西一起作废。 | 发出去的凭据只认一次：回来时先验真、核对是发给谁办什么事的，再用一步「没用过才标成已用」把它认领下来，认领成功才办事；第二次来按事先定好的办法处置，过期的不认。 | [规格卡](S42-one-time-credential.md) · [源码走读](https://github.com/amwtke/x-shape/blob/master/shapes/examples/S42-one-time-credential.md) |
| **S54 幂等受理** | 同一件事对方照约定可能再发一遍，第二次来要给个交代（回上次的结果，或说明已办、在办）：按键认出来，不办两遍。 | 同一件事又来了一遍，受理的一方按键认出来：没办过的登记并办理；在办的、办完的、办坏的、结局不明的，各按事先定好的处置回话，不办两遍。 | [规格卡](S54-idempotent-receipt.md) · [源码走读](https://github.com/amwtke/x-shape/blob/master/shapes/examples/S54-idempotent-receipt.md) |
<!-- gen:variants:end -->

## Linux 内核里

内核里到处都是状态机，但几乎没有「状态机引擎」，常见的写法是一个状态变量加一个修改它的函数。`existing-shapes-in-kernel.md` 第 2 章普查了 14 个实例，结论是：多数是枚举加 `switch`，或者函数里的一张白名单；只有 conntrack 的 TCP 是一张真正的转移表，而且连它也没有构建期检查。非法转移是拒绝、忽略还是只记日志，各处强弱不一，作者的 statemachine 在这一点上比内核严格。下表挑其中八个。

| 内核里的状态机 | 内核里的哪一块 | 状态和转移怎么写 | 非法转移怎么处理 |
|---|---|---|---|
| USB Type-C 的 TCPM | 端口协商，约 138 个状态 | `tcpm_set_state` 是几乎唯一的改状态入口，可带延时，见 `drivers/usb/typec/tcpm/tcpm.c:1411` | 未知状态只 `WARN`，没有合法性表；状态能去哪里散在大量调用里 |
| 网络 PHY | 网卡物理层 | `enum phy_state` 共 8 个值，见 `include/linux/phy.h:506`，由延时工作驱动 | `_phy_state_machine` 的 `switch` 没有 `default`，出错进 ERROR 状态，见 `drivers/net/phy/phy.c:1515` |
| SCSI 设备 | 存储设备状态 | `scsi_device_set_state` 外层按新状态、内层按旧状态做白名单，见 `drivers/scsi/scsi_lib.c:2509` | 不在白名单就返回 `-EINVAL`，日志受日志级别控制 |
| NVMe 控制器 | 存储控制器状态 | `nvme_change_ctrl_state` 同样是双层 `switch`，见 `drivers/nvme/host/core.c:557` | 返回 `bool`，不记日志，由调用方自己处置 |
| USB 设备 | 设备枚举与断开 | `usb_set_device_state` 集中改状态，见 `drivers/usb/core/hub.c:2194` | 终态 `NOTATTACHED` 之后的转移一律被忽略 |
| 网络设备注册 | 网卡注册与注销 | 各阶段函数直接写 `reg_state`，见 `net/core/dev.c:11340` | 部分转移点上 `BUG_ON` |
| conntrack 的 TCP | 连接跟踪（旁观者） | 三维转移表 `tcp_conntracks`，见 `net/netfilter/nf_conntrack_proto_tcp.c:134` | 表项 `sIV` 表示非法，`sIG` 表示忽略 |
| 套接字的 TCP | 协议栈本体 | 收包时 `switch (sk->sk_state)`，见 `net/ipv4/tcp_input.c:7179`，`tcp_set_state` 只做记账 | 不是表驱动，只有「关闭」这一条迁移有表 |

最后两行是同一个协议的两种写法：旁观的 conntrack 用表，协议栈本体用 `switch`，所以「TCP 状态机是表驱动」这个说法对内核并不成立。作者仓库里对应的做法写在 `statemachine/…/StateMachineBuilder.java:186-238` 的 `build()` 里：唯一性、终态、可达性一次汇总报错，内核没有对应物。statemachine 的代码走读见上面「变体：怎么选」表格的最后一列。

S42 在内核里是另一类东西，不在上面这张表里：它们不是「一个对象有很多状态」，而是「一个编号只认一次」。按「同一代码库只算一家」数有 4 家：网络（IPsec、WireGuard、mac80211 的防重放；MACsec 只拒比窗口更旧的编号，窗口内重复的不查，只算半个）、sunrpc 的 RPCSEC_GSS 序号窗口、密钥环的请求授权、DRM 的认证号。各家一致的地方是「判断和标记在同一把锁里」「先验真再标记」；多数是对方带来的编号，自己发出去再收回来的只有密钥环和 DRM。逐家的位置见 [S42 规格卡](S42-one-time-credential.md) 第 3、4 节，其中 IPsec 的源码走读见 [examples/S42-one-time-credential.md](https://github.com/amwtke/x-shape/blob/master/shapes/examples/S42-one-time-credential.md)。

S54 在内核里也是「认编号」，但第二次来要回话。有 5 个独立子系统：NFS 服务端的重复应答缓存和 4.1 会话槽位、SCTP 地址重配、RxRPC 连接通道、软件 RDMA 响应方、iSCSI target。nfsd 走得最全：按请求编号、地址、校验和等拼成键，查和插在一把锁里，插进去标成在办（`fs/nfsd/nfscache.c:493-498`）；撞上在办的丢掉（`fs/nfsd/nfscache.c:517`），办完的回存下的应答；记录过了 `RC_EXPIRE` 或超过上限就清（`fs/nfsd/nfscache.c:263`）。其余几家按递增序号认，旧号丢掉、补确认或回缓存的应答。各家不一样的地方很多，逐家见 [S54 规格卡](S54-idempotent-receipt.md) 第 3、4 节，nfsd 的源码走读见 [examples/S54-idempotent-receipt.md](https://github.com/amwtke/x-shape/blob/master/shapes/examples/S54-idempotent-receipt.md)。

## 对应的设计模式

<!-- gen:gof:begin -->
| 模式 | 关系 | 说明 | 业界软件里的例证 |
|---|---|---|---|
| 状态 State | 直接 | 同一个对象在不同状态下行为不同。这里更进一步，把转移关系也声明出来交给框架检查。 | [Spring](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spring.md)：Statemachine：`withExternal().source().target().event()`<br>[Node.js](https://github.com/amwtke/x-shape/blob/master/shapes/compare/nodejs.md)：XState `createMachine()`<br>[Kafka](https://github.com/amwtke/x-shape/blob/master/shapes/compare/kafka.md)：`KafkaStreams.State` 的 `isValidTransition()` |

23 个模式的完整对照见 [compare/design-patterns.md](https://github.com/amwtke/x-shape/blob/master/shapes/compare/design-patterns.md)，例证的出处在各软件的对照页里。
<!-- gen:gof:end -->

## 别用错

<!-- gen:confuse:begin -->
- 和 X05 步骤链：每次都走同一条直线，用步骤链；有分支、有回头路、靠外部事件推进，用状态机。
- 和 X10 发布与下线：X10 是所有对象通用的固定四步（建好、发布、摘牌、释放）；业务自己的状态用 X08。
- P02 和 S42：状态多、走法由业务定，用 P02；只有「没用过、用过」两个状态，要紧的是并发下只有一个请求能用掉它，用 S42。
- S42 和 S54：对方照约定可能重发、第二次来要给个交代（回上次的结果，或说明已办、在办），用 S54；第二次来是误用、要拒绝，用 S42。
<!-- gen:confuse:end -->

S42 和 S54 按第二次来的身份分。对方照约定没收到回音就会原样重发，第二次要给个交代（原结果、已办过、在办），用 [S54 幂等受理](S54-idempotent-receipt.md)；第二次来只可能是误用或攻击，回拒绝，用 S42。业务状态带旧值条件就挡得住的（「待支付」改「已支付」），用 P02 就够，不必另记一张收件表。

## 最小示意

场景是请假审批：草稿提交后由主管审批；主管同意时，请假不超过 3 天直接通过，否则转人事备案；主管和人事都可以驳回，申请人在审批期间可以撤回。以下按仓库现有 API 写的示意。

下面是示意，没有编译过，类名和方法名都不是定稿。

```java
enum LeavePhase implements PhaseEnum {
    DRAFT, SUPERVISOR_REVIEW, DAYS_ROUTING, HR_FILING, APPROVED, REJECTED }
enum LeaveEvent implements EventEnum {
    SUBMIT, APPROVE, REJECT, WITHDRAW, ROUTE_SHORT, ROUTE_LONG }   // 后两个由活动自动发出

record LeaveCtx(String leaveId, int days) {}   // 请假单数据放在 Context 里
static final int SHORT_LEAVE_DAYS = 3;

StateMachine<LeavePhase, LeaveEvent, LeaveCtx> leave =
    StateMachineBuilder.<LeavePhase, LeaveEvent, LeaveCtx>create("leave-approval")
        .name("请假审批")
        .initState(DRAFT)
        .terminalState(APPROVED, REJECTED)
        .transition(DRAFT, SUBMIT, SUPERVISOR_REVIEW, ctx -> ctx.context().days() > 0)
        .transition(SUPERVISOR_REVIEW, APPROVE, DAYS_ROUTING)
        // 主管同意后按天数分流：活动发事件，两条出边带互补的条件
        .activity(DAYS_ROUTING, ctx -> ActivityResult.fire(
            ctx.context().days() <= SHORT_LEAVE_DAYS ? ROUTE_SHORT : ROUTE_LONG))
        .transition(DAYS_ROUTING, ROUTE_SHORT, APPROVED,
            ctx -> ctx.context().days() <= SHORT_LEAVE_DAYS)
        .transition(DAYS_ROUTING, ROUTE_LONG, HR_FILING,
            ctx -> ctx.context().days() > SHORT_LEAVE_DAYS)
        .transition(HR_FILING, APPROVE, APPROVED)
        .transitionFrom(anyOf(SUPERVISOR_REVIEW, HR_FILING), REJECT, REJECTED)
        .transitionFrom(anyOf(SUPERVISOR_REVIEW, HR_FILING), WITHDRAW, DRAFT)
        .build();   // 定义有错在这里一次性抛出

// 用法：主管点「同意」，引擎先走 APPROVE，再让活动自动走完分流
leave.fireAndRun(SUPERVISOR_REVIEW, APPROVE, new LeaveCtx("L-1001", 2));
```

- **框架规定死的**：一次转移先判条件、再执行动作、再通知监听者；条件为假状态不变并抛 `TransitionRejectedException`；图上没有的（状态，事件）抛 `NoTransitionException`；活动自动推进有步数上限。
- **业务自由填的**：状态和事件的名字，每条边的条件，天数门槛 `SHORT_LEAVE_DAYS`，`LeaveCtx` 里放什么数据，以及当前状态存在哪里。
- **build() 会拒绝的**：同一个（状态，事件）声明两次或目标不唯一，例如想把 `APPROVE` 在 `SUPERVISOR_REVIEW` 上直接写成两条分别去 `APPROVED` 和 `HR_FILING` 的边；终态 `APPROVED` 或 `REJECTED` 上挂了出边；某个状态从 `DRAFT` 出发永远走不到。
- 为什么多了一个 `DAYS_ROUTING`：同一个（状态，事件）只能有一个目标，所以「同意后一分为二」要用一个中转状态加活动来写，这和仓库采购流程里的 `AMOUNT_ROUTING` 是同一种写法。两条出边的条件是否真的互补，`build()` 查不出来，要靠测试。
