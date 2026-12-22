# 启动失败就停掉已启动的（DefaultLifecycleProcessor）

[← 返回](README.md) · [规格卡](../../../shapes/S08-reversible-step-ladder.md) · 实例 `Z04-10`，部分（主归属是 X02，这里只讲启动失败的回退）

## 什么时候照它写

一批组件要按层次依次启动，任何一个起不来，就不能留下半套在跑。
业务例子：支付网关启动时依次开渠道连接、开对账消费者、开入口监听；监听开不起来，前两个要停掉。
别用：部分组件起不来也能降级运行时，不要整体回退，改成逐个记录状态。

## 框架固定的流程

只有容器刷新这条路有回退：启动抛错，就停掉所有在跑的，再把异常抛出去。

<!-- src: spring-context/src/main/java/org/springframework/context/support/DefaultLifecycleProcessor.java:293-304 -->
```java
	this.stoppedBeans = null;
	try {
		startBeans(StartMode.REFRESH);
	}
	catch (ApplicationContextException ex) {
		// Some bean failed to auto-start within context refresh:
		// stop already started beans on context refresh failure.
		stopBeans(StopMode.ALL);
		throw ex;
	}
	this.running = true;
}
```

启动按阶段号从小到大分组。

<!-- src: spring-context/src/main/java/org/springframework/context/support/DefaultLifecycleProcessor.java:358-369 -->
```java
lifecycleBeans.forEach((beanName, bean) -> {
	if (startMode == StartMode.ALL || isAutoStartupCandidate(beanName, bean)) {
		int startupPhase = getPhase(bean);
		phases.computeIfAbsent(
				startupPhase, phase -> new LifecycleGroup(phase, lifecycleBeans, startMode))
					.add(beanName, bean);
	}
});

if (!phases.isEmpty()) {
	phases.values().forEach(LifecycleGroup::start);
}
```

停止按阶段号从大到小，对象是全部 `Lifecycle` 组件，不只本次启动的那批。它不记「这次启动了谁」，靠 `isRunning()` 判断。

<!-- src: spring-context/src/main/java/org/springframework/context/support/DefaultLifecycleProcessor.java:430-443 -->
```java
private void stopBeans(StopMode stopMode) {
	Map<String, Lifecycle> lifecycleBeans = getLifecycleBeans();
	Map<Integer, LifecycleGroup> phases = new TreeMap<>(Comparator.reverseOrder());

	lifecycleBeans.forEach((beanName, bean) -> {
		int shutdownPhase = getPhase(bean);
		phases.computeIfAbsent(
				shutdownPhase, phase -> new LifecycleGroup(phase, lifecycleBeans, stopMode))
					.add(beanName, bean);
	});

	if (!phases.isEmpty()) {
		phases.values().forEach(LifecycleGroup::stop);
	}
```

## 实现者写什么

实现 `Lifecycle` 或 `SmartLifecycle`：`start`、`stop`、`isRunning`、阶段号。框架把任何启动异常包成带组件名的异常。

<!-- src: spring-context/src/main/java/org/springframework/context/support/DefaultLifecycleProcessor.java:408-418 -->
```java
try {
	if (startMode == StartMode.RESTART && bean instanceof SmartLifecycle smartLifecycle) {
		smartLifecycle.restart();
	}
	else {
		bean.start();
	}
}
catch (Throwable ex) {
	throw new ApplicationContextException("Failed to start bean '" + beanName + "'", ex);
}
```

## 写错了谁来拦

停的时候一个组件抛错只记 warn，其余照停。

<!-- src: spring-context/src/main/java/org/springframework/context/support/DefaultLifecycleProcessor.java:509-516 -->
```java
catch (Throwable ex) {
	if (logger.isWarnEnabled()) {
		logger.warn("Failed to stop bean '" + beanName + "'", ex);
	}
	if (bean instanceof SmartLifecycle) {
		latch.countDown();
	}
}
```

框架的坑：

- `start()` 和 `onRestart()` 失败不回退（`start()` 里 264-265 行的注释让调用方自己决定要不要 `stop()`）。
- 只实现 `Lifecycle`（不是 `SmartLifecycle`）的组件，刷新时不会自动启动，除非被要启动的组件依赖；不报错。
- 启动失败的那个组件如果 `isRunning()` 还是假，它的 `stop` 不会被调。半开的连接要它自己收。
- `isRunning()` 写错（启动了却返回假），回退时就漏停，没人发现。
- 异步停止的组件迟迟不回调时，等到阶段超时后记 info 日志继续（666-672 行）。
- 并发启动的阶段超时后，还没跑完的启动任务没有被取消；它可能在回退之后才起来（推断）。

## 照着写

规则：

1. 自己记一张「已启动」清单，回退只走清单，不靠组件自报状态。
2. 启动成功才入清单；`start` 内部失败自己清理干净。
3. 回退按启动的反序。
4. 回退中某个 `stop` 失败，记下并继续，原始启动异常照样抛出，停止异常挂在它下面。
5. 所有启动入口走同一个方法，不要有的回退有的不回退。

示意，已编译，未运行（Java）：

```text
interface Component { String name(); void start(); void stop(); }

final class Launcher {
    private final Deque<Component> started = new ArrayDeque<>();

    synchronized void startAll(List<Component> inOrder) {
        for (Component c : inOrder) {
            if (started.contains(c)) continue;        // 重复调用不重复启动
            try {
                c.start();
                started.push(c);
            }
            catch (RuntimeException | Error e) {
                var failure = new IllegalStateException("启动失败: " + c.name(), e);
                stopAll().forEach(failure::addSuppressed);
                throw failure;
            }
        }
    }

    synchronized List<Throwable> stopAll() {
        List<Throwable> errors = new ArrayList<>();
        while (!started.isEmpty()) {
            try { started.pop().stop(); }
            catch (Throwable e) { errors.add(e); }
        }
        return errors;
    }
}
```

和规格卡不一样的地方：

- 没有一张「做/撤销」成对的步骤表，撤销就是统一调各组件的 `stop`，由阶段号决定顺序。
- 撤销范围是所有在跑的组件，不限于本次启动的。
- 只覆盖刷新这一个入口。
