# 一个默认实现占位，启动时整个换掉（CacheErrorHandler）

[← 返回](README.md) · [规格卡](../../../shapes/S03-switchable-policy.md) · 实例 [`Z05-14`](cases/Z05-14.md)，部分 · [直接看「照着写」](#照着写)

## 什么时候照它写

某个环节的处理办法有不止一种，但一套系统启动时定一种就够，不换时要有能用的缺省。
业务例子：订单读缓存出错时，是让请求失败，还是当作没命中去查库。
什么时候别用：要在运行中按名字切换，照[规格卡](../../../shapes/S03-switchable-policy.md)；不同使用点要不同实现，看[按使用点点名](S03-key-generator.md)。

## 框架固定的流程

字段里永远有东西：没给就用内置的。

<!-- src: spring-context/src/main/java/org/springframework/cache/interceptor/CacheAspectSupport.java:151-151 -->
```java
		this.errorHandler = new SingletonSupplier<>(errorHandler, SimpleCacheErrorHandler::new);
```

引擎每次碰缓存都包一层，异常交给处理器。处理器不抛，读就当作未命中。

<!-- src: spring-context/src/main/java/org/springframework/cache/interceptor/AbstractCacheInvoker.java:65-73 -->
```java
	protected Cache.@Nullable ValueWrapper doGet(Cache cache, Object key) {
		try {
			return cache.get(key);
		}
		catch (RuntimeException ex) {
			getErrorHandler().handleCacheGetError(ex, cache, key);
			return null;  // If the exception is handled, return a cache miss
		}
	}
```

带加载函数的读（`sync=true` 的同步方法走这里），处理器不抛就直接执行加载函数。这条路上加载函数自己的异常不经处理器。返回 `CompletableFuture` 或响应式类型的 `sync=true` 方法另走一路：加载函数抛的运行时异常也会先过处理器，处理器不抛，原异常照样给调用方。

<!-- src: spring-context/src/main/java/org/springframework/cache/interceptor/AbstractCacheInvoker.java:83-99 -->
```java
	protected <T> @Nullable T doGet(Cache cache, Object key, Callable<T> valueLoader) {
		try {
			return cache.get(key, valueLoader);
		}
		catch (Cache.ValueRetrievalException ex) {
			throw ex;
		}
		catch (RuntimeException ex) {
			getErrorHandler().handleCacheGetError(ex, cache, key);
			try {
				return valueLoader.call();
			}
			catch (Exception ex2) {
				throw new Cache.ValueRetrievalException(key, valueLoader, ex2);
			}
		}
	}
```

## 实现者写什么

四个方法：读、写、删一条、清空。内置缺省原样抛出。

<!-- src: spring-context/src/main/java/org/springframework/cache/interceptor/SimpleCacheErrorHandler.java:31-34 -->
```java
	@Override
	public void handleCacheEvictError(RuntimeException exception, Cache cache, Object key) {
		throw exception;
	}
```

另一个自带实现只记日志，删除失败也一样。

<!-- src: spring-context/src/main/java/org/springframework/cache/interceptor/LoggingCacheErrorHandler.java:101-106 -->
```java
	@Override
	public void handleCacheEvictError(RuntimeException exception, Cache cache, Object key) {
		logCacheError(
				() -> String.format("Cache '%s' failed to evict entry with key '%s'", cache.getName(), key),
				exception);
	}
```

## 写错了谁来拦

只有编译器：四个方法都要实现。下面这些没人拦：

- 删除或清空失败被吞掉：旧值留在缓存里，之后读到过期数据。
- 只拦 `RuntimeException`。`Error` 直接冲出去。
- 加载函数那条路上，如果缓存是在加载完成后写入时出错，加载函数可能被执行第二次（推断）。
- 同一类「换默认」里按约定 Bean 名覆盖的写法（[`Z04-08`](cases/Z04-08.md)）：名字拼错静默用默认。

## 照着写

### 规则

1. 插槽永远非空：没配就用内置默认。检查：不配置时能启动、能跑。
2. 默认实现取最保守的行为（原样抛出）；要吞异常必须显式配置。检查：默认类里只有抛出。
3. 配置值不认识就启动失败，不静默用默认。检查：拼错时启动报错。
4. 装配时定一次，之后不换；启动记一行日志。检查：字段是 final。
5. 读和删分开决定。删除失败不许只记日志：要抛出，或记进待补删清单。检查：宽松实现的删除方法不是空的。
6. 碰缓存只经一个入口，异常处理不散落在调用点。检查：业务类拿不到缓存对象。
7. 处理器吞掉读异常后，引擎当未命中去查库；查库函数自己的异常原样抛出，不交给处理器。检查：查库调用在 try 之外。

### 骨架

示意，已编译，未运行（Java 21）。

<!-- skel -->
```java
import java.util.*;
import java.util.concurrent.*;
import java.util.function.Supplier;

interface Cache {                       // 外部缓存，任何方法都可能抛异常
    Object get(String key);
    void put(String key, Object value);
    void evict(String key);
}

interface CacheErrorPolicy {
    void onRead(String key, RuntimeException e);
    void onWrite(String key, RuntimeException e);
    void onEvict(String key, RuntimeException e);
}

// 规则 2：默认最保守，原样抛出
final class Rethrow implements CacheErrorPolicy {
    public void onRead(String key, RuntimeException e) { throw e; }
    public void onWrite(String key, RuntimeException e) { throw e; }
    public void onEvict(String key, RuntimeException e) { throw e; }
}

final class Degrade implements CacheErrorPolicy {
    private final Queue<String> pendingEvicts;
    Degrade(Queue<String> pendingEvicts) { this.pendingEvicts = pendingEvicts; }
    public void onRead(String key, RuntimeException e) { Log.warn("读缓存失败 " + key, e); }
    public void onWrite(String key, RuntimeException e) { Log.warn("写缓存失败 " + key, e); }
    // 规则 5：删除失败记下来补删，记不下就抛
    public void onEvict(String key, RuntimeException e) {
        if (!pendingEvicts.offer(key)) throw e;
        Log.warn("删缓存失败，待补删 " + key, e);
    }
}

final class Log {
    static void warn(String m, Throwable e) { System.getLogger("cache").log(System.Logger.Level.WARNING, m, e); }
}

// 规则 6：唯一碰缓存的地方
final class GuardedCache {
    private final Cache cache;
    private final CacheErrorPolicy policy;   // 规则 4：final

    GuardedCache(Cache cache, CacheErrorPolicy policy) {
        this.cache = Objects.requireNonNull(cache);
        // 规则 1：没给就用默认
        this.policy = policy != null ? policy : new Rethrow();
    }

    <T> T get(Class<T> type, String key, Supplier<T> load) {
        Object hit = null;
        try {
            hit = cache.get(key);
        } catch (RuntimeException e) {
            policy.onRead(key, e);
        }
        if (hit != null) return type.cast(hit);
        // 规则 7：查库在 try 外面
        T value = load.get();
        if (value != null) {
            try {
                cache.put(key, value);
            } catch (RuntimeException e) {
                policy.onWrite(key, e);
            }
        }
        return value;
    }

    void evict(String key) {
        try {
            cache.evict(key);
        } catch (RuntimeException e) {
            policy.onEvict(key, e);
        }
    }

    // 规则 5：定时任务调它补删。删成功才移出清单，失败就抛、下次再来
    synchronized void retryEvicts(Queue<String> pending) {
        for (String key; (key = pending.peek()) != null; pending.poll()) cache.evict(key);
    }
}

record Order(String orderNo, String status) {}

interface OrderStore {
    Order find(String orderNo);
    void cancel(String orderNo);   // 实现内部开事务并提交
}

final class OrderService {
    private final OrderStore store;
    private final GuardedCache cache;
    OrderService(OrderStore store, GuardedCache cache) { this.store = store; this.cache = cache; }

    Order view(String orderNo) {
        return cache.get(Order.class, "order:" + orderNo, () -> store.find(orderNo));
    }
    void cancel(String orderNo) {
        store.cancel(orderNo);          // 先提交，再删缓存
        cache.evict("order:" + orderNo);
    }
    void retryEvicts(Queue<String> pending) { cache.retryEvicts(pending); }
}

final class App {
    static OrderService wire(String configured, Cache raw, OrderStore store, Queue<String> pendingEvicts) {
        // 规则 3：不认识的值启动失败
        CacheErrorPolicy policy = switch (configured == null ? "strict" : configured) {
            case "strict" -> new Rethrow();
            case "degrade" -> new Degrade(pendingEvicts);
            default -> throw new IllegalStateException("未知的缓存出错策略 " + configured);
        };
        // 规则 4：启动记一行
        System.getLogger("cache").log(System.Logger.Level.INFO, "缓存出错策略 " + policy.getClass().getSimpleName());
        return new OrderService(store, new GuardedCache(raw, policy));
    }
}
```

### 边界情况

- 空输入或 null：没配置等于 `strict`；查库结果 null 不缓存。
- 重复或重入：删同一个键多次无害。
- 并发：策略定死后只读。删缓存和并发读回填之间会有旧值窗口，骨架没有处理，业务里要给缓存设过期时间。
- 失败或超时后结果不明：缓存超时按失败处理；超时时间在缓存客户端里设。订单已取消但删缓存抛错时，调用方看到异常，数据库已改，重试要允许重复取消。
- 数量或时间上限：待补删清单由调用方传入，用有界队列（如 `new LinkedBlockingQueue<>(10_000)`），满了抛出。
- 长时间运行：待补删清单在内存里，进程重启就丢。骨架给了 `retryEvicts`，定时调度要业务自己接；补删成功前读到的可能是旧值。删不许丢就放持久队列。

### 和规格卡不一样的地方

- 本页是规格卡「启动时挑定」那一档，照 R14：没配时用内置默认 `Rethrow`，不认识的值启动失败，定了以后字段是 final。照本页：这种做法一套系统启动时定一种就够；需求说要在线切换时听规格卡。
- 规格卡硬规则 9、10 要求挑选规则写在一处、启动时记下选了谁和为什么。骨架里默认值在 `wire` 和 `GuardedCache` 构造器里各写了一次，日志只记类名，看不出是配的还是缺省。听规格卡：默认值只留一处，日志带上依据。
- 规格卡硬规则 3 要求名字用枚举或常量。骨架里 `"strict"`、`"degrade"` 是字面量。听规格卡：定义成枚举。
- 规格卡 R13 要求每个实现接入前过同一套契约测试，本页没写。听规格卡：两个实现用同一组读、写、删的出错样本测一遍，预期结果按各自的声明写。
