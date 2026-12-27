<!-- 由 tools/build_skill.py 从 shapes/S30-single-source.md 生成，不要手改。原文：https://github.com/amwtke/x-shape/blob/master/shapes/S30-single-source.md -->

# S30 单一事实源（Single Source of Truth）

> **一句话**：一份清单（钩子、状态、类型、操作、事件、字段）只写一次，形式可以是宏清单、规格文件或一张表；枚举、名字字符串、分发表、校验、空桩、文档、对外绑定、测试都由预处理器、构建期脚本或链接器从它展开，新增一项等于加一行。
> **属于**：[X03 表驱动](X03-table-driven.md)｜**填补的空白**：无（本构形不对应七项空白，对应「同一份清单多处不一致」这一类缺陷）｜**证据**：8 个以上独立子系统（LSM、BPF、tracepoint、KVM x86、USB TCPM、nl80211、netlink YNL、系统调用表、atomic、链接段注册表、PCI、模块设备表、ASoC），置信度 高（生成物防手改一项除外，见第 8 节）
> **来源笔记**：z09 09.1、09.6、09.9；z20 20.3、20.5、「种子之外的发现」；z12 12.4、12.5；z21 21.18；z04 04.12、「1. YNL」；z13 13.1、13.2、13.4、13.9、13.12、13.14；z06 06.1；z10 10.7；z11 11.14；z05 05.14；z14 14.15、「4. ForEachMacros」

## 1. 什么时候用
- 业务文档里有一份「状态码表」「错误码表」「单据类型表」，而代码、数据库字典表、接口文档、前端下拉框各有一份，已经出现过不一致。
- 业务文档说「新增一种单据类型，要在这些地方都加上」，后面跟着一长串清单，漏一处就出线上问题。
- 业务文档要求「对外文档、SDK、校验规则必须和实际行为一致」，希望改一处全部跟着变。
- 业务文档里的清单有「对外编号」，一旦发布就不能改、不能复用，只能追加。
- 评审时反复出现同一类意见：「你加了枚举，为什么没加到映射表里」「文案表漏了新状态」。
- 不适用：清单只在一处使用，没有第二个展开点，那只是一个枚举，不是构形。
- **与 S28 的区别（最易混淆）**：S30 讲「任何一份清单怎样只写一次、其余全部由它展开」，行可以是任何东西，主角是展开和覆盖：每个消费者都必须处理每一项。S28 讲「一个接口的各个字段怎样声明和校验」，行是字段，主角是引擎按行解析、校验、报错。判别问题：问题是「同一份清单在好几处各写一遍」，用 S30；问题是「一个接口的入参怎么声明类型、范围、怎么报错」，用 S28。S28 的字段表常常就是 S30 的一个事实源：从这张表展开出键枚举、对外文档、导出和前端表单。
- 与 S24 的区别：S24 的操作表是一张由分发器消费的表，S30 关心这张表的名字、编号、文档怎样不再重复写；S24 的表可以是 S30 的事实源。
- 与 S02、S01 的区别：它们讲「实现者怎样登记」，S30 讲「清单本身怎样只写一次」；S02 的匹配表（如模块设备表）在内核里同时被 S30 用来生成用户态的自动加载别名。

## 2. 构形
### 框架这边：固定的流程（业务代码不能改）
综合 `include/linux/lsm_hook_defs.h`、`include/linux/bpf_types.h`、`arch/x86/include/asm/kvm-x86-ops.h`、`tools/net/ynl/ynl-regen.sh`、`Kbuild:57-84`（`check_sha1`、`prepare`）：
1. 清单文件只含条目，本身不做任何事。LSM 的清单是 273 行 `LSM_HOOK(返回类型, 默认值, 名字, 参数...)`（`include/linux/lsm_hook_defs.h`，按行首计数已复核）。
2. 每个消费者在自己的位置先定义「一项怎样展开」，再引入清单，用完撤销定义。LSM 的 9 处引入（全树对 `lsm_hook_defs.h` 的 `#include` 只有这 9 行）分别生成：函数指针联合体 `union security_list_options`（`include/linux/lsm_hooks.h:38-41`）、按钩子分组的静态调用表结构 `struct lsm_static_calls_table`（`include/linux/lsm_hooks.h:67-72`）、静态调用与 static key 的定义 `DEFINE_LSM_STATIC_CALL`（`security/security.c:118-124`）、静态调用表的初始化 `INIT_LSM_STATIC_CALL`（`security/security.c:138-150`）、默认值常量 `LSM_RET_DEFAULT`（`security/security.c:422-430`）、BPF 函数原型 `bpf_lsm_##NAME`（`include/linux/bpf_lsm.h:17-20`）、BPF 空桩 `__weak noinline`（`kernel/bpf/bpf_lsm.c:24-31`）、BPF 的 BTF 钩子集合 `BTF_SET_START`（`kernel/bpf/bpf_lsm.c:33-37`）、BPF 的钩子数组 `LSM_HOOK_INIT`（`security/bpf/hooks.c:10-15`）。
3. 展开的时机有四种：预处理（上述）；构建期脚本（YNL、系统调用表、atomic）；链接期（分级 initcall、调度类、PCI fixup）；启动期（`kvm_ops_update`、有序表自检）。
4. 覆盖校验：每个展开点必须处理清单的每一项，由编译、链接或启动检查保证（见第 3 节 R2）。
5. 防漂移：生成物带水印或校验和，漂移使构建失败（内核只在 atomic 上做到，见 R4）。
6. 新增一项只在清单里加一行，所有展开点自动跟随。

### 业务这边：要填的扩展点
| 扩展点 | 含义 | 必填 | 缺省时引擎怎么做 | 调用时机与上下文 |
|---|---|---|---|---|
| 清单条目 | 一行一项，带必要的列（名字、类型、默认值、必填性） | 是 | 不可缺 | 展开时；`LSM_HOOK`、`BPF_PROG_TYPE`、`KVM_X86_OP*`、`S(状态名)`（`drivers/usb/typec/tcpm/tcpm.c:37` 的 `FOREACH_STATE`，137 项） |
| 展开点宏 | 每个消费者对一项的展开方式 | 每个消费者一个 | 未定义则编译失败：`arch/x86/include/asm/kvm-x86-ops.h:2-4` 在缺宏时 `BUILD_BUG_ON(1)` | 引入清单前定义、之后撤销 |
| 默认值列 | 某项缺实现时的取值，写在行里 | 否 | 按行的列；LSM 的 `DEFAULT` 列（`security/security.c:422-430`） | 默认值是数据，不是展开点里的兜底分支 |
| 必填与选填标记 | 区分必须实现与可空 | 否 | 视为必填 | `KVM_X86_OP_OPTIONAL`、`_OPTIONAL_RET0`（`arch/x86/include/asm/kvm-x86-ops.h:7-14`） |
| 覆盖断言 | 展开点覆盖全部项的机器检查 | 每个手写展开点一个 | 无则只能靠评审 | `BUILD_BUG_ON(ARRAY_SIZE(...) != 清单项数)`（`sound/soc/soc-dapm.c:1781-1782,2451`，`BUILD_BUG_ON(ARRAY_SIZE(...)`） |
| 防手改标记 | 生成物的水印或校验和 | 生成物必填 | 无则靠评审 | 生成文件头（`net/devlink/netlink_gen.c:2-5`，`Do not edit directly`）、末行 sha1（`include/linux/atomic/atomic-long.h` 末行 `// 4b882bf...`） |
| 顺序说明 | 清单的顺序有无意义 | 是 | 默认无意义 | 有意义的见 R5 |

### 设计旋钮
1. **事实源的形式**：宏清单（LSM、BPF、TCPM、KVM），规格文件（YAML 的 YNL，`Documentation/netlink/specs/*.yaml` 共 30 个），文本表（`syscall_64.tbl`、`atomics.tbl`、`cpucaps`），声明表加链接段（initcall、调度类、thermal governor、PCI fixup）。宏清单随编译，最轻；规格文件能生成另一种语言的产物，最重。
2. **展开的时机**：越早越好，预处理期失败比启动期失败便宜。启动期自检只用于「人工追加、无法在编译期保证有序」的表（`crypto/testmgr.c:5629` 的 `alg_check_test_descs_order`、`arch/arm64/kvm/sys_regs.c:4627` 的 `check_sysreg_table`）。
3. **生成物是否入库**：YNL 的内核产物入库（`net/core/netdev-genl-gen.c`），atomic 的头入库，x86 的系统调用头不入库、构建时生成（`arch/x86/entry/syscalls/Makefile:50-58`，`syscalls_64.h` 等由 `systbl` 规则生成）。入库便于评审，但必须配防手改检查。
4. **怎样防手改**：水印加评审（YNL），末行 sha1 加构建检查（atomic），脚本内的排序和重复检查（`scripts/syscalltbl.sh:59-60`，`syscall table is not sorted`）。
5. **怎样保证每个展开点覆盖了每一项**：宏未定义即编译失败；数组长度断言；未覆盖则链接失败（`net/wireless/nl80211.c:18292-18295`，`__missing_selector` 只声明不定义，`SELECTOR`）；启动期 `WARN_ON`（`arch/x86/kvm/x86.c:10008`，只告警，是最弱的一种）。

## 3. 唯一写法规则
| 编号 | 规则 | 内核证据 | 内核里谁来检查 |
|---|---|---|---|
| S30-R1 | 清单文件里只放清单，不放逻辑 | `lsm_hook_defs.h` 只有注释和 `LSM_HOOK` 行；`kvm-x86-ops.h` 只有条目加注释（文件末尾另有三行 `#undef`） | 缺展开宏时 `BUILD_BUG_ON(1)` 编译失败（`arch/x86/include/asm/kvm-x86-ops.h:2-4`），其余仅约定 |
| S30-R2 | 每个展开点必须处理清单的每一项，不写兜底分支 | `bpf_types.h` 的三种宏在每个引入点都必须定义，不用的定义为空（`include/linux/bpf.h:2568-2576`、`kernel/bpf/syscall.c:71-82`）；DAPM 三张表长度必须等于类型数（`sound/soc/soc-dapm.c:1781-1782,2451`，`BUILD_BUG_ON(ARRAY_SIZE(...)`）；nl80211 的组合选择子缺项则链接失败（`net/wireless/nl80211.c:18292-18295` 的 `__missing_selector`） | 编译期或链接期。违例：KVM x86 的必填 op 缺失只 `WARN_ON`（`arch/x86/kvm/x86.c:10008`）；`struct kvm_x86_ops` 有字段而清单未登记不检查（z20 20.3，未回源）。DAPM 只断言长度，不断言每项都填了（未填则为 0） |
| S30-R3 | 展开点先定义宏、后撤销，成对出现 | `security/security.c:121-124,428-430`（`#define LSM_HOOK` 与 `#undef LSM_HOOK`）、`kernel/bpf/syscall.c:71-82`（`BPF_MAP_TYPE` 的定义与撤销） | 仅约定（违例通常表现为宏冲突的编译错误） |
| S30-R4 | 生成物不得手改，漂移必须让构建失败 | atomic：`Kbuild:57-84` 的 `check_sha1` 在末行校验和不符时 `error: ... has been modified`（`Kbuild:66-68`），经 `atomic-checks` 挂在 `prepare` 上（`Kbuild:72-84`）；注意缺 `sha1sum` 命令时只告警并跳过检查（`Kbuild:61-64`）；系统调用表：`scripts/syscalltbl.sh:59-60` 对未排序或重复报错 | atomic 与系统调用表有机器强制。**YNL 没有**：46 个生成文件只有文件头水印（`net/devlink/netlink_gen.c:2-5`），`tools/net/ynl/ynl-regen.sh:27-30` 的 `-nt` 判断只在 spec 比产物新时重生（产物本身不比对）。查找范围：顶层 `Makefile`、`Kbuild`、`scripts/` 里没有任何 `ynl` 引用；`tools/net/ynl/` 里只有 `ynl-regen.sh`、`tools/net/ynl/generated/Makefile:64-65` 的 `regen` 目标和 `tools/net/ynl/Makefile:62` 的 `schema_check`（校验的是 spec 的 schema，不是产物），树内无 CI 配置，没有对产物的校验。这是缺口，业务版应补上（R4 迁移新增做法见第 5 节） |
| S30-R5 | 清单顺序有没有意义要写明 | 有意义：`INIT_CALLS` 的级别顺序（`include/asm-generic/vmlinux.lds.h:945-961`，`INIT_CALLS_LEVEL`）、调度类优先级（`include/asm-generic/vmlinux.lds.h:153-162`，`SCHED_DATA`）、系统调用表必须按编号排序；无意义：`LSM_HOOK` 与 `bpf_types.h` 的条目顺序（z09，未逐项核实）；PCI 同阶段内顺序由链接顺序决定，未找到保证条款（z12 12.4） | 有意义的由链接脚本或脚本检查强制；其余仅约定 |
| S30-R6 | 编号属于对外契约时只追加 | 系统调用号是永久 ABI（z13 13.9）；`include/uapi/linux/bpf.h:1162-1164` 要求同步 `bpf_types.h` 与枚举 | 仅约定。`syscalltbl.sh` 只查排序和重复，不查「只追加」 |
| S30-R7 | 新增一项等于加一行，不碰展开点 | LSM 新增钩子只加一行；`kvm-x86-ops.h` 加行后声明、定义、更新三处自动展开（`arch/x86/include/asm/kvm_host.h:2015-2019` 声明（`DECLARE_STATIC_CALL`），`arch/x86/kvm/x86.c:145-150` 定义 `DEFINE_STATIC_CALL_NULL`，`arch/x86/kvm/x86.c:10001-10016` 的 `kvm_ops_update`） | 结构：展开点读清单。展开点若手写分支，则 R2 失效 |
| S30-R8 | 一份清单的名字和值同源生成，不手写字符串 | TCPM 的状态枚举与名字数组同由 `FOREACH_STATE` 生成（`drivers/usb/typec/tcpm/tcpm.c:193-202`，`GENERATE_ENUM`、`GENERATE_STRING`）；nl80211 的下标名与值同源（`net/wireless/nl80211.c:18035-18042`，`NL80211_IFL_SEL_##name`） | 预处理保证。违例：`fs/fuse/inode.c:775-796` 的 `OPT_SOURCE` 等枚举与 `fuse_fs_parameters` 分两处手写（S28 实例，无覆盖检查） |
| S30-R9 | 清单的外部消费者也要在构建期对账（迁移新增） | 内核对应物：`.clang-format:65-71` 的 681 项 `ForEachMacros` 迭代宏清单由 `git grep` 命令一次性生成，无检查；弃用表同时镜像为文档与 checkpatch 的 9 条规则（`scripts/checkpatch.pl:858-868`，`deprecated_apis`，z14 14.15） | 内核里是约定，业务版要机器检查 |
| S30-R10 | 编号空间有洞时用确定的兜底桩，清单项缺实现时不用 | `scripts/syscalltbl.sh:64-66` 对未登记的号位填 `sys_ni_syscall`（`while [ $nxt -lt $nr ]`） | 脚本强制。注意这是「号位没有项」，与 R2「项没有实现」不同 |

## 4. 内核实例
<!-- example:begin -->
源码走读（框架的固定流程、一个实现者写了什么、写错了谁来拦；代码逐字摘录并经脚本核对）：[examples/S30-single-source.md](https://github.com/amwtke/x-shape/blob/master/shapes/examples/S30-single-source.md)
<!-- example:end -->

| 子系统 | 引擎在哪 | 扩展点是什么 | 规模 | 证据 |
|---|---|---|---|---|
| LSM | 预处理，反复引入同一清单 | 一行 `LSM_HOOK(...)` | 273 行，9 处引入（已复核） | `include/linux/lsm_hook_defs.h`；9 处引入：`include/linux/lsm_hooks.h:40,70`（联合体、静态调用表结构）、`security/security.c:123,150,429`（静态调用定义、表初始化、默认值）、`include/linux/bpf_lsm.h:19`（原型）、`kernel/bpf/bpf_lsm.c:30,35`（空桩、BTF 集合）、`security/bpf/hooks.c:13`（钩子数组） |
| BPF 类型 | 预处理，每个消费者重定义三个宏 | 一行 `BPF_PROG_TYPE/MAP_TYPE/LINK_TYPE` | 80 行；`include/linux`、`kernel/bpf` 下 8 处引入（`include/linux/bpf.h:2571`、`kernel/bpf/syscall.c:76,2273,3361`、`kernel/bpf/verifier.c:41`、`kernel/bpf/btf.c:5999,6008,6015`，各处都是 `#include <linux/bpf_types.h>`） | `include/linux/bpf_types.h` |
| tracepoint | 预处理，七个阶段文件依次引入 | 一次 `TRACE_EVENT(...)` | 7 个 stage 文件（已确认全部存在并被引入） | `include/trace/trace_events.h:58,125,200,258,274,400,472`（依次 `#include` 各 `stages/stageN_*.h`，如 `stage1_struct_define.h`、`stage7_class_define.h`） |
| KVM x86 | 预处理，同一清单引入三次（声明、定义、更新加校验） | `KVM_X86_OP[_OPTIONAL[_RET0]]` | 131 行 | `arch/x86/include/asm/kvm_host.h:2019`（`DECLARE_STATIC_CALL`）、`arch/x86/kvm/x86.c:145-150`（`DEFINE_STATIC_CALL_NULL`）、`arch/x86/kvm/x86.c:10013`（`static_call_update`），三处引入语句都是 `#include <asm/kvm-x86-ops.h>` |
| USB TCPM | 预处理，枚举与名字数组 | `S(状态名)` | 约 137 项 | `drivers/usb/typec/tcpm/tcpm.c:37`（`FOREACH_STATE`）、`:193-202`（`GENERATE_ENUM`） |
| nl80211 | 预处理，枚举与值数组，加组合选择子 | `SELECTOR(_, 名字, 值)` | 一份选择子清单 | `net/wireless/nl80211.c:17973`（`INTERNAL_FLAG_SELECTORS`）、`:18035-18042`（`SELECTOR`）、`:18292-18295`（`__missing_selector`） |
| netlink YNL | 构建期脚本，规格到内核表、uAPI 头、用户态库、文档 | YAML 规格 | 30 个 spec；全树 `.c/.h` 里同时含「Do not edit」与「YNL-GEN」的文件 46 个（实测；只匹配「Do not edit」的 `.c/.h` 共 55 个） | `tools/net/ynl/ynl-regen.sh`（`YNL-GEN` 标记）、`net/devlink/netlink_gen.c:2-5`（`Do not edit directly`） |
| 系统调用表 | 构建期脚本，文本表到头文件，空号位填桩 | `syscall_64.tbl` 一行 | `scripts/syscall.tbl` 414 行（`wc -l` 已复核） | `scripts/syscalltbl.sh:53-66`（`sys_ni_syscall`）、`arch/x86/entry/syscalls/Makefile:50-58`（`systbl`） |
| atomic | 构建期脚本，加末行 sha1 与构建检查 | `atomics.tbl` 一行 | 3 个入库的头 | `scripts/atomic/gen-atomics.sh`、`Kbuild:57-84`（`check_sha1`） |
| 链接段注册表 | 链接期，段的排列顺序即清单 | 声明处一个宏 | 分级 initcall、调度类、thermal governor、PCI fixup 各一张 | `include/asm-generic/vmlinux.lds.h:945-961`（`INIT_CALLS_LEVEL`）、`:153-162`（`SCHED_DATA`）、`:354-359`（`THERMAL_TABLE`）、`:495-498`（`.pci_fixup`） |
| 模块设备表 | 构建期，`file2alias` 把设备表翻成用户态别名 | `MODULE_DEVICE_TABLE(类型, 表)` | 笔记计数 9692 处，实测 `.c/.h` 中 `MODULE_DEVICE_TABLE(` 9711 处（相差 0.2%） | `include/linux/module.h:240-257` |
| ASoC DAPM | 编译期覆盖断言 | 三张按类型下标的表 | 三处断言 | `sound/soc/soc-dapm.c:1781-1782,2451`（`BUILD_BUG_ON(ARRAY_SIZE(dapm_up_seq)` 等） |

### 最小真实示例
同一份 LSM 清单被两处展开成不同的东西（`include/linux/lsm_hooks.h:38-41` 与 `security/bpf/hooks.c:10-14`，节选合并）。清单由 `lsm_hook_defs.h` 决定，两个展开点只定义「一项变成什么」，新增钩子不改这两处。
```c
union security_list_options {                       /* lsm_hooks.h:38 */
	#define LSM_HOOK(RET, DEFAULT, NAME, ...) RET (*NAME)(__VA_ARGS__);
	#include "lsm_hook_defs.h"
	#undef LSM_HOOK
};
static struct security_hook_list bpf_lsm_hooks[] = { /* security/bpf/hooks.c:10 */
	#define LSM_HOOK(RET, DEFAULT, NAME, ...) LSM_HOOK_INIT(NAME, bpf_lsm_##NAME),
	#include <linux/lsm_hook_defs.h>
	#undef LSM_HOOK
};
```
覆盖断言的写法（`sound/soc/soc-dapm.c:74` 的 `dapm_up_seq`，`sound/soc/soc-dapm.c:1781-1782` 的 `BUILD_BUG_ON(ARRAY_SIZE`）：手写的顺序表用指定下标初始化，长度必须等于类型总数。这只能发现「新类型追加在枚举末尾而表没跟上」，中间漏填的项值为 0，不会被发现，所以是弱覆盖断言。
```c
static int dapm_up_seq[] = { [snd_soc_dapm_pre] = 1, [snd_soc_dapm_supply] = 3, /* ... */ };
BUILD_BUG_ON(ARRAY_SIZE(dapm_up_seq) != SND_SOC_DAPM_TYPE_COUNT);
```

## 5. 迁移到业务系统
### 业务元素到代码元素
本仓库作者不偏好注解和代码生成。Java 一侧的做法是：带字段的枚举作为唯一事实源，加上构建期（单元测试阶段）的覆盖性检查，不生成代码。
| 业务文档里的元素 | 代码元素 |
|---|---|
| 状态码表、错误码表、单据类型表的一行 | 枚举的一个成员，字段为编号、名字、文案、是否终态等列 |
| 「每种状态要有进入动作、展示文案、数据库字典」 | 每个展开点是一张以该枚举为键的表，`build()` 时检查覆盖全部成员 |
| 对外文档里的清单 | 由枚举导出，测试把导出结果与入库的文档逐字比较 |
| 数据库字典表、前端下拉框 | 数据库种子数据由测试对账；前端只读一个由枚举生成的字典接口 |
| 已发布的对外编号 | 基线文件入库，测试检查只追加、不改不删 |

### 落地草图
示意，不是定稿 API。
```java
public enum OrderStatus {                                   // 唯一事实源：每个成员一行
    CREATED(10, "已创建", false), PAID(20, "已支付", false), CLOSED(90, "已关闭", true);
    private final int code; private final String label; private final boolean terminal;
    OrderStatus(int code, String label, boolean terminal) { /* 赋值 */ }
}
// 展开点一：处理器表。缺任何一个成员，build() 抛出并列出缺项；没有 default 兜底
static final EnumTable<OrderStatus, StatusHandler> ON_ENTER = EnumTable.forEnum(OrderStatus.class)
    .on(OrderStatus.CREATED, ctx -> ctx.notifyBuyer())
    .on(OrderStatus.PAID,    ctx -> ctx.reserveStock())
    .on(OrderStatus.CLOSED,  ctx -> ctx.releaseStock())
    .build();
// 展开点二：对账，放在构建期测试里
DictCheck.of(OrderStatus.class)
    .code(OrderStatus::code).label(OrderStatus::label)
    .againstSql("status_dict")                 // 数据库字典表逐项一致
    .againstDocFile("docs/order-status.md")    // 文档由枚举导出，逐字比较，漂移则失败
    .againstBaseline("baseline/order-status.txt") // 已发布编号只追加
    .verify();
```
### 定义构建期应检查的规则
- 枚举编号唯一，且已发布的编号不改、不复用、不删除，只追加（R6）。
- 每张以该枚举为键的表覆盖全部成员，缺项在 `build()` 时抛出，不允许 `default` 分支兜底（R2）。
- 业务名字符串字面量只出现在枚举里；其它代码里出现与枚举名相同的字符串字面量，测试失败（R8）。
- 数据库字典表、导出文档、前端字典接口与枚举逐项对账；入库的导出文件必须与重新导出的结果逐字相同（R4、R9，补上内核在 YNL 上缺的那一环）。
- 清单文件（枚举）里只有字段和访问器，不放业务逻辑（R1）。
- 在说明里写明顺序有无意义；排序有意义的清单（如审批顺序）要在枚举上写明按声明顺序，并加测试（R5）。

### 典型场景
- 订单状态码：状态在代码、数据库字典、接口文档、前端下拉各写一遍，改一处漏三处。改为一个枚举，其余由它导出并在测试里对账。
- 错误码：编号对外发布后不得改动。枚举加基线文件，测试保证只追加。
- 单据类型：新增一种单据，要同时有处理器、审批流、文案。改为每张表以单据类型枚举为键，缺项在启动时失败。

## 6. 与其它构形的关系
- **与 MyLuncher、statemachine、pipeliner**：statemachine 的 Phase 与 Event 枚举已经是「业务词汇的唯一落点」，S30 把它推广到所有要与枚举保持一致的表，并补上覆盖检查；MyLuncher 的处理器清单可以用同一枚举作为键，加覆盖检查，防止漏登记。
- **与 S28 的区别（重复一次，便于核对）**：S28 回答「一个接口的字段怎样声明和校验」，主角是引擎按行逐字段校验、结构化报错；S30 回答「一份清单怎样只写一次、其余全部展开」，主角是展开与覆盖。S28 的表常是 S30 的事实源（字段表展开出键枚举、文档、导出）。内核里 YNL 是二者的接合点：YAML 规格是 S30 的事实源，生成的 `nla_policy` 表是 S28 的字段表。
- **常一起用**：S24（操作表以操作枚举为键，由 S30 保证每个操作都有行）；S01（每个实现者的接口表以扩展点枚举为键）；S23（规则表的动作名来自枚举）。
- **容易混淆**：S02（按 key 注册实现者，key 的清单是 S30 的事实源，但注册行为属 S02）；S29（编号只追加属 S29 的契约，S30 负责让清单只写一次）。

## 7. 给 coding agent 的约束
- **选型判据**：同一份业务清单要在两处及以上出现（代码、数据库、文档、前端、测试），选 S30。只在一处使用，不要引入。
- **硬规则**（每条可写成检查）：
  1. 业务清单只能定义为一个带字段的枚举，不得在别处再写一份 `Map`、`switch` 或字符串常量；检查：扫描源码，枚举名相同的字符串字面量只允许出现在枚举里。
  2. 以枚举为键的表必须用覆盖检查的构造方式，缺项抛出；检查：测试遍历 `values()`。
  3. 对枚举成员的 `switch` 不得有 `default`；检查：构建期扫描。
  4. 已发布编号只追加；检查：与基线文件 diff，只允许新增行。
  5. 导出物入库时，测试重新导出并逐字比较；不一致则失败。
  6. 新增一项只允许改枚举和各表里新增的那一行，不改任何分发代码；评审时检查 diff 是否只含这两类改动。
- **验收办法**：往枚举里临时加一个成员，期望构建在每个未覆盖的表上失败，并列出表名和缺项；删除或改动一个已发布编号，期望基线检查失败；手工改导出文档一个字，期望对账测试失败。

**通用规矩**：除了上面的硬规则，还要守每张卡都适用的两条，见 [通用规矩](common-rules.md)：G1 缺省从严，放宽要显式写；G2 撞名、缺项、写了不生效，都当场报错。本卡已有对应规则的以本卡为准。

## 8. 遗留问题
- **YNL 防手改**：核对范围是顶层 `Makefile`、`Kbuild`、`scripts/`（`grep ynl` 零命中）和 `tools/net/ynl/`（`Makefile`、`generated/Makefile`、`ynl-regen.sh`、`tests/` 文件列表；`pyynl/ynl_gen_c.py` 只看了 `--cmp-out` 选项，没有通读）。树内无 `.github`、`.gitlab-ci.yml`，所以「树内没有让手改失败的检查」在这个范围内成立；树外（外部 CI）是否有无法确认。`tools/net/ynl/Makefile:62` 的 `schema_check` 校验 spec，不校验产物。
- **纠正笔记**：z13 13.14 写「atomic 的 sha1 是否有校验脚本未核实」，回源确认有：`Kbuild:57-84`，且 `prepare` 依赖它，漂移构建失败。z20 20.5 说 x86 有生成后一致性检查，`arch/x86/tools/Makefile:19-25` 的 `posttest` 确实存在，但只在 `CONFIG_X86_DECODER_SELFTEST=y` 时才在 `bzImage` 目标上运行（`arch/x86/Makefile:306-309`），不是默认强制。
- **纠正笔记**：z09 09.1 写 275 个钩子，按行首计数是 273；清单被引入 9 处，实测对应 9 种不同的展开（联合体、静态调用表结构、静态调用定义、表初始化、默认值、BPF 原型、BPF 空桩、BTF 集合、BPF 钩子数组，见第 2 节），初稿的「5 类用途」漏了 4 种，已改正。z09 09.9 里 stage2/4/5/7 笔记未读，本次确认四个文件存在并被 `trace_events.h` 引入，内容未读。
- **覆盖性的强度差别很大**：DAPM 的断言只比较数组长度，中间漏填不会被发现；KVM x86 的必填 op 缺失只 `WARN_ON`；只有「宏必须全部定义」和 nl80211 的链接失败是完整覆盖。业务版要做成完整覆盖，没有内核样板可直接照抄。
- 链接段家族、`file2alias`、extable、`clang-format` 迭代宏清单只读了宏和注释，没有读展开后的遍历实现；计数多为笔记计数，未复核（见第 4 节标注）。
- Java 草图里的 `EnumTable`、`DictCheck` 是示意，内核里没有对应物；基线文件对账是迁移新增。
- 本构形无对应的七项空白，「填补的空白」栏写「无」。
- `Kbuild:61-64`：缺 `sha1sum` 命令时 atomic 的防手改检查只告警并跳过，所以「漂移使构建失败」有这个例外，已在 R4 注明。

**独立核对（2026-12-14）**：引用共 102 条；改写为完整路径 A 条（21，另有若干原本已是完整路径）；行号修正 B 条（3：LSM 步骤 2 里 BPF 空桩与 BTF 集合的原引用范围拆成 24-31 与 33-37，YNL 重生判断的原范围 27-31 改 27-30，LSM 静态调用表结构补 67-72）；说法按源码改写 C 条（4：LSM 引入点从列 5 种补全为 9 种；YNL 查找范围的位置（顶层 `Makefile`/`Kbuild`/`scripts/` 零命中，两处引用在 `tools/net/ynl/` 内）；「47 个含生成器自身」改为实测 46；atomic 检查补「缺 sha1sum 时跳过」）；删除证据 D 条（0）；补标识符 E 条（约 45）；计数抽查 F 个（8：273、131、80、681、137、30、46/55、`MODULE_DEVICE_TABLE(` 9711、syscall.tbl 414），修正 G 个（1，46 对 47）。未能核实：z09/z13 里关于系统调用号永久 ABI 的说法（笔记）；`struct kvm_x86_ops` 有字段而清单未登记不检查（z20 20.3）；PCI 同阶段内顺序；`pyynl/ynl_gen_c.py` 的内部逻辑。
