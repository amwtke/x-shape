# 请求结束时归还（AbstractRequestAttributes）

[← 返回](README.md) · [规格卡](../../../shapes/S09-scoped-resource.md) · 实例 `Z25-01`，部分（缺反序、缺失败隔离） · [直接看「照着写」](#照着写)

## 什么时候照它写

处理一次请求的过程中随用随拿（临时文件、预占名额、锁），拿几个事先不知道，请求结束时统一还。
业务例子：一次下单请求里按商品逐个预占库存锁，请求结束时全部释放。
别用：有严格的归还先后，或归还很可能失败时，不要照抄这个类，用下面修过的骨架。

## 框架固定的流程

结束时三件事：跑回调，回写会话属性，标记请求不再活跃。

<!-- src: spring-web/src/main/java/org/springframework/web/context/request/AbstractRequestAttributes.java:35-39 -->
```java
public void requestCompleted() {
	executeRequestDestructionCallbacks();
	updateAccessedSessionAttributes();
	this.requestActive = false;
}
```

回调按名字存进 `LinkedHashMap`，执行时按登记顺序顺次跑，没有 try。

<!-- src: spring-web/src/main/java/org/springframework/web/context/request/AbstractRequestAttributes.java:57-59 -->
```java
synchronized (this.requestDestructionCallbacks) {
	this.requestDestructionCallbacks.put(name, callback);
}
```

<!-- src: spring-web/src/main/java/org/springframework/web/context/request/AbstractRequestAttributes.java:77-84 -->
```java
private void executeRequestDestructionCallbacks() {
	synchronized (this.requestDestructionCallbacks) {
		for (Runnable runnable : this.requestDestructionCallbacks.values()) {
			runnable.run();
		}
		this.requestDestructionCallbacks.clear();
	}
}
```

结束信号由过滤器在 `finally` 里发出，所以请求处理抛错也会归还。

<!-- src: spring-web/src/main/java/org/springframework/web/filter/RequestContextFilter.java:88-97 -->
```java
try {
	filterChain.doFilter(request, response);
}
finally {
	resetContextHolders();
	if (logger.isTraceEnabled()) {
		logger.trace("Cleared thread-bound request context: " + request);
	}
	attributes.requestCompleted();
}
```

## 实现者写什么

作用域把登记转给当前请求；请求对象再按请求级或会话级分开。

<!-- src: spring-web/src/main/java/org/springframework/web/context/request/AbstractRequestAttributesScope.java:63-66 -->
```java
public void registerDestructionCallback(String name, Runnable callback) {
	RequestAttributes attributes = RequestContextHolder.currentRequestAttributes();
	attributes.registerDestructionCallback(name, callback, getScope());
}
```

<!-- src: spring-web/src/main/java/org/springframework/web/context/request/ServletRequestAttributes.java:220-227 -->
```java
public void registerDestructionCallback(String name, Runnable callback, int scope) {
	if (scope == SCOPE_REQUEST) {
		registerRequestDestructionCallback(name, callback);
	}
	else {
		registerSessionDestructionCallback(name, callback);
	}
}
```

## 写错了谁来拦

请求结束后再读（`getAttribute`）、写（`setAttribute`）请求属性会抛 `IllegalStateException`；`removeAttribute` 静默什么都不做。对回调本身只查非空。

框架的坑：

- **顺序**：先登记的先还，和获取顺序相同。后拿的依赖先拿的时，会先把底下的撤掉。
- **隔离**：一个回调抛错，后面的回调全部不执行，清空语句和会话回写也一并跳过。回调是在 `finally` 里跑的，它抛的错还会顶掉请求处理原来的异常。
- 同名再登记会静默覆盖，前一个永远不执行。
- 请求级的 `removeAttribute` 只撤销回调，不执行它。自己移除就要自己归还。
- 过滤器先清掉线程上的请求上下文，再跑回调（上面 92、96 行）。回调里别去取「当前请求」：要么取不到，要么是外层另绑的那一份。
- 异步请求：处理线程从过滤链一返回就跑回调，不等异步结果写完。

## 照着写

### 规则

1. 拿资源和登记归还是同一个方法。检查：资源种类的归还函数只出现在 `acquire` 的实参里。
2. 归还按登记的反序。检查：拿 A、B，归还顺序是 B、A。
3. 每个归还单独 `try`，失败交给补偿处，接着还其余的。检查：让中间一个抛错，其余仍执行。
4. 重名登记直接报错，不覆盖。检查：同名第二次抛错，第一个仍会归还。
5. 成功后要留下的资源显式 `keep`。检查：正常返回但没 `keep` 时，资源照样归还。
6. 作用域关了以后再登记直接报错，重复关闭无害。检查：关两次，归还各一次。
7. 归还动作只用登记时拿到的值，不去读「当前请求」这类上下文。检查：在请求线程之外调 `close` 也能归还。
8. 比请求活得长的资源（租户配额、长连接）不挂在请求作用域上（不在骨架里）。

### 骨架

示意，已编译，未运行（Java 21）。

<!-- skel -->
```java
import java.util.*;
import java.util.function.*;

final class RequestScope implements AutoCloseable {
    private final LinkedHashMap<String, Runnable> releases = new LinkedHashMap<>();
    private final Set<String> names = new HashSet<>();
    private final BiConsumer<String, Throwable> compensation;
    private boolean closed;

    RequestScope(BiConsumer<String, Throwable> compensation) {
        this.compensation = Objects.requireNonNull(compensation);
    }
    // 规则 1：拿和登记是一个动作
    synchronized <T> T acquire(String name, Supplier<T> take, Consumer<T> giveBack) {
        // 规则 6：关了以后不能再拿
        if (closed) throw new IllegalStateException("作用域已关: " + name);
        Objects.requireNonNull(giveBack, "giveBack");
        // 规则 4：重名报错，在拿资源之前查
        if (names.contains(name)) throw new IllegalStateException("重名: " + name);
        T r = Objects.requireNonNull(take.get(), name);
        names.add(name);
        // 规则 7：闭包只抓住拿到的值
        releases.put(name, () -> giveBack.accept(r));
        return r;
    }
    // 规则 5：成功路径显式交出
    synchronized void keep(String name) {
        if (closed || releases.remove(name) == null) throw new IllegalStateException("没有可交出的: " + name);
    }
    @Override
    public synchronized void close() {
        closed = true;
        List<String> order = new ArrayList<>(releases.keySet());
        // 规则 2：反序
        Collections.reverse(order);
        for (String name : order) {
            Runnable release = releases.remove(name);
            // 规则 3：逐个 try
            try { release.run(); }
            catch (Throwable e) { report(name, e); }
        }
    }
    private void report(String name, Throwable cause) {
        // 规则 3：补偿处自己抛错，也要接着还其余的
        try { compensation.accept(name, cause); }
        catch (Throwable e) { System.getLogger("scope").log(System.Logger.Level.ERROR, "补偿记录失败 " + name, cause); }
    }
}

interface Stock {
    String reserve(String sku, int quantity);   // 返回预占单号；不够时抛异常
    void cancel(String reservationId);
}
interface Orders { String save(String requestId, Map<String, Integer> lines); }

final class PlaceOrderService {
    private final Stock stock;
    private final Orders orders;
    private final BiConsumer<String, Throwable> compensation;
    PlaceOrderService(Stock stock, Orders orders, BiConsumer<String, Throwable> compensation) {
        this.stock = stock;
        this.orders = orders;
        this.compensation = compensation;
    }
    String place(String requestId, Map<String, Integer> lines) {
        // 不用 containsKey(null)：Map.of 这类不可变表会直接抛 NPE
        if (requestId == null || lines == null || lines.isEmpty() || lines.size() > 200
                || lines.keySet().stream().anyMatch(Objects::isNull)
                || lines.values().stream().anyMatch(q -> q == null || q <= 0)) {
            throw new IllegalArgumentException("订单内容不对");
        }
        try (RequestScope scope = new RequestScope(compensation)) {
            for (var line : lines.entrySet()) {
                scope.acquire("stock:" + line.getKey(),
                        () -> stock.reserve(line.getKey(), line.getValue()), stock::cancel);
            }
            String orderId = orders.save(requestId, lines);
            lines.keySet().forEach(sku -> scope.keep("stock:" + sku));
            return orderId;
        }
    }
}

final class Assembly {
    static PlaceOrderService wire(Stock stock, Orders orders) {
        return new PlaceOrderService(stock, orders,
                (name, e) -> System.getLogger("order").log(System.Logger.Level.ERROR, "归还失败，需补偿 " + name, e));
    }
}
```

### 边界情况

- 空输入或 null：订单内容在拿任何资源前检查；`take` 返回 null 抛错。
- 重复或重入：同一作用域内同名抛错。同一 `requestId` 重复下单骨架没有处理，业务里要在 `orders.save` 上做唯一约束。
- 并发：方法加了锁，一个作用域一般只给一个请求用；`take` 很慢时会挡住同一作用域的其他线程。
- 失败或超时后结果不明：`reserve` 超时时拿不到单号，归还不了，要靠库存侧预占过期。`orders.save` 超时但实际成功时，库存会被撤掉，业务里要按 `requestId` 核对。
- 数量或时间上限：订单行最多 200。
- 长时间运行：进程中途没了登记就丢了，占在外面的预占要有期限。

### 和规格卡不一样的地方

- 框架按登记顺序归还，规格卡要求反序。听规格卡。
- 框架一个归还抛错会打断其余的，规格卡要求记下并继续。听规格卡。
- 框架同名登记静默覆盖、没有「交出」。听规格卡：报错，成功时显式 `keep`。
