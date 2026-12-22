# 两边各报清单，求交定格式（AbstractMessageConverterMethodProcessor）

[← 返回](README.md) · [规格卡](../../../shapes/S06-capability-negotiation.md) · 实例 `Z29-05`，贴合

## 什么时候照它写

对方说自己能收什么，我方说自己能出什么，要定出这次用哪一个。业务例子：给商户推对账单，商户声明能收 `CSV`、`JSON`，账单类型声明能生成 `JSON`、`PDF`。
什么时候别用：格式由合同写死时直接用。双方要多轮讨价还价时，这个一次定音的做法不够。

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

1. 双方能力都是显式清单，挑选只在一个函数里。检查：业务处理器里没有按对方名字写的 `if`。
2. 排序规则写死并可测：对方偏好优先；清单里有通配符时，再按具体程度。检查：同样输入总得同样结果。
3. 先去掉对方明确拒绝的项（权重 0），再求交。检查：只有被拒项时返回失败。
4. 兜底清单是常量，只给指定的场合（如错误报文）。检查：正常账单不会走兜底。
5. 我方声明的每种格式，启动时核对一定有生成器。框架不查，业务自己查。

示意，已编译，未运行（Java）：

<!-- stub: record Statement(String id) {} -->

```text
record Offer(String format, double weight) {}   // 这里格式都写全、没有通配符，所以只按权重排
interface Renderer { String format(); byte[] render(Statement s); }

final class Negotiator {
    private final Map<String, Renderer> renderers = new HashMap<>();
    Negotiator(List<Renderer> all, Set<String> declared) {
        all.forEach(r -> renderers.put(r.format(), r));
        if (!renderers.keySet().containsAll(declared))
            throw new IllegalStateException("声明了却没有生成器: " + declared);
    }
    Renderer choose(List<Offer> accepted, Set<String> producible, boolean isError) {
        Optional<String> hit = accepted.stream()
                .filter(o -> o.weight() > 0)
                .sorted(Comparator.comparingDouble(Offer::weight).reversed())
                .map(Offer::format)
                .filter(producible::contains)
                .findFirst();
        if (hit.isEmpty() && isError) hit = Optional.of("json");   // 固定兜底
        return hit.map(renderers::get)
                .orElseThrow(() -> new IllegalStateException("没有双方都支持的格式"));
    }
}
```

和规格卡不一样的地方：

- 能力是带权重、带通配符的类型清单，不是位图。结果只选一个。
- 每次请求现算，不是建连时协商一次后记住。
- 兜底很窄，只给 `ProblemDetail`。其余情况直接拒绝，不降级。
