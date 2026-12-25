# 声明一个带注解的接口，扫出来就是客户端（@FeignClient）

[← 返回](README.md) · [规格卡](../../../shapes/S32-self-registration.md) · 实例 [`Z22-01`](cases/Z22-01.md)，贴合

## 什么时候照它写

要调的下游接口越来越多。想做到「写一个接口、标上注解，就能注入使用」，发请求的代码只有一份。
业务例子：订单服务调支付服务查单、退款。再接一个对账服务时只多一个接口。
什么时候别用：只调一两个地址时手写调用方法就行。要找的是处理器类而不是接口时，见 [扫包收下带标记的类](../../spring/x2/S32-component-scan.md)。

## 框架固定的流程

开启注解引入一个登记器。没有直接列出接口时按包扫描带 `@FeignClient` 的类型；列了就只用列出的，不扫。

<!-- src: spring-cloud-openfeign/spring-cloud-openfeign-core/src/main/java/org/springframework/cloud/openfeign/FeignClientsRegistrar.java:176-189 -->
```java
		if (clients == null || clients.length == 0) {
			ClassPathScanningCandidateComponentProvider scanner = getScanner();
			scanner.setResourceLoader(this.resourceLoader);
			scanner.addIncludeFilter(new AnnotationTypeFilter(FeignClient.class));
			Set<String> basePackages = getBasePackages(metadata);
			for (String basePackage : basePackages) {
				candidateComponents.addAll(scanner.findCandidateComponents(basePackage));
			}
		}
		else {
			for (Class<?> clazz : clients) {
				candidateComponents.add(new AnnotatedGenericBeanDefinition(clazz));
			}
		}
```

扫哪些包：注解里给的包；什么都没给，用标开启注解的那个类所在的包。

<!-- src: spring-cloud-openfeign/spring-cloud-openfeign-core/src/main/java/org/springframework/cloud/openfeign/FeignClientsRegistrar.java:411-414 -->
```java
		if (basePackages.isEmpty()) {
			basePackages.add(ClassUtils.getPackageName(importingClassMetadata.getClassName()));
		}
		return basePackages;
```

扫出来的逐个处理：不是接口就启动失败；先登记这个客户端名专属的配置，再登记客户端本身。

<!-- src: spring-cloud-openfeign/spring-cloud-openfeign-core/src/main/java/org/springframework/cloud/openfeign/FeignClientsRegistrar.java:191-205 -->
```java
		for (BeanDefinition candidateComponent : candidateComponents) {
			if (candidateComponent instanceof AnnotatedBeanDefinition beanDefinition) {
				// verify annotated class is an interface
				AnnotationMetadata annotationMetadata = beanDefinition.getMetadata();
				Assert.isTrue(annotationMetadata.isInterface(), "@FeignClient can only be specified on an interface");

				Map<String, Object> attributes = annotationMetadata
					.getAnnotationAttributes(FeignClient.class.getCanonicalName());

				String name = getClientName(attributes);
				String className = annotationMetadata.getClassName();
				registerClientConfiguration(registry, name, className, attributes.get("configuration"));

				registerFeignClient(registry, annotationMetadata, attributes);
			}
```

客户端名按 `contextId`、`value`、`name` 的顺序取，都没有就启动失败。

<!-- src: spring-cloud-openfeign/spring-cloud-openfeign-core/src/main/java/org/springframework/cloud/openfeign/FeignClientsRegistrar.java:453-459 -->
```java
		}
		if (StringUtils.hasText(value)) {
			return value;
		}

		throw new IllegalStateException(
				"Either 'name' or 'value' must be provided in @" + FeignClient.class.getSimpleName());
```

几个要记住的地方：

- 接口放在扫描包之外：静默不登记，到注入它的地方才报「找不到对象」；没人注入就一直没人知道。
- 配置键取 `contextId`，没给就用名字；服务名取 `name`/`value`，注解和配置里都没给 `url` 时按它做负载均衡。
- 降级类、降级工厂只有打开 `spring.cloud.openfeign.circuitbreaker.enabled=true` 且有熔断工厂时才生效；没开照样启动，只是不降级。
- 两个接口用同一个客户端名会撞上同一个配置登记名，应用缺省不许覆盖定义（推断：启动失败）。要分开就给不同的 `contextId`。
- 每个名字有一套自己的组件，缺省共用，见 [每个下游名字一套组件](S17-per-name-context.md)。

## 实现者写什么

一个接口：类上标 `@FeignClient`（名字、地址、路径、降级类、专属配置类），方法上标请求方法和路径。实现类不用写。

降级类有一道检查：它必须是类，不能是接口。

<!-- src: spring-cloud-openfeign/spring-cloud-openfeign-core/src/main/java/org/springframework/cloud/openfeign/FeignClientsRegistrar.java:83-85 -->
```java
	static void validateFallback(final Class clazz) {
		Assert.isTrue(!clazz.isInterface(), "Fallback class must implement the interface annotated by @FeignClient");
	}
```

## 写错了谁来拦

启动时拦：标在非接口上、没有名字、名字不是合法主机名、地址写坏、降级类给成接口。方法注解写错由请求契约的解析器拦，发生在建客户端时（这段不在本仓库的登记代码里，推断）。打开了属性延迟解析时，建客户端推到第一次有人要这个对象时，建的过程里的错误（如地址写坏）也跟着推后。

## 照着写

### 规则

1. 启动时把接口的每个方法解析完：缺注解、路径占位符和参数对不上、返回类型不支持，都启动失败。检查：少写一个参数，启动抛错。
2. 标记打在类上（不是接口）就启动失败。检查：给一个类打标记，启动抛错。
3. 扫到的接口和预期清单对不上就启动失败。检查：把接口挪出扫描包，启动抛错。
4. 两个接口用同一个客户端名，启动失败。检查：复制一个接口，启动抛错。
5. 每个客户端名的地址必须配置且是 http(s) 地址。检查：删掉一个地址，启动抛错。
6. 每次调用带超时。检查：传输层拿到的请求里有超时。
7. 写操作失败一律抛「结果不明」，不自动重试，不给假的降级结果。检查：让传输层抛错，退款得到这个异常。
8. 路径参数编码后再拼进去。检查：订单号带 `/` 时不会改变路径。

### 骨架

示意，已编译，未运行（Java 21）。

<!-- skel -->
```java
import java.lang.annotation.*;
import java.lang.reflect.*;
import java.net.URI;
import java.net.URLEncoder;
import java.nio.charset.StandardCharsets;
import java.time.Duration;
import java.util.*;

@Retention(RetentionPolicy.RUNTIME) @Target(ElementType.TYPE)
@interface RemoteApi { String value(); }
@Retention(RetentionPolicy.RUNTIME) @Target(ElementType.METHOD)
@interface Get { String value(); }
@Retention(RetentionPolicy.RUNTIME) @Target(ElementType.METHOD)
@interface Post { String value(); }

@RemoteApi("payment")
interface PaymentApi {
    @Get("/orders/{}") String status(String orderId);
    @Post("/orders/{}/refunds") String refund(String orderId);
}

record Request(String verb, URI uri, Duration timeout) {}
interface Transport { String send(Request request) throws Exception; }   // 要按 timeout 中断，非 2xx 抛错
final class UnknownResultException extends RuntimeException {
    UnknownResultException(String msg, Throwable cause) { super(msg, cause); }
}

final class ApiRegistry {
    private record Call(String verb, String[] pieces) {}
    private final Map<Class<?>, Object> clients = new LinkedHashMap<>();

    ApiRegistry(Collection<Class<?>> scanned, Set<Class<?>> expected, Map<String, String> baseUrls,
                Duration timeout, Transport transport) {
        if (!new HashSet<>(scanned).equals(expected))        // 规则 3
            throw new IllegalStateException("扫到 " + scanned + "，预期 " + expected);
        Set<String> names = new HashSet<>();
        for (Class<?> api : scanned) {
            RemoteApi mark = api.getAnnotation(RemoteApi.class);
            if (mark == null || !api.isInterface())          // 规则 2
                throw new IllegalStateException("只能标在接口上: " + api.getName());
            if (!names.add(mark.value()))                    // 规则 4
                throw new IllegalStateException("客户端名重复: " + mark.value());
            String base = baseUrls.get(mark.value());
            if (base == null || !base.matches("https?://[^/?#\\s]+(/[^?#\\s]*)?"))   // 规则 5
                throw new IllegalStateException("没有可用地址: " + mark.value());
            clients.put(api, proxy(api, base.replaceAll("/+$", ""), timeout, transport));
        }
    }

    <T> T get(Class<T> api) {
        Object c = clients.get(api);
        if (c == null) throw new IllegalStateException("没登记: " + api.getName());
        return api.cast(c);
    }

    private static Object proxy(Class<?> api, String base, Duration timeout, Transport transport) {
        Map<Method, Call> calls = new HashMap<>();
        for (Method m : api.getMethods()) calls.put(m, parse(m));   // 规则 1
        InvocationHandler h = (self, method, args) -> {
            Call call = calls.get(method);
            if (call == null) {                              // toString、equals、hashCode
                return switch (method.getName()) {
                    case "equals" -> self == args[0];
                    case "hashCode" -> System.identityHashCode(self);
                    default -> api.getSimpleName() + "@" + base;
                };
            }
            StringBuilder path = new StringBuilder(call.pieces()[0]);
            for (int i = 1; i < call.pieces().length; i++) {
                String v = (String) args[i - 1];
                if (v == null || v.isBlank() || v.equals(".") || v.equals(".."))
                    throw new IllegalArgumentException("路径参数不对");
                path.append(URLEncoder.encode(v, StandardCharsets.UTF_8).replace("+", "%20"))   // 规则 8
                    .append(call.pieces()[i]);
            }
            Request request = new Request(call.verb(), URI.create(base + path), timeout);   // 规则 6
            try {
                return transport.send(request);
            } catch (Exception e) {
                if (e instanceof InterruptedException) Thread.currentThread().interrupt();
                if (call.verb().equals("POST"))              // 规则 7
                    throw new UnknownResultException("结果不明，先查单: " + method.getName(), e);
                throw new IllegalStateException("查询失败: " + method.getName(), e);
            }
        };
        return Proxy.newProxyInstance(api.getClassLoader(), new Class<?>[] {api}, h);
    }

    private static Call parse(Method m) {                    // 规则 1
        Get get = m.getAnnotation(Get.class);
        Post post = m.getAnnotation(Post.class);
        if ((get == null) == (post == null)) throw new IllegalStateException("要且只要一个请求注解: " + m);
        String[] pieces = (get != null ? get.value() : post.value()).split("\\{\\}", -1);
        boolean allStrings = Arrays.stream(m.getParameterTypes()).allMatch(t -> t == String.class);
        if (pieces.length - 1 != m.getParameterCount() || !allStrings || m.getReturnType() != String.class)
            throw new IllegalStateException("占位符、参数或返回类型不对: " + m);
        return new Call(get != null ? "GET" : "POST", pieces);
    }
}

final class RefundService {                                  // 调用方
    private final PaymentApi payment;
    RefundService(ApiRegistry apis) { this.payment = apis.get(PaymentApi.class); }

    String refund(String orderId) {
        try {
            return payment.refund(orderId);                  // 不要放在数据库事务里
        } catch (UnknownResultException e) {
            try {
                return "待确认: " + payment.status(orderId); // 先查，不重发
            } catch (RuntimeException queryFailed) {
                e.addSuppressed(queryFailed);                // 查单也失败：仍按结果不明抛
                throw e;
            }
        }
    }
}

final class Boot {                                           // 装配：启动时一次
    static RefundService wire(Map<String, String> config, Transport transport) {
        List<Class<?>> scanned = List.of(PaymentApi.class);  // 真实工程里来自扫包或构建期索引
        return new RefundService(new ApiRegistry(scanned, Set.of(PaymentApi.class), config,
                Duration.ofSeconds(3), transport));
    }
}
```

### 边界情况

- 空输入或 null：路径参数为空抛错；地址缺失启动失败。
- 重复：客户端名重复启动失败。同一退款重发，下游要按订单号做幂等。
- 并发：登记完不再改；代理无状态。传输层要线程安全。
- 超时、结果不明：写操作抛 `UnknownResultException`，调用方查单。查单也失败时仍抛 `UnknownResultException`（查单异常挂在它下面），业务里要落一条待核对记录。
- 数量上限：等于接口方法数。
- 长时间运行：改地址要重启。

### 和规格卡不一样的地方

- 规格卡分「收集后按序执行」和「收集后按钥匙查」两种。这里是后一种：按接口类型取客户端，没有级别和次序。**这里照本页**。
- 规格卡不许手写部件清单。规则 3 有一份预期清单，只拿来核对扫描结果，不用它装配。**这里照本页**。
- 规格卡要求能按名字屏蔽。框架和本页都没有；要关掉某个下游，听规格卡加屏蔽名单。
