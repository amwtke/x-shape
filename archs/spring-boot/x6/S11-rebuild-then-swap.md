# 证书、规则在运行中换新：先建好试过再换（SslServerCustomizer）

[← 返回](README.md) · [规格卡](../../../shapes/S11-validate-then-commit.md) · 实例 [`Z20-10`](cases/Z20-10.md)，部分；[`Z07-12`](cases/Z07-12.md)，部分 · [直接看「照着写」](#照着写)

部分在哪：`Z20-10` 只验「能不能建出来」，几个主机名分别替换；`Z07-12` 没有独立的整包校验，只有可选的私钥匹配检查。

## 什么时候照它写

本页只管**活对象**：要花时间建、要试、用完要关的东西，如证书、连接池、客户端、编译出来的规则引擎。进程不停把正在被请求使用的那个换掉。业务例子：支付网关的证书快到期，运维换了文件，新连接用新证书，老请求别断。
什么时候别用：换的是纯数据（费率、额度、对照表），用[整张换新](../../own/x6/S11-swap-whole-table.md)，不需要试用、租约和关旧的。启动时分批读几份配置，用 [全部读到才生效](S11-load-all-then-apply.md)。要别的系统配合占用、释放，看 [S10 三段式协商](../../../shapes/S10-three-phase-negotiation.md)。

## 框架固定的流程

启动时按名字建证书包。开了「文件变了就重载」的，把同一个建包函数交给文件监视线程。

<!-- src: core/spring-boot-autoconfigure/src/main/java/org/springframework/boot/autoconfigure/ssl/SslPropertiesBundleRegistrar.java:52-76 -->
```java
	properties.forEach((bundleName, bundleProperties) -> {
		Supplier<SslBundle> bundleSupplier = () -> bundleFactory.apply(bundleProperties, this.resourceLoader);
		try {
			registry.registerBundle(bundleName, bundleSupplier.get());
			if (bundleProperties.isReloadOnUpdate()) {
				Supplier<Set<Path>> pathsSupplier = () -> watchedPaths
					.apply(new Bundle<>(bundleName, bundleProperties));
				watchForUpdates(registry, bundleName, pathsSupplier, bundleSupplier);
			}
		}
		catch (IllegalStateException ex) {
			throw new IllegalStateException("Unable to register SSL bundle '%s'".formatted(bundleName), ex);
		}
	});
}

private void watchForUpdates(SslBundleRegistry registry, String bundleName, Supplier<Set<Path>> pathsSupplier,
		Supplier<SslBundle> bundleSupplier) {
	try {
		this.fileWatcher.watch(pathsSupplier.get(), () -> registry.updateBundle(bundleName, bundleSupplier.get()));
	}
	catch (RuntimeException ex) {
		throw new IllegalStateException("Unable to watch for reload on update", ex);
	}
}
```

`bundleSupplier.get()` 返回以后才轮到 `updateBundle`。这个先后不等于新内容已经验过。私钥和证书对不对得上，只有 PEM 包开了 `verify-keys` 才查：

<!-- src: core/spring-boot-autoconfigure/src/main/java/org/springframework/boot/autoconfigure/ssl/PropertiesSslBundle.java:122-131 -->
```java
if (properties.isVerifyKeys()) {
	Assert.state(pemSslStore != null, "'pemSslStore' must not be null");
	PrivateKey privateKey = pemSslStore.privateKey();
	Assert.state(privateKey != null, "'privateKey' must not be null");
	CertificateMatcher certificateMatcher = new CertificateMatcher(privateKey);
	List<X509Certificate> certificates = pemSslStore.certificates();
	Assert.state(certificates != null, "'certificates' must not be null");
	Assert.state(certificateMatcher.matchesAny(certificates),
			() -> "Private key in %s matches none of the certificates in the chain".formatted(propertyName));
}
```

登记表先换掉自己手里的引用，再逐个通知使用方。没有使用方登记时只打一条警告。

<!-- src: core/spring-boot/src/main/java/org/springframework/boot/ssl/DefaultSslBundleRegistry.java:105-114 -->
```java
void update(SslBundle updatedBundle) {
	Assert.notNull(updatedBundle, "'updatedBundle' must not be null");
	this.bundle = updatedBundle;
	if (this.updateHandlers.isEmpty()) {
		logger.warn(LogMessage.format(
				"SSL bundle '%s' has been updated but may be in use by a technology that doesn't support SSL reloading",
				this.name));
	}
	this.updateHandlers.forEach((handler) -> handler.accept(updatedBundle));
}
```

Netty 这个使用方：新的 `SslProvider` 整个建完，才赋给 `volatile` 字段或放进并发表。默认证书和每个主机名各换各的。握手时现取，所以新握手用新的；已经建好的连接继续用旧上下文（推断，由 Netty 决定）。

<!-- src: module/spring-boot-reactor-netty/src/main/java/org/springframework/boot/reactor/netty/SslServerCustomizer.java:67-85 -->
```java
private void applySecurity(SslContextSpec spec) {
	spec.sslContext(this.sslProvider.getSslContext())
		.setSniAsyncMappings((serverName, promise) -> promise.setSuccess(getSslProvider(serverName)));
}

SslProvider getSslProvider(@Nullable String serverName) {
	return (serverName != null) ? this.serverNameSslProviders.getOrDefault(serverName, this.sslProvider)
			: this.sslProvider;
}

void updateSslBundle(@Nullable String serverName, SslBundle sslBundle) {
	logger.debug("SSL Bundle has been updated, reloading SSL configuration");
	if (serverName == null) {
		this.sslProvider = createSslProvider(sslBundle);
	}
	else {
		this.serverNameSslProviders.put(serverName, createSslProvider(sslBundle));
	}
}
```

监视线程（`FileWatcher`）等文件安静一段时间才动手，动作抛什么都只记一条错误日志。

## 实现者写什么

配置证书包并打开 `reload-on-update`。自己的客户端、连接池要跟着换，就 `addBundleUpdateHandler` 挂回调，回调里先建好再赋值。

## 写错了谁来拦

- 启动时 `bundleSupplier.get()` 抛错：启动失败。
- 运行中监视动作抛错：只记一条错误日志，没有专门的告警，也没有定时重试，要等文件再变。在 `updateBundle` 之前抛的，旧包不动。
- 回调按登记次序逐个同步调用。自己写时，每个回调单独兜住异常，全部通知完再汇总报出谁没换成（见规则）。
- 使用方不支持热换（没挂回调）：只有上面那条警告。
- 新证书过期、链不全、域名不对：自己写时放在「先试过」那一步查。

## 照着写

### 规则

标了「只对活对象」的几条，纯数据不用做，见[整张换新](../../own/x6/S11-swap-whole-table.md)。

1. （只对活对象）新的整套在一边建完、真的试用过（握手、试算一笔）才换；建或试任何一步失败，现役的不动，半成品关掉。检查：让第二个部件试用失败，请求仍用旧版，新建的引擎都已关闭。
2. （只对活对象）建加试有一个总期限，用单调时钟算剩余时间传给试用；超时按失败处理。检查：让试用拖过期限，版本不变。
3. 必须一起换的几处放进同一个「版本」对象，只换一个引用。不要登记几个回调各换各的。检查：任一请求看到的几个部件版本号相同。
4. 请求开头取一次，用到结束（纯数据也要）；（只对活对象）旧版本等最后一个使用者归还才关。检查：换版时握着旧租约，旧引擎没有被关。
5. 同一时间只有一个重载在跑，免得慢的旧版盖掉新版。检查：并发触发两次，最终是后读到的版本。
6. 启动时第一版建不出就启动失败；运行中换失败要告警，并且定时再试，不只等文件再变。检查：换失败后告警收到一条，下一轮又试。
7. 私钥不进日志、异常和 `toString`。检查：日志里搜不到私钥内容。
8. 监视或轮询线程由启动它的对象停掉，等它退出，有期限。检查：`close()` 返回后线程已结束。

### 骨架

示意，已编译，运行过换版成功和试用失败两条路（Java 21）。

<!-- skel -->
```java
import java.time.*;
import java.util.*;
import java.util.concurrent.*;
import java.util.concurrent.atomic.*;
// 一次读到的整套材料；私钥不进 toString（规则 7）
record Material(String version, String certificate, String privateKey) {
    @Override public String toString() { return "Material[" + version + "]"; }
}
interface Source { Material read() throws Exception; }        // 实现保证读到的是同一版
interface Engine { void close(); }
interface Part {                                              // 一处要换的东西：网关入口、回调客户端……
    String name();
    Engine build(Material m) throws Exception;
    void probe(Engine e, Duration timeLeft) throws Exception; // 真的用一下：握手、试算一笔
}
interface Alarm { void raise(String message); }
final class Generation {                                      // 规则 3：同一版的几处放在一个对象里
    final String version;
    final Map<String, Engine> engines;
    private final AtomicInteger users = new AtomicInteger(1); // 1 是「我还是现役」
    Generation(String version, Map<String, Engine> engines) {
        this.version = version;
        this.engines = Map.copyOf(engines);
    }
    boolean retain() { return users.getAndUpdate(n -> n == 0 ? 0 : n + 1) != 0; }
    void release() {                                          // 规则 4：最后一个用完的人关掉
        if (users.decrementAndGet() == 0) closeAll(engines.values());
    }
    static void closeAll(Collection<Engine> list) {
        for (Engine e : list) {
            try { e.close(); } catch (RuntimeException ex) { System.err.println("关闭旧引擎失败 " + ex.getClass().getName()); }
        }
    }
}
final class Lease implements AutoCloseable {
    private final Generation g;
    private final AtomicBoolean done = new AtomicBoolean();
    Lease(Generation g) { this.g = g; }
    Engine engine(String part) { return Objects.requireNonNull(g.engines.get(part), part); }
    String version() { return g.version; }
    @Override public void close() { if (done.compareAndSet(false, true)) g.release(); }
}
final class Reloadable implements AutoCloseable {
    private final List<Part> parts;
    private final Source source;
    private final Alarm alarm;
    private final Duration budget;
    private final AtomicReference<Generation> current = new AtomicReference<>();
    private final ScheduledExecutorService poller = Executors.newSingleThreadScheduledExecutor();
    private final Object swapLock = new Object();            // 只护「换引用」和「停」，重载卡住时也停得掉
    private volatile boolean closed;
    Reloadable(List<Part> parts, Source source, Alarm alarm, Duration budget) throws Exception {
        if (parts.isEmpty() || parts.stream().map(Part::name).distinct().count() != parts.size())
            throw new IllegalArgumentException("要换的部件不能为空、不能重名");
        this.parts = List.copyOf(parts);
        this.source = Objects.requireNonNull(source);
        this.alarm = Objects.requireNonNull(alarm);
        this.budget = Objects.requireNonNull(budget);
        current.set(build(source.read()));                    // 规则 6：第一版建不出就不启动
    }
    private Generation build(Material m) throws Exception {
        long deadline = System.nanoTime() + budget.toNanos(); // 规则 2：整套一个总期限
        Map<String, Engine> built = new LinkedHashMap<>();
        boolean ok = false;
        try {
            for (Part p : parts) {                            // 规则 1：全部建好、试过，现役的不碰
                Engine e = Objects.requireNonNull(p.build(m), p.name());
                built.put(p.name(), e);
                p.probe(e, Duration.ofNanos(Math.max(0, deadline - System.nanoTime())));
                if (System.nanoTime() - deadline >= 0) throw new TimeoutException(p.name() + " 试用超时");
            }
            ok = true;
            return new Generation(m.version(), built);
        } finally {
            if (!ok) Generation.closeAll(built.values());     // 规则 1：半成品自己关掉
        }
    }
    synchronized boolean reload() {                           // 规则 5：一次只有一个在换
        if (closed) return false;
        String version = "?";
        try {
            Material m = source.read();
            version = m.version();
            if (version.equals(current.get().version)) return true;
            Generation next = build(m);
            synchronized (swapLock) {
                if (closed) { Generation.closeAll(next.engines.values()); return false; }  // 建的时候被停了
                current.getAndSet(next).release();            // 规则 3：这一行是唯一的生效点
            }
            System.out.println("已换到版本 " + version);
            return true;
        } catch (Exception | Error ex) {                    // 漏到外面，定时任务会从此不再跑
            if (ex instanceof InterruptedException) Thread.currentThread().interrupt();
            // 规则 6：旧的继续用；规则 7：只带异常类名，不带内容
            try { alarm.raise("换版本 " + version + " 失败，仍用 " + current.get().version + "：" + ex.getClass().getName()); }
            catch (RuntimeException alarmBroken) { System.err.println("告警本身发不出去"); }
            return false;
        }
    }
    Lease lease() {                                           // 规则 4：一个请求只取一次
        while (true) {
            if (closed) throw new IllegalStateException("已停止");
            Generation g = current.get();
            if (g.retain()) return new Lease(g);              // 刚好被换掉且关了，就重取
        }
    }
    void start(Duration every) {                              // 上次失败的下一轮还会再试
        poller.scheduleWithFixedDelay(this::reload, every.toMillis(), every.toMillis(), TimeUnit.MILLISECONDS);
    }
    @Override public void close() {                           // 规则 8：谁启动谁停
        poller.shutdownNow();
        try {
            if (!poller.awaitTermination(budget.toMillis(), TimeUnit.MILLISECONDS)) alarm.raise("轮询线程没按时退出");
        } catch (InterruptedException ex) {
            Thread.currentThread().interrupt();
        }
        synchronized (swapLock) {                             // 不等卡住的重载：close 有期限
            if (!closed) { closed = true; current.get().release(); }
        }
    }
}
final class PaymentCallbackService {                          // 调用方
    private final Reloadable tls;
    PaymentCallbackService(Reloadable tls) { this.tls = tls; }
    String handle(String orderId) {
        try (Lease lease = tls.lease()) {                     // 规则 4：验签和回包用同一版
            lease.engine("入口");
            lease.engine("回调客户端");
            return orderId + " 用版本 " + lease.version();
        }
    }
}
final class Wiring {                                          // 装配：进程停时调返回的 close()
    static Reloadable start(List<Part> parts, Source source, Alarm alarm) throws Exception {
        Set<String> names = new HashSet<>();
        parts.forEach(p -> names.add(p.name()));
        if (!names.containsAll(Set.of("入口", "回调客户端")))  // 业务要用的部件缺了，启动就报
            throw new IllegalStateException("缺部件，只有 " + names);
        Reloadable tls = new Reloadable(parts, source, alarm, Duration.ofSeconds(10));
        tls.start(Duration.ofSeconds(30));                    // 规则 6：定时再试靠它
        return tls;                                           // 交给 new PaymentCallbackService(tls)
    }
}
```

### 边界情况

- 部件清单为空或重名：构造时报错。读到空材料：建引擎时抛错，按换失败处理。
- 版本号没变：直接返回，不重建。版本号要能代表内容（例如内容摘要），同号不同内容会被漏掉。
- 文件写到一半被读到：靠建和试挡住；`Source` 要保证读到同一版（写临时目录后整体改名）。骨架没有处理。
- 并发：重载串行；请求取引用时遇到刚关掉的旧版会重取。
- `source.read`、`build` 或 `probe` 卡住不返回：读不在总期限里，建和试只在返回后判超时，后面的重载也一直排队。实现自己要带超时。
- 第一版建不出：原异常原样抛给启动方，`Source`、`Part` 的异常消息里不许带私钥。
- 租约不归还：旧版一直不关。用 `try`-with-resources。
- 停机时仍有请求在用：最后一个归还时才关；要限时等请求结束，骨架没有处理。
- 几处分在不同进程：一个引用管不到，各进程分别换，新旧证书要有一段都可用的重叠期。

### 和规格卡不一样的地方

- 框架「建得出就换」，几处分别通知。业务代码听规格卡：整体校验通过再一次换上。
- 规格卡没讲旧对象什么时候关。听本页规则 4。
- 规格卡的提交不得失败。这里提交只是一次引用赋值，建连接、读文件都放在它之前。
