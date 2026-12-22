# 对不上任何构形的机制

[← 总览](README.md)

> 由 `tools/arch_build.py` 生成，不要手改。源码 `v7.1.1 @ e800fef56002`。

共 51 处。多数是写死的规则或单个协定，不必勉强套构形；反复出现的主题列在前面，等更多框架的证据再决定要不要立新构形。

## 反复出现的主题

| 主题 | 怎么认 | 证据 |
|---|---|---|
| **对外部输入的安全缺省与净化** | 这条是否在框架边界上固定地拦掉或关掉外部输入里的危险部分（XML 外部实体、路径穿越），而没有可选的实现、也没有表？两条证据，分属 spring-web/core 与 spring-webmvc/webflux；都靠各处手写调用，漏写无人发现。 | `Z21-17`、`Z28-23` |
| **按用户方法签名的约定决定框架行为** | 框架是否只看使用者方法的参数名、类型、位置或返回类型，就决定怎么喂参数、抛不抛错、在哪个线程跑？ | `Z09-14`、`Z25-27`、`Z26-26` |
| **固定接口之外捎带上下文** | 这个值是不是不进方法签名或只塞进一个无类型口袋，靠线程变量或 hints 传到深处，且放错、忘清都没人查？ | `Z04-24`、`Z07-08`、`Z21-04` |
| **会话级互斥靠约定的锁对象** | 是否由框架给出一个按会话取的锁对象、要求需要串行的代码自己 synchronized？证据偏弱：对不上的条目里只有 Z25-42，另一处（spring-messaging 的 SimpAttributes）是 Z20-19 里的一个环节。 | `Z25-42`、`Z20-19` |

## 清单

| 机制 | 解决什么 | 为什么对不上 | 位置 |
|---|---|---|---|
| **全局开关的统一读取（SpringProperties）** `R24+1` | 框架各模块的 JVM 级开关要能用系统属性设，也能用类路径上的 spring.properties 设。 | 最接近 C13 分层覆盖的参数来源（两层、固定优先级）；没有表驱动引擎或多家实现，17 个构形对不上。账本原记 none:UTIL。 | `SpringProperties.java:95`、`SpringProperties.java:99`、`CandidateComponentsIndexLoader.java:52` |
| **单例提前暴露解开循环引用（singletonFactories / getEarlyBeanReference）** `Z01-02` | 两个单例互相引用时，让对方先拿到尚未装配完的引用。 | 都不接近。沾边的是 X10/S15，但这里是故意让半成品先露面；C06 惰性物化问的是首次访问才填充，也不是一回事。 | `AbstractAutowireCapableBeanFactory.java:583`、`DefaultSingletonBeanRegistry.java:215`、`AbstractAutowireCapableBeanFactory.java:957` |
| **父子工厂逐级查找** `Z01-32` | 子容器找不到时问父容器，本地同名遮住父级。 | AbstractBeanFactory.java:268-281 与 DefaultListableBeanFactory.java:550-560 只是本地没有就交给唯一的父工厂，固定两级委托。 统一尺度：没有一组可增减、由引擎按序问的认领者，移出认领链。 | `AbstractBeanFactory.java:269`、`AbstractBeanFactory.java:273`、`DefaultListableBeanFactory.java:552` |
| **类型转换的认领顺序（TypeConverterDelegate）** `Z02-04` | 一个值要转成目标类型时，几种转换办法按固定优先级挨个试。 | TypeConverterDelegate.java:113-117、144-147、235-240 把自定义编辑器、ConversionService、默认编辑器这几个来源的先后写死在方法里。 统一尺度：没有一组可增减、由引擎按序问的认领者，移出认领链。 | `TypeConverterDelegate.java:103`、`TypeConverterDelegate.java:330`、`BeanUtils.java:541` |
| **配置成员认领标记（externallyManaged*）** `Z02-09` | 多个注解处理器可能看到同一个字段或生命周期方法，保证只有一个处理它。 | InjectionMetadata.java:120-122、InitDestroyAnnotationBeanPostProcessor.java:354-356 只是「没登记过才登记」的去重标记；后处理器虽可增减，但没有引擎挨个问它们，也没有无人认领这回事。 统一尺度：没有一组可增减、由引擎按序问的认领者，移出认领链。 | `InjectionMetadata.java:121`、`InitDestroyAnnotationBeanPostProcessor.java:355`、`RootBeanDefinition.java:459` |
| **XML 默认值逐层继承（<beans> 的 default-*）** `Z02-30` | 一份文件或一段嵌套 <beans> 统一设默认值，单个 <bean> 只写与默认不同的。 | BeanDefinitionParserDelegate:309-322 是 default-* 属性没写就取外层、再取内置值的逐项回落。解决的是默认值就近取哪一层，不是「一批元素一行一个」，固定流程和扩展点都对不上任何变体。 | `BeanDefinitionParserDelegate.java:309`、`DefaultBeanDefinitionDocumentReader.java:142`、`ParserContext.java:76` |
| **内置注解后处理器按固定名装配（AnnotationConfigUtils.registerAnnotationConfigProcessors）** `Z03-04` | 让各种入口（注解上下文、扫描、XML annotation-config）装上同一套注解处理器。 | AnnotationConfigUtils:147-161 起是一个方法里手写的几段「名字不存在才登记」，清单集中手写，没有部件声明、收集或重试；唯一的口子是用同名定义顶替。问题和扩展点都对不上 X02。 | `AnnotationConfigUtils.java:132`、`AnnotationConfigUtils.java:147`、`AnnotationConfigUtils.java:59` |
| **配置类 CGLIB 增强：@Bean 方法互调改为向容器要（ConfigurationClassEnhancer）** `Z03-17` | 配置类里直接调另一个 @Bean 方法，拿到的仍是容器管的那个实例。 | ConfigurationClassEnhancer.java:381-432 是框架写死的唯一一层子类代理（调工厂方法时 invokeSuper，否则 getBean），没有给别人接进来的位置，也不能再叠层。 | `ConfigurationClassEnhancer.java:95`、`ConfigurationClassEnhancer.java:384`、`ConfigurationClassEnhancer.java:431` |
| **解析期策略对象的受限实例化（ParserStrategyUtils）** `Z03-20` | 容器还没建好时就要创建选择器、注册器、分组、过滤器，它们能拿到的东西必须限定。 | 都不接近：是容器未就绪时的一段受限依赖注入，总表里没有问「扩展对象能拿到什么」的候选。 | `ParserStrategyUtils.java:45`、`ParserStrategyUtils.java:107`、`ConfigurationClassParser.java:587` |
| **消息查找的逐级回落（多代码、多基名、公共消息、父消息源、默认值）** `Z04-21` | 一个消息可能在几处，按固定次序挨个找，都没有给统一结果。 | AbstractMessageSource.java:159-175、233-238 是代码、公共消息、父源、默认值的固定层级回落；能增减的是基名和代码这些数据。 统一尺度：没有一组可增减、由引擎按序问的认领者，移出认领链。 | `AbstractMessageSource.java:159`、`AbstractMessageSource.java:238`、`AbstractMessageSource.java:170` |
| **线程绑定的地区与时区上下文 LocaleContextHolder** `Z04-24` | 请求链上任何地方要拿当前语言和时区而不逐层传参。 | 都不接近：没有登记归还（非 S09），没有调用前提检查（非 S31）。 | `LocaleContextHolder.java:103`、`LocaleContextHolder.java:126`、`LocaleContext.java:30` |
| **运行环境探测选织入器 DefaultContextLoadTimeWeaver** `Z04-26` | 使用者不知道自己在哪种容器里，框架挨个认。 | DefaultContextLoadTimeWeaver.java:70-84、98-104 是写死的 if-else 环境探测，95 行只能整体覆盖一步。 统一尺度：没有一组可增减、由引擎按序问的认领者，移出认领链。 | `DefaultContextLoadTimeWeaver.java:95`、`DefaultContextLoadTimeWeaver.java:70`、`DefaultContextLoadTimeWeaver.java:83` |
| **按方法名约定的转换（ObjectToObjectConverter / IdToEntityConverter）** `Z07-07` | 目标类型自带转换办法时不用写转换器：框架按约定的方法名或构造器找。 | ObjectToObjectConverter.java:131-137 按写死顺序反射找 toXxx、静态工厂、构造器，没有登记的认领者。 统一尺度：没有一组可增减、由引擎按序问的认领者，移出认领链。 | `ObjectToObjectConverter.java:131`、`ObjectToObjectConverter.java:133`、`ObjectToObjectConverter.java:177` |
| **线程绑定的日期时间上下文（DateTimeContextHolder）** `Z07-08` | 让当前线程的历法、时区设置在解析和打印日期时生效，而不改共享的 DateTimeFormatter。 | 都不接近：沿线程隐式传参数，同 Z04-24。 | `DateTimeContextHolder.java:68`、`DateTimeContextHolder.java:44`、`TemporalAccessorPrinter.java:39` |
| **远程 MBean 客户端代理 MBeanClientInterceptor** `Z08-10` | 把远程 MBean 当本地接口调用。 | 最接近 C12（把处理交给进程外实现），但 C12 是引擎在自己决定不了时上抛请求，这里只是单一后端的远程代理。 | `MBeanClientInterceptor.java:389`、`MBeanClientInterceptor.java:465`、`MBeanProxyFactoryBean.java:87` |
| **引介（IntroductionAdvisor / IntroductionInterceptor）** `Z09-12` | 给现有对象在代理上追加接口，实现放在别处。 | 都不接近。拦截器本身挂在 S41 的链上（Z09-01），但「给对象追加新接口」不是套同一接口。 | `DelegatingIntroductionInterceptor.java:93`、`DelegatingIntroductionInterceptor.java:94`、`IntroductionAdvisor.java:21` |
| **通知方法的参数绑定约定（AbstractAspectJAdvice）** `Z09-14` | 把连接点、返回值、异常和切点绑定的变量传给使用者写的通知方法。 | 都不接近：是「按约定给用户方法喂参数」，只有参数名发现器可换。 | `AbstractAspectJAdvice.java:363`、`AbstractAspectJAdvice.java:545`、`AbstractAspectJAdvice.java:612` |
| **唯一自动代理创建器的要求合并（AopConfigUtils）** `Z09-18` | 多个功能都要自动代理，容器里只能有一个创建器，取能力最高的。 | 多方提要求、只升不降取最高档；档位写死，没有额度也没有撤销。最接近 X13/S25，但管的不是资源。 | `AopConfigUtils.java:108`、`AopConfigUtils.java:49`、`AopConfigUtils.java:86` |
| **挂起函数到 Publisher 的桥接（CoroutinesUtils.invokeSuspendingFunction）** `Z10-09` | 让 Java 侧的分发代码像调普通响应式方法一样调 Kotlin suspend 函数。 | CoroutinesUtils.java:107-160 是把 Kotlin suspend 一种调用方式转成 Publisher 的静态方法，只有一方、没有接新翻译器的位置，够不上中立中间表示。 | `CoroutinesUtils.java:107`、`CoroutinesUtils.java:143`、`CoroutinesUtils.java:70` |
| **资源代理解包成同一个钥匙（InfrastructureProxy）** `Z10-15` | 同一资源有时拿到代理、有时拿到真身，按钥匙绑定和查找时要当成一个。 | InfrastructureProxy 只有 getWrappedObject()，TransactionSynchronizationUtils.java:56 用它把代理解成真身做钥匙。抹平的是对象身份，不是格式、能力或版本。 | `InfrastructureProxy.java:30`、`TransactionSynchronizationUtils.java:40`、`LocalSessionFactoryBuilder.java:371` |
| **名字别名登记表（AliasRegistry、SimpleAliasRegistry）** `Z10-23` | 一个对象可有多个名字，别名可以链式指向，最终归到一个规范名。 | 都不接近：是一张带一致性规则的名字映射。 | `SimpleAliasRegistry.java:46`、`SimpleAliasRegistry.java:201`、`SimpleAliasRegistry.java:214` |
| **Profile 选择与表达式：AbstractEnvironment、Profiles、ProfilesParser** `Z11-03` | 由配置决定哪一批定义生效：激活集、默认集，以及带 ! & \| 和括号的条件表达式。 | AbstractEnvironment.java:396-400 是对激活集做谓词判断，ProfilesParser.java:36 解析布尔表达式；可同时激活多个，没有「多套算法选一套」的接口和实现。它是条件装配(Z03-10)里 ProfileCondition 用的求值器。 | `AbstractEnvironment.java:261`、`AbstractEnvironment.java:396`、`ProfilesParser.java:36` |
| **占位符递归替换 PropertyPlaceholderHelper / PlaceholderResolver** `Z12-06` | 把字符串里的 ${名字:默认值} 换成实际值，支持嵌套、转义，并拦住循环引用。这套写法（嵌套、缺省值、转义）是框架各处配置字符串共用的约定。 | 最接近 X01/S01（单方法回调），但主体是嵌套解析算法，问的不是多家怎么接、怎么选。 | `PlaceholderParser.java:109`、`PlaceholderParser.java:351`、`PropertyPlaceholderHelper.java:93` |
| **空值与调用契约注解（JSpecify @NullMarked、@Contract、@CheckReturnValue）** `Z12-11` | 哪些值可为 null、什么参数下必定抛异常、返回值必须使用，写成声明供静态检查。 | @NullMarked、lang/Contract.java:69、lang/CheckReturnValue.java:33 是声明，gradle/spring-module.gradle:9 用 io.spring.nullability 插件接检查，形式上像 S31，但约束的是值和返回值用法，和事务、锁、线程这类场合无关（X14 页「别用错」：查代码有没有放在对的地方调用）。 | `package-info.java:5`、`Contract.java:69`、`Assert.java:66` |
| **StAX 与 SAX 桥接模板 AbstractStaxHandler / AbstractStaxXMLReader** `Z12-12` | JAXP 转换等只认 SAX 的 Source/Result，要把 StAX 的读写器接进去。 | AbstractStaxHandler.java:32、AbstractStaxXMLReader.java:36 都是包私有，只接 StAX 一族、翻成 JDK 的 SAX；一方对一方且外人接不进来，是单纯适配器。 | `AbstractStaxHandler.java:72`、`AbstractStaxHandler.java:243`、`AbstractStaxXMLReader.java:164` |
| **运行时提示登记簿 RuntimeHints 与原生配置写出** `Z13-02` | 把来自各处的反射、资源、代理、JNI 需求汇成一份与输出格式无关的登记簿，最后翻译成 GraalVM 的 reachability-metadata.json。 | 最接近 X03/S30（一份清单生成产物），但清单是代码运行中累加出来的，不是写一次的表。 | `RuntimeHints.java:23`、`ReflectionHints.java:88`、`ConditionalHint.java:37` |
| **运算符重载 OperatorOverloader** `Z14-06` | 让算术运算符能用在内置类型之外的对象上。 | ExpressionState.java:219-228 只有一个 overloader 位置：内置类型、重载器、报错三段固定。 统一尺度：没有一组可增减、由引擎按序问的认领者，移出认领链。 | `ExpressionState.java:220`、`ExpressionState.java:228`、`OperatorOverloader.java:30` |
| **错误码表 SpelMessage（异常携带码与插值参数）** `Z14-15` | 每种解析和求值错误有固定编号，调用方和测试按编号判断，不比字符串。 | SpelMessage:31 起是带编号和文案的枚举，只在 332-340 自己格式化；没有从它展开的第二份清单。规格卡写明只在一处使用的清单只是枚举，不是 S30。 | `SpelMessage.java:31`、`SpelMessage.java:332`、`SpelEvaluationException.java:67` |
| **共享 EntityManager / Session 代理（SharedEntityManagerCreator、SharedSessionCreator）** `Z17-09` | 让单例里能注入一个线程安全的 EntityManager/Session，实际对象按当前事务路由。 | SharedEntityManagerCreator.java:307-400 是框架写死的一个动态代理（固定拦若干方法，其余每次现取事务内目标），使用者没有接进来的位置，不能叠层。 | `SharedEntityManagerCreator.java:307`、`SharedEntityManagerCreator.java:360`、`SharedEntityManagerCreator.java:389` |
| **Hibernate 组件由容器创建并回退（SpringBeanContainer）** `Z17-25` | Hibernate 要实例化监听器、转换器等组件时交给 Spring，好让它们能注入依赖。 | SpringBeanContainer.java:140-207 只有 Spring 与 Hibernate fallbackProducer 两方，失败回退（206-207 行）。 统一尺度：没有一组可增减、由引擎按序问的认领者，移出认领链。 | `SpringBeanContainer.java:94`、`SpringBeanContainer.java:207`、`SpringBeanContainer.java:179` |
| **消费者动态伸缩 scheduleNewInvokerIfAppropriate** `Z18-04` | 按忙闲在 concurrentConsumers 与 maxConcurrentConsumers 之间增减消费任务。 | 最接近 X13（S27 按水位控制），但这里不拒绝也不让上游停，只增减工人；总表候选没有问并发数伸缩的。 | `DefaultMessageListenerContainer.java:969`、`DefaultMessageListenerContainer.java:994`、`DefaultMessageListenerContainer.java:357` |
| **用户目的地改写（UserDestinationMessageHandler / UserDestinationResolver）** `Z20-16` | 把 /user/... 这类逻辑地址改写成每个会话独有的真实目的地，发给客户端时再换回原地址；多机时解析不到的广播给别的服务器 | 都不接近：按用户名寻址的改写与还原。 | `UserDestinationMessageHandler.java:202`、`UserDestinationMessageHandler.java:220`、`UserDestinationResolver.java:29` |
| **读写提示 hints（JsonView、FilterProvider、KType）** `Z21-04` | 单次调用要改序列化行为（只输出某个视图、套过滤器），而转换器是共享单例，参数得随调用带进去。 | 都不接近：S29 讲版本间只增不改的数据结构，这里是单次调用的无类型附加参数。 | `AbstractJacksonHttpMessageConverter.java:79`、`AbstractJacksonHttpMessageConverter.java:405`、`SmartHttpMessageConverter.java:64` |
| **XML 解析默认禁用 DTD 和外部实体** `Z21-17` | 请求体里的 XML 来自外部，DTD 和外部实体会带来 XXE 和实体膨胀攻击。 | 都不接近：对外部输入的安全缺省。C02 读入即校验要求校验绑定在类型上、不过就不能用，这里只是解析器开关，且各处重复写、无人检查。 | `StaxUtils.java:66`、`SourceHttpMessageConverter.java:199`、`Jaxb2RootElementHttpMessageConverter.java:181` |
| **容器过滤器代理到 Spring bean（DelegatingFilterProxy）** `Z23-03` | Servlet 容器里注册的是代理，真正干活的过滤器是应用上下文里的 bean。 | DelegatingFilterProxy.java:240-261、:321-328 只按一个部署时写死的 bean 名懒取一次再转发，没有按请求选哪一家；也不在同一接口上层层加行为。 | `DelegatingFilterProxy.java:236`、`DelegatingFilterProxy.java:251`、`DelegatingFilterProxy.java:324` |
| **按键查媒体类型的策略模板（AbstractMappingContentNegotiationStrategy）** `Z24-19` | 从请求里取一个键（如扩展名、format 参数），查键到媒体类型的表。 | AbstractMappingContentNegotiationStrategy.java:97-111 是“按键查表，命中/未命中各一个钩子”的分支查找，不是分步做事。 | `AbstractMappingContentNegotiationStrategy.java:97`、`AbstractMappingContentNegotiationStrategy.java:119`、`ParameterContentNegotiationStrategy.java:56` |
| **占位属性源先占优先级、后填内容（StandardServletEnvironment）** `Z25-18` | 环境建立时 Servlet 对象还没有，但优先级要先定。 | StandardServletEnvironment:99-100 放两个占位源，WebApplicationContextUtils:285-290 拿到对象后原位替换一次。没有部件声明、收集、重试或到齐聚合，只是保住属性源优先级的一处固定写法。 | `StandardServletEnvironment.java:99`、`StandardServletEnvironment.java:109`、`WebApplicationContextUtils.java:285` |
| **容器自建对象按约定名或类型委托给 Spring Bean（HttpRequestHandlerServlet、JSF 代理、MultipartFilter）** `Z25-19` | Servlet、JSF 自己实例化的对象，把活交给上下文里的 Bean。 | HttpRequestHandlerServlet.java:42-43 按 servlet 名取一个 bean 再转调；DelegatingPhaseListenerMulticaster.java:82-84 是向全部监听器广播。都不是按请求查表选实现。 | `HttpRequestHandlerServlet.java:43`、`DelegatingNavigationHandlerProxy.java:121`、`DelegatingPhaseListenerMulticaster.java:84` |
| **绑定错误交接约定（紧跟的 Errors 参数）** `Z25-27` | 校验失败时是抛异常还是交给方法自己处理。 | 都不接近：用参数位置声明「错误我自己处理」。 | `ModelAttributeMethodProcessor.java:269`、`ErrorsMethodArgumentResolver.java:51`、`HandlerMethodValidator.java:88` |
| **会话互斥锁约定（WebUtils.getSessionMutex、HttpSessionMutexListener）** `Z25-42` | 同一会话的并发请求要排队时，大家锁同一个对象。 | 都不接近：总表没有管并发互斥的候选（C10 阶段准入管的是阶段推进，不是这个）。 | `WebUtils.java:424`、`HttpSessionMutexListener.java:38`、`SessionScope.java:45` |
| **阻塞方法切到独立执行器 BlockingExecutionConfigurer** `Z26-26` | 返回值不是响应式类型的控制器方法不能占事件循环线程。 | 最接近 X14/S31（线程场合），但这里是框架自己按返回类型改派线程，不是声明并检查调用前提。 | `BlockingExecutionConfigurer.java:34`、`RequestMappingHandlerAdapter.java:224`、`RequestMappingHandlerAdapter.java:267` |
| **CORS 装配（合并全局与处理器级配置，插到拦截链首；预检单独处理）** `Z28-04` | 跨域规则可以全局配、也可以跟着处理器声明，统一在进业务之前检查。 | AbstractHandlerMapping.java:566-575、752-757 只是合并两级 CORS 配置后把框架自己的一个拦截器插到链首，没有别人接进来的新位置；拦截链本身是 Z28-07，裁决者是 Z23-22。 | `AbstractHandlerMapping.java:570`、`AbstractHandlerMapping.java:744`、`AbstractHandlerMapping.java:779` |
| **静态资源路径安全校验（ResourceHandlerUtils / PathResourceResolver）** `Z28-23` | 防止用路径穿越读到资源目录以外的文件。 | 最接近 C02 读入即校验（用之前必经校验），但校验不绑定在类型上，是请求路径上的手写关卡；17 个构形没有「边界输入净化」。 | `ResourceHandlerUtils.java:157`、`ResourceHandlerUtils.java:75`、`PathResourceResolver.java:185` |
| **FlashMap 跨重定向一次性传值（AbstractFlashMapManager）** `Z28-24` | 重定向前存的属性，在下一个匹配的请求里取到一次后删除。 | 最接近 X11/S19（记一笔到固定点处理），但传的是给下一个请求的数据，没有要兑现的动作。 | `AbstractFlashMapManager.java:91`、`AbstractFlashMapManager.java:199`、`AbstractFlashMapManager.java:235` |
| **模板引擎配置对象按类型查找（FreeMarkerConfig / GroovyMarkupConfig / ScriptTemplateConfig）** `Z29-19` | 视图实例很多，引擎配置只应有一份；视图自己去容器里按类型拿。 | FreeMarkerView.java:225-232、GroovyMarkupView.java:79-85 只是按类型找唯一的配置 bean，取引擎和设置；没有在多套算法里选一套，属于依赖查找。 | `FreeMarkerView.java:225`、`GroovyMarkupView.java:79`、`ScriptTemplateView.java:357` |
| **分层测试注解的查找与继承合并（TestContextAnnotationUtils / @NestedTestConfiguration）** `Z30-09` | 配置注解可以写在父类、接口、组合注解和外层类上，各类注解要按同一套规矩决定继承还是覆盖。 | 都不接近；C13 分层覆盖的参数来源只沾一点，C13 是固定来源逐层覆盖，这里是沿类层级找注解。 | `TestContextAnnotationUtils.java:272`、`TestContextAnnotationUtils.java:548`、`ActiveProfilesUtils.java:107` |
| **委派加载器认领资源（AbstractDelegatingSmartContextLoader）** `Z30-12` | 使用者不指明是 XML 还是配置类时，由框架判断交给哪个加载器。 | AbstractDelegatingSmartContextLoader.java:296-311 candidates 是写死的两元素数组，不能增减。 统一尺度：没有一组可增减、由引擎按序问的认领者，移出认领链。 | `AbstractDelegatingSmartContextLoader.java:296`、`AbstractDelegatingSmartContextLoader.java:311`、`AbstractDelegatingSmartContextLoader.java:78` |
| **查找测试用的事务管理器和数据源（TestContextTransactionUtils）** `Z30-26` | 上下文里可能有多个事务管理器或数据源，要定出一个。 | TestContextTransactionUtils.java 的 retrieveTransactionManager 按名字、Configurer、唯一、类型、默认名固定回落。 统一尺度：没有一组可增减、由引擎按序问的认领者，移出认领链。 | `TestContextTransactionUtils.java:170`、`TestContextTransactionUtils.java:199`、`SqlScriptsTestExecutionListener.java:328` |
| **构建期记、运行期读的属性仓（AotTestAttributes）** `Z30-34` | 构建期算出的小结论要带到运行期。 | 都不接近：构建期到运行期传值的键值表。 | `DefaultAotTestAttributes.java:33`、`DefaultAotTestAttributes.java:35`、`AotTestAttributesCodeGenerator.java:83` |
| **期望次数账本与事后核对（expect / verify）** `Z31-02` | 先声明“期望哪些请求、各几次”，调用过程中记账，测试末尾统一核对有没有漏掉或出过错的请求。 | 最接近 X11/S19，但没有框架掌握的安全点；是测试替身的记账验收。 | `AbstractRequestExpectationManager.java:84`、`AbstractRequestExpectationManager.java:138`、`DefaultRequestExpectation.java:98` |
| **客户端交换录制（WiretapConnector / WiretapInterceptor）** `Z31-15` | 断言要看实际发出和收到的内容，而请求体、响应体只流过一次。 | WiretapConnector.java:61-83 是测试客户端写死装上的一层旁路记录，不开放登记、不叠层，别的模块没有接进来的位置。 | `WiretapConnector.java:60`、`WiretapConnector.java:77`、`WiretapConnector.java:86` |

## 完整位置

- `R24+1` 全局开关的统一读取（SpringProperties）
  - `spring-core/src/main/java/org/springframework/core/SpringProperties.java:95` `getProperty`
  - `spring-core/src/main/java/org/springframework/core/SpringProperties.java:99` `System.getProperty`
  - `spring-context/src/main/java/org/springframework/context/index/CandidateComponentsIndexLoader.java:52` `SpringProperties.getFlag`

- `Z01-02` 单例提前暴露解开循环引用（singletonFactories / getEarlyBeanReference）
  - `spring-beans/src/main/java/org/springframework/beans/factory/support/AbstractAutowireCapableBeanFactory.java:583` `addSingletonFactory`
  - `spring-beans/src/main/java/org/springframework/beans/factory/support/DefaultSingletonBeanRegistry.java:215` `getObject`
  - `spring-beans/src/main/java/org/springframework/beans/factory/support/AbstractAutowireCapableBeanFactory.java:957` `getEarlyBeanReference`
  - `spring-beans/src/main/java/org/springframework/beans/factory/support/AbstractAutowireCapableBeanFactory.java:614` `BeanCurrentlyInCreationException`

- `Z01-32` 父子工厂逐级查找
  - `spring-beans/src/main/java/org/springframework/beans/factory/support/AbstractBeanFactory.java:269` `containsBeanDefinition`
  - `spring-beans/src/main/java/org/springframework/beans/factory/support/AbstractBeanFactory.java:273` `doGetBean`
  - `spring-beans/src/main/java/org/springframework/beans/factory/support/DefaultListableBeanFactory.java:552` `resolveBean`
  - `spring-beans/src/main/java/org/springframework/beans/factory/BeanFactoryUtils.java:157` `getBeanNamesForType`
  - `spring-beans/src/main/java/org/springframework/beans/factory/support/AbstractBeanFactory.java:825` `parentBeanFactory`

- `Z02-04` 类型转换的认领顺序（TypeConverterDelegate）
  - `spring-beans/src/main/java/org/springframework/beans/TypeConverterDelegate.java:103` `convertIfNecessary`
  - `spring-beans/src/main/java/org/springframework/beans/TypeConverterDelegate.java:330` `findDefaultEditor`
  - `spring-beans/src/main/java/org/springframework/beans/BeanUtils.java:541` `findEditorByConvention`

- `Z02-09` 配置成员认领标记（externallyManaged*）
  - `spring-beans/src/main/java/org/springframework/beans/factory/annotation/InjectionMetadata.java:121` `registerExternallyManagedConfigMember`
  - `spring-beans/src/main/java/org/springframework/beans/factory/annotation/InitDestroyAnnotationBeanPostProcessor.java:355` `registerExternallyManagedInitMethod`
  - `spring-beans/src/main/java/org/springframework/beans/factory/support/RootBeanDefinition.java:459` `isExternallyManagedConfigMember`

- `Z02-30` XML 默认值逐层继承（<beans> 的 default-*）
  - `spring-beans/src/main/java/org/springframework/beans/factory/xml/BeanDefinitionParserDelegate.java:309` `populateDefaults`
  - `spring-beans/src/main/java/org/springframework/beans/factory/xml/DefaultBeanDefinitionDocumentReader.java:142` `createDelegate`
  - `spring-beans/src/main/java/org/springframework/beans/factory/xml/ParserContext.java:76` `isDefaultLazyInit`

- `Z03-04` 内置注解后处理器按固定名装配（AnnotationConfigUtils.registerAnnotationConfigProcessors）
  - `spring-context/src/main/java/org/springframework/context/annotation/AnnotationConfigUtils.java:132` `registerAnnotationConfigProcessors`
  - `spring-context/src/main/java/org/springframework/context/annotation/AnnotationConfigUtils.java:147` `containsBeanDefinition`
  - `spring-context/src/main/java/org/springframework/context/annotation/AnnotationConfigUtils.java:59` `internalConfigurationAnnotationProcessor`

- `Z03-17` 配置类 CGLIB 增强：@Bean 方法互调改为向容器要（ConfigurationClassEnhancer）
  - `spring-context/src/main/java/org/springframework/context/annotation/ConfigurationClassEnhancer.java:95` `enhance`
  - `spring-context/src/main/java/org/springframework/context/annotation/ConfigurationClassEnhancer.java:384` `intercept`
  - `spring-context/src/main/java/org/springframework/context/annotation/ConfigurationClassEnhancer.java:431` `invokeSuper`
  - `spring-context/src/main/java/org/springframework/context/annotation/ConfigurationClassEnhancer.java:461` `getBean`
  - `spring-context/src/main/java/org/springframework/context/annotation/ConfigurationClassPostProcessor.java:565` `enhance`

- `Z03-20` 解析期策略对象的受限实例化（ParserStrategyUtils）
  - `spring-context/src/main/java/org/springframework/context/annotation/ParserStrategyUtils.java:45` `instantiateClass`
  - `spring-context/src/main/java/org/springframework/context/annotation/ParserStrategyUtils.java:107` `Illegal method parameter type`
  - `spring-context/src/main/java/org/springframework/context/annotation/ConfigurationClassParser.java:587` `instantiateClass`
  - `spring-context/src/main/java/org/springframework/context/annotation/TypeFilterUtils.java:81` `instantiateClass`

- `Z04-21` 消息查找的逐级回落（多代码、多基名、公共消息、父消息源、默认值）
  - `spring-context/src/main/java/org/springframework/context/support/AbstractMessageSource.java:159` `codes`
  - `spring-context/src/main/java/org/springframework/context/support/AbstractMessageSource.java:238` `getMessageFromParent`
  - `spring-context/src/main/java/org/springframework/context/support/AbstractMessageSource.java:170` `code`
  - `spring-context/src/main/java/org/springframework/context/support/ResourceBundleMessageSource.java:139` `basenames`
  - `spring-context/src/main/java/org/springframework/context/HierarchicalMessageSource.java:26` `setParentMessageSource`
  - `spring-context/src/main/java/org/springframework/context/support/DelegatingMessageSource.java:47` `parentMessageSource`

- `Z04-24` 线程绑定的地区与时区上下文 LocaleContextHolder
  - `spring-context/src/main/java/org/springframework/context/i18n/LocaleContextHolder.java:103` `setLocaleContext`
  - `spring-context/src/main/java/org/springframework/context/i18n/LocaleContextHolder.java:126` `inheritableLocaleContextHolder`
  - `spring-context/src/main/java/org/springframework/context/i18n/LocaleContext.java:30` `getLocale`
  - `spring-context/src/main/java/org/springframework/context/i18n/LocaleContextThreadLocalAccessor.java:33` `getValue`

- `Z04-26` 运行环境探测选织入器 DefaultContextLoadTimeWeaver
  - `spring-context/src/main/java/org/springframework/context/weaving/DefaultContextLoadTimeWeaver.java:95` `createServerSpecificLoadTimeWeaver`
  - `spring-context/src/main/java/org/springframework/context/weaving/DefaultContextLoadTimeWeaver.java:70` `isInstrumentationAvailable`
  - `spring-context/src/main/java/org/springframework/context/weaving/DefaultContextLoadTimeWeaver.java:83` `IllegalStateException`
  - `spring-context/src/main/java/org/springframework/context/weaving/DefaultContextLoadTimeWeaver.java:123` `removeTransformers`

- `Z07-07` 按方法名约定的转换（ObjectToObjectConverter / IdToEntityConverter）
  - `spring-core/src/main/java/org/springframework/core/convert/support/ObjectToObjectConverter.java:131` `determineToMethod`
  - `spring-core/src/main/java/org/springframework/core/convert/support/ObjectToObjectConverter.java:133` `determineFactoryMethod`
  - `spring-core/src/main/java/org/springframework/core/convert/support/ObjectToObjectConverter.java:177` `valueOf`
  - `spring-core/src/main/java/org/springframework/core/convert/support/IdToEntityConverter.java:68` `"find"`

- `Z07-08` 线程绑定的日期时间上下文（DateTimeContextHolder）
  - `spring-context/src/main/java/org/springframework/format/datetime/standard/DateTimeContextHolder.java:68` `getFormatter`
  - `spring-context/src/main/java/org/springframework/format/datetime/standard/DateTimeContextHolder.java:44` `setDateTimeContext`
  - `spring-context/src/main/java/org/springframework/format/datetime/standard/TemporalAccessorPrinter.java:39` `DateTimeContextHolder`
  - `spring-context/src/main/java/org/springframework/format/datetime/standard/TemporalAccessorParser.java:116` `DateTimeContextHolder`

- `Z08-10` 远程 MBean 客户端代理 MBeanClientInterceptor
  - `spring-context/src/main/java/org/springframework/jmx/access/MBeanClientInterceptor.java:389` `doInvoke`
  - `spring-context/src/main/java/org/springframework/jmx/access/MBeanClientInterceptor.java:465` `InvalidInvocationException`
  - `spring-context/src/main/java/org/springframework/jmx/access/MBeanProxyFactoryBean.java:87` `ProxyFactory`
  - `spring-context/src/main/java/org/springframework/jmx/access/MBeanClientInterceptor.java:538` `CompositeData`

- `Z09-12` 引介（IntroductionAdvisor / IntroductionInterceptor）
  - `spring-aop/src/main/java/org/springframework/aop/support/DelegatingIntroductionInterceptor.java:93` `invoke`
  - `spring-aop/src/main/java/org/springframework/aop/support/DelegatingIntroductionInterceptor.java:94` `isMethodOnIntroducedInterface`
  - `spring-aop/src/main/java/org/springframework/aop/IntroductionAdvisor.java:21` `IntroductionAdvisor`
  - `spring-aop/src/main/java/org/springframework/aop/framework/AdvisedSupport.java:384` `validateIntroductionAdvisor`

- `Z09-14` 通知方法的参数绑定约定（AbstractAspectJAdvice）
  - `spring-aop/src/main/java/org/springframework/aop/aspectj/AbstractAspectJAdvice.java:363` `calculateArgumentBindings`
  - `spring-aop/src/main/java/org/springframework/aop/aspectj/AbstractAspectJAdvice.java:545` `argBinding`
  - `spring-aop/src/main/java/org/springframework/aop/aspectj/AbstractAspectJAdvice.java:612` `invokeAdviceMethodWithGivenArgs`

- `Z09-18` 唯一自动代理创建器的要求合并（AopConfigUtils）
  - `spring-aop/src/main/java/org/springframework/aop/config/AopConfigUtils.java:108` `registerOrEscalateApcAsRequired`
  - `spring-aop/src/main/java/org/springframework/aop/config/AopConfigUtils.java:49` `APC_PRIORITY_LIST`
  - `spring-aop/src/main/java/org/springframework/aop/config/AopConfigUtils.java:86` `registerOrEscalateApcAsRequired`

- `Z10-09` 挂起函数到 Publisher 的桥接（CoroutinesUtils.invokeSuspendingFunction）
  - `spring-core/src/main/java/org/springframework/core/CoroutinesUtils.java:107` `invokeSuspendingFunction`
  - `spring-core/src/main/java/org/springframework/core/CoroutinesUtils.java:143` `returnType`
  - `spring-core/src/main/java/org/springframework/core/CoroutinesUtils.java:70` `monoToDeferred`

- `Z10-15` 资源代理解包成同一个钥匙（InfrastructureProxy）
  - `spring-core/src/main/java/org/springframework/core/InfrastructureProxy.java:30` `getWrappedObject`
  - `spring-tx/src/main/java/org/springframework/transaction/support/TransactionSynchronizationUtils.java:40` `InfrastructureProxy`
  - `spring-orm/src/main/java/org/springframework/orm/jpa/hibernate/LocalSessionFactoryBuilder.java:371` `InfrastructureProxy`

- `Z10-23` 名字别名登记表（AliasRegistry、SimpleAliasRegistry）
  - `spring-core/src/main/java/org/springframework/core/SimpleAliasRegistry.java:46` `registerAlias`
  - `spring-core/src/main/java/org/springframework/core/SimpleAliasRegistry.java:201` `checkForAliasCircle`
  - `spring-core/src/main/java/org/springframework/core/SimpleAliasRegistry.java:214` `canonicalName`
  - `spring-core/src/main/java/org/springframework/core/AliasRegistry.java:24` `registerAlias`

- `Z11-03` Profile 选择与表达式：AbstractEnvironment、Profiles、ProfilesParser
  - `spring-core/src/main/java/org/springframework/core/env/AbstractEnvironment.java:261` `doGetActiveProfiles`
  - `spring-core/src/main/java/org/springframework/core/env/AbstractEnvironment.java:396` `isProfileActive`
  - `spring-core/src/main/java/org/springframework/core/env/ProfilesParser.java:36` `parse`
  - `spring-core/src/main/java/org/springframework/core/env/Profiles.java:32` `matches`

- `Z12-06` 占位符递归替换 PropertyPlaceholderHelper / PlaceholderResolver
  - `spring-core/src/main/java/org/springframework/util/PlaceholderParser.java:109` `replacePlaceholders`
  - `spring-core/src/main/java/org/springframework/util/PlaceholderParser.java:351` `visitedPlaceholders`
  - `spring-core/src/main/java/org/springframework/util/PropertyPlaceholderHelper.java:93` `PlaceholderResolver`
  - `spring-core/src/main/java/org/springframework/util/SystemPropertyUtils.java:90` `implements PropertyPlaceholderHelper.PlaceholderResolver`

- `Z12-11` 空值与调用契约注解（JSpecify @NullMarked、@Contract、@CheckReturnValue）
  - `spring-core/src/main/java/org/springframework/util/package-info.java:5` `@NullMarked`
  - `spring-core/src/main/java/org/springframework/lang/Contract.java:69` `Contract`
  - `spring-core/src/main/java/org/springframework/util/Assert.java:66` `@Contract`
  - `spring-core/src/main/java/org/springframework/lang/CheckReturnValue.java:33` `CheckReturnValue`

- `Z12-12` StAX 与 SAX 桥接模板 AbstractStaxHandler / AbstractStaxXMLReader
  - `spring-core/src/main/java/org/springframework/util/xml/AbstractStaxHandler.java:72` `startElement`
  - `spring-core/src/main/java/org/springframework/util/xml/AbstractStaxHandler.java:243` `startElementInternal`
  - `spring-core/src/main/java/org/springframework/util/xml/AbstractStaxXMLReader.java:164` `parseInternal`
  - `spring-core/src/main/java/org/springframework/util/xml/StaxStreamHandler.java:27` `extends AbstractStaxHandler`
  - `spring-core/src/main/java/org/springframework/util/xml/StaxUtils.java:95` `createCustomStaxSource`

- `Z13-02` 运行时提示登记簿 RuntimeHints 与原生配置写出
  - `spring-core/src/main/java/org/springframework/aot/hint/RuntimeHints.java:23` `RuntimeHints`
  - `spring-core/src/main/java/org/springframework/aot/hint/ReflectionHints.java:88` `computeIfAbsent`
  - `spring-core/src/main/java/org/springframework/aot/hint/ConditionalHint.java:37` `conditionMatches`
  - `spring-core/src/main/java/org/springframework/aot/nativex/NativeConfigurationWriter.java:28` `write`
  - `spring-core/src/main/java/org/springframework/aot/nativex/NativeConfigurationWriter.java:56` `writeTo`
  - `spring-core/src/main/java/org/springframework/aot/nativex/FileNativeConfigurationWriter.java:27` `NativeConfigurationWriter`

- `Z14-06` 运算符重载 OperatorOverloader
  - `spring-expression/src/main/java/org/springframework/expression/spel/ExpressionState.java:220` `overridesOperation`
  - `spring-expression/src/main/java/org/springframework/expression/spel/ExpressionState.java:228` `OPERATOR_NOT_SUPPORTED_BETWEEN_TYPES`
  - `spring-expression/src/main/java/org/springframework/expression/OperatorOverloader.java:30` `overridesOperation`
  - `spring-expression/src/main/java/org/springframework/expression/spel/support/StandardOperatorOverloader.java:20` `StandardOperatorOverloader`

- `Z14-15` 错误码表 SpelMessage（异常携带码与插值参数）
  - `spring-expression/src/main/java/org/springframework/expression/spel/SpelMessage.java:31` `TYPE_CONVERSION_ERROR`
  - `spring-expression/src/main/java/org/springframework/expression/spel/SpelMessage.java:332` `formatMessage`
  - `spring-expression/src/main/java/org/springframework/expression/spel/SpelEvaluationException.java:67` `getMessageCode`
  - `spring-expression/src/main/java/org/springframework/expression/spel/ast/OpInc.java:94` `getMessageCode`

- `Z17-09` 共享 EntityManager / Session 代理（SharedEntityManagerCreator、SharedSessionCreator）
  - `spring-orm/src/main/java/org/springframework/orm/jpa/SharedEntityManagerCreator.java:307` `invoke`
  - `spring-orm/src/main/java/org/springframework/orm/jpa/SharedEntityManagerCreator.java:360` `doGetTransactionalEntityManager`
  - `spring-orm/src/main/java/org/springframework/orm/jpa/SharedEntityManagerCreator.java:389` `TransactionRequiredException`
  - `spring-orm/src/main/java/org/springframework/orm/jpa/hibernate/SharedSessionCreator.java:137` `currentSessionSupplier`

- `Z17-25` Hibernate 组件由容器创建并回退（SpringBeanContainer）
  - `spring-orm/src/main/java/org/springframework/orm/jpa/hibernate/SpringBeanContainer.java:94` `getBean`
  - `spring-orm/src/main/java/org/springframework/orm/jpa/hibernate/SpringBeanContainer.java:207` `createFallback`
  - `spring-orm/src/main/java/org/springframework/orm/jpa/hibernate/SpringBeanContainer.java:179` `containsBean`
  - `spring-orm/src/main/java/org/springframework/orm/jpa/hibernate/SpringBeanContainer.java:132` `destroyIfNecessary`

- `Z18-04` 消费者动态伸缩 scheduleNewInvokerIfAppropriate
  - `spring-jms/src/main/java/org/springframework/jms/listener/DefaultMessageListenerContainer.java:969` `scheduleNewInvokerIfAppropriate`
  - `spring-jms/src/main/java/org/springframework/jms/listener/DefaultMessageListenerContainer.java:994` `shouldRescheduleInvoker`
  - `spring-jms/src/main/java/org/springframework/jms/listener/DefaultMessageListenerContainer.java:357` `setConcurrency`
  - `spring-jms/src/main/java/org/springframework/jms/listener/AbstractPollingMessageListenerContainer.java:315` `messageReceived`

- `Z20-16` 用户目的地改写（UserDestinationMessageHandler / UserDestinationResolver）
  - `spring-messaging/src/main/java/org/springframework/messaging/simp/user/UserDestinationMessageHandler.java:202` `resolveDestination`
  - `spring-messaging/src/main/java/org/springframework/messaging/simp/user/UserDestinationMessageHandler.java:220` `ORIGINAL_DESTINATION`
  - `spring-messaging/src/main/java/org/springframework/messaging/simp/user/UserDestinationResolver.java:29` `UserDestinationResolver`
  - `spring-messaging/src/main/java/org/springframework/messaging/simp/user/DefaultUserDestinationResolver.java:241` `getTargetDestination`
  - `spring-websocket/src/main/java/org/springframework/web/socket/messaging/StompSubProtocolHandler.java:468` `origDestination`

- `Z21-04` 读写提示 hints（JsonView、FilterProvider、KType）
  - `spring-web/src/main/java/org/springframework/http/converter/AbstractJacksonHttpMessageConverter.java:79` `JSON_VIEW_HINT`
  - `spring-web/src/main/java/org/springframework/http/converter/AbstractJacksonHttpMessageConverter.java:405` `jsonView`
  - `spring-web/src/main/java/org/springframework/http/converter/SmartHttpMessageConverter.java:64` `hints`
  - `spring-web/src/main/java/org/springframework/http/converter/AbstractKotlinSerializationHttpMessageConverter.java:163` `KType`
  - `spring-web/src/main/java/org/springframework/http/converter/AbstractJacksonHttpMessageConverter.java:272` `use hints instead`
  - `spring-web/src/main/java/org/springframework/http/converter/json/AbstractJackson2HttpMessageConverter.java:452` `MappingJacksonValue`

- `Z21-17` XML 解析默认禁用 DTD 和外部实体
  - `spring-core/src/main/java/org/springframework/util/xml/StaxUtils.java:66` `SUPPORT_DTD`
  - `spring-web/src/main/java/org/springframework/http/converter/xml/SourceHttpMessageConverter.java:199` `disallow-doctype-decl`
  - `spring-web/src/main/java/org/springframework/http/converter/xml/Jaxb2RootElementHttpMessageConverter.java:181` `disallow-doctype-decl`
  - `spring-web/src/main/java/org/springframework/http/converter/xml/JacksonXmlHttpMessageConverter.java:89` `createDefensiveInputFactory`
  - `spring-web/src/main/java/org/springframework/http/converter/json/Jackson2ObjectMapperBuilder.java:929` `createDefensiveInputFactory`
  - `spring-beans/src/main/java/org/springframework/beans/factory/xml/DefaultDocumentLoader.java:82` `leverage XXE`
  - `spring-core/src/main/java/org/springframework/util/xml/StaxUtils.java:64` `createDefensiveInputFactory`

- `Z23-03` 容器过滤器代理到 Spring bean（DelegatingFilterProxy）
  - `spring-web/src/main/java/org/springframework/web/filter/DelegatingFilterProxy.java:236` `doFilter`
  - `spring-web/src/main/java/org/springframework/web/filter/DelegatingFilterProxy.java:251` `initDelegate`
  - `spring-web/src/main/java/org/springframework/web/filter/DelegatingFilterProxy.java:324` `getBean`

- `Z24-19` 按键查媒体类型的策略模板（AbstractMappingContentNegotiationStrategy）
  - `spring-web/src/main/java/org/springframework/web/accept/AbstractMappingContentNegotiationStrategy.java:97` `resolveMediaTypeKey`
  - `spring-web/src/main/java/org/springframework/web/accept/AbstractMappingContentNegotiationStrategy.java:119` `getMediaTypeKey`
  - `spring-web/src/main/java/org/springframework/web/accept/ParameterContentNegotiationStrategy.java:56` `getMediaTypeKey`

- `Z25-18` 占位属性源先占优先级、后填内容（StandardServletEnvironment）
  - `spring-web/src/main/java/org/springframework/web/context/support/StandardServletEnvironment.java:99` `StubPropertySource`
  - `spring-web/src/main/java/org/springframework/web/context/support/StandardServletEnvironment.java:109` `initServletPropertySources`
  - `spring-web/src/main/java/org/springframework/web/context/support/WebApplicationContextUtils.java:285` `StubPropertySource`
  - `spring-web/src/main/java/org/springframework/web/context/ConfigurableWebEnvironment.java:36` `initPropertySources`

- `Z25-19` 容器自建对象按约定名或类型委托给 Spring Bean（HttpRequestHandlerServlet、JSF 代理、MultipartFilter）
  - `spring-web/src/main/java/org/springframework/web/context/support/HttpRequestHandlerServlet.java:43` `getBean`
  - `spring-web/src/main/java/org/springframework/web/jsf/DelegatingNavigationHandlerProxy.java:121` `getBean`
  - `spring-web/src/main/java/org/springframework/web/jsf/DelegatingPhaseListenerMulticaster.java:84` `beansOfTypeIncludingAncestors`
  - `spring-web/src/main/java/org/springframework/web/multipart/support/MultipartFilter.java:150` `getBean`

- `Z25-27` 绑定错误交接约定（紧跟的 Errors 参数）
  - `spring-web/src/main/java/org/springframework/web/method/annotation/ModelAttributeMethodProcessor.java:269` `hasBindingResult`
  - `spring-web/src/main/java/org/springframework/web/method/annotation/ErrorsMethodArgumentResolver.java:51` `BindingResult`
  - `spring-web/src/main/java/org/springframework/web/method/annotation/HandlerMethodValidator.java:88` `BindingResult`

- `Z25-42` 会话互斥锁约定（WebUtils.getSessionMutex、HttpSessionMutexListener）
  - `spring-web/src/main/java/org/springframework/web/util/WebUtils.java:424` `getSessionMutex`
  - `spring-web/src/main/java/org/springframework/web/util/HttpSessionMutexListener.java:38` `SESSION_MUTEX_ATTRIBUTE`
  - `spring-web/src/main/java/org/springframework/web/context/request/SessionScope.java:45` `getSessionMutex`
  - `spring-web/src/main/java/org/springframework/web/context/request/ServletRequestAttributes.java:249` `getSessionMutex`
  - `spring-webmvc/src/main/java/org/springframework/web/servlet/mvc/AbstractController.java:159` `getSessionMutex`

- `Z26-26` 阻塞方法切到独立执行器 BlockingExecutionConfigurer
  - `spring-webflux/src/main/java/org/springframework/web/reactive/config/BlockingExecutionConfigurer.java:34` `setExecutor`
  - `spring-webflux/src/main/java/org/springframework/web/reactive/result/method/annotation/RequestMappingHandlerAdapter.java:224` `NonReactiveHandlerMethodPredicate`
  - `spring-webflux/src/main/java/org/springframework/web/reactive/result/method/annotation/RequestMappingHandlerAdapter.java:267` `subscribeOn`
  - `spring-webflux/src/main/java/org/springframework/web/reactive/result/method/annotation/ControllerMethodResolver.java:303` `getSchedulerFor`
  - `spring-webflux/src/main/java/org/springframework/web/reactive/result/method/InvocableHandlerMethod.java:236` `publishOn`

- `Z28-04` CORS 装配（合并全局与处理器级配置，插到拦截链首；预检单独处理）
  - `spring-webmvc/src/main/java/org/springframework/web/servlet/handler/AbstractHandlerMapping.java:570` `combine`
  - `spring-webmvc/src/main/java/org/springframework/web/servlet/handler/AbstractHandlerMapping.java:744` `CorsInterceptor`
  - `spring-webmvc/src/main/java/org/springframework/web/servlet/handler/AbstractHandlerMapping.java:779` `processRequest`
  - `spring-webmvc/src/main/java/org/springframework/web/servlet/handler/AbstractHandlerMapping.java:721` `getCorsConfiguration`
  - `spring-webmvc/src/main/java/org/springframework/web/servlet/handler/DefaultPreFlightRequestHandler.java:135` `handlePreFlight`

- `Z28-23` 静态资源路径安全校验（ResourceHandlerUtils / PathResourceResolver）
  - `spring-webmvc/src/main/java/org/springframework/web/servlet/resource/ResourceHandlerUtils.java:157` `shouldIgnoreInputPath`
  - `spring-webmvc/src/main/java/org/springframework/web/servlet/resource/ResourceHandlerUtils.java:75` `endsWith`
  - `spring-webmvc/src/main/java/org/springframework/web/servlet/resource/PathResourceResolver.java:185` `checkResource`
  - `spring-webmvc/src/main/java/org/springframework/web/servlet/resource/ResourceHttpRequestHandler.java:580` `shouldIgnoreInputPath`

- `Z28-24` FlashMap 跨重定向一次性传值（AbstractFlashMapManager）
  - `spring-webmvc/src/main/java/org/springframework/web/servlet/support/AbstractFlashMapManager.java:91` `retrieveAndUpdate`
  - `spring-webmvc/src/main/java/org/springframework/web/servlet/support/AbstractFlashMapManager.java:199` `startExpirationPeriod`
  - `spring-webmvc/src/main/java/org/springframework/web/servlet/support/AbstractFlashMapManager.java:235` `retrieveFlashMaps`
  - `spring-webmvc/src/main/java/org/springframework/web/servlet/DispatcherServlet.java:840` `retrieveAndUpdate`

- `Z29-19` 模板引擎配置对象按类型查找（FreeMarkerConfig / GroovyMarkupConfig / ScriptTemplateConfig）
  - `spring-webmvc/src/main/java/org/springframework/web/servlet/view/freemarker/FreeMarkerView.java:225` `beanOfTypeIncludingAncestors`
  - `spring-webmvc/src/main/java/org/springframework/web/servlet/view/groovy/GroovyMarkupView.java:79` `beanOfTypeIncludingAncestors`
  - `spring-webmvc/src/main/java/org/springframework/web/servlet/view/script/ScriptTemplateView.java:357` `beanOfTypeIncludingAncestors`
  - `spring-webmvc/src/main/java/org/springframework/web/servlet/view/script/ScriptTemplateView.java:236` `Assert.isTrue`

- `Z30-09` 分层测试注解的查找与继承合并（TestContextAnnotationUtils / @NestedTestConfiguration）
  - `spring-test/src/main/java/org/springframework/test/context/TestContextAnnotationUtils.java:272` `searchEnclosingClass`
  - `spring-test/src/main/java/org/springframework/test/context/TestContextAnnotationUtils.java:548` `next`
  - `spring-test/src/main/java/org/springframework/test/context/support/ActiveProfilesUtils.java:107` `inheritProfiles`
  - `spring-test/src/main/java/org/springframework/test/context/support/ContextLoaderUtils.java:109` `contextHierarchyDeclaredLocally`

- `Z30-12` 委派加载器认领资源（AbstractDelegatingSmartContextLoader）
  - `spring-test/src/main/java/org/springframework/test/context/support/AbstractDelegatingSmartContextLoader.java:296` `candidates`
  - `spring-test/src/main/java/org/springframework/test/context/support/AbstractDelegatingSmartContextLoader.java:311` `IllegalStateException`
  - `spring-test/src/main/java/org/springframework/test/context/support/AbstractDelegatingSmartContextLoader.java:78` `getXmlLoader`
  - `spring-test/src/main/java/org/springframework/test/context/web/WebDelegatingSmartContextLoader.java:26` `WebDelegatingSmartContextLoader`

- `Z30-26` 查找测试用的事务管理器和数据源（TestContextTransactionUtils）
  - `spring-test/src/main/java/org/springframework/test/context/transaction/TestContextTransactionUtils.java:170` `TransactionManagementConfigurer`
  - `spring-test/src/main/java/org/springframework/test/context/transaction/TestContextTransactionUtils.java:199` `DEFAULT_TRANSACTION_MANAGER_NAME`
  - `spring-test/src/main/java/org/springframework/test/context/jdbc/SqlScriptsTestExecutionListener.java:328` `retrieveDataSource`

- `Z30-34` 构建期记、运行期读的属性仓（AotTestAttributes）
  - `spring-test/src/main/java/org/springframework/test/context/aot/DefaultAotTestAttributes.java:33` `assertNotInAotRuntime`
  - `spring-test/src/main/java/org/springframework/test/context/aot/DefaultAotTestAttributes.java:35` `isTrue`
  - `spring-test/src/main/java/org/springframework/test/context/aot/AotTestAttributesCodeGenerator.java:83` `put`
  - `spring-test/src/main/java/org/springframework/test/context/aot/AotTestAttributes.java:71` `setAttribute`

- `Z31-02` 期望次数账本与事后核对（expect / verify）
  - `spring-test/src/main/java/org/springframework/test/web/client/AbstractRequestExpectationManager.java:84` `requestFailures`
  - `spring-test/src/main/java/org/springframework/test/web/client/AbstractRequestExpectationManager.java:138` `verifyInternal`
  - `spring-test/src/main/java/org/springframework/test/web/client/DefaultRequestExpectation.java:98` `incrementAndValidate`
  - `spring-test/src/main/java/org/springframework/test/web/client/ExpectedCount.java:120` `between`

- `Z31-15` 客户端交换录制（WiretapConnector / WiretapInterceptor）
  - `spring-test/src/main/java/org/springframework/test/web/reactive/server/WiretapConnector.java:60` `connect`
  - `spring-test/src/main/java/org/springframework/test/web/reactive/server/WiretapConnector.java:77` `exchanges`
  - `spring-test/src/main/java/org/springframework/test/web/reactive/server/WiretapConnector.java:86` `remove`
  - `spring-test/src/main/java/org/springframework/test/web/servlet/client/DefaultRestTestClient.java:524` `requestContentMap`
