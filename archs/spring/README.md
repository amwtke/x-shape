# Spring Framework 7.1.1 里的构形

[← 回到 archs](../README.md) · [方法](../METHOD.md) · [构形速查](../SHAPES.md)

源码固定在 [v7.1.1](https://github.com/spring-projects/spring-framework/tree/v7.1.1)（`e800fef5`）。只看随框架发布的主代码：4,709 个源文件，每个都入了账。文档示例、构建脚本、测试代码、只有说明的 `package-info`、重新打包的第三方库不在内，数目见 [zones.json](data/zones.json)。

## 写代码时怎么用

1. 先在 [SHAPES.md](../SHAPES.md) 里按「回答的问题」选构形，再选变体。
2. 打开下表对应的例子页，照最后一节「照着写」的规则和骨架写。
3. 想多看几个真实写法，再打开该变体的实例表（`xN/Snn.md`），按位置去看源码。

不要一次把实例表全读进来，有的很长。「部分」的实例能说明缺一样会怎样，不要当标准写法照抄。

## 总表

<!-- gen:matrix -->

| 构形 | 变体 | 贴合 | 部分 | 例子页 |
|---|---|---:|---:|---|
| [X01 插件](x1/README.md) | S01 接口表（Ops Table） | 57 | 30 | [message-source](x1/S01-message-source.md)、[sql-parameter-source](x1/S01-sql-parameter-source.md) |
|  | S02 注册与匹配表（Registry + Match Table） | 31 | 4 | [handler-method-mapping](x1/S02-handler-method-mapping.md)、[routing-data-source](x1/S02-routing-data-source.md)、[sub-protocol-handler](x1/S02-sub-protocol-handler.md) |
|  | S03 可切换策略（Switchable Policy） | — | 34 | [classpath-detect](x1/S03-classpath-detect.md)、[key-generator](x1/S03-key-generator.md) |
|  | S04 认领链（Claim Chain） | 36 | 2 | [argument-resolver-composite](x1/S04-argument-resolver-composite.md)、[protocol-resolver](x1/S04-protocol-resolver.md) |
| [X02 自注册与装配](x2/README.md) | S32 自注册（Self-Registration） | 26 | 13 | [annotated-method](x2/S32-annotated-method.md)、[collect-by-type](x2/S32-collect-by-type.md)、[spring-factories](x2/S32-spring-factories.md) |
|  | S14 依赖就绪与聚合装配（Deferred Readiness + Aggregate Assembly） | — | 3 | [depends-on](x2/S14-depends-on.md) |
|  | S17 每租户实例（Per-tenant Instance） | — | 2 | [per-connection-handler](x2/S17-per-connection-handler.md) |
| [X03 表驱动](x3/README.md) | S24 操作定义表（Operation Definition Table） | — | 7 | [transaction-attribute](x3/S24-transaction-attribute.md) |
|  | S28 声明式字段表（Declarative Field Table） | 2 | 4 | [named-value](x3/S28-named-value.md) |
|  | S23 规则表（Rule Table） | — | 3 | [url-handler-filter](x3/S23-url-handler-filter.md) |
|  | S05 例外表（Quirk Table） | 2 | 4 | [rollback-rules](x3/S05-rollback-rules.md) |
|  | S30 单一事实源（Single Source of Truth） | — | 2 | [instrumented-method](x3/S30-instrumented-method.md) |
| [X04 对接](x4/README.md) | S07 中立中间表示（Neutral Intermediate Representation） | 22 | 8 | [exception-translator](x4/S07-exception-translator.md)、[property-source](x4/S07-property-source.md) |
|  | S06 能力协商与回退（Capability Negotiation + Fallback） | 6 | 3 | [media-type-negotiation](x4/S06-media-type-negotiation.md)、[optional-capability-interface](x4/S06-optional-capability-interface.md) |
|  | S29 可扩展接口契约（Extensible Interface Contract） | — | — |  |
| [X05 步骤链与撤销](x5/README.md) | P01 MyLuncher 顺序步骤链 | 1 | 62 | [fixed-steps-with-callback](x5/P01-fixed-steps-with-callback.md)、[fixed-steps-with-overrides](x5/P01-fixed-steps-with-overrides.md)、[listed-steps](x5/P01-listed-steps.md) |
|  | S08 可逆步骤梯（Reversible Step Ladder） | — | — | [lifecycle-rollback-on-failure](x5/S08-lifecycle-rollback-on-failure.md) |
|  | S09 作用域资源（Scope-bound Resource） | 1 | 38 | [destroy-in-dependency-order](x5/S09-destroy-in-dependency-order.md)、[request-destruction-callback](x5/S09-request-destruction-callback.md) |
| [X06 先验后提交](x6/README.md) | S11 校验后原子提交（Validate-then-Commit） | — | 3 | [stage-then-commit](x6/S11-stage-then-commit.md) |
|  | S10 三段式协商（Three-phase Negotiation） | — | — |  |
| [X07 重试与升级](x7/README.md) | S13 乐观重试环（Optimistic Retry Loop） | — | — |  |
|  | S12 升级阶梯（Escalation Ladder） | — | 2 | [transport-fallback](x7/S12-transport-fallback.md) |
|  | 现有变体都不合适 | 4 | 1 | [declarative-retry](x7/NEW-declarative-retry.md)、[retry-with-backoff](x7/NEW-retry-with-backoff.md) |
| [X08 状态机](x8/README.md) | P02 statemachine 审批流状态机 | — | 12 | [cas-advance](x8/P02-cas-advance.md)、[state-methods](x8/P02-state-methods.md) |
| [X09 数据流图](x9/README.md) | P03 pipeliner 流式数据流图 | — | — |  |
| [X10 发布与下线](x10/README.md) | S15 两段式生命周期（Two-phase Lifecycle） | 1 | 14 | [executor-lifecycle](x10/S15-executor-lifecycle.md) |
|  | S16 关闸排空（Gate and Drain） | 1 | 4 | [pause-and-drain](x10/S16-pause-and-drain.md) |
|  | 现有变体都不合适 | — | 1 |  |
| [X11 异步与延后](x11/README.md) | S18 请求对象与完成回调（Request Object + Completion） | 3 | 8 | [async-return-value](x11/S18-async-return-value.md)、[deferred-result](x11/S18-deferred-result.md) |
|  | S19 边界兑现（Settle at the Boundary） | 6 | 14 | [before-commit-actions](x11/S19-before-commit-actions.md)、[transactional-event-listener](x11/S19-transactional-event-listener.md) |
|  | S21 事件位与单消费者（Event Bits + Single Consumer） | 1 | 2 | [ordered-delivery](x11/S21-ordered-delivery.md) |
| [X12 钩子](x12/README.md) | S20 事件通知链（Notifier Chain） | 14 | 6 | [application-event](x12/S20-application-event.md)、[isolated-listeners](x12/S20-isolated-listeners.md) |
|  | S22 钩子点与裁决栈（Hook Points and Verdict Stack） | 12 | 1 | [exclude-filter](x12/S22-exclude-filter.md)、[handler-interceptor](x12/S22-handler-interceptor.md) |
|  | S41 同接口套层（Same-Interface Wrapper Stack） | 23 | 2 | [exchange-filter](x12/S41-exchange-filter.md)、[web-filter-chain](x12/S41-web-filter-chain.md) |
|  | 现有变体都不合适 | 17 | 3 | [mutate-in-place](x12/NEW-mutate-in-place.md)、[relay-rewrite](x12/NEW-relay-rewrite.md) |
| [X13 限额与流控](x13/README.md) | S26 层级配额记账（Hierarchical Charge） | — | — |  |
|  | S27 双水位背压（Dual-watermark Backpressure） | — | — |  |
|  | S25 约束聚合（Constraint Aggregation） | — | — |  |
|  | 现有变体都不合适 | 2 | 11 | [concurrency-throttle](x13/NEW-concurrency-throttle.md)、[demand-backpressure](x13/NEW-demand-backpressure.md)、[drop-or-disconnect](x13/NEW-drop-or-disconnect.md)、[hard-cap](x13/NEW-hard-cap.md)、[spill-to-disk](x13/NEW-spill-to-disk.md) |
| [X14 上下文契约](x14/README.md) | S31 上下文契约（Context Contract） | 2 | 8 | [sync-only-type](x14/S31-sync-only-type.md)、[transaction-required](x14/S31-transaction-required.md) |
| [X15 恢复与对账](x15/README.md) | S33 意图日志与重放（Intent Log and Replay） | — | — |  |
|  | S34 待办标记与重做（Dirty Mark and Redo） | — | — |  |
|  | S35 期望状态对账（Desired-State Reconcile） | — | 1 | [scheduler-registration](x15/S35-scheduler-registration.md) |
| [X16 期限与心跳](x16/README.md) | S36 请求期限与超时处置（Request Deadline and Timeout Handler） | 2 | 4 | [async-timeout](x16/S36-async-timeout.md) |
|  | S37 心跳与租约（Heartbeat and Lease） | — | 5 | [session-heartbeat](x16/S37-session-heartbeat.md) |
| [X17 缓存与失效](x17/README.md) | S38 未命中填充（Fill on Miss） | 6 | 39 | [cache-get-loader](x17/S38-cache-get-loader.md)、[view-cache](x17/S38-view-cache.md) |
|  | S39 改时通知失效（Invalidate on Change） | 2 | 10 | [advice-changed](x17/S39-advice-changed.md)、[cascade-reset](x17/S39-cascade-reset.md) |
|  | S40 用时校验（Validate on Use） | 2 | 6 | [message-reload](x17/S40-message-reload.md)、[refreshable-script](x17/S40-refreshable-script.md) |
| **合计** | | **282** | **376** | |

另有 [51 处对不上任何构形](out.md)。

<!-- /gen -->

「贴合」：框架、扩展点、检查三样都对得上。「部分」：缺一样，或者写法不同。数的是机制，不是代码量；一条机制只在主归属里数一次。

## 看出来的事

**框架最常用的是「可插拔」和「钩子」。** X01 和 X12 占了贴合实例的大半。业务代码里最值得照抄的也是这两类。

**多步流程大多不是步骤链。** X05/P01 里只有 [注入元素清单](x5/P01-listed-steps.md) 一处完全贴合。其余几乎都是步骤写死在一个方法里，由子类覆盖或回调填空。步骤稳定时用写死的，步骤会随需求增减时才登记成清单，三种写法见 [x5](x5/README.md)。

**很多规则没有人查。** 实例表里「写错了谁来拦」一栏常常是「无」或「静默」：键写错走默认库，监听者抛错后面的都收不到，回调忘了归还没人提醒。例子页把这些坑写成了规则，业务代码要比框架查得更严。

## 建议怎样细分

只有一个框架的证据，先记在这里，等 Spring Security、Spring Boot 做完再决定改不改规格卡。每条的判别问题和证据在各构形的 README 里。

**现有变体接不住，建议新增**

| 构形 | 建议的变体 | 怎么认 | 例子 |
|---|---|---|---|
| X07 | 瞬时故障退避重试 | 同一件事隔一会儿再做，不是撞车重做（S13），也不换手段（S12） | [循环](x7/NEW-retry-with-backoff.md)、[声明式](x7/NEW-declarative-retry.md) |
| X12 | 依次接力改写 | 挨个改同一个值或对象，谁都不能否决，也碰不到下一层 | [返回值接力](x12/NEW-relay-rewrite.md)、[就地修改](x12/NEW-mutate-in-place.md) |
| X13 | 按「到上限后怎么办」分 | 等或拒、单次死上限、转存别处、丢旧或断开、按需放行 | [名额闸](x13/NEW-concurrency-throttle.md) 等五页 |

**现有变体里可以分开的**

| 变体 | 可以分成 |
|---|---|
| S02 注册表 | 键重复即拒绝；后登记者顶替；多家匹配时按具体度挑 |
| S03 可切换策略 | 换掉单个对象的默认实现；按约定的 Bean 名覆盖；按类路径探测 |
| S04 认领链 | 先问 `supports` 再处理；直接试、空值表示不认领。另问：没人认领时报错还是退默认值 |
| S32 就地注册 | 扫类路径；向容器按类型要；每个 jar 一份清单文件；逐个 Bean 扫方法注解 |
| S09 作用域资源 | 模板代还；绑在事务上；登记销毁回调；绑定后还原；各处自己写 `finally` |
| S38 未命中填充 | 同一个键只填一次；允许重复算。另问：记不记「没有」、有没有容量上限 |
| P01 步骤链 | 写死加子类覆盖；写死加回调；登记成清单 |

## 规格卡里要改的地方

都还没改，等确认。

- **S41 同接口套层**：卡上说框架不持有整串。Spring 的拦截链和过滤器链都由框架持有，每层自己调下一步。这里的分界是：层自己调下一步归 S41；层只给结论、由框架决定往下走不走归 S22。
- **S20 和 S22 抢同一件事**：S20 说「事前否决加回滚」归自己，S22 说事前归 S22。
- **S13 乐观重试**：选型那节把「对方暂时不可用，稍后重发」也算进来，但它要求查冲突、动作无副作用，这种场景两条都不满足。
- **X14 上下文契约**：「参数不能为空」这类管值的约定该不该算，页面没说清。这里没算。
- [compare/spring.md](../../shapes/compare/spring.md) 把 `HandlerInterceptor` 的收尾记成 S08。它成功时也要收尾，更像 S09。

## Spring 里没找到的

- **X09 数据流图**：一条都没有。响应式的流由 Reactor 管，不在这份源码里。
- 表里两栏都是「—」的变体，在 Spring 里没有以它为主的实例。这不说明变体没用，要靠别的框架补证据。
- 对不上任何构形的机制见 [out.md](out.md)。反复出现的主题里，**外部输入的安全缺省**（XML 禁外部实体、静态资源防路径穿越）最像一个缺口，下一批 Spring Security 正好验证。

## 可信到什么程度

- **三步都做了**：分区清点，另一批人按构形回源码复核并补漏，例子页再由第三批人核对说明文字。记录在 [data/](data/)。
- **都是静态阅读**，没有构建和运行。页面上标「推断」的，用之前要自己验证。业务骨架都编译过，但没运行过，并发下对不对只靠人读。
- **例子页核对改掉了一成多的说法**：66 页约 1,378 条里改了 157 处，明细在 [data/check/](data/check/)。实例表没有这样逐句核对过，出错的可能更大，以源码为准。
- **清点和复核都由同一档模型完成**，会犯同类的错。复核改动过的判定不少，说明第一遍不能单独当结论用。
- **脚本保证的**是文件都入了账、位置真实、源码块逐字一致。归类对不对、有没有漏，脚本保证不了。
- **约四分之一的文件没有读全文**：1,059 个只看了签名，189 个只看了类型说明，多为数据类、异常和简单实现。漏掉的机制最可能在这里。
- **「贴合」和「部分」有主观成分**，相差一两条不必当真。

## 重跑检查

```bash
git clone --depth 1 -b v7.1.1 https://github.com/spring-projects/spring-framework ../spring-framework-7.1.1
python3 -I tools/arch_check.py spring all       # 字段、位置、入账、链接
python3 -I tools/arch_skel.py spring            # 编译全部例子页的业务骨架，需要 JDK 21
python3 -I tools/arch_build.py spring           # 重新合成并生成实例表
python3 -I tools/excerpt_check.py --summary ../spring-framework-7.1.1 archs/spring/x1/S02-routing-data-source.md
```
