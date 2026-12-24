# 规格卡以外的新写法：Spring Security 里的全部实例

[← X03 表驱动](README.md)

> 由 `tools/arch_build.py` 生成，不要手改。源码 `7.2.1 @ b21fb6d69a13`。

共 5 处。点实例名看它的卡片：说明、逐字源码、归类依据。要写代码，看每种写法下面列的例子页。

## 一个对接方一行连接参数

「支持微信、GitHub、企业账号登录」「几十个商户各有密钥和回调地址」「再接一家渠道只改配置」「换密钥不能停服务」。 别用的时候：某一家流程步骤不一样：按种类写实现，见 X01。

照着写：[对接很多家，一家一行参数（ClientRegistration）](NEW-counterparty-table.md)

**贴合（2）**

| 实例 | 解决什么 | 写错了谁来拦 |
|---|---|---|
| [客户端登记表（ClientRegistration + ClientRegistrationRepository）](cases/Z20-01.md) `Z20-01` | 每个外部身份提供方的接入参数写成一条登记，过滤器和认证器按 registrationId 取出来照着走协议；加一个提供方只加一条登记。 | build() 只对 authorization_code、client_credentials 两种授权类型查必填项，其他授权类型（jwt-bearer、token-exchange、自定义）不查任何必填项；scope 非法字符都查（建对象时）。InMemory 仓库的可变参数/列表构造器拒绝重复 registrationId，Map 构造器不查；查不到的 id 要到请求来时才报；SupplierClientRegistrationRepository 把建表推迟到第一次使用。 |
| [依赖方登记表 RelyingPartyRegistrationRepository（按 registrationId / 对方实体 ID 查）](cases/Z23-04.md) `Z23-04` | 一个应用要同时对接多个身份提供方，每个请求要查到对应那一份配置。 | 构造时：InMemory 仓库构造函数拒绝空集合和重复的 registrationId，RelyingPartyRegistration 构造函数校验必填项和证书用途。运行时查不到返回 null，由调用方各自处理（跳过、401/400 或报错）。注意接口默认的按实体 ID 查找是拿实体 ID 当 registrationId 查。 |

**部分（1）**

| 实例 | 解决什么 | 和标准写法差在哪 |
|---|---|---|
| [常用 OAuth2 提供方预置与三层覆盖（CommonOAuth2Provider + client-registrations）](cases/Z07-13.md) `Z07-13` | 常见提供方的端点和缺省参数预置好，使用者只写差异。 | 现有变体没有‘预置缺省行+使用者逐层覆盖’；预置表是封闭枚举，扩展只能靠另一层 XML 表。 |


## 角色上下级：上级自动带下级权限

「经理能做员工能做的一切」「总监包含经理」「不同角色看到不同菜单，高级别看得更全」。 别用的时候：权限之间没有包含关系，只是地址对权限：只用权限表。两样都要：两页一起用。

照着写：[上级角色自动带上下级权限（RoleHierarchyImpl）](NEW-role-hierarchy.md)

**贴合（1）**

| 实例 | 解决什么 | 写错了谁来拦 |
|---|---|---|
| [角色层级展开 RoleHierarchy](cases/Z02-06.md) `Z02-06` | “管理员自然有普通用户权限”写一次，接了层级的裁决器（按权限/角色判断、ACL 取主体）都认；因子要求清单（AllRequiredFactorsAuthorizationManager）和按用户名追加要求（RequiredAuthoritiesAuthorizationManager）不展开层级。 | 环在构造实例时（fromHierarchy / build）抛异常。静默无效、没人查：不含 > 的行、> 两侧没有空格的行（如 A>B）、写错的角色名；builder 会自动加前缀，再写 ROLE_ 会变成 ROLE_ROLE_。 |


## 要求清单：条件全部满足，缺项一次列全

「大额提现要密码加短信」「短信验证五分钟内有效」「告诉用户还差哪几步」。 别用的时候：满足任意一条就按它处理：用权限表或决策表。

照着写：[一次操作要同时满足几个条件（AllRequiredFactorsAuthorizationManager）](NEW-required-checklist.md)

**贴合（1）**

| 实例 | 解决什么 | 写错了谁来拦 |
|---|---|---|
| [多因子要求清单 AllRequiredFactorsAuthorizationManager + RequiredFactor](cases/Z02-04.md) `Z02-04` | 要求当前身份同时具备若干认证因子，且有的因子有时效；不满足时要说清缺哪个、哪个过期。 | 构造和 build() 时要求清单非空；权限名写错没人查，只会永远 MISSING；有时限但权限对象不是 FactorGrantedAuthority 时一律判过期。 |

