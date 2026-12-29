# Spring Cloud 2026.0.1：证据和可信程度

[← 按需求找写法](README.md) · [方法](../METHOD.md)

源码固定在 [2026.0.1 发布列车](https://github.com/spring-cloud/spring-cloud-release/tree/v2026.0.1)。列车里有十三个项目，各有各的仓库和版本：

| 项目 | 标签 | 提交 |
|---|---|---|
| [spring-cloud-commons](https://github.com/spring-cloud/spring-cloud-commons/tree/v5.1.1) | v5.1.1 | `6d4238ce` |
| [spring-cloud-circuitbreaker](https://github.com/spring-cloud/spring-cloud-circuitbreaker/tree/v5.1.0) | v5.1.0 | `30f10822` |
| [spring-cloud-config](https://github.com/spring-cloud/spring-cloud-config/tree/v5.1.1) | v5.1.1 | `3e7c41eb` |
| [spring-cloud-consul](https://github.com/spring-cloud/spring-cloud-consul/tree/v5.1.1) | v5.1.1 | `f08a185e` |
| [spring-cloud-function](https://github.com/spring-cloud/spring-cloud-function/tree/v5.1.1) | v5.1.1 | `d2ba1540` |
| [spring-cloud-gateway](https://github.com/spring-cloud/spring-cloud-gateway/tree/v5.1.1) | v5.1.1 | `e57418ed` |
| [spring-cloud-kubernetes](https://github.com/spring-cloud/spring-cloud-kubernetes/tree/v5.1.1) | v5.1.1 | `1933239b` |
| [spring-cloud-netflix](https://github.com/spring-cloud/spring-cloud-netflix/tree/v5.1.1) | v5.1.1 | `b6b2673a` |
| [spring-cloud-openfeign](https://github.com/spring-cloud/spring-cloud-openfeign/tree/v5.1.1) | v5.1.1 | `1f9d3507` |
| [spring-cloud-stream](https://github.com/spring-cloud/spring-cloud-stream/tree/v5.1.1) | v5.1.1 | `93857b83` |
| [spring-cloud-task](https://github.com/spring-cloud/spring-cloud-task/tree/v5.1.0) | v5.1.0 | `3c5b02af` |
| [spring-cloud-vault](https://github.com/spring-cloud/spring-cloud-vault/tree/v5.1.1) | v5.1.1 | `59e33a37` |
| [spring-cloud-zookeeper](https://github.com/spring-cloud/spring-cloud-zookeeper/tree/v5.1.1) | v5.1.1 | `3ffa06a0` |

只看随框架发布的主代码：2,219 个源文件，每个都入了账。测试代码、测试支撑模块、样例程序、只有说明的 `package-info`、构建用的父工程不在内，数目见 [zones.json](data/zones.json)。事件总线和模式登记在 stream 的仓库里，一起看了。

## 各构形有多少实例

<!-- gen:matrix -->

| 构形 | 变体 | 贴合 | 部分 | 例子页 |
|---|---|---:|---:|---|
| [X01 插件](x1/README.md) | S01 接口表（Ops Table） | 19 | 9 | [driver-handle-rollback](x1/S01-driver-handle-rollback.md)、[merge-optional-capability](x1/S01-merge-optional-capability.md)、[multi-source-first-hit](x1/S01-multi-source-first-hit.md) |
|  | S02 注册与匹配表（Registry + Match Table） | 14 | 6 | [named-factory](x1/S02-named-factory.md)、[request-segment-key](x1/S02-request-segment-key.md)、[specific-then-default](x1/S02-specific-then-default.md) |
|  | S03 可切换策略（Switchable Policy） | — | 18 | [configured-chain](x1/S03-configured-chain.md)、[failsafe-placeholder](x1/S03-failsafe-placeholder.md)、[failure-disposition](x1/S03-failure-disposition.md) |
|  | S04 认领链（Claim Chain） | 7 | 5 | [callback-extractors](x1/S04-callback-extractors.md)、[claim-factory-at-startup](x1/S04-claim-factory-at-startup.md) |
| [X02 自注册与装配](x2/README.md) | S32 自注册（Self-Registration） | 7 | 10 | [annotated-interface-client](x2/S32-annotated-interface-client.md)、[listed-handlers](x2/S32-listed-handlers.md) |
|  | S14 依赖就绪与聚合装配（Deferred Readiness + Aggregate Assembly） | — | — |  |
|  | S17 每租户实例（Per-tenant Instance） | — | 2 | [per-name-context](x2/S17-per-name-context.md) |
| [X03 表驱动](x3/README.md) | S24 操作定义表（Operation Definition Table） | — | — |  |
|  | S28 声明式字段表（Declarative Field Table） | 1 | 1 |  |
|  | S23 规则表（Rule Table） | 1 | — |  |
|  | S05 例外表（Quirk Table） | 2 | 6 | [header-denylist](x3/S05-header-denylist.md) |
|  | S50 分层取值（Layered Settings） | — | 9 | [layered-override](x3/S50-layered-override.md)、[merge-sources](x3/S50-merge-sources.md)、[source-list](x3/S50-source-list.md) |
|  | S52 对接方参数表（Peer Parameter Table） | — | — |  |
|  | S30 单一事实源（Single Source of Truth） | — | 1 |  |
| [X04 对接](x4/README.md) | S07 中立中间表示（Neutral Intermediate Representation） | 2 | 4 | [registry-instance](x4/S07-registry-instance.md)、[request-view](x4/S07-request-view.md) |
|  | S06 能力协商与回退（Capability Negotiation + Fallback） | — | 1 |  |
|  | S29 可扩展接口契约（Extensible Interface Contract） | — | 1 | [versioned-message](x4/S29-versioned-message.md) |
| [X05 步骤链与撤销](x5/README.md) | P01 MyLuncher 顺序步骤链 | — | 15 | [build-link-with-teardown](x5/P01-build-link-with-teardown.md)、[register-run-deregister](x5/P01-register-run-deregister.md) |
|  | S08 可逆步骤梯（Reversible Step Ladder） | — | 3 | [bind-batch-rollback](x5/S08-bind-batch-rollback.md) |
|  | S09 作用域资源（Scope-bound Resource） | — | 6 | [close-by-key-on-unbind](x5/S09-close-by-key-on-unbind.md) |
| [X06 先验后提交](x6/README.md) | S11 校验后原子提交（Validate-then-Commit） | — | 3 | [check-all-then-delete](x6/S11-check-all-then-delete.md) |
|  | S10 三段式协商（Three-phase Negotiation） | — | — |  |
| [X07 重试与升级](x7/README.md) | S13 乐观重试环（Optimistic Retry Loop） | — | — |  |
|  | S44 退避重试（Backoff Retry） | — | 7 | [forward-retry](x7/S44-forward-retry.md) |
|  | S12 升级阶梯（Escalation Ladder） | — | 3 | [next-instance](x7/S12-next-instance.md) |
|  | S45 熔断与回退（Circuit Breaker） | — | 2 | [circuit-breaker-fallback](x7/S45-circuit-breaker-fallback.md) |
|  | S46 死信转存（Dead Letter） | — | 2 | [dead-letter](x7/S46-dead-letter.md) |
|  | 规格卡以外的新写法 | — | 1 |  |
| [X08 状态机](x8/README.md) | P02 statemachine 审批流状态机 | — | 1 | [timed-breaker](x8/P02-timed-breaker.md) |
|  | S42 一次性凭据（One-Time Credential） | — | — |  |
|  | S54 幂等受理（Idempotent Receipt） | — | 1 |  |
| [X09 数据流图](x9/README.md) | P03 pipeliner 流式数据流图 | — | 1 |  |
| [X10 发布与下线](x10/README.md) | S15 两段式生命周期（Two-phase Lifecycle） | — | 6 | [register-after-ready](x10/S15-register-after-ready.md) |
|  | S16 关闸排空（Gate and Drain） | 1 | 1 | [pause-one-consumer](x10/S16-pause-one-consumer.md)、[swap-after-in-flight](x10/S16-swap-after-in-flight.md) |
|  | S55 协作式停止（Cooperative Stop） | — | — |  |
| [X11 异步与延后](x11/README.md) | S18 请求对象与完成回调（Request Object + Completion） | — | 1 |  |
|  | S19 边界兑现（Settle at the Boundary） | 1 | 2 | [handover-early-objects](x11/S19-handover-early-objects.md)、[rewrite-before-send](x11/S19-rewrite-before-send.md) |
|  | S21 事件位与单消费者（Event Bits + Single Consumer） | — | — |  |
|  | S57 按时刻表触发（Schedule Trigger） | — | — |  |
| [X12 钩子](x12/README.md) | S20 事件通知链（Notifier Chain） | 2 | 18 | [send-result](x12/S20-send-result.md)、[task-lifecycle](x12/S20-task-lifecycle.md) |
|  | S22 钩子点与裁决栈（Hook Points and Verdict Stack） | 2 | 2 | [claimants-all-pass](x12/S22-claimants-all-pass.md)、[fail-or-skip](x12/S22-fail-or-skip.md) |
|  | S41 同接口套层（Same-Interface Wrapper Stack） | 2 | 12 | [merged-filter-chain](x12/S41-merged-filter-chain.md)、[narrowing-layers](x12/S41-narrowing-layers.md) |
|  | S43 先缺省后定制（Defaults Then Customizers） | 12 | 6 | [per-name-customizers](x12/S43-per-name-customizers.md)、[single-slot-compose](x12/S43-single-slot-compose.md) |
|  | 规格卡以外的新写法 | 10 | 1 | [rewrite-body](x12/NEW-rewrite-body.md) |
| [X13 限额与流控](x13/README.md) | S26 层级配额记账（Hierarchical Charge） | — | — |  |
|  | S27 双水位背压（Dual-watermark Backpressure） | — | — |  |
|  | S47 按键限速（Rate Limit） | — | 2 | [rate-limit-by-key](x13/S47-rate-limit-by-key.md) |
|  | S48 并发名额（Concurrency Permits） | — | 2 | [one-per-name](x13/S48-one-per-name.md) |
|  | S49 硬上限（Hard Cap） | — | 3 | [input-size-cap](x13/S49-input-size-cap.md) |
|  | S51 按权重分配（Weighted Share） | — | 2 |  |
|  | S25 约束聚合（Constraint Aggregation） | — | — |  |
| [X14 上下文契约](x14/README.md) | S31 上下文契约（Context Contract） | — | 2 | [chain-stage-preconditions](x14/S31-chain-stage-preconditions.md) |
| [X15 恢复与对账](x15/README.md) | S33 意图日志与重放（Intent Log and Replay） | — | — |  |
|  | S34 待办标记与重做（Dirty Mark and Redo） | — | — |  |
|  | S35 期望状态对账（Desired-State Reconcile） | — | 2 | [ensure-external-resources](x15/S35-ensure-external-resources.md) |
|  | S53 进度位点续做（Progress Cursor Resume） | — | — |  |
| [X16 期限与心跳](x16/README.md) | S36 请求期限与超时处置（Request Deadline and Timeout Handler） | — | 2 | [timeout-per-route](x16/S36-timeout-per-route.md) |
|  | S37 心跳与租约（Heartbeat and Lease） | — | 5 | [active-probe](x16/S37-active-probe.md)、[hold-leadership](x16/S37-hold-leadership.md)、[register-and-renew](x16/S37-register-and-renew.md) |
|  | S56 代次隔离（Generation Fencing） | — | — |  |
| [X17 缓存与失效](x17/README.md) | S38 未命中填充（Fill on Miss） | — | 7 | [batch-per-run](x17/S38-batch-per-run.md)、[pass-through-response](x17/S38-pass-through-response.md) |
|  | S39 改时通知失效（Invalidate on Change） | — | 7 | [mark-stale](x17/S39-mark-stale.md)、[rebuild-snapshot](x17/S39-rebuild-snapshot.md) |
|  | S40 用时校验（Validate on Use） | — | 6 | [background-compare](x17/S40-background-compare.md) |
| **合计** | | **83** | **207** | |

另有 [10 处对不上任何构形](out.md)。

<!-- /gen -->

## 看出来的事

**最多的还是「换一家」和「让人插一手」。** X01 有 78 条，X12 有 70 条，加起来占一半。注册中心、配置来源、消息中间件、熔断实现、负载均衡算法，每样都能换一家；网关的过滤器、各种客户端的定制器，都是留给使用者插手的地方。

**这一批多出来的是「对方会不在、会变」。** 前三批几乎没有的几类，这里都有成套的实例：失败以后怎么办（X07，15 条：退避重试、换实例、转发重发、熔断加回退、转死信），时限和续约（X16，7 条），存一份别人的东西、变了要跟着换（X17，20 条）。业务里只要隔着网络调别人，要的就是这三类。

**这三类里规格卡管得到的很少。** X07 的 15 条里 12 条是规格卡以外的写法，X13 的 7 条全是，X16、X17、X05 一条「贴合」都没有。原因多半相同：规格卡是从操作系统内核里提炼的，默认对方在同一台机器上、不会失联；这里的对方在网络另一头。差的那几样（时限、对方做没做成不知道、同一请求会不会到两次）在例子页里都写成了规则。2026-12-25 规格卡按这一批的发现加了 8 个变体，这些条目多数已经改归，见下面「可以改规格卡的地方」。

**登记到外面的东西都要成对撤。** X05 的 24 条全是「部分」：向注册中心登记、订阅主题、建临时队列、占一个位置，都有对应的撤销，但多数不是规格卡要求的「每一步配一个撤销、失败时倒着撤」，而是「停的时候把登记过的全撤一遍、一个失败不挡后面的」。

**做到一半挂了怎么恢复，框架不管。** X15 只有 2 条，都是「启动时把外部资源补齐」；意图日志、待办重做一条都没有。X08 只有熔断那一个三态的状态机，X09 只有一条。恢复交给了中间件（消息重投、注册中心摘除）和使用者。

**同一件事常有几套代码。** 网关有响应式和 Servlet 两套，负载均衡客户端有阻塞和响应式两套，对接 Kubernetes 有两家客户端，消息有 Kafka 和 RabbitMQ 两家绑定器。两套的缺省值、出错时的处理不总一样；换一套要重新测。

**当时有 13 处对不上任何构形，现在是 11 处。** 其中按权重分流量出现了两次（网关的两套各一处）：固定的是一段抽签算法，没有可换的实现，也没有限额。2026-12-25 规格卡在 X13 下加了 [S51 按权重分配](../../shapes/S51-weighted-share.md)，这两处改归它。其余见 [out.md](out.md)。

## 细分成了哪些写法

选型行以前三批为底：写法一样的借前面的例子页，这一批只给前面没有的写法新写了页。带实例的 177 行里，60 行有本批的例子页（117 条实例），其余借页；另有 63 行本批没有实例，留着是为了选型时能看到全部写法。

<!-- gen:split -->

| 构形 | 变体 | 写法 | 实例 | 例子页 |
|---|---|---|---:|---|
| [X01 插件](x1/README.md) | S01 | 接口里必做的抽象、可选的给默认实现 | 13 | 写法一样，用 [spring 的例子页](../spring/x1/S01-sql-parameter-source.md) |
|  | S01 | 几家实现按先后问，第一个答得出的算数 | 1 | [S01-multi-source-first-hit](x1/S01-multi-source-first-hit.md) |
|  | S01 | 驱动交回可停的句柄，建一半失败全撤 | 1 | [S01-driver-handle-rollback](x1/S01-driver-handle-rollback.md) |
|  | S01 | 多个后端都问再合并，可选能力只问会的 | 2 | [S01-merge-optional-capability](x1/S01-merge-optional-capability.md) |
|  | S01 | 基类做外壳，子类只写一步 | — | 没有，借 [spring-boot 的例子页](../spring-boot/x1/S01-health-check-template.md) |
|  | S01 | 可选能力另开子接口，探到了才用 | 1 | 写法一样，用 [spring 的例子页](../spring/x4/S06-optional-capability-interface.md) |
|  | S01 | 只有一步可换，传一个单方法接口 | 10 | 写法一样，用 [spring 的例子页](../spring/x1/S01-single-method-callback.md) |
|  | S02 | 按键精确查表，重复和查不到都报错 | 5 | 写法一样，用 [spring 的例子页](../spring/x1/S02-sub-protocol-handler.md) |
|  | S02 | 配置里写名字和参数，每条配置由工厂造一个实例 | 5 | [S02-named-factory](x1/S02-named-factory.md) |
|  | S02 | 请求里的一段当钥匙查处理方，只放行登记过的 | 3 | [S02-request-segment-key](x1/S02-request-segment-key.md) |
|  | S02 | 有专属处理方用专属，没有用通用的 | 1 | [S02-specific-then-default](x1/S02-specific-then-default.md) |
|  | S02 | 按来源类型找处理方，恰好一个 | 3 | 写法一样，用 [spring-boot 的例子页](../spring-boot/x1/S02-exactly-one-handler.md) |
|  | S02 | 配置里写名字来选，写错列出可选值 | 1 | 写法一样，用 [spring-boot 的例子页](../spring-boot/x1/S02-by-name-list-choices.md) |
|  | S02 | 按数据自带的标记查表 | 1 | 写法一样，用 [spring-security 的例子页](../spring-security/x1/S02-prefix-lookup.md) |
|  | S02 | 键从上下文来，再查表选目标 | — | 没有，借 [spring 的例子页](../spring/x1/S02-routing-data-source.md) |
|  | S02 | 一个请求能对上多条，按固定规则挑最具体的 | — | 没有，借 [spring 的例子页](../spring/x1/S02-handler-method-mapping.md) |
|  | S02 | 内置一套，使用方按同一个键换掉几项 | 1 | 写法一样，用 [spring 的例子页](../spring/x1/S02-overridable-defaults.md) |
|  | S03 | 按先后表挑一家，点名的优先 | 2 | 写法一样，用 [spring-boot 的例子页](../spring-boot/x1/S03-ordered-candidates.md) |
|  | S03 | 使用者自己给了，默认整组退让 | — | 没有，借 [spring-boot 的例子页](../spring-boot/x1/S03-back-off-when-provided.md) |
|  | S03 | 装了哪个就用哪个，或按连到的是什么来挑 | — | 没有，借 [spring 的例子页](../spring/x1/S03-classpath-detect.md) |
|  | S03 | 按运行环境或应用类型挑一套 | — | 没有，借 [spring 的例子页](../spring/x1/S03-classpath-detect.md) |
|  | S03 | 配置里写一个值，在几套现成做法里选一套 | 6 | [S03-configured-chain](x1/S03-configured-chain.md) |
|  | S03 | 出了错按配置的档位处置 | 1 | [S03-failure-disposition](x1/S03-failure-disposition.md) |
|  | S03 | 一个默认实现，可整个换掉某一步 | 6 | 写法一样，用 [spring 的例子页](../spring/x1/S03-default-slot.md) |
|  | S03 | 没配密钥时给一个一用就报错的占位 | 1 | [S03-failsafe-placeholder](x1/S03-failsafe-placeholder.md) |
|  | S03 | 什么都没配就按最严的，放宽要显式给 | 2 | 写法一样，用 [spring-security 的例子页](../spring-security/x1/S03-strictest-default.md) |
|  | S03 | 运行中按名字切换，出错退回默认 | — | 没有，照规格卡 |
|  | S04 | 失败后挨个问谁能讲清原因 | — | 没有，借 [spring-boot 的例子页](../spring-boot/x1/S04-failure-explainers.md) |
|  | S04 | 几个来源按次序取第一个有值的 | 2 | 写法一样，用 [spring-boot 的例子页](../spring-boot/x1/S04-first-source-wins.md) |
|  | S04 | 挨个直接试，认不了就换下一个 | 3 | 写法一样，用 [spring 的例子页](../spring/x1/S04-protocol-resolver.md) |
|  | S04 | 先问谁能接，再让他做 | 4 | 写法一样，用 [spring 的例子页](../spring/x1/S04-argument-resolver-composite.md) |
|  | S04 | 几家发来的格式不同，各认各的，翻成一种 | 1 | [S04-callback-extractors](x1/S04-callback-extractors.md) |
|  | S04 | 启动时给每份配置认领一个工厂 | 2 | [S04-claim-factory-at-startup](x1/S04-claim-factory-at-startup.md) |
| [X02 自注册与装配](x2/README.md) | S32 | 每个模块包自带清单，按条件、先后、排除装配并出报告 | 1 | 写法一样，用 [spring-boot 的例子页](../spring-boot/x2/S32-module-manifest.md) |
|  | S32 | 起来以后、就绪之前，按次序各跑一次 | — | 没有，借 [spring-boot 的例子页](../spring-boot/x2/S32-startup-runners.md) |
|  | S32 | 每个 jar 带一份清单，收上来全装 | 3 | 写法一样，用 [spring 的例子页](../spring/x2/S32-spring-factories.md) |
|  | S32 | 按类型向容器要一遍，排好序用 | 5 | 写法一样，用 [spring 的例子页](../spring/x2/S32-collect-by-type.md) |
|  | S32 | 扫方法、字段注解逐个登记 | 1 | 写法一样，用 [spring 的例子页](../spring/x2/S32-annotated-method.md) |
|  | S32 | 扫包或扫目录，收下带标记的类和文件 | 4 | 写法一样，用 [spring 的例子页](../spring/x2/S32-component-scan.md) |
|  | S32 | 声明带注解的接口，扫出来登记成客户端 | 1 | [S32-annotated-interface-client](x2/S32-annotated-interface-client.md) |
|  | S32 | 配置里点名处理器，按名字接到通道 | 2 | [S32-listed-handlers](x2/S32-listed-handlers.md) |
|  | S32 | 同一个登记器递给各模块挨个填 | — | 没有，借 [spring 的例子页](../spring/x2/S32-config-callbacks.md) |
|  | S14 | 等别的服务能用了再继续 | — | 没有，借 [spring-boot 的例子页](../spring-boot/x2/S14-wait-for-dependencies.md) |
|  | S14 | 声明先建谁，停机反着来 | — | 没有，借 [spring 的例子页](../spring/x2/S14-depends-on.md) |
|  | S17 | 每条连接一个实例，断开就销毁 | — | 没有，借 [spring 的例子页](../spring/x2/S17-per-connection-handler.md) |
|  | S17 | 每个下游名字一套组件，缺省共用 | 2 | [S17-per-name-context](x2/S17-per-name-context.md) |
|  | S17 | 按租户开通，各模块建数据、注销时倒着拆 | — | 没有，照规格卡 |
| [X03 表驱动](x3/README.md) | S05 | 一批同类组件默认全开，按名字单独关 | 1 | 写法一样，用 [spring-boot 的例子页](../spring-boot/x3/S50-default-plus-override.md) |
|  | S50 | 几层设置叠起来：逐项盖，说得清谁定的 | 4 | [S50-layered-override](x3/S50-layered-override.md) |
|  | S05 | 不许再用的配置键清单：命中就拒绝启动 | — | 没有，借 [spring-boot 的例子页](../spring-boot/x4/S29-renamed-config-keys.md) |
|  | S05 | 点名的对象查表，走一点特殊处理 | 3 | 写法一样，用 [spring-boot 的例子页](../spring-boot/x3/S05-special-cases.md) |
|  | S05 | 特殊记号挂在对象自己身上 | — | 没有，借 [spring-boot 的例子页](../spring-boot/x3/S05-special-cases.md) |
|  | S05 | 不许带过去的字段名单：转发、回显、打日志前剔掉 | 3 | [S05-header-denylist](x3/S05-header-denylist.md) |
|  | S05 | 只放行名单上的类型 | 1 | 写法一样，用 [spring-security 的例子页](../spring-security/x3/S05-type-allowlist.md) |
|  | S24 | 一个操作一行，统一入口查级别再调 | — | 没有，借 [spring-boot 的例子页](../spring-boot/x3/S24-operation-table.md) |
|  | S24 | 往外部工具或服务发的命令清单 | — | 没有，照规格卡 |
|  | S24 | 每个方法声明事务、缓存这类单一参数 | — | 没有，借 [spring 的例子页](../spring/x3/S24-transaction-attribute.md) |
|  | S28 | 整份配置绑成一个有类型的对象 | 1 | 写法一样，用 [spring-boot 的例子页](../spring-boot/x3/S28-typed-config-object.md) |
|  | S28 | 每个操作的入参逐个声明 | 1 | 写法一样，用 [spring 的例子页](../spring/x3/S28-named-value.md) |
|  | S23 | 从上往下先中先算，全不中就拒绝或报错 | 1 | 写法一样，用 [spring-security 的例子页](../spring-security/x3/S23-access-rule-table.md) |
|  | S30 | 一份声明生成路由、界面、帮助 | — | 没有，借 [spring-boot 的例子页](../spring-boot/x3/S30-one-declaration-many-outputs.md) |
|  | S30 | 对照表必须覆盖枚举每个值 | — | 没有，借 [spring-boot 的例子页](../spring-boot/x3/S30-enum-full-coverage.md) |
|  | S30 | 常量或映射只写一处，各处来查 | 1 | 没有，照规格卡 |
|  | S50 | 一行一个数据来源，按清单顺序叠成一份 | 1 | [S50-source-list](x3/S50-source-list.md) |
|  | S50 | 几个来源各交一批，按优先级拼成一份 | 3 | [S50-merge-sources](x3/S50-merge-sources.md) |
|  | S50 | 一个全局值，个别点名换掉 | 1 | 写法一样，用 [spring-boot 的例子页](../spring-boot/x3/S50-default-plus-override.md) |
|  | S50 | 每组一份设置，没写的项逐层取公共缺省 | — | 没有，借 [spring-boot 的例子页](../spring-boot/x3/S50-named-groups.md) |
|  | **新写法** | 一组一行：公共缺省加每组覆盖，组名对账 | — | 没有，借 [spring-boot 的例子页](../spring-boot/x3/S50-named-groups.md) |
|  | S52 | 一个对接方一行接入参数 | — | 没有，借 [spring-security 的例子页](../spring-security/x3/S52-counterparty-table.md) |
|  | **新写法** | 内置一张缺省表，使用者追加或改几行 | — | 没有，借 [spring-boot 的例子页](../spring-boot/x3/S50-default-plus-override.md) |
| [X04 对接](x4/README.md) | S06 | 两边各有一串版本，取最新，功能逐个放行 | — | 没有，借 [spring-boot 的例子页](../spring-boot/x4/S06-version-range.md) |
|  | S06 | 两边各报清单，求交挑一个 | — | 没有，借 [spring 的例子页](../spring/x4/S06-media-type-negotiation.md) |
|  | S06 | 有能力走快路，没有走通用路 | 1 | 写法一样，用 [spring 的例子页](../spring/x4/S06-optional-capability-interface.md) |
|  | S07 | 几处给的连接信息翻成一种 | — | 没有，借 [spring-boot 的例子页](../spring-boot/x4/S07-connection-info.md) |
|  | S07 | 一份设置翻给几家库或服务器 | — | 没有，借 [spring-boot 的例子页](../spring-boot/x4/S07-required-vs-best-effort.md) |
|  | S07 | 同一个值几处来源，按顺序取 | 1 | 写法一样，用 [spring 的例子页](../spring/x4/S07-property-source.md) |
|  | S07 | 每家包一层适配器，翻成一种对象 | 3 | 写法一样，用 [spring 的例子页](../spring/x4/S07-provider-adapter.md) |
|  | S07 | 各入口的请求抄成只读视图，分流规则只认它 | 1 | [S07-request-view](x4/S07-request-view.md) |
|  | S07 | 几套注册系统的记录合成一种实例清单 | 1 | [S07-registry-instance](x4/S07-registry-instance.md) |
|  | S07 | 各家的报错翻成自家一套 | — | 没有，借 [spring 的例子页](../spring/x4/S07-exception-translator.md) |
|  | S29 | 改名或弃用，旧写法还能用一阵 | — | 没有，借 [spring-boot 的例子页](../spring-boot/x4/S29-renamed-config-keys.md) |
|  | S29 | 开放的名值设置，缺项补从严值 | — | 没有，借 [spring-security 的例子页](../spring-security/x4/S29-open-settings-map.md) |
|  | S29 | 消息带上写入方的版本号，读的人按引用取定义 | 1 | [S29-versioned-message](x4/S29-versioned-message.md) |
|  | S29 | S29 接口只增不改，带版本和长度 | — | 没有，照规格卡 |
| [X05 步骤链与撤销](x5/README.md) | 不搭框架 | 不用搭：一个方法顺序调用 | 2 | [P01-plain-sequence](../spring/x5/P01-plain-sequence.md) |
|  | P01 | 基础配置逐项追加，建的时候按固定次序落地 | — | 没有，借 [spring-boot 的例子页](../spring-boot/x5/P01-immutable-builder.md) |
|  | P01 | 耗时阶段挨个跑，停在哪说清，临时物清掉 | — | 没有，借 [spring-boot 的例子页](../spring-boot/x5/P01-stage-chain-with-cleanup.md) |
|  | P01 | 步骤登记成清单逐个跑 | 1 | 写法一样，用 [spring 的例子页](../spring/x5/P01-listed-steps.md) |
|  | P01 | 建链路做到一半失败，已建的拆掉再抛 | 2 | [P01-build-link-with-teardown](x5/P01-build-link-with-teardown.md) |
|  | P01 | 向外部系统登记、运行、注销成对做 | 1 | [P01-register-run-deregister](x5/P01-register-run-deregister.md) |
|  | P01 | 步骤写死，子类覆盖几步 | 6 | 写法一样，用 [spring 的例子页](../spring/x5/P01-fixed-steps-with-overrides.md) |
|  | P01 | 步骤写死，处理逻辑和定制回调传进来 | 3 | 写法一样，用 [spring 的例子页](../spring/x5/P01-fixed-steps-with-callback.md) |
|  | S08 | S08 可逆步骤梯 | 1 | 写法一样，用 [spring 的例子页](../spring/x5/S08-lifecycle-rollback-on-failure.md) |
|  | S08 | 一批订阅或绑定全成或全撤 | 2 | [S08-bind-batch-rollback](x5/S08-bind-batch-rollback.md) |
|  | S09 | 借来用一下，当场就还 | 1 | 写法一样，用 [spring 的例子页](../spring/x5/S09-template-borrow-return.md) |
|  | S09 | 一次操作里多处要用同一份资源 | — | 没有，借 [spring 的例子页](../spring/x5/S09-template-borrow-return.md) |
|  | S09 | 临时换掉设置或上下文，做完换回原来的 | — | 没有，借 [spring 的例子页](../spring/x5/S09-restore-previous-context.md) |
|  | S09 | 边做边登记归还，范围结束时一起还 | 3 | 写法一样，用 [spring 的例子页](../spring/x5/S09-request-destruction-callback.md) |
|  | S09 | 按键现建的客户端，下线或停机时关 | 2 | [S09-close-by-key-on-unbind](x5/S09-close-by-key-on-unbind.md) |
|  | S09 | 一次任务造出的临时物，成败都删 | — | 没有，借 [spring-boot 的例子页](../spring-boot/x5/P01-stage-chain-with-cleanup.md) |
|  | S09 | 进程退出时按先后做完登记的收尾 | — | 没有，借 [spring-boot 的例子页](../spring-boot/x5/S09-process-shutdown-hook.md) |
| [X06 先验后提交](x6/README.md) | S11 | S11 运行中换活对象：先建好试过再换 | — | 没有，借 [spring-boot 的例子页](../spring-boot/x6/S11-rebuild-then-swap.md) |
|  | S11 | S11 几份输入全部读到才一次生效 | 1 | 写法一样，用 [spring-boot 的例子页](../spring-boot/x6/S11-load-all-then-apply.md) |
|  | S11 | S11 一张表整张换新，几个模块马上用上 | 1 | 写法一样，用 [own 的例子页](../own/x6/S11-swap-whole-table.md) |
|  | S11 | S11 副本上改、整体校验后换上 | — | 没有，借 [spring 的例子页](../spring/x6/S11-stage-then-commit.md) |
|  | S11 | S11 整批全查过才动别人系统里的东西 | 1 | [S11-check-all-then-delete](x6/S11-check-all-then-delete.md) |
|  | S11 | S11 换发整批凭证：备齐验过才换 | — | 没有，借 [spring-security 的例子页](../spring-security/x6/S11-reissue-then-swap.md) |
|  | S10 | S10 三段式协商 | — | 没有，照规格卡 |
| [X07 重试与升级](x7/README.md) | S44 | 有人等结果的退避重试 | 4 | 写法一样，用 [spring 的例子页](../spring/x7/S44-retry-with-backoff.md) |
|  | S44 | 替别人转发的请求，按返回结果重发 | 2 | [S44-forward-retry](x7/S44-forward-retry.md) |
|  | S44 | 没人等结果，一直试到恢复 | 1 | 写法一样，用 [spring 的例子页](../spring/x7/S44-reconnect-loop.md) |
|  | S45 | 熔断加回退：连着出错就先不调，给备用结果 | 2 | [S45-circuit-breaker-fallback](x7/S45-circuit-breaker-fallback.md) |
|  | S46 | 重试用完转死信，存成了才算处理掉 | 2 | [S46-dead-letter](x7/S46-dead-letter.md) |
|  | S46 | 失败的消息挪到延时重试队列，不堵后面的 | — | 没有，借 [own 的例子页](../own/x7/S46-delayed-retry-queue.md) |
|  | S12 | 原实例重试，不行换一个实例 | 3 | [S12-next-instance](x7/S12-next-instance.md) |
|  | **新写法** | 固定几个地址，一个不通换下一个 | 1 | [S12-next-instance](x7/S12-next-instance.md) |
|  | S12 | S12 升级阶梯 | — | 没有，借 [spring 的例子页](../spring/x7/S12-transport-fallback.md) |
|  | S13 | S13 乐观重试环 | — | 没有，借 [flowable 的例子页](../flowable/x7/S13-retry-on-version-conflict.md) |
| [X08 状态机](x8/README.md) | S42 | 发出去的链接、验证码只认一次 | — | 没有，借 [spring-security 的例子页](../spring-security/x8/S42-one-time-token.md) |
|  | S42 | 认领后办事，重复提交就追回已发的 | — | 没有，借 [spring-security 的例子页](../spring-security/x8/S42-claim-and-replay-revoke.md) |
|  | S42 | 每次用都换新值，旧值再现就整条作废 | — | 没有，借 [spring-security 的例子页](../spring-security/x8/S42-rotate-and-detect-theft.md) |
|  | S42 | 对方带来的请求编号，见过就拒 | — | 没有，借 [spring-security 的例子页](../spring-security/x8/S42-seen-once-registry.md) |
|  | S54 | 对方的通知会重发，只处理一次并回成功 | — | 没有，借 [own 的例子页](../own/x8/S54-callback-inbox.md) |
|  | S54 | 相同内容重复登记，拿回原来那一份 | 1 | 没有，照规格卡 |
|  | P02 | 照图声明转移表的状态机 | — | 没有，照规格卡 |
|  | P02 | 一个状态字段，比较旧值再推进 | — | 没有，借 [spring 的例子页](../spring/x8/P02-cas-advance.md) |
|  | P02 | 每个状态只写它允许的动作 | — | 没有，借 [spring 的例子页](../spring/x8/P02-state-methods.md) |
|  | P02 | 下游连续出错就暂停，到点放一笔试探 | 1 | [P02-timed-breaker](x8/P02-timed-breaker.md) |
| [X09 数据流图](x9/README.md) | P03 | P03 流式数据流图 | 1 | 写法一样，用 [pipeliner 的例子页](../pipeliner/x9/P03-batch-graph.md) |
| [X10 发布与下线](x10/README.md) | S15 | 能接请求了才向注册中心登记，下线先注销 | 2 | [S15-register-after-ready](x10/S15-register-after-ready.md) |
|  | S15 | 停机时先停收新请求，等在途做完，到点强停 | — | 没有，借 [spring-boot 的例子页](../spring-boot/x10/S15-graceful-shutdown.md) |
|  | S15 | 对外入口最后开、最先关，起到一半失败全停掉 | 3 | 写法一样，用 [spring-boot 的例子页](../spring-boot/x10/S15-start-last-stop-first.md) |
|  | S15 | 共用的昂贵资源，最后一个使用者走了才关 | — | 没有，借 [spring-boot 的例子页](../spring-boot/x10/S15-last-user-closes.md) |
|  | S15 | 建好了才露面，建失败或关闭时把登记撤干净 | 1 | 写法一样，用 [spring 的例子页](../spring/x10/S15-build-then-publish.md) |
|  | S15 | 填好就冻结，之后谁也不能改 | — | 没有，借 [spring 的例子页](../spring/x10/S15-build-then-publish.md) |
|  | S15 | 线程池停机：不收新任务，限时等排队的做完 | — | 没有，借 [spring 的例子页](../spring/x10/S15-executor-lifecycle.md) |
|  | S15 | 长连接和监听器随应用启停，可反复启停 | — | 没有，借 [spring 的例子页](../spring/x10/S15-executor-lifecycle.md) |
|  | S16 | 换掉正在用的对象：等用旧实例的调用做完再销毁 | 1 | [S16-swap-after-in-flight](x10/S16-swap-after-in-flight.md) |
|  | S16 | 运行中暂停、恢复某一个消费者，别的照常 | 1 | [S16-pause-one-consumer](x10/S16-pause-one-consumer.md) |
|  | S16 | 从消息队列取消息的程序停机：先停取，做完再确认 | — | 没有，借 [own 的例子页](../own/x10/S16-consumer-shutdown.md) |
|  | S16 | 暂停进新的，等在跑的做完，改完接着开 | — | 没有，借 [spring 的例子页](../spring/x10/S16-pause-and-drain.md) |
|  | S16 | 用读写锁改运行中的查找表 | — | 没有，借 [spring 的例子页](../spring/x10/S16-pause-and-drain.md) |
|  | S55 | 叫停正在做的长事，干活的在批次边界自己停 | — | 没有，借 [spring-batch 的例子页](../spring-batch/x10/S55-cooperative-stop.md) |
| [X11 异步与延后](x11/README.md) | S18 | 结果由别处晚点送来，多路只认第一个 | 1 | 写法一样，用 [spring 的例子页](../spring/x11/S18-deferred-result.md) |
|  | S18 | 发出去原地限时等回音 | — | 没有，借 [spring 的例子页](../spring/x11/S18-send-and-wait.md) |
|  | S18 | 处理方法返回「将来的值」，完成后接着处理 | — | 没有，借 [spring 的例子页](../spring/x11/S18-async-return-value.md) |
|  | S19 | 过程明细先攒着，看结局决定发不发 | — | 没有，借 [spring-boot 的例子页](../spring-boot/x11/S19-decide-on-outcome.md) |
|  | S19 | 处理方还没准备好，先存着，就绪后补做 | — | 没有，借 [spring 的例子页](../spring/x11/S19-buffer-until-ready.md) |
|  | S19 | 启动早期建好的对象，就绪时原样移交给正式容器 | 1 | [S19-handover-early-objects](x11/S19-handover-early-objects.md) |
|  | S19 | 事务提交后再发消息（丢了能补回） | 1 | 写法一样，用 [spring 的例子页](../spring/x11/S19-transactional-event-listener.md) |
|  | S19 | 消息一条都不许丢（发件箱） | — | 没有，借 [spring 的例子页](../spring/x11/S19-transactional-event-listener.md) |
|  | S19 | 响应体先不写出去，几道处理改完一次写出 | 1 | [S19-rewrite-before-send](x11/S19-rewrite-before-send.md) |
|  | S19 | 响应发出去之前统一补做几件事 | — | 没有，借 [spring 的例子页](../spring/x11/S19-before-commit-actions.md) |
|  | S19 | 一路记账，收尾时归并处理一次 | — | 没有，借 [spring 的例子页](../spring/x11/S19-collect-then-process.md) |
|  | S19 | 记一笔给同一用户的下一个请求 | — | 没有，借 [spring-security 的例子页](../spring-security/x11/S19-return-to-original-request.md) |
|  | S21 | 改动停下来了才处理一次 | — | 没有，借 [spring-boot 的例子页](../spring-boot/x11/S21-quiet-period.md) |
|  | S21 | 等目录里的文件拷完了再处理 | — | 没有，借 [spring-boot 的例子页](../spring-boot/x11/S21-directory-snapshot.md) |
|  | S21 | 同一对象的事一件件按顺序做，不合并 | — | 没有，借 [spring 的例子页](../spring/x11/S21-ordered-delivery.md) |
|  | S21 | 重复触发合并成一次（事件位） | — | 没有，照规格卡 |
|  | S57 | 按时刻表触发，错过和重叠按声明办 | — | 没有，借 [flowable 的例子页](../flowable/x11/S57-persisted-timer-claim.md) |
| [X12 钩子](x12/README.md) | **新写法** | 前一个改完交给下一个接着改（回调返回新值） | 5 | 写法一样，用 [spring 的例子页](../spring/x12/NEW-relay-rewrite.md) |
|  | **新写法** | 各家各出一份，框架收齐再合并使用 | 1 | 写法一样，用 [spring 的例子页](../spring/x12/NEW-collect-contributions.md) |
|  | **新写法** | 几个来源各交一批，按优先级拼成一份 | 1 | 写法一样，用 [spring-cloud 的例子页](../spring-cloud/x3/S50-merge-sources.md) |
|  | **新写法** | 只填一个函数改报文，编解码归框架 | 4 | [NEW-rewrite-body](x12/NEW-rewrite-body.md) |
|  | S20 | 启动分阶段，每步通知一次，成败都要告诉 | 2 | 写法一样，用 [spring-boot 的例子页](../spring-boot/x12/S20-startup-phases.md) |
|  | S20 | 开始通知一次，结束带结局再通知 | 2 | [S20-task-lifecycle](x12/S20-task-lifecycle.md) |
|  | S20 | 异步结果回来后通知，回调线程不许阻塞 | 1 | [S20-send-result](x12/S20-send-result.md) |
|  | S20 | 东西变了发个事件，各模块按键更新自己那份设置 | 5 | 写法一样，用 [spring-boot 的例子页](../spring-boot/x17/S39-push-new-value.md) |
|  | S20 | 发事件，订阅方失败就让发起方一起失败 | 7 | 写法一样，用 [spring 的例子页](../spring/x12/S20-application-event.md) |
|  | S20 | 发事件，各家各做各的，一个出错不连累别人 | 3 | 写法一样，用 [spring 的例子页](../spring/x12/S20-isolated-listeners.md) |
|  | S22 | 认领的检查全过才放行，没人认领就拒绝 | 2 | [S22-claimants-all-pass](x12/S22-claimants-all-pass.md) |
|  | S22 | 出错时问一圈：整批报错，还是跳过这条 | 1 | [S22-fail-or-skip](x12/S22-fail-or-skip.md) |
|  | S22 | 任一方说排除就出局 | — | 没有，借 [spring 的例子页](../spring/x12/S22-exclude-filter.md) |
|  | S22 | 任一方赞成就定，没人表态按缺省 | — | 没有，借 [spring-boot 的例子页](../spring-boot/x12/S22-any-yes-or-default.md) |
|  | S22 | 各部件报状态，取最差的当总状态 | 1 | 写法一样，用 [spring-boot 的例子页](../spring-boot/x12/S22-worst-status-wins.md) |
|  | S22 | 全部检查问完，原因一次列全 | — | 没有，借 [spring 的例子页](../spring/x12/S22-collect-all.md) |
|  | S22 | 全部校验做完，原因收齐，对外只说无效 | — | 没有，借 [spring-security 的例子页](../spring-security/x12/S22-token-validators.md) |
|  | S22 | 几条规则合成：有赞成也有否决，或按任一、全部、都不组合 | — | 没有，借 [spring-security 的例子页](../spring-security/x12/S22-allow-deny-vote.md) |
|  | S22 | 进门可否决，放行过的倒序收尾 | — | 没有，借 [spring 的例子页](../spring/x12/S22-handler-interceptor.md) |
|  | S41 | 公共过滤器和各接口自配的合成一条链 | 2 | [S41-merged-filter-chain](x12/S41-merged-filter-chain.md) |
|  | S41 | 一层层筛候选名单 | 1 | [S41-narrowing-layers](x12/S41-narrowing-layers.md) |
|  | S41 | 按清单给同一接口套几层，每层挑操作 | 1 | 写法一样，用 [spring-boot 的例子页](../spring-boot/x12/S41-layers-from-list.md) |
|  | S41 | 处理分开始、成功、失败、结束几个点叠回调 | — | 没有，借 [spring-boot 的例子页](../spring-boot/x12/S41-callbacks-per-phase.md) |
|  | S41 | 一串过滤器，每层手里拿着下一步 | 4 | 写法一样，用 [spring 的例子页](../spring/x12/S41-web-filter-chain.md) |
|  | S41 | 写个同接口的类包住原实现 | 6 | 写法一样，用 [spring 的例子页](../spring/x12/S41-delegating-decorator.md) |
|  | S43 | 平台给默认、各方再改：默认能盖，各方撞了就报错 | 10 | 写法一样，用 [spring-boot 的例子页](../spring-boot/x12/S43-defaults-first-user-last.md) |
|  | S43 | 往同一个对象上只加不覆盖 | — | 没有，借 [spring 的例子页](../spring/x12/S43-mutate-in-place.md) |
|  | S43 | 定制回调返回改过的对象或替换品，框架接着用 | 2 | 写法一样，用 [spring 的例子页](../spring/x12/NEW-relay-rewrite.md) |
|  | S43 | 全局一份加按名字各一份，层层叠 | 3 | [S43-per-name-customizers](x12/S43-per-name-customizers.md) |
|  | S43 | 框架只给一个回调位置，几方要改得自己组合 | 3 | [S43-single-slot-compose](x12/S43-single-slot-compose.md) |
| [X13 限额与流控](x13/README.md) | **新写法** | 内存里只留最近 N 条 | — | 没有，借 [spring-boot 的例子页](../spring-boot/x13/NEW-keep-latest-n.md) |
|  | S48 | 很重的操作同一时刻只许一个 | — | 没有，借 [spring-boot 的例子页](../spring-boot/x13/S48-one-at-a-time.md) |
|  | S48 | 部署了好几台，同名任务同一时刻只许一台跑 | 1 | [S48-one-per-name](x13/S48-one-per-name.md) |
|  | **新写法** | 不同取值的个数设上限 | — | 没有，借 [spring-boot 的例子页](../spring-boot/x13/NEW-distinct-values-cap.md) |
|  | S49 | 传进来的东西太大就整次拒绝 | 3 | [S49-input-size-cap](x13/S49-input-size-cap.md) |
|  | S49 | 单次计算的步数或深度设死上限 | — | 没有，借 [spring 的例子页](../spring/x13/S49-hard-cap.md) |
|  | **新写法** | 内存放不下就转磁盘 | — | 没有，借 [spring 的例子页](../spring/x13/NEW-spill-to-disk.md) |
|  | S47 | 一段时间内最多几次 | 2 | [S47-rate-limit-by-key](x13/S47-rate-limit-by-key.md) |
|  | S48 | 限同时在跑几个：短调用等一小会儿或当场拒 | 1 | 写法一样，用 [spring 的例子页](../spring/x13/S48-concurrency-throttle.md) |
|  | S48 | 限同时在跑几个：长任务受理后排队，稍后来取 | — | 没有，借 [spring 的例子页](../spring/x13/S48-concurrency-throttle.md) |
|  | S48 | 同一账号最多几个同时在线 | — | 没有，借 [spring-security 的例子页](../spring-security/x13/S48-concurrent-session-limit.md) |
|  | **新写法** | 用过即记的记录表限总条数和单个来源 | — | 没有，借 [spring-security 的例子页](../spring-security/x13/S26-replay-record-quota.md) |
|  | **新写法** | 下游要多少给多少，不要就停收 | — | 没有，借 [spring 的例子页](../spring/x13/NEW-demand-backpressure.md) |
|  | **新写法** | 对方收得慢：丢最旧的或断开 | — | 没有，借 [spring 的例子页](../spring/x13/NEW-drop-or-disconnect.md) |
|  | S51 | 按权重把请求分给几方 | 2 | 没有，照规格卡 |
|  | S25 | S25 约束聚合 | — | 没有，照规格卡 |
|  | S26 | S26 层级配额记账 | — | 没有，借 [spring-security 的例子页](../spring-security/x13/S26-replay-record-quota.md) |
|  | S27 | S27 双水位背压 | — | 没有，借 [flowable 的例子页](../flowable/x13/S27-fetch-by-remaining-capacity.md) |
| [X14 上下文契约](x14/README.md) | S31 | 链上的步骤：前面要先算好，响应没发出才能改 | 2 | [S31-chain-stage-preconditions](x14/S31-chain-stage-preconditions.md) |
|  | S31 | 分装配期和运行期，没准备好就取当场报错 | — | 没有，借 [spring-boot 的例子页](../spring-boot/x14/S31-frozen-after-start.md) |
|  | S31 | 声明「必须在事务里 / 不许在事务里」 | — | 没有，借 [spring 的例子页](../spring/x14/S31-transaction-required.md) |
|  | S31 | 方法上写明要什么权限才能调 | — | 没有，借 [spring-security 的例子页](../spring-security/x14/S31-permission-annotation.md) |
|  | S31 | 进门绑好上下文，用时取不到就报错 | — | 没有，借 [spring 的例子页](../spring/x14/S31-bound-context.md) |
|  | S31 | 对象状态不对就拒绝调用 | — | 没有，借 [spring 的例子页](../spring/x14/S31-state-guard.md) |
|  | S31 | 用类型标出哪些插件能用在受限场合 | — | 没有，借 [spring 的例子页](../spring/x14/S31-sync-only-type.md) |
| [X15 恢复与对账](x15/README.md) | S33 | S33 意图日志与重放 | — | 没有，借 [own 的例子页](../own/x15/S33-bank-payout.md) |
|  | S34 | S34 待办标记与重做 | — | 没有，照规格卡 |
|  | S35 | 用之前把外部资源补齐（读现状，只补差） | 1 | [S35-ensure-external-resources](x15/S35-ensure-external-resources.md) |
|  | S35 | 记下清单，连上或重连后整份重设 | 1 | [S35-ensure-external-resources](x15/S35-ensure-external-resources.md) |
|  | S35 | 启动时按声明登记（增、改，可删） | — | 没有，借 [spring 的例子页](../spring/x15/S35-scheduler-registration.md) |
|  | S53 | 一长串活分批做，记到哪个位置，停了接着做 | — | 没有，借 [spring-batch 的例子页](../spring-batch/x15/S53-checkpoint-per-chunk.md) |
| [X16 期限与心跳](x16/README.md) | S36 | 调下游挂时限，到点掐断给固定结果 | 2 | [S36-timeout-per-route](x16/S36-timeout-per-route.md) |
|  | S36 | 隔一会儿问一次，直到好了或到期 | — | 没有，借 [spring-boot 的例子页](../spring-boot/x16/S36-poll-until-deadline.md) |
|  | S36 | 阻塞调用没有超时参数，看门狗到点关连接 | — | 没有，借 [spring-boot 的例子页](../spring-boot/x16/S36-watchdog-for-blocking-call.md) |
|  | S36 | 到点主动出面，完成和超时只认先到的 | — | 没有，借 [spring 的例子页](../spring/x16/S36-async-timeout.md) |
|  | S36 | 整件事一个总时限，每一步只用剩下的时间 | — | 没有，照规格卡 |
|  | S36 | 一批事情限时做完，到点不再等 | — | 没有，照规格卡 |
|  | S37 | 登记后定时续约，丢了补登记或停手 | 2 | [S37-register-and-renew](x16/S37-register-and-renew.md) |
|  | S37 | 常驻进程里选一台当主，续不上就停手 | 1 | [S37-hold-leadership](x16/S37-hold-leadership.md) |
|  | S37 | 定时探活，探不通就摘下 | 2 | [S37-active-probe](x16/S37-active-probe.md) |
|  | S37 | 定时巡检，过期就收回 | — | 没有，借 [spring 的例子页](../spring/x16/S37-session-heartbeat.md) |
|  | S37 | 用到时查过期，顺带清扫 | — | 没有，借 [spring 的例子页](../spring/x16/S37-lazy-expiry.md) |
|  | S37 | 长连接两头互发心跳 | — | 没有，照规格卡 |
|  | S56 | 换人或改单后发新号，落账处拒旧号 | — | 没有，借 [flowable 的例子页](../flowable/x16/S56-result-only-from-current-holder.md) |
| [X17 缓存与失效](x17/README.md) | S38 | 读的时候没有就查，改的时候作废 | — | 没有，借 [spring 的例子页](../spring/x17/S38-load-and-evict.md) |
|  | S38 | 同一个键只让一个去取，第一次用到才建 | 3 | 写法一样，用 [spring 的例子页](../spring/x17/S38-cache-get-loader.md) |
|  | S38 | 经过的下游响应抄一份，下次直接回 | 2 | [S38-pass-through-response](x17/S38-pass-through-response.md) |
|  | S38 | 一轮任务里整组读一次，用完丢掉 | 1 | [S38-batch-per-run](x17/S38-batch-per-run.md) |
|  | S38 | 查不到也记着，条数有上限 | — | 没有，借 [spring 的例子页](../spring/x17/S38-view-cache.md) |
|  | S38 | 不会变的东西算一次记着 | 1 | 写法一样，用 [spring 的例子页](../spring/x17/S38-derived-table.md) |
|  | S39 | 换了新值，推给登记过的使用方 | 1 | 写法一样，用 [spring-boot 的例子页](../spring-boot/x17/S39-push-new-value.md) |
|  | S39 | 通知到了只记过期，下次用时重建 | 2 | [S39-mark-stale](x17/S39-mark-stale.md) |
|  | S39 | 收到事件在旁边重建整张表再换上 | 3 | [S39-rebuild-snapshot](x17/S39-rebuild-snapshot.md) |
|  | S39 | 改对象的方法里顺手清掉它算出的缓存 | — | 没有，借 [spring 的例子页](../spring/x17/S39-advice-changed.md) |
|  | S39 | 改一处，登记过的各方和下级都作废 | 1 | 写法一样，用 [spring 的例子页](../spring/x17/S39-cascade-reset.md) |
|  | S40 | 几秒内重复来，给上次的结果 | — | 没有，借 [spring-boot 的例子页](../spring-boot/x17/S40-short-ttl-result.md) |
|  | S40 | 按名字命中后核对是不是原来那个对象 | 1 | 写法一样，用 [spring-boot 的例子页](../spring-boot/x17/S40-same-source-check.md) |
|  | S40 | 隔一阵看一眼版本，变了才重做 | 1 | 写法一样，用 [spring 的例子页](../spring/x17/S40-message-reload.md) |
|  | S40 | 后台定时比对版本或内容，变了才换 | 4 | [S40-background-compare](x17/S40-background-compare.md) |
|  | S40 | 带来的编号本地没有，就去取一次 | — | 没有，借 [spring-security 的例子页](../spring-security/x17/S40-key-rotation-refetch.md) |
|  | S40 | 用坏了才丢掉重取，只再试一次 | — | 没有，借 [spring 的例子页](../spring/x17/S40-drop-on-failure.md) |
|  | S40 | 请求方带版本号来问，没变就不重发 | — | 没有，借 [spring 的例子页](../spring/x17/S40-conditional-request.md) |

<!-- /gen -->

## 可以改规格卡的地方

2026-12-25 已按下表改了 `shapes/`：加了 8 个变体（S44 到 S51），每张新卡回 Linux 7.0 源码找了至少 3 个独立子系统的证据；另改了 6 张旧卡的说明。四批里受影响的条目都重新对过，这一批改归 29 条（都判部分），另有 5 条 S37 的实例按补过的卡重写了「差在哪」。

| 哪里 | 当时的建议 | 做了什么 |
|---|---|---|
| X07 | 四批都有「隔一会儿原样再做，有次数和总时限」这种退避重试，S12、S13 都管不到；这一批又多出熔断加回退、转死信、替别人转发按结果重发三种。15 条里 12 条归不进现有变体，可以考虑加变体 | 加了 [S44 退避重试](../../shapes/S44-backoff-retry.md)、[S45 熔断与回退](../../shapes/S45-circuit-breaker.md)、[S46 死信转存](../../shapes/S46-dead-letter.md)。替别人转发按结果重发归在 S44 里（卡上 R13、R14 两条是为它写的）。这一批 7 条归 S44，2 条归 S45，2 条归 S46；「固定几个地址挨个试」1 条仍是新写法 |
| X13 | 「单位时间最多几次」「同时最多几个」「单个请求最大多大」，四批都有，S25、S26、S27 都管不到。这一批 7 条全是 | 加了 [S47 按键限速](../../shapes/S47-rate-limit.md)、[S48 并发名额](../../shapes/S48-concurrency-permits.md)、[S49 硬上限](../../shapes/S49-hard-cap.md)。这一批 2 条归 S47，2 条归 S48，3 条归 S49 |
| X12 / X03 | 「同一项设置几处都能给，按固定次序谁盖谁」这一批反复出现：几个来源各交一批再合并（X12 的新写法），一张设置表分几层（记在 S05 例外表）。规格卡里没有一张卡把「次序固定、能查出最后谁定的、某一处挂了怎么办」说全 | 在 X03 下加了 [S50 分层取值](../../shapes/S50-layered-settings.md)。这一批 9 条归它：6 条原来记在 S05 或 X03 的新写法里，3 条从 X12 的新写法换过来；[几个来源各交一批](x3/S50-merge-sources.md) 那一页跟着挪到了 x3 下 |
| S02 / S04 | 两张卡的分界要写明。这一批按这条分：钥匙是数据（名字、类型、请求里的一段），登记时声明，引擎查表，归 S02；每个实现自己写一段判断「是不是我的」，引擎挨个问，归 S04 | 两张卡的第 1 节都写上了这条分界，构形页「别和这些混」也加了一条 |
| S20 | 只发一个进程内事件、不管谁听、听的人抛错会怎样的，这一批都记成「部分」。卡片可以写明：发事件本身不算通知链，要有登记、次序和出错处置 | S20 卡第 1 节写明了 |
| S43 | 框架里的定制链多数没有「改完以后整体再验一遍」。这一批仍按贴合算；卡片的检查一栏可以写明这一步是业务里要自己加的 | S43 卡写明了：收口校验框架里常缺，业务里要自己加 |
| S15 | 6 条里 5 条是「部分」，多数只有一半：只管「准备好了才登记」，或只管「下线先注销」。和上一批看到的一样，可以写明两半能单独用 | S15 卡写明了两半可以单独用，各自要守哪几条 |
| S37 | 5 条全是「部分」。规格卡写的是一方管很多对方的心跳；这一批是反过来的一侧（自己去登记、自己续约、发现被摘了重新登记），以及主动去探对方。可以补上这两种 | S37 卡补了「自己去续」「主动去探」两种站位：规则 R9 到 R17、硬规则 9 到 11，内核证据是 NFS 客户端续约、NVMe 保活、TCP 保活、SCTP 心跳和邻居表探测 |
| 按比例分流量 | 现有构形里没有，这一批 2 条，记在对不上的清单里 | 在 X13 下加了 [S51 按权重分配](../../shapes/S51-weighted-share.md)，这 2 条从对不上改归它 |

## 没找到的

第二遍对每个没有实例的变体专门又找了一遍。结论和最接近的位置：

<!-- gen:empty -->

- **S14 依赖就绪与聚合装配（Deferred Readiness + Aggregate Assembly）**（[X02 自注册与装配](x2/README.md)）：搜了 CountDownLatch/allOf/zip、就绪事件监听、deferred/pending/isReady、reschedule/bindingRetryInterval、informer 同步、Pod 就绪、睡眠循环、启动依赖检查。最像的是 spring-cloud-stream 的 BindingService.java:203（绑定失败后台重试，已记 Z24-04）：差在由定时器重试而不是依赖就绪事件触发，没有专用的「稍后再试」结果，也没有部件清单和到齐装配。其余是一次性阻塞等待或只检查一次。结论：没有。
- **S24 操作定义表（Operation Definition Table）**（[X03 表驱动](x3/README.md)）：搜了管理端点的读写注解、各 @*Mapping 控制器、按操作声明权限的写法（0 处）、Map 到处理器/函数的分发表、EndpointInfo/OperationInfo 类名、按名字挂路由的 RouterFunctions。最像的两处：网关端点清单（AbstractGatewayControllerEndpoint.java:109）只用于展示；网关路由行（route/RouteDefinition.java:47 起，一行带条件、过滤器和元数据）是按条件顺序匹配的，已按 S23 一类看待。差的是：按操作码或名字直接取行、行内声明权限与参数规格、唯一分发器按行检查后才调用处理函数。没有 S24。
- **S10 三段式协商（Three-phase Negotiation）**（[X06 先验后提交](x6/README.md)）：搜了 canCommit/canApply/canRefresh/veto/tryReserve/confirm/compensate（零命中）、commit/rollback/abort、事务管理器和 Kafka 事务方法。最像的是 RestartEndpoint.java:185 的暂停恢复和 RabbitBindingCleaner.java:94 的全查后删；都缺每个参与方可拒绝的预占和对应的取消。Kafka、Spring 事务的两阶段在外部库。结论：没有。
- **S33 意图日志与重放（Intent Log and Replay）**（[X15 恢复与对账](x15/README.md)）：搜了 journal/outbox/checkpoint/PENDING/unfinished、recover、findRunning/getLastJobExecution。最像的是 TaskLifecycleListener.java:293（先写任务记录）和 TaskJobLauncherApplicationRunner.java:127（按上次失败记录重启）；前者没有启动时扫记录按类型重放，后者的重放在 Spring Batch。结论：没有。
- **S34 待办标记与重做（Dirty Mark and Redo）**（[X15 恢复与对账](x15/README.md)）：搜了 dirty/incomplete/PENDING、lock 文件、orphan/leftover、启动时清理。最像的是 JGitEnvironmentRepository.java:636 启动取库时删残留 index.lock；缺框架自己在动手前写的标记和对标记对象的重做。结论：没有。
- **S13 乐观重试环（Optimistic Retry Loop）**（[X07 重试与升级](x7/README.md)）：没有。搜了 compareAndSet、resourceVersion/ModifyIndex/BadVersion/409、updateAndGet 一类、捕获冲突或并发异常、lockResourceVersion/If-Match/@Version。最像的是 Fabric8LeadershipController.java:187-194 带版本写回选主记录：有凭据，差冲突后当场整段重做的循环（128-131 行只记日志，等 LeaderInitiator 下一周期），循环体也不是留给使用者填的。
- **S42 一次性凭据（One-Time Credential）**（[X08 状态机](x8/README.md)）：没有。搜了 compareAndSet、putIfAbsent/getAndSet、setIfAbsent/getAndDelete（0 处）、nonce/replay/one-time、带旧值条件的 SQL 更新或删除、按键 remove、已处理标记、事件编号去重。最像的是 spring-cloud-task/spring-cloud-task-core/src/main/java/org/springframework/cloud/task/listener/TaskLifecycleListener.java:277（预分配执行编号的认领），差原子认领：只查是否已结束，写入无条件；其次 WebhookValidatorFilter.java:88 只验签不认领。一次性凭据的流程在本仓库依赖的库或对端服务（Vault 等）里，不在这里。
- **S21 事件位与单消费者（Event Bits + Single Consumer）**（[X11 异步与延后](x11/README.md)）：没有。搜了 compareAndSet/getAndSet、各类队列、单线程执行器、定时任务、Sinks、pending/queued、drain/mailbox/workQueue/reconcile、watch 与 informer 回调。最像的是 FileMonitorConfiguration.java:183-190 和 :241-290（定时取走全部事件、去重、逐个处理），缺事件种类与处理函数这个扩展点、缺处理前重读状态；其次 Fabric8LeaderRecordWatcher.java:84-89 配 Fabric8LeadershipController.java:54-81（多个来源触发、处理时重读状态），缺事件位合并和唯一消费者；EurekaInstanceMonitor.java:72-78 缺合并和串行。Kubernetes informer 的工作队列在客户端库里，不算本仓库的。
- **S26 层级配额记账（Hierarchical Charge）**（[X13 限额与流控](x13/README.md)）：没有。搜了许可、配额、预算、分层字样（parent/global/perRoute/perHost）和上限比较；限流器与舱壁都只有一级。最像的是 spring-cloud-openfeign/spring-cloud-openfeign-core/src/main/java/org/springframework/cloud/openfeign/clientconfig/HttpClient5FeignConfiguration.java:77-78 的总量加每路由连接上限，差在逐级记账和退回全在 HttpClient 库里。
- **S27 双水位背压（Dual-watermark Backpressure）**（[X13 限额与流控](x13/README.md)）：没有。搜了水位、背压算子、pause/resume、预取、队列与集合大小阈值；没有任何地方用停线和恢复线两条线控制上游。最像的是 spring-cloud-stream/core/spring-cloud-stream/src/main/java/org/springframework/cloud/stream/binder/DefaultBinding.java:165 的暂停恢复和 RabbitExchangeQueueProvisioner.java:629 的队列长度上限，前者是人工开关，后者由 broker 执行。
- **S25 约束聚合（Constraint Aggregation）**（[X13 限额与流控](x13/README.md)）：没有符合规格卡的（长期持有请求、撤销后重算、变了才作用）。搜了 Math.min/max、strictest、aggregate、StatusAggregator。最像的是 spring-cloud-netflix/spring-cloud-netflix-eureka-client/src/main/java/org/springframework/cloud/netflix/eureka/EurekaHealthCheckHandler.java:170 的状态合并，差在每次现查现算；已记为 Z21-02（X12/S22），这里只在 also_add 挂一笔。

<!-- /gen -->

没有实例不说明变体没用，要靠别的框架补证据。对不上任何构形的机制见 [out.md](out.md)。

## 可信到什么程度

每一步换人做，记录都在 [data/](data/)。

| 步骤 | 做了什么 | 结果 |
|---|---|---|
| 清点 | 30 个分区，2,219 个文件逐个入账：2,195 个读了全文，24 个只看了签名 | 347 条机制 |
| 按构形复核 | 另一批人横着看全部十三个项目，25 个单元、167 个搜索式补漏 | 补进 12 条，合并 31，换构形 16，删 29，留下 299 |
| 第二遍逐条核对 | 第三批人每条回源码核对归类和说明；删掉的 29 条也换人再看一遍 | 299 个判定：对 202，改说明 89，换归类 7，删 1。删掉的里有 2 条被建议恢复，再换人看后仍然删掉 |
| 第二遍找漏 | 按构形在全部项目里搜 278 个搜索式；账本里记「没有机制」的 255 个文件抽 23 个换人重读全文 | 搜出 2 条，都收了；重读的文件没有漏掉的机制，有 1 处卡片说明写错，已改 |
| 固定流程贴全 | 第四批人按环节给每张卡片逐步贴源码 | 287 张卡片，1,625 步；77 张有环节确实不存在（多数在仓库以外的库里），卡片上写了原因 |
| 例子页和选型行 | 作者写，另一人核对说明文字和骨架 | 见下 |
| 试写 | 只凭文档写 8 道业务题，两轮 | 见下 |

最后是 **300 条：贴合 92，部分 195，对不上 13**（2026-12-25 规格卡加变体、改归之后是贴合 83，部分 206，对不上 11：改归的条目对着新卡都判了部分，多数是因为关键的一段在仓库以外的库里）。

读的时候请记住这些限度：

- **源码都是静态阅读**，没有构建和运行。页面上标「推断」的，用之前要自己验证。
- **很多环节在仓库以外。** 熔断怎么数失败、锁怎么过期、选主怎么续、消息怎么重投，实现在 Resilience4j、Spring Integration、Kubernetes 客户端、Kafka 和 RabbitMQ 的客户端里，这一批没有读。卡片上标了缺哪些环节；例子页的骨架把缺的环节自己补全了，那部分没有框架源码作证。
- **卡片里不评价框架自己的缺陷。** 有些行为和直觉不一样，卡片只写「自己写的时候该怎么做」。用 Spring Cloud 本身时，每个开关、每条兜底都要写测试确认它真的生效。
- **骨架都用 Java 21 编译过，主路径和失败路径另写测试跑过。** 注册中心、配置中心、消息队列、共享存储都是内存里的替身，没有接真的，没有起过多台机器，时钟不齐、网络分区只是在替身里模拟。
- **找漏有限度。** 账本里「没有机制」的 255 个文件只抽了 23 个重读。成批的遗漏应该没有，零星的还会有。
- **第二遍改的 89 处说明没有再逐条复核。**
- **清点、复核、写页都由同一档模型完成**，会犯同类的错。
- **脚本保证的**是：文件都入了账、位置真实、源码块逐字一致、骨架能编译、每条规则在骨架里有标注。归类对不对、规则是不是真做到了，脚本保证不了。
- **「贴合」和「部分」有主观成分**，相差一两条不必当真。

### 例子页和选型行的核对

写页的人不核对自己写的页。核对的人要回源码找依据，要把骨架真跑起来，还要专门想「照抄会出什么事」。

| 轮次 | 页 | 查了多少条说法 | 改了多少条 | 骨架改了多少处 |
|---|---:|---:|---:|---:|
| 第一轮：全部例子页 | 56 | 1,095 | 146 | 106 |
| 第二轮：按第一轮试写意见改过或新写的页 | 13 | 289 | 46 | 49 |
| 第三轮：第二轮试写之后又改过的页，只看改动处 | 10 | 202 | 31 | 8 |
| 自己写的那页[延时重试队列](../own/x7/S46-delayed-retry-queue.md) | 1 | 34 | 8 | 4 |

记录在 [data/check/](data/check/) 和 [own/data/check/](../own/data/check/)。第一轮核对的人还指出两处借来的页差得远，各补写了一页：[多台只许一台跑](x13/S48-one-per-name.md)、[启动早期建好的对象原样移交](x11/S19-handover-early-objects.md)。第一轮里最重的几类错，都是骨架照抄会出事的，已经改掉：

- **规则写了，骨架没做。** 「稍后补登记」「注销后等对方缓存过期」「不支持暂停就报错」只有一句注释；有十来页没有装配的地方，启动、关闭没有人调。
- **确认和业务放在同一段里。** 确认消息出错被当成处理失败，重试用完后把已经记过账的消息写进了死信。
- **记录晚于动作。** 事务提交之后才插发件记录，中间崩溃就没有记录可补。
- **只接了 `Exception`。** 回调抛 `Error` 时，已经造出来的对象不关，续约的定时任务不再跑，任务原来的异常被顶掉。
- **头名分大小写。** `Set-Cookie`、`Cache-Control` 换个大小写，带着用户身份的响应就进了缓存。
- **权限和去重只查了一半。** 有动作权限就能改任何订单；同一个请求号换了内容，拿到的是旧结果；限额名和键拼在一起会撞。
- **坏数据被当成没有。** 可选来源读到了但内容不合法，被当成缺失跳过；乱码消息被当成「可以跳过」。
- **超时以后的东西没有去处。** 到点直接取消，迟到的响应丢了；超时把大家共用的占位置成了失败，还一直留在表里。

第二轮查的是整段重写过的规则和骨架，最重的几条：

- 确认失败且退回也失败时会把业务重做一遍；停机或抛 `Error` 时本批没处理的消息没有退回，接着就丢了。
- 探活的探针当场阻塞会卡死巡检线程，被摘掉的地址全部回不来；探活的旧结果会把刚被真实请求摘掉的地址放回去。
- 超时放弃的登记可能在注销之后才到达中心，把已经下线的节点写回名单。现在每次登记带会话号，中心拒收作废的会话。
- 放行兜底的上限按固定窗口清零，窗口交界处能放出两倍。
- 存储接口没要求实现不阻塞，限流的总时限形同虚设。
- 来源挂住时启动会一直卡住；依赖成环抛 `Error` 时早期建好的对象没人关。
- 熔断页和状态机页对「业务拒绝算不算下游正常」说法相反，已经统一成「不算成也不算败」。

第三轮只看第二轮试写之后的改动，骨架逻辑基本没再动，改的多是说法和「哪些能省」表：

- 「能省」的每一行都照着拿掉试过：有两行照原话拿掉会编译不过，有一行省掉以后的后果没写，都改了。
- 确认消息失败以后没有等，会空转；应有键的清单为空时不报错、等于不查；先启动巡检再校验配置，配错时线程退不掉。
- 补查任务自己没权限时会把好单撤掉；不开端口的节点首次没登记上时，补登记用的是守护线程，进程会直接退出。
- 自己写的延时重试队列页：熔断打开时不取消息，照原来的接法永远不会转半开；被熔断挡住、没发出去的调用也算了一次处理，会白白耗尽次数。

### 试写

出 8 道业务题，每道换一个没参与过的人，只给他仓库入口，看他多久找到页、照着写出来的代码对不对。改完文档再换 8 个人做同样的题。题目在 [TRIAL_TASK.md](../TRIAL_TASK.md)（C1 到 C8），产出在 [data/audit/trial/](data/audit/trial/)。

| 题 | 第一轮：第几个文件到要用的页 | 第二轮 | 第二轮的代码 |
|---|---|---|---|
| C1 按合作方按接口限流 | 第 3 个，但页里只有单机的骨架，多台共用存储要自己推 | 第 3 个 | 编译通过；两个实例 64 个线程同时抢，恰好放过 40 个；存储出错、挂住、配置缺项都跑过 |
| C2 库存服务熔断兜底 | 第 3 个，时限只是接口上的一句注释，下游挂住时半开回不来 | 第 3 个 | 编译通过；19 项全过，含半开时 100 并发只发 1 笔、参数错原样抛出、放行额度用完 |
| C3 三个接入地址，换地址加探活 | 第 3、4 个，两页怎么拼没写，两处指路互相矛盾 | 第 3、4 个 | 编译通过；换地址、摘除放回、超时先查单、全都不通、同号并发只扣一次都跑过 |
| C4 收银终端登记续约 | 第 3、4 个，两页的接口对不上，首次登记要绕着做 | 第 3、4 个 | 编译通过；23 项全过，含被摘后重登、停用后不回来、首次登记失败 |
| C5 费率三处来源谁盖谁 | 第 3 个，总部一断费率会悄悄跳回本地值，查不出最后是谁定的 | 第 3 个 | 编译通过；16 项全过，含总部报错和挂住、本地文件坏了、旧值超限 |
| C6 订单类型对照表几秒内生效 | 第 3 个，没有引用校验的示范，直接改库怎么发现要另找一页 | 第 5 个，先读了一页用不上的（指路已改） | 编译通过；启动失败、坏表不换、库故障、未知类型、并发刷新都跑过 |
| C7 加积分消息失败后放一边 | 第 3 个，重投要自己设计，次数含不含首次没说 | 第 3 个 | 编译通过；重复投递、坏报文、4 次后进死信、重投、停机都跑过；为了不堵后面的消息，自己改成了延时重试队列 |
| C8 对账任务三台只许一台跑 | 第 3 个，没说占位过期不能证明原来那台已经停了 | 第 3 个 | 编译通过；没抢到、续期断、超时、旧代次写入被拒、确认后接手都跑过 |

不算任务书本身，从 `archs/README.md` 数起。注册中心、消息队列、共享存储、运维平台都是内存里的替身。

第一轮后改的（十张页的规则和骨架大多重写）：

- 限流页加了多台共用存储的骨架和「每秒几次、冲到几次」的换算表；存储出错时放行还是拒绝由配置显式选。
- 熔断页的时限改由调用方强制；业务拒绝不算成也不算败；放行兜底有上限并要补查。
- 换地址页加了先记单、结果不明先查单；探活页加了和它拼着用的一节。
- 登记续约页把首次登记改成显式的一步，续约结果分四种，加了节点一侧从启动到下线的整段。
- 来源合并页把来源失败分成三档，启动时和刷新时分开选，每一项都带是谁定的。
- 整表页加了整表校验和引用校验；没有事件时定时看版本号。
- 死信页加了重投的整段，次数的含义写死。
- 多台只许一台跑的页写明占位过期不能证明原来那台已经停了，给了三种做法和各自的代价。
- 登记续约页里「常驻进程选一台当主」那部分拆成了单独一页：[选一台当主，续不上就停手](x16/S37-hold-leadership.md)。
- 本批 README 重排：常见需求的直达表放最前，很宽的大表放最后。

第二轮代码都写对并跑通了，又挑出这些，也已改掉：

- **骨架变长以后不知道哪些能省。** 改过的十张页，骨架前面都加了一张表：分几块、各管哪几条规则、什么条件下能省。
- **不能堵住后面消息的那种重试没有页。** 补了一页[延时重试队列](../own/x7/S46-delayed-retry-queue.md)，自己写的，放在 `own/`。
- 熔断打开时请求发不到下游，只有下游才能判断的业务错会被兜底放行。加成一条规则：本地能校验的先校验，放行的要补查、能撤回。
- 同一个请求号换了金额再提交，会拿到上一次的「成功」。现在记单时连内容指纹一起记，不一样就报错。
- 登记的会话号，规则说每次换新，骨架却是一直复用。定成「从头一次发登记到注销用同一个」，两边对齐。
- 对照表被误删一整行时整表校验拦不住。加了「应有的键都在」。
- 「确认原来那台停了才接手」只给了半块代码，也没说前提。现在是完整的一段，并写明每次运行必须是独立的进程或容器。

**还没解决的**：

- 注册中心、配置中心、消息队列、共享存储、运维平台都没接真的，也没起过多台机器。时钟不齐、网络分区只在替身里模拟过。
- 限流页里接真实存储的两段只是提纲，没有编译和运行。
- 改过的页大多在 400 行上下，比别的页长。能省的部分靠那张表说明，没有另给一份短的骨架。
- X09、X15 的意图日志和待办重做、X07 的乐观重试、X13 的三个规格卡变体，这个框架没有实例，指向前几批的页、自己写的例子或规格卡，这次没有重新试写。
- 第二轮试写之后的改动和新写的延时重试队列页只核对过，没有再找人试写。
- 8 道题都是常见需求，冷门需求好不好找没有试过。

## 重跑检查

```bash
# 十三个项目各自检出到 ../spring-cloud-2026.0.1/<项目名>，标签见本页开头的表
git clone --depth 1 -b v5.1.1 https://github.com/spring-cloud/spring-cloud-commons ../spring-cloud-2026.0.1/spring-cloud-commons
python3 -I tools/arch_build.py spring-cloud           # 重新合成，生成路由表、选型页、变体页、卡片
python3 -I tools/arch_check.py spring-cloud all       # 字段、位置、入账、链接
python3 -I tools/arch_audit.py check spring-cloud     # 第二遍复核的产出
python3 -I tools/arch_flow.py check spring-cloud      # 每张卡片的环节是否都交代了
python3 -I tools/arch_skel.py spring-cloud            # 编译全部骨架、查规则落点，需要 JDK 21
python3 -I tools/excerpt_check.py --summary ../spring-cloud-2026.0.1 archs/spring-cloud/x*/*-*.md archs/spring-cloud/x*/cases/*.md
```
