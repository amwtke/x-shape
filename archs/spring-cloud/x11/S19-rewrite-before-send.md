# 响应体先不写，改完一次写出（网关 writeTo）

[← 返回](README.md) · [规格卡](../../../shapes/S19-settle-at-boundary.md) · 实例 [`Z17-09`](cases/Z17-09.md)，贴合 · [直接看「照着写」](#照着写)

## 什么时候照它写

转发或代理类接口：下游的结果要经过几道处理（脱敏、补字段、改状态码），处理都做完才能写给客户端。
业务例子：订单查询接口转发给订单服务，返回前把手机号打码、补上本地的物流状态。
别用：只是盖几个响应头、记流水号，看 [发响应头之前统一补做](../../spring/x11/S19-before-commit-actions.md)；体很大且不用改，直接边读边写。

## 框架固定的流程

拿到下游响应后只把响应体的流记进请求属性，不读；返回的响应对象带一个写函数，写函数到时候从属性里取**当前的**流拷给客户端，写函数执行时，不论拷贝成败，结束都会关掉下游响应。

<!-- src: spring-cloud-gateway/spring-cloud-gateway-server-webmvc/src/main/java/org/springframework/cloud/gateway/server/mvc/handler/RestClientProxyExchange.java:68-93 -->
```java
InputStream body = clientResponse.getBody();
// put the body input stream in a request attribute so filters can read it.
MvcUtils.putAttribute(request.getServerRequest(), MvcUtils.CLIENT_RESPONSE_INPUT_STREAM_ATTR, body);
MvcUtils.putAttribute(request.getServerRequest(), MvcUtils.CLIENT_RESPONSE_ATTR, clientResponse);
ServerResponse serverResponse = GatewayServerResponse.status(clientResponse.getStatusCode())
	.build((req, httpServletResponse) -> {
		// get input stream from request attribute in case it was
		// modified.
		InputStream inputStream = MvcUtils.getAttribute(request.getServerRequest(),
				MvcUtils.CLIENT_RESPONSE_INPUT_STREAM_ATTR);
		Objects.requireNonNull(inputStream, "input stream cannot be null");
		IOException copyException = null;
		try {
			// copy body from request to clientHttpRequest
			RestClientProxyExchange.this.copyResponseBody(clientResponse, inputStream,
					httpServletResponse.getOutputStream());
		}
		catch (IOException ex) {
			copyException = ex;
			throw ex;
		}
		finally {
			RestClientProxyExchange.this.closeResponse(clientResponse, inputStream, copyException);
		}
		return null;
	});
```

返回途中的过滤器读出原流、改写，再把新流放回属性，去掉长度头；给了新内容类型才改类型。

<!-- src: spring-cloud-gateway/spring-cloud-gateway-server-webmvc/src/main/java/org/springframework/cloud/gateway/server/mvc/filter/BodyFilterFunctions.java:176-184 -->
```java
ByteArrayHttpOutputMessage outputMessage = new ByteArrayHttpOutputMessage(response.headers());
byteConverter.write(output, null, outputMessage);
request.attributes()
	.put(MvcUtils.CLIENT_RESPONSE_INPUT_STREAM_ATTR,
			new ByteArrayInputStream(outputMessage.body.toByteArray()));
if (StringUtils.hasText(newContentType)) {
	response.headers().setContentType(MediaType.parseMediaType(newContentType));
}
response.headers().remove(HttpHeaders.CONTENT_LENGTH);
```

过滤器链全部返回后，Spring Web MVC 调 `writeTo`：先写状态和头，再写体（GET、HEAD 的条件请求命中时不写体）。写的过程抛异常交给错误处理。

<!-- src: spring-cloud-gateway/spring-cloud-gateway-server-webmvc/src/main/java/org/springframework/cloud/gateway/server/mvc/handler/AbstractGatewayServerResponse.java:82-103 -->
```java
@Override
public @Nullable ModelAndView writeTo(HttpServletRequest request, HttpServletResponse response, Context context)
		throws ServletException, IOException {

	try {
		writeStatusAndHeaders(response);

		long lastModified = headers().getLastModified();
		ServletWebRequest servletWebRequest = new ServletWebRequest(request, response);
		HttpMethod httpMethod = HttpMethod.valueOf(request.getMethod());
		if (SAFE_METHODS.contains(httpMethod)
				&& servletWebRequest.checkNotModified(headers().getETag(), lastModified)) {
			return null;
		}
		else {
			return writeToInternal(request, response, context);
		}
	}
	catch (Throwable throwable) {
		return handleError(throwable, request, response, context);
	}
}
```

框架的坑：

- 流只能读一次。读过而不放回新流，后面就没有东西可写。
- 改写后的整个体放在内存里，这段代码没有大小上限。

## 实现者写什么

写过滤器函数，从请求属性取流、换流；改状态用 `GatewayServerResponse.setStatusCode`。

## 写错了谁来拦

没有检查，只是约定：写出时属性里没有流，才抛空指针。

## 照着写

### 规则

1. 过滤器只改「待写出的响应」，只有出口往客户端写，且只写一次。检查：过滤器里拿不到客户端输出流。
2. 读了原流就必须放回新流，即使内容没变。检查：没有只读不放回的分支。
3. 要读整个体时有大小上限，超了让请求失败。检查：超限响应返回错误。
4. 改写做不了（类型不认识、解析失败）就让请求失败，原始体不发给客户端。检查：喂一个坏 JSON，客户端收不到原文。
5. 体改过就删掉原来的长度头。检查：改写后没有旧的 `Content-Length`。
6. 下游响应在每条出口都关：写完、写失败、过滤器抛错、不写正文。检查：`close` 在最外层的 try-with-resources。
7. 状态和头在写体之前定好；开始写体后出错只能中断连接，不再补一个错误响应。检查：错误响应只在提交前发。

### 骨架

示意，已编译，未运行（Java 21）。

<!-- skel -->
```java
import java.io.*;
import java.nio.charset.StandardCharsets;
import java.util.*;

interface Upstream extends AutoCloseable {
    int status();
    Map<String, String> headers();
    InputStream body();
    @Override void close();
}

interface OrderBackend { Upstream get(String orderId) throws IOException; }

interface Client {
    void head(int status, Map<String, String> headers) throws IOException;
    OutputStream body() throws IOException;
    boolean committed();
    void fail(int status) throws IOException;
    void abort();
}

/** 规则 1：过滤器只能改它，碰不到客户端。 */
final class Pending {
    int status;
    final Map<String, String> headers = new TreeMap<>(String.CASE_INSENSITIVE_ORDER);
    private InputStream body;

    Pending(Upstream up) { status = up.status(); headers.putAll(up.headers()); body = up.body(); }

    // 规则 2：读和放回是一个方法，分不开
    void rewrite(int limit, java.util.function.UnaryOperator<String> change) throws IOException {
        byte[] raw = body.readNBytes(limit + 1);
        // 规则 3：超过上限就失败
        if (raw.length > limit) throw new IOException("响应体超过 " + limit + " 字节");
        String out = change.apply(new String(raw, StandardCharsets.UTF_8));
        body = new ByteArrayInputStream(out.getBytes(StandardCharsets.UTF_8));
        headers.remove("Content-Length");          // 规则 5
        headers.remove("ETag");                    // 原文的校验值对不上改过的体
    }

    InputStream body() { return body; }
}

interface Filter { void apply(Pending p) throws IOException; }

final class MaskPhone implements Filter {
    @Override public void apply(Pending p) throws IOException {
        // 规则 4：不认识的类型直接失败，不放行原文
        String type = p.headers.getOrDefault("Content-Type", "");
        if (!type.startsWith("application/json")) throw new IOException("不认识的响应类型: " + type);
        p.rewrite(1 << 20, json -> {
            if (!json.startsWith("{") || !json.endsWith("}")) throw new IllegalStateException("响应不是完整的 JSON 对象");
            return json.replaceAll("(\"phone\"\\s*:\\s*\"\\d{3})\\d{4}(\\d{4}\")", "$1****$2");
        });
    }
}

final class OrderGateway {
    private final OrderBackend backend;
    private final List<Filter> filters;

    OrderGateway(OrderBackend backend, List<Filter> filters) {
        this.backend = backend; this.filters = List.copyOf(filters);
    }

    void query(String orderId, boolean headOnly, Client client) throws IOException {
        Objects.requireNonNull(orderId, "orderId");
        // 规则 6：任何出口都关下游响应
        try (Upstream up = backend.get(orderId)) {
            Pending pending = new Pending(up);
            for (Filter f : filters) f.apply(pending);
            client.head(pending.status, pending.headers);       // 规则 7：先状态和头
            if (headOnly) return;
            pending.body().transferTo(client.body());           // 规则 1：唯一的写出点
        } catch (IOException | RuntimeException e) {
            System.err.println("订单查询转发失败: " + e);
            // 规则 7：没提交才能换成错误响应
            if (client.committed()) client.abort();
            else client.fail(502);
        }
    }
}

final class Wiring {
    static OrderGateway orderGateway(OrderBackend backend) {
        return new OrderGateway(backend, List.of(new MaskPhone()));
    }
}
```

### 边界情况

- 空输入或 null：订单号为 null 抛异常；下游空体过不了 JSON 检查，返回 502。
- 重复与重入：每次请求一个 `Pending`，不共享。
- 并发：过滤器无状态，可以并发用。
- 失败或结果不明：下游超时由 `OrderBackend` 实现设置，骨架不管；本例是查询，可直接重试。
- 上限：改写上限 1 MiB；没有改写过滤器时边读边写。
- 长时间运行：客户端读得慢会一直占着下游连接，要在服务器上配写超时。
- 骨架里的 JSON 检查和打码只是示意，实际用解析库。

### 和规格卡不一样的地方

- 规格卡是「记下一批事，到边界依次兑现」。这里记下的只有一份可替换的响应体和一个写出动作，照本页。
- 规格卡要求没到边界的记录要有处置。业务代码听规格卡：这里靠 try-with-resources 保证过滤器抛错时下游响应也关掉。
