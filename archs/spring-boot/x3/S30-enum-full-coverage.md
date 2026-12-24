# 状态对照表漏一项就起不来（AvailabilityStateHealthIndicator）

[← 返回](README.md) · [规格卡](../../../shapes/S30-single-source.md) · 实例 [`Z16-11`](cases/Z16-11.md)，部分

## 什么时候照它写

订单的内部状态要翻成对客户展示的状态，加了一个内部状态（比如「退款中」）而忘了配对外状态时，应当启动就失败。
什么时候别用：对照关系要运营在线改，用规则表（S23）；要从一份声明生成路由和文档，看 [一份声明生成多处](S30-one-declaration-many-outputs.md)。

## 框架固定的流程

构造时让调用方逐行登记，登记完立刻核对：

<!-- src: module/spring-boot-health/src/main/java/org/springframework/boot/health/application/AvailabilityStateHealthIndicator.java:46-56 -->
```java
	public <S extends AvailabilityState> AvailabilityStateHealthIndicator(
			ApplicationAvailability applicationAvailability, Class<S> stateType,
			Consumer<StatusMappings<S>> statusMappings) {
		Assert.notNull(applicationAvailability, "'applicationAvailability' must not be null");
		Assert.notNull(stateType, "'stateType' must not be null");
		Assert.notNull(statusMappings, "'statusMappings' must not be null");
		this.applicationAvailability = applicationAvailability;
		this.stateType = stateType;
		statusMappings.accept(this.statusMappings::put);
		assertAllEnumsMapped(stateType);
	}
```

核对有两个前提：没给缺省项，并且状态类型是枚举。**一给缺省项，整个核对就关掉了。**

<!-- src: module/spring-boot-health/src/main/java/org/springframework/boot/health/application/AvailabilityStateHealthIndicator.java:58-67 -->
```java
	@SuppressWarnings({ "unchecked", "rawtypes" })
	private <S extends AvailabilityState> void assertAllEnumsMapped(Class<S> stateType) {
		if (!this.statusMappings.containsKey(null) && Enum.class.isAssignableFrom(stateType)) {
			EnumSet elements = EnumSet.allOf((Class) stateType);
			for (Object element : elements) {
				Assert.state(this.statusMappings.containsKey(element),
						() -> "StatusMappings does not include " + element);
			}
		}
	}
```

运行时查表，查不到落到缺省项；还没有就抛错：

<!-- src: module/spring-boot-health/src/main/java/org/springframework/boot/health/application/AvailabilityStateHealthIndicator.java:69-78 -->
```java
	@Override
	protected void doHealthCheck(Health.Builder builder) throws Exception {
		AvailabilityState state = getState(this.applicationAvailability);
		Status status = this.statusMappings.get(state);
		if (status == null) {
			status = this.statusMappings.get(null);
		}
		Assert.state(status != null, () -> "No mapping provided for " + state);
		builder.status(status);
	}
```

抛出的错被基类接住，探针读到的是 DOWN：

<!-- src: module/spring-boot-health/src/main/java/org/springframework/boot/health/contributor/AbstractHealthIndicator.java:66-75 -->
```java
	public final Health health() {
		Health.Builder builder = new Health.Builder();
		try {
			doHealthCheck(builder);
		}
		catch (Exception ex) {
			builder.down(ex);
		}
		logExceptionIfPresent(builder.getException());
		return builder.build();
```

另一层兜底在读状态时：就绪状态还没人发布过，按「拒绝流量」算，取最保守的一档：

<!-- src: core/spring-boot/src/main/java/org/springframework/boot/availability/ApplicationAvailability.java:38-40 -->
```java
	default ReadinessState getReadinessState() {
		return getState(ReadinessState.class, ReadinessState.REFUSING_TRAFFIC);
	}
```

## 实现者写什么

每个枚举值一行：

<!-- src: module/spring-boot-health/src/main/java/org/springframework/boot/health/application/ReadinessStateHealthIndicator.java:23-28 -->
```java
	public ReadinessStateHealthIndicator(ApplicationAvailability availability) {
		super(availability, ReadinessState.class, (statusMappings) -> {
			statusMappings.add(ReadinessState.ACCEPTING_TRAFFIC, Status.UP);
			statusMappings.add(ReadinessState.REFUSING_TRAFFIC, Status.OUT_OF_SERVICE);
		});
	}
```

## 写错了谁来拦

- 漏一个枚举值且没给缺省项：构造时抛异常。报第一个缺的就停，补一个再启动一次才知道下一个。
- 同一个值登记两次：后写的静默盖掉先写的。
- 核对写在构造函数里，对象什么时候建就什么时候查：开了全局懒加载会晚到第一次用它时；健康探针的开关没让它建出来，就不查。
- 这张表只管到健康状态；健康状态再翻成 HTTP 码是另一张表，那张的覆盖要单独核对。

## 照着写

### 规则

1. 内部到对外的对照只有一张表。检查：别处没有按内部状态写的 `switch` 或 `if`。
2. 表不给缺省项。检查：建表接口里没有「默认值」方法。
3. 同一个键登记两次报错。检查：写两行 `PAID`，启动失败。
4. 建表时对照枚举全量，缺的和重复的一次列全。检查：给枚举加一个成员不配行，异常里点出它。
5. 表在启动时建，不许用到才建。检查：漏配时进程起不来。
6. 一个值要连翻几次时，每一张表都同样核对。检查：对外状态加一个成员，下一张表也报缺。
7. 运行时读到认不出的值，回最保守的对外状态并告警。检查：往库里写一个陌生状态，查到的不是「完成」。

### 骨架

示意，已编译，并用临时入口运行过主要路径和失败路径（Java 21）。

<!-- skel -->
```java
import java.util.*;

enum OrderState { CREATED, PAID, SHIPPED, CLOSED, REFUNDING }     // 内部状态
enum PublicState { PENDING, PROCESSING, DONE }                    // 对外状态

// 规则 1：内部到对外的映射只有这一张表；规则 2：表里没有缺省项
final class StateTable<K extends Enum<K>, V> {
    private final Map<K, V> rows;
    private StateTable(Map<K, V> rows) { this.rows = rows; }

    static final class Builder<K extends Enum<K>, V> {
        private final Class<K> type; private final EnumMap<K, V> rows; private final List<String> errors = new ArrayList<>();
        Builder(Class<K> type) { this.type = type; rows = new EnumMap<>(type); }
        Builder<K, V> map(K from, V to) {
            Objects.requireNonNull(from); Objects.requireNonNull(to);
            // 规则 3：同一个状态写两行是错，不许后写的盖掉先写的
            if (rows.putIfAbsent(from, to) != null) errors.add("重复映射 " + from);
            return this;
        }
        StateTable<K, V> build(String name) {
            // 规则 4：建表时对照枚举全量，缺的一次报齐
            for (K k : type.getEnumConstants()) if (!rows.containsKey(k)) errors.add("缺映射 " + k);
            if (!errors.isEmpty()) throw new IllegalStateException(name + ": " + String.join(", ", errors));
            return new StateTable<>(rows);
        }
    }
    V get(K key) {
        V v = rows.get(Objects.requireNonNull(key, "状态为空"));
        if (v == null) throw new IllegalStateException("表里没有 " + key);
        return v;
    }
}

record StateMappings(StateTable<OrderState, PublicState> toPublic, StateTable<PublicState, Integer> toPollSeconds) {
    // 规则 5：启动时就建好；规则 6：链上每一跳都是同样核对过的表
    static StateMappings load() {
        var a = new StateTable.Builder<OrderState, PublicState>(OrderState.class)
                .map(OrderState.CREATED, PublicState.PENDING)
                .map(OrderState.PAID, PublicState.PROCESSING)
                .map(OrderState.SHIPPED, PublicState.PROCESSING)
                .map(OrderState.CLOSED, PublicState.DONE)
                .map(OrderState.REFUNDING, PublicState.PROCESSING)
                .build("订单对外状态");
        var b = new StateTable.Builder<PublicState, Integer>(PublicState.class)
                .map(PublicState.PENDING, 5).map(PublicState.PROCESSING, 30).map(PublicState.DONE, 0)
                .build("对外状态轮询间隔");
        return new StateMappings(a, b);
    }
}

interface OrderStore { Optional<String> rawState(String orderId); }
record StatusReply(PublicState state, int pollSeconds) {}

final class StatusService {
    private final OrderStore store; private final StateMappings tables;
    StatusService(OrderStore store, StateMappings tables) { this.store = store; this.tables = tables; }

    Optional<StatusReply> query(String orderId) {
        // 规则 7：库里读到枚举里没有的值（新版本写的、人工改的），按“处理中”回并告警，绝不回“完成”
        return store.rawState(orderId).map(raw -> {
            PublicState state;
            try { state = tables.toPublic().get(OrderState.valueOf(raw)); }
            catch (IllegalArgumentException e) {
                System.err.println("订单 " + orderId + " 状态认不出: " + raw);
                state = PublicState.PROCESSING;
            }
            return new StatusReply(state, tables.toPollSeconds().get(state));
        });
    }
}

final class Wiring {
    static StatusService start(OrderStore store) {
        return new StatusService(store, StateMappings.load());    // 规则 5：建表抛错就起不来
    }
}
```

### 边界情况

- 空输入或 null：表拒绝空键空值；查不到订单返回空。库里状态为 null 时，`map` 会当成查不到订单，业务里要保证该列非空。
- 重复：重复行启动失败。
- 并发：表建好后只读。
- 失败：读库抛异常原样上抛，不猜状态。超时由存储接口的实现负责，骨架没有处理。
- 上限和长时间运行：不涉及：行数等于枚举大小。
- 回调抛错：建表抛错，服务不启动。
- 滚动发布：旧实例读到新状态会按规则 7 处理。先发能认新状态的代码，再开始写它。

### 和规格卡不一样的地方

- 框架允许缺省项代替全覆盖。**听规格卡**：不给缺省。
- 规格卡要求一份清单展开出所有产物。框架这里只核对手写的行，不生成东西。对照关系本身是业务决定，手写加核对即可。
- 规格卡没说运行时读到清单外的值怎么办。**这里照本页**：回保守值加告警，因为滚动发布时一定会遇到。
