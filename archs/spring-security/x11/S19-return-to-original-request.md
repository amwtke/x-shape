# 登录后送回用户原来要去的页面（RequestCache）

[← 返回](README.md) · [规格卡](../../../shapes/S19-settle-at-boundary.md) · 实例 [`Z14-05`](cases/Z14-05.md)，部分 · [直接看「照着写」](#照着写)

部分在哪：只能记「请求」这一种事；会话实现取出和删除是两步。

## 什么时候照它写

没登录的人点开一个要登录的页面，先记下他想去哪，登录成功后送过去。业务例子：审批人从邮件里点开某张审批单，登录后直接落在那张单上，而不是首页。
什么时候别用：登录后要接着做一个会改数据的动作（付款、提交表单）。不要替用户重放，送回表单页让他再点一次。要在提交后发通知的，看[事务提交后才发消息](../../spring/x11/S19-transactional-event-listener.md)。

## 框架固定的流程

需要认证时：清掉安全上下文，记下请求，再发起登录。

<!-- src: web/src/main/java/org/springframework/security/web/access/ExceptionTranslationFilter.java:218-221 -->
```java
SecurityContext context = this.securityContextHolderStrategy.createEmptyContext();
this.securityContextHolderStrategy.setContext(context);
this.requestCache.saveRequest(request, response);
this.authenticationEntryPoint.commence(request, response, reason);
```

默认哪些请求值得记，是一串排除条件：

<!-- src: config/src/main/java/org/springframework/security/config/annotation/web/configurers/RequestCacheConfigurer.java:150-162 -->
```java
boolean isCsrfEnabled = http.getConfigurer(CsrfConfigurer.class) != null;
List<RequestMatcher> matchers = new ArrayList<>();
if (isCsrfEnabled) {
	RequestMatcher getRequests = getRequestMatcherBuilder().matcher(HttpMethod.GET, "/**");
	matchers.add(0, getRequests);
}
matchers.add(notIgnoredBackgroundRequest);
matchers.add(notMatchingMediaType(http, MediaType.APPLICATION_JSON));
matchers.add(notXRequestedWith);
matchers.add(notMatchingMediaType(http, MediaType.MULTIPART_FORM_DATA));
matchers.add(notMatchingMediaType(http, MediaType.TEXT_EVENT_STREAM));
matchers.add(notWebSocket);
return new AndRequestMatcher(matchers);
```

注意两点。只有开着 CSRF 防护才限定 GET，关掉之后 POST 也会记。静态资源只排除了图标、清单这类浏览器自己发的请求，别的静态文件要靠它们本来就不要求登录（推断）。

登录成功后取出地址跳过去。按记下的地址跳时只读不删（改去别处时才删）：

<!-- src: web/src/main/java/org/springframework/security/web/authentication/SavedRequestAwareAuthenticationSuccessHandler.java:75-90 -->
```java
SavedRequest savedRequest = this.requestCache.getRequest(request, response);
if (savedRequest == null) {
	super.onAuthenticationSuccess(request, response, authentication);
	return;
}
String targetUrlParameter = getTargetUrlParameter();
if (isAlwaysUseDefaultTargetUrl()
		|| (targetUrlParameter != null && StringUtils.hasText(request.getParameter(targetUrlParameter)))) {
	this.requestCache.removeRequest(request, response);
	super.onAuthenticationSuccess(request, response, authentication);
	return;
}
clearAuthenticationAttributes(request);
// Use the DefaultSavedRequest URL
String targetUrl = savedRequest.getRedirectUrl();
getRedirectStrategy().sendRedirect(request, response, targetUrl);
```

记录等跳回去的那个请求到达、地址完全一致（默认还要带 `continue` 参数）时才删。取和删是分开的两步，框架这里不是原子的，自己写时不要照抄。

<!-- src: web/src/main/java/org/springframework/security/web/savedrequest/HttpSessionRequestCache.java:112-128 -->
```java
SavedRequest saved = getRequest(request, response);
if (saved == null) {
	this.logger.trace("No saved request");
	return null;
}
if (!matchesSavedRequest(request, saved)) {
	if (this.logger.isTraceEnabled()) {
		this.logger.trace(LogMessage.format("Did not match request %s to the saved one %s",
				UrlUtils.buildRequestUrl(request), saved));
	}
	return null;
}
removeRequest(request, response);
if (this.logger.isDebugEnabled()) {
	this.logger.debug(LogMessage.format("Loaded matching saved request %s", saved.getRedirectUrl()));
}
return new SavedRequestAwareWrapper(saved, request);
```

登录时防会话固定：默认只换会话号，会话里的东西还在，所以记下的地址拿得到。框架另一种「作废旧会话、新建一个」的写法默认把属性搬过去，关掉搬属性也保留 `SPRING_SECURITY_` 开头的，记下的请求在内。自己写这种做法时，要自己把它搬过去。

<!-- src: web/src/main/java/org/springframework/security/web/authentication/session/ChangeSessionIdAuthenticationStrategy.java:31-35 -->
```java
@Override
HttpSession applySessionFixation(HttpServletRequest request) {
	request.changeSessionId();
	return request.getSession();
}
```

## 实现者写什么

选一种存法：会话（默认，存整个请求：头、参数、Cookie 都在内）、Cookie（只存地址）、不存。可以换匹配条件。Cookie 版读回来时只认站内相对地址：

<!-- src: web/src/main/java/org/springframework/security/web/savedrequest/CookieRequestCache.java:87-91 -->
```java
UriComponents uriComponents = UriComponentsBuilder.fromUriString(originalURI).build();
if (!isRelativePath(originalURI)) {
	this.logger.debug("Did not use saved request since cookie did not contain a relative path");
	return null;
}
```

这段只看开头两条。框架随后把路径拼在当前请求的协议和主机后面，所以跳不出本站；自己直接拿读回的字符串做跳转时不够，照规则 3。

## 写错了谁来拦

几乎没有，多是静默。

| 写错或没满足 | 结果 |
|---|---|
| 匹配条件不过、或不许建会话且还没有会话 | 不记，只留 trace 日志，登录后回首页 |
| 跳回来的地址和记的不完全一致 | 按普通请求处理，记录留着 |
| 换了存法，自己创建的成功处理器还用默认的会话存法 | 取不到记录（按代码推断） |

## 照着写

### 规则

1. 只记页面跳转：GET 且要 HTML。接口、脚本发的请求、静态资源、登录页和注销一律不记，POST 不记。检查：各发一次，会话里没有记录。
2. 只存「路径加查询串」，不存协议、主机、请求头、参数体和 Cookie。检查：记录里只有一个以 `/` 开头的字符串和过期时间。
3. 记的时候校验一次，跳之前再校验一次；不过就去首页。站内地址：单个 `/` 开头，不是 `//`，只含可见 ASCII 字符（没有空格、换行、控制字符），没有反斜杠，解析后没有协议和主机。校验过的字符串原样放进跳转头，之后不解码、不拼接。检查：`//evil.com`、`/\evil.com`、`https://evil.com` 都落到首页。
4. 有长度上限和有效期；超长不记，过期不用，时间取自注入的 `Clock`。检查：拨过有效期后登录，落到首页。
5. 取出和删除是一步（`remove` 的返回值）。检查：同一会话并发登录两次，只有一次拿到地址。
6. 登录时换会话号，记录要跟着走；换了人或注销时清掉。检查：换号后仍跳到原页；注销后再登录回首页。
7. 跳回去只是导航，不是授权。目标页照常做权限判断。检查：无权限的人被送过去得到拒绝。

### 骨架

示意，已编译，未运行（Java 21）。

<!-- skel -->
```java
import java.net.*;
import java.time.*;
import java.util.*;
import java.util.concurrent.*;

record Request(String method, String path, String query, String accept, boolean fromScript) {}
record Redirect(String location) {}
record Pending(String target, Instant expiresAt) {}

// 会话：换号只换 id，属性保留
final class Session {
    private volatile String id = UUID.randomUUID().toString();
    private volatile String userId;
    final ConcurrentMap<String, Object> attributes = new ConcurrentHashMap<>();
    void rotateId() { id = UUID.randomUUID().toString(); }
    String userId() { return userId; }
    void userId(String u) { userId = u; }
}

final class LocalTarget {
    static final int MAX_LENGTH = 2000;                       // 规则 4
    static Optional<String> check(String target) {            // 规则 3
        if (target == null || target.length() > MAX_LENGTH) return Optional.empty();
        if (!target.startsWith("/") || target.startsWith("//")) return Optional.empty();
        if (target.chars().anyMatch(c -> c == '\\' || c <= 0x20 || c >= 0x7f)) return Optional.empty();
        try {
            URI u = new URI(target);
            if (u.getScheme() != null || u.getRawAuthority() != null) return Optional.empty();
            return Optional.of(target);
        } catch (URISyntaxException e) {
            return Optional.empty();
        }
    }
}

final class ReturnToOriginal {
    private static final String KEY = "pendingReturn";
    private final Clock clock;
    private final Duration ttl;
    private final String home;
    private final List<String> neverSave;                     // 路径前缀

    ReturnToOriginal(Clock clock, Duration ttl, String home, List<String> neverSave) {
        if (ttl.isZero() || ttl.isNegative()) throw new IllegalStateException("有效期必须大于 0");
        if (LocalTarget.check(home).isEmpty()) throw new IllegalStateException("首页必须是站内地址");
        if (neverSave.isEmpty()) throw new IllegalStateException("排除清单为空");
        this.clock = clock;
        this.ttl = ttl;
        this.home = home;
        this.neverSave = List.copyOf(neverSave);
    }

    private boolean worthSaving(Request r) {                  // 规则 1
        return "GET".equals(r.method()) && !r.fromScript()
                && r.accept() != null && r.accept().contains("text/html")
                && neverSave.stream().noneMatch(p -> r.path().startsWith(p));
    }

    Redirect onUnauthenticated(Session s, Request r) {
        if (worthSaving(r)) {
            // 规则 2：只拼路径和查询串
            String target = r.query() == null ? r.path() : r.path() + "?" + r.query();
            LocalTarget.check(target).ifPresent(t ->          // 规则 3：记之前
                    s.attributes.put(KEY, new Pending(t, clock.instant().plus(ttl))));
        }
        return new Redirect("/login");
    }

    // 只在凭据已经校验通过后调用；登录失败不调，记录保留
    Redirect onLoginSuccess(Session s, String userId) {
        Objects.requireNonNull(userId);
        if (s.userId() != null && !s.userId().equals(userId)) s.attributes.clear();  // 规则 6
        s.rotateId();                                         // 规则 6：属性随会话走
        s.userId(userId);
        Pending p = (Pending) s.attributes.remove(KEY);       // 规则 5
        if (p == null || !clock.instant().isBefore(p.expiresAt())) return new Redirect(home);  // 规则 4
        return new Redirect(LocalTarget.check(p.target()).orElse(home));   // 规则 3：跳之前
    }

    void onLogout(Session s) {                                // 实际系统里要整个销毁会话
        s.attributes.clear();                                 // 规则 6
        s.userId(null);
    }
}

interface Approvals { boolean canView(String userId, String approvalId); }

// 调用方：审批单页面
final class ApprovalPage {
    private final ReturnToOriginal returns;
    private final Approvals approvals;
    ApprovalPage(ReturnToOriginal returns, Approvals approvals) {
        this.returns = returns;
        this.approvals = approvals;
    }
    Object open(Session s, Request r, String approvalId) {
        if (s.userId() == null) return returns.onUnauthenticated(s, r);
        // 规则 7：不管是不是跳回来的，都要判权限
        if (!approvals.canView(s.userId(), approvalId)) return "403";
        return "审批单 " + approvalId;
    }
}

final class Wiring {
    static ReturnToOriginal create() {                        // 装配
        return new ReturnToOriginal(Clock.systemUTC(), Duration.ofMinutes(10), "/home",
                List.of("/api/", "/static/", "/favicon", "/login", "/logout", "/error"));
    }
}
```

### 边界情况

- 没有记录、记录过期、校验不过：去首页，不报错给用户。
- 编码过的字符（`%2f`、`%5c`、`%0d%0a`）：原样留在路径里仍是本站地址；校验之后再解码一次就可能变成 `//evil.com`。带 `@` 的地址只要以单个 `/` 开头就改不了主机。
- 多开几个标签页：后记的覆盖先记的，只回最后那个。要分别回去就得给每次记录发编号带在登录页地址里，骨架没有处理。
- 重复登录或并发：`remove` 保证只有一方拿到。会话放在外部存储时，要用存储自己的「取并删」一条命令。
- 登录失败：记录留着，下次成功仍能用。
- 数量和大小：每个会话只存一条，最长 2000 字符。匿名访问会因此建会话，爬虫多时会话量上涨；会话存储有压力时改用 Cookie 存地址（`Secure`、`HttpOnly`、短有效期），读回来同样过规则 3。
- 多实例：会话要共享或粘住，否则登录后取不到，落到首页。
- 页面锚点（`#` 之后）：浏览器不发给服务器，记不到。

### 和规格卡不一样的地方

- 规格卡要求记下的事一定兑现、失败保留重试。这里照本页：它只是导航便利，丢了回首页就行，不落库、不重试。
- 规格卡要求没到边界的记录有人清理。靠有效期和会话过期，没有清扫任务；听规格卡的部分是用时一定查过期。
- 框架会保存整个请求并重放方法、头和参数。业务代码听本页：只记地址、只做跳转，避免替用户重做写操作、把敏感内容留在会话里。
