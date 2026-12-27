# S01 接口表（Ops Table）

> **一句话**：引擎持有全部调用点和调用顺序，每个实现者只交一张不可变的、类型化的回调表加一块私有数据区，不反过来驱动流程。
> **属于**：[X01 插件](X01-plugin.md)｜**填补的空白**：按 key 选实现、权限钩子｜**证据**：10 个以上独立子系统（VFS、块层、网络协议族、cpufreq、regulator、watchdog、target、RDMA、KVM、phylib），置信度 高
> **来源笔记**：z02 02.1、z02 特别问题 1；z08 08.1；z03 03.13、03.15、03.17、03.18；z18 18.1；z10 10.1、10.5；z21 21.5、21.7、21.19、z21 特别问题 1；z20 20.2、20.3；z11 11.2；z12 12.6、12.14；z17 17.1；z15 15.5；z05 05.17；z19 ops 计数行

<!-- figure:begin -->
<img src="figures/S01-ops-table.svg" alt="S01 接口表" width="440">

**读图**：左边是核心，中间一列空心环是它规定的扩展点，核心只通过扩展点往下调。右边橙色的实现者把自己的函数填进去（环里的点）；没填的那个扩展点留空，由核心走默认行为。
<!-- figure:end -->

## 1. 什么时候用
- 业务文档说「每种渠道（支付、物流、短信）都要支持这一组操作」，操作清单对所有渠道相同，只是做法不同。
- 业务文档说「新增一种单据类型不改主流程」，主流程的步骤和顺序由平台规定，各类型只填自己的做法。
- 业务文档说「某个操作有的渠道不支持」，并且需要写清楚不支持时平台怎么办：报错、跳过、还是走通用做法。
- 业务文档要求「所有对渠道的调用统一打点、统一鉴权、统一限流」：这些横切动作需要一个唯一的挂载位置。
- 业务文档说「渠道接入时要做合法性检查」：必填操作缺失、两个互斥操作同时提供，要在接入（启动）时发现，不要等到第一笔交易。
- 业务文档说「把一棵树或一张清单从头到尾过一遍，每一项由业务决定继续、跳过还是停」：见第 2 节的「一种常见用法：遍历回调」。
- 不适用：要在运行时按评分或名字切换同一机制下的不同策略，用 S03；只是按输入特征挑出第一个能处理的实现，用 S04；接口清单本身（每个对外接口一行，带权限、幂等、审计属性），用 S24。
- **与 S24 的区别（最易混淆）**：S01 的一张表属于「一个实现者」，行是引擎规定的操作位置（扩展点），内容是该实现者的函数，有多少个实现者就有多少张表，表里没有权限、幂等这类属性，属性在引擎里。S24 的一张表属于「整个系统」，全系统只有一张，行是对外的操作，每行带声明式属性，由唯一的分发器按行执行。判别问题：「行是谁规定的？」引擎规定、每个实现者各填一遍，是 S01；业务清单规定、全系统一份，是 S24。

## 2. 构形
### 框架这边：固定的流程（业务代码不能改）
1. 引擎定义接口表的类型：每个扩展点的签名、含义、调用时机和上下文（持什么锁、能否睡眠、对象是否已就绪）。
2. 实现者在编译期声明一张 const 表，只填函数；表交给引擎登记，之后不可改（内核的 ops 实例 const 化是明确趋势，见规则 R1）。
3. 登记时引擎校验：必填扩展点非空、互斥扩展点不同时出现、成对扩展点同有同无、声明的能力与扩展点一致（见 10.1 / 21.7）。校验通过后，把「哪些扩展点已填」折算成能力位，热路径只测位。
4. 引擎为空扩展点补默认：通用实现、空对象、固定错误码或固定返回值，每个扩展点的空语义由引擎定义，只写一处。
5. 引擎持有全部调用点。每次调用经过包装函数：断言上下文、打点、挂权限与审计，再调扩展点。
6. 引擎为每个业务对象预留一块私有数据区，大小由实现者在登记时声明，引擎统一分配和释放，实现者只通过引擎给的访问器取。
7. 扩展点的返回值是封闭的裁决码，引擎按码决定下一步（继续、重试、放弃、转入下一状态）；实现者不控制流程。

### 业务这边：要填的扩展点
| 扩展点 | 含义 | 必填 | 缺省时引擎怎么做 | 调用时机与上下文 |
|---|---|---|---|---|
| 必填回调（如块层的 `queue_rq`） | 该实现者独有的核心动作 | 是 | 注册时拒绝（`block/blk-mq.c:4856-4857`，`!set->ops->queue_rq` 则 `return -EINVAL`） | 引擎在固定步骤调用，返回裁决码 |
| 选填回调，空则回落通用实现 | 多数实现者做法相同的动作 | 否 | 调通用实现（phylib `phy_config_aneg`，`drivers/net/phy/phy.c:984-996`） | 同上 |
| 选填回调，空则返回错误 | 「不支持」是合法状态 | 否 | 固定错误码，每扩展点各自规定（`unlink` 为空返回 `-EPERM`，`fs/namei.c:5459-5460`） | 同上 |
| 选填回调，空则当作「无事发生」 | 可有可无的通知 | 否 | 返回常量（`poll` 为空返回 `DEFAULT_POLLMASK`，`include/linux/poll.h:80-81`） | 同上 |
| 能力常量与标志位（如 `fop_flags`） | 用位而不用新接口表达可选能力 | 否 | 位为 0 即不具备 | 登记时读取 |
| 私有数据区大小（如 `cmd_size`） | 每个对象尾部要多大的私有区 | 否 | 0 | 对象创建时由引擎分配（`block/blk-mq.c:3611`） |

### 设计旋钮
1. **空扩展点的语义**：VFS 里同一个「空」有五种处理（回落通用、报错、必填不判空、折算能力位、返回无事常量，z02 特别问题 1），另有 `setlease` 这类「空即拒绝」要显式填通用实现才启用（z02 02.1，`Documentation/filesystems/porting.rst`）。落地时每个扩展点必须显式标注属于哪一类，不让调用点各自判空。
2. **必填校验的后果**：拒绝登记（cpufreq `drivers/cpufreq/cpufreq.c:2918-2924`、regulator `drivers/regulator/core.c:6008-6035`、watchdog `drivers/watchdog/watchdog_core.c:249`，`!wdd->ops->start` 即返回 `-EINVAL`）；只 WARN 继续（KVM `arch/x86/kvm/x86.c:10008`，`KVM_X86_OP` 里的 `WARN_ON`、cfg80211 蕴含对，z21 21.7）；降级（RDMA 缺必填则 `kverbs_provider = false`，`drivers/infiniband/core/device.c:305-309`）。业务版建议默认拒绝，降级必须显式声明。
3. **校验的写法**：逐项 if、一个大条件、蕴含对、按偏移遍历的数据表（RDMA `IB_MANDATORY_FUNC`，`drivers/infiniband/core/device.c:280`）。业务版取数据表，因为清单可被测试遍历。
4. **是否有包装层**：mac80211 的包装 `drv_sta_state` 自己断言锁与上下文（`net/mac80211/driver-ops.c:134-148`）；cfg80211 的包装只打点，锁由入口统一加（`net/wireless/rdev-ops.h` 中 `lockdep_assert` 为 0 处）。选择：断言放每个包装，还是放入口统一满足（后者见 S24）。
5. **一张表还是拆分**：按职责拆成多张（`netdev_stat_ops`、`netdev_queue_mgmt_ops`，z03 03.15）；core 表加 helper 表双层，helper 可选（DRM，z11 11.2）；三层加中间层吸收公共逻辑，实现者只填最窄的一层（serial_core，z12 12.14）；把族间差异收敛到一张表（TCP 的 v4/v6，z03 03.13）。
6. **缺省实现从哪来**：空对象桩（`sock_no_*`，如 `net/ipv4/af_inet.c:1072` 的 `sock_no_socketpair`）；描述符驱动的通用函数（regulator 的 regmap 实现，z10 10.5）；登记时复制一份再补默认（target `memcpy` 后调 `target_set_default_ops`，`drivers/target/target_core_configfs.c:486-487`）；先预填默认再由平台覆盖（`arch/x86/kernel/x86_init.c:65` 的 `x86_init`，z20 20.2）；多份表逐字段「第一个非空者生效」（RDMA 的宏 `SET_DEVICE_OP` 定义在 `drivers/infiniband/core/device.c:2687-2692`，`if (!((ptr)->name))` 才赋值）。

### 一种常见用法：遍历回调

有一类接口表，表里的方法不是「做一件事」，而是「每到一处调一次」。怎么走归框架：加锁、定位起点、写循环、收尾。实现者只交一个回调。回调不自己控制流程，只返回框架定义的裁决码（继续、跳过这一支、停下……），框架照裁决往下走。

它用的还是接口表，只是表里的方法是「每一项调一次」，所以算 S01 的一种用法，不单独立变体。

| 内核里的哪一处 | 回调能返回什么 | 框架替它做了什么 |
|---|---|---|
| VFS 目录项遍历 `d_walk`（`fs/dcache.c:1322`） | `enum d_walk_ret`（`fs/dcache.c:1307`）：继续、停、不重试、跳过这一支，共四个值 | 管锁；遇到有人改名，整棵树重走 |
| ACPI 命名空间遍历 `acpi_ns_walk_namespace`（`drivers/acpi/acpica/nswalk.c:150`） | `AE_OK`、`AE_CTRL_DEPTH`（不再往下，`drivers/acpi/acpica/nswalk.c:259`）、`AE_CTRL_TERMINATE`（`drivers/acpi/acpica/nswalk.c:264`） | 按标志在调回调前后放锁、拿锁 |
| IPv6 路由表遍历 `fib6_walk`（`net/ipv6/ip6_fib.c:2224`） | 遍历回调：0 继续、正数挂起、负数终止；清理回调：0 保留、`-1` 删当前路由、`-2` 跳过整条多路径路由 | 真的替回调执行删除；删节点时用 `FOR_WALKERS`（`net/ipv6/ip6_fib.c:1940`）修正所有在册的游标 |
| `seq_file` 的 `seq_operations`（`include/linux/seq_file.h:31`） | `show` 可以返回 `SEQ_SKIP`（`include/linux/seq_file.h:38`），意思是丢掉这一项继续；多数使用者从不返回它 | 存读到哪里，分批吐给用户 |
| netlink 分批输出 `netlink_dump`（`net/netlink/af_netlink.c:2253`） | 回调 `dump`（`include/linux/netlink.h:284`）：正数是「还有」，0 是「完」，负数是错误 | 存游标，一批一批地反复调回调 |
| 页表遍历 `mm_walk_ops`（`include/linux/pagewalk.h:70`） | 每一层页表一个回调；回调可以通过 `enum page_walk_action` 说「往下走」（`ACTION_SUBTREE`，`include/linux/pagewalk.h:102`）、「跳过这一支」（`ACTION_CONTINUE`）或「再调一次」（`ACTION_AGAIN`） | `walk_page_range`（`mm/pagewalk.c:598`）自己下探各层页表 |

检查有多强：回调返回值的范围，只有 BPF 的 verifier 做机器检查，退出时用 `retval_range_within` 判断，不在范围内就拒绝加载（`kernel/bpf/verifier.c:11272`）。其余都是普通整数或枚举，靠约定。

业界的现成参照：Java 的 `Files.walkFileTree` 配 `FileVisitResult`。回调（`FileVisitor`）每到一个文件或目录被调一次，返回 `CONTINUE`、`TERMINATE`、`SKIP_SUBTREE`、`SKIP_SIBLINGS` 四个值之一，怎么走由 JDK 管。

下面是示意，没有编译过。业务场景是遍历组织架构树：

```java
enum Walk { CONTINUE, SKIP_DEPT, STOP }                    // 框架定义的裁决码
interface DeptVisitor { Walk visit(Dept d); }              // 每到一个部门调一次

void walkOrg(Dept root, DeptVisitor v) {                   // 循环归框架，业务不写
    Deque<Dept> todo = new ArrayDeque<>(List.of(root));
    while (!todo.isEmpty()) {
        Dept d = todo.pop();
        Walk w = v.visit(d);
        if (w == Walk.STOP) return;
        if (w == Walk.CONTINUE) d.children().forEach(todo::push);   // SKIP_DEPT 就不往下
    }
}
walkOrg(root, d -> d.frozen() ? Walk.SKIP_DEPT : (d.id() == target ? Walk.STOP : Walk.CONTINUE));
```

和规则 R7 的关系：R7 管「返回值只能是框架定义的裁决码」，这一小节补的是另一半，「循环归框架」。

## 3. 唯一写法规则
| 编号 | 规则 | 内核证据 | 内核里谁来检查 |
|---|---|---|---|
| R1 | 接口表必须是 const，登记后不可改 | ops 的 const 实例 20,169 个，非 const 实例 1,568 个，归一化增长 0.67（相对 5.11.4 在收缩，z19 笔记计数，未复核） | `scripts/const_structs.checkpatch` 共 113 行类型名，`scripts/checkpatch.pl:7503-7510` 对未带 const 的实例发 `WARN("CONST_STRUCT"`；仅警告。例外：`x86_init` 先预填再覆盖，声明为 `__initdata`（`arch/x86/kernel/x86_init.c:65`，初始化结束后整个释放，不是冻结），同文件 `x86_platform`、`x86_apic_ops` 用 `__ro_after_init`（`:146`、`:174`） |
| R2 | 每个扩展点的空语义由引擎定义，只写在一处，调用点不得自行判空 | VFS 五种空处理（z02 特别问题 1）；`vfs_poll` 一处判空（`include/linux/poll.h:78-83`）；`phy_config_aneg` 一处回落（`drivers/net/phy/phy.c:984-996`） | 仅约定，由文档逐扩展点说明。反例：同一个 `vfs_read` 里 `read` 与 `read_iter` 分支各判一次（`fs/read_write.c:571-576`） |
| R3 | 登记时校验必填、互斥、成对、能力蕴含，失败即拒绝 | cpufreq 的 `driver_data`（`drivers/cpufreq/cpufreq.c:2918-2924`）；regulator `drivers/regulator/core.c:6008-6035`；watchdog `drivers/watchdog/watchdog_core.c:249`；blk-mq `block/blk-mq.c:4856-4860`（`get_budget` 与 `put_budget` 必须成对） | 登记函数里的 `-EINVAL` 或 `WARN_ON`；无统一设施，每个子系统手写。KVM 用清单宏标注必填，缺失只 WARN（`arch/x86/kvm/x86.c:10008`）。nfsd 等大表无登记期校验，只在用到时崩（z21 21.7） |
| R4 | 互斥扩展点不得同时提供 | `mmap` 与 `mmap_prepare` 互斥（`include/linux/fs.h:2053`）；`sta_state` 与 `sta_add/sta_remove`（`net/mac80211/main.c:805`） | `WARN_ON_ONCE` 或 `WARN_ON` 加拒绝。注意 `read` 与 `read_iter` 同时提供只在内核内部读路径被拒（`fs/read_write.c:526-527`），用户读路径优先 `read`（`:571`），不算机器强制的互斥 |
| R5 | 引擎在打开或登记时把扩展点是否已填折算成能力位，热路径只测位 | `fs/open.c:954-963` 设 `FMODE_CAN_READ`、`FMODE_CAN_WRITE`，`llseek` 为空清 `FMODE_LSEEK`；`vfs_llseek` 只测位（`fs/read_write.c:387-391`）；`d_op_flags`（`fs/dcache.c:1896`） | 仅约定 |
| R6 | 所有扩展点调用经包装函数，包装里断言上下文并打点 | mac80211 `drv_*`、cfg80211 `rdev_*`（z21 21.5，计数为笔记数字，未复核） | `drv_sta_state` 里的 `might_sleep`、`lockdep_assert_wiphy`（`net/mac80211/driver-ops.c:142-143`）。「不许绕过包装」无机器检查；`local->ops->` 在 `driver-ops.c` 之外仍有判空读取（`net/mac80211/agg-tx.c:623`，`net/mac80211/cfg.c:3090`），是否都是判空未逐个确认 |
| R7 | 扩展点返回值只能是引擎定义的裁决码 | `queue_rq` 返回 `blk_status_t`（`include/linux/blk-mq.h:580`，类型定义 `include/linux/blk_types.h:96`）；超时回调返回 `enum blk_eh_timer_return` 的 `BLK_EH_DONE/RESET_TIMER` 二选一（`include/linux/blk-mq.h:313-314`）；`enum lru_status`、`SHRINK_STOP`（z05 05.17） | 类型标注：`blk_status_t` 是 `u8 __bitwise`，只有 sparse 检查，编译器不拦 |
| R8 | 私有数据只通过引擎给的访问器取，大小由引擎统一分配 | `blk_mq_rq_to_pdu` / `blk_mq_rq_from_pdu`（`include/linux/blk-mq.h:993-1015`）；字段 `cb` 带 `__aligned` 声明，在 `include/linux/skbuff.h:918`， | 尺寸守卫 `BUILD_BUG_ON(sizeof(struct br_input_skb_cb) > sizeof_field(struct sk_buff, cb))`（`net/bridge/br.c:429`） |
| R9 | 实现者之间不得直接调用对方的扩展点，要复用就走引擎提供的通用实现 | 内核里通用实现放在 core（`genphy_*`、`simple_*`、`generic_*`），实现者引用的是 core 函数 | 仅约定。**迁移新增**：内核里没有查到专门检查，业务版建议用包依赖检查（实现者包不得依赖其它实现者包）在构建期强制 |
| R10 | 缺省补全发生在登记时，对副本进行，不改调用者的表 | target `memcpy` 后补默认（`drivers/target/target_core_configfs.c:486` 的 `memcpy`，`:487` 调用 `target_set_default_ops`，其定义在 `:438-463`） | 仅约定；RDMA 的合并规则是「已有非空则不覆盖」（宏 `SET_DEVICE_OP` 在 `drivers/infiniband/core/device.c:2687-2692`） |

## 4. 内核实例
<!-- example:begin -->
源码走读（框架的固定流程、一个实现者写了什么、写错了谁来拦；代码逐字摘录并经脚本核对）：[examples/S01-ops-table.md](examples/S01-ops-table.md)
<!-- example:end -->

| 子系统 | 引擎在哪 | 扩展点是什么 | 规模 | 证据 |
|---|---|---|---|---|
| VFS 文件 | `fs/open.c`、`fs/read_write.c` | `struct file_operations`（`include/linux/fs.h:1926`），另有 inode、address_space、dentry、super 四张表 | 含该结构的 `fs/**/*.c` 166 个（本卡复跑） | `fs/ext4/file.c:958` 通用实现与自写实现混用 |
| 块层 | `block/blk-mq.c` | `struct blk_mq_ops`（`include/linux/blk-mq.h:576`），必填 `queue_rq`，另有 `cmd_size` 私有区（`:541`） | 38 个文件有实例（本卡复跑，笔记写约 30） | `drivers/block/null_blk/main.c:1748` |
| cpufreq / regulator / watchdog | 各自的登记函数 | 驱动的 ops 表加描述符 | 7 个子系统有登记期校验（笔记人工枚举，z10 10.1） | `cpufreq_register_driver`（`drivers/cpufreq/cpufreq.c:2903`）、`regulator_desc->ops == NULL`（`drivers/regulator/core.c:6008`）、`!wdd->ops->start`（`drivers/watchdog/watchdog_core.c:249`） |
| 网络 phylib | `drivers/net/phy/phy.c` | `struct phy_driver`，扩展点空则回落 `genphy_*` | `drivers/net/phy` 下 64 个文件含该结构（本卡复跑） | `phy_config_aneg`（`drivers/net/phy/phy.c:984-996`） |
| 网络协议族 | `net/ipv4/tcp_ipv4.c` 等 | `proto_ops` 全扩展点填满，不支持的填 `sock_no_*` 桩；TCP 的族差异收进 `inet_connection_sock_af_ops` | `sock_no_` 出现于 66 个文件（笔记计数，未复核） | `sock_no_socketpair`（`net/ipv4/af_inet.c:1072`） |
| KVM x86 | `arch/x86/kvm/x86.c` | `struct kvm_x86_ops`（`arch/x86/include/asm/kvm_host.h:1731`），清单头 `kvm-x86-ops.h` 用 `KVM_X86_OP` 与 `_OPTIONAL` 标注必填与选填 | VMX、SVM 两个实现 | `arch/x86/kvm/x86.c:10001-10016` |
| RDMA | `drivers/infiniband/core/device.c` | `struct ib_device_ops`，17 项必填的偏移表 | 26 个驱动调用 `ib_set_device_ops`（笔记计数，未复核） | `ib_device_check_mandatory`（`drivers/infiniband/core/device.c:278-312`）、`SET_DEVICE_OP`（`:2687`） |
| target、mac80211、cgroup、tty/serial、DRM | 见 z21 21.7、21.5，z18 18.1，z12 12.14，z11 11.2 | 必填校验、`drv_*` 包装、控制器回调表、三层表、core 加 helper 双表 | 笔记计数，未复核；cgroup 控制器定义命中 16 个文件（本卡 `rg` 粗计） | `struct cgroup_subsys`（`include/linux/cgroup-defs.h:772`） |

### 最小真实示例
下面两段说明引擎怎样消化扩展点：打开文件时把已填扩展点折算成能力位 `FMODE_CAN_READ`（`fs/open.c:954-963`），登记 cpufreq 驱动时校验必填与互斥 `driver_data`（`drivers/cpufreq/cpufreq.c:2918-2924`）。

```c
if ((f->f_mode & FMODE_READ) && likely(f->f_op->read || f->f_op->read_iter))
	f->f_mode |= FMODE_CAN_READ;                       /* 954-956 扩展点折算成能力位 */
if ((f->f_mode & FMODE_WRITE) && likely(f->f_op->write || f->f_op->write_iter))
	f->f_mode |= FMODE_CAN_WRITE;                      /* 957-959 */
if ((f->f_mode & FMODE_LSEEK) && !f->f_op->llseek)
	f->f_mode &= ~FMODE_LSEEK;                         /* 960-961 空扩展点换算成「不支持」 */
```
```c
if (!driver_data || !driver_data->verify || !driver_data->init ||   /* 必填 */
    (driver_data->target_index && driver_data->target) ||          /* 互斥 */
    (!driver_data->get_intermediate != !driver_data->target_intermediate) ||  /* 成对 */
    (driver_data->adjust_perf && !driver_data->fast_switch))       /* 能力蕴含 */
	return -EINVAL;
```
注：第二段为 `drivers/cpufreq/cpufreq.c:2918-2924` 的节选，省略了 `setpolicy` 与 `online/offline` 两个条件，行内注释是本卡所加。

## 5. 迁移到业务系统
### 业务元素到代码元素
| 业务文档里的元素 | 代码元素 |
|---|---|
| 「每个渠道都要支持的操作清单」 | 扩展点接口：一个方法一个扩展点，每个扩展点在注释里写明空语义类别 |
| 一个渠道（微信、支付宝、银联） | 一个不可变的实现表对象 + 一个枚举常量作 key，一行登记 |
| 「某渠道不支持退款」 | 该扩展点留空，引擎按扩展点的空语义处理（报「不支持」或走通用做法） |
| 「渠道必须提供……，不能同时有……」 | 登记时检查的必填、互斥、成对规则，写成数据表 |
| 「所有渠道调用要鉴权、审计、限流」 | 包装层里的拦截点，扩展点函数里不出现 |
| 渠道私有的上下文（会话、签名材料） | 引擎分配的私有数据区，用类型化访问器取 |
| 扩展点返回「成功、可重试、终止」 | 封闭的裁决枚举，由引擎决定后续 |

### 落地草图
示意，不是定稿 API。

```java
public enum PayChannel { WECHAT, ALIPAY, UNIONPAY }
public enum Verdict { DONE, RETRY_LATER, ABORT }

OpsTable<PayChannel, PayCtx> wechat = OpsTable.<PayChannel, PayCtx>builder(PayChannel.WECHAT)
    .required(Op.PAY,    ctx -> wechatPay(ctx))        // 返回 Verdict
    .required(Op.QUERY,  ctx -> wechatQuery(ctx))
    .optional(Op.REFUND, ctx -> wechatRefund(ctx))     // 空则引擎报 UNSUPPORTED
    .optional(Op.CLOSE,  GenericDefaults::closeByQuery) // 引擎提供的通用实现
    .privateData(WechatSession::new)                     // 引擎创建并持有
    .build();                                            // 校验必填、互斥、成对，失败抛 OpsTableException

ChannelEngine engine = ChannelEngine.builder()
    .register(wechat).register(alipay)
    .guard(new AuditAndAuthGuard())                      // 唯一的权限与审计挂载点，包装每次扩展点调用
    .build();                                            // 缺哪个渠道的必填扩展点，这里一次报全
Verdict v = engine.invoke(PayChannel.WECHAT, Op.PAY, ctx);   // 业务只能经这个入口调用
```

### 定义构建期应检查的规则
- R3 必填扩展点非空；成对、互斥、能力蕴含规则（例如声明支持分期必须填分期扩展点）。
- R2 每个扩展点都声明了空语义类别（回落通用、报不支持、无事发生之一），缺声明则构建失败。
- R1 表对象不可变，构建后无 setter。
- R8 私有数据区的工厂已提供，且类型与扩展点函数的上下文类型一致。
- R9 实现包不依赖其它实现包（可用架构测试在构建期检查）。
- 同一个 key 只能登记一次。

### 典型场景
- 多支付渠道：支付、查询、退款、关单四个扩展点，渠道各填自己的，退款缺失时引擎统一返回「不支持」，审计和限流在包装层一处完成。
- 多物流商：下单、取消、查轨迹，缺取消的物流商由引擎降级为人工处理单。
- 多种单据类型：校验、过账、冲销三个扩展点，主流程的顺序固定在引擎，新增单据类型只增加一张表。

## 6. 与其它构形的关系
- **与已有三个仓库**：MyLuncher 的 `process(ctx)` 是只有一个扩展点的接口表；statemachine 的 Guard/Action 是挂在状态迁移上的扩展点；pipeliner 的 `Runner/Sink/GateCondition` 是一组按角色分开的扩展点接口。S01 补上它们都没有的三件事：扩展点的空语义、登记期校验、调用包装层。
- **与 S24 的区别**：S01 一个实现者一张表，行是引擎规定的扩展点，表内没有声明式属性，有多少实现者就有多少张表；S24 全系统一张表，行是对外操作，每行带权限、幂等、参数规格等属性，由唯一分发器按行执行。两者常嵌套：S24 的某一行的处理函数里，按 key 找到 S01 的某个实现者，再调它的扩展点。S24 管「对外有哪些操作、各有什么要求」，S01 管「同一个操作在不同实现者那里怎么做」。
- **常一起用**：S02（登记时带匹配条件，引擎按条件选出实现者，选中后调它的接口表）；S06（扩展点是否填写就是能力声明，缺的由通用实现兜底）；S22（扩展点的返回是裁决，由引擎合并）；S31（扩展点的调用上下文要机器可查）。
- **容易混淆**：S03（两张注册表，策略可在线切换，S01 的实现者一经登记就固定）；S05（匹配键到标志位的数据表，没有函数扩展点）；S23（规则是数据，不是函数）。区分办法：扩展点里放的是函数且每个实现者各一张，是 S01。

## 7. 给 coding agent 的约束
- **选型判据**：业务文档出现「每种 X 都支持同一组操作」且 X 的数量会增长，选 S01；操作清单本身要带权限、幂等等属性，选 S24；需要按条件挑实现，加 S02。
- **硬规则**（每条可写成检查）：
  1. 接口表类型的所有实例是不可变对象，没有 setter，没有可变集合字段（R1）。
  2. 扩展点接口的每个方法旁有一条声明，标明属于「必填 / 回落通用 / 报不支持 / 无事发生」之一，缺声明的方法编译不过或构建失败（R2）。
  3. 对扩展点的调用只出现在引擎的包装类里，全仓库其它位置检索不到直接调用扩展点函数的代码（R6）。
  4. 扩展点函数返回封闭枚举，不抛出用于流程控制的异常（R7）。
  5. 实现者的类不引用其它实现者的类（R9）。
  6. 扩展点函数里不写权限判断、审计记录、限流，这些只在包装层（R6）。
  7. 私有数据只通过引擎的访问器读写，不放进静态字段（R8）。
- **验收办法**：(a) 对每个实现者做一次「登记即通过」测试，再对故意缺必填、同时给互斥扩展点的表断言构建失败；(b) 对每个可选扩展点做「留空」测试，断言引擎按声明的空语义响应；(c) 架构测试检查规则 3、5；(d) 用一个计数扩展点函数验证包装层对每次调用只触发一次审计。

**通用规矩**：除了上面的硬规则，还要守每张卡都适用的两条，见 [通用规矩](common-rules.md)：G1 缺省从严，放宽要显式写；G2 撞名、缺项、写了不生效，都当场报错。本卡已有对应规则的以本卡为准。

## 8. 遗留问题
- 「实现者不得直接调用别的实现者」在内核没有查到专门检查，R9 是迁移新增规则，证据只有间接的（通用实现放在 core）。
- 包装层「不许绕过」没有机器强制（R6）；`local->ops->` 在包装之外的出现是判空读取还是调用，未逐个确认。
- 空扩展点五种处理的全表没有做，z02 只抽样了约 15 个扩展点。
- 非 const 实例趋势数字来自 z19 笔记，未复核；`sock_no_` 66 个文件、RDMA 26 个驱动、mac80211 包装数量等为笔记计数，未复核。
- 与笔记不符之处：(1) z02 02.1 说 `read` 与 `read_iter` 不得同时提供，源码只在内核内部读路径（`fs/read_write.c:526-527`）拒绝，用户读路径是 `read` 优先（`:571-576`），R4 已按源码改写；(2) 块层 `blk_mq_ops` 有实例的文件复跑为 38 个，笔记约 30 个；(3) Rust `#[vtable]` 的 `USE_VTABLE_ATTR` 在 `rust/macros/vtable.rs:30` 与 `:70`，笔记写 23-27、66-68；Rust 部分（z17 17.1，39 行 17 个文件）只核对了宏文件，未复核计数。
- 业务侧「权限钩子」落在包装层，内核里 cfg80211 的做法是入口统一满足（S24），两种放置位置的取舍没有定论，见旋钮 4。
- **独立核对（2026-12-14）**：引用共 70 条；改写为完整路径 2 条；行号修正 1 条；说法按源码改写 3 条（R1 的 `x86_init` 是 `__initdata` 初始化后释放而非冻结，`__ro_after_init` 的是 `x86_platform` 与 `x86_apic_ops`；R7 的 `blk_status_t` 是 `u8 __bitwise`，只有 sparse 检查，`BLK_EH_*` 属另一个枚举；R10 的 `target_set_default_ops` 调用在 `memcpy` 下一行，其定义另在别处）；删除证据 0 条；补标识符 12 条；计数抽查 3 个（`file_operations` 的 `fs/**/*.c` 166 个、`blk_mq_ops` 实例文件 38 个、`drivers/net/phy` 含 `phy_driver` 64 个，口径 `grep -rl`，均与卡一致）、修正 0 个。未能核实：z19 的 const 实例计数、`sock_no_` 66 个文件、RDMA 26 个驱动、mac80211 包装数量（均为笔记计数，未重跑）。
- **并入（2026-12-16）**：候选 C14「框架持循环的遍历加回调裁决码」并入本卡第 2 节，作为一种用法；引用取自候选页 C14 小节，已随本卡一起过 cite_check。
