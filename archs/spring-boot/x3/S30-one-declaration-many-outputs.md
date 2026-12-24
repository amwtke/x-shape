# 操作声明一次，路由、界面、帮助都从它出（RequestPredicateFactory）

[← 返回](README.md) · [规格卡](../../../shapes/S30-single-source.md) · 实例 [`Z14-12`](cases/Z14-12.md)，贴合 · [`Z09-01`](cases/Z09-01.md)，贴合 · [`Z09-09`](cases/Z09-09.md)，贴合

## 什么时候照它写

订单后台的一批操作，要同时出现在接口路由、管理界面菜单、帮助文档里，改一处处处跟着变。
什么时候别用：只有一处用这份清单，写个普通枚举就行；只要统一鉴权分发，看 [操作表](S24-operation-table.md)；只要一张状态对照表，看 [枚举全覆盖](S30-enum-full-coverage.md)。

## 框架固定的流程

HTTP 方法和路径从操作类型和参数注解推出，不另填：

<!-- src: module/spring-boot-actuator/src/main/java/org/springframework/boot/actuate/endpoint/web/annotation/RequestPredicateFactory.java:45-57 -->
```java
	WebOperationRequestPredicate getRequestPredicate(String rootPath, DiscoveredOperationMethod operationMethod) {
		Method method = operationMethod.getMethod();
		OperationParameter[] selectorParameters = operationMethod.getParameters()
			.stream()
			.filter(this::hasSelector)
			.toArray(OperationParameter[]::new);
		OperationParameter allRemainingPathSegmentsParameter = getAllRemainingPathSegmentsParameter(selectorParameters);
		String path = getPath(rootPath, selectorParameters, allRemainingPathSegmentsParameter != null);
		WebEndpointHttpMethod httpMethod = determineHttpMethod(operationMethod.getOperationType());
		Collection<String> consumes = getConsumes(httpMethod, method);
		Collection<String> produces = getProduces(operationMethod, method);
		return new WebOperationRequestPredicate(path, httpMethod, consumes, produces);
	}
```

管理接口（JMX）那一路把带同样注解的方法另扫一遍、另建一套行，再生成元数据：

<!-- src: module/spring-boot-actuator/src/main/java/org/springframework/boot/actuate/endpoint/jmx/MBeanInfoFactory.java:57-64 -->
```java
	private ModelMBeanOperationInfo getMBeanOperation(JmxOperation operation) {
		String name = operation.getName();
		String description = operation.getDescription();
		MBeanParameterInfo[] signature = getSignature(operation.getParameters());
		String type = getType(operation.getOutputType());
		int impact = getImpact(operation.getType());
		return new ModelMBeanOperationInfo(name, description, signature, type, impact);
	}
```

发现链接也从操作的路由算：

<!-- src: module/spring-boot-actuator/src/main/java/org/springframework/boot/actuate/endpoint/web/EndpointLinksResolver.java:83-91 -->
```java
	private void collectLinks(Map<String, Link> links, ExposableWebEndpoint endpoint, String normalizedUrl) {
		for (WebOperation operation : endpoint.getOperations()) {
			links.put(operation.getId(), createLink(normalizedUrl, operation));
		}
	}

	private Link createLink(String requestUrl, WebOperation operation) {
		return createLink(requestUrl, operation.getRequestPredicate().getPath());
	}
```

编译期另有一路：从端点声明生成配置项的说明。缺省值在这里又写了一遍字面量 `"unrestricted"`，和注解的缺省靠人保持一致。

<!-- src: configuration-metadata/spring-boot-configuration-processor/src/main/java/org/springframework/boot/configurationprocessor/ConfigurationMetadataAnnotationProcessor.java:345-353 -->
```java
		String defaultAccess = elementValues.getOrDefault("defaultAccess", "unrestricted")
			.toString()
			.toLowerCase(Locale.ENGLISH);
		String type = this.metadataEnv.getTypeUtils().getQualifiedName(element);
		this.metadataCollector.addOrKeepEarliest(ItemMetadata.newGroup(endpointKey, type, type, null));
		ItemMetadata accessProperty = ItemMetadata.newProperty(endpointKey, "access", endpointAccessEnum(), type, null,
				"Permitted level of access for the %s endpoint.".formatted(endpointId), defaultAccess, null);
		this.metadataCollector.addOrKeepEarliest(accessProperty,
				(existing) -> checkDefaultAccessValueMatchesExisting(existing, defaultAccess, type));
```

同一次编译里，同一配置项从两处端点声明出来、缺省不同时，编译失败：

<!-- src: configuration-metadata/spring-boot-configuration-processor/src/main/java/org/springframework/boot/configurationprocessor/ConfigurationMetadataAnnotationProcessor.java:360-369 -->
```java
	private void checkDefaultAccessValueMatchesExisting(ItemMetadata existing, String defaultAccess,
			String sourceType) {
		String existingDefaultAccess = (String) existing.getDefaultValue();
		if (!Objects.equals(defaultAccess, existingDefaultAccess)) {
			throw new IllegalStateException(
					"Existing property '%s' from type %s has a conflicting value. Existing value: %s, new value from type %s: %s"
						.formatted(existing.getName(), existing.getSourceType(), existingDefaultAccess, sourceType,
								defaultAccess));
		}
	}
```

手写的补充按名字合并；名字对不上任何生成项时，直接当新项加进去：

<!-- src: configuration-metadata/spring-boot-configuration-processor/src/main/java/org/springframework/boot/configurationprocessor/metadata/ConfigurationMetadata.java:137-145 -->
```java
	protected void mergeItemMetadata(ItemMetadata metadata) {
		ItemMetadata matching = findMatchingItemMetadata(metadata);
		if (matching != null) {
			if (metadata.getDescription() != null) {
				matching.setDescription(metadata.getDescription());
			}
			if (metadata.getDefaultValue() != null) {
				matching.setDefaultValue(metadata.getDefaultValue());
			}
```

## 实现者写什么

端点方法加注解，路径变量用参数注解标。操作的说明默认是一句套话，要改用 `@ManagedOperation`；配置项的说明写在字段注释上，生成不出来的部分手写一个补充文件。

## 写错了谁来拦

- 同一端点内，两个操作的 HTTP 方法、抹掉变量名的路径、收发类型都相同：发现时抛异常（被访问级别筛掉的行不参与）。两个端点之间撞路径，这一步不查。
- 补充文件里名字拼错：不报错，多出一条谁也不认识的项，原来那项仍缺说明。
- 缺说明：元数据照样生成。
- 补充文件内容解析不了：编译报错。合并时出别的异常：只打警告，编译照过。

## 照着写

### 规则

1. 操作只在一个枚举里声明；路由表、菜单、帮助都遍历它生成。检查：加一个成员，三处同时出现。
2. 能推出来的不手填：方法、路径、参数签名。检查：声明里没有路径字符串。
3. 路由查重时抹掉路径变量名，用 `putIfAbsent`。检查：造两个撞车的操作，启动失败。
4. 必备列（说明）为空就启动失败。检查：清空一条说明。
5. 任何手写表里的键都要在清单里存在。检查：把手写表里的名字拼错一个字母，启动失败。
6. 问题一次报齐再抛。检查：同时造两个错，异常里都有。
7. 提交进仓库的生成文档，在测试里重新生成并逐字比较。检查：手改文档一个字，测试失败。

### 骨架

示意，已编译，并用临时入口运行过主要路径和失败路径（Java 21）。

<!-- skel -->
```java
import java.util.*;
import java.util.function.*;
import java.util.stream.*;

// 规则 1：操作只在这里声明一次；路由、界面元数据、帮助都从这几列算出来
enum OrderOp {
    STATUS("查订单状态", false, List.of("orderId"), List.of(), a -> "PAID"),
    CANCEL("取消订单", true, List.of("orderId"), List.of("reason"), a -> "cancelled"),
    REFUND("退款", true, List.of("orderId"), List.of("cents"), a -> "refunded");

    final String help; final boolean changes; final List<String> path, body;
    final Function<Map<String, String>, String> handler;
    OrderOp(String help, boolean changes, List<String> path, List<String> body, Function<Map<String, String>, String> handler) {
        this.help = help; this.changes = changes; this.path = path; this.body = body; this.handler = handler;
    }
    // 规则 2：方法名、路径、参数签名由声明推出，不另填
    String method() { return changes ? "POST" : "GET"; }
    String route() {
        return "/orders" + path.stream().map(p -> "/{" + p + "}").collect(Collectors.joining())
                + "/" + name().toLowerCase(Locale.ROOT);
    }
    String signature() {
        return Stream.concat(path.stream(), body.stream().map(b -> "[" + b + "]")).collect(Collectors.joining(", "));
    }
}
record Route(String method, String path, OrderOp op) {}
record AdminItem(String id, String label, boolean needsConfirm, List<String> fields) {}

final class Catalog {
    final Map<String, Route> routes = new LinkedHashMap<>();
    final List<AdminItem> adminMenu = new ArrayList<>();
    final String helpText;

    // iconOverrides、shortcuts 是别处手写的表：凡是手写的都要对账
    Catalog(Map<String, String> iconOverrides, List<String> shortcuts) {
        List<String> errors = new ArrayList<>();
        StringBuilder help = new StringBuilder();
        for (OrderOp op : OrderOp.values()) {
            String route = op.method() + " " + op.route();
            // 规则 3：比较时抹掉路径变量名，撞车一步查出来
            if (routes.putIfAbsent(route.replaceAll("\\{[^}]*}", "{*}"), new Route(op.method(), op.route(), op)) != null)
                errors.add("路由重复: " + route);
            // 规则 4：没有说明的操作不许上线，而不是帮助里悄悄空一行
            if (op.help == null || op.help.isBlank()) errors.add("缺说明: " + op);
            List<String> fields = Stream.concat(op.path.stream(), op.body.stream()).toList();
            adminMenu.add(new AdminItem(op.name(), op.help, op.changes, fields));
            help.append(op.name()).append('(').append(op.signature()).append(") ").append(op.help).append('\n');
        }
        // 规则 5：手写表里指到不存在的操作，启动失败
        Set<String> known = Arrays.stream(OrderOp.values()).map(Enum::name).collect(Collectors.toSet());
        Stream.concat(iconOverrides.keySet().stream(), shortcuts.stream()).filter(k -> !known.contains(k))
                .forEach(k -> errors.add("手写表里有不存在的操作: " + k));
        if (!errors.isEmpty()) throw new IllegalStateException(String.join("; ", errors));   // 规则 6：一次报齐
        helpText = help.toString();
    }
    // 规则 7：入库的文档和重新生成的逐字比较，手改或忘了重新生成都会发现
    void checkPublished(String committedHelp) {
        if (!helpText.equals(committedHelp))
            throw new IllegalStateException("帮助文档过期，重新生成后提交；现在应为:\n" + helpText);
    }
}

final class Wiring {
    static Catalog start(String committedHelp) {
        Catalog c = new Catalog(Map.of("REFUND", "money"), List.of("STATUS"));
        if (committedHelp != null) c.checkPublished(committedHelp);
        c.routes.values().forEach(r -> System.out.println("路由 " + r.method() + " " + r.path()));
        return c;
    }
    // 调用方：接入层按生成的路由表找行，不手写 if 路径
    static String handle(Catalog c, String method, String template, Map<String, String> args) {
        Route r = c.routes.get(method + " " + template.replaceAll("\\{[^}]*}", "{*}"));
        if (r == null) return "404";
        for (String p : r.op().path) if (args.get(p) == null) return "400 缺 " + p;
        return r.op().handler.apply(args);
    }
}
```

### 边界情况

- 空输入：缺路径参数回 400；不认识的路由回 404。可选字段缺了由处理函数决定。多给的参数、类型都没有检查，要接上操作表那一页。
- `handle` 收的是路由模板（`/orders/{orderId}/cancel`），从实际 URL 匹配出模板和参数要接入层自己做。
- 生成到一半出错：构造函数直接抛，调用方拿不到目录，没有半套路由在服务。`start` 传 null 时不比对帮助文档，也不提示。
- 重复：路由、手写表里的无效键在启动时查。
- 并发：目录建好后只读。
- 失败或超时、长时间运行：骨架不涉及处理函数的失败处理，见 [操作表](S24-operation-table.md)。
- 上限：不涉及：清单随代码固定。
- 回调抛错：生成阶段不调处理函数；运行时处理函数抛错原样上抛，骨架没有收尾。
- 鉴权：骨架没有处理，接上操作表那一页。
- 对外名字：枚举成员名一改，路由跟着变。已发布的接口要加显式编号列并和基线核对，骨架没有处理。

### 和规格卡不一样的地方

- 框架生成后不核对手写补充的名字。**听规格卡**：每个手写的地方都要核对。
- 规格卡要求用枚举承载清单。框架的事实源是散在各类上的注解。新写业务代码**听规格卡**；清单要让多个模块各自添加时，改用启动时收集登记（X02），核对照做。
