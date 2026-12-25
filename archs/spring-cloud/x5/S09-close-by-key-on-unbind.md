# 按键建的客户端，下线或停机时关（DlqErrorMessageHandler）

[← 返回](README.md) · [规格卡](../../../shapes/S09-scoped-resource.md) · 实例 [`Z25-11`](cases/Z25-11.md)，部分 · [`R09+1`](cases/R09+1.md)，部分

## 什么时候照它写

按商户、租户、目的地现建出一批长期持有的客户端或生产者，个数运行时才知道；某个键下线要关它那份，服务停机要全关。
业务例子：每个商户一个支付渠道客户端（各自的证书和连接池），商户解约时关掉，停机时全部关掉。
别用：资源只活一次请求，用[请求结束时归还](../../spring/x5/S09-request-destruction-callback.md)。借来马上还，用[当场就还](../../spring/x5/S09-template-borrow-return.md)。

## 框架固定的流程

建死信处理器时，有事务就借事务管理器的生产者工厂，没有才自建一个。

<!-- src: spring-cloud-stream/binders/kafka-binder/spring-cloud-stream-binder-kafka/src/main/java/org/springframework/cloud/stream/binder/kafka/KafkaMessageChannelBinder.java:1260-1263 -->
```java
ProducerFactory<?, ?> producerFactory = transMan != null
		? transMan.getProducerFactory()
		: getProducerFactory(null, producerProperties,
				destination.getName() + ".dlq.producer", destination.getName());
```

只有自建的才按目的地记进登记表。借来的不归这里关。

<!-- src: spring-cloud-stream/binders/kafka-binder/spring-cloud-stream-binder-kafka/src/main/java/org/springframework/cloud/stream/binder/kafka/KafkaMessageChannelBinder.java:1301-1305 -->
```java
if (transMan == null && destination != null) {
	this.dlqErrorMessageHandlers
			.computeIfAbsent(destination, key -> new CopyOnWriteArrayList<>())
			.add(errorMessageHandler);
}
```

两条归还路径：某个目的地解绑后关它那一组；绑定器销毁时把剩下的全关。取出时整组从表里摘掉。

<!-- src: spring-cloud-stream/binders/kafka-binder/spring-cloud-stream-binder-kafka/src/main/java/org/springframework/cloud/stream/binder/kafka/KafkaMessageChannelBinder.java:1311-1332 -->
```java
@Override
protected void afterUnbindConsumer(ConsumerDestination destination, String group,
		ExtendedConsumerProperties<KafkaConsumerProperties> consumerProperties) {
	destroyDlqErrorMessageHandlers(destination);
}

@Override
public void destroy() {
	for (ConsumerDestination destination : new ArrayList<>(this.dlqErrorMessageHandlers.keySet())) {
		destroyDlqErrorMessageHandlers(destination);
	}
}

private void destroyDlqErrorMessageHandlers(ConsumerDestination destination) {
	if (destination == null) {
		return;
	}
	List<DlqErrorMessageHandler> handlers = this.dlqErrorMessageHandlers.remove(destination);
	if (handlers != null) {
		handlers.forEach(DlqErrorMessageHandler::destroy);
	}
}
```

## 实现者写什么

每个处理器自己的关闭方法：`compareAndSet` 保证只做一次，从表里摘掉自己，关工厂，关闭抛错只记日志。处理器若注册成了 bean，拆错误设施时容器销毁它也会走到这里，重复调用靠「只做一次」兜住。

<!-- src: spring-cloud-stream/binders/kafka-binder/spring-cloud-stream-binder-kafka/src/main/java/org/springframework/cloud/stream/binder/kafka/KafkaMessageChannelBinder.java:1876-1898 -->
```java
public void destroy() {
	if (this.destroyed.compareAndSet(false, true)) {
		if (this.destination != null) {
			List<DlqErrorMessageHandler> handlers = KafkaMessageChannelBinder.this.dlqErrorMessageHandlers
					.get(this.destination);
			if (handlers != null) {
				handlers.remove(this);
				if (handlers.isEmpty()) {
					KafkaMessageChannelBinder.this.dlqErrorMessageHandlers.remove(this.destination, handlers);
				}
			}
		}
		if (this.ownedProducerFactory instanceof DisposableBean disposableProducerFactory) {
			try {
				disposableProducerFactory.destroy();
			}
			catch (Exception ex) {
				KafkaMessageChannelBinder.this.logger.error(
						"Error destroying the DLQ producer factory bean: ", ex);
			}
		}
	}
}
```

## 写错了谁来拦

没有检查。漏登记不会报错，只会在很多次上下线以后看到连接越积越多（推断）。

框架的坑：

- 别人没法往这张表里登记自己的资源，它只管死信生产者这一类。
- 不讲关闭顺序。资源之间有依赖时要自己排。
- Kafka Streams 那一支（`R09+1`）是另写的一份登记和关闭，两处规则要分别维护。

## 照着写

### 规则

1. 建出来和登记进表是同一个原子操作。检查：建和放表都在按键的 `computeIfAbsent` 里，中间没有别的步骤。
2. 只登记自己建的；外面传进来共用的不登记、不关。检查：共享客户端的 `close` 从不被调。
3. 键要能区分归属：两个独立的使用者不能共用一个会被对方关掉的键。检查：关一个键不影响别的使用者（不在骨架里）。
4. 下线和停机两条路走同一个关闭方法，先从表里摘掉再关。检查：两条路同时到，只关一次。
5. 一个关闭抛错记下来，接着关其余的。检查：让第一个抛错，其余仍关。
6. 整体关闭开始后不再新建。检查：关闭后再取直接报错。
7. 正在用着的不能被抽走：关之前等在用的调用结束。检查：调用进行中解约，调用正常返回后才关。

### 骨架

示意，已编译，未运行（Java 21）。

<!-- skel -->
```java
import java.util.*;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.locks.*;
import java.util.function.Function;

interface PayClient { String refund(String orderNo, long cents); void close(); }

final class PayClientRegistry implements AutoCloseable {
    private static final System.Logger LOG = System.getLogger("pay-clients");

    private static final class Entry {
        final PayClient client;
        final ReadWriteLock inUse = new ReentrantReadWriteLock();
        boolean closed;
        Entry(PayClient client) { this.client = client; }
    }

    private final Function<String, PayClient> factory;
    private final Map<String, Entry> entries = new ConcurrentHashMap<>();
    private final ReadWriteLock gate = new ReentrantReadWriteLock();
    private boolean shuttingDown;                      // 由 gate 保护

    // 规则 2：表里只有 factory 现造的
    PayClientRegistry(Function<String, PayClient> factory) { this.factory = Objects.requireNonNull(factory); }

    <T> T call(String merchantId, Function<PayClient, T> action) {
        Objects.requireNonNull(merchantId);
        while (true) {
            Entry entry = obtain(merchantId);
            entry.inUse.readLock().lock();
            try {
                if (entry.closed) continue;            // 刚被摘掉，重新取
                return action.apply(entry.client);
            } finally {
                entry.inUse.readLock().unlock();
            }
        }
    }

    private Entry obtain(String merchantId) {
        gate.readLock().lock();
        try {
            if (shuttingDown) throw new IllegalStateException("正在停机");   // 规则 6
            // 规则 1：建和登记一步完成
            return entries.computeIfAbsent(merchantId, id -> new Entry(Objects.requireNonNull(factory.apply(id))));
        } finally {
            gate.readLock().unlock();
        }
    }

    void offboard(String merchantId) {
        Entry entry = entries.remove(merchantId);      // 规则 4：先摘再关
        if (entry != null) closeQuietly(merchantId, entry);
    }

    @Override public void close() {
        gate.writeLock().lock();                       // 规则 6：等在建的建完，之后不再建
        try {
            shuttingDown = true;
        } finally {
            gate.writeLock().unlock();
        }
        for (String id : List.copyOf(entries.keySet())) offboard(id);
    }

    private void closeQuietly(String merchantId, Entry entry) {
        entry.inUse.writeLock().lock();                // 规则 7：等在用的结束
        try {
            entry.closed = true;
            entry.client.close();
        } catch (RuntimeException | Error e) {         // 规则 5
            LOG.log(System.Logger.Level.ERROR, "关闭失败: " + merchantId, e);
        } finally {
            entry.inUse.writeLock().unlock();
        }
    }
}

final class RefundService {
    private final PayClientRegistry clients;
    RefundService(PayClientRegistry clients) { this.clients = clients; }

    String refund(String merchantId, String orderNo, long cents) {
        if (cents <= 0) throw new IllegalArgumentException("金额必须大于零");
        return clients.call(merchantId, client -> client.refund(orderNo, cents));
    }

    void onContractTerminated(String merchantId) { clients.offboard(merchantId); }
}

final class RefundApp {
    static RefundService boot(Function<String, PayClient> connectByMerchant) {
        var clients = new PayClientRegistry(connectByMerchant);
        Runtime.getRuntime().addShutdownHook(new Thread(clients::close));
        return new RefundService(clients);
    }
}
```

### 边界情况

- 空输入或 null：商户号 null 直接抛；工厂返回 null 不入表。
- 重复或重入：重复解约什么也不做。不要在 `action` 里解约同一个商户，读锁升不了写锁，会卡死。
- 并发：`computeIfAbsent` 保证一个键只建一次；建得慢时会挡住映射到同一桶的其他键。
- 失败或超时后结果不明：退款超时的结果按订单号向渠道查，与本页无关。客户端必须设超时，否则关闭会一直等。
- 数量或时间上限：骨架没有限制客户端个数；商户很多时加空闲淘汰，走同一个 `offboard`。
- 长时间运行：解约后又来请求会重新建一个。要挡住的话，先改商户状态、调用前查状态。

### 和规格卡不一样的地方

- 规格卡要求按获取的反序释放。这里各键互不依赖，顺序无所谓；有依赖时听规格卡。
- 框架关闭时不等在用的发送。业务代码按规则 7 做。
- 释放失败框架只记日志。需要对账的资源（额度、席位）另记补偿表，听规格卡。
