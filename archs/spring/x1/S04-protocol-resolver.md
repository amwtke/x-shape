# 挨个试，返回空就换下一个（ProtocolResolver）

[← 返回](README.md) · [规格卡](../../../shapes/S04-claim-chain.md) · 实例 `Z11-07`，贴合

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

1. 先判断「是不是我的」，不是就立刻返回 null。判断阶段不做任何有副作用的事。
2. 不认领用 null；是我的但坏了就抛异常，信息里带输入。两者不许混。
3. 认领条件要窄，用明确前缀或格式。两个解析器的条件不重叠。
4. 顺序在一处代码里声明，不靠 Bean 加载先后。
5. 兜底尽量报「无法识别」，不要猜。

示意，已编译，未运行（Java）：

```text
record Doc(String kind, String id) {}

interface DocResolver { Doc resolve(String code); }      // null = 不是我的

final class DocLookup {
    private final List<DocResolver> chain;
    DocLookup(List<DocResolver> ordered) { this.chain = List.copyOf(ordered); }

    Doc find(String code) {
        for (DocResolver r : chain) {
            Doc d = r.resolve(code);
            if (d != null) return d;
        }
        throw new IllegalArgumentException("无法识别的单号 " + code);
    }
}

final class RefundResolver implements DocResolver {
    public Doc resolve(String code) {
        if (!code.startsWith("RF-")) return null;
        String id = code.substring(3);
        if (id.isEmpty()) throw new IllegalArgumentException("退款单号缺编号 " + code);
        return new Doc("REFUND", id);
    }
}
```

和规格卡不一样的地方：

- 无人认领不报错，退到缺省规则，而缺省规则什么都接。
- 没有记录是谁认领的。
