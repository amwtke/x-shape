# 一个操作一行，统一入口查表再调（@ReadOperation）

[← 返回](README.md) · [规格卡](../../../shapes/S24-operation-table.md) · 实例 [`Z14-02`](cases/Z14-02.md)，贴合 · [`Z14-08`](cases/Z14-08.md)，部分（参数这一半，归 S28） · [`Z14-04`](../x12/cases/Z14-04.md)，贴合（按级别筛行这一半，归 X12）

## 什么时候照它写

一批对外操作（查订单、取消订单、清除订单），每个要标清是读、写还是删、收什么参数、什么级别的调用方能用，新增一个只加一行。
什么时候别用：清单还要生成界面和帮助文档，同时看 [一份声明生成多处](S30-one-declaration-many-outputs.md)；检查者是一批可插拔的代码模块，用 X12 钩子。

## 框架固定的流程

带三种注解之一的方法成为一行，套上增强器。没带注解的方法静默不露出。

<!-- src: module/spring-boot-actuator/src/main/java/org/springframework/boot/actuate/endpoint/annotation/DiscoveredOperationsFactory.java:77-88 -->
```java
	private @Nullable O createOperation(EndpointId endpointId, Object target, Method method,
			OperationType operationType, Class<? extends Annotation> annotationType) {
		MergedAnnotation<?> annotation = MergedAnnotations.from(method).get(annotationType);
		if (!annotation.isPresent()) {
			return null;
		}
		DiscoveredOperationMethod operationMethod = new DiscoveredOperationMethod(method, operationType,
				annotation.asAnnotationAttributes());
		OperationInvoker invoker = new ReflectiveOperationInvoker(target, operationMethod, this.parameterValueMapper);
		invoker = applyAdvisors(endpointId, operationMethod, invoker);
		return createOperation(endpointId, operationMethod, invoker);
	}
```

放行级别按这个次序定：单个端点的配置、全局缺省、端点声明。最后被总上限压一次。全局缺省 `management.endpoints.access.default` 一配，就盖过端点声明的缺省，声明成 `NONE` 的也会被打开；要压住用总上限 `management.endpoints.access.max-permitted`。

<!-- src: module/spring-boot-actuator-autoconfigure/src/main/java/org/springframework/boot/actuate/autoconfigure/endpoint/PropertiesEndpointAccessResolver.java:72-93 -->
```java
	public Access accessFor(EndpointId endpointId, Access defaultAccess) {
		return this.accessCache.computeIfAbsent(endpointId,
				(key) -> resolveAccess(endpointId.toLowerCaseString(), defaultAccess).cap(this.maxPermittedAccess));
	}

	private Access resolveAccess(String endpointId, Access defaultAccess) {
		String accessKey = "management.endpoint.%s.access".formatted(endpointId);
		String enabledKey = "management.endpoint.%s.enabled".formatted(endpointId);
		Access access = this.properties.getProperty(accessKey, Access.class);
		Boolean enabled = this.properties.getProperty(enabledKey, Boolean.class);
		MutuallyExclusiveConfigurationPropertiesException.throwIfMultipleNonNullValuesIn((entries) -> {
			entries.put(accessKey, access);
			entries.put(enabledKey, enabled);
		});
		if (access != null) {
			return access;
		}
		if (enabled != null) {
			return (enabled) ? Access.UNRESTRICTED : Access.NONE;
		}
		return (this.endpointsDefaultAccess != null) ? this.endpointsDefaultAccess : defaultAccess;
	}
```

注意端点声明的缺省是最宽的一档，危险端点要自己写 `NONE`（仍会被上面说的全局缺省盖过）：

<!-- src: module/spring-boot-actuator/src/main/java/org/springframework/boot/actuate/endpoint/annotation/Endpoint.java:55-60 -->
```java
	/**
	 * Level of access to the endpoint that is permitted by default.
	 * @return the default level of access
	 * @since 3.4.0
	 */
	Access defaultAccess() default Access.UNRESTRICTED;
```

级别在建表时生效。读写删由注解决定；不够级别的行根本不进表，拿到的不是「没权限」，而是没有这个操作（同一路径还剩别的方法时，Web 层回 405 而不是 404，推断）。

<!-- src: module/spring-boot-actuator/src/main/java/org/springframework/boot/actuate/endpoint/OperationFilter.java:34-43 -->
```java
	static <O extends Operation> OperationFilter<O> byAccess(EndpointAccessResolver accessResolver) {
		return (operation, endpointId, defaultAccess) -> {
			Access access = accessResolver.accessFor(endpointId, defaultAccess);
			return switch (access) {
				case NONE -> false;
				case READ_ONLY -> operation.getType() == OperationType.READ;
				case UNRESTRICTED -> true;
			};
		};
	}
```

建表时同一个端点里重复的键抛异常，启动失败。只查过了级别筛选的行，关着的撞车行要等改配置打开时才报；扩展类里同键的操作是顶掉主类那一行，不算重复。Web 上的键是 HTTP 方法、抹掉变量名的路径、收发类型：

<!-- src: module/spring-boot-actuator/src/main/java/org/springframework/boot/actuate/endpoint/annotation/EndpointDiscoverer.java:258-271 -->
```java
	private void assertNoDuplicateOperations(EndpointBean endpointBean, MultiValueMap<OperationKey, O> indexed) {
		List<OperationKey> duplicates = indexed.entrySet()
			.stream()
			.filter((entry) -> entry.getValue().size() > 1)
			.map(Map.Entry::getKey)
			.toList();
		if (!duplicates.isEmpty()) {
			Set<ExtensionBean> extensions = endpointBean.getExtensions();
			String extensionBeanNames = extensions.stream()
				.map(ExtensionBean::getBeanName)
				.collect(Collectors.joining(", "));
			throw new IllegalStateException("Unable to map duplicate endpoint operations: " + duplicates + " to "
					+ endpointBean.getBeanName() + (extensions.isEmpty() ? "" : " (" + extensionBeanNames + ")"));
		}
```

调用时按声明的参数名逐个取值：

<!-- src: module/spring-boot-actuator/src/main/java/org/springframework/boot/actuate/endpoint/invoke/reflect/ReflectiveOperationInvoker.java:95-102 -->
```java
	private @Nullable Object resolveArgument(OperationParameter parameter, InvocationContext context) {
		Object resolvedByType = context.resolveArgument(parameter.getType());
		if (resolvedByType != null) {
			return resolvedByType;
		}
		Object value = context.getArguments().get(parameter.getName());
		return this.parameterValueMapper.mapParameterValue(parameter, value);
	}
```

## 实现者写什么

端点类里写带注解的方法，注解决定读写删，方法签名就是参数表；端点注解上给 `defaultAccess`。运维用配置项改级别。参数默认必填，标了可空才能不给。

## 写错了谁来拦

- 缺必填参数：调用时一次列全，抛异常（Web 上是 400）。转换不了同样是 400。
- 多给的、拼错的参数名：框架只按声明的名字取值，多出来的不看。可空参数写错名就等于没给。
- 同一端点两行键相同（且都没被级别筛掉）：启动失败。忘了标注解：没人提示。一个方法标了两种注解：只认一种（读、写、删的次序），不报错。
- 端点没写级别：不设限。级别的值写错：读配置时类型转换抛错（推断：启动失败）。配置项名或端点名拼错：没人读它，静默落到全局缺省或端点声明。
- 放行级别是部署配置，**不是调用者的身份**。「谁能调」要另外做认证授权。
- 这条链上没有统一的审计和收尾步骤，要靠增强器或外层自己加。

## 照着写

### 规则

1. 每个操作在操作表里占一行：名字、读写删、参数、处理函数；接入层不许绕过表直接调业务。检查：处理函数只在表的装配处被引用。
2. 重名在登记时一步查出，和当前开放级别无关。检查：登记两个同名操作，启动失败。
3. 没登记的名字返回「没有这个操作」，不进任何处理函数。检查：传错名字，得到 NOT_FOUND。
4. 调用方没配过就是 `NONE`，再被总上限压一次；级别不够明确回「拒绝」并记审计。检查：只读调用方调写操作，得到 DENIED，处理函数没执行。
5. 缺的、多的、转不了的参数一次报齐，之后才调处理函数。检查：把参数名写错大小写，得到 BAD_REQUEST。
6. 处理函数只调一次；成功、拒绝、出错都走同一个收尾。处理函数抛错记「结果不明」，不自动重试。检查：让处理函数抛错，审计里有 FAILED_UNKNOWN。
7. 错误返回和日志只带参数名和异常类型，不带参数值。检查：传一个像密码的值触发错误，全文搜不到它。
8. 启动时打出每个调用方能调哪些操作。检查：看启动日志。

### 骨架

示意，已编译，并用临时入口运行过主要路径和失败路径（Java 21）。

<!-- skel -->
```java
import java.util.*;
import java.util.concurrent.*;
import java.util.function.*;

enum Level { NONE, READ_ONLY, FULL }                       // 声明次序就是从严到宽
enum Kind { READ, WRITE, DELETE;
    Level needs() { return this == READ ? Level.READ_ONLY : Level.FULL; } }
enum Code { OK, NOT_FOUND, DENIED, BAD_REQUEST, FAILED_UNKNOWN }
record Param(String name, boolean required, Function<String, Object> convert) {}
// 规则 1：一个操作一行，名字、读写删、参数、处理函数都在行里
record Op(String name, Kind kind, List<Param> params, Function<Map<String, Object>, Object> handler) {
    Op {   // 缺名字、读写删或处理函数的行在装配时就报，不拖到调用时
        Objects.requireNonNull(name, "缺操作名"); Objects.requireNonNull(kind, "没写读写删: " + name);
        params = List.copyOf(params); Objects.requireNonNull(handler, "缺处理函数: " + name);
    }
}
record Result(Code code, Object body) {}
interface Audit { void record(String caller, String op, Code code); }

final class OperationTable {
    private final Map<String, Op> ops = new ConcurrentHashMap<>();
    void register(Op op) {
        // 规则 2：查重一步做完，和这个操作开没开放无关
        if (ops.putIfAbsent(op.name(), op) != null) throw new IllegalStateException("操作重复登记: " + op.name());
    }
    Op find(String name) { return name == null ? null : ops.get(name); }
    Collection<Op> all() { return new TreeMap<>(ops).values(); }
}

final class Dispatcher {
    private final OperationTable table;
    private final Map<String, Level> granted;              // 调用方 -> 最高级别
    private final Level cap;
    private final Audit audit;
    Dispatcher(OperationTable table, Map<String, Level> granted, Level cap, Audit audit) {
        this.table = table; this.granted = Map.copyOf(granted); this.cap = cap; this.audit = audit;
    }
    Result call(String caller, String name, Map<String, String> raw) {
        Result result = new Result(Code.FAILED_UNKNOWN, "执行结果不明，先查单再决定重试");
        try {
            result = run(caller, name, raw == null ? Map.of() : raw);
        } catch (RuntimeException e) {
            System.err.println("操作 " + name + " 抛出 " + e.getClass().getName());   // 规则 7：不打消息和参数值
        } finally {
            // 规则 6：所有出口走同一个收尾；收尾自己失败不改结果
            try { audit.record(caller, name, result.code()); }
            catch (RuntimeException e) { System.err.println("审计写失败: " + name + " " + result.code()); }
        }
        return result;
    }
    private Result run(String caller, String name, Map<String, String> raw) {
        Op op = table.find(name);
        if (op == null) return new Result(Code.NOT_FOUND, "没有这个操作");            // 规则 3
        // 规则 4：没配过的调用方是 NONE，再被总上限压一次
        Level have = caller == null ? Level.NONE : granted.getOrDefault(caller, Level.NONE);
        if (have.compareTo(cap) > 0) have = cap;
        if (have.compareTo(op.kind().needs()) < 0) return new Result(Code.DENIED, "访问级别不够");
        // 规则 5：多给的、缺的、转不了的都在调用处理函数之前拒绝
        Set<String> unknown = new TreeSet<>(raw.keySet());
        List<String> bad = new ArrayList<>();
        Map<String, Object> args = new HashMap<>();
        for (Param p : op.params()) {
            unknown.remove(p.name());
            String text = raw.get(p.name());
            if (text == null) { if (p.required()) bad.add("缺 " + p.name()); continue; }
            try { args.put(p.name(), p.convert().apply(text)); }
            catch (RuntimeException e) { bad.add("格式不对 " + p.name()); }          // 规则 7
        }
        unknown.forEach(u -> bad.add("不认识 " + u));
        if (!bad.isEmpty()) return new Result(Code.BAD_REQUEST, bad);
        return new Result(Code.OK, op.handler().apply(args));                        // 规则 6：只调一次
    }
}

interface Orders { String status(String id); void cancel(String id, String reason); void purge(String id); }

final class Wiring {
    static Dispatcher build(Orders orders, Map<String, Level> granted, Level cap, Audit audit) {
        Param id = new Param("orderId", true, s -> s);
        OperationTable table = new OperationTable();
        table.register(new Op("order.status", Kind.READ, List.of(id), a -> orders.status((String) a.get("orderId"))));
        table.register(new Op("order.cancel", Kind.WRITE, List.of(id, new Param("reason", false, s -> s)), a -> {
            orders.cancel((String) a.get("orderId"), (String) a.getOrDefault("reason", "未填"));
            return "cancelled";
        }));
        table.register(new Op("order.purge", Kind.DELETE, List.of(id), a -> {
            orders.purge((String) a.get("orderId")); return "purged"; }));
        // 规则 8：授权里的每一项和总上限，启动时打出来谁能调什么
        granted.forEach((who, level) -> System.out.println(who + " 可调: " + table.all().stream()
                .filter(o -> o.kind().needs().compareTo(level) <= 0 && o.kind().needs().compareTo(cap) <= 0)
                .map(Op::name).toList()));
        return new Dispatcher(table, granted, cap, audit);
    }
    // 调用方：接入层只做认证、拆参数、把结果码翻成协议状态码
    static int handleHttp(Dispatcher d, String authenticatedUser, String opName, Map<String, String> query) {
        return switch (d.call(authenticatedUser, opName, query).code()) {
            case OK -> 200; case NOT_FOUND -> 404; case DENIED -> 403;
            case BAD_REQUEST -> 400; case FAILED_UNKNOWN -> 500;
        };
    }
}
```

### 边界情况

- 空输入或 null：操作名、调用方、参数表为 null 时分别按没有操作、`NONE`、空参数处理。
- 重复或重入：骨架没有处理请求去重，写和删要在业务里按请求号或订单状态做幂等。
- 行写得不全：缺名字、读写删、处理函数，构造行时抛错，服务起不来。调用方的级别若从配置读进来，拼错的级别名要让 `Level.valueOf` 抛出来，不要接住后给缺省。
- 并发：装配完之后表只读；登记用 `putIfAbsent`。
- 失败或超时后结果不明：回 `FAILED_UNKNOWN`，先查单。骨架没有超时，下游调用自己带期限。
- 数量或时间上限：骨架没有处理限流和请求大小，接入层要限。
- 长时间运行：改授权要重建分发器，整个换掉。
- 回调抛错：处理函数抛错后仍记审计；审计抛错只告警，调用方拿到原结果。审计一条都不能丢时，改成先写「开始」再执行。

### 和规格卡不一样的地方

- 框架把不够级别的操作从表里去掉，调用方看到「没有」。**听规格卡**：登记照旧，调用时检查权限。要向外人隐藏操作是否存在，可以把 `DENIED` 翻成 404，审计里仍记拒绝。
- 规格卡要求操作名用枚举，并核对每个成员恰有一行。骨架用字符串登记：漏登记一个操作，启动不报，调用时才回 `NOT_FOUND`。**听规格卡**。
- 框架端点声明的缺省级别是不设限。**听规格卡**：每行显式，缺省拒绝。
- 规格卡要求改数据的行声明幂等策略和大小上限，本页骨架没放这两列。**听规格卡**：真实系统要补上。
