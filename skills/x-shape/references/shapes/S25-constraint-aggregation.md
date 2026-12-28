<!-- 由 tools/build_skill.py 从 shapes/S25-constraint-aggregation.md 生成，不要手改。原文：https://github.com/amwtke/x-shape/blob/master/shapes/S25-constraint-aggregation.md -->

# S25 约束聚合（Constraint Aggregation）

> **一句话**：多个请求方各持有一个请求对象，对同一个共享的量长期提出约束（下限、上限、求和、是否开启）；引擎保存全部有效请求，用按约束类型声明一次的聚合函数算出生效值，只在结果变化时作用到资源上，撤掉一个请求就重新聚合；任何请求方都不直接设置资源。
> **属于**：[X13 限额与流控](X13-limits-and-backpressure.md)｜**填补的空白**：权限钩子（多方限制的一类）｜**证据**：5 个独立子系统有「请求加聚合」的同构实现（PM QoS、interconnect、regulator 电压、thermal 冷却、块设备堆叠限制），另有层级逐级收紧的 memcg、ucount、landlock 作邻近变体，置信度 高
> **来源笔记**：z07 概览表 7.14；z07「种子假设核对」第 17 行；z10 10.8；z10 10.9；z10 10.12；z10 10.13；z08 08.5；z05 05.7；z18 18.5；z09 09.13；z09 09.14；z12 12.8；z12 12.13；z20 20.4

## 1. 什么时候用
- 业务文档说「风控限额、产品限额、客户自设限额同时存在，取最严的」。
- 文档说「多个优惠规则可以叠加，但叠加后总优惠不能超过某个上限」，或「各活动各占一部分额度，合计不能超过总额」。
- 文档说「权限取交集」「子账户的权限不能超过主账户」「下级的额度不能高于上级」。
- 各方的限制是**长期存在**的：谁设置、谁撤销，撤销后要重新算出当前有效的值，而不是每次下单临时算一遍。
- 文档要求能回答「现在的有效限额是多少，是被谁限制成这样的」。
- 限制方来自不同团队或不同时间点，彼此不知道对方，也不应该互相覆盖。

**不适用 / 容易混淆**
- **S22 钩子点与裁决栈**（最易混淆）：S25 针对**一个共享的量**，各方长期挂着各自的约束，合并出一个持续有效的生效值，约束被撤掉才重新合并；S22 针对**一次具体的事件**，各模块各给一个裁决，合并成放行或拒绝，事件结束裁决作废。判别：问「这是一个会被很多次事件反复读取的数值」（S25），还是「这一次事件要不要放行」（S22）。两者常串联：S22 的提现前钩子里，风控限额检查模块读取 S25 算出的生效限额。
- **S26 层级配额记账**：记的是「已经用了多少」并沿层级逐级扣减、超限回退；S25 记的是「各方要求是多少」并算出上限或下限本身。S26 的每级上限本身可以由 S25 聚合出来。
- **S23 规则表**：规则表对每次事件求值并给动作；S25 的请求是长期存在、可以被持有者修改的对象。
- **S05 例外表**：对象建档时查一次的静态例外；S25 的请求在运行中增加、修改、撤销。
- 顺序有意义的合并（先到先得、有吸收态、中性值）不是 S25。S25 的聚合函数必须与请求顺序无关；凡是结果取决于谁先谁后的合并（先到先得、有吸收态、有中性值）都不属于本构形（第 8 节有一个内核反例）。

## 2. 构形
### 框架这边：固定的流程（业务代码不能改）
1. **约束对象**：一个引擎持有的容器，带聚合类型（取最大、取最小）、缺省值、「没有任何请求时的无约束值」，以及可选的变化通知列表（`struct pm_qos_constraints`，`include/linux/pm_qos.h:41-59`；`no_constraint_value` 在 `:56`）。
2. **请求句柄**：请求方在自己的存储里放一个请求对象，登记时交给引擎，之后用这个句柄改或撤（`cpu_latency_qos_add_request(req, value)`，`kernel/power/qos.c:269`；调用者必须保存句柄，注释在 `:262-267`）。
3. **唯一的更新入口**：增、改、撤都走同一个函数，在同一把锁内完成「改容器，重算生效值，写回」（`pm_qos_update_target`，`kernel/power/qos.c:98-146`）。
4. **聚合**：按容器的类型取有序容器的第一个或最后一个（`pm_qos_get_value`，`kernel/power/qos.c:58-72`）；容器为空时返回无约束值。
5. **变化检测**：记下更新前后的生效值，相等（`prev_value == curr_value`）则什么都不做并返回 0；不等才通知并返回 1（`kernel/power/qos.c:139-146`）。
6. **只有引擎设置资源**：消费方只读生效值（`cpu_latency_qos_limit`，`kernel/power/qos.c:231`）；底层驱动只看到聚合后的结果（interconnect 的 `set` 回调只见 `aggregate_requests` 聚合后的值，由 `apply_constraints` 调用，`drivers/interconnect/core.c:271-318`）。
7. **自动撤销**：请求随所有者的作用域结束而撤销（第 3 节 R5）。

### 业务这边：要填的扩展点
| 扩展点 | 含义 | 必填 | 缺省时引擎怎么做 | 调用时机与上下文 |
|---|---|---|---|---|
| 约束类型 | 这个量用哪个聚合函数（取最大、取最小、求和、取或） | 是，每个量声明一次 | 未知类型：运行期 `WARN` 并返回缺省值（`kernel/power/qos.c:70-72`） | 定义约束对象时 |
| 无约束值 | 没有任何请求时的生效值，必须是最宽的一端（R11） | 是 | 无 | 定义时 |
| 请求值 | 请求方提出的一个值 | 是 | 传入「缺省」标记时使用约束对象的缺省值 `c->default_value`（`kernel/power/qos.c:107-108`） | 增、改请求时 |
| 变化响应 | 生效值变化后要做的事（通知或直接重新配置资源） | 否 | 不通知 | 引擎在锁外调用 |
| 自定义聚合（可选） | 求和与取最大混用等复杂聚合（interconnect 的 `aggregate` 回调，`include/linux/interconnect-provider.h:60-75`，笔记引用） | 否 | 标准聚合：平均带宽求和、峰值取最大（`icc_std_aggregate`，`drivers/interconnect/core.c:332-339`） | 每次重算时逐个请求调用 |
| 合计上限（求和型，可选） | 一个常数，或另一个取最小约束的生效值 | 否 | 合计不封顶 | 定义时声明；每次重算时由引擎夹取 |
| 配对约束（可选） | 同一个量的下限定义与上限定义互相指明 | 有下限又有上限时必填 | 引擎发现不了下限超过上限 | 定义时 |

### 设计旋钮
- **聚合函数**：下限取最大、上限取最小（频率下限 `PM_QOS_MAX`、上限 `PM_QOS_MIN`，`kernel/power/qos.c:558,567`；延迟上限 `PM_QOS_MIN`，`kernel/power/qos.c:220`）；求和（带宽，`icc_std_aggregate`；时钟、电源的启用计数）；取或（电源管理标志 `val |= req->flags`，`kernel/power/qos.c:153-163`）；取最深（`__thermal_cdev_update` 在冷却设备所有实例的目标里取最大，`drivers/thermal/thermal_helpers.c:166-181`）；取交（电压：`regulator_check_consumers` 取各消费者下限的最大值、上限的最小值，`drivers/regulator/core.c:474-495`）。
- **约束之间冲突怎么办**：电压区间交集为空则 `regulator_check_consumers` 返回 `-EINVAL`（`drivers/regulator/core.c:496-500`）；设置电压时 `regulator_balance_voltage` 失败，则把该消费者的 `min_uV`、`max_uV` 还原为旧值（`drivers/regulator/core.c:4081-4089`）；interconnect 下发失败则把本请求还原成旧值再重算一遍（`icc_set_bw` 内的 `apply_constraints`，`drivers/interconnect/core.c:725-739`）；频率的上下限冲突由通用校验函数以上限为准（`cpufreq_verify_within_limits`，`include/linux/cpufreq.h:493-499`）。
- **请求随谁的生命周期撤销**：设备（`devm_of_icc_get`，`drivers/interconnect/core.c:426-443`；设备移除时 `dev_pm_qos_constraints_destroy`，`drivers/base/power/qos.c:247`）；文件描述符（`cpu_wakeup_latency_qos_release`，`kernel/power/qos.c:455-465`）。
- **变化时是否通知**：PM QoS 只在生效值变化时通知（`prev_value == curr_value` 时直接返回，`kernel/power/qos.c:139-143`）；interconnect 每次设置都重新聚合并调用下发，是否变化留给提供方判断（`icc_set_bw` 内的 `apply_constraints`，`drivers/interconnect/core.c:713-726`）。
- **有没有层级**：memcg、ucount 沿父链逐级检查，子级设置得再宽也突破不了父级（第 3 节 R6）；PM QoS、interconnect 无层级。

### 落地时要定的事
这张卡是从内核总结的。内核进程不会中途消失，没有数据库事务，通常也只有一个实例，所以上面的流程没有提下面这几件事。业务系统落地时要逐项定下来。每一条都有检查器穷举给出的反例，见 [formal/X13-limits-and-backpressure.md](https://github.com/amwtke/x-shape/blob/master/formal/X13-limits-and-backpressure.md)。

| 要定的事或要补的要求 | 类别 |
|---|---|
| 撤回要求和重新聚合必须是同一步，不能分两步 | 落地时要定 |

**几个数之间要算得拢**。每个数单看都合规，配在一起仍可能把限制放宽，或者算不出来：
- `取最小时请求值 ≤ 无约束值，取最大时请求值 ≥ 无约束值`（缺省值也一样，取等号可以）；求和的无约束值是 0、请求值不为负。反例：上限取最小、无约束值 50000，没人设限时是 50000，客户自设 80000 后生效值反而变成 80000。不满足的请求在登记和修改时当场拒绝。50000 要是产品的规定，就让产品登记一个常驻请求，无约束值取最宽的数；别人设得再宽也顶不过它。
- `生效值 = min(各请求之和, 合计上限)`。反例：总额 800，三个活动各登记 300、400、500，只做求和得 1200；硬规则 2 又不许业务里自己取小。所以合计上限写在定义上，由引擎夹，上限变了同样重算、通知。引擎只给合计值，不分各方份额：要保证各方实际用掉的合计不超过总额，用 S26 记账扣减。
- `生效下限 ≤ 生效上限`。长期挂着的请求对不上时按优先方裁定（比如上限为准，下限跟着压到上限，上限一变下限也要重算）。用「拒绝并保留旧值」则结果看先后：客户下限 100、风控上限 50，下限先到时风控的收紧就丢了。

## 3. 唯一写法规则
| 编号 | 规则 | 内核证据 | 内核里谁来检查 |
|---|---|---|---|
| R1 | 每个请求方持有自己的句柄，只能增、改、撤自己的请求；重复增加、改或撤未登记的请求都是错误 | 重复增加 `WARN`（`kernel/power/qos.c:274-277`）；改、撤未登记对象 `WARN`（`:300-303`、`:326-329`）；interconnect 的 `icc_set_bw` 只写这条路径自己的 `path->reqs`（`drivers/interconnect/core.c:713-717`） | 运行期 `WARN` 加直接返回；句柄不能共用靠「每个请求方各自的存储」，仅约定 |
| R2 | 聚合函数按约束类型声明一次，且与请求顺序无关 | `enum pm_qos_type` 除未初始化占位 `PM_QOS_UNITIALIZED` 外只有取最大、取最小两种（`include/linux/pm_qos.h:40-45`）；有序容器取首或尾（`kernel/power/qos.c:58-72`）；`icc_std_aggregate` 是求和加取最大（`drivers/interconnect/core.c:332-339`） | 类型字段加运行期 `WARN`（`kernel/power/qos.c:70-72`）。自定义聚合回调是否与顺序无关：仅约定（z10 10.13 记录自定义 provider 只统计未读） |
| R3 | 资源只由引擎设置，请求方不直接写 | `freq_qos_apply` 注释「only meant to be called from inside pm_qos, not drivers」（`kernel/power/qos.c:607-610`）；interconnect 提供方的 `set` 只收到聚合结果（`apply_constraints` 里的 `p->set`，`drivers/interconnect/core.c:304-325`） | 仅约定（函数可见，靠注释和评审） |
| R4 | 冲突有明确规定：按声明的优先方裁定（结果与登记先后无关），或拒绝并还原（结果看先后，适合下发失败） | 电压交集为空返回 `-EINVAL`（`drivers/regulator/core.c:496-500`），设置失败时还原旧值（`drivers/regulator/core.c:4081-4089` 的 `old_min_uV`）；带宽下发失败还原并重算（`icc_set_bw` 内的 `apply_constraints`，`drivers/interconnect/core.c:725-739`）；频率以上限为准（`include/linux/cpufreq.h:497-498`，`cpufreq_verify_within_limits` 先夹 `policy->max` 再夹 `policy->min`） | 返回码；还原逻辑写在引擎里 |
| R5 | 请求随所有者的作用域自动撤销（与 S09 衔接） | `devm_of_icc_get` 登记释放动作（`drivers/interconnect/core.c:426-443`，其中 `devres_add`），释放时 `icc_put` 先把带宽设为 0 再摘除请求（`drivers/interconnect/core.c:787-812`）；设备移除时 `dev_pm_qos_constraints_destroy` 清理（`drivers/base/power/qos.c:247`）；关闭文件描述符时 `cpu_wakeup_latency_qos_release` 撤销（`kernel/power/qos.c:455-465`） | 设备资源机制保证（获取时登记，作用域结束时执行）；直接用 `icc_get` 的调用方要自己 `icc_put`，是违例的入口，仅约定 |
| R6 | 子级只能收紧：逐级检查，任一级超限整体失败并原路退回 | `page_counter_try_charge` 沿父链检查每一级的 `max`，失败则 `page_counter_cancel` 撤销已加的各级（`mm/page_counter.c:118-170`）；`inc_ucount` 同理（`kernel/ucount.c:214-232`）；有效保护值以父级有效值为上界，兄弟总和超过则按比例缩（`effective_protection`，`mm/page_counter.c:337-359`）；landlock 每一层都必须授权才放行（`landlock_unmask_layers`，`security/landlock/ruleset.c:628-657`） | 结构强制：检查沿父链进行，每一级各自与自己的上限比较，子级写入更宽的值不能绕过父级 |
| R7 | 生效值变化才通知、才作用到资源 | `if (prev_value == curr_value) return 0;`，之后才通知（`kernel/power/qos.c:139-143`） | 返回值；interconnect 不做变化检测（`icc_set_bw` 内的 `apply_constraints`，`drivers/interconnect/core.c:713-726` 每次都下发），是 S25 内核实例里的差异 |
| R8 | 没有请求时的无约束值显式声明 | `no_constraint_value`（`include/linux/pm_qos.h:56`），`pm_qos_get_value` 空容器返回它（`kernel/power/qos.c:58-61`） | 结构字段，定义时必须初始化 |
| R9 | **迁移新增**：每个请求带来源标签（谁、为什么、何时），能回答「生效值是被谁限制成这样的」 | 内核无通用对应物（interconnect 有 `tag`，但用于带宽分类，不是来源） | 业务里在登记时 `build()` 或登记函数检查非空 |
| R10 | **迁移新增**：聚合函数与顺序无关要有测试：把请求乱序重放，结果必须相同 | 内核无对应检查；PCI 的投票合并 `merge_result` 违反了它（`drivers/pci/pcie/err.c:24-46`） | 业务里写成属性测试 |
| R11 | **迁移新增**：无约束值是最宽的一端，比它还宽的请求值（含缺省值）拒绝；求和型无约束值是 0，负的请求值拒绝 | 内核不拿请求值和无约束值比，只拒负数（`cpu_latency_qos_value_invalid`，`kernel/power/qos.c:223-226`），超过缺省值的照收。频率上限的无约束值本就是最宽端（`FREQ_QOS_MAX_DEFAULT_VALUE`，`kernel/power/qos.c:566`），超不过去。业务里选拒绝：照收会放宽生效值，悄悄夹回去则请求方以为放宽生效了 | 业务里：`build()` 查缺省值，增、改请求时查请求值 |
| R12 | **迁移新增**：求和后的合计上限声明在定义上，由引擎夹取 | 内核里没找到对应做法 | 业务里：`build()` 查只有求和型声明了它；测试请求之和超过上限时生效值等于上限 |

## 4. 内核实例
<!-- example:begin -->
源码走读（框架的固定流程、一个实现者写了什么、写错了谁来拦；代码逐字摘录并经脚本核对）：[examples/S25-constraint-aggregation.md](https://github.com/amwtke/x-shape/blob/master/shapes/examples/S25-constraint-aggregation.md)
<!-- example:end -->

| 子系统 | 引擎在哪 | 扩展点是什么 | 规模 | 证据 |
|---|---|---|---|---|
| PM QoS（电源管理） | `pm_qos_update_target`（`kernel/power/qos.c:98`） | `struct pm_qos_request` 句柄；约束对象 `cpu_latency_constraints`（`:215`）、`cpu_wakeup_latency_constraints`（`:420`）、设备的恢复延迟、频率上下限（`freq_constraints_init`，`:549`） | `cpu_latency_qos_add_request` 出现在 31 个 .c 文件（已复核，`rg -l`） | 变化才通知 |
| interconnect | `aggregate_requests`、`icc_set_bw`（`drivers/interconnect/core.c:271,694`） | 每个消费者一条 `icc_path`，请求写入 `path->reqs[]`；提供方的 `aggregate` 与 `set` | 笔记：interconnect 相关函数 85 处（未复核），`icc_std_aggregate` 笔记写 10 处，独立核对复跑 `rg -o icc_std_aggregate -g '*.[ch]'` 源码根下为 12 处 | 求和加取最大；失败还原 |
| regulator（电压） | `regulator_check_consumers`（`drivers/regulator/core.c:474-503`）；`regulator_set_voltage_unlocked`（`drivers/regulator/core.c:4038`） | 每个消费者的 `voltage[state]` 最小值和最大值 | 调用点 3 处（`drivers/regulator/core.c:4258,4276,4756`，已复核：`rg -c 'regulator_check_consumers\('` 为 4，含定义） | 取交，空则报错 |
| thermal 冷却 | `__thermal_cdev_update`（`drivers/thermal/thermal_helpers.c:166`） | 每个（温区，冷却设备）实例的 `target` | 笔记：zone 注册 76/66（未复核） | 取各实例的最大值 |
| 块设备堆叠限制 | `blk_stack_limits`（`block/blk-settings.c:793`），被 `dm_calculate_queue_limits`（`drivers/md/dm-table.c:1762`）经 `dm_set_device_limits` 对每个底层设备调用（`drivers/md/dm-table.c:410,430`） | 各底层设备的 `queue_limits` | 无状态：不保存请求，每次重新折叠 | 上限 `min_not_zero`（`block/blk-settings.c:814,836`），下限 `max`（`block/blk-settings.c:869`），对齐 `lcm_not_zero`（`block/blk-settings.c:870`） |
| arm64 系统特性值 | `update_cpu_ftr_reg`（`arch/arm64/kernel/cpufeature.c:1219`）；`arm64_ftr_safe_value`（`arch/arm64/kernel/cpufeature.c:929`） | 每个特征字段的类型：`FTR_EXACT`、`FTR_LOWER_SAFE`、`FTR_HIGHER_SAFE`、`FTR_HIGHER_OR_ZERO_SAFE`（`arch/arm64/include/asm/cpufeature.h:44-47`） | 无状态：每个 CPU 上线时折叠进系统值 | 类型声明一次，折叠与 CPU 顺序无关 |
| 层级逐级收紧（邻近变体） | `page_counter_try_charge`（`mm/page_counter.c:118`）、`inc_ucount`（`kernel/ucount.c:214`）、`landlock_unmask_layers`（`security/landlock/ruleset.c:628`） | cgroup 文件写入的界限、命名空间上限、沙箱规则集 | 不保存「请求」，保存「每层设置」 | 沿父链检查 |

**边界**：使用计数沿树传播（时钟、电源、genpd，z10 10.8）是「求和」聚合加「0 变 1 才作用」的退化形态：`core->enable_count == 0` 时才启动父节点并调用硬件，之后只加一（`clk_core_enable`，`drivers/clk/clk.c:1238-1272`），关闭对称；运行期电源管理的使用计数在计数为 0 且延迟约束允许时才挂起（`rpm_check_suspend_allowed`，`drivers/base/power/runtime.c:271-290`，其中 `__dev_pm_qos_resume_latency(dev) == 0` 把延迟约束并入判断）。它们可以当作求和型实例，但没有「请求对象」，只有计数，不算严格的 S25。多来源状态归并（phylink，z12 12.13）是按工作模式选来源再取与（`phylink_resolve` 里按 `act_link_an_mode` 分支，`drivers/net/phy/phylink.c:1624-1655`），只有一处，不计入。

### 最小真实示例
```c
// kernel/power/qos.c:58-68  聚合函数：按声明的类型取有序容器的首或尾，空容器取无约束值
static int pm_qos_get_value(struct pm_qos_constraints *c)
{
	if (plist_head_empty(&c->list))
		return c->no_constraint_value;

	switch (c->type) {
	case PM_QOS_MIN:
		return plist_first(&c->list)->prio;

	case PM_QOS_MAX:
		return plist_last(&c->list)->prio;
```
由构形决定的行：空容器返回无约束值（60-61），聚合类型来自容器的声明字段（63），首尾取值与插入顺序无关（65、68，容器按值有序）。调用方只调增、改、撤，永远看不到这个函数。随后 `pm_qos_update_target` 在 `kernel/power/qos.c:139-143` 用 `prev_value == curr_value` 比较前后值，不等才通知。

## 5. 迁移到业务系统
### 业务元素到代码元素
| 业务文档里的元素 | 代码元素 |
|---|---|
| 「提现单日限额」「单笔限额」这类被多方限制的量 | 一个约束定义（`Constraint`），枚举常量命名，声明聚合方式和无约束值 |
| 「取最严」「取交集」「叠加不超过上限」 | 聚合方式枚举：`MIN`（上限取最小）、`MAX`（下限取最大）、`SUM`、`ANY`（取或）、`INTERSECT`（集合取交） |
| 风控限额、产品限额、客户自设限额 | 三个请求方，各持有一个句柄，登记时带来源说明 |
| 「客户把自设限额调低或调高」 | 对自己的句柄 `set`，不能碰别人的 |
| 「客户取消自设限额」「风控策略下线」 | 关闭自己的句柄，引擎重新聚合 |
| 「下级额度不能高于上级」 | 约束的 `parent`：子级的生效值是自己聚合值与父级生效值取更严者 |
| 「限额变了要刷新缓存、通知客户」 | 变化响应扩展点，只在生效值变化时触发 |
| 「当前生效限额是多少、谁限制的」 | 只读的生效值加来源清单（登记时的来源说明） |

### 落地草图
以下为示意，不是定稿 API。
```java
enum Limit { WITHDRAW_DAILY }                            // 业务名落在枚举上

ConstraintDef<Money> daily = ConstraintDef.<Money>builder(Limit.WITHDRAW_DAILY)
    .aggregate(Aggregate.MIN)                            // 上限取最小，声明一次
    .whenEmpty(Money.of("50000"))                        // 没人设限时的生效值；更宽的请求值会被拒绝
    .onConflict(Conflict.CEILING_WINS)                   // 配对的下限超过上限时以上限为准，与登记先后无关
    .parent(orgDaily)                                    // 子级只能收紧：生效值不超过上级
    .onChange(c -> limitCache.refresh(c.scope(), c.effective()))
    .build();                                            // 缺聚合方式、缺无约束值、父级类型不符在此抛出

ConstraintBoard<AccountId, Money> board = ConstraintBoard.of(daily);

// 长期限额：持有者是「风控策略 R-17」这条记录，不是某一次下单；记录要落库，重启后照记录重新登记
Request risk = board.open(acct, "RISK_ENGINE", "风控策略 R-17");   // 策略上线时登记，句柄由策略一直拿着
risk.set(Money.of("20000"));                             // 只能改自己的请求
Money effective = board.effective(acct);                 // 只读；其它请求方还在则取最严
risk.close();                                            // 策略下线时才撤销，引擎重新聚合
// 只在一段代码里有效的限制（如处理中临时冻结）才用 try (...)，出块自动撤销
// 业务代码里没有 board.setEffective(...)：生效值只由引擎算出
```

### 定义构建期应检查的规则
- 聚合方式必填，且每个约束只声明一次（R2）。
- 无约束值必填，且类型与请求值一致（R8）。
- 冲突处理策略必填（R4）；配对的下限、上限定义要互相指明。
- 缺省值不宽于无约束值，求和型的无约束值是 0（R11）；合计上限只能声明在求和型上（R12）。
- 子约束的聚合方式必须与父约束一致，不得声明「放宽」的方式（R6）。
- 请求登记必须带来源说明（R9）。

### 典型场景
- 提现限额：风控按风险等级给 20000，产品规定 50000，客户自设 30000，生效 20000；风控策略下线后重新聚合，生效变为 30000，并刷新缓存。
- 优惠叠加：每个活动登记自己愿意给的优惠额（求和），叠加上限是另一个约束（取最小），在求和型定义上声明为合计上限，由引擎算出两者的较小值（R12）；活动结束时请求随活动作用域撤销。
- 权限取交集：子账户的功能权限集合取自己被授予的集合与主账户生效集合的交集；主账户收回某项权限，子账户的生效集合随之缩小。

## 6. 与其它构形的关系
- **与 S22 钩子点与裁决栈（最易混淆）**：S25 针对一个共享的量，各方长期挂着各自的约束，合并出一个持续有效的生效值，撤掉约束才重新合并；S22 针对一次具体的事件，各模块各给一个裁决，合并出放行或拒绝，事件过去裁决即作废。区分办法：（1）合并的输入是「长期持有的请求对象」还是「这一次调用的返回值」；（2）输出是「一个数值或集合，被反复读取」还是「这一次的放行或拒绝」；（3）撤销有没有意义——S25 撤销一个请求会让生效值变化，S22 没有「撤销一个裁决」。内核里 seccomp 和 landlock 同样「只能收紧」，但它们是每次系统调用现算、结果是放行或拒绝，属于 S22；PM QoS 的延迟上限属于 S25。串联用法：S22 的前置钩子里，风控限额检查模块读取 S25 的生效限额，对本次金额做比较并给出裁决。
- **与 S26 层级配额记账**：S26 记已用量并逐级扣减；S25 算限额本身。每一级的上限可以由 S25 聚合，S26 用它来判断超限。
- **与 S09 作用域资源**：请求随所有者的作用域自动撤销，就是 S09 的「获取时登记释放动作」：登记请求即获取，撤销请求即释放，逆序释放。

## 7. 给 coding agent 的约束
**选型判据**
- 业务文档里出现「多方各自设置、最终取最严（或求和、取交集、取或）」，且设置是长期存在、可修改、可撤销的，选 S25。
- 如果每次事件都重新判断放行或拒绝，选 S22；如果只是「已用量不得超限」，选 S26。

**硬规则（每条可写成检查）**
1. 约束定义必须声明聚合方式、无约束值、冲突策略，三项缺一不通过 `build()`。
2. 业务代码里不得出现对生效值的直接赋值，也不得出现手写的 `Math.min` 之类对多个来源值的合并；合并只能在引擎里（求和后再按上限取小也算合并，用合计上限声明）。检查：搜索聚合约束的所有写入点，只有引擎类。
3. 请求必须通过 `open(...)` 得到句柄，只能调用句柄的 `set` 和 `close`；句柄不得跨请求方传递。
4. 每个请求必须带来源说明，且不得在 `finally` 之外手工撤销作用域内的句柄（用 try-with-resources 或随上下文关闭）。长期限制不放进代码块作用域：句柄归它代表的记录（风控策略、客户设置），记录撤掉时 `close`。
5. 聚合方式必须是枚举里的一个，且不得依赖请求登记顺序；自定义聚合函数必须通过「乱序重放结果相同」的测试。
6. 子约束只能收紧：子级生效值 = 自己聚合值与父级生效值取更严者；不得提供「放宽父级」的方法。
7. 变化响应只在生效值变化时触发，响应函数里不得再修改同一个约束的请求（避免循环）。
8. 空集合时返回无约束值，不返回 null。
9. 请求值和缺省值不得宽于无约束值，增、改时超出即拒绝；求和型不得为负。

**验收办法**
- 乱序测试：同一批请求按不同顺序登记，生效值必须相同。
- 撤销测试：逐个撤销请求，每撤一个，生效值等于剩余请求的聚合；全部撤完回到无约束值；请求方作用域结束后其请求不再生效。
- 冲突与变化通知测试：造成下限大于上限时按冲突策略处理（按优先方裁定的，两种登记顺序结果相同；拒绝的，保留旧生效值）；加入一个不改变生效值的请求（例如比现有上限更宽的上限），不得触发变化响应。
- 层级测试：把子级设置得比父级更宽，生效值仍不超过父级；父级收紧后子级生效值随之变小。
- 放宽与封顶测试：无约束值 50000 的取最小约束，登记 80000 被拒、生效值仍是 50000；求和约束的合计上限取自另一个取最小约束，它是 800 时登记 300、400、500，生效 800；它改成 2000 后变 1200。

**通用规矩**：除了上面的硬规则，还要守每张卡都适用的两条，见 [通用规矩](common-rules.md)：G1 缺省从严，放宽要显式写；G2 撞名、缺项、写了不生效，都当场报错。本卡已有对应规则的以本卡为准。

## 8. 遗留问题
**与笔记/要点不符之处（以源码为准）**
- 「只在聚合结果变化时作用到资源」只对 PM QoS 成立（`prev_value == curr_value`，`kernel/power/qos.c:139-146`）。interconnect 每次 `icc_set_bw` 都重新聚合并下发（`icc_set_bw` 内的 `apply_constraints`，`drivers/interconnect/core.c:713-726`），是否变化留给提供方。
- 「取最严」不准确：PM QoS 的类型名是取最大、取最小两种（另有未初始化占位 `PM_QOS_UNITIALIZED`，`include/linux/pm_qos.h:40-45`），频率下限用取最大，上限用取最小；「最严」要看这个量是下限还是上限。
- 块设备堆叠限制（z08 08.5）：笔记正文讲的是 `queue_limits` 的取副本、校验、提交（属 S11），「堆叠取交」只是一句带过。源码里堆叠是 `blk_stack_limits` 对各字段分别折叠：上限 `min_not_zero`，物理块大小和 `io_min` 取最大，`io_opt` 和对齐偏移用 `lcm_not_zero`，特性位用掩码继承或清除（`block/blk-settings.c:799-870`），不是统一的「取交」；它也不保存请求，每次重算。
- 笔记 z20 20.4 讲的是匹配表（属 S05），没有讲「跨 CPU 取系统级安全值」；本卡该实例来自补查 `arm64_ftr_safe_value`（`arch/arm64/kernel/cpufeature.c:929-950`）。`FTR_EXACT` 返回预设的安全值，不是最小或最大，`FTR_HIGHER_OR_ZERO_SAFE` 中任一方为 0 则取 0；它们仍与顺序无关。
- 笔记 z10 10.12 讲的是 thermal 阈值表；冷却设备的 `__thermal_cdev_update` 取各实例最大目标（`drivers/thermal/thermal_helpers.c:166-181`）来自补查，笔记未覆盖。
- memcg 四界限（z05 05.7）不是「合并出一个值」：`max` 是每一级各自检查（`page_counter_try_charge`，`mm/page_counter.c:118-170`）；`min`、`low` 才有自上而下的有效值计算（`effective_protection`，`:337-410`）；`page_counter_calculate_protection` 的注释说明该计算不是无状态的（`:421-422`，笔记引用未复核）。`memory.high` 的节流不属于聚合。
- z09 09.13、09.14 的 seccomp 和 landlock 是每次系统调用现算的收紧，不保存可修改的请求，归 S22；本卡 R6 只引用 landlock 的每层授权规则。
- z12 12.13 的 `phylink_resolve` 按工作模式选来源再取与，不是按类型声明的聚合，只有一处实例，不计入。
- z12 12.8 的投票合并是反例：吸收态、中性值、`PCI_ERS_RESULT_DISCONNECT` 只被 `PCI_ERS_RESULT_NEED_RESET` 升级，结果依赖顺序（`drivers/pci/pcie/err.c:24-46`，已复核）。

**证据偏弱之处**
- 「有状态请求加聚合加变化检测」的完整形态只有 PM QoS 一处读全；interconnect 的自定义 `aggregate` 回调未读；regulator 的耦合稳压器路径（`regulator_balance_voltage`）未读。
- 子级只能收紧在内核里属于层级记账而不是请求聚合，PM QoS 与 interconnect 都没有层级；迁移时两者合并是新增设计，内核无完整对应。
- R5 在 PM QoS 的设备请求上只核对了设备移除时 `dev_pm_qos_constraints_destroy` 的入口（`drivers/base/power/qos.c:247`），未读完清理逻辑。
- 没有任何一条规则有构建期机器检查，内核里强制手段几乎都是运行期 `WARN` 和返回码。

**独立核对（2026-12-14）**：引用共 96 条；改写为完整路径 58 条（主要问题：裸写的 `qos.c`、`core.c` 被脚本和读者误解析为 `drivers/base/power/qos.c`、`drivers/regulator/core.c`，实际指 `kernel/power/qos.c`、`drivers/interconnect/core.c`；`dm-table.c` 下的 814-870 行实际是 `block/blk-settings.c`；`cpufeature.h` 补全为 `arch/arm64/include/asm/cpufeature.h`；另补全若干裸 `:行号`）；行号修正 3 条（`page_counter_try_charge` 的撤销循环范围扩为第 118-170 行；`freq_qos_apply` 扩为第 607-610 行；`icc_set_bw` 的下发范围改为第 713-726 行）；说法按源码改写 3 条（电压「交集为空即还原」改为：`regulator_check_consumers` 返回 `-EINVAL`，`regulator_balance_voltage` 失败时才还原旧值；`pm_qos_type` 除两种聚合类型外还有未初始化占位 `PM_QOS_UNITIALIZED`；R6 删去无依据的「没有放宽父级的接口」）；删除证据 0 条；补标识符 25 条；计数抽查 3 个、修正 1 个（`cpu_latency_qos_add_request` 在 `.c` 文件 31 个、`regulator_check_consumers\(` 调用 3 处均吻合；`icc_std_aggregate` 笔记写 10 处，源码根下 `rg -o -g '*.[ch]'` 为 12 处，已注明）。未能核实：「没有任何一条规则有构建期机器检查」等第 8 节概括性判断；interconnect 自定义 `aggregate`、regulator 耦合稳压器路径未读（原卡已记）。

- **2026-12-28 补了参数之间的约束**：原来无约束值只在没有请求时用，取最小、无约束值 50000 时登记 80000，生效值反而放宽到 80000；「求和再按总额封顶」没有落处（300+400+500 对 800，硬规则 2 不许业务取小，子父约束又要求聚合方式一致）；草图用「拒绝并保留旧值」处理下限超过上限，结果看登记先后。加了「请求值不宽于无约束值」、`生效值 = min(各请求之和, 合计上限)`、`生效下限 ≤ 生效上限` 三条。同步改了扩展点表（两行新增）、R4、新增 R11 和 R12、草图、构建期规则、硬规则 2、新增硬规则 9、验收和典型场景。R11、R12 是迁移新增；内核只能佐证无约束值取最宽端（`FREQ_QOS_MAX_DEFAULT_VALUE`，`kernel/power/qos.c:566`）。按上限裁定内核也有：先夹 `policy->max`，再让 `policy->min` 不超过它（`include/linux/cpufreq.h:497-498`）。独立核对（另一位重算了式子和反例）：查出 6 处，其中 3 处是错，已改。三处错：草图用 try-with-resources 持有长期限额（出块就撤），改为长期持有、下线时 `close`，硬规则 4 同步；「允许别人调高」那句在取最小下做不到；验收里要改的合计上限若是常数就改不了。另三处：R11 补明内核对超过缺省值的请求照收（`cpu_latency_qos_value_invalid` 只拒负数，`kernel/power/qos.c:223-226`）；R11、硬规则 9 补上求和型；配对约束补上限变了下限重算。
