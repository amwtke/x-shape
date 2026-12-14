# x-shape：从 Linux 内核提炼架构形状

AI coding agent 写代码很快，没有架构约束时代码会很快失控。这个仓库从 Linux 7.0 源码里提炼「架构形状」，目标是三件事：

1. 大模型读业务文档就能判断该用哪个形状；
2. 形状确定后，代码放在哪、叫什么、怎么写，基本只有一种答案；
3. 形状连同它的检查办法一起，作为约束 coding agent 的 harness，让不同能力的模型产出相同的代码。

选内核做样本的原因：几千名贡献者、三千六百万行代码，但写一个驱动几乎没有结构上的自由度。core 掌握控制流和不变式，贡献者只填有类型的槽位，偏离会被工具链拒绝。

## 形状一览

每个形状一张点线图，画的是它的结构，点图或名字进详细页。前三个是作者已有的形状，点进去是用仓库自带例子写的源码走读；后面 31 个是从内核提炼的，点进去是规格卡，卡的第 4 节链接到它的源码走读。带读图说明的大图见 [shapes/figures/README.md](shapes/figures/README.md)，全部走读页的索引见 [shapes/examples/README.md](shapes/examples/README.md)。

<!-- gallery:begin -->

**已有的三个形状**

<table>
<tr>
<td width="25%" align="center" valign="top"><a href="shapes/examples/P01-myluncher.md"><img src="shapes/figures/P01-myluncher.svg" alt="MyLuncher 顺序步骤链" width="200"></a><br><a href="shapes/examples/P01-myluncher.md">MyLuncher 顺序步骤链</a></td>
<td width="25%" align="center" valign="top"><a href="shapes/examples/P02-statemachine.md"><img src="shapes/figures/P02-statemachine.svg" alt="statemachine 审批流状态机" width="200"></a><br><a href="shapes/examples/P02-statemachine.md">statemachine 审批流状态机</a></td>
<td width="25%" align="center" valign="top"><a href="shapes/examples/P03-pipeliner.md"><img src="shapes/figures/P03-pipeliner.svg" alt="pipeliner 流式数据流图" width="200"></a><br><a href="shapes/examples/P03-pipeliner.md">pipeliner 流式数据流图</a></td>
<td width="25%"></td>
</tr>
</table>

**A 多实现**

<table>
<tr>
<td width="25%" align="center" valign="top"><a href="shapes/S01-slot-table.md"><img src="shapes/figures/S01-slot-table.svg" alt="S01 槽位表" width="200"></a><br><a href="shapes/S01-slot-table.md">S01 槽位表</a></td>
<td width="25%" align="center" valign="top"><a href="shapes/S02-registry-match-table.md"><img src="shapes/figures/S02-registry-match-table.svg" alt="S02 注册与匹配表" width="200"></a><br><a href="shapes/S02-registry-match-table.md">S02 注册与匹配表</a></td>
<td width="25%" align="center" valign="top"><a href="shapes/S03-switchable-policy.md"><img src="shapes/figures/S03-switchable-policy.svg" alt="S03 可切换策略" width="200"></a><br><a href="shapes/S03-switchable-policy.md">S03 可切换策略</a></td>
<td width="25%" align="center" valign="top"><a href="shapes/S04-claim-chain.md"><img src="shapes/figures/S04-claim-chain.svg" alt="S04 认领链" width="200"></a><br><a href="shapes/S04-claim-chain.md">S04 认领链</a></td>
</tr>
<tr>
<td width="25%" align="center" valign="top"><a href="shapes/S05-quirk-table.md"><img src="shapes/figures/S05-quirk-table.svg" alt="S05 例外表" width="200"></a><br><a href="shapes/S05-quirk-table.md">S05 例外表</a></td>
<td width="25%" align="center" valign="top"><a href="shapes/S06-capability-negotiation.md"><img src="shapes/figures/S06-capability-negotiation.svg" alt="S06 能力协商与回退" width="200"></a><br><a href="shapes/S06-capability-negotiation.md">S06 能力协商与回退</a></td>
<td width="25%" align="center" valign="top"><a href="shapes/S07-neutral-ir.md"><img src="shapes/figures/S07-neutral-ir.svg" alt="S07 中立中间表示" width="200"></a><br><a href="shapes/S07-neutral-ir.md">S07 中立中间表示</a></td>
<td width="25%"></td>
</tr>
</table>

**B 多步骤**

<table>
<tr>
<td width="25%" align="center" valign="top"><a href="shapes/S08-reversible-step-ladder.md"><img src="shapes/figures/S08-reversible-step-ladder.svg" alt="S08 可逆步骤梯" width="200"></a><br><a href="shapes/S08-reversible-step-ladder.md">S08 可逆步骤梯</a></td>
<td width="25%" align="center" valign="top"><a href="shapes/S09-scoped-resource.md"><img src="shapes/figures/S09-scoped-resource.svg" alt="S09 作用域资源" width="200"></a><br><a href="shapes/S09-scoped-resource.md">S09 作用域资源</a></td>
<td width="25%" align="center" valign="top"><a href="shapes/S10-three-phase-negotiation.md"><img src="shapes/figures/S10-three-phase-negotiation.svg" alt="S10 三段式协商" width="200"></a><br><a href="shapes/S10-three-phase-negotiation.md">S10 三段式协商</a></td>
<td width="25%" align="center" valign="top"><a href="shapes/S11-validate-then-commit.md"><img src="shapes/figures/S11-validate-then-commit.svg" alt="S11 校验后原子提交" width="200"></a><br><a href="shapes/S11-validate-then-commit.md">S11 校验后原子提交</a></td>
</tr>
<tr>
<td width="25%" align="center" valign="top"><a href="shapes/S12-escalation-ladder.md"><img src="shapes/figures/S12-escalation-ladder.svg" alt="S12 升级阶梯" width="200"></a><br><a href="shapes/S12-escalation-ladder.md">S12 升级阶梯</a></td>
<td width="25%" align="center" valign="top"><a href="shapes/S13-optimistic-retry.md"><img src="shapes/figures/S13-optimistic-retry.svg" alt="S13 乐观重试环" width="200"></a><br><a href="shapes/S13-optimistic-retry.md">S13 乐观重试环</a></td>
<td width="25%" align="center" valign="top"><a href="shapes/S14-deferred-readiness.md"><img src="shapes/figures/S14-deferred-readiness.svg" alt="S14 依赖就绪与聚合装配" width="200"></a><br><a href="shapes/S14-deferred-readiness.md">S14 依赖就绪与聚合装配</a></td>
<td width="25%"></td>
</tr>
</table>

**C 生命周期**

<table>
<tr>
<td width="25%" align="center" valign="top"><a href="shapes/S15-two-phase-lifecycle.md"><img src="shapes/figures/S15-two-phase-lifecycle.svg" alt="S15 两段式生命周期" width="200"></a><br><a href="shapes/S15-two-phase-lifecycle.md">S15 两段式生命周期</a></td>
<td width="25%" align="center" valign="top"><a href="shapes/S16-gate-and-drain.md"><img src="shapes/figures/S16-gate-and-drain.svg" alt="S16 关闸排空" width="200"></a><br><a href="shapes/S16-gate-and-drain.md">S16 关闸排空</a></td>
<td width="25%" align="center" valign="top"><a href="shapes/S17-per-tenant-instance.md"><img src="shapes/figures/S17-per-tenant-instance.svg" alt="S17 每租户实例" width="200"></a><br><a href="shapes/S17-per-tenant-instance.md">S17 每租户实例</a></td>
<td width="25%"></td>
</tr>
</table>

**D 异步与事件**

<table>
<tr>
<td width="25%" align="center" valign="top"><a href="shapes/S18-request-completion.md"><img src="shapes/figures/S18-request-completion.svg" alt="S18 请求对象与完成回调" width="200"></a><br><a href="shapes/S18-request-completion.md">S18 请求对象与完成回调</a></td>
<td width="25%" align="center" valign="top"><a href="shapes/S19-settle-at-boundary.md"><img src="shapes/figures/S19-settle-at-boundary.svg" alt="S19 边界兑现" width="200"></a><br><a href="shapes/S19-settle-at-boundary.md">S19 边界兑现</a></td>
<td width="25%" align="center" valign="top"><a href="shapes/S20-notifier-chain.md"><img src="shapes/figures/S20-notifier-chain.svg" alt="S20 事件通知链" width="200"></a><br><a href="shapes/S20-notifier-chain.md">S20 事件通知链</a></td>
<td width="25%" align="center" valign="top"><a href="shapes/S21-event-bits-single-consumer.md"><img src="shapes/figures/S21-event-bits-single-consumer.svg" alt="S21 事件位与单消费者" width="200"></a><br><a href="shapes/S21-event-bits-single-consumer.md">S21 事件位与单消费者</a></td>
</tr>
</table>

**E 规则与裁决**

<table>
<tr>
<td width="25%" align="center" valign="top"><a href="shapes/S22-hook-verdict-stack.md"><img src="shapes/figures/S22-hook-verdict-stack.svg" alt="S22 钩子点与裁决栈" width="200"></a><br><a href="shapes/S22-hook-verdict-stack.md">S22 钩子点与裁决栈</a></td>
<td width="25%" align="center" valign="top"><a href="shapes/S23-rule-table.md"><img src="shapes/figures/S23-rule-table.svg" alt="S23 规则表" width="200"></a><br><a href="shapes/S23-rule-table.md">S23 规则表</a></td>
<td width="25%" align="center" valign="top"><a href="shapes/S24-operation-table.md"><img src="shapes/figures/S24-operation-table.svg" alt="S24 操作定义表" width="200"></a><br><a href="shapes/S24-operation-table.md">S24 操作定义表</a></td>
<td width="25%" align="center" valign="top"><a href="shapes/S25-constraint-aggregation.md"><img src="shapes/figures/S25-constraint-aggregation.svg" alt="S25 约束聚合" width="200"></a><br><a href="shapes/S25-constraint-aggregation.md">S25 约束聚合</a></td>
</tr>
</table>

**F 配额与流控**

<table>
<tr>
<td width="25%" align="center" valign="top"><a href="shapes/S26-hierarchical-charge.md"><img src="shapes/figures/S26-hierarchical-charge.svg" alt="S26 层级配额记账" width="200"></a><br><a href="shapes/S26-hierarchical-charge.md">S26 层级配额记账</a></td>
<td width="25%" align="center" valign="top"><a href="shapes/S27-watermark-backpressure.md"><img src="shapes/figures/S27-watermark-backpressure.svg" alt="S27 双水位背压" width="200"></a><br><a href="shapes/S27-watermark-backpressure.md">S27 双水位背压</a></td>
<td width="25%"></td>
<td width="25%"></td>
</tr>
</table>

**G 接口契约**

<table>
<tr>
<td width="25%" align="center" valign="top"><a href="shapes/S28-declarative-field-table.md"><img src="shapes/figures/S28-declarative-field-table.svg" alt="S28 声明式字段表" width="200"></a><br><a href="shapes/S28-declarative-field-table.md">S28 声明式字段表</a></td>
<td width="25%" align="center" valign="top"><a href="shapes/S29-extensible-contract.md"><img src="shapes/figures/S29-extensible-contract.svg" alt="S29 可扩展接口契约" width="200"></a><br><a href="shapes/S29-extensible-contract.md">S29 可扩展接口契约</a></td>
<td width="25%" align="center" valign="top"><a href="shapes/S30-single-source.md"><img src="shapes/figures/S30-single-source.svg" alt="S30 单一事实源" width="200"></a><br><a href="shapes/S30-single-source.md">S30 单一事实源</a></td>
<td width="25%" align="center" valign="top"><a href="shapes/S31-context-contract.md"><img src="shapes/figures/S31-context-contract.svg" alt="S31 上下文契约" width="200"></a><br><a href="shapes/S31-context-contract.md">S31 上下文契约</a></td>
</tr>
</table>

<!-- gallery:end -->

## 形状是什么

一个形状由五个要素组成，判定标准见 `survey/README.md` 第 2 节。

| 要素 | 含义 |
|---|---|
| 信号 | 业务文档里出现什么，就该用这个形状 |
| 骨架 | 引擎持有、业务代码不能改的控制流 |
| 槽位 | 业务代码要填的东西：回调、表项、声明 |
| 不变式 | 让写法唯一的规则：顺序、配对、上下文限制 |
| 强制 | 偏离时由谁发现：类型、构建期、静态检查、运行期断言、测试、评审 |

## 仓库里有什么

| 路径 | 内容 |
|---|---|
| `shapes/README.md` | 31 个一级形状的总表、从业务文档选型的三步法、规格卡模板、写卡规程、核对状态 |
| `shapes/Snn-*.md` | 31 张规格卡。每张含骨架、槽位、唯一写法规则、内核实例、迁移到业务系统的草图、给 coding agent 的约束 |
| `shapes/examples/` | 每个形状一页源码走读：引擎怎么走、一个实现者填了什么、写错了谁发现。31 页的代码逐字摘自 Linux 7.0，3 页摘自三个已有仓库自带的例子 |
| `shapes/figures/` | 每个形状一张点线图（SVG）和总览页 `shapes/figures/README.md`；`src/` 下是画图用的规格文件 |
| `shapes/existing-shapes-in-kernel.md` | MyLuncher、statemachine、pipeliner 三个已有形状在内核里的对应物，以及可以借鉴的做法 |
| `shapes/enforcement.md` | 内核的七层强制栈，以及它怎样映射成 harness 的分层（第 8 章是本项目的提议） |
| `shapes/candidates.md` | 26 个二级候选：有苗头，但证据或可迁移性还不够进一级 |
| `survey/` | 21 个分区的勘探笔记、三个已有仓库的分析（z00）、两个内核版本的趋势统计（z19）。笔记是线索，不是证据 |
| `tools/cite_check.py` | 把文档里的每个 `路径:行号` 对到源码上的只读脚本 |
| `tools/excerpt_check.py` | 核对走读页里的每个代码块是不是所标源码位置的逐字摘录 |
| `tools/link_examples.py` | 生成走读页索引，并在每张规格卡第 4 节插入指向走读页的链接 |
| `tools/draw_figures.py` | 从 `shapes/figures/src/` 的规格文件生成形状图、总览页，并把图插进规格卡 |

## 怎么用

1. **选型**。拿到业务文档，按 `shapes/README.md` 的「选型」一节走三步：文档里出现了什么，用判别问题在相近的形状里定一个，对照常见组合看有没有漏的。一份文档通常同时用到好几个形状。
2. **读卡**。先看 `shapes/examples/` 下同名的源码走读，用一处真实代码把骨架、槽位、强制点过一遍，再读卡。卡的第 2 节是骨架和槽位；第 3 节是规则，每条都写明内核怎样强制，没有机器强制的标「仅约定」；第 2 节末尾的「设计旋钮」是落地前必须定下来的选择，内核各子系统在这些地方做法不一。
3. **约束 agent**。把卡的第 7 节（选型判据、硬规则、验收办法）放进 agent 的上下文。硬规则每条都写成了能检查的形式。
4. **做成框架**。卡的第 5 节列出了哪些规则可以在定义对象 `build()` 时检查。规则尽量放在靠前的层：类型、构建期、静态检查，其次才是运行期断言、测试和评审。分层办法见 `shapes/enforcement.md` 第 8、9 章。

## 31 个形状与三个已有形状的关系

MyLuncher 管顺序步骤，statemachine 管状态图，pipeliner 管数据流图。它们没有覆盖的七项空白，各由下面的形状来填：

| 空白 | 形状 |
|---|---|
| 补偿回滚 | S08 可逆步骤梯、S09 作用域资源、S10 三段式协商、S11 校验后原子提交 |
| 规则表 | S23 规则表 |
| 按 key 选实现 | S01 槽位表、S02 注册与匹配表、S03 可切换策略、S24 操作定义表 |
| 权限钩子 | S22 钩子点与裁决栈、S20 事件通知链、S25 约束聚合、S31 上下文契约、S24、S01 |
| 生命周期 | S15 两段式生命周期、S16 关闸排空、S17 每租户实例、S14 依赖就绪与聚合装配、S09 |
| 配额背压 | S26 层级配额记账、S27 双水位背压、S16 |
| 版本演进 | S29 可扩展接口契约、S28 声明式字段表、S06 能力协商与回退、S11 |

其余形状不对应这七项，但各自对应一类常见的业务结构：S04 认领链、S05 例外表、S07 中立中间表示、S12 升级阶梯、S13 乐观重试环、S18 请求对象与完成回调、S19 边界兑现、S21 事件位与单消费者、S30 单一事实源。

## 建议的落地顺序

这是本项目的判断，依据是业务文档里出现的频率、不约束时代码发散的程度、能不能机器检查、离已有三个仓库有多近。

1. **S08 可逆步骤梯**。给 MyLuncher 的每一步加「撤销」，失败时由引擎逆序补偿。离已有代码最近，填的是补偿回滚。
2. **表族：S24、S28、S23、S05，加 S30**。它们都是「一个业务元素一行」，新需求的改动就是加一行，结构能机器检查，最接近「每行代码只有一种写法」。
3. **S01 加 S02 加 S06**（渠道接入），**S22**（风控与合规检查点），**S26**（分级额度）。
4. 其余按业务需要取用。

## 证据与核对

- 卡里的每个 `路径:行号` 都经过两道：写卡时回到源码确认，再由另一个没有参与写卡的 agent 逐条核对并改正。核对状态和抽样结果见 `shapes/README.md` 的「核对状态」一节，每张卡改了什么记在卡的第 8 节末尾。
- 标了「笔记计数」的数字没有重跑。Java 草图是示意，没有编译过。标「迁移新增」的规则是本项目的提议，内核里没有对应物。
- 总表里带 ※ 的形状，完整形态只在一个子系统里出现，说明见 `shapes/README.md`。

## 环境约定

文档里的路径假定下面几个目录与本仓库同级：

| 目录 | 用途 |
|---|---|
| `../linux-7.0` | Linux 7.0 源码（kernel.org 的发布包）。只读：不修改、不构建、不执行其中的脚本 |
| `../linux-5.11.4` | 只用于 `survey/z19-stats.md` 的趋势对比 |
| `../MyLuncher`、`../statemachine`、`../pipeliner` | 三个已有形状的仓库，只读 |

核对一张卡的引用：

```
python3 -I tools/cite_check.py --summary ../linux-7.0 shapes/S08-reversible-step-ladder.md
```

核对走读页的代码摘录和引用：

```
python3 -I tools/excerpt_check.py --summary ../linux-7.0 shapes/examples/[SP]*.md
python3 -I tools/cite_check.py --summary ../linux-7.0 shapes/examples/[SP]*.md
```

在不区分大小写的文件系统上解压内核源码，会有 13 对只差大小写的文件互相覆盖（netfilter 的 `xt_*`、`ipt_*`、`ip6t_*` 头文件和源文件，以及一个 litmus 测试），每对只留下一个。本仓库的引用没有落在这些文件上。
