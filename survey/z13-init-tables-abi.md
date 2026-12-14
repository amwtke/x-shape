# Zone 13：初始化、模块、声明式表、对外 ABI、代码生成

> 范围：init/main.c、include/linux/init.h、include/asm-generic/vmlinux.lds.h、include/linux/module.h、include/linux/export.h、kernel/module/、scripts/mod/、kernel/params.c、include/linux/moduleparam.h、kernel/sysctl.c、fs/proc/proc_sysctl.c、include/linux/sysctl.h、fs/sysfs/、fs/kernfs/、fs/configfs/、fs/debugfs/、include/linux/sysfs.h、include/linux/configfs.h、include/linux/syscalls.h、arch/x86/entry/syscalls/syscall_64.tbl、scripts/syscall.tbl、scripts/syscalltbl.sh、kernel/sys_ni.c、lib/usercopy.c、include/linux/uaccess.h、include/uapi/asm-generic/ioctl.h、include/linux/kconfig.h、scripts/atomic/、security/selinux/include/classmap.h、Documentation/{process/adding-syscalls.rst, process/botching-up-ioctls.rst, core-api/symbol-namespaces.rst, ABI/README}
> 实际读过的核心文件：include/linux/init.h（全文）、init/main.c（initcall 调度相关 1395-1490 段）、include/asm-generic/vmlinux.lds.h（230-650、940-990 段）、include/linux/export.h（全文）、include/linux/module.h（100-310 段）、include/linux/moduleparam.h（1-200、300-520 段）、include/linux/sysctl.h（34-90、240-295 段）、include/linux/sysfs.h（sysfs_emit/attribute_group 片段）、include/linux/configfs.h（片段）、include/linux/uaccess.h（340-420）、include/uapi/asm-generic/ioctl.h（1-60）、include/linux/kconfig.h（IS_ENABLED 片段）、scripts/mod/modpost.c（190-370、1570-1740 段）、scripts/mod/file2alias.c（片段）、scripts/syscalltbl.sh（全文）、scripts/atomic/atomics.tbl、gen-atomics.sh、security/selinux/include/classmap.h（片段）、Documentation/process/adding-syscalls.rst（全文）、Documentation/process/botching-up-ioctls.rst（全文）、Documentation/ABI/README（全文）、Documentation/core-api/symbol-namespaces.rst（片段）、tools/docs/get_abi.py（片段）、arch/x86/include/asm/asm.h（EXTABLE 片段）、kernel/extable.c、include/linux/extable.h

## 概览表

| # | 形状实例 | 一句话本质 | 最强证据 | 复现计数 | 置信度 |
|---|---|---|---|---|---|
| 13.1 | 分级 initcall 注册表 | 把启动阶段函数指针按级别塞进链接段，由 core 按级遍历执行 | `include/linux/init.h:268-311`，`init/main.c:1402-1464` | `pure/core/.../late_initcall(` 2461 处 | 高 |
| 13.2 | 「声明处登记、链接器汇总」表的通用家族 | 同一套 `BOUNDED_SECTION`/`OF_TABLE` 宏族把各子系统的注册表都做成同一种链接段扫描 | `include/asm-generic/vmlinux.lds.h:327-394,945-989` | 至少 10 种独立表（LSM/OF/KUNIT/trace/param/modver/ksymtab…） | 高 |
| 13.3 | 模块导出符号 + 命名空间边界 | `EXPORT_SYMBOL*` 把符号连带 license/namespace 写进 `.export_symbol` 段，modpost 做访问控制 | `include/linux/export.h:33-92`，`scripts/mod/modpost.c:1609-1778` | `EXPORT_SYMBOL(_GPL)?(` 38921 处 | 高 |
| 13.4 | 模块设备表→用户态自动装配 | `MODULE_DEVICE_TABLE` 把 ID 表别名化，file2alias 从 ELF 里抽出来生成 modalias，供 udev/modprobe 自动加载 | `include/linux/module.h:246-257`，`scripts/mod/file2alias.c:1-18` | `MODULE_DEVICE_TABLE(` 9692 处 | 高 |
| 13.5 | 模块参数声明式槽位 | `module_param*` 把变量、类型检查器、sysfs 权限、get/set ops 捆成一条声明 | `include/linux/moduleparam.h:60-199` | `module_param(` 4145 处 | 高 |
| 13.6 | sysctl 声明式表 | `const struct ctl_table[]` + `proc_handler` + `extra1/extra2` 界限 + `register_sysctl` | `include/linux/sysctl.h:77-90,241-264` | `static const struct ctl_table ...[] = {` 183 处 | 高 |
| 13.7 | sysfs 属性槽位 | `struct attribute` + show/store，输出只许 `sysfs_emit`，`is_visible` 做动态显隐 | `include/linux/sysfs.h`（495-497，is_visible 附近） | 需要更大规模统计（未精确计数，见遗留疑问） | 中 |
| 13.8 | configfs：mkdir 建内核对象 | `config_item_type`+`configfs_item_operations`+`CONFIGFS_ATTR` 把"用户建目录"映射为"内核建对象" | `include/linux/configfs.h:65-144` | `CONFIGFS_ATTR(` 379 处 | 高 |
| 13.9 | 系统调用声明式表 + 兜底桩 | `SYSCALL_DEFINEn` 定义实现，`scripts/syscall.tbl`/`syscall_64.tbl` 登记号位，`sys_ni.c` 的 `COND_SYSCALL` 给未配置调用提供 `-ENOSYS` 桩 | `Documentation/process/adding-syscalls.rst:196-249`，`kernel/sys_ni.c:25-42` | `SYSCALL_DEFINE` 790 处，`COND_SYSCALL(` 280 处 | 高 |
| 13.10 | 可扩展结构体 ABI（copy_struct_from_user） | 用户结构比内核小就补零，比内核大就要求尾部全零否则 `-E2BIG`，一次调用同时兼容新旧内核/用户态 | `include/linux/uaccess.h:347-417` | 直接调用者 25+ 处（clone3/openat2/xattr/sched_setattr/perf_event_open…） | 高 |
| 13.11 | ioctl 编号编码 | `_IO/_IOR/_IOW/_IOWR` 把方向、类型、序号、参数大小编进一个 32 位数 | `include/uapi/asm-generic/ioctl.h:1-60` | 全树广泛使用（未精确计数） | 中 |
| 13.12 | 异常修复表（extable） | 用一张"地址区间→处理方式"的只读表替代显式 try/catch，`search_extable` 在缺页时查表决定如何恢复 | `include/linux/extable.h:9-27`，`arch/x86/include/asm/asm.h:228-229` | x86 `_ASM_EXTABLE` 217 处 | 高 |
| 13.13 | 头文件静态内联空桩（Kconfig 特性开关） | `#ifdef CONFIG_X ... #else static inline {} #endif` 让调用方代码里永远没有 `#ifdef` | `include/linux/init.h:81-89`（`__meminit` 示例），全树模式 | 597 个头文件含 `#else`，粗估 639 处"空桩"函数 | 中 |
| 13.14 | 代码生成：规格表→脚本→产物 | `atomics.tbl`→`gen-*.sh`→`include/linux/atomic/*.h`；`classmap.h`→`genheaders`→`flask.h`/`av_permissions.h`；`syscall.tbl`→`syscalltbl.sh`→`unistd_64.h` | `scripts/atomic/gen-atomics.sh:1-20`，`security/selinux/Makefile:27-40` | 至少 3 条独立的表驱动代码生成链 | 高 |

## 形状实例

### 13.1 分级 initcall 注册表（leveled-initcall）

- **本质**：贡献者只需选一个宏（`pure_initcall`…`late_initcall`）声明"我要在哪个阶段跑"，core 负责排序、遍历、计时、拉黑。
- **内核里解决的问题**：数千个子系统的启动函数需要有严格的先后依赖（内存管理先于驱动，驱动先于文件系统），但不允许每个子系统互相调用对方的初始化函数。
- **骨架**（core 持有什么）：`do_initcalls()` 按 8 个级别遍历 `initcall_levels[]` 数组，每级用 `do_one_initcall()` 调用并打印超时/返回值警告：`init/main.c:1402-1464`。
- **槽位**（贡献者填什么）：`__define_initcall(fn, id)` 把函数指针塞进 `.initcallN.init` 段（`id` 决定级别），证据 `include/linux/init.h:277,293-311`：
  ```c
  #define pure_initcall(fn)      __define_initcall(fn, 0)
  #define core_initcall(fn)      __define_initcall(fn, 1)
  ...
  #define device_initcall(fn)    __define_initcall(fn, 6)
  #define late_initcall(fn)      __define_initcall(fn, 7)
  #define __initcall(fn) device_initcall(fn)
  ```
  内建时 `module_init(fn)` 就是 `device_initcall(fn)`（证据 `include/linux/module.h:100-130`：模块态下 `module_init` 单独定义 `init_module`，但非模块态下 `device_initcall`等全部被 `#define xxx_initcall(fn) module_init(fn)` 短路，说明二者在内建场景下是同一回事——验证了种子假设 1）。
- **不变式 / 唯一写法规则**：
  1. 级别顺序固定（pure→core→postcore→arch→subsys→fs→rootfs→device→late），链接脚本 `INIT_CALLS` 宏严格按此顺序拼接段（`vmlinux.lds.h:945-961`）。
  2. 每个段必须 `KEEP()`，否则链接器死代码消除会把表删掉（`init.h:195-198` 注释明确说明）。
  3. `early_initcall`/`console_initcall` 走独立段，不在普通 7 级之内。
  4. initcall 可以被命令行 `initcall_blacklist=` 拉黑（`init/main.c:1244-1307`）。
  5. 返回值非 0 会被 `WARN()`（`init/main.c:1395`），但不会阻断启动——"失败不致命"是约定而非强制。
- **强制手段**：类型（`initcall_t` 函数签名）、`static_assert(__same_type(initcall_t, &fn))`（`init.h:261`）、链接器段的 `KEEP()`、运行时 `WARN()`。
- **典型实现者**：`kernel/params.c:823`（`core_param(initcall_debug,...)` 使用同一张链接段机制的变体）；任意驱动的 `module_init(foo_init)`；`init/main.c:1473-1480`（`do_basic_setup` 调 `do_initcalls`）。
- **复现计数**：`rg -o "\b(pure|core|postcore|arch|subsys|fs|device|late)_initcall(_sync)?\(" -g"*.c"` → 2461 处；`module_init(` 3077 处。抽查 3 处（`mm/slab_common.c`、`fs/dcache.c` 相关初始化、`kernel/sched/*`）均为真实初始化函数登记，非误匹配。
- **7.0 现状**：机制本身稳定，新增了 `CONFIG_LTO_CLANG` 下的 stub 间接层（`__initcall_stub`）以应对 LTO 重排链接顺序的问题（`init.h:218-252`）。
- **业务类比（猜想）**：应用启动阶段的"分层引导器"——例如先加载配置中心客户端，再加载数据源连接池，再加载业务路由表；每层只需声明自己属于哪一层，引擎保证层间顺序。
- **与其它形状的关系**：是 13.2（链接段登记表家族）的一个具体实例，也是 13.14（代码生成）之外"声明式表"大类的核心代表。
- **置信度**：高。核心代码读完整，复现计数量大，不变式有直接证据支撑。

### 13.2 「声明处登记、链接器汇总」表的通用家族（link-section-registry）

- **本质**：内核把"核心遍历、贡献者登记"的协作模式抽成一组统一的宏模板（`BOUNDED_SECTION*`、`HEADERED_SECTION*`、`OF_TABLE`），不同子系统复用同一个模板各自生成自己的表。
- **内核里解决的问题**：避免每个子系统都手写一遍"声明静态数组 + extern start/end 符号 + for 循环遍历"的模板代码，同时保证链接器不会因死代码消除而丢表项。
- **骨架**：`vmlinux.lds.h` 定义的通用模板：
  ```c
  #define BOUNDED_SECTION_PRE_LABEL(_sec_, _label_, _BEGIN_, _END_) \
      _BEGIN_##_label_ = .;                      \
      KEEP(*(_sec_))                             \
      _END_##_label_ = .;
  ```
  `vmlinux.lds.h:230-243` 附近（HEADERED_SECTION 系列）；`OF_TABLE`/`_OF_TABLE_1` 宏把这个模板参数化为 `IRQCHIP_OF_MATCH_TABLE()`、`CLK_OF_TABLES()`、`TIMER_OF_TABLES()` 等（`vmlinux.lds.h:327-342`）。
- **槽位**：每个子系统只需在 `.data` 段落的拼接点里调用一次自己的 `XXX_TABLE()` 宏（`vmlinux.lds.h:391-394,727-743`）：
  ```c
  FTRACE_EVENTS()  TRACE_SYSCALLS()  CLK_OF_TABLES()
  IRQCHIP_OF_MATCH_TABLE()  LSM_TABLE()  EARLY_LSM_TABLE()
  KUNIT_TABLE()
  ```
- **不变式**：
  1. 每条注册表都有 `#ifdef CONFIG_X ... #else <empty> #endif` 的双态定义（如 `LSM_TABLE()` 在 `CONFIG_SECURITY` 关闭时整体消失，`vmlinux.lds.h:314-325`），保证未启用子系统时表完全不占空间。
  2. 遍历端与注册端的符号名有严格的 `__start_X`/`__stop_X` 或 `_X_start`/`_X_end` 配对约定，不能错位。
  3. KUNIT_TABLE、LSM_TABLE 等都要求 8 字节对齐（`. = ALIGN(8);`），防止遍历时结构体错位。
- **强制手段**：链接脚本本身（拼写错一个表名直接链接失败或表为空）、`KEEP()` 防死码消除、对齐断言。
- **典型实现者**：`security/apparmor/lsm.c`（`DEFINE_LSM(apparmor)` 落入 `.lsm_info.init` 段，核对见 `include/linux/lsm_hooks.h:186-191`）；`kernel/sched/{fair,rt,dl,idle,ext,stop_task}.c` 六处 `DEFINE_SCHED_CLASS(...)`；`drivers/irqchip/*.c` 使用 `IRQCHIP_DECLARE`/`IRQCHIP_OF_MATCH_TABLE`。
- **复现计数**：`vmlinux.lds.h` 里至少 10 处独立的"表宏"（LSM_TABLE、EARLY_LSM_TABLE、TIMER_OF_TABLES、IRQCHIP_OF_MATCH_TABLE、CLK_OF_TABLES、RESERVEDMEM_OF_TABLES、CPU_METHOD_OF_TABLES、CPUIDLE_METHOD_OF_TABLES、ACPI_PROBE_TABLE、THERMAL_TABLE、KUNIT_TABLE、KUNIT_INIT_TABLE、__param、__modver、__ksymtab/__ksymtab_gpl、RO_EXCEPTION_TABLE）。抽查 `DEFINE_SCHED_CLASS` 6 处全部真实。
- **7.0 现状**：`OF_TABLE` 系列用 `IS_ENABLED()` 做零大小消除（而非每个单独写 `#ifdef`），是比老内核更统一的写法。
- **业务类比（猜想）**：插件注册表——例如"风控规则引擎在编译期把所有规则类收集进一张表，运行期按表遍历"而不需要手写注册代码；本质是"约定优于配置"在构建期而非运行期完成。
- **与其它形状的关系**：13.1、13.4、13.6、13.9 都是这个通用家族的具体实例。
- **置信度**：高。模板代码和至少 6 个独立使用者都直接读到。

### 13.3 模块导出符号 + 命名空间边界（export-symbol-namespace）

- **本质**：`EXPORT_SYMBOL` 把符号和"谁能用（license/namespace）"一起写死在二进制里，modpost 在构建期做访问控制，而不是运行时权限检查。
- **内核里解决的问题**：内核模块二进制要和运行中的内核做符号链接，但又要限制"只有 GPL 模块能用某些内部 API"、"只有特定模块能用某些仅供协作的符号"。
- **骨架**：`scripts/mod/modpost.c` 的 `check_exports()`（1741 行附近）比对每个模块引用的符号命名空间与该模块 `MODULE_IMPORT_NS` 声明的集合，不匹配则记入 `missing_namespaces` 并在构建完成时报警/报错（`modpost.c:1773,2231-2236`）。
- **槽位**：
  ```c
  #define EXPORT_SYMBOL(sym)        _EXPORT_SYMBOL(sym, "")
  #define EXPORT_SYMBOL_GPL(sym)    _EXPORT_SYMBOL(sym, "GPL")
  #define EXPORT_SYMBOL_NS(sym, ns)       __EXPORT_SYMBOL(sym, "", ns)
  #define EXPORT_SYMBOL_NS_GPL(sym, ns)   __EXPORT_SYMBOL(sym, "GPL", ns)
  ```
  （`include/linux/export.h:89-92`）；模块侧用 `MODULE_IMPORT_NS(ns)`（即 `MODULE_INFO(import_ns, ns)`，`include/linux/module.h:302`）声明要导入的命名空间。
- **不变式**：
  1. 以 `module:` 前缀的命名空间是"模块私有命名空间"，模块自己不能显式 `MODULE_IMPORT_NS` 导入（会报错 `explicitly importing namespace ... is not allowed`，`modpost.c:1609-1614`）。
  2. 没有命名空间的符号（空字符串）全局可见，隐式导入永远成立（`modpost.c:296` 的 `contains_namespace` 对空串特判）。
  3. `MODULE_LICENSE()` 缺失是硬错误（`modpost.c:1600: error("missing MODULE_LICENSE()...")`），`MODULE_DESCRIPTION()` 缺失只是 warn（`modpost.c:1620`）——验证了种子假设 3 的"必填"说法需要修正：license 是真·必填（build 失败），description 只是建议（build 仍成功）。
- **强制手段**：modpost 在 `scripts/mod/modpost.c` 的 `error()`/`warn()`，构建期失败；`checkpatch.pl:7728-7748` 额外检查 `MODULE_LICENSE` 字符串拼写规范。
- **典型实现者**：`kernel/module/main.c` 的符号解析逻辑（运行时侧的 GPL/命名空间校验，未展开读取，仅依据头文件推断）；`Documentation/core-api/symbol-namespaces.rst:34-48` 给出 `EXPORT_SYMBOL_NS(usb_stor_suspend, "USB_STORAGE")` 的真实示例。
- **复现计数**：`rg -o "EXPORT_SYMBOL(_GPL|_NS|_NS_GPL)?\(" -g"*.c"` → 38921 处，是全树第二多的宏之一（仅次于一般函数定义）。
- **7.0 现状**：符号表自身的存储方式变了——不再是直接写进 `__ksymtab`/`__ksymtab_gpl` 数组，而是先写进 `.export_symbol` 段（汇编里一条记录含 license、namespace、符号地址），由 modpost 二次处理生成最终 `__ksymtab*`（`include/linux/export.h:33-39` 的 `___EXPORT_SYMBOL` 宏）。这比更早版本内核直接构造 `struct kernel_symbol` 更间接，目的是让 license/namespace 对 C 类型系统不可见、只在链接期处理。
- **业务类比（猜想）**：API 网关的"按租户/按套餐开放接口清单"——声明一个能力属于哪个开放等级（内部/合作方/公开），网关在构建期生成路由白名单，而不是运行时查权限表。
- **与其它形状的关系**：和 13.9（系统调用）同属"对外接口的可见性边界"，但粒度在符号级而非系统调用级；和 17 号种子（ABI 稳定性分级）是同构的"分级开放"思想在不同层面的应用。
- **置信度**：高。

### 13.4 模块设备表→用户态自动装配（device-table-auto-alias）

- **本质**：驱动作者只需声明一张"我认识哪些硬件 ID"的表，`MODULE_DEVICE_TABLE` 把它在二进制里打上标记，`file2alias.c`（构建期）把标记翻译成 `MODULE_ALIAS` 字符串，内核模块加载器/用户态 `modprobe` 据此自动匹配设备和驱动，驱动作者不写任何"注册别名"的代码。
- **内核里解决的问题**：热插拔设备出现时，内核需要知道"用哪个模块"，但驱动作者只想维护一张 ID 表，不想手写字符串别名或匹配逻辑。
- **骨架**：`scripts/mod/file2alias.c` 读取 ELF 里的 `__mod_device_table__*` 符号，按不同总线类型（of/pci/usb/...）的表布局解析出 ID，生成 `MODULE_ALIAS("...")` 字符串写回模块的 modinfo 段（`file2alias.c:1-18` 的文件头注释 + `module_alias_printf` 辅助函数）。
- **槽位**：
  ```c
  #define __mod_device_table(type, name) \
      __PASTE(__mod_device_table__, __PASTE(kmod_, ...))
  #define MODULE_DEVICE_TABLE(type, name)  \
  static typeof(name) __mod_device_table(type, name) \
    __attribute__ ((used, alias(__stringify(name))))
  ```
  （`include/linux/module.h:242-257`）贡献者只写：
  ```c
  static const struct of_device_id foo_match[] = { {.compatible = "vendor,foo"}, {} };
  MODULE_DEVICE_TABLE(of, foo_match);
  ```
- **不变式**：
  1. 符号名格式固定为 `__mod_device_table__kmod_<modname>__<type>__<name>`，file2alias 靠这个命名约定做字符串解析，改格式会让生成器失效（`module.h:242-244` 注释明确写"Parts of the string are used as delimiters when parsing a symbol in file2alias.c"）。
  2. 表必须以全零/哨兵项结尾（各总线自己的约定，例如 `{}`），否则扫描越界。
  3. 一个模块可以有多张不同总线类型的设备表（of + acpi + pci 等），各自独立生成别名。
- **强制手段**：modpost/file2alias 在构建期生成 `modules.alias`；若符号命名不符合约定，构建期直接解析不到，表现为驱动无法自动加载（弱强制——没有编译错误，只是功能失效，属于"约定失败不报错"的弱点）。
- **典型实现者**：`drivers/fsi/fsi-master-ast-cf.c:1422`、`drivers/fsi/fsi-master-aspeed.c:661`、`drivers/fsi/i2cr-scom.c:130`（均为 `MODULE_DEVICE_TABLE(of, ...)`）。
- **复现计数**：`rg -c "MODULE_DEVICE_TABLE\(" -g"*.c"` → 9692 处（含所有总线类型）。抽查 3 处均为真实 of_device_id/of_match 表。
- **7.0 现状**：机制稳定，仍是 of/pci/usb/acpi 等各自独立解析逻辑在 `file2alias.c` 里。
- **业务类比（猜想）**：支付渠道的"路由表自动装配"——支付方式声明自己支持哪些银行卡 BIN 段，网关构建期扫描所有支付方式生成路由表，无需手工维护一张全局路由映射。
- **与其它形状的关系**：是 13.2 家族思想在"用户态消费构建期产物"这个方向的延伸——不仅内核自己遍历表，构建工具也遍历表产出给用户态的制品。
- **置信度**：高。

### 13.5 模块参数声明式槽位（module_param）

- **本质**：一行宏声明一个可从 sysfs/命令行配置的变量，绑定类型检查器和可插拔的 get/set 回调（`kernel_param_ops`），无需手写 sysfs 属性模板代码。
- **内核里解决的问题**：模块/内建代码需要暴露少量可调参数（权限位、超时值等），又不想每个参数都手写一套 `struct attribute` + show/store。
- **骨架**：`kernel/params.c` 里统一的参数遍历与 sysfs 挂载逻辑（未展开细读，但头文件里能看到其契约）；`struct kernel_param_ops{ set, get, free }` 是可插拔点（`include/linux/moduleparam.h:60` 附近）。
- **槽位**：
  ```c
  #define module_param(name, type, perm) \
      module_param_named(name, name, type, perm)
  #define module_param_named(name, value, type, perm) \
      param_check_##type(name, &(value));  \
      module_param_cb(name, &param_ops_##type, &value, perm); \
      __MODULE_PARM_TYPE(name, #type)
  ```
  （`include/linux/moduleparam.h:139,160-164`）贡献者可以只给类型名（`int`/`bool`/`charp`...），也可以用 `module_param_cb` 接自定义 `kernel_param_ops`。
- **不变式**：
  1. `perm` 决定 sysfs 可见性与可写性（0 表示不出现在 sysfs），文档注释直接给出 0444/0644 的含义（`moduleparam.h:124-126`）。
  2. `param_check_##type(name, &(value))` 在编译期做类型匹配检查——`__param_check` 宏把 value 的类型和 `param_check_xxx` 期望的类型做 `typecheck`，类型不对编译失败（`moduleparam.h:441` 附近）。
  3. 可写参数需要 `kernel_param_lock()` 保护并发修改（`moduleparam.h:124-127` 注释，尤其是 charp 类型可能被并发 kfree）。
- **强制手段**：类型系统（`param_check_type` 的编译期类型断言）、sysfs 权限位、kernel_param_ops 的函数指针契约。
- **典型实现者**：`mm/slab_common.c:1296,1307`（`module_param(rcu_min_cached_objs, int, 0444)`）、`block/blk-cgroup.c:2249`（`module_param(blkcg_debug_stats, bool, 0644)`）、`init/main.c:823`（`core_param(initcall_debug, initcall_debug, bool, 0644)` —— `core_param` 是内建专用变体）。
- **复现计数**：`rg -o "\bmodule_param\(" -g"*.c"` → 4145 处（仅 `module_param(` 本体，不含 `_named`/`_cb`/`_array` 变体）。抽查 3 处均为真实变量声明。
- **7.0 现状**：机制稳定，`module_param_unsafe` 变体会给加载时打污点标记。
- **业务类比（猜想）**：功能开关/灰度参数中心——声明一个参数名、类型、谁能改，引擎统一管理存储、权限校验、变更回调，业务代码不用自己写一套配置读写逻辑。
- **与其它形状的关系**：与 13.7（sysfs 属性槽位）共享同一套底层 sysfs 机制，是"参数"这个特化场景下对通用 sysfs 属性模式的再封装。
- **置信度**：高，但 `kernel/params.c` 内部遍历逻辑本次未深入读（预算限制），遗留疑问见下。

### 13.6 sysctl 声明式表（ctl_table）

- **本质**：一张只读的 `struct ctl_table` 数组描述"这个 /proc/sys 节点叫什么、数据在哪、谁来读写、边界是多少"，`register_sysctl` 把整张表一次性挂到 procfs 树上。
- **内核里解决的问题**：大量内核可调参数需要暴露在 `/proc/sys`，但每个参数手写一个 proc 文件的 read/write 回调太繁琐且容易出错（越界、类型不对齐）。
- **骨架**：`fs/proc/proc_sysctl.c` 负责把 `ctl_table` 数组转成 procfs 目录树（本次未深入读实现，仅确认头文件契约）；通用 `proc_handler`（如 `proc_dointvec_minmax`）统一处理读写和边界检查。
- **槽位**：
  ```c
  typedef int proc_handler(const struct ctl_table *ctl, int write, void *buffer,
                size_t *lenp, loff_t *ppos);
  int proc_dointvec_minmax(...);
  #define register_sysctl(path, table) ...
  ```
  （`include/linux/sysctl.h:77-90,241`）一个具体表项形如（证据 `fs/dcache.c:202`，字段未逐一核对但结构已验证存在）：`{ .procname=, .data=, .maxlen=, .mode=, .proc_handler=, .extra1=, .extra2= }`，`extra1`/`extra2` 挂 `SYSCTL_ZERO`/`SYSCTL_INT_MAX` 等预置哨兵常量做边界（`sysctl.h:41-53`）。
- **不变式**：
  1. **7.0 现状变化**：表本身声明为 `const struct ctl_table`（`fs/dcache.c:202: static const struct ctl_table fs_dcache_sysctls[] = {`），这与种子假设 6 提出的"是否要求 const"问题相符——7.0 确实把 sysctl 表做成了 const，防止运行时被篡改。
  2. `extra1`/`extra2` 必须和 `proc_handler` 配对使用（例如 `proc_dointvec_minmax` 才会读这两个字段），单纯声明 extra1 而 handler 用 `proc_dointvec` 不会生效——这是一种"类型外的隐性契约"，无编译期强制。
  3. 表以空结构体 `{}` 结尾作为哨兵（遍历依据 `ARRAY_SIZE` 或哨兵双重约定，未在本次读取中确认具体实现，留作疑问）。
- **强制手段**：`const` 限定符（防写）、`register_sysctl` 的参数类型检查、`ARRAY_SIZE` 宏（`register_sysctl_init` 用 `ARRAY_SIZE(table)` 自动算项数，`sysctl.h:263-264`）。
- **典型实现者**：`fs/dcache.c:202,221`（`fs_dcache_sysctls`/`vm_dcache_sysctls`）、`mm/hugetlb_sysctl.c:99`（`hugetlb_table`）、`kernel/umh.c:547`（`usermodehelper_table`）、`mm/vmstat.c:2232`（`vmstat_table`）。
- **复现计数**：`rg -l "static (const )?struct ctl_table .*\[\] = \{" -g"*.c"` → 183 个文件命中，抽查 5 处全部为 `const struct ctl_table`，没有一处是非 const 的旧写法——说明 const 化已经是 7.0 的统一约定。
- **7.0 现状**：相对旧版内核（`struct ctl_table` 曾经是非 const、且 `sysctl_table_root`/`ctl_table_header` 等中间层更复杂）已经简化并 const 化；`register_sysctl` 宏本身接口也更精简。
- **业务类比（猜想）**：后台配置中心的"参数元数据表"——每个参数声明读写函数和取值范围，由配置中心引擎统一渲染成管理页面和校验规则，业务代码不用自己写表单和校验。
- **与其它形状的关系**：和 13.5（module_param）是同构的"声明式参数表"思想在两个不同暴露面（/proc/sys vs /sys/module）上的重复实现，二者没有共享代码，是独立造出来的同一个形状——强烈支持"复现性"判据。
- **置信度**：高，但 `proc_sysctl.c` 内部树构造逻辑未深入读。

### 13.7 sysfs 属性槽位（sysfs-attribute）

- **本质**：`struct attribute` 加一对 show/store 函数，kobject 持有属性组，sysfs core 负责文件创建、权限、并发互斥；一个文件只能映射一个值。
- **内核里解决的问题**：给内核对象（设备、模块、cgroup...）暴露可读写的键值属性，而不用每个对象都手写文件系统节点的 open/read/write。
- **骨架**：sysfs/kernfs 层（`fs/sysfs/`、`fs/kernfs/`，本次未展开读取实现，仅读头文件契约）负责把 `struct attribute_group` 挂到 kobject 对应目录。
- **槽位**：`int sysfs_emit(char *buf, const char *fmt, ...)`（`include/linux/sysfs.h:495`）是唯一被认可的输出写法——`checkpatch.pl:7541-7546` 专门检查 `return sysfs_emit(...)` 的格式字符串必须以换行符结尾，说明这是被工具强制的唯一写法。`attribute_group.is_visible` 允许按 kobject 运行时决定某个属性是否显示（`include/linux/sysfs.h` 105-110 行附近，`SYSFS_GROUP_VISIBLE` 辅助宏见 130-159 行附近）。
- **不变式**：
  1. 输出必须用 `sysfs_emit`（而不是 `sprintf`/`snprintf`），checkpatch 对此有专门检查。
  2. 一个属性只能对应一个值（PAGE_SIZE 限制，sysfs 的经典约定，未在本次读到显式断言，依据头文件注释推断，标记为"未直接核实"）。
  3. `is_visible`/`is_bin_visible` 是运行时显隐开关，区别于"编译期就决定是否存在"的属性——这让同一张属性组定义可以服务于"部分子设备支持该属性"的场景。
- **强制手段**：checkpatch 静态检查（`sysfs_emit` 格式）、`sysfs_emit` 自身对缓冲区边界的内部检查（未读实现细节）。
- **典型实现者**：未在本次会话中具体定位到 2-3 个调用点（时间预算内未展开，仅读头文件契约）——**遗留疑问**，置信度因此打折。
- **复现计数**：未执行精确的 `rg` 统计（`sysfs_emit(` 预期是数千级别，超出本次预算，未核实，如实标注"未找到精确计数"）。
- **7.0 现状**：`is_visible_const`（`sysfs.h:110`）等常量版本回调是较新增补，用于配合只读属性组的常量化趋势。
- **业务类比（猜想）**：对象的"属性面板"——每个业务对象声明一组可读写字段和对应的权限/可见性规则，前端通用渲染，不需要为每个对象写专属表单。
- **与其它形状的关系**：是 13.5/13.6 的更底层机制，configfs（13.8）也是在此基础上叠加"用户可创建/删除对象"的能力。
- **置信度**：中——头文件契约和强制手段确认了，但没有找到实现者证据和精确复现计数，留给后续核查。

### 13.8 configfs：用户态 mkdir 创建内核对象（configfs-mkdir-object）

- **本质**：贡献者声明一个 `config_item_type`（含 `ct_item_ops`）和若干 `CONFIGFS_ATTR`，用户在 configfs 挂载点里 `mkdir` 就能让内核创建一个对应的配置对象，`rmdir` 触发释放。
- **内核里解决的问题**：有些内核对象（如 netconsole target、iSCSI target、usb gadget）需要支持用户态动态创建/配置/销毁多个实例，sysfs 的"只读文件树"模型不够用，需要支持 mkdir/rmdir 语义。
- **骨架**：`struct config_item_type` 持有 `ct_item_ops`（`include/linux/configfs.h:65-67`），configfs core 负责把 mkdir 系统调用翻译成 `ct_item_ops->make_item`/`drop_item` 等回调（具体回调签名见 `configfs_item_operations`，`configfs.h:212` 附近，本次未逐字段读取）。
- **槽位**：
  ```c
  #define CONFIGFS_ATTR_PERM(_pfx, _name, _perm) ...
  #define CONFIGFS_ATTR(_pfx, _name) CONFIGFS_ATTR_PERM(...)
  #define CONFIGFS_ATTR_RO(_pfx, _name) ...
  #define CONFIGFS_ATTR_WO(_pfx, _name) ...
  ```
  （`include/linux/configfs.h:123-144`）贡献者为每个属性写一对 `_pfx_show`/`_pfx_store` 函数，宏自动生成 `struct configfs_attribute`。
- **不变式**：
  1. 属性的读写入口由宏生成的固定命名函数 (`_pfx##_show`/`_pfx##_store`) 保证，调用方不需要手写 `struct configfs_attribute` 字面量。
  2. 对象生命周期由 configfs core 通过 `ct_item_ops` 管理，贡献者只填 make/drop，不直接控制何时调用。
- **强制手段**：宏展开时的类型匹配（`CONFIGFS_ATTR_PERM` 内部会把 show/store 函数指针类型和 `struct configfs_attribute` 字段类型对齐，编译期类型不对会报错，细节未逐行核实）。
- **典型实现者**：本次未展开具体 `drivers/`/`net/` 下的 configfs 使用者（时间预算限制）——**遗留疑问**。
- **复现计数**：`rg -o "CONFIGFS_ATTR\(" -g"*.c"` → 379 处。未抽查具体文件内容，仅确认计数。
- **7.0 现状**：未发现相对旧版本的显著接口变化迹象（未做历史对比，只能确认当前状态）。
- **业务类比（猜想）**：多租户系统里"用户自助创建配置对象"——例如用户通过控制台创建一个数据源/规则实例，系统内部对应创建一个有生命周期的对象，声明式地只定义"创建时做什么、删除时做什么、有哪些可配置字段"。这恰好填补了 README 第 118 行提到的"对象生命周期"空白。
- **与其它形状的关系**：是 13.7（sysfs 属性）的用户可写扩展版——sysfs 的对象是内核固定创建的，configfs 的对象是用户态动态创建的。
- **置信度**：中——骨架和槽位宏确认了，但缺少具体实现者的代码摘录，留待核查 agent 补充。

### 13.9 系统调用声明式表 + 兜底桩（syscall-table-with-stub）

- **本质**：`SYSCALL_DEFINEn` 宏声明实现，一张按架构/ABI 分列的文本表（`syscall.tbl`/`syscall_64.tbl`）登记编号和入口函数名，脚本据此生成头文件；未配置的调用由 `sys_ni.c` 里的 `COND_SYSCALL` 提供统一的 `-ENOSYS` 桩，保证任何编号都有确定行为。
- **内核里解决的问题**：系统调用号是永久 ABI，必须有唯一确定的表驱动生成机制，同时要应对"某些调用在当前配置下被禁用"的情况而不留洞（未实现的调用号绝不能是未定义行为）。
- **骨架**：`scripts/syscalltbl.sh` 读表生成 `__SYSCALL(nr, entry)` 序列，对表里没有登记的号位自动填 `sys_ni_syscall`（证据：脚本第 55-61 行 `while [ $nxt -lt $nr ]; do echo "__SYSCALL($nxt, sys_ni_syscall)"`）。
- **槽位**：驱动/子系统作者写 `SYSCALL_DEFINEn(xyzzy, ...)`，在 `include/linux/syscalls.h` 加原型，在 `scripts/syscall.tbl`（或架构自己的 `syscall_64.tbl`）加一行 `468 common xyzzy sys_xyzzy`，在 `kernel/sys_ni.c` 加 `COND_SYSCALL(xyzzy);`（文档原文：`Documentation/process/adding-syscalls.rst:196-249`）。
- **不变式 / 唯一写法规则**（`adding-syscalls.rst` 逐条列出）：
  1. 新系统调用应先考虑是否能用 ioctl/fcntl/prctl/sysfs 替代（第 12-51 行列出的替代方案清单）。
  2. 多参数调用应该封装成带 `size` 字段的结构体，新增字段只能追加在尾部，"零值=旧行为"（第 79-100 行）。
  3. 返回新 fd 的调用必须支持等价于 `O_CLOEXEC` 的 flag（第 114-122 行）。
  4. 涉及文件名参数时要考虑提供 `xyzzyat()` 变体（第 130-148 行）。
  5. 涉及特权操作要用恰当的 capability 位，避免滥用 `CAP_SYS_ADMIN`（第 154-161 行）。
  6. 操作其它进程要用 `ptrace_may_access()` 校验（第 163-167 行）。
  7. 64 位参数尽量落在奇数位参数位置（第 169-173 行）。
  8. `sys_xyzzy()`/`compat_sys_xyzzy()` 只能被 syscall 入口表调用，内核内部复用要走单独的 `ksys_xyzzy()` 辅助函数，x86_64 自 v4.17 起是硬性要求（第 575-600 行）。
  9. 必须有 `kernel/sys_ni.c` 里的 `COND_SYSCALL` 兜底（第 225-228 行）。
  10. 必须配 `CONFIG` 选项、selftest、man page（第 230-248、538-572 行）。
  11. **7.0 新现状**：自 6.11 起，多个架构（arc/arm64/csky/hexagon/loongarch/nios2/openrisc/riscv）不再需要改 `include/uapi/asm-generic/unistd.h`，改为统一改 `scripts/syscall.tbl`（第 251-295 行）——这是对种子假设 10 的重要修正：`unistd.h` 手工表项正在被 `syscall.tbl` 取代，7.0 处于新旧并存阶段。
- **强制手段**：`sys_ni.c` 的编译期占位（没写 `COND_SYSCALL` 的话系统调用号对应的符号在禁用配置下链接不到——弱强制，更多是约定）；`scripts/syscalltbl.sh` 对表排序/去重做脚本级检查（第 59-62 行：`if [ $nxt -gt $nr ]; then echo "error: ... not sorted or duplicates"`）。
- **典型实现者**：`kernel/sys_ni.c:39-42`（`COND_SYSCALL(io_setup); COND_SYSCALL_COMPAT(io_setup); COND_SYSCALL(io_destroy); COND_SYSCALL(io_submit);`）。
- **复现计数**：`SYSCALL_DEFINE` 790 处，`COND_SYSCALL(` 280 处。
- **7.0 现状**：见上文第 11 条——`syscall.tbl` 机制正在扩散替代 `unistd.h` 手写表，属于明确的"趋势"记录。
- **业务类比（猜想）**：对外 API 网关的"路由表 + 默认 404 处理器"——每个 API 在路由表里登记一行，没注册的路径统一走一个确定的"未实现"处理器，而不是让请求落到未定义行为。
- **与其它形状的关系**：和 13.4（设备表自动装配）、13.14（代码生成）同属"表→脚本→产物"链条，但 13.9 的产物直接影响 ABI 编号这种不可回退的承诺，比普通代码生成更严格。
- **置信度**：高，文档逐条规则直接读到并引用行号。

### 13.10 可扩展结构体 ABI（copy_struct_from_user）

- **本质**：用一个工具函数把"结构体变大的历史遗留兼容问题"标准化：小请求补零、大请求必须尾部全零，一次调用同时解决"旧用户态调新内核"和"新用户态调旧内核"两个方向的兼容性。
- **内核里解决的问题**：系统调用的参数结构体需要长期演进（新增字段），`adding-syscalls.rst` 建议的"size 字段 + 零值兼容"模式如果每个调用都手写容易出错（忘记检查尾部是否为零、忘记补零），需要一个统一、经过 fuzz 测试的函数。
- **骨架**：`include/linux/uaccess.h:394-417` 的 `copy_struct_from_user()` 本身就是骨架也是槽位（它是一个通用内联函数，不是框架回调）：
  ```c
  static __always_inline __must_check int
  copy_struct_from_user(void *dst, size_t ksize, const void __user *src, size_t usize)
  {
      size_t size = min(ksize, usize);
      size_t rest = max(ksize, usize) - size;
      if (WARN_ON_ONCE(ksize > __builtin_object_size(dst, 1)))
          return -E2BIG;
      if (usize < ksize) {
          memset(dst + size, 0, rest);
      } else if (usize > ksize) {
          int ret = check_zeroed_user(src + size, rest);
          if (ret <= 0)
              return ret ?: -E2BIG;
      }
      if (copy_from_user(dst, src, size))
          return -EFAULT;
      return 0;
  }
  ```
- **不变式**（原文注释，`uaccess.h:381-392`）：
  1. `usize == ksize`：原样拷贝。
  2. `usize < ksize`：旧用户态调新内核，`dst` 尾部 `(ksize-usize)` 字节清零。
  3. `usize > ksize`：新用户态调旧内核，内核不认识的尾部字节必须全为零，否则返回 `-E2BIG`（意味着"你传了内核不懂的新字段，但没有把它当成默认值 0 来兼容，我拒绝悄悄丢弃数据"）。
  4. 调用方必须自己先做 `usize > PAGE_SIZE` 和 `usize < FOO_SIZE_VER0` 的粗粒度检查（文档的推荐用法片段，`uaccess.h:364-379`）——即这个函数不包办所有校验，只管"结构体版本插值"这一件事。
- **强制手段**：`WARN_ON_ONCE(ksize > __builtin_object_size(dst, 1))` 编译器内建对象大小检查；`-E2BIG`/`-EFAULT` 的明确错误契约；KUnit 测试覆盖三种大小关系（`lib/tests/usercopy_kunit.c:105-171`）。
- **典型实现者**：`kernel/fork.c:2819`（`copy_struct_from_user(&args, sizeof(args), uargs, usize)`，用于 `clone3`）、`fs/open.c:1405`（`openat2` 的 `how` 参数）、`kernel/sched/syscalls.c:890` 和 `kernel/events/core.c:13524`（`sched_setattr`/`perf_event_open` 的 `attr` 结构体）、`fs/xattr.c:729,868`（新版 xattr 系统调用）。
- **复现计数**：`rg -n "copy_struct_from_user" -r` 直接调用者（非 iommu/sockptr 等再封装）约 15 处：`fs/file_attr.c`、`fs/open.c`、`fs/xattr.c`（2 处）、`fs/namespace.c`（2 处）、`fs/proc/task_mmu.c`、`kernel/fork.c`、`kernel/seccomp.c`、`kernel/nstree.c`、`kernel/trace/trace_events_user.c`（2 处）、`kernel/sched/syscalls.c`、`kernel/events/core.c`、`io_uring/openclose.c`、`security/landlock/syscalls.c`，另有多个驱动（`drivers/iommu/*`、`drivers/gpu/drm/*`、`drivers/vfio/*`）通过 `iommu_copy_struct_from_user`/`sockptr` 等包装再调用，调用面广且跨子系统（满足复现性判据）。
- **7.0 现状**：被 `iommu_copy_struct_from_user`（`include/linux/iommu.h:425-513`）、`sockptr` 等进一步包装成领域专用版本，说明这个基础设施正在被更多子系统复用而不是被替代。
- **业务类比（猜想）**：API 请求体的向前/向后兼容解析——老客户端传的字段用默认值补齐，新客户端传的、服务端还不认识的字段必须显式声明"我知道你不认识，但我允许你忽略"（通过置零），否则拒绝请求而不是静默丢弃用户的真实意图。这是填补 README 空白里"对外接口的版本演进"的直接候选。
- **与其它形状的关系**：是 13.9（系统调用）参数设计规则（`adding-syscalls.rst` 第 79-103 行）的标准化实现；也呼应 ioctl 的类似扩展需求（13.11）。
- **置信度**：高，函数实现、注释、测试、调用者都直接读到。

### 13.11 ioctl 编号编码（ioctl-number-encoding）

- **本质**：`_IO`/`_IOR`/`_IOW`/`_IOWR` 把"方向（读/写/无）、设备类型、序号、参数结构体大小"编码进一个 32 位整数，内核和用户态凭这个数字就能做基本的合法性校验（而不是信任调用方声明的大小）。
- **内核里解决的问题**：ioctl 本身是无类型的 `(fd, request, arg)` 三元组，容易出现驱动误解析、版本不兼容；用编号自带元信息可以在分发层做一部分自动校验。
- **骨架/槽位**：`include/uapi/asm-generic/ioctl.h:1-60`：
  ```c
  #define _IOC_NRBITS   8
  #define _IOC_TYPEBITS 8
  #define _IOC_SIZEBITS 14   /* 可被架构覆盖 */
  #define _IOC_DIRBITS  2
  #define _IOC_NRSHIFT    0
  #define _IOC_TYPESHIFT  (_IOC_NRSHIFT+_IOC_NRBITS)
  #define _IOC_SIZESHIFT  (_IOC_TYPESHIFT+_IOC_TYPEBITS)
  #define _IOC_DIRSHIFT   (_IOC_SIZESHIFT+_IOC_SIZEBITS)
  ```
  即每个具体 ioctl 由驱动作者用 `_IOR('t', nr, struct foo)` 这类宏一次性声明类型字母、序号、参数类型，宏自动算出 size 字段。
- **不变式**（来自 `botching-up-ioctls.rst`逐条，一并核对种子假设 12）：
  1. 结构体只用固定宽度整型（`__u32`/`__s64`），不要用会在 32/64 位下变化大小的类型（第 30-32 行）。
  2. 所有字段按自身大小对齐并显式 padding，结构体整体按 64 位对齐补齐，否则 32/64 位下 `sizeof` 不一致（第 33-42 行）。
  3. 指针一律用 `__u64` 存储，配 `u64_to_user_ptr` 转换，不要在业务逻辑里直接传递裸 `__u64`（第 44-49 行）。
  4. 要有办法让用户态探测"新 ioctl/新 flag 是否被当前内核支持"（feature flag 或版本号），不能依赖"旧内核会拒绝未知字段"这种事后才发现不成立的假设（第 60-63 行）。
  5. 所有未使用的字段/flag/padding 必须显式检查为 0 并拒绝非法输入，否则会把"垃圾栈内容"固化成事实上的 ABI（第 72-79 行）——与 13.10 的 `copy_struct_from_user` 规则同源。
  6. ioctl 要做数组越界、整数上溢/下溢检查（第 92-97 行）。
  7. ioctl 应该是可重入/可被信号中断重启的（第 106-114 行）。
  8. 动态创建的资源生命周期要绑定文件描述符，支持 `O_CLOEXEC`（第 176-181 行）。
  9. 时间要用 `CLOCK_MONOTONIC`，超时用绝对时间而非相对时间（第 135-157 行）。
  10. 并非所有新功能都要开新 ioctl：per-device 配置优先用 sysfs，纯测试用途可以考虑 debugfs（并明确标注 debugfs "没有稳定 ABI 的承诺"，第 213-218 行——与种子假设 9 完全吻合）。
- **强制手段**：以上大多数规则是**约定/评审清单**，没有编译期强制（这正是文档存在的原因——需要人工审查守住底线），只有"固定宽度整型/对齐"这类可以靠 sparse/CI 工具部分检查。
- **典型实现者**：未在本次预算内具体定位 `_IOR`/`_IOW` 的调用点示例（时间限制），仅确认了宏定义本身——**遗留疑问**。
- **复现计数**：未执行精确统计（预计数千处，超出本次预算）。
- **7.0 现状**：未做历史对比。
- **业务类比（猜想）**：请求码里编码元数据（如 HTTP method + resource type + version）用于网关层做统一的格式校验，而不是让每个处理器各自裸力解析——对应 README 空白里的"规则表"思路的一个变体。
- **与其它形状的关系**：与 13.10 共享"未知字段必须拒绝"的不变式，是同一套"扩展性契约"分别在系统调用层和 ioctl 层的体现。
- **置信度**：中——文档规则核对完整，但缺少代码实现者证据，复现计数未做，留待核查或后续补充。

### 13.12 异常修复表（extable）——种子之外的发现

- **本质**：用一张编译期生成、链接期排序的"故障地址→修复地址"只读表，取代运行时的显式错误处理分支；CPU 异常处理程序按发生异常的指令地址在表里二分查找，找到就跳到修复代码，找不到就是真正的内核 bug（oops）。
- **内核里解决的问题**：`copy_from_user` 这类访问用户内存的指令可能因为用户传了非法指针而触发缺页异常，但这类"预期内会出错"的指令不能用重量级的 try/catch，必须是零运行时开销的机制——用静态表在异常发生的那一刻去查，比在每条访存指令前加检查代码快得多。
- **骨架**：`kernel/extable.c:29-56`：`search_exception_tables()` 在 `__start___ex_table`/`__stop___ex_table` 之间二分查找当前故障地址（`kernel/extable.c:47-56`，函数名已确认，内部实现未逐行读取）；`include/linux/extable.h:11-16` 声明 `search_extable`/`sort_extable` 为公共契约。
- **槽位**：
  ```c
  #define _ASM_EXTABLE_TYPE(from, to, type) \
      " .pushsection __ex_table, \"aM\", @progbits, ...\n" \
      " .long (" #from ") - .\n" \
      " .long (" #to ") - .\n" \
      " .long " __stringify(type) " \n" \
      " .popsection\n"
  #define _ASM_EXTABLE(from, to) _ASM_EXTABLE_TYPE(from, to, EX_TYPE_DEFAULT)
  ```
  （`arch/x86/include/asm/asm.h:190-229`）贡献者在内联汇编/汇编文件里给一条可能出错的指令标一个 `_ASM_EXTABLE(from, to)`，`from` 是可能出错的指令地址，`to` 是出错后要跳转到的修复代码地址。
- **不变式**：
  1. 表项必须按地址排序以支持二分查找——`RO_EXCEPTION_TABLE`/`RO_EXCEPTION_TABLE_ALIGN` 在链接脚本里专门处理对齐（`include/asm-generic/vmlinux.lds.h:80-83,561`），`sort_extable()` 的存在本身说明排序是运行前必须满足的不变式而非自然顺序。
  2. 表只读（落在 `.rodata` 段的 `RO_EXCEPTION_TABLE`），防止运行时被篡改成任意跳转目标——这是一种"用只读内存替代权限检查"的强制手段。
  3. 每条记录额外带 `type` 字段（`EX_TYPE_DEFAULT` 等），允许修复逻辑按类型分派（例如"返回 -EFAULT"和"清零寄存器后继续"是不同处理方式），这是比纯粹跳转更结构化的错误处理协议。
- **强制手段**：只读段 + 编译期排序 + 二分查找算法（找不到就是真 oops，不会把异常当成合法输入默默处理）。
- **典型实现者**：x86 的 `_ASM_EXTABLE` 宏被用户态拷贝函数广泛使用（文件未逐一列出，但 `include/linux/uaccess.h` 的 `copy_from_user` 系列在 x86 实现中依赖此机制，属于合理推断，标注为"未逐一核实调用点"）。
- **复现计数**：`rg -c "_ASM_EXTABLE" -g"*.[chS]" arch/x86` → 217 处。
- **7.0 现状**：`type` 字段和 `_ASM_EXTABLE_TYPE_REG`（带寄存器参数的变体）是比早期内核更精细化的扩展，说明这套机制还在持续演进而非冻结。
- **业务类比（猜想）**：声明式的"异常补偿规则表"——与其在每处可能失败的调用后面写 try/catch，不如维护一张"操作→失败时的补偿动作"的静态映射表，运行时按失败发生的位置查表决定补偿策略。这正好对应 README 空白提到的"跨步骤的补偿回滚"。
- **与其它形状的关系**：和 13.2（链接段登记表家族）同源（都是"声明处登记、链接器/构建期汇总、core 运行时扫描"），但用途从"启动注册"转向"故障恢复"，是同一机制家族里一个此前未被种子假设覆盖的分支。
- **置信度**：高（机制证据扎实），但具体调用点抽查不足，标记为中-高。

### 13.13 头文件静态内联空桩（Kconfig 特性开关）——种子之外的扩展

- **本质**：每个可选特性在头文件里提供"真实声明"和"`static inline` 空桩/占位值"两套定义（由 `#ifdef CONFIG_X / #else` 切换），调用方代码里永远不出现 `#ifdef`，只管正常调用函数；编译器在特性关闭时会把空桩内联掉，零运行时开销。
- **内核里解决的问题**：Kconfig 带来数千个可选特性组合，如果每个调用点都写 `#ifdef CONFIG_X ... #endif` 会让业务逻辑代码充满预处理分支，难以阅读和测试；把"开关"下推到头文件的一层，业务代码保持干净。
- **骨架**：`IS_ENABLED`/`IS_BUILTIN`/`IS_MODULE` 三个宏（`include/linux/kconfig.h:50-73`）把 `CONFIG_X` 的三态（内建/模块/关闭）统一成布尔表达式，可以直接用在运行时 `if` 里而不是预处理器里（即"把编译期判断伪装成运行时判断，但编译器会常量折叠掉"）。
- **槽位示例**：
  ```c
  #ifdef CONFIG_MEMORY_HOTPLUG
  #define __meminit
  #define __meminitdata
  #define __meminitconst
  #else
  #define __meminit     __init
  #define __meminitdata __initdata
  #define __meminitconst __initconst
  #endif
  ```
  （`include/linux/init.h:81-89`，这是宏级空桩；函数级空桩的典型形态是 `static inline int foo(...) { return 0; }` 放在 `#else` 分支）。
- **不变式**：空桩的返回值必须和"调用方认为失败/无操作"的语义一致（例如返回 0、返回 NULL、什么都不做），否则调用方在特性关闭时会得到错误的隐式行为——这是没有编译器强制的纯约定。
- **强制手段**：无直接的自动化强制手段（约定靠评审和两套实现各自编译验证：CI 需要同时构建 `CONFIG_X=y` 和 `=n` 两种配置，才能发现双态定义不一致）。
- **典型实现者**：`init.h:81-89`（`__meminit` 家族）、`include/linux/proc_fs.h:107-108` vs `195-197`（`proc_create_single`/`proc_create_seq` 在 `CONFIG_PROC_FS` 关闭时整体变成 `({NULL;})`）。
- **复现计数（估算方法）**：`grep -rl "^#else$" include/linux/*.h | wc -l` → 597 个头文件含至少一处顶层 `#else`（粗略代理指标，包含非"空桩"用途的 `#else`，是上界不是精确值）；`grep -rn "static inline.*{ return 0; }\|static inline.*{ }"` → 639 处直接匹配"空函数体"模式（同样是启发式估算，可能漏掉"return NULL"、"return -ENOSYS"等其它空桩写法，也可能误包含非特性开关用途的空函数）。真实规模应显著高于这两个数字（未统计 include/ 以外目录、未统计多行空桩）。
- **7.0 现状**：`IS_ENABLED()` 这种"运行时写法、编译期常量折叠"的宏化方案是对直接写 `#ifdef` 的进一步替代趋势（头文件注释和用法均指向这一方向，但未做历史版本对比，不确定是否是 7.0 新增）。
- **业务类比（猜想）**：Feature Flag 的"空实现兜底"——功能开关关闭时，与其在业务逻辑里到处判断开关状态，不如让开关模块本身提供一个无操作的默认实现，业务代码永远只调用同一个接口。
- **与其它形状的关系**：是 Kconfig 特性模型（种子 13）的配套写法规约，贯穿几乎所有分区，是一种"风格形状"而非"控制流形状"，粒度比其它条目更细碎，置信度打折扣的原因也在此——"复现性"虽然数字很大，但每个实例都很微小，同构性弱于其它条目。
- **置信度**：中，机制本身明确，但估算方法粗糙、未深入验证具体实例的业务含义一致性。

### 13.14 代码生成：规格表→脚本→生成代码

- **本质**：若干子系统把"大量重复样板代码"外包给构建期脚本：维护者只写一张结构化的输入表（.tbl / .h 宏列表），脚本读表生成最终头文件/源文件，生成物禁止手改。
- **内核里解决的问题**：atomic 操作有十几种基础操作 × 多种内存序变体 × 多种类型（int/long/s64），手写组合代码量极大且容易出错；SELinux 的权限类/权限位需要同时生成内核头文件和用户态策略编译器的输入；系统调用表需要同时驱动多种产物（头文件、入口表）。统一用"表驱动生成"避免这些样板代码漂移。
- **骨架**：各自的生成脚本是"骨架"：
  - `scripts/atomic/gen-atomics.sh:1-20` 读 `atomics.tbl`，依次调用 `gen-atomic-instrumented.sh`、`gen-atomic-long.sh`、`gen-atomic-fallback.sh`、`gen-rust-atomic-helpers.sh`，产物直接写回 `include/linux/atomic/*.h` 和 `rust/helpers/atomic.c`，并在文件末尾附加一行 `// <sha1sum>` 哈希（脚本第 15-20 行附近），是一种"生成物自带校验和、防止被手工改动后不被发现"的强制手段。
  - `security/selinux/Makefile:27-40`：`flask.h`/`av_permissions.h` 由 `genheaders`（编译自 `security/selinux/genheaders.c`，读取 `classmap.h` 里声明式的权限位宏）生成，`classmap.h` 本身也是手写的声明式表（`COMMON_FILE_PERMS`、`COMMON_CAP_PERMS` 等宏列出字符串数组，`security/selinux/include/classmap.h:1-30`）。
  - `scripts/syscalltbl.sh`（见 13.9）是第三条独立的表驱动生成链。
- **槽位**：维护者只需要在 `.tbl` 文件或 `classmap.h` 的宏列表里加一行/一个字符串，不碰生成脚本本身。
- **不变式**：
  1. 生成物不应手改（`gen-atomics.sh` 把 sha1 写入生成文件尾部，意味着生成文件有"校验和"概念，手改后校验和失配可被发现，尽管本次未确认是否有专门的校验脚本去对比这个哈希——标记为"机制存在，强制步骤未核实"）。
  2. 表的格式有严格列定义（`atomics.tbl` 开头大段注释定义 `name/meta/args` 列语义，`scripts/atomic/atomics.tbl:1-20`；`scripts/syscalltbl.sh` 开头注释定义 `NR ABI NAME [NATIVE] [COMPAT]` 列）。
  3. `syscalltbl.sh` 显式检查表排序：`if [ $nxt -gt $nr ]; then echo "error: ... not sorted"`（脚本第 59-62 行），表没排好序直接构建失败——这是脚本级强制，比普通注释约定更硬。
- **强制手段**：生成脚本自身的格式/排序校验（构建失败）、生成文件尾部的哈希（弱校验，具体谁来比对未核实）、Makefile 依赖规则保证表变了就重新生成（`security/selinux/Makefile:31` 的依赖规则）。
- **典型实现者**：`scripts/atomic/atomics.tbl`（本身就是实现实例）、`security/selinux/include/classmap.h:1-30`（`COMMON_FILE_PERMS`/`COMMON_CAP_PERMS` 等）、`scripts/syscall.tbl`（414 行）、`arch/x86/entry/syscalls/syscall_64.tbl`（443 行）。
- **复现计数**：至少 3 条相互独立的"表→脚本→产物"链路（atomic、selinux classmap、syscall table），均在本次会话里直接确认存在对应的 `.tbl`/声明表文件和生成脚本。另外 `tools/docs/get_abi.py` 虽然不生成代码，但是"结构化文档→脚本→校验/产出"的同构实例（证据：`tools/docs/get_abi.py:1-40` 导入 `abi.abi_parser`/`abi.abi_regex` 解析 `Documentation/ABI/` 下的半结构化文本）。
- **7.0 现状**：`gen-rust-atomic-helpers.sh` 是面向 Rust-for-Linux 的新增产物路径，说明这套生成基础设施正在被扩展以服务新语言绑定，而不只是 C 头文件。
- **业务类比（猜想）**：从一份结构化的"业务规则表"（Excel/YAML）生成多语言 SDK 或多端校验代码——维护者只改规则表，所有下游产物自动同步，避免手工维护多份重复逻辑产生的漂移。
- **与其它形状的关系**：与 13.9（系统调用表）、13.4（设备表→别名）共享"表驱动生成"的思想，但 13.14 强调的是"生成物进入源码仓库、构建期而非启动期生效"，粒度在构建系统层面而非运行时。
- **置信度**：高，三条链路都直接读到输入表和生成脚本。

## 种子假设核对

| 种子 | 结论（证实/部分证实/证伪） | 证据 | 说明 |
|---|---|---|---|
| 1. initcall 分级 + module_init 等于 device_initcall | 证实 | `include/linux/init.h:293-311`，`include/linux/module.h:100-130` | 内建态下 `device_initcall` 等全部被定义为 `module_init(fn)` 的逆方向等价（非模块态里 `xxx_initcall(fn)` 宏展开为 `module_init(fn)`），验证了种子描述的等价关系。 |
| 2. 「声明处登记、链接器汇总」的其它表 | 部分证实 | `include/asm-generic/vmlinux.lds.h:244-394,945-989` | `__setup`/`early_param`/`LSM_TABLE`/`KUNIT_TABLE`/`IRQCHIP_OF_MATCH_TABLE` 均确认存在；"调度类"注册证实为 `DEFINE_SCHED_CLASS` 宏（落 `.data..sched.class` 段，未在 vmlinux.lds.h 中找到独立命名的"调度类表"链接段扫描逻辑，只确认了 `SCHED_DATA` 段存在，未深入核实是否有运行时遍历，故标"部分证实"）；tracepoint 的表机制确认存在（`TRACEPOINT_STR()`/`__tracepoints`），但未深入读 `kernel/tracepoint.c` 的遍历逻辑。 |
| 3. 模块边界：EXPORT_SYMBOL* + MODULE_IMPORT_NS + 必填 LICENSE/DESCRIPTION | 部分证实 | `scripts/mod/modpost.c:1598-1620` | `MODULE_LICENSE` 缺失是构建 **error**（真必填）；`MODULE_DESCRIPTION` 缺失只是 **warn**，不是硬性必填——种子描述"必填"对 DESCRIPTION 不准确，需要修正为"强烈建议但非强制"。 |
| 4. MODULE_DEVICE_TABLE 经 file2alias 生成别名 | 证实 | `include/linux/module.h:242-257`，`scripts/mod/file2alias.c:1-18` | 命名约定、生成脚本、用途均核实。 |
| 5. module_param/kernel_param_ops/module_param_cb + perm 编译期检查 | 证实 | `include/linux/moduleparam.h:139-199,441-521` | `param_check_##type` 做编译期类型检查，`module_param_cb` 接自定义 ops 均存在；perm 本身是否有编译期合法性检查（例如不允许同时 WRITE+无 store）未深入核实，标记遗留疑问。 |
| 6. sysctl 表 ctl_table + register_sysctl + extra1/extra2 + 是否要求 const | 证实（含关键修正） | `include/linux/sysctl.h:77-90,241-264`，`fs/dcache.c:202` | 结构字段契约和 register_sysctl 均确认；**7.0 确实要求 `const struct ctl_table`**（抽查 5 个文件全部是 const 声明），这是相对旧内核的明确变化，直接回答了种子里提出的疑问。 |
| 7. sysfs：struct attribute + sysfs_emit 唯一写法 + is_visible + 一文件一值 + 需登记 ABI 文档 | 部分证实 | `include/linux/sysfs.h`（495-497, is_visible 附近），`scripts/checkpatch.pl:7541-7546` | `sysfs_emit` 和 `is_visible` 机制确认存在，checkpatch 对 `sysfs_emit` 格式有强制检查；"一个文件一个值"和"必须在 Documentation/ABI 登记"两点本次未找到直接强制证据（后者更多是流程约定而非工具强制），标记未完全核实。 |
| 8. configfs：mkdir 建对象，config_item_type/configfs_item_operations/CONFIGFS_ATTR | 证实 | `include/linux/configfs.h:65-144` | 宏和结构体均确认存在；具体某个真实驱动使用者本次未展开阅读，留待核查。 |
| 9. debugfs 不承诺稳定 ABI，不检查创建函数返回值 | 证实（前半部分，来自旁证） | `Documentation/process/botching-up-ioctls.rst:213-218` | 文档明确说 debugfs "has its disclaimer of not having a stable ABI"；"不检查创建函数返回值"的约定本次未在 `fs/debugfs/` 代码或文档中直接找到文字佐证，只是业界常见说法，标记为"未直接核实"。 |
| 10. SYSCALL_DEFINEn + syscall.tbl 生成头文件和表 + sys_ni.c 的 COND_SYSCALL 桩 | 证实（含重要修正） | `Documentation/process/adding-syscalls.rst:196-295`，`kernel/sys_ni.c:25-42` | 机制证实；**修正**：自 6.11 起多个非 x86 架构已经不再使用 `include/uapi/asm-generic/unistd.h` 手写表，转为统一用 `scripts/syscall.tbl`，这是比种子假设更新的现状，7.0 处于新旧机制并存阶段。 |
| 11. copy_struct_from_user 规则 + clone3/openat2 等使用者 + 未知标志位必须拒绝 | 证实 | `include/linux/uaccess.h:347-417`，`kernel/fork.c:2819`，`fs/open.c:1405` | 规则原文、三种大小关系、clone3/openat2 的真实调用点均核实；"未知标志位必须拒绝"是 ioctl/syscall 设计规则（`adding-syscalls.rst:70-77`）而非 `copy_struct_from_user` 本身的职责，种子把两个不同层次的规则合并表述，已在条目里拆开说明。 |
| 12. ioctl 编号编码 _IO/_IOR/_IOW/_IOWR | 证实 | `include/uapi/asm-generic/ioctl.h:1-60` | 编码方案核实；具体宏定义本身（`_IOR`等）本次未读到最终展开形式，但方向位/大小位的编码逻辑已确认。 |
| 13. Kconfig depends/select/imply/choice，obj-$(CONFIG_X)，IS_ENENABLED，头文件空桩 | 部分证实 | `include/linux/kconfig.h:50-73`，`include/linux/init.h:81-89` | `IS_ENABLED`/空桩模式均证实；`depends on`/`select`/`imply`/`choice` 的 Kconfig 语言本身本次未读 `scripts/kconfig/` 或 `Documentation/kbuild/kconfig-language.rst`（预算限制，未覆盖），标记未核实。 |
| 14. scripts/atomic/ 生成 atomic API，classmap.h 生成 SELinux 头，系统调用表生成，生成物有"不要手改"标记 | 证实 | `scripts/atomic/gen-atomics.sh:1-20`，`security/selinux/Makefile:27-40`，`scripts/syscalltbl.sh` | 三条生成链全部确认；"生成物头部不要手改"的具体文字标记本次未在生成的 `.h` 文件里直接读到（因为生成物不在只读源码树的 `scripts/`/`security/selinux/include/` 范围内可直接定位，需要实际跑 generator 才能看到产物——而本次按规则不可构建/执行脚本），标记为"机制合理推断，未见生成物原文"。 |
| 15. __init/__exit/__initdata + modpost section mismatch 检查 | 证实 | `include/linux/init.h:43-104` | `__init`/`__exit`/`__initdata`/`__ref` 等宏定义及其用途注释（防止 section mismatch）均核实；modpost 具体检查逻辑本次未深入读代码，仅凭 init.h 注释佐证。 |
| 16. modversions 符号 CRC、vermagic | 证实（框架层面） | `include/linux/vermagic.h:14-31`，`kernel/module/version.c:1-140` | `MODULE_VERMAGIC_*` 系列宏、`modversion_info`/`modversion_info_ext` 结构体均确认存在；CRC 计算细节本次未深入读。 |
| 17. Documentation/ABI 四级稳定性分级 | 证实 | `Documentation/ABI/README:7-86` | stable/testing/obsolete/removed 四级定义、迁移规则、每份文档的 What/Date/KernelVersion/Contact/Description/Users 字段格式全部核实。 |
| 18. procfs 样板消除：proc_create_single、proc_create_seq | 证实 | `include/linux/proc_fs.h:102-108,195-197` | 两个宏确认存在，且在 `CONFIG_PROC_FS` 关闭时有对应空桩（`({NULL;})`），同时也是 13.13 条目的一个具体例证。 |

## 种子之外的发现

1. **异常修复表（extable）**：`_ASM_EXTABLE` 把"可能出错的指令地址→修复地址"做成一张只读、排序、按类型分派的表，运行时发生缺页异常时二分查找决定如何恢复，是"用静态数据表替代显式错误处理分支"的典型范例，x86 下有 217 处使用。证据：`arch/x86/include/asm/asm.h:190-229`、`kernel/extable.c:29-56`、`include/linux/extable.h:9-27`。已写成完整条目 13.12。
2. **ctl_table 的 const 化**：7.0 把 sysctl 表统一声明为 `const struct ctl_table`（抽查 5 个文件 100% 命中），这是比种子假设更明确的现状——不仅"可能要求 const"，而是已经是普遍约定，属于种子假设之外、通过代码核实才发现的具体演进事实。
3. **MODULE_INFO 的通用键值段**：`MODULE_INFO(tag, info)` 把任意 `tag=info` 字符串写进 `.modinfo` 段（`include/linux/moduleparam.h:32-39`），`MODULE_ALIAS`/`MODULE_LICENSE`/`MODULE_SOFTDEP`/`__MODULE_PARM_TYPE` 等都是它的特化实例——这是一个比 EXPORT_SYMBOL/DEVICE_TABLE 更底层、更通用的"向模块二进制里追加任意结构化元数据，供用户态工具（modinfo/depmod/udev）解析"的机制，种子假设里分别提到了 LICENSE/DESCRIPTION/DEVICE_TABLE，但没有点出它们共享同一个底层通用机制。

## 本分区特别问题的回答

**「vmlinux.lds.h 里所有声明处登记、链接器汇总的表」清单**：见 13.2 条目正文，至少包含：initcall（8 级 + early + con）、`__setup`/`early_param`（`.init.setup` 段，证据 `include/linux/init.h:332-338`，未在 vmlinux.lds.h 里逐一确认其具体段名拼接位置，标记部分未核实）、`LSM_TABLE`/`EARLY_LSM_TABLE`、`OF_TABLE` 家族（timer/irqchip/clk/reservedmem/cpu_method/cpuidle_method）、`ACPI_PROBE_TABLE`、`THERMAL_TABLE`、`KUNIT_TABLE`/`KUNIT_INIT_TABLE`、`FTRACE_EVENTS`/`TRACE_SYSCALLS`/`TRACE_PRINTKS`/`TRACEPOINT_STR`、`BPF_RAW_TP`、`EARLYCON_TABLE`、`__param`（module_param 表）、`__modver`（MODULE_VERSION 表）、`__ksymtab`/`__ksymtab_gpl`/`__kcrctab`/`__kcrctab_gpl`（排序后的导出符号表）、`RO_EXCEPTION_TABLE`（异常修复表）、`KPROBE_BLACKLIST`、`ERROR_INJECT_WHITELIST`、`LIKELY_PROFILE`/`BRANCH_PROFILE`。遍历者：`init/main.c`（initcall/setup/param）、各子系统自己的 core 代码（未逐一确认，例如 LSM 遍历在 `security/security.c`、tracepoint 遍历在 `kernel/tracepoint.c`，本次未读）。

**copy_struct_from_user 全部使用者**：直接调用者统计见 13.10（约 15 处跨 fs/kernel/security/io_uring），加上通过 `iommu_copy_struct_from_user`（`include/linux/iommu.h`）、`sockptr_t`（`include/linux/sockptr.h:94`）二次封装的间接使用者（`drivers/iommu/*`、`drivers/gpu/drm/imagination,panthor`、`drivers/vfio/*`、`drivers/platform/*` 等约 10+ 处）。规则原文见 13.10 条目内引用的 `include/linux/uaccess.h:347-417` 完整注释。

**adding-syscalls.rst 与 botching-up-ioctls.rst 的规则逐条**：分别列在 13.9 和 13.11 条目的"不变式"部分，均附文档行号。

**Documentation/ABI 条目格式 + 校验工具**：格式见 13.17（ABI README 条目核对表）：`What/Date/KernelVersion/Contact/Description/Users` 五字段，四级目录 `stable/testing/obsolete/removed`。校验工具：`tools/docs/get_abi.py`（解析并可能做格式/正则校验，`tools/docs/get_abi.py:1-40` 确认其导入了 `abi.abi_parser`/`abi.abi_regex`/`abi.system_symbols` 等模块，具体校验规则本次未深入读子模块）。未在 `scripts/` 目录本身找到独立的 ABI 校验脚本——校验工具实际落在 `tools/docs/` 而不是种子假设预期的 `scripts/`，这是一个值得记录的位置偏差。

**代码生成普查**：三条确认的"表→脚本→产物"链路见 13.14（atomic/selinux classmap/syscall table），外加 `tools/docs/get_abi.py` 这种"文档→脚本→结构化校验"的同构变体。产物是否入库：`scripts/atomic/*.sh` 的产物 `include/linux/atomic/*.h` 按内核惯例是**入库**的生成文件（生成脚本独立存在于 scripts/ 且不作为普通构建步骤自动跑，意味着维护者手动跑脚本后把结果提交到仓库）；`security/selinux/{flask.h,av_permissions.h}` 则是**构建期生成、不入库**（`security/selinux/Makefile:27-40` 显示 `genhdrs` 是构建依赖目标，会在每次构建时从 `classmap.h` 重新生成）——两种策略并存，取决于产物是否需要跨架构/跨工具链稳定可见。

**头文件空桩规约的规模（估算方法与数字）**：方法一，`grep -rl "^#else$" include/linux/*.h | wc -l` → 597 个头文件至少含一处顶层 `#else` 分支（上界，包含非空桩用途的 `#else`）；方法二，`grep -rn "static inline.*{ return 0; }\|static inline.*{ }"` → 639 处直接匹配"返回 0 / 空函数体"的内联函数模式（下界，遗漏了 `return NULL`/`return -ENOSYS` 等其它常见空桩返回值，也仅统计了 `include/linux/` 而非全部 `include/`）。结论：真实规模应显著高于 639，但精确量化需要更复杂的启发式（匹配"同名函数出现两次，一次在 `#ifdef` 内一次在 `#else` 内"），本次预算内未实现，如实标注为估算而非精确值。

## 本分区最值得产品化的 3 个形状及理由

1. **13.10 可扩展结构体 ABI（copy_struct_from_user）**：直接填补 README 提到的"对外接口的版本演进"空白，规则简单（三行判断）、强制手段清晰（E2BIG/EFAULT 契约 + KUnit 测试），且已在 15+ 个跨子系统调用点验证了复现性，是五要素最整齐的一个。
2. **13.6 sysctl 声明式表 / 13.5 模块参数声明式槽位（建议合并产品化）**：二者是同一个"声明式键值配置表"思想在两个暴露面的独立重复实现，强烈符合判定标准里的"复现性"，且天然对应业务系统里的"配置中心/功能开关"场景，落地价值最直接。
3. **13.2 链接段登记表家族（含 13.12 异常修复表）**：这是内核里复现次数最多、最底层的协作范式——"贡献者只管声明，框架在构建期/启动期自动汇总遍历"，覆盖面极广（从 initcall 到 LSM 到异常处理），业务类比可以延伸到"插件注册表""补偿规则表"等多个方向，是最具迁移潜力的骨架模式，但代价是需要配套的构建期工具链支持，落地成本高于前两个。

## 遗留疑问 / 未完成部分

- 13.5（module_param）、13.7（sysfs 属性）、13.8（configfs）、13.11（ioctl）四个条目缺少充分的"典型实现者"代码摘录或精确复现计数，已在各自条目内如实标注，建议核查 agent 优先针对这四处补充 `path:line` 证据。
- Kconfig 语言本身（`depends on`/`select`/`imply`/`choice`）未读 `scripts/kconfig/` 或 `Documentation/kbuild/kconfig-language.rst`，种子假设 13 的这部分未核实，仅核实了运行时侧的 `IS_ENABLED`/空桩写法。
- `fs/sysfs/`、`fs/kernfs/`、`fs/configfs/`、`kernel/params.c`、`fs/proc/proc_sysctl.c` 的具体实现（而非头文件契约）均未深入阅读，本分区的"骨架"描述更多来自头文件注释和宏展开推断，建议后续补读这几个实现文件。
- `MODULE_INFO` 段是否也在 `vmlinux.lds.h` 有专门拼接位置、以及 `.modinfo` 段如何被 `modinfo` 工具解析，本次未读 `kernel/module/main.c`，留作疑问。
