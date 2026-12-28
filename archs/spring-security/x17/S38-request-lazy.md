# 本次请求用到才取，取一次记住（RepositoryDeferredCsrfToken）

[← 返回](README.md) · [规格卡](../../../shapes/S38-fill-on-miss.md) · 实例 [`Z14-04`](cases/Z14-04.md)，部分 · 另见 [`Z13-16`](cases/Z13-16.md) · [直接看「照着写」](#照着写)

## 什么时候照它写

一个值很多请求根本不看（登录状态、防伪令牌），取它要读会话或查库。用到时才取，本次请求内复用，请求结束就扔。

业务例子：商品列表接口不看登录人，下单接口要看。只在下单时读会话。

别用的时候：值要跨请求复用，照 [只让一个去取](../../spring/x17/S38-cache-get-loader.md)。只有一个值、没有键、没有作废，也就不需要缓存表。

## 框架固定的流程

防伪令牌：第一次要时才读；读不到就生成并保存，记下「本来没有」。

<!-- src: web/src/main/java/org/springframework/security/web/csrf/RepositoryDeferredCsrfToken.java:64-75 -->
```java
	private void init() {
		if (this.csrfToken != null) {
			return;
		}

		this.csrfToken = this.csrfTokenRepository.loadToken(this.request);
		this.missingToken = (this.csrfToken == null);
		if (this.missingToken) {
			this.csrfToken = this.csrfTokenRepository.generateToken(this.request);
			this.csrfTokenRepository.saveToken(this.csrfToken, this.request, this.response);
		}
	}
```

过滤器对不需要保护的请求不取令牌，需要时才取，再做固定耗时比较，不对就拒绝：

<!-- src: web/src/main/java/org/springframework/security/web/csrf/CsrfFilter.java:112-126 -->
```java
		if (!this.requireCsrfProtectionMatcher.matches(request)) {
			if (this.logger.isTraceEnabled()) {
				this.logger.trace("Did not protect against CSRF since request did not match "
						+ this.requireCsrfProtectionMatcher);
			}
			filterChain.doFilter(request, response);
			return;
		}
		CsrfToken csrfToken = deferredCsrfToken.get();
		String actualToken = this.requestHandler.resolveCsrfTokenValue(request, csrfToken);
		if (actualToken != null && this.logger.isTraceEnabled()) {
			this.logger.trace(LogMessage.format("Found a CSRF token in the request"));
		}
		if (!equalsConstantTime(csrfToken.getToken(), actualToken)) {
			boolean missingToken = deferredCsrfToken.isGenerated();
```

刚生成的新令牌一定和请求带来的对不上，所以走拒绝。

登录状态同一个写法。取到 null 时放一个空的上下文，表示没登录：

<!-- src: web/src/main/java/org/springframework/security/web/context/SupplierDeferredSecurityContext.java:66-79 -->
```java
	private void init() {
		if (this.securityContext != null) {
			return;
		}

		this.securityContext = this.supplier.get();
		this.missingContext = (this.securityContext == null);
		if (this.missingContext) {
			this.securityContext = this.strategy.createEmptyContext();
			if (logger.isTraceEnabled()) {
				logger.trace(LogMessage.format("Created %s", this.securityContext));
			}
		}
	}
```

## 实现者写什么

实现存储接口（读、生成、保存）。什么时候取、记不记由框架定。

## 写错了谁来拦

没有检查。

- 两处都没有同步，只能在处理这个请求的线程里用。
- 读这一步抛异常时什么都没记，下次访问会再读一次。
- 「没有」在这里变成空上下文，不是错误。后面的授权必须把它当没登录来拒绝。

## 照着写

### 规则

1. 只在用到处调用取值，不在入口统一预取。检查：公开接口的请求不读会话。
2. 一个请求只取一次，记下的值请求内不变。检查：连取两次，存储只读一次。
3. 取出来是空，当没登录或没有令牌，一律拒绝受保护的操作。检查：空会话下单被拒。
4. 取值出错照原样抛，不当成空。检查：存储出错时返回错误，不是匿名放行。
5. 持有对象每个请求新建，不放进单例字段，不交给别的线程。检查：单例里没有它的字段。
6. 令牌用固定耗时比较，不进日志和异常消息。检查：代码里没有用 `equals` 比令牌。

### 骨架

示意，已编译，未运行（Java 21）。

<!-- skel -->
```java
import java.nio.charset.StandardCharsets;
import java.security.*;
import java.util.*;
import java.util.concurrent.*;
import java.util.function.*;

interface SessionStore {
    Optional<String> user(String sessionId);          // 出错抛异常
    Optional<String> token(String sessionId);
    String createToken(String sessionId);             // 生成并保存；已有则返回已有的
}

/** 单机实现：生成令牌是「没有才写」的一步。 */
final class MemorySessionStore implements SessionStore {
    private final Map<String, String> users = new ConcurrentHashMap<>();
    private final Map<String, String> tokens = new ConcurrentHashMap<>();
    private final SecureRandom random = new SecureRandom();
    void login(String sessionId, String userId) { users.put(sessionId, userId); }
    public Optional<String> user(String sessionId) { return Optional.ofNullable(users.get(sessionId)); }
    public Optional<String> token(String sessionId) { return Optional.ofNullable(tokens.get(sessionId)); }
    public String createToken(String sessionId) {
        return tokens.computeIfAbsent(sessionId, id -> {
            byte[] bytes = new byte[32];
            random.nextBytes(bytes);
            return HexFormat.of().formatHex(bytes);
        });
    }
}

/** 规则 5：一个请求一份，只在本线程用。 */
final class Lazy<T> {
    private final Supplier<T> source;
    private T value;
    Lazy(Supplier<T> source) { this.source = source; }
    T get() {
        // 规则 2：取到就记住；规则 4：异常原样抛，什么都不记
        if (value == null) value = Objects.requireNonNull(source.get());
        return value;
    }
}

final class RequestContext {
    final Lazy<Optional<String>> user;
    final Lazy<String> csrfToken;
    RequestContext(SessionStore store, String sessionId) {
        user = new Lazy<>(() -> sessionId == null ? Optional.empty() : store.user(sessionId));
        csrfToken = new Lazy<>(() -> store.token(sessionId).orElseGet(() -> store.createToken(sessionId)));
    }
}

interface Orders { List<String> catalog(); void place(String userId, String sku); }

/** 装配和调用方。 */
final class ShopController {
    private final SessionStore store;
    private final Orders orders;
    ShopController(SessionStore store, Orders orders) { this.store = store; this.orders = orders; }

    List<String> catalog() { return orders.catalog(); }        // 规则 1：用不到就不取

    String orderForm(String sessionId) {                       // 下单页：把令牌交给客户端
        RequestContext context = new RequestContext(store, sessionId);
        context.user.get().orElseThrow(() -> new SecurityException("请先登录"));
        return context.csrfToken.get();
    }

    void placeOrder(String sessionId, String submittedToken, String sku) {
        RequestContext context = new RequestContext(store, sessionId);
        // 规则 3：没登录直接拒绝，也不为匿名请求生成令牌
        String userId = context.user.get().orElseThrow(() -> new SecurityException("请先登录"));
        if (submittedToken == null || !MessageDigest.isEqual(             // 规则 6
                context.csrfToken.get().getBytes(StandardCharsets.UTF_8),
                submittedToken.getBytes(StandardCharsets.UTF_8))) {
            throw new SecurityException("请求无效");
        }
        orders.place(userId, sku);
    }
}
```

### 边界情况

- 空输入或 null：会话号、令牌为 null 直接拒绝；取值函数返回 null 抛异常。
- 重复或重入：取值函数里不要回头取自己。
- 并发：一个请求一个线程。两个请求同时给同一会话生成令牌，靠 `createToken` 原子地「没有才写」。
- 失败或超时：存储出错，请求失败。超时靠存储自己设。
- 数量或时间上限：记下的值寿命就是一次请求。`MemorySessionStore` 的两张表没有过期和删除，骨架没有处理，业务里登出和会话过期时要删。
- 长时间运行：长连接不适用，权限中途会变，照 [S39-permission-change-evict](S39-permission-change-evict.md)。

### 和规格卡不一样的地方

- 规格卡讲按键的缓存表、单飞和填充时限。这里只有一个值、一个线程，没有占位和等待者，都不需要，靠存储自己的超时。听本页。
- 框架先读后生成是两步。本页要求生成那一步「没有才写」。听本页。
