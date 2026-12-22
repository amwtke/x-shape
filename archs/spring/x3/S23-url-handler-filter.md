# 按路径模式处理尾斜杠，首条命中生效（UrlHandlerFilter）

[← 返回](README.md) · [规格卡](../../../shapes/S23-rule-table.md) · 实例 `Z23-07`，部分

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

- 模式匹配的是完整路径（第 80 行传的是整个 `path`），部署在非根上下文时，具体前缀的模式要带上上下文路径。这是从类型推断的，没有运行验证。
- 过滤器次序靠约定：类注释要求排在安全过滤器之前。

## 照着写

规则：

1. 规则按从具体到宽泛登记；启动时用样例请求断言每条都能被命中。
2. 动作是闭集枚举，构造行时就校验参数（重定向码必须是 3xx）。
3. 建表接口做到「没给动作就编译不过」。
4. 不命中走明确的默认动作。
5. 建好后只读；要改就整表换。

示意，已编译，未运行（Java）：

```text
enum Action { REDIRECT, REWRITE, PASS }
record Rule(String prefix, Action action, int status) {
    Rule {
        if (action == Action.REDIRECT && status / 100 != 3)
            throw new IllegalArgumentException("重定向状态码不对: " + status);
    }
}

final class SlashRules {
    private final List<Rule> rules;

    SlashRules(List<Rule> list) {
        rules = List.copyOf(list);
        for (int i = 0; i < rules.size(); i++)
            for (int j = 0; j < i; j++)
                if (rules.get(i).prefix().startsWith(rules.get(j).prefix()))
                    throw new IllegalStateException("永远轮不到: " + rules.get(i));
    }

    Rule decide(String pathInApp) {
        if (pathInApp.length() > 1 && pathInApp.endsWith("/"))
            for (Rule r : rules)
                if (pathInApp.startsWith(r.prefix())) return r;
        return new Rule("", Action.PASS, 0);
    }
}
```

和规格卡不一样的地方：

- 条件只有路径模式加「带尾斜杠」，动作只有两种且不可扩展。
- 没有整表校验、计数、跳转，构建后不能替换。
- Servlet 和响应式各写了一份，流程相同。
