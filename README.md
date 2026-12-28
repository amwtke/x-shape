<p align="center">
  <img src="shapes/figures/banner.svg" width="100%" alt="x-shape：17 个构形，让每一行代码只有一种写法">
</p>

https://github.com/user-attachments/assets/3100b604-f4f9-4e0e-89f1-0678fd617986

<p align="center">
  <b>构形</b>，是架构里反复出现的固定结构：框架定下不变的流程，业务只填留给它的扩展点，填错了有检查拦住。<br>
  这 17 个构形是从 Linux 7.0 内核源码里提炼出来的。点开任意一张，看它是什么、从哪儿来、什么时候用。
</p>

<!-- gallery:begin -->
<p align="center">
<a href="shapes/X01-plugin.md"><img src="shapes/figures/X01-plugin.svg" width="49%" alt="X01 插件：一个接口，多家实现，按规则选一家"></a>
<a href="shapes/X02-self-registration.md"><img src="shapes/figures/X02-self-registration.svg" width="49%" alt="X02 自注册与装配：就地声明，集中收集，按序拉起"></a>
<a href="shapes/X03-table-driven.md"><img src="shapes/figures/X03-table-driven.svg" width="49%" alt="X03 表驱动：一行一个业务元素，加需求就是加一行"></a>
<a href="shapes/X04-integration.md"><img src="shapes/figures/X04-integration.svg" width="49%" alt="X04 对接：各家不一样，先抹平再处理"></a>
<a href="shapes/X05-steps-and-undo.md"><img src="shapes/figures/X05-steps-and-undo.svg" width="49%" alt="X05 步骤链与撤销：按固定顺序一步步做，失败按相反顺序退回"></a>
<a href="shapes/X06-prepare-then-commit.md"><img src="shapes/figures/X06-prepare-then-commit.svg" width="49%" alt="X06 先验后提交：先在一边准备好、全部检查通过，再一次性生效"></a>
<a href="shapes/X07-retry-and-escalate.md"><img src="shapes/figures/X07-retry-and-escalate.svg" width="49%" alt="X07 重试与升级：失败或冲突之后，由框架决定再试几次、换什么手段"></a>
<a href="shapes/X08-state-machine.md"><img src="shapes/figures/X08-state-machine.svg" width="49%" alt="X08 状态机：对象在有限个状态之间按规定的路线流转"></a>
<a href="shapes/X09-dataflow-graph.md"><img src="shapes/figures/X09-dataflow-graph.svg" width="49%" alt="X09 数据流图：数据一批批流过由节点连成的图"></a>
<a href="shapes/X10-publish-and-retire.md"><img src="shapes/figures/X10-publish-and-retire.svg" width="49%" alt="X10 发布与下线：建好了才露面；下线先摘牌、等用完、再拆"></a>
<a href="shapes/X11-async-and-deferred.md"><img src="shapes/figures/X11-async-and-deferred.svg" width="49%" alt="X11 异步与延后：现在不做完，记下来，由固定的地方在固定的时机做"></a>
<a href="shapes/X12-hooks.md"><img src="shapes/figures/X12-hooks.svg" width="49%" alt="X12 钩子：主流程在固定的点上调用别人登记的回调：通知，或者拦截"></a>
<a href="shapes/X13-limits-and-backpressure.md"><img src="shapes/figures/X13-limits-and-backpressure.svg" width="49%" alt="X13 限额与流控：资源有限时，谁能用多少、快满了怎么办"></a>
<a href="shapes/X14-context-contract.md"><img src="shapes/figures/X14-context-contract.svg" width="49%" alt="X14 上下文契约：把「什么场合能调我」写成声明，让工具检查"></a>
<a href="shapes/X15-recovery-and-reconcile.md"><img src="shapes/figures/X15-recovery-and-reconcile.svg" width="49%" alt="X15 恢复与对账：做到一半进程没了，回来能接着做完或撤干净"></a>
<a href="shapes/X16-deadlines-and-heartbeats.md"><img src="shapes/figures/X16-deadlines-and-heartbeats.svg" width="49%" alt="X16 期限与心跳：迟迟不结束、迟迟没动静，由框架发现并处置"></a>
<a href="shapes/X17-cache-and-invalidation.md"><img src="shapes/figures/X17-cache-and-invalidation.svg" width="49%" alt="X17 缓存与失效：留一份下次直接用；源头变了，这一份按规矩作废"></a>
</p>
<!-- gallery:end -->

## 怎么用这个仓库

构形是设计思想，不绑定语言、框架和版本。用 Java、Python 还是 Go 来做，照的是同一套结构和规则。判断一个构形用没用上，看设计是不是照它来的，不看引用了哪个库。

### 拿到一个需求时

| 步骤 | 做什么 | 看哪里 |
|---|---|---|
| 1. 先排步骤表 | 一段逻辑只要能拆成有先后的几步（A→B→C），先排成一张步骤表，再往表上挂别的构形。只往前走的用 P01 顺序步骤链，中途失败要退回的用 S08 可逆步骤梯 | [X05 步骤链与撤销](shapes/X05-steps-and-undo.md) |
| 2. 选构形 | 对着每个构形「回答的问题」找。一份需求通常同时用到好几个 | [选型：从业务文档到构形](shapes/README.md) |
| 3. 选变体 | 每个构形先问一个问题，答案决定用哪个变体 | 构形页面里的「变体：怎么选」 |
| 4. 定落地方式 | 状态放内存还是落盘；进程中途没了回来怎么办；和数据库事务谁先谁后；多个实例同时跑怎么办。每种选择的后果已经由检查器穷举给出 | 规格卡的「落地时要定的事」，[formal/](formal/README.md) 里对应的说明页 |
| 5. 写代码和测试 | 照规格卡的规则写。描述文件里「好」的实例是该做到的，「坏」的实例是该写成测试去防的 | 规格卡第 3、5、7 节，`formal/Xnn-*.qnt` |

### 仓库里有什么

| 资源 | 内容 | 什么时候看 |
|---|---|---|
| [17 个构形页面](shapes/README.md) | 是什么、从哪个系统总结来的、使用场景、变体怎么选 | 想了解一个构形 |
| 规格卡（`shapes/Snn-*.md`） | 每个变体一张：框架固定什么、业务填什么、唯一写法规则、落地时要定的事、给 agent 的硬规则 | 动手设计和写代码 |
| [通用规矩](shapes/common-rules.md) | 每张规格卡都要守的两条：缺省从严，放宽要显式写；撞名、缺项、写了不生效，都当场报错 | 写代码和评审时，和规格卡的硬规则一起对 |
| [源码走读](shapes/examples/README.md) | 逐字摘自 Linux 7.0：框架固定了什么流程，一个真实的实现者只写了哪些代码，写错了谁来拦 | 想看真实代码怎么做 |
| [和业界的对照](shapes/compare/README.md) | 每个构形在 Spring、Kafka、MySQL、Redis 等软件和经典设计模式里对应什么 | 想从熟悉的东西找到对应 |
| [机器能检查的描述](formal/README.md) | 17 个构形各一份，用 Quint 写，和编程语言无关。共 1013 条检查，另有一张「反复出现的六类问题」表 | 定落地方式、写验收测试、交给不同的模型读 |
| [试做复盘](trial/README.md) | 用这些构形做了一个聚合支付平台，再加 8 条需求变更：哪些用上了、哪些没用上、构形管不到什么 | 想知道在真实项目里效果怎样 |
| [对照实验](trial/controlled-experiment.md) | 同一个模型、同一份需求跑九次，分三组：不给方法论、给构形、给 microservices.io。正确性、代码质量、性能、重启恢复、架构扩展性五项逐一对比，连同四处已知缺陷一起摆出来 | 想知道用了构形到底有没有用 |
| [第二次对照实验](trial/mrp-experiment.md) | 换一个算得出唯一答案的领域（制造业物料需求计划）再跑一次，三组各一次。接口契约写死在需求里、计划表逐格比对，结果三组全部满分，分不出高下；连同判分方自己犯的四个错一起摆出来 | 想知道换个领域结论还成不成立 |
| [第三次实验](trial/third-experiment.md) | 把「照没照构形做」和「照做了是不是更好改」分开量。构形组照做的比例明显更高（46% 对 5% 和 10%）；是不是更好改，按事先定的标准分不清 | 想知道构形对改需求有没有帮助 |
| [说明与用法](GUIDE.md) | 完整的说明：构形是什么、总表、建议的落地顺序、证据与核对办法 | 想通读一遍 |

### 交给 AI agent 时

仓库带了一个现成的 skill 入口：[skills/x-shape/](skills/x-shape/SKILL.md)。把这个目录整个拷到 agent 找 skill 的地方（Claude Code 是 `~/.claude/skills/x-shape/`，或者项目里的 `.claude/skills/x-shape/`），agent 在写重试、限流、状态机这类结构之前会先选卡、照卡写、再照硬规则逐条自查。目录是自足的：里面带着选型表和全部规格卡的拷贝，不依赖仓库的其它部分。装在 `~/.claude/skills/` 时要多做一步：规格卡在项目目录以外，Claude Code 读它们要先经你同意，无界面模式（`claude -p`）下没有人点同意，会直接拒绝，agent 只能凭入口那一页干活。在 `~/.claude/settings.json` 的 `permissions.allow` 里加一条 `Read(~/.claude/skills/x-shape/**)` 就不用每次同意。它也可以只用来做选型，或者按规格卡评审已有的代码。

不用 skill 时，手工把三样东西放进它的上下文：这段逻辑的步骤表；用到的变体规格卡的第 7 节（选型判据、硬规则、验收办法）；[formal/](formal/README.md) 里对应构形的说明页。评审它的产出时，对着规格卡的规则和说明页里的反例逐条看。

### 重跑检查

```bash
npm i -g @informalsystems/quint        # 需要 Node；穷举另需要 Java 17 以上
python3 -I formal/check.py X05         # 穷举检查一个构形；不带参数是全部
python3 -I formal/check.py --audit     # 查每条规则是否被推翻过、每个落地选择是否起作用
```

<p align="center">
  <a href="GUIDE.md">说明与用法</a> ·
  <a href="shapes/README.md">选型：从业务文档到构形</a> ·
  <a href="shapes/compare/README.md">和业界软件、设计模式的对照</a> ·
  <a href="shapes/figures/README.md">60 个变体的图</a>
</p>
