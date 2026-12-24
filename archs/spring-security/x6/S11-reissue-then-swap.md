# 换发整批令牌：备齐验过才换（OAuth2RefreshTokenAuthenticationProvider）

[← 返回](README.md) · [规格卡](../../../shapes/S11-validate-then-commit.md) · 实例 [`Z17-02`](cases/Z17-02.md)，部分；[`Z20-14`](cases/Z20-14.md)，部分 · [直接看「照着写」](#照着写)

部分在哪：`Z17-02` 没有整批的校验，保存不比版本；`Z20-14` 比对项写死，新身份分两步写入。

## 什么时候照它写

用旧凭证换一套新的：访问令牌、刷新令牌、登录身份。任何一步出错，旧的照常用；全对了才换。业务例子：支付开放平台给商户应用换发令牌。
通用的「副本上改、整体校验、一次换上」规则见 [Spring 的同名页](../../spring/x6/S11-stage-then-commit.md)，这里只讲换凭证多出来的三件事：新旧必须是同一个人、旧的什么时候失效、两个请求同时换。
什么时候别用：第一次签发（没有旧的可换）；换发要同时改别的系统的数据，看 [X05 步骤链与撤销](../x5/README.md)。

## 框架固定的流程

服务端一侧，先原子认领旧刷新令牌，认领不到就记一笔「重放」并拒绝：

<!-- src: oauth2/oauth2-authorization-server/src/main/java/org/springframework/security/oauth2/server/authorization/authentication/OAuth2RefreshTokenAuthenticationProvider.java:201-204 -->
```java
if (!this.tokenSingleUseRegistry.claim(refreshToken.getToken(), null)) {
	this.tokenSingleUseRegistry.replayed(refreshToken.getToken(), null);
	throw new OAuth2AuthenticationException(OAuth2ErrorCodes.INVALID_GRANT);
}
```

认领用的登记表默认只在本进程内存里，多实例要换成共享的。

生成阶段出任何异常，撤掉认领，旧令牌还能再用：

<!-- src: oauth2/oauth2-authorization-server/src/main/java/org/springframework/security/oauth2/server/authorization/authentication/OAuth2RefreshTokenAuthenticationProvider.java:249-257 -->
```java
try {
	authorization = generateTokensThenSave(authorization, tokenContextBuilder);
}
catch (Exception ex) {
	// The refresh token was not processed, release the claim so it can be used
	// again
	this.tokenSingleUseRegistry.release(refreshToken.getToken());
	throw ex;
}
```

所有令牌先挂在一个构造器上，最后一次保存：

<!-- src: oauth2/oauth2-authorization-server/src/main/java/org/springframework/security/oauth2/server/authorization/authentication/OAuth2RefreshTokenAuthenticationProvider.java:387-389 -->
```java
authorization = authorizationBuilder.build();

this.authorizationService.save(authorization);
```

保存不比较版本，原子性看存储实现。框架这里不是带条件的更新，自己写时不要照抄。

客户端一侧（我们拿令牌去调别人）：拿到应答后先发事件，监听方在保存之前比对身份，比不过就抛异常。

<!-- src: oauth2/oauth2-client/src/main/java/org/springframework/security/oauth2/client/RefreshTokenOAuth2AuthorizedClientProvider.java:101-111 -->
```java
OAuth2AuthorizedClient refreshedAuthorizedClient = new OAuth2AuthorizedClient(
		authorizedClient.getClientRegistration(), context.getPrincipal().getName(),
		tokenResponse.getAccessToken(), tokenResponse.getRefreshToken());

if (this.applicationEventPublisher != null) {
	OAuth2AuthorizedClientRefreshedEvent authorizedClientRefreshedEvent = new OAuth2AuthorizedClientRefreshedEvent(
			tokenResponse, refreshedAuthorizedClient);
	this.applicationEventPublisher.publishEvent(authorizedClientRefreshedEvent);
}

return refreshedAuthorizedClient;
```

比对的项目：签发方、用户标识、签发时间、受众、认证时间、nonce。

<!-- src: oauth2/oauth2-client/src/main/java/org/springframework/security/oauth2/client/oidc/authentication/OidcAuthorizedClientRefreshedEventListener.java:239-255 -->
```java
validateIssuer(existingOidcUser, idToken);
// its sub Claim Value MUST be the same as in the ID Token issued when the
// original authentication occurred,
validateSubject(existingOidcUser, idToken);
// its iat Claim MUST represent the time that the new ID Token is issued,
validateIssuedAt(existingOidcUser, idToken);
// its aud Claim Value MUST be the same as in the ID Token issued when the
// original authentication occurred,
validateAudience(existingOidcUser, idToken);
// if the ID Token contains an auth_time Claim, its value MUST represent the time
// of the original authentication - not the time that the new ID token is issued,
validateAuthenticatedAt(existingOidcUser, idToken);
// it SHOULD NOT have a nonce Claim, even when the ID Token issued at the time of
// the original authentication contained nonce; however, if it is present, its
// value MUST be the same as in the ID Token issued at the time of the original
// authentication,
validateNonce(existingOidcUser, idToken);
```

## 实现者写什么

服务端：令牌生成器和授权存储。客户端：加载用户的服务、订阅刷新事件的写回方。比对项本身不能增减。

## 写错了谁来拦

- 生成器对访问令牌返回空、对要轮换的刷新令牌返回空：抛错，不保存。
- 身份比对不过：抛异常，原身份不动。
- 认证结果是自定义类型、权限范围里没有 openid、应答里没有新的身份令牌：比对整段跳过，不报错。自定义了登录结果就要自己写比对。
- 身份和令牌分两处写（先设身份、后存令牌），中间失败会对不上。

## 照着写

### 规则

1. 新的一批全部生成、校验完之前，旧记录一个字段都不改；任一项生成不出来，整批作废。检查：注入刷新令牌生成失败，旧令牌仍能换。
2. 同一个会话同时只许一个换发：原子认领，认领后重新读记录。前一次还没做完时到达的第二个请求回「稍后再试」，不当成被盗、什么都不撤。理由：多开标签页、超时重发都会造成并发，撤销会把先到那个刚发给本人的令牌一起废掉；第二个请求本来就拿不到任何东西，拒掉就够了。认领在 `finally` 里释放。检查：并发两次，只产生一套新令牌，会话没有被撤销。
3. 换上前比对是同一个人：用户标识、签发方、认证时间不变，账号仍可用，权限不超过原来授予的。查不到、查询出错都按拒绝。检查：停用账号后换发失败。
4. 换上是一次带版本的整体替换，身份和两个令牌在一条记录里；期间被注销或改过就放弃。检查：换发途中注销，结束后仍是注销。
5. 旧的失效时间在同一次替换里定：旧刷新令牌立即不能换；旧访问令牌查库的立即失效（本页做法），自包含的只能等它过期，有效期要短。检查：换发后旧访问令牌查不到。
6. 换完以后旧的刷新令牌再次出现，按泄露处理：撤销整个会话。这时必有一方拿着不该再有的旧值，分不清谁是本人。检查：换发结束后用旧的再换一次，新的也随之失效。
7. 我们是客户端时，对方可能收到请求就把旧刷新令牌作废了。超时、应答校验不过，不能当「什么都没发生」反复重试：标记需要重新登录，不使用那批新令牌。检查：让比对失败，记录变为需重新登录。
8. 库里只存令牌哈希，比较用 `MessageDigest.isEqual`；令牌不进日志、异常和 `toString`；对外除了规则 2 的「稍后再试」只回一个「授权无效」，内部记原因。检查：日志里搜不到令牌明文。

### 骨架

示意，已编译，未运行（Java 21）。

<!-- skel -->
```java
import java.nio.charset.StandardCharsets;
import java.security.*;
import java.time.*;
import java.util.*;
import java.util.concurrent.*;

// 规则 4：身份和两个令牌在一条记录里；规则 8：只存哈希
record Grant(String sessionId, String userId, String issuer, Instant authTime, Set<String> scopes,
             String accessHash, Instant accessExpires, String refreshHash, Instant refreshExpires,
             long version, boolean revoked) {}
record Identity(String userId, String issuer, boolean active, Set<String> allowed) {}
record Issued(String access, String refresh) {
    @Override public String toString() { return "Issued[***]"; }       // 规则 8
}
enum Why { UNKNOWN, REUSED, EXPIRED, BUSY, IDENTITY, CONFLICT }
final class Refused extends RuntimeException {
    final Why why;                                   // 规则 8：原因只记在内部
    Refused(Why why) { super("invalid_grant"); this.why = why; }
}
interface Minter { String mint(); }                  // 失败抛异常或返回 null
interface Directory { Optional<Identity> load(String userId); }

final class Hashes {
    static String of(String token) {
        try {
            byte[] d = MessageDigest.getInstance("SHA-256").digest(token.getBytes(StandardCharsets.UTF_8));
            return HexFormat.of().formatHex(d);
        } catch (NoSuchAlgorithmException e) { throw new IllegalStateException(e); }
    }
    static boolean same(String a, String b) {         // 规则 8
        return MessageDigest.isEqual(a.getBytes(StandardCharsets.US_ASCII), b.getBytes(StandardCharsets.US_ASCII));
    }
}

final class GrantStore {                              // 落库时：一行一会话，update ... where version=?
    final ConcurrentMap<String, Grant> grants = new ConcurrentHashMap<>();
    final ConcurrentMap<String, String> byRefresh = new ConcurrentHashMap<>();  // 旧哈希也留着
    void create(Grant g) { grants.put(g.sessionId(), g); byRefresh.put(g.refreshHash(), g.sessionId()); }
    boolean swap(Grant old, Grant next) {             // 规则 4
        byRefresh.put(next.refreshHash(), next.sessionId());
        if (grants.replace(old.sessionId(), old, next)) return true;
        byRefresh.remove(next.refreshHash());
        return false;
    }
    void revoke(String sessionId) {                   // 版本加一，在途的换发会换不上
        grants.computeIfPresent(sessionId, (k, g) -> new Grant(k, g.userId(), g.issuer(), g.authTime(),
                g.scopes(), g.accessHash(), g.accessExpires(), g.refreshHash(), g.refreshExpires(),
                g.version() + 1, true));
    }
}

final class RefreshService {
    private final GrantStore store;
    private final Minter minter;
    private final Directory directory;
    private final Clock clock;
    private final Set<String> inFlight = ConcurrentHashMap.newKeySet();

    RefreshService(GrantStore store, Minter minter, Directory directory, Clock clock) {
        this.store = Objects.requireNonNull(store);
        this.minter = Objects.requireNonNull(minter);
        this.directory = Objects.requireNonNull(directory);
        this.clock = Objects.requireNonNull(clock);
    }

    Issued refresh(String refreshToken) {
        if (refreshToken == null || refreshToken.isEmpty()) throw new Refused(Why.UNKNOWN);
        String presented = Hashes.of(refreshToken);
        String sid = store.byRefresh.get(presented);
        if (sid == null) throw new Refused(Why.UNKNOWN);
        Grant current = store.grants.get(sid);
        if (current == null || current.revoked()) throw new Refused(Why.UNKNOWN);
        if (!Hashes.same(current.refreshHash(), presented)) {         // 规则 6：到达时就已经换掉了
            store.revoke(sid);
            throw new Refused(Why.REUSED);
        }
        if (!inFlight.add(sid)) throw new Refused(Why.BUSY);          // 规则 2
        try {
            Grant old = store.grants.get(sid);                        // 规则 2：认领后再读
            if (old == null || old.revoked()) throw new Refused(Why.UNKNOWN);
            // 规则 2：到达时还有效、认领到手时已换掉，说明是和前一次并发来的，不算重放
            if (!Hashes.same(old.refreshHash(), presented)) throw new Refused(Why.BUSY);
            Instant now = clock.instant();
            if (!now.isBefore(old.refreshExpires())) throw new Refused(Why.EXPIRED);
            Identity who = directory.load(old.userId()).orElseThrow(() -> new Refused(Why.IDENTITY));
            if (!who.active() || !who.userId().equals(old.userId()) || !who.issuer().equals(old.issuer())
                    || !who.allowed().containsAll(old.scopes())) throw new Refused(Why.IDENTITY);  // 规则 3
            // 规则 1：只写局部变量，任何一步抛出，旧记录原样
            String access = Objects.requireNonNull(minter.mint());
            String refresh = Objects.requireNonNull(minter.mint());
            Grant next = new Grant(sid, old.userId(), old.issuer(), old.authTime(), old.scopes(),
                    Hashes.of(access), now.plus(Duration.ofMinutes(15)),
                    Hashes.of(refresh), old.refreshExpires(), old.version() + 1, false);
            // 规则 5：这一次替换里，旧刷新令牌和旧访问令牌一起失效
            if (!store.swap(old, next)) throw new Refused(Why.CONFLICT);
            return new Issued(access, refresh);
        } finally {
            inFlight.remove(sid);
        }
    }
}

final class TokenEndpoint {                           // 调用方
    private final RefreshService service;
    TokenEndpoint(RefreshService service) { this.service = service; }
    String handle(String refreshToken) {
        try {
            Issued t = service.refresh(refreshToken);
            return "200 " + t.access() + " " + t.refresh();
        } catch (Refused e) {
            System.getLogger("token").log(System.Logger.Level.WARNING, "换发拒绝 {0}", e.why);
            // 规则 2：正在换不是被盗，不能回 invalid_grant 让客户端退出登录
            if (e.why == Why.BUSY) return "503 temporarily_unavailable";
            return "400 invalid_grant";               // 规则 8：其余对外统一
        }
    }
}
```

我们拿着别人发的刷新令牌去调对方时（客户端一侧），用下面这块：

<!-- skel -->
```java
import java.util.*;
import java.util.concurrent.*;

// 调对方要用明文，落库时加密；toString 不许带令牌
record Upstream(String userId, String issuer, String access, String refresh, boolean needsLogin) {
    @Override public String toString() { return "Upstream[" + userId + ", needsLogin=" + needsLogin + "]"; }
}
record Reply(String userId, String issuer, String access, String refresh) {
    @Override public String toString() { return "Reply[" + userId + "]"; }   // 规则 8
}
interface Provider { Reply exchange(String refresh); }   // 实现要带超时
enum Result { OK, BUSY, RELOGIN }

final class UpstreamRefresher {
    private final ConcurrentMap<String, Upstream> links;
    private final Provider provider;
    private final Set<String> inFlight = ConcurrentHashMap.newKeySet();
    UpstreamRefresher(ConcurrentMap<String, Upstream> links, Provider provider) {
        this.links = Objects.requireNonNull(links);
        this.provider = Objects.requireNonNull(provider);
    }
    Result refresh(String merchantId) {
        if (!inFlight.add(merchantId)) return Result.BUSY;        // 规则 2
        try {
            Upstream old = links.get(merchantId);
            if (old == null || old.needsLogin()) return Result.RELOGIN;
            Upstream broken = new Upstream(old.userId(), old.issuer(), old.access(), old.refresh(), true);
            try {
                Reply r = provider.exchange(old.refresh());
                if (r.access() == null || !old.userId().equals(r.userId()) || !old.issuer().equals(r.issuer())) {
                    links.replace(merchantId, old, broken);       // 规则 7
                    return Result.RELOGIN;
                }
                String refresh = r.refresh() != null ? r.refresh() : old.refresh();
                boolean saved = links.replace(merchantId, old,    // 规则 4：期间解绑或改过就不写回
                        new Upstream(old.userId(), old.issuer(), r.access(), refresh, false));
                return saved ? Result.OK : Result.BUSY;           // 下次重读当前记录
            } catch (RuntimeException unknownOutcome) {
                links.replace(merchantId, old, broken);           // 规则 7：结果不明
                return Result.RELOGIN;
            }
        } finally {
            inFlight.remove(merchantId);
        }
    }
}

final class PaymentSync {                                         // 调用方
    private final UpstreamRefresher refresher;
    PaymentSync(UpstreamRefresher refresher) { this.refresher = refresher; }
    String beforeCall(String merchantId) {
        return switch (refresher.refresh(merchantId)) {
            case OK -> "继续对账";
            case BUSY -> "稍后再试";
            case RELOGIN -> "请商户重新授权";
        };
    }
}
```

### 边界情况

- 空令牌、不认识的令牌、已撤销：统一拒绝。
- 两个请求同时换：后到的得到「稍后再试」，什么都不撤。「稍后」指等第一个拿到新令牌后用新的；第一个做完后仍拿旧令牌重试，走规则 6，整个会话被撤。所以客户端要自己串行换发，多开的页面共用结果。第一个若失败，旧令牌还能用。
- 换上这一步出错：新令牌不返回给调用方，旧记录原样。存储报错但其实已提交时，客户端拿旧令牌重试会走规则 6。
- 换上了但应答丢了：客户端手里是旧令牌，再来会触发整会话撤销，需要重新登录。要给重发留宽限期，照 [每次换新值、旧值再现作废](../x8/NEW-rotate-and-detect-theft.md)，本页骨架没有处理。
- 进程在认领后崩溃：内存认领随进程消失，不会一直卡在「正在换」。生成器或账号查询挂住则会一直占着，实现要带超时。多实例要用共享存储的带过期认领（期限大于一次换发的最长耗时，迟到的那次靠版本比较挡住），骨架没有处理。
- 我们是客户端、进程在调对方途中崩溃：记录还是旧的，下次会拿旧刷新令牌再试一次，对方可能判重放。要避免，调用前先把「换发中」和时间写进库，过期按结果不明处理；骨架没有处理。
- 旧哈希的数量：每换一次多一条，会话过期后清理，骨架没有处理。
- 客户端一侧对方返回明确的「稍后再试」且确定没处理：可以保留旧令牌重试；骨架把所有异常当结果不明，从严。

### 和规格卡不一样的地方

- 框架保存不比版本，没有整批校验步骤。业务代码听规格卡：换上前整体校验，带版本替换。
- 框架把并发的第二个请求当重放，会让先到的一方撤掉刚发的令牌。这里照本页：前一次还没做完时只回「稍后再试」，换完以后旧值再出现才撤销。理由：并发多半是本人的客户端造成的，而这时第二个请求什么也拿不到；换完以后旧值还出现，才说明有两方各持一份。代价是盗用者恰好并发时当场不会被发现，要等旧值再出现。安全要求更高的系统可以照框架从严。
- 规格卡的「放弃就是丢掉副本」对客户端一侧不够：对方已经换过了。听本页规则 7。
