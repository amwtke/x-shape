# 后台定时比对，变了才换（ConfigReloadUtil、ConfigWatch）

[← 返回](README.md) · [规格卡](../../../shapes/S40-validate-on-use.md) · 实例 [`Z18-06`](cases/Z18-06.md)、[`Z05-09`](cases/Z05-09.md)、[`Z08-02`](cases/Z08-02.md)、[`Z01-11`](cases/Z01-11.md)，部分 · [直接看「照着写」](#照着写)

## 什么时候照它写

源头不会通知你，每次使用前去比又太贵。后台定时去看一眼版本号或内容，变了才重新装载；请求路径只读内存里的那份。

业务例子：风控限额放在配置中心，服务每 30 秒看一次版本，变了整份换上。

别用的时候：旧一个周期会造成错账，照规格卡在使用时比。能通知你，照 [只记过期](S39-mark-stale.md)。

## 框架固定的流程

没有版本号时（Kubernetes 的轮询模式；缺省是事件监听模式）：定时重读全部，和内存里的逐项比内容。

<!-- src: spring-cloud-kubernetes/spring-cloud-kubernetes-commons/src/main/java/org/springframework/cloud/kubernetes/commons/config/reload/ConfigReloadUtil.java:154-167 -->
```java
	static boolean changed(List<? extends MapPropertySource> k8sSources, List<? extends MapPropertySource> appSources) {

		if (k8sSources.size() != appSources.size()) {
			if (LOG.isDebugEnabled()) {
				LOG.debug("k8s property sources size: " + k8sSources.size());
				k8sSources.forEach(item -> LOG.debug(item.toString()));

				LOG.debug("app property sources size: " + appSources.size());
				appSources.forEach(item -> LOG.debug(item.toString()));
			}
			LOG.warn(() -> "The current number of PropertySources does not match "
					+ "the ones loaded from Kubernetes - No reload will take place");
			return false;
		}
```

个数对不上只告警、不重载。比出有变化才执行重载：

<!-- src: spring-cloud-kubernetes/spring-cloud-kubernetes-commons/src/main/java/org/springframework/cloud/kubernetes/commons/config/reload/PollingConfigMapChangeDetector.java:83-89 -->
```java
	private void executeCycle() {
		boolean changedConfigMap = ConfigReloadUtil.reload(propertySourceLocator, environment, propertySourceClass);
		if (changedConfigMap) {
			LOG.info(() -> "Detected change in config maps");
			reloadProperties();
		}
	}
```

有状态令牌时：定时读环境属性里的 `config.client.state`，和本线程记下的旧值比，变了先记新值再刷新：

<!-- src: spring-cloud-config/spring-cloud-config-client/src/main/java/org/springframework/cloud/config/client/ConfigClientWatch.java:60-73 -->
```java
	@Scheduled(initialDelayString = "${spring.cloud.config.watch.initialDelay:180000}",
			fixedDelayString = "${spring.cloud.config.watch.delay:500}")
	public void watchConfigServer() {
		if (this.running.get()) {
			String newState = this.environment.getProperty("config.client.state");
			String oldState = ConfigClientStateHolder.getState();

			// only refresh if state has changed
			if (stateChanged(oldState, newState)) {
				ConfigClientStateHolder.setState(newState);
				this.refresher.refresh();
			}
		}
	}
```

- 自己写时装载成功了才记新值。
- 后端不给令牌时这个监视不会触发刷新，没有提示。
- Consul 那一家带着上次的版本号长轮询，某个上下文还没记过版本号时只记不发事件。还没完整跑完过一轮时查询出错，`failFast` 开着（缺省开）就抛异常、这一轮剩下的上下文不查；其余出错只记日志、下轮再来。

## 实现者写什么

框架内部已写好。使用者选轮询周期和刷新策略。自己写时给两样：取版本、取全量。

## 写错了谁来拦

基本没有人拦。监视停了或令牌缺失时，只是一直用旧值。

## 照着写

### 规则

1. 先取便宜的版本号，和已生效的不相等才取全量。检查：版本不变时不取全量。
2. 新内容装载成功后才记下新版本。检查：第一次装载抛错，下一轮同一版本会再试。
3. 版本在内容之前读，比较只用“不相等”。检查：读内容途中又改了，下一轮还能发现；回滚也能生效。
4. 启动时同步装第一版，失败就启动失败。检查：坏数据起不来。
5. 空内容或校验不过不换，保留旧值并告警。检查：源被清空，限额还在。
6. 轮询任务里接住所有异常。检查：抛错一次后下一轮照常执行。
7. 旧值超过最长时限就拒绝使用。检查：一直取不到，到点后下单被拒。
8. 上一轮没结束不开下一轮，状态放字段里、不放线程变量。检查：取数比周期长时不重叠。

### 骨架

示意，已编译，未运行（Java 21）。

<!-- skel -->
```java
import java.util.*;
import java.util.concurrent.*;

record Limits(Map<String, Long> perUserType) {}
interface LimitSource {                       // 两个方法都要自带超时
    String version();
    Limits fetch();
}

final class Watched implements AutoCloseable {
    private record State(String version, Limits limits, long checkedAt) {}
    private static final long MAX_STALE = 300_000;
    private final LimitSource source;
    private final ScheduledExecutorService poller = Executors.newSingleThreadScheduledExecutor();
    private volatile State state;                                      // 规则 8

    Watched(LimitSource source, long periodMillis) {
        this.source = source;
        String version = Objects.requireNonNull(source.version(), "源头没给版本号");   // 规则 3
        this.state = new State(version, checked(source.fetch()), System.currentTimeMillis());   // 规则 4
        poller.scheduleWithFixedDelay(this::poll, periodMillis, periodMillis, TimeUnit.MILLISECONDS);   // 规则 8
    }

    private static Limits checked(Limits next) {                       // 规则 5
        if (next == null || next.perUserType().isEmpty()
                || next.perUserType().values().stream().anyMatch(v -> v <= 0))
            throw new IllegalStateException("限额内容不合格");
        return new Limits(Map.copyOf(next.perUserType()));
    }

    void poll() {
        try {
            State old = state;
            String version = source.version();                         // 规则 1、规则 3：先读版本
            Objects.requireNonNull(version, "源头没给版本号");
            Limits limits = version.equals(old.version()) ? old.limits()   // 规则 1、规则 3
                    : checked(source.fetch());
            state = new State(version, limits, System.currentTimeMillis());   // 规则 2：装成功才记版本
        } catch (Throwable ex) {                                       // 规则 6、规则 5
            System.getLogger("limits").log(System.Logger.Level.ERROR, "比对失败，沿用旧限额", ex);
        }
    }

    Limits current() {
        State s = state;
        if (System.currentTimeMillis() - s.checkedAt() > MAX_STALE)    // 规则 7
            throw new IllegalStateException("限额太久没有核对成功");
        return s.limits();
    }

    @Override public void close() { poller.shutdownNow(); }
}

/** 装配和调用方。 */
final class OrderCheck {
    private final Watched limits;
    OrderCheck(LimitSource configCenter) { limits = new Watched(configCenter, 30_000); }

    boolean allowed(String userType, long amount) {
        if (userType == null) return false;
        Long max = limits.current().perUserType().get(userType);
        return max != null && amount <= max;                           // 没配的类型拒绝
    }
}
```

### 边界情况

- 空输入或 null：版本为 null、内容为空都当失败；用户类型为 null 或没配的拒绝。
- 重复或重入：版本相同只更新核对时间。
- 并发：只有一个轮询线程写，读方拿整个 `State`。
- 失败或超时：沿用旧值，超过 5 分钟拒绝。取数卡死会让轮询停住，时限到了同样拒绝。
- 数量或时间上限：周期 30 秒，最长旧 5 分钟。
- 长时间运行：停机调 `close`。多实例各自轮询，可能短时间不一致。
- 源头没有版本号时：`version()` 返回内容摘要。

### 和规格卡不一样的地方

- 规格卡在使用时比版本。这里在后台比，最多旧一个周期。能接受时听本页；价格、权限扣款听规格卡。
- 框架没有“最长旧多久”这一项。听规格卡 R8：取不到版本时用旧值还是报错要写明，用旧值的还要有最长可用时长。本页先用旧值，超过 5 分钟报错。
- 骨架把核对时刻记在装载完成之后。规格卡要求在取数之前记（R2）。听规格卡。
