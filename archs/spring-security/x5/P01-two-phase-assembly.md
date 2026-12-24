# 先全部登记准备、再全部落地的装配（AbstractConfiguredSecurityBuilder）

[← 返回](README.md) · [规格卡](../../../shapes/examples/P01-myluncher.md) · 实例 [`Z08-01`](cases/Z08-01.md)，部分

## 什么时候照它写

一个对象由好几个模块一起拼出来，模块之间要先互相交代（放一些共享的东西），全部交代完才能各自往里装。
业务例子：支付网关的请求检查链，由限流、验签、权限几个模块拼装，验签模块要先告诉别人公钥放在哪。
别用：模块之间不用互相传东西时，用[步骤登记成清单逐个跑](../../spring/x5/P01-listed-steps.md)。

## 框架固定的流程

总方法是 `final`：先全部 `init`，再全部 `configure`，最后造对象。

<!-- src: config/src/main/java/org/springframework/security/config/annotation/AbstractConfiguredSecurityBuilder.java:329-342 -->
```java
protected final O doBuild() {
	synchronized (this.configurers) {
		this.buildState = BuildState.INITIALIZING;
		beforeInit();
		init();
		this.buildState = BuildState.CONFIGURING;
		beforeConfigure();
		configure();
		this.buildState = BuildState.BUILDING;
		O result = performBuild();
		this.buildState = BuildState.BUILT;
		return result;
	}
}
```

`init` 期间新登记进来的模块，下一轮补做，直到没有新的：

<!-- src: config/src/main/java/org/springframework/security/config/annotation/AbstractConfiguredSecurityBuilder.java:368-380 -->
```java
private void init() {
	Collection<SecurityConfigurer<O, B>> configurers = getConfigurers();
	for (SecurityConfigurer<O, B> configurer : configurers) {
		configurer.init((B) this);
	}
	while (!this.configurersAddedInInitializing.isEmpty()) {
		List<SecurityConfigurer<O, B>> toInit = this.configurersAddedInInitializing;
		this.configurersAddedInInitializing = new ArrayList<>();
		for (SecurityConfigurer<O, B> configurer : toInit) {
			configurer.init((B) this);
		}
	}
}
```

登记时的规则：进入配置阶段后再登记抛错；默认同一个类再登记会顶掉旧的。

<!-- src: config/src/main/java/org/springframework/security/config/annotation/AbstractConfiguredSecurityBuilder.java:208-220 -->
```java
if (this.buildState.isConfigured()) {
	throw new IllegalStateException("Cannot apply " + configurer + " to already built object");
}
List<SecurityConfigurer<O, B>> configs = null;
if (this.allowConfigurersOfSameType) {
	configs = this.configurers.get(clazz);
}
configs = (configs != null) ? configs : new ArrayList<>(1);
configs.add(configurer);
this.configurers.put(clazz, configs);
if (this.buildState.isInitializing()) {
	this.configurersAddedInInitializing.add(configurer);
}
```

## 实现者写什么

每个模块实现两个方法：`init` 里放共享对象、登记依赖的模块；`configure` 里取共享对象、往构建器里装东西。顺序只是登记顺序，不能声明先后，所以凡是别人要用的东西必须在 `init` 放好。

## 写错了谁来拦

晚登记抛 `IllegalStateException`，第二次 `build` 抛错。同类顶掉旧的没有提示。共享对象重复放会直接覆盖，取不到返回 null（`AbstractConfiguredSecurityBuilder.java:175-187`），都不报错。另外两处要当心：

`getOrBuild` 把构建异常只记 debug 日志，返回 null：

<!-- src: config/src/main/java/org/springframework/security/config/annotation/AbstractConfiguredSecurityBuilder.java:104-115 -->
```java
public O getOrBuild() {
	if (!isUnbuilt()) {
		return getObject();
	}
	try {
		return build();
	}
	catch (Exception ex) {
		this.logger.debug("Failed to perform build. Returning null", ex);
		return null;
	}
}
```

认证管理器一个提供者都没有、也没有父级时，造出来是 null 而不是报错：

<!-- src: config/src/main/java/org/springframework/security/config/annotation/authentication/builders/AuthenticationManagerBuilder.java:225-230 -->
```java
protected ProviderManager performBuild() {
	if (!isConfigured()) {
		this.logger.debug("No authenticationProviders and no parentAuthenticationManager defined. Returning null.");
		return null;
	}
	ProviderManager providerManager = new ProviderManager(this.authenticationProviders,
```

## 照着写

### 规则

1. 全部模块 `prepare` 完才开始任何一个 `apply`。检查：第一个 `apply` 能读到最后一个模块放的东西。
2. 共享对象取不到就抛错，重复放也抛错。检查：去掉提供方模块，启动失败。
3. 同一个模块登记两次报错，不悄悄顶掉。检查：重复登记启动失败。
4. 开始装配后不再接受登记，一个装配器只能建一次。检查：建完再登记抛错。
5. 任一步失败整体失败，异常抛给启动方，不返回 null 或半成品。检查：让一个模块抛错，进程起不来。
6. 一条检查都没装上、或必备模块缺席就报错，必备名单写在装配方代码里。检查：空清单启动失败；只去掉验签模块也启动失败。
7. 建出的链没有任何检查给出结论时拒绝。检查：没人认领的请求被拒。

### 骨架

示意，已编译，未运行（Java 21）。

<!-- skel -->
```java
import java.util.*;

enum Verdict { ALLOW, DENY, ABSTAIN }
record PayRequest(String path, String merchant, byte[] body) { }
interface Check { Verdict check(PayRequest r); }

final class Assembly {
    private final Map<Class<?>, Object> shared = new HashMap<>();
    private final List<Check> checks = new ArrayList<>();
    private final Map<String, Module> modules = new LinkedHashMap<>();
    private boolean started;

    // 规则 3、4：重复和晚到都报错
    void register(Module m) {
        if (started) throw new IllegalStateException("装配已经开始: " + m.name());
        if (modules.putIfAbsent(m.name(), m) != null) throw new IllegalStateException("模块重复: " + m.name());
    }
    // 规则 2：重复放报错
    <T> void share(Class<T> type, T value) {
        if (shared.putIfAbsent(type, Objects.requireNonNull(value)) != null) {
            throw new IllegalStateException("共享对象重复: " + type.getSimpleName());
        }
    }
    // 规则 2：取不到抛错
    <T> T need(Class<T> type) {
        Object v = shared.get(type);
        if (v == null) throw new IllegalStateException("缺少共享对象: " + type.getSimpleName());
        return type.cast(v);
    }
    void add(Check c) { checks.add(Objects.requireNonNull(c)); }
    // 规则 6：只数检查条数挡不住「验签没装、权限装了」
    void requireModule(String name) {
        if (!modules.containsKey(name)) throw new IllegalStateException("缺少必备模块: " + name);
    }

    // 规则 4：只能建一次
    Gate build() {
        if (started) throw new IllegalStateException("只能建一次");
        started = true;
        // 规则 1：先全部准备，再全部落地
        // 规则 5：异常不接，直接抛给启动方
        for (Module m : modules.values()) m.prepare(this);
        for (Module m : modules.values()) m.apply(this);
        // 规则 6：空链不算成功
        if (checks.isEmpty()) throw new IllegalStateException("一条检查都没有");
        return new Gate(checks);
    }
}

interface Module {
    String name();
    default void prepare(Assembly a) { }
    void apply(Assembly a);
}

final class Gate {
    private final List<Check> checks;
    Gate(List<Check> checks) { this.checks = List.copyOf(checks); }
    boolean admit(PayRequest r) {
        boolean allowed = false;
        for (Check c : checks) {
            Verdict v = c.check(r);
            if (v == Verdict.DENY || v == null) return false;
            if (v == Verdict.ALLOW) allowed = true;
        }
        // 规则 7：没人说允许就拒绝
        return allowed;
    }
}

interface KeyRing { boolean verify(String merchant, byte[] body); }
interface Permissions { boolean mayPay(String merchant, String path); }

record SignatureModule(KeyRing keys) implements Module {
    public String name() { return "验签"; }
    public void prepare(Assembly a) { a.share(KeyRing.class, keys); }
    public void apply(Assembly a) {
        KeyRing k = a.need(KeyRing.class);
        a.add(r -> k.verify(r.merchant(), r.body()) ? Verdict.ABSTAIN : Verdict.DENY);
    }
}

record PermissionModule(Permissions permissions) implements Module {
    public String name() { return "权限"; }
    public void apply(Assembly a) {
        a.add(r -> permissions.mayPay(r.merchant(), r.path()) ? Verdict.ALLOW : Verdict.DENY);
    }
}

final class PaymentBoot {
    static Gate start(List<Module> fromAllTeams) {
        Assembly a = new Assembly();
        fromAllTeams.forEach(a::register);
        // 规则 6：必备名单不由各团队交来的清单决定
        List.of("验签", "权限").forEach(a::requireModule);
        return a.build();
    }
}

record PaymentEntry(Gate gate) {
    int pay(PayRequest r) { return gate.admit(r) ? 200 : 403; }
}
```

### 边界情况

- 空输入或 null：空清单启动失败；检查返回 null 按拒绝；检查抛异常向上抛，请求不会放行。
- 重复或重入：同名模块、第二次建都报错。
- 并发：装配在启动线程里做；建出的 `Gate` 不可变。检查本身要线程安全。
- 失败或超时后结果不明：装配失败就不启动，不做部分回退。模块若占了外部资源，业务里要在启动失败时释放。
- 数量或时间上限：不涉及：启动时一次性完成。
- 长时间运行：不涉及。
- `prepare` 里追加登记：骨架在开始后一律拒绝。确实需要模块带出模块时，照框架那样另开一个待办队列轮到空为止。

### 和规格卡不一样的地方

- 规格卡是单轮、带顺序号。这里照本页分两轮：模块要先交换东西，单轮下只能靠顺序号硬排。
- 规格卡有按清单跳过和提前结束。装配期听本页：不跳过，缺一块就失败。
