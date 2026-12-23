# 按路径模式处理尾斜杠，首条命中生效（UrlHandlerFilter）

[← 返回](README.md) · [规格卡](../../../shapes/S23-rule-table.md) · 实例 [`Z23-07`](cases/Z23-07.md)，部分 · [直接看「照着写」](#照着写)

## 什么时候照它写

少量「条件→动作」规则，启动时定好，运行中不改。按登记次序第一条命中就执行。
业务例子：`/orders/**` 带尾斜杠的请求改写后继续处理；`/pay/**` 的做永久重定向。
别什么时候用：规则要运营在线改、要记录命中了哪条时，要做带整表校验和原子替换的规则引擎。

## 框架固定的流程

按表的次序：动作认不认这个请求，再看模式匹配。都不中就原样放行。

<!-- src: spring-web/src/main/java/org/springframework/web/filter/UrlHandlerFilter.java:75-87 -->
```java
for (Map.Entry<Handler, List<PathPattern>> entry : this.handlers.entrySet()) {
	if (!entry.getKey().supports(request, path)) {
		continue;
	}
	for (PathPattern pattern : entry.getValue()) {
		if (pattern.matches(path)) {
			entry.getKey().handle(request, response, chain);
			return;
		}
	}
}

chain.doFilter(request, response);
```

「认不认」固定为：路径以 `/` 结尾，且不是应用根路径。

<!-- src: spring-web/src/main/java/org/springframework/web/filter/UrlHandlerFilter.java:259-262 -->
```java
public boolean supports(HttpServletRequest request, RequestPath path) {
	List<PathContainer.Element> elements = path.pathWithinApplication().elements();
	return (elements.size() > 1 && elements.get(elements.size() - 1).value().equals("/"));
}
```

模式没带尾斜杠的，登记时自动补上（以 `**` 结尾的不补）：

<!-- src: spring-web/src/main/java/org/springframework/web/filter/UrlHandlerFilter.java:194-197 -->
```java
this.pathPatterns = Arrays.stream(patterns)
		.map(pattern -> pattern.endsWith("**") || pattern.endsWith("/") ? pattern : pattern + "/")
		.map(patternParser::parse)
		.toList();
```

## 实现者写什么

每组模式挑一个动作，挑完才进表：

<!-- src: spring-web/src/main/java/org/springframework/web/filter/UrlHandlerFilter.java:207-216 -->
```java
public Builder redirect(HttpStatus status) {
	Handler handler = new RedirectTrailingSlashHandler(status, this.interceptor);
	return DefaultBuilder.this.addHandler(this.pathPatterns, handler);
}

@Override
public Builder wrapRequest() {
	Handler handler = new RequestWrappingTrailingSlashHandler(this.interceptor);
	return DefaultBuilder.this.addHandler(this.pathPatterns, handler);
}
```

两种动作是私有接口的两个实现，使用者不能加第三种。

## 写错了谁来拦

链式写法里，`TrailingSlashSpec` 上没有 `build()`，一路连着写就必须选动作。模式语法错在解析时抛异常。

拦不住的几种：

- 分开写 `builder.trailingSlashHandler("/a");` 而不调 `redirect` / `wrapRequest`：这组模式静默丢掉。
- 两条模式重叠：后登记的那条对重叠部分永远轮不到，没有提示。
- `redirect` 收任意 `HttpStatus`，传 `200` 也照发：

<!-- src: spring-web/src/main/java/org/springframework/web/filter/UrlHandlerFilter.java:307-310 -->
```java
response.resetBuffer();
response.setStatus(this.httpStatus.value());
response.setHeader(HttpHeaders.LOCATION, location);
response.flushBuffer();
```

- 模式匹配的是完整路径，含上下文路径：第 80 行传的是整个 `path`，它的 `elements()` 返回全部段（`DefaultRequestPath`），只有 `supports` 用应用内路径。部署在非根上下文时，具体前缀的模式要带上上下文路径。读源码得出，没有运行。
- 过滤器次序靠约定：类注释要求排在安全过滤器之前。

## 照着写

### 规则

1. 按登记次序第一条命中生效，具体的写前面；启动时发现某条被前面的完全盖住就失败（框架里静默轮不到）。检查：把宽前缀挪到前面，启动报错。
2. 动作是闭集枚举，建行时校验参数：重定向只许 307、308（保留请求方法和请求体）或 301、302（只给 GET 页面用）。检查：填 200 建行失败。
3. 每行必须带动作和行号，不存在「只有条件」的半行（框架分开写时会静默丢掉）。检查：动作为 null 抛错。
4. 不命中走显式的默认结论。检查：查表永远返回非 null。
5. 只拿应用内路径（去掉部署前缀）去匹配，在一处剥离。检查：换部署前缀，规则不用改。
6. 结论带命中的规则号，记日志。检查：日志里能看到是哪一行。
7. 表建好只读，改规则整表替换，一次请求只读一次当前表。检查：没有单行修改方法。
8. 重定向地址保留查询串，开头的多个 `/` 压成一个（否则可能跳到站外）。检查：`//evil.com/` 不会原样进 `Location`。

### 骨架

示意，已编译，未运行（Java 21）。

<!-- skel -->
```java
import java.util.*;
import java.util.concurrent.atomic.*;

enum Action { REDIRECT, REWRITE, PASS }

record Rule(String id, String prefix, Action action, int status) {
    Rule {
        // 规则 3：缺一样都建不出来
        Objects.requireNonNull(id);
        Objects.requireNonNull(action);
        if (prefix == null || !prefix.startsWith("/") || !prefix.endsWith("/"))
            throw new IllegalArgumentException("前缀要以 / 开头和结尾: " + id);
        // 规则 2：参数在建行时校验
        if (action == Action.REDIRECT && !Set.of(301, 302, 307, 308).contains(status))
            throw new IllegalArgumentException("重定向状态码不对: " + id + " " + status);
    }
}
record Decision(String ruleId, Action action, int status, String target) {}

final class RuleTable {
    private final List<Rule> rules;

    RuleTable(List<Rule> list) {
        rules = List.copyOf(list);   // 规则 7：建好只读
        Set<String> ids = new HashSet<>();
        for (int i = 0; i < rules.size(); i++) {
            Rule r = rules.get(i);
            if (!ids.add(r.id())) throw new IllegalStateException("规则号重复: " + r.id());
            // 规则 1：被前面的宽前缀盖住就启动失败
            for (Rule before : rules.subList(0, i))
                if (r.prefix().startsWith(before.prefix()))
                    throw new IllegalStateException(r.id() + " 永远轮不到，被 " + before.id() + " 盖住");
        }
    }

    Decision decide(String path, String query) {
        if (path.length() > 1 && path.endsWith("/")) {
            String target = path.substring(0, path.length() - 1);
            for (Rule r : rules)
                if (path.startsWith(r.prefix()))
                    // 改写只改路径，查询参数还在原请求上；带查询串的只有重定向地址
                    return new Decision(r.id(), r.action(), r.status(),
                            r.action() == Action.REDIRECT ? withQuery(target, query) : target);
        }
        // 规则 4：没命中也给明确结论
        return new Decision("default", Action.PASS, 0, path);
    }

    // 规则 8：压掉开头多余的 / 和 \（浏览器把 \ 当 /），保留查询串
    private static String withQuery(String target, String query) {
        String safe = target.replaceFirst("^[/\\\\]{2,}", "/");
        return query == null || query.isEmpty() ? safe : safe + "?" + query;
    }
}

interface Exchange {
    String contextPath();
    String requestPath();
    String query();
    void redirect(int status, String location);
    // 换路径后继续走后面的过滤器链。别用 Servlet 的 forward：默认不再经过鉴权过滤器
    void proceed(String pathInApp);
}

final class SlashFilter {   // 调用方：放在鉴权之前
    private final AtomicReference<RuleTable> table;
    SlashFilter(RuleTable initial) { table = new AtomicReference<>(initial); }

    // 规则 7：整表换，校验在构造里已经做完
    void publish(RuleTable next) { table.set(Objects.requireNonNull(next)); }

    void handle(Exchange ex) {
        // 规则 5：只在这里去掉部署前缀
        String inApp = ex.requestPath().substring(ex.contextPath().length());
        Decision d = table.get().decide(inApp, ex.query());
        // 规则 6：记下命中哪条
        System.getLogger("slash").log(System.Logger.Level.DEBUG, "命中 " + d.ruleId() + " " + inApp);
        switch (d.action()) {
            case REDIRECT -> ex.redirect(d.status(), ex.contextPath() + d.target());
            case REWRITE -> ex.proceed(d.target());
            case PASS -> ex.proceed(inApp);
        }
    }
}

final class Wiring {   // 装配
    static SlashFilter build() {
        return new SlashFilter(new RuleTable(List.of(
                new Rule("pay-callback", "/pay/callback/", Action.REWRITE, 0),
                new Rule("pay", "/pay/", Action.REDIRECT, 308),
                new Rule("orders", "/orders/", Action.REWRITE, 0))));
    }
}
```

### 边界情况

- 空输入或 null：查询串可为 null；路径为 null 会直接抛；根路径 `/` 不处理。
- 重复或重入：规则号重复、同一前缀登记两次都启动失败。
- 并发：整表原子替换，一次请求用同一张表。
- 失败或超时后结果不明：不涉及，查表没有外部调用。
- 数量或时间上限：逐行扫描，几十行够用；上千行要换前缀树。
- 长时间运行：不涉及。
- 301、302 只给 GET 页面：骨架不看请求方法，没有拦。写接口的行一律用 307 或 308。
- 路径编码、`;` 参数、`..` 段：骨架没有处理，业务里要在查表前规范化。

### 和规格卡不一样的地方

- 框架这张表条件只有路径模式、动作只有两种。需求里条件带金额、次数、时间等，**听规格卡**：条件和动作做成种类，引擎求值。
- 框架没有装载校验、缺省裁决声明、整表替换。**听规格卡**：都要有。
- 需求只是处理尾斜杠、规则启动时定、团队已用 Spring 时，**这里照本页**直接用 `UrlHandlerFilter`，理由是尾斜杠处理它已经写好；要自己补样例请求测试查遮挡，非根上下文的模式带上下文路径。鉴权、限流这类别的路径规则它做不了，仍听规格卡。
