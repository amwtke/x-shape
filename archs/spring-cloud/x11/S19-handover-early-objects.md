# 启动早期建好的对象原样移交（Vault 引导登记）

[← 返回](README.md) · [规格卡](../../../shapes/S19-settle-at-boundary.md) · 实例 [`Z30-11`](cases/Z30-11.md)，部分 · [直接看「照着写」](#照着写)

## 什么时候照它写

正式容器还没建好，就得先建出客户端、会话、续期器并用起来；容器就绪后，业务代码用的必须是同一批对象，应用停止时一个不漏地关掉。
业务例子：支付服务启动读配置时，先登录密钥服务取数据库密码、申请租约；起来以后支付签名用同一个密钥客户端，不重复登录、不重复申请。
别用：攒的是等人处理的事件或任务（不是对象本身），看 [就绪前先存着](../../spring/x11/S19-buffer-until-ready.md)；对象可以等容器建好再建，就让容器建。

## 框架固定的流程

登记做两件事：把建法放进引导登记处（同类型已有就不覆盖，第一次取的时候才建）；再挂一个「引导上下文关闭」的监听。监听触发时，容器里没有同名的，就取出那个实例注册为单例。

<!-- src: spring-cloud-vault/spring-cloud-vault-config/src/main/java/org/springframework/cloud/vault/config/VaultConfigDataLoader.java:374-406 -->
```java
static <T> void registerIfAbsent(ConfigurableBootstrapContext bootstrap, String beanName, Class<T> instanceType,
		Function<BootstrapContext, T> instanceSupplier, Consumer<ConfigurableApplicationContext> contextCustomizer,
		Collection<String> dependsOn) {

	bootstrap.registerIfAbsent(instanceType, instanceSupplier::apply);

	bootstrap.addCloseListener(event -> {

		GenericApplicationContext gac = (GenericApplicationContext) event.getApplicationContext();

		ConfigurableListableBeanFactory factory = gac.getBeanFactory();

		if (factory.containsSingleton(beanName) || factory.containsBeanDefinition(beanName)) {
			return;
		}

		contextCustomizer.accept(gac);
		T instance = event.getBootstrapContext().get(instanceType);

		factory.registerSingleton(beanName, instance);

		if (instance instanceof DisposableBean db) {

			if (factory instanceof DefaultSingletonBeanRegistry dsbr) {
				dsbr.registerDisposableBean(beanName, db);

				for (String dependencyName : dependsOn) {
					dsbr.registerDependentBean(dependencyName, beanName);
				}
			}
		}
	});
}
```

建的时候就要能用，所以初始化在早期做完，交出去的包装类把初始化方法写成空的，免得做第二遍。

<!-- src: spring-cloud-vault/spring-cloud-vault-config/src/main/java/org/springframework/cloud/vault/config/VaultConfigDataLoader.java:475-490 -->
```java
void registerClientHttpRequestFactoryWrapper() {
	registerIfAbsent(this.bootstrap, "clientHttpRequestFactoryWrapper", ClientFactoryWrapper.class, () -> {

		ClientHttpRequestFactory factory = this.configuration.createClientHttpRequestFactory();

		// early initialization
		try {
			new ClientFactoryWrapper(factory).afterPropertiesSet();
		}
		catch (Exception e) {
			ReflectionUtils.rethrowRuntimeException(e);
		}

		return new NonInitializingClientFactoryWrapper(factory);
	});
}
```

要续期、要后台线程的两样东西，移交时多一个动作：让正式容器注册停机钩子。续期器和会话管理器还列出依赖的名字，关闭时排在这些依赖前面。早期一直没人取过的对象，在移交时才第一次建。

<!-- src: spring-cloud-vault/spring-cloud-vault-config/src/main/java/org/springframework/cloud/vault/config/VaultConfigDataLoader.java:263-283 -->
```java
private void registerSecretLeaseContainer(ConfigurableBootstrapContext bootstrap,
		VaultConfiguration vaultConfiguration) {
	registerIfAbsent(bootstrap, "secretLeaseContainer", SecretLeaseContainer.class, ctx -> {

		SessionManager sessionManager = ctx.isRegistered(SessionManager.class) ? ctx.get(SessionManager.class)
				: null;
		SecretLeaseContainer container = vaultConfiguration.createSecretLeaseContainer(ctx.get(VaultTemplate.class),
				() -> ctx.get(TaskSchedulerWrapper.class).getTaskScheduler(), sessionManager);

		try {
			container.afterPropertiesSet();
		}
		catch (Exception e) {
			ReflectionUtils.rethrowRuntimeException(e);
		}
		container.start();

		return container;
	}, ConfigurableApplicationContext::registerShutdownHook,
			List.of("vaultTaskScheduler", "vaultSessionManager", "reactiveVaultSessionManager"));
}
```

早期对象拿不到正式容器才有的东西。要补接的，另挂一个监听在同一个边界补上。

<!-- src: spring-cloud-vault/spring-cloud-vault-config/src/main/java/org/springframework/cloud/vault/config/VaultConfigDataLoader.java:156-162 -->
```java
if (location.getSecretBackendMetadata() instanceof ApplicationEventPublisherAware) {

	bootstrap.addCloseListener(event -> {
		((ApplicationEventPublisherAware) location.getSecretBackendMetadata())
			.setApplicationEventPublisher(event.getApplicationContext());
	});
}
```

框架的坑：

- 只有实现 `DisposableBean` 的实例会登记销毁回调和依赖顺序。
- 直接注册单例不走容器的初始化流程，要初始化的必须自己先做完。
- 每调一次 `registerIfAbsent` 就多挂一个监听，靠移交前的同名检查挡住第二次。
- 同名检查只看移交那一刻。按 Spring Boot 4.2.1 的启动顺序，这时业务的配置类还没读进来（读过 `SpringApplication.prepareContext`，不在本仓库）。
- 之后才登记的同名定义会顶掉移交来的单例：Spring 先销毁这个单例，再按定义建（读过 Spring Framework 7.1.1 的 `DefaultListableBeanFactory.registerBeanDefinition`，不在本仓库）。所以业务里不要定义同名 bean 来“补充”它。
- 这套移交只在引导上下文正常关闭时发生；启动在这之前失败，监听不会跑（同上，读 Spring Boot 得出）。

## 实现者写什么

给出名字、类型、建法，需要时给容器定制动作和「它依赖谁」的名字表。这些登记方法是包内静态方法，只供本模块用。建法里取别的早期对象用 `ctx.get(类型)`，像上面的续期器那样。

## 写错了谁来拦

- 依赖名写漏或写错：没有检查，只影响关闭先后。
- 正式容器里已有同名：静默返回，不移交，没有日志。
- 取了没登记过的类型：引导登记处抛异常（Spring Boot 的行为）。

## 照着写

### 规则

1. 早期对象只经登记处建，一个名字只建一次。检查：并发取两次，建法只跑一次。
2. 移交的是同一个实例，不重建；初始化在建法里做完。检查：正式容器取出的与早期取出的 `==`。
3. 关闭责任一起交：建出来的可关对象全部进正式容器的关闭名单，一个关失败不挡其余。检查：停机后每个对象恰好关一次。
4. 依赖一律在建法里从登记处取，关闭按建成顺序倒过来。检查：建法里没有私自 `new` 另一个早期对象。
5. 正式容器已有同名的，对外用它自己的；早期那个记日志，仍然进关闭名单（已经有东西在用它，不能当场丢下不管）。检查：重名时两个都在停机时关掉。
6. 移交要么全成，要么全关并让启动失败；移交前启动失败也要走同一个清理。检查：让某个建法抛错，已建的都被关。
7. 移交只做一次，之后登记处不再登记、不再建。检查：移交后再取抛异常。
8. 早期缺的能力（发事件、记指标）在移交时补接；补接之前不指望事件送得到。检查：补接点只有移交处。

### 骨架

示意，已编译并跑过下面“骨架跑过哪些”列的情形（Java 21）。

<!-- skel -->
```java
import java.util.*;
import java.util.function.Consumer;
import java.util.function.Function;

final class KeyClient implements AutoCloseable {
    private volatile Consumer<String> events = e -> { };   // 早期没有事件总线
    private final String token;
    KeyClient(String address) { token = "登录@" + address; }   // 规则 2：建出来就能用
    void attach(Consumer<String> sink) { events = sink; }
    String sign(String orderId) { events.accept("签名 " + orderId); return token + ":" + orderId; }
    @Override public void close() { System.out.println("注销会话"); }
}

final class LeaseKeeper implements AutoCloseable {
    private final KeyClient client;
    LeaseKeeper(KeyClient client) { this.client = client; }
    String dbPassword() { return client.sign("db"); }
    @Override public void close() { System.out.println("退租，会话此时还活着"); }
}

/** 正式容器：只认名字和关闭名单。 */
final class App implements AutoCloseable {
    private final Map<String, Object> beans = new HashMap<>();
    private final Deque<AutoCloseable> closers = new ArrayDeque<>();

    synchronized void define(String name, AutoCloseable own) {   // 容器自己的对象
        beans.put(name, own);
        closers.push(own);
    }

    synchronized void takeOver(String name, AutoCloseable early) {
        // 规则 5：重名时对外用原有的，早期的仍登记关闭
        if (beans.putIfAbsent(name, early) != null) System.err.println("重名，未移交: " + name);
        closers.push(early);                              // 规则 3
    }

    synchronized Object get(String name) { return Objects.requireNonNull(beans.get(name), name); }

    @Override public synchronized void close() {          // 停机钩子和手工关可能同时到
        while (!closers.isEmpty()) Early.quietly(closers.pop());
    }
}

final class Early {
    private final Map<String, Function<Early, AutoCloseable>> recipes = new LinkedHashMap<>();
    private final Map<String, AutoCloseable> built = new LinkedHashMap<>();   // 按建成先后
    private boolean done;

    synchronized void register(String name, Function<Early, AutoCloseable> recipe) {
        open();
        recipes.putIfAbsent(name, recipe);
    }

    // 规则 1：加锁，建过就直接给
    synchronized AutoCloseable get(String name) {
        open();
        AutoCloseable it = built.get(name);
        if (it == null) {
            it = Objects.requireNonNull(recipes.get(name), "没登记: " + name).apply(this);
            built.put(name, Objects.requireNonNull(it, name));   // 依赖先建成，排在前面
        }
        return it;
    }

    synchronized void handOver(App app, Consumer<String> events) {
        open();
        try {
            recipes.keySet().forEach(this::get);          // 没用过的也在这里建出来
            ((KeyClient) get("keyClient")).attach(events);   // 规则 8
        } catch (RuntimeException | Error e) {            // 依赖成环抛的是 Error
            abort();                                      // 规则 6：一个都还没交出去
            throw e;
        }
        built.forEach(app::takeOver);                     // 规则 3、4：名单后进先出
        done = true;                                      // 规则 7
    }

    synchronized void abort() {
        if (done) return;
        done = true;
        List<AutoCloseable> all = new ArrayList<>(built.values());
        all.reversed().forEach(Early::quietly);
    }

    private void open() { if (done) throw new IllegalStateException("早期登记处已关闭"); }

    static void quietly(AutoCloseable c) {
        try { c.close(); } catch (Exception | Error e) { System.err.println("关闭失败: " + e); }
    }
}

final class PaymentBoot {
    /** own：容器自己已有的对象；rest：移交之后的启动步骤。 */
    static App start(String vaultAddress, Consumer<String> events,
                     Map<String, AutoCloseable> own, Consumer<App> rest) {
        Early early = new Early();
        early.register("keyClient", r -> new KeyClient(vaultAddress));
        // 规则 4：依赖从登记处取
        early.register("leaseKeeper", r -> new LeaseKeeper((KeyClient) r.get("keyClient")));
        App app = new App();
        own.forEach(app::define);
        // 规则 3：停机时关；启动途中收到停机信号也关
        Runtime.getRuntime().addShutdownHook(new Thread(() -> { early.abort(); app.close(); }));
        try {
            String password = ((LeaseKeeper) early.get("leaseKeeper")).dbPassword();   // 启动期就在用
            Objects.requireNonNull(password);
            early.handOver(app, events);
            rest.accept(app);
        } catch (RuntimeException | Error e) {
            early.abort();                                // 规则 6：移交前失败
            app.close();                                  // 规则 6：移交后失败
            throw e;
        }
        return app;
    }

    static String pay(App app, String orderId) {
        return ((KeyClient) app.get("keyClient")).sign(orderId);   // 规则 2：同一个实例
    }
}
```

### 骨架跑过哪些

从页面抽出骨架原样编译运行（Java 21），测试代码没有进仓库：并发取同一个名字只建一次；移交后拿到的是同一个实例；停机按依赖倒序、每个关一次，连关两次和两个线程同时关不重复；一个关闭抛异常或 `Error` 不挡其余；容器已有同名时对外用自己的、两个都关；建法抛异常、返回 null、依赖成环、移交前和移交后的启动步骤失败，已建的都关掉；移交后再取抛异常；进程正常退出时钩子关一次。**没接过真实容器和密钥服务。**

### 边界情况

- 空输入或 null：建法返回 null、取没登记的名字都抛异常，启动失败。
- 重复与重入：同名登记第二次忽略；建法里取依赖是同一线程重入锁，可以。骨架没有查循环依赖，成环会栈溢出，启动失败（已建的照样关）。
- 半成品：建法拿到资源后自己又抛错的，登记处还不认识它，建法里要先关掉再抛。同一个对象不要用两个名字登记，否则关两次。
- 并发：登记处的方法全部加锁，建得慢会挡住别的取用。
- 失败或结果不明：登录超时由客户端自己设超时；超时后服务端可能已发了租约，靠租约到期回收。
- 上限：不涉及：对象个数由代码写死。
- 长时间运行：续期和会话过期不归这套管。停机钩子只管进程收到停机信号；被强杀时什么都关不了，靠租约到期回收。建法要带超时，卡住的建法会让钩子一起等。
- 关闭挂住：会挡住排在后面的，骨架没有限时。

### 和规格卡不一样的地方

实例记“部分”：“先记一笔、到一个固定边界再移交”是有的；缺的是给使用者的登记入口、填错的检查、由引擎统一循环处理和失败处理。

- 规格卡是一个边界、由引擎把记录循环清空、带失败处理。框架这里是每样东西挂一个关闭监听，一个个交。业务代码听规格卡：由登记处在一处交完，失败就全关。
- 规格卡的登记入口给使用者用，填错在构建时报错。框架的入口是包内方法，依赖名不检查。业务代码听规格卡的方向：依赖从登记处取，不手写名字表。
- 规格卡记下的是「以后要做的事」，这里记下的是已经建好并用过的对象，边界上做的是换主人。这里照本页：交同一个实例，关闭责任跟着走。
