# 默认从严，使用方只改要改的（Customizer）

[← 返回](README.md) · [规格卡](../../../shapes/S32-self-registration.md) · 实例 [`Z08-05`](cases/Z08-05.md)，贴合 · [`Z09-02`](cases/Z09-02.md)，贴合 · [直接看「照着写」](#照着写)

## 什么时候照它写

框架或平台组给一套从严的缺省配置，各业务方传一个回调，在构建器上只写要改的那几项，改完统一校验再生效。
业务例子：公司的支付后台网关默认要求登录、防伪造请求、限制调用次数；财务组只改会话时长和几条路径的角色。
什么时候别用：各模块只是往清单里添同类部件、没有「缺省」和「关掉」可言时，见 [同一个登记器挨个填](../../spring/x2/S32-config-callbacks.md)。那一页讲的是多个模块怎么一起往里添；这一页讲的是缺省从哪来、怎么关、改重了听谁的、什么时候验。

## 框架固定的流程

每条过滤器链拿到一个新的构建器。框架先把缺省项装上，再依次套用 jar 清单里的配置器和容器里的回调 bean。应用自己链方法里的调用发生在拿到构建器之后，所以最晚。

<!-- src: config/src/main/java/org/springframework/security/config/annotation/web/configuration/HttpSecurityConfiguration.java:134-143 -->
```java
	.anonymous(withDefaults())
	.servletApi(withDefaults())
	.with(new DefaultLoginPageConfigurer<>());
http.logout(withDefaults());
// @formatter:on
applyCorsIfAvailable(http);
applyDefaultConfigurers(http);
applyHttpSecurityCustomizers(this.context, http);
applyTopLevelCustomizers(this.context, http);
return http;
```

同一项配两次，拿到的是同一个配置器对象。单值的项，后写的盖掉先写的。

<!-- src: config/src/main/java/org/springframework/security/config/annotation/web/builders/HttpSecurity.java:2086-2094 -->
```java
@SuppressWarnings("unchecked")
private <C extends SecurityConfigurerAdapter<DefaultSecurityFilterChain, HttpSecurity>> C getOrApply(C configurer) {
	C existingConfig = (C) getConfigurer(configurer.getClass());
	if (existingConfig != null) {
		return existingConfig;
	}
	with(configurer);
	return configurer;
}
```

关掉一项要显式调用，它把配置器整个拿掉。之后有人再配这一项，会新建一个，等于重新打开。

<!-- src: config/src/main/java/org/springframework/security/config/annotation/web/configurers/AbstractHttpConfigurer.java:47-51 -->
```java
@SuppressWarnings("unchecked")
public B disable() {
	getBuilder().removeConfigurer(getClass());
	return getBuilder();
}
```

两件容易想错的事：

- **授权规则不在这套缺省里。** 缺省项里没有 `authorizeHttpRequests`，链里不写授权规则，就没有人按路径拦。授权规则又是清单型的：追加、先匹配先得，不是后写盖先写。回调 bean 里加的规则排在应用前面。
- **缺省链只在一条链都没声明时出现。** 应用只要声明了一条链，下面这条「全部要登录」就没有了。链只管某个前缀时，前缀外的请求不过任何检查。

<!-- src: config/src/main/java/org/springframework/security/config/annotation/web/configuration/WebSecurityConfiguration.java:114-131 -->
```java
public Filter springSecurityFilterChain(ObjectProvider<HttpSecurity> provider) throws Exception {
	boolean hasFilterChain = !this.securityFilterChains.isEmpty();
	if (!hasFilterChain) {
		this.webSecurity.addSecurityFilterChainBuilder(() -> {
			HttpSecurity httpSecurity = provider.getObject();
			httpSecurity.authorizeHttpRequests((authorize) -> authorize.anyRequest().authenticated());
			httpSecurity.formLogin(Customizer.withDefaults());
			httpSecurity.httpBasic(Customizer.withDefaults());
			return httpSecurity.build();
		});
	}
	for (SecurityFilterChain securityFilterChain : this.securityFilterChains) {
		this.webSecurity.addSecurityFilterChainBuilder(() -> securityFilterChain);
	}
	for (WebSecurityCustomizer customizer : this.webSecurityCustomizers) {
		customizer.customize(this.webSecurity);
	}
	return this.webSecurity.build();
```

按类型收部件、缺的补缺省也是同一个思路：应用给了某一种就用应用的；授权码、刷新、客户端凭据三种没给就补内置的，另两种内置类型要有对应部件才加。同一种内置类型给了两个就启动失败，不认识的种类追加在后面（`Z09-10`）。

<!-- src: config/src/main/java/org/springframework/security/config/annotation/web/configuration/OAuth2ClientConfiguration.java:379-389 -->
```java
private <T extends OAuth2AuthorizedClientProvider> T getAuthorizedClientProviderByType(
		Collection<OAuth2AuthorizedClientProvider> authorizedClientProviders, Class<T> providerClass) {
	T authorizedClientProvider = null;
	for (OAuth2AuthorizedClientProvider current : authorizedClientProviders) {
		if (providerClass.isInstance(current)) {
			assertAuthorizedClientProviderIsNull(authorizedClientProvider);
			authorizedClientProvider = providerClass.cast(current);
		}
	}
	return authorizedClientProvider;
}
```

整个总件也能被顶掉：应用自己声明了 `OAuth2AuthorizedClientManager`，框架就不再拼，单独声明的那些部件也不会被装进去。

另一类回调是全局认证配置器：按 `@Order` 排好挨个套到同一个构建器上，全局只建一次（`Z08-05`）。内置的「自动接上用户库」排在很后面，发现前面已经配过认证来源就让位。

## 实现者写什么

一个 `Customizer<HttpSecurity>` bean，或链方法里的几行链式调用。`Customizer.withDefaults()` 的意思是「打开这一项，参数全用缺省」。全局认证那边是继承 `GlobalAuthenticationConfigurerAdapter`。

## 写错了谁来拦

完整性校验放在所有回调跑完、真正构建的时候（个别写法错当场就抛，比如 `anyRequest()` 之后再加路径）。例如授权规则写了一半，或一条规则都没有：

<!-- src: config/src/main/java/org/springframework/security/config/annotation/web/configurers/AuthorizeHttpRequestsConfigurer.java:183-188 -->
```java
private AuthorizationManager<HttpServletRequest> createAuthorizationManager() {
	Assert.state(this.unmappedMatchers == null,
			() -> "An incomplete mapping was found for " + this.unmappedMatchers
					+ ". Try completing it with something like requestUrls().<something>.hasRole('USER')");
	Assert.state(this.mappingCount > 0,
			"At least one mapping is required (for example, authorizeHttpRequests().anyRequest().authenticated())");
```

链装好以后还会查整组链：匹配一切的链后面又有链，启动失败。建成之后再加配置器抛异常。

拦不住的：

- 某个 jar 带的回调 bean 关掉了一项保护，应用没再提这一项，它就一直关着，没有提示。
- 声明了链但没覆盖到的路径，直接放行。
- 回调之间没标顺序时，不要依赖先后。

## 照着写

### 规则

1. 缺省全开、从严。使用方什么都不写，得到的是「全部要登录、保护全开」。检查：空回调建出来的网关拒绝匿名请求。
2. 关掉一项保护只能用专门的 `disable` 方法，带理由，记日志。只有应用自己能关或换掉内置检查，公共模块不能。检查：模块回调里调 `disable` 或换限流，启动失败。
3. 单值项后写盖先写，应用的回调永远最后跑；模块之间按顺序值再按名字，两个模块改同一项直接启动失败。检查：打乱模块列表结果不变。
4. 清单型的规则不靠登记次序：按最长前缀匹配，同一前缀给了两个角色就启动失败。检查：调换两条规则的次序，判定结果一样。
5. 没匹配到任何规则的请求一律拒绝。缺省那套不因为使用方写了自己的规则而消失。检查：访问没登记的路径，被拒。
6. 可替换的部件按种类收：没给补内置的，同一种给两个启动失败，新种类追加。检查：注册两个限流检查，启动抛错。
7. 只在 `build()` 里校验一次，查单项范围和项与项的组合；任一不过就不产出网关。检查：关掉防伪造请求又用 Cookie 会话，启动失败。
8. `build()` 之后构建器作废，再改抛异常；产出的配置不可变。检查：保存构建器引用事后调用，抛异常。

### 骨架

示意，已编译，未运行（Java 21）。

<!-- skel -->
```java
import java.time.Duration;
import java.util.*;

enum Protection { CSRF, SECURE_HEADERS, SESSION_ROTATION }
enum GuardKind { RATE_LIMIT, EXTRA }

record Request(String path, String user, Set<String> roles) {}
interface Guard { GuardKind kind(); boolean allow(Request r); }
interface Customizer { void customize(GatewayBuilder b); }
record Module(String name, int order, Customizer customizer) {}
final class GatewayBuilder {
    private final EnumSet<Protection> enabled = EnumSet.allOf(Protection.class); // 规则 1：缺省全开
    private Duration sessionTtl = Duration.ofMinutes(15);                        // 规则 1：缺省从严
    private boolean cookieSession = true;
    private final Map<String, String> roleByPrefix = new HashMap<>();
    private final List<Guard> guards = new ArrayList<>();
    private final Map<String, String> moduleWrites = new HashMap<>();
    private String owner = "app";
    private boolean isApp = true;
    private boolean built;

    private void open() {
        if (built) throw new IllegalStateException("网关已建成，不能再改");   // 规则 8
    }
    private void claim(String item) {
        if (isApp) return;                                    // 规则 3：应用最后写，盖过模块
        String other = moduleWrites.putIfAbsent(item, owner);
        if (other != null && !other.equals(owner))
            throw new IllegalStateException("两个模块都改了 " + item + ": " + other + " / " + owner);
    }
    GatewayBuilder sessionTtl(Duration ttl) { open(); claim("sessionTtl"); sessionTtl = ttl; return this; }
    GatewayBuilder statelessToken() { open(); claim("cookieSession"); cookieSession = false; return this; }
    GatewayBuilder disable(Protection p, String reason) {
        open();
        // 规则 2：只有应用能关，带理由，记日志
        if (!isApp) throw new IllegalStateException(owner + " 无权关闭 " + p);
        if (reason == null || reason.isBlank()) throw new IllegalArgumentException("关闭要写理由");
        enabled.remove(p);
        System.out.println("安全保护已关闭: " + p + "，理由: " + reason);
        return this;
    }
    GatewayBuilder require(String prefix, String role) {
        open();
        if (!prefix.startsWith("/") || role.isBlank()) throw new IllegalArgumentException("规则写错: " + prefix);
        if (prefix.length() > 1 && prefix.endsWith("/"))      // 规则 4：/a 和 /a/ 是同一个前缀
            prefix = prefix.substring(0, prefix.length() - 1);
        String old = roleByPrefix.putIfAbsent(prefix, role);  // 规则 4：同一前缀不许覆盖
        if (old != null && !old.equals(role))
            throw new IllegalStateException("路径 " + prefix + " 有两个角色: " + old + " / " + role);
        return this;
    }
    GatewayBuilder guard(Guard g) {
        open();
        // 规则 2：模块只能追加，换掉内置检查只有应用能做
        if (!isApp && g.kind() != GuardKind.EXTRA) throw new IllegalStateException(owner + " 无权替换 " + g.kind());
        guards.add(Objects.requireNonNull(g));
        return this;
    }

    static Gateway assemble(List<Module> modules, Customizer app) {
        GatewayBuilder b = new GatewayBuilder();
        List<Module> sorted = modules.stream()                // 规则 3：次序确定
                .sorted(Comparator.comparingInt(Module::order).thenComparing(Module::name)).toList();
        if (sorted.stream().map(Module::name).distinct().count() != sorted.size())
            throw new IllegalStateException("模块重名");      // 重名会让冲突检查失效
        for (Module m : sorted) {
            b.owner = m.name(); b.isApp = false;
            m.customizer().customize(b);
        }
        b.owner = "app"; b.isApp = true;
        app.customize(b);                                     // 规则 3：应用最后
        return b.build();
    }

    private Gateway build() {
        open();
        built = true;                                         // 规则 8
        // 规则 7：所有回调跑完才校验，单项和组合都查
        if (sessionTtl == null || sessionTtl.isNegative() || sessionTtl.isZero()
                || sessionTtl.compareTo(Duration.ofHours(8)) > 0)
            throw new IllegalStateException("会话时长超出范围: " + sessionTtl);
        if (cookieSession && !enabled.contains(Protection.CSRF))
            throw new IllegalStateException("用 Cookie 会话时不能关 CSRF");
        Map<GuardKind, Guard> byKind = new EnumMap<>(GuardKind.class);
        List<Guard> extra = new ArrayList<>();
        for (Guard g : guards) {
            if (g.kind() == GuardKind.EXTRA) extra.add(g);    // 规则 6：新种类追加
            else if (byKind.put(g.kind(), g) != null)         // 规则 6：同种两个就失败
                throw new IllegalStateException("同一种检查给了两个: " + g.kind());
        }
        byKind.computeIfAbsent(GuardKind.RATE_LIMIT, k -> new DefaultRateLimit(100));     // 规则 6
        List<Guard> all = new ArrayList<>(byKind.values());
        all.addAll(extra);
        return new Gateway(Set.copyOf(enabled), sessionTtl, Map.copyOf(roleByPrefix), List.copyOf(all));
    }
}
final class DefaultRateLimit implements Guard {               // 内置缺省：每人累计上限
    private final int limit;
    private final Map<String, Integer> used = new java.util.concurrent.ConcurrentHashMap<>();
    DefaultRateLimit(int limit) { this.limit = limit; }
    public GuardKind kind() { return GuardKind.RATE_LIMIT; }
    public boolean allow(Request r) { return used.merge(r.user(), 1, Integer::sum) <= limit; }
}
record Gateway(Set<Protection> enabled, Duration sessionTtl,
               Map<String, String> roleByPrefix, List<Guard> guards) {
    boolean allowed(Request r) {
        if (r == null || r.path() == null || r.user() == null) return false; // 规则 1：匿名拒绝
        if (r.path().contains("..") || r.path().contains("//")) return false;
        for (Guard g : guards) if (!g.allow(r)) return false;
        Optional<String> prefix = roleByPrefix.keySet().stream()   // 规则 4：最长前缀
                .filter(p -> r.path().equals(p) || r.path().startsWith(p.endsWith("/") ? p : p + "/"))
                .max(Comparator.comparingInt(String::length));
        // 规则 5：没有规则匹配就拒绝
        return prefix.map(p -> r.roles().contains(roleByPrefix.get(p))).orElse(false);
    }
}
final class PaymentBackend {                                  // 装配
    static Gateway boot() {
        Module finance = new Module("finance", 10, b -> b.require("/refunds", "FINANCE"));
        Module audit = new Module("audit", 20, b -> b.require("/audit", "AUDITOR"));
        return GatewayBuilder.assemble(List.of(finance, audit),
                b -> b.sessionTtl(Duration.ofMinutes(10)).require("/orders", "STAFF"));
    }
}
final class RefundController {                                // 调用方
    private final Gateway gateway;
    RefundController(Gateway gateway) { this.gateway = gateway; }
    int refund(Request r, Runnable doRefund) {
        if (!gateway.allowed(r)) return 403;                  // 规则 5：先过网关再做事
        doRefund.run();
        return 200;
    }
}
```

### 边界情况

- 空输入或 null：空请求、无用户、空路径一律拒绝。空模块列表加空应用回调，建出的网关对所有路径拒绝。
- 重复：同一前缀同一角色写两次无害；不同角色启动失败。同种部件两个、模块重名都启动失败。
- 子路径放宽：更长的前缀盖过短的，模块能在别人的 `/refunds` 下面给子路径登记更宽的角色。骨架没有处理，需要时限定模块只能登记自己的前缀。
- 三个保护开关：骨架只记录开没开，CSRF 校验、安全响应头、换会话号本身没有实现，业务里要按 `enabled` 执行。
- 并发与重入：装配单线程做一次；建成后只读。部件自己要线程安全。
- 失败或超时：任一回调抛错，装配失败，没有半成品网关。运行时 `Guard` 抛异常，异常上抛，`doRefund` 不执行。
- 上限：会话时长上限 8 小时，超出启动失败。内置限流是累计计数，不分时间窗、不清理，业务里换成带时间窗的。
- 长时间运行：改配置要重新装配一个新网关再整体换引用，骨架没有处理。
- 路径归一化（编码、大小写、分号参数）：骨架只挡了 `..` 和 `//`，业务里要在进网关前归一。

### 和规格卡不一样的地方

- 规格卡要求部件用标记和级别声明、同级不依赖顺序。这里交来的是改配置的回调，不是被执行的部件。**这里照本页**：用顺序值，应用最后。
- 规格卡要求能按名字关掉某个部件。安全保护照本页：**这里照本页**，只能应用显式关、要理由、记日志。
- 框架允许回调 bean 关保护、链外请求放行、规则先匹配先得。业务代码不要照抄，按上面的规则写。
