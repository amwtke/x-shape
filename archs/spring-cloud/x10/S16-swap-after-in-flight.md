# 换配置时等旧实例用完再销毁（RefreshScope）

[← 返回](README.md) · [规格卡](../../../shapes/S16-gate-and-drain.md) · 实例 [`Z03-05`](cases/Z03-05.md)，贴合 · [直接看「照着写」](#照着写)

## 什么时候照它写

运行中要换掉一个正在被并发使用的对象（客户端、连接配置、规则引擎），旧的要等手上的调用做完才能关，调用方的代码不改。
业务例子：支付渠道密钥轮换，正在扣款的请求用旧客户端做完，之后的请求用新客户端。
别用：只是换一份不需要关闭的只读数据，建好新的换一个引用就够；要让一批工作整个停下再接着干，看 [暂停开新任务](../../spring/x10/S16-pause-and-drain.md)。

## 框架固定的流程

作用域里的 bean 外面包一层代理。方法调用（`equals`、`hashCode`、`toString` 这几个除外）先拿读锁，持锁期间取当前实例并执行。

<!-- src: spring-cloud-commons/spring-cloud-context/src/main/java/org/springframework/cloud/context/scope/GenericScope.java:467-498 -->
```java
Object proxy = getObject();
Lock lock = null;
if (this.scope.requiresProxyLocking()) {
	ReadWriteLock readWriteLock = this.scope.getLock(this.targetBeanName);
	if (readWriteLock == null) {
		if (logger.isDebugEnabled()) {
			logger.debug("For bean with name [" + this.targetBeanName
					+ "] there is no read write lock. Will create a new one to avoid NPE");
		}
		readWriteLock = new ReentrantReadWriteLock();
	}
	lock = readWriteLock.readLock();
	lock.lock();
}
try {
	if (proxy instanceof Advised advised) {
		ReflectionUtils.makeAccessible(method);
		return ReflectionUtils.invokeMethod(method, advised.getTargetSource().getTarget(),
				invocation.getArguments());
	}
	return invocation.proceed();
}
// see gh-349. Throw the original exception rather than the
// UndeclaredThrowableException
catch (UndeclaredThrowableException e) {
	throw e.getUndeclaredThrowable();
}
finally {
	if (lock != null) {
		lock.unlock();
	}
}
```

刷新一个：先从缓存摘掉，再拿写锁销毁。对已经建好在用的实例，写锁拿到说明走代理进来的旧调用都放开了读锁；等写锁没有时限。

<!-- src: spring-cloud-commons/spring-cloud-context/src/main/java/org/springframework/cloud/context/scope/GenericScope.java:154-169 -->
```java
protected boolean destroy(String name) {
	BeanLifecycleWrapper wrapper = this.cache.remove(name);
	if (wrapper != null) {
		Lock lock = this.locks.get(wrapper.getName()).writeLock();
		lock.lock();
		try {
			wrapper.destroy();
		}
		finally {
			lock.unlock();
		}
		this.errors.remove(name);
		return true;
	}
	return false;
}
```

下次访问时发现缓存里没有，就按新配置建一个；销毁回调只在登记过时执行。

<!-- src: spring-cloud-commons/spring-cloud-context/src/main/java/org/springframework/cloud/context/scope/GenericScope.java:370-393 -->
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

public void destroy() {
	if (this.callback == null) {
		return;
	}
	synchronized (this) {
		Runnable callback = this.callback;
		if (callback != null) {
			callback.run();
		}
		this.callback = null;
		this.bean = null;
	}
}
```

全部刷新：缓存整个清掉后逐个拿写锁销毁，单个抛运行时异常不挡其余，最后把第一个抛出去。

<!-- src: spring-cloud-commons/spring-cloud-context/src/main/java/org/springframework/cloud/context/scope/GenericScope.java:125-146 -->
```java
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
		}
		catch (RuntimeException e) {
			errors.add(e);
		}
	}
	if (!errors.isEmpty()) {
		throw wrapIfNecessary(errors.get(0));
	}
	this.errors.clear();
```

触发方是 `RefreshScope`；`refreshAll` 里上面那一步抛异常时，后面的刷新完成事件不会发。

<!-- src: spring-cloud-commons/spring-cloud-context/src/main/java/org/springframework/cloud/context/scope/refresh/RefreshScope.java:165-170 -->
```java
@ManagedOperation(description = "Dispose of the current instance of all beans "
		+ "in this scope and force a refresh on next method execution.")
public void refreshAll() {
	super.destroy();
	this.context.publishEvent(new RefreshScopeRefreshedEvent());
}
```

框架的坑：

- 摘缓存在拿写锁之前。这中间进来的调用可能建出新实例，和还在用的旧实例短时间并存。
- 有写锁在排队时，新的读锁一般也要等（JDK `ReentrantReadWriteLock` 的行为）。一个很慢的调用会让刷新和后面所有调用一起卡住。
- 读锁不能升级成写锁（JDK 的行为）：不要在这个 bean 的方法里刷新它自己。
- 锁只盖住方法调用本身。方法返回的流、异步回调仍引用旧实例时，不在保护内。

## 实现者写什么

给 bean 标 `@RefreshScope`，需要关闭的提供销毁回调；触发方调 `refresh(name)` 或 `refreshAll()`。

## 写错了谁来拦

编译期没有检查。新实例建失败在**下一次调用时**才抛给调用方（并记进错误表），那时旧实例已经销毁。默认在容器启动后提前建好非懒加载的，刷新之后则等到用时才建。

## 照着写

### 规则

1. 实例只在 `use` 传进去的函数里用，不带出去：不返回它，不在异步回调里留着。检查：函数返回的是业务结果。
2. 换实例要拿写锁且带时限，超时放弃并告诉调用方。检查：没有无时限的 `writeLock().lock()`。
3. 新实例在锁外先建好并校验，建失败保留旧的。检查：让工厂抛错，旧实例仍可用。
4. 正持有读锁的线程不许发起换新。检查：这样调用立刻抛异常。
5. 旧实例在换完并放开写锁后关闭；关闭抛错只记日志。检查：关闭抛错时新实例照常服务。
6. 使用方进不来要限时失败，不无限排队。检查：`use` 超时抛出明确的忙异常。
7. 锁里的远程调用有自己的超时，且短于换新的等待时限。检查：客户端构造参数里有超时。
8. 批量换新逐个做，一个失败不挡其余，最后报出失败的名单。检查：返回值列出失败项。

### 骨架

示意，已编译，未运行（Java 21）。

<!-- skel -->
```java
import java.time.Duration;
import java.util.*;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.locks.ReentrantReadWriteLock;
import java.util.function.Function;
import java.util.function.Supplier;

final class BusyException extends RuntimeException {
    BusyException(String m) { super(m); }
}

final class Swappable<T extends AutoCloseable> {
    private final ReentrantReadWriteLock lock = new ReentrantReadWriteLock();
    private final Supplier<T> factory;
    private final Duration enterLimit, swapLimit;
    private T current;                             // 只在锁里读写

    Swappable(Supplier<T> factory, Duration enterLimit, Duration swapLimit) {
        this.factory = factory; this.enterLimit = enterLimit; this.swapLimit = swapLimit;
        this.current = Objects.requireNonNull(factory.get(), "实例");   // 启动时就建好，建不出来不启动
    }

    // 规则 1：实例只交给函数，不往外返回
    <R> R use(Function<? super T, R> work) {
        // 规则 6：限时进门
        if (!acquire(lock.readLock(), enterLimit)) throw new BusyException("正在换配置，请稍后重试");
        try {
            return work.apply(current);
        } finally {
            lock.readLock().unlock();
        }
    }

    void swap() {
        // 规则 4：读锁升不了写锁，直接拒绝；要在排队之前判
        if (lock.getReadHoldCount() > 0) throw new IllegalStateException("使用中不能换配置");
        swapExclusively();
    }

    private synchronized void swapExclusively() {  // 同一时刻只有一个换新
        // 规则 3：锁外先建新的，抛错时旧的原样还在
        T next = Objects.requireNonNull(factory.get(), "新实例");
        // 规则 2：带时限拿写锁
        if (!acquire(lock.writeLock(), swapLimit)) {
            close(next);
            throw new BusyException("在用的调用超时未结束，本次没有换");
        }
        T old;
        try {
            old = current;
            current = next;
        } finally {
            lock.writeLock().unlock();
        }
        close(old);                                // 规则 5：已经没人在用旧的
    }

    private static boolean acquire(java.util.concurrent.locks.Lock l, Duration limit) {
        try {
            return l.tryLock(limit.toNanos(), TimeUnit.NANOSECONDS);
        } catch (InterruptedException e) {
            Thread.currentThread().interrupt();
            return false;
        }
    }

    private static void close(AutoCloseable c) {
        // 规则 5：关闭出错只记下
        try { c.close(); } catch (Exception e) { System.err.println("旧实例关闭失败: " + e); }
    }
}

final class Channel implements AutoCloseable {
    private final String key;
    private final Duration callTimeout;            // 规则 7：远程调用自带超时
    Channel(String key, Duration callTimeout) { this.key = key; this.callTimeout = callTimeout; }
    String charge(String orderId) { return orderId + " 用密钥 " + key + " 扣款，超时 " + callTimeout; }
    @Override public void close() { }
}

final class Channels {
    private final Map<String, Swappable<Channel>> all = new LinkedHashMap<>();

    Channels(Map<String, Supplier<String>> keys) {
        keys.forEach((name, key) -> all.put(name, new Swappable<>(
                () -> {
                    String k = key.get();
                    if (k == null || k.isBlank()) throw new IllegalStateException("密钥为空");   // 规则 3：校验
                    return new Channel(k, Duration.ofSeconds(5));
                },
                Duration.ofSeconds(2), Duration.ofSeconds(15))));      // 规则 7：5 秒短于换新时限
    }

    String pay(String channel, String orderId) {
        Swappable<Channel> s = Objects.requireNonNull(all.get(channel), "没有这个渠道: " + channel);
        return s.use(c -> c.charge(orderId));
    }

    // 规则 8：逐个换，返回没换成的
    List<String> refreshAll() {
        List<String> failed = new ArrayList<>();
        all.forEach((name, s) -> {
            try { s.swap(); } catch (RuntimeException e) { failed.add(name + ": " + e.getMessage()); }
        });
        return failed;
    }
}
```

### 边界情况

- 空输入或 null：工厂返回 null、密钥为空都抛异常，旧实例保留；渠道名不存在报错。
- 重复与重入：同一线程可嵌套 `use`；`use` 里调 `swap` 立刻报错。
- 并发：换新之间串行；写锁在排队时新来的 `use` 一起等，超过进门时限报忙。
- 失败或结果不明：扣款调用超时后结果不明，骨架没有处理，业务里要按单号查渠道。
- 上限：进门 2 秒、换新 15 秒，写在装配处。
- 长时间运行：函数不返回就一直占着读锁，只能靠规则 7 的超时。
- 进程退出：当前实例的关闭，骨架没有处理。
- 多实例部署：每个进程各换各的，新旧密钥要有重叠有效期。

### 和规格卡不一样的地方

- 框架先摘旧的、用时才建新的。这里照本页：先建好校验过再换，理由是建失败时旧的还能用。新旧不能同时存在（独占端口、独占文件）时只能照框架的次序，在写锁里先关后建。
- 框架没有排空时限。业务代码听规格卡，带时限。
- 规格卡现在要求超时后先走升级手段、再等复查时限（R6、R10）。骨架到点直接放弃本次换新，这两步没做。业务代码听规格卡。
