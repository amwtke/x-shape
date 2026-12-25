# 配置里点名处理器，按函数名接到通道（FunctionBindingRegistrar）

[← 返回](README.md) · [规格卡](../../../shapes/S32-self-registration.md) · 实例 [`Z24-07`](cases/Z24-07.md)，部分；[`Z26-01`](cases/Z26-01.md)，部分

## 什么时候照它写

处理逻辑各写各的，哪些启用、接哪条队列由部署配置决定。同一个包里有十个处理器，这个实例只跑其中两个。
业务例子：订单消费服务里有「扣库存」「发通知」「记账」几个处理器，配置写 `deductStock;postLedger`。
什么时候别用：写了就该生效、没有按环境挑选的需求时，见 [按类型收集](../../spring/x2/S32-collect-by-type.md)。

## 框架固定的流程

先定名单。显式配置优先；没配时看路由开关；再没有，开着自动探测就找唯一的那个函数。

<!-- src: spring-cloud-stream/core/spring-cloud-stream/src/main/java/org/springframework/cloud/stream/function/FunctionConfiguration.java:1043-1063 -->
```java
		private boolean determineFunctionName(FunctionCatalog catalog, Environment environment) {
			boolean autodetect = environment.getProperty("spring.cloud.stream.function.autodetect", boolean.class, true);
			String definition = streamFunctionProperties.getDefinition();
			if (!StringUtils.hasText(definition)) {
				definition = environment.getProperty("spring.cloud.function.definition");
			}

			if (StringUtils.hasText(definition)) {
				streamFunctionProperties.setDefinition(definition);
			}
			else if (Boolean.parseBoolean(environment.getProperty("spring.cloud.stream.function.routing.enabled", "false"))
					|| environment.containsProperty("spring.cloud.function.routing-expression")) {
				streamFunctionProperties.setDefinition(RoutingFunction.FUNCTION_NAME);
			}
			else if (autodetect) {
				FunctionInvocationWrapper function = functionCatalog.lookup("");
				if (function != null) {
					streamFunctionProperties.setDefinition(function.getFunctionDefinition());
				}
			}
			return StringUtils.hasText(streamFunctionProperties.getDefinition());
```

名单按分号拆开逐个查函数目录。查得到就按入参、出参个数建绑定；查不到只打一条警告，应用照常起来。

<!-- src: spring-cloud-stream/core/spring-cloud-stream/src/main/java/org/springframework/cloud/stream/function/FunctionConfiguration.java:966-970 -->
```java
					}
					else {
						logger.warn("The function definition '" + streamFunctionProperties.getDefinition() +
								"' is not valid. The referenced function bean or one of its components does not exist");
					}
```

组合写法里某一段没有对应的对象，也只是警告。

<!-- src: spring-cloud-stream/core/spring-cloud-stream/src/main/java/org/springframework/cloud/stream/function/FunctionConfiguration.java:1092-1094 -->
```java
					else {
						logger.warn("You have defined function definition that does not exist: " + functionName);
					}
```

通道名不用声明，按函数名拼出来。

<!-- src: spring-cloud-stream/core/spring-cloud-stream/src/main/java/org/springframework/cloud/stream/function/BindableFunctionProxyFactory.java:157-167 -->
```java
	private String buildInputNameForIndex(int index) {
		if (!this.isFunctionExist()) {
			return this.functionDefinition;
		}
		return new StringBuilder(this.functionDefinition.replace(",", "|").replace("|", ""))
			.append(FunctionConstants.DELIMITER)
			.append(FunctionConstants.DEFAULT_INPUT_SUFFIX)
			.append(FunctionConstants.DELIMITER)
			.append(index)
			.toString();
	}
```

几个要记住的地方：

- 名单写错一个字母：有多个处理函数时启动成功，那个队列没人消费。
- 只有一个处理函数时，函数目录缺省会用它顶替不存在的名字（开关 `singleFunctionFallbackEnabled`，缺省开），名单里写错的单个名字（组合写法除外）也可能接上它。
- 有两个以上处理函数又没给名单：自动探测找不出唯一的一个，什么都不接。
- 通道名跟着函数名走，改函数名就换了通道。
- Kafka Streams 那一支按函数签名认出处理器，单个对象解析出错只记日志（见实例 `Z26-01`）。

## 实现者写什么

写 `Function`、`Consumer`、`Supplier` 对象；多个时用 `spring.cloud.function.definition` 列名字；要换通道名或目的地，按拼出来的约定名写配置。

## 写错了谁来拦

启动时：不存在的名字只警告。多路输入输出用了 `Consumer`、`Supplier` 时断言失败。通道接哪个目的地、连不连得上，是后面绑定阶段的事。

## 照着写

### 规则

1. 名单里的名字找不到处理器就启动失败。检查：写错一个字母，启动抛错。
2. 名单为空时，恰好只有一个处理器才自动启用，否则启动失败。检查：两个处理器、不给名单，启动抛错。
3. 名单里有重复项就启动失败。检查：同一名字写两次，启动抛错。
4. 没被点名的处理器启动时打出来。检查：日志里有「未启用」。
5. 每个启用的处理器必须显式配来源队列，不从方法名推。检查：少配一个，启动抛错。
6. 两个启用的处理器不许读同一个队列。检查：配成同一个，启动抛错。
7. 全部核对通过后才开始订阅第一个。检查：最后一个配错时，没有任何订阅发生。
8. 处理抛错的消息进死信，不许吞掉后确认。检查：处理器抛错，死信里有这条。

### 骨架

示意，已编译，未运行（Java 21）。

<!-- skel -->
```java
import java.util.*;
import java.util.function.Consumer;

/** 消费回调正常返回才确认；抛错则不确认、重新投递。 */
interface Broker {
    void subscribe(String queue, Consumer<String> onMessage);
    void deadLetter(String queue, String message, String reason);   // 写不进去要抛错
}

final class HandlerBindings {
    record Binding(String name, String queue, Consumer<String> handler) {}

    static List<Binding> resolve(Map<String, Consumer<String>> handlers, Map<String, String> config) {
        String definition = config.getOrDefault("handlers.enabled", "").strip();
        List<String> names = new ArrayList<>();
        if (definition.isEmpty()) {
            if (handlers.size() != 1)                                 // 规则 2
                throw new IllegalStateException("有 " + handlers.size() + " 个处理器，必须写 handlers.enabled");
            names.addAll(handlers.keySet());
        } else {
            for (String n : definition.split(";", -1)) names.add(n.strip());
        }
        List<Binding> out = new ArrayList<>();
        Set<String> seen = new HashSet<>();
        Set<String> queues = new HashSet<>();
        for (String name : names) {
            if (!seen.add(name))                                      // 规则 3
                throw new IllegalStateException("名单重复: " + name);
            Consumer<String> handler = handlers.get(name);
            if (handler == null)                                      // 规则 1
                throw new IllegalStateException("没有这个处理器: '" + name + "'，现有 " + handlers.keySet());
            String queue = config.getOrDefault("handlers." + name + ".queue", "").strip();
            if (queue.isEmpty())                                      // 规则 5
                throw new IllegalStateException("没配队列: " + name);
            if (!queues.add(queue))                                   // 规则 6
                throw new IllegalStateException("两个处理器读同一个队列: " + queue);
            out.add(new Binding(name, queue, handler));
        }
        Set<String> idle = new TreeSet<>(handlers.keySet());
        idle.removeAll(seen);
        System.out.println("启用 " + names + "，未启用 " + idle);      // 规则 4
        return List.copyOf(out);
    }

    static void start(List<Binding> bindings, Broker broker) {
        for (Binding b : bindings) {
            broker.subscribe(b.queue(), message -> {
                try {
                    b.handler().accept(message);
                } catch (RuntimeException e) {                        // 规则 8
                    broker.deadLetter(b.queue(), message, b.name() + ": " + e.getClass().getSimpleName());
                }
            });
        }
    }
}

/** 消息会重投：每个处理器各自按订单号去重。 */
final class OncePerOrder implements Consumer<String> {
    private final Set<String> done = new HashSet<>();               // 真实工程里放数据库
    private final Consumer<String> work;
    OncePerOrder(Consumer<String> work) { this.work = work; }

    @Override public synchronized void accept(String orderId) {      // 同一订单的并发投递排队
        if (orderId == null || orderId.isBlank()) throw new IllegalArgumentException("订单号为空");
        if (done.contains(orderId)) return;
        work.accept(orderId);
        done.add(orderId);                                           // 做成了才记
    }
}

final class ConsumerApp {                                             // 装配和调用方
    static void boot(Map<String, String> config, Broker broker) {
        Map<String, Consumer<String>> handlers = new LinkedHashMap<>();
        handlers.put("deductStock", new OncePerOrder(id -> System.out.println("扣库存 " + id)));
        handlers.put("postLedger", new OncePerOrder(id -> System.out.println("记账 " + id)));
        List<HandlerBindings.Binding> bindings = HandlerBindings.resolve(handlers, config);   // 规则 7
        HandlerBindings.start(bindings, broker);
    }
}
```

### 边界情况

- 空输入或 null：名单空按规则 2；名单里的空段（多写了分号）按找不到处理；空订单号进死信。
- 重复：名单重复启动失败；消息重投靠处理器按订单号去重，骨架里的内存集合重启就丢，业务里要落库。
- 并发：绑定启动后不变；处理器要线程安全。去重那层整个方法加锁，多实例部署时不够，要改用数据库唯一约束，并让扣减、记账和记「已处理」在同一个事务里。
- 超时、结果不明：死信写失败会抛出去，消息重投。
- 数量、长时间运行：内存去重集合会一直长，落库后按时间清理。改名单要重启。

### 和规格卡不一样的地方

- 规格卡不许手写部件清单。这里有一份启用名单。**这里照本页**：名单是部署的选择，部件仍然各自声明；名单必须按规则 1 核对。
- 框架对不存在的名字只警告。**听本页**（启动失败）。
