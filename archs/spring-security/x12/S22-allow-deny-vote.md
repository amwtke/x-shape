# 几条权限规则一起定放行还是拒绝（AuthorizationManagers）

[← 返回](README.md) · [规格卡](../../../shapes/S22-hook-verdict-stack.md) · 实例 [`Z02-02`](cases/Z02-02.md)，贴合；[`Z01-04`](cases/Z01-04.md)，部分

## 什么时候照它写

一个操作能不能做，要问好几条互相独立的规则，再按固定办法合成一个结论。
例子：审批一笔退款。订单归属客服可以批，客服主管可以批，被风控冻结的单谁都不能批。登录时的锁定、停用、过期检查也是这一类。
别什么时候用：要把所有不合格项列出来（用 [令牌与请求校验](S22-token-validators.md)）；层要在前后做事、决定往不往下走（用 [安全过滤链](S41-security-filter-chain.md)）。

## 框架固定的流程

每条规则给三种结果之一：同意、拒绝、没意见（返回 `null`）。「任一同意就放」这样合：

<!-- src: core/src/main/java/org/springframework/security/authorization/AuthorizationManagers.java:65-82 -->
```java
			List<AuthorizationResult> results = new ArrayList<>();
			for (AuthorizationManager<T> manager : managers) {
				AuthorizationResult result = manager.authorize(authentication, object);
				if (result == null) {
					continue;
				}
				if (result.isGranted()) {
					return result;
				}
				results.add(result);
			}
			if (results.isEmpty()) {
				return allAbstainDefaultDecision;
			}
			return new CompositeAuthorizationDecision(false, results);
		};
	}

```

「全部同意才放」反过来，第一个拒绝就停：

<!-- src: core/src/main/java/org/springframework/security/authorization/AuthorizationManagers.java:112-126 -->
```java
			List<AuthorizationResult> results = new ArrayList<>();
			for (AuthorizationManager<T> manager : managers) {
				AuthorizationResult result = manager.authorize(authentication, object);
				if (result == null) {
					continue;
				}
				if (!result.isGranted()) {
					return result;
				}
				results.add(result);
			}
			if (results.isEmpty()) {
				return allAbstainDefaultDecision;
			}
			return new CompositeAuthorizationDecision(true, results);
```

读法：

- 「没意见」被跳过，不算同意，也不算拒绝。
- 全都没意见（清单为空也走这里）时返回事先给的默认结论。不指定时，「任一」默认拒绝，「全部」默认**放行**。
- 「任一」里某条说了拒绝，后面一条说同意，结果是同意。一票否决的规则放进这种组合就失效了。

取反也要小心。没意见取反后还是没意见：

<!-- src: core/src/main/java/org/springframework/security/authorization/AuthorizationManagers.java:141-146 -->
```java
			AuthorizationResult result = manager.authorize(authentication, object);
			if (result == null) {
				return null;
			}
			return new NotAuthorizationDecision(result);
		};
```

请求检查点只在「有结论且不同意」时拦人，没有结论就过去了：

<!-- src: web/src/main/java/org/springframework/security/web/access/intercept/AuthorizationFilter.java:96-100 -->
```java
			AuthorizationResult result = this.authorizationManager.authorize(this::getAuthentication, request);
			this.eventPublisher.publishAuthorizationEvent(this::getAuthentication, request, result);
			if (result != null && !result.isGranted()) {
				throw new AuthorizationDeniedException("Access Denied", result);
			}
```

账号状态是另一个固定检查点。默认在比对密码**之前**查：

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

不知道密码的人也会走到这个异常。异常类型和话术区分得出「锁定」「停用」「过期」，原样返回给前端就等于告诉对方这个账号存在。

## 实现者写什么

权限规则实现 `AuthorizationManager`，用 `anyOf`、`allOf`、`not` 拼起来。账号状态检查实现 `UserDetailsChecker.check`，不过就抛异常。装法是整个替换：

<!-- src: core/src/main/java/org/springframework/security/authentication/dao/AbstractUserDetailsAuthenticationProvider.java:334-336 -->
```java
	public void setPreAuthenticationChecks(UserDetailsChecker preAuthenticationChecks) {
		this.preAuthenticationChecks = preAuthenticationChecks;
	}
```

默认的认证前检查一个类里管着锁定、停用、账号过期三项。换上自己的检查器，这三项就不再查了；要保留得自己在里面再调一遍。密码过期在认证后的另一个位置查，同样是整个替换。

## 写错了谁来拦

- 类型由编译器管。条件规则缺了必填分支，构造时抛错。
- 全部没意见、清单为空、换掉检查器后少了哪项，都没有启动检查。

## 照着写

### 规则

1. 规则返回三种值：同意、拒绝、没意见。全都没意见（含清单为空）按拒绝。检查：拿一个谁都不认的操作人，结果是拒绝。
2. 能一票否决的规则单独放在否决组，不混进「任一同意」组。检查：主管批一笔冻结单，结果是拒绝。
3. 合并方式在装配处写明，放行规则清单为空时启动失败。检查：传空清单，构造抛错。
4. 被问到的任一规则抛异常或返回 `null`，整个结论就是拒绝，别的规则同意也不算，日志记规则名。检查：一条放行规则抛错、后面另一条同意，退款仍没批。
5. 对外只回一句固定的话，是哪条规则拒的只进日志。检查：返回类型里没有规则名和原因。
6. 登录时先核对密码再查账号状态；账号不存在也跑一次核对；几种失败对外完全一样。检查：不存在、密码错、已锁定，响应相同。
7. 账号状态检查只能追加，不能整体替换内置项；每种登录方式都过同一套。检查：没有「换掉检查器」的方法。
8. 放行之后改数据用带条件的更新，一步完成。检查：同一笔退款并发审批，只有一次成功。

### 骨架

示意，已编译，未运行（Java 21）。第一块是操作鉴权。

<!-- skel -->
```java
import java.util.*;

record Actor(String userId, Set<String> roles) {}

record Refund(String id, String ownerId, boolean frozen) {}

// 规则 1：三种值
enum Vote { GRANT, DENY, ABSTAIN }

// ALL_GRANT：每条放行规则都要明确同意，没意见也算没过
enum Mode { ANY_GRANT, ALL_GRANT }

interface Rule {
    Vote vote(Actor actor, Refund refund);
}

record NamedRule(String name, Rule rule) {}

record Decision(boolean allowed, String decidedBy) {}

final class RefundPolicy {
    private final List<NamedRule> vetoes;
    private final List<NamedRule> grants;
    private final Mode mode;

    RefundPolicy(List<NamedRule> vetoes, List<NamedRule> grants, Mode mode) {
        this.vetoes = List.copyOf(vetoes);
        this.grants = List.copyOf(grants);
        // 规则 3：合并方式必填，放行清单不许为空
        this.mode = Objects.requireNonNull(mode);
        if (this.grants.isEmpty()) throw new IllegalStateException("没有任何放行规则");
    }

    Decision decide(Actor actor, Refund refund) {
        // 规则 2：否决组先问，任一拒绝即停
        for (NamedRule r : vetoes) {
            Vote v = ask(r, actor, refund);
            // 规则 4：出错（null）整个拒绝
            if (v == null || v == Vote.DENY) return new Decision(false, r.name());
        }
        String grantedBy = null;
        for (NamedRule r : grants) {
            Vote v = ask(r, actor, refund);
            if (v == null) return new Decision(false, r.name());
            if (v == Vote.GRANT) {
                grantedBy = r.name();
                if (mode == Mode.ANY_GRANT) break;
            } else if (mode == Mode.ALL_GRANT) {
                return new Decision(false, r.name());
            }
        }
        // 规则 1：没有任何一条同意就拒绝
        return grantedBy != null ? new Decision(true, grantedBy) : new Decision(false, "(无人同意)");
    }

    /** 出错返回 null，调用处整个拒绝。 */
    private Vote ask(NamedRule r, Actor actor, Refund refund) {
        try {
            // 规则 4：null 当异常
            return Objects.requireNonNull(r.rule().vote(actor, refund));
        } catch (RuntimeException ex) {
            System.err.println("规则 " + r.name() + " 出错，退款 " + refund.id() + ": " + ex);
            return null;
        }
    }
}

interface RefundStore {
    Optional<Refund> find(String id);

    // 只有还是待审批、且没被冻结时才改，返回是否改到
    boolean approveIfPending(String id, String approver);
}

final class RefundService {
    private final RefundPolicy policy;
    private final RefundStore store;

    RefundService(RefundStore store) {
        this.store = store;
        // 规则 2、3：装配处写清谁能否决、谁能放行、怎么合
        this.policy = new RefundPolicy(
                List.of(new NamedRule("frozen", (a, r) -> r.frozen() ? Vote.DENY : Vote.ABSTAIN)),
                List.of(new NamedRule("owner", (a, r) -> a.userId().equals(r.ownerId()) ? Vote.GRANT : Vote.ABSTAIN),
                        new NamedRule("lead", (a, r) -> a.roles().contains("LEAD") ? Vote.GRANT : Vote.ABSTAIN)),
                Mode.ANY_GRANT);
    }

    /** 返回给前端的话。 */
    String approve(Actor actor, String refundId) {
        Optional<Refund> refund = store.find(refundId);
        // 规则 5：单子不存在和无权，对外一样
        if (refund.isEmpty()) return "无法审批";
        Decision d = policy.decide(actor, refund.get());
        if (!d.allowed()) {
            // 规则 5：原因只进日志
            System.out.println("拒绝审批 " + refundId + " 操作人 " + actor.userId() + " 规则 " + d.decidedBy());
            return "无法审批";
        }
        // 规则 8：带条件更新
        return store.approveIfPending(refundId, actor.userId()) ? "已批准" : "无法审批";
    }
}
```

第二块是登录时的账号状态检查。

<!-- skel -->
```java
import java.time.Clock;
import java.time.Instant;
import java.util.*;

record Account(String id, String passwordHash, boolean locked, boolean disabled, Instant expiresAt) {
    // 哈希不许跟着对象进日志
    @Override public String toString() { return "Account[id=" + id + "]"; }
}

interface AccountCheck {
    Optional<String> reject(Account account, Instant now);
}

final class AccountChecks {
    private final List<AccountCheck> checks = new ArrayList<>();
    private final Clock clock;

    AccountChecks(Clock clock, List<AccountCheck> extra) {
        this.clock = clock;
        // 规则 7：内置项固定在清单里，扩展只能追加
        checks.add((a, now) -> a.locked() ? Optional.of("locked") : Optional.empty());
        checks.add((a, now) -> a.disabled() ? Optional.of("disabled") : Optional.empty());
        checks.add((a, now) -> a.expiresAt() != null && !now.isBefore(a.expiresAt())
                ? Optional.of("expired") : Optional.empty());
        checks.addAll(extra);
    }

    Optional<String> firstRejection(Account account) {
        Instant now = clock.instant();
        for (AccountCheck c : checks) {
            Optional<String> reason;
            try {
                reason = Objects.requireNonNull(c.reject(account, now));
            } catch (RuntimeException ex) {
                // 规则 4：出错按拒绝
                reason = Optional.of("check-error");
            }
            if (reason.isPresent()) return reason;
        }
        return Optional.empty();
    }
}

interface Accounts {
    Optional<Account> byName(String name);
}

interface PasswordHasher {
    boolean matches(String raw, String hash);
}

final class LoginService {
    private final Accounts accounts;
    private final PasswordHasher hasher;
    private final AccountChecks checks;
    private final String dummyHash;

    LoginService(Accounts accounts, PasswordHasher hasher, AccountChecks checks, String dummyHash) {
        this.accounts = accounts;
        this.hasher = hasher;
        this.checks = checks;
        this.dummyHash = Objects.requireNonNull(dummyHash);
    }

    /** 失败一律返回空，调用方回同一句「账号或密码错误」。 */
    Optional<String> byPassword(String name, String raw) {
        Optional<Account> account = accounts.byName(name);
        // 规则 6：账号不存在也跑一次核对，耗时接近
        boolean ok = hasher.matches(raw, account.map(Account::passwordHash).orElse(dummyHash));
        // 没设过密码的账号（如只用第三方登录）核对的是占位哈希，对上了也不算
        if (account.isEmpty() || account.get().passwordHash() == null || !ok) return Optional.empty();
        return afterCredential(account.get());
    }

    // 规则 7：短信链接、记住我等登录方式验完凭据后也走这里
    Optional<String> afterCredential(Account account) {
        // 规则 6：密码对了才查状态，对外仍是同一种失败
        Optional<String> reason = checks.firstRejection(account);
        if (reason.isPresent()) {
            // 规则 5：原因只进日志
            System.out.println("账号 " + account.id() + " 登录被拒: " + reason.get());
            return Optional.empty();
        }
        return Optional.of(account.id());
    }
}
```

### 边界情况

- 空输入或 null：放行清单为空启动失败；否决清单可以为空。操作人为空应在认证层就拦掉，骨架没有处理。
- 重复或重入：重复审批靠 `approveIfPending` 返回 `false`。
- 并发：清单装配后不变；判断和改数据之间单子可能被冻结，所以 `approveIfPending` 的更新条件里要带「未冻结」，它的实现要自己写。
- 全部同意的写法：框架的 `allOf` 跳过没意见的规则，骨架的 `ALL_GRANT` 要每条都明确同意。
- 失败或超时：被问到的规则抛错，整个拒绝；「任一同意」在第一个同意处就停，后面的规则不问。查外部的规则要自己设超时。
- 数量上限：规则很多时顺序查，耗时相加。
- 列表结果里去掉无权看的记录：优先在查询条件里限定；只能事后过滤时，对每条记录调同一个判断，只留放行的。骨架没有处理。
- 账号被锁定后仍会做密码核对，但对外结果不变，猜的人看不出猜对没有。限次见限流页，骨架没有处理。
- 用户确实需要知道「账号被停用」时，只在密码核对通过后单独提示。

### 和规格卡不一样的地方

- 规格卡的合并例子是首个否决即止或取最严。本页多了「任一同意」这种合法组合，并要求否决组单独放。合并方式写明一次，这条**听规格卡**；分两组**照本页**（规则 2）：「任一同意」组里一条同意就定了结果，一票否决要单独先问。
- 规格卡说「没意见」不参与合并。本页的 `ALL_GRANT` 把放行规则的 `ABSTAIN` 算作没过。这一种**照本页**：它要的是每条都明确同意，结果只会更严。
- 规格卡 R11、硬规则 10 要求空栈缺省和全员没意见的结论分开写在声明里，决定放不放行的两项都填拒绝。本页不做这两个字段，规则 1 写明全都没意见（含清单为空）按拒绝，代码里固定。**照本页**：结果就是规格卡最严的那一档，不开放配置，也就没有放宽的口子。
