# 一次登录从头到尾的固定步骤（AbstractUserDetailsAuthenticationProvider）

[← 返回](README.md) · [规格卡](../../../shapes/examples/P01-myluncher.md) · 实例 [`Z01-03`](cases/Z01-03.md)，部分 · [`Z12-12`](cases/Z12-12.md)，部分 · [`Z12-05`](cases/Z12-05.md)，部分

## 什么时候照它写

登录方式有好几种（口令、短信验证码、第三方回调），但「查人、查账号状态、比凭据、换会话号、记状态、通知」这条主线必须一样。
业务例子：支付后台的运营登录，先有口令登录，后来加短信验证码登录。
别用：只是某个接口要带令牌访问，改看[带令牌的请求怎么验](P01-token-verify-flow.md)。

## 框架固定的流程

认证分两层。里层管「这个人对不对」：先查缓存，没有再查库，然后查状态、比口令、再查状态。

<!-- src: core/src/main/java/org/springframework/security/authentication/dao/AbstractUserDetailsAuthenticationProvider.java:139-179 -->
```java
String username = determineUsername(authentication);
boolean cacheWasUsed = true;
UserDetails user = this.userCache.getUserFromCache(username);
if (user == null) {
	cacheWasUsed = false;
	try {
		user = retrieveUser(username, (UsernamePasswordAuthenticationToken) authentication);
	}
	catch (UsernameNotFoundException ex) {
		this.logger.debug(LogMessage.format("Failed to find user '%s'", username));
		String message = this.messages.getMessage("AbstractUserDetailsAuthenticationProvider.badCredentials",
				"Bad credentials");
		if (!this.hideUserNotFoundExceptions) {
			throw ex;
		}
		throw new BadCredentialsException(message, ex);
	}
	Assert.notNull(user, "retrieveUser returned null - a violation of the interface contract");
}
try {
	performPreCheck(user, (UsernamePasswordAuthenticationToken) authentication);
}
catch (AuthenticationException ex) {
	if (!cacheWasUsed) {
		throw ex;
	}
	// There was a problem, so try again after checking
	// we're using latest data (i.e. not from the cache)
	cacheWasUsed = false;
	user = retrieveUser(username, (UsernamePasswordAuthenticationToken) authentication);
	performPreCheck(user, (UsernamePasswordAuthenticationToken) authentication);
}
this.postAuthenticationChecks.check(user);
if (!cacheWasUsed) {
	this.userCache.putUserInCache(user);
}
Object principalToReturn = user;
if (this.forcePrincipalAsString) {
	principalToReturn = user.getUsername();
}
return createSuccessAuthentication(principalToReturn, authentication, user);
```

- 查无此人默认改报「口令错误」，单看这一处外面分不出账号存不存在。
- 缓存里拿到的旧数据让前置检查或口令比对失败时，重查库再查一遍。比口令藏在 `performPreCheck` 末尾。账号锁定或停用时，默认仍照比一次口令再抛状态异常，免得耗时上看出账号状态：

<!-- src: core/src/main/java/org/springframework/security/authentication/dao/AbstractUserDetailsAuthenticationProvider.java:182-199 -->
```java
private void performPreCheck(UserDetails user, UsernamePasswordAuthenticationToken authentication) {
	try {
		this.preAuthenticationChecks.check(user);
	}
	catch (AuthenticationException ex) {
		if (!this.alwaysPerformAdditionalChecksOnUser) {
			throw ex;
		}
		try {
			additionalAuthenticationChecks(user, authentication);
		}
		catch (AuthenticationException ignored) {
			// preserve the original failed check
		}
		throw ex;
	}
	additionalAuthenticationChecks(user, authentication);
}
```

查无此人也要花同样的时间：拿一个事先算好的假哈希比一次。

<!-- src: core/src/main/java/org/springframework/security/authentication/dao/DaoAuthenticationProvider.java:146-158 -->
```java
private void prepareTimingAttackProtection() {
	if (this.userNotFoundEncodedPassword == null) {
		this.userNotFoundEncodedPassword = this.passwordEncoder.get().encode(USER_NOT_FOUND_PASSWORD);
	}
}

private void mitigateAgainstTimingAttack(UsernamePasswordAuthenticationToken authentication) {
	if (authentication.getCredentials() != null) {
		Assert.notNull(this.userNotFoundEncodedPassword, "userNotFoundEncodedPassword cannot be null");
		String presentedPassword = authentication.getCredentials().toString();
		this.passwordEncoder.get().matches(presentedPassword, this.userNotFoundEncodedPassword);
	}
}
```
步骤先后的含义：

- **前置检查**（锁定、停用、账号过期）在比口令前就有结论，这时对方还没证明自己是本人，原因不能告诉对方；直接返回、省掉比对，耗时也会暴露状态。框架抛给失败处理器的仍是 `LockedException`、`DisabledException` 这几类（口令输错也一样），默认登录页只显示笼统提示；自己按异常类型回话，就能让人试出账号存在。
- **后置检查**（口令过期）在比对通过之后，对方已证明知道口令，才可以说「请改密码」。

外层过滤器管「认过之后做什么」：换会话号，再建上下文、存起来、记住我、发事件、交成功处理器。认证异常分内部错误和普通失败，都走同一个失败出口。

<!-- src: web/src/main/java/org/springframework/security/web/authentication/AbstractAuthenticationProcessingFilter.java:276-290 -->
```java
	this.sessionStrategy.onAuthentication(authenticationResult, request, response);
	// Authentication success
	if (this.continueChainBeforeSuccessfulAuthentication) {
		chain.doFilter(request, response);
	}
	successfulAuthentication(request, response, chain, authenticationResult);
}
catch (InternalAuthenticationServiceException failed) {
	this.logger.error("An internal error occurred while trying to authenticate the user.", failed);
	unsuccessfulAuthentication(request, response, failed);
}
catch (AuthenticationException ex) {
	// Authentication failed
	unsuccessfulAuthentication(request, response, ex);
}
```

失败出口（`AbstractAuthenticationProcessingFilter.java:420-428`）固定先清上下文，再通知记住我和失败处理器。清的是本次请求线程上的上下文，这里没有删会话里已经存着的登录状态。

## 实现者写什么

- 里层：子类实现 `retrieveUser`（取人）和 `additionalAuthenticationChecks`（比凭据）；前置、后置检查器可整个换掉。
- 外层：子类覆盖 `attemptAuthentication` 或给一个转换器（取凭据），会话策略、上下文仓库、成功与失败处理器换对象。
- 里层主线 `authenticate` 没有声明 `final`，靠约定不改；过滤器里串主线的方法是 `private`（公开的那个 `doFilter` 没有声明 `final`）。

框架的坑：

- 过滤器的会话策略缺省什么都不做，换会话号靠装配时设上。自己写时不能指望默认值。
- 换掉前置检查器就丢了默认的锁定、停用检查，框架不会提醒。
- 状态检查不会自动跟到别的登录方式上。一次性令牌登录（`OneTimeTokenAuthenticationProvider`）缺省什么都不查，源码注释写明要拒绝锁定、停用账号得自己 `setUserDetailsChecker(new AccountStatusUserDetailsChecker())`。
- 请求链最外层 `FilterChainProxy` 在没有任何链匹配时直接放行，只过防火墙。要自己留一条兜底的拒绝规则。

## 写错了谁来拦

抽象方法不实现编不过。装配时只查几个组件非空。`retrieveUser` 返回 null 会被断言拦下。没换会话号、状态检查漏掉、失败时没清身份，都没有东西拦。
最外层的兜底是 `FilterChainProxy.java:207-210`：请求不论成败，出去时清掉线程上的身份。

## 照着写

### 规则

1. 主线方法声明为 `final`，各登录方式只填「方式名」和「核对凭据」；状态检查、换会话号、写登录状态都写在主线里，验证码、一次性链接也走同一份。检查：子类里改不了顺序，也跳不过任何一步。
2. 查无此人也做一次同样代价的比对，再报失败。检查：不存在的账号也调了一次哈希比对。
3. 锁定、停用的账号照样比对，对外只说「登录失败」；口令过期只在比对通过后才告诉本人。检查：锁定账号输错口令和输对口令，回话一样。
4. 比哈希用 `MessageDigest.isEqual`；口令、验证码、哈希不进日志和异常消息。检查：搜日志语句里没有这几个值。
5. 对外失败只有一种回话，内部审计记具体原因。存储故障单独抛，既不算口令错，也不放行。没有流程认领的登录方式直接拒绝。检查：停掉账号库，拿到的是系统错误而不是登录结果。
6. 成功后先换会话号（旧号立即作废），再把身份写到新号上。检查：登录前后会话号不同，拿旧号查不到身份。
7. 进了主线以后，任何失败分支（含异常）都清掉当前会话上的身份；入口就拒掉的请求没进主线，不动会话。检查：已登录状态下再登录失败，身份没了。
8. 审计、通知等附带动作抛错只记录、不改结果；成功和失败都记审计，通知放在登录状态写好之后。检查：让审计和通知抛错，成功仍成功、失败仍是「登录失败」。

### 骨架

示意，已编译，未运行（Java 21）。

<!-- skel -->
```java
import java.security.MessageDigest;
import java.util.*;
record Account(String id, String name, byte[] passwordHash, boolean locked, boolean disabled, boolean passwordExpired) { }
record Credential(String kind, String name, char[] secret) { }
record LoginResult(boolean ok, String sessionId, String message) {
    static LoginResult failed(String message) { return new LoginResult(false, null, message); } }
interface Accounts { Optional<Account> find(String name); }            // 库故障就抛异常
interface Hasher { byte[] hash(char[] raw, byte[] likeStored); byte[] dummy(); }
interface SmsCodes { boolean consume(String accountId, char[] code); } // 原子：对了才删，返回是否删到
interface Sessions {
    String rotate(String oldId);                 // 作废旧号、发新号，一步完成
    void bind(String id, String accountId);
    void unbind(String id);
}
interface Audit { void record(String name, String reason); }   // 写内部审计表
interface LoginListener { void loggedIn(String accountId); }
abstract class LoginFlow {
    private final Accounts accounts;
    private final Sessions sessions;
    private final Audit audit;
    private final List<LoginListener> listeners;
    LoginFlow(Accounts accounts, Sessions sessions, Audit audit, List<LoginListener> listeners) {
        this.accounts = accounts; this.sessions = sessions; this.audit = audit;
        this.listeners = List.copyOf(listeners);
    }
    abstract String kind();
    /** account 为 null 表示查无此人，也要花同样代价比一次再返回 false。 */
    abstract boolean verify(Account account, Credential c);
    // 规则 1：顺序只在这里
    final LoginResult login(String sessionId, Credential c) {
        boolean ok = false;
        String live = sessionId;
        RuntimeException failure = null;
        try {
            Account a = accounts.find(c.name()).orElse(null);
            // 规则 2、3：不管账号在不在、锁没锁，都先比对
            boolean matched = verify(a, c);
            String reason = a == null ? "无此账号" : a.locked() ? "锁定" : a.disabled() ? "停用"
                    : !matched ? "凭据错" : null;
            // 规则 5：对外统一，对内记原因
            if (reason != null) return reject(c.name(), reason, "登录失败");
            if (a.passwordExpired()) return reject(c.name(), "口令过期", "口令已过期，请重置");
            // 规则 6：先换号再写身份
            String fresh = sessions.rotate(sessionId);
            live = fresh;
            sessions.bind(fresh, a.id());
            ok = true;
            note(a.name(), "成功");               // 规则 8
            notifyListeners(a);
            return new LoginResult(true, fresh, "ok");
        } catch (RuntimeException e) { failure = e; throw e; }
        finally {
            // 规则 7：失败和异常都清身份，清理再失败也不盖掉原异常
            if (!ok) {
                try { sessions.unbind(live); }
                catch (RuntimeException e) { if (failure == null) throw e; failure.addSuppressed(e); }
            }
        }
    }
    private LoginResult reject(String name, String reason, String message) {
        note(name, reason);
        return LoginResult.failed(message);
    }
    private void note(String name, String reason) {
        // 规则 8：审计写不进不改结果
        try { audit.record(name, reason); }
        catch (Throwable down) { System.getLogger("login").log(System.Logger.Level.ERROR, "审计写不进 " + down.getClass().getName()); }
    }
    private void notifyListeners(Account a) {
        for (LoginListener l : listeners) {
            // 规则 8：附带动作失败只记录
            try { l.loggedIn(a.id()); }
            catch (Throwable e) { note(a.name(), "通知失败 " + e.getClass().getSimpleName()); }
        }
    }
}
final class PasswordFlow extends LoginFlow {
    private final Hasher hasher;
    PasswordFlow(Accounts a, Sessions s, Audit u, List<LoginListener> l, Hasher hasher) {
        super(a, s, u, l); this.hasher = hasher; }
    String kind() { return "password"; }
    boolean verify(Account account, Credential c) {
        // 规则 2：查无此人用假哈希
        byte[] stored = account == null ? hasher.dummy() : account.passwordHash();
        // 规则 4：固定耗时比较
        boolean same = MessageDigest.isEqual(hasher.hash(c.secret(), stored), stored);
        return account != null && same;
    }
}
final class SmsFlow extends LoginFlow {
    private final SmsCodes codes;
    SmsFlow(Accounts a, Sessions s, Audit u, List<LoginListener> l, SmsCodes codes) {
        super(a, s, u, l); this.codes = codes; }
    String kind() { return "sms"; }
    boolean verify(Account account, Credential c) {
        // 规则 2：查无此人也走一次作废查询
        boolean used = codes.consume(account == null ? "-" : account.id(), c.secret());
        return account != null && used;
    }
}
final class LoginEndpoint {
    private final Map<String, LoginFlow> flows = new HashMap<>();
    LoginEndpoint(List<LoginFlow> all) {
        for (LoginFlow f : all) {
            if (flows.put(f.kind(), f) != null) throw new IllegalStateException("登录方式重复: " + f.kind());
        }
        if (flows.isEmpty()) throw new IllegalStateException("没有任何登录方式");
    }
    LoginResult handle(String sessionId, Credential c) {
        if (c == null || c.name() == null || c.secret() == null || sessionId == null) return LoginResult.failed("登录失败");
        LoginFlow f = flows.get(c.kind());
        // 规则 5：没人认领就拒绝
        if (f == null) return LoginResult.failed("登录失败");
        try { return f.login(sessionId, c); }
        finally { Arrays.fill(c.secret(), '\0'); }
    }
}
```

### 边界情况

- 空输入或 null：账号名、凭据、会话号缺一样直接拒绝。
- 重复或重入：同一请求重放会再走一遍；短信码靠 `consume` 原子作废，只成功一次。
- 并发：流程对象无状态。同账号并发登录各拿各的会话号；要限制在线数另看限登录数的写法。
- 失败或超时后结果不明：账号库、会话库抛错向上抛，不当作口令错；换号后 `bind` 失败时清的是新号，用户重新登录。
- 数量或时间上限：骨架没有限制尝试次数，业务里要按账号和来源做计数限速。短信验证码只有几位，不限次数能被穷举，上线前必须加：`SmsCodes` 照 [只认一次的验证码](../x8/NEW-one-time-token.md) 实现，那页已带错误次数和发送次数；登录限速照 [一段时间内最多几次](../../own/x13/NEW-rate-limit.md)。
- 长时间运行：不涉及：每次登录是一个短请求。

### 和规格卡不一样的地方

- 规格卡的步骤是清单里按优先级挂的类。这里听本页：安全主线写死在 `final` 方法里，不能被别的模块插队或按忽略清单跳过。
- 规格卡遇到异常记进上下文后中止。这里照本页补两点：失败要清身份，对外回话统一。框架的失败出口只清线程上的上下文，业务代码照规则 7 连会话上的一起清。
- 通知失败不中止流程。这是附带动作，业务代码听本页；一条都不许丢的通知改用先记意图再发。
