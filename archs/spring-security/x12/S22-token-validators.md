# 一串校验全做完，原因收齐，对外只说无效（OAuth2TokenValidator）

[← 返回](README.md) · [规格卡](../../../shapes/S22-hook-verdict-stack.md) · 实例 [`Z21-01`](cases/Z21-01.md)，贴合；[`Z22-02`](cases/Z22-02.md)，部分；[`Z25-01`](cases/Z25-01.md)，贴合

## 什么时候照它写

一个令牌、回调或签名请求要过好几项检查，排查问题时想一次看到全部原因，但对方只该知道「不行」。
例子：合作方拿访问令牌调退款接口，要查签发者、有效期、受众、是否已吊销。
对方发来的回调通知（验签、验时间、重发只办一次）不照这页，照 [对方的通知](../../own/x8/NEW-callback-inbox.md)。
别什么时候用：结论是放行还是拒绝、且有主次（用 [权限规则合并](S22-allow-deny-vote.md)）；后面的检查很贵或依赖前面通过（用首个拒绝即停）。

## 框架固定的流程

组合器挨个调，把错误收进一个集合，默认不短路：

<!-- src: oauth2/oauth2-core/src/main/java/org/springframework/security/oauth2/core/DelegatingOAuth2TokenValidator.java:59-66 -->
```java
		Collection<OAuth2Error> errors = new ArrayList<>();
		for (OAuth2TokenValidator<T> validator : this.tokenValidators) {
			errors.addAll(validator.validate(token).getErrors());
			if (!errors.isEmpty() && this.failOnError) {
				return OAuth2TokenValidatorResult.failure(errors);
			}
		}
		return OAuth2TokenValidatorResult.failure(errors);
```

错误集合为空就算通过，所以一个校验器都没有时直接通过。循环里没有 `try`，一个校验器抛错，后面的不再问。

解码器只有一个校验器槽位。传自己的进去是**整个换掉**默认那一串，不是追加：

<!-- src: oauth2/oauth2-jose/src/main/java/org/springframework/security/oauth2/jwt/NimbusJwtDecoder.java:118-121 -->
```java
	public void setJwtValidator(OAuth2TokenValidator<Jwt> jwtValidator) {
		Assert.notNull(jwtValidator, "jwtValidator cannot be null");
		this.jwtValidator = jwtValidator;
	}
```

默认那一串里有类型、时间、证书绑定，**没有签发者和受众**：

<!-- src: oauth2/oauth2-jose/src/main/java/org/springframework/security/oauth2/jwt/JwtValidators.java:77-81 -->
```java
	public static OAuth2TokenValidator<Jwt> createDefault() {
		return new DelegatingOAuth2TokenValidator<>(Arrays.asList(JwtTypeValidator.jwt(), new JwtTimestampValidator(),
				new X509CertificateThumbprintValidator(
						X509CertificateThumbprintValidator.DEFAULT_X509_CERTIFICATE_SUPPLIER)));
	}
```

想保留默认项再加自己的，可以用另一个工厂方法，它按类型查缺，缺了补上：

<!-- src: oauth2/oauth2-jose/src/main/java/org/springframework/security/oauth2/jwt/JwtValidators.java:96-110 -->
```java
		X509CertificateThumbprintValidator x509CertificateThumbprintValidator = CollectionUtils
			.findValueOfType(tokenValidators, X509CertificateThumbprintValidator.class);
		if (x509CertificateThumbprintValidator == null) {
			tokenValidators.add(0, new X509CertificateThumbprintValidator(
					X509CertificateThumbprintValidator.DEFAULT_X509_CERTIFICATE_SUPPLIER));
		}
		JwtTimestampValidator jwtTimestampValidator = CollectionUtils.findValueOfType(tokenValidators,
				JwtTimestampValidator.class);
		if (jwtTimestampValidator == null) {
			tokenValidators.add(0, new JwtTimestampValidator());
		}
		JwtTypeValidator typeValidator = CollectionUtils.findValueOfType(tokenValidators, JwtTypeValidator.class);
		if (typeValidator == null) {
			tokenValidators.add(0, JwtTypeValidator.jwt());
		}
```

时间校验缺省放过没带过期时间的令牌。访问令牌专用的构建器（`createAtJwtValidator`）要求过期、受众、签发者等名字都在，但只查名字，不查换上去的校验器做了什么。

响应校验器（SAML）是同一个结构：`withDefaults(额外的)` 追加，用构造函数则整份指定。

## 实现者写什么

实现一个 `validate`，返回成功或带错误码、说明的失败。说明会往外走：资源服务器默认把它放进响应头的 `error_description`（JWT 校验不过时带出的是第一条说明）。

<!-- src: oauth2/oauth2-resource-server/src/main/java/org/springframework/security/oauth2/server/resource/web/BearerTokenAuthenticationEntryPoint.java:75-81 -->
```java
		if (authException instanceof OAuth2AuthenticationException oAuth2AuthenticationException) {
			OAuth2Error error = oAuth2AuthenticationException.getError();
			parameters.put("error", error.getErrorCode());
			if (StringUtils.hasText(error.getDescription())) {
				parameters.put("error_description", error.getDescription());
			}
			if (StringUtils.hasText(error.getUri())) {
```

业务要求对外只说「无效」时，自己写出口，不要透传说明。说明里也不要拼令牌内容。

## 写错了谁来拦

漏了签发者或受众校验，没有任何提示：令牌照样通过。换掉默认校验器后少了时间检查，也没有提示。只有访问令牌构建器会在缺名字时抛错。

## 照着写

### 规则

1. 先验签名，验过的内容才交给校验器。检查：签名错的令牌一个校验器都没被调。
2. 必查项（签发者、过期、受众）用枚举声明，装配时少一项就启动失败。检查：拿掉受众校验，构造抛错。
3. 扩展只能往清单里追加，没有整体替换的方法。检查：类上只有构造入参。
4. 全部跑完，原因连同校验器名进内部日志。检查：过期又受众错的令牌，日志有两条。
5. 校验器抛错或返回 `null`，记一条不合格，其余照问。检查：第一个抛错，结果是拒绝。
6. 没有过期时间就是不合格；时间用注入的 `Clock`，允许的偏差写明。检查：去掉过期字段，被拒。
7. 对外只回「无效」。检查：返回类型里没有原因字段。
8. 令牌原文不进日志和异常消息，日志只记令牌编号。检查：日志语句里没有原文变量。

### 骨架

示意，已编译，未运行（Java 21）。

<!-- skel -->
```java
import java.time.Clock;
import java.time.Duration;
import java.time.Instant;
import java.util.*;

record Claims(String tokenId, String issuer, Set<String> audience, Instant expiresAt, String partnerId) {}

// 规则 2：必查项
enum Must { ISSUER, EXPIRY, AUDIENCE }

interface TokenCheck {
    /** 合格返回空，不合格返回给内部看的原因。 */
    Optional<String> problem(Claims claims);
}

record NamedCheck(String name, Must covers, TokenCheck check) {}

final class TokenChecks {
    private final List<NamedCheck> checks;

    TokenChecks(List<NamedCheck> checks) {
        // 规则 3：只在这里接收清单，之后不可变
        this.checks = List.copyOf(checks);
        Set<Must> missing = EnumSet.allOf(Must.class);
        Set<String> names = new HashSet<>();
        for (NamedCheck c : this.checks) {
            if (!names.add(c.name())) throw new IllegalStateException("校验器重名: " + c.name());
            if (c.covers() != null) missing.remove(c.covers());
        }
        // 规则 2：少一项启动失败
        if (!missing.isEmpty()) throw new IllegalStateException("缺少必查项: " + missing);
    }

    List<String> problems(Claims claims) {
        List<String> all = new ArrayList<>();
        // 规则 4：不短路
        for (NamedCheck c : checks) {
            try {
                // 规则 5：null 当异常
                Objects.requireNonNull(c.check().problem(claims))
                        .ifPresent(p -> all.add(c.name() + ": " + p));
            } catch (RuntimeException ex) {
                // 规则 5：记一条不合格，继续
                all.add(c.name() + ": 校验出错 " + ex.getClass().getSimpleName());
            }
        }
        return all;
    }
}

interface SignatureVerifier {
    /** 签名不对返回空。 */
    Optional<Claims> verify(String rawToken);
}

interface Revocations {
    boolean isRevoked(String tokenId);
}

final class Wiring {
    static TokenChecks partnerToken(Clock clock, Duration skew, String issuer, String audience,
                                    Revocations revocations) {
        return new TokenChecks(List.of(
                new NamedCheck("issuer", Must.ISSUER, c -> issuer.equals(c.issuer())
                        ? Optional.empty() : Optional.of("签发者不对")),
                // 规则 6：缺过期时间即不合格，偏差显式传入
                new NamedCheck("expiry", Must.EXPIRY, c -> c.expiresAt() != null
                        && clock.instant().minus(skew).isBefore(c.expiresAt())
                        ? Optional.empty() : Optional.of("过期或没有过期时间")),
                new NamedCheck("audience", Must.AUDIENCE, c -> c.audience() != null
                        && c.audience().contains(audience)
                        ? Optional.empty() : Optional.of("受众不对")),
                new NamedCheck("revoked", null, c -> revocations.isRevoked(c.tokenId())
                        ? Optional.of("已吊销") : Optional.empty())));
    }
}

sealed interface RefundReply {
    record Accepted(String orderId) implements RefundReply {}
    // 规则 7：不带原因
    record InvalidToken() implements RefundReply {}
}

interface Refunds {
    void request(String partnerId, String orderId);
}

final class RefundEndpoint {
    private final SignatureVerifier verifier;
    private final TokenChecks checks;
    private final Refunds refunds;

    RefundEndpoint(SignatureVerifier verifier, TokenChecks checks, Refunds refunds) {
        this.verifier = verifier;
        this.checks = checks;
        this.refunds = refunds;
    }

    RefundReply handle(String rawToken, String orderId) {
        // 规则 1：先验签
        Optional<Claims> claims = rawToken == null ? Optional.empty() : verifier.verify(rawToken);
        if (claims.isEmpty()) {
            // 规则 8：不打印令牌原文
            System.out.println("令牌签名无效，订单 " + orderId);
            return new RefundReply.InvalidToken();
        }
        List<String> problems = checks.problems(claims.get());
        if (!problems.isEmpty()) {
            // 规则 4、8：全部原因加令牌编号
            System.out.println("令牌 " + claims.get().tokenId() + " 不合格: " + problems);
            return new RefundReply.InvalidToken();
        }
        refunds.request(claims.get().partnerId(), orderId);
        return new RefundReply.Accepted(orderId);
    }
}
```

### 边界情况

- 空输入或 null：没带令牌按无效；清单为空过不了必查项检查。
- 必查项只认登记时打的标签：标了 `AUDIENCE` 但没真查受众，启动发现不了，每个必查项配一个拒绝用例。
- 重复或重入：同一令牌重复调用会通过。退款要按订单号幂等，骨架没有处理；一次性令牌要原子认领。
- 并发：清单不可变。吊销与使用同时发生时，已经通过检查的请求会继续，骨架没有处理。
- 失败或超时：吊销查询超时抛错即按无效；超时时间由实现自己设。
- 数量上限：不涉及：清单在装配时固定。
- 长时间运行：有效期在使用时判，不依赖清扫任务。

### 和规格卡不一样的地方

- 规格卡是首个非通过即停或取最严。这里全部问完再合并，属于取最严，合并办法只写一次，**听规格卡**。
- 规格卡用空栈缺省值兜底。这里用必查项清单，漏挂启动失败，**听本页**：只挂了一部分时缺省值挡不住。
