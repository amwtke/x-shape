# 先认领再办事，重复提交就追回（OAuth2TokenSingleUseRegistry）

[← 返回](README.md) · [规格卡](../../../shapes/S42-one-time-credential.md) · 实例 [`Z17-01`](cases/Z17-01.md)，贴合 · [直接看「照着写」](#照着写)

## 什么时候照它写

只管一种事：**拿一次性的东西换发凭证**，换发会失败，而同一个东西被提交两次说明它可能被偷了，要把已经发出去的收回来。
业务例子：扫码或第三方登录拿到的授权码换登录凭证。办失败了用户还能再试，办成后再来一次就撤掉发出的凭证。
别用：取走后没有后续动作或失败了重新申请就行，照 [只认一次](S42-one-time-token.md)；兑换码、优惠券、发券发权益这类「先占住、办外部的事、记完成或放开」，重复提交不代表被盗，一律照 [占住再办](../../spring/x8/P02-cas-advance.md)，不照本页。

## 框架固定的流程

认领：以令牌值的 SHA-256 为键 `putIfAbsent`，只有第一个请求返回 true。

<!-- src: oauth2/oauth2-authorization-server/src/main/java/org/springframework/security/oauth2/server/authorization/authentication/OAuth2TokenSingleUseRegistry.java:102-105 -->
```java
public boolean claim(OAuth2Token token, @Nullable Instant expiresAt) {
	Assert.notNull(token, "token cannot be null");
	return this.cache.putIfAbsent(createKey(token), createValue(expiresAt)) == null;
}
```

认领之前，授权记录上已经标了作废的码在更早处就被拦下，同样撤掉发出的令牌（顺序重放走那条路）。认领不到：先记「有人重放」，再重读授权；授权码已经作废（说明认领者办完了），就撤掉发出的令牌。

<!-- src: oauth2/oauth2-authorization-server/src/main/java/org/springframework/security/oauth2/server/authorization/authentication/OAuth2AuthorizationCodeAuthenticationProvider.java:195-210 -->
```java
if (!this.tokenSingleUseRegistry.claim(authorizationCode.getToken(), null)) {
	// Record the replay, then check whether the code has already been
	// invalidated. If so, revoke the tokens issued to the request that claimed
	// the code.
	this.tokenSingleUseRegistry.replayed(authorizationCode.getToken(), null);
	OAuth2Authorization currentAuthorization = this.authorizationService
		.findByToken(authorizationCode.getToken().getTokenValue(), AUTHORIZATION_CODE_TOKEN_TYPE);
	if (currentAuthorization != null) {
		OAuth2Authorization.Token<OAuth2AuthorizationCode> currentCode = currentAuthorization
			.getToken(OAuth2AuthorizationCode.class);
		if (currentCode != null && currentCode.isInvalidated()) {
			invalidateIssuedTokens(currentAuthorization);
		}
	}
	throw new OAuth2AuthenticationException(OAuth2ErrorCodes.INVALID_GRANT);
}
```

认领到了才签发；抛异常就归还认领，让同一个授权码还能重试。

<!-- src: oauth2/oauth2-authorization-server/src/main/java/org/springframework/security/oauth2/server/authorization/authentication/OAuth2AuthorizationCodeAuthenticationProvider.java:229-236 -->
```java
try {
	authorization = generateTokensThenSave(authorization, tokenContextBuilder);
}
catch (Exception ex) {
	// The code was not invalidated, release the claim so it can be used again
	this.tokenSingleUseRegistry.release(authorizationCode.getToken());
	throw ex;
}
```

签发完回头看记号：办事期间有人重放过，刚发的也撤掉。

<!-- src: oauth2/oauth2-authorization-server/src/main/java/org/springframework/security/oauth2/server/authorization/authentication/OAuth2AuthorizationCodeAuthenticationProvider.java:238-242 -->
```java
if (this.tokenSingleUseRegistry.isReplayed(authorizationCode.getToken())) {
	// The code was used concurrently. Revoke the tokens that were just issued.
	invalidateIssuedTokens(authorization);
	throw new OAuth2AuthenticationException(OAuth2ErrorCodes.INVALID_GRANT);
}
```

这两处检查合起来才不漏：重放者「先记号、后读状态」，认领者「先存结果、后读记号」，记号写得进、读得到时，无论谁先到，总有一边看得见对方。顺序颠倒就可能两边都错过。

认领记录的保留期：调用方给了将来的时刻就用它，否则 5 分钟。授权码这里传的是 null，过了 5 分钟靠存下的授权记录（已标作废）继续拦。

<!-- src: oauth2/oauth2-authorization-server/src/main/java/org/springframework/security/oauth2/server/authorization/authentication/OAuth2TokenSingleUseRegistry.java:137-141 -->
```java
private CacheValue createValue(@Nullable Instant expiresAt) {
	Instant now = Instant.now();
	Instant retainUntil = (expiresAt != null && expiresAt.isAfter(now)) ? expiresAt : now.plus(DEFAULT_RETENTION);
	return new CacheValue(retainUntil);
}
```

## 实现者写什么

缺省登记表在本进程内存里。多实例部署要经 `setTokenSingleUseRegistry` 换成带共享缓存的实现，缓存的 `putIfAbsent` 必须原子。

## 写错了谁来拦

运行时：认领失败抛 `invalid_grant`。内存实现到容量上限时认领一律失败（拒绝）。

框架的坑：

- 多实例忘了换共享缓存，启动时没有任何检查。
- 新写一种换令牌的流程忘了认领，也没有检查。
- 两个正常的并发请求也会被判成重放，已发的令牌会被撤掉。客户端必须自己保证不并发提交。

## 照着写

### 规则

1. 先原子认领，认领成功才办事。检查：办事的代码只有一个入口，前面是带旧状态条件的一步转移。
2. 认领之前核对绑定关系（发给哪个客户端或用户）；对不上直接拒绝，不改记录状态。过期的不给认领，但已经用过的过期后再来，仍按规则 6 撤销。检查：拿别人的码乱试，不会占掉或撤掉本人的。
3. 只有确定什么都没发出，才归还认领；结果说不准的，撤销并作废。检查：超时异常走不到「归还」。
4. 撤销用的编号在办事**之前**就定好（这里用码的哈希），办事时带上它。检查：发到一半失败，也能按编号撤干净。
5. 认领期间来的重放要记在同一条记录上，认领者收尾时一步判断「记成功」还是「撤销」。检查：让重放卡在签发中途到达，发出的凭证最后是失效的。
6. 办成之后再来的请求：拒绝，并撤掉第一次发出的。检查：顺序提交两次，第一次拿到的凭证随后不能用。
7. 撤销失败要记下来重试，不能只打日志；卡在认领中的记录按超时作废并撤销。检查：撤销接口抛错后，定时任务会补做。
8. 记录留到发出的凭证全部失效（能续期、轮换的按整串总寿命算），办事没收尾的不清。检查：清理只删超过保留期的记录。

### 骨架

示意，已编译，未运行（Java 21）。记录放内存里；落库时每个 `compute` 换成带旧状态条件的更新，见「边界情况」。

<!-- skel -->
```java
import java.nio.charset.StandardCharsets;
import java.security.*;
import java.time.*;
import java.util.*;
import java.util.concurrent.*;

/** 对外统一这一句 */
class InvalidGrantException extends RuntimeException {
    InvalidGrantException() { super("登录请求无效，请重新发起"); }
}
/** 只在确定一个凭证都没发出时抛 */
class NotIssuedException extends RuntimeException { }
record Tokens(String access, String refresh) {
    @Override public String toString() { return "Tokens[***]"; }  // 凭证不进日志
}

interface TokenIssuer {
    /** 发出的凭证全部挂在 grantId 下 */
    Tokens issue(String grantId, String userId);
    /** 撤掉 grantId 下的全部凭证，并记住它：之后才落地的发放也一律无效。
        超时后撤销时，那次发放可能还在路上。可重复调用，一个没有也算成功 */
    void revoke(String grantId);
}

final class CodeExchange {
    private enum State { ISSUED, CLAIMED, USED, DEAD }
    private enum Verdict { REJECT, WIN, REVOKE }
    private record Rec(String clientId, String userId, Instant expiresAt, State state,
                       boolean replayed, Instant claimedAt) {
        Rec to(State s, boolean r, Instant at) { return new Rec(clientId, userId, expiresAt, s, r, at); }
    }
    static final Duration CODE_TTL = Duration.ofMinutes(5);
    static final Duration STUCK = Duration.ofMinutes(2);   // 要长于签发的超时
    static final Duration KEEP = Duration.ofDays(30);      // 规则 8：不短于刷新凭证有效期

    private final Map<String, Rec> records = new ConcurrentHashMap<>();
    private final Set<String> pendingRevoke = ConcurrentHashMap.newKeySet();
    private final SecureRandom random = new SecureRandom();
    private final TokenIssuer issuer;
    private final Clock clock;
    CodeExchange(TokenIssuer issuer, Clock clock) {
        this.issuer = Objects.requireNonNull(issuer);
        this.clock = Objects.requireNonNull(clock);
    }

    String newCode(String clientId, String userId) {
        byte[] raw = new byte[32];
        random.nextBytes(raw);
        String code = Base64.getUrlEncoder().withoutPadding().encodeToString(raw);
        records.put(sha(code), new Rec(clientId, userId, clock.instant().plus(CODE_TTL),
                State.ISSUED, false, null));
        return code;
    }

    /** clientId 必须是已经认证过的调用方 */
    Tokens exchange(String code, String clientId) {
        if (code == null || clientId == null) throw new InvalidGrantException();
        String grantId = sha(code);  // 规则 4：办事前就定好撤销编号
        Verdict[] verdict = { Verdict.REJECT };  // 缺省拒绝
        // 规则 1、5、6：判定和改状态在一次 compute 里
        Rec mine = records.computeIfPresent(grantId, (k, r) -> {
            if (!r.clientId().equals(clientId)) return r;  // 规则 2：不动记录
            return switch (r.state()) {
                case ISSUED -> {
                    if (!clock.instant().isBefore(r.expiresAt())) yield r;
                    verdict[0] = Verdict.WIN;
                    yield r.to(State.CLAIMED, false, clock.instant());
                }
                case CLAIMED -> r.to(State.CLAIMED, true, r.claimedAt());  // 规则 5：记下重放
                case USED -> {
                    verdict[0] = Verdict.REVOKE;  // 规则 6
                    yield r.to(State.DEAD, true, r.claimedAt());
                }
                case DEAD -> r;
            };
        });
        if (verdict[0] == Verdict.REVOKE) revoke(grantId);
        if (verdict[0] != Verdict.WIN) throw new InvalidGrantException();

        Tokens tokens;
        try {
            tokens = issuer.issue(grantId, mine.userId());
        } catch (NotIssuedException e) {
            // 规则 3：确定没发出才归还；期间被重放过就不归还
            records.computeIfPresent(grantId, (k, r) -> r.state() != State.CLAIMED ? r
                    : r.to(r.replayed() ? State.DEAD : State.ISSUED, r.replayed(), null));
            throw e;
        } catch (RuntimeException e) {
            kill(grantId);  // 规则 3：结果不明，撤销并作废
            throw e;
        }
        // 规则 5：收尾时一步决定记成功还是撤销
        Rec done = records.computeIfPresent(grantId, (k, r) -> r.state() != State.CLAIMED ? r
                : r.to(r.replayed() ? State.DEAD : State.USED, r.replayed(), r.claimedAt()));
        if (done == null || done.state() != State.USED) {
            revoke(grantId);
            throw new InvalidGrantException();
        }
        return tokens;
    }

    private void kill(String grantId) {
        records.computeIfPresent(grantId, (k, r) -> r.to(State.DEAD, r.replayed(), r.claimedAt()));
        revoke(grantId);
    }

    // 规则 7：先记下来再撤，撤成功才删
    private void revoke(String grantId) {
        pendingRevoke.add(grantId);
        try {
            issuer.revoke(grantId);
            pendingRevoke.remove(grantId);
        } catch (RuntimeException e) {
            System.getLogger("grant").log(System.Logger.Level.ERROR, "撤销失败，稍后重试 " + grantId, e);
        }
    }

    void sweep() {
        Instant now = clock.instant();
        records.keySet().forEach(grantId -> {
            boolean[] stuck = { false };
            // 规则 7：认领后一直没收尾。判断和改状态一步做完，不会误杀刚办完的
            records.computeIfPresent(grantId, (k, r) -> {
                if (r.state() != State.CLAIMED || !r.claimedAt().isBefore(now.minus(STUCK))) return r;
                stuck[0] = true;
                return r.to(State.DEAD, r.replayed(), r.claimedAt());
            });
            if (stuck[0]) revoke(grantId);
        });
        pendingRevoke.forEach(this::revoke);
        // 规则 8
        records.values().removeIf(r -> r.expiresAt().isBefore(now.minus(KEEP)));
    }

    private static String sha(String value) {
        try {
            return HexFormat.of().formatHex(MessageDigest.getInstance("SHA-256")
                    .digest(value.getBytes(StandardCharsets.UTF_8)));
        } catch (NoSuchAlgorithmException e) {
            throw new IllegalStateException(e);
        }
    }
}

final class TokenEndpoint {  // 装配和调用方
    private final CodeExchange exchange;
    TokenEndpoint(TokenIssuer issuer, ScheduledExecutorService timer) {
        this.exchange = new CodeExchange(issuer, Clock.systemUTC());
        timer.scheduleWithFixedDelay(() -> {
            try {
                exchange.sweep();
            } catch (RuntimeException e) {  // 不接住，定时任务会从此停掉
                System.getLogger("grant").log(System.Logger.Level.ERROR, "清理失败", e);
            }
        }, 1, 1, TimeUnit.MINUTES);
    }

    Tokens handle(String code, String authenticatedClientId) {
        return exchange.exchange(code, authenticatedClientId);
    }
}
```

### 边界情况

- 空输入或 null：直接拒绝；查不到记录同样拒绝。
- 重复、并发：同时两次提交，一个认领，另一个记重放；最后两边都被拒，已发的撤掉。用户要重新发起登录。
- 响应在路上丢了、客户端重发：按重放处理。要容忍重发就得让客户端重新走一遍，不要放宽判定。
- 失败或超时后结果不明：撤销并作废。进程在认领中死掉，`sweep` 超时后作废并撤销（记录落库时才有意义）。
- 落库（读已提交，每条单独提交，看影响行数；主键是码的哈希）：
  - 认领：`set state='CLAIMED', claimed_at=? where hash=? and client_id=? and state='ISSUED' and expires_at>?`。
  - 抢输的依次执行两条，都要带 `client_id=?`（否则违反规则 2）：`set replayed=1 … and state='CLAIMED'`，没改到再 `set state='DEAD' … and state='USED'`（顺序不能反），改到了就撤销。
  - 收尾：`set state='USED' where hash=? and state='CLAIMED' and replayed=0`，0 行就置 `DEAD` 并撤销。
  - 归还：`set state='ISSUED' where hash=? and state='CLAIMED' and replayed=0`，0 行就置 `DEAD`。
  - 超时：`set state='DEAD' where hash=? and state='CLAIMED' and claimed_at<?`，1 行才撤销。
  - 待撤销清单落库，和改成 `DEAD` 放在同一个事务里写；否则两步之间宕机就没人补撤了。
- 数量上限：内存版记录随发码量增长 30 天，量大用落库版；发码接口要限频（照 [限频页](../../own/x13/S47-rate-limit.md)），骨架没有处理。
- 兑换码、优惠券：不照本页改。照这里做，两个人同时提交会连先到的那个一起撤掉；见开头「别用」。

### 和规格卡不一样的地方

- 规格卡 R8 要求存带服务端密钥的摘要，本页拿授权码的 SHA-256 当记录键和撤销编号。听规格卡：换成 HMAC。
- 规格卡硬规则 5 缺省不归还，本页规则 3 在确定没发出时归还；框架是签发抛任何异常都归还。照本页：用户能拿同一个码重试。
- 规格卡硬规则 8 要求第二次来记一笔（计数或审计）。本页骨架只在记录上打重放记号，不计数、不记审计。听规格卡：加上，对外回话不变。
- 框架把认领和重放记号分开记，靠「重放者先记号、后读状态，认领者先存结果、后读记号」互相看见。听规格卡 R9：记在同一条记录上，一步判断。
- 规格卡现在要求清理时刻不早于第一次发出的东西全部失效（第 2 节、硬规则 6）。骨架的 `KEEP` 是从授权码过期时刻起再留 30 天，刷新凭证能轮换、整串活过 30 天的就不够。听规格卡：给整串定总寿命，`KEEP` 按它设，并留出签发耗时。
