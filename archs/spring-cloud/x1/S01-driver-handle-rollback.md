# 驱动交回可停的句柄，建一半失败全撤（Binder）

[← 返回](README.md) · [规格卡](../../../shapes/S01-ops-table.md) · 实例 [`Z23-01`](cases/Z23-01.md)，贴合 · [直接看「照着写」](#照着写)

## 什么时候照它写

接入方要实现的是一个「驱动」：少数必填操作，调用后建立起一个长期存在的东西（订阅、连接、轮询任务），以后要能停掉。
业务例子：每家银行一个对账回单通道驱动，平台按商户配置开通几个账户的订阅；开到第三个失败，前两个要撤掉。
什么时候别用：调用完就结束、不留东西，用 [接口加缺省方法](../../spring/x1/S01-sql-parameter-source.md)。

## 框架固定的流程

两个绑定入口在基类里是 `final`，只做公共校验，子类写 `doBind`。

<!-- src: spring-cloud-stream/core/spring-cloud-stream/src/main/java/org/springframework/cloud/stream/binder/AbstractBinder.java:139-159 -->
```java
	@Override
	public final Binding<T> bindConsumer(String name, String group, T target,
			C properties) {
		if (!StringUtils.hasText(group)) {
			Assert.isTrue(!properties.isPartitioned(),
					"A consumer group is required for a partitioned subscription");
		}
		return doBindConsumer(name, group, target, properties);
	}

	protected abstract Binding<T> doBindConsumer(String name, String group, T inputTarget,
			C properties);

	@Override
	public final Binding<T> bindProducer(String name, T outboundBindTarget,
			P properties) {
		return doBindProducer(name, outboundBindTarget, properties);
	}

	protected abstract Binding<T> doBindProducer(String name, T outboundBindTarget,
			P properties);
```

返回的 `Binding` 上停、启、暂停都有缺省（什么也不做，暂停转调停）。没覆盖 `stop()` 的实现，停它没有任何效果。

<!-- src: spring-cloud-stream/core/spring-cloud-stream/src/main/java/org/springframework/cloud/stream/binder/Binding.java:70-91 -->
```java
	@Override
	default void start() {
	}

	/**
	 * Stops the target component represented by this instance. NOTE: At the time the
	 * instance is created the component is already started. This operation is typically
	 * used by actuator to re-bind/re-start.
	 *
	 * @see BindingsEndpoint
	 */
	@Override
	default void stop() {
	}

	/**
	 * Will always return false unless overridden.
	 */
	@Override
	default boolean isPaused() {
		return false;
	}
```

可选能力是另一个接口，缺省实现直接抛不支持。

<!-- src: spring-cloud-stream/core/spring-cloud-stream/src/main/java/org/springframework/cloud/stream/binder/PollableConsumerBinder.java:38-42 -->
```java
	default Binding<PollableSource<H>> bindPollableConsumer(String name, String group,
			PollableSource<H> inboundBindTarget, C consumerProperties) {
		throw new UnsupportedOperationException(
				"This binder does not support pollable consumers");
	}
```

消费端的一个绑定名对应多个目的地时逐个建。有 `RuntimeException` 抛到这一层时，已建的停掉解绑，再抛原异常（开了下面的重试时，多数异常到不了这里）。

<!-- src: spring-cloud-stream/core/spring-cloud-stream/src/main/java/org/springframework/cloud/stream/binding/BindingService.java:168-174 -->
```java
		catch (RuntimeException ex) {
			this.unbindConsumerBindings(bindings, ex);
			throw ex;
		}
		bindings = Collections.unmodifiableCollection(bindings);
		this.consumerBindings.put(inputName, new ArrayList<>(bindings));
		return bindings;
```

开了重试（间隔大于 0 且有调度器；间隔缺省 30 秒）时，建失败先返回一个占位句柄，之后按固定间隔重试，没有次数上限。只有这两类异常不重试：

<!-- src: spring-cloud-stream/core/spring-cloud-stream/src/main/java/org/springframework/cloud/stream/binding/BindingService.java:453-459 -->
```java
	private void assertNotIllegalException(RuntimeException exception)
			throws RuntimeException {
		if (exception instanceof IllegalStateException
				|| exception instanceof IllegalArgumentException) {
			throw exception;
		}
	}
```

所以「调用返回了」不等于「已经连上」。停用和解绑时出的异常挂在原异常上（`addSuppressed`），不会盖掉它。

## 实现者写什么

直接继承 `AbstractBinder` 时写两个 `doBind`：建好端点、启动，交回一个包着生命周期对象的句柄。继承 `AbstractMessageChannelBinder` 时两个 `doBind` 已是 `final`，改写 `createProducerMessageHandler` 和 `createConsumerEndpoint`。

<!-- src: spring-cloud-consul/spring-cloud-consul-binder/src/main/java/org/springframework/cloud/consul/binder/ConsulBinder.java:54-70 -->
```java
	@Override
	protected Binding<MessageChannel> doBindProducer(String name, MessageChannel channel,
			ProducerProperties properties) {
		Assert.isInstanceOf(SubscribableChannel.class, channel);

		this.logger.debug("Binding Consul client to eventName " + name);
		ConsulSendingHandler sendingHandler = new ConsulSendingHandler(this.eventService.getConsulClient(), name,
				this.eventService.getAclToken());

		EventDrivenConsumer consumer = new EventDrivenConsumer((SubscribableChannel) channel, sendingHandler);
		consumer.setBeanFactory(getBeanFactory());
		consumer.setBeanName(String.format(BEAN_NAME_TEMPLATE, name));
		consumer.afterPropertiesSet();
		consumer.start();

		return new DefaultBinding<>(name, null, channel, consumer);
	}
```

## 写错了谁来拦

- 必填方法没写：编译器拦。
- 分区订阅没给组名：基类里断言拦下。
- 不支持轮询：没有单独的能力校验，走到建轮询订阅那一步才失败。
- 句柄的 `stop()` 忘了覆盖：没人拦，停不掉。

## 照着写

### 规则

1. 公共校验放在基类的 `final` 入口，驱动只写 `doOpen`。检查：子类覆盖不了 `open`。
2. 每次开通交回一个句柄，`close` 没有缺省实现。检查：少写 `close` 编译不过。
3. 一次开多个，任一个失败就关掉已开的；关闭时的异常挂在原异常上，原异常照抛。检查：让第三个失败，前两个的 `close` 被调，抛出的是第三个的异常。
4. 要用可选能力时在启动阶段就查，不支持直接拒绝，不走到运行中。检查：给不支持轮询的驱动配轮询，启动失败。
5. 只对暂时性故障重试；参数错、状态错、不支持立刻抛。检查：抛 `IllegalArgumentException` 的驱动只被调一次。
6. 重试有次数上限，用完向上报错，不留一个永远没连上的句柄。检查：一直失败的驱动被调的次数等于上限。
7. 停用时逐个关，一个关失败不影响其余。检查：第一个 `close` 抛错，后面的仍被关。
8. 同一账户不重复开通。检查：同名开两次，第二次报错。

### 骨架

示意，已编译，未运行（Java 21）。

<!-- skel -->
```java
import java.util.*;

interface Subscription extends AutoCloseable {
    // 规则 2：没有缺省实现
    @Override void close();
}

record Account(String no, boolean poll) {}

/** 驱动用它表示「过一会儿可能就好」，比如网络超时。 */
final class Temporary extends RuntimeException {
    Temporary(String msg, Throwable cause) { super(msg, cause); }
}

abstract class BankDriver {
    abstract String code();
    // 规则 1：公共校验在 final 入口
    final Subscription open(Account account) {
        if (account.no() == null || account.no().isBlank()) throw new IllegalArgumentException("账号为空");
        Subscription s = account.poll() ? ((Pollable) this).openPoll(account) : doOpen(account);
        return Objects.requireNonNull(s, "驱动没有交回句柄");
    }
    protected abstract Subscription doOpen(Account account);
}

/** 可选能力：能不能由对方轮询拉单。 */
interface Pollable { Subscription openPoll(Account account); }

final class Channels {
    private static final int MAX_TRIES = 3;
    private final BankDriver driver;
    private final Map<String, Subscription> open = new LinkedHashMap<>();

    Channels(BankDriver driver, List<Account> planned) {
        this.driver = driver;
        requireSupported(planned);                          // 规则 4：启动时查能力
    }

    private void requireSupported(List<Account> accounts) {
        for (Account a : accounts)
            if (a.poll() && !(driver instanceof Pollable))
                throw new IllegalStateException(driver.code() + " 不支持轮询: " + a.no());
    }

    synchronized void openAll(List<Account> accounts) {
        requireSupported(accounts);                         // 规则 4：一个都还没开就拒绝
        Map<String, Subscription> fresh = new LinkedHashMap<>();
        try {
            for (Account a : accounts) {
                // 规则 8：不重复开通
                if (open.containsKey(a.no()) || fresh.containsKey(a.no()))
                    throw new IllegalStateException("重复开通: " + a.no());
                fresh.put(a.no(), openWithRetry(a));
            }
        } catch (RuntimeException | Error e) {
            // 规则 3：撤掉本次已开的，保留原异常
            fresh.forEach((no, s) -> {
                try { s.close(); }
                catch (RuntimeException c) { e.addSuppressed(c); open.put(no, s); }   // 没关掉的留在表里
            });
            throw e;
        }
        open.putAll(fresh);
    }

    private Subscription openWithRetry(Account a) {
        for (int i = 1; ; i++) {
            try {
                return driver.open(a);
            } catch (Temporary e) {                         // 规则 5：只重试暂时性故障，其余直接抛
                if (i >= MAX_TRIES) throw e;                // 规则 6：有上限
            }
        }
    }

    synchronized void closeAll() {
        RuntimeException first = null;
        // 规则 7：一个关失败，其余照关；没关掉的留在表里，可以再调
        for (Iterator<Subscription> it = open.values().iterator(); it.hasNext(); ) {
            try { it.next().close(); it.remove(); }
            catch (RuntimeException e) { if (first == null) first = e; else first.addSuppressed(e); }
        }
        if (first != null) throw first;
    }
}

final class MerchantOnboarding {                            // 调用方：商户开户审批通过之后、事务外
    private final Channels channels;
    MerchantOnboarding(Channels channels) { this.channels = channels; }
    void approved(List<Account> accounts) { channels.openAll(accounts); }
}

final class Wiring {
    // planned：配置里所有商户的账户，带着要不要轮询
    static MerchantOnboarding onboarding(BankDriver driver, List<Account> planned) {
        Channels channels = new Channels(driver, planned);
        Runtime.getRuntime().addShutdownHook(new Thread(channels::closeAll));
        return new MerchantOnboarding(channels);
    }
}
```

### 边界情况

- 空输入或 null：空账户清单什么也不做；账号为空抛异常。
- 重复或重入：已开过或本次清单内重复都报错，并撤掉本次已开的。
- 并发：开通和关闭用同一把锁，会互相等；账户多或开通慢时业务里要改成按账户加锁。
- 失败或超时后结果不明：开通超时后银行侧可能已建立，骨架没有处理；驱动要用账号做幂等键，重开不产生第二份。
- 上限：暂时性故障每个账户最多开 3 次，不等待；要退避就在循环里加。`doOpen` 中途失败时，它自己建了一半的东西要自己清掉。
- 长时间运行：句柄一直留在表里，进程退出时钩子调 `closeAll`；断线重连归驱动自己。

### 和规格卡不一样的地方

- 规格卡的扩展点返回裁决码；本页返回一个有生命周期的句柄。建立长期资源时听本页。
- 框架开了重试时没有次数上限、建失败返回占位句柄。业务代码听本页规则 6：有上限、失败就报。
- 框架可选能力走到时才抛不支持；规格卡要求接入时校验。业务代码听规格卡（本页规则 4 照它）。
