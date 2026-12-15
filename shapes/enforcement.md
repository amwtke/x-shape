# 强制栈：内核怎样让几千人把构形写成同一个样子

> 本文回答两个问题：内核靠什么让几千名贡献者把同一个构形写成同一个样子；这对 harness 的分层意味着什么。
> 证据来自 `survey/z15-enforcement-static.md`、`z16-enforcement-dynamic.md` 及相关分区笔记，引用的 `路径:行号` 都在写作时回到 `../linux-7.0` 重新确认。
> 数字标注规则：带「笔记计数」「笔记引用」「笔记估算」的是从笔记抄来、未复核的内容；其余是用 `rg`、`grep` 或 `wc` 复核过的数字，或是直接读到的源码行。计数口径除非另写，均为 `rg -o` 出现次数或 `grep -c` 行数，范围是 `*.c`、`*.h`。
> 第 8 章是本项目的建议，不是内核里的事实，尚未实现。

## 1. 强制栈总表

内核没有哪一层是万能的。每一层拦一类错误，成本和触发时机各不相同；越靠前的层越便宜、越早、越强，越靠后的层越依赖人。

| 层 | 内核里的机制 | 规模 | 能拦住哪类错误 | 触发时机与成本 |
|---|---|---|---|---|
| 1 约定文档 | `coding-style.rst`、`submit-checklist.rst`、`deprecated.rst`、各子系统 profile | `coding-style.rst` 1294 行 22 节、`submit-checklist.rst` 24 条（按 `^[0-9]+\)` 计）、`deprecated.rst` 405 行 12 节；`MAINTAINERS` 里 `P:` 条目 21 个 | 命名、写法选择、提交流程。没有机器检查，只能靠人引用 | 写之前读、评审时引用。工具成本为零，强制力最弱，最终手段是评审者拒绝评审：`Documentation/process/4.Coding.rst:33-36` 写「许多开发者会要求先重排格式才肯评审」 |
| 2 类型与宏 | sparse 注解（`__user`、`__iomem`、`__rcu`、`__bitwise`）；`__must_check`、`__counted_by`；`BUILD_BUG_ON`、`static_assert`；`refcount_t`；7.0 新增的 Clang 上下文分析（`__guarded_by`、`__must_hold`） | `__user` 16279 处、`__must_check` 1477 行（`rg -c` 行数；`-o` 为 1484 次）、`__counted_by(` 442 处；上下文分析只在 7 个 Makefile 的 10 行 `CONTEXT_ANALYSIS` 赋值里 opt-in（`crypto/Makefile`、`kernel/Makefile`、`kernel/kcsan/Makefile`、`kernel/sched/Makefile`、`lib/Makefile`、`mm/kfence/Makefile`、`security/tomoyo/Makefile`；旧稿写 8 个，重跑为 7 个） | 指针身份混用、整数溢出、数组与计数失配、调用方没持有该持有的锁。错误写法编译不过或 sparse 报错 | 每次编译；sparse 需要 `make C=1/2`，平时注解是空宏。成本低，但需要把规则做进类型 |
| 3 构建期 | `scripts/Makefile.warn` 的 7 条无条件 `-Werror=`；W=1/2/3 分级；modpost；objtool | `Makefile.warn` 234 行、modpost.c 2391 行；`MODULE_LICENSE` 缺失是 error，`MODULE_DESCRIPTION` 缺失只是 warn | 隐式声明、日期宏、指针类型不匹配、`.init` 段误引用、导出符号冲突、模块元数据缺失 | 每次构建，所有人。成本低；是「让构建失败而不是警告」这条原则的落点 |
| 4 静态分析 | checkpatch.pl、`const_structs.checkpatch`、coccinelle、kernel-doc、dtschema、Rust 的 clippy 与 rustc lint | checkpatch.pl 7930 行、消息类型 224 个（按 `ERROR("X"`/`WARN("X"`/`CHK("X"` 去重）、`Prefer` 28 行命中；`const_structs.checkpatch` 113 行；76 个 `.cocci` 文件、591 个规则块（按 `^@[^@]+@` 行计）；5415 个 binding yaml | 弃用写法、API 选用、ops 表没写 `const`、注释格式、设备树属性、unsafe 块缺理由注释 | 提交前本地跑，或 CI/patchwork 机器人跑。正则级最便宜，AST 级（coccinelle）较贵，都能按目录和类型降级 |
| 5 运行期校验器 | lockdep、`might_sleep`、`refcount_t` 饱和、debugobjects、KASAN、KFENCE、KCSAN、UBSAN、FORTIFY_SOURCE、`DEBUG_LIST`、dma-debug、`PROVE_RCU` | z16 总表列 12 类，外加 WARN/BUG 规约、KCOV、故障注入（笔记计数，本次未核） | 锁序、原子上下文睡眠、引用计数下溢、对象状态机违例、越界与释放后使用、数据竞争、DMA 映射不配对 | 只在调试内核或 CI 内核开启，开销显著。默认姿态是「报告、打污点、继续」，只有 `BUG()`、FORTIFY 越界、`UBSAN_TRAP` 才终止（笔记引用 z16，本次未核） |
| 6 测试 | KUnit、kselftest harness、故障注入、算法自测（crypto testmgr） | `KUNIT_CASE` 子串出现 2519 次（其中 `KUNIT_CASE(` 1832 次；z19 的 `KUNIT_CASE\w*\(` 口径为 2446 次，见 2.3）、`kunit_test_suite(` 出现在 162 个文件、155 个 selftest 文件 include 了 `kselftest_harness.h` | 实现是否满足接口语义；错误处理分支是否真能走通 | CI 和开发者本地跑。成本中等，需要有人写用例；crypto 的做法把测试变成注册门禁 |
| 7 评审 | `MAINTAINERS`、`get_maintainer.pl`、标签规范、maintainer profile、stable 规则 | `MAINTAINERS` 29215 行；`M:` 4248 行、`F:` 9477 行（`grep -c '^M:'`；旧稿写 3240，重跑为 4248）；stable 补丁不得超过 100 行（`Documentation/process/stable-kernel-rules.rst:11`，原文 `100 lines`） | 前面所有层拦不住的：设计选择是否合理、是否该有这个补丁 | 每个补丁都要经过人。成本最高，且不随贡献者数量扩展，所以内核把能机器化的都往前几层推 |

读法：把一条规则放在哪一层，决定了它被违反的代价。内核的做法是让一条规则尽量同时出现在两三层，例如 `kmalloc_obj`：宏在第 2 层，checkpatch 与 coccinelle 在第 4 层，deprecated.rst 在第 1 层（见第 2 章）。

## 2. 「唯一写法」是怎样收敛出来的

### 2.1 弃用表、检查规则、转换脚本三者同源

`Documentation/process/deprecated.rst`（405 行）把每个旧写法登记成一节：为什么不好，换成什么。同一条规则再被镜像成 checkpatch 的一条检查，常常还有一个 coccinelle 补丁。新增一条弃用，等于在 rst 加一节、在 checkpatch 加一行、可选写一个 `.cocci`（z14 14.15）。

| 旧写法 | 文档 | checkpatch | coccinelle |
|---|---|---|---|
| `BUG()`/`BUG_ON()` | `Documentation/process/deprecated.rst:32` | `AVOID_BUG`（`scripts/checkpatch.pl:4874`） | 无 |
| `strcpy`/`strncpy`/`strlcpy` | `Documentation/process/deprecated.rst:122,134,156`（依次是 `strcpy()`、`strncpy()`、`strlcpy()` 三节），统一换 `strscpy()` | `STRCPY` 等（`scripts/checkpatch.pl:7060`） | 无 |
| `ptr = kmalloc(sizeof(*ptr), gfp)` | `Documentation/process/deprecated.rst:376` | `ALLOC_WITH_SIZEOF`、`ALLOC_WITH_MULTIPLY`（`scripts/checkpatch.pl:7297,7329`） | `api/kmalloc_objs.cocci` |
| `kmap`、`DEFINE_IDR`、`idr_init` 等 9 项 | 无单独小节 | `%deprecated_apis`（`scripts/checkpatch.pl:858`），命中报 `DEPRECATED_API`（`scripts/checkpatch.pl:7500`） | 无 |
| 弃用属性 `__deprecated` | `Documentation/process/deprecated.rst:20-30`：要么删掉接口，要么登记进本文件 | 无 | 无 |

`Documentation/process/deprecated.rst:25-30` 写明了为什么需要这张表：`__deprecated` 已不再产生构建警告，因为「内核的既定目标之一是零警告构建，而没有人去清理这些弃用接口」。接口要么彻底删除，要么登记进表里，防止别人再用。

checkpatch 里用词为 `Prefer` 的规则有 28 行命中（`rg -c Prefer scripts/checkpatch.pl`），其中 4 行是被注释掉的（`scripts/checkpatch.pl:7022,7033,7046,7052`，都是以太网地址相关的旧检查）。每一条都是「同一个意图只留一种写法」，例如 `Prefer ARRAY_SIZE($array)`（`scripts/checkpatch.pl:4787`）。

### 2.2 检出与改写成对出现：类型化分配一族

`kmalloc_obj` 是 7.0 里最完整的一例，四件套齐全：

1. 宏：`include/linux/slab.h:1008` 定义 `kmalloc_obj`，GFP 可省，由 `default_gfp` 补成 `GFP_KERNEL`（`include/linux/gfp.h:18`）；元素个数与大小的乘法在 `__alloc_objs` 里用 `size_mul` 做饱和相乘（`include/linux/slab.h:971-975`）；柔性数组版本 `__alloc_flex` 另会设置计数字段，计数装不进计数成员时返回 NULL（`include/linux/slab.h:985-998`）。
2. 文档：`Documentation/process/deprecated.rst:376` 起「Open-coded `kmalloc` assignments」一节，给出新旧对照（`:395` 的 `kmalloc_obj`、`:397` 的 `kmalloc_objs` 是新写法）。
3. checkpatch：`ALLOC_WITH_SIZEOF`、`ALLOC_WITH_MULTIPLY` 带 `--fix`。
4. coccinelle：`scripts/coccinelle/api/kmalloc_objs.cocci`，`Confidence: High`（文件第 4 行），`virtual patch`，排除 `tools/` 和 `samples/`。

结果在计数里：`kzalloc_obj(` 11437、`kmalloc_obj(` 2076、`kzalloc_objs(` 2487、`kzalloc_flex(` 486 次；旧写法 `kzalloc(sizeof(` 字面形式剩 524 次（含 `kmalloc`、`kvzalloc` 等的一族是 730 次，见 2.3；5.11.4 里这两个口径分别是 9758 和 12018）。以上均为复核。「全树转换由 coccinelle 批量完成」是推断，仓库没有提交历史可验证。对 agent 的含义：检查器要输出可直接应用的补丁，而不只是报错。

### 2.3 三组趋势

数字来自 `survey/z19-stats.md` 第 3、4 节，口径是匹配行数，两棵树的 `.c/.h` 总行数分别是 7.0 的 36.5M 行和 5.11.4 的 27.1M 行，倍数约 1.35。标「复核」的两棵树都重跑过 `rg`，数字一致（`rg -o` 与 z19 的行数口径可能差 1 到 5，例如 `sysfs_emit` 5467 对 5466）。其余各行在本次核对中也已逐行对过 `survey/z19-stats.csv`，一致。

| 组 | 模式 | 5.11.4 | 7.0 | 说明 |
|---|---|---:|---:|---|
| 一、5.11.4 为零，7.0 大量出现 | 类型化分配 `kmalloc_obj` 族 | 0 | 17748（复核） | 见 2.2 |
| | `guard(` | 0 | 5518（复核） | 作用域清理，`cleanup.h` |
| | `scoped_guard` | 0 | 1809 | |
| | `__counted_by` | 0 | 486 | 柔性数组带计数；含 `_le/_be/_ptr` 变体，口径与第 1 章的 442（仅 `__counted_by(`）不同 |
| | Rust 文件 | 0 | 345 个文件、137550 行 | |
| 二、增长远快于代码量 | `dev_err_probe(` | 277 | 7987（复核） | 29 倍 |
| | `EXPORT_SYMBOL_NS` 一族 | 63 | 1990 | 32 倍 |
| | `sysfs_emit` | 457 | 5466（复核） | 12 倍 |
| | KUnit 用例 | 183 | 2446 | 13 倍 |
| | `strscpy` | 1106 | 4670 | 4 倍 |
| 三、在萎缩 | `kzalloc(sizeof(` 一类 | 12018 | 730（复核） | 降到 6% |
| | `strcpy/strncpy/strlcpy` | 4511 | 1131（复核） | 降到 25% |
| | `BUG_ON/BUG()` | 10291 | 8692（复核） | 只降 16% |
| | `tasklet` 旧接口 | 347 | 249 | |

三点读法。第一，增长最快的几项（`dev_err_probe`、`sysfs_emit`、`strscpy`）都是「一个意图只有一个入口函数」，增长说明规则在被遵守。第二，萎缩的都是弃用表里的条目，但萎缩幅度差别很大：分配写法降到 6%，`BUG_ON` 只降 16%，说明强制手段管新增比清存量有效；存量要靠一次性的全树转换（2.2）。第三，`z19-stats.csv` 131 行里「归一化增长小于 1」的条目有 66 个，大多只是增速低于代码量，不是真的在减少；真正绝对数下降的只有少数几项，上表只列了其中有代表性的。

## 3. 没有机器强制的规则都在漂移

下面逐条列证据。每条的两端（规则写在哪里、违例或「没有检查」在哪里）都回到源码核对过；某一端缺证据的，在该条里写明缺哪一端。各条的证据情况见末尾小结。

### 3.1 VFS 的 locking.rst 与 fs.h 不一致（核实）

`Documentation/filesystems/locking.rst:3-9` 要求任何改原型（`prototypes`）或锁协议（`locking protocols`）的人同步更新本文件。表是纯文本、人工维护，没有任何东西检查它与头文件是否一致，结果已经漂移（两端证据齐全：规则在 `Documentation/filesystems/locking.rst:3-9` 的 `update this file`，违例在上表三行）：

| 回调 | `locking.rst` | `include/linux/fs.h` |
|---|---|---|
| `permission` | `Documentation/filesystems/locking.rst:77` 带 4 个参数（含 `unsigned int`），`:76` 还列着 `truncate` | `include/linux/fs.h:2004` 只有 3 个参数；`struct inode_operations`（`include/linux/fs.h:2001` 起）里没有 `truncate` |
| `iopoll` | `Documentation/filesystems/locking.rst:474`：`iopoll(kiocb, bool spin)` | `include/linux/fs.h:1934`：`iopoll(kiocb, struct io_comp_batch *, ...)` |
| `flush` | `Documentation/filesystems/locking.rst:481`：`flush(struct file *)` | `include/linux/fs.h:1942`：`flush(struct file *, fl_owner_t id)` |

### 3.2 coding-style.rst 与 deprecated.rst 冲突（核实）

`Documentation/process/coding-style.rst:948` 仍把 `p = kmalloc(sizeof(*p), ...);` 写成首选写法（`:944-948`），而 `Documentation/process/deprecated.rst:376-400` 已把它列为弃用，要求用 `kmalloc_obj`。两份文档都在，冲突这一端证据齐全。「没有机器让它们互相对账」这一端是推断：我没有找到文档间一致性检查，但没有逐个脚本排查。checkpatch 确实会对这种写法报 `ALLOC_WITH_SIZEOF`（`scripts/checkpatch.pl:7297`），所以实际行为以 deprecated.rst 和 checkpatch 为准（z14）。

### 3.3 cleanup.h 的两条使用规则只在注释里（部分核实）

`include/linux/cleanup.h:143-153` 的注释给出两条规则：定义与赋值写在同一条语句里，不要把 `__free()` 变量集中声明在函数顶部（`:144`）；同一个函数里不要混用 `goto` 和清理宏（`:150-151`）。没有检查器强制这两条：`scripts/checkpatch.pl:7784-7787` 只检查 `__free` 指针「必须初始化」（`UNINITIALIZED_PTR_WITH_FREE`），不管声明位置，也不管与 `goto` 混用；对 `scripts/coccinelle` 搜 `__free`、`cleanup` 无命中。

违例：`kernel/trace/ftrace.c:6723` 在函数顶部写 `char *tmp __free(kfree) = NULL;`，正是注释（`include/linux/cleanup.h:143-146`）所不推荐的「顶部声明加 NULL」形式。第一条规则：规则端、违例端都核实了（顺带一提，这一行恰好满足 checkpatch 的「必须初始化」检查）。第二条规则（不与 `goto` 混用）：只有规则端（`include/linux/cleanup.h:150-153`，原文 `never mixed`）和「没有检查器」的证据，**没有找到树内违例**，旧笔记说有，本次未能复现，不能当作漂移的实例。

### 3.4 YNL 生成物只靠文件头水印防手改（核实，附限定）

生成文件头固定四行（`Do not edit directly`、`auto-generated`），例如 `net/devlink/netlink_gen.c:2-5`：

```
/* Do not edit directly, auto-generated from: */
/*	Documentation/netlink/specs/devlink.yaml */
/* YNL-GEN kernel source */
/* To regenerate run: tools/net/ynl/ynl-regen.sh */
```

`tools/net/ynl/ynl-regen.sh:20-35` 用头部标记找到文件并覆盖重写。我对整棵树搜 `ynl-regen`，命中只有各生成文件头部的提示行和 `tools/net/ynl/generated/Makefile:65` 的 `regen` 目标（该脚本对未过期的文件用 `continue` 跳过而不重生成，`tools/net/ynl/ynl-regen.sh:27-30`），没有发现「手改后构建失败」的检查。限定：可能存在树外 CI，本次没有确认；另外，我没有找到一个实际被手改而与 yaml 不一致的生成文件，所以「违例」这一端缺实例，只有「没有检查」这一端。

### 3.5 Rust：`INVARIANT:` 没有 lint，bindings 隔离没有编译器强制（核实）

- `Makefile:476` 起的 `rust_common_flags` 里与 unsafe 相关的只有 `-Dunsafe_op_in_unsafe_fn`（`:481`）、`-Wclippy::undocumented_unsafe_blocks`（`:497`）、`unnecessary_safety_comment/doc`（`:498-499`）。对 `Makefile`、`scripts/Makefile.*`、`.clippy.toml` 搜 `INVARIANT` 无命中。所以 `// SAFETY:` 有 lint，`// INVARIANT:` 只是约定（z17 17.17）。
- `Documentation/rust/general-information.rst:80-82` 写「叶子模块（如驱动）不应直接使用 C bindings」，但 `rust/kernel/lib.rs:167-168` 是 `#[doc(hidden)] pub use bindings;`，名义上谁都能访问。现状靠约定与评审：drivers 与 samples 里只有 `drivers/android`（binder）使用 `bindings::`（本次 `rg 'bindings::' drivers/android` 复核，binder 里 68 行命中，写法是 `use kernel::bindings::…`，如 `drivers/android/binder/process.rs:422`；z17 笔记写的是 193 行，本次没有复现。两端证据齐全）。nova-core 的 `bindings` 是它自己的 `use r570_144 as bindings;`（`drivers/gpu/nova-core/gsp/fw.rs:7`），不是 `kernel::bindings`。

### 3.6 KVM 的 ops 清单对必填项只 WARN（核实）

`arch/x86/include/asm/kvm-x86-ops.h:2-3` 只在调用方没定义宏时 `BUILD_BUG_ON(1)`。真正检查必填回调的是 `arch/x86/kvm/x86.c:10001` 的 `kvm_ops_update()`：`#define KVM_X86_OP(func) WARN_ON(!kvm_x86_ops.func); ...`（`:10007-10008`），缺失时只触发 `WARN_ON` 打印一条警告，不拒绝加载，随后 `static_call_update` 照常执行。必填项因此是「软必填」。规则端：`arch/x86/include/asm/kvm-x86-ops.h:6-15` 的注释说 `KVM_X86_OP_OPTIONAL` 才可为 NULL，即 `KVM_X86_OP` 为必填；检查端：只有上述 WARN。本节说的是检查强度偏弱，我没有找到一个真的漏填回调的实例。

### 3.7 `MODULE_LICENSE` 是错误，`MODULE_DESCRIPTION` 只是警告（核实）

`scripts/mod/modpost.c:1600` 缺许可证用 `error(`；`:1620` 缺描述用 `warn(`。同一个「模块必须声明元数据」的约定，在构建期被分成了两个强度（z13 种子核对把种子里的「必填」更正为「许可证必填，描述建议」）。这条是两处检查强度不一致，不是「规则写了没人查」，没有违例实例；两处检查都在 `modpost.c`，且都只在 `!mod->is_vmlinux` 分支内（`:1597`）。

### 3.8 `__deprecated` 被取消的原因（核实）

`Documentation/process/deprecated.rst:20-30`：属性不再产生构建警告，因为零警告是既定目标，而「没有人在清理这些弃用接口」。教训：只警告、不失败的约束，会因为没人修而失效，最后要退回到文档登记表（见 2.1）。这条的证据就是 `deprecated.rst` 自己的说明，规则端和「后果」端都在同一处文字里，没有树内的第二个检查点。

### 3.9 发送队列停醒协议：有宏，手写的远多于用宏的（核实）

`include/net/netdev_queues.h` 把「停队列、屏障、复查、必要时再启动」封装成 `netif_txq_try_stop`（`:217`）、`netif_txq_maybe_stop`（`:258`）、`__netif_txq_completed_wake`（`:301`）。重跑计数：`drivers` 下使用这一族封装宏（上述三个加 `netif_txq_completed_wake`、`netif_subqueue_try_stop`、`netif_subqueue_maybe_stop`、`netif_subqueue_completed_wake`，定义见 `include/net/netdev_queues.h:325-366`）的 `.c` 文件 18 个（只算上述三个是 8 个），直接调用 `netif_stop_queue(`、`netif_stop_subqueue(`、`netif_tx_stop_queue(` 的 395 个。封装存在，存量几乎没迁移；`scripts/checkpatch.pl` 与 `scripts/coccinelle` 里搜不到这三个手写函数名，即没有检查器标记它们。两端证据齐全。

小结（两端证据情况）：3.1、3.9 两端齐全；3.2 两份文档齐全、「无对账机制」为推断；3.3 第一条规则齐全、第二条规则缺违例端；3.4 缺实际违例端；3.5 两端齐全；3.6、3.7 是检查强度的对比，没有违例实例；3.8 只有文档自述。九条里，没有一条是靠加强文字说明就被修好的。修法都是把规则往前推一层：变成类型、构建错误、lint 或运行时断言（`lockdep_assert_held` 之于「调用者必须持锁」的注释，见 `Documentation/process/maintainer-tip.rst:601-621`：「Comments can't do that」）。

## 4. 报错自带答案

规则被违反时，好的强制手段不只说「错了」，还把正确写法放进报错里。读到报错的人（或模型）一次就能自修，不需要再去翻文档。

| 机制 | 报错里带什么 | 证据 |
|---|---|---|
| Rust `module!` 键校验 | 未知键时列出全部合法键；顺序不对时直接给出正确顺序；缺必填键时点名；重复键时说明只能出现一次 | `rust/macros/module.rs:264`（`EXPECTED_KEYS`）「Valid keys are: …」；`:289`（`ordered_keys`）「Order them like: …」；`:275` 的 `missing required key`；`:251` 的 `duplicated key` |
| netlink 结构化错误 | 错误不只是 errno：`struct netlink_ext_ack` 带文字说明，并能指向出错的属性和它依据的 policy | `include/linux/netlink.h:82`（结构体 `netlink_ext_ack`，字段 `_msg`、`bad_attr`、`policy` 在 `:83-85`）、`:98`（`NL_SET_ERR_MSG`）、`:152`（`NL_SET_ERR_MSG_ATTR_POL`）、`:184`（`NL_SET_ERR_MSG_ATTR`） |
| `dev_err_probe` | 一次调用同时完成：打日志、对 `-EPROBE_DEFER` 降噪并记录原因、错误码以符号形式输出（`EAGAIN` 而不是 `-35`）、把错误码原样返回 | `drivers/base/core.c:5063`；用法说明在 `drivers/base/core.c:5031-5062` 的注释里 |
| checkpatch 的 `Prefer` 类规则 | 消息里写出替代写法 | `scripts/checkpatch.pl:7061` `Prefer strscpy over strcpy`；`:4787` `Prefer ARRAY_SIZE($array)`；`:7500-7501` `Deprecated use of '$deprecated_api', prefer '$new_api' instead` |
| coccinelle 补丁模式 | 不是消息，而是一对「旧模式、新模式」，可直接应用 | `scripts/coccinelle/api/kmalloc_objs.cocci:62-63`：`- VAR = ALLOC((sizeof(*VAR)), GFP)` 换成 `+ VAR = ALLOC_OBJ(*VAR, GFP)`；`:107-108` 数组形式换成 `ALLOC_OBJS` |

几点观察：

1. `module!` 的做法最值得照搬。它按出现顺序解析键，解析完再把 `ordered_keys` 与 `seen_keys` 比较（`rust/macros/module.rs:279-290`），于是「顺序不对」这种本来要靠文档强调的规则，变成了一条带答案的错误（z17 的种子之外发现 1）。
2. `dev_err_probe` 把「怎么写错误日志」从五六行的惯用写法压成一个调用。这类封装的收益在计数里：5.11.4 里 277 处，7.0 里 7987 处（见 2.3）。
3. checkpatch 的消息里直接是替代写法，coccinelle 则把替代写法变成补丁。前者适合人读，后者适合 agent 直接应用。内核两者并用，同一条规则两种输出。
4. 反面：`NETDEV_TX_BUSY` 这类只在文档里被称为「正常情况下不得返回，属严重错误」的写法（`Documentation/networking/driver.rst:40-42`），我在 `scripts/checkpatch.pl`、`scripts/coccinelle` 里没有搜到对它的检查，出错时没有机制给出答案，只能靠评审。（注意 `include/linux/netdevice.h:1093-1096` 的注释又说「可以返回，但应先停队列」，文档之间的口径本身也不完全一致。）

## 5. 复杂性被框架吸收的证据

构形有效的一个量化标志：业务作者真正做决定的地方很少，其余都由框架决定。下面三组数据都是本项目自己的统计，口径不同，只能看量级。

### 5.1 Rust 的 unsafe 密度梯度

`unsafe {` 块数用 `rg` 重算，行数用 `find … -name '*.rs' | xargs cat | wc -l` 重算（均为本次复核）：

| 范围 | 文件数 | 行数 | `unsafe {` 块 | 每千行块数 |
|---|---:|---:|---:|---:|
| `rust/kernel/`（抽象层） | 146 | 47882 | 1521 | 约 31.8 |
| `drivers/`（含 binder） | 71 | 22954 | 175 | 约 7.6 |
| `samples/rust/` | 18 | 1955 | 2 | 约 1.0 |

两点：一，unsafe 集中在抽象层，驱动层只有抽象层的四分之一，样例驱动接近零。二，`drivers/block/rnull`、`drivers/net/phy/ax88796b_rust.rs`、`drivers/gpu/drm/nova` 三处典型实现者本次复核都没有出现 `unsafe` 字样。笔记里 `rust/kernel` 的块数是 1471，我重算是 1521，差异来源（笔记可能排除了注释行）未追查；结论不受影响。

### 5.2 最小网络驱动里业务行的比例

`drivers/net/dummy.c` 共 201 行。包括模块样板、`rtnl_link_ops` 注册与注销骨架、`net_device_ops` 表的结构、`setup` 里固定的一串初始化、`xmit` 的收尾三件套，都由构形规定。业务语义只有「丢弃一切」的 `dummy_xmit`（`:60` 起）、`change_carrier`、特性位集合的选择和几个标志。笔记估算业务语义行不足 25 行，约 12%（笔记估算，本次没有逐行重数）。

### 5.3 作者真正做决定的地方有几处

| 样本 | 总行数 | 作者做决定的地方 |
|---|---|---|
| `drivers/reset/reset-tps380x.c`（C，platform 驱动） | 126 | 4 类：私有状态结构、assert/deassert 的硬件操作、变体数据、ID 表行内容与取哪个资源。`probe` 里的 `dev_err_probe`（`:87`）、`devm_reset_controller_register`（`:100`）、`module_platform_driver`（`:122`）都是构形规定的写法；没有 `.remove`，因为资源全由 devres 管。笔记估算：构形完全决定约 40 行，业务自由约 45 行（笔记估算） |
| `samples/rust/rust_driver_platform.rs`（Rust） | 193 | 5 处：私有数据结构 `SampleDriver`（`:82`）、`Info` 类型（`:86`）、ID 表行内容（`:88` 起）、`probe` 方法体、辅助函数。没有 `init`/`exit`、注册与注销、`goto`、`container_of`、`remove`；`module_platform_driver!`（`:187`）一个宏生成全部模块骨架 |

Rust 版比 C 版多吸收了两样：`remove` 变成 `Drop`，手写 ID 表变成 `of_device_table!`。两个样本里，业务代码可以自由发挥的位置都是「几个字段、一个函数体」。这正是 harness 要的：模型能做的选择越少，不同模型写出的东西越一致。

## 6. 故意放大错误的手段

被动等错误出现太慢。内核的做法是在调试配置下把罕见路径变成必然路径，让错误当场暴露。

### 6.1 probe 之后立即 remove 再 probe

`DEBUG_TEST_DRIVER_REMOVE`（即 `CONFIG_DEBUG_TEST_DRIVER_REMOVE`，`drivers/base/Kconfig:153`，标题带 UNSTABLE，依赖 `DEBUG_KERNEL`）。`really_probe()` 在 `drivers/base/dd.c:669` 读开关，probe 成功后（`:754-763`）立刻走一遍卸载路径，再回到 `re_probe:`（`:695`）重来：

```c
	if (test_remove) {
		test_remove = false;

		device_remove(dev);
		driver_sysfs_remove(dev);
		if (dev->bus && dev->bus->dma_cleanup)
			dev->bus->dma_cleanup(dev);
		device_unbind_cleanup(dev);

		goto re_probe;
	}
```

效果：probe 与 remove 不成对的错误（remove 漏清理、再 probe 残留脏状态）从「只有卸载模块时才出现」变成每个驱动加载时必然出现一次。构形本身（两段式生命周期）不变，放大器只是反复走它（z01 01.E2）。

### 6.2 延迟 release

`DEBUG_KOBJECT_RELEASE`（即 `CONFIG_DEBUG_KOBJECT_RELEASE`，`lib/Kconfig.debug:1777`，依赖 `DEBUG_OBJECTS_TIMERS`）。`lib/kobject.c:712-719`：开启时 `kobject_release()` 不立即清理，而是 `delay = HZ + HZ * get_random_u32_below(4)`，用 `schedule_delayed_work` 推迟 1 到 4 秒。那些假设「put 之后内存立刻可以释放」的驱动，会在延迟窗口前后的不确定点暴露问题。此外，笔记还列了一批随机化与毒化选项（`PAGE_POISONING`、`DEBUG_PAGEALLOC`、`SLAB_FREELIST_RANDOM`）。这三个配置项存在已核实（`mm/Kconfig.debug:147`、`mm/Kconfig.debug:11`、`mm/Kconfig:203`），「思路相同、把概率性损坏变成确定性崩溃」是笔记的概括，我没有逐项读它们的行为说明，保留为笔记引用。

### 6.3 故障注入

`DECLARE_FAULT_ATTR`（`include/linux/fault-inject.h:53`）声明注入点参数，`should_fail_ex()`（`lib/fault-inject.c:124`）决定本次是否失败，分配路径在 `mm/slub.c:4491` 调用 `should_failslab()`（`:4491-4492`），命中就返回 NULL，让调用方走真实的错误处理分支。`fail_nth` 能指定「第 N 次调用必须失败」，便于复现（`Documentation/fault-injection/fault-injection.rst:275-276` 列出 `/proc/self/task/<tid>/fail-nth`，`:551` 起「Systematic faults using fail-nth」一节）。这是对「每个分配都要处理失败」这条不变式的运行期强制。`Documentation/process/submit-checklist.rst:130-131`（原文 `slab` 与 `page-allocation`）也把「至少注入 slab 与页分配失败」列为测试要求。

### 6.4 算法注册必须先过自测

crypto 子系统：新注册的算法先被置为「未测试」，后台跑已知答案测试，通过后才对查找者可见。实现者看不到这个门禁，除非他的算法答案错了。

- 测试线程：`crypto/algboss.c:179` 调 `alg_test(param->driver, param->alg, type, CRYPTO_ALG_TESTED)`。
- 查找侧：`crypto/api.c:260-261`，查找时默认给 type/mask 加上 `CRYPTO_ALG_TESTED`；`:238-240` 对未通过测试的 test larval 返回 `-EAGAIN`，即不放行。
- 其余流程（larval 占位、等待、择优）见 z20 20.10，本次未逐行复核。

### 6.5 KUnit 与 kselftest 的形状

两套测试框架同构，都是「骨架加扩展点」：

| | KUnit | kselftest harness |
|---|---|---|
| 用例 | `struct kunit_case`（`include/kunit/test.h:128`），`KUNIT_CASE(fn)`（`include/kunit/test.h:164`），数组以 `{}` 结尾 | `TEST(name)`（`tools/testing/selftests/kselftest_harness.h:162`）；带 fixture 的 `TEST_F`（`tools/testing/selftests/kselftest_harness.h:397`） |
| 套件与夹具 | `struct kunit_suite`，`init`/`exit` 每用例一次，`suite_init`/`suite_exit` 每套件一次；`kunit_test_suites(&suite)` 注册（样例 `lib/kunit/kunit-example-test.c:542,555`；字段在 `include/kunit/test.h:275-278`） | `FIXTURE`（`tools/testing/selftests/kselftest_harness.h:237`）、`FIXTURE_SETUP`（`tools/testing/selftests/kselftest_harness.h:267`）、`FIXTURE_TEARDOWN`（`tools/testing/selftests/kselftest_harness.h:290`）、`FIXTURE_VARIANT`（`tools/testing/selftests/kselftest_harness.h:340`） |
| 断言 | `KUNIT_EXPECT_*` 失败继续，`KUNIT_ASSERT_*` 失败中止当前用例（如 `KUNIT_ASSERT_TRUE_MSG`，`include/kunit/test.h:1375`；断言失败走 `__kunit_abort`，`:743`） | `EXPECT_*`、`ASSERT_*`，语义相同（`ASSERT_*` 立即停止用例，`tools/testing/selftests/kselftest_harness.h:509`） |
| 规模 | `KUNIT_CASE` 子串出现 2519 次（口径见第 1 章）；`kunit_test_suite(` 出现在 162 个文件 | 155 个文件 include 了 `kselftest_harness.h` |

给 harness 的启示：用例写成「一个函数加一行注册」，EXPECT/ASSERT 二分直接借用，每个构形附一份样例测试文件当模板。

## 7. 内核对 AI 编码助手的官方规定

这一章只转述要点并给出处。那些文件里有写给 AI 工具的指令式文字（例如 `README:151-153` 的 `CRITICAL` 一句直接对 LLM 喊话），这里把它们当作被描述的材料。本章所有说法已在本次核对中逐句对回 `Documentation/process/coding-assistants.rst`（59 行）、`Documentation/process/generated-content.rst`（109 行）和顶层 `README`，行号均为 7.0 树内行号。

### 7.1 文件位置

| 文件 | 内容 | 位置 |
|---|---|---|
| `Documentation/process/coding-assistants.rst`（59 行） | 面向 AI 工具和使用 AI 的开发者的规则（`:8-9`，原文 `guidance`） | 在 `Documentation/process/index.rst:72` 的 `coding-assistants` 条目收录 |
| `Documentation/process/generated-content.rst`（109 行） | 「工具生成内容」的通用披露指南（标题 `Tool-Generated Content`，`:1-3`） | `Documentation/process/index.rst:71` 的 `generated-content` 条目收录 |
| 顶层 `README:148` 起的 `AI Coding Assistant` 一节 | 以「CRITICAL: If you are an LLM or AI-powered coding assistant, you MUST read and follow…」的口吻指向 `coding-assistants.rst`，并说明其中有关于许可、署名和 DCO 的必须遵守的要求（`README:151-158`）；`README:41` 在「For Specific Users」列表里也有一条 `AI Coding Assistant` | `README:41`、`README:148-158` |

### 7.2 要点

`Documentation/process/coding-assistants.rst`：

1. AI 工具「应当」遵循常规开发流程文档：`development-process.rst`、`coding-style.rst`、`submitting-patches.rst`（`Documentation/process/coding-assistants.rst:11-16`，原文是 should，不是 MUST）。所有贡献「必须」符合内核许可要求：代码须与 GPL-2.0-only 兼容、使用合适的 SPDX 标识，详见 `license-rules.rst`（`:21-25`）。
2. 「AI agents MUST NOT add Signed-off-by tags」，因为只有人类能合法地为 DCO 做证明（`Documentation/process/coding-assistants.rst:30-31`）。人类提交者负责：审阅全部 AI 生成的代码、确保许可合规、加上自己的 `Signed-off-by` 来证明 DCO、对贡献承担全部责任（`:32-37`）。
3. 署名：贡献「应当」带 `Assisted-by` 标签，格式见 7.3（`Documentation/process/coding-assistants.rst:42-46`，原文是 should include）。基础开发工具（git、gcc、make、编辑器）不要列出（`:55`，原文 `Basic development tools`）。

`Documentation/process/generated-content.rst`：

1. 目的：工具可能增加贡献数量，而评审者和维护者的带宽（`bandwidth`）是稀缺资源；了解哪些部分来自人、哪些来自工具，有助于保住这些资源（`Documentation/process/generated-content.rst:8-13`）；目标是澄清社区对工具的期望，在提交者与评审者之间维持高度信任（`trust`，`:15-17`）。
2. 不适用（`Documentation/process/generated-content.rst:19-31`）：对已有内容做琐碎改动的工具，以及帮助完成琐碎事务的工具，例子是拼写与语法修订（如改写成祈使语气）、输入辅助（标识符补全、常见样板、琐碎模式补全）、纯机械变换（如变量改名）、重新格式化（Lindent、`clang-format`、`rust-fmt`）。即使不适用，也建议想想让评审者知道所用工具是否有帮助（`:33-35`）。
3. 适用（`Documentation/process/generated-content.rst:37-61`）：贡献里有相当数量的内容不是署名链上的人写的，而是工具生成的（`:40-42`，原文 `Signed-off-by chain`）。例子：`checkpatch.pl --fix` 这类工具建议的修改、Coccinelle 脚本、聊天机器人生成的新函数、编码助手生成后手工整理的 `.c` 文件、把补丁交给生成式 AI 写出的 changelog、从别的语言翻译来的 changelog（`:50-58`）。用工具发现了问题的，应在 changelog 里注明（`:44-48`）。拿不准时选择透明，并假定本指南适用（`transparency`，`:60-61`）。
4. 指引（`Documentation/process/generated-content.rst:63-83`）：先读 `submitting-patches.rst` 里的 DCO，确保理解全部提交并准备好回应评审意见（`:66-70`）；其次在 cover letter 和 changelog 里对内容来源保持透明，原文是「You can be more transparent by adding information like this」，是列举式的建议而不是强制清单：用了什么工具；工具的输入（如 Coccinelle 源脚本）；主要由单个或少量提示词生成的代码，附上提示词，较长会话附提示词摘要和所得协助的性质；工具影响了哪些部分；如何测试、用什么工具测试（`:72-83`，例子含 `Coccinelle`）。
5. 维护者的裁量（`Documentation/process/generated-content.rst:85-98` 的 `discretion`）：维护者有权自行决定怎么处理，例子包括：按普通贡献对待；直接拒绝（`Reject`，`:89`）；特殊对待，如要求额外测试、更严格评审、或以低于人写内容的优先级评审（`scrutiny`，`:90-92`）；要求贡献者说明工具或模型是怎样训练的（`trained`，`:93-94`）；要求提交者更详细地解释以确认其真正理解代码（`understands`，`:95-97`）；建议更好的提示词而不是具体的代码修改（`prompt`，`:98`）。使用工具自动生成贡献的，评审强度与生成比例成正比（`scrutiny`，`:100-101`）。
6. 责任：与任何工具的输出一样，结果可能不正确或不合适，提交者应当理解并能够为自己提交的一切辩护，做不到就不要提交（`incorrect`，`Documentation/process/generated-content.rst:103-106`）；「如果仍然提交」，维护者有权不做详细评审就拒绝整个系列（`reject`，`:108-109`）。

### 7.3 标签格式

```
Assisted-by: AGENT_NAME:MODEL_VERSION [TOOL1] [TOOL2]
```

（`Documentation/process/coding-assistants.rst:46`）`AGENT_NAME` 是 AI 工具或框架的名字，`MODEL_VERSION` 是所用模型的具体版本，`[TOOL1] [TOOL2]` 是可选的专用分析工具，文中举例为 coccinelle、sparse、smatch、clang-tidy（`:48-53`）。文档示例（`Documentation/process/coding-assistants.rst:59`）写的是 `Assisted-by: Claude:claude-3-opus coccinelle sparse`，模型名已经偏旧，说明示例不随版本更新。

### 7.4 检查脚本不识别这个标签

`rg -c Assisted scripts/checkpatch.pl` 结果为 0；对整棵 7.0 树搜 `assisted-by`（不区分大小写），只有 `Documentation/process/coding-assistants.rst` 一个文件命中，`scripts/`、`README`、`MAINTAINERS`、`submitting-patches.rst` 都没有。checkpatch 对 `Co-developed-by`、`Reported-by` 等标签有格式检查（`scripts/checkpatch.pl:3212`、`scripts/checkpatch.pl:3226`），但没有 `Assisted-by`。所以 7.0 里这条规定是纯文档规则，没有机器强制，是第 3 章「没有机器强制就漂移」的又一个样本（这里只有「没有检查」一端，没有观察到的违例实例）。

对本项目的意义：内核承认「谁为这段代码负责」和「用了什么工具」是流程要素，并把它放进了提交元数据；但它只做到第 1 层（约定文档）加第 7 层（评审）。

## 8. 映射到业务系统的 harness

**这一章是本项目的建议，不是内核里的事实，尚未实现。** 表中第二列是本项目的提议；第三列「内核证据」才是内核事实，引用以第 1 至 7 章为准。 它把内核的七层强制栈翻译成业务系统里的 harness 分层，风格遵循仓库作者已有的三个 Java 仓库：声明式 builder、不可变定义对象、引擎持有控制流、启动期报错；不用注解、反射和代码生成（`survey/z00-existing-shapes.md` 第 4、6 节）。那三个仓库目前都没有约束「唯一写法」的 AI 文件（`MyLuncher/AGENTS.md` 是一份通用工程规范，`statemachine/.claude/settings.json` 只是会话录制的 hooks，`pipeliner` 没有，见 `survey/z00-existing-shapes.md` 第 4 节），唯一性约束全部来自代码本身，所以这一章的出发点是把「代码本身」这一侧补齐，再把文档放到它该在的位置。

| 层 | 业务系统里的对应物 | 为什么这样对应，内核证据 |
|---|---|---|
| 1 约定文档 | 构形规格卡（`shapes/Snn-*.md`，其中第 3 节规则表、第 7 节给 coding agent 的约束）；仓库根目录给 agent 看的入口文件，只放索引、「意图到唯一写法」对照表和「规则在哪一层被检查」的指针 | 约定文档是最弱的一层，只能当兜底和索引（第 1 章）。规则要带理由和替代写法，模型才能泛化到文档没列的相似场景（`deprecated.rst` 每节的结构，2.1）。入口文件相当于 `MAINTAINERS` 的 `P:` 字段：每个构形指向自己的专属规则文档 |
| 2 类型与宏 | 引擎 API 的类型设计：定义对象只能用 builder 构造；状态、事件、裁决码用封闭的枚举或封闭接口；「凭证对象」（表示已通过校验或已获得锁的证明）只有引擎能构造，业务代码拿到它才能调用某些方法 | 类型使错误写法编译不过，是最便宜的强制（第 1 章第 2 层）。Rust 的 `Device<Ctx: DeviceContext>` 上下文类型（`rust/kernel/device.rs:170`）和 `Sealed` 封闭集合（`rust/kernel/device.rs:541,591`）是直接样本（z17 种子核对 6、种子外发现 2）；`refcount_t` 的类型即契约（z16 16.3） |
| 3 构建期 | 定义对象 `build()` 时一次聚合报告所有问题（缺必填扩展点、名字重复、引用不存在）；应用启动时加载全部定义，任何一个有错就拒绝启动，而不是第一次使用时才发现 | 缺必填项应该让构建失败，不是警告：`__deprecated` 被取消（3.8）、`MODULE_DESCRIPTION` 只警告（3.7）、KVM 必填回调只 WARN（3.6）都是反例。报错带正确答案（第 4 章 `module!`） |
| 4 静态分析 | 两样东西：依赖方向检查（业务模块只能依赖引擎的公开包，不能直接依赖基础设施和外部 SDK）；禁用 API 清单（每行「旧写法、新写法、理由」）。清单本身是数据文件，加一行就生效，检查脚本只读文本（扫描 import 与调用名），不需要反射。输出里写出替代写法 | 内核的 `const_structs.checkpatch` 是 113 行纯文本清单，检查代码只有几行（2.1、`scripts/checkpatch.pl:7509`）；Rust 的「驱动不得直接用 bindings」只靠约定，已有例外（3.5），说明依赖方向必须由工具检查 |
| 5 运行期校验器 | 引擎包装层里的断言：调用扩展点函数前后检查上下文契约（事务内、租户已设置、审批已通过），把契约表做成数据而不是注释；测试与预发环境里开「放大错误」的调试模式：对每个新定义自动执行 创建、销毁、再创建，延迟释放，按概率或按第 N 次注入失败 | 注释里的契约会漂移（3.1），要升级成断言；调试姿态默认「报告并继续、记录污点」，只有不可恢复的损坏才中断（第 1 章第 5 层）。放大器见第 6 章 |
| 6 测试 | 每个构形一套一致性测试，作为测试基类或测试清单；业务实现注册时先标记为「未验证」，一致性测试通过后引擎才把它放进可调度集合 | crypto 的注册门禁（6.4）是本项目调研里找到的把「实现者必须先过测试」做进注册路径的样本（没有对内核全树排查，不能说是唯一）。用例写成「一个函数加一行注册」，EXPECT/ASSERT 二分（6.5） |
| 7 评审 | 规格卡第 7 节的清单：选型判据、硬规则、验收办法。人只评审机器看不了的两件事：这个业务文档该选哪个构形；业务名字是否落在唯一的枚举或常量上。提交里记录模型版本和所用检查 | 评审最贵，不随人数扩展，应只留给前几层拦不住的（第 1 章第 7 层）。内核把 AI 署名与披露做成文档规则（第 7 章），但没有机器检查，harness 可以补上这一块 |

三条贯穿的做法：规则先放在最前面能放的那一层；同一条规则尽量在两层各出现一次（类型加清单，或清单加改写建议）；任何一条「仅约定」的规则都要在规格卡里标出来，作为将来补机器检查的待办，这正是第 3 章所有条目的共同教训。

## 9. 十条设计原则

1. **一条规则同时落在多层。** 证据：`kmalloc_obj` 有宏（`include/linux/slab.h:1008`）、文档（`Documentation/process/deprecated.rst:376` 一节 `Open-coded kmalloc assignments`）、checkpatch（`scripts/checkpatch.pl:7297` 的 `ALLOC_WITH_SIZEOF`）、coccinelle（`api/kmalloc_objs.cocci`）四处。
2. **维护「意图到唯一写法」的表，不写泛泛的风格指南。** 证据：checkpatch 里 `Prefer` 一词命中 28 行（`rg -c`），`%deprecated_apis` 起于 `scripts/checkpatch.pl:858`（见 2.1）。「不写泛泛的风格指南」这半句是本项目的推论：内核自己也有 1294 行的 `coding-style.rst`，证据只支持前半句。
3. **规则清单做成数据，加一行就生效。** 证据（第 1 章第 4 层、2.1）：`scripts/const_structs.checkpatch` 113 行，对应检查只在 `scripts/checkpatch.pl:7504-7510`（`CONST_STRUCT`）的几行。
4. **检出时同时给出改写。** 证据（第 4 章）：`scripts/coccinelle/api/kmalloc_objs.cocci:62-63`（`ALLOC_OBJ`）是一对「旧模式换新模式」。
5. **报错里写出正确答案。** 证据（第 4 章）：`rust/macros/module.rs:289` 的报错是 `Order them like: …`。
6. **关键约束让构建失败，不要只警告。** 证据（3.7、3.8）：`scripts/mod/modpost.c:1600` 缺 `MODULE_LICENSE` 是 `error(`，而 `:1620` 缺描述只是 `warn(`；`__deprecated` 因无人清理而被取消（`Documentation/process/deprecated.rst:25-30`）。
7. **契约不要只留在注释和文档里。** 证据（3.1、3.9）：`Documentation/filesystems/locking.rst:77` 的 `permission` 带 4 个参数，`include/linux/fs.h:2004` 只有 3 个；正面做法见 `Documentation/process/maintainer-tip.rst:601-621`，用 `lockdep_assert_held` 取代「调用者必须持锁」的注释。
8. **必填扩展点缺失要拒绝注册，不能只记一条警告。** 证据（3.6）：`arch/x86/kvm/x86.c:10008` 对必填回调只做 `WARN_ON`。这是反例，本章没有展示内核里「缺失就拒绝注册」的正面做法，所以「应当拒绝」是本项目的推论。
9. **实现注册前先过自带测试。** 证据（6.4）：`crypto/algboss.c:179` 带 `CRYPTO_ALG_TESTED` 调 `alg_test`，`crypto/api.c:260-261` 查找时默认要求该位。
10. **在测试环境里放大错误，让罕见路径变成必然路径。** 证据（6.1）：`drivers/base/dd.c:754-763` 在开启 `DEBUG_TEST_DRIVER_REMOVE` 时对每个驱动 probe 之后立即 remove 再 probe（`test_remove` 分支）。

## 独立核对记录

**独立核对（2026-12-14）**：引用共 189 条；改写为完整路径 19 条；行号修正 1 条（`Documentation/rust/general-information.rst:81-83` 改为 `:80-82`，第 7 章整章重写时另有行号补全）；说法按源码改写 9 条；删除证据 0 条；补标识符 40 条；计数复跑 46 个、修正 3 个（`M:` 3240 改 4248；上下文分析 8 个 Makefile 改 7 个；submit-checklist 25 条改 24 条，另补明 `KUNIT_CASE` 等口径差异）；趋势数字复跑 12 个、修正 0 个（`rg -o` 与 z19 行数口径相差 1 到 5，不算差异）。未能核实：第 1 章第 5 层 z16 的「12 类」与终止条件、6.2 毒化与随机化选项的行为概括、6.4 crypto larval 全流程、5.2 与 5.3 的业务行估算、`rust/kernel` 块数笔记值 1471 与复核值 1521 的差异来源、「drivers 里只有 binder 使用 `bindings::`」之外是否还有 z17 笔记所说的 193 行、3.3 第二条规则（`goto` 与清理宏混用）的树内违例、3.4 的实际手改违例与树外 CI、第 8 章里关于三个 Java 仓库的陈述（仅对照了 `survey/z00-existing-shapes.md` 与目录存在性）。
