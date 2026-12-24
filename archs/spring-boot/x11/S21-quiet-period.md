# 改动停下来了才处理一次（FileWatcher）

[← 返回](README.md) · [规格卡](../../../shapes/S21-event-bits-single-consumer.md) · 实例 [`Z07-11`](cases/Z07-11.md)，部分

## 什么时候照它写

短时间里同一样东西被连着改很多次，只想在改完以后处理一次。业务例子：运营批量改商品价目，一分钟内改几百条，只在最后一次改动后安静 2 秒时重建一次价目缓存。

别用的时候：每一次改动都要单独处理（每笔支付都要发通知），改用[同一对象按顺序处理](../../spring/x11/S21-ordered-delivery.md)。处理对象不完整就不能用（正在拷的文件、分几步写的单据），改用[等目录里的文件拷完了再处理](S21-directory-snapshot.md)。

## 框架固定的流程

登记的事只记成一个集合，重复的自动合并。唯一的守护线程用「最多等一个安静期」来取文件事件：取到了就继续攒，等了一整个安静期什么都没来，才把攒下的动作逐个做掉。单个动作抛什么都只记日志，接着做下一个。

<!-- src: core/spring-boot-autoconfigure/src/main/java/org/springframework/boot/autoconfigure/ssl/FileWatcher.java:193-227 -->
```java
public void run() {
	logger.debug("Watch thread started");
	Set<Runnable> actions = new HashSet<>();
	while (this.running) {
		try {
			long timeout = FileWatcher.this.quietPeriod.toMillis();
			WatchKey key = this.watchService.poll(timeout, TimeUnit.MILLISECONDS);
			if (key == null) {
				actions.forEach(this::runSafely);
				actions.clear();
			}
			else {
				accumulate(key, actions);
				key.reset();
			}
		}
		catch (InterruptedException ex) {
			Thread.currentThread().interrupt();
		}
		catch (ClosedWatchServiceException ex) {
			logger.debug("File watcher has been closed");
			this.running = false;
		}
	}
	logger.debug("Watch thread stopped");
}

private void runSafely(Runnable action) {
	try {
		action.run();
	}
	catch (Throwable ex) {
		logger.error("Unexpected SSL reload error", ex);
	}
}
```

自己写时要多做两件事：

- **另设最长等待。** 只靠安静期的话，一直有写入，动作就一直不执行。到点硬处理只适用于读到中间状态没关系的事。
- **想好停机时还攒着的怎么办**：事情丢了能补回的，到期可以打断、剩下的交还；丢不起的先落地再做。

停机：先置标志并关掉监视服务，再打断，再 `join` 等它退出。

<!-- src: core/spring-boot-autoconfigure/src/main/java/org/springframework/boot/autoconfigure/ssl/FileWatcher.java:133-148 -->
```java
@Override
public void close() throws IOException {
	synchronized (this.lock) {
		if (this.thread != null) {
			this.thread.close();
			this.thread.interrupt();
			try {
				this.thread.join();
			}
			catch (InterruptedException ex) {
				Thread.currentThread().interrupt();
			}
			this.thread = null;
		}
	}
}
```

另一个监视器（开发工具用的）不靠事件，定时比目录快照，见[等目录里的文件拷完了再处理](S21-directory-snapshot.md)。

## 实现者写什么

只给「盯哪些路径」和「变了做什么」。安静期在构造监视器时给。

## 写错了谁来拦

- 路径既不是文件也不是目录，登记时抛异常。

<!-- src: core/spring-boot-autoconfigure/src/main/java/org/springframework/boot/autoconfigure/ssl/FileWatcher.java:171-177 -->
```java
void register(Registration registration) throws IOException {
	Set<Path> directories = new HashSet<>();
	for (Path path : registration.paths()) {
		if (!Files.isRegularFile(path) && !Files.isDirectory(path)) {
			throw new IOException("'%s' is neither a file nor a directory".formatted(path));
		}
		Path directory = Files.isDirectory(path) ? path : path.getParent();
```

- 动作慢：它跑在监视线程上，跑完之前收不了新事件（推断：事件先留在系统队列里）。自己写时处理函数别太慢，收到「事件丢了」的通知要当成全部变了。
- 停机等线程时，自己写要给 `join` 一个期限。

## 照着写

### 规则

1. 改动方只登记「哪个对象变了」，不带内容，不在自己线程上处理。检查：`changed` 里只有放集合、记时间、唤醒。
2. 同一个对象攒着时只占一份；处理时重新读最新数据。检查：处理函数的参数只有编号。
3. 最后一次改动后安静够久才处理，另设最长等待：从第一笔未处理的改动算起，到点不安静也处理。只适用于处理时读到的总是完整数据的事；处理对象不完整就不能用时，到点只能告警或只处理已经稳定的部分，**不能**硬处理，照[这一页](S21-directory-snapshot.md)。检查：不停地改，仍能看到周期性处理。
4. 全部处理在唯一一个线程上做，处理时不持锁。检查：处理函数调用在锁外。
5. 处理期间来的改动进下一批，不丢。检查：取走和清空在同一把锁里做，之后新增的还在。
6. 处理函数抛任何东西线程都不死；失败的放回去重试，次数有限，用完要报出来。检查：让它抛 `Error`，下一批照常处理。
7. 停机有期限：置标志、唤醒、等线程退出；事情丢了能补回的，到期可以打断、没处理完的交还给调用方（丢不起的先落地再做，不靠本页这个内存集合）。检查：`stop` 返回剩下的编号，超时返回时有告警。
8. 时间用单调时钟算。检查：代码里没有 `currentTimeMillis`。

### 骨架

示意，已编译；主路径和一条失败路径跑过（Java 21）。

<!-- skel -->
```java
import java.time.Duration;
import java.util.*;
import java.util.concurrent.locks.*;
import java.util.function.Consumer;
final class QuietBatcher {
    private final long quiet, maxWait;
    private final int maxAttempts;
    private final Consumer<Set<String>> handler;
    private final ReentrantLock lock = new ReentrantLock();
    private final Condition wake = lock.newCondition();
    private final Map<String, Integer> pending = new LinkedHashMap<>();   // 规则 2：编号 -> 已失败次数
    private final Thread worker = new Thread(this::run, "quiet-batcher");
    private Set<String> inFlight = Set.of();               // 正在处理的那一批
    private long first, last;
    private boolean stopping;

    QuietBatcher(Duration quiet, Duration maxWait, int maxAttempts, Consumer<Set<String>> handler) {
        if (quiet.toNanos() <= 0 || maxWait.compareTo(quiet) < 0 || maxAttempts < 1)
            throw new IllegalArgumentException("安静期要大于 0，最长等待不能短于安静期");
        this.quiet = quiet.toNanos(); this.maxWait = maxWait.toNanos();   // 规则 3
        this.maxAttempts = maxAttempts; this.handler = Objects.requireNonNull(handler);
        worker.setDaemon(true); }
    void start() { worker.start(); }
    /** 规则 1：只登记和唤醒。停机后返回 false。 */
    boolean changed(String id) {
        Objects.requireNonNull(id, "id");
        lock.lock();
        try {
            if (stopping) return false;
            long now = System.nanoTime();                 // 规则 8
            if (pending.isEmpty()) first = now;
            last = now;
            pending.putIfAbsent(id, 0); wake.signal();    // 规则 2
            return true;
        } finally { lock.unlock(); }
    }
    private void run() {                                  // 规则 4：只有这一个线程调 handler
        while (true) {
            Map<String, Integer> batch = take();
            if (batch == null) return;
            try {
                handler.accept(Collections.unmodifiableSet(batch.keySet()));   // 规则 4：锁外
            } catch (Throwable e) { retry(batch, e); }    // 规则 6
            finally { Thread.interrupted(); }             // 规则 6：处理函数留下的中断标记不能让线程退出
        }
    }
    private Map<String, Integer> take() {
        lock.lock();
        try {
            inFlight = Set.of();                          // 上一批已经处理完或放回去了
            while (!stopping) {
                if (pending.isEmpty()) { wake.await(); continue; }
                long now = System.nanoTime();
                long left = Math.min(quiet - (now - last), maxWait - (now - first));   // 规则 3
                if (left <= 0) {
                    Map<String, Integer> batch = new LinkedHashMap<>(pending);
                    pending.clear();                      // 规则 5：锁内取走并清空
                    inFlight = batch.keySet();
                    return batch;
                }
                wake.awaitNanos(left);
            }
            return null;
        } catch (InterruptedException e) { stopping = true; return null; }   // 只有 stop 超时后会走到
        finally { lock.unlock(); }
    }
    private void retry(Map<String, Integer> batch, Throwable cause) {
        var log = System.getLogger("quiet-batcher");
        log.log(System.Logger.Level.ERROR, "处理失败 " + batch.keySet(), cause);
        lock.lock();
        try {
            last = System.nanoTime();                     // 隔一个安静期再试
            if (pending.isEmpty()) first = last;
            batch.forEach((id, failed) -> {
                if (failed + 1 < maxAttempts || stopping) pending.merge(id, failed + 1, Math::max);   // 规则 6
                else log.log(System.Logger.Level.ERROR, "放弃 " + id + "，要人工处理");
            });
        } finally { lock.unlock(); }
    }
    /** 规则 7：返回没处理完的编号（含超时时还在处理的那批）。 */
    Set<String> stop(Duration timeout) {
        lock.lock();
        try { stopping = true; wake.signal(); } finally { lock.unlock(); }
        boolean exited = false;
        try { exited = worker.join(timeout); } catch (InterruptedException e) { Thread.currentThread().interrupt(); }
        Set<String> left = new LinkedHashSet<>();
        lock.lock();
        try {
            left.addAll(inFlight); left.addAll(pending.keySet());   // 规则 7：先记下，再打断
        } finally { lock.unlock(); }
        if (!exited) {
            worker.interrupt();
            System.getLogger("quiet-batcher").log(System.Logger.Level.WARNING, "处理线程没有按时退出");
        }
        return left;
    }
}
interface PriceRepository { long currentPrice(String sku); }

/** 装配：启动时建一个、启动；停机时调 close。 */
final class PriceCache implements AutoCloseable {
    private final Map<String, Long> cache = new java.util.concurrent.ConcurrentHashMap<>();
    private final QuietBatcher batcher;
    private final PriceRepository repo;
    PriceCache(PriceRepository repo) {
        this.repo = repo;
        batcher = new QuietBatcher(Duration.ofSeconds(2), Duration.ofSeconds(30), 3,
                // 规则 2：读最新。先作废，重读失败也不会一直用旧价
                skus -> skus.forEach(sku -> { cache.remove(sku); price(sku); }));
        batcher.start();
    }   // 下面是读价的入口
    long price(String sku) { return cache.computeIfAbsent(sku, repo::currentPrice); }
    /** 调用方：改价事务提交之后调。 */
    void onPriceChanged(String sku) {
        if (!batcher.changed(sku)) cache.remove(sku);      // 停机中：直接作废
    }
    public void close() { batcher.stop(Duration.ofSeconds(5)).forEach(cache::remove); }   // 规则 7
}
```

### 边界情况

- 空输入：编号为 null 直接抛。
- 重复：同一编号攒着时只占一份。
- 并发：登记和取走用同一把锁；处理在锁外，处理中再改的进下一批。
- 失败：整批放回，失败次数各记各的；到上限打错误日志后丢掉。处理函数做到一半抛错，前面做过的会再做一遍，所以要可重复做。停机途中失败的不丢弃，一起交还。
- 上限：攒着的编号个数没有上限。编号来自外部输入时，业务里要限个数。
- 长时间运行和重启：攒着的在内存里，重启就丢。丢不起的先落地再做：落库记下「要发」照[意图日志与重放](../../own/x15/S33-bank-payout.md)，是文件的照[这一页](S21-directory-snapshot.md)。
- 停机：没处理的交还；超时时还在跑的那批也算没处理完（可能和它自己做完的重复）。处理函数只能发中断，杀不掉。

### 和规格卡不一样的地方

- 规格卡要求停机「先拒绝新事件，再取消延时事件，再排空」，不许业务代码自己丢队列。本页拒绝新事件后不排空，到期打断、交还剩下的。规矩只有一条：**事情丢了能补回的（缓存作废），到期可以打断，照本页；丢不起的先落地再做**，落了地的下次启动接着做，没落地又丢不起的照规格卡排空。
- 规格卡说定时器回调只准投递。本页没有定时器，等待就在消费线程里做。这里照本页。
