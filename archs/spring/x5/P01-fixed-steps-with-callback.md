# 步骤写死，可变处传回调（DefaultRestClient）

[← 返回](README.md) · [规格卡](../../../shapes/examples/P01-myluncher.md) · 实例 `Z24-01`，部分（步骤写死，只在固定位置留回调）

## 什么时候照它写

**先选写法。** 默认直接写一个方法顺序调用，什么框架都别搭。步骤多、流程重要，都不是搭的理由。只有下表某一行的情况整条对得上，才按那一行搭；一行都对不上就别搭。

| 你的情况 | 写法 | 例子页 |
|---|---|---|
| 步骤会随需求增减，来自多个模块 | 步骤登记成清单逐个跑 | [listed-steps](P01-listed-steps.md) |
| 步骤稳定，少数几步按子类型不同 | 步骤写死，子类覆盖 | [fixed-steps-with-overrides](P01-fixed-steps-with-overrides.md) |
| 步骤稳定，差异由每次调用或装配时给，几种差异要自由组合 | 步骤写死，注入策略或回调 | [fixed-steps-with-callback](P01-fixed-steps-with-callback.md) |

本页是第三种。建立、发出、收尾这些步骤谁都不该改，但请求体和结果怎么处理每次调用都不同。
业务例子：调支付渠道。固定「建请求 → 写报文 → 发出 → 处理应答 → 关连接」，报文和应答处理由各支付场景传入。
别用：调用方要改步骤顺序或插入新步骤时，回调位置不够用。

## 框架固定的流程

主干写在一个方法里。写请求体、改请求、处理应答是传进来的对象。

<!-- src: spring-web/src/main/java/org/springframework/web/client/DefaultRestClient.java:558-571 -->
```java
if (this.body != null) {
	this.body.writeTo(clientRequest);
}
if (this.httpRequestConsumer != null) {
	this.httpRequestConsumer.accept(clientRequest);
}
clientResponse = clientRequest.execute();
observationContext.setResponse(clientResponse);
ConvertibleClientHttpResponse convertibleWrapper = new DefaultConvertibleClientHttpResponse(clientResponse, this.hints);
T result = exchangeFunction.exchange(clientRequest, convertibleWrapper);
if (close && isStreamingResult(result)) {
	close = false;
}
return result;
```

收尾在 `finally`：关观测，按 `close` 决定关不关应答。回调抛错也走这里。

<!-- src: spring-web/src/main/java/org/springframework/web/client/DefaultRestClient.java:586-596 -->
```java
finally {
	if (observationScope != null) {
		observationScope.close();
	}
	if (observation != null) {
		observation.stop();
	}
	if (close && clientResponse != null) {
		clientResponse.close();
	}
}
```

装配期注入的策略在建请求时套上：拦截器换掉请求工厂，初始化器逐个调。

<!-- src: spring-web/src/main/java/org/springframework/web/client/DefaultRestClient.java:701-705 -->
```java
ClientHttpRequest request = factory.createRequest(uri, this.httpMethod);
if (DefaultRestClient.this.initializers != null) {
	DefaultRestClient.this.initializers.forEach(initializer -> initializer.initialize(request));
}
return request;
```

## 实现者写什么

框架自带的回调在 `retrieve()` 这条路上：读应答体，读之前跑状态处理器。

<!-- src: spring-web/src/main/java/org/springframework/web/client/DefaultRestClient.java:878-885 -->
```java
private <T> @Nullable T readBody(
		HttpRequest request, ClientHttpResponse response, Type bodyType, Class<T> bodyClass,
		@Nullable Map<String, Object> hints) {

	return DefaultRestClient.this.readWithMessageConverters(
			response, () -> applyStatusHandlers(request, response), bodyType, bodyClass, hints);

}
```

## 写错了谁来拦

状态处理器只执行第一个匹配上的。

<!-- src: spring-web/src/main/java/org/springframework/web/client/DefaultRestClient.java:892-897 -->
```java
for (StatusHandler handler : this.statusHandlers) {
	if (handler.test(response)) {
		handler.handle(request, response);
		return;
	}
}
```

发请求时的 `IOException` 包成 `ResourceAccessException`。`retrieve()` 读应答体时的 IO 错误包成 `RestClientException`，不是前者。回调签名由编译器查。

框架的坑：

- 直接用 `exchange(回调)` 时，这个方法不跑状态处理器。4xx、5xx 不会自动抛错，回调自己得查状态码（`DefaultRestClient.java:567`）。
- 匹配上的处理器如果什么都不抛，后面的默认处理器也不会执行，错误应答会被当正常内容读。
- 返回值是 `InputStream`、`InputStreamResource`（或装着它们的 `ResponseEntity`）时，框架不关应答（`DefaultRestClient.java:568-570`），调用方自己关。流包在别的对象里返回的，应答照样被关掉。

## 照着写

规则：

1. 主方法里取资源和还资源成对写在同一个 `try/finally`，回调拿不到「关闭」这个动作。
2. 回调是必填参数就在入口判空，报错早于任何副作用。
3. 错误应答的判断放在主干里，回调只处理成功结果。不要让每个回调自己记得查。
4. 异常统一包装一次，保留原因。
5. 回调返回值如果还依赖连接（流、游标），在类型上单独区分，写明谁来关。

示意，已编译，未运行（Java）：

```text
interface Channel extends AutoCloseable {
    Reply send(byte[] body) throws IOException;
    void close();
}
record Reply(int status, byte[] body) { }

final class PaymentGateway {
    private final Supplier<Channel> channels;
    PaymentGateway(Supplier<Channel> channels) { this.channels = channels; }

    <T> T call(Supplier<byte[]> writeBody, Function<byte[], T> onSuccess) {
        Objects.requireNonNull(writeBody);
        Objects.requireNonNull(onSuccess);
        byte[] body = writeBody.get();
        try (Channel ch = channels.get()) {
            Reply reply = ch.send(body);
            if (reply.status() >= 400) {
                throw new IllegalStateException("渠道返回 " + reply.status());
            }
            return onSuccess.apply(reply.body());
        }
        catch (IOException e) {
            throw new UncheckedIOException("调用渠道失败", e);
        }
    }
}
```

和规格卡不一样的地方：

- 步骤不是清单，没有排序号；可变部分是对象参数。
- 步骤间用局部变量传话，没有共享上下文。
- 失败只做收尾（关应答、关观测），错误只记到观测里，不记入步骤共享的上下文，也不撤销。已发出的请求收不回来。
