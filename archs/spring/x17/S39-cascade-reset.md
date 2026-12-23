# 改了定义，派生的缓存全部作废（DefaultListableBeanFactory）

[← 返回](README.md) · [规格卡](../../../shapes/S39-invalidate-on-change.md) · 实例 `Z01-11`，贴合 · [直接看「照着写」](#照着写)

## 什么时候照它写

源头只有一两个改动入口。从源头派生出的东西很多，散在几个模块里，还有“子依赖父”的链。改一次就要沿链全部丢掉。

业务例子：改了一个价格方案，要丢掉它的试算缓存，以及所有继承它的子方案的缓存。

别用的时候：改源头的路径收不拢（有人直接改库、别的服务也在改）。那就用版本号（S40）。

## 框架固定的流程

改定义只能走注册和删除两个入口。覆盖已有定义时：

<!-- src: spring-beans/src/main/java/org/springframework/beans/factory/support/DefaultListableBeanFactory.java:1317-1322 -->
```java
		if (existingDefinition != null || containsSingleton(beanName)) {
			resetBeanDefinition(beanName);
		}
		else if (isConfigurationFrozen()) {
			clearByTypeCache();
		}
```

删除时无条件调 `resetBeanDefinition(beanName)`。作废的次序写死在这里：

<!-- src: spring-beans/src/main/java/org/springframework/beans/factory/support/DefaultListableBeanFactory.java:1408-1435 -->
```java
	protected void resetBeanDefinition(String beanName) {
		// Remove the merged bean definition for the given bean, if already created.
		clearMergedBeanDefinition(beanName);

		// Remove corresponding bean from singleton cache, if any. Shouldn't usually
		// be necessary, rather just meant for overriding a context's default beans
		// (for example, the default StaticMessageSource in a StaticApplicationContext).
		destroySingleton(beanName);

		// Remove a cached primary marker for the given bean.
		this.primaryBeanNamesWithType.remove(beanName);

		// Notify all post-processors that the specified bean definition has been reset.
		for (MergedBeanDefinitionPostProcessor processor : getBeanPostProcessorCache().mergedDefinition) {
			processor.resetBeanDefinition(beanName);
		}

		// Reset all bean definitions that have the given bean as parent (recursively).
		for (String bdName : this.beanDefinitionNames) {
			if (!beanName.equals(bdName)) {
				BeanDefinition bd = this.beanDefinitionMap.get(bdName);
				// Ensure bd is non-null due to potential concurrent modification of beanDefinitionMap.
				if (bd != null && beanName.equals(bd.getParentName())) {
					resetBeanDefinition(bdName);
				}
			}
		}
	}
```

读法：

- 合并定义只打“过期”标记。
- 销毁单例。依赖它的单例也会跟着销毁。
- 清 primary 记录。
- 逐个调登记者的回调。
- 找出以它为父的定义，递归做同样的事。

框架这几步只删不建，自带的回调也只删。下次 `getBean` 时再造。

## 实现者写什么

接口给了空的默认实现：

<!-- src: spring-beans/src/main/java/org/springframework/beans/factory/support/MergedBeanDefinitionPostProcessor.java:46-47 -->
```java
	default void resetBeanDefinition(String beanName) {
	}
```

框架自带的一个真实回调：

<!-- src: spring-beans/src/main/java/org/springframework/beans/factory/annotation/AutowiredAnnotationBeanPostProcessor.java:284-288 -->
```java
	@Override
	public void resetBeanDefinition(String beanName) {
		this.lookupMethodsChecked.remove(beanName);
		this.injectionMetadataCache.remove(beanName);
	}
```

只做两次 `remove`。不认识的名字删了也没事。回调不用声明自己依赖哪些名字，每个名字都会收到。

## 写错了谁来拦

作废写得对不对，没有任何检查。改定义本身有几项检查，例如不允许覆盖时：

<!-- src: spring-beans/src/main/java/org/springframework/beans/factory/support/DefaultListableBeanFactory.java:1265-1268 -->
```java
		if (existingDefinition != null) {
			if (!isBeanDefinitionOverridable(beanName)) {
				throw new BeanDefinitionOverrideException(beanName, beanDefinition, existingDefinition);
			}
```

没人拦的：

- 忘了写 `resetBeanDefinition`：默认空实现，缓存一直是旧的。
- 拿到定义对象后直接改它的字段：不走入口，什么都不作废。
- **一个回调抛异常，后面的回调全跳过，子定义也不处理。** 这时定义表已经改了，没有回滚。
- 回调里查库或重建：没有限制，但会在半作废的状态上干活。
- 改动和别的线程的重建同时发生：回调不带版本号，可能把旧结果又填回去（推断）。这套入口主要在启动阶段用。

## 照着写

### 规则

1. 源头只有一组写入口。检查：改方案的代码只调 `put`、`remove`。
2. 回调只删缓存。检查：回调里没有查库、填缓存、改源头。
3. 每个回调单独隔离，全部调完再抛第一个异常。检查：第一个抛异常，第二个仍被调用。
4. 有父子链时递归作废，用已访问集合防环。检查：改父，子的缓存也没了；成环时能结束。
5. 回调对不认识的键什么都不做。检查：作废一个没缓存过的编号不出错。
6. 重建在锁外算，回填前比版本。检查：计算途中改方案，旧结果不入缓存。
7. 回调在装配时登记齐。检查：第一次改动之前清单已经完整。

### 骨架

示意，已编译，未运行（Java 21）。

<!-- skel -->
```java
import java.util.*;

record Plan(String id, String parentId, Long unitPrice) {}   // parentId、unitPrice 可为 null
interface PlanCacheOwner { void evict(String planId); }      // 规则 2：只删

final class PlanRegistry {
    private final Map<String, Plan> plans = new HashMap<>();
    private final Map<String, Long> versions = new HashMap<>();
    private final List<PlanCacheOwner> owners = new ArrayList<>();

    synchronized void register(PlanCacheOwner owner) { owners.add(owner); }  // 规则 7
    synchronized long version(String id) { return versions.getOrDefault(id, 0L); }
    synchronized Plan get(String id) { return plans.get(id); }
    synchronized void fillIfSame(String id, long seen, Runnable write) {     // 规则 6
        if (version(id) == seen) write.run();
    }

    // 规则 1：唯一写入口
    synchronized void put(Plan plan) {
        plans.put(plan.id(), plan);
        reset(plan.id(), new HashSet<>());
    }
    synchronized void remove(String id) {
        if (plans.remove(id) != null) reset(id, new HashSet<>());
    }

    private void reset(String id, Set<String> seen) {
        if (!seen.add(id)) return;                           // 规则 4：防环
        versions.merge(id, 1L, Long::sum);
        RuntimeException first = null;
        for (PlanCacheOwner o : owners) {                    // 规则 3
            try { o.evict(id); }
            catch (RuntimeException ex) { if (first == null) first = ex; }
        }
        for (Plan p : plans.values()) {
            if (!id.equals(p.parentId())) continue;
            try { reset(p.id(), seen); }                     // 规则 4：子方案跟着作废
            catch (RuntimeException ex) { if (first == null) first = ex; }
        }
        if (first != null) throw first;
    }
}

final class PriceCache implements PlanCacheOwner {
    private final PlanRegistry registry;
    private final Map<String, Long> prices = new java.util.concurrent.ConcurrentHashMap<>();
    PriceCache(PlanRegistry registry) { this.registry = registry; }

    @Override public void evict(String planId) { prices.remove(planId); }   // 规则 5

    long price(String planId) {
        Long hit = prices.get(planId);
        if (hit != null) return hit;
        long seen = registry.version(planId);                // 先记版本，再读源头
        long value = compute(planId);
        registry.fillIfSame(planId, seen, () -> prices.put(planId, value));
        return value;
    }

    private long compute(String planId) {
        Set<String> visited = new HashSet<>();
        for (String id = planId; id != null && visited.add(id); ) {
            Plan p = registry.get(id);
            if (p == null) break;
            if (p.unitPrice() != null) return p.unitPrice();
            id = p.parentId();
        }
        throw new IllegalStateException("方案没有价格：" + planId);
    }
}

/** 装配和调用方。 */
final class OrderPricing {
    private final PlanRegistry registry = new PlanRegistry();
    private final PriceCache cache = new PriceCache(registry);
    OrderPricing(List<Plan> initial) {
        registry.register(cache);
        initial.forEach(registry::put);
    }
    long total(String planId, int count) { return Math.multiplyExact(cache.price(planId), count); }
}
```

### 边界情况

- 空输入或 null：编号为 null 在并发表处抛。算不出价格抛异常，不缓存。
- 重复或重入：重复 `put` 只是多作废一次。回调里再改方案会嵌套，骨架不拦。
- 并发：写和回填在同一把锁里，版本对不上就丢掉结果。调用方仍拿到这次算出的值，可能是旧的。
- 失败或超时：回调失败时源头已经改了，不回滚；异常抛给改的人。不涉及超时：全在内存。
- 数量或时间上限：条数等于方案数。
- 长时间运行：`versions` 只增不删，删掉的方案也留一个数。
- 子方案靠遍历全部方案查找，方案很多时要加反向索引。
- 多实例：只管本进程。

### 和规格卡不一样的地方

- 框架不登记依赖范围，每个后处理器收到每个名字。本页照此，名单小时听本页。
- 框架里一个回调失败会中断后面的和子定义。听规格卡，逐个隔离。
- 规格卡有注销回调。本页启动后清单不变，不做。
