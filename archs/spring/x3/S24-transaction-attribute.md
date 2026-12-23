# 每个方法的事务参数写成声明数据（TransactionAttributeSource）

[← 返回](README.md) · [规格卡](../../../shapes/S24-operation-table.md) · 实例 [`Z16-07`](cases/Z16-07.md)，部分 · [直接看「照着写」](#照着写)

## 什么时候照它写

很多操作要同一种横切处理，只是参数不同。参数声明在操作旁边或集中一处，由一个拦截器执行。
业务例子：下单用新事务、超时 5 秒；查订单只读；审批通过走另一个事务管理器。
别什么时候用：要做权限、参数校验、分发这一整套时，需要一张真正的操作表，这里只管事务一项。

## 框架固定的流程

注解这类来源按固定次序找，先找到的整条算数，不合并：目标方法、声明它的类、接口方法、接口。按方法名配置的两种表（`NameMatch`、`MethodMap`）不走这个次序。

<!-- src: spring-tx/src/main/java/org/springframework/transaction/interceptor/AbstractFallbackTransactionAttributeSource.java:162-189 -->
```java
Method specificMethod = AopUtils.getMostSpecificMethod(method, targetClass);

// First try is the method in the target class.
TransactionAttribute txAttr = findTransactionAttribute(specificMethod);
if (txAttr != null) {
	return txAttr;
}

// Second try is the transaction attribute on the target class.
txAttr = findTransactionAttribute(specificMethod.getDeclaringClass());
if (txAttr != null && ClassUtils.isUserLevelMethod(method)) {
	return txAttr;
}

if (specificMethod != method) {
	// Fallback is to look at the original method.
	txAttr = findTransactionAttribute(method);
	if (txAttr != null) {
		return txAttr;
	}
	// Last fallback is the class of the original method.
	txAttr = findTransactionAttribute(method.getDeclaringClass());
	if (txAttr != null && ClassUtils.isUserLevelMethod(method)) {
		return txAttr;
	}
}

return null;
```

查到的属性按方法加类缓存。「没有」只在取属性那条路（`getTransactionAttribute`）缓存，代理判断用的 `hasTransactionAttribute` 不缓存它。同一张表还决定要不要代理：

<!-- src: spring-tx/src/main/java/org/springframework/transaction/interceptor/TransactionAttributeSourcePointcut.java:43-46 -->
```java
public boolean matches(Method method, Class<?> targetClass) {
	return (this.transactionAttributeSource == null ||
			this.transactionAttributeSource.hasTransactionAttribute(method, targetClass));
}
```

## 实现者写什么

写 `@Transactional`。解析器把它翻成一行属性：

<!-- src: spring-tx/src/main/java/org/springframework/transaction/annotation/SpringTransactionAnnotationParser.java:62-75 -->
```java
Propagation propagation = attributes.getEnum("propagation");
rbta.setPropagationBehavior(propagation.value());
Isolation isolation = attributes.getEnum("isolation");
rbta.setIsolationLevel(isolation.value());

rbta.setTimeout(attributes.getNumber("timeout").intValue());
String timeoutString = attributes.getString("timeoutString");
Assert.isTrue(!StringUtils.hasText(timeoutString) || rbta.getTimeout() < 0,
		"Specify 'timeout' or 'timeoutString', not both");
rbta.setTimeoutString(timeoutString);

rbta.setReadOnly(attributes.getBoolean("readOnly"));
rbta.setQualifier(attributes.getString("value"));
rbta.setLabels(Set.of(attributes.getStringArray("label")));
```

也可以按方法名集中写。多个模式命中时取最长的那个：

<!-- src: spring-tx/src/main/java/org/springframework/transaction/interceptor/NameMatchTransactionAttributeSource.java:119-135 -->
```java
// Look for direct name match.
String methodName = method.getName();
TransactionAttribute attr = this.nameMap.get(methodName);

if (attr == null) {
	// Look for most specific name match.
	String bestNameMatch = null;
	for (String mappedName : this.nameMap.keySet()) {
		if (isMatch(methodName, mappedName) &&
				(bestNameMatch == null || bestNameMatch.length() <= mappedName.length())) {
			attr = this.nameMap.get(mappedName);
			bestNameMatch = mappedName;
		}
	}
}

return attr;
```

## 写错了谁来拦

`timeout` 和 `timeoutString` 同时给，解析时抛错（上面第 69-70 行）。`timeoutString` 不是整数也抛错。类型错误由编译器拦。

拦不住的几种：

- 漏标：找不到属性就没有事务，不报错。
- 类注解看的是**声明该方法的类**（第 171 行）。在子类上标注，不覆盖从父类继承且没重写的方法。
- 方法上的注解整条替换类上的。类上写了 `readOnly`，方法上再标一个空注解，只读就没了。
- 按名字配置时，名字模式写错就静默不匹配；两个同样长的模式都命中，取哪个看 `HashMap` 遍历次序。
- 代理模式下，同一对象内部直接调用不经过代理，属性不生效（`EnableTransactionManagement` 类注释）。
- 注解方式默认只认 `public`；用 `@EnableTransactionManagement` 装配时放开了这一限制（`new AnnotationTransactionAttributeSource(false)`）；私有方法代理照样拦不到（推断）。

## 照着写

### 规则

1. 每个操作恰好一行；启动时遍历操作枚举，缺行、重复行、缺处理函数都失败。不要事务的也显式写 `NONE`。检查：删一行，启动报错。
2. 只按操作枚举查表，不靠方法名模式、继承、类级默认去猜（框架里漏标就静默没有事务）。检查：入口里只有一次按键取行，取不到就拒绝。
3. 一行写全所有列，整条生效，不把两处声明拼起来（框架里方法上的空注解会顶掉类上的只读）。检查：行类型没有默认构造。
4. 行里的值启动时校验：超时大于 0、事务管理器名存在、`NONE` 不能标只读、写操作必须有事务且不能只读。检查：写一个坏行，启动报错。
5. 事务只在这一个入口开。处理函数拿不到入口和事务管理器；要另一套参数就登记另一个操作（框架里同一对象内部调用不走代理，参数不生效）。检查：处理函数签名里没有这两样。
6. 写操作必须带请求号，去重记录和业务数据在同一个事务里写。检查：同一请求号调两次，处理函数只执行一次。
7. 提交结果不明时不换请求号重试，回给调用方「处理中」，用原请求号再来。检查：调用方对这个异常有单独分支。

### 骨架

示意，已编译，未运行（Java 21）。

<!-- skel -->
```java
import java.util.*;
import java.util.function.*;

enum Op { PLACE_ORDER, QUERY_ORDER, APPROVE_ORDER }
enum TxMode { NONE, REQUIRED, REQUIRES_NEW }

// 规则 3：每一列都必须写出来
record TxRow(Op op, boolean writes, TxMode mode, boolean readOnly, int timeoutSec, String manager) {
    TxRow {
        Objects.requireNonNull(op);
        Objects.requireNonNull(mode);
        // 规则 4：行内自相矛盾的直接拒绝
        if (timeoutSec <= 0) throw new IllegalStateException("超时必须大于 0: " + op);
        if (mode == TxMode.NONE && readOnly) throw new IllegalStateException("没有事务却标只读: " + op);
        if (writes && (mode == TxMode.NONE || readOnly))
            throw new IllegalStateException("写操作要有可写的事务: " + op);
    }
}
record OrderRequest(String orderId, String requestId) {
    OrderRequest {
        if (orderId == null || orderId.isBlank()) throw new IllegalArgumentException("缺少订单号");
    }
}
class CommitUnknownException extends RuntimeException {}

interface TxManager {
    // 实现要求：work 抛异常就回滚；提交时断线抛 CommitUnknownException
    <T> T execute(TxMode mode, boolean readOnly, int timeoutSec, Supplier<T> work);
}
interface DoneRequests {   // 表上对 (op, requestId) 建唯一约束，并发重复时后写的回滚
    Optional<String> find(Op op, String requestId);
    void save(Op op, String requestId, String result);
}
// 规则 5：处理函数只拿到请求
interface Handler extends Function<OrderRequest, String> {}

final class OrderOps {
    private final Map<Op, TxRow> rows = new EnumMap<>(Op.class);
    private final Map<Op, Handler> handlers;
    private final Map<String, TxManager> managers;
    private final DoneRequests done;

    OrderOps(List<TxRow> list, Map<Op, Handler> handlers, Map<String, TxManager> managers, DoneRequests done) {
        // 规则 1：重复行、缺行、缺处理函数都在启动时失败
        for (TxRow r : list)
            if (rows.put(r.op(), r) != null) throw new IllegalStateException("重复行: " + r.op());
        for (Op op : Op.values())
            if (!rows.containsKey(op) || !handlers.containsKey(op))
                throw new IllegalStateException("缺行或缺处理函数: " + op);
        // 规则 4：引用的管理器必须存在
        for (TxRow r : rows.values())
            if (!managers.containsKey(r.manager())) throw new IllegalStateException("没有管理器: " + r.manager());
        this.handlers = Map.copyOf(handlers);
        this.managers = Map.copyOf(managers);
        this.done = done;
    }

    String dispatch(Op op, OrderRequest req) {
        // 规则 2：只按键取行
        TxRow row = rows.get(Objects.requireNonNull(op, "未知操作"));
        Handler h = handlers.get(op);
        if (row.mode() == TxMode.NONE) return h.apply(req);
        // 规则 5：全系统只有这里开事务
        return managers.get(row.manager()).execute(row.mode(), row.readOnly(), row.timeoutSec(), () -> {
            if (!row.writes()) return h.apply(req);
            // 规则 6：查重、执行、记账在同一个事务里
            if (req.requestId() == null || req.requestId().isBlank())
                throw new IllegalArgumentException("写操作缺少请求号");
            Optional<String> old = done.find(op, req.requestId());
            if (old.isPresent()) return old.get();
            String result = h.apply(req);
            done.save(op, req.requestId(), result);
            return result;
        });
    }
}

final class Wiring {   // 装配：清单全在这里
    static OrderOps build(TxManager main, TxManager approval, DoneRequests done, Map<Op, Handler> handlers) {
        return new OrderOps(List.of(
                new TxRow(Op.PLACE_ORDER, true, TxMode.REQUIRES_NEW, false, 5, "main"),
                new TxRow(Op.QUERY_ORDER, false, TxMode.REQUIRED, true, 2, "main"),
                new TxRow(Op.APPROVE_ORDER, true, TxMode.REQUIRED, false, 10, "approval")),
            handlers, Map.of("main", main, "approval", approval), done);
    }
}

final class OrderController {   // 调用方
    private final OrderOps ops;
    OrderController(OrderOps ops) { this.ops = ops; }

    String approve(String orderId, String requestId) {
        try {
            return ops.dispatch(Op.APPROVE_ORDER, new OrderRequest(orderId, requestId));
        } catch (CommitUnknownException e) {
            // 规则 7：不换请求号，让调用方带原号重试
            return "处理中，请用同一请求号重试: " + requestId;
        }
    }
}
```

### 边界情况

- 空输入或 null：订单号空在请求构造时拒绝；写操作请求号空在事务里拒绝；操作为 null 拒绝。
- 重复或重入：同一请求号返回上次结果。去重键是操作加请求号，不含调用方：多个调用方可能撞号时，键里要加调用方身份，骨架没有处理。同一请求号换了订单号，骨架没有处理，业务里要比对请求内容。
- 并发：表启动后只读。两个相同请求同时到，靠唯一约束让一个回滚；回滚的那个会收到异常，业务里要让它重查一次。
- 失败或超时后结果不明：提交断线回「处理中」。超时能否真的中断正在跑的 SQL，取决于 `TxManager` 实现。
- 数量或时间上限：超时写在行里。去重记录的保留期骨架没有处理，要定清理周期，且长过客户端最长重试时间。
- 长时间运行：超过几十秒的操作不要放在一个事务里，改异步。

### 和规格卡不一样的地方

- 这页只把事务参数做成表。需求里接口清单带权限、幂等、审计、限流里任意两项，**听规格卡**：一张全系统操作表，一行带全部属性，处理函数里不写这些。
- 框架里「没有行」就照常执行、不报错。**听规格卡**：未知操作统一拒绝，启动时查齐。
- 框架允许注解分散在各方法上按需查找。横切参数只有事务一项、且团队已经用 Spring 时，**这里照本页**的框架做法直接写 `@Transactional`，理由是只管一项时够不上规格卡的选用条件（带权限、幂等、审计、限流里任意两项）。这时规则 1 至 4 换成启动扫描或架构测试查漏标，规则 5 变成「不在同一对象内部调用」，规则 6、7 照旧要自己写。其他情况听规格卡。
