# 不同取值的个数设上限（MaximumAllowableTagsMeterFilter）

[← 返回](README.md) · [构形说明](../../../shapes/X13-limits-and-backpressure.md) · 实例 [`Z17-07`](cases/Z17-07.md)，部分

## 什么时候照它写

按某个值分别记账，而这个值由外面决定、会无限增长。业务例子：按来访地址、按商户回传的渠道名统计下单次数，最多记 1000 个不同的值，多出来的并到「其他」。

别用的时候：要记住的是「用过没有」、超了必须拒（防重放），看[记录表限总数和单个来源](../../spring-security/x13/S26-replay-record-quota.md)。能过期淘汰的缓存，看 X17。

## 框架固定的流程

指标库登记一个指标时来问过滤器：标签值见过就放行；没见过且已满就拒绝登记；否则记下放行。

<!-- src: module/spring-boot-micrometer-metrics/src/main/java/org/springframework/boot/micrometer/metrics/MaximumAllowableTagsMeterFilter.java:84-104 -->
```java
@Override
public MeterFilterReply accept(Id id) {
	if (this.meterNamePrefix == null) {
		return logAndDeny();
	}
	String tagValue = id.getName().startsWith(this.meterNamePrefix) ? id.getTag(this.tagKey) : null;
	if (tagValue != null && !this.observedTagValues.contains(tagValue)) {
		if (this.observedTagValues.size() >= this.maximumTagValues) {
			return logAndDeny();
		}
		this.observedTagValues.add(tagValue);
	}
	return MeterFilterReply.NEUTRAL;
}

private MeterFilterReply logAndDeny() {
	if (this.logger.isWarnEnabled() && this.alreadyWarned.compareAndSet(false, true)) {
		this.logger.warn(this.message.get());
	}
	return MeterFilterReply.DENY;
}
```

三点：

- **自己写时，判满和记下要合成一步。**
- 超了的指标是整个不登记，这份数字不记。要保留总量就归到「其他」。
- 告警只打一次。自己写时另给一个超限计数。

集合只增不减，重启才清。

## 实现者写什么

给指标名前缀、标签名、上限。网页请求的地址标签这样装：

<!-- src: module/spring-boot-webflux/src/main/java/org/springframework/boot/webflux/autoconfigure/WebFluxObservationAutoConfiguration.java:56-63 -->
```java
@Bean
@Order(0)
MaximumAllowableTagsMeterFilter metricsHttpServerUriTagFilter(MetricsProperties metricsProperties) {
	String meterNamePrefix = this.observationProperties.getHttp().getServer().getRequests().getName();
	int maxUriTags = metricsProperties.getWeb().getServer().getMaxUriTags();
	return new MaximumAllowableTagsMeterFilter(meterNamePrefix, "uri", maxUriTags);
}

```

## 写错了谁来拦

上限为负，构造时抛错：

<!-- src: module/spring-boot-micrometer-metrics/src/main/java/org/springframework/boot/micrometer/metrics/MaximumAllowableTagsMeterFilter.java:73-82 -->
```java
private MaximumAllowableTagsMeterFilter(@Nullable Log logger, String meterNamePrefix, String tagKey,
		int maximumTagValues, Supplier<String> message) {
	Assert.notNull(message, "'message' must not be null");
	Assert.isTrue(maximumTagValues >= 0, "'maximumTagValues' must be positive");
	this.logger = (logger != null) ? logger : LogFactory.getLog(MaximumAllowableTagsMeterFilter.class);
	this.meterNamePrefix = meterNamePrefix;
	this.maximumTagValues = maximumTagValues;
	this.tagKey = tagKey;
	this.message = message;
}
```

前缀或标签名写错，什么都匹配不上，上限悄悄不起作用。

## 照着写

### 规则

1. 凡是拿外部值当键（指标标签、统计分组、限流键），都过同一个带上限的归一步。检查：`Map` 的键只来自 `admit` 的返回值。
2. 判满和登记是一步。检查：并发塞远超上限的不同值，个数不超过上限。
3. 超了归到固定的「其他」（总量不丢）；不在乎总量才丢。检查：各键计数之和等于总次数。
4. 第一次超限告警一次，之后只计数，计数能读到。检查：超限一千次只有一条告警。
5. 告警里不写那个超限的值。检查：日志里查不到外部输入。
6. 单个键也限长度，空的归一个固定名。检查：超长值不进表。
7. 上限启动时校验大于 0。检查：配 0 启动失败。
8. 这一步的结果只用来分组，不拿来做放行或拒绝业务请求的判断。检查：下单结果和是否归到「其他」无关。

### 骨架

示意，已编译；主路径和一条失败路径跑过（Java 21）。

<!-- skel -->
```java
import java.util.*;
import java.util.concurrent.*;
import java.util.concurrent.atomic.*;

/** 一个维度一个实例。 */
final class BoundedKeys {
    static final String OTHER = "~other", BLANK = "~blank";
    private static final int MAX_LENGTH = 128;
    private final String dimension;
    private final int maxKeys;
    private final Set<String> seen = ConcurrentHashMap.newKeySet();
    private final AtomicBoolean warned = new AtomicBoolean();
    private final LongAdder overflow = new LongAdder();

    BoundedKeys(String dimension, int maxKeys) {
        if (maxKeys < 1) throw new IllegalArgumentException(dimension + " 上限必须大于 0");   // 规则 7
        this.dimension = dimension;
        this.maxKeys = maxKeys;
    }

    String admit(String raw) {
        if (raw == null || raw.isBlank()) return BLANK;         // 规则 6
        if (raw.length() > MAX_LENGTH) return reject();         // 规则 6
        if (seen.contains(raw)) return raw;
        synchronized (seen) {                                   // 规则 2：判满和登记一步
            if (seen.contains(raw)) return raw;
            if (seen.size() < maxKeys) {
                seen.add(raw);
                return raw;
            }
        }
        return reject();
    }
    private String reject() {
        overflow.increment();                                   // 规则 4
        if (warned.compareAndSet(false, true)) {                // 规则 4
            System.getLogger("bounded-keys").log(System.Logger.Level.WARNING,
                    dimension + " 的不同取值超过 " + maxKeys + " 或过长，之后归到 " + OTHER);   // 规则 5
        }
        return OTHER;                                           // 规则 3
    }
    long overflowCount() { return overflow.sum(); }
}

/** 规则 1：表的键只来自 admit。 */
final class OrderStats {
    private final BoundedKeys channels;
    private final ConcurrentMap<String, LongAdder> counts = new ConcurrentHashMap<>();
    OrderStats(BoundedKeys channels) { this.channels = channels; }
    void count(String channel) {
        counts.computeIfAbsent(channels.admit(channel), k -> new LongAdder()).increment();
    }
    long overflowCount() { return channels.overflowCount(); }   // 规则 4
    Map<String, Long> snapshot() {
        Map<String, Long> out = new TreeMap<>();
        counts.forEach((k, v) -> out.put(k, v.sum()));
        return out;
    }
}

interface OrderStore { String create(String channel, long cents); }

/** 调用方。 */
final class OrderService {
    private final OrderStore store;
    private final OrderStats stats;
    OrderService(OrderStore store, OrderStats stats) { this.store = store; this.stats = stats; }
    String place(String channel, long cents) {
        String id = store.create(channel, cents);
        stats.count(channel);                                   // 规则 8：只用来统计
        return id;
    }
}

final class Assembly {
    static OrderStats stats() {
        return new OrderStats(new BoundedKeys("channel", 1000));   // 规则 7
    }
    /** stats 由装配处留着，监控接口读它的 snapshot 和超限数。 */
    static OrderService orders(OrderStore store, OrderStats stats) {
        return new OrderService(store, stats);
    }
}
```

### 边界情况

- 空输入：null 和空白归到 `~blank`，不占名额。
- 重复：见过的值直接放行，不进锁。
- 并发：新值在锁里判满和登记，不会冲破上限。
- 外部值恰好等于 `~other`：会和归并项混在一起，且占一个名额。在意就在入口拒掉 `~` 开头的值。
- 上限：键最多 `maxKeys` 加两个固定名。
- 长时间运行：名额只增不减。早期的垃圾值会占住名额，正常新值进「其他」；要能恢复就按时间段换一张新表（骨架没有处理）。
- 重启：从零开始。多实例各记各的。

### 和规格卡不一样的地方

- 变体是 `NEW`，没有规格卡。和[构形页](../../../shapes/X13-limits-and-backpressure.md)比：名额不归还，没有水位。照本页。
- 超限时归到「其他」、判满和登记一步，是本页的要求。业务代码照本页的规则 2 和 3。
