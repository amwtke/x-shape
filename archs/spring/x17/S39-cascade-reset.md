# 改了定义，派生的缓存全部作废（DefaultListableBeanFactory）

[← 返回](README.md) · [规格卡](../../../shapes/S39-invalidate-on-change.md) · 实例 `Z01-11`，贴合

## 什么时候照它写

源头只有一两个改动入口。从源头派生出的东西很多，散在几个模块里，还有“子依赖父”的链。改一次就要沿链全部丢掉。

业务例子：改了一个价格方案，要丢掉它的编译结果、试算缓存，以及所有继承它的子方案。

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

1. 源头的写方法只留一个入口。检查：搜写方法的调用点，只在入口里。
2. 回调只删缓存。检查：回调里没有查库、填缓存、改源头。
3. **每个回调单独 try/catch**，记下第一个异常，全部调完再抛。检查：让第一个回调抛异常，第二个仍被调用。
4. 有父子链时递归作废，并用已访问集合防环。检查：改父，子的缓存也没了。
5. 回调对不认识的键什么都不做。
6. 可能并发重建时，缓存项带版本号，回填前比一下。

示意，已编译，未运行（Java）：

<!-- stub: record Plan(String id, String parentId) {} -->

```text
interface PlanCacheOwner { void evict(String planId); }          // 只删不建
class PlanRegistry {
    private final Map<String, Plan> plans = new HashMap<>();
    private final Map<String, Long> versions = new HashMap<>();
    private final List<PlanCacheOwner> owners = new ArrayList<>();
    synchronized void register(PlanCacheOwner owner) { owners.add(owner); }
    synchronized long version(String id) { return versions.getOrDefault(id, 0L); }  // 重建前记下
    synchronized void fillIfSame(String id, long seen, Runnable write) { if (version(id) == seen) write.run(); }
    synchronized void put(Plan plan) {                            // 唯一写入口
        if (plans.put(plan.id(), plan) != null) reset(plan.id(), new HashSet<>());
    }
    synchronized void remove(String id) {
        if (plans.remove(id) != null) reset(id, new HashSet<>());
    }
    private void reset(String id, Set<String> seen) {
        if (!seen.add(id)) return;
        versions.merge(id, 1L, Long::sum);
        RuntimeException first = null;
        for (PlanCacheOwner o : owners) {
            try { o.evict(id); }
            catch (RuntimeException ex) { if (first == null) first = ex; }
        }
        for (Plan p : plans.values()) {
            if (!id.equals(p.parentId())) continue;
            try { reset(p.id(), seen); }                          // 一个子项失败不耽误别的
            catch (RuntimeException ex) { if (first == null) first = ex; }
        }
        if (first != null) throw first;
    }
}
```

和规格卡不一样的地方：

- 不登记依赖范围，也不用登记回调：是后处理器就会收到，每个名字都通知。
- 一个回调失败会中断后面的。规格卡要求不中断。
- 没有注销时“保证回调不在跑”这一步。
