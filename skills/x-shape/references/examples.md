<!-- 由 tools/build_skill.py 生成，不要手改。 -->

# 框架里的例子页

规格卡讲规则，例子页讲「在一个真实框架里照着怎么写」。共 232 页，覆盖 50 个变体，来自 Spring Framework、Spring Security、Spring Boot、Spring Cloud 的源码对照，外加几页框架里没有实例、照规格卡自己写的。

每页的结构相同：什么时候照它写、框架固定的流程、实现者写什么、写错了谁来拦、照着写（规则、Java 骨架、边界情况）、和规格卡不一样的地方。骨架编译过，没有运行过。

怎么用：

- 项目用 Java 或 Spring，而且下面有对得上场合的一页：读它的「照着写」，比只看规格卡第 5 节的草图具体。
- 例子页和规格卡说法不一样的地方，页尾逐条写了业务代码该听谁的，照那里说的办。
- 这些页不在 skill 里。下面每一行括号里是相对 x-shape 仓库根的路径：本机有仓库就直接读；没有就在线读，地址是 `https://raw.githubusercontent.com/amwtke/x-shape/master/` 接上路径；读不到就只按规格卡写，并在交付里说一句没看例子页。
- 项目不用 Java：例子页的规则和边界情况照样有用，骨架只当结构参考。

## X01 插件

**S01 接口表**

- Spring Framework：基类走完主流程，子类只管查文本（MessageSource）（`archs/spring/x1/S01-message-source.md`）
- Spring Framework：只有一步可换，就传个单方法接口（RowMapper）（`archs/spring/x1/S01-single-method-callback.md`）
- Spring Framework：用接口表接不同来源的参数（SqlParameterSource）（`archs/spring/x1/S01-sql-parameter-source.md`）
- Spring Security：基类守住密码校验，子类只填算法（AbstractValidatingPasswordEncoder）（`archs/spring-security/x1/S01-password-encoder.md`）
- Spring Security：存哪里可换，约定不能换（PersistentTokenRepository）（`archs/spring-security/x1/S01-session-store-contract.md`）
- Spring Boot：子类只写检查，基类把异常翻成结论（AbstractHealthIndicator）（`archs/spring-boot/x1/S01-health-check-template.md`）
- Spring Cloud：驱动交回可停的句柄，建一半失败全撤（Binder）（`archs/spring-cloud/x1/S01-driver-handle-rollback.md`）
- Spring Cloud：多个后端合成一个，可选能力只问会的（SearchPathLocator）（`archs/spring-cloud/x1/S01-merge-optional-capability.md`）
- Spring Cloud：几家实现同一接口，按序问到有货为止（DiscoveryClient）（`archs/spring-cloud/x1/S01-multi-source-first-hit.md`）

**S02 注册与匹配表**

- Spring Framework：注解方法自动进查找表（AbstractHandlerMethodMapping）（`archs/spring/x1/S02-handler-method-mapping.md`）
- Spring Framework：内置一套，按同一个键换掉某几项（DefaultSockJsService）（`archs/spring/x1/S02-overridable-defaults.md`）
- Spring Framework：按当前上下文的键选目标库（AbstractRoutingDataSource）（`archs/spring/x1/S02-routing-data-source.md`）
- Spring Framework：键重复、查不到都报错（SubProtocolWebSocketHandler）（`archs/spring/x1/S02-sub-protocol-handler.md`）
- Spring Security：按数据里的算法标记查表（DelegatingPasswordEncoder）（`archs/spring-security/x1/S02-prefix-lookup.md`）
- Spring Boot：配置里写名字来选，写错列出可选值（StructuredLogFormatterFactory）（`archs/spring-boot/x1/S02-by-name-list-choices.md`）
- Spring Boot：按来源类型找处理方，必须恰好一个（ConfigDataLoaders）（`archs/spring-boot/x1/S02-exactly-one-handler.md`）
- Spring Cloud：按名字找工厂，一条配置造一个（GatewayFilterFactory）（`archs/spring-cloud/x1/S02-named-factory.md`）
- Spring Cloud：请求里的一段当钥匙查处理方（函数目录）（`archs/spring-cloud/x1/S02-request-segment-key.md`）
- Spring Cloud：有专属处理方用专属，没有用通用（@HttpServiceFallback）（`archs/spring-cloud/x1/S02-specific-then-default.md`）

**S03 可切换策略**

- Spring Framework：没指定就按依赖探测缺省实现（DefaultRestClientBuilder）（`archs/spring/x1/S03-classpath-detect.md`）
- Spring Framework：一个默认实现占位，启动时整个换掉（CacheErrorHandler）（`archs/spring/x1/S03-default-slot.md`）
- Spring Framework：全局缺省策略，单处可按名换（KeyGenerator）（`archs/spring/x1/S03-key-generator.md`）
- Spring Security：没配就取最严的，挑不出就起不来（DefaultBearerTokenResolver 等）（`archs/spring-security/x1/S03-strictest-default.md`）
- Spring Boot：使用者自己给了，默认整组退让（OnBeanCondition）（`archs/spring-boot/x1/S03-back-off-when-provided.md`）
- Spring Boot：按次序挑一家，点名的优先（CacheType 等）（`archs/spring-boot/x1/S03-ordered-candidates.md`）
- Spring Cloud：配置里写一个值选现成做法，每个下游可单配（LoadBalancer）（`archs/spring-cloud/x1/S03-configured-chain.md`）
- Spring Cloud：没配密钥就给一个一用就报错的占位（TextEncryptorUtils）（`archs/spring-cloud/x1/S03-failsafe-placeholder.md`）
- Spring Cloud：坏消息怎么处置，配置里选一档（DeserializationExceptionHandler）（`archs/spring-cloud/x1/S03-failure-disposition.md`）

**S04 认领链**

- Spring Framework：先问谁支持再处理，并记住结果（HandlerMethodArgumentResolverComposite）（`archs/spring/x1/S04-argument-resolver-composite.md`）
- Spring Framework：出错后挨个问谁能翻译（SQLExceptionTranslator）（`archs/spring/x1/S04-error-translation-chain.md`）
- Spring Framework：挨个试，返回空就换下一个（ProtocolResolver）（`archs/spring/x1/S04-protocol-resolver.md`）
- Spring Security：多种登录方式挨个认（ProviderManager）（`archs/spring-security/x1/S04-login-provider-chain.md`）
- Spring Security：按请求特征挑一个处理者（Delegating* 组合）（`archs/spring-security/x1/S04-matcher-dispatch.md`）
- Spring Boot：失败后挨个问谁能讲清原因（FailureAnalyzers）（`archs/spring-boot/x1/S04-failure-explainers.md`）
- Spring Boot：同一设置多个来源，按次序取第一个（Binder）（`archs/spring-boot/x1/S04-first-source-wins.md`）
- Spring Cloud：多家回调各认各的，翻成一种（PropertyPathNotificationExtractor）（`archs/spring-cloud/x1/S04-callback-extractors.md`）
- Spring Cloud：启动时给每份配置认领一个工厂（SecretBackendMetadataFactory）（`archs/spring-cloud/x1/S04-claim-factory-at-startup.md`）

## X02 自注册与装配

**S32 自注册**

- Spring Framework：扫描方法注解登记任务，对象销毁时撤掉（@Scheduled）（`archs/spring/x2/S32-annotated-method.md`）
- Spring Framework：向容器按类型要一遍，排好序串成链（WebHttpHandlerBuilder）（`archs/spring/x2/S32-collect-by-type.md`）
- Spring Framework：扫包收下带标记的类（ClassPathBeanDefinitionScanner）（`archs/spring/x2/S32-component-scan.md`）
- Spring Framework：同一个登记器递给各模块挨个填（WebMvcConfigurer）（`archs/spring/x2/S32-config-callbacks.md`）
- Spring Framework：每个 jar 带一份清单，启动时合并（SpringFactoriesLoader）（`archs/spring/x2/S32-spring-factories.md`）
- Spring Security：默认从严，使用方只改要改的（Customizer）（`archs/spring-security/x2/S32-safe-defaults-customizer.md`）
- Spring Boot：每个模块包自带清单，核心按条件装配（`.imports` 自动配置）（`archs/spring-boot/x2/S32-module-manifest.md`）
- Spring Boot：起来以后、就绪之前，按次序各跑一次（`ApplicationRunner`）（`archs/spring-boot/x2/S32-startup-runners.md`）
- Spring Cloud：声明一个带注解的接口，扫出来就是客户端（@FeignClient）（`archs/spring-cloud/x2/S32-annotated-interface-client.md`）
- Spring Cloud：配置里点名处理器，按函数名接到通道（FunctionBindingRegistrar）（`archs/spring-cloud/x2/S32-listed-handlers.md`）

**S14 依赖就绪与聚合装配**

- Spring Framework：声明「先建它再建我」，销毁反过来（depends-on）（`archs/spring/x2/S14-depends-on.md`）
- Spring Security：依赖还没好，先放个占位（DeferringMethodInterceptor）（`archs/spring-security/x2/S14-lazy-placeholder.md`）
- Spring Boot：等别的服务能用了再继续（`ServiceReadinessChecks`）（`archs/spring-boot/x2/S14-wait-for-dependencies.md`）

**S17 每租户实例**

- Spring Framework：每条连接一个处理器实例，断开就销毁（PerConnectionWebSocketHandler）（`archs/spring/x2/S17-per-connection-handler.md`）
- Spring Cloud：每个下游名字一套组件，缺省共用（NamedContextFactory）（`archs/spring-cloud/x2/S17-per-name-context.md`）

## X03 表驱动

**S24 操作定义表**

- Spring Framework：每个方法的事务参数写成声明数据（TransactionAttributeSource）（`archs/spring/x3/S24-transaction-attribute.md`）
- Spring Boot：一个操作一行，统一入口查表再调（@ReadOperation）（`archs/spring-boot/x3/S24-operation-table.md`）

**S28 声明式字段表**

- Spring Framework：参数上声明名字、必填、默认值，通用代码统一取值校验（AbstractNamedValueArgumentResolver）（`archs/spring/x3/S28-named-value.md`）
- Spring Boot：整份配置绑成一个有类型的对象（@ConfigurationProperties）（`archs/spring-boot/x3/S28-typed-config-object.md`）

**S23 规则表**

- Spring Framework：按路径模式处理尾斜杠，首条命中生效（UrlHandlerFilter）（`archs/spring/x3/S23-url-handler-filter.md`）
- Spring Security：哪个地址要什么权限，写成一张表（RequestMatcherDelegatingAuthorizationManager）（`archs/spring-security/x3/S23-access-rule-table.md`）
- Spring Security：单条数据单独授权，没写就跟上级（AclImpl）（`archs/spring-security/x3/S23-per-record-grant.md`）

**S05 例外表**

- Spring Framework：个别异常类型不按默认回滚（RuleBasedTransactionAttribute）（`archs/spring/x3/S05-rollback-rules.md`）
- Spring Security：按类型名还原数据，只放行登记过的（SecurityJacksonModules）（`archs/spring-security/x3/S05-type-allowlist.md`）
- Spring Boot：个别对象要特殊处理，例外写在哪（JarFileArchive、compose 标签）（`archs/spring-boot/x3/S05-special-cases.md`）
- Spring Cloud：转发和打日志前按名单剔掉敏感项（ProxyExchange）（`archs/spring-cloud/x3/S05-header-denylist.md`）

**S50 分层取值**

- Spring Boot：一个总缺省，逐项覆盖（OnEndpointElementCondition）（`archs/spring-boot/x3/S50-default-plus-override.md`）
- Spring Boot：公共缺省加每组覆盖，组名要对账（HttpServiceClientProperties）（`archs/spring-boot/x3/S50-named-groups.md`）
- Spring Cloud：几层设置叠起来，最后谁定的说得清（BindingServiceProperties）（`archs/spring-cloud/x3/S50-layered-override.md`）
- Spring Cloud：几个来源各交一批，按优先级拼成一份（CompositeEnvironmentRepository）（`archs/spring-cloud/x3/S50-merge-sources.md`）
- Spring Cloud：一行一个数据来源，按声明顺序叠起来（CommonPropertySourceLocator）（`archs/spring-cloud/x3/S50-source-list.md`）

**S52 对接方参数表**

- Spring Security：对接很多家，一家一行参数（ClientRegistration）（`archs/spring-security/x3/S52-counterparty-table.md`）

**S30 单一事实源**

- Spring Framework：一张枚举表同时决定改写哪些调用、怎样断言（InstrumentedMethod）（`archs/spring/x3/S30-instrumented-method.md`）
- Spring Boot：状态对照表漏一项就起不来（AvailabilityStateHealthIndicator）（`archs/spring-boot/x3/S30-enum-full-coverage.md`）
- Spring Boot：操作声明一次，路由、界面、帮助都从它出（RequestPredicateFactory）（`archs/spring-boot/x3/S30-one-declaration-many-outputs.md`）

## X04 对接

**S07 中立中间表示**

- Spring Framework：各家异常翻成同一套异常（PersistenceExceptionTranslator）（`archs/spring/x4/S07-exception-translator.md`）
- Spring Framework：各处来的配置统一成按键取值（PropertySource）（`archs/spring/x4/S07-property-source.md`）
- Spring Framework：每家渠道包一层，业务只见一套（WebSocketSession）（`archs/spring/x4/S07-provider-adapter.md`）
- Spring Security：各种登录凭据先翻成一种对象（AuthenticationConverter）（`archs/spring-security/x4/S07-credential-to-one-form.md`）
- Spring Boot：几处给的连接信息翻成一个接口（ConnectionDetails）（`archs/spring-boot/x4/S07-connection-info.md`）
- Spring Boot：一份设置翻给几家库：必须与尽量（HttpClientSettings）（`archs/spring-boot/x4/S07-required-vs-best-effort.md`）
- Spring Cloud：两套注册系统的记录翻成一种实例（DiscoveryClientUtils）（`archs/spring-cloud/x4/S07-registry-instance.md`）
- Spring Cloud：各入口的请求先抄成一份请求视图（RequestData）（`archs/spring-cloud/x4/S07-request-view.md`）

**S06 能力协商与回退**

- Spring Framework：两边各报清单，求交定格式（AbstractMessageConverterMethodProcessor）（`archs/spring/x4/S06-media-type-negotiation.md`）
- Spring Framework：有这个能力就用，没有走通用路（ZeroCopyHttpOutputMessage）（`archs/spring/x4/S06-optional-capability-interface.md`）
- Spring Boot：两边版本取最新，功能逐个放行（ApiVersions）（`archs/spring-boot/x4/S06-version-range.md`）

**S29 可扩展接口契约**

- Spring Security：设置项开放可增，缺了补从严值（AbstractSettings）（`archs/spring-security/x4/S29-open-settings-map.md`）
- Spring Boot：配置项改名后旧写法怎么办（PropertiesMigrationReporter）（`archs/spring-boot/x4/S29-renamed-config-keys.md`）
- Spring Cloud：消息自带写它用的格式版本（AvroSchemaRegistryClientMessageConverter）（`archs/spring-cloud/x4/S29-versioned-message.md`）

## X05 步骤链与撤销

**P01 顺序步骤链**

- Spring Framework：步骤写死，可变处传回调（DefaultRestClient）（`archs/spring/x5/P01-fixed-steps-with-callback.md`）
- Spring Framework：步骤写死，子类覆盖几步（DataBinder）（`archs/spring/x5/P01-fixed-steps-with-overrides.md`）
- Spring Framework：步骤登记成清单逐个跑（InjectionMetadata）（`archs/spring/x5/P01-listed-steps.md`）
- Spring Framework：步骤固定就写一个方法，不搭框架（JavaMailSenderImpl）（`archs/spring/x5/P01-plain-sequence.md`）
- Spring Security：一次登录从头到尾的固定步骤（AbstractUserDetailsAuthenticationProvider）（`archs/spring-security/x5/P01-login-flow.md`）
- Spring Security：带令牌的请求怎么验（NimbusJwtDecoder）（`archs/spring-security/x5/P01-token-verify-flow.md`）
- Spring Security：先全部登记准备、再全部落地的装配（AbstractConfiguredSecurityBuilder）（`archs/spring-security/x5/P01-two-phase-assembly.md`）
- Spring Boot：不可变构建器，按固定次序落地（ThreadPoolTaskExecutorBuilder）（`archs/spring-boot/x5/P01-immutable-builder.md`）
- Spring Boot：阶段挨个跑，停在哪说清，临时物必清（Lifecycle）（`archs/spring-boot/x5/P01-stage-chain-with-cleanup.md`）
- Spring Cloud：建链路分几步，半路失败就拆掉（AbstractMessageChannelBinder）（`archs/spring-cloud/x5/P01-build-link-with-teardown.md`）
- Spring Cloud：登记、运行、注销成对做（AbstractAutoServiceRegistration）（`archs/spring-cloud/x5/P01-register-run-deregister.md`）
- 自己写的例子：把几页拼成一个完整的登录（自己写的例子）（`archs/own/x5/P01-login-system.md`）

**S08 可逆步骤梯**

- Spring Framework：启动失败就停掉已启动的（DefaultLifecycleProcessor）（`archs/spring/x5/S08-lifecycle-rollback-on-failure.md`）
- Spring Cloud：批量订阅，一个失败就撤掉开过的（AbstractBindingLifecycle）（`archs/spring-cloud/x5/S08-bind-batch-rollback.md`）

**S09 作用域资源**

- Spring Framework：按依赖倒序销毁（DefaultSingletonBeanRegistry）（`archs/spring/x5/S09-destroy-in-dependency-order.md`）
- Spring Framework：请求结束时归还（AbstractRequestAttributes）（`archs/spring/x5/S09-request-destruction-callback.md`）
- Spring Framework：临时换身份或上下文做完换回（FrameworkServlet）（`archs/spring/x5/S09-restore-previous-context.md`）
- Spring Framework：借来用一下当场就还（JdbcTemplate.execute）（`archs/spring/x5/S09-template-borrow-return.md`）
- Spring Security：请求进来绑当前用户，出去必清（SecurityContextHolderFilter）（`archs/spring-security/x5/S09-bind-identity-per-request.md`）
- Spring Boot：进程退出时把收尾做完（SpringApplicationShutdownHook）（`archs/spring-boot/x5/S09-process-shutdown-hook.md`）
- Spring Cloud：按键建的客户端，下线或停机时关（DlqErrorMessageHandler）（`archs/spring-cloud/x5/S09-close-by-key-on-unbind.md`）

## X06 先验后提交

**S11 校验后原子提交**

- Spring Framework：整体匹配成功才写请求属性（RequestModifyingPredicate）（`archs/spring/x6/S11-stage-then-commit.md`）
- Spring Security：换发整批令牌：备齐验过才换（OAuth2RefreshTokenAuthenticationProvider）（`archs/spring-security/x6/S11-reissue-then-swap.md`）
- Spring Boot：几份配置全部读到、查完才一次生效（ConfigDataEnvironment）（`archs/spring-boot/x6/S11-load-all-then-apply.md`）
- Spring Boot：证书、规则在运行中换新：先建好试过再换（SslServerCustomizer）（`archs/spring-boot/x6/S11-rebuild-then-swap.md`）
- Spring Cloud：批量删外部资源：全部查过才动手（RabbitBindingCleaner）（`archs/spring-cloud/x6/S11-check-all-then-delete.md`）
- 自己写的例子：后台改完一张表，不重启就用上（自己写的例子）（`archs/own/x6/S11-swap-whole-table.md`）

## X07 重试与升级

**S44 退避重试**

- Spring Framework：给方法贴注解就带重试（Retryable）（`archs/spring/x7/S44-declarative-retry.md`）
- Spring Framework：长连接断了按间隔一直重连到能用（DefaultMessageListenerContainer）（`archs/spring/x7/S44-reconnect-loop.md`）
- Spring Framework：瞬时故障隔一会儿再试（RetryTemplate）（`archs/spring/x7/S44-retry-with-backoff.md`）
- Spring Cloud：替别人转发的请求，按方法和返回结果决定重发（Retry 过滤器）（`archs/spring-cloud/x7/S44-forward-retry.md`）

**S12 升级阶梯**

- Spring Framework：一种连不上就换下一种（SockJsClient）（`archs/spring/x7/S12-transport-fallback.md`）
- Spring Cloud：先在原实例重试，不行换一个实例（RetryLoadBalancerInterceptor）（`archs/spring-cloud/x7/S12-next-instance.md`）

**S45 熔断与回退**

- Spring Cloud：下游连着出错就先不调，直接给备用结果（CircuitBreaker）（`archs/spring-cloud/x7/S45-circuit-breaker-fallback.md`）

**S46 死信转存**

- Spring Cloud：重试用完的消息转存死信，存成了才算处理掉（DlqSender）（`archs/spring-cloud/x7/S46-dead-letter.md`）
- 自己写的例子：失败的消息挪到延时重试队列，不堵后面的（自己写的例子）（`archs/own/x7/S46-delayed-retry-queue.md`）

## X08 状态机

**P02 状态机**

- Spring Framework：用 CAS 推进提交状态（AbstractServerHttpResponse）（`archs/spring/x8/P02-cas-advance.md`）
- Spring Framework：每个状态只写它允许的动作（AbstractListenerReadPublisher）（`archs/spring/x8/P02-state-methods.md`）
- Spring Cloud：下游连续出错就暂停，过会儿试一笔（CircuitBreakerRetryPolicy）（`archs/spring-cloud/x8/P02-timed-breaker.md`）

**S42 一次性凭据**

- Spring Security：先认领再办事，重复提交就追回（OAuth2TokenSingleUseRegistry）（`archs/spring-security/x8/S42-claim-and-replay-revoke.md`）
- Spring Security：发出去的链接和验证码只认一次（OneTimeTokenService）（`archs/spring-security/x8/S42-one-time-token.md`）
- Spring Security：每次用都换新值，旧值再现就作废（PersistentTokenBasedRememberMeServices）（`archs/spring-security/x8/S42-rotate-and-detect-theft.md`）
- Spring Security：对方带来的编号，见过就拒（DPoPProofReplayValidator）（`archs/spring-security/x8/S42-seen-once-registry.md`）

**S54 幂等受理**

- 自己写的例子：对方的通知：验签验时间，重发只办一次回成功（自己写的例子）（`archs/own/x8/S54-callback-inbox.md`）

## X09 数据流图

**P03 数据流图**

- pipeliner：数据分批流过几道工序（pipeliner 的 LocalRunExecutor）（`archs/pipeliner/x9/P03-batch-graph.md`）

## X10 发布与下线

**S15 两段式生命周期**

- Spring Framework：建好了才露面，建失败整体撤掉（MBeanExporter 等）（`archs/spring/x10/S15-build-then-publish.md`）
- Spring Framework：线程池的建立与停机（ExecutorConfigurationSupport）（`archs/spring/x10/S15-executor-lifecycle.md`）
- Spring Boot：发布时老请求别断：停收、等完、到点强停（GracefulShutdown）（`archs/spring-boot/x10/S15-graceful-shutdown.md`）
- Spring Boot：共用一个昂贵资源，最后一个走的关（JarUrlClassLoader.Connection）（`archs/spring-boot/x10/S15-last-user-closes.md`）
- Spring Boot：对外入口最后开、最先关（WebServerStartStopLifecycle）（`archs/spring-boot/x10/S15-start-last-stop-first.md`）
- Spring Cloud：能接请求了才登记，下线先注销（AbstractAutoServiceRegistration）（`archs/spring-cloud/x10/S15-register-after-ready.md`）

**S16 关闸排空**

- Spring Framework：暂停开新任务，等在跑的做完（ExecutorLifecycleDelegate）（`archs/spring/x10/S16-pause-and-drain.md`）
- Spring Cloud：运行中暂停一个消费者，别的照常（Binding）（`archs/spring-cloud/x10/S16-pause-one-consumer.md`）
- Spring Cloud：换配置时等旧实例用完再销毁（RefreshScope）（`archs/spring-cloud/x10/S16-swap-after-in-flight.md`）
- 自己写的例子：消费者停机：先停取，做完再确认（自己写的例子）（`archs/own/x10/S16-consumer-shutdown.md`）

## X11 异步与延后

**S18 请求对象与完成回调**

- Spring Framework：返回值是异步的，完成后再处理（`AsyncHandlerMethodReturnValueHandler`）（`archs/spring/x11/S18-async-return-value.md`）
- Spring Framework：结果晚点给，只交接一次（`DeferredResult`）（`archs/spring/x11/S18-deferred-result.md`）
- Spring Framework：发出请求消息，原地限时等回音（`GenericMessagingTemplate`）（`archs/spring/x11/S18-send-and-wait.md`）

**S19 边界兑现**

- Spring Framework：发响应头之前统一补做（`beforeCommit`）（`archs/spring/x11/S19-before-commit-actions.md`）
- Spring Framework：处理方没就绪，先存着，就绪后补做（`earlyApplicationEvents`）（`archs/spring/x11/S19-buffer-until-ready.md`）
- Spring Framework：先只记下，收齐了按组处理一次（`DeferredImportSelector`）（`archs/spring/x11/S19-collect-then-process.md`）
- Spring Framework：事务提交后才发消息（`@TransactionalEventListener`）（`archs/spring/x11/S19-transactional-event-listener.md`）
- Spring Security：登录后送回用户原来要去的页面（RequestCache）（`archs/spring-security/x11/S19-return-to-original-request.md`）
- Spring Boot：明细先攒着，结局出来再决定发不发（DeferredLinesWriter）（`archs/spring-boot/x11/S19-decide-on-outcome.md`）
- Spring Cloud：启动早期建好的对象原样移交（Vault 引导登记）（`archs/spring-cloud/x11/S19-handover-early-objects.md`）
- Spring Cloud：响应体先不写，改完一次写出（网关 writeTo）（`archs/spring-cloud/x11/S19-rewrite-before-send.md`）

**S21 事件位与单消费者**

- Spring Framework：同一会话一次只发一条（`OrderedMessageChannelDecorator`）（`archs/spring/x11/S21-ordered-delivery.md`）
- Spring Boot：等目录里的文件拷完了再处理（FileSystemWatcher）（`archs/spring-boot/x11/S21-directory-snapshot.md`）
- Spring Boot：改动停下来了才处理一次（FileWatcher）（`archs/spring-boot/x11/S21-quiet-period.md`）

## X12 钩子

**S20 事件通知链**

- Spring Framework：发事件通知大家，默认一错全停（ApplicationEventPublisher）（`archs/spring/x12/S20-application-event.md`）
- Spring Framework：通知时一个出错不连累别人（ApplicationContextFailureProcessor）（`archs/spring/x12/S20-isolated-listeners.md`）
- Spring Security：记安全事件，记不成不影响登录（AuthenticationEventPublisher）（`archs/spring-security/x12/S20-audit-security-events.md`）
- Spring Boot：分阶段启动，每个阶段通知一次（SpringApplicationRunListener）（`archs/spring-boot/x12/S20-startup-phases.md`）
- Spring Cloud：异步发送的结果回来后通知大家（SendResultListener）（`archs/spring-cloud/x12/S20-send-result.md`）
- Spring Cloud：开始通知一次，结束带结局再通知（TaskExecutionListener）（`archs/spring-cloud/x12/S20-task-lifecycle.md`）

**S22 钩子点与裁决栈**

- Spring Framework：全部检查问完，原因一次列全（DataBinder）（`archs/spring/x12/S22-collect-all.md`）
- Spring Framework：任一检查说不就停，带回原因（BeanRegistrationExcludeFilter）（`archs/spring/x12/S22-exclude-filter.md`）
- Spring Framework：进门前可否决，放行过的倒序收尾（HandlerInterceptor）（`archs/spring/x12/S22-handler-interceptor.md`）
- Spring Security：几条权限规则一起定放行还是拒绝（AuthorizationManagers）（`archs/spring-security/x12/S22-allow-deny-vote.md`）
- Spring Security：一串校验全做完，原因收齐，对外只说无效（OAuth2TokenValidator）（`archs/spring-security/x12/S22-token-validators.md`）
- Spring Boot：任一方赞成就定，没人表态按缺省（EndpointExposureOutcomeContributor）（`archs/spring-boot/x12/S22-any-yes-or-default.md`）
- Spring Boot：各部件报状态，取最差的当总状态（StatusAggregator）（`archs/spring-boot/x12/S22-worst-status-wins.md`）
- Spring Cloud：认领的检查全过才放行，没人认领就拒（WebhookRequestValidator）（`archs/spring-cloud/x12/S22-claimants-all-pass.md`）
- Spring Cloud：处理不了时问一圈：报错还是跳过（MessageConverterHelper）（`archs/spring-cloud/x12/S22-fail-or-skip.md`）

**S41 同接口套层**

- Spring Framework：写个同接口的类，只改几个方法（DelegatingDataSource）（`archs/spring/x12/S41-delegating-decorator.md`）
- Spring Framework：给出站调用套认证打点等层（ExchangeFilterFunction）（`archs/spring/x12/S41-exchange-filter.md`）
- Spring Framework：一层包一层，自己决定往不往下传（WebFilter）（`archs/spring/x12/S41-web-filter-chain.md`）
- Spring Security：请求依次过几层安全处理（FilterChainProxy、VirtualFilterChain）（`archs/spring-security/x12/S41-security-filter-chain.md`）
- Spring Security：异步任务带上提交人身份，跑完恢复线程（DelegatingSecurityContextRunnable）（`archs/spring-security/x12/S41-task-identity.md`）
- Spring Boot：处理分几个点回调，层层叠加（BindHandler）（`archs/spring-boot/x12/S41-callbacks-per-phase.md`）
- Spring Boot：按清单给同一接口套几层（OperationInvokerAdvisor）（`archs/spring-boot/x12/S41-layers-from-list.md`）
- Spring Cloud：公共过滤器和各接口自配的合成一条链（GatewayFilterChain）（`archs/spring-cloud/x12/S41-merged-filter-chain.md`）
- Spring Cloud：一层层筛候选名单（ServiceInstanceListSupplier）（`archs/spring-cloud/x12/S41-narrowing-layers.md`）

**S43 先缺省后定制**

- Spring Framework：装配时让各家依次改同一个对象（ProxyFactoryCustomizer）（`archs/spring/x12/S43-mutate-in-place.md`）
- Spring Boot：平台默认能盖，各方撞了就报错（XxxBuilderCustomizer）（`archs/spring-boot/x12/S43-defaults-first-user-last.md`）
- Spring Cloud：全局一份，再按名字给每个客户端各一份（FeignBuilderCustomizer）（`archs/spring-cloud/x12/S43-per-name-customizers.md`）
- Spring Cloud：框架只认一个定制器时，自己组合成一个（ListenerContainerCustomizer）（`archs/spring-cloud/x12/S43-single-slot-compose.md`）

## X13 限额与流控

**S26 层级配额记账**

- Spring Security：一次性记录表限总数和单个来源（DPoPProofReplayValidator）（`archs/spring-security/x13/S26-replay-record-quota.md`）

**S47 按键限速**

- Spring Cloud：按键限速：单位时间最多几次（RateLimiter / KeyResolver）（`archs/spring-cloud/x13/S47-rate-limit-by-key.md`）
- 自己写的例子：一段时间内最多几次（自己写的例子）（`archs/own/x13/S47-rate-limit.md`）

**S48 并发名额**

- Spring Framework：限同时在场个数：占一个还一个（ConcurrencyThrottleSupport）（`archs/spring/x13/S48-concurrency-throttle.md`）
- Spring Security：同一账号最多几个同时在线（ConcurrentSessionControlAuthenticationStrategy）（`archs/spring-security/x13/S48-concurrent-session-limit.md`）
- Spring Boot：很重的操作同一时刻只许一个（HeapDumpWebEndpoint）（`archs/spring-boot/x13/S48-one-at-a-time.md`）
- Spring Cloud：部署几台，同名任务同时只许一台跑（SingleInstanceTaskListener）（`archs/spring-cloud/x13/S48-one-per-name.md`）

**S49 硬上限**

- Spring Framework：单次操作设死上限，超了就停（MaxAttemptsCharSequence）（`archs/spring/x13/S49-hard-cap.md`）
- Spring Cloud：外面传进来的东西边读边数，超了整次拒绝（CollectionLimitModule）（`archs/spring-cloud/x13/S49-input-size-cap.md`）

## X14 上下文契约

**S31 上下文契约**

- Spring Framework：进门绑好上下文，取不到就报错（RequestContextHolder）（`archs/spring/x14/S31-bound-context.md`）
- Spring Framework：对象状态不对就拒绝调用（AbstractClientHttpRequest）（`archs/spring/x14/S31-state-guard.md`）
- Spring Framework：用类型声明「可在同步场合用」（`SyncHandlerMethodArgumentResolver`）（`archs/spring/x14/S31-sync-only-type.md`）
- Spring Framework：声明「必须在事务里」（`Propagation.MANDATORY` / `NEVER`）（`archs/spring/x14/S31-transaction-required.md`）
- Spring Security：方法上写明要什么权限才能调（@PreAuthorize）（`archs/spring-security/x14/S31-permission-annotation.md`）
- Spring Boot：没准备好就来取，当场报错（ContainerConnectionDetails）（`archs/spring-boot/x14/S31-frozen-after-start.md`）
- Spring Cloud：链上的步骤：前面要先算好，响应没发出才能改（GlobalFilter）（`archs/spring-cloud/x14/S31-chain-stage-preconditions.md`）

## X15 恢复与对账

**S33 意图日志与重放**

- 自己写的例子：批量打款：转到一半宕机，回来接着做完（自己写的例子）（`archs/own/x15/S33-bank-payout.md`）

**S35 期望状态对账**

- Spring Framework：启动时把声明的定时任务补登记（SchedulerAccessor）（`archs/spring/x15/S35-scheduler-registration.md`）
- Spring Cloud：用之前按配置把外部资源补齐（KafkaTopicProvisioner）（`archs/spring-cloud/x15/S35-ensure-external-resources.md`）

## X16 期限与心跳

**S36 请求期限与超时处置**

- Spring Framework：异步请求到点了，按固定顺序收场（WebAsyncManager）（`archs/spring/x16/S36-async-timeout.md`）
- Spring Boot：隔一会儿问一次，到期就收场（StartMojo）（`archs/spring-boot/x16/S36-poll-until-deadline.md`）
- Spring Boot：阻塞调用没超时，到点关连接（JmsHealthIndicator）（`archs/spring-boot/x16/S36-watchdog-for-blocking-call.md`）
- Spring Cloud：调下游挂时限，到点掐断（NettyRoutingFilter）（`archs/spring-cloud/x16/S36-timeout-per-route.md`）

**S37 心跳与租约**

- Spring Framework：用到时查过期，顺带清扫（InMemoryWebSessionStore）（`archs/spring/x16/S37-lazy-expiry.md`）
- Spring Framework：定时巡检会话，没动静就断开（SimpleBrokerMessageHandler）（`archs/spring/x16/S37-session-heartbeat.md`）
- Spring Cloud：定时探活，探不通就摘下（HealthCheckServiceInstanceListSupplier）（`archs/spring-cloud/x16/S37-active-probe.md`）
- Spring Cloud：几台里选一台当主，续不上就停手（*LeaderElectionInitiator）（`archs/spring-cloud/x16/S37-hold-leadership.md`）
- Spring Cloud：登记后定时续约，不续就摘掉（TtlScheduler）（`archs/spring-cloud/x16/S37-register-and-renew.md`）

## X17 缓存与失效

**S38 未命中填充**

- Spring Framework：同一个键只让一个调用去取（Cache.get(key, valueLoader)）（`archs/spring/x17/S38-cache-get-loader.md`）
- Spring Framework：不会变的解析结果，算一次记着（事务属性缓存）（`archs/spring/x17/S38-derived-table.md`）
- Spring Framework：读时没有就查，改了就作废（CacheAspectSupport）（`archs/spring/x17/S38-load-and-evict.md`）
- Spring Framework：按键缓存对象，连“没有”一起记（AbstractCachingViewResolver）（`archs/spring/x17/S38-view-cache.md`）
- Spring Security：本次请求用到才取，取一次记住（RepositoryDeferredCsrfToken）（`archs/spring-security/x17/S38-request-lazy.md`）
- Spring Cloud：一轮任务内整批读一次，读完丢掉（SourcesBatchRead）（`archs/spring-cloud/x17/S38-batch-per-run.md`）
- Spring Cloud：把经过的下游响应抄下来，下次直接回（ResponseCacheGatewayFilter）（`archs/spring-cloud/x17/S38-pass-through-response.md`）

**S39 改时通知失效**

- Spring Framework：改配置走统一方法，顺手清缓存并通知（AdvisedSupport）（`archs/spring/x17/S39-advice-changed.md`）
- Spring Framework：改了定义，派生的缓存全部作废（DefaultListableBeanFactory）（`archs/spring/x17/S39-cascade-reset.md`）
- Spring Security：改了权限和口令，缓存和会话一起作废（JdbcMutableAclService）（`archs/spring-security/x17/S39-permission-change-evict.md`）
- Spring Boot：源头换了新值，推给登记过的使用方（DefaultSslBundleRegistry）（`archs/spring-boot/x17/S39-push-new-value.md`）
- Spring Cloud：收到通知只记过期，下次用时重建（expireRefreshRate、RefreshScope）（`archs/spring-cloud/x17/S39-mark-stale.md`）
- Spring Cloud：整张表缓存，收到事件在旁边重建再换（CachingRouteLocator）（`archs/spring-cloud/x17/S39-rebuild-snapshot.md`）

**S40 用时校验**

- Spring Framework：客户端带版本号来问，没变就不重发（checkNotModified）（`archs/spring/x17/S40-conditional-request.md`）
- Spring Framework：用坏了才丢掉重取，只再试一次（AutowiredFieldElement）（`archs/spring/x17/S40-drop-on-failure.md`）
- Spring Framework：过了期限才比时间戳，一人刷新别人用旧的（ReloadableResourceBundleMessageSource）（`archs/spring/x17/S40-message-reload.md`）
- Spring Framework：隔一会儿看文件改没改，改了才重建（RefreshableScriptTargetSource）（`archs/spring/x17/S40-refreshable-script.md`）
- Spring Security：对方换了密钥，本地那份怎么跟上（SpringJWKSource）（`archs/spring-security/x17/S40-key-rotation-refetch.md`）
- Spring Boot：按名字命中后，再核对是不是原来那个（SpringConfigurationPropertySources）（`archs/spring-boot/x17/S40-same-source-check.md`）
- Spring Boot：很贵的查询，几秒内给上次结果（CachingOperationInvoker）（`archs/spring-boot/x17/S40-short-ttl-result.md`）
- Spring Cloud：后台定时比对，变了才换（ConfigReloadUtil、ConfigWatch）（`archs/spring-cloud/x17/S40-background-compare.md`）
