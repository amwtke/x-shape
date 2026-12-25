# 多家回调各认各的，翻成一种（PropertyPathNotificationExtractor）

[← 返回](README.md) · [规格卡](../../../shapes/S04-claim-chain.md) · 实例 [`Z05-01`](cases/Z05-01.md)，贴合

## 什么时候照它写

几家外部系统往同一个地址推通知，格式各不相同，要看请求头和内容才认得出是谁家，认出来后翻成同一种结构往下走。
业务例子：支付回调统一入口，甲、乙两个渠道的报文都翻成「哪张订单、付了多少」。
什么时候别用：每家各有自己的回调地址、或请求里有明确的渠道编码时，按键查表（S02），不用逐个问。

## 框架固定的流程

组合提取器把登记的提取器和一个内置提取器放在一起，按 `@Order` 排一次序。

<!-- src: spring-cloud-config/spring-cloud-config-monitor/src/main/java/org/springframework/cloud/config/monitor/CompositePropertyPathNotificationExtractor.java:40-47 -->
```java
public CompositePropertyPathNotificationExtractor(List<PropertyPathNotificationExtractor> extractors) {
	this.extractors = new ArrayList<>();
	if (extractors != null) {
		this.extractors.addAll(extractors);
	}
	this.extractors.add(new SimplePropertyPathNotificationExtractor());
	AnnotationAwareOrderComparator.sort(this.extractors);
}
```

收到请求后挨个调 `extract`，第一个非空的胜出。这里不捕获异常：某一家抛错，后面的不再问。

<!-- src: spring-cloud-config/spring-cloud-config-monitor/src/main/java/org/springframework/cloud/config/monitor/CompositePropertyPathNotificationExtractor.java:49-58 -->
```java
@Override
public PropertyPathNotification extract(HttpHeaders headers, Map<String, Object> request) {
	for (PropertyPathNotificationExtractor extractor : this.extractors) {
		PropertyPathNotification result = extractor.extract(headers, request);
		if (result != null) {
			return result;
		}
	}
	return null;
}
```

内置提取器不看请求头，请求体里的 `path` 是字符串或集合就认领。它的次序是 `LOWEST_PRECEDENCE - 200`，排在次序值更大的提取器前面（包括没标 `@Order` 的）。自己写的提取器要抢在它前面，得标更小的值。这是「宽认领排在哪」的问题。

全都返回 null 时，接口回一个空集合，调用方看到的是正常返回。

<!-- src: spring-cloud-config/spring-cloud-config-monitor/src/main/java/org/springframework/cloud/config/monitor/PropertyPathEndpoint.java:118-123 -->
```java
@PostMapping
public Set<String> notifyByPath(@RequestHeader HttpHeaders headers, @RequestBody Map<String, Object> request) {
	PropertyPathNotification notification = this.extractor.extract(headers, request);
	if (notification != null) {

		Set<String> services = new LinkedHashSet<>();
```

## 实现者写什么

实现 `extract(headers, payload)`：不是自己的返回 null。带提交记录的几家继承一个公共基类，必填的是「看请求头认不认」这一步，取改动路径和仓库地址可以覆盖。认了但取不到改动路径，同样返回 null。

<!-- src: spring-cloud-config/spring-cloud-config-monitor/src/main/java/org/springframework/cloud/config/monitor/BasePropertyPathNotificationExtractor.java:34-52 -->
```java
@Override
public PropertyPathNotification extract(HttpHeaders headers, Map<String, Object> request) {
	if (requestBelongsToGitRepoManager(headers)) {
		if (request.get("commits") instanceof Collection) {
			Set<String> paths = new LinkedHashSet<>();
			@SuppressWarnings("unchecked")
			Collection<Map<String, Object>> commits = (Collection<Map<String, Object>>) request.get("commits");
			addPaths(paths, commits);
			if (!paths.isEmpty()) {
				PropertyPathNotification notification = new PropertyPathNotification(paths.toArray(new String[0]));
				Set<String> repositoryUris = new LinkedHashSet<>();
				addRepositoryUris(repositoryUris, request);
				notification.setRepositoryUris(repositoryUris.toArray(new String[0]));
				return notification;
			}
		}
	}
	return null;
}
```

<!-- src: spring-cloud-config/spring-cloud-config-monitor/src/main/java/org/springframework/cloud/config/monitor/GithubPropertyPathNotificationExtractor.java:30-37 -->
```java
@Override
protected boolean requestBelongsToGitRepoManager(HttpHeaders headers) {
	return isGithubRequest(headers);
}

public static boolean isGithubRequest(HttpHeaders headers) {
	return "push".equals(headers.getFirst("X-Github-Event"));
}
```

## 写错了谁来拦

没有检查，只靠约定：

- 不是自己的却返回了结果：排在后面的那家永远收不到，不报错。
- 两家都认：次序靠前的拿走，不报错。
- 「不认识」和「认识但内容残缺」都是 null：残缺的通知会继续往后问，最后可能当成没人认。
- 报文里字段类型和预期不符：有的只当没有，有的（如提交记录里的元素不是对象）在运行时抛异常。

## 照着写

### 规则

1. 认领只看「是谁发来的」特征（请求头、固定的版本字段），不看内容能不能解析出来。检查：甲渠道缺订单号的报文得到「坏了」，不会问到下一家。
2. 回答分三种：认领、不是我的、是我的但坏了；坏了立即停，不换下一家。检查：返回类型是封闭的三种，没有 null。
3. 不设「字段碰得上就接」的宽认领项；启动时用每家的样例报文问遍全部，必须恰好本家认领。检查：加一个什么都认的提取器，启动失败。
4. 清单只在装配处给一次，复制成只读；空清单、重名启动失败。检查：传两个同名提取器，启动失败。
5. 认领者先验签再解析，验签失败算「坏了」。检查：改一个字节的报文被拒，且没有问别家。
6. 没人认领回非成功状态并计数，不回空的成功。检查：陌生报文得到 400，计数加一。
7. 提取器意外抛错时带上它的名字，回失败状态让对方重发，不接着问下一家。检查：让提取器抛错，日志里有名字，状态是 500。
8. 同一渠道的同一事件号只处理一次；没记完不回成功，记账失败撤掉去重标记。检查：同一报文发两次只记一笔；第一次记账时并发的第二次得不到 200。

### 骨架

示意，已编译，未运行（Java 21）。

<!-- skel -->
```java
import java.nio.charset.StandardCharsets;
import java.security.*;
import java.util.*;
import java.util.concurrent.*;
import java.util.concurrent.atomic.LongAdder;
import javax.crypto.Mac;
import javax.crypto.spec.SecretKeySpec;
record Callback(Map<String, String> headers, String body) {}   // 头名由入口统一转小写
record PaymentEvent(String channel, String eventId, String orderId, long cents) {}
// 规则 2：三种回答
sealed interface Claim {}
record NotMine() implements Claim {}
record Claimed(PaymentEvent event) implements Claim {}
record Broken(String reason) implements Claim {}
interface CallbackExtractor {
    String name();
    Claim extract(Callback c);
    Callback sample();   // 启动自检用，签名要能过
}
// 两家的报文格式不同时，各写一个类；这里同构，只为示范认领顺序
record HmacExtractor(String name, String marker, byte[] key) implements CallbackExtractor {
    public Claim extract(Callback c) {
        // 规则 1：只看是谁发来的，不看内容
        if (!marker.equals(c.headers().get("x-channel-event"))) return new NotMine();
        // 规则 5：先验签再解析
        byte[] given = c.headers().getOrDefault("x-sign", "").getBytes(StandardCharsets.US_ASCII);
        if (!MessageDigest.isEqual(sign(key, c.body()).getBytes(StandardCharsets.US_ASCII), given))
            return new Broken("验签失败");
        String[] f = c.body().split("\\|", -1);   // 事件号|订单号|金额（分）
        if (f.length != 3 || f[0].isBlank() || f[1].isBlank() || !f[2].matches("[1-9][0-9]{0,11}"))
            return new Broken("字段缺失或格式不对");
        return new Claimed(new PaymentEvent(name, f[0], f[1], Long.parseLong(f[2])));
    }
    public Callback sample() {
        String body = "evt-sample|order-sample|1";
        return new Callback(Map.of("x-channel-event", marker, "x-sign", sign(key, body)), body);
    }
    static String sign(byte[] key, String body) {
        try {
            Mac mac = Mac.getInstance("HmacSHA256");
            mac.init(new SecretKeySpec(key, "HmacSHA256"));
            return HexFormat.of().formatHex(mac.doFinal(body.getBytes(StandardCharsets.UTF_8)));
        } catch (GeneralSecurityException e) { throw new IllegalStateException(e); }
    }
}
interface Ledger { void markPaid(PaymentEvent e); }
final class CallbackEndpoint {
    private final List<CallbackExtractor> extractors;
    private final Ledger ledger;
    private final Map<String, Boolean> done = new ConcurrentHashMap<>();   // 生产上用唯一索引
    final LongAdder unclaimed = new LongAdder();

    CallbackEndpoint(List<CallbackExtractor> list, Ledger ledger) {
        // 规则 4：清单只给一次，只读
        this.extractors = List.copyOf(list);
        this.ledger = ledger;
        Set<String> names = new HashSet<>();
        for (CallbackExtractor x : extractors)
            if (!names.add(x.name())) throw new IllegalStateException("重名: " + x.name());
        if (names.isEmpty()) throw new IllegalStateException("没有任何提取器");
        // 规则 3：样例必须恰好本家认领
        for (CallbackExtractor owner : extractors) {
            if (!(owner.extract(owner.sample()) instanceof Claimed))
                throw new IllegalStateException(owner.name() + " 认不下自己的样例");
            List<String> claimers = extractors.stream()
                    .filter(x -> !(x.extract(owner.sample()) instanceof NotMine))
                    .map(CallbackExtractor::name).toList();
            if (!claimers.equals(List.of(owner.name())))
                throw new IllegalStateException(owner.name() + " 的样例认领者是 " + claimers);
        }
    }

    int receive(Callback c) {
        for (CallbackExtractor x : extractors) {
            Claim claim;
            try {
                claim = Objects.requireNonNull(x.extract(c), "返回了 null");
            } catch (RuntimeException e) {
                // 规则 7：带名字，不问下一家
                System.err.println("提取器出错 " + x.name() + ": " + e);
                return 500;
            }
            switch (claim) {
                case NotMine n -> { }
                // 规则 2：坏了就停
                case Broken b -> { System.err.println(x.name() + " 拒绝: " + b.reason()); return 400; }
                case Claimed ok -> { return apply(ok.event()); }
            }
        }
        // 规则 6：没人认领算失败
        unclaimed.increment();
        return 400;
    }

    private int apply(PaymentEvent e) {
        String key = e.channel() + ":" + e.eventId();
        // 规则 8：去重；记完的回成功，还在记的让对方稍后重发；记账失败撤标记
        Boolean before = done.putIfAbsent(key, false);
        if (before != null) return before ? 200 : 503;
        boolean recorded = false;
        try {
            ledger.markPaid(e);
            done.put(key, true);
            recorded = true;
            return 200;
        } catch (RuntimeException ex) {
            System.err.println("记账失败 " + key + ": " + ex);
            return 500;
        } finally {
            if (!recorded) done.remove(key);
        }
    }
}
final class Wiring {
    static CallbackEndpoint endpoint(byte[] keyA, byte[] keyB, Ledger ledger) {
        return new CallbackEndpoint(List.of(new HmacExtractor("甲", "a.paid", keyA),
                new HmacExtractor("乙", "b.paid", keyB)), ledger);
    }   // Web 入口收到回调后调 receive，返回值作状态码
}
```

### 边界情况

- 空输入或 null：缺请求头就没人认领，回 400；缺签名或字段是「坏了」。
- 重复或重入：按渠道加事件号去重。记完的回 200，正在记的回 503。内存标记重启即丢，多实例之间也不共享；生产上用数据库唯一索引，和记账放在同一事务。
- 并发：清单只读，提取器无状态。
- 失败或超时后结果不明：回 500 让渠道重发；`markPaid` 要能安全重做。
- 数量或时间上限：骨架没有处理，入口要限制请求体大小，签名里要带时间戳防重放。
- 长时间运行：`done` 会一直增长，生产上换成带保留期的表。

### 和规格卡不一样的地方

- 框架用 null 表示「不是我的」；听规格卡，用三种回答。
- 框架放了一个宽认领的内置项，次序靠注解；听本页：业务里不设宽认领，启动时用样例查重叠。
- 规格卡要求只通过链的 builder 声明；骨架用构造方法加只读清单，效果相同。
