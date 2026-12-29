# Spring Framework 7.1.1：证据和可信程度

[← 按需求找写法](README.md) · [方法](../METHOD.md)

源码固定在 [v7.1.1](https://github.com/spring-projects/spring-framework/tree/v7.1.1)（`e800fef5`）。只看随框架发布的主代码：4,709 个源文件，每个都入了账。文档示例、构建脚本、测试代码、只有说明的 `package-info`、重新打包的第三方库不在内，数目见 [zones.json](data/zones.json)。

## 各构形有多少实例

<!-- gen:matrix -->

| 构形 | 变体 | 贴合 | 部分 | 例子页 |
|---|---|---:|---:|---|
| [X01 插件](x1/README.md) | S01 接口表（Ops Table） | 56 | 31 | [message-source](x1/S01-message-source.md)、[single-method-callback](x1/S01-single-method-callback.md)、[sql-parameter-source](x1/S01-sql-parameter-source.md) |
|  | S02 注册与匹配表（Registry + Match Table） | 29 | 7 | [handler-method-mapping](x1/S02-handler-method-mapping.md)、[overridable-defaults](x1/S02-overridable-defaults.md)、[routing-data-source](x1/S02-routing-data-source.md)、[sub-protocol-handler](x1/S02-sub-protocol-handler.md) |
|  | S03 可切换策略（Switchable Policy） | — | 37 | [classpath-detect](x1/S03-classpath-detect.md)、[default-slot](x1/S03-default-slot.md)、[key-generator](x1/S03-key-generator.md) |
|  | S04 认领链（Claim Chain） | 32 | 7 | [argument-resolver-composite](x1/S04-argument-resolver-composite.md)、[error-translation-chain](x1/S04-error-translation-chain.md)、[protocol-resolver](x1/S04-protocol-resolver.md) |
| [X02 自注册与装配](x2/README.md) | S32 自注册（Self-Registration） | 23 | 18 | [annotated-method](x2/S32-annotated-method.md)、[collect-by-type](x2/S32-collect-by-type.md)、[component-scan](x2/S32-component-scan.md)、[config-callbacks](x2/S32-config-callbacks.md)、[spring-factories](x2/S32-spring-factories.md) |
|  | S14 依赖就绪与聚合装配（Deferred Readiness + Aggregate Assembly） | — | 3 | [depends-on](x2/S14-depends-on.md) |
|  | S17 每租户实例（Per-tenant Instance） | — | 2 | [per-connection-handler](x2/S17-per-connection-handler.md) |
| [X03 表驱动](x3/README.md) | S24 操作定义表（Operation Definition Table） | — | 8 | [transaction-attribute](x3/S24-transaction-attribute.md) |
|  | S28 声明式字段表（Declarative Field Table） | 2 | 4 | [named-value](x3/S28-named-value.md) |
|  | S23 规则表（Rule Table） | — | 3 | [url-handler-filter](x3/S23-url-handler-filter.md) |
|  | S05 例外表（Quirk Table） | 2 | 4 | [rollback-rules](x3/S05-rollback-rules.md) |
|  | S50 分层取值（Layered Settings） | — | 1 |  |
|  | S52 对接方参数表（Peer Parameter Table） | — | — |  |
|  | S30 单一事实源（Single Source of Truth） | — | 2 | [instrumented-method](x3/S30-instrumented-method.md) |
| [X04 对接](x4/README.md) | S07 中立中间表示（Neutral Intermediate Representation） | 20 | 12 | [exception-translator](x4/S07-exception-translator.md)、[property-source](x4/S07-property-source.md)、[provider-adapter](x4/S07-provider-adapter.md) |
|  | S06 能力协商与回退（Capability Negotiation + Fallback） | 6 | 3 | [media-type-negotiation](x4/S06-media-type-negotiation.md)、[optional-capability-interface](x4/S06-optional-capability-interface.md) |
|  | S29 可扩展接口契约（Extensible Interface Contract） | — | — |  |
| [X05 步骤链与撤销](x5/README.md) | P01 MyLuncher 顺序步骤链 | — | 63 | [fixed-steps-with-callback](x5/P01-fixed-steps-with-callback.md)、[fixed-steps-with-overrides](x5/P01-fixed-steps-with-overrides.md)、[listed-steps](x5/P01-listed-steps.md)、[plain-sequence](x5/P01-plain-sequence.md) |
|  | S08 可逆步骤梯（Reversible Step Ladder） | — | — | [lifecycle-rollback-on-failure](x5/S08-lifecycle-rollback-on-failure.md) |
|  | S09 作用域资源（Scope-bound Resource） | 1 | 39 | [destroy-in-dependency-order](x5/S09-destroy-in-dependency-order.md)、[request-destruction-callback](x5/S09-request-destruction-callback.md)、[restore-previous-context](x5/S09-restore-previous-context.md)、[template-borrow-return](x5/S09-template-borrow-return.md) |
| [X06 先验后提交](x6/README.md) | S11 校验后原子提交（Validate-then-Commit） | — | 3 | [stage-then-commit](x6/S11-stage-then-commit.md) |
|  | S10 三段式协商（Three-phase Negotiation） | — | — |  |
| [X07 重试与升级](x7/README.md) | S13 乐观重试环（Optimistic Retry Loop） | — | — |  |
|  | S44 退避重试（Backoff Retry） | 2 | 2 | [declarative-retry](x7/S44-declarative-retry.md)、[reconnect-loop](x7/S44-reconnect-loop.md)、[retry-with-backoff](x7/S44-retry-with-backoff.md) |
|  | S12 升级阶梯（Escalation Ladder） | — | 2 | [transport-fallback](x7/S12-transport-fallback.md) |
|  | S45 熔断与回退（Circuit Breaker） | — | 1 |  |
|  | S46 死信转存（Dead Letter） | — | — |  |
| [X08 状态机](x8/README.md) | P02 statemachine 审批流状态机 | — | 12 | [cas-advance](x8/P02-cas-advance.md)、[state-methods](x8/P02-state-methods.md) |
|  | S42 一次性凭据（One-Time Credential） | — | — |  |
|  | S54 幂等受理（Idempotent Receipt） | — | — |  |
| [X09 数据流图](x9/README.md) | P03 pipeliner 流式数据流图 | — | — |  |
| [X10 发布与下线](x10/README.md) | S15 两段式生命周期（Two-phase Lifecycle） | 1 | 15 | [build-then-publish](x10/S15-build-then-publish.md)、[executor-lifecycle](x10/S15-executor-lifecycle.md) |
|  | S16 关闸排空（Gate and Drain） | — | 4 | [pause-and-drain](x10/S16-pause-and-drain.md) |
|  | S55 协作式停止（Cooperative Stop） | — | — |  |
|  | 规格卡以外的新写法 | — | 1 |  |
| [X11 异步与延后](x11/README.md) | S18 请求对象与完成回调（Request Object + Completion） | 3 | 8 | [async-return-value](x11/S18-async-return-value.md)、[deferred-result](x11/S18-deferred-result.md)、[send-and-wait](x11/S18-send-and-wait.md) |
|  | S19 边界兑现（Settle at the Boundary） | 5 | 15 | [before-commit-actions](x11/S19-before-commit-actions.md)、[buffer-until-ready](x11/S19-buffer-until-ready.md)、[collect-then-process](x11/S19-collect-then-process.md)、[transactional-event-listener](x11/S19-transactional-event-listener.md) |
|  | S21 事件位与单消费者（Event Bits + Single Consumer） | 1 | 2 | [ordered-delivery](x11/S21-ordered-delivery.md) |
|  | S57 按时刻表触发（Schedule Trigger） | — | 1 |  |
| [X12 钩子](x12/README.md) | S20 事件通知链（Notifier Chain） | 14 | 7 | [application-event](x12/S20-application-event.md)、[isolated-listeners](x12/S20-isolated-listeners.md) |
|  | S22 钩子点与裁决栈（Hook Points and Verdict Stack） | 12 | 1 | [collect-all](x12/S22-collect-all.md)、[exclude-filter](x12/S22-exclude-filter.md)、[handler-interceptor](x12/S22-handler-interceptor.md) |
|  | S41 同接口套层（Same-Interface Wrapper Stack） | 23 | 4 | [delegating-decorator](x12/S41-delegating-decorator.md)、[exchange-filter](x12/S41-exchange-filter.md)、[web-filter-chain](x12/S41-web-filter-chain.md) |
|  | S43 先缺省后定制（Defaults Then Customizers） | 11 | 3 | [mutate-in-place](x12/S43-mutate-in-place.md) |
|  | 规格卡以外的新写法 | 6 | — | [collect-contributions](x12/NEW-collect-contributions.md)、[relay-rewrite](x12/NEW-relay-rewrite.md) |
| [X13 限额与流控](x13/README.md) | S26 层级配额记账（Hierarchical Charge） | — | — |  |
|  | S27 双水位背压（Dual-watermark Backpressure） | — | — |  |
|  | S47 按键限速（Rate Limit） | — | — |  |
|  | S48 并发名额（Concurrency Permits） | 1 | 1 | [concurrency-throttle](x13/S48-concurrency-throttle.md) |
|  | S49 硬上限（Hard Cap） | — | 6 | [hard-cap](x13/S49-hard-cap.md) |
|  | S51 按权重分配（Weighted Share） | — | — |  |
|  | S25 约束聚合（Constraint Aggregation） | — | — |  |
|  | 规格卡以外的新写法 | 1 | 4 | [demand-backpressure](x13/NEW-demand-backpressure.md)、[drop-or-disconnect](x13/NEW-drop-or-disconnect.md)、[spill-to-disk](x13/NEW-spill-to-disk.md) |
| [X14 上下文契约](x14/README.md) | S31 上下文契约（Context Contract） | 2 | 8 | [bound-context](x14/S31-bound-context.md)、[state-guard](x14/S31-state-guard.md)、[sync-only-type](x14/S31-sync-only-type.md)、[transaction-required](x14/S31-transaction-required.md) |
| [X15 恢复与对账](x15/README.md) | S33 意图日志与重放（Intent Log and Replay） | — | — |  |
|  | S34 待办标记与重做（Dirty Mark and Redo） | — | — |  |
|  | S35 期望状态对账（Desired-State Reconcile） | — | 1 | [scheduler-registration](x15/S35-scheduler-registration.md) |
|  | S53 进度位点续做（Progress Cursor Resume） | — | — |  |
| [X16 期限与心跳](x16/README.md) | S36 请求期限与超时处置（Request Deadline and Timeout Handler） | 1 | 4 | [async-timeout](x16/S36-async-timeout.md) |
|  | S37 心跳与租约（Heartbeat and Lease） | — | 6 | [lazy-expiry](x16/S37-lazy-expiry.md)、[session-heartbeat](x16/S37-session-heartbeat.md) |
|  | S56 代次隔离（Generation Fencing） | — | — |  |
| [X17 缓存与失效](x17/README.md) | S38 未命中填充（Fill on Miss） | 6 | 37 | [cache-get-loader](x17/S38-cache-get-loader.md)、[derived-table](x17/S38-derived-table.md)、[load-and-evict](x17/S38-load-and-evict.md)、[view-cache](x17/S38-view-cache.md) |
|  | S39 改时通知失效（Invalidate on Change） | 2 | 9 | [advice-changed](x17/S39-advice-changed.md)、[cascade-reset](x17/S39-cascade-reset.md) |
|  | S40 用时校验（Validate on Use） | 1 | 8 | [conditional-request](x17/S40-conditional-request.md)、[drop-on-failure](x17/S40-drop-on-failure.md)、[message-reload](x17/S40-message-reload.md)、[refreshable-script](x17/S40-refreshable-script.md) |
| **合计** | | **263** | **409** | |

另有 [46 处对不上任何构形](out.md)。

<!-- /gen -->

「贴合」：固定流程、扩展点、检查三样都对得上。「部分」：缺一样，或者写法不同。数的是机制，不是代码量；一条机制只在主归属里数一次。

## 看出来的事

**框架最常用的是「可插拔」和「钩子」。** X01 和 X12 占了贴合实例的大半。业务代码里最值得照抄的也是这两类。

**多步流程大多不是步骤链。** X05/P01 的 63 条里没有一条完全贴合：几乎都是步骤写死在一个方法里，由子类覆盖或回调填空。步骤稳定时就写死，步骤会随需求增减时才登记成清单；连扩展位置都不需要时，一个方法顺序调用就够了。四种写法见 [x5](x5/README.md)。

**很多规则没有人查。** 卡片里「写错了谁来拦」一节常常是「无」或「静默」：键写错走默认库，监听者抛错后面的都收不到，回调忘了归还没人提醒。例子页把这些坑写成了规则，业务代码要比框架查得更严。

**框架自己的说明文字也靠不住。** 第二遍逐条回源码时，三成多的条目要改说明，改得最多的是「什么时候报错」：写成启动时报错的，实际常常是第一次用到才报，或者只记一行日志。照着写的时候，凡是「框架会拦」的说法都要自己验证。

## 细分成了哪些写法

每个变体下按「照它写出来的代码结构不一样」分成几种写法，每条实例都归到了其中一种。「新写法」是构形对得上、规格卡里没有合适变体的。当时只有一个框架的证据，说好等 Spring Security、Spring Boot 做完再决定哪些进规格卡。2026-12-25 三个项目都对完，有两种进了规格卡：X08 下的 [S42 一次性凭据](../../shapes/S42-one-time-credential.md)，X12 下的 [S43 先缺省后定制](../../shapes/S43-defaults-then-customize.md)；这里「让各模块往同一个对象上加配置」的 14 条改归 S43（11 条贴合、3 条部分）。

同一天四个项目都对完以后，规格卡又加了 8 个变体（S44 到 S51），这一批有 14 条改归：退避重试和断线重连 4 条归 [S44 退避重试](../../shapes/S44-backoff-retry.md)（2 条贴合、2 条部分）；测试上下文加载失败到阈值就不再加载的 1 条归 [S45 熔断与回退](../../shapes/S45-circuit-breaker.md)（部分，只有熔断的前一半）；限同时在跑几个的 2 条归 [S48 并发名额](../../shapes/S48-concurrency-permits.md)（1 条贴合、1 条部分）；单次操作死上限的 6 条归 [S49 硬上限](../../shapes/S49-hard-cap.md)（都是部分）；按消息码从具体到通用逐级找文案的 1 条归 [S50 分层取值](../../shapes/S50-layered-settings.md)（部分）。另有 6 条 S37 的实例没换变体，按补过的卡（加了「自己去续」「主动去探」两种站位）重写了「和标准写法差在哪」。改归前每条都回源码按新卡重新对过，再由另一人独立核对。X07 下已经没有新写法；X13 下还留着的新写法是「下游要多少给多少」「满了丢最旧的或断开」「内存放不下转磁盘」。

<!-- gen:split -->

| 构形 | 变体 | 写法 | 实例 | 例子页 |
|---|---|---|---:|---|
| [X01 插件](x1/README.md) | S01 | 接口里必做的抽象、可选的给默认实现 | 45 | [S01-sql-parameter-source](x1/S01-sql-parameter-source.md) |
|  | S01 | 抽象基类走完主流程，子类只填空 | 9 | [S01-message-source](x1/S01-message-source.md) |
|  | S01 | 可选能力另开子接口，探到了才用 | 8 | [S06-optional-capability-interface](x4/S06-optional-capability-interface.md) |
|  | S01 | 只有一步可换，传一个单方法接口 | 25 | [S01-single-method-callback](x1/S01-single-method-callback.md) |
|  | S02 | 按键精确查表，重复和查不到都报错 | 7 | [S02-sub-protocol-handler](x1/S02-sub-protocol-handler.md) |
|  | S02 | 键从上下文或配置来，再查表选目标 | 7 | [S02-routing-data-source](x1/S02-routing-data-source.md) |
|  | S02 | 一个请求能对上多条，按固定规则挑最具体的 | 11 | [S02-handler-method-mapping](x1/S02-handler-method-mapping.md) |
|  | S02 | 内置一套，使用方按同一个键换掉几项 | 11 | [S02-overridable-defaults](x1/S02-overridable-defaults.md) |
|  | S03 | 启动时定一个，有默认，可整个换掉 | 26 | [S03-default-slot](x1/S03-default-slot.md) |
|  | S03 | 全局缺省，每个使用点可另点一个 | 5 | [S03-key-generator](x1/S03-key-generator.md) |
|  | S03 | 没指定就按装了哪个依赖来挑 | 6 | [S03-classpath-detect](x1/S03-classpath-detect.md) |
|  | S03 | 运行中按名字切换，出错退回默认 | — | 没有，照规格卡 |
|  | S04 | 先问谁能接，再让他做 | 11 | [S04-argument-resolver-composite](x1/S04-argument-resolver-composite.md) |
|  | S04 | 挨个直接试，认不了就换下一个 | 22 | [S04-protocol-resolver](x1/S04-protocol-resolver.md) |
|  | S04 | 出错后挨个问谁能处理这个错误 | 6 | [S04-error-translation-chain](x1/S04-error-translation-chain.md) |
| [X02 自注册与装配](x2/README.md) | S32 | 按类型向容器要一遍，排好序用 | 15 | [S32-collect-by-type](x2/S32-collect-by-type.md) |
|  | S32 | 扫方法注解逐个登记，对象没了就撤掉 | 6 | [S32-annotated-method](x2/S32-annotated-method.md) |
|  | S32 | 扫包收下带标记的类 | 5 | [S32-component-scan](x2/S32-component-scan.md) |
|  | S32 | 每个 jar 带一份清单，启动时合并 | 7 | [S32-spring-factories](x2/S32-spring-factories.md) |
|  | S32 | 同一个登记器递给各模块挨个填 | 8 | [S32-config-callbacks](x2/S32-config-callbacks.md) |
|  | S14 | S14 依赖就绪：声明先建谁，停机反着来 | 3 | [S14-depends-on](x2/S14-depends-on.md) |
|  | S17 | S17 每个连接各一份实例，断开就销毁 | 2 | [S17-per-connection-handler](x2/S17-per-connection-handler.md) |
| [X03 表驱动](x3/README.md) | S24 | S24 对外操作总表（带权限、幂等、审计） | — | 没有，照规格卡 |
|  | S24 | 每个方法声明事务、缓存这类单一横切参数 | 4 | [S24-transaction-attribute](x3/S24-transaction-attribute.md) |
|  | S24 | 声明调外部接口的清单，代码自动生成 | 2 | 没有，照规格卡 |
|  | S24 | 固定枚举带几列开关，通用代码来查 | 2 | 没有，照规格卡 |
|  | S28 | S28 声明字段表：类型、必填、默认值统一校验 | 4 | [S28-named-value](x3/S28-named-value.md) |
|  | S28 | 启动时按清单查配置项齐不齐 | 2 | 没有，照规格卡 |
|  | S23 | 按路径模式查表，先中先用 | 3 | [S23-url-handler-filter](x3/S23-url-handler-filter.md) |
|  | S23 | S23 决策表：条件加动作，可整表校验替换 | — | 没有，照规格卡 |
|  | S05 | 按异常或错误码挑处理结果，只记例外 | 4 | [S05-rollback-rules](x3/S05-rollback-rules.md) |
|  | S05 | 点名的版本、客户、型号挂特殊处理 | 1 | 没有，照规格卡 |
|  | S05 | 个别提示文案按固定键名覆盖 | 1 | 没有，照规格卡 |
|  | S50 | 同一句文案从具体到通用逐级找，先找到的算数 | 1 | 写法一样，用 [spring-cloud 的例子页](../spring-cloud/x3/S50-layered-override.md) |
|  | S52 | 一个对接方一行接入参数 | — | 没有，借 [spring-security 的例子页](../spring-security/x3/S52-counterparty-table.md) |
|  | S30 | S30 清单只写一次，名单和分发都从它展开 | 1 | [S30-instrumented-method](x3/S30-instrumented-method.md) |
|  | S30 | 从已有声明反推另一份东西 | 1 | 没有，照规格卡 |
| [X04 对接](x4/README.md) | S07 | 各家的报错翻成自家一套 | 6 | [S07-exception-translator](x4/S07-exception-translator.md) |
|  | S07 | 同一个值几处来源，按顺序取 | 8 | [S07-property-source](x4/S07-property-source.md) |
|  | S07 | 每家包一层适配器，进出都翻 | 18 | [S07-provider-adapter](x4/S07-provider-adapter.md) |
|  | S06 | 两边各报清单，求交挑一个 | 3 | [S06-media-type-negotiation](x4/S06-media-type-negotiation.md) |
|  | S06 | 有能力走快路，没有走通用路 | 6 | [S06-optional-capability-interface](x4/S06-optional-capability-interface.md) |
|  | S29 | S29 可扩展接口契约 | — | 没有，照规格卡 |
| [X05 步骤链与撤销](x5/README.md) | 不搭框架 | 不用搭：一个方法顺序调用 | 4 | [P01-plain-sequence](x5/P01-plain-sequence.md) |
|  | P01 | 步骤登记成清单逐个跑 | 5 | [P01-listed-steps](x5/P01-listed-steps.md) |
|  | P01 | 步骤写死，子类覆盖几步 | 43 | [P01-fixed-steps-with-overrides](x5/P01-fixed-steps-with-overrides.md) |
|  | P01 | 步骤写死，处理逻辑传回调 | 11 | [P01-fixed-steps-with-callback](x5/P01-fixed-steps-with-callback.md) |
|  | S08 | S08 可逆步骤梯 | — | [S08-lifecycle-rollback-on-failure](x5/S08-lifecycle-rollback-on-failure.md) |
|  | S09 | 借来用一下，当场就还（业务只写中间那步） | 17 | [S09-template-borrow-return](x5/S09-template-borrow-return.md) |
|  | S09 | 一次操作里多处要用同一份资源 | 5 | [S09-template-borrow-return](x5/S09-template-borrow-return.md) |
|  | S09 | 临时换掉身份或上下文，做完换回原来的 | 8 | [S09-restore-previous-context](x5/S09-restore-previous-context.md) |
|  | S09 | 边做边登记归还，请求或会话结束时一起还 | 6 | [S09-request-destruction-callback](x5/S09-request-destruction-callback.md) |
|  | S09 | 常驻组件建好就登记，停机按依赖倒序关 | 4 | [S09-destroy-in-dependency-order](x5/S09-destroy-in-dependency-order.md) |
| [X06 先验后提交](x6/README.md) | S11 | S11 校验后原子提交 | 3 | [S11-stage-then-commit](x6/S11-stage-then-commit.md) |
|  | S10 | S10 三段式协商 | — | 没有，照规格卡 |
| [X07 重试与升级](x7/README.md) | S44 | 有人等结果的退避重试 | 2 | [S44-retry-with-backoff](x7/S44-retry-with-backoff.md) |
|  | S44 | 没人等结果的断线重连 | 2 | [S44-reconnect-loop](x7/S44-reconnect-loop.md) |
|  | S45 | 熔断加回退：连着出错就先不调，给备用结果 | 1 | 写法一样，用 [spring-cloud 的例子页](../spring-cloud/x7/S45-circuit-breaker-fallback.md) |
|  | S46 | 重试用完转死信，存成了才算处理掉 | — | 没有，借 [spring-cloud 的例子页](../spring-cloud/x7/S46-dead-letter.md) |
|  | S12 | S12 升级阶梯 | 2 | [S12-transport-fallback](x7/S12-transport-fallback.md) |
|  | S13 | S13 乐观重试环 | — | 没有，借 [flowable 的例子页](../flowable/x7/S13-retry-on-version-conflict.md) |
| [X08 状态机](x8/README.md) | P02 | 照图声明转移表的状态机 | — | 没有，照规格卡 |
|  | P02 | 一个状态字段，比较旧值再推进 | 5 | [P02-cas-advance](x8/P02-cas-advance.md) |
|  | P02 | 每个状态只写它允许的动作 | 7 | [P02-state-methods](x8/P02-state-methods.md) |
|  | S42 | 发出去的凭据只认一次 | — | 没有，借 [spring-security 的例子页](../spring-security/x8/S42-one-time-token.md) |
|  | S54 | 对方的通知会重发，只处理一次并回成功 | — | 没有，借 [own 的例子页](../own/x8/S54-callback-inbox.md) |
| [X09 数据流图](x9/README.md) | P03 | P03 流式数据流图 | — | 没有，借 [pipeliner 的例子页](../pipeliner/x9/P03-batch-graph.md) |
| [X10 发布与下线](x10/README.md) | S15 | 建好了才露面，建失败整体撤掉 | 5 | [S15-build-then-publish](x10/S15-build-then-publish.md) |
|  | S15 | 停的时候先不收新的，等在途做完再释放 | 4 | [S15-executor-lifecycle](x10/S15-executor-lifecycle.md) |
|  | S15 | 长连接和监听器随应用启停 | 4 | [S15-executor-lifecycle](x10/S15-executor-lifecycle.md) |
|  | S15 | 填好就冻结，之后谁也不能改 | 2 | [S15-build-then-publish](x10/S15-build-then-publish.md) |
|  | S15 | 多方传着用，最后一个用完的释放 | 1 | 没有，照规格卡 |
|  | S16 | 暂停进新的，等在跑的做完，改完接着开 | 3 | [S16-pause-and-drain](x10/S16-pause-and-drain.md) |
|  | S16 | 用读写锁改运行中的查找表 | 1 | [S16-pause-and-drain](x10/S16-pause-and-drain.md) |
|  | **新写法** | 没人用就先停下，再用时恢复 | 1 | [S16-pause-and-drain](x10/S16-pause-and-drain.md) |
|  | S55 | 叫停正在做的长事，干活的在安全点自己看 | — | 没有，借 [spring-batch 的例子页](../spring-batch/x10/S55-cooperative-stop.md) |
| [X11 异步与延后](x11/README.md) | S18 | 处理方法返回「将来的值」，完成后接着处理 | 3 | [S18-async-return-value](x11/S18-async-return-value.md) |
|  | S18 | 结果由别处晚点送来，多路只认第一个 | 5 | [S18-deferred-result](x11/S18-deferred-result.md) |
|  | S18 | 发出去原地限时等回音 | 3 | [S18-send-and-wait](x11/S18-send-and-wait.md) |
|  | S19 | 事务提交后再发消息（丢了能补回） | 4 | [S19-transactional-event-listener](x11/S19-transactional-event-listener.md) |
|  | S19 | 消息一条都不许丢（发件箱） | — | [S19-transactional-event-listener](x11/S19-transactional-event-listener.md) |
|  | S19 | 响应发出去之前统一补做几件事 | 3 | [S19-before-commit-actions](x11/S19-before-commit-actions.md) |
|  | S19 | 一路记账，收尾时归并处理一次 | 9 | [S19-collect-then-process](x11/S19-collect-then-process.md) |
|  | S19 | 处理方还没准备好，先存着，就绪后补做 | 4 | [S19-buffer-until-ready](x11/S19-buffer-until-ready.md) |
|  | S21 | 同一对象的事一件件按顺序做，不合并 | 3 | [S21-ordered-delivery](x11/S21-ordered-delivery.md) |
|  | S21 | 重复触发合并成一次（事件位） | — | 没有，照规格卡 |
|  | S57 | 按时刻表定时触发 | 1 | 没有，照规格卡 |
| [X12 钩子](x12/README.md) | S20 | 发事件，各家各做各的，一个出错不连累别人 | 4 | [S20-isolated-listeners](x12/S20-isolated-listeners.md) |
|  | S20 | 发事件，订阅方失败就让发起方一起失败 | 17 | [S20-application-event](x12/S20-application-event.md) |
|  | S22 | 任一检查说不就停，带回是谁、为什么 | 6 | [S22-exclude-filter](x12/S22-exclude-filter.md) |
|  | S22 | 全部检查问完，原因一次列全 | 2 | [S22-collect-all](x12/S22-collect-all.md) |
|  | S22 | 进门可否决，放行过的倒序收尾 | 5 | [S22-handler-interceptor](x12/S22-handler-interceptor.md) |
|  | S41 | 一串过滤器，每层手里拿着下一步 | 11 | [S41-web-filter-chain](x12/S41-web-filter-chain.md) |
|  | S41 | 写个同接口的类包住原实现，只改几个方法 | 16 | [S41-delegating-decorator](x12/S41-delegating-decorator.md) |
|  | S43 | 让各模块往同一个对象上加配置（回调不返回值） | 14 | [S43-mutate-in-place](x12/S43-mutate-in-place.md) |
|  | **新写法** | 前一个改完交给下一个接着改（回调返回新值） | 3 | [NEW-relay-rewrite](x12/NEW-relay-rewrite.md) |
|  | **新写法** | 各家各出一份，框架收齐再合并使用 | 3 | [NEW-collect-contributions](x12/NEW-collect-contributions.md) |
| [X13 限额与流控](x13/README.md) | S47 | 一段时间内最多几次 | — | 没有，借 [own 的例子页](../own/x13/S47-rate-limit.md) |
|  | S48 | 限同时在跑几个：短调用等一小会儿或当场拒 | 2 | [S48-concurrency-throttle](x13/S48-concurrency-throttle.md) |
|  | S48 | 限同时在跑几个：长任务受理后排队，稍后来取 | — | [S48-concurrency-throttle](x13/S48-concurrency-throttle.md) |
|  | **新写法** | 下游要多少给多少，不要就停收 | 2 | [NEW-demand-backpressure](x13/NEW-demand-backpressure.md) |
|  | **新写法** | 满了丢最旧的，或断开对方 | 2 | [NEW-drop-or-disconnect](x13/NEW-drop-or-disconnect.md) |
|  | S49 | 单次操作设死上限，超了整次失败 | 6 | [S49-hard-cap](x13/S49-hard-cap.md) |
|  | **新写法** | 内存放不下就转磁盘，再超才拒 | 1 | [NEW-spill-to-disk](x13/NEW-spill-to-disk.md) |
|  | S51 | 按权重把请求分给几方 | — | 没有，照规格卡 |
|  | S26 | S26 层级配额记账 | — | 没有，照规格卡 |
|  | S27 | S27 双水位背压 | — | 没有，借 [flowable 的例子页](../flowable/x13/S27-fetch-by-remaining-capacity.md) |
|  | S25 | S25 约束聚合 | — | 没有，照规格卡 |
| [X14 上下文契约](x14/README.md) | S31 | 声明「必须在事务里 / 不许在事务里」 | 1 | [S31-transaction-required](x14/S31-transaction-required.md) |
|  | S31 | 用类型标出哪些插件能用在受限场合 | 1 | [S31-sync-only-type](x14/S31-sync-only-type.md) |
|  | S31 | 进门绑好上下文，用时取不到就报错 | 5 | [S31-bound-context](x14/S31-bound-context.md) |
|  | S31 | 对象状态不对就拒绝调用 | 3 | [S31-state-guard](x14/S31-state-guard.md) |
| [X15 恢复与对账](x15/README.md) | S33 | S33 意图日志与重放 | — | 没有，借 [own 的例子页](../own/x15/S33-bank-payout.md) |
|  | S34 | S34 待办标记与重做 | — | 没有，照规格卡 |
|  | S35 | S35 期望状态对账 | 1 | [S35-scheduler-registration](x15/S35-scheduler-registration.md) |
|  | S53 | S53 进度位点续做 | — | 没有，借 [spring-batch 的例子页](../spring-batch/x15/S53-checkpoint-per-chunk.md) |
| [X16 期限与心跳](x16/README.md) | S36 | 到点主动出面，完成和超时只认先到的 | 3 | [S36-async-timeout](x16/S36-async-timeout.md) |
|  | S36 | 整件事一个总时限，每一步只用剩下的时间 | 1 | 没有，照规格卡 |
|  | S36 | 一批事情限时做完，到点不再等 | 1 | 没有，照规格卡 |
|  | S37 | 定时巡检，过期就收回 | 3 | [S37-session-heartbeat](x16/S37-session-heartbeat.md) |
|  | S37 | 用到时查过期，顺带清扫 | 2 | [S37-lazy-expiry](x16/S37-lazy-expiry.md) |
|  | S37 | 长连接两头互发心跳 | 1 | 没有，照规格卡 |
|  | S56 | 换代发新号，落账处比号拒旧的 | — | 没有，借 [flowable 的例子页](../flowable/x16/S56-result-only-from-current-holder.md) |
| [X17 缓存与失效](x17/README.md) | S38 | 读的时候没有就查，改的时候作废 | 1 | [S38-load-and-evict](x17/S38-load-and-evict.md) |
|  | S38 | 同一个键只让一个请求去取 | 9 | [S38-cache-get-loader](x17/S38-cache-get-loader.md) |
|  | S38 | 查不到也记着，条数有上限 | 7 | [S38-view-cache](x17/S38-view-cache.md) |
|  | S38 | 不会变的东西算一次记着（先查后放） | 26 | [S38-derived-table](x17/S38-derived-table.md) |
|  | S39 | 改对象的方法里顺手清掉它算出的缓存 | 8 | [S39-advice-changed](x17/S39-advice-changed.md) |
|  | S39 | 改一处，登记过的各方和下级都作废 | 2 | [S39-cascade-reset](x17/S39-cascade-reset.md) |
|  | S39 | 改数据库的方法写完后删对应缓存 | 1 | [S38-load-and-evict](x17/S38-load-and-evict.md) |
|  | S40 | 隔一阵看一眼版本，变了才重读 | 3 | [S40-message-reload](x17/S40-message-reload.md) |
|  | S40 | 请求方带版本号来问，没变就不重发 | 2 | [S40-conditional-request](x17/S40-conditional-request.md) |
|  | S40 | 用的时候发现不对了才丢掉重取 | 4 | [S40-drop-on-failure](x17/S40-drop-on-failure.md) |

<!-- /gen -->

## 规格卡里改了的地方

前五条是第一遍提的，后面是试写者指出来的。2026-12-23 全部处理完：12 条改了，1 条查下来不是问题。

| 哪里 | 原来的问题 | 现在怎么写 |
|---|---|---|
| S41 同接口套层 | 说框架不保管整串。Spring 的过滤器链整串就在框架里 | 判据换成「谁决定往不往下走」：层自己调下一步是 S41；层只给结论、由框架决定是 S22 |
| S20、S22 | 都说事前否决归自己 | 事前表决默认用 S22，一票否决也是。检查者本来就是事件的订阅方、当场做了准备、被否决后要靠事件通知撤回，才用 S20。进门就占、做完由框架收尾的仍是 S22 |
| S13 乐观重试、X07 | 把「对方暂时不可用，稍后重发」也算进来，但它没有凭据，也有外部副作用 | 从 S13 移出去，指到这里的 [退避重试](x7/S44-retry-with-backoff.md) 和 [断线重连](x7/S44-reconnect-loop.md)。没有新立规格卡，等更多框架的证据 |
| X14、S31 | 「参数不能为空」算不算没说 | 不算。它管的是值，上下文契约只管在什么场合调用 |
| [compare/spring.md](../../shapes/compare/spring.md) | `HandlerInterceptor` 的收尾记成 S08 | 改成 S09，部分对应：成功时也要收尾 |
| S02 注册表 | 硬规则要求键是枚举，场景又说后台可以追加编码 | 别处代码也认得的键用枚举；只拿来查表、从外部带进来的用字符串，在登记处校验 |
| S22 钩子点 | 不许返回布尔值，但没说带原因的裁决怎么写；没提醒检查通过不等于占到；业务内容太靠后 | 补了封闭类型的写法和「扣减那一步自己带条件」；页首指明写业务代码只读第 1、5、7 节 |
| S19 边界兑现 | 「事务性发件箱」写的其实是内存登记；预算要求前后不一致 | 拆成「提交后通知」和「发件箱」两条；条数可能无限多的才必须有预算 |
| S27、P03 | 三条线和两条线，业务代码照哪个没说 | 默认两条线、按积压计。有平时不跑的后台要叫起来时才用三条线。请求在等的必须有等待上限，后台工人可以一直等但要看停止标志 |
| X13 限额与流控 | 「也叫」里列了舱壁，正文没有 | 写明三个变体都不管它，指到 [限同时在跑的个数](x13/S48-concurrency-throttle.md) |
| X05 步骤链 | 构形页说先排步骤表，例子页说默认写一个方法 | 步骤表是先把顺序想清楚。落成代码有两种：步骤固定、都由自己写，一个方法顺序调用；会增减、别的模块要加、要跳过或好几处提前得出结论，才登记成清单 |
| P03 pipeliner 例子页 | 没有「照着写」 | 页首指到 [能照抄的那一页](../pipeliner/x9/P03-batch-graph.md) |
| `shapes/` 指向 `formal/` 的链接 | 试写者说会落到 `shapes/formal/` | **不是问题**，没有改。链接写的是 `../formal/`，指到的就是仓库根下的目录；是试写者自己解错了路径 |

## 没找到的

第二遍对每个没有实例的变体专门又找了一遍。结论和最接近的位置：

<!-- gen:empty -->

- **S29 可扩展接口契约（Extensible Interface Contract）**（[X04 对接](x4/README.md)）：确实没有。搜了保留位/未知标志、版本号与支持版本、Legacy/兼容、缺方法容错、默认方法桥接。最像的是 VersionRequestCondition.java:105、UserTransactionAdapter.java:93、StompSubProtocolHandler.java:591；都缺「结构只在末尾追加、按长度或版本判断对方认识到哪、保留位必须为零」这套固定规则。
- **S08 可逆步骤梯（Reversible Step Ladder）**（[X05 步骤链与撤销](x5/README.md)）：没有新实例可写进 found。搜了倒序遍历、下标记位、compensat/revert/restore、catch 里的 stop/unregister/destroy/rollback。最像静态步骤表的是 DefaultLifecycleProcessor.java:295-302（刷新中启动失败就 stopBeans 按阶段倒序停，已记 Z04-10 且带 also X05/S08）：差在步骤表是运行时按 bean 收集的、只有 onRefresh 这条路回滚（start()/onRestart 不回滚）。其次是记下标倒序收尾的拦截链（见 also_add）：差在收尾成功时也跑，不是只在失败时补偿。带显式的『每步配撤销』声明表的，没有。
- **S10 三段式协商（Three-phase Negotiation）**（[X06 先验后提交](x6/README.md)）：搜了 beforeCommit、XAResource、prepare()、two-phase、2PC、cancel/confirm。最像的是 HandlerExecutionChain.java:134（拒绝时只回调已同意者）和事务同步回调 beforeCommit/afterCommit/afterCompletion(Z16-11)；前者没有预占和确认，后者回滚通知所有登记者且不区分谁同意过。JTA 两阶段由外部协调者做。没有。
- **S33 意图日志与重放（Intent Log and Replay）**（[X15 恢复与对账](x15/README.md)）：搜了 replay、outbox、republish、redeliver、journal、persist、recover。框架里没有自己落盘的意图记录和按类型查的重放函数；最近的是 JobDetailFactoryBean.java:128 给 Quartz 的 requestsRecovery 开关赋值，恢复由 Quartz 做。没有。
- **S34 待办标记与重做（Dirty Mark and Redo）**（[X15 恢复与对账](x15/README.md)）：搜了 dirty、marker、incomplete、stale、leftover、deleteExisting、stoppedBeans、pausedTasks。最像的是 DefaultLifecycleProcessor.java:119 的 stoppedBeans 和 AbstractJmsListeningContainer.java:76 的 pausedTasks，都只在内存；AbstractAotProcessor.java:85 清旧输出则没有标记。缺「落盘的标记」和「重启后扫描」。没有。
- **S13 乐观重试环（Optimistic Retry Loop）**（[X07 重试与升级](x7/README.md)）：搜了 compareAndSet/CAS 环、StampedLock/tryOptimisticRead、modCount/generation/version++、ConcurrentModificationException、OptimisticLockingFailure、replace/putIfAbsent、catch 里回调自身。没有。框架本体里没有“读凭据、做业务循环体、校验、冲突整段重做”的环。最像的是 DefaultSingletonBeanRegistry.java:301-346（占名冲突后等待再占一次）和 WriteResultPublisher 的 CAS 失败重分派，都缺业务可填的循环体。参考文档示例 ConcurrentOperationExecutor 形状相符但不是框架代码。
- **P03 pipeliner 流式数据流图**（[X09 数据流图](x9/README.md)）：确实没有。搜了 Processor/Subscriber、window/buffer、chunk、batch、背压请求、MessageChannel、队列、水位、编解码器列表、addEdge/拓扑、Pipeline 等。最像的是 AbstractMessageBrokerConfiguration.java:238 装出的消息通道网：差声明式节点连线、成批数据、有界队列与背压、构建时整图校验。次像 DefaultPartHttpMessageReader.java:188 的两级流水：有背压但节点写死。ETL 式按块读写引擎（Spring Batch）不在本仓库。
- **S25 约束聚合（Constraint Aggregation）**（[X13 限额与流控](x13/README.md)）：没有。搜了 strictest、escalate、priority、register/unregisterUsage、Math.min/max。最像的是 AopConfigUtils.java:118（多方要求取最高档），缺撤回与重算且不是资源；其次 DefaultContextCache.java:249 的使用登记，可撤回但只是开关。
- **S26 层级配额记账（Hierarchical Charge）**（[X13 限额与流控](x13/README.md)）：没有。搜了 quota、budget、permit、父级计数、LimitExceeded、各类 max 比较。最像的是 PartGenerator.java:312 的分级上限，缺父子层级、逐级记账和超限退回；并发限流 Z12-10 只有一层。
- **S27 双水位背压（Dual-watermark Backpressure）**（[X13 限额与流控](x13/README.md)）：没有。搜了 watermark、hysteresis、suspend/resume、queue.size 比较、demand/prefetch。最像的是 SubscriberInputStream.java:316（按四分之三补订）和已记的 Z27-14（按需求停收续收），都缺高低两条水位线。

<!-- /gen -->

没有实例不说明变体没用，要靠别的框架补证据。对不上任何构形的机制见 [out.md](out.md)。反复出现的主题里，**外部输入的安全缺省**（XML 禁外部实体、静态资源防路径穿越）最像一个缺口，下一批 Spring Security 正好验证。

## 可信到什么程度

做了六步，每一步换人，记录都在 [data/](data/)。

| 步骤 | 做了什么 | 结果 |
|---|---|---|
| 清点 | 31 个分区，4,709 个文件逐个入账 | 第一遍得到约 800 条机制 |
| 按构形复核 | 另一批人横着看整个框架，判定并补漏 | 留下 709 条，合并 82，删 9 |
| 第二遍逐条核对 | 第三批人每条回源码，核对归类和说明，给出三段可引用的源码位置 | 718 个判定：对 440，改说明 233，换归类或贴合度 32，删 13（其中 9 条是确认第一遍删得对） |
| 第二遍找漏 | 按构形在全框架搜 269 个搜索式；把没读全文的 830 个文件读完 | 补进 11 条机制；830 个文件里 801 个没有新东西，26 个是账本或条目写错，3 个有新机制 |
| 固定流程贴全 | 第四批人按环节给每张卡片逐步贴源码（[环节名单](../rings.json)） | 672 张卡片，3,752 步；77 张有环节确实不存在，卡片上写了原因；顺带查出 17 处说明写错，主持人逐条回源码核实后改了 |
| 例子页 | 作者写，另一人核对说明文字和骨架 | 见下 |
| 试写 | 只凭文档写 8 道业务题，两轮 | 见下 |

第二遍之后是 **718 条：贴合 264，部分 408，对不上 46**（2026-12-25 规格卡加变体、改归之后是贴合 263，部分 409，对不上 46）。和第一遍比：贴合少了 18 条（20 条降成部分，1 条升上来，新增 1 条），11 条换了构形或变体（其中 5 条从「对不上」认领回来），267 条的说明文字改过。

读的时候请记住这些限度：

- **都是静态阅读**，没有构建和运行。页面上标「推断」的，用之前要自己验证。
- **骨架只编译过，没运行过。** 换人核对时在骨架里又找出不少并发和异常路径上的错（数字见下），说明作者自己看不全；核对者也只看了一遍。照着写完必须自己测。
- **找漏有限度。** 每个构形搜了十几到二十几个搜索式，多数候选只看了命中处前后几行，命中太多的搜索式没有逐个打开。成批的遗漏应该没有，零星的还会有。
- **还有 418 个文件没读全文**（4,709 个里 4,291 个读了全文，309 个只看了签名，109 个只看了类型说明），都是不到 60 行的小文件。
- **第二遍的改动没有再复核。** 233 处改说明，主持人只抽查了 4 处，都属实；有争议的 21 条另派人补查过。
- **固定流程的每步说明没有逐条换人核对。** 代码逐字一致、环节交代齐全由脚本查；说明写得对不对，主持人只抽看了十几张，没发现错。「出错会怎样」「同时来会怎样」多是照控制流推出来的，没有运行验证。
- **清点、复核、写页都由同一档模型完成**，会犯同类的错。
- **脚本保证的**是：文件都入了账、位置真实、卡片和例子页的源码块逐字一致、骨架能编译、每条规则在骨架里有标注。归类对不对、规则是不是真做到了，脚本保证不了。
- **「贴合」和「部分」有主观成分**，相差一两条不必当真。
- **选型行里有勉强归位的。** 每条实例都归到了某种写法，但有些怪条目只是放进了最接近的一行，各行的核对记录里列了是哪些。

### 例子页和选型行的核对

第二遍把 66 页例子页的「照着写」全部按新格式重做，又新写了 25 页，现在是 **91 页**；17 个构形分成了 121 种写法（其中 12 种是规格卡以外的新写法），97 种有例子页。每页换一个人核对，记录在 [data/check/](data/check/) 的 `v2-*.json`：

- 说明文字查了约 1,200 条，改了 120 处。
- **骨架改了 190 处。** 这是最该当心的数字：平均每页两处，几乎全是并发、异常路径和「规则写了但代码没做到」。例如重复单号把别人占的额度放掉、通知失败被记成业务失败导致重跑时做两遍、发到一半抛错后剩下的既不发也不记。作者写完都自查过、都能编译。
- 选型行拿 120 来句需求试过，改了 48 处措辞，挪了 4 条实例。

上一轮（第一遍）的核对记录是同目录里不带 `v2-` 的文件：66 页约 1,378 条说法里改了 157 处。

### 试写

8 道业务题（渠道路由、短信重试、导出限并发、注册四步、下单多道检查、提交后发消息、商品缓存、夜间流水），每道派一个没见过源码的模型，只许读 `archs/` 和 `shapes/`，写出能编译的 Java。重排文档前后各跑一轮，报告在 [data/audit/trial/](data/audit/trial/)。

| | 第一轮（重排前） | 第二轮（重排后） |
|---|---|---|
| 找到对的页之前打开的文件 | 8 到 14 个 | 5 到 6 个（X09 那题 9 个） |
| 怎么找到的 | 先读速查表选构形，再选变体，再找例子页；两题走到「现有变体都不合适」断了线 | 7 题在路由表里一行对上，直接到例子页 |
| 代码 | 8 题都编译通过 | 8 题都编译通过 |
| 主要意见 | 找不到路、骨架缺类型和装配、规则没落实、和规格卡冲突不知道听谁的、常见需求没有页 | 骨架里某个具体环节还不够细（结果不明怎么收尾、谁来补做、重试上限算不算这种失败） |

第二轮的意见里能在例子页解决的已经再修了一轮（7 页）；这一轮修改只有作者自查和编译，没有再换人核对。没解决的：

- **X09 数据流图当时没有可以照抄的页**（Spring 里没有实例）。试写之后从 pipeliner 取材补了一页 [P03-batch-graph](../pipeliner/x9/P03-batch-graph.md)，这一页没有再跑试写。
- **路由表原来约 33KB，有的工具一次读不完。** 2026-12-23 拆成两级：总览只管找到构形（约 14KB），选型页管找到写法。拆完做了一次对照：一个没参与的模型按选型页出了 68 句需求（每个构形 2 到 6 句，不许照抄表里的话），另两个没看过答案的模型分别用新表和旧表找路。新表第一级 68 句全对，走到写法那一行也全对；旧表对 67 句。这说明拆开没有变差，不说明新表更好：只跑了一次，出题的模型照着选型页出题，题目偏清楚，真实需求会更含糊。测试的人另外指出几处线索偏弱（发件箱归谁、进门先占住、几处抢着给结果），已补进总览的「容易走错的几处」，补完没有重测。
- **例子页前半是框架源码讲解**，只想抄骨架的人要翻过去；每页开头加了直达「照着写」的链接。
- **试写只比了「能不能找到、能不能编译、试写者自己觉得哪里不好用」**，没有人逐行审这些代码，也没运行。两轮各只跑一次，题目是我们自己出的，其中一题和例子页的业务场景几乎相同（发现后已把那页换了场景）。所以它说明路好找了，不说明写出来的代码一定对。

## 重跑检查

```bash
git clone --depth 1 -b v7.1.1 https://github.com/spring-projects/spring-framework ../spring-framework-7.1.1
python3 -I tools/arch_build.py spring           # 重新合成，生成路由表、选型页、变体页、卡片
python3 -I tools/arch_check.py spring all       # 字段、位置、入账、链接
python3 -I tools/arch_audit.py check spring     # 第二遍复核的产出
python3 -I tools/arch_flow.py check spring      # 每张卡片的环节是否都交代了
python3 -I tools/arch_skel.py spring            # 编译全部骨架、查规则落点，需要 JDK 21
python3 -I tools/excerpt_check.py --summary ../spring-framework-7.1.1 archs/spring/x*/*-*.md archs/spring/x*/cases/*.md
```
