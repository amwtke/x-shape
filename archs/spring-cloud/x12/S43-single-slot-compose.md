# 框架只认一个定制器时，自己组合成一个（ListenerContainerCustomizer）

[← 返回](README.md) · [规格卡](../../../shapes/S43-defaults-then-customize.md) · 实例 [`Z25-04`](cases/Z25-04.md)，部分 · [`Z23-14`](cases/Z23-14.md)，部分 · [`Z10-14`](cases/Z10-14.md)，部分 · [直接看「照着写」](#照着写)

属于 S43 先缺省后定制，但只有一个回调位置。几方都要改时，得有一个对象占住位置、自己持清单。

## 什么时候照它写

框架（或别人的库）备好对象后只接一个回调，而你有几个模块要改。
例子：订单事件发出前，链路追踪要加 traceId，租户模块要加租户号，合规模块要加数据级别。
什么时候别用：扩展点本身就收清单，直接登记多个（见 [按名字各一份](S43-per-name-customizers.md)）。

## 框架固定的流程

Kafka 绑定器的监听容器定制器是单个参数注入，没有清单：

<!-- src: spring-cloud-stream/binders/kafka-binder/spring-cloud-stream-binder-kafka/src/main/java/org/springframework/cloud/stream/binder/kafka/config/KafkaBinderConfiguration.java:128-131 -->
```java
			@Nullable ListenerContainerCustomizer<AbstractMessageListenerContainer<?, ?>> listenerContainerCustomizer,
			@Nullable MessageSourceCustomizer<KafkaMessageSource<?, ?>> sourceCustomizer,
			@Nullable ProducerMessageHandlerCustomizer<KafkaProducerMessageHandler<?, ?>> messageHandlerCustomizer,
			@Nullable ConsumerEndpointCustomizer<KafkaMessageDrivenChannelAdapter<?, ?>> consumerCustomizer,
```

调用时按它实现的接口类型挑一个签名，只调一个：

<!-- src: spring-cloud-stream/binders/kafka-binder/spring-cloud-stream-binder-kafka/src/main/java/org/springframework/cloud/stream/binder/kafka/KafkaMessageChannelBinder.java:839-855 -->
```java
		if (customizer instanceof ListenerContainerWithDlqAndRetryCustomizer c) {

			BiFunction<ConsumerRecord<?, ?>, Exception, TopicPartition> destinationResolver = createDestResolver(
					extendedConsumerProperties.getExtension());
			BackOff createBackOff = extendedConsumerProperties.getMaxAttempts() > 1
					? createBackOff(extendedConsumerProperties)
					: null;
			c.configure(messageListenerContainer, destination.getName(), consumerGroup, destinationResolver,
							createBackOff, extendedConsumerProperties);
		}
		else if (customizer instanceof KafkaListenerContainerCustomizer c) {
			c.configure(messageListenerContainer, destination.getName(), consumerGroup, extendedConsumerProperties);
		}
		else {
			((ListenerContainerCustomizer<Object>) customizer)
					.configure(messageListenerContainer, destination.getName(), consumerGroup);
		}
```

带扩展属性的子接口把三参方法写成了空实现。把这种实现包进一个只实现基础接口的组合里、调三参方法，等于什么都没做。声明两个基础接口 bean，一般启动就报注入不唯一；其中一个标了首选或名字恰好对上参数名时，另一个静默不用（推断，取决于 Spring 的注入规则）。

绑定器定制器取法又不一样，用 `getIfUnique`：

<!-- src: spring-cloud-stream/core/spring-cloud-stream/src/main/java/org/springframework/cloud/stream/config/BindingServiceConfiguration.java:180-186 -->
```java
	public DefaultBinderFactory binderFactory(BinderTypeRegistry binderTypeRegistry,
			BindingServiceProperties bindingServiceProperties,
			ObjectProvider<BinderCustomizer> binderCustomizerProvider,
			BinderChildContextInitializer binderChildContextInitializer) {
		DefaultBinderFactory binderFactory = new DefaultBinderFactory(
				getBinderConfigurations(binderTypeRegistry, bindingServiceProperties),
				binderTypeRegistry, binderCustomizerProvider.getIfUnique());
```

声明了两个、又都没标首选时拿到 null，两个都不跑，也不报错（推断自 `getIfUnique` 的语义）。

Rabbit 绑定器自己做了组合：注入清单，包成一个匿名定制器交给只认一个的绑定器：

<!-- src: spring-cloud-stream/binders/rabbit-binder/spring-cloud-stream-binder-rabbit/src/main/java/org/springframework/cloud/stream/binder/rabbit/config/RabbitMessageChannelBinderConfiguration.java:102-111 -->
```java
		ListenerContainerCustomizer<MessageListenerContainer> composedCustomizer = new ListenerContainerCustomizer<>() {
			@Override
			public void configure(MessageListenerContainer container, String destinationName, String group) {
				if (!CollectionUtils.isEmpty(listenerContainerCustomizers)) {
					for (ListenerContainerCustomizer<MessageListenerContainer> customizer : listenerContainerCustomizers) {
						customizer.configure(container, destinationName, group);
					}
				}
			}
		};
```

每条消息都跑的单槽位回调：出站事件头。回调返回构造器，框架用返回值继续：

<!-- src: spring-cloud-function/spring-cloud-function-context/src/main/java/org/springframework/cloud/function/cloudevent/CloudEventsFunctionInvocationHelper.java:165-167 -->
```java
		if (this.cloudEventAttributesProvider != null) {
			messageBuilder = this.cloudEventAttributesProvider.enrich(messageBuilder);
		}
```

## 实现者写什么

一个定制器 bean。几方时自己写组合 bean，清单注入进组合里，组合占那个唯一的位置。

## 写错了谁来拦

- 签名对、类型对就能编译。单槽位被几方抢时，有的位置启动报错，有的静默不用。
- 返回构造器的那种，返回 null 到下一步才空指针。
- 定制器改了什么没有复核；抛错时，启动期的让这次绑定失败，出站事件那种让这次调用失败。

## 照着写

### 规则

1. 槽位只放得下一个时，装配时发现两个以上候选就启动失败，不许挑一个用或全不用。检查：登记两个，构造抛错。
2. 几方要改就做一个组合对象占槽位；成员带名字和次序值，重名或同次序启动失败。检查：两个成员都标 10，装配失败。
3. 成员接口只有一个做事的方法（另两个报名字和次序），没有缺省空实现，组合调的就是它。检查：成员漏写方法编译不过。
4. 按消息跑的回调，每条新建一份草稿，不在消息之间共享，成员不许存它。检查：交付后再写抛错。
5. 只许添加，框架已经填好的项（事件号、类型）和别人写过的项不许覆盖。检查：成员写 `id` 抛错。
6. 任一成员抛错，这条不发，错误带成员名；不吞掉接着跑。检查：第二个抛错，发送端没被调。
7. 全部跑完校验必填项（租户号），缺了不发。检查：去掉租户成员，发送抛错。

### 骨架

示意，已编译，未运行（Java 21）。

<!-- skel -->
```java
import java.util.*;

record Order(String id, String tenant) {}

record Event(Map<String, String> headers, String body) {}

final class Draft {
    private final Map<String, String> headers = new TreeMap<>();
    private boolean sealed;

    void add(String key, String value) {
        // 规则 4：交付后不许再写
        if (sealed) throw new IllegalStateException("事件已交付，不能改: " + key);
        if (key == null || key.isBlank() || value == null || value.isBlank())
            throw new IllegalArgumentException("空的键或值: " + key);
        // 规则 5：只加不覆盖
        if (headers.putIfAbsent(key, value) != null)
            throw new IllegalStateException("这一项已经有值: " + key);
    }

    Map<String, String> seal() {
        sealed = true;
        return Collections.unmodifiableMap(new TreeMap<>(headers));
    }
}

/** 框架给的槽位：只认一个 */
interface Enricher {
    void enrich(Draft draft, Order order);
}

/** 规则 3：成员只有这一个要实现的动作方法，没有缺省空实现 */
interface Part {
    String name();
    int order();
    void enrich(Draft draft, Order order);
}

final class CompositeEnricher implements Enricher {
    private final List<Part> parts;

    CompositeEnricher(List<Part> input) {
        // 规则 2：重名、同次序启动失败
        Set<String> names = new HashSet<>();
        Set<Integer> orders = new HashSet<>();
        for (Part p : input) {
            if (!names.add(p.name())) throw new IllegalStateException("成员重名: " + p.name());
            if (!orders.add(p.order())) throw new IllegalStateException("次序重复: " + p.name());
        }
        parts = input.stream().sorted(Comparator.comparingInt(Part::order)).toList();
    }

    @Override public void enrich(Draft draft, Order order) {
        for (Part p : parts) {
            // 规则 6：不吞，带名字抛
            try {
                p.enrich(draft, order);
            } catch (RuntimeException e) {
                throw new IllegalStateException("补事件头失败于 " + p.name(), e);
            }
        }
    }
}

interface Sink {
    void send(Event event);
}

final class Publisher {
    private final Enricher slot;
    private final Sink sink;

    Publisher(List<Enricher> candidates, Sink sink) {
        // 规则 1：候选超过一个就失败；一个没有也失败，因为租户号是必填的
        if (candidates.size() != 1)
            throw new IllegalStateException("补头槽位要正好一个，现在有 " + candidates.size());
        this.slot = candidates.get(0);
        this.sink = sink;
    }

    void publish(Order order, String body) {
        Draft draft = new Draft();   // 规则 4：每条新建
        draft.add("id", UUID.randomUUID().toString());
        draft.add("type", "order.paid");
        slot.enrich(draft, order);
        Map<String, String> headers = draft.seal();
        // 规则 7：必填项
        if (!headers.containsKey("tenant")) throw new IllegalStateException("缺租户号，未发送: " + order.id());
        sink.send(new Event(headers, body));
    }
}

record SimplePart(String name, int order, Enricher action) implements Part {
    @Override public void enrich(Draft draft, Order o) { action.enrich(draft, o); }
}

final class OrderService {
    private final Publisher publisher;

    OrderService(Sink sink) {
        Enricher slot = new CompositeEnricher(List.of(
                new SimplePart("trace", 10, (d, o) -> d.add("traceId", "t-" + o.id())),
                new SimplePart("tenant", 20, (d, o) -> d.add("tenant", o.tenant()))));
        publisher = new Publisher(List.of(slot), sink);
    }

    // 订单已落库之后调
    void markPaid(Order order) {
        publisher.publish(order, "{\"orderId\":\"" + order.id() + "\"}");
    }
}
```

### 边界情况

- 空输入或 null：空键空值拒绝（租户号为 null 时这条不发）；清单里的 null 由 `List.of` 抛错。
- 重复、重入：同一项写两次报错；成员里反过来调 `publish` 没有拦，不要写。
- 并发：草稿每条一份；成员自己要线程安全。
- 失败或超时：成员或发送抛错都直接抛给调用方。发送超时后结果不明，骨架没有处理；一条都不许丢的话，业务里要先落待发表。
- 数量上限：不涉及，成员由代码写定。
- 长时间运行：清单装配后不变。

### 和规格卡不一样的地方

- 规格卡的主线是按次序调一串回调。这里框架只给一个位置，组合对象补出清单。听本页，组合内部仍按规格卡的次序和冲突要求。
- 规格卡只在启用前跑一次。这里的回调每条消息跑一遍，对象是每条新建的。听本页，并守住「交付后不再写」。
- 出站事件那种回调可以返回另一个构造器。本页成员只能改传进来的草稿。听规格卡。
