# 现有变体都不合适：Spring Framework 里的全部实例

[← X12 钩子](README.md)

> 由 `tools/arch_build.py` 生成，不要手改。源码 `v7.1.1 @ e800fef56002`。

## 贴合（17）

| 实例 | 解决什么 | 固定的流程 | 你填什么 | 写错了谁来拦 | 位置 |
|---|---|---|---|---|---|
| **BeanPostProcessor 初始化前后处理链** `Z01-05` | 让别的模块在每个 bean 初始化前后改它或换成代理。 | 按登记顺序逐个调用，上一个的返回值交给下一个；返回 null 则停止并沿用当前对象。synthetic 定义跳过。 | 实现 BeanPostProcessor（两个默认方法），经 addBeanPostProcessor 登记。 | 无：返回类型不对要到使用处才暴露；抛异常则创建失败。 | `AbstractAutowireCapableBeanFactory.java:428`、`AbstractAutowireCapableBeanFactory.java:429`、`BeanPostProcessor.java:96` |
| **合并定义后处理与重置通知（MergedBeanDefinitionPostProcessor）** `Z01-09` | 让后处理器在首次创建前检查并补充合并定义（如登记外部管理的注入点），定义变了时清掉自己的缓存。 | 每个合并定义在 postProcessingLock 下只跑一次；定义被重置时逐个调 resetBeanDefinition。 | 实现 postProcessMergedBeanDefinition，可选 resetBeanDefinition。 | 运行时：处理抛错包成 BeanCreationException；忘记实现重置无人检查。 | `AbstractAutowireCapableBeanFactory.java:564`、`AbstractAutowireCapableBeanFactory.java:1099`、`DefaultListableBeanFactory.java:1422` |
| **AOT 工厂级贡献者（BeanFactoryInitializationAotProcessor）** `Z02-25` | 构建期让各模块把运行时本要做的工厂初始化改成生成代码。 | 收集所有处理器→逐个 processAheadOfTime，返回 null 表示没有→再按序 applyTo，往初始化代码里加内容（收集与执行在 spring-context 的 context/aot）。 | 实现处理器，登记到 META-INF/spring/aot.factories 或声明成 Bean；本区自带 BeanRegistrationsAotProcessor。 | 编译器查签名；生成代码要到编译生成物时才暴露错误。 | `BeanFactoryInitializationAotContributions.java:83`、`BeanFactoryInitializationAotProcessor.java:51`、`BeanRegistrationsAotProcessor.java:30` |
| **AOT 单个 Bean 的贡献者（BeanRegistrationAotProcessor）** `Z02-26` | 构建期为每条 Bean 定义生成注册方法，各处理器可追加注入、生命周期等代码。 | 对每个 Bean 问所有处理器收贡献→生成定义、属性、实例供应器代码→贡献可追加实例后处理方法。 | 实现 BeanRegistrationAotProcessor，登记到 aot.factories 或声明成 Bean；本区的注解注入和生命周期处理器就是实现。 | 构建时：带实例供应器的定义、找不到构造器抛 AotBeanProcessingException。 | `BeanDefinitionMethodGeneratorFactory.java:142`、`BeanRegistrationAotContribution.java:46`、`BeanDefinitionMethodGenerator.java:154` |
| **持久化单元后处理链 PersistenceUnitPostProcessor** `Z17-06` | 引导 EntityManagerFactory 之前，让使用者改持久化单元定义。 | 每个单元信息备好后、登记之前，按数组顺序逐个调用所有后处理器就地修改。 | 实现 postProcessPersistenceUnitInfo(MutablePersistenceUnitInfo)，用 setPersistenceUnitPostProcessors 登记。 | 编译器；运行时只能靠抛异常中断启动。改出的内容是否合理由 JPA 提供方检查。 | `DefaultPersistenceUnitManager.java:664`、`PersistenceUnitPostProcessor.java:28`、`DefaultPersistenceUnitManager.java:388` |
| **请求创建时的初始化回调（ClientHttpRequestInitializer）** `Z22-20` | 不需要包住整个调用，只想给每个新请求补头、属性。 | createRequest 之后按 @Order 顺序对每个请求调 initialize。 | 实现 initialize(request)，加到列表。 | 编译器查签名，其余无。 | `HttpAccessor.java:150`、`HttpAccessor.java:95`、`ClientHttpRequestInitializer.java:32` |
| **请求值后处理钩子（HttpRequestValues.Processor）** `Z24-11` | 参数解析完、发请求前，让扩展按方法和实参再改请求值。 | HttpServiceMethod.invoke 在参数解析之后、build 之前调用；多个按登记顺序依次执行。 | builder.httpRequestValuesProcessor 登记实现。 | 编译器查签名；其余无，仅约定。 | `HttpServiceMethod.java:124`、`HttpRequestValues.java:227`、`HttpServiceProxyFactory.java:321` |
| **代理定制钩子（ProxyFactoryCustomizer）** `Z24-12` | 生成每个接口代理前让使用者改 ProxyFactory，例如加 AOP 拦截器。 | getProxy 建好 ProxyFactory 后按登记顺序调用全部 customizer，再 getProxy。 | builder.proxyFactoryCustomizer 登记。 | 编译器查签名；其余无。 | `HttpServiceProxyFactory.java:95`、`HttpServiceProxyFactory.java:333` |
| **服务组配置回调（HttpServiceGroupConfigurer / Groups）** `Z24-16` | 应用在代理生成前按组定制客户端 builder 和代理工厂 builder。 | FactoryBean 按客户端类型取出所有 configurer，按 Ordered 依次调 configureGroups；Groups 只暴露该类型的组，filter 用完即复位。 | 声明 RestClientHttpServiceGroupConfigurer 之类的 Bean。 | 编译器限定 builder 类型；客户端 builder 已创建后再 initClient 抛 "already initialized"。 | `HttpServiceProxyRegistryFactoryBean.java:112`、`HttpServiceGroupConfigurer.java:27`、`HttpServiceProxyRegistryFactoryBean.java:198` |
| **刷新前的上下文初始化器装配（ContextLoader.customizeContext）** `Z25-16` | refresh 之前让外部代码改上下文。 | 读全局和本应用两个参数里的类名，查接口与泛型类型，实例化后和编程设置的合在一起按顺序排序，逐个 initialize。 | 实现 ApplicationContextInitializer（接口在应用上下文分区），用参数或 setContextInitializers 接入。 | 启动时：类不存在、没实现接口、泛型类型与上下文不符都抛 ApplicationContextException。 | `ContextLoader.java:400`、`ContextLoader.java:407`、`ContextLoader.java:417` |
| **数据绑定器的建造与 @InitBinder** `Z26-22` | 每次绑定前按固定次序配置绑定器。 | 建实例 → 设名字解析 → 全局 WebBindingInitializer → 按目标名过滤后依次调 @InitBinder → 方法校验适配。 | 写 @InitBinder 方法（可按名字限定）或给 WebBindingInitializer；子类覆盖 createBinderInstance、initDataBinder。 | 运行时：@InitBinder 有返回值或往模型里加属性抛 IllegalStateException。 | `BindingContext.java:125`、`BindingContext.java:136`、`BindingContext.java:139` |
| **处理方法前的 @ModelAttribute 预填模型 ModelInitializer** `Z26-23` | 调用处理方法前先把公共数据放进模型。 | 取通知和本类的 @ModelAttribute 方法全部调用（zip 汇合），返回值按名 putIfAbsent 进模型，之后才调处理方法。 | 写 @ModelAttribute 方法。 | 无；同名时先到者保留。 | `ModelInitializer.java:65`、`ModelInitializer.java:98`、`ModelInitializer.java:118` |
| **请求体/响应体改写切面（RequestBodyAdvice / ResponseBodyAdvice）** `Z29-06` | 不改控制器就能在读请求体前后、写响应体前统一加工数据或补充序列化提示。 | 框架在固定点（读前、读后、空体、写前、取提示）依次过一遍所有适用的 advice，前一个的输出是后一个的输入；是否适用由 ControllerAdvice 的作用范围和 supports 决定。 | 实现两个接口之一并标 @ControllerAdvice，或 setRequestBodyAdvice / setResponseBodyAdvice 登记。 | 编译器：接口方法必须实现（RequestBodyAdviceAdapter 给默认）。运行时：返回错误类型的对象要到后续使用时才失败，框架不检查。 | `RequestResponseBodyAdviceChain.java:129`、`RequestResponseBodyAdviceChain.java:147`、`RequestBodyAdvice.java:33` |
| **ProblemDetail 写出前的回调链（ErrorResponse.Interceptor）** `Z29-26` | 错误响应写出前，应用要统一记录或补充 ProblemDetail，不必改各个异常处理方法。 | 返回值处理器发现响应体是 ProblemDetail 时，按清单顺序逐个调 handleError（带当前请求），之后才做错误视图或消息转换器写出；整个循环包在一个 try 里，任何一个抛错都被静默吞掉，排在后面的不再执行。 | 实现 ErrorResponse.Interceptor（接口在 spring-web），经 configureErrorResponseInterceptors / setErrorResponseInterceptors 登记。 | 无，仅约定：异常被静默忽略，不记日志；清单顺序即调用顺序。 | `AbstractMessageConverterMethodProcessor.java:212`、`AbstractMessageConverterMethodProcessor.java:213`、`HttpEntityMethodProcessor.java:205` |
| **上下文定制器（ContextCustomizerFactory / ContextCustomizer）** `Z30-14` | 模拟 bean、动态属性、WebSocket 容器等要在 refresh 之前改上下文，且改法不同的测试不能共用缓存。 | 每个工厂看一遍测试类，返回定制器或 null；定制器进合并配置参与 equals/hashCode；加载模板在 refresh 前逐个调用。 | 实现两个接口并登记工厂；定制器必须实现 equals 和 hashCode。 | 无，仅约定：没写 equals/hashCode 只会让缓存不命中或错误共用，没有检查。 | `AbstractTestContextBootstrapper.java:357`、`AbstractContextLoader.java:178`、`MergedContextConfiguration.java:502` |
| **模拟请求构造流水线（RequestBuilder 与 RequestPostProcessor）** `Z31-05` | 每次 perform 的请求要叠加全局默认值、按构造器生成，再让第三方补充认证、会话等内容。 | perform 依次：与默认请求合并（只补本次没设的项）→ buildRequest → 按登记顺序调 RequestPostProcessor（父构造器的排在前面）→ 进入过滤器链。 | with(postProcessor) 登记；自定义 RequestBuilder、SmartRequestBuilder 实现也能直接交给 perform（自带 HtmlUnitRequestBuilder、asyncDispatch）。 | 编译器查签名；运行时缺 uri、无法合并的父类型会报错；后处理器返回什么不检查。 | `MockMvc.java:154`、`MockMvc.java:156`、`MockMvc.java:178` |
| **打包配置的配置器（MockMvcConfigurer / MockServerConfigurer / WebTestClientConfigurer）** `Z31-10` | 第三方把一组测试设置打成一个对象，使用者一句 apply 接上。 | apply 时立即回调“已加入”；构造前按登记顺序再回调一次（MockMvc 版可返回一个默认的请求后处理器，WebFlux 版可改处理器链）。客户端侧的 WebTestClientConfigurer 只有 apply 时那一次。 | 实现接口后用 apply 登记；自带 SharedHttpSessionConfigurer、UserWebTestClientConfigurer。 | 编译器查签名；两个回调都有空默认实现；用错场合运行时 Assert.state 报错（UserWebTestClientConfigurer）。 | `AbstractMockMvcBuilder.java:173`、`AbstractMockServerSpec.java:91`、`MockMvcConfigurer.java:53` |

## 部分（3）

| 实例 | 解决什么 | 和标准写法差在哪 | 位置 |
|---|---|---|---|
| **织入式给 new 出来的对象注入依赖（@Configurable 切面）** `Z03-18` | 不经容器创建的对象也能按 bean 定义装配。 | 现有变体都装不下：S20 只通知，这里回调的目的就是改结果；S22 要裁决和合并规则，这里没有；S41 要一层包一层，这里是框架拿着清单挨个调。而且每个切面只有一个 configureBean，没有登记清单和次序。 | `AbstractDependencyInjectionAspect.aj:78`、`AbstractDependencyInjectionAspect.aj:104`、`AnnotationBeanConfigurerAspect.aj:65` |
| **消息头初始化钩子 MessageHeaderInitializer** `Z19-02` | 框架内部新建消息时，让使用者统一决定 id、时间戳等头怎么生成。 | 现有变体都装不下：S20 只通知，这里回调的目的就是改结果；S22 要裁决和合并规则，这里没有；S41 要一层包一层，这里是框架拿着清单挨个调。而且只有一个槽位，不是链。 | `MessageHeaderInitializer.java:20`、`IdTimestampMessageHeaderInitializer.java:75`、`SimpleBrokerMessageHandler.java:360` |
| **公共设置与定制回调下发到每个编解码器（initCodec/configureDefaultCodec/DefaultCodecConfig）** `Z22-04` | 内存上限、是否打印请求明细这类设置要一处设定、所有编解码器一致，并允许使用者对每个内置实例再加工。 | 现有变体都装不下：S20 只通知，这里回调的目的就是改结果；S22 要裁决和合并规则，这里没有；S41 要一层包一层，这里是框架拿着清单挨个调。内置设置靠 instanceof 清单下发（519 起），不是登记的回调；新类型漏写无人查。 | `BaseDefaultCodecs.java:518`、`BaseDefaultCodecs.java:609`、`BaseDefaultCodecs.java:850` |

## 完整位置

- `Z01-05` BeanPostProcessor 初始化前后处理链
  - `spring-beans/src/main/java/org/springframework/beans/factory/support/AbstractAutowireCapableBeanFactory.java:428` `getBeanPostProcessors`
  - `spring-beans/src/main/java/org/springframework/beans/factory/support/AbstractAutowireCapableBeanFactory.java:429` `postProcessAfterInitialization`
  - `spring-beans/src/main/java/org/springframework/beans/factory/config/BeanPostProcessor.java:96` `postProcessAfterInitialization`
  - `spring-beans/src/main/java/org/springframework/beans/factory/support/AbstractBeanFactory.java:976` `add`

- `Z01-09` 合并定义后处理与重置通知（MergedBeanDefinitionPostProcessor）
  - `spring-beans/src/main/java/org/springframework/beans/factory/support/AbstractAutowireCapableBeanFactory.java:564` `applyMergedBeanDefinitionPostProcessors`
  - `spring-beans/src/main/java/org/springframework/beans/factory/support/AbstractAutowireCapableBeanFactory.java:1099` `postProcessMergedBeanDefinition`
  - `spring-beans/src/main/java/org/springframework/beans/factory/support/DefaultListableBeanFactory.java:1422` `resetBeanDefinition`
  - `spring-beans/src/main/java/org/springframework/beans/factory/support/MergedBeanDefinitionPostProcessor.java:36` `postProcessMergedBeanDefinition`

- `Z02-25` AOT 工厂级贡献者（BeanFactoryInitializationAotProcessor）
  - `spring-context/src/main/java/org/springframework/context/aot/BeanFactoryInitializationAotContributions.java:83` `applyTo`
  - `spring-beans/src/main/java/org/springframework/beans/factory/aot/BeanFactoryInitializationAotProcessor.java:51` `processAheadOfTime`
  - `spring-beans/src/main/java/org/springframework/beans/factory/aot/BeanRegistrationsAotProcessor.java:30` `processAheadOfTime`
  - `spring-beans/src/main/java/org/springframework/beans/factory/aot/BeanRegistrationsAotContribution.java:68` `addInitializer`

- `Z02-26` AOT 单个 Bean 的贡献者（BeanRegistrationAotProcessor）
  - `spring-beans/src/main/java/org/springframework/beans/factory/aot/BeanDefinitionMethodGeneratorFactory.java:142` `processAheadOfTime`
  - `spring-beans/src/main/java/org/springframework/beans/factory/aot/BeanRegistrationAotContribution.java:46` `applyTo`
  - `spring-beans/src/main/java/org/springframework/beans/factory/aot/BeanDefinitionMethodGenerator.java:154` `applyTo`
  - `spring-beans/src/main/java/org/springframework/beans/factory/annotation/AutowiredAnnotationBeanPostProcessor.java:291` `processAheadOfTime`

- `Z03-18` 织入式给 new 出来的对象注入依赖（@Configurable 切面）
  - `spring-aspects/src/main/java/org/springframework/beans/factory/aspectj/AbstractDependencyInjectionAspect.aj:78` `beanConstruction`
  - `spring-aspects/src/main/java/org/springframework/beans/factory/aspectj/AbstractDependencyInjectionAspect.aj:104` `configureBean`
  - `spring-aspects/src/main/java/org/springframework/beans/factory/aspectj/AnnotationBeanConfigurerAspect.aj:65` `configureBean`
  - `spring-aspects/src/main/java/org/springframework/beans/factory/aspectj/GenericInterfaceDrivenDependencyInjectionAspect.aj:57` `configure`

- `Z17-06` 持久化单元后处理链 PersistenceUnitPostProcessor
  - `spring-orm/src/main/java/org/springframework/orm/jpa/persistenceunit/DefaultPersistenceUnitManager.java:664` `postProcessPersistenceUnitInfo`
  - `spring-orm/src/main/java/org/springframework/orm/jpa/persistenceunit/PersistenceUnitPostProcessor.java:28` `postProcessPersistenceUnitInfo`
  - `spring-orm/src/main/java/org/springframework/orm/jpa/persistenceunit/DefaultPersistenceUnitManager.java:388` `setPersistenceUnitPostProcessors`

- `Z19-02` 消息头初始化钩子 MessageHeaderInitializer
  - `spring-messaging/src/main/java/org/springframework/messaging/support/MessageHeaderInitializer.java:20` `initHeaders`
  - `spring-messaging/src/main/java/org/springframework/messaging/support/IdTimestampMessageHeaderInitializer.java:75` `initHeaders`
  - `spring-messaging/src/main/java/org/springframework/messaging/simp/broker/SimpleBrokerMessageHandler.java:360` `initHeaders`

- `Z22-04` 公共设置与定制回调下发到每个编解码器（initCodec/configureDefaultCodec/DefaultCodecConfig）
  - `spring-web/src/main/java/org/springframework/http/codec/support/BaseDefaultCodecs.java:518` `initCodec`
  - `spring-web/src/main/java/org/springframework/http/codec/support/BaseDefaultCodecs.java:609` `codecConsumer`
  - `spring-web/src/main/java/org/springframework/http/codec/support/BaseDefaultCodecs.java:850` `applyDefaultConfig`
  - `spring-web/src/main/java/org/springframework/http/codec/CodecConfigurer.java:330` `configureDefaultCodec`
  - `spring-web/src/main/java/org/springframework/http/codec/LoggingCodecSupport.java:26` `enableLoggingRequestDetails`

- `Z22-20` 请求创建时的初始化回调（ClientHttpRequestInitializer）
  - `spring-web/src/main/java/org/springframework/http/client/support/HttpAccessor.java:150` `initialize`
  - `spring-web/src/main/java/org/springframework/http/client/support/HttpAccessor.java:95` `sort`
  - `spring-web/src/main/java/org/springframework/http/client/ClientHttpRequestInitializer.java:32` `initialize`

- `Z24-11` 请求值后处理钩子（HttpRequestValues.Processor）
  - `spring-web/src/main/java/org/springframework/web/service/invoker/HttpServiceMethod.java:124` `requestValuesProcessor`
  - `spring-web/src/main/java/org/springframework/web/service/invoker/HttpRequestValues.java:227` `Processor`
  - `spring-web/src/main/java/org/springframework/web/service/invoker/HttpServiceProxyFactory.java:321` `HttpRequestValues`

- `Z24-12` 代理定制钩子（ProxyFactoryCustomizer）
  - `spring-web/src/main/java/org/springframework/web/service/invoker/HttpServiceProxyFactory.java:95` `serviceType`
  - `spring-web/src/main/java/org/springframework/web/service/invoker/HttpServiceProxyFactory.java:333` `ProxyFactoryCustomizer`

- `Z24-16` 服务组配置回调（HttpServiceGroupConfigurer / Groups）
  - `spring-web/src/main/java/org/springframework/web/service/registry/HttpServiceProxyRegistryFactoryBean.java:112` `configureGroups`
  - `spring-web/src/main/java/org/springframework/web/service/registry/HttpServiceGroupConfigurer.java:27` `configureGroups`
  - `spring-web/src/main/java/org/springframework/web/service/registry/HttpServiceProxyRegistryFactoryBean.java:198` `initialized`
  - `spring-web/src/main/java/org/springframework/web/client/support/RestClientHttpServiceGroupConfigurer.java:18` `RestClientHttpServiceGroupConfigurer`

- `Z25-16` 刷新前的上下文初始化器装配（ContextLoader.customizeContext）
  - `spring-web/src/main/java/org/springframework/web/context/ContextLoader.java:400` `customizeContext`
  - `spring-web/src/main/java/org/springframework/web/context/ContextLoader.java:407` `isInstance`
  - `spring-web/src/main/java/org/springframework/web/context/ContextLoader.java:417` `sort`
  - `spring-web/src/main/java/org/springframework/web/context/ContextLoader.java:419` `initialize`
  - `spring-context/src/main/java/org/springframework/context/ApplicationContextInitializer.java:38` `initialize`

- `Z26-22` 数据绑定器的建造与 @InitBinder
  - `spring-webflux/src/main/java/org/springframework/web/reactive/BindingContext.java:125` `createDataBinder`
  - `spring-webflux/src/main/java/org/springframework/web/reactive/BindingContext.java:136` `initBinder`
  - `spring-webflux/src/main/java/org/springframework/web/reactive/BindingContext.java:139` `initDataBinder`
  - `spring-webflux/src/main/java/org/springframework/web/reactive/result/method/annotation/InitBinderBindingContext.java:82` `invokeBinderMethod`
  - `spring-webflux/src/main/java/org/springframework/web/reactive/result/method/annotation/InitBinderBindingContext.java:93` `must not return a value`
  - `spring-webflux/src/main/java/org/springframework/web/reactive/result/ExtendedWebExchangeDataBinder.java:82` `getValuesToBind`
  - `spring-web/src/main/java/org/springframework/web/method/annotation/InitBinderDataBinderFactory.java:55` `initBinder`

- `Z26-23` 处理方法前的 @ModelAttribute 预填模型 ModelInitializer
  - `spring-webflux/src/main/java/org/springframework/web/reactive/result/method/annotation/ModelInitializer.java:65` `initModel`
  - `spring-webflux/src/main/java/org/springframework/web/reactive/result/method/annotation/ModelInitializer.java:98` `invoke`
  - `spring-webflux/src/main/java/org/springframework/web/reactive/result/method/annotation/ModelInitializer.java:118` `putIfAbsent`
  - `spring-webflux/src/main/java/org/springframework/web/reactive/result/method/annotation/ControllerMethodResolver.java:363` `getModelAttributeMethods`

- `Z29-06` 请求体/响应体改写切面（RequestBodyAdvice / ResponseBodyAdvice）
  - `spring-webmvc/src/main/java/org/springframework/web/servlet/mvc/method/annotation/RequestResponseBodyAdviceChain.java:129` `for`
  - `spring-webmvc/src/main/java/org/springframework/web/servlet/mvc/method/annotation/RequestResponseBodyAdviceChain.java:147` `isApplicableToBeanType`
  - `spring-webmvc/src/main/java/org/springframework/web/servlet/mvc/method/annotation/RequestBodyAdvice.java:33` `RequestBodyAdvice`
  - `spring-webmvc/src/main/java/org/springframework/web/servlet/mvc/method/annotation/ResponseBodyAdvice.java:34` `ResponseBodyAdvice`
  - `spring-webmvc/src/main/java/org/springframework/web/servlet/mvc/method/annotation/AbstractMessageConverterMethodProcessor.java:444` `beforeBodyWrite`

- `Z29-26` ProblemDetail 写出前的回调链（ErrorResponse.Interceptor）
  - `spring-webmvc/src/main/java/org/springframework/web/servlet/mvc/method/annotation/AbstractMessageConverterMethodProcessor.java:212` `for`
  - `spring-webmvc/src/main/java/org/springframework/web/servlet/mvc/method/annotation/AbstractMessageConverterMethodProcessor.java:213` `handleError`
  - `spring-webmvc/src/main/java/org/springframework/web/servlet/mvc/method/annotation/HttpEntityMethodProcessor.java:205` `invokeErrorResponseInterceptors`
  - `spring-webmvc/src/main/java/org/springframework/web/servlet/mvc/method/annotation/RequestMappingHandlerAdapter.java:387` `setErrorResponseInterceptors`
  - `spring-web/src/main/java/org/springframework/web/ErrorResponse.java:342` `Interceptor`
  - `spring-webflux/src/main/java/org/springframework/web/reactive/result/method/annotation/AbstractMessageWriterResultHandler.java:151` `errorResponseInterceptors`

- `Z30-14` 上下文定制器（ContextCustomizerFactory / ContextCustomizer）
  - `spring-test/src/main/java/org/springframework/test/context/support/AbstractTestContextBootstrapper.java:357` `createContextCustomizer`
  - `spring-test/src/main/java/org/springframework/test/context/support/AbstractContextLoader.java:178` `customizeContext`
  - `spring-test/src/main/java/org/springframework/test/context/MergedContextConfiguration.java:502` `contextCustomizers`
  - `spring-test/src/main/java/org/springframework/test/context/ContextCustomizerFactory.java:48` `createContextCustomizer`

- `Z31-05` 模拟请求构造流水线（RequestBuilder 与 RequestPostProcessor）
  - `spring-test/src/main/java/org/springframework/test/web/servlet/MockMvc.java:154` `perform`
  - `spring-test/src/main/java/org/springframework/test/web/servlet/MockMvc.java:156` `merge`
  - `spring-test/src/main/java/org/springframework/test/web/servlet/MockMvc.java:178` `postProcessRequest`
  - `spring-test/src/main/java/org/springframework/test/web/servlet/request/AbstractMockHttpServletRequestBuilder.java:1052` `postProcessRequest`
  - `spring-test/src/main/java/org/springframework/test/web/servlet/request/RequestPostProcessor.java:33` `postProcessRequest`

- `Z31-10` 打包配置的配置器（MockMvcConfigurer / MockServerConfigurer / WebTestClientConfigurer）
  - `spring-test/src/main/java/org/springframework/test/web/servlet/setup/AbstractMockMvcBuilder.java:173` `beforeMockMvcCreated`
  - `spring-test/src/main/java/org/springframework/test/web/reactive/server/AbstractMockServerSpec.java:91` `beforeServerCreated`
  - `spring-test/src/main/java/org/springframework/test/web/servlet/setup/MockMvcConfigurer.java:53` `beforeMockMvcCreated`
  - `spring-test/src/main/java/org/springframework/test/web/servlet/setup/SharedHttpSessionConfigurer.java:34` `MockMvcConfigurer`
  - `spring-test/src/main/java/org/springframework/test/web/reactive/server/UserWebTestClientConfigurer.java:51` `WebTestClientConfigurer`
