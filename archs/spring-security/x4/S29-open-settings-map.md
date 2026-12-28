# 设置项开放可增，缺了补从严值（AbstractSettings）

[← 返回](README.md) · [规格卡](../../../shapes/S29-extensible-contract.md) · 实例 [`Z16-10`](cases/Z16-10.md)，部分 · [`Z24-05`](cases/Z24-05.md)，部分 · [直接看「照着写」](#照着写)

## 什么时候照它写

设置项、扩展项会越加越多，要整包存库再读回，老数据缺新项、新数据带老程序不认识的项，都不能坏。
业务例子：开放平台给每个接入方存一份安全设置（令牌有效期、是否要求二次确认、回调白名单），版本升级不改表结构。
什么时候别用：两边只是商量这一次用哪个功能，见 [两边求交定格式](../../spring/x4/S06-media-type-negotiation.md)。字段固定、能加列时直接用有类型的列。

## 框架固定的流程

设置是一张名字到值的开放表。`setting(名, 值)` 只要求名字非空、值非 null（直接改表的 `settings(...)` 不查）。

<!-- src: oauth2/oauth2-authorization-server/src/main/java/org/springframework/security/oauth2/server/authorization/settings/AbstractSettings.java:110-115 -->
```java
public B setting(String name, Object value) {
	Assert.hasText(name, "name cannot be empty");
	Assert.notNull(value, "value cannot be null");
	getSettings().put(name, value);
	return getThis();
}
```

新建时预填缺省值。

<!-- src: oauth2/oauth2-authorization-server/src/main/java/org/springframework/security/oauth2/server/authorization/settings/TokenSettings.java:137-146 -->
```java
public static Builder builder() {
	return new Builder().authorizationCodeTimeToLive(Duration.ofMinutes(5))
		.accessTokenTimeToLive(Duration.ofMinutes(5))
		.accessTokenFormat(OAuth2TokenFormat.SELF_CONTAINED)
		.deviceCodeTimeToLive(Duration.ofMinutes(5))
		.reuseRefreshTokens(true)
		.refreshTokenTimeToLive(Duration.ofMinutes(60))
		.idTokenSignatureAlgorithm(SignatureAlgorithm.RS256)
		.x509CertificateBoundAccessTokens(false);
}
```

从存储装回时走另一条路：整张表原样放进去，不认识的项保留。

<!-- src: oauth2/oauth2-authorization-server/src/main/java/org/springframework/security/oauth2/server/authorization/settings/TokenSettings.java:153-156 -->
```java
public static Builder withSettings(Map<String, Object> settings) {
	Assert.notEmpty(settings, "settings cannot be empty");
	return new Builder().settings((s) -> s.putAll(settings));
}
```

所以后加的项，老数据里没有。要在读库处逐项补，下面是其中一项：

<!-- src: oauth2/oauth2-authorization-server/src/main/java/org/springframework/security/oauth2/server/authorization/client/JdbcRegisteredClientRepository.java:362-367 -->
```java
Map<String, Object> tokenSettingsMap = parseMap(rs.getString("token_settings"));
TokenSettings.Builder tokenSettingsBuilder = TokenSettings.withSettings(tokenSettingsMap);
if (!tokenSettingsMap.containsKey(ConfigurationSettingNames.Token.ACCESS_TOKEN_FORMAT)) {
	tokenSettingsBuilder.accessTokenFormat(OAuth2TokenFormat.SELF_CONTAINED);
}
builder.tokenSettings(tokenSettingsBuilder.build());
```

浏览器扩展项是同一类：返回里只解析认识的，其余整段跳过，请求不失败。

<!-- src: webauthn/src/main/java/org/springframework/security/web/webauthn/jackson/AuthenticationExtensionsClientOutputsDeserializer.java:56-73 -->
```java
List<AuthenticationExtensionsClientOutput<?>> outputs = new ArrayList<>();
for (String key = parser.nextName(); key != null; key = parser.nextName()) {
	JsonToken next = parser.nextToken();
	if (next == JsonToken.START_OBJECT && CredentialPropertiesOutput.EXTENSION_ID.equals(key)) {
		CredentialPropertiesOutput output = parser.readValueAs(CredentialPropertiesOutput.class);
		outputs.add(output);
	}
	else {
		if (logger.isDebugEnabled()) {
			logger.debug("Skipping unknown extension with id " + key);
		}
		if (next.isStructStart()) {
			parser.skipChildren();
		}
	}
}

return new ImmutableAuthenticationExtensionsClientOutputs(outputs);
```

## 实现者写什么

加任意项用 `setting(名, 值)`。加一个框架认识的项，要加名字常量、读取方法、缺省值，并想清楚老数据缺它时怎么办。

## 写错了谁来拦

表里没有版本号，也不限项数和长度。取值方法对缺项处理不一：有的当场断言失败，布尔项按 false 读、不报错，类型不对的布尔值也一样。其他项类型错，到用的地方才抛异常。所以缺了按哪边算要自己在读库处定。名字拼错，写进去一个没人读的项，没有提示。「新建时的缺省」和「读老数据时的缺省」是两处代码，加项时容易只改一处。

## 照着写

### 规则

1. 缺省值只在一处声明，新建和读库走同一个解析函数。检查：读一张空表得到的值等于新建的值。
2. 缺了安全项，补最严的那个值。检查：老记录缺「二次确认」，读出来是要求。
3. 值的类型或范围不对，整条拒绝，不退回缺省。检查：有效期写成字符串，该接入方不可用。
4. 不认识的普通项原样保留并写回。检查：读出再存，未知项还在。
5. 不认识的「必须理解」项（名字带 `crit.` 前缀）整条拒绝。检查：存一个 `crit.x`，老程序拒绝服务该接入方。
6. 带版本号，比自己新的大版本拒绝。检查：`version` 写 2，拒绝。
7. 写入认识的项走有类型的方法，项数和长度有上限。检查：超过上限写入失败。

### 骨架

示意，已编译，未运行（Java 21）。

<!-- skel -->
```java
import java.time.Duration;
import java.util.*;

record ClientPolicy(Duration tokenTtl, boolean requireConfirm, Map<String, Object> unknown) {
    static final String VERSION = "version";
    static final String TTL = "tokenTtlSeconds";
    static final String CONFIRM = "requireConfirm";
    static final int CURRENT = 1, MAX_ITEMS = 32, MAX_TEXT = 512;

    ClientPolicy {
        // 规则 3：范围不对不让建
        if (tokenTtl.toSeconds() < 1 || tokenTtl.toSeconds() > 3600)
            throw new IllegalArgumentException("有效期超出范围");
        unknown = Map.copyOf(unknown);
    }

    // 规则 1：新建和读库都走这里；规则 2：缺省取最严
    static ClientPolicy parse(Map<String, Object> stored) {
        Map<String, Object> rest = new HashMap<>(Objects.requireNonNull(stored, "settings"));
        for (var e : rest.entrySet()) {
            if (e.getValue() == null) throw new IllegalArgumentException("值为空: " + e.getKey()); // 规则 3
            if (e.getValue() instanceof String s && s.length() > MAX_TEXT)              // 规则 7
                throw new IllegalArgumentException("设置项太长: " + e.getKey());
        }
        int version = take(rest, VERSION, Integer.class, 1);           // 没写版本的是第 1 版
        if (version < 1 || version > CURRENT) throw new IllegalArgumentException("版本不认: " + version); // 规则 6
        int ttl = take(rest, TTL, Integer.class, 300);                 // 规则 2：短
        boolean confirm = take(rest, CONFIRM, Boolean.class, true);    // 规则 2：要求确认
        if (rest.size() > MAX_ITEMS) throw new IllegalArgumentException("设置项太多");   // 规则 7：只数扩展项
        for (String name : rest.keySet())
            if (name.startsWith("crit."))                              // 规则 5
                throw new IllegalArgumentException("不认识的必须项: " + name);
        return new ClientPolicy(Duration.ofSeconds(ttl), confirm, rest); // 规则 4：剩下的留着
    }

    private static <T> T take(Map<String, Object> map, String name, Class<T> type, T dflt) {
        if (!map.containsKey(name)) return dflt;
        Object v = map.remove(name);
        if (!type.isInstance(v))                                       // 规则 3：不退回缺省
            throw new IllegalArgumentException("类型不对: " + name);
        return type.cast(v);
    }

    Map<String, Object> toStored() {
        Map<String, Object> out = new HashMap<>(unknown);              // 规则 4：写回
        out.put(VERSION, CURRENT);
        out.put(TTL, (int) tokenTtl.toSeconds());
        out.put(CONFIRM, requireConfirm);
        return out;
    }

    ClientPolicy withTtl(Duration ttl) { return new ClientPolicy(ttl, requireConfirm, unknown); } // 规则 7
}

interface PolicyStore {
    Optional<Map<String, Object>> load(String clientId);
    boolean replace(String clientId, Map<String, Object> expected, Map<String, Object> next);
}

final class TokenIssuer {                                  // 调用方；store 由装配处传入
    private final PolicyStore store;
    TokenIssuer(PolicyStore store) { this.store = Objects.requireNonNull(store); }

    Optional<Duration> ttlFor(String clientId, boolean userConfirmed) {
        try {
            ClientPolicy policy = store.load(clientId).map(ClientPolicy::parse).orElse(null);
            if (policy == null || (policy.requireConfirm() && !userConfirmed)) return Optional.empty();
            return Optional.of(policy.tokenTtl());
        } catch (IllegalArgumentException e) {             // 规则 3、5、6：读不懂就不发
            System.err.println("接入方设置读不了 " + clientId + ": " + e.getMessage());
            return Optional.empty();
        }
    }

    boolean changeTtl(String clientId, Duration ttl) {
        Map<String, Object> old = store.load(clientId).orElse(null);
        if (old == null) return false;
        return store.replace(clientId, old, ClientPolicy.parse(old).withTtl(ttl).toStored());
    }
}
```

### 边界情况

- 空输入：空表得到全缺省；表里值为 null 按类型不对拒绝。查不到接入方不发令牌。
- 重复修改与并发：`replace` 带旧值比较，输的一方返回 false 重来。
- 失败或超时：存储抛错向上抛，不发令牌。
- 上限：扩展项 32 个（认识的项不算，写回不会超限）、字符串 512 字符；嵌套结构的大小骨架没有处理。
- 长时间运行与回滚：老程序读到新版本拒绝，灰度时先发能读新版的程序，再写新版数据。

### 和规格卡不一样的地方

- 规格卡要求用长度或版本判断对方给了哪些字段。框架只靠键名。**听规格卡**：骨架加了版本号。
- 规格卡允许忽略不认识的项。安全设置里有的项忽略了就少一道检查。**这里照本页**：`crit.` 前缀的必须认识。
- 规格卡要求大小上限给以后的版本留足余量，发布后只许调大（R16）。这里限的是扩展项个数和单个字符串长度，加扩展项又不升版本号，新程序调大上限后写的记录，老程序会拒绝。**听规格卡**：第一版就按以后的用量定宽，不许调小；要调大，先让所有读的一方升级，再写超过旧上限的数据。
