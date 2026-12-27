# 认领的检查全过才放行，没人认领就拒（WebhookRequestValidator）

[← 返回](README.md) · [规格卡](../../../shapes/S22-hook-verdict-stack.md) · 实例 [`Z05-02`](cases/Z05-02.md)，贴合；[`Z13-15`](cases/Z13-15.md)，部分

## 什么时候照它写

对外开口子收别人的请求，不同来源有不同的验法，验不过、认不出来、一个验法都没装，都要拒。
例子：支付结果回调，微信、支付宝、银联各有自己的签名；认不出是哪家的回调一律 403。
什么时候别用：内部流程的黑名单、限购这类「没人反对就放行」（用 [首个拒绝即停](../../spring/x12/S22-exclude-filter.md)）。

## 框架固定的流程

配置中心的变更通知端点。过滤器手里先放一个恒拒绝的校验器，注入的清单非空才换掉它。所以一个都没装配时全部拒绝：

<!-- src: spring-cloud-config/spring-cloud-config-monitor/src/main/java/org/springframework/cloud/config/monitor/WebhookValidatorFilter.java:40-47 -->
```java
	private List<WebhookRequestValidator> validators = Collections
		.singletonList(WebhookRequestValidator.INVALID_WEBHOOK_REQUEST);

	public WebhookValidatorFilter(List<WebhookRequestValidator> validators) {
		if (!validators.isEmpty()) {
			this.validators = validators;
		}
	}
```

先挑出认领这次请求的，认领者为空或任一个不过，回 403，后面不走：

<!-- src: spring-cloud-config/spring-cloud-config-monitor/src/main/java/org/springframework/cloud/config/monitor/WebhookValidatorFilter.java:84-92 -->
```java
		ServletServerHttpRequest servletRequest = new ServletServerHttpRequest(replayable);
		List<WebhookRequestValidator> matching = validators.stream()
			.filter(validator -> validator.shouldValidate(servletRequest))
			.toList();
		if (matching.isEmpty() || !matching.stream().allMatch(validator -> validator.validate(servletRequest))) {
			response.sendError(HttpServletResponse.SC_FORBIDDEN);
			return;
		}
		filterChain.doFilter(replayable, response);
```

`matching.isEmpty()` 这半句不能省：空清单上的 `allMatch` 是真。

另一处只在一种模式下缺省拒绝：网关路由参数里的表达式引用 bean 时，三个环境类 bean 一律拒。缺省的严格模式下，整个表达式就是一个 bean 引用时照样取出来，不问任何判断；关掉严格模式后才问一个放行判断，没提供就全拒。判断只能登记一个，不是问一圈。

<!-- src: spring-cloud-gateway/spring-cloud-gateway-server-webflux/src/main/java/org/springframework/cloud/gateway/support/ShortcutConfigurable.java:264-268 -->
```java
		@SuppressWarnings("unchecked")
		private static Predicate<String> getBeanAccessPredicate(BeanFactory beanFactory) {
			return beanFactory.containsBean(BEAN_ACCESS_PREDICATE_NAME)
					? beanFactory.getBean(BEAN_ACCESS_PREDICATE_NAME, Predicate.class) : beanName -> false;
		}
```

## 实现者写什么

两个方法：是不是我这一家的、验得过不过。签名类的共用基类，取不到签名、算的时候抛异常都算不过，比较用定长时间比较：

<!-- src: spring-cloud-config/spring-cloud-config-monitor/src/main/java/org/springframework/cloud/config/monitor/Sha256WebhookRequestValidator.java:48-67 -->
```java
	@Override
	public boolean validate(ServletServerHttpRequest request) {
		String signature = getSignature(request);
		if (StringUtils.hasText(signature)) {
			try {
				return validateSha256(sign(request.getBody().readAllBytes(), secret), signature);
			}
			catch (Exception e) {
				LOG.warn("Failed to validate webhook signature", e);
				return false;
			}
		}

		return false;
	}

	static boolean validateSha256(String input, String expectedHash) throws NoSuchAlgorithmException {
		return MessageDigest.isEqual(input.getBytes(StandardCharsets.UTF_8),
				expectedHash.getBytes(StandardCharsets.UTF_8));
	}
```

内置的几家只有配了密钥才装配。

## 写错了谁来拦

编译器只管方法签名。

- 密钥漏配：校验器没装上。只配了这一家时，全部请求 403。安全，但要到第一条回调来了才知道。
- 整个验签过滤器有一个总开关 `validation-filter-enabled`，缺省开；关掉就完全不验。
- 认领靠请求头，请求头是对方可以随便写的。所以每个校验器单独拿出来都必须足够强（推断）。
- `shouldValidate` 抛异常没有接住，请求以异常结束。
- 验签只证明来源，有的家只比口令、不验请求体。多数没有时间窗，同一条通知重发仍然通过（Gitee 带时间戳的方式只拒一小时以外的）。

## 照着写

### 规则

1. 没人认领就拒绝；必须接的渠道漏装，启动失败。检查：发一个认不出来源的回调得 403；少配一家密钥，启动抛错。
2. 认领了的全部通过才放行，不是任一通过。检查：一个请求同时带两家的头、只有一家签名对，被拒。
3. 认领或验证时抛异常按拒绝处理，日志带检查器名。检查：让验证抛错，订单没改。
4. 先限长度，对原始字节验签，后面解析的就是验过的那一份。检查：超长请求在验签前被拒；改一个字节验不过。
5. 密钥不能空，签名用定长时间比较。没有「没配密钥就不验」的分支。检查：空密钥启动失败。
6. 放行结果带上是哪家验过的，业务按它处理，不按请求内容自称的渠道。检查：处理方法的参数里渠道名来自裁决。
7. 对外只给状态码，原因只进日志。检查：403 的响应体里没有原因。
8. 按渠道加事件号去重，之后才改订单。检查：同一回调发两次，只记一次账。

### 骨架

示意，已编译，未运行（Java 21）。

<!-- skel -->
```java
import java.nio.charset.StandardCharsets;
import java.security.GeneralSecurityException;
import java.security.MessageDigest;
import java.util.*;
import java.util.stream.Collectors;
import javax.crypto.Mac;
import javax.crypto.spec.SecretKeySpec;

record Callback(Map<String, String> headers, byte[] body) {}

interface CallbackVerifier {
    String channel();
    boolean claims(Callback callback);
    boolean verify(Callback callback) throws GeneralSecurityException;
}

sealed interface Verdict {
    record Pass(Set<String> channels) implements Verdict {}
    record Reject(int status, String reason) implements Verdict {}
}

record HmacVerifier(String channel, String header, String secret) implements CallbackVerifier {
    HmacVerifier {
        // 规则 5：空密钥装不起来
        if (secret == null || secret.isBlank()) throw new IllegalStateException(channel + " 没配密钥");
    }
    public boolean claims(Callback callback) { return callback.headers().containsKey(header); }
    public boolean verify(Callback callback) throws GeneralSecurityException {
        Mac mac = Mac.getInstance("HmacSHA256");
        mac.init(new SecretKeySpec(secret.getBytes(StandardCharsets.UTF_8), "HmacSHA256"));
        String expected = HexFormat.of().formatHex(mac.doFinal(callback.body()));
        String actual = callback.headers().getOrDefault(header, "");
        // 规则 5：定长时间比较
        return MessageDigest.isEqual(expected.getBytes(StandardCharsets.UTF_8), actual.getBytes(StandardCharsets.UTF_8));
    }
}

final class CallbackGate {
    private static final int MAX_BODY = 64 * 1024;
    private final List<CallbackVerifier> verifiers;

    CallbackGate(Set<String> required, List<CallbackVerifier> verifiers) {
        this.verifiers = List.copyOf(verifiers);
        Set<String> present = new HashSet<>();
        for (CallbackVerifier v : this.verifiers) present.add(v.channel());
        // 规则 1：必须接的渠道漏装就启动失败
        if (required.isEmpty() || !present.containsAll(required))
            throw new IllegalStateException("缺少验签器: 需要 " + required + "，实际 " + present);
    }

    Verdict judge(Callback callback) {
        // 规则 4：先限长度
        if (callback.body().length > MAX_BODY) return new Verdict.Reject(413, "超长");
        Set<String> passed = new LinkedHashSet<>();
        for (CallbackVerifier v : verifiers) {
            try {
                if (!v.claims(callback)) continue;
                // 规则 2：认领者有一个不过就拒绝
                if (!v.verify(callback)) return new Verdict.Reject(403, v.channel() + " 签名不对");
                passed.add(v.channel());
            } catch (GeneralSecurityException | RuntimeException e) {
                // 规则 3：异常算拒绝
                return new Verdict.Reject(403, v.channel() + " 检查出错: " + e);
            }
        }
        // 规则 1：没人认领就拒绝
        if (passed.isEmpty()) return new Verdict.Reject(403, "认不出来源");
        return new Verdict.Pass(Set.copyOf(passed));
    }
}

interface PaymentLedger {
    /** 去重和记账必须在同一个数据库事务里；重复事件返回 false。 */
    boolean applyOnce(String channel, String eventId, byte[] body);
}

final class PaymentCallbackEndpoint {
    private final CallbackGate gate;
    private final PaymentLedger ledger;

    PaymentCallbackEndpoint(PaymentLedger ledger, String wechatSecret, String alipaySecret) {
        this.ledger = ledger;
        this.gate = new CallbackGate(Set.of("wechat", "alipay"), List.of(
                new HmacVerifier("wechat", "x-wechat-sign", wechatSecret),
                new HmacVerifier("alipay", "x-alipay-sign", alipaySecret)));
    }

    int post(Callback raw) {
        // 请求头名不分大小写，统一成小写；同名两份直接抛错
        Map<String, String> headers = raw.headers().entrySet().stream()
                .collect(Collectors.toUnmodifiableMap(e -> e.getKey().toLowerCase(Locale.ROOT), Map.Entry::getValue));
        // 规则 4：复制一份，验的和用的是同一份字节
        Callback callback = new Callback(headers, raw.body().clone());
        switch (gate.judge(callback)) {
            case Verdict.Reject r -> {
                // 规则 7：原因只进日志
                System.err.println("拒绝回调: " + r.reason());
                return r.status();
            }
            case Verdict.Pass p -> {
                // 规则 6：渠道取自裁决；本业务一条回调只该有一家
                if (p.channels().size() != 1) { System.err.println("拒绝回调: " + p.channels()); return 403; }
                String channel = p.channels().iterator().next();
                // 规则 8：去重键取自签过名的内容（示意用内容摘要；真实用渠道的事件号）
                ledger.applyOnce(channel, digest(callback.body()), callback.body());
                return 200;
            }
        }
    }

    private static String digest(byte[] body) {
        try {
            return HexFormat.of().formatHex(MessageDigest.getInstance("SHA-256").digest(body));
        } catch (GeneralSecurityException e) {
            throw new IllegalStateException(e);
        }
    }
}
```

### 边界情况

- 空输入或 null：`headers`、`body` 为 null 在复制时抛错；没有签名头就没人认领，403。
- 重复或重入：`applyOnce` 返回 false 仍答 200，免得对方一直重发。
- 重放：骨架只按内容去重。渠道签名里带时间戳和事件号时，要验时间窗，用事件号去重。
- 并发：清单装配后不变；每次验签新建 `Mac`；去重靠 `applyOnce` 里的唯一约束。
- 失败或超时：`applyOnce` 抛错原样抛出，不答 200，让对方重发。
- 数量上限：请求体 64KB，是示例值；真实入口要在读流时就限长，不是读完再判。
- 长时间运行：密钥轮换期要新旧两把都认，骨架没有处理，可以在一个验签器里试两把。

### 和规格卡不一样的地方

- `claims` 返回 `false` 相当于规格卡的「没意见」。规格卡 R11、硬规则 10 要求全员没意见的结论和空栈缺省分开写在声明里，决定放不放行的两项都填拒绝。本页不做这两个字段，规则 1 写明没人认领就拒绝、必需渠道漏装启动失败，代码里固定。**照本页**：结果就是规格卡最严的那一档，认不出来源的回调没有放行的理由。
- 规格卡要求每个检查有顺序号。这里的检查只读、全过才放行，先后不影响结论，没有编号，照本页。检查之间有了先后要求时听规格卡。
