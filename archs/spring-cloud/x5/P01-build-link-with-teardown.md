# 建链路分几步，半路失败就拆掉（AbstractMessageChannelBinder）

[← 返回](README.md) · [规格卡](../../../shapes/examples/P01-myluncher.md) · 实例 [`Z23-06`](cases/Z23-06.md)，部分 · [`Z23-05`](cases/Z23-05.md)，部分

## 什么时候照它写

建一条链路要连做好几步，步骤和顺序对所有类型一样，只有其中一两步各不相同；做到一半失败，不能留下半条链路。
业务例子：订单系统为每个支付渠道开一条回调接收链路：声明队列、开死信发送端、造监听器（各渠道不同）、启动监听。
别用：没有任何东西需要拆时，用[步骤写死、子类覆盖](../../spring/x5/P01-fixed-steps-with-overrides.md)。步骤个数运行时才定时，看 [S09](../../../shapes/S09-scoped-resource.md)。

## 框架固定的流程

消费端的建立方法是 `final`。先让供给器备好目的地，再调子类钩子造端点，接通道、跑定制器、初始化、按开关启动。

<!-- src: spring-cloud-stream/core/spring-cloud-stream/src/main/java/org/springframework/cloud/stream/binder/AbstractMessageChannelBinder.java:615-635 -->
```java
public final Binding<MessageChannel> doBindConsumer(String name, String group,
		MessageChannel inputChannel, final C properties) throws BinderException {
	MessageProducer consumerEndpoint = null;
	ConsumerDestination provisionedDestination = null;
	try {
		ConsumerDestination destination = this.provisioningProvider
				.provisionConsumerDestination(name, group, properties);
		provisionedDestination = destination;

		if (HeaderMode.embeddedHeaders.equals(properties.getHeaderMode())) {
			enhanceMessageChannel(inputChannel);
		}
		consumerEndpoint = createConsumerEndpoint(destination, group, properties);
		consumerEndpoint.setOutputChannel(inputChannel);
		this.consumerCustomizer.configure(consumerEndpoint, name, group);
		if (consumerEndpoint instanceof InitializingBean initializingConsumerEndpoint) {
			initializingConsumerEndpoint.afterPropertiesSet();
		}
		if (properties.isAutoStartup() && consumerEndpoint instanceof Lifecycle consumerEndpointWithLifecycle) {
			consumerEndpointWithLifecycle.start();
		}
```

建立中途抛出 `Exception`：先停端点，再按目的地名字拆掉错误通道那一套设施（拆设施时的新异常挂到原异常上），最后抛出。

<!-- src: spring-cloud-stream/core/spring-cloud-stream/src/main/java/org/springframework/cloud/stream/binder/AbstractMessageChannelBinder.java:694-715 -->
```java
catch (Exception e) {
	if (consumerEndpoint instanceof Lifecycle consumerEndpointWithLifecycle) {
		consumerEndpointWithLifecycle.stop();
	}
	if (provisionedDestination != null) {
		try {
			destroyErrorInfrastructure(provisionedDestination, group, properties);
		}
		catch (Exception ex) {
			e.addSuppressed(ex);
		}
	}
	if (e instanceof BinderException binderException) {
		throw binderException;
	}
	else if (e instanceof ProvisioningException provisioningException) {
		throw provisioningException;
	}
	else {
		throw new BinderException("Exception thrown while starting consumer: ", e);
	}
}
```

正常解绑走另一处：先停端点，然后销毁端点，调子类的解绑钩子，拆错误设施。

<!-- src: spring-cloud-stream/core/spring-cloud-stream/src/main/java/org/springframework/cloud/stream/binder/AbstractMessageChannelBinder.java:676-688 -->
```java
protected void afterUnbind() {
	try {
		if (getEndpoint() instanceof DisposableBean disposableEndpoint) {
			disposableEndpoint.destroy();
		}
	}
	catch (Exception e) {
		AbstractMessageChannelBinder.this.logger.error(
				"Exception thrown while unbinding " + toString(), e);
	}
	afterUnbindConsumer(destination, this.group, properties);
	destroyErrorInfrastructure(destination, this.group, properties);
}
```

生产端（`doBindProducer`）也是同样的写法：`final` 总方法加一个手写的清理方法。

## 实现者写什么

消费端必填一个抽象方法：造出消费端点。要在解绑时收自己的东西，再覆盖 `afterUnbindConsumer`（缺省什么也不做，只在解绑时调）。

<!-- src: spring-cloud-stream/core/spring-cloud-stream/src/main/java/org/springframework/cloud/stream/binder/AbstractMessageChannelBinder.java:844-856 -->
```java
protected abstract MessageProducer createConsumerEndpoint(
		ConsumerDestination destination, String group, C properties) throws Exception;

/**
 * Invoked after the unbinding of a consumer. The binder implementation can override
 * this method to provide their own logic (e.g. for cleaning up destinations).
 * @param destination the consumer destination
 * @param group the consumer group
 * @param consumerProperties the consumer properties
 */
protected void afterUnbindConsumer(ConsumerDestination destination, String group,
		C consumerProperties) {
}
```

## 写错了谁来拦

编译器只查抽象方法有没有写。运行时异常多数包成 `BinderException` 抛出。

框架的坑：

- 端点变量要等钩子返回才赋值。钩子内部建了东西又抛错，基类手里没有引用，钩子要自己收（按名字登记的错误设施除外，基类会拆）。
- 供给出来的目的地（队列、主题）失败时基类不删（推断：通常要留着下次复用）。
- 拆什么是手写的，不是每步登记。子类多建一样东西，失败路径和解绑路径都要自己想到。

## 照着写

### 规则

1. 总方法声明为 `final`，可变的步骤开成抽象方法。检查：子类改不了顺序，也跳不过清理。
2. 每建成一样，立刻把拆法登记进本次的清单；不靠事后判断哪个字段非空。检查：清单里的项和建出来的东西一一对应。
3. 子类钩子里建多样东西时，建一样登记一样（清单传给钩子）。检查：钩子第二步抛错，第一步建的会被关。
4. 按登记反序拆，每项单独 `try`，拆除的错误挂到原异常上。检查：让一个拆除抛错，其余照拆，调用方看到的仍是原异常。
5. 失败回退要接住 `Error`。检查：钩子抛 `Error`，已建的照样关。
6. 别人也在用的、或本来就该长期存在的东西（队列、主题）做成可重复声明，失败时不删。检查：清单里没有删队列。
7. 启动这类步骤先登记拆法再启动，停止方法要能对没启动完的对象调用。检查：`start` 抛错后 `stop` 被调过一次。
8. 正常关闭和失败回退用同一份清单，关两次无害。检查：连调两次 `close`，每样只拆一次。

### 骨架

示意，已编译，未运行（Java 21）。

<!-- skel -->
```java
import java.util.*;

interface DeadLetterSender { void send(String body); void close(); }
interface Listener { void start(); void stop(); }
interface ChannelClient { Listener listen(String queue, DeadLetterSender deadLetter); void close(); }
interface Broker {
    String ensureQueue(String channelId);          // 规则 6：重复声明无害，从不在回退里删
    DeadLetterSender openDeadLetter(String queue);
}

final class Teardown implements AutoCloseable {
    private final Deque<Runnable> undos = new ArrayDeque<>();

    void add(Runnable undo) { undos.push(Objects.requireNonNull(undo)); }

    // 规则 4：反序，单项隔离
    synchronized List<Throwable> run() {
        List<Throwable> errors = new ArrayList<>();
        while (!undos.isEmpty()) {
            try {
                undos.pop().run();
            } catch (RuntimeException | Error e) {
                errors.add(e);
            }
        }
        return errors;
    }

    // 规则 8：弹空以后再关什么也不做
    @Override public void close() {
        List<Throwable> errors = run();
        if (!errors.isEmpty()) {
            var failure = new IllegalStateException("链路关闭不完整");
            errors.forEach(failure::addSuppressed);
            throw failure;
        }
    }
}

abstract class ChannelLinkBuilder {
    private final Broker broker;
    ChannelLinkBuilder(Broker broker) { this.broker = Objects.requireNonNull(broker); }

    // 规则 1：顺序和清理只在这里
    final Teardown open(String channelId) {
        if (channelId == null || channelId.isBlank()) throw new IllegalArgumentException("渠道号为空");
        var teardown = new Teardown();
        try {
            String queue = broker.ensureQueue(channelId);
            DeadLetterSender deadLetter = broker.openDeadLetter(queue);
            teardown.add(deadLetter::close);       // 规则 2：建成就登记
            Listener listener = createListener(queue, deadLetter, teardown);
            teardown.add(listener::stop);          // 规则 7：先登记再启动
            listener.start();
            return teardown;
        } catch (RuntimeException | Error e) {     // 规则 5
            teardown.run().forEach(e::addSuppressed);
            throw e;
        }
    }

    protected abstract Listener createListener(String queue, DeadLetterSender deadLetter, Teardown teardown);
}

final class CardLinkBuilder extends ChannelLinkBuilder {
    private final java.util.function.Supplier<ChannelClient> connect;
    CardLinkBuilder(Broker broker, java.util.function.Supplier<ChannelClient> connect) {
        super(broker);
        this.connect = Objects.requireNonNull(connect);
    }

    @Override protected Listener createListener(String queue, DeadLetterSender deadLetter, Teardown teardown) {
        ChannelClient client = connect.get();
        teardown.add(client::close);               // 规则 3：下一句抛错，客户端照样关
        return client.listen(queue, deadLetter);
    }
}

final class PaymentCallbackService implements AutoCloseable {
    private final Map<String, ChannelLinkBuilder> builders;
    private final Map<String, Teardown> open = new LinkedHashMap<>();
    private boolean closed;

    PaymentCallbackService(Map<String, ChannelLinkBuilder> builders) { this.builders = Map.copyOf(builders); }

    synchronized void enable(String channelId) {
        if (closed) throw new IllegalStateException("正在停机");
        if (open.containsKey(channelId)) return;
        ChannelLinkBuilder builder = builders.get(channelId);
        if (builder == null) throw new IllegalArgumentException("没有这个渠道: " + channelId);
        open.put(channelId, builder.open(channelId));
    }

    synchronized void disable(String channelId) {
        Teardown link = open.remove(channelId);
        if (link != null) link.close();
    }

    @Override public synchronized void close() {
        closed = true;
        var errors = new ArrayList<Throwable>();
        open.values().forEach(link -> errors.addAll(link.run()));
        open.clear();
        errors.forEach(e -> System.getLogger("links").log(System.Logger.Level.ERROR, "关闭链路失败", e));
    }
}

final class PaymentApp {
    static PaymentCallbackService boot(Broker broker, java.util.function.Supplier<ChannelClient> connect) {
        var service = new PaymentCallbackService(Map.of("card", new CardLinkBuilder(broker, connect)));
        Runtime.getRuntime().addShutdownHook(new Thread(service::close));
        service.enable("card");                    // 开不起来就让启动失败
        return service;
    }
}
```

### 边界情况

- 空输入或 null：渠道号空、未知渠道直接抛错，什么都没建。
- 重复或重入：已开的渠道再开直接返回；停用没开的渠道什么也不做；停机后再开直接抛错。
- 并发：`enable`、`disable`、`close` 串行。渠道很多、建得很慢时，改成按渠道加锁。
- 失败或超时后结果不明：`ensureQueue` 可重复做。某一步超时但可能已建出东西时，该步内部要先关掉再抛。
- 数量或时间上限：骨架没有处理单步超时，各客户端自己要设超时。
- 长时间运行：链路断线重连不在本页；清单只在内存，进程被杀靠服务端回收连接。

### 和规格卡不一样的地方

- 步骤是固定的几行代码，不是带顺序号的步骤对象。步骤不会增减时照本页。
- 规格卡的顺序链不讲撤销。这里要撤销，写法按 [S09](../../../shapes/S09-scoped-resource.md) 的「拿到就登记」听规格卡。
- 框架的拆除是手写在捕获块里的。业务代码不照框架，用一份清单，见规则 2。
