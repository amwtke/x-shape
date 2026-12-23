# 挨个试，返回空就换下一个（ProtocolResolver）

[← 返回](README.md) · [规格卡](../../../shapes/S04-claim-chain.md) · 实例 [`Z11-07`](cases/Z11-07.md)，部分 · [直接看「照着写」](#照着写)

## 什么时候照它写

输入里没有现成的键，要各家看了才知道认不认；认得就顺手把结果给出来；都不认有缺省做法。
业务例子：上传的单号可能是订单号、退款单号或外部流水号，依次试。
什么时候别用：输入带明确类型字段时，直接按键查表。

## 框架固定的流程

按登记顺序问。第一个非 null 的胜出。

<!-- src: spring-core/src/main/java/org/springframework/core/io/DefaultResourceLoader.java:147-152 -->
```java
		for (ProtocolResolver protocolResolver : getProtocolResolvers()) {
			Resource resource = protocolResolver.resolve(location, this);
			if (resource != null) {
				return resource;
			}
		}
```

都不认领走内置规则。最后一条总能接住任何字符串。

<!-- src: spring-core/src/main/java/org/springframework/core/io/DefaultResourceLoader.java:154-162 -->
```java
		if (location.startsWith("/")) {
			return getResourceByPath(location);
		}
		else if (location.startsWith(CLASSPATH_URL_PREFIX)) {
			return new ClassPathResource(location.substring(CLASSPATH_URL_PREFIX.length()), getClassLoader());
		}
		else if (location.startsWith(CLASSPATH_ALL_URL_PREFIX)) {
			return new ClassPathAllResource(location.substring(CLASSPATH_ALL_URL_PREFIX.length()), getClassLoader());
		}
```

<!-- src: spring-core/src/main/java/org/springframework/core/io/DefaultResourceLoader.java:163-173 -->
```java
		else {
			try {
				// Try to parse the location as a URL...
				URL url = ResourceUtils.toURL(location);
				return (ResourceUtils.isFileURL(url) ? new FileUrlResource(url) : new UrlResource(url));
			}
			catch (MalformedURLException ex) {
				// No URL -> resolve as resource path.
				return getResourceByPath(location);
			}
		}
```

## 实现者写什么

接口只有一个方法。认得就返回结果，不认得返回 null。

<!-- src: spring-core/src/main/java/org/springframework/core/io/ProtocolResolver.java:21-34 -->
```java
@FunctionalInterface
public interface ProtocolResolver {

	/**
	 * Resolve the given location against the given resource loader
	 * if this implementation's protocol matches.
	 * @param location the user-specified resource location
	 * @param resourceLoader the associated resource loader
	 * @return a corresponding {@code Resource} handle if the given location
	 * matches this resolver's protocol, or {@code null} otherwise
	 */
	@Nullable Resource resolve(String location, ResourceLoader resourceLoader);

}
```

登记入口。自定义的排在内置规则前面，可以顶掉缺省行为。

<!-- src: spring-core/src/main/java/org/springframework/core/io/DefaultResourceLoader.java:107-110 -->
```java
	public void addProtocolResolver(ProtocolResolver resolver) {
		Assert.notNull(resolver, "ProtocolResolver must not be null");
		this.protocolResolvers.add(resolver);
	}
```

框架主代码里没有自带的实现（已搜过 `implements`）。同一个类另一个填空是子类改「路径」的含义：

<!-- src: spring-core/src/main/java/org/springframework/core/io/FileSystemResourceLoader.java:38-44 -->
```java
	@Override
	protected Resource getResourceByPath(String path) {
		if (path.startsWith("/")) {
			path = path.substring(1);
		}
		return new FileSystemContextResource(path);
	}
```

## 写错了谁来拦

几乎没人拦。

- 前缀写错（`classpth:`）：没人认领，落到缺省规则，得到一个资源对象。读的时候才发现。
- 解析器抛异常：直接冲出去，后面的解析器和内置规则都不试。
- 解析器太贪心（不看前缀就返回结果）：后面的和内置的全轮不到。
- 顺序就是登记顺序。同一个对象重复登记只算一次（存在 `LinkedHashSet` 里）。

## 照着写

### 规则

1. 先判断是不是自己的；不是就立刻返回「不是我的」，之前不做任何有副作用的事。检查：前缀不对时没有查库。
2. 回答分三种：认领、不是我的、是我的但坏了。不用 null 表示。检查：返回类型是封闭的三种。
3. 认领条件用明确前缀，两个解析器不重叠。检查：启动时查前缀互不包含。
4. 顺序只在装配处声明一次。检查：链是不可变列表。
5. 「坏了」立即停止，不交给后面；解析器意外抛错也带上输入抛出。检查：有测试。
6. 没人认领就报「无法识别」并计数，不设什么都接的缺省。检查：乱码输入得到错误。
7. 结果带上是谁认领的。检查：返回值里有 `claimedBy`。

### 骨架

示意，已编译，未运行（Java 21）。

<!-- skel -->
```java
import java.util.*;
import java.util.concurrent.atomic.LongAdder;

record Doc(String kind, String id) {}

// 规则 2：三种回答
sealed interface Answer {
    record Claimed(Doc doc) implements Answer {}
    record NotMine() implements Answer {}
    record Broken(String reason) implements Answer {}
}

interface DocResolver {
    String prefix();
    Answer resolve(String code);
}

final class PrefixResolver implements DocResolver {
    private final String prefix;
    private final String kind;
    PrefixResolver(String prefix, String kind) { this.prefix = prefix; this.kind = kind; }
    public String prefix() { return prefix; }
    public Answer resolve(String code) {
        // 规则 1：先判断，不是就返回
        if (!code.startsWith(prefix)) return new Answer.NotMine();
        String id = code.substring(prefix.length());
        if (!id.matches("[0-9]+")) return new Answer.Broken(kind + " 编号应为数字");
        return new Answer.Claimed(new Doc(kind, id));
    }
}

record Found(Doc doc, String claimedBy) {}

final class DocLookup {
    private final List<DocResolver> chain;
    final LongAdder unclaimed = new LongAdder();

    DocLookup(List<DocResolver> ordered) {
        // 规则 4：不可变
        this.chain = List.copyOf(ordered);
        // 规则 3：前缀非空且互不包含
        for (int i = 0; i < chain.size(); i++) {
            String a = chain.get(i).prefix();
            if (a.isEmpty()) throw new IllegalStateException("前缀为空");
            for (int j = i + 1; j < chain.size(); j++) {
                String b = chain.get(j).prefix();
                if (a.startsWith(b) || b.startsWith(a)) throw new IllegalStateException("前缀重叠 " + a + " " + b);
            }
        }
    }

    Found find(String code) {
        if (code == null || code.isBlank() || code.length() > 64) {
            throw new IllegalArgumentException("单号为空或过长");
        }
        for (DocResolver r : chain) {
            Answer answer;
            try {
                answer = r.resolve(code);
            } catch (RuntimeException e) {
                // 规则 5：意外错误带输入抛出，不往后传
                throw new IllegalStateException("解析出错 " + code, e);
            }
            switch (answer) {
                // 规则 7：带上认领者
                case Answer.Claimed c -> { return new Found(c.doc(), r.prefix()); }
                // 规则 5：坏了就停
                case Answer.Broken b -> throw new IllegalArgumentException(b.reason() + "：" + code);
                case Answer.NotMine n -> { }
            }
        }
        // 规则 6：统一报无法识别并计数
        unclaimed.increment();
        throw new IllegalArgumentException("无法识别的单号 " + code);
    }
}

interface RefundStore { void addNote(String kind, String id, String note); }

final class SupportService {
    private final DocLookup lookup;
    private final RefundStore store;
    SupportService(DocLookup lookup, RefundStore store) { this.lookup = lookup; this.store = store; }

    void note(String code, String text) {
        Found found = lookup.find(code.strip());   // 认出来以后才写
        store.addNote(found.doc().kind(), found.doc().id(), text);
    }
}

final class App {
    static SupportService wire(RefundStore store) {
        // 规则 4：顺序只写在这里
        DocLookup lookup = new DocLookup(List.of(
                new PrefixResolver("RF-", "REFUND"),
                new PrefixResolver("OD-", "ORDER"),
                new PrefixResolver("EXT-", "EXTERNAL")));
        return new SupportService(lookup, store);
    }
}
```

### 边界情况

- 空输入或 null：`find` 拒绝；`note` 传 null 单号会在 `strip` 处抛空指针，入口要先校验。
- 重复或重入：查单号只读。重复加备注骨架没有处理，业务里要带请求号去重。
- 并发：链不可变，解析器无状态。
- 失败或超时后结果不明：本例判定不碰外部。要查库的解析器超时应抛异常，不许回答「不是我的」。
- 数量或时间上限：单号限 64 字符。
- 长时间运行：加解析器要改装配处并重启。

### 和规格卡不一样的地方

- 框架用 null 表示不认领；规格卡要求三值。业务代码听规格卡，骨架用三值。
- 框架无人认领时退到什么都接的缺省规则；规格卡要求统一报无法识别。业务代码听规格卡。
- 框架不记是谁认领的；业务代码听规格卡，结果带 `claimedBy`。
