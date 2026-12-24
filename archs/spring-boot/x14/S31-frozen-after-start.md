# 没准备好就来取，当场报错（ContainerConnectionDetails）

[← 返回](README.md) · [规格卡](../../../shapes/S31-context-contract.md) · 实例 [`R19+1`](cases/R19+1.md)、[`Z25-22`](cases/Z25-22.md)，均部分 · [直接看「照着写」](#照着写)

缺什么：前提是方法里的手写断言，没有声明给工具查。

## 什么时候照它写

程序分装配期和运行期：装配期登记插件、拼对象；启动完成后才有连接、客户端可用。运行期不许再改清单。
业务例子：支付渠道插件启动时登记，网关连上以后才能扣款；入账只能在事务里做。
什么时候别用：前提只是一个对象自己走到哪一步（请求发过没有、客户端关没关），照 [对象状态不对就拒绝](../../spring/x14/S31-state-guard.md)。那页管单个对象，本页管整个程序的两个阶段和启动时冻结的清单。

## 框架固定的流程

连接信息对象先建出来，容器要等它初始化时才拿到。子类只能经 `final` 方法取，取早了当场报错。

<!-- src: core/spring-boot-testcontainers/src/main/java/org/springframework/boot/testcontainers/service/connection/ContainerConnectionDetailsFactory.java:174-192 -->
```java
@Override
public void afterPropertiesSet() throws Exception {
	this.container = this.source.getContainerSupplier().get();
}

/**
 * Return the container that back this connection details instance. This method
 * can only be called once the connection details bean has been initialized.
 * @return the container instance
 */
protected final C getContainer() {
	C container = this.container;
	Assert.state(container != null,
			"Container cannot be obtained before the connection details bean has been initialized");
	if (container instanceof Startable startable) {
		TestcontainersStartup.start(startable);
	}
	return container;
}
```

只能在事务里用的辅助对象，每次取都查，错误信息直接问调用方是不是没开事务。

<!-- src: module/spring-boot-jpa-test/src/main/java/org/springframework/boot/jpa/test/autoconfigure/TestEntityManager.java:220-229 -->
```java
/**
 * Return the underlying {@link EntityManager} that's actually used to perform all
 * operations.
 * @return the entity manager
 */
public final EntityManager getEntityManager() {
	EntityManager manager = EntityManagerFactoryUtils.getTransactionalEntityManager(this.entityManagerFactory);
	Assert.state(manager != null, "No transactional EntityManager found, is your test running in a transaction?");
	return manager;
}
```

装配期可改、启动后冻结：加监听者先查启动没有；启动时拷一份清单交给后台线程。

<!-- src: module/spring-boot-devtools/src/main/java/org/springframework/boot/devtools/filewatch/FileSystemWatcher.java:151-170 -->
```java
private void checkNotStarted() {
	Assert.state(this.watchThread == null, "FileSystemWatcher already started");
}

/**
 * Start monitoring the source directory for changes.
 */
public void start() {
	synchronized (this.monitor) {
		createOrRestoreInitialSnapshots();
		if (this.watchThread == null) {
			Map<File, DirectorySnapshot> localDirectories = new HashMap<>(this.directories);
			Watcher watcher = new Watcher(this.remainingScans, new ArrayList<>(this.listeners), this.triggerFilter,
					this.pollInterval, this.quietPeriod, localDirectories, this.snapshotStateRepository);
			this.watchThread = new Thread(watcher);
			this.watchThread.setName("File Watcher");
			this.watchThread.setDaemon(this.daemon);
			this.watchThread.start();
		}
	}
```

关闭开始以后，清单同样不许再动。

<!-- src: core/spring-boot/src/main/java/org/springframework/boot/SpringApplicationShutdownHook.java:167-175 -->
```java
@Override
public void add(Runnable action) {
	Assert.notNull(action, "'action' must not be null");
	addRuntimeShutdownHookIfNecessary();
	synchronized (SpringApplicationShutdownHook.class) {
		assertNotInProgress();
		this.actions.add(new Handler(action));
	}
}
```

引导期注册表管得细一些：某类型的单例实例一旦造出，就不许再换它的供应函数（卡片 [`Z01-04`](../x17/cases/Z01-04.md)）。

<!-- src: core/spring-boot/src/main/java/org/springframework/boot/bootstrap/DefaultBootstrapContext.java:45-55 -->
```java
private <T> void register(Class<T> type, InstanceSupplier<T> instanceSupplier, boolean replaceExisting) {
	Assert.notNull(type, "'type' must not be null");
	Assert.notNull(instanceSupplier, "'instanceSupplier' must not be null");
	synchronized (this.instanceSuppliers) {
		boolean alreadyRegistered = this.instanceSuppliers.containsKey(type);
		if (replaceExisting || !alreadyRegistered) {
			Assert.state(!this.instances.containsKey(type), () -> type.getName() + " has already been created");
			this.instanceSuppliers.put(type, instanceSupplier);
		}
	}
}
```

## 实现者写什么

连接工厂写子类，取地址、账号时调 `getContainer()`；字段是私有的，绕不过断言。监视器的使用方在启动前、关闭钩子的使用方在关闭开始前把要登记的登记完（卡片 [`Z13-07`](../x11/cases/Z13-07.md)、[`Z01-09`](../x5/cases/Z01-09.md)）。`TestEntityManager` 没有扩展点，调用方负责开事务。

## 写错了谁来拦

都是运行时抛 `IllegalStateException`，编译期不查。要当心的：

- 监视器的「冻结」不是单向的：`stop()` 之后又能加监听者和目录；`setTriggerFilter` 任何时候都不查。
- 断言只在走到那条路时才触发。装配期没跑到的路径，上线后才报。
- `TestEntityManager` 的两个 `getId` 走工厂，不要求事务；不要以为整个对象都受保护。
- 引导期注册表关闭（`close`）只发事件，之后仍能登记新类型。
- `register` 默认覆盖已登记但还没造实例的供应函数，不出声。

## 照着写

### 规则

1. 清单只在装配阶段能改；启动时拷成只读副本，之后加、换、删、改设置都抛错。重名当场报错。检查：`start()` 之后调 `register` 抛错。
2. 装配到运行只能走一次，查阶段和换阶段是同一步。检查：两个线程同时 `start`，只有一个成功。
3. 没准备好就取，当场抛错；信息写清现在哪个阶段、该什么时候取。检查：`start()` 之前取客户端，看错误信息。
4. 运行期对象只有一个带检查的入口，字段私有。检查：没有别的方法能拿到清单里的客户端。
5. 启动要么全成要么全收：点名要的没登记就失败；中途抛错，已建的反序关掉；成功时打出启用了哪些。检查：让第二个渠道连接失败，第一个被关。
6. 启动有总期限，用单调时钟算剩余时间传给每个插件。检查：插件拖过期限，启动失败。
7. 只能在事务里用的方法进门查事务，错误信息说去哪里开。检查：事务外调用抛错。
8. 装配期只保存「以后去哪里取」，不取结果、不缓存。检查：业务对象的构造器里没有 `client(...)`。

### 骨架

示意，已编译，并跑过主路径和启动失败路径（Java 21）。

<!-- skel -->
```java
import java.time.*;
import java.util.*;
import java.util.function.*;
/** 一个渠道连上以后的客户端 */
interface PayClient extends AutoCloseable {
    String charge(String orderId, long cents);
    @Override void close();   // 不抛受检异常
}
/** 插件实现它。connect 必须在 timeout 内返回或抛错；异常消息里不许带密钥 */
interface ChannelModule {
    String name();
    PayClient connect(Duration timeout) throws Exception;
}
enum Phase { ASSEMBLING, STARTING, RUNNING, CLOSED }
final class Channels implements AutoCloseable {
    private final Object lock = new Object();
    private final Map<String, ChannelModule> pending = new LinkedHashMap<>();
    private final Map<String, PayClient> clients = new LinkedHashMap<>();   // 只经 client() 取
    private Phase phase = Phase.ASSEMBLING;
    private void require(Phase wanted, String hint) {
        if (phase != wanted) throw new IllegalStateException("当前阶段 " + phase + "：" + hint); }
    // 规则 1：清单只在装配阶段能改，重名当场报错
    void register(ChannelModule module) {
        String name = Objects.requireNonNull(module.name());
        synchronized (lock) {
            require(Phase.ASSEMBLING, "清单已冻结，渠道要在 start() 之前登记：" + name);
            if (pending.putIfAbsent(name, module) != null) throw new IllegalStateException("渠道重名：" + name);
        }
    }
    // 规则 6：budget 是整个启动的总期限
    void start(Set<String> required, Duration budget) {
        List<ChannelModule> frozen;
        synchronized (lock) {
            // 规则 2：查阶段和换阶段在同一把锁里
            require(Phase.ASSEMBLING, "start() 只能调一次");
            phase = Phase.STARTING;
            frozen = List.copyOf(pending.values());      // 规则 1：冻结的是一份只读副本
        }
        Map<String, PayClient> built = new LinkedHashMap<>();
        boolean published = false;
        try {
            Set<String> missing = new TreeSet<>(required);
            frozen.forEach(m -> missing.remove(m.name()));
            if (!missing.isEmpty()) throw new IllegalStateException("要用的渠道没有登记：" + missing);   // 规则 5：不换别的
            long deadline = System.nanoTime() + budget.toNanos();
            for (ChannelModule m : frozen) {
                long left = deadline - System.nanoTime();
                synchronized (lock) { require(Phase.STARTING, "启动期间被关闭"); }   // 关了就不再往下连
                if (left <= 0) throw new IllegalStateException("启动超时，还没连：" + m.name());
                built.put(m.name(), Objects.requireNonNull(m.connect(Duration.ofNanos(left))));
                if (System.nanoTime() - deadline > 0) throw new IllegalStateException("启动超时：" + m.name());
            }
            synchronized (lock) {
                require(Phase.STARTING, "启动期间被关闭");
                clients.putAll(built); phase = Phase.RUNNING; published = true;
            }
            System.out.println("已启用渠道：" + built.keySet());     // 规则 5：装了哪些要说出来
        } catch (Exception e) {
            if (e instanceof InterruptedException) Thread.currentThread().interrupt();
            throw new IllegalStateException("启动失败", e);
        } finally {
            if (!published) {                            // 规则 5：建了一半的反序关掉
                synchronized (lock) { phase = Phase.CLOSED; }
                closeAll(built);
            }
        }
    }
    // 规则 3、4：唯一的取用入口，没到时候当场报错并说什么时候取
    PayClient client(String name) {
        synchronized (lock) {
            require(Phase.RUNNING, "渠道客户端要在 start() 返回以后、处理请求时取：" + name);
            PayClient c = clients.get(name);
            if (c == null) throw new IllegalArgumentException("没有这个渠道：" + name);
            return c;
        }
    }
    public void close() {
        Map<String, PayClient> doomed;
        synchronized (lock) { phase = Phase.CLOSED; doomed = new LinkedHashMap<>(clients); clients.clear(); }
        closeAll(doomed);
    }
    private static void closeAll(Map<String, PayClient> map) {
        List<Map.Entry<String, PayClient>> list = new ArrayList<>(map.entrySet());
        Collections.reverse(list);
        for (var e : list) {                             // 一个关失败，后面的照关
            try { e.getValue().close(); } catch (RuntimeException x) { System.err.println("关闭失败 " + e.getKey() + " " + x.getClass().getName()); }
        }
    }
}
/** 只能在事务里用的账本 */
final class Ledger {
    private final ThreadLocal<List<String>> tx = new ThreadLocal<>();
    <T> T inTx(Supplier<T> body) {
        if (tx.get() != null) return body.get();         // 加入外层事务
        tx.set(new ArrayList<>());
        try {
            T result = body.get();
            tx.get().forEach(System.out::println);       // 这里换成真正的提交
            return result;
        } finally { tx.remove(); } }
    // 规则 7：进门查事务
    void record(String line) {
        List<String> current = tx.get();
        if (current == null) throw new IllegalStateException("record 要在 ledger.inTx(...) 里面调：当前线程没有事务");
        current.add(line); }
}
/** 调用方 */
final class PayService {
    private final Channels channels;
    private final Ledger ledger;
    // 规则 8：装配期只拿着清单对象，不在构造器里取客户端
    PayService(Channels channels, Ledger ledger) { this.channels = channels; this.ledger = ledger; }
    String pay(String channel, String orderId, long cents) {
        PayClient client = channels.client(channel);     // 用的时候才取
        // 远程调用放在事务外；它抛错时结果不明，按订单号查单，不重扣
        String receipt = client.charge(orderId, cents);
        return ledger.inTx(() -> { ledger.record(orderId + " 收款 " + cents + " " + receipt); return receipt; });
    }
}
/** 装配：modules 是扫到的插件，required 来自配置；停机时调 channels().close() */
record PayApp(Channels channels, PayService service) {
    static PayApp boot(List<ChannelModule> modules, Set<String> required) {
        Channels channels = new Channels();
        modules.forEach(channels::register);
        channels.start(required, Duration.ofSeconds(30));
        return new PayApp(channels, new PayService(channels, new Ledger()));
    }
}
```

### 边界情况

- 空输入或 null：渠道名、`connect` 返回值为 null 当场抛错。清单为空且没有点名要求时能启动。
- 重复或重入：重名、二次 `start` 抛错；插件在 `connect` 里回头调 `client` 或 `register`，阶段是 `STARTING`，同样抛错。
- 并发：阶段和清单都在一把锁里；连接在锁外。启动中被 `close`，启动失败并关掉已建的。
- 回调抛错：`connect` 抛错，后面的不再连，`start` 抛给启动方；之后只能新建一个 `Channels` 重来。`close` 抛错只记类型，后面的照关。`charge` 抛错直接传给调用方。
- 失败后结果不明：扣款超时或入账失败时钱可能已扣，业务里要按订单号查单补账，骨架没有处理。
- 时间上限：`connect` 不理会超时参数的话，骨架打不断它，只能在它返回后判超时。插件自己要设超时。
- 长时间运行：`close` 不等在途扣款，需要的话照 [下线排空](../x10/README.md)。事务绑在线程上，换线程执行要在新线程里重新开。

### 和规格卡不一样的地方

- 规格卡要求用类型凭证，让用错的调用编译不过。阶段随启动推进、插件运行时才知道时，照本页用运行期检查；接口全由自己设计、能加凭证参数时听规格卡。
- 规格卡要求扩展点不自己开事务。本页的 `inTx` 由业务服务开、账本只检查，仍照规格卡：账本这类被调方不许自己开。
