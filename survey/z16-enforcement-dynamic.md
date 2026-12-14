# Zone 16：强制手段（运行时验证器与测试）

> 范围：`kernel/locking/lockdep.c`、`include/linux/lockdep.h`、`lib/debugobjects.c`、`include/linux/debugobjects.h`、`lib/refcount.c`、`include/linux/refcount.h`、`lib/Kconfig.debug`、`lib/Kconfig.kasan`、`lib/Kconfig.kcsan`、`lib/Kconfig.ubsan`、`lib/Kconfig.kfence`、`mm/kasan/`、`mm/kfence/`、`kernel/kcsan/`、`lib/ubsan.c`、`include/linux/fortify-string.h`、`kernel/sched/core.c`、`include/linux/kernel.h`、`include/asm-generic/bug.h`、`kernel/dma/Kconfig`、`lib/list_debug.c`、`drivers/base/dd.c`、`lib/kobject.c`、`lib/fault-inject.c`、`include/linux/fault-inject.h`、`lib/kunit/`、`include/kunit/`、`tools/testing/selftests/kselftest_harness.h`、`tools/objtool/check.c`、`scripts/mod/modpost.c`、`kernel/rcu/Kconfig.debug`、`kernel/kcov.c`、`crypto/api.c`、`crypto/algboss.c`
>
> 实际读过的核心文件：以上列表全部用 Grep 定位并 Read 过相关片段，见下文每条证据。

## 总表

| 机制 | 守护的不变式 | 不变式如何声明给验证器 | 违例时的表现 | 开关与开销 | 证据 |
|---|---|---|---|---|---|
| lockdep | 锁获取顺序全局一致（无环）、持锁状态、IRQ 安全类别、`lockdep_assert_held` 断言 | `lockdep_init_map_type()` 注册 `lock_class_key`；`lock_acquire`/`lock_release` 在每次加解锁时被静态自动插桩调用，无需手写注解 | `pr_warn` 打印多段 ASCII-art splat（"possible circular locking dependency detected" 等），`debug_locks_off()` 关闭后续检测，不 panic，但 `add_taint(TAINT_WARN,...)` | `CONFIG_PROVE_LOCKING`（select `LOCKDEP`），每次加/解锁都要走图算法，开销显著仅用于调试内核 | `kernel/locking/lockdep.c:1961-1973`（circular bug header），`kernel/locking/lockdep.c:2005-2057`（print_circular_bug），`include/linux/lockdep.h:284-294`（`lockdep_assert_held`），`lib/Kconfig.debug:1449-1464`（PROVE_LOCKING） |
| `might_sleep`/`__might_resched` | 原子上下文（禁抢占/持锁/中断关闭/RCU 读临界区）内不得调用可睡眠函数 | 调用处显式插入 `might_sleep()` 宏；检测靠运行时读 `preempt_count()`/`irqs_disabled()`/`rcu_preempt_depth()`，无需单独注册 | `pr_err("BUG: sleeping function called from invalid context...")`，打印 `in_atomic()`/`irqs_disabled()`/`preempt_count` 诊断行，`debug_show_held_locks`，`dump_stack()`，最后 `add_taint(TAINT_WARN, LOCKDEP_STILL_OK)`；不终止 | `CONFIG_DEBUG_ATOMIC_SLEEP`，有 1 秒限流（`prev_jiffy`） | `kernel/sched/core.c:8842-8890`（`__might_resched`），`include/linux/kernel.h:90-91`（`might_sleep()` 宏） |
| `refcount_t` 饱和/下溢检测 | 引用计数永不回绕；0→非0、UAF 递增、递减下溢都要被捕获并饱和锁死 | 类型本身（`refcount_t` 包一个 `atomic_t`），所有操作必须走 `refcount_inc/dec/...` API，由实现内部的 cmpxchg 循环检测越界 | `refcount_warn_saturate()`：先 `refcount_set(r, REFCOUNT_SATURATED)` 锁死该引用计数（之后恒为饱和值，不再变化），再按场景 `WARN_ONCE` 打印具体原因（"leaking memory"/"use-after-free"） | `CONFIG_REFCOUNT_FULL`（见下，影响是否内联快速路径还是走完整检查），本身默认已启用基础检查 | `lib/refcount.c:11-37`（`refcount_warn_saturate`），`include/linux/refcount.h:115`（`REFCOUNT_SATURATED = INT_MIN/2`） |
| debugobjects | 对象生命周期状态机（none→init→inactive↔active→destroyed），防止在错误状态下 init/activate/destroy/free | 子系统注册一个 `struct debug_obj_descr`（名字 + `is_static_object` + `fixup_*` 回调），对象本身挂一个 hash 桶里的 `struct debug_obj` 记录当前 state | `debug_print_object()`：`WARN(1, "ODEBUG: %s %s (active state %u) object: %p ...")`，随后调用 `debug_obj_fixup()` 尝试修复（调用 `fixup_init/fixup_activate/...` 回调把对象拉回合法状态）以便继续运行，不终止 | `CONFIG_DEBUG_OBJECTS`（+`DEBUG_OBJECTS_FREE`/`_TIMERS`/`_WORK`/`_RCU_HEAD`/`_SELFTEST` 子开关），对每次 init/activate/destroy/free 都要哈希查找，有运行时开销 | `include/linux/debugobjects.h:9-15`（state 枚举），`include/linux/debugobjects.h:41-67`（`debug_obj_descr` 与 fixup 回调签名），`lib/debugobjects.c:611-635`（`debug_print_object`），`lib/debugobjects.c:878-913`（`debug_object_deactivate` 状态机），`lib/debugobjects.c:921-959`（`debug_object_destroy` 状态机+`fixup_destroy`），`lib/Kconfig.debug:761-776` |
| KASAN | 堆/栈/全局对象的越界读写与 use-after-free | 编译器插桩（每次内存访问前调用 shadow 内存检查），对象本身无需手写注解；quarantine/隐藏 header 由分配器钩子自动维护 | `kasan_report()` 打印访问地址、影子内存状态、分配/释放时的调用栈；`panic_on_warn`/`KASAN_FAIL_PANIC` 可配置为 panic，默认只报告继续运行 | `CONFIG_KASAN`（generic/sw-tags/hw-tags 三种实现），显著内存与速度开销，只用于开发/测试内核 | `mm/kasan/report.c:567-571`（`kasan_report` 注释+签名），`lib/Kconfig.kasan:46-61`（menuconfig 帮助文本） |
| KFENCE | 采样式堆越界/UAF/无效释放检测（低开销生产可用版 KASAN） | 不需要插桩全部访问：以采样间隔把部分 slab 对象重新分配到受保护页（前后设 guard page），利用缺页异常捕获越界/UAF | `kfence_report_error()` 在页错误/对象损坏处触发报告；`core.c:348` 检测到对象损坏时上报 `KFENCE_ERROR_CORRUPTION` | `CONFIG_KFENCE`，`KFENCE_SAMPLE_INTERVAL`（默认 100ms）控制开销，号称可在生产环境开启 | `lib/Kconfig.kfence:6-25`（menuconfig 帮助），`mm/kfence/core.c:348,530,1327,1331`（`kfence_report_error` 调用点），`mm/kfence/report.c:192`（函数定义） |
| KCSAN | 并发数据竞争（未加锁的并发读写），以及显式的访问约束断言 | 编译器插桩内存访问，运行时用 watchpoint 采样方式检测竞争；另有 `ASSERT_EXCLUSIVE_*` 系列显式注解供开发者标注访问约束 | `print_report()` 打印竞争双方的访问类型、调用栈 | `CONFIG_KCSAN`，采样开销远低于全量插桩，但与 KASAN 互斥（`depends on !KASAN`） | `lib/Kconfig.kcsan:13-29`（menuconfig），`kernel/kcsan/report.c:391`（`print_report`），`kernel/kcsan/report.c:683,694,697,715`（调用点） |
| UBSAN | C 标准未定义行为：整数溢出、空指针解引用、类型不匹配、数组越界、移位越界等 | 编译器在触发点插入对 `__ubsan_handle_*` 的调用，携带 `source_location`/类型描述数据，不需要手写注解 | `ubsan_prologue()` 打印 "UBSAN: <reason> in <file>:<line>"；`CONFIG_UBSAN_TRAP` 下直接执行陷阱指令（更小但不可读），否则只打印报告继续运行 | `CONFIG_UBSAN`，各检查项（`UBSAN_BOUNDS`、`UBSAN_SHIFT` 等）可单独开关，显著代码体积与速度开销 | `lib/Kconfig.ubsan:5-20`（menuconfig + `UBSAN_TRAP`），`lib/ubsan.c:219`（`ubsan_prologue`），`lib/ubsan.c:267-471`（各 `__ubsan_handle_*`） |
| FORTIFY_SOURCE | `str*`/`mem*` 系列 libc 风格函数的缓冲区大小不得超过编译期可知的对象大小 | `__builtin_object_size` 在编译期推导缓冲区大小，运行时在越界时调用 `fortify_panic`；超限函数签名本身即是注解 | `__fortify_report()` 先 `WARN(1, "...detected buffer overflow...")`，`__fortify_panic()` 再调用 `BUG()` 终止 | 由 `CONFIG_FORTIFY_SOURCE` 控制（未在本次读取的文件直接确认 Kconfig 项，但 `fortify-string.h` 是其实现核心），编译期检查几乎零运行时开销，仅越界路径走检查分支 | `include/linux/fortify-string.h:54-59`（`fortify_panic`/`__read_overflow`/`__write_overflow` 声明），`lib/string_helpers.c:1035-1046`（`__fortify_report`→WARN，`__fortify_panic`→BUG） |
| `DEBUG_LIST` / `LIST_HARDENED` | 双向链表 `prev`/`next` 指针一致性，防止 list_add/list_del 在已损坏链表上操作 | 无显式注解，`list_add`/`list_del` 内联调用 `__list_add_valid_or_report`/`__list_del_entry_valid_or_report`，对指针做交叉校验 | `CHECK_DATA_CORRUPTION()` 宏内部报告并返回 bool，调用方决定是否继续；典型行为是打印损坏详情后拒绝该次操作 | `CONFIG_DEBUG_LIST`（select `LIST_HARDENED`），`LIST_HARDENED` 本身更低开销可单独开启 | `lib/list_debug.c:16-54`（`__list_add_valid_or_report`/`__list_del_entry_valid_or_report`），`lib/Kconfig.debug:1801-1813` |
| dma-debug | DMA 映射/解映射必须成对、方向一致、不能对同一内存区域重复映射或提前释放 | `CONFIG_DMA_API_DEBUG` 开启后在 map/unmap 调用处自动记录一个条目（无需驱动显式注解），靠维护一张哈希表追踪 in-flight 映射 | 发现重复/缺失映射时打印详细 WARN（含调用栈），不终止，但能定位到具体驱动 | `CONFIG_DMA_API_DEBUG`，select `NEED_DMA_MAP_STATE`，有性能下降 | `kernel/dma/Kconfig:243-255`（Kconfig 帮助原文） |
| `PROVE_RCU`（含 `rcu_sleep_check`） | RCU 读临界区内不得睡眠；RCU-guarded 指针解引用需要在合法的保护范围内 | `rcu_sleep_check()` 在 `__might_resched` 路径里被调用，检查 `lock_is_held(&rcu_*_lock_map)`；`RCU_LOCKDEP_WARN` 宏供显式断言使用 | `RCU_LOCKDEP_WARN(c,s)` 内部走 lockdep 的 WARN 机制，打印 `s` 给出的说明文字 | `config PROVE_RCU` 为 `def_bool PROVE_LOCKING`，即跟随 lockdep 一起开 | `kernel/rcu/Kconfig.debug:8-9`，`include/linux/rcupdate.h:367-377`（`RCU_LOCKDEP_WARN`），`include/linux/rcupdate.h:397-403`（`rcu_sleep_check`） |
| WARN/BUG 系列规约 | 区分「可恢复的内核内部不一致」（WARN）与「无法继续、必须停机」（BUG），以及禁止用它们处理外部输入错误 | 纯文档/注释约定，无机器强制；`include/asm-generic/bug.h` 头部注释明确写出使用准则 | `BUG()`：打印失败位置后 `panic("BUG!")`，直接终止；`WARN*()`：打印调用栈后返回条件值，继续执行并打 `TAINT_WARN` 标记内核 | 无独立 Kconfig，`BUG()` 依赖 `HAVE_ARCH_BUG` | `include/asm-generic/bug.h:61-82`（BUG 使用准则+实现），`include/asm-generic/bug.h:85-99`（WARN 使用准则） |
| KCOV | 记录每个任务/每次系统调用经过的 PC（覆盖率采集，供模糊测试判断新路径） | 编译器插桩 `__sanitizer_cov_trace_pc()`；用户态通过 `ioctl(KCOV_INIT_TRACE)`→`mmap`→`ioctl(KCOV_ENABLE)` 声明要追踪哪个任务 | 不是错误检测器，是覆盖率收集；无 WARN，只是往共享内存缓冲区写 PC | `CONFIG_KCOV`（+`KCOV_ENABLE_COMPARISONS`），运行时每条插桩指令都有开销 | `kernel/kcov.c:39-46`（ioctl 使用协议注释），`kernel/kcov.c:209-236`（`__sanitizer_cov_trace_pc`），`kernel/kcov.c:594-763`（ioctl 分发） |
| 故障注入 `should_fail`/`FAULT_INJECTION` | 没有，而是反转——系统性地让错误处理分支变得可达（见下文 C 节） | `DECLARE_FAULT_ATTR` 声明，`should_fail()`/`should_failslab()` 在分配路径被调用，`ALLOW_ERROR_INJECTION()` 宏标注哪些函数允许被 BPF/kprobe 覆盖返回值 | 命中时按 `fail_dump()` 打印一次调用栈（除非 `FAULT_NOWARN`），然后让调用方走真实错误路径（如 `-ENOMEM`） | `CONFIG_FAULT_INJECTION`+`FAILSLAB`/`FAIL_PAGE_ALLOC`/`FAIL_MAKE_REQUEST`/`FAIL_FUNCTION` 等子项，通过 debugfs/configfs 配置概率，只在开启时有判断开销 | `include/linux/fault-inject.h:53-56`，`lib/fault-inject.c:124-180`（`should_fail_ex`），`mm/slub.c:4491`（`should_failslab` 调用点），`lib/Kconfig.debug:2085-2146` |

## 各验证器详述

### 16.1 lockdep：锁序证明与上下文安全

- **守护的不变式**：全局单一的锁获取偏序关系不能出现环（A→B 且 B→A）；某把锁在中断上下文是否安全（HARDIRQ/SOFTIRQ-safe/-unsafe）必须和它被持有时的上下文一致；`lockdep_assert_held()` 要求调用点确实持有该锁。
- **声明方式**：每个锁对象内嵌 `struct lockdep_map`，第一次使用时由 `lockdep_init_map_type()`（通常经 `spin_lock_init`/`mutex_init` 等宏间接调用）绑定到一个静态 `lock_class_key`（`include/linux/lockdep.h:128-148`）。之后每次 `lock_acquire`/`lock_release`（`include/linux/lockdep.h:227-231`）由加解锁原语自动调用，构造者不需要手写序列声明——lockdep 在运行中自动积累依赖图。`lockdep_assert_held()`（`include/linux/lockdep.h:284-285`）是唯一需要贡献者显式手写的注解，用来在函数入口声明"调用者必须已持有此锁"。
- **违例表现**：`print_circular_bug()`（`kernel/locking/lockdep.c:2005`）打印多段 `pr_warn` 组成的 "WARNING: possible circular locking dependency detected" splat，列出已持有的锁链与目标锁；随后调用 `debug_locks_off_graph_unlock()` 关闭后续 lockdep 检测（不是关闭内核），不会 panic。IRQ-safe/-unsafe 冲突有专门的 `print_irq_inversion_bug`/锁等级检测，`kernel/locking/lockdep.c:2558-2577` 打印 "lock order detected" 的另一段 splat。
- **开关与开销**：`CONFIG_PROVE_LOCKING`（`lib/Kconfig.debug:1449`）一旦开启会级联选中 `DEBUG_SPINLOCK`/`DEBUG_MUTEXES`/`PREEMPT_COUNT` 等；每次加解锁都要维护依赖图和持锁栈，仅用于调试/CI 内核，生产内核几乎不开。
- **证据**：`kernel/locking/lockdep.c:1961-1973`，`:2005-2057`，`include/linux/lockdep.h:128-148,227-231,284-294`，`lib/Kconfig.debug:1449-1464`。

### 16.2 `might_sleep`/`__might_resched`：原子上下文睡眠检测

- **守护的不变式**：在持有自旋锁、关中断、`preempt_disable()`、RCU 读临界区等不可阻塞上下文中，不得调用可能让出 CPU 的函数（`msleep`、`mutex_lock`、`kmalloc(GFP_KERNEL)` 等内部都带 `might_sleep()`）。
- **声明方式**：由每个可睡眠原语的实现者在函数入口显式插入 `might_sleep()`（`include/linux/kernel.h:90-91`）；检测逻辑则是运行时自动推导——读取当前 `preempt_count()`、`irqs_disabled()`、`rcu_preempt_depth()`、`current->non_block_count`，无需调用方做任何标注。
- **违例表现**：`__might_resched()`（`kernel/sched/core.c:8842`）先做 1 秒限流，再 `pr_err("BUG: sleeping function called from invalid context at %s:%d\n", ...)`，附带 `in_atomic()`/`irqs_disabled()`/`preempt_count` 诊断、`debug_show_held_locks()`、`dump_stack()`，最后 `add_taint(TAINT_WARN, LOCKDEP_STILL_OK)`（`kernel/sched/core.c:8889`）——是报告+打污点，不是终止。
- **开关与开销**：`CONFIG_DEBUG_ATOMIC_SLEEP` 包住 `__might_sleep`/`__might_resched` 的实际实现（`kernel/sched/core.c:8801`），未开启时 `might_sleep()` 退化为 `might_resched()`（`include/linux/kernel.h:133`），几乎零开销。
- **证据**：`kernel/sched/core.c:8801-8890`，`include/linux/kernel.h:79-141`。

### 16.3 `refcount_t`：饱和与下溢检测

- **守护的不变式**：引用计数绝不允许从 0 重新变为非 0（UAF 的典型信号）、不允许溢出回绕、递减到 0 之后再递减是 bug。
- **声明方式**：类型本身即契约——`refcount_t` 是对 `atomic_t` 的包装（`include/linux/refcount.h`），只要全部操作走 `refcount_inc/dec/set/...` API 就自动获得检查，没有额外注册步骤。
- **违例表现**：`refcount_warn_saturate()`（`lib/refcount.c:13-36`）先把计数钉死在 `REFCOUNT_SATURATED = INT_MIN/2`（`include/linux/refcount.h:115`），使得后续任何该引用计数上的操作都视为饱和而不再变化（防止继续被滥用触发真正的释放），再根据场景用 `WARN_ONCE` 打印具体语义（"saturated; leaking memory"、"addition on 0; use-after-free"、"underflow; use-after-free" 等）。`refcount_dec_not_one()`（`lib/refcount.c:74-94`）里对下溢单独有一条 `WARN_ONCE(new > val, "refcount_t: underflow; use-after-free.\n")`（`lib/refcount.c:87`）。
- **开关与开销**：基础 API 本身无开关（始终内建这层检查），`CONFIG_REFCOUNT_FULL`（历史选项，7.0 中检查已下沉为默认行为）影响的是是否走更完整的检查路径 vs 轻量快速路径。
- **证据**：`lib/refcount.c:11-37,74-94`，`include/linux/refcount.h:115`。

### 16.4 debugobjects：对象生命周期状态机 + fixup 回调

- **守护的不变式**：任意追踪类型的对象（timer、work、RCU head 等）必须按 `NONE→INIT→INACTIVE↔ACTIVE→DESTROYED` 的顺序流转；在错误状态下调用 init/activate/destroy/free 都是 bug（例如对一个还 ACTIVE 的 timer 重新 init，或 destroy 一个已经 destroyed 的对象）。
- **声明方式**：子系统必须为自己的对象类型静态定义一个 `struct debug_obj_descr`（`include/linux/debugobjects.h:59-67`），包含 `name`、`is_static_object`，以及 **`fixup_init`/`fixup_activate`/`fixup_destroy`/`fixup_free`/`fixup_assert_init`** 五个回调——这些回调在检测到非法状态转换时被调用，由子系统自己决定如何"修复"（通常是把对象强行复位到合法状态，让内核能继续运行而不是立刻崩溃）。这是和 lockdep/might_sleep 不同的一点：不变式是贡献者通过**注册描述符**显式声明的，不是运行时自动推导的。
- **违例表现**：`debug_print_object()`（`lib/debugobjects.c:611-635`）打印 `WARN(1, "ODEBUG: %s %s (active state %u) object: %p object type: %s hint: %pS\n", ...)`（最多打 5 次，`limit < 5`），随后 `debug_object_fixup()`（`lib/debugobjects.c:641-650`）调用对应的 `fixup_*` 回调尝试修复，如果回调返回 true 则 `debug_objects_fixups++` 计数。状态机转换本身用 `switch(obj->state)` 实现，例如 `debug_object_destroy()`（`lib/debugobjects.c:921-959`）：只有 `ACTIVE`/`DESTROYED` 走到报告分支，`NONE`/`INIT`/`INACTIVE` 直接静默转为 `DESTROYED`。
- **开关与开销**：`CONFIG_DEBUG_OBJECTS`（`lib/Kconfig.debug:761-768`）+ 子类型开关 `DEBUG_OBJECTS_FREE`/`_TIMERS`/`_WORK`/`_RCU_HEAD`/`_PERCPU_COUNTER`/`DEBUG_OBJECTS_SELFTEST`（`lib/Kconfig.debug:770-776` 起）；每次 init/activate/destroy/free 都要哈希查找对象记录，有可观开销，仅用于调试内核。
- **证据**：`include/linux/debugobjects.h:9-15,41-67`，`lib/debugobjects.c:611-650,878-913,921-959`，`lib/Kconfig.debug:761-776`。

### 16.5 KASAN / KFENCE / kmemleak：内存安全三件套

- **KASAN**：编译器对每次内存访问插桩，检查影子内存（shadow memory）标记，捕获堆/栈/全局变量的越界读写与 use-after-free；`kasan_report()`（`mm/kasan/report.c:571`）是唯一的报告入口（注释自称 "the only reporting function that uses..."，`mm/kasan/report.c:567`），打印访问详情、影子内存状态与分配/释放调用栈。`CONFIG_KASAN`（`lib/Kconfig.kasan:46-61`）依架构支持三种模式（generic/sw-tags/hw-tags），开销显著仅用于开发/CI 内核。
- **KFENCE**：牺牲覆盖率换低开销——不是插桩全部访问，而是按采样间隔（默认 100ms，`KFENCE_SAMPLE_INTERVAL`）把少量 slab 对象重新分配到带 guard page 的隔离区域，利用 MMU 缺页异常天然捕获越界/UAF；`kfence_report_error()`（`mm/kfence/report.c:192`）在 `mm/kfence/core.c:348,530,1327,1331` 等多处异常点被调用。Kconfig 帮助文本明确说"设计目标是可以在生产环境开启"（`lib/Kconfig.kfence:12-24`）。
- **kmemleak**：类 Boehm 保守式垃圾回收，追踪所有内存分配/释放，定期标记-清除找出没有任何指针指向的孤儿对象，疑似泄漏对象展示在 `/sys/kernel/debug/kmemleak`（不终止、不 panic，是离线报告工具）。`CONFIG_DEBUG_KMEMLEAK`（`mm/Kconfig.debug:240-260`）select `STACKTRACE`/`STACKDEPOT` 记录分配调用栈。
- **证据**：`mm/kasan/report.c:567-571`，`lib/Kconfig.kasan:46-61`，`lib/Kconfig.kfence:6-25`，`mm/kfence/core.c:348,530,1327,1331`，`mm/kfence/report.c:192`，`mm/Kconfig.debug:240-260`。

### 16.6 KCSAN：数据竞争检测与显式访问断言

- **守护的不变式**：两个 CPU 对同一内存地址的并发访问中至少有一个是写、且没有被同一把锁/屏障排序保护时即为数据竞争；此外提供 `ASSERT_EXCLUSIVE_*` 系列供开发者显式声明"这段代码期望独占访问某块内存"。
- **声明方式**：编译器插桩读写指令，运行时用 watchpoint 采样方式（不是全量检查）捕获竞争，属于自动推导；`ASSERT_EXCLUSIVE_WRITER`/`ASSERT_EXCLUSIVE_ACCESS` 等是开发者需要的显式注解。
- **违例表现**：`print_report()`（`kernel/kcsan/report.c:391`）打印竞争双方访问类型（读/写）、所在函数、调用栈，调用点见 `kernel/kcsan/report.c:683,694,697,715`。
- **开关与开销**：`CONFIG_KCSAN`（`lib/Kconfig.kcsan:13-29`）与 `KASAN` 互斥（`depends on !KASAN`），采样式使开销远低于全量数据竞争检测。
- **证据**：`lib/Kconfig.kcsan:13-29`，`kernel/kcsan/report.c:391,683,694,697,715`。

### 16.7 UBSAN：未定义行为检测

- **守护的不变式**：整数加减乘溢出、除零/取负溢出、隐式类型转换截断、空指针解引用、未对齐访问、数组越界、移位越界等 C 标准未定义行为。
- **声明方式**：纯编译器插桩，每种 UB 在触发点由编译器插入对应的 `__ubsan_handle_*()` 调用，携带 `source_location` 结构体（含 file/line），构造者无需任何注解。
- **违例表现**：`ubsan_prologue()`（`lib/ubsan.c:219`）统一打印形如 "UBSAN: <reason> in <file>:<line>" 的头部，各 `__ubsan_handle_add_overflow`/`__ubsan_handle_out_of_bounds`/`__ubsan_handle_shift_out_of_bounds`（`lib/ubsan.c:267-471`）打印具体数值；`CONFIG_UBSAN_TRAP`（`lib/Kconfig.ubsan:16`，帮助文本说明"更小但更不可读，直接 abort"）下不打印而是直接触发陷阱指令杀死内核，否则默认只报告不终止。
- **开关与开销**：`CONFIG_UBSAN` menuconfig（`lib/Kconfig.ubsan:5-13`）下可单独选择检查子项，代码体积与速度开销显著，一般只在 fuzzing/CI 内核开启。
- **证据**：`lib/Kconfig.ubsan:5-20`，`lib/ubsan.c:219,267-471`。

### 16.8 FORTIFY_SOURCE：libc 风格函数的缓冲区边界

- **守护的不变式**：`strcpy`/`memcpy`/`strncat` 等函数的目的缓冲区大小不得小于实际写入/读取的大小，依赖编译期可推导的对象大小（`__builtin_object_size`）。
- **声明方式**：`include/linux/fortify-string.h` 里对标准字符串函数做内联包装，编译期能确定大小时在写入前插入边界检查，运行时越界才落到 `fortify_panic`。
- **违例表现**：`__fortify_report()` 先 `WARN(1, "%s: detected buffer overflow: %zu byte %s of buffer size %zu\n", ...)`（`lib/string_helpers.c:1036-1038`），`__fortify_panic()` 紧接着调用 `BUG()`（`lib/string_helpers.c:1041-1046`）——这是这份清单里少数"报告后直接终止"的检查器。
- **开关与开销**：编译期检查几乎零运行时开销，只有确实越界的路径才会走到 panic；具体 Kconfig 项未在本次读取范围内确认准确名字和位置（`FORTIFY_SOURCE` 字样仅见于注释/宏名，未在 `lib/Kconfig.debug` 中单独核实其 help 文本），这点记为未完全确认。
- **证据**：`include/linux/fortify-string.h:17-59`，`lib/string_helpers.c:1035-1046`。

### 16.9 DEBUG_LIST / LIST_HARDENED：链表完整性

- **守护的不变式**：双向链表 `prev`/`next` 指针必须相互一致（`next->prev == prev`、`prev->next == next`），防止在已被破坏（包括被攻击者篡改）的链表上继续 add/del 造成任意写。
- **声明方式**：不需要调用方注解，`list_add`/`list_del` 内部自动在慢路径调用 `__list_add_valid_or_report`/`__list_del_entry_valid_or_report`。
- **违例表现**：`CHECK_DATA_CORRUPTION()`（`include/linux/bug.h:95`）宏内部报告并返回 bool 供调用方决定是否继续执行该次 add/del；`lib/list_debug.c:16-54` 中列出四种 `list_add` 损坏模式（prev/next 为 NULL、`next->prev != prev`、`prev->next != next`、重复添加）与三种 `list_del` 损坏模式（含 `LIST_POISON1/2` 检测——即检测在已 del 的节点上再次 del）。
- **开关与开销**：`CONFIG_DEBUG_LIST`（`lib/Kconfig.debug:1801-1813`）select `LIST_HARDENED`（低开销独立选项，只做基础校验）；`DEBUG_LIST` 做更完整但更慢的检查。
- **证据**：`lib/list_debug.c:16-60`，`lib/Kconfig.debug:1801-1813`。

### 16.10 dma-debug：DMA 映射/解映射配对

- **守护的不变式**：每次 `dma_map_*` 必须恰好对应一次方向一致的 `dma_unmap_*`；不能对同一内存区域重复映射，不能解映射未映射过的区域或提前释放仍被映射的内存。
- **声明方式**：`CONFIG_DMA_API_DEBUG` 开启后在 map/unmap 调用路径自动维护一张哈希表记录"in-flight"的映射条目，驱动代码不需要任何额外注解。
- **违例表现**：Kconfig 帮助文本直接写明目标是"检测常见驱动 bug，比如 DMA 映射重复释放或释放从未分配过的映射"（`kernel/dma/Kconfig:247-250`），报告以 WARN 级别打印，不终止运行。
- **开关与开销**：`CONFIG_DMA_API_DEBUG` select `NEED_DMA_MAP_STATE`，帮助文本明确"this option causes a performance degradation"。
- **证据**：`kernel/dma/Kconfig:243-255`（本次未深入 `kernel/dma/debug.c` 内部实现细节，仅核实 Kconfig 层描述，记为部分确认）。

### 16.11 `PROVE_RCU`：RCU 读临界区约束

- **守护的不变式**：RCU 读临界区（`rcu_read_lock()`/`rcu_read_unlock()` 之间）内不得睡眠；RCU-protected 指针的解引用必须发生在合法的保护范围内（持有对应的锁，或在读临界区中）。
- **声明方式**：`rcu_sleep_check()`（`include/linux/rcupdate.h:397-403`）在 `__might_resched()` 路径中被自动调用，检查 `lock_is_held(&rcu_bh_lock_map)`/`rcu_sched_lock_map` 等伪锁；此外提供 `RCU_LOCKDEP_WARN(c, s)`（`include/linux/rcupdate.h:367-377`）宏，供 `rcu_dereference_check()` 之类的 API 由贡献者显式写出期望条件 `c` 和说明 `s`。
- **违例表现**：复用 lockdep 的 WARN 机制打印 `s` 给出的说明文字，不终止。
- **开关与开销**：`config PROVE_RCU` 定义为 `def_bool PROVE_LOCKING`（`kernel/rcu/Kconfig.debug:8-9`），即完全跟随 lockdep 开关；`PROVE_RCU_LIST`（`kernel/rcu/Kconfig.debug:11-19`）是更细粒度、默认关闭的子选项，帮助文本写明"为防止误报，默认关闭，直到所有 list RCU 用户都迁移完毕才能去掉这个选项"——说明这是一个渐进式推广中的检查。
- **证据**：`kernel/rcu/Kconfig.debug:8-19`，`include/linux/rcupdate.h:367-403`。

### 16.12 WARN / BUG 系列的使用规约

- **守护的不变式**：这不是检测某个具体 bug，而是对所有其它检查器共用的报告机制定下使用边界——BUG() 只用于"确实无路可走"的损坏场景，WARN 用于"内核内部状态不一致但还能继续运行"的场景；两者都不得用来处理外部输入错误（系统调用参数、网络/设备数据）或瞬态错误（ENOMEM/EAGAIN），后者应该用 `pr_err`+`dump_stack()`。
- **声明方式**：纯文档/注释约定（头文件注释块），不是机器强制的规则，但 checkpatch（Zone 15 范围）会对误用做静态检查。
- **违例表现**：`BUG()`（`include/asm-generic/bug.h:73-77`）打印位置信息、`barrier_before_unreachable()`、然后 `panic("BUG!")`——直接终止系统；`WARN_ON`/`WARN`/`WARN_ONCE`（`include/asm-generic/bug.h:109-184`）打印调用栈和污点标记（`TAINT_WARN`）后返回条件布尔值，继续执行。
- **证据**：`include/asm-generic/bug.h:61-99`（两段规约注释），`include/asm-generic/bug.h:73-82`（BUG 实现），`:109-184`（WARN_ON/WARN/WARN_ONCE 实现）。

## 故意放大错误的调试选项

- **`DEBUG_KOBJECT_RELEASE`**：Kconfig 帮助原文（`lib/Kconfig.debug:1777-1792`）——
  > "kobjects are reference counted objects. This means that their last reference count put is not predictable, and the kobject can live on past the point at which a driver decides to drop its initial reference to the kobject gained on allocation. ... However, some buggy drivers assume that after such an operation, the memory backing the kobject can be immediately freed. This goes completely against the principles of a refcounted object. If you say Y here, the kernel will delay the release of kobjects..."

  实现：`kobject_release()`（`lib/kobject.c:708-720`）在开启此选项时不立即调用 `kobject_cleanup()`，而是 `schedule_delayed_work()` 延迟 `HZ + HZ * get_random_u32_below(4)`（1~4 秒的随机延迟，`lib/kobject.c:712-714`），把"驱动在 put 之后立刻访问已释放内存"这种本来概率性出现的 UAF 变成几乎必现（因为延迟期间内存明显还活着，若没崩溃说明代码本来就没有假设立即释放；但延迟之后真正释放时如果驱动仍留有指针去访问，就会被 KASAN/debugobjects 等其它检测器在确定的较晚时间点捕获到）。
- **`DEBUG_TEST_DRIVER_REMOVE`**：Kconfig 帮助原文（`drivers/base/Kconfig:152-161`）——
  > "Say Y here if you want the Driver core to test driver remove functions by calling probe, remove, probe. This tests the remove path without having to unbind the driver or unload the driver module. This option is expected to find errors and may render your system unusable."

  实现：`really_probe()`（`drivers/base/dd.c:667-669`）读 `test_remove = IS_ENABLED(CONFIG_DEBUG_TEST_DRIVER_REMOVE) && !drv->suppress_bind_attrs`；probe 成功后若 `test_remove` 为真（`drivers/base/dd.c:754-763`），立刻调用 `device_remove()`/`driver_sysfs_remove()`/`dma_cleanup`/`device_unbind_cleanup()`，然后 `goto re_probe`——把"probe 后立刻 remove 再 probe"这条本来只在模块卸载/系统休眠时才走的罕见路径变成每次 probe 都必然触发一次，逼出 probe/remove 配对错误（典型是 remove 没有清理 probe 分配的资源、或 remove 之后 probe 残留脏状态）。
- **随机化/毒化类选项**：
  - `SLAB_FREELIST_RANDOM`（`mm/Kconfig:203-209`）："Randomizes the freelist order used on creating new pages... reduces the predictability of the kernel slab allocator against heap overflows."
  - `SLAB_FREELIST_HARDENED`（`mm/Kconfig:211-218`）："Many kernel heap attacks try to target slab cache metadata... hardens the kernel slab allocator against common freelist exploit methods."
  - `RANDOM_KMALLOC_CACHES`（`mm/Kconfig:250-265`）：为同一 kmalloc 大小创建 16 份独立 cache 副本，按调用点随机选一个，让"跨子系统的同大小对象恰好落在同一块内存"这种利用条件变得不可预测。
  - `SHUFFLE_PAGE_ALLOCATOR`（`mm/Kconfig:269-282`）：页分配器随机化，默认随 `SLAB_FREELIST_RANDOM && ACPI_NUMA` 开启。
  - `PAGE_POISONING`（`mm/Kconfig.debug:147-161`）："Fill the pages with poison patterns after free_pages() and verify the patterns before alloc_pages."——释放后立刻写入已知模式，再分配时校验，把"读已释放内存却看起来像合法数据"的 UAF 变成"读到明显的毒化图案"。
  - `DEBUG_PAGEALLOC`（`mm/Kconfig.debug:11-26`）：free 之后直接从内核线性映射里 unmap 掉对应页，UAF 访问会直接缺页崩溃而不是悄悄读到脏数据——是毒化类选项里最激进的一种（变概率性损坏为确定性崩溃）。

## 故障注入

- `DECLARE_FAULT_ATTR(name)`（`include/linux/fault-inject.h:53`）声明一个 `struct fault_attr`（`include/linux/fault-inject.h:25`，含 probability/interval/times/space/task_filter 等参数），通常配合 `fault_create_debugfs_attr()` 暴露到 debugfs 供用户态配置触发概率/次数。
- `should_fail(attr, size)`/`should_fail_ex(attr, size, flags)`（`lib/fault-inject.c:124-186`）是核心判定函数：先检查 per-task 的 `fail_nth`（可以精确指定"第 N 次调用必须失败"，便于可重复复现），再按 `probability`/`interval`/`times`/`task_filter`/`space` 逐层过滤，命中时 `fail_dump()` 打印一次调用栈（除非传 `FAULT_NOWARN`），返回 `true` 让调用方走真实的错误处理分支（`lib/fault-inject.c:124-180`）。
- 典型调用点：`should_failslab()` 在 `mm/slub.c:4491`（`kmem_cache_alloc` 路径）系统性地让 slab 分配在配置的条件下返回 NULL，逼迫所有调用 `kmalloc`/`kmem_cache_alloc` 的代码都要经过其错误处理分支的测试（这是对"每个分配都要检查返回值并正确处理失败"这条不变式的运行时强制）。
- `ALLOW_ERROR_INJECTION(func, ERRNO|TRUE|NULL)` 宏标注哪些函数的返回值允许被 BPF `bpf_override_return`/kprobe 工具覆盖，是比 `should_fail` 更细粒度、面向特定函数的错误注入授权列表；本次 `rg` 命中包括 `net/core/page_pool.c:671`、`drivers/gpu/drm/i915/i915_pci.c:1016` 等多个子系统。
- Kconfig 子项（`lib/Kconfig.debug:2085-2196`）：`FAULT_INJECTION`（总开关）→ `FAILSLAB`/`FAIL_PAGE_ALLOC`/`FAULT_INJECTION_USERCOPY`/`FAIL_MAKE_REQUEST`/`FAIL_IO_TIMEOUT`/`FAIL_FUNCTION`（依赖 `FUNCTION_ERROR_INJECTION`）/`FAIL_MMC_REQUEST`/`FAULT_INJECTION_CONFIGFS`/`FAULT_INJECTION_STACKTRACE_FILTER`，各自只覆盖一个分配/IO 子路径，体现"故障注入点"是逐个子系统显式埋点，而不是框架自动覆盖所有错误路径。
- **证据**：`include/linux/fault-inject.h:25,53-56`，`lib/fault-inject.c:124-186`，`mm/slub.c:4491`，`lib/Kconfig.debug:2085-2196`，`ALLOW_ERROR_INJECTION` 命中示例 `net/core/page_pool.c:671`。

## KUnit 的形状

- **suite**：`struct kunit_suite`，字段包括 `name`、`init`（每个 case 前跑一次）、`exit`（每个 case 后跑一次）、`suite_init`（整个 suite 前跑一次）、`suite_exit`（整个 suite 后跑一次）、`test_cases`（`struct kunit_case` 数组）。
- **case**：`struct kunit_case`（`include/kunit/test.h:128`），由 `KUNIT_CASE(test_name)` 宏（`include/kunit/test.h:164`）从一个 `void (*)(struct kunit *)` 函数生成；数组以 `{}` 哨兵结尾。
- **参数化 case**：`KUNIT_CASE_PARAM(test_name, gen_params)`（`include/kunit/test.h:208`）、`KUNIT_CASE_PARAM_WITH_INIT(test_name, gen_params, init, exit)`（`include/kunit/test.h:245`）——同一个测试函数对一组参数各跑一次。
- **init/exit**：per-case 的 `init`/`exit`（如 `example_test_init`/`example_test_exit`，`lib/kunit/kunit-example-test.c:37-51`）与 per-suite 的 `suite_init`/`suite_exit`（`lib/kunit/kunit-example-test.c:58-72`）是两层独立的生命周期钩子。
- **断言宏族（EXPECT 与 ASSERT 的区别）**：两者语法几乎一致（`KUNIT_EXPECT_EQ`/`KUNIT_ASSERT_EQ` 等），区别在于失败后是否继续——`KUNIT_ASSERT_*` 失败时"causes the test case to [abort]"（`include/kunit/test.h:1367` 注释），而 `KUNIT_EXPECT_*` 只记录失败并继续执行后续代码，便于一次运行暴露多个问题点；`KUNIT_ASSERT_TRUE_MSG`（`include/kunit/test.h:1375-1382`）内部走 `KUNIT_ASSERTION` 分支（`include/kunit/test.h:742`）。
- **资源管理**：`lib/kunit/resource.c` 提供 `kunit_alloc_resource`/`kunit_kmalloc` 等，case 结束时自动释放，避免每个测试手写 cleanup。
- **static stub**：`KUNIT_STATIC_STUB_REDIRECT(real_fn_name, args...)`（`include/kunit/static_stub.h:59`）让被测函数在非测试构建下是空操作宏（`include/kunit/static_stub.h:14`），测试构建下检查是否通过 `kunit_activate_static_stub(test, real_func, replacement_func)` 注册了替换函数，用于在不引入虚函数表开销的前提下实现"测试时替身，生产时原样"。
- **`VISIBLE_IF_KUNIT`/`EXPORT_SYMBOL_IF_KUNIT`**（`include/kunit/visibility.h:15-30`）：非 KUnit 构建下 `VISIBLE_IF_KUNIT` 展开为 `static`（符号完全私有），KUnit 构建下展开为空（符号可见）并用 `EXPORT_SYMBOL_IF_KUNIT` 导出到专门的 `"EXPORTED_FOR_KUNIT_TESTING"` 命名空间——这是"生产代码不暴露内部函数，但测试代码可以直接调用"的标准做法。
- **最小真实测试文件**（`lib/kunit/kunit-example-test.c`，形状决定的行已标注）：
  ```c
  static void example_simple_test(struct kunit *test)
  {
      KUNIT_EXPECT_EQ(test, 1 + 1, 2);          // 槽位：断言
  }
  static int example_test_init(struct kunit *test) { ... return 0; }   // 槽位：per-case init
  static void example_test_exit(struct kunit *test) { ... }            // 槽位：per-case exit
  static struct kunit_case example_test_cases[] = {
      KUNIT_CASE(example_simple_test),          // 槽位：case 注册（骨架宏）
      {}                                          // 骨架：哨兵
  };
  static struct kunit_suite example_test_suite = { // 骨架：struct 本身由 core 定义
      .name = "example",
      .init = example_test_init,
      .exit = example_test_exit,
      .test_cases = example_test_cases,
  };
  kunit_test_suites(&example_test_suite);         // 骨架：注册宏，core 负责发现与调度
  ```
  （行号见 `lib/kunit/kunit-example-test.c:22-31,37-51,108-120` 附近及文件尾 `kunit_test_suites(&example_test_suite)` 调用处。）
- **全树统计**（`rg` 命令与结果）：
  - `rg -o "KUNIT_CASE" --type c . | wc -l` → **2519**（出现次数，含宏定义本身与变体如 `KUNIT_CASE_PARAM`）；`rg -c "KUNIT_CASE" --type c . | wc -l` → **260**（含该模式的文件数）。
  - `rg -o 'kunit_test_suite\(' --type c . | wc -l` → **177**（调用次数，注意还有 `kunit_test_suites`/`kunit_test_init_section_suites` 等变体未单独计入）；`rg -c 'kunit_test_suite\(' --type c . | wc -l` → **162**（文件数）。
  - 抽查：`lib/kunit/kunit-example-test.c` 命中 `KUNIT_CASE`/`kunit_test_suites` 均为真实用法；`mm/kfence/kfence_test.c`、`drivers/base/regmap/regmap-kunit.c` 命中同样为真实测试定义，未发现明显误匹配（如注释引用）。

## kselftest harness 的形状

- **`TEST(test_name)`**（`tools/testing/selftests/kselftest_harness.h:162`）：`#define TEST(test_name) __TEST_IMPL(test_name, -1)`，生成一个独立子进程里运行的测试函数，不依赖 fixture。
- **`FIXTURE(fixture_name)`**（`:237`）：声明一个结构体，字段是该 fixture 下所有 `TEST_F` 共享的状态。
- **`FIXTURE_SETUP(fixture_name)`**（`:267`）/**`FIXTURE_TEARDOWN(fixture_name)`**（`:290`，另有 `FIXTURE_TEARDOWN_PARENT`，`:312`）：每个 `TEST_F` 前后自动调用。
- **`FIXTURE_VARIANT(fixture_name)`**（`:340`）+ `FIXTURE_VARIANT_ADD`（`:360`）：同一 fixture 下跑多组参数变体（类似 KUnit 的参数化 case，但这里是编译期声明一组变体结构体）。
- **`TEST_F(fixture_name, test_name)`**（`:397`）：把 test 和 fixture 绑定，框架自动跑 setup→test→teardown。
- **`EXPECT_*`/`ASSERT_*`**（`:521-746`，`EQ/NE/LT/LE/GT/GE/NULL/TRUE/FALSE/STREQ/STRNE`各一对）：与 KUnit 同构——`ASSERT_*` 失败后中止当前测试（跳到 teardown），`EXPECT_*` 失败只记录继续执行。
- **KTAP 输出**：`ksft_print_header()`（`tools/testing/selftests/kselftest_harness.h:1287` 调用点）驱动输出遵循 TAP/KTAP 协议（`# Subtest:`、`ok`/`not ok` 行），供外部 CI 统一解析各语言/框架的测试结果。
- **全树统计**：`find tools/testing/selftests -maxdepth 1 -type d | wc -l` → **162** 个子目录（即约 161 个测试子系统分类）；`grep -rl "kselftest_harness.h" tools/testing/selftests/ | wc -l` → **155** 个文件直接 include 了这个 harness 头（selftests 总体规模远大于此，因为很多测试是纯脚本或裸 C 程序不使用这个 harness）。

## 二进制与链接层检查（objtool、modpost）

- **objtool**：对编译产物的控制流图做静态验证（归类在"二进制层"是因为它分析的是汇编/目标文件而非源码 AST）。本次读取 `tools/objtool/check.c` 确认其检查范围包括：
  - 函数的 `noreturn` 属性是否与实际控制流一致（`is_rust_noreturn`/`global_noreturns` 列表，`tools/objtool/check.c:184-253`，含对 Rust 符号的特殊处理）；
  - retpoline 站点的收集与 `.retpoline_sites` section 生成，用于保证间接调用都被正确的 retpoline 缓解覆盖（`tools/objtool/check.c:757-782`）；
  - AC（alignment check / `eflags.AC`）标志位的使用范围有白名单限制，"only contains compiler instrumentation ABI and a few functions used to implement *_to/from_user() functions"（`tools/objtool/check.c:1119-1123` 注释）；
  - ORC unwind 表生成（见 `tools/objtool/orc_gen.c`，未深入读取其内部实现，只确认文件存在于工具链中）。
  - 测试与被测绑定方面：objtool 是 kbuild 构建的一部分，对每个目标文件强制跑一遍，不依赖源码里的任何注解，偏离（如缺失 retpoline、noreturn 函数却有 fallthrough）直接在构建时报错/警告，不是运行时检查。
- **modpost**（`scripts/mod/modpost.c`）：模块构建最后阶段的链接期检查，本次确认到的规则点：
  - `MODULE_LICENSE()`/GPL 兼容性检查（`:206` 附近注释：默认假定 `mod->is_gpl_compatible = true`，除非 `MODULE_LICENSE()` 指明非 GPL 兼容）；
  - 符号命名空间（namespace）机制：`contains_namespace`/`add_namespace`（`:288-313`）检查模块使用的符号是否在其声明的 `MODULE_IMPORT_NS()` 命名空间列表内，否则报 "missing namespace" 警告；
  - 未定义符号检查（"undefined symbol" 注释，`:633`）；
  - section mismatch 检查（`:741` 附近"sections that we do not want to do full section mismatch check on"，用于捕获 `__init`/`__exit` 代码被非 `__init` 代码引用这类生命周期违规——这是本分区范围内"对象生命周期"不变式在链接层的又一道防线）。
- **证据**：`tools/objtool/check.c:184-253,757-782,1119-1123`，`scripts/mod/modpost.c:197-313,633,741`。

## 实现者必须通过的一致性测试

- **crypto 子系统自测**：任何新注册的 crypto 算法在被实际使用前必须先通过内建自测（known-answer test）。`crypto_alg_lookup()`（`crypto/api.c:251-265`）在查找算法时会额外加上 `CRYPTO_ALG_TESTED` 位的 mask/type 要求；`crypto_mod_get()` 前的判定链（`crypto/api.c:236-238`）明确写着：若该算法是 `crypto_is_test_larval()` 且 `!(alg->cra_flags & CRYPTO_ALG_TESTED)`，直接返回 `-EAGAIN`，即未测试通过的算法实例对调用方不可见。真正跑测试的是 `cryptomgr_test()`（`crypto/algboss.c:173-183`），它在独立 kthread 里调用 `alg_test(param->driver, param->alg, type, CRYPTO_ALG_TESTED)`，测试通过后才调用 `crypto_alg_tested()` 翻转该标志位，让算法对外可用。这是一个典型的"实现了某接口（crypto_alg）就必须先过自带测试套件（testmgr）才能被框架接纳"的强制机制。
- **`DEBUG_TEST_DRIVER_REMOVE`**：见上文"故意放大错误的调试选项"一节——严格说这不是"实现接口必须通过测试"，而是"驱动核心框架主动对每个 probe 成功的驱动重放一次 remove/probe"，相当于隐式地把 probe/remove 配对正确性纳入每次驱动加载的强制检验范围。
- **regmap 的 KUnit**：确认存在 `drivers/base/regmap/regmap-kunit.c`（文件存在性已核实，未深入读取其测试内容），这是"子系统自带一致性检查器"的实例，用于验证 regmap 核心逻辑（cache、range 检查等）而非验证某个具体驱动的 regmap 用法——与 crypto testmgr 的"强制所有实现者过测试"不同，这里更像是 core 自身的回归测试，没有发现"每个新 regmap_config 实例必须先过 KUnit 才能注册"这样的强制路径，记为未完全确认。
- **证据**：`crypto/api.c:236-265`，`crypto/algboss.c:173-183`，`drivers/base/regmap/regmap-kunit.c`（文件存在性）。

## 对 harness 设计的启示（不超过 10 条）

1. **骨架可以不要求贡献者写注解，靠运行时自动推导不变式**：lockdep 的锁序图、`might_sleep` 的上下文判断都不需要贡献者声明规则，只需要贡献者正确使用骨架提供的原语（加锁宏、睡眠函数），违例由 core 在运行时自动发现（`kernel/locking/lockdep.c:1961-1973`，`kernel/sched/core.c:8842-8890`）。这意味着 harness 可以设计成"用对了 API 就自动获得检查"，而不必强制要求每个业务槽位都手写断言。
2. **也可以要求贡献者显式注册一份"描述符"来声明不变式**：debugobjects 的 `struct debug_obj_descr`（`include/linux/debugobjects.h:59-67`）是反例——它需要贡献者把"合法状态转换"和"修复回调"写成一张表交给 core。这对应业务里"状态机"形状的强制版：注册一张状态转换表，由引擎在运行时校验，而不是让业务代码自己 if/else 判断状态。
3. **违例的默认姿态是"报告并继续"，不是"终止"**：WARN 系列、lockdep、might_sleep、debugobjects、refcount 的多数路径都选择打印诊断信息、打污点标记（TAINT_WARN）、必要时"饱和锁死"或"修复"后继续运行，只有少数（BUG、FORTIFY 越界、UBSAN_TRAP）才真正终止（`include/asm-generic/bug.h:61-99`）。harness 的验收层也该分级：大多数违规应该是"记录+继续+拒绝通过"，只有不可恢复的损坏才整体中断。
4. **"修复后继续"比单纯报错更利于暴露更多问题**：`debug_object_fixup()`（`lib/debugobjects.c:641-650`）调用方提供的 fixup 回调把对象拉回合法状态，使得单次运行能暴露尽可能多的后续错误，而不是第一处违规就终止整条测试/运行路径。这提示 harness 的校验器也应该支持"修复并继续"模式，用于批量生成反馈而不是一次只报一个错。
5. **故意放大错误发生概率是比被动等待复现更有效的验收手段**：`DEBUG_TEST_DRIVER_REMOVE`（probe 后立刻 remove 再 probe，`drivers/base/dd.c:754-763`）、`DEBUG_KOBJECT_RELEASE`（随机延迟 release，`lib/kobject.c:708-720`）、各类 poison/randomize 选项，都是把低概率的生命周期/顺序错误转成高概率甚至必现。AI agent harness 可以类比：对每个新生成的骨架实现，自动插入"立刻重复执行一次清理路径"之类的放大测试。
6. **故障注入把"错误处理分支是否存在/正确"变成可系统性验证的东西**：`should_fail()`/`ALLOW_ERROR_INJECTION`（`lib/fault-inject.c:124-180`，`mm/slub.c:4491`）让每一次分配/IO 都能按概率强制走失败路径，`fail_nth` 还支持精确复现第 N 次调用失败。Harness 校验层如果要求"每个资源分配都必须正确处理失败"，故障注入是比代码审查更强的强制手段。
7. **EXPECT/ASSERT 的区分是测试框架的通用形状，KUnit 和 kselftest 完全同构**：两边都用"EXPECT 记录失败但继续、ASSERT 失败立即中止当前测试单元"这套语义（`include/kunit/test.h:1367` 注释 vs `tools/testing/selftests/kselftest_harness.h:521-746`）。业务 harness 的断言宏族可以直接照搬这套二分，而不必自创新概念。
8. **"接口实现者必须先过内建测试才能被框架接纳"是一种强约束的注册门禁**：crypto 的 `CRYPTO_ALG_TESTED` 位（`crypto/api.c:236-265`，`crypto/algboss.c:173-183`）是本分区里最接近"实现某接口就必须通过某套测试"这一问法的实例——新算法注册后立刻被丢进测试线程跑已知答案测试，测试不通过该实例对所有查找请求不可见。业务系统的插件式扩展点（比如风控规则、支付渠道适配器）可以照搬这个模式：注册时置为"未验证"，自测通过后 core 才翻转标志位使其可被调度到。
9. **`VISIBLE_IF_KUNIT`/`EXPORT_SYMBOL_IF_KUNIT` 提供了"生产不可见、测试可见"的受控可见性机制**（`include/kunit/visibility.h:15-30`），对应业务 harness 里"内部实现细节不应该被业务代码直接调用，但测试代码需要白盒访问"的需求——可以提供一套专门的、有命名空间隔离的测试专用导出机制，而不是放开所有访问权限。
10. **静态手段（Zone 15：类型/sparse/checkpatch）与动态手段（本 Zone）形成互补闭环**：FORTIFY_SOURCE 先靠编译期 `__builtin_object_size` 推导，推导不出或确定越界时才落到运行时 `fortify_panic`（`include/linux/fortify-string.h:17-59`）；objtool/modpost 在链接期做控制流与符号规则检查，和运行时的 lockdep/KASAN 等互不重叠却覆盖了"编译通过但运行时仍可能违规"的缝隙。Harness 设计也应该让"结构合法性"尽量在生成/构建期拦截，只把真正依赖运行时状态的不变式留给动态验证器。

## 本分区特别问题的回答

见上文各节（A-G 分别对应"各验证器详述"、"故意放大错误的调试选项"、"故障注入"、"KUnit 的形状"、"kselftest harness 的形状"、"二进制与链接层检查"、"实现者必须通过的一致性测试"）。

本分区没有独立的「种子假设核对」与「种子之外的发现」两节——任务书直接给出了范围文件列表而非形状种子假设，故本文件按任务书给定的 A-G 问题结构组织，不额外套用 README 第 4 节模板。
