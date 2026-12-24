# 对方换了密钥，本地那份怎么跟上（SpringJWKSource）

[← 返回](README.md) · [规格卡](../../../shapes/S40-validate-on-use.md) · 实例 [`Z22-06`](cases/Z22-06.md)，部分 · 另见 [`Z17-07`](cases/Z17-07.md)、[`Z17-08`](cases/Z17-08.md) · [直接看「照着写」](#照着写)

## 什么时候照它写

本地留着一份别人的东西：验签公钥、合作方配置。对方会换，但不会通知你。每次用之前要能看出这份还能不能用。

业务例子：支付渠道回调要验签。渠道定期换钥匙，回调里带着钥匙编号。编号本地没有，就去渠道的密钥地址取一次。

别用的时候：改的人能通知你（自己后台改权限、改角色），照 [S39-permission-change-evict](S39-permission-change-evict.md)。只能靠对方回「令牌无效」才知道，照 [用坏了才丢](../../spring/x17/S40-drop-on-failure.md)。

「部分」是说：没有源头版本号。靠「要的编号不在」、配置指纹、固定期限这三种办法代替。

## 框架固定的流程

三种发现办法，框架里各有一处。

**编号没见过，重取一次。** 响应式版先用缓存选钥匙，只有指定了编号、缓存里又没有这个编号时，才返回空，触发重取：

<!-- src: oauth2/oauth2-jose/src/main/java/org/springframework/security/oauth2/jwt/ReactiveRemoteJWKSource.java:69-103 -->
```java
	@Override
	public Mono<List<JWK>> get(JWKSelector jwkSelector) {
		// @formatter:off
		return this.cachedJWKSet.get()
				.switchIfEmpty(Mono.defer(this::getJWKSet))
				.flatMap((jwkSet) -> get(jwkSelector, jwkSet))
				.switchIfEmpty(Mono.defer(() -> getJWKSet()
						.map(jwkSelector::select))
				);
		// @formatter:on
	}

	private Mono<List<JWK>> get(JWKSelector jwkSelector, JWKSet jwkSet) {
		return Mono.defer(() -> {
			// Run the selector on the JWK set
			List<JWK> matches = jwkSelector.select(jwkSet);
			if (!matches.isEmpty()) {
				// Success
				return Mono.just(matches);
			}
			// Refresh the JWK set if the sought key ID is not in the cached JWK set
			// Looking for JWK with specific ID?
			String soughtKeyID = getFirstSpecifiedKeyID(jwkSelector.getMatcher());
			if (soughtKeyID == null) {
				// No key ID specified, return no matches
				return Mono.just(Collections.emptyList());
			}
			if (jwkSet.getKeyByKeyId(soughtKeyID) != null) {
				// The key ID exists in the cached JWK set, matching
				// failed for some other reason, return no matches
				return Mono.just(Collections.emptyList());
			}
			return Mono.empty();
		});
	}
```

没指定编号，或编号在但别的条件不匹配，返回空列表，不重取。这段里缓存没有期限：对方撤掉的旧钥匙，要等出现没见过的编号才会被换掉。

阻塞版取密钥时用一把锁排队，进锁后先问要不要刷新（判断条件由 Nimbus 传进来，不在本仓库）：

<!-- src: oauth2/oauth2-jose/src/main/java/org/springframework/security/oauth2/jwt/NimbusJwtDecoder.java:544-551 -->
```java
				try {
					this.reentrantLock.lock();
					if (refreshEvaluator.requiresRefresh(this.jwkSet)) {
						this.cache.invalidate();
					}
					this.cache.get(this.jwkSetUri, this::fetchJwks);
					Assert.notNull(this.jwkSet, "JWK Set must not be null");
					return this.jwkSet;
```

取失败时这段往外抛异常，这次验签失败，不会放行。

**比配置指纹。** 每个客户端一个解码器，算法、地址、密钥哈希有一个变了就重建：

<!-- src: oauth2/oauth2-authorization-server/src/main/java/org/springframework/security/oauth2/server/authorization/authentication/JwtClientAssertionDecoderFactory.java:119-129 -->
```java
		return this.jwtDecoders.compute(registeredClient.getId(), (id, cachedJwtDecoder) -> {
			KeyInfo keyInfo = KeyInfo.from(registeredClient);
			// Rebuild the decoder (when cached) if the client's key information has
			// changed
			if (cachedJwtDecoder != null && cachedJwtDecoder.getKeyInfo().equals(keyInfo)) {
				return cachedJwtDecoder;
			}
			NimbusJwtDecoder jwtDecoder = buildDecoder(registeredClient);
			jwtDecoder.setJwtValidator(this.jwtValidatorFactory.apply(registeredClient));
			return new CachedJwtDecoder(jwtDecoder, keyInfo);
		}).getJwtDecoder();
```

指纹里放的是密钥的哈希，不是原文。

**固定期限。** 超过 5 分钟就重取，读写锁里再查一次，只有一个线程去取：

<!-- src: oauth2/oauth2-authorization-server/src/main/java/org/springframework/security/oauth2/server/authorization/authentication/X509SelfSignedCertificateVerifier.java:194-219 -->
```java
			@Override
			public JWKSet get() {
				this.rwLock.readLock().lock();
				if (shouldRefresh()) {
					this.rwLock.readLock().unlock();
					this.rwLock.writeLock().lock();
					try {
						if (shouldRefresh()) {
							this.jwkSet = retrieve(this.jwkSetUrl);
							this.lastUpdatedAt = Instant.now();
						}
						this.rwLock.readLock().lock();
					}
					finally {
						this.rwLock.writeLock().unlock();
					}
				}

				try {
					Assert.notNull(this.jwkSet, "jwkSet cannot be null");
					return this.jwkSet;
				}
				finally {
					this.rwLock.readLock().unlock();
				}
			}
```

`retrieve` 抛错时，更新时间不动，异常直接抛给调用者。过了期的旧值不会被拿来用。排队等锁的线程进来后会各自再取一次。

## 实现者写什么

阻塞版验签只给密钥地址（`NimbusJwtDecoder.withJwkSetUri`），要自定超时就换 `restOperations`，要共享缓存就给 `cache`。解码器工厂和证书校验器的比较办法、期限都写死在类里。

## 写错了谁来拦

没有检查。几件要自己操心的事：

- 编号是请求带来的，谁都能编。每个新编号都去取一次，对方的密钥接口会被打垮。限频要自己做。
- 只靠「编号没见过」触发，撤销的旧钥匙淘汰不掉。要配期限。
- 只靠期限，对方刚换钥匙的几分钟里，新钥匙签的请求全被拒。要配「编号没见过就取」。
- 指纹漏了一项配置，改了那一项不会重建。
- 进锁取密钥时，取的调用没有超时，会把后面的请求全堵住。阻塞版解码器缺省带超时，换了 `restOperations` 要自己带。

## 照着写

### 规则

1. 没有结论就拒绝：伙伴没配置、编号为空、取失败、超时、取回来仍没有这个编号，都抛拒绝异常。取失败、超时、限频中是我方暂时取不到，异常上标 `retryable`，入口回 503 让对方重发；其余回 401。检查：每种情况都断言验签不通过；停掉密钥接口看到 503。
2. 缓存的一份，只有指纹相同、没超过最长期限、并且含要的编号，才直接用。指纹包含地址、算法等全部影响结果的配置。检查：改密钥地址后，下一次验签走新地址。
3. 同一伙伴同时只有一个请求去取，其余等它，等待有超时。检查：一百个并发只调一次密钥接口。
4. 限频：同一份配置两次拉取至少隔一段时间，成败都算。检查：连发一千个随机编号，只拉一次。
5. 超过最长期限的钥匙一律不用；重取失败就拒绝，不沿用过期的。检查：密钥接口关掉，过期后验签失败。
6. 取回来整份替换；失败或空集合不覆盖旧的。检查：接口返回空，期限内旧编号照常通过。
7. 密钥地址和算法只从本地配置来，请求里的编号只当查表的键，并限长。检查：代码里没有用请求内容拼地址或选算法。
8. 对外不说原因，只分 401 和 503 两种状态码；原因只记内部日志，日志不记签名和密钥。检查：同一状态码的几种失败响应一样。

### 骨架

示意，已编译，未运行（Java 21）。服务运行中配置不会变的，规则 2、4 里比配置的部分（`config.equals`、`triedConfig`）可以省；限频那一句要改判 `triedAt != null`，只删掉 `config.equals` 会在第一次取之前空指针。回调会自动重发的，签名里带时间和编号、只办一次的写法照 [对方的通知](../../own/x8/NEW-callback-inbox.md)。

<!-- skel -->
```java
import java.security.*;
import java.time.*;
import java.util.*;
import java.util.concurrent.*;
record Partner(String keyUrl, String algorithm) {}            // 本地配置
interface KeyEndpoint { Map<String, PublicKey> fetch(String url) throws Exception; }  // 自带超时
final class Rejected extends RuntimeException {
    final boolean retryable;                                  // 规则 1：true 回 503，false 回 401
    private Rejected(boolean retryable) { super("验签失败"); this.retryable = retryable; }
    static Rejected because(String reason) { return log(reason, false); }
    static Rejected unavailable(String reason) { return log(reason, true); }   // 我方暂时取不到密钥
    private static Rejected log(String reason, boolean retryable) {            // 规则 8：原因只进内部日志
        System.getLogger("keys").log(System.Logger.Level.INFO, "验签拒绝: " + reason);
        return new Rejected(retryable);
    }
}

final class PartnerKeys {
    private record Snapshot(Partner config, Map<String, PublicKey> keys, Instant fetchedAt) {}
    private static final class State {
        Snapshot snapshot;
        Partner triedConfig; Instant triedAt;
        CompletableFuture<Void> inflight;
    }
    private static final System.Logger LOG = System.getLogger("keys");
    private final Map<String, State> states = new ConcurrentHashMap<>();
    private final KeyEndpoint endpoint;
    private final Clock clock;
    private final Duration maxAge, minInterval, waitLimit;

    PartnerKeys(KeyEndpoint endpoint, Clock clock, Duration maxAge, Duration minInterval, Duration waitLimit) {
        if (!minInterval.isPositive() || maxAge.compareTo(minInterval) <= 0 || !waitLimit.isPositive())
            throw new IllegalArgumentException("密钥缓存参数不对");
        this.endpoint = endpoint; this.clock = clock; this.maxAge = maxAge; this.minInterval = minInterval; this.waitLimit = waitLimit;
    }

    PublicKey key(String partnerId, Partner config, String kid) {
        // 规则 7：编号只当键，限长
        if (kid == null || kid.isEmpty() || kid.length() > 128) throw Rejected.because("编号不合法");
        State state = states.computeIfAbsent(partnerId, id -> new State());
        CompletableFuture<Void> wait;
        boolean mine = false;
        synchronized (state) {
            PublicKey hit = usable(state.snapshot, config, kid);
            if (hit != null) return hit;
            // 规则 3：有人在取同一份配置就等它
            if (state.inflight != null && config.equals(state.triedConfig)) {
                wait = state.inflight;
            } else {
                // 规则 4：限频，配置变了不受上一份的限制
                if (config.equals(state.triedConfig)
                        && clock.instant().isBefore(state.triedAt.plus(minInterval))) throw Rejected.unavailable("限频中");
                state.triedConfig = config; state.triedAt = clock.instant();
                wait = state.inflight = new CompletableFuture<>();
                mine = true;
            }
        }
        if (mine) refresh(partnerId, config, state, wait);
        try {
            wait.get(waitLimit.toNanos(), TimeUnit.NANOSECONDS);          // 规则 3：等待有超时
        } catch (InterruptedException e) {
            Thread.currentThread().interrupt(); throw Rejected.unavailable("被中断");
        } catch (ExecutionException | TimeoutException e) {
            throw Rejected.unavailable("取密钥失败或超时");                 // 规则 1
        }
        synchronized (state) {
            PublicKey found = usable(state.snapshot, config, kid);
            if (found == null) throw Rejected.because("没有这个编号");      // 规则 1
            return found;
        }
    }

    private PublicKey usable(Snapshot s, Partner config, String kid) {
        // 规则 2 和规则 5：指纹（整个配置）相同、没过期、含这个编号
        if (s == null || !s.config().equals(config)
                || !clock.instant().isBefore(s.fetchedAt().plus(maxAge))) return null;
        return s.keys().get(kid);
    }

    private void refresh(String partnerId, Partner config, State state, CompletableFuture<Void> done) {
        Instant start = clock.instant();
        try {
            Map<String, PublicKey> keys = Map.copyOf(endpoint.fetch(config.keyUrl()));
            if (keys.isEmpty()) throw new IllegalStateException("密钥集合是空的");   // 规则 6
            synchronized (state) {
                if (state.inflight == done) state.snapshot = new Snapshot(config, keys, start);  // 规则 6
            }
            done.complete(null);
        } catch (Throwable e) {
            LOG.log(System.Logger.Level.WARNING, "取密钥失败 partner=" + partnerId, e);   // 规则 8
            done.completeExceptionally(e);
        } finally {
            synchronized (state) { if (state.inflight == done) state.inflight = null; }
        }
    }
}

/** 装配和调用方：支付回调先验签，通过才处理。 */
final class PaymentCallback {
    private final Map<String, Partner> partners;
    private final PartnerKeys keys;

    PaymentCallback(Map<String, Partner> partners, KeyEndpoint endpoint) {
        this.partners = Map.copyOf(partners);
        this.keys = new PartnerKeys(endpoint, Clock.systemUTC(),
                Duration.ofMinutes(10), Duration.ofSeconds(30), Duration.ofSeconds(3));
    }

    void handle(String partnerId, String kid, byte[] body, byte[] sign, Runnable markPaid) {
        Partner config = partnerId == null ? null : partners.get(partnerId);
        if (config == null || body == null || sign == null) throw Rejected.because("缺配置或参数"); // 规则 1
        try {
            Signature verifier = Signature.getInstance(config.algorithm());  // 规则 7
            verifier.initVerify(keys.key(partnerId, config, kid));
            verifier.update(body);
            if (!verifier.verify(sign)) throw Rejected.because("签名不对");
        } catch (GeneralSecurityException e) {
            throw Rejected.because("验签出错 " + e.getClass().getSimpleName()); // 规则 8
        }
        markPaid.run();
    }
}
```

### 边界情况

- 空输入或 null：伙伴、编号、签名、报文缺任何一个都直接拒绝。
- 重复或重入：同一回调重复到达，验签结果一样；防重放和幂等不归这里管，骨架没有处理，业务里按订单号做。
- 并发：同伙伴只有一个在取。配置刚改、旧配置的拉取还没回来时，会另起一次；旧结果回来不写入，等它的那几个请求可能回 401 而不是 503。
- 失败或超时：拉取失败时，期限内的旧钥匙继续可用，没见过的编号被拒，回 503 让渠道重发回调。限频中的未知编号也回 503，因为分不清是新钥匙还是乱编的。没配置的伙伴总回 401，所以能连发请求的人可以靠 503 试出哪个伙伴编号存在。
- 数量或时间上限：状态按伙伴数，伙伴是配置里的有限个。钥匙最长用 10 分钟，所以对方撤掉的旧钥匙最多还认 10 分钟。拉取最多 30 秒一次，对方发布新钥匙后，新编号最晚约 30 秒能认。限频按伙伴算，不记查不到的编号，乱编的编号占不了内存，最多让新编号晚认这 30 秒。
- 长时间运行：没有后台任务，过期在用时判。时钟注入。
- 多实例：各实例各取各的，N 台每个间隔最多 N 次。紧急撤销要立刻生效时，期限调短，或另加通知清缓存。

### 和规格卡不一样的地方

- 规格卡用版本号比。对方不给版本号，这里用编号、指纹、期限三样代替。听本页。
- 规格卡说取不到版本时要写明怎么办。这里写明：不用过期的值，拒绝。听本页。
- 框架里三种办法分在三个类，限频不在上面引用的代码里。听本页骨架：三种合在一处，并限频。
