# 按名字找工厂，一条配置造一个（GatewayFilterFactory）

[← 返回](README.md) · [规格卡](../../../shapes/S02-registry-match-table.md) · 实例 [`Z14-01`](cases/Z14-01.md)、[`Z12-01`](cases/Z12-01.md)，贴合 · [直接看「照着写」](#照着写)

## 什么时候照它写

配置里写的是一串「名字 + 参数」，同一个名字可以出现多次、参数各不相同；查到的不是直接干活的对象，而是造它的工厂。
业务例子：订单风控规则按场景配置：`amount-limit limit=500000`、`deny-region regions=XX,YY`，加一种规则只写一个工厂。
什么时候别用：每个名字只有一个现成的处理方、不带参数时，改用 [配置里写名字来选](../../spring-boot/x1/S02-by-name-list-choices.md)。

## 框架固定的流程

登记：按工厂自报的名字入表。过滤器工厂重名直接覆盖；谓词工厂重名记一条告警再覆盖。

<!-- src: spring-cloud-gateway/spring-cloud-gateway-server-webflux/src/main/java/org/springframework/cloud/gateway/route/RouteDefinitionRouteLocator.java:71-93 -->
```java
	public RouteDefinitionRouteLocator(RouteDefinitionLocator routeDefinitionLocator,
			List<RoutePredicateFactory> predicates, List<GatewayFilterFactory> gatewayFilterFactories,
			GatewayProperties gatewayProperties, ConfigurationService configurationService) {
		this.routeDefinitionLocator = routeDefinitionLocator;
		this.configurationService = configurationService;
		initFactories(predicates);
		gatewayFilterFactories.forEach(factory -> this.gatewayFilterFactories.put(factory.name(), factory));
		this.gatewayProperties = gatewayProperties;
	}

	private void initFactories(List<RoutePredicateFactory> predicates) {
		predicates.forEach(factory -> {
			String key = factory.name();
			if (this.predicates.containsKey(key)) {
				this.logger.warn("A RoutePredicateFactory named " + key + " already exists, class: "
						+ this.predicates.get(key) + ". It will be overwritten.");
			}
			this.predicates.put(key, factory);
			if (logger.isInfoEnabled()) {
				logger.info("Loaded RoutePredicateFactory [" + key + "]");
			}
		});
	}
```

装载路由时逐条处理：查表，查不到抛错；把参数绑进工厂的配置类型；调 `apply` 造出这一条专用的实例。

<!-- src: spring-cloud-gateway/spring-cloud-gateway-server-webflux/src/main/java/org/springframework/cloud/gateway/route/RouteDefinitionRouteLocator.java:142-163 -->
```java
			FilterDefinition definition = filterDefinitions.get(i);
			GatewayFilterFactory factory = this.gatewayFilterFactories.get(definition.getName());
			if (factory == null) {
				throw new IllegalArgumentException(
						"Unable to find GatewayFilterFactory with name " + definition.getName());
			}
			if (logger.isDebugEnabled()) {
				logger.debug("RouteDefinition " + id + " applying filter " + definition.getArgs() + " to "
						+ definition.getName());
			}

			// @formatter:off
			Object configuration = this.configurationService.with(factory)
					.name(definition.getName())
					.properties(definition.getArgs())
					.eventFunction((bound, properties) -> new FilterArgsEvent(
							// TODO: why explicit cast needed or java compile fails
							RouteDefinitionRouteLocator.this, id, (Map<String, Object>) properties))
					.bind();
			// @formatter:on

			// some filters require routeId
```

匹配条件那一侧：逐条查工厂造判断再做「与」。**走到这一步时条件列表为空，就匹配所有请求。**（写在属性配置里的路由另有非空校验，有校验器时空条件起不来。）

<!-- src: spring-cloud-gateway/spring-cloud-gateway-server-webflux/src/main/java/org/springframework/cloud/gateway/route/RouteDefinitionRouteLocator.java:199-209 -->
```java
	private AsyncPredicate<ServerWebExchange> combinePredicates(RouteDefinition routeDefinition) {
		List<PredicateDefinition> predicates = routeDefinition.getPredicates();
		if (predicates == null || predicates.isEmpty()) {
			// this is a very rare case, but possible, just match all
			return AsyncPredicate.from(exchange -> true);
		}

		return predicates.stream()
			.map(nextPredicate -> lookup(routeDefinition, nextPredicate))
			.reduce(AsyncPredicate.from(exchange -> true), AsyncPredicate::and);
	}
```

过滤器的次序：缺省过滤器和路由自己的过滤器里，不自带次序的**各自从 1 编号**，合并后按序号排。两组会交错执行，不是「缺省的全跑完再跑路由的」。

<!-- src: spring-cloud-gateway/spring-cloud-gateway-server-webflux/src/main/java/org/springframework/cloud/gateway/route/RouteDefinitionRouteLocator.java:185-196 -->
```java
		if (!this.gatewayProperties.getDefaultFilters().isEmpty()) {
			filters.addAll(loadGatewayFilters(routeDefinition.getId(),
					new ArrayList<>(this.gatewayProperties.getDefaultFilters())));
		}

		final List<FilterDefinition> definitionFilters = routeDefinition.getFilters();
		if (!CollectionUtils.isEmpty(definitionFilters)) {
			filters.addAll(loadGatewayFilters(routeDefinition.getId(), definitionFilters));
		}

		AnnotationAwareOrderComparator.sort(filters);
		return filters;
```

## 实现者写什么

实现工厂接口（通常继承抽象基类）并登记成 Bean：给出配置类型、`apply`。名字默认由类名去掉固定后缀得出，改类名就等于改了配置里能写的名字。参数可以按位置简写，位置靠 `shortcutFieldOrder` 翻成字段名；翻不出来的保留生成的占位键名。

<!-- src: spring-cloud-gateway/spring-cloud-gateway-server-webflux/src/main/java/org/springframework/cloud/gateway/support/ShortcutConfigurable.java:67-75 -->
```java
	static String normalizeKey(String key, int entryIdx, ShortcutConfigurable argHints, Map<String, String> args) {
		// RoutePredicateFactory has name hints and this has a fake key name
		// replace with the matching key hint
		if (key.startsWith(NameUtils.GENERATED_NAME_PREFIX) && !argHints.shortcutFieldOrder().isEmpty()
				&& entryIdx < args.size() && entryIdx < argHints.shortcutFieldOrder().size()) {
			key = argHints.shortcutFieldOrder().get(entryIdx);
		}
		return key;
	}
```

## 写错了谁来拦

- 名字查不到、绑定或校验失败、`apply` 抛错：装载路由时抛。缺省整批失败；把 `failOnRouteDefinitionError` 关掉后只告警并跳过这一条。
- **重名工厂**：后者盖掉前者，过滤器一侧没有任何提示。
- **缺参数**：靠各工厂自己查（配置类上的校验注解、`apply` 里的断言等）；有的工厂写在处理请求时才查，要到请求进来才报。
- **多写或拼错的参数名**：绑定过程里没有看到拒绝它的检查（按 Spring Boot 绑定器的缺省行为推断，未实测）。
- 配置类上的校验注解只有容器里有校验器时才生效。
- 参数值写成 `#{…}` 会被当表达式求值。

## 照着写

### 规则

1. 工厂表在构造时建好、只读；名字重复或为空，启动失败。检查：两个同名工厂起不来。
2. 名字查不到就报错，带场景、第几条和已登记清单；全部配置查完，错误一次报齐。检查：写错两处，一次看到两处。
3. 参数名精确核对：缺的、多的、拼错的都报错。检查：把 `limit` 写成 `limt`，启动失败。
4. 参数的解析和范围检查全在造实例时做完。检查：`limit=abc` 启动失败，下单时不再解析字符串。
5. 每条配置造一个新实例，实例建好后不变；工厂自身不存任何一条配置的值。检查：同一工厂两条不同参数互不影响。
6. 一个场景没写任何规则、应有的场景没配，都报错，不当「全部放行」。检查：清空某场景的列表，启动失败。
7. 执行顺序就是「通用规则按列表顺序，再场景规则按列表顺序」，不另外编号混排。检查：返回的第一个拒绝原因与这个次序一致。
8. 换配置时整份编译成功才替换；失败保留旧的并向调用方抛错。检查：热更一份坏配置，旧规则仍在生效。

### 骨架

示意，已编译，未运行（Java 21）。

<!-- skel -->
```java
import java.util.*;

record Order(String id, String scene, long amountFen, String region) {}
interface Rule { Optional<String> reject(Order order); }          // 空表示这条放行

interface RuleFactory {
    String name();                                                // 显式写名字，不从类名推
    Set<String> params();                                         // 要哪些参数，全部必填
    Rule create(Map<String, String> args);                        // 规则 4：解析和范围检查都在这里
}

record RuleSpec(String name, Map<String, String> args) {}
record RuleConfig(List<RuleSpec> common, Map<String, List<RuleSpec>> scenes) {}

final class RuleEngine {
    private final Map<String, RuleFactory> factories;
    private final Set<String> requiredScenes;
    private volatile Map<String, List<Rule>> active;

    RuleEngine(List<RuleFactory> list, Set<String> requiredScenes, RuleConfig config) {
        Map<String, RuleFactory> table = new TreeMap<>();
        // 规则 1：重名或空名，启动失败
        for (RuleFactory f : list)
            if (f.name().isBlank() || table.putIfAbsent(f.name(), f) != null)
                throw new IllegalStateException("工厂名为空或重复 [" + f.name() + "]");
        this.factories = Collections.unmodifiableMap(table);
        this.requiredScenes = Set.copyOf(requiredScenes);
        this.active = compile(config);
    }

    /** 规则 8：整份编译成功才替换；抛错时旧表原样。 */
    synchronized void reload(RuleConfig config) { this.active = compile(config); }

    private Map<String, List<Rule>> compile(RuleConfig config) {
        List<String> errors = new ArrayList<>();
        List<Rule> common = build("通用", config.common(), errors);
        Map<String, List<Rule>> result = new HashMap<>();
        config.scenes().forEach((scene, specs) -> {
            // 规则 6
            if (specs.isEmpty()) errors.add(scene + " 没有任何规则");
            // 规则 7：先通用后场景，各按列表顺序
            List<Rule> all = new ArrayList<>(common);
            all.addAll(build(scene, specs, errors));
            result.put(scene, List.copyOf(all));
        });
        for (String scene : requiredScenes)                       // 规则 6
            if (!config.scenes().containsKey(scene)) errors.add("场景没配 " + scene);
        if (!errors.isEmpty()) throw new IllegalStateException(String.join("；", errors));
        return Map.copyOf(result);
    }

    private List<Rule> build(String where, List<RuleSpec> specs, List<String> errors) {
        List<Rule> rules = new ArrayList<>();
        for (int i = 0; i < specs.size(); i++) {
            RuleSpec spec = specs.get(i);
            String at = where + " 第 " + (i + 1) + " 条 " + spec.name();
            RuleFactory factory = factories.get(spec.name());
            // 规则 2：带位置和已登记清单，收齐再抛
            if (factory == null) { errors.add(at + " 不认识，已登记 " + factories.keySet()); continue; }
            // 规则 3：缺的、多的都不行
            if (!spec.args().keySet().equals(factory.params())) {
                errors.add(at + " 参数应为 " + factory.params() + "，给了 " + spec.args().keySet());
                continue;
            }
            try {
                rules.add(factory.create(Map.copyOf(spec.args())));    // 规则 5：每条一个新实例
            } catch (RuntimeException e) {
                errors.add(at + " 造不出来：" + e.getMessage());
            }
        }
        return rules;
    }

    Optional<String> check(Order order) {
        List<Rule> rules = active.get(order.scene());             // 取一次，热更中途不换
        if (rules == null) throw new IllegalArgumentException("不认识的场景 " + order.scene());
        for (Rule rule : rules) {                                 // 规则 7
            Optional<String> reason = rule.reject(order);
            if (reason.isPresent()) return reason;
        }
        return Optional.empty();
    }
}

final class AmountLimit implements RuleFactory {
    public String name() { return "amount-limit"; }
    public Set<String> params() { return Set.of("limit"); }
    public Rule create(Map<String, String> args) {
        long limit = Long.parseLong(args.get("limit"));           // 规则 4
        if (limit <= 0) throw new IllegalArgumentException("limit 必须大于 0");
        // 规则 5：值捕获在新实例里，工厂没有字段
        return o -> o.amountFen() > limit ? Optional.of("超过限额 " + limit) : Optional.empty();
    }
}

final class DenyRegion implements RuleFactory {
    public String name() { return "deny-region"; }
    public Set<String> params() { return Set.of("regions"); }
    public Rule create(Map<String, String> args) {
        Set<String> denied = Arrays.stream(args.get("regions").split(",", -1))   // -1：保留末尾空项
                .map(String::strip).collect(java.util.stream.Collectors.toSet());
        if (denied.contains("")) throw new IllegalArgumentException("regions 有空项");
        return o -> denied.contains(o.region()) ? Optional.of("地区受限 " + o.region()) : Optional.empty();
    }
}

interface Orders { boolean insertIfAbsent(Order order); }         // 订单号唯一

final class SubmitOrder {
    private final RuleEngine engine;
    private final Orders orders;
    SubmitOrder(RuleEngine engine, Orders orders) { this.engine = engine; this.orders = orders; }

    /** 返回拒绝原因；空表示已受理。规则抛错直接向外抛，订单不落库。 */
    Optional<String> submit(Order order) {
        Optional<String> reason = engine.check(order);            // 判完才落库
        if (reason.isEmpty()) orders.insertIfAbsent(order);
        return reason;
    }
}

final class Wiring {
    static SubmitOrder submitOrder(RuleConfig config, Orders orders) {
        RuleEngine engine = new RuleEngine(List.of(new AmountLimit(), new DenyRegion()),
                Set.of("web", "app"), config);
        return new SubmitOrder(engine, orders);
    }
}
```

### 边界情况

- 空输入或 null：配置里的 null 列表或 null 参数表会在编译时空指针，null 参数值记进错误清单，读配置那层先补齐或拒绝；订单字段为 null 由业务在入口校验。
- 重复提交：靠订单号唯一键；重复请求会重新过一遍规则，结果可能和上次不同，要固定结果就把拒绝也落库。
- 并发：表整份替换，单次检查只读一次引用，不会新旧混用。
- 失败：规则抛错时订单不通过也不落库。依赖外部服务的规则要自己设超时。
- 数量上限：规则条数没有限制，配置来自用户时自己加。
- 长时间运行：工厂清单运行中不能加；规则参数可以经 `reload` 换。
- 实例持有要释放的资源（连接、定时器）时：骨架没有处理，业务里要在换表后关掉旧实例。

### 和规格卡不一样的地方

- 规格卡的表行直接是处理方。这里表里是工厂，每条配置另造实例。业务代码听本页：同一种规则要带不同参数出现多次。
- 框架重名覆盖。业务代码听规格卡：重复即失败（规则 1）。
- 框架可以配成跳过坏的路由，装载时条件为空即匹配全部。业务代码听本页：风控类配置宁可起不来（规则 6、8）。
