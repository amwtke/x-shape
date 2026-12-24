# 按请求特征挑一个处理者（Delegating* 组合）

[← 返回](README.md) · [规格卡](../../../shapes/S04-claim-chain.md) · 实例 [`Z12-09`](cases/Z12-09.md)，贴合

## 什么时候照它写

同一件事对不同来路的请求做法不同，看路径或请求头就能分开。
业务例子：订单系统里，网页没登录要跳登录页，开放接口要回 401；商户接口和内部接口用不同的验证器。
什么时候别用：要看了凭证内容才知道归谁，改用 [多种登录方式挨个认](S04-login-provider-chain.md)。

## 框架固定的流程

按登记顺序逐项匹配，第一个匹配的处理完就返回；都不匹配走缺省。

<!-- src: web/src/main/java/org/springframework/security/web/authentication/DelegatingAuthenticationEntryPoint.java:125-137 -->
```java
		for (RequestMatcherEntry<AuthenticationEntryPoint> entry : this.entryPoints) {
			RequestMatcher requestMatcher = entry.getRequestMatcher();
			logger.debug(LogMessage.format("Trying to match using %s", requestMatcher));
			if (requestMatcher.matches(request)) {
				AuthenticationEntryPoint entryPoint = entry.getEntry();
				logger.debug(LogMessage.format("Match found! Executing %s", entryPoint));
				entryPoint.commence(request, response, authException);
				return;
			}
		}
		logger.debug(LogMessage.format("No match found. Using default entry point %s", this.defaultEntryPoint));
		// No EntryPoint matched, use defaultEntryPoint
		this.defaultEntryPoint.commence(request, response, authException);
```

用 builder 时没给缺省，就拿第一项当缺省；只有一项又没缺省时直接返回它，匹配器不起作用。

<!-- src: web/src/main/java/org/springframework/security/web/authentication/DelegatingAuthenticationEntryPoint.java:213-227 -->
```java
		public AuthenticationEntryPoint build() {
			AuthenticationEntryPoint defaultEntryPoint = this.defaultEntryPoint;
			if (defaultEntryPoint == null) {
				Assert.state(!this.entryPoints.isEmpty(), "entryPoints cannot be empty if defaultEntryPoint is null");
				AuthenticationEntryPoint firstAuthenticationEntryPoint = this.entryPoints.get(0).getEntry();
				if (this.entryPoints.size() == 1) {
					return firstAuthenticationEntryPoint;
				}
				defaultEntryPoint = firstAuthenticationEntryPoint;
			}
			else if (this.entryPoints.isEmpty()) {
				return defaultEntryPoint;
			}
			return new DelegatingAuthenticationEntryPoint(defaultEntryPoint, this.entryPoints);
		}
```

挑验证器的版本，缺省是拒绝认证：

<!-- src: web/src/main/java/org/springframework/security/web/authentication/RequestMatcherDelegatingAuthenticationManagerResolver.java:49-53 -->
```java
	private AuthenticationManager defaultAuthenticationManager = (authentication) -> {
		AuthenticationException ex = new AuthenticationServiceException("Cannot authenticate " + authentication);
		ex.setAuthenticationRequest(authentication);
		throw ex;
	};
```

响应式版的入口自带缺省 401：

<!-- src: web/src/main/java/org/springframework/security/web/server/DelegatingServerAuthenticationEntryPoint.java:65-73 -->
```java
		return Flux.fromIterable(this.entryPoints)
			.filterWhen((entry) -> isMatch(exchange, entry))
			.next()
			.map((entry) -> entry.getEntryPoint())
			.doOnNext((entryPoint) -> logger.debug(LogMessage.format("Match found! Executing %s", entryPoint)))
			.switchIfEmpty(Mono.just(this.defaultEntryPoint)
				.doOnNext((entryPoint) -> logger
					.debug(LogMessage.format("No match found. Using default entry point %s", this.defaultEntryPoint))))
			.flatMap((entryPoint) -> entryPoint.commence(exchange, ex));
```

**挑过滤链那一层则是放行的**：没有任何链匹配时，请求不带安全过滤器直接往下走（`FilterChainProxy.java:256` 返回 null；响应式 `WebFilterChainProxy` 相同，见 [`Z12-01`](cases/Z12-01.md)、[`Z15-01`](cases/Z15-01.md)）。自己写时不要这样。

## 实现者写什么

交一张有序的「匹配条件 → 处理者」表和一个缺省。组合对象多数实现同一个接口，调用方看不出是几家；挑验证器的那个例外，它返回选中的验证器。

<!-- src: web/src/main/java/org/springframework/security/web/access/RequestMatcherDelegatingAccessDeniedHandler.java:54-74 -->
```java
	public RequestMatcherDelegatingAccessDeniedHandler(LinkedHashMap<RequestMatcher, AccessDeniedHandler> handlers,
			AccessDeniedHandler defaultHandler) {
		Assert.notEmpty(handlers, "handlers cannot be null or empty");
		Assert.notNull(defaultHandler, "defaultHandler cannot be null");
		this.handlers = new LinkedHashMap<>(handlers);
		this.defaultHandler = defaultHandler;
	}

	@Override
	public void handle(HttpServletRequest request, HttpServletResponse response,
			AccessDeniedException accessDeniedException) throws IOException, ServletException {
		for (Entry<RequestMatcher, AccessDeniedHandler> entry : this.handlers.entrySet()) {
			RequestMatcher matcher = entry.getKey();
			if (matcher.matches(request)) {
				AccessDeniedHandler handler = entry.getValue();
				handler.handle(request, response, accessDeniedException);
				return;
			}
		}
		this.defaultHandler.handle(request, response, accessDeniedException);
	}
```

## 写错了谁来拦

- 多数构造器要求表和缺省非空。登出成功版的缺省可以为空，全不匹配时什么也不做（见卡片）。
- 响应式认证管理器版只要求表非 null，空表也能通过。
- 宽条件排在前面会盖住后面的窄条件，本页这几个组合都不检查。授权规则的 builder 只拦「`anyRequest` 之后又加规则」（`RequestMatcherDelegatingAuthorizationManager.java:120`）。
- 匹配器或处理者抛的异常这里不接。

## 照着写

### 规则

1. 表在装配时一次给全、只读；「匹配一切」的条件不许出现在表里，兜底走缺省参数。检查：表里放一个匹配全部的行，启动失败。
2. 缺省单独显式传入，不拿第一行顶。检查：构造方法里缺省是必填参数。
3. 缺省从严：挑「谁来验、放不放行」的，缺省是拒绝；挑「怎么回绝」的，缺省是信息最少的 401。检查：陌生路径得到 401 或拒绝。
4. 用启动样例核对顺序：几条有代表性的请求应落到指定的行，不对就启动失败。检查：把条件有重叠的两行（窄的和宽的）对调，启动失败；不重叠的行对调不影响结果。
5. 路径先检查再匹配：带 `..`、`;`、`//`、`%`、反斜杠的直接拒绝；前缀匹配按整段比。检查：`/api-old` 不算 `/api` 下面的。
6. 匹配或处理抛异常时拒绝，不接着试下一行。检查：匹配器抛错，响应是 401。
7. 每个处理者都给出明确的响应，没有「什么也不做」的分支。检查：处理者返回 null，响应是 401。
8. 记录命中了哪一行，缺省命中单独记。（骨架记行名，不记请求头和参数值。）

### 骨架

示意，已编译，未运行（Java 21）。

<!-- skel -->
```java
import java.util.*;
import java.util.function.Predicate;

record Request(String path, Map<String, String> headers) {}
record Response(int status, String location) {}
record Principal(String id) {}

record Route<T>(String name, Predicate<Request> matcher, T target) {}

final class Router<T> {
    private static final System.Logger LOG = System.getLogger("router");
    private final List<Route<T>> routes;
    private final T fallback;

    // 规则 2：缺省是必填参数
    Router(List<Route<T>> ordered, T fallback, Map<Request, String> samples) {
        this.routes = List.copyOf(ordered);                  // 规则 1
        this.fallback = Objects.requireNonNull(fallback);
        if (routes.isEmpty()) throw new IllegalStateException("表为空");
        // 规则 1：匹配一切的行会盖住后面的
        Request nonsense = new Request("/__none__", Map.of());
        for (Route<T> r : routes)
            if (r.matcher().test(nonsense)) throw new IllegalStateException("条件过宽 " + r.name());
        // 规则 4：样例核对顺序
        samples.forEach((req, expected) -> {
            String got = find(req).map(Route::name).orElse("fallback");
            if (!got.equals(expected))
                throw new IllegalStateException(req.path() + " 应走 " + expected + "，实际 " + got);
        });
    }

    private Optional<Route<T>> find(Request req) {
        return routes.stream().filter(r -> r.matcher().test(req)).findFirst();
    }

    static boolean clean(String path) {                      // 规则 5
        return path != null && path.startsWith("/") && !path.contains("..") && !path.contains("//")
                && !path.contains(";") && !path.contains("%") && !path.contains("\\");
    }

    static Predicate<Request> under(String base) {           // 规则 5：按整段比
        return r -> r.path().equals(base) || r.path().startsWith(base + "/");
    }

    T pick(Request req) {
        Optional<Route<T>> hit = find(req);
        LOG.log(System.Logger.Level.DEBUG, "命中 " + hit.map(Route::name).orElse("fallback"));  // 规则 8
        return hit.map(Route::target).orElse(fallback);      // 规则 3
    }
}

interface EntryPoint { Response commence(Request req); }     // 规则 7：一定有响应
interface Verifier { Optional<Principal> verify(Request req); }

final class OrderGate {
    private final Router<Verifier> verifiers;
    private final Router<EntryPoint> entryPoints;
    OrderGate(Router<Verifier> v, Router<EntryPoint> e) { verifiers = v; entryPoints = e; }

    /** 查订单之前先过这里。 */
    Response guard(Request req, java.util.function.Function<Principal, Response> business) {
        if (!Router.clean(req.path())) return new Response(400, null);      // 规则 5
        Optional<Principal> who;
        try {
            who = Objects.requireNonNull(verifiers.pick(req).verify(req));  // 规则 6
        } catch (RuntimeException e) {                        // 规则 6
            System.getLogger("gate").log(System.Logger.Level.ERROR, "验证出错 " + e.getClass().getName());
            return new Response(401, null);
        }
        if (who.isEmpty()) {
            try {
                return Objects.requireNonNull(entryPoints.pick(req).commence(req));  // 规则 7
            } catch (RuntimeException e) {                    // 规则 6
                System.getLogger("gate").log(System.Logger.Level.ERROR, "回绝出错 " + e.getClass().getName());
                return new Response(401, null);
            }
        }
        return business.apply(who.get());
    }
}

final class Wiring {
    static OrderGate gate(Verifier sessionCookie, Verifier apiToken) {
        Predicate<Request> api = Router.under("/api");
        Predicate<Request> web = Router.under("/admin");
        Request apiSample = new Request("/api/orders", Map.of());
        Request webSample = new Request("/admin/orders", Map.of());
        Request unknown = new Request("/api-old/orders", Map.of());

        Verifier deny = req -> Optional.empty();              // 规则 3
        Router<Verifier> verifiers = new Router<>(
                List.of(new Route<>("api", api, apiToken), new Route<>("web", web, sessionCookie)),
                deny,
                Map.of(apiSample, "api", webSample, "web", unknown, "fallback"));

        EntryPoint unauthorized = req -> new Response(401, null);
        EntryPoint toLogin = req -> new Response(302, "/login");
        Router<EntryPoint> entryPoints = new Router<>(
                List.of(new Route<>("api", api, unauthorized), new Route<>("web", web, toLogin)),
                unauthorized,                                 // 规则 3
                Map.of(apiSample, "api", webSample, "web", unknown, "fallback"));
        return new OrderGate(verifiers, entryPoints);
    }
}
```

### 边界情况

- 空输入或 null：路径为 null 或不干净回 400；请求对象为 null 骨架没有处理。
- 重复或重入：只挑选，不写数据。
- 并发：表只读；匹配条件不许有可变状态。
- 失败或超时后结果不明：验证器出错按没通过处理。
- 数量或时间上限：行数很少，顺序扫描即可。验证器调远程服务要自己设超时。
- 长时间运行：加行要改装配并重启。「条件过宽」只用一个假请求探测，按方法、请求头写的宽条件可能漏过，靠规则 4 的样例兜住。大小写、末尾斜杠按你的 Web 层实际行为统一，骨架按原样比。

### 和规格卡不一样的地方

- 规格卡要求判定函数回答三种。这里匹配条件只回答是或否，因为认领只看请求特征、不会「认出来但坏了」；业务代码听本页，出错按规则 6。
- 规格卡要求无人认领统一处理并可观测。框架多数组合走缺省，过滤链那层直接放行；业务代码听规格卡。
