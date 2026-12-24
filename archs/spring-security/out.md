# 对不上任何构形的机制

[← 总览](README.md)

> 由 `tools/arch_build.py` 生成，不要手改。源码 `7.2.1 @ b21fb6d69a13`。

共 24 处。多数是写死的规则或单个协定，不必勉强套构形；反复出现的主题列在前面，等更多框架的证据再决定要不要立新构形。

## 反复出现的主题

| 主题 | 怎么认 | 证据 |
|---|---|---|
| **缺省从严，放宽要显式写** | 使用者什么都不写时拿到的是不是最严的行为，放宽必须写出一个关闭或受信的开关或整个顶掉？ | `Z07-14`、`Z08-16`、`Z13-19`、`Z16-09`、`Z25-03` |
| **外来数据进门先按写死的限制拒收** | 是否在解析外部数据之前或之中用名单、上限、个数检查直接拒绝，且没有登记新规则的入口？ | `Z13-19`、`Z18-07`、`Z23-10`、`Z23-11` |
| **拼进另一种语法前缺省转义** | 外部值拼进 HTML、DN、过滤器时，是否由拼接入口统一转义、原样插入要另选方法？ | `Z06-08`、`Z12-26` |
| **秘密值不从耗时和报错里漏出去** | 这段代码是否只为让比对耗时、失败报错不随秘密内容或账号是否存在而变化？ | `Z01-05`、`Z04-03` |
| **只验签名、不留记录的凭据** | 服务端是否只靠重算签名或比对密钥哈希认出自己发过的东西，不存记录、同一份可反复用？ | `Z12-23`、`Z13-06`、`Z06-07` |
| **可信对象只能从一个关口造出** | 对象的可信或合法状态是否只能经指定的构造或 build() 进入，别的路径被拒绝？ | `Z01-13`、`Z16-09` |
| **声明写在多处或带模板时的解析规矩** | 问题是不是注解写在方法、父类、接口、类或元注解上时，最后哪一份、什么内容生效？ | `Z03-09`、`Z03-11` |

## 清单

| 机制 | 解决什么 | 为什么对不上 | 位置 |
|---|---|---|---|
| **防用户枚举：查无此人也做一次口令比对、异常归一** `Z01-05` | 让「用户不存在」和「口令错误」在响应时间和报错内容上难以区分；账号被锁、被停用时只补齐耗时，仍抛各自的异常。 |  | `DaoAuthenticationProvider.java:114`、`DaoAuthenticationProvider.java:156`、`AbstractUserDetailsAuthenticationProvider.java:154` |
| **setAuthenticated(true) 一律拒绝，可信状态经带权限的构造或 Builder 进入（UsernamePasswordAuthenticationToken）** `Z01-13` | 防止任意代码把一个未核验的令牌直接标成已认证。 |  | `UsernamePasswordAuthenticationToken.java:122`、`UsernamePasswordAuthenticationToken.java:105`、`UsernamePasswordAuthenticationToken.java:56` |
| **安全注解的查找与唯一性 UniqueSecurityAnnotationScanner** `Z03-09` | 方法或参数上的安全注解可能写在本方法、父类、接口、类上：固定谁生效，多处冲突时拒绝而不是随便挑一个。 |  | `UniqueSecurityAnnotationScanner.java:140`、`UniqueSecurityAnnotationScanner.java:204`、`UniqueSecurityAnnotationScanner.java:218` |
| **带占位符的组合安全注解 ExpressionTemplateSecurityAnnotationScanner / ExpressionTemplateValueProvider** `Z03-11` | 让使用者用元注解封装常用的安全表达式，实际参数从组合注解的属性填进去。 |  | `ExpressionTemplateSecurityAnnotationScanner.java:133`、`ExpressionTemplateSecurityAnnotationScanner.java:180`、`ExpressionTemplateValueProvider.java:48` |
| **秘密值比对一律用恒定时间比较（Utf8.isEqual / MessageDigest.isEqual）** `Z04-03` | 比对密码哈希时不能因为第几个字节不同而提前返回，否则能按耗时猜出内容。 |  | `Utf8.java:82`、`PasswordEncoderUtils.java:40`、`BCrypt.java:783` |
| **WebSocket 连接的 CSRF 校验（握手存令牌、CONNECT 帧核对）** `Z05-14` | 防止跨站页面借用户会话建立 STOMP 连接。 |  | `CsrfTokenHandshakeInterceptor.java:60`、`XorCsrfChannelInterceptor.java:62`、`CsrfChannelInterceptor.java:57` |
| **一次性用户对象构造器（LdapUserDetailsImpl.Essence 一族）** `Z06-05` | 属性很多、分层继承的用户对象要先攒齐、检查过才交出去，交出后构造器作废。 | LdapUserDetailsImpl.java:216-224 只做几项非空断言就把构造器里的对象交出、引用置空；没有现有状态被替换，也没有「全部生效或全不生效」的问题，是普通的生成器。与同框架 Z16-09（build 时检查的唯一构造关口，记 OUT）同样判。上一批 Z19-01（先可变后冻结）记 X10/S15，若主持人认为应对齐它则改记 X10/S15 部分。 | `LdapUserDetailsImpl.java:171`、`LdapUserDetailsImpl.java:216`、`LdapUserDetailsImpl.java:222` |
| **已认证令牌带签发方密钥哈希（CAS、匿名、记住我的 keyHash）** `Z06-07` | provider 发出的已认证令牌再次送来认证时，要能认出是自己配置的同一密钥签发的。 |  | `CasAuthenticationProvider.java:109`、`CasAuthenticationToken.java:123`、`CasAuthenticationProvider.java:97` |
| **外部输入进 LDAP DN 和过滤器前先转义（LdapEncoder）** `Z06-08` | 用户名等外部输入拼进 DN 或过滤器会被注入。 |  | `AbstractLdapAuthenticator.java:99`、`SpringSecurityLdapTemplate.java:168`、`LdapEncoder.java:60` |
| **CAS 网关试探登录：只试一次、回来续原请求（CasGatewayAuthenticationRedirectFilter）** `Z06-10` | 想顺带认出已在 CAS 登录的访客，又不能强制登录、不能来回重定向。 |  | `CasGatewayAuthenticationRedirectFilter.java:97`、`CasGatewayResolverRequestMatcher.java:51`、`CasAuthenticationFilter.java:263` |
| **角色前缀的全局缺省与覆盖（GrantedAuthorityDefaults）** `Z07-11` | 让所有用到 ROLE_ 前缀的部件从同一个可选 bean 取值。 |  | `GrantedAuthorityDefaultsParserUtils.java:57`、`GrantedAuthorityDefaults.java:31`、`HttpConfigurationBuilder.java:1018` |
| **命名空间的防护缺省开启、只能显式关闭（<http> 装配）** `Z07-14` | 什么都不写也带上 CSRF、安全响应头、会话固定防护、匿名身份和授权过滤器。 |  | `CsrfBeanDefinitionParser.java:93`、`HeadersBeanDefinitionParser.java:143`、`HttpConfigurationBuilder.java:468` |
| **没给安全配置时的缺省拒绝（WebFlux 缺省链、RSocket 缺省拦截器、WebSocket 缺省授权）** `Z08-16` | 使用者什么规则都没写时不能放行。 |  | `WebFluxSecurityConfiguration.java:128`、`WebFluxSecurityConfiguration.java:111`、`SecuritySocketAcceptorInterceptorConfiguration.java:42` |
| **Digest 自带签名与期限的 nonce** `Z12-23` | 服务端不存 nonce，也能认出是自己发的、有没有过期。 |  | `DigestAuthenticationEntryPoint.java:83`、`DigestAuthenticationEntryPoint.java:92`、`DigestAuthenticationFilter.java:409` |
| **默认缺省转义的页面模板（HtmlTemplates）** `Z12-26` | 内置页面拼 HTML 时不能因漏转义被注入，也不能漏填占位符。 |  | `HtmlTemplates.java:64`、`HtmlTemplates.java:76`、`HtmlTemplates.java:103` |
| **无状态签名记住我 cookie（TokenBasedRememberMeServices）** `Z13-06` | 服务端不存任何东西，也能验证 cookie 没被改、没过期，改密码后自动失效。 |  | `TokenBasedRememberMeServices.java:126`、`TokenBasedRememberMeServices.java:154`、`TokenBasedRememberMeServices.java:302` |
| **可疑请求默认拒绝（StrictHttpFirewall）** `Z13-19` | 路径里的编码斜杠、分号等会让鉴权匹配和实际路由看到不同的地址，默认一律拒收。 |  | `StrictHttpFirewall.java:516`、`StrictHttpFirewall.java:545`、`StrictHttpFirewall.java:234` |
| **客户端登记的唯一构造关口与安全缺省（RegisteredClient.Builder.build）** `Z16-09` | 客户端配置来自代码、数据库或动态注册，任何来源造出的对象都要过同一套校验和安全缺省。 |  | `RegisteredClient.java:529`、`RegisteredClient.java:546`、`RegisteredClient.java:556` |
| **端点请求参数的取法规矩：同名参数只许出现一次，查询串与表单体分开取（OAuth2EndpointUtils 与各 AuthenticationConverter）** `Z18-07` | 防参数污染：重复参数、把表单参数混进查询串都可能让前后两处读到不同的值。 |  | `OAuth2EndpointUtils.java:58`、`OAuth2EndpointUtils.java:67`、`OAuth2AuthorizationCodeAuthenticationConverter.java:65` |
| **按签发地址发现元数据：固定顺序试端点并核对 issuer（JwtDecoderProviderConfigurationUtils）** `Z22-15` | 只给 issuer 就能配出解码器，同时防止拿到别家的元数据。 |  | `JwtDecoderProviderConfigurationUtils.java:109`、`JwtDecoderProviderConfigurationUtils.java:198`、`JwtDecoderProviderConfigurationUtils.java:118` |
| **按几种线索依次认领“这条报文属于哪个登记”** `Z23-05` | 回调地址里不一定带 registrationId，要有固定的退路。 | BaseOpenSamlAuthenticationTokenConverter.java:109-114 只是三个私有方法的固定回退，使用者能换仓库和匹配器，但加不了认领者；不满足认领链的扩展点。 | `BaseOpenSamlAuthenticationTokenConverter.java:109`、`BaseOpenSamlAuthenticationTokenConverter.java:151`、`BaseOpenSamlLogoutRequestValidatorParametersResolver.java:114` |
| **数据库里证书字段的反序列化白名单（AllowlistObjectInputFilter）** `Z23-10` | 从数据库读回的二进制做 Java 反序列化，被篡改时不能实例化任意类。 |  | `JdbcAssertingPartyMetadataRepository.java:250`、`JdbcAssertingPartyMetadataRepository.java:272`、`JdbcAssertingPartyMetadataRepository.java:302` |
| **入站 SAML 报文解码的安全缺省（Saml2Utils 解码器）** `Z23-11` | 外部报文可能是畸形 Base64 或压缩炸弹。 |  | `Saml2Utils.java:135`、`Saml2Utils.java:199`、`Saml2Utils.java:212` |
| **从地址加载对方元数据时的信任要求（OpenSaml5AssertingPartyMetadataRepository 的 builder）** `Z25-03` | 远端元数据决定信任哪张证书，不能来路不明就照单全收。 |  | `OpenSaml5AssertingPartyMetadataRepository.java:156`、`OpenSaml5AssertingPartyMetadataRepository.java:198`、`OpenSaml5AssertingPartyMetadataRepository.java:214` |

## 完整位置

- `Z01-05` 防用户枚举：查无此人也做一次口令比对、异常归一
  - `core/src/main/java/org/springframework/security/authentication/dao/DaoAuthenticationProvider.java:114` `mitigateAgainstTimingAttack`
  - `core/src/main/java/org/springframework/security/authentication/dao/DaoAuthenticationProvider.java:156` `matches`
  - `core/src/main/java/org/springframework/security/authentication/dao/AbstractUserDetailsAuthenticationProvider.java:154` `BadCredentialsException`
  - `core/src/main/java/org/springframework/security/authentication/AbstractUserDetailsReactiveAuthenticationManager.java:156` `matches`
  - `core/src/main/java/org/springframework/security/authentication/dao/AbstractUserDetailsAuthenticationProvider.java:191` `additionalAuthenticationChecks`

- `Z01-13` setAuthenticated(true) 一律拒绝，可信状态经带权限的构造或 Builder 进入（UsernamePasswordAuthenticationToken）
  - `core/src/main/java/org/springframework/security/authentication/UsernamePasswordAuthenticationToken.java:122` `isTrue`
  - `core/src/main/java/org/springframework/security/authentication/UsernamePasswordAuthenticationToken.java:105` `authenticated`
  - `core/src/main/java/org/springframework/security/authentication/UsernamePasswordAuthenticationToken.java:56` `setAuthenticated`

- `Z03-09` 安全注解的查找与唯一性 UniqueSecurityAnnotationScanner
  - `core/src/main/java/org/springframework/security/core/annotation/UniqueSecurityAnnotationScanner.java:140` `AnnotationConfigurationException`
  - `core/src/main/java/org/springframework/security/core/annotation/UniqueSecurityAnnotationScanner.java:204` `findClosestMethodAnnotations`
  - `core/src/main/java/org/springframework/security/core/annotation/UniqueSecurityAnnotationScanner.java:218` `findClosestClassAnnotations`
  - `core/src/main/java/org/springframework/security/core/annotation/SecurityAnnotationScanners.java:48` `requireUnique`

- `Z03-11` 带占位符的组合安全注解 ExpressionTemplateSecurityAnnotationScanner / ExpressionTemplateValueProvider
  - `core/src/main/java/org/springframework/security/core/annotation/ExpressionTemplateSecurityAnnotationScanner.java:133` `replacePlaceholders`
  - `core/src/main/java/org/springframework/security/core/annotation/ExpressionTemplateSecurityAnnotationScanner.java:180` `getExpressionTemplateValue`
  - `core/src/main/java/org/springframework/security/core/annotation/ExpressionTemplateValueProvider.java:48` `getExpressionTemplateValue`
  - `core/src/main/java/org/springframework/security/core/annotation/AnnotationTemplateExpressionDefaults.java:30` `ignoreUnknown`

- `Z04-03` 秘密值比对一律用恒定时间比较（Utf8.isEqual / MessageDigest.isEqual）
  - `crypto/src/main/java/org/springframework/security/crypto/codec/Utf8.java:82` `MessageDigest.isEqual`
  - `crypto/src/main/java/org/springframework/security/crypto/password/PasswordEncoderUtils.java:40` `Utf8.isEqual`
  - `crypto/src/main/java/org/springframework/security/crypto/bcrypt/BCrypt.java:783` `MessageDigest.isEqual`
  - `crypto/src/main/java/org/springframework/security/crypto/argon2/Argon2PasswordEncoder.java:158` `result`
  - `crypto/src/main/java/org/springframework/security/crypto/password/NoOpPasswordEncoder.java:48` `equals`

- `Z05-14` WebSocket 连接的 CSRF 校验（握手存令牌、CONNECT 帧核对）
  - `messaging/src/main/java/org/springframework/security/messaging/web/socket/server/CsrfTokenHandshakeInterceptor.java:60` `attributes`
  - `messaging/src/main/java/org/springframework/security/messaging/web/csrf/XorCsrfChannelInterceptor.java:62` `equalsConstantTime`
  - `messaging/src/main/java/org/springframework/security/messaging/web/csrf/CsrfChannelInterceptor.java:57` `equals`
  - `messaging/src/main/java/org/springframework/security/messaging/web/csrf/XorCsrfTokenUtils.java:60` `xorCsrf`

- `Z06-05` 一次性用户对象构造器（LdapUserDetailsImpl.Essence 一族）
  - `ldap/src/main/java/org/springframework/security/ldap/userdetails/LdapUserDetailsImpl.java:171` `createTarget`
  - `ldap/src/main/java/org/springframework/security/ldap/userdetails/LdapUserDetailsImpl.java:216` `createUserDetails`
  - `ldap/src/main/java/org/springframework/security/ldap/userdetails/LdapUserDetailsImpl.java:222` `null`
  - `ldap/src/main/java/org/springframework/security/ldap/userdetails/Person.java:151` `createUserDetails`
  - `ldap/src/main/java/org/springframework/security/ldap/userdetails/InetOrgPerson.java:231` `InetOrgPerson`

- `Z06-07` 已认证令牌带签发方密钥哈希（CAS、匿名、记住我的 keyHash）
  - `cas/src/main/java/org/springframework/security/cas/authentication/CasAuthenticationProvider.java:109` `getKeyHash`
  - `cas/src/main/java/org/springframework/security/cas/authentication/CasAuthenticationToken.java:123` `hashCode`
  - `cas/src/main/java/org/springframework/security/cas/authentication/CasAuthenticationProvider.java:97` `hasText`

- `Z06-08` 外部输入进 LDAP DN 和过滤器前先转义（LdapEncoder）
  - `ldap/src/main/java/org/springframework/security/ldap/authentication/AbstractLdapAuthenticator.java:99` `nameEncode`
  - `ldap/src/main/java/org/springframework/security/ldap/SpringSecurityLdapTemplate.java:168` `filterEncode`
  - `ldap/src/main/java/org/springframework/security/ldap/LdapEncoder.java:60` `filterEncode`
  - `ldap/src/main/java/org/springframework/security/ldap/authentication/LdapEncoder.java:80` `nameEncode`

- `Z06-10` CAS 网关试探登录：只试一次、回来续原请求（CasGatewayAuthenticationRedirectFilter）
  - `cas/src/main/java/org/springframework/security/cas/web/CasGatewayAuthenticationRedirectFilter.java:97` `CAS_GATEWAY_AUTHENTICATION_ATTR`
  - `cas/src/main/java/org/springframework/security/cas/web/CasGatewayResolverRequestMatcher.java:51` `storeGatewayInformation`
  - `cas/src/main/java/org/springframework/security/cas/web/CasAuthenticationFilter.java:263` `removeAttribute`
  - `cas/src/main/java/org/springframework/security/cas/web/CasGatewayAuthenticationRedirectFilter.java:111` `setRequestMatcher`

- `Z07-11` 角色前缀的全局缺省与覆盖（GrantedAuthorityDefaults）
  - `config/src/main/java/org/springframework/security/config/http/GrantedAuthorityDefaultsParserUtils.java:57` `ifUnique`
  - `config/src/main/java/org/springframework/security/config/core/GrantedAuthorityDefaults.java:31` `rolePrefix`
  - `config/src/main/java/org/springframework/security/config/http/HttpConfigurationBuilder.java:1018` `setRolePrefix`
  - `config/src/main/java/org/springframework/security/config/method/GlobalMethodSecurityBeanDefinitionParser.java:293` `RoleVoter`

- `Z07-14` 命名空间的防护缺省开启、只能显式关闭（<http> 装配）
  - `config/src/main/java/org/springframework/security/config/http/CsrfBeanDefinitionParser.java:93` `disabled`
  - `config/src/main/java/org/springframework/security/config/http/HeadersBeanDefinitionParser.java:143` `addIfNotPresent`
  - `config/src/main/java/org/springframework/security/config/http/HttpConfigurationBuilder.java:468` `OPT_CHANGE_SESSION_ID`
  - `config/src/main/java/org/springframework/security/config/http/AuthenticationConfigBuilder.java:722` `enabled`

- `Z08-16` 没给安全配置时的缺省拒绝（WebFlux 缺省链、RSocket 缺省拦截器、WebSocket 缺省授权）
  - `config/src/main/java/org/springframework/security/config/annotation/web/reactive/WebFluxSecurityConfiguration.java:128` `authenticated`
  - `config/src/main/java/org/springframework/security/config/annotation/web/reactive/WebFluxSecurityConfiguration.java:111` `isEmpty`
  - `config/src/main/java/org/springframework/security/config/annotation/rsocket/SecuritySocketAcceptorInterceptorConfiguration.java:42` `getIfAvailable`
  - `config/src/main/java/org/springframework/security/config/annotation/rsocket/SecuritySocketAcceptorInterceptorConfiguration.java:55` `authenticated`
  - `config/src/main/java/org/springframework/security/config/annotation/web/socket/WebSocketMessageBrokerSecurityConfiguration.java:65` `ANY_MESSAGE_AUTHENTICATED`

- `Z12-23` Digest 自带签名与期限的 nonce
  - `web/src/main/java/org/springframework/security/web/authentication/www/DigestAuthenticationEntryPoint.java:83` `md5Hex`
  - `web/src/main/java/org/springframework/security/web/authentication/www/DigestAuthenticationEntryPoint.java:92` `stale`
  - `web/src/main/java/org/springframework/security/web/authentication/www/DigestAuthenticationFilter.java:409` `isEqual`
  - `web/src/main/java/org/springframework/security/web/authentication/www/DigestAuthenticationFilter.java:425` `nonceExpiryTime`
  - `web/src/main/java/org/springframework/security/web/authentication/www/DigestAuthenticationFilter.java:198` `isNonceExpired`
  - `web/src/main/java/org/springframework/security/web/authentication/www/NonceExpiredException.java:28` `NonceExpiredException`

- `Z12-26` 默认缺省转义的页面模板（HtmlTemplates）
  - `web/src/main/java/org/springframework/security/web/authentication/ui/HtmlTemplates.java:64` `htmlEscape`
  - `web/src/main/java/org/springframework/security/web/authentication/ui/HtmlTemplates.java:76` `withRawHtml`
  - `web/src/main/java/org/springframework/security/web/authentication/ui/HtmlTemplates.java:103` `IllegalStateException`
  - `web/src/main/java/org/springframework/security/web/authentication/ui/DefaultLogoutPageGeneratingFilter.java:65` `fromTemplate`
  - `webauthn/src/main/java/org/springframework/security/web/webauthn/registration/HtmlTemplates.java:64` `htmlEscape`

- `Z13-06` 无状态签名记住我 cookie（TokenBasedRememberMeServices）
  - `web/src/main/java/org/springframework/security/web/authentication/rememberme/TokenBasedRememberMeServices.java:126` `processAutoLoginCookie`
  - `web/src/main/java/org/springframework/security/web/authentication/rememberme/TokenBasedRememberMeServices.java:154` `RememberMeTokenAlgorithm`
  - `web/src/main/java/org/springframework/security/web/authentication/rememberme/TokenBasedRememberMeServices.java:302` `isEqual`
  - `web/src/main/java/org/springframework/security/web/authentication/rememberme/TokenBasedRememberMeServices.java:238` `makeTokenSignature`

- `Z13-19` 可疑请求默认拒绝（StrictHttpFirewall）
  - `web/src/main/java/org/springframework/security/web/firewall/StrictHttpFirewall.java:516` `getFirewalledRequest`
  - `web/src/main/java/org/springframework/security/web/firewall/StrictHttpFirewall.java:545` `rejectedBlocklistedUrls`
  - `web/src/main/java/org/springframework/security/web/firewall/StrictHttpFirewall.java:234` `urlBlocklistsRemoveAll`
  - `web/src/main/java/org/springframework/security/web/firewall/StrictHttpFirewall.java:835` `allowedHeaderNames`

- `Z16-09` 客户端登记的唯一构造关口与安全缺省（RegisteredClient.Builder.build）
  - `oauth2/oauth2-authorization-server/src/main/java/org/springframework/security/oauth2/server/authorization/client/RegisteredClient.java:529` `build`
  - `oauth2/oauth2-authorization-server/src/main/java/org/springframework/security/oauth2/server/authorization/client/RegisteredClient.java:546` `requireProofKey`
  - `oauth2/oauth2-authorization-server/src/main/java/org/springframework/security/oauth2/server/authorization/client/RegisteredClient.java:556` `validateRedirectUris`
  - `oauth2/oauth2-authorization-server/src/main/java/org/springframework/security/oauth2/server/authorization/converter/OAuth2ClientRegistrationRegisteredClientConverter.java:107` `requireProofKey`

- `Z18-07` 端点请求参数的取法规矩：同名参数只许出现一次，查询串与表单体分开取（OAuth2EndpointUtils 与各 AuthenticationConverter）
  - `oauth2/oauth2-authorization-server/src/main/java/org/springframework/security/oauth2/server/authorization/web/authentication/OAuth2EndpointUtils.java:58` `contains`
  - `oauth2/oauth2-authorization-server/src/main/java/org/springframework/security/oauth2/server/authorization/web/authentication/OAuth2EndpointUtils.java:67` `getQueryParameters`
  - `oauth2/oauth2-authorization-server/src/main/java/org/springframework/security/oauth2/server/authorization/web/authentication/OAuth2AuthorizationCodeAuthenticationConverter.java:65` `codeParams`
  - `oauth2/oauth2-authorization-server/src/main/java/org/springframework/security/oauth2/server/authorization/web/authentication/OAuth2TokenRevocationAuthenticationConverter.java:58` `tokenParams`
  - `oauth2/oauth2-authorization-server/src/main/java/org/springframework/security/oauth2/server/authorization/oidc/web/authentication/OAuth2EndpointUtils.java:45` `contains`

- `Z22-15` 按签发地址发现元数据：固定顺序试端点并核对 issuer（JwtDecoderProviderConfigurationUtils）
  - `oauth2/oauth2-jose/src/main/java/org/springframework/security/oauth2/jwt/JwtDecoderProviderConfigurationUtils.java:109` `oidcRfc8414`
  - `oauth2/oauth2-jose/src/main/java/org/springframework/security/oauth2/jwt/JwtDecoderProviderConfigurationUtils.java:198` `is4xxClientError`
  - `oauth2/oauth2-jose/src/main/java/org/springframework/security/oauth2/jwt/JwtDecoderProviderConfigurationUtils.java:118` `equals`
  - `oauth2/oauth2-jose/src/main/java/org/springframework/security/oauth2/jwt/ReactiveJwtDecoderProviderConfigurationUtils.java:128` `concatMap`
  - `oauth2/oauth2-client/src/main/java/org/springframework/security/oauth2/client/registration/ClientRegistrations.java:195` `getBuilder`

- `Z23-05` 按几种线索依次认领“这条报文属于哪个登记”
  - `saml2/saml2-service-provider/src/main/java/org/springframework/security/saml2/provider/service/web/BaseOpenSamlAuthenticationTokenConverter.java:109` `tokenByAuthenticationRequest`
  - `saml2/saml2-service-provider/src/main/java/org/springframework/security/saml2/provider/service/web/BaseOpenSamlAuthenticationTokenConverter.java:151` `findUniqueByAssertingPartyEntityId`
  - `saml2/saml2-service-provider/src/main/java/org/springframework/security/saml2/provider/service/web/authentication/logout/BaseOpenSamlLogoutRequestValidatorParametersResolver.java:114` `logoutRequestByEntityId`
  - `saml2/saml2-service-provider/src/main/java/org/springframework/security/saml2/provider/service/web/authentication/logout/BaseOpenSamlLogoutResponseResolver.java:147` `findUniqueByAssertingPartyEntityId`

- `Z23-10` 数据库里证书字段的反序列化白名单（AllowlistObjectInputFilter）
  - `saml2/saml2-service-provider/src/main/java/org/springframework/security/saml2/provider/service/registration/JdbcAssertingPartyMetadataRepository.java:250` `ALLOWLIST`
  - `saml2/saml2-service-provider/src/main/java/org/springframework/security/saml2/provider/service/registration/JdbcAssertingPartyMetadataRepository.java:272` `setObjectInputFilter`
  - `saml2/saml2-service-provider/src/main/java/org/springframework/security/saml2/provider/service/registration/JdbcAssertingPartyMetadataRepository.java:302` `!*`
  - `saml2/saml2-service-provider/src/main/java/org/springframework/security/saml2/provider/service/registration/JdbcAssertingPartyMetadataRepository.java:232` `setCredentialsDeserializer`

- `Z23-11` 入站 SAML 报文解码的安全缺省（Saml2Utils 解码器）
  - `saml2/saml2-service-provider/src/main/java/org/springframework/security/saml2/internal/Saml2Utils.java:135` `checkAcceptable`
  - `saml2/saml2-service-provider/src/main/java/org/springframework/security/saml2/internal/Saml2Utils.java:199` `MAX_SIZE`
  - `saml2/saml2-service-provider/src/main/java/org/springframework/security/saml2/internal/Saml2Utils.java:212` `exceeded maximum size`
  - `saml2/saml2-service-provider/src/main/java/org/springframework/security/saml2/provider/service/web/BaseOpenSamlAuthenticationTokenConverter.java:214` `requireBase64`

- `Z25-03` 从地址加载对方元数据时的信任要求（OpenSaml5AssertingPartyMetadataRepository 的 builder）
  - `saml2/saml2-service-provider/src/opensaml5Main/java/org/springframework/security/saml2/provider/service/registration/OpenSaml5AssertingPartyMetadataRepository.java:156` `withMetadataLocation`
  - `saml2/saml2-service-provider/src/opensaml5Main/java/org/springframework/security/saml2/provider/service/registration/OpenSaml5AssertingPartyMetadataRepository.java:198` `Verification credentials are required`
  - `saml2/saml2-service-provider/src/opensaml5Main/java/org/springframework/security/saml2/provider/service/registration/OpenSaml5AssertingPartyMetadataRepository.java:214` `setRequireSignedRoot`
  - `saml2/saml2-service-provider/src/opensaml5Main/java/org/springframework/security/saml2/provider/service/registration/OpenSaml5AssertingPartyMetadataRepository.java:181` `verificationCredentials`
