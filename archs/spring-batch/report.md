# Spring Batch 6.1.1：证据和可信程度

[← 按需求找写法](README.md) · [方法](../METHOD.md)

源码固定在 [v6.1.1](https://github.com/spring-projects/spring-batch/tree/v6.1.1)（提交 `20bdbb8c`）。只看随框架发布的三个模块的主代码：`spring-batch-core`、`spring-batch-infrastructure`、`spring-batch-integration`，730 个源文件、约 8.7 万行，每个都入了账。测试代码、测试支撑模块 `spring-batch-test`、样例 `spring-batch-samples`、文档模块、只有说明的 `package-info` 不在内，数目见 [zones.json](data/zones.json)。

选这个框架的原因：前四批（Spring Framework、Security、Boot、Cloud）里，「做到一半停了怎么接着做」「同一件事再提交怎么认」「跑着的长任务怎么叫停」几乎没有成套的实例，而批量任务天天要答这三件事。

## 各构形有多少实例

<!-- gen:matrix -->

| 构形 | 变体 | 贴合 | 部分 | 例子页 |
|---|---|---:|---:|---|
| [X01 插件](x1/README.md) | S01 接口表（Ops Table） | 3 | 7 | [reader-processor-writer](x1/S01-reader-processor-writer.md) |
|  | S02 注册与匹配表（Registry + Match Table） | 2 | 1 | [dispatch-by-line-pattern](x1/S02-dispatch-by-line-pattern.md) |
|  | S03 可切换策略（Switchable Policy） | — | 20 |  |
|  | S04 认领链（Claim Chain） | — | — |  |
| [X02 自注册与装配](x2/README.md) | S32 自注册（Self-Registration） | — | 1 |  |
|  | S14 依赖就绪与聚合装配（Deferred Readiness + Aggregate Assembly） | — | — |  |
|  | S17 每租户实例（Per-tenant Instance） | — | — |  |
|  | 规格卡以外的新写法 | — | 1 |  |
| [X03 表驱动](x3/README.md) | S24 操作定义表（Operation Definition Table） | — | — |  |
|  | S28 声明式字段表（Declarative Field Table） | — | 1 |  |
|  | S23 规则表（Rule Table） | — | 1 |  |
|  | S05 例外表（Quirk Table） | — | — |  |
|  | S50 分层取值（Layered Settings） | — | 1 |  |
|  | S52 对接方参数表（Peer Parameter Table） | — | — |  |
|  | S30 单一事实源（Single Source of Truth） | — | 1 |  |
| [X04 对接](x4/README.md) | S07 中立中间表示（Neutral Intermediate Representation） | 1 | 2 | [line-tokenizer](x4/S07-line-tokenizer.md) |
|  | S06 能力协商与回退（Capability Negotiation + Fallback） | — | — |  |
|  | S29 可扩展接口契约（Extensible Interface Contract） | — | — |  |
| [X05 步骤链与撤销](x5/README.md) | P01 MyLuncher 顺序步骤链 | 1 | 8 |  |
|  | S08 可逆步骤梯（Reversible Step Ladder） | — | — |  |
|  | S09 作用域资源（Scope-bound Resource） | — | 4 |  |
|  | 规格卡以外的新写法 | — | 2 | [snapshot-restore](x5/NEW-snapshot-restore.md) |
| [X06 先验后提交](x6/README.md) | S11 校验后原子提交（Validate-then-Commit） | — | 1 |  |
|  | S10 三段式协商（Three-phase Negotiation） | — | — |  |
| [X07 重试与升级](x7/README.md) | S13 乐观重试环（Optimistic Retry Loop） | — | 1 |  |
|  | S44 退避重试（Backoff Retry） | — | 4 | [retry-then-skip](x7/S44-retry-then-skip.md) |
|  | S12 升级阶梯（Escalation Ladder） | — | — |  |
|  | S45 熔断与回退（Circuit Breaker） | — | — |  |
|  | S46 死信转存（Dead Letter） | — | 3 | [skip-quota](x7/S46-skip-quota.md) |
| [X08 状态机](x8/README.md) | P02 statemachine 审批流状态机 | 1 | — | [transition-table](x8/P02-transition-table.md) |
|  | S42 一次性凭据（One-Time Credential） | — | — |  |
|  | S54 幂等受理（Idempotent Receipt） | — | 1 | [same-business-key](x8/S54-same-business-key.md) |
|  | 规格卡以外的新写法 | — | 1 |  |
| [X09 数据流图](x9/README.md) | P03 pipeliner 流式数据流图 | — | 1 | [chunk-loop](x9/P03-chunk-loop.md) |
| [X10 发布与下线](x10/README.md) | S15 两段式生命周期（Two-phase Lifecycle） | — | 1 |  |
|  | S16 关闸排空（Gate and Drain） | — | — |  |
|  | S55 协作式停止（Cooperative Stop） | — | 2 | [cooperative-stop](x10/S55-cooperative-stop.md) |
| [X11 异步与延后](x11/README.md) | S18 请求对象与完成回调（Request Object + Completion） | — | 11 | [dispatch-and-collect](x11/S18-dispatch-and-collect.md)、[split-and-aggregate](x11/S18-split-and-aggregate.md) |
|  | S19 边界兑现（Settle at the Boundary） | 2 | 2 | [buffer-until-commit](x11/S19-buffer-until-commit.md) |
|  | S21 事件位与单消费者（Event Bits + Single Consumer） | — | — |  |
|  | S57 按时刻表触发（Schedule Trigger） | — | — |  |
| [X12 钩子](x12/README.md) | S20 事件通知链（Notifier Chain） | 5 | — | [paired-before-after](x12/S20-paired-before-after.md) |
|  | S22 钩子点与裁决栈（Hook Points and Verdict Stack） | — | — |  |
|  | S41 同接口套层（Same-Interface Wrapper Stack） | — | 5 |  |
|  | S43 先缺省后定制（Defaults Then Customizers） | — | 1 |  |
|  | 规格卡以外的新写法 | — | 2 | [header-footer-callback](x12/NEW-header-footer-callback.md) |
| [X13 限额与流控](x13/README.md) | S26 层级配额记账（Hierarchical Charge） | — | — |  |
|  | S27 双水位背压（Dual-watermark Backpressure） | — | — |  |
|  | S47 按键限速（Rate Limit） | — | — |  |
|  | S48 并发名额（Concurrency Permits） | — | 2 | [in-flight-until-reply](x13/S48-in-flight-until-reply.md) |
|  | S49 硬上限（Hard Cap） | — | 1 |  |
|  | S51 按权重分配（Weighted Share） | — | — |  |
|  | S25 约束聚合（Constraint Aggregation） | — | — |  |
| [X14 上下文契约](x14/README.md) | S31 上下文契约（Context Contract） | — | 2 |  |
| [X15 恢复与对账](x15/README.md) | S33 意图日志与重放（Intent Log and Replay） | — | 1 |  |
|  | S34 待办标记与重做（Dirty Mark and Redo） | — | 1 |  |
|  | S35 期望状态对账（Desired-State Reconcile） | — | — |  |
|  | S53 进度位点续做（Progress Cursor Resume） | — | 11 | [checkpoint-per-chunk](x15/S53-checkpoint-per-chunk.md)、[resume-by-sort-key](x15/S53-resume-by-sort-key.md)、[scan-for-bad-item](x15/S53-scan-for-bad-item.md)、[skip-finished-steps](x15/S53-skip-finished-steps.md)、[truncate-output-on-restart](x15/S53-truncate-output-on-restart.md) |
| [X16 期限与心跳](x16/README.md) | S36 请求期限与超时处置（Request Deadline and Timeout Handler） | — | 2 |  |
|  | S37 心跳与租约（Heartbeat and Lease） | — | — |  |
|  | S56 代次隔离（Generation Fencing） | — | — |  |
| [X17 缓存与失效](x17/README.md) | S38 未命中填充（Fill on Miss） | — | — |  |
|  | S39 改时通知失效（Invalidate on Change） | — | — |  |
|  | S40 用时校验（Validate on Use） | — | — |  |
| **合计** | | **15** | **106** | |

另有 [5 处对不上任何构形](out.md)。

<!-- /gen -->

## 看出来的事

**这个框架的主干是一条「读、处理、写」的循环，别的都挂在它上面。** X01 有 33 条，占四分之一：读取器、处理器、写出器、分区器、跳过策略、重试策略，每样都是一张接口表，框架带一批实现，使用者换一家或自己写。其中 20 条是「装配时挑定一家」（S03），都只算部分：挑定以后不能在运行中换，也没有切换时的排空。

**前四批没有的三样，这里是成套的。** 一是进度位点（X15，13 条里 11 条）：每批提交时连读写位置一起存，停了从位置接着做；按条数跳、按排序键续页、按字节截断、按步骤名跳过，四种位置各有各的前提。二是按业务键认同一件事（X08，1 条）：任务参数算出键，再提交时看上次的结局，拒绝、续跑还是新开。三是协作式停止（X10，2 条）：停止方只改一条记录，干活的在两批之间自己看到。这三样在清点时都归不进当时的目录，规格卡因此加了三个变体，见下面「可以改规格卡的地方」。

**「部分」占了八成多。** 121 条归进构形的实例里，贴合 15 条，部分 106 条。原因有三类。第一类是规格卡今天才加或才补的（S53、S54、S55、S46 的坏件额度、S18 的切分与合并），卡上的硬规则里有不少是「迁移新增」，框架没有做，也不该指望它做：例如坏件额度跨重跑累计、「请停」单独落库、切分清单先落库。第二类是批量任务默认单进程、有人盯着：没有租约、没有心跳、没有总时限，进程死了靠人确认以后调 `recover`。第三类是扩展点只有一半：监听器有成对的前后回调（贴合 5 条），套层只有一层、没有装配次序（5 条部分）。

**停下、恢复、重复提交，都靠同一张执行记录表。** 作业实例、作业执行、步骤执行、执行上下文四张表，同时担着身份（S54）、进度（S53）、停止记号（S55）、结局（S34）。好处是一处看得全；代价是这几件事的规矩混在一起，卡片里逐条拆开写了：哪一列管哪件事、什么时候写、和业务改动在不在同一个事务。

**和外面隔着事务边界的地方，框架给了三种办法。** 写文件：先攒在内存、提交前一次写出（X11/S19，贴合 2 条），或者记字节位置、重启截掉多写的（S53）。发消息给远程工人：发出去记数、应答回来对数，重启先把在途的收齐（X11/S18、X13/S48）。事务本身结局不明：把步骤标成「不明」，不许重启。三种都要求业务动作能重做或带业务主键，例子页里都写成了规则。

**数字之间的约束框架不查。** 批大小和事务超时、在途上限和应答超时、跳过额度和重试次数，都由使用者各自配，配不拢要到运行时才看得出来。例子页的骨架把能在开工前算的都放进了启动校验。

**对不上任何构形的有 5 处**：退出码按严重度合并、XML 声明的成对校验、多线程步骤的提交互斥、按名字查步骤、状态键按部件名加前缀。见 [out.md](out.md)。最后一处已经作为一条规则收进 S53 卡（R15）。

## 细分成了哪些写法

选型行以前四批为底：写法一样的借前面的例子页，这一批只给前面没有的写法新写了页。104 行里，带实例的 62 行，其中 23 行有本批的例子页（21 页），其余借页或指到规格卡；另有 42 行本批没有实例，留着是为了选型时能看到全部写法。

<!-- gen:split -->

| 构形 | 变体 | 写法 | 实例 | 例子页 |
|---|---|---|---:|---|
| [X01 插件](x1/README.md) | S01 | 读、处理、写三个单方法接口，空值各有含义 | 4 | [S01-reader-processor-writer](x1/S01-reader-processor-writer.md) |
|  | S01 | 整组操作一张接口，必做的抽象、可选的给默认 | 2 | 写法一样，用 [spring 的例子页](../spring/x1/S01-sql-parameter-source.md) |
|  | S01 | 存哪里可换，约定不能换 | 1 | 写法一样，用 [spring-security 的例子页](../spring-security/x1/S01-session-store-contract.md) |
|  | S01 | 只有一步可换，传一个单方法接口 | 3 | 写法一样，用 [spring 的例子页](../spring/x1/S01-single-method-callback.md) |
|  | S02 | 按名字或类别查表，重复和查不到都处理 | 2 | 写法一样，用 [spring 的例子页](../spring/x1/S02-sub-protocol-handler.md) |
|  | S02 | 按行内容分派解析器 | 1 | [S02-dispatch-by-line-pattern](x1/S02-dispatch-by-line-pattern.md) |
|  | S03 | 装配时注入一个实现，有缺省、可整个换掉 | 15 | 写法一样，用 [spring 的例子页](../spring/x1/S03-default-slot.md) |
|  | S03 | 框架看环境或声明自己挑一家 | 4 | 写法一样，用 [spring 的例子页](../spring/x1/S03-classpath-detect.md) |
|  | S03 | 使用者已经给了的件，平台就不再补 | 1 | 写法一样，用 [spring 的例子页](../spring/x1/S02-overridable-defaults.md) |
|  | S03 | 运行中按名字切换策略 | — | 没有，照规格卡 |
|  | S04 | S04 认领链 | — | 没有，照规格卡 |
| [X02 自注册与装配](x2/README.md) | S32 | 交进来的处理对象实现了什么接口，就顺带登记成什么 | 1 | 写法一样，用 [spring 的例子页](../spring/x2/S32-collect-by-type.md) |
|  | S14 | S14 延迟就绪 | — | 没有，照规格卡 |
|  | S17 | S17 按租户实例化 | — | 没有，照规格卡 |
|  | **新写法** | 每个模块一份独立配置容器，公共设施从父级继承 | 1 | 写法一样，用 [spring-cloud 的例子页](../spring-cloud/x2/S17-per-name-context.md) |
| [X03 表驱动](x3/README.md) | S28 | 必填和可选参数各列一组键名 | 1 | 写法一样，用 [spring 的例子页](../spring/x3/S28-named-value.md) |
|  | S23 | 存回来的数据只许还原登记过的类型 | 1 | 写法一样，用 [spring-security 的例子页](../spring-security/x3/S05-type-allowlist.md) |
|  | S50 | 没写的设置向外层和固定缺省去找 | 1 | 写法一样，用 [spring-cloud 的例子页](../spring-cloud/x3/S50-layered-override.md) |
|  | S24 | S24 操作表 | — | 没有，照规格卡 |
|  | S05 | S05 例外表 | — | 没有，照规格卡 |
|  | S52 | S52 调参档位表 | — | 没有，照规格卡 |
|  | S30 | S30 单点声明 | 1 | 没有，照规格卡 |
| [X04 对接](x4/README.md) | S07 | 各种行格式先切成同一组有名字的字段 | 1 | [S07-line-tokenizer](x4/S07-line-tokenizer.md) |
|  | S07 | 参数字符串和带类型的参数对象互转 | 1 | 写法一样，用 [spring 的例子页](../spring/x4/S07-provider-adapter.md) |
|  | S07 | 注解或方法名声明的回调包成统一接口 | 1 | 写法一样，用 [spring 的例子页](../spring/x2/S32-annotated-method.md) |
|  | S06 | S06 能力协商与回退 | — | 没有，照规格卡 |
|  | S29 | S29 可扩展接口契约 | — | 没有，照规格卡 |
| [X05 步骤链与撤销](x5/README.md) | **新写法** | 内存状态跟着事务结局退回（整份快照） | 2 | [NEW-snapshot-restore](x5/NEW-snapshot-restore.md) |
|  | P01 | 步骤清单顺序跑，重跑跳过做完的 | 1 | [S53-skip-finished-steps](x15/S53-skip-finished-steps.md) |
|  | P01 | 步骤写死，子类覆盖几步 | 4 | 写法一样，用 [spring 的例子页](../spring/x5/P01-fixed-steps-with-overrides.md) |
|  | P01 | 几道加工接力，上一步的结果交给下一步 | 1 | 写法一样，用 [spring 的例子页](../spring/x12/NEW-relay-rewrite.md) |
|  | P01 | 步骤登记成清单逐个跑（同一份输入分给几处） | 1 | 写法一样，用 [spring 的例子页](../spring/x5/P01-listed-steps.md) |
|  | P01 | 公共设置一处收，按固定次序装出对象 | 1 | 写法一样，用 [spring-boot 的例子页](../spring-boot/x5/P01-immutable-builder.md) |
|  | P01 | 循环和收尾写死，只传每次做什么 | 1 | 写法一样，用 [spring 的例子页](../spring/x5/P01-fixed-steps-with-callback.md) |
|  | S08 | S08 可逆步骤梯 | — | 没有，借 [spring 的例子页](../spring/x5/S08-lifecycle-rollback-on-failure.md) |
|  | S09 | 当前上下文绑到线程上，离开时恢复 | 2 | 写法一样，用 [spring 的例子页](../spring/x5/S09-restore-previous-context.md) |
|  | S09 | 归还动作登记进上下文，任务结束时一起跑 | 2 | 写法一样，用 [spring 的例子页](../spring/x5/S09-request-destruction-callback.md) |
|  | S09 | 借来用一下，当场就还 | — | 没有，借 [spring 的例子页](../spring/x5/S09-template-borrow-return.md) |
| [X06 先验后提交](x6/README.md) | S11 | 改副本，提交了才写回内存对象 | 1 | 写法一样，用 [spring 的例子页](../spring/x6/S11-stage-then-commit.md) |
|  | S10 | S10 三阶段协商 | — | 没有，照规格卡 |
| [X07 重试与升级](x7/README.md) | S46 | 坏几条记下跳过，超过额度才算失败 | 3 | [S46-skip-quota](x7/S46-skip-quota.md) |
|  | S44 | 批量步骤里逐项重试，试完再决定跳过还是失败 | 4 | [S44-retry-then-skip](x7/S44-retry-then-skip.md) |
|  | S44 | 单次外部调用的退避重试 | — | 没有，借 [spring 的例子页](../spring/x7/S44-retry-with-backoff.md) |
|  | S12 | S12 升级阶梯 | — | 没有，借 [spring 的例子页](../spring/x7/S12-transport-fallback.md) |
|  | S45 | S45 熔断与回退 | — | 没有，借 [spring-cloud 的例子页](../spring-cloud/x7/S45-circuit-breaker-fallback.md) |
|  | S46 | 试到头还做不成的那一件存起来，等人查、重投或放弃 | — | 没有，借 [spring-cloud 的例子页](../spring-cloud/x7/S46-dead-letter.md) |
|  | S13 | S13 乐观重试环 | 1 | 没有，照规格卡 |
| [X08 状态机](x8/README.md) | S54 | 同一件事再提交，按业务键认出来，看上次结局定办法 | 1 | [S54-same-business-key](x8/S54-same-business-key.md) |
|  | **新写法** | 几处都能改同一个状态，只许往更坏的方向改 | 1 | 没有，照规格卡 |
|  | S54 | 对方的通知会重发，只处理一次并回成功 | — | 没有，借 [own 的例子页](../own/x8/S54-callback-inbox.md) |
|  | P02 | 按「状态 + 结论」查转移表走流程 | 1 | [P02-transition-table](x8/P02-transition-table.md) |
|  | P02 | 一个状态字段，比较旧值再推进 | — | 没有，借 [spring 的例子页](../spring/x8/P02-cas-advance.md) |
|  | S42 | 发出去的链接、验证码只认一次 | — | 没有，借 [spring-security 的例子页](../spring-security/x8/S42-one-time-token.md) |
|  | S42 | 认领后办事，重复提交就追回已发的 | — | 没有，借 [spring-security 的例子页](../spring-security/x8/S42-claim-and-replay-revoke.md) |
|  | S42 | 每次用都换新值，旧值再现就整条作废 | — | 没有，借 [spring-security 的例子页](../spring-security/x8/S42-rotate-and-detect-theft.md) |
|  | S42 | 对方带来的请求编号，见过就拒 | — | 没有，借 [spring-security 的例子页](../spring-security/x8/S42-seen-once-registry.md) |
| [X09 数据流图](x9/README.md) | P03 | 按块读、处理、写的主循环 | 1 | [P03-chunk-loop](x9/P03-chunk-loop.md) |
|  | P03 | 多道工序的数据流图，带有界队列 | — | 没有，借 [pipeliner 的例子页](../pipeliner/x9/P03-batch-graph.md) |
| [X10 发布与下线](x10/README.md) | S55 | 协作式停止：记下请停，干活的在批与批之间自己退 | 2 | [S55-cooperative-stop](x10/S55-cooperative-stop.md) |
|  | S15 | 建好了才露面，下线和重载不留半成品 | 1 | 写法一样，用 [spring 的例子页](../spring/x10/S15-build-then-publish.md) |
|  | S16 | S16 关闸排空 | — | 没有，照规格卡 |
| [X11 异步与延后](x11/README.md) | S18 | 切成几份分头做，回来汇总成一个结论 | 2 | [S18-split-and-aggregate](x11/S18-split-and-aggregate.md) |
|  | S18 | 一块里的条目分给线程池处理，按原顺序收齐再写 | 2 | 没有，照规格卡 |
|  | S18 | 一批批发给别的进程做，记着发了多少收了多少 | 5 | [S18-dispatch-and-collect](x11/S18-dispatch-and-collect.md) |
|  | S18 | 整个步骤交给另一个进程跑，只传执行编号 | 2 | [S18-dispatch-and-collect](x11/S18-dispatch-and-collect.md) |
|  | S18 | 发出去原地限时等回音 | — | 没有，借 [spring 的例子页](../spring/x11/S18-send-and-wait.md) |
|  | S18 | 结果由别处晚点送来，多路只认第一个 | — | 没有，借 [spring 的例子页](../spring/x11/S18-deferred-result.md) |
|  | S19 | 写的东西先攒着，提交前一次写出，回滚就扔 | 2 | [S19-buffer-until-commit](x11/S19-buffer-until-commit.md) |
|  | S19 | 本批的计数和跳过记录先记着，固定点一次并入、通知 | 2 | 写法一样，用 [spring 的例子页](../spring/x11/S19-collect-then-process.md) |
|  | S19 | 事务提交后再发消息（丢了能补回） | — | 没有，借 [spring 的例子页](../spring/x11/S19-transactional-event-listener.md) |
|  | S19 | 消息一条都不许丢（发件箱） | — | 没有，借 [spring 的例子页](../spring/x11/S19-transactional-event-listener.md) |
|  | S21 | S21 事件位与单消费者 | — | 没有，照规格卡 |
|  | S57 | S57 按时刻表触发 | — | 没有，借 [flowable 的例子页](../flowable/x11/S57-persisted-timer-claim.md) |
| [X12 钩子](x12/README.md) | S20 | 任务开始、结束都通知，结束不论成败都收尾 | 4 | [S20-paired-before-after](x12/S20-paired-before-after.md) |
|  | S20 | 步骤里几个带状态的部件一起打开、记位点、关闭 | 1 | 写法一样，用 [spring 的例子页](../spring/x5/S09-request-destruction-callback.md) |
|  | S22 | S22 钩子点与裁决栈 | — | 没有，照规格卡 |
|  | S41 | 同接口包一层，装配时自己决定套不套 | 3 | 写法一样，用 [spring 的例子页](../spring/x12/S41-delegating-decorator.md) |
|  | S41 | 工厂里固定套好层，使用方只能换参数 | 2 | 写法一样，用 [spring-boot 的例子页](../spring-boot/x12/S41-layers-from-list.md) |
|  | S43 | 继承缺省配置类，只覆盖要改的几项 | 1 | 写法一样，用 [spring-boot 的例子页](../spring-boot/x12/S43-defaults-first-user-last.md) |
|  | **新写法** | 写文件时在开头结尾回调一次，写页眉和汇总尾行 | 2 | [NEW-header-footer-callback](x12/NEW-header-footer-callback.md) |
| [X13 限额与流控](x13/README.md) | S48 | 一批活丢进线程池，同时最多 N 个，结束前收齐结果 | 1 | 写法一样，用 [spring 的例子页](../spring/x13/S48-concurrency-throttle.md) |
|  | S48 | 发出去没回音的最多 N 个，应答回来才放名额 | 1 | [S48-in-flight-until-reply](x13/S48-in-flight-until-reply.md) |
|  | S49 | 单条记录、单个输入设死上限，超了整次失败 | 1 | 写法一样，用 [spring-cloud 的例子页](../spring-cloud/x13/S49-input-size-cap.md) |
|  | S47 | S47 限速 | — | 没有，照规格卡 |
|  | S26 | S26 层级配额记账 | — | 没有，照规格卡 |
|  | S27 | S27 双水位背压 | — | 没有，借 [flowable 的例子页](../flowable/x13/S27-fetch-by-remaining-capacity.md) |
|  | S25 | S25 约束聚合 | — | 没有，照规格卡 |
|  | S51 | S51 按权重分配 | — | 没有，照规格卡 |
| [X14 上下文契约](x14/README.md) | S31 | 读写器没打开就用、没关又开，当场报错 | 1 | 写法一样，用 [spring 的例子页](../spring/x14/S31-state-guard.md) |
|  | S31 | 带着事务进来就拒绝 | 1 | 写法一样，用 [spring 的例子页](../spring/x14/S31-transaction-required.md) |
| [X15 恢复与对账](x15/README.md) | S53 | 每批提交时一起存位置，停了从上次提交处接着做 | 5 | [S53-checkpoint-per-chunk](x15/S53-checkpoint-per-chunk.md) |
|  | S53 | 按步骤或分片的名字记结局，重跑时做完的跳过 | 2 | [S53-skip-finished-steps](x15/S53-skip-finished-steps.md) |
|  | S53 | 读的一方按排序键或偏移直接定位 | 2 | [S53-resume-by-sort-key](x15/S53-resume-by-sort-key.md) |
|  | S53 | 写的一方重启时把没提交的多余输出截掉 | 1 | [S53-truncate-output-on-restart](x15/S53-truncate-output-on-restart.md) |
|  | S53 | 整批写失败后回滚，逐条重做找坏件 | 1 | [S53-scan-for-bad-item](x15/S53-scan-for-bad-item.md) |
|  | S33 | S33 意图日志与重放 | 1 | 写法一样，用 [own 的例子页](../own/x15/S33-bank-payout.md) |
|  | S34 | S34 待办标记与重做 | 1 | 没有，照规格卡 |
|  | S35 | S35 期望状态对账 | — | 没有，借 [spring 的例子页](../spring/x15/S35-scheduler-registration.md) |
| [X16 期限与心跳](x16/README.md) | S36 | 隔一会儿查一次，到总时限还没有就按超时处置 | 2 | 写法一样，用 [spring-boot 的例子页](../spring-boot/x16/S36-poll-until-deadline.md) |
|  | S37 | S37 心跳与租约 | — | 没有，照规格卡 |
|  | S56 | S56 代次隔离 | — | 没有，借 [flowable 的例子页](../flowable/x16/S56-result-only-from-current-holder.md) |
| [X17 缓存与失效](x17/README.md) | S38 | 由类型结构算出的对应关系，算一次记着 | — | 没有，借 [spring 的例子页](../spring/x17/S38-derived-table.md) |
|  | S39 | S39 变更时失效 | — | 没有，照规格卡 |
|  | S40 | S40 使用时校验 | — | 没有，照规格卡 |

<!-- /gen -->

## 可以改规格卡的地方

这一批做到例子页核对完，就回头改了 `shapes/`（2026-12-28）。每张新卡都回 Linux 7.0 源码找了至少 3 个独立子系统的证据，写完换人逐条回源核对，再做了形式检查；检查器查出的卡上没写的要求已经写回卡里。

| 哪里 | 看到了什么 | 做了什么 |
|---|---|---|
| X15 | 13 条里 11 条是「只记做到第几个，停了从那里接着做」。S33 逐件记意图、S34 只记要重做的对象、S35 拿期望比现状，都不是这一种 | 加了 [S53 进度位点续做](../../shapes/S53-progress-cursor-resume.md)。内核证据是 md 重建、btrfs 换盘和删树、XFS 日志尾、jbd2。这一批 11 条归它，都判部分 |
| X08 | 同一批任务被再提交，按业务键认出来，看上次结局拒绝、续跑或新开。S42 是「第二次一律拒绝」，管不到「回上次的结果」「还在办」 | 加了 [S54 幂等受理](../../shapes/S54-idempotent-receipt.md)。内核证据是 nfsd 的重复请求缓存、NFSv4.1 会话槽位、RXE 的重复读。这一批 1 条归它；自己写的[回调收件记录](../own/x8/S54-callback-inbox.md)跟着改了名 |
| X10 | 停止方只留一个记号，干活的在安全点自己看、自己收尾。S16 关的是入口，管不到一件有头有尾的长活 | 加了 [S55 协作式停止](../../shapes/S55-cooperative-stop.md)。内核证据是内核线程的 `kthread_stop`、md 阵列重建的中止、btrfs 平衡的取消。这一批 2 条归它 |
| X07 的 S46 | 「坏几条记下跳过，超过额度整步停」和死信是同一件事的批量版：记下、不堵后面的、有人以后处理；多出来的是额度 | S46 补了坏件额度：R15 到 R17、硬规则 12 和 13。这一批 3 条归 S46 |
| X11 的 S18 | 切成几份分头做、全部回来再合，卡上原来只有一句「拆单合并」 | S18 补了切分、收口条件、合并：R12 到 R16、硬规则 11 到 13。这一批 11 条归 S18，其中分区、异步处理和远程分块 7 条按补过的卡重写了「差在哪」 |
| X16、X11 | 清点时顺带看到两类需求批量任务常带、这个框架自己没有：换了负责人以后旧的一方还在写；到点自动发起 | 加了 [S56 代次隔离](../../shapes/S56-generation-fencing.md)、[S57 按时刻表触发](../../shapes/S57-schedule-trigger.md)。这一批没有实例，选型页各留一行指到规格卡 |

还没有动卡的：

| 哪里 | 看到了什么 | 现在怎么办 |
|---|---|---|
| X05 的新写法 | 事务没提交成，内存里跟着改过的计数和状态整份盖回（2 条）。S08 撤的是已经做成的外部动作，S09 管占用的归还，都不是「内存状态跟着事务结局走」 | 留作新写法，例子页是[内存状态跟着事务结局退回](x5/NEW-snapshot-restore.md)。只有这一个框架的证据，等别的框架也出现再议 |
| X12 的新写法 | 写文件时的页眉、页脚回调（2 条）：固定两个位置各调一次，页脚能拿到写了多少。比 S20 窄，没有登记和次序 | 留作新写法，例子页是[写页眉和汇总尾行](x12/NEW-header-footer-callback.md) |
| X08 的新写法 | 几处都能改同一个状态，只许往更重的方向改（1 条） | 留作新写法，没有单独的例子页，选型页有一行说明 |
| X02 的新写法 | 每个作业模块一个继承父配置的子容器（1 条） | 留作新写法；和 S17 的差别写在卡片上 |
| S03 | 20 条全是部分：只有「装配时挑定一家」，没有运行中切换 | 卡上已有「启动时挑定」那一档（2026-12-27 加的），这一批按它判；没有再改卡 |
| S41 | 5 条全是部分：只有一层包装，没有装配次序和层数上限 | 和前几批看到的一样，卡不用改；业务里只包一层时照例子页的一层写法 |

试写时指出的规格卡缺口（按 [METHOD.md](../METHOD.md) 的规矩先记在这里，2026-12-28 确认后改进了卡里）：

| 哪张卡 | 看到了什么 | 做了什么 |
|---|---|---|
| [S34 待办标记与重做](../../shapes/S34-dirty-mark-redo.md) | 卡上只说做完才清标记。重做期间同一个对象又被标了一次，照卡写会把新的那次一起清掉。卡还规定标记只放键和时间两个字段，分不出是哪一次 | 第 2 节第 3、5 步改写，加「重做期间又被标了一次」一段；新增 R10，标记许带一个自己的序号；硬规则 3、4 和验收跟着改。内核依据是 dm 的在途计数和 md 位图的每块计数 |
| S34 | 「数据同步」这个场景只有一句：没说标记由谁打、开始打标记之前就开着的事务怎么办、删除怎么传 | 加「标记用来做数据同步时」一段、R11、硬规则 8、两条验收 |
| [S53 进度位点续做](../../shapes/S53-progress-cursor-resume.md) | 硬规则 8 和验收写的是提交结果不明就记 `UNKNOWN`、拒绝再启动；第 2 节又写「按查证办法查清」。位置和结果同一事务时，换代以后读回位置就是定论，不用人查；而且记 `UNKNOWN` 的那个事务自己也可能失败 | 第 8 步、落地表、R13 改写，加硬规则 16：三个前提都成立的换代后读回位置接着做，缺一条才记 `UNKNOWN`；`UNKNOWN` 记不上时不许接着跑。验收分两种写 |
| S53 | 全量和增量两路同时写目标时，旧快照会盖掉新值。卡上的「覆盖写要带代次」只防旧执行者，防不了这一种 | 加「同一份目标有两路在写」一段、R21、硬规则 17：按行的版本更高才写，或两路串行；删除记成记号；先记改动后启动整份拷贝。串行的做法内核里 dm 重同步有 |
| S53 | 「空批不写终态」有了，但没有「上游算完、范围定死以后才开始」和「输出只用定批时固定的数据」 | 加「范围和输入在开跑前定死」一段、R22、硬规则 18 |
| [S54 幂等受理](../../shapes/S54-idempotent-receipt.md) | 硬规则 5 的例外只有「整体回滚了的按没办过」。分批提交的任务，前面几批已经生效、这一批确认回滚了，两头都不靠 | 硬规则 5 补第二种例外：按办到一半记失败、走续做；写明「确认回滚」不含提交没回音的 |
| S54 | 请求里除了键没有别的业务内容（只有账期）时，内容指纹拿什么算没有说 | 扩展点、硬规则 6、构建期规则写明：只用请求带来的字段，没有就显式放弃比对，不拿办理时读到的数凑 |
| [S18 请求对象与完成回调](../../shapes/S18-request-completion.md) | R12 要求超时的份等够了再判。结果行和业务同库、业务写入都在同一事务里核对尝试号时，换掉尝试号以后旧任务写不进，可以立刻判没做成 | 写成 R12 的例外，带三个前提：写入全走核对、写法是覆盖或唯一键插入、没有库外动作 |
| [S46 死信转存](../../shapes/S46-dead-letter.md) | 同一份文件里两行业务号相同，算不算坏件，卡上没有 | 「落地时要定的事」加一行，三选一，缺省后到的算坏件 |
| [S55 协作式停止](../../shapes/S55-cooperative-stop.md) | 第 2 节很长，「落地时要定的事」和算术约束都在里面，硬规则到第 7 节才出现。例子页让读者「听卡补上」时很难找 | 卡的八节全目录固定，没有拆。第 2 节开头加了「要找的东西在哪」的表，第 7 节加了「怎么停下的，记哪个终态」的表 |
| S55 | 没人叫停、线程被中断停下的，该记什么状态，卡上没有明说 | 落地表加一行，R9、硬规则 2 改写：记「中断待续」；在途那一笔没拿到结果的记「结果不明」；请停在先的仍记「已停」 |
| 候选 C29（整份加增量） | 大表迁移那道题要的正是它，目录里没有卡，例子页是照 S53 加 S34 拼出来的 | **没有立卡。** 拼的过程里补出来的要求分别写回了 S53（R21、R22）和 S34（R10、R11），[候选页](../../shapes/candidates.md)补了一段记录。立卡要等有框架的一手证据（Kafka 或 RocketMQ 那一批），不为一道题立一张卡 |

这 11 处都是迁移新增，出处是这一批的例子页，在内存替身或内嵌的 H2 上跑过；除 S34 的 R10、S53 的 R21 回内核源码找了对应，别的没有内核依据，也都没有进形式检查。改完以后这几页例子页「和规格卡不一样的地方」跟着改了。

写进卡以后换人逐条核对，并构造时序去打新加的几条，查出第一稿里 4 处站不住的话，已经改掉：S34 的 R10 在一个对象只留一行标记、序号从头重数、两个重做并发这三种情形下会清掉不该清的；S53「自己续」的前提说松了（代次条件要写进改进度行的那条语句，要读主库）；S55 的终态要在写终态的那条条件更新里核对请停字段；S54 的回滚例外在批里有撤不回、又没有重做保护的对外动作时不能用。S18 的例外也补了前提（核对尝试号要把那一行锁到提交，记成功和最后一笔业务写同一事务）。所以卡上现在的话比例子页当初试出来的更严，差在哪写在各页「和规格卡不一样的地方」。同一天还给五张新卡做了查重，结论和连带的改动见[目录说明](../../shapes/README.md)里「2026-12-28 增补了什么」的后半。

## 没找到的

第二遍对每个没有实例的变体专门又找了一遍。结论和最接近的位置：

<!-- gen:empty -->

- **S04 认领链（Claim Chain）**（[X01 插件](x1/README.md)）：没有。需要固定顺序挨个问、首个认领者独占、无人认领报统一错误、判断写在各实现里。搜了 supports、canHandle、accepts、ServiceLoader、composite 循环，并用脚本找循环内首个命中即返回的写法。最像的是 SimpleFlow.java:209-225（首个匹配胜出、无匹配抛错，但判断是登记的模式数据，归 S02/P02）和 CompositeSkipPolicy.java:30-35（挨个问，但只是是非取或，没有独占处理和无人认领错误）。
- **S14 依赖就绪与聚合装配（Deferred Readiness + Aggregate Assembly）**（[X02 自注册与装配](x2/README.md)）：搜了 isReady、defer、dependsOn、pending、getPhase、SmartLifecycle、等待应答几类写法。最像的是 AutomaticJobRegistrar.java:186 的启动阶段号和各处等齐应答（已记 X11/S18）：前者只定先后，后者是请求发出后的汇合，都缺「单元报告依赖未就绪、框架挂起后重新启动」以及「主件声明部件清单、到齐才启动」。结论：没有。
- **S17 每租户实例（Per-tenant Instance）**（[X02 自注册与装配](x2/README.md)）：搜了 ThreadLocal、按执行号建的映射、子容器、作用域和流的逐步开关。最像的是 StepScope/JobScope 与 SynchronizationManagerSupport.java:72-83（每次执行一份、结束跑销毁回调，已记 Z08-04、Z08-05）和 CompositeItemStream.java:169（每步按序打开）：都缺「模块登记租户级建与拆、逆序拆、对已有实例补建」。没有租户这一维。结论：没有。
- **S24 操作定义表（Operation Definition Table）**（[X03 表驱动](x3/README.md)）：搜了 switch 和 case 字符串、VALID_OPTS、registerBeanDefinitionParser、enum 带字段。没有。最像的是 CommandLineJobOperator.java:362 的按命令名分派，差一张带声明属性的操作表和按行做检查的唯一分发器。
- **S05 例外表（Quirk Table）**（[X03 表驱动](x3/README.md)）：搜了 quirk、workaround、legacy、exempt、类名前缀判断、按数据库种类分支。没有。最像的是 JobRepositoryFactoryBean.java:357 对 SYBASE 换 LOB 类型，差 键到标志 的表和具名标志，只是单个 if。
- **S52 对接方参数表（Peer Parameter Table）**（[X03 表驱动](x3/README.md)）：搜了 clientId、endpoint、credential、baseUrl、按键的 Map 字段、模式匹配表。没有。最像的是 SqlPagingQueryProviderFactoryBean.java:157 按库取行，差在行是实现代码而不是一套参数。
- **S30 单一事实源（Single Source of Truth）**（[X03 表驱动](x3/README.md)）：有。DatabaseType.java:54 按 values() 展开（见 found，部分）；监听元数据枚举 StepListenerMetaData 已记在 Z08-07，并已标 X03/S30，不另立。
- **S06 能力协商与回退（Capability Negotiation + Fallback）**（[X04 对接](x4/README.md)）：没有。搜了 supports、canXxx、instanceof 可选接口、UnsupportedOperationException、缺省方法、驱动能力开关。最像的是 MessageChannelPartitionHandler.java:285（仓库不支持在跑计数就换成整份加载，通用办法唯一），差在能力不是事先声明的数据、靠调用抛异常才知道，也没有求交集。其次是 SimpleStepExecutionSplitter.java:164（按接口判断后回退到重新切分），差在只有一方声明、只为省一次切分；AbstractCursorItemReader.java:494 只是一个布尔开关。
- **S29 可扩展接口契约（Extensible Interface Contract）**（[X04 对接](x4/README.md)）：没有。搜了版本号、弃用注解、legacy 和 compatib 注释、Jackson 未知字段设置、序列化器、接口缺省方法。最像的是 JobRepositoryFactoryBean.java:308 的旧版序列名开关和 JobRepository.java:301 的缺省抛异常新方法，差在没有版本常量、标志掩码、保留字段或改名表这类入口检查；执行上下文里写了 batch.version（AbstractStep.java:203），没找到按它分支的读取方。
- **S08 可逆步骤梯（Reversible Step Ladder）**（[X05 步骤链与撤销](x5/README.md)）：搜了 compensat、undo、revert、Stack/Deque、Collections.reverse、倒序下标循环、completed/executed 列表、addSuppressed，并看了步骤模板和事务回调。S08 要静态步骤表、每步配撤销、引擎记走到第几步、失败后逆序撤销，这几样没有找到同时具备的地方。最像的是 TaskletStep.java:358-379：事务没提交时把步骤状态还原成快照（已记为 X05/NEW），但只退内存状态这一处，没有步骤表，也不逆序调用各步的撤销。SimpleJob 的步骤表只有正向执行；失败后走哪条路由流程转移表决定（X08），补偿步骤要业务自己排进去。没有。
- **S10 三段式协商（Three-phase Negotiation）**（[X06 先验后提交](x6/README.md)）：搜了事务同步回调、rollback、for 循环里逐个 open/begin/prepare、delegates、can*/approve/confirm/cancel。最像的是 spring-batch-infrastructure/src/main/java/org/springframework/batch/infrastructure/support/transaction/TransactionAwareBufferedWriter.java:86-133：beforeCommit 写出失败可以让提交不成、afterCompletion 清理；但只有自己一个参与方，协调者是框架外的 Spring 事务管理器，没有「逐个问、全同意才做、对已同意者取消」。没有。
- **S33 意图日志与重放（Intent Log and Replay）**（[X15 恢复与对账](x15/README.md)）：搜了 STARTING/pending/unfinished、recover/restart/journal、启动回调、replay/redo/expected、执行上下文标记。最像的是 spring-batch-integration/src/main/java/org/springframework/batch/integration/chunk/ChunkMessageChannelItemWriter.java:185-198（在途计数落进执行上下文，重开时先收积压）和 spring-batch-core/src/main/java/org/springframework/batch/core/step/job/JobStep.java:110-116（子作业参数先存后用）；差在没有逐条意图记录、没有按类型找重放函数。没有。
- **S35 期望状态对账（Desired-State Reconcile）**（[X15 恢复与对账](x15/README.md)）：搜了 reconcile/desired、sync/refresh/poll/findRunning、装载与注销。最像的是 spring-batch-core/src/main/java/org/springframework/batch/core/partition/support/SimpleStepExecutionSplitter.java 按份名比对上次结果、只补没做完的份（已记 Z08-02，归 S53）；差在比的是进度记录，不是单独保存的期望，也没有可反复触发的同步函数。没有。
- **S12 升级阶梯（Escalation Ladder）**（[X07 重试与升级](x7/README.md)）：搜了 escalat、fallback、secondary、alternate、RecoveryCallback、exhaust 和各处超时、catch。没有独立的新条目，也没有可声明级别的阶梯。最像的是 ChunkOrientedStep.java:1100-1116（整块重试试尽后转逐条扫描，末了跳过或失败，已记为 Z07-08，写进 also_add）；差在级别写死、手段不能替换、没有总时限。
- **S45 熔断与回退（Circuit Breaker）**（[X07 重试与升级](x7/README.md)）：搜了 circuit、breaker、halfOpen、consecutive、failureCount、maxFailures、threshold、CircuitBreaker，没有。最像的是 LimitCheckingItemSkipPolicy.java:114 和 RethrowOnThresholdExceptionHandler（按累计失败数中止整步或整个循环），差打开后快速返回备用结果、到点半开试探、成功后关闭。
- **S42 一次性凭据（One-Time Credential）**（[X08 状态机](x8/README.md)）：没有。S42 要有发出的或对方带来的凭据、绑定项、有效期或窗口、一步认领、第二次拒绝。搜了 token/ticket/credential/secret/signature/hmac/expir（命中全是分词器和字段名）、nonce/replay/one-time/redeliver、compareAndSet/putIfAbsent、关联号和序号。最像的两处：TaskExecutorJobLauncher.java:136 同一业务身份已完成就拒绝再提交（键由业务参数算出，还兼管续跑，属 S54，记在 Z04-01）；MessageChannelPartitionHandler.java:131 按关联号找等待方、找不到就丢（没有验真、有效期和认领记录）。
- **S16 关闸排空（Gate and Drain）**（[X10 发布与下线](x10/README.md)）：搜了 ShutdownHook、SmartLifecycle、DisposableBean、线程池 shutdown/awaitTermination、pause/resume/suspend、quiesce/freeze/permit、锁和信号量、waitForResults、close/unregister。没有“可失败的进入 + 在途计数 + 限时排空 + 改动 + 开闸”齐全的。最像的是 TaskExecutorRepeatTemplate.java:140（停止派发后收回全部在途结果，再关上下文），差尝试进入的失败处理、排空时限和开闸，只算部分，已按 Z13-09 写进 also_add，没有新增 found。
- **S21 事件位与单消费者（Event Bits + Single Consumer）**（[X11 异步与延后](x11/README.md)）：搜了 AtomicBoolean/BitSet/EnumSet/getAndSet、阻塞队列、wait/notify/Semaphore、volatile 标志、synchronized。没有。最像的是 spring-batch-infrastructure/src/main/java/org/springframework/batch/infrastructure/repeat/support/TaskExecutorRepeatTemplate.java:247（多个线程把结果放进队列、主线程一个个取走），差在没有按种类合并的事件位，也不是置位后叫唯一的工人重读状态；它已记在 Z13-09。停止标志（RepeatContextSupport.java:23）只有一种，归 S55。
- **S57 按时刻表触发（Schedule Trigger）**（[X11 异步与延后](x11/README.md)）：搜了 @Scheduled、TaskScheduler、ScheduledExecutor、Timer、cron、misfire、sleep 循环。没有：范围内的源码不含按时刻表发起的代码。最像的是 spring-batch-core/src/main/java/org/springframework/batch/core/launch/support/SimpleJobOperator.java:263 的 startNextInstance（由上一次参数推出下一次），差在由调用方发起，没有时刻表、下一次时刻、错过和重叠办法；它已记为 Z04-04。
- **S22 钩子点与裁决栈（Hook Points and Verdict Stack）**（[X12 钩子](x12/README.md)）：搜了 Composite*Validator/Policy/Handler/Decider、按清单 for 循环、implements SkipPolicy/CompletionPolicy/ExceptionHandler/JobParametersValidator、canXxx/shouldXxx/validate、setCompleteOnly/setRollbackOnly。没有一处具备 S22 要的全套（固定检查点、检查者清单、封闭裁决类型、框架定义的合并规则和空栈缺省），没有新条目。最像的是 RepeatTemplate.java:185-190：逐个调监听器的 before，之后查完成标志决定本次迭代做不做（已记 Z13-05），差在没有裁决返回值、缺省恒为放行。其次是 CompositeJobParametersValidator.java:33-35：全部通过才放行（Z03-04 的 also 已记 X12/S22），差在合并写在一个组合实现里、靠抛异常表态。ChunkOrientedStep.java:776 在监听器之后查 rollback-only，也能拦下本块提交，差在是借事务标志、不是裁决。
- **S26 层级配额记账（Hierarchical Charge）**（[X13 限额与流控](x13/README.md)）：搜了 useParent、父级 increment、Quota/Budget/limit/capacity 比较。最像的是 RepeatContextCounter.java:52 的 useParent：只是改记到父上下文，差逐层累计、任一层超限整笔退回、归还减回。没有。
- **S27 双水位背压（Dual-watermark Backpressure）**（[X13 限额与流控](x13/README.md)）：搜了 HighWater/LowWater、pause/resume、Queue、wait/await、overflow、backpressure。最像的是 ChunkMessageChannelItemWriter.java:110（在途超过 throttleLimit 就先收回应）和 BlockingQueueItemWriter.java:36（队满阻塞），都只有一条线，差停与放两条水位之间保持原状。没有。
- **S47 按键限速（Rate Limit）**（[X13 限额与流控](x13/README.md)）：搜了 RateLimit、Bucket、Permit、rate、sleep、delay。只有固定间隔轮询（DirectPoller.java:100），差按键的额度、随时间补回、判断与扣减一步。没有。
- **S51 按权重分配（Weighted Share）**（[X13 限额与流控](x13/README.md)）：搜了 weight、percent、ratio、quota。命中只有 HippyMethodInvoker 的参数类型差异权重和编辑距离计算，没有按比例在几方之间分请求或资源的权重表。没有。
- **S25 约束聚合（Constraint Aggregation）**（[X13 限额与流控](x13/README.md)）：搜了 Math.min、Composite 类的合并、各类 Limit 的来源。最像的是 CompositeCompletionPolicy 的任一满足即结束和 ExitStatus.and 的取严重者，都是当场合并，差长期登记、撤回后重算、只有引擎设生效值。没有。
- **S37 心跳与租约（Heartbeat and Lease）**（[X16 期限与心跳](x16/README.md)）：搜了 heartbeat、lease、expir、idle、lastAccess、watchdog、LAST_UPDATED、Scheduled/Timer/sleep、时间差计算，没有。最像的是 spring-batch-core/src/main/java/org/springframework/batch/core/repository/support/SimpleJobRepository.java:172（每次更新步骤执行都写 lastUpdated），差的是按阈值周期检查的检查者和过期处置扩展点；进程停掉后的记录靠人工调 JobOperator.recover 收尾。
- **S56 代次隔离（Generation Fencing）**（[X16 期限与心跳](x16/README.md)）：搜了 epoch、fence、generation、stale、version、sequence、redelivered，没有专门的换代发号。最像的是 spring-batch-core/src/main/java/org/springframework/batch/core/repository/dao/jdbc/JdbcStepExecutionDao.java:257（带版本号的条件更新，对不上抛异常），差的是换负责人时发号、指令和延后动作带号；版本号每次写都加一，SimpleJobRepository.update 写作业执行前还会用 synchronizeStatus 读回当前版本。远程分块应答按 jobInstanceId 归队（ChunkMessageChannelItemWriter.java:409-411），带 sequence 但接收侧没有比它。
- **S39 改时通知失效（Invalidate on Change）**（[X17 缓存与失效](x17/README.md)）：搜了 cache/evict/invalidate、reload/refresh、unregister/destruction 回调、事务 afterCompletion、ApplicationEvent/Observer/Changed。最像的是 spring-batch-core/src/main/java/org/springframework/batch/core/configuration/support/DefaultJobLoader.java:116 的 reload；差在持有者登记依赖范围和失效回调、改源头时入口逐个通知这两样。确实没有。
- **S40 用时校验（Validate on Use）**（[X17 缓存与失效](x17/README.md)）：搜了 version/generation/epoch、expire/ttl/lastUpdated、lastModified、checksum/digest、BATCH_VERSION。最像的是 spring-batch-core/src/main/java/org/springframework/batch/core/repository/dao/jdbc/JdbcJobExecutionDao.java:345 的 synchronizeStatus（写回前比版本号）；差在它合并的是正在被写的执行记录，不是留着复用的缓存项，也没有重新获取函数。确实没有。

<!-- /gen -->

S56、S57 是清点之后才加的变体，上面这两条是第二遍找漏时专门找的。

## 可信到什么程度

每一步换人做，记录都在 [data/](data/)。

| 步骤 | 做了什么 | 结果 |
|---|---|---|
| 清点 | 14 个分区，730 个文件逐个入账：717 个读了全文，13 个只看了签名 | 141 条机制 |
| 按构形复核 | 另一批人横着看全部三个模块，18 个单元、77 个搜索式补漏 | 补进 2 条，合并 17 条，留下 126 条 |
| 例子页和选型行 | 作者写，另一人核对说明文字和骨架 | 见下 |
| 改规格卡以后改归 | 主持人按新加的 S53、S54、S55 和补过的 S46、S18 改归 18 条，都判部分；8 页例子页跟着改名 | 改归的条目在第二遍里和别的条目一样被逐条核对 |
| 第二遍逐条核对 | 第三批人每条回源码核对归类和说明，7 个单元 | 126 个判定：对 76，改说明 42，换归类或贴合度 7，删 1 |
| 第二遍找漏 | 按构形在全部源码里搜 223 个搜索式，16 个单元；只看了签名的 13 个文件换人读了全文 | 搜出 2 条，换人再看后收 1 条、不收 1 条；另给 11 条加了次要归属；重读的文件没有漏掉的机制 |
| 固定流程贴全 | 第四批人按环节给每张卡片逐步贴源码，7 个单元 | 121 张卡片，615 步；23 张有环节确实不存在，卡片上写了原因；指出 5 处说明写错，主持人回源码核实后都改了 |
| 试写 | 只凭文档写 8 道业务题 | 见下 |

最后是 **126 条：贴合 15，部分 106，对不上 5**。第二遍之前是贴合 21、部分 100：6 条由贴合降成部分，1 条从 S54 换到 S33，1 条删掉（一个类内部的匹配结果缓存，够不上一条机制）。

读的时候请记住这些限度：

- **源码都是静态阅读**，没有构建和运行。页面上标「推断」的，用之前要自己验证。
- **卡片里不评价框架自己的缺陷。** 有些行为和直觉不一样，卡片只写「它这样做，所以自己写的时候该怎么做」。用 Spring Batch 本身时，续跑、跳过、停止、重复提交每一条都要写测试确认。
- **新卡和这一批是同一天写的。** S53、S54、S55 的规则有一部分就是从这个框架读出来的，再拿这个框架的实例去对照它们，「部分」里差的那几条多数是内核和别的框架才有的要求。这些卡的框架依据目前以 Spring Batch 一家为主，取证时另读了 Kafka、RocketMQ、Temporal、Quartz、XXL-JOB 等的源码，只做旁证，没有成批清点。
- **骨架都用 Java 21 编译过，主路径和失败路径另写测试跑过。** 数据库用的是本机的 H2 或内存里的替身，消息通道是内存队列，没有接真的，没有起过多台机器，强杀进程是在替身里模拟的。
- **「没有机制」的文件没有换人重读。** 账本里 85 个文件记的是没有机制（胶水类 35、值对象 17、异常 13、工具 12、其余 8），第二遍只重读了第一遍没读全文的 13 个。零星的遗漏还会有。
- **第二遍改的 42 处说明没有再逐条复核。** 固定流程那一步顺带看过其中一部分，查出 5 处。
- **清点、复核、写页都由同一档模型完成**，会犯同类的错。
- **脚本保证的**是：文件都入了账、位置真实、源码块逐字一致、骨架能编译、每条规则在骨架里有标注。归类对不对、规则是不是真做到了，脚本保证不了。
- **「贴合」和「部分」有主观成分**，相差一两条不必当真。

### 例子页和选型行的核对

写页的人不核对自己写的页。核对的人要回源码找依据，要把骨架真跑起来，还要专门想「照抄会出什么事」。

| 轮次 | 页 | 查了多少条说法 | 改了多少条 | 骨架改了多少处 |
|---|---:|---:|---:|---:|
| 第一轮：全部例子页 | 21 | 506 | 41 | 42 |
| 第二轮：规格卡补过以后对着新卡重写规则的页 | 5 | 只看改动处 | 见下 | 见下 |

记录在 [data/check/](data/check/)。核对的人把每页骨架都真跑了一遍（逐点模拟中断、抛错、结果不明、接手、并发），下面这些是跑出来或对着源码查出来的，已经改掉：

- **计数放在内存里。** [块里逐项重试](x7/S44-retry-then-skip.md)跳过了几条原来记在对象字段上，重跑就清零，和额度页打架。改成只从记录表里数。
- **先查后改不在一个事务里。** [每批存位置](x15/S53-checkpoint-per-chunk.md)出错后查版本和改状态原来是事务外的两步；去重键原来不是件自带的流水号。两处都改了，并补了续做前校验位置。
- **停与做完同时到，结局取决于时序。** [叫停长任务](x10/S55-cooperative-stop.md)原来会把被叫停的批次记成完成；定时任务还能把已停的批次拉起来；位置按已处理笔数记，名单改过以后会漏发或重发。改成在锁里裁决、首次开跑和人工续做分成两个入口、位置记最后一张单据的编号。
- **迟到的旧结果盖掉新结果。** [切成几份分头做](x11/S18-split-and-aggregate.md)里超时的旧任务在重跑成功以后才抛错，把已完成改回了失败。改成已成功的不覆盖。
- **重启以后积压的应答认不出来。** [分块发出去](x11/S18-dispatch-and-collect.md)重启时原来把积压的应答全丢掉、全部重发。改成先收完积压的再发，登记过的迟到应答照样记账。
- **两个执行者抢同一个输出文件。** [续写前先截断](x15/S53-truncate-output-on-restart.md)里第二个执行者会新建空的临时文件并覆盖正式文件，跑出过 0 字节的结果。改成用单独的锁文件包住生成和改名，并给已提交部分加了内容指纹。
- **失败的那一步被删掉以后任务照样放行。** [做完的步骤跳过](x15/S53-skip-finished-steps.md)原来只看剩下的步骤是否都做完。改成拒绝。
- **超限的那批先进了缓冲再抛错。** [提交前一次写出](x11/S19-buffer-until-commit.md)里事务体接住异常以后照样写出了。改成先查后进。
- **别的线程读到了后来被撤掉的值。** [内存状态跟着事务退回](x5/NEW-snapshot-restore.md)的累计值改成提交以后才换出去。
- **对框架行为的说法写宽了。** 41 条里多数是这一类：例如「开了容错，写失败后会逐条重做」实际只在写抛的是可跳过的异常时才这样；「重复声明的转移不报错」这类按源码改成了具体的条件，并在骨架里自己查重。

第二轮是规格卡补了内容以后做的：S46 补了坏件额度，S18 补了切分与合并，[坏件容忍额度](x7/S46-skip-quota.md)、[逐条重做找坏件](x15/S53-scan-for-bad-item.md)、[切成几份分头做](x11/S18-split-and-aggregate.md)、[分块发出去，收齐了才算完](x11/S18-dispatch-and-collect.md) 四页和自己写的[回调收件记录](../own/x8/S54-callback-inbox.md)对着新卡重写了规则和骨架，改完重新编译、重新跑。主要改动：

- 坏件数按批次号跨重跑累计，记一条和数一次在同一把锁里；批次号带内容指纹。两个线程各 2000 轮真跑过，额度没有被冲破。
- 逐条重做时「已有定论」按件的键记，提交结果不明的那条钉住，不接着往下。
- 重跑时在途和结果不明的份先查单，查明没做成才补发；原来是直接重发。清单在发第一块之前整张落库。
- 收件记录页去掉了 30 天清理，改成长期留键；指纹只算业务字段。

### 试写

出 8 道业务题，每道换一个没参与过的人，只给他仓库入口，看他多久找到页、照着写出来的代码对不对。改完文档再换 8 个人做同样的题。题目在 [TRIAL_TASK.md](../TRIAL_TASK.md)（D1 到 D8），产出在 [data/audit/trial/](data/audit/trial/)。

| 题 | 第一轮：第几个文件到要用的页 | 第二轮 | 第二轮的代码 |
|---|---|---|---|
| D1 流水文件逐批入账，重启接着跑 | 第 3 个，但骨架要把整个文件读进内存，怎么确认原来那个进程没了也没说 | 第 3 个 | 编译通过；四处模拟中断、坏行、锁被占、旧执行者写入被拒、300 万行都跑通 |
| D2 同一账期提交两次，失败的接着跑 | 第 3 个，又开了两页；受理页的骨架没有把进度和业务放进同一事务，三页的状态对不齐 | 第 3 个 | 编译通过；在跑和跑完再提交被拒、失败后续做、结果不明、`Error`、50 路并发都跑过 |
| D3 叫停批量代发，改好名单接着发 | 第 3 个，但只记一个位置，改过已发的单据会被悄悄跳过；请停的时刻没有落库 | 第 3 个 | 编译通过；批间叫停后续发、改已发单据被拒、超时不明后人工定论、停不下时巡检报出都跑过 |
| D4 整批写库，坏记录跳过并限额 | 第 3、4 个，两页的骨架拼不起来，第一版因此停早了 | 第 3 个 | 编译通过；混着两种坏行、中途停机续跑、50 条和 51 条坏、原样重跑、库连不上、整批全坏都跑过 |
| D5 按分行切 40 份并行，只补失败的 | 第 3 个，没有跨进程的占用；怎么判断旧任务停没停没有交代 | 第 3 个 | 编译通过；只补失败的 3 份、超时记未知且旧任务写不进、第二个执行者被拒都跑过 |
| D6 大表迁移，旧表还在写 | 第 3 个，但那一页只管全量那一遍，迁过以后的修改和删除会丢，增量没有页 | 第 3 个 | 编译通过；中断续跑、增量先于旧值写入、删改插、提交结果不明、超时限 8 项都跑过 |
| D7 三种行的对账文件 | 第 3 个，骨架会把账号带进异常消息（试写的人实测出来的），切法写死在分派器里 | 第 3 个 | 编译通过；正常文件入账，11 种坏文件一笔没入，2 种错配置起不来 |
| D8 导出大文件，续写不重不缺带头尾 | 第 3 个，又开了第二页；两页做法不一，对方取走文件以后重跑会再出一份 | 第 3 个 | 编译通过；5 处模拟中断后续跑逐字节一致、取走后不重出、总数不符、文件截短、账号含分隔符都跑过 |

不算任务书本身，从 `archs/README.md` 数起。数据库、银行、文件下游都是内存里的替身，没有接真的，没有真杀进程。

两轮都是第 3 个文件就到了页，路由没有出过问题。第一轮的问题集中在两处：一道题常常要两页一起用，两页的骨架各自完整却拼不到一起；骨架照抄会出事的地方，试写的人一跑就撞上。

第一轮后改的（12 页的规则和骨架，其中 8 页改动大）：

- **两页怎么拼**。入口页加了一张「常一起用的几页」表，定了每一组以哪页的骨架为底；被点到的页各加一节「和某页合着用」，写明接口名听谁的、取哪几条规则、两页说法不一样时听谁的。
- [每批存位置](x15/S53-checkpoint-per-chunk.md)：输入改成可重开的行来源，边读边算指纹，内存只留一批；「确认原来那个没了」给了三种机器能判的办法；位置和账目同一事务时，换代以后读回位置自己续，不用等人。
- [业务键受理](x8/S54-same-business-key.md)：加了第二块骨架，受理记录和进度是同一行，分批提交；任何一种放开都换尝试号，在办的只能先放成结果不明。
- [叫停长任务](x10/S55-cooperative-stop.md)：从只记一个位置改成逐笔记意图和结果；每批开头拿名单和账本核对，已发的单据被改、被撤就停下列出来；请停的人和时刻落库，另有巡检报出超时没停的；结果不明有了人工定论的入口。
- [逐条重做找坏件](x15/S53-scan-for-bad-item.md)和[坏件额度](x7/S46-skip-quota.md)：接口名统一成一套；解析坏和写入坏按行号顺序记和数；文件里重复的流水号按坏件记；认不出的异常两页说一样的话。
- [切成几份分头做](x11/S18-split-and-aggregate.md)：开工先在库里占住并拿尝试号；写业务前在同一事务里核对尝试号；固定键的清单怎么查盖满。
- [按键续页](x15/S53-resume-by-sort-key.md)：加了一节「和增量追赶合着用」和第二块骨架：先开始记变更再跑全量，两路都按行版本条件写，删除留记号，标记写成才清、只清取到的那几行。
- [按行内容分派](x1/S02-dispatch-by-line-pattern.md)：异常消息和堆栈里不带原值；每条路由带自己的切法；入账改成整份一个事务；加一种行类型要动哪几处写成了规则，漏改编译不过或启动失败。
- [截掉多写的再续写](x15/S53-truncate-output-on-restart.md)和[页眉尾行](x12/NEW-header-footer-callback.md)：完成与否认落库的状态，不看文件在不在；工作目录和取数目录分开；改名前读回对账；写进文件的字段按白名单校验。

改完每页换人复核：只看「照着写」一节，把骨架抽出来另写测试跑。12 页查了 263 条规则和边界情况，说明文字改 36 处，骨架改 24 处，记录在 [data/check/](data/check/) 的 `t1` 到 `t8`。复核查出来并改掉的，要紧的几处：

- 写进度是先读后写两步，只在内存替身里才对，照抄到真库会盖掉接手者的进度。收成一条带期望版本的条件写。（每批存位置）
- 人解开占用以后，旧进程如果还活着，新执行还没轮到的份它照样能写。改成只认账期最新的尝试号。（切成几份）
- 银行调成功但记「已发」失败时，批次被记成「失败」。改成从记下意图到记下结论之间抛错一律记「结果不明」。（叫停长任务）
- 生成完、改名前文件被改过（笔数金额不变）照样交付。改名前再比一次长度和指纹。（续写）
- 账号错进金额位能通过格式检查，尾行不符时消息里打出的合计就是账号。消息改成只说哪一项不符。（按行分派）
- 记结局时库断了，原来的异常被盖掉。几页都改成挂在原异常上。

第二轮代码都写对并跑通了，路也没有走岔，又挑出这些，也已改掉，改完同样换人把改动处核对了一遍（`data/check/` 的 `u1` 到 `u7`）：

- **骨架变长以后不知道哪些能省。** 改过的页，骨架前面都加了一张表：分几块、各管哪几条规则、什么条件下能省。复核的人照表把「能省」的块真删掉，确认剩下的还能编译。存储一律写成接口，内存实现另放，业务计算不放在存储层。
- [业务键受理](x8/S54-same-business-key.md)：写结论的那次提交落库了但没回音时，原来回「已暂停受理」，实际已经结完。改成按库里的最终状态回话。记录加了最后推进时间和一个查「停太久的在办、不明」的方法。能不能自动接手和[每批存位置](x15/S53-checkpoint-per-chunk.md)那页说法不同，写明了各自的条件。
- [切成几份分头做](x11/S18-split-and-aggregate.md)：按分行这类固定键切原来只有一句话，骨架改成号段和固定键两种都能表达；切的时候核对期望份数，关账前拿当时的主数据再对一次。写业务和记成功合成了一个方法。
- [按键续页](x15/S53-resume-by-sort-key.md)：两块骨架原来拼不起来，第二块补成迁表能直接用的（取页、取上界、带位置提交、全量主循环）。进度里存变更记录的代次，中断期间变更记录停过又开的，续跑被拒。位置和数据同一事务时，提交没回音可以换代以后读回位置自己续，和每批存位置那页说法对齐。
- [按行内容分派](x1/S02-dispatch-by-line-pattern.md)：拒收以后原行和两边的合计没处看，加了和入账并列的拒收记录接口；「整份不要」统一成一种异常；补了带字符集、边读边数行的读文件一段，和按字节定长的切法（半个汉字落在边界上会报出来）。
- [截掉多写的再续写](x15/S53-truncate-output-on-restart.md)：需求说「边算边写」时容易让导出和上游计算同时跑，加了一条规则：上游算完、范围和总数定死以后才导出。同一个进程里两个线程跑同一批，文件锁挡不住（在 macOS 上试出来的），改成先在进程内登记。
- [叫停长任务](x10/S55-cooperative-stop.md)：请停要记谁、何时、为什么；线程被中断停下的单列一个「中断待续」状态。复核时测出请停落在自查之后、看中断标志之前会记错状态，已改。
- [逐条重做找坏件](x15/S53-scan-for-bad-item.md)和[坏件额度](x7/S46-skip-quota.md)：坏件记录要不要独立提交，两页说法对不上，写清了；「批」一词两个意思，统一成「任务」和「块」；作底的骨架加了告警出口。
- 每批存位置那页写着「限 32MB 堆跑完 300 万行」，试写的人照页面骨架复现不出来：那次只量了读文件这一侧。写准了。

**还没解决的**：

- 数据库、银行、文件下游、变更记录都没有接真的，没有起过多台机器，强杀进程和断电只在替身里模拟。复核时有几页接过内嵌的 H2；PostgreSQL、MySQL 上的锁、撞键等待、系统视图这些说法是按一般知识写的，页面上标了「没有验证」。
- 改过的页都在 330 到 450 行，超过任务书建议的 300 行（两块骨架的 400 行）。能省的部分靠骨架前面那张表说明，没有另给一份短的骨架。
- 第二轮试写之后的改动只核对过，没有再找人试写。
- 试写时指出的规格卡缺口没有动，列在上面「可以改规格卡的地方」。
- 「整份加增量」目录里还没有卡，[按键续页](x15/S53-resume-by-sort-key.md)的第二块骨架是照 S53 加 S34 拼出来的；源表没有版本号时的做法只有文字，没有骨架，没有跑过。
- 代次隔离（S56）、按时刻表触发（S57）在这个框架里没有实例，选型页指到规格卡，没有例子页，也没有试写。
- 8 道题都是批量任务里常见的需求，冷门需求好不好找没有试过。

## 重跑检查

```bash
git clone --depth 1 -b v6.1.1 https://github.com/spring-projects/spring-batch ../spring-batch-6.1.1
python3 -I -B tools/arch_build.py spring-batch           # 重新合成，生成路由表、选型页、变体页、卡片
python3 -I -B tools/arch_check.py spring-batch all       # 字段、位置、入账、链接
python3 -I -B tools/arch_audit.py check spring-batch     # 第二遍复核的产出
python3 -I -B tools/arch_flow.py check spring-batch      # 每张卡片的环节是否都交代了
python3 -I -B tools/arch_skel.py spring-batch            # 编译全部骨架、查规则落点，需要 JDK 21
python3 -I -B tools/excerpt_check.py --summary ../spring-batch-6.1.1 archs/spring-batch/x*/*-*.md archs/spring-batch/x*/cases/*.md
```
