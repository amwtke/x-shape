# 对方带来的编号，见过就拒（DPoPProofReplayValidator）

[← 返回](README.md) · [规格卡](../../../shapes/S42-one-time-credential.md) · 实例 [`Z22-04`](cases/Z22-04.md)，贴合 · [直接看「照着写」](#照着写)

## 什么时候照它写

对方会自动重试的通知（没收到成功就再发，要回成功），不用这页，照 [对方的通知：重发只办一次](../../own/x8/S54-callback-inbox.md)。

编号不是你发的，是对方每次请求自己带来的，同一个编号第二次出现要拒绝：防重放。
业务例子：开放接口的签名请求（带时间戳和请求号）、对方从不原样重发的回调，被截获后原样重发不能再生效。
别用：值是你发出去的，照 [只认一次](S42-one-time-token.md)。要让重发得到第一次的结果（幂等），不是拒绝，这页不合适。

## 框架固定的流程

先卡时间：签发时刻必须落在现在前后各一个时钟偏差内（缺省 30 秒），超出直接拒绝，不进缓存。这样记录只需保留一小段时间。

<!-- src: oauth2/oauth2-jose/src/main/java/org/springframework/security/oauth2/jwt/DPoPProofReplayValidator.java:103-109 -->
```java
Instant now = Instant.now(this.clock);
Instant notBefore = now.minus(this.clockSkew);
Instant notAfter = now.plus(this.clockSkew);
if (issuedAt.isBefore(notBefore) || issuedAt.isAfter(notAfter)) {
	OAuth2Error error = createOAuth2Error("iat claim is invalid.");
	return OAuth2TokenValidatorResult.failure(error);
}
```

再以编号的哈希 `putIfAbsent`。已经有了，或缓存写不进去，都按校验失败。

<!-- src: oauth2/oauth2-jose/src/main/java/org/springframework/security/oauth2/jwt/DPoPProofReplayValidator.java:132-141 -->
```java
Instant expiresAt = issuedAt.plus(this.clockSkew);
CacheValue cacheValue = new CacheValue(issuedAt, expiresAt, jwkThumbprint);

// Enforce single-use to protect against DPoP proof replay
if (this.cache.putIfAbsent(jtiHash, cacheValue) != null) {
	// Already used or cache full or key limit reached
	OAuth2Error error = createOAuth2Error("jti claim is invalid or unable to cache.");
	return OAuth2TokenValidatorResult.failure(error);
}
return OAuth2TokenValidatorResult.success();
```

缓存总量有上限，满了先清过期的，仍满就拒绝，不挤掉旧记录。

<!-- src: oauth2/oauth2-jose/src/main/java/org/springframework/security/oauth2/jwt/DPoPProofReplayValidator.java:296-303 -->
```java
if (this.cache.size() >= this.maxSize) {
	// Force an immediate cleanup when we hit the limit before the cleanup
	// interval
	cleanup();
	if (this.cache.size() >= this.maxSize) {
		// Cache full - return non-null value
		return new SimpleValueWrapper(cacheValue);
	}
```

## 实现者写什么

给一个缓存实现。经默认的解码器工厂装配时用内存版。

## 写错了谁来拦

运行时返回校验失败。缓存的 `putIfAbsent` 是否原子、保留时间是否够长，只是约定。多节点各用各的内存缓存时，同一个编号可以在另一个节点再用一次，没有检查。内存版里同一个对方（按公钥指纹）同时存着的记录另有上限（缺省 1000），超了也拒绝。

## 照着写

### 规则

1. 先验签名，再记编号。检查：伪造的请求占不掉别人的编号。
2. 时间戳超出允许偏差就拒绝，时钟从外面注入。检查：旧请求在记录被清掉之后仍然进不来。
3. 记录保留到「时间戳 + 偏差 + 节点时钟差」之后，不能更短。检查：保留时间由偏差和时钟差两个常量算出。
4. 判断和记录一步完成：`putIfAbsent`，落库时用唯一键插入。检查：没有先查是否存在的代码。
5. 编号按对方区分，并限制长度。检查：两个对方用同一编号互不影响。
6. 存不进去（满了、存储故障）按拒绝处理。检查：存储抛错时业务没有执行。
7. 多实例必须共用一份记录（不在骨架里）。检查：同一请求打到两台机器，第二台拒绝。

### 骨架

示意，已编译，未运行（Java 21）。

<!-- skel -->
```java
import java.nio.charset.StandardCharsets;
import java.security.*;
import java.time.*;
import java.util.*;
import java.util.concurrent.*;
import javax.crypto.Mac;
import javax.crypto.spec.SecretKeySpec;

class RejectedRequestException extends RuntimeException {
    RejectedRequestException() { super("请求无效"); }
}

record Callback(String partnerId, String requestId, Instant sentAt, String body, byte[] signature) { }

final class ReplayGuard {
    static final Duration SKEW = Duration.ofSeconds(60);
    static final int MAX_ENTRIES = 100_000;
    private final Map<String, Instant> seen = new ConcurrentHashMap<>();
    private final Map<String, SecretKeySpec> partners = new HashMap<>();
    private final Clock clock;

    // 装配：对方清单和密钥来自配置
    ReplayGuard(Map<String, byte[]> secrets, Clock clock) {
        if (secrets.isEmpty()) throw new IllegalStateException("没有配置任何对方");
        secrets.forEach((id, s) -> {
            // 规则 5：登记键用 | 分隔，对方编号里不许出现
            if (id.contains("|") || s.length < 32) throw new IllegalStateException("对方配置不合格：" + id);
            partners.put(id, new SecretKeySpec(s, "HmacSHA256"));
        });
        this.clock = Objects.requireNonNull(clock);
    }

    /** 通过才返回；任何一步不过都抛同一个异常 */
    void admit(Callback c) {
        if (c == null || c.partnerId() == null || c.requestId() == null || c.sentAt() == null
                || c.body() == null || c.signature() == null) throw new RejectedRequestException();
        if (c.requestId().isEmpty() || c.requestId().length() > 64) throw new RejectedRequestException();  // 规则 5
        SecretKeySpec key = partners.get(c.partnerId());
        if (key == null) throw new RejectedRequestException();
        // 规则 1：签名盖住编号、时间和正文
        String signed = c.partnerId() + "\n" + c.requestId().length() + "\n" + c.requestId()
                + "\n" + c.sentAt().toEpochMilli() + "\n" + c.body();
        if (!MessageDigest.isEqual(mac(key, signed), c.signature())) throw new RejectedRequestException();
        Instant now = clock.instant();
        // 规则 2
        if (c.sentAt().isBefore(now.minus(SKEW)) || c.sentAt().isAfter(now.plus(SKEW))) {
            throw new RejectedRequestException();
        }
        if (seen.size() >= MAX_ENTRIES) sweep();
        if (seen.size() >= MAX_ENTRIES) throw new RejectedRequestException();  // 规则 6
        // 规则 3、4、5：一步登记，保留到时间检查必然不过之后
        Instant keepUntil = c.sentAt().plus(SKEW).plusSeconds(1);
        if (seen.putIfAbsent(c.partnerId() + "|" + c.requestId(), keepUntil) != null) {
            throw new RejectedRequestException();
        }
        // 规则 2、3：登记完再看一次时间。线程停顿后旧记号可能已被清掉，不能靠开头那次检查
        if (clock.instant().isAfter(c.sentAt().plus(SKEW))) throw new RejectedRequestException();
    }

    void sweep() {
        Instant now = clock.instant();
        seen.values().removeIf(until -> until.isBefore(now));
    }

    private static byte[] mac(SecretKeySpec key, String text) {
        try {
            Mac m = Mac.getInstance("HmacSHA256");
            m.init(key);
            return m.doFinal(text.getBytes(StandardCharsets.UTF_8));
        } catch (GeneralSecurityException e) {
            throw new IllegalStateException(e);
        }
    }
}

interface Orders { void markPaid(String body); }

final class PayCallbackEndpoint {  // 调用方
    private final ReplayGuard guard;
    private final Orders orders;

    PayCallbackEndpoint(ReplayGuard guard, Orders orders) {
        this.guard = guard;
        this.orders = orders;
    }

    int handle(Callback c) {   // 只用于从不原样重发的对方，会自动重试的收到 401 会一直发
        try {
            guard.admit(c);
        } catch (RejectedRequestException e) {
            return 401;
        }
        orders.markPaid(c.body());  // 自身要幂等：对方换个编号重发同一笔
        return 200;
    }
}
```

### 边界情况

- 空输入或 null：拒绝。时间字段大到换算毫秒溢出时抛 `ArithmeticException`，同样不放行，想统一回 401 就在入口限定范围。
- 并发：同一编号同时到，只有一个 `putIfAbsent` 成功。
- 放行之后业务处理失败：编号已经记下，对方原样重发会被拒。一次性请求让对方当成新请求用新编号发起，业务按订单号做幂等；对方是自动重试的通知方（不会换编号），照 [收件记录和业务同一事务](../../own/x8/S54-callback-inbox.md)。
- 数量上限：总量 10 万，满了拒绝；一个对方可能占满全部，量大时按对方分额度，骨架没有处理。
- 落库：`primary key (partner_id, request_id)`，直接 `insert`，撞唯一键就拒绝。单独提交，效果和骨架一样；和业务放同一事务，则业务失败时登记一起回滚、对方可原样重发。清理过期记录要多留出各节点间的时钟差。
- 重启：内存记录丢失，偏差窗口内的旧请求可能再进一次。不能接受就落库。
- 长时间运行：只在写满时清理，平时占用会停在上限附近，可以挂定时任务调 `sweep`。

### 和规格卡不一样的地方

- 规格卡硬规则 8 要求第二次来记一笔，本页骨架只抛拒绝。听规格卡：加计数或审计。
- 规格卡硬规则 10 要求多实例共用记录，本页骨架记在本进程内存里。听规格卡：多实例时照边界情况落库，用唯一键插入。
- 规格卡硬规则 4 规定现在等于过期时刻就算过期，本页骨架在偏差边界上还放行。听规格卡：等于边界也拒绝。
- 规格卡现在要求记录保留到时间戳加偏差、再加节点时钟差，插入成功后再判一次过期（第 2 节、硬规则 6）。框架缓存只留到时间戳加偏差，登记完也不再判。骨架判了，但只多留固定 1 秒，没有时钟差这个常量。听规格卡：多实例时把时钟差单独写出来加进 `keepUntil`；存储只能配存多久的，存活时长不短于两倍偏差加时钟差。
