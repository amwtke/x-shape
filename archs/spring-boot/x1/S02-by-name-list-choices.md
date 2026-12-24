# 配置里写名字来选，写错列出可选值（StructuredLogFormatterFactory）

[← 返回](README.md) · [规格卡](../../../shapes/S02-registry-match-table.md) · 实例 [`Z04-13`](cases/Z04-13.md)、[`Z25-11`](cases/Z25-11.md)，贴合 · [直接看「照着写」](#照着写)

## 什么时候照它写

用哪一个由部署配置或命令行写名字决定：常用的几个有短名，特殊的直接写类名。
业务例子：订单系统夜间批处理，配置 `settle.job=refund-sweep` 选跑哪个任务；某客户的定制任务写全限定类名。
什么时候别用：键来自请求数据（渠道编码、单据类型）时，改用 [键重复即拒绝](../../spring/x1/S02-sub-protocol-handler.md)，那里不许按类名造对象。

## 框架固定的流程

先按短名查，查不到当类名造，还不行就抛错，报错里列出短名。

<!-- src: core/spring-boot/src/main/java/org/springframework/boot/logging/structured/StructuredLogFormatterFactory.java:115-124 -->
```java
	public StructuredLogFormatter<E> get(String format) {
		StructuredLogFormatter<E> formatter = this.commonFormatters.get(this.instantiator, format);
		formatter = (formatter != null) ? formatter : getUsingClassName(format);
		if (formatter != null) {
			return formatter;
		}
		throw new IllegalArgumentException(
				"Unknown format '%s'. Values can be a valid fully-qualified class name or one of the common formats: %s"
					.formatted(format, this.commonFormatters.getCommonNames()));
	}
```

短名比较不分大小写。

<!-- src: core/spring-boot/src/main/java/org/springframework/boot/logging/structured/CommonStructuredLogFormat.java:57-64 -->
```java
	static @Nullable CommonStructuredLogFormat forId(String id) {
		for (CommonStructuredLogFormat candidate : values()) {
			if (candidate.getId().equalsIgnoreCase(id)) {
				return candidate;
			}
		}
		return null;
	}
```

类名这条路：找不到类返回空（于是走到上面的报错），其他造对象的失败照样抛。

<!-- src: core/spring-boot/src/main/java/org/springframework/boot/logging/structured/StructuredLogFormatterFactory.java:43-48 -->
```java
	private static final FailureHandler failureHandler = (type, implementationName, failure) -> {
		if (!(failure instanceof ClassNotFoundException)) {
			throw new IllegalArgumentException(
					"Unable to instantiate " + implementationName + " [" + type.getName() + "]", failure);
		}
	};
```

造出来之后再查是不是这个接口、类型参数对不对。

<!-- src: core/spring-boot/src/main/java/org/springframework/boot/logging/structured/StructuredLogFormatterFactory.java:127-144 -->
```java
	private @Nullable StructuredLogFormatter<E> getUsingClassName(String className) {
		Object formatter = this.instantiator.instantiate(className);
		if (formatter != null) {
			Assert.state(formatter instanceof StructuredLogFormatter,
					() -> "'%s' is not a StructuredLogFormatter".formatted(className));
			checkTypeArgument(formatter);
		}
		return (StructuredLogFormatter<E>) formatter;
	}

	private void checkTypeArgument(Object formatter) {
		Class<?> typeArgument = GenericTypeResolver.resolveTypeArgument(formatter.getClass(),
				StructuredLogFormatter.class);
		Assert.state(this.logEventType.equals(typeArgument),
				() -> "Type argument of %s must be %s but was %s".formatted(formatter.getClass().getName(),
						this.logEventType.getName(), (typeArgument != null) ? typeArgument.getName() : "null"));

	}
```

批处理任务按名挑：有多个任务必须点名，点了名却找不到就启动失败。

<!-- src: module/spring-boot-batch/src/main/java/org/springframework/boot/batch/autoconfigure/JobLauncherApplicationRunner.java:87-94 -->
```java
	public void afterPropertiesSet() {
		Assert.state(this.jobs.size() <= 1 || StringUtils.hasText(this.jobName),
				"Job name must be specified in case of multiple jobs");
		if (StringUtils.hasText(this.jobName)) {
			Assert.state(isLocalJob(this.jobName) || isRegisteredJob(this.jobName),
					() -> "No job found with name '" + this.jobName + "'");
		}
	}
```

## 实现者写什么

日志格式：实现接口，把类名写进配置。批处理：声明任务，用 `spring.batch.job.name` 点名；本地任务按名字精确比较，分大小写。

<!-- src: module/spring-boot-batch/src/main/java/org/springframework/boot/batch/autoconfigure/JobLauncherApplicationRunner.java:155-165 -->
```java
	private void executeLocalJobs(JobParameters jobParameters) throws JobExecutionException {
		for (Job job : this.jobs) {
			if (StringUtils.hasText(this.jobName)) {
				if (!this.jobName.equals(job.getName())) {
					logger.debug(LogMessage.format("Skipped job: %s", job.getName()));
					continue;
				}
			}
			execute(job, jobParameters);
		}
	}
```

## 写错了谁来拦

- 格式名写错：装日志配置时抛错，列出三个短名。
- 任务名写错：启动时抛错，但**只说没找到，不列有哪些**。
- 只有一个任务、没点名：直接跑它；一个都没有则什么也不发生。
- 类名写错成别的类：**先执行了它的构造方法**，才发现接口不对。
- 短名与类名两条路的大小写规则不同：短名不分，类名分。

## 照着写

### 规则

1. 没写名字时：只有一个可选项就用它，否则报错并列全部；不挑第一个、不全跑。检查：两个任务不配置时启动失败。
2. 名字对不上时，报错列出全部短名，并说明也可以写全限定类名。检查：写错一个字母，异常里有完整清单。
3. 短名归一化后查表，两个实现归一到同一个名字时启动失败。检查：`Daily` 和 `daily` 两个登记起不来。
4. 类名这条路先确认类型（加载但不初始化、查接口），通过了才构造；类名只从部署配置来，不从请求来。检查：写 `java.lang.Thread`，它的构造方法没有执行。
5. 类找不到才报「未知名字」；类找到但构造失败，带原因抛出。检查：构造方法抛错时能看到原因。
6. 启动时解析一次，打出选中了谁、是短名还是类名；之后用同一个对象。检查：日志里有一行。
7. 任务执行抛错要让进程以非零码退出。检查：任务抛错时调度器看到失败。

### 骨架

示意，已编译；主路径、失败路径另写测试跑过（Java 21）。

<!-- skel -->
```java
import java.util.*;

interface SettleJob {
    String name();
    void run() throws Exception;
}

final class JobSelector {
    private final Map<String, SettleJob> byName;

    private final Orders orders;

    JobSelector(List<SettleJob> builtIn, Orders orders) {
        this.orders = orders;
        Map<String, SettleJob> building = new TreeMap<>();
        // 规则 3：归一化后重名启动失败
        for (SettleJob j : builtIn) {
            SettleJob old = building.putIfAbsent(norm(j.name()), j);
            if (old != null) throw new IllegalStateException("任务重名 " + j.name() + " 和 " + old.name());
        }
        byName = Collections.unmodifiableMap(building);
    }

    SettleJob select(String configured) {
        SettleJob job;
        String how;
        if (configured == null || configured.isBlank()) {
            // 规则 1
            if (byName.size() != 1) throw unknown("没有配置 settle.job");
            job = byName.values().iterator().next();
            how = "唯一任务";
        } else if ((job = byName.get(norm(configured))) != null) {
            how = "短名";
        } else {
            job = fromClassName(configured.strip());
            how = "类名";
        }
        // 规则 6
        System.getLogger("settle").log(System.Logger.Level.INFO,
                "选中任务 " + job.name() + "（" + how + "，" + job.getClass().getName() + "）");
        return job;
    }

    // 规则 4：configured 只能来自部署配置
    private SettleJob fromClassName(String className) {
        Class<?> type;
        try {
            type = Class.forName(className, false, Thread.currentThread().getContextClassLoader());
        } catch (ClassNotFoundException e) {
            throw unknown("不认识的任务 '" + className + "'");        // 规则 5
        } catch (LinkageError e) {
            throw new IllegalStateException("造不出任务 " + className, e);
        }
        if (!SettleJob.class.isAssignableFrom(type))
            throw new IllegalStateException(className + " 没有实现 SettleJob");
        try {
            var ctor = type.asSubclass(SettleJob.class).getDeclaredConstructor(Orders.class);
            ctor.setAccessible(true);
            return ctor.newInstance(orders);
        } catch (ReflectiveOperationException | LinkageError e) {      // 静态初始化抛错是 Error
            // 规则 5：类在但造不出来，保留原因
            throw new IllegalStateException("造不出任务 " + className, e);
        }
    }

    // 规则 2
    private IllegalStateException unknown(String why) {
        return new IllegalStateException(why + "；可选短名 " + byName.keySet() + "，或写实现类的全限定名");
    }

    private static String norm(String s) { return s.strip().toLowerCase(Locale.ROOT); }
}

interface Orders {
    int closeUnpaid();
    int sweepRefunds();
}

final class DailySettle implements SettleJob {
    private final Orders orders;
    DailySettle(Orders orders) { this.orders = orders; }
    public String name() { return "daily"; }
    public void run() { System.out.println("关闭超时订单 " + orders.closeUnpaid()); }
}

final class RefundSweep implements SettleJob {
    private final Orders orders;
    RefundSweep(Orders orders) { this.orders = orders; }
    public String name() { return "refund-sweep"; }
    public void run() { System.out.println("处理退款 " + orders.sweepRefunds()); }
}

final class BatchMain {
    /** 返回进程退出码；main 里用 System.exit 交给调度器。 */
    static int launch(Orders orders, Map<String, String> config) {
        JobSelector selector = new JobSelector(List.of(new DailySettle(orders), new RefundSweep(orders)), orders);
        SettleJob job = selector.select(config.get("settle.job"));    // 选错在任何业务动作之前就失败
        try {
            job.run();
            return 0;
        } catch (Throwable e) {              // Error 也要变成退出码
            // 规则 7
            if (e instanceof InterruptedException) Thread.currentThread().interrupt();
            System.getLogger("settle").log(System.Logger.Level.ERROR, "任务失败 " + job.name(), e);
            return 1;
        }
    }
}
```

### 边界情况

- 定制实现：用类名指定的类要有一个只收 `Orders` 的构造方法，依赖更多时改这里。
- 空输入或 null：按没配置处理（规则 1）；清单为空且没写类名时报错。
- 重复或重入：同一任务被调度器启动两次，骨架不管，任务自己要幂等或加库里的锁。
- 并发：选择只在启动时做一次，表只读。
- 失败：选错在启动时抛出，进程非零退出；任务中途失败返回 1，已做的部分靠任务自己可重跑。
- 数量或时间上限：任务时长由调度器限制，骨架没有处理。
- 长时间运行：一次进程跑一个任务，跑完退出。
- 秘密值：报错只带名字和类名，不带整份配置。

### 和规格卡不一样的地方

- 规格卡的键在登记时就都在表里；类名这条路是表外的。业务代码听规格卡为默认，只有「定制实现由部署方提供、配置可信」时照本页开类名这条路。
- 框架造出对象后才查接口。业务代码听本页：先查后造（规则 4）。
- 框架按名挑任务时报错不列清单。业务代码听本页（规则 2）。
