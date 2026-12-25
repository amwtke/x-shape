# 全局一份，再按名字给每个客户端各一份（FeignBuilderCustomizer）

[← 返回](README.md) · [规格卡](../../../shapes/S43-defaults-then-customize.md) · 实例 [`Z22-02`](cases/Z22-02.md)，贴合 · [`Z25-03`](cases/Z25-03.md)，贴合 · [`Z04-10`](cases/Z04-10.md)，部分 · [直接看「照着写」](#照着写)

属于 S43 先缺省后定制。多出来的难点是：同一套缺省要叠好几层，层里既有配置文件又有代码，有些只给某一个名字。

## 什么时候照它写

每个下游一个客户端（银行、钱包、对账），平台给一份缺省，配置里有「所有人」一段和「某渠道」一段，代码里也有全局定制和单渠道定制。
什么时候别用：只有一个对象、各模块平级往上改，用 [平台默认能盖，各方撞了就报错](../../spring-boot/x12/S43-defaults-first-user-last.md)。

## 框架固定的流程

Feign 建每个客户端时叠两类来源：子上下文里的 bean，和配置属性。谁后写谁生效由一个开关 `defaultToProperties` 决定；属性内部先 default 段、后本客户端段：

<!-- src: spring-cloud-openfeign/spring-cloud-openfeign-core/src/main/java/org/springframework/cloud/openfeign/FeignClientFactoryBean.java:186-202 -->
```java
		if (properties != null && inheritParentContext) {
			if (properties.isDefaultToProperties()) {
				configureUsingConfiguration(context, builder);
				configureUsingProperties(properties.getConfig().get(properties.getDefaultConfig()),
						properties.getConfig().get(contextId), builder);
			}
			else {
				configureUsingProperties(properties.getConfig().get(properties.getDefaultConfig()),
						properties.getConfig().get(contextId), builder);
				configureUsingConfiguration(context, builder);
			}
			configureDefaultRequestElements(properties.getConfig().get(properties.getDefaultConfig()),
					properties.getConfig().get(contextId), builder);
		}
		else {
			configureUsingConfiguration(context, builder);
		}
```

然后是代码定制器：按客户端名取到的一组排序后跑，代码里追加的最后跑，所以能盖掉前面所有层：

<!-- src: spring-cloud-openfeign/spring-cloud-openfeign-core/src/main/java/org/springframework/cloud/openfeign/FeignClientFactoryBean.java:166-177 -->
```java
	private void applyBuildCustomizers(FeignClientFactory context, Feign.Builder builder) {
		Map<String, FeignBuilderCustomizer> customizerMap = context.getInstances(contextId,
				FeignBuilderCustomizer.class);

		if (customizerMap != null) {
			customizerMap.values()
				.stream()
				.sorted(AnnotationAwareOrderComparator.INSTANCE)
				.forEach(feignBuilderCustomizer -> feignBuilderCustomizer.customize(builder));
		}
		additionalCustomizers.forEach(customizer -> customizer.customize(builder));
	}
```

消息客户端（Kafka 绑定器）是另一种叠法：缺省值、绑定器级配置、单个绑定的配置依次 `putAll`。有一项绑定级不许写，检查写在这一层里：

<!-- src: spring-cloud-stream/binders/kafka-binder/spring-cloud-stream-binder-kafka-core/src/main/java/org/springframework/cloud/stream/binder/kafka/utils/BindingUtils.java:165-171 -->
```java
		Map<String, String> config = consumerProperties.getExtension().getConfiguration();
		if (!ObjectUtils.isEmpty(config)) {
			Assert.state(!config.containsKey(ConsumerConfig.BOOTSTRAP_SERVERS_CONFIG),
					ConsumerConfig.BOOTSTRAP_SERVERS_CONFIG + " cannot be overridden at the binding level; "
							+ "use multiple binders instead");
			props.putAll(config);
		}
```

叠完才跑代码定制器，拿到绑定名和目的地，自己判断管不管；改完直接建工厂，不复核：

<!-- src: spring-cloud-stream/binders/kafka-binder/spring-cloud-stream-binder-kafka/src/main/java/org/springframework/cloud/stream/binder/kafka/KafkaMessageChannelBinder.java:1593-1601 -->
```java
		Map<String, Object> props = BindingUtils.createConsumerConfigs(anonymous, consumerGroup, consumerProperties,
				this.configurationProperties);

		this.consumerConfigCustomizers
			.forEach(customizer -> customizer.configure(props, consumerProperties.getBindingName(), destination));
		DefaultKafkaConsumerFactory<Object, Object> factory = new DefaultKafkaConsumerFactory<>(props);
		factory.setBeanName(beanName);
		this.clientFactoryCustomizers.forEach(customizer -> customizer.configure(factory));
		return factory;
```

熔断器工厂按 id 记定制器，是一张 Map：同一个 id 只留最后一个，id 写错就永远没人调，也不报错：

<!-- src: spring-cloud-circuitbreaker/spring-cloud-circuitbreaker-resilience4j/src/main/java/org/springframework/cloud/circuitbreaker/resilience4j/Resilience4JCircuitBreakerFactory.java:158-162 -->
```java
	public void addCircuitBreakerCustomizer(Customizer<CircuitBreaker> customizer, String... ids) {
		for (String id : ids) {
			circuitBreakerCustomizers.put(id, customizer);
		}
	}
```

这个回调不是启动时跑一次：每次执行都对同一个底层对象再调一遍，所以它必须能重复跑：

<!-- src: spring-cloud-circuitbreaker/spring-cloud-circuitbreaker-resilience4j/src/main/java/org/springframework/cloud/circuitbreaker/resilience4j/Resilience4JCircuitBreaker.java:101-103 -->
```java
		io.github.resilience4j.circuitbreaker.CircuitBreaker defaultCircuitBreaker = registry.circuitBreaker(this.id,
				this.circuitBreakerConfig, tags);
		circuitBreakerCustomizer.ifPresent(customizer -> customizer.customize(defaultCircuitBreaker));
```

## 实现者写什么

一个定制接口。要按名字区分，有两种做法：定制器注册在某个客户端自己的子容器里（Feign），或参数里带名字、自己 `if`（Kafka）。配置文件按名字分段。

## 写错了谁来拦

- 覆盖次序没有人检查，也不记录最后是谁定的。一个开关翻过来，配置属性和配置类里 bean 的胜负就反了（代码定制器照旧最后）。
- 按名字登记时名字拼错：静默不生效。
- 定制器抛错不捕获：Feign、Kafka 的让客户端建不出来；熔断器那个回调每次执行时才跑，抛错就让这次调用直接抛出。
- 绑定级的那条禁止项只在合并配置时查，之后代码定制器写进去的值框架不再看。

## 照着写

### 规则

1. 层的次序只在一处声明，从通用到具体：平台缺省、配置 default 段、全局代码定制、配置本渠道段、本渠道代码定制；后层盖前层。检查：调换登记顺序，结果不变。
2. 按名字写的配置段和定制，名字必须在渠道清单里，否则启动失败。检查：把 `bank` 写成 `bnak`，装配抛错。
3. 同一层两家写同一项，启动失败并写出两家名字，不看谁后登记。检查：两个全局定制都设超时。
4. 能写的项只有平台缺省里列出的；拼错的键、空值当场拒绝。锁定项任何一层都不许写，写原值也不行。检查：改 `signAlgorithm` 装配失败。
5. 每个渠道一份新草稿，定制只在装配时跑，交付后再写抛错；定制里不做远程调用。检查：偷存草稿、事后 `set` 抛异常。
6. 任一定制抛错，整个装配失败，错误带渠道名和定制名。检查：第二个抛错，一个客户端都拿不到。
7. 全部层跑完后整体校验（超时是正整数且不超上限），再冻结。检查：配置里写 `timeoutMs=abc` 启动失败。
8. 成品记着每项最后是哪一层哪一家定的；日志和异常只带键名，不带值。检查：`whoSet("timeoutMs")` 有回答。

### 骨架

示意，已编译，未运行（Java 21）。

<!-- skel -->
```java
import java.util.*;
import java.util.function.BiConsumer;
enum Layer { PLATFORM, FILE_DEFAULT, CODE_GLOBAL, FILE_CHANNEL, CODE_CHANNEL }   // 规则 1：次序只在这里

record Setting(String value, Layer layer, String by) {
    @Override public String toString() { return layer + "/" + by; }   // 规则 8：不带值
}

/** channel 为 null 表示全局 */
record Customizer(String name, String channel, BiConsumer<Editor, String> body) {
    Layer layer() { return channel == null ? Layer.CODE_GLOBAL : Layer.CODE_CHANNEL; }
}

/** 定制器只拿得到 set，换层、换署名、冻结都碰不到 */
interface Editor { void set(String key, String value); }

final class Draft implements Editor {
    private final Map<String, Setting> items = new TreeMap<>();
    private final Set<String> locked;
    private Layer layer;
    private String by;
    private boolean sealed;
    Draft(Map<String, String> defaults, Set<String> locked) {
        defaults.forEach((k, v) -> items.put(k, new Setting(v, Layer.PLATFORM, "platform")));
        this.locked = locked;
    }
    void enter(Layer layer, String by) { this.layer = layer; this.by = by; }

    @Override public void set(String key, String value) {
        // 规则 5：交付后不许再写
        if (sealed) throw new IllegalStateException("已交付，不能改: " + key);
        // 规则 4：拼错、空值、锁定项
        Setting old = items.get(key);
        if (old == null) throw new IllegalArgumentException(by + " 写了不认识的项: " + key);
        if (value == null || value.isBlank()) throw new IllegalArgumentException(by + " 给了空值: " + key);
        if (locked.contains(key)) throw new IllegalStateException(by + " 改了锁定项: " + key);
        // 规则 3：同层两家撞了
        if (old.layer() == layer && !old.by().equals(by))
            throw new IllegalStateException(key + " 被 " + old.by() + " 和 " + by + " 在同一层各写一次");
        items.put(key, new Setting(value, layer, by));
    }

    Map<String, Setting> seal() {
        sealed = true;
        return Collections.unmodifiableMap(new TreeMap<>(items));
    }
}

record ChannelClient(String channel, Map<String, Setting> settings) {
    String get(String key) { return settings.get(key).value(); }
    String whoSet(String key) { return String.valueOf(settings.get(key)); }   // 规则 8
}

final class Assembly {
    private static final Map<String, String> DEFAULTS =
            Map.of("timeoutMs", "3000", "retries", "0", "signAlgorithm", "SHA256");
    private static final Set<String> LOCKED = Set.of("signAlgorithm");

    /** file 的键是 "default" 或渠道名 */
    static Map<String, ChannelClient> build(Set<String> channels, Map<String, Map<String, String>> file,
            List<Customizer> customizers) {
        // 规则 2：按名字写的东西，名字要认识
        for (String section : file.keySet())
            if (!section.equals("default") && !channels.contains(section))
                throw new IllegalStateException("配置段没有对应渠道: " + section);
        Set<String> names = new HashSet<>();
        for (Customizer c : customizers) {
            if (c.channel() != null && !channels.contains(c.channel()))
                throw new IllegalStateException(c.name() + " 指向不存在的渠道: " + c.channel());
            if (!names.add(c.name())) throw new IllegalStateException("定制重名: " + c.name());
        }
        Map<String, ChannelClient> built = new TreeMap<>();
        for (String channel : channels) {
            Draft draft = new Draft(DEFAULTS, LOCKED);   // 规则 5：每个渠道一份
            // 规则 1：按 Layer 的声明顺序走
            for (Layer layer : Layer.values()) {
                if (layer == Layer.FILE_DEFAULT) apply(draft, layer, "file.default", file.get("default"));
                if (layer == Layer.FILE_CHANNEL) apply(draft, layer, "file." + channel, file.get(channel));
                for (Customizer c : customizers) {
                    if (c.layer() != layer || (c.channel() != null && !c.channel().equals(channel))) continue;
                    draft.enter(layer, c.name());
                    // 规则 6：带名字往外抛
                    try {
                        c.body().accept(draft, channel);
                    } catch (RuntimeException e) {
                        throw new IllegalStateException(channel + " 装配失败于 " + c.name(), e);
                    }
                }
            }
            Map<String, Setting> settings = draft.seal();
            // 规则 7：整体校验
            for (String key : List.of("timeoutMs", "retries"))
                if (!settings.get(key).value().matches("[0-9]{1,6}"))
                    throw new IllegalStateException(channel + " 不是数字: " + key);
            int timeout = Integer.parseInt(settings.get("timeoutMs").value());
            if (timeout < 1 || timeout > 30_000) throw new IllegalStateException(channel + " timeoutMs 超范围");
            built.put(channel, new ChannelClient(channel, settings));
        }
        return Map.copyOf(built);
    }

    private static void apply(Draft draft, Layer layer, String by, Map<String, String> section) {
        if (section == null) return;
        draft.enter(layer, by);
        section.forEach(draft::set);
    }
}

final class PaymentService {
    private final Map<String, ChannelClient> clients;

    PaymentService(Map<String, Map<String, String>> file) {
        clients = Assembly.build(Set.of("bank", "wallet"), file, List.of(
                new Customizer("audit", null, (d, channel) -> d.set("retries", "1")),
                new Customizer("bank-slow", "bank", (d, channel) -> d.set("timeoutMs", "8000"))));
    }

    int timeoutFor(String channel) {
        ChannelClient client = clients.get(channel);
        if (client == null) throw new IllegalArgumentException("没有这个渠道: " + channel);
        return Integer.parseInt(client.get("timeoutMs"));
    }
}
```

### 边界情况

- 空输入或 null：空值拒绝；没有配置段就跳过；清单、map 里的 null 由 `Map.of`、`List.of` 抛错。
- 重复、重入：定制重名启动失败；定制里反调 `build` 没有拦，不要写。
- 并发：装配单线程，成品只读。
- 失败或超时：任一失败就没有客户端；定制里不做远程调用，需要的数据先取好。定制自己抛的原异常串在后面，它的消息里别带值。
- 数量上限：超时上限写死在校验里；渠道数不涉及。
- 长时间运行：运行中改配置要整套重建、校验过再换引用，骨架没有处理。按需新建客户端时，对那个名字走同一个装配，名字仍要在清单里。

### 和规格卡不一样的地方

- 规格卡说同层撞了「报错，或按声明的次序值定先后」。这里只报错。听本页：按名字分层后，要分胜负就把它挪到更具体的层。
- Feign 用一个开关翻转配置属性和配置类 bean 的先后，代码定制器永远最后。本页层次序固定，本渠道配置能盖全局代码。听规格卡：从通用到具体。
- 熔断器工厂的回调每次执行都跑、对象是长期复用的。规格卡要求公开后不再跑。听规格卡。
