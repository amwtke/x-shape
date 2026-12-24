# 对不上任何构形的机制

[← 总览](README.md)

> 由 `tools/arch_build.py` 生成，不要手改。源码 `v4.2.1 @ 7d86639408f0`。

共 46 处。多数是写死的规则或单个协定，不必勉强套构形；反复出现的主题列在前面，等更多框架的证据再决定要不要立新构形。

## 反复出现的主题

| 主题 | 怎么认 | 证据 |
|---|---|---|
| **缺省从严，放宽要显式写** | 使用者什么都不写时拿到的是不是最严的行为，放宽必须写出开关、前缀或自己声明一份顶掉？ | `Z02-06`、`Z23-02`、`Z24-20`、`Z12-03`、`Z19-18` |
| **对外回显的敏感内容缺省不给或遮盖** | 这段代码是否在内容离开进程前（错误响应、管理端点、访问记录）按开关或调用者身份删掉、遮住字段？ | `Z21-02`、`Z15-05`、`Z15-22`、`Z15-23`、`Z16-10` |
| **对外部输入的安全缺省与净化** | 是否在框架边界上写死地关掉或拦掉外来内容里的危险部分（XML 外部实体、条目名越界），靠各处手写、漏写无人发现？ | `Z09-20`、`Z11-12`、`Z13-23`、`Z25-17` |
| **外来数据进门先按写死的限制拒收** | 是否在解析或采信外部数据时按写死的名单或一致性比对直接拒绝，且没有登记新规则的入口？ | `Z13-13`、`Z10-18` |
| **本机文件与管理通道缺省只给属主** | 落盘的临时目录、口令文件是否一建就收紧到仅属主，复用前还验属主或只绑本机？ | `Z05-16`、`Z12-09` |
| **撞名、缺项或写了不生效就直接报错** | 问题是不是「照现在的写法会被悄悄忽略或只能猜一个」，框架改为抛错并要求补清楚？ | `Z02-07`、`Z03-14`、`Z16-09`、`Z22-14`、`Z28-04`、`Z25-07` |
| **几层设置叠成一份，后面的盖前面的** | 主要工作是否只是按写死的先后把几份同类设置叠起来（或先到先得），没有插手点也没有格式翻译？ | `Z04-09`、`Z09-10`、`Z18-10`、`Z18-11` |
| **只在有值时写过去，不盖对方的缺省和使用者的值** | 往别人的对象或清单里写值时，是否约定「没给就不写、已有就不盖」？ | `Z03-15`、`Z12-02` |
| **构建期固化、运行期照读** | 是否由构建工具把顺序、位置或解析结果写进产物，运行期按固定格式直接读、不再推算？ | `Z04-12`、`Z10-04`、`Z11-04` |
| **固定接口之外捎带上下文** | 这个值是不是不进方法签名，靠线程变量或静态字段传到深处，且放错、忘清都没人查？ | `Z10-17`、`Z23-14` |

## 清单

| 机制 | 解决什么 | 为什么对不上 | 位置 |
|---|---|---|---|
| **缺了就报错，只有标了 optional: 才放过（ConfigDataNotFoundAction）** `Z02-06` | 配置位置写错时默认让应用起不来，避免悄悄用缺省值运行。 |  | `ConfigDataNotFoundAction.java:27`、`ConfigDataImporter.java:148`、`ConfigDataEnvironment.java:137` |
| **用未激活文档里的值决定激活条件就报错（InactiveSourceChecker）** `Z02-07` | 激活条件和 profile 要靠配置本身算出来，写在未生效文档里的相关值会悄悄不起作用，框架改为直接失败。 |  | `ConfigDataEnvironmentContributors.java:318`、`ConfigDataEnvironmentContributorPlaceholdersResolver.java:74`、`ConfigDataEnvironment.java:97` |
| **互斥配置项检查（MutuallyExclusiveConfigurationPropertiesException 静态入口）** `Z03-14` | 几个配置项只能配一个，各模块用同一个入口检查并给出一致的报错。 |  | `MutuallyExclusiveConfigurationPropertiesException.java:106`、`MutuallyExclusiveConfigurationPropertiesException.java:109`、`MutuallyExclusiveConfigurationPropertiesException.java:116` |
| **链式条件赋值工具（PropertyMapper：from → when → to）** `Z03-15` | 把属性对象的值搬到第三方对象上时，只在有值且满足条件时调 setter，保留对方的默认值。 |  | `PropertyMapper.java:101`、`PropertyMapper.java:280`、`PropertyMapper.java:350` |
| **Logback 配置的 Spring 扩展元素（SpringBootJoranConfigurator）** `Z04-11` | 让 XML 配置能按 profile 取舍片段、能读 Spring 环境属性。 | SpringBootJoranConfigurator.java 覆盖 Logback 的三个钩子，往 Logback 自己的元素表、处理器表里加 springProperty、springProfile 两项；解释流程和登记表都是第三方的，Boot 没有给使用者开任何登记口，固定流程和扩展点两样都不是它的。它是对外部扩展口的一次实现。 | `SpringBootJoranConfigurator.java:84`、`SpringBootJoranConfigurator.java:89`、`SpringBootJoranConfigurator.java:101` |
| **Logback 配置模型在构建期固化、运行期回放（LogbackConfigurationAotContribution）** `Z04-12` | 原生镜像或 AOT 运行时不再解析 XML。 |  | `SpringBootJoranConfigurator.java:131`、`SpringBootJoranConfigurator.java:121`、`SpringBootJoranConfigurator.java:435` |
| **按可用参数实例化扩展实现（Instantiator）** `Z05-12` | 清单里点名的实现类构造器各不相同，框架按自己手里有的对象给它们传参。 | Instantiator.java:180-208 只做「类名加载、按可给参数挑构造器、失败处理、排序」，清单由调用方给（如 ReflectionEnvironmentPostProcessorsFactory.java:55）；不解决清单怎么来，是别的机制用的实例化工具。 | `Instantiator.java:181`、`Instantiator.java:199`、`Instantiator.java:191` |
| **按应用身份隔离的临时目录（ApplicationTemp）** `Z05-16` | 同一台机器上同一应用重启后要拿到同一个临时目录，别的用户不能预先占用。 |  | `ApplicationTemp.java:118`、`ApplicationTemp.java:119`、`ApplicationTemp.java:144` |
| **条件判断报告（ConditionEvaluationReport）** `Z06-12` | 把每个类和方法为什么装、为什么没装记下来，供启动日志、端点和失败分析查。 |  | `ConditionEvaluationReport.java:71`、`ConditionEvaluationReport.java:170`、`ConditionEvaluationReport.java:107` |
| **启动失败当作结果来断言（ApplicationContextAssertProvider 动态代理）** `Z08-13` | 启动失败本身也是要测的行为：上下文起不来时仍要拿到一个可断言的对象。 |  | `AssertProviderApplicationContextInvocationHandler.java:54`、`AssertProviderApplicationContextInvocationHandler.java:148`、`ApplicationContextAssert.java:72` |
| **多份元数据合并成可查询仓库（ConfigurationMetadataRepositoryJsonBuilder）** `Z09-10` | 工具要把一堆 jar 里的元数据合成一份，按组和属性查。 |  | `ConfigurationMetadataRepositoryJsonBuilder.java:75`、`SimpleConfigurationMetadataRepository.java:80`、`RawConfigurationMetadata.java:46` |
| **写出生成结果的保护：不越出目标目录、不默认覆盖（ProjectGenerator）** `Z09-20` | 压缩包和文件名来自远端服务，解到本地不能写到目录外，也不能悄悄盖掉已有文件。 |  | `ProjectGenerator.java:107`、`ProjectGenerator.java:112`、`ProjectGenerator.java:131` |
| **构建期写好的类路径索引 ClassPathIndexFile（classpath.idx）** `Z10-04` | 解开的目录里没有 jar 内条目的天然顺序，要靠构建时写下的清单还原类路径顺序。 |  | `Launcher.java:124`、`ClassPathIndexFile.java:39`、`ExecutableArchiveLauncher.java:44` |
| **类加载期间的「找不到」快速返回（Optimizations 线程标志）** `Z10-17` | 类加载器会对大量 jar 逐个试探，为每次没找到都造异常和读内容太贵。 |  | `JarUrlClassLoader.java:127`、`Optimizations.java:15`、`JarUrlConnection.java:316` |
| **嵌套 jar 的签名信息读取与一致性比对 SecurityInfo / JarEntriesStream** `Z10-18` | 要给出条目的证书和签名者，又不能让 JDK 验过的内容和加载器按目录读到的内容不是同一份。 |  | `SecurityInfo.java:54`、`SecurityInfo.java:83`、`JarEntriesStream.java:94` |
| **原地重打包：先把原件改名留底，再写新包（Repackager.repackage）** `Z11-01` | 重打包的输出路径和输入是同一个文件时，不能边读边覆盖。 | Repackager.java:99-125 的步骤固定写在一个方法里：输出与输入是同一文件时先把原件改名留底，再直接往目标路径写；没有给使用者的扩展点。最接近 X06/S11 和 X05/S09，两者的固定流程都对不上。 | `Repackager.java:99`、`Repackager.java:112`、`Repackager.java:105` |
| **可执行包的格式约定：嵌套库不压缩、解压标记、清单属性与索引文件** `Z11-04` | 打包方写出的东西要能被运行期加载器直接读，两边靠固定格式对上。 |  | `AbstractJarWriter.java:334`、`AbstractJarWriter.java:336`、`AbstractJarWriter.java:143` |
| **可重现产物：固定时间戳与固定顺序** `Z11-05` | 同样的输入要打出逐字节相同的包和镜像层。 |  | `Packager.java:533`、`JarWriter.java:65`、`TarArchive.java:33` |
| **解包和转包时校验归档条目名** `Z11-12` | 把外来压缩包的条目搬进镜像前，不让条目名跳到别处。 |  | `ZipFileTarArchive.java:89`、`TarGzipBuildpack.java:88`、`ImageBuildpack.java:157` |
| **框架只给缺省值，不盖使用者的值（convention / putIfAbsent）** `Z12-02` | 插件在任务上预填主类、目标版本、归档分类名、清单属性、启动脚本参数等，使用者在构建脚本里显式写的值要能胜出，并且取值推迟到任务执行时。 |  | `BootArchiveSupport.java:81`、`JavaPluginAction.java:174`、`JavaPluginAction.java:241` |
| **开发期依赖从产物类路径里剔除（developmentOnly / testAndDevelopmentOnly）** `Z12-03` | devtools 一类只在开发时用的依赖，不能进可执行包、AOT 类路径和原生镜像。 |  | `JavaPluginAction.java:163`、`WarPluginAction.java:75`、`SpringBootAotPlugin.java:179` |
| **start/stop 之间的本机管理通道：一次性口令加只限属主的文件** `Z12-09` | stop 目标要能远程关掉 start 起的应用，但不能让本机其他用户连上这个管理口。 |  | `StartMojo.java:121`、`StartMojo.java:174`、`StopMojo.java:86` |
| **不带应用类加载器引用的线程接力 LeakSafeThread** `Z13-06` | 重启时旧类加载器要能被回收，所以执行停起的线程和长期后台线程不能从应用线程派生。 |  | `Restarter.java:604`、`Restarter.java:426`、`Restarter.java:625` |
| **远程上传内容的反序列化白名单 ClassLoaderFilesObjectInputFilter** `Z13-13` | 上传体是 Java 序列化数据，不能让它造出任意类。 |  | `HttpRestartServer.java:70`、`HttpRestartServer.java:84`、`HttpRestartServer.java:99` |
| **解包路径越界与目标目录检查 assertFileIsContainedInDirectory** `Z13-23` | 归档里的条目名或层名可能带 ..，不能写到目标目录外面。 |  | `ExtractCommand.java:395`、`ExtractCommand.java:483`、`ExtractCommand.java:555` |
| **记录项名单与敏感头裁剪 Include / HeadersFilter** `Z15-05` | 记录里哪些内容能留由一张名单决定，缺省只留耗时和请求、响应头，Cookie、Authorization、身份、会话号要显式打开。 |  | `HttpExchange.java:258`、`HttpExchange.java:432`、`Include.java:67` |
| **关闭端点：先回应，再另起线程延迟关闭 ShutdownEndpoint** `Z15-21` | 在处理请求的线程里直接关容器，调用方收不到回应。 | ShutdownEndpoint.java:35-56 只是在 finally 里起新线程、睡 500 毫秒、close；没有登记、没有固定边界、没有任何可填位置，也不保证回应已发出。是一处一次性写法，问题沾边但固定流程和扩展点两样都对不上。 | `ShutdownEndpoint.java:42`、`ShutdownEndpoint.java:50`、`ShutdownEndpoint.java:56` |
| **环境端点：逐属性源取值、遮盖并标出处 EnvironmentEndpoint** `Z15-22` | 要看清一个属性的值来自哪里、谁压过谁，又不能把秘密原样露出去。 |  | `EnvironmentEndpoint.java:197`、`EnvironmentEndpoint.java:187`、`EnvironmentEndpoint.java:134` |
| **配置属性端点：序列化各绑定对象、逐叶遮盖并给出输入来源 ConfigurationPropertiesReportEndpoint** `Z15-23` | 列出每个 @ConfigurationProperties 对象的当前值和它是从哪个配置项绑进来的。 |  | `ConfigurationPropertiesReportEndpoint.java:213`、`ConfigurationPropertiesReportEndpoint.java:176`、`ConfigurationPropertiesReportEndpoint.java:233` |
| **软件清单的来源汇总与登记 SbomEndpoint** `Z15-26` | 应用自带的、构建工具放进去的、使用者另加的清单，按固定先后收成一张 id 表。 | SbomEndpoint.java:58-98 只是一个端点把配置项、附加项、固定探测位置合进一张 id→资源的 map；没有别处复用的流程，加一行就是加一条普通配置，够不上表驱动。 | `SbomEndpoint.java:81`、`SbomEndpoint.java:112`、`SbomEndpoint.java:90` |
| **分组成员名的启动期核对（HealthContributorMembershipValidator）** `Z16-09` | 分组里写错一个检查名，这一组就悄悄少查一项。 |  | `HealthContributorMembershipValidator.java:60`、`HealthContributorMembershipValidator.java:81`、`HealthEndpointConfiguration.java:70` |
| **按调用者身份决定健康明细露多少（Show / 分组的 showComponents、showDetails）** `Z16-10` | 健康明细里有路径、地址、异常消息，不是谁都能看。 |  | `HealthEndpointSupport.java:97`、`HealthEndpointSupport.java:101`、`HealthEndpointSupport.java:196` |
| **资源属性的分层合并 OpenTelemetryResourceAttributes** `Z18-10` | 链路、日志、指标要带同一份资源属性，来源有环境变量、配置和应用名，要有确定的覆盖顺序。 |  | `OpenTelemetryResourceAttributes.java:87`、`OpenTelemetryResourceAttributes.java:92`、`OpenTelemetryResourceAttributes.java:122` |
| **OTLP 通用段与分信号段的回落 OtlpProperties** `Z18-11` | 端点、请求头、压缩可以只写一次通用值，某一类信号需要时单独覆盖。 |  | `OtlpProperties.java:70`、`OtlpProperties.java:87`、`OtlpProperties.java:107` |
| **内嵌 Tomcat 缺省从严：静态资源只读、不对外提供启动器类** `Z19-18` | 文档根是解开的归档时，不能把框架自己的启动器类当静态文件发出去。 |  | `TomcatServletWebServerFactory.java:589`、`TomcatServletWebServerFactory.java:185`、`TomcatServletWebServerFactory.java:263` |
| **错误细节缺省不给，按配置或请求参数放行（ErrorAttributeOptions）** `Z21-02` | 决定堆栈、异常类名、消息、校验明细、路径哪些能出现在错误响应里。 |  | `ErrorAttributeOptions.java:81`、`DefaultErrorAttributes.java:88`、`BasicErrorController.java:130` |
| **DispatcherServlet 挂载路径的单一来源（DispatcherServletPath）** `Z21-18` | 错误页注册、端点 Servlet、安全匹配器都要知道 DispatcherServlet 挂在哪个前缀下，各自拼会不一致。 |  | `DispatcherServletPath.java:34`、`DispatcherServletRegistrationBean.java:36`、`DispatcherServletRegistrationBean.java:46` |
| **模拟服务器延后绑定，一对多时拒绝（MockRestServiceServerAutoConfiguration、MockServerRestClient/RestTemplateCustomizer）** `Z22-14` | 测试里注入一个 MockRestServiceServer，但真正要绑的客户端是之后才造出来的，而且可能不止一个。 |  | `MockRestServiceServerAutoConfiguration.java:140`、`MockRestServiceServerAutoConfiguration.java:101`、`MockServerRestClientCustomizer.java:106` |
| **默认用户与兜底认证管理器（UserDetailsServiceAutoConfiguration、denyAll）** `Z23-02` | 安全依赖在、却没人提供用户来源时，给一个内存用户 user 和随机口令；响应式下另有一个谁都拒绝的认证管理器垫底。 |  | `UserDetailsServiceAutoConfiguration.java:47`、`MissingAlternativeUserDetailsManagerOrUserPropertiesConfigured.java:25`、`SecurityProperties.java:42` |
| **SSL 证书包接到 JNDI 的全局套接字工厂，并拦下冲突配置（LdapSslSocketFactory）** `Z23-14` | JNDI 只认一个类名来造套接字，拿不到对象：用一个进程级静态位置把证书包递过去。 |  | `LdapAutoConfiguration.java:104`、`LdapAutoConfiguration.java:112`、`LdapSslSocketFactory.java:55` |
| **测试时换成内嵌库（TestDatabaseAutoConfiguration 的 Replace 策略）** `Z24-20` | 切片测试缺省不能连到应用配置的真实库，但指向测试专用库（服务连接容器、动态属性、jdbc:tc:）时要保留。 |  | `TestDatabaseAutoConfiguration.java:137`、`TestDatabaseAutoConfiguration.java:171`、`TestDatabaseAutoConfiguration.java:212` |
| **后台引导所需执行器的要求与兜底（requireBootstrapExecutor）** `Z25-07` | 选了异步或延迟引导就必须有一个执行器；要求可能来自 JPA 属性，也可能来自 Spring Data 属性。 |  | `EntityManagerFactoryBuilder.java:359`、`EntityManagerFactoryBuilder.java:178`、`JpaBaseConfiguration.java:121` |
| **jOOQ Settings 从 XML 加载时关掉 DTD（JaxbSettingsLoader）** `Z25-17` | 外部 XML 设置文件解析要防实体注入。 |  | `JooqAutoConfiguration.java:155`、`JooqAutoConfiguration.java:140`、`JooqAutoConfiguration.java:121` |
| **驱动吃不下的 SSL 选项直接拒绝（Cassandra、Couchbase、MongoDB）** `Z27-12` | SSL 证书包是统一描述，但各驱动能接收的选项不同；配了驱动用不上的选项时报错，不静默忽略。 | CouchbaseAutoConfiguration.java:166、StandardMongoClientSettingsBuilderCustomizer.java:50、CassandraAutoConfiguration.java:129 各写一句断言，框架里没有能力声明、求交或兜底的固定流程，也没有扩展点，固定流程和扩展点两样都对不上。同样写法还见于 gRPC 客户端与服务端、LDAP、OTLP、Simple HTTP；归主题「下游表达不了的选项当场拒绝，不静默忽略」。 | `CouchbaseAutoConfiguration.java:166`、`StandardMongoClientSettingsBuilderCustomizer.java:50`、`CassandraAutoConfiguration.java:129` |
| **缓存端点跨管理器按名查找，重名拒绝（CachesEndpoint / NonUniqueCacheException）** `Z28-04` | 多个缓存管理器下可能有同名缓存，查看或清除单个缓存时不能随便挑一个。 |  | `CachesEndpoint.java:123`、`CachesEndpoint.java:103`、`CachesEndpointWebExtension.java:39` |
| **校验器的来源挑选与包装（ValidatorAdapter.get）** `Z28-13` | Web 层需要一个 Spring Validator：可能是使用者给的、容器里已有的，或要现建一个；对不是自己建的对象不能代管生命周期。 | ValidatorAdapter.java:98-110 取校验器只有两个 if，够不上挑选流程；可记的是 :68、:75、:82「借来的实例不转发生命周期回调」，没有扩展点，请 R24 归主题。 | `ValidatorAdapter.java:98`、`ValidatorAdapter.java:107`、`ValidatorAdapter.java:75` |

## 完整位置

- `Z02-06` 缺了就报错，只有标了 optional: 才放过（ConfigDataNotFoundAction）
  - `core/spring-boot/src/main/java/org/springframework/boot/context/config/ConfigDataNotFoundAction.java:27` `throw`
  - `core/spring-boot/src/main/java/org/springframework/boot/context/config/ConfigDataImporter.java:148` `isOptional`
  - `core/spring-boot/src/main/java/org/springframework/boot/context/config/ConfigDataEnvironment.java:137` `FAIL`
  - `core/spring-boot/src/main/java/org/springframework/boot/context/config/ConfigDataEnvironment.java:389` `notFoundAction`
  - `core/spring-boot/src/main/java/org/springframework/boot/context/config/ConfigTreeConfigDataLocationResolver.java:47` `ConfigDataLocationNotFoundException`

- `Z02-07` 用未激活文档里的值决定激活条件就报错（InactiveSourceChecker）
  - `core/spring-boot/src/main/java/org/springframework/boot/context/config/ConfigDataEnvironmentContributors.java:318` `throwIfPropertyFound`
  - `core/spring-boot/src/main/java/org/springframework/boot/context/config/ConfigDataEnvironmentContributorPlaceholdersResolver.java:74` `InactiveConfigDataAccessException`
  - `core/spring-boot/src/main/java/org/springframework/boot/context/config/ConfigDataEnvironment.java:97` `FAIL_ON_BIND_TO_INACTIVE_SOURCE`
  - `core/spring-boot/src/main/java/org/springframework/boot/context/config/InactiveConfigDataAccessException.java:118` `InactiveConfigDataAccessException`

- `Z03-14` 互斥配置项检查（MutuallyExclusiveConfigurationPropertiesException 静态入口）
  - `core/spring-boot/src/main/java/org/springframework/boot/context/properties/source/MutuallyExclusiveConfigurationPropertiesException.java:106` `throwIfMultipleMatchingValuesIn`
  - `core/spring-boot/src/main/java/org/springframework/boot/context/properties/source/MutuallyExclusiveConfigurationPropertiesException.java:109` `accept`
  - `core/spring-boot/src/main/java/org/springframework/boot/context/properties/source/MutuallyExclusiveConfigurationPropertiesException.java:116` `throw`
  - `module/spring-boot-grpc-server/src/main/java/org/springframework/boot/grpc/server/autoconfigure/NettyAddress.java:41` `throwIfMultipleNonNullValuesIn`

- `Z03-15` 链式条件赋值工具（PropertyMapper：from → when → to）
  - `core/spring-boot/src/main/java/org/springframework/boot/context/properties/PropertyMapper.java:101` `sourceOperator`
  - `core/spring-boot/src/main/java/org/springframework/boot/context/properties/PropertyMapper.java:280` `test`
  - `core/spring-boot/src/main/java/org/springframework/boot/context/properties/PropertyMapper.java:350` `NullPointerException`
  - `core/spring-boot/src/main/java/org/springframework/boot/context/properties/PropertyMapper.java:73` `alwaysApplying`

- `Z04-11` Logback 配置的 Spring 扩展元素（SpringBootJoranConfigurator）
  - `core/spring-boot/src/main/java/org/springframework/boot/logging/logback/SpringBootJoranConfigurator.java:84` `performCheck`
  - `core/spring-boot/src/main/java/org/springframework/boot/logging/logback/SpringBootJoranConfigurator.java:89` `addHandler`
  - `core/spring-boot/src/main/java/org/springframework/boot/logging/logback/SpringBootJoranConfigurator.java:101` `addRule`
  - `core/spring-boot/src/main/java/org/springframework/boot/logging/logback/SpringProfileModelHandler.java:43` `deepMarkAsSkipped`
  - `core/spring-boot/src/main/java/org/springframework/boot/logging/logback/SpringPropertyModelHandler.java:48` `addError`

- `Z04-12` Logback 配置模型在构建期固化、运行期回放（LogbackConfigurationAotContribution）
  - `core/spring-boot/src/main/java/org/springframework/boot/logging/logback/SpringBootJoranConfigurator.java:131` `LogbackConfigurationAotContribution`
  - `core/spring-boot/src/main/java/org/springframework/boot/logging/logback/SpringBootJoranConfigurator.java:121` `processModel`
  - `core/spring-boot/src/main/java/org/springframework/boot/logging/logback/SpringBootJoranConfigurator.java:435` `equals`
  - `core/spring-boot/src/main/java/org/springframework/boot/logging/logback/LogbackLoggingSystem.java:216` `configureUsingAotGeneratedArtifacts`

- `Z05-12` 按可用参数实例化扩展实现（Instantiator）
  - `core/spring-boot/src/main/java/org/springframework/boot/util/Instantiator.java:181` `sorted`
  - `core/spring-boot/src/main/java/org/springframework/boot/util/Instantiator.java:199` `CONSTRUCTOR_COMPARATOR`
  - `core/spring-boot/src/main/java/org/springframework/boot/util/Instantiator.java:191` `handleFailure`
  - `core/spring-boot/src/main/java/org/springframework/boot/util/Instantiator.java:241` `add`
  - `core/spring-boot/src/main/java/org/springframework/boot/util/Instantiator.java:309` `handleFailure`

- `Z05-16` 按应用身份隔离的临时目录（ApplicationTemp）
  - `core/spring-boot/src/main/java/org/springframework/boot/system/ApplicationTemp.java:118` `this.path == null`
  - `core/spring-boot/src/main/java/org/springframework/boot/system/ApplicationTemp.java:119` `generateHash`
  - `core/spring-boot/src/main/java/org/springframework/boot/system/ApplicationTemp.java:144` `DIRECTORY_PERMISSIONS`
  - `core/spring-boot/src/main/java/org/springframework/boot/system/ApplicationTemp.java:168` `directoryOwner`
  - `module/spring-boot-web-server/src/main/java/org/springframework/boot/web/server/servlet/SessionStoreDirectory.java:37` `ApplicationTemp`

- `Z06-12` 条件判断报告（ConditionEvaluationReport）
  - `core/spring-boot-autoconfigure/src/main/java/org/springframework/boot/autoconfigure/condition/ConditionEvaluationReport.java:71` `recordConditionEvaluation`
  - `core/spring-boot-autoconfigure/src/main/java/org/springframework/boot/autoconfigure/condition/ConditionEvaluationReport.java:170` `get`
  - `core/spring-boot-autoconfigure/src/main/java/org/springframework/boot/autoconfigure/condition/ConditionEvaluationReport.java:107` `addNoMatchOutcomeToAncestors`
  - `core/spring-boot-autoconfigure/src/main/java/org/springframework/boot/autoconfigure/condition/FilteringSpringBootCondition.java:54` `recordConditionEvaluation`
  - `core/spring-boot-autoconfigure/src/main/java/org/springframework/boot/autoconfigure/diagnostics/analyzer/NoSuchBeanDefinitionFailureAnalyzer.java:147` `getConditionAndOutcomesBySource`

- `Z08-13` 启动失败当作结果来断言（ApplicationContextAssertProvider 动态代理）
  - `core/spring-boot-test/src/main/java/org/springframework/boot/test/context/assertj/AssertProviderApplicationContextInvocationHandler.java:54` `RuntimeException`
  - `core/spring-boot-test/src/main/java/org/springframework/boot/test/context/assertj/AssertProviderApplicationContextInvocationHandler.java:148` `failed to start`
  - `core/spring-boot-test/src/main/java/org/springframework/boot/test/context/assertj/ApplicationContextAssert.java:72` `startupFailure`
  - `core/spring-boot-test/src/main/java/org/springframework/boot/test/context/assertj/ApplicationContextAssertProvider.java:128` `newProxyInstance`
  - `core/spring-boot-test/src/main/java/org/springframework/boot/test/context/assertj/ApplicationContextAssert.java:447` `hasFailed`

- `Z09-10` 多份元数据合并成可查询仓库（ConfigurationMetadataRepositoryJsonBuilder）
  - `configuration-metadata/spring-boot-configuration-metadata/src/main/java/org/springframework/boot/configurationmetadata/ConfigurationMetadataRepositoryJsonBuilder.java:75` `build`
  - `configuration-metadata/spring-boot-configuration-metadata/src/main/java/org/springframework/boot/configurationmetadata/SimpleConfigurationMetadataRepository.java:80` `putIfAbsent`
  - `configuration-metadata/spring-boot-configuration-metadata/src/main/java/org/springframework/boot/configurationmetadata/RawConfigurationMetadata.java:46` `max`
  - `configuration-metadata/spring-boot-configuration-metadata/src/main/java/org/springframework/boot/configurationmetadata/ConfigurationMetadataRepositoryJsonBuilder.java:45` `withJsonResource`

- `Z09-20` 写出生成结果的保护：不越出目标目录、不默认覆盖（ProjectGenerator）
  - `cli/spring-boot-cli/src/main/java/org/springframework/boot/cli/command/init/ProjectGenerator.java:107` `startsWith`
  - `cli/spring-boot-cli/src/main/java/org/springframework/boot/cli/command/init/ProjectGenerator.java:112` `overwrite`
  - `cli/spring-boot-cli/src/main/java/org/springframework/boot/cli/command/init/ProjectGenerator.java:131` `overwrite`
  - `cli/spring-boot-cli/src/main/java/org/springframework/boot/cli/command/init/InitializrService.java:236` `getName`

- `Z10-04` 构建期写好的类路径索引 ClassPathIndexFile（classpath.idx）
  - `loader/spring-boot-loader/src/main/java/org/springframework/boot/loader/launch/Launcher.java:124` `loadIfPossible`
  - `loader/spring-boot-loader/src/main/java/org/springframework/boot/loader/launch/ClassPathIndexFile.java:39` `IllegalStateException`
  - `loader/spring-boot-loader/src/main/java/org/springframework/boot/loader/launch/ExecutableArchiveLauncher.java:44` `getUrls`
  - `loader/spring-boot-loader/src/main/java/org/springframework/boot/loader/launch/Launcher.java:184` `classPathIndex`

- `Z10-17` 类加载期间的「找不到」快速返回（Optimizations 线程标志）
  - `loader/spring-boot-loader/src/main/java/org/springframework/boot/loader/net/protocol/jar/JarUrlClassLoader.java:127` `enable`
  - `loader/spring-boot-loader/src/main/java/org/springframework/boot/loader/net/protocol/jar/Optimizations.java:15` `ThreadLocal`
  - `loader/spring-boot-loader/src/main/java/org/springframework/boot/loader/net/protocol/jar/JarUrlConnection.java:316` `FILE_NOT_FOUND_EXCEPTION`
  - `loader/spring-boot-loader/src/main/java/org/springframework/boot/loader/net/protocol/jar/JarUrlConnection.java:349` `NOT_FOUND_CONNECTION`
  - `loader/spring-boot-loader/src/main/java/org/springframework/boot/loader/net/protocol/jar/JarUrlClassLoader.java:107` `isValidClassName`

- `Z10-18` 嵌套 jar 的签名信息读取与一致性比对 SecurityInfo / JarEntriesStream
  - `loader/spring-boot-loader/src/main/java/org/springframework/boot/loader/jar/SecurityInfo.java:54` `hasJarSignatureFile`
  - `loader/spring-boot-loader/src/main/java/org/springframework/boot/loader/jar/SecurityInfo.java:83` `matches`
  - `loader/spring-boot-loader/src/main/java/org/springframework/boot/loader/jar/JarEntriesStream.java:94` `Content mismatch`
  - `loader/spring-boot-loader/src/main/java/org/springframework/boot/loader/zip/ZipContent.java:704` `bufferEndsWithSignatureSuffix`
  - `loader/spring-boot-loader/src/main/java/org/springframework/boot/loader/jar/NestedJarFile.java:595` `SecurityInfo.class`

- `Z11-01` 原地重打包：先把原件改名留底，再写新包（Repackager.repackage）
  - `loader/spring-boot-loader-tools/src/main/java/org/springframework/boot/loader/tools/Repackager.java:99` `repackage`
  - `loader/spring-boot-loader-tools/src/main/java/org/springframework/boot/loader/tools/Repackager.java:112` `renameFile`
  - `loader/spring-boot-loader-tools/src/main/java/org/springframework/boot/loader/tools/Repackager.java:105` `isAlreadyPackaged`
  - `loader/spring-boot-loader-tools/src/main/java/org/springframework/boot/loader/tools/Packager.java:367` `original`

- `Z11-04` 可执行包的格式约定：嵌套库不压缩、解压标记、清单属性与索引文件
  - `loader/spring-boot-loader-tools/src/main/java/org/springframework/boot/loader/tools/AbstractJarWriter.java:334` `STORED`
  - `loader/spring-boot-loader-tools/src/main/java/org/springframework/boot/loader/tools/AbstractJarWriter.java:336` `UNPACK`
  - `loader/spring-boot-loader-tools/src/main/java/org/springframework/boot/loader/tools/AbstractJarWriter.java:143` `writeNestedLibrary`
  - `loader/spring-boot-loader-tools/src/main/java/org/springframework/boot/loader/tools/Packager.java:403` `BOOT_CLASSES_ATTRIBUTE`

- `Z11-05` 可重现产物：固定时间戳与固定顺序
  - `loader/spring-boot-loader-tools/src/main/java/org/springframework/boot/loader/tools/Packager.java:533` `TreeMap`
  - `loader/spring-boot-loader-tools/src/main/java/org/springframework/boot/loader/tools/JarWriter.java:65` `removeFrom`
  - `buildpack/spring-boot-buildpack-platform/src/main/java/org/springframework/boot/buildpack/platform/io/TarArchive.java:33` `NORMALIZED_TIME`
  - `buildpack/spring-boot-buildpack-platform/src/main/java/org/springframework/boot/buildpack/platform/io/TarLayoutWriter.java:61` `NORMALIZED_MOD_TIME`
  - `buildpack/spring-boot-buildpack-platform/src/main/java/org/springframework/boot/buildpack/platform/docker/type/ImageArchive.java:264` `WINDOWS_EPOCH_PLUS_SECOND`

- `Z11-12` 解包和转包时校验归档条目名
  - `buildpack/spring-boot-buildpack-platform/src/main/java/org/springframework/boot/buildpack/platform/io/ZipFileTarArchive.java:89` `normalize`
  - `buildpack/spring-boot-buildpack-platform/src/main/java/org/springframework/boot/buildpack/platform/build/TarGzipBuildpack.java:88` `startsWith`
  - `buildpack/spring-boot-buildpack-platform/src/main/java/org/springframework/boot/buildpack/platform/build/ImageBuildpack.java:157` `normalize`

- `Z12-02` 框架只给缺省值，不盖使用者的值（convention / putIfAbsent）
  - `build-plugin/spring-boot-gradle-plugin/src/main/java/org/springframework/boot/gradle/tasks/bundling/BootArchiveSupport.java:81` `putIfAbsent`
  - `build-plugin/spring-boot-gradle-plugin/src/main/java/org/springframework/boot/gradle/plugin/JavaPluginAction.java:174` `convention`
  - `build-plugin/spring-boot-gradle-plugin/src/main/java/org/springframework/boot/gradle/plugin/JavaPluginAction.java:241` `getEncoding`
  - `build-plugin/spring-boot-gradle-plugin/src/main/java/org/springframework/boot/gradle/plugin/WarPluginAction.java:58` `convention`

- `Z12-03` 开发期依赖从产物类路径里剔除（developmentOnly / testAndDevelopmentOnly）
  - `build-plugin/spring-boot-gradle-plugin/src/main/java/org/springframework/boot/gradle/plugin/JavaPluginAction.java:163` `developmentOnly`
  - `build-plugin/spring-boot-gradle-plugin/src/main/java/org/springframework/boot/gradle/plugin/WarPluginAction.java:75` `developmentOnly`
  - `build-plugin/spring-boot-gradle-plugin/src/main/java/org/springframework/boot/gradle/plugin/SpringBootAotPlugin.java:179` `removeDevelopmentOnly`
  - `build-plugin/spring-boot-gradle-plugin/src/main/java/org/springframework/boot/gradle/plugin/NativeImagePluginAction.java:60` `removeDevelopmentOnly`

- `Z12-09` start/stop 之间的本机管理通道：一次性口令加只限属主的文件
  - `build-plugin/spring-boot-maven-plugin/src/main/java/org/springframework/boot/maven/StartMojo.java:121` `password`
  - `build-plugin/spring-boot-maven-plugin/src/main/java/org/springframework/boot/maven/StartMojo.java:174` `writeWithOwnerOnlyPermissions`
  - `build-plugin/spring-boot-maven-plugin/src/main/java/org/springframework/boot/maven/StopMojo.java:86` `readPassword`
  - `build-plugin/spring-boot-maven-plugin/src/main/java/org/springframework/boot/maven/StopMojo.java:100` `stop`
  - `build-plugin/spring-boot-maven-plugin/src/main/java/org/springframework/boot/maven/SpringApplicationAdminClient.java:78` `shutdown`

- `Z13-06` 不带应用类加载器引用的线程接力 LeakSafeThread
  - `module/spring-boot-devtools/src/main/java/org/springframework/boot/devtools/restart/Restarter.java:604` `LeakSafeThread`
  - `module/spring-boot-devtools/src/main/java/org/springframework/boot/devtools/restart/Restarter.java:426` `takeFirst`
  - `module/spring-boot-devtools/src/main/java/org/springframework/boot/devtools/restart/Restarter.java:625` `setContextClassLoader`
  - `module/spring-boot-devtools/src/main/java/org/springframework/boot/devtools/autoconfigure/LocalDevToolsAutoConfiguration.java:70` `getThreadFactory`

- `Z13-13` 远程上传内容的反序列化白名单 ClassLoaderFilesObjectInputFilter
  - `module/spring-boot-devtools/src/main/java/org/springframework/boot/devtools/restart/server/HttpRestartServer.java:70` `setObjectInputFilter`
  - `module/spring-boot-devtools/src/main/java/org/springframework/boot/devtools/restart/server/HttpRestartServer.java:84` `PERMITTED_CLASSES`
  - `module/spring-boot-devtools/src/main/java/org/springframework/boot/devtools/restart/server/HttpRestartServer.java:99` `REJECTED`

- `Z13-23` 解包路径越界与目标目录检查 assertFileIsContainedInDirectory
  - `loader/spring-boot-jarmode-tools/src/main/java/org/springframework/boot/jarmode/tools/ExtractCommand.java:395` `isFileContainedInDirectory`
  - `loader/spring-boot-jarmode-tools/src/main/java/org/springframework/boot/jarmode/tools/ExtractCommand.java:483` `assertFileIsContainedInDirectory`
  - `loader/spring-boot-jarmode-tools/src/main/java/org/springframework/boot/jarmode/tools/ExtractCommand.java:555` `isFileContainedInDirectory`
  - `loader/spring-boot-jarmode-tools/src/main/java/org/springframework/boot/jarmode/tools/ExtractCommand.java:139` `not empty`

- `Z15-05` 记录项名单与敏感头裁剪 Include / HeadersFilter
  - `module/spring-boot-actuator/src/main/java/org/springframework/boot/actuate/web/exchanges/HttpExchange.java:258` `AUTHORIZATION_HEADER`
  - `module/spring-boot-actuator/src/main/java/org/springframework/boot/actuate/web/exchanges/HttpExchange.java:432` `requiredInclude`
  - `module/spring-boot-actuator/src/main/java/org/springframework/boot/actuate/web/exchanges/Include.java:67` `TIME_TAKEN`
  - `module/spring-boot-actuator-autoconfigure/src/main/java/org/springframework/boot/actuate/autoconfigure/web/exchanges/HttpExchangesProperties.java:45` `defaultIncludes`

- `Z15-21` 关闭端点：先回应，再另起线程延迟关闭 ShutdownEndpoint
  - `module/spring-boot-actuator/src/main/java/org/springframework/boot/actuate/context/ShutdownEndpoint.java:42` `performShutdown`
  - `module/spring-boot-actuator/src/main/java/org/springframework/boot/actuate/context/ShutdownEndpoint.java:50` `sleep`
  - `module/spring-boot-actuator/src/main/java/org/springframework/boot/actuate/context/ShutdownEndpoint.java:56` `close`
  - `module/spring-boot-actuator/src/main/java/org/springframework/boot/actuate/context/ShutdownEndpoint.java:28` `Access.NONE`

- `Z15-22` 环境端点：逐属性源取值、遮盖并标出处 EnvironmentEndpoint
  - `module/spring-boot-actuator/src/main/java/org/springframework/boot/actuate/env/EnvironmentEndpoint.java:197` `sanitizer.sanitize`
  - `module/spring-boot-actuator/src/main/java/org/springframework/boot/actuate/env/EnvironmentEndpoint.java:187` `extract`
  - `module/spring-boot-actuator/src/main/java/org/springframework/boot/actuate/env/EnvironmentEndpoint.java:134` `entry.getValue`
  - `module/spring-boot-actuator-autoconfigure/src/main/java/org/springframework/boot/actuate/autoconfigure/env/EnvironmentEndpointProperties.java:27` `Show.NEVER`
  - `module/spring-boot-actuator/src/main/java/org/springframework/boot/actuate/env/EnvironmentEndpointWebExtension.java:45` `isShown`

- `Z15-23` 配置属性端点：序列化各绑定对象、逐叶遮盖并给出输入来源 ConfigurationPropertiesReportEndpoint
  - `module/spring-boot-actuator/src/main/java/org/springframework/boot/actuate/context/properties/ConfigurationPropertiesReportEndpoint.java:213` `sanitizer.sanitize`
  - `module/spring-boot-actuator/src/main/java/org/springframework/boot/actuate/context/properties/ConfigurationPropertiesReportEndpoint.java:176` `Cannot serialize`
  - `module/spring-boot-actuator/src/main/java/org/springframework/boot/actuate/context/properties/ConfigurationPropertiesReportEndpoint.java:233` `BoundConfigurationProperties`
  - `module/spring-boot-actuator/src/main/java/org/springframework/boot/actuate/context/properties/JacksonBeanSerializer.java:194` `isCandidate`

- `Z15-26` 软件清单的来源汇总与登记 SbomEndpoint
  - `module/spring-boot-actuator/src/main/java/org/springframework/boot/actuate/sbom/SbomEndpoint.java:81` `putIfAbsent`
  - `module/spring-boot-actuator/src/main/java/org/springframework/boot/actuate/sbom/SbomEndpoint.java:112` `IllegalStateException`
  - `module/spring-boot-actuator/src/main/java/org/springframework/boot/actuate/sbom/SbomEndpoint.java:90` `containsKey`
  - `module/spring-boot-actuator/src/main/java/org/springframework/boot/actuate/sbom/SbomProperties.java:33` `additional`

- `Z16-09` 分组成员名的启动期核对（HealthContributorMembershipValidator）
  - `module/spring-boot-health/src/main/java/org/springframework/boot/health/autoconfigure/contributor/HealthContributorMembershipValidator.java:60` `afterSingletonsInstantiated`
  - `module/spring-boot-health/src/main/java/org/springframework/boot/health/autoconfigure/contributor/HealthContributorMembershipValidator.java:81` `FailureAnalyzedException`
  - `module/spring-boot-health/src/main/java/org/springframework/boot/health/autoconfigure/actuate/endpoint/HealthEndpointConfiguration.java:70` `member`
  - `module/spring-boot-health/src/main/java/org/springframework/boot/health/autoconfigure/actuate/endpoint/HealthEndpointConfiguration.java:62` `ConditionalOnBooleanProperty`

- `Z16-10` 按调用者身份决定健康明细露多少（Show / 分组的 showComponents、showDetails）
  - `module/spring-boot-health/src/main/java/org/springframework/boot/health/actuate/endpoint/HealthEndpointSupport.java:97` `showComponents`
  - `module/spring-boot-health/src/main/java/org/springframework/boot/health/actuate/endpoint/HealthEndpointSupport.java:101` `isRoot`
  - `module/spring-boot-health/src/main/java/org/springframework/boot/health/actuate/endpoint/HealthEndpointSupport.java:196` `showComponents`
  - `module/spring-boot-health/src/main/java/org/springframework/boot/health/autoconfigure/actuate/endpoint/AutoConfiguredHealthEndpointGroup.java:73` `isShown`
  - `module/spring-boot-health/src/main/java/org/springframework/boot/health/autoconfigure/actuate/endpoint/HealthEndpointProperties.java:32` `NEVER`
  - `module/spring-boot-health/src/main/java/org/springframework/boot/health/contributor/ReactiveHealthIndicator.java:36` `withoutDetails`

- `Z18-10` 资源属性的分层合并 OpenTelemetryResourceAttributes
  - `module/spring-boot-opentelemetry/src/main/java/org/springframework/boot/opentelemetry/autoconfigure/OpenTelemetryResourceAttributes.java:87` `forEach`
  - `module/spring-boot-opentelemetry/src/main/java/org/springframework/boot/opentelemetry/autoconfigure/OpenTelemetryResourceAttributes.java:92` `computeIfAbsent`
  - `module/spring-boot-opentelemetry/src/main/java/org/springframework/boot/opentelemetry/autoconfigure/OpenTelemetryResourceAttributes.java:122` `uriDecode`
  - `module/spring-boot-opentelemetry/src/main/java/org/springframework/boot/opentelemetry/autoconfigure/OpenTelemetrySdkAutoConfiguration.java:75` `applyTo`

- `Z18-11` OTLP 通用段与分信号段的回落 OtlpProperties
  - `module/spring-boot-opentelemetry/src/main/java/org/springframework/boot/opentelemetry/autoconfigure/OtlpProperties.java:70` `signalEndpoint`
  - `module/spring-boot-opentelemetry/src/main/java/org/springframework/boot/opentelemetry/autoconfigure/OtlpProperties.java:87` `putAll`
  - `module/spring-boot-opentelemetry/src/main/java/org/springframework/boot/opentelemetry/autoconfigure/OtlpProperties.java:107` `mapper`
  - `module/spring-boot-opentelemetry/src/main/java/org/springframework/boot/opentelemetry/autoconfigure/logging/otlp/OtlpLoggingConfigurations.java:103` `resolveEndpoint`

- `Z19-18` 内嵌 Tomcat 缺省从严：静态资源只读、不对外提供启动器类
  - `module/spring-boot-tomcat/src/main/java/org/springframework/boot/tomcat/servlet/TomcatServletWebServerFactory.java:589` `/org/springframework/boot`
  - `module/spring-boot-tomcat/src/main/java/org/springframework/boot/tomcat/servlet/TomcatServletWebServerFactory.java:185` `setReadOnly`
  - `module/spring-boot-tomcat/src/main/java/org/springframework/boot/tomcat/servlet/TomcatServletWebServerFactory.java:263` `listings`
  - `module/spring-boot-tomcat/src/main/java/org/springframework/boot/tomcat/autoconfigure/TomcatWebServerFactoryCustomizer.java:361` `setShowServerInfo`
  - `module/spring-boot-jetty/src/main/java/org/springframework/boot/jetty/servlet/LoaderHidingResource.java:154` `startsWith`

- `Z21-02` 错误细节缺省不给，按配置或请求参数放行（ErrorAttributeOptions）
  - `core/spring-boot/src/main/java/org/springframework/boot/web/error/ErrorAttributeOptions.java:81` `includes`
  - `module/spring-boot-webmvc/src/main/java/org/springframework/boot/webmvc/error/DefaultErrorAttributes.java:88` `retainIncluded`
  - `module/spring-boot-webmvc/src/main/java/org/springframework/boot/webmvc/autoconfigure/error/BasicErrorController.java:130` `ON_PARAM`
  - `module/spring-boot-webflux/src/main/java/org/springframework/boot/webflux/autoconfigure/error/DefaultErrorWebExceptionHandler.java:186` `ON_PARAM`
  - `module/spring-boot-webmvc/src/main/java/org/springframework/boot/webmvc/autoconfigure/actuate/web/ManagementErrorEndpoint.java:74` `ON_PARAM`
  - `core/spring-boot/src/main/java/org/springframework/boot/web/error/ErrorAttributeOptions.java:96` `Include.PATH`

- `Z21-18` DispatcherServlet 挂载路径的单一来源（DispatcherServletPath）
  - `module/spring-boot-webmvc/src/main/java/org/springframework/boot/webmvc/autoconfigure/DispatcherServletPath.java:34` `getRelativePath`
  - `module/spring-boot-webmvc/src/main/java/org/springframework/boot/webmvc/autoconfigure/DispatcherServletRegistrationBean.java:36` `getServletUrlMapping`
  - `module/spring-boot-webmvc/src/main/java/org/springframework/boot/webmvc/autoconfigure/DispatcherServletRegistrationBean.java:46` `UnsupportedOperationException`
  - `module/spring-boot-webmvc/src/main/java/org/springframework/boot/webmvc/autoconfigure/WebMvcProperties.java:230` `isTrue`
  - `module/spring-boot-webmvc/src/main/java/org/springframework/boot/webmvc/autoconfigure/error/ErrorMvcAutoConfiguration.java:265` `getRelativePath`

- `Z22-14` 模拟服务器延后绑定，一对多时拒绝（MockRestServiceServerAutoConfiguration、MockServerRestClient/RestTemplateCustomizer）
  - `module/spring-boot-restclient-test/src/main/java/org/springframework/boot/restclient/test/autoconfigure/MockRestServiceServerAutoConfiguration.java:140` `bothBound`
  - `module/spring-boot-restclient-test/src/main/java/org/springframework/boot/restclient/test/autoconfigure/MockRestServiceServerAutoConfiguration.java:101` `getDelegate`
  - `module/spring-boot-restclient-test/src/main/java/org/springframework/boot/restclient/test/MockServerRestClientCustomizer.java:106` `servers.put`
  - `module/spring-boot-restclient-test/src/main/java/org/springframework/boot/restclient/test/MockServerRestClientCustomizer.java:116` `servers.size`

- `Z23-02` 默认用户与兜底认证管理器（UserDetailsServiceAutoConfiguration、denyAll）
  - `module/spring-boot-security/src/main/java/org/springframework/boot/security/autoconfigure/UserDetailsServiceAutoConfiguration.java:47` `ConditionalOnMissingBean`
  - `module/spring-boot-security/src/main/java/org/springframework/boot/security/autoconfigure/MissingAlternativeUserDetailsManagerOrUserPropertiesConfigured.java:25` `ConditionalOnMissingClass`
  - `module/spring-boot-security/src/main/java/org/springframework/boot/security/autoconfigure/SecurityProperties.java:42` `randomUUID`
  - `module/spring-boot-security/src/main/java/org/springframework/boot/security/autoconfigure/UserDetailsServiceAutoConfiguration.java:81` `NOOP_PASSWORD_PREFIX`
  - `module/spring-boot-security/src/main/java/org/springframework/boot/security/autoconfigure/web/reactive/ReactiveWebSecurityAutoConfiguration.java:55` `UsernameNotFoundException`

- `Z23-14` SSL 证书包接到 JNDI 的全局套接字工厂，并拦下冲突配置（LdapSslSocketFactory）
  - `module/spring-boot-ldap/src/main/java/org/springframework/boot/ldap/autoconfigure/LdapAutoConfiguration.java:104` `Assert`
  - `module/spring-boot-ldap/src/main/java/org/springframework/boot/ldap/autoconfigure/LdapAutoConfiguration.java:112` `setSslBundle`
  - `module/spring-boot-ldap/src/main/java/org/springframework/boot/ldap/autoconfigure/LdapSslSocketFactory.java:55` `previous`
  - `module/spring-boot-ldap/src/main/java/org/springframework/boot/ldap/autoconfigure/LdapSslSocketFactory.java:44` `getDefault`
  - `module/spring-boot-ldap/src/main/java/org/springframework/boot/ldap/autoconfigure/embedded/EmbeddedLdapConnectionDetails.java:98` `Assert`

- `Z24-20` 测试时换成内嵌库（TestDatabaseAutoConfiguration 的 Replace 策略）
  - `module/spring-boot-jdbc-test/src/main/java/org/springframework/boot/jdbc/test/autoconfigure/TestDatabaseAutoConfiguration.java:137` `registerBeanDefinition`
  - `module/spring-boot-jdbc-test/src/main/java/org/springframework/boot/jdbc/test/autoconfigure/TestDatabaseAutoConfiguration.java:171` `isAutoConfigured`
  - `module/spring-boot-jdbc-test/src/main/java/org/springframework/boot/jdbc/test/autoconfigure/TestDatabaseAutoConfiguration.java:212` `isBoundToDynamicValuesPropertySource`
  - `module/spring-boot-jdbc-test/src/main/java/org/springframework/boot/jdbc/test/autoconfigure/TestDatabaseAutoConfiguration.java:73` `ConditionalOnProperty`

- `Z25-07` 后台引导所需执行器的要求与兜底（requireBootstrapExecutor）
  - `module/spring-boot-jpa/src/main/java/org/springframework/boot/jpa/EntityManagerFactoryBuilder.java:359` `requireBootstrapExecutorExceptionSupplier`
  - `module/spring-boot-jpa/src/main/java/org/springframework/boot/jpa/EntityManagerFactoryBuilder.java:178` `requireBootstrapExecutor`
  - `module/spring-boot-jpa/src/main/java/org/springframework/boot/jpa/autoconfigure/JpaBaseConfiguration.java:121` `requireBootstrapExecutor`
  - `module/spring-boot-data-jpa/src/main/java/org/springframework/boot/data/jpa/autoconfigure/DataJpaRepositoriesAutoConfiguration.java:71` `requireBootstrapExecutor`
  - `module/spring-boot-jpa/src/main/java/org/springframework/boot/jpa/autoconfigure/JpaBaseConfiguration.java:130` `taskExecutors`

- `Z25-17` jOOQ Settings 从 XML 加载时关掉 DTD（JaxbSettingsLoader）
  - `module/spring-boot-jooq/src/main/java/org/springframework/boot/jooq/autoconfigure/JooqAutoConfiguration.java:155` `disallow-doctype-decl`
  - `module/spring-boot-jooq/src/main/java/org/springframework/boot/jooq/autoconfigure/JooqAutoConfiguration.java:140` `load`
  - `module/spring-boot-jooq/src/main/java/org/springframework/boot/jooq/autoconfigure/JooqAutoConfiguration.java:121` `JAXBContext`
  - `module/spring-boot-jooq/src/main/java/org/springframework/boot/jooq/autoconfigure/JooqAutoConfiguration.java:120` `settings`

- `Z27-12` 驱动吃不下的 SSL 选项直接拒绝（Cassandra、Couchbase、MongoDB）
  - `module/spring-boot-couchbase/src/main/java/org/springframework/boot/couchbase/autoconfigure/CouchbaseAutoConfiguration.java:166` `isSpecified`
  - `module/spring-boot-mongodb/src/main/java/org/springframework/boot/mongodb/autoconfigure/StandardMongoClientSettingsBuilderCustomizer.java:50` `isSpecified`
  - `module/spring-boot-cassandra/src/main/java/org/springframework/boot/cassandra/autoconfigure/CassandraAutoConfiguration.java:129` `getEnabledProtocols`

- `Z28-04` 缓存端点跨管理器按名查找，重名拒绝（CachesEndpoint / NonUniqueCacheException）
  - `module/spring-boot-cache/src/main/java/org/springframework/boot/cache/actuate/endpoint/CachesEndpoint.java:123` `entries.size`
  - `module/spring-boot-cache/src/main/java/org/springframework/boot/cache/actuate/endpoint/CachesEndpoint.java:103` `cacheManagers`
  - `module/spring-boot-cache/src/main/java/org/springframework/boot/cache/actuate/endpoint/CachesEndpointWebExtension.java:39` `NonUniqueCacheException`
  - `module/spring-boot-cache/src/main/java/org/springframework/boot/cache/actuate/endpoint/NonUniqueCacheException.java:23` `NonUniqueCacheException`

- `Z28-13` 校验器的来源挑选与包装（ValidatorAdapter.get）
  - `module/spring-boot-validation/src/main/java/org/springframework/boot/validation/autoconfigure/ValidatorAdapter.java:98` `get`
  - `module/spring-boot-validation/src/main/java/org/springframework/boot/validation/autoconfigure/ValidatorAdapter.java:107` `existing`
  - `module/spring-boot-validation/src/main/java/org/springframework/boot/validation/autoconfigure/ValidatorAdapter.java:75` `existingBean`
  - `module/spring-boot-validation/src/main/java/org/springframework/boot/validation/autoconfigure/ValidatorAdapter.java:132` `ValidationException`
  - `module/spring-boot-webmvc/src/main/java/org/springframework/boot/webmvc/autoconfigure/WebMvcAutoConfiguration.java:558` `ValidatorAdapter.get`
