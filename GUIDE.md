# x-shape 说明：构形是什么、怎么用

[← 回到首页的 17 个构形](README.md)

AI coding agent 写代码很快，没有架构约束时代码会很快失控。这个仓库从 Linux 7.0 源码里提炼「构形」，也就是架构里反复出现的固定结构，目标是三件事：

1. 大模型读业务文档就能判断该用哪个构形；
2. 构形确定后，代码放在哪、叫什么、怎么写，基本只有一种答案；
3. 构形连同它的检查办法一起，作为约束 coding agent 的 harness，让不同能力的模型产出相同的代码。

选内核做样本的原因：几千名贡献者、三千六百万行代码，但写一个驱动几乎没有结构上的自由度。core 掌握控制流和不变式，贡献者只填有类型的扩展点，偏离会被工具链拒绝。

## 构形是什么

一个构形，是把「框架」和「业务代码」分开的一种固定办法。它由三样东西组成，下面用「接入多个支付渠道」举例：

| | 意思 | 例子 |
|---|---|---|
| **框架** | 一段固定的流程，业务代码改不了 | 按渠道编码找到那一家的实现；先鉴权，再调用，最后统一记审计 |
| **扩展点** | 框架留给业务代码去填的地方。填什么类型、哪些必填、什么时候被调用，都由框架规定 | 每个渠道要实现的下单、查询、退款三个方法 |
| **检查** | 填错了，由谁在什么时候拦下来 | 少实现一个必填方法，启动时就报错，不用等到线上 |

每个构形的说明都按这三样来写。三点说明：

- 「构形」在早期文档里叫「形」或「形状」，指的是同一个东西。
- 「扩展点」在早期文档里叫「槽位」，指的是同一个东西：内核里是结构体里一个个等着驱动去填的函数指针，Java 里是要实现的接口方法、要登记的回调、表里要加的一行。业界常见的叫法还有 SPI、回调、钩子。
- 「检查」在早期文档里叫「强制」。它单独成一节，是因为这个仓库的目的是约束 coding agent：一条规则只有机器能拦才靠得住。所以每条规则都标明由谁拦：**编译器**、**启动时校验**、**运行时检查**，还是**只能靠评审**。前三种可以做进框架和测试，最后一种只能写进给 agent 的提示里，并且要知道它不可靠。

## 构形和技术无关

构形是设计思想，不是某一份代码。它说的是三件事：框架按什么固定流程走、业务填什么、填错了谁拦。这三件事用 Java 说得清，用 Python、Go 也说得清。订单系统如果用 Python 写，这 17 个构形同样拿来参考。

仓库里出现的代码都只是例子：

| 代码 | 它是什么 |
|---|---|
| Linux 内核的 C 代码 | 构形被发现的地方，用来证明这个结构真的有人这样写、真的管用 |
| MyLuncher、statemachine、pipeliner | 三个构形在 Java 里各自的一份落地。它们用的 Java 版本不一样、有没有用 Spring 也不一样，都不影响它们是哪个构形 |
| 规格卡第 5 节的 Java 草图 | 示意，帮助理解扩展点长什么样 |
| [formal/](formal/README.md) 下的 `.qnt` 文件 | 不依赖任何编程语言的写法，机器可以检查 |

用的时候守四条：

1. **先定构形，再定技术。** 选型看的是业务文档里出现了什么，不看手头有哪个库。构形定了之后，再决定用什么语言、什么框架、什么存储去落地。
2. **判断「用没用上」，看设计，不看引用了哪个库。** 对着规格卡逐项看：流程是不是由框架掌握；业务是不是只填了规定的扩展点；每条规则是不是都有东西在拦。三样都对，自己手写的也算用上了。三样不对，引用了现成的库也不算。
3. **卡上没说死的事，落地时要逐项定下来并写下来。** 最常见的四项：状态放在内存还是落盘；进程中途没了，回来怎么办；和数据库事务是什么关系；多个实例同时跑怎么办。这些决定会反过来给扩展点增加要求。每个构形要定哪几项、每种选择有什么后果，[formal/](formal/README.md) 里逐个列了出来，结论是检查器穷举得出的。
4. **现成的库合用就用，不合用就照着规则自己写。** 一份库只是某种语言、某些落地决定下的一个结果。业务的落地决定和它不同时（比如库把状态放内存，业务必须落库），不要硬套，也不要因此放弃这个构形。

第 2 条是从一次试做里得来的教训。用聚合支付平台做试验时，先照规格卡写了一套 Java 库，再用「业务代码有没有引用这套库」去数构形用上了几个，数出来 39 个机制里有 10 个没用上。逐个看下去：4 个是业务代码照着同样的规则自己写了一遍，原因是库把状态放在内存里，而业务必须落库；5 个是选型时选错了构形；真正缺东西的只有 1 个。数法错了，把「某一份代码有没有被复用」当成了「构形有没有起作用」。

## 17 个构形

目录里一共 60 种具体做法：有规格卡的 57 种（S01 到 S57），加上作者已有的 3 种（P01 到 P03）。其中很多回答的是同一个问题，只是做法略有不同，所以按「回答什么问题」收成 17 个构形（X01 到 X17），60 种具体做法作为各个构形下面的变体保留，编号不变。

其中 X15 恢复与对账、X16 期限与心跳、X17 缓存与失效这三个构形，以及 S33 到 S41 九个变体，是 2026-12-16 补的：先拿 PostgreSQL 和 Kubernetes 的源码检验原来的 14 个构形（见下面「证据与核对」里的覆盖分析），找出接不住的几类，再回内核核对证据，够条件的才补进来。S42 一次性凭据（X08 下）和 S43 先缺省后定制（X12 下）是 2026-12-25 补的：对照 Spring Security、Spring Boot 的源码时反复出现、原有变体接不住，回内核核对证据后补进来，经过见 [shapes/README.md](shapes/README.md) 的「2026-12-25 增补了什么」。同一天 Spring Cloud 也对照完，又补了 8 个：X07 下的 S44 退避重试、S45 熔断与回退、S46 死信转存，X13 下的 S47 按键限速、S48 并发名额、S49 硬上限、S51 按权重分配，X03 下的 S50 分层取值；经过见同一页的「2026-12-25 第二次增补了什么」。

用法：先在「回答的问题」一栏找到自己的问题，点进那个构形的页面。页面里依次是：大白话的解释、生活和业务里的例子、来历（从什么系统里总结出来的）、使用场景、在 Spring 这类软件里见过的对应物、用起来是什么样、几个变体怎么选、内核里的实例、一段最小示意代码。

<!-- gen:catalog:begin -->
**结构：代码怎么分块、怎么接进来**

| 构形 | 回答的问题 | 你在哪儿见过 | 变体 |
|---|---|---|---|
| [**X01 插件**](shapes/X01-plugin.md)<br>一个接口，多家实现，按规则选一家 | 同一件事有多种做法或多个提供方，怎样接进来，每次用哪一个？ | 内核：VFS 的 `file_operations`、驱动的匹配表加 `probe`、TCP 拥塞控制算法<br>业界：Spring `WebMvcConfigurer`、MySQL 存储引擎接口、Spark 数据源 `format("…")`、Redis `maxmemory-policy` | [S01 接口表](shapes/S01-ops-table.md)<br>[S02 注册与匹配表](shapes/S02-registry-match-table.md)<br>[S03 可切换策略](shapes/S03-switchable-policy.md)<br>[S04 认领链](shapes/S04-claim-chain.md) |
| [**X02 自注册与装配**](shapes/X02-self-registration.md)<br>就地声明，集中收集，按序拉起 | 系统由许多部件组成：加一个部件要改几处？启动时谁先谁后？每个租户要不要各起一份？ | 内核：`module_init` 与各级 `*_initcall`、`-EPROBE_DEFER`、`pernet_operations`<br>业界：Spring `@Component` 扫描、Spring Boot 自动配置、Flask `@app.route()`、Celery `@app.task`、pytest 收集测试 | [S32 自注册](shapes/S32-self-registration.md)<br>[S14 依赖就绪与聚合装配](shapes/S14-deferred-readiness.md)<br>[S17 每租户实例](shapes/S17-per-tenant-instance.md) |
| [**X03 表驱动**](shapes/X03-table-driven.md)<br>一行一个业务元素，加需求就是加一行 | 有一批同类的业务元素（操作、字段、规则、特例、设置项、对接方），彼此只是参数不同，怎样做到加一个只加一行？ | 内核：DRM 的 ioctl 表、`fs_parameter_spec`、nf_tables 规则、USB 的 quirk 表、面板和芯片的型号参数表<br>业界：Spring MVC 请求映射、Bean Validation 注解、Redis 命令表、Kafka `ConfigDef` | [S24 操作定义表](shapes/S24-operation-table.md)<br>[S28 声明式字段表](shapes/S28-declarative-field-table.md)<br>[S23 规则表](shapes/S23-rule-table.md)<br>[S05 例外表](shapes/S05-quirk-table.md)<br>[S50 分层取值](shapes/S50-layered-settings.md)<br>[S52 对接方参数表](shapes/S52-peer-parameter-table.md)<br>[S30 单一事实源](shapes/S30-single-source.md) |
| [**X04 对接**](shapes/X04-integration.md)<br>各家不一样，先抹平再处理 | 外面有许多家（渠道、设备、客户端版本），格式、能力、版本各不相同，核心逻辑怎样只写一遍？ | 内核：`flow_rule`、网卡特性位 `NETIF_F_*`、`copy_struct_from_user`<br>业界：Spring 数据访问异常翻译、Kafka `ApiVersionsRequest`、Redis `HELLO 3`、Kafka Connect `Converter` | [S07 中立中间表示](shapes/S07-neutral-ir.md)<br>[S06 能力协商与回退](shapes/S06-capability-negotiation.md)<br>[S29 可扩展接口契约](shapes/S29-extensible-contract.md) |

**流程：一件事分几步、往哪儿走**

| 构形 | 回答的问题 | 你在哪儿见过 | 变体 |
|---|---|---|---|
| [**X05 步骤链与撤销**](shapes/X05-steps-and-undo.md)<br>按固定顺序一步步做，失败按相反顺序退回 | 一件事要分好几步完成：步骤的顺序谁定？中途失败时已经做了的怎么办？ | 内核：CPU 热插拔的状态阶梯、`devm_*` 资源托管<br>业界：Koa、Express 中间件、Django `MIDDLEWARE`、Spring 容器的 `refresh()`、Django 迁移的正向与反向 | [P01 顺序步骤链](shapes/examples/P01-myluncher.md)<br>[S08 可逆步骤梯](shapes/S08-reversible-step-ladder.md)<br>[S09 作用域资源](shapes/S09-scoped-resource.md) |
| [**X06 先验后提交**](shapes/X06-prepare-then-commit.md)<br>先在一边准备好、全部检查通过，再一次性生效 | 一次改动涉及多处或多方，怎样保证要么全部生效，要么像没发生过？ | 内核：DRM 原子提交、`prepare_creds` 与 `commit_creds`、cgroup 的 `can_attach`<br>业界：MySQL `XA PREPARE`、`XA COMMIT`、Kafka 事务、Django `transaction.atomic()`、Redis RDB 先写临时文件再改名 | [S11 校验后原子提交](shapes/S11-validate-then-commit.md)<br>[S10 三段式协商](shapes/S10-three-phase-negotiation.md) |
| [**X07 重试与升级**](shapes/X07-retry-and-escalate.md)<br>失败或冲突之后，由框架决定再试几次、换什么手段 | 操作可能失败，也可能和别人撞车：谁来决定再试、试几次、不行了怎么办？ | 内核：内存分配慢路径、SCSI 错误恢复、`read_seqretry`、NFS 出错后的延迟重发<br>业界：Spring Retry、JPA `@Version` 乐观锁、Redis `WATCH`、`MULTI`、`EXEC`、MySQL 死锁后重试 | [S13 乐观重试环](shapes/S13-optimistic-retry.md)<br>[S44 退避重试](shapes/S44-backoff-retry.md)<br>[S12 升级阶梯](shapes/S12-escalation-ladder.md)<br>[S45 熔断与回退](shapes/S45-circuit-breaker.md)<br>[S46 死信转存](shapes/S46-dead-letter.md) |
| [**X08 状态机**](shapes/X08-state-machine.md)<br>对象在有限个状态之间按规定的路线流转 | 一个业务对象有明确的几个状态：什么状态下允许什么操作？谁能把它推到下一个状态？ | 内核：TCP 连接状态、USB Type-C 的 TCPM、SCSI 设备状态；只认一次的凭据见 IPsec 的防重放窗口、DRM 的认证号<br>业界：Spring Statemachine、`KafkaStreams.State`、Promise 的三种状态、XState | [P02 状态机](shapes/examples/P02-statemachine.md)<br>[S42 一次性凭据](shapes/S42-one-time-credential.md)<br>[S54 幂等受理](shapes/S54-idempotent-receipt.md) |
| [**X09 数据流图**](shapes/X09-dataflow-graph.md)<br>数据一批批流过由节点连成的图 | 大量数据要依次经过清洗、关联、汇总等环节，怎样把流程图直接变成代码，并让缓冲、并行、背压由框架负责？ | 内核：媒体控制器的实体与链路、音频 DAPM 路径图、`iomap_iter`<br>业界：Reactor `Flux`、Kafka Streams `Topology`、Node.js Stream 的 `pipe()`、Spark 的 DAG | [P03 数据流图](shapes/examples/P03-pipeliner.md) |
| [**X15 恢复与对账**](shapes/X15-recovery-and-reconcile.md)<br>做到一半进程没了，回来能接着做完或撤干净 | 一件事做到一半，进程没了（宕机、重启、发布）：回来以后怎样知道做到哪儿了，怎样接着做完或撤干净？ | 内核：XFS 的延迟操作日志、ext4 的孤儿 inode 链、网卡特性的 `wanted_features`<br>业界：MySQL 的 redo log、Redis 的 AOF、Flyway 启动时只跑缺的迁移、Elasticsearch 的 translog | [S33 意图日志与重放](shapes/S33-intent-log-replay.md)<br>[S34 待办标记与重做](shapes/S34-dirty-mark-redo.md)<br>[S35 期望状态对账](shapes/S35-desired-state-reconcile.md)<br>[S53 进度位点续做](shapes/S53-progress-cursor-resume.md) |

**时序：什么时候可见、什么时候做完**

| 构形 | 回答的问题 | 你在哪儿见过 | 变体 |
|---|---|---|---|
| [**X10 发布与下线**](shapes/X10-publish-and-retire.md)<br>建好了才露面；下线先摘牌、等用完、再拆 | 一个正在被别人使用的东西（服务、配置、对象、连接），怎样安全地上线、变更、下线，不让使用者撞上半成品或者踩空？ | 内核：`device_add` 与 `release`、`fd_install`、块设备队列冻结<br>业界：Spring `@PostConstruct`、`@PreDestroy`、Spring Boot 优雅停机、就绪状态 `ReadinessState`、Node.js `server.close()` | [S15 两段式生命周期](shapes/S15-two-phase-lifecycle.md)<br>[S16 关闸排空](shapes/S16-gate-and-drain.md)<br>[S55 协作式停止](shapes/S55-cooperative-stop.md) |
| [**X11 异步与延后**](shapes/X11-async-and-deferred.md)<br>现在不做完，记下来，由固定的地方在固定的时机做 | 有些事不能或不该当场做完（要等别人、要等事务提交、要攒一批）：怎样保证它最终恰好被做一次，结果有人收？ | 内核：`bio` 与 URB 的完成回调、`task_work_add`、NAPI 收包<br>业界：Spring `@TransactionalEventListener`、Kafka `Producer.send(record, callback)`、Node.js `process.nextTick()`、Django `transaction.on_commit()` | [S18 请求对象与完成回调](shapes/S18-request-completion.md)<br>[S19 边界兑现](shapes/S19-settle-at-boundary.md)<br>[S21 事件位与单消费者](shapes/S21-event-bits-single-consumer.md)<br>[S57 按时刻表触发](shapes/S57-schedule-trigger.md) |
| [**X16 期限与心跳**](shapes/X16-deadlines-and-heartbeats.md)<br>迟迟不结束、迟迟没动静，由框架发现并处置 | 一件事迟迟不结束，或者对方迟迟没动静：谁来发现？到点了怎么处置？ | 内核：块层的请求超时（`blk_mq_rq_timed_out`）、nfsd 的客户端租约（`nfs4_laundromat`）、工作队列看门狗<br>业界：Kafka 消费者组的心跳、Redis 分布式锁的过期时间、MySQL 的锁等待超时、Celery 先软后硬两级超时 | [S36 请求期限与超时处置](shapes/S36-request-deadline.md)<br>[S37 心跳与租约](shapes/S37-heartbeat-lease.md)<br>[S56 代次隔离](shapes/S56-generation-fencing.md) |
| [**X17 缓存与失效**](shapes/X17-cache-and-invalidation.md)<br>留一份下次直接用；源头变了，这一份按规矩作废 | 算过或取回来的结果想留一份下次直接用：源头变了，这一份怎样作废？谁来发现它过期了？ | 内核：目录项缓存（dcache）、页表变更通知（`mmu_notifier`）、路由缓存的 `dst_check`<br>业界：Spring `@Cacheable`、Spring `@CacheEvict`、Redis 客户端缓存的失效推送、ETag 与 304 | [S38 未命中填充](shapes/S38-fill-on-miss.md)<br>[S39 改时通知失效](shapes/S39-invalidate-on-change.md)<br>[S40 用时校验](shapes/S40-validate-on-use.md) |

**横切：贯穿所有流程的检查与限制**

| 构形 | 回答的问题 | 你在哪儿见过 | 变体 |
|---|---|---|---|
| [**X12 钩子**](shapes/X12-hooks.md)<br>主流程在固定的点上调用别人登记的回调：通知，或者拦截 | 主流程走到某些关键点时，别的模块要知情、要插手、甚至要否决：怎样让它们接进来而不改主流程？ | 内核：通知链、LSM 安全钩子、netfilter 钩子；先缺省后定制见 SCSI 的设备配置回调、spi-nor 的参数修正钩子<br>业界：Spring `@EventListener`、Spring MVC `HandlerInterceptor`、Spring Security 过滤器链、Express 中间件的 `next()` | [S20 事件通知链](shapes/S20-notifier-chain.md)<br>[S22 钩子点与裁决栈](shapes/S22-hook-verdict-stack.md)<br>[S41 同接口套层](shapes/S41-wrapper-stack.md)<br>[S43 先缺省后定制](shapes/S43-defaults-then-customize.md) |
| [**X13 限额与流控**](shapes/X13-limits-and-backpressure.md)<br>资源有限时，谁能用多少、快满了怎么办 | 资源（钱、库存、并发、内存、队列）有限：怎样分给各层各方？怎样记账？快到头时怎样让上游慢下来？单位时间几次、同时几个、单次多大，各在哪里卡？ | 内核：内存 cgroup 的 `page_counter`、发送队列的停与醒、PM QoS、块层请求标签、netfilter 的限速匹配<br>业界：Node.js `write()` 返回 false 与 `drain`、Reactor `limitRate(highTide, lowTide)`、InnoDB 脏页水位、Elasticsearch 分级熔断器 | [S26 层级配额记账](shapes/S26-hierarchical-charge.md)<br>[S27 双水位背压](shapes/S27-watermark-backpressure.md)<br>[S47 按键限速](shapes/S47-rate-limit.md)<br>[S48 并发名额](shapes/S48-concurrency-permits.md)<br>[S49 硬上限](shapes/S49-hard-cap.md)<br>[S51 按权重分配](shapes/S51-weighted-share.md)<br>[S25 约束聚合](shapes/S25-constraint-aggregation.md) |
| [**X14 上下文契约**](shapes/X14-context-contract.md)<br>把「什么场合能调我」写成声明，让工具检查 | 一段代码只能在特定前提下调用（在事务里、持有某把锁、在特定线程上、已登录、有租户上下文）：怎样不靠口口相传？ | 内核：`might_sleep()`、`lockdep_assert_held()`、`__guarded_by`<br>业界：Spring `Propagation.MANDATORY`、Reactor 的 `block()` 检查、React Hooks 规则、Django `SynchronousOnlyOperation` | [S31 上下文契约](shapes/S31-context-contract.md) |
<!-- gen:catalog:end -->

容易混的构形怎么区分、一份业务文档怎么一步步选到变体，见 [shapes/README.md](shapes/README.md) 的「选型」一节。

## 和业界的对照

这些构形不是内核独有的。[shapes/compare/](shapes/compare/README.md) 把 17 个构形放到常用的业务支撑软件和 23 个设计模式里逐条去对：

- **九类软件**：[Spring](shapes/compare/spring.md)、[Spring Boot](shapes/compare/spring-boot.md)、[Redis](shapes/compare/redis.md)、[Kafka](shapes/compare/kafka.md)、[MySQL](shapes/compare/mysql.md)、[Node.js 生态](shapes/compare/nodejs.md)、[Python 生态](shapes/compare/python.md)、[Spark](shapes/compare/spark.md)、[Elasticsearch](shapes/compare/elasticsearch.md)。一共 458 处对应物，每一处都对照官方文档或官方源码核对过并附了链接；只对上一部分的标了「部分对应」，核对不出来的已经删掉。17 个构形在这九类软件里都能找到对应物，总览矩阵见 [shapes/compare/README.md](shapes/compare/README.md)。
- **23 个设计模式**：8 个能直接对上（适配器、装饰器、责任链、命令、解释器、观察者、状态、策略），12 个只对上构形的一部分，3 个对应很弱（单例、享元、备忘录）。反过来，X07 重试与升级、X09 数据流图、X14 上下文契约、X16 期限与心跳在 23 个模式里完全找不到：模式讲的是一个进程里对象怎么摆放，这几个构形讲的是时间、失败、并发和资源有限。逐个对照见 [shapes/compare/design-patterns.md](shapes/compare/design-patterns.md)。
- **这些做法是不是都出自 Linux**：对应关系是真的，C 语言写的面向对象（`file_operations`）、状态机、责任链（netfilter 的钩子链和 Spring Security 的过滤器链结构相同）在内核里都有。但「出自」要分三种情况：业界软件直接建在内核机制上（`epoll`、`sendfile`、cgroup）；两边有共同的、比 Linux 更早的祖先（Unix 的设备开关表、TCP 的状态图）；两边各自独立长成了同一个样子。Linux 是最好的标本，多数情况下不是源头，也有做法是它从外面学来的（RCU、BPF）。MySQL 是一个完整的例子：它的三层结构和内核的「系统调用、VFS、文件系统」是同一个分法；它绕开内核的页缓存自己管内存，结果长出了和内核同样的几样东西（两段 LRU、后台刷脏线程加前台兜底、两条水位线、引用计数）。出处和年代见 [shapes/compare/linux-and-industry.md](shapes/compare/linux-and-industry.md)。

## 构形图

首页是 17 个构形各一张封面。每个变体另有一张点线图，画的是它的结构，带读图说明的大图见 [shapes/figures/README.md](shapes/figures/README.md)。

## 怎么用

0. **先排步骤表**。一段逻辑只要能拆成有先后的几步（A→B→C），就先用 [X05 步骤链与撤销](shapes/X05-steps-and-undo.md) 排成一张步骤表，再往这张表上挂别的构形。这条适用范围很广：校验、计算、报文处理、下单、退款、开户、发布，几乎所有业务逻辑都是这个样子。分两档：
   - **只往前走的，用 P01 顺序步骤链**（MyLuncher 就是它的一份落地）。每步一个小单元，顺序集中声明在一处，步骤之间只通过一个上下文对象传话，跳过、提前结束、出错记录由框架统一做。
   - **中途失败要把前面做的退回去的，用 S08 可逆步骤梯**：在上一档的基础上，每一步写明怎么撤销。跨了事务边界或调了外部系统的操作属于这一档。

   理由和例外见 [shapes/README.md](shapes/README.md) 的「选型」一节。
1. **选构形**。拿到业务文档，对着上面的总表找「回答的问题」，或者按 [shapes/README.md](shapes/README.md) 的「选型」一节走三步。一份文档通常同时用到好几个构形。
2. **选变体**。进构形的页面，看「变体：怎么选」。每个构形先问一个问题，答案决定用哪个变体。
3. **看真实代码**。读 [shapes/examples/](shapes/examples/README.md) 下同名的源码走读：框架固定了什么流程、一个真实的实现者只写了哪些代码、写错了谁来拦。代码逐字摘自 Linux 7.0。
4. **约束 agent**。把变体规格卡的第 7 节（选型判据、硬规则、验收办法）放进 agent 的上下文，连同 [formal/](formal/README.md) 里这个构形的说明页。上面第 0 到 3 步和这一步已经打包成一个 skill：把 [skills/x-shape/](skills/x-shape/SKILL.md) 整个目录拷到 agent 找 skill 的地方，它会按「拆需求、选变体、读卡、定落地决定、写代码、照硬规则自查」的顺序走，并按固定的格式交出选型、落地决定和硬规则对照。说明页列出了落地时要定的事和每种选择的后果；描述文件里「好」的实例是该做到的，「坏」的实例是该写成测试去防的。
5. **做成框架**。规格卡第 5 节列出了哪些规则可以在定义对象 `build()` 时检查。规则尽量放在靠前的层：类型、构建期、启动时校验，其次才是运行期断言、测试和评审。分层办法见 `shapes/enforcement.md` 第 8、9 章。用哪种语言、哪个框架来做，由项目自己定；做之前先把上一节第 3 条说的四项落地决定写下来。

## 作者已有的三个构形在哪儿

MyLuncher、statemachine、pipeliner 是这个项目的起点，现在是目录里的三个变体。它们各是一个构形在 Java 里的一份落地；换一种语言实现同一个构形时，参考的是它们的结构和规则，不是它们的代码：

| 仓库 | 变体 | 属于 |
|---|---|---|
| MyLuncher（顺序步骤链） | P01 | [X05 步骤链与撤销](shapes/X05-steps-and-undo.md)，同一个构形下还有带撤销的 S08、S09 |
| statemachine（审批流状态机） | P02 | [X08 状态机](shapes/X08-state-machine.md) |
| pipeliner（流式数据流） | P03 | [X09 数据流图](shapes/X09-dataflow-graph.md) |

另外，MyLuncher 里的 `@SortOrder` 加 `ProcessorCollector` 已经是 X02 自注册的一个实现，见 [S32 规格卡](shapes/S32-self-registration.md) 第 6 节。

这三个仓库没有覆盖的七项空白，由下面这些构形来填：

| 空白 | 构形（变体） |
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
2. **X02 的 S32 自注册**。把 MyLuncher 里已有的收集器独立出来，补上启动时校验（重名、级别非法、失败要报告）。其它构形里凡是要「登记」的地方都可以建在它上面。
3. **X03 表驱动**（S24、S28、S23、S05，加 S30）。它们都是「一个业务元素一行」，新需求的改动就是加一行，结构能机器检查，最接近「每行代码只有一种写法」。
4. **X01 加 X04 的 S06**（渠道接入），**X12 的 S22**（风控与合规检查点），**X13 的 S26**（分级额度）。
5. 其余按业务需要取用。

## 仓库里有什么

| 路径 | 内容 |
|---|---|
| `shapes/README.md` | 构形目录：17 个构形的总表、三个词的解释、从业务文档选型的三步法、旧编号的去向、规格卡模板、核对状态 |
| `shapes/Xnn-*.md` | 17 个构形各一页：是什么、生活和业务里的例子、业界软件里的对应物、怎么选变体、内核实例、对应的设计模式、最小示意 |
| `shapes/Snn-*.md` | 57 张变体规格卡：固定的流程、扩展点、唯一写法规则（每条写明谁来检查）、内核实例、迁移到业务系统的草图、给 coding agent 的约束 |
| `shapes/common-rules.md` | 每张规格卡都要守的两条通用规矩：缺省从严，放宽要显式写；撞名、缺项、写了不生效，都当场报错。每条有内核出处、硬规则和验收办法，卡的第 7 节末尾指到它 |
| `shapes/examples/` | 每个变体一页源码走读。57 页的代码逐字摘自 Linux 7.0，3 页摘自三个已有仓库自带的例子 |
| `shapes/compare/` | 和九类业界软件、23 个设计模式的对照，以及「这些做法是不是出自 Linux」 |
| `GUIDE.md` | 本页：构形是什么、怎么用、和业界的对照、落地顺序、证据与核对 |
| `trial/` | 四份实战记录。[试做复盘](trial/README.md)：用聚合支付平台的需求从选型做到改需求，看这 17 个构形在实际项目里管不管用。[对照实验](trial/controlled-experiment.md)：同一个模型同一份需求跑九次，分成「不给方法论／给构形／给 microservices.io」三组，五项指标逐一对比，结论是「更完整但看不出更好，且和另一套方法论分不出高下」。[第二次对照实验](trial/mrp-experiment.md)：换成制造业物料需求计划，接口契约写死在需求里、计划表每一格都有唯一答案，三组各跑一次，结论是三组全部满分分不出高下。[第三次实验](trial/third-experiment.md)：把「照没照构形做」和「照做了是不是更好改」分开量，结论是给了构形确实更多地照着做，但是不是更好改还分不清。代码在仓库之外，这里只有结论 |
| `formal/` | 17 个构形各一份不依赖编程语言、机器能检查的描述（用 Quint 写），加一页说明：和规格卡每条规则的对照、落地时要定的事、检查器查出了什么。共 1013 条检查，`formal/check.py` 一条命令全部重跑 |
| `shapes/figures/` | 首页的横幅、17 个构形的封面、每个变体一张点线图（SVG）和总览页；`src/` 下是画图用的规格文件 |
| `skills/x-shape/` | 给 coding agent 用的 skill 入口，能单独拷走。`SKILL.md` 是手写的：什么时候用、六个步骤、交付什么；里面的变体速查、`references/select.md`（选型三步法）、`references/examples.md`（框架例子页的索引）、`references/shapes/`（57 张规格卡、17 页构形页、3 页 P 类走读和通用规矩页的拷贝，去掉了图，链接改成包内路径或仓库地址）都由脚本生成。`evals/` 下是四道试题，和测「会不会被自动选中」用的 32 条查询（`trigger-queries.json`） |
| `shapes/catalog.json` | 构形目录的唯一清单：17 个构形、60 个变体各自的一句话、例子、对应的设计模式。上面几类页面里的总表和说明都从它生成 |
| `shapes/existing-shapes-in-kernel.md` | 责任链、状态机、数据流图在内核里的对应物，以及可以借鉴的做法 |
| `shapes/enforcement.md` | 内核靠哪七层检查让几千人把构形写成同一个样子，以及它怎样映射成 harness 的分层（第 8 章是本项目的提议） |
| `shapes/candidates.md` | 26 个二级候选：有苗头，但证据或可迁移性还不够 |
| `shapes/coverage/` | 覆盖分析：从 PostgreSQL 19.0 和 Kubernetes 1.37.4 的源码里清点出 1,204 条机制，逐条判断属于哪个构形，看这份从内核总结的目录换一个系统够不够用。含两张机制清单和全部原始判定（`data/`） |
| `survey/` | 21 个分区的勘探笔记、三个已有仓库的分析（z00）、两个内核版本的趋势统计（z19）。笔记是线索，不是证据；它们写得早，用的还是「骨架、槽位、强制」这套词，分别对应现在的「框架的固定流程、扩展点、检查」 |
| `tools/build_shapes.py` | 把 `shapes/catalog.json` 和对照表展开到各个页面（构形的页面、总表、卡头、走读页的开头） |
| `tools/build_skill.py` | 重新生成 `skills/x-shape/` 里除手写入口以外的全部内容；`--check` 只比对，并检查每个变体在选型表里有没有被提到 |
| `tools/skill_trigger.py` | 测装好的 skill 会不会被 Claude Code 自动选中：每条查询在空目录里起一次无界面的 `claude -p`，只看模型开头有没有去调这个 skill。要用到 `claude` 命令行，会消耗账号额度 |
| `tools/cite_check.py` | 把文档里的每个 `路径:行号` 对到源码上的只读脚本 |
| `tools/coverage_build.py` | 从 `shapes/coverage/data/` 重算覆盖分析的全部表格并和页面比对；也能把清单里的源码位置对到 PostgreSQL、Kubernetes 源码上 |
| `tools/excerpt_check.py` | 核对走读页里的每个代码块是不是所标源码位置的逐字摘录 |
| `tools/link_examples.py` | 生成走读页索引，并在每张规格卡第 4 节插入指向走读页的链接 |
| `tools/draw_figures.py` | 从 `shapes/figures/src/` 的规格文件生成横幅、封面、点线图和总览页，重写首页的封面墙，并把图插进规格卡 |

## 证据与核对

- **内核一侧**。规格卡、构形的页面、走读页、对照页里的每个 `路径:行号` 都由 `tools/cite_check.py` 对到 Linux 7.0 源码上（文件存在、行号在范围内、所引行不是空行、行上能看到点名的标识符）；走读页的 603 个代码块由 `tools/excerpt_check.py` 逐行核对是原文摘录。脚本核对的是位置和摘录，解释性的文字没有逐句复核。详见 [shapes/README.md](shapes/README.md) 的「核对状态」。
- **业界一侧**。对照表里的每一行都由一个 agent 对照官方文档或官方源码核对并附链接，没有再做第二遍独立复核；一部分链接指向主干分支，以后可能变化。
- **换一个系统还成不成立**。[覆盖分析](shapes/coverage/README.md)拿 PostgreSQL 和 Kubernetes 试过当时的 14 个构形：八成的机制能归进其中之一，两位归类者都认为贴合的不到三成。X15、X16、X17 就是照它指出的缺口补的。补完以后按 17 个构形重新归了一遍（2026-12-25）：新增的三个构形接住 114 条，但那一轮的归类者把更多条目判成了「不计入」，两轮的百分比不能直接比，两位都认为贴合的也没有变多。目录后来又加了 9 个变体，2026-12-27 查了一遍哪些条目该改挂过去：改挂 27 条，X13 限额与流控里指不出变体的从 12 条降到 3 条，S45 熔断与回退、S46 死信转存一条也没接住。清点、归类、裁决、抽查都由模型完成，没有人工逐条复核；两位归类者的一致程度、抽查结果和局限都写在那一页。
- **没有核实的**。Java 示意代码没有编译过。标「迁移新增」的规则是本项目的提议，内核里没有对应物。标「笔记计数」的数字没有重跑。各卡第 8 节列着各自的遗留问题。

## 环境约定

文档里的路径假定下面几个目录与本仓库同级：

| 目录 | 用途 |
|---|---|
| `../linux-7.0` | Linux 7.0 源码（kernel.org 的发布包）。只读：不修改、不构建、不执行其中的脚本 |
| `../linux-5.11.4` | 只用于 `survey/z19-stats.md` 的趋势对比 |
| `../MyLuncher`、`../statemachine`、`../pipeliner` | 三个已有构形的仓库，只读 |

改了 `shapes/catalog.json` 或对照表之后重新生成各页：

```
python3 -I tools/build_shapes.py
```

改了目录、任何规格卡、构形页、`shapes/README.md` 的「选型」一节，或者 `archs/` 下的例子页有增删改名之后，重新生成 skill（排在上一条和画图之后）：

```
python3 -I -B tools/build_skill.py
python3 -I -B tools/build_skill.py --check
```

核对引用和代码摘录：

```
python3 -I tools/cite_check.py --summary ../linux-7.0 shapes/[SX]*.md shapes/compare/*.md
python3 -I tools/excerpt_check.py --summary ../linux-7.0 shapes/examples/[SP]*.md
python3 -I tools/cite_check.py --summary ../linux-7.0 shapes/examples/[SP]*.md
```

在不区分大小写的文件系统上解压内核源码，会有 13 对只差大小写的文件互相覆盖（netfilter 的 `xt_*`、`ipt_*`、`ip6t_*` 头文件和源文件，以及一个 litmus 测试），每对只留下一个。本仓库的引用没有落在这些文件上。
