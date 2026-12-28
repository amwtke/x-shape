# 处理分几个点回调，层层叠加（BindHandler）

[← 返回](README.md) · [规格卡](../../../shapes/S41-wrapper-stack.md) · 实例 [`Z03-06`](cases/Z03-06.md)，贴合；校验层见 [`Z03-11`](cases/Z03-11.md)，部分（归 S22）

## 什么时候照它写

一个处理过程有固定的几个点（开始、成功、失败、结束），要在这些点上叠加记账、换缺省值、查多余项，而主流程不改。
例子：加载支付渠道配置，某项写错时用缺省值或报出哪一行，拼错的键要拒绝。
什么时候别用：只要在整个调用前后做事（用 [按清单套层](S41-layers-from-list.md)）；只要通知（用 S20）。

## 框架固定的流程

对每个节点：开始、绑定、成功（绑到值才调）、结束；没绑到值又要求新建时，中间多一个「新建」点。任何一步抛错进失败点。开始返回 `null` 表示跳过绑定，结束点照调：

<!-- src: core/spring-boot/src/main/java/org/springframework/boot/context/properties/bind/Binder.java:354-367 -->
```java
		try (ConfigurationPropertyCaching.CacheOverride cacheOverride = this.configurationPropertyCaching.override()) {
			try {
				Bindable<T> replacementTarget = handler.onStart(name, target, context);
				if (replacementTarget == null) {
					return handleBindResult(name, target, handler, context, null, create);
				}
				target = replacementTarget;
				Object bound = bindObject(name, target, handler, context, allowRecursiveBinding);
				return handleBindResult(name, target, handler, context, bound, create);
			}
			catch (Exception ex) {
				return handleBindError(name, target, handler, context, ex);
			}
		}
```

<!-- src: core/spring-boot/src/main/java/org/springframework/boot/context/properties/bind/Binder.java:373-394 -->
```java
		if (result != null) {
			result = handler.onSuccess(name, target, context, result);
			result = context.getConverter().convert(result, target);
		}
		if (result == null && create) {
			result = fromDataObjectBinders(target.getBindMethod(),
					(dataObjectBinder) -> dataObjectBinder.create(target, context));
			if (result == null) {
				IllegalStateException ex = new IllegalStateException(
						"Unable to create instance for " + target.getType());
				List<DataObjectBinder> dataObjectBinders = this.dataObjectBinders.get(target.getBindMethod());
				Assert.state(dataObjectBinders != null, "'dataObjectBinders' must not be null");
				dataObjectBinders
					.forEach((dataObjectBinder) -> dataObjectBinder.onUnableToCreateInstance(target, context, ex));
				throw ex;
			}
			result = handler.onCreate(name, target, context, result);
			result = context.getConverter().convert(result, target);
		}
		handler.onFinish(name, target, context, result);
		return context.getConverter().convert(result, target);
	}
```

`onFinish` 在 `try` 里面，它抛的错也进失败点。反过来，走了失败点就**不再调** `onFinish`，即使失败点把错误吞了（接口注释写明，`BindHandler.java:86-88`）。层序写死在一处，后套的在外层：

<!-- src: core/spring-boot/src/main/java/org/springframework/boot/context/properties/ConfigurationPropertiesBinder.java:102-120 -->
```java
	private <T> BindHandler getBindHandler(Bindable<T> target, ConfigurationProperties annotation) {
		List<Validator> validators = getValidators(target);
		BindHandler handler = getHandler();
		handler = new ConfigurationPropertiesBindHandler(handler);
		if (annotation.ignoreInvalidFields()) {
			handler = new IgnoreErrorsBindHandler(handler);
		}
		if (!annotation.ignoreUnknownFields()) {
			UnboundElementsSourceFilter filter = new UnboundElementsSourceFilter();
			handler = new NoUnboundElementsBindHandler(handler, filter);
		}
		if (!validators.isEmpty()) {
			handler = new ValidationBindHandler(handler, validators.toArray(new Validator[0]));
		}
		for (ConfigurationPropertiesBindHandlerAdvisor advisor : getBindHandlerAdvisors()) {
			handler = advisor.apply(handler);
		}
		return handler;
	}
```

## 实现者写什么

继承基类，不覆盖的回调自动转给里层。自带的层并不都是先叫里层再做自己的（校验层的结束点先校验再叫里层）。校验层的失败点先问里层：里层给了缺省值，就拿缺省值去校验；里层抛错，这层后面的语句都不执行。

<!-- src: core/spring-boot/src/main/java/org/springframework/boot/context/properties/bind/validation/ValidationBindHandler.java:75-85 -->
```java
	@Override
	public @Nullable Object onFailure(ConfigurationPropertyName name, Bindable<?> target, BindContext context,
			Exception error) throws Exception {
		Object result = super.onFailure(name, target, context, error);
		if (result != null) {
			clear();
			this.boundResults.put(name, result);
		}
		validate(name, target, context, result);
		return result;
	}
```

查多余键的层在根节点结束时查，并在失败点放行自己那种错误，免得被里层的「忽略错误」吞掉：

<!-- src: core/spring-boot/src/main/java/org/springframework/boot/context/properties/bind/handler/NoUnboundElementsBindHandler.java:67-82 -->
```java
	@Override
	public @Nullable Object onFailure(ConfigurationPropertyName name, Bindable<?> target, BindContext context,
			Exception error) throws Exception {
		if (error instanceof UnboundConfigurationPropertiesException) {
			throw error;
		}
		return super.onFailure(name, target, context, error);
	}

	@Override
	public void onFinish(ConfigurationPropertyName name, Bindable<?> target, BindContext context,
			@Nullable Object result) throws Exception {
		if (context.getDepth() == 0) {
			checkNoUnboundElements(name, context);
		}
	}
```

不是每层都先叫里层：忽略错误那层的失败点直接返回目标原值或 `null`，里层看不到这个错（`IgnoreErrorsBindHandler.java:33-36`）。

## 写错了谁来拦

编译器查签名。多余键、转换失败在运行时抛异常。层忘了调里层没人查。

## 照着写

### 规则

1. 基类把每一个回调都转给里层，层只覆盖要用的点。检查：基类的方法数等于接口的方法数。
2. 覆盖时先调里层再做自己的；要吞错而不调里层，写注释说明。检查：里层记账层能看到每一次成功。
3. 层序只在装配处写一次，带本次状态的层每次处理新建。检查：连续加载两次，第二次不带上次的键。
4. 失败点换缺省值要记下键和行号；没有缺省值的照抛；「多余键」这类整体性错误不许换。检查：拼错一个键，加载失败。
5. 成功点和结束点不是一对：失败时没有结束回调，清理放在调用方的 `finally`。检查：让转换失败，清理仍执行。
6. 错误消息带键和行号，不带值。检查：密钥写错时日志里没有它。
7. 新配置全部建好、查过才换上，失败留着旧的并报出来。检查：改错文件后，读到的仍是旧值。

### 骨架

示意，已编译；主路径、失败路径另写测试跑过（Java 21）。

<!-- skel -->
```java
import java.util.*;
import java.util.concurrent.atomic.AtomicReference;
import java.util.function.Function;

record Line(String value, int number) {}
record ChannelConfig(int timeoutMs, int retries, String secret) {
    // 密钥不进 toString
    @Override public String toString() {
        return "ChannelConfig[timeoutMs=" + timeoutMs + ", retries=" + retries + "]";
    }
}

interface Handler {
    default void onStart(String key) {}
    default Object onSuccess(String key, Object result) { return result; }
    default Object onFailure(String key, RuntimeException error) { throw error; }
    default void onFinish() {}
}

// 规则 1：所有回调都转给里层
abstract class Wrapping implements Handler {
    private final Handler inner;

    Wrapping(Handler inner) { this.inner = Objects.requireNonNull(inner); }

    @Override public void onStart(String key) { inner.onStart(key); }
    @Override public Object onSuccess(String key, Object result) { return inner.onSuccess(key, result); }
    @Override public Object onFailure(String key, RuntimeException e) { return inner.onFailure(key, e); }
    @Override public void onFinish() { inner.onFinish(); }
}

final class Defaults extends Wrapping {
    private final Map<String, Object> defaults;
    private final Map<String, Line> source;
    Defaults(Handler inner, Map<String, Object> defaults, Map<String, Line> source) {
        super(inner);
        this.defaults = defaults;
        this.source = source;
    }
    // 规则 2：这里吞错时不调里层，因为里层的默认行为就是抛出
    @Override public Object onFailure(String key, RuntimeException error) {
        // 规则 4：只换有缺省值的键
        if (!defaults.containsKey(key)) return super.onFailure(key, error);
        Line line = source.get(key);
        // 规则 6：只说键和行号
        System.err.println("用缺省值：" + key + (line == null ? " 缺失" : " 第 " + line.number() + " 行无效"));
        return defaults.get(key);
    }
}

final class RejectUnknown extends Wrapping {
    private final Set<String> attempted = new HashSet<>();
    private final Map<String, Line> source;
    RejectUnknown(Handler inner, Map<String, Line> source) {
        super(inner);
        this.source = source;
    }
    @Override public void onStart(String key) {
        super.onStart(key);
        attempted.add(key);
    }
    @Override public void onFinish() {
        // 规则 2：先里层
        super.onFinish();
        List<String> extra = source.keySet().stream().filter(k -> !attempted.contains(k)).sorted()
                .map(k -> k + "（第 " + source.get(k).number() + " 行）").toList();
        if (!extra.isEmpty()) throw new IllegalArgumentException("不认识的键：" + extra);
    }
}

final class ChannelConfigLoader {
    private final AtomicReference<ChannelConfig> current = new AtomicReference<>();

    private static <T> Object bind(String key, Map<String, Line> source, Handler h, Function<String, T> parse) {
        try {
            h.onStart(key);
            Line line = source.get(key);
            if (line == null) throw new IllegalArgumentException("缺少 " + key);
            T value;
            try {
                value = parse.apply(line.value());
            } catch (RuntimeException e) {
                // 规则 6：不带原异常，它的消息里有原值
                throw new IllegalArgumentException(key + " 第 " + line.number() + " 行无法解析");
            }
            return h.onSuccess(key, value);
        } catch (RuntimeException e) {
            return h.onFailure(key, e);
        }
    }

    ChannelConfig reload(Map<String, Line> source) {
        // 规则 3：层序只在这里，每次新建
        Handler handler = new RejectUnknown(new Defaults(new Handler() {},
                Map.of("timeoutMs", 3000, "retries", 0), source), source);
        try {
            ChannelConfig next = new ChannelConfig(
                    (Integer) bind("timeoutMs", source, handler, Integer::parseInt),
                    (Integer) bind("retries", source, handler, Integer::parseInt),
                    (String) bind("secret", source, handler, Function.identity()));
            // 规则 4：结束点的错不走失败点，任何层都换不掉多余键
            handler.onFinish();
            // 规则 6：缺省值都在范围内，超范围的一定来自某一行
            if (next.timeoutMs() <= 0) throw outOfRange("timeoutMs", source);
            if (next.retries() < 0) throw outOfRange("retries", source);
            // 规则 7：全部通过才换
            current.set(next);
            return next;
        } finally {
            // 规则 5：清理和记录放这里，成败都执行
            System.out.println("本次加载结束，当前生效：" + current.get());
        }
    }
    private static IllegalArgumentException outOfRange(String key, Map<String, Line> source) {
        return new IllegalArgumentException(key + " 第 " + source.get(key).number() + " 行超出范围");
    }
    ChannelConfig current() { return current.get(); }
}

final class PaymentStartup {
    // 启动时加载失败就抛出去；运行中改配置失败时旧值还在，报出来
    static ChannelConfigLoader start(Map<String, Line> source) {
        ChannelConfigLoader loader = new ChannelConfigLoader();
        loader.reload(source);
        return loader;
    }
    static void onFileChanged(ChannelConfigLoader loader, Map<String, Line> source) {
        try {
            loader.reload(source);
        } catch (IllegalArgumentException e) {
            System.err.println("新配置没有生效：" + e.getMessage());
        }
    }
}
```

### 边界情况

- 空输入或 null：空来源时 `secret` 缺失，加载失败，旧值保留；第一次就失败时 `PaymentStartup.start` 直接抛错。
- 重复或重入：层每次新建，重复加载互不影响。
- 并发：读的人从 `AtomicReference` 拿整份对象。两次并发加载后写的赢，业务里要让加载只由一个线程做。
- 失败或超时：任何一项抛错整次作废。异常抛给 `reload` 的调用方，`onFileChanged` 报出来。没有等待。
- 数量上限：不涉及，键是固定的几个。
- 长时间运行：层不持有资源。

### 和规格卡不一样的地方

- 规格卡是同一个接口前后套层、层自己调下一步；这里下一步（真正的绑定）由主流程调，层只在几个点上被叫到。这个形状照本页。
- 规格卡要求层序在装配处写明，听规格卡。框架各层是否都调里层并不一律，规则 1、2 要求自己写时一律转发。
- 框架里结束点抛的错会进失败点，靠那一层自己放行；骨架让结束点的错直接抛给调用方。这里照本页：少一个要记得放行的地方。
- 规格卡要求不往里传的层在登记时声明次数（R10）。`Defaults` 换缺省值时不调里层，这里只写了注释。听规格卡：装配处登记这层在失败点可能调 0 次。
