# X03 表驱动：Spring Framework 里的实例

[← 总览](../README.md) · [构形说明](../../../shapes/X03-table-driven.md) · [速查](../../SHAPES.md)

> 由 `tools/arch_build.py` 生成，不要手改。源码 `v7.1.1 @ e800fef56002`。

**回答的问题**：有一批同类的业务元素（操作、字段、规则、特例），彼此只是参数不同，怎样做到加一个只加一行？

共 24 处，其中 4 处贴合。「贴合」是框架、扩展点、检查三样都对得上；「部分」是缺一样，或者写法不同。

## 先选变体，再看例子

| 变体 | 什么时候选它 | 照着写的例子 | 全部实例 |
|---|---|---|---|
| [S24 操作定义表（Operation Definition Table）](../../../shapes/S24-operation-table.md) | 一行是一个对外的操作（命令、接口）。 | [每个方法的事务参数写成声明数据（TransactionAttributeSource）](S24-transaction-attribute.md) | [贴合 0，部分 7](S24.md) |
| [S28 声明式字段表（Declarative Field Table）](../../../shapes/S28-declarative-field-table.md) | 一行是一个字段。 | [参数上声明名字、必填、默认值，通用代码统一取值校验（AbstractNamedValueArgumentResolver）](S28-named-value.md) | [贴合 2，部分 4](S28.md) |
| [S23 规则表（Rule Table）](../../../shapes/S23-rule-table.md) | 一行是一条「条件→动作」的规则，按顺序求值，运行中可改。 | [按路径模式处理尾斜杠，首条命中生效（UrlHandlerFilter）](S23-url-handler-filter.md) | [贴合 0，部分 3](S23.md) |
| [S05 例外表（Quirk Table）](../../../shapes/S05-quirk-table.md) | 一行是一个例外：某个钥匙对应的特殊标志。 | [个别异常类型不按默认回滚（RuleBasedTransactionAttribute）](S05-rollback-rules.md) | [贴合 2，部分 4](S05.md) |
| [S30 单一事实源（Single Source of Truth）](../../../shapes/S30-single-source.md) | 表只写一份，枚举、名字、文档都从它生成。它是其余四种共同遵守的要求。 | [一张枚举表同时决定改写哪些调用、怎样断言（InstrumentedMethod）](S30-instrumented-method.md) | [贴合 0，部分 2](S30.md) |

## 可以再分细的地方

复核者提出的建议，只有这一个框架的证据，还没有并进规格卡。

| 变体 | 写法 | 怎么区分 | 证据 |
|---|---|---|---|
| S24 | **单一横切面的方法属性表** | 行是否只给某一个拦截器用（事务、缓存、管理暴露），注解和按方法名集中配置两种写法可换？ | `Z16-07` 声明式事务属性表、`Z05-08` 缓存操作的声明与解析 CacheOperationSource、`Z08-09` 管理注解声明暴露面 @ManagedResource 系列 + JmxAttributeSource |
| S24 | **出站接口声明表** | 行描述的是我发出去的调用（没有处理函数，实现由代理生成）吗？ | `Z24-07` 声明式 HTTP 接口的操作表与代理、`Z19-28` 声明式 RSocket 服务接口代理 RSocketServiceProxyFactory / RSocketServiceMethod |
| S24 | **封闭枚举属性表** | 行是否是框架自己定死的枚举常量，带几列开关供通用代码查？ | `Z20-03` STOMP 命令属性表、`Z20-30` 传输类型属性表 |
| S05 | **按固定键名覆盖文案** | 例外是否只改一句文案：框架按固定规则拼键去消息资源里查，查不到用原文？ | `Z07-11` 错误码分级展开、`Z24-30` 错误详情按消息码覆盖 |
| S23 | **路径模式首中表** | 条件是否只有路径模式、按登记次序第一条命中生效？ | `Z23-07` 按路径模式处理尾斜杠的规则表、`Z23-21` 按请求取 CORS 配置 |

## 主要归在别处，但也用到它

- `Z01-22` BeanDefinition 中立表示与注册表 → X04/S07
- `Z06-11` @Scheduled 就地声明定时任务（ScheduledAnnotationBeanPostProcessor） → X02/S32
- `Z07-12` 数据绑定固定步骤（DataBinder.bind / doBind） → X05/P01
- `Z10-01` 组合注解的属性别名与镜像合并（AnnotationTypeMapping、@AliasFor） → X04/S07
- `Z17-09` 共享 EntityManager / Session 代理（SharedEntityManagerCreator、SharedSessionCreator） → OUT
- `Z17-23` R2DBC 异常归一 ConnectionFactoryUtils.convertR2dbcException → X04/S07
- `Z21-03` Jackson 转换器按「目标类型 + 媒体类型」登记专用 mapper → X01/S02
- `Z22-04` 公共设置与定制回调下发到每个编解码器（initCodec/configureDefaultCodec/DefaultCodecConfig） → X12/NEW
- `Z23-22` CORS 裁决（CorsProcessor + CorsConfiguration） → X01/S01
- `Z23-31` 服务端请求观测与命名约定（ServerRequestObservationConvention） → X01/S03
- `Z24-19` 按键查媒体类型的策略模板（AbstractMappingContentNegotiationStrategy） → OUT
