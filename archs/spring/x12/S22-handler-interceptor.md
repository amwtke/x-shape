# 进门前可否决，放行过的倒序收尾（HandlerInterceptor）

[← 返回](README.md) · [规格卡](../../../shapes/S22-hook-verdict-stack.md) · 实例 `Z28-07`，贴合

## 什么时候照它写

做一件事前要过几道独立的检查，任何一道说不就不做。有的检查进门时拿了东西，出门时要还。
例子：提现前查登录、查黑名单、占一个并发名额；后面任何情况结束都要释放名额。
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
- 处理器转为异步时，这一趟不调 `postHandle` 和 `afterCompletion`。异步完成后再派发回来，`preHandle` 会再跑一遍；超时或网络出错时不派发。占了名额的拦截器要按这个处理。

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

1. 进门检查只返回结论，不持有「下一步」。拒绝就返回 `false`，由框架统一生成拒绝结果，原因记是哪一层拒的。
2. 占资源放在 `before` 里，且成功占到才返回放行；释放放在 `after`。自己返回拒绝或抛错时，框架不会调你的 `after`，要自己先还掉。
3. 必须做的清理只写在 `after`，不写在「成功后回调」里。
4. 每个 `after` 单独 `try`，记日志。
5. 按路径或类型匹配的检查，配一个测试：该拦的接口一定被拦。
6. 默认值要保守：检查不出结论就抛错，不要放行。

示意，已编译，未运行（Java）：

<!-- stub: record Withdraw(String id) {} static class Rejected extends RuntimeException { Rejected(String m) { super(m); } } interface Log { void error(String m, Throwable e); } static Log log; -->

```text
interface WithdrawGuard {
    boolean before(Withdraw w);
    default void after(Withdraw w, Exception error) {}
}

void run(List<WithdrawGuard> guards, Withdraw w, Consumer<Withdraw> action) {
    int passed = 0;
    Exception error = null;
    try {
        for (WithdrawGuard g : guards) {
            if (!g.before(w)) throw new Rejected(g.getClass().getSimpleName());
            passed++;
        }
        action.accept(w);
    } catch (RuntimeException e) {
        error = e;
        throw e;
    } catch (Error e) {
        error = new IllegalStateException(e);       // 收尾不能把它当成功
        throw e;
    } finally {
        for (int i = passed - 1; i >= 0; i--) {
            try {
                guards.get(i).after(w, error);
            } catch (Exception e) {
                log.error("after failed", e);
            }
        }
    }
}
```

和规格卡不一样的地方：

- 裁决只有放行和拦下两种（布尔值），拦下的那一层自己写响应，不是框架按裁决善后。
- 带配对的收尾：只有进门成功的才收尾，倒序。
- 没有拦截器时直接执行处理器，即默认放行。
