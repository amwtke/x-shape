# 请求结束时归还（AbstractRequestAttributes）

[← 返回](README.md) · [规格卡](../../../shapes/S09-scoped-resource.md) · 实例 `Z25-01`，部分（缺反序、缺失败隔离）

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

请求结束后再读（`getAttribute`）、写（`setAttribute`）请求属性会抛 `IllegalStateException`；`removeAttribute` 静默什么都不做。对回调本身没有任何检查。

框架的坑：

- **顺序**：先登记的先还，和获取顺序相同。后拿的依赖先拿的时，会先把底下的撤掉。
- **隔离**：一个回调抛错，后面的回调全部不执行，清空语句和会话回写也一并跳过。
- 同名再登记会静默覆盖，前一个永远不执行。
- 请求级的 `removeAttribute` 只撤销回调，不执行它。自己移除就要自己归还。

## 照着写

规则：

1. 拿到资源和登记归还是同一个方法。
2. 归还按登记的反序。
3. 每个回调单独 try，失败记下来，接着还其余的。
4. 重名登记直接报错。
5. 回调里要能重复执行而无害；关闭之后再登记直接报错。

示意，已编译，未运行（Java）：

```text
final class RequestScope implements AutoCloseable {
    private final Deque<Map.Entry<String, Runnable>> releases = new ArrayDeque<>();
    private final Set<String> names = new HashSet<>();
    private boolean closed;

    synchronized <T> T acquire(String name, Supplier<T> take, Consumer<T> giveBack) {
        if (closed || names.contains(name)) {
            throw new IllegalStateException("作用域已关或重名: " + name);
        }
        T r = take.get();
        names.add(name);
        releases.push(Map.entry(name, () -> giveBack.accept(r)));
        return r;
    }

    @Override
    public synchronized void close() {
        closed = true;
        List<String> failed = new ArrayList<>();
        while (!releases.isEmpty()) {
            var e = releases.pop();
            try { e.getValue().run(); }
            catch (Throwable ex) { failed.add(e.getKey() + ": " + ex); }
        }
        if (!failed.isEmpty()) {
            System.err.println("归还失败，需补偿: " + failed);
        }
    }
}
```

和规格卡不一样的地方：

- 释放顺序是登记顺序，规格卡要求反序。
- 一个释放失败会打断其余释放，规格卡「落地时要定的事」要求记下并继续。
- 按名字登记，可撤销登记；不是纯追加的链。
