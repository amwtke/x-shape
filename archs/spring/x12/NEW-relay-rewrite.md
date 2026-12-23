# 一个改完交给下一个接着改（RequestPostProcessor）

[← 返回](README.md) · [构形说明](../../../shapes/X12-hooks.md) · 实例 `Z31-05`，贴合；`Z01-05`，贴合 · [直接看「照着写」](#照着写)

现有变体都不合适，差在这里：S20 的回调不能改结果，这里改结果正是目的。S22 要每家给裁决、框架合并，这里没有裁决。S41 是一层包一层、自己调下一层，这里是框架拿着清单挨个调，回调手里没有「下一个」。

## 什么时候照它写

同一个对象要被好几个模块依次加工，后一个要看到前一个的结果，有的模块可能整个换一个对象。
例子：支付请求发出前，依次补商户号、补签名、换成加密后的请求。
别什么时候用：回调要能拦下整件事（用 S22）；要在动作前后都做事（用 S41）。

## 框架固定的流程

MockMvc 先按构造器生成请求，再让后处理器过一遍，用返回值继续往下走：

<!-- src: spring-test/src/main/java/org/springframework/test/web/servlet/MockMvc.java:177-182 -->
```java
		if (requestBuilder instanceof SmartRequestBuilder smartRequestBuilder) {
			request = smartRequestBuilder.postProcessRequest(request);
		}

		MvcResult mvcResult = new DefaultMvcResult(request, mockResponse);
		request.setAttribute(MVC_RESULT_ATTRIBUTE, mvcResult);
```

接力就是这一个循环：

<!-- src: spring-test/src/main/java/org/springframework/test/web/servlet/request/AbstractMockHttpServletRequestBuilder.java:1049-1055 -->
```java
	@Override
	public MockHttpServletRequest postProcessRequest(MockHttpServletRequest request) {
		for (RequestPostProcessor postProcessor : this.postProcessors) {
			request = postProcessor.postProcessRequest(request);
		}
		return request;
	}
```

读法：第 1052 行把返回值赋回 `request`。下一个拿到的是上一个返回的东西。没有 `try`，一个抛错后面全跳过，整次请求失败。

顺序就是 `with(...)` 的调用顺序。默认请求上登记的排在本次登记的前面：

<!-- src: spring-test/src/main/java/org/springframework/test/web/servlet/request/AbstractMockHttpServletRequestBuilder.java:794-796 -->
```java
		this.postProcessors.addAll(0, parentBuilder.postProcessors);

		return this;
```

最常见的另一处是 `BeanPostProcessor`（实例 `Z01-05`）。同样是接力，但返回 null 的含义不同：停止，沿用当前对象。

<!-- src: spring-beans/src/main/java/org/springframework/beans/factory/support/AbstractAutowireCapableBeanFactory.java:424-436 -->
```java
	public Object applyBeanPostProcessorsAfterInitialization(Object existingBean, String beanName)
			throws BeansException {

		Object result = existingBean;
		for (BeanPostProcessor processor : getBeanPostProcessors()) {
			Object current = processor.postProcessAfterInitialization(result, beanName);
			if (current == null) {
				return result;
			}
			result = current;
		}
		return result;
	}
```

## 实现者写什么

接口一个方法，返回「要用的请求」，可以是传进来的那个，也可以是包装过的：

<!-- src: spring-test/src/main/java/org/springframework/test/web/servlet/request/RequestPostProcessor.java:24-35 -->
```java
@FunctionalInterface
public interface RequestPostProcessor {

	/**
	 * Post-process the given {@code MockHttpServletRequest} after its creation
	 * and initialization through a {@code MockHttpServletRequestBuilder}.
	 * @param request the request to initialize
	 * @return the request to use, either the one passed in or a wrapped one
	 */
	MockHttpServletRequest postProcessRequest(MockHttpServletRequest request);

}
```

框架自带的一个实现，改完原对象原样返回：

<!-- src: spring-test/src/main/java/org/springframework/test/web/servlet/htmlunit/ForwardRequestPostProcessor.java:31-36 -->
```java
	@Override
	public MockHttpServletRequest postProcessRequest(MockHttpServletRequest request) {
		request.setRequestURI(this.forwardedUrl);
		request.setServletPath(initServletPath(request.getContextPath()));
		return request;
	}
```

## 写错了谁来拦

几乎没有。

- 返回值不检查。返回 `null` 会被下一个收到；推断：最迟在 `perform` 第 182 行空指针，看不出是谁返回的。
- 没返回自己新造的对象、返回了旧的，改动静默丢失。编译器只管类型。
- `perform` 只替实现了 `SmartRequestBuilder` 的构造器跑后处理器（第 177 行的 `instanceof`）。别的构造器要自己在 `buildRequest` 里调（`HtmlUnitRequestBuilder` 就是这样），不调就静默不跑。
- 坑（读第 794 行得出，没有运行验证）：合并是往本构造器自己的清单前面插。同一个构造器对象 `perform` 两次且设了默认请求，默认的后处理器会叠两遍。

## 照着写

### 规则

1. 回调签名是「收 T 返回 T」，框架用返回值赋回变量。检查：某步返回新对象，下一步收到的是新对象。
2. 框架在每一步后判空，报错带回调名。检查：让一步返回 null，异常里有名字。
3. 顺序写在一处清单里；有硬依赖的在装配时查（签名必须最后）。检查：把签名挪到前面，启动失败。
4. 对象做成不可变，改就复制。检查：record 里的 Map 只读，忘了返回时测试能看出来。
5. 合并默认步骤和本次步骤时生成新清单，不改原来的。检查：同一对象调两次，每步各跑一次。
6. 任一步抛错整体失败；扣款等外部动作放在全部做完之后。检查：某步抛错时渠道没被调。

### 骨架

示意，已编译，未运行（Java 21）。

<!-- skel -->
```java
import java.util.*;
import java.util.function.Function;

// 规则 4：不可变，保住字段顺序（签名要用）
record PayRequest(String orderId, Map<String, String> fields) {
    PayRequest {
        Objects.requireNonNull(orderId, "orderId");
        fields = Collections.unmodifiableMap(new LinkedHashMap<>(fields));
        fields.values().forEach(Objects::requireNonNull);
    }
    PayRequest with(String key, String value) {
        Objects.requireNonNull(value, key);
        var copy = new LinkedHashMap<>(fields);
        copy.put(key, value);
        return new PayRequest(orderId, copy);
    }
}

// 规则 1：收一个，还一个
interface RequestStep {
    String name();
    PayRequest rewrite(PayRequest in);
}

record MerchantStep(String name, String merchantId) implements RequestStep {
    public PayRequest rewrite(PayRequest in) { return in.with("merchantId", merchantId); }
}

record TraceStep(String name, String traceId) implements RequestStep {
    public PayRequest rewrite(PayRequest in) { return in.with("traceId", traceId); }
}

record SignStep(String name, Function<String, String> signer) implements RequestStep {
    public PayRequest rewrite(PayRequest in) {
        return in.with("sign", signer.apply(in.orderId() + in.fields()));
    }
}

final class RequestPipeline {
    private final List<RequestStep> defaults;

    RequestPipeline(List<RequestStep> steps) {
        defaults = List.copyOf(steps);
        // 规则 3：装配时查名字唯一、签名在最后
        if (defaults.isEmpty() || !(defaults.getLast() instanceof SignStep)
                || defaults.stream().map(RequestStep::name).distinct().count() != defaults.size())
            throw new IllegalStateException("步骤重名，或签名不在最后");
    }

    PayRequest apply(PayRequest request, List<RequestStep> extra) {
        // 规则 5：合并出新清单，默认清单不动
        List<RequestStep> steps = new ArrayList<>(defaults.subList(0, defaults.size() - 1));
        steps.addAll(extra);
        // 规则 3：签名永远排在本次追加的步骤后面
        steps.add(defaults.getLast());
        for (RequestStep step : steps) {
            PayRequest next = step.rewrite(request);
            // 规则 2：判空，带名字
            request = Objects.requireNonNull(next, () -> step.name() + " 返回了 null");
        }
        return request;
    }

    static RequestPipeline standard(Function<String, String> signer) {
        return new RequestPipeline(List.of(
                new MerchantStep("merchant", "M001"),
                new SignStep("sign", signer)));
    }
}

interface Channel { void charge(PayRequest signed); }

final class PayService {
    private final RequestPipeline pipeline;
    private final Channel channel;

    PayService(Function<String, String> signer, Channel channel) {
        this.pipeline = RequestPipeline.standard(signer);
        this.channel = channel;
    }

    void pay(String orderId, long cents, String traceId) {
        PayRequest request = new PayRequest(orderId, Map.of()).with("amount", Long.toString(cents));
        PayRequest signed = pipeline.apply(request, List.of(new TraceStep("trace", traceId)));
        // 规则 6：全部做完才动钱
        channel.charge(signed);
    }
}
```

### 边界情况

- 空输入或 null：订单号、字段值为 null 抛错；某步返回 null 抛错带名字。金额是否为正没查，业务里要在进来时查。
- 重复或重入：`apply` 不改默认清单，重复调用结果一样。后一步能覆盖前一步写的字段，骨架没有处理，不允许覆盖就在 `with` 里判重。本次步骤和默认步骤重名也没查。
- 并发：清单不可变，请求不可变，可共用。
- 失败或超时：任一步失败，`charge` 不会执行。`charge` 超时后结果不明，骨架没有处理，业务里要记「待确认」再查单。
- 数量上限：不涉及，清单由代码写定。
- 长时间运行：步骤里不要做慢调用；要做就设超时。

### 和构形页不一样的地方

- 回调的返回值算数，但不是裁决，是下一步的输入。构形页的三个变体没有这一种，听本页。
- `BeanPostProcessor` 返回 null 表示「停下，沿用当前对象」。听本页的规则 2：null 一律报错；要提前结束就让接口明说。
- 构形页说有否决权的回调归 S22。听构形页：这里的步骤不表达「拒绝」，要拒绝就在接力之前另做检查。
