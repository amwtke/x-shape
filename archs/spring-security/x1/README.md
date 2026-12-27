# X01 插件：在 Spring Security 里怎么写

[← 总览](../README.md) · [构形说明](../../../shapes/X01-plugin.md)

> 由 `tools/arch_build.py` 生成，不要手改。源码 `7.2.1 @ b21fb6d69a13`。

**回答的问题**：同一件事有多种做法或多个提供方，怎样接进来，每次用哪一个？

**一句话**：框架定一个接口，各家各写一份实现并登记在册；每次请求来了，框架按固定的规则选出一家，只通过接口调用它。加一家只加一份实现，不改调用方。

**选之前先问自己**：这次换掉的是什么：一组操作或一步做法、启动时定下的一种做法，还是「好几家并存、每次请求挑一家」？要挑时，手里有没有能直接查到处理方的标记（编号、哈希前缀、出错类型），还是只能看请求路径、或让几家挨个认？

## 选写法

对上「需求里出现什么」那一列，就打开那一行的例子页，照它最后一节「照着写」写。

| 写法 | 需求里出现什么 | 别用的时候 | 照着写 | 这个框架里的实例 |
|---|---|---|---|---|
| **存哪里可以换：一组存取操作配一套约定**<br>属于 S01 接口表（Ops Table） | 「登录状态、记住我、验证码、授权记录先放内存，上线换数据库或缓存」「重置密码的链接只能用一次」。<br>一组对同一类记录的存、查、删，换实现就是换存放处。 | 只查一个东西（按名字查用户）且不写：用单方法接口那一行。 | [存哪里可换，约定不能换（PersistentTokenRepository）](S01-session-store-contract.md) | [12 处](S01.md#存哪里可以换一组存取操作配一套约定) |
| **抽象基类守住安全流程，子类只填算法**<br>属于 S01 接口表（Ops Table） | 「密码算法以后要换、强度要调高」「空密码一律不让过」「各算法的比对和升级判断不能各写各的」。<br>空值处理、比较、升级判断这些不许各实现自己写。 | 只是几个互不相干的操作：用接口加默认方法。库里已经有多种旧哈希要并存、按前缀认：同时看 S02「按标记查表」那一行。 | [基类守住密码校验，子类只填算法（AbstractValidatingPasswordEncoder）](S01-password-encoder.md) | [1 处](S01.md#抽象基类守住安全流程子类只填算法) |
| **接口里必做的抽象、可选的给默认实现**<br>属于 S01 接口表（Ops Table） | 「权限怎么判由各项目自己实现」「记住我的整套做法要能换掉（不只是换存哪）」「可疑请求的拦截严格程度可换」。<br>同一组操作多家实现，可选的那几个默认行为说得清；默认行为必须是不放行。 | 默认值会让人多拿权限：改成必填。只有一个操作：用单方法接口。 | 这里的写法和那边一样，照 [spring 的例子页](../../../archs/spring/x1/S01-sql-parameter-source.md) 写 | [8 处](S01.md#接口里必做的抽象可选的给默认实现) |
| **可选能力另开子接口，探到了才用**<br>属于 S01 接口表（Ops Table） | 「有的判断器被拒时能给出打码后的结果，没有的就直接报无权限」。<br>少数实现才有的能力，没有它也有通用办法。 | 没有通用办法时要明确拒绝，不能返回空。 | 这里的写法和那边一样，照 [spring 的例子页](../../../archs/spring/x4/S06-optional-capability-interface.md) 写 | [1 处](S01.md#可选能力另开子接口探到了才用) |
| **只有一步可换，传一个单方法接口**<br>属于 S01 接口表（Ops Table） | 「只有按账号查人这一步各家不同」「验账号密码的办法、用户权限从哪来，由部署决定」「换一个第三方拿用户资料的办法」「每个请求用哪个认证器由一段代码现场决定」。<br>可换的只有一个操作，不需要登记表。 | 两个以上操作：用接口。手里是一张「签发方或租户 → 处理方」的名单、名单外要拒：看 S02「按编号精确查表」。返回空是什么意思说不清：先定清楚，安全判断里空按拒绝。 | 这里的写法和那边一样，照 [spring 的例子页](../../../archs/spring/x1/S01-single-method-callback.md) 写 | [10 处](S01.md#只有一步可换传一个单方法接口) |
| **启动时定一个，有默认，可整个换掉**<br>属于 S03 可切换策略（Switchable Policy） | 「默认按网页的方式回应，这套纯接口系统要整个改成只回状态码」「登录成功、登出、被踢下线后回什么，各项目可以换」。<br>一套系统只要一种做法，装配时定下，默认值够安全、换不换只影响表现。 | 默认值关系到放不放行：看下一行。要在线切换：看最后一行。同一套系统里网页和接口要不同反应：看 S04「按请求特征挑一个处理者」。按出错类型给不同回应：看 S02 那一行。 | 这里的写法和那边一样，照 [spring 的例子页](../../../archs/spring/x1/S03-default-slot.md) 写 | [16 处](S03.md#启动时定一个有默认可整个换掉) |
| **装配时挑一个，没配取最严的，挑不出就起不来**<br>属于 S03 可切换策略（Switchable Policy） | 「不配置时必须是最严的」「默认只认请求头里的令牌，别的位置要显式打开」「自包含令牌和查库令牌，系统里只能选一种」「没指定就用系统里唯一的那个实现」。<br>安全相关的做法或部件，启动时定。 | 只是换页面或返回格式：用上一行。几种做法要同时有效、每个请求挨个认：看 S04。 | [没配就取最严的，挑不出就起不来（DefaultBearerTokenResolver 等）](S03-strictest-default.md) | [9 处](S03.md#装配时挑一个没配取最严的挑不出就起不来) |
| **没指定就按装了哪个依赖来挑**<br>属于 S03 可切换策略（Switchable Policy） | 「装了哪个 JSON 库就用哪个」「不配置也要能跑」。<br>几个实现分别依赖不同的库，显式指定优先。 | 选错会影响安全或出钱：必须显式指定。 | 这里的写法和那边一样，照 [spring 的例子页](../../../archs/spring/x1/S03-classpath-detect.md) 写 | [1 处](S03.md#没指定就按装了哪个依赖来挑) |
| **全局缺省，每个使用点可另点一个**<br>属于 S03 可切换策略（Switchable Policy） | 「大部分接口用通用校验，这几个单独指定」。<br>有一个全局缺省，个别声明处按名字另点。 | 所有使用点总是一起换：用「启动时定一个」。按网址分两套认证或检查：看 S04「按请求特征挑一个处理者」。 | 这个框架里没有实例，照 [spring 的例子页](../../../archs/spring/x1/S03-key-generator.md) 写 | 没有 |
| **运行中按名字切换，出错退回默认**<br>属于 S03 可切换策略（Switchable Policy） | 「运营在后台换算法，不停服」「运营按租户挑一个算法，随时能改」。<br>需要在线切换和审计。安全策略不要退回到更宽松的默认。 | 只在部署时定一次：用「启动时定一个」。请求自带签发方或租户、每家固定一个处理方且名单外要拒：看 S02「按编号精确查表」。 | 这个框架里没有可照的例子，照 [规格卡](../../../shapes/S03-switchable-policy.md) 写 | 没有 |
| **数据里带着「用哪套算法」的标记，按标记查表**<br>属于 S02 注册与匹配表（Registry + Match Table） | 「老用户的密码还是旧算法存的，要能照常登录」「换加密方式但不能让用户重设密码」「登录成功顺手换成新算法」。<br>存下来的数据自己带着算法或版本标记，新旧要并存。 | 标记由请求参数带来而不是存在数据里：看「按编号精确查表」。没有标记、只能试：看认领链那几行。 | [按数据里的算法标记查表（DelegatingPasswordEncoder）](S02-prefix-lookup.md) | [1 处](S02.md#数据里带着用哪套算法的标记按标记查表) |
| **按编号精确查表，不认识就拒绝**<br>属于 S02 注册与匹配表（Registry + Match Table） | 「每个签发方（租户、渠道）用自己的验证方式，名单外的一律拒」「按钥匙编号挑密钥」「缺哪一步认证就引导去补哪一步」。<br>手里有一个明确的值，一个值只对应一个处理方；查不到走拒绝。借的页在报错里带已登记的键清单，这份清单只进日志，不回给对方。 | 一个值能对上多条：看「按异常类型挑回应」。请求里没有这样的值：看认领链那几行。 | 这里的写法和那边一样，照 [spring 的例子页](../../../archs/spring/x1/S02-sub-protocol-handler.md) 写 | [5 处](S02.md#按编号精确查表不认识就拒绝) |
| **按出错类型挑回应，能对上多条时取最具体的**<br>属于 S02 注册与匹配表（Registry + Match Table） | 「账号锁定、密码过期、没权限各给不同的提示页或状态码」「其余走通用的处理」。<br>键有继承或通配关系，要写死谁优先（子类型先于父类型），不能靠登记先后；另有一个从严的缺省。借的页只讲登记查重和启动核对：按父类型逐级找要自己写，它查不到是抛错，这里要落到缺省。 | 键是单个精确值：看「按编号精确查表」。 | 这里的写法和那边一样，照 [spring 的例子页](../../../archs/spring/x1/S02-handler-method-mapping.md) 写 | [2 处](S02.md#按出错类型挑回应能对上多条时取最具体的) |
| **内置一套检查项，使用方换掉或增删几项**<br>属于 S02 注册与匹配表（Registry + Match Table） | 「系统自带一批校验，某个客户要换掉其中一条、放宽时间误差」。<br>每一类都有内置实现，覆盖是预期内的事。借的页只讲按键换掉，增删要另写，删安全校验要显式声明。 | 没有内置项、重复就是配置错误：看「按编号精确查表」。安全校验被删掉要能在启动时发现。 | 这里的写法和那边一样，照 [spring 的例子页](../../../archs/spring/x1/S02-overridable-defaults.md) 写 | [1 处](S02.md#内置一套检查项使用方换掉或增删几项) |
| **多种登录方式挨个认**<br>属于 S04 认领链（Claim Chain） | 「支持账号密码、短信验证码、扫码、接口令牌登录」「以后还要加别的登录方式」「账号锁定了换种方式也不能进」。<br>同一个入口，看凭证种类决定谁来验；一种凭证可能有不止一家能验。 | 按网址就能定用哪套：看「按请求特征挑一个处理者」。 | [多种登录方式挨个认（ProviderManager）](S04-login-provider-chain.md) | [4 处](S04.md#多种登录方式挨个认) |
| **按请求特征挑一个处理者**<br>属于 S04 认领链（Claim Chain） | 「网页没登录跳登录页，接口回 401」「后台和开放接口用不同的认证」「不同路径套不同的一组检查」。<br>看路径、请求头就能分开，一张有序的「条件 → 处理者」表加一个缺省。 | 要读了凭证内容才知道归谁：看「多种登录方式挨个认」；凭证写法或存放位置不固定、要试着解析才知道：看「挨个直接试」。 | [按请求特征挑一个处理者（Delegating* 组合）](S04-matcher-dispatch.md) | [3 处](S04.md#按请求特征挑一个处理者) |
| **挨个直接试，认不了就换下一个**<br>属于 S04 认领链（Claim Chain） | 「令牌可能在请求头也可能在表单里」「先从会话里找登录状态，没有再从别处找」「几种发令牌的办法挨个试」。<br>各家看了输入才知道认不认，认得就顺手给出结果；都不认时调用方必须明确报错。 | 验人身份的链，出错和锁定要分开处理：看「多种登录方式挨个认」。 | 这里的写法和那边一样，照 [spring 的例子页](../../../archs/spring/x1/S04-protocol-resolver.md) 写 | [5 处](S04.md#挨个直接试认不了就换下一个) |
| **先问谁能接，再让他做**<br>属于 S04 认领链（Claim Chain） | 「几种声明权限的写法并存，一个方法听哪一种」「返回的列表、集合里的每条数据也要按权限控制」。<br>认不认只看类型或定义，结果可以缓存；没人认领要按拒绝处理。返回的集合要逐个元素套检查，不认识的容器类型要拒绝（借的页没写这一条）。 | 认不认要看本次请求的数据：看「挨个直接试」。 | 这里的写法和那边一样，照 [spring 的例子页](../../../archs/spring/x1/S04-argument-resolver-composite.md) 写 | [2 处](S04.md#先问谁能接再让他做) |

## 需求里还带着别的事

- 不是挑一个，而是每道检查都要过一遍、按顺序拦截 → [X12 钩子：在 Spring Security 里怎么写](../x12/README.md)
- 哪个路径、哪个角色能做什么，只是一张规则表 → [X03 表驱动：在 Spring Security 里怎么写](../x3/README.md)
- 各模块声明的处理器要自动收齐 → [X02 自注册与装配：在 Spring Security 里怎么写](../x2/README.md)
- 第三方登录返回的资料要换成本系统的用户 → [X04 对接：在 Spring Security 里怎么写](../x4/README.md)
- 一次性链接、验证码有发出、用掉、过期这些状态 → [X08 状态机：在 Spring Security 里怎么写](../x8/README.md)
- 同一账号只能在几台设备登录、要限次数 → [X13 限额与流控：在 Spring Security 里怎么写](../x13/README.md)

## 别和这些混

- 和 X12 钩子：插件是「选一家来做」，钩子是「每一家都要过一遍」。
- 和 X03 表驱动：各家要写各自的代码，用插件；各家只是参数不同，用表。
- 和 X04 对接：X01 管怎么接进来，X04 管接进来以后格式、能力、版本的差异怎么抹平，两者常一起用。
- S02 和 S04：看「归谁」的判断写在哪。钥匙是登记时声明的数据、由引擎查表，用 S02（能查重、能列清单、和登记先后无关）；每家自己写一段判断、引擎挨个问，用 S04。两段式的，外层 S02、里层 S04。

## 证据：这个框架里的全部实例

共 81 处，31 处贴合。「贴合」是固定流程、扩展点、检查三样都对得上；「部分」是缺一样，或者写法不同。每条实例有一张卡，带逐字源码。

- [S01 接口表（Ops Table）](S01.md)：贴合 21，部分 11
- [S02 注册与匹配表（Registry + Match Table）](S02.md)：贴合 4，部分 5
- [S03 可切换策略（Switchable Policy）](S03.md)：贴合 0，部分 26
- [S04 认领链（Claim Chain）](S04.md)：贴合 6，部分 8

## 主要归在别处，但也用到它

- [用户对象缓存 UserCache 的未命中装载](../x17/cases/Z01-09.md) `Z01-09` → X17/S38
- [认证成败事件与异常到事件类型的映射 AuthenticationEventPublisher](../x12/cases/Z01-11.md) `Z01-11` → X12/S20
- [一次性令牌签发与一次性消费 OneTimeTokenService](../x8/cases/Z01-16.md) `Z01-16` → X08/S42
- [角色层级展开 RoleHierarchy](../x3/cases/Z02-06.md) `Z02-06` → X03/NEW
- [RunAs 临时换身份与归还（RunAsManager）](../x5/cases/Z05-02.md) `Z05-02` → X05/S09
- [投票式访问决策（AccessDecisionManager + AccessDecisionVoter）](../x12/cases/Z05-04.md) `Z05-04` → X12/S22
- [方法上声明访问要求（@Secured / JSR-250 / @Pre、@Post 与 MethodSecurityMetadataSource）](../x14/cases/Z05-06.md) `Z05-06` → X14/S31
- [消息匹配器与与或组合（MessageMatcher / AbstractMessageMatcherComposite）](../x12/cases/Z05-11.md) `Z05-11` → X12/S22
- [目录条目与 UserDetails 互译（UserDetailsContextMapper）](../x4/cases/Z06-04.md) `Z06-04` → X04/S07
- [无状态 CAS 票据缓存（StatelessTicketCache）](../x17/cases/Z06-06.md) `Z06-06` → X17/S38
- [各认证方式向共享收集表登记缺省入口点、拒绝处理器与 CSRF 豁免（AuthenticationConfigBuilder.selectEntryPoint）](../x2/cases/Z07-04.md) `Z07-04` → X02/S32
- [按切点顺序首个命中的方法授权（PointcutDelegatingAuthorizationManager）](../x3/cases/Z07-05.md) `Z07-05` → X03/S23
- [授权客户端管理器的自动装配与授权类型提供者收集（OAuth2AuthorizedClientManagerRegistrar）](../x2/cases/Z07-10.md) `Z07-10` → X02/S32
- [安全构建器的两阶段装配（AbstractConfiguredSecurityBuilder / SecurityConfigurer）](../x5/cases/Z08-01.md) `Z08-01` → X05/P01
- [可替换的链组装方式（FilterChainDecorator 与观测套层）](../x12/cases/Z12-04.md) `Z12-04` → X12/S41
- [URL 授权规则表（RequestMatcherDelegatingAuthorizationManager）](../x3/cases/Z12-08.md) `Z12-08` → X03/S23
- [请求凭据翻译成统一的 Authentication（AuthenticationConverter）](../x4/cases/Z12-13.md) `Z12-13` → X04/S07
- [会话固定保护模板（AbstractSessionFixationProtectionStrategy）](../x5/cases/Z13-10.md) `Z13-10` → X05/P01
- [请求缓存：认证前存下请求，通过后回放一次（RequestCache / SavedRequest）](../x11/cases/Z14-05.md) `Z14-05` → X11/S19
- [匹配器组合（AndRequestMatcher / OrRequestMatcher / Negated / RequestMatchers）](../x12/cases/Z14-07.md) `Z14-07` → X12/S22
- [并发会话上限 ConcurrentSessionControlServerAuthenticationSuccessHandler / ServerMaximumSessionsExceededHandler](../x13/cases/Z15-26.md) `Z15-26` → X13/S48
- [可替换的请求校验器（Consumer<OAuth2AuthenticationContext> 与 DEFAULT_ 常量）](../x12/cases/Z17-03.md) `Z17-03` → X12/S22
- [授权同意的可替换决策点（authorizationConsentRequired / authorizationConsentCustomizer）](../x12/cases/Z17-04.md) `Z17-04` → X12/S43
- [授权服务器端点过滤器固定流程（OAuth2TokenEndpointFilter 等各 *EndpointFilter）](../x5/cases/Z18-01.md) `Z18-01` → X05/P01
- [客户端认证过滤器（OAuth2ClientAuthenticationFilter）](../x5/cases/Z18-03.md) `Z18-03` → X05/P01
- [取已授权客户端的固定流程（AuthorizedClientServiceOAuth2AuthorizedClientManager 及响应式版）](../x17/cases/Z19-01.md) `Z19-01` → X17/S40
- [令牌端点请求模板（AbstractRestClient / AbstractWebClientReactive OAuth2AccessTokenResponseClient 与默认参数、请求头转换器）](../x5/cases/Z19-06.md) `Z19-06` → X05/P01
- [客户端登记表（ClientRegistration + ClientRegistrationRepository）](../x3/cases/Z20-01.md) `Z20-01` → X03/NEW
- [授权请求组装与安全缺省（OAuth2AuthorizationRequestResolver + Customizer）](../x5/cases/Z20-06.md) `Z20-06` → X05/P01
- [出站请求挂访问令牌（OAuth2ClientHttpRequestInterceptor / ExchangeFilterFunction）](../x12/cases/Z20-12.md) `Z20-12` → X12/S41
- [JWT 解码固定流程（NimbusJwtDecoder / NimbusReactiveJwtDecoder）](../x5/cases/Z22-01.md) `Z22-01` → X05/P01
- [发出的请求先暂存，回来时取出配对、用过即删（Saml2AuthenticationRequestRepository / Saml2LogoutRequestRepository）](../x8/cases/Z23-03.md) `Z23-03` → X08/S42
- [对方元数据的中立表示 AssertingPartyMetadata（XML 元数据、数据库行、手工配置都翻成它）](../x4/cases/Z23-07.md) `Z23-07` → X04/S07
- [WebAuthn 一次性挑战：options 过滤器发出、仓库暂存、验证时取出即删](../x8/cases/Z24-01.md) `Z24-01` → X08/S42
- [WebAuthn 扩展项：按 extensionId 开放透传，不认识的返回扩展跳过](../x4/cases/Z24-05.md) `Z24-05` → X04/S29
