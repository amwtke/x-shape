# 每个下游名字一套组件，缺省共用（NamedContextFactory）

[← 返回](README.md) · [规格卡](../../../shapes/S17-per-tenant-instance.md) · 实例 [`Z03-11`](cases/Z03-11.md)，部分；[`Z23-04`](cases/Z23-04.md)，部分

## 什么时候照它写

要对接几个支付渠道，每个渠道有自己的超时、验签、重试，大部分用公共缺省，个别渠道换掉一两件。各渠道的对象互不串。
什么时候别用：差别只是几个配置值时，一张「名字到配置」的表就够。按租户开通、要建数据、注销要倒着拆时，按 [规格卡 S17](../../../shapes/S17-per-tenant-instance.md) 写模块登记表。

## 框架固定的流程

每个名字一个子容器。第一次用到这个名字才建，建好缓存起来，以后直接给。

<!-- src: spring-cloud-commons/spring-cloud-context/src/main/java/org/springframework/cloud/context/named/NamedContextFactory.java:121-130 -->
```java
	protected GenericApplicationContext getContext(String name) {
		if (!this.contexts.containsKey(name)) {
			synchronized (this.contexts) {
				if (!this.contexts.containsKey(name)) {
					this.contexts.put(name, createContext(name));
				}
			}
		}
		return this.contexts.get(name);
	}
```

建的时候按固定次序登记配置类：这个名字专属的，然后所有 `default.` 开头的公共配置，最后是框架缺省。

<!-- src: spring-cloud-commons/spring-cloud-context/src/main/java/org/springframework/cloud/context/named/NamedContextFactory.java:145-161 -->
```java
	public void registerBeans(String name, GenericApplicationContext context) {
		Assert.isInstanceOf(AnnotationConfigRegistry.class, context);
		AnnotationConfigRegistry registry = (AnnotationConfigRegistry) context;
		if (this.configurations.containsKey(name)) {
			for (Class<?> configuration : this.configurations.get(name).getConfiguration()) {
				registry.register(configuration);
			}
		}
		for (Map.Entry<String, C> entry : this.configurations.entrySet()) {
			if (entry.getKey().startsWith("default.")) {
				for (Class<?> configuration : entry.getValue().getConfiguration()) {
					registry.register(configuration);
				}
			}
		}
		registry.register(PropertyPlaceholderAutoConfiguration.class, this.defaultConfigType);
	}
```

缺省部件写成「还没有才装」，所以排在前面的专属、公共配置能换掉它。

<!-- src: spring-cloud-commons/spring-cloud-loadbalancer/src/main/java/org/springframework/cloud/loadbalancer/annotation/LoadBalancerClientConfiguration.java:71-78 -->
```java
	@Bean
	@ConditionalOnMissingBean
	public ReactorLoadBalancer<ServiceInstance> reactorServiceInstanceLoadBalancer(Environment environment,
			LoadBalancerClientFactory loadBalancerClientFactory) {
		String name = environment.getProperty(LoadBalancerClientFactory.PROPERTY_NAME);
		return new RoundRobinLoadBalancer(
				loadBalancerClientFactory.getLazyProvider(name, ServiceInstanceListSupplier.class), name);
	}
```

关闭只有一个入口：整个工厂销毁时把缓存里的子容器全关掉。没有撤下单个名字的办法。

<!-- src: spring-cloud-commons/spring-cloud-context/src/main/java/org/springframework/cloud/context/named/NamedContextFactory.java:111-119 -->
```java
	public void destroy() {
		Collection<GenericApplicationContext> values = this.contexts.values();
		for (GenericApplicationContext context : values) {
			// This can fail, but it never throws an exception (you see stack traces
			// logged as WARN).
			context.close();
		}
		this.contexts.clear();
	}
```

几个要记住的地方：

- 名字不用事先声明。任何字符串都会建出一份全缺省的子容器并长期缓存。名字拼错了不报错。
- 多个 `default.` 公共配置之间的次序来自一张哈希表，不能依赖。
- 子容器挂在主容器下面，取部件时本地没有会去主容器找。主容器里放一个同类型的全局对象，各名字的缺省部件可能都不装了（按条件注解的缺省查找范围推断）。
- 取不到部件时 `getInstance` 返回 null，不抛错；同类型有两个、又没指定首选，也算取不到。
- 全部名字共用一把锁建子容器，一个建得慢，别的新名字也等着。

同一写法在消息绑定器里也有一份（按连接配置名各建一个子容器）。它多一道检查：名字没配置过就拒绝。

<!-- src: spring-cloud-stream/core/spring-cloud-stream/src/main/java/org/springframework/cloud/stream/binder/DefaultBinderFactory.java:397-400 -->
```java
				Assert.state(binderConfiguration != null, "Unknown binder configuration: " + configurationName);
				this.flatten(null, binderConfiguration.getProperties(), binderProperties);
				BinderType binderType = this.binderTypeRegistry.get(binderConfiguration.getBinderType());
				Assert.notNull(binderType, "Binder type " + binderConfiguration.getBinderType() + " is not defined");
```

## 实现者写什么

缺省配置类和属性名由框架子类给。使用方给「名字 + 配置类」的清单，配置类里只声明要换掉的那几件部件。部件要关资源的，实现关闭接口，子容器关闭时一起关。

## 写错了谁来拦

- 配置类写错：工厂自己启动时不检查，第一次用到这个名字时才抛错（启动期就有人用则启动期报，否则报在请求里）；抛错的不进缓存，下次请求再建一次。
- 专属清单里名字拼错：不报错，那个渠道拿到的是缺省部件。
- 绑定器那一份：配置名不认识、类型没登记时直接断言失败。

## 照着写

### 规则

1. 名字必须在声明过的清单里，不认识的名字抛错，不许顺手建一份缺省的。检查：传一个拼错的渠道名，抛错。
2. 专属覆盖写给了没声明的名字、或覆盖了没有缺省的部件类型，启动失败。检查：把覆盖的名字写错一个字母，启动抛错。
3. 一件部件的来源次序固定：专属、公共、缺省，写在代码里，公共层只有一张表。检查：三层都给时用专属的。
4. 取部件取不到就抛错，不返回 null。检查：取一个没登记的类型，抛错。
5. 启动时把声明过的名字全建一遍，配置错误在启动期暴露。检查：让一个渠道的工厂抛错，启动失败。
6. 建到一半失败：已建的倒序关掉，不缓存半成品。检查：第二件部件抛错，第一件收到 `close`。
7. 同一名字只建一次；一个名字建得慢不挡别的名字。检查：每个名字一把锁。
8. 关闭后不许再建；逐个关，一个关失败不耽误别的。检查：关闭后取部件抛错。

### 骨架

示意，已编译，未运行（Java 21）。

<!-- skel -->
```java
import java.util.*;
import java.util.function.Function;

interface Part extends AutoCloseable { default void close() {} }
interface Signer extends Part { String sign(String body); }
interface Gateway extends Part { String post(String body, String signature); }

/** 一张配方表：部件类型到工厂。工厂的入参是渠道名。 */
final class Recipes {
    private final Map<Class<? extends Part>, Function<String, ? extends Part>> map = new LinkedHashMap<>();
    <T extends Part> Recipes put(Class<T> type, Function<String, T> factory) { map.put(type, factory); return this; }
    Map<Class<? extends Part>, Function<String, ? extends Part>> map() { return map; }
}

final class PerName implements AutoCloseable {
    private final class Slot {                       // 规则 7：每个名字自己的锁
        private final String name;
        private Map<Class<?>, Part> parts;
        private boolean closed;
        Slot(String name) { this.name = name; }

        synchronized Map<Class<?>, Part> parts() {
            if (closed) throw new IllegalStateException("已关闭: " + name);   // 规则 8
            if (parts == null) parts = build(name);
            return parts;
        }
        synchronized void close() {
            closed = true;
            if (parts != null) closeReverse(new ArrayList<>(parts.values()));
            parts = null;
        }
    }

    private final Recipes defaults, common;
    private final Map<String, Recipes> own;
    private final Map<String, Slot> slots = new LinkedHashMap<>();   // 构造完不再改

    PerName(Set<String> names, Recipes defaults, Recipes common, Map<String, Recipes> own) {
        this.defaults = defaults; this.common = common; this.own = Map.copyOf(own);
        for (String n : own.keySet())                // 规则 2：覆盖给了没声明的名字
            if (!names.contains(n)) throw new IllegalStateException("覆盖了没声明的名字: " + n);
        List<Recipes> layers = new ArrayList<>(own.values());
        layers.add(common);
        for (Recipes r : layers)                     // 规则 2：覆盖了没有缺省的类型
            for (Class<?> t : r.map().keySet())
                if (!defaults.map().containsKey(t)) throw new IllegalStateException("没有这种部件: " + t.getSimpleName());
        for (String n : new TreeSet<>(names)) slots.put(n, new Slot(n));
    }

    /** 规则 5：启动时调一次。任何一个失败就全部收掉。 */
    PerName warmUp() {
        try {
            slots.values().forEach(Slot::parts);
        } catch (RuntimeException | Error e) {
            close();
            throw e;
        }
        return this;
    }

    <T extends Part> T get(String name, Class<T> type) {
        Slot slot = name == null ? null : slots.get(name);
        if (slot == null) throw new IllegalArgumentException("没声明的渠道: " + name);   // 规则 1
        Part p = slot.parts().get(type);
        if (p == null) throw new IllegalStateException("没有部件 " + type.getSimpleName());   // 规则 4
        return type.cast(p);
    }

    private Map<Class<?>, Part> build(String name) {
        Map<Class<?>, Part> built = new LinkedHashMap<>();
        try {
            defaults.map().forEach((type, fallback) -> {
                Function<String, ? extends Part> f = fallback;            // 规则 3：缺省
                if (common.map().containsKey(type)) f = common.map().get(type);          // 规则 3：公共
                Recipes mine = own.get(name);
                if (mine != null && mine.map().containsKey(type)) f = mine.map().get(type);   // 规则 3：专属
                built.put(type, Objects.requireNonNull(f.apply(name), "工厂返回了 null"));
            });
        } catch (RuntimeException | Error e) {       // 规则 6
            closeReverse(new ArrayList<>(built.values()));
            throw e;
        }
        return built;
    }

    private static void closeReverse(List<Part> parts) {
        for (Part p : parts.reversed()) {
            try { p.close(); }                       // 规则 8
            catch (Exception e) { System.err.println("关闭失败: " + e.getClass().getName()); }
        }
    }

    @Override public void close() { slots.values().forEach(Slot::close); }
}

/** 调用方：扣款时按订单上的渠道取自己那一套。 */
final class PaymentService {
    private final PerName channels;
    PaymentService(PerName channels) { this.channels = channels; }

    String charge(String channel, String orderId, long cents) {
        if (orderId == null || cents <= 0) throw new IllegalArgumentException("订单号或金额不对");
        String body = orderId + ":" + cents;
        String signature = channels.get(channel, Signer.class).sign(body);
        return channels.get(channel, Gateway.class).post(body, signature);
    }
}

final class Wiring {                                 // 装配：启动时一次，停机时 close()
    static PerName boot() {
        Recipes defaults = new Recipes()
                .put(Signer.class, n -> body -> n + "-sig-" + body.length())
                .put(Gateway.class, n -> (body, sig) -> n + " 受理 " + body);
        Recipes bankOnly = new Recipes().put(Signer.class, n -> body -> "rsa-" + body.hashCode());
        return new PerName(Set.of("wallet", "bank"), defaults, new Recipes(), Map.of("bank", bankOnly)).warmUp();
    }
}
```

### 边界情况

- 空输入或 null：渠道名 null 或没声明抛错；订单号 null、金额不为正抛错；工厂返回 null 按建失败处理。
- 重复：名字是集合，清单不会重；同一张配方表里同一类型写两次，后写的生效。
- 并发：清单构造后不变；每个名字的建和关在自己的锁里。部件自身要线程安全。关闭时正在用部件的请求，骨架没有处理，业务里要先停接单再关。
- 超时、结果不明：`Gateway` 实现里设超时；扣款超时后要按订单号去查，不要直接换渠道再扣（骨架没有处理查单）。
- 数量上限：等于声明的名字数，不会随请求增长。
- 长时间运行：改某个名字的配置要重启。要运行中换，先建新的、切过去、再关旧的，骨架没有处理。

### 和规格卡不一样的地方

- 规格卡要模块登记建和销两个动作、按租户开通。这里只登记配方，键是固定的下游名字。名字固定时**这里照本页**；键是运营中增减的租户时听规格卡。
- 规格卡要求能单独销毁一个实例。框架和本页都只整体关闭；要单独撤下，听规格卡。
