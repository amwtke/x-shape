# 把经过的下游响应抄下来，下次直接回（ResponseCacheGatewayFilter）

[← 返回](README.md) · [规格卡](../../../shapes/S38-fill-on-miss.md) · 实例 [`Z14-10`](cases/Z14-10.md)、[`Z16-10`](cases/Z16-10.md)，部分 · [直接看「照着写」](#照着写)

## 什么时候照它写

你在调用方和下游之间转发请求（网关、聚合层、代理接口），想让相同的只读请求不再打下游。缓存里的值不是另外调函数取的，是放请求过去、把经过的响应边写边抄下来的。

业务例子：订单中台转发“可选支付方式列表”，各端高频读，几十秒的旧值可以接受。

别用的时候：改完要立刻看到，照 [读时加载、改时作废](../../spring/x17/S38-load-and-evict.md)。下游扛不住并发未命中，照 [只让一个去取](../../spring/x17/S38-cache-get-loader.md)。扣款、库存这类以当前值为准的接口，不缓存。

## 框架固定的流程

下面说的是 WebFlux 版（`ResponseCacheGatewayFilter`）。能缓存的请求才进缓存分支。命中直接回放；没命中就把响应对象包一层，照常走下游。带 `Cache-Control: no-cache` 的请求不读缓存，按没命中走下游，默认配置下也不更新缓存：

<!-- src: spring-cloud-gateway/spring-cloud-gateway-server-webflux/src/main/java/org/springframework/cloud/gateway/filter/factory/cache/ResponseCacheGatewayFilter.java:67-78 -->
```java
	private Mono<Void> filterWithCache(ServerWebExchange exchange, GatewayFilterChain chain) {
		final String metadataKey = responseCacheManager.resolveMetadataKey(exchange);
		Optional<CachedResponse> cached = getCachedResponse(exchange, metadataKey);

		if (cached.isPresent()) {
			return responseCacheManager.processFromCache(exchange, metadataKey, cached.get());
		}
		else {
			return chain
				.filter(exchange.mutate().response(new CachingResponseDecorator(metadataKey, exchange)).build());
		}
	}
```

下游开始写响应时，看状态码和响应头决定要不要抄。边往外写边收集字节，只有流正常结束才存：

<!-- src: spring-cloud-gateway/spring-cloud-gateway-server-webflux/src/main/java/org/springframework/cloud/gateway/filter/factory/cache/ResponseCacheManager.java:136-144 -->
```java
		return body.map(dataBuffer -> {
			ByteBuffer byteBuffer = dataBuffer.toByteBuffer().asReadOnlyBuffer();
			cachedResponseBuilder.appendToBody(byteBuffer);
			return dataBuffer;
		}).doOnComplete(() -> {
			CachedResponse responseToCache = cachedResponseBuilder.timestamp(toProcess.timestamp()).build();
			saveMetadataInCache(metadataKey, metadata);
			saveInCache(key, responseToCache);
		});
```

中途出错或取消，什么都不存。能不能存、能不能查，条件是固定的：

<!-- src: spring-cloud-gateway/spring-cloud-gateway-server-webflux/src/main/java/org/springframework/cloud/gateway/filter/factory/cache/ResponseCacheManager.java:189-204 -->
```java
	boolean isResponseCacheable(ServerHttpResponse response) {
		return isStatusCodeToCache(response) && isCacheControlAllowed(response) && !isVaryWildcard(response)
				&& !isSettingCookies(response);
	}

	boolean isNoCacheRequestWithoutUpdate(ServerHttpRequest request) {
		return LocalResponseCacheUtils.isNoCacheRequest(request) && ignoreNoCacheUpdate;
	}

	private boolean isStatusCodeToCache(ServerHttpResponse response) {
		return statusesToCache.contains(response.getStatusCode());
	}

	boolean isRequestCacheable(ServerHttpRequest request) {
		return HttpMethod.GET.equals(request.getMethod()) && !hasRequestBody(request) && isCacheControlAllowed(request);
	}
```

键的默认组成是路由编号、URI、`Authorization` 头和 Cookie；响应声明的 `Vary` 头再叠上去：

<!-- src: spring-cloud-gateway/spring-cloud-gateway-server-webflux/src/main/java/org/springframework/cloud/gateway/filter/factory/cache/keygenerator/CacheKeyGenerator.java:46-49 -->
```java
	/* for testing */ static final List<KeyValueGenerator> DEFAULT_KEY_VALUE_GENERATORS = List.of(
			new RouteIdKeyValueGenerator(), new UriKeyValueGenerator(),
			new HeaderKeyValueGenerator(HttpHeaders.AUTHORIZATION, KEY_SEPARATOR),
			new CookiesKeyValueGenerator(KEY_SEPARATOR));
```

- 默认键只含上面几样。下游按别的请求头（租户号、自定义令牌）返回不同内容时，要靠响应写 `Vary` 声明。
- 没有占位。同一个键同时没命中，各自打下游。
- 没有主动作废。只靠期限和容量淘汰。

## 实现者写什么

要先打开 `spring.cloud.gateway.server.webflux.filter.local-response-cache.enabled`。期限不给是 5 分钟，容量不给就不限。打开以后全局过滤器默认也生效，所有路由的可缓存 GET 都缓存；只想给点名的路由缓存，把 `spring.cloud.gateway.server.webflux.global-filter.local-response-cache.enabled` 设为 `false`，再在路由上挂 `LocalResponseCache`。读写缓存抛异常只记日志，请求照走：

<!-- src: spring-cloud-gateway/spring-cloud-gateway-server-webflux/src/main/java/org/springframework/cloud/gateway/filter/factory/cache/ResponseCacheManager.java:277-284 -->
```java
	private void saveInCache(String cacheKey, CachedResponse cachedResponse) {
		try {
			cache.put(cacheKey, cachedResponse);
		}
		catch (RuntimeException anyException) {
			LOGGER.error("Error writing into cache. Data will not be cached", anyException);
		}
	}
```

## 写错了谁来拦

没有人拦你给哪条路由开缓存。只有状态码 200、206、301 的响应会存；其中带 `Set-Cookie`、`private`、`no-store`、`Vary: *` 的不存，剩下的都算可缓存。身份差异不在键里时不会有任何提示。

## 照着写

### 规则

1. 键里有路由、完整 URI、调用方身份（租户和用户，取鉴权后的结果，不取客户端自报的值），以及响应 `Vary` 列出的请求头；各部分分开比较，不拼成一个字符串。检查：两个租户请求同一地址，拿到各自的内容。
2. 只缓存 GET 且状态 200；响应带 `Set-Cookie`、`private`、`no-store`、`no-cache` 或 `Vary: *` 的不存；头名不分大小写。检查：下游回一个带 Cookie 的响应，第二次仍打下游。
3. 响应体完整写完才存。检查：下游写到一半抛错，缓存里没有。
4. 单个响应体和总条数都有上限；超了只丢副本，照常转发。检查：回一个超大响应，调用方拿到全量，缓存不增加。
5. 每条有期限。检查：过期后打下游。
6. 只给点名的路径开缓存，默认不缓存。检查：没登记的路径每次打下游。
7. 读写缓存出错不能让请求失败。检查：缓存实现抛异常，请求照常返回。

### 骨架

示意，已编译，未运行（Java 21）。

<!-- skel -->
```java
import java.io.ByteArrayOutputStream;
import java.util.*;

// tenant、user 由接入层鉴权后填，不取客户端自报的值
record Req(String method, String path, String query, String tenant, String user, Map<String, String> headers) {
    Req { headers = Headers.anyCase(headers); }
}
record Head(int status, Map<String, String> headers) {
    Head { headers = Headers.anyCase(headers); }
}
final class Headers {
    static Map<String, String> anyCase(Map<String, String> in) {           // 头名不分大小写；副本只读
        var out = new TreeMap<String, String>(String.CASE_INSENSITIVE_ORDER);
        in.forEach((k, v) -> out.merge(k, v, (a, b) -> a + "," + b));
        return Collections.unmodifiableMap(out);
    }
}
record Saved(Head head, byte[] body, long expiresAt) {}
interface Sink { void head(Head head); void chunk(byte[] bytes); }
interface Downstream { void call(Req req, Sink out); }          // 正常返回 = 写完；抛错 = 没写完

final class ResponseCache {
    private static final int MAX_BODY = 256 * 1024;
    private static final int MAX_ENTRIES = 1_000;
    private final Map<List<String>, Saved> saved = Collections.synchronizedMap(new LinkedHashMap<>(16, 0.75f, true) {
        @Override protected boolean removeEldestEntry(Map.Entry<List<String>, Saved> e) { return size() > MAX_ENTRIES; }   // 规则 4
    });
    private final Map<List<String>, List<String>> varyBy = Collections.synchronizedMap(new LinkedHashMap<>(16, 0.75f, true) {
        @Override protected boolean removeEldestEntry(Map.Entry<List<String>, List<String>> e) { return size() > MAX_ENTRIES; }
    });
    private final Map<String, Long> cachedPaths;                  // 路径 -> 期限毫秒
    private final Downstream downstream;

    ResponseCache(Map<String, Long> cachedPaths, Downstream downstream) {
        this.cachedPaths = Map.copyOf(cachedPaths);               // 规则 6：没点名就不缓存
        this.downstream = downstream;
    }

    private static List<String> primaryKey(Req r) {               // 规则 1：身份进键
        return Arrays.asList(r.path(), r.query(), r.tenant(), r.user());
    }
    private static List<String> fullKey(Req r, List<String> vary) {   // 规则 1：Vary 头进键
        List<String> parts = new ArrayList<>(primaryKey(r));
        for (String name : vary) { parts.add(name); parts.add(r.headers().get(name)); }   // 没带这个头是 null
        return parts;
    }
    private static boolean storable(Head h) {                     // 规则 2
        String control = h.headers().getOrDefault("cache-control", "").toLowerCase(Locale.ROOT);
        return h.status() == 200 && !h.headers().containsKey("set-cookie")
                && !control.contains("private") && !control.contains("no-store") && !control.contains("no-cache")
                && !h.headers().getOrDefault("vary", "").contains("*");
    }

    void forward(Req req, Sink client) {
        Long ttl = "GET".equals(req.method()) ? cachedPaths.get(req.path()) : null;   // 规则 2、规则 6
        if (ttl == null) { downstream.call(req, client); return; }
        List<String> primary = primaryKey(req);
        Saved hit = null;
        try {
            hit = saved.get(fullKey(req, varyBy.getOrDefault(primary, List.of())));
        } catch (RuntimeException ex) { log("读缓存失败", ex); }   // 规则 7
        if (hit != null && System.currentTimeMillis() < hit.expiresAt()) {            // 规则 5
            client.head(hit.head());
            client.chunk(hit.body().clone());
            return;
        }
        var copy = new Sink() {
            Head head;
            ByteArrayOutputStream body = new ByteArrayOutputStream();
            public void head(Head h) {
                head = h;
                if (!storable(h)) body = null;
                client.head(h);
            }
            public void chunk(byte[] bytes) {
                if (body != null && body.size() + bytes.length > MAX_BODY) body = null;   // 规则 4：只丢副本
                if (body != null) body.writeBytes(bytes);
                client.chunk(bytes);
            }
        };
        downstream.call(req, copy);                               // 规则 3：抛错就走不到下面
        if (copy.head == null || copy.body == null) return;
        try {
            List<String> vary = Arrays.stream(copy.head.headers().getOrDefault("vary", "").split(","))
                    .map(s -> s.trim().toLowerCase(Locale.ROOT)).filter(s -> !s.isEmpty()).toList();
            varyBy.put(primary, vary);
            saved.put(fullKey(req, vary), new Saved(copy.head, copy.body.toByteArray(), System.currentTimeMillis() + ttl));
        } catch (RuntimeException ex) { log("写缓存失败", ex); }   // 规则 7
    }

    private static void log(String what, Exception ex) {
        System.getLogger("cache").log(System.Logger.Level.ERROR, what, ex);
    }
}

/** 装配和调用方。一个缓存实例只对一个下游，路由因此不另进键。 */
final class OrderEdge {
    private final ResponseCache cache;
    OrderEdge(Downstream payService) {
        cache = new ResponseCache(Map.of("/pay-methods", 30_000L), payService);
    }
    void handle(Req request, Sink response) { cache.forward(request, response); }
}
```

### 边界情况

- 空输入或 null：身份为 null 也进键，和别的身份分开。请求头和响应头的名字不分大小写。
- 重复或重入：同键重复请求命中后直接回放。
- 并发：未命中的并发请求各打一次下游，后写的覆盖先写的。要合并请另用单飞。
- 失败或超时：下游抛错时不存，错误原样上抛。超时由 `Downstream` 自己带。
- 数量或时间上限：单条 256KB，最多 1000 条，期限按路径配。总字节数上限约等于两者相乘，内存紧时改成按字节淘汰。
- 长时间运行：过期项留在表里，靠容量淘汰。

### 和规格卡不一样的地方

- 规格卡要求框架调填充函数、同键只填一次。这里填充是顺路抄写，没有单飞。下游扛得住重复请求时听本页；扛不住听规格卡。
- 规格卡现在要求给填充时限（R9）。这里没有占位和等待者，填充就是这次请求的下游调用，靠 `Downstream` 自带的超时。听本页。
- 规格卡有“查不到也记一条”。这里只存 200，错误和 404 不记。要防穿透听规格卡，另给短期限。
- 键里的身份：框架默认只认 `Authorization` 和 Cookie。听本页，身份明确放进键。
