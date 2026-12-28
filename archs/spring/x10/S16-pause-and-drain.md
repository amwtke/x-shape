# 暂停开新任务，等在跑的做完（ExecutorLifecycleDelegate）

[← 返回](README.md) · [规格卡](../../../shapes/S16-gate-and-drain.md) · 实例 [`Z06-06`](cases/Z06-06.md)，部分 · [直接看「照着写」](#照着写)

## 什么时候照它写

要停一会儿做点事（换配置、做快照、切库），做完接着干，工作线程和队列都不销毁。
业务例子：对账任务池，切换账务库时先暂停，在跑的对账做完后切换，再恢复。
别用：以后不再开了，那是下线，看 [S15](S15-executor-lifecycle.md)。

## 框架固定的流程

关闸：置 `paused`；没有在跑的立刻回调，否则记下回调。

<!-- src: spring-context/src/main/java/org/springframework/scheduling/concurrent/ExecutorLifecycleDelegate.java:73-88 -->
```java
public void stop(Runnable callback) {
	this.pauseLock.lock();
	try {
		this.paused = true;
		if (this.executingTaskCount == 0) {
			this.stopCallback = null;
			callback.run();
		}
		else {
			this.stopCallback = callback;
		}
	}
	finally {
		this.pauseLock.unlock();
	}
}
```

进门：闸关着就阻塞；放行后计数加一。

<!-- src: spring-context/src/main/java/org/springframework/scheduling/concurrent/ExecutorLifecycleDelegate.java:106-120 -->
```java
void beforeExecute(Thread thread) {
	this.pauseLock.lock();
	try {
		while (this.paused && !this.shutdown && !this.executor.isShutdown()) {
			this.unpaused.await();
		}
	}
	catch (InterruptedException ex) {
		thread.interrupt();
	}
	finally {
		this.executingTaskCount++;
		this.pauseLock.unlock();
	}
}
```

出门：计数减一，归零就回调「停好了」。

<!-- src: spring-context/src/main/java/org/springframework/scheduling/concurrent/ExecutorLifecycleDelegate.java:122-137 -->
```java
void afterExecute() {
	this.pauseLock.lock();
	try {
		this.executingTaskCount--;
		if (this.executingTaskCount == 0) {
			Runnable callback = this.stopCallback;
			if (callback != null) {
				callback.run();
				this.stopCallback = null;
			}
		}
	}
	finally {
		this.pauseLock.unlock();
	}
}
```

## 实现者写什么

线程池子类在两个钩子里调代理。自定义子类继承 `ExecutorConfigurationSupport` 时，回调它的同名 `beforeExecute`、`afterExecute`（代理类是包私有的）。自带的调度器：

<!-- src: spring-context/src/main/java/org/springframework/scheduling/concurrent/SimpleAsyncTaskScheduler.java:186-195 -->
```java
return new ScheduledThreadPoolExecutor(1, this::newThread) {
	@Override
	protected void beforeExecute(Thread thread, Runnable task) {
		triggerLifecycle.beforeExecute(thread);
	}
	@Override
	protected void afterExecute(Runnable task, Throwable ex) {
		triggerLifecycle.afterExecute();
	}
};
```

## 写错了谁来拦

没有人拦。自己建线程池时漏接钩子，既不暂停也不计数，`stop` 会立刻报「停好了」。只有文档约定：

<!-- src: spring-context/src/main/java/org/springframework/scheduling/concurrent/ExecutorConfigurationSupport.java:461-463 -->
```java
* A before-execute callback for framework subclasses to delegate to
* (for start/stop handling), and possibly also for custom subclasses
* to extend (making sure to call this implementation as well).
```

框架的坑：

- 闸设在「开始执行」处。关闸时照样收任务，被取到的任务占着工作线程阻塞。
- 等待中被中断，任务仍会执行，即使闸还关着。
- 只有一个 `stopCallback`：再次 `stop` 会覆盖前一个，前一个永远不被调。
- `start` 不清掉还没触发的回调。开闸后在跑数再归零时，它照样被调，报一次迟到的「停好了」。
- 回调在持锁时执行，回调里不要做耗时或再等别的锁的事。
- 代理本身没有排空时限。时限由外层的生命周期处理器管，超时只记日志。
- 容器关闭走了提前停收或推迟停机时，闸会被永久放开或不再生效（见 S15 页）。

## 照着写

### 规则

1. 进入用可失败的 `tryEnter`，返回空的分支必须处理。检查：没有绕过闸直接干活的调用。
2. 进入和退出成对，用 try-with-resources。检查：业务代码里没有手写的退出调用。
3. 关闸、排空、改动、开闸只通过一个入口。检查：外面没有单独的关闸、开闸方法。
4. 排空带时限；超时就放弃改动并告诉调用方。检查：改动只在「排空成功」之后执行。
5. 开闸放在 `finally`。检查：改动抛异常后，新的进入能成功。
6. 同一时刻只有一个维护者，第二个直接报错。检查：不会像框架那样后来者覆盖前者的回调。
7. 持有进入的线程不能发起维护。检查：这样调用立刻抛异常，不是挂住。
8. 改动不在持有闸的锁时执行。检查：改动期间 `tryEnter` 立即返回空，不会卡住。

### 骨架

示意，已编译，未运行（Java 21）。

<!-- skel -->
```java
import java.time.Duration;
import java.util.*;

final class Gate {
    interface Permit extends AutoCloseable { @Override void close(); }

    private final ThreadLocal<Integer> held = ThreadLocal.withInitial(() -> 0);
    private int running;
    private boolean closed;

    // 规则 1：进不来返回空，不阻塞
    synchronized Optional<Permit> tryEnter() {
        if (closed) return Optional.empty();
        running++;
        held.set(held.get() + 1);
        boolean[] released = {false};
        // 规则 2：返回的句柄用 try-with-resources 关闭；重复关闭不重复扣数
        return Optional.of(() -> {
            synchronized (this) {
                if (released[0]) return;
                released[0] = true;
                running--;
                held.set(held.get() - 1);
                notifyAll();
            }
        });
    }

    // 规则 3：关闸、排空、改动、开闸只有这一个入口
    boolean whilePaused(Duration limit, Runnable change) throws InterruptedException {
        Objects.requireNonNull(change, "change");
        // 规则 4：时限必须大于 0
        if (limit == null || limit.toMillis() <= 0) throw new IllegalArgumentException("排空时限要大于 0");
        // 规则 7：自己还在闸里就去等排空，会等自己
        if (held.get() > 0) throw new IllegalStateException("持有进入时不能做维护");
        synchronized (this) {
            // 规则 6：同一时刻只有一个维护者
            if (closed) throw new IllegalStateException("已有维护在进行");
            closed = true;
        }
        try {
            if (!drain(limit)) return false; // 规则 4：超时放弃改动
            // 规则 8：改动在锁外执行
            change.run();
            return true;
        } finally {
            // 规则 5：成功、超时、异常、中断都开闸
            synchronized (this) { closed = false; }
        }
    }

    private synchronized boolean drain(Duration limit) throws InterruptedException {
        long end = System.nanoTime() + limit.toNanos();
        while (running > 0) {
            long left = end - System.nanoTime();
            if (left <= 0) return false;
            wait(left / 1_000_000 + 1);
        }
        return true;
    }

    synchronized int inFlight() { return running; }
}

final class ReconcileService {
    private final Gate gate;
    private volatile String ledger = "ledger-a";
    ReconcileService(Gate gate) { this.gate = gate; }

    /** 返回 false 表示正在维护，调用方把任务放回队列稍后再来。 */
    boolean reconcile(String batchId) {
        Optional<Gate.Permit> permit = gate.tryEnter();
        if (permit.isEmpty()) return false;
        try (Gate.Permit p = permit.get()) {
            System.out.println("对账 " + batchId + " 用 " + ledger);
            return true;
        }
    }

    void switchLedger(String next) throws InterruptedException {
        Objects.requireNonNull(next, "next");
        if (!gate.whilePaused(Duration.ofMinutes(2), () -> ledger = next)) {
            System.err.println("排空超时，没有切换，在途 " + gate.inFlight() + " 个，请人工处理");
        }
    }
}

final class App {
    public static void main(String[] args) throws InterruptedException {
        ReconcileService service = new ReconcileService(new Gate());
        if (!service.reconcile("B-1")) System.out.println("B-1 重新排队");
        service.switchLedger("ledger-b");
    }
}
```

### 边界情况

- 空输入或 null：时限、改动函数、新账本为 null 抛异常。
- 重复与重入：同一句柄关两次只算一次；同一线程可进多次，各关各的。句柄要在进入它的线程上关。
- 并发：关闸和计数在同一把锁里，不会漏掉刚进来的人。
- 失败或结果不明：改动抛异常会开闸并上抛。改到一半的状态骨架不处理，业务里要让改动是一次赋值或一个事务。
- 超时：返回 false，不打断在途的。要中止落后者，业务里自己加；中止不了就人工处理。
- 长时间运行：改动本身没有时限，期间所有人进不来，改动要短。
- 多实例部署：闸只在本进程内。要全局暂停时，暂停标记和在途计数要放共享存储，标记记深度；查标记和加计数做不到一步完成的，关闸后先等满标记生效时间再看计数（R11）。
- 进不来的任务：骨架返回 false，由调用方重排；要隔一会儿再投，不要空转。

### 和规格卡不一样的地方

- 框架进不来只会阻塞等待。业务代码听规格卡：返回失败让调用方决定。
- 规格卡允许嵌套关闸。这里照本页：第二个维护者直接报错，理由是两个改动叠在同一次暂停里，先做完的会以为自己独占。
- 规格卡现在要求超时后先走升级手段、再等复查时限，仍非零才放弃改动（R6、R10）。业务代码听规格卡；骨架到点直接放弃改动并告知，没有升级和复查。
