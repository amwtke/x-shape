# Zone 15：强制手段（静态部分）

> 范围：Documentation/process、Documentation/maintainer、Documentation/dev-tools、scripts/ 下的检查脚本、顶层 Makefile 与 scripts/Makefile.warn、compiler_types.h 等。
> 源码树：`../linux-7.0`，所有路径相对该根。行号均来自本次会话的 Read/Grep 输出。
> 运行时验证器（lockdep、KASAN、KUnit 等）归 Zone 16，这里只在边界处提及。
> 命令说明：计数用 `rg -o`、`grep -c`、`wc -l`，数字是「本次命令的输出」，不是推断。凡是推断都标了「推断」。

## 分层总表

| 层 | 机制 | 规则如何表达 | 规模 | 由谁在何时运行 | 豁免机制 |
|---|---|---|---|---|---|
| 1 文档约定 | coding-style.rst、submitting-patches.rst、submit-checklist.rst、deprecated.rst、4.Coding.rst、maintainer-*.rst | 自然语言条目，带编号小节和正反例 | coding-style 1294 行 22 节；submit-checklist 137 行 5 组 25 条；deprecated 405 行 12 节；maintainer-tip 848 行；maintainer-netdev 564 行 | 贡献者写之前读，评审者引用 | 「Occasionally, the kernel's coding style will run into conflict」（4.Coding.rst:38 附近）允许与邻近代码一致；各子系统 profile 可覆盖 |
| 1 文档约定 | `.editorconfig`、`.clang-format`、`.rustfmt.toml` | 声明式配置 | .editorconfig 27 行；.clang-format 806 行，ForEachMacros 约 682 行（awk 计段内行数）；.rustfmt.toml 默认设置 | 编辑器/贡献者本地 | 子目录可放自己的 `.clang-format`（clang-format.rst） |
| 2 类型与宏 | sparse 注解：`__user __iomem __percpu __rcu __bitwise __force __nocast __safe` | 类型属性 `address_space(...)`、`noderef`、`bitwise` | `__user` 16279 处、`__iomem` 25308、`__rcu` 1435、`__percpu` 779、`__bitwise` 154（`rg -o '\b__x\b'`） | 平时是空宏（`include/linux/compiler_types.h:76-79`），`C=1/2` 时展开 | `__force` 显式强转 |
| 2 类型与宏 | 编译器属性：`__must_check`、`__printf`、`__nonstring`、`__counted_by`、`__deprecated`、`__cold` 等 | `__attribute__` 包装 | compiler_attributes.h 中 22 个 `#define __x __attribute__`；`__must_check` 1477 处，`__counted_by(` 442 处 | 每次编译 | `(void)` 强转；`__maybe_unused` |
| 2 类型与宏 | 构建期断言：`BUILD_BUG_ON`、`static_assert`、`__same_type`、`__must_be_array` | 宏展开为编译错误 | `include/linux/build_bug.h:50,79`；`compiler_types.h:617,677` | 每次编译 | 无（编译失败） |
| 2 类型与宏 | 上下文分析注解（7.0）：`__guarded_by __must_hold __acquires __releases __must_not_hold` 等 | Clang thread-safety 属性 | `__acquires(` 576、`__releases(` 667、`__must_hold(` 326、`__guarded_by(` 38、`__must_not_hold(` 7；头文件 436 行 | Clang 22+ 且 `CONFIG_WARN_CONTEXT_ANALYSIS=y` | 目录级 opt-in；`__context_unsafe`、`context_unsafe()`；`__no_context_analysis`（仅内部） |
| 3 构建期 | `-Werror=` 与默认警告 | scripts/Makefile.warn 里逐行 `KBUILD_CFLAGS +=` | Makefile.warn 234 行；无条件 `-Werror=` 7 条（implicit-function-declaration、implicit-int、return-type、strict-prototypes、date-time、incompatible-pointer-types、designated-init） | 每次编译，所有人 | `CONFIG_WERROR` 才全局升级为错误 |
| 3 构建期 | `W=1/2/3/c/e` 分级 | `findstring N $(KBUILD_EXTRA_WARN)` 分支 | 四个独立组 | 提交前自查；netdev 要求 allmodconfig+W=1 零新增 | 降噪的 `-Wno-` 在 else 分支 |
| 3 构建期 | modpost | C 程序读 .o 的 ELF | modpost.c 2391 行；`error(`/`fatal(` 约 41 处（`rg '^\s*(warn|error|fatal|merror)\('`），另有 `warn(` | 链接模块时 | `section_white_list`（`modpost.c:741` 起）；`__ref`/`__refdata`（`include/linux/init.h:69-70`） |
| 4 静态分析 | checkpatch.pl | Perl 对补丁行做正则 | 7930 行；消息类型 224 个（去重）；文档化 114 条（checkpatch.rst） | 提交前自查；netdev 的 patchwork bot；评审者 | `--ignore TYPE`、`--types`；按文件类型分支；少数规则对 `$file` 降级为 CHK |
| 4 静态分析 | const_structs.checkpatch | 一行一个结构体名 | 113 行 | 同上 | 行里已含 `const` 或是定义 `struct foo {` 则跳过 |
| 4 静态分析 | coccinelle | SmPL 语义补丁（AST 模式） | 76 个 .cocci 文件，591 个规则块，7 个子目录，8507 行 | `make coccicheck MODE=report/patch`；维护者做全树转换 | 规则内 `depends on` / `!(file in ...)`；Confidence 标注 |
| 4 静态分析 | sparse | 类型检查 | `make C=1/2`，`CHECK = sparse`（Makefile:547） | 贡献者本地 | `__force` |
| 4 静态分析 | kernel-doc | 注释格式解析 | tools/docs/kernel-doc + tools/lib/python/kdoc（4982 行合计） | 每次编译在 `KBUILD_EXTRA_WARN` 非空时（`scripts/Makefile.build:170-173`，`Makefile.lib:260`） | `private:`/`public:` 标记；子系统可选择不写 |
| 4 静态分析 | dt_binding_check / dtbs_check | json-schema（YAML） | 5415 个 .yaml、732 个遗留 .txt（`find`） | `make dt_binding_check dtbs_check` | `additionalProperties: true` 例外 |
| 4 静态分析 | 其它脚本 | 见 15.12 | checkincludes 98 行、checkkconfigsymbols 482、check-uapi 573、checksyscalls 273、spdxcheck 456、checkstack 208 | 各自 make 目标或手动 | — |
| 4 静态分析 | Rust：rustfmt、clippy、rustc lints | Makefile 的 `KBUILD_RUSTFLAGS` 清单 | 约 20 条 `-W/-D` lint（Makefile:478-503 附近） | `make rustfmtcheck`、`CLIPPY=1` | `#[expect]`/`allow` 受文档约束（coding-guidelines.rst:339 起） |
| 5 评审流程 | MAINTAINERS | 带字母前缀字段的纯文本条目 | 29215 行；`M:` 3240、`L:` 3035、`F:` 9477、`S:` 3200、`P:` 21、`K:` 64、`N:` 105 | `get_maintainer.pl`（2655 行）决定发给谁 | `X:` 排除；`.get_maintainer.ignore` |
| 5 评审流程 | 标签规范 | Signed-off-by、Reviewed-by、Fixes:、Closes:、Co-developed-by、Assisted-by | submitting-patches.rst 939 行；checkpatch 对 Fixes/Co-developed-by/Reported-by 有格式检查 | 提交时 checkpatch；维护者合入时 | 无 |
| 5 评审流程 | maintainer profile / handbook | 自然语言，MAINTAINERS 的 `P:` 登记 | 5 个 handbook 文件（maintainer-handbooks.rst:19-23）+ 其它 profile，共 21 条 `P:` | 贡献者提交前读 | 子系统自行决定 |
| 5 评审流程 | stable 规则 | 文档条目 + `Cc: stable@vger.kernel.org` 标签 | stable-kernel-rules.rst 234 行 | stable 团队 | 无 |

## 各机制详述

### 15.1 文档约定（coding-style.rst 等）

- **检查什么**：没有机器检查，靠人和下游工具共同引用。coding-style 共 22 节（`coding-style.rst:18-1212`）：缩进、长行、括号、命名、typedef、函数、goto 集中退出、注释、Kconfig、数据结构、宏、打印、分配内存、inline、返回值、bool、别重造宏、编辑器 modeline、内联汇编、条件编译、不要让内核崩溃。
- **规则表达形式**：编号小节 + 理由 + 正反例代码块。
- **规模**：1294 行；`4.Coding.rst` 把这些规则的地位讲清楚了（见下）。
- **典型规则 5 例**：
  1. 「Do not add new code that uses any of the BUG() variants, such as BUG(), BUG_ON(), or VM_BUG_ON(). Instead, use a WARN*() variant, preferably WARN_ON_ONCE()」`Documentation/process/coding-style.rst:1212-1230` 一带（标题在 1212，正文在其后）。
  2. 「Choose label names which say what the goto does or why the goto exists. ... Avoid using GW-BASIC names like err1: and err2:」`coding-style.rst:526-540`（第 7 节「集中退出」）。
  3. 「p = kmalloc(sizeof(*p), ...);」是 struct 分配的首选写法，`coding-style.rst:935-960`（第 14 节）。这条在 7.0 已被 `kmalloc_obj` 取代，见「7.0 新增」。
  4. 「All memory barriers need a comment in the source code that explains the logic」`Documentation/process/submit-checklist.rst:24-26`。
  5. 「Kconfig: All new Kconfig options have help text.」`submit-checklist.rst:35`。
- **它守护哪些形状**：命名、错误退出路径（goto out_xxx 逆序释放）、分配习惯。
- **误报与豁免**：4.Coding.rst 明说过去这些规则「at most, advisory」，现在「adding new code to the kernel is very difficult if that code is not coded according to the standard; many developers will request that the code be reformatted before they will even review it」（`4.Coding.rst:21-37` 范围内）。也就是说强制手段最终是「评审者拒绝评审」。
- **对应 AI harness**：第 0 层，即写进系统提示或 CLAUDE.md 的规则。单独一层不够，必须配后面的机器检查。

### 15.2 sparse 与类型注解

- **检查什么**：地址空间混用（用户指针、IO 内存、per-CPU、RCU），字节序混用（`__bitwise`）。
- **规则表达形式**：类型属性。`include/linux/compiler_types.h:50-53`：
  ```
  # define __user		__attribute__((noderef, address_space(__user)))
  # define __iomem	__attribute__((noderef, address_space(__iomem)))
  # define __percpu	__attribute__((noderef, address_space(__percpu)))
  # define __rcu		__attribute__((noderef, address_space(__rcu)))
  ```
  不跑 sparse 时这些是空宏（`compiler_types.h:70, 77-79`；`__user` 在启用 BTF 时变为 `BTF_TYPE_TAG(user)`，`:66-68`）。
- **规模**：计数见总表。sparse.rst 只有 85 行，说明规则是「在类型里」而不是「在文档里」。
- **典型规则 5 例**：
  1. `__chk_user_ptr(const volatile void __user *ptr)` 空函数，仅为类型检查（`compiler_types.h:54`）。
  2. `__chk_io_ptr`（`:55`）。
  3. `ACCESS_PRIVATE(p, member)`：用 `__force` 强转访问私有成员（`:61`）。
  4. `__bitwise`：「typedef int __bitwise pm_request_t;」`Documentation/dev-tools/sparse.rst:19-21,42`。
  5. 构建系统自动给 sparse 传 `-Wbitwise`（`sparse.rst:80` 附近）。
- **守护的形状**：指针的「身份」（来自用户态还是内核）、RCU 保护的指针必须经 `rcu_dereference` 读。
- **误报与豁免**：`__force` 显式放行。
- **运行方式**：`make C=1`（只查重编译的文件）、`C=2`（全部），`Makefile:106-107`；`scripts/Makefile.build` 的 `cmd_checksrc` 在 `KBUILD_CHECKSRC=1` 时调用 `$(CHECK)`。
- **对应 AI harness**：「类型使得错误写法编译不过」，对业务系统对应「用不同类型包装不同含义的 ID（OrderId、UserId）」。

### 15.3 构建期检查：`-Werror=`、W=1、modpost

- **检查什么**：C 语言层面的危险写法、过期 API、模块链接时的段引用、导出符号。
- **规则表达形式**：Makefile 变量；modpost 是 C 程序。
- **规模**：`scripts/Makefile.warn` 234 行；modpost 2391 行。
- **典型规则 5 例**：
  1. `scripts/Makefile.warn:13-16`：`-Werror=implicit-function-declaration`、`-Werror=implicit-int`、`-Werror=return-type`、`-Werror=strict-prototypes`。
  2. `Makefile.warn:102`：`-Werror=date-time`，注释「Prohibit date/time macros, which would make the build non-deterministic」（`:101` 附近）。
  3. `Makefile.warn:105`：`-Werror=incompatible-pointer-types`，注释「enforce correct pointer usage」。
  4. `Makefile.warn:108`：`-Werror=designated-init`，注释「Require designated initializers for all marked structures」，与 `__randomize_layout` 之类标记配合。
  5. `Makefile.warn:21-22`：`-Wmissing-declarations`、`-Wmissing-prototypes` 默认开启，强制全局函数要有声明。
- **W 分级**：`Makefile.warn:5-6`「There are four warning groups enabled by W=1, W=2, W=3, and W=e」；顶层 Makefile:1847-1853 帮助文字列出 1/2/3/c/e。`W=e` 与 `CONFIG_WERROR` 一起触发 `-Werror`、汇编 `--fatal-warnings`、链接 `--fatal-warnings`、Rust `-Dwarnings`（`Makefile.warn:218-231`）。
- **modpost 的检查**（`scripts/mod/modpost.c`，均已核对行号）：
  - 导出符号重复：`:357`「'%s' exported twice」。
  - 局部符号被导出：`:1096`「local symbol '%s' was exported」。
  - 未知许可证：`:1114`。
  - 缺 `MODULE_LICENSE()`：`:1600`「missing MODULE_LICENSE() in %s」（error），缺 `MODULE_DESCRIPTION()`：`:1620`（warn）。
  - GPL 不兼容模块使用 GPL-only 符号：`:1777`。
  - 未定义的导出符号：`:1756`。
  - init/exit 段符号被 EXPORT：`:1138-1141`。
  - 段不匹配（`.init` 引用）：`:1047`，表 `sectioncheck[]` 从 `:839` 开始，共 5 条 `.fromsec`（`rg -c '^\s*\.fromsec'`）。
  - 命名空间：缺失的 `MODULE_IMPORT_NS` 记入 `missing_namespaces`（`:1773`），`:1613`「explicitly importing namespace ... is not allowed」。
  - `file2alias.c` 把 `MODULE_DEVICE_TABLE` 转成模块别名，把「ID 表」变成加载机制的输入（该文件有 60 处 `do_.*_entry(`/`ADD_TO_DEVTABLE`，`rg -c`）。
- **守护的形状**：初始化段的生命周期、导出符号的可见性、ID 表与自动加载、许可证与命名空间。
- **误报与豁免**：`section_white_list`（`modpost.c:741-761`）；`__ref`/`__refdata`（`include/linux/init.h:69-70`）。
- **对应 AI harness**：构建期闸门。业务系统对应「启动时校验注册表完整性」「CI 里的架构测试（ArchUnit 之类）」。要点是「有错就让构建失败，不要只警告」，内核自己也承认 `__deprecated` 因为「one of the standing goals of the kernel is to build without warnings」而不再产生警告（`deprecated.rst:20-30`）。

### 15.4 checkpatch.pl

- **检查什么**：补丁（diff 的新增行）里的风格、API 选用、提交信息格式、SPDX、Kconfig、DTS 等。
- **规则表达形式**：Perl 正则 + 上下文判断，三级输出 `ERROR`/`WARN`/`CHK`（`checkpatch.pl:2489, 2499, 2509`）；文档 `checkpatch.rst:213-232` 说明三级含义：ERROR「very likely to be wrong」，WARNING「requires a more careful review」，CHECK「may require some thought」。
- **规模（命令与数字）**：
  - `wc -l`：7930 行。
  - 消息类型去重：`rg -o '\b(ERROR|WARN|CHK)\(\s*"[A-Z_0-9]+"'` → 224 个（ERROR 53、WARN 159、CHK 26，三者有少量重叠；通过 `&{$msg_level}(...)` 间接调用的类型，如 `AVOID_BUG`，不在这个正则里，所以 224 是下限）。
  - 调用点：`ERROR(` 81 处、`WARN(` 213 处、`CHK(` 34 处。
  - 文档化类型：checkpatch.rst 中 `**TYPE**` 条目 114 个，按 Allocation style / API usage / Comments / Commit message / Comparison style / Indentation / Macros / Functions / Permissions / Spacing / Others 分类（`checkpatch.rst:233-1209`）。
  - `--strict` 才启用 CHK 类（`checkpatch.pl:108`）。
- **典型规则 5 例**：
  1. `checkpatch.pl:60`：`my $max_line_length = 100;` 默认行宽 100，可用 `--max-line-length` 改。
  2. `:4623`：`ERROR("C99_COMMENTS", "do not use C99 // comments\n")`。
  3. `:4873-4875`：`AVOID_BUG`，「Do not crash the kernel unless it is absolutely unavoidable--use WARN_ON_ONCE() plus recovery code (if feasible) instead of BUG() or variants」。
  4. `:6719`：`WARN("MEMORY_BARRIER", "memory barrier without comment\n")`，与 submit-checklist 第 3 条对应。
  5. `:7821`：`ERROR("MISSING_SIGN_OFF", ...)`；`:3212`「Co-developed-by: must be immediately followed by Signed-off-by:」；`:3226`「Reported-by: should be immediately followed by Closes: with a URL to the report」。
- **它守护的惯用法**：见「checkpatch 的 Prefer 类规则」一节。
- **误报与豁免**：`--ignore TYPE`、`--types TYPE`（`:110-111`）；提示「You should be able to justify all violations that remain in your patch」（`submit-checklist.rst:66-69`）；很多规则按文件类型（`.dts`、`.rst`、`$realfile =~ m@^include/asm-generic/@` 等）分支；`AVOID_BUG` 在 `--file` 模式降为 CHK（`:4872`）；`--fix` 标注 EXPERIMENTAL（`:128`）。
- **注意：checkpatch 不认识 `Assisted-by:`**。`rg -i 'assisted' scripts/checkpatch.pl` 无命中；签名标签列表在 `:638-642` 与 `:739-740` 附近，含 Co-developed-by、Reported-by、Suggested-by、Reviewed-by 等。即 7.0 的 AI 标签目前只是文档规定，没有机器检查。
- **对应 AI harness**：风格与惯用法层的「提交前钩子」。关键是它是正则级的、便宜的、对每次提交都跑。

### 15.5 const_structs.checkpatch

- **检查什么**：某些结构体类型的实例通常应声明为 `const`（ops 表、ID 表）。
- **规则表达形式**：纯文本，一行一个结构体名，由 `read_words` 读入（`checkpatch.pl:68` 定义路径，`:1028-1030` 读取）。
- **规模**：`wc -l` = 113 行。例：`file_operations`、`inode_operations`、`net_device_ops`、`ethtool_ops`、`of_device_id`、`dev_pm_ops`、`snd_pcm_ops`、`v4l2_ioctl_ops`、`vm_operations_struct`、`seq_operations`、`regmap_config`、`proc_ops`、`tty_operations`、`watchdog_ops`、`rtc_class_ops`、`pwm_ops` 等。
- **检查代码**：`checkpatch.pl:7503-7510`
  ```
  # check for various structs that are normally const (ops, kgdb, device_tree)
  		if (defined($const_structs) &&
  		    $line !~ /\bconst\b/ &&
  		    $line =~ /\bstruct\s+($const_structs)\b(?!\s*\{)/) {
  			WARN("CONST_STRUCT",
  				 "struct $1 should normally be const\n" . $herecurr);
  ```
- **守护的形状**：「ops 表是静态只读数据」。这是「槽位表一旦声明就不可变」的机器规则，直接对应 README 里「定义对象不可变」。
- **误报与豁免**：行里已有 `const` 则跳过；`struct foo {` 定义行跳过；警告而非错误。
- **对应 AI harness**：一份可扩展的「哪些类型必须是不可变声明」清单，加一行就生效。

### 15.6 coccinelle

- **检查什么**：用 AST 级语义模式找出（并可自动改写）旧写法。
- **规则表达形式**：SmPL，文件头部有 `/// 一句话描述`、`// Confidence:`、`// Options:`，`virtual patch/report/org/context` 声明运行模式。
- **规模**（命令）：
  - `find scripts/coccinelle -name '*.cocci' | wc -l` = 76。
  - 规则块（`grep -E '^@[^@]'` 的行数，含 script/initialize 块）：api 268（23 文件）、misc 173（27 文件）、null 42（4）、free 35（9）、iterators 34（5）、locks 20（4）、tests 19（4），合计 591。「规则块」包含 python 脚本块，不等于独立检查数；独立「检查」更接近文件数 76。
  - 总行数 8507。
  - 声明 `virtual patch` 的文件 45 个；声明 `virtual report` 或 `org` 的 75 个。
  - Confidence 标注：High 35、Moderate 23、Medium 6、Low 2、Average 1、Very High 1。
  - `.cocciconfig`：`options = --timeout 200`、`--use-gitgrep`。
- **典型规则 5 例**：
  1. `scripts/coccinelle/api/kmalloc_objs.cocci:1-3`：「Use kmalloc_obj family of macros for allocations」，`Confidence: High`。
  2. `api/memdup.cocci`：「Use kmemdup rather than duplicating its implementation」。
  3. `api/simple_open.cocci`：「Remove an open coded simple_open() function」。
  4. `misc/array_size.cocci`：「Use ARRAY_SIZE instead of dividing sizeof array with sizeof an element」。
  5. `locks/call_kern.cocci`：「Find functions that refer to GFP_KERNEL but are called with locks held.」（这是上下文类的检查）；`null/badzero.cocci`：「Compare pointer-typed values to NULL rather than 0」。
- **运行方式**：`make coccicheck MODE=report|patch|org|context`、`COCCI=<file>`、`M=<dir>`（`coccinelle.rst:80-176`；Makefile:2204）。
- **误报与豁免**：每个规则自标 Confidence；`depends on patch && !(file in "tools") && !(file in "samples")`（kmalloc_objs.cocci 中）。
- **对应 AI harness**：「改写器」层。既能检出，也能一键把旧写法改为唯一写法，比只报错更适合 agent，因为 agent 可以直接应用补丁。

### 15.7 kernel-doc

- **检查什么**：注释是否符合格式，参数是否全部有说明，函数声明与注释是否对应。
- **规则表达形式**：注释语法 + Python 解析器（`tools/docs/kernel-doc` 入口，`tools/lib/python/kdoc/*.py`）。旧入口 `scripts/kernel-doc` 仍存在。
- **规模**：`wc -l` 合计 4982 行；仓库中含 `Return:` 的 .c/.h 文件 2607 个、共 15336 行；含 `Context:` 的 360 个文件、1520 行（`rg -c`，含少量非 kernel-doc 命中）。
- **典型规则 5 例**（均为解析器的警告文本）：
  1. `kdoc_parser.py:544`：「function parameter 'x' not described in 'f'」。
  2. `:674`：「Excess ... description in ...」。
  3. `:692`：「No description found for return value of '%s'」，由 `check_return_section`（`:676-693`）发出，仅在 `wreturn` 为真时。
  4. `:866/:1144`：「expecting prototype for ...」（注释里的名字与声明不一致）。
  5. `:1496`：「Incorrect use of kernel-doc format」。
- **谁在何时运行**：`scripts/Makefile.build:170-173` 的 `cmd_checkdoc` 在 `KBUILD_EXTRA_WARN` 非空（即 `W=` 任意值）时，对每个编译的 .c 调 `kernel-doc -none`；`W=2` 追加 `-Wall`（`Makefile.build:172`），而 `-Wreturn` 是 `-Wall` 的一部分（`tools/docs/kernel-doc:223`）。`Makefile.lib:260` 在 `rule_cc_o_c` 里调用 `cmd,checkdoc`。因此：W=1 查缺失的参数说明，W=2 才查缺失的 Return 段（这一点来自对 `-Wall` 与 `wreturn` 配置的阅读，我没有实际运行验证）。
- **误报与豁免**：`private:`/`public:` 标签（`kernel-doc.rst:208-212`）；KVM x86 明确不用：「Except for a handful of special snowflakes, do not use kernel-doc comments for functions」（`maintainer-kvm-x86.rst:118`）。
- 详见「文档即契约」一节。

### 15.8 clang-format、editorconfig

- **规模**：`.clang-format` 806 行，首行注释「Intended for clang-format >= 11」；`.editorconfig` 27 行，按扩展名分三段：C/DTS/rst/Kconfig/Makefile 用 tab、8 宽；json/py/rs 用 4 空格；yaml 2 空格。
- **特点**：`clang-format.rst:21-30` 说明它只是「近似」，`ForEachMacros` 列表（约 680 行）要随新遍历宏手工维护；`MAINTAINERS:6256` 把 `.clang-format` 登记为某条目的 `F:`。
- **豁免**：子目录可覆盖。
- **对应 AI harness**：格式化交给工具，不进提示词，不让模型自己数缩进。

### 15.9 dtschema（设备树绑定）

- **检查什么**：设备树绑定是否符合 json-schema，DTS 是否符合绑定。
- **规则表达形式**：YAML 写的 json-schema（`writing-schema.rst:7-9`），顶层属性 `$id`、`$schema`、`title`、`maintainers`、`description` 等。
- **规模**：`find Documentation/devicetree/bindings -name '*.yaml'` = 5415；遗留 `.txt` 732。
- **运行**：`make dt_binding_check`（`writing-schema.rst:213-215`）、`make dtbs_check`（`:221-223`）、`DT_SCHEMA_FILES=`（`:234-241`）。
- **典型规则**：`example-schema.yaml:181-184`「Child nodes also need additionalProperties or unevaluatedProperties」，即默认禁止未声明属性；`:197-200` 给出例外写法。
- **子系统策略**：`maintainer-soc-clean-dts.rst`「No changes to the SoC platform Devicetree sources (DTS files) should introduce new `make dtbs_check W=1` warnings」，并要求一个版本内修复，否则回退提交。
- **对应 AI harness**：「数据字典即 schema」，槽位的合法性由外部描述文件校验，是本项目「同构性」的最直接样本。

### 15.10 编译器上下文分析（7.0 新）

- **存在**：`Documentation/dev-tools/context-analysis.rst`（169 行），头文件 `include/linux/compiler-context-analysis.h`（436 行），构建片段 `scripts/Makefile.context-analysis`，测试 `lib/test_context-analysis.c`。
- **要点（原文）**：
  - 「Context Analysis is a language extension, which enables statically checking that required contexts are active (or inactive) by acquiring and releasing user-definable "context locks".」（`:7-10`）
  - 「The feature requires Clang 22 or later.」配置 `CONFIG_WARN_CONTEXT_ANALYSIS=y`（`lib/Kconfig.debug:631`）。
  - 「The analysis is *opt-in by default*」：Makefile 里写 `CONTEXT_ANALYSIS_mymodule.o := y` 或目录级 `CONTEXT_ANALYSIS := y`。
  - 「Enabling context analysis can be seen as enabling a dialect of Linux C with a Context System.」（note，`:39-42` 附近）。
  - 支持的原语：`raw_spinlock_t`、`spinlock_t`、`rwlock_t`、`mutex`、`seqlock_t`、`bit_spinlock`、RCU、SRCU、`rw_semaphore`、`local_lock_t`、`ww_mutex`。
- **关键字**：`__guarded_by`（`compiler-context-analysis.h:56`）、`__must_hold`（`:269`）、`__must_not_hold`（`:277`）、`__acquires`（`:285`）、`__releases`（`:321`）、`__cond_acquires`、`__acquire_ret`、`context_unsafe`、`__context_unsafe`、`__no_context_analysis`（`:146`，文档要求「reserved for internal implementation」）。
- **示例（文档原文）**：
  ```
  struct my_data {
          spinlock_t lock;
          int counter __guarded_by(&lock);
  };
  ```
- **规模**：已启用目录/文件在 8 个 Makefile 中共 10 行：`mm/kfence`、`security/tomoyo`、`kernel/sched/{core,fair}.o`、`kernel/kcov.o`、`lib/{rhashtable,stackdepot,test_context-analysis}.o`、`kernel/kcsan`、`crypto`（`rg '^CONTEXT_ANALYSIS'`）。全树开关 `CONFIG_WARN_CONTEXT_ANALYSIS_ALL`，文档称会产生大量误报且「not generally recommended」。
- **与旧注解的关系**：`__acquires(` 576 处、`__releases(` 667、`__must_hold(` 326 是老注解，原来只给 sparse 用；7.0 起 Clang 也能据此检查。`__guarded_by(` 目前只有 38 处，说明数据成员级标注刚起步。
- **豁免**：初始化用 `guard(spinlock_init)(&d->lock)`；或 `context_unsafe(var = init)` 表达式；或 `__context_unsafe(init)` 属性。
- **对应 AI harness**：把「调用方必须持有什么」从注释升级为编译检查，业务类比是「在类型/注解里声明调用前置条件（权限、租户、事务）」。

### 15.11 评审流程：MAINTAINERS、标签、profile、stable

- **MAINTAINERS 格式**（文件头 `MAINTAINERS:4-58`）：字段 `M: R: L: S: W: Q: B: C: P: T: F: X: N: K:`。`P:` 是「Subsystem Profile document for more details submitting patches」（`:27`）。`K:` 是对补丁内容的正则（`:54-58`，例 `K: \b(printk|pr_(info|err))\b`），这意味着 MAINTAINERS 本身也能按「写法」路由评审。
- **规模**：29215 行；`M:` 3240、`L:` 3035、`F:` 9477、`S:` 3200、`P:` 21、`K:` 64、`N:` 105（`grep -c '^X:'`）。
- **maintainer profile 模板**：`Documentation/maintainer/maintainer-entry-profile.rst`，四个必备章节：Overview、Submit Checklist Addendum、Key Cycle Dates、Review Cadence。「Submit Checklist Addendum」原文：「List mandatory and advisory criteria, beyond the common "submit-checklist", for a patch to be considered healthy enough for maintainer attention.」（约 `:35-41`）
- **标签**：`submitting-patches.rst` 说明 Signed-off-by（DCO 1.1，`:396-409`）、Co-developed-by（`:503-535`）、Reported-by + Closes（`:539-547`）、Link:（`:116-125`）、Suggested-by（`:599`）、`Cc: stable@vger.kernel.org`（`:73`）。
- **stable 规则**（`stable-kernel-rules.rst`）：必须已在主线；「It cannot be bigger than 100 lines, with context」；「It must either fix a real bug that bothers people or just add a device ID」；不接受「This could be a problem...」式理论问题，不接受纯美化补丁。
- **maintainer-handbooks.rst**：目录列出 netdev、soc、soc-clean-dts、tip、kvm-x86 五份（`:19-23`）。
- **对应 AI harness**：人在环路层。MAINTAINERS 对应「谁拥有哪个目录/形状」，`P:` 对应「该形状的专属规则文档」。

### 15.12 scripts/ 下其它检查脚本

| 脚本 | 行数 | 作用 |
|---|---|---|
| `checkincludes.pl` | 98 | 「find/remove files included more than once」 |
| `checkkconfigsymbols.py` | 482 | 「Find Kconfig symbols that are referenced but not defined」 |
| `check-uapi.sh` | 573 | 检查提交对 UAPI 头文件的向后兼容性（`checkuapi.rst:7-8`） |
| `checksyscalls.sh` | 273 | 与 i386 比较，查缺失的系统调用 |
| `spdxcheck.py` | 456 | 检查 SPDX 标签合法性 |
| `get_maintainer.pl` | 2655 | 按 MAINTAINERS 给补丁找收件人 |
| `headers_install.sh` | 74 | 导出用户态头 |
| `checkstack.pl` | 208 | 查栈用量，submit-checklist 要求超过 512 字节的函数需处理（`submit-checklist.rst:73-76`） |
| `checkversion.pl`、`checkdeclares.pl`、`check-sysctl-docs` | 76、53、174 | 版本头、重复声明、sysctl 文档 |
| `spelling.txt` | 1801 | checkpatch 用的拼写错误词表 |

### 15.13 Rust 的强制手段

- `rustfmt`：「The code should be formatted using rustfmt」（`Documentation/rust/coding-guidelines.rst:12`），默认设置，`make LLVM=1 rustfmt`/`rustfmtcheck`（`:30,35`）。
- clippy：`make LLVM=1 CLIPPY=1`；文档提醒「Clippy may change code generation, thus it should not be enabled while building a production kernel」。
- 顶层 Makefile `KBUILD_RUSTFLAGS`（约 `:478-503`）：`-Dunsafe_op_in_unsafe_fn`、`-Wmissing_docs`、`-Wunreachable_pub`、`-Wclippy::undocumented_unsafe_blocks`、`-Wclippy::unnecessary_safety_comment`、`-Wclippy::unnecessary_safety_doc`、`-Wrustdoc::missing_crate_level_docs` 等，约 20 条。
- `// SAFETY:` 注释规则：「These must appear before every unsafe block」（`coding-guidelines.rst:175-176`），由 `clippy::undocumented_unsafe_blocks` 强制；`# Safety` 文档段说明调用者合同。
- `.clippy.toml`：`msrv = "1.78.0"`，`disallowed-macros` 禁 `kernel::dbg`。
- **对应 AI harness**：这是「文档即契约，且由 lint 强制」的最完整样本：每个 unsafe 必须有理由注释，每个公开项必须有文档。

## 「唯一写法」的收敛记录

### deprecated.rst 清单

`Documentation/process/deprecated.rst`（405 行）共 12 节，标题行号：

| 行 | 条目 | 替代写法 |
|---|---|---|
| 20 | `__deprecated`（属性已不再产生编译警告） | 直接删除接口或登记进本文件 |
| 32 | `BUG()` / `BUG_ON()` | `WARN*()`，优先 `WARN_ON_ONCE()` |
| 54 | 分配器参数里的开放式算术（`kmalloc(a*b)`） | `kmalloc_array`、`kcalloc`、`struct_size()` 等 |
| 112 | `simple_strtol/ll/ul/ull()` | `kstrtol` 家族 |
| 122 | `strcpy()` | `strscpy()` |
| 134 | `strncpy()`（NUL 结尾字符串） | `strscpy()` 等 |
| 156 | `strlcpy()` | `strscpy()` |
| 165 | `%p` 格式符 | 限定用法（`%pe` 等） |
| 189 | 变长数组 VLA | 固定大小 |
| 200 | 隐式 switch fall-through | `fallthrough;` |
| 237 | 零长度和单元素数组 | 柔性数组成员 |
| 376 | 开放式 kmalloc 赋值 | `kmalloc_obj()` 家族（7.0 新增条目） |

开头说明为何要有此文件：「only making the amount of work to remove the API grow」（`deprecated.rst:14` 附近）；旧接口「must either be fully removed from the kernel, or added to this file to discourage others from using them」（`:27-30` 附近）。

另有一份并行清单在 checkpatch 里，`checkpatch.pl:858-869` 的 `%deprecated_apis`，共 9 项：`kmap→kmap_local_page`、`kunmap→kunmap_local`、`kmap_atomic→kmap_local_page`、`kunmap_atomic→kunmap_local`、`DEFINE_IDR→DEFINE_XARRAY`、`idr_init→xa_init`、`idr_init_base→xa_init_flags`、`rcu_read_lock_trace→rcu_read_lock_tasks_trace`、`rcu_read_unlock_trace→rcu_read_unlock_tasks_trace`。注释「These should be enough to drive away new IDR users」。命中时发出 `DEPRECATED_API`（`:7497-7501`）：「Deprecated use of '$deprecated_api', prefer '$new_api' instead」。

### checkpatch 的 Prefer 类规则

`rg -n 'Prefer' scripts/checkpatch.pl` 共 28 行命中，其中 4 行是被注释掉的以太网相关规则（`:7022, 7033, 7046, 7052`，`#` 开头），实际生效 24 条：

| 行 | 内容（节选） |
|---|---|
| 3324 | Prefer a maximum 75 chars per line（提交说明） |
| 4552 | Prefer 'signed/unsigned int' to bare use of 'signed/unsigned' |
| 4721 | Prefer '$new_type' over '$type' as the int is unnecessary |
| 4787 | Prefer ARRAY_SIZE($array) |
| 4887 | Prefer printk_ratelimited or pr_<level>_ratelimited to printk_ratelimit |
| 4909 | Prefer [subsystem eg: netdev]_$level2([subsystem]dev, ... then dev_$level2(dev, ... then pr_$level(... to $printk(KERN_$orig ... |
| 4919 | Prefer dev_$level(... to dev_printk(KERN_$orig, ...) |
| 6360 | Prefer using '"%s...", __func__' to using '$context_function' |
| 6843 | Prefer $new over __attribute__(($orig_attr$params)) |
| 6882 | Prefer kernel type '$kernel_type' over '$type' |
| 6936 | Prefer seq_puts to seq_printf |
| 7061 | Prefer strscpy over strcpy |
| 7067 | Prefer strscpy over strlcpy |
| 7073 | Prefer strscpy, strscpy_pad, or __nonstring over strncpy |
| 7079 | Prefer ethtool_puts over ethtool_sprintf with only two arguments |
| 7088 | Prefer ethtool_puts over ethtool_sprintf with standalone "%s" specifier |
| 7162 | Prefer kstrto<type> to single variable sscanf |
| 7279 | Prefer $3(sizeof(*$1)...) over $3($4...) |
| 7298 | Prefer $newfunc over $oldfunc with sizeof |
| 7330 | Prefer $newfunc over $oldfunc with multiply |
| 7369 | Prefer using the BIT$ull macro |
| 7385 | Prefer IS_ENABLED(<FOO>) to ${CONFIG_}<FOO> \|\| ${CONFIG_}<FOO>_MODULE |
| 7407 | Prefer 'fallthrough;' over fallthrough comment |
| 7746 | Prefer "GPL" over "GPL v2" |

这些只是用词为 Prefer 的；还有不用该词的同类规则，例如 `USE_DEVICE_INITCALL`（`:7484-7487`）、`USE_LOCKDEP`（`:7491-7493`，「Where possible, use lockdep_assert_held instead of assertions based on spin_is_locked」）、`CONSIDER_KSTRTO`（`:7480-7481`）。

其中 `:7282-7330` 的三条（sizeof 与 multiply 两类）说明 checkpatch 在 7.0 已经知道 `kmalloc_obj/kvmalloc_obj/kzalloc_obj/kvzalloc_obj` 与 `*_objs`（`:7282` 注释，`:7288`、`:7314` 的 `$newfunc`）。

### coccinelle 规则普查

见 15.6。`scripts/coccinelle/api/` 下「用 X 取代 Y」类规则（描述行取自各文件首个 `///`；无 `///` 描述的我没有猜，标「无描述」）：

| 文件 | 描述或要点 |
|---|---|
| `api/alloc/alloc_cast.cocci` | 去掉分配函数返回值的强转 |
| `api/alloc/zalloc-simple.cocci`、`pool_zalloc-simple.cocci` | 无描述行；名称指向用 `*zalloc` 取代 alloc+memset |
| `api/kmalloc_objs.cocci` | 用 `kmalloc_obj` 家族取代 `kmalloc/kzalloc/kmalloc_array/kcalloc` 的开放式写法 |
| `api/kstrdup.cocci` | Use kstrdup rather than duplicating its implementation |
| `api/memdup.cocci` | Use kmemdup rather than duplicating its implementation |
| `api/memdup_user.cocci` | Use memdup_user rather than duplicating its implementation |
| `api/simple_open.cocci` | Remove an open coded simple_open() function |
| `api/platform_get_irq.cocci` | Remove dev_err() messages after platform_get_irq*() failures |
| `api/platform_no_drv_owner.cocci` | Remove .owner field if calls are used which set it automatically |
| `api/pm_runtime.cocci` | pm_runtime_* 调用不要无谓使用 IS_ERR_VALUE |
| `api/string_choices.cocci` | Find places to use string_choices.h's various helpers |
| `api/kfree_sensitive.cocci`、`kvmalloc.cocci`、`vma_pages.cocci`、`resource_size.cocci`、`err_cast.cocci`、`device_attr_show.cocci`、`stream_open.cocci`、`atomic_as_refcounter.cocci` | 无描述行 |
| `api/d_find_alias.cocci`、`check_bq27xxx_data.cocci`、`kfree_mismatch.cocci` | 配对/一致性检查，不是替换 |

`misc/` 里同类的有 `array_size.cocci`、`struct_size.cocci`、`minmax.cocci`、`swap.cocci`、`ptr_err_to_pe.cocci`（「Use %pe format specifier instead of PTR_ERR() for printing error pointers」）、`secs_to_jiffies.cocci`、`warn.cocci`（「Use WARN(1,...) rather than printk followed by WARN_ON(1)」）、`flexible_array.cocci`、`boolconv.cocci`。

### const_structs.checkpatch

见 15.5：113 行，每行一个结构体名；`CONST_STRUCT` 警告在 `checkpatch.pl:7509`。

## 内核对 AI 编码助手的官方规定

**文档存在，共三处。**

1. `Documentation/process/coding-assistants.rst`（59 行），在 `Documentation/process/index.rst:72` 收录。
2. `Documentation/process/generated-content.rst`（109 行，标题「Kernel Guidelines for Tool-Generated Content」），`index.rst:71` 收录。
3. 顶层 `README:148-158` 有一节「AI Coding Assistant」，指向上面的 coding-assistants.rst（该节标题在 `README:148`，指向文档在 `:155`）。

**coding-assistants.rst 全文要点（原文）：**

- 开头：「This document provides guidance for AI tools and developers using AI assistance when contributing to the Linux kernel.」（`:8-9`）
- 必须遵循标准流程：development-process.rst、coding-style.rst、submitting-patches.rst（`:14-16`）。
- 许可：「All code must be compatible with GPL-2.0-only」，使用合适的 SPDX 标识（`:23-24`）。
- 关于 Signed-off-by（`:30-37`）：
  > 「AI agents MUST NOT add Signed-off-by tags. Only humans can legally certify the Developer Certificate of Origin (DCO).」
  
  人类提交者负责：审阅所有 AI 生成代码、确保许可合规、加上自己的 Signed-off-by、「Taking full responsibility for the contribution」。
- 署名（`:42-46`）：
  > 「Contributions should include an Assisted-by tag in the following format::  Assisted-by: AGENT_NAME:MODEL_VERSION [TOOL1] [TOOL2]」
  
  `AGENT_NAME` 是 AI 工具或框架名；`MODEL_VERSION` 是具体模型版本；`[TOOL]` 是可选的专用分析工具（文中举 coccinelle、sparse、smatch、clang-tidy）。
- 「Basic development tools (git, gcc, make, editors) should not be listed.」（`:55`）
- 示例（`:59`）：`Assisted-by: Claude:claude-3-opus coccinelle sparse`。

**generated-content.rst 全文要点（原文）：**

- 目的：「reviewer and maintainer bandwidth is a scarce resource」；工具「can increase the volume of contributions」（`:8-13`）。
- 不适用范围（`:19-31`）：语法/语言修补、输入补全与样板、纯机械转换（如变量改名）、重排格式（Lindent、clang-format、rust-fmt）。
- 适用范围（`:37-58`）：「a meaningful amount of content in a kernel contribution was not written by a person in the Signed-off-by chain, but was instead created by a tool」；举例包括 `checkpatch.pl --fix`、Coccinelle 脚本、聊天机器人生成函数、助手生成后手工清理的 .c、AI 写的 changelog、翻译的 changelog。「If in doubt, choose transparency and assume these guidelines apply to your contribution.」（`:60-61`）
- 用工具发现问题也要记入 changelog（`:44-48`）。
- 指南（`:63-106`）：先读 DCO；然后在 cover letter 和 changelog 里透明，应说明：用了什么工具、工具的输入（如 Coccinelle 脚本）、「If code was largely generated from a single or short set of prompts, include those prompts. For longer sessions, include a summary of the prompts」、哪些部分受影响、如何测试。
- 维护者的自由裁量（`:85-98`）：按普通贡献处理、直接拒绝、额外测试或更严审阅或降低优先级、要求解释模型如何训练、要求提交者详细解释代码、建议更好的提示词而不是具体代码。
- 「expect additional scrutiny in proportion to how much of it was generated」（`:100-101`）。
- 「You are expected to understand and to be able to defend everything you submit. If you are unable to do so, then do not submit the resulting changes.」（`:103-106`）
- 「maintainers are entitled to reject your series without detailed review」（`:108-109`）。

**没有机器检查**：checkpatch 不识别 `Assisted-by`（见 15.4）；MAINTAINERS `K:` 也无相关规则（没有检索到，未逐条验证）。`submitting-patches.rst` 内未出现 `Assisted-by`（`rg -i` 只在 coding-assistants.rst 与 README 命中）。

## 子系统方言

同一内核里各子系统在通用规则之上有自己的写法。登记方式：`MAINTAINERS` 条目的 `P:` 字段（`MAINTAINERS:27` 定义；21 条 `P:`），指向 profile 文件或网页。示例 `P:` 值：`Documentation/process/maintainer-netdev.rst`（出现 2 次）、`Documentation/process/maintainer-kvm-x86.rst`、`Documentation/process/maintainer-soc.rst`、`Documentation/process/maintainer-soc-clean-dts.rst`、`Documentation/nvdimm/maintainer-entry-profile.rst`、`Documentation/filesystems/xfs/xfs-maintainer-entry-profile.rst`、`rust/pin-init/CONTRIBUTING.md`、`https://rust-for-linux.com/contributing`。注意：tip 树有 `maintainer-tip.rst` 并被 handbook 收录（`maintainer-handbooks.rst:19-23`），但本次抽取的前 21 条 `P:` 里我没有看到指向它的行，没有确认它是否通过 `P:` 登记。

| 子系统 | 方言规则 | 位置 |
|---|---|---|
| netdev | 局部变量按行长从长到短排序（reverse xmas tree）：「Order the variable declaration lines longest to shortest」；有依赖就把初始化挪出来 | `maintainer-netdev.rst:380-391` |
| netdev | 「Use of guard() is discouraged within any function longer than 20 lines, scoped_guard() is considered more readable」；`__free()` 在 core 和驱动里直接使用不被鼓励；同理不鼓励中途声明变量 | `:400-414` |
| netdev | 「Format precedence」：在旧格式代码里工作时按最新规则写，让代码最终统一 | `:393-398` |
| netdev | 最低测试要求：allyesconfig 与 allmodconfig + `W=1` 无新增警告；patchwork 检查是对内核脚本的简单封装（nipa） | `:447-475` |
| netdev | 不接受脱离其它工作的纯清理补丁：「Netdev discourages patches which perform simple clean-ups, which are not in the context of other work」 | `:416-` |
| tip | changelog：要求祈使句，不得「impersonating code or the execution of it」；按「上下文、问题、方案」分段 | `maintainer-tip.rst:128-142` |
| tip | 注释：句子首字母大写；禁止行尾注释（结构体定义除外，用 `//`）；锁要求用 `lockdep_assert_held()` 而不是注释：「In PROVE_LOCKING kernels, lockdep_assert_held() emits a warning if the caller doesn't hold the lock. Comments can't do that.」 | `:479-` 起，`:601-621` |
| tip | 括号：单行语句可省略，嵌套 for+if 要加括号；变量声明用 reverse fir tree | `:623-660` |
| tip | 另有「Function references in changelogs」(`:243`)、「Backtraces in changelogs」(`:262`)、「Ordering of commit tags」(`:267`)、「Namespaces」(`:809`) | 标题行 |
| KVM x86 | 「consistency is the number one priority ... If all else fails, match what already exists」；基本沿用 tip 规则；reverse fir tree「isn't strictly required」；不用 kernel-doc 注释；主题前缀 `KVM: <topic>:` 限定在 x86、x86/mmu、SVM、VMX 等枚举内 | `maintainer-kvm-x86.rst:106-122, 148-160` |
| SoC DTS | 新 DTS 不得引入新的 `dtbs_check W=1` 警告，否则一个版本内修复或回退 | `maintainer-soc-clean-dts.rst`（Strict DTS DT Schema and dtc Compliance 节） |

此外，`Documentation/process/maintainer-handbooks.rst:8-10` 对其定位的原文：「subsystem specific information which is supplementary to the general development process handbook」；`maintainer-entry-profile.rst` 开头：maintainers 「may use these profiles to look across subsystems for opportunities to converge on common practices」，即内核承认方言存在，并且有意识地收敛。

## submit-checklist 归纳

`Documentation/process/submit-checklist.rst`（137 行），5 组共 25 条（按编号数）。

**Review your code（3 条，`:14-26`）**
1. 用到的设施就 `#include` 定义它的头，不依赖别的头间接带入。
2. 按 coding-style 检查。
3. 所有内存屏障都要注释说明逻辑和原因。

**Review Kconfig changes（3 条，`:28-39`）**
1. 新/改的 CONFIG 不乱菜单，默认关闭（有文档化的例外）。
2. 所有新 Kconfig 选项要有 help 文本。
3. 仔细评审相关 Kconfig 组合。

**Provide documentation（6 条，`:41-61`）**
1. 全局内核 API 要写 kernel-doc（静态函数不强制）。
2. 新增 `/proc` 条目写进 Documentation/。
3. 新增启动参数写进 kernel-parameters.rst。
4. 新增模块参数用 `MODULE_PARM_DESC()`。
5. 新增用户态接口写进 Documentation/ABI/，并抄送 linux-api。
6. 新增 ioctl 要更新 ioctl-number.rst。

**Check your code with tools（3 条，`:63-76`）**
1. 提交前跑 checkpatch.pl，「You should be able to justify all violations that remain」。
2. sparse 检查干净。
3. `make checkstack`，单函数栈超过 512 字节是改动候选。

**Build your code（4 条，`:78-114`）**
1. 干净构建：相关 CONFIG 的 =y/=m/=n，allnoconfig、allmodconfig，`O=builddir`，文档构建无新警告。
2. 多 CPU 架构构建，覆盖 32/64 位与大小端。
3. 新代码用 `gcc -W`（`make KCFLAGS=-W`）编译。
4. 与 CONFIG_SMP、SYSFS、PROC_FS、INPUT、PCI、BLOCK、PM、MAGIC_SYSRQ、NET、INET=n 等符号随机组合构建。

**Test your code（5 条，`:116-137`）**
1. 同时开启 PREEMPT、DEBUG_PREEMPT、SLUB_DEBUG、DEBUG_PAGEALLOC、DEBUG_MUTEXES、DEBUG_SPINLOCK、DEBUG_ATOMIC_SLEEP、PROVE_RCU、DEBUG_OBJECTS_RCU_HEAD 测试。
2. 有无 SMP 和 PREEMPT 都构建并运行。
3. 所有代码路径在全部 lockdep 功能开启下执行过。
4. 至少注入 slab 与页分配失败；较大的新代码可加子系统级故障注入。
5. 在最新 linux-next tag 上测试。

清单里「能由机器检查」的是 Review 组的第 3 条（checkpatch MEMORY_BARRIER）和第 1 组 Kconfig 第 2 条（checkpatch `CONFIG_DESCRIPTION`，`:3700`），其余多为人工纪律或需要 CI 农场。

## 文档即契约（kernel-doc）

- **格式**：`Documentation/doc-guide/kernel-doc.rst`。注释分段：参数 `@name:`、`Context:`、`Return:`。
- **Context 段（`kernel-doc.rst:128-143`）原文**：
  > 「The context in which a function can be called should be described in a section named Context. This should include whether the function sleeps or can be called from interrupt context, as well as what locks it takes, releases and expects to be held by its caller.」

  官方示例：`Context: Any context.`、`Context: Any context. Takes and releases the RCU lock.`、`Context: Any context. Expects <lock> to be held by caller.`、`Context: Process context. May sleep if @gfp flags permit.`、`Context: Process context. Takes and releases <mutex>.`、`Context: Softirq or process context. Takes and releases <lock>, BH-safe.`、`Context: Interrupt context.`
- **Return 段（`:145-170`）**：「The return value, if any, should be described in a dedicated section named Return (or Returns).」，多值用 ReST 列表，否则换行会被合并。
- **实际使用**：含 `Context:` 的 .c/.h 文件 360 个共 1520 行；含 `Return:` 2607 个文件共 15336 行（`rg -c`）。抽查：`mm/slub.c:6794`「Context: Either preemptible task context or not-NMI interrupt.」；`mm/swapfile.c:1490`「Context: Caller needs to hold the folio lock.」；`mm/swapfile.c:1548`「Context: Caller must ensure the folio is locked and in the swap cache.」。另外 `kernel/workqueue.c:1105` 使用大写 `CONTEXT:`，说明格式未完全统一，kdoc_parser 只识别 `Context`（`kdoc_parser.py:377` `section_context = "Context"`，`:1349`）。
- **Context 段不被强制**：解析器只把它当作一个命名段落，没有「缺少 Context 就告警」的代码（我在 kdoc_parser.py 中对 `Context` 的检索只有上述两处）。强制的是：参数未描述（`:544`）、多余描述（`:674`）、返回值未描述（`:692`，需 `-Wreturn`）。
- **W=1 的作用**：`Makefile.build:170-173` 在 W=1 及以上对每个 .c 跑 `kernel-doc -none`，所以「参数缺说明」「prototype 不匹配」在 W=1 下可见；W=2 才加 `-Wall`。
- **与注解的分工**：tip 树明确主张「用 `lockdep_assert_held()` 代替『Caller must hold』注释」（`maintainer-tip.rst:601-621`）；context-analysis.rst 也说 lockdep 断言会通知编译器「该锁在此之后被持有」（`context-analysis.rst:102-108` 附近）。趋势：Context 注释 → lockdep 运行时断言 → `__must_hold` 编译期注解，三者并存，越来越机器化。
- **边界**：KVM x86 不要求 kernel-doc（见子系统方言）。submit-checklist 要求的是「全局 API 要写 kernel-doc，静态函数不要求」（`submit-checklist.rst:44-45`）。

## 7.0 新增

1. **编译器上下文分析存在**：见 15.10，Clang 22+，opt-in，已启用于 8 个 Makefile。文档版权行 `Copyright (C) 2025, Google LLC`。
2. **kmalloc_obj 家族**：
   - 宏定义：`include/linux/slab.h:1008-1057`（`kmalloc_obj/objs/flex`、`kzalloc_obj/objs/flex`、`kvmalloc_obj/objs`、`kvzalloc_obj/objs`）。
   - 文档：`deprecated.rst:376-405`「Open-coded kmalloc assignments for struct objects」，理由「prevents the kernel (and compiler) from being able to examine the type of the variable being assigned, which limits any related introspection」，并指出若 flex 成员带 `__counted_by()`，`count` 超过计数器最大值时分配自动失败。
   - Coccinelle 脚本：`scripts/coccinelle/api/kmalloc_objs.cocci`，`Confidence: High`，`virtual patch`，排除 `tools/` 与 `samples/`，排除整型/字符串/`sizeof(void *)`（需要人工逐个确认）。
   - checkpatch 规则：`checkpatch.pl:7282-7330`。
   - 全树状态（`rg -o` 计数，仅 .c/.h）：`kzalloc_obj(` 11437、`kmalloc_obj(` 2076、`kzalloc_objs(` 2487、`kzalloc_flex(` 486、`kmalloc_flex(` 102；仍存在 `kzalloc(sizeof(` 524 处、`kcalloc(` 871 处。
   - **推断**：从「脚本存在 + 文档存在 + 绝大多数调用点已转换」可以推断全树转换是用该 coccinelle 脚本批量完成的，但没有 git 历史可验证（仓库没有提交记录），所以只能标为推断，不是确认。
3. **Rust 的地位**：`programming-language.rst:34-46`：「The kernel has support for the Rust programming language under CONFIG_RUST ... Unstable features may change in the future, thus it is an important goal to reach a point where only stable features are used.」也就是仍是「支持」而非「默认」，`CONFIG_RUST` 是可选项（`init/Kconfig:2170`，`bool "Rust support"`，带一串 `depends on`）。`general-information.rst:64` 提醒 clippy 不应用于生产内核构建。MAINTAINERS 里 Rust 相关条目有独立 `P:`（`https://rust-for-linux.com/contributing`，`rust/pin-init/CONTRIBUTING.md`）。
4. **AI 文档**：coding-assistants.rst 与 generated-content.rst 均已在 process 索引内（见上）。示例里用的是 `claude-3-opus`，是旧模型名，说明文档示例不是随版本更新的。
5. **其它**：`deprecated.rst` 新条目 `kmalloc_obj`；checkpatch 的 `DEPRECATED_API` 表含 kmap/IDR 的替换。

## 对 harness 设计的启示

1. **分层强制，每层成本不同**：文档（0 成本、弱）→ 类型/宏（编译期、强）→ 构建警告 → 正则检查（checkpatch，便宜）→ AST 改写（coccinelle，较贵）→ 人评审。AI harness 应照搬这个顺序：先让类型与构建失败，再用 lint，最后用人。证据：总表。
2. **「Prefer X over Y」是一等公民**：checkpatch 里 24 条生效的 Prefer 规则、9 项 `deprecated_apis`、12 节 deprecated.rst，全是「同一个意图只留一种写法」。harness 应维护一张「意图 → 唯一写法」的表，而不是泛泛的风格指南。证据：「checkpatch 的 Prefer 类规则」、deprecated 清单。
3. **规则要能一行扩展**：`const_structs.checkpatch` 113 行纯文本，加一行就生效，`CONST_STRUCT` 规则本身只有几行代码。harness 的「哪些类型必须不可变/必须注册」也应是数据文件而非代码。证据：15.5。
4. **检出和改写成对**：每个弃用写法同时有 checkpatch 报警和（常常）coccinelle 补丁，如 kmalloc_obj 有宏、文档、checkpatch、cocci 四件套。对 agent 来说，检查器要输出可直接应用的修复。证据：7.0 新增第 2 点。
5. **文档里写清理由和替代**：deprecated.rst 每节都有「为什么」+「怎么改」。提示词和规则文档也应如此，模型才能泛化到文档没列的相似场景。证据：deprecated.rst:376-405。
6. **契约要升级为可检查**：Context 注释 → `lockdep_assert_held()` → `__must_hold` 编译期注解。tip 文档直说「Comments can't do that」。harness 里「调用前置条件」应尽量写成类型或断言而非自然语言。证据：maintainer-tip.rst:601-621，15.10。
7. **允许方言但必须登记**：子系统可有自己的规则，但要在 MAINTAINERS 的 `P:` 指向文档，并且 handbook 要求同一模板（Overview、Submit Checklist Addendum 等）。harness 对应「形状卡」自带「专属规则文档」指针。证据：「子系统方言」、`maintainer-entry-profile.rst`。
8. **开启新检查要 opt-in，防止误报淹没**：context-analysis 默认只对列出的目录启用，全树开关被明确「not generally recommended」；W=1/2/3 按噪声分级。harness 新增检查应按目录/形状逐步启用，并带置信度（coccinelle 的 Confidence 字段）。证据：15.10，15.3，15.6。
9. **AI 贡献需要署名并且人负责**：`Assisted-by: AGENT_NAME:MODEL_VERSION [TOOL...]`；AI 不得加 Signed-off-by；维护者可对 AI 内容提高审查强度或直接拒绝。harness 应把「谁为这段代码负责」做成流程要求，并把工具列表（coccinelle、sparse 等）当成可审计的元数据。注意当前 checkpatch 并不检查该标签，这个检查是空白，可由 harness 自己补。证据：「内核对 AI 编码助手的官方规定」。
10. **让构建失败而不是警告**：`__deprecated` 因「build without warnings」的目标被取消，说明警告没人修就失效；而 `-Werror=` 7 条与 modpost 的 error 才有效。harness 里关键约束应是 CI 失败，而不是 reviewer 提示。证据：deprecated.rst:20-30，`Makefile.warn:13-16,102-108`。

## 没有完成或没有把握的部分

- 没有逐条核对 checkpatch.rst 的 114 个文档化类型与代码中 224 个类型的差集。
- coccinelle「规则块 591」是按 `^@[^@]` 行数统计，含 script/initialize/finalize 块，不是独立检查数。
- `P:` 字段只看到前 21 条的内容，没有逐条确认 tip、mm、drm 等是否有登记。
- `W=1` 下 kernel-doc 的具体启用条件，是读 Makefile 与解析器得出，没有执行。
- 全树 kmalloc_obj 转换由 coccinelle 完成，是推断。
