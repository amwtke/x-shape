# 用坏了才丢掉重取，只再试一次（AutowiredFieldElement）

[← 返回](README.md) · [规格卡](../../../shapes/S40-validate-on-use.md) · 实例 [`Z02-12`](cases/Z02-12.md)，部分 · [直接看「照着写」](#照着写)

## 什么时候照它写

缓存的东西没有版本号可比，但坏了的话一用就明确报错，而且重做一次是安全的。先用缓存的；报「这个东西失效了」就丢掉，重新取一次，再试一次。

业务例子：发货服务缓存着物流商的访问令牌，对方提前吊销了它，下单接口回「令牌无效」。

别用的时候：旧值用了不报错（价格、权限），改用 [隔一阵看版本](S40-message-reload.md)。分不清请求到底有没有被处理（扣款超时），也别靠它重试。

「部分」是说：框架缓存的是「这个注入点上次找到了谁」这条线索，不是令牌或连接。它不在用前比版本，也不保证并发时只重取一次。同类实例还有 [`Z14-09`](cases/Z14-09.md)、[`Z14-12`](cases/Z14-12.md)、[`Z18-28`](cases/Z18-28.md)。

## 框架固定的流程

有缓存就先用缓存解析；抛 `BeansException` 就把标记清掉，当场完整重解析一次。

<!-- src: spring-beans/src/main/java/org/springframework/beans/factory/annotation/AutowiredAnnotationBeanPostProcessor.java:724-738 -->
```java
Object value;
if (this.cached) {
	try {
		value = resolveCachedArgument(beanName, this.cachedFieldValue);
	}
	catch (BeansException ex) {
		// Unexpected target bean mismatch for cached argument -> re-resolve
		this.cached = false;
		logger.debug("Failed to resolve cached argument", ex);
		value = resolveFieldValue(field, bean, beanName);
	}
}
else {
	value = resolveFieldValue(field, bean, beanName);
}
```

结构上要看三点：

- 只接 `BeansException` 这一类，别的异常原样抛出。
- 只有「用缓存」这条路会重试。没缓存时直接解析，失败只包装后抛出。
- 重解析在 `catch` 里只做一次，再失败就抛给调用方。

重解析失败时，异常被包装后抛出，缓存标记保持未缓存，下次从头解析：

<!-- src: spring-beans/src/main/java/org/springframework/beans/factory/annotation/AutowiredAnnotationBeanPostProcessor.java:752-757 -->
```java
try {
	value = beanFactory.resolveDependency(desc, beanName, autowiredBeanNames, typeConverter);
}
catch (BeansException ex) {
	throw new UnsatisfiedDependencyException(null, beanName, new InjectionPoint(field), ex);
}
```

解析成功后才记缓存：

<!-- src: spring-beans/src/main/java/org/springframework/beans/factory/annotation/AutowiredAnnotationBeanPostProcessor.java:758-772 -->
```java
synchronized (this) {
	if (!this.cached) {
		if (value != null || this.required) {
			Object cachedFieldValue = desc;
			registerDependentBeans(beanName, autowiredBeanNames);
			if (value != null && autowiredBeanNames.size() == 1) {
				String autowiredBeanName = autowiredBeanNames.iterator().next();
				if (beanFactory.containsBean(autowiredBeanName) &&
						beanFactory.isTypeMatch(autowiredBeanName, field.getType())) {
					cachedFieldValue = new ShortcutDependencyDescriptor(desc, autowiredBeanName);
				}
			}
			this.cachedFieldValue = cachedFieldValue;
			this.cached = true;
		}
```

上次恰好找到一个名字、类型对得上的 Bean，缓存才记名字，下次按名直取；名字没了，或类型不对又转换不了，就抛。其他情况缓存里只有依赖描述，用缓存时照常完整解析。按名直取这一段：

<!-- src: spring-beans/src/main/java/org/springframework/beans/factory/annotation/AutowiredAnnotationBeanPostProcessor.java:908-911 -->
```java
@Override
public Object resolveShortcut(BeanFactory beanFactory) {
	return beanFactory.getBean(this.shortcut, getDependencyType());
}
```

另一个实例 `Z18-28` 是同一个思路的「消息目的地」版：监听失败后，恢复流程先丢掉缓存的目的地，再重连。它不是只试一次，重连按退避间隔反复试。

<!-- src: spring-jms/src/main/java/org/springframework/jms/listener/DefaultMessageListenerContainer.java:1204-1212 -->
```java
protected void refreshDestination() {
	String destName = getDestinationName();
	if (destName != null) {
		DestinationResolver destResolver = getDestinationResolver();
		if (destResolver instanceof CachingDestinationResolver cachingResolver) {
			cachingResolver.removeFromCache(destName);
		}
	}
}
```

## 实现者写什么

注入缓存没有扩展位，业务代码只写 `@Autowired`。`Z18-28` 那边自己写缓存型解析器要实现 `removeFromCache` 和 `clearCache`（这个恢复流程只调前一个）；自己写的缓存型解析器没实现这个接口，恢复流程就清不到它。

## 写错了谁来拦

没有检查。几个要知道的坑：

- 第一次失败只记 `debug` 日志。缓存一直在失效也看不出来。
- `BeansException` 范围很大，目标对象本身建不出来也会走重解析。再失败时抛出的异常只带第二次的原因，第一次的只在 `debug` 日志里。
- 清标记时不看缓存是不是自己刚用的那份。并发时可能把别人刚记好的也清掉，几个线程各自重解析。
- 名字还在、类型还对、但现在本该选别人时，按名直取在挑候选之前就返回了，不会报错，也就不会重取。

## 照着写

### 规则

1. 只有「对方明确说缓存的这个东西无效、请求没有被处理」才丢掉。超时、连接中断、业务拒绝都原样抛。检查：超时不触发重取。
2. 只有用的是早先缓存的值才重试；本次刚取的就失败，直接抛。检查：配置错误时只取一次令牌。
3. 重取后只再试一次，第二次还无效就丢掉并抛。检查：对方一直拒绝时，一次调用最多两次请求。
4. 丢弃时只丢自己用过的那一份。检查：迟到的失败不会清掉新令牌。
5. 同一时刻只有一个线程在取，其他人等它。检查：一百个并发只调一次签发接口。
6. 取失败不缓存，异常抛给所有等着的人。检查：签发恢复后，下一次调用能成功。
7. 重试的请求带同一个幂等键。检查：两次请求的键相同。
8. 每次丢弃都记一条告警级日志。检查：日志里能数出失效次数。

### 骨架

示意，已编译，未运行（Java 21）。

<!-- skel -->
```java
import java.util.*;
import java.util.concurrent.*;
import java.util.concurrent.atomic.*;
import java.util.function.*;

record Token(String value) {}

/** 只在对方明确回「令牌无效、请求未处理」时抛。超时等用别的异常。 */
final class TokenRejected extends RuntimeException {
    TokenRejected(String message) { super(message); }
}

interface TokenIssuer { Token issue(); }                          // 要自带超时
interface Carrier { String createShipment(Token token, String idempotencyKey, String orderId); }

final class CachedCredential<T> {
    private final AtomicReference<CompletableFuture<T>> slot = new AtomicReference<>();
    private final Supplier<T> fetch;
    CachedCredential(Supplier<T> fetch) { this.fetch = Objects.requireNonNull(fetch); }

    private record Held<T>(CompletableFuture<T> ref, boolean cachedBefore) {
        T value() {
            try {
                return ref.join();
            } catch (CompletionException ex) {
                if (ex.getCause() instanceof RuntimeException cause) throw cause;
                if (ex.getCause() instanceof Error error) throw error;
                throw ex;
            }
        }
    }

    private Held<T> acquire() {
        while (true) {
            CompletableFuture<T> existing = slot.get();
            if (existing != null) return new Held<>(existing, existing.isDone());
            CompletableFuture<T> mine = new CompletableFuture<>();
            if (!slot.compareAndSet(null, mine)) continue;        // 规则 5：抢到的人去取，别人等
            try {
                mine.complete(Objects.requireNonNull(fetch.get()));
            } catch (Throwable ex) {                              // 规则 6：失败不留在槽里
                slot.compareAndSet(mine, null);
                mine.completeExceptionally(ex);
            }
            return new Held<>(mine, false);
        }
    }

    private void drop(Held<T> bad, RuntimeException why) {
        if (slot.compareAndSet(bad.ref(), null)) {                // 规则 4：只丢自己用过的那份
            System.getLogger("credential")                        // 规则 8
                    .log(System.Logger.Level.WARNING, "缓存的凭据失效，丢弃", why);
        }
    }

    <R> R use(Function<T, R> call) {
        Held<T> held = acquire();
        T cached = held.value();
        TokenRejected first;
        try {
            return call.apply(cached);
        } catch (TokenRejected ex) {                              // 规则 1：只接这一类
            drop(held, ex);
            if (!held.cachedBefore()) throw ex;                   // 规则 2
            first = ex;
        }
        Held<T> fresh = acquire();
        T renewed;
        try {
            renewed = fresh.value();
        } catch (RuntimeException ex) {                           // 重取失败：两个原因都带上
            var failed = new IllegalStateException("凭据被拒后重取失败", ex);
            failed.addSuppressed(first);   // 不往 ex 上挂：它是所有等待者共用的
            throw failed;
        }
        try {                                                     // 规则 3：只再试这一次
            return call.apply(renewed);
        } catch (TokenRejected ex) {
            drop(fresh, ex);
            ex.addSuppressed(first);
            throw ex;
        }
    }
}

/** 装配和调用方。 */
final class ShipmentService {
    private final Carrier carrier;
    private final CachedCredential<Token> credential;
    ShipmentService(TokenIssuer issuer, Carrier carrier) {
        this.carrier = Objects.requireNonNull(carrier);
        this.credential = new CachedCredential<>(issuer::issue);
    }
    /** 不要在数据库事务里调：可能要等签发和两次远程请求。 */
    String ship(String orderId) {
        String key = "ship-" + Objects.requireNonNull(orderId);  // 规则 7：两次尝试同一个键
        return credential.use(token -> carrier.createShipment(token, key, orderId));
    }
}
```

### 边界情况

- 空输入或 null：订单号为 null 立刻抛；签发返回 null 按取失败处理。
- 重复或重入：`issue` 里不要调 `use`，会自己等自己。
- 并发：正在取的时候别人一起等。等到的是新令牌，不算「早先缓存的」，被拒就直接抛。
- 失败或超时：签发失败抛给本次所有等待者，下一次调用重新取；如果是被拒之后的重取失败，会包一层 `IllegalStateException`，原因是签发异常，被拒异常挂在 suppressed 上。超时原样抛，结果不明，由调用方按幂等键查单。
- 数量或时间上限：一个槽。多个商户就每个商户一个 `CachedCredential`。
- 长时间运行：骨架不按期限主动换令牌。知道有效期的，业务里要到期前换。
- 签发接口持续故障时，每批调用都会再试一次签发。骨架没有冷却时间，业务里要加熔断或限速。
- 在途请求仍用早先缓存的旧令牌的，会各自失败一次再用新的重试。
- 丢掉的旧对象：令牌丢了就行。`T` 换成连接、会话这类要关闭的东西时，骨架没有处理，业务里要关，还要等别人用完再关。
- 多实例部署：各实例各缓存各的。对方若规定签新令牌就作废旧的，实例之间会互相顶掉，业务里要把令牌放到共享处、由一处签发。

### 和规格卡不一样的地方

- 规格卡是用前比版本号，对不上就不用。本页没有版本号，是用了报错才丢。能拿到版本号或修订号的，听规格卡；只有像令牌这样只能靠对方告知失效的，照本页。
- 框架并发时各自重取，清标记也不分新旧。听本页骨架：单飞，只丢自己用过的那份。
- 框架接整类 `BeansException`、只记 `debug`。业务代码听本页：只接「明确无效」这一种，记告警。
