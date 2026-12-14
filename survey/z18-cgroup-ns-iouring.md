# Zone 18：cgroup、命名空间、io_uring、进程生命周期、IPC、printk

> 范围：kernel/cgroup/*、include/linux/cgroup*.h、nsproxy/pid_namespace/user_namespace/ucount/nsfs、fork/exit/pid/pidfs、io_uring/*、ipc/*、kernel/printk/*、kernel/dma/*、kernel/liveupdate/*
> 实际读过的核心文件：kernel/cgroup/cgroup.c（局部）、kernel/cgroup/rstat.c、kernel/cgroup/freezer.c、kernel/cgroup/pids.c、include/linux/cgroup-defs.h、include/linux/cgroup_subsys.h、kernel/nsproxy.c、kernel/ucount.c、include/linux/ns_common.h、include/linux/proc_ns.h、kernel/fork.c（局部）、kernel/pid.c（局部）、fs/pidfs.c（局部）、io_uring/opdef.h、io_uring/opdef.c（局部）、io_uring/io_uring.c（局部）、io_uring/cancel.c（局部）、io_uring/rsrc.c（局部）、ipc/util.c、ipc/msg.c/sem.c/shm.c（局部）、kernel/printk/printk_ringbuffer.c/.h、kernel/printk/nbcon.c（局部）、include/linux/dma-map-ops.h、kernel/dma/mapping.c（局部）、kernel/liveupdate/*.h、include/linux/liveupdate.h、mm/memfd_luo.c（局部）、Documentation/admin-guide/cgroup-v2.rst（局部）、Documentation/core-api/liveupdate.rst

## 概览表

| # | 形状实例 | 一句话本质 | 最强证据 | 复现计数 | 置信度 |
|---|---|---|---|---|---|
| 18.1 | 控制器 ops 表（cgroup_subsys） | 声明式回调表 + X-macro 注册驱动一族相似子系统 | include/linux/cgroup-defs.h:772-849 | `rg -c "SUBSYS\(" include/linux/cgroup_subsys.h` = 15 | 高 |
| 18.2 | 三段式迁移协商（can_attach/cancel_attach/attach） | 全体表决通过才提交，任一失败回滚已表决者 | kernel/cgroup/cgroup.c:2693-2774 | 该函数内 3 个阶段循环各 1 处，加 pids/freezer/cpuset 等多个实现者 | 高 |
| 18.3 | css 四阶段生命周期 + 引用计数状态机 | alloc→online→（kill→offline）→release→free，percpu_ref 驱动 | kernel/cgroup/cgroup.c:5559-5781 | 全部 ~15 个控制器共用同一状态机 | 高 |
| 18.4 | 声明式接口文件表（cftype[]） | 一行一个文件，分 dfl/legacy 两套 | include/linux/cgroup-defs.h:686-751 | `rg -c "static struct cftype" kernel/cgroup/*.c` = 6 | 高 |
| 18.5 | 层级计数 + 失败回滚（ucount） | 沿 ns 链逐级加，碰上限回滚已加部分 | kernel/ucount.c:214-235 | inc_ucount 被 fork/exec 等多处调用 | 高 |
| 18.6 | nsproxy + proc_ns_operations 表 | task 携带的 ns 指针集合，统一 get/put/install/owner 接口 | include/linux/proc_ns.h:17-25 | 10 个 `extern const struct proc_ns_operations` 实例 | 高 |
| 18.7 | setns 三段式（prepare/validate/commit） | 先准备资源，再逐个校验安装，最后一次性提交 | kernel/nsproxy.c:348-561 | 单一函数内按 ns 类型展开 7 次 validate_ns 调用 | 高 |
| 18.8 | io_uring opdef 声明式操作表 | 每个 opcode 一行位域 + prep/issue 函数指针，冷热数据分表 | io_uring/opdef.h:7-53，io_uring/opdef.c（IORING_OP_READV 两张表） | 66 个 opcode（IORING_OP_LAST=66） | 高 |
| 18.9 | issue 逐级降级（非阻塞→poll→io-wq） | 先尝试内联非阻塞执行，EAGAIN 则武装 poll，仍不行丢线程池 | io_uring/io_uring.c:1602-1625 | 该函数是所有 66 个 opcode 的共同提交路径 | 高 |
| 18.10 | 完成经 task_work 回提交者上下文 | 任何完成路径最终都转成 task_work 在 submitter 任务里跑 | kernel/fork.c 无关；io_uring/io_uring.c:918-919,995-996,1051,1057,1261 | 5+ 处调用点 | 高 |
| 18.11 | SysV IPC ipcget 模板 + kern_ipc_perm 公共头 | get-or-create 模板方法，三个子系统各填 ops | ipc/util.c:670-677，ipc/msg.c:301/312，ipc/sem.c:605/621，ipc/shm.c:831/844 | 3/3 子系统复用 | 高 |
| 18.12 | printk 无锁环形缓冲描述符状态机 | reserved→committed→finalized→reusable，CAS 驱动 | kernel/printk/printk_ringbuffer.h:121-137，.c:1617-1835 | 状态常量在 ringbuffer 全文件反复使用 | 高 |
| 18.13 | nbcon 优先级抢占式控制台所有权 | NONE<NORMAL<EMERGENCY<PANIC，安全点交接/强制接管 | include/linux/console.h:248-253，kernel/printk/nbcon.c:221-243 | 单一机制覆盖全部 nbcon 驱动 | 中 |
| 18.14 | pidfd 稳定句柄 | fd 取代可复用的 pid 数字，内核侧注册到 pidfs | kernel/pid.c:647-703，fs/pidfs.c:947 | pidfd_open/clone(CLONE_PID)/waitid 等多路径共用 | 中 |

## 形状实例

### 18.1 控制器 ops 表（cgroup subsys）

- **本质**：core 定义统一的生命周期/迁移/fork 回调表，每个控制器只填自己关心的回调；未实现的回调跳过。
- **内核里解决的问题**：让 CPU、内存、IO、PID、冻结器等几十个互不相关的资源控制器共享同一套 cgroup 树管理、文件系统接口和迁移协议，core 不需要为每个控制器写专门代码。
- **骨架**（core 持有什么）：`struct cgroup_subsys` 的字段顺序、调用时机、锁（cgroup_mutex）完全由 `kernel/cgroup/cgroup.c` 决定，贡献者无法改变调用顺序。证据 `include/linux/cgroup-defs.h:772-795`。
- **槽位**（贡献者填什么）：
```c
struct cgroup_subsys {
	struct cgroup_subsys_state *(*css_alloc)(struct cgroup_subsys_state *parent_css);
	int (*css_online)(struct cgroup_subsys_state *css);
	void (*css_offline)(struct cgroup_subsys_state *css);
	void (*css_released)(struct cgroup_subsys_state *css);
	void (*css_free)(struct cgroup_subsys_state *css);
	void (*css_reset)(struct cgroup_subsys_state *css);
	void (*css_killed)(struct cgroup_subsys_state *css);
	void (*css_rstat_flush)(struct cgroup_subsys_state *css, int cpu);
	int (*can_attach)(struct cgroup_taskset *tset);
	void (*cancel_attach)(struct cgroup_taskset *tset);
	void (*attach)(struct cgroup_taskset *tset);
	int (*can_fork)(struct task_struct *task, struct css_set *cset);
	void (*cancel_fork)(struct task_struct *task, struct css_set *cset);
	void (*fork)(struct task_struct *task);
	void (*exit)(struct task_struct *task);
	void (*release)(struct task_struct *task);
	void (*bind)(struct cgroup_subsys_state *root_css);
```
  证据 `include/linux/cgroup-defs.h:772-795`。
- **不变式 / 唯一写法规则**：
  - 注册表通过 X-macro 展开：`#include <linux/cgroup_subsys.h>` 配合不同 `SUBSYS(x)` 定义，生成枚举、`cgroup_subsys[]` 指针数组、`cgroup_subsys_name[]`、static key 数组。证据 `kernel/cgroup/cgroup.c:155-183`，`include/linux/cgroup-defs.h:42-43`，`include/linux/cgroup_subsys.h:12-77`。
  - `implicit_on_dfl`/`threaded` 两个位域互相约束：隐式控制器必须是 threaded（注释写明），由评审/静态断言保证。证据 `include/linux/cgroup-defs.h:797-822`。
  - 每个回调只能在 cgroup_mutex 持有期间被调（`lockdep_assert_held`）。证据 `kernel/cgroup/cgroup.c:5709,5736,5759`。
- **强制手段**：类型系统（函数指针签名）；`lockdep_assert_held`；`WARN(strlen(...) > MAX_CGROUP_TYPE_NAMELEN)`（cgroup.c:6406）；维护者评审（头文件注释 "DO NOT ADD ANY SUBSYSTEM WITHOUT EXPLICIT ACKS"）。
- **典型实现者**：`kernel/cgroup/pids.c:449`（pids_cgrp_subsys）、`kernel/cgroup/freezer.c`（通过 cgroup.c 内置回调）、`kernel/cgroup/misc.c`。
- **复现计数**：`rg -c "SUBSYS\(" include/linux/cgroup_subsys.h` = 15（抽查 cpu/memory/pids/misc/dmem 均为合法行，非注释误匹配）。
- **7.0 现状**：新增 `css_killed` 回调（旧版本没有，对应新增的「kill」阶段，见 18.3）；新增 `css_local_stat_show`；dmem 控制器是新增子系统。
- **业务类比（猜想）**：审批/工作流引擎里"业务对象生命周期钩子表"——例如订单状态机的 onCreate/onApprove/onReject/onClose，由引擎在固定时机调用，业务只填函数体。可以填补仓库现有形状里"对象生命周期"的空白。
- **与其它形状的关系**：18.1 的骨架调用点驱动 18.2（迁移）与 18.3（css 生命周期）；18.4（cftype）是同一子系统声明的另一半（数据不是行为）。
- **置信度**：高。回调表字段、X-macro、锁断言均在本次会话中直接读到并给出行号。

### 18.2 三段式迁移协商（can_attach / cancel_attach / attach）

- **本质**：把"多个独立控制器对同一次迁移表决"变成事务：先问一遍 can_attach，全部同意才真正迁移并 attach，中途任何一个拒绝就对已经问过的控制器调 cancel_attach 回滚。
- **内核里解决的问题**：一次 `cgroup.procs` 写入可能同时影响 cpu/memory/pids/devices 等多个控制器，缺一个控制器拒绝就必须保证整体操作是原子的（要么全成功，要么谁都不受影响）。
- **骨架**：`cgroup_migrate_execute()` 固定了三个阶段的循环顺序和失败分支跳转。证据 `kernel/cgroup/cgroup.c:2693-2774`。
- **槽位**：
```c
	if (tset->nr_tasks) {
		do_each_subsys_mask(ss, ssid, mgctx->ss_mask) {
			if (ss->can_attach) {
				tset->ssid = ssid;
				ret = ss->can_attach(tset);
				if (ret) {
					failed_ssid = ssid;
					goto out_cancel_attach;
				}
			}
		} while_each_subsys_mask();
	}
	/* ...commit point... */
	if (tset->nr_tasks) {
		do_each_subsys_mask(ss, ssid, mgctx->ss_mask) {
			if (ss->attach) {
				tset->ssid = ssid;
				ss->attach(tset);
			}
		} while_each_subsys_mask();
	}
```
  证据 `kernel/cgroup/cgroup.c:2701-2756`。
- **不变式 / 唯一写法规则**：
  - 回滚只处理已经问过的控制器（`if (ssid == failed_ssid) break;`），不会反向调用尚未问到的控制器的 cancel_attach。证据 `kernel/cgroup/cgroup.c:2761-2771`。
  - 实际的任务迁移（`css_set_move_task`）发生在 can_attach 全部通过之后、attach 调用之前的"commit point"，注释明确标注"There are no failure cases after here"。证据 `kernel/cgroup/cgroup.c:2715-2719`。
  - pids 控制器自己内部也是同一模式：`pids_can_attach`（200 行）失败即 `pids_cancel_attach`（225 行）撤销预先的 charge。证据 `kernel/cgroup/pids.c:200,225`。
- **强制手段**：注释约束 + 代码结构（没有自动化检查，纯 core 控制流约束）；`cgroup_lock()`/`cgroup_mutex` 保证单线程执行该序列。
- **典型实现者**：`kernel/cgroup/pids.c:200-241`（pids_can_attach/pids_cancel_attach）；cpuset、cpu 控制器在树外（本分区未展开读）。
- **复现计数**：核心函数 1 处，加至少 1 个控制器级（pids）完整复现，结构相同。
- **7.0 现状**：与旧内核记忆一致，未改名。
- **业务类比（猜想）**：跨服务的两阶段提交/Saga："先问全部参与方能否执行（can_attach），全部同意后提交，任一拒绝则对已问过的参与方发补偿（cancel_attach）"——直接对应仓库作者形状里空白的"跨步骤的补偿回滚"。
- **与其它形状的关系**：依赖 18.1 的回调表；`pids_can_fork`/`cancel_fork`（18.?）是同一思想用在 fork 而非 attach 上。
- **置信度**：高。

### 18.3 css 四阶段生命周期 + 引用计数状态机

- **本质**：css（cgroup_subsys_state）的创建到销毁被切成 alloc→online→kill→offline→release→free 六个函数、四个"阶段"，用 percpu_ref 的可见性做阶段触发器。
- **内核里解决的问题**：css 可能在 RCU 读端被并发访问，必须保证"下线后不可见"和"没有并发访问后才能真正释放"分离成两个互不阻塞的事件，避免下线期间长时间持锁。
- **骨架**：`kernel/cgroup/cgroup.c:5555-5781` 的长注释明确写出四个阶段：
  1. kill_css() 启动销毁，关闭 percpu_ref；
  2. percpu_ref 确认在所有 CPU 上都已"killed"后调用 offline_css()（在 `css_killed_work_fn`，6052-6060 行）；
  3. percpu_ref 归零后 `css_release()` 调度 RCU 回调；
  4. RCU 宽限期后 `css_free_rwork_fn()` 真正释放。
  证据 `kernel/cgroup/cgroup.c:5559-5578,5579-5781,6052-6076`。
- **槽位**：`ss->css_online`/`css_offline`/`css_released`/`css_free` 四个可选回调分别在对应阶段被调用（`online_css` 5731 行，`offline_css` 5755 行，`css_release_work_fn` 5648 行调 css_released，`css_free_rwork_fn` 5594 行调 css_free）。
- **不变式 / 唯一写法规则**：
  - online 成功后才设置 `CSS_ONLINE` 标志并发布到 `cgrp->subsys[]`（`rcu_assign_pointer`），失败则不发布——"对外发布必须是最后一步"。证据 `kernel/cgroup/cgroup.c:5738-5751`。
  - 父 css 的 `nr_descendants`/`nr_dying_subsys` 计数随子 css online/offline 精确加减，WARN_ON_ONCE 校验归零。证据 `kernel/cgroup/cgroup.c:5659`。
  - 父节点不能先于子节点释放：`css_free_rwork_fn` 注释明确此约束。证据 `kernel/cgroup/cgroup.c:5773-5776`。
- **强制手段**：`lockdep_assert_held(&cgroup_mutex)`（5709,5736,5759 行）；`WARN_ON_ONCE`；percpu_ref 的类型化 API 本身防止跳过可见性确认。
- **典型实现者**：所有 cgroup 控制器共用此状态机，不需要各自实现；pids 只需填 `pids_css_free`（pids.c:91）。
- **复现计数**：该状态机只有一份实现，但被 15 个 SUBSYS 复用，等价于 15 次复现。
- **7.0 现状**：`css_killed` 回调和 `css_killed_work_fn` 是本次在源码中确认存在的新阶段（旧内核印象中只有 online/offline/released/free 四回调，没有显式 "killed" 回调）；`css_local_stat_show` 也是新增。
- **业务类比（猜想）**：对象生命周期管理器——草稿→发布→下线确认→归档删除，四个阶段用不同的"确认可见性消失"的机制保证不会在下线中途被外部引用。可填补仓库空白"对象生命周期"。
- **与其它形状的关系**：18.1 回调表的调用时机骨架就是本条；18.2 的迁移在 css online 状态下才发生。
- **置信度**：高。

### 18.4 声明式接口文件表（cftype[]）

- **本质**：控制器用一个数组声明自己在 cgroupfs 里暴露哪些文件、用什么读写函数，分 `dfl_cftypes`（v2）和 `legacy_cftypes`（v1）两套。
- **内核里解决的问题**：避免每个控制器手写 kernfs 的文件创建/销毁/权限代码，文件新增只需加一行声明。
- **骨架**：`struct cftype` 字段 + 自动注册逻辑（`ss->cfts`、`cgroup_subsys.css_idr` 等）由 core 管理。证据 `include/linux/cgroup-defs.h:686-751,841-848`。
- **槽位**：`name`、`flags`、`seq_show`/`write`/`read_u64`/`write_u64` 等，示例：
```c
static struct cftype pids_files[] = {
	{
		.name = "max",
		.write = pids_max_write,
		.seq_show = pids_max_show,
	},
	...
};
```
  （实际行号：`kernel/cgroup/pids.c:390-422` 定义 `pids_files`/`pids_files_legacy`）
- **不变式 / 唯一写法规则**：数组以 name 长度为 0 的条目结尾（注释 "Zero length string indicates end of cftype array"，cgroup-defs.h:689）；`seq_start/seq_next/seq_stop` 要么全实现要么全不实现（注释 "implement all or none"，cgroup-defs.h:735）。
- **强制手段**：注册时遍历查找终止符的代码隐式依赖该约定；代码审查；没有发现编译期静态检查。
- **典型实现者**：`kernel/cgroup/pids.c:390,422`、`kernel/cgroup/misc.c`、`kernel/cgroup/freezer.c`（本分区未逐一全读）。
- **复现计数**：`rg -c "static struct cftype" kernel/cgroup/*.c` = 6（抽查 pids.c 两处为 dfl/legacy 两套，非误匹配）。
- **7.0 现状**：无明显变化。
- **业务类比（猜想）**：声明式 REST 资源表——一行声明一个字段/端点的读写回调，避免手写路由样板代码。
- **与其它形状的关系**：与 18.1 共同构成控制器"声明行为 + 声明数据"两张表。
- **置信度**：高。

### 18.5 层级计数 + 失败回滚（ucount）

- **本质**：资源计数沿 user namespace 链逐级累加，一旦某一级超过上限就把已经加过的祖先级全部减回去，保证操作要么对所有层级生效、要么对任何层级都不生效。
- **内核里解决的问题**：嵌套 user namespace 里某类资源（进程数、inotify watch 数等）既要在当前 ns 内限流，也要被上级 ns 的更严格上限约束，必须原子化判断整条链。
- **骨架**：`inc_ucount`/`dec_ucount` 的遍历顺序（子→父）和失败回滚范围完全由 core 固定。
- **槽位（实际摘录，<15 行）**：
```c
struct ucounts *inc_ucount(struct user_namespace *ns, kuid_t uid,
			   enum ucount_type type)
{
	struct ucounts *ucounts, *iter, *bad;
	struct user_namespace *tns;
	ucounts = alloc_ucounts(ns, uid);
	for (iter = ucounts; iter; iter = tns->ucounts) {
		long max;
		tns = iter->ns;
		max = READ_ONCE(tns->ucount_max[type]);
		if (!atomic_long_inc_below(&iter->ucount[type], max))
			goto fail;
	}
	return ucounts;
fail:
	bad = iter;
	for (iter = ucounts; iter != bad; iter = iter->ns->ucounts)
		atomic_long_dec(&iter->ucount[type]);
	put_ucounts(ucounts);
	return NULL;
}
```
  证据 `kernel/ucount.c:214-235`。
- **不变式 / 唯一写法规则**：`atomic_long_inc_below` 用 CAS 循环而非锁，保证单级判断与自增是原子的（`kernel/ucount.c:202-212`）；回滚范围严格是 `[ucounts, bad)`，不包含失败的那一级（它从未真正加成功）。
- **强制手段**：类型（`enum ucount_type`/`enum rlimit_type` 区分资源种类）；原子操作保证线程安全；无专门静态检查，纯 core 实现。
- **典型实现者**：fork/exec 路径中对 `UCOUNT_RLIMIT_NPROC`等计数的调用（本分区未逐一跟踪所有调用点）。
- **复现计数**：核心函数只有 1 份，但服务于内核里几乎所有命名空间资源限额（Documentation 提及 pid/mount/inotify 等多种 ucount_type）。
- **7.0 现状**：未见改名；`inc_rlimit_ucounts`/`inc_rlimit_get_ucounts` 是在相同文件内的派生变体（kernel/ucount.c:247,295）。
- **业务类比（猜想）**：多租户 SaaS 里"配额沿组织层级逐级检查"——子团队用量不能超过团队上限，团队用量不能超过公司上限，检查链条中任何一级超限都要把已经扣减的上级配额加回去。直接填补仓库空白"配额与背压"。
- **与其它形状的关系**：是 18.6（nsproxy/命名空间）体系里资源限额的实现基础。
- **置信度**：高。

### 18.6 nsproxy + proc_ns_operations 表

- **本质**：`nsproxy` 把一个任务携带的全部命名空间指针打包成一个写时复制对象；每种命名空间类型通过统一的 `proc_ns_operations` 表（get/put/install/owner/get_parent）接入 /proc 和 setns。
- **内核里解决的问题**：有 8+ 种命名空间类型（mnt/uts/ipc/pid/user/net/cgroup/time），fork/unshare/setns 等操作需要统一处理它们而不必为每种类型写专门分支。
- **骨架**：`struct proc_ns_operations` 的字段集合与调用约定由 core（nsfs、nsproxy）决定。证据 `include/linux/proc_ns.h:17-25`。
- **槽位**：每种命名空间导出一个 const 实例，如 `userns_operations`、`pidns_operations`（`include/linux/proc_ns.h:27-36`）。
- **不变式 / 唯一写法规则**：`nsproxy` 通过 `create_new_namespaces`/写时复制而非原地修改，保证 unshare 期间其他线程仍看到旧视图（本分区未展开行号，仅在 `kernel/nsproxy.c:87` 读到函数签名，未深入内部）。
- **强制手段**：类型系统（函数指针签名固定）；`__randomize_layout` 防止 KASLR 旁路攻击；无额外静态检查。
- **典型实现者**：`include/linux/proc_ns.h:27-36` 列出的 10 个命名空间操作表实例。
- **复现计数**：`grep -c "extern const struct proc_ns_operations"` = 10。
- **7.0 现状**：`get_parent` 字段、`ns_common` 大幅重构（新增 `ns_id`、`stashed`、`ns_unified_node`/`ns_owner_node`/`ns_owner_root` 等字段，见 `include/linux/ns_common.h:1-60`）——明显是新的全局命名空间树/所有者追踪基础设施，比旧内核的"仅 inum + refcount + ops"简单结构复杂得多。这是本分区发现的较大 7.0 新增点，值得单独深挖但本次未展开。
- **业务类比（猜想）**：多维度"上下文包"——请求上下文里同时携带租户、地域、灰度版本等多个维度视图，统一通过一张 ops 表做切换/安装。
- **与其它形状的关系**：18.7（setns）的 install 回调就是本条 ops 表里的槽位。
- **置信度**：中——ops 表本身证据扎实，但 `ns_common` 重构的细节（ns_tree、owner 追踪）本次未深入读，只是注意到字段差异。

### 18.7 setns 三段式（prepare / validate / commit）

- **本质**：把"切换当前任务的多个命名空间"分成准备资源、逐个校验安装、最终一次性提交三步，保证中途任何一步失败都不会让任务处于半切换状态。
- **内核里解决的问题**：`setns(2)` 一次可能同时请求切换 user/mnt/uts/ipc/pid/cgroup/net/time 共 8 种命名空间，必须保证操作的原子性（要么全部切换成功，要么保持原状）。
- **骨架**：`SYSCALL_DEFINE2(setns, ...)`（563 行）调用顺序固定为 `prepare_nsset` → `validate_nsset` → `commit_nsset`。证据 `kernel/nsproxy.c:348-561,563`。
- **槽位（实际摘录，validate 部分）**：
```c
static inline int validate_ns(struct nsset *nsset, struct ns_common *ns)
{
	return ns->ops->install(nsset, ns);
}
...
	if (flags & CLONE_NEWUSER) {
		ret = validate_ns(nsset, &user_ns->ns);
		if (ret)
			goto out;
	}
	if (flags & CLONE_NEWNS) {
		ret = validate_ns(nsset, from_mnt_ns(nsp->mnt_ns));
		if (ret)
			goto out;
	}
```
  证据 `kernel/nsproxy.c:380-500`。
- **不变式 / 唯一写法规则**：
  - 注释明确"The switch to the new set of namespaces occurs at the point of no return after installation of all requested namespaces was successful in commit_nsset()"——validate 阶段只读校验/临时结构安装，真正切换是 commit 阶段。证据 `kernel/nsproxy.c:385-391,520-528`。
  - commit 阶段按固定顺序处理：user ns 凭证提交 → fs_struct 根/pwd → IPC 退出信号量 → time ns 提交 → `switch_task_namespaces` 整体替换。证据 `kernel/nsproxy.c:529-561`。
- **强制手段**：函数命名与分段本身是约定；`ptrace_may_access` 做权限检查（nsproxy.c:409）；RCU + `task_lock` 保证读取目标任务 nsproxy 时的一致性快照。
- **典型实现者**：8 个 `CLONE_NEW*` 分支都复用同一 validate_ns 调用模板（nsproxy.c:448-508），prepare/commit 是单一实现。
- **复现计数**：validate_nsset 内部 7 次复用同一 `validate_ns()` 调用模板，视为 7 次槽位复现。
- **7.0 现状**：与种子假设基本一致，命名未变。
- **业务类比（猜想）**：多资源切换事务——"切换用户的组织/项目/地域上下文"时先逐一校验每个维度切换是否合法（prepare/validate），全部通过后才一次性提交生效（commit），避免切换到一半失败导致上下文错乱。
- **与其它形状的关系**：复用 18.6 的 `proc_ns_operations.install` 槽位。
- **置信度**：高。

### 18.8 io_uring opdef 声明式操作表

- **本质**：每个 io_uring 操作码（0~65）在两张并行表里各占一行——`io_issue_defs[]`（热路径位域 + prep/issue 函数指针）和 `io_cold_defs[]`（名字/cleanup/fail，冷路径数据），新增一个操作码只需填两行。
- **内核里解决的问题**：66 个互不相同的异步操作（读写、网络、文件管理、futex...）需要统一的提交/轮询/取消/审计基础设施，核心不希望为每个操作写 switch-case。
- **骨架**：`struct io_issue_def`/`struct io_cold_def` 的字段集合、以及 `io_issue_sqe`/`io_prep_sqe` 怎么按 `req->opcode` 索引数组完全由 io_uring.c 决定。证据 `io_uring/opdef.h:7-53`，`io_uring/io_uring.c:1399-1407,1826-1828`（`def->prep`/`def->issue` 调用点）。
- **槽位（实际摘录，一个完整 opcode）**：
```c
	[IORING_OP_READV] = {
		.needs_file		= 1,
		.unbound_nonreg_file	= 1,
		.pollin			= 1,
		.buffer_select		= 1,
		.plug			= 1,
		.audit_skip		= 1,
		.ioprio			= 1,
		.iopoll			= 1,
		.iopoll_queue		= 1,
		.vectored		= 1,
		.async_size		= sizeof(struct io_async_rw),
		.prep			= io_prep_readv,
		.issue			= io_read,
	},
```
  证据 `io_uring/opdef.c`（`[IORING_OP_READV]` 条目，`io_issue_defs[]`）。
- **不变式 / 唯一写法规则**：
  - `prep` 只做"只读参数校验/拷贝 SQE 字段到 req"，`issue` 才真正发起 IO 并可被重试——这一职责边界体现在调用点分离：`io_prep_sqe` 在提交期单次调用（`io_uring.c:1826-1828` 附近），`io_issue_sqe`/`__io_issue_sqe` 在每次尝试执行时调用且可能被多次调用（EAGAIN 重试、poll 回调等）。
  - `audit_skip` 位域控制是否包裹 `audit_uring_entry/exit`（`io_uring.c:1381-1387`），是声明式开关直接影响骨架行为的例子。
- **强制手段**：数组下标用枚举 `IORING_OP_*` 保证类型安全；`io_uring_op_supported()`（opdef.h:56）在初始化期检查未实现的 opcode；数组越界由 `IORING_OP_LAST` 做边界常量。
- **典型实现者**：66 个 opcode 条目本身就是 66 次复现；本次抽查 `IORING_OP_READV`、`IORING_OP_NOP`（未展开）、`IORING_OP_POLL_ADD`（枚举确认存在）。
- **复现计数**：`grep -c "IORING_OP_" include/uapi/linux/io_uring.h` 枚举定义 66 行（`IORING_OP_NOP`…`IORING_OP_URING_CMD128`，`IORING_OP_LAST` = 66）。
- **7.0 现状**：新增 `io_uring_bpf_ctx`/`filter_populate`/`filter_pdu_size` 字段（opdef.h:40,44），说明 7.0 给 io_uring 加入了 BPF 过滤器钩子，这是旧内核印象里没有的槽位。
- **业务类比（猜想）**：按 key 选择实现的注册表——例如支付渠道/风控规则按类型码分发到不同 handler，声明式表驱动"这个类型要不要审计、要不要走线程池、重试策略是什么"。填补仓库空白"按 key 选择实现的注册表"。
- **与其它形状的关系**：与 18.9（逐级降级执行）、18.10（task_work 完成）共同构成 io_uring 的提交-执行-完成管线。
- **置信度**：高。

### 18.9 issue 逐级降级执行（非阻塞 → poll → io-wq）

- **本质**：一次 IO 提交先尝试非阻塞直接执行；返回 `-EAGAIN` 就尝试"武装" poll 等待就绪再回调；如果连 poll 都装不上（`IO_APOLL_ABORTED`）才最终退化为扔进 io-wq 线程池同步执行。
- **内核里解决的问题**：绝大多数 IO 在非阻塞路径下可以立即完成，只有少数需要阻塞；用三级降级而不是一开始就进线程池，避免不必要的线程切换开销。
- **骨架 / 槽位**（实际摘录）：
```c
static void io_queue_async(struct io_kiocb *req, unsigned int issue_flags, int ret)
	__must_hold(&req->ctx->uring_lock)
{
	if (ret != -EAGAIN || (req->flags & REQ_F_NOWAIT)) {
fail:
		io_req_defer_failed(req, ret);
		return;
	}
	ret = io_req_sqe_copy(req, issue_flags);
	if (unlikely(ret))
		goto fail;
	switch (io_arm_poll_handler(req, 0)) {
	case IO_APOLL_READY:
		io_req_task_queue(req);
		break;
	case IO_APOLL_ABORTED:
		io_queue_iowq(req);
		break;
	case IO_APOLL_OK:
		break;
	}
}
```
  证据 `io_uring/io_uring.c:1602-1625`。
- **不变式 / 唯一写法规则**：只有 `ret == -EAGAIN` 且未设置 `REQ_F_NOWAIT` 才会降级，否则直接判失败（`io_uring.c:1605`）；降级前必须先把 SQE 需要的数据拷贝进异步结构（`io_req_sqe_copy`，1587-1600 行）防止原始 SQE 缓冲区已被用户态复用。
- **强制手段**：函数签名里的 `__must_hold(&req->ctx->uring_lock)` 由 sparse/lockdep 检查；三个 case 覆盖 `io_arm_poll_handler` 返回的全部枚举值，编译器会对漏分支给警告（enum switch）。
- **典型实现者**：全部 66 个 opcode 共用同一降级逻辑，不需要各自实现。
- **复现计数**：单一函数，但是所有操作码提交路径的必经之路。
- **7.0 现状**：与种子假设一致。
- **业务类比（猜想）**：异步任务执行器的"快路径→轮询→线程池兜底"三级调度，适合高吞吐网关类系统。
- **与其它形状的关系**：承接 18.8 的 `issue` 槽位，向 18.10 的 task_work 完成模型交棒。
- **置信度**：高。

### 18.10 完成经 task_work 回到提交者上下文

- **本质**：无论 IO 在哪个上下文（中断、work queue、io-wq 线程）完成，真正"把结果写进 CQ 并唤醒"这一步都通过 `task_work_add` 转回提交者任务自己的上下文执行。
- **内核里解决的问题**：CQ 环、注册资源表等很多状态只能由 owner 任务安全修改（无锁设计依赖单写者），完成端必须把"写完成"这件事转移回该任务。
- **骨架**：`io_req_task_complete`/`io_req_task_queue` 等函数统一通过 `io_req_task_work_add()` 入队。证据 `io_uring/io_uring.c:918-919,995-996,1047-1057,1261`。
- **不变式 / 唯一写法规则**：`io_req_task_queue_fail`（1047 行）和正常完成 `io_req_task_queue`（1054 行）走的是同一条 task_work 队列，保证失败/成功路径都不会绕过所有者上下文直接写 CQ。
- **强制手段**：`io_tw_token_t`/`io_tw_req` 类型只在 task_work 回调签名里出现，相当于用类型标记"这段代码保证运行在提交者上下文"。
- **典型实现者**：`io_req_task_complete`（1261 行）是读到的核心完成函数。
- **复现计数**：5 处 `io_req_task_work_add` 调用点，覆盖完成、失败、poll 等多条路径。
- **7.0 现状**：与种子假设一致。
- **业务类比（猜想）**：事件驱动系统里"无论哪个线程产生结果，都要切回归属 actor/会话的执行上下文才能修改其私有状态"——Actor 模型的消息投递即是同构。
- **与其它形状的关系**：是 18.9 降级执行链的终点。
- **置信度**：高。

### 18.11 SysV IPC ipcget 模板 + kern_ipc_perm 公共头

- **本质**：`msgget`/`semget`/`shmget` 三个系统调用共用同一个"按 key 查找或创建"模板函数 `ipcget()`，差异点（找到已有对象后的额外检查、创建新对象的逻辑）通过一张 `ipc_ops` 回调表注入；三种对象各自的结构体都内嵌同一个 `struct kern_ipc_perm` 做统一的 ID 分配与权限管理。
- **内核里解决的问题**：消息队列、信号量集、共享内存三种资源的"key→id"命名空间、权限模型、IPC_PRIVATE 处理逻辑完全相同，只有"创建时具体分配什么资源"不同。
- **骨架**：`ipcget()` 本身固定了 IPC_PRIVATE 与具名 key 两条路径的选择逻辑。证据：
```c
int ipcget(struct ipc_namespace *ns, struct ipc_ids *ids,
			const struct ipc_ops *ops, struct ipc_params *params)
{
	if (params->key == IPC_PRIVATE)
		return ipcget_new(ns, ids, ops, params);
	else
		return ipcget_public(ns, ids, ops, params);
}
```
  证据 `ipc/util.c:670-677`。
- **槽位**：`struct ipc_ops { int (*getnew)(...); int (*associate)(...); int (*more_checks)(...); }`（`ipc/util.h:105-109`），三个子系统各自实例化：
```c
static const struct ipc_ops msg_ops = { ... };   // ipc/msg.c:301
static const struct ipc_ops sem_ops = { ... };   // ipc/sem.c:605
static const struct ipc_ops shm_ops = { ... };   // ipc/shm.c:831
```
- **不变式 / 唯一写法规则**：三个子系统的私有结构体（`struct msg_queue`/`struct sem_array`/`struct shmid_kernel`，本次未逐一展开读）都要求把 `struct kern_ipc_perm` 作为第一个成员，以便统一通过基址做 container_of 式访问（种子假设，未在本次会话里对三者逐一核对字段偏移，标记为部分确认）。
- **强制手段**：函数指针签名；`ipc_ids`/`ipc_namespace` 提供统一的 ID 分配（`ipc_addid`/`ipc_rmid`，util.h:132,135）。
- **典型实现者**：`ipc/msg.c:301,312`、`ipc/sem.c:605,621`、`ipc/shm.c:831,844`。
- **复现计数**：3/3 个 SysV IPC 子系统全部复用 `ipcget()` 模板，抽查三处调用点均为 `return ipcget(ns, &xxx_ids(ns), &xxx_ops, &xxx_params);` 同构代码。
- **7.0 现状**：与种子假设一致，未发现改名。
- **业务类比（猜想）**：多种"按唯一键获取或创建资源"的业务对象（优惠券码、订单号、会话 key）共用一个 get-or-create 模板，差异逻辑通过策略对象注入——直接对应仓库空白"按 key 选择实现的注册表"。
- **与其它形状的关系**：与 18.4（cftype）、18.1（cgroup_subsys）同属"core 模板 + 回调表"家族。
- **置信度**：高（ipcget 模板部分）；`kern_ipc_perm` 内嵌约定为中（未逐字段核对三个结构体）。

### 18.12 printk 无锁环形缓冲描述符状态机

- **本质**：每条日志消息对应一个描述符，状态只能沿 `reserved(0x0) → committed(0x1) → finalized(0x2) → reusable(0x3)` 单向流转，状态和序列号打包进同一个字（`DESC_SV`），用 CAS 无锁迁移。
- **内核里解决的问题**：printk 可能在 NMI/中断/任意不可睡眠上下文被调用，缓冲区的生产者不能用传统互斥锁，必须允许多个生产者并发预留空间、各自提交，同时消费者能安全地按序读取已提交内容。
- **骨架**：状态常量和位打包方式固定在头文件，所有状态迁移必须通过 core 提供的 `prb_reserve`/`prb_commit`/`prb_final_commit`/`desc_make_final`。
```c
enum desc_state {
	desc_reserved	= 0x0,	/* reserved, in use by writer */
	desc_committed	= 0x1,	/* committed by writer, could get reopened */
	desc_finalized	= 0x2,	/* committed, no further modification allowed */
	desc_reusable	= 0x3,	/* free, not yet used by any writer */
};
```
  证据 `kernel/printk/printk_ringbuffer.h:121-137`。
- **槽位**：调用方（printk 自身）只需要调用 `prb_reserve`（1654 行）拿到可写描述符、写入内容后调用 `prb_commit`（1802 行）或 `prb_final_commit`（1835 行），不接触状态位操作。
- **不变式 / 唯一写法规则**：
  - `desc_make_final` 用 CAS 把 `desc_committed→desc_finalized`，失败说明已被其他路径终结，不会重复终结。证据 `kernel/printk/printk_ringbuffer.c:1617-1624`。
  - `prb_commit` 内部调用 `_prb_commit(e, desc_committed)`，committed 状态允许"重新打开"（reopen）继续写入，只有 finalized 之后才真正不可变——这保证了"连续写入同一条日志" 的优化不破坏并发读者的可见性。证据 `kernel/printk/printk_ringbuffer.c:1802-1816`。
- **强制手段**：状态位与序列号打包进单个 `unsigned long`，用 `atomic_long_cmpxchg` 做状态迁移，类型系统无法绕过；大量行内注释标注内存序证明（Litmus-test 风格 `LMM(...)` 注释）。
- **典型实现者**：printk 核心本身即是唯一实现者（无其他子系统复用这套 ringbuffer），复现性更多体现在"同一状态机被多个 CPU 的生产者并发使用"而非跨子系统。
- **复现计数**：状态常量在 `printk_ringbuffer.c` 中约 10+ 处被读取/写入（616,814,1347,1352,1617-1940 等行），抽查确认均为同一状态机的不同阶段判断。
- **7.0 现状**：与种子假设基本一致，函数名未变。
- **业务类比（猜想）**：事件溯源系统里"事件先 reserve 一个槽位→写入草稿→commit（可追加）→finalize（不可变，供读者消费）"，适合需要无锁高并发写入的审计日志/交易流水场景。
- **与其它形状的关系**：是 18.13（nbcon 控制台所有权）读取日志的数据源。
- **置信度**：高。

### 18.13 nbcon 优先级抢占式控制台所有权

- **本质**：nbcon（无锁/新式）控制台的"谁能往屏幕写"用优先级抢占模型：NONE < NORMAL < EMERGENCY < PANIC，高优先级可以在安全点抢占或强制接管低优先级持有者。
- **内核里解决的问题**：PANIC/紧急日志必须能打断正常日志的输出（哪怕正常输出正卡在驱动里），但又不能在任意指令点打断（会破坏驱动内部状态），所以需要"安全点"交接机制。
- **骨架**：`enum nbcon_prio` 及其判定顺序由 core 固定。证据 `include/linux/console.h:237-253`。
- **槽位**：驱动在 `write_atomic`/`write_thread` 回调里调用 `nbcon_enter_unsafe()`/`nbcon_exit_unsafe()` 包裹"不安全"的临界区，供高优先级在安全点抢占。证据 `include/linux/console.h:367-371,611-612`。
- **不变式 / 唯一写法规则**：`nbcon_enter_unsafe` 在上下文已丢失所有权时会失败（注释 "will fail if the context has lost the console"，console.h:371），驱动必须检查返回值并提前退出，不能假设自己一直持有所有权。
- **强制手段**：类型（`struct nbcon_write_context`）；返回值检查靠代码审查和注释约定，没发现自动化检查。
- **典型实现者**：`nbcon_context_try_acquire_direct`（nbcon.c:243）、`nbcon_context_try_acquire_requested`（nbcon.c:328）是核心实现，未展开读具体控制台驱动（如 8250 串口）的使用点。
- **复现计数**：核心逻辑集中在 `kernel/printk/nbcon.c` 一处，复现性体现为"所有 nbcon 类型控制台驱动都通过同一套 acquire/enter_unsafe/exit_unsafe 接口"，但本次未逐一核对驱动侧实现，置信度降为中。
- **7.0 现状**：与种子假设基本一致。
- **业务类比（猜想）**：多级告警系统里"P0 故障广播可以打断 P1/P2 的正在播报的语音，但只能在一句话说完的间隙打断"——安全点交接模型。
- **与其它形状的关系**：消费 18.12 的 ringbuffer 内容。
- **置信度**：中——枚举和 enter/exit_unsafe 接口证据充分，但未读驱动侧实际加锁点，也未验证"强制接管"路径的具体代码。

### 18.14 pidfd 稳定句柄

- **本质**：用文件描述符代表一个进程，取代会被内核复用的数字 pid，fd 在进程被 reap 之前始终指向同一个进程，避免 TOCTOU（kill 到了错误复用的 pid）。
- **内核里解决的问题**：传统 `kill(pid, sig)` 存在竞态——目标进程已退出，pid 数字被复用给新进程，调用者可能误杀。
- **骨架**：`pidfd_create()`（kernel/pid.c:662）把 `struct pid` 包装为匿名文件，注册进 pidfs。
- **槽位**：`pidfs_register_pid()`（fs/pidfs.c:947）、`pidfs_alloc_file()`（fs/pidfs.c:1087）。
- **不变式 / 唯一写法规则**：`pidfd_open` 系统调用（kernel/pid.c:688）只在 `pid_alive` 时才允许创建 fd（本次未展开读内部校验细节，不确定具体校验函数名）。
- **强制手段**：类型（`struct pid *` 而非裸 `pid_t`）；文件引用计数延长 `struct pid` 生命周期。
- **典型实现者**：`kernel/pid.c:688`（pidfd_open）、`kernel/fork.c`（clone(CLONE_PIDFD)，本次未展开具体行号）、`kernel/pid.c:947`（pidfd_getfd）。
- **复现计数**：至少 3 个系统调用入口（pidfd_open、clone 的 CLONE_PIDFD、waitid 的 P_PIDFD）复用同一 pidfs 注册机制，本次仅核对 pidfd_open/pidfd_getfd 两处。
- **7.0 现状**：与种子假设一致；`pidfs_attr` 结构（pidfs.c:49）是存储在 `struct pid` 上的扩展属性，具体内容本次未展开。
- **业务类比（猜想）**：订单/任务系统里"用不可复用的句柄（UUID/乐观锁 token）代替自增 ID 做外部引用"，防止 ID 复用导致的误操作。
- **与其它形状的关系**：与 18.6（nsproxy）同属"用稳定对象句柄代替可变数字"的设计哲学，但证据未交叉验证，暂列为并列条目而非合并。
- **置信度**：中——核心入口函数行号确认，但校验细节、CLONE_PIDFD 路径未展开读。

## 种子假设核对

| 种子 | 结论（证实/部分证实/证伪） | 证据 | 说明 |
|---|---|---|---|
| 1. cgroup_subsys 回调表 | 证实，但有新增 | `include/linux/cgroup-defs.h:772-795` | 7.0 新增 `css_killed`、`css_local_stat_show`，种子假设未提及 |
| 2. cgroup_subsys.h X-macro | 证实 | `include/linux/cgroup_subsys.h:12-77`，`kernel/cgroup/cgroup.c:155-183` | 15 个 SUBSYS，含新增 `dmem` |
| 3. cftype[] dfl/legacy 两套 | 证实 | `include/linux/cgroup-defs.h:686-751,841-848`，`kernel/cgroup/pids.c:390,422` | 一致 |
| 4. 层级约束 + 四种资源模型 | 证实 | `Documentation/admin-guide/cgroup-v2.rst:653-739` | Weights/Limits/Protections/Allocations 原文确认 |
| 5. rstat 函数名 | 证实 | `kernel/cgroup/rstat.c:70,400` | `css_rstat_updated`/`css_rstat_flush` 函数名与种子完全一致 |
| 6. freezer 沿层级传播 | 证实 | `kernel/cgroup/freezer.c:36-80` | `cgroup_propagate_frozen`/`cgroup_update_frozen` |
| 7. nsproxy/ns_common/proc_ns_operations/setns 三段式 | 证实，ns_common 结构有重大变化 | `include/linux/proc_ns.h:17-25`，`kernel/nsproxy.c:348-561`，`include/linux/ns_common.h:1-60` | setns 三段式与函数名（prepare_nsset/validate_nsset/commit_nsset）完全一致；但 `ns_common` 新增 `ns_id`/`stashed`/`ns_unified_node`/`ns_owner_node`/`ns_owner_root` 等字段，比旧版复杂得多，疑似新的全局命名空间树追踪机制，本次未深入 |
| 8. inc_ucount 沿链回滚 | 证实 | `kernel/ucount.c:214-235` | 代码与种子描述几乎逐行对应 |
| 9. pids_can_fork/cancel_fork | 证实 | `kernel/cgroup/pids.c:273-293,449-460` | 函数名、字段都一致 |
| 10. copy_process 三段 cgroup 钩子 | 证实 | `kernel/fork.c:2319-2483` | can_fork(2322)→cancel_fork(2483，经 bad_fork_cancel_cgroup)→post_fork(2467) |
| 11. io_issue_defs[]/io_cold_defs[] | 证实 | `io_uring/opdef.h:7-55`，`io_uring/opdef.c`（IORING_OP_READV 示例） | 字段集合比种子假设更丰富（新增 is_128、filter_populate/filter_pdu_size） |
| 12. SQ/CQ 双环、user_data、CQ 溢出不丢、IOSQE_IO_LINK、multishot F_MORE | 证实 | `include/uapi/linux/io_uring.h:143-532`，`io_uring/io_uring.c:253,522-645`，`io_uring/cancel.c:39-63` | 全部确认存在 |
| 13. issue 逐级降级 | 证实 | `io_uring/io_uring.c:1602-1625` | 与种子描述完全一致 |
| 14. 完成经 task_work | 证实 | `io_uring/io_uring.c:918-919,1261` | 一致 |
| 15. 资源预注册 io_rsrc_node 延迟释放 | 部分证实 | `io_uring/rsrc.c:140,496` | 结构体和释放函数存在，但"延迟释放"的具体机制（引用计数/RCU）本次未展开读 |
| 16. 取消按 user_data/fd/op 匹配 | 证实 | `io_uring/cancel.c:39-63` | `io_cancel_req_match` 支持 `IORING_ASYNC_CANCEL_USERDATA` 等多种匹配模式 |
| 17. SysV IPC ipcget 模板 + kern_ipc_perm | 证实（模板部分），部分证实（公共头内嵌） | `ipc/util.c:670-677`，`ipc/msg.c:301,312`，`ipc/sem.c:605,621`，`ipc/shm.c:831,844` | ipcget 模板完全一致；kern_ipc_perm 作为"第一个成员"的内嵌方式本次未逐字段核对三个结构体定义 |
| 18. printk ringbuffer 状态机 | 证实 | `kernel/printk/printk_ringbuffer.h:121-137`，`.c:1617-1835` | 函数名、状态名与种子完全一致 |
| 19. nbcon 优先级抢占 | 证实，细节未深挖 | `include/linux/console.h:248-253,611-612`，`kernel/printk/nbcon.c:221-328` | 优先级枚举和 enter/exit_unsafe 接口确认，强制接管路径未展开 |
| 20. DMA map/unmap 配对、dma_mapping_error、dma_map_ops | 证实（轻量核对） | `include/linux/dma-map-ops.h:16-21`，`kernel/dma/mapping.c:187,223` | 仅核对结构体和函数存在，未深入 direct.c/swiotlb.c 实现细节 |
| 21. pidfd 稳定句柄 | 证实 | `kernel/pid.c:647-703,947`，`fs/pidfs.c:947` | 一致 |
| 22. liveupdate / KHO 在 7.0 中 | 证实，且规模远超种子预期 | `kernel/liveupdate/*`（luo_core.c/luo_file.c/luo_flb.c/luo_session.c/kexec_handover.c）、`include/linux/liveupdate.h:71-158` | 7.0 新增完整的 Live Update Orchestrator（LUO）+ KHO（kexec handover）子系统，种子假设里只是猜测"是否存在"，实际是本分区最大的新发现 |

## 种子之外的发现

1. **LUO 文件生命周期 ops 表**（`include/linux/liveupdate.h:71-81`）：`liveupdate_file_ops` 定义 `can_preserve/preserve/unpreserve/freeze/unfreeze/retrieve/can_finish/finish` 八个回调，是"can_X 先问能不能做，X 真正做"模式在文件描述符跨 kexec 热升级场景的复用，与 18.2（can_attach/attach）、18.9（EAGAIN 重试）同构。目前唯一实现者是 `mm/memfd_luo.c:542-549`（memfd），复现计数仅 1，暂不满足"3 个独立子系统"标准，列为观察项。
2. **LUO FLB（File-Lifecycle-Bound 全局数据）注册表**（`kernel/liveupdate/luo_flb.c:321,429`）：`liveupdate_register_flb`/`unregister_flb` 让一个文件处理器声明"我依赖哪些全局数据一起保存"，是和 18.1/18.11 相似的"按 key 注册 + core 统一生命周期管理"模式的第三个独立样本，如果算上 cgroup_subsys、ipc_ops，可以合并支撑"注册表模式"复现性。
3. **ns_common 的所有者树基础设施**：`include/linux/ns_common.h` 里的 `ns_unified_node`/`ns_owner_node`/`ns_owner_root`/`ns_id` 字段表明 7.0 给全部命名空间加了一套统一的"全局可枚举 + 按 owner 分组"的红黑树/链表基础设施（可能支撑新的 `/proc` 枚举或 nsfs 增强），比旧内核的命名空间管理复杂得多，值得单独立项深挖，本次只触及字段层面。

## 本分区特别问题的回答

- **cgroup-v2.rst 四种资源分配模型**：Weights（[1,10000]，按权重比例分配，work-conserving，例：`cpu.weight`）、Limits（[0,max]，可超额配置，不保证拒绝迁移，例：`io.max`）、Protections（[0,max]，祖先用量都在保护线内才生效，可超额，例：`memory.low`）、Allocations（[0,max]，独占式，不可超额，可能拒绝迁移，原文见 `Documentation/admin-guide/cgroup-v2.rst:653-739`）。各控制器接口文件具体属于哪种模型，本次只核对了文档给出的三个范例（`cpu.weight`→Weights，`io.max`→Limits，`memory.low`→Protections），未逐一核对所有控制器的全部接口文件，Allocations 模型文档未给具体范例文件名，需要后续在 `kernel/cgroup/` 各控制器 cftype 表里对照确认。
- **cgroup 迁移三段式回滚代码行号**：`kernel/cgroup/cgroup.c:2693-2774`（`cgroup_migrate_execute`），其中 can_attach 循环 2701-2713 行，commit point 注释 2715-2719 行，attach 循环 2749-2756 行，cancel_attach 回滚循环 2761-2771 行（只回滚 `ssid != failed_ssid` 的已问询控制器）。
- **io_uring opdef 表字段全集、opcode 总数、完整示例**：字段全集见 `io_uring/opdef.h:7-53`（`io_issue_def` 14 个位域 + async_size/filter_pdu_size + prep/issue/filter_populate 三个函数指针；`io_cold_def` 为 name/sqe_copy/cleanup/fail）；opcode 总数 66（`IORING_OP_NOP`=0 … `IORING_OP_URING_CMD128`=65，`IORING_OP_LAST`=66，见 `include/uapi/linux/io_uring.h:253-321`）；完整示例见 18.8 条目里的 `IORING_OP_READV`。prep/issue 职责边界：代码结构体现为 prep 在提交期调用一次做参数校验/拷贝（`io_uring.c:1828` 附近），issue 可能被多次调用以支持 EAGAIN 重试和 poll 回调（`io_uring.c:1384,1441`），未找到专门的注释原话明确写"prep 只读校验、issue 可重试"，这是本分区从调用点结构推断而非直接引用文档/注释得出的结论，置信度为中。
- **setns 的 prepare/validate/commit 代码位置**：`prepare_nsset`（kernel/nsproxy.c:348-378）、`validate_nsset`（kernel/nsproxy.c:392-518，内部通过 `validate_ns` 380-383 行统一调用各命名空间的 `ops->install`）、`commit_nsset`（kernel/nsproxy.c:529-561），三者由 `SYSCALL_DEFINE2(setns,...)`（563 行）按顺序调用。
- **printk 环形缓冲描述符状态机**：`enum desc_state`（`kernel/printk/printk_ringbuffer.h:121-126`）定义 `desc_reserved=0x0 → desc_committed=0x1 → desc_finalized=0x2 → desc_reusable=0x3`；状态与 ID 打包进同一个字（`DESC_SV`/`DESC_STATE` 宏，135-137 行）；迁移函数 `prb_reserve`（.c:1654）、`prb_commit`（1802，内部 `_prb_commit(e, desc_committed)`）、`prb_final_commit`（1835）、`desc_make_final`（1617-1624，CAS 把 committed 变为 finalized）。

## 本分区最值得产品化的 3 个形状及理由

1. **18.2 三段式迁移协商（can_attach/cancel_attach/attach）**：直接填补仓库现有三个形状都缺失的"跨步骤补偿回滚"空白，结构清晰（全体表决→提交点→失败回滚已表决者），且在 pids 控制器内部又完整复现了一次，证明该模式本身可嵌套/组合。
2. **18.8+18.9 io_uring opdef 表 + 逐级降级执行**：一张声明式表（66 行）驱动一个可重试、可降级的执行引擎，职责边界清晰（prep 只读校验、issue 可重试），非常适合迁移成"按业务类型声明处理策略 + 引擎做快路径/慢路径自动降级"的通用执行器形状，同时覆盖仓库空白"按 key 选择实现的注册表"。
3. **18.5 层级计数 + 失败回滚（ucount）**：一个仅 20 行的函数就完整体现"沿层级链路做原子配额检查，失败时精确回滚已扣减部分"，直接对应多租户 SaaS 最常见的"组织→团队→项目"级联配额场景，填补仓库空白"配额与背压"，且证据极其扎实（无需猜测，代码即证据）。

## 没能完成或没有把握的部分

- `ns_common` 的新增字段（`ns_id`/`stashed`/`ns_owner_node`/`ns_owner_root`）及其背后的全局命名空间树机制本次只读到字段定义，未读实现文件（可能在 `kernel/nsfs.c` 或新文件），是本分区最大的未探明新增点。
- LUO/KHO 子系统本次只读了 ops 表和一个注册调用点，`kernel/liveupdate/luo_core.c`、`luo_session.c`、`kexec_handover.c` 的具体阶段划分（文档提到的 preserve/freeze/retrieve/finish 四阶段与 kexec 的关系）未展开，置信度判断偏保守。
- `kern_ipc_perm` 内嵌到 `msg_queue`/`sem_array`/`shmid_kernel` 的具体字段偏移未逐一核对。
- `kernel/dma/direct.c`、`kernel/dma/swiotlb.c` 的回退路径细节未读，只核对了 `dma_map_ops`/`dma_mapping_error` 的存在性。
- nbcon 强制接管（PANIC 抢占）的具体代码路径未展开读，只核对了优先级枚举和安全点接口签名。
- io_uring 的 `io_rsrc_node` 延迟释放机制（引用计数或 RCU）、`IOSQE_IO_DRAIN` 的具体排队实现未展开。
