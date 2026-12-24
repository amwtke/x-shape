# 各种登录凭据先翻成一种对象（AuthenticationConverter）

[← 返回](README.md) · [规格卡](../../../shapes/S07-neutral-ir.md) · 实例 [`Z12-13`](cases/Z12-13.md)，贴合 · [直接看「照着写」](#照着写)

## 什么时候照它写

登录凭据从好几条路进来：账号密码表单、请求头里的密钥、扫码票据、第三方登录回调。后面的认证只想认一种内部对象。
业务例子：商户后台支持密码登录、接口密钥、扫码确认、第三方回调，四个入口共用同一套「验证、发会话、记审计」。
什么时候别用：只有一种登录方式且不打算加。外部记录（目录条目、对方元数据）翻成领域对象，改用[给每家包一层适配器](../../spring/x4/S07-provider-adapter.md)。

## 框架固定的流程

每种来源一个转换器，只做翻译。没带这种凭据返回 `null`；带了但格式坏，当场抛异常。下面是请求头 Basic 的那个。

<!-- src: web/src/main/java/org/springframework/security/web/authentication/www/BasicAuthenticationConverter.java:80-101 -->
```java
String header = request.getHeader(HttpHeaders.AUTHORIZATION);
if (header == null) {
	return null;
}
header = header.trim();
if (!StringUtils.startsWithIgnoreCase(header, AUTHENTICATION_SCHEME_BASIC)) {
	return null;
}
if (header.equalsIgnoreCase(AUTHENTICATION_SCHEME_BASIC)) {
	throw new BadCredentialsException("Empty basic authentication token");
}
byte[] base64Token = header.substring(6).getBytes(StandardCharsets.UTF_8);
byte[] decoded = decode(base64Token);
String token = new String(decoded, getCredentialsCharset(request));
int delim = token.indexOf(":");
if (delim == -1) {
	throw new BadCredentialsException("Invalid basic authentication token");
}
UsernamePasswordAuthenticationToken result = UsernamePasswordAuthenticationToken
	.unauthenticated(token.substring(0, delim), token.substring(delim + 1));
result.setDetails(this.authenticationDetailsSource.buildDetails(request));
return result;
```

翻出来的是「未验证」状态的对象。它不能用 `setAuthenticated(true)` 就地改成已验证。但带权限的构造函数和 `authenticated(...)` 是公开的，「只由认证提供者造已验证对象」靠约定。

<!-- src: core/src/main/java/org/springframework/security/authentication/UsernamePasswordAuthenticationToken.java:120-125 -->
```java
@Override
public void setAuthenticated(boolean isAuthenticated) throws IllegalArgumentException {
	Assert.isTrue(!isAuthenticated,
			"Cannot set this token to trusted - use constructor which takes a GrantedAuthority list instead");
	super.setAuthenticated(false);
}
```

`null` 的意思是「不归我管」，过滤器放过去给后面的检查看。

<!-- src: web/src/main/java/org/springframework/security/web/authentication/www/BasicAuthenticationFilter.java:194-200 -->
```java
Authentication authRequest = this.authenticationConverter.convert(request);
if (authRequest == null) {
	this.logger.trace("Did not process authentication request since failed to find "
			+ "username and password in Basic Authorization header");
	chain.doFilter(request, response);
	return;
}
```

几个转换器串起来时，取第一个非空的结果，后面的不再看。前面的抛异常，整串就停了。

<!-- src: web/src/main/java/org/springframework/security/web/authentication/DelegatingAuthenticationConverter.java:49-58 -->
```java
@Override
public @Nullable Authentication convert(HttpServletRequest request) {
	for (AuthenticationConverter delegate : this.delegates) {
		Authentication authentication = delegate.convert(request);
		if (authentication != null) {
			return authentication;
		}
	}
	return null;
}
```

同一种凭据可能从几个位置来（请求头、查询参数、表单体；后两个位置默认关着）时，框架的令牌解析器发现不止一个就拒绝，不挑一个用。请求头重复两次则只读第一个：

<!-- src: oauth2/oauth2-resource-server/src/main/java/org/springframework/security/oauth2/server/resource/web/DefaultBearerTokenResolver.java:70-80 -->
```java
String accessToken = null;
for (String token : accessTokens) {
	if (accessToken == null) {
		accessToken = token;
	}
	else if (token != null) {
		BearerTokenError error = BearerTokenErrors
			.invalidRequest("Found multiple bearer tokens in the request");
		throw new OAuth2AuthenticationException(error);
	}
}
```

认证管理器按对象类型找提供者。没有一个认这种类型，结果是失败，不是放行。

<!-- src: core/src/main/java/org/springframework/security/authentication/ProviderManager.java:246-250 -->
```java
// Parent was null, or didn't authenticate (or throw an exception).
if (lastException == null) {
	lastException = new ProviderNotFoundException(this.messages.getMessage("ProviderManager.providerNotFound",
			new Object[] { toTest.getName() }, "No AuthenticationProvider found for {0}"));
}
```

## 实现者写什么

实现 `AuthenticationConverter.convert(request)`：返回未验证的对象、`null`，或抛认证异常。再为这种对象写一个 `AuthenticationProvider`。查库、比对、过期判断全在提供者里。

## 写错了谁来拦

- 翻出来的类型没人认：运行时认证失败。
- `null` 放过去以后能不能进，全看后面的授权规则。那条路径没要求登录，匿名请求就进去了。
- 别的过滤器里同样返回 `null`，处置不一样：`AbstractAuthenticationProcessingFilter` 默认到此为止不续链，令牌端点过滤器直接报错。换过滤器要重新确认。
- 转换器排序决定同时带两种凭据时用哪个，没有提示。

## 照着写

### 规则

1. 转换器只解析格式，不查库、不比对、不发会话。检查：转换器构造参数里没有仓库或服务。
2. 没带这种凭据返回空；带了但格式坏（含同名传两次、超长）抛异常，整个请求拒绝，不再试下一种。检查：传坏的密钥头加一个好表单，仍然拒绝。
3. 一个请求同时带两种凭据就拒绝。检查：同时带密钥头和表单密码，拒绝。
4. 翻出来的对象和「已登录身份」是两个类型，只有认证器能造后者。检查：业务方法的参数类型是后者。
5. 内部凭据类型是封闭的，认证器的分支不写 `default`。检查：加一种凭据，编译不过。只适用于凭据种类固定的场合；需求要「加登录方式只加一个类、不改调用方」时听 [完整登录](../../own/x5/P01-login-system.md)：接口不封闭，没人认领就拒绝，启动时查清单。
6. 秘密值不进日志、异常消息和 `toString`；落库只存哈希，用 `MessageDigest.isEqual` 比。检查：打印任一凭据对象看不到秘密。
7. 一次性的票据和回调状态用 `remove` 的返回值认领，过期在使用时按注入的 `Clock` 判。检查：同一票据并发用两次只成功一次。
8. 对外只有一种失败说法，内部记原因；没带任何凭据按匿名处理，受保护的接口拒绝匿名。检查：账号不存在和密码错的响应一样。

### 骨架

示意，已编译，未运行（Java 21）。

<!-- skel -->
```java
import java.nio.charset.StandardCharsets;
import java.security.*;
import java.time.*;
import java.util.*;
import java.util.concurrent.ConcurrentHashMap;

// 同名的值全部保留；请求头名由接入层统一转小写
record Request(Map<String, List<String>> headers, Map<String, List<String>> form, String browserSessionId) {}
// 规则 4、5：封闭的「未验证凭据」，只说对方声称了什么
sealed interface Credential {}
record Password(String account, String secret) implements Credential {  // 规则 6
    @Override public String toString() { return "Password[" + account + "]"; } }
record ApiKey(String secret) implements Credential {  // 规则 6
    @Override public String toString() { return "ApiKey[***]"; } }
record QrTicket(String ticket, String browser) implements Credential {  // 规则 6
    @Override public String toString() { return "QrTicket[***]"; } }
record OAuthCallback(String code, String state, String browser) implements Credential {  // 规则 6
    @Override public String toString() { return "OAuthCallback[***]"; } }
final class BadCredential extends RuntimeException {
    BadCredential(String internalReason) { super(internalReason); }  // 规则 6：原因里不带秘密
}
// 规则 1：只解析，不依赖任何仓库
interface Converter { Optional<Credential> convert(Request r); }
final class Converters {
    private static String one(Map<String, List<String>> from, String name, int max) {
        List<String> v = from.get(name);
        if (v == null) return null;                                 // 规则 2：没带
        if (v.size() != 1 || v.get(0).isEmpty() || v.get(0).length() > max)
            throw new BadCredential(name + " 重复、为空或超长");     // 规则 2
        return v.get(0);
    }
    static Optional<Credential> apiKey(Request r) {
        String h = one(r.headers(), "x-api-key", 128);
        if (h == null) return Optional.empty();                     // 规则 2：没带
        if (!h.matches("[A-Za-z0-9_-]{20,128}")) throw new BadCredential("密钥格式坏"); // 规则 2
        return Optional.of(new ApiKey(h));
    }
    static Optional<Credential> password(Request r) {
        String a = one(r.form(), "account", 64), p = one(r.form(), "password", 256);
        if (a == null && p == null) return Optional.empty();
        if (a == null || a.isBlank() || p == null)
            throw new BadCredential("表单不完整");                  // 规则 2
        return Optional.of(new Password(a, p));
    }
    static Optional<Credential> qr(Request r) {
        String t = one(r.form(), "qrTicket", 128);
        if (t == null) return Optional.empty();
        return Optional.of(new QrTicket(t, r.browserSessionId()));
    }
    static Optional<Credential> oauth(Request r) {
        String c = one(r.form(), "code", 512), s = one(r.form(), "state", 128);
        if (c == null && s == null) return Optional.empty();
        if (c == null || s == null) throw new BadCredential("回调缺参数");
        return Optional.of(new OAuthCallback(c, s, r.browserSessionId()));
    }
    static Optional<Credential> only(List<Converter> all, Request r) {
        Credential found = null;
        for (Converter c : all) {                        // 每个都问，不是取第一个就停
            Optional<Credential> one = c.convert(r);
            if (one.isEmpty()) continue;
            if (found != null) throw new BadCredential("同时带了两种凭据");  // 规则 3
            found = one.get();
        }
        return Optional.ofNullable(found);
    }
}
record Pending(String userId, String browser, Instant expires) {}
interface OAuthProvider { Optional<String> exchange(String code); }
final class Authenticator {
    static final class Principal {                       // 规则 4：已验证身份，外面造不出来
        final String userId, via;
        private Principal(String userId, String via) { this.userId = userId; this.via = via; }
    }
    final Map<String, byte[]> passwordHash = new ConcurrentHashMap<>();
    final Map<String, String> keyOwner = new ConcurrentHashMap<>();       // 键是密钥哈希
    final Map<String, Pending> qrConfirmed = new ConcurrentHashMap<>();
    final Map<String, Pending> oauthStates = new ConcurrentHashMap<>();
    private final Clock clock;
    private final OAuthProvider provider;
    Authenticator(Clock clock, OAuthProvider provider) { this.clock = clock; this.provider = provider; }
    static byte[] sha256(String s) {                     // 演示用；密码要换 bcrypt 或 argon2
        try { return MessageDigest.getInstance("SHA-256").digest(s.getBytes(StandardCharsets.UTF_8)); }
        catch (NoSuchAlgorithmException e) { throw new IllegalStateException(e); }
    }
    Principal verify(Credential c) {
        return switch (c) {                              // 规则 5：没有 default
            case Password p -> {
                byte[] stored = passwordHash.get(p.account());
                byte[] given = sha256(p.secret());       // 账号不存在也算一遍
                boolean ok = MessageDigest.isEqual(stored == null ? new byte[32] : stored, given); // 规则 6
                if (!ok || stored == null) throw new BadCredential("账号或密码不对");
                yield new Principal(p.account(), "password");
            }
            case ApiKey k -> {
                String owner = keyOwner.get(HexFormat.of().formatHex(sha256(k.secret()))); // 规则 6
                if (owner == null) throw new BadCredential("密钥不认识");
                yield new Principal(owner, "apikey");
            }
            case QrTicket q -> new Principal(claim(qrConfirmed, q.ticket(), q.browser()), "qr");
            case OAuthCallback o -> {
                claim(oauthStates, o.state(), o.browser());           // 规则 7：先认领再换码
                String user = provider.exchange(o.code())
                        .orElseThrow(() -> new BadCredential("授权码换不到用户"));
                yield new Principal(user, "oauth");
            }
        };
    }
    private String claim(Map<String, Pending> store, String key, String browser) {
        Pending p = store.remove(key);                   // 规则 7：一步认领
        if (p == null || !clock.instant().isBefore(p.expires()) || !p.browser().equals(browser))
            throw new BadCredential("票据无效或过期");
        return p.userId();
    }
}
final class MerchantLogin {                              // 调用方与装配
    private final List<Converter> converters =
            List.of(Converters::apiKey, Converters::password, Converters::qr, Converters::oauth);
    private final Authenticator authenticator;
    MerchantLogin(Authenticator authenticator) { this.authenticator = authenticator; }

    record Result(int status, Authenticator.Principal principal) {}
    Result handle(Request r, boolean protectedPath) {
        try {
            Optional<Credential> c = Converters.only(converters, r);
            if (c.isEmpty())                             // 规则 8：匿名
                return new Result(protectedPath ? 401 : 200, null);
            return new Result(200, authenticator.verify(c.get()));
        } catch (BadCredential e) {
            System.out.println("登录失败: " + e.getMessage());  // 规则 8：对内记原因
            return new Result(401, null);                // 规则 8：对外只有一种
        } catch (RuntimeException e) {                   // 换码超时等：同样按失败，只记异常类型
            System.out.println("登录异常: " + e.getClass().getSimpleName());
            return new Result(401, null);
        }
    }
}
```

### 边界情况

- 空输入：没带任何凭据按匿名；空串、超长按格式坏拒绝。请求对象本身为 null 由接入层保证不会出现。
- 重复的请求头或参数：同名出现两次直接拒绝。前提是接入层把全部值传进来，只取第一个值就查不出来。
- 发放：扫码票据和 `state` 的生成（安全随机数、绑浏览器会话、设过期）、密钥和密码的登记，骨架没有写。
- 重复和重入：同一票据、同一 `state` 只能用一次。OAuth 换码失败时 `state` 已作废，用户重新发起。
- 并发：认领靠 `ConcurrentHashMap.remove`；多实例部署要换成带条件的删除语句。
- 失败或超时：第三方换码超时按失败处理，让用户重来，不自动重试同一个授权码。
- 上限：密码限长 256。尝试次数限制骨架没有处理，业务里要在 `verify` 前加。
- 长时间运行：过期票据在使用时判；清扫过期项是另一回事，骨架没做。

### 和规格卡不一样的地方

- 规格卡讲「多来源、多去向」和逐动作拒绝或兜底。这里只有一个去向（认证）。**这里照本页**：认不出的凭据一律拒绝，没有兜底。
- 框架的转换器串取第一个非空结果。**这里照本页**：两种同时带就拒绝，因为哪个生效取决于排列顺序，调用方说不清自己以谁的身份进来。
- 规格卡要求中间对象带版本号。这里对象只活一次请求，不需要。
