# 一次操作要同时满足几个条件（AllRequiredFactorsAuthorizationManager）

[← 返回](README.md) · [构形页](../../../shapes/X03-table-driven.md) · 实例 [`Z02-04`](cases/Z02-04.md)，贴合；[`Z02-05`](cases/Z02-05.md)，部分 · [直接看「照着写」](#照着写)

## 什么时候照它写

「大额提现要一天内输过密码、五分钟内做过短信验证」「开了二次验证的账号还要动态口令」：条件要全部满足，缺哪几项一次说全。
业务例子：钱包提现前的认证检查。
别什么时候用：按地址或条件挑一行给结论，用 [权限表](S23-access-rule-table.md)；「经理包含员工」，用 [角色层级](NEW-role-hierarchy.md)。

## 框架固定的流程

清单每一行都查，缺项全部收集，一项没缺才放行：

<!-- src: core/src/main/java/org/springframework/security/authorization/AllRequiredFactorsAuthorizationManager.java:105-114 -->
```java
@Override
public FactorAuthorizationDecision authorize(Supplier<? extends @Nullable Authentication> authentication,
		T object) {
	List<GrantedAuthority> currentFactorAuthorities = getFactorGrantedAuthorities(authentication.get());
	List<RequiredFactorError> factorErrors = this.requiredFactors.stream()
		.map((factor) -> requiredFactorError(factor, currentFactorAuthorities))
		.filter(Objects::nonNull)
		.toList();
	return new FactorAuthorizationDecision(factorErrors);
}
```

有时限的项只认带签发时间的权限对象；同名的有多个时取**第一个**的时间；比对用原始权限名，不展开角色层级：

<!-- src: core/src/main/java/org/springframework/security/authorization/AllRequiredFactorsAuthorizationManager.java:123-148 -->
```java
private @Nullable RequiredFactorError requiredFactorError(RequiredFactor requiredFactor,
		List<GrantedAuthority> currentFactors) {
	Optional<GrantedAuthority> matchingAuthority = currentFactors.stream()
		.filter((authority) -> Objects.equals(authority.getAuthority(), requiredFactor.getAuthority()))
		.findFirst();
	if (!matchingAuthority.isPresent()) {
		return RequiredFactorError.createMissing(requiredFactor);
	}
	return matchingAuthority.map((authority) -> {
		if (requiredFactor.getValidDuration() == null) {
			// granted (only requires authority to match)
			return null;
		}
		else if (authority instanceof FactorGrantedAuthority factorAuthority) {
			Instant now = this.clock.instant();
			Instant expiresAt = factorAuthority.getIssuedAt().plus(requiredFactor.getValidDuration());
			if (now.isBefore(expiresAt)) {
				// granted
				return null;
			}
		}

		// denied (expired or no issuedAt to compare)
		return RequiredFactorError.createExpired(requiredFactor);
	}).orElse(null);
}
```

没登录当作一项都没有：

<!-- src: core/src/main/java/org/springframework/security/authorization/AllRequiredFactorsAuthorizationManager.java:159-167 -->
```java
private List<GrantedAuthority> getFactorGrantedAuthorities(@Nullable Authentication authentication) {
	if (authentication == null || !authentication.isAuthenticated()) {
		return Collections.emptyList();
	}
	// @formatter:off
	return authentication.getAuthorities().stream()
		.collect(Collectors.toList());
	// @formatter:on
}
```

按账号追加的要求是另一个裁决器：查出这个账号的追加名单（只有权限名，没有时限），名单为空（包括身份为 null）**直接放行**，所以它只能叠在别的检查之上：

<!-- src: core/src/main/java/org/springframework/security/authorization/RequiredAuthoritiesAuthorizationManager.java:51-60 -->
```java
public @Nullable AuthorizationResult authorize(Supplier<? extends @Nullable Authentication> authentication,
		T object) {
	List<String> authorities = findAuthorities(authentication.get());
	if (authorities.isEmpty()) {
		return new AuthorizationDecision(true);
	}
	AllAuthoritiesAuthorizationManager<T> delegate = AllAuthoritiesAuthorizationManager
		.hasAllAuthorities(authorities);
	return delegate.authorize(authentication, object);
}
```

## 实现者写什么

用 builder 逐条加「权限名 + 可选时限」；追加名单实现一个按用户名查的仓库。清单为空在构建时抛异常。

## 写错了谁来拦

- 启动时：清单为空。
- 静默：权限名写错，永远缺这一项；有时限的项配了不带签发时间的权限对象，永远算过期。
- 追加名单按用户名查，名单里没有这个人就什么都不要求。

## 照着写

### 规则

1. 清单非空，条件名来自固定的枚举。检查：写错名字编译不过。
2. 逐项全查，缺项和过期项全部收齐，不在第一项失败处返回。检查：两项都缺，返回两条。
3. 没有缺项才放行；没有身份算全缺；读证据或追加名单出错就拒绝。检查：让名单查询抛错，操作不执行。
4. 时效用注入的 `Clock` 在使用时判；同一项有多份证据取最新的；没有时间或时间在未来都不算。检查：拨过时限后被拒。
5. 按账号追加的要求只能加不能减，同一项取更短的时限。检查：追加名单里写更长时限，实际仍按基础清单。
6. 用哪张清单由服务端按操作和数据决定，不听客户端传的标志。检查：请求里没有「免验证」一类参数。
7. 缺哪几项只告诉已登录的本人；没登录只回「请登录」。检查：匿名调用的响应里没有条件名。
8. 检查紧贴在执行动作之前的同一处，通过了才执行。检查：没有绕过检查直接调打款的路径。

### 骨架

示意，已编译，未运行（Java 21）。

<!-- skel -->
```java
import java.time.*;
import java.util.*;

enum Factor { PASSWORD, SMS_CODE, TOTP }   // 规则 1
record Requirement(Factor factor, Duration maxAge) {
    Requirement {
        Objects.requireNonNull(factor);
        if (maxAge == null || maxAge.isZero() || maxAge.isNegative()) throw new IllegalArgumentException("时限要为正");
    }
}
record Proof(Factor factor, Instant verifiedAt) {}
record Session(String userId, List<Proof> proofs) {}
record Missing(Factor factor, boolean expired) {}

interface ExtraRequirements { List<Requirement> of(String userId); }   // 没有追加返回空表；查不到要抛异常

final class Checklist {
    private final List<Requirement> base;
    private final ExtraRequirements extra;
    private final Clock clock;

    Checklist(List<Requirement> base, ExtraRequirements extra, Clock clock) {
        // 规则 1：空清单启动就失败
        if (base.isEmpty()) throw new IllegalStateException("清单为空");
        this.base = List.copyOf(base);
        this.extra = Objects.requireNonNull(extra);
        this.clock = Objects.requireNonNull(clock);
    }

    List<Missing> missing(Session s) {
        Map<Factor, Duration> need = new EnumMap<>(Factor.class);
        base.forEach(r -> need.merge(r.factor(), r.maxAge(), Checklist::shorter));
        // 规则 3：没有身份，清单上全算缺
        if (s == null || s.userId() == null)
            return need.keySet().stream().map(f -> new Missing(f, false)).toList();
        // 规则 3：这里抛异常就一路抛出去，动作不执行
        // 规则 5：只并入，时限取短
        extra.of(s.userId()).forEach(r -> need.merge(r.factor(), r.maxAge(), Checklist::shorter));
        Instant now = clock.instant();
        List<Missing> out = new ArrayList<>();
        // 规则 2：逐项全查
        need.forEach((factor, maxAge) -> {
            // 规则 4：取最新一份；没时间的、未来的不算
            Optional<Instant> latest = s.proofs().stream()
                    .filter(p -> p.factor() == factor && p.verifiedAt() != null && !p.verifiedAt().isAfter(now))
                    .map(Proof::verifiedAt).max(Comparator.naturalOrder());
            if (latest.isEmpty()) out.add(new Missing(factor, false));
            else if (!now.isBefore(latest.get().plus(maxAge))) out.add(new Missing(factor, true));
        });
        return out;
    }

    private static Duration shorter(Duration a, Duration b) { return a.compareTo(b) <= 0 ? a : b; }
}

final class StepUpRequired extends RuntimeException {
    final List<Missing> missing;
    StepUpRequired(List<Missing> missing) { super("需要补充认证"); this.missing = List.copyOf(missing); }
}

interface Payouts { void pay(String userId, long cents, String requestId); }   // 按 requestId 幂等

final class WithdrawService {   // 调用方
    private final Checklist small;
    private final Checklist large;
    private final Payouts payouts;

    WithdrawService(ExtraRequirements extra, Clock clock, Payouts payouts) {   // 装配
        small = new Checklist(List.of(new Requirement(Factor.PASSWORD, Duration.ofDays(1))), extra, clock);
        large = new Checklist(List.of(new Requirement(Factor.PASSWORD, Duration.ofDays(1)),
                new Requirement(Factor.SMS_CODE, Duration.ofMinutes(5))), extra, clock);
        this.payouts = payouts;
    }

    void withdraw(Session session, long cents, String requestId) {
        // 规则 7：没登录不透露清单
        if (session == null || session.userId() == null) throw new SecurityException("请登录");
        if (cents <= 0) throw new IllegalArgumentException("金额不对");
        if (requestId == null || requestId.isBlank()) throw new IllegalArgumentException("缺请求编号");
        // 规则 6：服务端按金额选清单
        List<Missing> gaps = (cents >= 500_000 ? large : small).missing(session);
        if (!gaps.isEmpty()) throw new StepUpRequired(gaps);   // 规则 3、规则 7
        payouts.pay(session.userId(), cents, requestId);       // 规则 8
    }
}
```

### 边界情况

- 空输入或 null：没登录直接拒绝；证据列表为空则全部记缺。
- 重复或重入：同一 `requestId` 由打款侧幂等。时限内的一次验证可以用在多笔上；要「一次验证只能用一笔」时，证据要按编号一步认领作废，骨架没有处理。
- 并发：清单只读；拆成多笔小额绕过大额清单要靠累计额度，骨架没有处理。
- 失败或超时后结果不明：检查阶段出错不执行；打款超时用原 `requestId` 查询或重试。
- 数量或时间上限：时限正好到点算过期。
- 长时间运行：时效每次现算，不依赖清扫任务。
- 「几组条件任一组全满足即可」：骨架没有写，做法是多张清单依次算，有一张没缺项就放行。

### 和规格卡不一样的地方

变体是 NEW，没有规格卡，对照构形页：
- 构形页的表由引擎挑行或按键取行，这里是整张表都要过。**这里照本页**：缺项汇总。
- 框架里同名证据取第一个的时间。业务代码取最新的一份。
- 框架的追加要求对空身份放行。业务代码先要身份，再查追加名单。
- 框架的追加要求不带时限；骨架让追加项也带时限，同一项取短的。业务代码听本页。
