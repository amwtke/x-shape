# Spring Boot 4.2.1：证据和可信程度

[← 按需求找写法](README.md) · [方法](../METHOD.md)

源码固定在 [v4.2.1](https://github.com/spring-projects/spring-boot/tree/v4.2.1)（`7d866394`）。只看随框架发布的主代码：3,233 个源文件，每个都入了账。测试代码、样例程序、文档示例、构建脚本、只有说明的 `package-info`、搬进来的第三方 JSON 代码不在内，数目见 [zones.json](data/zones.json)。

原计划拆成两批，后来两部分一起做完：核心和构建工具是 Z01 到 Z13，各集成模块是 Z14 到 Z28。

## 各构形有多少实例

<!-- gen:matrix -->

| 构形 | 变体 | 贴合 | 部分 | 例子页 |
|---|---|---:|---:|---|
| [X01 插件](x1/README.md) | S01 接口表（Ops Table） | 7 | 9 | [health-check-template](x1/S01-health-check-template.md) |
|  | S02 注册与匹配表（Registry + Match Table） | 7 | 8 | [by-name-list-choices](x1/S02-by-name-list-choices.md)、[exactly-one-handler](x1/S02-exactly-one-handler.md) |
|  | S03 可切换策略（Switchable Policy） | — | 51 | [back-off-when-provided](x1/S03-back-off-when-provided.md)、[ordered-candidates](x1/S03-ordered-candidates.md) |
|  | S04 认领链（Claim Chain） | 8 | 32 | [failure-explainers](x1/S04-failure-explainers.md)、[first-source-wins](x1/S04-first-source-wins.md) |
| [X02 自注册与装配](x2/README.md) | S32 自注册（Self-Registration） | 24 | 13 | [module-manifest](x2/S32-module-manifest.md)、[startup-runners](x2/S32-startup-runners.md) |
|  | S14 依赖就绪与聚合装配（Deferred Readiness + Aggregate Assembly） | 1 | 3 | [wait-for-dependencies](x2/S14-wait-for-dependencies.md) |
|  | S17 每租户实例（Per-tenant Instance） | — | — |  |
| [X03 表驱动](x3/README.md) | S24 操作定义表（Operation Definition Table） | 1 | 2 | [operation-table](x3/S24-operation-table.md) |
|  | S28 声明式字段表（Declarative Field Table） | 1 | 5 | [typed-config-object](x3/S28-typed-config-object.md) |
|  | S23 规则表（Rule Table） | 1 | 2 |  |
|  | S05 例外表（Quirk Table） | 2 | 10 | [special-cases](x3/S05-special-cases.md) |
|  | S50 分层取值（Layered Settings） | — | 4 | [default-plus-override](x3/S50-default-plus-override.md)、[named-groups](x3/S50-named-groups.md) |
|  | S52 对接方参数表（Peer Parameter Table） | — | 3 |  |
|  | S30 单一事实源（Single Source of Truth） | 3 | 6 | [enum-full-coverage](x3/S30-enum-full-coverage.md)、[one-declaration-many-outputs](x3/S30-one-declaration-many-outputs.md) |
|  | 规格卡以外的新写法 | — | 3 |  |
| [X04 对接](x4/README.md) | S07 中立中间表示（Neutral Intermediate Representation） | 10 | 21 | [connection-info](x4/S07-connection-info.md)、[required-vs-best-effort](x4/S07-required-vs-best-effort.md) |
|  | S06 能力协商与回退（Capability Negotiation + Fallback） | 3 | 1 | [version-range](x4/S06-version-range.md) |
|  | S29 可扩展接口契约（Extensible Interface Contract） | — | 3 | [renamed-config-keys](x4/S29-renamed-config-keys.md) |
| [X05 步骤链与撤销](x5/README.md) | P01 MyLuncher 顺序步骤链 | — | 35 | [immutable-builder](x5/P01-immutable-builder.md)、[stage-chain-with-cleanup](x5/P01-stage-chain-with-cleanup.md) |
|  | S08 可逆步骤梯（Reversible Step Ladder） | — | — |  |
|  | S09 作用域资源（Scope-bound Resource） | — | 10 | [process-shutdown-hook](x5/S09-process-shutdown-hook.md) |
| [X06 先验后提交](x6/README.md) | S11 校验后原子提交（Validate-then-Commit） | — | 4 | [load-all-then-apply](x6/S11-load-all-then-apply.md)、[rebuild-then-swap](x6/S11-rebuild-then-swap.md) |
|  | S10 三段式协商（Three-phase Negotiation） | — | — |  |
| [X07 重试与升级](x7/README.md) | S13 乐观重试环（Optimistic Retry Loop） | — | — |  |
|  | S44 退避重试（Backoff Retry） | — | 3 |  |
|  | S12 升级阶梯（Escalation Ladder） | — | — |  |
|  | S45 熔断与回退（Circuit Breaker） | — | — |  |
|  | S46 死信转存（Dead Letter） | — | — |  |
|  | 规格卡以外的新写法 | — | 1 |  |
| [X08 状态机](x8/README.md) | P02 statemachine 审批流状态机 | — | — |  |
|  | S42 一次性凭据（One-Time Credential） | — | — |  |
|  | S54 幂等受理（Idempotent Receipt） | — | — |  |
| [X09 数据流图](x9/README.md) | P03 pipeliner 流式数据流图 | — | — |  |
| [X10 发布与下线](x10/README.md) | S15 两段式生命周期（Two-phase Lifecycle） | 1 | 12 | [graceful-shutdown](x10/S15-graceful-shutdown.md)、[last-user-closes](x10/S15-last-user-closes.md)、[start-last-stop-first](x10/S15-start-last-stop-first.md) |
|  | S16 关闸排空（Gate and Drain） | — | 1 |  |
|  | S55 协作式停止（Cooperative Stop） | — | — |  |
| [X11 异步与延后](x11/README.md) | S18 请求对象与完成回调（Request Object + Completion） | — | — |  |
|  | S19 边界兑现（Settle at the Boundary） | — | 4 | [decide-on-outcome](x11/S19-decide-on-outcome.md) |
|  | S21 事件位与单消费者（Event Bits + Single Consumer） | — | 2 | [directory-snapshot](x11/S21-directory-snapshot.md)、[quiet-period](x11/S21-quiet-period.md) |
|  | S57 按时刻表触发（Schedule Trigger） | — | — |  |
| [X12 钩子](x12/README.md) | S20 事件通知链（Notifier Chain） | 4 | 9 | [startup-phases](x12/S20-startup-phases.md) |
|  | S22 钩子点与裁决栈（Hook Points and Verdict Stack） | 9 | 8 | [any-yes-or-default](x12/S22-any-yes-or-default.md)、[worst-status-wins](x12/S22-worst-status-wins.md) |
|  | S41 同接口套层（Same-Interface Wrapper Stack） | 5 | 9 | [callbacks-per-phase](x12/S41-callbacks-per-phase.md)、[layers-from-list](x12/S41-layers-from-list.md) |
|  | S43 先缺省后定制（Defaults Then Customizers） | 13 | 2 | [defaults-first-user-last](x12/S43-defaults-first-user-last.md) |
|  | 规格卡以外的新写法 | 4 | — |  |
| [X13 限额与流控](x13/README.md) | S26 层级配额记账（Hierarchical Charge） | — | — |  |
|  | S27 双水位背压（Dual-watermark Backpressure） | — | — |  |
|  | S47 按键限速（Rate Limit） | — | — |  |
|  | S48 并发名额（Concurrency Permits） | — | 1 | [one-at-a-time](x13/S48-one-at-a-time.md) |
|  | S49 硬上限（Hard Cap） | — | 1 |  |
|  | S51 按权重分配（Weighted Share） | — | — |  |
|  | S25 约束聚合（Constraint Aggregation） | — | 1 |  |
|  | 规格卡以外的新写法 | — | 5 | [distinct-values-cap](x13/NEW-distinct-values-cap.md)、[keep-latest-n](x13/NEW-keep-latest-n.md) |
| [X14 上下文契约](x14/README.md) | S31 上下文契约（Context Contract） | — | 2 | [frozen-after-start](x14/S31-frozen-after-start.md) |
| [X15 恢复与对账](x15/README.md) | S33 意图日志与重放（Intent Log and Replay） | — | — |  |
|  | S34 待办标记与重做（Dirty Mark and Redo） | — | — |  |
|  | S35 期望状态对账（Desired-State Reconcile） | — | — |  |
|  | S53 进度位点续做（Progress Cursor Resume） | — | — |  |
| [X16 期限与心跳](x16/README.md) | S36 请求期限与超时处置（Request Deadline and Timeout Handler） | — | 4 | [poll-until-deadline](x16/S36-poll-until-deadline.md)、[watchdog-for-blocking-call](x16/S36-watchdog-for-blocking-call.md) |
|  | S37 心跳与租约（Heartbeat and Lease） | — | — |  |
|  | S56 代次隔离（Generation Fencing） | — | — |  |
| [X17 缓存与失效](x17/README.md) | S38 未命中填充（Fill on Miss） | 2 | 15 |  |
|  | S39 改时通知失效（Invalidate on Change） | — | 4 | [push-new-value](x17/S39-push-new-value.md) |
|  | S40 用时校验（Validate on Use） | — | 6 | [same-source-check](x17/S40-same-source-check.md)、[short-ttl-result](x17/S40-short-ttl-result.md) |
| **合计** | | **106** | **315** | |

另有 [46 处对不上任何构形](out.md)。

<!-- /gen -->

## 看出来的事

**最多的是「挑一家」和「让人改一改」。** X01 有 122 条，X12 有 63 条，加起来占四成。Spring Boot 做的事大多是：看装了什么、配了什么，挑一家出来，按缺省设好，再让使用者改几处。业务里做公共组件，照的就是这两类。

**「平台先设好，使用者后改」有一套固定写法，原来规格卡里没有，2026-12-25 加成了 [S43 先缺省后定制](../../shapes/S43-defaults-then-customize.md)。** X12 原来的 19 条新写法里 15 条归了它（13 条贴合、2 条部分）。固定的部分是：平台的缺省先跑，使用者的回调后跑，后跑的说了算。它和已有的几种钩子都不一样：不表决，也不接力改写一个返回值，大家改的是同一个对象。框架里两个使用者改同一项时后跑的胜出，不报错；业务里多个团队共用组件时要改成冲突就报错，例子页是按这个写的。

**X08、X09、X15 一条实例都没有。** 去重、数据流图、宕机恢复，这个框架都不管。重试只有 4 条，都很小：三处写死的小循环，一处是把配置装成重试策略。这几类选型页里借了别处的页。

**2026-12-25 规格卡又加了 8 个变体（S44 到 S51），这一批有 9 条改归，都是部分。** 重试 3 条归 [S44 退避重试](../../shapes/S44-backoff-retry.md)；「很重的操作同一时刻只许一个」1 条归 [S48 并发名额](../../shapes/S48-concurrency-permits.md)；写 JSON 的嵌套层数上限 1 条归 [S49 硬上限](../../shapes/S49-hard-cap.md)；「同一项能在单项、前缀、总缺省几层给，逐项取」的 4 条归 [S50 分层取值](../../shapes/S50-layered-settings.md)（端点和指标的开关、观测的开关、HTTP 客户端分组的设置）。改归前每条都回源码按新卡重新对过，再由另一人独立核对。X07 下还留着 1 条新写法（起不来就等有人改好再试，不按时间重试）；X13 下还留着「内存里只留 N 条」「不同取值个数上限」「转磁盘」；X03 下「一个对接方一行」「一组一行」「内置缺省表加几行」仍是新写法。

**2026-12-27 规格卡又改了一轮，这一批有 5 条改归。** X03 下加了 [S52 对接方参数表](../../shapes/S52-peer-parameter-table.md)，「一个对接方一行」的 3 条（OAuth2 客户端、SAML 依赖方、授权服务器客户端的配置项）归它，都是部分：这个仓库只做装表这一半，按编号取行和走流程在 Spring Security 里。[S29](../../shapes/S29-extensible-contract.md) 写明改名表归它，旧名翻新名的 2 条（配置项改名、自动配置类改名）从 X03 的 S05 改归 X04 的 S29，都是部分；另 1 条（不许再用的配置键清单，命中就拒绝启动）多数行不是改名，留在 S05。改归前每条都回源码重新对过，再由另一人独立核对。同一天 [S03](../../shapes/S03-switchable-policy.md) 把「启动时挑定」单列成一档，[S22](../../shapes/S22-hook-verdict-stack.md) 补了「全都没意见时按什么算」：这一批归 S03 的 51 条、归 S22 的 17 条没有重判，只把这两个变体下 4 页例子页和改名那一页的页尾对着改后的卡重写了。X03 下「一组一行」「内置缺省表加几行」仍是新写法。

**停机这一段写得细，但只管对外的请求。** 停收新请求、等在途做完、到点强停，都有现成的实例。从消息队列取消息的程序怎么停，主代码里没有完整的一份，补了一页[自己写的](../own/x10/S16-consumer-shutdown.md)。

**运行中换新的实例只有证书。** 先建好新的再换引用，两条都是。后台改一张费率表、几个模块一起用新的，没有实例，也补了一页[自己写的](../own/x6/S11-swap-whole-table.md)。

**同一件事常有几套代码。** Servlet 和响应式、几种服务器、几家客户端各写一套，缺省值和出错时的处理不总一样。换一家时要重新测。

## 细分成了哪些写法

每个构形按「照它写出来的代码结构不一样」分成几种写法，一共 178 种，其中 20 种是规格卡以外的新写法。110 种在这个框架里有实例；没有实例的指向前两批的例子页、自己写的例子或规格卡。

<!-- gen:split -->

| 构形 | 变体 | 写法 | 实例 | 例子页 |
|---|---|---|---:|---|
| [X01 插件](x1/README.md) | S01 | 接口里必做的抽象、可选的给默认实现 | 8 | 写法一样，用 [spring 的例子页](../spring/x1/S01-sql-parameter-source.md) |
|  | S01 | 基类做外壳，子类只写一步 | 3 | [S01-health-check-template](x1/S01-health-check-template.md) |
|  | S01 | 可选能力另开子接口，探到了才用 | 3 | 写法一样，用 [spring 的例子页](../spring/x4/S06-optional-capability-interface.md) |
|  | S01 | 只有一步可换，传一个单方法接口 | 2 | 写法一样，用 [spring 的例子页](../spring/x1/S01-single-method-callback.md) |
|  | S02 | 按键精确查表，重复和查不到都报错 | 1 | 写法一样，用 [spring 的例子页](../spring/x1/S02-sub-protocol-handler.md) |
|  | S02 | 按来源类型找处理方，恰好一个 | 7 | [S02-exactly-one-handler](x1/S02-exactly-one-handler.md) |
|  | S02 | 配置里写名字来选，写错列出可选值 | 4 | [S02-by-name-list-choices](x1/S02-by-name-list-choices.md) |
|  | S02 | 键从上下文来，再查表选目标 | — | 没有，借 [spring 的例子页](../spring/x1/S02-routing-data-source.md) |
|  | S02 | 一个请求能对上多条，按固定规则挑最具体的 | 2 | 写法一样，用 [spring 的例子页](../spring/x1/S02-handler-method-mapping.md) |
|  | S02 | 内置一套，使用方按同一个键换掉几项 | 1 | 写法一样，用 [spring 的例子页](../spring/x1/S02-overridable-defaults.md) |
|  | S03 | 按先后表挑一家，点名的优先 | 13 | [S03-ordered-candidates](x1/S03-ordered-candidates.md) |
|  | S03 | 使用者自己给了，默认整组退让 | 4 | [S03-back-off-when-provided](x1/S03-back-off-when-provided.md) |
|  | S03 | 装了哪个就用哪个，或按连到的是什么来挑 | 6 | 写法一样，用 [spring 的例子页](../spring/x1/S03-classpath-detect.md) |
|  | S03 | 按运行环境或应用类型挑一套 | 3 | 写法一样，用 [spring 的例子页](../spring/x1/S03-classpath-detect.md) |
|  | S03 | 配置里写一个值，在几套里选一套 | 16 | 写法一样，用 [spring 的例子页](../spring/x1/S03-default-slot.md) |
|  | S03 | 一个默认实现，可整个换掉某一步 | 9 | 写法一样，用 [spring 的例子页](../spring/x1/S03-default-slot.md) |
|  | S03 | 运行中按名字切换，出错退回默认 | — | 没有，照规格卡 |
|  | S04 | 失败后挨个问谁能讲清原因 | 1 | [S04-failure-explainers](x1/S04-failure-explainers.md) |
|  | S04 | 几个来源按次序取第一个有值的 | 13 | [S04-first-source-wins](x1/S04-first-source-wins.md) |
|  | S04 | 挨个直接试，认不了就换下一个 | 17 | 写法一样，用 [spring 的例子页](../spring/x1/S04-protocol-resolver.md) |
|  | S04 | 先问谁能接，再让他做 | 9 | 写法一样，用 [spring 的例子页](../spring/x1/S04-argument-resolver-composite.md) |
| [X02 自注册与装配](x2/README.md) | S32 | 每个模块包自带清单，按条件、先后、排除装配并出报告 | 5 | [S32-module-manifest](x2/S32-module-manifest.md) |
|  | S32 | 起来以后、就绪之前，按次序各跑一次 | 1 | [S32-startup-runners](x2/S32-startup-runners.md) |
|  | S32 | 每个 jar 带一份清单，收上来全装 | 8 | 写法一样，用 [spring 的例子页](../spring/x2/S32-spring-factories.md) |
|  | S32 | 按类型向容器要一遍，排好序用 | 9 | 写法一样，用 [spring 的例子页](../spring/x2/S32-collect-by-type.md) |
|  | S32 | 扫方法、字段注解逐个登记 | 3 | 写法一样，用 [spring 的例子页](../spring/x2/S32-annotated-method.md) |
|  | S32 | 扫包或扫目录，收下带标记的类和文件 | 9 | 写法一样，用 [spring 的例子页](../spring/x2/S32-component-scan.md) |
|  | S32 | 同一个登记器递给各模块挨个填 | 2 | 写法一样，用 [spring 的例子页](../spring/x2/S32-config-callbacks.md) |
|  | S14 | 等别的服务能用了再继续 | 2 | [S14-wait-for-dependencies](x2/S14-wait-for-dependencies.md) |
|  | S14 | 声明先建谁，停机反着来 | 2 | 写法一样，用 [spring 的例子页](../spring/x2/S14-depends-on.md) |
|  | S17 | 每条连接一个实例，断开就销毁 | — | 没有，借 [spring 的例子页](../spring/x2/S17-per-connection-handler.md) |
|  | S17 | 按租户开通，各模块建数据、注销时倒着拆 | — | 没有，照规格卡 |
| [X03 表驱动](x3/README.md) | S50 | 一个总缺省，逐项覆盖（可按前缀整组配） | 3 | [S50-default-plus-override](x3/S50-default-plus-override.md) |
|  | S05 | 少数几项点名改结果：例外对照表、进出名单 | 2 | [S50-default-plus-override](x3/S50-default-plus-override.md) |
|  | S05 | 不许再用的配置键清单：命中就拒绝启动 | 1 | 写法一样，用 [spring-boot 的例子页](../spring-boot/x4/S29-renamed-config-keys.md) |
|  | S05 | 点名的对象查表，走一点特殊处理 | 4 | [S05-special-cases](x3/S05-special-cases.md) |
|  | S05 | 特殊记号挂在对象自己身上 | 5 | [S05-special-cases](x3/S05-special-cases.md) |
|  | S28 | 整份配置绑成一个有类型的对象 | 3 | [S28-typed-config-object](x3/S28-typed-config-object.md) |
|  | S28 | 每个操作的入参逐个声明 | 3 | 写法一样，用 [spring 的例子页](../spring/x3/S28-named-value.md) |
|  | S50 | 每组一份设置，没写的项逐层取公共缺省 | 1 | [S50-named-groups](x3/S50-named-groups.md) |
|  | **新写法** | 一组一行：公共缺省加每组覆盖，组名对账 | 2 | [S50-named-groups](x3/S50-named-groups.md) |
|  | S52 | 一个对接方一行接入参数 | 3 | 写法一样，用 [spring-security 的例子页](../spring-security/x3/S52-counterparty-table.md) |
|  | **新写法** | 内置一张缺省表，使用者追加或改几行 | 1 | [S50-default-plus-override](x3/S50-default-plus-override.md) |
|  | S24 | 一个操作一行，统一入口查级别再调 | 2 | [S24-operation-table](x3/S24-operation-table.md) |
|  | S24 | 往外部工具或服务发的命令清单 | 1 | 没有，照规格卡 |
|  | S24 | 每个方法声明事务、缓存这类单一参数 | — | 没有，借 [spring 的例子页](../spring/x3/S24-transaction-attribute.md) |
|  | S23 | 从上往下先中先算，全不中就拒绝或报错 | 3 | 写法一样，用 [spring-security 的例子页](../spring-security/x3/S23-access-rule-table.md) |
|  | S30 | 一份声明生成路由、界面、帮助 | 6 | [S30-one-declaration-many-outputs](x3/S30-one-declaration-many-outputs.md) |
|  | S30 | 对照表必须覆盖枚举每个值 | 1 | [S30-enum-full-coverage](x3/S30-enum-full-coverage.md) |
|  | S30 | 常量或映射只写一处，各处来查 | 2 | 没有，照规格卡 |
| [X04 对接](x4/README.md) | S06 | 两边各有一串版本，取最新，功能逐个放行 | 2 | [S06-version-range](x4/S06-version-range.md) |
|  | S06 | 两边各报清单，求交挑一个 | 2 | 写法一样，用 [spring 的例子页](../spring/x4/S06-media-type-negotiation.md) |
|  | S06 | 有能力走快路，没有走通用路 | — | 没有，借 [spring 的例子页](../spring/x4/S06-optional-capability-interface.md) |
|  | S07 | 几处给的连接信息翻成一种 | 2 | [S07-connection-info](x4/S07-connection-info.md) |
|  | S07 | 一份设置翻给几家库或服务器 | 6 | [S07-required-vs-best-effort](x4/S07-required-vs-best-effort.md) |
|  | S07 | 同一个值几处来源，按顺序取 | 6 | 写法一样，用 [spring 的例子页](../spring/x4/S07-property-source.md) |
|  | S07 | 每家包一层适配器，翻成一种对象 | 15 | 写法一样，用 [spring 的例子页](../spring/x4/S07-provider-adapter.md) |
|  | S07 | 各家的报错翻成自家一套 | 2 | 写法一样，用 [spring 的例子页](../spring/x4/S07-exception-translator.md) |
|  | S29 | 改名或弃用，旧写法还能用一阵 | 3 | [S29-renamed-config-keys](x4/S29-renamed-config-keys.md) |
|  | S29 | 开放的名值设置，缺项补从严值 | — | 没有，借 [spring-security 的例子页](../spring-security/x4/S29-open-settings-map.md) |
|  | S29 | S29 接口只增不改，带版本和长度 | — | 没有，照规格卡 |
| [X05 步骤链与撤销](x5/README.md) | 不搭框架 | 不用搭：一个方法顺序调用 | 8 | [P01-plain-sequence](../spring/x5/P01-plain-sequence.md) |
|  | P01 | 基础配置逐项追加，建的时候按固定次序落地 | 5 | [P01-immutable-builder](x5/P01-immutable-builder.md) |
|  | P01 | 耗时阶段挨个跑，停在哪说清，临时物清掉 | 3 | [P01-stage-chain-with-cleanup](x5/P01-stage-chain-with-cleanup.md) |
|  | P01 | 步骤登记成清单逐个跑 | 1 | 写法一样，用 [spring 的例子页](../spring/x5/P01-listed-steps.md) |
|  | P01 | 步骤写死，子类覆盖几步 | 13 | 写法一样，用 [spring 的例子页](../spring/x5/P01-fixed-steps-with-overrides.md) |
|  | P01 | 步骤写死，处理逻辑和定制回调传进来 | 5 | 写法一样，用 [spring 的例子页](../spring/x5/P01-fixed-steps-with-callback.md) |
|  | S08 | S08 可逆步骤梯 | — | 没有，借 [spring 的例子页](../spring/x5/S08-lifecycle-rollback-on-failure.md) |
|  | S09 | 借来用一下，当场就还 | 1 | 写法一样，用 [spring 的例子页](../spring/x5/S09-template-borrow-return.md) |
|  | S09 | 一次操作里多处要用同一份资源 | — | 没有，借 [spring 的例子页](../spring/x5/S09-template-borrow-return.md) |
|  | S09 | 临时换掉设置或上下文，做完换回原来的 | 4 | 写法一样，用 [spring 的例子页](../spring/x5/S09-restore-previous-context.md) |
|  | S09 | 边做边登记归还，范围结束时一起还 | 3 | 写法一样，用 [spring 的例子页](../spring/x5/S09-request-destruction-callback.md) |
|  | S09 | 一次任务造出的临时物，成败都删 | 1 | [P01-stage-chain-with-cleanup](x5/P01-stage-chain-with-cleanup.md) |
|  | S09 | 进程退出时按先后做完登记的收尾 | 1 | [S09-process-shutdown-hook](x5/S09-process-shutdown-hook.md) |
| [X06 先验后提交](x6/README.md) | S11 | S11 运行中换活对象：先建好试过再换 | 2 | [S11-rebuild-then-swap](x6/S11-rebuild-then-swap.md) |
|  | S11 | S11 几份输入全部读到才一次生效 | 2 | [S11-load-all-then-apply](x6/S11-load-all-then-apply.md) |
|  | S11 | S11 一张表整张换新，几个模块马上用上 | — | 没有，借 [own 的例子页](../own/x6/S11-swap-whole-table.md) |
|  | S11 | S11 副本上改、整体校验后换上 | — | 没有，借 [spring 的例子页](../spring/x6/S11-stage-then-commit.md) |
|  | S11 | S11 换发整批凭证：备齐验过才换 | — | 没有，借 [spring-security 的例子页](../spring-security/x6/S11-reissue-then-swap.md) |
|  | S10 | S10 三段式协商 | — | 没有，照规格卡 |
| [X07 重试与升级](x7/README.md) | S44 | 有人等结果的退避重试 | 2 | 写法一样，用 [spring 的例子页](../spring/x7/S44-retry-with-backoff.md) |
|  | S44 | 没人等结果，一直试到恢复 | 1 | 写法一样，用 [spring 的例子页](../spring/x7/S44-reconnect-loop.md) |
|  | **新写法** | 起不来就等有人改，改好了自动再试 | 1 | 写法一样，用 [spring 的例子页](../spring/x7/S44-reconnect-loop.md) |
|  | S45 | 熔断加回退：连着出错就先不调，给备用结果 | — | 没有，借 [spring-cloud 的例子页](../spring-cloud/x7/S45-circuit-breaker-fallback.md) |
|  | S46 | 重试用完转死信，存成了才算处理掉 | — | 没有，借 [spring-cloud 的例子页](../spring-cloud/x7/S46-dead-letter.md) |
|  | S12 | S12 升级阶梯 | — | 没有，借 [spring 的例子页](../spring/x7/S12-transport-fallback.md) |
|  | S13 | S13 乐观重试环 | — | 没有，借 [flowable 的例子页](../flowable/x7/S13-retry-on-version-conflict.md) |
| [X08 状态机](x8/README.md) | S42 | 发出去的链接、验证码只认一次 | — | 没有，借 [spring-security 的例子页](../spring-security/x8/S42-one-time-token.md) |
|  | S42 | 认领后办事，重复提交就追回已发的 | — | 没有，借 [spring-security 的例子页](../spring-security/x8/S42-claim-and-replay-revoke.md) |
|  | S42 | 每次用都换新值，旧值再现就整条作废 | — | 没有，借 [spring-security 的例子页](../spring-security/x8/S42-rotate-and-detect-theft.md) |
|  | S42 | 对方带来的请求编号，见过就拒 | — | 没有，借 [spring-security 的例子页](../spring-security/x8/S42-seen-once-registry.md) |
|  | S54 | 对方的通知会重发，只处理一次并回成功 | — | 没有，借 [own 的例子页](../own/x8/S54-callback-inbox.md) |
|  | S54 | 同一批任务再提交，看上次结局定办法 | — | 没有，借 [spring-batch 的例子页](../spring-batch/x8/S54-same-business-key.md) |
|  | P02 | 照图声明转移表的状态机 | — | 没有，照规格卡 |
|  | P02 | 一个状态字段，比较旧值再推进 | — | 没有，借 [spring 的例子页](../spring/x8/P02-cas-advance.md) |
|  | P02 | 每个状态只写它允许的动作 | — | 没有，借 [spring 的例子页](../spring/x8/P02-state-methods.md) |
| [X09 数据流图](x9/README.md) | P03 | P03 流式数据流图 | — | 没有，借 [pipeliner 的例子页](../pipeliner/x9/P03-batch-graph.md) |
| [X10 发布与下线](x10/README.md) | S15 | 停机时先停收新请求，等在途做完，到点强停 | 3 | [S15-graceful-shutdown](x10/S15-graceful-shutdown.md) |
|  | S15 | 对外入口最后开、最先关，起到一半失败全停掉 | 6 | [S15-start-last-stop-first](x10/S15-start-last-stop-first.md) |
|  | S15 | 共用的昂贵资源，最后一个使用者走了才关 | 2 | [S15-last-user-closes](x10/S15-last-user-closes.md) |
|  | S15 | 建好了才露面，建失败或关闭时把登记撤干净 | 2 | 写法一样，用 [spring 的例子页](../spring/x10/S15-build-then-publish.md) |
|  | S15 | 填好就冻结，之后谁也不能改 | — | 没有，借 [spring 的例子页](../spring/x10/S15-build-then-publish.md) |
|  | S15 | 线程池停机：不收新任务，限时等排队的做完 | — | 没有，借 [spring 的例子页](../spring/x10/S15-executor-lifecycle.md) |
|  | S15 | 长连接和监听器随应用启停，可反复启停 | — | 没有，借 [spring 的例子页](../spring/x10/S15-executor-lifecycle.md) |
|  | S16 | 从消息队列取消息的程序停机：先停取，做完再确认 | — | 没有，借 [own 的例子页](../own/x10/S16-consumer-shutdown.md) |
|  | S16 | 暂停进新的，等在跑的做完，改完接着开 | 1 | 写法一样，用 [spring 的例子页](../spring/x10/S16-pause-and-drain.md) |
|  | S16 | 用读写锁改运行中的查找表 | — | 没有，借 [spring 的例子页](../spring/x10/S16-pause-and-drain.md) |
|  | S55 | 叫停正在做的长事，干活的自己在安全点看记号 | — | 没有，借 [spring-batch 的例子页](../spring-batch/x10/S55-cooperative-stop.md) |
| [X11 异步与延后](x11/README.md) | S18 | 结果由别处晚点送来，多路只认第一个 | — | 没有，借 [spring 的例子页](../spring/x11/S18-deferred-result.md) |
|  | S18 | 发出去原地限时等回音 | — | 没有，借 [spring 的例子页](../spring/x11/S18-send-and-wait.md) |
|  | S18 | 处理方法返回「将来的值」，完成后接着处理 | — | 没有，借 [spring 的例子页](../spring/x11/S18-async-return-value.md) |
|  | S19 | 过程明细先攒着，看结局决定发不发 | 1 | [S19-decide-on-outcome](x11/S19-decide-on-outcome.md) |
|  | S19 | 处理方还没准备好，先存着，就绪后补做 | 3 | 写法一样，用 [spring 的例子页](../spring/x11/S19-buffer-until-ready.md) |
|  | S19 | 事务提交后再发消息（丢了能补回） | — | 没有，借 [spring 的例子页](../spring/x11/S19-transactional-event-listener.md) |
|  | S19 | 消息一条都不许丢（发件箱） | — | 没有，借 [spring 的例子页](../spring/x11/S19-transactional-event-listener.md) |
|  | S19 | 响应发出去之前统一补做几件事 | — | 没有，借 [spring 的例子页](../spring/x11/S19-before-commit-actions.md) |
|  | S19 | 一路记账，收尾时归并处理一次 | — | 没有，借 [spring 的例子页](../spring/x11/S19-collect-then-process.md) |
|  | S19 | 记一笔给同一用户的下一个请求 | — | 没有，借 [spring-security 的例子页](../spring-security/x11/S19-return-to-original-request.md) |
|  | S21 | 改动停下来了才处理一次 | 1 | [S21-quiet-period](x11/S21-quiet-period.md) |
|  | S21 | 等目录里的文件拷完了再处理 | 1 | [S21-directory-snapshot](x11/S21-directory-snapshot.md) |
|  | S21 | 同一对象的事一件件按顺序做，不合并 | — | 没有，借 [spring 的例子页](../spring/x11/S21-ordered-delivery.md) |
|  | S21 | 重复触发合并成一次（事件位） | — | 没有，照规格卡 |
|  | S57 | 按时刻表反复触发 | — | 没有，借 [flowable 的例子页](../flowable/x11/S57-persisted-timer-claim.md) |
| [X12 钩子](x12/README.md) | S20 | 启动分阶段，每步通知一次，成败都要告诉 | 4 | [S20-startup-phases](x12/S20-startup-phases.md) |
|  | S20 | 发事件，订阅方失败就让发起方一起失败 | 8 | 写法一样，用 [spring 的例子页](../spring/x12/S20-application-event.md) |
|  | S20 | 发事件，各家各做各的，一个出错不连累别人 | 1 | 写法一样，用 [spring 的例子页](../spring/x12/S20-isolated-listeners.md) |
|  | S43 | 平台给默认、各方再改：默认能盖，各方撞了就报错 | 14 | [S43-defaults-first-user-last](x12/S43-defaults-first-user-last.md) |
|  | S43 | 往同一个对象上只加不覆盖 | 1 | 写法一样，用 [spring 的例子页](../spring/x12/S43-mutate-in-place.md) |
|  | **新写法** | 前一个改完交给下一个接着改（回调返回新值） | 2 | 写法一样，用 [spring 的例子页](../spring/x12/NEW-relay-rewrite.md) |
|  | **新写法** | 各家各出一份，框架收齐再合并使用 | 2 | 写法一样，用 [spring 的例子页](../spring/x12/NEW-collect-contributions.md) |
|  | S22 | 任一方说排除就出局 | 10 | 写法一样，用 [spring 的例子页](../spring/x12/S22-exclude-filter.md) |
|  | S22 | 任一方赞成就定，没人表态按缺省 | 2 | [S22-any-yes-or-default](x12/S22-any-yes-or-default.md) |
|  | S22 | 各部件报状态，取最差的当总状态 | 2 | [S22-worst-status-wins](x12/S22-worst-status-wins.md) |
|  | S22 | 全部检查问完，原因一次列全 | 1 | 写法一样，用 [spring 的例子页](../spring/x12/S22-collect-all.md) |
|  | S22 | 全部校验做完，原因收齐，对外只说无效 | 1 | 写法一样，用 [spring-security 的例子页](../spring-security/x12/S22-token-validators.md) |
|  | S22 | 几条规则合成：有赞成也有否决，或按任一、全部、都不组合 | 1 | 写法一样，用 [spring-security 的例子页](../spring-security/x12/S22-allow-deny-vote.md) |
|  | S22 | 进门可否决，放行过的倒序收尾 | — | 没有，借 [spring 的例子页](../spring/x12/S22-handler-interceptor.md) |
|  | S41 | 按清单给同一接口套几层，每层挑操作 | 5 | [S41-layers-from-list](x12/S41-layers-from-list.md) |
|  | S41 | 处理分开始、成功、失败、结束几个点叠回调 | 1 | [S41-callbacks-per-phase](x12/S41-callbacks-per-phase.md) |
|  | S41 | 一串过滤器，每层手里拿着下一步 | 2 | 写法一样，用 [spring 的例子页](../spring/x12/S41-web-filter-chain.md) |
|  | S41 | 写个同接口的类包住原实现 | 6 | 写法一样，用 [spring 的例子页](../spring/x12/S41-delegating-decorator.md) |
| [X13 限额与流控](x13/README.md) | **新写法** | 内存里只留 N 条：满了丢最旧的，或不再收新的 | 3 | [NEW-keep-latest-n](x13/NEW-keep-latest-n.md) |
|  | S48 | 很重的操作同一时刻只许一个 | 1 | [S48-one-at-a-time](x13/S48-one-at-a-time.md) |
|  | **新写法** | 不同取值的个数设上限 | 1 | [NEW-distinct-values-cap](x13/NEW-distinct-values-cap.md) |
|  | S49 | 单次操作设死上限，超了整次失败 | 1 | 写法一样，用 [spring 的例子页](../spring/x13/S49-hard-cap.md) |
|  | **新写法** | 内存放不下就转磁盘 | 1 | 写法一样，用 [spring 的例子页](../spring/x13/NEW-spill-to-disk.md) |
|  | S47 | 一段时间内最多几次 | — | 没有，借 [own 的例子页](../own/x13/S47-rate-limit.md) |
|  | S48 | 限同时在跑几个：短调用等一小会儿或当场拒 | — | 没有，借 [spring 的例子页](../spring/x13/S48-concurrency-throttle.md) |
|  | S48 | 限同时在跑几个：长任务受理后排队，稍后来取 | — | 没有，借 [spring 的例子页](../spring/x13/S48-concurrency-throttle.md) |
|  | S48 | 同一账号最多几个同时在线 | — | 没有，借 [spring-security 的例子页](../spring-security/x13/S48-concurrent-session-limit.md) |
|  | **新写法** | 用过即记的记录表限总条数和单个来源 | — | 没有，借 [spring-security 的例子页](../spring-security/x13/S26-replay-record-quota.md) |
|  | **新写法** | 下游要多少给多少，不要就停收 | — | 没有，借 [spring 的例子页](../spring/x13/NEW-demand-backpressure.md) |
|  | **新写法** | 对方收得慢：丢最旧的或断开 | — | 没有，借 [spring 的例子页](../spring/x13/NEW-drop-or-disconnect.md) |
|  | S51 | 按权重把请求分给几方 | — | 没有，照规格卡 |
|  | S25 | S25 约束聚合 | 1 | 没有，照规格卡 |
|  | S26 | S26 层级配额记账 | — | 没有，借 [spring-security 的例子页](../spring-security/x13/S26-replay-record-quota.md) |
|  | S27 | S27 双水位背压 | — | 没有，借 [flowable 的例子页](../flowable/x13/S27-fetch-by-remaining-capacity.md) |
| [X14 上下文契约](x14/README.md) | S31 | 分装配期和运行期，没准备好就取当场报错 | 2 | [S31-frozen-after-start](x14/S31-frozen-after-start.md) |
|  | S31 | 声明「必须在事务里 / 不许在事务里」 | — | 没有，借 [spring 的例子页](../spring/x14/S31-transaction-required.md) |
|  | S31 | 方法上写明要什么权限才能调 | — | 没有，借 [spring-security 的例子页](../spring-security/x14/S31-permission-annotation.md) |
|  | S31 | 进门绑好上下文，用时取不到就报错 | — | 没有，借 [spring 的例子页](../spring/x14/S31-bound-context.md) |
|  | S31 | 对象状态不对就拒绝调用 | — | 没有，借 [spring 的例子页](../spring/x14/S31-state-guard.md) |
|  | S31 | 用类型标出哪些插件能用在受限场合 | — | 没有，借 [spring 的例子页](../spring/x14/S31-sync-only-type.md) |
| [X15 恢复与对账](x15/README.md) | S33 | S33 意图日志与重放 | — | 没有，借 [own 的例子页](../own/x15/S33-bank-payout.md) |
|  | S34 | S34 待办标记与重做 | — | 没有，照规格卡 |
|  | S35 | S35 期望状态对账 | — | 没有，借 [spring 的例子页](../spring/x15/S35-scheduler-registration.md) |
|  | S53 | 每批提交时一起存位置，停了从上次提交处接着做 | — | 没有，借 [spring-batch 的例子页](../spring-batch/x15/S53-checkpoint-per-chunk.md) |
| [X16 期限与心跳](x16/README.md) | S36 | 隔一会儿问一次，直到好了或到期 | 3 | [S36-poll-until-deadline](x16/S36-poll-until-deadline.md) |
|  | S36 | 阻塞调用没有超时参数，看门狗到点关连接 | 1 | [S36-watchdog-for-blocking-call](x16/S36-watchdog-for-blocking-call.md) |
|  | S36 | 到点主动出面，完成和超时只认先到的 | — | 没有，借 [spring 的例子页](../spring/x16/S36-async-timeout.md) |
|  | S36 | 整件事一个总时限，每一步只用剩下的时间 | — | 没有，照规格卡 |
|  | S36 | 一批事情限时做完，到点不再等 | — | 没有，照规格卡 |
|  | S37 | 定时巡检，过期就收回 | — | 没有，借 [spring 的例子页](../spring/x16/S37-session-heartbeat.md) |
|  | S37 | 用到时查过期，顺带清扫 | — | 没有，借 [spring 的例子页](../spring/x16/S37-lazy-expiry.md) |
|  | S37 | 长连接两头互发心跳 | — | 没有，照规格卡 |
|  | S56 | 换代发号，落账时拒掉旧号 | — | 没有，借 [flowable 的例子页](../flowable/x16/S56-result-only-from-current-holder.md) |
| [X17 缓存与失效](x17/README.md) | S38 | 读的时候没有就查，改的时候作废 | — | 没有，借 [spring 的例子页](../spring/x17/S38-load-and-evict.md) |
|  | S38 | 同一个键只让一个去取，第一次用到才建 | 6 | 写法一样，用 [spring 的例子页](../spring/x17/S38-cache-get-loader.md) |
|  | S38 | 查不到也记着，条数有上限 | 2 | 写法一样，用 [spring 的例子页](../spring/x17/S38-view-cache.md) |
|  | S38 | 不会变的东西算一次记着 | 9 | 写法一样，用 [spring 的例子页](../spring/x17/S38-derived-table.md) |
|  | S39 | 换了新值，推给登记过的使用方 | 3 | [S39-push-new-value](x17/S39-push-new-value.md) |
|  | S39 | 改对象的方法里顺手清掉它算出的缓存 | 1 | 写法一样，用 [spring 的例子页](../spring/x17/S39-advice-changed.md) |
|  | S39 | 改一处，登记过的各方和下级都作废 | — | 没有，借 [spring 的例子页](../spring/x17/S39-cascade-reset.md) |
|  | S40 | 几秒内重复来，给上次的结果 | 1 | [S40-short-ttl-result](x17/S40-short-ttl-result.md) |
|  | S40 | 按名字命中后核对是不是原来那个对象 | 2 | [S40-same-source-check](x17/S40-same-source-check.md) |
|  | S40 | 隔一阵看一眼版本，变了才重做 | 2 | 写法一样，用 [spring 的例子页](../spring/x17/S40-message-reload.md) |
|  | S40 | 带来的编号本地没有，就去取一次 | 1 | 写法一样，用 [spring-security 的例子页](../spring-security/x17/S40-key-rotation-refetch.md) |
|  | S40 | 用坏了才丢掉重取，只再试一次 | — | 没有，借 [spring 的例子页](../spring/x17/S40-drop-on-failure.md) |
|  | S40 | 请求方带版本号来问，没变就不重发 | — | 没有，借 [spring 的例子页](../spring/x17/S40-conditional-request.md) |

<!-- /gen -->

## 可以改规格卡的地方

六条都已经改进 `shapes/`：前两条和 S15 那条在 2026-12-25，其余三条在 2026-12-27。

| 哪里 | 当时的建议 | 做了什么 |
|---|---|---|
| X12 | 「平台先设好，使用者后改」有一套固定写法，规格卡里没有 | 2026-12-25 加了 [S43 先缺省后定制](../../shapes/S43-defaults-then-customize.md)。这一批原来的 19 条 X12 新写法里 15 条归了它；前两批按同一标准重新对过源码，归了 18 条（Spring 20 条里的 14 条、Spring Security 5 条里的 4 条）。两个使用者改同一项时怎么算，写在卡的 R8 |
| X13 | 「同时只许几个」「满了就挤掉最旧的或直接停记」这类上限，三批都有，S25、S26、S27 都管不到。这一批有 7 条 | 2026-12-25 加了 [S48 并发名额](../../shapes/S48-concurrency-permits.md)、[S49 硬上限](../../shapes/S49-hard-cap.md)。这一批各 1 条归它们；「内存里只留 N 条」「不同取值个数上限」「转磁盘」仍是新写法 |
| S29 / S05 | 「改名表」该归哪张卡要写明。旧名翻新名的 4 条，3 条记在 S05 例外表，1 条记在 S29 翻译层；例子页放在 X04 | 2026-12-27 两张卡都写明了：改名表归 S29（规则 R11 的落地办法，硬规则 11），表本身的写法借 S05 的三条规则。记在 S05 的 3 条里 2 条改归 S29，1 条留在 S05（它多数行不是改名） |
| S15 两段式生命周期 | 13 条里 12 条是「部分」，多数只有一半：有的只管下线，有的只管「最后才开入口」。可以在卡片里写明两半能单独用 | 2026-12-25 S15 卡写明了两半可以单独用，各自要守哪几条 |
| S03 可切换策略 | 51 条都是「部分」，差的都是同一处：启动时挑定一次，运行中不再换。可以把「启动时挑定」单列一种 | 2026-12-27 S03 卡把「启动时挑定」单列成一档（规则 R14、硬规则 9 和 10），写明这一档守哪几条、哪几条不用。51 条没有重判，仍记部分：差的登记表、运行中切换写在各条的「差在哪」里 |
| 总则 | 「缺省从严，放宽要显式写」在对不上的机制里又出现了 5 次，和 Spring Security 那批一样，更像每张卡都该守的规矩 | 2026-12-27 写成了一页 [通用规矩](../../shapes/common-rules.md)，52 张规格卡的第 7 节都指到它 |

## 没找到的

第二遍对每个没有实例的变体专门又找了一遍。结论和最接近的位置：

<!-- gen:empty -->

- **S17 每租户实例（Per-tenant Instance）**（[X02 自注册与装配](x2/README.md)）：搜了 Tenant/tenant、unregister/deregister/unbind/onRemov/registerDestructionCallback、DisposableBean/关闭钩子，并看了按实例循环装配处。最像的是 MeterRegistryPostProcessor.java:101-156（每个登记器套上一批回调）配 MeterRegistryCloser.java:54-60（关闭时拆）：差模块自己登记的拆除回调、按实例隔离的模块状态、对已有实例的补调。没有找到。
- **S08 可逆步骤梯（Reversible Step Ladder）**（[X05 步骤链与撤销](x5/README.md)）：没有。搜了 rollback/undo/revert/compensate、倒序遍历、记下标的拦截链、catch 里清理再抛、before/after 成对钩子。最像的是 module/spring-boot-jetty/src/main/java/org/springframework/boot/jetty/JettyWebServer.java:151-176 和 servlet/context/ServletWebServerApplicationContext.java:130-146：失败后整体 stop/destroy。缺的是事先列好的步骤表、每步配对的撤销和记录走到第几步。Boot 的启停组件若按级回退，循环在 Spring Framework 的 DefaultLifecycleProcessor 里，不在本框架源码。
- **S10 三段式协商（Three-phase Negotiation）**（[X06 先验后提交](x6/README.md)）：搜了 commit/rollback/abort、prepare/veto/participant/tryAcquire 等，没有「逐个预占、全过才确认、拒绝则取消」。最像的是 HibernateDefaultDdlAutoProvider.java:44 向各迁移工具逐个问建表归谁管，只问不占、没有确认和取消；jOOQ 的 SpringTransactionProvider.java:44 只是把提交转给事务管理器。没有。
- **S33 意图日志与重放（Intent Log and Replay）**（[X15 恢复与对账](x15/README.md)）：搜了 journal、checkpoint、recover、outbox、incomplete、JobRepository 等，Boot 正文里没有先记意图、完成记一笔、重启按类型重放。最像的是 ArtemisEmbeddedConfigurationFactory.java:45 设日志目录，写与重放全在 Artemis 里。没有。
- **S34 待办标记与重做（Dirty Mark and Redo）**（[X15 恢复与对账](x15/README.md)）：搜了 pid、stale、orphan、deleteOnExit、dirty、backup、cleanCache 等，没有动手前落标记、下次启动扫剩下的标记统一重做。最像的是 Repackager.java:112 的 .original 留底，差在下次运行不据它恢复。没有。
- **S35 期望状态对账（Desired-State Reconcile）**（[X15 恢复与对账](x15/README.md)）：搜了 reconcile、desired、migrate、baseline、exists 判断等，Boot 自己没有读现状比期望只补差的同步函数。最像的是 DockerComposeLifecycleManager.java:115（整体判断一次）；Flyway 的比对在库里，只把 Z25-02 记进 also_add。没有新条目。
- **S13 乐观重试环（Optimistic Retry Loop）**（[X07 重试与升级](x7/README.md)）：搜了 compareAndSet、updateAndGet/computeIfPresent、@Version/OptimisticLock/Conflict、ConcurrentModification/revision/stamp/generation。没有找到。最像的是 BufferingApplicationStartup.java:103-110 的 CAS 自旋：有凭据比对和整段重做，差业务可填的循环体和重试上限。
- **S12 升级阶梯（Escalation Ladder）**（[X07 重试与升级](x7/README.md)）：搜了 retry/attempts、recover/reconnect、fallback、destroyForcibly/kill、FailureHandler/DeadLetter。没有找到。最像的是 RunProcess.java:106-156（先等子进程自己退出，再 destroy）和 Rabbit 的重试耗尽交给 MessageRecoverer（Z26-08，循环在 Spring AMQP）：前者差可登记的各级和终局动作，后者只有一级重试加一个收尾，且阶梯不在 Boot 里。
- **P02 statemachine 审批流状态机**（[X08 状态机](x8/README.md)）：搜了状态枚举、state/status 赋值与 switch、AtomicReference 状态、CAS 改状态、changeState/transition、StateMachine、started/closed/running 标志、already 类断言、待定中间态名、可用性事件。没有。最像的是 FileDescriptor.java:58（buildpack 的 socket 包），差声明出来的转移图、扩展点和非法走法的拒绝；本单元没有按 Spring 那批把它记成手写状态机，因为它实质是引用计数关闭。
- **P03 pipeliner 流式数据流图**（[X09 数据流图](x9/README.md)）：搜了 Processor/Subscriber、window/buffer、concatMap、Flux 链、chunk、batch、阻塞队列、水位和队列容量、拓扑和连线、pipeline/stage、流拷贝、Batch 与消息处理类型。没有：Boot 自己没有节点加连线、框架管缓冲和背压的引擎。最像的是 OpenTelemetryTracingAutoConfiguration.java:155，差可声明的连线，且队列与循环在库里。
- **S18 请求对象与完成回调（Request Object + Completion）**（[X11 异步与延后](x11/README.md)）：有，但没有漏记的新条目。搜了 CompletableFuture、Future/submit、CompletionHandler、Callback 接口、whenComplete、CountDownLatch、Mono 适配、shutdownComplete。最像的是优雅停机：web-server/GracefulShutdownCallback.java:22 与 WebServer.java:49，实现见 tomcat/GracefulShutdown.java:42-70（Jetty、Netty 同形），已记在 X10/S15（Z19-04 已带 also X11/S18）。按规格卡缺：请求对象、提交入口检查、引擎保证恰好一次的单一出口、同步外观；只能算部分。其余是同步阻塞等或单点适配。
- **S26 层级配额记账（Hierarchical Charge）**（[X13 限额与流控](x13/README.md)）：搜了 quota、budget、tryCharge、reserve、parent 计数器、信号量、原子计数：没有带父级的额度树，也没有记账和归还。最像的是 TomcatWebServerFactoryCustomizer.java:129-134 的连接数和等待队列几道上限，差在各管各的、只把数值交给 Tomcat，不逐层记账。结论：没有。
- **S27 双水位背压（Dual-watermark Backpressure）**（[X13 限额与流控](x13/README.md)）：搜了 watermark、pause、resume、suspend、setAutoRead、onBackpressure、FluxSink、BlockingQueue：没有高低两条线。最像的是 JettyThreadPool.java:47 的定长任务队列（单一容量、处置在 Jetty 里）和 HikariCheckpointRestoreLifecycle.java:107 的挂起连接池（停机动作，与积压无关）。结论：没有。
- **S37 心跳与租约（Heartbeat and Lease）**（[X16 期限与心跳](x16/README.md)）：搜了 heartbeat/lease/watchdog/keepalive、lastAccess/lastSeen 类时间戳、定时调度、过期判断、空闲超时、套接字读超时与 ping/pong。最像的是 livereload/Connection.java:99-122（读超时发 ping，无 pong 就结束连接，LiveReloadServer.java:286 摘除，READ_TIMEOUT 在 :46）：有长连接、框架定的阈值和统一处置；差可填的过期处置，也没有独立于该连接线程的周期检查者。已在 Z13-16 标了 also，不另立条。驱动和服务器的心跳、租约都是属性抄给库，循环不在 Boot。

<!-- /gen -->

没有实例不说明变体没用，要靠别的框架补证据。对不上任何构形的机制见 [out.md](out.md)。

## 可信到什么程度

每一步换人做，记录都在 [data/](data/)。

| 步骤 | 做了什么 | 结果 |
|---|---|---|
| 清点 | 28 个分区，3,233 个文件逐个入账：2,707 个读了全文，525 个只看了签名，1 个只看了说明 | 496 条机制 |
| 按构形复核 | 另一批人横着看整个框架，164 个搜索式补漏 | 补进 12 条，合并 42，换构形 29，删 12 |
| 第二遍逐条核对 | 第三批人每条回源码核对归类和说明 | 464 个判定：对 299，改说明 121，换归类 31，删 13 |
| 第二遍找漏 | 按构形在全框架搜 260 个搜索式；账本里记「没有机制」的文件抽 107 个换人重读全文 | 搜出 9 条候选，收了 6 条；重读的文件没有漏掉的机制 |
| 固定流程贴全 | 第四批人按环节给每张卡片逐步贴源码 | 421 张卡片，2,605 步；45 张有环节确实不存在，卡片上写了原因 |
| 例子页和选型行 | 作者写，另一人核对说明文字和骨架 | 见下 |
| 试写 | 只凭文档写 8 道业务题，两轮 | 见下 |

最后是 **467 条：贴合 110，部分 311，对不上 46**（2026-12-25 规格卡两次加变体、改归之后是贴合 107，部分 314，对不上 46；2026-12-27 再改归 5 条之后是贴合 106，部分 315，对不上 46）。

读的时候请记住这些限度：

- **源码都是静态阅读**，没有构建和运行。页面上标「推断」的，用之前要自己验证。
- **卡片里不评价框架自己的缺陷。** 有些行为和直觉不一样，卡片只写「自己写的时候该怎么做」。用 Spring Boot 本身时，每个开关都要写测试确认它真的生效。
- **骨架都用 Java 21 编译过，主路径和失败路径另写测试跑过。** 数据库、消息队列、负载均衡都是内存里的替身，没有接真的，没有起过多个实例。
- **找漏有限度。** 账本里「没有机制」的 399 个文件只抽了 107 个重读；另有 730 个文件记作某条机制的同类实现，没有逐个再读。成批的遗漏应该没有，零星的还会有。
- **第二遍改的 121 处说明没有再逐条复核。**
- **清点、复核、写页都由同一档模型完成**，会犯同类的错。
- **脚本保证的**是：文件都入了账、位置真实、源码块逐字一致、骨架能编译、每条规则在骨架里有标注。归类对不对、规则是不是真做到了，脚本保证不了。
- **「贴合」和「部分」有主观成分**，相差一两条不必当真。

### 例子页和选型行的核对

写页的人不核对自己写的页。核对的人要回源码找依据，要把骨架真跑起来，还要专门想「照抄会出什么事」。

| 轮次 | 页 | 查了多少条说法 | 改了多少条 | 骨架改了多少处 |
|---|---:|---:|---:|---:|
| 第一轮：全部例子页 | 46 | 827 | 89 | 114 |
| 第二轮：按第一轮试写意见改过或新写的页 | 22 | 339 | 32 | 44 |
| 第三轮：第二轮试写之后又改过的页，只看改动处 | 15 | 161 | 29 | 25 |

记录在 [data/check/](data/check/) 和 [own/data/check/](../own/data/check/)。第一轮里最重的几类错，都是骨架照抄会出事的，已经改掉：

- **悄悄换了一家。** 点名要的没装、装了一半、配置写错了格式，原来的骨架当没看见，接着挑下一家或用缺省的。现在一律启动失败，写清是哪一项。
- **秘密值漏进日志。** 用了 `record` 自动生成的 `toString`，口令、密钥跟着打出来；键名写错时把整行密钥当键名报出来。
- **到期了还在等。** 探测或关闭卡住时，说好的总期限不起作用，有的永远不返回。卡住的那一步现在都放到别的线程上限时等。
- **收尾盖住了结果。** 关连接抛错，把已经成功的扣款改成了「结果不明」。
- **只接了 `Exception`。** 缺类、版本冲突抛的是 `Error`，后面的步骤全不跑，也没有上报。
- **没有装配的地方。** 有几页的骨架没有一处把它建起来，规则里写的「启动时检查」没有地方发生。

### 试写

出 8 道业务题，每道换一个没参与过的人，只给他仓库入口，看他多久找到页、照着写出来的代码对不对。改完文档再换 8 个人做同样的题。题目在 [TRIAL_TASK.md](../TRIAL_TASK.md)（B1 到 B8），产出在 [data/audit/trial/](data/audit/trial/)。

| 题 | 第一轮：第几个文件到要用的页 | 第二轮 | 第二轮的代码 |
|---|---|---|---|
| B1 装了哪家短信用哪家 | 第 3、4 个，两页怎么拼要自己想 | 第 3 个 | 编译通过；17 项全过，厂商的包用桩类代替 |
| B2 发布时不断请求 | 第 3 个，消息消费者怎么停没有页可照，又翻了 4 个 | 第 3、4 个 | 编译通过；进程内 3 项、真起子进程 4 种停机场景全过，含等满 30 秒的一次 |
| B3 等依赖、预热、再接请求 | 第 3、4 个，单次探测限时借了别的页 | 第 3 个 | 编译通过；进程内 7 项全过，真起子进程 3 项符合预期（到期退出、两个时刻收停机信号） |
| B4 健康检查 | 第 3 个，三页说法互相打架 | 第 3 个 | 编译通过；只给一个底层线程跑，19 项全过，100 并发只查一次库 |
| B5 配置改名、一次报全 | 第 3、4 个，两页接不起来 | 第 3 个 | 编译通过；19 项全过 |
| B6 公共 HTTP 组件 | 第 3 个，查不出是谁定的 | 第 3 个 | 编译通过；测试全过，没测并发 |
| B7 费率表换新 | 前两个指错了，第 8 个才最贴题 | 第 3 个 | 编译通过；两实例并发发布 200 轮，每轮只成一个 |
| B8 等对账文件拷完 | 第 3 个，但那页不分「拷到一半」 | 第 3 个 | 编译通过；16 项全过，含强杀后重启 |

不算任务书本身，从 `archs/README.md` 数起。数据库、消息队列、负载均衡都是内存里的替身。

第一轮后补的：消息消费者停机、整张表换新、目录文件拷完再处理三页；健康检查以一页为主；能拼的几页都加了「一起用时」；直达表重排。第二轮又挑出这些，也已改掉：

- **虚拟线程会被卡死的调用占住。** Java 21 上，检查卡在 `synchronized` 里时，一两个核的机器上别的检查也跑不动。五页的骨架里，会卡住的外部调用都换成了平台守护线程。
- 目录那页先认领再查齐不齐，拷到一半停住的文件很快被判失败。改成先查齐再认领，另加了按清单整批处理。
- 配置那页见到别的组件的键就报错，新加的缺省值会让只写旧键的老配置起不来。
- 定制链那页，头名后面带个空格就能绕过锁定项；只给银行用的签名头也发给了别家。
- 费率表那页没法灌第一版；增减产品时新旧程序同跑会出错。
- 等依赖那页启动失败后没有退出进程，日志里也看不出预热为什么失败。
- 客户写了自己的类却忘了登记时，程序照用内置的，没有提示。
- 停机两页先打断再数剩余，被打断的请求会漏记成 0 个；「最多等 30 秒」没说算在哪一段上。
- 选型页里「配置换新」这一类跳转指错了构形，全部跳转重看一遍，改了 8 处。

**还没解决的**：

- 数据库、消息队列、负载均衡、网络盘都没接真的，也没起过多台机器。
- 日志里遮口令的规则是兜底，有几种写法遮不住，页面列出来了。自己的代码不要把口令放进异常。
- X08、X09、X15 和 X07 的升级阶梯、乐观重试，这个框架没有实例，指向前两批的页、自己写的例子或规格卡，这次没有重新试写。
- 8 道题都是常见需求，冷门需求好不好找没有试过。

## 重跑检查

```bash
git clone --depth 1 -b v4.2.1 https://github.com/spring-projects/spring-boot ../spring-boot-4.2.1
python3 -I tools/arch_build.py spring-boot           # 重新合成，生成路由表、选型页、变体页、卡片
python3 -I tools/arch_check.py spring-boot all       # 字段、位置、入账、链接
python3 -I tools/arch_audit.py check spring-boot     # 第二遍复核的产出
python3 -I tools/arch_flow.py check spring-boot      # 每张卡片的环节是否都交代了
python3 -I tools/arch_skel.py spring-boot            # 编译全部骨架、查规则落点，需要 JDK 21
python3 -I tools/excerpt_check.py --summary ../spring-boot-4.2.1 archs/spring-boot/x*/*-*.md archs/spring-boot/x*/cases/*.md
```
