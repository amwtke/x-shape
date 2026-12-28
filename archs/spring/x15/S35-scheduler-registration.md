# 启动时把声明的定时任务补登记（SchedulerAccessor）

[← 返回](README.md) · [规格卡](../../../shapes/S35-desired-state-reconcile.md) · 实例 `Z06-21`，部分 · [直接看「照着写」](#照着写)

缺什么：只增和改，不删；只比「有没有」，不比内容；只在启动时跑一次。

## 什么时候照它写

代码或配置里写着「应该有哪些东西」，另一边是持久保存的现状。每次启动按声明补一遍，重启多少次结果都一样。

业务例子：启动时把声明的「每晚对账」「超时关单」两个定时任务登记进持久调度器。

别用的时候：要做的事只能「再做一次」（扣款、发短信），改用 [S33 意图日志与重放](../../../shapes/S33-intent-log-replay.md)。声明里删掉的项必须消失时，框架这套不够，要照本页末尾的骨架做完整对账。

## 框架固定的流程

顺序固定：先处理 XML 文件，再登记作业、日历、触发器。整段可以包在一个事务里。

<!-- src: spring-context-support/src/main/java/org/springframework/scheduling/quartz/SchedulerAccessor.java:203-227 -->
```java
// Register JobDetails.
if (this.jobDetails != null) {
	for (JobDetail jobDetail : this.jobDetails) {
		addJobToScheduler(jobDetail);
	}
}
else {
	// Create empty list for easier checks when registering triggers.
	this.jobDetails = new ArrayList<>();
}

// Register Calendars.
if (this.calendars != null) {
	for (String calendarName : this.calendars.keySet()) {
		Calendar calendar = this.calendars.get(calendarName);
		getScheduler().addCalendar(calendarName, calendar, true, true);
	}
}

// Register Triggers.
if (this.triggers != null) {
	for (Trigger trigger : this.triggers) {
		addTriggerToScheduler(trigger);
	}
}
```

作业的判断只有一句：覆盖开关打开，或者现状里没有，才写。

<!-- src: spring-context-support/src/main/java/org/springframework/scheduling/quartz/SchedulerAccessor.java:262-270 -->
```java
private boolean addJobToScheduler(JobDetail jobDetail) throws SchedulerException {
	if (this.overwriteExistingJobs || getScheduler().getJobDetail(jobDetail.getKey()) == null) {
		getScheduler().addJob(jobDetail, true);
		return true;
	}
	else {
		return false;
	}
}
```

触发器同理。已存在且开了覆盖，就重排：

<!-- src: spring-context-support/src/main/java/org/springframework/scheduling/quartz/SchedulerAccessor.java:280-295 -->
```java
private boolean addTriggerToScheduler(Trigger trigger) throws SchedulerException {
	boolean triggerExists = (getScheduler().getTrigger(trigger.getKey()) != null);
	if (triggerExists && !this.overwriteExistingJobs) {
		return false;
	}

	// Check if the Trigger is aware of an associated JobDetail.
	JobDetail jobDetail = (JobDetail) trigger.getJobDataMap().remove("jobDetail");
	if (triggerExists) {
		if (jobDetail != null && this.jobDetails != null &&
				!this.jobDetails.contains(jobDetail) && addJobToScheduler(jobDetail)) {
			this.jobDetails.add(jobDetail);
		}
		try {
			getScheduler().rescheduleJob(trigger.getKey(), trigger);
		}
```

多实例同时登记触发器可能撞车，撞上「已存在」就当正常：

<!-- src: spring-context-support/src/main/java/org/springframework/scheduling/quartz/SchedulerAccessor.java:314-321 -->
```java
catch (ObjectAlreadyExistsException ex) {
	if (logger.isDebugEnabled()) {
		logger.debug("Unexpectedly encountered existing trigger on job scheduling, assumably due to " +
				"cluster race condition: " + ex.getMessage() + " - can safely be ignored");
	}
	if (this.overwriteExistingJobs) {
		getScheduler().rescheduleJob(trigger.getKey(), trigger);
	}
```

## 实现者写什么

使用者给 `jobDetails`、`triggers`、`calendars` 几个属性。子类只实现 `getScheduler()`。
`CronTriggerFactoryBean` 把作业放进触发器的 `jobDetail` 数据项里，登记时框架取出并移除它。

## 写错了谁来拦

登记中的异常包成 `SchedulerException` 抛出，有事务就回滚（回滚本身失败时抛事务异常）。`SchedulerFactoryBean` 随后关掉调度器：

<!-- src: spring-context-support/src/main/java/org/springframework/scheduling/quartz/SchedulerFactoryBean.java:481-493 -->
```java
try {
	registerListeners();
	registerJobsAndTriggers();
}
catch (Exception ex) {
	try {
		this.scheduler.shutdown(true);
	}
	catch (Exception ex2) {
		logger.debug("Scheduler shutdown exception after registration failure", ex2);
	}
	throw ex;
}
```

要当心的几处：

- **默认不覆盖。** 改了配置里的执行时间再发布，库里还是旧的，没有任何提示。这里说的是用属性声明的项；XML 文件交给 Quartz 自己的处理器，框架的覆盖开关不传给它（同一文件 194-201 行），它怎么覆盖、删除要查 Quartz（未核实）。
- **删掉声明不会删任务。** 旧任务照常触发。
- **日历总是覆盖**，不受覆盖开关管（同一文件 218 行的 `addCalendar(..., true, true)`）。
- 一项抛错，后面的项都不再登记。没配事务管理器时，已登记的会留下。
- 只按键名判断存在。改了任务的键名，等于新增一个，旧的还在。

## 照着写

### 规则

1. 每个任务有固定不变的键名；清单在启动时查：不为空、键不重复、处理器存在。检查：任一违反，启动失败。
2. 启动和周期触发都只调同一个 `sync`，任务库只有它写。检查：全库没有第二处调增、改、删。
3. 先读现状，比内容，只处理差项。检查：连跑两次，第二次零写入。
4. 声明说了算：内容不同就改写，本应用名下而声明里没有的删掉，别的应用名下的不碰。检查：改执行时间、删声明后各跑一次，库里跟着变。
5. 同一应用的同步串行（多实例用共享的锁），发布序号更旧的实例不许写。检查：新版本对过账后，旧实例再触发，零写入。
6. 一项失败不挡其他项；重试有上限，用完告警；启动时还有失败就让启动失败。检查：让一个任务写入总失败，其余照常写入并收到一次告警。
7. 新增撞上「已存在」就改写，不算失败。检查：预先放进同键任务再跑，没有报错。
8. 不记步骤号和进度，中断后整个重跑。检查：任务库里没有这类字段。

### 骨架

示意，已编译，未运行（Java 21）。

<!-- skel -->
```java
import java.util.*;
import java.util.concurrent.*;
import java.util.function.*;

// 只放声明管得着的字段；暂停状态、上次执行时间不放进来，改写时才不会被冲掉
record JobSpec(String key, String cron, String handler) {}
final class AlreadyExistsException extends RuntimeException {}

interface JobStore {
    // 跨实例的互斥锁，如数据库行锁。等超时拿不到就抛异常，不能没跑 body 就正常返回
    void withLock(String app, Runnable body);
    long release(String app);
    void saveRelease(String app, long release);
    Map<String, JobSpec> loadOwnedBy(String app);
    // 唯一键是 (app, key)。下面三个只动本应用的行，各自单独提交，
    // 不要并进拿锁的那个事务（否则一条语句失败会拖垮整批）；replace 一行没改到要抛异常
    void add(String app, JobSpec spec);
    void replace(String app, JobSpec spec);
    void delete(String app, String key);
}

final class JobReconciler {
    private static final int ATTEMPTS = 3;
    private static final System.Logger LOG = System.getLogger("jobs");
    private final String app;
    private final long release;   // 打包时定下的发布序号（不能用启动时间），单调递增，回滚发布也要加大
    private final Map<String, JobSpec> desired = new LinkedHashMap<>();
    private final JobStore store;
    private final Consumer<String> alert;

    JobReconciler(String app, long release, List<JobSpec> specs, Set<String> handlers,
                  JobStore store, Consumer<String> alert) {
        // 规则 1：启动时查清单；空清单多半是配置没读到，放过去会删光任务
        if (specs.isEmpty()) throw new IllegalStateException("任务清单为空");
        for (JobSpec s : specs) {
            if (s.key().isBlank() || s.cron().isBlank() || !handlers.contains(s.handler()))
                throw new IllegalStateException("任务声明有错: " + s);
            if (desired.put(s.key(), s) != null)
                throw new IllegalStateException("任务键重复: " + s.key());
        }
        this.app = app;
        this.release = release;
        this.store = store;
        this.alert = alert;
    }

    // 规则 2：唯一的同步入口；返回没做成的键
    List<String> sync() {
        List<String> failed = new ArrayList<>();
        store.withLock(app, () -> {                  // 规则 5：串行
            long seen = store.release(app);
            if (seen > release) {                    // 规则 5：旧版本不写，但要留痕
                LOG.log(System.Logger.Level.INFO, "发布序号 " + release + " 旧于 " + seen + "，不同步");
                return;
            }
            if (seen < release) store.saveRelease(app, release);
            // 规则 8：不读任何进度，每次从现状重新算差
            Map<String, JobSpec> actual = store.loadOwnedBy(app);
            for (JobSpec want : desired.values()) {
                JobSpec have = actual.get(want.key());
                // 规则 3：一样就不写
                if (want.equals(have)) continue;
                // 规则 4：没有就加，不同就改
                attempt(want.key(), () -> {
                    if (have == null) addOrReplace(want);
                    else store.replace(app, want);
                }, failed);
            }
            // 规则 4：只删本应用名下、声明里没有的
            for (String key : actual.keySet())
                if (!desired.containsKey(key)) attempt(key, () -> store.delete(app, key), failed);
        });
        return failed;
    }

    private void addOrReplace(JobSpec want) {
        try {
            store.add(app, want);
        } catch (AlreadyExistsException e) {
            store.replace(app, want);                // 规则 7
        }
    }

    // 规则 6：单项隔离，有限次重试，用完告警
    private void attempt(String key, Runnable write, List<String> failed) {
        for (int i = 1; ; i++) {
            try {
                write.run();
                return;
            } catch (RuntimeException e) {
                if (i == ATTEMPTS) {
                    failed.add(key);
                    LOG.log(System.Logger.Level.ERROR, "任务同步失败 " + key, e);
                    try {
                        alert.accept("任务同步失败 " + key + ": " + e);
                    } catch (RuntimeException alertError) {  // 规则 6：告警出错也不能挡后面的项
                        LOG.log(System.Logger.Level.ERROR, "告警没发出去 " + key, alertError);
                    }
                    return;
                }
            }
        }
    }
}

// 装配和调用方：应用启动时、接流量之前调 start
final class SchedulingBootstrap {
    static void start(JobStore store, ScheduledExecutorService timer, long release) {
        JobReconciler jobs = new JobReconciler("order-service", release, List.of(
                new JobSpec("nightly-reconcile", "0 0 2 * * ?", "reconcile"),
                new JobSpec("close-timeout-orders", "0 */5 * * * ?", "closeOrders")),
                Set.of("reconcile", "closeOrders"), store, System.err::println);
        List<String> failed = jobs.sync();
        // 规则 6：启动时有失败就不要带病上线
        if (!failed.isEmpty()) throw new IllegalStateException("任务未登记: " + failed);
        timer.scheduleWithFixedDelay(() -> {         // 规则 2：周期兜底走同一个入口
            try {
                jobs.sync();
            } catch (RuntimeException e) {           // 不接住的话，定时器以后不再执行
                System.err.println("任务同步异常: " + e);
            }
        }, 10, 10, TimeUnit.MINUTES);
    }
}
```

### 边界情况

- 清单为空或字段为 null：启动失败。真要删光全部任务，另写一次性脚本。
- 重复执行：没有差就零写入，发布序号相同时序号也不重写。
- 两个不同的包用了同一个序号：会互相改来改去。每次发布必须换序号。
- 多实例同时启动：靠 `withLock` 串行。锁中途过期的话，规则 5 会失守：旧版本可能盖掉新版本。规则 7 只保证撞车不报错。要挡住，写入语句里也要带序号条件，骨架没有处理。
- 滚动发布：旧实例的序号小，什么都不做。
- 新版本启动失败：序号已经记下，任务可能改了一半，直接退回旧包不会改回去。要用更大的序号重新发布。
- 做到一半进程没了：不用恢复，下次触发重新算差。
- 写入超时、结果不明：重试。改写和删除要实现成重复调用结果不变；新增撞「已存在」走改写。
- 失败重试：骨架连续试 3 次，没有间隔；需要退避的自己在两次之间加等待。之后靠 10 分钟一次的周期兜底。
- 读现状本身失败：`sync` 抛异常。启动时让启动失败；周期触发记日志等下一次。
- 删掉一个正在执行的任务：骨架没有处理，任务库要保证删除只影响以后的触发。
- 任务数量很大：骨架一次读全部、持锁逐个写；几百个以内合适。

### 和规格卡不一样的地方

- 框架不删、不比内容，默认对已存在的作业和触发器什么都不做（日历照样覆盖）。业务代码听规格卡：比内容，删多余的。
- 框架只在启动时跑一次，失败就整段抛出，后面的项不再登记。业务代码听规格卡：加周期兜底和带封顶退避的重试。
- 规格卡现在要求按连续没对齐的时长告警（R9）、带封顶的退避、单次时限（硬规则 7）。框架和本页骨架都没有：骨架在一轮里连试 3 次、没有间隔，用完当场告警，没有告警时限，也没有整轮时限。业务代码听规格卡。
- 规格卡没讲滚动发布时新旧两份期望打架。发布序号是本页补的（推断，框架不涉及），这里照本页。
