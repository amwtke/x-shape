# 声明「先建它再建我」，销毁反过来（depends-on）

[← 返回](README.md) · [规格卡](../../../shapes/S14-deferred-readiness.md) · 实例 `Z01-19`，部分 · [直接看「照着写」](#照着写)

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

### 规则

1. `dependsOn` 只写看不见的依赖（建表、装证书这类副作用）；拿对象引用的依赖走构造器参数。检查：声明的每一项都说得出是哪个副作用。
2. 名字用常量；找不到、重名都启动失败。检查：写错一个名字，启动抛错。
3. 启动前先查环，报出整条依赖路径。检查：造一个环，没有任何部件被启动。
4. 停机按实际启动顺序反过来走，不另写一份清单。检查：停机日志和启动日志正好相反。
5. `start()` 返回「何时真正可用」，启动器带超时地等；超时就启动失败。检查：让它永不完成，启动报出是谁超时。
6. 启动到一半失败，把已经动过的部件停掉再抛错。检查：第三个抛错，前两个和它自己都收到 `stop()`。
7. 某个部件停止失败只记下，继续停别的。检查：让一个 `stop()` 抛错，其余仍被停。

### 骨架

示意，已编译，未运行（Java 21）。

<!-- skel -->
```java
import java.time.*;
import java.util.*;
import java.util.concurrent.*;

interface Component {
    String name();
    default List<String> dependsOn() { return List.of(); }
    CompletionStage<Void> start();                    // 完成 = 真正可用
    void stop();                                      // 没启动成功也能调
}

final class Names { static final String SCHEMA = "schema", CERT = "gateway-cert", CONSUMER = "consumer"; }

final class Launcher {
    private final Map<String, Component> all = new LinkedHashMap<>();
    private final Deque<Component> started = new ArrayDeque<>();
    private final Duration timeout;
    private boolean used;

    Launcher(List<Component> list, Duration timeout) {
        this.timeout = timeout;
        for (Component c : list)                      // 规则 2：重名启动失败
            if (all.put(c.name(), c) != null) throw new IllegalStateException("重名: " + c.name());
    }
    synchronized void startAll() {
        if (used) throw new IllegalStateException("只能启动一次");
        used = true;
        List<Component> order = new ArrayList<>();    // 规则 3：先排完序、查完环，再启动
        Set<String> done = new HashSet<>();
        all.keySet().forEach(n -> visit(n, new ArrayList<>(), done, order));
        try {
            for (Component c : order) {
                started.push(c);                      // 规则 6：动过就记账
                await(c);
            }
        } catch (RuntimeException | Error e) { stopAll(); throw e; }
    }
    private void visit(String name, List<String> path, Set<String> done, List<Component> order) {
        if (done.contains(name)) return;
        Component c = all.get(name);
        // 规则 2：找不到依赖启动失败
        if (c == null) throw new IllegalStateException("找不到依赖: " + name + "，路径 " + path);
        if (path.contains(name)) throw new IllegalStateException("循环依赖: " + path + " -> " + name);
        path.add(name);
        c.dependsOn().forEach(d -> visit(d, path, done, order));
        path.remove(path.size() - 1);
        done.add(name);
        order.add(c);
    }
    private void await(Component c) {
        try {                                         // 规则 5：带超时地等
            c.start().toCompletableFuture().get(timeout.toMillis(), TimeUnit.MILLISECONDS);
        } catch (TimeoutException e) {
            throw new IllegalStateException(c.name() + " 在 " + timeout + " 内没就绪", e);
        } catch (ExecutionException e) {
            throw new IllegalStateException(c.name() + " 启动失败", e.getCause());
        } catch (InterruptedException e) {
            Thread.currentThread().interrupt();
            throw new IllegalStateException("启动被中断: " + c.name(), e);
        }
    }
    synchronized void stopAll() {
        while (!started.isEmpty()) {                  // 规则 4：按启动顺序倒着停
            Component c = started.pop();
            try { c.stop(); }                         // 规则 7：一个失败不挡别的
            catch (RuntimeException | Error e) { System.err.println("停止失败 " + c.name() + ": " + e); }
        }
    }
}

final class Schema implements Component {
    public String name() { return Names.SCHEMA; }
    public CompletionStage<Void> start() { return CompletableFuture.runAsync(() -> { /* 建表 */ }); }
    public void stop() { }
}
final class GatewayCert implements Component {
    public String name() { return Names.CERT; }
    public CompletionStage<Void> start() { return CompletableFuture.runAsync(() -> { /* 装证书 */ }); }
    public void stop() { }
}
final class OrderStore {                              // 规则 1：拿引用的依赖走构造器
    private final Set<String> handled = ConcurrentHashMap.newKeySet();
    boolean markHandled(String orderId) { return handled.add(orderId); }
}
final class OrderConsumer implements Component {
    private final OrderStore store;
    private volatile boolean running;
    OrderConsumer(OrderStore store) { this.store = Objects.requireNonNull(store); }
    public String name() { return Names.CONSUMER; }
    public List<String> dependsOn() { return List.of(Names.SCHEMA, Names.CERT); }   // 只写副作用依赖
    public CompletionStage<Void> start() { running = true; return CompletableFuture.completedFuture(null); }
    public void stop() { running = false; }
    void onPaid(String orderId) {                     // 业务方法
        if (!running) throw new IllegalStateException("消费者没在运行");   // 让消息重投
        if (store.markHandled(orderId)) System.out.println("发货 " + orderId);
    }
}

final class App {                                     // 装配和调用方
    static OrderConsumer boot() {
        OrderConsumer consumer = new OrderConsumer(new OrderStore());
        Launcher launcher = new Launcher(
                List.of(consumer, new Schema(), new GatewayCert()), Duration.ofSeconds(30));
        launcher.startAll();
        Runtime.getRuntime().addShutdownHook(new Thread(launcher::stopAll));
        return consumer;                              // 消息层拿它调 onPaid
    }
}
```

### 边界情况

- 空清单：什么都不启动，不报错。`dependsOn()` 返回 null 会抛 `NullPointerException`。
- 重复或重入：`startAll` 第二次抛错；`stopAll` 重复调无害。部件的 `start()` 里不要调启动器。
- 并发：启动和停止互斥。停机钩子在启动成功后才挂上；启动途中进程被杀，不会走 `stop()`。
- 超时：只停掉并报错，超时的那个后台任务可能还在跑。它的 `stop()` 要能打断自己，骨架没有处理。
- 数量与深度：依赖链用递归排序，几百个部件没问题。
- 消息重复：`markHandled` 去重，记录在内存里。业务里要落库。发货在记号之后失败会丢，业务里要把两者放进同一个事务或出件表。

### 和规格卡不一样的地方

- 规格卡要求缺依赖返回「未就绪」、挂名单、依赖到了再重试，不许睡眠等待。这里是排好序、阻塞着等。**这里照本页**：只限进程启动期、依赖都在本进程清单里、就绪时间有上限的场合。依赖由别的系统在不确定时刻产生时，听规格卡。
- 规格卡有「部件撤回时整体拆掉」。这里只有停机时整体停。运行中部件会离开的，听规格卡。
- 规格卡要求超时后报出缺哪些部件。这里报的是超时的那一个，下游没启动的不列。需要完整清单时听规格卡。
- 规格卡要求超时从登记起算、中途不重置，并且大于所等部件最长要花的时间。这里每个部件从调它的 `start()` 那一刻另起一段，整个启动最坏是部件数乘超时；部件也不报最长耗时。**起算点照本页**：一个个按顺序起，轮到谁时它的依赖已经好了，等待不嵌套。超时值听规格卡：要大于最慢那个 `start()` 的耗时；平台有启动总期限的，按最坏总和核一遍。
