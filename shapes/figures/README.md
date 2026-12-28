# 构形图

每个变体一张点线图，只画结构，不写字。图例：

- 实心点：已经存在的东西（一个实现、一个步骤、一个对象）。
- 空心环：由核心规定、等着被填的位置，或者还没发生、已经不在的状态。
- 实线：引擎走的控制流或已经建立的绑定；虚线：可能发生、被跳过或被撤回的那部分。
- 短粗线：闸门或界线；外框：作用域、租户或容器；叉号：被拒绝。
- 橙色：这个变体要讲的那一处。

图由 `tools/draw_figures.py` 从 `shapes/figures/src/` 下的规格文件生成，要改图就改规格文件再重跑脚本。
图按构形分组，每个构形下面是它的各个变体。底色只区分大类（结构、流程、时序、横切），没有别的含义。

同一个目录里还有首页用的两样图，也由这个脚本生成：横幅 `banner.svg`，和 17 个构形各一张的封面 `Xnn-*.svg`。封面左边是这个构形第一个变体的点线图，右边的字取自 `shapes/catalog.json`。

## [X01 插件](../X01-plugin.md)：一个接口，多家实现，按规则选一家

<table>
<tr>
<td width="50%" valign="top"><img src="S01-ops-table.svg" alt="S01 接口表"><br><a href="../S01-ops-table.md"><b>S01 接口表</b></a><br>左边是核心，中间一列空心环是它规定的扩展点，核心只通过扩展点往下调。右边橙色的实现者把自己的函数填进去（环里的点）；没填的那个扩展点留空，由核心走默认行为。</td>
<td width="50%" valign="top"><img src="S02-registry-match-table.svg" alt="S02 注册与匹配表"><br><a href="../S02-registry-match-table.md"><b>S02 注册与匹配表</b></a><br>右边是登记进来的实现，各自带一个匹配键（中间的橙色环）。左边是出现的对象，核心拿对象去对键，对上就绑定，所以连线按键走，不按位置走。最下面那个对象暂时没人认领，等有实现登记时再配。</td>
</tr>
<tr>
<td width="50%" valign="top"><img src="S03-switchable-policy.svg" alt="S03 可切换策略"><br><a href="../S03-switchable-policy.md"><b>S03 可切换策略</b></a><br>左边的核心同一时刻只接一个策略（橙色，粗线）。另外两个已经登记在同一条轨道上，随时可以换上去；换的动作由核心做，调用方不知道现在用的是哪个。</td>
<td width="50%" valign="top"><img src="S04-claim-chain.svg" alt="S04 认领链"><br><a href="../S04-claim-chain.md"><b>S04 认领链</b></a><br>请求从左边进来，沿链逐个问「这是不是你的」。前两个说不是，就接着往下问；橙色那个认领了，由它处理并给出结果，后面的不再问（虚线）。</td>
</tr>
</table>

## [X02 自注册与装配](../X02-self-registration.md)：就地声明，集中收集，按序拉起

<table>
<tr>
<td width="50%" valign="top"><img src="S32-self-registration.svg" alt="S32 自注册"><br><a href="../S32-self-registration.md"><b>S32 自注册</b></a><br>上面三个虚线框是三个源文件，各家的部件（实心点）就写在自己的文件里，并在原地声明自己属于哪一级。没有人手写总清单：构建工具把所有声明收到下面那条橙色的线上，按级别排好，引擎沿着这条线从左到右挨个执行。连线交叉，说明先后由级别决定，和文件摆在哪里无关。</td>
<td width="50%" valign="top"><img src="S14-deferred-readiness.svg" alt="S14 依赖就绪与聚合装配"><br><a href="../S14-deferred-readiness.md"><b>S14 依赖就绪与聚合装配</b></a><br>中间的大环是整体，三根辐条是它声明要等的部件。左边两个已经到位；右边那个位置还空着，所以整体保持「未就绪」，既不报错也不空转。橙色的部件一到，引擎自己把整体装起来；任何一个部件离开，整体先拆。</td>
</tr>
<tr>
<td width="50%" valign="top"><img src="S17-per-tenant-instance.svg" alt="S17 每租户实例"><br><a href="../S17-per-tenant-instance.md"><b>S17 每租户实例</b></a><br>上面橙色的是只写一次的定义：这个模块在一个租户里要建什么、拆什么。下面每个框是一个租户，框里是照定义建出来的同一套东西，彼此隔离。右边虚线框是刚开出来的新租户，引擎正在按同一份定义给它建一套；状态不许放在框外面。</td>
<td width="50%"></td>
</tr>
</table>

## [X03 表驱动](../X03-table-driven.md)：一行一个业务元素，加需求就是加一行

<table>
<tr>
<td width="50%" valign="top"><img src="S24-operation-table.svg" alt="S24 操作定义表"><br><a href="../S24-operation-table.md"><b>S24 操作定义表</b></a><br>一行定义一个操作：前面两个小环是它声明的属性，后面的点是处理函数。请求从左边进来，先过一道所有操作共用的检查（竖线），核心按行里的声明统一把关，再跳到被点名的那一行（橙色）。加一个操作就是加一行。</td>
<td width="50%" valign="top"><img src="S28-declarative-field-table.svg" alt="S28 声明式字段表"><br><a href="../S28-declarative-field-table.md"><b>S28 声明式字段表</b></a><br>左边是外面送来的原始输入，乱而不可信。中间一列橙色的环是声明出来的字段表：每个字段是什么类型、允许什么范围，一行一个。引擎拿输入逐项对表，对不上的在这里就被拒绝；过了表的（右边排齐的点）才交给业务代码，业务代码里不再写校验。</td>
</tr>
<tr>
<td width="50%" valign="top"><img src="S23-rule-table.svg" alt="S23 规则表"><br><a href="../S23-rule-table.md"><b>S23 规则表</b></a><br>每一行是一条规则：空心环是条件，实心点是动作。输入从左上进来，引擎顺着左边的脊线从上往下一行行比；橙色那行第一个对上，执行它的动作并得出结论，下面的行不再看（虚线）。改规则就是改表，引擎不动。</td>
<td width="50%" valign="top"><img src="S05-quirk-table.svg" alt="S05 例外表"><br><a href="../S05-quirk-table.md"><b>S05 例外表</b></a><br>粗线是所有对象都走的通用路径。上面那一小排是例外表：只有被表点名的那个对象（橙色）绕出去走一段特殊处理再并回来，其余对象不受影响，通用路径里也不出现对它的判断。</td>
</tr>
<tr>
<td width="50%" valign="top"><img src="S50-layered-settings.svg" alt="S50 分层取值"><br><a href="../S50-layered-settings.md"><b>S50 分层取值</b></a><br>三条横线是三层设置，越靠上越优先；三列是三项设置。实心点表示这一层给了这一项，空心环表示没表态。每一项单独从上往下找，第一个实心点说了算，顺着曲线落进下面框里的最终结果：左边一项由最上层定，中间一项上层没给、由中间层定（橙色），右边一项只有最下层给了。</td>
<td width="50%" valign="top"><img src="S52-peer-parameter-table.svg" alt="S52 对接方参数表"><br><a href="../S52-peer-parameter-table.md"><b>S52 对接方参数表</b></a><br>框里是一张表，一行一个对接方：竖线左边的点是键，右边三个点是这一家的参数，大小不同表示值不同。左边的来访者按键找到自己那一行，带着它的参数走进右边同一条流程（粗箭头）；新接一家只加一行（橙色）；最下面那个在表里没有行，被叉号挡在外面。</td>
</tr>
<tr>
<td width="50%" valign="top"><img src="S30-single-source.svg" alt="S30 单一事实源"><br><a href="../S30-single-source.md"><b>S30 单一事实源</b></a><br>左边橙色的三个点是只写一遍的清单。右边三组东西都是从它展开出来的，所以形状各异，但个数和内容永远对得上（每组都是三个点）。要加一项只改左边，右边不许手写。</td>
<td width="50%"></td>
</tr>
</table>

## [X04 对接](../X04-integration.md)：各家不一样，先抹平再处理

<table>
<tr>
<td width="50%" valign="top"><img src="S07-neutral-ir.svg" alt="S07 中立中间表示"><br><a href="../S07-neutral-ir.md"><b>S07 中立中间表示</b></a><br>左边三个来源都只翻译成中间那一个表示（橙色），右边三个去向都只从它读。两侧互不认识，加一个来源或去向只多一条线。</td>
<td width="50%" valign="top"><img src="S06-capability-negotiation.svg" alt="S06 能力协商与回退"><br><a href="../S06-capability-negotiation.md"><b>S06 能力协商与回退</b></a><br>左右两方各报自己会什么。两边都会的（橙色）才启用；左边想要而右边不会的那一项（空心环）不报错，由下面那条虚线上的通用实现补上。</td>
</tr>
<tr>
<td width="50%" valign="top"><img src="S29-extensible-contract.svg" alt="S29 可扩展接口契约"><br><a href="../S29-extensible-contract.md"><b>S29 可扩展接口契约</b></a><br>上面一行是新版本的接口，下面是只认识旧版本的对方。前三个字段两边一致，位置永远不动；新字段（橙色）只许接在末尾，旧的一方看不到它们，按缺省值处理（下面的小环）。最右边两个空心环是预留位，现在必须填零，谁填了别的就拒绝，这样将来才有地方可长。</td>
<td width="50%"></td>
</tr>
</table>

## [X05 步骤链与撤销](../X05-steps-and-undo.md)：按固定顺序一步步做，失败按相反顺序退回

<table>
<tr>
<td width="50%" valign="top"><img src="P01-myluncher.svg" alt="P01 MyLuncher 顺序步骤链"><br><a href="../examples/P01-myluncher.md"><b>P01 MyLuncher 顺序步骤链</b></a><br>一件事拆成几个步骤，引擎按声明的顺序挨个执行（上面那条线）。步骤之间不直接传话，都读写下面那个橙色的上下文；某一步说「到此为止」或者抛出异常，后面的就不再执行。</td>
<td width="50%" valign="top"><img src="S08-reversible-step-ladder.svg" alt="S08 可逆步骤梯"><br><a href="../S08-reversible-step-ladder.md"><b>S08 可逆步骤梯</b></a><br>上面一条轨是「做」，一步步往上走；每一步都用一根横档连着自己的「撤销」。走到橙色那一步失败，引擎掉头，沿下面那条轨按相反顺序把做过的撤销执行一遍。</td>
</tr>
<tr>
<td width="50%" valign="top"><img src="S09-scoped-resource.svg" alt="S09 作用域资源"><br><a href="../S09-scoped-resource.md"><b>S09 作用域资源</b></a><br>每个框是一个作用域，资源（点）在哪一层拿到就归哪一层。离开作用域时由框负责释放，里层先放、外层后放，顺序和获取相反；代码里不出现手写的释放。</td>
<td width="50%"></td>
</tr>
</table>

## [X06 先验后提交](../X06-prepare-then-commit.md)：先在一边准备好、全部检查通过，再一次性生效

<table>
<tr>
<td width="50%" valign="top"><img src="S11-validate-then-commit.svg" alt="S11 校验后原子提交"><br><a href="../S11-validate-then-commit.md"><b>S11 校验后原子提交</b></a><br>上面的实线是外面看得到的现行状态。修改先在下面的副本上做（虚线和空心环），校验不过就整份丢掉（叉号），现行状态毫发无损；通过橙色的提交点之后一次换上去，提交点之后不再允许失败。</td>
<td width="50%" valign="top"><img src="S10-three-phase-negotiation.svg" alt="S10 三段式协商"><br><a href="../S10-three-phase-negotiation.md"><b>S10 三段式协商</b></a><br>上面是协调者，下面是三个互相独立的参与方。先逐个问「行不行」（实线）；右边橙色那个说不行，协调者就对已经答应的两个逐个发撤回（虚线），最后要么三个都生效，要么一个都不生效。</td>
</tr>
</table>

## [X07 重试与升级](../X07-retry-and-escalate.md)：失败或冲突之后，由框架决定再试几次、换什么手段

<table>
<tr>
<td width="50%" valign="top"><img src="S13-optimistic-retry.svg" alt="S13 乐观重试环"><br><a href="../S13-optimistic-retry.md"><b>S13 乐观重试环</b></a><br>不加锁，先读一份快照（左），照着它算（上），提交前核对快照是否还成立（右边的环）。成立就出去；中途被别人改过（橙色）就沿下半圈回去重来，重来的只是自己这一圈，不挡别人。</td>
<td width="50%" valign="top"><img src="S44-backoff-retry.svg" alt="S44 退避重试"><br><a href="../S44-backoff-retry.md"><b>S44 退避重试</b></a><br>下面一排实心点是同一件事的几次尝试，从左到右是时间。前三次对方都不行（叉号），第四次成了（右上的实心点）。橙色的弧是两次尝试之间的等待：一次比一次长。最右边的短粗线是总时限，过了它就不再试。</td>
</tr>
<tr>
<td width="50%" valign="top"><img src="S12-escalation-ladder.svg" alt="S12 升级阶梯"><br><a href="../S12-escalation-ladder.md"><b>S12 升级阶梯</b></a><br>底下的细线是正常运行。出了问题先用代价最小的手段（最小的点），治好了就落回正常运行（虚线）；治不好才升一级，手段越来越重，橙色是最后一招。先试哪个、什么时候升级由引擎定，不由各个处理者自己决定。</td>
<td width="50%" valign="top"><img src="S45-circuit-breaker.svg" alt="S45 熔断与回退"><br><a href="../S45-circuit-breaker.md"><b>S45 熔断与回退</b></a><br>左边的实心点是调用方，右边的实心点是下游，上方三个叉是记下来的连续失败。中间橙色的短粗线是拉下来的闸：调用走到这里就停住，改走下面的弧线，拿备用结果（空心环，等业务来填）。闸右边的虚线和小点是隔一阵放过去的少量试探，成了才把闸抬起来。</td>
</tr>
<tr>
<td width="50%" valign="top"><img src="S46-dead-letter.svg" alt="S46 死信转存"><br><a href="../S46-dead-letter.md"><b>S46 死信转存</b></a><br>上面一行是主流程，一件接一件往右走。中间那个大点处理时，有一件试到头还做不成，往下落进专门的存放处（外框，空心环是还剩的容量）。橙色的点是存进去的那一条：过了短粗线这道闸，也就是确认存下了，原件才算从主流程里移走，后面的照常往右。左边的虚线是人工重投，回到同一个处理入口；右边的叉号是放弃。</td>
<td width="50%"></td>
</tr>
</table>

## [X08 状态机](../X08-state-machine.md)：对象在有限个状态之间按规定的路线流转

<table>
<tr>
<td width="50%" valign="top"><img src="P02-statemachine.svg" alt="P02 statemachine 审批流状态机"><br><a href="../examples/P02-statemachine.md"><b>P02 statemachine 审批流状态机</b></a><br>点是业务状态，带箭头的线是允许的转移，和 BA 画的审批流程图一一对应。橙色是当前所在的状态，从它出发只能走画出来的线，图上没有的转移会被拒绝。下面那条弧线是退回重走，右上带芯的环是终态。</td>
<td width="50%" valign="top"><img src="S42-one-time-credential.svg" alt="S42 一次性凭据"><br><a href="../S42-one-time-credential.md"><b>S42 一次性凭据</b></a><br>左边两个实心点是带着同一张凭据来的两个请求。橙色的点是认领：没用过才标成已用，这一步一次做完，所以只有一个请求过得去，过去了才办事（右边的实心点）。另一个请求被挡在外面（叉号），虚线表示它没有往下走。上方的空心环是凭据发出时留下的记录，认领划掉的就是它。</td>
</tr>
<tr>
<td width="50%" valign="top"><img src="S54-idempotent-receipt.svg" alt="S54 幂等受理"><br><a href="../S54-idempotent-receipt.md"><b>S54 幂等受理</b></a><br>左边两个一样的实心点是同一个请求来了两次。中间的空心环是登记处。上面是第一次：没登记过，进右边办理处办一遍，办完留下一条带结果的记录（橙色）。下面是第二次：在登记处被认出来，沿下面的线直接取那条记录里的结果返回给对方，不再进办理处。</td>
<td width="50%"></td>
</tr>
</table>

## [X09 数据流图](../X09-dataflow-graph.md)：数据一批批流过由节点连成的图

<table>
<tr>
<td width="50%" valign="top"><img src="P03-pipeliner.svg" alt="P03 pipeliner 流式数据流图"><br><a href="../examples/P03-pipeliner.md"><b>P03 pipeliner 流式数据流图</b></a><br>每个点是一段处理，线是数据的流向，整张图和 BA 画的数据流图一一对应。数据可以分叉，也可以在橙色那样的节点汇合；每段只管自己这一步，上下游之间的缓冲和背压由框架负责。</td>
<td width="50%"></td>
</tr>
</table>

## [X10 发布与下线](../X10-publish-and-retire.md)：建好了才露面；下线先摘牌、等用完、再拆

<table>
<tr>
<td width="50%" valign="top"><img src="S15-two-phase-lifecycle.svg" alt="S15 两段式生命周期"><br><a href="../S15-two-phase-lifecycle.md"><b>S15 两段式生命周期</b></a><br>从左到右是一个对象的一生。上坡是私下准备，准备完的最后一步才公开（橙色顶点），使用者只在公开期间拿得到它（下面三条细线）；下坡先撤下公开，等手里还握着它的使用者都放手，最后才释放。两端的空心环表示此时对象不存在。</td>
<td width="50%" valign="top"><img src="S16-gate-and-drain.svg" alt="S16 关闸排空"><br><a href="../S16-gate-and-drain.md"><b>S16 关闸排空</b></a><br>两条横线之间是处理通道。要做维护时先把闸（橙色）关上，新来的停在闸外排队；已经在里面的不打断，让它们走完。等里面一个都不剩，才动手改，改完开闸。</td>
</tr>
<tr>
<td width="50%" valign="top"><img src="S55-cooperative-stop.svg" alt="S55 协作式停止"><br><a href="../S55-cooperative-stop.md"><b>S55 协作式停止</b></a><br>中间那条长线是一个接一个的工作单元，从左往右做：实心点是做过的和正在做的，空心环是没做的。上面左边的点是停止方，它只做一件事：放下一个「请停」记号（橙色）。干活的做完手上这个单元，走到单元之间的检查点（短粗线）才看见记号，拐进下面一小段收尾，停在末端的实心点上；后面的单元不再开。最下面的虚线是停止方等到对方确实退出。</td>
<td width="50%"></td>
</tr>
</table>

## [X11 异步与延后](../X11-async-and-deferred.md)：现在不做完，记下来，由固定的地方在固定的时机做

<table>
<tr>
<td width="50%" valign="top"><img src="S18-request-completion.svg" alt="S18 请求对象与完成回调"><br><a href="../S18-request-completion.md"><b>S18 请求对象与完成回调</b></a><br>左边发起方把请求做成一个对象（橙色）交出去就返回，不等。请求自己带着「完成后找谁」（挂在下面的小环）。右边执行完，沿下面那条线回来兑现这个回调，不管成功、失败还是取消，都恰好一次。</td>
<td width="50%" valign="top"><img src="S19-settle-at-boundary.svg" alt="S19 边界兑现"><br><a href="../S19-settle-at-boundary.md"><b>S19 边界兑现</b></a><br>上面的线是正在进行的操作，途中产生的对外动作先不做，只记一笔（空心环）。到了橙色的边界，再把攒下的一次兑现出去（右边三个点）。边界之前失败，记下的直接作废，外面什么都没看见。</td>
</tr>
<tr>
<td width="50%" valign="top"><img src="S21-event-bits-single-consumer.svg" alt="S21 事件位与单消费者"><br><a href="../S21-event-bits-single-consumer.md"><b>S21 事件位与单消费者</b></a><br>左边的生产者谁都可以随时置位，同一位被置多少次都只算一次（两条线进同一格）。中间那一列是待处理的事件位。右边橙色的唯一消费者一次把它们全部取走清零，再挨个处理；因为只有它一个在处理，处理逻辑里不需要再加锁。</td>
<td width="50%" valign="top"><img src="S57-schedule-trigger.svg" alt="S57 按时刻表触发"><br><a href="../S57-schedule-trigger.md"><b>S57 按时刻表触发</b></a><br>上面是时间轴，等距的点是一个个计划时刻，到点就往下落一次执行。空心的那一拍错过了，沿虚线并到下一拍（橙色），只做一次。下面的长条是上一次还在跑，这时又到点的那条线被短粗线拦住。</td>
</tr>
</table>

## [X12 钩子](../X12-hooks.md)：主流程在固定的点上调用别人登记的回调：通知，或者拦截

<table>
<tr>
<td width="50%" valign="top"><img src="S20-notifier-chain.svg" alt="S20 事件通知链"><br><a href="../S20-notifier-chain.md"><b>S20 事件通知链</b></a><br>左边橙色的是事件的发出方，它只管往链上喊一声，不知道也不关心谁在听。下面挂着的是各自登记上来的订阅者，引擎按登记时声明的次序挨个叫；谁挂上、谁摘掉，发出方的代码都不用改。</td>
<td width="50%" valign="top"><img src="S22-hook-verdict-stack.svg" alt="S22 钩子点与裁决栈"><br><a href="../S22-hook-verdict-stack.md"><b>S22 钩子点与裁决栈</b></a><br>横线是核心的主流程，空心环是它在固定位置开的钩子。钩子上面叠着几个互不认识的检查模块，引擎挨个问；橙色那个说不行，裁决到此为止，后面的不再问，主流程被拦下（短粗线），后面的操作没有发生。怎么合并各家的意见由引擎规定，模块自己不决定。</td>
</tr>
<tr>
<td width="50%" valign="top"><img src="S41-wrapper-stack.svg" alt="S41 同接口套层"><br><a href="../S41-wrapper-stack.md"><b>S41 同接口套层</b></a><br>三层方框一层套一层，外层只看得见里面的一层。左边实心点是调用方，一条实线从外往里穿过各层，到最里面的实心点（真正干活的实现）。大多数调用原样穿过去；橙色那个点是中间那层自己拦下的调用（比如缓存命中），它不再往里传，直接答复（虚线回到左下的空心环）。</td>
<td width="50%" valign="top"><img src="S43-defaults-then-customize.svg" alt="S43 先缺省后定制"><br><a href="../S43-defaults-then-customize.md"><b>S43 先缺省后定制</b></a><br>外框里是还没公开的对象：左边的实心点是框架建好、填了缺省值的对象，它沿横线往右走，经过三个固定的位置（空心环）。上面挂着各方登记的回调，按从左到右的固定次序改它；中间那个位置没人登记，对象照样往下走。橙色是最后跑的使用者的回调，它改的算数。出框之前有一道闸（短粗线）：框架补齐、校验，通过了才交给右边的使用者。</td>
</tr>
</table>

## [X13 限额与流控](../X13-limits-and-backpressure.md)：资源有限时，谁能用多少、快满了怎么办

<table>
<tr>
<td width="50%" valign="top"><img src="S26-hierarchical-charge.svg" alt="S26 层级配额记账"><br><a href="../S26-hierarchical-charge.md"><b>S26 层级配额记账</b></a><br>一棵额度树：叶子是实际消耗的地方，上面每一层都有自己的上限。记一笔账要从叶子沿粗线一级一级往上记，每一级都得装得下。这里橙色那一级已经顶到上限（挡在上行线上的短粗线），这笔账到它为止被拒，下面已经记上的要退回去；兄弟分支不受影响。</td>
<td width="50%" valign="top"><img src="S27-watermark-backpressure.svg" alt="S27 双水位背压"><br><a href="../S27-watermark-backpressure.md"><b>S27 双水位背压</b></a><br>中间的框是缓冲，里面的点是积压。涨到上面那条橙色线（高水位）就把入口关上；要一直排到下面那条线（低水位）以下才重新放行，两条线之间的距离防止开开关关。</td>
</tr>
<tr>
<td width="50%" valign="top"><img src="S47-rate-limit.svg" alt="S47 按键限速"><br><a href="../S47-rate-limit.md"><b>S47 按键限速</b></a><br>中间两个框是两个键各自的额度桶，实心点是还剩的次数，空心环是用掉了的。左边的请求只找自己键的那个桶：上面的桶里还有，扣一个就过去（右边的点）；下面的桶空了，挡在门外（叉号），别的键不受影响。橙色是补充：额度随时间自己流回桶里，封顶到桶的大小，请求做完并不归还。</td>
<td width="50%" valign="top"><img src="S48-concurrency-permits.svg" alt="S48 并发名额"><br><a href="../S48-concurrency-permits.md"><b>S48 并发名额</b></a><br>中间的框里是固定的几个名额，这里画了三个：两个实心点正占着，橙色空环是刚做完的那个还回来的。做完的从右边离开（虚线），空出来的名额马上给左下排在最前面的那个。左上那个到得不巧，名额都有主了又排不上，在门口就被拒（叉号）。</td>
</tr>
<tr>
<td width="50%" valign="top"><img src="S49-hard-cap.svg" alt="S49 硬上限"><br><a href="../S49-hard-cap.md"><b>S49 硬上限</b></a><br>外框是一次操作。里面的实心点是一步接一步做掉的工作，每做一步记一个数。橙色的短粗线是事先定死的上限：走到这里就停，再往后的那一步不做（叉号）。虚线退回起点，表示已经做过的部分整个作废，不留半截结果；下一次操作从零数起。</td>
<td width="50%" valign="top"><img src="S51-weighted-share.svg" alt="S51 按权重分配"><br><a href="../S51-weighted-share.md"><b>S51 按权重分配</b></a><br>中间的横线是一整份，两道长界线之间按权重切成长短不一的三段（约 5、3、2），每段归下面一方，点的大小表示权重。上面进来的请求落在横线上的某一点（橙色），落在哪一段就归哪一方（实线），这次没轮到的两方用虚线。请求自己不指定去处，改比例只要挪中间的界线。</td>
</tr>
<tr>
<td width="50%" valign="top"><img src="S25-constraint-aggregation.svg" alt="S25 约束聚合"><br><a href="../S25-constraint-aggregation.md"><b>S25 约束聚合</b></a><br>左边每个点是一个使用方提的要求，大小不一。谁也不直接去动右边的资源，都只把要求交给中间的聚合点；聚合点按固定规则合出一个生效值（这里是取最严的那个，橙色）再去设资源。有人撤回要求，重新合一遍，资源自动回到其余人里最严的那个。</td>
<td width="50%"></td>
</tr>
</table>

## [X14 上下文契约](../X14-context-contract.md)：把「什么场合能调我」写成声明，让工具检查

<table>
<tr>
<td width="50%" valign="top"><img src="S31-context-contract.svg" alt="S31 上下文契约"><br><a href="../S31-context-contract.md"><b>S31 上下文契约</b></a><br>左边是核心，它在两种场合调用业务代码。外面的大框是宽松场合，可以做右上角那个会等待的动作。里面的小框是受限场合：橙色的回调是在这里面被叫起来的，它再去做那个会等待的动作就越界了（叉号）。每个扩展点在哪种场合被调用、允许做什么，是契约的一部分。</td>
<td width="50%"></td>
</tr>
</table>

## [X15 恢复与对账](../X15-recovery-and-reconcile.md)：做到一半进程没了，回来能接着做完或撤干净

<table>
<tr>
<td width="50%" valign="top"><img src="S33-intent-log-replay.svg" alt="S33 意图日志与重放"><br><a href="../S33-intent-log-replay.md"><b>S33 意图日志与重放</b></a><br>左边框里是持久的日志：每一行左边是动手前先记下的意图（实心点），右边是做完后配上的完成记录。前两行都配上了。橙色那一行只有意图，完成记录的位置还是空环，说明动手后进程没了。中间的粗线是重启：重启后先扫日志，只把橙色那一条挑出来，沿下面的线交给重放去做完。</td>
<td width="50%" valign="top"><img src="S34-dirty-mark-redo.svg" alt="S34 待办标记与重做"><br><a href="../S34-dirty-mark-redo.md"><b>S34 待办标记与重做</b></a><br>左边是三件要做的事，每件动手前先在中间的名单上留一个记号（点），做完把记号擦掉（空心环）。右边的粗线是一次重启：重启后名单上还剩一个没擦掉的记号（橙色），就只对它做一遍同样的重做（右边的大点），不管它当时做到了哪一步。</td>
</tr>
<tr>
<td width="50%" valign="top"><img src="S35-desired-state-reconcile.svg" alt="S35 期望状态对账"><br><a href="../S35-desired-state-reconcile.md"><b>S35 期望状态对账</b></a><br>左边一列是「应该是什么样」，右边一列是「现在是什么样」，同一行对着比。对得上的行（实线）什么也不做；比出来不一样的那一行（虚线箭头）只补那一点，橙色就是这一点差。下面的回环表示每次有变化都再转一圈重新比，不记做到哪一步。</td>
<td width="50%" valign="top"><img src="S53-progress-cursor-resume.svg" alt="S53 进度位点续做"><br><a href="../S53-progress-cursor-resume.md"><b>S53 进度位点续做</b></a><br>上面一排点是要做的一长串活，从左到右；左边实心的已经做完，橙色的短线是「做到这里」的位置。位置往下落进方框，表示这一个数存了盘。叉号是正在做下一件时中途停了；下面一排是重启后从存下的位置接着往右做，前面做完的不再碰。</td>
</tr>
</table>

## [X16 期限与心跳](../X16-deadlines-and-heartbeats.md)：迟迟不结束、迟迟没动静，由框架发现并处置

<table>
<tr>
<td width="50%" valign="top"><img src="S36-request-deadline.svg" alt="S36 请求期限与超时处置"><br><a href="../S36-request-deadline.md"><b>S36 请求期限与超时处置</b></a><br>左边是刚发出去的一个请求，它同时有两条路：上面那条是对方按时做完（完成），下面那条是等到期限（到期，橙色是到期的那一刻，框架在这里调处置回调）。两条路汇到右边的环，再过一道闸门，只放先到的那一个过去；后到的被挡住。</td>
<td width="50%" valign="top"><img src="S37-heartbeat-lease.svg" alt="S37 心跳与租约"><br><a href="../S37-heartbeat-lease.md"><b>S37 心跳与租约</b></a><br>上面一行是长期存在的一方（左边大点），每隔一阵报到一次（沿线的小实心点）。下面一行是框架的检查者（左边大点），按固定间隔巡视（竖着的短粗线）。最后一次该报到却漏掉了（橙色空环），巡视到这一站，虚线伸上去，把它摘下。</td>
</tr>
<tr>
<td width="50%" valign="top"><img src="S56-generation-fencing.svg" alt="S56 代次隔离"><br><a href="../S56-generation-fencing.md"><b>S56 代次隔离</b></a><br>上面是两个执行者：左边空心环是被换掉的旧的一方，右边实心点是新接手的。两人各往下面框里的同一个落账处发一条线，中间是一道闸（橙色短粗线）。小点的个数是号：旧的带一个，新的带两个，闸上记着两个。新的穿过闸落下去，旧的在闸前被挡住打叉。</td>
<td width="50%"></td>
</tr>
</table>

## [X17 缓存与失效](../X17-cache-and-invalidation.md)：留一份下次直接用；源头变了，这一份按规矩作废

<table>
<tr>
<td width="50%" valign="top"><img src="S38-fill-on-miss.svg" alt="S38 未命中填充"><br><a href="../S38-fill-on-miss.md"><b>S38 未命中填充</b></a><br>左边几个请求同时冲着同一个键来，全部先汇到中间这一个点（橙色）——没有人各自去取，只有它去问右边的数据源，去一次就回来；它再把结果原样发给每一个在等的请求（虚线）。</td>
<td width="50%" valign="top"><img src="S39-invalidate-on-change.svg" alt="S39 改时通知失效"><br><a href="../S39-invalidate-on-change.md"><b>S39 改时通知失效</b></a><br>左边的实心点是改动的人，短粗线是唯一的改动入口，橙色的点是源头被改的那一刻。右边三个空心环是事先登记过的副本，线是入口主动发出的通知；每个环里的叉号表示这一份已被作废（只作废，不当场重建，下次用到再填）。</td>
</tr>
<tr>
<td width="50%" valign="top"><img src="S40-validate-on-use.svg" alt="S40 用时校验"><br><a href="../S40-validate-on-use.md"><b>S40 用时校验</b></a><br>左边的大点是源头，它只有一个只增的号，变了就加一，不通知任何人。右边三个环是各处留着的副本，每个环里的小实心点是填充那一刻盖上的号。每次要用副本，就拿它的号去和源头现在的号比一下（指向源头的虚线）。号一样就直接用；橙色那一条是号对不上的那一次，打叉，这一份丢掉重取。</td>
<td width="50%"></td>
</tr>
</table>
