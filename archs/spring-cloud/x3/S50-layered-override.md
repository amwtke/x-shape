# 几层设置叠起来，最后谁定的说得清（BindingServiceProperties）

[← 返回](README.md) · [规格卡](../../../shapes/S50-layered-settings.md) · 实例 [`Z26-03`](cases/Z26-03.md)、[`Z24-09`](cases/Z24-09.md)、[`Z01-14`](cases/Z01-14.md)、[`Z04-11`](cases/Z04-11.md)，部分 · [直接看「照着写」](#照着写)

## 什么时候照它写

同一个设置能在三层以上给出：全局的、一组的、单个的，窄的盖宽的，而且出了问题要答得出「这个值是哪一行定的」。
业务例子：支付渠道的超时、重试次数、网关地址，有全公司缺省、按渠道组、按单个商户三层。
什么时候别用：只有「公共缺省 + 每组一份」两层，用 [公共缺省加每组覆盖](../../spring-boot/x3/S50-named-groups.md)；只是一批开关逐项拨，用 [总缺省加覆盖](../../spring-boot/x3/S50-default-plus-override.md)。

## 框架固定的流程

两层的做法：绑定某个具体名字之前，先按缺省前缀绑一遍当作现有值，具体配置再盖上去，写到的项才变。

<!-- src: spring-cloud-commons/spring-cloud-commons/src/main/java/org/springframework/cloud/commons/config/DefaultsBindHandlerAdvisor.java:52-61 -->
```java
public <T> Bindable<T> onStart(ConfigurationPropertyName name, Bindable<T> target, BindContext context) {
	ConfigurationPropertyName defaultName = getDefaultName(name);
	if (defaultName != null) {
		BindResult<T> result = context.getBinder().bind(defaultName, target);
		if (result.isBound()) {
			return target.withExistingValue(result.get());
		}
	}
	return bindHandler.onStart(name, target, context);
}
```

运行中按名字取、配置里又没写过这个名字时，现造一份只含缺省的并记下。名字拼错走的也是这条路，不报错：

<!-- src: spring-cloud-stream/core/spring-cloud-stream/src/main/java/org/springframework/cloud/stream/config/BindingServiceProperties.java:337-347 -->
```java
private BindingProperties bindIfNecessary(String bindingName) {
	BindingProperties existing = this.bindings.get(bindingName);
	if (existing != null) {
		return existing;
	}
	BindingProperties created = this.bindToDefault();
	// atomic insert: if another thread won the race, use its instance so that all
	// callers share the same BindingProperties for a given binding name
	existing = this.bindings.putIfAbsent(bindingName, created);
	return existing != null ? existing : created;
}
```

多层的做法（Kafka Streams）：复制一份全局表，在一个方法里按语句先后一层层 `putAll`。按函数名的一层：

<!-- src: spring-cloud-stream/binders/kafka-binder/spring-cloud-stream-binder-kafka-streams/src/main/java/org/springframework/cloud/stream/binder/kafka/streams/AbstractKafkaStreamsBinderProcessor.java:213-229 -->
```java
if (kafkaStreamsBinderConfigurationProperties != null) {
	final Map<String, KafkaStreamsBinderConfigurationProperties.Functions> functionConfigMap = kafkaStreamsBinderConfigurationProperties.getFunctions();
	if (!CollectionUtils.isEmpty(functionConfigMap)) {
		final KafkaStreamsBinderConfigurationProperties.Functions functionConfig = functionConfigMap.get(beanNamePostPrefix);
		if (functionConfig != null) {
			final Map<String, String> functionSpecificConfig = functionConfig.getConfiguration();
			if (!CollectionUtils.isEmpty(functionSpecificConfig)) {
				streamConfiguration.putAll(functionSpecificConfig);
			}

			String applicationId = functionConfig.getApplicationId();
			if (StringUtils.hasText(applicationId)) {
				streamConfiguration.put(StreamsConfig.APPLICATION_ID_CONFIG, applicationId);
			}
		}
	}
}
```

靠后的按绑定一层。有的项在窄层不许改（连接地址），直接断言失败：

<!-- src: spring-cloud-stream/binders/kafka-binder/spring-cloud-stream-binder-kafka-streams/src/main/java/org/springframework/cloud/stream/binder/kafka/streams/AbstractKafkaStreamsBinderProcessor.java:282-292 -->
```java
KafkaStreamsConsumerProperties extendedConsumerProperties = this.kafkaStreamsExtendedBindingProperties
		.getExtendedConsumerProperties(inboundName);
Map<String, String> bindingConfig = extendedConsumerProperties.getConfiguration();
Assert.state(!bindingConfig.containsKey(ConsumerConfig.BOOTSTRAP_SERVERS_CONFIG),
		ConsumerConfig.BOOTSTRAP_SERVERS_CONFIG + " cannot be overridden at the binding level; "
				+ "use multiple binders instead");
// We will only add the per binding configuration to the current streamConfiguration and not the global one.
streamConfiguration
		.putAll(bindingConfig);

String bindingLevelApplicationId = extendedConsumerProperties.getApplicationId();
```

所有层都没给应用 ID 时，拼一个默认值继续跑，只打日志：

<!-- src: spring-cloud-stream/binders/kafka-binder/spring-cloud-stream-binder-kafka-streams/src/main/java/org/springframework/cloud/stream/binder/kafka/streams/AbstractKafkaStreamsBinderProcessor.java:303-305 -->
```java
streamConfiguration.computeIfAbsent(StreamsConfig.APPLICATION_ID_CONFIG,
		k -> {
			String generatedApplicationID = beanNamePostPrefix + "-applicationId";
```

另一种语义要分清：熔断配置不是逐项合并，而是依次找「注册表里这个 id 的 → 注册表里组名的 → 工厂按 id 记的那份（代码里 `configure` 给的，或缺省函数现造的）」，找到第一份**整份**用，窄层里没写的项不会从宽层补。代码里按 id 给的排在注册表组名之后：

<!-- src: spring-cloud-circuitbreaker/spring-cloud-circuitbreaker-resilience4j/src/main/java/org/springframework/cloud/circuitbreaker/resilience4j/Resilience4JCircuitBreakerFactory.java:179-183 -->
```java
		Resilience4JConfigBuilder.Resilience4JCircuitBreakerConfiguration defaultConfig = getConfigurations()
			.computeIfAbsent(id, defaultConfiguration);
		CircuitBreakerConfig circuitBreakerConfig = this.circuitBreakerRegistry.getConfiguration(id)
			.orElseGet(() -> this.circuitBreakerRegistry.getConfiguration(groupName)
				.orElseGet(defaultConfig::getCircuitBreakerConfig));
```

## 实现者写什么

只在配置里按层写行：公共缺省前缀一份，具体名字下只写不同的项。自己有扩展配置的模块，另交一张「具体前缀 → 缺省前缀」的映射给框架。层的次序写在框架里，使用者改不了。

## 写错了谁来拦

- 名字（绑定名、函数名、客户端名）拼错：那一层查不到，**静默用更宽层的值**。
- 不许在窄层改的项：启动时断言失败（只有连接地址这类点名拦的项）。
- 缺身份类取值：生成默认值继续运行。
- 事后想知道某个值是哪层给的：合并结果是一张普通的表，不带来源。

## 照着写

### 规则

1. 层是一个枚举，声明顺序就是从宽到窄，合并只有一个函数按这个顺序叠。检查：业务代码和装配代码里没有第二处「后面盖前面」。
2. 逐项合并，没写的项沿用更宽层；必须一起换的项（网关地址和密钥）声明成一套，某层写了其中一个就必须写全。检查：商户层只写超时，地址仍是组里的；只写地址不写密钥，启动报错。
3. 每行的项名、组名、商户号必须事先登记，拼错启动失败，错误一次列全。检查：写 `vip-grup` 启动报错。
4. 每个项声明允许在哪些层写，写在不允许的层启动失败。检查：商户层写网关地址，启动报错。
5. 每个最终值带着定它的层和来源，启动时打印；秘密项只打来源。检查：任取一个值能指到某个文件某一行。
6. 必填项没有内置缺省，各层都没给就启动失败，不自动编一个（尤其是编号前缀、队列组名这类身份值）。检查：删掉必填行，启动报错。
7. 全部商户的最终设置在启动时算好，之后只读；运行中查到没登记的商户，拒绝，不退回缺省。检查：陌生商户号下单抛错。
8. 跨项检查对合并后的整份做，不对单层做。检查：组里超时 3 秒、商户层重试 5 次，超过总时限时启动报错。

### 骨架

示意，已编译，未运行（Java 21）。

<!-- skel -->
```java
import java.util.*;
import java.util.function.*;

// 规则 1：声明顺序就是从宽到窄
enum Layer { BUILTIN, GLOBAL, GROUP, MERCHANT }

enum Key {
    TIMEOUT_MS(EnumSet.allOf(Layer.class), "3000", false),
    ATTEMPTS(EnumSet.allOf(Layer.class), "2", false),
    // 规则 4：地址和密钥不许按单个商户改；规则 6：没有内置缺省
    URL(EnumSet.of(Layer.GLOBAL, Layer.GROUP), null, false),
    SECRET(EnumSet.of(Layer.GLOBAL, Layer.GROUP), null, true);

    final Set<Layer> allowed;
    final String builtin;
    final boolean secret;
    Key(Set<Layer> allowed, String builtin, boolean secret) {
        this.allowed = allowed; this.builtin = builtin; this.secret = secret;
    }
}

// target：组名或商户号，全局层写 ""
record Row(Layer layer, String target, Key key, String value, String source) {}
record Value(String text, Layer layer, String source) {}
record PaySettings(int timeoutMs, int attempts, String url, String secret) {
    // 规则 5：整个对象被打进日志时也不带秘密
    @Override public String toString() { return "PaySettings[" + timeoutMs + "ms x" + attempts + ", " + url + "]"; }
}

final class SettingsTable {
    static final Set<Set<Key>> TOGETHER = Set.of(EnumSet.of(Key.URL, Key.SECRET));   // 规则 2
    static final int TOTAL_BUDGET_MS = 10_000;
    private final Map<String, PaySettings> byMerchant;

    private SettingsTable(Map<String, PaySettings> m) { this.byMerchant = Map.copyOf(m); }

    static SettingsTable build(Map<String, String> merchantGroup, Set<String> groups,
                               List<Row> rows, Consumer<String> log) {
        List<String> errors = new ArrayList<>();
        Map<Layer, Map<String, Map<Key, Row>>> index = index(merchantGroup, groups, rows, errors);
        merchantGroup.forEach((m, g) -> {
            if (!groups.contains(g)) errors.add("商户 " + m + " 挂在不存在的组 " + g);
        });
        Map<String, PaySettings> out = new HashMap<>();
        for (var e : new TreeMap<>(merchantGroup).entrySet()) {
            Map<Key, Value> merged = merge(e.getKey(), e.getValue(), index);
            PaySettings s = finish(e.getKey(), merged, errors);
            if (s == null) continue;
            out.put(e.getKey(), s);
            // 规则 5：打得出是谁定的
            merged.forEach((k, v) -> log.accept(e.getKey() + " " + k + " = "
                    + (k.secret ? "<已设置>" : v.text()) + "  (" + v.layer() + ", " + v.source() + ")"));
        }
        if (!errors.isEmpty()) throw new IllegalStateException(String.join("\n", errors));
        return new SettingsTable(out);
    }

    private static Map<Layer, Map<String, Map<Key, Row>>> index(Map<String, String> merchantGroup,
            Set<String> groups, List<Row> rows, List<String> errors) {
        Map<Layer, Map<String, Map<Key, Row>>> index = new EnumMap<>(Layer.class);
        for (Row r : rows) {
            // 规则 3：对象必须登记过（项名由枚举保证；从文件读时认不出的项名也要报）
            boolean known = switch (r.layer()) {
                case GLOBAL -> r.target().isEmpty();
                case GROUP -> groups.contains(r.target());
                case MERCHANT -> merchantGroup.containsKey(r.target());
                case BUILTIN -> false;   // 内置缺省只写在 Key 上
            };
            if (!known) errors.add(r.source() + ": 没有这个对象 " + r.layer() + " " + r.target());
            // 规则 4
            if (!r.key().allowed.contains(r.layer())) errors.add(r.source() + ": " + r.key() + " 不许写在 " + r.layer());
            var at = index.computeIfAbsent(r.layer(), l -> new HashMap<>())
                    .computeIfAbsent(r.target(), t -> new EnumMap<>(Key.class));
            if (at.putIfAbsent(r.key(), r) != null) errors.add(r.source() + ": 重复的行");
        }
        // 规则 2：成套的项在同一层要么全写要么全不写
        index.values().forEach(layer -> layer.values().forEach(keys -> {
            for (Set<Key> set : TOGETHER) {
                long n = set.stream().filter(keys::containsKey).count();
                if (n != 0 && n != set.size())
                    errors.add(keys.values().iterator().next().source() + ": " + set + " 必须一起写");
            }
        }));
        return index;
    }

    private static Map<Key, Value> merge(String merchant, String group,
            Map<Layer, Map<String, Map<Key, Row>>> index) {
        Map<Key, Value> merged = new EnumMap<>(Key.class);
        // 规则 1：唯一的叠加处；规则 2：逐项盖
        for (Layer layer : Layer.values()) {
            if (layer == Layer.BUILTIN) {
                for (Key k : Key.values())
                    if (k.builtin != null) merged.put(k, new Value(k.builtin, layer, "代码"));
                continue;
            }
            String target = layer == Layer.GLOBAL ? "" : layer == Layer.GROUP ? group : merchant;
            index.getOrDefault(layer, Map.of()).getOrDefault(target, Map.of())
                    .forEach((k, r) -> merged.put(k, new Value(r.value(), layer, r.source())));
        }
        return merged;
    }

    private static PaySettings finish(String merchant, Map<Key, Value> m, List<String> errors) {
        int before = errors.size();
        for (Key k : Key.values())   // 规则 6
            if (!m.containsKey(k) || m.get(k).text().isBlank()) errors.add(merchant + ": 缺 " + k);
        if (errors.size() > before) return null;
        int timeout = positive(merchant, Key.TIMEOUT_MS, m, errors);
        int attempts = positive(merchant, Key.ATTEMPTS, m, errors);
        // 规则 8：对合并结果做跨项检查
        if ((long) timeout * attempts > TOTAL_BUDGET_MS) errors.add(merchant + ": 超时×次数超过总时限");
        return new PaySettings(timeout, attempts, m.get(Key.URL).text(), m.get(Key.SECRET).text());
    }

    private static int positive(String merchant, Key k, Map<Key, Value> m, List<String> errors) {
        try {
            int n = Integer.parseInt(m.get(k).text().strip());
            if (n > 0) return n;
        } catch (NumberFormatException ignored) { }
        errors.add(m.get(k).source() + ": " + merchant + " 的 " + k + " 应是正整数");
        return 0;
    }

    PaySettings of(String merchant) {
        PaySettings s = byMerchant.get(merchant);
        // 规则 7：不退回缺省
        if (s == null) throw new IllegalArgumentException("没登记的商户: " + merchant);
        return s;
    }
}

interface Gateway { String charge(String url, String secret, String orderId, int timeoutMs); }
final class PayService {   // 调用方
    private final SettingsTable table;   // 规则 7：启动时装好：SettingsTable.build(...)
    private final Gateway gateway;

    PayService(SettingsTable table, Gateway gateway) { this.table = table; this.gateway = gateway; }

    String pay(String merchant, String orderId) {
        PaySettings s = table.of(merchant);
        RuntimeException last = null;
        for (int i = 0; i < s.attempts(); i++) {
            // 重试用同一个订单号，渠道按它去重
            try { return gateway.charge(s.url(), s.secret(), orderId, s.timeoutMs()); }
            catch (RuntimeException e) { last = e; }
        }
        throw new IllegalStateException("支付结果不明，转查询: " + orderId, last);
    }
}
```

### 边界情况

- 空输入或 null：一行配置都没有时，有内置缺省的项照常，必填项报缺；空白值按缺处理。
- 重复或重入：同层同对象同项两行报错。并发：表建好只读。
- 失败或超时后结果不明：重试用尽抛「结果不明」，业务要按订单号去渠道查，不能当作没扣款（查询没有写在骨架里）。
- 数量或时间上限：超时×次数不超过总时限（规则 8）。
- 行、商户表、组名从哪读进来、读文件时认不出的项名报错：骨架没有写，业务自己补。
- 长时间运行：商户和行在启动时定死；要在线改，整张表重建、查过再整个换引用（骨架没有处理）。

### 和规格卡不一样的地方

- 规格卡硬规则 8、9 要每层声明取不到时的档位、会挂的来源有时限。本页的行是直接传进来的，这两样没写。行来自远端时**听规格卡**。
- 规格卡第 2 节的项登记带类型和取值范围。本页的项没登记这两样，只在合并后查正整数和总时限。**听规格卡**。
- 规格卡没规定运行中查到没登记的对象怎么办。这里**照本页**（规则 7）直接拒绝：陌生商户不该按缺省设置去扣款。
- 框架遇到没写过的名字用更宽层的值，缺身份类取值时生成一个默认值。**听规格卡**硬规则 5、7：启动时查，不编值，查不过不启动。
