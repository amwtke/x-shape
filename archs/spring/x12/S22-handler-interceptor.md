# 进门前可否决，放行过的倒序收尾（HandlerInterceptor）

[← 返回](README.md) · [规格卡](../../../shapes/S22-hook-verdict-stack.md) · 实例 `Z28-07`，贴合 · [直接看「照着写」](#照着写)

## 什么时候照它写

做一件事前要过几道独立的检查，任何一道说不就不做。有的检查进门时拿了东西，出门时要还。
例子：提现前查黑名单、占当日限额；打款做成了确认占用，确定没做就释放。
别什么时候用：要改入参和返回值、要决定调几次下一步（用 S41）；只是事后知会（用 S20）。

分界：层自己调下一步归 S41；层只给结论、由框架决定往下走不走归 S22。

## 框架固定的流程

进门按正序问，返回 `false` 立即停，并给已经放行的做收尾：

<!-- src: spring-webmvc/src/main/java/org/springframework/web/servlet/HandlerExecutionChain.java:131-141 -->
```java
	boolean applyPreHandle(HttpServletRequest request, HttpServletResponse response) throws Exception {
		for (int i = 0; i < this.interceptorList.size(); i++) {
			HandlerInterceptor interceptor = this.interceptorList.get(i);
			if (!interceptor.preHandle(request, response, this.handler)) {
				triggerAfterCompletion(request, response, null);
				return false;
			}
			this.interceptorIndex = i;
		}
		return true;
	}
```

事后回调倒序；收尾也倒序，只到最后一个放行过的位置（`interceptorIndex`）：

<!-- src: spring-webmvc/src/main/java/org/springframework/web/servlet/HandlerExecutionChain.java:149-169 -->
```java
		for (int i = this.interceptorList.size() - 1; i >= 0; i--) {
			HandlerInterceptor interceptor = this.interceptorList.get(i);
			interceptor.postHandle(request, response, this.handler, mv);
		}
	}

	/**
	 * Trigger afterCompletion callbacks on the mapped HandlerInterceptors.
	 * Will just invoke afterCompletion for all interceptors whose preHandle invocation
	 * has successfully completed and returned true.
	 */
	void triggerAfterCompletion(HttpServletRequest request, HttpServletResponse response, @Nullable Exception ex) {
		for (int i = this.interceptorIndex; i >= 0; i--) {
			HandlerInterceptor interceptor = this.interceptorList.get(i);
			try {
				interceptor.afterCompletion(request, response, this.handler, ex);
			}
			catch (Throwable ex2) {
				logger.error("HandlerInterceptor.afterCompletion threw exception in interceptor [" + interceptor + "]", ex2);
			}
		}
```

主流程怎么用这个结论：

<!-- src: spring-webmvc/src/main/java/org/springframework/web/servlet/DispatcherServlet.java:946-959 -->
```java
				if (!mappedHandler.applyPreHandle(processedRequest, response)) {
					return;
				}

				// Determine handler adapter and invoke the handler.
				HandlerAdapter ha = getHandlerAdapter(mappedHandler.getHandler());
				mv = ha.handle(processedRequest, response, mappedHandler.getHandler());

				if (asyncManager.isConcurrentHandlingStarted()) {
					return;
				}

				applyDefaultViewName(processedRequest, mv);
				mappedHandler.applyPostHandle(processedRequest, response, mv);
```

读法：

- `preHandle` 抛异常时，异常照常往外走；之前放行过的仍会收尾（`interceptorIndex` 只在返回 `true` 后前移）。
- `postHandle` 只在处理器正常返回时跑。处理器抛错就没有它。它没有 `try`，一个抛错其余跳过。
- `afterCompletion` 每个单独 `try`，一个坏了不影响别的。
- 处理器抛的错被异常处理器接住并处理掉时，`afterCompletion` 拿到的 `ex` 是 `null`（`DispatcherServlet` 第 1047-1050 行）。不能拿 `ex == null` 当「做成了」。
- 处理器转为异步时，这一趟不调 `postHandle` 和 `afterCompletion`。异步完成后再派发回来，`preHandle` 会再跑一遍；超时时框架默认也会派发回来（结果是超时异常）。客户端断开这类网络错误能不能派发回来没有保证（接口注释说超时和网络错误都不派发，和超时的实现代码对不上）。占了名额的拦截器要按这个处理。

## 实现者写什么

框架自带的角色检查：放行返回 `true`；否则自己写好 403 再返回 `false`。

<!-- src: spring-webmvc/src/main/java/org/springframework/web/servlet/handler/UserRoleAuthorizationInterceptor.java:39-52 -->
```java
	@Override
	public final boolean preHandle(HttpServletRequest request, HttpServletResponse response, Object handler)
			throws ServletException, IOException {

		if (this.authorizedRoles != null) {
			for (String role : this.authorizedRoles) {
				if (request.isUserInRole(role)) {
					return true;
				}
			}
		}
		handleNotAuthorized(request, response, handler);
		return false;
	}
```

登记时可以限定路径。每次请求按匹配结果现拼一条链：

<!-- src: spring-webmvc/src/main/java/org/springframework/web/servlet/handler/AbstractHandlerMapping.java:675-684 -->
```java
		for (HandlerInterceptor interceptor : this.adaptedInterceptors) {
			if (interceptor instanceof MappedInterceptor mappedInterceptor) {
				if (mappedInterceptor.matches(request)) {
					chain.addInterceptor(mappedInterceptor.getInterceptor());
				}
			}
			else {
				chain.addInterceptor(interceptor);
			}
		}
```

## 写错了谁来拦

- 返回 `false` 却没写响应：框架不补，直接结束。调用方看到什么取决于之前写了什么（推断）。
- 路径模式写错：拦截器静默不生效。这是最危险的一种，鉴权漏了不会报错。
- 顺序写错：没人拦。
- 启动时只查登记项本身：类型不支持或是 `null`，抛 `IllegalArgumentException`。

## 照着写

只做过与不过、不占任何东西的检查，用 [纯判定](S22-exclude-filter.md)。本页用在进门时就要占住额度、名额、库存的情形。

### 规则

1. `before` 只返回 `Pass` 或带原因的 `Reject`，拿不到「下一步」。检查：接口里没有布尔值和回调参数。
2. 资源在 `before` 里原子地占，占到才返回 `Pass`；返回 `Reject` 或抛错的那一层收不到 `after`，不能留下半占的东西。检查：`before` 里是一次条件更新，不是先查后改。
3. 只对返回过 `Pass` 的层调 `after`，倒序。检查：第二层拒绝时，只有第一层收到 `after`。
4. 每个 `after` 单独 `try`，日志带名字和单号。检查：让一个 `after` 抛错，其余仍被调。
5. `after` 分三种结果：做成了就确认，确定没做就释放，结果不明就原样留着待核对。检查：打款超时后额度没被释放。
6. `before` 抛错按拒绝处理并记下是谁。检查：让它抛错，没有打款。
7. 名字和顺序号在登记处给、启动查重；空清单的缺省裁决是必填参数。检查：同 [纯判定页](S22-exclude-filter.md)。
8. 按路径或类型决定挂哪些层时，配一个测试：该拦的一定被拦。（不在骨架里）

### 骨架

示意，已编译，未运行（Java 21）。

<!-- skel -->
```java
import java.util.*;

record Withdraw(String id, String account, long amountCents) {}
// 规则 1：封闭类型，只给结论
sealed interface Verdict {
    record Pass() implements Verdict {}
    record Reject(String reason) implements Verdict {
        public Reject {
            if (reason == null || reason.isBlank()) throw new IllegalArgumentException("拒绝必须带原因");
        }
    }
}

enum Outcome { DONE, NOT_DONE, UNKNOWN }
interface Guard {
    Verdict before(Withdraw w);

    default void after(Withdraw w, Outcome outcome) {}
}

record Registration(String name, int order, Guard guard) {}
record Refusal(String guardName, String reason) {}

// 打款渠道明确答复「没有打」才抛它
final class PayoutDeclined extends RuntimeException {
    PayoutDeclined(String message) { super(message); }
}

interface Log { void error(String message, Throwable cause); }

interface QuotaStore {
    // 一步完成；超限、或这个单号已经占过，都返回 false
    boolean tryReserve(String withdrawId, String account, long amountCents);
    void confirm(String withdrawId);
    void release(String withdrawId);
}

record DailyQuota(QuotaStore store) implements Guard {
    public Verdict before(Withdraw w) {
        // 规则 2：查限额和占额度是存储里的一步原子操作
        return store.tryReserve(w.id(), w.account(), w.amountCents())
                ? new Verdict.Pass() : new Verdict.Reject("超过当日限额或重复提交");
    }

    public void after(Withdraw w, Outcome outcome) {
        // 规则 5：三种结果分开
        switch (outcome) {
            case DONE -> store.confirm(w.id());
            case NOT_DONE -> store.release(w.id());
            case UNKNOWN -> { }
        }
    }
}
final class GuardChain {
    private final List<Registration> entries;
    private final Verdict onEmpty;
    private final Log log;
    GuardChain(List<Registration> registrations, Verdict onEmpty, Log log) {
        // 规则 7：查重，缺省值必填
        Set<String> names = new HashSet<>();
        Set<Integer> orders = new HashSet<>();
        for (Registration r : registrations) {
            if (!names.add(r.name()) || !orders.add(r.order())) {
                throw new IllegalStateException("名字或顺序号重复：" + r.name());
            }
        }
        this.entries = registrations.stream()
                .sorted(Comparator.comparingInt(Registration::order)).toList();
        this.onEmpty = Objects.requireNonNull(onEmpty);
        this.log = Objects.requireNonNull(log);
    }
    Optional<Refusal> run(Withdraw w, Runnable payout) {
        if (entries.isEmpty() && onEmpty instanceof Verdict.Reject(String reason)) {
            return Optional.of(new Refusal("(无检查)", reason));
        }
        Deque<Registration> passed = new ArrayDeque<>();
        Outcome outcome = Outcome.NOT_DONE;
        try {
            for (Registration r : entries) {
                Verdict v;
                try {
                    v = Objects.requireNonNull(r.guard().before(w), "before 返回了 null");
                } catch (RuntimeException ex) {
                    // 规则 6：出错按拒绝
                    log.error(r.name() + " 出错，单号 " + w.id(), ex);
                    v = new Verdict.Reject("暂时无法完成校验");
                }
                if (v instanceof Verdict.Reject(String reason)) {
                    return Optional.of(new Refusal(r.name(), reason));
                }
                passed.push(r);
            }
            outcome = Outcome.UNKNOWN;
            payout.run();
            outcome = Outcome.DONE;
            return Optional.empty();
        } catch (PayoutDeclined ex) {
            outcome = Outcome.NOT_DONE;
            throw ex;
        } finally {
            // 规则 3：栈顶先出，即倒序，只有放行过的在栈里
            for (Registration r : passed) {
                // 规则 4：单独 try
                try {
                    r.guard().after(w, outcome);
                } catch (Throwable ex) {
                    // 收尾连 Error 也接住，不然后面的层收不到
                    log.error(r.name() + " 收尾失败，单号 " + w.id(), ex);
                }
            }
        }
    }
}
final class Wiring {
    static GuardChain withdrawGuards(Guard blacklist, QuotaStore store, Log log) {
        return new GuardChain(List.of(new Registration("blacklist", 10, blacklist),
                new Registration("daily-quota", 20, new DailyQuota(store))),
                new Verdict.Reject("提现校验未就绪"), log);
    }
}
```

### 边界情况

- 空清单：按声明的缺省值。
- 重复提交同一单：`tryReserve` 对已占过的单号返回 `false`，第二次被拒，不会把第一次的占用释放掉。要实现这一条靠 `QuotaStore`（单号唯一约束）；打款也要按单号幂等。
- 并发：限额靠 `tryReserve` 的原子性。
- 结果不明：额度保持占用。骨架没有核对任务，业务里要查单后 `confirm` 或 `release`。
- 进程中途挂掉：`after` 不会跑。落库的占用要带过期或由核对任务清。
- `after` 失败：只记日志，同样靠核对任务补。
- `tryReserve` 超时、不知道占没占上：按拒绝处理，链不会调这一层的 `after`，可能留下占用。骨架没有处理，靠占用带过期或核对任务清。别的层在 `before` 里占成功后又抛错，要在 `before` 里自己撤掉。
- 打款很慢：额度一直占着，打款客户端要设超时。

### 和规格卡不一样的地方

- 规格卡的草图里模块只返回裁决，没有收尾回调；它的硬规则 7 要求占了东西的模块另给一个，由引擎倒序调。本页就是这种写法的完整版，占了资源时**照本页**：怎么还写在各层的 `after` 里，何时还由引擎决定。
- Spring 的裁决是布尔值、拦下的层自己写响应。**听规格卡**：返回具名裁决，响应由调用方统一生成。
- Spring 没有拦截器时直接执行。空清单**听规格卡**，缺省值显式声明。
