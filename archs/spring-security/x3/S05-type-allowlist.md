# 按类型名还原数据，只放行登记过的（SecurityJacksonModules）

[← 返回](README.md) · [规格卡](../../../shapes/S05-quirk-table.md) · 实例 [`Z03-18`](cases/Z03-18.md)，部分 · [直接看「照着写」](#照着写)

## 什么时候照它写

存下来或传过来的数据里带着「这是什么类型」，读回时要按它决定造什么对象：会话、缓存、队列消息、任务参数。
业务例子：订单系统从队列读事件，消息头写着事件类型。
别什么时候用：类型固定只有一种，直接按那个类型解析；同一件事按种类走不同处理且不涉及不可信数据，见 [X01](../x1/README.md)。

## 框架固定的流程

各模块往同一个校验器构建器里添自己允许的类型，最后用它打开「按类型名还原」：

<!-- src: core/src/main/java/org/springframework/security/jackson/SecurityJacksonModules.java:179-196 -->
```java
private static void applyPolymorphicTypeValidator(List<JacksonModule> modules,
		BasicPolymorphicTypeValidator.@Nullable Builder typeValidatorBuilder) {

	BasicPolymorphicTypeValidator.Builder builder = (typeValidatorBuilder != null) ? typeValidatorBuilder
			: BasicPolymorphicTypeValidator.builder();
	for (JacksonModule module : modules) {
		if (module instanceof SecurityJacksonModule securityModule) {
			securityModule.configurePolymorphicTypeValidator(builder);
		}
	}
	modules.add(new SimpleModule() {
		@Override
		public void setupModule(SetupContext context) {
			((MapperBuilder<?, ?>) context.getOwner()).activateDefaultTyping(builder.build(),
					DefaultTyping.NON_FINAL, JsonTypeInfo.As.PROPERTY);
		}
	});
}
```

旧版（jackson2）另有一份写死的内置类名清单：

<!-- src: core/src/main/java/org/springframework/security/jackson2/SecurityJackson2Modules.java:238-254 -->
```java
static {
	Set<String> names = new HashSet<>();
	names.add("java.util.ArrayList");
	names.add("java.util.Collections$EmptyList");
	names.add("java.util.Collections$EmptyMap");
	names.add("java.util.Collections$UnmodifiableRandomAccessList");
	names.add("java.util.Collections$SingletonList");
	names.add("java.util.Date");
	names.add("java.time.Instant");
	names.add("java.net.URL");
	names.add("java.util.TreeMap");
	names.add("java.util.HashMap");
	names.add("java.util.LinkedHashMap");
	names.add("org.springframework.security.core.context.SecurityContextImpl");
	names.add("java.util.Arrays$ArrayList");
	ALLOWLIST_CLASS_NAMES = Collections.unmodifiableSet(names);
}
```

## 实现者写什么

一个模块登记它自己的类型，一行一个：

<!-- src: core/src/main/java/org/springframework/security/jackson/CoreJacksonModule.java:73-78 -->
```java
public void configurePolymorphicTypeValidator(BasicPolymorphicTypeValidator.Builder builder) {
	builder.allowIfSubType(Instant.class)
		.allowIfSubType(Duration.class)
		.allowIfSubType(SimpleGrantedAuthority.class)
		.allowIfSubType(FactorGrantedAuthority.class)
		.allowIfSubType(UsernamePasswordAuthenticationToken.class)
```

业务自己的类型也要一个个登记，没登记的读不回来。

## 写错了谁来拦

- 运行时：读到没登记的类型抛异常。写入时不查，存得进去、读不出来。
- 启动时：没有对照「会写出哪些类型」和「名单里有哪些」的检查。
- `allowIfSubType(某个父类型)` 放行它的所有子类型，登记得越宽名单越没有意义。

## 照着写

### 规则

1. 缺省拒绝，只有表里的类型名能还原。检查：没登记的名字抛错。
2. 数据里写的是业务起的短名字，不是类名；代码里不按输入做反射加载。检查：全文没有 `Class.forName`。
3. 一行一个确切类型，不登记父类型或通配。检查：表的键是完整名字，没有前缀匹配。
4. 名字重复、类型重复启动失败。检查：复制一行，启动报错。
5. 写出和读入用同一张表，没登记的类型写的时候就失败。检查：序列化一个漏登记的事件，当场抛错。
6. 解析前限长度，解析抛异常就当拒绝。检查：超长内容不进解析器。
7. 错误消息和日志只带类型名（截短），不带内容。检查：日志里搜不到载荷。

### 骨架

示意，已编译，未运行（Java 21）。

<!-- skel -->
```java
import java.util.*;
import java.util.function.Function;

sealed interface OrderEvent permits OrderPaid, OrderCancelled {}
record OrderPaid(String orderId, long cents) implements OrderEvent {
    OrderPaid { Ids.check(orderId); if (cents <= 0) throw new IllegalArgumentException("cents"); }
}
record OrderCancelled(String orderId) implements OrderEvent {
    OrderCancelled { Ids.check(orderId); }
}
final class Ids {   // 写和读都过这一关，逗号会弄乱编码
    static void check(String id) {
        if (id == null || !id.matches("[A-Za-z0-9-]{1,64}")) throw new IllegalArgumentException("orderId");
    }
}
record Envelope(String type, String body) {}

record Codec<T extends OrderEvent>(String name, Class<T> type, Function<T, String> write,
                                   Function<String, T> read) {
    String encode(OrderEvent e) { return write.apply(type.cast(e)); }
}

final class EventTypes {
    private final Map<String, Codec<?>> byName = new HashMap<>();
    private final Map<Class<?>, Codec<?>> byType = new HashMap<>();

    EventTypes(List<Codec<?>> codecs) {
        for (Codec<?> c : codecs) {
            // 规则 3：确切的名字和确切的类型
            // 规则 4：任一重复都失败
            if (byName.put(c.name(), c) != null || byType.put(c.type(), c) != null)
                throw new IllegalStateException("重复登记: " + c.name());
        }
    }

    Envelope encode(OrderEvent e) {
        Codec<?> c = byType.get(e.getClass());
        // 规则 5：漏登记在写的时候就暴露
        if (c == null) throw new IllegalStateException("没登记的类型: " + e.getClass().getSimpleName());
        return new Envelope(c.name(), c.encode(e));
    }

    OrderEvent decode(Envelope in) {
        if (in == null || in.type() == null || in.body() == null) throw new Rejected("empty");
        // 规则 6：先限长度
        if (in.body().length() > 65_536) throw new Rejected("too-large");
        // 规则 2：只查表，不按输入加载类
        Codec<?> c = byName.get(in.type());
        // 规则 1：查不到就拒绝
        // 规则 7：只带截短的类型名
        if (c == null) throw new Rejected("unknown-type " + in.type().substring(0, Math.min(40, in.type().length())));
        try {
            return Objects.requireNonNull(c.read().apply(in.body()));
        } catch (RuntimeException e) {
            throw new Rejected("bad-body " + c.name());   // 规则 6、规则 7
        }
    }
}

final class Rejected extends RuntimeException {
    Rejected(String reason) { super(reason); }
}

interface DeadLetters { void put(String reason, Envelope in); }
interface Orders { void markPaid(String orderId, long cents); void cancel(String orderId); }

final class OrderEventConsumer {   // 调用方
    private final Orders orders;
    private final DeadLetters dead;

    // 装配：清单只在这里
    static final EventTypes TYPES = new EventTypes(List.of(
            new Codec<>("order.paid.v1", OrderPaid.class, e -> e.orderId() + "," + e.cents(), s -> {
                String[] p = s.split(",", -1);
                if (p.length != 2) throw new IllegalArgumentException();
                return new OrderPaid(p[0], Long.parseLong(p[1]));
            }),
            new Codec<>("order.cancelled.v1", OrderCancelled.class, OrderCancelled::orderId, OrderCancelled::new)));

    OrderEventConsumer(Orders orders, DeadLetters dead) { this.orders = orders; this.dead = dead; }

    void onMessage(Envelope in) {
        OrderEvent event;
        try {
            event = TYPES.decode(in);
        } catch (Rejected r) {
            dead.put(r.getMessage(), in);   // 不丢，进死信
            return;
        }
        switch (event) {
            case OrderPaid p -> orders.markPaid(p.orderId(), p.cents());
            case OrderCancelled c -> orders.cancel(c.orderId());
        }
    }
}
```

### 边界情况

- 空输入或 null：拒绝并进死信。
- 重复或重入：同一消息投两次，`markPaid`、`cancel` 要幂等（骨架没有处理）。
- 并发：表建好只读。
- 失败或超时后结果不明：业务处理抛异常时不确认消息，由队列重投。
- 数量或时间上限：内容限 65536 字符；嵌套深度由真实的解析库另设。
- 长时间运行：旧版本的名字（`v1`）在队列和存储里清空前不能从表里删。
- 类型名对得上但内容是伪造的：名单挡不住，需要签名或可信通道，骨架没有处理。死信里存了原文，要按敏感数据管。

### 和规格卡不一样的地方

- 规格卡的例外表是「多数走默认、少数点名」；这里表是放行的全部依据，查不到就拒绝。**这里照本页**，理由是数据不可信。
- 框架里登记的是类名，还能按父类型放行。业务代码用短名字、一行一个确切类型。
