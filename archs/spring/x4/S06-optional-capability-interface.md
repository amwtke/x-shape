# 有这个能力就用，没有走通用路（ZeroCopyHttpOutputMessage）

[← 返回](README.md) · [规格卡](../../../shapes/S06-capability-negotiation.md) · 实例 `Z21-08`，贴合

## 什么时候照它写

下游实现能力参差，多数只会基本动作，少数有更省的做法。业务例子：发货时通知仓库，有的仓库系统支持整单批量下发，其余只能逐行下发。
什么时候别用：能力很多且要组合时，用能力清单或位图。没有通用兜底路径时，应当让它成为必实现接口。

## 框架固定的流程

写消息体之前用 `instanceof` 问一下：能延后流式写就交回调，不能就直接写进输出流。

<!-- src: spring-web/src/main/java/org/springframework/http/converter/AbstractHttpMessageConverter.java:199-224 -->
```java
	if (outputMessage instanceof StreamingHttpOutputMessage streamingOutputMessage) {
		streamingOutputMessage.setBody(new StreamingHttpOutputMessage.Body() {
			@Override
			public void writeTo(OutputStream outputStream) throws IOException {
				writeInternal(t, new HttpOutputMessage() {
					@Override
					public OutputStream getBody() {
						return outputStream;
					}
					@Override
					public HttpHeaders getHeaders() {
						return headers;
					}
				});
			}
			@Override
			public boolean repeatable() {
				return canWriteRepeatedly(t, null);
			}
		});
	}
	else {
		writeInternal(t, outputMessage);
		outputMessage.getBody().flush();
	}
}
```

响应式写文件也一样：先试零拷贝，返回 `null` 就走编码器。

<!-- src: spring-web/src/main/java/org/springframework/http/codec/ResourceHttpMessageWriter.java:111-129 -->
```java
return addDefaultHeaders(message, resource, mediaType, hints)
		.then(Mono.defer(() -> {
			Mono<Void> result = zeroCopy(resource, null, message, hints);
			if (result != null) {
				return result;
			}

			Mono<Resource> input = Mono.just(resource);
			DataBufferFactory factory = message.bufferFactory();
			MediaType contentType = message.getHeaders().getContentType();

			Flux<DataBuffer> body = this.encoder.encode(input, factory, type, contentType, hints)
					.subscribeOn(Schedulers.boundedElastic());

			if (logger.isDebugEnabled()) {
				body = body.doOnNext(buffer -> Hints.touchDataBuffer(buffer, hints, logger));
			}

			return message.writeWith(body);
```

探测条件有两个：对方实现了子接口，**而且**资源确实是文件。取路径出错也返回 `null`，退回通用路。

<!-- src: spring-web/src/main/java/org/springframework/http/codec/ResourceHttpMessageWriter.java:191-206 -->
```java
if (message instanceof ZeroCopyHttpOutputMessage zeroCopyHttpOutputMessage && resource.isFile()) {
	try {
		Path filePath = resource.getFilePath();
		long pos = (region != null ? region.getPosition() : 0);
		long count = (region != null ? region.getCount() : Files.size(filePath));
		if (logger.isDebugEnabled()) {
			String formatted = region != null ? "region " + pos + "-" + (count) + " of " : "";
			logger.debug(Hints.getLogPrefix(hints) + "Zero-copy " + formatted + "[" + resource + "]");
		}
		return zeroCopyHttpOutputMessage.writeWith(filePath, pos, count);
	}
	catch (IOException ignore) {
		// returning null below leads to fallback code path
	}
}
return null;
```

## 实现者写什么

实现子接口就等于声明能力，没有别的登记。框架的流式请求基类只存下回调，执行时才调用；并且挡住两种写法混用。

<!-- src: spring-web/src/main/java/org/springframework/http/client/AbstractStreamingClientHttpRequest.java:61-68 -->
```java
@Override
public final void setBody(Body body) {
	Assert.notNull(body, "Body must not be null");
	assertNotExecuted();
	Assert.state(this.bodyStream == null, "Invoke either getBody or setBody; not both");

	this.body = body;
}
```

转发数据给下游请求的一层，同样先问再用：

<!-- src: spring-web/src/main/java/org/springframework/http/client/AbstractBufferingClientHttpRequest.java:70-75 -->
```java
if (request instanceof StreamingHttpOutputMessage streamingOutputMessage) {
	streamingOutputMessage.setBody(bufferedOutput);
}
else {
	StreamUtils.copy(bufferedOutput, request.getBody());
}
```

`Body` 上还有一个子能力 `repeatable()`，默认 `false`（`StreamingHttpOutputMessage.java:80`）。能重写一遍的要自己改成 `true`。

## 写错了谁来拦

编译器只查方法签名。没声明能力不报错，静默走通用路。

最容易踩的是包装层（从代码看）：

- `ServerHttpResponseDecorator` 只实现 `ServerHttpResponse`。响应一旦被它包一层，`instanceof ZeroCopyHttpOutputMessage` 就是假，零拷贝悄悄没了。
- 带拦截器的客户端请求 `InterceptingClientHttpRequest` 继承的是缓冲基类，不是流式消息。转换器会先把整个体写进内存。

结果都对，只是变慢、变费内存。没有日志告诉你能力丢了。

## 照着写

1. 基本接口必须能独立完成全部功能，能力接口只是更省。检查：删掉能力分支，测试照样过。
2. 能力用子接口声明，调用方只在一处探测。检查：全库对这个接口的 `instanceof` 能数得过来。
3. 快路的前提条件和能力一起判断，不满足就退回，不要抛错。检查：有「支持但本单不适用」的测试。
4. 写包装类时，被包对象有的能力要一起转发。检查：包装前后 `instanceof` 结果一致。
5. 走通用路时记一条可统计的日志或指标。框架没做，业务要做。
6. 退回只能发生在快路还没产生副作用之前。

示意，已编译，未运行（Java）：

<!-- stub: record Line(String sku) {} static void log(String s) {} -->
<!-- stub: static class AuditedWarehouse implements Warehouse { AuditedWarehouse(Warehouse w) {} public void ship(String o, Line l) {} } -->
<!-- stub: static class AuditedBatchWarehouse extends AuditedWarehouse implements BatchWarehouse { AuditedBatchWarehouse(BatchWarehouse w) { super(w); } public int maxBatch() { return 1; } public void shipAll(String o, List<Line> l) {} } -->

```text
interface Warehouse {
    void ship(String orderId, Line line);                     // 所有仓库都有
}
interface BatchWarehouse extends Warehouse {
    int maxBatch();
    void shipAll(String orderId, List<Line> lines);           // 可选能力
}
final class Dispatcher {
    void dispatch(Warehouse w, String orderId, List<Line> lines) {
        if (w instanceof BatchWarehouse b && lines.size() <= b.maxBatch()) {
            b.shipAll(orderId, lines);
            return;
        }
        log("逐行下发: " + w.getClass().getSimpleName());
        lines.forEach(line -> w.ship(orderId, line));
    }
}
// 包装类要按被包对象的能力分两个版本
static Warehouse audited(Warehouse w) {
    return (w instanceof BatchWarehouse b)
            ? new AuditedBatchWarehouse(b)
            : new AuditedWarehouse(w);
}
```

和规格卡不一样的地方：

- 只有一方声明能力，没有两端求交。
- 能力用类型表达，不是清单。没有「对方要求、我不支持就拒绝」这条路。
