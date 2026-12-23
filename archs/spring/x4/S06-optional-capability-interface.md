# 有这个能力就用，没有走通用路（ZeroCopyHttpOutputMessage）

[← 返回](README.md) · [规格卡](../../../shapes/S06-capability-negotiation.md) · 实例 `Z21-08`，贴合 · [直接看「照着写」](#照着写)

## 什么时候照它写

下游实现能力参差，多数只会基本动作，少数有更省的做法。业务例子：发货时通知仓库，有的仓库系统支持整单批量下发，其余只能逐行下发。
什么时候别用：没有通用兜底路径时，让它成为必实现接口。两边各有一份清单、要挑一个时，改用[两边求交定格式](S06-media-type-negotiation.md)。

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

### 规则

1. 基本接口必须能独立完成全部功能，能力接口只是更省。检查：删掉快路分支，测试照样过。
2. 能力用子接口声明，业务只在一处探测。检查：全库对这个接口的 `instanceof` 只有发货这一处和装配时的包装。
3. 快路的前提条件和能力一起判断，不满足就退回，不抛错。检查：有「支持批量但本单超上限」的用例。
4. 包装类按被包对象的能力分版本，装配后核对能力没丢。检查：包装前后 `instanceof` 结果一致。
5. 走通用路时记一条可统计的日志。框架没做。检查：日志里能数出退回次数。
6. 快路开始以后失败，不自动改走慢路，向上报结果不明。检查：批量接口抛异常时，逐行接口零调用。
7. 能力带的数值在装配时校验。检查：上限小于 1 的实现启动失败。
8. 每行带稳定的幂等号，重做不重复发货。检查：同一订单发两次，号一样。

### 骨架

示意，已编译，未运行（Java 21）。

<!-- skel -->
```java
import java.util.*;

record Line(String idemKey, String sku, int qty) {}

// 规则 1：基本接口能做完所有事
interface Warehouse {
    String id();
    void ship(String orderId, Line line);
}

// 规则 2：可选能力用子接口声明
interface BatchWarehouse extends Warehouse {
    int maxBatch();
    void shipAll(String orderId, List<Line> lines);
}

class Audited implements Warehouse {
    final Warehouse inner;
    Audited(Warehouse inner) { this.inner = inner; }
    public String id() { return inner.id(); }
    public void ship(String orderId, Line line) {
        System.getLogger("audit").log(System.Logger.Level.INFO, "ship " + orderId + " " + line.idemKey());
        inner.ship(orderId, line);
    }
}

// 规则 4：被包对象有批量能力，包装类也要有
final class AuditedBatch extends Audited implements BatchWarehouse {
    private final BatchWarehouse batch;
    AuditedBatch(BatchWarehouse inner) { super(inner); this.batch = inner; }
    public int maxBatch() { return batch.maxBatch(); }
    public void shipAll(String orderId, List<Line> lines) {
        System.getLogger("audit").log(System.Logger.Level.INFO, "shipAll " + orderId + " x" + lines.size());
        batch.shipAll(orderId, lines);
    }
}

final class ShipUnknown extends RuntimeException {
    ShipUnknown(String orderId, Throwable cause) { super("发货结果不明，先查仓库: " + orderId, cause); }
}

final class Warehouses {                                  // 装配
    private final Map<String, Warehouse> byId = new HashMap<>();
    Warehouses(List<Warehouse> raw) {
        for (Warehouse w : raw) {
            if (w instanceof BatchWarehouse b && b.maxBatch() < 1)        // 规则 7
                throw new IllegalStateException("批量上限不合法: " + w.id());
            Warehouse wrapped = w instanceof BatchWarehouse b ? new AuditedBatch(b) : new Audited(w);
            if ((wrapped instanceof BatchWarehouse) != (w instanceof BatchWarehouse))   // 规则 4
                throw new IllegalStateException("包装丢了能力: " + w.id());
            if (byId.put(w.id(), wrapped) != null)
                throw new IllegalStateException("仓库重名: " + w.id());
        }
    }
    Warehouse of(String id) {
        Warehouse w = byId.get(id);
        if (w == null) throw new IllegalArgumentException("没有这个仓库: " + id);
        return w;
    }
}

final class Dispatcher {
    // 规则 2：只在这里探测
    void dispatch(Warehouse w, String orderId, List<Line> lines) {
        if (lines.isEmpty()) return;
        try {
            if (w instanceof BatchWarehouse b && lines.size() <= b.maxBatch()) {   // 规则 3
                b.shipAll(orderId, lines);
                return;
            }
            // 规则 5：退回要能数出来
            System.getLogger("ship").log(System.Logger.Level.INFO, "逐行下发 " + w.id() + " " + orderId);
            for (Line line : lines) w.ship(orderId, line);
        } catch (RuntimeException e) {
            throw new ShipUnknown(orderId, e);            // 规则 6：不换路重做
        }
    }
}

record Item(String sku, int qty) {}

final class ShippingService {                             // 调用方：订单付款之后、事务外调用
    private final Warehouses warehouses;
    private final Dispatcher dispatcher = new Dispatcher();
    ShippingService(Warehouses warehouses) { this.warehouses = warehouses; }

    void ship(String orderId, String warehouseId, List<Item> items) {
        Objects.requireNonNull(orderId, "orderId");
        List<Line> lines = new ArrayList<>();
        for (int i = 0; i < items.size(); i++) {
            Item it = items.get(i);
            if (it.qty() <= 0) throw new IllegalArgumentException("数量必须为正: " + it.sku());
            lines.add(new Line(orderId + "#" + i, it.sku(), it.qty()));    // 规则 8
        }
        dispatcher.dispatch(warehouses.of(warehouseId), orderId, List.copyOf(lines));
    }
}
```

### 边界情况

- 空输入或 null：没有明细直接返回；订单号、明细列表为 `null` 抛异常。
- 重复或重入：幂等号是订单号加行序号。重做时明细顺序要和上次一样；会变的话换成订单行主键。仓库侧按号去重，骨架没有写。
- 并发：仓库表建好后只读。同一订单并发发货，业务里要先改订单状态挡住。
- 失败或超时后结果不明：统一抛 `ShipUnknown`，不换路。逐行下发中途失败时前几行已发出，查清后用同样的号补发。
- 上限：超过批量上限整单改逐行，不拆批。要拆批就自己加，拆批以后会有部分成功。
- 长时间运行：逐行下发很多行时耗时长，超时设在各仓库客户端里。

### 和规格卡不一样的地方

- 只有一方声明能力，没有两端求交，也没有「对方要求、我不支持就拒绝」。业务代码听本页：单方能力这样写就够。
- 能力用类型表达；规格卡要求能力是枚举常量组成的数据。一两个能力时听本页（声明了就必须实现，编译器能拦）。能力多了，或要和合同、商户开关求交时，听规格卡。
- 规格卡要求回退只有一个出口，实现者不得自己写降级。和本页一致：仓库实现里不要在 `shipAll` 里偷偷逐行发。
