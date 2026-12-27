# 对接很多家，一家一行参数（ClientRegistration）

[← 返回](README.md) · [规格卡](../../../shapes/S52-peer-parameter-table.md) · 实例 [`Z20-01`](cases/Z20-01.md)，部分；[`Z23-04`](cases/Z23-04.md)，贴合；[`Z07-13`](cases/Z07-13.md)，贴合；[`Z16-09`](cases/Z16-09.md)，贴合 · [直接看「照着写」](#照着写)

## 什么时候照它写

对接很多家第三方登录、商户、支付渠道，流程一样，只是地址、编号、密钥不同；加一家只加一行。
业务例子：用户用第三方账号登录；各支付渠道回调付款结果并带签名。
别什么时候用：某一家的步骤和别人不一样（多一步换票、签名算法另一套），把差异做成一种「类型」或一个实现类，见 [X01](../x1/README.md)。

## 框架固定的流程

建行时按授权类型查必填项。只查授权码和客户端凭据两种，其他类型什么必填都不查：

<!-- src: oauth2/oauth2-client/src/main/java/org/springframework/security/oauth2/client/registration/ClientRegistration.java:637-648 -->
```java
public ClientRegistration build() {
	Assert.notNull(this.authorizationGrantType, "authorizationGrantType cannot be null");
	if (AuthorizationGrantType.CLIENT_CREDENTIALS.equals(this.authorizationGrantType)) {
		this.validateClientCredentialsGrantType();
	}
	else if (AuthorizationGrantType.AUTHORIZATION_CODE.equals(this.authorizationGrantType)) {
		this.validateAuthorizationCodeGrantType();
	}
	this.validateAuthorizationGrantTypes();
	this.validateScopes();
	return this.create();
}
```

装表时拒绝重复编号（直接传 Map 的构造器不查）：

<!-- src: oauth2/oauth2-client/src/main/java/org/springframework/security/oauth2/client/registration/InMemoryClientRegistrationRepository.java:69-77 -->
```java
private static Map<String, ClientRegistration> toUnmodifiableConcurrentMap(List<ClientRegistration> registrations) {
	ConcurrentHashMap<String, ClientRegistration> result = new ConcurrentHashMap<>();
	for (ClientRegistration registration : registrations) {
		Assert.state(!result.containsKey(registration.getRegistrationId()),
				() -> String.format("Duplicate key %s", registration.getRegistrationId()));
		result.put(registration.getRegistrationId(), registration);
	}
	return Collections.unmodifiableMap(result);
}
```

流程代码只按编号取行；编号查不到直接抛异常，不找「默认的那家」：

<!-- src: oauth2/oauth2-client/src/main/java/org/springframework/security/oauth2/client/web/DefaultOAuth2AuthorizationRequestResolver.java:163-171 -->
```java
private @Nullable OAuth2AuthorizationRequest resolve(HttpServletRequest request, String registrationId,
		String redirectUriAction) {
	if (registrationId == null) {
		return null;
	}
	ClientRegistration clientRegistration = this.clientRegistrationRepository.findByRegistrationId(registrationId);
	if (clientRegistration == null) {
		throw new InvalidClientRegistrationIdException("Invalid Client Registration with Id: " + registrationId);
	}
```

SAML 那张表（`Z23-04`）是同一个结构；另外支持按对方的实体编号查，查到不止一条时返回空，不猜。

## 实现者写什么

每家建一条登记。常见的几家有预置底稿，端点、范围写死，客户号和密钥自己填：

<!-- src: config/src/main/java/org/springframework/security/config/oauth2/client/CommonOAuth2Provider.java:57-72 -->
```java
GITHUB {

	@Override
	public Builder getBuilder(String registrationId) {
		ClientRegistration.Builder builder = getBuilder(registrationId,
				ClientAuthenticationMethod.CLIENT_SECRET_BASIC, DEFAULT_REDIRECT_URL);
		builder.scope("read:user");
		builder.authorizationUri("https://github.com/login/oauth/authorize");
		builder.tokenUri("https://github.com/login/oauth/access_token");
		builder.userInfoUri("https://api.github.com/user");
		builder.userNameAttributeName("id");
		builder.clientName("GitHub");
		return builder;
	}

},
```

自己写了的值盖掉底稿，空串不算：

<!-- src: config/src/main/java/org/springframework/security/config/oauth2/client/ClientRegistrationsBeanDefinitionParser.java:125-134 -->
```java
getOptionalIfNotEmpty(parserContext, clientRegistrationElt.getAttribute(ATT_CLIENT_ID))
	.ifPresent(builder::clientId);
getOptionalIfNotEmpty(parserContext, clientRegistrationElt.getAttribute(ATT_CLIENT_SECRET))
	.ifPresent(builder::clientSecret);
getOptionalIfNotEmpty(parserContext, clientRegistrationElt.getAttribute(ATT_CLIENT_AUTHENTICATION_METHOD))
	.map(ClientAuthenticationMethod::valueOf)
	.ifPresent(builder::clientAuthenticationMethod);
getOptionalIfNotEmpty(parserContext, clientRegistrationElt.getAttribute(ATT_AUTHORIZATION_GRANT_TYPE))
	.map(AuthorizationGrantType::new)
	.ifPresent(builder::authorizationGrantType);
```

预置是一个枚举，使用者加不了常量，只能另写一层自定义提供方。

## 写错了谁来拦

- 启动时：授权码、客户端凭据缺必填项；编号重复（列表构造器）。
- 静默：其他授权类型缺什么都能建出来；客户端密钥没写变成空串。
- 到请求来时才知道：地址写错、编号写错。用延迟建表的仓库时，连建表错误也推迟到第一次用。
- 一行只有一个客户端密钥字段，换密钥期间新旧并存要自己做。SAML 那张表的签名证书是一个集合，可以放多张。

## 照着写

### 规则

1. 一家一行，流程代码里不出现任何对接方的名字。检查：全文搜不到按名字的分支。
2. 装表时按类型查必填项，多写了认不出的字段也报错。检查：删掉一行的 `tokenUrl` 或把它拼错，启动失败。
3. 编号重复装表失败。检查：复制一行，启动报错。
4. 编号不认识就拒绝，不落到默认那家；对外同一句话，编号只记在日志里。检查：传一个没有的编号得到拒绝。
5. 常见的几家给预置行，只写差异；预置里只放公开参数，客户号和密钥必须自己填。检查：只写类型名、不填客户号，启动失败。
6. 表里只放密钥的引用名，明文从密钥库取，不进日志和异常消息。检查：打印整张表看不到密钥。
7. 换密钥时一行挂新旧两个引用：验签任意一个通过即可，发出去用第一个；比较用 `MessageDigest.isEqual`。检查：只换引用清单，新旧签名都能过。
8. 登录发起时记下发给了哪家，回调用 `remove` 一步认领 state，认领不到、过期、家对不上都拒绝。检查：同一个回调发两次，第二次被拒。

### 骨架

示意，已编译，未运行（Java 21）。

<!-- skel -->
```java
import java.nio.charset.StandardCharsets;
import java.security.*;
import java.time.*;
import java.util.*;
import java.util.concurrent.ConcurrentHashMap;
import javax.crypto.Mac;
import javax.crypto.spec.SecretKeySpec;

interface SecretStore { byte[] get(String ref); }   // 密钥库，取不到就抛

enum Kind {
    OAUTH_LOGIN("authorizeUrl", "clientId", "redirectUri", "scope", "secretRefs", "tokenUrl"),
    SIGNED_CALLBACK("secretRefs");

    final Set<String> fields;
    Kind(String... f) { fields = Set.of(f); }
}
record Partner(String id, Kind kind, Map<String, String> params, List<String> secretRefs) {}

final class PartnerTable {
    private final Map<String, Partner> byId;

    // 规则 5：预置行只有公开参数
    private static final Map<String, Map<String, String>> PRESETS = Map.of("github", Map.of(
            "kind", "OAUTH_LOGIN", "scope", "read:user",
            "authorizeUrl", "https://github.com/login/oauth/authorize",
            "tokenUrl", "https://github.com/login/oauth/access_token"));

    PartnerTable(List<Map<String, String>> configured, SecretStore secrets) {
        Map<String, Partner> m = new HashMap<>();
        for (Map<String, String> own : configured) {
            String id = Objects.requireNonNull(own.get("id"), "缺编号");
            Map<String, String> row = new HashMap<>();
            if (own.containsKey("preset"))
                row.putAll(Objects.requireNonNull(PRESETS.get(own.get("preset")), id + " 的预置不存在"));
            // 规则 5：自己写了的非空值盖掉预置
            own.forEach((k, v) -> { if (v != null && !v.isBlank()) row.put(k, v); });
            row.keySet().removeAll(Set.of("id", "preset"));
            Kind kind = Kind.valueOf(Objects.requireNonNull(row.remove("kind"), id + " 缺类型"));
            // 规则 2：字段不多不少
            if (!row.keySet().equals(kind.fields))
                throw new IllegalStateException(id + " 字段应为 " + kind.fields + "，实际 " + row.keySet());
            row.forEach((k, v) -> {
                if ((k.endsWith("Url") || k.equals("redirectUri")) && !v.startsWith("https://")) throw new IllegalStateException(id + " 要用 https");
            });
            // 规则 6：这里只有引用名；启动时确认每个都取得到
            List<String> refs = List.of(row.remove("secretRefs").split(","));
            if (refs.isEmpty() || refs.stream().anyMatch(String::isBlank))
                throw new IllegalStateException(id + " 密钥引用为空");
            refs.forEach(r -> Objects.requireNonNull(secrets.get(r), id + " 密钥取不到"));
            // 规则 3
            if (m.put(id, new Partner(id, kind, Map.copyOf(row), refs)) != null)
                throw new IllegalStateException("编号重复: " + id);
        }
        byId = Map.copyOf(m);
    }

    // 规则 4：查不到或类型不对就拒绝，没有默认行
    Partner require(String id, Kind kind) {
        Partner p = id == null ? null : byId.get(id);
        if (p == null || p.kind() != kind) throw new Rejected("unknown-partner " + id);
        return p;
    }
}

final class Rejected extends RuntimeException {   // 消息只进日志，对外统一回“请求无效”
    Rejected(String internalReason) { super(internalReason); }
}

final class Wiring {   // 装配：清单来自配置文件或数据库，这里写死两行示意
    static PartnerFlows build(SecretStore secrets) {
        PartnerTable table = new PartnerTable(List.of(
                Map.of("id", "github-main", "preset", "github", "clientId", "shop-client",
                        "redirectUri", "https://shop.example.com/callback/github-main", "secretRefs", "oauth/github"),
                Map.of("id", "pay-a", "kind", "SIGNED_CALLBACK", "secretRefs", "pay-a/new,pay-a/old")), secrets);
        return new PartnerFlows(table, secrets, Clock.systemUTC());
    }
}

record Pending(String partnerId, String sessionId, Instant expiresAt) {}

final class PartnerFlows {   // 调用方：流程里没有任何一家的名字（规则 1）
    private final PartnerTable table;
    private final SecretStore secrets;
    private final Clock clock;
    private final Map<String, Pending> pending = new ConcurrentHashMap<>();
    private final SecureRandom random = new SecureRandom();

    PartnerFlows(PartnerTable table, SecretStore secrets, Clock clock) {
        this.table = table; this.secrets = secrets; this.clock = clock;
    }

    String startLogin(String partnerId, String sessionId) {
        Objects.requireNonNull(sessionId, "没有会话");
        Partner p = table.require(partnerId, Kind.OAUTH_LOGIN);
        byte[] b = new byte[32];
        random.nextBytes(b);
        String state = Base64.getUrlEncoder().withoutPadding().encodeToString(b);
        pending.put(state, new Pending(p.id(), sessionId, clock.instant().plusSeconds(600)));
        return p.params().get("authorizeUrl") + "?response_type=code&client_id=" + enc(p.params().get("clientId"))
                + "&redirect_uri=" + enc(p.params().get("redirectUri")) + "&scope=" + enc(p.params().get("scope"))
                + "&state=" + state;
    }

    Partner claimCallback(String pathPartnerId, String sessionId, String state) {
        // 规则 8：remove 一步认领
        Pending p = state == null ? null : pending.remove(state);
        if (p == null || !clock.instant().isBefore(p.expiresAt()) || !p.partnerId().equals(pathPartnerId)
                || !p.sessionId().equals(sessionId)) throw new Rejected("bad-state " + pathPartnerId);
        return table.require(pathPartnerId, Kind.OAUTH_LOGIN);   // 随后用这一行的 tokenUrl 换令牌
    }

    void verifyNotify(String partnerId, byte[] body, byte[] signature) {
        Partner p = table.require(partnerId, Kind.SIGNED_CALLBACK);
        boolean ok = false;
        // 规则 7：新旧密钥都试完
        for (String ref : p.secretRefs()) ok |= MessageDigest.isEqual(sign(secrets.get(ref), body), signature);
        if (!ok) throw new Rejected("bad-signature " + p.id());
    }

    byte[] signOutgoing(String partnerId, byte[] body) {
        Partner p = table.require(partnerId, Kind.SIGNED_CALLBACK);
        return sign(secrets.get(p.secretRefs().getFirst()), body);   // 规则 7：发出去用第一个
    }

    private static String enc(String s) { return java.net.URLEncoder.encode(s, StandardCharsets.UTF_8); }

    private static byte[] sign(byte[] key, byte[] body) {
        try {
            Mac mac = Mac.getInstance("HmacSHA256");
            mac.init(new SecretKeySpec(key, "HmacSHA256"));
            return mac.doFinal(body);
        } catch (GeneralSecurityException e) {
            throw new IllegalStateException("签名不可用");
        }
    }
}
```

### 边界情况

- 空输入或 null：编号、state 为 null 都拒绝；`signature` 为 null 时比较结果为假。
- 重复或重入：回调重放被 state 认领挡掉；付款通知重放这里只验签，业务要按订单号做幂等（骨架没有处理）。
- 并发：表建好只读；两个回调抢同一个 state，只有一个 `remove` 成功。
- 失败或超时后结果不明：换令牌超时不能重用同一个授权码，让用户重新发起；骨架没有写换令牌。
- 数量或时间上限：state 10 分钟过期，过期在使用时判；没人回来的 state 要另外清扫，发起次数要限流（骨架没有处理）。
- 长时间运行：换密钥先把新引用加进清单，对方切换完再去掉旧的；运行中加对接方要整表换，骨架没有处理。
- 多实例部署时 `pending` 要放共享存储，删除并返回必须仍是一步。

### 和规格卡不一样的地方

- 框架的预置是枚举，使用者加不了常量。规格卡把预置行列为业务要填的扩展点，装表时当底稿（第 2 节），覆盖走固定入口（R8），没规定预置写在哪。照本页：写在自己代码或配置里，常见的家数多了自己能补。
- 框架对部分授权类型不查必填项。规格卡要求整行校验通过才启用（R5、硬规则 4）。听规格卡：照本页规则 2，每一种类型都列出必填项。
- 规格卡要求装表错误一次列全（硬规则 4），运行中换表整张查过才换、不过就留旧表（R12）。骨架遇到第一个错就抛，换表也没写。听规格卡。
- 登录回调时，骨架按编号重新取行，`Pending` 没记行的版本。回调会落到别的实例或隔着重启时，规格卡要求单据记行的版本号、用旧版本的行办完；做不到就在行变了或删了时拒绝，不能按编号重新取行接着办（第 2 节「落地时要定的事」、R13）。听规格卡。
