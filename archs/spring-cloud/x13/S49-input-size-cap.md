# 外面传进来的东西边读边数，超了整次拒绝（CollectionLimitModule）

[← 返回](README.md) · [规格卡](../../../shapes/S49-hard-cap.md) · 实例 [`R19+3`](cases/R19+3.md)、[`R19+1`](cases/R19+1.md)、[`R19+2`](cases/R19+2.md)，均部分 · [直接看「照着写」](#照着写)

属于 S49 硬上限：上限只属于这一个请求或这一次解析，不跨请求记账，也没有归还。三条实例都判「部分」，各自和规格卡差在哪见实例卡。

## 什么时候照它写

请求体、数组、请求头的大小由对方决定，一个超大输入就能占满内存。
业务例子：批量代付接口一次最多 1000 笔；超了整批退回，不能只付前 1000 笔。
什么时候别用：限很多请求加起来的量，用[按键限速](S47-rate-limit-by-key.md)或[限同时在场个数](../../spring/x13/S48-concurrency-throttle.md)。限规则求值的步数看[单次操作死上限](../../spring/x13/S49-hard-cap.md)。文件必须收下的看[内存放不下就转磁盘](../../spring/x13/NEW-spill-to-disk.md)。

## 框架固定的流程

建函数用的 JSON 映射器时读上限（缺省 1000），装上一个模块。

<!-- src: spring-cloud-function/spring-cloud-function-context/src/main/java/org/springframework/cloud/function/context/config/ContextFunctionCatalogAutoConfiguration.java:317-319 -->
```java
int maxCollectionSize = context.getEnvironment().getProperty(MAX_COLLECTION_SIZE_PROPERTY, Integer.class,
		DEFAULT_MAX_COLLECTION_SIZE);
builder.addModule(new CollectionLimitModule(maxCollectionSize));
```

模块给每个集合反序列化器套一层。轮到数组开头时换成计数解析器；上限不大于 0 就不限。

<!-- src: spring-cloud-function/spring-cloud-function-context/src/main/java/org/springframework/cloud/function/context/config/ContextFunctionCatalogAutoConfiguration.java:363-366 -->
```java
private JsonParser limited(JsonParser p) {
	return this.maxItems > 0 && p.currentToken() == JsonToken.START_ARRAY
			? new ItemCountingParser(p, this.maxItems) : p;
}
```

每读一个记号就数一下。第一层元素超过上限立刻抛异常，这次反序列化里剩下的元素不再解析。注意函数的输入通常早已整份读进内存，这层上限挡的是建出超大集合，不是挡读入。

<!-- src: spring-cloud-function/spring-cloud-function-context/src/main/java/org/springframework/cloud/function/context/config/ContextFunctionCatalogAutoConfiguration.java:426-443 -->
```java
private JsonToken track(JsonToken token) {
	if (token == null || token == JsonToken.PROPERTY_NAME) {
		return token;
	}
	if (token.isStructEnd()) {
		this.depth--;
		return token;
	}
	if (this.depth == 1 && ++this.count > this.maxItems) {
		throw DatabindException.from(delegate(),
				"Collection size exceeds the limit of " + this.maxItems + " elements (configurable with '"
						+ MAX_COLLECTION_SIZE_PROPERTY + "')");
	}
	if (token.isStructStart()) {
		this.depth++;
	}
	return token;
}
```

网关对请求头另有一个单次上限：按头名逐个量（名字加它的全部值），不是所有头加总。

<!-- src: spring-cloud-gateway/spring-cloud-gateway-server-webflux/src/main/java/org/springframework/cloud/gateway/filter/factory/RequestHeaderSizeGatewayFilterFactory.java:73-83 -->
```java
for (Map.Entry<String, List<String>> headerEntry : headers.headerSet()) {
	long headerSizeInBytes = 0L;
	headerSizeInBytes += headerEntry.getKey().getBytes().length;
	List<String> values = headerEntry.getValue();
	for (String value : values) {
		headerSizeInBytes += value.getBytes().length;
	}
	if (headerSizeInBytes > config.getMaxSize().toBytes()) {
		longHeaders.put(headerEntry.getKey(), headerSizeInBytes);
	}
}
```

网关的请求体大小过滤器按请求声明的 `Content-Length` 判断，它的类注释写明没带这个头时不起作用。要按实际字节数限，照规则 1、2 自己数。

## 实现者写什么

只填数值：函数侧是 `spring.cloud.function.json.max-collection-size`，网关侧是过滤器的 `maxSize`。没有要写的代码。

## 写错了谁来拦

超限时函数侧的这次反序列化抛异常，消息里带配置项名；请求头超限回 431。其余要当心：

- 调用方最终看到什么，还要看函数目录的转换环节怎么处理这个异常。别只靠它拒绝业务请求，进函数后按业务上限再查一次条数。

- 这个集合上限只装在函数默认建的 Jackson 映射器上（你提供的 `ObjectMapper` bean 会复制一份再装），按它的文档只管反序列化成集合的数组。自己定义 `JsonMapper` bean 或走 Gson，要自己限。
- 每个集合各算各的，嵌套里的元素不计入外层。外层 1000、内层各 1000，总数可以很大。
- 配成 0 或负数等于关掉。

## 照着写

### 规则

1. 边读边数，一超就抛，不先整个读进内存再量长度。检查：喂一个永远不结束的输入，能在上限处停下。
2. 对方声明的长度只用来提前拒绝，实际读到的字节照样数。检查：不声明或少声明长度，超大内容仍被拒。
3. 字节数和元素个数两个上限都设。嵌套结构另设总个数和层数（骨架只有一层嵌套）。检查：很多个小清单加起来超总数时被拒。
4. 计数器每次请求新建。检查：连续两批各 1000 笔都能过。
5. 超限抛专门的异常，整次作废，回应里说清超了哪一项；不截断后继续。检查：超一笔时一笔都没付。
6. 上限从配置来，启动时要求大于 0，没有「0 表示不限」。检查：配 0 时启动失败。
7. 全部解析通过之后才开始有副作用的处理。检查：最后一行超限时，库里没有新记录。

### 骨架

示意，已编译，未运行（Java 21）。格式用「每行一笔，字段逗号分隔」代替 JSON：第一个字段是单号，后面是这笔的发票号。

<!-- skel -->
```java
import java.io.*;
import java.nio.charset.StandardCharsets;
import java.util.*;

class TooLarge extends RuntimeException {
    TooLarge(String what, long max) { super(what + " 超过上限 " + max); }
}

record Caps(long maxBytes, int maxOrders, int maxInvoicesPerOrder, int maxInvoicesTotal) {
    Caps {   // 规则 6：启动时查
        if (maxBytes <= 0 || maxOrders <= 0 || maxInvoicesPerOrder <= 0 || maxInvoicesTotal <= 0) {
            throw new IllegalStateException("上限必须大于 0");
        }
    }
}

/** 按实际读到的字节数数，不信声明的长度。 */
final class CountingStream extends FilterInputStream {
    private final long max;
    private long count;
    CountingStream(InputStream in, long max) { super(in); this.max = max; }

    private void add(long n) {
        if (n > 0 && (count += n) > max) throw new TooLarge("请求字节数", max);   // 规则 1、2
    }
    @Override public int read() throws IOException {
        int b = super.read();
        if (b >= 0) add(1);
        return b;
    }
    @Override public int read(byte[] b, int off, int len) throws IOException {
        int n = super.read(b, off, len);
        add(n);
        return n;
    }
    @Override public long skip(long n) throws IOException {
        long skipped = super.skip(n);
        add(skipped);
        return skipped;
    }
}

record Payout(String orderId, List<String> invoices) {}

/** 唯一的解析入口，所有批量接口都走它。 */
final class BatchReader {
    private final Caps caps;
    BatchReader(Caps caps) { this.caps = caps; }

    List<Payout> read(long declaredLength, InputStream body) throws IOException {
        if (declaredLength > caps.maxBytes()) throw new TooLarge("请求字节数", caps.maxBytes());   // 规则 2：提前拒
        List<Payout> out = new ArrayList<>();        // 规则 4：计数都是这次调用的局部量
        int invoiceTotal = 0;
        Reader reader = new BufferedReader(new InputStreamReader(
                new CountingStream(body, caps.maxBytes()), StandardCharsets.UTF_8));
        StringBuilder line = new StringBuilder();
        for (int ch = reader.read(); ; ch = reader.read()) {   // 一行的长度受字节上限约束
            if (ch >= 0 && ch != '\n') { line.append((char) ch); continue; }
            if (!line.isEmpty()) {
                // 规则 1、5：在解析下一行之前就拒
                if (out.size() == caps.maxOrders()) throw new TooLarge("笔数", caps.maxOrders());
                String[] f = line.toString().strip().split(",", caps.maxInvoicesPerOrder() + 2);
                if (f.length - 1 > caps.maxInvoicesPerOrder()) throw new TooLarge("单笔发票数", caps.maxInvoicesPerOrder());
                invoiceTotal += f.length - 1;
                if (invoiceTotal > caps.maxInvoicesTotal()) throw new TooLarge("发票总数", caps.maxInvoicesTotal());   // 规则 3
                out.add(new Payout(f[0], List.of(f).subList(1, f.length)));
                line.setLength(0);
            }
            if (ch < 0) return out;
        }
    }
}

interface PayoutService { void payAll(List<Payout> batch); }

/** 调用方。TooLarge 由上层转成「请求过大」，带上 getMessage()。 */
final class BatchPayoutEndpoint {
    private final BatchReader reader;
    private final PayoutService service;
    BatchPayoutEndpoint(BatchReader reader, PayoutService service) { this.reader = reader; this.service = service; }

    void submit(long declaredLength, InputStream body) throws IOException {
        List<Payout> batch = reader.read(declaredLength, body);   // 规则 7：读完且全部合格
        service.payAll(batch);                                    // 规则 5：超限到不了这里
    }
}

/** 装配。 */
final class App {
    static BatchPayoutEndpoint endpoint(Properties config, PayoutService service) {
        Caps caps = new Caps(   // 规则 6：从配置来，缺一项 parse 就抛，启动失败
                Long.parseLong(config.getProperty("payout.max-bytes")),
                Integer.parseInt(config.getProperty("payout.max-orders")),
                Integer.parseInt(config.getProperty("payout.max-invoices-per-order")),
                Integer.parseInt(config.getProperty("payout.max-invoices-total")));
        return new BatchPayoutEndpoint(new BatchReader(caps), service);
    }
}
```

### 边界情况

- 空输入：得到空清单，是否拒绝由业务定；`body` 为 null 会抛。没有声明长度时传 -1。
- 别的入口（消息消费、内部调用）：上限只在 `BatchReader` 里，拿现成清单直接调 `payAll` 的路径没有这层检查，要让它们也走 `BatchReader`，或在 `payAll` 里再查一次。
- 重复提交：这里不管，付款要另做幂等。
- 并发：`BatchReader` 只读配置，计数都是局部的。
- 失败：超限和读流出错都在付款之前抛出。编码错误的字节会被替换成占位字符，要严格校验的自己配解码器。
- 数量和时间上限：限了字节、笔数、单笔和总发票数。不限时间，慢速发送要靠服务器的读超时。
- 长时间运行：不涉及：单次读取。

### 和规格卡不一样的地方

- 规格卡 R8、硬规则 8 要求超限有计数可查。本页规则和骨架都没记。听规格卡：把 `TooLarge` 转成回应的地方按超限项计数。
- 规格卡硬规则 9 说任务重试遇到超限不重试，本页没提。听规格卡：从队列消费的入口收到 `TooLarge` 就不再重投。
- 规格卡第 2 节的上限有缺省值；本页漏配就启动失败。照本页：付款的上限要有人明确定过。
- 框架的集合上限每个集合各算，配 0 或负数表示不限。规格卡 R9、R12 要启动时校验大于 0、嵌套另设总数。听规格卡（即本页规则 3、6）。
- 规格卡 R14、硬规则 1 要求可配的上限另有写在代码里的天花板。本页只查大于 0，配成整型最大值也能启动。听规格卡：`Caps` 里写死天花板，超过就启动失败。
- 规格卡 R13、硬规则 10 要求对外承诺的那一项够得着：字节上限装得下承诺的笔数，单笔发票数不超过发票总数。本页四个数各查各的。听规格卡：定下单笔最大字节，启动时按式子算。
