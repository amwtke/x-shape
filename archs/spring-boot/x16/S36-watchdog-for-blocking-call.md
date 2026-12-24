# 阻塞调用没超时，到点关连接（JmsHealthIndicator）

[← 返回](README.md) · [规格卡](../../../shapes/S36-request-deadline.md) · 实例 [`Z26-10`](cases/Z26-10.md)，部分 · [直接看「照着写」](#照着写)

缺什么：到点处置写死为关连接；每次检查临时起一个线程，只包住这一个调用。

## 什么时候照它写

要调一个没有超时参数的阻塞方法，它卡住就一直卡。业务例子：支付通道的老 SDK，`open()` 偶尔不返回，健康检查和扣款线程跟着挂住。
什么时候别用：客户端本身能配超时，直接配；对方做完要自己去问，照 [轮询到期限](S36-poll-until-deadline.md)。

## 框架固定的流程

每次先起一个守护线程，它在闩上限时等；主线程去调。到点闩还没放开，守护线程记警告并关连接：

<!-- src: module/spring-boot-jms/src/main/java/org/springframework/boot/jms/health/JmsHealthIndicator.java:87-110 -->
```java
void start() throws JMSException {
	Thread watchdog = new Thread(() -> {
		try {
			Duration startTimeout1 = JmsHealthIndicator.this.startTimeout;
			if (!this.latch.await(startTimeout1.toNanos(), TimeUnit.NANOSECONDS)) {
				JmsHealthIndicator.this.logger
					.warn(LogMessage.format("Connection failed to start within %s and will be closed.",
							DurationStyle.SIMPLE.print(startTimeout1)));
				closeConnection();
			}
		}
		catch (InterruptedException ex) {
			Thread.currentThread().interrupt();
		}
	}, "jms-health-indicator");
	watchdog.setDaemon(true);
	watchdog.start();
	try {
		this.connection.start();
	}
	finally {
		this.latch.countDown();
	}
}
```

关连接抛错直接忽略：

<!-- src: module/spring-boot-jms/src/main/java/org/springframework/boot/jms/health/JmsHealthIndicator.java:112-119 -->
```java
private void closeConnection() {
	try {
		this.connection.close();
	}
	catch (Exception ex) {
		// Continue
	}
}
```

能不能救回来，取决于「关掉连接会让 `start()` 返回」。这由消息客户端的实现决定，框架不检查（推断）。

## 实现者写什么

只能配时长。每次检查新建连接，用完由 `try` 关掉，不借共享连接：

<!-- src: module/spring-boot-jms/src/main/java/org/springframework/boot/jms/health/JmsHealthIndicator.java:69-75 -->
```java
@Override
protected void doHealthCheck(Health.Builder builder) throws Exception {
	try (Connection connection = this.connectionFactory.createConnection()) {
		new MonitoredConnection(connection).start();
		builder.up().withDetail("provider", connection.getMetaData().getJMSProviderName());
	}
}
```

## 写错了谁来拦

时长必须大于零，构造时断言：

<!-- src: module/spring-boot-jms/src/main/java/org/springframework/boot/jms/health/JmsHealthIndicator.java:61-67 -->
```java
public JmsHealthIndicator(ConnectionFactory connectionFactory, Duration startTimeout) {
	super("JMS health check failed");
	Assert.notNull(startTimeout, "'startTimeout' must not be null");
	Assert.isTrue(startTimeout.compareTo(Duration.ZERO) > 0, "'startTimeout' must be greater than 0");
	this.connectionFactory = connectionFactory;
	this.startTimeout = startTimeout;
}
```

其余没人拦：

- 超时后如果 `start()` 抛异常，它原样往外走，和别的连接错误分不开，要靠那条警告日志认。
- 关连接失败什么都不记，调用线程可能继续卡着。
- 只包住 `start()`。`createConnection()` 和后面取元数据卡住，看门狗不管。

## 照着写

### 规则

1. 先确认能配超时的地方都配了；剩下配不了的才起看门狗。关连接能让调用返回，要对着真客户端试过（不在骨架里）。
2. 每次调用用自己的连接，关过的连接不还回池子。检查：超时后下一次调用拿到的是新连接。
3. 「做完了」和「到点了」用一次 `compareAndSet` 定赢家，只有赢的一方动手。检查：两者同时到，不会既返回结果又关连接。
4. 看门狗赢了，不管调用是返回还是抛错，都翻成超时异常，原异常挂为 cause 或 suppressed；对方可能已经执行的操作按「结果不明」处理。检查：上层能用类型分出超时。
5. 看门狗是守护线程，一定能结束：调用一回来就放闩，再限时等它退出。检查：正常调用一千次后线程数不涨。
6. 关连接放在另一个线程里限时等，抛错或迟迟不完要记日志，不改变已经得到的结果。检查：让 `close` 抛错或永不返回，扣款仍按时返回、结果不变，日志里看得到。
7. 时长启动时校验为正。检查：配 0，启动失败。

### 骨架

示意，已编译；主路径、失败路径另写测试跑过（Java 21）。

<!-- skel -->
```java
import java.time.*;
import java.util.concurrent.*;
import java.util.concurrent.atomic.*;
interface Channel extends AutoCloseable {
    void open() throws Exception;                    // 没有超时参数
    String charge(String orderId) throws Exception;
    @Override void close();                          // 要求：别的线程调它能让上面两个返回；能重复、并发调
}
final class CallTimedOut extends Exception {
    CallTimedOut(String message, Throwable cause) { super(message, cause); }
}
interface Blocking<T> { T call() throws Exception; }
final class Watchdog {
    private static final System.Logger LOG = System.getLogger("watchdog");
    private enum State { RUNNING, DONE, TIMED_OUT }
    private final Duration limit;
    Watchdog(Duration limit) {
        // 规则 7
        if (!limit.isPositive()) throw new IllegalArgumentException("超时必须大于 0");
        this.limit = limit;
    }
    <T> T run(String what, AutoCloseable connection, Blocking<T> blocking) throws Exception {
        AtomicReference<State> state = new AtomicReference<>(State.RUNNING);
        CountDownLatch finished = new CountDownLatch(1);
        Thread dog = new Thread(() -> guard(what, connection, state, finished), "watchdog-" + what);
        dog.setDaemon(true);                         // 规则 5
        dog.start();                                 // 起不来就抛错，调用不会开始
        T result = null;
        Throwable failure = null;
        try {
            result = blocking.call();
        } catch (Throwable e) {
            failure = e;
        }
        boolean inTime = state.compareAndSet(State.RUNNING, State.DONE);   // 规则 3
        finished.countDown();                        // 规则 5
        join(what + " 看门狗迟迟不退", dog, Duration.ofSeconds(2));
        if (!inTime) {                               // 规则 4：连接已经或正在被关，结果不能用
            if (failure instanceof InterruptedException) Thread.currentThread().interrupt();
            throw new CallTimedOut(what + " 超过 " + limit.toMillis() + "ms", failure);
        }
        if (failure instanceof Exception e) throw e;
        if (failure instanceof Error e) throw e;
        return result;
    }
    private void guard(String what, AutoCloseable connection, AtomicReference<State> state,
            CountDownLatch finished) {
        try {
            if (finished.await(limit.toNanos(), TimeUnit.NANOSECONDS)) return;
        } catch (InterruptedException e) {
            Thread.currentThread().interrupt();      // 被要求退出：往下走，关掉连接，不留没人盯的调用
        }
        if (!state.compareAndSet(State.RUNNING, State.TIMED_OUT)) return;   // 规则 3
        LOG.log(System.Logger.Level.WARNING, what + " 超时，关闭连接");
        release(what, connection);
    }
    // 规则 6：close 自己也可能抛错或卡住
    void release(String what, AutoCloseable connection) {
        Thread closer = new Thread(() -> {
            try {
                connection.close();
            } catch (Exception e) {
                LOG.log(System.Logger.Level.ERROR, what + " 关闭连接失败", e);
            }
        }, "close-" + what);
        closer.setDaemon(true);
        closer.start();
        join(what + " 关闭迟迟不完", closer, Duration.ofSeconds(1));
    }
    // 规则 5：限时等线程退出，保留中断标记
    private void join(String warning, Thread thread, Duration wait) {
        boolean interrupted = Thread.interrupted();
        try {
            if (!thread.join(wait)) LOG.log(System.Logger.Level.ERROR, warning);
        } catch (InterruptedException e) {
            interrupted = true;
        }
        if (interrupted) Thread.currentThread().interrupt();
    }
}
enum PayResult { PAID, NOT_SENT, UNKNOWN }
final class Payments {
    private final Supplier channels;
    private final Watchdog watchdog;
    Payments(Supplier channels, Watchdog watchdog) { this.channels = channels; this.watchdog = watchdog; }
    static Payments wire(Supplier channels) {
        return new Payments(channels, new Watchdog(Duration.ofSeconds(5)));
    }
    PayResult pay(String orderId) {
        Channel channel;
        try {
            channel = channels.create();
        } catch (RuntimeException e) {
            return PayResult.NOT_SENT;
        }
        // 规则 2：一次一个新连接，出去就关
        try {
            try {
                watchdog.run("open", channel, () -> { channel.open(); return null; });
            } catch (Exception e) {
                keepInterrupt(e);
                return PayResult.NOT_SENT;           // 规则 4：扣款还没发出去
            }
            watchdog.run("charge", channel, () -> channel.charge(orderId));
            return PayResult.PAID;
        } catch (Exception e) {
            keepInterrupt(e);
            System.getLogger("pay").log(System.Logger.Level.WARNING, "扣款结果不明 " + orderId, e);
            return PayResult.UNKNOWN;                // 规则 4：发出去了，去查单，不重扣
        } finally {
            watchdog.release("pay", channel);        // 规则 6：关闭出问题不改结果、不拖住调用方
        }
    }
    private static void keepInterrupt(Exception e) {
        if (e instanceof InterruptedException) Thread.currentThread().interrupt();
    }
    interface Supplier { Channel create(); }
}
```

### 边界情况

- 空输入或 null：骨架没有处理，订单号要在入口校验。
- 重复或重入：同一订单扣两次靠幂等键防，骨架没有处理。
- 并发：每次调用各有一个状态、闩和线程，互不影响。高频调用改用一个共享的定时线程池，处置丢给别的线程做，免得一个慢 `close` 拖住别人。
- 失败或超时后结果不明：扣款超时记 `UNKNOWN`，先查单。
- 关连接卡住：调用返回后最多多等 1 秒左右，关闭线程留着。
- 关了调用也不返回：调用线程仍卡住。只能把调用放进可丢弃的线程里限时等结果，并给丢掉的线程数设上限（骨架没有处理）。
- 中断调用线程：多数老阻塞调用不理会中断，照样靠看门狗。
- 时间上限：每一步各 5 秒（示意值），一次扣款最多约两倍。要整体一个期限，每步传剩余时间。

### 和规格卡不一样的地方

- 规格卡由一个框架统一计时；这里每次调用起一个线程。调用少（健康检查、启动）时照本页，频繁调用听规格卡。
- 框架用闩表达「做完了」。听规格卡：自己写时用一步的状态转移决定谁赢。
- 规格卡的回调能答「再等等」；本页到点只有关连接一种。听本页：调用卡住时没有可等的依据。
