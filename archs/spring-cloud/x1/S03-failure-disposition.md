# 坏消息怎么处置，配置里选一档（DeserializationExceptionHandler）

[← 返回](README.md) · [规格卡](../../../shapes/S03-switchable-policy.md) · 实例 [`Z26-06`](cases/Z26-06.md)，部分 · [直接看「照着写」](#照着写)

## 什么时候照它写

同一类失败有固定几种处置办法，每条通道按自己的要求选一种，不需要客户自己写处置代码。
业务例子：消费支付结果消息，报文解不开时，账务通道停下来等人，营销通道丢进死信继续。
什么时候别用：处置办法要业务自己写时，照 [默认插槽](../../spring/x1/S03-default-slot.md)。业务处理失败要重试时，这页不管，看 [x7](../x7/README.md)。

## 框架固定的流程

这个配置项能选的只有四个枚举值。要接自己写的处理器类，走 Kafka Streams 的原生配置（`configuration` 里的处理器类名），不走这一项。

<!-- src: spring-cloud-stream/binders/kafka-binder/spring-cloud-stream-binder-kafka-streams/src/main/java/org/springframework/cloud/stream/binder/kafka/streams/DeserializationExceptionHandler.java:25-47 -->
```java
public enum DeserializationExceptionHandler {

	/**
	 * Deserialization error handler with log and continue.
	 * See {@link org.apache.kafka.streams.errors.LogAndContinueExceptionHandler}
	 */
	logAndContinue,
	/**
	 * Deserialization error handler with log and fail.
	 * See {@link org.apache.kafka.streams.errors.LogAndFailExceptionHandler}
	 */
	logAndFail,
	/**
	 * Deserialization error handler with DLQ send.
	 * See {@link org.springframework.kafka.streams.RecoveringDeserializationExceptionHandler}
	 */
	sendToDlq,
	/**
	 * Deserialization error handler that silently skips the error and continue.
	 */
	skipAndContinue;

}
```

原生解码（缺省）时，档位换成处理器类写进流配置。绑定器级的 `logAndContinue`、`logAndFail`、`sendToDlq` 写进全局配置；绑定上填了值就盖过去，四档各有对应的类。流配置每个处理函数一份，要不同档位的输入放进不同的函数。

<!-- src: spring-cloud-stream/binders/kafka-binder/spring-cloud-stream-binder-kafka-streams/src/main/java/org/springframework/cloud/stream/binder/kafka/streams/AbstractKafkaStreamsBinderProcessor.java:315-339 -->
```java
		// Override deserialization exception handlers per binding
		final DeserializationExceptionHandler deserializationExceptionHandler =
				extendedConsumerProperties.getDeserializationExceptionHandler();
		if (deserializationExceptionHandler == DeserializationExceptionHandler.logAndFail) {
			streamConfiguration.put(
					StreamsConfig.DEFAULT_DESERIALIZATION_EXCEPTION_HANDLER_CLASS_CONFIG,
					LogAndFailExceptionHandler.class);
		}
		else if (deserializationExceptionHandler == DeserializationExceptionHandler.logAndContinue) {
			streamConfiguration.put(
					StreamsConfig.DEFAULT_DESERIALIZATION_EXCEPTION_HANDLER_CLASS_CONFIG,
					LogAndContinueExceptionHandler.class);
		}
		else if (deserializationExceptionHandler == DeserializationExceptionHandler.sendToDlq) {
			streamConfiguration.put(
					StreamsConfig.DEFAULT_DESERIALIZATION_EXCEPTION_HANDLER_CLASS_CONFIG,
					RecoveringDeserializationExceptionHandler.class);
			streamConfiguration.put(RecoveringDeserializationExceptionHandler.KSTREAM_DESERIALIZATION_RECOVERER,
					applicationContext.getBean(SendToDlqAndContinue.class));
		}
		else if (deserializationExceptionHandler == DeserializationExceptionHandler.skipAndContinue) {
			streamConfiguration.put(
					StreamsConfig.DEFAULT_DESERIALIZATION_EXCEPTION_HANDLER_CLASS_CONFIG,
					SkipAndContinueExceptionHandler.class);
		}
```

选了发死信，装配时顺手把这个绑定的死信开关打开，不用使用者记着开两处。

<!-- src: spring-cloud-stream/binders/kafka-binder/spring-cloud-stream-binder-kafka-streams/src/main/java/org/springframework/cloud/stream/binder/kafka/streams/KafkaStreamsBinderUtils.java:126-135 -->
```java
		if (binderConfigurationProperties
				.getDeserializationExceptionHandler() == DeserializationExceptionHandler.sendToDlq) {
			extendedConsumerProperties.getExtension().setEnableDlq(true);
		}
		// check for deserialization handler at the consumer binding, as that takes precedence.
		final DeserializationExceptionHandler deserializationExceptionHandler =
				properties.getExtension().getDeserializationExceptionHandler();
		if (deserializationExceptionHandler == DeserializationExceptionHandler.sendToDlq) {
			extendedConsumerProperties.getExtension().setEnableDlq(true);
		}
```

静默跳过那一档什么也不记，直接让流继续。

<!-- src: spring-cloud-stream/binders/kafka-binder/spring-cloud-stream-binder-kafka-streams/src/main/java/org/springframework/cloud/stream/binder/kafka/streams/SkipAndContinueExceptionHandler.java:35-40 -->
```java
	@Override
	public DeserializationExceptionHandler.DeserializationHandlerResponse handle(final ProcessorContext context,
																				final ConsumerRecord<byte[], byte[]> record,
																				final Exception exception) {
		return DeserializationExceptionHandler.DeserializationHandlerResponse.CONTINUE;
	}
```

原生解码时，逐条调用处理器、按返回值决定继续还是停，是 Kafka Streams 做的。框架自己解码时另有一段代码分派失败记录。

## 实现者写什么

只填配置项 `deserializationExceptionHandler`，在绑定器上填一个全局值，或在某个绑定上单独填。`skipAndContinue` 和按绑定分档的值填在绑定上，并用原生解码。

## 写错了谁来拦

枚举之外的值在属性绑定时被拦下。其余要知道：

- 原生解码、两级都没填时，框架不指定处理器，按 Kafka Streams 自己的缺省走。
- `skipAndContinue` 的处理器自己不记日志也不计数，事后查不出跳过了哪些。
- 原生解码和框架解码是两条路，换解码方式后要重新验证每一档。

## 照着写

### 规则

1. 档位是枚举；配置值不认识启动失败，并列出可选值。检查：拼错时启动报错。
2. 什么都没填时用「停下」，跳过只能显式选。检查：空配置下坏消息不会被越过。
3. 通道级盖过全局级，启动时合并成一张最终表，运行时只读它；配置里出现不认识的通道名启动失败。检查：写错通道名启动报错。
4. 任何通道选了死信，装配时就必须有死信出口，没有就启动失败。检查：不给出口时启动报错。
5. 跳过和进死信都要记通道和位置，并计数。检查：每越过一条有一条日志。
6. 死信写成功才前进；写失败按停下处理。检查：让死信抛错，位置不动。
7. 停下就是不确认这一条、不处理它后面的，把异常交给外层。检查：返回的位置停在坏消息之前。
8. 档位只管解不开的报文；业务处理抛的异常不进这个分支。检查：处理代码在解析的 try 之外。

### 骨架

示意，已编译，未运行（Java 21）。

<!-- skel -->
```java
import java.util.*;
import java.util.concurrent.atomic.LongAdder;

enum OnBadMessage { STOP, DEAD_LETTER, SKIP }

record RawMessage(String channel, long offset, String body) {}

record PaymentResult(String orderNo, long cents) {
    static PaymentResult parse(String body) {
        String[] p = body.split(",", -1);
        if (p.length != 2 || p[0].isBlank()) throw new IllegalArgumentException("报文格式不对");
        return new PaymentResult(p[0], Long.parseLong(p[1]));
    }
}

interface DeadLetters { void put(RawMessage message, String reason); }   // 写失败要抛
interface PaymentBook { void apply(PaymentResult result); }              // 按订单号幂等，自己开事务
interface Offsets { void commit(String channel, long offset); }

final class BadMessageStop extends RuntimeException {
    BadMessageStop(RawMessage m, Throwable cause) {
        super("停在 " + m.channel() + "@" + m.offset(), cause);
    }
}

final class Dispositions {
    private final Map<String, OnBadMessage> byChannel;
    private Dispositions(Map<String, OnBadMessage> byChannel) { this.byChannel = byChannel; }

    // 规则 3：启动时合并成最终表
    static Dispositions assemble(Set<String> channels, String global, Map<String, String> perChannel) {
        for (String name : perChannel.keySet()) {
            if (!channels.contains(name)) throw new IllegalStateException("配置里有不认识的通道 " + name);
        }
        // 规则 2：缺省是停下
        OnBadMessage base = global == null ? OnBadMessage.STOP : parse(global);
        Map<String, OnBadMessage> table = new HashMap<>();
        for (String channel : channels) {
            String own = perChannel.get(channel);
            table.put(channel, own == null ? base : parse(own));
        }
        return new Dispositions(Map.copyOf(table));
    }
    private static OnBadMessage parse(String text) {
        // 规则 1：不认识就启动失败
        for (OnBadMessage v : OnBadMessage.values()) {
            if (v.name().equalsIgnoreCase(text.strip())) return v;
        }
        throw new IllegalStateException("未知处置档位 " + text + "，可选 " + Arrays.toString(OnBadMessage.values()));
    }
    OnBadMessage of(String channel) { return Objects.requireNonNull(byChannel.get(channel), channel); }
    boolean needsDeadLetters() { return byChannel.containsValue(OnBadMessage.DEAD_LETTER); }
}

final class PaymentResultConsumer {
    private static final System.Logger LOG = System.getLogger("consume");
    private final Dispositions dispositions;
    private final DeadLetters deadLetters;
    private final PaymentBook book;
    private final Offsets offsets;
    final LongAdder passedOver = new LongAdder();

    PaymentResultConsumer(Dispositions dispositions, DeadLetters deadLetters, PaymentBook book, Offsets offsets) {
        // 规则 4：要死信却没有出口，装配时就失败
        if (dispositions.needsDeadLetters() && deadLetters == null) {
            throw new IllegalStateException("有通道选了死信，但没有配置死信出口");
        }
        this.dispositions = dispositions;
        this.deadLetters = deadLetters;
        this.book = book;
        this.offsets = offsets;
    }

    void consume(List<RawMessage> batch) {       // 同一通道、按位置排好
        for (RawMessage m : batch) {
            PaymentResult result = null;
            try {
                result = PaymentResult.parse(m.body());
            } catch (RuntimeException e) {
                reject(m, e);
            }
            // 规则 8：业务处理在解析的 try 外面，异常原样冲出
            if (result != null) book.apply(result);
            offsets.commit(m.channel(), m.offset());
        }
    }

    private void reject(RawMessage m, RuntimeException cause) {
        OnBadMessage how = dispositions.of(m.channel());
        // 规则 7：抛出去，这一条和后面的都不确认
        if (how == OnBadMessage.STOP) throw new BadMessageStop(m, cause);
        if (how == OnBadMessage.DEAD_LETTER) {
            // 规则 6：写失败按停下处理，走不到提交位置那一步；两个异常都带出去
            try {
                deadLetters.put(m, cause.getClass().getSimpleName());
            } catch (RuntimeException e) {
                e.addSuppressed(cause);
                throw new BadMessageStop(m, e);
            }
        }
        // 规则 5：越过的每一条都留痕
        passedOver.increment();
        LOG.log(System.Logger.Level.WARNING, how + " " + m.channel() + "@" + m.offset());
    }
}

final class App {
    static PaymentResultConsumer wire(Map<String, String> perChannel, String global,
            DeadLetters deadLetters, PaymentBook book, Offsets offsets) {
        Dispositions d = Dispositions.assemble(Set.of("ledger", "marketing"), global, perChannel);
        return new PaymentResultConsumer(d, deadLetters, book, offsets);
    }
}
```

### 边界情况

- 空输入或 null：空批次什么都不做；正文为 null 时解析抛错，按坏消息处置。
- 重复或重入：停下后重启会从坏消息重读；死信已写但位置没提交时会再写一次，死信按通道加位置去重。
- 并发：最终表只读；同一通道只能有一个线程在消费，否则提交位置会越过别人没处理完的。
- 失败或超时后结果不明：死信写超时按失败处理，位置不动。
- 数量或时间上限：骨架没有处理坏消息成片出现：业务里要对跳过计数告警，超过阈值改成停下。
- 长时间运行：停下后要有人知道，外层要告警；改档位要重启。

### 和规格卡不一样的地方

- 本页是规格卡「启动时挑定」那一档，照 R14、硬规则 9：每个通道各定一档，挑选只写在 `assemble` 一处；通道值盖过全局值，都没填用内置默认「停下」；写错启动失败，表只读。候选是写死的三档枚举，没有按名字登记的入口，登记表的要求（如 R4）用不上。照本页：处置办法决定丢不丢消息，不交给调用方自己写；需求要运营在线改档位时听规格卡。
- 规格卡硬规则 10 要求启动时记下选了谁、为什么，R13 要求每个实现过同一套契约测试，本页两样都没写。听规格卡：每个通道记一行档位和来源，三档用同一组坏报文测一遍。
