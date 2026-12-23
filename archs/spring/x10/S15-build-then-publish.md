# 建好了才露面，建失败整体撤掉（MBeanExporter 等）
[← 返回](README.md) · [规格卡](../../../shapes/S15-two-phase-lifecycle.md) · 实例 [`Z08-02`](cases/Z08-02.md)，部分 · [直接看「照着写」](#照着写)

## 什么时候照它写

开通一样东西要做好几步，全做完别人才能看见；中途失败不能留半成品。
业务例子：租户开通要建库、建队列、配域名，全部完成才接单；商品草稿审核通过才上架。
别用：对象是带在途任务的线程池或连接，停机才是难点，看 [停机排空](S15-executor-lifecycle.md)。

## 框架固定的流程

JMX 导出：等单例全部建完才登记；任一步抛运行时异常，把监听器和已登记的全撤掉。

<!-- src: spring-context/src/main/java/org/springframework/jmx/export/MBeanExporter.java:430-454 -->
```java
@Override
public void afterSingletonsInstantiated() {
	try {
		logger.debug("Registering beans for JMX exposure on startup");
		registerBeans();
		registerNotificationListeners();
	}
	catch (RuntimeException ex) {
		// Unregister beans already registered by this exporter.
		unregisterNotificationListeners();
		unregisterBeans();
		throw ex;
	}
}

/**
 * Unregisters all beans that this exported has exposed via JMX
 * when the enclosing {@code ApplicationContext} is destroyed.
 */
@Override
public void destroy() {
	logger.debug("Unregistering JMX-exposed beans on shutdown");
	unregisterNotificationListeners();
	unregisterBeans();
}
```

只记自己登记成功的。名字已被别人占且策略是忽略时，直接返回、不记账，撤销时就不会误删别人的。

<!-- src: spring-context/src/main/java/org/springframework/jmx/support/MBeanRegistrationSupport.java:132-134 -->
```java
// Not registered by us: do not track it, so that
// unregisterBeans() leaves the existing MBean alone.
return;
```

<!-- src: spring-context/src/main/java/org/springframework/jmx/support/MBeanRegistrationSupport.java:156-161 -->
```java
// Track registration and notify listeners.
actualObjectName = (registeredBean != null ? registeredBean.getObjectName() : null);
if (actualObjectName == null) {
	actualObjectName = objectName;
}
this.registeredBeans.add(actualObjectName);
```

根上下文：refresh 成功才挂到 ServletContext；失败把异常挂在同一个属性上，查找方读到就重抛。

<!-- src: spring-web/src/main/java/org/springframework/web/context/ContextLoader.java:251-262 -->
```java
if (this.rootContext instanceof ConfigurableWebApplicationContext cwac && !cwac.isActive()) {
	// The context has not yet been refreshed -> provide services such as
	// setting the parent context, setting the application context id, etc
	if (cwac.getParent() == null) {
		// The context instance was injected without an explicit parent ->
		// determine parent for root web application context, if any.
		ApplicationContext parent = loadParentContext(servletContext);
		cwac.setParent(parent);
	}
	configureAndRefreshWebApplicationContext(cwac, servletContext);
}
servletContext.setAttribute(WebApplicationContext.ROOT_WEB_APPLICATION_CONTEXT_ATTRIBUTE, this.rootContext);
```

<!-- src: spring-web/src/main/java/org/springframework/web/context/ContextLoader.java:279-283 -->
```java
catch (RuntimeException | Error ex) {
	logger.error("Context initialization failed", ex);
	servletContext.setAttribute(WebApplicationContext.ROOT_WEB_APPLICATION_CONTEXT_ATTRIBUTE, ex);
	throw ex;
}
```

内嵌数据库：建好后灌脚本失败，先关库再抛。

<!-- src: spring-jdbc/src/main/java/org/springframework/jdbc/datasource/embedded/EmbeddedDatabaseFactory.java:194-203 -->
```java
if (this.databasePopulator != null) {
	try {
		DatabasePopulatorUtils.execute(this.databasePopulator, this.dataSource);
	}
	catch (RuntimeException ex) {
		// failed to populate, so leave it as not initialized
		shutdownDatabase();
		throw ex;
	}
}
```

## 实现者写什么

使用者只给「导出哪些对象」或「跑哪个脚本」，发布时机和失败撤销由框架定。`FrameworkServlet` 同样在建好、刷新完应用上下文之后才挂到 ServletContext（[`Z28-14`](cases/Z28-14.md)；之后还会调一个默认空实现的 `initFrameworkServlet`）。

## 写错了谁来拦

运行时抛异常，启动失败。没有编译期检查。

框架的坑：

- MBean 是一个个登记的，撤销之前外面已经看得到一部分。要「全有或全无」不能照这一点。
- 导出和灌脚本的撤销只接 `RuntimeException`。这两处碰到 `Error` 也会撤，是因为里层先把任何 `Throwable` 包成了运行时异常（`MBeanExporter.java:641-644`、`DatabasePopulatorUtils.java:59-60`）。照抄这个写法而里层不包装，`Error` 就漏掉了。
- 运行中用 `registerManagedResource` 逐个登记，后一个失败不会撤掉前面的。
- 撤销 MBean 抛 `JMException` 时只记 info 日志。
- 根上下文的属性有三种值：没有、好的、异常。直接读属性不走工具方法会拿错。
- 根上下文关闭是先 `close` 再摘属性，下线顺序与上线不对称（[`Z25-14`](cases/Z25-14.md)）。

## 照着写

### 规则

1. 能失败的事全在发布前做完，发布是创建流程最后一句。检查：发布语句后面没有任何可能抛异常的代码。
2. 发布前任何一步失败（包括 `Error`），倒序撤掉已建的，再抛原异常。检查：第 2 步注入失败，第 1 步被撤。
3. 只撤自己建成的。检查：撤销清单里只有本次成功返回的步骤。
4. 先占号：同一个号不能同时建两次，注销后也不复用。检查：第二次开通同一个号直接报错。
5. 查找和占引用是同一步，取不到就当不存在。检查：没有直接返回裸对象的查找方法。
6. 下线先撤下，引用归零才释放，释放只执行一次；超时不释放。检查：持有句柄时 `close` 返回 false。
7. 撤销或释放出错要记下并继续，不盖住原异常。检查：原异常带着被压制的异常。

### 骨架

示意，已编译，未运行（Java 21）。

<!-- skel -->
```java
import java.time.Duration;
import java.util.*;
import java.util.concurrent.ConcurrentHashMap;

interface Step {
    String name();
    void build(String tenantId) throws Exception;
    void remove(String tenantId) throws Exception;
}

interface Handle extends AutoCloseable { @Override void close(); }

final class Tenant {
    private int refs;
    private boolean retiring, released;

    synchronized Optional<Handle> ref() {
        if (retiring) return Optional.empty();
        refs++;
        boolean[] closed = {false};
        return Optional.of(() -> {
            synchronized (this) {
                if (!closed[0]) { closed[0] = true; refs--; notifyAll(); }
            }
        });
    }

    /** 返回 true 的调用者负责释放，只有一个。 */
    synchronized boolean retire(Duration limit) throws InterruptedException {
        retiring = true; // 之后取不到新引用
        long end = System.nanoTime() + limit.toNanos();
        while (refs > 0) {
            long left = end - System.nanoTime();
            if (left <= 0) return false;
            wait(left / 1_000_000 + 1);
        }
        if (released) return false;
        return released = true;
    }
}

final class TenantRegistry {
    private final List<Step> steps;
    private final Set<String> claimed = ConcurrentHashMap.newKeySet();
    private final Map<String, Tenant> visible = new ConcurrentHashMap<>();

    TenantRegistry(List<Step> steps) {
        if (steps.isEmpty() || steps.stream().map(Step::name).distinct().count() != steps.size())
            throw new IllegalArgumentException("开通步骤为空或重名");
        this.steps = List.copyOf(steps);
    }

    void open(String id) throws Exception {
        if (id == null || id.isBlank()) throw new IllegalArgumentException("租户号为空");
        // 规则 4：先占号，同一个号不能同时建两次，也不能发布两次
        if (!claimed.add(id)) throw new IllegalStateException("租户号已占用: " + id);
        Deque<Step> done = new ArrayDeque<>();
        try {
            // 规则 1：能失败的事全在发布前做
            for (Step s : steps) {
                s.build(id);
                done.push(s); // 规则 3：只记自己建成的
            }
        } catch (Throwable failure) {
            // 规则 2：任何失败都倒序撤掉，再原样抛出
            if (removeAll(id, done, failure)) claimed.remove(id); // 撤干净了才许重来
            throw failure;
        }
        // 规则 1：发布是最后一句
        visible.put(id, new Tenant());
    }

    // 规则 7：撤销出错记在原异常上，继续撤其余的
    private boolean removeAll(String id, Iterable<Step> reversed, Throwable failure) {
        boolean clean = true;
        for (Step s : reversed) {
            try {
                s.remove(id);
            } catch (Throwable t) {
                clean = false;
                if (t != failure) failure.addSuppressed(t);
            }
        }
        return clean;
    }

    // 规则 5：查找和占引用是一步；取不到就当不存在
    Optional<Handle> tryAcquire(String id) {
        Tenant t = visible.get(id);
        return t == null ? Optional.empty() : t.ref();
    }

    boolean close(String id, Duration limit) throws Exception {
        Tenant t = visible.get(id);
        // 规则 6：先撤下，引用归零才释放；超时就留着，下次再调
        if (t == null || !t.retire(limit)) return false;
        visible.remove(id);
        Exception failure = new Exception("租户资源没拆干净: " + id);
        if (!removeAll(id, steps.reversed(), failure)) throw failure;
        return true;
    }
}

final class OrderApi {
    private final TenantRegistry registry;
    OrderApi(TenantRegistry registry) { this.registry = registry; }

    String placeOrder(String tenantId, String orderId) {
        Optional<Handle> found = registry.tryAcquire(tenantId);
        if (found.isEmpty()) return "租户不存在";
        try (Handle h = found.get()) {
            return "已受理 " + tenantId + "/" + orderId;
        }
    }

    // 装配：步骤清单在启动时给定，顺序就是开通顺序
    static OrderApi start(Step database, Step queue, Step domain) {
        return new OrderApi(new TenantRegistry(List.of(database, queue, domain)));
    }
}
```

### 边界情况

- 空输入或 null：租户号空、步骤列表空或重名直接抛异常。
- 重复与并发：占号是原子的；同时 `close` 两次只有一个执行释放。
- 失败：`build` 抛异常的那一步自己负责不留残余，它不在撤销清单里。撤不干净时号一直占着，要人工处理。
- 结果不明：建库调用超时但其实建成了，骨架没有处理。业务里要让 `build` 可重做、`remove` 对不存在的东西不报错。
- 超时：`close` 返回 false，租户已经查不到但资源还在，稍后再调。
- 释放失败：租户已下线，异常上抛；不会自动重试，业务里要记下人工清理。
- 进程重启与多实例：占号、状态、引用都在内存里。骨架没有处理：要落库（状态列加唯一键），启动时清理停在「建设中」的记录。
- 长时间运行：注销过的号永远留在占号表里。

### 和规格卡不一样的地方

- 框架的使用者直接拿对象引用，没有「尝试取引用」。业务代码听规格卡（规则 5、6）。
- 框架里 MBean 逐个露面。业务代码听规格卡：一次发布。
- 规格卡要求只在发布、撤销两处改状态。业务代码听规格卡；骨架里 `Tenant` 的状态只由 `retire` 改。
