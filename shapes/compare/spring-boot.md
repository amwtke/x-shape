# Spring Boot 里的构形

> 17 个构形在 Spring Boot 里各自对应什么。每一行都对照官方文档或官方源码核对过，出处在最后一列；核对日期 2026-12-15，所看的版本见出处链接。
> 构形和变体的含义见 [构形目录](../README.md)。

| 构形 | 变体 | 在哪里 | 怎么对上的 | 出处 |
|---|---|---|---|---|
| X01 | S01 | `AbstractHealthIndicator.doHealthCheck()` | 部分对应：基类定好 `health()` 流程并把异常记为 DOWN，子类只写一个必填的检查方法；4.0 起在 spring-boot-health 模块。 | [源码](https://github.com/spring-projects/spring-boot/blob/main/module/spring-boot-health/src/main/java/org/springframework/boot/health/contributor/AbstractHealthIndicator.java)、[源码](https://github.com/spring-projects/spring-boot/blob/3.5.x/spring-boot-project/spring-boot-actuator/src/main/java/org/springframework/boot/actuate/health/AbstractHealthIndicator.java) |
| X01 | S03 | `spring.cache.type` | 部分对应：同一缓存抽象的多家实现都备着，用此属性指定一家；启动时选定，运行中不能换。 | [文档](https://docs.spring.io/spring-boot/reference/io/caching.html) |
| X01 | S04 | `FailureAnalyzer`、`FailureAnalyzers` | 启动失败时按次序逐个问各 FailureAnalyzer，第一个返回非 null 分析结果的负责报告。 | [文档](https://github.com/spring-projects/spring-boot/blob/main/documentation/spring-boot-docs/src/docs/antora/modules/reference/pages/features/spring-application.adoc)、[源码](https://github.com/spring-projects/spring-boot/blob/3.5.x/spring-boot-project/spring-boot/src/main/java/org/springframework/boot/diagnostics/FailureAnalyzers.java) |
| X02 | S32 | `AutoConfiguration.imports`（在 META-INF/spring/ 下） | 每个 jar 自带一份类名清单，启动时汇总；2.7 引入，3.0 起不再读 spring.factories 里的旧键。 | [文档](https://docs.spring.io/spring-boot/reference/features/developing-auto-configuration.html)、[文档](https://github.com/spring-projects/spring-boot/wiki/Spring-Boot-3.0-Migration-Guide) |
| X02 | S32 | `spring.factories` 的 `ApplicationListener` 键、`SpringApplication.addListeners()` | 部分事件早于上下文创建，监听器不能靠 `@Bean`；各 jar 在 spring.factories 声明，启动时统一收集。 | [文档](https://github.com/spring-projects/spring-boot/blob/main/documentation/spring-boot-docs/src/docs/antora/modules/reference/pages/features/spring-application.adoc)、[源码](https://github.com/spring-projects/spring-boot/blob/main/core/spring-boot/src/main/java/org/springframework/boot/SpringApplication.java) |
| X02 | S32 | `ApplicationRunner`、`CommandLineRunner` | 声明成 bean 就会被收集，在 ApplicationStartedEvent 之后统一调用，可用 `@Order` 排序。 | [文档](https://github.com/spring-projects/spring-boot/blob/main/documentation/spring-boot-docs/src/docs/antora/modules/reference/pages/features/spring-application.adoc) |
| X02 | S14 | `@AutoConfigureAfter`、`@AutoConfigureBefore` | 部分对应：自动配置类之间声明先后，框架排序；只决定 bean 定义的先后，不决定创建先后。 | [文档](https://docs.spring.io/spring-boot/reference/features/developing-auto-configuration.html) |
| X02 | S14 | `@ConditionalOnBean`、`@ConditionalOnMissingBean` | 部分对应：依赖的 bean 已定义才装配，所以文档建议只用在自动配置类上，保证排在用户定义之后。 | [文档](https://docs.spring.io/spring-boot/reference/features/developing-auto-configuration.html) |
| X03 | S28 | `@ConfigurationProperties` + `@Validated` | 配置项的类型、默认值、JSR-303 约束写在同一个类里，绑定时统一校验，业务拿到的是校验过的值。 | [文档](https://docs.spring.io/spring-boot/reference/features/external-config.html) |
| X03 | S30 | `spring-boot-configuration-processor` | 配置类是唯一来源，编译期从中生成 `spring-configuration-metadata.json` 供 IDE 提示。 | [文档](https://github.com/spring-projects/spring-boot/blob/main/documentation/spring-boot-docs/src/docs/antora/modules/specification/pages/configuration-metadata/annotation-processor.adoc) |
| X03 | S24 | Actuator `@Endpoint` + `@ReadOperation` 等 | 端点的操作只声明一次，自动同时暴露到 JMX，Web 应用里也暴露到 HTTP。 | [文档](https://docs.spring.io/spring-boot/reference/actuator/endpoints.html) |
| X04 | S06 | `@ConditionalOnClass`、`@ConditionalOnMissingBean` | classpath 上有什么就启用什么；用户没自己定义的 bean 由默认配置兜底。 | [文档](https://docs.spring.io/spring-boot/reference/features/developing-auto-configuration.html) |
| X04 | S07 | 宽松绑定（Relaxed Binding） | 环境变量、命令行、配置文件里写法不同的同一个属性，按宽松规则对到同一个 bean 属性上再绑定。 | [文档](https://docs.spring.io/spring-boot/reference/features/external-config.html) |
| X04 | S29 | `spring-boot-properties-migrator`、元数据 `deprecation` 的 `replacement` | 部分对应：改名的配置项由迁移模块在运行时临时映射，并在启动时打印诊断。 | [文档](https://github.com/spring-projects/spring-boot/wiki/Spring-Boot-3.0-Migration-Guide)、[文档](https://github.com/spring-projects/spring-boot/blob/main/documentation/spring-boot-docs/src/docs/antora/modules/specification/pages/configuration-metadata/format.adoc) |
| X05 | P01 | `SpringApplication.run()` + `SpringApplicationRunListener` | 准备环境、建上下文、刷新、调 runners，顺序写死在 run 里，各阶段有 started、ready 等回调。 | [源码](https://github.com/spring-projects/spring-boot/blob/main/core/spring-boot/src/main/java/org/springframework/boot/SpringApplication.java)、[源码](https://github.com/spring-projects/spring-boot/blob/3.5.x/spring-boot-project/spring-boot/src/main/java/org/springframework/boot/SpringApplicationRunListener.java) |
| X05 | S08 | 优雅停机：`SmartLifecycle` 的停止阶段 | 部分对应：停止时最早一步先让 web server 拒新请求并等在途请求，再停其它 SmartLifecycle。 | [文档](https://docs.spring.io/spring-boot/reference/web/graceful-shutdown.html)、[文档](https://github.com/spring-projects/spring-boot/wiki/Spring-Boot-3.0-Migration-Guide) |
| X08 | P02 | `LivenessState`、`ReadinessState`、`AvailabilityChangeEvent` | 部分对应：可用性是显式的枚举状态，靠事件切换；但没有转移图，任何状态都能被直接发布。 | [文档](https://github.com/spring-projects/spring-boot/blob/main/documentation/spring-boot-docs/src/docs/antora/modules/reference/pages/features/spring-application.adoc) |
| X10 | S15 | `ReadinessState.ACCEPTING_TRAFFIC` | 所有 runners 跑完、ApplicationReadyEvent 发出之后，紧接着才发布，之前平台不会把流量路由进来。 | [文档](https://github.com/spring-projects/spring-boot/blob/main/documentation/spring-boot-docs/src/docs/antora/modules/reference/pages/features/spring-application.adoc)、[源码](https://github.com/spring-projects/spring-boot/blob/3.5.x/spring-boot-project/spring-boot/src/main/java/org/springframework/boot/context/event/EventPublishingRunListener.java) |
| X10 | S15 | `WebServerStartStopLifecycle` | 内嵌 web server 在上下文刷新末尾才启动，此前 bean 已建好，请求不会撞上半成品。 | [源码](https://github.com/spring-projects/spring-boot/blob/3.5.x/spring-boot-project/spring-boot/src/main/java/org/springframework/boot/web/servlet/context/WebServerStartStopLifecycle.java)、[文档](https://github.com/spring-projects/spring-boot/wiki/Spring-Boot-2.3-Release-Notes) |
| X10 | S16 | `server.shutdown`、`spring.lifecycle.timeout-per-shutdown-phase` | 宽限期内拒新请求、放行在途请求；2.3 引入，3.4 起默认 graceful，宽限默认 30 秒。 | [文档](https://docs.spring.io/spring-boot/reference/web/graceful-shutdown.html)、[文档](https://github.com/spring-projects/spring-boot/wiki/Spring-Boot-3.4-Release-Notes) |
| X12 | S20 | `ApplicationStartingEvent` 到 `ApplicationReadyEvent`、`ApplicationFailedEvent` | 启动走到每个阶段都发事件，由 `EventPublishingRunListener` 把回调转成事件；谁关心谁监听。 | [文档](https://github.com/spring-projects/spring-boot/blob/main/documentation/spring-boot-docs/src/docs/antora/modules/reference/pages/features/spring-application.adoc)、[源码](https://github.com/spring-projects/spring-boot/blob/main/core/spring-boot/src/main/java/org/springframework/boot/context/event/EventPublishingRunListener.java) |
| X12 | S43 | `EnvironmentPostProcessor` | 环境先建好、配好缺省的属性源，登记的处理器再按次序依次改同一个环境，全部跑完环境才拿去用；处理器不表决。 | [源码](https://github.com/spring-projects/spring-boot/blob/7d86639408f0a37eeb3fddb484b2dc393626a5c9/core/spring-boot/src/main/java/org/springframework/boot/support/EnvironmentPostProcessorApplicationListener.java)、[源码](https://github.com/spring-projects/spring-boot/blob/3.5.x/spring-boot-project/spring-boot/src/main/java/org/springframework/boot/env/EnvironmentPostProcessor.java)、[文档](https://github.com/spring-projects/spring-boot/blob/main/documentation/spring-boot-docs/src/docs/antora/modules/reference/pages/features/external-config.adoc) |
| X12 | S43 | `WebServerFactoryCustomizer`、`WebServerFactoryCustomizerBeanPostProcessor` | 内置服务器的工厂先按缺省值建好，后处理器把容器里所有定制器排好序，挨个改同一个工厂，改完才用它建服务器；不写定制器照样能启动。 | [源码](https://github.com/spring-projects/spring-boot/blob/7d86639408f0a37eeb3fddb484b2dc393626a5c9/module/spring-boot-web-server/src/main/java/org/springframework/boot/web/server/WebServerFactoryCustomizerBeanPostProcessor.java) |
| X13 | S25 | `StatusAggregator`、`management.endpoint.health.status.order` | 多个 HealthIndicator 各报状态，默认按 DOWN、OUT_OF_SERVICE、UP、UNKNOWN 取最靠前的。 | [文档](https://docs.spring.io/spring-boot/reference/actuator/endpoints.html)、[源码](https://github.com/spring-projects/spring-boot/blob/3.5.x/spring-boot-project/spring-boot-actuator/src/main/java/org/springframework/boot/actuate/health/SimpleStatusAggregator.java) |
| X13 | S26 | `server.tomcat.max-connections`、`accept-count`、`threads.max` | 部分对应：连接数、等待队列、工作线程三道上限，默认 8192、100、200，逐层限制进来的请求。 | [源码](https://github.com/spring-projects/spring-boot/blob/3.5.x/spring-boot-project/spring-boot-autoconfigure/src/main/java/org/springframework/boot/autoconfigure/web/ServerProperties.java) |
| X15 | S35 | `Flyway.migrate()`、`spring-boot-starter-flyway` | 应用启动时调一次 `migrate()`：Flyway 拿脚本和库里已执行的记录比，只执行还缺的那些。 | [文档](https://docs.spring.io/spring-boot/how-to/data-initialization.html)、[文档](https://documentation.red-gate.com/flyway/flyway-concepts/migrations) |
| X16 | S37 | `server.servlet.session.timeout` | 部分对应：属性表里写明是会话超时，默认 30 分钟，没写单位按秒；Boot 只提供这个统一的阈值。 | [文档](https://docs.spring.io/spring-boot/appendix/application-properties/index.html) |
| X17 | S40 | `spring.cache.caffeine.spec` | 部分对应：用 `expireAfterAccess=600s` 这样的期限让缓存项到期作废，是「给缓存项一个期限」这一路；官方示例用的是按访问计时，没有版本号可比。 | [文档](https://docs.spring.io/spring-boot/reference/io/caching.html) |

## 没有对上的

- X06 先验后提交：Spring Boot 启动失败时只是关闭上下文并交给 FailureAnalyzer 报告，没有「在副本上准备、一次性替换」的机制，原候选行已删。
- X07 重试与升级：Boot 自己没有重试循环或升级阶梯，重试属于 Spring Framework 与 Spring Retry。
- X09 数据流图：Boot 只负责装配，数据流图在 Spring Batch、Spring Integration 等独立项目里。
- X11 异步与延后：任务执行与调度的自动配置只是把 Framework 的机制接上，Boot 自己没有这一构形的机制。
- X14 上下文契约：`spring.jpa.open-in-view` 默认开启时会在启动日志给出警告（3.5 源码确认，设置成显式值即消除），但这是对默认值的提醒，不是声明调用前提再由工具检查，原候选行已删。
- X13 S27 与 X05 S09 等其余变体：Boot 层面没有贴切的对应物。
- 2026-12-16 增补的变体里，没有核对到可靠对应物的有：X15 的 S33 意图日志与重放、X15 的 S34 待办标记与重做、X16 的 S36 请求期限与超时处置、X17 的 S38 未命中填充、X17 的 S39 改时通知失效、X12 的 S41 同接口套层；不硬补。

## 核对记录

候选 23 行，保留 20 行（其中改写 12 行），删除 3 行，新增 2 行。2026-12-15 补充：新增 2 行，改写 1 行（模板方法与观察者）。

2026-12-16 增补 X15 恢复与对账、X16 期限与心跳、X17 缓存与失效三个构形和 X12 的 S41 同接口套层：候选 4 行，由另一位核对者逐行打开出处核对后保留 3 行（其中改写 2 行），删除 1 行。

2026-12-25 增补 X12 的 S43 先缺省后定制：`EnvironmentPostProcessor` 一行从 S22（部分对应）改挂 S43，新增 1 行。两行的源码出处用的是对照存档时钉住的 4.2.1 提交，在本地源码树里打开核对过。X08 的 S42 一次性凭据在 Boot 层面没有对应物（它在 Spring Security 里，见 Spring 那一页）。
