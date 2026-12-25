# X05 步骤链与撤销：在 Spring Boot 里怎么写

[← 总览](../README.md) · [构形说明](../../../shapes/X05-steps-and-undo.md)

> 由 `tools/arch_build.py` 生成，不要手改。源码 `v4.2.1 @ 7d86639408f0`。

**回答的问题**：一件事要分好几步完成：步骤的顺序谁定？中途失败时已经做了的怎么办？

**一句话**：把一件事拆成有固定顺序的步骤，由框架挨个执行；需要回退时，每一步配一个撤销动作，框架按相反的顺序把已经做过的撤掉。业务只写每一步做什么、怎么撤。

**选之前先问自己**：步骤会不会由别处加进来？某一步失败时，做过的是照样算数、要退回去，还是只要把借的和临时造的清掉？这些清理是在本方法里、某个请求结束时，还是进程退出时做？

## 选写法

对上「需求里出现什么」那一列，就打开那一行的例子页，照它最后一节「照着写」写。

| 写法 | 需求里出现什么 | 别用的时候 | 照着写 | 这个框架里的实例 |
|---|---|---|---|---|
| **不用搭：一个方法顺序调用**<br>不搭框架 | 「先……再……最后」、固定就这几步、启动时做几件事、收到请求逐项校验。<br>默认写法。步骤固定，没有别处要加步骤。 | 要别处加步骤用清单；做过的必须退回去用 S08。 | [步骤固定就写一个方法，不搭框架（JavaMailSenderImpl）](../../spring/x5/P01-plain-sequence.md) | [8 处](P01.md#不用搭一个方法顺序调用) |
| **基础配置逐项追加，建的时候按固定次序落地**<br>属于 P01 MyLuncher 顺序步骤链 | 「给一份基础配置，各业务再改几项」「改自己的别影响别人」「默认值、平台设置、业务覆盖要有先后」。<br>同一份起点要派生出多个对象，设置项多，还允许使用者插回调。 | 只建一次、没人派生：直接写构造器。要执行的是一串动作：看阶段链。 | [不可变构建器，按固定次序落地（ThreadPoolTaskExecutorBuilder）](P01-immutable-builder.md) | [5 处](P01.md#基础配置逐项追加建的时候按固定次序落地) |
| **耗时阶段挨个跑，停在哪说清，临时物清掉**<br>属于 P01 MyLuncher 顺序步骤链 | 「打包、构建、发布分几段」「哪一段失败要能看出来」「半成品别留着」「已经传上去的要不要撤得说清」。<br>阶段固定且耗时，后段吃前段产物，失败就停，不逐步撤销。 | 每步要撤回用 S08；进程中途没了也要接着做完看 X15。 | [阶段挨个跑，停在哪说清，临时物必清（Lifecycle）](P01-stage-chain-with-cleanup.md) | [3 处](P01.md#耗时阶段挨个跑停在哪说清临时物清掉) |
| **步骤登记成清单逐个跑**<br>属于 P01 MyLuncher 顺序步骤链 | 「以后还会加环节」「装了哪个模块就多一步」「各模块各自登记自己的初始化」。<br>步骤个数和内容会变，加一步时不想改主流程。 | 几步就在一个类里、改代码即可增减时直接写一个方法。 | 这里的写法和那边一样，照 [spring 的例子页](../../../archs/spring/x5/P01-listed-steps.md) 写 | [1 处](P01.md#步骤登记成清单逐个跑) |
| **步骤写死，子类覆盖几步**<br>属于 P01 MyLuncher 顺序步骤链 | 「流程一样，只是某种类型的某一步不同」「不许改顺序」。<br>主干和顺序谁都不许改，少数几步按固定的几种类型不同。 | 几种差异要自由组合时传回调。 | 这里的写法和那边一样，照 [spring 的例子页](../../../archs/spring/x5/P01-fixed-steps-with-overrides.md) 写 | [13 处](P01.md#步骤写死子类覆盖几步) |
| **步骤写死，处理逻辑和定制回调传进来**<br>属于 P01 MyLuncher 顺序步骤链 | 「连接、发送、关闭都一样，处理每个场景不同」「在固定几个位置让业务插一手」。<br>主干固定，变化的部分由每次调用或装配时给。 | 调用方要插入新步骤或改顺序时用清单。 | 这里的写法和那边一样，照 [spring 的例子页](../../../archs/spring/x5/P01-fixed-steps-with-callback.md) 写 | [5 处](P01.md#步骤写死处理逻辑和定制回调传进来) |
| **S08 可逆步骤梯** | 「任何一步失败，前面做过的都要退回去」、回滚、补偿、启动失败不能留半套。<br>步骤事先列得全，每步能说清怎么撤，撤销清单在内存里就够。 | 附带动作失败不该推翻主结果时不要撤销；整件事在一个数据库事务里就交给事务；重启也不许丢看 X15。 | 这个框架里没有实例，照 [spring 的例子页](../../../archs/spring/x5/S08-lifecycle-rollback-on-failure.md) 写 | 没有 |
| **借来用一下，当场就还**<br>属于 S09 作用域资源（Scope-bound Resource） | 取个连接查一下、加个锁处理完就放开、「出错也不能漏还」、调用方忘了关也要收得回。<br>资源在一个方法里借、同一个方法里还。 | 只有一两处用：直接写 try-with-resources。 | 这里的写法和那边一样，照 [spring 的例子页](../../../archs/spring/x5/S09-template-borrow-return.md) 写 | [1 处](S09.md#借来用一下当场就还) |
| **一次操作里多处要用同一份资源**<br>属于 S09 作用域资源（Scope-bound Resource） | 「同一笔业务里几个方法走同一个连接/会话」「内层别再开一个」。<br>几层方法各自都会取资源，整次操作只该有一份，最外层结束才还。 | 只有一个方法用：用上一行。跨线程时绑在线程上的东西带不过去。 | 这个框架里没有实例，照 [spring 的例子页](../../../archs/spring/x5/S09-template-borrow-return.md) 写 | 没有 |
| **临时换掉设置或上下文，做完换回原来的**<br>属于 S09 作用域资源（Scope-bound Resource） | 「临时以某个租户身份跑」「这一段临时改开关、改输出、改缓存时长，跑完恢复」「测试别污染下一个」。<br>要还的是一个原值：全局属性、线程变量、类加载器、标准输出。 | 能当参数传就传参；要还的是锁、连接、文件看别的行。 | 这里的写法和那边一样，照 [spring 的例子页](../../../archs/spring/x5/S09-restore-previous-context.md) 写 | [4 处](S09.md#临时换掉设置或上下文做完换回原来的) |
| **边做边登记归还，范围结束时一起还**<br>属于 S09 作用域资源（Scope-bound Resource） | 「过程中开了几个流、建了临时目录，结束时一起收」「会话、用例结束时关掉」。<br>资源陆续拿到、个数运行时才定，归还时机是某个对象或请求结束。 | 步骤固定、撤销各不相同看 S08；活到进程退出看最后一行。 | 这里的写法和那边一样，照 [spring 的例子页](../../../archs/spring/x5/S09-request-destruction-callback.md) 写 | [3 处](S09.md#边做边登记归还范围结束时一起还) |
| **一次任务造出的临时物，成败都删**<br>属于 S09 作用域资源（Scope-bound Resource） | 「跑一次任务会建容器、目录、半成品文件，成败都不能留下」。<br>临时物跟着一次任务走，清理失败不能盖住任务本身的错。 | 只有一个文件：try-finally 就够。 | [阶段挨个跑，停在哪说清，临时物必清（Lifecycle）](P01-stage-chain-with-cleanup.md) | [1 处](S09.md#一次任务造出的临时物成败都删) |
| **进程退出时按先后做完登记的收尾**<br>属于 S09 作用域资源（Scope-bound Resource） | 「优雅停机」「停服时先停接单、发完队列、再关连接池、最后刷日志」「发布重启别丢手里的活」。<br>多处各自登记退出动作，要有先后、只做一次、有总期限；没排空时不关共用资源。 | 资源只活一次请求：用上面几行。进程被强杀时不会跑，占在外面的东西看 X16。 | [进程退出时把收尾做完（SpringApplicationShutdownHook）](S09-process-shutdown-hook.md)<br>另见 [按依赖倒序销毁（DefaultSingletonBeanRegistry）](../../spring/x5/S09-destroy-in-dependency-order.md) | [1 处](S09.md#进程退出时按先后做完登记的收尾) |

## 需求里还带着别的事

- 手里有从消息队列取的消息要做完再退 → [消费者停机：先停取，做完再确认（自己写的例子）](../../own/x10/S16-consumer-shutdown.md)
- 要跑很久才能做完、怕中途宕机，重启后得接着做 → [X15 恢复与对账：在 Spring Boot 里怎么写](../x15/README.md)
- 某一步调外部偶尔超时，要隔一会儿再试 → [瞬时故障隔一会儿再试（RetryTemplate）](../../spring/x7/NEW-retry-with-backoff.md)
- 停机时要先不接新的、等手上的做完 → [发布时老请求别断：停收、等完、到点强停（GracefulShutdown）](../x10/S15-graceful-shutdown.md)
- 配置改了要热换，建好校验过才生效 → [X06 先验后提交：在 Spring Boot 里怎么写](../x6/README.md)
- 要通知好几方，一方出错不能连累别人 → [通知时一个出错不连累别人（ApplicationContextFailureProcessor）](../../spring/x12/S20-isolated-listeners.md)

## 别和这些混

- 和 X06 先验后提交：已经做了再撤回来（补偿），用 X05；没确认之前不真做（预留），用 X06。
- 和 X08 状态机：每次都按同一个顺序走，用步骤链；下一步去哪儿取决于事件和条件，用状态机。
- 和 X09 数据流图：一次处理一个请求，用步骤链；成批的数据、要缓冲和并行，用数据流图。
- 和 X15 恢复与对账：X05 的撤销清单在内存里，进程中途没了就丢了；要扛得住重启，动手前把意图记到持久的地方，用 X15。
- 用一个方法还是登记成清单：步骤固定、都由自己写，一个方法顺序调用几个小方法就够；步骤会增减、别的模块要加、要按单跳过某几步、好几处会提前得出结论、要统一记录每步的结果，有一条才登记成清单（P01）。

## 证据：这个框架里的全部实例

共 45 处，0 处贴合。「贴合」是固定流程、扩展点、检查三样都对得上；「部分」是缺一样，或者写法不同。每条实例有一张卡，带逐字源码。

- [P01 MyLuncher 顺序步骤链](P01.md)：贴合 0，部分 35
- S08 可逆步骤梯（Reversible Step Ladder）：没有
- [S09 作用域资源（Scope-bound Resource）](S09.md)：贴合 0，部分 10

## 主要归在别处，但也用到它

- [配置数据分阶段处理，全部检查完才写进环境（ConfigDataEnvironment.processAndApply）](../x6/cases/Z02-01.md) `Z02-01` → X06/S11
- [日志配置文件的来源逐级回退（AbstractLoggingSystem）](../x1/cases/Z04-04.md) `Z04-04` → X01/S04
- [条件判断的共同骨架（SpringBootCondition 与各 @ConditionalOnXxx）](../x12/cases/Z06-09.md) `Z06-09` → X12/S22
- [连接工厂基类按连接名认领来源（DockerComposeConnectionDetailsFactory、ContainerConnectionDetailsFactory）](../x1/cases/Z07-02.md) `Z07-02` → X01/S02
- [数据仓库自动配置基类（AbstractRepositoryConfigurationSourceSupport）](../x1/cases/Z07-18.md) `Z07-18` → X01/S01
- [切片过滤规则：显式包含、默认包含、显式排除（AnnotationCustomizableTypeExcludeFilter）](../x3/cases/Z08-08.md) `Z08-08` → X03/S23
- [注解处理器从属性类生成配置元数据（ConfigurationMetadataAnnotationProcessor）](../x3/cases/Z09-01.md) `Z09-01` → X03/S30
- [属性描述符契约 PropertyDescriptor（JavaBean、Lombok、构造参数、record 各一份实现）](../x1/cases/Z09-02.md) `Z09-02` → X01/S01
- [命令选项声明与解析 OptionHandler](../x3/cases/Z09-16.md) `Z09-16` → X03/S28
- [PropertiesLauncher 的配置来源与优先顺序](../x1/cases/Z10-06.md) `Z10-06` → X01/S04
- [导出镜像的两种包格式翻成统一的层归档（ExportedImageTar）](../x4/cases/Z11-28.md) `Z11-28` → X04/S07
- [LiveReload 连接登记与广播 LiveReloadServer](../x12/cases/Z13-16.md) `Z13-16` → X12/S20
- [端点就地声明与发现（@Endpoint + EndpointDiscoverer / EndpointsSupplier）](../x2/cases/Z14-01.md) `Z14-01` → X02/S32
- [信息贡献者的收集与合并 InfoContributor / Info.Builder](../x12/cases/Z15-07.md) `Z15-07` → X12/NEW
- [健康指示器接口与检查模板（HealthIndicator / AbstractHealthIndicator 及响应式版）](../x1/cases/Z16-02.md) `Z16-02` → X01/S01
- [容器关闭时统一摘下并关闭登记器（MeterRegistryCloser）](../x10/cases/Z17-08.md) `Z17-08` → X10/S15
- [观测登记器装配 ObservationRegistryPostProcessor / ObservationRegistryConfigurer](../x2/cases/Z18-01.md) `Z18-01` → X02/S32
- [Tomcat 连接器先摘下、启动成功后才挂回；启动失败清理](../x10/cases/Z19-05.md) `Z19-05` → X10/S15
- [Tomcat 定制接口与固定装配次序（连接器、协议处理器、上下文、服务器）](../x12/cases/Z19-08.md) `Z19-08` → X12/S43
- [中立设置 HttpClientSettings 翻译成各家参数（各 XxxClientHttpRequestFactoryBuilder / XxxHttpClientBuilder）](../x4/cases/Z22-02.md) `Z22-02` → X04/S07
- [HTTP 服务客户端按分组配置（PropertiesRestClient/WebClientHttpServiceGroupConfigurer + HttpServiceClientProperties）](../x3/cases/Z22-08.md) `Z22-08` → X03/NEW
- [首个请求时才从应用上下文取依赖的请求匹配器模板（ApplicationContextRequestMatcher / ApplicationContextServerWebExchangeMatcher）](../x17/cases/Z23-03.md) `Z23-03` → X17/S38
- [连接信息压到已建连接池上（JdbcConnectionDetailsBeanPostProcessor）](../x4/cases/Z24-06.md) `Z24-06` → X04/S07
- [迁移工具用哪个数据源（Flyway、Liquibase 的 getMigrationDataSource）](../x1/cases/Z25-01.md) `Z25-01` → X01/S04
- [Quartz 端点按触发器类型选描述器（TriggerDescriptor.DESCRIBERS）](../x1/cases/Z25-14.md) `Z25-14` → X01/S02
- [内嵌 Artemis 代理的装配与启动（目的地收集、定制器、先于连接工厂拉起）](../x2/cases/Z26-05.md) `Z26-05` → X02/S32
