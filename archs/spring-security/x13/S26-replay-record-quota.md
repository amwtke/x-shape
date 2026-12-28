# 一次性记录表限总数和单个来源（DPoPProofReplayValidator）

[← 返回](README.md) · [规格卡](../../../shapes/S26-hierarchical-charge.md) · 实例 [`Z22-05`](cases/Z22-05.md)，部分；同类 [`R18+1`](cases/R18+1.md)，部分 · [直接看「照着写」](#照着写)

缺什么：层级写死两级（或一级），总数是先看后写。

## 什么时候照它写

要记下“这个凭证用过了”来防重复使用，又不能让别人靠灌记录撑爆内存，也不能让一个商户把名额占光：支付回调的随机串，总共最多十万条，每个商户最多一千条。

什么时候别用：限同时在线的会话数，看 [同时在线上限](S48-concurrent-session-limit.md)。记录能放进带唯一键的数据库表时，防重直接靠唯一键，上限另做。

## 框架固定的流程

第一层总数：先清过期项，还满就当作占用失败。这里只读 `size()`，不占位：

<!-- src: oauth2/oauth2-jose/src/main/java/org/springframework/security/oauth2/jwt/DPoPProofReplayValidator.java:295-304 -->
```java
cleanupIfNecessary();
if (this.cache.size() >= this.maxSize) {
	// Force an immediate cleanup when we hit the limit before the cleanup
	// interval
	cleanup();
	if (this.cache.size() >= this.maxSize) {
		// Cache full - return non-null value
		return new SimpleValueWrapper(cacheValue);
	}
}
```

第二层按公钥记数，判断和加一在同一个 `compute` 里：

<!-- src: oauth2/oauth2-jose/src/main/java/org/springframework/security/oauth2/jwt/DPoPProofReplayValidator.java:307-319 -->
```java
AtomicBoolean limitExceeded = new AtomicBoolean(false);
this.requestsPerKey.compute(cacheValue.jwkThumbprint, (k, v) -> {
	if (v != null && v >= this.maxRequestsPerKey) {
		limitExceeded.set(true);
		return v;
	}
	// Increment
	return (v != null) ? v + 1 : 1;
});
if (limitExceeded.get()) {
	// Key limit reached - return non-null value
	return new SimpleValueWrapper(cacheValue);
}
```

记完账才写记录。撞键说明是重放，把刚加的数退回：

<!-- src: oauth2/oauth2-jose/src/main/java/org/springframework/security/oauth2/jwt/DPoPProofReplayValidator.java:321-327 -->
```java
if (this.cache.putIfAbsent(jti, cacheValue) != null) {
	// jti exists - revert the increment and return non-null value
	this.requestsPerKey.computeIfPresent(cacheValue.jwkThumbprint, (k, v) -> (v > 1) ? v - 1 : null);
	return new SimpleValueWrapper(cacheValue);
}

return null;
```

超限和重放返回同一个失败：

<!-- src: oauth2/oauth2-jose/src/main/java/org/springframework/security/oauth2/jwt/DPoPProofReplayValidator.java:135-140 -->
```java
// Enforce single-use to protect against DPoP proof replay
if (this.cache.putIfAbsent(jtiHash, cacheValue) != null) {
	// Already used or cache full or key limit reached
	OAuth2Error error = createOAuth2Error("jti claim is invalid or unable to cache.");
	return OAuth2TokenValidatorResult.failure(error);
}
```

令牌占用登记表只有总数一层，做法相同：

<!-- src: oauth2/oauth2-authorization-server/src/main/java/org/springframework/security/oauth2/server/authorization/authentication/OAuth2TokenSingleUseRegistry.java:243-252 -->
```java
cleanupIfNecessary();
if (this.cache.size() >= this.maxSize) {
	// Force an immediate cleanup when we hit the limit before the cleanup
	// interval
	cleanup();
	if (this.cache.size() >= this.maxSize) {
		// Cache full - return non-null value
		return new SimpleValueWrapper(cacheValue);
	}
}
```

## 实现者写什么

只能改两个上限（`setMaxSize`、`setMaxRequestsPerKey`），要别的策略就整个换缓存。过期项在写入时顺带清：

<!-- src: oauth2/oauth2-jose/src/main/java/org/springframework/security/oauth2/jwt/DPoPProofReplayValidator.java:346-360 -->
```java
private void cleanup() {
	if (this.cleaning.compareAndSet(false, true)) {
		try {
			Instant now = Instant.now();
			for (Map.Entry<String, CacheValue> entry : this.cache.entrySet()) {
				if (now.isAfter(entry.getValue().expiresAt)) {
					this.cache.remove(entry.getKey());
					this.requestsPerKey.computeIfPresent(entry.getValue().jwkThumbprint,
							(k, v) -> (v > 1) ? v - 1 : null);
				}
			}
			this.lastCleanup = System.currentTimeMillis();
		}
		finally {
			this.cleaning.set(false);
```

## 写错了谁来拦

要当心的几处：

- 总数是先看后写，并发时可能越过上限。框架这里不是原子的，自己写时不要照抄。
- 调用方分不出“满了”和“用过了”。满了会让所有正常请求被拒，看起来像大面积重放。
- 清扫只在写入时触发，没有定时器。

## 照着写

### 规则

1. 查重、查两级上限、写入是一步。检查：并发写入，总数和单来源数都不越线。
2. 任何一级满了都拒绝，不许挤掉还没过期的记录。检查：灌满后，之前用过的凭证仍然用不了第二次。
3. 只有写成功才记账；撞键和超限不占名额。检查：同一凭证重放一千次，计数不变。
4. 过期在使用时判并归还两级名额，时间取注入的时钟。检查：拨快时钟后能再写入。
5. 记录只存凭证的哈希，日志里不出现原值。检查：存储和日志里搜不到原值。
6. 内部区分重放、来源超限、总量超限并分别告警；对外同一个回答。检查：三种情况指标不同、响应相同。
7. 来源标识取自验过签名的身份，不取请求里自报的字段。检查：改请求参数换不了来源。

### 骨架

示意，已编译，未运行（Java 21）。

<!-- skel -->
```java
import java.nio.charset.StandardCharsets;
import java.security.*;
import java.time.*;
import java.util.*;

enum Claim { ACCEPTED, REPLAY, SOURCE_FULL, TOTAL_FULL }

final class ReplayStore {
    private record Entry(String key, String source, Instant expiresAt) {}
    private final Map<String, Entry> entries = new HashMap<>();
    private final Map<String, Integer> perSource = new HashMap<>();
    private final PriorityQueue<Entry> byExpiry = new PriorityQueue<>(Comparator.comparing(Entry::expiresAt));
    private final int maxTotal;
    private final int maxPerSource;
    private final Clock clock;
    ReplayStore(int maxTotal, int maxPerSource, Clock clock) {
        if (maxPerSource < 1 || maxTotal < maxPerSource) throw new IllegalArgumentException("上限配置不对");
        this.maxTotal = maxTotal;
        this.maxPerSource = maxPerSource;
        this.clock = Objects.requireNonNull(clock);
    }
    // 规则 5：只存哈希
    private static String hash(String value) {
        try {
            byte[] d = MessageDigest.getInstance("SHA-256").digest(value.getBytes(StandardCharsets.UTF_8));
            return HexFormat.of().formatHex(d);
        } catch (NoSuchAlgorithmException e) { throw new IllegalStateException(e); }
    }
    // 规则 1：整个方法一把锁
    synchronized Claim claim(String source, String nonce, Instant expiresAt) {
        Objects.requireNonNull(source);
        Objects.requireNonNull(nonce);   // null 会被拼成字符串 "null" 记进去
        String key = hash(source.length() + ":" + source + nonce);
        Instant now = clock.instant();
        // 规则 4：先归还过期的
        while (!byExpiry.isEmpty() && !byExpiry.peek().expiresAt().isAfter(now)) remove(byExpiry.poll());
        // 已经过期的凭证本来就不该接受
        if (!expiresAt.isAfter(now)) return Claim.REPLAY;
        // 规则 3：拒绝的分支都在记账之前返回
        if (entries.containsKey(key)) return Claim.REPLAY;
        // 规则 2：满了就拒，不淘汰
        if (perSource.getOrDefault(source, 0) >= maxPerSource) return Claim.SOURCE_FULL;
        if (entries.size() >= maxTotal) return Claim.TOTAL_FULL;
        Entry entry = new Entry(key, source, expiresAt);
        entries.put(key, entry);
        byExpiry.add(entry);
        perSource.merge(source, 1, Integer::sum);
        return Claim.ACCEPTED;
    }
    private void remove(Entry e) {
        if (entries.remove(e.key(), e))
            perSource.computeIfPresent(e.source(), (s, n) -> n > 1 ? n - 1 : null);
    }
}
record Callback(String merchantId, String nonce, String orderId, Instant signedAt) {}
interface SignatureCheck {
    boolean verify(Callback callback);   // 按商户密钥验签，签名要盖住全部字段；用固定耗时比较
}
final class PaymentCallbackHandler {
    private static final Duration WINDOW = Duration.ofMinutes(5);
    private final ReplayStore store;
    private final SignatureCheck signature;
    private final Clock clock;
    PaymentCallbackHandler(ReplayStore store, SignatureCheck signature, Clock clock) {
        this.store = store;
        this.signature = signature;
        this.clock = clock;
    }
    boolean accept(Callback cb) {
        // 规则 7：先验签，商户号可信了才拿它记账
        if (cb == null || !signature.verify(cb)) return false;
        Instant now = clock.instant();
        if (cb.signedAt().isBefore(now.minus(WINDOW)) || cb.signedAt().isAfter(now.plus(WINDOW))) return false;
        // 记录要活到这条签名过期为止
        Claim claim = store.claim(cb.merchantId(), cb.nonce(), cb.signedAt().plus(WINDOW).plusSeconds(1));
        // 规则 6：内部分开记，对外只有 true / false
        if (claim != Claim.ACCEPTED) System.out.println("回调拒绝 " + claim + " 商户 " + cb.merchantId());
        return claim == Claim.ACCEPTED;
    }
}
final class App {
    public static void main(String[] args) {
        Clock clock = Clock.systemUTC();
        var handler = new PaymentCallbackHandler(new ReplayStore(100_000, 1_000, clock), cb -> true, clock);
        System.out.println(handler.accept(new Callback("m1", "n1", "o1", clock.instant())));
    }
}
```

示例里的 `cb -> true` 只为能编译，上线必须换成真的验签。

### 边界情况

- 空输入或 null：回调为 null 或验签不过直接拒绝；来源、随机串、签名时间为 null 抛错，不会接受。
- 重复或重入：同一来源同一随机串只接受一次。
- 并发：一把锁，清扫也在锁里。量大时锁是瓶颈，要换带原子操作的外部存储。
- 失败或超时：接受之后业务处理失败，这条不能重投。需要可重试的，按订单号做幂等并在失败时显式释放（骨架没写）。
- 数量或时间上限：两个上限是示意值，按“每秒请求数 × 记录寿命”估。
- 长时间运行：过期项在下一次写入时清，没有写入就不清，占用不超过总上限。
- 重启或多实例：内存记录丢失后，窗口内的旧请求能再用一次；多台实例各记各的，同一请求打到另一台能再过一次。不能接受就落库。

### 和规格卡不一样的地方

- 规格卡要任意层级、失败时逐级回退。这里固定两级且在一把锁里先查后记，没有回退可做。层级只有两级时照本页，更多级听规格卡。
- 规格卡的归还由申请方调用。这里靠记录过期归还，因为防重记录用完不能删。听本页。
- 规格卡要求拒绝时指出是哪一级。内部照规格卡，对外照本页规则 6 统一。
- 规格卡硬规则 9 要求多实例部署不得在进程内各按完整硬限记账。本页骨架是内存版，每台各记各的。听规格卡：多台时记到共享账本，或给各实例分额，分额之和不超过硬限（分额挡不住同一请求换一台重放，防重仍要靠共享存储）。
