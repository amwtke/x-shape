# Spring Security 7.2.1：证据和可信程度

[← 按需求找写法](README.md) · [方法](../METHOD.md)

源码固定在 [7.2.1](https://github.com/spring-projects/spring-security/tree/7.2.1)（`b21fb6d6`）。只看随框架发布的主代码：2,364 个源文件，每个都入了账。测试代码、样例程序、构建脚本、只有说明的 `package-info` 不在内，数目见 [zones.json](data/zones.json)。

## 各构形有多少实例

<!-- gen:matrix -->

| 构形 | 变体 | 贴合 | 部分 | 例子页 |
|---|---|---:|---:|---|
| [X01 插件](x1/README.md) | S01 接口表（Ops Table） | 21 | 11 | [password-encoder](x1/S01-password-encoder.md)、[session-store-contract](x1/S01-session-store-contract.md) |
|  | S02 注册与匹配表（Registry + Match Table） | 4 | 5 | [prefix-lookup](x1/S02-prefix-lookup.md) |
|  | S03 可切换策略（Switchable Policy） | — | 26 | [strictest-default](x1/S03-strictest-default.md) |
|  | S04 认领链（Claim Chain） | 6 | 8 | [login-provider-chain](x1/S04-login-provider-chain.md)、[matcher-dispatch](x1/S04-matcher-dispatch.md) |
| [X02 自注册与装配](x2/README.md) | S32 自注册（Self-Registration） | 8 | 4 | [safe-defaults-customizer](x2/S32-safe-defaults-customizer.md) |
|  | S14 依赖就绪与聚合装配（Deferred Readiness + Aggregate Assembly） | — | 2 | [lazy-placeholder](x2/S14-lazy-placeholder.md) |
|  | S17 每租户实例（Per-tenant Instance） | — | — |  |
| [X03 表驱动](x3/README.md) | S24 操作定义表（Operation Definition Table） | — | — |  |
|  | S28 声明式字段表（Declarative Field Table） | — | 2 |  |
|  | S23 规则表（Rule Table） | 1 | 3 | [access-rule-table](x3/S23-access-rule-table.md)、[per-record-grant](x3/S23-per-record-grant.md) |
|  | S05 例外表（Quirk Table） | — | 2 | [type-allowlist](x3/S05-type-allowlist.md) |
|  | S50 分层取值（Layered Settings） | — | — |  |
|  | S52 对接方参数表（Peer Parameter Table） | 3 | 1 | [counterparty-table](x3/S52-counterparty-table.md) |
|  | S30 单一事实源（Single Source of Truth） | — | 1 |  |
|  | 规格卡以外的新写法 | 2 | — | [required-checklist](x3/NEW-required-checklist.md)、[role-hierarchy](x3/NEW-role-hierarchy.md) |
| [X04 对接](x4/README.md) | S07 中立中间表示（Neutral Intermediate Representation） | 6 | 3 | [credential-to-one-form](x4/S07-credential-to-one-form.md) |
|  | S06 能力协商与回退（Capability Negotiation + Fallback） | — | 1 |  |
|  | S29 可扩展接口契约（Extensible Interface Contract） | — | 2 | [open-settings-map](x4/S29-open-settings-map.md) |
| [X05 步骤链与撤销](x5/README.md) | P01 MyLuncher 顺序步骤链 | — | 44 | [login-flow](x5/P01-login-flow.md)、[token-verify-flow](x5/P01-token-verify-flow.md)、[two-phase-assembly](x5/P01-two-phase-assembly.md) |
|  | S08 可逆步骤梯（Reversible Step Ladder） | — | 1 |  |
|  | S09 作用域资源（Scope-bound Resource） | — | 5 | [bind-identity-per-request](x5/S09-bind-identity-per-request.md) |
| [X06 先验后提交](x6/README.md) | S11 校验后原子提交（Validate-then-Commit） | — | 2 | [reissue-then-swap](x6/S11-reissue-then-swap.md) |
|  | S10 三段式协商（Three-phase Negotiation） | — | — |  |
| [X07 重试与升级](x7/README.md) | S13 乐观重试环（Optimistic Retry Loop） | — | — |  |
|  | S44 退避重试（Backoff Retry） | — | — |  |
|  | S12 升级阶梯（Escalation Ladder） | — | — |  |
|  | S45 熔断与回退（Circuit Breaker） | — | — |  |
|  | S46 死信转存（Dead Letter） | — | — |  |
| [X08 状态机](x8/README.md) | P02 statemachine 审批流状态机 | — | 2 |  |
|  | S42 一次性凭据（One-Time Credential） | 3 | 5 | [claim-and-replay-revoke](x8/S42-claim-and-replay-revoke.md)、[one-time-token](x8/S42-one-time-token.md)、[rotate-and-detect-theft](x8/S42-rotate-and-detect-theft.md)、[seen-once-registry](x8/S42-seen-once-registry.md) |
|  | S54 幂等受理（Idempotent Receipt） | — | — |  |
| [X09 数据流图](x9/README.md) | P03 pipeliner 流式数据流图 | — | — |  |
| [X10 发布与下线](x10/README.md) | S15 两段式生命周期（Two-phase Lifecycle） | — | — |  |
|  | S16 关闸排空（Gate and Drain） | — | — |  |
|  | S55 协作式停止（Cooperative Stop） | — | — |  |
| [X11 异步与延后](x11/README.md) | S18 请求对象与完成回调（Request Object + Completion） | — | — |  |
|  | S19 边界兑现（Settle at the Boundary） | 1 | 2 | [return-to-original-request](x11/S19-return-to-original-request.md) |
|  | S21 事件位与单消费者（Event Bits + Single Consumer） | — | — |  |
|  | S57 按时刻表触发（Schedule Trigger） | — | — |  |
| [X12 钩子](x12/README.md) | S20 事件通知链（Notifier Chain） | 8 | 4 | [audit-security-events](x12/S20-audit-security-events.md) |
|  | S22 钩子点与裁决栈（Hook Points and Verdict Stack） | 10 | 8 | [allow-deny-vote](x12/S22-allow-deny-vote.md)、[token-validators](x12/S22-token-validators.md) |
|  | S41 同接口套层（Same-Interface Wrapper Stack） | 7 | 13 | [security-filter-chain](x12/S41-security-filter-chain.md)、[task-identity](x12/S41-task-identity.md) |
|  | S43 先缺省后定制（Defaults Then Customizers） | 1 | 3 |  |
|  | 规格卡以外的新写法 | 1 | — |  |
| [X13 限额与流控](x13/README.md) | S26 层级配额记账（Hierarchical Charge） | — | 1 | [replay-record-quota](x13/S26-replay-record-quota.md) |
|  | S27 双水位背压（Dual-watermark Backpressure） | — | — |  |
|  | S47 按键限速（Rate Limit） | — | — |  |
|  | S48 并发名额（Concurrency Permits） | — | 2 | [concurrent-session-limit](x13/S48-concurrent-session-limit.md) |
|  | S49 硬上限（Hard Cap） | — | — |  |
|  | S51 按权重分配（Weighted Share） | — | — |  |
|  | S25 约束聚合（Constraint Aggregation） | — | — |  |
|  | 规格卡以外的新写法 | — | 1 |  |
| [X14 上下文契约](x14/README.md) | S31 上下文契约（Context Contract） | 2 | 5 | [permission-annotation](x14/S31-permission-annotation.md) |
| [X15 恢复与对账](x15/README.md) | S33 意图日志与重放（Intent Log and Replay） | — | — |  |
|  | S34 待办标记与重做（Dirty Mark and Redo） | — | — |  |
|  | S35 期望状态对账（Desired-State Reconcile） | — | — |  |
|  | S53 进度位点续做（Progress Cursor Resume） | — | — |  |
| [X16 期限与心跳](x16/README.md) | S36 请求期限与超时处置（Request Deadline and Timeout Handler） | — | 1 |  |
|  | S37 心跳与租约（Heartbeat and Lease） | — | — |  |
|  | S56 代次隔离（Generation Fencing） | — | — |  |
| [X17 缓存与失效](x17/README.md) | S38 未命中填充（Fill on Miss） | 3 | 9 | [request-lazy](x17/S38-request-lazy.md) |
|  | S39 改时通知失效（Invalidate on Change） | — | 3 | [permission-change-evict](x17/S39-permission-change-evict.md) |
|  | S40 用时校验（Validate on Use） | — | 7 | [key-rotation-refetch](x17/S40-key-rotation-refetch.md) |
| **合计** | | **87** | **189** | |

另有 [23 处对不上任何构形](out.md)。

<!-- /gen -->

「贴合」：固定流程、扩展点、检查三样都对得上。「部分」：缺一样，或者写法不同。数的是机制，不是代码量；一条机制只在主归属里数一次。

## 看出来的事

**还是「可插拔」和「钩子」最多，但多了一条硬规矩：没有结论就拒绝。** X01 和 X12 占了贴合实例的三分之二。和 Spring Framework 不同的是，这里挨个问一圈没人认、没有规则匹配、清单是空的，大多按拒绝处理。业务代码写登录和权限时要照这个来。

**「凭据只认一次」是上一批没有的写法。** 一次性令牌、授权码、断言编号、记住我的令牌，一共 8 条，固定流程都是「发出并记下 → 取走或标记已用 → 第二次来拒绝 → 过期怎么算」。当时现有变体里没有合适的，先记成 X08 下的新写法；2026-12-25 规格卡加了 [S42 一次性凭据](../../shapes/S42-one-time-credential.md)，这 8 条改归它（3 条贴合、5 条部分）。框架里几处的写法不同，[例子页](x8/README.md) 的骨架一律写成一步取走，照骨架写。

**X07、X09、X10、X15 一条实例都没有。** 重试、批处理、优雅停机、宕机恢复，这个框架都不管，留给外面。业务里短信通道超时、批量同步账号、注销通知发一半宕机，都要自己补，选型页里借了别处的页。

**同一件事常有命令式和响应式两套代码，细节不总一样。** 例如没有身份时，一套抛异常，另一套当匿名用户接着判。从一套换到另一套时要重新测，不能只看名字一样。

**框架里没有「一段时间内最多几次」。** 发短信、试口令都要限频，两批源码里都没找到，补了一页[自己写的](../own/x13/S47-rate-limit.md)。后来在 Spring Cloud Gateway 里找到了实例，2026-12-25 规格卡加了 [S47 按键限速](../../shapes/S47-rate-limit.md)，这一页归在它名下。

**2026-12-25 规格卡又加了 8 个变体（S44 到 S51），这一批受影响的只有 2 条。** 「同一账号最多几个会话同时在线」的两条（命令式和响应式各一）改归 [S48 并发名额](../../shapes/S48-concurrency-permits.md)，都是部分：框架里查数和登记是两步，规格卡要求一步。改归前每条都回源码按新卡重新对过，再由另一人独立核对。

**2026-12-27 规格卡在 X03 下加了 [S52 对接方参数表](../../shapes/S52-peer-parameter-table.md)，这一批有 4 条归它。** 3 条原来记在 X03 的新写法里：第三方登录的客户端登记、SAML 依赖方登记、常用提供方的预置行加逐项覆盖。1 条是从「对不上」认领回来的：授权服务器的客户端登记（一个客户端应用一行，成行前整行校验，按 client_id 取行，取不到就拒绝）。3 条贴合、1 条部分：第三方登录那一条的整行必填校验只覆盖两种授权类型。[例子页](x3/S52-counterparty-table.md) 跟着改了名，页尾改成对照规格卡。同一天 [S22](../../shapes/S22-hook-verdict-stack.md) 补了「全都没意见时按什么算」，[S03](../../shapes/S03-switchable-policy.md) 把「启动时挑定」单列成一档：这一批归 S22 的 18 条、归 S03 的 26 条没有重判，只把这两个变体下 3 页例子页的页尾对着改后的卡重写了。

## 细分成了哪些写法

每个构形按「照它写出来的代码结构不一样」分成几种写法，一共 138 种，其中 12 种是规格卡以外的新写法。84 种在这个框架里有实例；没有实例的指向 Spring Framework 那一批的例子页或规格卡。

<!-- gen:split -->

| 构形 | 变体 | 写法 | 实例 | 例子页 |
|---|---|---|---:|---|
| [X01 插件](x1/README.md) | S01 | 存哪里可以换：一组存取操作配一套约定 | 12 | [S01-session-store-contract](x1/S01-session-store-contract.md) |
|  | S01 | 抽象基类守住安全流程，子类只填算法 | 1 | [S01-password-encoder](x1/S01-password-encoder.md) |
|  | S01 | 接口里必做的抽象、可选的给默认实现 | 8 | 写法一样，用 [spring 的例子页](../spring/x1/S01-sql-parameter-source.md) |
|  | S01 | 可选能力另开子接口，探到了才用 | 1 | 写法一样，用 [spring 的例子页](../spring/x4/S06-optional-capability-interface.md) |
|  | S01 | 只有一步可换，传一个单方法接口 | 10 | 写法一样，用 [spring 的例子页](../spring/x1/S01-single-method-callback.md) |
|  | S03 | 启动时定一个，有默认，可整个换掉 | 16 | 写法一样，用 [spring 的例子页](../spring/x1/S03-default-slot.md) |
|  | S03 | 装配时挑一个，没配取最严的，挑不出就起不来 | 9 | [S03-strictest-default](x1/S03-strictest-default.md) |
|  | S03 | 没指定就按装了哪个依赖来挑 | 1 | 写法一样，用 [spring 的例子页](../spring/x1/S03-classpath-detect.md) |
|  | S03 | 全局缺省，每个使用点可另点一个 | — | 没有，借 [spring 的例子页](../spring/x1/S03-key-generator.md) |
|  | S03 | 运行中按名字切换，出错退回默认 | — | 没有，照规格卡 |
|  | S02 | 数据里带着「用哪套算法」的标记，按标记查表 | 1 | [S02-prefix-lookup](x1/S02-prefix-lookup.md) |
|  | S02 | 按编号精确查表，不认识就拒绝 | 5 | 写法一样，用 [spring 的例子页](../spring/x1/S02-sub-protocol-handler.md) |
|  | S02 | 按出错类型挑回应，能对上多条时取最具体的 | 2 | 写法一样，用 [spring 的例子页](../spring/x1/S02-handler-method-mapping.md) |
|  | S02 | 内置一套检查项，使用方换掉或增删几项 | 1 | 写法一样，用 [spring 的例子页](../spring/x1/S02-overridable-defaults.md) |
|  | S04 | 多种登录方式挨个认 | 4 | [S04-login-provider-chain](x1/S04-login-provider-chain.md) |
|  | S04 | 按请求特征挑一个处理者 | 3 | [S04-matcher-dispatch](x1/S04-matcher-dispatch.md) |
|  | S04 | 挨个直接试，认不了就换下一个 | 5 | 写法一样，用 [spring 的例子页](../spring/x1/S04-protocol-resolver.md) |
|  | S04 | 先问谁能接，再让他做 | 2 | 写法一样，用 [spring 的例子页](../spring/x1/S04-argument-resolver-composite.md) |
| [X02 自注册与装配](x2/README.md) | S32 | 框架给从严缺省，使用方传回调只改要改的 | 3 | [S32-safe-defaults-customizer](x2/S32-safe-defaults-customizer.md) |
|  | S32 | 按类型收成品部件，缺的补内置 | 6 | 写法一样，用 [spring 的例子页](../spring/x2/S32-collect-by-type.md) |
|  | S32 | 同一个登记器递给各模块挨个填 | 2 | 写法一样，用 [spring 的例子页](../spring/x2/S32-config-callbacks.md) |
|  | S32 | 每个依赖包带一份清单 | 1 | 写法一样，用 [spring 的例子页](../spring/x2/S32-spring-factories.md) |
|  | S14 | 依赖还没好，先交一个占位，第一次用到才取真身 | 2 | [S14-lazy-placeholder](x2/S14-lazy-placeholder.md) |
|  | S17 | S17 每个连接或租户各一份实例 | — | 没有，借 [spring 的例子页](../spring/x2/S17-per-connection-handler.md) |
| [X03 表驱动](x3/README.md) | S23 | 按地址或操作查权限表，从上往下首条生效 | 3 | [S23-access-rule-table](x3/S23-access-rule-table.md) |
|  | S23 | 单条数据单独授权，没写就跟上级 | 1 | [S23-per-record-grant](x3/S23-per-record-grant.md) |
|  | S23 | S23 决策表：条件加动作，可整表校验替换 | — | 没有，照规格卡 |
|  | S52 | 一个对接方一行连接参数 | 4 | [S52-counterparty-table](x3/S52-counterparty-table.md) |
|  | **新写法** | 角色上下级：上级自动带下级权限 | 1 | [NEW-role-hierarchy](x3/NEW-role-hierarchy.md) |
|  | **新写法** | 要求清单：条件全部满足，缺项一次列全 | 1 | [NEW-required-checklist](x3/NEW-required-checklist.md) |
|  | S05 | 点名的账号追加要求 | 1 | [NEW-required-checklist](x3/NEW-required-checklist.md) |
|  | S05 | 类型白名单：没登记的一律不还原 | 1 | [S05-type-allowlist](x3/S05-type-allowlist.md) |
|  | S50 | S50 分层取值：同一项设置几层都能给，按固定次序定听谁的 | — | 没有，借 [spring-cloud 的例子页](../spring-cloud/x3/S50-layered-override.md) |
|  | S28 | S28 声明字段表：字段名对应类型和校验 | 2 | 写法一样，用 [spring 的例子页](../spring/x3/S28-named-value.md) |
|  | S24 | S24 对外操作总表（带权限、幂等、审计） | — | 没有，照规格卡 |
|  | S30 | S30 清单只写一次，名单和查表都从它生成 | 1 | 写法一样，用 [spring 的例子页](../spring/x3/S30-instrumented-method.md) |
| [X04 对接](x4/README.md) | S07 | 各种登录凭据先翻成一种对象 | 1 | [S07-credential-to-one-form](x4/S07-credential-to-one-form.md) |
|  | S07 | 外部报文和记录翻成自家对象 | 8 | 写法一样，用 [spring 的例子页](../spring/x4/S07-provider-adapter.md) |
|  | S07 | 各家的报错翻成自家一套 | — | 没有，借 [spring 的例子页](../spring/x4/S07-exception-translator.md) |
|  | S06 | 有能力走专门的路，没有走通用路 | 1 | 写法一样，用 [spring 的例子页](../spring/x4/S06-optional-capability-interface.md) |
|  | S06 | 两边各报清单，求交挑一个 | — | 没有，借 [spring 的例子页](../spring/x4/S06-media-type-negotiation.md) |
|  | S29 | 开放的名值设置，缺项补从严值 | 2 | [S29-open-settings-map](x4/S29-open-settings-map.md) |
| [X05 步骤链与撤销](x5/README.md) | P01 | 一次登录的固定步骤，各种登录方式只换几步 | 16 | [P01-login-flow](x5/P01-login-flow.md) |
|  | P01 | 带令牌或签名的请求，逐步验到底 | 9 | [P01-token-verify-flow](x5/P01-token-verify-flow.md) |
|  | P01 | 步骤写死在父类，子类覆盖几步 | 8 | 写法一样，用 [spring 的例子页](../spring/x5/P01-fixed-steps-with-overrides.md) |
|  | P01 | 步骤写死，每步交给可换的对象 | 7 | 写法一样，用 [spring 的例子页](../spring/x5/P01-fixed-steps-with-callback.md) |
|  | P01 | 好几个模块拼装：先全部准备，再全部落地 | 2 | [P01-two-phase-assembly](x5/P01-two-phase-assembly.md) |
|  | P01 | 步骤登记成清单逐个跑 | — | 没有，借 [spring 的例子页](../spring/x5/P01-listed-steps.md) |
|  | P01 | 就这几步，一个方法顺序写下来 | 2 | 写法一样，用 [spring 的例子页](../spring/x5/P01-plain-sequence.md) |
|  | S08 | S08 可逆步骤梯 | 1 | 写法一样，用 [spring 的例子页](../spring/x5/S08-lifecycle-rollback-on-failure.md) |
|  | S09 | 请求进来绑当前用户，出去必清 | 3 | [S09-bind-identity-per-request](x5/S09-bind-identity-per-request.md) |
|  | S09 | 临时换身份做一件事，做完换回来 | 1 | [S09-bind-identity-per-request](x5/S09-bind-identity-per-request.md) |
|  | S09 | 借来用一下，当场就还 | — | 没有，借 [spring 的例子页](../spring/x5/S09-template-borrow-return.md) |
|  | S09 | 常驻组件建好就登记，停机按依赖倒序关 | 1 | 写法一样，用 [spring 的例子页](../spring/x5/S09-destroy-in-dependency-order.md) |
| [X06 先验后提交](x6/README.md) | S11 | 重新签发一批凭证，全部备齐验过才换上 | 2 | [S11-reissue-then-swap](x6/S11-reissue-then-swap.md) |
|  | S11 | 一批改动整体校验后一次生效 | — | 没有，借 [spring 的例子页](../spring/x6/S11-stage-then-commit.md) |
|  | S10 | S10 三段式协商 | — | 没有，照规格卡 |
| [X07 重试与升级](x7/README.md) | S44 | 有人等结果的退避重试 | — | 没有，借 [spring 的例子页](../spring/x7/S44-retry-with-backoff.md) |
|  | S44 | 没人等结果的断线重连 | — | 没有，借 [spring 的例子页](../spring/x7/S44-reconnect-loop.md) |
|  | S45 | 熔断加回退：连着出错就先不调，给备用结果 | — | 没有，借 [spring-cloud 的例子页](../spring-cloud/x7/S45-circuit-breaker-fallback.md) |
|  | S46 | 重试用完转死信，存成了才算处理掉 | — | 没有，借 [spring-cloud 的例子页](../spring-cloud/x7/S46-dead-letter.md) |
|  | S12 | S12 升级阶梯 | — | 没有，借 [spring 的例子页](../spring/x7/S12-transport-fallback.md) |
|  | S13 | S13 乐观重试环 | — | 没有，借 [flowable 的例子页](../flowable/x7/S13-retry-on-version-conflict.md) |
| [X08 状态机](x8/README.md) | S42 | 发出去的链接、验证码只认一次 | 5 | [S42-one-time-token](x8/S42-one-time-token.md) |
|  | S42 | 认领后办事，重复提交就追回已发的 | 1 | [S42-claim-and-replay-revoke](x8/S42-claim-and-replay-revoke.md) |
|  | S42 | 每次用都换新值，旧值再现就整条作废 | 1 | [S42-rotate-and-detect-theft](x8/S42-rotate-and-detect-theft.md) |
|  | S42 | 对方带来的请求编号，见过就拒 | 1 | [S42-seen-once-registry](x8/S42-seen-once-registry.md) |
|  | S54 | 对方的通知会重发，只处理一次并回成功 | — | 没有，借 [own 的例子页](../own/x8/S54-callback-inbox.md) |
|  | P02 | 照图声明转移表的状态机 | — | 没有，照规格卡 |
|  | P02 | 一个状态字段，比较旧值再推进 | 2 | 写法一样，用 [spring 的例子页](../spring/x8/P02-cas-advance.md) |
|  | P02 | 每个状态只写它允许的动作 | — | 没有，借 [spring 的例子页](../spring/x8/P02-state-methods.md) |
| [X09 数据流图](x9/README.md) | P03 | P03 流式数据流图 | — | 没有，借 [pipeliner 的例子页](../pipeliner/x9/P03-batch-graph.md) |
| [X10 发布与下线](x10/README.md) | S15 | 建好了才露面，建失败整体撤掉 | — | 没有，借 [spring 的例子页](../spring/x10/S15-build-then-publish.md) |
|  | S15 | 密钥轮换：新旧并存，先停签发再删 | — | 没有，照规格卡 |
|  | S15 | 停的时候先不收新的，等在途做完再释放 | — | 没有，借 [spring 的例子页](../spring/x10/S15-executor-lifecycle.md) |
|  | S15 | 填好就冻结，之后谁也不能改 | — | 没有，借 [spring 的例子页](../spring/x10/S15-build-then-publish.md) |
|  | S16 | 暂停进新的，等在跑的做完，改完接着开 | — | 没有，借 [spring 的例子页](../spring/x10/S16-pause-and-drain.md) |
|  | S16 | 用读写锁改运行中的查找表 | — | 没有，借 [spring 的例子页](../spring/x10/S16-pause-and-drain.md) |
|  | **新写法** | 没人用就先停下，再用时恢复 | — | 没有，借 [spring 的例子页](../spring/x10/S16-pause-and-drain.md) |
|  | S55 | 叫停正在做的长事，干活的自己在安全点看记号 | — | 没有，借 [spring-batch 的例子页](../spring-batch/x10/S55-cooperative-stop.md) |
| [X11 异步与延后](x11/README.md) | S18 | 结果由别处晚点送来，多路只认第一个 | — | 没有，借 [spring 的例子页](../spring/x11/S18-deferred-result.md) |
|  | S18 | 发出去原地限时等回音 | — | 没有，借 [spring 的例子页](../spring/x11/S18-send-and-wait.md) |
|  | S18 | 处理方法返回「将来的值」，完成后接着处理 | — | 没有，借 [spring 的例子页](../spring/x11/S18-async-return-value.md) |
|  | S19 | 记一笔给同一用户的下一个请求（登录后回原页、踢下线下次访问生效） | 2 | [S19-return-to-original-request](x11/S19-return-to-original-request.md) |
|  | S19 | 响应发出去之前统一补做几件事 | 1 | 写法一样，用 [spring 的例子页](../spring/x11/S19-before-commit-actions.md) |
|  | S19 | 事务提交后再发消息（丢了能补回） | — | 没有，借 [spring 的例子页](../spring/x11/S19-transactional-event-listener.md) |
|  | S19 | 消息一条都不许丢（发件箱） | — | 没有，借 [spring 的例子页](../spring/x11/S19-transactional-event-listener.md) |
|  | S19 | 一路记账，收尾时归并处理一次 | — | 没有，借 [spring 的例子页](../spring/x11/S19-collect-then-process.md) |
|  | S19 | 处理方还没准备好，先存着，就绪后补做 | — | 没有，借 [spring 的例子页](../spring/x11/S19-buffer-until-ready.md) |
|  | S21 | 同一对象的事一件件按顺序做，不合并 | — | 没有，借 [spring 的例子页](../spring/x11/S21-ordered-delivery.md) |
|  | S21 | 重复触发合并成一次（事件位） | — | 没有，照规格卡 |
|  | S57 | 按时刻表反复触发 | — | 没有，借 [flowable 的例子页](../flowable/x11/S57-persisted-timer-claim.md) |
| [X12 钩子](x12/README.md) | S20 | 记安全事件，记不成不影响登录和放行结果 | 8 | [S20-audit-security-events](x12/S20-audit-security-events.md) |
|  | S20 | 登出时挨个清理，一步失败后面照做 | 3 | [S20-audit-security-events](x12/S20-audit-security-events.md) |
|  | S20 | 发事件，订阅方失败就让发起方一起失败 | 1 | 写法一样，用 [spring 的例子页](../spring/x12/S20-application-event.md) |
|  | S43 | 让各模块往同一个对象上加配置（回调不返回值） | 4 | 写法一样，用 [spring 的例子页](../spring/x12/S43-mutate-in-place.md) |
|  | **新写法** | 前一个改完交给下一个接着改（回调返回新值） | 1 | 写法一样，用 [spring 的例子页](../spring/x12/NEW-relay-rewrite.md) |
|  | **新写法** | 各家各出一份，框架收齐再合并使用 | — | 没有，借 [spring 的例子页](../spring/x12/NEW-collect-contributions.md) |
|  | S22 | 几条权限规则合成一个放行或拒绝 | 9 | [S22-allow-deny-vote](x12/S22-allow-deny-vote.md) |
|  | S22 | 全部校验做完，原因收齐，对外只说无效 | 4 | [S22-token-validators](x12/S22-token-validators.md) |
|  | S22 | 任一检查说不就停 | 5 | 写法一样，用 [spring 的例子页](../spring/x12/S22-exclude-filter.md) |
|  | S22 | 全部检查问完，原因一次列给用户 | — | 没有，借 [spring 的例子页](../spring/x12/S22-collect-all.md) |
|  | S22 | 进门可否决，放行过的倒序收尾 | — | 没有，借 [spring 的例子页](../spring/x12/S22-handler-interceptor.md) |
|  | S41 | 请求依次过几层安全处理 | 10 | [S41-security-filter-chain](x12/S41-security-filter-chain.md) |
|  | S41 | 写个同接口的类包住原实现 | 7 | 写法一样，用 [spring 的例子页](../spring/x12/S41-delegating-decorator.md) |
|  | S41 | 异步任务带上提交人身份 | 2 | [S41-task-identity](x12/S41-task-identity.md) |
|  | S41 | 给出站调用套一层（挂访问令牌） | 1 | 写法一样，用 [spring 的例子页](../spring/x12/S41-exchange-filter.md) |
| [X13 限额与流控](x13/README.md) | S47 | 一段时间内最多几次 | — | 没有，借 [own 的例子页](../own/x13/S47-rate-limit.md) |
|  | S48 | 同一账号最多几个同时在线 | 2 | [S48-concurrent-session-limit](x13/S48-concurrent-session-limit.md) |
|  | **新写法** | 用过即记的记录表限总条数 | 1 | [S26-replay-record-quota](x13/S26-replay-record-quota.md) |
|  | S49 | 单次操作设死上限，超了整次失败 | — | 没有，借 [spring 的例子页](../spring/x13/S49-hard-cap.md) |
|  | S51 | 按权重把请求分给几方 | — | 没有，照规格卡 |
|  | S26 | S26 层级配额记账：总量和每个来源各有上限 | 1 | [S26-replay-record-quota](x13/S26-replay-record-quota.md) |
|  | S27 | S27 双水位背压 | — | 没有，借 [flowable 的例子页](../flowable/x13/S27-fetch-by-remaining-capacity.md) |
|  | S25 | S25 约束聚合 | — | 没有，照规格卡 |
| [X14 上下文契约](x14/README.md) | S31 | 方法上写明要什么权限才能调 | 2 | [S31-permission-annotation](x14/S31-permission-annotation.md) |
|  | S31 | 用时断言前面的环节已经做完 | 2 | 写法一样，用 [spring 的例子页](../spring/x14/S31-bound-context.md) |
|  | S31 | 只能做一次、开用后不许再改 | 2 | 写法一样，用 [spring 的例子页](../spring/x14/S31-state-guard.md) |
|  | S31 | 让编译器拦写错位置的调用 | 1 | 写法一样，用 [spring 的例子页](../spring/x14/S31-sync-only-type.md) |
| [X15 恢复与对账](x15/README.md) | S33 | S33 意图日志与重放 | — | 没有，借 [own 的例子页](../own/x15/S33-bank-payout.md) |
|  | S34 | S34 待办标记与重做 | — | 没有，照规格卡 |
|  | S35 | S35 期望状态对账 | — | 没有，借 [spring 的例子页](../spring/x15/S35-scheduler-registration.md) |
|  | S53 | S53 进度位点续做 | — | 没有，借 [spring-batch 的例子页](../spring-batch/x15/S53-checkpoint-per-chunk.md) |
| [X16 期限与心跳](x16/README.md) | S36 | 过期记录定时清扫（能不能用在使用时判） | 1 | 写法一样，用 [spring 的例子页](../spring/x16/S37-lazy-expiry.md) |
|  | S36 | 到点主动出面，完成和超时只认先到的 | — | 没有，借 [spring 的例子页](../spring/x16/S36-async-timeout.md) |
|  | S36 | 整件事一个总时限，每一步只用剩下的时间 | — | 没有，照规格卡 |
|  | S36 | 一批事情限时做完，到点不再等 | — | 没有，照规格卡 |
|  | S37 | 用到时查过期，顺带清扫 | — | 没有，借 [spring 的例子页](../spring/x16/S37-lazy-expiry.md) |
|  | S37 | 定时巡检，过期就收回 | — | 没有，借 [spring 的例子页](../spring/x16/S37-session-heartbeat.md) |
|  | S37 | 长连接两头互发心跳 | — | 没有，照规格卡 |
|  | S56 | 换负责人就发新号，落账处拒旧号 | — | 没有，借 [flowable 的例子页](../flowable/x16/S56-result-only-from-current-holder.md) |
| [X17 缓存与失效](x17/README.md) | S38 | 读的时候没有就查，改的时候作废 | 3 | 写法一样，用 [spring 的例子页](../spring/x17/S38-load-and-evict.md) |
|  | S38 | 同一个键只让一个请求去取，第一次用到才建 | 3 | 写法一样，用 [spring 的例子页](../spring/x17/S38-cache-get-loader.md) |
|  | S38 | 本次请求用到才取，取一次记住 | 2 | [S38-request-lazy](x17/S38-request-lazy.md) |
|  | S38 | 按方法、类缓存解析结果 | 3 | 写法一样，用 [spring 的例子页](../spring/x17/S38-derived-table.md) |
|  | S38 | 键是外面传来的，条数要有上限 | 1 | 写法一样，用 [spring 的例子页](../spring/x17/S38-view-cache.md) |
|  | S39 | 改权限、角色、口令后清缓存，连下级一起 | 2 | [S39-permission-change-evict](x17/S39-permission-change-evict.md) |
|  | S39 | 给已登录的会话打作废标记 | 1 | [S39-permission-change-evict](x17/S39-permission-change-evict.md) |
|  | S39 | 改对象的方法里顺手清掉它算出的结果 | — | 没有，借 [spring 的例子页](../spring/x17/S39-advice-changed.md) |
|  | S39 | 改一处，登记过的各方和下级都作废 | — | 没有，借 [spring 的例子页](../spring/x17/S39-cascade-reset.md) |
|  | S40 | 带来的编号本地没有，就去取一次 | 1 | [S40-key-rotation-refetch](x17/S40-key-rotation-refetch.md) |
|  | S40 | 用之前比一下配置或密钥指纹 | 2 | [S40-key-rotation-refetch](x17/S40-key-rotation-refetch.md) |
|  | S40 | 过了固定期限或过期时刻就重取 | 1 | [S40-key-rotation-refetch](x17/S40-key-rotation-refetch.md) |
|  | S40 | 下游访问令牌快过期就换新的 | 1 | 写法一样，用 [spring 的例子页](../spring/x17/S40-drop-on-failure.md) |
|  | S40 | 用坏了才丢掉重取，只再试一次 | 2 | 写法一样，用 [spring 的例子页](../spring/x17/S40-drop-on-failure.md) |
|  | S40 | 隔一阵看一眼版本，变了才重读 | — | 没有，借 [spring 的例子页](../spring/x17/S40-message-reload.md) |
|  | S40 | 请求方带版本号来问，没变就不重发 | — | 没有，借 [spring 的例子页](../spring/x17/S40-conditional-request.md) |

<!-- /gen -->

## 可以改规格卡的地方

五条都已经改进 `shapes/`：前两条在 2026-12-25，后三条在 2026-12-27。

| 哪里 | 当时的建议 | 做了什么 |
|---|---|---|
| X08 | 「凭据只认一次」8 条，现有变体里没有合适的 | 2026-12-25 加了 [S42 一次性凭据](../../shapes/S42-one-time-credential.md)。证据 8 条（3 条贴合、5 条部分），环节定在 [rings.json](../rings.json) |
| X13 | 「同时存在几个」这类名额闸，两批都有（Spring 的并发限流、这里的并发会话），S25、S26、S27 都管不到 | 2026-12-25 加了 [S48 并发名额](../../shapes/S48-concurrency-permits.md)，这一批 2 条归它 |
| X03 | 「对接方参数表」：一个对接方一行，流程一样只是参数不同。3 条实例，和现有的规则表、字段表都不一样 | 2026-12-27 加了 [S52 对接方参数表](../../shapes/S52-peer-parameter-table.md)，内核证据 8 处。这一批 4 条归它（3 条贴合、1 条部分），其中 1 条从「对不上」认领回来 |
| S22 钩子点 | 补一句：全都没意见时按什么算，要写明。安全场景一律按拒绝 | 2026-12-27 S22 卡加了规则 R11 和硬规则 10：全都没意见时的结论事先定好并单独声明，和一个都没挂时的缺省分开写；决定放不放行的钩子两者都写拒绝，放宽要显式写。这一批归 S22 的 18 条没有重判 |
| 总则 | 「缺省从严，放宽要显式写」在对不上的机制里出现了 5 次，它更像一条每张卡都该守的规矩，不像一个新构形 | 2026-12-27 写成了一页 [通用规矩](../../shapes/common-rules.md)：G1 缺省从严，放宽要显式写；G2 撞名、缺项、写了不生效，都当场报错。52 张规格卡的第 7 节都指到它 |

## 没找到的

第二遍对每个没有实例的变体专门又找了一遍。结论和最接近的位置：

<!-- gen:empty -->

- **S17 每租户实例（Per-tenant Instance）**（[X02 自注册与装配](x2/README.md)）：S17 要有模块登记表、每个租户按序建与逆序拆、晚登记补建。搜了 tenant、issuer、computeIfAbsent、ThreadLocal、destroy。最像的是 JwtIssuerAuthenticationManagerResolver.java:210（按签发方惰性建认证管理器，只增不拆，没有模块登记）。没有。
- **S24 操作定义表（Operation Definition Table）**（[X03 表驱动](x3/README.md)）：S24 要全系统一张操作表：每行处理函数加权限、前置、幂等等声明属性，唯一分发器按行执行。搜了 Operation/Endpoint/Command 的 Definition/Registry/Table、record 带处理函数、枚举、@RequestMapping、parsers.put。授权服务器的端点是各自的过滤器和 Configurer。最像的两处：SecurityNamespaceHandler.java:169（名字→解析器，行里没有属性）；方法鉴权注解加切面（已记 Z02-09，属性散在各方法上，不是一张表）。没有。
- **S10 三段式协商（Three-phase Negotiation）**（[X06 先验后提交](x6/README.md)）：搜了 commit/abort/prepare/rollback/confirm/cancel/reserve/claim：要有多个参与方先问、全同意才做、拒绝者之外逐个取消。最像 SecurityContextLoginModule.java:92（JDK LoginContext 协调，本框架只出一个参与方）和 OAuth2TokenSingleUseRegistry.java:104（单方认领放回）。没有。
- **S33 意图日志与重放（Intent Log and Replay）**（[X15 恢复与对账](x15/README.md)）：搜了 journal/replay/recover/resume/outbox/@PostConstruct/启动回调/JDBC 写语句：要有持久意图、完成记录、启动时按类型重放。最像 OidcBackChannelLogoutHandler.java:88-101（先摘除、失败放回），没有持久记录和重放。没有。
- **S34 待办标记与重做（Dirty Mark and Redo）**（[X15 恢复与对账](x15/README.md)）：搜了 dirty/pending/unfinished/incomplete/启动回调/定时任务：要有动手前落盘的标记和重启后统一重做。最像 OAuth2TokenSingleUseRegistry.java:104 的认领标记，带过期、默认在内存缓存，无扫描重做。没有。
- **S35 期望状态对账（Desired-State Reconcile）**（[X15 恢复与对账](x15/README.md)）：搜了 reconcil/desired/sync/diff/removeAll/exists/启动回调：要有单独保存的期望和可反复跑的比对补差函数。最像 JaasAuthenticationProvider.java:189-206（查无则补一个系统属性）和 LdapUserDetailsManager.java:263-264（删光重加），都不比对补差、不被变化反复触发。没有。
- **S13 乐观重试环（Optimistic Retry Loop）**（[X07 重试与升级](x7/README.md)）：搜了 compareAndSet 一族、版本列与条件更新、乐观锁和唯一约束异常、while/for/do 环、RetryTemplate，均无「冲突后整段重读重算」。最像的是 JdbcMutableAclService.java:164 和 JdbcOAuth2AuthorizedClientService.java:171 的先查（改）后插，差版本凭据和重做环；SupplierJwtDecoder.java:34 只是失败不缓存。结论：没有。
- **S12 升级阶梯（Escalation Ladder）**（[X07 重试与升级](x7/README.md)）：没有登记成表、带目标检查和终局动作的阶梯。最像的是两处两级写死的「缓存失败改回源」：AbstractUserDetailsAuthenticationProvider.java:168 与 DigestAuthenticationFilter.java:173，差次数时限配置和可插入的级；因代码已记在 X17 下，按部分记入 also_add（Z01-09、Z12-24），不另立新条。
- **P03 pipeliner 流式数据流图**（[X09 数据流图](x9/README.md)）：按 pipeline/topology/dag/addEdge/addNode、buffer/window/groupBy、背压算子、Subscriber 实现、BlockingQueue、batch/chunk、ItemReader、MessageChannel 搜过。没有。最像的是 rsocket 的 PayloadInterceptorRSocket.java:98（逐个载荷过拦截器），差节点与连线组成的图、节点间的缓冲和成批处理。
- **S15 两段式生命周期（Two-phase Lifecycle）**（[X10 发布与下线](x10/README.md)）：按 isRunning、shutdown、Lifecycle/DisposableBean、destroy/close/stop、引用计数与 tryAcquire、会话销毁监听、登记与注销搜过。没有。最像的是 UnboundIdContainer.java:97/148 的起停和 AbstractSecurityBuilder.java:37 的只建一次，差最后一步发布、下线先摘入口、尝试取引用、等引用归零。
- **S16 关闸排空（Gate and Drain）**（[X10 发布与下线](x10/README.md)）：按 paus/drain/inFlight/activeCount、读写锁与 synchronized、AtomicBoolean、reload/refresh/rotate、tryLock 搜过。没有。最像的是 X509SelfSignedCertificateVerifier.java:199 的刷新写锁，差单独的闸状态、进入失败处理、在途计数排空和给别人填的改动动作。
- **S18 请求对象与完成回调（Request Object + Completion）**（[X11 异步与延后](x11/README.md)）：搜了 CompletableFuture、DeferredResult、完成回调接口、CountDownLatch、CallbackHandler。最像的是 cas/.../CasAuthenticationFilter.java:252-255 接 CAS 的代理回调，差请求对象、完成回调的扩展点和恰好一次的保证；Delegating*Executor.submit 只是带上安全上下文再原样交给线程池。没有 S18。
- **S21 事件位与单消费者（Event Bits + Single Consumer）**（[X11 异步与延后](x11/README.md)）：搜了队列、AtomicBoolean/compareAndSet、TaskScheduler、cleanup。最像的是 OAuth2TokenSingleUseRegistry.java:278-291 的单线程清理（DPoPProofReplayValidator 同样写法），差事件位、别处登记事件和唤醒、消费者循环。没有 S21。
- **S27 双水位背压（Dual-watermark Backpressure）**（[X13 限额与流控](x13/README.md)）：搜了 watermark/high water/low water/pause/resume、Semaphore、BlockingQueue、backpressure、onBackpressure、limitRate、request(n)。全框架没有积压度量、两条线或暂停上游；最像的是 InMemoryOAuth2AuthorizationService.java:240 的单条上限（满了删旧的，不停上游）。没有 S27。
- **S25 约束聚合（Constraint Aggregation）**（[X13 限额与流控](x13/README.md)）：搜了 Math.min/max、strictest/mostRestrictive/earliest/min(Comparator)/retainAll、maximumSessions、SessionLimit、各类 maxAge。会话上限只有一个提供者（SessionLimit 一个函数），DSL 重复设置是后者覆盖；权限规则是逐次表决（S22）不是长期约束。没有 S25。
- **S37 心跳与租约（Heartbeat and Lease）**（[X16 期限与心跳](x16/README.md)）：按 heartbeat/lease/watchdog/ping、定时调度、idle/lastAccess/lastRequest、清理与过期、renew 与常驻循环搜过。没有。最像的是 ConcurrentSessionFilter.java:150 加 SessionRegistry 的最后访问时间（有续写，差周期检查和按期限处置），其次是 JdbcOneTimeTokenService.java:190 的定时清扫（有周期检查，差对方续约和业务处置）。

<!-- /gen -->

没有实例不说明变体没用，要靠别的框架补证据。对不上任何构形的机制见 [out.md](out.md)。

## 可信到什么程度

每一步换人做，记录都在 [data/](data/)。

| 步骤 | 做了什么 | 结果 |
|---|---|---|
| 清点 | 25 个分区，2,364 个文件逐个入账，2,103 个读了全文，261 个只看了签名 | 335 条机制 |
| 按构形复核 | 另一批人横着看整个框架，129 个搜索式补漏 | 补进 12 条，合并 39，换构形 29，删 4 |
| 第二遍逐条核对 | 第三批人每条回源码核对归类和说明 | 303 个判定：对 145，改说明 150，换归类 3，删 5（其中 4 条是确认第一遍删得对） |
| 第二遍找漏 | 按构形在全框架搜 231 个搜索式；账本里记「没有机制」的 282 个文件（异常类除外）换人重读全文 | 补进 1 条；重读的文件没有漏掉的机制，约 24 个改了账本去向 |
| 固定流程贴全 | 第四批人按环节给每张卡片逐步贴源码 | 275 张卡片，1,673 步；36 张有环节确实不存在，卡片上写了原因；查出 1 处说明写错，已改 |
| 例子页和选型行 | 作者写，另一人核对说明文字和骨架 | 见下 |
| 试写 | 只凭文档写 8 道业务题，两轮 | 见下 |

最后是 **299 条：贴合 86，部分 189，对不上 24**（2026-12-25 改归 2 条之后三个数不变；2026-12-27 加 S52 之后是贴合 87，部分 189，对不上 23）。

读的时候请记住这些限度：

- **源码都是静态阅读**，没有构建和运行。页面上标「推断」的，用之前要自己验证。
- **卡片里不评价框架自己的缺陷。** 有些行为和直觉不一样，卡片只写「自己写的时候该怎么做」。用 Spring Security 本身时，每个开关都要写测试确认它真的拦得住。
- **骨架大多只编译过。** 哪些跑过、怎么跑的，每页的骨架前后写明了；没写的就是没跑过。
- **找漏有限度。** 成批的遗漏应该没有，零星的还会有。
- **第二遍改的 150 处说明没有再逐条复核。**
- **清点、复核、写页都由同一档模型完成**，会犯同类的错。
- **脚本保证的**是：文件都入了账、位置真实、源码块逐字一致、骨架能编译、每条规则在骨架里有标注。归类对不对、规则是不是真做到了，脚本保证不了。
- **「贴合」和「部分」有主观成分**，相差一两条不必当真。

### 例子页和选型行的核对

写页的人不核对自己写的页。核对的人要回源码找依据，要把骨架真跑起来，还要专门想「照抄会出什么事」。

| 轮次 | 页 | 查了多少条说法 | 改了多少条 | 骨架改了多少处 |
|---|---:|---:|---:|---:|
| 第一轮：全部例子页 | 36 | 670 | 81 | 118 |
| 第二轮：按试写意见改过或新写的页 | 18 | 297 | 35 | 39 |
| 第三轮：第二轮试写之后又改过的页，只看改动处 | 8 | 64 | 9 | 4 |

记录在 [data/check/](data/check/) 和 [own/data/check/](../own/data/check/)。第一轮里最重的几类错，都是骨架照抄会出事的，已经改掉：

- **只在一条路上查了。** 账号锁了，换成短信或扫码还能登录；验证码的错误次数，换个入口就重新算。
- **先查再改分成了两步。** 并发时次数少算、名额多放、同一个值被用两次。
- **秘密值漏进日志。** 用了自动生成的 `toString`，令牌和签名跟着打出来。
- **能把自己锁在外面。** 权限表发布错了连登录页都进不去；没带设备标识的登录共用一份次数，外人几次就能把人挡住。
- **能给自己加权限。** 单据授权页里，把别人的单据挪进自己的文件夹，就能借继承拿到授权权。复核的人实测成功，改成只有所有者能挪。

真跑过的范围每页写在骨架前后。数据库版最多在 H2 内存库上跑过，**没有在 PostgreSQL、MySQL 上跑过，没有起过多个实例**。

### 试写

出 8 道业务题，每道换一个没参与过的人，只给他仓库入口，看他多久找到页、照着写出来的代码对不对。改完文档再换 8 个人做同样的题。题目在 [TRIAL_TASK.md](../TRIAL_TASK.md)，产出在 [data/audit/trial/](data/audit/trial/)。

| 题 | 第一轮：第几个文件到要用的页 | 第二轮 | 第二轮的代码 |
|---|---|---|---|
| A1 重置密码链接 | 第 3 个 | 第 3 个 | 编译通过；同一链接 32 线程 500 轮，每轮只成一个 |
| A2 短信验证码登录 | 第 3 个，发送限频没有页可照 | 第 3 个 | 编译通过；100 并发 200 轮，每轮只比对 5 次 |
| A3 最多两台设备在线 | 第 4 个 | 第 3 个 | 编译通过；并发登录始终不超限 |
| A4 后台改地址权限 | 第 4、5 个，两人同时改没有页可照，又翻了 3 个 | 第 4、5 个 | 编译通过；20 项全过 |
| A5 多种登录方式 | 开 3 个就能锁定，但要自己拼 4 页，留痕的写法几页不一致 | 第 3 个 | 编译通过；锁定账号换三种方式都拒，100 并发 50 轮，每轮只比对 5 次 |
| A6 放款通知回调 | 翻了 14 个，没有合适的页 | 第 3 个 | 编译通过；21 项全过 |
| A7 兑换码 | 第 6 个，先被指到了错的页 | 第 3 个 | 编译通过；两人并发 2,000 轮，每轮只成一个 |
| A8 撤权立刻生效 | 第 4 个 | 第 3 个 | 编译通过；撤权和审批随机交错 2,000 轮，没有放过 |

不算任务书本身，从 `archs/README.md` 数起。第二轮的代码都用内存假库跑，没接真数据库。

第一轮后补的：限频、回调通知、完整登录、单据授权四页，「常见的安全需求」直达表，以及兑换码的指路。第二轮又挑出这些，也已改掉：

- 兑换码那页的收尾没核对请求号，迟到的旧请求会把别人的「已兑换」当成自己的。
- 权限表的初始行带了「其余地址登录即可」，照抄就和「没列出来的一律不让访问」相反。
- 会话上限页在重新登录时会通知断开自己的连接。
- 撤权页没有受影响的人时也去更新，会拼出空的 `IN ()`。
- 回调页按原样大小写取请求头，HTTP/2 下全部回 401。
- 完整登录页写了入口要限频，骨架里没有接。
- 几页之间同名的接口长得不一样，拼不到一起。

**还没解决的**：

- 我方自己签发令牌时怎么轮换密钥（X10），只有规格卡，没有例子页。
- 多页拼在一起用时，接口要自己对一遍。完整登录拼好了一份，别的组合没有。
- 8 道题都是常见需求，冷门需求好不好找没有试过。

## 重跑检查

```bash
git clone --depth 1 -b 7.2.1 https://github.com/spring-projects/spring-security ../spring-security-7.2.1
python3 -I tools/arch_build.py spring-security           # 重新合成，生成路由表、选型页、变体页、卡片
python3 -I tools/arch_check.py spring-security all       # 字段、位置、入账、链接
python3 -I tools/arch_audit.py check spring-security     # 第二遍复核的产出
python3 -I tools/arch_flow.py check spring-security      # 每张卡片的环节是否都交代了
python3 -I tools/arch_skel.py spring-security            # 编译全部骨架、查规则落点，需要 JDK 21
python3 -I tools/excerpt_check.py --summary ../spring-security-7.2.1 archs/spring-security/x*/*-*.md archs/spring-security/x*/cases/*.md
```
