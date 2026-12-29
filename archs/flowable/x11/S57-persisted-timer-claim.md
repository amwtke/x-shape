# 定时作业落库：到点认领，做完排下一次（AcquireTimerJobsRunnable）

[← 返回](README.md) · [规格卡](../../../shapes/S57-schedule-trigger.md) · 实例 [`Z27-07`](cases/Z27-07.md)，部分；[`Z27-06`](cases/Z27-06.md)，部分；[`Z19-10`](cases/Z19-10.md)，部分；[`Z20-04`](cases/Z20-04.md)，部分；[`Z01-08`](cases/Z01-08.md)，部分；[`Z20-05`](cases/Z20-05.md)，部分

## 什么时候照它写

没人发请求，到点就要做，做完还有下一次，部署了多台机器但只许一台做。比如「每天凌晨 2 点跑对账」「每月 1 号生成账单」。一次性的到点（30 分钟未支付关单）不用本页，看 [S36](../../../shapes/S36-request-deadline.md)。

这个框架只做到规格卡的一部分：错过了几次不计数；错过和重叠的办法不能声明；运行没有键，也不带计划时刻；时区取机器的。所以「照着写」按规格卡写。

## 框架固定的流程

整条链：算出下一次时刻落库 → 取作业线程到点取走，写上持有者和锁的过期时刻 → 挪成可执行作业 → 执行 → 执行成功后在同一个事务里排下一次。

**1. 登记。** 流程定义里写了定时开始事件的，部署时生成一条定时器作业，到期时间落库。同一个流程 key 旧版本还在定时器表里的定时启动会先撤掉。
<!-- src: modules/flowable-engine/src/main/java/org/flowable/engine/impl/bpmn/deployer/TimerManager.java:77-81 -->
```java
                            TimerJobEntity timerJob = TimerUtil.createTimerEntityForTimerEventDefinition(timerEventDefinition, startEvent,
                                    false, processDefinition, TimerStartEventJobHandler.TYPE, TimerEventHandler.createConfiguration(startEvent.getId(),
                                            timerEventDefinition.getEndDate(), timerEventDefinition.getCalendarName()));

                            timers.add(timerJob);
```

**2. 认领。** 取到点且没锁的定时器（一次最多 512 条，查询不按时刻排序），在同一个事务里写上持有者和过期时刻。两台机器抢同一条，行版本号对不上的那台抛乐观锁异常，整批回滚。锁缺省 1 小时。
<!-- src: modules/flowable-job-service/src/main/java/org/flowable/job/service/impl/cmd/AcquireTimerJobsCmd.java:39-61 -->
```java
    public List<TimerJobEntity> execute(CommandContext commandContext) {
        JobServiceConfiguration jobServiceConfiguration = asyncExecutor.getJobServiceConfiguration();
        List<String> enabledCategories = jobServiceConfiguration.getEnabledJobCategories();
        List<TimerJobEntity> timerJobs = jobServiceConfiguration.getTimerJobEntityManager()
            .findJobsToExecute(enabledCategories, new Page(0, asyncExecutor.getMaxTimerJobsPerAcquisition()));

        for (TimerJobEntity job : timerJobs) {
            lockJob(commandContext, job, asyncExecutor.getTimerLockTimeInMillis(), jobServiceConfiguration);
        }

        return timerJobs;
    }

    protected void lockJob(CommandContext commandContext, TimerJobEntity job, int lockTimeInMillis, JobServiceConfiguration jobServiceConfiguration) {

        // This will use the regular updates flush in the DbSqlSession
        // This will trigger an optimistic locking exception when two concurrent executors
        // try to lock, as the revision will not match.

        GregorianCalendar jobExpirationTime = calculateLockExpirationTime(lockTimeInMillis, jobServiceConfiguration);
        job.setLockOwner(asyncExecutor.getLockOwner());
        job.setLockExpirationTime(jobExpirationTime.getTime());
    }
```

**3. 挪表。** 插一条可执行作业，删掉定时器行。挪失败就解锁。
<!-- src: modules/flowable-job-service/src/main/java/org/flowable/job/service/impl/asyncexecutor/DefaultJobManager.java:132-139 -->
```java
        JobEntity executableJob = createExecutableJobFromOtherJob(timerJob);
        boolean insertSuccessful = jobServiceConfiguration.getJobEntityManager().insertJobEntity(executableJob);
        if (insertSuccessful) {
            jobServiceConfiguration.getTimerJobEntityManager().delete(timerJob);
            triggerExecutorIfNeeded(executableJob);
            return executableJob;
        }
        return null;
```

**4. 执行，然后排下一次。** 执行前按 id 重取作业，没了就不做。超过结束时间的直接删。处理器跑完、删掉作业行，才算下一次并插新的定时器行，全在一个事务里。
<!-- src: modules/flowable-job-service/src/main/java/org/flowable/job/service/impl/asyncexecutor/DefaultJobManager.java:520-535 -->
```java
        if (timerEntity.getDuedate() != null && !isValidTime(timerEntity, timerEntity.getDuedate(), variableScope)) {
            if (LOGGER.isDebugEnabled()) {
                LOGGER.debug("Timer {} fired. but the dueDate is after the endDate.  Deleting timer.", timerEntity.getId());
            }
            jobServiceConfiguration.getJobEntityManager().delete(timerEntity);
            return;
        }

        executeJobHandler(timerEntity);
        jobServiceConfiguration.getJobEntityManager().delete(timerEntity);

        if (LOGGER.isDebugEnabled()) {
            LOGGER.debug("Timer {} fired. Deleting timer.", timerEntity.getId());
        }

        jobServiceConfiguration.getTimerJobScheduler().rescheduleTimerJobAfterExecution(timerEntity, variableScope);
```

**下一次怎么算。** cron 取「现在」之后的第一个点。所以停机错过的、执行期间过掉的点，都不再补，也不记数。
<!-- src: modules/flowable-engine-common/src/main/java/org/flowable/common/engine/impl/calendar/CycleBusinessCalendar.java:31-36 -->
```java
            if (duedateDescription != null && duedateDescription.startsWith("R")) {
                return new DurationHelper(duedateDescription, maxIterations, clockReader).getDateAfter();
            } else {
                CronExpression ce = new CronExpression(duedateDescription, clockReader);
                return ce.getTimeAfter(clockReader.getCurrentTime());
            }
```

`R` 开头的周期从起点沿原节拍往后找。不限次数的直接落到将来，只触发一次。限次数的（如 `R5/...`）停机后可能接连补触发，最多补剩下的次数。

**失败和宕机。**

- 执行抛异常：事务回滚。缺省还有次数时挪回定时器表，到期时间在原值上加 10 秒。缺省共 3 次。
- 次数用完进死信表。下一次只在成功路径上排，所以**这条周期链就此停住**，后面的周期点都不再有，要人工把死信移回。
<!-- src: modules/flowable-engine/src/main/java/org/flowable/engine/impl/cmd/JobRetryCmd.java:102-115 -->
```java
            if (job.getRetries() <= 1 || isUnrecoverableException()) {
                newJobEntity = jobService.moveJobToDeadLetterJob(job);
            } else {
                newJobEntity = timerJobService.moveJobToTimerJob(job);
            }

            newJobEntity.setRetries(job.getRetries() - 1);
            if (job.getDuedate() == null || JobEntity.JOB_TYPE_MESSAGE.equals(job.getJobType())) {
                // add wait time for failed async job
                newJobEntity.setDuedate(calculateDueDate(commandContext, processEngineConfig.getAsyncFailedJobWaitTime(), null));
            } else {
                // add default wait time for failed job
                newJobEntity.setDuedate(calculateDueDate(commandContext, processEngineConfig.getDefaultFailedJobWaitTime(), job.getDuedate()));
            }
```

- 机器死了：复位线程（缺省每分钟）把过期的锁清掉，别的机器重做。锁不续。处理超过锁期时也会被别人拿去做；旧的那次最后删行时版本号对不上，库里的写回滚，已经发出去的对外调用收不回（后半句是推断）。

## 实现者写什么

- 在流程的开始事件上写定时定义，时间日期、时长、周期三选一。每天 2 点写周期 `0 0 2 * * ?`，每月 1 号 3 点写 `0 0 3 1 * ?`。到点启动一个新流程实例，对账逻辑放在流程里的服务任务上。
- 打开异步执行器（`asyncExecutorActivate`：引擎自身缺省关，Spring Boot starter 缺省开）。
- 上一个实例没做完，到点照样启动新实例。流程定义挂起时照常续排，只是本次忽略，只记一条 debug 日志。
- 计划时刻不传给流程。账期要自己想办法带进去。
- `ManagementService.rescheduleTimeCycleJob` 一类改期方法按旧作业所在的执行重建定时器：删旧行插新行，返回新 id；旧作业已经挪到可执行表时返回 `null`。定时启动事件的作业没有执行，重建出来的作业不带流程定义 id，而到点启动要靠它找定义。本页这种要改时刻的，改流程定义重新部署。
- 框架自带的历史清理也走这套：上一批删除还在进行时，本次直接返回，不记数。

## 写错了谁来拦

- 三种时间定义一个都没写，或算不出到期时间：抛 `FlowableException`。cron 写错在解析时抛。
- 两台机器抢同一条：行版本号挡住。
- 错过、重叠、时区、运行键：没有地方声明，也没有检查。处理器跑得比周期长，中间的点跳过，不报错。

## 照着写

### 规则

1. 下一次计划时刻落库。时区写在任务声明里，不取机器缺省。检查：重启后下一次时刻还在；换机器时区，计划时刻不变。
2. 推进下一次时刻是一步条件更新（版本和旧时刻都没变才改），和登记运行记录同一事务。检查：两台同时扫，一个计划时刻只有一条运行记录。
3. 错过阈值、错过办法、重叠办法、重试、运行键逐项写明，缺了装配时抛。错过几个点要交给处理函数或记下。检查：少填一项启动失败；停机三天再起，错过次数不为空。
4. 先推进再执行，成败和耗时都不影响有没有下一次。失败隔一段再试，次数和间隔声明；用完记 `FAILED` 并告警，下一个周期点照排。检查：处理函数每次都抛，两次尝试之间有间隔，下个周期照样有运行记录。
5. 业务日期取计划时刻，运行键含它。本库的写：键和业务同一事务。对外调用：键交给对方去重，成功后才记进度。一次运行给很多对象各做一件，键细到「运行键:对象号」，接手后跳过已记的。检查：做到一半杀掉，接手后对方没有重复生效，也没有漏的对象。
6. 扫描和执行分开线程。同一任务的运行不并发，待跑的有上限，跳过、并掉、顶掉的留记录。检查：让一次运行跨过两个周期点，按重叠办法处置，不算「错过」。
7. 运行认领带租期，长任务按批续租；写结果时比对代次。被叫停或超时就抛异常，不能正常返回（正常返回就记完成）。续租间隔不超过租期的三分之一，单次对外调用时限小于租期减续租间隔，启动时校验。检查：杀掉执行者，租期后别人接手，旧的醒来写不进去；做到一半叫停，这一次不是 `DONE`；三个数配不拢启动失败。
8. 改期时版本加一、重算下一次，没开跑的旧记录作废。检查：改期后旧时刻不执行。

### 两个声明项的取值

| 声明项 | 取值 | 什么时候选 |
|---|---|---|
| 错过了 | `COALESCE` 只做最近一个点；`CATCH_UP` 逐个补；`SKIP` 晚过阈值的丢掉 | 只要最新；账期一个不能漏（配 `QUEUE`）；过时就没用 |
| 撞上上一次 | `SKIP` 跳过这次；`KEEP_ONE` 只留一个最新的待跑；`QUEUE` 排队；`REPLACE` 请旧的停，退出后开新的 | 下次还会全量做；做完补一轮就够；每期都要做；旧结果已经没用 |

业务问「停机没赶上的那次补不补」：每一期都要补（月账单、逐日对账）选 `CATCH_UP`，配 `QUEUE`；只要最近一期（周报）选 `COALESCE`；过了点就不发选 `SKIP`。`SKIP` 只丢晚过阈值的，晚得不到阈值的照做。

### 骨架

示意（Java 21）。两块作为同一个包里的两个文件已编译，用内存实现跑过 141 项检查（两线程同时认领 500 轮、错过三次按三种办法各跑、做到一半被叫停、顶掉、接手、杀掉、三个时间数的边界等），这次没有重跑改期、退避间隔和启动时其余的声明校验；`main` 里的定时线程、夏令时、真实数据库和网关没有跑。对账选逐日补（一天都不能漏），出账单用月份当账期。

<!-- skel -->
```java
import java.time.*; import java.util.*;
import java.util.concurrent.*; import java.util.function.*;
enum Misfire { CATCH_UP, COALESCE, SKIP }  enum Overlap { SKIP, KEEP_ONE, QUEUE, REPLACE }
// 规则 4：试几次、首次隔多久（逐次翻倍）、最长隔多久
record Retry(int max, Duration first, Duration cap) {
    Retry { if (max < 1 || first.isZero() || first.isNegative() || cap.compareTo(first) < 0) throw new IllegalArgumentException("重试"); }
    Duration after(int attempts) { Duration d = first.multipliedBy(1L << Math.min(attempts - 1, 20)); return d.compareTo(cap) < 0 ? d : cap; } }
// until：在跑的是租期，待跑的是最早重试时刻
record Run(String key, String job, Instant plannedAt, int missed, String state, String owner, int epoch, Instant until, int attempts) {
    Run to(String s, String o, int e, Instant u, int a) { return new Run(key, job, plannedAt, missed, s, o, e, u, a); }
    Run end(String s) { return to(s, owner, epoch, null, attempts); }  boolean busy() { return state.equals("RUNNING") || state.equals("STOPPING"); } }
record Row(Instant next, int version) {}
record Ctx(String key, LocalDate bizDate, int missed, BooleanSupplier keepAlive) {}  class Stopped extends RuntimeException {}  // 规则 7：叫停、超时抛异常，不能正常返回
// 规则 1：时区是声明项；规则 3：没有缺省，缺了抛
record Job(String name, ZoneId zone, UnaryOperator<ZonedDateTime> nextPoint, Duration threshold, Misfire misfire, int catchUpMax,
           Overlap overlap, int queueMax, Retry retry, Function<LocalDate, String> runKey,
           Duration lease, Duration renewEvery, Duration callTimeout, Consumer<Ctx> handler) {
    Job {
        for (Object o : new Object[] {name, zone, nextPoint, threshold, misfire, overlap, retry, runKey, lease, renewEvery, callTimeout, handler}) Objects.requireNonNull(o);
        if (!renewEvery.isPositive() || !callTimeout.isPositive() || renewEvery.multipliedBy(3).compareTo(lease) > 0  // 规则 7
                || callTimeout.compareTo(lease.minus(renewEvery)) >= 0) throw new IllegalArgumentException("续租间隔、租期、调用时限配不拢");
        if (overlap == Overlap.QUEUE && queueMax < 1 || misfire == Misfire.CATCH_UP && (overlap != Overlap.QUEUE || catchUpMax < 1 || queueMax < catchUpMax))
            throw new IllegalArgumentException("排队要有队长；逐次补要配排队，队长不小于补跑上限");
    }
    Instant after(Instant t) { return nextPoint.apply(t.atZone(zone)).toInstant(); }
    void checkKeys(Instant now) {  // 规则 5：相邻两个计划时刻撞键，后一个会被悄悄丢掉
        Function<Instant, String> k = t -> runKey.apply(LocalDate.ofInstant(t, zone)); Instant a = after(now);
        if (k.apply(a).equals(k.apply(after(a)))) throw new IllegalArgumentException("运行键分不开相邻两个计划时刻"); } }
class Store {  // 上线换成两张表（任务表、运行表，运行键唯一）。每个方法一个事务。
    final Map<String, Row> rows = new HashMap<>(); final Map<String, Run> runs = new LinkedHashMap<>();
    synchronized void register(Job j, Instant now) { j.checkKeys(now); rows.putIfAbsent(j.name(), new Row(j.after(now), 0)); }  // 规则 1：已有的不覆盖
    synchronized Row row(String job) { return rows.get(job); }
    private List<Run> open(Job j) { return runs.values().stream().filter(x -> x.job().equals(j.name()) && (x.busy() || x.state().equals("PENDING"))).toList(); }
    private long pending(Job j) { return open(j).stream().filter(x -> !x.busy()).count(); }
    synchronized boolean advance(Job j, Row seen, Instant next, List<Run> add) {  // 规则 2：条件更新和插运行记录同一事务
        if (!rows.get(j.name()).equals(seen)) return false;
        if (j.misfire() == Misfire.CATCH_UP && pending(j) + add.size() > j.queueMax())  // 规则 3：账期不丢，不推进
            throw new IllegalStateException(j.name() + " 排队放不下，停下等人");
        rows.put(j.name(), new Row(next, seen.version()));
        for (Run r : add) {
            if (runs.containsKey(r.key())) continue;
            if (r.state().equals("PENDING")) switch (j.overlap()) {  // 规则 6
                case SKIP -> { if (!open(j).isEmpty()) r = r.end("SKIPPED_OVERLAP"); }
                case QUEUE -> { if (pending(j) >= j.queueMax()) r = r.end("SKIPPED_OVERLAP"); }
                case KEEP_ONE -> { for (Run o : open(j)) if (!o.busy() && o.attempts() == 0) runs.put(o.key(), o.end("MERGED")); }
                case REPLACE -> { for (Run o : open(j)) runs.put(o.key(), o.busy() ? o.to("STOPPING", o.owner(), o.epoch(), o.until(), o.attempts()) : o.end("REPLACED")); }
            }
            runs.put(r.key(), r);
        }  return true; }
    synchronized Run claim(Job j, String me, Instant now) {
        for (Run r : open(j)) {
            if (r.until() != null && r.until().isAfter(now)) return null;  // 规则 6：有人在跑；规则 4：没到重试时刻，后面的也不越过
            if (r.state().equals("STOPPING")) runs.put(r.key(), r.end("REPLACED"));  // 请停过的不重跑
            else if (r.attempts() >= j.retry().max()) { runs.put(r.key(), r.end("FAILED")); System.err.println("告警 次数用完 " + r.key()); }
            else {  // 规则 7：过期的接手，代次加一
                Run mine = r.to("RUNNING", me, r.epoch() + 1, now.plus(j.lease()), r.attempts() + 1);
                runs.put(r.key(), mine); return mine;
            }
        }  return null; }
    synchronized boolean write(Run mine, String state, Instant until) {
        Run cur = runs.get(mine.key());
        if (cur == null || cur.epoch() != mine.epoch() || !cur.busy()) return false;  // 规则 7：代次不对就写不进
        boolean stop = cur.state().equals("STOPPING"), renew = state.equals("RUNNING");
        if (stop) state = renew ? "STOPPING" : "REPLACED";  // 规则 6：被顶掉的续得上租，但要它停
        runs.put(cur.key(), cur.to(state, cur.owner(), cur.epoch(), until, cur.attempts())); return !stop; }
    synchronized void reschedule(Job j, Instant now) {  // 规则 8：j 是新的声明
        j.checkKeys(now); int v = rows.get(j.name()).version() + 1;
        rows.put(j.name(), new Row(j.after(now), v));
        for (Run r : open(j)) if (!r.busy() && r.attempts() == 0) {  // 没开跑过的作废：记录留着，运行键让出来
            runs.remove(r.key()); runs.put(r.key() + "@v" + v, new Run(r.key() + "@v" + v, r.job(), r.plannedAt(), r.missed(), "VOIDED", null, 0, null, 0));
        } } }
class Scheduler { private final Store store; private final String me = UUID.randomUUID().toString(); Scheduler(Store store) { this.store = store; }
    void fire(Job j, Instant now) {  // 扫描线程：只登记，不执行
        Row row = store.row(j.name()); List<Instant> due = new ArrayList<>(); Instant t = row.next();
        for (; !t.isAfter(now); t = j.after(t)) due.add(t);  if (due.isEmpty()) return;
        int late = (int) due.stream().filter(p -> Duration.between(p, now).compareTo(j.threshold()) > 0).count();
        if (j.misfire() == Misfire.CATCH_UP && due.size() > j.catchUpMax())
            throw new IllegalStateException(j.name() + " 积了 " + due.size() + " 个点，停下等人");  // 规则 3：不推进，不丢账期
        List<Run> add = new ArrayList<>();
        for (int i = 0; i < due.size(); i++) {
            boolean drop = j.misfire() == Misfire.SKIP && i < late || j.misfire() == Misfire.COALESCE && i < due.size() - 1;
            String key = j.name() + ":" + j.runKey().apply(LocalDate.ofInstant(due.get(i), j.zone()));  // 规则 5
            add.add(new Run(key, j.name(), due.get(i), late, drop ? "DROPPED_MISFIRE" : "PENDING", null, 0, null, 0));  // 规则 3：次数交出去，丢的留记录
        }
        store.advance(j, row, t, add);  // 规则 4：先推进，执行在后
    }
    void work(Job j, Supplier<Instant> clock) {  // 执行线程
        for (Run r; (r = store.claim(j, me, clock.get())) != null; ) {
            Run mine = r; Ctx ctx = new Ctx(mine.key(), LocalDate.ofInstant(mine.plannedAt(), j.zone()), mine.missed(),  // 规则 5
                    () -> store.write(mine, "RUNNING", clock.get().plus(j.lease())));                      // 规则 7
            try { j.handler().accept(ctx); store.write(mine, "DONE", null); }
            catch (RuntimeException e) {  // 规则 4：隔一段再试；下一个周期点早已排好
                boolean more = mine.attempts() < j.retry().max();
                Instant at = more ? clock.get().plus(j.retry().after(mine.attempts())) : null;
                if (store.write(mine, more ? "PENDING" : "FAILED", at) && !more) System.err.println("告警 " + mine.key() + " " + e);
            } } } }
class Ledger {  // 只管本库的写：上线换成唯一索引，插键和记账同一事务。对外调用不能用它
    private final Set<String> posted = new HashSet<>();
    synchronized void once(String key, Runnable localWrite) {
        if (!posted.add(key)) return;
        try { localWrite.run(); } catch (RuntimeException e) { posted.remove(key); throw e; }  // 替身的回滚
    } }
class Billing {
    static void every(ScheduledExecutorService pool, Runnable step) {  // 抛出去定时线程就停了，接住
        pool.scheduleWithFixedDelay(() -> { try { step.run(); } catch (Throwable e) { System.err.println("告警 " + e); } }, 0, 10, TimeUnit.SECONDS); }
    public static void main(String[] args) {
        ZoneId zone = ZoneId.of("Asia/Shanghai"); Ledger ledger = new Ledger(); Store store = new Store(); Scheduler scheduler = new Scheduler(store);
        Retry retry = new Retry(5, Duration.ofMinutes(1), Duration.ofMinutes(30)); Duration lease = Duration.ofMinutes(5), beat = Duration.ofMinutes(1), call = Duration.ofSeconds(10);
        Job recon = new Job("recon", zone, t -> { var x = t.with(LocalTime.of(2, 0)); return x.isAfter(t) ? x : x.plusDays(1); },
                Duration.ofHours(1), Misfire.CATCH_UP, 7, Overlap.QUEUE, 14, retry, LocalDate::toString, lease, beat, call,
                c -> { if (!c.keepAlive().getAsBoolean()) throw new Stopped(); ledger.once(c.key(), () -> System.out.println("对账 " + c.bizDate())); });  // 规则 5、7
        Job bill = new Job("bill", zone, t -> { var x = t.withDayOfMonth(1).with(LocalTime.of(3, 0)); return x.isAfter(t) ? x : x.plusMonths(1); },
                Duration.ofHours(1), Misfire.CATCH_UP, 3, Overlap.QUEUE, 6, retry, d -> YearMonth.from(d).toString(), lease, beat, call,
                c -> ledger.once(c.key(), () -> System.out.println("出账单 " + YearMonth.from(c.bizDate()))));
        if (recon.name().equals(bill.name())) throw new IllegalStateException("任务重名");
        var scanner = Executors.newSingleThreadScheduledExecutor();  // 规则 6：扫描单独一个线程
        for (Job j : List.of(recon, bill)) { store.register(j, Instant.now());
            every(scanner, () -> scheduler.fire(j, Instant.now()));
            every(Executors.newSingleThreadScheduledExecutor(), () -> scheduler.work(j, Instant::now));  // 每个任务自己的执行线程
        } } }
```

一次运行要给很多对象各做一件时（每月给每个客户出一张账单，账单由外部系统开），接着第一块写下面这个文件，放在同一个包里。它加了账单网关接口 `BillingGateway`、进度记录 `Progress` 和处理函数 `MonthlyBills`。用法：第一块 `Billing.main` 里 `bill` 的处理函数换成 `new MonthlyBills(名单, 网关, new Progress())`，别的不换。进度逐个对象记，接手和重试都从「还没记的」接着做，对象多时不靠一个整体的键。

<!-- skel+ -->
```java
import java.time.*;
import java.util.*;
import java.util.function.*;
/** 对方按幂等键去重：同一键再调一次只生效一次；调用自带超时，不超过声明的 callTimeout。 */
interface BillingGateway { void issue(String idempotencyKey, String customerId, YearMonth month); }
/** 上线换成进度表，(运行键, 对象号) 唯一。 */
class Progress {
    private final Map<String, Set<String>> done = new HashMap<>();
    synchronized Set<String> done(String runKey) { return new HashSet<>(done.getOrDefault(runKey, Set.of())); }
    synchronized void mark(String runKey, String id) { done.computeIfAbsent(runKey, k -> new HashSet<>()).add(id); }
}
class MonthlyBills implements Consumer<Ctx> {
    private final Function<YearMonth, List<String>> customersOf;  // 按账期取名单，重跑时取到的是同一批
    private final BillingGateway gateway; private final Progress progress;
    MonthlyBills(Function<YearMonth, List<String>> customersOf, BillingGateway gateway, Progress progress) {
        this.customersOf = customersOf; this.gateway = gateway; this.progress = progress;
    }
    public void accept(Ctx c) {
        YearMonth month = YearMonth.from(c.bizDate());
        Set<String> done = progress.done(c.key());
        List<String> failed = new ArrayList<>();
        for (String id : customersOf.apply(month)) {
            if (done.contains(id)) continue;
            if (!c.keepAlive().getAsBoolean()) throw new Stopped();  // 规则 7：被接手或被顶掉，停手；不正常返回
            try {
                gateway.issue(c.key() + ":" + id, id, month);   // 规则 5：键细到对象
                progress.mark(c.key(), id);                     // 规则 5：成功后才记；两步之间中断，重发靠对方去重
            } catch (RuntimeException e) { failed.add(id); }    // 一个失败不挡别人
        }
        if (!failed.isEmpty()) throw new IllegalStateException(failed.size() + " 个没出成，如 " + failed.get(0));  // 规则 4：整次按重试再来，只做剩下的
    }
}
```

对方不能按键去重的，重发会重复生效：调之前先查对方做没做过；查不了就停下转人工。骨架没有这一步。名单大到一次装不下、要按位置分批续做的，看 [S53 按批记位置](../../spring-batch/x15/S53-checkpoint-per-chunk.md)。

### 边界情况

- 空输入或 null：声明缺项在构造时抛。没到点的扫描什么也不做；名单为空直接记完成。
- 重复或重入：运行键相同只插一条（后撞上的那条不另留记录）。运行键只从日期算，一天不止一个计划时刻的任务这副骨架不支持（要把时刻放进 `runKey` 的入参）；登记和改期时只查下一对相邻时刻，撞键就抛。本库的写按键挡第二次，对外调用靠对方按键去重。
- 并发：两台同时推进，只有一台条件更新成功；运行认领同一时刻只给一个。上一次没跑完下一次到点：扫描线程照常登记，按重叠办法处置。`REPLACE` 靠处理函数看 `keepAlive`，它返回 `false` 之前新的不开；旧的不续租、租期过了才会被越过。
- 失败或超时后结果不明：按 `Retry` 退避，用完记 `FAILED` 并打一行告警，下一个计划时刻照常；执行者反复死掉也算次数。等重试时同一任务后面的运行也等着；`SKIP` 下这期间到的点记 `SKIPPED_OVERLAP`，重试总时长要远小于周期。中断办法固定为重跑。单次总时限没有处理，业务里要限，超了要抛异常。
- 数量或时间上限：补跑超过上限、逐次补排队放不下时抛、不推进，下一轮还会抛，要人改上限或改期；扫描线程只打告警。其他任务排队超限记 `SKIPPED_OVERLAP`。
- 改期：没开跑过的记录记 `VOIDED` 并让出运行键；重试中的仍会重试。旧时间表上已到点、还没扫到的点随改期丢掉，不留记录。
- 停用：骨架没有处理。加法：任务行加停用列，`advance` 的条件和 `claim` 里一起核，在跑的靠 `keepAlive` 返回 `false` 停下。
- 长时间运行：处理函数每个对象或每批调一次 `keepAlive`，返回 `false` 就抛 `Stopped`；按批续的，两次 `keepAlive` 之间不超过声明的续租间隔；逐个对象续、中间只有一次对外调用的，最长是一次调用时限（启动时已校验小于租期减续租间隔）。运行记录和进度的清理没有处理。

### 和规格卡不一样的地方

下面几条业务代码都听规格卡。
- 次序：规格卡固定流程第 5 步是先推进下一次再派发。这个框架是执行成功才在同一事务里排下一次。行为上的结果：一次失败到底（进死信）以后后面的周期点都不再有；做得比周期长时中间的点被跳过。自己写的时候要定的事：失败这一次要不要拖住以后的；跳过的点要不要记、要不要补。
- 认领：框架带行版本号写持有者和过期时刻，这一步和卡一致；一批里有一条冲突就整批回滚。
- 错过和重叠：这个框架不能声明。cron 错过后只做一次且不记数；限次数的 `R` 周期停机后可能接连补触发；定时启动的上一个实例没做完照样开新的。
- 运行键、计划时刻、时区：这个框架都没有给业务代码（cron 按引擎时钟的时区算）。用它的定时启动时，流程里要自己算账期并按账期去重；晚跑时不能直接拿当天日期当账期。
- 运行记录、租期、中断办法：这个框架成功后删作业行，不另留运行记录；锁不续，过期后直接重做，不能声明放弃或先查证。要查「哪天跑没跑」、或重做会重复生效的，业务里自己记。
- 改期：这个框架靠删旧行插新行，没有时刻表版本号；定时启动事件改时刻走重新部署。

骨架相对规格卡还缺：单次时限、停用和删除、固定间隔、推进次序和中断办法的声明（固定为同一事务、重跑）、超限丢最早、第一个漏掉的时刻、其余数值关系的装配检查（只查了续租间隔、租期、调用时限），以及 cron 解析（这里用两个函数代替）。上线前要补。
