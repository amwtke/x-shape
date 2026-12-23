# 规格卡以外的新写法：Spring Framework 里的全部实例

[← X12 钩子](README.md)

> 由 `tools/arch_build.py` 生成，不要手改。源码 `v7.1.1 @ e800fef56002`。

共 20 处。点实例名看它的卡片：说明、逐字源码、归类依据。要写代码，看每种写法下面列的例子页。

## 让各模块往同一个对象上加配置（回调不返回值）

「建客户端时各模块都能往上加超时、打点」「对象交付前让扩展方再改一下」「每个新请求统一补几个头」。 别用的时候：每次调用时在前后打点、限流、缓存：用 S41 那两行（这里只在造对象时配一次）。回调要能整个换掉对象：用「前一个改完交给下一个」。各模块只出自己那份数据、要查重名：用「各家各出一份」。

照着写：[装配时让各家依次改同一个对象（ProxyFactoryCustomizer）](NEW-mutate-in-place.md)

**贴合（11）**

| 实例 | 解决什么 | 写错了谁来拦 |
|---|---|---|
| [合并定义后处理与重置通知（MergedBeanDefinitionPostProcessor）](cases/Z01-09.md) `Z01-09` | 让后处理器在首次创建前检查并补充合并定义（如登记外部管理的注入点），定义变了时清掉自己的缓存。 | 运行时：处理抛错包成 BeanCreationException；忘记实现重置无人检查。 |
| [持久化单元后处理链 PersistenceUnitPostProcessor](cases/Z17-06.md) `Z17-06` | 引导 EntityManagerFactory 之前，让使用者改持久化单元定义。 | 编译器查签名；后处理之后若单元名与已登记的重复且不允许覆盖，启动时抛 IllegalStateException；后处理器抛异常会中断启动；改出的其它内容由 JPA 提供方检查。 |
| [请求创建时的初始化回调（ClientHttpRequestInitializer）](cases/Z22-20.md) `Z22-20` | 不需要包住整个调用，只想给每个新请求补头、属性。 | 编译器查签名，其余无。 |
| [请求值后处理钩子（HttpRequestValues.Processor）](cases/Z24-11.md) `Z24-11` | 参数解析完、发请求前，让扩展按方法和实参再改请求值。 | 编译器查签名；其余无，仅约定。 |
| [代理定制钩子（ProxyFactoryCustomizer）](cases/Z24-12.md) `Z24-12` | 生成每个接口代理前让使用者改 ProxyFactory，例如加 AOP 拦截器。 | 编译器查签名；其余无。 |
| [服务组配置回调（HttpServiceGroupConfigurer / Groups）](cases/Z24-16.md) `Z24-16` | 应用在代理生成前按组定制客户端 builder 和代理工厂 builder。 | 编译器限定 builder 类型；客户端 builder 已创建后再 initClient 抛 "already initialized"。 |
| [刷新前的上下文初始化器装配（ContextLoader.customizeContext）](cases/Z25-16.md) `Z25-16` | refresh 之前让外部代码改上下文。 | 启动时：类不存在、没实现接口、泛型类型与上下文不符都抛 ApplicationContextException。 |
| [数据绑定器的建造与 @InitBinder](cases/Z26-22.md) `Z26-22` | 每次绑定前按固定次序配置绑定器。 | 运行时：@InitBinder 有返回值抛 IllegalStateException；WebFlux 还禁止往模型里加属性（MVC 侧无此检查）。 |
| [ProblemDetail 写出前的回调链（ErrorResponse.Interceptor）](cases/Z29-26.md) `Z29-26` | 错误响应写出前，应用要统一记录或补充 ProblemDetail，不必改各个异常处理方法。 | 无，仅约定：异常被静默忽略，不记日志；清单顺序即调用顺序。 |
| [上下文定制器（ContextCustomizerFactory / ContextCustomizer）](cases/Z30-14.md) `Z30-14` | 模拟 bean、动态属性、WebSocket 容器等要在 refresh 之前改上下文，且改法不同的测试不能共用缓存。 | 无，仅约定：没写 equals/hashCode 只会让缓存不命中或错误共用，没有检查。 |
| [打包配置的配置器（MockMvcConfigurer / MockServerConfigurer / WebTestClientConfigurer）](cases/Z31-10.md) `Z31-10` | 第三方把一组测试设置打成一个对象，使用者一句 apply 接上。 | 编译器查签名；两个回调都有空默认实现；用错场合运行时 Assert.state 报错（UserWebTestClientConfigurer）。 |

**部分（3）**

| 实例 | 解决什么 | 和标准写法差在哪 |
|---|---|---|
| [织入式给 new 出来的对象注入依赖（@Configurable 切面）](cases/Z03-18.md) `Z03-18` | 不经容器创建的对象也能按 bean 定义装配。 | 固定点是对象的构造和反序列化，靠织入插进去；每个切面只有一个 configureBean，没有登记清单和次序，也没有返回值接力。S20 只通知、这里是要改对象；S22 要裁决；S41 要同接口套层。没织入或没启用时静默不装配。 |
| [消息头初始化钩子 MessageHeaderInitializer](cases/Z19-02.md) `Z19-02` | 框架内部新建消息时，让使用者统一决定 id、时间戳等头怎么生成。 | 只有一个可空的槽位，不是链，也没有返回值；每个组件要各自装入。S20 只通知、这里是改访问器；S22 要裁决；S41 要同接口套层。 |
| [公共设置与定制回调下发到每个编解码器（initCodec/configureDefaultCodec/DefaultCodecConfig）](cases/Z22-04.md) `Z22-04` | 内存上限、是否打印请求明细这类设置要一处设定、所有编解码器一致，并允许使用者对每个内置实例再加工。 | 现有变体都装不下：S20 只通知，这里回调的目的就是改结果；S22 要裁决和合并规则，这里没有；S41 要一层包一层，这里是框架拿着清单挨个调。内置设置靠 instanceof 清单下发（519 起），不是登记的回调；新类型漏写无人查。 |


## 前一个改完交给下一个接着改（回调返回新值）

「发出前依次补字段、签名、加密」「后一步要看到前一步的结果」「某个模块可能整个换掉这个对象」。 别用的时候：回调要能拦下整件事：用 S22。要看调用结果、要重试、要在动作前后都做事：用 S41。

照着写：[一个改完交给下一个接着改（RequestPostProcessor）](NEW-relay-rewrite.md)

**贴合（3）**

| 实例 | 解决什么 | 写错了谁来拦 |
|---|---|---|
| [BeanPostProcessor 初始化前后处理链](cases/Z01-05.md) `Z01-05` | 让别的模块在每个 bean 初始化前后改它或换成代理。 | 运行时：抛异常则创建失败；处在循环引用里的单例，别的 bean 已拿到原始对象、后处理器却把它换成包装对象时，抛 BeanCurrentlyInCreationException（allowRawInjectionDespiteWrapping 打开则放过）。返回类型不对要到使用处才暴露。 |
| [请求体/响应体改写切面（RequestBodyAdvice / ResponseBodyAdvice）](cases/Z29-06.md) `Z29-06` | 不改控制器就能在读请求体前后、写响应体前统一加工数据或补充序列化提示。 | 编译器：接口方法必须实现（RequestBodyAdviceAdapter 给默认）。运行时：返回错误类型的对象要到后续使用时才失败，框架不检查。 |
| [模拟请求构造流水线（RequestBuilder 与 RequestPostProcessor）](cases/Z31-05.md) `Z31-05` | 每次 perform 的请求要叠加全局默认值、按构造器生成，再让第三方补充认证、会话等内容。 | 编译器查签名；运行时缺 uri、无法合并的父类型会报错；后处理器返回什么不检查。 |


## 各家各出一份，框架收齐再合并使用

「页面上的公共数据由各模块提供」「各模块各自报一份清单，汇总后统一生成」「同名了以谁为准」。 别用的时候：后一个依赖前一个的结果：用接力那一行。各家只给过不过和原因：用 S22。各家做自己的事、不要返回值：用 S20。要长期挂着、合成一个生效值：用 X13 的约束聚合。

照着写：[各家各出一份，框架收齐合并（ModelInitializer）](NEW-collect-contributions.md)

**贴合（3）**

| 实例 | 解决什么 | 写错了谁来拦 |
|---|---|---|
| [AOT 工厂级贡献者（BeanFactoryInitializationAotProcessor）](cases/Z02-25.md) `Z02-25` | 构建期让各模块把运行时本要做的工厂初始化改成生成代码。 | 编译器查签名；构建时处理器抛异常会带上处理器类名包成 AotProcessingException（AotException 原样抛出）；生成代码本身的错误要到编译生成物时才暴露。 |
| [AOT 单个 Bean 的贡献者（BeanRegistrationAotProcessor）](cases/Z02-26.md) `Z02-26` | 构建期为每条 Bean 定义生成注册方法，各处理器可追加注入、生命周期等代码。 | 构建时：带实例供应器的定义、找不到构造器抛 AotBeanProcessingException。 |
| [处理方法前的 @ModelAttribute 预填模型 ModelInitializer](cases/Z26-23.md) `Z26-23` | 调用处理方法前先把公共数据放进模型。 | 运行时：处理方法要求的会话属性在会话里没有时抛异常；返回值同名不报错，后到的被丢弃。 |

