# 扫描方法注解登记任务，对象销毁时撤掉（@Scheduled）

[← 返回](README.md) · [规格卡](../../../shapes/S32-self-registration.md) · 实例 `Z06-11`，贴合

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

规则：

1. 登记时按「宿主对象」记账；宿主销毁时按账撤销，一个不漏。
2. 声明不合法就启动失败，报出类名和方法名。
3. 关闭某个任务用显式开关值，并打一条日志说明「已关闭」。
4. 取消不打断正在执行的一次时，任务本身要能幂等重跑。
5. 写一个测试列出全部已登记任务，和预期清单对比，防止漏扫。

示意，已编译，未运行（Java）：

```text
@Retention(RetentionPolicy.RUNTIME) @interface Every { long seconds(); }

final class JobRegistry {
    private final Map<Object, List<ScheduledFuture<?>>> byOwner = new IdentityHashMap<>();
    private final ScheduledExecutorService pool = Executors.newScheduledThreadPool(2);

    synchronized void register(Object owner) {
        if (byOwner.containsKey(owner)) throw new IllegalStateException("重复登记: " + owner);
        for (Method m : owner.getClass().getDeclaredMethods()) {
            Every e = m.getAnnotation(Every.class);
            if (e == null) continue;
            if (e.seconds() == -1) { System.out.println("已关闭: " + m); continue; }  // 显式开关
            if (m.getParameterCount() != 0 || e.seconds() <= 0)
                throw new IllegalStateException("非法任务: " + m);
            m.setAccessible(true);
            byOwner.computeIfAbsent(owner, k -> new ArrayList<>()).add(
                pool.scheduleWithFixedDelay(() -> run(owner, m),
                    e.seconds(), e.seconds(), TimeUnit.SECONDS));
        }
    }
    synchronized void unregister(Object owner) {
        List<ScheduledFuture<?>> jobs = byOwner.remove(owner);
        if (jobs != null) jobs.forEach(f -> f.cancel(false));
    }
    private void run(Object owner, Method m) {
        try { m.invoke(owner); }
        catch (Exception ex) {                                            // 不让任务停掉
            System.err.println(m + " 失败: " + (ex instanceof InvocationTargetException t ? t.getCause() : ex));
        }
    }
}
```

和规格卡不一样的地方：

- 声明单位是方法，登记时机是每个对象建好之后，不是启动时一次扫完。
- 多了撤销：按宿主记账，宿主销毁时取消。规格卡的登记是一次性的。
- 任务之间没有级别和先后。
