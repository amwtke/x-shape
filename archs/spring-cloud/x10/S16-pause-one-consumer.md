# 运行中暂停一个消费者，别的照常（Binding）

[← 返回](README.md) · [规格卡](../../../shapes/S16-gate-and-drain.md) · 实例 [`Z23-13`](cases/Z23-13.md)，部分 · [直接看「照着写」](#照着写)

## 什么时候照它写

进程里有几条消费者，要在运行中单独暂停、恢复某一条。
业务例子：积分系统故障，暂停「发积分」的消费者，下单和发货的消费者照常；修好后恢复。
别用：进程要退出，看 [消费者怎么停](../../own/x10/S16-consumer-shutdown.md)。

## 框架固定的流程

控制入口按绑定名找，找到几个就逐个改状态；**一个都找不到时什么也不做，也不报错**。

<!-- src: spring-cloud-stream/core/spring-cloud-stream/src/main/java/org/springframework/cloud/stream/binding/BindingsLifecycleController.java:268-280 -->
```java
public void changeState(String bindingName, State state) {
	var bindingList = BindingsLifecycleController.this.locateBinding(bindingName);
	if (!bindingList.isEmpty()) {
		switch (state) {
			case STARTED -> bindingList.forEach(Binding::start);
			case STOPPED -> bindingList.forEach(Binding::stop);
			case PAUSED -> bindingList.forEach(Binding::pause);
			case RESUMED -> bindingList.forEach(Binding::resume);
			default -> {
			}
		}
	}
}
```

暂停和恢复只对实现了 `Pausable` 的端点生效，其余只记一条警告。

<!-- src: spring-cloud-stream/core/spring-cloud-stream/src/main/java/org/springframework/cloud/stream/binder/DefaultBinding.java:162-186 -->
```java
@Override
public synchronized void pause() {
	if (this.lifecycle instanceof Pausable pausableLifecycle) {
		pausableLifecycle.pause();
		this.paused = true;
	}
	else {
		this.logger
				.warn("Attempted to pause a component that does not support Pausable "
						+ this.lifecycle);
	}
}

@Override
public synchronized void resume() {
	if (this.lifecycle instanceof Pausable pausableLifecycle) {
		pausableLifecycle.resume();
		this.paused = false;
	}
	else {
		this.logger.warn(
				"Attempted to resume a component that does not support Pausable "
						+ this.lifecycle);
	}
}
```

停和启在同一把锁里，转给底下端点。没有固定组名的消费绑定停了就起不来，只记警告。

<!-- src: spring-cloud-stream/core/spring-cloud-stream/src/main/java/org/springframework/cloud/stream/binder/DefaultBinding.java:133-160 -->
```java
@Override
public synchronized void start() {
	if (this.companion != null) {
		this.companion.start();
	}
	if (!this.isRunning()) {
		if (this.lifecycle != null && this.restartable) {
			this.lifecycle.start();
		}
		else {
			this.logger.warn("Can not re-bind an anonymous binding");
		}
	}
}

@Override
public synchronized void stop() {
	if (this.companion != null) {
		this.companion.stop();
	}
	if (this.isRunning()) {
		this.lifecycle.stop();
	}
	// See https://github.com/spring-cloud/spring-cloud-stream/issues/3083 for more details
	if (target instanceof DirectWithAttributesChannel attributeChannel) {
		attributeChannel.destroy();
	}
}
```

框架的坑：

- 这一层不数在途消息。`pause` 返回时，手上那条可能还在处理；要不要等完由底下的监听容器决定。
- 调用方不一定拿得到失败：名字错、端点不支持暂停、匿名绑定起不来，都是正常返回。改完要自己查状态。
- 暂停状态在进程内存里（按代码推断），重启后不保留；多实例要逐个操作。

## 实现者写什么

配绑定名和组名；需要运行中控制时经 `BindingsLifecycleController` 或对应的管理端点调用。

## 写错了谁来拦

没有人拦，只有日志里的警告。

## 照着写

### 规则

1. 名字找不到要报错。检查：暂停一个拼错的名字抛异常。
2. 做不到暂停的要报错，不许记成「已暂停」。检查：不支持暂停时抛异常，期望状态不落盘。
3. 「取一条、处理、确认」整段算在途；暂停返回「干净」表示在途为零。检查：处理中暂停，调用返回前那条已确认。
4. 等在途带时限；超时仍保持暂停，并如实报告还有几个。检查：返回值区分干净和超时。
5. 同一消费者的状态改动串行且幂等。检查：连续暂停两次结果一样。
6. 处理失败要退回消息，不能算做完就丢。检查：处理抛错时调 `nack`。
7. 期望状态存在进程外，启动时读回来再决定开不开。检查：暂停后重启，仍是暂停。
8. 多实例部署时控制指令要到达每个实例，并能查到每个实例的实际状态。检查：有按实例列状态的入口。（不在骨架里）

### 骨架

示意，已编译，未运行（Java 21）。

<!-- skel -->
```java
import java.time.Duration;
import java.util.*;

record Msg(String id, String orderId) { }

interface Feed {
    Msg poll(Duration wait) throws InterruptedException;   // 没有消息返回 null
    void ack(Msg m);
    void nack(Msg m);
    default boolean pausable() { return true; }            // 停止取以后消息留不在队列里的，返回 false
}

interface Desired {                                        // 进程外的期望状态
    boolean paused(String name);
    void save(String name, boolean paused);
}

interface Handler { void handle(Msg m) throws Exception; }

final class Consumer implements Runnable {
    private final Feed feed;
    private final Handler handler;
    private boolean paused;
    private int inFlight;

    Consumer(Feed feed, Handler handler, boolean startPaused) {
        this.feed = feed; this.handler = handler; this.paused = startPaused;
    }

    @Override public void run() {
        try {
            while (!Thread.currentThread().isInterrupted()) {
                enter();
                Msg m = null;
                try {
                    // 规则 3：取、处理、确认都在途
                    m = feed.poll(Duration.ofMillis(500));
                    if (m == null) continue;
                    handler.handle(m);
                    feed.ack(m);
                } catch (InterruptedException e) {
                    throw e;
                } catch (Exception e) {
                    System.err.println("处理失败: " + e);
                    if (m != null) giveBack(m);            // 规则 6：退回重发
                    else Thread.sleep(1000);               // 取消息本身出错，歇一下再试
                } finally {
                    exit();
                }
            }
        } catch (InterruptedException e) {
            Thread.currentThread().interrupt();
        }
    }

    private void giveBack(Msg m) {                         // 退回也可能抛错；没确认的会重发
        try { feed.nack(m); } catch (RuntimeException x) { System.err.println("退回失败: " + x); }
    }

    private synchronized void enter() throws InterruptedException {
        while (paused) wait();                             // 判闸和计数在同一把锁里
        inFlight++;
    }

    private synchronized void exit() { inFlight--; notifyAll(); }

    boolean pausable() { return feed.pausable(); }
    /** 返回还在处理的条数，0 表示干净。 */
    synchronized int pause(Duration limit) throws InterruptedException {
        paused = true;                                     // 规则 5：重复暂停无副作用
        long end = System.nanoTime() + limit.toNanos();
        while (inFlight > 0) {
            long left = end - System.nanoTime();
            if (left <= 0) break;                          // 规则 4：超时仍保持暂停
            wait(left / 1_000_000 + 1);
        }
        return inFlight;
    }
    synchronized void resume() { paused = false; notifyAll(); }
}
final class Consumers {
    private final Map<String, Consumer> byName = new HashMap<>();
    private final Desired desired;
    Consumers(Map<String, Feed> feeds, Map<String, Handler> handlers, Desired desired) {
        if (!feeds.keySet().equals(handlers.keySet())) throw new IllegalStateException("队列和处理器对不上");
        this.desired = desired;
        // 规则 7：启动时按存下来的状态决定开不开
        feeds.forEach((n, f) -> byName.put(n, new Consumer(f, handlers.get(n), desired.paused(n))));
    }
    void start() { byName.forEach((n, c) -> Thread.ofPlatform().name("consume-" + n).start(c)); }
    private Consumer find(String name) {
        Consumer c = byName.get(name);
        // 规则 1：找不到就报错
        if (c == null) throw new IllegalArgumentException("没有这个消费者: " + name);
        return c;
    }
    synchronized int pause(String name) throws InterruptedException {
        Consumer c = find(name);
        // 规则 2：做不到暂停就抛错，不记状态
        if (!c.pausable()) throw new UnsupportedOperationException("不支持暂停: " + name);
        desired.save(name, true);
        return c.pause(Duration.ofSeconds(30));
    }
    synchronized void resume(String name) {
        Consumer c = find(name);
        desired.save(name, false);
        c.resume();
    }
}
final class PointsOps {
    static Consumers boot(Map<String, Feed> feeds, Map<String, Handler> handlers, Desired desired) {
        var consumers = new Consumers(feeds, handlers, desired);
        consumers.start();
        return consumers;
    }
    static void onPointsSystemDown(Consumers consumers) throws InterruptedException {
        int busy = consumers.pause("grant-points");
        if (busy > 0) System.err.println("已暂停，仍有 " + busy + " 条在处理");
    }
}
```

### 边界情况

- 空输入或 null：名字不存在报错；没有消息时回到闸口再判。
- 重复与重入：暂停、恢复都可重复调。不要在处理器里暂停自己，会等自己到超时。
- 并发：判闸和计数同一把锁。控制操作互相串行，一次暂停最多让别的控制指令等 30 秒。
- 失败或结果不明：`ack` 抛错时业务可能已做，消息会重发，处理器按订单号幂等；骨架不实现幂等。
- 上限：一直失败的消息会反复重发，要在队列上配重试上限和死信。
- 长时间运行：暂停期间消息在队列里堆积，要监控积压；客户端有心跳要求的，暂停期间仍要发心跳。

### 和规格卡不一样的地方

- 框架对做不到的情况静默返回。业务代码听规格卡：明确失败。
- 规格卡要求使用者用 `tryEnter` 并处理进不来。这里进入者是消费线程自己，让它阻塞等开闸即可，照本页。
- 规格卡现在要求超时走升级手段、复查时限到点放弃并开闸（R6、R7、R10）。这里超时保持暂停、如实报在途数，照本页，理由是停住消费本身就是目的，后面没有要放弃的改动；暂停后还要接着做改动的，在途非零不许做，多实例要等每个实例都报在途为零（R11）。
- 规格卡现在要求共享的暂停标记记深度（第 2 节、R2）。骨架的 `Desired` 只记一个布尔，两个维护方里先恢复的会把另一个的暂停也打开。有不止一个维护方时业务代码听规格卡。
