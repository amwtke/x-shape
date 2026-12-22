# 按依赖倒序销毁（DefaultSingletonBeanRegistry）

[← 返回](README.md) · [规格卡](../../../shapes/S09-scoped-resource.md) · 实例 `Z01-18`，贴合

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

规则：

1. 「创建成功」和「登记怎么关」写在同一个方法里，调用方拿不到没登记的对象。
2. 创建时就声明依赖了谁。能查：被依赖者一定已经登记。
3. 关闭时先关依赖方，再按登记反序。
4. 单个关闭失败记下来，接着关别的，最后汇总报告。
5. 初始化函数自己失败时，自己收拾已经打开的部分。

示意，已编译，未运行（Java）：

```text
final class Resources {
    private final Map<String, AutoCloseable> closers = new LinkedHashMap<>();
    private final Map<String, Set<String>> usedBy = new HashMap<>();
    private boolean closing;

    synchronized <T extends AutoCloseable> T open(String name, Supplier<T> factory, String... uses) {
        if (closing) throw new IllegalStateException("正在关闭，不能再建 " + name);
        if (closers.containsKey(name) || !closers.keySet().containsAll(List.of(uses))) {
            throw new IllegalStateException("重名或依赖未建: " + name);
        }
        T r = factory.get();
        closers.put(name, r);
        for (String u : uses) usedBy.computeIfAbsent(u, k -> new LinkedHashSet<>()).add(name);
        return r;
    }

    synchronized List<Throwable> closeAll() {
        closing = true;
        List<Throwable> failures = new ArrayList<>();
        List<String> names = new ArrayList<>(closers.keySet());
        for (int i = names.size() - 1; i >= 0; i--) close(names.get(i), failures);
        return failures;
    }
    private void close(String name, List<Throwable> failures) {
        for (String user : usedBy.getOrDefault(name, Set.of())) close(user, failures);
        AutoCloseable c = closers.remove(name);
        if (c == null) return;
        try { c.close(); } catch (Throwable e) { failures.add(e); }
    }
}
```

和规格卡不一样的地方：

- 顺序不是单纯的获取反序：还叠加了一张依赖表。
- 释放动作可以抛异常，框架捕获记日志后继续；规格卡的内核实例里释放没有返回值。
- 没有「所有权转移」这个动作。
