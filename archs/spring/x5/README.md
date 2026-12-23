# X05 步骤链与撤销：在 Spring Framework 里怎么写

[← 总览](../README.md) · [构形说明](../../../shapes/X05-steps-and-undo.md)

> 由 `tools/arch_build.py` 生成，不要手改。源码 `v7.1.1 @ e800fef56002`。

**回答的问题**：一件事要分好几步完成：步骤的顺序谁定？中途失败时已经做了的怎么办？

**一句话**：把一件事拆成有固定顺序的步骤，由框架挨个执行；需要回退时，每一步配一个撤销动作，框架按相反的顺序把已经做过的撤掉。业务只写每一步做什么、怎么撤。

**选之前先问自己**：步骤会不会由别的模块加进来？某一步失败时，前面做过的是照样算数、要退回去，还是只要把拿到的东西还掉？

## 选写法

对上「需求里出现什么」那一列，就打开那一行的例子页，照它最后一节「照着写」写。

| 写法 | 需求里出现什么 | 别用的时候 | 照着写 | 这个框架里的实例 |
|---|---|---|---|---|
| **不用搭：一个方法顺序调用**<br>不搭框架 | 「先……再……最后」、注册或下单就固定这几步（建账号、发邮件、送积分、记日志）、发欢迎邮件和送积分失败了也算成功。<br>默认写法。步骤固定、没有别的模块要加步骤；后面附带动作失败只记下来以后补，一条都不许丢就用页里的可靠版。 | 要别的模块加步骤用清单；做过的必须退回去用 S08；后续动作要等事务提交用提交后再做（S19）。 | [步骤固定就写一个方法，不搭框架（JavaMailSenderImpl）](P01-plain-sequence.md) | [4 处](P01.md#不用搭一个方法顺序调用) |
| **步骤登记成清单逐个跑**<br>属于 P01 MyLuncher 顺序步骤链 | 「以后还会加环节」、各部门或各模块各自加一步、检查项会增减、某些单子跳过某几项。<br>步骤个数和内容会变，加一步时不想改主流程。 | 几步就在一个类里、改代码即可增减时直接写一个方法。 | [步骤登记成清单逐个跑（InjectionMetadata）](P01-listed-steps.md) | [5 处](P01.md#步骤登记成清单逐个跑) |
| **步骤写死，子类覆盖几步**<br>属于 P01 MyLuncher 顺序步骤链 | 「流程一样，只是商户端和客服端某一步不同」、按业务类型有自己的校验。<br>主干和顺序谁都不许改，少数几步按固定的几种类型不同。 | 几种差异要自由组合时传回调。 | [步骤写死，子类覆盖几步（DataBinder）](P01-fixed-steps-with-overrides.md) | [43 处](P01.md#步骤写死子类覆盖几步) |
| **步骤写死，处理逻辑传回调**<br>属于 P01 MyLuncher 顺序步骤链 | 「连接、发送、关闭都一样，报文和结果处理每个场景不同」、调第三方的统一封装。<br>主干固定，变化的部分由每次调用或装配时给。 | 调用方要插入新步骤或改顺序时用清单。 | [步骤写死，可变处传回调（DefaultRestClient）](P01-fixed-steps-with-callback.md) | [11 处](P01.md#步骤写死处理逻辑传回调) |
| **S08 可逆步骤梯** | 「任何一步失败，前面做过的都要退回去」、回滚、补偿、开通与注销倒着做一遍、启动失败不能留半套。<br>步骤事先列得全，每步能说清怎么撤；撤销清单在内存里就够。例子页讲的是组件启动，别的流程照它的做和撤销成对的表写。 | 附带动作失败不该推翻主结果时不要撤销；整件事在一个数据库事务里就交给事务；重启也不许丢时看 X15。 | [启动失败就停掉已启动的（DefaultLifecycleProcessor）](S08-lifecycle-rollback-on-failure.md) | 没有 |
| **借来用一下，当场就还（业务只写中间那步）**<br>属于 S09 作用域资源（Scope-bound Resource） | 取个连接查一下、发条消息、调一次外部会话，用完必须关掉；「加个锁处理完就放开」「不能让每个调用方自己记得关」「出错也不能漏还」。<br>资源在一个方法里借、同一个方法里还，业务只需要拿到手以后做什么。 | 只有一两处用、不涉及池和异常翻译：直接写 try-with-resources。资源要活到请求结束或停机时：看「边做边登记归还」「常驻组件」两行。 | [借来用一下当场就还（JdbcTemplate.execute）](S09-template-borrow-return.md) | [17 处](S09.md#借来用一下当场就还业务只写中间那步) |
| **一次操作里多处要用同一份资源**<br>属于 S09 作用域资源（Scope-bound Resource） | 「同一笔业务里几个方法要走同一个连接/会话」「内层调用别再开一个」「整个请求里用同一个」。<br>几层方法各自都会去取资源，但整次操作只该有一份，最外层结束时才还。 | 只有一个方法用：用上一行。跨线程的异步处理：绑在线程上的东西带不过去。 | [借来用一下当场就还（JdbcTemplate.execute）](S09-template-borrow-return.md) | [5 处](S09.md#一次操作里多处要用同一份资源) |
| **临时换掉身份或上下文，做完换回原来的**<br>属于 S09 作用域资源（Scope-bound Resource） | 「以某个租户/用户的身份跑一段」「这一步临时改只读/隔离级别/语言」「线程池里串了上一个请求的数据」「异步任务里拿不到当前租户」。<br>要还的不是一个外部资源，而是一个原值：线程变量、当前对象、连接设置。 | 要还的是锁、连接、文件这类东西：看「借来用一下」等另外几行。能把值当参数传下去时，就直接传参，不用换上下文。 | [临时换身份或上下文做完换回（FrameworkServlet）](S09-restore-previous-context.md) | [8 处](S09.md#临时换掉身份或上下文做完换回原来的) |
| **边做边登记归还，请求或会话结束时一起还**<br>属于 S09 作用域资源（Scope-bound Resource） | 「按订单里的商品逐个占库存」「过程中生成几个临时文件，结束时删掉」「会话断开时清理」；拿几个事先不知道。<br>资源在处理过程中陆续拿到，归还时机是某个范围结束，不是某一步。 | 步骤固定、每步撤销不一样：看 S08。进程级的常驻组件：看下一行。 | [请求结束时归还（AbstractRequestAttributes）](S09-request-destruction-callback.md) | [6 处](S09.md#边做边登记归还请求或会话结束时一起还) |
| **常驻组件建好就登记，停机按依赖倒序关**<br>属于 S09 作用域资源（Scope-bound Resource） | 「优雅停机」「先停消费者再关连接池」「应用下线时把注册过的都撤掉」。<br>进程里陆续建出一批要关的东西，彼此有依赖，活到应用停止。 | 资源只活一次请求：用上一行。 | [按依赖倒序销毁（DefaultSingletonBeanRegistry）](S09-destroy-in-dependency-order.md) | [4 处](S09.md#常驻组件建好就登记停机按依赖倒序关) |

## 需求里还带着别的事

- 后面的动作要等事务提交成功才做，回滚了就不做 → [事务提交后才发消息（`@TransactionalEventListener`）](../x11/S19-transactional-event-listener.md)
- 要通知好几方，一方出错不能连累别人 → [通知时一个出错不连累别人（ApplicationContextFailureProcessor）](../x12/S20-isolated-listeners.md)
- 某一步调外部偶尔超时，要隔一会儿再试 → [瞬时故障隔一会儿再试（RetryTemplate）](../x7/NEW-retry-with-backoff.md)
- 进程中途没了也要能接着做完 → [X15 恢复与对账：在 Spring Framework 里怎么写](../x15/README.md)
- 下一步取决于事件，能停在中间等外部结果 → [X08 状态机：在 Spring Framework 里怎么写](../x8/README.md)
- 边做边拿资源，拿几样事先说不准，结束时都要还 → [请求结束时归还（AbstractRequestAttributes）](../x5/S09-request-destruction-callback.md)
- 步骤固定，失败要按每步各自的撤销办法倒着退 → [启动失败就停掉已启动的（DefaultLifecycleProcessor）](../x5/S08-lifecycle-rollback-on-failure.md)
- 进程中途没了，占在外面的锁和额度也要能收回 → [X16 期限与心跳：在 Spring Framework 里怎么写](../x16/README.md)
- 归还失败了要隔一会儿再试 → [瞬时故障隔一会儿再试（RetryTemplate）](../x7/NEW-retry-with-backoff.md)

## 别和这些混

- 和 X06 先验后提交：已经做了再撤回来（补偿），用 X05；没确认之前不真做（预留），用 X06。
- 和 X08 状态机：每次都按同一个顺序走，用步骤链；下一步去哪儿取决于事件和条件，用状态机。
- 和 X09 数据流图：一次处理一个请求，用步骤链；成批的数据、要缓冲和并行，用数据流图。
- 和 X15 恢复与对账：X05 的撤销清单在内存里，进程中途没了就丢了；要扛得住重启，动手前把意图记到持久的地方，用 X15。
- 用一个方法还是登记成清单：步骤固定、都由自己写，一个方法顺序调用几个小方法就够；步骤会增减、别的模块要加、要按单跳过某几步、好几处会提前得出结论、要统一记录每步的结果，有一条才登记成清单（P01）。

## 证据：这个框架里的全部实例

共 103 处，1 处贴合。「贴合」是固定流程、扩展点、检查三样都对得上；「部分」是缺一样，或者写法不同。每条实例有一张卡，带逐字源码。

- [P01 MyLuncher 顺序步骤链](P01.md)：贴合 0，部分 63
- S08 可逆步骤梯（Reversible Step Ladder）：没有
- [S09 作用域资源（Scope-bound Resource）](S09.md)：贴合 1，部分 39

## 主要归在别处，但也用到它

- [改定义时的级联失效（registerBeanDefinition → resetBeanDefinition）](../x17/cases/Z01-11.md) `Z01-11` → X17/S39
- [自定义作用域 SPI（Scope / registerScope）](../x1/cases/Z01-16.md) `Z01-16` → X01/S02
- [属性访问器骨架（AbstractNestablePropertyAccessor / PropertyHandler）](../x1/cases/Z02-01.md) `Z02-01` → X01/S01
- [解析问题上报（ProblemReporter + ParseState）](../x1/cases/Z02-21.md) `Z02-21` → X01/S03
- [按 AdviceMode 在代理与织入两套实现间选（AdviceModeImportSelector）](../x1/cases/Z03-14.md) `Z03-14` → X01/S03
- [应用上下文关闭流程与 JVM 关闭钩子 close / doClose / registerShutdownHook](../x10/cases/Z04-02.md) `Z04-02` → X10/S15
- [Lifecycle 分级启动 DefaultLifecycleProcessor.startBeans](../x2/cases/Z04-10.md) `Z04-10` → X02/S32
- [运行环境探测选织入器 DefaultContextLoadTimeWeaver](../x1/cases/Z04-26.md) `Z04-26` → X01/S03
- [执行器的建立与停机模板 ExecutorConfigurationSupport](../x10/cases/Z06-04.md) `Z06-04` → X10/S15
- [@Scheduled 就地声明定时任务（ScheduledAnnotationBeanPostProcessor）](../x2/cases/Z06-11.md) `Z06-11` → X02/S32
- [MBean 导出的上线与下线流程 MBeanExporter](../x10/cases/Z08-02.md) `Z08-02` → X10/S15
- [目标源（TargetSource）](../x1/cases/Z09-09.md) `Z09-09` → X01/S01
- [调用上下文暴露（AopContext / ExposeInvocationInterceptor）](../x14/cases/Z09-19.md) `Z09-19` → X14/S31
- [调用记录发布与断言 RecordedInvocationsPublisher](../x12/cases/Z13-11.md) `Z13-11` → X12/S20
- [编译一次、之后复用的操作对象 RdbmsOperation / AbstractJdbcInsert / AbstractJdbcCall](../x10/cases/Z15-18.md) `Z15-18` → X10/S15
- [脚本初始化 DatabasePopulator / DataSourceInitializer](../x1/cases/Z15-26.md) `Z15-26` → X01/S01
- [LOB / XML 存取的数据库差异层 LobHandler / SqlXmlHandler（已弃用）](../x1/cases/Z15-30.md) `Z15-30` → X01/S01
- [JPA 方言 JpaDialect（事务钩子与 JDBC 连接借用）](../x1/cases/Z17-02.md) `Z17-02` → X01/S01
- [临时 EntityManager 随查询终结关闭（DeferredQueryInvocationHandler）](../x11/cases/Z17-10.md) `Z17-10` → X11/S19
- [扩展 EntityManager 加入事务（ExtendedEntityManagerCreator）](../x11/cases/Z17-11.md) `Z17-11` → X11/S19
- [ConnectionFactory 套层（DelegatingConnectionFactory 及子类）](../x12/cases/Z17-19.md) `Z17-19` → X12/S41
- [监听容器生命周期模板 AbstractJmsListeningContainer](../x10/cases/Z18-01.md) `Z18-01` → X10/S15
- [监听容器工厂 JmsListenerContainerFactory](../x1/cases/Z18-20.md) `Z18-20` → X01/S02
- [通道拦截链 ChannelInterceptor](../x12/cases/Z19-05.md) `Z19-05` → X12/S22
- [处理线程侧拦截 ExecutorChannelInterceptor / MessageHandlingRunnable](../x12/cases/Z19-06.md) `Z19-06` → X12/S22
- [握手拦截器链（HandshakeInterceptor / HandshakeInterceptorChain）](../x12/cases/Z20-21.md) `Z20-21` → X12/S22
- [Jackson ObjectMapper 的装配：模块发现、mixin、特性开关、处理器实例化与后置定制](../x2/cases/Z21-11.md) `Z21-11` → X02/S32
- [内置编解码器按类路径探测与具名槽位替换（BaseDefaultCodecs/DefaultCodecs）](../x1/cases/Z22-03.md) `Z22-03` → X01/S03
- [multipart 部分生成状态机（PartGenerator.State）](../x8/cases/Z22-10.md) `Z22-10` → X08/P02
- [阻塞请求只能执行一次的模板（client.AbstractClientHttpRequest）](../x14/cases/Z22-15.md) `Z22-15` → X14/S31
- [响应式请求的提交点与提交前动作（reactive.AbstractClientHttpRequest.doCommit/beforeCommit）](../x11/cases/Z22-16.md) `Z22-16` → X11/S19
- [响应体只能消费一次、取消后要排掉（AbstractClientHttpResponse.SingleSubscriberPublisher）](../x14/cases/Z22-17.md) `Z22-17` → X14/S31
- [客户端底层资源的启停与所有权（ReactorResourceFactory/JettyResourceFactory/JdkHttpClientResourceFactory）](../x10/cases/Z22-21.md) `Z22-21` → X10/S15
- [客户端请求观测约定（ClientRequestObservationConvention/ClientHttpObservationDocumentation）](../x1/cases/Z22-24.md) `Z22-24` → X01/S03
- [multipart 部分超过内存线转存磁盘（PartGenerator.switchToFile 与 DefaultParts.Content）](../x13/cases/Z22-25.md) `Z22-25` → X13/NEW
- [过滤器初始化参数绑定成 bean 属性（GenericFilterBean）](../x3/cases/Z23-02.md) `Z23-02` → X03/S28
- [组合过滤器的虚拟链（CompositeFilter）](../x12/cases/Z23-04.md) `Z23-04` → X12/S41
- [响应提交状态：提交后状态码和头不可改](../x8/cases/Z23-15.md) `Z23-15` → X08/P02
- [CORS 裁决（CorsProcessor + CorsConfiguration）](../x1/cases/Z23-22.md) `Z23-22` → X01/S01
- [ResponseErrorHandler 两段式错误判定（RestTemplate）](../x1/cases/Z24-03.md) `Z24-03` → X01/S01
- [HTTP 服务按组登记与代理注册（AbstractHttpServiceRegistrar / HttpServiceProxyRegistry）](../x2/cases/Z24-15.md) `Z24-15` → X02/S32
- [各类请求数据归一后绑定（WebDataBinder 及 Servlet/WebRequest/WebExchange 子类）](../x4/cases/Z24-25.md) `Z24-25` → X04/S07
- [异步处理拦截器链（Callable、DeferredResult ProcessingInterceptor）](../x12/cases/Z25-11.md) `Z25-11` → X12/S22
- [根上下文启动与关闭（ContextLoader、ContextLoaderListener）](../x10/cases/Z25-14.md) `Z25-14` → X10/S15
- [按名取值的参数声明 AbstractNamedValueArgumentResolver](../x3/cases/Z26-16.md) `Z26-16` → X03/S28
- [数据绑定器的建造与 @InitBinder](../x12/cases/Z26-22.md) `Z26-22` → X12/NEW
- [HandlerInterceptor 拦截链（HandlerExecutionChain + MappedInterceptor）](../x12/cases/Z28-07.md) `Z28-07` → X12/S22
- [请求体/响应体改写切面（RequestBodyAdvice / ResponseBodyAdvice）](../x12/cases/Z29-06.md) `Z29-06` → X12/NEW
- [测试执行监听器链（TestContextManager / TestExecutionListener）](../x12/cases/Z30-01.md) `Z30-01` → X12/S20
- [模拟请求构造流水线（RequestBuilder 与 RequestPostProcessor）](../x12/cases/Z31-05.md) `Z31-05` → X12/NEW
