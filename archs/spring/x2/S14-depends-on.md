# 声明「先建它再建我」，销毁反过来（depends-on）

[← 返回](README.md) · [规格卡](../../../shapes/S14-deferred-readiness.md) · 实例 `Z01-19`，部分

## 什么时候照它写

甲用到乙的副作用，却不持有乙的引用。靠注入看不出先后，只能显式声明。
业务例子：订单消费者启动前，建表和初始化支付网关证书这两件事必须做完。
别什么时候用：甲本来就持有乙（构造器参数），让注入决定先后即可。依赖要过一阵才就绪（等远端服务）时，这个机制帮不了，它不会重试。

## 框架固定的流程

建某个 Bean 之前，对它声明的每个依赖：查环、记下关系、当场取（没建就建）。

<!-- src: spring-beans/src/main/java/org/springframework/beans/factory/support/AbstractBeanFactory.java:301-316 -->
```java
// Guarantee initialization of beans that the current bean depends on.
String[] dependsOn = mbd.getDependsOn();
if (dependsOn != null) {
	for (String dep : dependsOn) {
		if (isDependent(beanName, dep)) {
			throw new BeanCreationException(mbd.getResourceDescription(), beanName,
					"Circular depends-on relationship between '" + beanName + "' and '" + dep + "'");
		}
		registerDependentBean(dep, beanName);
		try {
			getBean(dep);
		}
		catch (NoSuchBeanDefinitionException ex) {
			throw new BeanCreationException(mbd.getResourceDescription(), beanName,
					"'" + beanName + "' depends on missing bean '" + dep + "'", ex);
		}
```

关系记在一张表里。销毁时先销毁依赖我的，再销毁我。

<!-- src: spring-beans/src/main/java/org/springframework/beans/factory/support/DefaultSingletonBeanRegistry.java:765-779 -->
```java
protected void destroyBean(String beanName, @Nullable DisposableBean bean) {
	// Trigger destruction of dependent beans first...
	Set<String> dependentBeanNames;
	synchronized (this.dependentBeanMap) {
		// Within full synchronization in order to guarantee a disconnected Set
		dependentBeanNames = this.dependentBeanMap.remove(beanName);
	}
	if (dependentBeanNames != null) {
		if (logger.isTraceEnabled()) {
			logger.trace("Retrieved dependent beans for bean '" + beanName + "': " + dependentBeanNames);
		}
		for (String dependentBeanName : dependentBeanNames) {
			destroySingleton(dependentBeanName);
		}
	}
```

读法：注入产生的依赖也记进同一张表，但要等依赖取到之后才记。所以声明方向和注入方向相反时，上面的查环多半看不见（见下文）。

## 实现者写什么

在类或 `@Bean` 方法上写 `@DependsOn("bean名")`，XML 里写 `depends-on`。注解在这里变成定义上的一个字段：

<!-- src: spring-context/src/main/java/org/springframework/context/annotation/AnnotationConfigUtils.java:238-241 -->
```java
AnnotationAttributes dependsOn = attributesFor(metadata, DependsOn.class);
if (dependsOn != null) {
	abd.setDependsOn(dependsOn.getStringArray("value"));
}
```

## 写错了谁来拦

成环在第 305 行抛 `BeanCreationException`；名字写错、找不到，在第 313-315 行抛同类异常（上面已贴）。依赖自己创建失败也会向外抛。

拦不住的几种：

- 声明方向和注入方向相反（甲 `depends-on` 乙，乙又注入甲）：不保证报环。允许循环引用时，字段或 setter 注入可能照样建成，甲建的时候乙还没初始化完；构造器注入或关掉循环引用时抛的是 `BeanCurrentlyInCreationException`（推断，按代码走的，没运行）。别这么写。
- 漏写声明：可能碰巧按对的顺序建，换个扫描顺序就出错。没有任何检查。
- 依赖是原型 Bean：这里只是 `getBean` 一次、结果丢掉，你用到的不是这个实例（从第 311 行可见返回值没有保存）。
- 「建好」只等到初始化方法返回。里面起的异步任务没做完，框架不知道。
- 销毁时某个 `destroy` 抛异常只记一条 warn，继续销毁别的。

<!-- src: spring-beans/src/main/java/org/springframework/beans/factory/support/DefaultSingletonBeanRegistry.java:782-790 -->
```java
if (bean != null) {
	try {
		bean.destroy();
	}
	catch (Throwable ex) {
		if (logger.isWarnEnabled()) {
			logger.warn("Destruction of bean with name '" + beanName + "' threw an exception", ex);
		}
	}
```

## 照着写

规则：

1. 能用构造器参数表达的依赖，不另外声明。
2. 声明用常量做名字，找不到名字就启动失败。
3. 启动时查环，报出整条依赖路径。
4. 停机顺序用同一张依赖表反过来走，不另写一份。
5. 异步就绪的依赖，让它的初始化方法阻塞到真正可用，并设超时；超时就启动失败。

示意，已编译，未运行（Java）：

```text
// start() 要阻塞到真正可用，超时就抛异常
interface Component { String name(); List<String> dependsOn(); void start(); void stop(); }

final class Launcher {
    private final Map<String, Component> all = new HashMap<>();
    private final Deque<Component> started = new ArrayDeque<>();
    private final Set<String> done = new HashSet<>(), path = new LinkedHashSet<>();
    Launcher(List<Component> list) {
        for (Component c : list) if (all.put(c.name(), c) != null) throw new IllegalStateException("重名: " + c.name());
    }

    void startAll() {
        try { all.keySet().forEach(this::start); }
        catch (RuntimeException | Error e) { stopAll(); throw e; }   // 停掉已启动的
    }

    private void start(String name) {
        if (done.contains(name)) return;
        Component c = all.get(name);
        if (c == null) throw new IllegalStateException("找不到依赖: " + name);
        if (!path.add(name)) throw new IllegalStateException("循环依赖: " + path + " -> " + name);
        c.dependsOn().forEach(this::start);
        c.start();
        path.remove(name);
        started.push(c); done.add(name);
    }
    void stopAll() {
        while (!started.isEmpty()) {
            Component c = started.pop();
            try { c.stop(); }
            catch (RuntimeException e) { System.err.println("停止失败 " + c.name() + ": " + e); }
        }
        done.clear(); path.clear();
    }
}
```

和规格卡不一样的地方：

- 没有「稍后再试」和挂起名单：是当场递归先建依赖，建不出来就失败。
- 没有聚合装配：不存在「多个部件到齐才整体启动」这一步。
- 依赖全靠事先声明或注入发现，没有超时。
