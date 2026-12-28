# 请求依次过几层安全处理（FilterChainProxy、VirtualFilterChain）

[← 返回](README.md) · [规格卡](../../../shapes/S41-wrapper-stack.md) · 实例 [`Z12-02`](cases/Z12-02.md)，贴合；层序看 [`Z09-01`](cases/Z09-01.md)，贴合

## 什么时候照它写

请求进业务代码前要过好几层，每层能拦下来，有的还要在返回时收尾。
例子：后台退款接口先装上身份、再认证、再授权，任何一层失败都要回明确的状态码。
别什么时候用：只要「过不过」的结论、由主流程决定往下走（用 [权限规则合并](S22-allow-deny-vote.md)）。

## 框架固定的流程

每层拿着整条链，自己决定调不调下一步：

<!-- src: web/src/main/java/org/springframework/security/web/FilterChainProxy.java:377-387 -->
```java
			if (this.currentPosition == this.size) {
				this.originalChain.doFilter(request, response);
				return;
			}
			this.currentPosition++;
			Filter nextFilter = this.additionalFilters.get(this.currentPosition - 1);
			if (logger.isTraceEnabled()) {
				String name = nextFilter.getClass().getSimpleName();
				logger.trace(LogMessage.format("Invoking %s (%d/%d)", name, this.currentPosition, this.size));
			}
			nextFilter.doFilter(request, response, this);
```

可以配多条链，按第一个匹配取一条。**一条都不匹配时直接交给业务代码，不经过任何安全过滤器**（前面防火墙对请求的检查仍然做）：

<!-- src: web/src/main/java/org/springframework/security/web/FilterChainProxy.java:218-226 -->
```java
		if (filters == null || filters.isEmpty()) {
			if (logger.isTraceEnabled()) {
				logger.trace(LogMessage.of(() -> "No security for " + requestLine(firewallRequest)));
			}
			firewallRequest.reset();
			this.filterChainDecorator.decorate(chain).doFilter(firewallRequest, firewallResponse);
			return;
		}
		if (logger.isDebugEnabled()) {
```

注解配置方式下，匹配任意请求的链后面还有链，启动时报错。要不要配兜底链由使用者决定，框架不要求。

层序集中在一张位次表里。认证类过滤器排在前面，异常翻译在授权之前：

<!-- src: config/src/main/java/org/springframework/security/config/annotation/web/builders/FilterOrderRegistration.java:122-129 -->
```java
		put(AnonymousAuthenticationFilter.class, order.next());
		this.filterToOrder.put("org.springframework.security.oauth2.client.web.OAuth2AuthorizationCodeGrantFilter",
				order.next());
		put(SessionManagementFilter.class, order.next());
		put(ExceptionTranslationFilter.class, order.next());
		this.filterToOrder.put("org.springframework.security.web.access.intercept.FilterSecurityInterceptor",
				order.next());
		put(AuthorizationFilter.class, order.next());
```

自己的过滤器用「放在某层之前、之后、同位」插入。参照层没登记过会抛错；放得对不对没人查。同位是并存，不是替换：

<!-- src: config/src/main/java/org/springframework/security/config/annotation/web/builders/HttpSecurity.java:1840-1848 -->
```java
	private HttpSecurity addFilterAtOffsetOf(Filter filter, int offset, Class<? extends Filter> registeredFilter) {
		Integer registeredFilterOrder = this.filterOrders.getOrder(registeredFilter);
		if (registeredFilterOrder == null) {
			throw new IllegalArgumentException(
					"The Filter class " + registeredFilter.getName() + " does not have a registered order");
		}
		int order = registeredFilterOrder + offset;
		this.filters.add(new OrderedFilter(filter, order));
		this.filterOrders.put(filter.getClass(), order);
```

异常翻译层包住它后面的部分，只接认证和拒绝访问两类异常，其余原样抛出：

<!-- src: web/src/main/java/org/springframework/security/web/access/ExceptionTranslationFilter.java:138-148 -->
```java
					.getFirstThrowableOfType(AccessDeniedException.class, causeChain);
			}
			if (securityException == null) {
				rethrow(ex);
			}
			if (response.isCommitted()) {
				throw new ServletException("Unable to handle the Spring Security Exception "
						+ "because the response is already committed.", ex);
			}
			handleSpringSecurityException(request, response, chain, securityException);
		}
```

认证异常、匿名或「记住我」身份被拒，转去登录入口（通常是 401 或跳登录页）；已登录的人被拒走拒绝处理器（403）。排在它外面的层抛的异常它接不到。

身份上下文在最外层的 `finally` 里清掉：

<!-- src: web/src/main/java/org/springframework/security/web/FilterChainProxy.java:207-210 -->
```java
		finally {
			this.securityContextHolderStrategy.clearContext();
			request.removeAttribute(FILTER_APPLIED);
		}
```

## 实现者写什么

实现过滤器，放进某条链。不调下一步时自己把响应写完。授权层里按路径配的规则，没匹配到任何一条时框架按拒绝处理。

## 写错了谁来拦

某层既不调下一步也不写响应，请求就静静地结束（推断：对方收到默认状态码的空响应）。层序放错（授权排到认证前）启动时没人查。

## 照着写

### 规则

1. 层序只在装配处定，每层声明自己的槽位，装配时排序；缺认证或授权层启动失败。检查：拿掉认证层，构造抛错。
2. 每层二选一：返回下一步的结果，或返回带状态码的答复；不返回 `null`。检查：链对返回值判空。
3. 链的清单最后一条必须匹配任意请求，且只有最后一条能这样。检查：少了兜底链或把它提前，启动失败。
4. 没有链接住的请求按拒绝处理，不交给业务。检查：代码里没有「没匹配就直接调业务」的分支。
5. 异常翻译放在认证和授权外面：没登录 401，没权限 403，其他异常 500 且不带详情。检查：各抛一次对状态码。
6. 身份上下文在最外层的 `finally` 里清除。检查：业务抛错后，同一线程取不到身份。
7. 下一步最多调一次。检查：第二次调用抛错。
8. 凭证不进日志，失败话术固定。检查：日志和响应里没有请求头原文。

### 骨架

示意，已编译，未运行（Java 21）。

<!-- skel -->
```java
import java.util.*;
import java.util.function.Predicate;

record Request(String path, String credential) {
    @Override public String toString() { return "Request[path=" + path + "]"; }
}

record Reply(int status, String body) {}

record Principal(String userId, Set<String> roles) {}

final class NotLoggedIn extends RuntimeException {}
final class Forbidden extends RuntimeException {}
interface Next { Reply proceed(Request request); }

// 规则 1：槽位从外到内；验证码、限流这类放 PRE_AUTH
enum Slot { ERRORS, PRE_AUTH, AUTHENTICATE, AUTHORIZE, EXTRA }

interface Layer {
    Slot slot();
    Reply apply(Request request, Next next);
}

final class CurrentUser {
    private static final ThreadLocal<Principal> HOLDER = new ThreadLocal<>();

    static void set(Principal p) { HOLDER.set(p); }
    static Principal require() {
        Principal p = HOLDER.get();
        if (p == null) throw new NotLoggedIn();
        return p;
    }
    static void clear() { HOLDER.remove(); }
}

final class Chain {
    private final Predicate<Request> matcher;
    private final List<Layer> layers;
    final boolean catchAll;

    private Chain(Predicate<Request> matcher, boolean catchAll, List<Layer> layers) {
        this.matcher = matcher;
        this.catchAll = catchAll;
        // 规则 1：按槽位排，和书写顺序无关
        this.layers = layers.stream().sorted(Comparator.comparing(Layer::slot)).toList();
        for (Slot required : List.of(Slot.ERRORS, Slot.AUTHENTICATE, Slot.AUTHORIZE)) {
            if (this.layers.stream().filter(l -> l.slot() == required).count() != 1)
                throw new IllegalStateException("链里必须有且只有一个 " + required);
        }
    }

    static Chain forPath(String prefix, List<Layer> layers) {
        return new Chain(r -> r.path().startsWith(prefix), false, layers);
    }

    static Chain anyRequest(List<Layer> layers) {
        return new Chain(r -> true, true, layers);
    }
    boolean matches(Request request) { return matcher.test(request); }
    Reply run(Request request, Next business) { return step(0, request, business); }

    private Reply step(int i, Request request, Next business) {
        if (i == layers.size()) return business.proceed(request);
        boolean[] called = {false};
        Next once = r -> {
            // 规则 7：最多一次
            if (called[0]) throw new IllegalStateException("下一步被调了两次");
            called[0] = true;
            return step(i + 1, r, business);
        };
        // 规则 2：不许返回 null
        return Objects.requireNonNull(layers.get(i).apply(request, once), "层没有给出答复");
    }
}

record ErrorLayer() implements Layer {
    public Slot slot() { return Slot.ERRORS; }
    public Reply apply(Request request, Next next) {
        // 规则 5：异常在这里翻成状态码
        try {
            return next.proceed(request);
        } catch (NotLoggedIn e) {
            return new Reply(401, "请登录");
        } catch (Forbidden e) {
            return new Reply(403, "无权访问");
        }
    }
}

interface TokenService { Optional<Principal> resolve(String credential); }

record AuthenticateLayer(TokenService tokens) implements Layer {
    public Slot slot() { return Slot.AUTHENTICATE; }
    public Reply apply(Request request, Next next) {
        if (request.credential() != null) {
            // 规则 8：凭证无效时不回显、不记原文
            CurrentUser.set(tokens.resolve(request.credential()).orElseThrow(NotLoggedIn::new));
        }
        return next.proceed(request);
    }
}

record RequireRole(String role) implements Layer {
    public Slot slot() { return Slot.AUTHORIZE; }
    public Reply apply(Request request, Next next) {
        if (!CurrentUser.require().roles().contains(role)) throw new Forbidden();
        return next.proceed(request);
    }
}

final class Gateway {
    private final List<Chain> chains;
    private final Next business;

    Gateway(List<Chain> chains, Next business) {
        this.chains = List.copyOf(chains);
        this.business = business;
        // 规则 3：兜底链有且只在最后
        for (int i = 0; i < this.chains.size(); i++) {
            if (this.chains.get(i).catchAll != (i == this.chains.size() - 1))
                throw new IllegalStateException("兜底链必须放在最后，且只有一条");
        }
        if (this.chains.isEmpty()) throw new IllegalStateException("没有任何链");
    }

    Reply handle(Request request) {
        try {
            for (Chain chain : chains) {
                if (chain.matches(request)) return chain.run(request, business);
            }
            // 规则 4：走不到这里，走到了也拒绝
            return new Reply(403, "无权访问");
        } catch (RuntimeException e) {
            // 规则 5、8：对外不带详情
            System.err.println("请求处理失败 " + request.path() + ": " + e.getClass().getName());
            return new Reply(500, "服务异常");
        } finally {
            // 规则 6：最外层清上下文
            CurrentUser.clear();
        }
    }
}

final class Wiring {
    static Gateway refundGateway(TokenService tokens, Next business) {
        return new Gateway(List.of(
                Chain.forPath("/refunds", List.of(
                        new ErrorLayer(), new AuthenticateLayer(tokens), new RequireRole("REFUND"))),
                Chain.anyRequest(List.of(
                        new ErrorLayer(), new AuthenticateLayer(tokens), new RequireRole("USER")))),
                business);
    }
}
```

### 边界情况

- 空输入或 null：没带凭证走到授权层回 401；层返回 `null` 回 500。
- 重复或重入：第二次调下一步抛错。内部转发再次经过网关时，里层的 `finally` 会提前清掉身份，骨架没有处理，业务里要打「已处理」标记。
- 并发：链建好后不变；身份存在线程变量里。换线程执行的任务见 [任务带身份](S41-task-identity.md)。
- 失败或超时：认证服务超时抛错回 500，不放行。
- 数量上限：不涉及：层数在装配时固定。
- 公开页面（健康检查、登录页）要单独声明一种放行链，骨架没有写；不要靠「没匹配到」来放行。
- 路径匹配只做了前缀比较，编码、`..`、大小写要在进链前规整，骨架没有处理。不规整时 `/Refunds` 会落到兜底链，只要 `USER` 角色。

### 和规格卡不一样的地方

- 规格卡要求不拦的方法由转发基类代做。这里接口只有一个操作，没有基类，**听本页**。
- 规格卡要求层序在装配处一处定，还要查层数上限和重名。安全链另外要求必备层在场、兜底链在场，这两条**听本页**；上限和重名骨架没查（清单写死在装配处），清单来自配置时**听规格卡**。
- 规格卡要求不往下传的层在登记时声明次数（R10）。认证层、授权层抛异常拒掉时不调下一步，`Layer` 只声明槽位。听规格卡：这两层声明 0 到 1 次。
