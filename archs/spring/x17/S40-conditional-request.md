# 客户端带版本号来问，没变就不重发（checkNotModified）

[← 返回](README.md) · [规格卡](../../../shapes/S40-validate-on-use.md) · 实例 [`Z25-07`](cases/Z25-07.md)、[`M16+1`](cases/M16+1.md)，部分 · [直接看「照着写」](#照着写)

## 什么时候照它写

副本在调用方手里（浏览器、App、另一个服务），调用方带着上次拿到的版本号来问。没变就只回「没变」（304），省掉查详情、序列化和传输。写操作带上同一个版本号，防止覆盖别人的修改（`If-Match`，对不上回 412）。

业务例子：App 反复拉商品详情；运营在后台改价，两个人同时打开了同一个商品。

别用的时候：要缓存的东西在自己服务里，改用 [读时加载、改时作废](S38-load-and-evict.md)。

「部分」是说：框架只做「比对版本号、写状态码和头」。它没有缓存项，没有重新获取的回调，判定之后停不停全靠调用方。

## 框架固定的流程

一个入口按固定次序看四个请求头：`If-Match`、`If-Unmodified-Since`、`If-None-Match`、`If-Modified-Since`。

<!-- src: spring-web/src/main/java/org/springframework/web/context/request/ServletWebRequest.java:189-212 -->
```java
	HttpServletResponse response = getResponse();
	if (response != null && HttpStatus.OK.value() != response.getStatus()) {
		return false;
	}

	// Evaluate conditions in order of precedence.
	// See https://datatracker.ietf.org/doc/html/rfc9110#section-13.2.2
	if (validateIfMatch(etag)) {
		updateResponseStateChanging(etag, lastModifiedTimestamp);
		return this.notModified;
	}
	// 2) If-Unmodified-Since
	if (validateIfUnmodifiedSince(lastModifiedTimestamp)) {
		updateResponseStateChanging(etag, lastModifiedTimestamp);
		return this.notModified;
	}
	// 3) If-None-Match
	if (!validateIfNoneMatch(etag)) {
		// 4) If-Modified-Since
		validateIfModifiedSince(lastModifiedTimestamp);
	}
	updateResponseIdempotent(etag, lastModifiedTimestamp);
	return this.notModified;
}
```

两处容易漏看：

- 响应状态已经不是 200 时直接返回 `false`，什么也不比。
- 返回 `true` 可能是 304（读），也可能是 412（写被拒）。两种都要立刻结束处理。

写请求的 `If-Match`：

<!-- src: spring-web/src/main/java/org/springframework/web/context/request/ServletWebRequest.java:214-224 -->
```java
private boolean validateIfMatch(@Nullable String etag) {
	if (SAFE_METHODS.contains(getRequest().getMethod())) {
		return false;
	}
	Enumeration<String> ifMatchHeaders = getRequest().getHeaders(HttpHeaders.IF_MATCH);
	if (!ifMatchHeaders.hasMoreElements()) {
		return false;
	}
	this.notModified = matchRequestedETags(ifMatchHeaders, etag, false);
	return true;
}
```

**请求没带 `If-Match` 时返回 `false`，往下走看别的条件头；一个条件头都没带的写请求照样放行。** 框架不强迫调用方带版本号。

怎么算「对得上」（返回 `false` 表示对上了，名字容易看反）：

<!-- src: spring-web/src/main/java/org/springframework/web/context/request/ServletWebRequest.java:235-253 -->
```java
private boolean matchRequestedETags(Enumeration<String> requestedETags, @Nullable String tag, boolean weakCompare) {
	if (StringUtils.hasLength(tag)) {
		ETag eTag = ETag.create(tag);
		boolean isNotSafeMethod = !SAFE_METHODS.contains(getRequest().getMethod());
		while (requestedETags.hasMoreElements()) {
			// Compare weak/strong ETags as per https://datatracker.ietf.org/doc/html/rfc9110#section-8.8.3
			for (ETag requestedETag : ETag.parse(requestedETags.nextElement())) {
				// only consider "lost updates" checks for unsafe HTTP methods
				if (requestedETag.isWildcard() && isNotSafeMethod) {
					return false;
				}
				if (requestedETag.compare(eTag, !weakCompare)) {
					return false;
				}
			}
		}
	}
	return true;
}
```

- `If-Match` 用强比较：任一边带 `W/`（弱版本号）就对不上，写请求回 412（客户端发 `*` 除外）。
- 服务端给的 `etag` 为空时，一律算对不上：带 `If-Match` 的写全被拒（发 `*` 也一样）；带 `If-None-Match` 的读全部重发，这时也不再看 `If-Modified-Since`。

版本号响应头只给读请求写：

<!-- src: spring-web/src/main/java/org/springframework/web/context/request/ServletWebRequest.java:298-307 -->
```java
private void addCachingResponseHeaders(@Nullable String eTag, long lastModifiedTimestamp) {
	if (getResponse() != null && SAFE_METHODS.contains(getRequest().getMethod())) {
		if (lastModifiedTimestamp > 0 && parseDateValue(getResponse().getHeader(HttpHeaders.LAST_MODIFIED)) == -1) {
			getResponse().setDateHeader(HttpHeaders.LAST_MODIFIED, lastModifiedTimestamp);
		}
		if (StringUtils.hasLength(eTag) && getResponse().getHeader(HttpHeaders.ETAG) == null) {
			getResponse().setHeader(HttpHeaders.ETAG, ETag.quoteETagIfNecessary(eTag));
		}
	}
}
```

所以**写成功以后框架不会帮你回新版本号**，要自己设。

## 实现者写什么

给出版本号和（或）修改时间，返回 `true` 就结束。框架自己的静态资源处理是这样用的：

<!-- src: spring-webmvc/src/main/java/org/springframework/web/servlet/resource/ResourceHttpRequestHandler.java:531-538 -->
```java
String etagValue = (getEtagGenerator() != null ? getEtagGenerator().apply(resource) : null);
long lastModified = (isUseLastModified() ? resource.lastModified() : -1);
if (new ServletWebRequest(request, response).checkNotModified(etagValue, lastModified)) {
	if (logger.isTraceEnabled()) {
		logger.trace("Resource not modified: " + resource);
	}
	return;
}
```

给不出版本号时，可以装 `ShallowEtagHeaderFilter`（实例 `M16+1`）。它等响应整个生成完，按正文算摘要当版本号，再走同一个判定：

<!-- src: spring-web/src/main/java/org/springframework/web/filter/ShallowEtagHeaderFilter.java:109-120 -->
```java
if (isEligibleForEtag(request, wrapper, wrapper.getStatus(), wrapper.getContentInputStream())) {
	String eTag = wrapper.getHeader(HttpHeaders.ETAG);
	if (!StringUtils.hasText(eTag)) {
		eTag = generateETagHeaderValue(wrapper.getContentInputStream(), this.writeWeakETag);
		rawResponse.setHeader(HttpHeaders.ETAG, eTag);
	}
	if (new ServletWebRequest(request, rawResponse).checkNotModified(eTag)) {
		return;
	}
}

wrapper.copyBodyToResponse();
```

它只省传输，不省查库和序列化，还要把整个响应缓冲在内存里。默认只处理还没提交、GET、2xx、没标 `no-store` 的响应，其中只有状态 200 的会回 304。流式下载要调 `disableContentCaching` 关掉。它帮不上写操作防覆盖。

## 写错了谁来拦

没有检查。返回 `true` 后继续写响应体、继续执行写操作，都没人拦。

更要紧的一处：**判定和写入是两步。** `checkNotModified` 只拿你传进去的版本号比一下，比完到写库之间别人可以先改掉。两个带同一版本号的请求能同时通过。防覆盖必须靠存储层的条件更新（`where id = ? and version = ?`）。

## 照着写

### 规则

1. 版本号来自数据本身的修订号，每次修改加一，删了重建也不回头。检查：任何一次改动后旧版本号都对不上。
2. 回给客户端的版本号不能比回的数据新：版本号和数据从同一次读取里拿。检查：读的过程中被改，客户端下次还能拿到新的。
3. 版本号里带上表示格式的标记。响应字段改版时换标记。检查：发版加字段后，老版本号对不上。
4. 版本对上就立刻返回 304，不查详情、不带正文。检查：命中时详情查询次数为零。
5. 写请求必须带版本号，没带回 428。检查：去掉 `If-Match` 的写被拒。
6. 比版本和写入是同一个原子操作。检查：两个同版本的并发写只成功一个。
7. 写成功后回新版本号。检查：客户端拿它能接着改一次。
8. 读响应声明 `private, no-cache`，让客户端每次都来问。检查：响应头里有这一项。

### 骨架

示意，已编译，未运行（Java 21）。

<!-- skel -->
```java
import java.util.*;
import java.util.concurrent.*;
import java.util.concurrent.atomic.*;

record Product(String id, String name, long priceCents, long revision) {}
record Reply(int status, Map<String, String> headers, Product body) {
    static Reply of(int status) { return new Reply(status, Map.of(), null); }
}

interface ProductStore {
    OptionalLong revision(String id);                 // 便宜：只查版本列
    Optional<Product> find(String id);                // 数据和版本一次读出
    // update ... set price=?, revision=序列新值 where id=? and revision=?
    // 返回的行要和这次写入出自同一条语句或同一事务（如 returning），别事后另查
    Optional<Product> updatePrice(String id, long expectedRevision, long priceCents);
}

final class MemoryProductStore implements ProductStore {
    private final Map<String, Product> rows = new ConcurrentHashMap<>();
    private final AtomicLong sequence = new AtomicLong();         // 规则 1：全局递增，删了重建也不回头
    void create(String id, String name, long priceCents) {
        rows.put(id, new Product(id, name, priceCents, sequence.incrementAndGet()));
    }
    public OptionalLong revision(String id) {
        Product p = rows.get(id);
        return p == null ? OptionalLong.empty() : OptionalLong.of(p.revision());
    }
    public Optional<Product> find(String id) { return Optional.ofNullable(rows.get(id)); }
    public Optional<Product> updatePrice(String id, long expected, long priceCents) {
        Product[] written = new Product[1];
        rows.computeIfPresent(id, (k, old) -> {                   // 规则 6：比和写一步完成
            if (old.revision() != expected) return old;
            written[0] = new Product(k, old.name(), priceCents, sequence.incrementAndGet());
            return written[0];
        });
        return Optional.ofNullable(written[0]);
    }
}

/** 调用方：GET 和 PUT 两个接口。 */
final class ProductEndpoint {
    private static final String FORMAT = "p1";                    // 规则 3：响应字段改版就改它
    private final ProductStore store;
    ProductEndpoint(ProductStore store) { this.store = Objects.requireNonNull(store); }

    private static String etag(long revision) { return "\"" + FORMAT + "-" + revision + "\""; }

    private static Map<String, String> headers(long revision) {
        return Map.of("ETag", etag(revision), "Cache-Control", "private, no-cache");   // 规则 8
    }

    Reply get(String id, String ifNoneMatch) {
        OptionalLong current = store.revision(id);
        if (current.isEmpty()) return Reply.of(404);
        if (matches(ifNoneMatch, etag(current.getAsLong()))) {    // 规则 4
            return new Reply(304, headers(current.getAsLong()), null);
        }
        // 规则 2：回的版本号取自读出的这一行，不用上面那次查到的
        return store.find(id)
                .map(p -> new Reply(200, headers(p.revision()), p))
                .orElseGet(() -> Reply.of(404));
    }

    Reply putPrice(String id, String ifMatch, long priceCents) {
        if (priceCents < 0) return Reply.of(400);
        if (ifMatch == null || ifMatch.isBlank()) return Reply.of(428);   // 规则 5
        OptionalLong expected = parseStrong(ifMatch);
        if (expected.isEmpty()) return Reply.of(412);
        Optional<Product> written = store.updatePrice(id, expected.getAsLong(), priceCents);
        if (written.isEmpty()) return Reply.of(store.revision(id).isPresent() ? 412 : 404);
        return new Reply(200, headers(written.get().revision()), written.get());   // 规则 7
    }

    /** 读用弱比较：忽略 W/，支持逗号分隔的多个值。 */
    private static boolean matches(String header, String current) {
        if (header == null) return false;
        for (String one : header.split(",")) {
            String tag = one.strip();
            if (tag.startsWith("W/")) tag = tag.substring(2);
            if (tag.equals(current)) return true;
        }
        return false;
    }

    /** 写只认一个强版本号；`*`、W/、列表都不接受。 */
    private static OptionalLong parseStrong(String header) {
        String tag = header.strip();
        String prefix = "\"" + FORMAT + "-";
        if (!tag.startsWith(prefix) || !tag.endsWith("\"") || tag.length() <= prefix.length() + 1) {
            return OptionalLong.empty();
        }
        try {
            return OptionalLong.of(Long.parseLong(tag.substring(prefix.length(), tag.length() - 1)));
        } catch (NumberFormatException ex) {
            return OptionalLong.empty();
        }
    }
}
```

### 边界情况

- 空输入或 null：没带 `If-None-Match` 就正常返回 200；没带 `If-Match` 回 428；格式不认识回 412。
- 重复或重入：同一个写请求重发，第二次版本已变，回 412。调用方要重新读，看是不是自己那次已经生效。
- 并发：同版本的两个写只有一个成功。读时被改，最多让客户端多拉一次。
- 失败或超时：写超时后结果不明，先 GET 看当前值，不要直接换版本号重写。查版本失败就向上抛，不回 304。
- 数量或时间上限：服务端不留缓存，不涉及内存上限。
- 进程重启：内存版的序号从头数，旧版本号可能又对得上，只能做示意。接数据库时新修订号从序列取；只写 `revision + 1` 挡不住删了重建。
- 长时间运行：版本号一直递增，`long` 够用。
- 网关压缩响应时可能把版本号改成 `W/` 开头（仓库外行为，未核实；nginx 开 gzip 要留意）。读不受影响，写会一直 412。上线前经网关实测一次 GET 再 PUT。
- 同一地址按用户、语言、字段返回不同内容时，骨架没有处理。业务里要把这些编进版本号，并设 `Vary`。
- 详情里拼了别的表（库存、评价数）时，骨架没有处理。那些表变了也要让修订号加一，否则客户端一直拿旧的。

### 和规格卡不一样的地方

- 规格卡要求用缓存只能走统一入口 `get`。这里副本在客户端，服务端管不到它怎么用，只能回答变没变。这里照本页：没有服务端缓存对象，也就没有 `get`。
- 框架允许写请求不带版本号，规格卡也没管这种情况。这里照本页：拒绝（428），否则防覆盖形同虚设。
- 骨架不接受 `If-Match: *`（回 412），框架和 HTTP 标准接受。`*` 的意思是「只要东西还在就写，不管哪个版本」。这里照本页，理由是它等于放弃防覆盖；对外承诺完整 HTTP 语义的接口要自己补上。
- 规格卡现在要求版本来源自带超时（硬规则 7）。骨架的 `revision` 没写这一条。听规格卡：接数据库时给它配超时，超时按查版本失败向上抛。
