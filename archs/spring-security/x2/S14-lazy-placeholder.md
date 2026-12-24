# 依赖还没好，先放个占位（DeferringMethodInterceptor）

[← 返回](README.md) · [规格卡](../../../shapes/S14-deferred-readiness.md) · 实例 [`Z08-09`](cases/Z08-09.md)，部分 · [`Z08-07`](cases/Z08-07.md)，部分 · [直接看「照着写」](#照着写)

## 什么时候照它写

检查器、拦截器很早就要被别人拿去装配，可它依赖的东西（用户库、策略仓库）这时还建不出来，或两边互相依赖。先交一个同接口的占位，第一次真用到才取真身。
业务例子：审批系统的权限拦截器要先挂到所有方法上，而权限规则服务又依赖审批服务本身。
什么时候别用：依赖能按顺序先建好时，直接排启动顺序，见 [按依赖排先后](../../spring/x2/S14-depends-on.md)。依赖是别的系统过一阵才给的，按[规格卡](../../../shapes/S14-deferred-readiness.md)做挂起重试。

## 框架固定的流程

装配时只登记「切在哪」和「怎么取真身」，不创建真身，也就不把它的依赖提前拉起来。

<!-- src: config/src/main/java/org/springframework/security/config/annotation/method/configuration/PrePostMethodSecurityConfiguration.java:174-180 -->
```java
@Bean
@Role(BeanDefinition.ROLE_INFRASTRUCTURE)
static MethodInterceptor preAuthorizeAuthorizationMethodInterceptor(
		ObjectProvider<PrePostMethodSecurityConfiguration> _prePostMethodSecurityConfiguration) {
	return new DeferringMethodInterceptor<>(preAuthorizePointcut,
			() -> _prePostMethodSecurityConfiguration.getObject().preAuthorizeMethodInterceptor);
}
```

占位把取真身的函数包成只取一次。调用时原样转交。

<!-- src: config/src/main/java/org/springframework/security/config/annotation/method/configuration/DeferringMethodInterceptor.java:36-45 -->
```java
DeferringMethodInterceptor(Pointcut pointcut, Supplier<M> delegate) {
	this.pointcut = pointcut;
	this.delegate = SingletonSupplier.of(delegate);
}

@Nullable
@Override
public Object invoke(@NonNull MethodInvocation invocation) throws Throwable {
	return this.delegate.get().invoke(invocation);
}
```

注意取排序值也会触发取真身，所以「首次使用」可能比你想的早。

<!-- src: config/src/main/java/org/springframework/security/config/annotation/method/configuration/DeferringMethodInterceptor.java:57-60 -->
```java
@Override
public int getOrder() {
	return this.delegate.get().getOrder();
}
```

认证管理器是另一个例子：正在建造中又被索取时，返回占位，避免无限递归。

<!-- src: config/src/main/java/org/springframework/security/config/annotation/authentication/configuration/AuthenticationConfiguration.java:111-128 -->
```java
public AuthenticationManager getAuthenticationManager() {
	if (this.authenticationManagerInitialized) {
		return this.authenticationManager;
	}
	AuthenticationManagerBuilder authBuilder = this.applicationContext.getBean(AuthenticationManagerBuilder.class);
	if (this.buildingAuthenticationManager.getAndSet(true)) {
		return new AuthenticationManagerDelegator(authBuilder);
	}
	for (GlobalAuthenticationConfigurerAdapter config : this.globalAuthConfigurers) {
		authBuilder.apply(config);
	}
	this.authenticationManager = authBuilder.build();
	if (this.authenticationManager == null) {
		this.authenticationManager = getAuthenticationManagerBean();
	}
	this.authenticationManagerInitialized = true;
	return this.authenticationManager;
}
```

占位第一次被调用时加锁取成品，之后直接转发。

<!-- src: config/src/main/java/org/springframework/security/config/annotation/authentication/configuration/AuthenticationConfiguration.java:243-253 -->
```java
public Authentication authenticate(Authentication authentication) throws AuthenticationException {
	if (this.delegate != null) {
		return this.delegate.authenticate(authentication);
	}
	synchronized (this.delegateMonitor) {
		if (this.delegate == null) {
			this.delegate = this.delegateBuilder.getObject();
			this.delegateBuilder = null;
		}
	}
	return this.delegate.authenticate(authentication);
```

## 实现者写什么

占位实现和真身同一个接口，构造时只拿「怎么取真身」（一个 `Supplier` 或构建器），拦截器那个另带一个静态切点。业务代码拿到占位就当真身用，不该知道差别。

## 写错了谁来拦

没人提前拦。依赖缺失、循环、配错，要到第一次取真身才暴露；没有东西在启动时取它的话，可能是上线后的第一个请求。占位的切点和真身的切点是两处各算一份，不一致也没人核对。构建器从没开始建就来取成品，抛 `IllegalStateException`；这里不等待、不重试。

## 照着写

### 规则

1. 占位和真身同一个接口，调用方分不出来。检查：调用方代码只出现接口名。
2. 真身只建一次，并发首次调用也只建一次。检查：多线程首调，工厂执行次数为 1。
3. 取不到真身时拒绝，绝不放行。检查：工厂抛异常，判定结果是拒绝。
4. 失败不缓存，下次调用再试；成功才缓存。检查：工厂第一次抛错、第二次成功，第二次调用正常。
5. 建造中又绕回自己要报错（拒绝），不能递归到栈溢出，也不能返回空。检查：工厂里调自己，得到拒绝。
6. 应用就绪后主动预热一次，失败就不对外开放。检查：缺依赖时启动失败，而不是首个请求失败。
7. 构造占位不许触发建造，排序、打印、判等也不许。检查：装配完工厂执行次数为 0。

### 骨架

示意，已编译，未运行（Java 21）。

<!-- skel -->
```java
import java.util.*;
import java.util.function.Supplier;

record Actor(String id, Set<String> roles) {}
interface Authorizer { boolean allows(Actor actor, String action); }   // 规则 1

final class DeferredAuthorizer implements Authorizer {
    private final Supplier<Authorizer> factory;
    private final int order;                             // 规则 7：排序值自带，不问真身
    private volatile Authorizer target;
    private boolean building;

    DeferredAuthorizer(int order, Supplier<Authorizer> factory) {
        this.order = order;
        this.factory = Objects.requireNonNull(factory);  // 规则 7：只存工厂
    }
    int order() { return order; }

    Authorizer resolve() {
        Authorizer t = target;
        if (t != null) return t;
        synchronized (this) {                            // 规则 2
            if (target != null) return target;
            // 规则 5：同一线程绕回来
            if (building) throw new IllegalStateException("权限服务循环依赖");
            building = true;
            try {
                Authorizer made = factory.get();
                if (made == null || made == this) throw new IllegalStateException("工厂没给出真身");
                target = made;                           // 规则 4：成功才缓存
                return made;
            } finally { building = false; }              // 规则 4：失败后可重试
        }
    }

    @Override public boolean allows(Actor actor, String action) {
        if (actor == null || action == null) return false;
        try {
            return resolve().allows(actor, action);
        } catch (RuntimeException e) {                   // 规则 3：取不到就拒绝
            System.err.println("权限判定失败，按拒绝处理: " + e.getMessage());
            return false;
        }
    }
    @Override public String toString() { return "DeferredAuthorizer"; }  // 规则 7
}

final class RuleService implements Authorizer {
    private final Map<String, String> roleByAction;
    RuleService(Map<String, String> roleByAction) {
        if (roleByAction.isEmpty()) throw new IllegalStateException("没有任何权限规则");
        this.roleByAction = Map.copyOf(roleByAction);
    }
    @Override public boolean allows(Actor actor, String action) {
        String role = roleByAction.get(action);
        return role != null && actor.roles().contains(role);   // 没登记的动作拒绝
    }
}

final class ApprovalService {                            // 调用方：放在做事之前
    private final Authorizer authorizer;                 // 规则 1
    ApprovalService(Authorizer authorizer) { this.authorizer = authorizer; }
    boolean approve(Actor actor, String expenseId) {
        if (!authorizer.allows(actor, "expense.approve")) return false;
        System.out.println("已审批 " + expenseId);
        return true;
    }
}

final class Boot {                                       // 装配
    static ApprovalService start(Supplier<Map<String, String>> ruleStore) {
        DeferredAuthorizer deferred =
                new DeferredAuthorizer(100, () -> new RuleService(ruleStore.get()));
        ApprovalService service = new ApprovalService(deferred);  // 这时还没建真身
        deferred.resolve();                              // 规则 6：就绪后预热，失败即启动失败
        return service;                                  // 返回之后才对外开放
    }
}
```

### 边界情况

- 空输入：`actor` 或 `action` 为 null 拒绝。
- 并发：首次建造在锁里，其他线程等它；建成后无锁读。
- 重入：同一线程绕回来抛错，被 `allows` 接住按拒绝处理。跨线程的互相等待骨架没有处理，工厂里不要等别的线程。
- 失败或超时：工厂抛错按拒绝，下次再试。持续失败时每次都重建，业务里要加间隔或熔断。工厂卡住没有超时，锁上的线程会一起卡。
- 长时间运行：真身建成后不更换；规则要热更新时在 `RuleService` 内部做。

### 和规格卡不一样的地方

- 规格卡要求依赖没好就挂起，好了再通知唤醒。这里没有挂起和通知，只是推迟到第一次使用。**这里照本页**：只适用于同进程内的装配顺序问题。跨系统等结果听规格卡。
- 规格卡的聚合要求部件全到齐才算就绪。占位本身不保证这点，用规则 6 的预热补上。
