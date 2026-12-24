# X04 对接：在 Spring Security 里怎么写

[← 总览](../README.md) · [构形说明](../../../shapes/X04-integration.md)

> 由 `tools/arch_build.py` 生成，不要手改。源码 `7.2.1 @ b21fb6d69a13`。

**回答的问题**：外面有许多家（渠道、设备、客户端版本），格式、能力、版本各不相同，核心逻辑怎样只写一遍？

**一句话**：在边界上把差异抹平：格式不同就各自翻译成同一种内部表示；能力不同就先协商、缺的由框架兜底；版本不同就让接口只增不改、新老互相读得懂。核心逻辑只面对抹平之后的样子。

**选之前先问自己**：外面各家哪里不一样：进来的凭据或报文写法不同（要翻成一种）、能做的事不同（要先问清、缺了兜底），还是新老版本不同（设置和报文要能长期只增不改）？

## 选写法

对上「需求里出现什么」那一列，就打开那一行的例子页，照它最后一节「照着写」写。

| 写法 | 需求里出现什么 | 别用的时候 | 照着写 | 这个框架里的实例 |
|---|---|---|---|---|
| **各种登录凭据先翻成一种对象**<br>属于 S07 中立中间表示（Neutral Intermediate Representation） | 表单、请求头、二维码、第三方回调都能登录；后面的验证和审计只写一遍；格式不对直接拒绝。<br>进来的是这一次请求里的凭据。翻译只管解析，验真假在后面。 | 翻的是长期存放的外部记录或对方返回的报文：用下一行。 | [各种登录凭据先翻成一种对象（AuthenticationConverter）](S07-credential-to-one-form.md) | [1 处](S07.md#各种登录凭据先翻成一种对象) |
| **外部报文和记录翻成自家对象**<br>属于 S07 中立中间表示（Neutral Intermediate Representation） | 对接多家身份提供方或目录，字段名、令牌格式、证书来源都不同；验过签的令牌里各家声明的名字不一样；有的从文件读有的从数据库读；内部只认一种。<br>每种来源一个翻译件，核心只读中间对象。缺字段要拒绝，认不出的角色不给权限。验签放在翻译之前，借的页没写。 | 翻的是本次请求带的登录凭据：用上一行。 | 这里的写法和那边一样，照 [spring 的例子页](../../../archs/spring/x4/S07-provider-adapter.md) 写 | [8 处](S07.md#外部报文和记录翻成自家对象) |
| **各家的报错翻成自家一套**<br>属于 S07 中立中间表示（Neutral Intermediate Representation） | 第三方登录或认证服务的错误各不相同；业务只想知道能不能重试；对用户统一说法。<br>要抹平的是失败。对外说法统一，对内记原始原因。借的页只讲分类和能不能重试；对用户统一说法、不让人试出账号存在要自己补。 | 成功报文也各不相同：用上一行。 | 这个框架里没有实例，照 [spring 的例子页](../../../archs/spring/x4/S07-exception-translator.md) 写 | 没有 |
| **有能力走专门的路，没有走通用路**<br>属于 S06 能力协商与回退（Capability Negotiation + Fallback） | 不同数据库大字段读写方式不一样；有的对接方支持更省事的做法，没有的照老办法。<br>能力由对方声明或启动时探测，通用路一定做得成。借的页讲的是省事的快路；缺的是安全能力时直接拒绝，不走更弱的路。 | 两边各有清单要挑一个：用下一行。 | 这里的写法和那边一样，照 [spring 的例子页](../../../archs/spring/x4/S06-optional-capability-interface.md) 写 | [1 处](S06.md#有能力走专门的路没有走通用路) |
| **两边各报清单，求交挑一个**<br>属于 S06 能力协商与回退（Capability Negotiation + Fallback） | 对方说支持哪几种签名算法或认证方式，我方挑一个都支持的；都不支持要明确报错。<br>结果随对方而变。我方清单里只放够安全的，挑不出就拒绝，不降级。借的页按对方权重排序；挑签名算法、认证方式时改成按我方强弱排。 | 只问对方有没有某个能力：用上一行。 | 这个框架里没有实例，照 [spring 的例子页](../../../archs/spring/x4/S06-media-type-negotiation.md) 写 | 没有 |
| **开放的名值设置，缺项补从严值**<br>属于 S29 可扩展接口契约（Extensible Interface Contract） | 接入方的安全设置以后会加项；老记录没有新项；带了不认识的扩展项不能让请求失败。<br>设置或扩展项整包存取、长期只增不改。 | 只是协商这一次用什么：用 S06。 | [设置项开放可增，缺了补从严值（AbstractSettings）](S29-open-settings-map.md) | [2 处](S29.md#开放的名值设置缺项补从严值) |

## 需求里还带着别的事

- 翻好以后按类型找谁来验证 → [X01 插件：在 Spring Security 里怎么写](../x1/README.md)
- 验证过程是固定几步、各种方式只换其中一步 → [X05 步骤链与撤销：在 Spring Security 里怎么写](../x5/README.md)
- 一次性票据、状态参数要防重放和过期 → [X08 状态机：在 Spring Security 里怎么写](../x8/README.md)
- 对方超时，要重试或换备用 → [X07 重试与升级：在 Spring Security 里怎么写](../x7/README.md)
- 翻出来的角色、权限要按规则合并判定 → [X06 先验后提交：在 Spring Security 里怎么写](../x6/README.md)

## 别和这些混

- 和 X01 插件：几乎总是一起用。X01 解决「多家怎么接」，X04 解决「接进来的东西怎么变成一个样」。
- S06 和 X07 的升级阶梯（S12）：S06 是事先知道对方不支持，换一条路；S12 是试了失败以后换更重的手段。

## 证据：这个框架里的全部实例

共 12 处，6 处贴合。「贴合」是固定流程、扩展点、检查三样都对得上；「部分」是缺一样，或者写法不同。每条实例有一张卡，带逐字源码。

- [S07 中立中间表示（Neutral Intermediate Representation）](S07.md)：贴合 6，部分 3
- [S06 能力协商与回退（Capability Negotiation + Fallback）](S06.md)：贴合 0，部分 1
- [S29 可扩展接口契约（Extensible Interface Contract）](S29.md)：贴合 0，部分 2

## 主要归在别处，但也用到它

- [权限映射 GrantedAuthoritiesMapper](../x1/cases/Z03-14.md) `Z03-14` → X01/S03
- [外部角色名转权限 Attributes2GrantedAuthoritiesMapper / MappableAttributesRetriever](../x1/cases/Z03-15.md) `Z03-15` → X01/S03
- [预认证过滤器模板（AbstractPreAuthenticatedProcessingFilter）](../x5/cases/Z13-01.md) `Z13-01` → X05/P01
- [客户端认证过滤器（OAuth2ClientAuthenticationFilter）](../x5/cases/Z18-03.md) `Z18-03` → X05/P01
- [用户信息加载接口（OAuth2UserService / ReactiveOAuth2UserService）](../x1/cases/Z20-03.md) `Z20-03` → X01/S01
- [claim 类型归一的转换器表（MappedJwtClaimSetConverter）](../x3/cases/Z22-11.md) `Z22-11` → X03/S28
- [不透明令牌自省接口与失败分类（OpaqueTokenIntrospector 及三个实现）](../x1/cases/Z22-13.md) `Z22-13` → X01/S01
- [出站 SAML 报文的生成模板与改写钩子（认证请求、登出请求、登出响应、元数据）](../x5/cases/Z23-02.md) `Z23-02` → X05/P01
