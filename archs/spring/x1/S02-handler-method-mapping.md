# 注解方法自动进查找表（AbstractHandlerMethodMapping）

[← 返回](README.md) · [规格卡](../../../shapes/S02-registry-match-table.md) · 实例 `Z26-07`，贴合 · [直接看「照着写」](#照着写)

## 什么时候照它写

处理方很多，希望声明写在方法旁边，启动时自动汇总成表，请求按条件查。
业务例子：按「单据类型 + 动作」分派审批处理方法。
什么时候别用：处理方只有几个时，手写一个 `Map` 更清楚。

## 框架固定的流程

只有标了 `@Controller` 的类才会被扫。

<!-- src: spring-webmvc/src/main/java/org/springframework/web/servlet/mvc/method/annotation/RequestMappingHandlerMapping.java:166-168 -->
```java
	protected boolean isHandler(Class<?> beanType) {
		return AnnotatedElementUtils.hasAnnotation(beanType, Controller.class);
	}
```

登记前先查重。同一个映射给了两个方法，启动失败。

<!-- src: spring-webmvc/src/main/java/org/springframework/web/servlet/handler/AbstractHandlerMethodMapping.java:626-635 -->
```java
		private void validateMethodMapping(HandlerMethod handlerMethod, T mapping) {
			MappingRegistration<T> registration = this.registry.get(mapping);
			HandlerMethod existingHandlerMethod = (registration != null ? registration.getHandlerMethod() : null);
			if (existingHandlerMethod != null && !existingHandlerMethod.equals(handlerMethod)) {
				throw new IllegalStateException(
						"Ambiguous mapping. Cannot map '" + handlerMethod.getBean() + "' method \n" +
						handlerMethod + "\nto " + mapping + ": There is already '" +
						existingHandlerMethod.getBean() + "' bean method\n" + existingHandlerMethod + " mapped.");
			}
		}
```

查表：先按固定路径查；**只有一个都没匹配上**才扫全表。

<!-- src: spring-webmvc/src/main/java/org/springframework/web/servlet/handler/AbstractHandlerMethodMapping.java:383-390 -->
```java
		List<Match> matches = new ArrayList<>();
		List<T> directPathMatches = this.mappingRegistry.getMappingsByDirectPath(lookupPath);
		if (directPathMatches != null) {
			addMatchingMappings(directPathMatches, matches, request);
		}
		if (matches.isEmpty()) {
			addMatchingMappings(this.mappingRegistry.getRegistrations().keySet(), matches, request);
		}
```

匹配到多个就排序取第一个；前两名打平就报错（CORS 预检请求走另一支，不做这个检查）。

<!-- src: spring-webmvc/src/main/java/org/springframework/web/servlet/handler/AbstractHandlerMethodMapping.java:393-413 -->
```java
			if (matches.size() > 1) {
				Comparator<Match> comparator = new MatchComparator(getMappingComparator(request));
				matches.sort(comparator);
				bestMatch = matches.get(0);
				if (logger.isTraceEnabled()) {
					logger.trace(matches.size() + " matching mappings: " + matches);
				}
				if (CorsUtils.isPreFlightRequest(request)) {
					if (matches.stream().allMatch(Match::hasCorsConfig)) {
						return PREFLIGHT_AMBIGUOUS_MATCH;
					}
				}
				else {
					Match secondBestMatch = matches.get(1);
					if (comparator.compare(bestMatch, secondBestMatch) == 0) {
						Method m1 = bestMatch.getHandlerMethod().getMethod();
						Method m2 = secondBestMatch.getHandlerMethod().getMethod();
						String uri = request.getRequestURI();
						throw new IllegalStateException(
								"Ambiguous handler methods mapped for '" + uri + "': {" + m1 + ", " + m2 + "}");
					}
```

## 实现者写什么

子类回答「这个方法的键是什么」，类上的声明和方法上的声明在这里合并。没有声明返回 null。

<!-- src: spring-webmvc/src/main/java/org/springframework/web/servlet/mvc/method/annotation/RequestMappingHandlerMapping.java:192-199 -->
```java
		RequestMappingInfo info = createRequestMappingInfo(method);
		if (info != null) {
			RequestMappingInfo typeInfo = createRequestMappingInfo(handlerType);
			if (typeInfo != null) {
				info = typeInfo.combine(info);
			}
			if (info.isEmptyMapping()) {
				info = info.mutate().paths("", "/").options(this.config).build();
```

## 写错了谁来拦

- 两个方法的映射**完全相等**：启动时抛 `Ambiguous mapping`。
- 映射不相等但有重叠、又分不出高低：启动时不拦，请求到了才抛 `Ambiguous handler methods`。
- 解析某个方法的注解出错：启动失败，信息里带类名和方法。
- 忘了 `@Controller`：**静默忽略**，请求时找不到。
- Bean 的类型解析不出来：**静默跳过**整个类。

<!-- src: spring-webmvc/src/main/java/org/springframework/web/servlet/handler/AbstractHandlerMethodMapping.java:240-251 -->
```java
		try {
			beanType = obtainApplicationContext().getType(beanName);
		}
		catch (Throwable ex) {
			// An unresolvable bean type, probably from a lazy bean - let's ignore it.
			if (logger.isTraceEnabled()) {
				logger.trace("Could not resolve type for bean '" + beanName + "'", ex);
			}
		}
		if (beanType != null && isHandler(beanType)) {
			detectHandlerMethods(beanName);
		}
```

## 照着写

### 规则

1. 键用值对象（`record` 或枚举组合），重复键在启动时抛错，信息写出两个方法。检查：两个方法标同一个键，启动失败。
2. 启动末尾按精确键核对应支持的键都登记了，有通配兜着不算数。检查：注释掉审批通过方法上的注解，启动失败。
3. 扫描时发现签名不对、或交来的对象一个标注都没有，让启动失败，不跳过。检查：有这两种错法的测试。
4. 通配和精确并存时，优先级写死在查找函数里（先精确后通配），不按扫描顺序。检查：打乱对象清单的顺序，结果不变。
5. 查不到抛错，带上键。检查：传没登记的组合，得到异常。
6. 有重叠的映射要写请求级测试。（不在骨架里）
7. 先找到处理方法，再改单据状态。检查：查不到时单据没变。

单据类型、动作是封闭的一组，别处的流程和表结构也认得它们，所以用枚举。

### 骨架

示意，已编译，未运行（Java 21）。

<!-- skel -->
```java
import java.lang.annotation.*;
import java.lang.invoke.*;
import java.lang.reflect.*;
import java.util.*;

enum DocType { PURCHASE, RETURN }
enum Action { APPROVE, REJECT, ANY }        // ANY：这类单据其余动作

@Retention(RetentionPolicy.RUNTIME) @Target(ElementType.METHOD)
@interface Handles { DocType type(); Action action(); }

record Key(DocType type, Action action) {}     // 规则 1：值对象做键
record Doc(String id, DocType type) {}

final class Dispatcher {
    private record Target(Object bean, Method method, MethodHandle call) {}
    private final Map<Key, Target> table = new HashMap<>();

    Dispatcher(List<Object> beans, Set<Key> required) {
        for (Object bean : beans) {
            int found = 0;
            for (Method m : bean.getClass().getDeclaredMethods()) {
                Handles h = m.getAnnotation(Handles.class);
                if (h == null) continue;
                found++;
                // 规则 3：签名不对直接抛
                if (!Arrays.equals(m.getParameterTypes(), new Class<?>[] {Doc.class}) || m.getReturnType() != String.class)
                    throw new IllegalStateException("签名应为 String f(Doc): " + m);
                register(new Key(h.type(), h.action()), bean, m);
            }
            // 规则 3：交来却一个都没标，多半是忘了写注解
            if (found == 0) throw new IllegalStateException("没有处理方法 " + bean.getClass());
        }
        // 规则 2：核对应支持的键
        for (Key k : required)
            if (!table.containsKey(k)) throw new IllegalStateException("没登记 " + k);
    }

    private void register(Key key, Object bean, Method m) {
        try {
            m.setAccessible(true);
            Target now = new Target(bean, m, MethodHandles.lookup().unreflect(m).bindTo(bean));
            Target old = table.putIfAbsent(key, now);
            // 规则 1：报出两个方法
            if (old != null) throw new IllegalStateException("键重复 " + key + ": " + old.method() + " / " + m);
        } catch (IllegalAccessException e) {
            throw new IllegalStateException("取不到方法 " + m, e);   // 规则 3：不吞
        }
    }

    private Target find(DocType type, Action action) {
        // 规则 4：先精确，后通配
        Target t = table.get(new Key(type, action));
        return t != null ? t : table.get(new Key(type, Action.ANY));
    }

    MethodHandle require(DocType type, Action action) {
        // ANY 只用来登记，调用方不许拿它当动作
        if (action == Action.ANY) throw new IllegalArgumentException("ANY 不是可执行的动作");
        Target t = find(type, action);
        // 规则 5：查不到报错
        if (t == null) throw new IllegalArgumentException("无处理方法 " + type + "/" + action);
        return t.call();
    }
}

interface DocStore { void saveResult(String docId, String result); }

final class ApprovalService {
    private final Dispatcher dispatcher;
    private final DocStore store;
    ApprovalService(Dispatcher dispatcher, DocStore store) { this.dispatcher = dispatcher; this.store = store; }

    void act(Doc doc, Action action) throws Throwable {
        MethodHandle handler = dispatcher.require(doc.type(), action);   // 规则 7：先找到
        String result = (String) handler.invoke(doc);
        store.saveResult(doc.id(), result);                              // 规则 7：后改状态
    }
}

final class PurchaseHandlers {
    @Handles(type = DocType.PURCHASE, action = Action.APPROVE)
    String approve(Doc d) { return "已下单 " + d.id(); }

    @Handles(type = DocType.PURCHASE, action = Action.ANY)
    String other(Doc d) { return "退回采购员 " + d.id(); }
}

final class Wiring {
    static ApprovalService approvals(DocStore store) {
        Set<Key> required = Set.of(new Key(DocType.PURCHASE, Action.APPROVE), new Key(DocType.PURCHASE, Action.ANY));
        return new ApprovalService(new Dispatcher(List.of(new PurchaseHandlers()), required), store);
    }
}
```

### 边界情况

- 空输入或 null：`type` 或 `action` 为 null 查不到，抛错。外部字符串转枚举在进来处做，转不成就拒绝。
- 重复或重入：重复键启动时抛。同一单据点两次审批，骨架没有处理，业务里要按单据当前状态做条件更新。
- 并发：表在构造里填完后只读。处理对象是共享的，不要在字段里放单据数据。
- 失败或结果不明：处理方法抛错时不保存结果。方法里调了外部系统又超时，结果不明，骨架没有处理。
- 数量或时间上限：不涉及：方法数量由代码决定。
- 长时间运行：不涉及：启动后不增删。
- 代理过的对象：`getDeclaredMethods` 只看本类，父类和代理类上的标注看不到，规则 3 会报出「没有处理方法」。

### 和规格卡不一样的地方

- 框架的键是一组条件，查表要按具体度排序、打平报错。条件真有多个维度时照上面框架流程；只有两个枚举时照骨架，两层查找就够。
- 登记由引擎扫描完成，不由实现者发起。业务代码照本页，但交给扫描器的对象清单要明写，漏了能报错。
- 框架对忘标 `@Controller` 的类静默忽略。业务代码听规格卡：启动时核对（规则 2、3）。
