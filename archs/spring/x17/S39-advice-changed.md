# 改配置走统一方法，顺手清缓存并通知（AdvisedSupport）

[← 返回](README.md) · [规格卡](../../../shapes/S39-invalidate-on-change.md) · 实例 `Z09-06`，贴合 · [直接看「照着写」](#照着写)

## 什么时候照它写

一个配置对象，自己带着按它算出来的缓存，外面还有别人拿它造了东西。配置只能通过它的方法改，每个方法改完调同一个 `adviceChanged()`。

业务例子：审批流配置改了节点，要丢掉“每类单据的审批人链”缓存，并通知拿旧配置建了快照的模块。

别用的时候：改配置的一方不在同一个进程；或配置经常整份替换（换个新对象更简单）。

## 框架固定的流程

被缓存的是“每个方法的拦截链”。没命中才算：

<!-- src: spring-aop/src/main/java/org/springframework/aop/framework/AdvisedSupport.java:507-516 -->
```java
		if (this.methodCache != null) {
			// Method-specific cache for method-specific pointcuts
			MethodCacheKey cacheKey = new MethodCacheKey(method);
			cachedInterceptors = this.methodCache.get(cacheKey);
			if (cachedInterceptors == null) {
				cachedInterceptors = this.advisorChainFactory.getInterceptorsAndDynamicInterceptionAdvice(
						this, method, targetClass);
				this.methodCache.put(cacheKey, cachedInterceptors);
			}
		}
```

作废只有一个方法，只丢不建：

<!-- src: spring-aop/src/main/java/org/springframework/aop/framework/AdvisedSupport.java:532-545 -->
```java
	protected void adviceChanged() {
		this.methodCache = null;
		this.cachedInterceptors = null;
		this.proxyMetadataCache = null;

		// Initialize method cache if necessary; otherwise,
		// cachedInterceptors is going to be shared (see above).
		for (Advisor advisor : this.advisors) {
			if (advisor instanceof PointcutAdvisor) {
				this.methodCache = new ConcurrentHashMap<>();
				break;
			}
		}
	}
```

增删 Advisor、添加接口这些入口在改完后调它（漏掉的见下文）。例如添加：

<!-- src: spring-aop/src/main/java/org/springframework/aop/framework/AdvisedSupport.java:394-402 -->
```java
		if (isFrozen()) {
			throw new AopConfigException("Cannot add advisor: Configuration is frozen.");
		}
		if (pos > this.advisors.size()) {
			throw new IllegalArgumentException(
					"Illegal position " + pos + " in advisor list with size " + this.advisors.size());
		}
		this.advisors.add(pos, advisor);
		adviceChanged();
```

子类覆盖 `adviceChanged()`，先清自己的，再通知监听者：

<!-- src: spring-aop/src/main/java/org/springframework/aop/framework/ProxyCreatorSupport.java:113-122 -->
```java
	protected void adviceChanged() {
		super.adviceChanged();
		synchronized (this) {
			if (this.active) {
				for (AdvisedSupportListener listener : this.listeners) {
					listener.adviceChanged(this);
				}
			}
		}
	}
```

只有已经建过代理（`active`）才通知。

## 实现者写什么

监听者实现 `AdvisedSupportListener`。另一种写法是子类覆盖同一个方法，`ProxyFactoryBean` 就是：

<!-- src: spring-aop/src/main/java/org/springframework/aop/framework/ProxyFactoryBean.java:556-565 -->
```java
	@Override
	protected void adviceChanged() {
		super.adviceChanged();
		if (this.singleton) {
			logger.debug("Advice has changed; re-caching singleton instance");
			synchronized (this) {
				this.singletonInstance = null;
			}
		}
	}
```

它只把单例置空，下次取时重建。

## 写错了谁来拦

冻结后改 Advisor 会抛异常：

<!-- src: spring-aop/src/main/java/org/springframework/aop/framework/AdvisedSupport.java:318-320 -->
```java
		if (isFrozen()) {
			throw new AopConfigException("Cannot remove Advisor: Configuration is frozen.");
		}
```

没人拦的（都是框架自己的坑）：

- 新增的改动方法忘了调 `adviceChanged()`：缓存一直是旧的。
- `removeInterface`、`setTargetSource` 本身不调。换成不同类的目标后旧链可能还在用（推断：缓存键只有方法）。
- `addInterface`、`removeInterface` 不查冻结。
- `getAdvisorsInternal()` 直接给出内部列表，改了要自己补调。
- `addAdvisors` 在循环里逐个加，中途校验失败抛出时，已经加进去的没有触发作废。
- `replaceAdvisor` 是先删后加，通知两次，中间状态看得见。
- 监听者抛异常，后面的监听者收不到。`AdvisedSupport` 自己的缓存已经先清了；`ProxyFactoryBean` 的单例置空排在通知之后，也会跳过。
- 回填缓存不带版本：改动和计算交错时，旧链可能写进新表（推断）。

## 照着写

本页写的是：源数据和算出来的缓存在同一个对象里，只能经这个对象改。数据在库里、缓存在别处的，照 [S38-load-and-evict](S38-load-and-evict.md)。

### 规则

1. 源数据不外露可变引用。检查：读方法返回不可变副本。
2. 每个改动方法走同一段收尾：查冻结、校验、写、通知。检查：每个写方法各一个测试，改后读到新结果。
3. 批量改动先全部校验，再一次写入。检查：第二项非法时，第一项也没进去。
4. 源数据和缓存放在同一个快照里整体替换。检查：计算途中改配置，旧结果进不了新缓存。
5. 替换是一步，只通知一次。检查：监听者每次改动只被调一次。
6. 监听者只作废，逐个隔离异常。检查：第一个抛异常，第二个仍收到。
7. 监听者在装配时登记。检查：改动发生时清单已经齐全。

### 骨架

示意，已编译，未运行（Java 21）。

<!-- skel -->
```java
import java.util.*;
import java.util.concurrent.*;

record Node(String docType, long minAmount, String approver) {}
interface ChainListener { void chainsChanged(); }          // 只作废自己的副本

final class ApprovalConfig {
    // 规则 4：规则和它算出的链绑在一起
    private record Snapshot(List<Node> nodes, Map<String, List<String>> chains) {}
    private volatile Snapshot snapshot;
    private final List<ChainListener> listeners;
    private boolean frozen;

    ApprovalConfig(List<Node> initial, List<ChainListener> listeners) {
        this.listeners = List.copyOf(listeners);            // 规则 7
        this.snapshot = new Snapshot(validate(initial), new ConcurrentHashMap<>());
    }

    private static List<Node> validate(List<Node> nodes) {  // 规则 3
        List<Node> copy = List.copyOf(nodes);
        for (Node n : copy)
            if (n.approver().isBlank() || n.minAmount() < 0) throw new IllegalArgumentException("节点不对：" + n);
        return copy;
    }

    List<String> chainOf(String docType) {
        Snapshot s = snapshot;                              // 只取一次
        return s.chains().computeIfAbsent(docType, t -> s.nodes().stream()
                .filter(n -> n.docType().equals(t))
                .sorted(Comparator.comparingLong(Node::minAmount))
                .map(Node::approver).toList());             // 规则 1：不可变
    }

    synchronized void freeze() { frozen = true; }

    synchronized void replace(List<Node> next) {
        apply(next);
    }
    synchronized void add(Node node) {
        List<Node> next = new ArrayList<>(snapshot.nodes());
        next.add(node);
        apply(next);                                        // 规则 2
    }

    private void apply(List<Node> next) {                   // 规则 2、5：唯一收尾
        if (frozen) throw new IllegalStateException("配置已冻结");
        snapshot = new Snapshot(validate(next), new ConcurrentHashMap<>());
        for (ChainListener l : listeners) {                 // 规则 6
            try {
                l.chainsChanged();
            } catch (RuntimeException ex) {
                System.getLogger("approval").log(System.Logger.Level.ERROR, "作废失败", ex);
            }
        }
    }
}

/** 调用方和一个监听者。 */
final class PendingView implements ChainListener {
    private volatile Map<String, String> firstApprover = new ConcurrentHashMap<>();
    @Override public void chainsChanged() { firstApprover = new ConcurrentHashMap<>(); }
}
final class ApprovalService {
    private final ApprovalConfig config;
    ApprovalService(List<Node> nodes) {
        this.config = new ApprovalConfig(nodes, List.of(new PendingView()));
    }
    String nextApprover(String docType, int step) {
        List<String> chain = config.chainOf(docType);
        if (step < 0 || step >= chain.size()) throw new IllegalStateException("没有下一个审批人");
        return chain.get(step);
    }
}
```

`PendingView` 只示意监听者怎么清自己的表；它怎么填按自己的需要写，填的时候同样要防旧值回填。

### 边界情况

- 空输入或 null：列表或元素为 null 在 `List.copyOf` 处抛，旧配置不动。单据类型为 null 会抛。
- 重复或重入：监听者里又改配置会嵌套通知，骨架不拦，约定监听者只清缓存。
- 并发：读不加锁；写串行。读到的链和规则出自同一个快照。
- 失败或超时：监听者抛异常只记日志，它的副本可能还是旧的。监听者不做远程调用，所以不涉及超时。
- 数量或时间上限：缓存键是单据类型。类型来自外部输入时要先校验，否则空结果会越积越多。
- 长时间运行：每次改动整张缓存换新。
- 通知在写锁里做，监听者慢会挡住下一次改动。
- 多实例：只管本进程。

### 和规格卡不一样的地方

- 清自己这份缓存不经过登记，监听者不声明依赖范围。小系统听本页；持有者多、要按范围通知时听规格卡。
- 框架里一个监听者失败会中断后面的。听规格卡，逐个隔离。
- 框架回填缓存不带版本。听本页骨架，用整体快照。
