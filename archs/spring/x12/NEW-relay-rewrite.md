# 一个改完交给下一个接着改（RequestPostProcessor）

[← 返回](README.md) · [构形说明](../../../shapes/X12-hooks.md) · 实例 `Z31-05`，贴合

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
- 只有实现了 `SmartRequestBuilder` 的构造器才会跑后处理器（第 177 行的 `instanceof`）。否则静默不跑。
- 坑（读第 794 行得出，没有运行验证）：合并是往本构造器自己的清单前面插。同一个构造器对象 `perform` 两次且设了默认请求，默认的后处理器会叠两遍。

## 照着写

1. 回调签名写成「收 T 返回 T」，框架用返回值赋回变量。检查：某个回调返回新对象，下一个收到的是新对象。
2. 框架在每一步后判空，报错时带上回调名字。Spring 没做这一步。
3. 顺序写在一处清单里。有依赖的（签名要在补字段之后）用测试钉住顺序。
4. 对象尽量做成不可变，改就复制。这样「忘了返回」能在测试里立刻看出来。
5. 回调要能重复跑不出错，或者框架保证清单只拼一次。合并默认配置时生成新清单，不改原来的。
6. 任何一步抛错就整体失败，外部动作（扣款）放在接力全部做完之后。

示意，已编译，未运行（Java）：

```text
record PayRequest(String orderId, Map<String, String> fields) {
    PayRequest { fields = Collections.unmodifiableMap(new LinkedHashMap<>(fields)); } // 保住字段顺序，签名要用
    PayRequest with(String k, String v) {
        var m = new LinkedHashMap<>(fields);
        m.put(k, v);
        return new PayRequest(orderId, m);
    }
}

interface PayRequestRewriter { PayRequest rewrite(PayRequest in); }

final class PayPipeline {
    private final List<PayRequestRewriter> steps;

    PayPipeline(List<PayRequestRewriter> steps) { this.steps = List.copyOf(steps); }

    PayRequest apply(PayRequest request) {
        for (PayRequestRewriter step : steps) {
            request = Objects.requireNonNull(
                step.rewrite(request), () -> "返回了 null: " + step);
        }
        return request;
    }
}
```

和构形页不一样的地方：

- 回调的返回值算数，但不是裁决，而是下一步的输入。
- 顺序是结果的一部分，换顺序结果可能不同。
