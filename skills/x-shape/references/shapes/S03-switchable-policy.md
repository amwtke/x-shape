<!-- 由 tools/build_skill.py 从 shapes/S03-switchable-policy.md 生成，不要手改。原文：https://github.com/amwtke/x-shape/blob/master/shapes/S03-switchable-policy.md -->

# S03 可切换策略（Switchable Policy）

> **一句话**：机制与策略拆成两层。机制是引擎；策略实现按名字注册，满足同一份很窄的决策契约；用哪个由名字（配置或管理接口）、评分或默认值决定，可以在运行中安全切换，策略出问题时引擎自动回退到内置的默认策略；也可以启动时挑定一次、之后不换。
> **属于**：[X01 插件](X01-plugin.md)｜**填补的空白**：按 key 选实现｜**证据**：9 个独立子系统（TCP 拥塞控制、IO 调度器、cpufreq、cpuidle、clocksource、sched_ext、crypto 择优、nftables set 选型、dm/md），其中按名字切换的 5 个以上，置信度 高；评分选择与自动降级各只在 1 至 2 个子系统里完整出现，置信度 中
> **来源笔记**：z03 03.2；z08 08.4；z10 10.7；z07 7.8；z06 06.12；z20 20.10；z20 20.13；z04 04.7；z09 09.7

## 1. 什么时候用
- 业务文档说「定价 / 限流 / 路由 / 派单的算法要可配置」，并且列出了不止一种算法，运营或管理员能在后台选。
- 文档要求「在线切换，不停服」，或「灰度换一个新算法，有问题立刻退回旧的」。
- 文档说「不同租户、不同门店可以用不同的算法，没配置的用默认」。
- 文档描述「新算法上线前不能影响现有流程」「算法出错或超时要自动降级到标准算法」。
- 同一个入口有若干算法，它们对同一份输入都给得出合法答案（都能报价、都能决定限不限流、都能选出一个骑手），只是结果的取舍不同。
- 多个供应商或数据源各自带一个质量评分，系统默认用分最高的，并监控它，出问题自动换下一个。
- **不适用**：
  - 输入里的某个字段唯一决定处理方，各处理方互相换不了（采购单处理方接不了退货单）：用 S02 注册与匹配表。判别问句：同一份输入，是否有两个合法的实现都能处理？有，用 S03；没有，用 S02。
  - 只有一种算法，没有可配置的要求：直接写成函数，不要建注册表。
  - 规则本身是数据（条件加动作的清单），由引擎遍历：用 S23 规则表。
  - 先试手段 A，不行再试更贵的手段 B：用 S12 升级阶梯。S03 的回退是「整体退回默认策略」，不是逐级升级。
  - 一批配置要先校验再整体生效：用 S11。S03 只管「换哪个策略」，不管配置值本身。
  - 策略里需要碰引擎的内部数据结构才能工作：说明机制和策略的切分有误，先重新划界，不要放宽契约。

**启动时挑定一次，也照这张卡写（2026-12-27 补）**：候选有几家，用哪一家在部署或启动时就定了，运行中不换，要换就改配置后重启或重新发布。例如按配置选短信通道、按已装的组件选缓存实现。

- 照固定流程第 1、2、4 步：窄决策契约、登记时校验（只有一个位置时校验放进去的那个）、启动时按默认值、名字、评分或声明的次序挑。守 R1、R2、R3、R4（按名字登记时）、R9（用到私有区时）、R13、R14。
- 不需要：第 5 步的切换协议和关闸，第 6 步的看门狗，第 7 步防卸载的引用计数；R5、R6、R8、R12 随之不用；运行中没有用户来选，R10 也不用。第 3 步和 R7 的内置默认改为下面第三项三选一。R11 的切换审计缩成启动时记一条「选了谁、为什么」（迁移新增）。
- 要多定四件事：一、谁优先（使用者给的盖掉平台缺省、配置点名、声明的优先级）。二、两家都想当怎么办：写明是报错，还是按声明的次序，不要悄悄取第一个。三、一家都没有怎么办：内置默认、启动失败、或这个功能不启用（放一个一用就报错的占位也算这一种，报错里要写明是没有配；内核里根中断处理函数是这样，见第 4 节）。四、定了以后不许再换，不留运行中改它的入口。
- 归类口径：对照 Spring 四个项目时归到本卡的 132 条全部记「部分」，按条目文字分，其中 128 条是启动或装配时定一次（另有 1 条留有运行中重设的入口，3 条在操作首次调用时或每建一个代理时才定，没算进来）。归类时这一档仍记「部分」，差的那几环（登记表、运行中切换）写在各条的「差在哪」里。这是归类口径，不是内核证据。
- 和 S01 的分界：只有一个位置、框架只带一个实现、也没有「挑」的规则，那只是 S01 接口表加一个可替换的位置，不必套本卡。

## 2. 构形
### 框架这边：固定的流程（业务代码不能改）
1. 引擎持有机制：全部数据结构、全部对外部对象的修改，以及一份窄决策契约。契约里每个回调的调用上下文写死（例如 `struct tcp_congestion_ops` 在 `include/net/tcp.h:1275-1334` 逐个回调标了必填或可选）。
2. 引擎持有策略注册表。注册时校验必填回调（`tcp_validate_congestion_control` 在 `net/ipv4/tcp_cong.c:78-90`；`WARN_ON_ONCE(!e->ops.finish_request)` 在 `block/elevator.c:500-506`；`!gov->select` 在 `drivers/cpuidle/governor.c:83`），名字重复就拒绝（见 R4）。
3. 引擎里始终有一个内置、不可卸载的默认策略。TCP 的 reno 在启动时注册，失败即 `BUG_ON`（`net/ipv4/tcp.c:5360`）；取不到选定策略时退回它（`ca = &tcp_reno`，`net/ipv4/tcp_cong.c:224-225`）。
4. 选择有四种入口，可组合：默认值（TCP 编译期默认 `CONFIG_DEFAULT_TCP_CONG`，`net/ipv4/tcp_cong.c:311-316`）；名字（管理接口 `drivers/cpufreq/cpufreq.c:814` 的 `store_scaling_governor`，`block/elevator.c:786` 的 `elv_iosched_store`）；评分（clocksource 按评分排序入表（`clocksource_enqueue`，`kernel/time/clocksource.c:1118-1129`），选最高并允许用户按名字覆盖（`__clocksource_select` 与 `override_name`，`kernel/time/clocksource.c:1024-1073`）；cpuidle 评分更高者自动接管（`cpuidle_curr_governor->rating < gov->rating`，`drivers/cpuidle/governor.c:93-98`））；代价估计（nftables 让每个后端自报代价，引擎选优，`nft_select_set_ops` 与 `ops->estimate`，`net/netfilter/nf_tables_api.c:4589-4646`）。
5. 切换由引擎完成，顺序固定：先确认策略存在、有权限、拿到引用计数；再让旧策略停止并退出、新策略初始化并启动；新策略失败则重启旧策略（`cpufreq_set_policy`，`drivers/cpufreq/cpufreq.c:2624-2722`，失败回退在 `:2709-2722`，`policy->governor = old_gov` 后重新 `cpufreq_init_governor`）。需要时先关闸：IO 调度器切换先冻结队列（`blk_mq_freeze_queue`，`block/elevator.c:668`），再静默（`blk_mq_quiesce_queue`，`:576`），换完再恢复（`blk_mq_unfreeze_queue`，`:683`）；cpuidle 先卸下空闲处理、逐设备停用、换、再启用（`cpuidle_switch_governor`，`drivers/cpuidle/governor.c:47-70`）。
6. 可选的看门狗：引擎监控策略的行为，异常时整体退回默认。sched_ext 的做法见第 4 节。
7. 注销时靠引用计数保证使用中的策略不能被卸载（`tcp_unregister_congestion_control` 在 `net/ipv4/tcp_cong.c:124-139` 的注释；`get_governor` 在 `drivers/cpufreq/cpufreq.c:653-665` 取引用、`module_put` 在 `:842` 放回）。

### 业务这边：要填的扩展点
| 扩展点 | 含义 | 必填 | 缺省时引擎怎么做 | 调用时机与上下文 |
|---|---|---|---|---|
| 名字 | 全局唯一的策略名 | 是 | 注册被拒 | 注册时、选择时 |
| 决策回调 | 契约里的必填回调（TCP 是慢启动阈值、回撤、拥塞避免三类，`ssthresh`、`undo_cwnd`、`cong_avoid`，`net/ipv4/tcp_cong.c:78-83`） | 是 | 缺则注册被拒 | 引擎在固定上下文里调，策略只返回决定 |
| 可选回调 | 初始化、退出、状态变化通知等 | 否 | 引擎跳过 | 切换进入和退出时、状态变化时 |
| 属性位 | 例如「普通用户可选」（`TCP_CONG_NON_RESTRICTED`，`include/net/tcp.h:1227`） | 否 | 默认受限，需要特权才能选 | 选择时由引擎检查 |
| 评分或代价估计 | 注册时给的评分，或建对象时返回的代价 | 仅评分或代价选择时必填 | 无评分的策略不参与自动选择 | 注册时、建对象时 |
| 归属 | 所属模块，用于引用计数 | 是 | 无 | 选择与注销时 |

### 设计旋钮
- **选择方式**：名字（TCP、IO 调度器、cpufreq）、评分（clocksource、cpuidle）、代价估计（nftables set）、探测时给出的优先级（x86 虚拟化环境探测取最大者，`detect_hypervisor_vendor` 的 `max_pri`，`arch/x86/kernel/cpu/hypervisor.c:64-85`，只在启动时选一次，不能在线切换）。
- **切换时机**：运行中可切换（上面固定流程的全部）；启动时挑定（第 1 节末尾那一档）。后一档的内核实例：x86 虚拟化环境探测、安全模块的互斥项、根中断处理函数、arm64 的 CPU 启动方式，见第 4 节。
- **作用域**：全局一份（clocksource、cpuidle）；每对象一份（TCP 每连接单独切换，`tcp_set_congestion_control` 在 `net/ipv4/tcp_cong.c:412-444`，再叠加每网络命名空间的默认值 `tcp_set_default_congestion_control`，`:281`）；每队列一份（IO 调度器）；每策略域一份（cpufreq）。
- **切换协议**：要不要关闸。TCP 逐连接切换只做「清理旧、换指针、清零私有区、初始化新」（`tcp_reinit_congestion_control`，`net/ipv4/tcp_cong.c:250-266`），不关闸；IO 调度器必须冻结加静默；cpuidle 要停用所有设备。
- **是否有看门狗与自动回退**：sched_ext 有；cpufreq 在新策略启动失败时重启旧策略，并在驱动不允许动态切换时退到备用策略（`cpufreq_fallback_governor`，`drivers/cpufreq/cpufreq.c:2408`、`:2430`）；IO 调度器切换失败退到「无调度器」（`falling back to "none"`，`block/elevator.c:600`）；clocksource 由看门狗标记不稳定并重新选择（`__clocksource_unstable`，`kernel/time/clocksource.c:202-215`）。
- **策略私有状态放哪**：引擎提供固定大小的区域并在编译期检查（TCP 的 `icsk_ca_priv`，`net/ipv4/tcp_cubic.c:508` 的 `BUILD_BUG_ON`）；或策略自己分配、引擎给指针（IO 调度器的 `elevator_data`，`block/elevator.c:635`）。
- **作用域内是否允许策略原地更新**：TCP 允许用同名新实现原地替换旧实现（`tcp_update_congestion_control`，`net/ipv4/tcp_cong.c:146-170`，BPF 路径使用）。

### 落地时要定的事
这张卡是从内核总结的。内核进程不会中途消失，没有数据库事务，通常也只有一个实例，所以上面的流程没有提下面这几件事。业务系统落地时要逐项定下来。每一条都有检查器穷举给出的反例，见 [formal/X01-plugin.md](https://github.com/amwtke/x-shape/blob/master/formal/X01-plugin.md)。

| 要定的事或要补的要求 | 类别 |
|---|---|
| 生效策略放共享存储且不缓存，所有实例才看得到同一家 | 落地时要定 |
| 切换先清空再设新会有一段没有策略生效，除非关闸 | 补充说明 |
| 请求开始时绑定的策略要用到结束，不能中途重新读 | 落地时要定 |
| 启动时挑定、声明为撞了报错的：要让启动失败。只拒绝后来的、启动照常，等于谁先登记用谁 | 补充说明 |
| 启动时按声明的优先级取时，优先级不许并列，并列在启动时报错 | 落地时要定 |

## 3. 唯一写法规则
| 编号 | 规则 | 内核证据 | 内核里谁来检查 |
|---|---|---|---|
| R1 | 策略只做决定，对机制的影响只通过引擎提供的函数 | cpufreq 的 governor 通过 `cpufreq_driver_target` 等函数改频率（`include/linux/cpufreq.h:625`）；契约 `struct cpufreq_governor` 里没有直接写硬件的回调（`:592-606`） | 回调参数只给策略所需的对象；sched_ext 由 BPF 验证器限制可调函数（`kernel/sched/ext.c:5600` 的 `verifier_ops`）；其余仅约定 |
| R2 | 契约里每个回调的调用上下文固定，策略不得在别的上下文里调用引擎函数 | `include/net/tcp.h:1296`、`:1314` 逐个标 `(required)`；sched_ext 运行时检查调用上下文掩码（`scx_kf_allowed`，`kernel/sched/ext.c:385-390`） | sched_ext 违例一律触发整体回退；TCP 仅约定 |
| R3 | 必填回调在注册期校验，缺失直接拒绝 | `net/ipv4/tcp_cong.c:78-90`（`tcp_validate_congestion_control`）；`block/elevator.c:500-506`（`WARN_ON_ONCE`、`-EINVAL`）；`drivers/cpuidle/governor.c:83`（`gov->select`） | 注册函数的运行时返回值 |
| R4 | 名字全局唯一，重名在注册时被拒 | `net/ipv4/tcp_cong.c:104-107`（`-EEXIST`）；`drivers/cpufreq/cpufreq.c:2532-2536`（`-EBUSY`）；`block/elevator.c:523-527`（`-EBUSY`）；`drivers/md/dm-path-selector.c:108-110`（`__find_path_selector_type`，`-EBUSY`）；`drivers/cpuidle/governor.c:81`（`ret = -EEXIST`）、`:90`（`cpuidle_find_governor`）；反例：clocksource 注册路径未见重名检查（`__clocksource_register_scale`，`kernel/time/clocksource.c:1236-1262`），选择时按名字取第一个匹配（`strcmp(cs->name, override_name)`，`:1041`） | 注册函数的运行时返回值，返回码各异 |
| R5 | 切换由引擎完成，策略不能自己切换、也不能自己卸载自己 | 引用计数加 RCU：`net/ipv4/tcp_cong.c:124-139`（`synchronize_rcu`）；`drivers/cpufreq/cpufreq.c:653-665`、`:842`（`module_put`）、`:2441`（`try_module_get`）、`:2449`（`module_put`） | 模块引用计数；策略拿不到切换入口 |
| R6 | 切换顺序固定：旧的退出、新的初始化并启动、失败则恢复旧的 | `drivers/cpufreq/cpufreq.c:2700-2722`（`cpufreq_start_governor`）；`block/elevator.c:562-607`（`elevator_switch`）；`net/ipv4/tcp_cong.c:250-266`（`tcp_reinit_congestion_control`） | 仅引擎代码里有此顺序，策略接触不到 |
| R7 | 必须始终存在一个不可卸载的默认策略 | `net/ipv4/tcp.c:5360`；`net/ipv4/tcp_cong.c:224-225`；IO 调度器的「无调度器」（`strncmp(ctx->name, "none", 4)`，`block/elevator.c:570`）；sched_ext 退回内置调度类（`scx_setscheduler_class`，`kernel/sched/ext.c:4424`） | 启动期 `BUG_ON` 或内置编译；其余靠结构 |
| R8 | 策略出错时引擎自动回退到默认，并留下原因 | sched_ext：`kernel/sched/ext.c:4378`（`scx_bypass`，先保证前进）、`:4424`（`scx_setscheduler_class`）、`:4450`（`static_branch_disable`）、`:4469`（`sch->ops.exit`）；`block/elevator.c:600`（`pr_warn`） | 看门狗与统一错误出口；见第 4 节 |
| R9 | 策略私有状态不超过引擎给的固定空间 | `net/ipv4/tcp_cubic.c:508` | 编译期 `BUILD_BUG_ON` |
| R10 | 能否被普通用户选用是策略自带的属性，不是调用点上的 if | `include/net/tcp.h:1227`（`TCP_CONG_NON_RESTRICTED`）；`net/ipv4/tcp_cong.c:436-437`（`-EPERM`） | 引擎在选择函数里检查 |
| R11 | 每次切换留审计记录：谁、何时、从哪个到哪个、原因 | 内核只打日志（`kernel/sched/ext.c:4455-4467` 的 `pr_err`/`pr_info`、`block/elevator.c:600` 的 `pr_warn`、`kernel/time/clocksource.c:1070` 的 `pr_info`），没有结构化审计 | 迁移新增 |
| R12 | 策略实现不持有跨切换的状态；需要的状态放在引擎给的私有区，切换时丢弃 | 内核在切换时清零私有区（`memset(icsk->icsk_ca_priv, 0, ...)`，`net/ipv4/tcp_cong.c:258`） | 内核里是结构保证；业务里迁移新增检查 |
| R13 | 新策略接入前必须通过同一套契约测试 | 内核里 crypto 有注册即验收（`CRYPTO_ALG_TESTED` 在 `crypto/algapi.c:343` 先清除、`:395` 测试通过后才置位），其他子系统没有 | 迁移新增 |
| R14 | 启动时挑定的：挑选规则写在一处；撞了的结果是定好的（明确拒绝后来的，或按声明的优先级、点名次序取），不静默覆盖；定了以后只读 | 按优先级：`pri > max_pri`（`arch/x86/kernel/cpu/hypervisor.c:76`）；按次序：`lsm_exclusive` 已有就跳过（`security/lsm_init.c:173-178`）；拒绝后来的：`set_handle_irq` 返回 `-EBUSY`（`kernel/irq/handle.c:271-274`）；只读：`handle_arch_irq` 带 `__ro_after_init`（`kernel/irq/handle.c:24`）。业务要求「结果与登记先后无关」属迁移新增：先到先得的入口里谁先到由调用次序定。反例 `sched_clock_register`：`cd.rate > rate` 时静默返回（`kernel/time/sched_clock.c:177-186`），频率相同时后来的顶替 | 拒绝靠运行期返回值；只读靠启动末尾的 `mark_readonly`（`init/main.c:1545`，取决于配置）；优先级和次序由挑选代码在运行期执行；「写在一处」仅约定 |

## 4. 内核实例
<!-- example:begin -->
源码走读（框架的固定流程、一个实现者写了什么、写错了谁来拦；代码逐字摘录并经脚本核对）：[examples/S03-switchable-policy.md](https://github.com/amwtke/x-shape/blob/master/shapes/examples/S03-switchable-policy.md)
<!-- example:end -->

| 子系统 | 引擎在哪 | 扩展点是什么 | 规模 | 证据 |
|---|---|---|---|---|
| TCP 拥塞控制 | `net/ipv4/tcp_cong.c:93`（`tcp_register_congestion_control`）、`:412`（`tcp_set_congestion_control`）、`:281`（`tcp_set_default_congestion_control`） | `tcp_congestion_ops`（`include/net/tcp.h:1275`） | `tcp_register_congestion_control(` 出现在 20 个文件（独立核对时在内核根目录 `rg -l` 实测，含引擎与 BPF 入口） | 已读 |
| IO 调度器 | `block/elevator.c:498` 注册（`elv_register`），`:562` 切换（`elevator_switch`），`:653` 带冻结的变更（`elevator_change`） | `elevator_type`（`block/elevator.h:97`） | `elv_register(` 出现在 5 个文件（独立核对时在内核根目录 `rg -l` 实测，其中 `block/elevator.c`、`block/elevator.h` 是引擎与声明，bfq、mq-deadline、kyber 三个是策略） | 已读 |
| cpufreq | `drivers/cpufreq/cpufreq.c:2520` 注册（`cpufreq_register_governor`），`:814` 按名切换（`store_scaling_governor`），`:2624` 切换协议（`cpufreq_set_policy`） | `cpufreq_governor`（`include/linux/cpufreq.h:592`） | 注册宏用于 6 个文件（本次 rg） | 已读 |
| cpuidle | `drivers/cpuidle/governor.c:47`（`cpuidle_switch_governor`）、`:79`（`cpuidle_register_governor`） | `cpuidle_governor`，含 `rating`（`include/linux/cpuidle.h:290`） | 笔记计数 4 个，未复核 | 已读 |
| clocksource | `kernel/time/clocksource.c:1024` 选择（`__clocksource_select`），`:202` 降级（`__clocksource_unstable`），`:424` 看门狗（`clocksource_watchdog`） | `struct clocksource` 的评分字段 | 本子系统内一处完整实例 | 已读 |
| sched_ext | `kernel/sched/ext.c:4358` 回退（`scx_disable_workfn`），`:2828` 看门狗（`scx_watchdog_workfn`），`:7510` 注册（`register_bpf_struct_ops`） | `sched_ext_ops`（`kernel/sched/ext_internal.h:272`） | 仅此一处 | 已读 |
| crypto 择优 | `crypto/api.c:58-92`（`__crypto_alg_lookup`，比较 `cra_priority`）：同名取优先级最大，驱动名完全相等者直接胜出 | 算法描述里的优先级字段 | 无在线切换，每次查找时选 | 已读 |
| nftables set | `net/netfilter/nf_tables_api.c:4589`（`nft_select_set_ops`），候选是静态数组 `:4562`（`nft_set_types`） | 每个后端的 `estimate` 回调 | 7 个后端（笔记计数，未复核） | 已读，非动态注册 |
| BPF struct_ops | `include/linux/bpf.h:1987`（`struct bpf_struct_ops`）；TCP 入口 `net/ipv4/bpf_tcp_ca.c:240`（`tcp_register_congestion_control`）、`:250`（`tcp_update_congestion_control`）、`:255`（`tcp_validate_congestion_control`） | 子系统把自己的回调表交给 BPF 程序实现 | 笔记称多个子系统使用，仅复核 TCP 与 sched_ext | 已读 |

启动时挑定的实例（候选怎么来、怎么挑、之后能不能变）：

| 子系统 | 候选从哪来 | 怎么挑；两家都想当 | 一家都没有 | 定了以后 |
|---|---|---|---|---|
| x86 虚拟化环境探测 | 静态数组 `hypervisors`（`arch/x86/kernel/cpu/hypervisor.c:29`） | 取 `detect` 返回的优先级最大者（`:74-77`），同分取数组里靠前的 | `detect_hypervisor_vendor` 返回空就直接返回（`:102-105`），保留原有的平台操作 | 选择函数带 `__init`（`:98`），`x86_platform` 启动后只读（`arch/x86/kernel/x86_init.c:146`） |
| 安全模块（互斥项） | `DEFINE_LSM` 放进链接段（`include/linux/lsm_hooks.h:186-188`） | 启动参数给次序（`lsm_choose_lsm`，`security/lsm_init.c:83`），没给就用编译期的清单（`security/lsm_init.c:431-436` 的 `lsm_order_builtin`）；互斥项只留先排到的，其余停用（`:173-178`） | 没有互斥项照常启动，`lsm_exclusive` 保持为空（`:31`） | 钩子表 `static_calls_table` 启动后只读（`security/security.c:138-139`） |
| 根中断处理函数 | 直接往一个位置放（`handle_arch_irq`） | 先到先得，第二次 `return -EBUSY`（`arch/arm64/kernel/irq.c:90-93`） | arm64 放了占位的 `default_handle_irq`，一来中断就 `panic`（`arch/arm64/kernel/irq.c:77-79`） | `handle_arch_irq` 启动后只读（`arch/arm64/kernel/irq.c:87`） |
| arm64 CPU 启动方式 | 静态清单，设备树和 ACPI 各一份（`dt_supported_cpu_ops`，`arch/arm64/kernel/cpu_ops.c:25`；`acpi_supported_cpu_ops`，`:31`） | 每个 CPU 按固件描述点名（设备树用 `of_get_property`，`:68`；ACPI 用 `acpi_get_enable_method`，`:81`），再用 `strcmp` 按名字匹配（`:46`） | 固件没写返回 `-ENODEV`（`:103-104`）；名字对不上返回 `-EOPNOTSUPP`（`:106-109`） | `cpu_ops` 启动后只读（`:23`） |
| cpufreq 驱动（占位，不冻结） | 直接登记到一个位置 `cpufreq_driver` | 先到先得，已有就 `ret = -EEXIST`（`drivers/cpufreq/cpufreq.c:2932-2934`） | 策略对象要等驱动登记时才建（`subsys_interface_register`，`:2958`） | 持有者注销后可再登记（`cpufreq_driver = NULL`，`:3024`），没有新旧交接 |

### 最小真实示例
TCP 的按名切换函数 `tcp_set_congestion_control` 中的 `net/ipv4/tcp_cong.c:434-441`（`tcp_reinit_congestion_control`），选择、权限、引用计数、切换四件事由引擎在一处完成，策略作者一行也不写：
```c
	if (!ca)
		err = -ENOENT;
	else if (!((ca->flags & TCP_CONG_NON_RESTRICTED) || cap_net_admin))
		err = -EPERM;
	else if (!bpf_try_module_get(ca, ca->owner))
		err = -EBUSY;
	else
		tcp_reinit_congestion_control(sk, ca);
```
失败自动回退的完整实现在 sched_ext 的 `scx_disable_workfn`（`kernel/sched/ext.c:4358`）：`:4378` 先让引擎绕过策略以保证前进（`scx_bypass`），`:4424` 逐任务退回内置调度类（`scx_setscheduler_class`），`:4450` 关闭总开关（`static_branch_disable`），`:4469` 最后才通知策略退出（`sch->ops.exit`）。
- 触发源：看门狗发现可运行任务超时（`scx_exit(... SCX_EXIT_ERROR_STALL ...)` 在 `kernel/sched/ext.c:2813-2816`，上限 `SCX_WATCHDOG_MAX_TIMEOUT` 在 `kernel/sched/ext_internal.h:13`，30 秒）、策略自己报错、校验违例（`scx_kf_allowed` 在 `kernel/sched/ext.c:385-390`）。三者统一走 `scx_error`/`scx_exit`（`kernel/sched/ext.c:217`）。
- 注册只有一个策略可以生效：已有策略时再注册返回 `-EBUSY`（`scx_enable_state() != SCX_DISABLED`，`kernel/sched/ext.c:5079-5080`）。
- 7.0 里注册表 `bpf_sched_ext_ops`（`kernel/sched/ext.c:5600-5611`）多了 `.init` 和 `.update`，笔记只列了 `reg/unreg/check_member/init_member/validate`；`scx_root` 注释说明正在向多个调度器实例过渡（`kernel/sched/ext.c:14-18`）。

## 5. 迁移到业务系统
### 业务元素到代码元素
| 业务文档里的元素 | 代码元素 |
|---|---|
| 「定价 / 限流 / 路由 / 派单」这个决策点 | 一份窄决策契约加一个引擎（机制），业务只有一个决策入口 |
| 每种算法 | 一个策略定义对象：名字、决策函数、可选的启用与停用函数 |
| 「标准算法」「兜底算法」 | 内置默认策略，必填，不可注销 |
| 后台下拉框里的算法名 | 策略名，落在枚举或常量上；管理接口按名字切换 |
| 「按租户 / 门店配置」 | 作用域：每租户一份当前策略，另有全局默认 |
| 「在途订单怎么办」 | 切换协议：等在途请求走完再换，或新请求走新策略、在途走旧策略 |
| 「出错或超时自动降级」 | 回退规则：错误率、超时阈值，触发时整体退回默认并记录原因 |
| 「只有管理员能启用某算法」 | 策略的属性位，由引擎在切换时检查 |
| 供应商各有质量评分 | 评分选择：注册时给评分，引擎选最高，监控任务可降级 |

### 落地草图
以下为示意，不是定稿 API：
```java
enum Pricing { STANDARD, TIERED, PROMO }

Policy<PriceCtx, Price> tiered = Policy.<PriceCtx, Price>builder(Pricing.TIERED)
    .decide(ctx -> Price.of(ctx.base() * tierRate(ctx.qty())))   // 唯一决策扩展点，只读 Context
    .onActivate(ctx -> ctx.scratch().put("tiers", loadTiers()))  // 可选：切换进入时
    .onDeactivate(ctx -> ctx.scratch().clear())                  // 可选：切换离开时
    .restricted(true)                                            // 切换需要特权
    .build();

PolicySwitch<PriceCtx, Price> pricing = PolicySwitch.<PriceCtx, Price>builder("pricing")
    .builtinDefault(standard)                  // 必填，不可注销
    .register(tiered).register(promo)          // 名字重复在 build() 抛错
    .select(Selection.BY_NAME)                 // 或 BY_SCORE
    .scope(Scope.PER_TENANT)                   // 每租户一份，无配置用默认
    .switchProtocol(Switch.DRAIN_THEN_SWAP)    // 在途请求走完再换
    .fallback(Fallback.toDefault().onTimeout(Duration.ofMillis(50)).onErrorRate(0.05))
    .build();

Price p = pricing.decide(tenantId, ctx);                 // 选择、调用、超时、回退都在引擎里
pricing.switchTo(tenantId, Pricing.TIERED, operator);    // 切换只能从引擎入口发起，带审计
```
### 定义构建期应检查的规则
- 策略 build()：名字缺失、决策函数缺失、启用与停用不成对（R3）。
- 引擎 build()：没有内置默认策略（R7）、名字重复（R4）、作用域或切换协议未声明、回退规则引用了不存在的默认策略、策略名不在枚举里。
- 运行期：切换请求的目标不存在、无权限、策略正在被引用时不得注销（R5）；回退触发必须产生一条带原因的审计记录（R11）。
- 契约测试：每个注册的策略在 build() 后自动跑一遍同一套输入样本，输出须满足契约约束（R13）。

### 典型场景
- **定价策略在线切换**：标准价、阶梯价、促销价三个策略，运营按租户切换；切换时在途报价走完，新报价走新策略；新策略超时或抛错自动回退到标准价并告警。
- **限流策略可配置**：固定窗口、令牌桶、滑动窗口三种，按接口配置；默认固定窗口不可注销；策略只返回「放行或拒绝」，不直接改计数器。
- **派单与路由**：就近优先、负载均衡、时效优先三个策略；多个运力供应商各带质量评分，默认用分最高的，监控发现连续失败就降分并自动换下一个。

## 6. 与其它构形的关系
- **与 S02 注册与匹配表的区别（最容易混）**：S03 里各实现满足同一份契约、可以互换，由名字、评分或配置来选，并且能在运行中切换，选择权在配置，输入数据不决定用谁；S02 里是数据（匹配键）决定用哪个实现，各实现互不可替换，也没有「切换」这件事。判别问句：同一份输入有没有两个合法的实现都能处理？有，用 S03；没有，用 S02。两者可以叠加：S02 先按单据类型选出定价方，定价方内部的算法再用 S03 切换。
- **与三个已有构形**：MyLuncher 责任链是一个策略内部的步骤顺序，S03 选的是整条链用哪个；statemachine 定义流转，S03 可以是某个状态上的决策点（例如「超时后用哪种催办策略」）；pipeliner 数据流图的某个节点可以是一个 S03 决策点。
- **常一起用**：S16 关闸排空（切换协议里的「冻结再换」）、S09 作用域资源（启用与停用成对）、S17 每租户实例（每租户一份当前策略）、S22 钩子点与裁决栈（策略内部的合并规则）、S25 约束聚合（多个策略各给约束时取最严）。
- **容易混淆的其它构形**：S12 升级阶梯是代价递增的逐级手段，S03 的回退是整体退回默认；S23 规则表的规则是数据，S03 的策略是代码；S11 校验后原子提交管一批配置值，S03 管换哪个实现。

## 7. 给 coding agent 的约束
### 选型判据
- 文档里同一个决策点列出多种算法，且它们对同一输入都能给出合法答案，要求可配置或在线切换：选 S03。
- 文档里每种算法只服务某一类输入：选 S02，不要选 S03；只有一种算法则不建注册表，写成普通函数。
- 再问一句换一家要不要重启或重新发布：要，是启动时挑定那一档（第 1 节末尾）；不停服就要换，是运行中可切换。
### 生成代码时的硬规则（每条可写成检查）
1. 决策契约只暴露决策函数和可选的启用、停用函数，策略拿到的是只读 Context，不能拿到引擎的内部对象（检查：策略类不 import 引擎的内部包）。
2. 必须声明内置默认策略，且它不能被注销（检查：build() 断言）。
3. 名字全局唯一，用枚举或常量，不用字符串字面量。
4. 切换只能通过引擎入口发起，业务代码不得直接改「当前策略」字段（检查：当前策略字段为私有，grep 写入点）。
5. 策略不持有跨切换的状态，需要的状态放 Context 的私有区。
6. 必须声明切换协议和回退规则，二者缺一不可。
7. 每次切换与每次自动回退都写审计记录。
8. 受限策略的权限判断在引擎里，策略和调用点都不写权限 if。
9. （R14，只适用启动时挑定；这一档不适用第 2、4、6、7、8 条）挑选规则写在一处，构建时得出唯一结果；两家都想当按声明报错，或按声明的优先级、点名次序取；一家都没有按声明处理（内置默认、启动失败、功能不启用）。
10. （R14、R11，只适用启动时挑定）选定结果只读，不提供换的入口；启动时记一条选了谁、为什么。
### 验收办法
- 注册重名策略，build() 或注册抛错；缺默认策略，build() 抛错。
- 在并发请求下切换策略：无请求丢失、无请求同时看到两个策略的中间态。
- 让当前策略抛错、超时，断言自动回退到默认，且之后的请求走默认、审计里有原因。
- 切换到启用失败的新策略，断言旧策略恢复运行（对应 cpufreq 的恢复旧策略）；对每个策略跑同一套契约样本。
- 启动时挑定：让两家同时满足条件，声明为报错的，断言启动失败（只拒掉后来的一家、启动照常不算：那等于谁先登记用谁）；声明为按优先级或次序取的，打乱登记顺序后选出的仍是同一家；一家都不给，行为和声明的一致。
- 启动时挑定：启动后改配置，在用的实现不变；代码里搜不到对选定结果的第二个写入点。

**通用规矩**：除了上面的硬规则，还要守每张卡都适用的两条，见 [通用规矩](common-rules.md)：G1 缺省从严，放宽要显式写；G2 撞名、缺项、写了不生效，都当场报错。本卡已有对应规则的以本卡为准。

## 8. 遗留问题
- **z08 08.4 的切换顺序与源码相反**：笔记写「必须先注册新调度器的属性再接管」。7.0 源码里 `block/elevator.c:562-607` 的 `elevator_switch` 先在冻结加静默的状态下换掉调度器，`:627-650` 的 `elevator_change_done` 才注销旧属性、注册新属性。卡按源码写。
- **z08 08.4 说「热切换而不停服」不准**：IO 调度器切换要冻结队列（`blk_mq_freeze_queue`，`block/elevator.c:668`），期间新请求被挡住，是短暂停。落地时必须在切换协议里选「等在途走完」或「冻结」，不能假设免费。
- **md 的注册键是数字 ID，不是名字**：`drivers/md/md.c:8986-8989` 用 `xa_insert` 按 `id` 注册。md 更接近 S02（按 RAID 级别这个数据选实现）；dm 的选路器按名字注册才是 S03，注册函数 `dm_register_path_selector` 在 `drivers/md/dm-path-selector.c:98`。重名时 `r = -EBUSY` 在 `drivers/md/dm-path-selector.c:108-110`。
- **z04 04.7 的候选是静态数组，不是注册表**（笔记已自行指出，本次复核属实：`net/netfilter/nf_tables_api.c:4562` 的 `nft_set_types`）。它只能证明「代价估计」这个选择旋钮，不能算注册加切换的实例。
- **z07 7.8**：clocksource 本身没有重名检查（`__clocksource_register_scale`，`kernel/time/clocksource.c:1236-1262` 未见），笔记没提；评分选择的复现性不足，本卡补入 cpuidle（`rating`，`drivers/cpuidle/governor.c:93-98`）和 crypto（`cra_priority`，`crypto/api.c:58-92`）作为第二、第三个实例，但后者没有在线切换，前者的评分只在注册时比较一次。
- **z06 06.12 与 z03 03.2**：sched_ext 的注册表多了 `.init` 和 `.update`，`scx_root` 处于向多实例过渡的状态（`kernel/sched/ext.c:14-18`），细节可能随稳定而变；TCP 的切换细节已读，为「清理旧、换指针、清零私有区、初始化新」，不关闸，TCP ULP 一路没有复核。
- 证据偏弱：看门狗加自动降级只在 sched_ext 和 clocksource 完整出现；devfreq、thermal、cpuidle 的切换细节只读了注册函数；BPF struct_ops 只复核了 TCP 和 sched_ext 两处；带「笔记计数」的规模数字未复核。
- **独立核对（2026-12-14）**：引用共 135 条；改写为完整路径 2 条（`dm-path-selector.c` 的两处）；行号修正 3 条（`nf_tables_api.c` 区间尾 4650 改 4646；dm 选路器重名的 `-EBUSY` 实在 `drivers/md/dm-path-selector.c:108-110`，原引的第 98 行是函数定义行；`kernel/sched/ext.c:4455-4466` 改 4455-4467）；说法按源码改写 1 条（R11 里 `block/elevator.c:600` 是 `pr_warn`，原写 `pr_info`）；删除证据 0 条；补标识符约 70 条；计数抽查 4 个、修正 2 个（`tcp_register_congestion_control(` 19 改 20 个文件，`elv_register(` 4 改 5 个文件，均在内核根目录 `rg -l` 实测，5 个文件含 `block/elevator.h` 声明；`cpufreq_governor_init(` 7 个文件含头文件、6 个用户与卡一致；cpuidle 4 个 governor 属实）。未能核实：笔记计数「nftables 7 个后端」、BPF struct_ops 在 TCP 与 sched_ext 之外的使用、clocksource 其余路径是否另有重名检查。
- **2026-12-27 把「启动时挑定」单列成一档**（第 1、2、3、4、7 节）：起因是 `archs/` 里四个 Spring 项目归到本卡的 132 条全部是「部分」，大多差在启动时定一个、运行中不换。新增 R14、硬规则 9 和 10。内核证据是 x86 虚拟化探测、安全模块、根中断处理函数、arm64 CPU 启动方式，cpufreq 驱动只证明「拒绝后来的」。第 1 节里四件要定的事和三选一是从 Spring 的做法归出来的口径，不是内核证据；「结果与登记先后无关」内核里没有保证。cpuidle 驱动和其它单一全局入口没有核。
- **核对情况（2026-12-27）**：今天改动的部分由另一位逐条回源核对，包括不带行号的句子：查出 8 处，其中 2 处是错（arm64 CPU 启动方式那行只写了设备树一路，实际 ACPI 另有清单、逐个 CPU 各定一次；R14 把代码在运行期执行的优先级和次序记成「仅约定」），其余是说得不全或前后不齐（第 1 节漏交代 R2、R9、R10、R12；硬规则 9 漏了按优先级取，也漏了第 8 条在这一档不适用；验收办法没容下「后来的被拒」；没算进 128 的 3 条说法不准；`sched_clock_register` 被写在先到先得名下），已全部改正。132 条用脚本重数一致，抽查 20 条启动时定的和其余 4 条，分类没有改动。卡头「一句话」补了启动时挑定这一档。
- **形式检查回写（2026-12-27）**：给「启动时挑定」补检查时查出两处要写明的，已写进第 2 节「落地时要定的事」表最后两行和验收办法：声明为撞了报错的，只拒掉后来的一家、启动照常，结果仍取决于谁先登记，不算报错；按声明的优先级取时，优先级并列要在启动时报错。实例见 `formal/X01-plugin.md` 里 `S03_boot_first_wins`、`S03_boot_tied_priority`。
