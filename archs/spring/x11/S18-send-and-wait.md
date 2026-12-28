# 发出请求消息，原地限时等回音（`GenericMessagingTemplate`）

[← 返回](README.md) · [规格卡](../../../shapes/S18-request-completion.md) · 实例 [`Z19-12`](cases/Z19-12.md)，部分 · [直接看「照着写」](#照着写)

这条是「部分」：框架有限时等和迟到识别，但没有完成回调。超时只返回 `null`，迟到的回音默认只记一条告警。对号和超时的另一种做法取自 [`Z18-16`](cases/Z18-16.md)（`JmsTemplate`，也是部分）。

## 什么时候照它写

要发一条请求消息给另一个系统，拿到回音才能往下走，并且最多等几秒。例子：下单时向风控系统发审核请求，最多等 3 秒，通过才继续扣款。

什么时候别用：可以先返回、结果晚点再给，改用 [结果晚点给，只交接一次](S18-deferred-result.md)。对方本来就是能直接调用的接口，直接调并设超时。

## 框架固定的流程

每次请求新建一个只用一次的回复通道，挂在消息头上；发出去；在这个通道上等。回音走哪个通道，就是哪个请求的，所以进程内不需要关联号。

<!-- src: spring-messaging/src/main/java/org/springframework/messaging/core/GenericMessagingTemplate.java:213-235 -->
```java
TemporaryReplyChannel tempReplyChannel = new TemporaryReplyChannel(this.throwExceptionOnLateReply);
requestMessage = MessageBuilder.fromMessage(requestMessage).setReplyChannel(tempReplyChannel)
		.setHeader(this.sendTimeoutHeader, null)
		.setHeader(this.receiveTimeoutHeader, null)
		.setErrorChannel(tempReplyChannel).build();

try {
	doSend(channel, requestMessage, sendTimeout);
}
catch (RuntimeException ex) {
	tempReplyChannel.setSendFailed(true);
	throw ex;
}

Message<?> replyMessage = this.doReceive(tempReplyChannel, receiveTimeout);
if (replyMessage != null) {
	replyMessage = MessageBuilder.fromMessage(replyMessage)
			.setHeader(MessageHeaders.REPLY_CHANNEL, originalReplyChannelHeader)
			.setHeader(MessageHeaders.ERROR_CHANNEL, originalErrorChannelHeader)
			.build();
}

return replyMessage;
```

注意 `setErrorChannel(tempReplyChannel)`：处理方如果按 `errorChannel` 头发回错误消息，也从这里回来，当作「回复」返回给调用方。`spring-messaging` 不会自动把处理方的异常发到这里。

等的这一步是一个只能放一次的闩。

<!-- src: spring-messaging/src/main/java/org/springframework/messaging/core/GenericMessagingTemplate.java:286-305 -->
```java
}

@Override
public @Nullable Message<?> receive() {
	return this.receive(-1);
}

@Override
public @Nullable Message<?> receive(long timeout) {
	try {
		if (timeout < 0) {
			this.replyLatch.await();
			this.hasReceived = true;
		}
		else {
			if (this.replyLatch.await(timeout, TimeUnit.MILLISECONDS)) {
				this.hasReceived = true;
			}
			else {
				this.hasTimedOut = true;
```

- `timeout < 0` 就无限等。模板的 `receiveTimeout` 默认是 `-1`（同一文件第 51 行）。**不设超时，对方不回，线程就永远挂着。**
- 超时不抛异常，返回值是 `null`。
- 等待中被中断：保留中断标志，照样返回当时的内容（多半是 `null`）。两个标志都没置，之后到的回音不会被记告警。

迟到和多余的回音在回复方的线程里识别。

<!-- src: spring-messaging/src/main/java/org/springframework/messaging/core/GenericMessagingTemplate.java:321-347 -->
```java
public boolean send(Message<?> message, long timeout) {
	this.replyMessage = message;
	boolean alreadyReceivedReply = this.hasReceived;
	this.replyLatch.countDown();

	String errorDescription = null;
	if (this.hasTimedOut) {
		errorDescription = "Reply message received but the receiving thread has exited due to a timeout";
	}
	else if (alreadyReceivedReply) {
		errorDescription = "Reply message received but the receiving thread has already received a reply";
	}
	else if (this.hasSendFailed) {
		errorDescription = "Reply message received but the receiving thread has exited due to " +
				"an exception while sending the request message";
	}

	if (errorDescription != null) {
		if (logger.isWarnEnabled()) {
			logger.warn(errorDescription + ": " + message);
		}
		if (this.throwExceptionOnLateReply) {
			throw new MessageDeliveryException(message, errorDescription);
		}
	}

	return true;
```

- 默认只记 `warn`，`send` 照样返回 `true`，内容没人处理。
- 识别是尽力而为（推断）：回音正好卡在「闩超时」和「置 `hasTimedOut`」之间到达时，不会告警，但等的一方可能还读得到它，返回的是回音而不是 `null`。两条回音挨得很近时，后一条可能盖掉前一条。

跨进程时（`JmsTemplate`，固定回复队列）要靠关联号对号：

<!-- src: spring-jms/src/main/java/org/springframework/jms/core/JmsTemplate.java:961-970 -->
```java
doSend(producer, requestMessage);
if (consumer == null) {  // useCorrelationId=true
	String correlationId = requestMessage.getJMSCorrelationID();
	if (correlationId == null) {
		correlationId = requestMessage.getJMSMessageID();
	}
	String messageSelector = "JMSCorrelationID='" + correlationId + "'";
	consumer = session.createConsumer(responseQueue, messageSelector);
}
return receiveFromConsumer(consumer, getReceiveTimeout());
```

请求没带 `JMSCorrelationID` 就用消息号。对方必须把它原样填进回音的 `JMSCorrelationID`，否则选择器收不到，只会等到超时。

它的默认值同样是坑：`receiveTimeout` 默认是 `0`（第 108 行的 `RECEIVE_TIMEOUT_INDEFINITE_WAIT`），`0` 就是无限等。

<!-- src: spring-jms/src/main/java/org/springframework/jms/support/destination/JmsDestinationAccessor.java:118-128 -->
```java
protected @Nullable Message receiveFromConsumer(MessageConsumer consumer, long timeout) throws JMSException {
	if (timeout > 0) {
		return consumer.receive(timeout);
	}
	else if (timeout < 0) {
		return consumer.receiveNoWait();
	}
	else {
		return consumer.receive();
	}
}
```

另外，`sendAndReceive` 用自己另建的不带事务的会话（`JmsTemplate.java:983-989`）。外层数据库事务回滚，请求也已经发出去了。

## 实现者写什么

- 用 `GenericMessagingTemplate`：设 `receiveTimeout`（或消息头 `receiveTimeout`，单位毫秒）。处理方向 `replyChannel` 头发回复。
- 用 `JmsTemplate`：给 `MessageCreator` 生成请求消息，设 `receiveTimeout`；固定回复队列时关联号可以不设（默认用消息号），对方要原样填回。
- 返回值为 `null` 时怎么办、回音内容是不是错误，全由调用方判断。

## 写错了谁来拦

几乎没人拦。

| 写错 | 结果 |
|---|---|
| 没设超时 | 默认无限等，启动和运行都不报错 |
| 不判 `null` | 用到时抛空指针，或把「没回音」当成「没问题」 |
| 不看回音是不是错误消息 | 把对方的报错当业务结果 |
| 迟到回音 | `GenericMessagingTemplate`：超时后到的记告警后丢掉，开 `throwExceptionOnLateReply` 是向回复方抛异常；中断后到的不告警。`JmsTemplate` 固定回复队列：没人取，也不告警（推断） |
| 回复通道不对或对方不回 | 只能等超时 |

## 照着写

### 规则

1. 每个请求一个唯一关联号，回音只按它对号。对不上在等的请求，走迟到处理。检查：没有「取队列里下一条当回音」的代码。
2. 超时必填且大于 0。检查：不填或填 0、负数，装配时就抛错。
3. 超时、被中断、发送抛异常，一律给「结果不明」，不给「拒绝」。检查：这三条路径返回 `UNKNOWN`。
4. 发送之前先记下「已发出、未决」。检查：落记录的语句在发送之前。
5. 迟到和重复的回音不续跑原流程，只按关联号改「未决」记录，再交对账。检查：迟到路径不调扣款、发货；改记录是条件更新。
6. 同时在等的请求数有上限，满了当场拒绝，不发送。检查：超限时网关没有收到消息。
7. 只有明确的「通过」「拒绝」算结论，错误回音和认不出的内容算「结果不明」。检查：判断结果的分支有兜底 `UNKNOWN`。
8. 不在数据库事务里调用。检查：调用方法上没有事务，记录是单独提交的。（不在骨架里）

### 骨架

示意，已编译，未运行（Java 21）。

<!-- skel -->
```java
import java.time.Duration;
import java.util.*;
import java.util.concurrent.*;

enum Verdict { APPROVED, REJECTED, UNKNOWN }

interface Transport { void send(String correlationId, String body); }   // 发请求消息
interface RequestLog {
    void pending(String correlationId, String orderId);                 // 单独提交
    boolean settle(String correlationId, Verdict verdict);              // 仅当仍未决时更新
}
interface Reconcile { void lateReply(String correlationId, Verdict verdict); }

final class RequestReplyClient {
    private final Map<String, CompletableFuture<Verdict>> waiting = new ConcurrentHashMap<>();
    private final Transport transport;
    private final RequestLog log;
    private final Reconcile reconcile;
    private final long timeoutMillis;
    private final Semaphore slots;

    RequestReplyClient(Transport transport, RequestLog log, Reconcile reconcile, Duration timeout, int maxWaiting) {
        // 规则 2
        if (timeout == null || timeout.toMillis() <= 0 || maxWaiting <= 0)
            throw new IllegalStateException("超时和并发上限必须大于 0");
        this.transport = Objects.requireNonNull(transport);
        this.log = Objects.requireNonNull(log);
        this.reconcile = Objects.requireNonNull(reconcile);
        this.timeoutMillis = timeout.toMillis();
        this.slots = new Semaphore(maxWaiting);
    }

    Verdict call(String orderId, String body) {
        Objects.requireNonNull(orderId);
        Objects.requireNonNull(body);
        // 规则 6：拿不到名额就不发
        if (!slots.tryAcquire()) throw new RejectedExecutionException("等待已满");
        try {
            String id = UUID.randomUUID().toString();                   // 规则 1
            log.pending(id, orderId);                                   // 规则 4
            CompletableFuture<Verdict> future = new CompletableFuture<>();
            waiting.put(id, future);                                    // 先登记再发，回音可能很快
            Verdict verdict;
            try {
                verdict = await(id, future, body);
            } finally {
                waiting.remove(id, future);                             // 发送抛 Error 时也不留登记
            }
            // 规则 5：重复回音抢先改了记录，原流程就不续跑
            if (verdict != Verdict.UNKNOWN && !log.settle(id, verdict)) return Verdict.UNKNOWN;
            return verdict;
        } finally {
            slots.release();
        }
    }

    private Verdict await(String id, CompletableFuture<Verdict> future, String body) {
        try {
            transport.send(id, body);
            return future.get(timeoutMillis, TimeUnit.MILLISECONDS);
        } catch (InterruptedException ex) {
            Thread.currentThread().interrupt();
        } catch (TimeoutException | ExecutionException | RuntimeException ex) {
            System.getLogger("rpc").log(System.Logger.Level.WARNING, "没等到回音 " + id, ex);
        }
        // 规则 3：能摘掉登记，说明回音还没被认领；摘不掉，说明回音线程正在交付，取它的值
        return waiting.remove(id, future) ? Verdict.UNKNOWN : future.join();
    }

    /** 回复队列的监听线程调这里。 */
    void onReply(String correlationId, boolean error, String body) {
        if (correlationId == null) return;
        // 规则 7
        Verdict verdict = error ? Verdict.UNKNOWN : switch (String.valueOf(body)) {
            case "PASS" -> Verdict.APPROVED;
            case "DENY" -> Verdict.REJECTED;
            default -> Verdict.UNKNOWN;
        };
        CompletableFuture<Verdict> future = waiting.remove(correlationId);    // 规则 1
        if (future != null) {
            future.complete(verdict);
            return;
        }
        // 规则 5：迟到或重复，只改未决记录并交对账
        if (verdict != Verdict.UNKNOWN && log.settle(correlationId, verdict))
            reconcile.lateReply(correlationId, verdict);
    }
}

final class OrderService {                                              // 调用方
    private final RequestReplyClient risk;
    OrderService(RequestReplyClient risk) { this.risk = risk; }
    String checkout(String orderId) {
        return switch (risk.call(orderId, "order=" + orderId)) {
            case APPROVED -> "CHARGE";
            case REJECTED -> "CLOSE";
            case UNKNOWN -> "HOLD";                                      // 挂起订单，等对账，不重发扣款
        };
    }
}
```

### 边界情况

- 空单号或空请求体：`call` 开头抛空指针，不占名额。空回音体按 `UNKNOWN`。
- 重复回音：走迟到处理，记录已结案就什么也不做；赶在 `call` 落库之前到，由它结案，`call` 返回 `UNKNOWN`。
- 超时和回音同时到：`waiting.remove` 只有一方成功。
- 等待已满：`call` 抛 `RejectedExecutionException`，没发送、没记录，调用方按「没发出」处理。
- 刚超时回音就到：`reconcile.lateReply` 可能在调用方把订单挂起之前就跑了。骨架没有处理，业务里订单状态用条件更新，挂起不能盖掉对账写的结论。
- `call` 里拿到结论后落库失败：异常抛给调用方，记录停在未决，靠对账。
- 迟到路径里 `settle` 成功但 `reconcile` 抛错：骨架没有处理，业务里让对账任务能扫到「迟到已结案、订单未跟进」的单。
- 一直没有回音：记录停在未决。骨架没有处理，业务里要定时扫未决记录，去对方系统查。
- 上限：每个等待占一个线程。吞吐上限约等于「名额数 ÷ 平均等待时间」；名额要小于请求线程池，否则对方一慢，别的接口也卡住。
- 发送本身卡住：超时只管等回音这一段。骨架没有处理，业务里给 `Transport` 另设发送超时。
- 多实例：回音必须回到发请求的那个实例（每实例一个回复队列）。落到别的实例会按迟到处理。
- 进程重启：等待全丢，靠未决记录对账。

### 和规格卡不一样的地方

- 规格卡现在说业务系统里同步等待到点不取消请求（固定流程第 7 步、硬规则 6）。本页一致：消息发出去也撤不回，到点返回「结果不明」，对方可能已经做了。这里只有一个时限，它也就是请求超时。要重试，对方必须按业务单号判重。
- 规格卡说提交返回错误就不会有回调。这里发送抛异常也可能已经发出，**这里照本页**：当「结果不明」，迟到回音照收。
- 规格卡要求业务代码不自己手写等待。照做：等待只写在 `RequestReplyClient` 里，业务方法只调 `call`。
- 规格卡现在要求超时记「未知」的接查单请求，查单总窗口按对方结果定死的时间来定（R10、硬规则 10）。骨架只等迟到回音，不主动查。听规格卡：业务里定时拿未决记录去对方系统查。
