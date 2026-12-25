# 登记、运行、注销成对做（AbstractAutoServiceRegistration）

[← 返回](README.md) · [规格卡](../../../shapes/examples/P01-myluncher.md) · 实例 [`Z01-08`](../x10/cases/Z01-08.md)，部分 · [`Z29-01`](cases/Z29-01.md)，部分

## 什么时候照它写

服务要向外部系统报到（注册中心、支付网关的回调地址、调度中心的执行器），运行期间一直挂着，停机时撤掉。
业务例子：订单服务上线时向支付网关登记回调地址，停机时注销，免得回调打到已经关掉的实例上。
任务执行记录这类「开始记一笔、结束补写」也照它：建记录对应登记，补结束时间对应注销。
只关心什么时候才对外露面，看 [能接请求了才登记](../x10/S15-register-after-ready.md)。
别用：只是停机时要等在途请求做完，看 [X10 启停与健康](../x10/README.md)。没有对外登记时，不用这页。

## 框架固定的流程

什么时候触发 `start`（Web 服务器就绪、拿到端口）见 [能接请求了才登记](../x10/S15-register-after-ready.md)，本页只看成对的那部分。

`start` 里登记前后各有钩子，需要时再登记管理端口那一份，最后才把自己标成运行中。

<!-- src: spring-cloud-commons/spring-cloud-commons/src/main/java/org/springframework/cloud/client/serviceregistry/AbstractAutoServiceRegistration.java:150-169 -->
```java
if (!this.running.get()) {
	this.context.publishEvent(new InstancePreRegisteredEvent(this, getRegistration()));
	registrationLifecycles.forEach(
			registrationLifecycle -> registrationLifecycle.postProcessBeforeStartRegister(getRegistration()));
	register();
	this.registrationLifecycles.forEach(
			registrationLifecycle -> registrationLifecycle.postProcessAfterStartRegister(getRegistration()));
	if (shouldRegisterManagement()) {
		this.registrationManagementLifecycles
			.forEach(registrationManagementLifecycle -> registrationManagementLifecycle
				.postProcessBeforeStartRegisterManagement(getManagementRegistration()));
		this.registerManagement();
		registrationManagementLifecycles
			.forEach(registrationManagementLifecycle -> registrationManagementLifecycle
				.postProcessAfterStartRegisterManagement(getManagementRegistration()));

	}
	this.context.publishEvent(new InstanceRegisteredEvent<>(this, getConfiguration()));
	this.running.compareAndSet(false, true);
}
```

整套登记做完（标成运行中）的实例，销毁时走成对的另一半：CAS 保证只做一次，按和登记相同的次序注销（主端口在前、管理端口在后，不是倒序），顺利走完再关掉注册客户端。这里不等在途请求。

<!-- src: spring-cloud-commons/spring-cloud-commons/src/main/java/org/springframework/cloud/client/serviceregistry/AbstractAutoServiceRegistration.java:292-311 -->
```java
public void stop() {
	if (this.getRunning().compareAndSet(true, false) && isEnabled()) {

		this.registrationLifecycles.forEach(
				registrationLifecycle -> registrationLifecycle.postProcessBeforeStopRegister(getRegistration()));
		deregister();
		this.registrationLifecycles.forEach(
				registrationLifecycle -> registrationLifecycle.postProcessAfterStopRegister(getRegistration()));
		if (shouldRegisterManagement()) {
			this.registrationManagementLifecycles
				.forEach(registrationManagementLifecycle -> registrationManagementLifecycle
					.postProcessBeforeStopRegisterManagement(getManagementRegistration()));
			deregisterManagement();
			this.registrationManagementLifecycles
				.forEach(registrationManagementLifecycle -> registrationManagementLifecycle
					.postProcessAfterStopRegisterManagement(getManagementRegistration()));
		}
		this.serviceRegistry.close();
	}
}
```

同一形状的另一个例子是任务执行记录（`Z29-01`）：容器启动时建一条，停止时（或应用就绪、启动失败时）补结束时间和退出码，只补一次。

<!-- src: spring-cloud-task/spring-cloud-task-core/src/main/java/org/springframework/cloud/task/listener/TaskLifecycleListener.java:409-418 -->
```java
@Override
public void start() {
	doTaskStart();
	this.started = true;
}

@Override
public void stop() {
	this.doTaskEnd();
}
```

开始监听器抛错时，先把记录补上结束再抛出。

<!-- src: spring-cloud-task/spring-cloud-task-core/src/main/java/org/springframework/cloud/task/listener/TaskLifecycleListener.java:302-307 -->
```java
catch (Throwable t) {
	// This scenario will result in a context that was not startup.
	this.applicationFailedException = t;
	this.doTaskEnd();
	throw t;
}
```

## 实现者写什么

子类交出登记信息和开关，钩子可选。具体怎么登记在注册实现里。Consul 的做法：调代理登记，再把 TTL 心跳挂上；注销时先摘心跳，再注销。

<!-- src: spring-cloud-consul/spring-cloud-consul-discovery/src/main/java/org/springframework/cloud/consul/serviceregistry/ConsulServiceRegistry.java:62-80 -->
```java
public void register(ConsulRegistration reg) {
	log.info("Registering service with consul: " + reg.getService());
	try {
		this.client.agentServiceRegister(this.properties.getAclToken(), reg.getService());
	}
	catch (RuntimeException e) {
		if (this.properties.isFailFast()) {
			log.error("Error registering service with consul: " + reg.getService(), e);
			ReflectionUtils.rethrowRuntimeException(e);
		}
		log.warn("Failfast is false. Error registering service with consul: " + reg.getService(), e);
	}

	NewService service = reg.getService();
	if (this.heartbeatProperties.isEnabled() && this.ttlScheduler != null && service.getCheck() != null
			&& service.getCheck().getTtl() != null) {
		this.ttlScheduler.add(service);
	}
}
```

<!-- src: spring-cloud-consul/spring-cloud-consul-discovery/src/main/java/org/springframework/cloud/consul/serviceregistry/ConsulServiceRegistry.java:83-91 -->
```java
public void deregister(ConsulRegistration reg) {
	if (this.ttlScheduler != null) {
		this.ttlScheduler.remove(reg.getInstanceId());
	}
	if (log.isInfoEnabled()) {
		log.info("Deregistering service with consul: " + reg.getInstanceId());
	}
	this.client.agentServiceDeregister(reg.getInstanceId(), this.properties.getAclToken());
}
```

## 写错了谁来拦

框架的坑：

- `isEnabled()` 为假时什么都不做，只有一条 debug 日志。服务正常起来，只是别人发现不了它。
- Consul 的登记失败按 `failFast` 决定：缺省 `true`，抛出；设成 `false` 只记警告，应用照常运行但没登记上。
- 另有一个同名开关管「容器里没有自动登记组件时要不要启动失败」，缺省 `false`。两个别混。
- 注销以后，调用方本地缓存里可能还有这个实例，请求还会来一阵（推断）。

## 照着写

### 规则

1. 本地能接请求以后才对外登记。检查：登记调用在服务器启动之后。
2. 发出登记请求之前先记「可能已登记」，此后任何失败都走注销。检查：登记超时抛错，注销仍被调用。
3. 实例号稳定且唯一，登记、续约、注销用同一个；接口要保证重复登记是覆盖、注销不存在的算成功。检查：注销两次不报错（不在骨架里）。
4. 登记带期限，靠续约保活。检查：进程被强杀后，对方到期自己删掉。
5. 停机顺序：停续约并限时等在跑的那次结束 → 注销 → 等对方缓存过期 → 等在途请求 → 关服务。检查：关服务发生在缓存过期时长之后。
6. 停机只做一次，每一步单独 `try`。检查：注销抛错时服务照样关。
7. 登记失败怎么办要显式选：必需的就让启动失败；可选的记下来，由续约任务补登记。检查：代码里没有只记日志就当成功的分支。

### 骨架

示意，已编译，未运行（Java 21）。

<!-- skel -->
```java
import java.time.Duration;
import java.util.Objects;
import java.util.concurrent.*;

interface CallbackServer { void start(); void awaitIdle(Duration max); void stop(); }
interface Gateway {
    // 重复登记是覆盖，注销不存在的实例算成功
    void register(String instanceId, String url, Duration lease);
    void deregister(String instanceId);
}
enum OnRegisterFailure { FAIL_STARTUP, RETRY_IN_BACKGROUND }

final class CallbackMembership {
    private static final System.Logger LOG = System.getLogger("membership");
    private final CallbackServer server;
    private final Gateway gateway;
    private final String instanceId;
    private final String url;
    private final Duration lease;
    private final Duration propagate;              // 对方刷新地址缓存的周期，再留余量
    private final OnRegisterFailure onFailure;
    private final ScheduledExecutorService renewer = Executors.newSingleThreadScheduledExecutor();
    private boolean maybeRegistered;
    private boolean started;
    private boolean stopped;

    CallbackMembership(CallbackServer server, Gateway gateway, String instanceId, String url,
                       Duration lease, Duration propagate, OnRegisterFailure onFailure) {
        if (instanceId == null || instanceId.isBlank()) throw new IllegalArgumentException("实例号为空");
        if (lease.toMillis() < 3000) throw new IllegalArgumentException("期限太短");
        this.server = server;
        this.gateway = gateway;
        this.instanceId = instanceId;
        this.url = url;
        this.lease = lease;
        this.propagate = Objects.requireNonNull(propagate);
        this.onFailure = onFailure;
    }

    synchronized void start() {
        if (stopped) throw new IllegalStateException("停机后不能再启动");
        if (started) return;
        try {
            server.start();                        // 规则 1：先能接活
            try {
                register();
            } catch (RuntimeException e) {
                // 规则 7：显式选
                if (onFailure == OnRegisterFailure.FAIL_STARTUP) throw e;
                LOG.log(System.Logger.Level.WARNING, "登记失败，稍后补登记", e);
            }
            long period = lease.toMillis() / 3;    // 规则 4：期限内至少续两次
            renewer.scheduleWithFixedDelay(this::renew, period, period, TimeUnit.MILLISECONDS);
            started = true;
        } catch (RuntimeException | Error e) {
            try {
                stop();
            } catch (RuntimeException | Error cleanup) {
                e.addSuppressed(cleanup);
            }
            throw e;
        }
    }

    private void register() {
        maybeRegistered = true;                    // 规则 2：先记再发
        gateway.register(instanceId, url, lease);
    }

    private void renew() {
        try {
            register();                            // 重复登记即续约，也顺带补登记
        } catch (RuntimeException | Error e) {     // 漏出去会让定时任务从此不再跑
            LOG.log(System.Logger.Level.WARNING, "续约失败", e);
        }
    }

    // 规则 6：只做一次
    synchronized void stop() {
        if (stopped) return;
        stopped = true;
        // 规则 5：停续约，注销，等缓存过期，等空闲，关服务
        step("停续约", this::stopRenewing);
        if (maybeRegistered) step("注销", () -> gateway.deregister(instanceId));
        step("等对方缓存过期", () -> pause(propagate));
        step("等在途请求", () -> server.awaitIdle(Duration.ofSeconds(20)));
        step("关服务", server::stop);
    }

    private static void pause(Duration time) {
        try { Thread.sleep(time); } catch (InterruptedException e) { Thread.currentThread().interrupt(); }
    }

    private void stopRenewing() {
        renewer.shutdownNow();
        try {
            if (!renewer.awaitTermination(10, TimeUnit.SECONDS)) LOG.log(System.Logger.Level.ERROR, "续约线程未退出");
        } catch (InterruptedException e) { Thread.currentThread().interrupt(); }
    }

    private void step(String name, Runnable action) {
        try { action.run(); }
        catch (RuntimeException | Error e) {
            LOG.log(System.Logger.Level.ERROR, name + "失败", e);
        }
    }
}

final class OrderApp {
    static CallbackMembership boot(CallbackServer server, Gateway gateway, String host) {
        var membership = new CallbackMembership(server, gateway, "order-" + host,
                "https://" + host + "/pay/callback", Duration.ofSeconds(30), Duration.ofSeconds(10),
                OnRegisterFailure.FAIL_STARTUP);
        membership.start();
        Runtime.getRuntime().addShutdownHook(new Thread(membership::stop));
        return membership;
    }
}
```

### 边界情况

- 空输入或 null：实例号空、期限过短在构造时报错。
- 重复或重入：`start`、`stop` 各只生效一次。
- 并发：`renew` 不加锁，停机先等续约线程退出再注销。网关客户端必须设超时，否则续约会卡住停机。
- 失败或超时后结果不明：按「可能已登记」处理，注销一次。
- 数量或时间上限：停机总时长（等续约最多 10 秒，加缓存过期，加在途最多 20 秒，再加注销本身）要短于发布平台的宽限期；骨架没有检查。
- 续约没退出：10 秒后照样往下注销，迟到的续约可能把记录写回去，只能靠期限过期收掉。
- 长时间运行：续约任务自己接住异常，不会因为一次失败就停掉。

### 和规格卡不一样的地方

- 框架是一个方法里写死的步骤，前后留钩子，不是步骤清单。照本页。
- 框架靠销毁回调触发注销，本身不含排空。业务代码按规则 5 自己补。
- 规格卡不讲撤销。这里的成对动作按 [S08](../../../shapes/S08-reversible-step-ladder.md) 听规格卡：失败要把做过的撤掉。
