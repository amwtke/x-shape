# X05 步骤链与撤销：Spring Framework 里的实例

[← 总览](../README.md) · [构形说明](../../../shapes/X05-steps-and-undo.md) · [速查](../../SHAPES.md)

> 由 `tools/arch_build.py` 生成，不要手改。源码 `v7.1.1 @ e800fef56002`。

**回答的问题**：一件事要分好几步完成：步骤的顺序谁定？中途失败时已经做了的怎么办？

共 102 处，其中 2 处贴合。「贴合」是框架、扩展点、检查三样都对得上；「部分」是缺一样，或者写法不同。

## 先选变体，再看例子

| 变体 | 什么时候选它 | 照着写的例子 | 全部实例 |
|---|---|---|---|
| [P01 MyLuncher 顺序步骤链](../../../shapes/examples/P01-myluncher.md) | 只往前走，不撤销：步骤按声明的顺序执行，靠上下文传话。 | [步骤写死，可变处传回调（DefaultRestClient）](P01-fixed-steps-with-callback.md)<br>[步骤写死，子类覆盖几步（DataBinder）](P01-fixed-steps-with-overrides.md)<br>[步骤登记成清单逐个跑（InjectionMetadata）](P01-listed-steps.md) | [贴合 1，部分 62](P01.md) |
| [S08 可逆步骤梯（Reversible Step Ladder）](../../../shapes/S08-reversible-step-ladder.md) | 步骤事先就能列成一张表，失败时要把已经做过的撤回来。 | [启动失败就停掉已启动的（DefaultLifecycleProcessor）](S08-lifecycle-rollback-on-failure.md) | 没有 |
| [S09 作用域资源（Scope-bound Resource）](../../../shapes/S09-scoped-resource.md) | 事先不知道会拿到哪些资源，只能边拿边登记，离开时统一归还。 | [按依赖倒序销毁（DefaultSingletonBeanRegistry）](S09-destroy-in-dependency-order.md)<br>[请求结束时归还（AbstractRequestAttributes）](S09-request-destruction-callback.md) | [贴合 1，部分 38](S09.md) |

## 可以再分细的地方

复核者提出的建议，只有这一个框架的证据，还没有并进规格卡。

| 变体 | 写法 | 怎么区分 | 证据 |
|---|---|---|---|
| P01 | **步骤写死在模板方法里，子类覆盖方法填空** | 加一步必须改框架这个方法，且别人靠继承覆盖某几步来填？ | `Z01-03` Bean 创建步骤链、`Z02-17` 标签解析器模板链、`Z04-01` 应用上下文启动固定流程 AbstractApplicationContext.refresh、`Z04-04` BeanFactory 的建立与装载、`Z08-07` 反射组装模板 AbstractReflectiveMBeanInfoAssembler、`Z09-08` 自动代理创建模板、`Z09-17` 给 bean 追加一个固定 Advisor 的后处理模板、`Z10-21` 沿类层级匹配的过滤器模板、`Z15-05` 列到属性的自动映射 BeanPropertyRowMapper、`Z19-08` 转换器固定模板 AbstractMessageConverter、`Z21-02` AbstractHttpMessageConverter 读写模板及各格式族子模板、`Z26-16` 按名取值的参数声明 AbstractNamedValueArgumentResolver、`Z28-03` AbstractHandlerMapping 固定取处理器模板、`Z29-15` AbstractView 渲染模板、`Z30-13` 上下文加载模板、`Z31-08` MockMvc 装配固定步骤 |
| P01 | **步骤写死在流程方法里，每步交给注入或传入的对象** | 加一步必须改框架方法，但别人不用继承，只换策略对象、监听器或回调？ | `Z28-06` DispatcherServlet.doDispatch 请求处理固定流程、`Z24-01` 客户端一次请求的固定流程、`Z24-20` 服务端 API 版本处理流程、`Z18-07` 监听执行与确认模板 executeListener、`Z04-30` 上下文的 AOT 刷新与初始化代码生成 ApplicationContextAotGenerator / refreshForAotProcessing |
| P01 | **步骤登记成清单逐个跑** | 加一步只需往清单里登记一个元素、框架的循环不用改？ | `Z02-08` 注入元素清单、`Z04-28` 类字节的转换器链、`Z01-25` 内嵌值解析器链、`Z02-18` 定义装饰流水 |
| S09 | **模板借还** | 资源是不是在同一个模板方法里取、在它的 finally 或 usingWhen 里还，业务只拿到回调参数？ | `Z15-01` JDBC 执行模板 JdbcTemplate.execute 与回调接口、`Z15-32` 借连接读元数据的模板 JdbcUtils.extractDatabaseMetaData、`Z17-17` 连接作用域回调 DatabaseClient.inConnection、`Z18-15` JmsTemplate 执行模板与回调、`Z08-12` JNDI 上下文取用归还模板 JndiTemplate、`Z16-06` 事务边界模板 |
| S09 | **事务绑定资源** | 资源是不是按键绑在当前事务上复用、由事务同步回调解绑归还？ | `Z15-06` 事务绑定连接的取与还 DataSourceUtils / ConnectionHolder、`Z16-13` 事务内资源绑定与归还、`Z17-08` 事务绑定的持久化资源取用、`Z18-14` 事务内 JMS 会话绑定 ConnectionFactoryUtils.doGetTransactionalSession |
| S09 | **按名登记销毁回调** | 归还动作是不是在用的过程中登记到某个作用域对象上、作用域结束时统一执行？ | `Z01-18` 销毁登记与按依赖顺序关停、`Z25-01` 请求级销毁回调、`Z25-02` 会话级销毁回调、`Z25-03` 应用作用域销毁与 ServletContext 属性清理、`Z20-19` 会话级属性与销毁回调 |
| S09 | **绑定后还原** | 要还的是不是一个原值或原上下文（线程变量、栈顶对象、页面变量、连接设置），而不是一个外部资源？ | `Z06-19` Quartz 组件的配置期线程局部传递、`Z10-10` 协程恢复时的线程上下文搬运、`Z14-16` 嵌套求值的作用域压栈 ExpressionState、`Z15-31` 连接设置改动与还原 prepareConnectionForTransaction / resetConnectionAfterTransaction、`Z16-03` 事务挂起与恢复、`Z28-08` 请求级上下文的绑定与归还、`Z29-24` 标签临时改页面/请求变量，结束时还原、`Z30-05` 每个测试方法的线程环境装上与还原 |
| S09 | **就地手写归还（与框架代还相对）** | 漏掉归还时，是不是只因为某个使用点自己没写 finally/doOnDiscard，框架没有任何一处会兜底？ | `Z11-17` 缓冲区每条出口都释放的约定：doOnDiscard、finally、releaseAndClear、`Z14-16` 嵌套求值的作用域压栈 ExpressionState、`Z29-24` 标签临时改页面/请求变量，结束时还原 |

## 主要归在别处，但也用到它

- `Z01-11` 改定义时的级联失效（registerBeanDefinition → resetBeanDefinition） → X17/S39
- `Z01-16` 自定义作用域 SPI（Scope / registerScope） → X01/S02
- `Z02-01` 属性访问器骨架（AbstractNestablePropertyAccessor / PropertyHandler） → X01/S01
- `Z02-21` 解析问题上报（ProblemReporter + ParseState） → X01/S03
- `Z03-14` 按 AdviceMode 在代理与织入两套实现间选（AdviceModeImportSelector） → X01/S03
- `Z04-02` 应用上下文关闭流程与 JVM 关闭钩子 close / doClose / registerShutdownHook → X10/S15
- `Z04-10` Lifecycle 分级启动 DefaultLifecycleProcessor.startBeans → X02/S32：只有启动失败时倒序停掉已启动的（DefaultLifecycleProcessor.onRefresh）；start()、onRestart() 失败不撤。
- `Z04-26` 运行环境探测选织入器 DefaultContextLoadTimeWeaver → OUT
- `Z06-04` 执行器的建立与停机模板 ExecutorConfigurationSupport → X10/S15
- `Z06-11` @Scheduled 就地声明定时任务（ScheduledAnnotationBeanPostProcessor） → X02/S32
- `Z08-02` MBean 导出的上线与下线流程 MBeanExporter → X10/S15
- `Z09-09` 目标源（TargetSource） → X01/S01
- `Z09-19` 调用上下文暴露（AopContext / ExposeInvocationInterceptor） → X14/S31
- `Z13-11` 调用记录发布与断言 RecordedInvocationsPublisher → X12/S20
- `Z15-18` 编译一次、之后复用的操作对象 RdbmsOperation / AbstractJdbcInsert / AbstractJdbcCall → X10/S15
- `Z15-26` 脚本初始化 DatabasePopulator / DataSourceInitializer → X01/S01
- `Z15-30` LOB / XML 存取的数据库差异层 LobHandler / SqlXmlHandler（已弃用） → X01/S01
- `Z17-02` JPA 方言 JpaDialect（事务钩子与 JDBC 连接借用） → X01/S01
- `Z17-10` 临时 EntityManager 随查询终结关闭（DeferredQueryInvocationHandler） → X11/S19
- `Z17-11` 扩展 EntityManager 加入事务（ExtendedEntityManagerCreator） → X11/S19
- `Z17-19` ConnectionFactory 套层（DelegatingConnectionFactory 及子类） → X12/S41
- `Z18-01` 监听容器生命周期模板 AbstractJmsListeningContainer → X10/S15
- `Z18-12` JMS 会话缓存池 CachingConnectionFactory → X17/S38
- `Z18-20` 监听容器工厂 JmsListenerContainerFactory → X01/S02
- `Z19-05` 通道拦截链 ChannelInterceptor → X12/S22
- `Z19-06` 处理线程侧拦截 ExecutorChannelInterceptor / MessageHandlingRunnable → X12/S22
- `Z20-21` 握手拦截器链（HandshakeInterceptor / HandshakeInterceptorChain） → X12/S22
- `Z21-11` Jackson ObjectMapper 的装配：模块发现、mixin、特性开关、处理器实例化与后置定制 → X02/S32
- `Z22-03` 内置编解码器按类路径探测与具名槽位替换（BaseDefaultCodecs/DefaultCodecs） → X01/S03
- `Z22-10` multipart 部分生成状态机（PartGenerator.State） → X08/P02
- `Z22-15` 阻塞请求只能执行一次的模板（client.AbstractClientHttpRequest） → X14/S31
- `Z22-16` 响应式请求的提交点与提交前动作（reactive.AbstractClientHttpRequest.doCommit/beforeCommit） → X11/S19
- `Z22-17` 响应体只能消费一次、取消后要排掉（AbstractClientHttpResponse.SingleSubscriberPublisher） → X14/S31
- `Z22-21` 客户端底层资源的启停与所有权（ReactorResourceFactory/JettyResourceFactory/JdkHttpClientResourceFactory） → X10/S15
- `Z22-24` 客户端请求观测约定（ClientRequestObservationConvention/ClientHttpObservationDocumentation） → X01/S03
- `Z22-25` multipart 部分超过内存线转存磁盘（PartGenerator.switchToFile 与 DefaultParts.Content） → X13/NEW
- `Z23-02` 过滤器初始化参数绑定成 bean 属性（GenericFilterBean） → X03/S28
- `Z23-04` 组合过滤器的虚拟链（CompositeFilter） → X12/S41
- `Z23-15` 响应提交状态：提交后状态码和头不可改 → X08/P02
- `Z24-03` ResponseErrorHandler 两段式错误判定（RestTemplate） → X01/S01
- `Z24-15` HTTP 服务按组登记与代理注册（AbstractHttpServiceRegistrar / HttpServiceProxyRegistry） → X02/S32
- `Z24-25` 各类请求数据归一后绑定（WebDataBinder 及 Servlet/WebRequest/WebExchange 子类） → X04/S07
- `Z25-11` 异步处理拦截器链（Callable、DeferredResult ProcessingInterceptor） → X12/S22
- `Z25-14` 根上下文启动与关闭（ContextLoader、ContextLoaderListener） → X10/S15
- `Z26-16` 按名取值的参数声明 AbstractNamedValueArgumentResolver → X03/S28
- `Z26-22` 数据绑定器的建造与 @InitBinder → X12/NEW
- `Z28-07` HandlerInterceptor 拦截链（HandlerExecutionChain + MappedInterceptor） → X12/S22
- `Z29-06` 请求体/响应体改写切面（RequestBodyAdvice / ResponseBodyAdvice） → X12/NEW
- `Z30-01` 测试执行监听器链（TestContextManager / TestExecutionListener） → X12/S20
- `Z31-05` 模拟请求构造流水线（RequestBuilder 与 RequestPostProcessor） → X12/NEW
