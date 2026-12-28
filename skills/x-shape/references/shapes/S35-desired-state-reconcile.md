<!-- 由 tools/build_skill.py 从 shapes/S35-desired-state-reconcile.md 生成，不要手改。原文：https://github.com/amwtke/x-shape/blob/master/shapes/S35-desired-state-reconcile.md -->

# S35 期望状态对账（Desired-State Reconcile）

> **一句话**：不记过程，只保存「应该是什么样」。一个同步函数读出现状，和期望比，差什么补什么。期望变了、现状变了、重启或恢复之后，都只是再跑一遍这个函数，跑多少遍结果都一样。
> **属于**：[X15 恢复与对账](X15-recovery-and-reconcile.md)｜**填补的空白**：同一构形下 S33 记下每个操作，S34 只记哪里可能没做完；本卡是第三种，什么过程都不记｜**证据**：3 个独立子系统每一步都满足（网络设备、蓝牙、NVMe 存储），另有 2 个部分满足（声卡电源、调度域），置信度 中
> **来源笔记**：2026-12-16 补勘（门槛对照表；覆盖分析 K6-01、K9-09、K8-40）

## 1. 什么时候用

- 业务文档写「以某个系统为准，定时把另一个系统改成一致」（以 ERP 库存为准，改电商平台上的库存）。
- 写「每晚拿渠道账单和本地订单比，差的补单或退款」。这是一次对账；换成「随时发现差就补」就是本卡。
- 写「配置在配置中心改，各节点定时拉取并对齐」，并且节点重启后不需要重放历史修改，拉到最新就行。
- 写「声明想要的最终样子，系统自己算出要改什么」（Terraform 这类声明式工具）。
- 写「服务重启或机器恢复后，按保存的设置重新设一遍」，并且设一遍是安全的。
- 写「改设置的人只管写新值，不用管现在到底改到哪儿了」。

**不适用的情况，以及容易混淆的构形**

- 现状查不出来：没有办法问出「对方现在是什么样」，也没有一份可信的本地镜像。这时只能记过程：每个操作都要重放，用 **S33 意图日志与重放**；只需要知道哪里可能没做完，用 **S34 待办标记与重做**。现状查不出来、只能靠记位置续做的，用 [S53 进度位点续做](S53-progress-cursor-resume.md)。
- 做的事不能「设成这样」，只能「再做一次」（扣款、发短信、发货）：重复执行会多做。用 S33 加幂等键，或 S34。
- 需要按顺序走完好几步，中途停了要知道停在第几步：那是步骤编排，用 **S08 可逆步骤梯**，本卡不存步骤号。
- 多方各提一个要求，要汇成一个生效值：用 **S25 约束聚合**。本卡的期望是已经定好的一份，只管让现状追上它。
- 事件一来就要立刻处理，不关心整体差多少：用 **S20 通知链** 或 **S21 事件位与单消费者**。S21 常用来触发本卡的同步函数，但它自己不比较期望和现状。
- 周期对齐：做什么照本卡，什么时候叫、漏了和叠了怎么办照 [S57 按时刻表触发](S57-schedule-trigger.md)；只有一台机器、漏了无所谓的，用不着 S57。

## 2. 构形

### 框架这边：固定的流程（业务代码不能改）

1. 期望单独保存。改期望的接口只改期望，不直接动现状；改完以后只负责触发同步。
2. 任何变化都只是触发同一个同步函数：期望变了、现状变了、进程或设备重启恢复。触发的人不传「变了什么」。
3. 同步函数读出现状，和期望算差，只做差出来的那一部分。
4. 没有差就什么都不做，重复调用无害。
5. 做失败了，期望不丢，现状也不假装已经到位；下次触发再比。
6. 不保存「做到哪一步」。现状只记结果，不记过程。

这六步是按内核里几家的实际做法归纳的。第 8 节说明哪几家每一步都满足，哪几家只满足一部分。

### 业务这边：要填的扩展点

| 扩展点 | 含义 | 必填 | 缺省时引擎怎么做 | 调用时机与上下文 |
|---|---|---|---|---|
| 读期望 | 现在应该是什么样 | 是 | 无缺省 | 固定流程第 3 步；只读 |
| 读现状 | 对方现在是什么样（直接问，或读一份只在做成功后才更新的镜像） | 是 | 无缺省 | 固定流程第 3 步；只读 |
| 比较 | 两边算不算一样，差在哪几项 | 否 | 整体相等才算一样 | 固定流程第 3、4 步 |
| 设成这样 | 把差出来的这一项改成期望值；重复调用结果不变 | 是 | 无缺省 | 固定流程第 3 步，每个差项调一次 |
| 失败处理 | 做失败后怎么记、多久再试；退避要有封顶 | 是 | 无缺省 | 固定流程第 5 步 |
| 告警时限 | 一个对象连续失败、没对齐多久就要告警 | 是 | 无缺省 | 固定流程第 5 步；见下面「几个数之间要算得拢」 |
| 单次时限 | 跑一次同步（读期望、读现状、设成这样）最长多久，到点按失败算 | 是 | 无缺省 | 固定流程第 3 步 |

触发点由框架统一掌握：谁在什么时候调同步函数，业务不自己决定。

### 设计旋钮

- **现状从哪来**：直接问对方（NVMe 每次扫描都向设备发查询，`nvme_submit_sync_cmd`，`drivers/nvme/host/core.c:4418`）；或读本地一份镜像（网络设备的 `dev->features`、蓝牙的 `HCI_PSCAN` 位）。镜像只能在「做成功」之后更新，这是旋钮里最容易写错的一项，见第 3 节 R4。
- **期望存在哪**：自己存一份（网络设备的 `wanted_features`，`include/linux/netdevice.h:2223`）；由别的配置临时算出来（蓝牙按可连接标志（`HCI_CONNECTABLE`）、可发现标志和白名单算出扫描模式，`net/bluetooth/hci_sync.c:3492`；调度域由 cpuset 算出，`kernel/cgroup/cpuset.c:991` 的 `generate_sched_domains`）；放在对方那边（NVMe 的命名空间以设备报告的为准）。
- **比较的粒度**：整体比一次（网络设备特性，`dev->features == features`，`net/core/dev.c:11025`）；逐项比（地址表每项带同步计数 `sync_cnt`，`net/core/dev_addr_lists.c:339`）；逐个对象比（调度域用 `cpumask_equal` 配对，`kernel/sched/topology.c:2876`）。
- **触发怎么合并**：直接调（蓝牙的多个入口都调 `hci_update_scan_sync`）；先置一个「要重算」的位，由一个消费者统一处理（cpuset 的 `force_sd_rebuild`，`kernel/cgroup/cpuset.c:173`，属于 S21 的做法）。
- **失败后何时再比**：下一次任何触发（网络设备）；设备事件到来或自带的兜底重排（NVMe 在发现漏了 `NVME_AER_NOTICE_NS_CHANGED` 事件时重新排一次扫描，`drivers/nvme/host/core.c:4533`）。
- **现状乐观还是保守**：保守的是做成功才改现状（网络设备、蓝牙）。乐观的是先改现状再去做（声卡电源部件先写 `w->power` 再写寄存器，`sound/soc/soc-dapm.c:1896`），做失败了下次比出来「没有差」，永远不补。落地时选保守的。

### 落地时要定的事
这张卡是从内核总结的。内核进程不会中途消失，没有数据库事务，通常也只有一个实例，所以上面的流程没有提下面这几件事。业务系统落地时要逐项定下来。每一条都有检查器穷举给出的反例，见 [formal/X15-recovery-and-reconcile.md](https://github.com/amwtke/x-shape/blob/master/formal/X15-recovery-and-reconcile.md)。

| 要定的事或要补的要求 | 类别 |
|---|---|
| 落地前要重新读一遍最新期望，不能只认开始时的快照 | 落地时要定 |

**几个数之间要算得拢**。退避、周期、告警时限、单次时限，每个单看都合规，配在一起可能永远不告警，或者告得比答应的晚。

- **告警按没对齐了多久算，不按「这一次触发里重试了几次」算**。上限 20 次、退避从 200 毫秒起倍增到 60 秒封顶，第 20 次约在第 702 秒；周期触发 10 分钟一次，新触发若把计数清零，每轮只数到 18 次，告警永远不发。只给退避、不给上限的写法，更是没有「用完」这一刻。所以起点取清零后第一次失败的时刻；只有比出没有差、或这一轮差项全部设成功才清零（期望总在变的对象，不会因此一直算失败），新触发不清零。起点要存得过重启，否则重启比告警时限勤就告不出来。它只决定告不告警，同步函数做什么不看它，所以不算 R7 禁止的进度。对方回了成功、实际没改的，这样清零看不出来。
- **最晚告警时刻是三个数的和**：`最晚告警 ≈ 告警时限 + 退避封顶 + 单次时限`，从第一次失败算起。业务要求「失败 15 分钟内要知道」，告警时限写 15 分钟，封顶 1 分钟、单次 30 秒，实际最晚 16 分半；要守住 15 分钟，告警时限得压到 13 分半。对方被别人改掉、没有事件的，要等周期触发才发现，还得再加 `周期 + 单次时限`：周期 10 分钟时，从改掉到告警最晚 27 分钟。配了次数上限、用完就停的，式子里的退避封顶换成周期；没有周期兜底的就不能停。
- 单次时限不能省：同一个键串行（R6），`设成这样` 挂住一次，后面的周期兜底全排在它后头。周期也要大于一整轮的用时（`对象数 × 单键耗时 ÷ 并行度`）。

## 3. 唯一写法规则

| 编号 | 规则 | 内核证据 | 内核里谁来检查 |
|---|---|---|---|
| R1 | 改期望的接口只改期望，再触发同步；不直接动现状 | ethtool 改特性时只改 `wanted_features`，然后调 `__netdev_update_features`（`net/ethtool/features.c:261-263`） | 仅约定 |
| R2 | 所有触发都进同一个同步函数，触发的人不传「变了什么」 | 注册设备时也走它（`net/core/dev.c:11451` 的 `__netdev_update_features`）；蓝牙的 `hci_update_scan_sync` 有多个调用方（`net/bluetooth/mgmt.c:6821`、`net/bluetooth/hci_sync.c:5887`） | 仅约定 |
| R3 | 同步函数没有差就什么都不做；只处理差项 | 特性相等就跳过设置（`net/core/dev.c:11025` 的 `dev->features == features`）；蓝牙 `HCI_PSCAN`、`HCI_ISCAN` 两个位都对得上就返回（`net/bluetooth/hci_sync.c:3501-3503`）；NVMe 命名空间已存在就校验，不存在才新建（`drivers/nvme/host/core.c:4338-4343` 的 `nvme_find_get_ns`） | 仅约定 |
| R4 | 现状只在「做成功」之后更新；失败不改现状 | 设置特性失败直接返回，`dev->features` 不动（`net/core/dev.c:11036-11043`）；蓝牙命令返回出错就不改扫描位（`net/bluetooth/hci_event.c:462-476` 的 `rp->status`） | 仅约定。树里的违例：声卡电源先写 `w->power`，写寄存器的 `dapm_update_bits` 返回值不看（`sound/soc/soc-dapm.c:1896` 的 `w->power`、`sound/soc/soc-dapm.c:1922`） |
| R5 | 失败时期望原样保留，不回退 | 失败信息写明「想要 X，实际留在 Y」（`net/core/dev.c:11038` 的 `wanted %pNF, left %pNF`） | 仅约定。树里的违例：rfkill 失败时把期望改回旧值（`net/rfkill/core.c:369-373` 的 `RFKILL_BLOCK_SW_PREV`） |
| R6 | 同一个对象的同步串行执行 | 特性更新要求持有 rtnl（`net/core/dev.c:11010` 的 `ASSERT_RTNL`）；声卡要求持卡锁（`sound/soc/soc-dapm.c:2264` 的 `snd_soc_dapm_mutex_assert_held`）；NVMe 扫描持 `scan_lock`（`drivers/nvme/host/core.c:4517`） | lockdep（`ASSERT_RTNL`、`snd_soc_dapm_mutex_assert_held`）；NVMe 的锁「仅约定」 |
| R7 | 不保存「做到哪一步」；一旦需要，改用 S33 或 S34，一长串同类的活只需记做到第几个的用 [S53 进度位点续做](S53-progress-cursor-resume.md) | 反例：md 把重建进度写进超级块（`drivers/md/md.c:1655` 的 `resync_offset`）；regmap 用一个脏标记记「可能没写完」（`drivers/base/regmap/regcache.c:606` 的 `cache_dirty`） | 仅约定；业务里在定义里出现步骤号字段时 `build()` 拒绝，标「迁移新增」 |
| R8 | 要有兜底：事件可能漏，隔一段时间无条件触发一次 | NVMe 在 `NVME_AER_NOTICE_NS_CHANGED` 仍置位时重新排队（`drivers/nvme/host/core.c:4533`） | 迁移新增：内核里是各家自己的做法，业务里要求每个定义必须声明周期或说明不需要 |
| R9 | 告警按这个对象连续没对齐的时长算；只有没有差或差项全部设成功才清零，新触发不清零；起点存得过重启 | 无直接对应物 | **迁移新增**：`build()` 要求给出告警时限；测法是一直让设值失败、同时不停触发，到时限必须告警 |

## 4. 内核实例
<!-- example:begin -->
源码走读（框架的固定流程、一个实现者写了什么、写错了谁来拦；代码逐字摘录并经脚本核对）：[examples/S35-desired-state-reconcile.md](https://github.com/amwtke/x-shape/blob/master/shapes/examples/S35-desired-state-reconcile.md)
<!-- example:end -->


| 子系统 | 引擎在哪 | 扩展点是什么 | 规模 | 每一步都满足吗 | 证据 |
|---|---|---|---|---|---|
| 网络设备（特性、地址表） | `net/core/dev.c:11003` 的 `__netdev_update_features`；`net/core/dev_addr_lists.c:315` 的 `__hw_addr_sync_dev` | 驱动的 `ndo_fix_features`、`ndo_set_features`、`ndo_set_rx_mode`、地址的 sync 与 unsync 回调 | `rg -l 'netdev_update_features\(' drivers` 37 个文件；`rg -l 'ndo_set_features' drivers` 104 个文件（本次复核） | 是 | `netdev_get_wanted_features`（`net/core/dev.c:11013`）、`dev->features == features`（`net/core/dev.c:11025`）、`ndo_set_features`（`net/core/dev.c:11031`） |
| 蓝牙 | `net/bluetooth/hci_sync.c:3476` 的 `hci_update_scan_sync` | 无；期望由标志和白名单算出，现状位由命令完成事件更新 | `rg -l 'hci_update_scan_sync\(' net` 2 个文件（本次复核） | 是 | `HCI_PSCAN`（`net/bluetooth/hci_sync.c:3501`）、`set_bit(HCI_PSCAN`（`net/bluetooth/hci_event.c:473`） |
| NVMe 存储 | `drivers/nvme/host/core.c:4488` 的 `nvme_scan_work` | 每个命名空间的 `nvme_scan_ns`；期望在设备那边 | 未统计 | 是（期望不在本地，见第 8 节） | `nvme_scan_ns_list`（`drivers/nvme/host/core.c:4396`）、`nvme_remove_invalid_namespaces`（`drivers/nvme/host/core.c:4440`）、`NVME_AER_NOTICE_NS_CHANGED`（`drivers/nvme/host/core.c:4533`） |
| 声卡电源 | `sound/soc/soc-dapm.c:2252` 的 `dapm_power_widgets` | 每个部件的 `power_check` 和 `event` 回调 | `rg -l 'dapm_power_widgets\(' sound` 只有 `soc-dapm.c` 一个文件 | 部分：现状先改后做，R4 不满足 | `dapm_widget_power_check`、`w->power`（`sound/soc/soc-dapm.c:2194-2196`）、`w->power`（`sound/soc/soc-dapm.c:1896`） |
| 调度域 | `kernel/sched/topology.c:2845` 的 `partition_sched_domains_locked` | cpuset 的 `generate_sched_domains` 算出新的分区（`kernel/cgroup/cpuset.c:991`） | 未统计 | 部分：建失败的错误被丢掉，新表照样记成现状 | `cpumask_equal`（`kernel/sched/topology.c:2876`）、`build_sched_domains`（`kernel/sched/topology.c:2902`）、`doms_cur`（`kernel/sched/topology.c:2930`） |

网络设备和它下面的地址表同属网络核心，算一家。蓝牙在 `net/bluetooth`，维护者和代码库都独立于网络核心，算另一家。前三家每一步都满足，是本卡的证据；后两家只作旁证。

### 最小真实示例

`net/bluetooth/hci_sync.c:3492-3503`（`HCI_CONNECTABLE`、`HCI_PSCAN`），期望由标志算出来，现状是两个位，对得上就一个命令都不发：

```c
	if (hci_dev_test_flag(hdev, HCI_CONNECTABLE) ||
	    disconnected_accept_list_entries(hdev))
		scan = SCAN_PAGE;
	else
		scan = SCAN_DISABLED;

	if (hci_dev_test_flag(hdev, HCI_DISCOVERABLE))
		scan |= SCAN_INQUIRY;

	if (test_bit(HCI_PSCAN, &hdev->flags) == !!(scan & SCAN_PAGE) &&
	    test_bit(HCI_ISCAN, &hdev->flags) == !!(scan & SCAN_INQUIRY))
		return 0;
```

由构形决定的：读期望（前七行算出 `scan`）、读现状（`HCI_PSCAN`、`HCI_ISCAN`）、比较（最后三行）、没有差就返回。接下来的 `hci_write_scan_enable_sync`（`net/bluetooth/hci_sync.c:3505`）是「设成这样」。现状位不在这里改，要等命令成功后由 `net/bluetooth/hci_event.c:473` 的 `set_bit(HCI_PSCAN` 来改。

## 5. 迁移到业务系统

### 业务元素到代码元素

| 业务文档里的元素 | 代码元素 |
|---|---|
| 「以 ERP 为准」「以配置中心为准」「想要的样子」 | 读期望函数，只读，返回一个不可变的期望值 |
| 「平台上现在的库存」「节点上现在的配置」 | 读现状函数；查不出来时不能用本构形 |
| 「差几件就补几件」「不一样就改成一样」 | 比较函数加「设成这样」函数；后者必须重复调用结果不变 |
| 「改了库存要通知平台」「配置一变就推」 | 触发：`requestSync(key)`；只传对象的名字，不传改了什么 |
| 「每隔十分钟全量对一遍」 | 周期触发，兜底用 |
| 「服务重启后补齐」 | 启动时对每个对象触发一次 |
| 「对不上要告警」 | 失败处理扩展点加告警时限：退避、多久没对齐就告警 |

### 落地草图

示意，不是定稿 API。

```java
Reconciler<StockCtx, Integer> stock = Reconciler.<StockCtx, Integer>builder("库存对齐")
    .desired(ctx -> ctx.erp().qtyOf(ctx.sku()))                    // 读期望：ERP 里的库存
    .observed(ctx -> ctx.shop().qtyOf(ctx.sku()))                  // 读现状：平台上现在显示的
    .sameWhen((want, have) -> want.equals(have))                   // 比较
    .converge((ctx, want) -> ctx.shop().setQty(ctx.sku(), want))   // 设成这样，重复调用结果不变
    .onFailure(Retry.backoffMillis(200, 60_000))                   // 退避，60 秒封顶
    .alertAfter(Duration.ofMinutes(15), "stock-sync")              // 按没对齐时长告警；从第一次失败起最晚约 16 分半
    .runTimeout(Duration.ofSeconds(30))                            // 单次时限
    .triggers(Trigger.onDesiredChange(), Trigger.onStartup(),
              Trigger.every(Duration.ofMinutes(10)))               // 触发点由框架持有
    .build();       // 缺读现状、缺设成这样、「设成这样」声明为非幂等，都抛异常
stock.requestSync(sku);                                            // 业务只会说「去对一下」
```

### 定义构建期应检查的规则

- 读期望、读现状、设成这样三个函数必须都给出；缺一抛异常（R3）。
- 「设成这样」必须声明自己是幂等的；声明为否就拒绝（R3）。
- 定义里不允许出现「步骤号」「进度」「上次做到哪」这类字段；要这样的字段就换 S33、S34 或 S53（R7）。
- 读现状的函数必须声明来源：直接问对方，或读一份镜像；声明镜像时，必须同时声明镜像由哪个回调在「做成功」之后更新（R4）。
- 失败处理必须给出带封顶的退避；只给次数上限或只给退避都不算告警条件，还要给告警时限，到点默认告警，要静默得显式写明（R9，迁移新增）。
- 必须给出单次时限（R6，迁移新增）。
- 必须声明周期触发，或写明为什么不需要（R8，迁移新增）。
- 同一个对象的同步必须串行；定义里要声明对象的键（R6）。

### 典型场景

- **库存对齐**：以 ERP 为准，平台上的库存随时可能被别人改。每次触发都是「读 ERP、读平台、不一样就改」，不管是 ERP 改了、平台被改了，还是服务重启。
- **每晚支付对账**：渠道账单是期望，本地订单是现状；差的补单或退款。补单和退款必须带唯一单号，保证重跑不会重复做。
- **配置下发**：配置中心存期望，各节点拉取并对齐；节点宕机一晚，回来拉一次就是最新，不需要补发中间的每次修改。
- **声明式资源管理**：用户写想要的资源清单，工具对比实际资源，只创建缺的、只删多的。Kubernetes 的控制器是这一类里最有名的：工作队列加按键同步（覆盖分析 K6-01）、期望状态与实际状态加调和循环（K9-09）、kubelet 重启后从运行时重新对账（K8-40）。

## 6. 与其它构形的关系

- **S33 意图日志与重放**、**S34 待办标记与重做**：同属 X15 的另外两种。三者的分界是「记什么」。S33 记每个操作，重放时一个个做；S34 只记「这里可能没做完」，重做时整块再来；S35 什么都不记，靠比较。判别办法：能不能问出现状，并且「设成这样」是不是重复无害。两个都是，用 S35；否则降到 S34 或 S33。
- **S21 事件位与单消费者**：对账常用它来触发。多个来源各自置一个位，由一个消费者统一跑同步函数（cpuset 的 `force_sd_rebuild` 就是这个做法）。区别：S21 只管「有事要处理」，不比较期望和现状；S35 的同步函数不管是谁触发的，做的事都一样。
- **S25 约束聚合**：把多方的要求汇成一个生效值。它的结果可以作为 S35 的期望，但汇总本身不是对账：S25 不读现状，也不补差。
- **S14 依赖就绪与聚合装配**：S14 等别的东西就绪再往前走，走的是一条有先后的路；S35 没有先后，每次都是整体比一遍。一个对象的同步若要等另一个对象先好，是 S14 套在 S35 外面。
- **S13 乐观重试环**：S13 在一次操作内部冲突就重做；S35 的重试是下一次触发，隔着时间，不占着执行权。
- **statemachine**：状态机保存「现在在哪个状态」并按事件迁移，状态本身就是进度。S35 不保存进度，只保存目标。现状查不出来、只能靠记位置续做的，用 [S53 进度位点续做](S53-progress-cursor-resume.md)。
- **pipeliner**：数据流的末端写入要幂等，正好是 S35「设成这样」的要求。

## 7. 给 coding agent 的约束

**选型判据**：同时满足三条才用 S35。一，期望能完整表示成一个值（不是一串操作）。二，现状能读出来，或有一份只在做成功后才更新的镜像，而且把现状全量比一遍不贵（比一遍和重做一遍差不多贵的，改记位置，用 S53）。三，「设成这样」重复调用结果不变。缺任何一条，改用 S33、S34 或 S53，不得硬套。

**硬规则**

1. 改期望的接口只写期望并触发同步，不得直接修改现状。检查：现状只有同步函数一个写入口。
2. 所有触发（期望变更、现状变更、启动、周期）都只调同一个同步函数，不得为某种触发另写一条处理路径。
3. 同步函数先读现状、再比较、只处理差项；没有差项时不产生任何外部写入。
4. 现状只在「设成这样」成功返回后更新；失败不改现状，也不改期望。
5. 不得出现步骤号、进度、「上次做到哪」之类的字段。需要这些，改用 S33、S34 或 S53。告警起点不算（R9）。
6. 同一个键的同步串行执行；不同键可以并行。
7. 失败要按带封顶的退避重试；连续没对齐超过告警时限就告警，新触发不清零；每次同步带单次时限；每个定义声明周期兜底或说明不需要。

**验收办法**

- 现状等于期望时调同步函数，断言外部没有任何写入；连续调两次，结果一样。
- 改期望后调一次，断言只有差项被写。
- 让「设成这样」失败一次，断言期望和现状都没变；下一次触发后补上。
- 在同步中途杀掉进程，重启后触发一次，断言最终一致，且没有任何「恢复」专用的代码路径被执行过。
- 在同步期间让现状被别人改掉一项，下一次触发后断言被改回来。
- 让「设成这样」一直失败，告警时限设 15 分钟、退避封顶 1 分钟、单次时限 30 秒，每 1 分钟触发一次（用假时钟），断言从第一次失败起最晚 16 分半告警；中途重启一次，结果不变。

**通用规矩**：除了上面的硬规则，还要守每张卡都适用的两条，见 [通用规矩](common-rules.md)：G1 缺省从严，放宽要显式写；G2 撞名、缺项、写了不生效，都当场报错。本卡已有对应规则的以本卡为准。

## 8. 遗留问题

**写卡前列的线索，源码核对后的结果**

- 「网卡特性」成立：期望是 `wanted_features`，现状是 `features`，不同才调 `ndo_set_features`（`net/core/dev.c:11031`）。注意这里的「现状」是内核里的一份镜像，不是向网卡硬件查来的。
- 「regmap 缓存」只部分成立。`regcache_sync` 先看脏标记，没标记（`cache_dirty`）就什么都不做（`drivers/base/regmap/regcache.c:417`）；标记由 `regcache_mark_dirty` 设置（`:606`）。比较的对象是出厂默认值，不是硬件现状（`:334` 的 `no_sync_defaults`），也只在休眠醒来时才被调用。它更像 S34，列入下表。
- 「声卡 DAPM」基本成立，但 R4 不满足：`w->power` 先于寄存器写入被改（`sound/soc/soc-dapm.c:1896`），写寄存器的 `dapm_update_bits` 返回值没被检查（`sound/soc/soc-dapm.c:1922`）。「只动变化了的」靠 `dapm_mark_dirty` 的脏列表缩小范围，列表每轮都清掉（`:2294` 的 `list_del_init`），没有积累作用。
- 「mac80211 重配」不成立，见下表。它是整体重发，不是比较后补差。
- 「调度域」部分成立：新旧两组配对，只拆不同的（`detach_destroy_domains`，`kernel/sched/topology.c:2881`）、只建新的（`build_sched_domains`，`kernel/sched/topology.c:2902`），但建失败的错误被丢掉（没取返回值），新表照样记成现状（`doms_cur`，`kernel/sched/topology.c:2930`）。
- 「md 恢复」不成立：标志位是 S34 的做法，另外有进度写进超级块（`resync_offset`，`drivers/md/md.c:1655`）。
- 「NVMe 命名空间扫描」成立，但期望在设备端，每次从设备读，不在本地保存。第 1 步里「期望单独保存」在这一家应读作「期望单独存在，改期望的人是设备」。
- 地址表同步（`__dev_set_rx_mode`、`__hw_addr_sync_dev`）成立，每项带的同步计数 `sync_cnt` 是现状的镜像，不是进度（`net/core/dev_addr_lists.c:339`）。

**看起来像但不算**

| 子系统 | 为什么不算 | 证据 |
|---|---|---|
| regmap 寄存器缓存 | 靠一个脏标记记「可能没写完」，只在恢复时调；是 S34 | `drivers/base/regmap/regcache.c:438`（`cache_dirty = false`）、`:606` |
| mac80211 硬件重启 | 整体重发，不比较；失败就放弃；用 `started` 等标志记过程 | `net/mac80211/util.c:1864`（`local->started`）、`:1881`（`ieee80211_handle_reconfig_failure`）、`:1912`（`drv_add_interface`） |
| md 阵列恢复 | 标志位加重建进度，进度写进盘上 | `drivers/md/md.c:10297`（`MD_RECOVERY_NEEDED`）、`drivers/md/md.c:1655`（`resync_offset`） |
| 运行时电源管理 | 显式的「正在挂起、正在恢复」中间状态，是状态机，状态本身就是进度 | `drivers/base/power/runtime.c:693`（`RPM_SUSPENDING`）、`:934`（`RPM_RESUMING`） |
| cgroup 控制掩码 | 算差、只处理差项都满足，但失败时把期望还原，R5 不满足 | `kernel/cgroup/cgroup.c:3494`（`cgroup_restore_control`） |
| rfkill | 失败时把期望改回旧值；还有一个 `need_sync` 标记表示「还没对过」 | `net/rfkill/core.c:369`（`RFKILL_BLOCK_SW_PREV`）、`:390`（`need_sync`） |

**没核到的**

- 中断亲和（`kernel/irq/cpuhotplug.c:233` 的 `irq_affinity_online_cpu`，CPU 上线后按保存的亲和恢复）、USB 集线器的端口事件、时钟与电压的 `sync_state`：只看了开头，没有逐步核对，不计入证据。
- NVMe 扫描失败时（`dev_warn`，`drivers/nvme/host/core.c:4421`），通知位已经清掉（`NVME_AER_NOTICE_NS_CHANGED`，`drivers/nvme/host/core.c:4512`），要等下一次触发或兜底才会重试；没有进一步读调用方，重试是否可靠没有核实。
- 各家的「现状」大多是镜像。镜像可能与真实设备脱节（设备自己复位了而软件不知道）。内核里靠恢复路径整体重发来补（比如 mac80211），这不属于本构形；业务里要靠第 7 条里的周期兜底。
- 业务侧的 `Reconciler` 是示意，未编译。
- **核对情况（2026-12-16）**：写卡时逐条回源，全部引用通过 `tools/cite_check.py`（文件存在、行号在范围内、无歧义、所引行不是空行、行上能看到点名的标识符）。写完后从第 3、4 节随机抽了 5 条引用对照源码，位置和标识符都对得上。没有做过独立的第二遍核对（S01 到 S31 做过），解释性的文字也没有逐句复核。
- **2026-12-28 补了参数之间的约束**：原来只要求「重试上限或退避，耗尽后告警」：没说次数按什么累计（上限 20 次、200 毫秒起 60 秒封顶，配 10 分钟周期，若新触发清零就只数到 18 次，永远不告警），只给退避时也没有「耗尽」。现在按没对齐时长告警，加了 `最晚告警 ≈ 告警时限 + 退避封顶 + 单次时限`；新增 R9，改了硬规则 5、7、扩展点表（失败处理改为必填，原来写可不填、构建期又要求必给；新增告警时限、单次时限两行）、第 5 节草图和构建期规则、验收一条。这些都是迁移新增，没有内核证据。扫描报告里「周期要大于一整轮用时」只带了一句，不加构建期检查（卡没有承诺多久对齐）。独立核对（另一位重算了式子和反例）：查出 6 处，其中 3 处是错，已改。
- **2026-12-28 查重回写**：第 1 节加一句回指 [S57](S57-schedule-trigger.md)：周期对齐做什么照本卡，什么时候叫、漏了和叠了怎么办照 S57。第 7 节选型判据第二条加「全量比一遍不贵」，和 [S53](S53-progress-cursor-resume.md) 第 1 节的分界对齐：大表迁移这类目标端查得到、但比一遍和重做一遍差不多贵的，归 S53。
