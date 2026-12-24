# 进程退出时把收尾做完（SpringApplicationShutdownHook）

[← 返回](README.md) · [规格卡](../../../shapes/S09-scoped-resource.md) · 实例 [`Z01-09`](cases/Z01-09.md)，部分

## 什么时候照它写

进程里好几处各自登记“退出前要做的事”，要有先后、只做一次、一件失败不连累别的。
业务例子：订单服务停机时先让端口、消息消费者、定时任务都停收，等手上的做完，关连接池，最后刷日志。
别用：资源只在一个方法里用，写 try-with-resources。组件之间有依赖网时看[按依赖倒序销毁](../../spring/x5/S09-destroy-in-dependency-order.md)。

## 框架固定的流程

一个钩子跑三批：活着的应用上下文（按登记顺序关）、已开始关的上下文（等它关完）、登记的动作（按登记反序）。开跑时立“进行中”标志并复制清单。

<!-- src: core/spring-boot/src/main/java/org/springframework/boot/SpringApplicationShutdownHook.java:94-108 -->
```java
public void run() {
	Set<ConfigurableApplicationContext> contexts;
	Set<ConfigurableApplicationContext> closedContexts;
	List<Handler> handlers;
	synchronized (SpringApplicationShutdownHook.class) {
		this.inProgress = true;
		contexts = new LinkedHashSet<>(this.contexts);
		closedContexts = new LinkedHashSet<>(this.closedContexts);
		handlers = new ArrayList<>(this.handlers.getActions());
		Collections.reverse(handlers);
	}
	contexts.forEach(this::closeAndWait);
	closedContexts.forEach(this::closeAndWait);
	handlers.forEach(Handler::run);
}
```

每个上下文先调 `close`，返回后轮询等它不活跃，最多 10 分钟。这 10 分钟不管 `close` 本身，`close` 卡住就一直卡着；整个钩子也没有总期限。

<!-- src: core/spring-boot/src/main/java/org/springframework/boot/SpringApplicationShutdownHook.java:132-154 -->
```java
private void closeAndWait(ConfigurableApplicationContext context) {
	if (!context.isActive()) {
		return;
	}
	context.close();
	try {
		int waited = 0;
		while (context.isActive()) {
			if (waited > TIMEOUT) {
				throw new TimeoutException();
			}
			Thread.sleep(SLEEP);
			waited += SLEEP;
		}
	}
	catch (InterruptedException ex) {
		Thread.currentThread().interrupt();
		logger.warn("Interrupted waiting for application context " + context + " to become inactive");
	}
	catch (TimeoutException ex) {
		logger.warn("Timed out waiting for application context " + context + " to become inactive", ex);
	}
}
```

## 实现者写什么

`SpringApplication.getShutdownHandlers().add(动作)`。进行中再登记或移除会抛错。

<!-- src: core/spring-boot/src/main/java/org/springframework/boot/SpringApplicationShutdownHook.java:167-184 -->
```java
@Override
public void add(Runnable action) {
	Assert.notNull(action, "'action' must not be null");
	addRuntimeShutdownHookIfNecessary();
	synchronized (SpringApplicationShutdownHook.class) {
		assertNotInProgress();
		this.actions.add(new Handler(action));
	}
}

@Override
public void remove(Runnable action) {
	Assert.notNull(action, "'action' must not be null");
	synchronized (SpringApplicationShutdownHook.class) {
		assertNotInProgress();
		this.actions.remove(new Handler(action));
	}
}
```

去重按**对象本身**是不是同一个，不看内容：`equals` 和 `hashCode` 只认 `Runnable` 的引用（`SpringApplicationShutdownHook.java:206-220`）。

## 写错了谁来拦

- 动作里没有 `try`：上面 `run` 的 `forEach` 里一个抛错，后面的动作都不执行。所以交给框架的动作自己要接住异常。
- `add(pool::close)` 每写一次是一个新对象：登记两次会跑两次，`remove(pool::close)` 什么都删不掉。要把 `Runnable` 存起来再用同一个引用。
- 只有启动时开着 `registerShutdownHook` 才会挂钩子。全部关掉时，登记的动作在进程退出时不会跑，也没有提示。

<!-- src: core/spring-boot/src/main/java/org/springframework/boot/SpringApplication.java:295-297 -->
```java
if (this.properties.isRegisterShutdownHook()) {
	SpringApplication.shutdownHook.enableShutdownHookAddition();
}
```

**钩子里打的日志可能整行丢掉。** `System.getLogger` 缺省走 `java.util.logging`，它也挂了自己的退出钩子，钩子之间并发执行，它先把输出摘掉。JDK 21 实测：钩子里睡 0.3 秒后打 `WARNING`，这一行没有输出，同一处的 `System.err` 照常输出。两种办法：收尾记录直接写标准错误并刷新（本页骨架）；或者让日志系统不自己关，在收尾最后一步（`LOGGING` 阶段）关它。后一种在 JUL 上要换一个 `reset()` 为空的 `LogManager`（启动参数 `java.util.logging.manager`），实测那一行能出来；别的日志库找它“关掉自带退出钩子”的开关。

## 照着写

### 规则

1. 全进程只建一个登记簿（装配处建一次往下传），它只挂一次钩子。检查：登记十个动作，钩子只有一个。
2. 按名字去重，重名报错；要撤用名字撤。检查：同名第二次登记抛错。
3. 动作分阶段，先停收、再排空、再释放、最后日志；端口、消费者、定时任务都在停收阶段；同阶段按登记反序。检查：打乱阶段登记，执行顺序不变。
4. 开始退出后登记和撤销都抛错；收尾只跑一次，后来者等同一份结果。检查：并发调两次，每个动作一次。
5. 停收或排空有失败、超时、跳过的，释放阶段整段跳过；释放动作超时，后面的释放也跳过；都记进结果。单纯抛错的释放动作不连累别的。排不空的动作抛 `StillBusy` 报每类剩几个。检查：卡住一个请求，连接池没被关。
6. 只有一个总期限，从收到退出信号起算；停收和排空不占收尾余量；超时中断、记下、往下走。检查：放一个睡死的动作，收尾在总期限内结束。
7. 收尾记录写标准错误并刷新，不用会在退出时自己关掉的日志系统；没装钩子时启动就说清。检查：钩子里的失败记录在进程输出里看得到。
8. 动作里不许调 `System.exit`，会和钩子互相等。检查：动作代码里搜不到。（不在骨架里）

### 骨架

示意，已编译；能做完、卡住到期、连着叫停、停到一半被中断、发两次 `SIGTERM` 都另写测试跑过（Java 21）。

<!-- skel -->
```java
import java.time.Duration;
import java.util.*;
import java.util.concurrent.*;
import java.util.concurrent.atomic.*;

enum Phase { STOP_INTAKE, DRAIN, RELEASE, LOGGING }
/** left 是这个动作还能用多久。 */
interface Closer { void close(Duration left) throws Exception; }
/** 排空动作到点还有没做完的就抛它，带上每类还剩几个。 */
final class StillBusy extends Exception {
    StillBusy(Map<String, Integer> left) { super("还剩 " + left); }
}
record Outcome(List<String> done, List<String> failed, List<String> timedOut, List<String> skipped) { }

final class ShutdownRegistry {
    private record Action(Phase phase, Closer closer) { }

    private final LinkedHashMap<String, Action> actions = new LinkedHashMap<>();
    private final AtomicBoolean hookAdded = new AtomicBoolean();
    private final CompletableFuture<Outcome> result = new CompletableFuture<>();
    private final ThreadLocal<Boolean> inAction = ThreadLocal.withInitial(() -> false);
    private final long totalNanos;
    private final long eachNanos;
    private final long reserveNanos;
    private final boolean installHook;
    private boolean closing;
    private volatile long deadline;

    ShutdownRegistry(long totalMillis, long eachMillis, long reserveMillis, boolean installHook) {
        if (reserveMillis < 0 || totalMillis <= reserveMillis || eachMillis <= 0)
            throw new IllegalArgumentException("要求 0 <= 收尾余量 < 总期限");
        reserveNanos = TimeUnit.MILLISECONDS.toNanos(reserveMillis);
        totalNanos = TimeUnit.MILLISECONDS.toNanos(totalMillis);
        eachNanos = TimeUnit.MILLISECONDS.toNanos(eachMillis);
        this.installHook = installHook;
        // 规则 7：没装要说
        if (!installHook) log("未装退出钩子，登记的动作不会自动执行");
    }

    synchronized void register(String name, Phase phase, Closer closer) {
        Objects.requireNonNull(name); Objects.requireNonNull(phase); Objects.requireNonNull(closer);
        // 规则 4：开始退出后不收
        if (closing) throw new IllegalStateException("正在退出，不能登记 " + name);
        // 规则 2：查和放一步
        if (actions.putIfAbsent(name, new Action(phase, closer)) != null) throw new IllegalStateException("动作重名: " + name);
        // 规则 1：只挂一次
        if (installHook && hookAdded.compareAndSet(false, true)) {
            Runtime.getRuntime().addShutdownHook(new Thread(this::shutdown, "app-shutdown"));
        }
    }

    synchronized void unregister(String name) {
        if (closing) throw new IllegalStateException("正在退出，不能撤销 " + name);
        if (actions.remove(name) == null) throw new IllegalStateException("没有这个动作: " + name);
    }

    // 规则 7：写标准错误并刷新。System.Logger 缺省走 JUL，退出时它自己的钩子会并发摘掉输出
    private static void log(String line) { System.err.println("[收尾] " + line); System.err.flush(); }

    Outcome shutdown() {
        // 动作里回调进来会自己等自己
        if (inAction.get()) throw new IllegalStateException("收尾动作里不能再调 shutdown");
        List<Map.Entry<String, Action>> todo = null;
        synchronized (this) {
            // 规则 4：只有第一个进来的执行
            if (!closing) {
                closing = true;
                // 规则 6：总期限从这一刻（收到信号）起算
                deadline = System.nanoTime() + totalNanos;
                todo = new ArrayList<>(actions.entrySet());
            }
        }
        if (todo == null) return await();
        // 规则 3：先反序，再按阶段稳定排序
        Collections.reverse(todo);
        todo.sort(Comparator.comparing(e -> e.getValue().phase()));
        Outcome o = new Outcome(new ArrayList<>(), new ArrayList<>(), new ArrayList<>(), new ArrayList<>());
        boolean interrupted = false;
        boolean inUse = false;   // 前面有没停住、没排空的：共用资源可能还有人用
        for (Map.Entry<String, Action> e : todo) {
            String name = e.getKey();
            Phase phase = e.getValue().phase();
            // 规则 5：依赖前一段的释放动作跳过并报出来
            if (phase == Phase.RELEASE && inUse) { o.skipped().add(name); continue; }
            // 规则 6：停入口和排空不许占掉余量；排空不受单项上限限制
            long end = phase.compareTo(Phase.DRAIN) <= 0 ? deadline - reserveNanos : deadline;
            long left = end - System.nanoTime();
            if (phase != Phase.DRAIN) left = Math.min(eachNanos, left);
            if (interrupted || left <= 0) { o.skipped().add(name); inUse |= phase != Phase.LOGGING; continue; }
            // 动作拿到的时间比外面等的略短，让它来得及自己报还剩几个
            Duration budget = Duration.ofNanos(left - Math.min(left / 10, 100_000_000L));
            FutureTask<Void> task = new FutureTask<>(() -> {
                inAction.set(true);
                e.getValue().closer().close(budget);
                return null;
            });
            Thread.ofPlatform().daemon().name("close-" + name).start(task);
            try {
                task.get(left, TimeUnit.NANOSECONDS);
                o.done().add(name);
            } catch (ExecutionException ex) {
                // 规则 5：记下，同一段的继续跑
                o.failed().add(name);
                inUse |= phase.compareTo(Phase.DRAIN) <= 0;
                log("失败: " + name + " " + ex.getCause());
            } catch (TimeoutException | InterruptedException ex) {
                task.cancel(true);
                interrupted |= ex instanceof InterruptedException;
                o.timedOut().add(name);
                inUse |= phase != Phase.LOGGING;
            }
        }
        log("结束 " + o);
        result.complete(o);
        if (interrupted) Thread.currentThread().interrupt();
        return o;
    }

    private Outcome await() {
        try {
            // 后来者等到同一个到期时刻，再多给 200 毫秒让执行者交结果（否则执行者用满时必然误报）
            return result.get(deadline - System.nanoTime() + 200_000_000L, TimeUnit.NANOSECONDS);
        } catch (InterruptedException e) {
            Thread.currentThread().interrupt();
            throw new IllegalStateException("等收尾时被中断", e);
        } catch (ExecutionException | TimeoutException e) {
            throw new IllegalStateException("收尾没有按期结束", e);
        }
    }
}

// 装配和调用方：订单服务。gate.drain(left) 等所有入口的在途做完，返回每类还剩几个
interface Intakes { void stopAll() throws Exception; Map<String, Integer> drain(Duration left) throws Exception; }

final class OrderServiceMain {
    static ShutdownRegistry wire(Intakes intakes, AutoCloseable database, AutoCloseable cache) {
        ShutdownRegistry shutdown = new ShutdownRegistry(25_000, 10_000, 3_000, true);
        // 规则 3：端口、消费者、定时任务一起停；排空只登记一个动作，合并报剩余
        shutdown.register("停收", Phase.STOP_INTAKE, left -> intakes.stopAll());
        shutdown.register("排空", Phase.DRAIN, left -> {
            Map<String, Integer> busy = intakes.drain(left);
            if (!busy.isEmpty()) throw new StillBusy(busy);
        });
        // 同一段按登记反序：后启动的缓存先关
        shutdown.register("数据库", Phase.RELEASE, left -> database.close());
        shutdown.register("缓存", Phase.RELEASE, left -> cache.close());
        return shutdown;
    }
}
```

### 边界情况

- 空输入或 null：登记时抛错；没有动作时 `shutdown` 返回空结果。
- 重复或重入：重名抛错，但同一个动作换个名字再登记会跑两次；第二次 `shutdown` 等第一次的结果，最多等到同一个到期时刻（多给 200 毫秒交结果）；动作里再调会抛错。
- 并发：登记、撤销、开始退出用同一把锁。
- 失败或结果不明：超时的动作可能还在跑。停收、排空没成时共用资源不关，钩子返回后进程结束，由系统回收；在途请求结果不明，业务接口要能重查、可重做。
- 中断：收尾线程被中断时，当前动作记为超时，剩下的全部跳过。
- 上限：总期限要小于部署平台的强杀时限（比如 30 秒强杀配这里的 25 秒，骨架没查）；撤就绪后等负载均衡摘掉的几秒写在停收动作里，算在总期限内。单项上限不管排空动作。
- 从退出钩子调 `shutdown` 就在当前线程做到底，不需要回调；框架分阶段停机才要回调，见 [发布时老请求别断](../x10/S15-graceful-shutdown.md) 的 `stop(callback)`。
- 长时间运行：进程被强杀时钩子不跑，外部占用靠对方超时回收。

### 和规格卡不一样的地方

- 规格卡是纯反序；这里多一层阶段。这里照本页：进程级动作来自互不认识的模块，登记先后靠不住。
- 框架里一个动作抛错后面的不执行，也没有总期限。听本页规则 5、6。
- 规格卡是不管怎样都释放。这里停收、排空没成就不释放，照本页：进程马上结束，系统会回收，硬关反而打断在做的事。
- 没有所有权转移：登记进来的动作一直归登记簿。
