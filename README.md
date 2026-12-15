# x-shape：从 Linux 内核提炼架构形状

AI coding agent 写代码很快，没有架构约束时代码会很快失控。这个仓库从 Linux 7.0 源码里提炼「架构形状」，目标是三件事：

1. 大模型读业务文档就能判断该用哪个形状；
2. 形状确定后，代码放在哪、叫什么、怎么写，基本只有一种答案；
3. 形状连同它的检查办法一起，作为约束 coding agent 的 harness，让不同能力的模型产出相同的代码。

选内核做样本的原因：几千名贡献者、三千六百万行代码，但写一个驱动几乎没有结构上的自由度。core 掌握控制流和不变式，贡献者只填有类型的扩展点，偏离会被工具链拒绝。

## 形状是什么

一个形状，是把「框架」和「业务代码」分开的一种固定办法。它由三样东西组成，下面用「接入多个支付渠道」举例：

| | 意思 | 例子 |
|---|---|---|
| **框架** | 一段固定的流程，业务代码改不了 | 按渠道编码找到那一家的实现；先鉴权，再调用，最后统一记审计 |
| **扩展点** | 框架留给业务代码去填的地方。填什么类型、哪些必填、什么时候被调用，都由框架规定 | 每个渠道要实现的下单、查询、退款三个方法 |
| **检查** | 填错了，由谁在什么时候拦下来 | 少实现一个必填方法，启动时就报错，不用等到线上 |

每个形状的说明都按这三样来写。两点说明：

- 「扩展点」在早期文档里叫「槽位」，指的是同一个东西：内核里是结构体里一个个等着驱动去填的函数指针，Java 里是要实现的接口方法、要登记的回调、表里要加的一行。业界常见的叫法还有 SPI、回调、钩子。
- 「检查」在早期文档里叫「强制」。它单独成一节，是因为这个仓库的目的是约束 coding agent：一条规则只有机器能拦才靠得住。所以每条规则都标明由谁拦：**编译器**、**启动时校验**、**运行时检查**，还是**只能靠评审**。前三种可以做进框架和测试，最后一种只能写进给 agent 的提示里，并且要知道它不可靠。

## 14 个形

目录里一共 35 个形状：从内核提炼的 32 个（S01 到 S32），加上作者已有的 3 个（P01 到 P03）。其中很多回答的是同一个问题，只是做法略有不同，所以按「回答什么问题」收成 14 个形（X01 到 X14），原来的 35 个作为各个形下面的变体保留，编号不变。

用法：先在「回答的问题」一栏找到自己的问题，点进那个形的页面。页面里依次是：大白话的解释、生活和业务里的例子、在 Spring 这类软件里见过的对应物、用起来是什么样、几个变体怎么选、内核里的实例、一段最小示意代码。

<!-- gen:catalog:begin -->
**结构：代码怎么分块、怎么接进来**

| 形 | 回答的问题 | 你在哪儿见过 | 变体 |
|---|---|---|---|
| [**X01 插件**](shapes/X01-plugin.md)<br>一个接口，多家实现，按规则选一家 | 同一件事有多种做法或多个提供方，怎样接进来，每次用哪一个？ | 内核：VFS 的 `file_operations`、驱动的匹配表加 `probe`、TCP 拥塞控制算法<br>业界：Spring `WebMvcConfigurer`、MySQL 存储引擎接口、Spark 数据源 `format("…")`、Redis `maxmemory-policy` | [S01 接口表](shapes/S01-ops-table.md)<br>[S02 注册与匹配表](shapes/S02-registry-match-table.md)<br>[S03 可切换策略](shapes/S03-switchable-policy.md)<br>[S04 认领链](shapes/S04-claim-chain.md) |
| [**X02 自注册与装配**](shapes/X02-self-registration.md)<br>就地声明，集中收集，按序拉起 | 系统由许多部件组成：加一个部件要改几处？启动时谁先谁后？每个租户要不要各起一份？ | 内核：`module_init` 与各级 `*_initcall`、`-EPROBE_DEFER`、`pernet_operations`<br>业界：Spring `@Component` 扫描、Spring Boot 自动配置、Flask `@app.route()`、Celery `@app.task`、pytest 收集测试 | [S32 自注册](shapes/S32-self-registration.md)<br>[S14 依赖就绪与聚合装配](shapes/S14-deferred-readiness.md)<br>[S17 每租户实例](shapes/S17-per-tenant-instance.md) |
| [**X03 表驱动**](shapes/X03-table-driven.md)<br>一行一个业务元素，加需求就是加一行 | 有一批同类的业务元素（操作、字段、规则、特例），彼此只是参数不同，怎样做到加一个只加一行？ | 内核：DRM 的 ioctl 表、`fs_parameter_spec`、nf_tables 规则、USB 的 quirk 表<br>业界：Spring MVC 请求映射、Bean Validation 注解、Redis 命令表、Kafka `ConfigDef` | [S24 操作定义表](shapes/S24-operation-table.md)<br>[S28 声明式字段表](shapes/S28-declarative-field-table.md)<br>[S23 规则表](shapes/S23-rule-table.md)<br>[S05 例外表](shapes/S05-quirk-table.md)<br>[S30 单一事实源](shapes/S30-single-source.md) |
| [**X04 对接**](shapes/X04-integration.md)<br>各家不一样，先抹平再处理 | 外面有许多家（渠道、设备、客户端版本），格式、能力、版本各不相同，核心逻辑怎样只写一遍？ | 内核：`flow_rule`、网卡特性位 `NETIF_F_*`、`copy_struct_from_user`<br>业界：Spring 数据访问异常翻译、Kafka `ApiVersionsRequest`、Redis `HELLO 3`、Kafka Connect `Converter` | [S07 中立中间表示](shapes/S07-neutral-ir.md)<br>[S06 能力协商与回退](shapes/S06-capability-negotiation.md)<br>[S29 可扩展接口契约](shapes/S29-extensible-contract.md) |

**流程：一件事分几步、往哪儿走**

| 形 | 回答的问题 | 你在哪儿见过 | 变体 |
|---|---|---|---|
| [**X05 步骤链与撤销**](shapes/X05-steps-and-undo.md)<br>按固定顺序一步步做，失败按相反顺序退回 | 一件事要分好几步完成：步骤的顺序谁定？中途失败时已经做了的怎么办？ | 内核：CPU 热插拔的状态阶梯、`devm_*` 资源托管<br>业界：Koa、Express 中间件、Django `MIDDLEWARE`、Spring 容器的 `refresh()`、Django 迁移的正向与反向 | [P01 顺序步骤链](shapes/examples/P01-myluncher.md)<br>[S08 可逆步骤梯](shapes/S08-reversible-step-ladder.md)<br>[S09 作用域资源](shapes/S09-scoped-resource.md) |
| [**X06 先验后提交**](shapes/X06-prepare-then-commit.md)<br>先在一边准备好、全部检查通过，再一次性生效 | 一次改动涉及多处或多方，怎样保证要么全部生效，要么像没发生过？ | 内核：DRM 原子提交、`prepare_creds` 与 `commit_creds`、cgroup 的 `can_attach`<br>业界：MySQL `XA PREPARE`、`XA COMMIT`、Kafka 事务、Django `transaction.atomic()`、Redis RDB 先写临时文件再改名 | [S11 校验后原子提交](shapes/S11-validate-then-commit.md)<br>[S10 三段式协商](shapes/S10-three-phase-negotiation.md) |
| [**X07 重试与升级**](shapes/X07-retry-and-escalate.md)<br>失败或冲突之后，由框架决定再试几次、换什么手段 | 操作可能失败，也可能和别人撞车：谁来决定再试、试几次、不行了怎么办？ | 内核：内存分配慢路径、SCSI 错误恢复、`read_seqretry`<br>业界：Spring Retry、JPA `@Version` 乐观锁、Redis `WATCH`、`MULTI`、`EXEC`、MySQL 死锁后重试 | [S13 乐观重试环](shapes/S13-optimistic-retry.md)<br>[S12 升级阶梯](shapes/S12-escalation-ladder.md) |
| [**X08 状态机**](shapes/X08-state-machine.md)<br>对象在有限个状态之间按规定的路线流转 | 一个业务对象有明确的几个状态：什么状态下允许什么操作？谁能把它推到下一个状态？ | 内核：TCP 连接状态、USB Type-C 的 TCPM、SCSI 设备状态<br>业界：Spring Statemachine、`KafkaStreams.State`、Promise 的三种状态、XState | [P02 状态机](shapes/examples/P02-statemachine.md) |
| [**X09 数据流图**](shapes/X09-dataflow-graph.md)<br>数据一批批流过由节点连成的图 | 大量数据要依次经过清洗、关联、汇总等环节，怎样把流程图直接变成代码，并让缓冲、并行、背压由框架负责？ | 内核：媒体控制器的实体与链路、音频 DAPM 路径图、`iomap_iter`<br>业界：Reactor `Flux`、Kafka Streams `Topology`、Node.js Stream 的 `pipe()`、Spark 的 DAG | [P03 数据流图](shapes/examples/P03-pipeliner.md) |

**时序：什么时候可见、什么时候做完**

| 形 | 回答的问题 | 你在哪儿见过 | 变体 |
|---|---|---|---|
| [**X10 发布与下线**](shapes/X10-publish-and-retire.md)<br>建好了才露面；下线先摘牌、等用完、再拆 | 一个正在被别人使用的东西（服务、配置、对象、连接），怎样安全地上线、变更、下线，不让使用者撞上半成品或者踩空？ | 内核：`device_add` 与 `release`、`fd_install`、块设备队列冻结<br>业界：Spring `@PostConstruct`、`@PreDestroy`、Spring Boot 优雅停机、就绪状态 `ReadinessState`、Node.js `server.close()` | [S15 两段式生命周期](shapes/S15-two-phase-lifecycle.md)<br>[S16 关闸排空](shapes/S16-gate-and-drain.md) |
| [**X11 异步与延后**](shapes/X11-async-and-deferred.md)<br>现在不做完，记下来，由固定的地方在固定的时机做 | 有些事不能或不该当场做完（要等别人、要等事务提交、要攒一批）：怎样保证它最终恰好被做一次，结果有人收？ | 内核：`bio` 与 URB 的完成回调、`task_work_add`、NAPI 收包<br>业界：Spring `@TransactionalEventListener`、Kafka `Producer.send(record, callback)`、Node.js `process.nextTick()`、Django `transaction.on_commit()` | [S18 请求对象与完成回调](shapes/S18-request-completion.md)<br>[S19 边界兑现](shapes/S19-settle-at-boundary.md)<br>[S21 事件位与单消费者](shapes/S21-event-bits-single-consumer.md) |

**横切：贯穿所有流程的检查与限制**

| 形 | 回答的问题 | 你在哪儿见过 | 变体 |
|---|---|---|---|
| [**X12 钩子**](shapes/X12-hooks.md)<br>主流程在固定的点上调用别人登记的回调：通知，或者拦截 | 主流程走到某些关键点时，别的模块要知情、要插手、甚至要否决：怎样让它们接进来而不改主流程？ | 内核：通知链、LSM 安全钩子、netfilter 钩子<br>业界：Spring `@EventListener`、Spring MVC `HandlerInterceptor`、Spring Security 过滤器链、Express 中间件的 `next()` | [S20 事件通知链](shapes/S20-notifier-chain.md)<br>[S22 钩子点与裁决栈](shapes/S22-hook-verdict-stack.md) |
| [**X13 限额与流控**](shapes/X13-limits-and-backpressure.md)<br>资源有限时，谁能用多少、快满了怎么办 | 资源（钱、库存、并发、内存、队列）有限：怎样分给各层各方？怎样记账？快到头时怎样让上游慢下来？ | 内核：内存 cgroup 的 `page_counter`、发送队列的停与醒、PM QoS<br>业界：Node.js `write()` 返回 false 与 `drain`、Reactor `limitRate(highTide, lowTide)`、InnoDB 脏页水位、Elasticsearch 分级熔断器 | [S26 层级配额记账](shapes/S26-hierarchical-charge.md)<br>[S27 双水位背压](shapes/S27-watermark-backpressure.md)<br>[S25 约束聚合](shapes/S25-constraint-aggregation.md) |
| [**X14 上下文契约**](shapes/X14-context-contract.md)<br>把「什么场合能调我」写成声明，让工具检查 | 一段代码只能在特定前提下调用（在事务里、持有某把锁、在特定线程上、已登录、有租户上下文）：怎样不靠口口相传？ | 内核：`might_sleep()`、`lockdep_assert_held()`、`__guarded_by`<br>业界：Spring `Propagation.MANDATORY`、Reactor 的 `block()` 检查、React Hooks 规则、Django `SynchronousOnlyOperation` | [S31 上下文契约](shapes/S31-context-contract.md) |
<!-- gen:catalog:end -->

容易混的形怎么区分、一份业务文档怎么一步步选到变体，见 [shapes/README.md](shapes/README.md) 的「选型」一节。

## 和业界的对照

这些形不是内核独有的。[shapes/compare/](shapes/compare/README.md) 把 14 个形放到常用的业务支撑软件和 23 个设计模式里逐条去对：

- **九类软件**：[Spring](shapes/compare/spring.md)、[Spring Boot](shapes/compare/spring-boot.md)、[Redis](shapes/compare/redis.md)、[Kafka](shapes/compare/kafka.md)、[MySQL](shapes/compare/mysql.md)、[Node.js 生态](shapes/compare/nodejs.md)、[Python 生态](shapes/compare/python.md)、[Spark](shapes/compare/spark.md)、[Elasticsearch](shapes/compare/elasticsearch.md)。一共 389 处对应物，每一处都对照官方文档或官方源码核对过并附了链接；只对上一部分的标了「部分对应」，核对不出来的已经删掉。14 个形在这九类软件里都能找到对应物，总览矩阵见 [shapes/compare/README.md](shapes/compare/README.md)。
- **23 个设计模式**：7 个能直接对上（适配器、责任链、命令、解释器、观察者、状态、策略），10 个只对上形的一部分，3 个内核里有这种写法但这里没有单独立形（装饰器、迭代器、访问者），3 个对应很弱（单例、享元、备忘录）。反过来，X07 重试与升级、X09 数据流图、X14 上下文契约在 23 个模式里完全找不到：模式讲的是一个进程里对象怎么摆放，这几个形讲的是失败、并发和资源有限。逐个对照见 [shapes/compare/design-patterns.md](shapes/compare/design-patterns.md)。
- **这些做法是不是都出自 Linux**：对应关系是真的，C 语言写的面向对象（`file_operations`）、状态机、责任链（netfilter 的钩子链和 Spring Security 的过滤器链结构相同）在内核里都有。但「出自」要分三种情况：业界软件直接建在内核机制上（`epoll`、`sendfile`、cgroup）；两边有共同的、比 Linux 更早的祖先（Unix 的设备开关表、TCP 的状态图）；两边各自独立长成了同一个样子。Linux 是最好的标本，多数情况下不是源头，也有做法是它从外面学来的（RCU、BPF）。MySQL 是一个完整的例子：它的三层结构和内核的「系统调用、VFS、文件系统」是同一个分法；它绕开内核的页缓存自己管内存，结果长出了和内核同样的几样东西（两段 LRU、后台刷脏线程加前台兜底、两条水位线、引用计数）。出处和年代见 [shapes/compare/linux-and-industry.md](shapes/compare/linux-and-industry.md)。

## 形状图

每个变体一张点线图，画的是它的结构，按形分组。点图或名字进详细页：从内核提炼的变体进规格卡，作者已有的三个进源码走读。带读图说明的大图见 [shapes/figures/README.md](shapes/figures/README.md)。

<!-- gallery:begin -->

**[X01 插件](shapes/X01-plugin.md)**：一个接口，多家实现，按规则选一家

<table>
<tr>
<td width="25%" align="center" valign="top"><a href="shapes/S01-ops-table.md"><img src="shapes/figures/S01-ops-table.svg" alt="S01 接口表" width="200"></a><br><a href="shapes/S01-ops-table.md">S01 接口表</a></td>
<td width="25%" align="center" valign="top"><a href="shapes/S02-registry-match-table.md"><img src="shapes/figures/S02-registry-match-table.svg" alt="S02 注册与匹配表" width="200"></a><br><a href="shapes/S02-registry-match-table.md">S02 注册与匹配表</a></td>
<td width="25%" align="center" valign="top"><a href="shapes/S03-switchable-policy.md"><img src="shapes/figures/S03-switchable-policy.svg" alt="S03 可切换策略" width="200"></a><br><a href="shapes/S03-switchable-policy.md">S03 可切换策略</a></td>
<td width="25%" align="center" valign="top"><a href="shapes/S04-claim-chain.md"><img src="shapes/figures/S04-claim-chain.svg" alt="S04 认领链" width="200"></a><br><a href="shapes/S04-claim-chain.md">S04 认领链</a></td>
</tr>
</table>

**[X02 自注册与装配](shapes/X02-self-registration.md)**：就地声明，集中收集，按序拉起

<table>
<tr>
<td width="25%" align="center" valign="top"><a href="shapes/S32-self-registration.md"><img src="shapes/figures/S32-self-registration.svg" alt="S32 自注册" width="200"></a><br><a href="shapes/S32-self-registration.md">S32 自注册</a></td>
<td width="25%" align="center" valign="top"><a href="shapes/S14-deferred-readiness.md"><img src="shapes/figures/S14-deferred-readiness.svg" alt="S14 依赖就绪与聚合装配" width="200"></a><br><a href="shapes/S14-deferred-readiness.md">S14 依赖就绪与聚合装配</a></td>
<td width="25%" align="center" valign="top"><a href="shapes/S17-per-tenant-instance.md"><img src="shapes/figures/S17-per-tenant-instance.svg" alt="S17 每租户实例" width="200"></a><br><a href="shapes/S17-per-tenant-instance.md">S17 每租户实例</a></td>
<td width="25%"></td>
</tr>
</table>

**[X03 表驱动](shapes/X03-table-driven.md)**：一行一个业务元素，加需求就是加一行

<table>
<tr>
<td width="25%" align="center" valign="top"><a href="shapes/S24-operation-table.md"><img src="shapes/figures/S24-operation-table.svg" alt="S24 操作定义表" width="200"></a><br><a href="shapes/S24-operation-table.md">S24 操作定义表</a></td>
<td width="25%" align="center" valign="top"><a href="shapes/S28-declarative-field-table.md"><img src="shapes/figures/S28-declarative-field-table.svg" alt="S28 声明式字段表" width="200"></a><br><a href="shapes/S28-declarative-field-table.md">S28 声明式字段表</a></td>
<td width="25%" align="center" valign="top"><a href="shapes/S23-rule-table.md"><img src="shapes/figures/S23-rule-table.svg" alt="S23 规则表" width="200"></a><br><a href="shapes/S23-rule-table.md">S23 规则表</a></td>
<td width="25%" align="center" valign="top"><a href="shapes/S05-quirk-table.md"><img src="shapes/figures/S05-quirk-table.svg" alt="S05 例外表" width="200"></a><br><a href="shapes/S05-quirk-table.md">S05 例外表</a></td>
</tr>
<tr>
<td width="25%" align="center" valign="top"><a href="shapes/S30-single-source.md"><img src="shapes/figures/S30-single-source.svg" alt="S30 单一事实源" width="200"></a><br><a href="shapes/S30-single-source.md">S30 单一事实源</a></td>
<td width="25%"></td>
<td width="25%"></td>
<td width="25%"></td>
</tr>
</table>

**[X04 对接](shapes/X04-integration.md)**：各家不一样，先抹平再处理

<table>
<tr>
<td width="25%" align="center" valign="top"><a href="shapes/S07-neutral-ir.md"><img src="shapes/figures/S07-neutral-ir.svg" alt="S07 中立中间表示" width="200"></a><br><a href="shapes/S07-neutral-ir.md">S07 中立中间表示</a></td>
<td width="25%" align="center" valign="top"><a href="shapes/S06-capability-negotiation.md"><img src="shapes/figures/S06-capability-negotiation.svg" alt="S06 能力协商与回退" width="200"></a><br><a href="shapes/S06-capability-negotiation.md">S06 能力协商与回退</a></td>
<td width="25%" align="center" valign="top"><a href="shapes/S29-extensible-contract.md"><img src="shapes/figures/S29-extensible-contract.svg" alt="S29 可扩展接口契约" width="200"></a><br><a href="shapes/S29-extensible-contract.md">S29 可扩展接口契约</a></td>
<td width="25%"></td>
</tr>
</table>

**[X05 步骤链与撤销](shapes/X05-steps-and-undo.md)**：按固定顺序一步步做，失败按相反顺序退回

<table>
<tr>
<td width="25%" align="center" valign="top"><a href="shapes/examples/P01-myluncher.md"><img src="shapes/figures/P01-myluncher.svg" alt="P01 MyLuncher 顺序步骤链" width="200"></a><br><a href="shapes/examples/P01-myluncher.md">P01 MyLuncher 顺序步骤链</a></td>
<td width="25%" align="center" valign="top"><a href="shapes/S08-reversible-step-ladder.md"><img src="shapes/figures/S08-reversible-step-ladder.svg" alt="S08 可逆步骤梯" width="200"></a><br><a href="shapes/S08-reversible-step-ladder.md">S08 可逆步骤梯</a></td>
<td width="25%" align="center" valign="top"><a href="shapes/S09-scoped-resource.md"><img src="shapes/figures/S09-scoped-resource.svg" alt="S09 作用域资源" width="200"></a><br><a href="shapes/S09-scoped-resource.md">S09 作用域资源</a></td>
<td width="25%"></td>
</tr>
</table>

**[X06 先验后提交](shapes/X06-prepare-then-commit.md)**：先在一边准备好、全部检查通过，再一次性生效

<table>
<tr>
<td width="25%" align="center" valign="top"><a href="shapes/S11-validate-then-commit.md"><img src="shapes/figures/S11-validate-then-commit.svg" alt="S11 校验后原子提交" width="200"></a><br><a href="shapes/S11-validate-then-commit.md">S11 校验后原子提交</a></td>
<td width="25%" align="center" valign="top"><a href="shapes/S10-three-phase-negotiation.md"><img src="shapes/figures/S10-three-phase-negotiation.svg" alt="S10 三段式协商" width="200"></a><br><a href="shapes/S10-three-phase-negotiation.md">S10 三段式协商</a></td>
<td width="25%"></td>
<td width="25%"></td>
</tr>
</table>

**[X07 重试与升级](shapes/X07-retry-and-escalate.md)**：失败或冲突之后，由框架决定再试几次、换什么手段

<table>
<tr>
<td width="25%" align="center" valign="top"><a href="shapes/S13-optimistic-retry.md"><img src="shapes/figures/S13-optimistic-retry.svg" alt="S13 乐观重试环" width="200"></a><br><a href="shapes/S13-optimistic-retry.md">S13 乐观重试环</a></td>
<td width="25%" align="center" valign="top"><a href="shapes/S12-escalation-ladder.md"><img src="shapes/figures/S12-escalation-ladder.svg" alt="S12 升级阶梯" width="200"></a><br><a href="shapes/S12-escalation-ladder.md">S12 升级阶梯</a></td>
<td width="25%"></td>
<td width="25%"></td>
</tr>
</table>

**[X08 状态机](shapes/X08-state-machine.md)**：对象在有限个状态之间按规定的路线流转

<table>
<tr>
<td width="25%" align="center" valign="top"><a href="shapes/examples/P02-statemachine.md"><img src="shapes/figures/P02-statemachine.svg" alt="P02 statemachine 审批流状态机" width="200"></a><br><a href="shapes/examples/P02-statemachine.md">P02 statemachine 审批流状态机</a></td>
<td width="25%"></td>
<td width="25%"></td>
<td width="25%"></td>
</tr>
</table>

**[X09 数据流图](shapes/X09-dataflow-graph.md)**：数据一批批流过由节点连成的图

<table>
<tr>
<td width="25%" align="center" valign="top"><a href="shapes/examples/P03-pipeliner.md"><img src="shapes/figures/P03-pipeliner.svg" alt="P03 pipeliner 流式数据流图" width="200"></a><br><a href="shapes/examples/P03-pipeliner.md">P03 pipeliner 流式数据流图</a></td>
<td width="25%"></td>
<td width="25%"></td>
<td width="25%"></td>
</tr>
</table>

**[X10 发布与下线](shapes/X10-publish-and-retire.md)**：建好了才露面；下线先摘牌、等用完、再拆

<table>
<tr>
<td width="25%" align="center" valign="top"><a href="shapes/S15-two-phase-lifecycle.md"><img src="shapes/figures/S15-two-phase-lifecycle.svg" alt="S15 两段式生命周期" width="200"></a><br><a href="shapes/S15-two-phase-lifecycle.md">S15 两段式生命周期</a></td>
<td width="25%" align="center" valign="top"><a href="shapes/S16-gate-and-drain.md"><img src="shapes/figures/S16-gate-and-drain.svg" alt="S16 关闸排空" width="200"></a><br><a href="shapes/S16-gate-and-drain.md">S16 关闸排空</a></td>
<td width="25%"></td>
<td width="25%"></td>
</tr>
</table>

**[X11 异步与延后](shapes/X11-async-and-deferred.md)**：现在不做完，记下来，由固定的地方在固定的时机做

<table>
<tr>
<td width="25%" align="center" valign="top"><a href="shapes/S18-request-completion.md"><img src="shapes/figures/S18-request-completion.svg" alt="S18 请求对象与完成回调" width="200"></a><br><a href="shapes/S18-request-completion.md">S18 请求对象与完成回调</a></td>
<td width="25%" align="center" valign="top"><a href="shapes/S19-settle-at-boundary.md"><img src="shapes/figures/S19-settle-at-boundary.svg" alt="S19 边界兑现" width="200"></a><br><a href="shapes/S19-settle-at-boundary.md">S19 边界兑现</a></td>
<td width="25%" align="center" valign="top"><a href="shapes/S21-event-bits-single-consumer.md"><img src="shapes/figures/S21-event-bits-single-consumer.svg" alt="S21 事件位与单消费者" width="200"></a><br><a href="shapes/S21-event-bits-single-consumer.md">S21 事件位与单消费者</a></td>
<td width="25%"></td>
</tr>
</table>

**[X12 钩子](shapes/X12-hooks.md)**：主流程在固定的点上调用别人登记的回调：通知，或者拦截

<table>
<tr>
<td width="25%" align="center" valign="top"><a href="shapes/S20-notifier-chain.md"><img src="shapes/figures/S20-notifier-chain.svg" alt="S20 事件通知链" width="200"></a><br><a href="shapes/S20-notifier-chain.md">S20 事件通知链</a></td>
<td width="25%" align="center" valign="top"><a href="shapes/S22-hook-verdict-stack.md"><img src="shapes/figures/S22-hook-verdict-stack.svg" alt="S22 钩子点与裁决栈" width="200"></a><br><a href="shapes/S22-hook-verdict-stack.md">S22 钩子点与裁决栈</a></td>
<td width="25%"></td>
<td width="25%"></td>
</tr>
</table>

**[X13 限额与流控](shapes/X13-limits-and-backpressure.md)**：资源有限时，谁能用多少、快满了怎么办

<table>
<tr>
<td width="25%" align="center" valign="top"><a href="shapes/S26-hierarchical-charge.md"><img src="shapes/figures/S26-hierarchical-charge.svg" alt="S26 层级配额记账" width="200"></a><br><a href="shapes/S26-hierarchical-charge.md">S26 层级配额记账</a></td>
<td width="25%" align="center" valign="top"><a href="shapes/S27-watermark-backpressure.md"><img src="shapes/figures/S27-watermark-backpressure.svg" alt="S27 双水位背压" width="200"></a><br><a href="shapes/S27-watermark-backpressure.md">S27 双水位背压</a></td>
<td width="25%" align="center" valign="top"><a href="shapes/S25-constraint-aggregation.md"><img src="shapes/figures/S25-constraint-aggregation.svg" alt="S25 约束聚合" width="200"></a><br><a href="shapes/S25-constraint-aggregation.md">S25 约束聚合</a></td>
<td width="25%"></td>
</tr>
</table>

**[X14 上下文契约](shapes/X14-context-contract.md)**：把「什么场合能调我」写成声明，让工具检查

<table>
<tr>
<td width="25%" align="center" valign="top"><a href="shapes/S31-context-contract.md"><img src="shapes/figures/S31-context-contract.svg" alt="S31 上下文契约" width="200"></a><br><a href="shapes/S31-context-contract.md">S31 上下文契约</a></td>
<td width="25%"></td>
<td width="25%"></td>
<td width="25%"></td>
</tr>
</table>

<!-- gallery:end -->

## 怎么用

1. **选形**。拿到业务文档，对着上面的总表找「回答的问题」，或者按 [shapes/README.md](shapes/README.md) 的「选型」一节走三步。一份文档通常同时用到好几个形。
2. **选变体**。进形的页面，看「变体：怎么选」。每个形先问一个问题，答案决定用哪个变体。
3. **看真实代码**。读 [shapes/examples/](shapes/examples/README.md) 下同名的源码走读：框架固定了什么流程、一个真实的实现者只写了哪些代码、写错了谁来拦。代码逐字摘自 Linux 7.0。
4. **约束 agent**。把变体规格卡的第 7 节（选型判据、硬规则、验收办法）放进 agent 的上下文。硬规则每条都写成了能检查的形式。
5. **做成框架**。规格卡第 5 节列出了哪些规则可以在定义对象 `build()` 时检查。规则尽量放在靠前的层：类型、构建期、启动时校验，其次才是运行期断言、测试和评审。分层办法见 `shapes/enforcement.md` 第 8、9 章。

## 作者已有的三个形状在哪儿

MyLuncher、statemachine、pipeliner 是这个项目的起点，现在是目录里的三个变体：

| 仓库 | 变体 | 属于 |
|---|---|---|
| MyLuncher（顺序步骤链） | P01 | [X05 步骤链与撤销](shapes/X05-steps-and-undo.md)，同一个形下还有带撤销的 S08、S09 |
| statemachine（审批流状态机） | P02 | [X08 状态机](shapes/X08-state-machine.md) |
| pipeliner（流式数据流） | P03 | [X09 数据流图](shapes/X09-dataflow-graph.md) |

另外，MyLuncher 里的 `@SortOrder` 加 `ProcessorCollector` 已经是 X02 自注册的一个实现，见 [S32 规格卡](shapes/S32-self-registration.md) 第 6 节。

这三个仓库没有覆盖的七项空白，由下面这些形来填：

| 空白 | 形（变体） |
|---|---|
| 补偿回滚 | X05（S08、S09）、X06（S10、S11） |
| 规则表 | X03（S23） |
| 按 key 选实现 | X01（S01、S02、S03）、X03（S24） |
| 权限钩子 | X12（S22、S20）、X13（S25）、X14（S31） |
| 生命周期 | X10（S15、S16）、X02（S14、S17）、X05（S09） |
| 配额背压 | X13（S26、S27）、X10（S16） |
| 版本演进 | X04（S29、S06）、X03（S28） |

## 建议的落地顺序

这是本项目的判断，依据是业务文档里出现的频率、不约束时代码发散的程度、能不能机器检查、离已有三个仓库有多近。

1. **X05 的 S08 可逆步骤梯**。给 MyLuncher 的每一步加「撤销」，失败时由引擎逆序补偿。离已有代码最近。
2. **X02 的 S32 自注册**。把 MyLuncher 里已有的收集器独立出来，补上启动时校验（重名、级别非法、失败要报告）。其它形里凡是要「登记」的地方都可以建在它上面。
3. **X03 表驱动**（S24、S28、S23、S05，加 S30）。它们都是「一个业务元素一行」，新需求的改动就是加一行，结构能机器检查，最接近「每行代码只有一种写法」。
4. **X01 加 X04 的 S06**（渠道接入），**X12 的 S22**（风控与合规检查点），**X13 的 S26**（分级额度）。
5. 其余按业务需要取用。

## 仓库里有什么

| 路径 | 内容 |
|---|---|
| `shapes/README.md` | 形状目录：14 个形的总表、三个词的解释、从业务文档选型的三步法、旧编号的去向、规格卡模板、核对状态 |
| `shapes/Xnn-*.md` | 14 个形各一页：是什么、生活和业务里的例子、业界软件里的对应物、怎么选变体、内核实例、对应的设计模式、最小示意 |
| `shapes/Snn-*.md` | 32 张变体规格卡：固定的流程、扩展点、唯一写法规则（每条写明谁来检查）、内核实例、迁移到业务系统的草图、给 coding agent 的约束 |
| `shapes/examples/` | 每个变体一页源码走读。32 页的代码逐字摘自 Linux 7.0，3 页摘自三个已有仓库自带的例子 |
| `shapes/compare/` | 和九类业界软件、23 个设计模式的对照，以及「这些做法是不是出自 Linux」 |
| `shapes/figures/` | 每个变体一张点线图（SVG）和总览页；`src/` 下是画图用的规格文件 |
| `shapes/catalog.json` | 形状目录的唯一清单：14 个形、35 个变体各自的一句话、例子、对应的设计模式。上面几类页面里的总表和说明都从它生成 |
| `shapes/existing-shapes-in-kernel.md` | 责任链、状态机、数据流图在内核里的对应物，以及可以借鉴的做法 |
| `shapes/enforcement.md` | 内核靠哪七层检查让几千人把形状写成同一个样子，以及它怎样映射成 harness 的分层（第 8 章是本项目的提议） |
| `shapes/candidates.md` | 26 个二级候选：有苗头，但证据或可迁移性还不够 |
| `survey/` | 21 个分区的勘探笔记、三个已有仓库的分析（z00）、两个内核版本的趋势统计（z19）。笔记是线索，不是证据；它们写得早，用的还是「骨架、槽位、强制」这套词，分别对应现在的「框架的固定流程、扩展点、检查」 |
| `tools/build_shapes.py` | 把 `shapes/catalog.json` 和对照表展开到各个页面（形的页面、总表、卡头、走读页的开头） |
| `tools/cite_check.py` | 把文档里的每个 `路径:行号` 对到源码上的只读脚本 |
| `tools/excerpt_check.py` | 核对走读页里的每个代码块是不是所标源码位置的逐字摘录 |
| `tools/link_examples.py` | 生成走读页索引，并在每张规格卡第 4 节插入指向走读页的链接 |
| `tools/draw_figures.py` | 从 `shapes/figures/src/` 的规格文件生成形状图、总览页，并把图插进规格卡 |

## 证据与核对

- **内核一侧**。规格卡、形的页面、走读页、对照页里的每个 `路径:行号` 都由 `tools/cite_check.py` 对到 Linux 7.0 源码上（文件存在、行号在范围内、所引行不是空行、行上能看到点名的标识符）；走读页的 384 个代码块由 `tools/excerpt_check.py` 逐行核对是原文摘录。脚本核对的是位置和摘录，解释性的文字没有逐句复核。详见 [shapes/README.md](shapes/README.md) 的「核对状态」。
- **业界一侧**。对照表里的每一行都由一个 agent 对照官方文档或官方源码核对并附链接，没有再做第二遍独立复核；一部分链接指向主干分支，以后可能变化。
- **没有核实的**。Java 示意代码没有编译过。标「迁移新增」的规则是本项目的提议，内核里没有对应物。标「笔记计数」的数字没有重跑。各卡第 8 节列着各自的遗留问题。

## 环境约定

文档里的路径假定下面几个目录与本仓库同级：

| 目录 | 用途 |
|---|---|
| `../linux-7.0` | Linux 7.0 源码（kernel.org 的发布包）。只读：不修改、不构建、不执行其中的脚本 |
| `../linux-5.11.4` | 只用于 `survey/z19-stats.md` 的趋势对比 |
| `../MyLuncher`、`../statemachine`、`../pipeliner` | 三个已有形状的仓库，只读 |

改了 `shapes/catalog.json` 或对照表之后重新生成各页：

```
python3 -I tools/build_shapes.py
```

核对引用和代码摘录：

```
python3 -I tools/cite_check.py --summary ../linux-7.0 shapes/[SX]*.md shapes/compare/*.md
python3 -I tools/excerpt_check.py --summary ../linux-7.0 shapes/examples/[SP]*.md
python3 -I tools/cite_check.py --summary ../linux-7.0 shapes/examples/[SP]*.md
```

在不区分大小写的文件系统上解压内核源码，会有 13 对只差大小写的文件互相覆盖（netfilter 的 `xt_*`、`ipt_*`、`ip6t_*` 头文件和源文件，以及一个 litmus 测试），每对只留下一个。本仓库的引用没有落在这些文件上。
