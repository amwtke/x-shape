# 处理方没就绪，先存着，就绪后补做（`earlyApplicationEvents`）

[← 返回](README.md) · [规格卡](../../../shapes/S19-settle-at-boundary.md) · 实例 [`Z04-16`](cases/Z04-16.md)，部分 · [直接看「照着写」](#照着写)

这条是「部分」：框架只做「先入列、后补发」。缓冲没有上限，兑现动作写死，默认一条抛错后面的就丢。「单条失败不影响别条」的做法对照 [`Z18-02`](cases/Z18-02.md)（也是部分）。

## 什么时候照它写

事件或任务已经来了，接收方还没建好，现在没人能处理。例子：服务启动时支付结果已经开始到达，发货处理器还在初始化，先存着，建好后按原次序补做。

什么时候别用：处理方一直在，只是要等事务提交，看 [事务提交后才发消息](S19-transactional-event-listener.md)。一条都不许丢时，内存缓冲不够，先落库或让消息源晚点确认。

## 框架固定的流程

启动一开始就建好缓冲集合。

<!-- src: spring-context/src/main/java/org/springframework/context/support/AbstractApplicationContext.java:689-691 -->
```java
// Allow for the collection of early ApplicationEvents,
// to be published once the multicaster is available...
this.earlyApplicationEvents = new LinkedHashSet<>();
```

发布时，集合在就只入列，不在才直接派发。

<!-- src: spring-context/src/main/java/org/springframework/context/support/AbstractApplicationContext.java:433-439 -->
```java
// Multicast right now if possible - or lazily once the multicaster is initialized
if (this.earlyApplicationEvents != null) {
	this.earlyApplicationEvents.add(applicationEvent);
}
else if (this.applicationEventMulticaster != null) {
	this.applicationEventMulticaster.multicastEvent(applicationEvent, eventType);
}
```

监听者登记完以后，撤掉缓冲，逐条补发。

<!-- src: spring-context/src/main/java/org/springframework/context/support/AbstractApplicationContext.java:917-924 -->
```java
// Publish early application events now that we finally have a multicaster...
Set<ApplicationEvent> earlyEventsToProcess = this.earlyApplicationEvents;
this.earlyApplicationEvents = null;
if (!CollectionUtils.isEmpty(earlyEventsToProcess)) {
	for (ApplicationEvent earlyEvent : earlyEventsToProcess) {
		getApplicationEventMulticaster().multicastEvent(earlyEvent);
	}
}
```

这几段的坑：

- **没有上限**。来多少存多少。
- **用的是 `LinkedHashSet`**：按加入次序遍历，但相等的事件只留一份。同一个事件对象发两次，只补发一次。
- **先置空、再补发**。补发期间新发布的事件直接派发，会插到还没补完的旧事件前面。
- **没有锁**，字段也不是 `volatile`。启动期多线程发布是否安全，框架没有保证（推断）。
- **补发循环没有 `try`**。监听者同步抛错且广播器没配 `ErrorHandler` 时，剩下的事件丢掉，字段已经置空，启动失败。
- **一直没就绪**：启动在这之前失败，缓冲里的事件不会派发，也不记日志。
- 缓冲只管本容器；父容器当场就收到（同一文件 441-448 行）。

同一个框架里，JMS 监听容器的做法不同：派发不出去的任务进暂停清单。

<!-- src: spring-jms/src/main/java/org/springframework/jms/listener/AbstractJmsListeningContainer.java:573-591 -->
```java
protected final boolean rescheduleTaskIfNecessary(Object task) {
	if (this.running) {
		try {
			doRescheduleTask(task);
		}
		catch (RuntimeException ex) {
			logRejectedTask(task, ex);
			this.pausedTasks.add(task);
		}
		return true;
	}
	else if (this.active) {
		this.pausedTasks.add(task);
		return true;
	}
	else {
		return false;
	}
}
```

补派时逐条 `try`，成功才移除，失败的留着下次再试。

<!-- src: spring-jms/src/main/java/org/springframework/jms/listener/AbstractJmsListeningContainer.java:597-620 -->
```java
protected void resumePausedTasks() {
	this.lifecycleLock.lock();
	try {
		if (!this.pausedTasks.isEmpty()) {
			for (Iterator<?> it = this.pausedTasks.iterator(); it.hasNext();) {
				Object task = it.next();
				try {
					doRescheduleTask(task);
					it.remove();
					if (logger.isDebugEnabled()) {
						logger.debug("Resumed paused task: " + task);
					}
				}
				catch (RuntimeException ex) {
					logRejectedTask(task, ex);
					// Keep the task in paused mode...
				}
			}
		}
	}
	finally {
		this.lifecycleLock.unlock();
	}
}
```

这张清单同样没有上限，`shutdown` 时直接清空（第 220 行）。

## 实现者写什么

早期事件这条没有可填的位置：发布者照常调 `publishEvent`，监听者照常登记成 Bean。启动期发布的事件要能晚一点被处理。

暂停清单这条，子类覆盖 `doRescheduleTask` 决定怎么派发，可覆盖 `logRejectedTask`。

## 写错了谁来拦

| 写错 | 结果 |
|---|---|
| 启动期发大量事件 | 全堆在内存里，没有告警 |
| 以为发布返回就处理完了 | 实际只是入列 |
| 监听者依赖严格次序 | 补发期间的新事件会插队，没有检查 |
| 补发时监听者抛错 | 没配 `ErrorHandler` 时启动失败，后面的事件丢失 |
| 不覆盖 `doRescheduleTask` 却调用重派 | 抛 `UnsupportedOperationException`，但在重派路径里会被 `catch`，任务进暂停清单并记告警，调用方拿到的还是 `true` |

## 照着写

### 规则

1. 缓冲有上限，启动时必须给。满了当场拒收并让来源知道。检查：`publish` 返回 `false`，来源据此不确认、稍后重投。
2. 补做没清空之前，新来的排到队尾。检查：只有队列空了才切到「直接处理」，判空和切换在同一把锁里。
3. 处理动作在锁外执行。检查：`synchronized` 块里不调处理器。
4. 补做时单条抛错，记进失败处置，接着做下一条。检查：循环里每条单独 `try`。
5. 就绪有期限。过期或启动失败，缓冲里的逐条交给失败处置，之后一律拒收。检查：有定时的放弃动作，它不静默清空队列。
6. 就绪只能发生一次，放弃之后不能再就绪。检查：第二次调用抛异常。
7. 处理器按业务单号幂等。检查：同一事件处理两次结果不变。
8. 丢不起的事件，缓冲之外要有持久副本：处理完才向来源确认。检查：来源在 `publish` 返回时没有确认。（不在骨架里）

### 骨架

示意，已编译，未运行（Java 21）。

<!-- skel -->
```java
import java.util.*;
import java.util.concurrent.*;
import java.util.function.Consumer;

record PaidEvent(String orderId) {
    PaidEvent { Objects.requireNonNull(orderId); }
}

interface DeadLetters { void save(PaidEvent event, String reason); }

final class StartupBuffer {
    private enum State { BUFFERING, DRAINING, LIVE, ABANDONED }
    private final Deque<PaidEvent> queue = new ArrayDeque<>();
    private final int capacity;
    private final DeadLetters dead;
    private State state = State.BUFFERING;
    private Consumer<PaidEvent> handler;

    StartupBuffer(int capacity, DeadLetters dead) {
        // 规则 1
        if (capacity <= 0) throw new IllegalStateException("缓冲上限必须大于 0");
        this.capacity = capacity;
        this.dead = Objects.requireNonNull(dead);
    }

    /** false 表示没收下，来源要稍后重投。LIVE 时处理器抛错直接给来源。 */
    boolean publish(PaidEvent event) {
        Objects.requireNonNull(event);
        synchronized (this) {
            if (state == State.ABANDONED) return false;
            if (state != State.LIVE) {                        // 规则 2：补做中也排队
                if (queue.size() >= capacity) return false;   // 规则 1
                queue.addLast(event);
                return true;
            }
        }
        handler.accept(event);                                // 规则 3
        return true;
    }

    void ready(Consumer<PaidEvent> target) {
        Objects.requireNonNull(target);
        synchronized (this) {
            // 规则 6
            if (state != State.BUFFERING) throw new IllegalStateException("不能就绪: " + state);
            state = State.DRAINING;
            handler = target;
        }
        while (true) {
            PaidEvent next;
            synchronized (this) {
                next = queue.pollFirst();
                if (next == null) {                           // 规则 2：判空和切换同一把锁
                    state = State.LIVE;
                    return;
                }
            }
            try {
                target.accept(next);                          // 规则 3
            } catch (RuntimeException ex) {
                discard(next, "补做失败: " + ex);              // 规则 4
            } catch (Error err) {                             // 规则 5：补做中断，剩下的也要交出去
                discard(next, "补做失败: " + err);
                giveUp(State.DRAINING, "补做中断: " + err);
                throw err;
            }
        }
    }

    /** 启动失败或超过期限时调。已经开始补做则什么也不做。 */
    void abandon(String reason) {
        giveUp(State.BUFFERING, reason);
    }

    private void giveUp(State from, String reason) {
        List<PaidEvent> left;
        synchronized (this) {
            if (state != from) return;
            state = State.ABANDONED;                          // 规则 6
            left = new ArrayList<>(queue);
            queue.clear();
        }
        left.forEach(e -> discard(e, reason));                // 规则 5
    }

    private void discard(PaidEvent event, String reason) {
        try {
            dead.save(event, reason);
        } catch (RuntimeException ex) {
            System.getLogger("startup").log(System.Logger.Level.ERROR, "失败处置也失败 " + event, ex);
        }
    }
}

interface Shipments { boolean createIfAbsent(String orderId); }

final class Application {                                     // 装配与调用方
    private final StartupBuffer buffer;
    Application(DeadLetters dead) { this.buffer = new StartupBuffer(10_000, dead); }

    void start(ScheduledExecutorService timer, Callable<Shipments> init) throws Exception {
        // 规则 5
        ScheduledFuture<?> deadline = timer.schedule(() -> buffer.abandon("就绪超时"), 60, TimeUnit.SECONDS);
        try {
            Shipments shipments = init.call();
            // 规则 7：按单号建发货单，重复调用无副作用
            buffer.ready(e -> shipments.createIfAbsent(e.orderId()));
        } catch (Exception | Error ex) {
            buffer.abandon("启动失败: " + ex);
            throw ex;
        } finally {
            deadline.cancel(false);
        }
    }

    boolean onPaymentMessage(String orderId) {                // false 别确认；true 只表示收下，见规则 8
        return buffer.publish(new PaidEvent(orderId));
    }
}
```

### 边界情况

- 空单号或空事件：构造时抛空指针。
- 重复事件：不去重，靠处理器幂等。
- 补做中处理器自己又发事件：排到队尾，不递归；队列满了会拿到 `false`，处理器要检查。
- 来得比处理快：队列顶到上限，新来的被拒；持续如此时补做迟迟结束不了。骨架没有处理，业务里给来源限速。
- 切到 `LIVE` 之后：在各调用线程上直接处理，并发事件之间不保序。要按订单保序另用 [同一对象按顺序做](S21-ordered-delivery.md)。
- 期限到了但补做已开始：`abandon` 不打断。处理器卡住时缓冲会一直满，骨架没有处理，业务里给处理器设超时。
- 超时放弃后启动又成功：`ready` 抛异常，启动按失败处理。
- 补做中处理器抛 `Error`：当前这条和缓冲里剩下的交给失败处置，之后拒收，`Error` 原样抛出。
- 被拒后重投的事件会排到后来者之后。要保序见上面那一页。
- 超时放弃正在定时线程上写失败处置时，启动线程已经失败退出进程：没写完的会丢。骨架没有处理，业务里退出前等定时线程做完。
- 失败处置本身抛错：只记日志，这条就没了。
- 进程崩溃：内存里的全丢。丢不起见规则 8。注意 `publish` 返回 `true` 只表示收下了，缓冲期间确认消息，崩溃就丢。

### 和规格卡不一样的地方

- 规格卡的边界是请求结束、事务提交这类反复出现的点；这里的边界是「就绪」，一生只有一次。写法照本页。
- 规格卡要求处理函数失败不丢记录。听规格卡：本页交给失败处置，`DeadLetters` 要落到持久存储。
- 框架先撤缓冲再补发，不设上限。业务代码不要学，听规格卡（欠账要有上限）和本页规则 1、2。
