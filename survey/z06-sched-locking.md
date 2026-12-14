# Zone 06：调度器、锁、RCU、等待（并发相关的形状）

> 范围：`kernel/sched/`、`kernel/locking/`、`kernel/rcu/`、`kernel/futex/`、`include/linux/{wait,completion,rcupdate,rculist,srcu,seqlock,mutex,spinlock,lockdep,percpu-refcount,lockref,local_lock,cleanup}.h`、`lib/percpu-refcount.c`、`lib/lockref.c`、`Documentation/{locking,RCU,scheduler}`
> 实际读过的核心文件（均为片段阅读）：`kernel/sched/sched.h`（sched_class、DEFINE_SCHED_CLASS、for_each_class、rq 锁守卫）、`include/asm-generic/vmlinux.lds.h`（SCHED_DATA）、`kernel/sched/core.c`（__pick_next_task、sched_init 的 BUG_ON）、`kernel/sched/ext.c`、`ext_internal.h`、`kernel/sched/completion.c`、`include/linux/completion.h`、`include/linux/wait.h`、`kernel/sched/wait.c`、`include/linux/rcupdate.h`、`include/linux/cleanup.h`、`include/linux/compiler-context-analysis.h`、`include/linux/seqlock{,_types}.h`、`kernel/locking/mutex.c`、`include/linux/lockdep.h`、`include/linux/percpu-refcount.h`、`lib/percpu-refcount.c`、`include/linux/percpu-rwsem.h`、`kernel/cpu.c`、`kernel/futex/waitwake.c`、`kernel/sched/topology.c`、`include/linux/sched/topology.h`、`kernel/sched/psi.c`、`lib/lockref.c`、`Documentation/RCU/checklist.rst`（全文）、`Documentation/dev-tools/context-analysis.rst`、`scripts/Makefile.lib`、`lib/Kconfig.debug`、`Documentation/scheduler/sched-ext.rst`
> 说明：本分区的形状大多是「写法规则」型（贡献者没有独立的 ops 表，而是遵循固定的宏与配对规则），槽位通常是「条件表达式」「锁表达式」「回调函数」。计数用 `rg -l --glob '*.c'` 统计的是含命中的文件数，不是命中行数（已在各条标明）。

## 概览表

| # | 形状实例 | 一句话本质 | 最强证据 | 复现计数 | 置信度 |
|---|---|---|---|---|---|
| 06.1 | 链接期优先级链（Linker-ordered class chain） | 实现者只填一张 `sched_class` 方法表并用宏放进具名 section，优先级由链接脚本的 section 排列顺序决定，core 只做迭代 | `kernel/sched/sched.h:2709`、`include/asm-generic/vmlinux.lds.h:153-162` | 6 个 `DEFINE_SCHED_CLASS`（stop/dl/rt/fair/ext/idle） | 中（粒度偏内核专用，但「声明顺序即优先级」可迁移） |
| 06.2 | 条件等待（Wait-on-condition） | 睡眠者只写「条件表达式」，宏族持有 prepare→检查→schedule→finish 的固定顺序 | `include/linux/wait.h:302-327`、`kernel/sched/wait.c:289` | 31 个 `#define wait_event*`；1100 个文件使用 | 高 |
| 06.3 | 一次性完成信号（Completion） | 一个 `done` 计数加一个等待队列，把「等某件事做完」封装成配对 API | `include/linux/completion.h:26`、`kernel/sched/completion.c:50` | `\bcomplete\(` 1315 文件（含误匹配风险，见下） | 高 |
| 06.4 | RCU 发布-订阅-回收（RCU publish / subscribe / reclaim） | 读者无锁读，写者先换指针发布，再经宽限期回收；指针类型带 `__rcu`，写侧必须声明所持的锁 | `include/linux/rcupdate.h:519-523,570,592`、`Documentation/RCU/checklist.rst` | `rcu_assign_pointer` 489 文件，`__rcu` 552 文件，`kfree_rcu` 374 文件 | 高 |
| 06.5 | 编译器上下文分析（锁即类型属性） | 用 `context_lock_struct` 把锁类型声明为 Clang capability，`__guarded_by`、`__must_hold` 把「访问某字段须持某锁」声明成类型属性，编译期报警 | `include/linux/compiler-context-analysis.h:56,98,269`、`scripts/Makefile.lib:110-115` | 7.0 新增，按目录 opt-in，约 9 处启用（见特别问题） | 高（机制）/中（覆盖面小） |
| 06.6 | 守卫式加锁（Scope guard） | 锁的获取与释放绑定到作用域，调用方不再写成对的 lock/unlock | `include/linux/cleanup.h:396,418,446`、`include/linux/mutex.h:253-256` | `\bguard\(` 1282 文件，`scoped_guard\(` 594 文件，`DEFINE_GUARD` 31，`DEFINE_LOCK_GUARD_1` 17 | 高 |
| 06.7 | seqcount 读重试（Seqlock read-retry） | 写者包在锁里改序号，读者拷贝数据后校验序号，不一致就重试；锁关联编进类型 | `include/linux/seqlock_types.h:62-71`、`include/linux/seqlock.h:184-194` | `read_seqbegin` 48 文件，`read_seqcount_begin` 42 文件，带锁类型 25 文件 | 高 |
| 06.8 | 先拿引用，拿不到视为不存在（Try-get under lookup） | 查找到对象后只能 `*_inc_not_zero`，失败就当没找到；配合 RCU 保证对象内存暂时有效 | `include/linux/refcount.h:315-335`、`lib/lockref.c:61` | `refcount_inc_not_zero` 184 文件，`kref_get_unless_zero` 124 文件 | 高 |
| 06.9 | 一刀切停止接收再排空（percpu_ref kill-drain） | 引用计数分「活」「死」两个阶段：kill 之后 tryget 必然失败，已持有者自然排空，release 回调只触发一次 | `include/linux/percpu-refcount.h:292-312`、`lib/percpu-refcount.c:383-398` | `percpu_ref_init` 28 文件，`percpu_ref_kill` 26，`tryget_live` 18，`resurrect` 9 | 高 |
| 06.10 | 读多写极少的全局开关（percpu-rwsem / cpus_read_lock） | 读侧只做 per-CPU 计数，写侧通过宽限期把读者全部切到慢路径 | `include/linux/percpu-rwsem.h:13-18,141-146`、`kernel/cpu.c:484-513` | `cpus_read_lock` 111 文件，`percpu_down_read` 10 文件 | 中（形状清楚，业务迁移是「配置发布」） |
| 06.11 | 值校验后才睡眠（Futex 契约：用户态快路径 + 内核仲裁） | 用户态原子操作处理无竞争，只有竞争才 syscall；内核在锁住哈希桶后才比对用户值，保证不丢唤醒 | `kernel/futex/waitwake.c:598-646`、`include/uapi/linux/futex.h:159-172` | 内核侧仅 `kernel/futex/` 一处 | 低-中（只有一个子系统，但协议可迁移） |
| 06.12 | 失败自动回退的可插拔策略（BPF 调度器 + 看门狗） | 策略以 struct_ops 表注入，core 持有看门狗和全局回退，任一错误都退回内置策略 | `kernel/sched/ext_internal.h:272`、`kernel/sched/ext.c:2813-2816,4358-4372`、`Documentation/scheduler/sched-ext.rst:63-65` | 仅 sched_ext 一处；但 BPF struct_ops 是通用机制 | 中（需 Zone 其它分区佐证复现） |
| 06.13 | 声明式层级表（Topology level table） | 层级用一张表声明（mask 函数、flags 函数、名字），core 据表构建调度域，架构代码只提供替换表 | `include/linux/sched/topology.h:179-192`、`kernel/sched/topology.c:1789-1810` | 默认表 + 3 个架构替换（x86/s390/powerpc） | 中 |
| 06.14 | 压力度量加阈值触发器（PSI trigger） | 度量与触发分离：core 持续累计状态时间，用户用「阈值 + 窗口」字符串注册触发器，到点 poll 唤醒 | `kernel/sched/psi.c:463-520,1295-1329`、`include/linux/psi_types.h:122-127` | 仅 `psi.c` 和 `cgroup.c` 接入 | 低-中 |

## 形状实例

### 06.1 链接期优先级链（Linker-ordered class chain）

- **本质**：优先级不写在任何数组或数字里，而是写在链接脚本里 section 的排列顺序里；实现者只用宏声明一个对象。
- **内核里解决的问题**：调度类之间有严格的先后优先级（stop > dl > rt > fair > ext > idle），要让「选下一个任务」只是顺序遍历，并让新增一个类不需要改遍历代码。
- **骨架**：
  - `struct sched_class` 方法表：`kernel/sched/sched.h:2500`
  - `DEFINE_SCHED_CLASS(name)` 把对象放进 `__NAME_sched_class` section：`kernel/sched/sched.h:2709-2712`
  - 链接脚本 `SCHED_DATA` 排列 section：`include/asm-generic/vmlinux.lds.h:153-162`（在 `:483` 被引用）
  - 迭代宏 `for_each_class`、`for_each_active_class`、`sched_class_above(a,b) = (a)<(b)`（比较地址）：`kernel/sched/sched.h:2743-2752`
  - `__pick_next_task` 逐类问「你有没有」：`kernel/sched/core.c:5945-5963`（`for_each_active_class`）
- **槽位**：方法表成员（`enqueue_task`、`dequeue_task`、`pick_task` 或 `pick_next_task`、`put_prev_task`、`set_next_task`、`task_tick` 等）。示例，`kernel/sched/stop_task.c:99-118`：

```c
DEFINE_SCHED_CLASS(stop) = {
	.enqueue_task		= enqueue_task_stop,
	.dequeue_task		= dequeue_task_stop,
	.yield_task		= yield_task_stop,
	.wakeup_preempt		= wakeup_preempt_stop,
	.pick_task		= pick_task_stop,
	.put_prev_task		= put_prev_task_stop,
	.set_next_task          = set_next_task_stop,
	.balance		= balance_stop,
	.select_task_rq		= select_task_rq_stop,
	.set_cpus_allowed	= set_cpus_allowed_common,
	.task_tick		= task_tick_stop,
	...
};
```
- **不变式**：
  - 对象的对齐绑在实例上而不是类型上，保证布局：`kernel/sched/sched.h:2707` 注释，`:2711` `__aligned(...)`。
  - 链接脚本里的顺序即优先级，地址小者优先：`vmlinux.lds.h:148-152` 注释，`sched_class_above` 为 `<`（`sched.h:2752`）。
  - 启动时用 `BUG_ON(!sched_class_above(...))` 校验成对相邻关系：`kernel/sched/core.c:8605-8611`。
  - 遍历会跳过未启用的类（`next_active_class` 根据 `scx_switched_all()`、`scx_enabled()` 跳过 fair 或 ext）：`sched.h:2724-2735`。
- **强制手段**：链接脚本顺序（文件级，贡献者无法在自己的 .c 里改）、运行时 `BUG_ON`（启动即崩，等价于「构建期」）、类型 `struct sched_class`。没有任何编译期断言，顺序写错只会在启动时被发现。
- **典型实现者**：`kernel/sched/stop_task.c:99`、`kernel/sched/rt.c:2581`、`kernel/sched/fair.c:13951`、`kernel/sched/deadline.c:3406`、`kernel/sched/idle.c:569`、`kernel/sched/ext.c:3515`。
- **复现计数**：`rg -n "DEFINE_SCHED_CLASS" kernel/sched/*.c` 命中 6 处（定义宏本身在 `sched.h`）。只在调度器一个子系统出现，**不满足跨 3 子系统的复现性**；但「声明在具名 section，链接脚本决定顺序」这个手法在内核里还有 initcall 等级（不在本分区，未核）。
- **7.0 现状**：新增 `ext_sched_class`，位于 fair 与 idle 之间（`vmlinux.lds.h:160`）。**sched.h:2705 的注释写「*CAREFUL* they are laid out in *REVERSE* order」，与当前 `SCHED_DATA`（stop 在前、地址最低）及 `sched_class_above` 的 `<` 语义不一致，疑为过时注释**，以链接脚本和 `BUG_ON` 为准。
- **业务类比**（猜想）：规则/策略的优先级链（风控规则分层、计费策略分层、渠道路由），优先级由「注册声明的位置」而不是魔法数字决定，启动时校验相邻关系。可填「按 key 选择实现的注册表」的空白，但「顺序 = 声明位置」需要在 Java 里用枚举序数代替链接脚本。
- **与其它形状的关系**：06.12 sched_ext 是链中的一个槽位；与 Zone 其它分区的「ops 表」形状同构。
- **置信度**：中。单子系统，作为独立形状证据不足，宜作为「ops 表 + 声明序」的一个例子。

### 06.2 条件等待（Wait-on-condition）

- **本质**：睡眠方只提供「条件」，宏持有「登记 → 检查 → 睡 → 再检查 → 注销」的顺序。
- **内核里解决的问题**：丢失唤醒（lost wakeup）。条件检查与睡眠之间若有窗口，被唤醒方会永远睡下去。
- **骨架**：`___wait_event`（`include/linux/wait.h:302-327`）循环里 `prepare_to_wait_event()`（`kernel/sched/wait.c:289`）→ `if (condition) break;` → 可中断状态检查 → `cmd`（即 `schedule()` 等）→ 再次检查 → `finish_wait()`。各变体只替换 `state`、`exclusive`、`cmd`：`wait_event`（`:345`）、`wait_event_timeout`（`:417`）、`wait_event_interruptible`（`:501`）、`wait_event_killable`（`:931`）、`wait_event_lock_irq`（`:1090`）、`wait_event_cmd`（`:475`）。
- **槽位**：`condition` 表达式（宏会多次求值）；`wq_head`；变体里的 `cmd1/cmd2`。示例（`wait.h:345-351`）：

```c
#define wait_event(wq_head, condition)						\
do {										\
	might_sleep();								\
	if (condition)								\
		break;								\
	__wait_event(wq_head, condition);					\
} while (0)
```
- **不变式**：
  - 条件在加入等待队列之后检查，因此被唤醒方「先改条件再 wake_up」才安全（种子假设 3，`waitqueue_active` 注释 `wait.h:96-123` 明说：无锁检查队列非空时，需要在改条件与检查之间放 `smp_mb()`，否则「`waitqueue_active()` 的读可能被提前到 cond 的写之前」）。
  - 宏入口 `might_sleep()` 把「不得在原子上下文调用」变成运行时检查（`wait.h:347`）。
  - 条件可能被多次求值，必须无副作用（文档层面的约定；未找到机器检查）。
- **强制手段**：宏封装（唯一写法）、`might_sleep()`（CONFIG_DEBUG_ATOMIC_SLEEP 下运行时报警）、lockdep。唤醒方「先改条件」靠评审。
- **典型实现者**：任意驱动，如 `wait_event_interruptible` 的用户；此处不逐个展开。
- **复现计数**：`rg -l --glob '*.[ch]' 'wait_event[a-z_]*\('` 1100 文件；`rg -c "^#define wait_event" include/linux/wait.h` 31 个宏。抽查：宏定义行均为 `wait.h` 内真实宏。
- **7.0 现状**：新增 `wait_event_state`/`wait_event_state_exclusive`（`wait.h:974,986`，通用 state 参数）；宏族稳定。
- **业务类比**（猜想）：「等待某状态满足」的异步业务（等待支付回调、等待审批完成）。形状 = 引擎持有「登记 → 检查 → 挂起 → 复查」，业务只写谓词；对应状态机的 guard 谓词。弥补「配额与背压」的空白较弱。
- **与其它形状的关系**：06.3 completion 是它的特化；06.9 的 drain 等待也建立在它之上。
- **置信度**：高。

### 06.3 一次性完成信号（Completion）

- **本质**：`done` 计数 + 等待队列，`complete()` 与 `wait_for_completion()` 成对。
- **骨架**：`struct completion { unsigned int done; struct swait_queue_head wait; }`（`include/linux/completion.h:26-29`）；`complete()`（`kernel/sched/completion.c:50`）、`complete_all()`（`:72`）、`do_wait_for_common()`（`:86`）、`wait_for_completion()`（`:151`）、`try_wait_for_completion`（`:298`）。
- **槽位**：声明（`DECLARE_COMPLETION`/`DECLARE_COMPLETION_ONSTACK`，`completion.h:52,68`）、`init_completion`（`:84`）、`reinit_completion`（`:97`）。
- **不变式**：complete 之前完成者必须已完成工作；复用前必须 `reinit_completion`（`completion.h:91-97` 注释，细节我没有逐行核对）；`DECLARE_COMPLETION_ONSTACK` 带 lockdep map，参与死锁检测（`completion.h:31-39,61-74`）。
- **强制手段**：宏、lockdep 的 `complete_acquire/complete_release`（`completion.h:32-33`，此处是空内联钩子，默认不启用）、文档 `Documentation/scheduler/completion.rst`。
- **复现计数**：`rg -l --glob '*.c' 'wait_for_completion\('` 543 文件；`rg -l --glob '*.[ch]' '\bcomplete\('` 1315 文件，但 `\bcomplete\(` 会匹配与此 API 无关的同名函数/方法，**此数字只是上界**，未抽查具体误匹配比例；`init_completion\(` 1259 是早先含误匹配的初次统计，勿用。
- **7.0 现状**：稳定；底层从 wait queue 改为 swait（`completion.h:12,28`）。
- **业务类比**（猜想）：异步任务的「一次性完成信号」（人工审核结果回填、外部回调等待）。形状小，价值有限，更适合作为 06.2 的子案例。
- **置信度**：高（存在性），产品化价值中低。

### 06.4 RCU 发布-订阅-回收（RCU publish / subscribe / reclaim）

- **本质**：读者零开销，写者「先摘除可达路径，再等待宽限期，最后回收」；指针类型和写侧锁条件由注解声明。
- **内核里解决的问题**：读极多写极少的数据结构（路由表、dentry、模块列表等）不想让读者拿锁。
- **骨架**：
  - 发布：`rcu_assign_pointer()`（`include/linux/rcupdate.h:570`，常量 NULL 走 `WRITE_ONCE`，否则 `smp_store_release`，`:573-576`）。
  - 订阅：`rcu_dereference()`（`:752`，经 `rcu_dereference_check(p, 0)`，`:661`）。
  - 写侧读取：`rcu_dereference_protected(p, c)`，内部 `RCU_LOCKDEP_WARN(!(c), "suspicious rcu_dereference_protected() usage")`（`:519-523`）。
  - 原子替换：`rcu_replace_pointer(rcu_ptr, ptr, c)`（`:592-597`）。
  - 读侧区间：`rcu_read_lock()`、`DEFINE_LOCK_GUARD_0(rcu, ...)`（`:1193`）。
  - 回收：`synchronize_rcu`、`call_rcu`、`kfree_rcu`/`kvfree_rcu`（`:1085-1086`）。
  - 链表：`list_for_each_entry_rcu(pos, head, member, cond...)`（`include/linux/rculist.h:446`，`cond` 参数让写侧持锁时的遍历也能通过 lockdep）。
  - 类型：`__rcu` 在 sparse 下是 `noderef, address_space(__rcu)`（`include/linux/compiler_types.h:53`），BTF 下是类型标签（`:72`）。
- **槽位**：被保护的指针成员（加 `__rcu`）、写侧锁表达式（`lockdep_is_held(&lock)`）、`struct rcu_head` 成员、回收回调。示例（`rcupdate.h:592-597`）：

```c
#define rcu_replace_pointer(rcu_ptr, ptr, c)				\
({									\
	typeof(ptr) __tmp = rcu_dereference_protected((rcu_ptr), (c));	\
	rcu_assign_pointer((rcu_ptr), (ptr));				\
	__tmp;								\
})
```
- **不变式**：见下「特别问题 1」的 17 条清单。核心几条：写者必须互斥（`checklist.rst:38-57`）；先摘除路径、再调用 `synchronize_rcu/call_rcu`（`:468-478`）；`call_rcu` 回调不得睡眠（`:203-209`）；`synchronize_rcu` 不得在中断上下文调用（`:211-215`）；模块卸载前必须 `rcu_barrier`（`:520-554`）。
- **强制手段**：`__rcu` + sparse；`CONFIG_PROVE_RCU/PROVE_LOCKING` 的 lockdep 检查；`CONFIG_DEBUG_OBJECTS_RCU_HEAD`；`CONFIG_RCU_STRICT_GRACE_PERIOD` + KASAN（`checklist.rst:489-518`）；7.0 新增 `__rcu_guarded`（`rcupdate.h:42`：`__rcu __guarded_by(RCU)`），让 Clang 把 RCU 本身当作一把上下文锁；rcutorture。
- **典型实现者**：`kernel/sched/ext.c:2812`（`rcu_dereference_bh(scx_root)`，已读）；其它实现者本次未逐个读，计数见下。
- **复现计数**（均为含命中的文件数）：`rcu_assign_pointer\(` 489；`rcu_dereference_protected\(` 298；`list_for_each_entry_rcu\(` 434；`rcu_replace_pointer\(` 73；`\b__rcu\b` 552；`call_rcu\(` 282；`kfree_rcu\(` 374；`synchronize_rcu\(` 344；`guard\(rcu\)` 88。未抽查具体命中，因计数来自符号名，误匹配风险低。
- **7.0 现状**：guard(rcu) 已是文档推荐写法（`checklist.rst:74-78`）；新增 `srcu_fast`、`rcu_tasks_trace` 的 guard（`include/linux/srcu.h:627,634`、`include/linux/rcupdate_trace.h:214`）；RCU 被纳入上下文分析（`rcupdate.h:40-42`）。
- **业务类比**（猜想）：多租户 SaaS 的「配置/规则表热发布」：读路径无锁读快照，写路径整体替换后延迟回收旧版本；Java 里是 `volatile` 引用 + 不可变快照 + 写锁。直接填「对外接口的版本演进」「规则表」两个空白。「写者必须声明持有的锁」可迁移为「变更入口必须带一个凭证对象」。
- **与其它形状的关系**：06.5 给它加编译期检查；06.8 依赖它让查找到的对象内存暂时有效；06.9 的 kill 之后利用宽限期实现「确认」；06.10 percpu-rwsem 用 `rcu_sync`（`percpu-rwsem.h:14`）。
- **置信度**：高。

### 06.5 编译器上下文分析（Compiler context analysis）

- **本质**：「访问字段 X 必须持有锁 L」从注释升级成类型属性，由 Clang 在编译期检查。
- **骨架**：
  - 把类型声明为一种「上下文锁」：`context_lock_struct(name, ...)`，内部给 `acquire/release/try_acquire` 的 `overloadable` 函数打上 capability 属性：`include/linux/compiler-context-analysis.h:98-113`；不支持的编译器下退化为普通 `struct`（`:174`）。
  - 字段/全局属性：`__guarded_by(...)`（`:56`）、`__pt_guarded_by`；读需 shared、写需 exclusive（`:42-47` 注释）。
  - 函数属性：`__must_hold`（`:269`）、`__acquires`（`:285`）、`__releases`、`__must_hold_shared`（`:345`）、`__acquires_shared`（`:353`）、`__acquire_ret/__acquires_ret`（`:402,433`）、逃生口 `__no_context_analysis`（`:146`）、`__context_unsafe(comment)`（`:215`）。
  - 抽象全局上下文：`token_context_lock(name)`（`:243`），用于没有实体对象的上下文。
  - 与 lockdep 桥接：`lockdep_assert_held(l)` 在 `do {...; __assume_ctx_lock(l); }`（`include/linux/lockdep.h:284-285`），即运行时断言同时告诉编译器「此后视为持有」。
  - 构建开关：`CONFIG_WARN_CONTEXT_ANALYSIS`（Clang >= 22.1，默认 y，`lib/Kconfig.debug:631-635`）；`CONFIG_WARN_CONTEXT_ANALYSIS_ALL`（需 EXPERT，`:651-653`）；按目录/目标 opt-in：`scripts/Makefile.lib:110-115`。
- **槽位**：每个共享数据结构里的 `__guarded_by(&lock)`，每个需要调用方持锁的函数的 `__must_hold(...)`。示例（`kernel/kcov.c:58-64`）：

```c
	enum kcov_mode		mode __guarded_by(&lock);
	unsigned int		size __guarded_by(&lock);
	void			*area __guarded_by(&lock);
	struct task_struct	*t __guarded_by(&lock);
```
- **不变式**：见特别问题 2。初始化受保护字段时，用 `guard(spinlock_init)(&d->lock)` 或 `context_unsafe(...)`（`Documentation/dev-tools/context-analysis.rst:80-105`）；内联函数不会被自动推断获取/释放，必须显式标注（同文档 `:70-73`）；条件获取后条件释放等复杂控制流被限制（`:50-53`）。
- **强制手段**：Clang 编译期警告（`CONFIG_WERROR` 可转错误）；`lib/test_context-analysis.c` 自测（`lib/Makefile:334-335`）。
- **典型实现者**：`kernel/kcov.c:58`、`mm/kfence/kfence.h:58,96-102`、`crypto/scompress.c:31,42`。
- **复现计数**：`rg -o "__guarded_by\(" --glob '*.[ch]' . | wc -l` 为 38 处出现；`rg -l "__guarded_by"` 为 14 个文件。其中 8 处在自测文件，其余在 kfence/tomoyo/kcov/crypto/stackdepot 等。**`kernel/sched/`、`kernel/locking/`、`kernel/rcu/` 里 `__guarded_by` 为 0**（`rg -c __guarded_by kernel/sched kernel/locking kernel/rcu include/linux/sched.h` 无输出）；调度器启用的是函数级 `__must_hold/__acquires`（`kernel/sched/sched.h:1607-1647,1920-1995`，36 处）。
- **7.0 现状**：新特性（版权头 2025 Google，`context-analysis.rst:2`），尚在推广。支持的原语：`raw_spinlock_t`、`spinlock_t`、`rwlock_t`、`mutex`、`seqlock_t`、`bit_spinlock`、RCU、SRCU、`rw_semaphore`、`local_lock_t`、`ww_mutex`（`context-analysis.rst:76-79`）。
- **业务类比**（猜想）：这是最贴近 harness 的一个：「某字段只能在某个上下文里改」声明在类型上，违反即编译失败。业务里的等价物是：把「订单状态只能在状态机迁移里修改」「租户数据必须在租户上下文里访问」用类型/注解（例如 Java 里的 `@GuardedBy` + 静态分析，或把字段包进只能在回调参数里拿到的 Context 句柄）声明，并由构建期检查拒绝。填「槽位上的权限钩子」「多租户」空白。
- **与其它形状的关系**：给 06.4、06.6、06.7、06.10 提供编译期校验层；与 lockdep（运行期）互补。
- **置信度**：高（机制与证据）；覆盖面仍小，作为「趋势」写入。

### 06.6 守卫式加锁（Scope guard / RAII lock）

- **本质**：获取和释放绑定到变量生命周期（`__cleanup`），调用方不能漏配对，也不能在错误路径遗漏释放。
- **骨架**：`include/linux/cleanup.h`：`DEFINE_FREE`（`:210`）、`DEFINE_CLASS`（`:279`）、`DEFINE_GUARD`（`:396`）、`DEFINE_GUARD_COND`（`:416`）、`guard()`（`:418`）、`scoped_guard()`（`:446`）、`scoped_cond_guard()`（`:458`）、`DEFINE_LOCK_GUARD_0/1`（该文件稍后，我只核对了注释 `:470-480`，未读完整宏体）。
- **槽位**：为一种锁补一行定义。示例（`include/linux/mutex.h:253-256`）：

```c
DEFINE_LOCK_GUARD_1(mutex, struct mutex, mutex_lock(_T->lock), mutex_unlock(_T->lock))
DEFINE_LOCK_GUARD_1_COND(mutex, _try, mutex_trylock(_T->lock))
DEFINE_LOCK_GUARD_1_COND(mutex, _intr, mutex_lock_interruptible(_T->lock), _RET == 0)
DEFINE_LOCK_GUARD_1(mutex_init, struct mutex, mutex_init(_T->lock), /* */)
```
  已有定义：`raw_spinlock`/`_irq`/`_bh`/`_irqsave`/`_init`（`spinlock.h:534-582`）、`spinlock`（`:586`）、`rwsem_read/write/init`（`rwsem.h:259,270,281`）、`rcu`（`rcupdate.h:1193`）、`srcu`（`srcu.h:620`）、`local_lock*`（`local_lock.h:86-107`）、`percpu_read/write`（`percpu-rwsem.h:141-146`）、调度器自己的 `rq_lock*`、`task_rq_lock`、`double_rq_lock`（`kernel/sched/sched.h:1920,1974,1982,1990,3307`）。
- **不变式**：
  - `guard()` 持有到作用域结束；`scoped_guard()` 只覆盖紧随其后的语句块（`cleanup.h:446-456`）。
  - 条件型守卫（trylock、interruptible）必须检查成功与否，`scoped_cond_guard` 带失败分支（`:458-470`）。
  - `ACQUIRE/ACQUIRE_ERR`（`:421-424`）用于需要检查结果的场合。
  - 混用 `goto` 跳过 guard 的初始化是已知陷阱，文档里有警告（`cleanup.h` 开头注释，未逐行核对）。
- **强制手段**：编译器 `__cleanup`；`DECLARE_LOCK_GUARD_1_ATTRS`（`sched.h:1924,1979` 等）把守卫与上下文分析绑定；checkpatch/评审层面「新代码优先用 guard」属于惯例，我未找到机器规则。
- **典型实现者**：`kernel/sched/core.c:1219,1600,10673,10759`。
- **复现计数与本分区特别问题 3**：`kernel/sched/` 里 `\bguard\(` 共 89 处、`scoped_guard\(` 共 6 处（`rg -o "\bguard\(" kernel/sched | wc -l`），主要是 `guard(rcu)` 46、`guard(preempt)` 7、`guard(mutex)` 7、`guard(rq_lock_irq)` 5、`guard(task_rq_lock)` 4、`guard(rq_lock_irqsave)` 4、`guard(raw_spinlock)` 4。分文件：core.c 40、ext.c 20、ext_idle.c 13、syscalls.c 9（`rg -c`，含 scoped_guard）。`kernel/locking/` 里 `guard(` 与 `scoped_guard(` 均为 0（`rg -o "\bguard\(|scoped_guard\(" kernel/locking | wc -l` 得 0；`rg -c "guard\(" kernel/locking` 无输出）。`kernel/rcu/` 只有 `tree.c` 2 处。全树：`guard\(` 1282 文件、`scoped_guard\(` 594 文件。抽查 3 条：`core.c:10673`（`scoped_guard(raw_spinlock_irq, ...)`）、`core.c:1219`（`guard(rcu)()`）、`core.c:1600`（`guard(task_rq_lock)(p)`），均为真实用法。
- **7.0 现状**：RCU/SRCU/`rcu_tasks_trace`/percpu-rwsem/local_lock 全部有 guard；`*_init` 守卫（如 `mutex_init`）专为上下文分析初始化受保护字段而加。趋势：锁实现者（`kernel/locking`）自己不使用，调用方（调度器、驱动）在用。
- **业务类比**（猜想）：事务、租户上下文、分布式锁、资源租约的「作用域获取 + 自动释放」，Java 里是 try-with-resources 或 `AutoCloseable` Context。对应仓库作者的「不可回滚副作用放提交之后」约束：释放顺序由作用域保证。
- **与其它形状的关系**：06.5 的运行载体；与 06.4 的 RCU 读侧区间合并使用。
- **置信度**：高。

### 06.7 seqcount 读重试（Seqlock read-retry）

- **本质**：读者无锁拷贝并校验序号，不一致则重试；写者必须在关联锁内改序号。
- **骨架**：`seqcount_t`（`include/linux/seqlock_types.h:33`）；带锁变体 `SEQCOUNT_LOCKNAME(...)` 生成 `seqcount_raw_spinlock_t`、`seqcount_spinlock_t`、`seqcount_rwlock_t`、`seqcount_mutex_t`（`seqlock_types.h:62-71`），结构里在 lockdep 下多出 `locktype *lock` 指针（`:57-65`）；写侧断言 `lockdep_assert_held(s->lock)`（`seqlock.h:193`）；读者入口 `read_seqcount_begin`（`seqlock.h:297`）、`read_seqbegin`（`:835`）、`read_seqretry`（`:852`）。
- **槽位**：选择与数据所属的锁匹配的变体并初始化关联（`seqcount_LOCKNAME_init(s, _lock, lockname)`，`seqlock.h:124-128`；静态初始化 `SEQCNT_SPINLOCK_ZERO(name, lock)`，`:245`）。
- **不变式**：写者必须持有关联锁（lockdep 断言 `seqlock.h:193`）；读者循环体不得有副作用或解引用在循环外无保护的指针；PREEMPT_RT 下读者可能被抢占的写者拖住，因此对可抢占锁变体有 `preemptible` 属性（`:176-183`，我只读到片段）。
- **强制手段**：类型（把「写锁是哪把」编进类型）、lockdep 断言、`seqcount_lockdep_reader_access`（`:67`）；读侧副作用靠评审。
- **典型实现者**：本次未逐个读实现者；计数见下。
- **复现计数**：`read_seqbegin\(` 48 文件，`read_seqcount_begin\(` 42 文件，`seqcount_(spinlock|raw_spinlock|mutex|rwlock|ww_mutex)_t` 25 文件。未抽查命中。
- **业务类比**（猜想）：读多写少且读者可以重试的「快照读」，如读取一组需要一致的汇率/限额参数：写者在写锁内递增版本号，读者读完检查版本号一致。比 06.4 更轻，适合小数据。
- **与其它形状的关系**：06.4 的替代（读者可重试、数据可拷贝时用）；与 06.5 同样把「关联的锁」写进声明。
- **置信度**：高（机制）；产品化价值中。

### 06.8 先拿引用，拿不到视为不存在（Try-get under lookup）

- **本质**：查找路径上拿引用只能用「非零才加」；失败当作对象不存在，成功后才可以脱离 RCU/锁继续使用。
- **骨架**：`refcount_inc_not_zero()`（`include/linux/refcount.h:333`，内部 `__refcount_inc_not_zero`，`:315`，`__must_check`）；`lockref_get_not_zero()`（`lib/lockref.c:61`）、`lockref_get_not_dead`（`:143`），其快路径用 `CMPXCHG_LOOP`（`lib/lockref.c:11`）；`kref_get_unless_zero`；percpu 版本见 06.9。
- **槽位**：对象里的 `refcount_t`/`struct lockref`/`struct kref` 成员；查找函数里 `rcu_read_lock()` 下遍历 + try-get。
- **不变式**：必须 `__must_check`（`refcount.h:315`）；释放方在计数归零后须经 `kfree_rcu`/`call_rcu` 回收，使查找者看到的内存暂时有效（由 06.4 保证）；失败分支不得再碰对象。
- **强制手段**：`__must_check`、refcount 饱和与告警（refcount.h 的 saturate，我未读该段）；其余靠评审。
- **典型实现者**：`fs/dcache.c`（lockref 用户，经 `rg -l 'lockref_'` 列出）、`fs/namei.c`。
- **复现计数**：`refcount_inc_not_zero\(` 184 文件（`--glob '*.c'`）；`kref_get_unless_zero\(` 124 文件；`lockref_` 用户包括 fs/dcache.c、fs/namei.c、fs/libfs.c、fs/gfs2/*、fs/erofs/zdata.c（`rg -l` 前 8 项）。两个数字间可能有重叠，未去重。
- **业务类比**（猜想）：「对象生命周期」空白：软删除/下线中的对象，查到后必须「申领使用权」，申领失败就按不存在处理，避免对一个正在被回收的订单/会话/租户继续操作。
- **与其它形状的关系**：06.4（回收）、06.9（批量失效版）。
- **置信度**：高。

### 06.9 一刀切停止接收再排空（percpu_ref kill-drain）

- **本质**：一个引用计数两个阶段：live 时 get 极廉价（per-CPU 加一），kill 之后 tryget 一律失败，已持有者各自 put，最后一个 put 触发 release。
- **骨架**：`struct percpu_ref`（`include/linux/percpu-refcount.h:105`）；`percpu_ref_init(ref, release, flags, gfp)`（`lib/percpu-refcount.c:63`）；`percpu_ref_tryget_live_rcu`（`percpu-refcount.h:275-287`：若仍在 percpu 模式则 `this_cpu_inc`，否则检查 `__PERCPU_REF_DEAD` 位后 `atomic_long_inc_not_zero`）；`percpu_ref_tryget_live`（`:306`）；`percpu_ref_kill_and_confirm`（`lib/percpu-refcount.c:383-398`：设 `__PERCPU_REF_DEAD`，切换到原子模式，`percpu_ref_put` 丢掉初始引用）；`percpu_ref_kill`（`percpu-refcount.h:147`）；`percpu_ref_resurrect`（`lib/percpu-refcount.c:463`）；确认回调经 RCU 宽限期后触发（`percpu_ref_call_confirm_rcu`，`:150`）。
- **槽位**：`release` 回调；可选 `confirm_kill` 回调（不得阻塞）；flags（如是否 atomic 初始化）。
- **不变式**：
  - `kill` 只能调用一次，否则 `WARN_ONCE`（`lib/percpu-refcount.c:390-392`）。
  - `kill` 返回本身不保证 tryget 已失败，要保证必须等 `confirm_kill` 回调（`percpu-refcount.h:296-300` 注释）。
  - kill 与 release 之间不隐含 RCU 宽限期（`lib/percpu-refcount.c:381` 注释）。
  - `tryget_live_rcu` 要求调用者在 RCU 读侧内：`WARN_ON_ONCE(!rcu_read_lock_held())`（`percpu-refcount.h:279`）。
- **强制手段**：运行时 WARN、API 形态、lockdep（rcu_read_lock_held）。
- **典型实现者**：`kernel/cgroup`、`block`、`mm`（`rg -l --glob '*.c' 'percpu_ref_init\('` 的目录分布：mm 5、drivers/target 3、kernel/bpf 2、drivers/nvme 2、drivers/md 2、drivers/infiniband 2、block 2、kernel/cgroup 1、net/core 1、net/smc 1、lib 1）。具体行号本次没有逐个读，不引用。
- **复现计数**：`percpu_ref_init\(` 28 文件，`percpu_ref_kill\(|percpu_ref_kill_and_confirm\(` 26，`percpu_ref_tryget_live\(|..._rcu\(` 18，`percpu_ref_resurrect\(` 9（均为 `--glob '*.c'` 文件数；跨 mm、block、cgroup、nvme、bpf、infiniband 等至少 6 个子系统，满足复现性）。
- **业务类比**（猜想）：「下线一个租户/功能开关/资源池」：先让新请求立即被拒绝（一刀切），再等在途请求自然结束，之后才释放资源。直接对应「配额与背压」「对象生命周期」空白。
- **与其它形状的关系**：06.8 的批量失效版；依赖 06.4 的宽限期实现 confirm。
- **置信度**：高。

### 06.10 读多写极少的全局开关（percpu-rwsem / cpus_read_lock）

- **本质**：读侧只改 per-CPU 计数、无原子无屏障；写侧通过 `rcu_sync` 把所有读者强制切换到慢路径后独占。
- **骨架**：`struct percpu_rw_semaphore { rcu_sync rss; read_count; rcuwait writer; atomic_t block; }`（`include/linux/percpu-rwsem.h:13-18`）；读侧快路径判断 `rcu_sync_is_idle(&sem->rss)`（`:109` 附近）；写侧 `percpu_down_write/percpu_up_write`（`:136-138`）；`DEFINE_GUARD(percpu_read ...)`（`:141`）；实例 `cpu_hotplug_lock`（`kernel/cpu.c:484`），`cpus_read_lock` 就是 `percpu_down_read(&cpu_hotplug_lock)`（`:488-490`）。
- **槽位**：实例本身（`DEFINE_STATIC_PERCPU_RWSEM(name)`），以及读/写临界区。
- **不变式**：读写锁语义（写者独占），读者之间不互斥；写者代价高（宽限期）。
- **强制手段**：lockdep（`rwsem_acquire_read`，`percpu-rwsem.h:101` 附近）、`percpu_rwsem_assert_held`（`kernel/cpu.c:527`）、守卫。
- **复现计数**：`cpus_read_lock\(` 111 文件；`percpu_down_read\(` 10 文件。`percpu_rw_semaphore` 本身是通用类型，但直接使用者不多；**我没有统计 `DEFINE_STATIC_PERCPU_RWSEM` 的使用数**，故「跨 3 个子系统」证据主要来自 `cpus_read_lock` 的调用方分布（未核）。
- **业务类比**（猜想）：「全局配置/开关/熔断状态」：几乎所有请求读，变更极少；变更时代价高但可接受。填「配额与背压」「配置版本演进」。
- **与其它形状的关系**：与 06.4 同类，但读者可以睡眠；与 06.9 一起构成「变更时让读者走慢路径」的两种做法。
- **置信度**：中。

### 06.11 值校验后才睡眠（Futex 契约）

- **本质**：用户态用原子操作处理无竞争，只有竞争才进内核；内核在锁住哈希桶后才读取用户值并与期望值比对，从而保证不丢唤醒、不吞唤醒。
- **骨架**：`futex_wait_setup()`（`kernel/futex/waitwake.c:591`）：`get_futex_key` → `futex_q_lock` → `futex_get_value_locked` → `uval != val` 则 `-EWOULDBLOCK`（`:617-646`）。注释 `:598-615` 给出用户态契约：

```c
 *   Userspace waiter: val = var; if (cond(val)) futex_wait(&var, val);
 *   Userspace waker:  if (cond(var)) { var = new; futex_wake(&var); }
```
  PI 变体把状态编码进用户字：`FUTEX_WAITERS 0x80000000`、`FUTEX_OWNER_DIED 0x40000000`、`FUTEX_TID_MASK 0x3fffffff`（`include/uapi/linux/futex.h:159,167,172`）。
- **槽位**：用户态约定的字格式（用户态库填），内核只提供 wait/wake/requeue/PI 的语义。
- **不变式**：先锁桶后读值；futex 仅在 `cond(var)` 成立时阻塞；PI 状态位由内核与用户态共同维护。
- **强制手段**：基本靠协议文档（`Documentation/locking/pi-futex.rst`、`robust-futexes.rst`）和内核侧测试；用户态误用只能得到 EAGAIN/EWOULDBLOCK 或死等。
- **复现计数**：内核侧只有 `kernel/futex/` 一处。**不满足复现性**，仅作为「用户态契约 + 内核仲裁」的协议型参考。
- **业务类比**（猜想）：服务调用的「乐观快路径 + 冲突时才升级到中心仲裁」（如库存扣减先走本地原子操作，冲突再走分布式锁）。
- **置信度**：低-中。

### 06.12 失败自动回退的可插拔策略（sched_ext）

- **本质**：策略以 BPF struct_ops 表的形式注入，core 持有「看门狗 + 一律回退到内置策略」的控制流，策略作者填回调即可，错误不会拖垮系统。
- **骨架**：
  - 槽位表 `struct sched_ext_ops`（`kernel/sched/ext_internal.h:272`，每个回调有长注释说明调用上下文）。
  - 注册：`bpf_sched_ext_ops`（`kernel/sched/ext.c:5600-5611`，`.reg/.unreg/.check_member/.init_member/.validate`），`register_bpf_struct_ops(&bpf_sched_ext_ops, sched_ext_ops)`（`:7510`）。
  - 错误统一出口：`scx_error(sch, fmt...)` → `scx_exit(..., SCX_EXIT_ERROR, ...)`（`ext.c:217`），退出类型枚举 `scx_exit_kind`（`ext_internal.h:33`，含 `SCX_EXIT_ERROR_BPF:43`、`SCX_EXIT_ERROR_STALL:44`）。
  - 看门狗：`scx_watchdog_timeout`（`ext.c:66`）、`scx_watchdog_workfn`（`:2828`）、可运行任务超时检查（`:2812-2816`，调用 `scx_exit(sch, SCX_EXIT_ERROR_STALL, ...)`）；最大超时 `SCX_WATCHDOG_MAX_TIMEOUT = 30*HZ`（`ext_internal.h:13`）。
  - 回退：`scx_disable_workfn`（`ext.c:4358`）先 `scx_bypass(true)` 保证前进（`:4377` 附近），再对每个任务 `scx_setscheduler_class(p)` 换回内置类，`static_branch_disable(&__scx_enabled)`，最后调 `ops.exit`。文档：`Documentation/scheduler/sched-ext.rst:63-65`（终止、SysRq-S、任何内部错误，包括停滞，都会中止 BPF 调度器并把任务退回 fair 类）。
  - 默认退回策略还有 `SCX_OPS_SWITCH_PARTIAL`（`ext_internal.h:140`）：只接管显式设为 SCHED_EXT 的任务。
- **槽位**：`select_cpu`、`enqueue`、`dispatch`、`running` 等回调（示例用户：`tools/sched_ext/scx_simple.bpf.c:90-100`，`SCX_OPS_DEFINE(simple_ops, ...)` 在 `:150`）。
- **不变式**：core 校验 kfunc 的调用上下文（`ext.c:389` 「kfunc with mask ... called from an operation only allowing ...」）；校验 CPU 号、errno、DSQ 合法性（`:786,809,1031-1087,1238`），违例一律 `scx_error` → 整体回退，而不是 panic。
- **强制手段**：BPF 验证器（`bpf_scx_verifier_ops`）、运行时 `scx_error`、看门狗、文档。
- **典型实现者**：`tools/sched_ext/scx_simple.bpf.c`、`scx_qmap.bpf.c`、`scx_central.bpf.c`（目录列表所见，未读内容）。
- **复现计数**：`sched_ext_ops` 仅此一处；BPF struct_ops 作为通用机制在其它子系统出现（如 tcp 拥塞控制），**属于其它分区，未在本区核实**。
- **7.0 现状**：已是主线特性（`ext.c` 7542 行 + `ext_idle.c` 1441 行）；`ext_sched_class` 位于 fair 与 idle 之间（见 06.1）。
- **业务类比**（猜想）：可热插拔的业务策略（定价、风控、路由），外部策略出错或超时时引擎自动退回默认策略并记录原因。直接填「规则表」「槽位上的权限钩子」空白；看门狗对应「配额与背压」。
- **与其它形状的关系**：是 06.1 链中的一个槽位；依赖 06.5/06.6 管理内部锁。
- **置信度**：中。形状很强，但复现性在本分区内不足，需要别的分区的 struct_ops 例子佐证。

### 06.13 声明式层级表（Topology level table）

- **本质**：层级结构不由代码构造，而由一张表声明，core 据表建域；架构代码只提供替换表。
- **骨架**：`struct sched_domain_topology_level { mask; sd_flags; numa_level; data; name }`（`include/linux/sched/topology.h:179-185`）；`SDTL_INIT(maskfn, flagsfn, dname)`（`:190-191`）；默认表 `default_topology[]`（`kernel/sched/topology.c:1789-1801`，SMT/CLS/MC/PKG 受 Kconfig 控制）；替换入口 `set_sched_topology()`（`topology.h:187`，`topology.c:1812`）。
- **槽位**：每层一行 `SDTL_INIT(tl_smt_mask, cpu_smt_flags, SMT)`，表以 `{ NULL, }` 结尾。
- **不变式**：从最内层到最外层顺序排列；只能在 `__init` 阶段设置；`sd_flags` 提供每层的语义。
- **强制手段**：`__init`、类型。我没有找到表顺序的运行时校验，标为「未找到」。
- **典型实现者**：`arch/x86/kernel/smpboot.c:505`、`arch/s390/kernel/topology.c:564`、`arch/powerpc/kernel/smp.c:1744`。
- **复现计数**：`rg -n "set_sched_topology\(" --glob '*.c'` 命中 3 个架构 + 定义处 1 处。
- **7.0 现状**：`SDTL_INIT` 用函数指针返回 flags，不再是固定宏；`.name = #dname` 由宏填。
- **业务类比**（猜想）：组织/区域/渠道层级、审批层级表：一行一层，顺序即层级。与「规则表」空白相关，但内核例子偏硬件。
- **与其它形状的关系**：独立。
- **置信度**：中-低（可迁移性有，但与其它 Zone 的「声明式表」形状重复）。

### 06.14 压力度量加阈值触发器（PSI）

- **本质**：core 持续累计「任务因资源而停滞」的时间，用户态以「阈值 + 窗口」注册触发器并 poll 等待。
- **骨架**：`enum psi_states`（`include/linux/psi_types.h:57-65`，IO/MEM/CPU/IRQ 的 SOME/FULL）；`struct psi_trigger`（`:122`，含 `threshold` ns `:127`）；`struct psi_group`（`:160`）；`psi_trigger_create()`（`kernel/sched/psi.c:1295`，窗口上限 `WINDOW_MAX_US 10000000`，`:167`、`:1329` 校验 `window_us == 0 || > WINDOW_MAX_US`）；`update_triggers()`（`:463`，比较 `growth < t->threshold`，`:502`）；`psi_trigger_poll()`（`:1482`）。
- **槽位**：用户字符串（如 `some 150000 1000000`）、资源类型。
- **不变式**：窗口和阈值有合法范围；触发后有重置标志（`psi.c:520`）。
- **强制手段**：创建时参数校验；运行时无强制检查器。
- **复现计数**：只在 `kernel/sched/psi.c` 与 `kernel/cgroup/cgroup.c` 接入（`rg -l 'psi_trigger_create|cgroup_pressure_write|psi_show'`）。**不满足 3 个独立子系统**。
- **业务类比**（猜想）：容量/积压的「压力指标 + 阈值告警」，对应「配额与背压」空白。
- **置信度**：低-中。

## 种子假设核对

| 种子 | 结论 | 证据 | 说明 |
|---|---|---|---|
| 1 调度类优先级链 | 证实 | `kernel/sched/sched.h:2709,2743`；`include/asm-generic/vmlinux.lds.h:153-162`；`core.c:5945` | 顺序由链接脚本决定。**sched.h:2705 注释「REVERSE」与当前脚本顺序不一致**，疑为过时。7.0 链为 stop/dl/rt/fair/ext/idle（6 类）。 |
| 2 sched_ext 的 BPF struct_ops 和自动回退 | 证实 | `ext.c:5600,7510,2813-2816,4358`；`sched-ext.rst:63-65` | 看门狗 + `scx_error` + 回退 fair。文档把「SysRq-S」也列为触发。 |
| 3 wait_event 唯一写法 | 部分证实 | `wait.h:302-327,345` | 宏族封装顺序属实。「唤醒方必须先改条件再 `wake_up`」是约定，不是机器可检查；`waitqueue_active` 的 `smp_mb()` 要求见 `wait.h:96-123`。 |
| 4 completion | 证实 | `completion.h:26-29`；`completion.c:50,151` | 底层用 swait 而非 wait。 |
| 5 RCU 发布订阅 | 证实 | `rcupdate.h:570,752,1085,1193`；`rculist.h:446` | 另加：`__rcu` 同时是 BTF 类型标签（`compiler_types.h:72`）。 |
| 6 写者侧声明所持的锁；SRCU | 证实 | `rcupdate.h:519-523,592`；`srcu.h:24` | `rcu_replace_pointer` 的 `c` 参数就是写侧锁条件。7.0 的 `srcu_struct` 是 `context_lock_struct(..., __reentrant_ctx_lock)`。 |
| 7 seqcount/seqlock | 证实 | `seqlock_types.h:62-71`；`seqlock.h:193` | 实际命名为 `seqcount_LOCKNAME_t`，关联锁是 `__SEQ_LOCK(locktype *lock)` 成员（仅在 lockdep 下存在，`seqlock_types.h:57-59`），不是纯类型；类型区分来自 LOCKNAME 变体。 |
| 8 mutex 快路径、乐观自旋、慢路径 | 证实 | `mutex.c:152,289,445,262` | `__mutex_trylock_fast`（`:152`，`atomic_long_try_cmpxchg_acquire`）、`mutex_optimistic_spin`（`:445`）、`__mutex_lock_slowpath`（`:262`）。 |
| 9 lockdep | 证实 | `lockdep.h:284-293`；`lockdep_types.h:75,98` | 7.0 里 `lockdep_assert_held` 同时调用 `__assume_ctx_lock`（`lockdep.h:285`），与上下文分析打通。`lockdep_assert_held\(` 915 文件，`might_sleep\(` 283 文件。 |
| 10 守卫式加锁 | 证实 | `cleanup.h:396,418,446`；`mutex.h:253-256` | 见 06.6，`kernel/locking/` 内部为 0。 |
| 11 percpu_ref | 证实 | `percpu-refcount.h:105,147,292`；`lib/percpu-refcount.c:383,463` | `percpu_ref_kill` 本身不保证 tryget 失败，需 `kill_and_confirm`。 |
| 12 percpu-rwsem、cpus_read_lock | 证实 | `percpu-rwsem.h:13-18`；`kernel/cpu.c:484-490` | 见 06.10。 |
| 13 futex | 部分证实 | `waitwake.c:598-646` | 「用户态快路径」是 libc 的约定，内核里只有仲裁端；内核无法检查用户态是否走了快路径。只在 `kernel/futex/` 一处。 |
| 14 PSI | 证实 | `psi_types.h:122-127`；`psi.c:1295,1329,463` | 窗口上限 10 秒（`psi.c:167`）。 |
| 15 调度域拓扑层级声明式表 | 部分证实 | `topology.h:179-191`；`topology.c:1789` | 表是声明式，但 7.0 的 `SDTL_INIT(maskfn, flagsfn, dname)` 用 flags 函数而非旧的 `SD_INIT_NAME` 风格；未找到顺序的运行时校验。 |
| 16 先拿引用，拿不到当不存在 | 证实 | `refcount.h:315-335`；`lockref.c:61` | 配合 RCU 的约定靠评审。 |
| 17 上下文约束：原子上下文不可睡眠、`local_lock`、`preempt_disable` | 部分证实 | `wait.h:347`；`Documentation/locking/locktypes.rst:158-170`；`local_lock.h:86-107` | `might_sleep()` 是运行时检查（283 文件）；`local_lock` 在非 RT 内核等价于 preempt/irq disable（`locktypes.rst:164-170`），在 RT 上变成可睡眠锁。7.0 里 `local_lock_t` 已纳入上下文分析（`local_lock_internal.h:14`）。 |

## 种子之外的发现

1. **编译器上下文分析（Compiler-Based Context Analysis）是 7.0 里最贴近 harness 的新机制**（见 06.5）。它把「锁」泛化成「上下文」：不仅是锁，还可以是 `token_context_lock` 声明的抽象全局上下文（`compiler-context-analysis.h:243`），用来表达「此函数只能在某阶段调用」。
2. **Per-class 声明式 DSL 的退化形式：`DECLARE_LOCK_GUARD_1_ATTRS`**（`kernel/sched/sched.h:1924,1979`）：守卫定义和锁属性在同一个声明里成对出现，是「为守卫补充类型属性」的模式。
3. **`for_each_active_class` 对「当前启用状态」的过滤**（`sched.h:2724-2735`）：基于静态键 `scx_enabled()`、`scx_switched_all()` 跳过未启用的类，是「链上的槽位可在运行期整体启用/停用」的例子。
4. **`rcu_dereference_protected` 的第二参数是任意布尔表达式（lockdep 条件）**：写侧「声明所持的锁」是一个槽位，生产代码和类型检查共用同一个表达式（`rcupdate.h:519-523`）。

## 本分区特别问题的回答

### 1. `Documentation/RCU/checklist.rst` 逐条归纳

文件编号 0 到 17，共 18 条。「机器可检查」指已有 lockdep/sparse/KASAN/编译器/WARN 能抓出的；「只能靠评审」指语义或性能判断。

| 条 | 要点（行号） | 分类 | 说明 |
|---|---|---|---|
| 0 | 是否读多写少（更新超过约 10% 应考虑别的方案）（`:14-36`） | 评审 | 性能与数据特征判断。 |
| 1 | 更新侧必须有互斥：加锁、原子操作或单任务（`:38-57`） | 评审 | 写侧互斥本身无类型检查；但用 `rcu_dereference_protected(p, lockdep_is_held(...))` 能在 PROVE_LOCKING 下发现未持锁（见 16）。 |
| 2 | 读侧必须包在 `rcu_read_lock()` 等里；指针不得逃出临界区（`:59-88`） | 部分机器 | 解引用未在读侧：lockdep（PROVE_RCU）与 sparse `__rcu` 能抓；指针「泄漏」只能靠 KASAN + `RCU_STRICT_GRACE_PERIOD`（`:505-509`）或评审。 |
| 3 | 更新侧必须容忍并发读（用 rcu 版本的 list/hlist 原语）（`:90-139`） | 评审 | 用 `list_add_rcu` 等是惯例；误用普通 `list_add` 无编译期检查（我未找到机器规则）。 |
| 4 | 弱序 CPU：发布前必须 `rcu_assign_pointer`（`:140-202`） | 部分机器 | sparse 的 `__rcu` 阻止直接赋值（`rcupdate.h:53` 的 `noderef,address_space`）；顺序语义靠评审与 litmus/KCSAN。 |
| 5 | `call_rcu` 回调在软中断、不得阻塞（`:203-209`） | 机器 | 回调里睡眠会被 `might_sleep` 类检查抓到（CONFIG_DEBUG_ATOMIC_SLEEP）。 |
| 6 | `synchronize_rcu` 不得在中断上下文，expedited 慎用（`:211-234`） | 部分机器 | 前半段运行时可抓；「不要在循环里用 expedited」靠评审。 |
| 7 | 更新侧与读侧原语必须配对（RCU/SRCU/Tasks 各配各的）（`:236-277`） | 部分机器 | SRCU 须传同一 `srcu_struct`（类型可检查）；RCU 与 BH/sched 读者混用靠评审（注释说明「非显然配对必须写注释」`:267-269`）。 |
| 8 | 优先用 `synchronize_rcu`，更新频繁时用 `call_rcu` 要自限速率，`kfree_rcu` 更简单（`:279-343`） | 评审 | 性能与 OOM 风险判断。 |
| 9 | 遍历原语必须在读侧或持写锁下（`:345-366`） | 机器 | lockdep（PROVE_RCU）运行时报警；`list_for_each_entry_rcu` 的 `cond` 参数传写锁条件（`rculist.h:446`）。 |
| 10 | 不持写锁时必须用 `_rcu` 变体（`:368-372`） | 部分机器 | 不用时 Alpha 上才出问题，通常编译与运行都通过，靠评审或 coccinelle（我未核实有无对应脚本）。 |
| 11 | 回调里用到的锁必须处处用 `_bh` 获取（`:374-379`） | 机器（运行时） | lockdep 能检测软中断相关的锁序反转（`lockdep-design.rst` 的 IRQ 状态章节）；静态上靠评审。 |
| 12 | 回调可并行、可在别的 CPU、可乱序（`:381-409`） | 评审 | 语义假设，不可机检。 |
| 13 | SRCU 可睡眠，须显式初始化/清理，同一 `srcu_struct`（`:411-466`） | 部分机器 | `DEFINE_SRCU` 等声明和 `srcu_dereference`（lockdep）可检；「该不该用 SRCU」靠评审。7.0 起 `srcu_struct` 是上下文锁类型。 |
| 14 | 先摘除可达路径、再 `synchronize_rcu/call_rcu`（`:468-478`） | 评审 | 顺序语义，无检查器。 |
| 15 | 读侧原语不含内存屏障（`:480-487`） | 评审 | 语义约定。 |
| 16 | 用 PROVE_LOCKING、DEBUG_OBJECTS_RCU_HEAD、`__rcu` sparse 校验（`:489-518`） | 机器（本身是检查清单） | 同一 `rcu_head` 在宽限期内被重复提交由 `DEBUG_OBJECTS_RCU_HEAD` 报告。 |
| 17 | 模块里的回调须在卸载前 `rcu_barrier`（宽限期不够）（`:520-554`） | 评审 | 7.0 没有静态检查；靠评审与 rcutorture。 |

统计：机器可检查约 4 条（5、9、11、16），部分机器可检查约 6 条（2、4、6、7、10、13），其余约 8 条只能靠评审（0、1、3、8、12、14、15、17）。另外条 2 开头给出 `guard(rcu)()`/`scoped_guard(rcu)` 作为推荐写法（`:74-78`），条 13 对 SRCU 和 `rcu_tasks_trace` 同样（`:414,460`）。**我只完整读了条目标题与大部分正文，条 3、4（`:110-199`）和条 8（`:300-340`）未逐行读，其分类依据标题与总体结构**，置信度中。

### 2. 7.0 是否有编译器上下文分析

有。入口 `Documentation/dev-tools/context-analysis.rst`，核心头 `include/linux/compiler-context-analysis.h`。

- **怎样把「访问字段必须持锁」声明成类型属性**：(a) 把锁类型声明成 capability：`context_lock_struct(mutex) {...}`（`include/linux/mutex_types.h:41`）、`spinlock`（`spinlock_types.h:17`）、`rwlock`（`rwlock_types.h:25`）、`rw_semaphore`（`rwsem.h:48`）、`seqlock`（`seqlock_types.h:84`）、`local_lock`（`local_lock_internal.h:14`）、`srcu_struct`（`srcu.h:24`）、`ww_mutex`（`ww_mutex.h:48`）、`bit_spinlock`（`bit_spinlock.h:19`）、`raw_spinlock`（`spinlock_types_raw.h:14`）；(b) 字段属性 `__guarded_by(&lock)`（`:56`），读需 shared、写需 exclusive；(c) 函数属性 `__must_hold/__acquires/__releases`（`:269,285`）；(d) RCU 指针 `__rcu_guarded = __rcu __guarded_by(RCU)`（`rcupdate.h:42`）。违规由 Clang 报警（`-Wthread-safety` 一族），`CONFIG_WERROR` 可转错误。
- **启用的子系统**：opt-in，按 Makefile 变量。本次用 `rg -n "CONTEXT_ANALYSIS" --glob 'Makefile' --glob 'Makefile.*' --glob 'Kbuild'` 找到：`mm/kfence/Makefile:3`（整目录）、`security/tomoyo/Makefile:2`（整目录）、`kernel/kcsan/Makefile:2`（整目录）、`crypto/Makefile:6`（整目录）、`kernel/sched/Makefile:3-4`（仅 `core.o`、`fair.o`）、`kernel/Makefile:47`（`kcov.o`）、`lib/Makefile:53,252,334`（`rhashtable.o`、`stackdepot.o`、`test_context-analysis.o`）。共 **4 个整目录 + 5 个单文件（core.o、fair.o、kcov.o、rhashtable.o、stackdepot.o）+ 1 个自测**。（`kernel/locking/`、`kernel/rcu/` 未启用。）
- 受保护字段的实际使用量很小：`__guarded_by(` 全树 38 处，分布于 14 个文件（自测 8、kfence 5、`context-analysis.h` 5 是文档示例、tomoyo 4+1、kcov 4、scompress 3、stackdepot 2 等，计数取自 `rg -c`）。调度器核心 **不用 `__guarded_by` 保护字段**，只用函数级 `__must_hold/__acquires` 约束 rq 锁（`sched.h:1607-1647,3170-3229`、`core.c:5910`）。
- 对运行时的影响：Clang >= 22.1 才能用（`lib/Kconfig.debug:632`），GCC 构建下这些宏全部退化为空（`compiler-context-analysis.h:152-177`），因此是「额外的检查层」而不是语义层。

### 3. `guard()` / `scoped_guard()` 使用量

- `kernel/sched/`：`guard(` 89 处、`scoped_guard(` 6 处（`rg -o` 计数）。大头 `guard(rcu)` 46；core.c 40 处（含 scoped）、ext.c 20、ext_idle.c 13、syscalls.c 9、fair.c 4、deadline.c 4。
- `kernel/locking/`：0 处。
- `kernel/rcu/`：2 处（仅 `tree.c`）。
- 全树文件数：`guard(` 1282，`scoped_guard(` 594。

### 4. 调度类链先后顺序在链接期如何确定（行号）

1. `kernel/sched/sched.h:2709-2712`：`DEFINE_SCHED_CLASS(name)` 把 `name##_sched_class` 放进 section `"__" #name "_sched_class"` 并按类型对齐。
2. 6 个定义点：`stop_task.c:99`、`deadline.c:3406`（dl）、`rt.c:2581`、`fair.c:13951`、`ext.c:3515`、`idle.c:569`。
3. `include/asm-generic/vmlinux.lds.h:153-162`：`SCHED_DATA` 依次排 `__stop_sched_class`、`__dl_sched_class`、`__rt_sched_class`、`__fair_sched_class`、`__ext_sched_class`、`__idle_sched_class`，并以 `__sched_class_highest`（`:155`）和 `__sched_class_lowest`（`:162`）夹住，在 `:483` 被放入输出段。`:148-152` 注释：「The order of the sched class addresses are important」。
4. `sched.h:2715-2716` 声明这两个符号；`for_each_class` 从 highest 遍历到 lowest（`:2743-2744`）；`sched_class_above(a,b)` 就是 `a < b` 的地址比较（`:2752`）。
5. 启动期校验：`core.c:8605-8611` 的 `BUG_ON(!sched_class_above(...))` 校验 stop>dl>rt>fair>idle 和 fair>ext>idle。
6. 注意：`sched.h:2705` 注释说「REVERSE order」，与以上顺序不符，疑为过时注释（本次未查 git 历史）。

## 本分区最值得产品化的 3 个形状及理由

1. **06.5 编译器上下文分析（锁/上下文即类型属性）**：它直接回答「怎样让偏离被机器拒绝」。业务系统里把「谁能改这个字段」「此步骤只能在某状态下调用」声明为类型/注解，构建期检查。内核已有机制、文档和自测，设计可直接对应到 Java 的注解处理器或类型句柄。
2. **06.4 RCU 发布-订阅-回收**（含「写侧声明所持的锁」）：填「规则表」「对外接口版本演进」空白：读者无锁读不可变快照，变更入口必须带凭证（等价于 `lockdep_is_held`），旧版本延迟回收。复现性与强制手段都最强（17 条清单可拆成约 10 条可检查规则）。
3. **06.9 percpu_ref 一刀切停止接收再排空**，并与 06.8「先拿引用，拿不到视为不存在」配套：直接对应「对象生命周期」「配额与背压」空白（下线租户、关闭开关、停服排空），步骤、回调槽位（release、confirm）和不变式（只能 kill 一次、kill 与确认的区别）都很明确，且跨 mm/block/cgroup/nvme/bpf 多子系统（28 个文件）复现。

备选：06.12 sched_ext「策略表 + 看门狗 + 自动回退」很强，但本分区内复现性不足，建议与其它分区的 struct_ops 例子合并评估。

## 未完成或没有把握的部分

- 条 3、4、8 的清单原文未逐行读（见上）。
- 06.3、06.7、06.10 的典型实现者没有读；计数是文件数而不是命中行数，且 `\bcomplete\(` 含误匹配。
- 未去重统计 `refcount_inc_not_zero` 与 `kref_get_unless_zero`；未抽查 06.9 实现者的具体行号。
- `rcu_dereference_protected` 与 `rcu_replace_pointer` 的具体实现者（如 sched_ext 之外）没有读。
- `DEFINE_LOCK_GUARD_0/1` 的宏体（`cleanup.h` `:470` 之后）和 `refcount.h` 的饱和逻辑没有读。
- `sched.h:2705` 注释是否过时：只比较了脚本和 `BUG_ON`，没有查提交历史。
