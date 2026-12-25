# 请求里的一段当钥匙查处理方（函数目录）

[← 返回](README.md) · [规格卡](../../../shapes/S02-registry-match-table.md) · 实例 [`Z11-01`](cases/Z11-01.md)、[`Z10-01`](cases/Z10-01.md)、[`Z10-10`](cases/Z10-10.md)，贴合 · [直接看「照着写」](#照着写)

## 什么时候照它写

一个通用入口，不给每种动作写一个接口；URL 路径或消息头里的一段决定交给哪个处理方。
业务例子：合作方统一回调 `POST /actions/{动作}/{订单号}`，动作有通过、驳回、撤销。钥匙是外部人写的，能点到什么就是权限问题。
什么时候别用：钥匙来自自己的配置文件时，改用 [配置里写名字来选](../../spring-boot/x1/S02-by-name-list-choices.md)。

## 框架固定的流程

HTTP 入口：去掉前缀后（GET 先拿整条路径找供给函数），按 `/` 分段从短到长拼名字去目录里查，第一个查到的胜出，剩下的当参数；都查不到退到配置的缺省函数。

<!-- src: spring-cloud-function/spring-cloud-function-web/src/main/java/org/springframework/cloud/function/web/util/FunctionWebRequestProcessingHelper.java:227-250 -->
```java
		StringBuilder builder = new StringBuilder();
		String name = path;
		String value = null;
		for (String element : path.split("/")) {
			if (builder.length() > 0) {
				builder.append("/");
			}
			builder.append(element);
			name = builder.toString();
			value = path.length() > name.length() ? path.substring(name.length() + 1)
					: null;
			FunctionInvocationWrapper function = functionCatalog.lookup(name);
			if (function != null) {
				return postProcessFunction(function, value, attributes);
			}
		}

		if (StringUtils.hasText(functionDefinition)) {
			FunctionInvocationWrapper function = functionCatalog.lookup(functionDefinition);
			if (function != null) {
				return postProcessFunction(function, value, attributes);
			}
		}
		return null;
```

调用前核对方法清单。**某个 HTTP 方法没配清单，就什么函数都放行。**

<!-- src: spring-cloud-function/spring-cloud-function-web/src/main/java/org/springframework/cloud/function/web/util/FunctionWebRequestProcessingHelper.java:78-100 -->
```java
	public static boolean isFunctionValidForMethod(String httpMethod, String functionDefinition, FunctionHttpProperties functionHttpProperties) {
		String functionDefinitions = null;
		switch (httpMethod) {
			case "GET":
				functionDefinitions = functionHttpProperties.getGet();
				break;
			case "POST":
				functionDefinitions = functionHttpProperties.getPost();
				break;
			case "PUT":
				functionDefinitions = functionHttpProperties.getPut();
				break;
			case "DELETE":
				functionDefinitions = functionHttpProperties.getDelete();
				break;
			default:
				return false;
		}
		if (StringUtils.hasText(functionDefinitions)) {
			return Arrays.asList(functionDefinitions.split(";")).contains(functionDefinition);
		}
		return true;
	}
```

目录查名字时还会归一：逗号当组合符；开关打开（缺省开）且只有一个业务函数时，对不上的名字落到它身上。

<!-- src: spring-cloud-function/spring-cloud-function-context/src/main/java/org/springframework/cloud/function/context/catalog/SimpleFunctionRegistry.java:292-304 -->
```java
			Set<String> names = this.getNames(null);
			List<String> eligibleFunction = names.stream()
					.filter(name -> !RoutingFunction.FUNCTION_NAME.equals(name))
					.filter(name -> !RoutingFunction.DEFAULT_ROUTE_HANDLER.equals(name))
					.collect(Collectors.toList());
			if (eligibleFunction.size() == 1
					&& !names.contains(functionDefinition)
					&& !eligibleFunction.get(0).equals(functionDefinition)
					&& !functionDefinition.contains("|")
					&& !eligibleFunction.get(0).startsWith("&")) {
				functionDefinition = eligibleFunction.get(0);
			}
		}
```

按消息分派时，消息头可以直接带函数名（或表达式，这段可整个关掉）。

<!-- src: spring-cloud-function/spring-cloud-function-context/src/main/java/org/springframework/cloud/function/context/config/RoutingFunction.java:209-224 -->
```java
		if (!this.functionProperties.isHeaderRoutingEnabled()) {
			return null;
		}
		Map<String, Object> messageHeaders = new TreeMap<>(String.CASE_INSENSITIVE_ORDER);
		messageHeaders.putAll(message.getHeaders());
		Object defValue = messageHeaders.get(FunctionProperties.FUNCTION_DEFINITION);
		Object exprValue = messageHeaders.get(FunctionProperties.ROUTING_EXPRESSION);

		if (defValue != null) {
			if (defValue instanceof String definition) {
				return functionFromDefinition(definition);
			}
			else if (defValue instanceof List<?> definitions && !definitions.isEmpty()) {
				return functionFromDefinition(definitions.stream().map(Object::toString).collect(Collectors.joining(",")));
			}
		}
```

## 实现者写什么

只声明 `Function`、`Consumer`、`Supplier` Bean，名字就是钥匙，不用写路径映射。想限制能调什么，在 `spring.cloud.function.http.POST` 这类配置里列名字。目录里查不到的名字还会去容器里按 bean 名找函数，所以**声明了函数 bean 就等于可能对外可达**。

按消息分派的次序是：回调、消息头、配置的表达式、配置的函数名；流式输入先看配置的函数名、再看配置的表达式，两个都没配才逐个元素按单条消息的次序走。名字查不到时有兜底处理器就交给它。

## 写错了谁来拦

- 查不到任何函数：不认领请求，落到别的处理器或 404。
- 清单核对的是路径认领到的那个函数名；这个 HTTP 方法配了清单而名字不在其中：405。**没配清单：不拦。**
- 缺省函数、单函数回落：拼错的路径照样被处理，没有提示。
- 同名登记：不检测，取先匹配到的。
- 分段查找取最短匹配：函数 `order` 和 `order/cancel` 并存时，非 GET 供给函数的请求，路径 `order/cancel` 会落到 `order` 头上，`cancel` 当参数（从代码推断）。
- 消息分派：没有任何路由依据、或名字解析不到且无兜底，抛错。

## 照着写

### 规则

1. 只有显式列进表的处理方对外可达；内部用的不进表。检查：按内部类名请求得到 404。
2. 每项声明允许的 HTTP 方法，没声明启动失败。检查：去掉某项的方法集合，起不来。
3. 钥匙取固定位置的一整段，精确匹配；含分隔符的拒绝，不做组合、不做逐段加长。检查：`approve,cancel` 和 `approve/x/y` 得到 404。
4. 查不到返回「不存在」，没有缺省处理方，只有一个处理方时也一样。检查：拼错的动作不产生任何写入。
5. 钥匙对上而方法不对，返回「方法不允许」，和不存在分开。检查：`GET /actions/approve/{订单号}` 是 405。
6. 请求内容只用来在表里挑，不当表达式、类名、bean 名解释。检查：代码里没有用请求值做反射或求值。
7. 钥匙只从路径取，消息头里的动作一律不看；消息体另带了动作且不一致，拒绝。检查：路径写通过、体里写撤销，得到 400。
8. 查表和权限校验（这个调用方能不能对这张单做这个动作）都在读写业务数据之前；写操作按请求号去重，同号不同内容拒绝。检查：改别人的订单得到 403；同一请求号发两次只改一次。

### 骨架

示意，已编译，未运行（Java 21）。

<!-- skel -->
```java
import java.util.*;

record Request(String method, String path, String requestId, String caller, Map<String, String> body) {}
record Response(int status, String message) {}

interface Action {
    String key();                                                   // 显式声明，不取类名
    Set<String> methods();
    Response handle(String orderId, Request request);
}

interface Access { boolean allowed(String caller, String action, String orderId); }   // 身份由接入层验过
interface Dedup {                                                   // 实现里和业务写在同一个事务
    // 同一个键、指纹不同：返回 409；work 抛错：不记为已完成
    Response once(String key, String fingerprint, java.util.function.Supplier<Response> work);
}

final class ActionRouter {
    private final Map<String, Action> table;
    private final Access access;
    private final Dedup dedup;

    // 规则 1：只有传进来的这些对外
    ActionRouter(List<Action> exposed, Access access, Dedup dedup) {
        Map<String, Action> building = new HashMap<>();
        for (Action a : exposed) {
            if (!a.key().matches("[a-z-]+")) throw new IllegalStateException("动作名不合法 " + a.key());
            // 规则 2：没声明方法不让起
            if (a.methods().isEmpty()) throw new IllegalStateException("没声明方法 " + a.key());
            if (building.putIfAbsent(a.key(), a) != null) throw new IllegalStateException("动作重复 " + a.key());
        }
        this.table = Map.copyOf(building);
        this.access = access;
        this.dedup = dedup;
    }

    /** 路径固定是 /actions/{动作}/{订单号}。 */
    Response dispatch(Request request) {
        // 规则 3：固定三段，不拼接、不组合
        String[] parts = request.path().split("/", -1);
        if (parts.length != 4 || !parts[0].isEmpty() || !parts[1].equals("actions") || parts[3].isEmpty())
            return new Response(404, "不存在");
        // 规则 6：路径内容只当 Map 的键
        Action action = table.get(parts[2]);
        // 规则 4：没有缺省处理方
        if (action == null) return new Response(404, "不存在");
        // 规则 5
        if (!action.methods().contains(request.method())) return new Response(405, "方法不允许");
        // 规则 7
        String inBody = request.body().get("action");
        if (inBody != null && !inBody.equals(action.key())) return new Response(400, "动作前后不一致");
        // 规则 8：先认权限，再做事
        String orderId = parts[3];
        if (!access.allowed(request.caller(), action.key(), orderId)) return new Response(403, "无权限");
        if (request.requestId() == null || request.requestId().isBlank()) return new Response(400, "缺请求号");
        return dedup.once(request.caller() + ":" + request.requestId(), action.key() + "/" + orderId,
                () -> action.handle(orderId, request));
    }
}

interface Approvals { boolean move(String orderId, String from, String to); }   // 带条件更新

final class Approve implements Action {
    private final Approvals approvals;
    Approve(Approvals approvals) { this.approvals = approvals; }
    public String key() { return "approve"; }
    public Set<String> methods() { return Set.of("POST"); }
    public Response handle(String orderId, Request request) {
        return approvals.move(orderId, "PENDING", "APPROVED")
                ? new Response(200, "已通过") : new Response(409, "状态不对");
    }
}

final class Cancel implements Action {
    private final Approvals approvals;
    Cancel(Approvals approvals) { this.approvals = approvals; }
    public String key() { return "cancel"; }
    public Set<String> methods() { return Set.of("POST", "DELETE"); }
    public Response handle(String orderId, Request request) {
        return approvals.move(orderId, "PENDING", "CANCELLED")
                ? new Response(200, "已撤销") : new Response(409, "状态不对");
    }
}

final class Wiring {
    static ActionRouter router(Approvals approvals, Access access, Dedup dedup) {
        return new ActionRouter(List.of(new Approve(approvals), new Cancel(approvals)), access, dedup);
    }
}
```

### 边界情况

- 空输入或 null：路径段为空按不存在处理；`request` 及其字段为 null 由接入层保证不出现。
- 重复请求：同一调用方同一请求号只执行一次，换了动作或订单号得 409；订单状态另有带条件更新兜底。
- 并发：表只读；两个动作抢同一订单，只有一个改得动，另一个得到 409。
- 失败或结果不明：处理方抛错时 `Dedup` 不得记为已完成，让对方能重试；处理方里要调外部系统时，超时按结果不明处理、留给查单任务（骨架没有处理）。
- 数量上限：请求体大小和频率限制在接入层做。
- 长时间运行：运行中不能加动作。

### 和规格卡不一样的地方

- 框架有缺省函数和单函数回落。业务代码听规格卡：未命中显式处理（规则 4）。
- 框架里名字可以现场组合。业务代码听本页：一个键一个处理方（规则 3），钥匙来自外部。
- 框架缺省放行。业务代码听本页：默认不可达（规则 1、2）。
