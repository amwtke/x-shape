# 队列剩多少位置就取多少（AcquireAsyncJobsDueRunnable）

[← 返回](README.md) · [规格卡](../../../shapes/S27-watermark-backpressure.md) · 实例 [`Z27-03`](cases/Z27-03.md)，部分 · [`Z22-17`](cases/Z22-17.md)，部分 · [直接看「照着写」](#照着写)

属于 S27 背压：后面干得慢，前面就别再往里塞。这里有两种做法。取数线程按队列空位去库里取（Z27-03）。调用方提交时队列满了，就自己做（Z22-17）。

和规格卡比缺什么：只有一条线（空位为 0 停，大于 0 就取）；停下后靠定时醒来看，干活的线程不叫它；队列长度、认领时长这几个数之间的关系没有启动时校验。「照着写」把这几样补齐。

## 什么时候照它写

库里攒着一大批待办的活，本机几个线程慢慢做。业务例子：上千张请假单同时到了超时点，要自动流转。一次全读进内存会撑爆，认领了做不完又会让别的机器干等。

什么时候别用：

- 只限「同时最多几个」，调用方在等结果：照[限同时在跑几个](../../spring/x13/S48-concurrency-throttle.md)。
- 消费方能说「我要几条」：照[下游要多少给多少](../../spring/x13/NEW-demand-backpressure.md)。
- 队列满了宁可丢旧的：照[丢最旧或断开](../../spring/x13/NEW-drop-or-disconnect.md)。

## 框架固定的流程

每个执行器有一个取数线程。每一轮先问队列还剩几个位置，是 0 就不取，睡「队列满」的时长（缺省 5 秒）。

<!-- src: modules/flowable-job-service/src/main/java/org/flowable/job/service/impl/asyncexecutor/AcquireAsyncJobsDueRunnable.java:150-167 -->
```java
    protected long executeAcquireCycle(CommandExecutor commandExecutor) {
        int remainingCapacity = asyncExecutor.getTaskExecutor().getRemainingCapacity();
        lifecycleListener.startAcquiring(getEngineName(), remainingCapacity, asyncExecutor.getMaxAsyncJobsDuePerAcquisition());

        final long millisToWait;
        if (remainingCapacity > 0) {
            millisToWait = acquireAndExecuteJobs(commandExecutor, remainingCapacity);

            if (LOGGER.isDebugEnabled()) {
                LOGGER.debug("acquired and queued new jobs for engine {}; sleeping for {} ms", getEngineName(), millisToWait);
            }
        } else {
            millisToWait = asyncExecutor.getDefaultQueueSizeFullWaitTimeInMillis();

            if (LOGGER.isDebugEnabled()) {
                LOGGER.debug("queue is full for engine {}; sleeping for {} ms", getEngineName(), millisToWait);
            }
        }
```

有空位就取「空位数」和「每轮上限」（缺省 512）里小的那个，取到的逐条写上认领人和到期时刻。

<!-- src: modules/flowable-job-service/src/main/java/org/flowable/job/service/impl/cmd/AcquireJobsCmd.java:49-59 -->
```java
    public List<? extends JobInfoEntity> execute(CommandContext commandContext) {
        int maxResults = Math.min(remainingCapacity, asyncExecutor.getMaxAsyncJobsDuePerAcquisition());
        List<String> enabledCategories = asyncExecutor.getJobServiceConfiguration().getEnabledJobCategories();
        List<? extends JobInfoEntity> jobs = jobEntityManager.findJobsToExecute(enabledCategories, new Page(0, maxResults));

        for (JobInfoEntity job : jobs) {
            lockJob(job, asyncExecutor.getAsyncJobLockTimeInMillis(), asyncExecutor.getJobServiceConfiguration());
        }

        return jobs;
    }
```

然后决定睡多久：有被拒收的，睡队列满时长；取满了不睡；其余睡缺省时长（10 秒）。开了全局取数锁时，「不睡」会换成一个锁轮询间隔。取数出任何异常都记日志后继续循环。

投进线程池被拒时，当场开新事务把认领清掉：

<!-- src: modules/flowable-job-service/src/main/java/org/flowable/job/service/impl/asyncexecutor/DefaultAsyncJobExecutor.java:68-80 -->
```java
    protected boolean executeAsyncJob(final JobInfo job, Runnable runnable) {
        try {
            taskExecutor.execute(runnable);
            return true;

        } catch (RejectedExecutionException e) {
            sendRejectedEvent(job);
            unacquireJobAfterRejection(job);

            // Job queue full, returning false so (if wanted) the acquiring can be throttled
            return false;
        }
    }
```

取数线程不是唯一往队列里放的：执行器开着时，本节点新建的异步作业（配了作业类别的要类别对得上）直接带着认领写库，事务提交后塞进同一个队列，不经过「先看空位」（`DefaultJobManager.createAsyncJob`）。塞不进同样走上面的退回。

另一条路是直接提交任务的调用方。队列满了，它在自己的线程上做完，把结果装进一个已完成的 future：

<!-- src: modules/flowable-engine-common/src/main/java/org/flowable/common/engine/impl/async/DefaultAsyncTaskInvoker.java:37-51 -->
```java
    @Override
    public <T> CompletableFuture<T> submit(Callable<T> task) {
        try {
            return taskExecutor.submit(task);
        } catch (RejectedExecutionException rejected) {
            logger.debug("Task {} was rejected. It will be executed on the current thread.", task, rejected);
            CompletableFuture<T> future = new CompletableFuture<>();
            try {
                future.complete(task.call());
            } catch (Exception exception) {
                future.completeExceptionally(exception);
            }
            return future;
        }
    }
```

「空位」就是线程池那条有界队列的剩余容量（缺省长 2048，线程 8 个）：

<!-- src: modules/flowable-engine-common/src/main/java/org/flowable/common/engine/impl/async/DefaultAsyncTaskExecutor.java:245-248 -->
```java
    @Override
    public int getRemainingCapacity() {
        return threadPoolQueue.remainingCapacity();
    }
```

## 实现者写什么

- 队列长度、线程数、每轮上限、三种睡眠时长、认领时长，都是配置项。
- 可以换掉整个取数任务或拒绝处理器。
- 提交任务的调用方只给一个 `Callable`。

## 写错了谁来拦

- 每轮上限大于队列长度：不报错，取小值兜住。
- 两处退回都靠拒绝异常触发。换成不抛异常的拒绝处理，退回走不到，没有检查。
- 队列太长、认领时长太短：排在后面的还没开做认领就过期。没有启动时校验。
- 自己做的那条路：同时在做的个数会超过线程数，有多少提交方就多多少。

## 照着写

### 规则

1. 容量、停线、恢复线、每轮上限（单次最大带入量）写进定义；往队列里放的只有一个取数线程，并发生产者数按 1 算。启动时校验 `停线 + 每轮上限 ≤ 容量`、`恢复线 + 每轮上限 ≤ 停线`，认领期限 `≥ （容量 ÷ 干活线程数（向上取整） + 1） × 单个作业最长耗时`。检查：任一条不满足起不来。
2. 取多少 = `min(每轮上限, 当前空位)`，空位每轮现读；空位是 0 就不认领。一个队列只有一个取数线程，读空位和放进去之间别人只会取走。检查：干活的全卡住时，认领走的不超过容量加线程数。
3. 积压到停线就停取，降到恢复线才再取。由干活线程叫醒，条件在锁里复查；定时醒来只是兜底看停止标志。检查：停下以后，积压在恢复线以上时一次都不认领；降到恢复线马上认领。
4. 认领是一次带条件的写入，带期限；放不进队列的当场退回认领，不算失败次数。记完成、记失败都核对认领人。检查：让放入失败，别的机器立刻取得到。
5. 取数线程出任何异常都记下来、歇一下、接着转。没取满才歇，有新作业时可以被叫醒。检查：让认领抛异常，恢复后还在取。
6. 作业抛什么都不能让干活线程退出。作业里要接着排的活写进库，由取数线程取，不直接塞本机队列。检查：连抛 `Error` 后线程数不变。
7. 停机：停着的取数线程能退出；排队没做的退回认领；在做的等它做完。检查：满队列时调停机，库里没有挂在本机名下的排队作业。
8. 要用「满了提交方自己做」（第二块），只给能等、手里没有事务和锁的调用方。取数线程不用。拒绝要当场接住，不许静默丢；关闭后拒收；自己做的个数另设上限。检查：打满后每个任务要么有结果，要么收到忙。

### 骨架

示意（Java 21）。基本版：取数线程按空位取。两块都用内存实现跑过：规则 1 到 8 和「边界情况」里能在内存里构造的几条；多台机器同时认领、认领过期和真数据库没有跑。

<!-- skel -->
```java
import java.time.*;
import java.util.*;
import java.util.concurrent.*;
import java.util.concurrent.locks.*;

record Lines(int capacity, int stop, int resume, int perRound, int workers, Duration maxJobTime, Duration claimFor) {
    Lines {   // 规则 1：只有一个取数线程往队列里放，并发生产者数按 1 算
        if (perRound < 1 || workers < 1 || resume < 0 || maxJobTime.toMillis() < 1)
            throw new IllegalStateException("每轮上限、线程数、最长耗时要大于 0，恢复线不能是负数");
        if ((long) stop + perRound > capacity) throw new IllegalStateException("停线 + 每轮上限超过容量");
        if ((long) resume + perRound > stop) throw new IllegalStateException("恢复线 + 每轮上限超过停线");
        if (maxJobTime.multipliedBy((capacity + workers - 1L) / workers + 1).compareTo(claimFor) > 0)
            throw new IllegalStateException("认领期限盖不住排队时间");
    }
}
record Job(String id, String leaveFormId) {}
/** 上线换成数据库。claim 是一条语句：把到期可做且无人认领（或认领过期）的前 max 条写上 owner 和到期时刻。 */
interface JobStore {
    List<Job> claim(String owner, int max, Duration claimFor);   // 规则 4
    void release(String jobId, String owner);                    // 规则 4：清认领，不动失败次数
    void done(String jobId, String owner);                       // 规则 4：where id and owner
    void failed(String jobId, String owner, String reason);      // 记次数、排下次，同样核对 owner
}
interface JobHandler { void handle(Job job); }   // 自动流转一张请假单；要能重复执行

final class Dispatcher implements AutoCloseable {
    private final Lines lines;
    private final JobStore store;
    private final JobHandler handler;
    private final String owner = "node-" + UUID.randomUUID();
    private final BlockingQueue<Job> queue;
    private final ReentrantLock lock = new ReentrantLock();
    private final Condition drained = lock.newCondition(), newWork = lock.newCondition();
    private final List<Thread> threads = new ArrayList<>();
    private volatile boolean stopping;
    private boolean more;   // 在 lock 里读写

    Dispatcher(Lines lines, JobStore store, JobHandler handler) {   // 装配
        this.lines = lines;
        this.store = Objects.requireNonNull(store);
        this.handler = Objects.requireNonNull(handler);
        this.queue = new ArrayBlockingQueue<>(lines.capacity());
    }
    void start() {
        threads.add(Thread.ofPlatform().name("acquire").start(this::acquireLoop));
        for (int i = 0; i < lines.workers(); i++)
            threads.add(Thread.ofPlatform().name("worker-" + i).start(this::workLoop));
    }
    /** 调用方：业务事务提交了新作业之后调一次。漏调也没事，最迟下一次定时醒来取到。 */
    void newJobCommitted() {
        lock.lock();
        try { more = true; newWork.signal(); } finally { lock.unlock(); }
    }
    private void acquireLoop() {
        while (!stopping) {
            try {
                int want = Math.min(lines.perRound(), queue.remainingCapacity());   // 规则 2
                List<Job> got = store.claim(owner, want, lines.claimFor());
                for (Job job : got) {
                    if (stopping || !queue.offer(job)) store.release(job.id(), owner);   // 规则 4、7
                }
                if (queue.size() >= lines.stop()) waitUntilDrained();   // 规则 3
                else if (got.size() < want) nap(Duration.ofSeconds(10));   // 规则 5
            } catch (Throwable e) {   // 规则 5：放进队列前出错的那几条，等认领过期
                System.err.println("取作业出错 " + e);
                nap(Duration.ofSeconds(10));
            }
        }
    }
    private void waitUntilDrained() throws InterruptedException {
        lock.lock();
        try {   // 规则 3：在锁里复查，叫醒不会漏
            while (!stopping && queue.size() > lines.resume()) drained.await(1, TimeUnit.SECONDS);
        } finally { lock.unlock(); }
    }
    private void nap(Duration d) {
        lock.lock();
        try {
            if (!stopping && !more) newWork.await(d.toMillis(), TimeUnit.MILLISECONDS);
            more = false;
        } catch (InterruptedException e) { stopping = true; }
        finally { lock.unlock(); }
    }
    private void workLoop() {
        while (!stopping) {
            try {
                Job job = queue.poll(1, TimeUnit.SECONDS);
                if (job == null) continue;
                if (queue.size() <= lines.resume()) {   // 规则 3：干活的叫醒取数的
                    lock.lock();
                    try { drained.signal(); } finally { lock.unlock(); }
                }
                run(job);
            } catch (InterruptedException e) { return; }
            catch (Throwable e) { System.err.println("记结果出错，等认领过期 " + e); }   // 规则 6
        }
    }
    private void run(Job job) {
        try { handler.handle(job); }
        catch (Throwable e) { store.failed(job.id(), owner, e.toString()); return; }   // 规则 6
        store.done(job.id(), owner);
    }
    @Override public void close() throws InterruptedException {   // 规则 7
        stopping = true;
        lock.lock();
        try { drained.signalAll(); newWork.signalAll(); } finally { lock.unlock(); }
        for (Thread t : threads) t.join(lines.maxJobTime().toMillis());
        for (Job job = queue.poll(); job != null; job = queue.poll()) store.release(job.id(), owner);
    }
}
```

第二块：调用方在等结果、下游慢了就让它自己慢下来时用。例：提交审批单时并行算几个摘要字段。

<!-- skel -->
```java
import java.util.concurrent.*;

class Busy extends RuntimeException { Busy(String why) { super(why); } }

final class RunHereWhenFull implements AutoCloseable {
    private final ThreadPoolExecutor pool;
    private final Semaphore onCaller;   // 规则 8：自己做的个数也有上限

    RunHereWhenFull(int threads, int queueSize, int maxOnCaller) {   // 装配
        if (threads < 1 || queueSize < 1 || maxOnCaller < 1) throw new IllegalStateException("三个数都要大于 0");
        pool = new ThreadPoolExecutor(threads, threads, 0, TimeUnit.SECONDS,
                new ArrayBlockingQueue<>(queueSize), new ThreadPoolExecutor.AbortPolicy());   // 规则 8：拒绝要抛出来
        onCaller = new Semaphore(maxOnCaller);
    }
    <T> CompletableFuture<T> submit(Callable<T> task) {
        CompletableFuture<T> result = new CompletableFuture<>();
        try {
            pool.execute(() -> complete(result, task));
        } catch (RejectedExecutionException full) {
            if (pool.isShutdown()) throw new Busy("正在停机");       // 规则 8
            if (!onCaller.tryAcquire()) throw new Busy("系统忙");     // 规则 8
            try { complete(result, task); } finally { onCaller.release(); }
        }
        return result;
    }
    private static <T> void complete(CompletableFuture<T> result, Callable<T> task) {
        try { result.complete(task.call()); }
        catch (Throwable e) { result.completeExceptionally(e); }   // 两条路结果形状一样
    }
    @Override public void close() { pool.close(); }
}

/** 调用方：在开数据库事务之前调。 */
record SubmitApproval(RunHereWhenFull runner) {
    String summarize(String formId) {
        return runner.submit(() -> "摘要:" + formId)
                .orTimeout(2, TimeUnit.SECONDS).join();   // 规则 8：这里不持事务和锁；等待有上限
    }
}
```

### 边界情况

- 空输入或 null：取到空表就歇；装配缺存储或处理器直接抛错。第二块里任务为 null，异常装进结果。
- 重复或重入：认领过期后同一作业可能被两台做，处理器要能重复执行。作业里调本池并等结果会卡死第二块的线程，不要嵌套提交。
- 并发：一个队列一个取数线程。多台机器靠认领那条语句分，各自的水位只管自己。
- 失败或结果不明：认领结果不明或记结果出错时，等认领过期。失败次数和退避见[重试页](../x7/README.md)。
- 数量或时间上限：容量、停线、恢复线、每轮上限、认领期限都在启动时校验。歇 10 秒、第二块等 2 秒是示意值。第二块的 2 秒只管等池里的结果；提交方自己做的那次打不断，任务里的外部调用要自带超时。
- 长时间运行：超过最长耗时的作业没有被打断，要在处理器里给外部调用设超时。停机等不到的线程，它手上的作业等认领过期。

### 和规格卡不一样的地方

- 框架只有一条线。规格卡要求停和放两条线、由消费者叫醒。听规格卡（本页规则 1、3）。
- 框架的停线就是容量（空位为 0 才停），靠每轮按空位裁剪不溢出。规格卡要求 `停线 + 并发生产者数 × 单次最大带入量 ≤ 容量`，停线要比容量低出至少一批。听规格卡（本页规则 1）。
- 框架除了取数线程，新建作业的事务提交后也往同一个队列塞。规格卡的式子要把并发生产者数算准。听规格卡：本页只让取数线程放，多一条直接塞的路就得把它算进并发数。
- 框架队列满了让提交方自己做，自己做的个数不限。规格卡硬规则管的是等待要有上限，没有管这个个数。这里照本页（规则 8 另设上限），理由：不设的话同时在做的个数跟着提交方涨。
