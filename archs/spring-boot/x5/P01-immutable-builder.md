# 不可变构建器，按固定次序落地（ThreadPoolTaskExecutorBuilder）

[← 返回](README.md) · [规格卡](../../../shapes/examples/P01-myluncher.md) · 实例 [`Z20-19`](cases/Z20-19.md)、[`Z22-03`](cases/Z22-03.md)、[`Z08-12`](cases/Z08-12.md)、[`Z05-10`](cases/Z05-10.md)，都是部分

## 什么时候照它写

平台组件先备好一份基础配置，各业务拿去再改几项，造出自己的对象，谁也不影响谁。
业务例子：支付团队有一份渠道客户端的基础配置（地址、超时、密钥），下单和退款各派生一份。
别用：只建一次、没人派生时，直接写构造器。步骤是一串要执行的动作时，看[阶段链](P01-stage-chain-with-cleanup.md)。

「一份配置派生几份」和「几家一起改一份」是两件事：本页的回调直接往同一个草稿和 `Map` 里写，后写的盖掉先写的、不留记录。几家互不知情地改同一份时，先照[定制链页](../x12/NEW-defaults-first-user-last.md)合并、查冲突，把定下来的那一份做成基础构建器，再从它派生。

## 框架固定的流程

每个设置方法都返回一个新的构建器，原来那个不变：

<!-- src: core/spring-boot/src/main/java/org/springframework/boot/task/ThreadPoolTaskExecutorBuilder.java:114-118 -->
```java
public ThreadPoolTaskExecutorBuilder corePoolSize(int corePoolSize) {
	return new ThreadPoolTaskExecutorBuilder(this.queueCapacity, corePoolSize, this.maxPoolSize,
			this.allowCoreThreadTimeOut, this.keepAlive, this.acceptTasksAfterContextClose, this.awaitTermination,
			this.awaitTerminationPeriod, this.threadNamePrefix, this.taskDecorator, this.customizers);
}
```

落地次序只写在 `configure` 一处：先写属性（没设的跳过），最后按加入顺序调定制器。

<!-- src: core/spring-boot/src/main/java/org/springframework/boot/task/ThreadPoolTaskExecutorBuilder.java:315-331 -->
```java
public <T extends ThreadPoolTaskExecutor> T configure(T taskExecutor) {
	PropertyMapper map = PropertyMapper.get();
	map.from(this.queueCapacity).to(taskExecutor::setQueueCapacity);
	map.from(this.corePoolSize).to(taskExecutor::setCorePoolSize);
	map.from(this.maxPoolSize).to(taskExecutor::setMaxPoolSize);
	map.from(this.keepAlive).asInt(Duration::getSeconds).to(taskExecutor::setKeepAliveSeconds);
	map.from(this.allowCoreThreadTimeOut).to(taskExecutor::setAllowCoreThreadTimeOut);
	map.from(this.acceptTasksAfterContextClose).to(taskExecutor::setAcceptTasksAfterContextClose);
	map.from(this.awaitTermination).to(taskExecutor::setWaitForTasksToCompleteOnShutdown);
	map.from(this.awaitTerminationPeriod).as(Duration::toMillis).to(taskExecutor::setAwaitTerminationMillis);
	map.from(this.threadNamePrefix).whenHasText().to(taskExecutor::setThreadNamePrefix);
	map.from(this.taskDecorator).to(taskExecutor::setTaskDecorator);
	if (!CollectionUtils.isEmpty(this.customizers)) {
		this.customizers.forEach((customizer) -> customizer.customize(taskExecutor));
	}
	return taskExecutor;
}
```

WebService 的版本多一层“内置回调”，排在属性之前，使用者的回调仍在最后：

<!-- src: module/spring-boot-webservices/src/main/java/org/springframework/boot/webservices/client/WebServiceTemplateBuilder.java:472-491 -->
```java
public <T extends WebServiceTemplate> T configure(T webServiceTemplate) {
	Assert.notNull(webServiceTemplate, "'webServiceTemplate' must not be null");
	configureMessageSenders(webServiceTemplate);
	PropertyMapper map = PropertyMapper.get();
	applyCustomizers(webServiceTemplate, this.internalCustomizers);
	map.from(this.marshaller).to(webServiceTemplate::setMarshaller);
	map.from(this.unmarshaller).to(webServiceTemplate::setUnmarshaller);
	map.from(this.destinationProvider).to(webServiceTemplate::setDestinationProvider);
	map.from(this.transformerFactoryClass).to(webServiceTemplate::setTransformerFactoryClass);
	map.from(this.messageFactory).to(webServiceTemplate::setMessageFactory);
	if (!CollectionUtils.isEmpty(this.interceptors)) {
		Set<ClientInterceptor> merged = new LinkedHashSet<>(this.interceptors);
		if (webServiceTemplate.getInterceptors() != null) {
			merged.addAll(Arrays.asList(webServiceTemplate.getInterceptors()));
		}
		webServiceTemplate.setInterceptors(merged.toArray(new ClientInterceptor[0]));
	}
	applyCustomizers(webServiceTemplate, this.customizers);
	return webServiceTemplate;
}
```

## 实现者写什么

链式调用设置项；或者交定制器。注意两个名字很像的方法：`customizers` 是**整个替换**，`additionalCustomizers` 才是追加。

<!-- src: core/spring-boot/src/main/java/org/springframework/boot/task/ThreadPoolTaskExecutorBuilder.java:246-251 -->
```java
public ThreadPoolTaskExecutorBuilder customizers(Iterable<? extends ThreadPoolTaskExecutorCustomizer> customizers) {
	Assert.notNull(customizers, "'customizers' must not be null");
	return new ThreadPoolTaskExecutorBuilder(this.queueCapacity, this.corePoolSize, this.maxPoolSize,
			this.allowCoreThreadTimeOut, this.keepAlive, this.acceptTasksAfterContextClose, this.awaitTermination,
			this.awaitTerminationPeriod, this.threadNamePrefix, this.taskDecorator, append(null, customizers));
}
```

<!-- src: core/spring-boot/src/main/java/org/springframework/boot/task/ThreadPoolTaskExecutorBuilder.java:274-281 -->
```java
public ThreadPoolTaskExecutorBuilder additionalCustomizers(
		Iterable<? extends ThreadPoolTaskExecutorCustomizer> customizers) {
	Assert.notNull(customizers, "'customizers' must not be null");
	return new ThreadPoolTaskExecutorBuilder(this.queueCapacity, this.corePoolSize, this.maxPoolSize,
			this.allowCoreThreadTimeOut, this.keepAlive, this.acceptTasksAfterContextClose, this.awaitTermination,
			this.awaitTerminationPeriod, this.threadNamePrefix, this.taskDecorator,
			append(this.customizers, customizers));
}
```

清单用 `LinkedHashSet` 复制后包成只读：同一个定制器对象加两次，只剩一次，不提示。

<!-- src: core/spring-boot/src/main/java/org/springframework/boot/task/ThreadPoolTaskExecutorBuilder.java:333-337 -->
```java
private <T> Set<T> append(@Nullable Set<T> set, Iterable<? extends T> additions) {
	Set<T> result = new LinkedHashSet<>((set != null) ? set : Collections.emptySet());
	additions.forEach(result::add);
	return Collections.unmodifiableSet(result);
}
```

别的构建器不一定一样：HTTP 客户端那一套用 `List.copyOf`，重复的会保留（`Z22-03`）。

## 写错了谁来拦

- 传 null：定制器清单断言，当场抛错。`keepAlive`、`awaitTerminationPeriod`、`threadNamePrefix`、`taskDecorator` 接受 null，等于把基础配置里设过的值清掉，不报错。
- 用 `customizers` 冲掉了自动配置收进来的定制器：没人拦，也没有日志。
- 某个定制器抛错：后面的不再跑，`build` 抛错。已经写到目标对象上的属性不撤，这个半成品不该再用。
- 构建器里不做整份校验。项与项之间矛盾（最大线程数小于核心数）要等目标对象自己发现。
- 复制是浅的：构建器里放的对象（拦截器、编解码器）各份共用。
- 测试运行器那一套每个 `with` 复制整份配置再改一项；复制构造器漏拷字段没有检查（`Z08-12`）。

## 照着写

### 规则

1. 设置方法返回新构建器，字段全部 `final`，集合复制成只读。检查：派生后原构建器建出的结果不变。
2. 落地次序固定：默认值和属性、内置回调、使用者回调，只写在 `build` 一处。检查：使用者回调能改掉属性值。
3. 回调只有“追加”和“按名删除”，没有整个替换；重名、删不存在的名字都报错。检查：派生不会悄悄丢掉基础配置里的回调。
4. 点名必须有的回调缺席就报错，建完打出实际生效的回调名单。检查：少装一个必备回调，启动失败。
5. 全部落地后整份校验一次，问题一次报全，每条带配置项名。检查：两项写错，一次看到两条。
6. 回调抛错：后面的不跑，报出回调名，什么都不返回；构建器本身不受影响。检查：同一个构建器换掉坏回调后能建成。
7. 每次 `build` 用新的草稿，结果是只读的。检查：建两次得到两个对象，内置回调往请求头加的值不累积。
8. 密钥包一层，`toString`、异常消息、日志里只出现 `***`。请求头里可能带着它，`toString` 只打头的名字。检查：回调把密钥写进请求头后打印结果对象，看不到密钥。

### 骨架

示意，已编译；主路径、失败路径另写测试跑过（Java 21）。

<!-- skel -->
```java
import java.time.*;
import java.util.*;
import java.util.function.*;
// 规则 8：密钥不进 toString
record Secret(String value) {
    @Override public String toString() { return "***"; }
}
// 规则 7：结果只读
record ChannelClient(String url, Duration timeout, int retries, Secret key,
                     Map<String, String> headers, List<String> applied) {
    ChannelClient { headers = Map.copyOf(headers); applied = List.copyOf(applied); }
    // 规则 8：请求头的值可能带密钥，只打名字
    @Override public String toString() {
        return "ChannelClient[url=" + url + ", timeout=" + timeout + ", retries=" + retries
                + ", headers=" + headers.keySet() + ", applied=" + applied + "]";
    }
}
// 落地时用的可变草稿，只在 build 里活着
final class Draft {
    String url;
    Duration timeout = Duration.ofSeconds(3);
    int retries = 0;
    Secret key;
    final Map<String, String> headers = new LinkedHashMap<>();
}
final class ClientBuilder {
    // 规则 1：全部 final；每项属性是一个写草稿的动作
    private final Map<String, Consumer<Draft>> properties;
    private final Map<String, Consumer<Draft>> builtIns;
    private final Map<String, Consumer<Draft>> customizers;
    private final Set<String> required;
    private ClientBuilder(Map<String, Consumer<Draft>> properties, Map<String, Consumer<Draft>> builtIns,
                          Map<String, Consumer<Draft>> customizers, Set<String> required) {
        this.properties = Collections.unmodifiableMap(properties);
        this.builtIns = Collections.unmodifiableMap(builtIns);
        this.customizers = Collections.unmodifiableMap(customizers);
        this.required = Set.copyOf(required);
    }
    static ClientBuilder base(Map<String, Consumer<Draft>> builtIns) {
        return new ClientBuilder(Map.of(), new LinkedHashMap<>(builtIns), Map.of(), Set.of());
    }
    ClientBuilder url(String v) { return property("url", d -> d.url = v, v); }
    ClientBuilder timeout(Duration v) { return property("timeout", d -> d.timeout = v, v); }
    ClientBuilder retries(int v) { return property("retries", d -> d.retries = v, v); }
    ClientBuilder key(Secret v) { return property("key", d -> d.key = v, v); }
    private ClientBuilder property(String name, Consumer<Draft> write, Object value) {
        Objects.requireNonNull(value, name);
        Map<String, Consumer<Draft>> next = new LinkedHashMap<>(properties);
        next.put(name, write);
        return new ClientBuilder(next, builtIns, customizers, required);
    }
    // 规则 3：只追加，重名报错
    ClientBuilder customize(String name, Consumer<Draft> c) {
        Objects.requireNonNull(name, "回调名");
        Map<String, Consumer<Draft>> next = new LinkedHashMap<>(customizers);
        if (builtIns.containsKey(name) || next.putIfAbsent(name, Objects.requireNonNull(c, name)) != null) throw new IllegalArgumentException("回调重名: " + name);
        return new ClientBuilder(properties, builtIns, next, required);
    }
    // 规则 3：按名删，删不存在的报错
    ClientBuilder without(String name) {
        Map<String, Consumer<Draft>> next = new LinkedHashMap<>(customizers);
        if (next.remove(name) == null) throw new IllegalArgumentException("没有这个回调: " + name);
        return new ClientBuilder(properties, builtIns, next, required);
    }

    ClientBuilder require(String name) {
        Set<String> next = new HashSet<>(required); next.add(name);
        return new ClientBuilder(properties, builtIns, customizers, next);
    }

    ChannelClient build() {
        // 规则 4：点名的必须装了
        for (String n : required) {
            if (!builtIns.containsKey(n) && !customizers.containsKey(n)) throw new IllegalStateException("缺少必备回调: " + n);
        }
        // 规则 7：每次新草稿
        Draft d = new Draft();
        List<String> applied = new ArrayList<>();
        // 规则 2：属性、内置、使用者
        properties.values().forEach(p -> p.accept(d));
        run(builtIns, d, applied);
        run(customizers, d, applied);
        validate(d);
        return new ChannelClient(d.url, d.timeout, d.retries, d.key, d.headers, applied);
    }

    private static void run(Map<String, Consumer<Draft>> steps, Draft d, List<String> applied) {
        steps.forEach((name, step) -> {
            // 规则 6：报出名字，直接中止
            try { step.accept(d); }
            catch (RuntimeException e) { throw new IllegalStateException("回调失败: " + name, e); }
            applied.add(name);
        });
    }

    // 规则 5：整份校验，一次报全
    private static void validate(Draft d) {
        List<String> errors = new ArrayList<>();
        if (d.url == null || !d.url.startsWith("https://")) errors.add("url 必须是 https 地址");
        if (d.timeout == null || d.timeout.isNegative() || d.timeout.isZero()) errors.add("timeout 必须大于 0");
        if (d.retries < 0 || d.retries > 5) errors.add("retries 必须在 0 到 5 之间");
        if (d.key == null || d.key.value() == null || d.key.value().isBlank()) errors.add("key 没有配置");
        if (!errors.isEmpty()) throw new IllegalStateException("配置有错: " + String.join("；", errors));
    }
}

// 装配：启动时建基础配置
final class PaymentWiring {
    static ClientBuilder base(String url, Secret key) {
        Map<String, Consumer<Draft>> builtIns = Map.of("trace", d -> d.headers.put("X-Trace", "on"));
        return ClientBuilder.base(builtIns).url(url).key(key).require("trace");
    }
}

// 调用方：下单和退款各派生一份
final class PaymentClients {
    final ChannelClient order;
    final ChannelClient refund;

    PaymentClients(ClientBuilder base, System.Logger log) {
        order = base.timeout(Duration.ofSeconds(2)).build();
        refund = base.retries(2).customize("idempotent", d -> d.headers.put("X-Idempotent", "true")).build();
        // 规则 4：打出实际生效的名单
        log.log(System.Logger.Level.INFO, "order 生效回调 {0}，refund 生效回调 {1}", order.applied(), refund.applied());
    }
}
```

### 边界情况

- 空输入或 null：设置方法和回调传 null 当场抛错；一项都没设时校验一次报全。
- 重复或重入：同一属性设两次，后者生效；回调重名（含和内置回调重名）报错。内置回调多于一个且有先后时传 `LinkedHashMap`，`Map.of` 的遍历次序不固定。回调里不要再调同一个构建器的 `build`，骨架没有拦。
- 并发：构建器只读，可多线程派生和 `build`；回调自己若带状态要自己保证安全。
- 失败或超时后结果不明：不涉及，`build` 只在内存里拼对象。回调抛的异常原样串在后面，别把密钥写进异常消息。回调里不要做网络调用，也不要开连接、线程这类要关的东西：后面的回调或校验抛错时没有人替你关。
- 数量或时间上限：不涉及。
- 长时间运行：配置要热更新时，先 `build` 成功再用 `AtomicReference` 换上，失败留旧的并记错误；骨架没有处理。

### 和规格卡不一样的地方

- 规格卡的步骤是带优先级的清单；这里落地次序写死三段。这里照本页：配置覆盖的先后是约定，不该让使用者插队。
- 框架的清单能整个替换、重复对象静默去重。听本页规则 3：只追加、按名删、重名报错。
- 框架没有整份校验。听本页规则 5。
