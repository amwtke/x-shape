# 改配置走统一方法，顺手清缓存并通知（AdvisedSupport）

[← 返回](README.md) · [规格卡](../../../shapes/S39-invalidate-on-change.md) · 实例 `Z09-06`，贴合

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

1. 内部集合不外露可变引用。检查：getter 返回副本。
2. 每个改动方法先查冻结，再改，再调 `changed()`。检查：每个写方法各一个测试，改后缓存为空。
3. 批量改动先全部校验，再一起写。检查：第二项非法时，第一项也没进去。
4. 替换写成一步，只通知一次。
5. 通知监听者时逐个 try/catch。检查：第一个抛异常，第二个仍收到。
6. 回填时比版本号。检查：计算途中改配置，旧结果不入缓存。

示意，已编译，未运行（Java）：

<!-- stub: record Rule(String docType) {} static List<String> build(List<Rule> r, String t) { return List.of(); } static void report(Exception e) {} -->

```text
class ApprovalConfig {
    private volatile List<Rule> rules = List.of();
    private volatile Map<String, List<String>> chains = new ConcurrentHashMap<>();
    private final List<Runnable> listeners = new CopyOnWriteArrayList<>();
    private boolean frozen;

    synchronized void replaceRules(List<Rule> next) {      // 唯一改动入口
        if (frozen) throw new IllegalStateException("配置已冻结");
        rules = List.copyOf(next);                         // 有 null 项在这里就抛；别的校验写在这行之前
        chains = new ConcurrentHashMap<>();                // 换新表，旧计算写进旧表
        for (Runnable l : listeners) {
            try { l.run(); }                               // 只作废
            catch (RuntimeException ex) { report(ex); }
        }
    }
    List<String> chainOf(String docType) {
        Map<String, List<String>> table = chains;          // 先取表，再读规则
        List<String> hit = table.get(docType);
        if (hit == null) {
            hit = List.copyOf(build(rules, docType));     // 不外露可变列表
            table.put(docType, hit);
        }
        return hit;
    }
}
```

和规格卡不一样的地方：

- 缓存就在源头对象里，清自己这份不经过登记。
- 监听者不声明依赖范围，任何改动都通知。
- 一个回调失败会中断后面的；没有版本复核。
