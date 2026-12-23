# 两边各报清单，求交定格式（AbstractMessageConverterMethodProcessor）

[← 返回](README.md) · [规格卡](../../../shapes/S06-capability-negotiation.md) · 实例 `Z29-05`，贴合 · [直接看「照着写」](#照着写)

## 什么时候照它写

对方说自己能收什么，我方说自己能出什么，要定出这次用哪一个。业务例子：给商户推对账单，商户声明能收 `CSV`、`JSON`，账单类型声明能生成 `JSON`、`PDF`。
什么时候别用：格式由合同写死时直接用，双方要多轮商量时一次定音不够。只有对方「有或没有某个能力」时，改用[有能力就用，没有走通用路](S06-optional-capability-interface.md)。

## 框架固定的流程

响应上已经预设了具体的 `Content-Type` 就直接用，不协商。否则走下面的步骤。

第一步，拿我方清单。映射上写了 `produces` 就只认它，不再问转换器：

<!-- src: spring-webmvc/src/main/java/org/springframework/web/servlet/mvc/method/annotation/AbstractMessageConverterMethodProcessor.java:535-539 -->
```java
Set<MediaType> mediaTypes =
		(Set<MediaType>) request.getAttribute(HandlerMapping.PRODUCIBLE_MEDIA_TYPES_ATTRIBUTE);
if (!CollectionUtils.isEmpty(mediaTypes)) {
	return new ArrayList<>(mediaTypes);
}
```

第二步，求交。两两比对，兼容的取更具体的那个，并带上对方的 q 值：

<!-- src: spring-webmvc/src/main/java/org/springframework/web/servlet/mvc/method/annotation/AbstractMessageConverterMethodProcessor.java:569-577 -->
```java
Set<MediaType> compatibleTypes = new LinkedHashSet<>();
for (MediaType requestedType : acceptableTypes) {
	for (MediaType producibleType : producibleTypes) {
		if (requestedType.isCompatibleWith(producibleType)) {
			compatibleTypes.add(getMostSpecificMediaType(requestedType, producibleType));
		}
	}
}
return new ArrayList<>(compatibleTypes);
```

第三步，交集为空时的固定兜底：错误详情对象 `ProblemDetail` 再和 `problem+json/xml` 求一次交；还为空且有响应体就报 406。

<!-- src: spring-webmvc/src/main/java/org/springframework/web/servlet/mvc/method/annotation/AbstractMessageConverterMethodProcessor.java:387-402 -->
```java
List<MediaType> compatibleMediaTypes = determineCompatibleMediaTypes(acceptableTypes, producibleTypes);

// For ProblemDetail, fall back on RFC 9457 format
if (compatibleMediaTypes.isEmpty() && ProblemDetail.class.isAssignableFrom(valueType)) {
	compatibleMediaTypes = determineCompatibleMediaTypes(PROBLEM_MEDIA_TYPES, producibleTypes);
}

if (compatibleMediaTypes.isEmpty()) {
	if (logger.isDebugEnabled()) {
		logger.debug("No match for " + acceptableTypes + ", supported: " + producibleTypes);
	}
	if (body != null) {
		throw new HttpMediaTypeNotAcceptableException(producibleTypes);
	}
	return;
}
```

第四步，按 q 值和具体程度排序，取第一个具体类型；只剩 `*/*` 这类通配时用二进制流。

<!-- src: spring-webmvc/src/main/java/org/springframework/web/servlet/mvc/method/annotation/AbstractMessageConverterMethodProcessor.java:404-415 -->
```java
MimeTypeUtils.sortBySpecificity(compatibleMediaTypes);

for (MediaType mediaType : compatibleMediaTypes) {
	if (mediaType.isConcrete()) {
		selectedMediaType = mediaType;
		break;
	}
	else if (mediaType.isPresentIn(ALL_APPLICATION_MEDIA_TYPES)) {
		selectedMediaType = MediaType.APPLICATION_OCTET_STREAM;
		break;
	}
}
```

## 实现者写什么

实现者只声明清单：映射的 `produces`、转换器的 `getSupportedMediaTypes` 和 `canWrite`、取 `Accept` 的策略。框架自带的做法是匹配到路由时把 `produces` 存进请求属性（`RequestMappingInfoHandlerMapping.java:136-142`），上面第一步从那里读。

## 写错了谁来拦

全是运行时。`Accept` 头解析不了时，只有错误响应（4xx、5xx）或空体会静默丢掉内容：

<!-- src: spring-webmvc/src/main/java/org/springframework/web/servlet/mvc/method/annotation/AbstractMessageConverterMethodProcessor.java:370-378 -->
```java
catch (HttpMediaTypeNotAcceptableException ex) {
	int series = outputMessage.getServletResponse().getStatus() / 100;
	if (body == null || series == 4 || series == 5) {
		if (logger.isDebugEnabled()) {
			logger.debug("Ignoring error response content (if any). " + ex);
		}
		return;
	}
	throw ex;
```

选好类型后没有转换器能写：

<!-- src: spring-webmvc/src/main/java/org/springframework/web/servlet/mvc/method/annotation/AbstractMessageConverterMethodProcessor.java:469-479 -->
```java
if (body != null) {
	Set<MediaType> producibleMediaTypes =
			(Set<MediaType>) inputMessage.getServletRequest()
					.getAttribute(HandlerMapping.PRODUCIBLE_MEDIA_TYPES_ATTRIBUTE);

	if (isContentTypePreset || !CollectionUtils.isEmpty(producibleMediaTypes)) {
		throw new HttpMessageNotWritableException(
				"No converter for [" + valueType + "] with preset Content-Type '" + contentType + "'");
	}
	throw new HttpMediaTypeNotAcceptableException(getSupportedMediaTypes(body.getClass()));
}
```

注意几处（从代码看）：

- `produces` 写了一个没有转换器支持的类型，启动不报错，请求到了才抛 `HttpMessageNotWritableException`。
- 默认实现里，没有任何转换器支持时清单是 `[*/*]` 而不是空（`:557`）。所以第 382 行的「No converter」基本走不到，最后多半由上面这段报错。
- 交集为空时，即使是错误响应也照样抛 406。「错误状态丢掉响应体」只发生在 `Accept` 解析失败时。
- `q=0` 表示「不要」，但求交和挑选都没有过滤它。只剩它时仍可能被选中。

## 照着写

### 规则

1. 双方能力都是显式清单，挑选只在一个函数里。检查：业务处理器里没有按商户名写的 `if`。
2. 格式用枚举。配置里写了枚举没有的名字，装载时就拒绝。检查：商户配 `xlsx` 时装载失败。
3. 先去掉权重为 0 的项，再求交。检查：只剩被拒项时返回失败。
4. 排序写死：对方权重高的优先，权重相同按我方声明顺序。检查：同样输入总是同样结果。
5. 兜底是常量，只给错误报文。检查：正常账单没有交集时不会退成 JSON。
6. 启动时核对：我方声明的每种格式都有生成器，生成器不重复。框架不查这个。检查：少注册一个生成器，启动失败。
7. 挑不出来就带上双方清单拒绝，发生在生成和推送之前。检查：拒绝时没有任何外发。
8. 对方没声明任何格式，当作什么都不支持。检查：空清单得到失败。

### 骨架

示意，已编译，未运行（Java 21）。

<!-- skel -->
```java
import java.util.*;

// 规则 2：能力用枚举
enum Format {
    JSON, CSV, PDF;
    static Format parse(String s) {                  // 不认识的名字抛 IllegalArgumentException
        return valueOf(Objects.requireNonNull(s).trim().toUpperCase(Locale.ROOT));
    }
}

record Offer(Format format, double weight) {
    Offer {
        Objects.requireNonNull(format);
        if (!(weight >= 0 && weight <= 1)) throw new IllegalArgumentException("权重要在 0 到 1");
    }
}

record Statement(String id, String merchantId, long cents, boolean errorReport) {}

interface Renderer {
    Format format();
    byte[] render(Statement s);
}

final class NotAcceptable extends RuntimeException {
    NotAcceptable(List<Offer> accepted, List<Format> producible) {
        super("没有双方都支持的格式。对方: " + accepted + "，我方: " + producible);
    }
}

// 规则 1：挑选只在这里
final class Negotiator {
    private static final Format ERROR_FALLBACK = Format.JSON;    // 规则 5
    private final Map<Format, Renderer> renderers = new EnumMap<>(Format.class);
    private final List<Format> producible;                       // 顺序就是同权重时的偏好

    Negotiator(List<Renderer> all, List<Format> declared) {
        for (Renderer r : all)
            if (renderers.put(r.format(), r) != null)            // 规则 6
                throw new IllegalStateException("生成器重复: " + r.format());
        List<Format> needed = new ArrayList<>(declared);
        needed.add(ERROR_FALLBACK);
        if (!renderers.keySet().containsAll(needed))             // 规则 6
            throw new IllegalStateException("声明了却没有生成器: " + needed);
        producible = List.copyOf(declared);
    }

    Renderer choose(List<Offer> accepted, boolean errorReport) {
        Format best = null;
        double bestWeight = 0;                                   // 规则 3：权重 0 永远选不上
        for (Format ours : producible) {                         // 规则 8：accepted 为空时选不出
            for (Offer o : accepted) {
                if (o.format() == ours && o.weight() > bestWeight) {   // 规则 4
                    best = ours;
                    bestWeight = o.weight();
                }
            }
        }
        if (best != null) return renderers.get(best);
        // 规则 5：只有错误报文走兜底；对方明确拒收 JSON 时也不硬塞
        boolean refused = accepted.stream().anyMatch(o -> o.format() == ERROR_FALLBACK && o.weight() == 0);
        if (errorReport && !refused) return renderers.get(ERROR_FALLBACK);
        throw new NotAcceptable(accepted, producible);           // 规则 7
    }
}

final class Renderers implements Renderer {          // 示意用的生成器
    private final Format format;
    Renderers(Format format) { this.format = format; }
    public Format format() { return format; }
    public byte[] render(Statement s) {
        return (format + ":" + s.id() + ":" + s.cents()).getBytes(java.nio.charset.StandardCharsets.UTF_8);
    }
}

interface Merchants {
    List<Offer> accepted(String merchantId);         // 没配返回空表
}

final class ConfiguredMerchants implements Merchants {   // 启动时把配置装进来
    private final Map<String, List<Offer>> offers = new HashMap<>();   // 只在构造器里写
    ConfiguredMerchants(Map<String, Map<String, Double>> config) {
        config.forEach((merchant, formats) -> offers.put(merchant, formats.entrySet().stream()
                // 规则 2：不认识的格式名在这里就抛异常
                .map(e -> new Offer(Format.parse(e.getKey()), e.getValue()))
                .toList()));
    }
    public List<Offer> accepted(String merchantId) { return offers.getOrDefault(merchantId, List.of()); }
}

interface Outbox {
    void send(String merchantId, String statementId, Format format, byte[] body);
}

final class StatementPusher {                        // 调用方
    private final Negotiator negotiator;
    private final Merchants merchants;
    private final Outbox outbox;
    StatementPusher(Merchants merchants, Outbox outbox) {
        // 装配：清单来自代码里这一处
        negotiator = new Negotiator(
                List.of(new Renderers(Format.JSON), new Renderers(Format.CSV), new Renderers(Format.PDF)),
                List.of(Format.JSON, Format.CSV));
        this.merchants = merchants;
        this.outbox = outbox;
    }

    void push(Statement s) {
        Objects.requireNonNull(s, "statement");
        // 规则 7：先挑格式，挑不出就什么都不做
        Renderer r = negotiator.choose(merchants.accepted(s.merchantId()), s.errorReport());
        outbox.send(s.merchantId(), s.id(), r.format(), r.render(s));
    }
}
```

### 边界情况

- 空输入或 null：账单为 `null` 抛异常；商户没声明格式就拒绝（错误报文除外）。
- 重复：同一格式声明多次，取最高权重。任一项权重 0、另一项大于 0 时按大于 0 的算，要更严就在装载时拒绝重复项。
- 并发：`Negotiator` 建好后只读。
- 失败或超时后结果不明：发送超时是否已收到不知道。`statementId` 用作对方的幂等号，重发由 `Outbox` 处理，骨架没有写。
- 上限：清单很短。外部直接传来的清单要限长，框架在排序时超过 50 项就拒绝。
- 长时间运行：每次推送现取商户清单。示意的 `ConfiguredMerchants` 只在启动时装载；要改了就生效，换成现读配置库的实现。
- 通配符（`*`）：骨架不支持，`Format.parse` 会拒绝。

### 和规格卡不一样的地方

- 能力是带权重的类型清单，结果只选一个；规格卡是求出一组功能开关。业务代码听本页：只挑一种格式时这样写。
- 框架里对方没说能收什么（没有 `Accept`）按什么都能收处理，清单里不认识的类型直接忽略。规格卡要求没声明就是不支持、未知名拒绝。业务代码听规格卡。
- 框架每次请求现算，不记协商结果。规格卡有「生效集合」和变化通知。业务代码听本页：现算更简单，结果不用失效。
