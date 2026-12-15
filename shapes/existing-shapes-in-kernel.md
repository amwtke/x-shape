# 作者已有的三个构形在 Linux 7.0 里的对应物

> **一句话**：MyLuncher（顺序步骤）、statemachine（状态机）、pipeliner（数据流图）三个构形，内核里都有对应物，但内核的写法在「校验强度」上整体弱于作者的仓库，在「谁来持有顺序、谁来规划路径、谁来管缓冲区」上有几处值得借鉴。
> **材料**：`survey/z00-existing-shapes.md`（只作线索；三个仓库的每一句描述都已回到仓库源码核对）；内核一侧引用 z03–z13、z18、z21 的笔记，并回到源码重新核对。
> **引用约定**：`路径:行号` 的路径相对 `linux-7.0` 根；三个仓库的引用写成 `仓库名/.../文件名:行号`（如 `MyLuncher/.../baseservice/AbstractService.java:28-49`）；行号均在写本文时用 Read 或 Grep 复核过；仍未复核的条目会写「未核实」。构形编号 Snn 指 `shapes/README.md` 总表。

## 0. 先看结论

| 作者的构形 | 内核里的对应物 | 内核做得更好、值得借鉴 | 作者的仓库做得更严格 |
|---|---|---|---|
| MyLuncher（顺序步骤） | 蓝牙阶段表、分级 initcall、CPU 热插拔阶梯、DRM 提交尾部；真正的「责任链」是总表 S04 | 按阶段分表并按能力选子表；每步带撤销、引擎逆序回滚；顺序取自位置而非数字；流水线边界可整体替换 | 顺序步骤的跳过由框架按 ctx 的 ignore 列表（优先级整数）统一过滤，不必进步骤函数体（`MyLuncher/.../baseservice/AbstractService.java:52-60`）；内核的跳过散在步骤函数体内 |
| statemachine（状态机） | TCPM、SCSI、NVMe、mac80211、VFIO 等「一个状态变量加一个转移函数」 | 延时加条件转移；核心规划多步路径；上升可失败、下降不得失败 | 建图期的唯一性、可达性、终态检查；内核几乎没有静态转移表 |
| pipeliner（数据流图） | media controller 图、DAPM、drm_sched、bio 与 dm、netfilter 钩子链 | 启动前整体校验相邻格式；分层背压与预算；缓冲区所有权随数据移交；引擎持有循环 | 定义时即校验图的结构与语义；DAPM 的 route 靠字符串，运行时才发现拼写错 |

## 1. 顺序步骤（对应 MyLuncher）

MyLuncher 的事实（已回到源码核对）：一组 Processor 按 `getPriority()` 升序排列，逐个调用 `process(ctx)`（`MyLuncher/.../baseservice/AbstractService.java:28,34`）；`DefaultProcessor` 的默认优先级取 `@SortOrder` 的值，无注解为 0（`MyLuncher/.../defaultprocessor/DefaultProcessor.java:12-15`）；同一个 Context 可变地穿过所有步骤；步骤可以在内部 `return`，也可以由 ctx 的 `ignoreProcessorList`（优先级整数的列表，按优先级值过滤）在框架层跳过，优先级等于 `PROCESSOR_IGNORED`（-1）的步骤同样被跳过（`../MyLuncher/src/main/java/runtime/processor/baseservice/AbstractService.java:29-30,52-60`）；`isFinished()` 为真则 `break` 跳出循环（`:36-38`），是否算「成功」取决于步骤是否调用了 `successfullyFinishedAndSetResult`（构造时先 `setSuccessful(false)`，`MyLuncher/.../defaultprocessor/DefaultProcessorContext.java:18,22-26`）；任一步抛异常则 `logError` 记入 ctx 并原样重抛，循环中止（`../MyLuncher/src/main/java/runtime/processor/baseservice/AbstractService.java:39-45`），没有回滚也没有补偿（在 `MyLuncher/src` 下 Grep `rollback|undo|compensat|revert` 无匹配）。

### 1.1 对应物一览

| 实例 | 顺序从哪来 | 有没有共享上下文 | 怎样跳过一步 | 失败怎么办 | 证据 |
|---|---|---|---|---|---|
| MyLuncher（基线） | `@SortOrder` 整数，每次运行时排序；示例里由常量类集中声明（`MyLuncher/.../password/PasswordValidationConstant.java:10-17`） | 有，Context 对象 | 步骤内 `return`；ctx 的 ignore 列表；`isFinished` 提前结束 | 异常记入 ctx，中止；无回滚 | `MyLuncher/.../baseservice/AbstractService.java:28-49` |
| 蓝牙 `hci_sync` 初始化 | 常量数组的下标；阶段间顺序写在编排函数里 | 无独立上下文；步骤签名只有 `hdev`，状态都在设备对象上 | 表级：编排函数里 `if (lmp_le_capable)` 选子表；步骤级：函数体内不发命令就 `return 0` | 首错返回，上层统一清理，不逐步撤销 | `net/bluetooth/hci_sync.c:3620,3625-3636,4057-4080,4923-4945` |
| 分级 initcall | 8 个级别，由链接脚本按级别拼接；级内按链接顺序 | 无；函数签名 `int (*)(void)` | 命令行 `initcall_blacklist=` 按函数拉黑（`initcall_blacklisted`）；级别由宏名选定，无「条件跳过」 | `WARN` 后继续启动，返回值被丢弃（`do_one_initcall` 的结果未被使用） | `init/main.c:1268,1378`（`initcall_blacklisted`）；`init/main.c:1395`（`WARN`）；`init/main.c:1402`（`initcall_levels`）；`init/main.c:1444,1447`（`do_one_initcall`、`do_initcalls`）；`include/linux/init.h:277`（`__define_initcall`）；`include/linux/init.h:293-308`（`pure_initcall`）；`include/asm-generic/vmlinux.lds.h:945-961`（`INIT_CALLS_LEVEL`） |
| CPU 热插拔状态阶梯 | 全局枚举 `enum cpuhp_state`，上线升序、下线降序 | 有，每 CPU 一个 `struct cpuhp_cpu_state`；回调只拿到 `cpu` | 台阶上没挂回调就不调（`cpuhp_step_empty`） | 掉头逆序回滚；回滚里的 teardown 不得失败 | `include/linux/cpuhotplug.h:57,271`；`kernel/cpu.c:152,184,736,744-747,760,1118,2372` |
| DRM 提交尾部 | 函数体内的调用顺序；驱动可整体替换 | 有，`drm_atomic_state` 贯穿各阶段 | 不跳；换一条流水线（`atomic_commit_tail`）或自己重排 | 阶段函数返回 `void`，硬件失败不回滚；拒绝发生在更早的 check 阶段（`drm_atomic_helper_check`，`drivers/gpu/drm/drm_atomic_helper.c:1107`） | `drivers/gpu/drm/drm_atomic_helper.c:1983-1998,2013,2071-2074`；`drivers/gpu/drm/vkms/vkms_drv.c:65` |
| DRM bridge 链 | 链表顺序，且每个阶段方向固定：disable/pre_enable 逆序，post_disable/enable 正序 | 有，atomic state（含每个 bridge 的私有 state） | 声明例外：`pre_enable_prev_first` 改变相邻顺序 | attach 返回错误码；enable/disable 无返回值 | `drivers/gpu/drm/drm_bridge.c:499`（`drm_bridge_attach`）；`drivers/gpu/drm/drm_bridge.c:780`（`drm_atomic_bridge_chain_disable` 内的 `list_for_each_entry_reverse`）；`drivers/gpu/drm/drm_bridge.c:837`（`drm_atomic_bridge_chain_post_disable` 内的 `list_for_each_entry_from`）；`drivers/gpu/drm/drm_bridge.c:931-950`（`pre_enable_prev_first`）；`drivers/gpu/drm/drm_bridge.c:997`（`drm_atomic_bridge_chain_enable` 内的 `list_for_each_entry_from`） |
| 网络特性协商 | 固定流水线：期望，驱动修正，core 修正，应用 | 有，`features` 位集作为入参和返回值逐步被修正 | 扩展点为空则不调 `ndo_fix_features` | `ndo_set_features` 失败记 `netdev_err` 日志并返回 -1，让调用方仍发出变更通知，不做撤销 | `net/core/dev.c:10904,11003,11015-11016,11031-11044` |
| BPF verifier | 函数体内的调用顺序，约 20 个 `check_*`/`do_*` | 有，`struct bpf_verifier_env` | 少数按条件做（如 offload 的收尾 `bpf_prog_offload_finalize`，`kernel/bpf/verifier.c:26103`） | 任一步 `ret < 0` 跳到 `skip_full_check`，整体拒绝 | `kernel/bpf/verifier.c:25954,26054-26056,26072,26100-26101,26106,26136-26139` |
| 页分配慢路径 | `goto` 图：重试、重启、放弃三个标签 | 有，`struct alloc_context` 加 `alloc_flags` | gfp 标志位决定能走到哪一级 | 到 `nopage` 才失败；`NOFAIL` 则不放弃 | `mm/page_alloc.c:4710,4744,4796-4799,4846,4853,4937,4953` |

读这张表的两点：

- 这九行里只有 MyLuncher 把「顺序」做成了一个可以被检索的整数（netfilter 钩子链是内核里的例外，见 1.3(c)）。表中内核的顺序要么是数组下标、枚举序、链接地址，要么是函数体内的语句顺序，改顺序就是改代码位置。
- 「共享上下文」在内核里几乎都有，只是不叫 Context：它是被步骤共同操作的主体对象（`hdev`、`drm_atomic_state`、`alloc_context`）。`hci_sync` 是少数让步骤只拿到设备对象的例子，所以没有「步骤间传中间结果」的扩展点。

### 1.2 蓝牙初始化阶段表与 MyLuncher 逐项对比

蓝牙的做法是：把初始化拆成若干张以 `{}` 结尾的常量表，一个执行器顺序跑，首错即停（`net/bluetooth/hci_sync.c:3625-3636`：`for (i = 0; stage[i].func; i++)`，`if (err) return err;`）；`hci_init_sync` 依次调 init1 到 init4，任一步出错即返回（`net/bluetooth/hci_sync.c:4923-4945`）；`hci_init2_sync` 先跑通用表，再按 `lmp_bredr_capable`、`lmp_le_capable` 决定是否跑 `br_init2`、`le_init2`（`net/bluetooth/hci_sync.c:4057-4080`）。

```c
static int hci_init_stage_sync(struct hci_dev *hdev,
			       const struct hci_init_stage *stage)
{
	size_t i;
	for (i = 0; stage[i].func; i++) {
		int err;
		err = stage[i].func(hdev);
		if (err)
			return err;
	}
	return 0;
}
```
（`net/bluetooth/hci_sync.c:3625-3639`，上述执行器的全部代码，去掉了空行。）

| 维度 | `hci_sync` 阶段表 | MyLuncher |
|---|---|---|
| 步骤声明 | 常量数组，一行一步，`{}` 收尾 | 一个类一步，实现 marker 接口 |
| 顺序 | 数组下标，作者手写 | 优先级整数，运行时排序 |
| 发现 | 手工列入表 | 按包扫描自动发现 |
| 上下文 | 无独立对象，只有 `hdev` | Context 对象 |
| 提前成功退出 | 无 | `isFinished()` |
| 跳过 | 表级选表加步骤内 `return 0`；写在代码里，不可声明 | 步骤内 `return`；ignore 列表由框架执行 |
| 分阶段 | 有，多张表套在编排函数里 | 单条链，无阶段 |
| 构建期校验 | 无，C 数组不检查有没有漏步、重复 | 门面至少要一个 processor（`MyLuncher/.../defaultprocessor/ProcessorPipeline.java:23-25`）；自动发现时检查成员类须为顶层或 static、须有无参构造（`MyLuncher/.../collector/ProcessorCollector.java:209-222`）；不检查优先级重复（`:64-66` 只按优先级、再按类名排序） |
| 失败 | 错误码上抛，调用方统一清理（`hci_dev_init_sync` 的返回值在 `net/bluetooth/hci_sync.c:5197` 判断；失败分支在 `net/bluetooth/hci_sync.c:5214`，注释 `Init failed, cleanup`） | 记入 ctx 后中止（`MyLuncher/.../baseservice/AbstractService.java:39-45`）；同步入口吞掉 `innerRun` 抛出的异常并 `setSuccessful(false)`（`MyLuncher/.../defaultprocessor/DefaultProcessorService.java:19-25`）；异步入口也吞掉 `innerRun` 的异常（`MyLuncher/.../defaultprocessor/DefaultProcessorService.java:38-44`） |

相同点：都是静态声明的有序步骤，框架持循环，首错中止，都没有逐步撤销。差异里值得记下的是两点。其一，内核有「阶段」这一层：同一设备按能力走不同的子表，而 MyLuncher 只有一条链。其二，MyLuncher 的跳过是声明式的（ignore 列表由框架执行），蓝牙的跳过散落在步骤函数体里，要读代码才知道某一步在什么条件下不做事；例如读本地命令集这一步，在版本过低或带 quirk 时直接 `return 0`（`net/bluetooth/hci_sync.c:3744-3750`）。

### 1.3 可借鉴的做法

**(a) 按阶段分表，按能力选子表。** 证据：`net/bluetooth/hci_sync.c:4057-4080`。大流程拆成几个阶段，每个阶段内部是平铺的表；阶段内「做不做某张子表」由设备能力决定，而不是在每个步骤里各写一遍 `if`。迁移时可以把「按能力选子表」做成构建期声明的谓词，比蓝牙的写法更进一步（笔记 z12 也提了同一建议）。MyLuncher 的单链加 ignore 列表可以由此扩出「子链」。

**(b) 每步带撤销，由引擎逆序回滚（对应总表 S08）。** 这是 MyLuncher 完全没有（在 `MyLuncher/src` 下 Grep `rollback|undo|compensat|revert` 无匹配）、`hci_sync` 也没有的东西。内核里做对的是 CPU 热插拔：同一个台阶登记 startup 和 teardown，上线升序、下线降序（`include/linux/cpuhotplug.h:271` 的 `cpuhp_setup_state(state, name, startup, teardown)`）；上线中途失败，`cpuhp_reset_state` 把方向翻转（`bool bringup = !st->bringup`，随后 `st->bringup = bringup`，`kernel/cpu.c:736,760`）并设 `st->rollback = true`（`kernel/cpu.c:744-747`），回滚路径上再失败只能 `WARN_ON_ONCE`（`kernel/cpu.c:1118`，注释写「no way forward, no way back」）；回调的注册失败路径上有明确的约束「回滚用的 teardown 不允许失败」（`kernel/cpu.c:2372`）。这条约束要连同机制一起搬走：撤销步骤必须幂等且不得失败，否则回滚本身无处兜底。

**(c) 顺序来自表内位置或链接顺序，不来自优先级数字。** 调度类是最彻底的例子：没有任何整数优先级，顺序是链接脚本里 section 的排列（`__sched_class_highest` 到 `__sched_class_lowest`，`include/asm-generic/vmlinux.lds.h:153-162`；stop、dl、rt、fair、ext、idle），比较靠地址（`kernel/sched/sched.h:2752` 的 `sched_class_above` 就是 `(a) < (b)`），启动时用 `BUG_ON` 校验相邻关系（`kernel/sched/core.c:8605-8611`）。CPU 热插拔则是枚举序（`enum cpuhp_state`，`include/linux/cpuhotplug.h:57`），动态使用者只能挂在 `CPUHP_AP_ONLINE_DYN`（`include/linux/cpuhotplug.h:243`）这个占位上，不能假设自己的绝对序号。对照：netfilter 的钩子倒是用整数 `priority`（`include/linux/netfilter.h:98-110`，注册时 `WARN_ON(orig_ops[i]->priority < prio)` 守顺序，`net/netfilter/core.c:186`），所以内核两种做法都有；MyLuncher 的 `@SortOrder` 不检查重复值（自动发现时重复值靠 `thenComparing` 按类名定先后，`MyLuncher/.../collector/ProcessorCollector.java:64-66`；手工 `builder` 路径上靠 `sorted` 的稳定排序保持加入顺序，`MyLuncher/.../baseservice/AbstractService.java:28`），这一点内核的 `BUG_ON`/`WARN_ON` 式校验可以补上。一个注意事项：`kernel/sched/sched.h:2705` 的注释写 `REVERSE`（「laid out in REVERSE order」），与当前链接脚本（`__stop_sched_class` 在前、`__idle_sched_class` 在后）和 `<` 比较看起来不一致，疑为过时注释（未找到修订记录），以链接脚本为准。

**(d) 整条流水线可以被整体替换或重排的边界。** DRM 的 `commit_tail` 先做固定的 fence、依赖等待，然后在一个明确的位置分叉：驱动有 `atomic_commit_tail` 就调它，否则调默认实现（`drivers/gpu/drm/drm_atomic_helper.c:2071-2074`）。默认序列是 disables、planes、enables、fake_vblank、hw_done、wait_for_vblanks、cleanup_planes（`drivers/gpu/drm/drm_atomic_helper.c:1983-1998`）；`drm_atomic_helper_commit_tail_rpm` 版本顺序不同（`drivers/gpu/drm/drm_atomic_helper.c:2013`）；`vkms_atomic_commit_tail` 自己排，并用 `wait_for_flip_done` 替换 `wait_for_vblanks`（`drivers/gpu/drm/vkms/vkms_drv.c:65-90`）。构形上的关键是三点：可替换的边界只有一个；各阶段函数都是导出的，可复用；不可省的阶段由文档约定（自排时必须调 `hw_done` 再 `cleanup_planes`），机器并不检查，所以这类边界在迁移时需要补一条「替换后必须包含的阶段」的构建期检查。

### 1.4 「责任链」在内核里是 S04，不是 MyLuncher 这一类

教科书的责任链是：沿着链问每个处理者，第一个认领的处理，其余不再处理。MyLuncher 不是这样：所有步骤都执行，只有 `isFinished` 或异常才中止，每一步做的是流程的一个环节，不是「谁来处理」的竞争。内核里真正的认领链是总表里的 S04：

- 块设备分区解析器数组，按序试，第一个返回成功的生效（`block/partitions/core.c:16` 的 `check_part[]`，循环调用在 `block/partitions/core.c:142`）。
- 可执行格式：`search_binary_handler` 遍历 `formats`，`load_binary` 返回 `-ENOEXEC` 表示「不是我的」才继续（`fs/exec.c:1659-1668`），一旦越过 `point_of_no_return`（`fs/exec.c:1112`）就不再试下一个。

所以 MyLuncher 在总表里更接近「顺序步骤」，没有单独的一张卡；认领语义要另外选 S04，而且它自带「不可回头点」这个 MyLuncher 没有的概念。判据：每个候选能否独立回答「这单是不是我的」；能就用 S04，不能（步骤互相依赖、都要执行）就是本章讲的顺序步骤。

## 2. 状态机（对应 statemachine）

statemachine 的事实（已回到源码核对）：阶段与事件是实现 `PhaseEnum`/`EventEnum` 的枚举（`statemachine/.../statemachine/StateMachineBuilder.java:68`）；转移是 `build()` 时声明的不可变表，一个（阶段，事件）只能有一个目标，重复定义、已声明的终态有出边、阶段从初始阶段不可达（可用 `skipReachabilityCheck` 关闭）都在建图期聚合报错（`build()` 汇总，`statemachine/.../statemachine/StateMachineBuilder.java:186-238`；重复定义与目标不唯一由 `addTransition` 记录，`statemachine/.../statemachine/StateMachineBuilder.java:240-258`）；`fire` 按 guard、action、listener 的顺序执行并返回目标阶段，guard 为假抛 `TransitionRejectedException`，无此边抛 `NoTransitionException`（`statemachine/.../statemachine/DefaultStateMachine.java:167-183,231-240`）；阶段上的 activity 可以发下一个事件，引擎自动推进，上限 `maxAutoSteps`，超限抛 `MaxStepsExceededException`（`statemachine/.../statemachine/DefaultStateMachine.java:186-229`）；业务层面的超时与催办未内建，README 建议用定时任务调 `run`（`statemachine/README.md:227`）；Spring 层只有等流程锁的超时 `lockTimeoutMillis`（`statemachine/.../flow/DefaultFlowEngine.java:330`）；另有对停滞或失败流程的 `resumeStuck` 重试（`statemachine/README.md:109-111`）。

### 2.1 内核状态机普查

内核几乎没有「状态机引擎」，只有「一个状态变量加一个修改它的函数」。下表按这个粒度普查。

| 实例 | 状态怎样声明 | 转移入口 | 谁驱动 | 延时转移 | 非法转移怎么处理 | 证据 |
|---|---|---|---|---|---|---|
| statemachine（基线） | 枚举；`build()` 里一行一条边 | `fire` | 调用者或 activity 自动推进 | 无 | 建图期报错；运行期无此边抛 `NoTransitionException`，guard 为假抛 `TransitionRejectedException` | `statemachine/.../statemachine/DefaultStateMachine.java:167-183,231-240` |
| USB Type-C（TCPM） | X-macro 同时生成枚举和名字表，约 138 态 | `tcpm_set_state(port, state, delay_ms)` | 单 kthread worker，持 `port->lock` | 有：记 `delayed_state` 并启定时器；另有仅当上下文状态未变才生效的条件版 | 未知状态 `WARN`；无合法性表 | `drivers/usb/typec/tcpm/tcpm.c:37,1411-1438,1440-1452,5902` |
| 网络 PHY（phylib） | `enum phy_state` 8 值 | 直接赋值 `phydev->state` | delayed work，持 `phydev->lock` | 有：`mod_delayed_work` | `switch` 无 `default`；出错走 `phy_error_precise` 进 ERROR | `include/linux/phy.h:506`；`drivers/net/phy/phy.c:517,1349,1515-1590` |
| PCIe 热插拔槽 | 6 个 `#define` | 处理函数内持 `state_lock` 直接赋值 | IRQ 线程，事件位 | 有：按键后 `schedule_delayed_work(..., 5 * HZ)`，期间再按则取消 | 记日志后忽略 | `drivers/pci/hotplug/pciehp.h:133-138`；`drivers/pci/hotplug/pciehp_ctrl.c:153-185,210` |
| USB 设备 | `enum usb_device_state` | 集中函数 `usb_set_device_state`，自旋锁 | hub 工作队列 | 无 | `NOTATTACHED` 是终态，此后任何转移被忽略 | `drivers/usb/core/hub.c:2194,2201` |
| PCI 通道状态 | `pci_channel_state_t` 三值 | `pci_dev_set_io_state`，`cmpxchg` | `pcie_do_recovery` 同步驱动 | 无 | 返回 `false`，记日志，该设备投「无结果」 | `drivers/pci/pci.h:742-760`；`drivers/pci/pcie/err.c:61-63` |
| SCSI 设备 | `enum scsi_device_state` | `scsi_device_set_state`：外层按新状态，内层按旧状态 | 各路径调用，调用处持锁 | 无 | 不在白名单则 `goto illegal`，返回 `-EINVAL`；日志经 `SCSI_LOG_ERROR_RECOVERY(1)`，受日志级别控制 | `drivers/scsi/scsi_lib.c:2509,2522-2546,2617-2625` |
| NVMe 控制器 | `enum nvme_ctrl_state` | `nvme_change_ctrl_state`，同样的双层 `switch` | 各路径调用，`ctrl->lock` | 无 | 返回 `bool`，不记日志；调用方自己决定，如返回 `-EBUSY` | `drivers/nvme/host/core.c:557-576,217-218` |
| virtio 状态握手 | 状态位掩码 | `virtio_add_status` | probe 流程，同步 | 无 | core 不校验顺序；失败置 `FAILED` | `drivers/virtio/virtio.c:196,270,280,363` |
| netdev 注册 | `NETREG_*` 5 值（加 `DUMMY`） | 各阶段函数里直接写 `reg_state` | 注册、注销、`netdev_run_todo` | 无；注销中调 `free_netdev` 只置 `needs_free_netdev`，真正释放推迟到 `netdev_run_todo`（`net/core/dev.c:12191-12194,11742`） | 转移点上 `BUG_ON` | `include/linux/netdevice.h:1780`；`net/core/dev.c:11340,11444,11722,12234,12382,12407` |
| conntrack 的 TCP | 状态枚举加三维转移表（方向、事件、当前状态） | 查表 | 每包 | 超时表 | 表项 `sIV` 表示非法，`sIG` 表示忽略 | `net/netfilter/nf_conntrack_proto_tcp.c:88,134,848` |
| 套接字 TCP | `TCP_*` 状态 | `tcp_set_state` 只做记账与钩子 | 收包 `switch (sk->sk_state)` | 无 | 非表驱动，只有「关闭」这一条是表 | `net/ipv4/tcp.c:2997,3075`；`net/ipv4/tcp_input.c:7179` |
| printk 描述符 | 4 值，状态与序号打包进同一个字 | `desc_make_final` 等，`cmpxchg` | 多个生产者并发 | 无 | CAS 失败即「别人已转移」，不重做 | `kernel/printk/printk_ringbuffer.h:121`；`kernel/printk/printk_ringbuffer.c:1617-1624` |
| cgroup css | `css->flags` 里的 `CSS_ONLINE`、`CSS_VISIBLE`、`CSS_DYING`、`CSS_RELEASED` 等位（`include/linux/cgroup-defs.h:51-55`），转移函数各自改位 | `online_css`、`offline_css`、`css_killed_work_fn` | 持 `cgroup_mutex` | 无 | online 失败则不发布 | `kernel/cgroup/cgroup.c:5731-5751,5755,6052` |
| 热补丁 | 三态 `IDLE/PATCHED/UNPATCHED` 加每任务 `patch_state` | `klp_try_switch_task` | 每个任务到安全点自行切换 | 无 | `WARN_ON_ONCE` | `kernel/livepatch/transition.c:26,305`；`kernel/livepatch/core.c:1018,1053` |

注：热补丁的「全局目标态、每任务逐个收敛」与前面各行不同，它是「所有参与者都确认才算完成」，更接近灰度发布；放在这张表里只是为了完整。

### 2.2 内核的四种状态编码

z21 把内核里状态机的写法归成三种，加上上表里的位掩码握手，共四种。作者的 statemachine 属于第三种的更强版本。

| 编码 | 例子 | 转移关系放在哪 | 机器能检查什么 |
|---|---|---|---|
| 函数指针 | sunrpc：`task->tk_action` 存「下一步做什么」，循环只取指针、调用、必要时让出（`net/sunrpc/sched.c:909,928-933`；状态函数如 `net/sunrpc/clnt.c:1738,1754,1762`） | 散在各状态函数里，只能读代码得到 | 基本没有；靠命名约定（动作函数配结果检查函数）和 trace 点 |
| 枚举加手写 `switch` | mac80211 站点状态（`net/mac80211/sta_info.c:1351,1362`，枚举序有语义，`include/net/mac80211.h:2366` 注释「需要排好序」）；SCSI、NVMe（见 2.1） | 集中在一个函数里的白名单 | 不在白名单则报错或返回 `false` |
| 二维转移表 | VFIO 迁移的 `vfio_from_fsm_table[8][8]`（`drivers/vfio/vfio_main.c:737`） | 一张表 | 数组维度由枚举决定；表项是否填全没有检查 |
| 位掩码加阶段准入矩阵 | btrfs 事务：阶段枚举 `enum btrfs_trans_state` 单向递增，`btrfs_blocked_trans_types[]` 每阶段一行，写明哪几类新加入者必须等待（`fs/btrfs/transaction.h:35`；`fs/btrfs/transaction.c:116,290`） | 枚举序加一张矩阵 | lockdep 把「等待某阶段」建模成虚拟锁（以阶段为下标的 lockdep map：提交路径上 `btrfs_trans_state_lockdep_acquire`，`fs/btrfs/transaction.c:2231`；宏在 `fs/btrfs/locking.h:143-155`） |

同一个协议里两种写法并存，是一个有用的对照：conntrack 对 TCP 做被动跟踪，用三维常量表（`net/netfilter/nf_conntrack_proto_tcp.c:134`）；而 TCP 协议栈本身并不是表驱动，`tcp_set_state` 只做记账与钩子（`net/ipv4/tcp.c:2997`），收包状态处理是 `switch (sk->sk_state)`（`net/ipv4/tcp_input.c:7179`），只有「关闭」这一条迁移有表（`net/ipv4/tcp.c:3075` 的 `new_state[]`）。所以「TCP 状态机是表驱动」这个说法对内核并不成立，表驱动的是旁观者。笔记里没有找到内核对这几种编码做取舍的设计说明（z21 已记「未找到」）。

### 2.3 可借鉴的做法

**(a) 单一转移入口。** TCPM 几乎只经 `tcpm_set_state` 改状态（例外是延时到期时 worker 直接把 `port->delayed_state` 赋给 `port->state`，`drivers/usb/typec/tcpm/tcpm.c:5924`），且立即转移时不重新入队，因为 worker 正在运行（`drivers/usb/typec/tcpm/tcpm.c:1411-1438`）；USB 设备经 `usb_set_device_state`（`drivers/usb/core/hub.c:2194`）；SCSI、NVMe 各自一个函数。statemachine 的 `fire` 已经是单入口，这一条是同向的，区别只是内核的入口多数不带「合法转移表」。

**(b) 非法转移必须有统一处置，并且要选定语义。** SCSI 是硬拒绝：白名单外 `goto illegal`，返回 `-EINVAL`，并写一条「Illegal state transition」日志，但日志走 `SCSI_LOG_ERROR_RECOVERY(1)`，受日志级别控制，不是无条件的（`drivers/scsi/scsi_lib.c:2617-2624`）。NVMe 是乐观尝试：返回 `bool`，不记日志，调用方自己处置，如复位路径 `return -EBUSY`（`drivers/nvme/host/core.c:217-218`）。PCI 通道则介于两者：返回 `false`，记一条「state transition invalid」，并让该设备不参与本轮恢复（`drivers/pci/pcie/err.c:61-63`）。迁移时建议把两种语义都做成显式选项，不要让每个调用点自己决定。statemachine 的 `TransitionRejectedException` 与 `NoTransitionException` 已经区分了「guard 拒绝」和「无此边」（`statemachine/.../statemachine/DefaultStateMachine.java:174,237`），对应这里的两种处置，没有缺口。

**(c) 延时转移带「仍处于进入时的状态才生效」的条件。** `tcpm_set_state_cond` 在 `port->enter_state == port->state` 时才转移，否则只记一条「skipped」日志（`drivers/usb/typec/tcpm/tcpm.c:1440-1452`）；`enter_state` 在进入每个状态时记下（`drivers/usb/typec/tcpm/tcpm.c:4790`）。pciehp 的 5 秒确认窗口同理，窗口内再按一次则取消（`drivers/pci/hotplug/pciehp_ctrl.c:185`）。statemachine 没有延时转移，README 把超时、催办列为未提供，建议用定时任务调 `run`（`statemachine/README.md:227`）；Spring 层已有的是对停滞或失败流程的 `resumeStuck(idleFor, limit)`（`statemachine/README.md:109-111`），那是重试，不是带条件的延时转移。若要补，条件版本是必需的：否则定时到点时，对象可能早已被别的事件推走。

```c
static void tcpm_set_state_cond(struct tcpm_port *port, enum tcpm_state state,
				unsigned int delay_ms)
{
	if (port->enter_state == port->state)
		tcpm_set_state(port, state, delay_ms);
	else
		tcpm_log(...);	/* 省略号为本文所加：否则只记一条 skipped */
}
```
（`drivers/usb/typec/tcpm/tcpm.c:1440-1452`，`else` 分支的 `tcpm_log` 参数被省略。）

**(d) 由 core 规划多步路径，实现者只写相邻的弧。** VFIO 的 core 用 `vfio_from_fsm_table` 求下一跳，并用 `state_flags_table` 按设备能力自动跳过不支持的中间态（`drivers/vfio/vfio_main.c:737,820,850-853`）；驱动循环「求下一跳、执行一步」直到到达（`drivers/vfio/pci/mlx5/main.c:1224-1234`），驱动只实现相邻的弧（每个驱动具体多少条未核实），其余输入是 core 的 bug，`WARN_ON(true)`（`drivers/vfio/pci/mlx5/main.c:1190`）。statemachine 要求使用者逐条声明边（`StateMachineBuilder.transition`，`statemachine/.../statemachine/StateMachineBuilder.java:104-118`）；`transitionFrom(anyOf(...), 事件, 目标)` 可以一行为多个源阶段声明同一个事件和目标（`statemachine/.../statemachine/StateMachineBuilder.java:123-137,328-332`），但源阶段仍须逐个列出，也没有「任意状态」通配，新增状态要回头补；所以对「从任意状态直接关闭」这类需求，statemachine 已能压缩书写，内核这个做法的增量是让使用者只画相邻边、由 core 求路径，而不是省掉列源状态。限制：只适用于「目标态驱动」的场景，新增状态要改整张表。

```c
while (new_state != mvdev->mig_state) {
	ret = vfio_mig_get_next_state(vdev, mvdev->mig_state,
				      new_state, &next_state);
	if (ret) {
		res = ERR_PTR(ret);
		break;
	}
	res = mlx5vf_pci_step_device_state_locked(mvdev, next_state);
	if (IS_ERR(res))
		break;
	mvdev->mig_state = next_state;
	/* ... 以下省略 WARN_ON(res && new_state != mvdev->mig_state) 检查 ... */
```
（`drivers/vfio/pci/mlx5/main.c:1224-1234`，逐字摘录，去掉了统一的一级缩进，并在末尾以注释省略其后的检查。）

**(e) 状态清单单一事实源（对应 S30）。** TCPM 用 `FOREACH_STATE(S)` 同时生成枚举和名字表（`drivers/usb/typec/tcpm/tcpm.c:37,193-202`），日志里打印的名字不会与枚举脱节。statemachine 用枚举加 `StateMachineDiagram.mermaid/plantUml` 导出图（`statemachine/.../support/StateMachineDiagram.java:17,39`），也是单一来源；差别在内核的清单还展开成日志用的名字表，而不止是图。

**(f) 谁来驱动状态机（对应 S21）。** TCPM 一个 kthread worker 串行执行，状态机的 worker 函数 `tcpm_state_machine_work` 一进来就 `mutex_lock(&port->lock)`（`drivers/usb/typec/tcpm/tcpm.c:5907-5912`）；pciehp 一个 IRQ 线程，事件位用 `atomic_xchg(&ctrl->pending_events, 0)` 一次取走，不丢不重（`drivers/pci/hotplug/pciehp_hpc.c:747`）。statemachine 的 Spring 层用三层并发控制（`FlowLock`、`FOR UPDATE`、CAS 写回，`statemachine/README.md:115-121`；`statemachine/.../flow/DefaultFlowEngine.java:133,144-148`）。两者解决的问题不同：内核是单进程内一个对象一个消费者，statemachine 是多实例并发改同一行数据；若业务上能把同一对象的事件路由到同一个消费者，可以省掉 CAS。

**(g) 状态上升可以失败，下降不得失败。** mac80211 的站点状态只许相邻迁移（`net/mac80211/sta_info.c:1362` 起的白名单）；上升时先通知驱动（`drv_sta_state`）、驱动可失败并中止（`net/mac80211/sta_info.c:1397-1403`，在改状态变量之前），下降时先把内部变更做完、再通知驱动，驱动失败只 `WARN_ONCE`（`net/mac80211/sta_info.c:1473-1480`；状态变量在 `:1484` 才赋值）。CPU 热插拔的 teardown 同理（`kernel/cpu.c:2372`）。理由是下降路径通常也是回滚路径，没有更后面可退。statemachine 的 core 层 `fire` 本身不回滚，`fire` 里 `action.execute` 抛出的异常直接向外传播（`statemachine/.../statemachine/DefaultStateMachine.java:176-178`）；「action 抛异常则整次回滚」是 Spring 层靠事务实现的（`statemachine/README.md:99`）。仓库里目前没有「下降转移的 action 不得抛异常」这类规则（`statemachine/README.md:130-136` 的注意事项里没有，也未见代码校验），可以加一条：取消、关闭、回收这类下降转移的 action 不得抛异常。

### 2.4 内核的弱点：这一项 statemachine 比内核严格

直接写明：

- **多数状态机没有静态转移表。** 2.1 的 14 个内核实例里，只有 conntrack 的 TCP 是一张真正的转移表；VFIO 的表是「下一跳表」，不是合法性表；SCSI、NVMe、mac80211 是函数内的白名单，非法转移在运行期才暴露；TCPM、phylib、pciehp、USB、virtio 只有告警、日志或忽略，phylib 的 `switch` 甚至没有 `default`（`drivers/net/phy/phy.c:1515-1590` 内未见 `default`）。
- **即使有表，也没有构建期检查。** 没有「一个（状态，事件）只有一个目标」的唯一性检查，没有可达性检查，没有「终态不得有出边」的检查，表项是否填全也无人核对。statemachine 的 `build()` 一次性聚合报告这些问题（`statemachine/.../statemachine/StateMachineBuilder.java:186-238`），内核没有对应物。
- **TCPM 的状态转移是隐式图。** 转移散在大量 `tcpm_set_state(` 调用里（Grep 含定义行共 233 行，约 232 处调用），想知道某状态能去哪里，只能读完整个 `switch`。
- **非法转移的后果由调用方各自承担。** NVMe 的 `bool` 返回让「忘了检查」成为可能；xenbus 的 core 只做「与当前值相同则不写」的去重，不校验转移合法性（`__xenbus_switch_state`，`drivers/xen/xenbus/xenbus_client.c:210-235`），合法性由每个驱动自己判断（如 `drivers/net/xen-netback/xenbus.c` 里的 `switch`，未逐个核实）。

反过来，内核有而 statemachine 没有的三样东西前面已列：延时与条件转移、核心规划路径、上升下降的不对称规则。还有一类 statemachine 不涉及的状态机：对象级生命周期，如 netdev 的 `reg_state`，部分转移点上有 `BUG_ON`，注销中调 `free_netdev` 只置 `needs_free_netdev`，释放推迟到 `netdev_run_todo`（`net/core/dev.c:12191-12194,11722,11742`），驱动只填成对的 `ndo_init`/`ndo_uninit`（`net/core/dev.c:11364,11505`）；这属于总表的 S15 两段式生命周期，不是业务流程状态机，选型时不要混用。

## 3. 数据流图（对应 pipeliner）

pipeliner 的事实（已回到源码核对）：用 `PipelineGraph.builder` 声明 pipeline、stream 边、闸门；`build()` 做结构校验（id 非空唯一、长度限制、边与闸门引用的 pipeline 存在，`pipeliner/.../graph/PipelineGraph.java:81-118`），`plan()` 做语义校验，违规抛 `PlanException`（`validate` 查端口声明、自环、一个端口至多一条 stream 边、有 source 的 pipeline 不能有入边、一个 pipeline 一个 runner，`pipeliner/.../plan/Planner.java:240-264`；stream 边成环，`pipeliner/.../plan/Planner.java:360`；闸门两侧不在同一个 run，`pipeliner/.../plan/Planner.java:127-137`；run 之间循环依赖，`pipeliner/.../plan/Planner.java:165-169`）；`registerGraph` 立即 plan（`GraphRegistry.register` 里调 `new Planner(options).plan(graph)`，`pipeliner/.../runtime/GraphRegistry.java:19-22`）；starter 在启动时对每个图调 `engine::registerGraph`（`pipeliner/.../spring/PipelinerAutoConfiguration.java:99`）；失败即应用启动失败（`pipeliner/docs/user-guide.md:485`）；`Chunk` 的行列表不可修改（`pipeliner/.../api/Chunk.java:18`），但 `Row` 本身可变；runner 实现 `RowRunner.process(Row, Collector, RunContext)` 或 `BatchRunner.process(List<Row>, ...)`（`pipeliner/.../api/RowRunner.java:5`），「`runner` 不保留跨 chunk 的状态」只是约定，框架不检查（`pipeliner/docs/user-guide.md:40`）；背压逐跳：`commit.lua` 里下游通道 `XLEN` 到高水位则上游提交被拒（`pipeliner/.../lua/commit.lua:9-14`），被拒的线程带着算好的结果，由 `waitForRoom` 等到所有输出通道低于低水位再重试（`pipeliner/.../worker/ClusterPipelineWorker.java:216-227`）；默认高低水位 64 与 32（`pipeliner/.../engine/RuntimeConfig.java:37-38`）；另有 master 的全局 Redis 内存限流（`pipeliner/.../master/BackpressureMonitor.java:64-80`）。它的主体是分布式运行时，构形只是最上面一层。

内核没有与它整体对应的东西，只有零散的片段。分两张表看：一张是「图」本身（节点、边、校验），一张是「引擎持有循环」与流控。

### 3.1 图型对应物

| 实例 | 节点与边怎么声明 | 校验时机 | 数据与所有权 | 证据 |
|---|---|---|---|---|
| pipeliner（基线） | `.pipeline(id, ...)`、`.edge("a.port", "b")`、`.gate(...)` | 定义时：`build()` 加 `plan()`，失败即启动失败 | Chunk 的行列表不可修改，Row 可变；跨 chunk 状态靠约定禁止，框架不检查 | `pipeliner/.../graph/PipelineGraph.java:81-118`；`pipeliner/.../runtime/GraphRegistry.java:19-22`；`pipeliner/docs/user-guide.md:40` |
| media controller 图 | entity、pad、link；`media_create_pad_link` 声明，且只许 SOURCE 到 SINK | 启动时：`media_pipeline_start` 逐 pad 调 `link_validate`，在 sink 侧做；必连的 pad 没连则 `-ENOLINK` | 一个 pad 同时只属一条 pipeline（`pad->pipe`），全部通过才写入 | `drivers/media/mc/mc-entity.c:771,802,858,881,891,917,1132-1150` |
| ASoC DAPM | widget 加 route，route 是 `{sink, control, source}` 三个字符串；类型到相位号有两张表 | 相位表与枚举的长度在编译期 `BUILD_BUG_ON`；route 的名字在运行时按 `strcmp` 查，找不到记 `-ENODEV` 但继续 | 无数据，只有电源的通断 | `sound/soc/soc-dapm.c:74,115`（`dapm_up_seq`、`dapm_down_seq`）；`sound/soc/soc-dapm.c:1781-1790`（`BUILD_BUG_ON`、`WARN_ONCE`）；`sound/soc/soc-dapm.c:3100`（`snd_soc_dapm_add_route`）；`sound/soc/soc-dapm.c:3272-3284`（`snd_soc_dapm_add_routes`）；`sound/soc/codecs/wm8731.c:200`（`wm8731_intercon`） |
| drm_sched | job，经 entity 挂到 scheduler，带完成 fence；驱动填 `prepare_job`、`run_job`、`timedout_job`、`free_job` | 运行时 | `run_job` 返回硬件 fence，调度器继承其引用（`run_job` 的头文件注释说调度器不再额外 `dma_fence_get`，`include/drm/gpu_scheduler.h:447-451`）；`credit_count` 随 job 加减 | `include/drm/gpu_scheduler.h:423,458,511,517`；`drivers/gpu/drm/scheduler/sched_main.c:373,560,1260-1273` |
| bio 完成链与 dm | 子 bio 经 `bio_chain` 挂到父 bio；dm 的 target 实现 `map` 回调 | 换表必须在设备已挂起时：`dm_swap_table` 入口检查 | 父 bio 的 `end_io` 延后到 `__bi_remaining` 归零；`bio_endio` 递减计数 | `block/bio.c:381,1728,1749`；`drivers/md/dm.c:1426,2857,2867` |
| netfilter 钩子链 | 钩子函数挂在（协议族，钩子点）上，`priority` 排序，返回裁决码 | 注册时 `WARN_ON` 守顺序；运行时遇到未知裁决 `WARN_ON_ONCE` | `NF_DROP` 由 core 释放包；`NF_STOLEN` 表示钩子已接管 | `net/netfilter/core.c:186,616,627-643`；`include/linux/netfilter.h:98-110` |

### 3.2 循环与流控对应物

| 实例 | 谁持有循环 | 节点只回答什么 | 流控 | 证据 |
|---|---|---|---|---|
| iomap | `iomap_iter` | 「[pos, pos+len) 现在对应什么」；`iomap_end` 可空 | 无 | `fs/iomap/iter.c:61,80-81,110`；`fs/iomap/buffered-io.c:600` |
| seq_file | `seq_read_iter` 的 `start/show/next/stop` | 游标怎么走，以及怎么格式化一项 | 缓冲区溢出时扩容后整段重放 | `fs/seq_file.c:226-240`；`include/linux/seq_file.h:31,206` |
| 页表遍历 | `walk_page_range`，逐级下降 | 各级「看到一个条目」的回调；`test_walk` 决定走或跳 | 回调返回非 0 即停止 | `mm/pagewalk.c:62`（`walk_pte_range`）；`mm/pagewalk.c:97`（`walk_pmd_range`）；`mm/pagewalk.c:289`（`walk_pgd_range`）；`mm/pagewalk.c:598`（`walk_page_range`）；`include/linux/pagewalk.h:70`（`mm_walk_ops`）；`include/linux/pagewalk.h:86`（`test_walk`）；`include/linux/pagewalk.h:93`（`walk_lock`） |
| pipe 缓冲区 | 各调用点经包装函数 | 一张 ops：确认、释放、偷走、加引用 | 无 | `include/linux/pipe_fs_i.h:122,267-273,281-299` |
| NAPI 轮询 | `net_rx_action` 管全局预算，`__napi_poll` 调 `poll(napi, weight)` | 最多处理 `budget` 个并如实返回个数 | 预算；超额则报错 | `net/core/dev.c:7709,7716,7890-7896` |
| 发送队列停与醒 | 驱动调宏，宏固化屏障位置 | `get_desc`（空闲描述符数）和两个阈值 | 高水位停，低水位醒，停后复查 | `include/net/netdev_queues.h:217,258,301,325` |
| 页回收三水位 | 分配慢路径判定，kswapd 后台执行 | 无回调，只有调参 | min、low、high 三档 | `include/linux/mmzone.h:709`；`mm/page_alloc.c:3602,4799` |

### 3.3 可借鉴的做法

**(a) 图在启动前整体校验：连通性与格式相容。** media controller 的做法：`__media_pipeline_start` 先收集 pad（`drivers/media/mc/mc-entity.c:802`），再逐 pad 检查「已属别的 pipeline 则拒绝」「已启用的入边调 `link_validate`」「`MEDIA_PAD_FL_MUST_CONNECT` 的 pad 必须有已启用的 link」，逐 pad 通过后写 `pad->pipe`（`drivers/media/mc/mc-entity.c:858,881,891`）；任一 pad 失败则把已写入的 `pad->pipe` 撤回并 `media_pipeline_cleanup`（`drivers/media/mc/mc-entity.c:898-912`），所以结果仍是全成或全不成。校验只在 sink 一侧做，避免同一条边校验两次（源码注释「to avoid duplicating checks」，`drivers/media/mc/mc-entity.c:831-834` 一带）。与 pipeliner 对比：pipeliner 的校验在定义时（`registerGraph` 立即 plan，`GraphRegistry.register` 调 `Planner.plan`，`pipeliner/.../runtime/GraphRegistry.java:19-22`），查的是结构和语义（违规抛 `PlanException`：环、端口、闸门位置，`pipeliner/.../plan/Planner.java:127-137,240-270,360`）；内核的校验在启动时，查的是相邻两端的数据格式是否相容，因为图是由独立探测、独立加载的部件拼出来的，定义时拿不到全貌。若业务上的图在编译期就固定，pipeliner 的时机更早，内核的做法对「按租户或按配置拼图」的场景有参考价值。

**(b) 节点声明能力，边上协商格式。** DRM bridge 链的格式协商沿链递归进行：`drm_atomic_bridge_chain_select_bus_fmts` 调 `select_bus_fmt_recursive`（`drivers/gpu/drm/drm_bridge.c:1154,1033`），依赖每个 bridge 声明自己的输入输出格式；协商先于各 bridge 的 `atomic_check`：先调 `drm_atomic_bridge_chain_select_bus_fmts`（`drivers/gpu/drm/drm_bridge.c:1292`），再用 `list_for_each_entry_reverse` 逆序调 `drm_atomic_bridge_check`（`drivers/gpu/drm/drm_bridge.c:1298,1311`）。media 一侧，`link_validate` 是可选扩展点，常见做法是直接指向通用实现 `v4l2_subdev_link_validate`（`drivers/media/v4l2-core/v4l2-subdev.c:1497`）。DAPM 则把「类型到相位」做成两张与枚举等长的表（`dapm_up_seq`、`dapm_down_seq`，`sound/soc/soc-dapm.c:74,115`，长度由 `BUILD_BUG_ON` 在编译期核对，`sound/soc/soc-dapm.c:1781-1782`），新增 widget 类型漏填相位，编译期或运行期（`WARN_ONCE`，`sound/soc/soc-dapm.c:1789-1790`）就会暴露。DAPM 的弱点也要写明：route 靠字符串名字连接，拼错只能在运行时发现，且 `snd_soc_dapm_add_routes` 只保留最后一个错误、继续处理其余 route（`sound/soc/soc-dapm.c:3272-3284`）；pipeliner 在 `build()` 里就检查边引用的 pipeline 存在，不存在则抛 `PipelinerException`（`pipeliner/.../graph/PipelineGraph.java:105-106`），在这一点上比 DAPM 严格。

**(c) 背压与预算（对应 S27）。** 内核的背压分层且各自有预算：
- 三水位：`WMARK_MIN/LOW/HIGH`（`include/linux/mmzone.h:709` 起的 `WMARK_MIN`），判定在 `__zone_watermark_ok`（`mm/page_alloc.c:3602`），慢路径里低于水位才唤醒后台回收（`mm/page_alloc.c:4799` 的 `wake_all_kswapds`）。
- 带预算的轮询：`net_rx_action` 持全局预算和时间片（`net/core/dev.c:7890-7896`），驱动的 `poll` 超额返回会被报错（`net/core/dev.c:7716`）。
- 令牌：块层拿不到 tag 就睡眠等待，天然限流（`block/blk-mq-tag.c:137,184-191`）。
- 信用额：drm_sched 每提交一个 job 加 `credit_count`，完成时减（`drivers/gpu/drm/scheduler/sched_main.c:1260,373`）。
- 发送队列的停与醒：宏把「停、复查、醒」的屏障位置固化（`include/net/netdev_queues.h:217-325`）。采用率（口径与 `shapes/enforcement.md` 3.9 节相同，按 `drivers` 下的 `.c` 文件计数）：用 `netif_txq_*`、`netif_subqueue_*` 这组封装宏的文件 18 个，直接调 `netif_stop_queue(`、`netif_stop_subqueue(` 或 `netif_tx_stop_queue(` 的 395 个，说明构形封装得对，存量迁移却很慢。

pipeliner 同样是逐跳水位加全局限流，结构相同，而且已经有高低两档水位：高水位（默认 64）时 `commit.lua` 里 `XLEN` 达到阈值即拒绝提交（`pipeliner/.../lua/commit.lua:9-14`）；被拒的线程由 `waitForRoom` 等输出通道降到低水位（默认 32）以下才重试，用作迟滞（`pipeliner/.../worker/ClusterPipelineWorker.java:216-227`）；配置见（`pipeliner/.../engine/RuntimeConfig.java:37-38,72-73`；`pipeliner/docs/backpressure.md` 第 4.1 节）；全局内存限流超限后暂停读库，降到上限的 80% 才解除（`pipeliner/.../master/BackpressureMonitor.java:77-78`）；master 还会在输入通道到高水位且输出未满时给 pipeline 加并行度（`pipeliner/.../master/BackpressureMonitor.java:53`）。差别在响应方式：内核多数是让调用者睡眠或停队列，pipeliner 是拒绝上游提交。内核 S27 的三水位里「低水位就唤醒后台、min 才让调用者同步付代价」这个分层，pipeliner 没有对应：它的低水位只用来解除拒绝，自动加并行度挂在高水位上，没有「提前启动后台」和「最低水位同步兜底」这两档。

**(d) 缓冲区所有权随数据移交。** pipe 缓冲区把所有权的四个问题放进一张 ops：`confirm` 为空视为内容可信，`try_steal` 为空视为不可偷，`release` 先把 `buf->ops` 置空再调用以防重入（`include/linux/pipe_fs_i.h:267-273,281-299`）。bio 链用引用计数把「父 bio 何时完成」绑到子 bio 全部完成（`block/bio.c:381,1728`）。netfilter 规定 `NF_DROP` 由 core 释放包，`NF_STOLEN` 表示钩子接管，钩子不得自己释放再返回 DROP（`net/netfilter/core.c:627-640`）。pipeliner 在 JVM 里没有这个问题，它的对应物是「sink 写必须幂等」和带 `writeVersion` 的版本化写（`pipeliner/.../api/SinkContext.java:15`；`pipeliner/.../api/RunContext.java:21-22`）。迁移到业务系统时可以译成一条规则：每个移交点要写明谁负责最终释放或完成，且恰好一次（对应总表 S18）。

**(e) 引擎持有循环，节点只回答一步。** `iomap_iter` 是最干净的一例：文件系统只实现 `iomap_begin`，`iomap_end` 可空，所有调用点写同一个循环 `while ((ret = iomap_iter(&iter, ops)) > 0)`（`fs/iomap/iter.c:61,80-81,110`；`fs/iomap/buffered-io.c:600`）；循环体不得自己推进位置，旧返回语义被 `WARN_ON_ONCE` 抓住（`fs/iomap/iter.c:90`）。seq_file 的 `stop` 在 `traverse` 的正常出口和溢出出口都会被调用（`m->op->stop`，`fs/seq_file.c:132,136`；`start` 返回空时的调用点未单独核实），使得「`start` 拿的锁由 `stop` 放」成立。这与 pipeliner 的 `process(Row, Collector, ctx)` 同构；内核多出来的是把「循环体里不得做什么」写进接口并用 `WARN` 守住，pipeliner 的这类约束目前多在 `docs/` 里（`pipeliner/docs/user-guide.md:487-497` 的「使用方必须遵守的约束」，如 `orderBy` 全序、`chunkKey` 分组、`useFinal()`，框架无法验证；也有少数运行时检查，如发往未声明的输出口抛异常，`pipeliner/docs/user-guide.md:265`）。

## 4. 三个仓库都没有覆盖的空白，对应哪张卡

下表逐项取自 `survey/z00-existing-shapes.md` 5.2 的空白表（共 11 行有内容，加上总表另列的「版本演进」）。三个已有构形自己没有规格卡（它们是变体 P01、P02、P03）；下表列的是规格卡 S01 到 S31 里对应这些空白的那一部分，其余的卡（如 S04、S05、S07、S12）对应的是别的常见结构。卡的编号与名字以 `shapes/README.md` 总表为准；这些卡现在归在 14 个构形（X01 到 X14）下面。

| 空白（z00 5.2 的措辞） | 三个仓库的现状 | 对应的卡 | 为什么是它 |
|---|---|---|---|
| 回滚与补偿 | MyLuncher 无（`MyLuncher/.../baseservice/AbstractService.java:39-45` 只记录并重抛；`MyLuncher/src` 下无 rollback/undo/compensate）；statemachine 的 Spring 层有单次 `fire` 的事务回滚，自动推进每步一个事务、失败后标 `FAILED` 由 `resume` 续跑，无跨步骤补偿（`statemachine/README.md:99,113`；`statemachine/.../flow/DefaultFlowEngine.java:222-250,284-308`）；pipeliner 无对已写入外部系统的回滚，靠至少一次投递加幂等或版本化写（`pipeliner/docs/consistency.md:24`）；另有 `retryRun`、`rerunFrom` 重算（`pipeliner/docs/consistency.md:201`；`pipeliner/docs/operations.md:41-42`） | S08 可逆步骤梯；多方参与时用 S10 三段式协商；S09 作用域资源 | S08 是 1.3(b) 的构形：一张表、每步带撤销、引擎逆序回滚，对应 MyLuncher 的单链；S10 处理参与方互相独立的情形 |
| 规则表与决策表 | MyLuncher 示例把长度阈值写成常量（`MyLuncher/.../password/PasswordPolicy.java:6-7`），statemachine 采购示例把金额阈值写成常量（`statemachine/.../procurement/ProcurementStateMachine.java:63-67`）；pipeliner 未核实 | S23 规则表；特殊对象的例外用 S05 例外表 | 规则是数据而引擎持有遍历，BA 给的决策表可以一行对一行 |
| 多实现注册（按 key 选一个） | MyLuncher 是同接口全部按序执行（`MyLuncher/.../baseservice/AbstractService.java:29-35`）；`StateMachineRegistry` 按 code 选机器，不是选实现（`statemachine/.../statemachine/StateMachineRegistry.java:19-46`） | S02 注册与匹配表；运行时切换用 S03；每个实现者一张回调表用 S01 接口表 | 「按 key 选一个」与「全部执行」是两回事，前者才是 S02/S01 的骨架 |
| 对象生命周期 | 只有 pipeliner 有 `Lifecycle` 与 `ComponentFactory`（`pipeliner/.../api/Lifecycle.java`；`pipeliner/.../api/ComponentFactory.java`）；MyLuncher 仅有队列批消费基类自带的 `startUp`/`stopAndShutDown`，管的是它自己的线程，不是步骤对象（`MyLuncher/.../defaultprocessor/AbstractServiceQueueAsync.java:27-33`） | S15 两段式生命周期；排空用 S16 关闸排空；每租户状态用 S17 每租户实例；S09 作用域资源 | 2.4 末尾的 netdev、css 就是 S15：发布是最后一步，释放只有一个出口 |
| 背压与限流 | 只有 pipeliner 有，三层（进程内一线程一 chunk、通道水位、全局内存限流，`pipeliner/docs/backpressure.md` 第 2 节）；MyLuncher 的队列基类用无界队列（`MyLuncher/.../defaultprocessor/AbstractServiceQueueAsync.java:19`） | S27 双水位背压；层级额度用 S26 层级配额记账 | 3.3(c) 的三水位与停醒协议；S26 处理沿层级记账的配额 |
| 权限钩子 | 三者的业务扩展点都没有；pipeliner 只有管理接口的 token（`pipeliner/.../spring/security/PipelinerSecurityAutoConfiguration.java:12`；`pipeliner/docs/operations.md:21-22`） | S22 钩子点与裁决栈；S31 上下文契约、S24 操作定义表（每个操作声明权限）、S25 约束聚合、S20 事件通知链 | 业务扩展点上的权限需要「固定位置开钩子、引擎规定合并规则」，S22 给出裁决栈；S24 把权限写成操作的声明式属性 |
| 注册表与装配 | MyLuncher 反射扫描包（`MyLuncher/.../collector/ProcessorCollector.java:42-67` 一带）；`StateMachineRegistry`（`register`，`statemachine/.../statemachine/StateMachineRegistry.java:24-31`）；`GraphRegistry` 与 `ComponentResolver`（`pipeliner/.../runtime/GraphRegistry.java:19-22`；`pipeliner/.../yaml/ComponentResolver.java`） | S02；依赖没到齐时用 S14 依赖就绪与聚合装配 | S02 管匹配与绑定，S14 管「部件到齐才统一装配」 |
| 事务边界 | statemachine 最完整（`statemachine/README.md:99`）；MyLuncher 无；pipeliner 只有 Lua 原子提交（`pipeliner/.../lua/commit.lua:9-27`） | S11 校验后原子提交；不可回滚的副作用放到提交之后用 S19 边界兑现 | S11 是「在副本上改、校验后切换」；S19 对应作者「把不可回滚的副作用放到提交后」的偏好 |
| 异步 | MyLuncher 有 `runProcessorsAsync`（`MyLuncher/.../defaultprocessor/DefaultProcessorService.java:30-46`）；statemachine 除提交后监听器外无（`statemachine/.../flow/FlowListener.java` 的 `afterTransition`）；pipeliner 全异步分布式 | S18 请求对象与完成回调；串行化用 S21 事件位与单消费者；重试用 S13 乐观重试环；S19 边界兑现 | S18 要求每个异步请求自带完成回调，完成恰好一次 |
| 启动期校验强度 | MyLuncher 弱（门面只要求至少一个 processor，自动发现时只查构造与类形态，`MyLuncher/.../defaultprocessor/ProcessorPipeline.java:23-25`；`MyLuncher/.../collector/ProcessorCollector.java:209-222`）；statemachine 强（`statemachine/.../statemachine/StateMachineBuilder.java:186-238`）、pipeliner 强（`pipeliner/.../graph/PipelineGraph.java:81-118`；`pipeliner/.../plan/Planner.java:240-270`） | S01 第 3 节的登记时校验规则；S31 上下文契约；整体见配套的 `shapes/enforcement.md` | 这一项不是单张卡能填的。内核在这一项上弱于两个仓库（见 2.4），所以各卡里要把「`build()` 时检查」作为迁移新增规则补上，而不是照抄内核的强制手段 |
| 机器可核对的业务文档映射 | MyLuncher 无；statemachine 有图导出（`mermaid`、`plantUml`，`statemachine/.../support/StateMachineDiagram.java:17,39`）；pipeliner 有计划输出（`plan(graphName)`，`pipeliner/.../engine/PipelinerEngine.java:17`） | S30 单一事实源；S28 声明式字段表 | 清单写一次、由它展开出枚举、名字表、导出图，对应 2.3(e) 的 TCPM 例子 |
| 版本演进（总表另列，z00 5.2 未单列） | 三者未涉及 | S29 可扩展接口契约；能力探测用 S06 | 对外接口的保留位、未知标志拒绝、严格度分界点，是三个仓库都没有的东西 |

最后一点说明：本章只做对应，不判断优先级。哪些空白对业务系统最紧，取决于业务文档里出现的信号，见各卡第 1 节。

## 独立核对记录

**独立核对（2026-12-14）**：引用共 387 条；改写为完整路径约 45 条；行号修正约 5 条（含 VFIO 摘录范围、被算到别的文件上的几处引用）；说法按源码改写约 25 条；删除证据 0 条；补标识符约 70 条；三个仓库的陈述核对约 45 句、改写 9 句、删除 0 句。未能核实：各 VFIO 驱动实现的弧数（已删去原笔记的数字）；sched 头文件里「REVERSE」注释是否确为过时注释（只判断为疑似）；seq_file 在 start 返回空时是否调用 stop（只核实了 traverse 的两个出口）；xenbus 各驱动内部的 switch；pipeliner 的阈值是否写成常量；发送队列宏的采用率为本次 Grep 按文件的计数，与原笔记口径不同。另有约 85 条 NOID 引用已人工读过源码行，未逐条补标识符。
