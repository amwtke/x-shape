# 长连接断了按间隔一直重连到能用（DefaultMessageListenerContainer）

[← 返回](README.md) · [规格卡](../../../shapes/S44-backoff-retry.md) · 实例 [`Z18-08`](cases/Z18-08.md)、[`Z19-32`](cases/Z19-32.md)，均部分 · [直接看「照着写」](#照着写)

属于 S44 退避重试里没人等结果的那一种：没有调用者，目标是让连接恢复可用，通常不设次数上限。和旁边两个变体的区别：没有冲突凭据（非 S13），不换手段（非 S12）。

## 什么时候照它写

一条长期连接（消息订阅、推送通道）断了要自己连回来。业务例子：订单系统订阅支付渠道的到账推送，网络一断就按间隔重连，连回来后补查断线期间的到账。
什么时候别用：有调用者在等这次结果，改用 [瞬时故障退避重试](S44-retry-with-backoff.md)；连不上要换另一种方式连，改用 [换下一种](S12-transport-fallback.md)。

## 框架固定的流程

JMS 监听容器的恢复环：刷新连接再验证能用（队列建一个测试消费者，主题只解析目的地），成功才跳出。

<!-- src: spring-jms/src/main/java/org/springframework/jms/listener/DefaultMessageListenerContainer.java:1142-1158 -->
```java
protected void refreshConnectionUntilSuccessful() {
	BackOffExecution execution = this.backOff.start();
	while (isRunning()) {
		try {
			if (sharedConnectionEnabled()) {
				refreshSharedConnection(this::validateRefreshedConnection);
			}
			else {
				Connection con = createConnection();
				try {
					validateRefreshedConnection(con);
				}
				finally {
					JmsUtils.closeConnection(con);
				}
			}
			logger.debug("Successfully refreshed JMS Connection");
```

失败就问退避器；它说停，整个容器停掉（恢复中等待被打断过、接着又失败，也按停处理）。

<!-- src: spring-jms/src/main/java/org/springframework/jms/listener/DefaultMessageListenerContainer.java:1187-1193 -->
```java
		if (!applyBackOffTime(execution)) {
			logger.error("Stopping container for destination '" + getDestinationDescription() +
					"': back-off policy does not allow for further attempts.");
			stop();
		}
	}
}
```

多个消费任务同时发现坏了，只让一个去恢复：比对「恢复记号」，记号已换说明别人做过了。

<!-- src: spring-jms/src/main/java/org/springframework/jms/listener/DefaultMessageListenerContainer.java:1383-1399 -->
```java
if (!exhausted) {
	recoveryLock.lock();
	try {
		if (this.lastRecoveryMarker == DefaultMessageListenerContainer.this.currentRecoveryMarker) {
			handleListenerSetupFailure(ex, alreadyHandled);
			recoverAfterListenerSetupFailure();
			DefaultMessageListenerContainer.this.currentRecoveryMarker = new Object();
			recovered = true;
		}
	}
	finally {
		recoveryLock.unlock();
	}
}
if (!recovered) {
	handleListenerSetupFailure(ex, true);
}
```

任务第一次出错不等就恢复；连续出错才先等（`:1360-1381`）。一次接收正常返回（没收到消息也算）才把退避清掉（`:1494-1497`），所以只是刷新成功、一收就抛错的情况，间隔不会归零。

## 实现者写什么

使用者给退避策略（默认固定 5 秒、不限次数）和异常监听器。反应式 TCP 客户端的同类写法更小，只问一个间隔，返回 null 就停：

<!-- src: spring-messaging/src/main/java/org/springframework/messaging/tcp/reactor/ReactorNettyTcpClient.java:226-229 -->
```java
private Publisher<? extends Long> reconnect(Integer attempt, ReconnectStrategy reconnectStrategy) {
	Long time = reconnectStrategy.getTimeToNextAttempt(attempt);
	return (time != null ? Mono.delay(Duration.ofMillis(time), this.scheduler) : Mono.empty());
}
```

等待要能被停机打断。框架用条件变量等，`stop()` 会唤醒它：

<!-- src: spring-jms/src/main/java/org/springframework/jms/listener/DefaultMessageListenerContainer.java:1269-1283 -->
```java
this.lifecycleLock.lock();
try {
	this.lifecycleCondition.await(interval, TimeUnit.MILLISECONDS);
}
catch (InterruptedException interEx) {
	// Re-interrupt current thread, to allow other threads to react.
	Thread.currentThread().interrupt();
	if (this.recovering) {
		this.interrupted = true;
	}
}
finally {
	this.lifecycleLock.unlock();
}
return true;
```

## 写错了谁来拦

几乎没人拦。运行时只记错误日志：每次刷新连接失败记一条，退避说停时记一条并停容器，所有消费任务都挂起时要求人工 `start()`。

框架的坑：

- 恢复环里退避给出停止后容器就停了，不会自己再起来。单个消费任务连续出错把自己的退避用完，只是这个任务不再排期（`:1369-1378`、`:1413-1420`）。
- 退避等待用的条件变量，别的消费任务启停时也会唤醒它（`signalAll`），实际间隔可能比配置的短（从代码看）。
- 默认间隔固定、没有抖动，多个实例会在同一节奏上一起重连（推断）。
- `ReconnectStrategy` 返回 0 会紧密重连，只断言策略非空。
- STOMP 中继写死 `new FixedIntervalReconnectStrategy(5000)`（`StompBrokerRelayMessageHandler.java:458`），在那里换不了。
- `SimpleMessageListenerContainer` 出错只刷新一次，不循环。
- 断线期间错过的数据，重连逻辑不管。

## 照着写

### 规则

1. 间隔从小到大，有下限、上限和抖动；启动时校验下限大于零。检查：配 0，启动失败。
2. 同一时刻只有一个恢复在跑。每条连接带代号，旧代号的报错直接忽略。检查：同一连接连报两次错，只排一次重连。
3. 连上并订阅成功、补查完，才算恢复。
4. 收到数据或连接稳住一段时间，才把失败次数清零；刚连上不清。检查：让它连上就断，间隔仍然越来越长。
5. 停机能取消正在等的重连，停了之后不再连。
6. 设了次数上限的，到顶进入明确的「已放弃」状态并告警，能人工重新启动；不设上限的要写明，并记录每次失败。
7. 恢复后从最后处理到的位置补查，按业务单号幂等处理。检查：同一笔到账推两次，只记一次。

### 骨架

示意，已编译，未运行（Java 21）。

<!-- skel -->
```java
import java.time.Duration;
import java.util.List;
import java.util.concurrent.*;
import java.util.function.Consumer;

record Paid(long seq, String orderId) {}
interface Session { void close(); }
interface Feed {
    /** 返回时已订阅成功；实现要自己设连接超时。 */
    Session open(Consumer<Paid> onData, Consumer<Throwable> onLost) throws Exception;
    /** seq 之后的全部（分页要翻完），按 seq 从小到大。 */
    List<Paid> since(long seq) throws Exception;
}
interface Orders {
    long lastSeq();                                    // 落库的位置
    void markPaid(Paid p);                             // 按订单号幂等，同时记下 seq
}
interface Alarm { void raise(String what, Throwable cause); }
record Backoff(Duration min, Duration max, int maxAttempts) {
    Backoff {                                          // 规则 1：启动时校验
        if (min.toMillis() < 1 || max.compareTo(min) < 0 || maxAttempts < 1)
            throw new IllegalArgumentException("退避配置不合法");
    }
    long delayMs(int failures) {
        long base = Math.min(max.toMillis(), min.toMillis() << Math.min(failures - 1, 20));
        long d = base + ThreadLocalRandom.current().nextLong(base / 4 + 1);   // 第一次也要抖
        return d <= max.toMillis() ? d : Math.max(min.toMillis(), 2 * base - d);  // 超上限就往下抖
    }
}

/** 所有状态只在一个线程上读写，回调一律投递过来。 */
final class PaymentListener implements AutoCloseable {
    private final ScheduledThreadPoolExecutor loop = new ScheduledThreadPoolExecutor(1);
    private final Feed feed;
    private final Orders orders;
    private final Backoff backoff;
    private final Alarm alarm;
    private volatile boolean closed;
    private volatile boolean gaveUp;                   // 规则 6：明确的「已放弃」
    private Future<?> pending;                         // 排队中的那一次重连
    private Session session;
    private int generation;
    private int failures;

    PaymentListener(Feed feed, Orders orders, Backoff backoff, Alarm alarm) {
        this.feed = feed; this.orders = orders;
        this.backoff = backoff; this.alarm = alarm;
        // 规则 5：shutdown 时丢掉排队中的重连
        loop.setExecuteExistingDelayedTasksAfterShutdownPolicy(false);
    }

    /** 启动调一次；放弃之后人工再调。 */
    void start() {
        post(() -> { if (session == null) { failures = 0; gaveUp = false; connect(); } });
    }
    boolean gaveUp() { return gaveUp; }                // 给健康检查看

    private void connect() {
        if (closed || session != null) return;         // 规则 2、5
        if (pending != null) pending.cancel(false);    // 规则 2：人工 start 时撤掉排队的，不留两条链
        int gen = ++generation;
        try {
            session = feed.open(p -> post(() -> onData(gen, p)), e -> post(() -> lost(gen, e)));
            // 规则 3、7：补查完才算恢复
            feed.since(orders.lastSeq()).forEach(orders::markPaid);
            // 规则 4：撑过一个最长间隔才清零
            loop.schedule(() -> { if (gen == generation) failures = 0; }, backoff.max().toMillis(), TimeUnit.MILLISECONDS);
        } catch (Exception e) {
            lost(gen, e);
        }
    }

    private void onData(int gen, Paid p) {
        if (gen != generation) return;
        try {
            orders.markPaid(p);                        // 规则 7
            failures = 0;                              // 规则 4
        } catch (RuntimeException e) {
            lost(gen, e);                              // 处理不了就断开，重连后从原位置补查
        }
    }

    private void lost(int gen, Throwable cause) {
        if (gen != generation || closed) return;       // 规则 2：旧连接的报错
        generation++;
        closeSession();
        failures++;
        // 规则 6：到顶就放弃并告警
        if (failures > backoff.maxAttempts()) {
            gaveUp = true;
            alarm.raise("到账订阅已放弃，需人工启动", cause);
            return;
        }
        // 先排下一次再告警：告警抛错不能让重连断掉
        if (!closed) pending = loop.schedule(this::connect, backoff.delayMs(failures), TimeUnit.MILLISECONDS);
        alarm.raise("到账订阅第 " + failures + " 次失败", cause);
    }

    private void closeSession() {
        Session s = session;
        session = null;
        if (s != null) try { s.close(); } catch (RuntimeException ignored) {}
    }
    private void post(Runnable r) {
        try { loop.execute(r); } catch (RejectedExecutionException stopping) {}
    }

    @Override
    public void close() {
        closed = true;
        post(this::closeSession);
        loop.shutdown();                               // 规则 5
    }
}

final class Wiring {
    static PaymentListener payments(Feed feed, Orders orders, Alarm alarm) {
        Backoff b = new Backoff(Duration.ofSeconds(1), Duration.ofMinutes(1), Integer.MAX_VALUE); // 规则 6：不设上限
        PaymentListener listener = new PaymentListener(feed, orders, b, alarm);
        listener.start();
        return listener;
    }
}
```

### 边界情况

- 空输入或 null：骨架没有处理，适配器要保证推来的到账和补查结果不含 null。
- 重复或重入：补查和推送可能重叠，靠 `markPaid` 幂等。
- 并发：状态只在一个线程上改。多实例各连各的，会各收一份，同样靠幂等；只许一个实例订阅的，业务里要另做选主。
- 失败或超时后结果不明：`markPaid` 抛错就断开重来，从库里的位置补查。`seq` 只能在处理成功时前移。一条永远处理不了的数据会卡住后面的，骨架没有处理，业务里要隔离到死信。
- 数量或时间上限：间隔有上限；次数可配。推来的数据在内存队列里排着，没有上限，量大要另做限流。
- 长时间运行：`open` 和 `since` 要有超时，卡住会让整个循环停住。断线太久超出对方可补查范围的，要靠对账。停机时若正卡在 `open` 里，要等它超时返回。

### 和规格卡不一样的地方

- 框架默认固定间隔、不带抖动，规格卡 R3、R4 要求递增、封顶、抖动。听规格卡（本页规则 1 同此）。
- 规格卡硬规则 4 要求单次超时必给。本页只在骨架注释和边界情况里提醒要设超时，骨架不校验。听规格卡：连接和补查的超时都显式配置。
- 规格卡 R1、硬规则 1 要求失败分类，确定做不成的立刻停。本页骨架不看失败原因，一律重连。听规格卡：账号密码错这类停下并告警。
- 规格卡第 2 节要求处置先调、调成了再记「已处置」，至少调一次。本页骨架先置 `gaveUp` 再告警，告警只调一次。听规格卡。
