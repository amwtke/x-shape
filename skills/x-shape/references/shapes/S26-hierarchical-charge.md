<!-- 由 tools/build_skill.py 从 shapes/S26-hierarchical-charge.md 生成，不要手改。原文：https://github.com/amwtke/x-shape/blob/master/shapes/S26-hierarchical-charge.md -->

# S26 层级配额记账（Hierarchical Charge）

> **一句话**：资源的使用记在一棵计数器树上，从叶子逐级记到根；任何一级将超过硬上限，引擎把已经记上的各级原路退回并指出是哪一级拒绝，或者先触发回收再重试；软限只把「欠债」记下来，到安全点再按超出量处置。
> **属于**：[X13 限额与流控](X13-limits-and-backpressure.md)｜**填补的空白**：配额背压（记账一半；调速一半见 S27）｜**证据**：3 个独立子系统族有层级记账（内存与 hugetlb、cgroup 的 pids/misc/设备内存、用户命名空间），另有日志事务额度作为「预留」参照，置信度 高
> **来源笔记**：z05 05.5；z05 05.6；z05 05.7；z05 05.9；z05 05.15；z05 05.18；z05「2. memory.min/low/high/max」；z18 18.2；z18 18.5；z08 08.2；z02 02.7

## 1. 什么时候用

- 业务文档写「集团、部门、个人三级额度，个人用的同时也算部门的、集团的」。
- 写「接口在途请求数（或存储空间、席位）按组织、团队、用户分级限额」，下级用量要同时计入所有上级。
- 写「超过预警线先提醒或降速，超过上限才拒绝」，即软限预警、硬限拒绝两档。
- 写「某部门要保底额度，整体吃紧、要收回额度时先不动它」（保护线）。已经被别人占走的不会因此让出来；要保证随时拿得到，见第 2 节「几个数之间要算得拢」。
- 写「申请成功后必须在结束时如数归还」（预占、释放），失败时不能留下半截占用。
- 写「调低额度时，已经超过新额度的怎么办」，需要有明确规定。

**不适用的情况，以及容易混淆的构形**

- **S27 双水位背压**：S26 回答「谁可以用多少」，是**记账**：每笔使用记在谁名下、沿哪条树向上、哪一级的限额先到。S27 回答「生产得比消费快怎么办」，是**调速**：只有一个池子，没有「谁」，靠水位让后台提速、让生产者变慢。判别办法：业务文档里有多级主体和各自额度，是 S26；只有一个队列或缓冲区、关心积压和速度，是 S27。两者常叠加：S26 的软限超出后，处置手段常借用 S27 的节流。
- **S25 约束聚合**：多方各提约束，算出一个生效值（如「取最严」）。S25 只算限额的生效值，不记用量；S26 在每次使用时拿这个生效值去比较并记账。生效限额要由上级推导时，两者连用。
- **S10 三段式协商**：多方先表态再统一生效，有人拒绝则通知已同意的取消。S26 的失败回滚是同一思想的特例，但没有「表态」阶段，直接原子加、越限就减回。需要各方做业务判断（不只是比数字）时用 S10。
- **S08 可逆步骤梯 / S09 作用域资源**：负责「多步骤失败后撤销」；S26 的回滚只在一次记账内部，跨业务步骤的归还要靠 S09 把归还登记成释放动作。
- 只有一级、只是限速（每秒多少次）：不需要层级，额度随时间自己补回来、不用归还，用 **S47 按键限速**。只限「同时在做几个」、做完归还的，用 **S48 并发名额**。

## 2. 构形

### 框架这边：固定的流程（业务代码不能改）

1. **预检与批量**：先看叶子一侧的本地预取额度（每 CPU 缓存一批），够就直接扣，不碰树（`mm/memcontrol.c:2371` 的 `consume_stock`，批量常量 `MEMCG_CHARGE_BATCH = 64` 在 `include/linux/memcontrol.h:332`）。缓存里的额度是先整批记到树上的；整批记不下就改按本次实际量记（`batch = nr_pages`，`mm/memcontrol.c:2390-2393`），仍记不下，能阻塞的调用方先回收，还不够就在拒绝前排空各 CPU 的缓存再试（`drain_all_stock`，`mm/memcontrol.c:2421-2423`；别的 CPU 上的排空只派发出去，不等它做完）。
2. **从叶到根逐级试记**：每一级先原子加，再和该级硬限比较。
3. **越限即退**：某一级新值超过硬限，立刻把这一级减回，记下失败节点，再把此前已记成功的下级逐级退回，返回失败和失败节点（`page_counter_try_charge` 里比较 `c->max`、`atomic_long_sub` 减回、`*fail = c`、`failed:` 循环调 `page_counter_cancel`，`mm/page_counter.c:142-172`）。
4. **失败后的反应**（四选一，由调用方的上下文决定）：直接失败；先对失败节点回收再整体重试；睡眠等待；强制通过（见第 6 步）。重试次数有上限，用完才失败（回收 `try_to_free_mem_cgroup_pages` 与重试，`mm/memcontrol.c:2413-2456`，`MAX_RECLAIM_RETRIES = 16`）。
5. **成功后看软限**：记账成功但用量超过软限，不拒绝，只把超出量记成「欠债」挂在当前执行者身上，并设一个「到安全点处理」的标志（`current->memcg_nr_pages_over_high += batch` 与 `set_notify_resume`，`mm/memcontrol.c:2503-2534`）。
6. **强制记账**：必须成功的流程（正在做回收的、标明不可失败的）走另一个不看限额的入口，允许暂时超限（`page_counter_charge`，注释写明不考虑任何限额，`mm/page_counter.c:76`；`mm/memcontrol.c:2484` 的 `page_counter_charge(&memcg->memory`）。
7. **安全点兑现**：返回用户态前处理欠债，先回收，回收不动就睡眠，睡多久随超出比例（超出量除以软限）的平方增长并有上限（延迟计算 `calculate_high_delay` 在 `mm/memcontrol.c:2228-2255`，上限 `MEMCG_MAX_HIGH_DELAY_JIFFIES` 在 `mm/memcontrol.c:2128`，睡眠 `schedule_timeout_killable` 在 `mm/memcontrol.c:2348`；调用点 `mem_cgroup_handle_over_high`，`include/linux/resume_user_mode.h:59`）。
8. **对称归还**：归还沿同一条路径、同一粒度逐级减（`page_counter_uncharge`，`mm/page_counter.c:179-185`）。

### 业务这边：要填的扩展点

| 扩展点 | 含义 | 必填 | 缺省时引擎怎么做 | 调用时机与上下文 |
|---|---|---|---|---|
| 树结构 | 每个节点的父节点 | 是 | 无缺省 | 创建节点时 |
| 各级限额 | 保护线、软限、硬限的数值 | 硬限必填 | 硬限无缺省；软限缺省不预警，保护线缺省 0 | 创建或调整时；调整规则见第 3 节 |
| 回收器 | 越限时能释放哪些用量 | 否 | 不回收，直接失败 | 固定流程第 4 步，持有失败节点信息 |
| 软限处置 | 欠债到安全点时怎么办（提醒、降速、排队） | 否 | 只记事件，不处置 | 固定流程第 7 步，传入超出量 |
| 强制标志 | 哪类请求可以越过硬限 | 否 | 都不可以 | 固定流程第 4、6 步 |
| 拒绝事件 | 失败时上报哪一级、哪种限额 | 否 | 只计数 | 固定流程第 3 步 |
| 预取批量 | 本地缓存一次从树上领多少 | 否 | 1（不缓存）；大于 1 时连同实例数一起声明 | 固定流程第 1 步 |
| 预占期限 | 不确认也不释放时多久收回；连同一笔预占最长占用多久一起声明 | 有预占才必填 | 无缺省 | 记账时起算 |

### 设计旋钮

- **层级深度**：内存 cgroup 任意深度；用户命名空间沿命名空间链；pids 和 misc 沿 cgroup 链（`pids_try_charge`，`kernel/cgroup/pids.c:166`；`misc_cg_try_charge`，`kernel/cgroup/misc.c:152`）。日志事务额度只有一级（`add_transaction_credits` 只操作当前事务的 `t_outstanding_credits`，`fs/jbd2/transaction.c:208-239`）。
- **限额的层次**：只有硬限（ucount、pids、misc、hugetlb、设备内存）；保护线加软限加硬限全有（内存 cgroup）。
- **超限时的反应**：直接失败（ucount、pids、misc）；回收后重试再失败（内存 cgroup 的硬限）；睡眠等待（日志事务额度：减回后等提交或腾出日志空间再整体重来，`add_transaction_credits` 里先 `atomic_sub` 减回再 `wait_event` 或 `wait_transaction_locked`，`fs/jbd2/transaction.c:233-261`）；事后节流（内存软限）。
- **快路径的批量与误差**：每 CPU 预取一批，整批先记到树上再缓存，所以节点用量不会因批量超过硬限；误差方向是提前拒绝：缓存里没用掉的也占着额度，每个缓存给它缓存着的每个节点最多压一批，祖先上是下面各份之和。另外源码注释明说「大块记账失败可能误伤并发的小块」（`page_counter_try_charge` 里 `Charge speculatively` 一段，`mm/page_counter.c:129-141`）。
- **预留与实际使用是否分开**：日志事务先按最坏情况预留，句柄结束时把整笔预留从「在途额度」里扣除（`atomic_sub(handle->h_total_credits, &transaction->t_outstanding_credits)`，`fs/jbd2/transaction.c:726-727`），实际用量另按缓冲区统计；hugetlb cgroup 另有「预留」计数器与「使用」计数器两套（使用侧与预留侧共用 `page_counter_try_charge`，`mm/hugetlb_cgroup.c:272`；归还时预留侧走 `page_counter_uncharge`，`mm/hugetlb_cgroup.c:419`）；其余不分开。
- **额度是存量还是窗口**：内存、pids 是存量，归还才减少；DAMOS 的配额是每个时间窗一份，每次施行累加 `quota->charged_sz`（`mm/damon/core.c:1967-1986`），到 `reset_interval` 后把 `charged_sz` 置 0（`mm/damon/core.c:2298-2303`），结构体 `struct damos_quota` 在 `include/linux/damon.h:258`，属于速率额度，不是层级记账。

### 落地时要定的事
这张卡是从内核总结的。内核进程不会中途消失，没有数据库事务，通常也只有一个实例，所以上面的流程没有提下面这几件事。业务系统落地时要逐项定下来。每一条都有检查器穷举给出的反例，见 [formal/X13-limits-and-backpressure.md](https://github.com/amwtke/x-shape/blob/master/formal/X13-limits-and-backpressure.md)。

| 要定的事或要补的要求 | 类别 |
|---|---|
| 「推进到第几步」要跟着用量一起落盘，不能只落用量 | 落地时要定 |
| 确认过的账不能因进程重启凭空消失 | 补充说明 |
| 预占不确认也不释放时要有对账期限，到期自动收回；期限怎么定见下面 | 落地时要定 |

**几个数之间要算得拢**。硬限、批量、实例数、保护线、预占期限，每个单看都合规，配在一起照样出事。

- **批量要比硬限小得多**。硬限 100、批量 64、4 个实例：甲领一批，实际只用 1 个；乙再领一批就是 128，超过 100，实际用量 1 就可能被拒。按固定流程第 1 步退回实际量、排空缓存能救回来（要等排空做完再试）；做不到跨实例排空的，要求 `实例数 × 批量 × 节点下缓存着的叶子数 ≤ 该节点硬限`，并且这么多的提前拒绝业务接受得了，硬限小的批量取 1。叶子很多时这条很难满足，要么做跨实例排空，要么不缓存。
- **预占期限要盖得住最长占用时间**：`预占期限 > 各次调用时限之和 + 各次等待 + 等用户确认 + 时钟误差`，盖不住就续期（S37）。硬限 50、期限 30 秒、调用最长 60 秒：第 30 秒收回 50 个，第 31 秒又放进 50 个，在途 100 个。靠定时扫描收回的，死掉的预占最多占到 `期限 + 扫描间隔`。到期只说明没报到，不证明停了，调用本身要带时限（S36）。
- **多实例不能各记各的树**。3 个实例各在内存里给 user-1 设硬限 50_000，合起来能占 150_000。节点用量放共享账本，整条路径的查和记在一个事务里；按实例分额的，`各实例分额之和 ≤ 硬限`。
- **保护线只管收回时不动谁，不预留**。集团硬限 1000，部门 A 保底 300，部门 B 先占满 1000，A 申请 1 个也被拒。要保证随时拿得到，记账时对路径上每个祖先查 `用量 + 本次量 + 路径外各子节点 max(0, 保护线 − 用量) 之和 ≤ 硬限`（和记账在同一个事务里），`build()` 另查每个节点 `保护线 ≤ 硬限`。这个式子只看直接子节点，靠 R13 的「子级保护线之和不超过父级」才护得住孙节点。上例里 B 最多占到 700。强制记账、调低硬限之后，或保护线调高时额度已被别人占走，都不保证立刻拿得到。
- **限额的关系每次调整都要重查**。软限 40_000、硬限 50_000，运行时把硬限调到 30_000，预警再也发不出来。软限等于硬限同样不会预警。
- **软限处置的最长延迟要小于请求剩余时限**。按超出量平方睡毫秒又不封顶，超出 200 就睡 40 秒，客户端 5 秒时限先到，软限成了拒绝。内核封顶 2 秒（`MEMCG_MAX_HIGH_DELAY_JIFFIES`，`mm/memcontrol.c:2128`）。

批量退回实际量和排空（内核的排空不等完成）、延迟封顶在内核里有现成写法；预占期限、多实例、记账时预留、调整时重查是**迁移新增**。

## 3. 唯一写法规则

| 编号 | 规则 | 内核证据 | 内核里谁来检查 |
|---|---|---|---|
| R1 | 先记账，再使用；记账失败就不得继续使用 | hugetlb 先记账再分配，失败走 `out_uncharge_cgroup_reservation`（`mm/hugetlb.c:2973-2975`）；内存页先 `try_charge` 再 `commit_charge`（`mm/memcontrol.c:4745-4749`） | 仅约定（返回值要由调用方检查；函数名里的 `try` 和返回 `bool`/错误码是唯一提示） |
| R2 | 子级用量同时计入所有祖先，遍历顺序固定为叶到根 | `for (c = counter; c; c = c->parent)`（`mm/page_counter.c:126`）；`inc_ucount` 的 `for (iter = ucounts; iter; iter = tns->ucounts)`（`kernel/ucount.c:220`）；`misc_cg_try_charge` 的 `parent_misc`（`kernel/cgroup/misc.c:165`） | 引擎独占遍历；单级退回入口 `page_counter_cancel` 也在头文件里公开（`include/linux/page_counter.h:71`），hugetlb 在迁移用量时直接用它（`mm/hugetlb_cgroup.c:211`），所以「引擎独占」只是约定的一半 |
| R3 | 失败不留残余：已经记上的各级全部退回，包括失败的那一级自己 | `page_counter_try_charge` 的 `atomic_long_sub` 与 `failed:` 循环（`mm/page_counter.c:143-144,167-171`）；`inc_ucount` 的 `fail:` 循环里 `atomic_long_dec`（`kernel/ucount.c:228-233`）；`misc_cg_try_charge` 的 `err_charge:` 里 `misc_cg_cancel_charge`（`kernel/cgroup/misc.c:178-184`）；`pids_try_charge` 的 `revert:` 里 `pids_cancel`（`kernel/cgroup/pids.c:192-195`）；两个计数器串联时，第二个（`memory`）失败要对第一个（`memsw`）`page_counter_uncharge`（`mm/memcontrol.c:2380-2382`） | 引擎结构保证；下溢时运行时警告：`page_counter_cancel` 用 `WARN_ONCE` 并把值夹到 0（`mm/page_counter.c:58-62`），`pids_cancel` 只 `WARN_ON_ONCE` 不夹值（`kernel/cgroup/pids.c:120`），`dec_ucount` 只 `WARN_ON_ONCE`（`kernel/ucount.c:242`） |
| R4 | 失败时指出是哪一级的限额 | `page_counter_try_charge` 的 `fail` 出参（`mm/page_counter.c:118-120,152`）；`pids_can_fork` 用 `pids_try_charge` 的出参 `pids_over_limit` 调 `pids_event`，把越限节点上报事件（`kernel/cgroup/pids.c:279-281`）；`misc_cg_event(type, i)`（`kernel/cgroup/misc.c:179`）；设备内存把越限池返回给调用方（`kernel/cgroup/dmem.c:676-682`） | 出参是类型签名的一部分。例外：`inc_ucount` 只返回 `NULL`，不说哪一级（`kernel/ucount.c:214-235`）。迁移时不照这个例外做 |
| R5 | 记账与归还由同一个所有者、按同样的粒度成对完成 | misc 的文档注释「Caller must use the same cgroup during the `uncharge` call」（`kernel/cgroup/misc.c:142-143`）；内存批量记账，多余的用 `refill_stock` 退回本地预取而不是丢掉（`mm/memcontrol.c:2491-2492`） | 运行时下溢警告（R3 同处）；其余仅约定 |
| R6 | 软限不拒绝，只记欠债；处置推迟到安全点，力度随超出比例增长且有上限 | `memcg_nr_pages_over_high += batch; set_notify_resume`（`mm/memcontrol.c:2530-2531`）；延迟随超出比例的平方增长（`calculate_high_delay` 里 `max_overage * max_overage`，`:2228-2255`）并有上限（`MEMCG_MAX_HIGH_DELAY_JIFFIES`，`:2128`）；注释说明推迟是为了回收时能一致地用 `GFP_KERNEL`（`:2496-2498`） | 引擎结构保证 |
| R7 | 不能阻塞的调用方越限时不进入回收或等待，直接走 `nomem`（只有带 `__GFP_NOFAIL`、`__GFP_HIGH` 的才会在那里被强制放行，见 R8），其余失败 | `if (!gfpflags_allow_blocking(gfp_mask)) goto nomem;`（`mm/memcontrol.c:2407-2408`） | 引擎结构保证 |
| R8 | 强制通过只给明确标注的请求，且仍然记账、仍然上报越限事件 | `nomem:` 只放行 `__GFP_NOFAIL \| __GFP_HIGH`（`mm/memcontrol.c:2469-2470`）；`force:` 用不看限额的入口记账并上报（`:2475-2484`）；回收自己的递归分配也放行（`:2401-2402`） | 引擎结构保证；标志由调用方自觉设置，仅约定 |
| R9 | 回收后重试有次数上限，上限耗尽走最终失败路径，不得无限循环 | `nr_retries--`（`mm/memcontrol.c:2441`），`MAX_RECLAIM_RETRIES = 16`（`mm/internal.h:610`） | 引擎结构保证 |
| R10 | 把限额调到当前用量之下的行为必须有明确规定，并选定其一 | 三种做法并存：拒绝调整并返回 `-EBUSY`（`page_counter_set_max`，`mm/page_counter.c:197-227`；hugetlb 经 `page_counter_set_max` 沿用，`mm/hugetlb_cgroup.c:609`）；先写入，再循环回收，回收不动则 `mem_cgroup_out_of_memory` 杀进程（`memory_max_write`，`mm/memcontrol.c:4442-4491`）；只写入，不处理存量，之后的记账自然失败（`misc_cg_max_write` 里 `WRITE_ONCE(cg->res[type].max, max)`，`kernel/cgroup/misc.c:254-290`） | 各资源的写入函数各实现一种，由代码结构决定；「必须选定其一」这条要求本身仅约定，内核没有检查 |
| R11 | 操作开始前按最坏情况声明用量，声明过大要在入口处报错 | 日志事务入口拒绝过大请求并返回 `-ENOSPC`（`jbd2_max_user_trans_buffers` 比较，`fs/jbd2/transaction.c:326-338`） | 入口运行时校验 |
| R12 | 保护线（保底额度）的生效值只能在自顶向下的遍历里计算 | `page_counter_calculate_protection` 注释「This function is not stateless」（`mm/page_counter.c:411-423`） | 仅约定（注释） |
| R13 | 定义期和每次调整时校验：软限不大于硬限，子级保底总和不超过父级可保护的量（父级的保护线；父级是顶层节点时取它的硬限） | 内核里没有：`memory.high` 写入不与 `max` 比较（`memory_high_write` 只 `page_counter_set_high`，`mm/memcontrol.c:4390-4421`），子级 `max` 可以大于父级，只在记账时由祖先挡住 | **迁移新增** |
| R14 | 引擎的虚拟根不设限，直接记在根上的账跳过；业务声明的顶层节点（如集团）不是它，照常记账和设限 | 根上没有限额文件（`CFTYPE_NOT_ON_ROOT`，`mm/memcontrol.c:4657-4658`、`kernel/cgroup/pids.c:395`）；`try_charge` 对 `mem_cgroup_is_root` 直接返回 0（`mm/memcontrol.c:2551-2556`），子级的账仍累加到根计数器（`&parent->memory`，`mm/memcontrol.c:3845`）；pids 的循环条件 `parent_pids(p)` 排除根（`kernel/cgroup/pids.c:170`） | 引擎结构保证 |
| R15 | 预占到期收回和确认、释放在同一条记录上互斥：收回之后到达的确认要拒绝，释放变成空操作 | 内核记账没有到期收回 | **迁移新增**；检查办法：收回后再确认、再释放各测一次 |

## 4. 内核实例
<!-- example:begin -->
源码走读（框架的固定流程、一个实现者写了什么、写错了谁来拦；代码逐字摘录并经脚本核对）：[examples/S26-hierarchical-charge.md](https://github.com/amwtke/x-shape/blob/master/shapes/examples/S26-hierarchical-charge.md)
<!-- example:end -->


| 子系统 | 引擎在哪 | 扩展点是什么 | 规模 | 证据 |
|---|---|---|---|---|
| 内存 cgroup | `mm/page_counter.c`（计数器）、`mm/memcontrol.c`（记账阶梯与软限） | 父子关系；`min/low/high/max` 四个数值 | 一个计数器类型，被 memory、memsw、swap 三个计数器和 tcp 记账共用 | `page_counter_try_charge`，`mm/page_counter.c:118-172`；`try_charge_memcg`，`mm/memcontrol.c:2355-2548`；`tcpmem` 记账，`mm/memcontrol-v1.c:2202` |
| hugetlb cgroup | `mm/hugetlb_cgroup.c` | 每种大页一对计数器（使用、预留），限额值 | 直接复用上面的计数器 | `page_counter_try_charge`，`mm/hugetlb_cgroup.c:272-275` |
| 设备内存 cgroup | `kernel/cgroup/dmem.c` | 每个区域一个池，限额值 | 复用同一计数器，失败时把越限池交给调用方以便回收 | `ret_limit_pool` 出参，`kernel/cgroup/dmem.c:676-682` |
| pids 与 misc cgroup | `kernel/cgroup/pids.c`、`kernel/cgroup/misc.c` | 限额值；misc 另有每种资源的容量 | 各自手写同一套「加、越限、退回」，没有复用计数器 | `pids_try_charge`，`kernel/cgroup/pids.c:166-198`；`misc_cg_try_charge`，`kernel/cgroup/misc.c:152-185` |
| 用户命名空间计数 | `kernel/ucount.c` | 每种类型在每个命名空间的上限 | 12 处调用（命名空间创建、fanotify、inotify 等；口径：源码根下 `rg -n '\binc_ucount\(' --glob '*.[ch]'`，去掉定义和头文件声明） | `inc_ucount`，`kernel/ucount.c:214-235`；调用点如 `kernel/pid_namespace.c:66` 的 `inc_ucount`、`fs/namespace.c:4177` 的 `inc_ucount` |
| 日志事务额度 | `fs/jbd2/transaction.c` | 调用方按操作估算块数 | 只有一级，越限时等待而不是失败 | `add_transaction_credits`，`fs/jbd2/transaction.c:208-293,326-338,726-727`（`t_outstanding_credits`、`-ENOSPC`） |

独立子系统按族算 4 个：内存管理（内存、hugetlb）、cgroup 控制器（pids、misc、设备内存）、用户命名空间、文件系统日志；按实现者算 7 处。日志事务只有一级，是「预留」旋钮的参照，不算层级。因此层级记账的严格复现是 3 个族。

### 最小真实示例

`kernel/ucount.c:220-231`。遍历（第 1 行）、逐级比较（第 5 行）、`fail:` 之后的回滚循环（第 9-12 行）都由构形决定，业务只提供每级的限额 `ucount_max`。

```c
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
```

## 5. 迁移到业务系统

### 业务元素到代码元素

| 业务文档里的元素 | 代码元素 |
|---|---|
| 一种被限额的资源（在途请求数、存储空间、席位）；按周期复位的调用次数不归本卡 | 一个枚举常量 `Dim`；每种资源一棵独立的树 |
| 组织结构（集团、部门、个人） | 树的节点，`node(id, parentId)` 一行一个；叶子是实际消费者 |
| 保底额度 | 节点的 `protect`；只在整体吃紧、需要回收时被尊重 |
| 预警线 | 节点的 `soft`；超过后记账仍成功，结果带「超出量」 |
| 上限 | 节点的 `hard`；超过则记账失败，结果指明哪个节点 |
| 一次申请 | `tryCharge(dim, leafId, amount, ctx)`，返回一个持有凭证的 `Charge` 对象 |
| 一次归还 | `Charge.release()`，凭证里已记着叶子和数量，不让调用方再传 |
| 预占后确认（如金额真的花掉了） | `Charge.confirm()`；账留在树上，撤销或退款时才归还 |
| 「超限时先清理再试」 | 回收器扩展点，例如释放过期的预占 |
| 「预警后要做什么」 | 软限处置扩展点，在请求结束的统一位置执行 |
| 「紧急业务不受限」 | 强制标志，由枚举列出哪几类请求可用，每次使用留审计 |
| 调整额度 | `setHard(node, value)`；定义里写明低于当前用量时拒绝还是放行 |

### 落地草图

示意，不是定稿 API。

```java
QuotaTree tree = QuotaTree.builder("inflight-calls")                 // 一棵树对应一种资源
    .node("group",  null,     Limits.hard(1_000_000).soft(800_000))
    .node("dept-a", "group",  Limits.hard(400_000).soft(300_000).protect(100_000))
    .node("user-1", "dept-a", Limits.hard(50_000).soft(40_000))
    .onLowerBelowUsage(LowerPolicy.REJECT)                      // 调低额度的规定，必填
    .reclaimer((ctx, failed) -> reservations.releaseExpired(failed.id()))   // 扩展点，可选
    .reservation(Duration.ofSeconds(60), Duration.ofSeconds(45))  // 预占期限、最长占用时间，前者要大
    .onOverSoft((ctx, node, over) -> notifier.warn(node.id(), over))        // 扩展点，可选
    .build();                                                   // 校验见下一节

// 业务代码：只做一次申请，其余由引擎完成
ChargeResult r = tree.tryCharge(Dim.INFLIGHT_CALLS, "user-1", 1, ctx);
switch (r.kind()) {
    case GRANTED         -> { try (Charge c = r.charge()) { callUpstream(ctx); } }   // 关闭即归还
    case GRANTED_OVER_SOFT -> { try (Charge c = r.charge()) { callUpstream(ctx); } } // 软限预警已排队
    case REJECTED        -> throw new QuotaExceeded(r.failedNode(), r.limitKind());  // 指明哪一级
}
```

### 定义构建期应检查的规则

- 节点 id 唯一、父节点存在、无环、只有一个顶层节点（`parentId` 为空；它是业务声明的节点，不是 R14 的虚拟根）（对应 R2、R14）。
- 每个节点 `soft <= hard`；子级 `protect` 之和不超过父级可保护的量（R13，迁移新增）；`setHard` 等调整走同一套检查。
- 子级 `hard` 大于父级 `hard` 时给警告而不是报错，因为内核允许，上级会挡住（R13）。
- 必须声明「调低额度到当前用量之下」的策略（R10）。
- 回收器、软限处置如果声明了，必须能在不持有树内部状态的情况下执行（R6、R7）；声明了强制标志的请求类别必须来自枚举（R8）。
- 同一资源不得有两个根；一个节点不得同时挂在两棵树上（R5）。
- 批量大于 1 且不能跨实例排空时，每个叶子 `实例数 × 批量 ≤ hard`，祖先再乘叶子数。
- 用预占又不续期的：`预占期限 > 声明的最长占用时间`；声明了多实例、账本在内存里又没按实例分额的，报错。开了记账时预留的：每个节点 `protect <= hard`。

### 典型场景

- **集团、部门、个人三级额度**：金额或点数按叶子扣，同时扣部门和集团；任何一级不够，整笔不扣，并告诉用户是哪一级额度用完。
- **在途请求分级限额**：组织、团队、用户三级；超过软限给调用方返回预警头并通知管理员，超过硬限返回 429，响应里带上拒绝的层级。
- **试用额度加保底**：某核心部门设保底额度，整体吃紧、需要收回额度时先不动它；部门管理员调低上限时，定义里写明是拒绝还是允许存量超限。

## 6. 与其它构形的关系

- **与 S27 双水位背压的区别（重点）**：S26 是**记账**，回答「谁可以用多少」。它有多个主体，每个主体有自己的额度，一笔使用要同时记在一条路径上的所有节点；拒绝是按额度拒绝，可以指出是谁的额度用完。S27 是**调速**，回答「生产得比消费快怎么办」。它面对的是一个共享的缓冲区或池子，没有「谁」，只有当前水位；反应不是拒绝而是让后台加速、让生产者变慢，并且有两个不同的阈值防抖。检查办法：如果业务规则说得出「某个组织的额度」，是 S26；如果说的是「积压超过多少就怎样」，是 S27。两者的交点：S26 里「软限超过后降速」这一步，可以用 S27 的按比例节流来实现；S27 里「按租户公平地限流」则需要先有 S26 的每租户记账。内核里这个交点就是内存 cgroup 的软限，它既是 S26 的一级限额，又借用了 S27 的连续曲线节流（`calculate_high_delay`，`mm/memcontrol.c:2228-2255`）。
- **与 MyLuncher**：记账可以做成责任链的第一个处理器，归还放在链的收尾处。注意链中途异常也要归还，这一点靠 S09 的作用域释放保证，不能靠处理器自觉。
- **与 statemachine**：审批类业务里「占用额度」是进入某状态时的动作，「归还」是离开或取消时的动作。额度占用和审批通过分两步时，用 S10 的预占、确认、释放，其中的预占就是一次 S26 记账。
- **与 pipeliner**：pipeliner 的背压是逐跳的通道高水位和全局的 Redis 内存限流（`survey/z00-existing-shapes.md` 3.3 节），属于 S27，没有「按主体分级的额度」。需要按租户限制数据流量时，S26 在 pipeliner 之外加一层，每个 round 提交前记账。
- **常一起用**：S09（归还登记成释放动作）、S25（由上级推出生效额度）、S19（软限的欠债在请求结束处统一兑现）、S12（回收后重试是一个小的升级阶梯）、S16（调整额度或下线节点时先关闸排空）。
- **容易混淆**：S10（有业务判断才用）；S27（见上）；令牌桶式的速率限制（没有层级、没有归还，不是本构形，见 S47 按键限速）；几方按比例分同一股量（不拒绝谁，只决定给谁，见 S51 按权重分配）。

## 7. 给 coding agent 的约束

**选型判据**

- 业务文档出现多级主体加各自额度，并且下级用量要计入上级：选 S26。
- 出现「预警」「软限」：用 `soft`；出现「保底」：用 `protect`；出现「拒绝」：用 `hard`。三个词不得混用成一个数。
- 只有一个队列、关心积压：不是 S26，转 S27。

**生成代码时的硬规则**（每条都能写成检查）

1. 业务代码里不得出现手写的对某个节点的加减计数；所有记账只通过 `tryCharge`，所有归还只通过 `Charge.release()`（可用代码搜索检查）。
2. 每个 `tryCharge` 的返回值必须被使用；拿到 `Charge` 后必须在 try-with-resources 或 finally 中释放，确认过、要长期占着的账除外（可用静态检查）。
3. `REJECTED` 的处理必须带上 `failedNode`，不得吞掉或只返回通用错误。
4. 不得在软限处置扩展点里抛异常拒绝请求；拒绝只能来自硬限。
5. 不得为了绕过限额直接给叶子记账而不记祖先。
6. 强制标志只能在枚举列出的请求类别上使用，且每次使用都要留审计。
7. 构建期检查（第 5 节）全部通过，`build()` 不得被 try-catch 吞掉。
8. 有预占的必须声明期限；到期收回、确认、释放在同一条记录上互斥（R15）。
9. 多实例部署不得用进程内的账本各按完整硬限记账；本地缓存只能领树上已经记下的额度。

**验收办法**

- 并发测试：N 个线程同时记账、归还，最后所有节点用量回到 0；（用了批量缓存的，先排空缓存再看）；任一时刻任一节点用量不超过其硬限（R8 强制记账和调低限额留下的存量除外）。
- 回滚测试：让中间一级拒绝，检查叶子和下级用量与调用前完全一致，并检查返回的 `failedNode` 是那一级。
- 软限测试：超过软限时记账成功、处置扩展点被调用一次且超出量正确，没有记账失败。
- 调低额度测试：对「调低到用量之下」的每种策略各有一条用例。
- 重复归还测试：同一个 `Charge` 关闭两次，用量只减一次，并有告警。
- 批量测试（能跨实例排空时）：硬限 100、批量 64、4 个实例各申请 1，四个都成功；接着第二个实例每次申请 1，直到实际用量 100 都应成功（中途要排空别的实例的缓存）。
- 收回测试：硬限 50、期限 30 秒，占满后拨过期限收回，再对旧凭证确认（应被拒）和释放（用量不变）。
- 保护线测试（开了记账时预留的）：集团硬限 1000、部门 A 保护线 300，部门 B 申请 701 被拒、700 成功，随后 A 申请 300 成功。

**通用规矩**：除了上面的硬规则，还要守每张卡都适用的两条，见 [通用规矩](common-rules.md)：G1 缺省从严，放宽要显式写；G2 撞名、缺项、写了不生效，都当场报错。本卡已有对应规则的以本卡为准。

## 8. 遗留问题

- 笔记 05.6 称 `page_counter` 使用者「未全量计数」；本次只确认了 memcg（memory、memsw、swap、tcp）、hugetlb、设备内存三类直接使用者（`memsw`、`memory` 的 `page_counter_try_charge` 在 `mm/memcontrol.c:2379-2380`，`swap` 的在 `mm/memcontrol.c:5231`，`tcpmem` 的在 `mm/memcontrol-v1.c:2202`；hugetlb 的 `page_counter_try_charge` 在 `mm/hugetlb_cgroup.c:272`；设备内存的 `page_counter_try_charge` 在 `kernel/cgroup/dmem.c:676`），没有逐个统计调用点数。
- 笔记 05.7 的「子之和不超父」「启动期校验父子关系」是建议，不是内核现状；源码里 `max` 没有父子大小关系的校验，`high` 与 `max` 也不互相比较。第 3 节 R13 标为迁移新增。
- 笔记 18.5 把 ucount 说成「沿 ns 链逐级加，碰上限回滚」，与源码相符；但 `inc_ucount` 不报告越限的节点，而 `page_counter` 报告，笔记没提这个差别。ucount 还有另一个函数 `inc_rlimit_get_ucounts`（`kernel/ucount.c:295-326`）做同样的层级记账，且它在失败时的回滚路径与限额对应关系（每一级拿上一级所在命名空间的上限比较，叶子本身不设上限）与 `inc_ucount` 不同，这里没有展开。
- 笔记 05.18 说「high 是欠债推迟、不是在 charge 点阻塞」，大体正确，但源码里在欠债累计超过一批（64）且上下文可阻塞时，也会在记账点当场做一次同步回收（`__mem_cgroup_handle_over_high` 调用，`mm/memcontrol.c:2543-2546`）。「推迟」是主路径，不是唯一路径。
- 笔记 18.2 的迁移预检（`can_attach`）与 fork 预检：本次只核实了 fork 的预检与取消成对（`cgroup_can_fork`，`kernel/fork.c:2322`；`cgroup_cancel_fork`，`kernel/fork.c:2483`；`pids_try_charge` 与 `pids_uncharge`，`kernel/cgroup/pids.c:274-292`），没有读 `can_attach` 与 `cgroup_migrate_execute`。
- 笔记 08.2 的有界令牌（tag）只是单池，没有层级，也没有归还主体的概念，其等待协议（先踢队列、再挂起、挂起后再复查一次）属于 S27，不是 S26。本卡只把它作为「记账失败后等待」这个旋钮的对照，未列为实例。
- 日志事务额度只有一级，只作为「预留与实际分开」的参照；ext4 之外的使用者（ocfs2）没有核实。
- DAMOS 的配额是时间窗口速率额度，不是层级，不计入复现；它只证明「额度可以是每个窗口一份」这个旋钮。
- 业务一侧的 `Charge` 对象和 try-with-resources 写法没有在作者的三个仓库里找到先例，是示意。
- **独立核对改动（2026-12-14）**：（1）R3 原写 `kernel/cgroup/pids.c:120`、`kernel/ucount.c:242` 的下溢处理「警告并夹到 0」，源码里只有 `page_counter_cancel` 的 `WARN_ONCE` 夹到 0（`mm/page_counter.c:58-62`），`pids_cancel` 与 `dec_ucount` 只有 `WARN_ON_ONCE`（不夹值），已按源码改写。（2）R7 原写「不得进入回收或等待，直接失败」，源码是 `goto nomem`，带 `__GFP_NOFAIL`、`__GFP_HIGH` 的请求会在 `nomem:` 之后被强制放行（`mm/memcontrol.c:2407-2408,2469-2470`），已改写。（3）R10 原写「引擎结构保证，三种不可混用」，源码里三种做法分别在三个独立的写入函数里，没有任何检查要求选定其一，已改为仅约定。（4）第 4 节 ucount 调用点原写 11 处，实测 12 处（口径：源码根下 `rg -n '\binc_ucount\(' --glob '*.[ch]'`，去掉定义与头文件声明），已改。（5）R1 的 `mm/memcontrol.c:4749` 只是 `commit_charge`，`try_charge` 在 `:4745`，改为 `:4745-4749`；`MEMCG_CHARGE_BATCH = 64` 的定义在 `include/linux/memcontrol.h:332`，不在 `mm/memcontrol.c`，已补；DAMOS 窗口复位在 `mm/damon/core.c:2298-2303`（`quota->charged_sz = 0`），已补。（6）第 8 节上一条里 `kernel/cgroup/pids.c:274-295` 对应的是 `pids_can_fork`、`pids_cancel_fork`，不是 `can_attach`，已改写为 `pids_try_charge` 与 `pids_uncharge`、`kernel/cgroup/pids.c:274-292`。
- **独立核对额外确认**：逐级记账越限时，已记上的各级被退回：失败级自己先 `atomic_long_sub` 减回（`mm/page_counter.c:143-144`），`failed:` 循环再对失败级之下各级调 `page_counter_cancel`（`mm/page_counter.c:167-171`）；调用者得知是哪一级超限靠出参赋值 `*fail = c`（`mm/page_counter.c:152`）。「调限额到用量之下」三种做法：`page_counter_set_max` 里 `usage > nr_pages` 时返回 `-EBUSY`（`mm/page_counter.c:197-227`，比较在 `:199-204`）；`memory_max_write` 写入后循环回收，回收不动调 `mem_cgroup_out_of_memory` 杀进程（`mm/memcontrol.c:4442-4491`）；`misc_cg_max_write` 只写入 `cg->res[type].max`、不处理存量（`kernel/cgroup/misc.c:254-290`，赋值在 `:289-290`）。
- **独立核对（2026-12-14）**：引用共 91 条；改写为完整路径 0 条；行号修正 2 条；说法按源码改写 3 条；删除证据 0 条；补标识符约 62 条；计数抽查 1 个、修正 1 个（本卡可重跑的计数只有 ucount 调用点一项，其余为常量或行号）。未能核实：「睡眠等待」作为内存 cgroup 记账失败后的反应只在日志事务里有实例，内存 cgroup 的记账路径本身没有睡眠等待分支，固定流程第 4 步的「四选一」是跨子系统的合并描述；R12、R13 的 `page_counter_calculate_protection` 全部语义未通读。
- **2026-12-28 补了参数之间的约束**：原来批量误差写成「至多一批」且验收允许超硬限（实际内核先记树后缓存，偏差是提前拒绝，硬限 100、批量 64，甲领一批只用 1 个，乙就领不到整批）；预占期限不和调用时长挂钩（期限 30 秒、调用 60 秒，硬限 50 在途到 100）；多实例各记各的（3 实例放到 3 倍）；第 1 节把保护线说成别人不能占用（集团 1000、A 保底 300，B 先占满则 A 一个拿不到）；R14 和草图给集团设硬限对不上；草图用「关闭即归还」限接口调用量，实际只限住在途数，已改成在途请求数。第 2 节加「几个数之间要算得拢」和预取批量、预占期限两行；改 R6（原写与超出量成比例，和平方对不上）、R13、R14，新增 R15；第 5 节加检查；硬规则新增 8、9；验收改并发一条、加两条。有内核证据的是批量退回实际量与排空、根上无限额文件、延迟封顶；预占期限、R15、多实例、记账时预留、调整时重查是迁移新增。扫描报告的 8 处都改了，其中保护线只把记账时预留列为可选做法，不设为必须；「顺带看到的」只改了扩展点表里硬限必填与缺省无限的矛盾。独立核对（另一位重算了式子和反例）：查出 10 处，其中 6 处是错，已改。
