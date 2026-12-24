# 请求进来绑当前用户，出去必清（SecurityContextHolderFilter）

[← 返回](README.md) · [规格卡](../../../shapes/S09-scoped-resource.md) · 实例 [`Z13-15`](cases/Z13-15.md)，部分 · [`Z10-07`](cases/Z10-07.md)，部分 · [`Z05-02`](cases/Z05-02.md)，部分

## 什么时候照它写

下层代码要知道「当前是谁」，又不想层层传参；或要临时换个身份做一件事再换回来。
业务例子：退款接口绑定当前操作员；对账时临时加一个「可读账单」的权限；退款后异步写审计。
别用：值能当参数传下去就传参。换租户、语言这类一般上下文的还原规则（换几样、反序还、惰性结果不带出去）见 [spring 的临时换身份做完换回](../../spring/x5/S09-restore-previous-context.md)，本页只写安全场景多出来的要求。

## 框架固定的流程

进请求时把「怎么取上下文」放进线程变量，出请求时在 `finally` 里清掉。

<!-- src: web/src/main/java/org/springframework/security/web/context/SecurityContextHolderFilter.java:78-87 -->
```java
request.setAttribute(FILTER_APPLIED, Boolean.TRUE);
Supplier<SecurityContext> deferredContext = this.securityContextRepository.loadDeferredContext(request);
try {
	this.securityContextHolderStrategy.setDeferredContext(deferredContext);
	chain.doFilter(request, response);
}
finally {
	this.securityContextHolderStrategy.clearContext();
	request.removeAttribute(FILTER_APPLIED);
}
```

线程池会复用线程，清掉就是删线程变量。没设过时读到的是一个空上下文，不是 null，也不抛错：

<!-- src: core/src/main/java/org/springframework/security/core/context/ThreadLocalSecurityContextHolderStrategy.java:36-55 -->
```java
@Override
public void clearContext() {
	contextHolder.remove();
}

@Override
public SecurityContext getContext() {
	return getDeferredContext().get();
}

@Override
public Supplier<SecurityContext> getDeferredContext() {
	Supplier<SecurityContext> result = contextHolder.get();
	if (result == null) {
		SecurityContext context = createEmptyContext();
		result = () -> context;
		contextHolder.set(result);
	}
	return result;
}
```

临时换身份：旧上下文记进一个返回给调用方的小对象，新建一个上下文放进去。记在局部对象里，嵌套多层也各还各的。

<!-- src: access/src/main/java/org/springframework/security/access/intercept/AbstractSecurityInterceptor.java:234-249 -->
```java
Authentication runAs = this.runAsManager.buildRunAs(authenticated, object, attributes);
if (runAs != null) {
	SecurityContext origCtx = this.securityContextHolderStrategy.getContext();
	SecurityContext newCtx = this.securityContextHolderStrategy.createEmptyContext();
	newCtx.setAuthentication(runAs);
	this.securityContextHolderStrategy.setContext(newCtx);

	if (this.logger.isDebugEnabled()) {
		this.logger.debug(LogMessage.format("Switched to RunAs authentication %s", runAs));
	}
	// need to revert to token.Authenticated post-invocation
	return new InterceptorStatusToken(origCtx, true, attributes, object);
}
this.logger.trace("Did not switch RunAs authentication since RunAsManager returned null");
// no further work post-invocation
return new InterceptorStatusToken(this.securityContextHolderStrategy.getContext(), false, attributes, object);
```

还原时看有没有换过。调用方必须在 `finally` 里调它：

<!-- src: access/src/main/java/org/springframework/security/access/intercept/AbstractSecurityInterceptor.java:278-286 -->
```java
protected void finallyInvocation(InterceptorStatusToken token) {
	if (token != null && token.isContextHolderRefreshRequired()) {
		this.securityContextHolderStrategy.setContext(token.getSecurityContext());
		if (this.logger.isDebugEnabled()) {
			this.logger.debug(LogMessage
				.of(() -> "Reverted to original authentication " + token.getSecurityContext().getAuthentication()));
		}
	}
}
```

换了线程默认读不到。要显式包一层：构造时拿到提交者的上下文，执行时装上，跑完把那个线程原来的放回去。

<!-- src: core/src/main/java/org/springframework/security/concurrent/DelegatingSecurityContextRunnable.java:91-108 -->
```java
@Override
public void run() {
	this.originalSecurityContext = this.securityContextHolderStrategy.getContext();
	try {
		this.securityContextHolderStrategy.setContext(this.delegateSecurityContext);
		this.delegate.run();
	}
	finally {
		SecurityContext emptyContext = this.securityContextHolderStrategy.createEmptyContext();
		if (emptyContext.equals(this.originalSecurityContext)) {
			this.securityContextHolderStrategy.clearContext();
		}
		else {
			this.securityContextHolderStrategy.setContext(this.originalSecurityContext);
		}
		this.originalSecurityContext = null;
	}
}
```

## 实现者写什么

过滤器里装和清是写死的，只能换上下文仓库（从哪取）和持有策略。临时换身份的实现者只回答「换成什么身份」，返回 null 表示不换。异步要自己选包装类或包装过的执行器。

框架的坑：

- 出请求是清空，不是还原。推断：前提是它之前没人放过值。
- 异步包装带过去的是同一个上下文对象，不是拷贝；之后有人改它，异步任务看得到。
- 默认的线程变量策略下，没包装的异步任务读到空身份，不报错。
- 授权服务器另有一个同样写法的请求上下文（issuer 等），链外读到 null，也不报错。

## 写错了谁来拦

清除靠 `finally`。漏包异步、漏调还原，没有东西拦。

## 照着写

### 规则

1. 请求身份只在入口绑（提权和异步只在同一个类里临时换），`finally` 清除。进来时发现残留值就清掉并记告警。检查：业务代码里没有自己的 `set`。
2. 读不到身份就抛错，不给匿名或系统身份兜底。检查：链外调退款会失败。
3. 临时换身份用局部变量记原值，`finally` 写回原值。检查：嵌套两层后外层读到外层的身份。
4. 临时提权的内容由服务端代码固定给出，不取自请求参数；原操作员保留不变并记审计。检查：审计里能查到真实操作人。
5. 身份对象不可变。检查：权限集合是拷贝出来的只读集合。
6. 异步任务提交时拍快照，执行时装上，跑完还原那个线程原来的值。检查：任务里读到提交时的人，之后线程是干净的。
7. 提交时没有身份就当场拒绝提交，不让任务以空身份跑。检查：链外提交抛错。

### 骨架

示意，已编译，未运行（Java 21）。

<!-- skel -->
```java
import java.util.*;
import java.util.concurrent.*;
import java.util.function.*;

// 规则 5：不可变
record Actor(String userId, Set<String> permissions) {
    Actor {
        Objects.requireNonNull(userId);
        permissions = Set.copyOf(permissions);
    }
}
interface Audit { void record(String who, String what); }
final class CurrentActor {
    private final ThreadLocal<Actor> holder = new ThreadLocal<>();
    private final Audit audit;
    CurrentActor(Audit audit) { this.audit = Objects.requireNonNull(audit); }

    Actor require() {
        Actor a = holder.get();
        // 规则 2：读不到就抛错
        if (a == null) throw new SecurityException("当前没有登录身份");
        return a;
    }

    // 规则 1：请求入口唯一的绑定处
    <T> T handleRequest(Optional<Actor> authenticated, Supplier<T> work) {
        Actor left = holder.get();
        if (left != null) {
            holder.remove();
            audit.record(left.userId(), "上一个请求没清干净");
        }
        try {
            authenticated.ifPresent(holder::set);
            return work.get();
        } finally {
            holder.remove();
        }
    }

    // 规则 4：提权内容是代码里的固定值
    enum Elevation {
        READ_BILLS("bill:read");
        final String permission;
        Elevation(String permission) { this.permission = permission; }
    }

    <T> T elevated(Elevation e, Supplier<T> work) {
        // 规则 3：局部变量记原值
        Actor previous = require();
        Set<String> more = new HashSet<>(previous.permissions());
        more.add(e.permission);
        audit.record(previous.userId(), "提权 " + e);
        try {
            holder.set(new Actor(previous.userId(), more));
            return work.get();
        } finally {
            holder.set(previous);
        }
    }

    // 规则 6：快照带到别的线程
    Runnable carry(Runnable task) {
        // 规则 7：此处没有身份就抛错
        Actor snapshot = require();
        return () -> {
            Actor before = holder.get();
            try {
                holder.set(snapshot);
                task.run();
            } finally {
                if (before == null) holder.remove();
                else holder.set(before);
            }
        };
    }
}
interface Refunds { boolean refundOnce(String orderNo, String operator); }
interface Bills { boolean refundable(String orderNo, Actor reader); }

final class RefundService {
    private final CurrentActor current;
    private final Refunds refunds;
    private final Bills bills;
    private final Executor pool;
    private final Audit audit;
    RefundService(CurrentActor c, Refunds r, Bills b, Executor pool, Audit audit) {
        this.current = c; this.refunds = r; this.bills = b; this.pool = pool; this.audit = audit;
    }
    boolean refund(String orderNo) {
        Actor who = current.require();
        if (!who.permissions().contains("refund:create")) return false;
        boolean ok = current.elevated(CurrentActor.Elevation.READ_BILLS,
                () -> bills.refundable(orderNo, current.require()));
        if (!ok || !refunds.refundOnce(orderNo, who.userId())) return false;
        Runnable log = current.carry(() -> audit.record(current.require().userId(), "退款 " + orderNo));
        // 退款已经做完，审计提交失败不能报成退款失败
        try { pool.execute(log); }
        catch (RejectedExecutionException full) {
            try { log.run(); }
            catch (RuntimeException e) { System.getLogger("refund").log(System.Logger.Level.ERROR, "退款审计没记上 " + orderNo, e); }
        }
        return true;
    }
}

final class RefundEndpoint {
    private final CurrentActor current;
    private final RefundService service;
    private final Function<String, Optional<Actor>> sessions;
    RefundEndpoint(CurrentActor c, RefundService s, Function<String, Optional<Actor>> sessions) {
        this.current = c; this.service = s; this.sessions = sessions;
    }
    int post(String sessionId, String orderNo) {
        Optional<Actor> who = sessions.apply(sessionId);
        if (who.isEmpty()) return 401;
        return current.handleRequest(who, () -> service.refund(orderNo) ? 200 : 403);
    }
}
```

### 边界情况

- 空输入或 null：没有会话回 401；身份缺用户号构造时就抛。
- 重复或重入：嵌套提权各记各的原值；重复退款靠 `refundOnce` 挡。
- 提权期间调 `carry`：快照带着提权后的权限，提权结束了异步任务里仍有效。要在提权块外面调。
- 并发：身份按线程隔离，对象不可变。
- 失败或超时后结果不明：业务抛错，身份照样清除和还原。异步审计失败回不到请求，业务里要在任务内处理。
- 数量或时间上限：不涉及：绑定本身不排队。
- 长时间运行：快照不会跟着撤权更新。排队很久的任务执行时要重查账号是否仍有权。虚拟线程、响应式链的传递另查。

### 和规格卡不一样的地方

- 规格卡是「获取时登记释放，作用域结束反序释放」。这里没有资源，只有一个原值，用 `try/finally` 就够；听本页。
- 框架出请求只清空。单一入口时等价于还原；嵌套换身份必须写回原值，听规格卡的写回旧状态。
- 框架读不到身份返回空上下文。听本页规则 2：业务代码读不到就抛错。
