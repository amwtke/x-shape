# 每次用都换新值，旧值再现就作废（PersistentTokenBasedRememberMeServices）

[← 返回](README.md) · [规格卡](../../../shapes/S42-one-time-credential.md) · 实例 [`Z13-05`](cases/Z13-05.md)，部分（不是原子的） · [直接看「照着写」](#照着写)

## 什么时候照它写

一个长期有效、反复使用的凭证，被偷了要能发现：「记住我」、刷新令牌、设备免登录。
业务例子：App 三十天免登录；每次续期换一个新值，旧值又冒出来就说明有两方拿着它，整条线作废。
别用：只用一次就结束的链接和验证码，照 [只认一次](S42-one-time-token.md)；凭它办一次事、之后不再换发的，照 [认领与追回](S42-claim-and-replay-revoke.md)。

## 框架固定的流程

cookie 里两个值：`series`（这条线的编号，不变）和 `token`（每次换）。按 `series` 查记录；查得到但 `token` 不对，判为被盗，删掉该用户全部记录并抛异常。

<!-- src: web/src/main/java/org/springframework/security/web/authentication/rememberme/PersistentTokenBasedRememberMeServices.java:104-117 -->
```java
PersistentRememberMeToken token = this.tokenRepository.getTokenForSeries(presentedSeries);
if (token == null) {
	// No series match, so we can't authenticate using this cookie
	throw new RememberMeAuthenticationException("No persistent token found for series id: " + presentedSeries);
}
// We have a match for this user/series combination
if (!presentedToken.equals(token.getTokenValue())) {
	// Token doesn't match series value. Delete all logins for this user and throw
	// an exception to warn them.
	this.tokenRepository.removeUserTokens(token.getUsername());
	throw new CookieTheftException(this.messages.getMessage(
			"PersistentTokenBasedRememberMeServices.cookieStolen",
			"Invalid remember-me token (Series/token) mismatch. Implies previous cookie theft attack."));
}
```

对上了且没过期：`series` 不变，换新 `token`，先存库再下发。存库失败则这次拒绝。

<!-- src: web/src/main/java/org/springframework/security/web/authentication/rememberme/PersistentTokenBasedRememberMeServices.java:125-135 -->
```java
PersistentRememberMeToken newToken = new PersistentRememberMeToken(token.getUsername(), token.getSeries(),
		generateTokenData(), new Date());
try {
	this.tokenRepository.updateToken(newToken.getSeries(), newToken.getTokenValue(), newToken.getDate());
	addCookie(newToken, request, response);
}
catch (Exception ex) {
	this.logger.error("Failed to update token: ", ex);
	throw new RememberMeAuthenticationException("Autologin failed due to data access problem");
}
return getUserDetailsService().loadUserByUsername(token.getUsername());
```

**框架这里不是原子的，自己写时不要照抄**：查、比、换三步分开，更新语句只按 `series` 定位，不带旧值条件。

<!-- src: web/src/main/java/org/springframework/security/web/authentication/rememberme/JdbcTokenRepositoryImpl.java:80-83 -->
```java
@Override
public void updateToken(String series, String tokenValue, Date lastUsed) {
	getTemplate().update(this.updateTokenSql, tokenValue, lastUsed, series);
}
```

授权服务器换刷新令牌时做得严一些：先认领旧令牌；开了轮换时，认领到之后还要**重读一遍**记录，确认它还有效。

<!-- src: oauth2/oauth2-authorization-server/src/main/java/org/springframework/security/oauth2/server/authorization/authentication/OAuth2RefreshTokenAuthenticationProvider.java:212-226 -->
```java
if (!registeredClient.getTokenSettings().isReuseRefreshTokens()) {
	OAuth2Authorization latestAuthorization = this.authorizationService
		.findByToken(refreshTokenAuthentication.getRefreshToken(), OAuth2TokenType.REFRESH_TOKEN);
	if (latestAuthorization == null || latestAuthorization.getRefreshToken() == null
			|| !latestAuthorization.getRefreshToken().isActive()) {
		this.tokenSingleUseRegistry.release(refreshToken.getToken());
		if (this.logger.isDebugEnabled()) {
			this.logger.debug(LogMessage.format(
					"Invalid request: refresh_token is no longer active" + " for registered client '%s'",
					registeredClient.getId()));
		}
		throw new OAuth2AuthenticationException(OAuth2ErrorCodes.INVALID_GRANT);
	}
	authorization = latestAuthorization;
}
```

## 实现者写什么

记住我要给 `key`、`UserDetailsService` 和 `PersistentTokenRepository`（建、按 `series` 查、改值、按用户删），有效期可改。

## 写错了谁来拦

运行时：值不符抛 `CookieTheftException`，基类清掉 cookie 再往上抛。仓库接口不要求更新带旧值，没有任何检查。

框架的坑：

- 没有宽限期。页面同时发出两个带同一 cookie 的请求，或响应丢了客户端重发，晚到的那个带的是旧值，会被判成被盗。
- 有效期从上次换发时间起算，一直在用就一直有效，没有绝对上限。
- 首次发放时存库失败只记日志，登录照常成功，只是没有这张 cookie。

## 照着写

### 规则

1. 换值带旧值条件一步做完：`compute`，或 `update … where series = ? and current_hash = ? and revoked = 0` 看影响行数。检查：同一旧值两个并发请求，只换出一个新值。
2. 线编号和首个值用 `SecureRandom` 生成，以后的值按规则 3 推出；库里只存值的哈希，用 `MessageDigest.isEqual` 比。检查：表里没有原值。
3. 宽限期只认「上一个」值，时间很短（几秒到几十秒），返回**同一个**新值，不再换一次。新值由服务端密钥从旧值推出来，就不用存原值。检查：宽限期内重发拿到的值和第一次相同。
4. 线还在、值对不上且不在宽限期：判为被盗，作废这个用户的全部线，连同它们已经发出的会话；建完会话要再看一次线还在不在。检查：拿两代以前的值来，之后所有设备都要重新登录，和作废同时进行的换新也留不下会话。
5. 线编号查不到、已作废、已过期：拒绝，不当盗用处理。检查：乱编的编号不会让任何人掉线。
6. 除了不活动超时，再设一个从首次登录起算的绝对上限。检查：天天用，到上限也要重新登录。
7. 新值没存成功就不下发，这次拒绝。检查：存储抛错时响应里没有新值。
8. 对外只说「请重新登录」；盗用另记告警并通知用户。检查：几种失败的响应相同，只有日志不同。

宽限期怎么取舍：窗口内偷到上一个值的人也能拿到新值，窗口越长漏得越多；不给窗口，正常的并发请求和网络重发会把用户全踢下线。给了窗口，就只覆盖重试耗时（骨架取 10 秒）。

### 骨架

示意，已编译，未运行（Java 21）。记录放内存；落库见「边界情况」。

<!-- skel -->
```java
import java.nio.charset.StandardCharsets;
import java.security.*;
import java.time.*;
import java.util.*;
import java.util.concurrent.*;
import javax.crypto.Mac;
import javax.crypto.spec.SecretKeySpec;

class ReloginRequiredException extends RuntimeException {
    ReloginRequiredException() { super("请重新登录"); }  // 规则 8
}

record Cookie(String series, String value) {
    @Override public String toString() { return "Cookie[***]"; }  // 别让原值进日志
}
record Renewed(String userId, Cookie cookie) { }

interface Sessions {
    void open(String userId);
    void endAll(String userId);
    void alertTheft(String userId, String series);
}

final class RememberMeTokens {
    private record Line(String userId, String current, String previous, Instant rotatedAt,
                        Instant createdAt, boolean revoked) { }
    static final Duration GRACE = Duration.ofSeconds(10);
    static final Duration IDLE = Duration.ofDays(14);
    static final Duration ABSOLUTE = Duration.ofDays(90);

    private final Map<String, Line> lines = new ConcurrentHashMap<>();
    private final SecureRandom random = new SecureRandom();
    private final SecretKeySpec key;
    private final Sessions sessions;
    private final Clock clock;

    // 装配：密钥来自配置，太短就启动失败
    RememberMeTokens(byte[] secret, Sessions sessions, Clock clock) {
        if (secret.length < 32) throw new IllegalStateException("密钥至少 32 字节");
        this.key = new SecretKeySpec(secret, "HmacSHA256");
        this.sessions = Objects.requireNonNull(sessions);
        this.clock = Objects.requireNonNull(clock);
    }

    Cookie start(String userId) {
        Objects.requireNonNull(userId);
        Cookie c = new Cookie(randomText(), randomText());  // 规则 2
        Instant now = clock.instant();
        lines.put(c.series(), new Line(userId, sha(c.value()), "", now, now, false));
        return c;
    }

    Renewed renew(Cookie presented) {
        if (presented == null || presented.series() == null || presented.value() == null) {
            throw new ReloginRequiredException();
        }
        String given = sha(presented.value());
        String next = derive(presented);  // 规则 3：同一旧值永远推出同一新值
        Cookie[] out = new Cookie[1];
        String[] thief = new String[1];
        // 规则 1：判定和换值在一次 compute 里
        Line line = lines.computeIfPresent(presented.series(), (series, l) -> {
            Instant now = clock.instant();
            // 规则 5、6：作废或过期只拒绝
            if (l.revoked() || !now.isBefore(l.rotatedAt().plus(IDLE))
                    || !now.isBefore(l.createdAt().plus(ABSOLUTE))) {
                return l;
            }
            if (same(given, l.current())) {
                out[0] = new Cookie(series, next);
                return new Line(l.userId(), sha(next), given, now, l.createdAt(), false);
            }
            if (same(given, l.previous()) && now.isBefore(l.rotatedAt().plus(GRACE))) {
                // 规则 3：不再换一次；密钥换过就推不出同一个值，只拒绝，不能发一个对不上的
                if (same(sha(next), l.current())) out[0] = new Cookie(series, next);
                return l;
            }
            thief[0] = l.userId();  // 规则 4
            return l;
        });
        if (thief[0] != null) {
            try {
                revokeAll(thief[0]);
            } finally {  // 作废会话失败也要告警
                sessions.alertTheft(thief[0], presented.series());
            }
        }
        // 规则 7：compute 成功返回才把新值交出去
        if (out[0] == null) throw new ReloginRequiredException();
        return new Renewed(line.userId(), out[0]);
    }

    // 规则 4：该用户的每条线和已发的会话一起作废；登出全部设备、改密码也走这里
    void revokeAll(String userId) {
        lines.replaceAll((s, l) -> l.userId().equals(userId)
                ? new Line(l.userId(), l.current(), l.previous(), l.rotatedAt(), l.createdAt(), true)
                : l);
        sessions.endAll(userId);
    }

    boolean alive(String series) {
        Line l = lines.get(series);
        return l != null && !l.revoked();
    }

    void sweep() {  // 挂定时任务；删掉后旧 cookie 按“查不到”拒绝
        Instant now = clock.instant();
        lines.values().removeIf(l -> l.revoked() || !now.isBefore(l.rotatedAt().plus(IDLE))
                || !now.isBefore(l.createdAt().plus(ABSOLUTE)));
    }

    private String randomText() {
        byte[] raw = new byte[32];
        random.nextBytes(raw);
        return Base64.getUrlEncoder().withoutPadding().encodeToString(raw);
    }

    private String derive(Cookie c) {
        try {
            Mac mac = Mac.getInstance("HmacSHA256");
            mac.init(key);
            byte[] out = mac.doFinal((c.series() + "|" + c.value()).getBytes(StandardCharsets.UTF_8));
            return Base64.getUrlEncoder().withoutPadding().encodeToString(out);
        } catch (GeneralSecurityException e) {
            throw new IllegalStateException(e);
        }
    }

    private static boolean same(String a, String b) {
        return MessageDigest.isEqual(a.getBytes(StandardCharsets.UTF_8), b.getBytes(StandardCharsets.UTF_8));
    }

    private static String sha(String value) {  // 规则 2
        try {
            return HexFormat.of().formatHex(MessageDigest.getInstance("SHA-256")
                    .digest(value.getBytes(StandardCharsets.UTF_8)));
        } catch (NoSuchAlgorithmException e) {
            throw new IllegalStateException(e);
        }
    }
}

final class AutoLoginFilter {  // 调用方：没有会话但带着 cookie 时走到这里
    private final RememberMeTokens tokens;
    private final Sessions sessions;
    AutoLoginFilter(RememberMeTokens tokens, Sessions sessions) {
        this.tokens = tokens;
        this.sessions = sessions;
    }

    Optional<Renewed> tryLogin(Cookie cookie) {
        try {
            Renewed r = tokens.renew(cookie);
            sessions.open(r.userId());
            // 规则 4：换新和作废同时发生时，会话可能建在 endAll 之后
            if (!tokens.alive(r.cookie().series())) {
                sessions.endAll(r.userId());
                return Optional.empty();
            }
            return Optional.of(r);                     // 调用者再写回新 cookie
        } catch (ReloginRequiredException e) {
            return Optional.empty();                   // 按未登录处理，并清掉 cookie
        }
    }
}
```

### 边界情况

- 空输入或 null：拒绝，不动任何记录。
- 并发和网络重发：第一个换值，宽限期内带旧值的拿到同一个新值。超过宽限期才重发会被判盗用（建会话抛错、新值没送到客户端也一样），这是取舍的代价。
- 宽限期内又换了一代（客户端拿到新值马上又续）：更早的值按盗用处理。客户端续期要串行。
- 作废时的并发：同一条线上 `replaceAll` 和换值不会互相覆盖，作废之后换不出新值；作废前刚换出的值也跟着失效，会话靠建完后的 `alive` 复查收掉。同时新建的线不一定被扫到，改密码这类场景要先改密码再作废。`endAll` 抛错时线已作废但会话可能还在，旧值再来也不重试，业务里要记下来重试。
- 存储失败：内存版不涉及；落库版更新抛错就让异常上抛，不下发新值。
- 落库：`series` 做主键，`user_id` 建索引。换值用 `update … set previous_hash = current_hash, current_hash = ?, rotated_at = ? where series = ? and current_hash = ? and revoked = 0`，隔离级别读已提交；并发的两个只有一个改到 1 行，另一个改到 0 行后**用新语句重读**再走判定（可重复读下同一事务里读不到新值，要换新事务读）。
- 落库的作废：`update … set revoked = 1 where user_id = ?` 要单独提交，不能和随后抛出的拒绝异常在同一个事务里，否则会被回滚。
- 长时间运行：过期和作废的线靠 `sweep` 删，定时任务要自己挂；删掉后旧 cookie 按「查不到」拒绝。单个用户能开几条线没有限制。
- 多实例：密钥要一致，换密钥时宽限期内的重发会失败。
- 密钥泄露：拿到任一旧值的人能推出后面的值，盗用就发现不了；密钥按机密管理，泄露后换密钥并作废全部线。

### 和规格卡不一样的地方

- 规格卡硬规则 8 要第二次来不办事。本页规则 3 在很短的宽限期内，对上一个值给回同一个新值、照常登录；框架没有宽限期。照本页：免得网络重发把人踢下线。
- 规格卡硬规则 6 要求留住用过的记录，本页只留上一个值，靠线编号认出旧值。有线编号时照本页；每次整个换掉、没有线编号的刷新令牌听规格卡：留下用过的值的摘要。
- 规格卡 R8 要求带服务端密钥的摘要，本页存的是值的 SHA-256。听规格卡：换成 HMAC。
- 规格卡硬规则 4 要求认领条件带「未过期」，本页落库的换值语句只带旧值和未作废。听规格卡：把不活动超时和绝对上限也写进条件。
- 规格卡现在要求用过的凭据过了期再来也按第二次处置，记录留到发出的东西全部失效（第 2 节、硬规则 6、8）。本页规则 5 对过期的线只拒绝，`sweep` 也按过期删线。会话在线过期之前就失效时（不长过 `IDLE`，也不越过 `ABSOLUTE`），两种做法结果一样；会话能活得更久的听规格卡：过期线上的旧值照样按盗用处理，线留到它发出的会话全部失效。
