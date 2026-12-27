<!-- 由 tools/build_skill.py 从 shapes/S32-self-registration.md 生成，不要手改。原文：https://github.com/amwtke/x-shape/blob/master/shapes/S32-self-registration.md -->

# S32 自注册（Self-Registration）

> **一句话**：每个部件在自己的源文件里用一行声明「我存在、属于哪一级」；构建工具把所有声明收集成一张清单，启动时框架按级别遍历清单统一执行。加一个部件只加一个文件，没有人手写总清单。
> **属于**：[X02 自注册与装配](X02-self-registration.md)｜**填补的空白**：无（对应「加一个部件要改几处」这一类问题）｜**证据**：8 个以上独立子系统（分级 initcall、启动参数 `__setup`、安全模块 LSM、设备树声明表、PCI 修正表、KUnit 测试套件、x86 CPU 厂商表、控制台与 earlycon），置信度 高（骨架），中（「同级内顺序」的约定，见第 3、8 节）
> **来源笔记**：无（本卡直接从源码写成）；相关：z13 13.1

## 1. 什么时候用
- 业务文档写「新增一种校验规则（处理器、渠道、报表）只需要新增一个类」，并且强调「不希望每加一个就去改配置文件或总注册表」。
- 业务文档写「系统启动时按固定阶段初始化：先基础设施，再业务模块，最后对外开放」，每个模块自己说明属于哪个阶段。
- 业务文档写「各个团队各自维护自己的那一份，合并代码时不应该互相冲突」。这一条是信号：总清单是冲突的来源，自注册把清单拆回每个部件自己的文件。
- 业务文档写「启动时要能列出当前装了哪些部件、各自耗时多少、哪个失败了」，并且「出问题时能按名字临时关掉某一个」。
- 业务文档写「部件分成几个等级，等级低的先执行」，但没有要求同一等级内的先后。
- **不适用**：部件只有三四个，而且先后顺序有业务含义（先验身份再验权限再扣款）。这时手写一张清单更清楚，用 P01 顺序步骤链，要能回退用 S08。不要为了「看起来灵活」把它改成扫描收集。
- **不适用**：清单本来就要由一个地方集中维护，再分发到多处（例如一份路由表发给各个网关）。方向相反，用 S30。
- **与 S02 的区别**：S32 解决「清单怎么形成」（谁来收集），S02 解决「清单形成后怎么用」（按钥匙查哪一项）。同一张自注册的清单，可以收集后按顺序全部执行（本卡），也可以收集后按钥匙查找（S02）。第 2 节的设计旋钮把这两种用法分开写。
- **容易混淆的一点**：「启动完就释放的代码」和「自注册」是两件事，常出现在同一处，但前者不收集任何东西。内核的写法对应见第 2 节开头。

## 2. 构形
先分清内核里两个经常一起出现的写法。`__init` 展开成 `__section(".init.text")`（`include/linux/init.h:45` 的 `__init`），只管把函数放进一个启动后释放的段，不收集、不登记；释放发生在 `kernel_init` 里调用 `free_initmem()` 的时候（`init/main.c:1591`）。「收集起来统一执行」靠另一组宏：`module_init()` 与各级 `*_initcall()` 把一个函数指针放进 `.initcallN.init` 段（`include/linux/init.h:277` 的 `__define_initcall`）。一个入口函数通常两者都用：函数标 `__init`，指针由 `*_initcall()` 登记。

### 框架这边：固定的流程（业务代码不能改）
1. **声明宏生成一条记录**：宏只产生数据。主实例里这条记录是一个函数指针，放进以级别命名的段（`include/linux/init.h:264` 的 `static initcall_t __name`，段名由 `__sec` 参数给出；支持 PREL32 重定位的架构改放一个 32 位偏移，`:257` 的 `asm(".section ...`）。符号名带模块名、`__COUNTER__`、行号和函数名，同一个函数登记两次也不会重名（`include/linux/init.h:202` 的 `__initcall_id`，`:192` 的注释在 `__define_initcall` 下写明，多个入口指向同一个处理函数时不应造成重名，这是有意允许的）。
2. **级别是一组有名字的宏**：从 `pure_initcall`（0）、`core_initcall`（1）一直到 `late_initcall`（7），中间有 `_sync` 变体和 `rootfs_initcall`（`include/linux/init.h:293-308`）。`module_init()` 在内建时等于 `device_initcall`（`include/linux/module.h:89` 的 `module_init(x)` 展开为 `__initcall(x)`；`include/linux/init.h:311` 的 `__initcall(fn)` 即 `device_initcall(fn)`）。
3. **链接器收集**：链接脚本按级别依次摆放各个段，并给每一级一个起点标号（`include/asm-generic/vmlinux.lds.h:945-948` 的 `INIT_CALLS_LEVEL`，`:950-962` 的 `INIT_CALLS`，`KEEP` 防止死代码消除把整段丢掉）。段内顺序是各目标文件的链接顺序。
4. **框架遍历**：`do_initcalls()` 逐级调用 `do_initcall_level()`，后者在该级的起点与下一级的起点之间逐项调用 `do_one_initcall()`（`init/main.c:1447` 的 `do_initcalls`，`:1432` 的 `do_initcall_level`，`:1372` 的 `do_one_initcall`）。级别起点数组在 `init/main.c:1402` 的 `initcall_levels[]`。比 0 级更早的 `early` 一级单独在多核启动之前跑（`init/main.c:1482` 的 `do_pre_smp_initcalls`）。
5. **检查与诊断**：每个入口执行前查黑名单，执行前后发出跟踪事件，执行后检查抢占计数与中断状态（`init/main.c:1378` 的 `initcall_blacklisted`，`:1381` 的 `do_trace_initcall_start`，`:1388` 的 `preemption imbalance`）。
6. **启动后释放**：所有级别跑完，`free_initmem()` 释放 `.init.*` 段（`init/main.c:1591`）；构建期由 `modpost` 查「启动后仍引用 init 段」的错误（`scripts/mod/modpost.c:2383` 的 `Section mismatches detected`）。

### 业务这边：要填的扩展点
| 扩展点 | 含义 | 必填 | 缺省时引擎怎么做 | 调用时机与上下文 |
|---|---|---|---|---|
| 入口函数 | `int (*)(void)`，即 `initcall_t`（`include/linux/init.h:109`） | 是 | 无入口就没有这个部件 | 对应级别开始后，在启动线程里按段内顺序调用 |
| 级别 | 选哪个 `*_initcall` 宏 | 是 | `module_init()` 缺省落在 `device_initcall`，即第 6 级 | 声明时一次选定，之后由链接器固化 |
| 收尾函数 | `module_exit()` / `__exitcall()` | 否 | 内建时没有任何效果（`include/linux/module.h:98` 注释写明） | 只在编成模块、卸载时调用 |
| 返回值 | 0 成功，负的错误码失败 | 是 | 框架不处理失败，见 R5 | 入口函数返回时 |

### 设计旋钮
同一个「就地声明、集中收集」的骨架在内核里有两类用法，落地时先选这一项：**收集后按序执行**，还是**收集后按钥匙查**。后者同时属于 S02。
- **收集后按序执行**：分级 initcall（`init/main.c:1447` 的 `do_initcalls`）；控制台初始化（`include/linux/init.h:316` 的 `console_initcall`，遍历在 `kernel/printk/printk.c:4402` 的 `__con_initcall_start`）；LSM（`include/linux/lsm_hooks.h:186` 的 `DEFINE_LSM`，按 `lsm_order` 顺次初始化，`security/lsm_init.c:476` 的 `lsm_order_for_each` 与 `:480` 的 `lsm_init_single`）；KUnit 测试套件（`include/kunit/test.h:429` 的 `kunit_test_suites`，`lib/kunit/executor.c:364` 的 `kunit_run_all_tests`）。
- **收集后按钥匙查**：启动参数（`include/linux/init.h:345` 的 `__setup`，`init/main.c:199` 的 `obsolete_checksetup` 用参数名比对）；设备树声明表（`include/linux/irqchip.h:42` 的 `IRQCHIP_DECLARE`，`drivers/irqchip/irqchip.c:31` 的 `of_irq_init` 拿设备树节点去匹配）；PCI 修正表（`include/linux/pci.h:2431` 的 `DECLARE_PCI_FIXUP_EARLY` 起按阶段分表，`drivers/pci/quirks.c:211` 的 `pci_fixup_device` 先按阶段选表再按厂商号匹配）；`earlycon` 表（`drivers/tty/serial/earlycon.c:195` 遍历 `__earlycon_table`，按名字匹配）；`module_param()` 的 `__param` 段（`include/linux/moduleparam.h:303`，`init/main.c:1437` 的 `parse_args` 传入段的起止）。
- **次序由谁决定**：分级 initcall 是「级别加链接顺序」；LSM 的次序来自配置串 `CONFIG_LSM` 或启动参数，收集到的清单只提供候选（`security/lsm_init.c:25` 的 `lsm_order_builtin`，`:198` 的 `lsm_order_parse`）；设备树声明表按设备树节点的出现顺序走，不由链接顺序决定。
- **记录里放什么**：只放函数指针（initcall）；放一条带键的记录（`struct obs_kernel_param` 的名字、函数、是否早期，`include/linux/init.h:318`）；放一整个描述对象（`struct lsm_info`，`include/linux/lsm_hooks.h:170`）。
- **清单的终点**：链接脚本给出起止标号（`include/asm-generic/vmlinux.lds.h:941-943` 的 `INIT_SETUP`），或者在段的最后放一个哨兵项（`drivers/irqchip/irqchip.c:25` 的 `__irqchip_of_table_end`）。两种都没有人手写长度。
- **内建与模块**：级别只对内建代码有意义。编成模块时，各级宏全部退化成 `module_init`，只剩「加载时调一次」（`include/linux/module.h:131` 的 `module_init(initfn)` 生成别名 `init_module`，`:112-125` 的各级宏都是 `module_init(fn)`）。
- **失败后怎么办**：initcall 忽略返回值（R5）；LSM 记一条警告，继续下一个（`security/lsm_init.c:54` 的 `failed LSM`）；`timer_probe` 记错误，继续下一个（`drivers/clocksource/timer-probe.c:33` 的 `pr_err`）。

### 落地时要定的事
这张卡是从内核总结的。内核进程不会中途消失，没有数据库事务，通常也只有一个实例，所以上面的流程没有提下面这几件事。业务系统落地时要逐项定下来。每一条都有检查器穷举给出的反例，见 [formal/X02-self-registration.md](https://github.com/amwtke/x-shape/blob/master/formal/X02-self-registration.md)。

| 要定的事或要补的要求 | 类别 |
|---|---|
| 清单收集完成后不能再接受新登记 | 落地时要定 |

## 3. 唯一写法规则
| 编号 | 规则 | 内核证据 | 内核里谁来检查 |
|---|---|---|---|
| S32-R1 | 声明紧挨着实现，写在同一个文件里；不存在需要手改的初始化清单。加一个部件要加的只有这个文件，外加构建文件里决定是否编入的一行 | `kernel/power/poweroff.c:45` 的 `subsys_initcall(pm_sysrq_init)` 与函数同在一个文件；`kernel/power/Makefile:22` 的 `poweroff.o` 是唯一要加的另一处；`init/main.c:1447` 的 `do_initcalls` 里没有任何部件名 | 结构保证：遍历只认链接器给的起止，没有可以手写的名单；「声明写在实现旁边」本身仅约定 |
| S32-R2 | 声明只是数据（一个函数指针或一条记录），声明处不执行任何逻辑 | `include/linux/init.h:264` 的 `static initcall_t __name ... = fn`；`:257` 的 `asm(".section` 只放一个偏移；`include/linux/init.h:332` 的 `__setup_param` 也只是一个初始化过的结构 | 宏的结构保证：展开结果只有数据定义。入口函数里做什么不受限 |
| S32-R3 | 级别表达先后；同一级之内的次序是链接顺序，由 Makefile 的书写顺序决定。内核没有「同级内不得依赖顺序」这条规则：确实有人依赖它，文档也承认 | `include/linux/init.h:188` 的注释「Ordering inside the subsections is determined by link order」；`Documentation/kbuild/makefiles.rst:122-124` 写明 `module_init()` 按出现顺序调用，改链接顺序会改变磁盘编号；依赖者：`drivers/scsi/Makefile:12`（核心、HBA、外设三层必须按此顺序）、`drivers/gpu/Makefile:3-4`（`Link order is the only way`）、`drivers/ufs/Makefile:3`、`drivers/cpufreq/Makefile:29` | 级别之间由链接脚本的摆放顺序强制（`include/asm-generic/vmlinux.lds.h:950-962`）；同级内没有任何检查，依赖者只在 Makefile 注释里写明。LTO 构建要额外为每个入口单独建段并生成链接脚本才能保持这个顺序（`include/linux/init.h:218-224` 的 `CONFIG_LTO_CLANG` 分支） |
| S32-R4 | 只有框架收集并执行；部件之间不互相调用对方的初始化函数 | `init/main.c:1444`、`:1488` 的 `do_one_initcall` 是内建入口的仅有调用点，模块加载路径另有一处 `kernel/module/main.c:3046` | 仅约定。入口函数通常是 `static` 并标了 `__init`，别处引用会被 R7 的检查拦下，但这是副作用，不是为 R4 设的检查 |
| S32-R5 | 入口函数签名统一为 `int (*)(void)`；返回 0 表示成功，负的错误码表示失败。失败时框架怎么办：内建启动时什么也不做，返回值被丢弃，不中止、不重试；只有编成模块时失败才会让加载失败 | `include/linux/init.h:109` 的 `initcall_t`；`init/main.c:1444` 的 `do_one_initcall(initcall_from_entry(fn))` 没有接返回值；`init/main.c:1319-1323` 的 `trace_initcall_finish_cb` 只在 `initcall_debug` 打开时才把 `ret` 打印出来；对照模块路径 `kernel/module/main.c:3046-3048`，`ret < 0` 就 `goto fail_free_freeinit` | 签名由编译器检查（`include/linux/init.h:261` 的 `static_assert(__same_type(initcall_t, &fn))`；非 PREL32 架构靠 `:264` 的赋值类型检查）。失败处理靠约定，内建启动时没有任何强制 |
| S32-R6 | 入口函数返回时必须把执行环境恢复原样（抢占计数、中断开关），框架逐个检查 | `init/main.c:1388` 的 `preemption imbalance`、`:1391` 的 `irqs_disabled()`、`:1395` 的 `WARN` | 运行期强制：发现不一致就 `WARN`，并把抢占计数和中断开关改回去，再继续下一个入口（`:1389` 的 `preempt_count_set`，`:1393` 的 `local_irq_enable`） |
| S32-R7 | 只在启动期用的代码和数据标成 init，启动后释放；释放后不得再被引用 | 释放点 `init/main.c:1591` 的 `free_initmem`；检查在 `scripts/mod/modpost.c:1030-1047`（`section mismatch in reference`）与 `:2382-2384`（`Section mismatches detected`） | 构建期检查，但默认只是警告：`lib/Kconfig.debug:520-522` 的 `SECTION_MISMATCH_WARN_ONLY` 缺省为 `y`，选 `n` 才变成构建错误（`scripts/Makefile.modpost:49` 在 `CONFIG_SECTION_MISMATCH_WARN_ONLY` 为空时给 `modpost` 传 `-E`） |
| S32-R8 | 清单的起止位置由链接器给出，没有人手写长度或结束标记 | `include/asm-generic/vmlinux.lds.h:945-948` 的 `INIT_CALLS_LEVEL` 给每级一个起点标号，`init/main.c:1402` 的 `initcall_levels[]` 以这些标号为界；另一种做法是哨兵段：`drivers/irqchip/irqchip.c:25` 的 `__irqchip_of_table_end` | 链接脚本强制。例外：级别本身要在三处各列一遍（`include/linux/init.h:293-308`、`include/asm-generic/vmlinux.lds.h:950-962`、`init/main.c:1402`），只有注释提醒保持一致（`include/linux/init.h:291`、`init/main.c:1414`），见第 8 节 |
| S32-R9 | 内核不禁止重复登记：符号名里带 `__COUNTER__` 与行号，同一个函数登记两次不报错，两次都会执行 | `include/linux/init.h:202` 的 `__initcall_id`；`:192` 的注释写明这是有意为之 | 没有重复检查。每个模块只能有一个 `module_init()`（`include/linux/module.h:130` 的注释）：编成模块时 `init_module` 别名会重名而链接失败（`:131-134`），内建时没有这层保护 |
| S32-R10 | 可诊断：能打印每个入口的名字、返回值、耗时，能按名字屏蔽某个入口 | `init/main.c:823` 的 `initcall_debug`；`:1319-1323` 打印返回值与耗时；`:1246` 的 `initcall_blacklist`、`:1268` 的 `initcall_blacklisted`；文档 `Documentation/admin-guide/kernel-parameters.txt:2442-2448` | 运行期开关，默认不开。黑名单靠符号名匹配，需要 `CONFIG_KALLSYMS`，否则只打印一条警告（`init/main.c:1296-1299`）；命中的入口返回 `-EPERM`（`:1379`） |
| S32-R11 | **迁移新增**：同级顺序在业务系统里要给出确定的规则，且不让业务依赖它；收集结果必须可复现，不随扫描顺序变化 | 内核的同级顺序来自 Makefile，是已知隐患（R3 的依赖者）；作者仓库的做法是排序键加类全名兜底：`MyLuncher/src/main/java/runtime/processor/collector/ProcessorCollector.java:64-66` | 迁移新增，收集器排序时强制 |
| S32-R12 | **迁移新增**：启动收集时校验清单的完整性：重名、级别非法、签名不对、重复登记，任一项失败都在启动时报错 | 内核对应物缺失：R9 无重复检查，R5 的失败被丢弃；作者仓库的收集器在启动时抛错（`MyLuncher/src/main/java/runtime/processor/collector/ProcessorCollector.java:207-231` 的 `ProcessorCollectionException`） | 迁移新增，收集器强制 |

## 4. 内核实例
<!-- example:begin -->
源码走读（框架的固定流程、一个实现者写了什么、写错了谁来拦；代码逐字摘录并经脚本核对）：[examples/S32-self-registration.md](https://github.com/amwtke/x-shape/blob/master/shapes/examples/S32-self-registration.md)
<!-- example:end -->

| 子系统 | 引擎在哪 | 扩展点是什么 | 规模 | 用法 |
|---|---|---|---|---|
| 分级 initcall（主实例） | `init/main.c:1447` 的 `do_initcalls`；链接脚本 `include/asm-generic/vmlinux.lds.h:950-962` | 一个 `initcall_t`，由 `include/linux/init.h:293-308` 里某个级别宏（都展开为 `__define_initcall`）登记 | `module_init` 与各级 `*_initcall` 在 5336 个 `.c` 文件里共 5582 次行首使用（本卡 `rg` 统计，只数行首写法） | 按序执行 |
| 启动参数 | `init/main.c:199` 的 `obsolete_checksetup`；早期参数在 `:764` 的 `do_early_param` | `struct obs_kernel_param`（名字、函数、是否早期），`include/linux/init.h:318`，放进 `.init.setup`（`include/asm-generic/vmlinux.lds.h:941-943`） | `__setup(` 与 `early_param(` 行首写法分布在 449 个 `.c` 文件（本卡统计） | 按钥匙查 |
| 安全模块 LSM | `security/lsm_init.c:476` 的 `lsm_order_for_each` 与 `:480` 的 `lsm_init_single`；早期一批在 `:389` | `struct lsm_info`（`include/linux/lsm_hooks.h:170`），`DEFINE_LSM` 放进 `.lsm_info.init`（`:186`） | `DEFINE_LSM(` 出现在 14 个 `.c` 文件（本卡统计） | 按序执行，次序来自配置串 |
| 设备树声明表 | `drivers/irqchip/irqchip.c:31` 的 `of_irq_init`；`drivers/clocksource/timer-probe.c:24` 的 `__timer_of_table` | `struct of_device_id`（`include/linux/of.h:1568` 的 `_OF_DECLARE` 放进 `__<表名>_of_table` 段） | `IRQCHIP_DECLARE`、`TIMER_OF_DECLARE`、`CLK_OF_DECLARE` 行首写法分布在 351 个 `.c` 文件（本卡统计） | 按钥匙查（设备树的 `compatible`） |
| PCI 修正表 | `drivers/pci/quirks.c:211` 的 `pci_fixup_device` | `struct pci_fixup`（厂商、设备、钩子），按阶段分成多个段（`include/linux/pci.h:2432` 的 `.pci_fixup_early` 起） | `DECLARE_PCI_FIXUP_` 出现在 67 个 `.c` 文件（本卡统计） | 按阶段选表，再按钥匙查 |
| KUnit 测试套件 | `lib/kunit/executor.c:364` 的 `kunit_run_all_tests`；调用点 `init/main.c:1694` | 套件指针数组，放进 `.kunit_test_suites`（`include/kunit/test.h:410` 的 `__kunit_test_suites`） | `kunit_test_suite(s)(` 行首写法出现在 247 个 `.c` 文件（本卡统计） | 按序执行（可过滤） |
| x86 CPU 厂商表 | `arch/x86/kernel/cpu/common.c:1861` 的 `init_cpu_devs` | 一个指向 `struct cpu_dev` 的指针，`cpu_dev_register` 放进 `.x86_cpu_dev.init`（`arch/x86/kernel/cpu/cpu.h:36`） | 链接脚本给起止（`arch/x86/kernel/vmlinux.lds.S:234-237`） | 先收集成数组，供后面识别 CPU 用（查找一步没有读） |
| 控制台与 earlycon | `kernel/printk/printk.c:4402` 的 `__con_initcall_start`；`drivers/tty/serial/earlycon.c:195` | `console_initcall` 放进 `.con_initcall`（`include/linux/init.h:316`）；`OF_EARLYCON_DECLARE` 放进 `__earlycon_table`（`include/linux/serial_core.h:1085`） | 两张独立的表 | 控制台按序执行，earlycon 按名字查 |
| 模块参数 | `init/main.c:1437` 的 `parse_args`，传入 `__start___param` | `struct kernel_param`，`module_param` 放进 `__param`（`include/linux/moduleparam.h:303`） | 链接脚本给起止（`include/asm-generic/vmlinux.lds.h:550-551`） | 按钥匙查，且每一级 initcall 开始前解析一次对应级别的参数 |

### 最小真实示例
一个短到只有 45 行的真实文件（`kernel/power/poweroff.c:39-45`）。入口函数标 `__init`，声明只有最后一行；整个启动框架里没有任何地方写着 `pm_sysrq_init` 这个名字：
```c
static int __init pm_sysrq_init(void)
{
	register_sysrq_key('o', &sysrq_poweroff_op);
	return 0;
}

subsys_initcall(pm_sysrq_init);
```
由构形决定的行：`__init` 属于「启动后释放」那一件事（R7）；`subsys_initcall(pm_sysrq_init)` 属于「自注册」这一件事，选第 4 级（R1、R2）；返回 `0` 是返回约定（R5）。

没有核实的实例：`EXPORT_SYMBOL` 现在先放进 `.export_symbol` 段由构建工具处理（`include/linux/export.h:33`），运行时由模块加载器二分查找（`kernel/module/main.c:371` 的 `bsearch`），属于「按钥匙查」；`__ex_table` 只确认了链接脚本里有这个段（`include/asm-generic/vmlinux.lds.h:678`），没有读查表代码。

## 5. 迁移到业务系统
### 业务元素到代码元素
| 业务文档里的元素 | 代码元素 |
|---|---|
| 「新增一种渠道 / 校验 / 报表，只需要新增一个类」 | 一个实现标记接口的类，类上一个声明级别的注解；没有任何总注册表或配置文件要改 |
| 「启动时按固定阶段初始化：基础设施、业务模块、对外开放」 | 一个级别枚举（`INFRA`、`BUSINESS`、`PUBLIC`），业务名落在枚举上；注解只能填枚举值 |
| 「每个模块自己说明属于哪个阶段」 | 类上的 `@InitLevel(Level.BUSINESS)` |
| 「启动时列出装了哪些部件、各自耗时、失败的是哪个」 | 执行器对每个入口记录名字、结果、耗时；失败写进启动报告 |
| 「出问题时能按名字临时关掉某一个」 | 配置里一个屏蔽名单，执行器按类全名跳过 |

### 落地草图
示意，未编译；这一张卡例外，使用注解加扫描，因为注解加扫描正是这个构形在 Java 里的样子。风格与 MyLuncher 的 `@SortOrder` 加 `ProcessorCollector` 一致。
```java
public interface StartupStep { void run(StartupContext ctx); }       // 标记接口，也是入口签名

@Retention(RetentionPolicy.RUNTIME) @Target(ElementType.TYPE)
public @interface InitLevel { Level value(); }                        // 声明级别，只能填枚举

@InitLevel(Level.BUSINESS)
public final class WarmUpPriceCache implements StartupStep {          // 一个部件一个文件
    public void run(StartupContext ctx) { ctx.prices().load(); }
}

// 收集器：启动时扫描，校验，排序，得到不可变清单
List<StartupEntry> entries = StartupCollector.collect(StartupStep.class, "com.example"); // 非法即抛错
StartupReport report = StartupRunner.builder(entries)
    .disabled(config.disabledSteps())                                 // 按类全名屏蔽
    .build()                                                          // build() 时再查一遍
    .runAll(ctx);                                                     // 按 (级别, 类全名) 顺序执行
```
### 定义构建期应检查的规则
收集器在启动、清单生成时检查（对应第 3 节，内核做不到的几项在这里补上）：
- 类没有注解，或注解的级别不在枚举里，抛错（S32-R12）。
- 类不是具体类、不是顶层或静态类、没有无参构造，抛错（对应 `MyLuncher/src/main/java/runtime/processor/collector/ProcessorCollector.java:207-231` 的 `ProcessorCollectionException`）。
- 同一个类被登记两次、或两个类的名字相同，抛错（内核没有这项检查，S32-R9、R12）。
- 同级内排序依赖「类全名」兜底，结果必须可复现；声明了「必须先于」另一个部件的，抛错，提示改用更高的级别或改用 S14（S32-R3、R11）。
- 入口签名不对（不是标记接口的方法）在编译期由接口保证；入口抛出的异常由执行器记入报告，按级别决定是否中止启动（内核对内建入口的失败什么也不做，这是第 3 节 R5 里最值得改的一点，S32-R5）。
- 屏蔽名单里出现不存在的类名，启动时警告（S32-R10）。
### 典型场景
- **新增校验规则**：密码校验有长度、字符类别、常见密码三条规则，每条一个类，类上标明所属等级；产品要求再加「不得包含用户名」，只新增一个类，不动任何已有文件。
- **按阶段启动**：缓存预热、消息订阅、对外开放接口三类初始化各自声明阶段，执行器保证基础设施先于业务、业务先于对外开放；同一阶段内的几个部件彼此不依赖。
- **多团队各管各的**：订单、结算、风控三个团队各自在自己的包里新增启动步骤，合并代码时没有共同的清单文件可冲突。

## 6. 与其它构形的关系
- **与 MyLuncher**：作者的 `@SortOrder` 加 `ProcessorCollector` 已经是这个构形的一个业务实现。标记接口对应内核的 `initcall_t`，`@SortOrder` 对应级别宏，扫描类路径对应链接器收集段（`MyLuncher/src/main/java/runtime/processor/collector/ProcessorCollector.java:42` 的 `collectProcessor`）。有两点不同：MyLuncher 的优先级是任意整数，内核只有 8 级加几个 `_sync` 变体；同级内 MyLuncher 用类全名兜底，次序是确定的（同一文件 `:64-66`），内核同级内是链接顺序，有人在依赖它（R3）。MyLuncher 在运行期首次使用时才收集并抛错（同一文件 `:207-231`），内核的校验大多在构建期（R7）或根本没有（R9）。
- **与 S02（注册与匹配表）**：自注册只回答清单怎么形成。清单形成之后，按钥匙查哪一项，是 S02 的内容。启动参数、设备树声明表、PCI 修正表都是「自注册形成清单，S02 查表」的组合；分级 initcall 与 LSM 则是「自注册形成清单，按序全部执行」，不经过匹配。判别问题：清单收集完之后，是全部执行，还是拿一个键去挑一项？前者只是 S32，后者同时是 S02。
- **与 S30（集中声明、展开分发）**：方向相反。S30 是清单集中写一份，再展开成多处的配置；S32 是清单从各个部件里长出来，没有集中的一份。要不要有集中的一份，取决于有没有人需要在一处看到并审批全貌；需要审批时用 S30，需要「加一个不动别处」时用 S32。
- **与 S14（依赖就绪）**：S32 的先后只靠级别，同级内不排序。部件之间有「必须先于」的依赖时，用 S14，让部件声明依赖，由引擎等到依赖就绪才执行。内核里同级依赖靠 Makefile 书写顺序勉强维持（R3 的依赖者），这正是 S14 要解决的问题。
- **与 S08（有撤销的步骤表）**：S08 的步骤成对，有「上」就有「下」，失败时逆序撤销，清单是手写的。initcall 没有撤销：内建入口失败被忽略（R5），`module_exit` 在内建时没有任何效果（`include/linux/module.h:98` 的 `module_exit() has no effect`）。需要撤销时用 S08。
- **与 P01（顺序步骤链）**：部件很少、顺序有业务含义时，手写清单更直接。
- **与 S17（每租户一份）**：自注册形成的是全局一份清单，启动时执行一次。每个租户各有一份定义、各自实例化时，用 S17；常见组合是 S32 收集出「有哪些部件类型」，S17 为每个租户按类型建实例。
- **容易混淆的反例**：`__init` 只管启动后释放内存，不收集任何东西（第 2 节开头）；`EXPORT_SYMBOL` 这类「导出」是按名字被别处查找，不执行任何东西，只用到「就地声明」这一半。

## 7. 给 coding agent 的约束
### 选型判据
满足任一条就选 S32：（1）新增一个部件要求只新增一个文件，不改总清单或配置；（2）部件按等级在启动时统一执行，同级内无先后要求；（3）要在一处列出所有已装部件，并能按名字关闭某一个。不选 S32 的情形：部件很少且顺序有业务含义（P01、S08）；清单要集中审批再分发（S30）；部件之间有依赖要排序（S14）；收集后要按键查找（S02 为主）。
### 生成代码时的硬规则
1. 部件只能通过标记接口加级别注解声明；不得出现手写的部件列表、`switch` 或配置文件里的类名清单（R1）。
2. 声明处不得有逻辑：注解只带枚举值，不带表达式；构造方法里不得做初始化工作，工作放在入口方法里（R2）。
3. 同级内不得依赖执行先后。需要先后就提高级别，或改用 S14（R3）。
4. 部件不得调用另一个部件的入口方法；只有执行器调用入口（R4）。
5. 入口方法签名统一；入口抛出的异常必须由执行器记入报告，并按级别决定是否中止启动，不得静默丢弃（R5，内核做法的缺口）。
6. 入口方法返回时不得留下线程局部变量、打开的事务等残留；执行器在每个入口前后检查并报告（R6 的业务版本，迁移新增）。
7. 收集器必须在启动时校验重名、级别非法、非具体类、无无参构造，任一项失败即启动失败（R9、R12）。
8. 执行器必须记录每个入口的名字、结果、耗时，并支持按类全名屏蔽（R10）。
### 验收办法
- 测试 1：新增一个标了级别的类，不改任何其它文件，断言启动时它被执行。
- 测试 2：两个不同级别的类，断言低级先于高级；同级的两个类，断言次序与类全名排序一致且多次运行结果相同（R11）。
- 测试 3：注解里填非法级别、类是抽象类、没有无参构造，各断言启动失败且报错点名该类。
- 测试 4：让一个入口抛异常，断言执行器记入报告，并按级别配置决定后续是否继续。
- 测试 5：屏蔽名单里放一个类名，断言它不被执行，其它不受影响。
- 静态检查：包依赖检查，业务包之间不得互相引用对方的启动步骤类。

**通用规矩**：除了上面的硬规则，还要守每张卡都适用的两条，见 [通用规矩](common-rules.md)：G1 缺省从严，放宽要显式写；G2 撞名、缺项、写了不生效，都当场报错。本卡已有对应规则的以本卡为准。

## 8. 遗留问题
- **三条容易想当然的规则，内核里并不成立（以源码为准）**：「同级内不得依赖顺序」不成立，内核同级顺序是链接顺序，文档承认，也有人依赖（第 3 节 R3）；「重复登记会报错」不成立，重复登记被允许且各自执行（R9）；「入口失败会中止启动」不成立，内建启动时返回值被丢弃，只有模块加载会因负返回值失败（R5）。迁移到业务系统时这三处都应当补上检查（R11、R12 与第 7 节硬规则 5）。
- **级别在三处各列一遍**：`include/linux/init.h:293-308`、`include/asm-generic/vmlinux.lds.h:950-962`、`init/main.c:1402`，加上 `init/main.c:1415` 的名字表，只靠注释提醒保持一致。漏改一处会怎样（入口被静默丢掉，还是链接警告），本卡没有试，也没读链接器的孤立段行为。
- **`module_init` 重复的后果**：R9 里写的「编成模块时 `init_module` 别名会重名」是按 `include/linux/module.h:131-134` 的宏展开推断，没有构建验证。
- **没读透的实例**：`__ex_table` 只确认了链接脚本里有这个段；`EXPORT_SYMBOL` 只确认了模块加载器的二分查找与 `.export_symbol` 段，没追 `modpost` 怎样生成符号表；x86 CPU 厂商表只读了收集一步；LSM 的次序规则（`LSM_ORDER_FIRST`、`LSM_ORDER_LAST`，`include/linux/lsm_hooks.h:148-152`）只看了枚举，没读 `lsm_order_parse` 的全部分支。
- **计数口径**：第 4 节的文件数与次数是本卡用 `rg` 数的「行首写法」，不含缩进或写在宏里的使用，偏小。
- **`early` 一级**：`include/linux/init.h:284` 的 `early_initcall` 在多核启动前跑（`init/main.c:1482` 的 `do_pre_smp_initcalls`），本卡只写了入口，没有分析这一级里允许做什么。
- **业务一侧**：第 5 节的 Java 草图未编译，规则 R11、R12 是本项目的提议，内核里没有对应物。
