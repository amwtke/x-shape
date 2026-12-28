<!-- 由 tools/build_skill.py 从 shapes/S10-three-phase-negotiation.md 生成，不要手改。原文：https://github.com/amwtke/x-shape/blob/master/shapes/S10-three-phase-negotiation.md -->

# S10 三段式协商（Three-phase Negotiation）

> **一句话**：一个操作牵涉 N 个互相独立的参与方。引擎先逐个问「能不能」（可以拒绝，只许做预留）；全体同意后逐个调「做」（不得失败）；有任何一方拒绝，就对已经同意的各方调「取消」，把预留还回去。
> **属于**：[X06 先验后提交](X06-prepare-then-commit.md)｜**填补的空白**：补偿回滚｜**证据**：3 个独立子系统有完整的「问—做—取消」实现（cgroup 的迁移与 fork、通知链的 robust 变体、Live Update Orchestrator），热补丁为半例，PCI 错误恢复为反面教材；置信度 中高（骨架清晰，但内核里的参与方数量普遍很少）
> **来源笔记**：z18 18.2、18.7（仅作对照）、种子之外的发现；z07 7.4；z03 03.14；z09 09.12；z12 12.8；z05 05.6（仅作对照）

## 1. 什么时候用
- 业务文档写「库存、优惠券、额度三方都确认，订单才生效」「任何一方不通过，其余各方已经占的要释放」。
- 业务文档里每个参与方各自有一套「预占、确认、释放」三个动作，而且各方是不同团队、不同系统，彼此不知道对方存在。
- 业务文档强调「预占阶段允许失败，确认阶段不允许失败」，例如确认只是把预占的额度转成已用。
- 业务文档要求「拒绝时只释放已经同意的各方，没轮到的、自己拒绝的不用释放」。

**不适用**：
- 步骤之间有先后依赖、是同一个所有者一步接一步做，失败就把已做的倒着撤销：用 S08 可逆步骤梯。S10 的参与方互相独立，没有「上一步的输出是下一步的输入」。
- 改动只落在一个所有者的状态上，先在副本上改完、整体校验，再一次切换：用 S11 校验后原子提交。判别办法：失败时需要有人「取消」别人已经做出的预留，就是 S10；失败时只需把副本扔掉，就是 S11。S10 有「取消」扩展点，S11 没有。
- 只是想让多个模块能否决某个动作，不需要补偿：用 S20 事件通知链的事前事件。否决者拒绝时，前面已同意的人不会收到任何通知。
- 沿层级逐级扣额度、失败原路退回：用 S26 层级配额记账。各级之间是父子关系，不是互不知晓的平级参与方。

## 2. 构形
### 框架这边：固定的流程（业务代码不能改）
1. 引擎按固定顺序逐个参与方调「能不能」。第一个返回错误的就是拒绝者：`can_attach` 出错时 `failed_ssid = ssid` 并 `goto out_cancel_attach`，后面的参与方不再被问（`kernel/cgroup/cgroup.c:2702-2713`）。
2. 全体通过即进入提交点。引擎先完成自己持有的状态切换，源码注释直接写明「这之后没有失败分支，这里就是提交点」（`kernel/cgroup/cgroup.c:2715-2747`，注释在 `:2716-2718` 的 `commit point`）。
3. 然后逐个参与方调「做」，「做」没有返回值，不能失败（`kernel/cgroup/cgroup.c:2749-2756`，`ss->attach` 是 `void`）。
4. 有人拒绝时，引擎对排在拒绝者之前的参与方调「取消」，遇到拒绝者的位置就停（`kernel/cgroup/cgroup.c:2761-2770`，`:2764-2765` 的 `if (ssid == failed_ssid) break;`，在调 `cancel_attach` 之前）。拒绝者自己不会收到「取消」，所以它在返回错误之前必须把自己做了一半的预留清掉。
5. 无论成败，引擎统一收尾（`kernel/cgroup/cgroup.c:2772` 起的 `out_release_tset` 标签）。

### 业务这边：要填的扩展点
| 扩展点 | 含义 | 必填 | 缺省时引擎怎么做 | 调用时机与上下文 |
|---|---|---|---|---|
| 能不能（try） | 检查并预留，返回通过或拒绝 | 否 | 参与方不参与本次协商（`kernel/cgroup/cgroup.c:2704` 先判空） | 提交点之前；可以失败；除预留外不得有副作用 |
| 做（confirm） | 把预留转成正式生效 | 否 | 跳过（`kernel/cgroup/cgroup.c:2751`） | 提交点之后；不得失败，无返回值 |
| 取消（cancel） | 归还「能不能」阶段做的预留 | 有预留就必填 | 跳过（`kernel/cgroup/cgroup.c:2766`） | 仅在有人拒绝时、仅对排在拒绝者之前的参与方；至多一次；无返回值 |

### 设计旋钮
1. **调用顺序**：cgroup 对「问」「做」「取消」三个循环用同一个固定顺序（子系统编号升序），取消并不倒序（`kernel/cgroup/cgroup.c:2702,2750,2762`）。通知链的回滚事件也是沿链从头正向重放，不倒序（`kernel/notifier.c:120-122`）。Live Update Orchestrator 的 `finish` 阶段才倒着走（`kernel/liveupdate/luo_file.c:699` 的 `list_last_entry`，在 `luo_file_finish` 里）。落地时必须选定一种顺序并写进定义。
2. **「能不能」阶段允许做什么**：纯检查（`can_finish`，`kernel/liveupdate/luo_file.c:615-632`）或预留。预留的例子：cpuset 在「能不能」里用 `dl_bw_alloc` 申请截止期调度带宽（`kernel/cgroup/cpuset.c:3054`），并把 `attach_in_progress++`（`:3066`）；在「做」里把 `nr_migrate_dl_tasks` 转进 `nr_deadline_tasks` 并 `dec_attach_in_progress_locked`（`:3193-3199`），在「取消」里 `dl_bw_free` 归还（`:3081-3086`）。
3. **取消的范围**：只取消排在拒绝者之前的。cgroup 用 `break`（`kernel/cgroup/cgroup.c:2764-2765`）；通知链用 `nr-1`，把拒绝者本身排除在外（`kernel/notifier.c:122`）；Live Update 的 `__luo_file_unfreeze` 同样遇到失败项 `failed_entry` 就停（`kernel/liveupdate/luo_file.c:424`）。
4. **取消怎么表达**：cgroup、Live Update 是独立的取消扩展点；通知链是同一个回调被换一个事件值再调一遍（`val_down`），参与方在同一个函数里用事件值区分。
5. **提交阶段出现失败**：三个引擎都不允许。通知链的回滚调用返回值被直接丢弃（`kernel/notifier.c:122`）。

### 落地时要定的事
这张卡是从内核总结的。内核进程不会中途消失，没有数据库事务，通常也只有一个实例，所以上面的流程没有提下面这几件事。业务系统落地时要逐项定下来。每一条都有检查器穷举给出的反例，见 [formal/X06-prepare-then-commit.md](https://github.com/amwtke/x-shape/blob/master/formal/X06-prepare-then-commit.md)。

| 要定的事或要补的要求 | 类别 |
|---|---|
| 「全体同意」这个决定必须在通知参与方执行之前落盘 | 落地时要定 |

## 3. 唯一写法规则
| 编号 | 规则 | 内核证据 | 内核里谁来检查 |
|---|---|---|---|
| R1 | 「能不能」除预留外不得有副作用 | cgroup 的 `cpuset_can_attach` 只改预留（`kernel/cgroup/cpuset.c:3054` 的 `dl_bw_alloc`，`:3066` 的 `attach_in_progress++`）；`can_finish` 是纯检查（`kernel/liveupdate/luo_file.c:615-632`） | 仅约定 |
| R2 | 「做」不得失败：签名不带返回值 | `ss->attach` 为 `void`（`kernel/cgroup/cgroup.c:2753`）；`finish`、`unfreeze` 为 `void`（`include/linux/liveupdate.h:71-81`）；通知链回滚返回值被丢弃（`kernel/notifier.c:122`） | 编译期（函数签名）。通知链的「做」仍返回 int，仅约定 |
| R3 | 「取消」只对排在拒绝者之前的参与方调用，每方至多一次 | `kernel/cgroup/cgroup.c:2764-2765`；`kernel/notifier.c:122` 的 `nr-1`；`kernel/liveupdate/luo_file.c:424` | 引擎控制流 |
| R4 | 拒绝者自己负责清理半成品预留，它不会收到「取消」 | cpuset 在两处拒绝路径上都先 `reset_migrate_dl_data` 再返回错误（`kernel/cgroup/cpuset.c:3049,3056`） | 仅约定 |
| R5 | 参与方互不知晓：回调只拿到本次操作的上下文，拿不到其它参与方 | 回调参数只有 `tset`（`kernel/cgroup/cgroup.c:2706`）、`v`（`kernel/notifier.c:120` 的 `notifier_call_chain(nl, val_up, v, ...)`） | 结构（签名里没有别的参与方） |
| R6 | 预留必须在「做」或「取消」里恰好消费一次 | cpuset 的「迁移进行中」计数：`kernel/cgroup/cpuset.c:3066` 加，`kernel/cgroup/cpuset.c:3081`（取消）或 `kernel/cgroup/cpuset.c:3199`（做）减（均为 `attach_in_progress` 计数，减的函数是 `dec_attach_in_progress_locked`） | 仅约定；树里未发现违例，也没有系统排查 |
| R7 | 提交点之后没有失败分支 | `kernel/cgroup/cgroup.c:2716-2718` 注释；livepatch 的 post 回调全是 `void`（`include/linux/livepatch_external.h:26-29`） | 编译期（签名）加注释 |
| R8 | 「能不能」与「取消」成对：有预留就必须有取消 | pids、cpuset、cpu 控制器三个文件同时填了 `.can_attach` 与 `.cancel_attach`（`rg` 复核） | 仅约定 |
| R9 | 全体通过才继续，没有别的合并规则 | cgroup 与 Live Update 都是第一个错误即停；PCI 的 `merge_result` 是反例（`drivers/pci/pcie/err.c:24-46`） | 引擎控制流 |
| R10 | 取消的调用顺序固定，并写进定义 | cgroup 与通知链是正序，Live Update 的 `finish` 是倒序（`kernel/liveupdate/luo_file.c:699` 的 `list_last_entry`）；内核没有统一规则 | 迁移新增 |
| R11 | 取消和确认必须幂等，用同一个协商号做键 | 内核是进程内直接调用，不会重复；业务里有超时重试，必须补上 | 迁移新增 |

## 4. 内核实例
<!-- example:begin -->
源码走读（框架的固定流程、一个实现者写了什么、写错了谁来拦；代码逐字摘录并经脚本核对）：[examples/S10-three-phase-negotiation.md](https://github.com/amwtke/x-shape/blob/master/shapes/examples/S10-three-phase-negotiation.md)
<!-- example:end -->

| 子系统 | 引擎在哪 | 扩展点是什么 | 规模 | 证据 |
|---|---|---|---|---|
| cgroup 迁移 | `kernel/cgroup/cgroup.c:2693`（`cgroup_migrate_execute`） | `can_attach`、`cancel_attach`、`attach` | 3 个文件同时实现前两者：pids、cpuset、sched/core（`rg` 复核） | 完整三段，含提交点注释 |
| cgroup 创建进程 | `kernel/cgroup/cgroup.c:6905`（`cgroup_can_fork`）、`:6944`（`cgroup_cancel_fork`）；调用点 `kernel/fork.c:2322`（`cgroup_can_fork`）、`:2467`（`cgroup_post_fork`，即「做」）、`:2483`（`cgroup_cancel_fork`，取消） | `can_fork`、`cancel_fork` | 2 个文件：pids、cpuset（`rg` 复核） | 完整三段，取消点在后面的失败标签上 |
| 通知链 robust 变体 | `kernel/notifier.c:114` | 同一个回调，事件值 `val_up` 与 `val_down` | 调用方至少含 `kernel/cpu_pm.c:46`、`kernel/module/main.c:3293`、`kernel/cgroup/cgroup.c:5920`、`net/core/dev.c:2274`、`drivers/pmdomain/core.c:839,890`；`kernel/power/` 下另有若干文件命中，未逐个展开 | 只有「问」与「取消」，「做」在链外由调用方完成 |
| Live Update | `kernel/liveupdate/luo_file.c:466`（freeze 与回滚）、`:683`（can_finish 再 finish） | `freeze`/`unfreeze`、`can_finish`/`finish` | 目前 1 个实现者：`mm/memfd_luo.c:532-540`（填了 `freeze` 与 `finish`，没填 `unfreeze`、`can_finish`） | 完整，但只有一个实现者 |
| 热补丁（半例） | `kernel/livepatch/core.c:1068,1298` | `pre_patch` 可失败，另三个回调不可失败 | 单一权威结构 | 「问」与「做」按对象交替进行，不是先全问再全做 |

### 最小真实示例
`kernel/notifier.c:118-125`（通知链的 robust 调用）：
```c
	int ret, nr = 0;

	ret = notifier_call_chain(nl, val_up, v, -1, &nr);
	if (ret & NOTIFY_STOP_MASK)
		notifier_call_chain(nl, val_down, v, nr-1, NULL);

	return ret;
}
```
第 120 行是「问」，同时数出问了几个；第 121 行判断是否有人拒绝；第 122 行是「取消」，只重放 `nr-1` 个，也就是排除拒绝者本身；回滚的返回值不看。这几行没有留任何扩展点给业务，全部由引擎持有。

## 5. 迁移到业务系统
### 业务元素到代码元素
| 业务文档里的元素 | 代码元素 |
|---|---|
| 一个需要多方确认的操作（下单、开户、调价生效） | 一个协商定义，一个 `NegotiationDef` 对象 |
| 一个参与方（库存、优惠券、额度） | 枚举 `Party` 的一个常量，对应一个登记行 |
| 「预占」 | 参与方的 try 函数，返回通过或带原因的拒绝 |
| 「确认」 | 参与方的 confirm 函数，没有返回值 |
| 「释放」 | 参与方的 cancel 函数，没有返回值，必须幂等 |
| 一次具体的下单请求 | 一个 `NegotiationContext`，带协商号，在各方之间传递 |
| 「谁先问谁后问」 | 定义里参与方的登记顺序，加一个 `CancelOrder` 枚举 |

### 落地草图
示意，不是定稿 API。
```java
enum Party { INVENTORY, COUPON, CREDIT }

NegotiationDef<OrderCtx> placeOrder = NegotiationDef.<OrderCtx>builder("place-order")
    .participant(Party.INVENTORY,
        ctx -> inventory.tryReserve(ctx.negotiationId(), ctx.items()),  // 可拒绝，只预占
        ctx -> inventory.confirm(ctx.negotiationId()),                  // 不得失败
        ctx -> inventory.release(ctx.negotiationId()))                  // 幂等
    .participant(Party.COUPON, tryLockCoupon, confirmCoupon, releaseCoupon)   // 其余各方同样三个函数
    .participant(Party.CREDIT, tryHoldCredit, confirmCredit, releaseCredit)
    .cancelOrder(CancelOrder.REVERSE)
    .build();            // 缺 cancel、重复 Party、缺 cancelOrder 在此抛 DefinitionException

NegotiationResult r = engine.run(placeOrder, new OrderCtx(orderId, items, couponId, amount));
// r.rejectedBy() 是第一个拒绝的 Party；引擎已对它之前的各方调过 cancel
```

### 定义构建期应检查的规则
- 每个参与方必须同时有 try、confirm、cancel 三个函数，缺一个就抛错（R8）。
- 同一个 `Party` 不得登记两次（R12）。
- `CancelOrder` 必须显式声明，不给缺省值（R10）。
- confirm 与 cancel 的函数类型不带返回值、不声明受检异常（R2）。
- 协商上下文里必须带协商号，且三个函数用它做键（R11）。

### 典型场景
- 下单：库存、优惠券、额度各预占一份，三方都通过才确认；额度拒绝时，库存和优惠券收到释放。
- 调价生效：价格、促销、结算三个系统各自校验并锁定新价格，全部确认后统一启用。

## 6. 与其它构形的关系
**与三个已有仓库**：MyLuncher 的责任链和 statemachine 的 Activity 都是「一个所有者顺序做事」，没有补偿回滚；S10 可以作为其中一步的内部实现（一个 Activity 或一个 Processor 里调 `engine.run`），引擎对外只返回通过或拒绝。pipeliner 的数据流没有这种「全体同意」的语义。

**与 S11 的区别（最容易混淆）**：
| | S10 三段式协商 | S11 校验后原子提交 |
|---|---|---|
| 面对谁 | 多个互相独立的参与方，各自持有自己的状态 | 一个所有者的一份状态 |
| 预留放在哪 | 每个参与方那里，各自占着一份 | 副本里，生效中的状态没被碰过 |
| 失败后要做什么 | 对已同意的各方调「取消」，归还预留 | 把副本丢掉，什么也不用还 |
| 有没有「取消」扩展点 | 有 | 没有 |
| 提交的形态 | 逐个调「做」，各方各自生效 | 在一个点上整体切换 |
| 判别问题 | 拒绝时，别人手里有没有东西要还？有就是 S10 | 拒绝时，是否只丢一个副本？是就是 S11 |
DRM 的文档把这一点写得很直白：它明确不采用「先试着提交、失败再回滚」，理由是「到处回滚数据结构很难做对」（`Documentation/gpu/drm-kms.rst:245-248`）。两个构形可以串用：每个参与方内部用 S11 在副本上校验，对外再用 S10 协商。

**其它构形**：
- S08 可逆步骤梯：同一个所有者按顺序做、倒序撤销；S10 是平级各方、各自撤销自己的预留。
- S20 事件通知链：普通的事前事件只能否决，已同意者不会被通知。网络设备的 `NETDEV_PRE_UP` 就是这样，否决后直接返回（`net/core/dev.c:1689-1692`），没有取消。只有少数事件走 robust 变体，网络设备里只有统计卸载这一对（`net/core/dev.c:9170-9171`）。所以 03.14 的可否决事件归 S20，不归 S10。
- S26 层级配额记账：`page_counter_try_charge` 沿父链逐级扣，某级超限就从最低级退到该级之前（`mm/page_counter.c:118-172` 的 `page_counter_try_charge`，回退循环 `page_counter_cancel` 在 `:167-169`，`for (c = counter; c != *fail; ...)`）。各级是父子关系，节点彼此知道对方，归 S26。
- [S54 幂等受理](S54-idempotent-receipt.md)：确认、取消重复到达时，参与方按协商号认出是同一个动作，认和回话的做法见它。

**反面教材：PCI 错误恢复的投票合并**（`drivers/pci/pcie/err.c:24-46`）。各驱动返回投票码，`merge_result` 逐个并入累计结果。它有两个问题：
1. 合并结果依赖投票顺序。累计值是 `CAN_RECOVER` 时新票 `RECOVERED` 会取代它，累计值是 `RECOVERED` 时新票 `CAN_RECOVER` 也会取代它，两种顺序得到不同结果。后一阶段是否执行取决于累计值是否恰好等于 `PCI_ERS_RESULT_CAN_RECOVER`（`drivers/pci/pcie/err.c:244`），所以顺序会改变后续流程。是否有驱动在实际中返回这种组合，没有核实。
2. 没有「取消」：已经投过票的驱动不会被告知结果被推翻。
业务里不要仿照它，投票合并只能是「全体通过」。PCI 这一整套其实是 S12 升级阶梯，不是 S10。

## 7. 给 coding agent 的约束
**选型判据**
- 业务文档出现「N 方都确认才生效」「预占、确认、释放」，且各方是独立系统：选 S10。
- 只有一个所有者、失败只需丢弃草稿：选 S11，不要用 S10。
- 顺序执行、有先后依赖、倒序撤销：选 S08。

**硬规则**（每条可写成检查）
1. 每个参与方必须同时提供 try、confirm、cancel，缺一个构建失败（R8）。
2. confirm 与 cancel 的签名不返回错误、不抛受检异常（R2）。
3. 不得在 try 里做任何对外可见的、没有对应 cancel 的副作用，例如发通知、扣费（R1）。
4. 不得在参与方函数里访问其它参与方（R5）。
5. cancel 只能由引擎调用，业务代码不得自己调其它参与方的 cancel（R3）。
6. 每个 try 成功的预留，必须能在 confirm 或 cancel 之一里消除，且只消除一次（R6）。
7. 拒绝时返回结构化的拒绝原因，不得返回 null 或抛异常代替拒绝（R9）。
8. 取消顺序在定义里显式声明（R10）。
9. confirm 和 cancel 必须幂等，以协商号为键（R11）。

**验收办法**
- 构造「第 k 个参与方拒绝」的用例，k 取遍 1 到 N：断言第 1 到 k-1 个各收到一次 cancel，第 k 到 N 个没有收到 cancel，所有参与方的预留余额回到初值，所有参与方的 confirm 都没有被调用。
- 构造「全体同意」的用例：断言每个 confirm 恰好调一次，没有 cancel。
- 构造「拒绝者在 try 里已经预留了一半」的用例：断言它自己清理（R4）。

**通用规矩**：除了上面的硬规则，还要守每张卡都适用的两条，见 [通用规矩](common-rules.md)：G1 缺省从严，放宽要显式写；G2 撞名、缺项、写了不生效，都当场报错。本卡已有对应规则的以本卡为准。

## 8. 遗留问题
**与主 agent 归纳不一致，以源码为准**：
1. 「取消逆序」不成立。cgroup 的取消循环与问循环同向，从编号小的走到拒绝者之前（`kernel/cgroup/cgroup.c:2762-2770`）；通知链的回滚事件沿链正向重放（`kernel/notifier.c:122`）；`cgroup_can_fork` 内部的回退也是正向（`kernel/cgroup/cgroup.c:6923-6928`（`cgroup_can_fork` 的 `out_revert` 循环，`j >= i` 时 `break`））。只有 Live Update 的 `finish` 阶段倒序（`kernel/liveupdate/luo_file.c:699` 的 `list_last_entry`），它不是取消。本卡把逆序列为 R10 的「迁移新增」选项，没有当作内核规则。
2. 取消「只对已同意者」是对的，但具体范围是「排在拒绝者之前」，拒绝者本身排除在外，这一点笔记没写，要求拒绝者在 try 里自清理（R4）。
3. `can_preserve` 不是一次表决，而是「这个处理器认不认领这个文件」的轻量检查。真正的协商是 `freeze`/`unfreeze` 和 `can_finish`/`finish`。`can_finish` 先对全体做纯检查，通过后才逐个 `finish`，没有取消。
4. 03.14 的可否决事件没有补偿，只有 7.4 的 robust 变体有。网络设备里用 robust 的只有统计卸载一对。
5. 笔记写 memfd 的 ops 在 `mm/memfd_luo.c:542-549`（那里是 `memfd_luo_handler`），实际 ops 表 `memfd_luo_file_ops` 在 `:532-540`，且 memfd 没填 `unfreeze` 和 `can_finish`。

**证据偏弱**：
- 完整的「问—做—取消」实现的子系统只有 3 个，每个的参与方都很少（cgroup 控制器三五个，Live Update 仅 1 个实现者），复现性靠机制相同而不是数量。
- 热补丁是半例：问与做按对象交替，不是先全问再全做；模块加载路径上，问成功而打补丁失败时会调 `post_unpatch`（`kernel/livepatch/core.c:1310` 的 `klp_post_unpatch_callback`），这一点与「取消只对已同意者」同向，但不是同一套引擎。
- 「预留恰好消费一次」没有机器检查，树里也没有系统排查违例。
- 业务侧的幂等（R11）内核里没有对应物，属迁移新增，没有内核证据。
- **独立核对（2026-12-14）**：引用共 77 条；改写为完整路径约 45 条（含 6 条原本无法解析的：`liveupdate.h`、`livepatch_external.h`、`err.c` 各有两个同名文件，`notifier.c` 后的裸行号 3066、3081、3199 实为 `kernel/cgroup/cpuset.c`）；行号修正 0 条；说法按源码改写 0 条；删除证据 0 条；补标识符约 14 条；计数抽查 3 个、修正 0 个（`can_attach`/`cancel_attach` 三个文件、`can_fork`/`cancel_fork` 两个文件、robust 通知链调用方，均在源码根下 `rg -l` 重跑一致）。已亲自核对 `kernel/cgroup/cgroup.c` 的 `cgroup_migrate_execute`：`out_cancel_attach` 循环正向走，`if (ssid == failed_ssid) break;` 在调 `cancel_attach` 之前，拒绝者自己不收到取消，卡里的描述成立。未能核实：`kernel/cpu_pm.c`、`kernel/power/` 下 robust 调用方的参与方数量；PCI 驱动是否真会返回会触发顺序依赖的投票组合（卡内已注明）。
