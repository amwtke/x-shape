<!-- 由 tools/build_skill.py 从 shapes/S06-capability-negotiation.md 生成，不要手改。原文：https://github.com/amwtke/x-shape/blob/master/shapes/S06-capability-negotiation.md -->

# S06 能力协商与回退（Capability Negotiation + Fallback）

> **一句话**：实现者把「我能做什么」声明成数据（能力位、数值上限），引擎把「实现者支持的、使用者想要的、依赖方允许的」求交集得到生效集合；缺的能力由通用实现在唯一的出口处兜底，上层代码不按能力分支。
> **属于**：[X04 对接](X04-integration.md)｜**填补的空白**：版本演进｜**证据**：5 个独立子系统（网络设备特性、virtio、ethtool/i2c 能力声明、KVM/ACPI 运行时协商、TC 卸载回退），置信度 高（网络、virtio）/ 中（其余）
> **来源笔记**：z03 03.5；z03 03.6；z03 03.11；z03 Q3；z12 12.9；z12 12.16；z20 20.1；z20 20.7；z21 21.16；z02 02.8；z02「种子之外的发现」第 1 条；z04 04.13（z18 18.9 已读，判定不属于本构形，见第 8 节）

## 1. 什么时候用

业务文档里的信号：
- 「各渠道（支付通道、物流商、短信商）支持的功能不一样，有的不支持部分退款，有的不支持分账」。
- 「渠道不支持时，由平台用通用办法处理（例如拆成整单退款加重新收款、平台自己分账）」。
- 「上线新功能时，老渠道、老商户不受影响；渠道声明支持后才对它生效」。
- 「商户想开某个功能，但要看渠道支持、合同允许、上级商户是否放开」。
- 「渠道方升级后新增了功能，要通知相关模块重新计算可用功能」。
- 「渠道声明的单笔限额、批量上限，超出就由平台统一拒绝，不让每个渠道适配器各写一遍判断」。

不适用，以及容易混淆的构形：
- 接口定义本身怎么长期演进（新老调用方在字段层面永远能对话）：用 **S29 可扩展接口契约**。S06 是两方在运行时商量「这一次能用哪些功能」，结果随双方、随时刻而变；S29 是接口定义的静态演进规则，不需要任何一次商量，规则写死在定义里。
- 多条限制取最严、下级不能突破上级：用 **S25 约束聚合**。S06 的交集是「功能开关」的交集，S25 是「数值约束」按固定函数聚合；两者常一起用（见第 6 节）。
- 按顺序问候选「是不是你的」：用 **S04 认领链**。S06 不是挑一个实现，而是同一个实现上有哪些功能生效。
- 代价递增的一串手段、上一级失败才用下一级（先内联执行、再轮询、再线程池）：用 **S12 升级阶梯**。S06 的回退是「能力缺失就由通用实现补齐」，缺失是事先声明好的，不是执行失败后才发现的。
- 多方逐个表态、全体同意才做：用 **S10 三段式协商**。S06 只求交集，不要求全员同意，也没有「已同意的取消」。

## 2. 构形

### 框架这边：固定的流程（业务代码不能改）
1. 实现者在注册之前把能力写成数据：能力位集合、数值上限（网络设备的 `hw_features`/`features`，virtio 的 `feature_table`，ethtool 的 `supported_coalesce_params`）。
2. 注册时引擎补全：并入通用实现永远能提供的能力（`net/core/dev.c:11394` 把软件 GSO/GRO 并入 `hw_features`），算出「使用者想要的」初值（`:11402` `wanted_features = features & hw_features`），然后第一次求值（`__netdev_update_features`，`:11451`）。
3. 使用者只能改「想要」，且只能改实现者声明过可改的范围（`net/ethtool/features.c:261-262`：`wanted &= ~hw_features; wanted |= req & hw_features`）。
4. 引擎求值，固定顺序（`net/core/dev.c:11003-11112`）：取想要集合（`:11013`）→ 实现者修正扩展点（`:11015-11016`）→ 引擎按依赖规则再修正（`:11019`，`netdev_fix_features` 在 `:10904`：TSO 依赖 SG、两种校验和不得并存等）→ 与上下层设备同步（`:11022`）→ 与当前不同才调实现者的应用扩展点（`:11025` `dev->features == features` 则跳过，`ndo_set_features` 在 `:11031-11032`）。
5. 应用失败不提交新集合，只记日志，并返回「有变化」以免漏通知（`net/core/dev.c:11034-11042`）；成功才写入生效集合（`dev->features = features`，`:11092`；VLAN/UDP 隧道端口的三个分支为了顺序要求在 `:11066,11076,11085` 提前写入）。
6. 生效集合变了就发通知（`netdev_update_features` 在 `net/core/dev.c:11106-11109`，调 `netdev_features_change`，定义在 `:1588`）。
7. 出口兜底：每个数据包出站都经过同一个出口 `validate_xmit_skb`（`net/core/dev.c:4019-4076`），按生效集合算出本次有效能力（`netif_skb_features`，`:3846`），不足则由引擎软件分段、线性化、补校验和（`netif_needs_gso`、`skb_gso_segment`、`__skb_linearize`、`skb_csum_hwoffload_help`，`:4036-4065`）；失败统一丢弃并计数（`kfree_skb`、`dev_core_stats_tx_dropped_inc`，`:4071-4075`）。
8. 另一种时机：握手式（一次性）。virtio 在 probe 前取驱动表与设备位的交集（`drivers/virtio/virtio.c:305-309`），交集写入 `features_array`（`:305-309`）后确认（`virtio_features_ok`，`:204`，调用点 `:343`），确认通过才调 `probe`（`:347`），任一步失败走 `err` 标号置 `VIRTIO_CONFIG_S_FAILED`（`virtio_add_status`，`:363`）。

### 业务这边：要填的扩展点
| 扩展点 | 含义 | 必填 | 缺省时引擎怎么做 | 调用时机与上下文 |
|---|---|---|---|---|
| 能力声明（数据） | 本实现支持的能力位与上限 | 是 | 没声明的能力一律视为不支持 | 注册之前填好，注册后不再改（`Documentation/networking/netdev-features.rst:24-26`：`hw_features` 在 `ndo_init` 里初始化，之后不改） |
| 修正扩展点 `fix` | 按本实现的当前状态收窄或剔除能力 | 否 | 视为原样通过 | 每次求值都会调，必须无状态、可重复调用（`Documentation/networking/netdev-features.rst:78-83`） |
| 应用扩展点 `apply` | 让实现真正匹配生效集合 | 否 | 视为成功 | 仅在生效集合与当前不同时调；失败不提交 |
| 出口过滤扩展点 `check` | 按具体请求再收窄能力（如隧道包） | 否 | 引擎默认过滤（`net/core/dev.c:3765` 定义 `dflt_features_check`，`:3867-3871` 在 `netif_skb_features` 里选用） | 出口每次调用 |
| 通用兜底实现 | 能力缺失时引擎自己执行的办法 | 引擎自带 | 不是扩展点，业务代码不得绕过 | 出口统一调用 |
| 变更通知订阅 | 生效集合变化时被告知 | 否 | 不订阅则无感 | 求值后，引擎持锁发出 |

### 设计旋钮
- **能力的表达**：位（网络特性、virtio、ethtool 参数掩码）；枚举加数值上限（i2c 的 `max_num_msgs`、`max_write_len`，`include/linux/i2c.h:700`）；由已填扩展点推导（`fs/open.c:954-963` 在打开文件时把读写函数是否存在折算成 `FMODE_CAN_READ/WRITE/ODIRECT`，之后热路径只测位）。
- **协商时机**：握手一次（virtio、ACPI `_OSC`），还是每次变更重算（网络特性，三个触发点：注册、使用者请求、实现者主动重算，`Documentation/networking/netdev-features.rst:56-59`：注册、用户请求、`netdev_update_features()` 被调用）。业务里渠道能力很少变，选握手一次加「渠道升级时显式重算」。
- **实现者能否否决或修正**：网络有 `fix` 扩展点，可以收窄；virtio 有 `validate` 扩展点，可以改特性位并触发重写（`drivers/virtio/virtio.c:327-340` 的 `drv->validate`）；ethtool 与 i2c 没有扩展点，纯声明。
- **回退放在哪一层**：出口统一兜底（网络 `validate_xmit_skb`）；或者调用点前置拒绝（ethtool SET、i2c `__i2c_transfer` 前的限制检查，`drivers/i2c/i2c-core-base.c:2238` 的 `i2c_check_for_quirks`）。前者是「降级后继续」，后者是「拒绝」，一个业务能力只能选一种。
- **新能力默认开还是关**：KVM 要求新特性默认关、使用者显式启用，且启用前必须能被发现（`Documentation/virt/kvm/review-checklist.rst:12-19`，`virt/kvm/kvm_main.c:5065-5068`）；网络的软件特性默认开（`net/core/dev.c:11395`）。选择依据：开了会改变旧调用方行为的，默认关。
- **一次还是两阶段**：ACPI `_OSC` 先带查询位问一遍，拿到对方接受的交集，再用交集正式提交（`drivers/acpi/bus.c:346` `OSC_QUERY_ENABLE` 置位先查询，`:365` `capbuf[i] &= retbuf[i]` 取交集，`:373` `if (!test)` 全零则不提交，`:399` 提交后再取一次交集）；能力位只会被清除，不会增加。

### 落地时要定的事
这张卡是从内核总结的。内核进程不会中途消失，没有数据库事务，通常也只有一个实例，所以上面的流程没有提下面这几件事。业务系统落地时要逐项定下来。每一条都有检查器穷举给出的反例，见 [formal/X04-integration.md](https://github.com/amwtke/x-shape/blob/master/formal/X04-integration.md)。

| 要定的事或要补的要求 | 类别 |
|---|---|
| 调用能力前必须先求交集，不能调下去才发现没实现 | 落地时要定 |

## 3. 唯一写法规则
| 编号 | 规则 | 内核证据 | 内核里谁来检查 |
|---|---|---|---|
| R1 | 能力是声明的数据；调用者不自己探测，业务代码里不出现「某渠道不支持就怎样」的分支 | ethtool 驱动只填 `supported_coalesce_params`（`drivers/net/ethernet/intel/e1000/e1000_ethtool.c:1863`），不支持的参数由 core 统一拒绝（`net/ethtool/coalesce.c:361-373`） | 运行期统一校验，返回 `-EINVAL` 并用 extack 指出属性；业务代码里的分支本身是「仅约定」 |
| R2 | 生效集合只由引擎计算，实现者不得直接改生效集合 | `__netdev_update_features`（`net/core/dev.c:11003`）是写 `dev->features` 的函数（函数内 4 处赋值：`:11066,11076,11085,11092`）；`Documentation/networking/netdev-features.rst:29-31` 规定只有 core 或 `ndo_set_features` 的错误路径能改（同文 `:66-67` 又允许经 `ndo_fix_features`，文档自身不一致） | 持锁断言 `ASSERT_RTNL` 与 `netdev_ops_assert_locked`（`net/core/dev.c:11010-11011`）；「不得直接改」是仅约定 |
| R3 | 回退只有一个出口，实现者不得在自己的发送函数里另写降级 | 出站统一过 `validate_xmit_skb`（`net/core/dev.c:4844` 直接调用；`:4089` 的 `validate_xmit_skb(skb, dev, again)` 在列表函数 `validate_xmit_skb_list` 内，该列表函数由 `:4907` 调用） | 实现者拿不到未经过滤的请求；不是编译期强制，两个调用点之外新增路径需评审 |
| R4 | 未知的不兼容位必须拒绝；未知的兼容位可忽略；只读兼容位按模式处理 | ext4 挂载：未知 INCOMPAT 拒绝（`fs/ext4/super.c:3614-3619`），未知 RO_COMPAT 仅在读写挂载时拒绝（`:3630`，`:3640-3646`）；ethtool SET 拒绝非 ethtool 位（`net/ethtool/features.c:250-253`，`-EINVAL`）；不在 `hw_features` 内的位不报错而是静默掩掉（`:261-262`） | 运行期检查。ext4 的未知 COMPAT 位没有任何调用点检查（宏 `EXTN_FEATURE_FUNCS`，`fs/ext4/ext4.h:2273-2277` 生成了函数，`rg 'has_unknown_ext[0-9]_compat_features' fs` 无调用点），是靠「不写检查」实现的忽略 |
| R5 | 能力变化必须通知相关方 | `netdev_update_features` 有变化就调 `netdev_features_change`（`net/core/dev.c:11106-11109`） | 实现者必须走这个入口重算，直接改位不会通知；仅约定 |
| R6 | 实现者不得声明自己做不到的能力 | `ethtool_check_ops`：声明了 `set_coalesce` 却没有 `supported_coalesce_params` 就拒绝注册（`net/ethtool/common.c:924`，调用点 `net/core/dev.c:11343`）；virtio 核对驱动使用的特性在自己的表内（`drivers/virtio/virtio.c:106-124`，`virtio_check_driver_offered_feature`，不在表内则 `BUG()`，`:122`） | 注册期 `WARN_ON` 加拒绝；注释自承运行时替换 ops 查不到（`common.c` 末尾的 NOTE）。「声明了就必须真能做」没有自测，迁移时补 |
| R7 | `fix` 扩展点无状态，可被反复调用，不改实现者状态 | `Documentation/networking/netdev-features.rst:78-83`（`netdev_fix_features()` 之后的说明：回调应无状态、可被多次调用） | 仅约定 |
| R8 | 不得在 `fix`/`apply` 里再触发重算 | `Documentation/networking/netdev-features.rst:64-67`（`netdev_update_features()` 不应从 `ndo_*_features` 回调里调） | 仅约定 |
| R9 | `apply` 失败不提交新集合，仍要通知 | `net/core/dev.c:11034-11042`（失败返回 -1，注释说明宁可多发通知） | 引擎代码强制 |
| R10 | 新能力若会改变旧调用方行为，默认关，使用者显式启用；启用前必须能被发现 | `virt/kvm/kvm_main.c:5065-5068`（启用 dirty ring 前先检查可发现）；`Documentation/virt/kvm/review-checklist.rst:12-19` | 评审清单加 selftests（`tools/testing/selftests/kvm`）；没有自动检查「每个 CAP 都有文档」 |
| R11 | 启用能力时可选的参数范围由发现结果限定 | `virt/kvm/kvm_main.c:5036-5046`（启用参数必须落在允许掩码内）；`arch/x86/kvm/x86.c:6732-6735`（`KVM_CAP_DISABLE_QUIRKS2` 拒绝未知位，`-EINVAL`；而旧版 `KVM_CAP_DISABLE_QUIRKS` 只是按 `supported_quirks` 掩码静默裁掉，`:6737-6738`） | 运行期检查；新旧两版并存本身说明「拒绝而非裁剪」是后来补上的规则 |
| R12 | 使用者显式要求「不要兜底」时，能力缺失返回错误，不降级 | `net/sched/cls_flower.c:489`（`skip_sw ? err : 0`：`skip_sw` 才返回错误，否则返回 0 回落软件）、`:502`（`skip_sw` 且未真正下发则 `-EINVAL`）；`include/net/pkt_cls.h:733-734`（`tc_flags_valid`，SKIP_HW 与 SKIP_SW 互斥） | 标志位校验加运行期返回码；迁移新增为「业务侧必须提供这个开关」 |
| R13 | 兜底实现与原生实现语义必须一致，兜底是基准 | `04.13` 的约定：软件路径是语义基准，卸载必须与之一致（笔记归纳，未回源核对） | 内核里无机器检查；迁移新增：同一组用例对原生和兜底各跑一遍 |

## 4. 内核实例
<!-- example:begin -->
源码走读（框架的固定流程、一个实现者写了什么、写错了谁来拦；代码逐字摘录并经脚本核对）：[examples/S06-capability-negotiation.md](https://github.com/amwtke/x-shape/blob/master/shapes/examples/S06-capability-negotiation.md)
<!-- example:end -->

| 子系统 | 引擎在哪 | 扩展点是什么 | 规模 | 证据 |
|---|---|---|---|---|
| 网络设备特性 | `net/core/dev.c:11003`（求值）、`:4019`（出口兜底） | `hw_features` 等声明字段，`ndo_fix_features`、`ndo_set_features`、`ndo_features_check` | `.ndo_fix_features` 65 个 .c、`.ndo_set_features` 105 个 .c（本次 `rg -l` 复核） | 求值顺序见 `net/core/dev.c:11013-11032` |
| virtio | `drivers/virtio/virtio.c:270`（probe 握手） | `feature_table`、`validate` | 笔记计数 28 个驱动文件，未复核 | 交集 `:305-309`，确认 `:204`，失败置位 `:363` |
| ethtool 参数能力 | `net/ethtool/coalesce.c:357-373`、`net/ethtool/common.c:922` | `supported_coalesce_params` 掩码 | 96 个 .c（本次 `rg -l` 复核） | e1000 示例 `drivers/net/ethernet/intel/e1000/e1000_ethtool.c:1863` |
| i2c 控制器限制 | `drivers/i2c/i2c-core-base.c:2155`（检查）、`:2238`（调用） | `struct i2c_adapter_quirks` 数据 | 52 个 .c（本次复核） | 超限返回 `-EOPNOTSUPP`，是拒绝而不是降级 |
| KVM 能力发现与启用 | `virt/kvm/kvm_main.c:5031` 等 | `KVM_CAP_*` 常量加 check/enable 两个分支 | 笔记计数 242 个 `KVM_CAP_` 定义，未复核 | `Documentation/virt/kvm/review-checklist.rst:12-19` |
| ACPI `_OSC` | `drivers/acpi/bus.c:328-405` | 调用者组装的能力掩码 | 只有 ACPI 一个子系统（有 platform、PCI、USB4 多处调用，笔记说法，未复核） | 两阶段 `:346,365,373,399` |
| TC 卸载 | `net/sched/cls_flower.c:463-505` | 驱动 `ndo_setup_tc` | 笔记计数 51 个驱动文件，未复核 | `:489`、`:502` |
| 编译期变体 | `include/linux/pgtable.h:458`（`#ifndef ptep_get`）、`arch/Kconfig:341`（`config ARCH_HAS_SET_MEMORY`） | 体系结构的能力符号 | 笔记计数 `__weak` 732 处，未复核 | 与运行时协商同构，但没有「交集」，见第 8 节 |

独立子系统数：网络、virtio、ethtool 与 i2c（同属网络与总线两族，按两个计）、KVM、ACPI，至少 5 个，满足复现门槛；其中带「交集加兜底」完整形态的只有网络，virtio 与 ACPI 有交集但没有兜底，ethtool 与 i2c 只有声明加前置拒绝。

### 最小真实示例
`net/core/dev.c:11013-11032`（中间省略的行是注释与空行，不影响顺序）：
```c
features = netdev_get_wanted_features(dev);                      // :11013 引擎：想要集合
if (dev->netdev_ops->ndo_fix_features)                           // :11015
	features = dev->netdev_ops->ndo_fix_features(dev, features); // :11016 扩展点：实现者修正
features = netdev_fix_features(dev, features);                   // :11019 引擎：依赖规则再修正
netdev_for_each_upper_dev_rcu(dev, upper, iter)                  // :11022
	features = netdev_sync_upper_features(dev, upper, features); // :11023 引擎：与上层同步
if (dev->features == features) goto sync_lower;                  // :11025 无变化不调应用扩展点
if (dev->netdev_ops->ndo_set_features)                           // :11031
	err = dev->netdev_ops->ndo_set_features(dev, features);      // :11032 扩展点：实现者应用
```
由构形决定的是整个顺序和「扩展点缺省即放行」的写法；实现者只提供 `ndo_fix_features` 和 `ndo_set_features` 两个函数（可以都不提供）。

## 5. 迁移到业务系统

### 业务元素到代码元素
| 业务文档里的元素 | 代码元素 |
|---|---|
| 一项可选功能（部分退款、分账、预授权） | 枚举 `Capability` 里的一个常量；业务名只在这里出现一次 |
| 一个渠道声明「我支持这些」 | 一个 `ChannelProfile` 对象：渠道 ID 加支持的 `Capability` 集合加数值上限（单笔限额、分账最多几方） |
| 商户或合同允许开通哪些功能 | 「想要」集合，来自商户配置 |
| 平台策略禁止哪些功能（如风控期内关闭分账） | 「允许」集合，来自平台配置 |
| 渠道不支持时平台怎么办 | 每个 `Capability` 对应一个 `Fallback` 实现（通用办法），登记在引擎里，每个能力至多一个 |
| 渠道能力有依赖（分账依赖预授权之类） | 引擎持有的依赖规则表，求交集之后统一修正 |
| 渠道升级、能力变了 | 重新求值并发出一条「能力变更」事件 |
| 单笔限额、批量上限 | 渠道声明里的数值上限；引擎在派发前统一校验，超限返回统一错误 |

### 落地草图
示意，不是定稿 API。引擎持有求交集与兜底；业务只提供声明、兜底实现和原生实现。
```java
enum Capability { PARTIAL_REFUND, SPLIT_PAYMENT, PRE_AUTH }

ChannelProfile alipay = ChannelProfile.builder("ALIPAY")
    .supports(Capability.PARTIAL_REFUND, Capability.SPLIT_PAYMENT)
    .limit(Limit.MAX_SPLIT_PARTIES, 5)
    .build();                                    // 注册后不可变

CapabilityEngine<RefundCtx> engine = CapabilityEngine.<RefundCtx>builder()
    .dependency(Capability.SPLIT_PAYMENT, Capability.PRE_AUTH)      // 引擎修正规则
    .operation(Capability.PARTIAL_REFUND,
        native_ -> ctx -> channelClient.refund(ctx),                // 原生实现，只给声明支持的渠道
        fallback -> ctx -> refundAllThenRecharge(ctx))              // 通用兜底，唯一出口
    .onChange(event -> audit.record(event))
    .build();                                    // 缺兜底、重复登记、依赖成环在这里抛出

Effective eff = engine.negotiate(alipay, merchant.wanted(), platform.allowed());
engine.execute(eff, Capability.PARTIAL_REFUND, refundCtx);   // 业务代码不判断渠道
```

### 定义构建期应检查的规则
- 每个 `Capability` 恰有一个兜底，或明确标注「无兜底，缺失则拒绝」（对应 R3、R12）。
- 渠道声明里的每个能力都有原生实现（对应 R6）；声明了数值上限的能力，必须有对应的限额校验。
- 依赖规则表无环，被依赖的能力存在（对应 R2 的依赖修正）。
- 渠道声明注册后不可变；变更只能走 `negotiate` 重新求值并发事件（R5）。
- 能力枚举里的新常量必须带「默认开或关」的标注（R10），没标注则构建失败（迁移新增）。
- 引擎启动时对每个渠道的每个能力，用同一组用例跑原生和兜底并对比结果（R13，迁移新增，属于测试而非 `build()`）。

### 典型场景
- **渠道退款差异**：A 渠道支持部分退款，B 渠道只支持整单退款。平台对 B 用「整单退款加重新收款」兜底，业务调用方只调 `PARTIAL_REFUND`，不判断渠道。
- **分账**：渠道不支持分账时，平台在结算环节自己分账；商户想开分账，但合同没开，则「想要」与「允许」的交集里没有这项，调用直接得到统一的「未开通」错误。
- **渠道升级**：渠道新增了预授权，只更新渠道声明并触发重新求值；老商户的「想要」集合里没有这项，行为不变（新能力默认关，R10）。

## 6. 与其它构形的关系
- **与 S29 的区别（最容易混）**：S06 发生在运行时，是两方对「这一次」能用哪些功能求交集，结果因双方和时刻而异，缺的功能有兜底；S29 是接口定义的静态规则（尾部追加、未知标志拒绝、保留位为零、严格度分界点），不需要商量，保证任何新老组合都能对话。判别问题：「两方是不是要先问一遍对方会什么，再决定这次怎么做」是 S06；「接口长什么样才能让老客户端永远不被破坏」是 S29。两者首尾相接：S29 的规则保证「能力查询接口」本身能演进（KVM 的 `KVM_ENABLE_CAP` 要求 `flags` 为 0，`arch/x86/kvm/x86.c:6728` 的 `if (cap->flags)`，就是 S29 规则用在 S06 的入口上）。
- **与 MyLuncher**：兜底实现可以是一条责任链；但「选哪些步骤生效」由协商结果决定，不由链的顺序决定。
- **与 statemachine**：能力变更事件可以驱动状态迁移；协商本身不是状态机。
- **与 pipeliner**：渠道能力可以作为管道节点的声明属性，引擎在建图期求交集。
- **常一起用**：S25 约束聚合（数值上限的聚合）；S20 事件通知链（能力变更通知）；S02 注册与匹配表（渠道注册）；S11 校验后原子提交（一批能力变更一起生效）。
- **容易混淆**：S12 升级阶梯（见第 1 节）；S07 中立中间表示（多渠道统一成内部表示，是数据形状的统一；S06 是功能集合的统一，常一起出现）。

## 7. 给 coding agent 的约束
**选型判据**：业务文档出现「各方支持的功能不同」「不支持时降级」「按渠道或版本开通功能」，且存在「通用办法」可兜底，选 S06。没有通用兜底、缺失就必须拒绝的，仍用 S06 但把该能力标为「无兜底」。

**硬规则**（每条可写成检查）：
1. 业务代码里不得出现按渠道 ID、版本号分支的 `if` 或 `switch`，能力判断只通过 `Effective` 对象（对应 R1；检查：对业务包做禁用模式扫描）。
2. 能力用枚举常量表示，不得用字符串或魔数（R1）。
3. 每个能力至多一个兜底实现，登记在引擎里；业务代码不得在原生实现里写降级逻辑（R3；检查：`build()` 重复登记报错）。
4. 渠道声明与「想要」「允许」集合都是不可变对象，求交集只在引擎里（R2）。
5. 声明里出现的能力必须有对应实现；数值上限必须有统一校验（R6）。
6. 未知能力名（配置里写了枚举里没有的）一律拒绝，不得忽略（R4）；已声明但已下线的能力按「兼容位」处理，可忽略并记日志，须在枚举上明确标注。
7. 能力变更必须通过引擎入口，发事件（R5）。
8. 新增能力必须标注默认开或关；会改变旧调用方结果的必须默认关（R10）。
9. 使用者显式要求「不要兜底」时，缺失返回统一错误码，不降级（R12）。
10. 「不支持」与「非法参数」使用不同的错误码（迁移新增；内核并不一致：i2c 超限返回 `-EOPNOTSUPP`，`drivers/i2c/i2c-core-base.c:2238-2239`，ethtool 对不支持的参数返回 `-EINVAL`，`net/ethtool/coalesce.c:372`，业务系统应统一选前者那种区分）。

**验收办法**：(a) 对每个渠道，用全部能力的笔直调用测试，断言不出现渠道分支；(b) 对每个有兜底的能力，原生与兜底跑同一组用例，结果一致；(c) 渠道声明改变后，旧商户的行为不变（回归测试）；(d) 配置里写未知能力名，启动即失败。

**通用规矩**：除了上面的硬规则，还要守每张卡都适用的两条，见 [通用规矩](common-rules.md)：G1 缺省从严，放宽要显式写；G2 撞名、缺项、写了不生效，都当场报错。本卡已有对应规则的以本卡为准。

## 8. 遗留问题
- **z18 18.9 不是本构形的实例**：io_uring 的逐级降级（非阻塞、poll、io-wq）是执行失败后换手段，没有能力声明，更接近 S12 升级阶梯，本卡不用它作实例。
- **「交集」只在 virtio 和 ACPI 里是严格的集合交集**：网络特性的求值是「想要集合经过两次修正」，使用者的请求只在注册和 SET 路径上与 `hw_features` 做按位与（`net/ethtool/features.c:261-262`），不是三方对称的交集。本卡的「三方求交」是抽象，实现时需要明确哪一方是「想要」，哪一方是「允许」。
- **virtio 的老设备跳过确认步骤**：没有 `VIRTIO_F_VERSION_1` 的设备不走 `FEATURES_OK` 回读（`drivers/virtio/virtio.c:224-225`），笔记没提到；这说明握手步骤本身也有版本分叉。
- **virtio 有实现者修正扩展点 `validate`**：`drivers/virtio/virtio.c:327-340`，笔记扩展点表里列了但没在骨架里描述；改了特性位会再次写回。
- **FAILED 是粘性位**：笔记说法，未读代码核实。
- **编译期变体（z20 20.1）**：只有「能力声明加默认回退」，没有交集与通知，且发生在构建期。放在旋钮里作对照，不作为运行时实例。数字 `__weak` 732 处等为笔记计数，未复核。
- **兜底语义一致性（R13）**：内核里没找到机器检查，笔记 04.13 的「软件路径为基准」只回源核对了 `net/sched/cls_flower.c:489,502`。
- **示例代码**：第 4 节的 C 片段为排版合并了换行并加了行内注释，行号逐行对应源码，语句本身与源码一致。
- **`dflt_features_check` 的行号**：原卡只写「一带」、行号不精确，核对为定义在 `net/core/dev.c:3765`（`dflt_features_check`），`:3871` 是调用处，已改。
- **独立核对（2026-12-14）**：引用共 123 条（核对完成时的 `--summary` 计数）；改写为完整路径约 24 条；行号修正 3 条；说法按源码改写 4 条；删除证据 0 条；补标识符约 22 条；计数抽查 4 个、修正 0 个（`rg -l '\.ndo_fix_features'`、`'\.ndo_set_features'`、`supported_coalesce_params`、`i2c_adapter_quirks`，在源码根下 `--glob '*.c'`，分别为 65、105、96、52，与卡一致；`__weak` 实测 718 对 732，在 5% 内，仍属笔记计数）。改写的说法：R2「唯一写入点」不成立，`dev->features` 在该函数内有 4 处赋值（`net/core/dev.c:11066,11076,11085,11092`）；R4 的 `net/ethtool/features.c:255-258` 是掩码运算而非拒绝，拒绝（`NETIF_F_ETHTOOL_BITS` 之外）在 `net/ethtool/features.c:250-253`，且不在 `hw_features` 内的位是被静默掩掉；R3 的两个调用点之一 `net/core/dev.c:4089` 在列表函数内；R6 的 virtio 检查是 `BUG()` 而非 WARN。`dflt_features_check` 真实位置 `net/core/dev.c:3765`。未能核实：R13、FAILED 粘性位（笔记说法）；virtio 28 个驱动、KVM 242 个 `KVM_CAP_`、TC 51 个驱动仍为笔记计数。
