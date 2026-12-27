# 处理不了时问一圈：报错还是跳过（MessageConverterHelper）

[← 返回](README.md) · [规格卡](../../../shapes/S22-hook-verdict-stack.md) · 实例 [`Z10-08`](cases/Z10-08.md)，贴合

## 什么时候照它写

检查点不在动手之前，而在出错的时候：这一条处理不了，是让整批失败重投，还是放它过去。几个模块各有要求。
例子：批量消费支付结果消息，某一条解析不出来。记账模块要求一条都不能丢，对账模块说自己的字段缺了可以隔离后继续。
什么时候别用：动手之前的准入检查（用 [首个拒绝即停](../../spring/x12/S22-exclude-filter.md)）；只是想重试（那是重试的事，不归本页）。

## 框架固定的流程

本页看带类型提示的那个入口。逐个试转换器，出非空结果就返回；某个抛异常先记警告，当场问一次；全部试完没结果再问一次：

<!-- src: spring-cloud-function/spring-cloud-function-context/src/main/java/org/springframework/cloud/function/context/config/SmartCompositeMessageConverter.java:138-156 -->
```java
			for (MessageConverter converter : snapshotConverters()) {
				if (!converter.getClass().getName().endsWith("ApplicationJsonMessageMarshallingConverter")) { // TODO Stream stuff, needs to be removed
					try {
						result = (converter instanceof SmartMessageConverter smartConverter ?
								smartConverter.fromMessage(message, targetClass, conversionHint) :
								converter.fromMessage(message, targetClass));
						if (result != null) {
							return result;
						}
					}
					catch (Exception e) {
						this.logConversionFailure(converter, e);
						this.failConversionIfNecessary(message, messageConverterHelpers, e);
					}
				}
			}
		}
		this.failConversionIfNecessary(message, messageConverterHelpers, null);
		return result;
```

合并规则：任一个说「该失败」就抛，后面不问。一个都没登记时什么也不做，也就是跳过：

<!-- src: spring-cloud-function/spring-cloud-function-context/src/main/java/org/springframework/cloud/function/context/config/SmartCompositeMessageConverter.java:165-174 -->
```java
	private void failConversionIfNecessary(Message<?> message, Collection<MessageConverterHelper> messageConverterHelpers, Throwable t) {
		for (MessageConverterHelper messageConverterHelper : messageConverterHelpers) {
			if (messageConverterHelper.shouldFailIfCantConvert(message, t)) {
				throw new MessageConversionException("Failed to convert Message with id '"
						+ message.getHeaders().getId() + "' and content type '"
						+ message.getHeaders().get(MessageHeaders.CONTENT_TYPE)
						+ "'. None of the available Message converters were able to convert this Message");
			}
		}
	}
```

批量消息里某一项转不出，先把它的下标通知给每一个登记者，再问要不要失败。不失败的话，这一项就不进结果列表：

<!-- src: spring-cloud-function/spring-cloud-function-context/src/main/java/org/springframework/cloud/function/context/config/SmartCompositeMessageConverter.java:130-135 -->
```java
				if (!isConverted) {
					this.postProcessBatchMessage(message, messageConverterHelpers, resultList.size());
					this.failConversionIfNecessary(message, messageConverterHelpers, null);
				}
			}
			return resultList;
```

## 实现者写什么

接口三个方法都有缺省。注意带异常的那个重载：有异常时直接答 `false`，不会转给不带异常的那个。

<!-- src: spring-cloud-function/spring-cloud-function-context/src/main/java/org/springframework/cloud/function/context/config/MessageConverterHelper.java:46-51 -->
```java
	default boolean shouldFailIfCantConvert(Message<?> message, Throwable t) {
		if (t == null) {
			return this.shouldFailIfCantConvert(message);
		}
		return false;
	}
```

Kafka 绑定器自带的实现答「不失败」，并且在通知里把和被丢项对齐的头列表元素一起删掉（头和载荷是两份并行的列表）：

<!-- src: spring-cloud-stream/binders/kafka-binder/spring-cloud-stream-binder-kafka/src/main/java/org/springframework/cloud/stream/binder/kafka/config/DefaultMessageConverterHelper.java:49-56 -->
```java
		for (String matchingHeaderKey : matchingHeaderKeys) {
			Object matchingHeaderValue = message.getHeaders().get(matchingHeaderKey);
			if (matchingHeaderValue instanceof ArrayList<?> list) {
				if (!list.isEmpty()) {
					list.remove(index);
				}
			}
		}
```

## 写错了谁来拦

没有拦截代码，只有编译器查签名。

- 缺省是不失败。转换器抛异常只记警告，返回空时连警告都没有；消息可能被当作处理过（推断）。
- 单条消息且没人要求失败时，转换结果为空；函数收的是 `Message` 时会改把原消息交给它。收的是载荷类型时，还会再试 JSON 和类型转换：内容类型是 JSON 而解析失败会抛异常，都转不成就把原载荷原样交给函数。
- 批量里丢一项，结果列表比原来短。按下标去对别的并行数据就错位了。
- 抛出的异常只带消息号和内容类型，不带转换器抛的原因。原因要去警告日志里找。

## 照着写

### 规则

1. 没人表态按失败处理，跳过必须有人明确同意。检查：一个策略都不给，坏消息让整批抛错。
2. 合并规则只写一处：任一个说失败就失败；否则至少一个说隔离才隔离。检查：调换策略次序，结论不变。
3. 解析返回空和解析抛异常走同一个裁决点，原因传给策略。检查：两种坏法都进同一个裁决方法，策略收到原因。
4. 跳过的一条先落隔离表（消息号和原因），落不成整批失败。检查：让隔离表写入抛错，整批抛错。
5. 每条的回执号和内容放在同一个对象里，不用两个按下标对齐的列表。检查：隔离第二条后，第三条的回执号仍对。
6. 策略抛异常或返回 `null` 按失败处理。检查：让策略抛错，整批失败。
7. 抛出的异常带上原始原因。检查：异常的 cause 是解析异常。
8. 整批都有结论后才交给业务处理；业务按消息号幂等。检查：第三条让整批失败时，前两条没入账。

### 骨架

示意，已编译，未运行（Java 21）。

<!-- skel -->
```java
import java.util.*;

record RawMessage(String id, String payload) {}
record Payment(String messageId, String orderId, long cents) {}

enum Ruling { FAIL, QUARANTINE, NO_OPINION }

interface FailurePolicy {
    String name();
    Ruling rule(RawMessage message, Exception cause);
}

interface PaymentParser { Payment parse(RawMessage message) throws Exception; }
interface QuarantineStore { void save(String messageId, String reason); }
interface PaymentService { void apply(List<Payment> batch); }

/** 只缺对账用的字段、记账字段齐全时，解析器抛它。 */
final class ReconcileFieldMissing extends Exception {
    ReconcileFieldMissing(String field) { super("缺对账字段 " + field); }
}

final class BatchFailedException extends RuntimeException {
    BatchFailedException(String message, Throwable cause) { super(message, cause); }
}

final class Decoder {
    private final PaymentParser parser;
    private final List<FailurePolicy> policies;
    private final QuarantineStore store;

    Decoder(PaymentParser parser, List<FailurePolicy> policies, QuarantineStore store) {
        this.parser = Objects.requireNonNull(parser);
        this.policies = List.copyOf(policies);
        this.store = Objects.requireNonNull(store);
        if (this.policies.stream().map(FailurePolicy::name).distinct().count() != this.policies.size())
            throw new IllegalStateException("策略重名");
    }

    List<Payment> decode(List<RawMessage> batch) {
        List<Payment> out = new ArrayList<>(batch.size());
        // 规则 5：一条消息一个对象，不靠下标对齐
        for (RawMessage message : batch) {
            Exception cause;
            try {
                Payment payment = parser.parse(message);
                if (payment != null) {
                    out.add(payment);
                    continue;
                }
                // 规则 3：返回空也是失败
                cause = new IllegalStateException("解析结果为空");
            } catch (Exception e) {
                cause = e;
            }
            quarantineOrFail(message, cause);
        }
        return List.copyOf(out);
    }

    private void quarantineOrFail(RawMessage message, Exception cause) {
        boolean agreed = false;
        for (FailurePolicy policy : policies) {
            Ruling ruling;
            try {
                ruling = Objects.requireNonNull(policy.rule(message, cause), "返回了 null");
            } catch (RuntimeException e) {
                // 规则 6：策略自己坏了按失败
                System.err.println("策略 " + policy.name() + " 出错: " + e);
                ruling = Ruling.FAIL;
            }
            // 规则 2：任一失败即失败
            if (ruling == Ruling.FAIL) throw failed(message, policy.name() + " 要求失败", cause);
            agreed |= ruling == Ruling.QUARANTINE;
        }
        // 规则 1：没人同意跳过就失败
        if (!agreed) throw failed(message, "没有策略同意跳过", cause);
        // 规则 4：落不下隔离表就抛出，整批失败
        store.save(message.id(), cause.toString());
    }

    private static BatchFailedException failed(RawMessage message, String why, Exception cause) {
        // 规则 7：带上原因
        return new BatchFailedException("消息 " + message.id() + "：" + why, cause);
    }
}

final class PaymentConsumer {
    private final Decoder decoder;
    private final PaymentService service;

    PaymentConsumer(PaymentParser parser, QuarantineStore store, PaymentService service) {
        FailurePolicy ledger = new FailurePolicy() {
            public String name() { return "记账"; }
            public Ruling rule(RawMessage m, Exception cause) {
                return cause instanceof ReconcileFieldMissing ? Ruling.NO_OPINION : Ruling.FAIL;
            }
        };
        FailurePolicy reconcile = new FailurePolicy() {
            public String name() { return "对账"; }
            public Ruling rule(RawMessage m, Exception cause) {
                return cause instanceof ReconcileFieldMissing ? Ruling.QUARANTINE : Ruling.NO_OPINION;
            }
        };
        this.decoder = new Decoder(parser, List.of(ledger, reconcile), store);
        this.service = service;
    }

    void onBatch(List<RawMessage> batch) {
        // 规则 8：全部有结论后才入账；apply 按 messageId 幂等
        service.apply(decoder.decode(batch));
    }
}
```

### 边界情况

- 空输入或 null：空批次得到空列表，业务层要能接受；批次为 null 抛错。
- 重复或重入：整批重投时，已隔离的会再落一次表，`save` 要按消息号覆盖。
- 并发：清单装配后不变；每批自己的结果列表。
- 失败或超时：`apply` 抛错整批重投，靠幂等挡重复。
- 数量上限：反复解析不了的一条会让整批一直重投。骨架没有处理，业务里要设投递次数上限，超了进死信。
- 长时间运行：隔离表要有人看、有清理，骨架没有处理。

### 和规格卡不一样的地方

- 规格卡的钩子在动作之前问「能不能做」。这里在出错后问「能不能放过」。裁决类型和合并规则照样要写明，这两项听规格卡。
- 框架缺省跳过，没有隔离动作。这里缺省失败，方向听规格卡硬规则 10：决定放不放行的按拒绝。
- 规格卡 R11、硬规则 10 要求空栈缺省和全员没意见的结论分开写在声明里，决定放不放行的两项都填拒绝。本页规则 1 写明没人表态按失败，两种情况都落到 `if (!agreed)`，没做成两个字段。照本页：结果就是规格卡最严的那一档，要跳过只能靠某个策略明确同意。
- 规格卡要顺序号。这里合并与次序无关，没有编号，照本页。
