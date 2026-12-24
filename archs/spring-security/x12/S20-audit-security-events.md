# 记安全事件，记不成不影响登录（AuthenticationEventPublisher）

[← 返回](README.md) · [规格卡](../../../shapes/S20-notifier-chain.md) · 实例 [`Z02-13`](cases/Z02-13.md)，贴合 · [`Z01-11`](cases/Z01-11.md)，贴合 · [`Z12-19`](cases/Z12-19.md)，贴合 · [直接看「照着写」](#照着写)

## 什么时候照它写

登录成功、登录失败、越权访问都要留痕，审计、告警由别的模块做，以后还会加。登出时会话、记住我、下游令牌要各自清掉。
**输错次数、锁定不能靠这里**：事件队列满了会丢，刷爆它就绕过了锁定。要在登录流程里同步、一步记数，见 [完整登录](../../own/x5/P01-login-system.md)。
例子：支付后台记录「谁登录了、谁试图审批无权审批的付款单」；审计库挂了，登录照常。
别什么时候用：某一步做不成就不许登录（那是登录流程本身，见 [订阅方失败就一起失败](../../spring/x12/S20-application-event.md)）；要在访问之前拦下（那是授权判定，用 [S22](README.md)）。

## 框架固定的流程

认证成功后发事件。发布方法里没有 `try`：

<!-- src: core/src/main/java/org/springframework/security/authentication/DefaultAuthenticationEventPublisher.java:99-104 -->
```java
	@Override
	public void publishAuthenticationSuccess(Authentication authentication) {
		if (this.applicationEventPublisher != null) {
			this.applicationEventPublisher.publishEvent(new AuthenticationSuccessEvent(authentication));
		}
	}
```

事件经 Spring 的广播器投递。广播器在默认配置下是当场、同一线程、挨个调（这部分代码在 Spring Framework 里，见 [那一页](../../spring/x12/S20-application-event.md)）。所以一个监听者抛错，后面的监听者收不到，异常从认证方法穿出去，本来成功的登录变成失败（推断）。框架不替你隔离。

表单登录过滤器另发一个「交互式登录成功」事件，发在安全上下文已经保存之后。它的监听者抛错，这次请求报错，但登录状态已经存下了（推断）。

失败事件的类型，按异常的**确切类名**查表，父类不算：

<!-- src: core/src/main/java/org/springframework/security/authentication/DefaultAuthenticationEventPublisher.java:129-134 -->
```java
	private @Nullable Constructor<? extends AbstractAuthenticationEvent> getEventConstructor(
			AuthenticationException exception) {
		Constructor<? extends AbstractAuthenticationEvent> eventConstructor = this.exceptionMappings
			.get(exception.getClass().getName());
		return (eventConstructor != null) ? eventConstructor : this.defaultAuthenticationFailureEventConstructor;
	}
```

自定义一个异常子类，又没登记映射、没设缺省事件类型，这次失败就**不发事件**，只留一行 debug 日志。框架自带的子类 `InternalAuthenticationServiceException`（比如查用户时出错）也不在缺省表里。另外自己 `new ProviderManager` 时，它的缺省发布器什么也不发，要显式换上（用配置类装配时缺省是上面这个发布器）。

失败事件里带的是**原始登录请求对象**，用户输的密码还在里面：擦凭据只对认证成功的结果做。授权事件带着被访问的对象（请求或方法调用，含参数）。监听者不要把整个事件或这些对象序列化、落库。

授权事件缺省只发被拒绝的。放行的量很大，要发得自己改这个条件：

<!-- src: core/src/main/java/org/springframework/security/authorization/SpringAuthorizationEventPublisher.java:48-48 -->
```java
	private Predicate<AuthorizationResult> shouldPublishResult = (result) -> !result.isGranted();
```

Web 过滤器里，发事件在判定之后、行动之前：

<!-- src: web/src/main/java/org/springframework/security/web/access/intercept/AuthorizationFilter.java:96-101 -->
```java
			AuthorizationResult result = this.authorizationManager.authorize(this::getAuthentication, request);
			this.eventPublisher.publishAuthorizationEvent(this::getAuthentication, request, result);
			if (result != null && !result.isGranted()) {
				throw new AuthorizationDeniedException("Access Denied", result);
			}
			chain.doFilter(request, response);
```

- 监听者抛错，下面两行都走不到：请求没放行，但返回的不再是「拒绝访问」（推断）。
- 第 98 行：裁决是 `null` 时**放行**。自己写的时候反过来，没有结论就拒绝。

登出是一串处理器挨个做清理，没有 `try`：

<!-- src: web/src/main/java/org/springframework/security/web/authentication/logout/CompositeLogoutHandler.java:52-58 -->
```java
	@Override
	public void logout(HttpServletRequest request, HttpServletResponse response,
			@Nullable Authentication authentication) {
		for (LogoutHandler handler : this.logoutHandlers) {
			handler.logout(request, response, authentication);
		}
	}
```

类注释写明：任何一个抛异常，后面的都不再调用。默认装配时，使用者加的处理器在前，框架清上下文和发登出事件的排在最后：

<!-- src: config/src/main/java/org/springframework/security/config/annotation/web/configurers/LogoutConfigurer.java:332-337 -->
```java
		this.contextLogoutHandler.setSecurityContextHolderStrategy(getSecurityContextHolderStrategy());
		this.contextLogoutHandler.setSecurityContextRepository(getSecurityContextRepository(http));
		this.logoutHandlers.add(this.contextLogoutHandler);
		this.logoutHandlers.add(postProcess(new LogoutSuccessEventPublishingLogoutHandler()));
		LogoutHandler[] handlers = this.logoutHandlers.toArray(new LogoutHandler[0]);
		LogoutFilter result = new LogoutFilter(getLogoutSuccessHandler(), handlers);
```

所以你加的「吊销下游令牌」一抛错，后面的清上下文就不会执行（推断）。

## 实现者写什么

- 记事件：写监听者。授权事件换发布器或改过滤条件；认证失败的自定义异常要登记映射，并设缺省事件类型。
- 监听者自己包 `try`，只做很快的事。
- 登出：实现 `LogoutHandler`。会失败的远程清理自己接住异常。

## 写错了谁来拦

几乎没人拦。没配发布器就静默不发；异常没有映射就静默不发；监听者忘了隔离，编译和启动都看不出来。启动时只查得到：事件类缺两个参数的构造器、登出处理器清单为空。

## 照着写

### 规则

1. 结论先定下来，再发事件；发布方法对外不抛，监听者抛 `Error` 也接住。检查：让全部监听者抛异常或 `AssertionError`，登录成败、放行拒绝都不变。
2. 一个监听者一个 `try`，记下监听者名和事件类型，不记异常消息。检查：第一个抛错，第二个仍收到。
3. 事件只放账号、来源、事件种类、目标、原因代号、时间，都是值；不放密码、令牌、会话号、请求对象、原始异常。时间取注入的 `Clock`。检查：看事件类型的字段。
4. 认不出的失败原因归到「其他」照样发，不许静默丢。检查：让校验器抛一个没见过的异常，收得到事件。
5. 拒绝一律记；放行缺省不记，只给点名的敏感操作记。检查：普通放行不产生事件。
6. 监听者只往有界队列里放，满了就计数告警，不阻塞登录。这条路会丢事件，只给审计和告警用，不拿它数输错次数。检查：队列满时登录照常返回。
7. 判定返回空或抛错，一律按拒绝处理并记一条。检查：让策略返回 `null`，结果是拒绝。
8. 登出先作废本地会话，再做其他清理；每步单独 `try`，会话删不掉也照做其余步骤；失败的步骤名记下来并回给调用方。检查：让删会话或第一个清理步骤抛错，后面的步骤仍执行，结果里有失败项。

### 骨架

登录和越权留痕。示意，已编译，未运行（Java 21）。

<!-- skel -->
```java
import java.time.*;
import java.util.*;
import java.util.concurrent.*;
import java.util.concurrent.atomic.AtomicLong;

enum Kind { LOGIN_OK, LOGIN_FAILED, ACCESS_DENIED, SENSITIVE_GRANTED }

enum Reason { NONE, BAD_CREDENTIALS, LOCKED, NOT_ALLOWED, OTHER }

// 规则 3：只有值，没有地方能塞密码和令牌
record SecurityEvent(Kind kind, String account, String source, String target, Reason reason, Instant at) {}

interface SecurityListener {
    String name();
    void on(SecurityEvent e);
}

// 实现要马上返回、自己合并重复告警：它在登录线程上被调
interface Alarm { void raise(String what); }

// 规则 6：登录线程只做入队，写库由消费队列的线程做
record QueueingAudit(String name, BlockingQueue<SecurityEvent> queue, AtomicLong dropped,
                     Alarm alarm) implements SecurityListener {
    public void on(SecurityEvent e) {
        if (!queue.offer(e)) alarm.raise(name + " 队列满，累计丢弃 " + dropped.incrementAndGet());
    }
}

final class SecurityEvents {
    private final List<SecurityListener> listeners;
    private final Alarm alarm;

    SecurityEvents(List<SecurityListener> listeners, Alarm alarm) {
        this.listeners = List.copyOf(listeners);
        this.alarm = Objects.requireNonNull(alarm);
    }

    // 规则 1：这个方法不抛
    void publish(SecurityEvent e) {
        for (SecurityListener l : listeners) {
            // 规则 2：各包各的，只记类名
            try {
                l.on(e);
            } catch (Throwable ex) {
                try {
                    alarm.raise(l.name() + " 处理 " + e.kind() + " 失败：" + ex.getClass().getName());
                } catch (Throwable ignored) {
                    // 规则 1：告警本身坏了也不能影响登录
                }
            }
        }
    }
}

final class AuthFailure extends RuntimeException {
    final Reason reason;
    AuthFailure(Reason reason) { this.reason = reason; }
}

// 通过就返回；不通过抛异常
interface Verifier { void verify(String account, char[] password); }

interface Policy { Boolean allows(String account, String action); }

final class SecurityGate {
    private final Verifier verifier;
    private final Policy policy;
    private final Set<String> sensitive;
    private final SecurityEvents events;
    private final Clock clock;

    SecurityGate(Verifier verifier, Policy policy, Set<String> sensitive, SecurityEvents events, Clock clock) {
        this.verifier = verifier;
        this.policy = policy;
        this.sensitive = Set.copyOf(sensitive);
        this.events = events;
        this.clock = clock;
    }

    boolean login(String account, char[] password, String source) {
        Reason reason = Reason.NONE;
        try {
            verifier.verify(account, password);
        } catch (AuthFailure f) {
            reason = f.reason == null || f.reason == Reason.NONE ? Reason.OTHER : f.reason;
        } catch (RuntimeException unknown) {
            // 规则 4：认不出的照样记，并且拒绝
            reason = Reason.OTHER;
        }
        boolean ok = reason == Reason.NONE;
        // 规则 1：结论已定，之后才发
        emit(ok ? Kind.LOGIN_OK : Kind.LOGIN_FAILED, account, source, "", reason);
        // 对外只有成败，原因只进事件
        return ok;
    }

    boolean authorize(String account, String action, String source) {
        boolean granted;
        try {
            // 规则 7：null 和异常都是拒绝
            granted = action != null && Boolean.TRUE.equals(policy.allows(account, action));
        } catch (RuntimeException ex) {
            granted = false;
        }
        // 规则 5：拒绝一律记，放行只记敏感操作
        if (!granted) emit(Kind.ACCESS_DENIED, account, source, action, Reason.NOT_ALLOWED);
        else if (sensitive.contains(action)) emit(Kind.SENSITIVE_GRANTED, account, source, action, Reason.NONE);
        return granted;
    }

    private void emit(Kind kind, String account, String source, String target, Reason reason) {
        events.publish(new SecurityEvent(kind, account, source, target, reason, clock.instant()));
    }
}

final class Wiring {
    // auditQueue 同时交给写库线程消费
    static SecurityGate build(Verifier verifier, Policy policy, Alarm alarm,
                              ArrayBlockingQueue<SecurityEvent> auditQueue) {
        var audit = new QueueingAudit("audit", auditQueue, new AtomicLong(), alarm);
        return new SecurityGate(verifier, policy, Set.of("payment.approve"),
                new SecurityEvents(List.of(audit), alarm), Clock.systemUTC());
    }
}
```

登出清理用下面这块：这里的处理者要真的把事做掉，做不成得让人知道。

<!-- skel -->
```java
import java.util.*;

interface Sessions {
    // 一步删除：返回被删掉的会话属于谁；本来就没有返回空
    Optional<String> remove(String sessionId);
}

interface CleanupStep {
    String name();
    // 要能重复执行：会话早没了也可能再调
    void clean(String account, String sessionId);
}

// 带上账号，事后才能按记录补做
interface FailureLog { void failed(String step, String account, String errorType); }

record LogoutResult(boolean sessionGone, List<String> failedSteps) {}

final class LogoutService {
    private final Sessions sessions;
    private final List<CleanupStep> steps;
    private final FailureLog log;

    LogoutService(Sessions sessions, List<CleanupStep> steps, FailureLog log) {
        this.sessions = sessions;
        this.steps = List.copyOf(steps);
        this.log = log;
        if (this.steps.stream().map(CleanupStep::name).distinct().count() != this.steps.size())
            throw new IllegalStateException("清理步骤重名");
    }

    // account 是服务端认出的当前身份，认不出传 null
    LogoutResult logout(String account, String sessionId) {
        List<String> failed = new ArrayList<>();
        Optional<String> owner = Optional.empty();
        boolean gone = true;
        try {
            // 规则 8：最先作废本地会话
            owner = sessions.remove(sessionId);
        } catch (Throwable ex) {
            gone = false;
            failed.add("session");
            report("session", account, ex);
        }
        String who = account != null ? account : owner.orElse(null);
        if (who == null) return new LogoutResult(gone, List.copyOf(failed));
        for (CleanupStep step : steps) {
            // 规则 8：一步一个 try
            try {
                step.clean(who, sessionId);
            } catch (Throwable ex) {
                failed.add(step.name());
                report(step.name(), who, ex);
            }
        }
        return new LogoutResult(gone, List.copyOf(failed));
    }

    private void report(String step, String account, Throwable ex) {
        try {
            // 规则 2：记步骤名和异常类名
            log.failed(step, account, ex.getClass().getName());
        } catch (Throwable ignored) {
            // 记不成也要接着清理
        }
    }
}

final class LogoutEndpoint {
    private final LogoutService service;

    LogoutEndpoint(LogoutService service) { this.service = service; }

    // 不管结果如何，响应里都应清掉客户端的会话和记住我 Cookie
    String handle(String account, String sessionId) {
        LogoutResult r = service.logout(account, sessionId);
        // 规则 8：结果告诉调用方
        if (!r.sessionGone()) return "退出失败，请重试";
        return r.failedSteps().isEmpty() ? "已退出" : "本机已退出，部分清理未完成";
    }
}

final class LogoutWiring {
    static LogoutEndpoint build(Sessions sessions, CleanupStep rememberMe, CleanupStep downstreamToken,
                                FailureLog log) {
        return new LogoutEndpoint(new LogoutService(sessions, List.of(rememberMe, downstreamToken), log));
    }
}
```

### 边界情况

- 空输入或 null：账号、来源为空时事件照发，骨架没有校验。账号是用户随便填的字符串（有人会把密码填进账号框），写日志前要转义、截断，骨架没有处理。
- 密码数组：骨架没有清零，业务里校验完调 `Arrays.fill`。认证结果对象里如果带着密码或密码哈希，放进会话前也要清掉。
- 重复或重入：同一会话登出两次，带着账号的会把清理步骤再做一遍，认不出账号的直接算已退出。登录事件不去重，失败几次记几条。
- 并发：清单不可变，队列线程安全，`remove` 要由存储保证一步完成。
- 失败或超时：审计写库在消费线程里做，骨架没写这个线程；写它时每一条单独接异常，别让线程退出。下游吊销超时算失败，结果不明，业务里要补偿重试。远程调用要设超时。
- 清理步骤抛 `Error`：和异常一样记下，后面照做。会话删不掉时 `sessionGone` 为假，服务端会话可能还能用，调用方要重试。已经删掉会话后失败的步骤，用户没法再点一次补上，要按失败记录补做（骨架没有）。
- 上限：队列容量在装配处定。进程挂掉时队列里的事件会丢。**一条都不许丢**时，不能用内存队列，要和业务改动在同一事务写一张待发表（骨架没有）。
- 长时间运行：有人刷登录会产生大量失败事件，限流和聚合骨架没有处理。

### 和规格卡不一样的地方

- 规格卡只要求订阅者别假设前面的都成功。这里**照本页**逐个隔离：审计坏了不该让人登不上。
- 规格卡有事前事件和回滚事件，本页没有，安全事件都是既成事实。要否决访问走授权判定（S22）。这一条**听规格卡**的划分。
- 登出清理的处理者有事要做，不是纯订阅者。**照本页**：逐个做完，并把失败的报出来。几步必须全成或全撤时改用 X05。
