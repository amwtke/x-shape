# 按规则表挑结论：首条命中，不中走缺省（ErrorPropagation.mapException）

[← 返回](README.md) · [规格卡](../../../shapes/S23-rule-table.md) · 实例 [`Z09-02`](cases/Z09-02.md)，贴合；[`Z07-08`](cases/Z07-08.md)，贴合

## 什么时候照它写

结论要按一张有次序的表来挑：第一条对上的算数，都对不上有个交代。
业务例子：扣款任务抛的各种异常翻成 `PAY_TIMEOUT`、`NO_FUNDS` 这类业务错误码，流程按码走补救分支（第一块骨架）；报销单按金额和类别决定走哪级审批（第二块骨架）。
什么时候别用：所有条件为真的行都要执行，用[规格卡](../../../shapes/S23-rule-table.md)的全部求值写法；只有「回滚还是提交」两个结论、按父类远近取，见 [个别异常不按默认回滚](../../spring/x3/S05-rollback-rules.md)。

## 框架固定的流程

异常表：按声明次序看每一行。不写类名的行先记下当缺省，继续往下看。

<!-- src: modules/flowable-engine/src/main/java/org/flowable/engine/impl/bpmn/helper/ErrorPropagation.java:397-414 -->
```java
        for (MapExceptionEntry me : exceptionMap) {
            String exceptionClass = me.getClassName();
            String errorCode = me.getErrorCode();
            String rootCause = me.getRootCause();

            // save the first mapping with no exception class as default map
            if (StringUtils.isNotEmpty(errorCode) && StringUtils.isEmpty(exceptionClass) && defaultExceptionMapping == null) {
                // if rootCause is set, check if it matches the exception
                if (StringUtils.isNotEmpty(rootCause)) {
                    if (ExceptionUtils.getRootCause(e).getClass().getName().equals(rootCause)) {
                        defaultExceptionMapping = errorCode;
                        continue;
                    }
                } else {
                    defaultExceptionMapping = errorCode;
                    continue;
                }
            }
```

点名的行：类名相等，或这行开了「含子类」且是它的子类；写了根因的还要根因类名相等。第一条对上的立即返回，一行没中返回缺省（可能是 `null`）。

<!-- src: modules/flowable-engine/src/main/java/org/flowable/engine/impl/bpmn/helper/ErrorPropagation.java:421-445 -->
```java
            if (e.getClass().getName().equals(exceptionClass)) {
                if (StringUtils.isNotEmpty(rootCause)) {
                    if (ExceptionUtils.getRootCause(e).getClass().getName().equals(rootCause)) {
                        return errorCode;
                    }
                    continue;
                }
                return errorCode;
            }

            if (me.isAndChildren()) {
                Class<?> exceptionClassClass = ReflectUtil.loadClass(exceptionClass);
                if (exceptionClassClass.isAssignableFrom(e.getClass())) {
                    if (StringUtils.isNotEmpty(rootCause)) {
                        if (ExceptionUtils.getRootCause(e).getClass().getName().equals(rootCause)) {
                            return errorCode;
                        }
                    } else {
                        return errorCode;
                    }
                }
            }
        }

        return defaultExceptionMapping;
```

所以两条都能中时，写在前面的赢，和继承远近无关。本节点的表给不出码时，引擎再查直接调用本流程的那个调用活动上的表（只往上一层，同一个类第 364 到 388 行）；还没有，原异常照抛。

表达式和委托表达式两种任务走 `handleException`，沿 cause 链一层层查：

<!-- src: modules/flowable-engine/src/main/java/org/flowable/engine/impl/bpmn/helper/ErrorPropagation.java:488-506 -->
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
```

两点要知道：有不带根因条件的缺省行时，最外层异常就会命中缺省，里层原因不再看。类委托那条路（`ClassDelegate.java:196-204`）只拿抛出来的异常查一次，不走这条链。

排他网关是同一个结构，行是出线，结论是走哪条：

<!-- src: modules/flowable-engine/src/main/java/org/flowable/engine/impl/bpmn/behavior/ExclusiveGatewayActivityBehavior.java:79-102 -->
```java
        Iterator<SequenceFlow> sequenceFlowIterator = exclusiveGateway.getOutgoingFlows().iterator();
        while (outgoingSequenceFlow == null && sequenceFlowIterator.hasNext()) {
            SequenceFlow sequenceFlow = sequenceFlowIterator.next();

            String skipExpressionString = sequenceFlow.getSkipExpression();
            if (!SkipExpressionUtil.isSkipExpressionEnabled(skipExpressionString, sequenceFlow.getId(), execution, commandContext)) {
                boolean conditionEvaluatesToTrue = ConditionUtil.hasTrueCondition(sequenceFlow, execution);
                if (conditionEvaluatesToTrue && (defaultSequenceFlowId == null || !defaultSequenceFlowId.equals(sequenceFlow.getId()))) {
                    if (LOGGER.isDebugEnabled()) {
                        LOGGER.debug("Sequence flow '{}' selected as outgoing sequence flow.", sequenceFlow.getId());
                    }
                    outgoingSequenceFlow = sequenceFlow;
                }
                
            } else if (SkipExpressionUtil.shouldSkipFlowElement(skipExpressionString, sequenceFlow.getId(), execution, Context.getCommandContext())) {
                outgoingSequenceFlow = sequenceFlow;
            }

            // Already store it, if we would need it later. Saves one for loop.
            if (defaultSequenceFlowId != null && defaultSequenceFlowId.equals(sequenceFlow.getId())) {
                defaultSequenceFlow = sequenceFlow;
            }

        }
```

没有一条为真就走默认线，没有默认线抛 `FlowableException`（同文件第 105 到 115 行）。条件是空的出线算作真（`ConditionUtil.java:46-50`）。带跳过表达式且已启用的线，看跳过表达式而不看条件。

## 实现者写什么

异常表：在节点或调用活动上写行，每行是错误码，加可选的异常类名、是否含子类、根因类名。网关：在每条出线上写条件，指定默认线。

## 写错了谁来拦

装载模型时，异常行只查两样：布尔值写法、错误码非空。

<!-- src: modules/flowable-bpmn-converter/src/main/java/org/flowable/bpmn/converter/child/FlowableMapExceptionParser.java:47-57 -->
```java
        if (StringUtils.isEmpty(andChildren) || "false".equals(andChildren.toLowerCase())) {
            hasChildrenBool = false;
        } else if ("true".equals(andChildren.toLowerCase())) {
            hasChildrenBool = true;
        } else {
            throw new XMLException("'" + andChildren + "' is not valid boolean in mapException with errorCode=" + errorCode + " and class=" + exceptionClass);
        }

        if (StringUtils.isEmpty(errorCode) || StringUtils.isEmpty(errorCode.trim())) {
            throw new XMLException("No errorCode defined mapException with errorCode=" + errorCode + " and class=" + exceptionClass);
        }
```

类名不在这里查。不含子类的行类名写错，只是永远不中；含子类的行类名加载不到，要到查表走到它时才抛类加载异常，原来的业务异常不再带出。错误码没有任何地方接，到抛出时才发现（`ErrorPropagation.java:109-113`）。

网关校验：默认线带条件报错；非默认线没写条件只给警告。

<!-- src: modules/flowable-process-validation/src/main/java/org/flowable/validation/validator/impl/ExclusiveGatewayValidator.java:52-69 -->
```java
            List<SequenceFlow> flowsWithoutCondition = new ArrayList<>();
            for (SequenceFlow flow : exclusiveGateway.getOutgoingFlows()) {
                String condition = flow.getConditionExpression();
                boolean isDefaultFlow = flow.getId() != null && flow.getId().equals(defaultSequenceFlow);
                boolean hasCondition = StringUtils.isNotEmpty(condition);

                if (!hasCondition && !isDefaultFlow) {
                    flowsWithoutCondition.add(flow);
                }
                if (hasCondition && isDefaultFlow) {
                    addError(errors, Problems.EXCLUSIVE_GATEWAY_CONDITION_ON_DEFAULT_SEQ_FLOW, process, exclusiveGateway, "Default sequenceflow has a condition, which is not allowed");
                }
            }

            if (!flowsWithoutCondition.isEmpty()) {
                addWarning(errors, Problems.EXCLUSIVE_GATEWAY_SEQ_FLOW_WITHOUT_CONDITIONS, process, exclusiveGateway,
                        "Exclusive gateway has at least one outgoing sequence flow without a condition (which isn't the default one)");
            }
```

## 照着写

### 规则

1. 规则是一张有次序的表，从上往下首条命中；表建好后不可变，业务代码里不再写同样的 `if` 或 `switch`。检查：没有增删行的公开方法。
2. 缺省结论必填，并且写明是什么：某个错误码、原样抛出、或某个默认去向。检查：传 `null` 缺省，建表失败。
3. 每一行必须有条件；「什么都匹配」只能写在缺省位置。检查：没给类型或条件的行，建表失败（框架里空条件算真、空类名算缺省）。
4. 永远轮不到的行装不上：异常表里，前面含子类的行盖住了后面的行就报错；算不出覆盖关系的条件表，每行配一个「只有它该中」的用例。另外，不含子类却写抽象类的行也装不上。检查：把含子类的父类行挪到子类行前面，启动失败。
5. 表里出现的每个结论都要有人接，启动时对照接手方清单。检查：写一个没登记的错误码，启动失败。
6. 异常带 cause 链时，从外层到里层逐层按表序找点名的行，整条链全不中才用缺省。检查：外面包一层 `RuntimeException`，里面的超时仍翻成超时码。
7. 记下命中了哪一行；翻出来的业务错误带着原异常。走缺省也记。检查：日志里有行名或「缺省」，`getCause()` 是原对象。
8. 查表过程中出错就往外抛，不当成「没命中」；`Error` 不翻译。检查：让某行条件抛异常，单子没有走默认去向。

### 骨架

异常翻错误码。示意，Java 21。两块骨架都已编译，并用另写的测试类跑过（本块 13 个用例，分流块 9 个；分派存储有多线程用例）。规则 1 到 8 都跑到了；「业务代码里不再写同样的 `if`」这半条靠评审，没有用例。

<!-- skel -->
```java
import java.util.*;

// 结论只有两种：给业务错误码，或原样抛出
sealed interface Outcome {}
record Code(String value) implements Outcome {}
record Rethrow() implements Outcome {}

record Row(String name, Class<? extends Exception> type, boolean andChildren,
           Class<? extends Throwable> rootCause, String code) {
    Row {
        // 规则 3：没有类型的行不许进表
        Objects.requireNonNull(type, name + " 缺异常类型");
        Objects.requireNonNull(code, name + " 缺错误码");
    }
    boolean typeMatches(Class<?> c) { return andChildren ? type.isAssignableFrom(c) : type == c; }
    boolean matches(Throwable e) {
        if (!typeMatches(e.getClass())) return false;
        if (rootCause == null) return true;
        Throwable root = e;
        Set<Throwable> seen = new HashSet<>();
        while (root.getCause() != null && seen.add(root)) root = root.getCause();
        return rootCause == root.getClass();
    }
    boolean covers(Row later) {
        return typeMatches(later.type) && (!later.andChildren || andChildren)
                && (rootCause == null || rootCause == later.rootCause);
    }
}

final class ErrorTable {
    private final List<Row> rows;
    private final Outcome fallback;

    ErrorTable(List<Row> rows, Outcome fallback, Set<String> handledCodes) {
        // 规则 1：复制成不可变表
        this.rows = List.copyOf(rows);
        // 规则 2：缺省必填
        this.fallback = Objects.requireNonNull(fallback, "缺省结论必填");
        List<String> bad = new ArrayList<>();
        for (int i = 0; i < this.rows.size(); i++) {
            Row r = this.rows.get(i);
            // 规则 4：被前面盖住的行、点名抽象类又不含子类的行，都装不上
            for (Row earlier : this.rows.subList(0, i))
                if (earlier.covers(r)) bad.add(r.name() + " 被 " + earlier.name() + " 盖住");
            if (!r.andChildren() && java.lang.reflect.Modifier.isAbstract(r.type().getModifiers()))
                bad.add(r.name() + " 永远不中");
            // 规则 5：每个码都要有人接
            if (!handledCodes.contains(r.code())) bad.add("没人接的错误码 " + r.code());
        }
        if (fallback instanceof Code c && !handledCodes.contains(c.value()))
            bad.add("没人接的缺省码 " + c.value());
        if (!bad.isEmpty()) throw new IllegalStateException(String.join("; ", bad));
    }

    Outcome decide(Exception thrown) {
        // 规则 6：整条 cause 链先找点名行；seen 防止链成环
        Set<Throwable> seen = new HashSet<>();
        for (Throwable t = thrown; t != null && seen.add(t); t = t.getCause())
            for (Row r : rows)
                if (r.matches(t)) {
                    // 规则 7：记下命中行
                    System.getLogger("rules").log(System.Logger.Level.INFO, "命中 " + r.name());
                    return new Code(r.code());
                }
        System.getLogger("rules").log(System.Logger.Level.INFO, "命中缺省 " + fallback);
        return fallback;
    }
}

final class BusinessError extends RuntimeException {
    final String code;
    // 规则 7：原异常带作 cause
    BusinessError(String code, Throwable cause) { super(code, cause); this.code = code; }
}

class GatewayTimeout extends Exception {}
class NoFunds extends Exception {}
interface PayGateway { void charge(String orderId) throws Exception; }

final class ChargeTask {   // 装配加调用方
    private static final Set<String> HANDLED = Set.of("PAY_TIMEOUT", "NO_FUNDS");  // 流程里接得住的码
    private final ErrorTable table = new ErrorTable(List.of(
            new Row("超时", GatewayTimeout.class, true, null, "PAY_TIMEOUT"),
            new Row("余额不足", NoFunds.class, false, null, "NO_FUNDS")),
            new Rethrow(), HANDLED);
    private final PayGateway gateway;
    ChargeTask(PayGateway gateway) { this.gateway = gateway; }

    void run(String orderId) throws Exception {
        if (orderId == null || orderId.isBlank()) throw new IllegalArgumentException("缺订单号");
        try {
            gateway.charge(orderId);
        } catch (BusinessError e) {
            throw e;                       // 已经翻过的原样放行
        } catch (Exception e) {           // 规则 8：Error 不接
            if (e instanceof InterruptedException) Thread.currentThread().interrupt();
            if (table.decide(e) instanceof Code c) throw new BusinessError(c.value(), e);
            throw e;
        }
    }
}
```

审批分流（条件看业务数据）时用这块。

<!-- skel -->
```java
import java.util.*;
import java.util.function.Predicate;

enum Route { MANAGER, DIRECTOR, FINANCE }

record Expense(String id, long cents, String category) {}

// sample 是「只有这一行该中」的单子
record Rule(String name, Predicate<Expense> when, Route to, Expense sample) {
    Rule {
        // 规则 3：每行必须有条件
        Objects.requireNonNull(when, name + " 缺条件");
        Objects.requireNonNull(to, name + " 缺去向");
        Objects.requireNonNull(sample, name + " 缺用例");
    }
}

record Decision(Route to, String rule) {}

final class Routing {
    private final List<Rule> rules;
    private final Route fallback;

    Routing(List<Rule> rules, Route fallback, Set<Route> staffed) {
        // 规则 1：不可变
        this.rules = List.copyOf(rules);
        // 规则 2：缺省必填
        this.fallback = Objects.requireNonNull(fallback, "缺省去向必填");
        Set<Route> used = EnumSet.of(fallback);
        this.rules.forEach(r -> used.add(r.to()));
        // 规则 5：每个去向都要有审批人
        if (!staffed.containsAll(used)) throw new IllegalStateException("有去向没人接: " + used);
        // 规则 4：条件算不出覆盖关系，装表时跑每行的用例
        for (Rule r : this.rules)
            if (!decide(r.sample()).rule().equals(r.name()))
                throw new IllegalStateException("这一行的用例没落到它上面: " + r.name());
    }

    Decision decide(Expense e) {
        // 规则 8：条件抛异常就往外抛，不当成不命中
        for (Rule r : rules)
            if (r.when().test(e)) return new Decision(r.to(), r.name());
        return new Decision(fallback, "缺省");
    }
}

interface ApprovalStore {
    /** 只在单子还没分派时写入；返回是否写成。上线时换成带条件的 UPDATE。 */
    boolean assign(String expenseId, Route to, String rule);
}

final class MemoryApprovalStore implements ApprovalStore {
    final Map<String, Decision> rows = new java.util.concurrent.ConcurrentHashMap<>();
    public boolean assign(String id, Route to, String rule) {
        return rows.putIfAbsent(id, new Decision(to, rule)) == null;
    }
}

final class SubmitExpense {   // 装配加调用方
    private final Routing routing = new Routing(List.of(
            new Rule("大额", e -> e.cents() >= 5_000_00, Route.DIRECTOR, new Expense("t1", 5_000_00, "差旅")),
            new Rule("招待费", e -> "招待".equals(e.category()), Route.FINANCE, new Expense("t2", 100, "招待"))),
            Route.MANAGER, EnumSet.allOf(Route.class));
    private final ApprovalStore store;
    SubmitExpense(ApprovalStore store) { this.store = store; }

    void submit(Expense e) {
        if (e == null || e.id() == null || e.cents() <= 0) throw new IllegalArgumentException("单子不全");
        Decision d = routing.decide(e);
        // 规则 7：命中的行和结论一起落库
        if (!store.assign(e.id(), d.to(), d.rule()))
            throw new IllegalStateException("已经分派过: " + e.id());
    }
}
```

### 边界情况

- 空输入或 null：订单号空、单子不全，在查表前拒绝。类别为空的单子，「招待费」这行按不匹配处理。
- 重复或重入：分派用「未分派才写」挡住第二次。扣款重做靠支付方按订单号幂等，骨架没有处理。
- 并发：表建好后只读。
- 失败或超时后结果不明：`PAY_TIMEOUT` 不代表没扣到钱，接这个码的分支要先查单，骨架没有写。
- 上限：cause 链用已看过的集合防成环。
- 长时间运行：运营要在线改表时，整张新表建好、查过再整个替换，骨架没有处理，见 [地址权限表](../../spring-security/x3/S23-access-rule-table.md)。
- 条件表的行覆盖关系程序算不出，分流表装表时只跑每行的用例；用例没想到的重叠照样按表序先中先赢。

### 和规格卡不一样的地方

- 框架的异常表可以没有缺省行（原样抛出），网关可以没有默认线（运行到了才报错）。**听规格卡**：缺省必填，「原样抛出」也要写出来。
- 框架装载时不查类名、不查遮挡、不查错误码有没有人接。**听规格卡**：装表时整表校验，问题早报。
- 框架沿 cause 链是一层层查整张表，每层都可能落到缺省行；本页先找遍整条链的点名行。照本页（规则 6），理由是外层包装异常不该抢走里层的超时码。
- 规格卡要求条件和动作按种类注册、支持跳转。这里结论只是一个码或去向，用不上；业务代码**照本页**用枚举和函数引用。条件要运营编辑时，改按规格卡做成数据。
