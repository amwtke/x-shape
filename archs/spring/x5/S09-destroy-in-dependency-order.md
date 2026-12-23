# 按依赖倒序销毁（DefaultSingletonBeanRegistry）

[← 返回](README.md) · [规格卡](../../../shapes/S09-scoped-resource.md) · 实例 `Z01-18`，贴合 · [直接看「照着写」](#照着写)

## 什么时候照它写

进程里陆续建出一批要关的东西（连接池、订阅、后台线程），彼此有依赖，关闭时要先关「用别人的」，再关「被用的」。
业务例子：订单服务里，消息消费者用着数据库连接池，停机时先停消费者，再关连接池。
别用：资源只在一个方法里用，写 try-with-resources 就够了。

## 框架固定的流程

建好一个就登记一个。只有需要销毁的单例和自定义作用域的对象会登记，原型对象不登记。

<!-- src: spring-beans/src/main/java/org/springframework/beans/factory/support/AbstractBeanFactory.java:1925-1932 -->
```java
if (!mbd.isPrototype() && requiresDestruction(bean, mbd)) {
	if (mbd.isSingleton()) {
		// Register a DisposableBean implementation that performs all destruction
		// work for the given bean: DestructionAwareBeanPostProcessors,
		// DisposableBean interface, custom destroy method.
		registerDisposableBean(beanName, new DisposableBeanAdapter(
				bean, beanName, mbd, getBeanPostProcessorCache().destructionAware));
	}
```

整体关闭：先立「销毁中」标志，再按登记的反序逐个销毁。

<!-- src: spring-beans/src/main/java/org/springframework/beans/factory/support/DefaultSingletonBeanRegistry.java:686-694 -->
```java
this.singletonsCurrentlyInDestruction = true;

String[] disposableBeanNames;
synchronized (this.disposableBeans) {
	disposableBeanNames = StringUtils.toStringArray(this.disposableBeans.keySet());
}
for (int i = disposableBeanNames.length - 1; i >= 0; i--) {
	destroySingleton(disposableBeanNames[i]);
}
```

销毁一个之前，先把依赖它的全部销毁（递归）。

<!-- src: spring-beans/src/main/java/org/springframework/beans/factory/support/DefaultSingletonBeanRegistry.java:772-791 -->
```java
if (dependentBeanNames != null) {
	if (logger.isTraceEnabled()) {
		logger.trace("Retrieved dependent beans for bean '" + beanName + "': " + dependentBeanNames);
	}
	for (String dependentBeanName : dependentBeanNames) {
		destroySingleton(dependentBeanName);
	}
}

// Actually destroy the bean now...
if (bean != null) {
	try {
		bean.destroy();
	}
	catch (Throwable ex) {
		if (logger.isWarnEnabled()) {
			logger.warn("Destruction of bean with name '" + beanName + "' threw an exception", ex);
		}
	}
}
```

## 实现者写什么

一般只需实现 `destroy` 或指定销毁方法，登记是框架做的。框架看不出来的依赖（比如只按名字用到），手工调 `registerDependentBean(被依赖的, 依赖方)`。

<!-- src: spring-beans/src/main/java/org/springframework/beans/factory/support/DefaultSingletonBeanRegistry.java:588-597 -->
```java
public void registerDependentBean(String beanName, String dependentBeanName) {
	String canonicalName = canonicalName(beanName);

	synchronized (this.dependentBeanMap) {
		Set<String> dependentBeans =
				this.dependentBeanMap.computeIfAbsent(canonicalName, key -> new LinkedHashSet<>(8));
		if (!dependentBeans.add(dependentBeanName)) {
			return;
		}
	}
```

## 写错了谁来拦

关闭过程中再要还没建的单例，直接抛错。

<!-- src: spring-beans/src/main/java/org/springframework/beans/factory/support/DefaultSingletonBeanRegistry.java:289-293 -->
```java
if (this.singletonsCurrentlyInDestruction) {
	throw new BeanCreationNotAllowedException(beanName,
			"Singleton bean creation not allowed while singletons of this factory are in destruction " +
			"(Do not request a bean from a BeanFactory in a destroy method implementation!)");
}
```

单个销毁失败只记 warn，其余继续（上面 783-790）。

框架的坑：

- 登记发生在初始化成功之后。初始化中途抛错的对象不会被调销毁方法，它已经打开的东西要自己在初始化里关。
- 原型对象从不登记，框架不替你销毁，也不提醒。
- 一个对象内部有好几步销毁时，前置处理器抛错会跳过它后面的 `destroy`、`close`（`DisposableBeanAdapter.java:187-191` 没有 try）。
- 没声明的依赖只能靠登记反序兜底。

## 照着写

### 规则

1. 「创建成功」和「登记怎么关」在同一个方法里。检查：业务代码里没有单独的登记调用。
2. 创建时声明依赖了谁，被依赖的必须已经登记。检查：依赖写错名字时启动失败。
3. 关闭时先关依赖方，再按登记反序。检查：消费者的关闭记录早于连接池。
4. 单个关闭失败记下来接着关，最后汇总。检查：让一个 `close` 抛错，其余仍关闭。
5. 创建函数自己失败时，自己关掉已经打开的部分。检查：第二步抛错后第一步的东西已关。
6. 启动到一半失败，把已建好的全部关掉再抛错。检查：让第二个组件创建失败，第一个被关闭。
7. 开始关闭后不能再建；重复关闭无害。检查：关两次，每个只关一次。

### 骨架

示意，已编译，未运行（Java 21）。

<!-- skel -->
```java
import java.util.*;
import java.util.function.*;

final class Resources {
    private final LinkedHashMap<String, AutoCloseable> closers = new LinkedHashMap<>();
    private final Map<String, Set<String>> usedBy = new HashMap<>();
    private boolean closing;

    // 规则 1：建和登记一个方法
    synchronized <T extends AutoCloseable> T open(String name, Supplier<T> factory, String... uses) {
        // 规则 7：关闭开始后不能再建
        if (closing) throw new IllegalStateException("正在关闭，不能再建 " + name);
        // 规则 2：依赖必须已登记
        if (closers.containsKey(name) || !closers.keySet().containsAll(List.of(uses))) {
            throw new IllegalStateException("重名或依赖未建: " + name);
        }
        T r = Objects.requireNonNull(factory.get(), name);
        closers.put(name, r);
        for (String u : uses) usedBy.computeIfAbsent(u, k -> new LinkedHashSet<>()).add(name);
        return r;
    }
    synchronized List<Exception> closeAll() {
        closing = true;
        List<Exception> failures = new ArrayList<>();
        List<String> names = new ArrayList<>(closers.keySet());
        // 规则 3：按登记反序
        for (int i = names.size() - 1; i >= 0; i--) close(names.get(i), failures);
        return failures;
    }
    private void close(String name, List<Exception> failures) {
        // 规则 3：先关用它的
        for (String user : usedBy.getOrDefault(name, Set.of())) close(user, failures);
        // 规则 7：取走即只关一次
        AutoCloseable c = closers.remove(name);
        if (c == null) return;
        // 规则 4：失败记下接着关
        try { c.close(); }
        catch (Throwable e) { failures.add(new IllegalStateException("关闭失败: " + name, e)); }
    }
}

interface Broker { AutoCloseable connect(); AutoCloseable subscribe(AutoCloseable connection, AutoCloseable db); }

final class OrderConsumer implements AutoCloseable {
    private final AutoCloseable connection;
    private final AutoCloseable subscription;
    private OrderConsumer(AutoCloseable c, AutoCloseable s) { connection = c; subscription = s; }

    static OrderConsumer start(Broker broker, AutoCloseable db) {
        AutoCloseable c = broker.connect();
        try {
            return new OrderConsumer(c, broker.subscribe(c, db));
        } catch (Throwable e) {
            // 规则 5：半途失败收掉已打开的
            try { c.close(); } catch (Throwable closing) { e.addSuppressed(closing); }
            throw e;
        }
    }
    @Override
    public void close() throws Exception {
        try (connection) { subscription.close(); }   // 订阅先关，连接一定关
    }
}

final class OrderApp {
    static Resources start(Supplier<AutoCloseable> dbFactory, Broker broker) {
        Resources res = new Resources();
        try {
            AutoCloseable db = res.open("db", dbFactory);
            res.open("orderConsumer", () -> OrderConsumer.start(broker, db), "db");
        } catch (RuntimeException | Error e) {
            // 规则 6：启动失败整体关掉
            res.closeAll().forEach(e::addSuppressed);
            throw e;
        }
        Runtime.getRuntime().addShutdownHook(new Thread(() -> res.closeAll()
                .forEach(f -> System.getLogger("app").log(System.Logger.Level.WARNING, f.getMessage(), f))));
        return res;
    }
}
```

### 边界情况

- 空输入或 null：工厂返回 null 抛错；没有依赖就不传 `uses`。
- 重复或重入：重名抛错；`closeAll` 第二次什么都不做。
- 并发：`open` 和 `closeAll` 同一把锁，工厂很慢时关闭要等它。
- 依赖成环：依赖只能指向已登记的，建不出环。
- 失败或超时后结果不明：某个 `close` 卡住会拖住后面全部，骨架没有处理，业务里要给每个关闭设超时。
- 长时间运行：进程被强杀时关闭钩子不跑，外部占用要靠对方超时回收。

### 和规格卡不一样的地方

- 顺序除了获取反序，还叠了一张依赖表。这里照本页：常驻组件有框架看不见的使用关系，单靠反序不够明确。
- 框架里销毁失败只记 warn。听规格卡：记下并让调用方拿到清单。
- 没有「所有权转移」：这类组件一直归登记簿管。要交出去的资源听规格卡，改用[请求结束时归还](S09-request-destruction-callback.md)的 `keep`。
