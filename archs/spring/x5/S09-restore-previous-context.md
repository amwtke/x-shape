# 临时换身份或上下文做完换回（FrameworkServlet）

[← 返回](README.md) · [规格卡](../../../shapes/S09-scoped-resource.md) · 实例 [`Z28-08`](cases/Z28-08.md)，部分 · [`Z16-03`](cases/Z16-03.md)，部分 · [`Z29-24`](cases/Z29-24.md)，部分 · [直接看「照着写」](#照着写)

## 什么时候照它写

要让一段代码在另一套「当前值」下运行：当前租户、当前操作人、语言、只读标记。跑完必须变回进来之前的样子。
业务例子：夜间结算任务逐个租户跑订单结算，每个租户临时切成自己的身份。
别用：值能当参数传下去就传参。要还的是连接或锁，改看[借来当场就还](S09-template-borrow-return.md)。

## 框架固定的流程

先记下旧值，再装新值。

<!-- src: spring-webmvc/src/main/java/org/springframework/web/servlet/FrameworkServlet.java:978-987 -->
```java
LocaleContext previousLocaleContext = LocaleContextHolder.getLocaleContext();
LocaleContext localeContext = buildLocaleContext(request);

RequestAttributes previousAttributes = RequestContextHolder.getRequestAttributes();
ServletRequestAttributes requestAttributes = buildRequestAttributes(request, response, previousAttributes);

WebAsyncManager asyncManager = WebAsyncUtils.getAsyncManager(request);
asyncManager.registerCallableInterceptor(FrameworkServlet.class.getName(), new RequestBindingInterceptor());

initContextHolders(request, localeContext, requestAttributes);
```

`finally` 里调的还原方法把旧值写回去。旧值是 null 时，持有类会清掉线程变量。

<!-- src: spring-webmvc/src/main/java/org/springframework/web/servlet/FrameworkServlet.java:1055-1060 -->
```java
private void resetContextHolders(HttpServletRequest request,
		@Nullable LocaleContext prevLocaleContext, @Nullable RequestAttributes previousAttributes) {

	LocaleContextHolder.setLocaleContext(prevLocaleContext, this.threadContextInheritable);
	RequestContextHolder.setRequestAttributes(previousAttributes, this.threadContextInheritable);
}
```

事务挂起是同一个思路：收起几样东西。收起同步回调之后 `doSuspend` 失败，就把它们装回去；某个回调自己的 `suspend` 抛错则没人装回去。

<!-- src: spring-tx/src/main/java/org/springframework/transaction/support/AbstractPlatformTransactionManager.java:622-626 -->
```java
catch (RuntimeException | Error ex) {
	// doSuspend failed - original transaction is still active...
	doResumeSynchronization(suspendedSynchronizations);
	throw ex;
}
```

## 实现者写什么

这几处换和还原没有统一的登记清单，每处自己成对写。表达式求值的做法：进节点压栈，`finally` 里弹栈。

<!-- src: spring-expression/src/main/java/org/springframework/expression/spel/ast/Projection.java:129-141 -->
```java
	state.pushActiveContextObject(new TypedValue(element));
	state.enterScope();
	Object value = this.children[0].getValueInternal(state).getValue();
	if (value != null && operandIsArray) {
		arrayElementType = determineCommonType(arrayElementType, value.getClass());
	}
	state.trackOperation();
	result.add(value);
}
finally {
	state.exitScope();
	state.popActiveContextObject();
}
```

## 写错了谁来拦

没有东西拦漏还原和还错。框架里能看到三种写坏的样子：

- **清掉而不是还原**：`SchedulerFactoryBean.java:613-626` 在 `finally` 里直接 `remove`，嵌套时外层的值会丢。`RequestContextFilter.java:108-111` 也是清空。
- **异常路径不还原**：`NestedPathTag` 只在 `doEndTag` 里写回旧值，`doFinally` 只清自己的字段。

<!-- src: spring-webmvc/src/main/java/org/springframework/web/servlet/tags/NestedPathTag.java:106-115 -->
```java
@Override
public int doEndTag() {
	if (this.previousNestedPath != null) {
		// Expose previous nestedPath value.
		this.pageContext.setAttribute(NESTED_PATH_VARIABLE_NAME, this.previousNestedPath, PageContext.REQUEST_SCOPE);
	}
	else {
		// Remove exposed nestedPath value.
		this.pageContext.removeAttribute(NESTED_PATH_VARIABLE_NAME, PageContext.REQUEST_SCOPE);
	}
```

- **换了线程默认就没了**：值挂在线程上，异步任务要另外带过去（`FrameworkServlet` 为 `Callable` 单独注册了拦截器重新绑定；线程池可以自己配 `ContextPropagatingTaskDecorator`）。

## 照着写

### 规则

1. 换和还原写在同一个方法里，业务只传回调。检查：`set`、`clear` 只出现在切换器里。
2. 还原成进来之前的值；原来没有值才清除。检查：嵌套两层后，外层读到的还是外层的值。
3. 改之前先记下原值，还原放 `finally`。检查：回调抛异常后读到原值。
4. 换了几样就按反序还几样，换到一半失败，已经换的也还。检查：让第二项 `set` 抛错，第一项读到原值。
5. 一项还原失败不挡其余项，也不盖掉业务异常。检查：注入还原失败。
6. 依赖当前值的惰性结果不许带出去。检查：返回 `Stream`、`Future` 时抛错。
7. 丢给别的线程的任务要显式包装：提交时拍快照，执行时装上，跑完还原那个线程原来的值。检查：任务里读到提交时的租户，之后线程池线程是干净的。
8. 能换哪些项在装配时登记，重名报错；读不到必需的值直接抛错，不给默认值。检查：没切租户就查订单会失败。

### 骨架

示意，已编译，未运行（Java 21）。

<!-- skel -->
```java
import java.util.*;
import java.util.concurrent.*;
import java.util.function.*;
import java.util.stream.BaseStream;

final class Slot<V> {
    final String name;
    private final ThreadLocal<V> value = new ThreadLocal<>();
    Slot(String name) { this.name = name; }
    V get() { return value.get(); }
    V require() {
        V v = value.get();
        // 规则 8：读不到就抛错
        if (v == null) throw new IllegalStateException("当前没有设置 " + name);
        return v;
    }
    void set(V v) { if (v == null) value.remove(); else value.set(v); }
}

record Change<V>(Slot<V> slot, V value) {
    static <V> Change<V> capture(Slot<V> slot) { return new Change<>(slot, slot.get()); }
    Runnable undo() {
        V old = slot.get();
        // 规则 2：写回原值，原值为 null 时 set 会清除
        return () -> slot.set(old);
    }
    void apply() { slot.set(value); }
}

final class ContextSwitcher {
    private final List<Slot<?>> slots;
    ContextSwitcher(List<Slot<?>> slots) {
        // 规则 8：装配时查重名
        if (slots.stream().map(s -> s.name).distinct().count() != slots.size()) {
            throw new IllegalStateException("上下文项重名");
        }
        this.slots = List.copyOf(slots);
    }
    // 规则 1：换和还原都在这里
    <T> T call(List<Change<?>> changes, Supplier<T> work) {
        for (Change<?> c : changes) if (!slots.contains(c.slot())) throw new IllegalArgumentException("没登记的项: " + c.slot().name);
        Deque<Runnable> undo = new ArrayDeque<>();
        Throwable primary = null;
        try {
            for (Change<?> c : changes) {
                // 规则 3：先记原值再改
                undo.push(c.undo());
                c.apply();
            }
            T result = work.get();
            // 规则 6：不带出惰性结果
            if (result instanceof BaseStream || result instanceof Future || result instanceof CompletionStage) {
                throw new IllegalStateException("不能把惰性结果带出上下文");
            }
            return result;
        } catch (Throwable e) {
            primary = e;
            throw e;
        } finally {
            // 规则 3：finally 里还原
            restore(undo, primary);
        }
    }
    private void restore(Deque<Runnable> undo, Throwable primary) {
        Throwable failed = null;
        // 规则 4：按反序还
        while (!undo.isEmpty()) {
            try { undo.pop().run(); }
            // 规则 5：记下，接着还下一项
            catch (Throwable e) { if (failed == null) failed = e; else failed.addSuppressed(e); }
        }
        if (failed == null) return;
        if (primary != null) primary.addSuppressed(failed);
        else if (failed instanceof Error error) throw error;
        else throw (RuntimeException) failed;
    }
    // 规则 7：跨线程带上快照
    Runnable wrap(Runnable task) {
        List<Change<?>> snapshot = new ArrayList<>();
        for (Slot<?> s : slots) snapshot.add(Change.capture(s));
        return () -> call(snapshot, () -> { task.run(); return null; });
    }
}

final class Contexts {
    static final Slot<String> TENANT = new Slot<>("tenant");
    static final Slot<String> OPERATOR = new Slot<>("operator");
    static final ContextSwitcher SWITCHER = new ContextSwitcher(List.of(TENANT, OPERATOR));
}

final class SettlementJob {
    private final Consumer<String> settleOrders;     // 参数是租户号
    private final Consumer<String> notifyAsync;
    private final Executor pool;
    SettlementJob(Consumer<String> settleOrders, Consumer<String> notifyAsync, Executor pool) {
        this.settleOrders = settleOrders; this.notifyAsync = notifyAsync; this.pool = pool;
    }
    Map<String, String> run(List<String> tenants) {
        Map<String, String> failed = new LinkedHashMap<>();
        for (String tenant : new LinkedHashSet<>(tenants)) {
            if (tenant == null || tenant.isBlank()) { failed.put("(空)", "租户号为空"); continue; }
            try {
                Contexts.SWITCHER.call(List.of(
                        new Change<>(Contexts.TENANT, tenant),
                        new Change<>(Contexts.OPERATOR, "system")), () -> {
                    settleOrders.accept(Contexts.TENANT.require());
                    try { pool.execute(Contexts.SWITCHER.wrap(() -> notifyAsync.accept(Contexts.TENANT.require()))); }
                    // 结算已经做完，别记成结算失败，否则重跑会结两次
                    catch (RuntimeException e) { failed.put(tenant, "已结算，通知没提交: " + e); }
                    return null;
                });
            } catch (RuntimeException e) {
                failed.put(tenant, e.toString());
            }
        }
        return failed;
    }
}
```

### 边界情况

- 空输入或 null：空租户号记入失败清单；`Change` 的值为 null 表示清除该项。
- 重复或重入：租户清单去重；嵌套 `call` 各自记原值，一层层还回。
- 并发：值按线程隔离；`Slot` 本身可被多线程共用。
- 失败或超时后结果不明：异步任务的异常回不到 `run` 的失败清单，业务里要在任务内自己记。结算是否做完要靠订单状态判断。
- 数量或时间上限：不涉及：切换本身不排队不等待。
- 长时间运行：线程池线程跑完任务后恢复原值，不会串到下一个任务。用虚拟线程或响应式链时，线程变量的传递要另查。

### 和规格卡不一样的地方

- 规格卡说「获取时登记释放」。这里没有资源，记下的是原值。听规格卡：换之前必须先记，记和换在同一个入口。
- 框架有几处只清空不还原。听规格卡（规格卡的状态保存与恢复就是写回旧值），不学清空。
- 框架靠各处手写成对，规格卡要求引擎还原。听规格卡：用上面的切换器。
