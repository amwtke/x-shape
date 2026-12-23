# 启动失败就停掉已启动的（DefaultLifecycleProcessor）

[← 返回](README.md) · [规格卡](../../../shapes/S08-reversible-step-ladder.md) · 实例 [`Z04-10`](../x2/cases/Z04-10.md)，部分（卡片记的贴合是按主归属 X02 说的；这里只讲启动失败的回退，没有成对的撤销表） · [直接看「照着写」](#照着写)

## 什么时候照它写

一批组件要按层次依次启动，任何一个起不来，就不能留下半套在跑。
业务例子：支付网关启动时依次开渠道连接、开对账消费者、开入口监听；监听开不起来，前两个要停掉。
别用：部分组件起不来也能降级运行时，不要整体回退，改成逐个记录状态。

## 框架固定的流程

只有容器刷新这条路有回退：组件启动抛错（框架包成 `ApplicationContextException`），就停掉所有在跑的，再把异常抛出去。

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

### 规则

1. 自己记一张「已完成」清单，回退只走清单，不靠组件自报状态。检查：`isRunning` 写错也不漏停。
2. 做成功才入清单；一步内部做到一半失败，自己清理干净。检查：失败那一步的撤销不会被引擎调用。
3. 回退按完成的反序。检查：第三步失败，撤销顺序是二、一。
4. 某个撤销失败，记下并继续，原始异常照样抛出，撤销异常挂在它下面。检查：撤销抛错时其余照撤。
5. 所有启动入口走同一个方法。检查：`stop` 只出现在撤销动作里。
6. 每一步必须给撤销动作，或写明「不需要撤销」的理由。检查：传 null 装配就报错。
7. 收不回的动作（对外宣布可用、发通知）放在全部可撤销步骤之后，它失败只记录、不回退。检查：它不在步骤表里。
8. 连 `Error` 也要回退。检查：某步抛 `Error`，已开的照样关。

### 骨架

示意，已编译，未运行（Java 21）。

<!-- skel -->
```java
import java.util.*;

enum StepId { CHANNEL, RECONCILE_CONSUMER, ENTRY_LISTENER }

/** 规则 6：撤销动作和「不需要撤销的理由」二选一。 */
record Undo(Runnable action, String notNeededBecause) {
    Undo {
        if ((action == null) == (notNeededBecause == null)) {
            throw new IllegalArgumentException("撤销动作和理由必须有且只有一个");
        }
    }
    static Undo by(Runnable action) { return new Undo(Objects.requireNonNull(action), null); }
    static Undo notNeeded(String reason) { return new Undo(null, Objects.requireNonNull(reason)); }
}

// 规则 2：action 抛错时自己先收掉半成品
record Step(StepId id, Runnable action, Undo undo) {
    Step {
        Objects.requireNonNull(id);
        Objects.requireNonNull(action);
        Objects.requireNonNull(undo);
    }
}

final class Ladder {
    private static final System.Logger LOG = System.getLogger("ladder");
    private final List<Step> steps;
    private final List<Runnable> irreversibleTail;
    // 规则 1：已完成清单在引擎手里
    private final Deque<Step> done = new ArrayDeque<>();

    Ladder(List<Step> steps, List<Runnable> irreversibleTail) {
        this.steps = List.copyOf(steps);
        this.irreversibleTail = List.copyOf(irreversibleTail);
        if (this.steps.stream().map(Step::id).distinct().count() != this.steps.size()) {
            throw new IllegalStateException("步骤重复");
        }
    }

    // 规则 5：唯一的启动入口
    synchronized void start() {
        if (!done.isEmpty()) return;
        for (Step step : steps) {
            try {
                step.action().run();
                done.push(step);
            }
            catch (RuntimeException | Error e) {   // 规则 8
                var failure = new IllegalStateException("启动失败: " + step.id(), e);
                rollback().forEach(failure::addSuppressed);
                throw failure;
            }
        }
        // 规则 7：收不回的放最后，失败只记录
        for (Runnable announce : irreversibleTail) {
            try {
                announce.run();
            }
            catch (RuntimeException | Error e) {
                LOG.log(System.Logger.Level.ERROR, "启动后的通知失败", e);
            }
        }
    }

    synchronized void stop() {
        List<Throwable> errors = rollback();
        errors.forEach(e -> LOG.log(System.Logger.Level.ERROR, "停止失败", e));
    }

    private List<Throwable> rollback() {
        List<Throwable> errors = new ArrayList<>();
        // 规则 3：栈顶先出，即反序
        while (!done.isEmpty()) {
            Undo undo = done.pop().undo();
            if (undo.action() == null) continue;
            // 规则 4：一个撤销失败不挡其余
            try {
                undo.action().run();
            }
            catch (RuntimeException | Error e) {
                errors.add(e);
            }
        }
        return errors;
    }
}

interface Resource {
    void open();
    void close();
}

final class PaymentGatewayApp {
    private final Ladder ladder;

    PaymentGatewayApp(Resource channel, Resource consumer, Resource listener, Runnable announceReady) {
        this.ladder = new Ladder(List.of(
                new Step(StepId.CHANNEL, channel::open, Undo.by(channel::close)),
                new Step(StepId.RECONCILE_CONSUMER, consumer::open, Undo.by(consumer::close)),
                new Step(StepId.ENTRY_LISTENER, listener::open, Undo.by(listener::close))),
                List.of(announceReady));
    }

    void boot() {
        ladder.start();
        Runtime.getRuntime().addShutdownHook(new Thread(ladder::stop));
    }
}
```

### 边界情况

- 空输入或 null：步骤、动作、撤销为 null 在装配时报错；空步骤表只跑末尾动作。
- 重复或重入：已启动时再调 `start` 直接返回。`boot` 只应调一次，第二次注册同一类关闭钩子没有意义。
- 并发：`start`、`stop` 都是 `synchronized`。
- 失败或超时后结果不明：骨架没有单步超时。某步超时但可能已经生效时，业务里要在那一步内部查清或强制关掉，再抛错。
- 数量或时间上限：步骤数固定。撤销卡住会卡住整个回退，撤销实现里要带超时。
- 长时间运行：已完成清单只在内存里，进程被杀就丢了；会留下外部状态的步骤要在下次启动时能识别并清掉。

### 和规格卡不一样的地方

- 框架没有「做/撤销」成对的步骤表，撤销是统一调各组件的 `stop`，顺序由阶段号决定。业务代码听规格卡：成对写进一张表（骨架就是这样）。
- 框架撤销的是所有在跑的组件，不限于本次启动的。业务代码听规格卡：只撤自己做成的。
- 规格卡要求撤销函数不抛错、由类型签名保证，`Runnable` 挡不住非受检异常。这里照本页：引擎接住、记下、继续。
