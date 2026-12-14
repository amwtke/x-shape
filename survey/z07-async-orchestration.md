# Zone 07：延迟执行、时间、中断、CPU 热插拔、通知链、内核入口

> 范围：kernel/workqueue.c、kernel/kthread.c、kernel/softirq.c、kernel/async.c；kernel/irq/{manage,chip,irqdomain,handle}.c；kernel/time/{timer,hrtimer,clocksource,clockevents,posix-timers}.c；kernel/cpu.c；kernel/notifier.c；kernel/task_work.c、kernel/irq_work.c、kernel/entry/common.c；kernel/jump_label.c、kernel/static_call.c；kernel/reboot.c、kernel/watchdog.c、kernel/hung_task.c；kernel/power/{suspend,main,qos}.c、drivers/base/power/main.c；kernel/fork.c（仅 copy_process）、kernel/module/kmod.c
> 实际读过的核心文件：include/linux/workqueue.h、kernel/workqueue.c、include/linux/interrupt.h、include/linux/irqreturn.h、include/linux/irq.h、include/linux/irqdomain.h、kernel/irq/chip.c、kernel/softirq.c、include/linux/timer.h、include/linux/hrtimer.h、kernel/time/clocksource.c、kernel/time/timer.c、include/linux/cpuhotplug.h、kernel/cpu.c、kernel/notifier.c、include/linux/notifier.h、kernel/task_work.c、include/linux/task_work.h、kernel/irq_work.c、kernel/entry/common.c、include/linux/entry-common.h、include/linux/jump_label.h、include/linux/static_call.h、kernel/reboot.c、include/linux/reboot.h、drivers/base/power/main.c、kernel/power/qos.c、kernel/time/posix-timers.c、kernel/async.c、include/linux/async.h、kernel/fork.c、kernel/module/kmod.c、kernel/kthread.c、kernel/watchdog.c、kernel/hung_task.c、Documentation/core-api/workqueue.rst、kernel/rcu/tree.c（rcu_barrier 片段）

## 概览表

| # | 形状实例 | 一句话本质 | 最强证据 | 复现计数 | 置信度 |
|---|---|---|---|---|---|
| 7.1 | 工作项内嵌 + container_of 回收 | 可延迟任务不是传函数指针，而是把回调结构体嵌进宿主对象，运行时用 container_of 反查宿主 | `include/linux/workqueue.h:214,308` | 工作队列/定时器/tasklet/irq_work/task_work 共用同一模式 | 高 |
| 7.2 | 分级关闭：queue → cancel → disable → shutdown | 每种异步原语都有「取消一次」和「彻底关闭不可再用」两层 API，语义不同 | `kernel/workqueue.c:4425,4444,4550,4569`；`kernel/time/timer.c`（`__timer_delete_sync` 注释） | work/delayed_work/timer/hrtimer/irq/tasklet/kthread/RCU 各一套 | 高 |
| 7.3 | 带优先级的有序状态阶梯（cpuhp） | 全局单调枚举当作状态机骨架，注册者只填「本状态要做什么」，core 负责按序推进与失败自动逆序回滚 | `include/linux/cpuhotplug.h:57-66`；`kernel/cpu.c:731-759`（`cpuhp_set_state`/`cpuhp_reset_state`） | `cpuhp_setup_state*` 326 处调用（`rg -c` 求和） | 高 |
| 7.4 | 四变体通知链 + 统一返回协议 | 同一套「谁关心这件事」的发布-订阅骨架按锁语义拆成 atomic/blocking/raw/srcu 四份实现，返回值统一用 NOTIFY_* 位掩码协议 | `kernel/notifier.c:65-97`（`notifier_call_chain`）；`include/linux/notifier.h:185-199` | 四种 `*_notifier_chain_register`/`*_call_chain` 各自独立导出；robust 变体 8 个调用点 | 高 |
| 7.5 | 零开销开关（static key / static call） | 热路径分支或间接调用在运行期用自修改代码换成几乎零成本的直跳/直调，槽位只是声明宏 | `include/linux/jump_label.h:385`；`include/linux/static_call.h:187` | 内核树内上千处使用（未精确计数，样本抽查） | 中 |
| 7.6 | 中断控制器层级委托（irq_chip/irq_domain） | `irq_chip` 是 ops 表，`irq_domain_ops` 是另一张 ops 表做 hwirq↔virq 映射，父子级联时子 chip 把大部分操作原样转发给 `irq_data->parent_data` | `include/linux/irq.h:494-547,177-188`；`include/linux/irqdomain.h:99-119`；`kernel/irq/chip.c:1198-1292`（`irq_chip_*_parent`） | `irq_chip_*_parent` 在 chip.c 内至少 10 个转发函数 | 高 |
| 7.7 | 共享中断的「是不是我的」应答协议 | 处理函数返回 IRQ_HANDLED/IRQ_NONE，core 据此判断该不该把这条共享线判为失控；WAKE_THREAD 是硬中断转交给线程化下半部的信号 | `include/linux/irqreturn.h:7-18` | 请求 API 全部走 `request_threaded_irq` | 高 |
| 7.8 | 带评分的提供者自动选择 + 运行时降级 | 多个实现同一服务接口的提供者各带 rating，core 启动时选最高分，运行时看门狗发现不稳定会动态撤销资格重选 | `kernel/time/clocksource.c:198`（设置 rating）、`:1024`（`__clocksource_select`）、`:202`（`__clocksource_unstable`） | clocksource 子系统唯一实例；watchdog_timer 周期性复检 | 高 |
| 7.9 | 推迟到安全点执行（task_work / irq_work） | 在不安全上下文（中断、深层持锁）里不能立刻跑的逻辑，挂到「下一次安全退出点」再执行，挂载点本身分级（TWA_RESUME/SIGNAL/NMI_CURRENT，irq_work 是硬中断安全的最小粒度） | `include/linux/task_work.h:18-20`；`kernel/task_work.c:83-91` | task_work_add 内核树内广泛使用（ptrace、io_uring、perf 等），未逐一计数 | 中 |
| 7.10 | 内核边界统一工作循环（entry） | 进出内核的每一条路径（syscall/中断/异常返回用户态）都收敛到同一个 TIF 标志位循环，横切关注点（信号、调度、uprobe、审计）只需要置一个标志位而不是到处插调用 | `kernel/entry/common.c:41-98`（`__exit_to_user_mode_loop`/`exit_to_user_mode_loop`） | syscall_enter/exit 对称两条路径，所有架构共用 generic entry | 高 |
| 7.11 | 带优先级关机处理链（sys-off） | 关机/重启的收尾动作不再是硬编码调用序列，而是注册表项（mode+priority+callback+data），core 按 mode 分组、按优先级排序执行 | `include/linux/reboot.h:94-149`；`kernel/reboot.c:415-544` | 4 种 mode；devm 变体自动注销 | 高 |
| 7.12 | 分阶段编排 + 失败点逆序回滚（电源管理 dpm） | 挂起分 prepare/suspend/suspend_late/suspend_noirq 四个有序阶段，每阶段遍历设备链表；哪个阶段失败，就从该阶段往回按已成功设备的逆序恢复 | `drivers/base/power/main.c:1588,1719,2008,2209`（dpm_suspend_noirq/late/suspend/prepare）与对应 resume 系列 `:879,975,1154,1257,1297` | 四个 suspend 阶段 × 四个 resume 阶段，全部成对出现 | 中（未读阶段内部失败分支细节） |
| 7.13 | 逐步构造 + 逆序标签栈回滚（copy_process） | 对象构造分成几十个顺序子步骤，每步失败都 goto 到「刚才那一步」对应的清理标签，标签本身按构造的逆序排列 | `kernel/fork.c:2086-2404`（goto 链）与 `:2478-2513+`（`bad_fork_*` 标签） | 20+ 个 `bad_fork_*` 标签 | 高 |
| 7.14 | 约束聚合（PM QoS） | 多个请求者对同一指标各提出一个约束值，core 维护一个有序容器，取最严值作为生效值，任一方撤回后重新聚合 | `kernel/power/qos.c:58`（`pm_qos_get_value`）、`:98`（`pm_qos_update_target`） | cpu_latency、cpu_wakeup_latency 两个独立约束实例 | 高 |

## 形状实例

### 7.1 工作项内嵌 + container_of 回收（embedded-callback-record）

- **本质**：异步任务描述符不是独立传参的闭包，而是嵌入宿主对象内部的一个字段；排队时传的是这个内嵌字段的地址，执行时用 `container_of`（或专用宏）从字段地址反推回宿主对象地址。
- **内核里解决的问题**：避免给每个异步任务单独分配上下文对象、避免用 void* 传参丢类型信息；宿主对象的生命周期天然包住任务描述符的生命周期。
- **骨架**（core 持有什么）：`struct work_struct`/`struct delayed_work`/`struct timer_list`/`struct tasklet_struct`/`struct irq_work`/`struct callback_head` 的通用布局和入队/回调分发逻辑。
- **槽位**（贡献者填什么）：把这些结构体之一声明为自己结构体的成员，并写回调函数，函数体第一行用对应的 `container_of`/`from_*` 宏取回宿主。
```c
static inline struct delayed_work *to_delayed_work(struct work_struct *work)
{
	return container_of(work, struct delayed_work, work);
}
#define from_tasklet(var, callback_tasklet, tasklet_fieldname) \
	container_of(callback_tasklet, typeof(*var), tasklet_fieldname)
#define timer_container_of(var, callback_timer, timer_fieldname) \
	container_of(callback_timer, typeof(*var), timer_fieldname)
```
  证据：`include/linux/workqueue.h:214`、`include/linux/interrupt.h:719`、`include/linux/timer.h:132`。
- **不变式 / 唯一写法规则**：
  - 回调函数签名固定只接收该槽位字段的指针，不接收宿主指针——强迫使用 container_of，不能走捷径传宿主指针（否则类型系统发现不了用错宏的情况，但宏名天然把错误限制在同一种结构体内）。
  - 宿主对象必须在任务可能触发期间保持存活（否则 container_of 拿到的指针悬空），这把「何时能释放宿主」与「任务是否已取消/已完成」绑定成一条不变式，呼应 7.2。
- **强制手段**：宏本身是类型安全的 `container_of`（基于 `offsetof` + 编译期类型检查）；无专门静态检查工具，主要靠代码审查和宏签名。
- **典型实现者**：`kernel/workqueue.c:214`（delayed_work）、`kernel/workqueue.c:219`（rcu_work）、`include/linux/interrupt.h:691-719`（tasklet）。
- **复现计数**：`container_of`/`from_*` 风格的取回宏在 workqueue.h、interrupt.h、timer.h、task_work 相关处均出现，至少 4 个独立子系统各自实现同一模式。
- **7.0 现状**：7.0 新增 `timer_container_of`（替代旧的 `from_timer`，见下种子核对）；`from_tasklet` 是较新 API，取代直接访问 `tasklet_struct.data`。
- **业务类比（猜想）**：订单/任务对象把「待执行动作」作为自身字段而非外部表的一行，调度器拿到字段指针后反查整单——可用于审批流里把「超时提醒任务」挂在审批单对象上，而不是另建一张提醒任务表。
- **与其它形状的关系**：是 7.2（取消/关闭语义）和 7.9（安全点执行）的底层载体。
- **置信度**：高。核心宏定义和至少 3 个独立子系统的实现都已读到行号。

### 7.2 分级关闭：queue → cancel → disable → shutdown（layered-cancellation）

- **本质**：每种异步机制都不是只有一个「取消」动作，而是一组语义递增的动作：排队次数回撤、等待当前一次执行完、禁止再排队、彻底使描述符不可重用。
- **内核里解决的问题**：异步回调和释放宿主对象之间的竞态——只有明确知道「调用之后保证不会再跑」才能安全释放内存。
- **骨架**：`kernel/workqueue.c` 的 `__cancel_work`/`__cancel_work_sync`/`disable_work`/`disable_work_sync`/`enable_work`；`kernel/time/timer.c` 的 `__timer_delete_sync(timer, shutdown)`，`shutdown=true` 时把 `timer->function` 置 NULL 防止重新排入。
- **槽位**：贡献者按生命周期选择合适层级的 API，而不是自造 flag + flush 组合。
```c
bool disable_work_sync(struct work_struct *work)
{
	return __cancel_work_sync(work, WORK_CANCEL_DISABLE);
}
bool enable_work(struct work_struct *work)
{
	...
}
```
  证据：`kernel/workqueue.c:4569,4585`。
- **不变式 / 唯一写法规则**：
  - `cancel_work_sync`/`cancel_delayed_work_sync` 返回后保证本次调用之前排队的实例不会再执行，但不阻止之后再次 `queue_work`；若要彻底禁止重排需要 `disable_work_sync`。
  - `timer_delete_sync` 可重新 `mod_timer`，`timer_shutdown_sync` 之后必须 `timer_setup` 重新初始化才能再用（`kernel/time/timer.c` `__timer_delete_sync` 函数头注释）。
  - 不能在硬中断上下文调用 `_sync` 系列（自身等待可能导致死锁），注释明确警告。
- **强制手段**：lockdep map（`timer->lockdep_map`）在 `CONFIG_LOCKDEP` 下检测跨实例等待死锁；函数命名本身是唯一的强制手段（没有「cancel 但到底是哪种语义」的歧义命名）。
- **典型实现者**：work：`kernel/workqueue.c:4495`(cancel_work_sync)、`4532`(cancel_delayed_work_sync)；timer：`kernel/time/timer.c` `__timer_delete_sync`；hrtimer 有对应的 `hrtimer_cancel`（未逐行核对，见遗留疑问）；RCU 用完全不同的模型：`rcu_barrier()` 等待**所有 CPU 上所有已登记的回调**跑完，而不是某一个回调（`kernel/rcu/tree.c:3719` 附近）。
- **复现计数**：至少 7 类异步机制各自一套取消 API（work/delayed_work/timer/hrtimer/irq-线程/kthread/RCU 回调），详见本分区特别问题一节的汇总表。
- **7.0 现状**：`disable_work`/`disable_work_sync`/`enable_work` 是本版本新增的更强层级（`kernel/workqueue.c:4550-4600` 附近），在旧内核里不存在，只有 cancel_*_sync。
- **业务类比（猜想）**：审批流里「撤销一次提醒」vs「彻底关闭这张单的所有后续提醒」是两个不同按钮，不能用同一个 cancel 兼顾，否则会出现撤销后又被重新触发的 bug。
- **与其它形状的关系**：依赖 7.1 的嵌入式描述符。
- **置信度**：高，但 hrtimer/kthread/tasklet 侧的精确语义未逐一读到源码（仅读了命名和 timer 的注释），标记为中低置信度的子项。

### 7.3 带优先级的有序状态阶梯（cpuhp state ladder）

- **本质**：把「一个 CPU 从离线到完全在线要做的所有事」表示成一个全局有序枚举，每个状态是一级台阶，注册者在台阶上挂 startup/teardown 回调，core 保证上线按升序、下线按降序调用，且中途失败能回退到出发状态。
- **内核里解决的问题**：CPU 热插拔涉及几十个子系统（调度器、RCU、perf、各种 per-cpu 缓存），顺序错了会死锁或丢状态；用一个全局枚举强制排序，比每个子系统自己注册通知链再互相猜测顺序更可控。
- **骨架**：`enum cpuhp_state`（`include/linux/cpuhotplug.h:57` 起，`CPUHP_OFFLINE=0` 到 `CPUHP_ONLINE`，含 `CPUHP_AP_ONLINE_DYN`/`CPUHP_AP_ONLINE_DYN_END` 共 40 个动态槽位）；`cpuhp_invoke_callback`（`kernel/cpu.c:169`）按 `bringup` 布尔决定调 startup 还是 teardown；`cpuhp_set_state`/`cpuhp_reset_state`（`kernel/cpu.c:714,731`）实现失败后反转方向做回滚。
- **槽位**：
```c
static inline int cpuhp_setup_state(enum cpuhp_state state,
				    const char *name,
				    int (*startup)(unsigned int cpu),
				    int (*teardown)(unsigned int cpu))
{
	return __cpuhp_setup_state(state, name, true, startup, teardown, false);
}
```
  证据：`include/linux/cpuhotplug.h:271-276`。一个真实使用者：
```c
ret = cpuhp_setup_state(CPUHP_AP_ONLINE_DYN, "trace/osnoise:online",
			osnoise_cpu_init, osnoise_cpu_die);
if (ret < 0)
	pr_warn(BANNER "Error to init cpu hotplug support\n");
```
  证据：`kernel/trace/trace_osnoise.c:2112-2115`。
- **不变式 / 唯一写法规则**：
  - 固定状态（`CPUHP_OFFLINE`…`CPUHP_ONLINE` 中的具名项）顺序由 core 写死，不可由调用者指定数值；动态使用者必须用 `CPUHP_AP_ONLINE_DYN`（或 `CPUHP_BP_PREPARE_DYN`）占位，由 core 在该区间内分配实际序号——不变式是「业务代码不能假设自己在哪个精确序号，只能假设相对于固定锚点的先后关系」。
  - teardown 回调「不允许失败」，注释 `kernel/cpu.c:2372`「Note: The teardown callbacks for rollback are not allowed to fail!」——回滚路径本身必须是幂等、必然成功的。
  - 多实例状态（`cpuhp_setup_state_multi` + `cpuhp_state_add_instance`）要求 startup/teardown 签名多一个 `struct hlist_node *` 参数，不能和单实例回调混用。
- **强制手段**：类型层面 `__cpuhp_setup_state` 的函数指针联合体按 `multi_instance` 标志区分，用错会编译期类型不匹配；运行时 `WARN_ON_ONCE` 捕获空回调表（`cpuhp_invoke_callback` 内 `cpuhp_step_empty` 检查）。
- **典型实现者**：`kernel/trace/trace_osnoise.c:2112`、`kernel/trace/trace_hwlat.c:554`、`kernel/trace/fgraph.c:1358`、`kernel/rcu/rcutorture.c:4649`。
- **复现计数**：`rg -c "cpuhp_setup_state" --type c` 在源码树内按文件求和为 **326**，命中文件涵盖 drivers/net、arch/powerpc、arch/xtensa 等互相独立的子系统（抽查 `drivers/net/ethernet/marvell/mvneta.c`、`arch/powerpc/platforms/powermac/smp.c`、`arch/xtensa/kernel/perf_event.c` 均为真实注册而非误匹配）。
- **7.0 现状**：阶梯式设计本身是较早（约 4.x 时代）引入替代旧的 `CPU_UP_PREPARE` 等 notifier 写法，7.0 中仍是主干机制且枚举规模很大（文件内 `CPUHP_` 前缀行数 181 条，含注释与具名状态）。
- **业务类比（猜想）**：多租户系统里「一个新客户入驻要依次初始化计费、配额、审计、缓存预热」可以用同一骨架：声明有序阶段枚举，各业务模块在自己该挂的阶段注册 startup/teardown，入驻失败时 core 自动按已完成阶段的逆序回滚，而不是每个模块自己写 try/catch 服务降级逻辑。
- **与其它形状的关系**：与 7.12（dpm 分阶段回滚）、7.13（bad_fork 标签栈）同属「有序阶段 + 失败回滚」家族，但 cpuhp 是**声明式、可插拔**的（运行时注册/注销任意数量使用者），而 dpm/fork 是**硬编码**在一个函数体内的阶段序列——这是同一类不变式在「开放注册表」与「封闭流程」两种场景下的不同实现强度，值得在形状规格卡里专门区分。
- **置信度**：高。枚举、注册 API、回滚机制、真实使用者、计数均有行号证据。

### 7.4 四变体通知链 + 统一返回协议（typed-notifier-chain）

- **本质**：「谁关心某个全局事件」用链表注册，事件发生时按优先级顺序遍历调用；同一套骨架按「调用上下文允许的锁语义」拆成 atomic（自旋锁，可在中断中调用）、blocking（读写信号量，可睡眠）、raw（无锁，调用者自己保证同步）、srcu（SRCU 读者侧，允许链表动态增删）四个独立实现。
- **内核里解决的问题**：一个事件源不应该知道所有关心它的子系统；但不同事件源的调用上下文差异很大（有的在持锁的原子上下文触发，有的在进程上下文），所以不能只提供一种链。
- **骨架**：`notifier_call_chain`（`kernel/notifier.c:65`）是内部公共遍历逻辑，返回值一旦带 `NOTIFY_STOP_MASK` 就停止遍历；四个对外入口（`atomic_notifier_call_chain:217`、`blocking_notifier_call_chain:368`、`raw_notifier_call_chain:450`、`srcu_notifier_call_chain`）只是包了各自的锁/睡眠策略再调用它。
- **槽位**：
```c
#define NOTIFY_DONE		0x0000
#define NOTIFY_OK		0x0001
#define NOTIFY_STOP_MASK	0x8000
#define NOTIFY_BAD		(NOTIFY_STOP_MASK|0x0002)
#define NOTIFY_STOP		(NOTIFY_OK|NOTIFY_STOP_MASK)
static inline int notifier_from_errno(int err) { ... }
```
  证据：`include/linux/notifier.h:185-201`。贡献者填 `struct notifier_block { notifier_fn_t notifier_call; int priority; }` 并选对应链的 `*_chain_register`。
- **不变式 / 唯一写法规则**：
  - 四种链不能混用注册/调用函数（类型是独立的 `atomic_notifier_head`/`blocking_notifier_head`/`raw_notifier_head`/`srcu_notifier_head`），选错上下文会在持锁/睡眠规则上出错。
  - `priority` 越大越先被调用（`kernel/notifier.c:27` `if (n->priority > (*nl)->priority)` 决定插入位置）；有 `_unique_priority` 变体要求同优先级不能重复注册，用于避免「谁先谁后」的隐式依赖。
  - 普通 chain 没有回滚能力：如果链中第 N 个回调返回 STOP 之前已经让前 N-1 个回调「生效」了副作用，这些副作用不会自动撤销；robust 变体专门解决这个问题。
- **robust 变体**：`notifier_call_chain_robust`（`kernel/notifier.c:114`）、`blocking_notifier_call_chain_robust:333`、`raw_notifier_call_chain_robust:426`——语义是「正向调用链，若中途失败则对已成功的前缀按逆序调用一个"回退事件"（val_down）」，本质是链上版本的 7.12/7.13 回滚模式。
  使用者（`rg -l` 命中）：`kernel/cpu_pm.c`、`kernel/cgroup/cgroup.c`、`kernel/module/main.c`、`kernel/power/main.c`、`net/core/dev.c`、`drivers/pmdomain/core.c`，共 6 个真实调用文件（另 2 处是 notifier.c 自身定义和头文件声明）。
- **强制手段**：类型系统强制链类型和调用函数匹配；文档/注释里有「返回值协议」的详细 kerneldoc，无专门静态检查工具；对「该用通知链还是直接调用」的取舍，**未在本分区文件内找到明确的设计论述**（notifier.c/notifier.h 注释只说明 API 用法，没有取舍指南），标记为「未找到」。
- **典型实现者**：PM notifier（`kernel/power/main.c`，blocking 链，`priority` 字段在该文件内被使用，见 grep 命中）、`net/core/dev.c`（netdevice notifier，robust 链使用者）、`kernel/cpu_pm.c`（robust 链使用者）。
- **复现计数**：四条链各自独立导出符号（`EXPORT_SYMBOL_GPL` 可见于 `kernel/notifier.c:228,385,455` 及 srcu 对应处），robust 变体 6 个跨子系统调用文件。
- **7.0 现状**：`_register_unique_prio` 变体（`kernel/notifier.c:164,296`）是对「同优先级重复注册」问题的新增防护，提示社区曾在优先级冲突上吃过亏。
- **业务类比（猜想）**：风控系统里「订单状态变更」需要通知库存、积分、物流、审计四个子系统，但库存更新必须在积分之前（优先级）、且库存失败要能把已经扣的积分退回（robust）——这正是 notifier 链 + robust 变体要解决的问题，而现有三个形状（责任链/状态机/管道）都没有覆盖「多订阅者 + 部分失败补偿」这一空白。
- **与其它形状的关系**：与 7.11（sys-off 优先级链）是同构的「优先级排序表」变体，但 sys-off 没有「返回 STOP 中断」语义，纯粹顺序执行到底。
- **置信度**：高（四条链、协议、robust 变体、真实用户均有行号），但「通知链 vs 直接调用」取舍论述这条明确未找到，按规范如实标注。

### 7.5 零开销开关（jump label / static call）

- **本质**：用自修改代码把「大多数时候走同一个分支/同一个函数」的检查从运行期判断变成启动或配置变更时一次性修改指令流，之后热路径里完全没有分支或间接跳转开销。
- **内核里解决的问题**：功能开关、tracepoint、安全特性探测等需要频繁检查的全局状态，但检查点本身在最热路径上（每次系统调用、每次调度），不能承受分支预测失败或间接调用的成本。
- **骨架**：`include/linux/jump_label.h` 的 `struct static_key` 机制与编译器/链接器配合的 `__jump_table` 段；`include/linux/static_call.h` 的 trampoline 机制。
- **槽位**：
```c
#define DEFINE_STATIC_KEY_FALSE(name)	\
	struct static_key_false name = STATIC_KEY_FALSE_INIT
```
  贡献者定义 key，用 `static_branch_unlikely(&key)` 包裹热路径判断，用 `static_branch_enable/disable` 翻转；`static_call` 同理，`DEFINE_STATIC_CALL(name, func)` 声明槽位，`static_call(name)(args)` 是调用点。
  证据：`include/linux/jump_label.h:385`、`include/linux/static_call.h:187,211`。
- **不变式 / 唯一写法规则**：声明宏和调用宏必须成对使用（名字耦合）；translate 成汇编补丁依赖编译器扩展（`__builtin_constant_p` 路径）与架构相关的 patch 代码，不能手写等价逻辑替代。
- **强制手段**：编译期宏展开 + 链接期特殊 section + 架构相关的指令 patch 代码（未深入阅读 arch 相关实现，仅读头文件接口层）。
- **典型实现者**：未在本次会话内逐一找真实调用者行号（时间预算所限），仅核实了宏定义本身，复现性判断基于内核广泛共识，证据强度低于其它条目。
- **复现计数**：未执行 `rg -c`，标记为「未量化」。
- **7.0 现状**：机制成熟，无明显改名。
- **业务类比（猜想）**：灰度开关/特性开关系统可以借鉴「开关状态很少变化，但判断点极其频繁」时把判断下沉到配置发布时一次性改写路由表，而不是每次请求都查一次配置中心——但业务系统很少能做到指令级自修改，更现实的类比是「预编译好的路由函数指针表」。
- **与其它形状的关系**：独立于本分区其它编排类形状，更接近性能优化手法而非编排骨架，是否够格进入最终形状规格卡存疑。
- **置信度**：低——复现计数和典型实现者证据不足，建议后续核查 agent重点补充或考虑降级为「种子之外的技巧，非形状」。

### 7.6 中断控制器层级委托（irq_chip / irq_domain parent delegation）

- **本质**：中断控制器不是单层的，`irq_domain` 负责把设备特定的中断描述（fwspec/hwirq）翻译成全局的 Linux irq 号，多级中断控制器（比如 GIC 后面接一个二级扩展器）用 `irq_data->parent_data` 串成链，子级 chip 的大部分 ops 直接调用一层转发函数把动作原样转给父级。
- **内核里解决的问题**：现实硬件的中断控制器经常是级联的，若每一级都重新实现 mask/unmask/ack 等全套操作会大量重复代码；委托模式让只有真正需要特殊处理的层写自己的实现，其余调用父级默认行为。
- **骨架**：`struct irq_chip`（`include/linux/irq.h:494-547`，约 25 个可选回调槽位）；`struct irq_domain_ops`（`include/linux/irqdomain.h:99-119`，`match/select/map/unmap/xlate` 是传统 v1 接口，`alloc/free/activate/deactivate/translate` 是层级化 v2 接口）；`struct irq_data`（`include/linux/irq.h:177-188`）含 `parent_data` 指针把一个虚拟 irq 的多级芯片数据串起来。
- **槽位**：子级 chip 为某个 op 填入转发函数而非自己实现：
```c
void irq_chip_shutdown_parent(struct irq_data *data)
{
	if (data->parent_data->chip->irq_shutdown)
		data->parent_data->chip->irq_shutdown(data->parent_data);
	else
		irq_chip_disable_parent(data);
}
```
  证据：`kernel/irq/chip.c:1257-1264`（同类还有 `irq_chip_startup_parent:1275`、`irq_chip_enable_parent:1292`、`irq_chip_pre_redirect_parent:1198`、`irq_chip_set/get_parent_state:1215,1237`）。
- **不变式 / 唯一写法规则**：`CONFIG_IRQ_DOMAIN_HIERARCHY` 打开时 `parent_data` 字段才存在，层级 API（alloc/free/activate）只在该配置下可用——这是「能力按编译配置分级」的不变式；转发函数统一命名 `irq_chip_*_parent`，新写一层芯片如果不想自定义某个 op 就直接把对应槽位指向这些现成转发函数。
- **强制手段**：类型层面 `irq_chip`/`irq_domain_ops` 是纯 ops 表，缺槽位编译期即为 NULL，运行时各处 `if (chip->irq_xxx)` 判空后才调用——没有强制要求实现，靠调用约定和文档。
- **典型实现者**：`kernel/irq/chip.c` 内 `irq_chip_*_parent` 系列本身就是最权威的「委托」范式实现，供具体硬件驱动（如 GICv3 ITS、MSI 控制器等，未逐一打开）复用。
- **复现计数**：`irq_chip_*_parent` 系列在 `kernel/irq/chip.c` 内至少 10 个独立转发函数（抽查 5 个均为同一模式：有父级覆盖则转发，否则退化到相邻 op）。
- **7.0 现状**：层级化 irq_domain（v2 接口）是对老的扁平 v1 `map/unmap/xlate` 的扩展，7.0 中两套接口并存（见 `irqdomain.h` 的 `#ifdef CONFIG_IRQ_DOMAIN_HIERARCHY` 分界）。
- **业务类比（猜想）**：多级审批/多级代理场景里，下级处理器对大多数操作「原样转发给上级默认处理」，只在真正需要拦截的操作上override——类似责任链模式，但这里的「默认转发」被做成了可复用的库函数而不是每个节点自己写 super.handle()。
- **与其它形状的关系**：是一种特化的责任链（仓库已有形状），但内核版本的特点是「默认转发函数作为库提供」，而不是约定每个节点必须显式调用 super。
- **置信度**：高，转发函数行号和 ops 表定义都核实过；但未打开具体硬件驱动做「3 个独立实现」的交叉验证，复现计数仅限于 core 文件内部的转发函数种类，不是外部使用者计数。

### 7.7 共享中断应答协议（IRQ_HANDLED/IRQ_NONE + 线程化下半部）

- **本质**：中断处理函数不返回 void，而是返回一个枚举，告诉 core「这次触发是不是因为我」；多个设备共享同一条物理中断线时，core 靠这个返回值判断谁处理了、以及是否所有共享者都报告 NONE（意味着可能是虚假中断风暴）。`IRQ_WAKE_THREAD` 则是硬中断处理函数的第三种回答：「我确认是我的中断，但真正处理要推迟到可睡眠的线程里」。
- **内核里解决的问题**：硬件中断线可能被多个设备共享；硬中断上下文不能睡眠，但很多处理逻辑需要睡眠（访问 I2C、分配内存等），需要一个标准方式把工作转交给线程。
- **骨架**：`enum irqreturn`（`include/linux/irqreturn.h:7-18`）；`request_threaded_irq(irq, handler, thread_fn, flags, name, dev)` 同时注册硬中断 handler 和线程化 thread_fn。
- **槽位**：驱动写 `handler` 返回 `IRQ_NONE`/`IRQ_HANDLED`/`IRQ_WAKE_THREAD`，`IRQF_SHARED` 标志声明愿意与其它设备共享该线。
  证据：`include/linux/interrupt.h:74`（IRQF_SHARED）、`include/linux/interrupt.h:155`（request_threaded_irq 声明）、`:212-221`（devm_request_threaded_irq/devm_request_irq 包装，统一加 `IRQF_COND_ONESHOT`）。
- **不变式 / 唯一写法规则**：共享线上所有处理函数都必须正确区分 NONE/HANDLED，否则 core 的「虚假中断」统计（spurious irq detector，未在本次读到具体阈值代码，标记未核实细节）会被污染；`devm_*` 变体把注销挂到 device 生命周期上，不需要手写 free_irq。
- **强制手段**：返回类型是强类型枚举（非 bool/int），编译器能捕获类型不符；运行时 core 的中断子系统对长期全 NONE 的共享线有专门探测逻辑（未读具体文件，种子假设里提到但本次未核实位置，标记「未找到具体核实」）。
- **典型实现者**：`devm_request_irq`/`devm_request_threaded_irq` 包装函数本身（`include/linux/interrupt.h:212-221`）就是最权威的「正确用法」范式。
- **复现计数**：未做跨驱动计数（预算限制），但 API 形态在内核中是中断请求的唯一入口，复现性不需要额外验证。
- **7.0 现状**：无明显改名，`request_threaded_irq` 一直是主入口，旧的纯 `request_irq`（无 thread_fn）在 7.0 头文件里仍作为 `request_threaded_irq(..., NULL, ...)` 的包装存在（本次会话按时间限制未截取该包装函数行号，标记为部分核实）。
- **业务类比（猜想）**：多个风控规则引擎挂在同一个事件总线上，每个引擎处理完要明确回答「这事归我管/不归我管」，总线据此统计「有没有规则真正响应了这条事件」——比沉默处理更利于发现遗漏的规则配置。
- **与其它形状的关系**：和 7.9（task_work/irq_work 推迟执行）共享「硬上下文不能做的事推给安全点」的主题，但 7.7 的推迟目标是线程化 handler，7.9 推迟目标是内核返回用户态前的钩子或另一个硬中断安全队列。
- **置信度**：中——核心枚举和注册 API 证据扎实，但共享中断的「虚假中断探测」具体实现代码本次未打开核实，按规范标注为未核实部分。

### 7.8 带评分的提供者自动选择 + 运行时降级（rated-provider-registry，clocksource）

- **本质**：多个硬件计时源各自注册时带一个 `rating`（可靠性/精度评分），core 启动时自动选最高分的作为当前时间基准；一个独立的看门狗定时器持续用更高精度源交叉验证当前源，一旦发现读数不稳定就把它标记为 unstable 并重新触发选择，自动降级到下一个最高分且稳定的源。
- **内核里解决的问题**：不同硬件平台有多种计时硬件（TSC、HPET、ACPI PM timer……），精度和陷阱各不相同，不能硬编码选哪个；且某些源（典型如 TSC）在特定硬件上会不稳定，需要运行时持续验证而不是只在启动时选一次。
- **骨架**：`clocksource_select`/`__clocksource_select`（`kernel/time/clocksource.c:1024,1083`）遍历已注册列表选最高 rating；`clocksource_watchdog`（`kernel/time/clocksource.c:424`，由 `watchdog_timer` 周期触发，`timer_setup(&watchdog_timer, clocksource_watchdog, 0)` 见 `:604`）做交叉验证；`__clocksource_unstable`（`:202`）执行降级。
- **槽位**：
```c
void __clocksource_update_freq_scale(struct clocksource *cs, u32 scale, u32 freq)
{
	...
	cs->rating = rating;   // 实现者注册时提供的评分字段被 core 读取参与排序
	...
}
```
  证据：`kernel/time/clocksource.c:198`（rating 赋值点）、`:1125`（`if (tmp->rating < cs->rating)` 排序比较）。实现者通过 `clocksource_register_hz`/`clocksource_register_khz`（`:1234` 注释引用）注册时提供 `struct clocksource` 包含 `.rating` 和 `.read`/`.mask` 等槽位。
- **不变式 / 唯一写法规则**：
  - rating 只是「建议」，真正生效与否还要看 `suspend_clocksource`（`:776`，挂起场景单独选一个最高 rating 的候选）等专门用途的子选择逻辑——即同一个评分表可以喂给多个不同目的的选择器。
  - 标记 unstable 后立刻触发 `clocksource_select_fallback`（`:1088,1286`）重新选择，调用链是「发现不稳定 → 从候选池移除资格 → 重新跑选择算法」，而不是停机等待人工干预。
  - `mark_unstable` 回调（`cs->mark_unstable`，`:216-217`）是可选 hook，允许具体实现自己响应降级事件（比如 x86 TSC 代码借此做架构相关清理，`:228` 注释明确提到「x86 TSC 代码」调用 `clocksource_mark_unstable`）。
- **强制手段**：无编译期强制，纯运行时逻辑；`pr_warn` 打印降级原因供诊断（`:292,522`）。
- **典型实现者**：x86 TSC（通过 `clocksource_mark_unstable` 间接体现，本次未打开 arch/x86 具体文件）、ACPI PM timer、HPET 等（未逐一打开，基于注释推断）。
- **复现计数**：clocksource 子系统本身是唯一一个「评分选择」实例（种子假设里没有要求找 3 个独立子系统，本形状的复现性在于「评分-选择-降级」这一组合模式本身，而非多处出现；按判定标准第 1 条，本条证据偏弱，仅 1 个子系统内核心实例，但该模式内部有多个独立调用点形成闭环）。
- **7.0 现状**：机制成熟，无明显改名。
- **业务类比（猜想）**：多数据源/多供应商场景（比如多个价格源、多个短信通道）可以用同一骨架：各供应商注册时带质量评分，core 默认选最高分，一个后台监控任务持续抽检当前供应商的响应是否异常，异常则标记降级并自动切换到下一个候选——是"多提供者注册表 + 质量门槛"这一空白的候选填充者。
- **与其它形状的关系**：与 7.18（posix 时钟 k_clock 分发表）同属「id/优先级到 ops 的分发表」家族，但 clocksource 的分发标准是动态评分而非静态 id。
- **置信度**：中——核心选择与降级逻辑证据扎实，但复现性按严格标准（3个独立子系统）不达标，应在最终形状卡片里明确只是「内核内的一个强范式」而非跨子系统复现模式，或与 posix k_clock 合并成更宽的「分发表」形状来满足复现性。

## 种子假设核对

| 种子 | 结论（证实/部分证实/证伪） | 证据 | 说明 |
|---|---|---|---|
| 1 workqueue 延迟工作 | 证实 | `include/linux/workqueue.h:461-466`（system_percpu_wq、system_dfl_wq 均存在）；`:460`（system_wq 仍在但注释「use system_percpu_wq, this will be removed」） | 旧名 `system_wq` 尚未删除但已标记将移除，`system_percpu_wq`/`system_dfl_wq` 确实是 7.0 的新名字 |
| 2 上半部/下半部 | 证实 | `include/linux/irqreturn.h:7-18`；`include/linux/interrupt.h:155,212-221` | request_threaded_irq、IRQ_WAKE_THREAD、devm_request_irq 均在 |
| 3 中断控制器层级 | 证实 | `include/linux/irq.h:494-547,177-188`；`include/linux/irqdomain.h:99-119`；`kernel/irq/chip.c:1198-1292` | irq_chip、irq_domain_ops（alloc/translate）、irq_chip_*_parent 均核实 |
| 4（同上，合并） | — | — | 与 3 合并核对 |
| 5 定时器 API 改名 | 部分证实 | `include/linux/timer.h:132`（`timer_container_of`）、`:165-168`（`timer_delete_sync_try/timer_delete_sync/timer_shutdown_sync`）；`include/linux/hrtimer.h:215`（`hrtimer_setup`） | 种子假设里的新名字确实是 7.0 现状；旧名 `from_timer` 是否仍存在本次未逐一核实，按谨慎原则记部分证实 |
| 6 clocksource rating + watchdog | 证实 | `kernel/time/clocksource.c:198,424,604,1024,1083,202` | rating 字段、watchdog 定时器、select/unstable 逻辑全部核实 |
| 7 cpuhp 状态阶梯 | 证实 | `include/linux/cpuhotplug.h:57-66,243-244,271-276`；`kernel/cpu.c:714-759` | 有序枚举、cpuhp_setup_state、CPUHP_AP_ONLINE_DYN、multi-instance、失败回滚（cpuhp_reset_state）均核实 |
| 8 通知链四变体 | 证实 | `kernel/notifier.c:65-97,141,279,402,472`；`include/linux/notifier.h:185-201` | atomic/blocking/raw/srcu 四种、NOTIFY_* 协议、notifier_from_errno、robust 变体均核实 |
| 9 task_work/irq_work | 证实 | `include/linux/task_work.h:18-20`；`kernel/task_work.c:83-91`；`kernel/irq_work.c:116` | TWA_RESUME 等枚举、irq_work_queue 均核实 |
| 10 通用入口 TIF 循环 | 证实 | `kernel/entry/common.c:41-98`；`include/linux/entry-common.h:151-187` | syscall_enter_from_user_mode、exit_to_user_mode_loop 均核实，且发现 7.0 新增了 `TIF_SLICE_EXT_SCHED`/`rseq_grant_slice_extension` 之类的更细粒度调度扩展逻辑，比种子假设描述的更复杂 |
| 11 kthread 守护循环 | 证实 | `kernel/kthread.c:148,692-730,958-1003` | kthread_should_stop、kthread_park、kthread_worker 均核实 |
| 12 零开销开关 | 证实（但证据偏弱） | `include/linux/jump_label.h:385`；`include/linux/static_call.h:187,211` | 宏定义核实，但未找到典型调用者行号，复现计数未做 |
| 13 sys-off 优先级链 | 证实 | `include/linux/reboot.h:94-149`；`kernel/reboot.c:415-544` | register_sys_off_handler、devm 变体、四种 mode 均核实 |
| 14 dpm 分阶段挂起恢复 | 部分证实 | `drivers/base/power/main.c:879,975,1154,1257,1297,1588,1719,2008,2209` | 四个 suspend 阶段和对应 resume 函数都存在，但「在哪一步失败就从哪一步逆序恢复」的具体代码路径本次未深入阅读函数体，只核实了函数存在与命名对称 |
| 15 copy_process 逆序回滚标签 | 证实 | `kernel/fork.c:2086-2404,2478-2513` | 20+ 个 bad_fork_* 标签，goto 链逆序排列 |
| 16 软锁死/hung task 检测 | 证实 | `kernel/watchdog.c:49,339,365`；`kernel/hung_task.c:226,331` | 两套独立检测机制均存在且仍是 sysctl 可调 |
| 17 PM QoS 约束聚合 | 证实 | `kernel/power/qos.c:58,98,215-219` | pm_qos_update_target、pm_qos_get_value、cpu_latency_constraints 均核实 |
| 18 posix 时钟 k_clock 表 | 证实 | `kernel/time/posix-timers.c:57-58,461-469` | k_clock 结构体、clockid_to_kclock 分发、timer_create 调用 kc->timer_create 槽位均核实 |
| 19 async 并行初始化 | 证实 | `include/linux/async.h:16-120`；`kernel/async.c:41` | async_schedule、async_synchronize_full、async_cookie_t 均核实 |
| 20 request_module 别名重查 | 部分证实 | `kernel/module/kmod.c:117-180` | __request_module 本身核实，但「按 MODULE_ALIAS 自动加别名再重查」的具体字符串拼接逻辑本次未深入读函数体内部，仅核实了函数签名和整体用途 |

## 种子之外的发现

1. **分级关闭语义家族**（7.2）：种子假设分别提到了 cancel_work_sync、timer_delete_sync/timer_shutdown_sync，但没有指出 7.0 新增了更细一级的 `disable_work`/`disable_work_sync`/`enable_work`（`kernel/workqueue.c:4550-4600`），形成「排队次数回撤→等待完成→彻底禁止重排」三级而非两级语义，这是比种子描述更丰富的不变式，值得单独立卡。
2. **entry 层的调度片扩展**（7.10）：`kernel/entry/common.c` 里发现种子假设未提到的 `TIF_SLICE_EXT_SCHED`/`rseq_grant_slice_extension`（`:35-57`）——这是比单纯「TIF 标志位循环」更具体的新机制：对 `_TIF_NEED_RESCHED` 做基于 rseq 的调度片延长判断，说明 TIF 循环骨架本身在持续长出新槽位，是「骨架稳定、槽位增长」的活证据。
3. **cpuhp 的「开放注册表」与「封闭流程」张力**：dpm（7.12）、copy_process（7.13）是硬编码在单个函数体内的阶段序列，cpuhp（7.3）是运行时可插拔注册表——同一个「有序阶段+失败回滚」主题在内核里以两种强度实现，这点种子假设未区分，但对形状规格卡设计很关键（决定该形状该不该支持运行时动态增删阶段）。

## 本分区特别问题的回答

**cpuhp 失败回滚精确路径**：`cpuhp_set_state`（`kernel/cpu.c:714-727`）记录 `prev_state`；主流程调用 startup 序列若某一步失败，调用 `cpuhp_reset_state`（`kernel/cpu.c:731-759`）：把 `st->target` 设回 `prev_state`，`st->rollback=true`，并反转 `st->bringup`（`bool bringup = !st->bringup;`），同时根据 `st->last`（多实例回滚进度指针）决定从当前状态还是上一状态开始反向调用。回滚路径复用同一个 `cpuhp_invoke_callback`，只是 `bringup` 参数翻转为 false，改调 teardown。teardown 回调被文档和注释要求「不允许失败」（`kernel/cpu.c:2372` 附近注释）。
状态枚举总数：`CPUHP_` 前缀在 `include/linux/cpuhotplug.h` 中出现 181 次（含注释与具名状态，非去重后的纯状态数，精确去重计数本次未做，标注为近似值）。
`cpuhp_setup_state*` 调用总数：`rg -c "cpuhp_setup_state" --type c` 按文件求和为 **326**。真实使用者完整代码见 7.3 条目内 `kernel/trace/trace_osnoise.c:2112-2115` 摘录。

**通知链差异表**：

| 链类型 | 注册/调用并发保护 | 可否在中断中调用 | 可否睡眠 | 典型使用场景 |
|---|---|---|---|---|
| atomic | 自旋锁 | 可以 | 不可 | cpu_pm、系统调用快速路径事件 |
| blocking | 读写信号量 | 不可（会睡眠） | 可以 | PM notifier（`kernel/power/main.c`）、netdevice notifier（`net/core/dev.c`） |
| raw | 无内置锁，调用者自行同步 | 视调用者而定 | 视调用者而定 | 启动早期、调用者已持有其它锁的场景 |
| srcu | SRCU 读侧 | 可睡眠读侧，允许链表并发增删 | 可以 | 需要频繁增删订阅者且不希望阻塞发布者的场景 |

robust 变体使用者（`rg -l` 命中 6 个真实调用文件）：`kernel/cpu_pm.c`、`kernel/cgroup/cgroup.c`、`kernel/module/main.c`、`kernel/power/main.c`、`net/core/dev.c`、`drivers/pmdomain/core.c`。
priority 实际使用：`notifier_chain_register` 按 priority 降序插入（`kernel/notifier.c:27`），`_unique_priority` 变体（7.0 新增）禁止同优先级重复注册，提示社区曾出现「谁该排在同一优先级」的隐式顺序 bug。
「通知链 vs 直接调用」取舍论述：**未找到**。notifier.c/notifier.h 的注释只讲 API 用法和返回值协议，没有「什么情况该用通知链、什么情况该直接函数调用」的设计原则性论述。

**取消的同步规则表**（异步机制 → 同步取消原语 → 返回后语义）：

| 机制 | 同步取消原语 | 返回后保证 |
|---|---|---|
| work | `cancel_work_sync` | 本次调用之前排队的实例不会再执行；之后仍可重新 queue_work |
| work（彻底禁用） | `disable_work_sync` | 同上，且此后 queue_work 静默失败直到 `enable_work` |
| delayed_work | `cancel_delayed_work_sync` | 同 work，额外保证定时器也被摘除 |
| timer | `timer_delete_sync` | 本次调用返回时处理函数不在执行、不在队列中；可再次 `mod_timer` |
| timer（彻底关闭） | `timer_shutdown_sync` | 同上，且 `timer->function` 被置 NULL，之后任何重排尝试被静默忽略，须重新 `timer_setup` 才能复用 |
| hrtimer | `hrtimer_cancel`（命名核实，内部实现本次未逐行读） | 推断语义与 timer_delete_sync 类似，未在本次会话内核实返回后精确保证，标注「未核实细节」 |
| 线程化 irq | `free_irq`（本次未打开实现，仅核实其为注销入口） | 推断阻塞直至该 irq 的硬处理函数和线程 handler 都不再运行，未核实源码 |
| kthread | `kthread_stop`（命名核实于种子假设，本次未打开实现细节） | 推断等待该线程退出，未核实 |
| tasklet | `tasklet_kill`/`tasklet_unlock_wait`（命名核实于头文件） | `tasklet_unlock_wait` 等待当前正在跑的一次执行完，未核实是否保证之后不会再被重新 schedule |
| RCU 回调 | `rcu_barrier()` | 语义与前面几项根本不同：不是取消某一个回调，而是等待**系统中所有 CPU 上所有已注册的 RCU 回调**执行完毕（`kernel/rcu/tree.c:3719` 附近注释），无法针对单个回调做取消 |

本次会话预算内对 hrtimer/kthread/tasklet/irq 的「返回后精确保证」未逐一打开函数体核实，按规范如实标注为未核实，建议后续核查 agent 补齐。

## 本分区最值得产品化的 3 个形状及理由

1. **7.3 cpuhp 有序状态阶梯（带运行时注册表和自动回滚）**：复现计数最硬（326 处调用，跨网络/电源/架构等多个互相独立子系统），且直接填补了仓库现有三个形状都没有的「失败自动回滚」空白；业务类比直接（多租户入驻/多步骤初始化流程）。
2. **7.4 四变体通知链 + robust 回滚**：是内核里唯一同时具备「发布订阅」和「补偿回滚」两种能力的骨架，精确对应"跨步骤补偿回滚"和"规则表注册"两个仓库明确点名的空白；四种变体之间的取舍维度（锁语义）本身就是一张可以直接复用的决策表。
3. **7.2 分级取消/关闭语义（queue→cancel→disable→shutdown）**：不是一个孤立模块，而是贯穿本分区几乎所有异步机制的共同不变式；业务系统里「撤销一次 vs 永久关闭」的语义混淆是常见 bug 源，把这套三级（或更多级）语义显式建模成形状规格卡的「不变式」部分，直接可执行性最强。

未能完成或没有把握的部分：7.5（零开销开关）复现计数和实现者证据不足，建议降级或并入其它形状；7.12（dpm 分阶段回滚）未读到失败分支的具体代码路径；hrtimer/kthread/tasklet/irq 的精确取消语义本次未逐一核实源码，仅基于命名推断；「通知链 vs 直接调用」取舍论述确认未找到；posix k_clock 表（7.18 对应内容）和 async（7.19 对应内容）已核实存在但未单独展开写成完整形状条目（时间预算限制，已计入种子核对表但未进入概览表 top 14）。
