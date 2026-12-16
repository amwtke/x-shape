<p align="center">
  <img src="shapes/figures/banner.svg" width="100%" alt="x-shape：17 个构形，让每一行代码只有一种写法">
</p>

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

<p align="center">
  <a href="GUIDE.md">说明与用法</a> ·
  <a href="shapes/README.md">选型：从业务文档到构形</a> ·
  <a href="shapes/compare/README.md">和业界软件、设计模式的对照</a> ·
  <a href="shapes/figures/README.md">44 个变体的图</a>
</p>
