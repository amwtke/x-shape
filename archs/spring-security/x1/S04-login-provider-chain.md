# 多种登录方式挨个认（ProviderManager）

[← 返回](README.md) · [规格卡](../../../shapes/S04-claim-chain.md) · 实例 [`Z01-01`](cases/Z01-01.md)，贴合

## 什么时候照它写

账号密码、短信验证码、扫码、令牌几种登录走同一个入口，事先只拿到一份凭证，要找认得它的那一家去验。
业务例子：商户后台的 `login`，以后还要加第三方账号登录。
要做的是完整登录（输错锁定、换会话号、留痕、限在线数）：照 [完整登录](../../own/x5/P01-login-system.md)，类型以那页为准。留痕事件照 [安全事件留痕](../x12/S20-audit-security-events.md)。
什么时候别用：按网址或请求头就能定下用哪一套的，改用 [按请求特征挑处理者](S04-matcher-dispatch.md)。

## 框架固定的流程

按列表顺序问 `supports`，支持的才调 `authenticate`。三种结局不同：返回结果就停；普通认证失败记下、问下一个；账号状态异常（锁定、停用等）和内部服务异常立刻抛出，不再问。

<!-- src: core/src/main/java/org/springframework/security/authentication/ProviderManager.java:174-211 -->
```java
		for (AuthenticationProvider provider : getProviders()) {
			if (!provider.supports(toTest)) {
				continue;
			}
			if (logger.isTraceEnabled()) {
				logger.trace(LogMessage.format("Authenticating request with %s (%d/%d)",
						provider.getClass().getSimpleName(), ++currentPosition, size));
			}
			try {
				result = provider.authenticate(authentication);
				if (result != null) {
					copyDetails(authentication, result);
					break;
				}
			}
			catch (AccountStatusException ex) {
				prepareException(ex, authentication);
				logger.debug(LogMessage.format("Authentication failed for user '%s' since their account status is %s",
						authentication.getName(), ex.getMessage()), ex);
				// SEC-546: Avoid polling additional providers if auth failure is due to
				// invalid account status
				throw ex;
			}
			catch (InternalAuthenticationServiceException ex) {
				prepareException(ex, authentication);
				logger.debug(LogMessage.format("Authentication service failed internally for user '%s'",
						authentication.getName()), ex);
				// SEC-546: Avoid polling additional providers if auth failure is due to
				// invalid account status
				throw ex;
			}
			catch (AuthenticationException ex) {
				ex.setAuthenticationRequest(authentication);
				logger.debug(LogMessage.format("Authentication failed with provider %s since %s",
						provider.getClass().getSimpleName(), ex.getMessage()));
				lastException = ex;
			}
		}
```

本层没结果时还会问上一级 `parent`（`ProviderManager.java:212-228`）。成功后擦掉结果里的凭据：

<!-- src: core/src/main/java/org/springframework/security/authentication/ProviderManager.java:229-244 -->
```java
		if (result != null) {
			if (this.eraseCredentialsAfterAuthentication && (result instanceof CredentialsContainer)) {
				// Authentication is complete. Remove credentials and other secret data
				// from authentication
				((CredentialsContainer) result).eraseCredentials();
			}
			// If the parent AuthenticationManager was attempted and successful then it
			// will publish an AuthenticationSuccessEvent
			// This check prevents a duplicate AuthenticationSuccessEvent if the parent
			// AuthenticationManager already published it
			if (parentResult == null) {
				this.eventPublisher.publishAuthenticationSuccess(result);
			}

			return result;
		}
```

没人给结果时一定抛异常。抛的是**最后一个**记下的认证异常；一个都没记下才是 `ProviderNotFoundException`。

<!-- src: core/src/main/java/org/springframework/security/authentication/ProviderManager.java:247-250 -->
```java
		if (lastException == null) {
			lastException = new ProviderNotFoundException(this.messages.getMessage("ProviderManager.providerNotFound",
					new Object[] { toTest.getName() }, "No AuthenticationProvider found for {0}"));
		}
```

这段之后发失败事件，末尾 `throw lastException;`（`:265`）。

## 实现者写什么

每种方式写一个 `supports` 加一个 `authenticate`：不归自己返回 null，验不过抛异常（例：`AnonymousAuthenticationProvider.java:49-59`）。`supports` 说支持、`authenticate` 仍返回 null，也算不认。

响应式一侧没有 `supports`，返回空 `Mono` 表示不认。它和命令式差得很远：

<!-- src: core/src/main/java/org/springframework/security/authentication/DelegatingReactiveAuthenticationManager.java:58-65 -->
```java
	@Override
	public Mono<Authentication> authenticate(Authentication authentication) {
		Flux<ReactiveAuthenticationManager> result = Flux.fromIterable(this.delegates);
		Function<ReactiveAuthenticationManager, Mono<Authentication>> logging = (m) -> m.authenticate(authentication)
			.doOnError(AuthenticationException.class, (ex) -> ex.setAuthenticationRequest(authentication))
			.doOnError(this.logger::debug);
		return ((this.continueOnError) ? result.concatMapDelayError(logging) : result.concatMap(logging)).next();
	}
```

命令式里某一家密码错会接着问下一家；响应式组合缺省当场结束。`continueOnError` 打开后，出错不分种类都延后并问下一个。全都不认时命令式抛 `ProviderNotFoundException`，响应式给空结果、没有异常。

空结果要由调用方变成错误：WebFlux 认证过滤器把它换成 `IllegalStateException`（`AuthenticationWebFilter.java:120-124`）。RSocket 的拦截器没有这一步，结果为空时后面的链不执行，也不报错（`AuthenticationPayloadInterceptor.java:74-79`）。

## 写错了谁来拦

- 列表为空且没有 `parent`、列表里有 null：构造时抛错（`ProviderManager.java:139-143`）。
- 没有任何一家支持这种凭证（又没有 `parent`）：请求到了才抛 `ProviderNotFoundException`。
- 顺序就是列表顺序。两家支持同一种凭证时，前面的密码错、后面的又成功，结果是成功。
- 最后的异常会盖住前面的：前一家说「密码错」，后一家说别的，外面只看到后一个。
- 不是认证异常的运行时异常不会被接住，直接抛出，后面的不再问。
- 账号状态由认下凭证的那一家自己查；链只在它抛异常时停。哪种方式漏查，锁定的账号就能从那里进。
- 异常种类能区分「锁定」和「密码错」，对外原样返回会泄露账号状态。

## 照着写

### 规则

1. 方式清单在装配时一次给全并复制成只读；为空、重名、应支持的凭证种类没人认，都启动失败。检查：从装配里删掉短信方式，启动失败。
2. `supports` 只看凭证种类；回答「不认」之前不写库、不扣次数。检查：拿密码凭证时验证码的尝试次数不变。
3. 没人给出成功结果就抛错，不返回 null、不当匿名用户放过。检查：传一种没人认的凭证，得到异常。
4. 账号锁定或停用、依赖的存储或服务出错，立刻停止，不问下一种；不管哪种方式认出了人，都要再查账号状态才放行。检查：锁定账号分别用短信、扫码、令牌登录，都失败。
5. 普通的验证失败记下原因、问下一种，全没成功才失败；依赖故障对内和口令错分开记（记成故障，不算输错次数），对外一样不放行；对内记每一家的原因，对外只给一句「登录失败」。检查：锁定、密码错、账号不存在三种对外消息相同。
6. 不论成败都清掉凭证里的秘密；秘密不进日志和异常消息；秘密用固定耗时比较，库里只存哈希。检查：调用返回后凭证数组全是 0。
7. 一次性的东西（验证码、扫码票据）认领和作废是一步，计数和比较也在同一步里。检查：同一张票据并发用两次，只成功一次。
8. 过期在使用时用注入的时钟判；结果带上是哪一种方式认的。检查：把时钟拨后，旧令牌失败。

### 骨架

示意，已编译，未运行（Java 21）。

<!-- skel -->
```java
import java.nio.charset.StandardCharsets;
import java.security.*;  import java.time.*;  import java.util.*;
import java.util.concurrent.ConcurrentHashMap;

sealed interface Credential { char[] secret(); }
record Password(String user, char[] secret) implements Credential {}  record SmsCode(String phone, char[] secret) implements Credential {}
record QrTicket(char[] secret) implements Credential {}  record ApiToken(char[] secret) implements Credential {}

sealed interface Answer {
    record Ok(String userId) implements Answer {}  record NotMine() implements Answer {}
    record Rejected(String why) implements Answer {}      // 可以问下一种
    record Blocked(String why) implements Answer {}       // 锁定、停用：到此为止
}
interface Method {
    String name();  boolean supports(Class<? extends Credential> type);
    Answer check(Credential c);                           // 依赖出错直接抛异常
}
record Login(String userId, String claimedBy) {}  interface AccountStatus { boolean usable(String userId); }
final class LoginFailed extends RuntimeException { LoginFailed() { super("登录失败"); } }

final class LoginChain {
    private static final System.Logger LOG = System.getLogger("login");
    private final List<Method> methods;
    private final AccountStatus status;

    LoginChain(List<Method> ordered, Set<Class<? extends Credential>> required, AccountStatus status) {
        this.status = Objects.requireNonNull(status);
        methods = List.copyOf(ordered);                    // 规则 1
        if (methods.isEmpty() || methods.stream().map(Method::name).distinct().count() != methods.size())
            throw new IllegalStateException("方式清单为空或重名");
        for (var type : required)
            if (methods.stream().noneMatch(m -> m.supports(type)))
                throw new IllegalStateException("没有方式认 " + type.getSimpleName());
    }

    Login login(Credential c) {
        if (c == null || c.secret() == null) {             // 规则 3
            LOG.log(System.Logger.Level.INFO, "没带凭据");   // 规则 5：这种也留痕
            throw new LoginFailed();
        }
        try {
            for (Method m : methods) {
                if (!m.supports(c.getClass())) continue;    // 规则 2
                Answer a;
                try {
                    a = Objects.requireNonNull(m.check(c));  // 规则 3：没有回答按出错算
                    // 规则 4：任何方式认出的人都再查账号状态
                    if (a instanceof Answer.Ok ok && !status.usable(ok.userId())) a = new Answer.Blocked("账号锁定或停用");
                } catch (RuntimeException e) {              // 规则 4、5：出错就停，记成故障，和口令错分开
                    LOG.log(System.Logger.Level.ERROR, m.name() + " 故障：" + e.getClass().getName());
                    throw new LoginFailed();
                }
                switch (a) {
                    case Answer.Ok ok -> { return new Login(ok.userId(), m.name()); }  // 规则 8
                    case Answer.Blocked b -> { throw stop(m, b.why()); }              // 规则 4
                    // 规则 5：对内记原因，接着问
                    case Answer.Rejected r -> LOG.log(System.Logger.Level.INFO, m.name() + "：" + r.why());
                    case Answer.NotMine n -> { }
                }
            }
            throw new LoginFailed();                        // 规则 3、5
        } finally {
            Arrays.fill(c.secret(), '\0');                  // 规则 6
        }
    }

    private static LoginFailed stop(Method m, String why) {
        LOG.log(System.Logger.Level.WARNING, m.name() + " 停止：" + why);
        return new LoginFailed();
    }
}
final class Secrets {
    static byte[] hash(char[] secret) {                     // 只适合高熵令牌；短验证码用 SmsMethod.mac，密码要用慢哈希
        var buf = StandardCharsets.UTF_8.encode(java.nio.CharBuffer.wrap(secret));
        try {
            MessageDigest d = MessageDigest.getInstance("SHA-256");
            d.update(buf.duplicate());
            return d.digest();
        } catch (NoSuchAlgorithmException e) { throw new IllegalStateException(e); }
        finally { Arrays.fill(buf.array(), (byte) 0); }
    }
    static boolean alive(Issued v, Clock clock) { return clock.instant().isBefore(v.expiresAt()); }  // 规则 8
    static String key(char[] secret) { return HexFormat.of().formatHex(hash(secret)); }
}
interface PasswordVerifier { boolean matches(char[] raw, String storedHash); String dummyHash(); }
record Account(String userId, String passwordHash, boolean locked) {}  interface Accounts { Optional<Account> byName(String name); }

final class PasswordMethod implements Method {
    private final Accounts accounts;
    private final PasswordVerifier verifier;  PasswordMethod(Accounts a, PasswordVerifier v) { accounts = a; verifier = v; }
    public String name() { return "password"; }  public boolean supports(Class<? extends Credential> t) { return t == Password.class; }
    public Answer check(Credential c) {
        Password p = (Password) c;
        Account a = accounts.byName(p.user()).orElse(null);
        // 账号不存在也算一次哈希，耗时不暴露账号是否存在
        boolean ok = verifier.matches(p.secret(), a == null ? verifier.dummyHash() : a.passwordHash());
        if (a != null && a.locked()) return new Answer.Blocked("账号锁定");
        return ok && a != null ? new Answer.Ok(a.userId()) : new Answer.Rejected("账号或密码不对");
    }
}
record Issued(String userId, byte[] hash, Instant expiresAt, int triesLeft) {}

final class SmsMethod implements Method {
    final ConcurrentHashMap<String, Issued> codes = new ConcurrentHashMap<>();  // 发码时放进来
    private final Clock clock;  private final javax.crypto.spec.SecretKeySpec key;
    SmsMethod(byte[] serverKey, Clock clock) { key = new javax.crypto.spec.SecretKeySpec(serverKey, "HmacSHA256"); this.clock = clock; }
    byte[] mac(char[] code) {                               // 规则 6：6 位码的裸哈希能全算一遍，要带服务端密钥；发码时也用它
        var buf = StandardCharsets.UTF_8.encode(java.nio.CharBuffer.wrap(code));
        try {
            var m = javax.crypto.Mac.getInstance("HmacSHA256");  m.init(key);  m.update(buf.duplicate());
            return m.doFinal();
        } catch (GeneralSecurityException e) { throw new IllegalStateException(e); }
        finally { Arrays.fill(buf.array(), (byte) 0); }
    }
    public String name() { return "sms"; }  public boolean supports(Class<? extends Credential> t) { return t == SmsCode.class; }
    public Answer check(Credential c) {
        SmsCode s = (SmsCode) c;
        String[] user = new String[1];
        codes.computeIfPresent(s.phone(), (k, v) -> {       // 规则 7：比较、计数、作废一步做完
            if (!Secrets.alive(v, clock)) return null;
            boolean same = MessageDigest.isEqual(v.hash(), mac(s.secret()));    // 规则 6
            if (same) { user[0] = v.userId(); return null; }
            return v.triesLeft() <= 1 ? null : new Issued(v.userId(), v.hash(), v.expiresAt(), v.triesLeft() - 1);
        });
        return user[0] != null ? new Answer.Ok(user[0]) : new Answer.Rejected("验证码无效");
    }
}
/** 扫码票据用完即废，接口令牌可重复用；都按哈希查。 */
final class TicketMethod implements Method {
    final ConcurrentHashMap<String, Issued> issued = new ConcurrentHashMap<>();
    private final String name;
    private final Class<? extends Credential> type;
    private final boolean oneTime;  private final Clock clock;
    TicketMethod(String n, Class<? extends Credential> t, boolean once, Clock c) { name = n; type = t; oneTime = once; clock = c; }
    public String name() { return name; }  public boolean supports(Class<? extends Credential> t) { return t == type; }
    public Answer check(Credential c) {
        String key = Secrets.key(c.secret());               // 规则 6：只存哈希
        Issued v = oneTime ? issued.remove(key) : issued.get(key);   // 规则 7
        return v != null && Secrets.alive(v, clock) ? new Answer.Ok(v.userId()) : new Answer.Rejected("票据无效");
    }
}
final class Wiring {
    // sms、qr、token 由外面建好：发码、发票据的一方要往同一批对象的表里放
    static LoginChain chain(Accounts accounts, PasswordVerifier verifier, AccountStatus status,
                            SmsMethod sms, TicketMethod qr, TicketMethod token) {
        return new LoginChain(List.of(new PasswordMethod(accounts, verifier), sms, qr, token),
                Set.of(Password.class, SmsCode.class, QrTicket.class, ApiToken.class), status);
    }
}
final class LoginEndpoint {          // 调用方
    private final LoginChain chain;
    LoginEndpoint(LoginChain chain) { this.chain = chain; }
    String handle(Credential c) {
        try { return "200 " + chain.login(c).userId(); }    // 成功后才建会话
        catch (LoginFailed e) { return "401 " + e.getMessage(); }
    }
}
```

### 边界情况

- 空输入或 null：凭证或秘密为 null 直接拒绝；手机号为 null 时查表抛异常，按依赖出错拒绝。
- 重复、重入和并发：扫码票据靠 `remove`、验证码靠 `computeIfPresent`，只成功一次；链只读。内存表只适合单实例；多实例换成数据库的带条件删除和更新。
- 失败或超时后结果不明：一律拒绝。票据已删而后续建会话失败时，让用户重新扫码。
- 数量或时间上限：验证码限尝试次数（次数由发码时给）。密码错误次数的累计和锁定、发码限流，骨架没有处理。
- 长时间运行：过期记录在使用时判，内存要另配清扫任务。密码串在 HTTP 层留下的副本清不掉。

### 和规格卡不一样的地方

- 规格卡要求出错语义全链统一。这里照本页：普通失败继续问，锁定和依赖出错停止，因为两类风险不同。分类写在链里，候选只用返回值表态。
- 规格卡把终局交给 `onNoClaim`。本页无人认领和验不过对外是同一个结果，业务代码听本页，避免泄露哪种方式可用。
