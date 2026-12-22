# 给方法贴注解就带重试（Retryable）

[← 返回](README.md) · [构形页](../../../shapes/X07-retry-and-escalate.md) · 实例 `Z05-18`，贴合

现有变体都不合适，差在哪：不比对版本（非 S13），不换手段（非 S12），是按异常分类重做同一调用。循环本体见 [瞬时故障退避重试](NEW-retry-with-backoff.md)，本页只讲声明式这一层。

## 什么时候照它写

很多方法要同样的重试，不想每处写循环。业务例子：审批通过后调外部人事系统同步，注解写明次数、间隔、哪些异常。
什么时候别用：方法里有不能重做的动作；返回 `CompletableFuture` 且失败发生在异步阶段。

## 框架固定的流程

拦截器先取这个方法的重试配置。没有就直接调用。响应式返回值走另一条路，`Future` 类型不算。

<!-- src: spring-context/src/main/java/org/springframework/resilience/retry/AbstractRetryInterceptor.java:86-95 -->
```java
if (this.reactiveAdapterRegistry != null && !Future.class.isAssignableFrom(method.getReturnType())) {
	ReactiveAdapter adapter = this.reactiveAdapterRegistry.getAdapter(method.getReturnType());
	if (adapter != null) {
		Object result = invocation.proceed();
		if (result == null) {
			return null;
		}
		return new ReactorDelegate().adaptReactiveResult(invocation, result, adapter, spec);
	}
}
```

命令式方法：配置变成 `RetryPolicy`，每次尝试用一份克隆的调用链，放弃时抛最后一次的原异常。

<!-- src: spring-context/src/main/java/org/springframework/resilience/retry/AbstractRetryInterceptor.java:121-140 -->
```java
try {
	return retryTemplate.execute(new Retryable<@Nullable Object>() {
		@Override
		public @Nullable Object execute() throws Throwable {
			return (invocation instanceof ProxyMethodInvocation pmi ?
					pmi.invocableClone().proceed() : invocation.proceed());
		}
		@Override
		public String getName() {
			return methodName;
		}
	});
}
catch (RetryException ex) {
	onEvent(new MethodRetryEvent(invocation, ex, true));
	if (logger.isDebugEnabled()) {
		logger.debug("Retryable operation '%s' failed".formatted(methodName), ex);
	}
	throw ex.getCause();
}
```

响应式返回值不用上面的循环，改用 Reactor 的 `retryWhen`：

<!-- src: spring-context/src/main/java/org/springframework/resilience/retry/AbstractRetryInterceptor.java:168-182 -->
```java
Retry retry = Retry.backoff(spec.maxRetries(), spec.delay())
		.jitter(calculateJitterFactor(spec))
		.multiplier(spec.multiplier())
		.maxBackoff(spec.maxDelay())
		.filter(spec.combinedPredicate().forMethod(invocation.getMethod()));

Duration timeout = spec.timeout();
boolean timeoutIsPositive = (!timeout.isNegative() && !timeout.isZero());
if (adapter.isMultiValue()) {
	Flux<?> flux = Flux.from(publisher)
			.doOnError(ex -> onEvent(new MethodRetryEvent(invocation, ex, false)))
			.retryWhen(retry);
	if (timeoutIsPositive) {
		flux = flux.timeout(timeout);
	}
```

## 实现者写什么

写 `@Retryable`，并用 `@EnableResilientMethods` 打开。不用注解时实现一个方法 `getRetrySpec`，框架自带的最简实现：

<!-- src: spring-context/src/main/java/org/springframework/resilience/retry/SimpleRetryInterceptor.java:29-32 -->
```java
@Override
protected MethodRetrySpec getRetrySpec(Method method, Class<?> targetClass) {
	return this.retrySpec;
}
```

注解版先看方法，再看类：

<!-- src: spring-context/src/main/java/org/springframework/resilience/annotation/RetryAnnotationBeanPostProcessor.java:86-93 -->
```java
Method specificMethod = AopUtils.getMostSpecificMethod(method, targetClass);
Retryable retryable = AnnotatedElementUtils.findMergedAnnotation(specificMethod, Retryable.class);
if (retryable == null) {
	retryable = AnnotatedElementUtils.findMergedAnnotation(targetClass, Retryable.class);
	if (retryable == null) {
		return null;
	}
}
```

## 写错了谁来拦

配置在**首次调用**时才解析：字符串值写错、判断器建不出来，那时才抛异常。其余没人拦：

- 忘了 `@EnableResilientMethods`，注解静默无效。
- 同一对象内部自己调自己，不经过代理，不重试（推断，代理式拦截的通例）。
- 返回 `Future` / `CompletableFuture` 的方法走命令式路径，只有同步抛出的异常会重试。
- 响应式返回值的方法本身只调一次，重试是重新订阅它返回的流；方法体里同步抛出的异常不重试（从代码看）。
- 两条路径行为不同。`timeout`：命令式是总时限、只在两次之间查；响应式交给 Reactor 的 `timeout`，多值流是按元素间隔计（Reactor 语义，未在本仓库核对）。
- 放弃时抛什么也不同：命令式抛原异常；响应式在次数用完时抛 Reactor 的「重试耗尽」包装异常，原异常在 cause 里（仓库测试 `ReactiveRetryInterceptorTests.java:68` 按此断言）。
- 默认什么异常都重试。`includes` / `excludes` 还会匹配 cause 链。

重试通知是应用事件 `MethodRetryEvent`（`AbstractRetryInterceptor.java:143-148`）。

## 照着写

1. 每处注解都写 `includes`。检查：没有裸的 `@Retryable`。
2. 方法必须可重做：带幂等键，键由入参决定。
3. 重试要包在事务外面，每次尝试一个新事务。框架把重试拦截器插在已有拦截器之前（`RetryAnnotationBeanPostProcessor.java:55`）；有自定义顺序时写集成测试确认。
4. 被注解的方法只从别的对象调用。
5. 有一条测试：让依赖连续失败，断言调用次数和最终异常类型。它同时能发现注解没生效。

示意，已编译，未运行（Java）（注解是业务自定义的，仿框架写法）：

<!-- stub: record Approval(String id) {} interface HrGateway { void upsert(String key, Approval a); } static class GatewayBusy extends RuntimeException {} -->

```text
@Retention(RetentionPolicy.RUNTIME)          // 漏了这行，运行时读不到，等于没写
@interface Retry {                           // 读它的代理要业务自己写
    Class<? extends Throwable>[] on();       // 没有默认值，逼着写
    int maxRetries() default 3;
    long delayMs() default 500;
}

class HrSync {
    private final HrGateway gateway;
    HrSync(HrGateway gateway) { this.gateway = gateway; }

    @Retry(on = GatewayBusy.class, maxRetries = 4, delayMs = 300)
    public void sync(Approval approval) {
        gateway.upsert("approval-" + approval.id(), approval);   // 幂等键
    }
}

class ApprovalService {                      // 从外面调，经过代理
    private final HrSync hrSync;
    ApprovalService(HrSync hrSync) { this.hrSync = hrSync; }
    void onApproved(Approval approval) {
        hrSync.sync(approval);
    }
}
```

和构形页不一样的地方（这个变体还没有规格卡）：

- 重试规则写在声明里，业务代码里看不到循环。
- 同一份声明背后有两套实现，语义不完全一样。
