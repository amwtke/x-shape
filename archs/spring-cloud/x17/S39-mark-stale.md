# 收到通知只记过期，下次用时重建（expireRefreshRate、RefreshScope）

[← 返回](README.md) · [规格卡](../../../shapes/S39-invalidate-on-change.md) · 实例 [`Z06-07`](cases/Z06-07.md)，部分；同一写法见 [`Z12-08`](cases/Z12-08.md)、刷新作用域 [`Z03-05`](../x10/cases/Z03-05.md) · [直接看「照着写」](#照着写)

## 什么时候照它写

手里有按旧配置造好的东西（客户端、解析结果）。改配置的一方能通知你，但通知回调里不适合做慢事。回调只记一笔“旧了”，下一个用的人重建。

业务例子：运营改了支付渠道的网关地址，下一笔支付用新地址建客户端。

别用的时候：使用方不经过一个统一的取用方法（直接长期攥着对象），照 [推给使用方](../../spring-boot/x17/S39-push-new-value.md)。读路径上不能承受重建耗时，照 [后台重建整体换上](S39-rebuild-snapshot.md)。

## 框架固定的流程

配置仓库收到推送回调后，对得上地址就把“上次拉取时间”清零，不当场拉：

<!-- src: spring-cloud-config/spring-cloud-config-server/src/main/java/org/springframework/cloud/config/server/environment/JGitEnvironmentRepository.java:930-937 -->
```java
	public boolean expireRefreshRate(String repositoryUri) {
		String configured = repositoryKey(getUri());
		if (configured == null || !configured.equals(repositoryKey(repositoryUri))) {
			return false;
		}
		this.lastRefresh = 0;
		return true;
	}
```

下一次取配置时比期限，清零后期限这一关就过了（刷新间隔缺省 0，本来每次都拉）：

<!-- src: spring-cloud-config/spring-cloud-config-server/src/main/java/org/springframework/cloud/config/server/environment/JGitEnvironmentRepository.java:502-508 -->
```java
	protected boolean shouldPull(Git git) throws GitAPIException {
		boolean shouldPull;

		if (this.refreshRate < 0 || (this.refreshRate > 0
				&& System.currentTimeMillis() - this.lastRefresh < (this.refreshRate * 1000))) {
			return false;
		}
```

刷新作用域是同一个思路，对象是缓存着的 Bean。刷新就是清表、逐个销毁，不重建：

<!-- src: spring-cloud-commons/spring-cloud-context/src/main/java/org/springframework/cloud/context/scope/GenericScope.java:124-137 -->
```java
	@Override
	public void destroy() {
		List<Throwable> errors = new ArrayList<>();
		Collection<BeanLifecycleWrapper> wrappers = this.cache.clear();
		for (BeanLifecycleWrapper wrapper : wrappers) {
			try {
				Lock lock = this.locks.get(wrapper.getName()).writeLock();
				lock.lock();
				try {
					wrapper.destroy();
				}
				finally {
					lock.unlock();
				}
```

下次调用时才从缓存里取占位、第一次取用时造：

<!-- src: spring-cloud-commons/spring-cloud-context/src/main/java/org/springframework/cloud/context/scope/GenericScope.java:370-379 -->
```java
		public Object getBean() {
			if (this.bean == null) {
				synchronized (this) {
					if (this.bean == null) {
						this.bean = this.objectFactory.getObject();
					}
				}
			}
			return this.bean;
		}
```

代理调用目标对象时持读锁，销毁持写锁，所以在途调用做完才销毁。

- 仓库这边通知丢了，只能等期限到；刷新间隔配成负数时根本不拉。刷新作用域没有期限。
- 销毁按 Bean 逐个做，一个销毁回调抛运行时异常，其余照做，最后抛第一个错。
- 环境刷新时刷新作用域整个清空，不分哪个配置变了（单刷一个要按名字调 `refresh(name)`）。

## 实现者写什么

仓库这边只需把地址传对。刷新作用域这边只需把 Bean 标成可刷新，并让它的销毁方法能关掉资源。

## 写错了谁来拦

地址对不上只返回 false 并记 debug 日志。没标可刷新的单例攥着旧对象，不会有提示。

## 照着写

### 规则

1. 通知回调只记“旧了”，不读配置、不造对象。检查：配置源卡住时，回调立刻返回。
2. “旧了”用递增的代次记；重建前先读代次，重建后记的是这个值。检查：重建途中又来一次通知，下一次调用还会再建。
3. 每个缓存项登记自己依赖哪些来源，只作废依赖它的。检查：改 A 渠道，B 渠道不重建。
4. 同一项同时只有一个线程重建；重建在读写锁之外做。检查：并发 100 次只建一次。
5. 旧对象等在途调用做完才关。检查：调用执行中触发重建，这次调用不报“已关闭”。
6. 重建失败继续用旧的，隔一会儿再试；从没建成过就报错。检查：配错地址，旧客户端照常收款，日志有告警。
7. 另设最长存活期兜底丢掉的通知。检查：不发通知，过期后自动重建。
8. 没有任何项依赖的通知要记下来。检查：传错来源名，日志可见。

### 骨架

示意，已编译，未运行（Java 21）。

<!-- skel -->
```java
import java.util.*;
import java.util.concurrent.atomic.AtomicLong;
import java.util.concurrent.locks.*;
import java.util.function.Function;
import java.util.function.Supplier;

interface PayClient extends AutoCloseable { String pay(String orderId); @Override void close(); }

final class Lazy<T extends AutoCloseable> {
    private static final long MAX_AGE = 600_000, RETRY = 5_000;
    private final AtomicLong stale = new AtomicLong();
    private final ReentrantReadWriteLock use = new ReentrantReadWriteLock();
    private final Object building = new Object();
    private final Supplier<T> factory;
    private T value;                       // 换值时持写锁
    private volatile long builtAt, builtFor = -1, failedFor = -1, retryAt;

    Lazy(Supplier<T> factory) { this.factory = factory; }

    void invalidate() { stale.incrementAndGet(); }                         // 规则 1

    private boolean fresh() {
        long now = System.currentTimeMillis();
        return builtFor == stale.get() && now - builtAt < MAX_AGE;         // 规则 7
    }

    private boolean backingOff() {             // 失败后只对同一代次退避，新通知立即再试
        return failedFor == stale.get() && System.currentTimeMillis() < retryAt;
    }

    private void rebuildIfNeeded() {
        if (fresh() || backingOff()) return;
        synchronized (building) {                                          // 规则 4
            if (fresh() || backingOff()) return;
            long seen = stale.get();                                       // 规则 2：先读代次
            T next;
            try {
                next = Objects.requireNonNull(factory.get(), "没造出对象");  // 规则 4：读写锁之外造
            } catch (RuntimeException ex) {
                if (value == null) throw ex;                               // 规则 6：没有旧的就报错
                retryAt = System.currentTimeMillis() + RETRY;
                failedFor = seen;
                System.getLogger("lazy").log(System.Logger.Level.WARNING, "重建失败，沿用旧对象", ex);
                return;
            }
            T old;
            use.writeLock().lock();                                        // 规则 5：等在途调用结束
            try {
                old = value;
                value = next;
                builtFor = seen;
                builtAt = System.currentTimeMillis();
            } finally {
                use.writeLock().unlock();
            }
            if (old != null && old != next) {
                try { old.close(); }
                catch (Exception ex) { System.getLogger("lazy").log(System.Logger.Level.WARNING, "关闭旧对象失败", ex); }
            }
        }
    }

    <R> R call(Function<T, R> action) {
        rebuildIfNeeded();
        use.readLock().lock();                                             // 规则 5
        try {
            if (value == null) throw new IllegalStateException("对象还没建成");
            return action.apply(value);
        } finally {
            use.readLock().unlock();
        }
    }
}

/** 装配和调用方。 */
final class Channels {
    private final Map<String, Lazy<PayClient>> clients = new HashMap<>();
    private final Map<String, List<Lazy<PayClient>>> dependsOn = new HashMap<>();

    Channels(Map<String, List<String>> sourcesOfChannel, Function<String, PayClient> connect) {
        sourcesOfChannel.forEach((channel, sources) -> {
            Lazy<PayClient> lazy = new Lazy<>(() -> connect.apply(channel));
            clients.put(channel, lazy);
            for (String source : sources) dependsOn.computeIfAbsent(source, s -> new ArrayList<>()).add(lazy);   // 规则 3
        });
    }

    void onConfigChanged(String source) {                  // 后台改配置的回调
        List<Lazy<PayClient>> holders = dependsOn.getOrDefault(source, List.of());
        if (holders.isEmpty()) System.getLogger("channels").log(System.Logger.Level.WARNING, "没有人依赖 " + source);   // 规则 8
        holders.forEach(Lazy::invalidate);                 // 规则 1、规则 3
    }

    String pay(String channel, String orderId) {           // 下单主路径
        Lazy<PayClient> lazy = clients.get(channel);
        if (lazy == null) throw new IllegalArgumentException("没有这个渠道：" + channel);
        return lazy.call(client -> client.pay(orderId));
    }
}
```

### 边界情况

- 空输入或 null：未知渠道报错；`connect` 返回 null 按建失败处理。
- 重复或重入：连发多次通知只重建一次。`action` 里不许再调同一项（持读锁时拿写锁会死锁）。
- 并发：重建期间别的线程在 `building` 上排队；换值时等在途调用结束。
- 失败或超时：建失败沿用旧的，5 秒后再试，新通知立即再试；从没建成时，每个调用排队各试一次。`connect` 要自带超时，卡住会挡住同一项的调用。
- 数量或时间上限：项数由装配决定；最长存活 10 分钟。
- 长时间运行：停机时逐个关闭客户端，骨架没有处理。

### 和规格卡不一样的地方

- 规格卡要求改源头走统一入口、按登记逐个回调。这里照办，回调只记代次。
- 框架的刷新作用域整个清空；仓库只清时间戳、不分依赖。听本页和规格卡，按依赖作废。
- 框架里仓库这边靠刷新间隔兜底，刷新作用域没有期限。听本页：最长存活期必配。
