# 带令牌的请求怎么验（NimbusJwtDecoder）

[← 返回](README.md) · [规格卡](../../../shapes/examples/P01-myluncher.md) · 实例 [`Z22-01`](cases/Z22-01.md)，部分 · [`Z22-09`](cases/Z22-09.md)，部分

## 什么时候照它写

接口调用方带一个签名令牌来，服务端要验完才认人：订单接口、开放 API、服务之间的调用、回调通知。
业务例子：订单服务只认网关签发的访问令牌。
别用：人用账号口令登录换会话，改看[一次登录的固定步骤](P01-login-flow.md)。

## 框架固定的流程

过滤器先取令牌。取不到就放过去，取的时候就发现写坏了（格式错、多处带令牌）当场拒绝。

<!-- src: oauth2/oauth2-resource-server/src/main/java/org/springframework/security/oauth2/server/resource/web/authentication/BearerTokenAuthenticationFilter.java:164-178 -->
```java
Authentication authenticationRequest;
try {
	authenticationRequest = this.authenticationConverter.convert(request);
}
catch (OAuth2AuthenticationException invalid) {
	this.logger.trace("Sending to authentication entry point since failed to resolve bearer token", invalid);
	this.authenticationEntryPoint.commence(request, response, invalid);
	return;
}

if (authenticationRequest == null) {
	this.logger.trace("Did not process request since did not find bearer token");
	filterChain.doFilter(request, response);
	return;
}
```

「放过去」的意思是匿名继续，**拒不拒由后面的授权规则定**。后面没有规则拦匿名，就等于没验。

验令牌本身是另一条固定流程：解析，无签名直接拒，验签并整理字段，再跑校验器。

<!-- src: oauth2/oauth2-jose/src/main/java/org/springframework/security/oauth2/jwt/NimbusJwtDecoder.java:139-147 -->
```java
public Jwt decode(String token) throws JwtException {
	JWT jwt = parse(token);
	if (jwt instanceof PlainJWT) {
		this.logger.trace("Failed to decode unsigned token");
		throw new BadJwtException("Unsupported algorithm of " + jwt.getHeader().getAlgorithm());
	}
	Jwt createdJwt = createJwt(token, jwt);
	return validateJwt(createdJwt);
}
```

失败分两类抛出：取公钥等故障抛 `JwtException`，令牌自身的问题抛它的子类 `BadJwtException`。

<!-- src: oauth2/oauth2-jose/src/main/java/org/springframework/security/oauth2/jwt/NimbusJwtDecoder.java:175-192 -->
```java
catch (RemoteKeySourceException ex) {
	this.logger.trace("Failed to retrieve JWK set", ex);
	if (ex.getCause() instanceof ParseException) {
		throw new JwtException(String.format(DECODING_ERROR_MESSAGE_TEMPLATE, "Malformed Jwk set"), ex);
	}
	throw new JwtException(String.format(DECODING_ERROR_MESSAGE_TEMPLATE, ex.getMessage()), ex);
}
catch (JOSEException ex) {
	this.logger.trace("Failed to process JWT", ex);
	throw new JwtException(String.format(DECODING_ERROR_MESSAGE_TEMPLATE, ex.getMessage()), ex);
}
catch (Exception ex) {
	this.logger.trace("Failed to process JWT", ex);
	if (ex.getCause() instanceof ParseException) {
		throw new BadJwtException(String.format(DECODING_ERROR_MESSAGE_TEMPLATE, "Malformed payload"), ex);
	}
	throw new BadJwtException(String.format(DECODING_ERROR_MESSAGE_TEMPLATE, ex.getMessage()), ex);
}
```

认证一侧按这两类翻译：

<!-- src: oauth2/oauth2-resource-server/src/main/java/org/springframework/security/oauth2/server/resource/authentication/JwtAuthenticationProvider.java:98-111 -->
```java
private Jwt getJwt(BearerTokenAuthenticationToken bearer) {
	try {
		return this.jwtDecoder.decode(bearer.getToken());
	}
	catch (BadJwtException failed) {
		this.logger.debug("Failed to authenticate since the JWT was invalid");
		throw new InvalidBearerTokenException((failed.getMessage() != null) ? failed.getMessage() : "Invalid token",
				failed);
	}
	catch (JwtException failed) {
		throw new AuthenticationServiceException(
				(failed.getMessage() != null) ? failed.getMessage() : "Invalid token", failed);
	}
}
```

默认的失败处理对 `AuthenticationServiceException` 原样抛出（变成服务端错误），其余才回认证失败：

<!-- src: web/src/main/java/org/springframework/security/web/authentication/AuthenticationEntryPointFailureHandler.java:48-59 -->
```java
public void onAuthenticationFailure(HttpServletRequest request, HttpServletResponse response,
		AuthenticationException exception) throws IOException, ServletException {
	if (!this.rethrowAuthenticationServiceException) {
		this.authenticationEntryPoint.commence(request, response, exception);
		return;
	}
	if (!AuthenticationServiceException.class.isAssignableFrom(exception.getClass())) {
		this.authenticationEntryPoint.commence(request, response, exception);
		return;
	}
	throw exception;
}
```

有效期在校验器里判，时间取自可注入的时钟：

<!-- src: oauth2/oauth2-jose/src/main/java/org/springframework/security/oauth2/jwt/JwtTimestampValidator.java:97-107 -->
```java
public OAuth2TokenValidatorResult validate(Jwt jwt) {
	Assert.notNull(jwt, "jwt cannot be null");
	Instant expiry = jwt.getExpiresAt();
	if (!this.allowEmptyExpiryClaim && ObjectUtils.isEmpty(expiry)) {
		return createOAuth2Error("exp is required");
	}
	if (expiry != null) {
		if (Instant.now(this.clock).minus(this.clockSkew).isAfter(expiry)) {
			return createOAuth2Error(String.format("Jwt expired at %s", jwt.getExpiresAt()));
		}
	}
```

## 实现者写什么

每一步交给一个可换的对象：从请求取令牌（转换器）、验签（密钥来源和算法在构建时定）、字段整理（claim 转换器）、校验（`jwtValidator`）、换成内部身份（认证转换器）。过滤器最后把结果放进当前请求的安全上下文。

框架的坑，都是文档里写明的默认值：

- 令牌缺 `exp` 默认放过（`allowEmptyExpiryClaim` 缺省为 true）。
- 只给公钥地址（`withJwkSetUri`）造的解码器，默认校验不含签发者；按签发者地址造的（`JwtDecoders`、`withIssuerLocation`）才带。受众（`aud`）要自己加校验器。
- 到期和生效时间默认留 60 秒时钟余量。
- `setJwtValidator` 是整个替换，换上去的清单漏了到期检查没人发现。

## 写错了谁来拦

`decode` 任何一步不过就抛异常。过滤器在认证失败时先清上下文再交失败处理器。校验清单里缺了哪一项，装配时不检查。

## 照着写

### 规则

1. 没带令牌按匿名继续，但业务入口缺省拒绝匿名。检查：不带令牌访问订单接口得到 401。
2. 带了令牌而任何一步不过，当场拒绝，不降级为匿名；带了两份令牌也拒绝。检查：过期令牌访问公开接口同样得到 401。
3. 算法和密钥由服务端定，不照令牌里的说法选；签名用 `MessageDigest.isEqual` 比。检查：改令牌头里的算法名不影响验法。
4. 必须查到期时间（缺了也拒）、签发者、受众，时间用注入的 `Clock`。检查：缺任一字段的令牌被拒。
5. 取不到密钥等系统故障回 503，不回 401。检查：停掉密钥来源，看到的是 503。
6. 对外只回 `invalid_token`，内部记原因；令牌原文不进日志和异常。检查：日志里搜不到令牌。
7. 身份只绑在本次请求上，`finally` 清除。检查：同一线程处理下一个请求读不到上一个人。
8. 令牌主体换不出内部账号（不存在、停用）就拒绝。检查：删掉账号后旧令牌失效。

### 骨架

示意，已编译，未运行（Java 21）。令牌格式简化成 `载荷.签名`，载荷是 `键=值;` 串。真实项目用成熟的 JWT 库解析验签，流程照这个排。

<!-- skel -->
```java
import java.nio.charset.StandardCharsets;
import java.security.*;
import java.time.*;
import java.util.*;
import java.util.function.Function;
import javax.crypto.Mac;
import javax.crypto.spec.SecretKeySpec;

record Principal(String accountId, Set<String> scopes) { }
record Response(int status, String body) { }
final class BadToken extends RuntimeException { BadToken(String why) { super(why); } }
final class KeysUnavailable extends RuntimeException { KeysUnavailable(Throwable c) { super("取不到密钥", c); } }

interface KeySource { byte[] current(); }                              // 取不到就抛 KeysUnavailable
interface Directory { Optional<Principal> activePrincipal(String sub); }
interface SecurityLog { void rejected(String why); }

final class TokenVerifier {
    private final KeySource keys;
    private final String issuer, audience;
    private final Clock clock;
    TokenVerifier(KeySource keys, String issuer, String audience, Clock clock) {
        // 规则 4：三项校验的依据装配时必须给齐
        this.keys = Objects.requireNonNull(keys);
        this.issuer = Objects.requireNonNull(issuer);
        this.audience = Objects.requireNonNull(audience);
        this.clock = Objects.requireNonNull(clock);
    }
    String subjectOf(String token) {
        int dot = token.indexOf('.');
        if (dot <= 0 || token.length() > 4096) throw new BadToken("格式错");
        byte[] payload = decode(token.substring(0, dot));
        byte[] signature = decode(token.substring(dot + 1));
        // 规则 3：算法固定在这里，固定耗时比较
        if (!MessageDigest.isEqual(hmac(payload), signature)) throw new BadToken("签名错");
        Map<String, String> claims = new HashMap<>();
        for (String pair : new String(payload, StandardCharsets.UTF_8).split(";")) {
            String[] kv = pair.split("=", 2);
            if (kv.length != 2 || claims.put(kv[0], kv[1]) != null) throw new BadToken("载荷错");
        }
        // 规则 4：缺字段也拒
        String exp = claims.get("exp");
        if (exp == null) throw new BadToken("缺到期时间");
        long until;
        try { until = Long.parseLong(exp); }
        catch (NumberFormatException e) { throw new BadToken("到期时间错"); }
        if (clock.instant().getEpochSecond() >= until) throw new BadToken("已过期");
        if (!issuer.equals(claims.get("iss"))) throw new BadToken("签发者不对");
        if (!audience.equals(claims.get("aud"))) throw new BadToken("受众不对");
        String sub = claims.get("sub");
        if (sub == null || sub.isEmpty()) throw new BadToken("缺主体");
        return sub;
    }
    private static byte[] decode(String s) {
        try { return Base64.getUrlDecoder().decode(s); }
        catch (IllegalArgumentException e) { throw new BadToken("编码错"); }
    }
    private byte[] hmac(byte[] data) {
        try {
            Mac mac = Mac.getInstance("HmacSHA256");
            mac.init(new SecretKeySpec(keys.current(), "HmacSHA256"));
            return mac.doFinal(data);
        } catch (GeneralSecurityException | IllegalArgumentException e) { throw new KeysUnavailable(e); }
    }
}

final class Current {
    private static final ThreadLocal<Principal> HOLDER = new ThreadLocal<>();
    static Optional<Principal> get() { return Optional.ofNullable(HOLDER.get()); }
    static void set(Principal p) { HOLDER.set(p); }
    static void clear() { HOLDER.remove(); }
}

final class TokenGate {
    private final TokenVerifier verifier;
    private final Directory directory;
    private final SecurityLog log;
    TokenGate(TokenVerifier v, Directory d, SecurityLog l) { verifier = v; directory = d; log = l; }

    Response handle(List<String> authorizationHeaders, Function<Optional<Principal>, Response> next) {
        try {
            List<String> bearer = authorizationHeaders.stream()
                    .filter(h -> h.regionMatches(true, 0, "Bearer", 0, 6)).toList();
            // 规则 1：没带就匿名继续
            if (bearer.isEmpty()) return next.apply(Optional.empty());
            // 规则 2：带了就必须全过
            if (bearer.size() > 1 || !bearer.get(0).startsWith("Bearer ")) throw new BadToken("令牌头不对");
            String sub = verifier.subjectOf(bearer.get(0).substring(7).trim());
            // 规则 8：换不出内部身份就拒绝
            Principal p = directory.activePrincipal(sub).orElseThrow(() -> new BadToken("账号不可用"));
            Current.set(p);
            return next.apply(Current.get());
        } catch (BadToken e) {
            // 规则 6：内部记原因，对外统一
            log.rejected(e.getMessage());
            return new Response(401, "invalid_token");
        } catch (KeysUnavailable e) {
            // 规则 5：系统故障单独报
            log.rejected("密钥不可用: " + e.getCause());
            return new Response(503, "unavailable");
        } finally {
            // 规则 7：出请求必清
            Current.clear();
        }
    }
}

final class OrderApi {
    private final TokenGate gate;
    OrderApi(TokenGate gate) { this.gate = gate; }
    Response listOrders(List<String> authorizationHeaders) {
        return gate.handle(authorizationHeaders, who -> who
                // 规则 1：业务入口缺省拒绝匿名
                .filter(p -> p.scopes().contains("order:read"))
                .map(p -> new Response(200, "orders of " + p.accountId()))
                .orElseGet(() -> new Response(who.isPresent() ? 403 : 401, "denied")));
    }
}
```

### 边界情况

- 空输入或 null：空令牌、缺点号、超长一律 401。
- 令牌放的位置：只认请求头。放在地址参数或表单里的当没带，走匿名。
- 账号库故障：异常原样向上抛（500），不会当作认证通过。
- 重复或重入：同一令牌到期前可重复使用。只许用一次的链接要另做原子作废。
- 并发：`TokenVerifier` 无状态；身份按线程隔离。
- 失败或超时后结果不明：取密钥超时回 503，调用方可重试。超时在 `KeySource` 实现里设。
- 数量或时间上限：令牌长度限 4096；时钟偏差余量按需要自己加，越小越好。
- 长时间运行：长连接要在每条消息上重查到期。吊销在到期前不生效，需要吊销就查撤销表。

### 和规格卡不一样的地方

- 规格卡的步骤是清单里可增减、可按忽略清单跳过的类。这里听本页：验令牌的步骤一个都不能跳，写成固定顺序。
- 规格卡异常记进上下文后抛出。这里照本页按两类翻译成 401 和 503。
