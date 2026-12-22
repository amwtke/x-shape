# X12 钩子：Spring Framework 里的实例

[← 总览](../README.md) · [构形说明](../../../shapes/X12-hooks.md) · [速查](../../SHAPES.md)

> 由 `tools/arch_build.py` 生成，不要手改。源码 `v7.1.1 @ e800fef56002`。

**回答的问题**：主流程走到某些关键点时，别的模块要知情、要插手、甚至要否决：怎样让它们接进来而不改主流程？

共 78 处，其中 66 处贴合。「贴合」是框架、扩展点、检查三样都对得上；「部分」是缺一样，或者写法不同。

## 先选变体，再看例子

| 变体 | 什么时候选它 | 照着写的例子 | 全部实例 |
|---|---|---|---|
| [S20 事件通知链（Notifier Chain）](../../../shapes/S20-notifier-chain.md) | 只想知情：回调不能改变结果，只是告诉订阅者发生了什么。 | [发事件通知大家，默认一错全停（ApplicationEventPublisher）](S20-application-event.md)<br>[通知时一个出错不连累别人（ApplicationContextFailureProcessor）](S20-isolated-listeners.md) | [贴合 14，部分 6](S20.md) |
| [S22 钩子点与裁决栈（Hook Points and Verdict Stack）](../../../shapes/S22-hook-verdict-stack.md) | 想有否决权：每个回调给出裁决，有人拒绝就拒绝。 | [任何一个说排除就排除（BeanRegistrationExcludeFilter）](S22-exclude-filter.md)<br>[进门前可否决，放行过的倒序收尾（HandlerInterceptor）](S22-handler-interceptor.md) | [贴合 12，部分 1](S22.md) |
| [S41 同接口套层（Same-Interface Wrapper Stack）](../../../shapes/S41-wrapper-stack.md) | 想把整个调用包起来：调用前后都能做事，能改入参和结果，也能不往里传。每层的接口和被包的那一层一样。 | [给出站调用套认证打点等层（ExchangeFilterFunction）](S41-exchange-filter.md)<br>[一层包一层，自己决定往不往下传（WebFilter）](S41-web-filter-chain.md) | [贴合 23，部分 2](S41.md) |
| **现有变体都不合适** | 构形对得上，但没有合适的变体，见下面的细分 | [装配时让各家依次改同一个对象（ProxyFactoryCustomizer）](NEW-mutate-in-place.md)<br>[一个改完交给下一个接着改（RequestPostProcessor）](NEW-relay-rewrite.md) | [贴合 17，部分 3](NEW.md) |

## 可以再分细的地方

复核者提出的建议，只有这一个框架的证据，还没有并进规格卡。

| 变体 | 写法 | 怎么区分 | 证据 |
|---|---|---|---|
| NEW | **就地修改装配中的对象** | 框架把正在组装的那个对象交给清单里每个回调，回调返回 void、目的就是改它吗？ | `Z01-09` 合并定义后处理与重置通知、`Z25-16` 刷新前的上下文初始化器装配、`Z22-20` 请求创建时的初始化回调、`Z24-12` 代理定制钩子、`Z24-16` 服务组配置回调、`Z30-14` 上下文定制器、`Z17-06` 持久化单元后处理链 PersistenceUnitPostProcessor |
| NEW | **依次接力改写同一个值** | 前一个回调的返回值是不是后一个的输入（可以整个换掉对象）？ | `Z31-05` 模拟请求构造流水线、`Z29-06` 请求体/响应体改写切面 |
| NEW | **各家出料汇总** | 回调之间不传值，框架把各家返回值收拢成一份结果再用吗？ | `Z26-23` 处理方法前的 @ModelAttribute 预填模型 ModelInitializer、`Z02-25` AOT 工厂级贡献者、`Z02-26` AOT 单个 Bean 的贡献者 |
| S20 | **只告诉对象它自己的事** | 被调的是不是正在处理的那个对象自己（按接口或注解认出），而不是另行登记的订阅者？ | `Z02-13` 注解生命周期回调、`Z03-16` 把导入者的注解告诉被导入者、`Z04-07` 容器对象的 Aware 回调 ApplicationContextAwareProcessor、`Z25-17` ServletContext、ServletConfig 感知注入、`Z30-27` 事务前后钩子 |
| S20 | **逐个隔离监听者异常** | 一个监听者抛错，其余的还收得到吗？收得到（每个单独 try 或汇总后再抛）。 | `Z30-18` 加载失败处理器、`Z30-01` 测试执行监听器链、`Z30-27` 事务前后钩子 |
| S20 | **异常穿透、链就此中断** | 遍历里没有 try，一个抛错后面的收不到、异常回到发出方吗？ | `Z04-13` 事件发布与广播 ApplicationEventPublisher / ApplicationEventMulticaster、`Z06-16` 重试监听 RetryListener / CompositeRetryListener、`Z08-03` 导出事件监听 MBeanExporterListener、`Z13-11` 调用记录发布与断言 RecordedInvocationsPublisher、`Z16-15` 事务执行监听器、`Z18-09` 连接异常广播 AggregatedExceptionListener / ChainedExceptionListener |
| NEW | **依次接力改写（钩子链）** | 回调能改结果、但既不能否决也拿不到下一层：返回值喂给下一个，或就地改同一个对象？ | `Z01-05` BeanPostProcessor 初始化前后处理链、`Z29-06` 请求体/响应体改写切面、`Z17-06` 持久化单元后处理链 PersistenceUnitPostProcessor、`Z30-14` 上下文定制器、`Z02-25` AOT 工厂级贡献者、`Z02-26` AOT 单个 Bean 的贡献者 |
| S41 | **装饰对象持有下一层** | 层是不是一个持有 delegate 字段的对象、装配时嵌套？ | `Z15-09` DataSource 套层 DelegatingDataSource、`Z17-19` ConnectionFactory 套层、`Z18-11` ConnectionFactory 套层：Delegating / UserCredentials / TransactionAware、`Z22-19` 请求工厂与请求响应的同接口套层、`Z23-13` 请求、响应、交换对象的同接口装饰 |
| S41 | **链式函数拿 next** | 层是不是在调用时拿到 next/chain/invocation，自己决定调不调（链由框架串）？ | `Z09-01` 方法拦截器链、`Z23-05` 响应式过滤器链、`Z22-18` 客户端拦截链、`Z27-05` 处理函数过滤器套层、`Z27-06` WebClient 交换过滤器链、`Z17-18` 语句过滤链 StatementFilterFunction、`Z28-18` ResourceResolver 解析链 |
| S22 | **前置返回放行与否、后置倒序收尾** | 框架是否按前置回调的返回值决定继续，并只对放行过的倒序调收尾？ | `Z28-07` HandlerInterceptor 拦截链、`Z19-05` 通道拦截链 ChannelInterceptor、`Z19-06` 处理线程侧拦截 ExecutorChannelInterceptor / MessageHandlingRunnable、`Z20-21` 握手拦截器链 |
| S22 | **纯判定列表** | 是否只有一个判定点、只回结论、没有收尾？ | `Z02-27` AOT 排除过滤器、`Z03-02` 扫描候选判定链、`Z03-10` 条件装配、`Z01-33` YAML 文档匹配裁决 |

## 主要归在别处，但也用到它

- `Z01-03` Bean 创建步骤链（createBean / doCreateBean） → X05/P01
- `Z01-04` 初始化回调序列（Aware → 前置处理 → InitializingBean / init-method → 后置处理） → X05/P01
- `Z01-17` 单个 bean 的销毁步骤（DisposableBeanAdapter） → X05/P01
- `Z01-25` 内嵌值解析器链（addEmbeddedValueResolver） → X05/P01
- `Z02-18` 定义装饰流水（BeanDefinitionDecorator） → X05/P01
- `Z04-05` BeanFactoryPostProcessor 分级发现与调用（PostProcessorRegistrationDelegate.invokeBeanFactoryPostProcessors） → X02/S32
- `Z05-11` 声明式读缓存模板 CacheAspectSupport（@Cacheable / @CacheResult） → X17/S38
- `Z05-15` 事务内缓存写延后到提交后 TransactionAwareCacheDecorator → X11/S19
- `Z05-18` 方法级重试 @Retryable / AbstractRetryInterceptor → X07/NEW
- `Z06-13` 重试循环 RetryTemplate → X07/NEW
- `Z07-14` 方法级校验（MethodValidationPostProcessor / MethodValidationAdapter） → X03/S28
- `Z09-06` 代理配置改动与链缓存失效（AdvisedSupport.adviceChanged） → X17/S39
- `Z10-19` 元数据读取结果缓存（CachingMetadataReaderFactory） → X17/S38
- `Z13-01` 运行时提示登记器 RuntimeHintsRegistrar → X02/S32
- `Z13-10` 插桩方法表 InstrumentedMethod（运行时提示代理） → X03/S30
- `Z15-10` 延后取连接 LazyConnectionDataSourceProxy → X11/S19
- `Z15-24` 内嵌数据库配置器 EmbeddedDatabaseConfigurer → X01/S01
- `Z16-06` 事务边界模板（TransactionAspectSupport / TransactionTemplate / TransactionalOperator / AspectJ 切面） → X05/S09
- `Z16-07` 声明式事务属性表（TransactionAttributeSource / @Transactional） → X03/S24
- `Z16-11` 事务同步回调（TransactionSynchronization / TransactionSynchronizationManager，含响应式版与 JTA 适配） → X11/S19
- `Z16-12` 事务绑定的事件监听（@TransactionalEventListener / TransactionalApplicationListener） → X11/S19
- `Z17-03` EntityManagerFactory 启动模板 AbstractEntityManagerFactoryBean → X05/P01
- `Z17-11` 扩展 EntityManager 加入事务（ExtendedEntityManagerCreator） → X11/S19
- `Z17-12` 请求级 EntityManager 绑定（OpenEntityManagerInView 过滤器与拦截器） → X05/S09
- `Z17-17` 连接作用域回调 DatabaseClient.inConnection → X05/S09
- `Z18-07` 监听执行与确认模板 executeListener → X05/P01
- `Z18-12` JMS 会话缓存池 CachingConnectionFactory → X17/S38
- `Z18-13` 会话内生产者/消费者按目的地缓存 → X17/S38
- `Z19-11` 目的地解析缓存 CachingDestinationResolverProxy → X17/S38
- `Z19-30` TCP 客户端抽象与连接回调 TcpOperations / TcpConnectionHandler / TcpConnection → X01/S01
- `Z20-13` 按会话保序投递（OrderedMessageChannelDecorator） → X11/S21
- `Z20-27` WebSocket 配置回调汇总（WebSocketConfigurer / WebSocketMessageBrokerConfigurer） → X02/S32
- `Z21-05` HttpMessageConverters 构建器：按类路径探测缺省转换器、按格式槽位覆盖、按固定顺序装配清单 → X01/S03
- `Z23-03` 容器过滤器代理到 Spring bean（DelegatingFilterProxy） → OUT
- `Z23-09` 处理链装配器（WebHttpHandlerBuilder） → X02/S32
- `Z23-14` 响应提交前动作（beforeCommit / doCommit） → X11/S19
- `Z23-23` 预检请求处理器接入点（PreFlightRequestHandler） → X01/S01
- `Z24-02` 响应错误状态处理器链（StatusHandler / ResponseSpec.onStatus） → X01/S04
- `Z25-02` 会话级销毁回调（DestructionCallbackBindingListener） → X05/S09
- `Z26-19` 控制器通知收集 @ControllerAdvice → X02/S32
- `Z26-30` 链接与表单值改写钩子 RequestDataValueProcessor → X01/S01
- `Z28-17` WebMvcConfigurer 配置回调汇总（WebMvcConfigurationSupport + Delegating + 各 Registry/Configurer） → X02/S32
- `Z28-21` 资源解析与改写结果缓存（CachingResourceResolver / CachingResourceTransformer） → X17/S38
- `Z29-12` ResponseBodyEmitter / SseEmitter 发射器生命周期 → X08/P02
- `Z30-02` 测试组件的收集与排序（spring.factories + @TestExecutionListeners / @ContextCustomizerFactories） → X02/S32
- `Z30-23` bean 覆盖扩展点（@BeanOverride / BeanOverrideProcessor / BeanOverrideHandler） → X01/S02
