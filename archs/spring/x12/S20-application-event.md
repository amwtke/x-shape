# 发事件通知大家，默认一错全停（ApplicationEventPublisher）

[← 返回](README.md) · [规格卡](../../../shapes/S20-notifier-chain.md) · 实例 `Z04-13`，贴合

## 什么时候照它写

一件事已经发生了，发的一方不关心谁要知道。以后还会有新的听众，但不想改发的那段代码。
例子：订单支付成功后，积分、发票、短信各自订阅「已支付」事件。
别什么时候用：听的一方能决定这件事做不做（要否决，用 S22）；或者某个动作绝对不能丢（默认它只在内存里调一遍，不记账、不重试）。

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

1. 事件名用过去式（`OrderPaid`），监听者返回 `void`。想让监听者决定「能不能支付」，改用 S22。
2. 每个监听者自己 `try`/`catch` 到底，记日志并记下失败的单号。或者在广播器上统一配 `ErrorHandler`。二选一，必须选。
3. 不能丢的动作（记账、发货指令）不要只挂在事件上。要么由主流程直接调，要么先落一张待办表再发事件。
4. 监听者之间不传数据、不依赖先后。有先后要求的几步，写成一个监听者里的几行代码。
5. 开了线程池就当它是异步的：发布方不读监听者的结果，监听者不依赖发布方的线程变量和事务。

示意，已编译，未运行（Java）：

```text
record OrderPaid(String orderId, long amount) {}

interface OrderPaidListener { void on(OrderPaid e); }

final class OrderPaidBus {
    private final List<OrderPaidListener> listeners = new CopyOnWriteArrayList<>();
    private final BiConsumer<OrderPaidListener, Throwable> onError;

    OrderPaidBus(BiConsumer<OrderPaidListener, Throwable> onError) {
        this.onError = Objects.requireNonNull(onError); // 必须给，不留默认
    }

    void subscribe(OrderPaidListener l) { listeners.add(l); }

    void publish(OrderPaid e) {
        for (OrderPaidListener l : List.copyOf(listeners)) {
            try {
                l.on(e);
            } catch (Exception ex) {
                onError.accept(l, ex);
            }
        }
    }
}
```

和规格卡不一样的地方：

- 异常隔离不是默认行为，要自己配 `ErrorHandler`。业务代码建议默认就隔离，见 [逐个隔离监听者异常](S20-isolated-listeners.md)。
- 同步还是异步由广播器和监听者两边共同决定，发布方从调用处看不出来。
- 事件会自动向父容器传播。
- 规格卡有「事前否决 + 回滚事件」，Spring 事件没有：监听者没有返回值，也没有配对的回滚。
