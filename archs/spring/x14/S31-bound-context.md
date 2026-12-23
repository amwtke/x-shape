# 进门绑好上下文，取不到就报错（RequestContextHolder）

[← 返回](README.md) · [规格卡](../../../shapes/S31-context-contract.md) · 实例 [`Z25-05`](cases/Z25-05.md)，部分；同类 [`Z09-19`](cases/Z09-19.md)、[`M14+1`](cases/M14+1.md)、[`Z25-41`](cases/Z25-41.md)、[`Z29-23`](cases/Z29-23.md)，均部分 · [直接看「照着写」](#照着写)

缺什么：前提只在取用时查，没有声明给工具在启动时核对。

## 什么时候照它写

深处的代码要用“当前是谁、哪个租户、哪个请求”，中间几层不想层层传参。入口绑一次，取用处没有就抛错。

业务例子：订单查询必须带租户；定时任务或异步线程里忘了带，应当当场报错，不能查出别家数据。

什么时候别用：层数少、签名能改，直接传参；违反时是业务上拒绝，用钩子。

## 框架固定的流程

绑定放进线程变量，可选是否让子线程继承：

<!-- src: spring-web/src/main/java/org/springframework/web/context/request/RequestContextHolder.java:71-84 -->
```java
public static void setRequestAttributes(@Nullable RequestAttributes attributes, boolean inheritable) {
	if (attributes == null) {
		resetRequestAttributes();
	}
	else {
		if (inheritable) {
			inheritableRequestAttributesHolder.set(attributes);
			requestAttributesHolder.remove();
		}
		else {
			requestAttributesHolder.set(attributes);
			inheritableRequestAttributesHolder.remove();
		}
	}
```

进入请求时先记旧值，`finally` 里换回旧值，再把请求对象作废：

<!-- src: spring-webmvc/src/main/java/org/springframework/web/servlet/FrameworkServlet.java:981-1005 -->
```java
RequestAttributes previousAttributes = RequestContextHolder.getRequestAttributes();
ServletRequestAttributes requestAttributes = buildRequestAttributes(request, response, previousAttributes);

WebAsyncManager asyncManager = WebAsyncUtils.getAsyncManager(request);
asyncManager.registerCallableInterceptor(FrameworkServlet.class.getName(), new RequestBindingInterceptor());

initContextHolders(request, localeContext, requestAttributes);

try {
	doService(request, response);
}
catch (ServletException | IOException ex) {
	failureCause = ex;
	throw ex;
}
catch (Throwable ex) {
	failureCause = ex;
	throw new ServletException("Request processing failed: " + ex, ex);
}

finally {
	resetContextHolders(request, previousLocaleContext, previousAttributes);
	if (requestAttributes != null) {
		requestAttributes.requestCompleted();
	}
```

## 实现者写什么

框架的入口（监听器、过滤器、`FrameworkServlet`）负责绑定。使用者只取：

<!-- src: spring-web/src/main/java/org/springframework/web/context/request/RequestContextHolder.java:112-126 -->
```java
public static RequestAttributes currentRequestAttributes() throws IllegalStateException {
	RequestAttributes attributes = getRequestAttributes();
	if (attributes == null) {
		if (JSF_PRESENT) {
			attributes = FacesRequestAttributesFactory.getFacesRequestAttributes();
		}
		if (attributes == null) {
			throw new IllegalStateException("No thread-bound request found: " +
					"Are you referring to request attributes outside of an actual web request, " +
					"or processing a request outside of the originally receiving thread? " +
					"If you are actually operating within a web request and still receive this message, " +
					"your code is probably running outside of DispatcherServlet: " +
					"In this case, use RequestContextListener or RequestContextFilter to expose the current request.");
		}
	}
```

同一形状的另一种写法：子组件沿外层找提供者，找不到就抛错（JSP 标签）：

<!-- src: spring-webmvc/src/main/java/org/springframework/web/servlet/tags/ParamTag.java:89-94 -->
```java
ParamAware paramAwareTag = (ParamAware) findAncestorWithClass(this, ParamAware.class);
if (paramAwareTag == null) {
	throw new JspException("The param tag must be a descendant of a tag that supports parameters");
}

paramAwareTag.addParam(param);
```

## 写错了谁来拦

请求结束后，晚到的线程再读请求属性会被拦下：

<!-- src: spring-web/src/main/java/org/springframework/web/context/request/ServletRequestAttributes.java:131-137 -->
```java
public @Nullable Object getAttribute(String name, int scope) {
	if (scope == SCOPE_REQUEST) {
		if (!isRequestActive()) {
			throw new IllegalStateException(
					"Cannot ask for request attribute - request is not active anymore!");
		}
		return this.request.getAttribute(name);
```

要当心的几处：

- `getRequestAttributes()` 没绑时返回 `null`，不拦。用它的地方要自己判断。
- 换线程默认取不到。开了继承后，线程池里的线程可能拿着旧值（推断）。例外：控制器返回 `Callable` 时，`FrameworkServlet` 在异步线程里重新绑定、跑完清掉（`RequestBindingInterceptor`）。自己提交到线程池的任务没有这层。
- 上面的作废只管请求作用域；读会话属性不抛错。
- 启动时查不了有没有挂过滤器或监听器，第一次取用才知道。

## 照着写

### 规则

1. 只在入口一处绑定，业务代码不自己绑。检查：除入口和 `carry` 外没有绑定调用。
2. 用回调包住作用域，`finally` 里换回旧值，不是一律清空。检查：嵌套绑定退出后外层还在。
3. 取用只有一个方法，取不到就抛错；不提供返回 `null` 的版本。检查：类里没有第二个取用口。
4. 错误信息说清该由谁绑。检查：信息里写了入口名。
5. 换线程要显式带过去。检查：提交给线程池的任务都经过 `carry`。
6. 请求结束后上下文作废，晚到的线程取用要报错。检查：请求返回后再跑带过去的任务，抛异常。
7. 不用会被子线程继承的线程变量。检查：没有 `InheritableThreadLocal`。

### 骨架

示意，已编译，未运行（Java 21）。

<!-- skel -->
```java
import java.util.*;
import java.util.concurrent.*;
import java.util.function.*;

record Tenant(String tenantId, String userId) {
    Tenant {
        if (tenantId == null || tenantId.isBlank()) throw new IllegalArgumentException("缺租户");
        if (userId == null || userId.isBlank()) throw new IllegalArgumentException("缺用户");
    }
}
final class TenantContext {
    private static final class Scope {
        final Tenant tenant;
        volatile boolean active = true;
        Scope(Tenant tenant) { this.tenant = tenant; }
    }
    // 规则 7：普通 ThreadLocal，不让子线程继承
    private static final ThreadLocal<Scope> HOLDER = new ThreadLocal<>();

    // 规则 2：回调包住作用域
    static <T> T runWith(Tenant tenant, Supplier<T> work) {
        Scope scope = new Scope(Objects.requireNonNull(tenant));
        try { return bind(scope, work); }
        // 规则 6：请求结束就作废
        finally { scope.active = false; }
    }
    // 规则 5：换线程显式带过去
    static <T> Supplier<T> carry(Supplier<T> work) {
        Scope scope = require();
        return () -> bind(scope, work);
    }
    private static <T> T bind(Scope scope, Supplier<T> work) {
        Scope previous = HOLDER.get();
        HOLDER.set(scope);
        try { return work.get(); }
        finally {
            if (previous == null) HOLDER.remove(); else HOLDER.set(previous);
        }
    }
    // 规则 3：唯一的取用口，没有返回 null 的版本
    static Tenant current() { return require().tenant; }

    private static Scope require() {
        Scope s = HOLDER.get();
        // 规则 4：说清该由谁绑
        if (s == null) throw new IllegalStateException(
                "当前线程没有租户上下文：Web 请求由 TenantFilter 绑定，定时任务要自己经 TenantFilter.runJob");
        // 规则 6：晚到的线程拿到的是作废的上下文
        if (!s.active) throw new IllegalStateException("租户上下文所属的请求已经结束");
        return s;
    }
}
// 规则 1：绑定只在这里
final class TenantFilter {
    <T> T handle(Map<String, String> headers, Supplier<T> chain) {
        // 示意：真实系统从认证过的登录凭证里取租户和用户，不能直接信客户端传的头
        Tenant tenant = new Tenant(headers.get("X-Tenant"), headers.get("X-User"));
        return TenantContext.runWith(tenant, chain);
    }
    <T> T runJob(String tenantId, Supplier<T> job) {
        return TenantContext.runWith(new Tenant(tenantId, "system"), job);
    }
}
record Order(String id, String tenantId) {}
final class OrderRepository {
    private final List<Order> rows;
    OrderRepository(List<Order> rows) { this.rows = List.copyOf(rows); }
    List<Order> findAll() {
        String tenant = TenantContext.current().tenantId();
        return rows.stream().filter(o -> o.tenantId().equals(tenant)).toList();
    }
}
final class OrderExport {
    private final OrderRepository orders;
    private final Executor pool;
    OrderExport(OrderRepository orders, Executor pool) { this.orders = orders; this.pool = pool; }
    String export() {
        return CompletableFuture
                .supplyAsync(TenantContext.carry(() -> "导出 " + orders.findAll().size() + " 单"), pool)
                .orTimeout(30, TimeUnit.SECONDS)
                .join();
    }
}
final class App {
    public static void main(String[] args) {
        ExecutorService pool = Executors.newFixedThreadPool(4);
        try {
            var export = new OrderExport(new OrderRepository(List.of(new Order("o1", "t1"))), pool);
            var filter = new TenantFilter();
            System.out.println(filter.handle(Map.of("X-Tenant", "t1", "X-User", "u1"), export::export));
        } finally {
            pool.shutdown();
        }
    }
}
```

### 边界情况

- 空输入或 null：租户或用户缺失在入口就拒绝。
- 重复或重入：嵌套绑定退出后换回外层。
- 并发：每个线程各自一份；线程池线程用完即换回，不残留。
- 失败或超时：业务抛错时 `finally` 照样还原。导出超时后后台任务还在跑，请求结束后它再取上下文会抛错；已经取到的值不受影响。
- 数量或时间上限：导出设了 30 秒。这是示意值，按这个接口能让调用方等多久定。
- 再换线程：`thenApplyAsync` 这类每个换线程的回调都要单独带上下文；骨架只给了 `Supplier` 版的 `carry`。忘了带的，在新线程里取用当场抛错，不会串到别家。
- 长时间运行：超过请求寿命的后台作业不要用 `carry`，把租户当参数存进作业记录，执行时用 `runJob`。

### 和规格卡不一样的地方

- 规格卡要求调用前提体现在签名上（类型凭证）；线程变量是运行期取用时才查。能改签名时听规格卡，只有中间层改不动时照本页。
- Spring 同时给了返回 `null` 的取法。听规格卡：只留抛错的那个。
- 规格卡要求启动时能核对前提；这里启动时查不了。听规格卡：每个入口配一个“没绑就抛错”的测试。
