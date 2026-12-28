# 给方法贴注解就带重试（Retryable）

[← 返回](README.md) · [规格卡](../../../shapes/S44-backoff-retry.md) · 实例 `Z05-18`，贴合 · [直接看「照着写」](#照着写)

属于 S44 退避重试：按异常分类重做同一调用，不比对版本（非 S13），不换手段（非 S12）。循环本体见 [瞬时故障退避重试](S44-retry-with-backoff.md)，本页只讲声明式这一层。

## 什么时候照它写

很多方法要同样的重试，不想每处写循环。业务例子：审批通过后调外部人事系统同步，注解写明次数、间隔、哪些异常。
什么时候别用：方法里有不能重做的动作；对方不按幂等键去重，超时后要先查（改用 [显式循环](S44-retry-with-backoff.md)）；返回 `CompletableFuture` 且失败发生在异步阶段。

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
- 同一对象内部自己调自己，不经过代理，不重试（代理式 AOP 的限制，仓库文档 `framework-docs/modules/ROOT/pages/core/aop/proxying.adoc:214-216`）。
- 返回 `Future` / `CompletableFuture` 的方法走命令式路径，只有同步抛出的异常会重试。
- 响应式返回值的方法本身只调一次，重试是重新订阅它返回的流；方法体里同步抛出的异常不重试（从代码看）。
- 两条路径行为不同。`timeout`：命令式是总时限、只在两次之间查；响应式交给 Reactor 的 `timeout`，多值流是按元素间隔计：从上一个元素起算，第一个从订阅起算（Reactor `Flux.timeout` 的接口文档）。
- 放弃时抛什么也不同：命令式抛原异常；响应式在次数用完时抛 Reactor 的「重试耗尽」包装异常，原异常在 cause 里（仓库测试 `ReactiveRetryInterceptorTests.java:68` 按此断言）；总超时到了抛的是超时异常（`AbstractRetryInterceptor.java:180-191`）。
- 默认什么异常都重试。`includes` / `excludes` 还会匹配 cause 链。

重试通知是应用事件 `MethodRetryEvent`（`AbstractRetryInterceptor.java:143-148`）。

## 照着写

这页的写法只适合**对方按幂等键去重**的调用。对方不认键、要靠查询才知道超时结果的，照 [显式循环那一页](S44-retry-with-backoff.md) 写。

### 规则

1. 每处注解都写 `on` 白名单，注解里不给默认值。名单里放「确定没做」的异常；超时类只有对方按键去重时才放；「确定做不成」的不放。检查：抛拒绝异常只调一次。
2. 带注解的方法第一个参数是幂等键类型，键由业务事件决定。检查：缺了启动失败。
3. 放弃时抛原异常，调用方按三类记账：确定没做记「待重发」，确定做不成记「失败」，其他一律记「待核对」。检查：超时用尽后记录是「待核对」，不是「待重发」。
4. 本方先按幂等键占一条记录（唯一约束）再调。占不到就返回，不再调。检查：同一审批单回调两次，只调一轮。
5. 重试包在事务外面：方法要写本地库就在它里面开事务，每次尝试一个新事务；只调对方的方法不开事务。占位和记账单独提交。Spring 把重试拦截器插在已有拦截器之前（`RetryAnnotationBeanPostProcessor.java:55`）；自定义过顺序就写集成测试确认。
6. 业务代码只拿得到代理，拿不到实现对象。检查：装配处之外没有 `new` 实现类。
7. 接口上一个注解都没有就启动失败，不静默放过。检查：删掉注解，启动报错。
8. 有一条测试让依赖连续失败，断言调用次数和最终异常类型。（不在骨架里）

### 骨架

示意，已编译，未运行（Java 21）。注解和代理是业务自己写的，仿框架写法。

<!-- skel -->
```java
import java.lang.annotation.ElementType;
import java.lang.annotation.Retention;
import java.lang.annotation.RetentionPolicy;
import java.lang.annotation.Target;
import java.lang.reflect.InvocationTargetException;
import java.lang.reflect.Method;
import java.lang.reflect.Proxy;
import java.util.Arrays;
import java.util.concurrent.ThreadLocalRandom;

@Retention(RetentionPolicy.RUNTIME)
@Target(ElementType.METHOD)
@interface Retry {
    Class<? extends Throwable>[] on();                 // 规则 1：没有默认值
    int maxRetries() default 3;
    long delayMs() default 300;
}

record Key(String value) {}
class Busy extends RuntimeException {}                 // 确定没做
class Timeout extends RuntimeException {}              // 不知道做没做
class Rejected extends RuntimeException {}             // 确定做不成

interface HrSync {
    @Retry(on = {Busy.class, Timeout.class}, maxRetries = 4)   // 规则 1：人事系统按键去重，超时可重发
    void sync(Key key, String approvalId);
}

interface SyncLog {                                    // 落库：key 唯一，每个方法独立提交
    boolean claim(Key key);                            // 新键，或状态是「待重发」时成功
    void done(Key key);
    void retryLater(Key key);
    void failed(Key key);
    void unknown(Key key);
}

final class Retries {
    static <T> T wrap(Class<T> api, T target) {
        boolean any = false;
        for (Method m : api.getMethods()) {
            Retry r = m.getAnnotation(Retry.class);
            if (r == null) continue;
            any = true;
            // 规则 2：首参必须是幂等键
            if (m.getParameterCount() == 0 || m.getParameterTypes()[0] != Key.class)
                throw new IllegalStateException(m.getName() + " 第一个参数要是 Key");
            if (r.on().length == 0 || r.maxRetries() < 0 || r.delayMs() < 1)
                throw new IllegalStateException(m.getName() + " 重试配置不合法");
        }
        // 规则 7：没有任何注解就失败
        if (!any) throw new IllegalStateException(api.getName() + " 没有 @Retry");
        return api.cast(Proxy.newProxyInstance(api.getClassLoader(), new Class<?>[] {api},
                (proxy, m, args) -> call(m.getAnnotation(Retry.class), m, target, args)));
    }

    private static Object call(Retry r, Method m, Object target, Object[] args) throws Throwable {
        long delay = r == null ? 0 : r.delayMs();
        Throwable unsure = null;
        for (int n = 0; ; n++) {
            try {
                return m.invoke(target, args);
            } catch (InvocationTargetException e) {
                Throwable c = e.getCause();
                boolean retryable = r != null && Arrays.stream(r.on()).anyMatch(t -> t.isInstance(c));
                if (!(c instanceof Busy) && !(c instanceof Rejected)) unsure = c;
                // 规则 3：放弃时抛原异常；超时过一次，就不能用后来的「繁忙」盖掉
                Throwable last = unsure != null ? unsure : c;
                if (!retryable || n >= r.maxRetries()) throw last;
                try {
                    Thread.sleep(delay + ThreadLocalRandom.current().nextLong(delay / 2 + 1));
                } catch (InterruptedException stop) {
                    Thread.currentThread().interrupt();
                    throw last;
                }
                delay *= 2;
            }
        }
    }
}

final class ApprovalService {
    private final HrSync hrSync;                       // 规则 6：拿到的是代理
    private final SyncLog log;
    ApprovalService(HrSync hrSync, SyncLog log) {
        this.hrSync = hrSync;
        this.log = log;
    }

    /** 审批事务提交之后调用，这里不开事务（规则 5） */
    void onApproved(String approvalId) {
        Key key = new Key("approval-" + approvalId);   // 规则 2
        if (!log.claim(key)) return;                   // 规则 4
        try {
            hrSync.sync(key, approvalId);
            log.done(key);
        } catch (Busy e) {                             // 规则 3
            log.retryLater(key);
        } catch (Rejected e) {
            log.failed(key);
        } catch (RuntimeException e) {
            log.unknown(key);
        }
    }
}

final class Wiring {
    static ApprovalService approvals(HrSync client, SyncLog log) {
        // 规则 5：client 只发请求、不开事务；以后要加事务，加在 client 里面，重试留在最外层
        return new ApprovalService(Retries.wrap(HrSync.class, client), log);
    }
}
```

### 边界情况

- 空输入或 null：骨架没有处理，入口要校验审批单号。
- 重复或重入：`claim` 占不到直接返回。记成「待重发」的不会自己重发，业务里要有定时任务或回调再调一次 `onApproved`。
- 并发：靠记录表的唯一键。
- 失败或超时后结果不明：记「待核对」，骨架没有处理核对。进程中途被杀会留下占位记录，业务里要有定时任务把超时的占位改成「待核对」。
- 数量或时间上限：只限次数，没有总时限和单次超时；单次超时设在人事系统客户端上。要总时限看显式循环那一页。
- 长时间运行：等待占着当前线程；方法返回异步结果的，这个代理接不住。
- 受检异常：业务接口声明的受检异常会从代理原样抛出；本例只用运行时异常。

### 和规格卡不一样的地方

- 规格卡 R3、硬规则 5 要求间隔封顶。本页骨架一直翻倍，没有上限。听规格卡：注解上加间隔上限。
- 规格卡硬规则 4 要求单次超时必给。本页规则没写，只在边界情况里让客户端自己设。听规格卡：装配时显式给值并校验。
- 规格卡 R6：对方说了过多久再来，至少等那么久；只限次数又占着线程睡的，还要定最长肯等多久。本页只按注解里的间隔。听规格卡。
- 规格卡第 2 节把「用完后的处置」列为必填扩展点。本页靠调用方接异常记账（本页规则 3），「待重发」没人自动重发。听规格卡：装配时一并给出处置。
- 规格卡第 2 节、R5：声明对方去重要带保留期，过期后结果不明的不再发。本页只要求对方按键去重，没记能记多久。听规格卡：装配时一并给出保留期。
