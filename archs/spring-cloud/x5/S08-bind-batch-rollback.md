# 批量订阅，一个失败就撤掉开过的（AbstractBindingLifecycle）

[← 返回](README.md) · [规格卡](../../../shapes/S08-reversible-step-ladder.md) · 实例 [`Z24-02`](cases/Z24-02.md)，部分 · [`Z24-03`](cases/Z24-03.md)，部分

## 什么时候照它写

一次要开一批同类的东西（订阅、监听、开通项），清单按配置或数据展开，要么全开成，要么一个不留。
业务例子：商户开通支付，按商户勾选的渠道逐个订阅回调，任何一个订阅不上就整单撤回。
别用：开成几个算几个也能接受时，逐个记状态、失败的重试。步骤固定且各不相同，用[成对步骤表](../../spring/x5/S08-lifecycle-rollback-on-failure.md)。

## 框架固定的流程

启动时收集全部可绑定对象，挨个绑定。注意顺序：先记进清单，再动手，所以失败的那个也会被撤。

<!-- src: spring-cloud-stream/core/spring-cloud-stream/src/main/java/org/springframework/cloud/stream/binding/AbstractBindingLifecycle.java:62-73 -->
```java
List<Bindable> startedBindables = new ArrayList<>();
try {
	for (Bindable bindable : this.bindables.values()) {
		startedBindables.add(bindable);
		this.doStartWithBindable(bindable);
	}
}
catch (RuntimeException ex) {
	this.stopStartedBindables(startedBindables, ex);
	throw ex;
}
this.running = true;
```

撤回按倒序，每个可绑定对象单独 `try`，撤回的错误挂到原异常上。输入和输出是两个生命周期对象，各撤自己这一轮开过的。

<!-- src: spring-cloud-stream/core/spring-cloud-stream/src/main/java/org/springframework/cloud/stream/binding/AbstractBindingLifecycle.java:119-129 -->
```java
private void stopStartedBindables(List<Bindable> startedBindables,
		RuntimeException exception) {
	for (int i = startedBindables.size() - 1; i >= 0; i--) {
		try {
			this.doStopWithBindable(startedBindables.get(i));
		}
		catch (RuntimeException stopException) {
			exception.addSuppressed(stopException);
		}
	}
}
```

正常停机是另一段：不倒序，也没有单项隔离，一个解绑抛错后面的就不做了。

<!-- src: spring-cloud-stream/core/spring-cloud-stream/src/main/java/org/springframework/cloud/stream/binding/AbstractBindingLifecycle.java:78-86 -->
```java
public void stop() {
	if (this.running) {
		if (this.context != null) {
			this.bindables.putAll(context.getBeansOfType(Bindable.class));
		}
		this.bindables.values().forEach(this::doStopWithBindable);
		this.running = false;
	}
}
```

里面一层（一个绑定名展开成多个目的地）也撤：失败时解掉本次已绑上的，按绑定先后而不是倒序。

<!-- src: spring-cloud-stream/core/spring-cloud-stream/src/main/java/org/springframework/cloud/stream/binding/BindingService.java:393-409 -->
```java
private void unbindConsumerBindings(
		Collection<? extends Binding<?>> bindings,
		@Nullable RuntimeException exception) {
	for (Binding<?> binding : bindings) {
		try {
			binding.stop();
			//then
			binding.unbind();
		}
		catch (RuntimeException unbindException) {
			if (exception == null) {
				throw unbindException;
			}
			exception.addSuppressed(unbindException);
		}
	}
}
```

## 实现者写什么

实现可绑定对象和绑定器。撤回用的就是正常的解绑方法，所以解绑要能对没绑成的对象调用。

单个目的地的绑定开着重试时（缺省开，间隔 30 秒），异常被换成一个占位对象，稍后再绑。

<!-- src: spring-cloud-stream/core/spring-cloud-stream/src/main/java/org/springframework/cloud/stream/binding/BindingService.java:186-199 -->
```java
else {
	try {
		return binder.bindConsumer(target,
				this.bindingServiceProperties.getGroup(inputName), input,
				consumerProperties);
	}
	catch (RuntimeException e) {
		LateBinding<T> late = new LateBinding<T>(target,
				e.getCause() == null ? e.toString() : e.getCause().getMessage(), consumerProperties, true, this.objectMapper);
		rescheduleConsumerBinding(input, inputName, binder, consumerProperties,
				target, late, e);
		this.consumerBindings.put(inputName, Collections.singletonList(late));
		return late;
	}
```

## 写错了谁来拦

框架的坑：

- 缺省开着重试时，多数绑定异常到不了撤回那段代码：启动照样成功，实际还没绑上。例外是绑定调用直接抛出 `IllegalStateException` 或 `IllegalArgumentException`，照抛；通道绑定器的消费端建立方法里抛的这两种会先包成 `BinderException`，照样走重试。
- 撤回清单含失败项。解绑方法假设「一定绑成过」就会再抛错。
- 正常停机不倒序，一个解绑抛错，后面的跳过。
- 绑定对象之间没有声明先后，只有「输出先于输入」这一层靠阶段号分开。

## 照着写

### 规则

1. 动手前先记进「尝试过」清单，撤回包括失败的那一项。检查：第三项超时，撤回三、二、一。
2. 撤销按业务键做，没做成、做了一半、重复撤都算成功。检查：对没订阅过的键撤销不报错（不在骨架里）。
3. 按反序撤，每项单独 `try`，撤销的错误挂到原异常上。检查：撤第二项抛错，第一项仍撤。
4. 瞬时错误的重试放在单步里面、有次数上限，用完就抛出触发撤回；不许换成占位后当成功返回。检查：返回成功时每一项都真的开了。
5. 正常停用走同一个撤销函数。检查：撤销逻辑只有一份。
6. 全部成功才写台账对外可见。检查：中途失败时查台账查不到。
7. 同一商户同时只能有一个开通或停用在做。检查：并发两次开通，每个渠道只订阅一次。
8. 撤回要接住 `Error`。检查：某步抛 `Error`，已开的照样撤。

### 骨架

示意，已编译，未运行（Java 21）。

<!-- skel -->
```java
import java.util.*;
import java.util.concurrent.ConcurrentHashMap;

final class TemporaryFailure extends RuntimeException { TemporaryFailure(String m) { super(m); } }
interface CallbackSubscriptions {
    void subscribe(String merchantId, String channel);
    // 规则 2：没订阅过、订阅了一半，撤销都算成功
    void cancel(String merchantId, String channel);
}

interface Ledger {
    Optional<List<String>> channelsOf(String merchantId);
    void save(String merchantId, List<String> channels);
    void remove(String merchantId);
}

final class MerchantChannelService {
    private static final int ATTEMPTS = 3;
    private final CallbackSubscriptions subscriptions;
    private final Ledger ledger;
    private final Set<String> busy = ConcurrentHashMap.newKeySet();

    MerchantChannelService(CallbackSubscriptions subscriptions, Ledger ledger) {
        this.subscriptions = Objects.requireNonNull(subscriptions);
        this.ledger = Objects.requireNonNull(ledger);
    }

    void open(String merchantId, List<String> requested) {
        if (merchantId == null || requested == null || requested.isEmpty()) {
            throw new IllegalArgumentException("商户和渠道不能为空");
        }
        List<String> channels = List.copyOf(new LinkedHashSet<>(requested));
        exclusively(merchantId, () -> {
            if (ledger.channelsOf(merchantId).isPresent()) throw new IllegalStateException("已开通，先停用");
            Deque<String> attempted = new ArrayDeque<>();
            try {
                for (String channel : channels) {
                    attempted.push(channel);                   // 规则 1：先记再做
                    subscribeWithRetry(merchantId, channel);
                }
                ledger.save(merchantId, channels);             // 规则 6：全成才可见
            } catch (RuntimeException | Error e) {             // 规则 8
                cancelAll(merchantId, attempted).forEach(e::addSuppressed);
                try {
                    ledger.remove(merchantId);                 // 写台账结果不明时也清掉
                } catch (RuntimeException | Error cleanup) {
                    e.addSuppressed(cleanup);
                }
                throw e;
            }
        });
    }

    void close(String merchantId) {
        exclusively(merchantId, () -> {
            Deque<String> opened = new ArrayDeque<>();
            ledger.channelsOf(merchantId).orElse(List.of()).forEach(opened::push);
            List<Throwable> errors = cancelAll(merchantId, opened);   // 规则 5
            if (!errors.isEmpty()) {
                var failure = new IllegalStateException("停用不完整，台账保留，可重试");
                errors.forEach(failure::addSuppressed);
                throw failure;
            }
            ledger.remove(merchantId);
        });
    }

    // 规则 4：有上限，用完就抛
    private void subscribeWithRetry(String merchantId, String channel) {
        for (int attempt = 1; ; attempt++) {
            try {
                subscriptions.subscribe(merchantId, channel);
                return;
            } catch (TemporaryFailure e) {
                if (attempt == ATTEMPTS) throw e;
                try {
                    Thread.sleep(200L * attempt);
                } catch (InterruptedException interrupted) {
                    Thread.currentThread().interrupt();
                    throw e;
                }
            }
        }
    }

    // 规则 3：栈顶先出即反序，单项隔离
    private List<Throwable> cancelAll(String merchantId, Deque<String> channels) {
        List<Throwable> errors = new ArrayList<>();
        while (!channels.isEmpty()) {
            try {
                subscriptions.cancel(merchantId, channels.pop());
            } catch (RuntimeException | Error e) {
                errors.add(e);
            }
        }
        return errors;
    }

    // 规则 7
    private void exclusively(String merchantId, Runnable action) {
        if (!busy.add(merchantId)) throw new IllegalStateException("该商户正在处理中");
        try {
            action.run();
        } finally {
            busy.remove(merchantId);
        }
    }
}

final class MerchantOnboarding {
    private final MerchantChannelService channels;

    MerchantOnboarding(CallbackSubscriptions subscriptions, Ledger ledger) {
        this.channels = new MerchantChannelService(subscriptions, ledger);
    }

    void onApproved(String merchantId, List<String> chosen) { channels.open(merchantId, chosen); }

    void onTerminated(String merchantId) { channels.close(merchantId); }
}
```

### 边界情况

- 空输入或 null：直接报错；重复的渠道去重。
- 重复或重入：已开通的再开报错；停用没开通的只清台账。
- 并发：`busy` 只管单机。多实例要用数据库行锁或唯一约束（骨架没有处理）。
- 失败或超时后结果不明：超时那项在撤回清单里，按键撤一次。撤销本身失败的键要记下来对账（骨架只挂在异常上）。
- 数量或时间上限：单步三次。渠道很多时总耗时要另设上限。
- 长时间运行：进程中途被杀，尝试清单就丢了；不能接受时先把清单落库，看 [X15](../x15/README.md)。

### 和规格卡不一样的地方

- 规格卡要求步骤表事先列全；这里清单按运行时数据展开。撤销写法按 [S09](../../../shapes/S09-scoped-resource.md) 的动手即登记，听规格卡。
- 框架把绑定异常换成稍后重试，启动算成功。业务代码要「全成或全撤」时不照框架，见规则 4。
- 框架正常停机不倒序、不隔离。业务代码听规格卡：停用和回退走同一套。
