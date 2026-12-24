# 内存里只留最近 N 条（InMemoryHttpExchangeRepository）

[← 返回](README.md) · [构形说明](../../../shapes/X13-limits-and-backpressure.md) · 实例 [`Z15-03`](cases/Z15-03.md)，部分 · [`Z15-06`](cases/Z15-06.md)，部分 · [`Z05-14`](cases/Z05-14.md)，部分

## 什么时候照它写

想在进程里随时看一眼最近发生的事，又不能让它无限长。业务例子：支付回调的最近 200 次记录放内存，排查时从管理接口读出来。

别用的时候：一条都不许丢（审计、对账），落库。要在推送时处理慢接收方，看[丢旧或断开](../../spring/x13/NEW-drop-or-disconnect.md)。

## 框架固定的流程

三处实现，满了的做法不一样。审计事件是定长环，覆盖最旧的：

<!-- src: module/spring-boot-actuator/src/main/java/org/springframework/boot/actuate/audit/InMemoryAuditEventRepository.java:55-62 -->
```java
@Override
public void add(AuditEvent event) {
	Assert.notNull(event, "'event' must not be null");
	synchronized (this.monitor) {
		this.tail = (this.tail + 1) % this.events.length;
		this.events[this.tail] = event;
	}
}
```

请求记录是链表，先删最旧再插，读的时候给副本：

<!-- src: module/spring-boot-actuator/src/main/java/org/springframework/boot/actuate/web/exchanges/InMemoryHttpExchangeRepository.java:50-70 -->
```java
@Override
public List<HttpExchange> findAll() {
	synchronized (this.httpExchanges) {
		return List.copyOf(this.httpExchanges);
	}
}

@Override
public void add(HttpExchange exchange) {
	synchronized (this.httpExchanges) {
		while (this.httpExchanges.size() >= this.capacity) {
			this.httpExchanges.remove(this.reverse ? this.capacity - 1 : 0);
		}
		if (this.reverse) {
			this.httpExchanges.add(0, exchange);
		}
		else {
			this.httpExchanges.add(exchange);
		}
	}
}
```

启动步骤反过来：满了丢新的。自己写时判满和放入要在同一步里做。

<!-- src: core/spring-boot/src/main/java/org/springframework/boot/context/metrics/buffering/BufferingApplicationStartup.java:113-117 -->
```java
private void record(BufferedStartupStep step) {
	if (this.filter.test(step) && this.estimatedSize.get() < this.capacity) {
		this.estimatedSize.incrementAndGet();
		this.events.add(new TimelineEvent(step, this.clock.instant()));
	}
```

自己写时还要记下丢了几条。

## 实现者写什么

实现「加一条」和「读」两个方法，或只给容量。请求记录在构造时就按开关滤掉请求头，`Cookie` 和 `Authorization` 默认不收：

<!-- src: module/spring-boot-actuator/src/main/java/org/springframework/boot/actuate/web/exchanges/HttpExchange.java:255-260 -->
```java
private Map<String, List<String>> filterHeaders(Map<String, List<String>> headers, Set<Include> includes) {
	HeadersFilter filter = new HeadersFilter(includes, Include.REQUEST_HEADERS);
	filter.excludeUnless(HttpHeaders.COOKIE, Include.COOKIE_HEADERS);
	filter.excludeUnless(HttpHeaders.AUTHORIZATION, Include.AUTHORIZATION_HEADER);
	return filter.apply(headers);
}
```

其他头和网址参数里的秘密，这一段不管。

## 写错了谁来拦

- 别指望填错容量会在启动时报出来：自己写时在构造里查大于 0。
- 审计仓库改容量是换一个空数组（`setCapacity`，同一文件 49-53 行）。自己写时容量定了就不改。
- 启动步骤缓冲取走时清零重计：

<!-- src: core/spring-boot/src/main/java/org/springframework/boot/context/metrics/buffering/BufferingApplicationStartup.java:153-162 -->
```java
public StartupTimeline drainBufferedTimeline() {
	List<TimelineEvent> events = new ArrayList<>();
	Iterator<TimelineEvent> iterator = this.events.iterator();
	while (iterator.hasNext()) {
		events.add(iterator.next());
		iterator.remove();
	}
	this.estimatedSize.set(0);
	return new StartupTimeline(this.startTime, events);
}
```

## 照着写

### 规则

1. 容量在构造时校验大于 0，之后不改。检查：配 0 时启动失败。
2. 先定满了丢哪头：查最近发生了什么丢最旧的；查最早出了什么事丢新的。检查：定义里写明，有测试。
3. 「判满、丢、放入、计数」在同一把锁里。检查：并发写入后条数不超过容量。
4. 丢了几条要数得出来，读的时候和内容一起给。检查：写 N+3 条，丢弃数是 3。
5. 读给不可变的快照，锁里只做复制。检查：拿到快照后继续写，快照不变。
6. 秘密在放进缓冲之前遮掉，按白名单留字段。检查：缓冲里查不到令牌原文。
7. 条目里只放值，长文本先截断，不持有请求对象、大数组。检查：条目类型只有字符串、数字、时间。
8. 记录失败不能让业务失败。检查：记录这一步抛错，回调照常处理。

### 骨架

示意，已编译；主路径和一条失败路径跑过（Java 21）。

<!-- skel -->
```java
import java.time.Instant;
import java.util.*;

enum WhenFull { DROP_OLDEST, DROP_NEWEST }              // 规则 2

record Snapshot<T>(List<T> items, long dropped) {}

final class RecentBuffer<T> {
    private final int capacity;
    private final WhenFull whenFull;
    private final ArrayDeque<T> items = new ArrayDeque<>();
    private long dropped;

    RecentBuffer(int capacity, WhenFull whenFull) {
        if (capacity < 1) throw new IllegalArgumentException("容量必须大于 0: " + capacity);   // 规则 1
        this.capacity = capacity;
        this.whenFull = Objects.requireNonNull(whenFull);
    }
    synchronized void add(T item) {                     // 规则 3：一把锁里做完
        Objects.requireNonNull(item, "item");
        if (items.size() == capacity) {
            dropped++;                                  // 规则 4
            if (whenFull == WhenFull.DROP_NEWEST) return;   // 规则 2
            items.removeFirst();
        }
        items.addLast(item);
    }
    synchronized Snapshot<T> snapshot() {
        return new Snapshot<>(List.copyOf(items), dropped);   // 规则 5
    }
}

/** 规则 7：只放值。 */
record CallbackRecord(Instant at, String orderId, Map<String, String> headers, String body) {}

final class Redactor {
    private static final Set<String> KEEP = Set.of("content-type", "x-request-id");
    private static final int MAX_CHARS = 200;
    static Map<String, String> headers(Map<String, String> raw) {
        Map<String, String> out = new LinkedHashMap<>();
        raw.forEach((k, v) -> {
            String name = cut(k.toLowerCase(Locale.ROOT));   // 规则 7：头名也是对端给的
            out.put(name, KEEP.contains(name) ? cut(v) : "******");   // 规则 6：白名单
        });
        return Collections.unmodifiableMap(out);
    }
    /** 正文结构未知时只记长度，不记内容。 */
    static String body(String raw) { return raw == null ? "无" : "长度 " + raw.length(); }   // 规则 6
    static String cut(String s) {                        // 规则 7
        return s == null || s.length() <= MAX_CHARS ? String.valueOf(s) : s.substring(0, MAX_CHARS) + "…";
    }
}

interface OrderService { void markPaid(String orderId); }

/** 调用方。 */
final class PayCallbackHandler {
    private final RecentBuffer<CallbackRecord> recent;
    private final OrderService orders;
    PayCallbackHandler(RecentBuffer<CallbackRecord> recent, OrderService orders) {
        this.recent = recent; this.orders = orders;
    }
    void handle(String orderId, Map<String, String> headers, String body) {
        record(orderId, headers, body);
        orders.markPaid(Objects.requireNonNull(orderId, "orderId"));
    }
    private void record(String orderId, Map<String, String> headers, String body) {
        try {
            recent.add(new CallbackRecord(Instant.now(), Redactor.cut(orderId),
                    Redactor.headers(headers), Redactor.body(body)));   // 规则 6：先遮再放
        } catch (RuntimeException e) {                   // 规则 8
            System.getLogger("recent").log(System.Logger.Level.WARNING, "记录回调失败 " + e.getClass());
        }
    }
    /** 管理接口读这个；接口本身要鉴权。 */
    Snapshot<CallbackRecord> recentCallbacks() { return recent.snapshot(); }
}

final class Assembly {
    static PayCallbackHandler handler(OrderService orders) {
        return new PayCallbackHandler(new RecentBuffer<>(200, WhenFull.DROP_OLDEST), orders);   // 规则 1、2
    }
}
```

### 边界情况

- 空输入：`add(null)` 抛错；订单号缺失记成 `null` 字样，业务那一步照样拒。
- 重复：回调重投各记一条，不去重。
- 并发：写和读同一把锁，锁里只有队列操作和复制。
- 上限：条数固定；单条长度靠截断。头的个数没限，对端能塞很多头时要另限。
- 长时间运行和重启：丢弃数只增；重启清空。
- 多实例：各看各的。
- 读后清空：骨架没有。需要时在同一把锁里复制并清空，丢弃数同时取走。

### 和规格卡不一样的地方

- 变体是 `NEW`，没有规格卡。和[构形页](../../../shapes/X13-limits-and-backpressure.md)比：没有水位线，不让上游停，满了直接丢。业务代码照本页。
- 记丢弃数、启动时校验容量是本页的要求。业务代码照本页的规则 1 和 4。
