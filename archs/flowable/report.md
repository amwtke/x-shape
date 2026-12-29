# Flowable 8.0.0：证据和可信程度

[← 按需求找写法](README.md) · [方法](../METHOD.md)

源码固定在 [flowable-8.0.0](https://github.com/flowable/flowable-engine/tree/flowable-8.0.0)（提交 `0779d68e`）。只看流程引擎这条线的五个模块的主代码：`flowable-engine`、`flowable-engine-common`、`flowable-engine-common-api`、`flowable-job-service`、`flowable-job-service-api`，1577 个源文件、约 16.7 万行，每个都入了账。案例（CMMN）、决策（DMN）、表单、事件注册表、身份管理各引擎，任务、变量、批处理、事件订阅等其余服务模块，REST 层、Spring 集成、界面不在内；放在主代码里的测试支撑 49 个文件、内嵌的第三方表达式语言实现 83 个文件也不在内，数目见 [zones.json](data/zones.json)。

选这个框架的原因：前五批里「一件事要跑几天，中间等人、等回调、等到点」几乎没有成套的实例。前五批的监听、回调、定时登记都放在内存里，进程重启就没了；流程引擎把这些都落在库里。另一个原因是「分出去几路、到齐再往下走」在清点前被当成可能的新构形，要拿成批的实例来定。

## 各构形有多少实例

<!-- gen:matrix -->

| 构形 | 变体 | 贴合 | 部分 | 例子页 |
|---|---|---:|---:|---|
| [X01 插件](x1/README.md) | S01 接口表（Ops Table） | 8 | 8 | [delegate-named-in-definition](x1/S01-delegate-named-in-definition.md) |
|  | S02 注册与匹配表（Registry + Match Table） | 12 | 8 |  |
|  | S03 可切换策略（Switchable Policy） | — | 7 |  |
|  | S04 认领链（Claim Chain） | 3 | 2 |  |
| [X02 自注册与装配](x2/README.md) | S32 自注册（Self-Registration） | 1 | 1 |  |
|  | S14 依赖就绪与聚合装配（Deferred Readiness + Aggregate Assembly） | — | 1 |  |
|  | S17 每租户实例（Per-tenant Instance） | — | 2 |  |
| [X03 表驱动](x3/README.md) | S24 操作定义表（Operation Definition Table） | — | — |  |
|  | S28 声明式字段表（Declarative Field Table） | — | 2 |  |
|  | S23 规则表（Rule Table） | 2 | 1 | [exception-to-error-code](x3/S23-exception-to-error-code.md) |
|  | S05 例外表（Quirk Table） | — | 2 |  |
|  | S50 分层取值（Layered Settings） | — | 5 |  |
|  | S52 对接方参数表（Peer Parameter Table） | — | 1 |  |
|  | S30 单一事实源（Single Source of Truth） | — | 3 |  |
| [X04 对接](x4/README.md) | S07 中立中间表示（Neutral Intermediate Representation） | — | 1 |  |
|  | S06 能力协商与回退（Capability Negotiation + Fallback） | — | — |  |
|  | S29 可扩展接口契约（Extensible Interface Contract） | — | — |  |
| [X05 步骤链与撤销](x5/README.md) | P01 MyLuncher 顺序步骤链 | 1 | 12 | [outside-then-inside-transaction](x5/P01-outside-then-inside-transaction.md) |
|  | S08 可逆步骤梯（Reversible Step Ladder） | — | 1 | [compensation-by-subscription](x5/S08-compensation-by-subscription.md) |
|  | S09 作用域资源（Scope-bound Resource） | — | 5 |  |
| [X06 先验后提交](x6/README.md) | S11 校验后原子提交（Validate-then-Commit） | 1 | 1 |  |
|  | S10 三段式协商（Three-phase Negotiation） | — | — |  |
| [X07 重试与升级](x7/README.md) | S13 乐观重试环（Optimistic Retry Loop） | 1 | 3 | [retry-on-version-conflict](x7/S13-retry-on-version-conflict.md) |
|  | S44 退避重试（Backoff Retry） | — | 3 |  |
|  | S12 升级阶梯（Escalation Ladder） | — | — |  |
|  | S45 熔断与回退（Circuit Breaker） | — | — |  |
|  | S46 死信转存（Dead Letter） | — | 1 | [dead-letter-and-move-back](x7/S46-dead-letter-and-move-back.md) |
| [X08 状态机](x8/README.md) | P02 statemachine 审批流状态机 | 1 | 11 | [entry-guard-by-state](x8/P02-entry-guard-by-state.md) |
|  | S42 一次性凭据（One-Time Credential） | — | — |  |
|  | S54 幂等受理（Idempotent Receipt） | — | 2 |  |
| [X09 数据流图](x9/README.md) | P03 pipeliner 流式数据流图 | — | — |  |
| [X10 发布与下线](x10/README.md) | S15 两段式生命周期（Two-phase Lifecycle） | — | 3 | [repoint-start-entry](x10/S15-repoint-start-entry.md) |
|  | S16 关闸排空（Gate and Drain） | — | 2 |  |
|  | S55 协作式停止（Cooperative Stop） | — | 1 |  |
| [X11 异步与延后](x11/README.md) | S18 请求对象与完成回调（Request Object + Completion） | — | 10 | [multi-instance-vote](x11/S18-multi-instance-vote.md)、[parallel-branch-join](x11/S18-parallel-branch-join.md) |
|  | S19 边界兑现（Settle at the Boundary） | 8 | 3 |  |
|  | S21 事件位与单消费者（Event Bits + Single Consumer） | — | — |  |
|  | S57 按时刻表触发（Schedule Trigger） | — | 6 | [persisted-timer-claim](x11/S57-persisted-timer-claim.md) |
| [X12 钩子](x12/README.md) | S20 事件通知链（Notifier Chain） | 6 | 10 | [persisted-subscription-wakeup](x12/S20-persisted-subscription-wakeup.md) |
|  | S22 钩子点与裁决栈（Hook Points and Verdict Stack） | — | 1 |  |
|  | S41 同接口套层（Same-Interface Wrapper Stack） | 1 | 1 |  |
|  | S43 先缺省后定制（Defaults Then Customizers） | 1 | 6 |  |
| [X13 限额与流控](x13/README.md) | S26 层级配额记账（Hierarchical Charge） | — | — |  |
|  | S27 双水位背压（Dual-watermark Backpressure） | — | 2 | [fetch-by-remaining-capacity](x13/S27-fetch-by-remaining-capacity.md) |
|  | S47 按键限速（Rate Limit） | — | — |  |
|  | S48 并发名额（Concurrency Permits） | 2 | 2 | [exclusive-lock-per-instance](x13/S48-exclusive-lock-per-instance.md) |
|  | S49 硬上限（Hard Cap） | — | 2 |  |
|  | S51 按权重分配（Weighted Share） | — | — |  |
|  | S25 约束聚合（Constraint Aggregation） | — | — |  |
| [X14 上下文契约](x14/README.md) | S31 上下文契约（Context Contract） | — | 2 |  |
| [X15 恢复与对账](x15/README.md) | S33 意图日志与重放（Intent Log and Replay） | — | 4 | [job-row-in-same-transaction](x15/S33-job-row-in-same-transaction.md) |
|  | S34 待办标记与重做（Dirty Mark and Redo） | — | — |  |
|  | S35 期望状态对账（Desired-State Reconcile） | — | 4 |  |
|  | S53 进度位点续做（Progress Cursor Resume） | — | 1 |  |
| [X16 期限与心跳](x16/README.md) | S36 请求期限与超时处置（Request Deadline and Timeout Handler） | — | 1 | [deadline-on-waiting-step](x16/S36-deadline-on-waiting-step.md) |
|  | S37 心跳与租约（Heartbeat and Lease） | — | 1 | [claim-with-expiry-and-reset](x16/S37-claim-with-expiry-and-reset.md) |
|  | S56 代次隔离（Generation Fencing） | — | 1 | [result-only-from-current-holder](x16/S56-result-only-from-current-holder.md) |
| [X17 缓存与失效](x17/README.md) | S38 未命中填充（Fill on Miss） | — | 5 |  |
|  | S39 改时通知失效（Invalidate on Change） | — | 1 |  |
|  | S40 用时校验（Validate on Use） | — | 1 |  |
| **合计** | | **48** | **153** | |

另有 [23 处对不上任何构形](out.md)。

<!-- /gen -->

## 看出来的事

**这个框架的主干是「命令、拦截器链、议程」。** 对外的每个操作是一条命令，经一条固定的拦截器链（日志、事务、上下文、重试）进去（X12/S41，贴合），在里面把后续动作排进议程，一个个做到清空（X11/S19）。节点怎么办由节点行为接口定；解析、部署、作业处理、变量类型都按类型名查表。所以 X01 最多：48 条，占归进构形的 201 条的近四分之一，其中贴合 23 条。

**「在等」都是库里的一行。** 等人办是任务行，等消息或信号是事件订阅行，等到点是定时器作业行，等后台去做是异步作业行，都和让它开始等的那次改动同一个事务写下去。这一批是第一次成套地看到落库的等待：X12/S20 的 16 条里 6 条是落库的订阅，X15/S33 有 4 条，X11/S57 有 6 条，X16/S36 有 1 条。它们都只算部分：订阅之间没有先后，处理方不能声明自己出错算不算数；作业行没有「启动时先扫完再服务」这一步；定时器不计错过了几次。

**分出去几路、到齐再往下走，归在 S18，没有立新卡。** 并行网关、包容网关、多实例（会签）、下面的都结束了上面才算结束、批量迁移、批量删历史，这 6 组是「汇合」，都在 X11/S18。清点时这一组是当成可能的新构形记下来的。复核、主持人对卡、第二遍核对三道各自对了一遍，结论一样：对得上 S18 固定流程的第 8 步（父对象持有清单和剩余数，每份完成记一份，条件成立只收口一次）和切分、收口条件、剩下的怎么办、合并四个扩展点；对不上的是每份没有名字（网关只数到了几条）、没有每份的成败、没有凑不够和超时的出口。所以都判部分，卡可以补的三条记在下面「可以改规格卡的地方」。

**后台作业这一套是这一批最完整的一组。** 取：按线程池队列的空位决定取多少（X13/S27）。占：取的同时写上持有者和过期时刻（X16/S37）。同一张单子互斥：在单子行上占位（X13/S48）。做：执行和删行在同一个事务（X15/S33）。失败：扣次数、排下一次的时间，用完挪进死信表，可以带新的次数挪回来（X07/S44、S46）。机器死了：巡检线程把过期的放回去（S37）。停机：先停取、等在途、归还手里的（X10/S16）。交给外部工作者的活，交结果时核对是不是还归它（X16/S56）。每一环都只是部分：锁不续约、放回去不扣次数、交结果比的是名字不是号。

**并发几乎全靠版本号。** 每行带版本号，改的时候比；需要串行的地方（汇合、多实例计数）改一下父行的版本号来制造冲突（X07/S13）。撞了以后整条命令回滚，重不重做看有没有装重试那一层，后台作业靠失败重试兜。所以 S13 的 4 条都只是部分：有检测，没有自带的重做循环。

**「部分」占四分之三。** 201 条里贴合 48、部分 153。原因有三类。第一类，流程引擎把先后、出错处置、超时这些留给流程图去画，规格卡上要框架规定的事它没有规定。第二类，它靠数据库事务兜底，规格卡给多机并发写的硬规则（持有者核对、代次、运行键）它做了一半。第三类，S53、S56、S57 是上一批刚加的卡，硬规则里有不少是迁移新增，这里是第一次拿成批的框架实例去对：S57 六条、S56 一条、S53 一条，全是部分。

**对不上任何构形的有 23 条**，大致四类。清理级联 6 条：删执行、删部署、删任务、删历史各自按写死的次序清关联数据，只有固定流程，没有扩展点。持久层会话 3 条：脏检查、库里结果叠加还没落库的改动、查询对象即命令。和候选对得上的 3 条：流程定义按版本追加、在途的留在老版本、迁移时原地保留还是重建（候选 C28，这是它第一次有成批的框架实例），按号段发号（C35）。剩下的是零散的单点。见 [out.md](out.md) 和[候选页](../../shapes/candidates.md)。

## 细分成了哪些写法

选型行以前五批为底：写法一样的借前面的例子页，这一批只给前面没有的写法新写了 18 页。没有实例的行留着，是为了选型时能看到全部写法。

反过来也借：乐观重试（S13）、代次隔离（S56）、按时刻表触发（S57）、按空位取（S27）这四种写法，前五批没有自己的例子页，选型行原来只指到规格卡。这一批有了页以后，前五批的 18 行改指到这里的页，另有 2 行（那个框架自己有实例的）仍指规格卡，在说明里加了一句去哪看例子。第一轮试写里扣库存那道题就是在这里断的路。

<!-- gen:split -->

| 构形 | 变体 | 写法 | 实例 | 例子页 |
|---|---|---|---:|---|
| [X01 插件](x1/README.md) | S01 | 每条流程定义自己指名实现 | 4 | [S01-delegate-named-in-definition](x1/S01-delegate-named-in-definition.md) |
|  | S01 | 引擎固定推进，节点按需实现可选能力 | 1 | 写法一样，用 [spring-cloud 的例子页](../spring-cloud/x1/S01-merge-optional-capability.md) |
|  | S01 | 装配时装一份、全局共用的可换位置 | 8 | 写法一样，用 [spring 的例子页](../spring/x1/S03-default-slot.md) |
|  | S01 | 不同对象交同一套按名取值的接口 | 1 | 写法一样，用 [spring 的例子页](../spring/x1/S01-sql-parameter-source.md) |
|  | S01 | 存哪里可换，读写约定不能换 | 1 | 写法一样，用 [spring-security 的例子页](../spring-security/x1/S01-session-store-contract.md) |
|  | S01 | 固定的批量改动前后各插一步 | 1 | 写法一样，用 [spring-boot 的例子页](../spring-boot/x1/S01-health-check-template.md) |
|  | S02 | 内置一套按类型处理方，使用者可换可加 | 6 | 写法一样，用 [spring 的例子页](../spring/x1/S02-overridable-defaults.md) |
|  | S02 | 定义里写名字点名，查不到要列出可选值 | 6 | 写法一样，用 [spring-boot 的例子页](../spring-boot/x1/S02-by-name-list-choices.md) |
|  | S02 | 库里只存类型名，执行时查表 | 5 | 写法一样，用 [spring-security 的例子页](../spring-security/x1/S02-prefix-lookup.md) |
|  | S02 | 按当前租户或上下文选目标 | 1 | 写法一样，用 [spring 的例子页](../spring/x1/S02-routing-data-source.md) |
|  | S02 | 有专属处理方用专属，没有用通用 | 2 | 写法一样，用 [spring-cloud 的例子页](../spring-cloud/x1/S02-specific-then-default.md) |
|  | S03 | 启动时定一种，留缺省可整个换 | 7 | 写法一样，用 [spring 的例子页](../spring/x1/S03-default-slot.md) |
|  | S03 | 运行中由管理员切换算法 | — | 没有，照规格卡 |
|  | S04 | 固定顺序挨个问，第一个认领的负责 | 2 | 写法一样，用 [spring 的例子页](../spring/x1/S04-argument-resolver-composite.md) |
|  | S04 | 挨个试，拿不到就换下一个 | 2 | 写法一样，用 [spring 的例子页](../spring/x1/S04-protocol-resolver.md) |
|  | S04 | 作业失败后挨个问谁来处理 | 1 | 写法一样，用 [spring-boot 的例子页](../spring-boot/x1/S04-failure-explainers.md) |
| [X02 自注册与装配](x2/README.md) | S32 | 扩展件往主程序配置里添改，在装配的固定时机挨个调 | 1 | 写法一样，用 [spring 的例子页](../spring/x2/S32-config-callbacks.md) |
|  | S32 | 每个包带一份配置文件，启动时扫出来按名字登记 | 1 | 写法一样，用 [spring 的例子页](../spring/x2/S32-spring-factories.md) |
|  | S14 | 主体整个建好了，子模块的收尾动作才执行 | 1 | 写法一样，用 [spring 的例子页](../spring/x2/S14-depends-on.md) |
|  | S14 | 等外面的服务能用了再开始干活 | — | 没有，借 [spring-boot 的例子页](../spring-boot/x2/S14-wait-for-dependencies.md) |
|  | S17 | 每个租户一套库表和后台任务，运行中可加 | 2 | 没有，照规格卡 |
| [X03 表驱动](x3/README.md) | S23 | 异常按规则表翻成业务错误码，首条命中 | 1 | [S23-exception-to-error-code](x3/S23-exception-to-error-code.md) |
|  | S23 | 审批分流：按条件从上往下挑一条路，都不中走默认 | 1 | [S23-exception-to-error-code](x3/S23-exception-to-error-code.md) |
|  | S23 | 把全部条件重判一遍，为真的都触发 | 1 | 没有，照规格卡 |
|  | S05 | 默认按同名对上，对不上的查表，有一个没去处就整批不做 | 1 | 写法一样，用 [spring-boot 的例子页](../spring-boot/x3/S05-special-cases.md) |
|  | S05 | 个别对象换一份处理，其余走默认 | 1 | 写法一样，用 [spring-boot 的例子页](../spring-boot/x3/S05-special-cases.md) |
|  | S28 | 表单字段逐个声明，通用处理器取值、校验、写回 | 2 | 写法一样，用 [spring 的例子页](../spring/x3/S28-named-value.md) |
|  | S24 | S24 操作定义表 | — | 没有，借 [spring-boot 的例子页](../spring-boot/x3/S24-operation-table.md) |
|  | S30 | 清单只定范围和先后，内容另写：启动时核对一项不缺 | 2 | 写法一样，用 [spring 的例子页](../spring/x3/S30-instrumented-method.md) |
|  | S30 | 按版本清单把落下的升级步骤依次补跑 | 1 | 写法一样，用 [spring-boot 的例子页](../spring-boot/x3/S30-enum-full-coverage.md) |
|  | S50 | 几层设置逐项叠起来，查得出是谁定的 | 2 | 写法一样，用 [spring-cloud 的例子页](../spring-cloud/x3/S50-layered-override.md) |
|  | S50 | 自己没有就整份用默认租户的那一份 | 2 | 写法一样，用 [spring-cloud 的例子页](../spring-cloud/x3/S50-layered-override.md) |
|  | S50 | 记不记、记多细：总级别加单个流程、单个节点的调整 | 1 | 写法一样，用 [spring-boot 的例子页](../spring-boot/x3/S50-default-plus-override.md) |
|  | S52 | 一种数据库或对接方一行差异值 | 1 | 写法一样，用 [spring-security 的例子页](../spring-security/x3/S52-counterparty-table.md) |
| [X04 对接](x4/README.md) | S07 | 几种来源各包一层适配器，核心只认一种对象 | 1 | 写法一样，用 [spring 的例子页](../spring/x4/S07-provider-adapter.md) |
|  | S06 | 对方有这个能力走快路，没有走通用路 | — | 没有，借 [spring 的例子页](../spring/x4/S06-optional-capability-interface.md) |
|  | S29 | 数据带版本号，读的人按版本取定义 | — | 没有，借 [spring-cloud 的例子页](../spring-cloud/x4/S29-versioned-message.md) |
|  | S29 | 开放的名值设置整包存取，缺项补从严值 | — | 没有，借 [spring-security 的例子页](../spring-security/x4/S29-open-settings-map.md) |
| [X05 步骤链与撤销](x5/README.md) | P01 | 步骤写死在一个方法里，只在固定位置留插点 | 7 | 写法一样，用 [spring 的例子页](../spring/x5/P01-fixed-steps-with-callback.md) |
|  | P01 | 步骤写死，子类填或换其中几步 | 3 | 写法一样，用 [spring 的例子页](../spring/x5/P01-fixed-steps-with-overrides.md) |
|  | P01 | 步骤登记成清单逐个跑 | 2 | 写法一样，用 [spring 的例子页](../spring/x5/P01-listed-steps.md) |
|  | P01 | 慢调用放事务外，做完再开事务落结果 | 1 | [P01-outside-then-inside-transaction](x5/P01-outside-then-inside-transaction.md) |
|  | S08 | 步骤事先列全、清单记在内存，任一步失败自动倒着撤 | — | 没有，借 [spring 的例子页](../spring/x5/S08-lifecycle-rollback-on-failure.md) |
|  | S08 | 做完一步登记一条补偿，要撤时倒着触发 | 1 | [S08-compensation-by-subscription](x5/S08-compensation-by-subscription.md) |
|  | S09 | 借来用一下，当场就还 | 1 | 写法一样，用 [spring 的例子页](../spring/x5/S09-template-borrow-return.md) |
|  | S09 | 一次操作里多处要用同一份资源，最外层收尾 | 2 | 写法一样，用 [spring 的例子页](../spring/x5/S09-template-borrow-return.md) |
|  | S09 | 临时换掉租户或身份，做完换回 | 1 | 写法一样，用 [spring 的例子页](../spring/x5/S09-restore-previous-context.md) |
|  | S09 | 边做边挂上，范围结束时一起撤 | 1 | 写法一样，用 [spring 的例子页](../spring/x5/S09-request-destruction-callback.md) |
| [X06 先验后提交](x6/README.md) | S11 | 整批文件全部解析校验过，才一起落库 | 1 | 写法一样，用 [spring-boot 的例子页](../spring-boot/x6/S11-load-all-then-apply.md) |
|  | S11 | 改在用的单据：先试算列问题，确认后提交 | 1 | 写法一样，用 [spring 的例子页](../spring/x6/S11-stage-then-commit.md) |
|  | S10 | S10 三段式协商 | — | 没有，照规格卡 |
| [X07 重试与升级](x7/README.md) | S13 | 撞车了整件事从头重读重做，限次 | 4 | [S13-retry-on-version-conflict](x7/S13-retry-on-version-conflict.md) |
|  | S44 | 次数记在任务行上，过一会儿再捞起来做 | 3 | [S46-dead-letter-and-move-back](x7/S46-dead-letter-and-move-back.md) |
|  | S44 | 有人等结果的退避重试 | — | 没有，借 [spring 的例子页](../spring/x7/S44-retry-with-backoff.md) |
|  | S46 | 任务试到头进死信表，人看过后带新次数挪回 | 1 | [S46-dead-letter-and-move-back](x7/S46-dead-letter-and-move-back.md) |
|  | S46 | 消息消费失败进死信，存成了才确认原消息 | — | 没有，借 [spring-cloud 的例子页](../spring-cloud/x7/S46-dead-letter.md) |
|  | S46 | 失败的消息挪到延时队列，不堵后面的 | — | 没有，借 [own 的例子页](../own/x7/S46-delayed-retry-queue.md) |
|  | S46 | 批量里坏几条记下跳过，超过额度才算失败 | — | 没有，借 [spring-batch 的例子页](../spring-batch/x7/S46-skip-quota.md) |
|  | S12 | S12 升级阶梯 | — | 没有，借 [spring 的例子页](../spring/x7/S12-transport-fallback.md) |
|  | S45 | S45 熔断与回退 | — | 没有，借 [spring-cloud 的例子页](../spring-cloud/x7/S45-circuit-breaker-fallback.md) |
| [X08 状态机](x8/README.md) | P02 | 按图走：下一步从声明好的图里查 | 2 | 写法一样，用 [spring-batch 的例子页](../spring-batch/x8/P02-transition-table.md) |
|  | P02 | 同时等几件事，先到的生效，其余撤掉 | 3 | 写法一样，用 [spring 的例子页](../spring/x8/P02-cas-advance.md) |
|  | P02 | 没有图，每个操作进门先查状态，不对就拒 | 7 | [P02-entry-guard-by-state](x8/P02-entry-guard-by-state.md) |
|  | S42 | S42 发出去的链接或验证码只认一次 | — | 没有，借 [spring-security 的例子页](../spring-security/x8/S42-one-time-token.md) |
|  | S42 | S42 对方带来的编号，见过就拒 | — | 没有，借 [spring-security 的例子页](../spring-security/x8/S42-seen-once-registry.md) |
|  | S54 | S54 对方通知重发，只办一次照样回成功 | — | 没有，借 [own 的例子页](../own/x8/S54-callback-inbox.md) |
|  | S54 | S54 同一件事再提交，看上次结局定办法 | 2 | 写法一样，用 [spring-batch 的例子页](../spring-batch/x8/S54-same-business-key.md) |
| [X09 数据流图](x9/README.md) | P03 | P03 流式数据流图 | — | 没有，借 [pipeliner 的例子页](../pipeliner/x9/P03-batch-graph.md) |
| [X10 发布与下线](x10/README.md) | S55 | 协作式停止：记下请停，干活的在批与批之间自己退 | 1 | 写法一样，用 [spring-batch 的例子页](../spring-batch/x10/S55-cooperative-stop.md) |
|  | S15 | 模板发新版、下架时换启动入口 | 2 | [S15-repoint-start-entry](x10/S15-repoint-start-entry.md) |
|  | S15 | 对外入口最后开、最先关，关时交还手里占着的 | 1 | 写法一样，用 [spring-boot 的例子页](../spring-boot/x10/S15-start-last-stop-first.md) |
|  | S15 | 建好了才露面，建失败整体撤掉 | — | 没有，借 [spring 的例子页](../spring/x10/S15-build-then-publish.md) |
|  | S16 | 停机：先停取作业，在途的做完，没做完的交还 | 1 | 写法一样，用 [own 的例子页](../own/x10/S16-consumer-shutdown.md) |
|  | S16 | 停机：线程池不收新任务，限时等排队的做完 | 1 | 写法一样，用 [spring 的例子页](../spring/x10/S15-executor-lifecycle.md) |
|  | S16 | 暂停进新的，等在跑的做完，改完接着开 | — | 没有，借 [spring 的例子页](../spring/x10/S16-pause-and-drain.md) |
| [X11 异步与延后](x11/README.md) | S18 | 会签：几个人各办一份，够数就收口 | 1 | [S18-multi-instance-vote](x11/S18-multi-instance-vote.md) |
|  | S18 | 分几路同时办，全部回来才往下走 | 3 | [S18-parallel-branch-join](x11/S18-parallel-branch-join.md) |
|  | S18 | 停住等外部回音（子流程、外部系统领活、回调触发） | 3 | 写法一样，用 [spring 的例子页](../spring/x11/S18-deferred-result.md) |
|  | S18 | 耗时调用放到别的线程做，本次请求里等结果接着走 | 1 | 写法一样，用 [spring 的例子页](../spring/x11/S18-async-return-value.md) |
|  | S18 | 一大批单子切片排队处理，全部做完汇总结论 | 2 | 写法一样，用 [spring-batch 的例子页](../spring-batch/x11/S18-split-and-aggregate.md) |
|  | S19 | 事务提交后（或回滚后）才做，丢了能补 | 3 | 写法一样，用 [spring 的例子页](../spring/x11/S19-transactional-event-listener.md) |
|  | S19 | 提交后必须做到：作业同事务落库，提交后只是催一下 | 1 | 写法一样，用 [spring 的例子页](../spring/x11/S19-transactional-event-listener.md) |
|  | S19 | 一次操作里攒着，收尾时一批写下去 | 3 | 写法一样，用 [spring 的例子页](../spring/x11/S19-collect-then-process.md) |
|  | S19 | 多处登记收尾动作，在固定阶段按顺序调 | 1 | 写法一样，用 [spring 的例子页](../spring/x11/S19-before-commit-actions.md) |
|  | S19 | 推进中冒出的后续动作排队，做到清空再收尾 | 3 | 写法一样，用 [spring 的例子页](../spring/x11/S19-collect-then-process.md) |
|  | S21 | 同一张单上的事件一件件按顺序处理 | — | 没有，借 [spring 的例子页](../spring/x11/S21-ordered-delivery.md) |
|  | S21 | 同一对象短时间多次触发，合并处理一次 | — | 没有，借 [spring-boot 的例子页](../spring-boot/x11/S21-quiet-period.md) |
|  | S57 | 到点触发：时刻落库，多台认领后执行 | 6 | [S57-persisted-timer-claim](x11/S57-persisted-timer-claim.md) |
| [X12 钩子](x12/README.md) | S20 | 等外面的事：订阅落库，事情来了按关联键逐个唤醒 | 6 | [S20-persisted-subscription-wakeup](x12/S20-persisted-subscription-wakeup.md) |
|  | S20 | 发事件给几个模块，一个出错就整件事失败 | 5 | 写法一样，用 [spring 的例子页](../spring/x12/S20-application-event.md) |
|  | S20 | 每个监听者自己声明：出错要不要打断主流程 | 1 | 写法一样，用 [spring 的例子页](../spring/x12/S20-isolated-listeners.md) |
|  | S20 | 框架只给一个回调位置，开始、结束时知会一下 | 4 | 写法一样，用 [spring-cloud 的例子页](../spring-cloud/x12/S43-single-slot-compose.md) |
|  | S22 | 过几道检查，任一说不就不办 | 1 | 写法一样，用 [spring 的例子页](../spring/x12/S22-exclude-filter.md) |
|  | S22 | 全部问完，原因一次列全 | — | 没有，借 [spring 的例子页](../spring/x12/S22-collect-all.md) |
|  | S22 | 几条规则有赞成有否决，合成一个结论 | — | 没有，借 [spring-security 的例子页](../spring-security/x12/S22-allow-deny-vote.md) |
|  | S22 | 检查时占了额度，办完倒序还回去 | — | 没有，借 [spring 的例子页](../spring/x12/S22-handler-interceptor.md) |
|  | S41 | 每个操作包成命令，事务、日志、重试一层套一层 | 1 | 写法一样，用 [spring 的例子页](../spring/x12/S41-web-filter-chain.md) |
|  | S41 | 所有用户代码经同一个入口调用，在那里插审计权限 | 1 | 写法一样，用 [spring-boot 的例子页](../spring-boot/x12/S41-layers-from-list.md) |
|  | S43 | 节点或配置上挂一个回调，改框架备好的对象 | 3 | 写法一样，用 [spring-cloud 的例子页](../spring-cloud/x12/S43-single-slot-compose.md) |
|  | S43 | 几个扩展按清单次序改同一个对象 | 3 | 写法一样，用 [spring 的例子页](../spring/x12/S43-mutate-in-place.md) |
|  | S43 | 先给缺省实现，再让各方接着改 | 1 | 写法一样，用 [spring-boot 的例子页](../spring-boot/x12/S43-defaults-first-user-last.md) |
| [X13 限额与流控](x13/README.md) | S48 | 同一张单子同一时刻只许跑一个后台作业 | 1 | [S48-exclusive-lock-per-instance](x13/S48-exclusive-lock-per-instance.md) |
|  | S48 | 部署了好几台，同名的事同一时刻只许一台做 | 1 | 写法一样，用 [spring-cloud 的例子页](../spring-cloud/x13/S48-one-per-name.md) |
|  | S48 | 一个待办只让一个人认领 | 1 | 写法一样，用 [flowable 的例子页](../flowable/x8/P02-entry-guard-by-state.md) |
|  | S48 | 限同时在跑几个：占上才做，做完就还 | 1 | 写法一样，用 [spring 的例子页](../spring/x13/S48-concurrency-throttle.md) |
|  | S48 | 发出去没回音的最多 N 个，应答回来才放名额 | — | 没有，借 [spring-batch 的例子页](../spring-batch/x13/S48-in-flight-until-reply.md) |
|  | S48 | 同一账号最多几个同时在线 | — | 没有，借 [spring-security 的例子页](../spring-security/x13/S48-concurrent-session-limit.md) |
|  | S27 | 队列剩多少位置，就只去取多少 | 1 | [S27-fetch-by-remaining-capacity](x13/S27-fetch-by-remaining-capacity.md) |
|  | S27 | 队列满了由提交的人自己做 | 1 | [S27-fetch-by-remaining-capacity](x13/S27-fetch-by-remaining-capacity.md) |
|  | S49 | 单次设死上限，超了整次失败 | 2 | 写法一样，用 [spring-cloud 的例子页](../spring-cloud/x13/S49-input-size-cap.md) |
|  | S47 | 一段时间内最多几次 | — | 没有，借 [own 的例子页](../own/x13/S47-rate-limit.md) |
|  | S26 | S26 层级配额记账 | — | 没有，照规格卡 |
|  | S25 | S25 约束聚合 | — | 没有，照规格卡 |
|  | S51 | S51 按权重分配 | — | 没有，照规格卡 |
| [X14 上下文契约](x14/README.md) | S31 | 进门绑好上下文，用时取不到就报错 | 1 | 写法一样，用 [spring 的例子页](../spring/x14/S31-bound-context.md) |
|  | S31 | 调用前提是「已经拿着那把锁」 | 1 | 没有，照规格卡 |
|  | S31 | 声明「必须在事务里 / 不许在事务里」 | — | 没有，借 [spring 的例子页](../spring/x14/S31-transaction-required.md) |
| [X15 恢复与对账](x15/README.md) | S33 | 和业务改动一起写一行作业，提交后后台做，做完删行 | 4 | [S33-job-row-in-same-transaction](x15/S33-job-row-in-same-transaction.md) |
|  | S33 | 先冻结并记下「要发」，结果查清才定论 | — | 没有，借 [own 的例子页](../own/x15/S33-bank-payout.md) |
|  | S34 | S34 待办标记与重做 | — | 没有，照规格卡 |
|  | S35 | 启动时把落库的登记或标记对齐到配置 | 2 | 写法一样，用 [spring 的例子页](../spring/x15/S35-scheduler-registration.md) |
|  | S35 | 清到没有匹配项为止：每次按现状查出剩下的来删 | 2 | 写法一样，用 [spring 的例子页](../spring/x15/S35-scheduler-registration.md) |
|  | S53 | 库表按版本一级级升，记下升到第几级 | 1 | 写法一样，用 [spring-batch 的例子页](../spring-batch/x15/S53-skip-finished-steps.md) |
|  | S53 | 批量处理一批单子，每批提交时一起存位置 | — | 没有，借 [spring-batch 的例子页](../spring-batch/x15/S53-checkpoint-per-chunk.md) |
|  | S53 | 按唯一排序键续页，记最后一个键 | — | 没有，借 [spring-batch 的例子页](../spring-batch/x15/S53-resume-by-sort-key.md) |
| [X16 期限与心跳](x16/README.md) | S36 | 停在一步等人办，挂期限，到点走另一条路 | 1 | [S36-deadline-on-waiting-step](x16/S36-deadline-on-waiting-step.md) |
|  | S36 | 到点主动出面，完成和超时只认先到的 | — | 没有，借 [spring 的例子页](../spring/x16/S36-async-timeout.md) |
|  | S36 | 隔一会儿问一次，直到好了或到期 | — | 没有，借 [spring-boot 的例子页](../spring-boot/x16/S36-poll-until-deadline.md) |
|  | S36 | 调下游挂时限，到点掐断给固定结果 | — | 没有，借 [spring-cloud 的例子页](../spring-cloud/x16/S36-timeout-per-route.md) |
|  | S36 | 阻塞调用没有超时参数，看门狗到点关连接 | — | 没有，借 [spring-boot 的例子页](../spring-boot/x16/S36-watchdog-for-blocking-call.md) |
|  | S36 | 整件事一个总时限，每一步只用剩下的时间 | — | 没有，照规格卡 |
|  | S36 | 一批事情限时做完，到点不再等 | — | 没有，照规格卡 |
|  | S37 | 取活时写下谁取的、何时过期，过期放回 | 1 | [S37-claim-with-expiry-and-reset](x16/S37-claim-with-expiry-and-reset.md) |
|  | S37 | 常驻进程里选一台当主，续不上就停手 | — | 没有，借 [spring-cloud 的例子页](../spring-cloud/x16/S37-hold-leadership.md) |
|  | S37 | 登记后定时续约，丢了补登记或停手 | — | 没有，借 [spring-cloud 的例子页](../spring-cloud/x16/S37-register-and-renew.md) |
|  | S37 | 定时探活，探不通就摘下 | — | 没有，借 [spring-cloud 的例子页](../spring-cloud/x16/S37-active-probe.md) |
|  | S37 | 定时巡检，过期就收回 | — | 没有，借 [spring 的例子页](../spring/x16/S37-session-heartbeat.md) |
|  | S37 | 用到时查过期，顺带清扫 | — | 没有，借 [spring 的例子页](../spring/x16/S37-lazy-expiry.md) |
|  | S37 | 长连接两头互发心跳 | — | 没有，照规格卡 |
|  | S56 | 交结果时只认当前持有者 | 1 | [S56-result-only-from-current-holder](x16/S56-result-only-from-current-holder.md) |
| [X17 缓存与失效](x17/README.md) | S38 | 本机没有就按编号取来建一份，同一份只建一次 | 2 | 写法一样，用 [spring 的例子页](../spring/x17/S38-cache-get-loader.md) |
|  | S38 | 一次处理里整批读一次，处理完丢掉 | 2 | 写法一样，用 [spring-cloud 的例子页](../spring-cloud/x17/S38-batch-per-run.md) |
|  | S38 | 不会变的解析结果算一次记着 | 1 | 写法一样，用 [spring 的例子页](../spring/x17/S38-derived-table.md) |
|  | S39 | 改数据的接口写完后删对应缓存 | 1 | 写法一样，用 [spring 的例子页](../spring/x17/S38-load-and-evict.md) |
|  | S40 | 用之前比版本号，变了才重读 | 1 | 写法一样，用 [spring 的例子页](../spring/x17/S40-message-reload.md) |

<!-- /gen -->

## 可以改规格卡的地方

这一批**没有动 `shapes/` 里的规格卡，也没有立新卡**。下面是清点、复核、写页、试写时看到的卡上的缺口，按 [METHOD.md](../METHOD.md) 的规矩记在这里。2026-12-29 定的口径：没有特别硬的理由不往卡上补，所以下面各条只留作记录，卡没有跟着改；「建议」一栏是当时的想法，不是待办。

| 哪张卡 | 看到了什么 | 建议 |
|---|---|---|
| [S18 请求对象与完成回调](../../shapes/S18-request-completion.md) | 网关汇合时份数是流程图上的入线条数，到达只数个数。卡上要求每份有名字，没有说只有个数时怎么防同一路到两次 | 加一条：份数由静态结构给、到达只计数的，要按来路去重，或者改成认名字 |
| S18 | 包容网关的收口条件是现算的：「还能走到这里的份数为零」。卡上的收口条件都是事先定好的数（全部、够几份），没有「现算」这一种，也没有说什么时候重新算 | 加一种收口条件：现算的条件，写明在哪些时刻复查（每份到达、有份被撤掉、有份走了别的路） |
| S18 | 多实例进行中可以加一份、减一份，同时改总数。卡上清单在切分时定死。实例 Z12-11 因此留在[对不上的](out.md)里 | 加一条：收口之前增删份，要和计数同一个事务，增删以后立即重新判一次收口 |
| S18 和 [S14](../../shapes/S14-deferred-readiness.md) | 两张卡的第 1 节都认领了「汇合」，没有写边界；P02 的卡里也提到并行会签 | 写明边界：一次性放行、放行以后不再拆的归 S18；汇合出来的整体还会因为某一路撤回而拆掉的归 S14 |
| [S57 按时刻表触发](../../shapes/S57-schedule-trigger.md) | 卡的固定流程第 5 步是先推进下一次、再派发这一次。这个框架是执行成功以后才在同一个事务里排下一次。六条实例里，规则 R1、R2、R10 和「认领带租期、过期接手」有实例；R3、R4（错过了几次、怎么处置）、R12、R13（运行键、计划时刻）没有实例 | 2026-12-29 定：卡保持现状，第 5 步不改。逐条对照见下面一段 |
| [S37 心跳与租约](../../shapes/S37-heartbeat-lease.md) | 作业的锁是一次性的：取的时候写一个过期时刻，之后不续。卡上只写了续约的租约 | 加一条约束：不续约的锁，时长必须大于最长执行时间，否则持有者还在做就被别人接手 |
| [S56 代次隔离](../../shapes/S56-generation-fencing.md) | 卡把「身份名单」也算作号的一种，但 R1（号只增不减）、R17 只对数字号说得通。外部工作者交结果时比的是工作者名字 | 写明名字能不能当号：名字可以复用，同一个名字先后两次认领分不出来 |
| [S02 具名注册表](../../shapes/S02-registry-match-table.md) | R4 要求键重复登记时拒绝。这个框架的几张表（作业处理器、解析处理器、函数代理）是后登记的盖掉先登记的，使用者靠这个换掉内置实现 | 写明「有意覆盖」算不算一种合法做法，算的话要求显式声明 |
| [S08 可逆步骤梯](../../shapes/S08-reversible-step-ladder.md)、[S09](../../shapes/S09-scoped-resource.md) | 补偿订阅是「办成一步记一条，以后有人要求时才倒着撤」。S08 要事先列好的步骤表、失败自动撤；S09 是作用域结束一定撤。这种写法两头都只对上一半 | S08 加一种用法：撤销登记落库、由显式的请求触发，或者写明它归谁 |
| [S03 可切换策略](../../shapes/S03-switchable-policy.md)、[S01](../../shapes/S01-ops-table.md) | S03 第 1 节末尾说「只有一个位置、只带一个实现、没有挑的规则」算 S01。这一批有 5 条按这句话从 S03 改到了 S01，但它们也不像 S01 的「多个实现者各填一张表」，只能判部分 | 给「单个可替换的位置」一个明确的归处 |

试写的人只凭文档写题时另外指出的卡上缺口（两轮合在一起，同样只记不改）：

| 哪张卡 | 看到了什么 |
|---|---|
| S18 | 硬规则要求超时的份记「未知」再查。业务明确说「到时限按拒绝处理」时能不能直接定案，卡上没有写选用条件（落地草图里用了「按失败收口」，硬规则没讲什么时候可以用）。第 2 节「一票否决用『全部』」这句容易读成不能提前否决。硬规则 1 要求每个种类都带超时：几份并行、只有整单一个截止时刻时算不算满足，没有说 |
| [S36 请求期限](../../shapes/S36-request-deadline.md) | 第 1 节把「审批单 48 小时没人处理自动升级给上级」列为适用，又在不适用里说「到期的处置是固定的、没有扩展点的不是本卡」，两句对不上。逐级升级时总时限按每一级算还是按整条链算，没有讲。处置只是一次本库事务时，处置时限和总时限要不要单独配，没有讲。到期的收尾动作自己失败了怎么办，没有讲。「期限要落盘」只在「落地时要定的事」里有一行，硬规则和验收办法里没有，照硬规则自查，内存定时器能过关。第 2 节写「五个数」要算得拢，硬规则 4 写「四个数」 |
| [S13 乐观重试环](../../shapes/S13-optimistic-retry.md) | 落地草图的循环体没有「业务上不成立（库存不够）就直接返回」的出口，硬规则只分了冲突和真实失败。提交了但结果不明怎么办没有讲。不变量（不能扣成负数）要不要写进提交条件没有提。「次数要落盘」没有区分有人当场等结果的请求。草图里版本号和数据分两次读，没有说次序；中间结果挂在上下文上靠冲突回调清，比放局部变量容易带进下一轮 |
| S56 | 没有「旧的一方把产物写在库外」这一类（往对象存储、文件系统写大文件）：下游不认号的几种兜底都是针对短信、支付这类动作的 |
| S37 | 硬规则 1「期限和过期判断只放在引擎里」和硬规则 10「持有者按自己的钟判断」初看像冲突；业务自己写、没有引擎时谁算引擎没有说。「几台机器抢一张任务表」这种站位没有直接的写法：认领、计次、收回后换号要从「等对方来续」和「自己去续」两套里各拼一部分。续约正常但活其实卡死，卡上没有总时长和无进展的上限 |
| S08 | R2「撤销不得失败」和业务上「撤不掉就记下来转人工」表面冲突，R2 没有写落地时的例外。「先记后做」「回退标记落盘」只在「落地时要定的事」里，没有进第 3 节的规则表，第 7 节的硬规则和验收办法里也没有，只按第 7 节写会写出扛不住重启的实现。第 5 节的草图是纯内存的，没有指到带账本的写法 |
| [S33 意图日志与重放](../../shapes/S33-intent-log-replay.md) | 「从来没有发出去过」的意图和「发了、结果不明」的意图没有区分：下游停机超过对方的保留期以后，两种都只能转人工。转人工以后人处理完怎么放回、年龄从哪算，没有讲。硬规则 3 要每种类型登记五个函数，和落地时实际要定的那一组（调用、查证、保留期、时限）怎么对应，没有讲 |
| S57 | 「错过阈值要大于认领租期加扫描间隔」在认领和推进同一个事务的次序下怎么算，读不出来。规则有两套编号（第 3 节 R1 到 R13、第 7 节硬规则 1 到 14），正文里还混着别的卡的编号 |
| [S48 并发名额](../../shapes/S48-concurrency-permits.md) | 硬规则 4 写「名额已满抛专门的异常」。占不到是常态、要放回稍后再试的场合，用返回值表示没占到更顺，卡上没有说这种算不算合规 |
| 几张长卡 | S18、S37 一张卡的篇幅一次读不完，试写的人只能搜着读。常见的小题（三个回调汇合、领活带过期）缺一个短的入口 |

**S57 逐条对照。** 这是 S57 立卡以后第一次有成批的框架实例（定时器作业 6 条）。对得上的：到点时刻落库；多台机器靠条件更新认领，同一个到点只有一台拿到；认领带过期时刻，持有者死了由巡检放回；任务做完以后才算下一次。对不上的：停机期间错过了几个点不计数，开机以后按当前时间算下一次，错过的并成一次；错过和重叠的办法不能声明；一次运行没有键，也不带计划时刻；时区取机器的；失败重试用完进死信以后，后面的周期点不再有；取到点的定时器不排序。例子页 [定时作业落库](x11/S57-persisted-timer-claim.md)的规则和骨架是按规格卡写的，框架的做法写在「和规格卡不一样的地方」。

候选页这一批动了 8 处，都没有升格：C28（版本共存）补了这个框架的三条一手实例；C35（号段发号）补了半条；C38（一次性到点）补了定时器的撤销和改期；另有 C27、C30、C32 补了别处的旁证，新记 C39、C40 两条（出自对 agent 框架的侦察，不是这一批）。

## 没找到的

第二遍对每个没有实例的变体专门又找了一遍。结论和最接近的位置：

<!-- gen:empty -->

- **S24 操作定义表（Operation Definition Table）**（[X03 表驱动](x3/README.md)）：搜了自定义注解（0 处）、带构造参数的枚举、名字到 Command/Operation/Handler 的 Map、权限与前置相关方法名、CommandConfig。五个模块里没有「一行一个对外操作、行里声明权限/前置/参数规格、唯一分发器按行检查」的表。最像的是 DefaultJobManager.java:548-554 按作业类型从 Map 取 JobHandler 执行（行里只有处理器，没有声明属性，已按插件记）；操作的前置由继承基类写在代码里（NeedsActiveExecutionCmd.java:45-55）。差在声明属性列。结论：没有。
- **S06 能力协商与回退（Capability Negotiation + Fallback）**（[X04 对接](x4/README.md)）：没有。搜了 supports/capable/canXxx、可选接口 instanceof、按数据库类型分支、fallback、批量插入开关、缓存与只读开关。最像的是 JSR223FlowableScriptEngine.java:92（工厂自报 THREADING，没有就不缓存）和 DbSqlSession.java:522（不能批量就逐行插）；差的是由接入方声明一组能力、框架求交集再按结果走通用兜底：前者只有一个开关，后者清单是框架自己登记的。
- **S29 可扩展接口契约（Extensible Interface Contract）**（[X04 对接](x4/README.md)）：主归属没有新增。搜了版本比较、改名表、@Deprecated、未知字段处理、序列化号、按字段有无读 JSON。已有 Z01-06、Z24-03 在 also 里标了 X04/S29。最像的是 TimerEventHandler.java:50-63（老的裸字符串配置仍能读）；差在没有版本号或大小、没有对不认识内容的拒绝或忽略约定、没有登记扩展的位置。
- **S10 三段式协商（Three-phase Negotiation）**（[X06 先验后提交](x6/README.md)）：搜了 can*/accept/allow/veto、reserve/confirm/tentative/pending、commit/rollback/TransactionState、关闭监听器与 JTA Synchronization、prepare*。需要的三样是：多个参与方逐个表态、全过才逐个做、被拒时只对已同意的取消。最像的是 modules/flowable-engine-common/src/main/java/org/flowable/common/engine/impl/interceptor/CommandContext.java:71-96 的关闭监听器（closing 可抛异常让命令失败，closeFailure 发给全部监听器）和部署换租户的 prepareMerge/finalizeMerge；差在没有预留、没有「取消已同意者」。没有实例。
- **S34 待办标记与重做（Dirty Mark and Redo）**（[X15 恢复与对账](x15/README.md)）：搜了 recover/restart、reset/unlock/unacquire、dirty/inProgress、cleanup/orphan/stale、启动挂钩、checkpoint/reconcile。需要的是：动手前落一个不带进度的记号、做完清掉、启动或超龄时扫剩下的、对每个做同一种重做。最像的是作业锁：认领时写 LOCK_OWNER_，起线程前按持有者名归还（modules/flowable-job-service/src/main/java/org/flowable/job/service/impl/asyncexecutor/DefaultAsyncJobExecutor.java:110-112），过期的由复位线程放回。差在：记号就是带处理器类型和配置的作业行，重做按类型分派（已记 Z28-08、Z27-10）；持有者名默认随机，启动那次认不出上次的锁。脏检查（DbSqlSession）只在内存。没有单独实例。
- **S12 升级阶梯（Escalation Ladder）**（[X07 重试与升级](x7/README.md)）：搜了 escalat、fallback、逐级换手段的几种写法（打开 EscalationPropagation、DefaultAsyncTaskInvoker、ReflectUtil.loadClass）。没有。最像的是 ReflectUtil.java:59-80 依次换三个类加载器直到加载成功（已记为 Z25-11 认领链）：每一步只是换一个查找者，没有按代价递增、准入条件和总时限；作业失败路径（JobRetryCmd）是同一手段重试后进死信，只有一级手段。
- **S45 熔断与回退（Circuit Breaker）**（[X07 重试与升级](x7/README.md)）：搜了 circuit、breaker、consecutive、failureCount、unavailable、disabledUntil 等，账外零命中；另看了 reject、fallback 命中。没有。最像的是 DefaultAsyncTaskInvoker.java:41 拒收后改在当前线程执行：缺按下游累计失败、打开一段时间不调、半开试探三样。
- **S42 一次性凭据（One-Time Credential）**（[X08 状态机](x8/README.md)）：搜了 token、nonce、ticket、secret、one-time、lockOwner 比对、过期时刻、订阅删除、关联号。没有：账外没有任何发凭据再核销的代码。最像的是 AbstractExternalWorkerJobCmd.java:73-95（作业号加 workerId 核对后交结果，作业随即离开外部队列，第二次查不到）：缺发给特定持有者的一次性秘密、用时判过期和第二次来的处置，workerId 是调用方自报的名字。事件订阅（MessageEventReceivedCmd.java:79-87）同样只有存在性检查。
- **P03 pipeliner 流式数据流图**（[X09 数据流图](x9/README.md)）：没有。P03 要有：声明出来的节点和连线、登记时整体校验、数据分批沿连线流动、节点只写一批怎么处理、节点间有界队列与背压。搜了响应式算子、pipeline/upstream/downstream、按块读写接口、阻塞队列与水位、分段切列表、图的节点和边、批量与汇总。最像的三处：AcquireAsyncJobsDueRunnable.java:151（有界队列加背压，但只有一段、没有图）；ContinueProcessOperation.java:308（有声明的图，但一次一个令牌、不分批、节点间没有队列）；ComputeDeleteHistoricProcessInstanceIdsJobHandler.java:119（两段接力处理分片，但段写死、没有背压）。流程图的部署校验在本次范围外的模块。
- **S21 事件位与单消费者（Event Bits + Single Consumer）**（[X11 异步与延后](x11/README.md)）：没有。按规格卡第 1、2 节逐样找：对象上的事件区加唤醒、同一对象唯一消费者、一次取走全部待办、处理前重读、停机次序。搜了 exclusive/lockProcessInstance、synchronized/BlockingQueue/Queue、wait/notifyAll/AtomicBoolean、createAsyncJob。「同一流程实例同一时刻只跑一个作业」不算：ExecuteAsyncRunnable.java:115-121 加 DefaultInternalJobManager.java:206 是给实例行写锁时间的互斥，只管独占的异步作业，作业由通用线程池从作业表取，拿不到锁就放回；触发、完成任务等接口不经它，直接改实例。缺事件区、缺专属消费者、缺合并与次序，维持记在 X13/S48（Z27-14），不加 also。最像 S21 的是异步设变量（SetAsyncVariablesJobHandler.java:44-54，一次取走全部暂存行），差在事件只有一种、没有扩展点。议程（Z06-01）和变量监听合并（Z06-10）都在一条命令一个线程内，是 S19。
- **S25 约束聚合（Constraint Aggregation）**（[X13 限额与流控](x13/README.md)）：要的是：多方对同一个量各自长期登记要求、可撤、框架按合并函数算生效值、变了才通知。搜了 isAtLeast、Math.min/max、strictest、maxAllowed。最像 AcquireJobsCmd.java:50 对剩余容量和单次上限取小，以及 DefaultHistoryConfigurationSettings.java:126 的历史级别判定；差在没有请求句柄、登记撤销和聚合容器。没有。
- **S26 层级配额记账（Hierarchical Charge）**（[X13 限额与流控](x13/README.md)）：要的是：带父节点的额度树、从叶到根逐级记账、超限退回、归还。搜了 quota、parent 级上限、tenant 上限、AtomicLong、计数字段。最像 CountingExecutionEntity.java:28 的关联实体计数（Z15-07），差在没有上限、不逐级上记。没有。
- **S47 按键限速（Rate Limit）**（[X13 限额与流控](x13/README.md)）：要的是：按键的额度记录、按时间补回、判和扣一步、超了拒或延后。搜了 RateLimit、TokenBucket、tokens、permit、minInterval、lastExecut、per second。最像 LockManagerImpl.java:76 按 lockPollRate 睡一段再抢锁，差在没有键、没有额度、不记次数。没有。
- **S51 按权重分配（Weighted Share）**（[X13 限额与流控](x13/README.md)）：要的是：各方权重表、校验、按比例选一方。搜了 weight、percent、roundRobin、proportion、多租户执行器。最像 SharedExecutorServiceAsyncExecutor.java:80 按租户各起取数线程、共用执行池，差在没有权重和按比例选择。没有。

<!-- /gen -->

## 可信到什么程度

每一步换人做，记录都在 [data/](data/)。

| 步骤 | 做了什么 | 结果 |
|---|---|---|
| 清点 | 28 个分区，1577 个文件逐个入账：1467 个读了全文，110 个只看了签名 | 319 条机制 |
| 按构形复核 | 另一批人横着看全部五个模块，23 个单元、117 个搜索式补漏 | 补进 3 条，合并 93 条，删 5 条，留下 224 条 |
| 主持人裁定 | 复核者之间说法不一的、归类牵涉几张卡的，主持人对着规格卡裁定 30 条 | 落库订阅一组归 S20，作业行一组归 S33，汇合一组归 S18，都判部分 |
| 第二遍逐条核对 | 第三批人每条回源码核对归类和说明，13 个单元 | 229 个判定：对 143，改说明 73，换归类或贴合度 7，删 6（其中 5 条是确认第一遍的删除） |
| 第二遍找漏 | 按构形在全部源码里搜 225 个搜索式，16 个单元；只看了签名的文件抽 36 个换人读了全文 | 搜出 2 条，补查后收 1 条、不收 1 条；另给 7 条加了次要归属；重读的文件没有漏掉的机制，有 1 处账本记错 |
| 补查 | 第二遍里各方说法不一的 10 条，再换人回源码裁 | 改归 8 条（5 条从 S03 到 S01，1 条从对不上改进 S15，1 条从合并里拆出来，1 条新收），维持 2 条；主持人把其中 6 条的贴合度按同类条目的尺度记成部分 |
| 固定流程贴全 | 第四批人按环节给每张卡片逐步贴源码，11 个单元 | 201 张卡片，1059 步；64 张有环节确实不存在，卡片上写了原因；指出 5 处说明写错，主持人回源码核实后都改了 |
| 例子页和选型行 | 作者写，另一人核对说明文字和骨架 | 见下 |
| 试写 | 只凭文档写 8 道业务题 | 见下 |

最后是 **224 条：贴合 48，部分 153，对不上 23**。

读的时候请记住这些限度：

- **源码都是静态阅读**，没有构建和运行。页面上标「推断」的，用之前要自己验证。
- **卡片里不评价框架自己的缺陷。** 有些行为和直觉不一样，卡片只写「它这样做，所以自己写的时候该怎么做」。用 Flowable 本身时，汇合、超时、重试、接手、迁移每一条都要写测试确认。
- **只看了流程引擎这条线的五个模块。** 一条流程常常跨到没看的模块里（变量、任务、事件订阅、批处理各服务），卡片上这类环节写的是「在范围以外」，没有贴代码；案例引擎、决策引擎里的同类机制没有清点。
- **第二遍找漏时，多数单元只看了搜索命中处前后几行，没有读完整个方法。** 「没找到」的结论因此比前几批弱，零星的遗漏还会有。
- **只看了签名的 110 个文件只抽了 36 个换人重读。** 账本里记成没有机制的文件有 254 个（值对象 140、工具 41、胶水 38、基类 15、异常 10、其余 10），没有换人重读。
- **第二遍改的 73 处说明没有再逐条复核。** 固定流程那一步顺带看过其中一部分，查出 5 处。
- **S57、S56、S53 的卡是上一批刚写的。** 拿这个框架去对，差的那几条多数是卡上迁移新增的要求，不能说明框架做得不对，也不能说明卡写得不对，只说明两边还没有互相印证。
- **清点、复核、写页都由同一档模型完成**，会犯同类的错。
- **脚本保证的**是：文件都入了账、位置真实、源码块逐字一致、骨架能编译、每条规则在骨架里有标注。归类对不对、规则是不是真做到了，脚本保证不了。
- **「贴合」和「部分」有主观成分**，相差一两条不必当真。这一批里尺度最松的是 X01：接口位置只带一种实现的，主持人统一记成部分。

### 例子页和选型行的核对

写页的人不核对自己写的页。核对的人要回源码找依据，要把骨架抄出来真编译、真运行，还要专门想「照抄会出什么事」。

| 轮次 | 页 | 查了多少条说法 | 改了多少条 | 骨架改了多少处 |
|---|---:|---:|---:|---:|
| 第一轮：全部例子页 | 18 | 444 | 62 | 83 |
| 第一轮试写以后改过的页（`h1` 到 `h5`） | 10 | 158 | 22 | 17 |
| 第二轮试写以后改过的页（`n1` 到 `n4`，只查改动的地方） | 10 | 74 | 13 | 11 |

17 个选型行文件另拿 97 句需求试过，改了 30 处措辞，挪了 1 条实例。记录在 [data/check/](data/check/)。后两行是试写以后的复核，查出来的写在下面「试写」一节。核对的人把每页骨架都真跑了一遍（每页十几到一百多个用例，多数页有多线程的用例），下面这些是第一轮跑出来或对着源码查出来的，已经改掉：

- **把框架的缺省行为写反了。** [会签](x11/S18-multi-instance-vote.md)原来写「每办完一份先锁上层」。缺省配置是走异步离开、不锁，靠一个排他的作业事后补判；关掉开关才锁。条目卡片 `Z15-05` 上同一句话也改了。
- **同一份能记两次。** [并行分支汇合](x11/S18-parallel-branch-join.md)的骨架允许同一个外层份名下挂两个里层的组，用例实测能凑出提前放行。改成拒绝。
- **到点和办完撞在一起时认错了人。** [挂期限](x16/S36-deadline-on-waiting-step.md)的骨架里，扫描线程刚认领到点、人正好点了通过，会回「已处理」而实际没有处理（1000 次并发里出现 61 次）。改成重读以后再试一次。
- **一件出错挡住后面所有的。** 会签和汇合的超时扫描、挂期限的到点扫描、[作业行](x15/S33-job-row-in-same-transaction.md)的告警，原来都是一个抛错整轮中断。都改成逐件接住、记下来、接着做下一件。
- **进了死信的任务又被做了一遍。** [死信与挪回](x7/S46-dead-letter-and-move-back.md)的骨架里，已经进死信表的任务再排一次会重新建任务、照样付款。改成先查死信表。
- **租约续不完。** [过期放回](x16/S37-claim-with-expiry-and-reset.md)的骨架里，处理器抛 `Error` 以后续约线程还在续，作业永远放不回去；本地已经判定停手以后，迟到的一次续约还能让租约复活。两处都改了。
- **撤掉的订阅又生效了。** [订阅落库](x12/S20-persisted-subscription-wakeup.md)的骨架里，订阅撤掉以后重复调「开始等」，旧的付款事件会被再办一次；撤销还能把已付款的单改成已取消；事情比订阅先到时唤醒的次序是反的。都改了。
- **规则只挂了注释。** [事务外做](x5/P01-outside-then-inside-transaction.md)的规则 7（外面做成了、里面落不了要撤回）原来没有撤回的代码；[补偿登记](x5/S08-compensation-by-subscription.md)的「撤不掉转人工」原来只在返回值里，没有落账；[规则表](x3/S23-exception-to-error-code.md)的「每行要有一个用例」没有落实，表里放得进永远不会命中的行。都补上了。
- **算术错。** [按空位取](x13/S27-fetch-by-remaining-capacity.md)原来说「停线等于容量也行」，和规格卡的约束不符，改成「停线加带入量不超过容量、恢复线加带入量不超过停线」；认领期限的公式用了整除，容量 10、8 个线程时少算一倍，改成向上取整。[定时作业](x11/S57-persisted-timer-claim.md)算队列长度时把正在跑的也算了进去，积压时会跳掉一个账期。
- **照抄跑不起来。** [进门先查状态](x8/P02-entry-guard-by-state.md)原来只有存储接口、没有实现，传空用户还能审批没人认领的单；[换启动入口](x10/S15-repoint-start-entry.md)没有办结单据的方法，下架的版本永远删不掉；[指名实现](x1/S01-delegate-named-in-definition.md)能执行没发布过的定义，发布以后还能改节点的出口。都补上了。
- **对框架行为的说法写宽了。** 62 条里约一半是这一类：例如「异步执行器缺省关」只对引擎自身成立；「删订阅和处理在同一个事务」在处理活动标了异步时不成立；「活动号写错不报错」实际在部署校验时就被拦下。都按源码改成了带条件的说法。

没有跑到的：都没有连真的数据库，行锁、死锁、事务回滚是内存里的替身；没有起过多台机器；定时循环、夏令时、强杀进程没有跑。每页自己写明了跑了几个用例、哪几条规则没有跑到。

### 试写

出 8 道业务题，每道换一个没参与过的人，只给他仓库入口，看他多久找到页、照着写出来的代码对不对。改完文档再换 8 个人做同样的题。题目在 [TRIAL_TASK.md](../TRIAL_TASK.md)（E1 到 E8），产出在 [data/audit/trial/](data/audit/trial/)。

| 题 | 第一轮：第几个文件到要用的页 | 第二轮 | 第二轮的代码 |
|---|---|---|---|
| E1 汇款同时过三项检查，全过才放行，一项拒绝立刻结束 | 第 4 个。没有「全过才放行、一个拒绝立刻结束」的现成写法：会签页写的是够几个同意，选型页的「别用的时候」还把人往并行汇合页带，那一页要等全部回来 | 第 3 个 | 编译通过；主路径、重复回调、拒绝、超时、重试、转人工和 300 轮并发都跑过 |
| E2 每周一 8 点发周报，4 台只许一台发 | 第 4 个，中间白开了 spring-cloud 的入口。骨架失败以后立刻又被认领，几次重试一瞬间用完；扫描和执行在同一个线程 | 第 4 个，同样多开了一个入口 | 编译通过；三种错过办法、租期内不抢、宕机后接手只发剩下的、两种重叠办法共 7 项都跑过 |
| E3 工单 4 小时升主管，再 2 小时升经理 | 第 3 个。骨架各级共用一个期限，写不出先 4 小时再 2 小时，升到头怎么办也没有 | 第 3 个 | 编译通过；1016 项断言，含办理和扫描对撞 500 轮 |
| E4 转码任务领走以后机器死了要接手，旧机器晚到的结果要拒 | 第 4、5 个。两页骨架对不上：过期放回那页收回时不换号，和另一页的第 1 条规则相反；两小时的长任务、产物写在库外都没有写法 | 第 3、4 个，入口页的合用表直接给了两页和谁作底 | 编译通过；9 个检查点都过 |
| E5 两个订单同时扣同一个商品的库存 | 第 5 个。照路由走到规格卡就断了，靠全库搜索才找到页；页面的重试环绑死在审批这一种业务上 | 第 4 个，路由通了 | 编译通过；9 项检查都过 |
| E6 下单成功以后出库指令必须送到 | 第 4 个，两个入口都开了。骨架失败 8 次就转人工，退避加起来几分钟，下游停一会儿就全部进人工 | 第 3 个 | 编译通过；5 项检查都过 |
| E7 开户三步，后面失败把前面的倒着撤掉 | 第 3 个。账本是一个直接改字段的具体类；「带租约认领以后再撤」只写在注释里；重启以后谁接着撤没有骨架 | 第 4 个，多看了一页选型 | 编译通过；正常办理、倒序撤销、撤不掉转人工后重撤、17 个中断点恢复都跑过 |
| E8 同一张保单同时只跑一个后台任务，机器挂了要放出来 | 第 3 个，又开了第二页。两页接口对不上；机器挂了以后占位能放出来，那件活本身没人放回；失败次数什么时候记，三页三种说法 | 第 3、4 个 | 编译通过；主路径、假死的机器被接手、旧结果被拒都跑过 |

不算任务书本身，从 `archs/README.md` 数起。数据库、下游系统、定时线程都是内存里的替身，没有接真的，没有真杀进程。

两轮每道题都找到了该照的页，代码都能编译。第一轮的问题集中在三处：路由有一处走不通（扣库存走到规格卡就断了）；常见的需求换一个说法就没有现成的写法（全过才放行、各级期限不同、两小时的长任务）；一道题常常要两三页一起用，几页的骨架各自完整却对不上，同一件事（收回时换不换号、失败次数什么时候记）说法不一。

第一轮后改的（11 页，其中并行汇合页只改了开头的指路，死信页只改了一处说法）：

- **路由**。前五批的选型页里，乐观重试、代次隔离、按时刻表触发、按空位取这四种写法原来只指到规格卡，现在指到这一批的例子页（18 行，见上面「细分成了哪些写法」开头）。总入口的分类表加了「几路结果到齐再放行」「提交以后必须送到的通知」「同一张单子的后台任务互斥」「两个人同时改同一条」。本批入口页加了「全过才放行」一行，合用表加了三组。
- [会签](x11/S18-multi-instance-vote.md)：收口条件从「够几个同意」改成业务给的一个判断，看已到的各份结果回答通过、否决还是接着等；自带「够几份」和「全部同意、一票立即否决」两种。加了外部系统回调的入口：重复的、收口以后晚到的、查不到单的都回成功。对方出错算不算到达，装配时必须明说。到时限按拒绝处理的写法和它的前提写进了页面。
- [期限](x16/S36-deadline-on-waiting-step.md)：每一级配自己的期限；到点的动作是固定的转上级时，哪几条规则还要守列成了表；转交写不进去隔一阵再试，试到上限就停止计时并告警，修好以后人工放回。
- [撤销](x5/S08-compensation-by-subscription.md)：账本改成接口加内存实现，接口上写明哪几步在同一个事务里；撤之前带租约认领并核对持有者；加了恢复扫描和撤销轮数上限；每一步拿回来的编号落账，传给后面的步骤和它自己的撤销；「失败当场撤」和「事后有人要求才撤」是同一套登记、两种触发，写成了表。
- [定时任务](x11/S57-persisted-timer-claim.md)：扫描和执行分开；失败以后退避、有次数上限，用完记失败并告警，下一个周期照排；错过和重叠做成声明项，取值写全；加了第二块骨架：一次运行里给很多对象各做一件事，去重键细到每个对象，接手以后跳过已做的。
- [过期放回](x16/S37-claim-with-expiry-and-reset.md)、[只认当前持有者](x16/S56-result-only-from-current-holder.md)、[按单子占位](x13/S48-exclusive-lock-per-instance.md)、[死信](x7/S46-dead-letter-and-move-back.md)：收回和归还都换号，四页接口名对齐；过期放回那页加了单件总时长和无进展上限、可中止的句柄、停机时在途的活怎么处置；只认当前持有者那页加了一条规则，旧的一方把产物写在库外时按号分开放、以库里登记的为准；按单子占位那页的骨架带上认领凭据，丢了租约以后不再写；四页各加了「合着用」一节，写明以谁为底。失败次数统一成一种记法：认领时加一，占不到名额退掉，过期被收回不退也不再加。
- [乐观重试](x7/S13-retry-on-version-conflict.md)：重做的那一段改成调用方传进来的函数，环本身不认识审批；参数定成「最多重来几次」；业务上不成立（库存不够）直接返回，不算冲突。
- [作业行](x15/S33-job-row-in-same-transaction.md)：次数和退避改成按「要扛多久的停机」来定，启动时算一遍，算不拢起不来；确定没送到的退还次数；催办的队列有界，满了丢给巡检；和「提交以后在内存里发」那种写法怎么分写在了开头。

改完每页换人复核：把骨架抽出来另写测试跑。10 页查了 158 条规则和边界情况，说明文字改 22 处，骨架改 17 处，记录在 [data/check/](data/check/) 的 `h1` 到 `h5`。复核查出来并改掉的，要紧的几处：

- 对方调用已经成功，后面的步骤抛「对方不可用」时也退还了次数：不认重复的那种调用被发了 5 次，次数一直是 0。改成只有调用做成之前的失败才退还。（作业行）
- 最后一件库存时，同一个请求并发重发，后到的那个得到「库存不足」，实际已经扣成。读的次序改了。（乐观重试）
- 运行键只按日期算，每小时一次的任务配成合并补跑时一次都不跑。改成登记时相邻两个时刻撞键就报错，页上写明不支持一天多个时刻。（定时任务）
- 续约返回「不是你的」以后，步骤照跑、结果照写；判丢以后晚到的一次续约又让它活过来。（按单子占位）
- 一条续约抛错，同一轮里排在它后面的都没续上，4 件活全丢了租约；一个中止句柄抛错，停机时 4 件只停了 1 件。（过期放回）
- 一条提醒发送抛错，同一批已经取走的其余提醒全丢；产物路径里带 `..` 能指到旧号的目录。（只认当前持有者）
- 停止计时以后的告警键是固定的，放回以后再停下，按键去重的接收方收不到第二次告警。（期限）

第二轮每道题的代码都写出来并跑通了，第一轮指出的问题没有再出现。又挑出这些，也已改掉，改完同样换人把改动处核对了一遍（`data/check/` 的 `n1` 到 `n4`，10 页查了 74 处，说明文字改 13 处，骨架改 11 处）：

- **一页两块骨架拼不到一起。** 这一批有 5 页的第二块是接着第一块写的（内存实现、装配、另一种业务的调用写法），为了让它单独能编译，把第一块的接口和类型又抄了一遍，有一页还写着「两块拼起来跑过」。骨架工具加了一种「续块」的写法：第二块是同一个包里的另一个文件，不重复声明，工具把两块放在一起编译。5 页都改成了续块，任务书里写明了什么时候用。
- [撤销](x5/S08-compensation-by-subscription.md)：转人工原来只做了一半。现在账上记撤不掉的原因，能列出待人工的单子，人在对方系统里处理掉以后有入口把这一步标成已处理，单子能走到终态。写明了启动时先扫一次。
- [期限](x16/S36-deadline-on-waiting-step.md)：末级要不要期限，页内两处说法相反，统一成缺省每一级都有期限、到顶转人工。只做固定转上级时骨架里哪些可以删，列了清单，复核的人照清单删过、跑过。停机以后下一级的期限从实际升级的时刻起算，写明了，也给了按原定时刻算的改法。
- [过期放回](x16/S37-claim-with-expiry-and-reset.md)和[按单子占位](x13/S48-exclusive-lock-per-instance.md)：「已经做过」两页判法不一，照占位那页写，被收回的旧机器晚到会得到「已做过」而不是被拒；统一成先比号。幂等号统一用作业号。启动时拿「最长一件活要多久」去比单件总时长上限，配不拢起不来。处理失败要自动重试时改哪个分支，写了接法。两页的骨架按合用一节真的合起来编译运行过，对照表按合出来的样子重写。
- [定时任务](x11/S57-persisted-timer-claim.md)：给很多对象各做一件事的那一块，被叫停时原来正常返回，外层有可能把没做完的记成做完；改成抛专门的异常。续租间隔、租期、单次对外调用时限三个数的关系写成了启动校验。「停机没赶上的那次补不补」对应哪个取值，表里加了例子。
- [乐观重试](x7/S13-retry-on-version-conflict.md)：扣库存原来只有对照表里一行，现在贴了一块能编译的写法；同一个请求号再来回上一次的结果，同号不同内容回专门的错误；写语句除了版本还带数量条件。
- [作业行](x15/S33-job-row-in-same-transaction.md)：对方永远记得去重键时可以配成「永久」；人确认对方没做过以后有入口强制重发一次，记下是谁、什么时候；告警放到单独的线程，不被慢的下游拖住。
- [会签](x11/S18-multi-instance-vote.md)：超时的告警写明是同一个事务里的一行作业；否决收口时，已经回了同意的占用份（比如额度占用）同样要撤。

**还没解决的**：

- 数据库、下游系统都没有接真的，没有起过多台机器，强杀进程、断电、时钟跳变只在替身里模拟。事务边界、条件更新的 SQL、库时钟这些只有文字。
- 第二轮试写之后的改动只核对过，没有再找人试写。
- 几页的骨架用的是各自的内存表，存储接口要读的人自己设计。第二轮有 4 道题提到这一点。会签加作业行、过期放回加死信这两组，合用的时候只有文字和对照表，没有合好的代码。
- 这一批有 4 页超过任务书建议的 320 行（341 到 395 行），其中 3 页是试写以后改长的；另有 2 页的骨架单块超过 120 行（126、137 行）。只要其中一部分时哪些能删，只有期限那一页列了清单，别的页没有短的版本。
- [撤销](x5/S08-compensation-by-subscription.md)那一页：某一步的撤销抛的是 `Error`（不是普通异常）时，这一轮排在它后面要撤的步骤轮不到，这张单也不会转待人工，要等下一次扫描再试；一直抛就一直卡着。页面的边界情况里写明了，骨架没有处理。
- 定时任务那一页的骨架没有单次总时限和停用，只写了怎么加；它相对规格卡还缺的几样列在页尾。热点单子的任务反复认领又放回（试写的人跑出过放回 25 次以上），占位那页提到「每张单子只取最早没做完的那一件」，没有给取法。
- 按工作时间算期限，期限那一页只写了改哪个函数，骨架按自然时间。
- 试写时指出的规格卡缺口没有动，列在上面「可以改规格卡的地方」。
- 入口页接近 30KB，试写的人一次读不完；第二轮有一位提到后半张大表和前面重复。

## 重跑检查

```bash
git clone --depth 1 -b flowable-8.0.0 https://github.com/flowable/flowable-engine ../flowable-8.0.0
python3 -I -B tools/arch_build.py flowable           # 重新合成，生成路由表、选型页、变体页、卡片
python3 -I -B tools/arch_check.py flowable all       # 字段、位置、入账、链接
python3 -I -B tools/arch_audit.py check flowable     # 第二遍复核的产出
python3 -I -B tools/arch_flow.py check flowable      # 每张卡片的环节是否都交代了
python3 -I -B tools/arch_skel.py flowable            # 编译全部骨架、查规则落点，需要 JDK 21
python3 -I -B tools/excerpt_check.py --summary ../flowable-8.0.0 archs/flowable/x*/*-*.md archs/flowable/x*/cases/*.md
```
