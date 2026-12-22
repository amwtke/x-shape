# 暂停开新任务，等在跑的做完（ExecutorLifecycleDelegate）

[← 返回](README.md) · [规格卡](../../../shapes/S16-gate-and-drain.md) · 实例 `Z06-06`，贴合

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

线程池子类在两个钩子里调代理。自带的调度器：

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
- 回调在持锁时执行，回调里不要做耗时或再等别的锁的事。
- 代理本身没有排空时限。时限由外层的生命周期处理器管，超时只记日志。
- 容器关闭走了提前停收或推迟停机时，闸会被永久放开或不再生效（见 S15 页）。

## 照着写

规则：

1. 进入和退出成对，退出放在 `finally`。
2. 改动只在排空成功后做。能查：改动代码只出现在「排空返回真」的分支里。
3. 排空带时限；超时就放弃改动、开闸。
4. 开闸放在 `finally`。
5. 同一时刻只允许一个人做暂停，第二个直接报错。

示意，已编译，未运行（Java）：

```text
final class Gate {
    private int running;
    private boolean closed;

    synchronized void enter() throws InterruptedException {
        while (closed) wait();
        running++;
    }
    synchronized void exit() { running--; notifyAll(); }

    boolean whilePaused(Duration limit, Runnable change) throws InterruptedException {
        synchronized (this) {
            if (closed) throw new IllegalStateException("已在暂停中");
            closed = true; }
        try {
            long end = System.nanoTime() + limit.toNanos();
            synchronized (this) {
                while (running > 0) {
                    long left = (end - System.nanoTime()) / 1_000_000;
                    if (left <= 0) return false;
                    wait(left);
                }
            }
            change.run();
            return true;
        }
        finally { synchronized (this) { closed = false; notifyAll(); } }
    }
}
```

用法：任务里先 `enter()`，再 `try { … } finally { gate.exit(); }`。`enter()` 抛中断时任务不执行。

和规格卡不一样的地方：

- 进不来的处理固定是阻塞等待，没有报错或快速失败的选项。
- 关闸不可嵌套计数。
- 框架只管停和开，「改动」不在流程里。
