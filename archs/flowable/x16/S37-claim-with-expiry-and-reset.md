# 取作业写下到期时刻，过期放回（ResetExpiredJobsRunnable）

[← 返回](README.md) · [规格卡](../../../shapes/S37-heartbeat-lease.md) · 实例 [`Z27-10`](cases/Z27-10.md)，部分 · [直接看「照着写」](#照着写)

缺什么：取走以后不续约；持有者不知道自己已经过期，不会自己停手。

## 什么时候照它写

几台机器抢着处理同一张表里的待办作业；一台机器死了，它手里的作业不能永远卡住。业务例子：三台机器处理「打款」「发通知」这类待办，谁取到谁做。
什么时候别用：几台里要选一个长期当主，照 [选一台当主](../../spring-cloud/x16/S37-hold-leadership.md)；对方是向中心报到的服务实例，照 [登记续约](../../spring-cloud/x16/S37-register-and-renew.md)。

## 框架固定的流程

取作业时，给每条写「谁取的」和「到什么时候算过期」。过期时长是配置值，缺省 1 小时（`AsyncJobExecutorConfiguration` 第 104 行）。取走以后这个时刻不再往后推。

<!-- src: modules/flowable-job-service/src/main/java/org/flowable/job/service/impl/cmd/AcquireJobsCmd.java:54-65 -->
```java
        for (JobInfoEntity job : jobs) {
            lockJob(job, asyncExecutor.getAsyncJobLockTimeInMillis(), asyncExecutor.getJobServiceConfiguration());
        }

        return jobs;
    }

    protected void lockJob(JobInfoEntity job, int lockTimeInMillis, JobServiceConfiguration jobServiceConfiguration) {
        GregorianCalendar gregorianCalendar = calculateLockExpirationTime(lockTimeInMillis, jobServiceConfiguration);
        job.setLockOwner(asyncExecutor.getLockOwner());
        job.setLockExpirationTime(gregorianCalendar.getTime());
    }
```

另有一条复位线程，缺省每 1 分钟一轮（同一配置类第 152 行），每次最多查 3 条过期作业（第 156 行），放回去，直到查不到为止。版本冲突就再查一遍，别的异常结束本轮，睡一觉再来。

<!-- src: modules/flowable-job-service/src/main/java/org/flowable/job/service/impl/asyncexecutor/ResetExpiredJobsRunnable.java:105-121 -->
```java
        while (hasExpiredJobs && !isInterrupted) {

            try {
                JobServiceConfiguration jobServiceConfiguration = asyncExecutor.getJobServiceConfiguration();
                List<? extends JobInfoEntity> expiredJobs = jobServiceConfiguration.getCommandExecutor()
                        .execute(new FindExpiredJobsCmd(asyncExecutor.getResetExpiredJobsPageSize(), jobEntityManager, jobServiceConfiguration));

                List<String> expiredJobIds = expiredJobs.stream().map(JobInfoEntity::getId).collect(Collectors.toList());
                if (!expiredJobIds.isEmpty()) {
                    asyncExecutor.getJobServiceConfiguration().getCommandExecutor().execute(
                            new ResetExpiredJobsCmd(expiredJobIds, jobEntityManager, jobServiceConfiguration));

                } else {
                    hasExpiredJobs = false;

                }

```

放回去就是按 id 取出作业，清掉持有者和过期时刻。不扣重试次数。

<!-- src: modules/flowable-job-service/src/main/java/org/flowable/job/service/impl/asyncexecutor/ResetExpiredJobsCmd.java:40-49 -->
```java
    @Override
    public Void execute(CommandContext commandContext) {
        for (String jobId : jobIds) {
            JobInfoEntity job = jobEntityManager.findById(jobId);
            if (job !=  null) {
                jobServiceConfiguration.getJobManager().unacquire(job);
            }
        }
        return null;
    }
```

停机时先停复位和取作业线程，关掉自己建的执行线程池（只等一段配置的时间，外面传进来的线程池不关），再归还自己名下的锁；启动时也归还一次。归还只查异步作业表，定时作业表和外部工作者表里的锁不归还。归还与否由 `unlockOwnedJobs` 开关控制。

<!-- src: modules/flowable-job-service/src/main/java/org/flowable/job/service/impl/asyncexecutor/DefaultAsyncJobExecutor.java:123-134 -->
```java
    @Override
    protected void shutdownAdditionalComponents() {
        stopResetExpiredJobsThread();
        stopTimerAcquisitionThread();
        stopJobAcquisitionThread();
        stopExecutingAsyncJobs();

        if (configuration.isUnlockOwnedJobs()) {
            unlockOwnedJobs();
        }

    }
```

持有者的名字缺省是每个执行器实例生成的随机 UUID（第 93 行）。所以推断：重启后名字变了，启动时那次归还找不到上次遗留的锁，只能等过期。

执行线程开工前按 id 重新取一次作业，取不到就什么也不做；取到了不核对持有者是不是自己。执行和删掉作业行在同一个事务里。

<!-- src: modules/flowable-job-service/src/main/java/org/flowable/job/service/impl/cmd/ExecuteAsyncRunnableJobCmd.java:73-88 -->
```java
        JobInfoEntity job = jobEntityManager.findById(jobId);
        if (job == null) {
            LOGGER.debug("Job does not exist anymore and will not be executed. It has most likely been deleted "
                    + "as part of another concurrent part of the process instance.");
            return null;
        }

        if (LOGGER.isDebugEnabled()) {
            if (job instanceof JobEntity) {
                LOGGER.debug("Executing async job {}", job.getId());
            } else if (job instanceof HistoryJob) {
                LOGGER.debug("Executing history job {}", job.getId());
            }
        }
        
        jobServiceConfiguration.getJobManager().execute(job);
```

删行带版本号条件。本次读到之后作业行被别人改过或删掉时，删到 0 行，事务整体回滚。回滚只管库里的写，已经发出去的外部请求收不回。

## 实现者写什么

使用者只配：锁多久、复位多久一轮、一页几条、持有者名字、停机启动时归不归还。作业本身做什么由作业处理器写。作业处理器拿不到「你的锁快过期了」的通知。

自己写时，多出三样要自己定：续约间隔、续不上怎么停、写结果时比对什么。

## 写错了谁来拦

- 两个节点同时改同一行，版本号让后到的那个失败。
- 过期时长配得比作业最长执行时间短，框架不拦。作业还在跑就会被放回，再被别人取走。
- 过期时长配得很长，死掉的机器手里的作业要等满这么久才回得来。

## 照着写

### 规则

1. 取作业用条件更新：只有待办的行能写上持有者和过期时刻，同一条写里发新代次号（每次换人加一，收回、归还也加）。检查：两台同时取一条，只有一台拿到。
2. 过期时刻用库的钟算，续约接口不收时间点。失败次数只在认领成功时加一，和写持有者同一条写。检查：处理到一半杀进程，行上次数已经记着。
3. 干活期间定时续约。启动时检查 `（容得下丢的次数 + 1）× 续约间隔 + 余量 ≤ 有效期`，单次调用时限短于续约间隔。对外说的「死机后多久被接手」按「有效期 + 巡检间隔」算。检查：配错起不来。
4. 持有者用自己的单调时钟记上次续成的发出时刻，超过「有效期减余量」没续上就停手。这个判断单独跑，不写在续约回调里。检查：让续约挂住，到点本地已停。
5. 续约、交结果、记失败、归还都带「持有者 + 代次号」条件。改到 0 行返回 `FENCED`（续约返回 false），记一条，丢掉结果。检查：收回后旧持有者的四种写都不改库。
6. 巡检收回也是条件写：读到过期之后行又变了（续上了、被别人重取了）就不动它。收回当下换代，不等新人来取，不另记次数。检查：续约和巡检并发跑，只成一个。
7. 对外动作带作业号做幂等键。代次号拦得住库里的写，拦不住已经发出去的请求。检查：同一作业做两遍，对方只记一笔。
8. 次数到上限转人工，收回时就判。进程停机的归还退掉这次，过期被收回的不退。检查：连续过期到上限后不再被取。
9. 处理器交出可中止的句柄（杀进程、断连接）。一个调用要跑很久的，只问「还能不能继续」停不下来。检查：停手时句柄被调用。
10. 续约正常不等于活在走。另设两个上限：单件总时长（超了记失败，换机器多半还是超），多久没进展（超了杀掉放回，计次）。叫停一个有效期还不返回的，不再续约。启动时声明最长一件活要多久，超过总时长上限就报错。长任务（几小时）：总时长上限按实测最长一件留出余地（如 1.5 到 2 倍）；无进展上限只看两次进展之间最长隔多久，不跟着总时长放大。检查：处理器挂住不报进展，到点被换掉；声明时长超过上限起不来。
11. 停机：先停取；等一段排空时间；到点还没完的杀掉，处理器返回了才归还。杀不掉的不归还，留给过期。长任务不等它做完，到排空时限就中止并归还。检查：归还时没有线程还在做这条。

### 骨架

示意，Java 21。第一块是表这一侧（接口和内存实现）。两块合编后用内存表跑过 32 个检查（认领 500 轮；收回分别和续约、交结果、记失败、归还并发各 1000 轮；停机和取作业 200 轮；`Lease.stop` 写读对撞 2 万轮；续约挂住、没进展、超总时长、叫停不返回、续约或中止句柄抛错、丢回应重发、长任务停机中止归还、启动检查各分支）。另按「和另一页合着用」改过 `fail` 分支跑了 4 种处理器表现。没跑到：规则 2 的库时钟、规则 7 的对方去重、真数据库和真进程的杀停。

<!-- skel -->
```java
import java.time.*; import java.util.*;

enum State { READY, RUNNING, DONE, MANUAL }
enum Outcome { APPLIED, ALREADY_DONE, FENCED }
record Job(String id, State state, String owner, long epoch, Instant expiresAt, Instant notBefore, int attempts, String result) {}
record Claim(String jobId, String owner, long epoch) {}
interface JobStore {
    Optional<Claim> claim(String owner, Duration ttl);
    boolean renew(Claim c, Duration ttl);
    Outcome submit(Claim c, String result);
    Outcome fail(Claim c);
    Outcome release(Claim c, boolean refund, Duration delay, int max);
    List<String> reclaim(int max);
}
/** 上线换成一张表：每个方法是一个事务，if 里的条件写进 UPDATE 的 WHERE，now 取库的时间。 */
class MemoryJobStore implements JobStore {
    final Map<String, Job> rows = new LinkedHashMap<>();
    final List<String> rejected = new ArrayList<>();
    synchronized void add(String id) { rows.putIfAbsent(id, new Job(id, State.READY, null, 0, null, Instant.MIN, 0, null)); }
    // 规则 1、2、8：SELECT ... WHERE state='READY' AND not_before<=now FOR UPDATE SKIP LOCKED；同一条写里 epoch+1、attempts+1
    public synchronized Optional<Claim> claim(String owner, Duration ttl) {
        Instant now = Instant.now();
        for (Job j : rows.values()) if (j.state() == State.READY && !j.notBefore().isAfter(now)) {
            rows.put(j.id(), new Job(j.id(), State.RUNNING, owner, j.epoch() + 1, now.plus(ttl), j.notBefore(), j.attempts() + 1, null));
            return Optional.of(new Claim(j.id(), owner, j.epoch() + 1));
        }
        return Optional.empty();
    }
    private Job held(Claim c) {
        Job j = rows.get(c.jobId());
        if (j != null && j.state() == State.RUNNING && j.epoch() == c.epoch() && c.owner().equals(j.owner())) return j;
        rejected.add("拒收 " + c + " 当前=" + j);
        return null;
    }
    private void put(Job j, State s, String owner, long epoch, Instant expires, Instant notBefore, int attempts, String result) {
        rows.put(j.id(), new Job(j.id(), s, owner, epoch, expires, notBefore, attempts, result));
    }
    public synchronized boolean renew(Claim c, Duration ttl) {
        Job j = held(c);
        if (j != null) put(j, j.state(), j.owner(), j.epoch(), Instant.now().plus(ttl), j.notBefore(), j.attempts(), null);
        return j != null;
    }
    // 规则 5：交结果、记失败、归还都带持有者和代次
    public synchronized Outcome submit(Claim c, String result) {
        Job d = rows.get(c.jobId());
        if (d != null && d.state() == State.DONE && d.epoch() == c.epoch() && result.equals(d.result())) return Outcome.ALREADY_DONE;
        Job j = held(c);
        if (j == null) return Outcome.FENCED;
        put(j, State.DONE, j.owner(), j.epoch(), null, j.notBefore(), j.attempts(), result);
        return Outcome.APPLIED;
    }
    public synchronized Outcome fail(Claim c) {
        Job j = held(c);
        if (j == null) return Outcome.FENCED;
        put(j, State.MANUAL, null, j.epoch() + 1, null, j.notBefore(), j.attempts(), null);
        return Outcome.APPLIED;
    }
    // 规则 8、9：归还也换代；refund 为真时退掉认领时记的那一次
    public synchronized Outcome release(Claim c, boolean refund, Duration delay, int max) {
        Job j = held(c);
        if (j == null) return Outcome.FENCED;
        takeBack(j, j.attempts() - (refund ? 1 : 0), delay, max);
        return Outcome.APPLIED;
    }
    // 规则 6：条件是「仍在 RUNNING 且已过期」，续上的不动；收回当下换代，不另记次数
    public synchronized List<String> reclaim(int max) {
        List<String> manual = new ArrayList<>();
        for (Job j : List.copyOf(rows.values())) if (j.state() == State.RUNNING && j.expiresAt().isBefore(Instant.now())) {
            takeBack(j, j.attempts(), Duration.ZERO, max);
            if (j.attempts() >= max) manual.add(j.id());
        }
        return manual;
    }
    private void takeBack(Job j, int attempts, Duration delay, int max) {
        put(j, attempts >= max ? State.MANUAL : State.READY, null, j.epoch() + 1, null, Instant.now().plus(delay), attempts, null);
    }
}
```

下面是接着上一块的另一个文件，放在同一个包里；它加了时间配置、执行器和装配。

<!-- skel+ -->
```java
import java.time.*; import java.util.*; import java.util.concurrent.*; import java.util.concurrent.locks.LockSupport;

enum Stop { LOST, STALLED, TOO_LONG, SHUTDOWN }
record Timing(Duration ttl, Duration renewEvery, int tolerated, Duration margin, Duration callTimeout,
              Duration stallLimit, Duration maxRun, Duration longestJob, Duration drain, Duration poll, int maxAttempts) {
    Timing {   // 规则 3、10：几个时间要算得拢；声明的最长一件活不能超过总时长上限
        if (renewEvery.toMillis() < 1 || tolerated < 0 || callTimeout.compareTo(renewEvery) >= 0
                || renewEvery.multipliedBy(tolerated + 1L).plus(margin).compareTo(ttl) > 0
                || margin.isNegative() || poll.toMillis() < 1 || stallLimit.toMillis() < 1
                || stallLimit.compareTo(maxRun) > 0 || longestJob.compareTo(maxRun) > 0 || maxAttempts < 1)
            throw new IllegalStateException("时间参数配不拢");
    }
}
interface Work { Claim claim(); boolean canContinue(); void progressed(); void onStop(Runnable kill); }
interface Handler { String run(Work work) throws Exception; }   // 被叫停后抛异常或返回 null
final class Lease implements Work {
    private final Claim claim; private final Timing t; private final long started = System.nanoTime();
    volatile long renewed, progress, stopped; volatile boolean lost; volatile Stop stop; private Runnable kill;
    Lease(Claim claim, Timing t, long sent) { this.claim = claim; this.t = t; renewed = sent; progress = started; }
    public Claim claim() { return claim; }   public void progressed() { progress = System.nanoTime(); }
    public synchronized void onStop(Runnable k) { kill = k; if (stop != null) kill(); }
    synchronized void stop(Stop why) { if (stop == null) { stopped = System.nanoTime(); stop = why; if (kill != null) kill(); } }
    private void kill() {   // 一个句柄出错，不能挡住别的活的续约、检查和停机
        try { kill.run(); } catch (RuntimeException e) { System.err.println("中止出错 " + claim.jobId() + " " + e); }
    }
    public boolean canContinue() {
        long now = System.nanoTime();
        // 规则 4：按自己的单调时钟判断；判过丢了就不再复活
        if (lost || now - renewed >= t.ttl().minus(t.margin()).toNanos()) { lost = true; stop(Stop.LOST); }
        // 规则 10：续约正常也要停：总时长到顶，或太久没有进展
        else if (now - started >= t.maxRun().toNanos()) stop(Stop.TOO_LONG);
        else if (now - progress >= t.stallLimit().toNanos()) stop(Stop.STALLED);
        return stop == null;
    }
}
final class JobRunner implements AutoCloseable {
    private final JobStore store; private final Handler handler; private final Timing t;
    private final String me = UUID.randomUUID().toString();
    private final Set<Lease> held = ConcurrentHashMap.newKeySet();
    private final ScheduledExecutorService timers = Executors.newScheduledThreadPool(4);
    private final ExecutorService workers = Executors.newFixedThreadPool(4);
    private boolean stopping;
    JobRunner(JobStore store, Handler handler, Timing t) { this.store = store; this.handler = handler; this.t = t; }
    void start() {
        every(t.renewEvery(), this::renewAll);
        every(t.poll(), () -> held.forEach(Lease::canContinue));   // 规则 4：停手检查独立走，不靠续约返回
        every(t.poll(), () -> store.reclaim(t.maxAttempts()).forEach(id -> System.out.println("转人工 " + id)));
        every(t.poll(), this::acquire);
    }
    private void every(Duration d, Runnable r) {
        timers.scheduleWithFixedDelay(() -> {
            try { r.run(); } catch (RuntimeException e) { System.err.println("本轮失败：" + e); }
        }, 0, d.toMillis(), TimeUnit.MILLISECONDS);
    }
    private synchronized void acquire() {
        while (!stopping && held.size() < 4) {
            long sent = System.nanoTime();
            Claim c = store.claim(me, t.ttl()).orElse(null);
            if (c == null) return;
            Lease l = new Lease(c, t, sent); held.add(l);
            workers.execute(() -> run(l));
        }
    }
    private void renewAll() {
        for (Lease l : held) {
            long sent = System.nanoTime();
            // 叫停一个有效期还没返回的，不再续，让它过期换机器
            if (!l.canContinue() && (l.lost || sent - l.stopped >= t.ttl().toNanos())) continue;
            try {   // 一条续约出错，别的照续
                if (store.renew(l.claim(), t.ttl())) l.renewed = sent; else { l.lost = true; l.stop(Stop.LOST); }
            } catch (RuntimeException e) { System.err.println("续约失败 " + l.claim().jobId() + " " + e); }
        }
    }
    private void run(Lease l) {
        try {
            String result = null;
            try { if (l.canContinue()) result = handler.run(l); }   // 规则 7：处理器拿作业号当幂等键
            catch (Exception e) { System.err.println("处理出错 " + l.claim().jobId() + " " + e); }
            l.canContinue(); if (l.lost) return;                                     // 规则 4、5：结果丢掉
            while (result != null && !l.lost) {                     // 结果不明：带原号原结果重发
                try { store.submit(l.claim(), result); return; }
                catch (RuntimeException e) { LockSupport.parkNanos(t.poll().toNanos()); l.canContinue(); }
            }
            if (result != null) return;
            // 规则 9、11：走到这里处理器已经返回，才归还
            if (l.stop == Stop.SHUTDOWN) store.release(l.claim(), true, Duration.ZERO, t.maxAttempts());
            else if (l.stop == Stop.STALLED) store.release(l.claim(), false, Duration.ZERO, t.maxAttempts());
            else store.fail(l.claim());
        } finally { held.remove(l); }                               // Error 穿出去时不写库，等过期
    }
    @Override
    public void close() throws InterruptedException {
        synchronized (this) { stopping = true; }                    // 规则 11：先停取
        workers.shutdown();
        if (!workers.awaitTermination(t.drain().toMillis(), TimeUnit.MILLISECONDS)) {
            held.forEach(l -> l.stop(Stop.SHUTDOWN));               // 等不起的杀掉
            workers.awaitTermination(t.drain().toMillis(), TimeUnit.MILLISECONDS);
        }
        timers.shutdownNow();                                       // 仍没返回的不归还，留给过期
    }
}
class PayoutApp {
    static void serve(JobStore store) throws Exception {   // 装配：store 换成数据库实现
        Timing t = new Timing(Duration.ofSeconds(30), Duration.ofSeconds(8), 2, Duration.ofSeconds(5), Duration.ofSeconds(3),
                Duration.ofMinutes(5), Duration.ofHours(1), Duration.ofMinutes(30), Duration.ofSeconds(20), Duration.ofSeconds(1), 3);
        try (JobRunner runner = new JobRunner(store, w -> {
            if (!w.canContinue()) return null;
            System.out.println("打款，幂等键=" + w.claim().jobId());
            return "paid";
        }, t)) {
            runner.start();
            Thread.currentThread().join();
        }
    }
}
```

几个时间的示意值：有效期 30 秒、续约 8 秒、余量 5 秒、单次时限 3 秒。无进展上限按「两次进展之间最长多久」的几倍定，处理器报不出进展的就让它等于总时长上限。最长一件活按 30 分钟配。排空时间按部署工具给的停机宽限定，不按任务时长定。

### 和另一页合着用

机器自己抢活、旧机器晚到要拒：以本页骨架为底，它已经带了 [S56](S56-result-only-from-current-holder.md) 规则 1、2、3、5（发号、号随活带到底、写带号、拒收记一条），返回值同名（`APPLIED`、`ALREADY_DONE`、`FENCED`）。另从那一页取：规则 4（回给调用方的是专门的「已收回」）、规则 6（不重试、不换号）、规则 9（产物写到库外怎么隔离：路径带作业号和 `claim().epoch()`，交结果时把这条路径写进库）。

再加「同一张单子同时只跑一个」：照 [S48 的合用一节](../x13/S48-exclusive-lock-per-instance.md)。失败要隔一会儿自动重试、用完进死信：照 [S46](../x7/S46-dead-letter-and-move-back.md)。几页合着用时，次数什么时候记听 S46 规则 1：认领时加一；占不到并发名额退掉；过期被收回不退也不再加。

接自动重试时改 `JobRunner.run` 末尾的 `else store.fail(l.claim())` 分支（骨架缺省仍是直接转人工）：
- 处理器抛异常或返回 `null`（此时 `l.stop == null`）：改调 `store.release(l.claim(), false, 下次延迟, t.maxAttempts())`。
- 这一句就是记失败、定下次时间、放回：次数认领时已加，不退也不再加；到上限才转 `MANUAL`。
- 超总时长（`TOO_LONG`）仍走 `fail`。延迟要按次数递增时，让 `claim` 把次数带在 `Claim` 上。

### 边界情况

- 空输入或 null：没有可取的行就空转一轮。处理器返回 `null` 且没被叫停，按失败转人工。
- 重复或重入：同一作业可能做两遍（收回后旧持有者的外部请求已发出），靠幂等键。
- 并发：认领、续约、交结果、归还、收回都是同一行的条件写，先改到的算数。取作业和停机互斥。本地判过丢了，迟到的续约不能让它复活。
- 失败或超时后结果不明：处理器抛异常转 `MANUAL`；抛 `Error` 不写库，等过期收回。交结果抛异常带原号原结果重发，已写进的得 `ALREADY_DONE`。归还、记失败抛异常没有重发，等过期。
- 数量或时间上限：同时最多 4 件。骨架扫全表，上线要分页并按过期时刻建索引。`rejected` 只增不清。只有收回时到上限会打印转人工，归还时到上限的要靠监控 `MANUAL` 行。`callTimeout` 只做启动检查，数据库实现要真的给每次调用设上。
- 中止句柄：要立即返回（它在停手检查的线程上调，卡住会拖住别的活），抛错只打印；活刚交完又赶上一次续约时，会多记一条拒收并调一次句柄，所以活干完以后再调也要无害。
- 长时间运行：续约撑着，两道上限兜底。规则 9 靠处理器配合：没登记句柄又不问 `canContinue` 的，停不下来，只能等不再续约后换机器。

### 和规格卡不一样的地方

- 框架取走以后不续约，靠把时长配得够长。规格卡要续约。**听规格卡**，照骨架续。作业最长执行时间能说死、并且时长大于它时，才可以不续，但规则 5 照做。框架不比这两个数；走不续约的写法要自己在启动时检查「有效期 > 最长执行时间 + 余量」，本页骨架走续约，没写这个检查。
- 框架靠作业行版本号让后提交的事务回滚。自己写时**听规格卡**：写结果处明确比对持有者和代次，见 [S56](../../../shapes/S56-generation-fencing.md)。
- 框架过期放回不扣重试次数。规格卡 S37 没有要求计次。**这里照本页**（认领时记，和 S46 一致）：否则一跑就把进程弄死的作业会一直换机器。
- 规则 10、11 的两道上限和杀掉再归还是本页加的，规格卡没有。**这里照本页**：续约线程活着、干活线程卡住时，没有别的东西会发现。
