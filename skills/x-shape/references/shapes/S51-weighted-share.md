<!-- 由 tools/build_skill.py 从 shapes/S51-weighted-share.md 生成，不要手改。原文：https://github.com/amwtke/x-shape/blob/master/shapes/S51-weighted-share.md -->

# S51 按权重分配（Weighted Share）

> **一句话**：几方各带一个权重，框架按比例把请求或资源分给它们。
> **属于**：[X13 限额与流控](X13-limits-and-backpressure.md)｜**填补的空白**：—（X13 里原有的变体管记账、水位和上限，没有一张管「按比例摊给几方」）｜**证据**：内核 4 家（网络里的多路径路由、IPVS、DRR 流量整形算一家，CPU 调度器，块设备的 bfq 与 iocost，内存交错分配）；「权重表、固定算法选一方、份额成比例」各家一致，「选出的一方不可用时份额给谁」各家不同。置信度 高
> **来源笔记**：2026-12-25 对照 Spring 四个项目的源码时归出（`archs/spring-cloud/out.md` 的 `Z13-11`、`Z16-12`，没有单独的例子页），再回 Linux 7.0 源码找到对应做法后升格

## 1. 什么时候用

- 业务文档写「新版本先放 5% 的流量，没问题再加到 20%、50%、全量」（灰度发布）。
- 写「三家供应商按合同比例分单：甲 50%、乙 30%、丙 20%」。
- 写「实验组和对照组各占一定比例，同一个用户始终在同一组」。
- 写「两个机房一个配置高一个配置低，按 3 比 1 分请求」。
- 写「后台任务、在线请求、报表一起抢处理能力，忙的时候按 6:3:1 分，闲的时候谁有活谁用」。
- 写「某一方临时下线，先把比例设成 0，不用删掉它」。

**不适用的情况，以及容易混淆的构形**

- 每一方有一个上限，超了就拒绝（各部门预算、各租户配额）：用 **S26 层级配额记账**。本卡不拒绝任何人，只决定这一份给谁。
- 请求里带着编号，一查表就知道归谁，每次结果一样（按渠道编码找实现）：用 **S02 注册与匹配表**。本卡的归属由比例决定。
- 几家备着，同一时刻全局只有一家生效，切换是整体换：用 **S03 可切换策略**。本卡几家同时在接。
- 一家不行了，按固定次序换下一家：是 **S12 升级阶梯**。本卡说的是大家都正常时怎么分。
- 要限的是每秒多少次（速度），不是几方之间的比例：用 **S47 按键限速**。
- 要求「严格先满足甲，甲吃不下的才给乙」：那是优先级，不是比例。

## 2. 构形

### 框架这边：固定的流程（业务代码不能改）

1. 登记：每一方带一个权重。范围在登记处校验：负数一律拒；0 要么拒，要么明确表示「暂时不分给它」。
2. 权重表或成员变了：框架在改动的入口里把分配要用的东西重算一遍（区间表、轮转步长、各方的权重总和），算完整体换上。
3. 每次分配：按固定的算法选出一方。随机数或键的哈希落区间、加权轮转、挑「按权重折算后用得最少（欠得最多）」的。分资源量的，挑中的那一刻就按预估量（已知实际量的按实际量）除以权重记到它账上，用完再按实际用量补差：只在用完后记的话，还在途的不算数，同一方会连着被挑中。
4. 有的方不可用或者此刻不想要：按事先定的办。要么从总和里拿掉、剩下的重新按比例分；要么顺给固定的下一方。一方都选不出来时回一个明确的结果，不许算出除零，也不许悄悄给默认方。按累计量挑的算法，一方回来时先把它的累计量补齐到当前水平，不让它连着补欠账。
5. 长期看，各方拿到的份额和权重成比例。框架对每一方分别计数，这一条能测。

### 业务这边：要填的扩展点

| 扩展点 | 含义 | 必填 | 缺省时引擎怎么做 | 调用时机与上下文 |
|---|---|---|---|---|
| 各方及权重 | 有哪几方，各占多少 | 是 | 无缺省；权重不写不许默认成某个值后悄悄上线 | 第 1 步登记，第 2 步重算 |
| 按什么选 | 随机，还是请求里的某个键 | 是 | 无缺省（灰度和实验要按键，分单可以轮转） | 第 3 步；不能有副作用 |
| 可用性判断 | 这一方此刻能不能接 | 否 | 全部视为可用 | 第 4 步，分配时调用，要快 |
| 不可用时的处置 | 重分给剩下的，顺给下一方，还是报错 | 否 | 在剩下的里按比例重分 | 第 4 步 |
| 用量怎么量 | 分资源量时一次用掉多少（时间、字节） | 分资源量的必填 | 分请求个数时一次记 1 | 第 3 步：挑中时先按预估量记，用完按实际量补差 |

### 设计旋钮

- **分个数，还是分资源量**：分请求的，每次选一方就完了（多路径路由 `fib_select_multipath`，`net/ipv4/fib_semantics.c:2164`；IPVS 的 `ip_vs_wrr_schedule`，`net/netfilter/ipvs/ip_vs_wrr.c:159`）。分资源量的，每份大小不一，要在用完后记账：调度器按 `calc_delta_fair` 把运行时间折算进 `vruntime`（`kernel/sched/fair.c:1306`），bfq 用 `bfq_delta(service, entity->weight)` 算虚拟完成时间（`block/bfq-wf2q.c:301`），DRR 每轮给一类补 `cl->quantum` 个字节的额度（`net/sched/sch_drr.c:406`）。只按个数分，大请求和小请求算一样，实际负担就不成比例。
- **怎么选**：落区间（路由给每方算一个区间上沿 `upper_bound`，`net/ipv4/fib_semantics.c:856`）；加权轮转（IPVS 从最大权重往下按公约数递减 `mark->cw`，`net/netfilter/ipvs/ip_vs_wrr.c:185`）；按虚拟时间挑（`__pick_eevdf`，`kernel/sched/fair.c:1010`；`bfq_first_active_entity`，`block/bfq-wf2q.c:1296`）。同一张权重表可以配两种算法：内存交错分配按进程计数轮转（`weighted_interleave_nodes`，`mm/mempolicy.c:2100`），按偏移取余落区间（`weighted_interleave_nid`，`mm/mempolicy.c:2203`）。
- **要不要粘住**：随机最均匀但同一个人每次可能换边；按键哈希落区间，同一个键稳定，键分布不均时份额也跟着偏（路由按哪些字段算哈希由 `sysctl_fib_multipath_hash_policy` 决定，`net/ipv4/route.c:2073`）。改权重时区间整体移动，原本粘住的会换边；下一跳组另有分桶模式，只挪超额那一方（`nh_res_nhge_is_ow`，`net/ipv4/nexthop.c:1749`）的桶，优先挪空闲的。
- **权重写死还是运行中调**：内核各家都允许运行中改。还有自己算权重的：内存交错的自动模式按带宽换算（`reduce_interleave_weights`，`mm/mempolicy.c:264`），手动设过以后，只要没切回自动模式就不再覆盖（判 `mode_auto`，`mm/mempolicy.c:256`）。
- **0 允许吗**：IPVS 允许 0（表示不接新的），只拒负数（`udest->weight < 0`，`net/netfilter/ipvs/ip_vs_ctl.c:1133`）；DRR（`quantum == 0`，`net/sched/sch_drr.c:81`）和内存交错（`weight == 0`，`mm/mempolicy.c:3647`）拒 0；cgroup 权重的下限是 1（`CGROUP_WEIGHT_MIN`，`kernel/sched/core.c:10086`）；下一跳组传进来的是「权重减 1」（`nexthop_grp_weight`，`include/uapi/linux/nexthop.h:25`），写不出 0。
- **分不分组**：cgroup 的权重按层级归一，iocost 每层用「自己的权重 ÷ 同层活跃者之和」连乘出 `hwa`（`block/blk-iocost.c:1211`）。
- **不可用时份额给谁**：见第 3 节 R5。

### 落地时要定的事

内核这几家的状态都在内存里、在一台机器上，进程不会半路消失。业务系统要逐项定：

| 要定的事 | 选项和后果 |
|---|---|
| 权重表放哪 | 放配置中心或库表，启动时读进内存：重启不丢比例。只放内存、靠接口临时改：重启后退回配置文件里的旧比例，灰度可能倒退 |
| 分配进度放哪（轮转指针、各方累计量） | 放内存：重启从头轮，短时间内偏向排在前面的几方。落盘或放共享缓存：比例接得上，每次分配多一次远程读写，而且它坏了要有退路。按键哈希没有进度可存 |
| 分完之后进程没了 | 分给了甲但单子没发出去：要么把「分给谁」和单据一起落库，回来照原样发；要么回来重新分，同一张单可能两次分给不同的家。要求按合同比例对账的选前者 |
| 和数据库事务的关系 | 分配结果写进业务单据的同一个事务：回滚时一起撤，但累计量如果在事务外就会多记。累计量也放进事务：并发分单都去改同一行，会排队 |
| 多个实例同时跑 | 各自随机或按键哈希：不用协调，总量上自然接近比例。各自轮转：每台单独成比例，请求量小时合起来可能明显偏（每台都从甲开始）。共享一个计数器：最准，多一个单点。按键的还要保证各实例用同一版权重表，否则同一个用户在两台上落到两边。各实例换版不会同时发生：分配时读同一份当前版本，或者把每个键第一次分到哪记下来（靠唯一键一步写入，先查后写两步不行） |

## 3. 唯一写法规则

| 编号 | 规则 | 内核证据 | 内核里谁来检查 |
|---|---|---|---|
| R1 | 分给谁由权重表、可用性和选择算法决定，调用方不指定目标 | IPVS 的 `schedule` 回调只收服务、报文和头信息（`include/net/ip_vs.h:778`）；`fib_select_multipath` 只收查到的路由、`hash` 和流信息（`net/ipv4/fib_semantics.c:2164`）。有例外：流信息里已经定了源地址时，优先选源地址对得上的下一跳，盖过按权重划的区间（`net/ipv4/fib_semantics.c:2192`） | 函数签名挡住一部分；要绕开的直接改结构体也没人拦，仅约定 |
| R2 | 权重的范围在登记处校验，之后的计算按合法值用 | 下一跳组挡超过上限的值（`net/ipv4/nexthop.c:1305`）、IPVS（`net/netfilter/ipvs/ip_vs_ctl.c:1133`）、`cpu.weight` 限在 `CGROUP_WEIGHT_MIN` 到最大值（`kernel/sched/core.c:10086`）、`io.weight` 同样限范围（`block/blk-iocost.c:3110`） | 返回错误码 |
| R3 | 权重或成员一变，派生数据在同一条改动路径里重算；权重总和为 0 时不做除法 | 路由在建表和网卡状态变化后调 `fib_rebalance`（`net/ipv4/fib_semantics.c:1527`、`net/ipv4/fib_semantics.c:1989`、`net/ipv4/fib_semantics.c:2131`）；IPVS 核心在增、改、删时调 `sched->add_dest`、`upd_dest`、`del_dest`（`net/netfilter/ipvs/ip_vs_ctl.c:1044`、`net/netfilter/ipvs/ip_vs_ctl.c:1294`）；下一跳组删成员后调 `nh_hthr_group_rebalance`（`net/ipv4/nexthop.c:2074`）。总和为 0：IPVS 算出的最大权重 `mw` 是 0 时直接走「无可用」（`net/netfilter/ipvs/ip_vs_wrr.c:171`），公约数缺省取 1（`net/netfilter/ipvs/ip_vs_wrr.c:83`） | 仅约定：漏调没有机器检查 |
| R4 | 派生数据整体换上，正在分配的读者看不到半新半旧 | 下一跳组先算好新组再 `rcu_assign_pointer`（`net/ipv4/nexthop.c:2314`）；内存交错新建一张表再发布（`mm/mempolicy.c:3667`）；IPVS 的 `wrr` 重算步长和选择都拿 `sched_lock`（`net/netfilter/ipvs/ip_vs_wrr.c:142`；后端权重本身在锁外先改了） | 仅约定。老式多路径路由不是整体换：`fib_rebalance` 用 `atomic_set` 逐个写各方的上沿（`net/ipv4/fib_semantics.c:860`），业务侧不要照这个做 |
| R5 | 确定不能用的一方不占份额：从总和里拿掉，剩下的按原比例分 | `fib_rebalance` 求和时跳过 `RTNH_F_DEAD`（`net/ipv4/fib_semantics.c:835`）；iocost 闲下来的组 `__propagate_weights(iocg, 0, 0, …)` 撤出总和（`block/blk-iocost.c:2232`）；DRR 队列空了就 `list_del_init` 出活跃链（`net/sched/sch_drr.c:397`）；IPVS 轮转跳过 `IP_VS_DEST_F_OVERLOAD`（`net/netfilter/ipvs/ip_vs_wrr.c:179`） | 仅约定。分配时临时判出坏的不重算：开了 `fib_multipath_use_neigh` 时路由按邻居状态 `fib_good_nh` 跳过（`net/ipv4/fib_semantics.c:2188-2190`），按哈希分档的下一跳组跳过 `!nexthop_is_good_nh`（`net/ipv4/nexthop.c:1457`）；跳过的那一段哈希通常顺给排在后面的好的一方（它排最后时给第一个好的），比例就偏了 |
| R6 | 一方都选不出来，要有看得见的结果 | IPVS 返回空并记日志，分「没有可用」和「全部过载」两种（`net/netfilter/ipvs/ip_vs_wrr.c:223-233`） | 返回值。下一跳组全坏时仍返回第一个成员 `nh_entries[0]`（`net/ipv4/nexthop.c:1471`），没有报错 |
| R7 | 按键分时，权重表和可用状态都没变，同一个键落到同一方 | 区间由权重和各方死活算出，选的时候拿 `hash` 比（`net/ipv4/fib_semantics.c:2194`；源地址优先见 R1）；按偏移分内存用 `ilx % weight_total`（`mm/mempolicy.c:2229`） | 仅约定 |
| R8 | 加量时已经在新版本的不退回去。键要落在固定大小的值域上、按比例划区间；不能拿键对权重总和取余，总和一变全部重排（R7 里内存交错的 `ilx % weight_total` 只保证表没变时落点不变，不保证这一条） | 内核里没有「只扩不缩」的约束：分桶模式只是尽量少挪（`net/ipv4/nexthop.c:1749`） | **迁移新增**，依据是通常的灰度做法，`archs/` 里没有例子页。检查办法：拿一批固定用户，比例从 5% 调到 20%，原来在新版本的必须还在 |
| R9 | 每次分配能查出：分给了谁、用的哪一版权重。版本号和区间表放在同一份里一次读出，分两次读的话记下的版本和结果对不上 | 内核里只有按方的计数（`nh_grp_entry_stats_inc`，`net/ipv4/nexthop.c:1466`），不记版本 | **迁移新增**，依据是通常做法，`archs/` 里没有例子页。检查办法：改权重后抽查记录，版本号随之变 |

## 4. 内核实例
<!-- example:begin -->
源码走读（框架的固定流程、一个实现者写了什么、写错了谁来拦；代码逐字摘录并经脚本核对）：[examples/S51-weighted-share.md](https://github.com/amwtke/x-shape/blob/master/shapes/examples/S51-weighted-share.md)
<!-- example:end -->


| 子系统 | 引擎在哪 | 扩展点是什么 | 规模 | 证据 |
|---|---|---|---|---|
| 网络：IPVS 加权轮转 | IPVS 核心调 `sched->schedule`（`net/netfilter/ipvs/ip_vs_core.c:527`） | `struct ip_vs_scheduler`（`include/net/ip_vs.h:760`）；每个后端的 `weight` | `rg -l "register_ip_vs_scheduler\(&" net/netfilter/ipvs` 得 14 个文件（调度器，不是每个都按权重比例分） | 第 1 步 `net/netfilter/ipvs/ip_vs_ctl.c:1133`；第 2 步 `ip_vs_wrr_dest_changed`（`net/netfilter/ipvs/ip_vs_wrr.c:137`）；第 3、4 步 `net/netfilter/ipvs/ip_vs_wrr.c:159-199`；第 5 步没有自带的份额检查 |
| 网络：多路径路由与下一跳组 | `fib_select_multipath`、`nexthop_select_path_hthr`（`net/ipv4/nexthop.c:1443`） | 每个下一跳的 `weight`；哈希取哪些字段 | 两套并行实现 | 第 1 步 `net/ipv4/nexthop.c:1305`；第 2 步 `net/ipv4/nexthop.c:2000`；第 3 步 `net/ipv4/fib_semantics.c:2194`；第 4 步临时判坏的不重算（见 R5）；第 5 步有自测，实测比例偏差超过 `0.15` 判失败（`tools/testing/selftests/net/forwarding/lib.sh:1259`） |
| 网络：DRR 流量整形 | `drr_dequeue`（`net/sched/sch_drr.c:373`） | 每个类的 `quantum` | 一处 | 第 1 步 `net/sched/sch_drr.c:81`；第 2 步没有（每轮现用 `cl->quantum`）；第 3 步 `net/sched/sch_drr.c:399-407`；第 4 步空队列出链；第 5 步 DRR 自己没找到（同类的 ETS 调度器有按 `quantum` 比例的自测，`tools/testing/selftests/net/forwarding/sch_ets_tests.sh:119`） |
| CPU 调度器 | `__pick_eevdf`（`kernel/sched/fair.c:1010`） | 任务的 nice 值（`sched_prio_to_weight`，`kernel/sched/core.c:10294`）、组的 `cpu.weight` | 权重表 40 档 | 第 1 步 `kernel/sched/core.c:10086`；第 2 步 `reweight_entity` 重算 `vlag`（`kernel/sched/fair.c:3875`）；第 3 步有资格的里面挑虚拟截止期最早的；第 4 步睡下的任务出队后不占份额（延迟出队的会暂时留在队里）；第 5 步有自测，几个 `cpu.weight` 不同的组抢 CPU，用量差超出容差判失败（`tools/testing/selftests/cgroup/test_cpu.c:407`） |
| 块设备：bfq 与 iocost | `bfq_first_active_entity`（`block/bfq-wf2q.c:1296`）；iocost 的 `current_hweight`（`block/blk-iocost.c:1173`） | 每个组的 `io.weight` | 两套并行实现 | 第 1 步 `block/blk-iocost.c:3110`；第 2 步 `weight_updated`（`block/blk-iocost.c:1253`）；第 3 步 `block/bfq-wf2q.c:301`；第 4 步空闲组撤出（`block/blk-iocost.c:2232`）；第 5 步没有 |
| 内存交错分配 | `weighted_interleave_nodes`（`mm/mempolicy.c:2100`） | 每个内存节点的权重 | 一张全局表 | 第 1 步 `mm/mempolicy.c:3647`；第 2 步 `mm/mempolicy.c:3667`；第 3 步 `mm/mempolicy.c:2116-2118`；第 4 步选中的节点分不出时走常规的后备分配，不按比例（`mm/mempolicy.c:24-25` 的注释）；第 5 步没有 |

**怎么数独立子系统**：IPVS、多路径路由、DRR 都在网络里，按本仓库「同一代码库只算一家」的口径合成一家；加上 CPU 调度器、块设备、内存分配，共 4 家。其中按个数分的是 IPVS、多路径路由和内存交错（每次分配算一份），分资源量的是 DRR、调度器、块设备。

**没有一家把五步全走成机器可查的**：第 5 步「份额成比例」在多路径路由、CPU 调度器和 ETS 流量整形上看到了自测；别处没找到，靠算法本身保证。

### 最小真实示例

`nh_hthr_group_rebalance`（`net/ipv4/nexthop.c:2000`）：把权重换算成哈希值域上的区间上沿。

```c
for (i = 0; i < nhg->num_nh; ++i)
	total += nhg->nh_entries[i].weight;

for (i = 0; i < nhg->num_nh; ++i) {
	struct nh_grp_entry *nhge = &nhg->nh_entries[i];
	u32 upper_bound;

	w += nhge->weight;
	upper_bound = DIV_ROUND_CLOSEST_ULL((u64)w << 31, total) - 1;
	atomic_set(&nhge->hthr.upper_bound, upper_bound);
}
```

由构形决定的：先求总和，再按固定次序累加，每方的区间是「上一方上沿之后到自己上沿」。选的时候在好的成员里找第一个 `hash <= upper_bound` 的（`net/ipv4/nexthop.c:1463`）。总和用的是全部成员，不看此刻好不好。

## 5. 迁移到业务系统

### 业务元素到代码元素

| 业务文档里的元素 | 代码元素 |
|---|---|
| 「新版本先放 5%」 | 两方：旧版 95、新版 5；按用户号分桶 |
| 「三家供应商按 5:3:2 分单」 | 三方带权重；轮转并记各家已分单数或金额 |
| 「按金额比例分，不是按单数」 | 分资源量：分完记金额，下一单给「金额除以权重」最小的那家 |
| 「某供应商暂停接单」 | 权重设 0，或可用性判断返回否 |
| 「同一个用户始终在同一组」 | 按键选：键取用户号，连同实验名一起哈希 |
| Spring Cloud Gateway 的 `weight` 路由条件（`group`、`weight` 两项） | 业界里的同一种做法：同组路由归一成区间，每个请求取一个随机数落区间 |

### 落地草图

示意，不是定稿 API；Java 只是举例。

```java
WeightedShare<OrderCtx, Supplier> split = WeightedShare.<OrderCtx, Supplier>builder("采购分单")
    .party(Supplier.ALPHA, 50)
    .party(Supplier.BETA, 30)
    .party(Supplier.GAMMA, 20)
    .pickByKey(ctx -> ctx.orderNo())          // 或 .roundRobin()；分金额用 .byUsage(ctx -> ctx.amountCents())
    .available((ctx, s) -> !s.paused())        // 缺省全部可用
    .onUnavailable(Fallback.RESHARE)           // 在剩下的里按比例重分
    .whenNobody(ctx -> { throw new NoSupplier(ctx.orderNo()); })
    .record(assignmentLog)                     // 记下分给谁、哪一版权重
    .build();                                  // 权重为负、总和为 0、重名、缺选法，在此抛异常

Supplier to = split.assign(ctx);               // 业务不能传目标
```

### 定义构建期应检查的规则

- 至少一方；方名不重复；权重不为负，总和大于 0（R2、R3）。
- 必须声明选法；声明为灰度或实验的必须按键选（R7、R8）。
- 改权重只能整张表提交，带版本号，提交时按同一套规则再校验（R4、R9）。
- 声明了可用性判断的，必须同时声明全部不可用时怎么办（R6）。
- `assign` 不接受目标参数（R1）。

### 典型场景

- 灰度发布：新版本按用户号分桶先放 5%，观察一天后调到 20%；已经在新版本的用户不退回。
- 多家支付渠道按合同比例分单：某家故障时它的份额由其余两家按原比例接走，恢复后照旧比例分，不补欠账。
- AB 实验：同一用户在同一实验里固定一组；不同实验的哈希带上实验名，避免总是同一批人进对照组。

## 6. 与其它构形的关系

- **S26 层级配额记账**：S26 问「有没有超」，超了拒；S51 问「这一份给谁」，从不拒。两者常叠：先按比例选供应商，再查该供应商的额度，额度满了当作「不可用」。
- **S25 约束聚合**：几方对同一个数提要求取最严；S51 是几方分同一股量。
- **S02 注册与匹配表**、**S03 可切换策略**：见第 1 节。S03 可以用来整体换一张权重表。
- **S12 升级阶梯**：失败后换实例归 S12；本卡的「不可用时的处置」只决定分配当下跳过谁。
- **S47 按键限速**：限速度，不分份额。
- **S45 熔断与回退**：熔断器的状态正好喂给本卡的可用性判断。
- **S11 校验后原子提交**：改权重表照它做，校验完一次换上（R4）。
- 与 MyLuncher、statemachine、pipeliner：分配是步骤链或数据流里的一步，本身不带流程和状态图。

## 7. 给 coding agent 的约束

**选型判据**：同一类请求或资源有两个以上去处，每个去处都能办，业务给的是比例（「5% 走新版」「按 5:3:2」），不是条件。

**硬规则**

1. 比例只写在权重表里。代码里不许出现 `random() < 0.05`、`orderNo % 10 < 3` 这类写死的分流。
2. 分配只经框架的 `assign`，调用方拿不到指定目标的接口。
3. 权重表在装载和每次修改时校验：不为负、总和大于 0、方名不重。校验不过沿用旧表。
4. 改表整张换，不在原表上逐项改。
5. 按键分时用稳定的哈希（不用随进程重启变化的 `hashCode`），键里带上分组名；各方在区间上的次序固定，要加量的一方放在一头，只往一个方向扩。哈希落在固定大小的值域上按比例划区间，不对权重总和取余。
6. 一方不可用时的处置必须显式声明；全部不可用必须抛出或返回可识别的结果，不许默认给第一个。
7. 每次分配记下目标和权重版本；版本号和区间表一次读出。
8. 分资源量时，按量记账，不按次数；挑中时先按预估量记上，用完按实际量补差。

**验收办法**

- 固定权重跑 1 万次以上，各方实际占比和权重占比的相对偏差在事先定的界内（界按样本量定）。
- 把一方设 0、设为不可用、全部设为不可用，各测一次结果。
- 同一个键调两次结果相同；重启后仍相同。
- 加量测试：固定一批键，调大新版权重，原来在新版的一个不少。
- 改权重的同时并发分配，不出现选不出或异常。

**通用规矩**：除了上面的硬规则，还要守每张卡都适用的两条，见 [通用规矩](common-rules.md)：G1 缺省从严，放宽要显式写；G2 撞名、缺项、写了不生效，都当场报错。本卡已有对应规则的以本卡为准。

## 8. 遗留问题

- 「按比例分」在内核里大多是算法本身，不是一个通用框架：扩展点主要是数据（权重），专门为「换一种按权重挑的算法」开的接口只看到 IPVS。
- 「不可用时份额给谁」各家不一，没有可以照抄的唯一写法；R5 的「重分给剩下的」是本卡的推荐缺省。
- 第 5 步的自测只看到路由、CPU 调度器和 ETS；块设备、DRR、内存交错、IPVS 在 `tools/testing` 里没搜到，搜得不一定全。
- R8、R9 和第 2 节「落地时要定的事」没有内核依据；业务侧依据只有 Spring Cloud Gateway 两处源码和通常的灰度做法，`archs/` 里还没有例子页。
- 第 5 节的 Java 没有编译过。
- 下一跳组分桶模式（`resilient`）只读了迁移判定，没有读完整的维护流程。
- **核对情况（2026-12-25）**：写卡时逐条回源，全部引用通过 tools/cite_check.py。写完后做了一遍独立的第二遍核对（另一位逐条回源，包括不带行号的句子）：查出 19 处，其中 4 处是错（下一跳组并不拒 0；CPU 调度器其实有份额比例自测，「只有路由有自测」不对；内存交错是按次数分，不是分资源量；路由选路还看源地址，R7 说「比较只看哈希」不对），其余是说得比源码强或可以写得更清楚，已全部回源确认并改正。
- **形式检查回写（2026-12-25）**：[formal/X13](https://github.com/amwtke/x-shape/blob/master/formal/X13-limits-and-backpressure.md) 为本卡加了 30 条检查，查出的 5 处已回写：按键分不能对权重总和取余（R8、硬规则 5；R7 引的内存交错正是这种写法，它只够 R7、不够 R8）；分资源量要在挑中时记账，原来写的「用完之后记」被反例推翻（固定流程第 3 步、硬规则 8）；各实例换版不同步时怎么保证同一个键不落两边（落地表「多个实例」一行）；一方回来要补齐累计量（第 4 步）；版本号和区间表一次读出（R9、硬规则 7）。「份额成比例」只查了两方 2 比 1、最多 8 单的小规模，界比较松。没有建模的：随机分配的统计偏差、层级权重、各实例各自判可用性。
