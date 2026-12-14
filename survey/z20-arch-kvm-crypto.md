# Zone 20：体系结构抽象、KVM、crypto API（平台与实现的抽象层）

> 范围：`arch/x86`、`arch/arm64`（指定文件）、`arch/Kconfig`、`include/asm-generic/`、`virt/kvm/`、`include/linux/kvm_host.h`、`crypto/`、`include/crypto/`、`lib/crypto/`、相关 `Documentation/`
> 实际读过的核心文件（路径相对 `../linux-7.0`）：
> `arch/x86/include/asm/kvm-x86-ops.h`、`kvm-x86-pmu-ops.h`、`kvm_host.h`（ops 与 init_ops 片段）、`arch/x86/kvm/x86.c`（ops 定义/更新）、`arch/x86/kvm/pmu.c`、`arch/x86/kvm/emulate.c`（opcode 表与宏）、`arch/x86/kernel/x86_init.c`、`arch/x86/include/asm/x86_init.h`、`arch/x86/kernel/cpu/hypervisor.c`、`cpu/match.c`、`cpu/common.c`（漏洞表）、`arch/x86/kernel/apic/probe_64.c`、`arch/x86/include/asm/apic.h`、`arch/x86/kernel/alternative.c`、`alternative.h`、`arch/x86/lib/Makefile`、`arch/x86/tools/*`、`arch/arm64/kernel/cpufeature.c`、`cpu_errata.c`、`arch/arm64/include/asm/cpufeature.h`、`cputype.h`、`arch/arm64/tools/{Makefile,cpucaps,sysreg,gen-cpucaps.awk,gen-sysreg.awk}`、`arch/arm64/kvm/sys_regs.{c,h}`、`arch/Kconfig`、`include/asm-generic/Kbuild`、`scripts/Makefile.asm-headers`、`virt/kvm/kvm_main.c`（device/io bus/stats/cap）、`include/kvm/iodev.h`、`include/linux/kvm_host.h`、`crypto/{api.c,algapi.c,algboss.c,testmgr.c,cbc.c,skcipher.c,crypto_engine.c,sha256.c}`、`crypto/asymmetric_keys/asymmetric_type.c`、`include/crypto/skcipher.h`、`lib/crypto/{Kconfig,sha256.c,x86/sha256.h}`、`Documentation/virt/kvm/review-checklist.rst`、`Documentation/arch/arm64/silicon-errata.rst`（只读开头）。
> 未读/只扫了定义：`kvm/x86.c` 其余部分、`testmgr.h` 向量内容、`hmac.c`、`Documentation/crypto/*`（只 grep）、`Documentation/virt/kvm/locking.rst`（只看章节标题）、`api.rst`（只看 ENABLE_CAP 段）。

## 概览表

| # | 形状实例 | 一句话本质 | 最强证据 | 复现计数 | 置信度 |
|---|---|---|---|---|---|
| 20.1 | 能力符号门控 + 默认回退 | 体系结构用 Kconfig 符号声明能力，通用代码用 `#ifdef`/`#ifndef`/`__weak`/`generic-y` 选择实现或回退 | `arch/Kconfig:341`、`include/linux/pgtable.h:458`、`scripts/Makefile.asm-headers:43-44` | arch/Kconfig 140 个能力符号；全树 108 个 `ARCH_HAS_`、240 个 `HAVE_`；`__weak` 函数 732 | 高 |
| 20.2 | 带默认值的平台 ops 表，启动期覆盖 | 通用/PC 默认值预填，平台代码在启动期改写个别槽位；hypervisor 表按"非空才覆盖"叠加 | `arch/x86/kernel/x86_init.c:65`、`cpu/hypervisor.c:87-96` | x86 18 个文件赋值 `x86_init.*`；ops 结构 `x86_init_ops` 10 个子表 | 高 |
| 20.3 | X-macro 必填/选填 ops 表 | 一份清单头文件，展开三次：声明 static call、定义 static call、注册时校验必填非空 | `arch/x86/include/asm/kvm-x86-ops.h:16-29`、`arch/x86/kvm/x86.c:10001-10016` | KVM x86 131 项（81 必填/40 选填/10 选填默认返回 0）；pmu ops 再一份 | 高 |
| 20.4 | CPU 能力/勘误/漏洞匹配表 | 一行一项的有类型表（编号、作用域、matches、cpu_enable）加范围匹配宏，由引擎统一遍历 | `arch/arm64/include/asm/cpufeature.h:352-405`、`arch/arm64/kernel/cpufeature.c:3494`、`arch/x86/kernel/cpu/match.c:64-87` | arm64 `.capability =` 123 行；x86 `X86_MATCH_*` 723 次、`x86_match_cpu` 95 次/80 文件、`MODULE_DEVICE_TABLE(x86cpu` 48 文件 | 高 |
| 20.5 | 规格文本经脚本生成代码 | 把"一行一项的规格文本"交给 awk/perl/asn1 编译器生成枚举、掩码、解码表、汇编 | `arch/arm64/tools/Makefile:21-26`、`arch/x86/lib/Makefile:17-25`、`scripts/Makefile.build:455` | 本分区 8 类生成链，见下文清单 | 高 |
| 20.6 | 启动期按能力位给代码打补丁 | 在代码处写"旧指令/新指令/特征位"，启动期按 CPU 能力改写指令流 | `arch/x86/include/asm/alternative.h:68-78,217`、`arch/x86/kernel/alternative.c:680,2434` | x86 82 处宏调用；arm64 54；全树 8 个体系结构使用 | 高 |
| 20.7 | KVM 能力发现 + 显式启用 + 评审清单 | 新用户态 API 必须可由 `KVM_CHECK_EXTENSION` 发现，新特性默认关，需 `KVM_ENABLE_CAP` 打开 | `virt/kvm/kvm_main.c:5031,5365`、`Documentation/virt/kvm/review-checklist.rst:12-19` | `KVM_CAP_` 定义 242；x86.c 127 个 case，kvm_main.c 32 个 case | 高 |
| 20.8 | KVM 设备 ops 与区间 IO 总线 | 两个"按类型号/地址区间注册、core 统一分发"的小注册表 | `include/linux/kvm_host.h:2319-2360`、`virt/kvm/kvm_main.c:4786-4802,5977-6018`、`include/kvm/iodev.h:17-29` | `kvm_register_device_ops` 12 处调用者（8 文件）；`kvm_io_bus_register_dev` 20 处调用者 | 高 |
| 20.9 | 自描述统计声明表 | 用 `STATS_DESC_*` 声明统计项，header+desc+data 构成自描述二进制接口 | `include/linux/kvm_host.h:1947-2031`、`arch/x86/kvm/x86.c:246-270` | `STATS_DESC*` 271 次；8 个文件定义 `kvm_vm_stats_desc[]` | 高 |
| 20.10 | 算法注册、优先级选择、注册即自测（larval） | 按名字查找取最高优先级；新算法先挂占位对象，通过 KAT 才发布，失败则不可见（FIPS 下 panic） | `crypto/algapi.c:302-358`、`crypto/api.c:58-92,201-250`、`crypto/testmgr.c:5704-5775` | `crypto_register_*` 282 处调用/168 个 .c 文件；`alg_test_descs[]` 约 232 项 | 高 |
| 20.11 | 模板实例化与依赖级联 | 名字 `cbc(aes)` 被解析为"模板+参数"，模板的 `create` 组合出新算法；新注册的更优算法会级联淘汰依赖旧算法的实例 | `crypto/algboss.c:50-73`、`crypto/cbc.c:137-187`、`crypto/algapi.c:245-272` | `.create =` 42 处/crypto/；`crypto_register_template` 21 个文件 | 高 |
| 20.12 | 统一异步请求对象 + 硬件请求队列泵 | 同步/异步实现共用一个 request 对象和 `-EINPROGRESS/-EBUSY` 协议；engine 串行泵送硬件请求 | `include/crypto/skcipher.h:40-51`、`include/linux/crypto.h:381-393`、`crypto/crypto_engine.c:70-135` | `crypto_engine_alloc_init` 22 个驱动文件 | 高 |
| 20.13 | 试探链与择优探测 | 三种变体：第一个成功者胜（apic）、直到不返回 `-EBADMSG`（非对称密钥解析器）、探测返回优先级取最大（hypervisor） | `arch/x86/kernel/apic/probe_64.c:17-29`、`crypto/asymmetric_keys/asymmetric_type.c:399-421`、`arch/x86/kernel/cpu/hypervisor.c:64-85` | apic 驱动 9 处注册；解析器 2 个注册者（x509、pkcs8）；hypervisor 表最多 8 项 | 中高 |
| 20.14 | 库化反例：不需要注册表就不用注册表 | 算法直接以库函数暴露，体系结构优化以 `<arch>/xxx.h` 内联进库；crypto API 只是库之上的一层薄封装 | `lib/crypto/sha256.c:159-163`、`lib/crypto/x86/sha256.h:7-9,76-93`、`crypto/sha256.c:320-340` | `lib/crypto` 37 个库符号、13 个 `*_ARCH` 符号；9 个 perl 汇编生成器 | 高 |

## 形状实例

### 20.1 能力符号门控与默认回退（Capability Gate + Default Fallback）

- **本质**：体系结构只通过一个布尔 Kconfig 符号声明"我有 X 能力"，通用代码据符号选择自己的实现；没声明就用通用默认，且回退机制有四种互补写法。
- **内核里解决的问题**：二十多个体系结构共享同一套通用代码，通用代码不能知道有哪些体系结构，体系结构又需要局部覆盖。
- **骨架**（core 持有什么）：
  - `arch/Kconfig` 是全体系结构共享的能力符号词汇表：269 个 `config` 中有 140 个是能力符号（命令与计数见下）。例：`arch/Kconfig:341` `config ARCH_HAS_SET_MEMORY`（纯 `bool`，无实现，只作信号），通用头文件 `include/linux/set_memory.h:8` 以 `#ifdef CONFIG_ARCH_HAS_SET_MEMORY` 分支。
  - `__weak` 默认：`kernel/watchdog.c:287-324` 一组 `void __weak watchdog_hardlockup_*()` 空实现，体系结构提供强符号覆盖。
  - `#ifndef` 回退：`include/linux/pgtable.h:458-463` `#ifndef ptep_get` 后给出默认 `READ_ONCE(*ptep)`；同文件还有 `arch_has_hw_pte_young`（:567）等。
  - 构建层回退：`include/asm-generic/Kbuild:7` 起 `mandatory-y += ...`（62 项），`scripts/Makefile.asm-headers:42-44` 对体系结构没有提供的 mandatory 头文件自动生成包装 `#include <asm-generic/xxx.h>`（:53-54 `cmd_wrap`）；:36-40 对"体系结构自己已有却又写了 `generic-y`"的冗余发出 `$(warning redundant generic-y ...)`。
- **槽位**（贡献者填什么）：在 `arch/<arch>/Kconfig` 里 `select HAVE_XXX` / `ARCH_HAS_XXX` / `ARCH_SUPPORTS_XXX` / `ARCH_WANT_XXX`；需要覆盖时提供同名强符号、`#define` 同名宏或同名头文件。KVM 内部是同一形状的子集：`virt/kvm/Kconfig` 有 30 个 `HAVE_KVM_*`/`KVM_*` 符号，7 个体系结构的 `arch/*/kvm/Kconfig` 共 99 行 `select`。
  ```
  # arch/Kconfig:341-342
  config ARCH_HAS_SET_MEMORY
  	bool
  ```
- **不变式 / 唯一写法规则**：
  1. 符号命名族固定：`HAVE_*`（有某机制）、`ARCH_HAS_*`（有某函数/特性）、`ARCH_SUPPORTS_*`（支持某通用功能）、`ARCH_WANT_*`（体系结构要求通用代码启用某行为）。
  2. 能力符号本身只做 `bool`，实现在通用代码里；符号由体系结构 `select`，不由用户配置。
  3. 回退定义必须被 `#ifndef`（或 `__weak`）包住，体系结构的覆盖必须在包含通用头文件之前定义同名宏（`#define foo foo` 式自标记）。
  4. 通用头文件的 `mandatory-y` 列表保证"所有体系结构都有"，缺失自动补。
- **强制手段**：Kconfig 依赖解析（符号不存在 select 会报错）；链接期强弱符号规则；`Makefile.asm-headers` 的冗余警告；无 checkpatch 级别的强制，评审主要靠惯例。
- **典型实现者**：x86 `arch/x86/Kconfig`（206 行 `select` 能力符号）、arm64（159）、riscv（139）、powerpc（137）、s390（133）。
- **复现计数**：
  - `rg -c "^config " arch/Kconfig` = 269；`rg -c "^config (HAVE_|ARCH_HAS_|ARCH_SUPPORTS_|ARCH_WANT_)" arch/Kconfig` = 140（分别 90（含 25 个 `HAVE_ARCH_`）、29、12、9）。
  - `rg -g 'Kconfig*' -c "^config ARCH_HAS_" .` 总和 108；`^config HAVE_` 总和 240。
  - `rg -c "^[a-z].*\b__weak\b" --type c .` 总和 732；其中 kernel/mm/lib 233。
  - `include/asm-generic/*.h` 126 个头文件；通用侧使用 `ARCH_HAS_`/`HAVE_ARCH` 的条件编译 `rg -c "IS_ENABLED\(CONFIG_ARCH_HAS_|ifdef CONFIG_ARCH_HAS_|if.*CONFIG_HAVE_ARCH" kernel mm lib fs` 总和 123。
  - 抽查 3 条：`ARCH_HAS_SET_MEMORY`（上）、`ptep_get`（上）、`watchdog_hardlockup_enable`（上），均为真实回退/门控，非误匹配。
- **7.0 现状**：`__weak` 仍大量存在（732），但新代码更倾向 Kconfig 符号 + `#ifndef`；`ARCH_HAS_` 数量仍在增长。
- **业务类比**（猜想）：多租户 SaaS 的"能力标志"：租户/地区/渠道在配置里声明具备哪些能力，核心流程据能力标志选择实现，未声明则用通用默认。注意：它填的是"按 key 选择实现"的空白，但键是编译期的。
- **与其它形状的关系**：是 20.2、20.3 的静态版本（编译期选择 vs 启动期覆盖）；与 20.6 一起构成"编译期—启动期—运行期"三层选择。
- **置信度**：高。计数可复现；唯一遗留：没有统计"声明了能力但通用侧没人用"的死符号。

### 20.2 带默认值的平台 ops 表，启动期按平台覆盖（Preset-Default Platform Ops）

- **本质**：一个按子系统分组的函数指针结构体，静态初始化时填满"标准 PC"默认实现（包括空操作），启动期某个平台/虚拟化探测成功后只改写自己关心的槽位。
- **内核里解决的问题**：x86 要在裸机、Xen、Hyper-V、KVM guest、VMware、Intel MID 等平台之间切换启动行为，但通用启动流程只想调用一个固定接口。
- **骨架**：
  - 结构体：`arch/x86/include/asm/x86_init.h:174-185` `struct x86_init_ops`（resources/mpparse/irqs/oem/paging/timers/iommu/pci/hyper/acpi 十个子表）；`:315-337` `struct x86_platform_ops`；`:340-344` 五个 `extern` 实例。
  - 默认值：`arch/x86/kernel/x86_init.c:60-65` 注释"The platform setup functions are preset with the default functions for standard PC hardware"，`:65` `struct x86_init_ops x86_init __initdata = {...}`；`:146` `struct x86_platform_ops x86_platform __ro_after_init`；空操作 `x86_init_noop`（`:32`）、`bool_x86_init_noop`（`:36`）、`x86_op_int_noop`（`:37`）。
  - 叠加：`arch/x86/kernel/cpu/hypervisor.c:87-96` `copy_array` 只把**非 NULL** 槽位从 hypervisor 描述拷到 `x86_init.hyper` / `x86_platform.hyper`（`:107-108`），然后 `:111` 调 `x86_init.hyper.init_platform()`。
- **槽位**：在平台代码启动路径里赋值，如 `arch/x86/hyperv/hv_init.c:578-579` 保存旧值再覆盖 `x86_init.timers.setup_percpu_clockev = hv_stimer_setup_percpu_clockev;`（先存 `old_...` 以便链式调用）；或在 `struct hypervisor_x86`（`arch/x86/include/asm/hypervisor.h:42-60`，`init`/`runtime` 两块）里一次性声明。
  ```
  // arch/x86/hyperv/hv_init.c:578-579
  old_setup_percpu_clockev = x86_init.timers.setup_percpu_clockev;
  x86_init.timers.setup_percpu_clockev = hv_stimer_setup_percpu_clockev;
  ```
- **不变式 / 唯一写法规则**：
  1. 每个槽位在默认表里必须有值（含 no-op），调用方不做 NULL 检查；
  2. 覆盖只发生在启动早期；`x86_init` 标 `__initdata`（用完即丢），`x86_platform` 标 `__ro_after_init`（初始化完只读）；
  3. 覆盖时要保存旧函数指针以便链式调用（hv_init.c:578）；
  4. hypervisor 描述里槽位为 NULL 表示"沿用默认"（`copy_array` 的 `if (from[i])`，hypervisor.c:94）。
- **强制手段**：`__initdata` / `__ro_after_init` 段属性（启动后改写会触发保护）；ops 结构体字段类型；无"每个槽位必须有默认值"的自动检查，靠初始化器写全与评审。
- **典型实现者**：`arch/x86/xen/enlighten_pv.c`（6 处赋值）、`arch/x86/hyperv/hv_vtl.c`（6）、`arch/x86/kernel/kvmclock.c`（6）、`arch/x86/platform/intel-mid/intel-mid.c`（10）。
- **复现计数**：`rg -c "x86_init\.[a-z_]+\.[a-z_]+ *=" arch/x86`，18 个以上文件有命中，前 4 名如上；抽查 hv_init.c:578、xen/enlighten_pv.c、kvmclock.c 均为真实覆盖。
- **7.0 现状**：`x86_hyper_init` / `x86_hyper_runtime` 子表（`x86_init.h:124,282`）在近年持续扩充，说明趋势是继续往表里加槽位，而不是改控制流。
- **业务类比**（猜想）：支付渠道/地区适配层：核心下单流程调用统一接口表，默认实现是"标准渠道"，特定渠道只覆盖差异槽位，并在启动期（构建期）冻结。
- **与其它形状的关系**：`x86_init` 是"可全局替换的单例表"，20.3 是"校验必填/选填的单例表"，20.8 的 `kvm_device_ops` 是"按键选一个的多实例表"。
- **置信度**：高。遗留：没有读 `x86_early_init_platform_quirks` 的选择逻辑。

### 20.3 X-macro 必填/选填 ops 表（Required/Optional Ops X-Macro）

- **本质**：一份只列名字和必填性的清单头文件，被 `#include` 三次，各次先重定义宏——生成声明、生成定义、注册时校验并更新。
- **内核里解决的问题**：KVM x86 在 Intel（VMX）和 AMD（SVM）之间切换，每次 VM-entry 路径上的回调要用 static call 消除间接分支开销；又要保证厂商模块没漏填必填回调。
- **骨架**：
  - 清单：`arch/x86/include/asm/kvm-x86-ops.h:2-4`（若调用方没定义两个宏就 `BUILD_BUG_ON(1)`）；`:7-14` 注释说明 `KVM_X86_OP_OPTIONAL` 可为 NULL、`KVM_X86_OP_OPTIONAL_RET0` 为 NULL 时默认 `__static_call_return0`；条目如 `:16` `KVM_X86_OP(check_processor_compatibility)`、`:23` `KVM_X86_OP_OPTIONAL(vm_destroy)`、`:25` `KVM_X86_OP_OPTIONAL_RET0(vcpu_precreate)`。
  - 第 1 次展开（声明）：`arch/x86/include/asm/kvm_host.h:2015-2019` `DECLARE_STATIC_CALL(kvm_x86_##func, ...)`，三个宏共用；调用写成 `kvm_x86_call(func)`（`:2012`）。
  - 第 2 次展开（定义）：`arch/x86/kvm/x86.c:145-150` `DEFINE_STATIC_CALL_NULL`。
  - 第 3 次展开（校验+更新）：`arch/x86/kvm/x86.c:10001-10016` `kvm_ops_update()`：先 `memcpy(&kvm_x86_ops, ops->runtime_ops, ...)`，再
    ```
    #define __KVM_X86_OP(func) \
    	static_call_update(kvm_x86_##func, kvm_x86_ops.func);
    #define KVM_X86_OP(func) \
    	WARN_ON(!kvm_x86_ops.func); __KVM_X86_OP(func)
    #define KVM_X86_OP_OPTIONAL __KVM_X86_OP
    #define KVM_X86_OP_OPTIONAL_RET0(func) \
    	static_call_update(kvm_x86_##func, (void *)kvm_x86_ops.func ? : \
    					   (void *)__static_call_return0);
    ```
    调用点 `x86.c:10140`（`kvm_x86_vendor_init` 内，在 `hardware_setup` 成功之后）。
  - 同构的第二份：PMU 回调 `arch/x86/include/asm/kvm-x86-pmu-ops.h:2,14-28`（`KVM_X86_PMU_OP`/`_OPTIONAL`），定义 `arch/x86/kvm/pmu.c:87-90`，更新+校验 `pmu.c:93-105`（`WARN_ON(!kvm_pmu_ops.func)` 在其中）。
- **槽位**：厂商模块在 `struct kvm_x86_ops` 实例里填函数指针：`arch/x86/kvm/vmx/main.c:867` `vt_x86_ops`（`.vm_destroy = vt_op(vm_destroy)` :883，`.vcpu_create` :887）、`arch/x86/kvm/svm/svm.c:5128` `svm_x86_ops`；通过 `struct kvm_x86_init_ops`（`kvm_host.h:1989-1995`：`hardware_setup`、`runtime_ops`、`pmu_ops`）交给核心；厂商可在初始化时置 NULL 来取消选填项（`svm.c:5518-5519` 清除 `vcpu_blocking/unblocking`）。
- **不变式 / 唯一写法规则**：
  1. 新回调必须先在 `kvm-x86-ops.h` 登记并声明必填性，才能用 `kvm_x86_call(name)` 调用；
  2. 必填 = `KVM_X86_OP`；可空 = `_OPTIONAL`（调用点要容忍 NULL）；可空且 NULL 时语义为"返回 0" = `_OPTIONAL_RET0`；
  3. 更新发生在"不可回退点"之前，`x86.c:10149-10152` 注释写明此后不要加出错路径；
  4. 厂商 ops 表使用 `__initdata`（`vt_x86_ops __initdata`，main.c:867）。
- **强制手段**：缺宏时 `BUILD_BUG_ON(1)`（编译期）；必填为空时 `WARN_ON`（运行期，**只警告不失败**，加载继续，见 `x86.c:10008`）；类型上由 `DECLARE_STATIC_CALL(..., *(((struct kvm_x86_ops *)0)->func))` 把签名绑定到结构体字段（`kvm_host.h:2016`），字段改名清单就编译不过。**未发现**"结构体里有字段但清单里没登记"的检查——那样的字段只能走直接函数指针。
- **典型实现者**：VMX（`vmx/main.c:867`）、SVM（`svm/svm.c:5128`）、PMU 的 Intel/AMD 实现（经 `kvm_pmu_ops`）。
- **复现计数**：`rg -c "^KVM_X86_OP" kvm-x86-ops.h` = 131；`^KVM_X86_OP\(` = 81、`^KVM_X86_OP_OPTIONAL\(` = 40、`^KVM_X86_OP_OPTIONAL_RET0` = 10（81+40+10 = 131，吻合）。同一"X-macro 清单"手法在本分区出现两处（ops、pmu ops），第三处是 20.9 的 stats 宏族（不同机制）。全树更广泛的 X-macro 不在本分区统计。
- **7.0 现状**：回调名 `enable_virtualization_cpu`/`disable_virtualization_cpu`（:17-18）说明旧名已改；PMU 清单出现 `mediated_load/mediated_put`（pmu-ops.h:27-28），是新增的 mediated PMU 回调。
- **业务类比**（猜想）：策略接口（风控/计价/渠道）的"必填/选填"声明表：一份清单同时生成调用桩、默认实现和注册校验。内核版校验只是 `WARN_ON`；业务版应在启动期直接失败。
- **与其它形状的关系**：20.2 是无校验的默认表；本形状加上"必填性"和校验；20.8 是同类思想用于按键选择的多实例表。
- **置信度**：高。遗留：static call 目标为 NULL 时的确切语义（只读到了 RET0 的显式处理），没有展开 `static_call_update` 对 NULL 的实现。

### 20.4 CPU 能力、勘误与漏洞匹配表（CPU Capability / Match Tables）

- **本质**：用"一行一项"的有类型表描述 CPU 特性/勘误/漏洞，附带匹配条件和启用回调；引擎统一遍历、去重、记录结果。
- **内核里解决的问题**：异构 CPU 上要决定哪些特性可用、哪些勘误需要软件绕过，且结果要被整个内核（含晚启动 CPU）一致使用。
- **骨架**：
  - arm64：`arch/arm64/include/asm/cpufeature.h:352-405` `struct arm64_cpu_capabilities`（`desc`、`capability`、`type`、`matches`、`cpu_enable`、一个 union：`midr_range`/`midr_range_list`/寄存器字段四元组，还有 `match_list`）；`cpufeature.c:1082-1096` `init_cpucap_indirect_list_from_array`（以 `caps->matches == NULL` 为表尾，`WARN` 非法编号和重复登记，`cpucap_ptrs[]` 按能力号建索引）；`:3494` `update_cpu_capabilities(scope_mask)`；`:3661-3669` 冲突时 `cpu_panic_kernel()` 或 `cpu_die_early()`。
  - 作用域/冲突策略：`cpufeature.h:259-277` 作用域 `SCOPE_LOCAL_CPU/SYSTEM/BOOT_CPU`、`PERMITTED_FOR_LATE_CPU`、`PANIC_ON_CONFLICT`；`:226-242` 注释写明晚到 CPU 与系统状态的冲突矩阵；`:294`、`:349` 为预组合类型。
  - x86：`include/linux/mod_devicetable.h:686-696` `struct x86_cpu_id`；`arch/x86/kernel/cpu/match.c:64-87` `x86_match_cpu`（逐字段"ANY 通配"比较，表尾以 `flags & X86_CPU_ID_FLAG_ENTRY_VALID`（`cpu_device_id.h:57`）判断）；`cpu_device_id.h:154-160` `X86_MATCH_VFM`。
- **槽位**：
  - arm64 特性：`cpufeature.c:2530` `arm64_features[]`，如 `{ .desc = ..., .capability = ARM64_HAS_ECV, .type = ARM64_CPUCAP_SYSTEM_FEATURE, .matches = has_cpuid_feature, ARM64_CPUID_FIELDS(ID_AA64MMFR0_EL1, ECV, IMP) }`（:2546-2552）。
  - arm64 勘误：`cpu_errata.c:593` `arm64_errata[]`，条目带 `ERRATA_MIDR_RANGE(MIDR_CORTEX_A57, 0, 0, 1, 2)`（:604-609；宏 `cpu_errata.c:213-215`；底层 `MIDR_RANGE` 在 `cputype.h:283-288`），整表被 `#ifdef CONFIG_ARM64_ERRATUM_xxx` 包围。
  - x86 漏洞表：`common.c:1157-1168` 位掩码、`:1169-1179` `VULNWL*` 宏、`:1181` `cpu_vuln_whitelist[]`、`:1284` `cpu_vuln_blacklist[]`；`:1349-1354` `cpu_matches(table, which)` 返回 `m->driver_data & which`；使用点 `:1468` 等。
  ```
  // arch/x86/kernel/cpu/common.c:1349-1354
  static bool __init cpu_matches(const struct x86_cpu_id *table, unsigned long which)
  {
  	const struct x86_cpu_id *m = x86_match_cpu(table);
  	return m && !!(m->driver_data & which);
  }
  ```
- **不变式 / 唯一写法规则**：
  1. 能力号来自**生成头文件**（见 20.5 的 cpucaps），表项只引用 `ARM64_xxx` 常量；
  2. 每个能力号至多一个表项，多条件用 `match_list` 或 `midr_range_list` 表达，重复会 `WARN`（`cpufeature.c:1091-1094`）；
  3. `cpu_enable` 在所有 CPU（含热插拔 CPU）上调用，函数内需自己判断是否真有能力（`cpufeature.h:357-369`）；
  4. 晚到 CPU 的兼容性必须用 `OPTIONAL_/PERMITTED_FOR_LATE_CPU` 两个标志显式声明（`:226-242`）；
  5. x86 表必须以全零项（`flags` 无 VALID 位）收尾；`driver_data` 承载位掩码。
- **强制手段**：`BUILD_BUG_ON` 约束能力号先后（`cpufeature.c:2280,2299,2336-2337`）；`WARN` 检重；Kconfig 门控的勘误条目；冲突时直接让 CPU 无法启动或 panic；文档 `Documentation/arch/arm64/silicon-errata.rst` 人工维护勘误表（只读了开头，未核对文档与代码一致性，应视为人工同步，无自动检查证据）。
- **典型实现者**：`arm64_features[]`、`arm64_errata[]`、`cpu_vuln_whitelist/blacklist[]`；x86 驱动用法如 `MODULE_DEVICE_TABLE(x86cpu, ...)` 做模块自动加载。
- **复现计数**：`rg -c "\.capability = ARM64_"`：`cpufeature.c` 81、`cpu_errata.c` 42；`rg -c "ERRATA_MIDR_|CAP_MIDR_" cpu_errata.c` 51；x86：`rg -c "X86_MATCH_(VFM|VENDOR|FEATURE|VFM_FEATURE|VENDOR_FAM|VENDOR_FAM_MODEL)[A-Z_]*\(" arch drivers` 总和 723；`rg -c "x86_match_cpu\(" --type c` 总和 95、80 个文件；`rg -l "MODULE_DEVICE_TABLE\(x86cpu" | wc -l` = 48。抽查 3 条：`cpu_vuln_whitelist` 使用（common.c:1468）、`arm64_errata` 条目（:604）、`acpi-cpufreq` 一类驱动（未逐个打开，仅按 `rg -l` 命中数计）。
- **7.0 现状**：x86 以 `X86_MATCH_VFM`（vendor/family/model 合并编码）取代旧的 `X86_MATCH_INTEL_FAM6_MODEL`；表项里出现 `ITS`、`TSA`、`VMSCAPE` 等新漏洞位（common.c:1277-1282），说明这是"随新漏洞不断追加一行"的活表。
- **业务类比**（猜想）：规则表/风控名单：一行 = 匹配条件（范围）+ 结果位掩码，引擎按序匹配取首个命中；晚到成员兼容性对应"会员加入已锁定的配置体系"。填补"规则表"空白。
- **与其它形状的关系**：能力号来自 20.5；`cpu_enable` 的"动作"常是打补丁，对应 20.6。
- **置信度**：高。遗留：x86 `x86_match_cpu` 的"首个命中"语义依赖表内顺序，没有发现顺序检查。

### 20.5 规格文本经脚本生成代码（Spec → Generated Code）

- **本质**：贡献者只改一行文本规格，构建系统用 awk/shell/perl/ASN.1 编译器生成头文件、表或汇编；生成物不入库。
- **内核里解决的问题**：避免手写数千个寄存器位域宏、能力编号、指令属性表；让规格成为唯一事实来源，并在生成阶段做语法检查。
- **骨架（本分区全部实例）**：

  | 输入 | 生成器 | 产物 | 证据 |
  |---|---|---|---|
  | `arch/arm64/tools/cpucaps`（127 行，每行一个能力名，按字母序） | `gen-cpucaps.awk` | `asm/cpucap-defs.h`（`#define ARM64_xxx N` 与 `ARM64_NCAPS`） | `arch/arm64/tools/Makefile:21-23`、`arch/arm64/include/asm/Kbuild:19`、`cpucaps.h:6` |
  | `arch/arm64/tools/sysreg`（4961 行，284 个 `Sysreg` 块 + 15 个 `SysregFields` 块） | `gen-sysreg.awk` | `asm/sysreg-defs.h`（`REG_x`、`SYS_x`、`SYS_x_Op0..Op2`、`x_FIELD_MASK/SHIFT/WIDTH` 等） | `Makefile:24-26`、`gen-sysreg.awk:59-61,189-196`、`Kbuild:20`、`sysreg.h:176` |
  | `arch/x86/lib/x86-opcode-map.txt`（1389 行） | `arch/x86/tools/gen-insn-attr-x86.awk` | `arch/x86/lib/inat-tables.c`（指令属性表） | `arch/x86/lib/Makefile:17-25` |
  | `arch/x86/include/asm/cpufeatures.h` + `.config` | `arch/x86/tools/cpufeaturemasks.awk` | `asm/cpufeaturemasks.h`（编译期特征掩码） | `arch/x86/Makefile:264-276` |
  | `cpufeatures.h`/`vmxfeatures.h` | `arch/x86/kernel/cpu/mkcapflags.sh` | `capflags.c`（`x86_cap_flags[]` 等名称数组） | `arch/x86/kernel/cpu/Makefile:68-76` |
  | `arch/x86/entry/syscalls/syscall_{32,64}.tbl`；`arch/arm64/tools/syscall_{32,64}.tbl` | `scripts/syscalltbl.sh`、`syscallhdr.sh` | `syscalls_*.h` 系统调用表与编号头 | `arch/x86/entry/syscalls/Makefile:8-12,21-22,51-58`、`arch/arm64/kernel/Makefile.syscalls:6` |
  | `crypto/asymmetric_keys/*.asn1`（5 个）、`crypto/*.asn1`（5 个）；全树 15 个 `.asn1` | `scripts/asn1_compiler`（host 程序） | `%.asn1.c`/`%.asn1.h`（BER 解码状态机与动作枚举） | `scripts/Makefile.build:451-456`、`scripts/Makefile:9`、`crypto/asymmetric_keys/x509.asn1:1-12`、`crypto/asymmetric_keys/Makefile:20-35` |
  | `lib/crypto/**/*.pl`（9 个 perlasm） | perl | `*-core.S` 汇编 | `lib/crypto/Makefile:46,200,210,221,297` |
  | 构建层包装头 | `scripts/Makefile.asm-headers` | `asm/xxx.h`（一行 `#include <asm-generic/xxx.h>`） | `Makefile.asm-headers:53-54` |

- **槽位**：规格文本的一行。`cpucaps` 是纯名字行；`sysreg` 是小 DSL（`arch/arm64/tools/sysreg:1-60` 注释给出文法：`Sysreg 名 op0 op1 crn crm op2` … `Res0/Res1/Unkn/Field/Enum … EndSysreg`，`Mapping` 处理 VHE 别名，`SysregFields` 处理共享布局）：
  ```
  # arch/arm64/tools/sysreg（节选）
  Sysreg	MDCCINT_EL1	2	0	0	2	0
  Res0	63:31
  Field	30	RX
  Field	29	TX
  Res0	28:0
  EndSysreg
  ```
- **不变式 / 唯一写法规则**：
  1. 生成头文件不入库（`Kbuild` 的 `generated-y`），不允许手改；
  2. 能力名只能匹配 `^[vA-Z0-9_]+$`（`gen-cpucaps.awk` 的规则），其余一律 `fatal("unhandled statement")`；
  3. `gen-sysreg.awk` 用块栈做嵌套检查（`block_push/block_pop/expect_fields`，`:7-45`），错误位置带行号并 `exit 1`；
  4. 生成物是引用端的唯一入口：`SYS_FIELD_GET/PREP(reg, field, val)`（`sysreg.h:1254-1260`）用生成的 `reg_field_MASK` 拼名，arm64 有 77 处使用。
- **强制手段**：生成器语法检查（构建失败）；`Makefile` 依赖关系保证规格变更必重生成；x86 另有 `posttest`（`arch/x86/tools/Makefile:19-30`：用 `objdump` 反汇编 vmlinux 再喂 `insn_decoder_test`，并跑 `insn_sanity -m 1000000`）——这是"生成表与真实指令流"的一致性验证。
- **典型实现者**：上表。
- **复现计数**：本分区 8 类生成链（上表）；全树 `.asn1` 15 个（`rg --files -g '*.asn1' . | wc -l`）。
- **7.0 现状**：cpucaps/sysreg 生成链是近年 arm64 的主干做法，`sysreg` 持续吸收手写宏。
- **业务类比**（猜想）：数据字典/枚举/状态码规格表 → 生成枚举常量、字段掩码、校验器；BA 只改规格行。直接填补"对外接口版本演进"和"数据字典同构"。
- **与其它形状的关系**：为 20.4 提供能力号；为 20.6 提供 `alternative_has_cap_*` 的键；`inat` 表与 KVM 模拟器的 `opcode_table[]`（见"种子假设核对" #9）不是同一条链。
- **置信度**：高。遗留：没有逐个打开所有生成 awk 的错误检查逻辑，仅 `gen-cpucaps.awk` 与 `gen-sysreg.awk` 的头部。

### 20.6 启动期按能力位给代码打补丁（Alternatives Patching）

- **本质**：在源码处同时写"旧指令/新指令/所需特征位"，链接器收集成表，启动期按实际 CPU 特征把旧指令原地改写。
- **内核里解决的问题**：同一个内核镜像要在有/无某指令集扩展的 CPU 上都最优，又不想在热路径上做运行期分支。
- **骨架**：
  - x86：`arch/x86/include/asm/alternative.h:68-78` `struct alt_instr`（`instr_offset`、`repl_offset`、`cpuid:16`+`flags:16`）；`:217` `ALTERNATIVE(oldinstr, newinstr, ft_flags)`（同文件还有 `ALTERNATIVE_2`(:222)、`_3`(:229)、`alternative()`(:246)）；`arch/x86/kernel/alternative.c:680` `apply_alternatives(start, end)`（注释：按扫描顺序"后来的可覆盖先前的"，用于 memcpy/memset 等），`:2434` 在启动路径调用。
  - arm64：`arch/arm64/include/asm/alternative-macros.h:88` `ALTERNATIVE_CB`，`:227,249` `alternative_has_cap_likely/unlikely`（以能力编号为键，基于 20.4/20.5 的 cpucaps）；`arch/arm64/kernel/alternative.c:259,273` `apply_alternatives_all`、`apply_boot_alternatives`；`:299` `alt_cb_patch_nops`。
  - arm64 能力文档规定"打补丁是批量延后执行，且只在能力 finalise 之后"（`cpufeature.h:195-205` 第 4 点）。
- **槽位**：调用点一行宏，如 `arch/x86/kernel/alternative.c:2375` 的 `ALTERNATIVE("", "lea %[mem], %%" _ASM_ARG1 "; call __alt_reloc_selftest;", X86_FEATURE_ALWAYS)`（这是自测用例）；arm64 里写成 `alternative_has_cap_likely(ARM64_xxx)`。
- **不变式 / 唯一写法规则**：
  1. 新旧指令长度由框架填充/对齐，宏负责段与表项；
  2. 键必须是已有的特征位/能力编号（x86 `X86_FEATURE_*`，arm64 `ARM64_*`）；
  3. 打补丁只在启动期、能力确定之后一次完成（x86 :2434；arm64 `cpufeature.h:195-205`）；
  4. 补丁期间 KASAN 被关掉（`alternative.c:688-696` 注释）。
- **强制手段**：特征位常量编译期检查（arm64 经生成头文件）；`alternative.c:2375` 的自测；无法在运行期再次改写（所在段 `__init`/`__init_or_module`）。
- **典型实现者**：x86 `alternative.c`；arm64 `alternative.c`；其它体系结构（powerpc、riscv、s390 等）各有同名机制。
- **复现计数**：`rg -l "ALTERNATIVE" arch | awk -F/ '{print $2}' | sort | uniq -c`：arm64 22、loongarch 7、m68k 8、parisc 6、powerpc 241、riscv 31、s390 12、x86 39（均为文件数）；arm64 能力查询 `alternative_has_cap|cpus_have_cap|...` 共 224 处。
- **7.0 现状**：arm64 的 `cpus_have_final_cap`/`alternative_has_cap_*` 已成为能力查询主要方式（取代运行期位图判断）。
- **业务类比**（猜想）：功能开关"启动时冻结"：配置确定后把热路径上的 if 折叠掉。对 Java 业务而言近似"构建期按配置选实现"，不是真的字节码改写，类比度偏低。
- **与其它形状的关系**：是 20.4 的下游（能力位的消费者）；与 20.1 同属"按能力选择"，但时间点不同。
- **置信度**：中高。遗留：没有深入 `apply_alternatives` 的指令对齐/填充细节。

### 20.7 KVM 能力发现 + 显式启用 + 评审清单（Capability Discovery and Opt-In）

- **本质**：用户态通过 `KVM_CHECK_EXTENSION` 询问某能力是否/如何可用，通过 `KVM_ENABLE_CAP` 显式打开；评审清单把"可发现、默认关、可保存恢复、可测试"写成规则。
- **内核里解决的问题**：API 要多年向后兼容，同一个内核上不同体系结构/硬件支持不同，用户态（QEMU 等）必须能探测，且新行为不能悄悄改变旧客户的行为。
- **骨架**：
  - 发现：`virt/kvm/kvm_main.c:5365-5367`（VM 级）与 `:5543-5545`（系统级）`case KVM_CHECK_EXTENSION` 调 `kvm_vm_ioctl_check_extension_generic`；其内部 `switch (arg)` 以 `#ifdef CONFIG_HAVE_KVM_*` 门控 case（如 `:4900-4925`），未知交体系结构函数。
  - 启用：`kvm_main.c:5031` `kvm_vm_ioctl_enable_cap_generic`；`:5167-5174` ioctl 入口；`:5065-5068` 对 `KVM_CAP_DIRTY_LOG_RING*` 先 `check_extension_generic`、失败则 `-EINVAL`（**启用必先可发现**）；x86 侧 `arch/x86/kvm/x86.c:6723-6731` `kvm_vm_ioctl_enable_cap` 先 `if (cap->flags) return -EINVAL;`；文档 `Documentation/virt/kvm/api.rst:1470-1483`（"Not all extensions are enabled by default"，"To check if a capability can be enabled, the KVM_CHECK_EXTENSION ioctl should be used"）。
  - 评审清单：`Documentation/virt/kvm/review-checklist.rst`（见"特别问题"第 4 条逐条归纳）。
- **槽位**：新增 `KVM_CAP_xxx` 常量（`include/uapi/linux/kvm.h`，242 个定义），在 check_extension 中返回支持度/参数，必要时在 enable_cap 中接收 `args[4]`；在 `api.rst` 写文档。
- **不变式 / 唯一写法规则**：
  1. 新 API 必须文档化且可被 `KVM_CHECK_EXTENSION` 发现（review-checklist.rst:12-14）；
  2. 新特性默认关，需用户态显式请求；性能优化可默认开（:18-19）；
  3. `KVM_ENABLE_CAP` 的 `flags` 必须为 0（api.rst 说明、x86.c:6728-6729），为未来扩展保留；
  4. 能请求启用的能力，其 check 返回值同时是"允许的选项掩码"（kvm_main.c:5035-5046 用 `KVM_DIRTY_LOG_MANUAL_CAPS` 校验 `args[0]`）。
- **强制手段**：评审清单与 selftests（`tools/testing/selftests/kvm`，清单:46-52）；运行期参数校验；没有自动检查"每个 `KVM_CAP_` 都有文档"（未找到）。
- **典型实现者**：`kvm_main.c` 的 dirty ring、`HALT_POLL`；`x86.c` 的 `KVM_CAP_DISABLE_QUIRKS2`（:6732-6739，用 `kvm_caps.supported_quirks` 做白名单）、`KVM_CAP_SPLIT_IRQCHIP`（:6741）。
- **复现计数**：`rg -c "^\s*case KVM_CAP_" arch/x86/kvm/x86.c virt/kvm/kvm_main.c` = 127 / 32；`rg -c "define KVM_CAP_" include/uapi/linux/kvm.h` = 242。抽查 3 条：dirty ring（kvm_main.c:5065）、HALT_POLL（:5048）、DISABLE_QUIRKS2（x86.c:6732），均为真实的"能力号 + 启用"。
- **7.0 现状**：`KVM_CAP_DISABLE_QUIRKS2` 与 `supported_quirks` 白名单是"行为变更要可选择退回"的近期做法。
- **业务类比**（猜想）：对外 API 的版本/特性协商：客户端先查询能力，再显式 opt-in；新特性默认关。直接填补"对外接口的版本演进"空白。
- **与其它形状的关系**：与 20.1 同构，但发生在运行期、面向外部调用方；与 20.9 一起构成 KVM 对用户态的"自描述"接口。
- **置信度**：高。

### 20.8 KVM 设备 ops 与区间 IO 总线（Keyed Device Registry / Range Bus）

- **本质**：两个小注册表：`kvm_device_ops` 按设备类型号注册，`kvm_io_bus` 按 [地址, 长度] 区间注册，core 统一创建/分发/销毁，实现者只填 ops。
- **内核里解决的问题**：VM 里要挂各种内核态模拟设备（中断控制器、VFIO 等）和 MMIO/PIO 处理器，需要统一的生命周期、锁和并发语义。
- **骨架**：
  - 设备：`include/linux/kvm_host.h:2319-2360` `struct kvm_device_ops`（`name`、`create`、`init`、`destroy`、`release`、`set_attr`、`get_attr`、`has_attr`、`ioctl`、`mmap`；注释规定 `create` 持 `kvm->lock`、`init` 在锁外、`destroy` 负责释放 dev、`release` 是 fd 关闭时的替代路径）；`virt/kvm/kvm_main.c:4786-4791` `kvm_device_ops_table[KVM_DEV_TYPE_MAX]`；`:4793-4802` `kvm_register_device_ops`（越界 `-ENOSPC`、重复 `-EEXIST`）；`:4811-4880` `kvm_ioctl_create_device`（`array_index_nospec` 防推测、`create` 直接调用无 NULL 检查、`init/release/destroy` 均先判 NULL）；`:4731-4752` `kvm_device_ioctl` 把 `KVM_SET/GET/HAS_DEVICE_ATTR` 分发到 ops，未识别的 ioctl 才交 `ops->ioctl`，缺则 `-ENOTTY`。
  - 总线：`include/kvm/iodev.h:17-29` `struct kvm_io_device_ops`（`read`、`write`、`destructor`）；`:43-56` 包装函数在槽位为空时返回 `-EOPNOTSUPP`；`include/linux/kvm_host.h:214-221` `enum kvm_bus`（MMIO、PIO、VIRTIO_CCW_NOTIFY、FAST_MMIO、IOCSR）；`kvm_main.c:5795` `kvm_io_bus_cmp`、`:5825-5845` 二分查找 + 向前回退找首个匹配，`:5977-6018` `kvm_io_bus_register_dev`：`lockdep_assert_held(&kvm->slots_lock)`（:5984），新数组按序插入（:6005-6008），`rcu_assign_pointer` 发布并 `call_srcu` 释放旧数组（:6014-6015）。
- **槽位**：
  ```
  // 填 ops 表（形式；各体系结构实现在 vgic-kvm-device.c、vgic-its.c、s390 等）
  static const struct kvm_device_ops xxx_ops = { .name = "...", .create = ..., .destroy = ..., .set_attr = ..., ... };
  // 初始化时注册：kvm_register_device_ops(&xxx_ops, KVM_DEV_TYPE_xxx);
  ```
  设备实现者还要在 uapi 里新增 `KVM_DEV_TYPE_*`。
- **不变式 / 唯一写法规则**：
  1. `create` 在 `kvm->lock` 下，重活放 `init`；
  2. `destroy` 负责释放；若提供了 `release`，则 fd 关闭时只调 `release`，之后不再调 `destroy`（kvm_host.h:2346-2351）；
  3. 总线数组是写时复制 + SRCU：写者持 `slots_lock`，读者无锁；
  4. 注册表项重复即失败（`-EEXIST`）。
- **强制手段**：`lockdep_assert_held`；`array_index_nospec`；SRCU 发布；类型（const ops）；无编译期检查"create 非空"（缺失将 NULL 解引用，**属必填但无校验**）。
- **典型实现者**：`arch/arm64/kvm/vgic/vgic-kvm-device.c`（2 处注册）、`arch/riscv/kvm/aia.c`、`arch/loongarch/kvm/intc/*.c`（3 处）、`virt/kvm/vfio.c`、`arch/s390/kvm/kvm-s390.c`。
- **复现计数**：`rg -c "kvm_register_device_ops\(" --type c .` 总和 14（含定义与头文件声明各 1，即 12 处调用者，8 个文件）；`rg -c "struct kvm_device_ops \w+ *=" .` 13；`rg "kvm_io_bus_register_dev\(" --include=*.c` 21 行（含定义 1，即 20 处调用者）。
- **7.0 现状**：`enum kvm_bus` 新增 `KVM_IOCSR_BUS`（LoongArch）；device ops 新增了 `mmap` 槽位（kvm_host.h:2359）。
- **业务类比**（猜想）：按类型编码注册的处理器注册表 + 区间/规则匹配：如"按金额区间/渠道码选择处理器"。生命周期钩子（create/init/destroy/release）与"对象生命周期"空白对应。
- **与其它形状的关系**：与 20.3 对比：device ops 的必填项没有校验，io ops 用"空槽位返回 `-EOPNOTSUPP`"取代必填。
- **置信度**：高。

### 20.9 自描述统计声明表（Self-Describing Stats Table）

- **本质**：统计项只声明一次（名字、类型、单位、基数、指数、大小），内核据此生成"header + 描述块 + 数据块"的二进制接口，用户态无需硬编码字段。
- **骨架**：`include/linux/kvm_host.h:1947-1955` `STATS_DESC_COMMON`（`BUILD_BUG_ON_ZERO` 校验 type/unit/base 不越出掩码）；`:1981` `STATS_DESC(SCOPE, ...)` 以 `SCOPE##_STATS_DESC` 拼接选择 VM/VCPU/泛型；`:1984-2031` 一组便捷宏（`COUNTER`、`ICOUNTER`、`PCOUNTER`、`IBOOLEAN`、`TIME_NSEC`、`LINHIST_*`、`LOGHIST_*`）；uapi `include/uapi/linux/kvm.h:1557-1564` `struct kvm_stats_header`、`:1603` `struct kvm_stats_desc`；读取 `virt/kvm/binary_stats.c:52` `kvm_stats_read`。
- **槽位**：每个体系结构提供 `kvm_vm_stats_desc[]`、`kvm_vcpu_stats_desc[]` 与 header，如 `arch/x86/kvm/x86.c:246-259`（`STATS_DESC_COUNTER(VM, mmu_shadow_zapped)` 等，首项 `KVM_GENERIC_VM_STATS()` 引入通用统计）、`:262-270`（header 的 `num_desc = ARRAY_SIZE(...)`、各 offset 由 `sizeof` 算出）。
- **不变式 / 唯一写法规则**：1. 描述表项的 `offset` 来自 `offsetof(struct kvm_vm_stat, stat)`（kvm_host.h:1957-1963），声明名与结构体字段同名；2. 一律用宏，不手写初始化；3. 描述块只需读一次，之后读数据块（api.rst:5977-5979）。
- **强制手段**：`offsetof` 使字段改名即编译错误；`BUILD_BUG_ON_ZERO` 检查标志位；`ARRAY_SIZE` 保证 header 与表同步。
- **典型实现者**：x86、arm64、riscv 等各体系结构的 `kvm_vm_stats_desc`（8 个文件）。
- **复现计数**：`rg -c "STATS_DESC\w*\(" arch virt` 总和 271；`rg -l "kvm_vm_stats_desc\[\]" arch virt | wc -l` = 8。
- **业务类比**（猜想）：对外指标/审计字段的"元数据 + 数据"自描述接口：指标声明表一次声明，监控端自动发现。
- **与其它形状的关系**：与 20.5 思路同源（声明一次、派生多处），但派生发生在 C 宏与二进制布局而不是脚本。
- **置信度**：中高。遗留：没有读 `kvm_main.c` 里用同一张表驱动 debugfs 的代码。

### 20.10 算法注册、优先级选择与注册即自测（Registry + Priority Selection + Register-then-Test）

- **本质**：算法以名字+驱动名+优先级注册；注册时先挂一个"larval 占位对象"并后台跑已知答案测试，通过才发布；查找者遇到占位对象就等待；同名多实现按优先级择优。
- **内核里解决的问题**：同一个算法（如 `sha256`）有通用 C、体系结构汇编、硬件加速多个实现，调用方只写名字；必须保证只有通过自测的实现可见，FIPS 下失败不可接受。
- **骨架**（完整流程，带行号）：
  1. **注册入口** `crypto/algapi.c:431` `crypto_register_alg`：先 `crypto_check_alg`（`:32`，检查名字非空、alignmask 是 2 的幂减一、blocksize 上限、`cra_priority >= 0`；FIPS 下模块签名未通过直接 `panic`，`:25-30`），再在 `crypto_alg_sem` 写锁内调 `__crypto_register_alg`（`:302`）。
  2. **名字冲突检测**：`__crypto_register_alg` 遍历已有算法，名字/驱动名交叉重复则 `-EEXIST`（`:314-329`）。
  3. **larval 占位**：`crypto_alloc_test_larval`（`:274-300`）——若 `CONFIG_CRYPTO_SELFTESTS` 未开或算法带 `CRYPTO_ALG_INTERNAL`，不要测试（`:278-280`）；否则用 `crypto_larval_alloc`（`api.c:104`）建占位，`larval->adult` 指向真算法，`cra_driver_name` 复制自真算法（所以 `crypto_is_test_larval` 靠 `cra_driver_name[0]` 判断，`internal.h:209-212`）。`:342-346` 把真算法的 `CRYPTO_ALG_TESTED` 标志清除（注释 "No cheating!"）并把 larval 加入全局列表；无需测试时直接置 `TESTED` 并 `crypto_alg_finish_registration`（`:347-350`）。
  4. **启动测试时机**：`crypto_register_alg` 里 `test_started = crypto_boot_test_finished()`（`:459`）；内建算法在 `late_initcall` 的 `crypto_start_tests`（`:1054-1090`，`:1114` 注册）里集中补跑（`:1062` 先 `set_crypto_boot_test_finished`），之后注册的立即 `crypto_schedule_test`。
  5. **派发**：`api.c:172-179` `crypto_schedule_test` 经 `crypto_probing_notify(CRYPTO_MSG_ALG_REGISTER, larval->adult)`，`algboss.c:220-231` `cryptomgr_notify` 路由到 `cryptomgr_schedule_test`（`:187`）起内核线程 `cryptomgr_test`（`:173-185`）。
  6. **测试**：`cryptomgr_test` 调 `alg_test(driver, alg, type, CRYPTO_ALG_TESTED)`（`algboss.c:179`），`alg_test` 在 `testmgr.c:5704`，之后 `crypto_alg_tested(param->driver, err)`（`algboss.c:181`）。
  7. **标记**：`algapi.c:359` `crypto_alg_tested`：按 `cra_driver_name` 在列表里找到 larval（`:368-376`），置 `DEAD`（`:382`）；`err == -ECANCELED` 设 `CRYPTO_ALG_FIPS_INTERNAL`（`:388-389`）；`err != 0` 直接 `goto complete`（**不置 TESTED**，真算法留在列表但永远不可被普通查找选中）；`err == 0` 置 `TESTED`（`:395`）并 `crypto_alg_finish_registration`（`:397`）。
  8. **唤醒等待者**：`:401` `complete_all(&test->completion)`，`:405` 释放 larval。
  9. **查找侧**：`api.c:253-288` `crypto_alg_lookup` 默认给 type/mask 加 `CRYPTO_ALG_TESTED`；若只有未通过的实现则返回 `-ELIBBAD`（`:277-283`）；命中 larval 时进入 `crypto_larval_wait`（`:201`），`wait_for_completion_killable_timeout(&larval->completion, 60 * HZ)`（`:213-214`），超时 `-ETIMEDOUT`，等到后检查 `TESTED` 与 `FIPS_INTERNAL`，不满足则 `-EAGAIN`（`:233-246`）。启动期尚未跑测试时，等待者自己 `crypto_start_test` 提前触发（`:181-199,208-209`）。
  10. **择优**：`api.c:58-92` `__crypto_alg_lookup`：`driver_name` 完全相等立即胜出（`exact`，`:75,88`）；否则按 `cra_name` 取 `cra_priority` 最大者（`:76-77`）。`algapi.c:245-272` `crypto_alg_finish_registration` 把同名且（驱动名不同且优先级更低）的旧算法的依赖实例级联移除（见 20.11）。
- **测试向量与算法名的绑定**：`testmgr.c:140-158` `struct alg_test_desc { alg, generic_driver, test, fips_allowed, suite(union) }`；`:4061` `alg_test_descs[]` 按 `alg`（即 `cra_name`）字母序（约 232 项），每项如
  ```
  // crypto/testmgr.c:4062-4069
  { .alg = "adiantum(xchacha12,aes)",
    .generic_driver = "adiantum(xchacha12-lib,aes-lib)",
    .test = alg_test_skcipher,
    .suite = { .cipher = __VECS(adiantum_xchacha12_aes_tv_template) } },
  ```
  `alg_find_test`（`:5672`）对 `cra_name` 与 `cra_driver_name` **各二分一次**（`alg_test` 内，`:5735`），命中则调 `.test`；`alg_test_skcipher`（`:3214`）用 `crypto_alloc_skcipher(driver, ...)` 按驱动名分配 tfm 并分别 encrypt/decrypt 向量；`alg_test_null` 用于无向量的条目（`.test = alg_test_null`，如 `:4120`）；向量数组放 `testmgr.h`（`*_tv_template`）。`CRYPTO_ALG_TYPE_CIPHER` 单块密码改用 `ecb(%s)` 名字找测试项（`:5720` `snprintf(nalg, ..., "ecb(%s)", alg)`）。
- **失败后果**：`testmgr.c:5756-5775` `test_done`：`rc != 0` 且 `fips_enabled` → `fips_fail_notify(); panic("alg: self-tests for %s (%s) failed in fips mode!\n", ...)`（`:5759-5761`）；非 FIPS → `pr_warn` + `WARN`（`rc != -ENOENT`）；算法留在列表但不可用（上述步骤 7、9）。无测试项（`notest:` `:5776`）：打印 "No test for"，若带 `FIPS_INTERNAL` 则返回 `-ECANCELED`（`alg_fips_disabled`，`:5697`），否则返回 0 即放行。FIPS 模式下 `!fips_allowed` 的算法也返回 `-ECANCELED`/`-EINVAL`（即在 FIPS 下被禁用而不是 panic）。
- **槽位**（贡献者填什么）：
  ```
  // 实现者：crypto/skcipher.c:718-728 的注册入口只做校验+委托
  int crypto_register_skcipher(struct skcipher_alg *alg)
  {  err = skcipher_prepare_alg(alg); if (err) return err;
     return crypto_register_alg(&alg->base); }
  ```
  实现者填 `skcipher_alg`（`setkey/encrypt/decrypt/export/import`、`base.cra_name/cra_driver_name/cra_priority/cra_blocksize/cra_module` 等）；同时在 `testmgr.c` 的 `alg_test_descs[]` 新增一项、在 `testmgr.h` 增加向量。
- **不变式 / 唯一写法规则**：
  1. `cra_name` 是调用方使用的通用名，`cra_driver_name` 必须全局唯一，通常含实现后缀（如 `sha256-lib`，`crypto/sha256.c:338-339`）；
  2. 优先级约定：通用 C 实现 100–300 之间，硬件/汇编更高（`sha256-lib` 为 300，`crypto/sha256.c:340`）；`Documentation/crypto/architecture.rst:106-110` 说明按最高优先级选用；
  3. `skcipher_prepare_alg` 的规则：`ivsize`/`chunksize` 上限为 `PAGE_SIZE/8`（`skcipher.c:678-681`）；`statesize` 非零时 `import` 和 `export` 必须成对，否则 `-EINVAL`（`:706-710`）；无状态则自动填 `skcipher_noimport/noexport`；
  4. 注册和注销必须配对，注销时 `refcount` 应为 1（`algapi.c:503` 的 `WARN_ON(!alg->cra_destroy && refcount != 1)`）；
  5. `alg_test_descs[]` 必须字母序且无重复（`testmgr.c:5629-5648` `alg_check_test_descs_order`，`WARN_ON`；因为 `alg_find_test` 用二分）。
- **强制手段**：注册期结构校验（`crypto_check_alg`、`skcipher_prepare_alg`）；注册即自测（含 `fuzz_iterations` 随机一致性比对，`CONFIG_CRYPTO_SELFTESTS_FULL`，`testmgr.c:48-57`）；FIPS 下 panic；表序 `WARN_ON`；`notests` 模块参数可关闭（`:44-46`，但 FIPS 下无效，`:5710` `!fips_enabled && notests`）。
- **典型实现者**：`crypto/sha256.c`（shash 包装库实现）、`crypto/cbc.c`（模板）、各硬件驱动（`drivers/crypto/**`，经 engine，见 20.12）。
- **复现计数**：`rg -c "crypto_register_(alg|skcipher|aead|ahash|shash|akcipher|kpp|scomp|acomp|rng|sig|lskcipher)s?\(" --glob '*.c' .` 总和 282；`rg -l` 同样模式 168 个 .c 文件；`rg -c '^\s+\.alg = "' crypto/testmgr.c` = 232。抽查 3 条：`crypto/skcipher.c:718`（真实注册入口）、`testmgr.c:4062`（描述项）、`crypto/sha256.c:338`（真实注册结构），均非误匹配。
- **7.0 现状**：测试开关为 `CONFIG_CRYPTO_SELFTESTS`（未开时 `alg_test` 是 `testmgr.c:64` 的"perfect nop"，同时 larval 机制也被绕过，`algapi.c:278-280`）；`generic_driver` 字段出现 `-lib` 后缀，说明通用实现已改由 `lib/crypto` 提供（见 20.14）；`lskcipher`、`sig` 等新类型已有注册入口。
- **业务类比**（猜想）：按 key 选择实现的注册表（内核最直接地填了这个空白），加上"注册即验收"：新渠道/新计价策略注册时必须附带用例并通过，才可被选中；同名多实现按优先级择优。
- **与其它形状的关系**：是 20.11、20.12 的基础；larval 是"占位对象 + 条件变量"的一种具体做法；与 20.13 的 hypervisor 择优相比，这里的优先级是实现者自报的静态数字。
- **置信度**：高。遗留：larval 在 `test_started == false` 与启动期并发的交互我只读了主路径；`testmgr.c` 的相关行号已用 Grep 核对（5710、5720、5735）。

### 20.11 模板实例化与依赖级联（Template Instantiation + Spawn Cascade）

- **本质**：`cbc(aes)` 这样的名字被解析为"模板名 + 参数列表"，模板的 `create` 回调抓取下层算法、组装并注册一个新实例；实例与其依赖的下层算法之间记录 spawn 依赖，下层被更优算法取代时级联移除实例。
- **骨架**：
  - 查找失败时走 `api.c:338-369` `crypto_alg_mod_lookup`：建 larval → `crypto_probing_notify(CRYPTO_MSG_ALG_REQUEST, larval)`（`:358`）→ `algboss.c:75-171` `cryptomgr_schedule_probe`（`:75-150` 内解析名字：`isalnum`/`-`/`_` 取模板名，要求紧跟 `(`，按括号嵌套深度切参数，`param->tb[]` 数组）→ 线程 `cryptomgr_probe`（`:50-73`）：`crypto_lookup_template`（:56）→ `do { err = tmpl->create(tmpl, param->tb); } while (err == -EAGAIN && !signal_pending(current));`（:60-62），最后把 `err` 写入 `larval->adult` 并 `complete_all`（:67-69）。
  - 模板注册 `algapi.c:535-556` `crypto_register_template`（重复 `-EEXIST`），批量版 `:559-574` 失败回滚。
  - 依赖级联：`algapi.c:245-272` `crypto_alg_finish_registration`；`crypto_remove_spawns`（深度优先遍历 `cra_users` 树，`algapi.c:165-243`）。
- **槽位**：`crypto/cbc.c:137-187` 的完整模板：`crypto_cbc_create`（用 `lskcipher_alloc_instance_simple` 抓取下层、校验 `is_power_of_2(blocksize)`、`statesize` 为 0，填 `encrypt/decrypt`，`lskcipher_register_instance`），`struct crypto_template crypto_cbc_tmpl = { .name = "cbc", .create = crypto_cbc_create, .module = THIS_MODULE }`（`cbc.c:166-170`），`module_init` 注册，`MODULE_ALIAS_CRYPTO("cbc")` 使 `request_module("crypto-cbc")` 能自动加载（`api.c:303` `request_module("crypto-%s", name)`）。
- **不变式 / 唯一写法规则**：1. 模板名与 `MODULE_ALIAS_CRYPTO` 同名；2. `create` 出错必须 `inst->free(inst)` 释放（cbc.c 的 `out_free_inst`）；3. `create` 返回 `-EAGAIN` 可被重试；4. 实例的下层依赖必须经 spawn 抓取，不能直接持有算法指针（才能被级联管理）。
- **强制手段**：类型（`lskcipher_instance`/`skcipher_instance` 的 simple 帮助函数收敛样板）；`BUG_ON`（`algapi.c` 的 spawn 遍历里 `BUG_ON(&inst->alg == alg)`（`algapi.c:203`））；自测对实例名同样生效（如 `testmgr.c` 的 `authenc(hmac(md5),cbc(des3_ede))` 项）。
- **典型实现者**：`crypto/cbc.c`、`crypto/hmac.c`（本次未读）、`crypto/authenc.c` 等。
- **复现计数**：`rg -c "^\s*\.create = " crypto` 总和 42；`rg -l "crypto_register_template\(s?" crypto lib arch drivers | wc -l` = 21。
- **7.0 现状**：`cbc` 现在是 `lskcipher` 模板（线性 skcipher），不再是 `skcipher` 模板；`testmgr` 里的实例 `generic_driver` 名已引用 `*-lib` 库实现。
- **业务类比**（猜想）：由配置字符串/表达式（"限流(重试(支付渠道A))"）组合装饰器链；装饰器工厂注册；底层策略被替换时自动失效上层组合。对应"槽位上的权限钩子/配额"类装饰的组合方式。
- **与其它形状的关系**：建立在 20.10 的注册/查找之上；级联淘汰是"注册更优者导致依赖者重建"的另一半。
- **置信度**：高（组合流程）；中（spawn 遍历细节，只读了 `crypto_remove_spawns` 的后半部）。

### 20.12 统一异步请求对象与硬件请求队列泵（Async Request + Engine Pump）

- **本质**：所有 skcipher 实现（同步软件、异步硬件）共用一个请求对象 `skcipher_request` 与一个返回码协议；硬件驱动借 `crypto_engine` 获得串行请求队列和泵线程。
- **骨架**：
  - 请求：`include/crypto/skcipher.h:40-51`（`cryptlen`、`iv`、`src`、`dst`、`struct crypto_async_request base`、尾部 `__ctx[]`）；`include/linux/crypto.h:188-195` `struct crypto_async_request`（`complete` 回调、`data`、`tfm`、`flags`）；`CRYPTO_TFM_REQ_MAY_BACKLOG`（`crypto.h:152`）。
  - 协议：实现返回 `-EINPROGRESS`（已排队，完成时回调）或 `-EBUSY`（积压队列已满但已受理，仅 MAY_BACKLOG 时），否则同步返回结果；调用方用 `crypto_wait_req(err, &wait)`（`crypto.h:381-393`：对 `-EINPROGRESS`/`-EBUSY` 等待 `completion` 并取 `wait->err`）把异步接口转成同步使用。
  - 泵：`crypto/crypto_engine.c:70-135` `crypto_pump_requests`：自旋锁下检查是否已有在途请求（`!retry_support && cur_req` 则退出，:82-83）；队列空则在内核线程里做 `busy` 收尾（:86-97）；取 backlog 与下一请求（:104-105）；解锁后 `op->do_one_request(engine, async_req)`（:124）；`ret < 0` 时按 `retry_support` 与 `-ENOSPC` 决定重排队或完成（:127-148）。入队 `crypto_transfer_request`（:188）→ `crypto_enqueue_request` + 触发 `kthread_queue_work`（:202-205）；完成 `crypto_finalize_request`（:37-58）。
- **槽位**：驱动在算法结构里嵌入 `struct crypto_engine_op`（`include/crypto/engine.h:24-27` 只有 `do_one_request`），例如 `struct skcipher_engine_alg { struct skcipher_alg base; struct crypto_engine_op op; }`（`engine.h:49-52`）；用 `crypto_engine_register_skcipher`（`crypto_engine.c:614`）注册；`encrypt` 里调 `crypto_transfer_skcipher_request_to_engine`（:281），`do_one_request` 里提交硬件，完成时调 `crypto_finalize_skcipher_request`（:350）。
- **不变式 / 唯一写法规则**：1. 无重试能力的硬件一次只能在途一个请求（`cur_req`）；2. 请求完成必须调 finalize，由引擎调用 `complete` 回调并拉起下一次泵送；3. 同类请求类型（aead、akcipher、hash、kpp、skcipher）各有一对 transfer/finalize，实现几乎同形（:229-354）。
- **强制手段**：类型（`container_of(async_req->tfm->__crt_alg, struct crypto_engine_alg, base)`，:121）；自测对同步与异步路径使用同一套向量，且 `testmgr` 要求回调语义正确（`crypto_wait_req`）；`dev_err` 记录硬件失败。
- **典型实现者**：`drivers/crypto/omap-aes.c`、`omap-des.c`、`caam/jr.c`、`ti/dthev2-common.c`、`aspeed/aspeed-acry.c` 等 22 个驱动文件（`rg -l "crypto_engine_alloc_init" drivers | wc -l` = 22）。
- **7.0 现状**：engine 注册改为 `crypto_engine_register_*`（算法包装结构含 `op`），取代旧的 `.do_one_request` 挂在 `struct crypto_engine_ctx` 的方式——此"取代"是根据当前头文件结构推断，未与旧版对照。
- **业务类比**（猜想）：统一的异步任务对象 + 回调 + 背压协议（`EINPROGRESS`/`EBUSY`）：同步与异步实现共用一个接口，队列泵负责串行与背压。填补"配额与背压"空白：`MAY_BACKLOG` 是内核给的一个具体写法。
- **与其它形状的关系**：是 20.10 注册的"算法类型"之一的运行期半边；与 20.8 的 SRCU/RCU 并发策略不同，这里是单队列串行。
- **置信度**：高。

### 20.13 试探链与择优探测（Probe Chain / Best-Pick Detection）

- **本质**：一张有序候选表，每项有一个"探测/解析"回调；三种判定语义——第一个成功胜出、直到不返回"不是我的格式"、全部探测后取最高优先级。
- **骨架/槽位**：
  - **第一个成功者胜**：`arch/x86/kernel/apic/probe_64.c:17-29` `x86_64_probe_apic`：`for (drv = __apicdrivers; ...) if ((*drv)->probe && (*drv)->probe()) { apic_install_driver(*drv); break; }`；表由链接段 `.apicdrivers` 汇聚（`arch/x86/kernel/vmlinux.lds.S:317-320`），登记宏 `apic_driver(sym)`（`arch/x86/include/asm/apic.h:352-355`）；注释 `apic.h:348-351`："probed based on how they are listed in the .apicdrivers section. So the order is important and enforced by the ordering of different apic driver files in the Makefile"。`default_acpi_madt_oem_check`（probe_64.c:31-41 起）同样的循环用 `acpi_madt_oem_check`。
  - **直到不返回 `-EBADMSG`**：`crypto/asymmetric_keys/asymmetric_type.c:399-421` `asymmetric_key_preparse`：`ret = -EBADMSG; list_for_each_entry(parser, ...) { ret = parser->parse(prep); if (ret != -EBADMSG) break; }`；注册 `:627-651`（按名字去重 `-EEXIST`，`list_add_tail` 保序）；实现者 `crypto/asymmetric_keys/x509_public_key.c:254`、`pkcs8_parser.c:168`；接口 `include/keys/asymmetric-parser.h:18-30`。
  - **探测后择优**：`arch/x86/kernel/cpu/hypervisor.c:29-51` 候选表 `hypervisors[]`（Xen PV/HVM、VMware、Hyper-V、KVM、Jailhouse、ACRN、bhyve，按 `CONFIG_*` 门控）；`:64-85` `detect_hypervisor_vendor`：每项 `pri = (*p)->detect(); if (pri > max_pri) { max_pri = pri; h = *p; }`（`:74-77`），`nopv` 参数跳过除 `ignore_nopv` 之外的候选（`:71-72`）；之后经 20.2 的 `copy_array` 叠加。
- **不变式 / 唯一写法规则**：1. 回调返回值语义固定（`probe` 真/假；`parse` 的 `-EBADMSG` = "不是我的格式，请换下一个"，其它错误码表示"是我的格式但内容坏了"，终止；`detect` 返回优先级，0 表示没有）；2. 顺序有意义且需被约束（apic 靠 Makefile 顺序，hypervisor 同分取先者，因为是严格 `>`）；3. 候选必须自己做幂等探测（不依赖前一项副作用）。
- **强制手段**：类型；注册时去重（解析器按名字）；`__initconst`；顺序约束仅靠注释与评审，**无机器检查**。
- **复现计数**：`rg -c "^\s*apic_driver\(" arch/x86` 总和 9（含 `numachip` 两处）；解析器注册 2 个实现者；`hypervisors[]` 最多 8 项。该形状在本分区 3 处独立出现，跨子系统：另一个著名例子是 `fs/` 的 `.mount` 文件系统探测（本分区未读，不计）。
- **7.0 现状**：`bhyve` 为较新的 hypervisor 项（hypervisor.c 候选表末项）。
- **业务类比**（猜想）：多格式报文/证件解析（试探链）；多路由/多支付渠道的探测择优。填补"按 key 选择实现"的"key 不明确，需要探测"变体。
- **与其它形状的关系**：与 20.10 的静态优先级相对，这里优先级是探测时动态给出；与 20.2 的叠加配合。
- **置信度**：中高。遗留：`apic` 默认探测里 `probe` 为 NULL 的项如何处理（`(*drv)->probe &&` 说明可为空，但没读各驱动）。

### 20.14 库化反例：不需要注册表就不用注册表（Library-First, Registry as Thin Wrapper）

- **本质**：固定算法（哈希、AES、ChaCha 等）作为库函数直接调用；体系结构优化经"每个体系结构一个同名头文件 + 静态分支/静态调用"内联进库；crypto API 的注册表只是库之上的一层薄封装，仅给需要按名字动态选择的调用者使用。
- **内核里解决的问题**：大量调用者（文件系统、BPF、网络）只需要 `sha256()`，没有动态选择需求，为它们走名字查找、tfm 分配、请求对象是纯开销。
- **骨架**：
  - 库：`lib/crypto/` 下 37 个 `CRYPTO_LIB_*` 符号、13 个 `*_ARCH` 符号（`rg -c "^config CRYPTO_LIB_\w+$"` = 37，`_ARCH` = 13）；`lib/crypto/Kconfig:14-24` `CRYPTO_LIB_AES_ARCH`：`bool`、`depends on CRYPTO_LIB_AES && !UML && !KMSAN`、`default y if ARM/ARM64/PPC.../RISCV.../S390/SPARC64/X86`——**体系结构优化不由体系结构 select，而由库符号按 CPU 架构 default y**（与 20.1 相反的方向）。
  - 挂接：`lib/crypto/sha256.c:159-163`：`#if defined(CONFIG_CRYPTO_LIB_SHA256_ARCH) ... #include "sha256.h" /* $(SRCARCH)/sha256.h */ #else #define sha256_blocks sha256_blocks_generic #endif`；`lib/crypto/Makefile:292-293` `CFLAGS_sha256.o += -I$(src)/$(SRCARCH)` 把体系结构目录加入包含路径；`:296-306` 链接对应汇编；通用实现 `sha256_blocks_generic` 在 `sha256.c:146`。
  - 选择：`lib/crypto/x86/sha256.h:7-9` `DEFINE_STATIC_KEY_FALSE(have_sha_ni)` 与 `DEFINE_STATIC_CALL(sha256_blocks_x86, sha256_blocks_generic)`；`:76-93` `sha256_mod_init_arch` 按 `boot_cpu_has(X86_FEATURE_SHA_NI/AVX2/...)` 调 `static_call_update` 并打开静态键；汇编包装宏 `DEFINE_X86_SHA256_FN`（:11-28）内用 `irq_fpu_usable()` 判断，不可用时回落通用实现。
  - 薄封装：`crypto/sha256.c:320-340` 把库函数注册为 shash `sha224`/`sha256`，驱动名 `sha224-lib`/`sha256-lib`，`cra_priority = 300`；`testmgr.c` 用 `generic_driver` 字段指向这些 `-lib` 名字（如 `testmgr.c:4065`）作为"通用参照实现"。
  - 库有自己的 KUnit 测试：`lib/crypto/tests/*_kunit.c`（sha256_kunit.c 等），不经 `testmgr`。
- **槽位**：新增一个体系结构优化 = 在 `lib/crypto/<arch>/xxx.h` 里定义 `xxx_blocks` 与可选 `xxx_mod_init_arch`，在 `Kconfig` 里加 `default y if <ARCH>`，在 `Makefile` 里链入汇编；perlasm 脚本生成 `*-core.S`（20.5）。
- **不变式 / 唯一写法规则**：1. 库函数签名固定，体系结构头文件只提供"块处理"原语；2. 运行期选择用 `static_call`/`static_key`，不做函数指针；3. SIMD 不可用必须回落通用实现；4. 库实现被 `crypto/` 薄封装时，驱动名必须带 `-lib` 后缀以便测试引用。
- **强制手段**：`static_assert(offsetof(...))`（`x86/sha256.h:30-32` 校验结构布局与汇编约定一致）；KUnit；`testmgr` 对封装层仍做 KAT。
- **典型实现者**：`lib/crypto/x86/sha256.h`、`lib/crypto/arm64/sha256.h`（`rg -c "static_branch|static_key|arch_initcall"` 命中 6 次）、`lib/crypto/{powerpc,riscv,s390,sparc,mips}/sha256.h`。
- **复现计数**：`rg -l "<crypto/sha2.h>" --glob '*.c' . | wc -l` = 83（库的直接调用者，粗略上界）；`lib/crypto` 下 `*.pl` 9 个。
- **7.0 现状**：趋势非常明确——`testmgr.c` 中 `generic_driver` 全是 `*-lib`（如 `adiantum(xchacha12-lib,aes-lib)`、`authenc(hmac-md5-lib,cbc(des3_ede-generic))`），说明 crypto 层的通用实现正在被库取代。这是对"一律注册表化"的反向修正，如实记录。
- **业务类比**（猜想）：一个领域规则如果"只有一种实现且没有按名选择的需求"，就别放进注册表；先做库函数，需要动态选择时再外面包一层注册表。给形状选型提供"不适用"信号。
- **与其它形状的关系**：是 20.10 的反面；20.1/20.6 的"能力门控 + 静态调用"在此以更简单形式出现。
- **置信度**：高（组织方式与趋势）；中（"库化趋势"的数量统计，我只数了 sha2 头文件包含者）。

## 种子假设核对

| 种子 | 结论 | 证据 | 说明 |
|---|---|---|---|
| 1 默认实现加覆盖 | 证实 | `kernel/watchdog.c:287-324`、`include/linux/pgtable.h:458-463`、`scripts/Makefile.asm-headers:42-44` | `__weak` 全树 732；asm-generic 126 个头、62 个 mandatory-y |
| 2 能力符号门控 | 证实 | `arch/Kconfig:341`；计数见 20.1 | arch/Kconfig 140/269；全树 `ARCH_HAS_` 108、`HAVE_` 240 |
| 3 平台 ops 表 | 证实 | `arch/x86/kernel/x86_init.c:65,146` | 另有 `x86_cpuinit`、`x86_msi`（`x86_init.h:340-344`）、`x86_apic_ops`（`x86_init.c:174`）；`x86_init` 为 `__initdata` |
| 4 KVM X-macro | 证实（有细节出入） | `kvm-x86-ops.h:2-14`、`x86.c:10001-10016` | 校验只是 `WARN_ON`，不失败；另一份 PMU 清单；校验**不**覆盖"结构体字段未登记" |
| 5 CPU 能力表 | 证实 | `cpufeature.h:352-405`、`cpu_errata.c:593`、`match.c:64-87`、`common.c:1181,1284` | x86 用 `X86_MATCH_VFM`、表以 `flags` 的 VALID 位判表尾 |
| 6 cpucaps 经 awk 生成 | 证实 | `arch/arm64/tools/Makefile:21-23`、`gen-cpucaps.awk` | 产物 `asm/cpucap-defs.h`，127 行输入 |
| 7 sysreg DSL | 证实 | `arch/arm64/tools/sysreg:1-60`、`gen-sysreg.awk:59-61,189-196` | 284 个寄存器块；产物 `asm/sysreg-defs.h` |
| 8 alternatives | 证实 | `alternative.h:68-78,217`、`alternative.c:680,2434` | arm64 以能力号为键 |
| 9 指令解码表 | **部分证实** | `arch/x86/kvm/emulate.c:3936-3964,4222`；`arch/x86/lib/Makefile:17-25` | 两张表**无关联**：`opcode_table[256]` 手写（`emulate.c:4222`，约 205 行宏调用；`twobyte_table` :4349，`opcode_map_0f_38` :4467），flags+handler 由 `D/I/II/G/GD/E/...` 宏填；`x86-opcode-map.txt` 经 awk 生成的是 `inat-tables.c` 指令属性表，供通用 x86 指令解码（kprobes/perf 等），不供 KVM 模拟器；模拟器表无顺序自检，仅靠 `[256]` 数组与 `NotImpl` 标志（`emulate.c:143,5128`） |
| 10 能力发现+启用 | 证实 | `kvm_main.c:5031,5365`；`api.rst:1470-1483` | 见 20.7 |
| 11 KVM 设备与 IO 总线 | 证实 | `kvm_host.h:2319-2360`、`iodev.h:17-29`、`kvm_main.c:5977-6018` | `kvm_device_ops` 还有 `release`、`ioctl`、`mmap`；io bus 是排序数组 + `bsearch` + RCU/SRCU 复制发布 |
| 12 统计声明表 | 证实 | `kvm_host.h:1947-2031`、`x86.c:246-270` | 见 20.9 |
| 13 crypto 注册与选择 | 证实 | `algapi.c:431`、`api.c:58-92` | 精确驱动名相等优先，其次同 `cra_name` 取最大 `cra_priority`；且需 `TESTED` |
| 14 crypto 模板实例化 | 证实 | `algboss.c:50-73,75-150`、`cbc.c:137-187` | `cbc` 在 7.0 是 `lskcipher` 模板 |
| 15 注册即自测 | **部分证实** | `algapi.c:302-358`、`algboss.c:173-185`、`testmgr.c:5704-5775` | 测试失败后算法**仍在列表中**，只是缺 `TESTED` 标志导致普通查找不可见（`-ELIBBAD`，`api.c:277-283`），不是"注册被拒"；FIPS 下才 `panic`；启动期推迟到 `late_initcall`（`algapi.c:1054-1114`）；`CONFIG_CRYPTO_SELFTESTS` 关闭时整套 larval 绕过 |
| 16 统一请求对象 | 证实 | `skcipher.h:40-51`、`crypto.h:381-393` | 见 20.12 |
| 17 crypto engine | 证实 | `crypto_engine.c:70-135` | 22 个驱动文件使用 |
| 18 lib/crypto 库化 | 证实（如实记录） | `lib/crypto/sha256.c:159-163`、`lib/crypto/Kconfig:14-24` | 趋势明确：`generic_driver` 皆 `-lib`；见 20.14 |
| 19 试探链 | 证实 | `probe_64.c:17-29`、`asymmetric_type.c:399-421` | apic 顺序靠 Makefile 链接顺序；解析器 `list_add_tail` |
| 20 hypervisor 择优 | **部分证实** | `hypervisor.c:64-85` | 不是"检测表第一个成功者"，而是 `detect()` 返回优先级、严格大于者胜（平局取先者）；选定后 `copy_array` 叠加到 `x86_init.hyper`（:87-96,107-108） |
| 21 sys_reg_descs 自检 | 证实 | `sys_regs.c:3105,4627-4650,5692-5711`；`sys_regs.h:62-105,189` | 自检含"有存储槽位的项必须有 reset"和"严格有序"（`cmp_sys_reg`）；失败 `kvm_err` 并让 `kvm_sys_reg_table_init` 返回 `-EINVAL`（:5710-5711） |

## 种子之外的发现

1. **有序表 + 二分查找 + 启动期有序自检**（`Sorted Table with Self-Check`）。同一手法在本分区三处独立出现：`testmgr.c:5629-5648` `alg_check_test_descs_order` 检查 `alg_test_descs[]` 有序无重复，`alg_find_test`（:5672）二分；`arch/arm64/kvm/sys_regs.c:4627-4650`（`cmp_sys_reg`）对七张表（:5700-5708）检查有序、唯一、必须有 reset，失败即模块初始化失败；`virt/kvm/kvm_main.c:5825-5845` 的 io bus 用 `bsearch`，写入时按序插入（:6005-6008）。本质：人工维护的表允许任意追加，但由启动期自检保证有序，使查找可用二分。业务类比：规则表/字典表的启动期完整性校验。
2. **晚到成员兼容性矩阵**（arm64 `cpufeature.h:226-242`）：系统已锁定的能力状态与晚启动 CPU 的状态冲突时，用 `OPTIONAL_FOR_LATE_CPU`/`PERMITTED_FOR_LATE_CPU` 两个独立标志声明每个能力允许哪种冲突，并用 `PANIC_ON_CONFLICT` 决定是拒绝该 CPU 还是 panic（`cpufeature.c:3661-3669`）。业务类比：已发布的配置/合约版本与后加入的租户/节点不兼容时的策略声明。
3. **级联失效**（`crypto_alg_finish_registration`，`algapi.c:245-272`）：注册更优同名算法时，移除所有"同名、驱动名不同且优先级不更高"的旧算法及其依赖实例，实例下次查找时按新最优重建。这是"替换底层实现时自动让上层组合失效重建"的一个实例，对应业务里"策略版本升级后缓存的组合对象失效"。
4. **构建层回退头生成**（`Makefile.asm-headers:36-44,53-54` 与 `include/asm-generic/Kbuild`）：mandatory 清单 + 自动生成包装 + 冗余告警，已在 20.1 中记录，但它是一个独立的"目录级回退"形状：约定一份必须存在的文件清单，缺失者自动补默认，重复者告警。
5. **FIPS 策略三态**（`testmgr.c:5704-5775`、`algapi.c:25-30`）：同一个自测结果在 FIPS 下分三种后果——失败 panic、未在白名单（`fips_allowed`）则禁用（`-ECANCELED` → `CRYPTO_ALG_FIPS_INTERNAL`，查找返回 `-EAGAIN`/`-ENOENT`）、模块签名失败 panic。业务类比：合规模式下对"未通过校验的能力"按严重度分级处理（拒绝/降级/停机）。

## 本分区特别问题的回答

**1. 「ops 表声明必填与选填，注册时校验」在本分区的全部实例**

| 实例 | 怎么声明 | 怎么校验 | 失败后果 |
|---|---|---|---|
| `kvm_x86_ops` | `kvm-x86-ops.h` 清单里 `KVM_X86_OP`/`_OPTIONAL`/`_OPTIONAL_RET0`（`:16,23,25`） | `kvm_ops_update` 对必填 `WARN_ON(!kvm_x86_ops.func)`（`x86.c:10008`） | 仅 `WARN`，继续运行；`_RET0` 为空时静态调用目标替换为 `__static_call_return0`（:10010-10012） |
| `kvm_pmu_ops` | `kvm-x86-pmu-ops.h:14-28` | `kvm_pmu_ops_update` 的 `WARN_ON`（`pmu.c:93-105`） | 同上 |
| `kvm_device_ops` | 结构体注释说明语义（`kvm_host.h:2319-2360`），无清单 | **无注册时校验**；`kvm_register_device_ops` 只查类型号越界/重复（`kvm_main.c:4793-4802`）；`create` 无 NULL 检查直接调（:4839），其它槽位调用前判 NULL | `create` 为空则 NULL 解引用；缺失的 attr 回调在 `kvm_device_ioctl_attr` 里处理（本次未读该函数） |
| `kvm_io_device_ops` | 结构体 `read/write/destructor`（`iodev.h:17-29`） | 无注册时校验；调用包装在槽位为空时返回 `-EOPNOTSUPP`（`iodev.h:43-56`） | 退化为"不支持" |
| arm64 `sys_reg_desc` | `access/reset/get_user/set_user/visibility` 字段，非空表示自定义（`sys_regs.h:79-104`） | `check_sysreg_table`：`reg != 0 && !reset` 报错、顺序错报错（`sys_regs.c:4633-4640`） | `kvm_sys_reg_table_init` 返回 `-EINVAL`（:5710-5711），KVM 初始化失败 |
| arm64 `arm64_cpu_capabilities` | 表项字段；`matches == NULL` 作表尾 | `init_cpucap_indirect_list_from_array`：编号越界/重复 `WARN`（`cpufeature.c:1088-1094`）；晚 CPU 冲突检查 | `WARN` 并跳过该项；运行期冲突让 CPU 离线或 panic |
| crypto `skcipher_alg` | 结构体字段，`import/export` 成对（`skcipher.c:706-710`） | `skcipher_prepare_alg`、`crypto_check_alg`（`algapi.c:32` 起） | 注册返回 `-EINVAL`，算法不进入列表 |
| `hypervisor_x86` / `x86_init_ops` | 无必填：槽位为 NULL 表示沿用默认（`hypervisor.c:94`），默认表预填（`x86_init.c:65`） | 无 | — |
| `asymmetric_key_parser` | 名字唯一 | `register_asymmetric_key_parser` 重名 `-EEXIST`（`asymmetric_type.c:634-641`） | 注册失败 |

只有 `kvm_x86_ops`/`pmu_ops` 具备"清单 + 必填性声明 + 注册时校验"的完整形态，且校验强度只是 `WARN_ON`。

**2. crypto 自测完整流程**：见 20.10 的步骤 1–10（带行号）。测试向量与算法名的绑定：`alg_test_descs[]` 以 `cra_name` 为键（字母序，`testmgr.c:4061`），`alg_find_test` 二分（:5672），`alg_test` 对 `cra_name` 和 `cra_driver_name` 各查一次，命中就各跑一次对应 `.test`；`generic_driver` 字段指向"通用参照实现"名（用于对照/模糊测试，:4065 示例）。FIPS 下失败的后果：`panic`（:5759-5761）；非 FIPS：`WARN` 且算法不可用（缺 `TESTED` 标志）。

**3. 本分区内所有「表或规格经脚本生成代码」的实例**：见 20.5 的表（9 行，其中 8 类生成链加 `asm-generic` 包装头生成）。

**4. `Documentation/virt/kvm/review-checklist.rst` 条目归纳**（行号即原文件行）：
- 流程类：遵循 coding-style/submitting-patches（:7-8）；基于 kvm.git master/next（:10）。
- API 类：新/改用户态 API 必须写进 `api.rst` 且可经 `KVM_CHECK_EXTENSION` 发现（:12-14）；用户/内核与 guest/host 接口必须 64 位干净，只用定宽类型（:32-34）。
- 状态与默认值：新状态必须支持保存/恢复（:16）；新特性默认关，性能优化可默认开（:18-19）；新 CPU 特性要经 `KVM_GET_SUPPORTED_CPUID2` 或非 x86 的等价接口暴露（:21-22）。
- 结构类：尽量厂商中立，改通用代码优于在厂商代码里复制（:26-27）；同理优先体系结构无关代码（:29-30）。
- 文档与测试：新的 guest 可见特性要么有硬件手册要么自带文档（:36-37）；功能必须可测试（:24），并附详细的"测试指南"（:39-122）：三类测试工具（selftests、kvm-unit-tests、功能测试套件，:46-64），按变更类型给出期望（新指令、新硬件特性、bug 修复/性能、大规模内部改动、新 API、跨主客机的大特性，:69-114），维护者保留要求更多测试的权利（:121-122）。

## 本分区最值得产品化的 3 个形状及理由

1. **20.10 注册即验收的按 key 注册表**（算法名 + 实现名 + 优先级 + 占位对象 + 已知答案测试）。直接填补"按 key 选择实现的注册表"空白：业务名（渠道、计价策略）为 key，实现类自带优先级，注册时必须附带用例并通过才对外可见，失败实现留在注册表但不可被选中，并支持"合规模式失败即停机"。槽位清晰（一个 spec 对象 + 一组用例），可由工具强制（缺用例即启动失败）。
2. **20.3（叠加 20.2）带必填/选填声明的 ops 清单 + 默认表**：一份清单生成调用桩、默认值与注册校验。内核版只 `WARN`；业务版应在构建期/启动期硬失败，并补上内核缺失的"结构体字段必须登记"的反向检查。这是 harness 里最容易机器强制、最容易让不同能力模型写出一致代码的形状。
3. **20.5 规格文本生成代码**：以"一行一项"的规格文本（枚举、寄存器/字段位、状态码）经脚本生成常量与访问器，生成物不入库，引用端只用生成的名字。迁移成本低、同构性强（直接对应 BA 的数据字典），并附带"生成器语法检查 + 与真实数据一致性验证（posttest）"两层强制。
