# 方法上写明要什么权限才能调（@PreAuthorize）

[← 返回](README.md) · [规格卡](../../../shapes/S31-context-contract.md) · 实例 [`Z02-09`](cases/Z02-09.md)，贴合；同类 [`Z05-06`](cases/Z05-06.md)，贴合 · [直接看「照着写」](#照着写)

## 什么时候照它写

很多业务方法各要不同的权限，想把要求写在方法旁边，由一处统一检查：查订单要 `order:read`，退款要 `order:refund`。

什么时候别用：按网址路径就能分清的，用 URL 规则表（[`Z12-08`](../x3/cases/Z12-08.md)）。“只能看自己的单子”这种看数据的条件，注解之外还要在查询条件里查。

## 框架固定的流程

第一次调用某方法时扫注解、解析表达式并缓存。没有注解就没有结果：

<!-- src: core/src/main/java/org/springframework/security/authorization/method/PreAuthorizeAuthorizationManager.java:83-88 -->
```java
ExpressionAttribute attribute = this.registry.getAttribute(mi);
if (attribute == null) {
	return null;
}
EvaluationContext ctx = this.registry.getExpressionHandler().createEvaluationContext(authentication, mi);
return ExpressionUtils.evaluate(attribute.getExpression(), ctx, authentication, mi);
```

拦截器只有拿到“明确不通过”才拒绝，空结果照常执行：

<!-- src: core/src/main/java/org/springframework/security/authorization/method/AuthorizationManagerBeforeMethodInterceptor.java:250-266 -->
```java
AuthorizationResult result;
try {
	result = this.authorizationManager.authorize(this::getAuthentication, mi);
}
catch (AuthorizationDeniedException denied) {
	return handle(mi, denied);
}
if (result != null) {
	this.eventPublisher.publishAuthorizationEvent(this::getAuthentication, mi, result);
}
if (result != null && !result.isGranted()) {
	this.logger.debug(LogMessage.of(() -> "Failed to authorize " + mi + " with authorization manager "
			+ this.authorizationManager + " and result " + result));
	return handle(mi, result);
}
this.logger.debug(LogMessage.of(() -> "Authorized method invocation " + mi));
return proceed(mi);
```

要用到当前身份而上下文里没有时，抛认证异常：

<!-- src: core/src/main/java/org/springframework/security/authorization/method/AuthorizationManagerBeforeMethodInterceptor.java:295-302 -->
```java
private Authentication getAuthentication() {
	Authentication authentication = this.securityContextHolderStrategy.get().getContext().getAuthentication();
	if (authentication == null) {
		throw new AuthenticationCredentialsNotFoundException(
				"An Authentication object was not found in the SecurityContext");
	}
	return authentication;
}
```

Web 层把两类错误分开处理。没登录（含匿名）去登录，登录了但不够格才是拒绝访问；只靠“记住我”进来的也会被要求重新登录：

<!-- src: web/src/main/java/org/springframework/security/web/access/ExceptionTranslationFilter.java:190-211 -->
```java
Authentication authentication = this.securityContextHolderStrategy.getContext().getAuthentication();
boolean isAnonymous = this.authenticationTrustResolver.isAnonymous(authentication);
if (isAnonymous || this.authenticationTrustResolver.isRememberMe(authentication)) {
	if (logger.isTraceEnabled()) {
		logger.trace(LogMessage.format("Sending %s to authentication entry point since access is denied",
				authentication), exception);
	}
	AuthenticationException ex = new InsufficientAuthenticationException(
			this.messages.getMessage("ExceptionTranslationFilter.insufficientAuthentication",
					"Full authentication is required to access this resource"),
			exception);
	ex.setAuthenticationRequest(authentication);
	sendStartAuthentication(request, response, chain, ex);
}
else {
	if (logger.isTraceEnabled()) {
		logger.trace(
				LogMessage.format("Sending %s to access denied handler since access is denied", authentication),
				exception);
	}
	this.accessDeniedHandler.handle(request, response, exception);
}
```

`@PostAuthorize` 在方法执行完之后才查返回值：

<!-- src: core/src/main/java/org/springframework/security/authorization/method/AuthorizationManagerAfterMethodInterceptor.java:183-197 -->
```java
private @Nullable Object attemptAuthorization(MethodInvocation mi, @Nullable Object result) {
	this.logger.debug(LogMessage.of(() -> "Authorizing method invocation " + mi));
	MethodInvocationResult object = new MethodInvocationResult(mi, result);
	AuthorizationResult authorizationResult = this.authorizationManager.authorize(this::getAuthentication, object);
	if (authorizationResult != null) {
		this.eventPublisher.publishAuthorizationEvent(this::getAuthentication, object, authorizationResult);
	}
	if (authorizationResult != null && !authorizationResult.isGranted()) {
		this.logger.debug(LogMessage.of(() -> "Failed to authorize " + mi + " with authorization manager "
				+ this.authorizationManager + " and authorizationResult " + authorizationResult));
		return handlePostInvocationDenied(object, authorizationResult);
	}
	this.logger.debug(LogMessage.of(() -> "Authorized method invocation " + mi));
	return result;
}
```

## 实现者写什么

在类或方法上写表达式，可以引用参数名和 Bean。解析在首次调用时做：

<!-- src: core/src/main/java/org/springframework/security/authorization/method/PreAuthorizeExpressionAttributeRegistry.java:58-66 -->
```java
@Nullable ExpressionAttribute resolveAttribute(Method method, @Nullable Class<?> targetClass) {
	PreAuthorize preAuthorize = findPreAuthorizeAnnotation(method, targetClass);
	if (preAuthorize == null) {
		return null;
	}
	Expression expression = getExpressionHandler().getExpressionParser().parseExpression(preAuthorize.value());
	MethodAuthorizationDeniedHandler handler = resolveHandler(method, targetClass);
	return new PreAuthorizeExpressionAttribute(expression, handler);
}
```

## 写错了谁来拦

要当心的几处：

- **漏标注解的方法静默放行。** 启动不报错，日志也不会提醒。
- 类内部自己调自己不经过代理，也就不经过拦截器（Spring AOP 代理的通行行为，不在本仓库源码里，推断）。
- 表达式写错，要到那个方法第一次被调用才抛错。
- `@PostAuthorize` 拒绝时，方法里的写库、发消息已经做完。能否回滚看事务和拦截器谁在外层。
- 响应式版不同：标了注解的方法，检查给不出结论时按拒绝处理。没标注解的方法两版都不进拦截器，照样放行。

## 照着写

### 规则

1. 每个业务方法要么写所需权限，要么显式写“公开”；启动时扫一遍，缺了就启动失败。检查：删掉一个注解，启动报出方法名。
2. 注解里的权限名启动时对照权限清单。检查：拼错一个字母，启动失败。
3. 调用方只拿得到包装过的对象，实现类不对外。检查：除装配处外没有 `new` 实现类。
4. 类内部不直接调另一个有权限要求的方法，经包装过的引用调。检查：实现类里没有对受保护方法的直接调用。
5. 没登录和没权限是两种异常；身份取不到、检查出错一律不执行。检查：匿名调用得到前者，低权限得到后者。
6. 数据级权限写进查询条件。查不到和不是你的，对外是同一个回答。检查：拿别人的订单号，得到“订单不存在”。
7. 改状态时“归属和状态对得上”与“改”是一步。检查：并发退款两次只成功一次。
8. 权限在执行之前查，不靠执行完再查返回值来挡写操作。检查：被拒的调用没有留下任何改动。

### 骨架

示意，已编译，未运行（Java 21）。

<!-- skel -->
```java
import java.lang.annotation.*;
import java.lang.reflect.*;
import java.util.*;
import java.util.concurrent.*;
import java.util.function.*;

@Retention(RetentionPolicy.RUNTIME) @Target(ElementType.METHOD)
@interface Requires { String value(); }
@Retention(RetentionPolicy.RUNTIME) @Target(ElementType.METHOD)
@interface Public {}

final class NotLoggedIn extends RuntimeException { NotLoggedIn() { super("请先登录"); } }
final class Forbidden extends RuntimeException { Forbidden() { super("没有权限"); } }
final class NotFound extends RuntimeException { NotFound() { super("订单不存在"); } }

record User(String id, Set<String> permissions) {}

final class Guard {
    private final Supplier<Optional<User>> current;
    private final Set<String> knownPermissions;
    Guard(Supplier<Optional<User>> current, Set<String> knownPermissions) {
        this.current = Objects.requireNonNull(current);
        this.knownPermissions = Set.copyOf(knownPermissions);
    }
    <T> T protect(Class<T> api, T impl) {
        Map<Method, Optional<String>> table = new HashMap<>();
        Map<String, Optional<String>> bySignature = new HashMap<>();
        for (Method m : api.getMethods()) {
            if (Modifier.isStatic(m.getModifiers())) continue;
            Requires r = m.getAnnotation(Requires.class);
            boolean open = m.isAnnotationPresent(Public.class);
            // 规则 1：两个恰好有一个
            if ((r == null) == !open)
                throw new IllegalStateException("缺权限声明或声明了两个：" + api.getSimpleName() + "." + m.getName());
            // 规则 2：权限名要在清单里
            if (r != null && !knownPermissions.contains(r.value()))
                throw new IllegalStateException("未知权限 " + r.value() + "：" + m.getName());
            Optional<String> need = Optional.ofNullable(r).map(Requires::value);
            // 两个父接口声明同一个方法时，代理只认其中一个，要求不一致就不许启动
            Optional<String> other = bySignature.put(m.getName() + Arrays.toString(m.getParameterTypes()), need);
            if (other != null && !other.equals(need))
                throw new IllegalStateException("同一方法的权限声明冲突：" + m.getName());
            table.put(m, need);
        }
        InvocationHandler handler = (proxy, method, args) -> {
            if (method.getDeclaringClass() == Object.class) return method.invoke(impl, args);
            Optional<String> needed = table.get(method);
            // 规则 1：表里没有的方法按拒绝处理
            if (needed == null) throw new Forbidden();
            // 规则 8：执行之前查
            if (needed.isPresent()) {
                // 规则 5：取不到身份和权限不够分开报；取身份抛错则直接抛出，不执行
                User user = current.get().orElseThrow(NotLoggedIn::new);
                if (!user.permissions().contains(needed.get())) {
                    System.out.println("拒绝 " + user.id() + " 调 " + method.getName());
                    throw new Forbidden();
                }
            }
            try { return method.invoke(impl, args); }
            catch (InvocationTargetException e) { throw e.getCause(); }
        };
        return api.cast(Proxy.newProxyInstance(api.getClassLoader(), new Class<?>[] {api}, handler));
    }
}
enum Status { PAID, REFUNDED }
record Order(String id, String ownerId, Status status) {}

interface OrderService {
    @Requires("order:read") Order view(String orderId);
    @Requires("order:refund") void refund(String orderId);
    @Requires("order:refund") int refundAll(List<String> orderIds);
    @Public String shippingPolicy();
}
final class OrderServiceImpl implements OrderService {
    private final ConcurrentMap<String, Order> orders;
    private final Supplier<Optional<User>> current;
    private OrderService self;
    OrderServiceImpl(ConcurrentMap<String, Order> orders, Supplier<Optional<User>> current) {
        this.orders = orders;
        this.current = current;
    }
    void bind(OrderService wrapped) { this.self = wrapped; }

    // 规则 6：按“订单号加归属人”查，别人的单子等于不存在
    private Order mine(String orderId) {
        String me = current.get().orElseThrow(NotLoggedIn::new).id();
        Order o = orders.get(orderId);   // 数据库里写成 WHERE id=? AND owner_id=?
        if (o == null || !o.ownerId().equals(me)) throw new NotFound();
        return o;
    }
    public Order view(String orderId) { return mine(orderId); }

    public void refund(String orderId) {
        Order o = mine(orderId);
        Order paid = new Order(o.id(), o.ownerId(), Status.PAID);
        // 规则 7：状态和归属对得上才改，一步完成
        if (!orders.replace(orderId, paid, new Order(o.id(), o.ownerId(), Status.REFUNDED)))
            throw new IllegalStateException("订单当前状态不能退款");
    }
    public int refundAll(List<String> orderIds) {
        // 规则 4：经包装过的引用调
        orderIds.forEach(self::refund);
        return orderIds.size();
    }
    public String shippingPolicy() { return "七天内发货"; }
}
final class Wiring {
    // 规则 3：实现类只在这里创建，外面只拿到接口
    static OrderService orderService(ConcurrentMap<String, Order> db, Supplier<Optional<User>> current) {
        var impl = new OrderServiceImpl(db, current);
        var guard = new Guard(current, Set.of("order:read", "order:refund"));
        OrderService wrapped = guard.protect(OrderService.class, impl);
        impl.bind(wrapped);
        return wrapped;
    }
}
final class App {
    public static void main(String[] args) {
        var db = new ConcurrentHashMap<String, Order>(Map.of("o1", new Order("o1", "u1", Status.PAID)));
        var user = new User("u1", Set.of("order:read", "order:refund"));
        OrderService orders = Wiring.orderService(db, () -> Optional.of(user));
        orders.refund("o1");
        System.out.println(orders.view("o1"));
    }
}
```

### 边界情况

- 扫描范围：只扫传给 `protect` 的接口（含继承来的方法和重载）。忘了套 `protect` 的服务、实现类上接口以外的方法都扫不到，靠规则 3 挡。
- 空输入或 null：订单号为 null 时 `ConcurrentHashMap` 抛错，不会放行；身份缺失按未登录。
- 重复或重入：重复退款状态不匹配，抛错。
- 并发：权限表装配后不再改；退款用带旧值的替换。
- 失败或超时：取身份或业务抛错原样抛出。检查通过后权限又被撤销的，这一次仍会做完。
- 数量或时间上限：`refundAll` 骨架没有限条数，中途失败时前面的已退款；业务里要限条数并按单记结果。
- 长时间运行：权限取自每次调用时的身份。身份对象如果缓存在会话里，改权限后要让它失效。
- 异步线程：`current` 取不到时按未登录拒绝；要带过去看 [进门绑好上下文](../../spring/x14/S31-bound-context.md)。

### 和规格卡不一样的地方

- 规格卡要求漏声明的扩展点构建失败。框架是静默放行。听规格卡：启动扫描，缺了就失败。
- 规格卡倾向用类型凭证让错误调用写不出来。权限按用户在运行时变化，编译期给不出凭证；这里照本页，运行时查，装配时核对声明。
- 规格卡要求包装层是唯一入口。自调用会绕过代理，听规格卡：规则 3、4。
