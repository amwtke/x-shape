# 启动时把声明的定时任务补登记（SchedulerAccessor）

[← 返回](README.md) · [规格卡](../../../shapes/S35-desired-state-reconcile.md) · 实例 `Z06-21`，部分

缺什么：只增和改，不删；只比「有没有」，不比内容；只在启动时跑一次。

## 什么时候照它写

代码或配置里写着「应该有哪些东西」，另一边是持久保存的现状。每次启动按声明补一遍，重启多少次结果都一样。

业务例子：启动时把声明的「每晚对账」「超时关单」两个定时任务登记进持久调度器。

别用的时候：声明里删掉的项必须在现状里消失。这个写法不删，要用完整的对账（读出两边，算差，含删除）。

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

- **默认不覆盖。** 改了配置里的执行时间再发布，库里还是旧的，没有任何提示。
- **删掉声明不会删任务。** 旧任务照常触发。
- **日历总是覆盖**，不受覆盖开关管（同一文件 218 行的 `addCalendar(..., true, true)`）。
- 没配事务管理器时，登记到一半失败会留下一半。
- 只按键名判断存在。改了任务的键名，等于新增一个，旧的还在。

## 照着写

规则：

1. 每个任务有固定不变的键名。
2. 默认让声明说了算：内容不同就改写。需要保留人工改动的，单独写明。
3. 删除要显式做：本应用名下、声明里没有的键，删掉。
4. 撞上「已被别的实例登记」当成功处理，其它异常让启动失败。
5. 同一份代码连跑两次，第二次不产生任何写入。

示意，已编译，未运行（Java）：

<!-- stub: static class AlreadyExistsException extends RuntimeException {} -->
<!-- stub: interface JobStore { Map<String, JobSpec> loadOwnedByThisApp(); void add(JobSpec s); void replace(JobSpec s); void delete(String key); } -->

```text
record JobSpec(String key, String cron, String handler) {}

final class JobReconciler {
    void reconcile(List<JobSpec> desired, JobStore store) {
        Map<String, JobSpec> actual = store.loadOwnedByThisApp();
        for (JobSpec want : desired) {
            JobSpec have = actual.remove(want.key());
            if (have == null) {
                addIfAbsent(store, want);
            } else if (!have.equals(want)) {
                store.replace(want);
            }
        }
        actual.keySet().forEach(store::delete);   // 声明里没有的
    }

    private void addIfAbsent(JobStore store, JobSpec want) {
        try {
            store.add(want);
        } catch (AlreadyExistsException e) {
            store.replace(want);                  // 别的实例抢先了
        }
    }
}
```

滚动发布时新旧版本的声明不同，删除那一步会互相打架，要按版本把关（推断，框架不涉及）。

和规格卡不一样的地方：

- 没有删除，也不比内容；默认对已存在的作业和触发器什么都不做（日历照样覆盖）。
- 只在启动时跑一次，没有后续触发和兜底周期。
- 期望不另外保存，就是启动时读到的配置。
