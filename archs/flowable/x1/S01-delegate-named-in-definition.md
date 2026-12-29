# 每条流程定义自己指名实现（JavaDelegate）

[← 返回](README.md) · [规格卡](../../../shapes/S01-ops-table.md) · 实例 [`Z08-08`](cases/Z08-08.md)，贴合 · [`Z06-14`](cases/Z06-14.md)，贴合 · [`Z17-03`](cases/Z17-03.md)，贴合

## 什么时候照它写

审批通过后调哪个业务处理，不写死在代码里，由每条流程配置决定：报销通过调付款，请假通过调考勤扣减。
配置里写实现的名字，引擎取出对象，按它实现的接口调用，并统一决定下一步和业务错误走哪条线。
什么时候别用：全系统只用一种实现、装配时定一次，照 [默认插槽](../../spring/x1/S03-default-slot.md)。名字来自请求数据（渠道编码、单据类型），照 [键重复、查不到都报错](../../spring/x1/S02-sub-protocol-handler.md)。

## 框架固定的流程

服务任务节点上写了委托表达式时，顺序固定：先判断是否跳过（跳过就直接离开节点），再取出对象，看它实现了哪个接口，经拦截器调用，需要时离开节点。下面从取对象开始：

<!-- src: modules/flowable-engine/src/main/java/org/flowable/engine/impl/bpmn/behavior/ServiceTaskDelegateExpressionActivityBehavior.java:154-181 -->
```java
                Object delegate = DelegateExpressionUtil.resolveDelegateExpression(expression, execution, fieldDeclarations);

                if (loggingSessionEnabled) {
                    BpmnLoggingSessionUtil.addLoggingData(LoggingSessionConstants.TYPE_SERVICE_TASK_ENTER,
                            "Executing service task with delegate " + delegate, execution);
                }

                if (delegate instanceof ActivityBehavior) {

                    if (delegate instanceof AbstractBpmnActivityBehavior) {
                        ((AbstractBpmnActivityBehavior) delegate).setMultiInstanceActivityBehavior(getMultiInstanceActivityBehavior());
                    }

                    processEngineConfiguration
                            .getDelegateInterceptor().handleInvocation(new ActivityBehaviorInvocation((ActivityBehavior) delegate, execution));

                    if (loggingSessionEnabled) {
                        BpmnLoggingSessionUtil.addLoggingData(LoggingSessionConstants.TYPE_SERVICE_TASK_EXIT,
                                "Executed service task with delegate " + delegate, execution);
                    }

                } else if (delegate instanceof JavaDelegate) {
                    processEngineConfiguration
                            .getDelegateInterceptor().handleInvocation(new JavaDelegateInvocation((JavaDelegate) delegate, execution));

                    if (!triggerable) {
                        leave(execution);
                    }
```

- `ActivityBehavior` 自己决定何时离开节点。`JavaDelegate` 返回后由引擎离开（节点设为可触发时停下等信号）。`FutureJavaDelegate` 走异步分支。三种都不是就抛异常。
- 开了流程定义信息缓存时，运行中可以覆盖这个节点上写的表达式。
- 同一套「按类名或表达式取实现，再查类型」也用在多实例的结果聚合器和集合解析器上。聚合器没写就用引擎配置的缺省（`BpmnAggregation.java` 第 253 到 266 行）。

委托表达式每次都求值，结果不缓存。节点上声明了注入字段时，按引擎的注入模式把值写进取到的对象：

<!-- src: modules/flowable-engine/src/main/java/org/flowable/engine/impl/bpmn/helper/DelegateExpressionUtil.java:36-51 -->
```java
        // Note: we can't cache the result of the expression, because the
        // execution can change: eg. delegateExpression='${mySpringBeanFactory.randomSpringBean()}'
        Object delegate = expression.getValue(variableScope);

        if (fieldDeclarations != null && fieldDeclarations.size() > 0) {

            DelegateExpressionFieldInjectionMode injectionMode = CommandContextUtil.getProcessEngineConfiguration().getDelegateExpressionFieldInjectionMode();
            if (injectionMode == DelegateExpressionFieldInjectionMode.COMPATIBILITY) {
                ClassDelegate.applyFieldDeclaration(fieldDeclarations, delegate, true);
            } else if (injectionMode == DelegateExpressionFieldInjectionMode.MIXED) {
                ClassDelegate.applyFieldDeclaration(fieldDeclarations, delegate, false);
            }

        }

        return delegate;
```

缺省模式是 `MIXED`：对象上没有这个字段就略过。表达式取到的是容器里的单例时，字段就写在这个单例上。

按类名写的节点不同：对象在第一次执行到时才建，之后留在节点上，各个流程实例共用。

<!-- src: modules/flowable-engine/src/main/java/org/flowable/engine/impl/bpmn/helper/ClassDelegate.java:192-204 -->
```java
        if (activityBehaviorInstance == null) {
            activityBehaviorInstance = getActivityBehaviorInstance();
        }

        try {
            activityBehaviorInstance.execute(execution);
        } catch (BpmnError error) {
            ErrorPropagation.propagateError(error, execution);
        } catch (RuntimeException e) {
            if (!ErrorPropagation.mapException(e, (ExecutionEntity) execution, mapExceptions)) {
                throw e;
            }
        }
```

## 实现者写什么

- 实现三个接口之一。最常见的是 `JavaDelegate`，只有一个方法 `execute(DelegateExecution)`。
- 在流程定义里写类名、委托表达式，或者直接写一个调用表达式（节点写了结果变量名，返回值就存进去）。
- 可选声明：注入字段、异常到错误码的映射、跳过表达式。聚合器实现两个方法（单份取值、多份合并）；集合解析器实现 `resolveCollection`。

## 写错了谁来拦

部署校验对这一项只查「写没写实现」：

<!-- src: modules/flowable-process-validation/src/main/java/org/flowable/validation/validator/impl/ServiceTaskValidator.java:46-56 -->
```java
    protected void verifyImplementation(Process process, ServiceTask serviceTask, List<ValidationError> errors) {
        if (!ImplementationType.IMPLEMENTATION_TYPE_CLASS.equalsIgnoreCase(serviceTask.getImplementationType())
                && !ImplementationType.IMPLEMENTATION_TYPE_DELEGATEEXPRESSION.equalsIgnoreCase(serviceTask.getImplementationType())
                && !ImplementationType.IMPLEMENTATION_TYPE_EXPRESSION.equalsIgnoreCase(serviceTask.getImplementationType())
                && !ImplementationType.IMPLEMENTATION_TYPE_WEBSERVICE.equalsIgnoreCase(serviceTask.getImplementationType()) 
                && StringUtils.isEmpty(serviceTask.getType())) {
            
            addError(errors, Problems.SERVICE_TASK_MISSING_IMPLEMENTATION, process, serviceTask,
                    "One of the attributes 'class', 'delegateExpression', 'type', 'operation', or 'expression' is mandatory on serviceTask.");
        }
    }
```

类名拼错、表达式里的 bean 不存在、对象的类型不对，都要到执行到这个节点时才报错。委托表达式写法里，取对象和查类型也在异常映射的范围内（`ServiceTaskDelegateExpressionActivityBehavior.java` 第 129 到 218 行）：节点写了缺省映射行时，这类装配错误也会翻成那个业务错误码。

抛出的异常按节点声明的映射转成业务错误。下面是委托表达式和表达式两种写法走的入口，它沿 cause 链往下找（按类名写的节点只拿抛出来的异常查一次，见上面 `ClassDelegate` 那段）：

<!-- src: modules/flowable-engine/src/main/java/org/flowable/engine/impl/bpmn/helper/ErrorPropagation.java:488-508 -->
```java
    public static <E extends Throwable> void handleException(Throwable exc, ExecutionEntity execution, List<MapExceptionEntry> exceptionMap) throws E {
        Throwable cause = exc;
        BpmnError error = null;
        while (cause != null) {
            if (cause instanceof BpmnError) {
                error = (BpmnError) cause;
                break;
            } else if (cause instanceof Exception) {
                if (ErrorPropagation.mapException((Exception) cause, (ExecutionEntity) execution, exceptionMap)) {
                    return;
                }
            }
            cause = cause.getCause();
        }

        if (error != null) {
            ErrorPropagation.propagateError(error, execution);
        } else {
            throw (E) exc;
        }
    }
```

- 映射里写了异常类名时默认要求类名完全相同；要连子类一起，需另外声明。没写类名的那条是缺省项。
- 本节点和直接调用它的调用活动两张表都没对上，异常原样抛出。转出了错误码、但本流程和上级流程都没有捕获它的边界事件或事件子流程，抛一个说明「没有捕获者」的 `BpmnError`。

## 照着写

### 规则

1. 定义里只写登记名，不写类名、不写可执行表达式；实现装配时登记进一张只读表，重名启动失败。检查：登记两个同名实现，启动报错。
2. 发布定义时一次查完：名字在表里、参数不缺不多、每个错误码都有出口、出口指向的节点存在；有任一问题就拒绝发布并列全。检查：拼错名字的定义发不出去。
3. 启动时拿所有还有单子在跑的定义版本再核对一遍。检查：删掉一个仍被引用的实现，启动失败。
4. 实现对象不放本次请求的数据；节点上的参数随调用传入，不写进对象字段。检查：实现类只有 final 字段。
5. 实现只返回结果（完成，或带错误码的业务拒绝）；下一步走哪个节点由引擎决定。检查：实现的入参里没有能改流程位置的对象。
6. 异常到错误码的翻译只在引擎一处，沿 cause 链找；对不上的技术异常原样抛出，单子不前进。检查：让实现抛未登记异常，节点不变。
7. 发布后的定义版本不可改；改指向发新版本，在跑的单子走原版本。检查：重复发布同一版本号报错。
8. 调用带幂等键（单号加节点号），同一键重做不产生第二次付款。检查：同一节点执行两次，下游只记一笔。

### 骨架

示意，Java 21。已编译并用另写的测试类跑过 17 个用例（规则 1 到 8 各至少一个，规则 7、8 有多线程用例）。已发布表和付款账本是内存实现；上线时换成数据库，节点前进和版本号要在同一个事务里，带版本条件更新。

<!-- skel -->
```java
import java.util.*;
import java.util.concurrent.ConcurrentHashMap;

// 规则 5：结果是封闭的两种，实现者不控制流程
sealed interface Outcome {}
record Done() implements Outcome {}
record Rejected(String errorCode) implements Outcome {}
// 规则 4、8：参数和幂等键随调用传入，实现里不放本次数据
record Call(String idempotencyKey, String orderId, Map<String, String> params) {}
interface Handler {
    String name(); Set<String> requiredParams();
    Set<String> errorCodes();                  // 可能返回或翻译出的业务错误码
    Outcome handle(Call call);
}
/** 流程定义里的一个服务节点：只写名字和数据 */
record Node(String id, String handler, Map<String, String> params,
            Map<Class<? extends Throwable>, String> mapExceptions,
            String next, Map<String, String> onError) {   // 规则 7：里面的表也复制，发布后改不动
    Node { params = Map.copyOf(params); mapExceptions = Map.copyOf(mapExceptions); onError = Map.copyOf(onError); }
}
/** ends 是不执行任何实现的停靠点：结束、转人工 */
record Definition(String key, int version, Map<String, Node> nodes, Set<String> ends) {
    Definition { nodes = Map.copyOf(nodes); ends = Set.copyOf(ends); }
}
final class Order {
    final String id, key; final int version; String nodeId;
    Order(String id, String key, int version, String nodeId) {
        this.id = Objects.requireNonNull(id); this.key = key; this.version = version; this.nodeId = nodeId;
    }
}
final class Engine {
    private final Map<String, Handler> handlers;
    private final Map<String, Definition> published = new ConcurrentHashMap<>();
    Engine(List<Handler> list, Collection<Definition> running) {
        var m = new HashMap<String, Handler>();
        for (var h : list)
            if (m.put(h.name(), h) != null)                 // 规则 1：重名启动失败
                throw new IllegalStateException("重名: " + h.name());
        handlers = Map.copyOf(m);                           // 规则 1：装配后只读
        running.forEach(this::publish);                     // 规则 3：在跑的版本启动时再查一遍
    }
    void publish(Definition d) {
        var bad = new ArrayList<String>();                  // 规则 2：问题一次列全
        d.nodes().forEach((id, n) -> {
            if (!id.equals(n.id())) bad.add(id + " 节点号不一致");
            var targets = new ArrayList<>(n.onError().values());
            targets.add(n.next());
            for (var t : targets)
                if (t == null || !d.nodes().containsKey(t) && !d.ends().contains(t)) bad.add(id + " 出口不存在 " + t);
            var h = handlers.get(n.handler());
            if (h == null) { bad.add(id + " 没有实现 " + n.handler()); return; }
            if (!n.params().keySet().equals(h.requiredParams()))
                bad.add(id + " 参数应为 " + h.requiredParams());
            var codes = new HashSet<>(h.errorCodes());
            codes.addAll(n.mapExceptions().values());
            codes.removeAll(n.onError().keySet());
            if (!codes.isEmpty()) bad.add(id + " 错误码没有出口 " + codes);
        });
        if (!bad.isEmpty()) throw new IllegalArgumentException(String.join("; ", bad));
        if (published.putIfAbsent(d.key() + ":" + d.version(), d) != null)   // 规则 7：版本不可改
            throw new IllegalStateException("版本已发布");
    }
    /** 执行单子当前节点。抛异常时节点不动，由外层的作业重试或人工处理 */
    void advance(Order order) {
        Definition d = published.get(order.key + ":" + order.version);   // 规则 7：只认发布过的、单子自己的版本
        Node node = d == null ? null : d.nodes().get(order.nodeId);
        if (node == null) throw new IllegalStateException("没有可执行的节点: " + order.nodeId);
        Outcome out;
        try {
            out = handlers.get(node.handler()).handle(new Call(    // 规则 4、8
                    order.id + "/" + node.id(), order.id, node.params()));
        } catch (RuntimeException e) {
            out = new Rejected(translate(node, e));        // 规则 6：只在这里翻译
        }
        String to = switch (out) {                                 // 规则 5：走哪条线引擎定
            case Done done -> node.next();
            case Rejected r -> node.onError().get(r.errorCode());
        };
        if (to == null) throw new IllegalStateException("未声明的错误码 " + out);
        order.nodeId = to;
    }
    private static String translate(Node node, RuntimeException e) {
        var seen = new HashSet<Throwable>();
        for (Throwable c = e; c != null && seen.add(c); c = c.getCause()) {   // 规则 6：沿 cause 链
            var code = node.mapExceptions().get(c.getClass());
            if (code != null) return code;
        }
        throw e;
    }
}
/** 付款账本：同一个键只记一笔。上线时是支付表的唯一键 */
interface Ledger { void payOnce(String idempotencyKey, String account); }
record MemoryLedger(Map<String, String> paid) implements Ledger {
    public void payOnce(String key, String account) { paid.putIfAbsent(key, account); }
}
record PayExpense(Ledger ledger) implements Handler {   // 规则 4：只有不可改的协作对象
    public String name() { return "pay-expense"; }
    public Set<String> requiredParams() { return Set.of("account"); }
    public Set<String> errorCodes() { return Set.of("ACCOUNT_CLOSED"); }
    public Outcome handle(Call c) {
        if (c.params().get("account").startsWith("closed")) return new Rejected("ACCOUNT_CLOSED");
        ledger.payOnce(c.idempotencyKey(), c.params().get("account"));  // 规则 8
        return new Done();
    }
}
final class Demo {
    static void onApproved(String orderId) {
        var node = new Node("pay", "pay-expense", Map.of("account", "corp-01"),
                Map.of(), "end", Map.of("ACCOUNT_CLOSED", "manual"));
        var def = new Definition("expense", 1, Map.of("pay", node), Set.of("end", "manual"));
        var engine = new Engine(List.of(new PayExpense(new MemoryLedger(new ConcurrentHashMap<>()))), List.of(def));
        engine.advance(new Order(orderId, "expense", 1, "pay"));
    }
}
```

### 边界情况

- 空输入或 null：节点的 `params`、`mapExceptions`、`onError` 用空 Map，传 null 构造时就抛空指针；`next` 和错误出口指向不存在的节点，发布时拒绝；订单号为 null 建单时拒绝。实现返回 null 时 `switch` 抛空指针，单子不前进。
- 重复或重入：靠幂等键挡下游重复；停在结束点的单子再推进会抛异常；同一单子同时推进两次，骨架没有处理，业务里要用版本条件更新节点。
- 并发：实现表和已发布定义只读或并发安全；`Order` 不是线程安全的。
- 失败或超时后结果不明：技术异常原样抛出，节点不动。重做时带同一幂等键；下游不认幂等键的，要先查结果再决定。超时时间骨架没有处理，业务里给下游调用设上限。
- 数量或时间上限：错误出口指回自己会循环；骨架一次只走一步，重试次数要由外层的作业记；绕回来再执行同一节点用的是同一个幂等键，要算两笔就把轮次拼进键里。
- 长时间运行：这里是同步调用。要等回调的节点，停在本节点，回调到了再推进，骨架没有处理。

### 和规格卡不一样的地方

- 框架在定义里写类名或表达式，部署时不核对它能否取到对象。业务代码听规格卡：写登记名，发布时查全（规则 1 到 3）。
- 规格卡要求返回值是封闭的裁决码、不靠异常控制流程。框架用抛异常表达业务错误。业务拒绝听规格卡，用返回值；技术异常这里照本页继续抛出，理由是要让单子停在原节点、让事务回滚。
- 框架允许注入字段写进取到的对象。业务代码听规格卡：参数随调用传入（规则 4）。
- 规格卡要求调用扩展点经一个包装层打点、审计。框架有这一层（`DelegateInterceptor`）；骨架只在 `advance` 一处调用、没写打点。业务代码听规格卡，加在这一处。
