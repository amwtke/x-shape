# 扫描方法注解登记任务，对象销毁时撤掉（@Scheduled）

[← 返回](README.md) · [规格卡](../../../shapes/S32-self-registration.md) · 实例 `Z06-11`，贴合 · [直接看「照着写」](#照着写)

## 什么时候照它写

声明单位是方法，不是类。对象一建好就登记它名下的任务，对象没了任务也要跟着停。
业务例子：订单服务里在方法上标「每分钟关一次超时未付订单」，不去改任何调度总表。
别什么时候用：任务要在运行中由运营增删改时，用数据库里的任务表，不用注解。

## 框架固定的流程

每个 Bean 初始化后扫一遍它的方法。没有注解的类记下来，下次跳过。

<!-- src: spring-context/src/main/java/org/springframework/scheduling/annotation/ScheduledAnnotationBeanPostProcessor.java:276-294 -->
```java
Class<?> targetClass = AopProxyUtils.ultimateTargetClass(bean);
if (!this.nonAnnotatedClasses.contains(targetClass) &&
		AnnotationUtils.isCandidateClass(targetClass, List.of(Scheduled.class, Schedules.class))) {
	Map<Method, Set<Scheduled>> annotatedMethods = MethodIntrospector.selectMethods(targetClass,
			(MethodIntrospector.MetadataLookup<Set<Scheduled>>) method -> {
				Set<Scheduled> scheduledAnnotations = AnnotatedElementUtils.getMergedRepeatableAnnotations(
						method, Scheduled.class, Schedules.class);
				return (!scheduledAnnotations.isEmpty() ? scheduledAnnotations : null);
			});
	if (annotatedMethods.isEmpty()) {
		this.nonAnnotatedClasses.add(targetClass);
		if (logger.isTraceEnabled()) {
			logger.trace("No @Scheduled annotations found on bean class: " + targetClass);
		}
	}
	else {
		// Non-empty set of methods
		annotatedMethods.forEach((method, scheduledAnnotations) ->
				scheduledAnnotations.forEach(scheduled -> processScheduled(scheduled, method, bean)));
```

建好的任务按宿主对象记账。

<!-- src: spring-context/src/main/java/org/springframework/scheduling/annotation/ScheduledAnnotationBeanPostProcessor.java:511-514 -->
```java
synchronized (this.scheduledTasks) {
	Set<ScheduledTask> regTasks = this.scheduledTasks.computeIfAbsent(key, k -> new LinkedHashSet<>(4));
	regTasks.addAll(tasks);
}
```

销毁前按同一把钥匙取消任务和订阅。`cancel(false)` 表示不打断正在跑的那一次。

<!-- src: spring-context/src/main/java/org/springframework/scheduling/annotation/ScheduledAnnotationBeanPostProcessor.java:594-607 -->
```java
synchronized (this.scheduledTasks) {
	tasks = this.scheduledTasks.remove(bean);
	liveSubscriptions = this.reactiveSubscriptions.remove(bean);
}
if (tasks != null) {
	for (ScheduledTask task : tasks) {
		task.cancel(false);
	}
}
if (liveSubscriptions != null) {
	for (Runnable subscription : liveSubscriptions) {
		subscription.run();  // equivalent to cancelling the subscription
	}
}
```

读法：启动阶段扫到的任务，要到容器刷新完成才开始排期（`ContextRefreshedEvent` 时 `finishRegistration`）；刷新后才建的对象当场排。

## 实现者写什么

打开 `@EnableScheduling`，在无参方法上写 `@Scheduled`。`cron`、`fixedDelay`、`fixedRate` 三选一；只给 `initialDelay` 则只跑一次。框架把方法包成 `Runnable`：

<!-- src: spring-context/src/main/java/org/springframework/scheduling/annotation/ScheduledAnnotationBeanPostProcessor.java:536-538 -->
```java
Assert.isTrue(method.getParameterCount() == 0, "Only no-arg methods may be annotated with @Scheduled");
Method invocableMethod = AopUtils.selectInvocableMethod(method, target.getClass());
return new ScheduledMethodRunnable(target, invocableMethod, qualifier, this::resolveObservationRegistry);
```

## 写错了谁来拦

建对象时拦（单例就是启动时）：方法带参数（上面第 536 行）；三种周期给了两种；表达式非法。抛 `IllegalStateException`。例外：响应式返回值的方法带参数，直接抛 `IllegalArgumentException`，不包装。

<!-- src: spring-context/src/main/java/org/springframework/scheduling/annotation/ScheduledAnnotationBeanPostProcessor.java:448-450 -->
```java
if (!fixedDelay.isNegative()) {
	Assert.isTrue(!processedSchedule, errorMessage);
	processedSchedule = true;
```
<!-- src: spring-context/src/main/java/org/springframework/scheduling/annotation/ScheduledAnnotationBeanPostProcessor.java:516-519 -->
```java
catch (IllegalArgumentException ex) {
	throw new IllegalStateException(
			"Encountered invalid @Scheduled method '" + method.getName() + "': " + ex.getMessage());
}
```

拦不住的几种：

- `cron` 占位符解析成 `-`：任务静默不登记。这是有意提供的关闭开关。
- 只有建好的 Bean 会被扫。懒加载又没人用的 Bean，任务永远不出现（推断，依据是扫描挂在初始化之后）。
- 原型 Bean：容器不替它调销毁回调，任务要等到容器关闭才取消（推断，代码在 `manualCancellationOnContextClose` 里兜底）。

## 照着写

### 规则

1. 登记时按「宿主对象」记账；宿主下线时按账撤销，一个不漏。检查：撤销后这个宿主名下没有任务还在排期。
2. 声明不合法（有参数、静态方法、周期不是正数）就启动失败，报出类名和方法名。检查：写一个带参数的任务，启动抛错。
3. 关闭某个任务只用显式开关值 `-1`，并打日志说明「已关闭」。检查：日志里能看到被关掉的任务名。
4. 任务抛出的任何错都要接住并记下，不能漏给线程池。漏出去后这个任务就不再执行。检查：第一次抛错的任务，下一周期仍会跑。
5. 任务本身可重复执行：改状态一律带「旧状态」条件。检查：同一个任务连跑两次，结果和跑一次一样。
6. 启动时把扫到的任务名和预期清单对比，不一致就启动失败。检查：删掉一个注解，启动失败。
7. 全部扫完、核对通过后才开始排期。检查：核对失败时没有任何任务跑过。

### 骨架

示意，已编译，未运行（Java 21）。

<!-- skel -->
```java
import java.lang.annotation.*;
import java.lang.reflect.*;
import java.time.*;
import java.util.*;
import java.util.concurrent.*;
import java.util.stream.*;

@Retention(RetentionPolicy.RUNTIME) @Target(ElementType.METHOD)
@interface Every { long seconds(); }                  // -1 表示关闭

record Job(String name, Object owner, Method method, long seconds) {}

final class JobRegistry implements AutoCloseable {
    private final Map<Object, List<Job>> jobs = new IdentityHashMap<>();
    private final Map<Object, List<ScheduledFuture<?>>> running = new IdentityHashMap<>();
    private final ScheduledExecutorService pool = Executors.newScheduledThreadPool(2);
    private boolean started;

    synchronized void register(Object owner) {
        if (jobs.containsKey(owner)) throw new IllegalStateException("重复登记: " + owner);
        List<Job> found = scan(owner);                // 整个对象都合法才记账
        jobs.put(owner, found);                       // 规则 1：按宿主记账
        if (started) schedule(owner, found);          // 启动后才建的对象当场排期
    }
    synchronized void start(Set<String> expected) {
        if (started) throw new IllegalStateException("重复启动");
        Set<String> actual = jobs.values().stream().flatMap(List::stream)
                .map(Job::name).collect(Collectors.toSet());
        // 规则 6：和预期清单对比
        if (!actual.equals(expected))
            throw new IllegalStateException("任务清单不符，扫到 " + actual + "，预期 " + expected);
        started = true;                               // 规则 7：核对通过才排期
        jobs.forEach(this::schedule);
    }
    synchronized void unregister(Object owner) {
        jobs.remove(owner);                           // 规则 1：按账撤销
        List<ScheduledFuture<?>> list = running.remove(owner);
        if (list != null) list.forEach(f -> f.cancel(false));   // 不打断正在跑的那一次
    }
    private List<Job> scan(Object owner) {
        List<Job> found = new ArrayList<>();
        Set<String> seen = new HashSet<>();
        for (Class<?> c = owner.getClass(); c != Object.class; c = c.getSuperclass()) {
            for (Method m : c.getDeclaredMethods()) {
                Every every = m.getAnnotation(Every.class);
                if (every == null || m.isBridge()) continue;
                String sig = m.getName() + Arrays.toString(m.getParameterTypes());   // 带参数类型，重载不会被吞
                String key = Modifier.isPrivate(m.getModifiers()) ? c.getName() + sig : sig;
                if (!seen.add(key)) continue;         // 父子类同一方法只登记一次
                String name = owner.getClass().getSimpleName() + "." + m.getName();
                // 规则 3：显式关闭要留日志
                if (every.seconds() == -1) { System.out.println("任务已关闭: " + name); continue; }
                // 规则 2：非法声明启动失败
                if (m.getParameterCount() != 0 || Modifier.isStatic(m.getModifiers()) || every.seconds() <= 0)
                    throw new IllegalStateException("非法任务: " + name);
                m.setAccessible(true);
                found.add(new Job(name, owner, m, every.seconds()));
            }
        }
        return found;
    }
    private void schedule(Object owner, List<Job> list) {
        running.put(owner, list.stream().<ScheduledFuture<?>>map(j -> pool.scheduleWithFixedDelay(
                () -> run(j), j.seconds(), j.seconds(), TimeUnit.SECONDS)).toList());
    }
    private void run(Job j) {
        // 规则 4：任何错都接住（方法里抛的 Error 也包在 InvocationTargetException 里）
        try { j.method().invoke(j.owner()); }
        catch (InvocationTargetException e) { System.err.println(j.name() + " 失败: " + e.getCause()); }
        catch (Exception e) { System.err.println(j.name() + " 调不起来: " + e); }
    }
    @Override public void close() {
        pool.shutdown();                              // 周期任务不再触发
        try {
            if (!pool.awaitTermination(30, TimeUnit.SECONDS)) pool.shutdownNow();
        } catch (InterruptedException e) { pool.shutdownNow(); Thread.currentThread().interrupt(); }
    }
}

final class OrderService {
    private record Order(String state, Instant createdAt) {}
    private final Map<String, Order> orders = new ConcurrentHashMap<>();

    void place(String id) { orders.putIfAbsent(id, new Order("PENDING", Instant.now())); }
    boolean pay(String id) {
        Order o = orders.get(id);
        return o != null && o.state().equals("PENDING")
                && orders.replace(id, o, new Order("PAID", o.createdAt()));
    }
    @Every(seconds = 60) void closeUnpaid() {
        Instant deadline = Instant.now().minus(Duration.ofMinutes(30));
        orders.forEach((id, o) -> {
            // 规则 5：只有仍是 PENDING 的那一条会被关掉
            if (o.state().equals("PENDING") && o.createdAt().isBefore(deadline))
                orders.replace(id, o, new Order("CLOSED", o.createdAt()));
        });
    }
}

final class App {                                     // 装配
    static OrderService boot() {
        JobRegistry registry = new JobRegistry();
        OrderService orderService = new OrderService();
        registry.register(orderService);
        registry.start(Set.of("OrderService.closeUnpaid"));
        Runtime.getRuntime().addShutdownHook(new Thread(registry::close));
        return orderService;                          // 调用方照常 place / pay
    }
}
```

### 边界情况

- 空对象：`register(null)` 在取类型时抛 `NullPointerException`。没有注解的对象记一个空账。
- 重复登记：同一个对象第二次登记抛错。同一个类的两个实例会各跑一份，任务名相同，清单核对分不出来。
- 重入与并发：`register`、`unregister`、`start` 互斥。同一个任务用固定间隔排期，上一次没完不会开下一次。`unregister` 返回时正在跑的那一次可能还没结束。
- 失败与结果不明：错误只记日志，下一周期再来。任务里调外部系统超时，骨架没有处理，业务里要自己查结果再改状态。
- 上限与长时间运行：线程固定 2 个，任务卡死会占住线程，骨架没有单次超时。停机最多等 30 秒。
- 多个应用实例：每个实例都会跑一遍。靠规则 5 保证结果对；不能重复发的动作（发短信）要另加分布式锁或发送记录。

### 和规格卡不一样的地方

- 规格卡要求用标记接口加级别注解声明。这里声明单位是方法，没有级别。**这里照本页**：定时任务之间没有先后，级别无意义。任务之间一旦有先后，听规格卡，或改成一个任务里顺序调用。
- 规格卡要求记录每个入口的结果和耗时。骨架只记了失败。**听规格卡**，上线前在 `run` 里补耗时和成功记录。
- 多了按宿主撤销，规格卡的登记是一次性的。对象会下线时照本页。
