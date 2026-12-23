# 发事件通知大家，默认一错全停（ApplicationEventPublisher）

[← 返回](README.md) · [规格卡](../../../shapes/S20-notifier-chain.md) · 实例 `Z04-13`，贴合 · [直接看「照着写」](#照着写)

## 什么时候照它写

一件事已经发生了，发的一方不关心谁要知道。以后还会有新的听众，但不想改发的那段代码。
例子：下单时记流水、写审计由别的模块订阅「已下单」事件完成，写不进去这一单就不能算成功。
别什么时候用：几家下游各做各的、谁坏了都不该连累别人（用 [逐个隔离](S20-isolated-listeners.md)）；听的一方能决定这件事做不做（要否决，用 S22）；动作绝对不能丢又不在本事务里（默认它只在内存里调一遍，不记账、不重试）。

**先记住一条**：默认配置下，一个监听者抛错，排在后面的全都收不到，异常直接抛给发布者。

## 框架固定的流程

发布时先广播给本容器，再交给父容器：

<!-- src: spring-context/src/main/java/org/springframework/context/support/AbstractApplicationContext.java:433-449 -->
```java
		// Multicast right now if possible - or lazily once the multicaster is initialized
		if (this.earlyApplicationEvents != null) {
			this.earlyApplicationEvents.add(applicationEvent);
		}
		else if (this.applicationEventMulticaster != null) {
			this.applicationEventMulticaster.multicastEvent(applicationEvent, eventType);
		}

		// Publish event via parent context as well...
		if (this.parent != null) {
			if (this.parent instanceof AbstractApplicationContext abstractApplicationContext) {
				abstractApplicationContext.publishEvent(event, typeHint);
			}
			else {
				this.parent.publishEvent(event);
			}
		}
```

广播就是按清单挨个调。清单按事件类型、来源类型筛过，再按 `Ordered` 排过序：

<!-- src: spring-context/src/main/java/org/springframework/context/event/SimpleApplicationEventMulticaster.java:126-143 -->
```java
	public void multicastEvent(ApplicationEvent event, @Nullable ResolvableType eventType) {
		ResolvableType type = (eventType != null ? eventType : ResolvableType.forInstance(event));
		Executor executor = getTaskExecutor();
		for (ApplicationListener<?> listener : getApplicationListeners(event, type)) {
			if (executor != null && listener.supportsAsyncExecution()) {
				try {
					executor.execute(() -> invokeListener(listener, event));
				}
				catch (RejectedExecutionException ex) {
					// Probably on shutdown -> invoke listener locally instead
					invokeListener(listener, event);
				}
			}
			else {
				invokeListener(listener, event);
			}
		}
	}
```

每一个怎么调，看有没有配 `ErrorHandler`：

<!-- src: spring-context/src/main/java/org/springframework/context/event/SimpleApplicationEventMulticaster.java:151-164 -->
```java
	protected void invokeListener(ApplicationListener<?> listener, ApplicationEvent event) {
		ErrorHandler errorHandler = getErrorHandler();
		if (errorHandler != null) {
			try {
				doInvokeListener(listener, event);
			}
			catch (Throwable err) {
				errorHandler.handleError(err);
			}
		}
		else {
			doInvokeListener(listener, event);
		}
	}
```

读法：

- 没配 `ErrorHandler`（默认就是没配）：走 `else`，没有 `try`。异常穿出 `for` 循环，后面的监听者不调了。由上面两段推断：父容器那一步也走不到。
- 配了 `ErrorHandler`：异常交给它。它不再往外抛，下一个照常调；它自己又抛出来，循环一样中断。
- 配了 `taskExecutor` 且监听者支持异步（接口默认支持）：丢进线程池。这时 `publishEvent` 返回不代表处理完了。线程池拒收时，改在当前线程执行。

## 实现者写什么

实现 `ApplicationListener<事件类型>`。框架自带的一个真实例子：容器刷新完后收集静态资源处理器。

<!-- src: spring-webmvc/src/main/java/org/springframework/web/servlet/resource/ResourceUrlProvider.java:142-151 -->
```java
	@Override
	public void onApplicationEvent(ContextRefreshedEvent event) {
		if (event.getApplicationContext() == this.applicationContext && isAutodetect()) {
			this.handlerMap.clear();
			detectResourceHandlers(this.applicationContext);
			if (!this.handlerMap.isEmpty()) {
				this.autodetect = false;
			}
		}
	}
```

注意第 144 行：子容器的事件会传到父容器，所以它先认一下「是不是我自己那个容器发的」。

## 写错了谁来拦

编译器管泛型里的事件类型。除此之外几乎没人拦。

有一个静默忽略：监听者抛 `ClassCastException`，并且消息为空、或对得上事件（或载荷）的类型时，框架认为「这是个类型没解析出来的 lambda，本来就不该收」，只记 trace。

<!-- src: spring-context/src/main/java/org/springframework/context/event/SimpleApplicationEventMulticaster.java:171-189 -->
```java
		catch (ClassCastException ex) {
			String msg = ex.getMessage();
			if (msg == null || matchesClassCastMessage(msg, event.getClass()) ||
					(event instanceof PayloadApplicationEvent payloadEvent &&
							matchesClassCastMessage(msg, payloadEvent.getPayload().getClass()))) {
				// Possibly a lambda-defined listener which we could not resolve the generic event type for
				// -> let's suppress the exception.
				Log loggerToUse = this.lazyLogger;
				if (loggerToUse == null) {
					loggerToUse = LogFactory.getLog(getClass());
					this.lazyLogger = loggerToUse;
				}
				if (loggerToUse.isTraceEnabled()) {
					loggerToUse.trace("Non-matching event type for listener: " + listener, ex);
				}
			}
			else {
				throw ex;
			}
```

所以监听者内部拿事件本身做错了类型转换，可能一声不响就没了（这是从这段判断推出来的）。

其他没人拦的：没有任何监听者时，发布照样成功；两个监听者的先后，不写 `@Order` 就不要指望。

## 照着写

本页的写法：监听者是「下单」这件事的一部分，它失败整单失败。下游各做各的、坏了不该连累别人，改照 [逐个隔离](S20-isolated-listeners.md)。

### 规则

1. 事件名用过去式，事件是不可变的 record，监听者返回 `void`。检查：接口上没有返回值，事件类型里没有 setter。
2. 监听者抛错原样抛给发起方，只记下是哪一个，不吞。检查：让第一个抛错，调用方收到异常，第二个没被调。
3. 在同一个事务里、状态写完之后、提交之前发布。检查：监听者抛错后订单没有落库。
4. 这条路上只挂能跟事务一起回滚的写。发短信、调外部接口另登记为「提交后」监听者，逐个 `try`。检查：事务回滚时短信没发。
5. 清单启动时定死，名字唯一。需求写明「必须发生」的监听者，启动时查它在不在。检查：拿掉它，启动失败。
6. 监听者之间不传数据、不靠先后。有先后要求的几步写在一个监听者里。（不在骨架里）
7. 同步调用，不丢线程池：丢出去就脱离了事务，异常也回不来。检查：发布代码里没有 `Executor`。

没人订是合法的：没有必须项时空清单什么都不做，不报错。

### 骨架

示意，已编译，未运行（Java 21）。

<!-- skel -->
```java
import java.util.*;
import java.util.function.Consumer;

// 规则 1：过去式、不可变
record OrderPlaced(String orderId, long amountCents) {}

// 规则 1：监听者只返回 void，不表决
interface OrderPlacedListener {
    void on(OrderPlaced e);
}

record Subscriber(String name, OrderPlacedListener listener) {}

interface Tx {
    void inTransaction(Runnable work);
}

interface OrderStore {
    void insert(String orderId, long amountCents);
}

interface Log {
    void error(String message, Throwable cause);
}

final class OrderPlacedEvents {
    private final List<Subscriber> inTx;
    private final List<Subscriber> afterCommit;
    private final Log log;

    OrderPlacedEvents(List<Subscriber> inTx, List<Subscriber> afterCommit,
                      Set<String> required, Log log) {
        // 规则 5：清单定死、名字唯一、必须项在场
        this.inTx = List.copyOf(inTx);
        this.afterCommit = List.copyOf(afterCommit);
        this.log = Objects.requireNonNull(log);
        Set<String> names = new HashSet<>();
        for (Subscriber s : this.inTx) {
            if (!names.add(s.name())) throw new IllegalStateException("监听者重名：" + s.name());
        }
        if (!names.containsAll(required)) {
            throw new IllegalStateException("缺少必须的监听者，要求：" + required + "，事务内实有：" + names);
        }
        for (Subscriber s : this.afterCommit) {
            if (!names.add(s.name())) throw new IllegalStateException("监听者重名：" + s.name());
        }
    }

    // 规则 7：在发起方线程里同步调
    void publishInTransaction(OrderPlaced e) {
        for (Subscriber s : inTx) {
            try {
                s.listener().on(e);
            } catch (RuntimeException ex) {
                // 规则 2：记下是谁，原样抛出，后面的不再调
                log.error("监听者 " + s.name() + " 失败，订单 " + e.orderId(), ex);
                throw ex;
            }
        }
    }

    // 规则 4：提交后的动作撤不回，一个坏了不影响别的，也不能让下单报失败
    void publishAfterCommit(OrderPlaced e) {
        for (Subscriber s : afterCommit) {
            try {
                s.listener().on(e);
            } catch (Exception ex) {
                log.error("提交后监听者 " + s.name() + " 失败，订单 " + e.orderId(), ex);
            }
        }
    }
}

final class PlaceOrderService {
    private final Tx tx;
    private final OrderStore store;
    private final OrderPlacedEvents events;

    PlaceOrderService(Tx tx, OrderStore store, OrderPlacedEvents events) {
        this.tx = tx;
        this.store = store;
        this.events = events;
    }

    void place(String orderId, long amountCents) {
        OrderPlaced e = new OrderPlaced(orderId, amountCents);
        tx.inTransaction(() -> {
            store.insert(orderId, amountCents);
            // 规则 3：写完之后、提交之前
            events.publishInTransaction(e);
        });
        // 规则 4：事务抛错就走不到这里
        events.publishAfterCommit(e);
    }
}

final class Wiring {
    static PlaceOrderService build(Tx tx, OrderStore store, Log log,
                                   OrderPlacedListener ledger, OrderPlacedListener sms) {
        OrderPlacedEvents events = new OrderPlacedEvents(
                List.of(new Subscriber("ledger", ledger)),
                List.of(new Subscriber("sms", sms)),
                Set.of("ledger"), log);
        return new PlaceOrderService(tx, store, events);
    }
}
```

### 边界情况

- 事件字段为空：骨架没有处理，业务里要在 `OrderPlaced` 的构造处校验。
- 重复下单：事件会再发一次。骨架没有处理，业务里要用订单号做唯一约束，监听者按订单号幂等。
- 并发：清单不可变，多线程调用安全；监听者自身的状态要自己保护。
- 失败：事务内监听者抛错，整单回滚。监听者抛 `Error` 一样穿出去。
- 提交了但进程在发短信前挂掉：短信丢了。一条都不许丢时，在事务内写一张待发表，另起任务发（骨架没有）。
- 超时与长时间运行：监听者慢会拖长事务，骨架不设超时；事务内监听者只做本库的短写。
- `place` 外层已经有事务：`inTransaction` 只是加入它，返回时还没提交，「提交后」监听者会提前跑。骨架没有处理，不要在事务里调 `place`，或改用事务同步在真正提交后回调。
- 监听者里又发同一种事件：会递归，骨架没有防，业务里不要这么写。

### 和规格卡不一样的地方

- 规格卡把事件分「可否决」和「事实」，可否决的要配回滚事件。本页的事件是事实，监听者抛错是故障，不是表决；事前要否决用 S22；进门就占、做完由引擎收尾的也是 S22；检查者本来就是事件的订阅方、当场做了准备、被否决后要靠事件通知撤回时，才用规格卡的事前事件加回滚事件。
- 规格卡允许按优先级排订阅者；本页按装配处清单顺序调，但业务不得依赖它。两者不冲突，**听规格卡**。
- Spring 默认事件没有「提交后」这一档，要另用 [事务事件监听](../x11/S19-transactional-event-listener.md)。
