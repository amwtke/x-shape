<!-- 由 tools/build_skill.py 从 shapes/S07-neutral-ir.md 生成，不要手改。原文：https://github.com/amwtke/x-shape/blob/master/shapes/S07-neutral-ir.md -->

# S07 中立中间表示（Neutral Intermediate Representation）

> **一句话**：N 种来源和 M 种去向之间放一个由 core 拥有的规范化表示；来源只负责翻译成它，去向只负责从它翻译出去，任何两端不直接对接，规范表示的软件实现是语义基准。
> **属于**：[X04 对接](X04-integration.md)｜**填补的空白**：—（间接支撑版本演进）｜**证据**：5 个独立子系统（net 规则、VFS/iomap、固件描述、regmap、FUSE），置信度 高
> **来源笔记**：z04 04.13；z02 02.6、02.14；z01 01.13；z10 10.11；z03 03.12；z12 12.14、12.18；z08 08.1（z12、z08 条目仅作对照，见第 8 节）

## 1. 什么时候用
- 业务文档说「订单来自 App、小程序、开放平台、线下门店，后面的流程只处理一种订单」。
- 业务文档说「对接多家支付（或物流、短信）渠道，每家字段、状态码、报文格式都不同，内部不想被它们污染」。
- 业务文档里「渠道数」和「下游系统数」都会增长，而且两边增长互不相关（来 5 个渠道、接 3 个下游，不希望写 15 个对接）。
- 业务文档说「某下游做不了的情况要明确拒绝，不能悄悄少做一部分」，或「下游加速失败时回到主流程自己做」。
- 业务文档说「以主系统的处理结果为准，外部系统只是镜像或加速」。

不适用：
- 只有一种来源或一种去向，没有 N×M，用不着中间层，直接写适配器。
- 只需要「每种渠道各填一组操作、引擎调用」而没有统一的数据表示，用 S01 接口表。
- 需要按能力声明、求交集、缺项兜底，用 S06；S07 的「拒绝或软件兜底」是它的一部分，但 S06 的核心是能力位图。
- 对方的字段是一张数据字典要被逐字段解析校验，用 S28。

## 2. 构形
### 框架这边：固定的流程（业务代码不能改）
1. core 定义规范表示（匹配部分加动作列表，或「区间到映射」）以及它的分配、遍历、访问器。
2. 每个来源有一个翻译函数：来源私有对象进，规范表示出。翻译在 core 约定的入口里调用。
3. 翻译时 core（或翻译函数）逐项检查来源的内容是否都有规范表示里的对应物；没有就带着结构化的错误信息拒绝。
4. 规范表示交给去向。去向只读规范表示，通过 core 给的访问器取字段，不读来源的私有类型。
5. 去向可以接受、拒绝（明确错误码加原因），或只接受一部分；core 按「软件基准」规则决定是回到软件路径还是整体失败。
6. 去向表达不了时 core 不替它近似；规范表示里每种动作都有 core 自己的软件实现，作为语义基准。

### 业务这边：要填的扩展点
| 扩展点 | 含义 | 必填 | 缺省时引擎怎么做 | 调用时机与上下文 |
|---|---|---|---|---|
| 来源翻译函数 | 把一种来源的私有对象翻译成规范表示 | 每个来源必填 | 无翻译则该来源不能走此路径 | 来源收到变更时，core 提供分配好的规范表示和 extack |
| 去向实现 | 从规范表示翻译到具体对象并应用 | 每个去向必填 | 未实现则该去向不参与；没有去向时只走软件基准 | core 把规范表示和命令（新增、替换、统计）交给它 |
| 规范表示的软件语义 | 每种动作在 core 里的基准实现 | core 持有，不是业务扩展点 | — | 软件路径执行 |
| 能力校验 | 去向表达不了某项时返回拒绝和原因 | 去向必填 | 缺失的操作取统一默认失败值 | 去向收到规范表示的第一步 |

### 设计旋钮
- **纯数据还是数据加动作**：`flow_rule` 是数据（匹配加动作 id 列表，`include/net/flow_offload.h:441-444`），去向自己决定怎么执行；路由查找结果则直接带下一步函数（`struct dst_entry` 的 `input/output`，z03 03.12，业务上更像策略对象）。选数据：去向多、各自实现不同；选带动作：下游只有一种处理流程。
- **去向表达不了时怎么办**：三种，内核都有。整体拒绝（用户指定 `skip_sw`，`net/sched/cls_flower.c:489`）；软件兜底（没指定则卸载失败时继续走软件，同一行返回 0）；部分下沉（iomap 的 `iomap_begin` 只返回一个能表达的单段映射，剩余由循环继续问，`include/linux/iomap.h:207-211`）。
- **扩展方式**：往枚举里加 id（`enum flow_action_id`，`include/net/flow_offload.h:150` 起，当前 `FLOW_ACTION_ACCEPT` 到 `FLOW_ACTION_CONTINUE` 共 36 种加 `NUM_FLOW_ACTIONS` 计数项）；FUSE 另有协议次版本号加发送时的统一调整（z02 02.14）。
- **有无参考实现**：有。软件路径永远是语义基准，卸载结果必须与它一致；iomap 的通用循环在 `fs/iomap/` 里就是读写语义的唯一实现。

### 落地时要定的事
这张卡是从内核总结的。内核进程不会中途消失，没有数据库事务，通常也只有一个实例，所以上面的流程没有提下面这几件事。业务系统落地时要逐项定下来。每一条都有检查器穷举给出的反例，见 [formal/X04-integration.md](https://github.com/amwtke/x-shape/blob/master/formal/X04-integration.md)。

| 要定的事或要补的要求 | 类别 |
|---|---|
| 查表要按（操作，码）查，同一状态码在不同操作下含义可以不同 | 落地时要定 |
| 「发出去没应答」和「根本没发出去」要分开处理，不能合并 | 落地时要定 |

## 3. 唯一写法规则
| 编号 | 规则 | 内核证据 | 内核里谁来检查 |
|---|---|---|---|
| R1 | 去向只读规范表示，不得接触来源的私有类型 | 驱动收到的是 `flow_cls_offload`，里面是 `flow_rule`；取字段用 `flow_rule_match_*` 访问器（26 个声明，`flow_offload.h`） | 类型：来源私有结构 `cls_fl_filter` 不出现在驱动的回调签名里；其余仅约定 |
| R2 | 来源只做「私有对象到规范表示」的翻译，翻译后不再把私有对象交给去向 | `fl_hw_replace_filter` 把 `f->mkey`、`f->mask` 指针装进 `rule->match`，把动作交给 `tc_setup_offload_action`（`net/sched/cls_flower.c:463-490`）；nft 在 `nft_flow_rule_create`（`net/netfilter/nf_tables_offload.c:88`）做同样的事 | 类型加评审 |
| R3 | 规范表示里没有对应物的内容必须在翻译处拒绝，并带原因，不得悄悄丢弃 | 动作没有 `offload_act_setup` 时 `-EOPNOTSUPP`，原因「Action does not support offload」（`net/sched/cls_api.c:3855-3862`）；nft 规则里 `num_actions == 0` 时 `-EOPNOTSUPP`（`net/netfilter/nf_tables_offload.c:106`，该处没有 extack 原因） | 运行期错误码加 extack；无静态检查 |
| R4 | 去向表达不了某项时返回 `-EOPNOTSUPP` 加 extack 原因，不得近似执行 | `drivers/net/ethernet/microchip/lan966x/lan966x_tc_flower.c:82、276、311、424、487、519` 都返回 `-EOPNOTSUPP`；311、424、487、519 行前直接 `NL_SET_ERR_MSG_MOD` 写原因，82、276 行的原因由被调用的 `flow_rule_is_supp_control_flags`、`flow_action_basic_hw_stats_check` 写入 extack | 仅约定；树里找得到近似执行的驱动需逐个评审，本卡未做全量排查 |
| R5 | 规范表示里每种动作都有 core 的软件语义，新增动作 id 必须同时有软件实现 | `FLOW_ACTION_DROP` 在 `net/sched/act_gact.c:249` 由 gact 的 `tcf_gact_offload_act_setup` 填入（`:238-249`），软件路径本来就有 gact；它对不能表达的 `continue` 动作明确拒绝并写原因 `Offload of "continue" action is not supported`（`:255-260`） | 仅约定；迁移时可在 build() 里检查「动作枚举都有软件处理器」，属迁移新增 |
| R6 | 卸载与软件的取舍由用户标志决定，且两个互斥标志不能同时给 | `tc_flags_valid`（`include/net/pkt_cls.h:734-745`）；`skip_sw` 失败则报错、否则继续软件（`net/sched/cls_flower.c:489、502`） | 运行期校验函数 |
| R7 | 规范表示自带统计和能力检查的公共函数，去向调用而不是自己写 | `flow_action_basic_hw_stats_check`（`include/net/flow_offload.h:435`）把「混用统计类型」之类拒绝统一成 extack | 公共函数；使用与否仅约定 |
| R8 | 新增一种来源或去向不修改另一侧 | 前端 matchall、nft、flowtable、ethtool 各自调 `flow_rule_alloc`（`net/sched/cls_matchall.c:94`、`net/netfilter/nf_tables_offload.c:18`、`net/netfilter/nf_flow_table_offload.c:812`、`net/ethtool/ioctl.c:3634`），40 个驱动 .c 用 `flow_rule_match_*` 不随前端增长 | 结构上由类型保证 |
| R9 | 规范表示缺失的操作要有统一默认值（成功或失败），不得由调用方各自判断 | `fwnode_call_int_op` 缺失时返回 `-ENXIO`（`fwnode` 本身为空或错误指针时返回 `-EINVAL`，`include/linux/fwnode.h:190-192`），bool 取 false，指针取 NULL（`:194-200`） | 宏 |
| R10 | 通用循环由 core 持有，去向只答「这一段是什么」，循环体不得自行推进位置 | `iomap_iter`（`fs/iomap/iter.c:61`）调 `iomap_begin`（`:110`）；位置只经 `iomap_iter_advance`（`:23`，`iter->pos += count` 在 `:27`，`fs/iomap` 里 `iter->pos +=` 仅此一处）推进；循环写法 `fs/iomap/buffered-io.c:600` | `WARN_ON_ONCE`：`iomap_iter_advance` 拒绝超出剩余长度的推进（`fs/iomap/iter.c:26`），`iomap_iter` 把旧语义的正数 `iter->status` 当作 `-EIO`（`fs/iomap/iter.c:90`）；循环体写法仅约定 |

## 4. 内核实例
<!-- example:begin -->
源码走读（框架的固定流程、一个实现者写了什么、写错了谁来拦；代码逐字摘录并经脚本核对）：[examples/S07-neutral-ir.md](https://github.com/amwtke/x-shape/blob/master/shapes/examples/S07-neutral-ir.md)
<!-- example:end -->

| 子系统 | 引擎在哪 | 扩展点是什么 | 规模 | 证据 |
|---|---|---|---|---|
| 网络规则（tc、nft、flowtable、ethtool 到硬件） | `include/net/flow_offload.h`、`net/sched/cls_api.c` | 前端翻译为 `flow_rule`；驱动在 `ndo_setup_tc` 里消费 | 至少 4 个前端；40 个驱动 .c 用访问器；51 个驱动 .c 有 `.ndo_setup_tc`（本次 `rg` 复核） | `include/net/flow_offload.h:441-444`（`struct flow_rule`）、`net/sched/cls_flower.c:463-505`（`fl_hw_replace_filter`） |
| VFS 的 iomap | `fs/iomap/iter.c`、`include/linux/iomap.h` | 文件系统填 `iomap_begin`（必填）和 `iomap_end`（可空），产出 `struct iomap`（`addr/offset/length/type/flags`） | 有 `iomap_ops` 实例的有 ext2、ext4 等多个文件系统；`fs`、`block` 下提到 `struct iomap_ops` 的 .c 共 24 个（含使用方） | `include/linux/iomap.h:110-121、206-224`；`fs/ext2/inode.c:889`、`fs/ext4/inode.c:3837` |
| 固件描述（设备树、ACPI、软件节点） | `include/linux/fwnode.h` | 三种描述各填一张 `fwnode_operations`，驱动只调统一查询 | 3 个独立实现（of、acpi、swnode） | `include/linux/fwnode.h:139-185`；`drivers/of/property.c:1640`；`drivers/base/swnode.c:694` |
| regmap（寄存器访问与总线解耦） | `drivers/base/regmap/regmap.c` | `regmap_config` 描述寄存器空间，`regmap_bus` 适配 i2c/spi/mmio | 笔记计数未复核 | `include/linux/regmap.h:408、611` |
| FUSE（VFS 调用翻译成消息） | `fs/fuse/dev.c` | 每个 VFS 调用填 `fuse_args`（opcode 加参数），传输层可替换 | 笔记计数未复核；同类远端协议文件系统本卡未读 | 笔记 02.14 |

### 最小真实示例
`net/sched/cls_flower.c`：来源（flower 规则）翻译成规范表示，失败时按用户标志决定拒绝还是回软件。
```c
	err = tc_setup_offload_action(&cls_flower.rule->action, &f->exts,   /* 484 翻译，tc 动作 -> flow_action */
				      cls_flower.common.extack);
	if (err) {
		kfree(cls_flower.rule);
		return skip_sw ? err : 0;   /* 489 拒绝或软件兜底，由 skip_sw 决定 */
	}
	err = tc_setup_cb_add(block, tp, TC_SETUP_CLSFLOWER, &cls_flower, /* 492 去向：驱动回调 */
			      skip_sw, &f->flags, &f->in_hw_count, rtnl_held);
	...
	if (skip_sw && !(f->flags & TCA_CLS_FLAGS_IN_HW))
		return -EINVAL;             /* 502-503 要求只走硬件却没下沉成功，明确失败 */
```
构形决定的行：翻译调用、「拒绝或兜底」的二选一、对「必须下沉」的再确认。注：上面为方便阅读合并了 484-485 两行并省略了 488 的空行，用 `...` 省略了 494-501 的清理与错误分支，行号对应原文件。

## 5. 迁移到业务系统
### 业务元素到代码元素
| 业务文档里的元素 | 代码元素 |
|---|---|
| 「统一订单」「内部支付单」的字段清单 | 一个不可变的规范对象（如 `CanonicalOrder`），由中心模块拥有，字段只增不改 |
| 每个渠道（App、小程序、某支付公司） | 一个翻译器，只做「渠道报文到规范对象」；一个渠道一个类 |
| 每个下游（仓储、风控、某物流） | 一个出口适配器，只做「规范对象到下游报文」；一个下游一个类 |
| 规范对象里的「动作」或「操作类型」清单 | 一个枚举，每个枚举值在主流程里有自己的处理（语义基准） |
| 「某下游不支持 X」 | 出口适配器返回带原因的拒绝，不得改成近似的 Y |
| 「下游做不了时由我们自己做」 | 引擎里的兜底分支，由规范对象上的标志决定拒绝还是兜底 |

### 落地草图
示意，不是定稿 API。
```java
CanonicalOrder.Schema schema = CanonicalOrder.schema()
    .action(OrderAction.RESERVE_STOCK, ctx -> inHouse.reserve(ctx))   // 软件语义基准
    .action(OrderAction.CHARGE,        ctx -> inHouse.charge(ctx))
    .build();
Hub<OrderCtx> hub = Hub.builder(schema)
    .source(Channel.MINI_APP,  MiniAppTranslator::toCanonical)       // 来源只出规范对象
    .source(Channel.OPEN_API,  OpenApiTranslator::toCanonical)
    .sink(Sink.WAREHOUSE_A,    WarehouseAOut::apply, Fallback.IN_HOUSE)
    .sink(Sink.PAY_GATEWAY_B,  PayBOut::apply,       Fallback.REJECT)  // 表达不了就拒绝
    .build();   // 检查：每个动作有语义；每个出口声明了兜底策略；没有来源直连出口

hub.accept(Channel.MINI_APP, rawPayload, ctx);   // 翻译 -> 校验 -> 分发，引擎持有控制流
// 出口：Rejection.of(Reason.UNSUPPORTED_ACTION, "...") 带结构化原因，不抛裸异常
```
### 定义构建期应检查的规则
- 每个来源翻译器的返回类型是规范对象；每个出口的入参类型是规范对象（编译期）。
- 规范对象的每个动作枚举值都有软件处理器（对应 R5，迁移新增）。
- 每个出口显式声明「拒绝」或「兜底」，没有默认值（对应 R4、R6）。
- 来源与出口注册表互相不引用；规范对象所在包不依赖任何渠道或下游包（对应 R1、R8，可用包依赖检查）。
- 规范对象带版本号；翻译器声明它支持的版本（迁移新增）。

### 典型场景
- **多渠道订单**：App、小程序、开放平台各有一个翻译器；仓储、风控、结算只认统一订单；新增一个渠道只加一个翻译器。
- **多家支付或物流**：内部支付单是规范对象，每家渠道一个出口适配器；某家不支持分期时返回明确拒绝，而不是悄悄改成全款。
- **外部系统当加速器**：主系统先在自己库里完成扣库存的完整语义，再把同一份规范对象镜像给外部仓储，外部失败则主流程仍然成立。

## 6. 与其它构形的关系
- **与 S01 接口表**：S01 只有回调表，引擎调用点固定，每个实现者各自带着自己的数据格式；没有 core 拥有的规范数据表示。S07 的核心是那份规范数据加「来源只进、去向只出」。判别办法：两个不同实现者之间要不要交换数据？要交换且不想互相认识，就是 S07。
- **与 S06 能力协商与回退**：S06 用能力位求交集；S07 里去向「表达不了就拒绝或兜底」是简化版，二者常一起用，S06 决定兜不兜，S07 提供兜底要对齐的语义基准。
- **与 S28 声明式字段表**：S28 管一份外部数据怎么逐字段解析校验；S07 的来源翻译器内部可用 S28 解析来源报文。
- **与 S29 可扩展接口契约**：规范对象本身就应按 S29 设计（只增不改）。
- **与三个已有仓库**：与 pipeliner 的数据集（dataset）类似，都是 core 持有的规范数据；但 pipeliner 的节点之间按图连接，S07 是星形，两端互不相连。与 MyLuncher 的 ProcessorContext 相比，Context 是一次调用的载体，规范对象是跨来源和去向的数据契约，二者可嵌套。
- **容易混淆**：普通适配器只有一对一；多渠道各写一个到每个下游的适配器就是 N×M，这是反模式，应改为 S07。

## 7. 给 coding agent 的约束
**选型判据**：业务文档出现至少两种来源且至少两种去向，或来源或去向会持续增加，且各端字段不同；否则不要用。

**硬规则**（每条可写成检查）：
1. 来源翻译器和出口适配器之间没有直接引用（包依赖检查）。
2. 出口适配器的入参只能是规范对象，不得出现来源报文类型（编译期）。
3. 翻译器的出参只能是规范对象，且不得持有来源报文类型的引用字段（编译期加评审）。
4. 规范对象不可变；字段增加只能向后兼容（有默认值）。
5. 出口遇到不支持的动作必须返回带原因的拒绝，禁止 `default: return OK`、禁止「近似执行」（搜 `default` 分支的检查）。
6. 规范对象里的每个动作枚举必须有软件语义处理器（build() 检查）。
7. 每个出口必须显式声明拒绝或兜底。
8. 新增来源不得修改任何出口类，新增出口不得修改任何来源类（diff 检查：一次提交只改一侧）。

**验收办法**：
- 往规范对象里放一个出口不支持的动作，断言得到带原因的拒绝，而且没有任何副作用。
- 对同一份规范对象，分别走「主流程软件语义」与「出口加速」，结果一致（语义基准对照测试）。
- 加一个新来源（或新出口）的 PR，断言除新文件和注册行外没有别的改动。

**通用规矩**：除了上面的硬规则，还要守每张卡都适用的两条，见 [通用规矩](common-rules.md)：G1 缺省从严，放宽要显式写；G2 撞名、缺项、写了不生效，都当场报错。本卡已有对应规则的以本卡为准。

## 8. 遗留问题
- 主 agent 要点的核对结果：「4 个前端」属实但本次核到更多：matchall、nft、flowtable、ethtool 均各自调用 `flow_rule_alloc`（DSA 在笔记里列为前端，本次未核）；「40 个驱动文件」属实（`rg` 复核），另 51 个驱动 .c 有 `.ndo_setup_tc`。
- 「硬件卸载以软件为准」的精确语义：默认不是「卸载失败则报错」，而是「翻译失败返回 0 继续走软件，只有 `skip_sw` 时才报错」（`net/sched/cls_flower.c:489`）；这是与要点最容易误读的地方。
- 笔记 z03 03.12（`dst` 携带下一步函数）在本卡只用作「数据加动作」旋钮的对照，未回源核对其行号。z12 12.14（serial_core）、12.18（HID）、z08 08.1（bio 与 request）、z10 10.11（regmap 的统计计数）、z02 02.14（FUSE 行号）未回源核对，卡内涉及处标注了「笔记」。
- 「iomap_ops 在 13 个目录实现」笔记计数未复核；本次 `rg -l 'struct iomap_ops' fs block` 得 24 个文件（含使用方，不等于实现者）。
- 复现性：硬件卸载（多前端到多驱动）是唯一完整的 N×M 实例；iomap、fwnode、regmap、FUSE 是「M 个实现者对一个中立接口」，来源端不一定有多个，严格说是 N=1 或 M=1 的退化形态。证据对 N×M 的支撑只有 net 规则一处，其余是半个实例，这是本卡最弱的地方。
- 规则 R4（去向不得近似）在内核里没有机器强制，且没有排查过驱动里是否存在近似执行的违例。
- 示例代码块中为可读性省略了部分行并加了注释，不是逐字摘录。
- **独立核对改写记录**：（1）R5 原引 `net/sched/act_gact.c:253-261`，该范围含 GOTO 分支，真正拒绝并写原因的是 `continue` 分支的 `:255-260`，已改。（2）R4 原写六处都「配 `NL_SET_ERR_MSG_MOD`」，实际只有 311、424、487、519 四处直接写，82、276 两处由被调用函数写入 extack，已改。（3）R9 原写缺失时返回 `-ENXIO`，宏里 `fwnode` 为空或错误指针时返回 `-EINVAL`，已补。（4）R10 原写 `fs/iomap/iter.c:90` 的 `WARN_ON_ONCE` 为「笔记，附近」，已核对：它检查的是旧语义下的正数 status，与推进位置的检查（`fs/iomap/iter.c:26`）是两处，已分开写。（5）R3 的 nft 例子（`net/netfilter/nf_tables_offload.c:106`）没有 extack 原因，已注明。（6）示例末尾的省略说明原写 486-488、496-501，与所列代码不符，已按实际省略处改写。
**独立核对（2026-12-14）**：引用共 51 条；改写为完整路径 0 条；行号修正 1 条；说法按源码改写 5 条；删除证据 0 条；补标识符 6 条；计数抽查 5 个、修正 0 个（`flow_rule_match_*` 26 个声明、驱动 40 个 .c、`.ndo_setup_tc` 51 个、`iomap_ops` 24 个、动作枚举 36 种均与卡一致）。未能核实：iomap_ops 在 13 个目录实现、regmap 与 FUSE 规模、`dst_entry` 与 z12、z08 各条仍为笔记，R4 的全量违例排查未做。
