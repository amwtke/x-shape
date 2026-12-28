# S05 例外表（Quirk Table）

> **一句话**：特殊对象的特殊处理写成数据，「匹配键 → 行为标志位或修正回调」集中在一张表（或按阶段分成一组表）里，主流程只测试具名的行为标志，不出现「如果是某厂商某型号」的分支。
> **属于**：[X03 表驱动](X03-table-driven.md)｜**填补的空白**：无（与 S23 规则表邻近但不同，见第 1、6 节）｜**证据**：6 个独立子系统（USB、PCI、MMC、HID、arm64 CPU 勘误、x86 CPU 漏洞表，另有 DMI、spi-nor），置信度 高
> **来源笔记**：z12 12.3；z12 12.4；z12 问题 1；z12 种子之外的发现（第 5 条）；z20 20.4；z20 种子之外的发现（第 2 条）；z21 21.17；z08 概览表（08.12 一行，正文无详述）；z01 01.2

<!-- figure:begin -->
<img src="figures/S05-quirk-table.svg" alt="S05 例外表" width="440">

**读图**：粗线是所有对象都走的通用路径。上面那一小排是例外表：只有被表点名的那个对象（橙色）绕出去走一段特殊处理再并回来，其余对象不受影响，通用路径里也不出现对它的判断。
<!-- figure:end -->

## 1. 什么时候用
- 业务文档里出现「某某客户的计费口径与标准不同」「合作方 A 的接口有已知问题，需要绕过」「这个特性只对某几个租户开」这类句子，而且这些例外是**对象身份已知、绑定时就能确定**的。
- 例外清单会持续增长：每发现一个新的问题对象就加一行，而主流程代码不应随之变长。
- 例外可以归结为有限几种「行为开关」（例如：跳过签名校验、延迟重试、按月结而非按日结），多个对象共享同一种开关。
- 业务希望能回答「现在到底有哪些特例、各自为什么存在」，一张表就是答案。
- 有的例外需要在运行中临时加或临时关（紧急绕过），但默认值仍是版本化的静态表。

**不适用 / 容易混淆**
- 「遇到什么情况就做什么」——每个事件来到时都要重新求值、结果是动作或通过/拒绝的裁决——这是 **S23 规则表**。区别一句话：S05 的表描述「**某个具体对象有什么特殊之处**」，对象绑定（或建档）时查一次，结果是写进对象的静态标志位；S23 的表描述「**遇到什么情况做什么**」，每个事件到来都求值，结果是动作和裁决。判别法：条件里出现订单金额、当前时间、请求计数这类**随事件变化的量**，用 S23；条件只含对象的出厂标识（客户编号、渠道编码、版本号区间），用 S05。
- 「按类型分别处理」「新增一种不改旧代码」，且每种类型有完整的独立实现：用 S02 注册与匹配表，不是例外。
- 「旧名换新名」的对照表不是例外表，归 S29：它的行不改变任何对象的行为，只换名字。
- 例外多到成了主流：若超过一半的对象都有特例，应当改为一个正式的变体维度（S02、S28），而不是继续塞例外表。

## 2. 构形
### 框架这边：固定的流程（业务代码不能改）
1. 定义**标志集**：一组按行为命名的位（USB 有 19 个，`include/linux/usb/quirks.h:12-82`，从 `USB_QUIRK_STRING_FETCH_255` 到 `USB_QUIRK_FORCE_ONE_CONFIG`）。
2. 定义**例外表**：const 数组，每行一个键加一个动作；表尾用哨兵终止（USB 以 `match_flags == 0` 终止，`drivers/usb/core/quirks.c:716`；MMC 以 `vendor_fixup == NULL` 终止，`drivers/mmc/core/quirks.h:234`）。
3. **绑定点**：对象被发现或建档的那一刻，引擎调用唯一的查表函数（USB 是 `usb_detect_quirks`，`drivers/usb/core/quirks.c:753`，由 `drivers/usb/core/hub.c:5204` 调用）。
4. 查表函数遍历表，逐行比较键；命中的行按**固定的合并规则**累加（USB：`usb_detect_static_quirks` 里 `quirks |=` 位或，`drivers/usb/core/quirks.c:711-726`；MMC、PCI：命中的回调逐个执行；HID：`hid_exists_dquirk` 命中则取动态表结果、否则才取 `hid_gets_squirk` 的静态表结果，`drivers/hid/hid-quirks.c:1354-1358`）。
5. 结果写进对象自己的字段（`udev->quirks`、`hdev->quirks`），此后主流程只读这个字段。
6. 可选：运行时覆盖入口（启动参数、模块参数），合并语义同样由引擎规定一次。

### 业务这边：要填的扩展点
| 扩展点 | 含义 | 必填 | 缺省时引擎怎么做 | 调用时机与上下文 |
|---|---|---|---|---|
| 标志定义 | 一个具名行为位 | 是 | 无（没有标志就没有例外） | 编译期；命名按行为 |
| 表行：键 | 厂商+型号、区间、通配 | 是 | — | 绑定时比较 |
| 表行：动作 | 标志位，或 `(回调, data)` | 是 | 不命中则对象保持默认行为 | 绑定时执行或累加 |
| 表行：生效期（可选） | 起、止时刻，含起不含止，可以只给一头 | 否 | 一直生效 | `resolve` 时比较，不在期内的行不算命中 |
| 表行：来源说明 | 注释：谁、为什么、如何复现 | 约定必填 | 无 | 评审时 |
| 阶段（仅回调型） | 回调在生命周期哪一点运行 | 回调型必填 | — | 引擎按阶段遍历对应表 |
| 晚到兼容声明（可选） | 对象在表锁定之后才出现时是否允许冲突 | 否 | 按引擎默认（arm64 默认拒绝启动） | 晚到对象绑定时 |

### 设计旋钮
- **键的形态**：USB 单值 vid+pid（`usb_quirk_list`，`drivers/usb/core/quirks.c:193`）；MMC 多字段加区间和通配（`drivers/mmc/core/card.h:49-74` 的 `mmc_fixup`：厂商、oemid、名称、修订区间、年月、cis、ext_csd 版本、of_compatible）；PCI vendor/device/class 加 `PCI_ANY_ID` 通配（`include/linux/pci.h:2329-2338` 的 `struct pci_fixup`）；arm64 型号加修订区间（`ERRATA_MIDR_RANGE`，`arch/arm64/kernel/cpu_errata.c:213`）；DMI 是字符串匹配数组。
- **动作形态**：纯标志位（USB、HID）；纯回调（PCI）；回调包装标志位（MMC 的 `vendor_fixup(card, data)`）；标志位加启用回调（arm64 `cpu_enable`，`arch/arm64/include/asm/cpufeature.h:352-372`）。
- **单表还是分阶段表**：USB 另有接口级表（`usb_interface_quirk_list`，`drivers/usb/core/quirks.c:613`，在 `usb_detect_interface_quirks` 里查，`:781`）；MMC 有 5 张表对应 5 个调用点（`drivers/mmc/core/block.c:3272`、`drivers/mmc/core/mmc.c:411`、`drivers/mmc/core/sd.c:1498`、`drivers/mmc/core/sdio.c:727,844`，都是 `mmc_fixup_device` 调用）；PCI 把阶段做成 8 个 `enum pci_fixup_pass` 取值、各对应一个链接段（`include/linux/pci.h:2341-2349`）。
- **能否运行时追加**：USB 有 `quirks=` 模块参数（`quirks_param_set`，`drivers/usb/core/quirks.c:26-28,163-173`）；HID 有 `hid_modify_dquirk`（`drivers/hid/hid-quirks.c:1160`）；MMC、PCI 的表是纯静态。
- **多行命中时怎么合并**：位或（USB 静态）、逐个执行（MMC、PCI）、动态整体替换静态（HID）、**异或翻转**（USB 动态覆盖：`udev->quirks ^= usb_detect_dynamic_quirks(udev)`，`drivers/usb/core/quirks.c:765`，意味着运行时参数可以关掉静态表里已有的位，也可能误把它打开）。落地时必须选一种并写进引擎。
- **分层来源**：spi-nor 把参数来源排成固定优先级链：默认参数、厂商与型号的 `default_init`、SFDP 自描述（含 `post_sfdp` 修正）、`late_init`（顺序见 `spi_nor_init_params` 的文档注释，`drivers/mtd/spi-nor/core.c:3081-3115`）；`default_init` 与 `late_init` 每层都是「先厂商后型号」（`spi_nor_manufacturer_init_params`，`drivers/mtd/spi-nor/core.c:2794-2801`；`spi_nor_late_init_params`，`drivers/mtd/spi-nor/core.c:2944-2960`），结构见 `struct spi_nor_fixups`（`drivers/mtd/spi-nor/core.h:428-437`）。注意 `default_init` 只在无 SFDP 的旧路径 `spi_nor_init_params_deprecated` 里被调用（`drivers/mtd/spi-nor/core.c:3016-3020`）。这是 S05 的变体：例外不只是标志，而是对一组参数的分层修正。

**几个数之间要算得拢**。带生效期的行，绑定结果能存多久要跟着起止时刻走：
- `绑定结果的失效时刻 ≤ 和这个键匹配的行里，下一个起止时刻`（绑定之后最早的那个起或止，还没生效的行也算），到点重新装载，再走一次绑定点。对象长期存活又做不到重绑的，改用 S23。反例：某行 12-31 到期，客户 12-30 建档，解析结果缓存 7 天，到 01-06 特性还开着；同一时间新建档的对象已经是关的。

## 3. 唯一写法规则
| 编号 | 规则 | 内核证据 | 内核里谁来检查 |
|---|---|---|---|
| R1 | 标志按**行为**命名，不按对象命名 | `USB_QUIRK_DELAY_INIT`、`USB_QUIRK_NO_LPM`、`USB_QUIRK_HUB_SLOW_RESET`（`include/linux/usb/quirks.h:32,52,70`） | 仅约定。违例：`hid_lookup_quirk` 里直接写了 NCR、Jabra 的厂商分支（`drivers/hid/hid-quirks.c:1327-1348`），没有进表 |
| R2 | 主流程只测标志，不比较厂商或型号 | `udev->quirks & USB_QUIRK_RESET_RESUME`（`drivers/usb/core/driver.c:1297`）、`& USB_QUIRK_DELAY_INIT`（`drivers/usb/core/config.c:983`、`drivers/usb/core/hub.c:5504`） | 仅约定 |
| R3 | 表是 const 数据，不在运行中被改写 | `static const struct usb_device_id usb_quirk_list[]`（`drivers/usb/core/quirks.c:193`）；`mmc_fixup_device(card, const struct mmc_fixup *table)`（`drivers/mmc/core/quirks.h:228-229`） | 类型（const）。运行时覆盖单独放在另一份可变结构里（USB 的 `quirk_list`，HID 的动态表），不改 const 表 |
| R4 | 每行带来源说明：设备、症状、出处 | `drivers/usb/storage/unusual_devs.h:19-30` 要求提交者附设备信息；`usb_quirk_list` 每行上方有设备名注释（`drivers/usb/core/quirks.c:194-208`） | 仅约定（评审） |
| R5 | 表按键排序，键不重复 | `drivers/usb/storage/unusual_devs.h:19-22` 要求按 VendorID、ProductID 排序 | 仅约定；z12 记录「表是否有序无机器检查（未找到）」。arm64 能力表是例外：重复编号启动时 `WARN`（`arch/arm64/kernel/cpufeature.c:1091-1094`，`Duplicate entry for capability`） |
| R6 | 多行命中的合并规则由查表函数规定一次，业务不得在别处重新合并 | USB `usb_detect_static_quirks` 位或（`drivers/usb/core/quirks.c:711-726`），HID `hid_exists_dquirk` 命中则不取静态结果（`drivers/hid/hid-quirks.c:1354-1358`） | 仅约定；单点实现靠代码结构 |
| R7 | 回调型修正只在声明的阶段运行 | `pci_fixup_device` 的 switch 按阶段取段（`drivers/pci/quirks.c:211-261`）；`final` 阶段有闸门 `pci_apply_fixup_final_quirks`（`:209,227`） | 链接段按阶段分开，宏名带阶段；写错阶段无静态检查 |
| R8 | 运行时覆盖只走一个入口 | USB 只有 `quirks_param_set`（`drivers/usb/core/quirks.c:28`）；HID 只有 `hid_modify_dquirk`（`drivers/hid/hid-quirks.c:1160`） | 仅约定；入口内部有互斥锁（`quirk_mutex`，`dquirks_lock`） |
| R9 | 慢回调要可观测 | PCI 钩子耗时超过 10000（约微秒，纳秒值右移 10 位）或开了 `initcall_debug` 时打印（`fixup_debug_report`，`drivers/pci/quirks.c:155-165`） | 运行期告警 |
| R10 | 晚到对象与已锁定状态的冲突要显式声明 | `ARM64_CPUCAP_OPTIONAL_FOR_LATE_CPU`、`ARM64_CPUCAP_PERMITTED_FOR_LATE_CPU`、`ARM64_CPUCAP_PANIC_ON_CONFLICT`（`arch/arm64/include/asm/cpufeature.h:273-277`，矩阵说明 `:224-242`） | 冲突时 `cpu_die_early` 拒绝该 CPU，或 `cpucap_panic_on_conflict` 时 `cpu_panic_kernel`（`arch/arm64/kernel/cpufeature.c:3661-3669`） |
| R11 | **迁移新增**：表在启动期检查键重复、标志名未登记、回调阶段非法 | 内核无对应物（见 R5） | 业务里在 `build()` 时抛出 |
| R12 | **迁移新增**：运行时覆盖必须明确是「替换」「并入」还是「翻转」，不允许异或式合并 | 内核 USB 用异或（`drivers/usb/core/quirks.c:765`），是反例 | 业务里在 builder 上显式选择 |

## 4. 内核实例
<!-- example:begin -->
源码走读（框架的固定流程、一个实现者写了什么、写错了谁来拦；代码逐字摘录并经脚本核对）：[examples/S05-quirk-table.md](examples/S05-quirk-table.md)
<!-- example:end -->

| 子系统 | 引擎在哪 | 扩展点是什么 | 规模 | 证据 |
|---|---|---|---|---|
| USB 核心 | `usb_detect_quirks`（`drivers/usb/core/quirks.c:753`） | `usb_quirk_list[]` 行：`USB_DEVICE(vid,pid)` 加 `.driver_info = USB_QUIRK_*` | 140 行（已复核，`:193-611`）；19 个标志 | 另有接口表 `:613`、AMD 专表 `:621`、运行时参数 `:26-173` |
| PCI | `pci_fixup_device` / `pci_do_fixups`（`drivers/pci/quirks.c:168-261`） | `DECLARE_PCI_FIXUP_<阶段>(vendor, device, hook)`（`include/linux/pci.h:2398-2449`） | 1112 次 `DECLARE_PCI_FIXUP_*(` 出现、68 个文件（已复核，口径：在源码根下 `rg -c "DECLARE_PCI_FIXUP_[A-Z_]*\("`，含 `include/linux/pci.h` 里 40 处宏定义，不含则为 1072 次、67 个文件）；`drivers/pci/quirks.c` 内 699 处；8 阶段 | `pci_fixup_device` 调用点 `drivers/pci/probe.c:2084`、`drivers/pci/probe.c:2747`、`drivers/pci/pci.c:2003`、`drivers/pci/bus.c:354`、`drivers/pci/pci-driver.c:583,680,694,995` |
| MMC | `mmc_fixup_device`（`drivers/mmc/core/quirks.h:228-267`） | `struct mmc_fixup` 行（`drivers/mmc/core/card.h:49-74`），`vendor_fixup` 回调 | 36 条（笔记计数，未复核）；5 张表 | 5 个调用点，见第 2 节 |
| HID | `hid_lookup_quirk`（`drivers/hid/hid-quirks.c:1327`） | `hid_quirks[]`（`:27`）行加 `HID_QUIRK_*` 位 | 约 190 行（笔记粗计，未复核） | 调用点 `drivers/hid/hid-core.c:2772,2914`（`hdev->quirks = hid_lookup_quirk(hdev)`）；运行时 `hid_modify_dquirk`（`drivers/hid/hid-quirks.c:1160`） |
| arm64 CPU | `update_cpu_capabilities`（`arch/arm64/kernel/cpufeature.c:3494`）、`init_cpucap_indirect_list_from_array`（`:1085`） | `arm64_errata[]`（`arch/arm64/kernel/cpu_errata.c:593`）行：`ERRATA_MIDR_RANGE(...)` 加 `.capability`、可选 `.cpu_enable` | `.capability =` 共 123 行（errata 42，features 81，已复核） | 整行被 `#ifdef CONFIG_ARM64_ERRATUM_*` 包住（`arch/arm64/kernel/cpu_errata.c:594-610`） |
| x86 CPU | `x86_match_cpu`（`arch/x86/kernel/cpu/match.c:64`）、`cpu_matches`（`arch/x86/kernel/cpu/common.c:1349-1354`） | `X86_MATCH_*` 行加 `driver_data` 位掩码（`cpu_vuln_whitelist`/`blacklist`） | `X86_MATCH_` 749 次（笔记写 723，以本次复核为准）；`x86_match_cpu(` 95 次、80 文件 | 使用点 `arch/x86/kernel/cpu/common.c:1388,1411,1464`（`cpu_matches(cpu_vuln_...)` 调用） |
| spi-nor | `spi_nor_init_params`（`drivers/mtd/spi-nor/core.c:3117-3139`） | `struct spi_nor_fixups`（`drivers/mtd/spi-nor/core.h:428-437`），挂在厂商与型号上 | 29 个 fixups 实例（笔记计数，未复核） | 分层覆盖变体 |
| DMI、HCI | `dmi_check_system`；`hci_test_quirk`（`net/bluetooth/hci_sync.c:3689`） | DMI：`matches[4]` 字符串加 callback；HCI：驱动 setup 时在设备对象上置 `HCI_QUIRK_*`，无表 | `DMI_MATCH(` 4105 处（已复核）；HCI 的 62 处/9 文件为笔记计数 | HCI 是「没有表只有标志」的退化形态，不计入复现门槛 |

独立子系统数：USB、PCI、MMC、HID、arm64、x86 各自独立演化，超过 3 个，复现性达标。

### 最小真实示例
```c
// drivers/usb/core/quirks.c:716-725  查表函数：遍历、匹配、位或累加
for (; id->match_flags; id++) {
	if (!usb_match_device(udev, id))
		continue;

	if ((id->match_flags & USB_DEVICE_ID_MATCH_INT_INFO) &&
	    !usb_match_any_interface(udev, id))
		continue;

	quirks |= (u32)(id->driver_info);
}
```
由构形决定的行：哨兵终止（716）、键匹配（717-722）、合并规则（724 位或）。表行本身（如 `drivers/usb/core/quirks.c:195` 的 `{ USB_DEVICE(0x0204, 0x6025), .driver_info = USB_QUIRK_RESET_RESUME }`）才是业务填的部分。

## 5. 迁移到业务系统
### 业务元素到代码元素
| 业务文档里的元素 | 代码元素 |
|---|---|
| 「某客户的计费口径特殊」 | 枚举常量 `BillingQuirk.MONTHLY_SETTLEMENT`（行为名），表里一行把客户键映射到该常量 |
| 「合作方 A 的接口已知有问题：回调会重复」 | 枚举常量 `PartnerQuirk.DEDUP_CALLBACK`，键是合作方编码加接口版本区间 |
| 「只对灰度租户开某特性」 | 枚举常量，键是租户编号；表行带生效期与负责人 |
| 「例外清单」 | 一张 const 例外表（不可变定义对象），每行带来源说明字段（工单号、合同条款） |
| 「某例外只在开户时执行一次的修正动作」 | 回调型行，声明阶段 `ON_ONBOARD`，由引擎在该阶段调用 |

### 落地草图
以下为示意，不是定稿 API。
```java
enum BillingQuirk { MONTHLY_SETTLEMENT, TAX_INCLUSIVE_PRICE, NO_ROUNDING }

QuirkTable<CustomerKey, BillingQuirk> table =
    QuirkTable.<CustomerKey, BillingQuirk>builder("billing")
        .merge(Merge.UNION)                    // 多行命中：并集，引擎规定一次
        .row(CustomerKey.id("C1001"), BillingQuirk.MONTHLY_SETTLEMENT)
            .source("合同附件3；工单 BIL-88").since("2024-03")
        .row(CustomerKey.region("EU"), BillingQuirk.TAX_INCLUSIVE_PRICE)
            .source("税务合规 FIN-12")
        .override(Override.REPLACE)            // 运行时覆盖：整体替换，不做翻转
        .build();                              // 重复键、未知标志、缺来源在此抛出

// 绑定点：客户建档时解析一次，存进 Context
BillingContext ctx = BillingContext.of(customer, table.resolve(customer.key()));

// 主流程：只测标志，不出现客户编号
if (ctx.quirks().has(BillingQuirk.MONTHLY_SETTLEMENT)) { settleMonthly(ctx); }
else { settleDaily(ctx); }
```

### 定义构建期应检查的规则
- 键重复（同键同标志集重复登记，或同键冲突）：对应 R5、R11。
- 标志名必须登记在枚举里，且名字不含客户或合作方名：R1（可用命名白名单检查）。
- 每行必须有 `source`：R4。
- 回调型行必须声明阶段，阶段必须属于引擎枚举：R7。
- 覆盖语义必须显式选择：R12。
- 表对象构建后不可变：R3。
- 区间和生效期两头都给时要 `起 < 止`：写反的行永远不命中。

### 典型场景
- 某大客户合同约定按月结算而非按日：表里一行，主流程测 `MONTHLY_SETTLEMENT`。
- 合作方支付通道已知会重复回调：一行 `DEDUP_CALLBACK`，键含接口版本区间，对方修复后只改该行的上界。业务里的区间建议含起不含止：上界直接填第一个修好的版本，不用去查修好之前最后一个版本号是多少。内核不是这样，`mmc_fixup` 的 `rev_start`、`rev_end` 两头都含（`drivers/mmc/core/quirks.h:254`）；半开是迁移新增。
- 按租户开关的特性：一行一个租户，带生效期；到期后行不删，改成历史说明，以便回答「当时为什么」。

## 6. 与其它构形的关系
- **与 S23 规则表（最易混淆）**：S05 的表描述「某个具体对象有什么特殊之处」，对象绑定时查一次，结果是写进对象的静态标志位，之后主流程读标志；S23 的表描述「遇到什么情况做什么」，每个事件到来都对规则求值，结果是动作和裁决，整表由引擎持有求值顺序并可原子替换。区分办法：（1）条件里有没有随事件变化的量；（2）结果是「对象的属性」还是「这一次事件的裁决」；（3）求值次数是「每对象一次」还是「每事件一次」。内核里两者的边界例子：USB `usb_detect_quirks` 属 S05；nf_tables 的 `nft_do_chain` 属 S23。arm64 能力表也是 S05：每个 CPU 的勘误在启动期匹配一次，结果是系统级标志。
- **与 S29 可扩展接口契约**：改名表（旧名到新名）归 S29。表的写法借本卡的 R3（只读数据）、R4（每行带来源说明）、R5（键不重复）。
- **与 S02 注册与匹配表**：S02 的匹配结果是「选哪个完整实现」；S05 的匹配结果是「在同一实现上打补丁式的开关」。
- **与 S06 能力协商**：S06 是实现者主动声明能力；S05 是旁观者替对象声明缺陷。晚到成员兼容性矩阵（R10）与 S06 相邻。
- **与 S04 认领链**：S04 首个认领者胜出；S05 默认是所有命中行合并。
- **常一起用**：S28 声明式字段表（给例外表的键和值做校验）；S30 单一事实源（标志枚举展开成文档和表头）；S22 钩子点（回调型例外常挂在钩子点上）。
- 与三个仓库：MyLuncher 的责任链里不应出现客户分支，应把客户分支转成标志，处理器只测标志；statemachine 的 Guard 可只读标志；pipeliner 的 Gate 条件同理。

## 7. 给 coding agent 的约束
**选型判据**
- 业务文档的例外按对象身份描述，且主流程在绑定后只需「是否」类判断：选 S05。
- 例外条件含金额、次数、时间窗口等事件量：不是 S05，改选 S23。
- 例外要整套替换实现：不是 S05，改选 S02。

**硬规则（每条可检查）**
1. 主流程（引擎、处理器、服务方法）中不得出现对客户、合作方、租户具体标识的比较或枚举 switch；检查：在表定义类之外搜索这些键常量，命中即违例。
2. 标志枚举名字不得含客户或合作方名；检查：命名白名单或正则。
3. 例外只能通过 `QuirkTable.builder()` 增加；检查：表类型无公开可变方法。
4. 每行必须有 `source`；`build()` 时校验。
5. 同键重复在 `build()` 时抛出。
6. 绑定点只有一个：`table.resolve(key)`；检查：全仓库只在建档或装载处调用。键匹配到带生效期的行（包括还没生效的），缓存或落库解析结果时，失效时刻不得晚于下一个起止时刻。
7. 运行时覆盖必须声明 `Override` 语义，禁止异或式翻转。
8. 回调型行必须声明阶段，阶段不得自造字符串。

**验收办法**
- 表驱动测试：对每一行造一个对象，断言解析结果含且仅含该行的标志。
- 去掉某行后，对应主流程行为回到默认，且无其它测试改变。
- 静态扫描：主流程源码里没有表中任何键的字面量。
- 重复键、缺来源、未知标志三类坏表各一个用例，断言 `build()` 抛出。
- 一行 12-31 零点到期，12-30 建档并缓存（缓存时长设 7 天）；把时钟拨到 01-01，再取这个对象，断言标志已经没了。反过来，一行 01-01 零点才生效，同样 12-30 建档缓存，拨到 01-01 再取，断言标志已经有了。区间或生效期起等于止的坏表，断言 `build()` 抛出。

**通用规矩**：除了上面的硬规则，还要守每张卡都适用的两条，见 [通用规矩](common-rules.md)：G1 缺省从严，放宽要显式写；G2 撞名、缺项、写了不生效，都当场报错。本卡已有对应规则的以本卡为准。

## 8. 遗留问题
- **以源码为准纠正的点**：（1）USB 动态覆盖是异或翻转（`drivers/usb/core/quirks.c:765`），不是「覆盖」；（2）HID 的 `hid_lookup_quirk` 里仍有写死的 NCR、Jabra 厂商分支（`drivers/hid/hid-quirks.c:1327-1348`），是 R1 的违例；（3）`X86_MATCH_` 实测 749 次，笔记为 723；（4）z08 概览表 08.12（SCSI、NVMe、libata 的 quirk 表）正文没有对应小节，本卡未使用其细节，SCSI 的「第一条匹配生效」未回源验证。
- MMC 的 36 条、HID 的约 190 条、spi-nor 的 29 个 fixups、HCI 的 62 处、`dmi_check_system(` 的 215 处均为笔记计数，未复核。
- 表排序和键重复在内核里没有机器检查（z12 称未找到，本次也只在 arm64 能力表看到重复告警），R5 的强制偏弱；R11 是迁移新增。
- 「同阶段内钩子顺序由链接顺序决定」未找到保证条款，业务里应显式规定合并顺序。
- DMI 与 HCI 只作旁证，未读 `dmi_check_system` 实现。
- **独立核对改写记录**：（1）spi-nor 原写「每层调用都是先厂商后型号」并引 `drivers/mtd/spi-nor/core.c:2522-2531`，该处实为 `post_bfpt` 钩子调用，不是整条链；已改引 `drivers/mtd/spi-nor/core.c:3081-3115` 的优先级说明、`:2794-2801`（`spi_nor_manufacturer_init_params`）、`:2944-2960`（`spi_nor_late_init_params`）；并补记 `default_init` 只在无 SFDP 的旧路径里调用，该路径是 `spi_nor_init_params_deprecated`（`drivers/mtd/spi-nor/core.c:3016-3020`）。（2）PCI「8 个链接段」原引 `include/linux/pci.h:2341-2349`，该处是 8 个 `enum pci_fixup_pass` 取值，已改为「8 个阶段取值、各对应一个链接段」。（3）R9 原写「超过 10000 微秒打印」，源码还有 `initcall_debug` 无条件打印，且单位是纳秒右移 10 位（`drivers/pci/quirks.c:155-165`），已改。（4）`init_cpucap_indirect_list_from_array` 实际定义在 `arch/arm64/kernel/cpufeature.c:1085`，原 `:1082` 是 `arm64_features` 前置声明。（5）PCI 宏计数 1112 含 `include/linux/pci.h` 里 40 处宏定义，已注明口径。
**独立核对（2026-12-14）**：引用共 100 条；改写为完整路径 33 条；行号修正 1 条；说法按源码改写 3 条；删除证据 0 条；补标识符 10 条；计数抽查 6 个、修正 2 个（PCI 口径说明、`quirks.c` 697 改 699）。未能核实：MMC 36 条、HID 约 190 行、spi-nor 29 个 fixups、HCI 62 处与 `dmi_check_system(` 215 处仍为笔记计数；SCSI 的「第一条匹配生效」；另有 4 条 NOID 引用（USB 静态合并、HID 动态替换静态、`unusual_devs.h` 排序要求）经人工读源码确认支持原说法。
- **2026-12-27 补了和 S29 的分界**（第 1、6 节）：这一条是归类口径，没有新增内核证据。
- **2026-12-28 补了参数之间的约束**：原来写了行可以带生效期，但结果绑定后存多久没说（某行 12-31 到期，12-30 建档缓存 7 天，到 01-06 还开着）。加了 `绑定结果的失效时刻 ≤ 下一个起止时刻` 和 `起 < 止`，区间定为含起不含止；同步改了扩展点表（新增生效期一行）、第 2 节、第 5 节典型场景与构建检查、硬规则 6、验收办法。这些都是迁移新增：内核例外表没有生效期；内核查表时 `rev_start`、`rev_end` 两头都含（`drivers/mmc/core/quirks.h:254`）。扫描报告里「区间键只能查出完全相同、查不出重叠」一处没改：多行命中本来就按规定合并。独立核对（另一位重算了式子和反例）：查出 3 处，其中 1 处是错，已改。
