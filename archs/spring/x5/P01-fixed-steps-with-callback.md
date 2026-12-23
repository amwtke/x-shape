# 步骤写死，可变处传回调（DefaultRestClient）

[← 返回](README.md) · [规格卡](../../../shapes/examples/P01-myluncher.md) · 实例 [`Z24-01`](cases/Z24-01.md)，部分（步骤写死，只在固定位置留回调） · [直接看「照着写」](#照着写)

## 什么时候照它写

**先选写法。** 默认[直接写一个方法顺序调用](P01-plain-sequence.md)，什么框架都别搭。步骤多、流程重要，都不是搭的理由。只有下表某一行的情况整条对得上，才按那一行搭；一行都对不上就别搭。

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

### 规则

1. 取资源和还资源写在主方法的同一个 `try-with-resources` 里，回调拿不到连接。检查：回调参数里没有可关闭的对象。
2. 必填回调在入口判空，装配时的依赖在构造时判空，都早于任何副作用。检查：传 null 时一个字节都没发出去。
3. 错误应答在主干里判断，成功回调只看到成功应答。检查：让渠道返回 500，回调不被调用。
4. 自定义错误处理器认领了却没抛异常，主干仍要抛。检查：传一个空处理器，调用照样失败。
5. 异常包装一次并保留原因；发出之后的 IO 错误单独报「结果不明」。检查：调用方能区分「没发」和「不知道成没成」。
6. 回调返回的东西不能还依赖连接（流、游标）。检查：返回值在连接关闭后仍可读。
7. 不要在数据库事务里调用。检查：调用方方法上没有事务（不在骨架里）。

### 骨架

示意，已编译，未运行（Java 21）。

<!-- skel -->
```java
import java.io.*;
import java.nio.charset.StandardCharsets;
import java.util.*;
import java.util.function.*;

record Reply(int status, byte[] body) { }
interface Channel extends AutoCloseable {
    Reply send(Map<String, String> headers, byte[] body) throws IOException;
    @Override void close();
}
interface ChannelFactory { Channel open() throws IOException; }
/** 装配期注入、每次请求都跑的部分（签名、追踪号）。 */
interface Initializer { void apply(Map<String, String> headers, byte[] body); }

class GatewayException extends RuntimeException {
    GatewayException(String message, Throwable cause) { super(message, cause); }
}
final class NotSentException extends GatewayException {
    NotSentException(Throwable cause) { super("请求没有发出", cause); }
}
final class OutcomeUnknownException extends GatewayException {
    OutcomeUnknownException(Throwable cause) { super("已发出，结果不明，需查询核对", cause); }
}
final class RejectedException extends GatewayException {
    final int status;
    RejectedException(int status) {
        super("渠道返回 " + status, null);
        this.status = status;
    }
}

final class PaymentGateway {
    private final ChannelFactory channels;
    private final List<Initializer> initializers;

    PaymentGateway(ChannelFactory channels, List<Initializer> initializers) {
        // 规则 2：装配时判空
        this.channels = Objects.requireNonNull(channels);
        this.initializers = List.copyOf(initializers);
    }

    <T> T call(Supplier<byte[]> writeBody, Function<byte[], T> onSuccess, Consumer<Reply> onError) {
        // 规则 2：回调在任何副作用之前判空
        Objects.requireNonNull(writeBody);
        Objects.requireNonNull(onSuccess);
        Objects.requireNonNull(onError);
        byte[] body = writeBody.get();
        Map<String, String> headers = new LinkedHashMap<>();
        initializers.forEach(i -> i.apply(headers, body));
        Reply reply = exchange(headers, body);
        // 规则 3：错误应答在主干里拦下
        if (reply.status() < 200 || reply.status() >= 300) {
            onError.accept(reply);
            // 规则 4：处理器没抛也不往下走
            throw new RejectedException(reply.status());
        }
        // 规则 6：回调只拿到字节，拿不到连接
        try {
            return onSuccess.apply(reply.body());
        }
        catch (RuntimeException e) {
            // 规则 5：请求已经被对方受理，解析失败不等于没做成
            throw new OutcomeUnknownException(e);
        }
    }

    private Reply exchange(Map<String, String> headers, byte[] body) {
        Channel opened;
        try {
            opened = channels.open();
        }
        catch (IOException | RuntimeException e) {
            // 规则 5：还没发出
            throw new NotSentException(e);
        }
        Reply reply = null;
        // 规则 1：开和关在同一处
        try (Channel channel = opened) {
            reply = channel.send(headers, body);
        }
        catch (IOException | RuntimeException e) {
            // 规则 5：可能已经到了对方。已拿到应答、只是关连接出错时不算失败
            if (reply == null) throw new OutcomeUnknownException(e);
            System.getLogger("gateway").log(System.Logger.Level.WARNING, "关连接失败", e);
        }
        return reply;
    }
}

enum PayState { PAID, FAILED, UNKNOWN }
interface PaymentRecords { void mark(String orderNo, PayState state); }

final class PaymentService {
    private final PaymentGateway gateway;
    private final PaymentRecords records;
    PaymentService(PaymentGateway gateway, PaymentRecords records) {
        this.gateway = gateway;
        this.records = records;
    }

    PayState pay(String orderNo, long cents) {
        // 发之前先记一笔：进程中途没了也查得到
        records.mark(orderNo, PayState.UNKNOWN);
        PayState state;
        try {
            state = gateway.call(
                    () -> ("order=" + orderNo + "&cents=" + cents).getBytes(StandardCharsets.UTF_8),
                    reply -> PayState.PAID,
                    error -> { });
        }
        catch (NotSentException e) {
            state = PayState.FAILED;
        }
        catch (RejectedException e) {
            // 5xx 时对方可能已经扣了款
            state = e.status >= 500 ? PayState.UNKNOWN : PayState.FAILED;
        }
        catch (OutcomeUnknownException e) {
            state = PayState.UNKNOWN;
        }
        records.mark(orderNo, state);
        return state;
    }
}
```

### 边界情况

- 空输入或 null：回调和依赖判空；订单号和金额的业务校验骨架没有处理，放在 `pay` 开头。
- 重复或重入：骨架没有处理，业务里要用订单号做渠道侧幂等号。
- 并发：`PaymentGateway` 没有可变状态；同一订单并发支付要在调用前占位。
- 失败或超时后结果不明：记 `UNKNOWN`，不记失败、不直接重发。查询核对的任务业务自己写。骨架把渠道的 5xx 也记成 `UNKNOWN`；渠道明确约定某个码表示没受理时才改记失败。`pay` 开头记的那笔如果停在 `UNKNOWN`（进程中途退出），同样由核对任务处理。
- 数量或时间上限：骨架没有超时和应答大小上限，`ChannelFactory` 的实现里设。
- 长时间运行：不涉及：一次调用一条连接，用完即关。

### 和规格卡不一样的地方

- 步骤不是带顺序号的清单，可变部分是对象参数。主干固定、只有处理逻辑按调用变时照本页。
- 步骤间用局部变量传话，没有共享上下文。照本页。
- 规格卡在异常时记入上下文后中止。这里照本页：按「没发出、被拒、结果不明」分三种异常抛给调用方。业务代码照本页。
