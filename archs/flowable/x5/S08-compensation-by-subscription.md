# 做完一步登记一条补偿，要撤时倒着触发（补偿订阅）

[← 返回](README.md) · [规格卡](../../../shapes/S08-reversible-step-ladder.md) · 实例 [`Z07-09`](cases/Z07-09.md)，部分 · [直接看「照着写」](#照着写)

## 什么时候照它写

一张单子要连着办几件对外的事，办成的要记下来，后面哪一步不成或者客户要退，把办成的逐个退掉。
业务例子：出差申请审批通过后，订机票、订酒店、扣公司卡；扣卡失败，酒店和机票要退订。
「后面一步失败就自动倒着撤」和「事后有人要求才撤」都照这页，是同一套登记、同一段撤销代码。步骤固定的（开户、发卡、签约这类），框架两节可以不看，直接看「照着写」。
别用：几步都只写本库，一个数据库事务回滚就够了。步骤跑完前进程可能没了、要扛重启的通用做法看 [X15](../x15/README.md)。

这个框架的做法只算 S08 的一部分：没有事先定好的步骤表；进度是一条条落库的补偿订阅；要流程图里显式抛补偿（或走到事务取消结束事件）才撤。

## 框架固定的流程

**登记**：活动离开时，给它挂着的补偿边界事件建子执行并执行。所以只有做完离开的活动会登记。

<!-- src: modules/flowable-engine/src/main/java/org/flowable/engine/impl/bpmn/behavior/AbstractBpmnActivityBehavior.java:50-55 -->
```java
    public void leave(DelegateExecution execution) {
        FlowElement currentFlowElement = execution.getCurrentFlowElement();
        Collection<BoundaryEvent> boundaryEvents = findBoundaryEventsForFlowNode(execution.getProcessDefinitionId(), currentFlowElement);
        if (CollectionUtil.isNotEmpty(boundaryEvents)) {
            executeCompensateBoundaryEvents(boundaryEvents, execution);
        }
```

边界事件的行为找到处理活动，在外层子流程（或流程实例）上写一条 `compensate` 订阅，只记活动号。模型配错是这时才抛错。

<!-- src: modules/flowable-engine/src/main/java/org/flowable/engine/impl/bpmn/behavior/BoundaryCompensateEventActivityBehavior.java:73-107 -->
```java
        if (sourceActivity == null) {
            throw new FlowableException("Parent activity for boundary compensation event could not be found for " + executionEntity);
        }

        if (compensationActivity == null) {
            throw new FlowableException("Compensation activity could not be found (or it is missing 'isForCompensation=\"true\"') for " + executionEntity);
        }

        // find SubProcess or Process instance execution
        ExecutionEntity scopeExecution = null;
        ExecutionEntity parentExecution = executionEntity.getParent();
        while (scopeExecution == null && parentExecution != null) {
            if (parentExecution.getCurrentFlowElement() instanceof SubProcess) {
                scopeExecution = parentExecution;

            } else if (parentExecution.isProcessInstanceType()) {
                scopeExecution = parentExecution;
            } else {
                parentExecution = parentExecution.getParent();
            }
        }

        if (scopeExecution == null) {
            throw new FlowableException("Could not find a scope execution for compensation boundary event " + boundaryEvent.getId() + " for " + executionEntity);
        }

        ProcessEngineConfigurationImpl processEngineConfiguration = CommandContextUtil.getProcessEngineConfiguration();
        EventSubscriptionEntity eventSubscription = (EventSubscriptionEntity) processEngineConfiguration.getEventSubscriptionServiceConfiguration()
                .getEventSubscriptionService().createEventSubscriptionBuilder()
                        .eventType(CompensateEventSubscriptionEntity.EVENT_TYPE)
                        .executionId(scopeExecution.getId())
                        .processInstanceId(scopeExecution.getProcessInstanceId())
                        .activityId(sourceActivity.getId())
                        .tenantId(scopeExecution.getTenantId())
                        .create();
```

**触发**：抛补偿事件时，写了活动号就只查那个活动的订阅；没写就查当前容器里直接放着的每个活动。一条都没查到就什么也不做，接着往下走。

<!-- src: modules/flowable-engine/src/main/java/org/flowable/engine/impl/bpmn/behavior/IntermediateThrowCompensationEventActivityBehavior.java:124-137 -->
```java
            for (FlowElement flowElement : flowElementsContainer.getFlowElements()) {
                if (flowElement instanceof Activity) {
                    eventSubscriptions.addAll(eventSubscriptionService
                            .findCompensateEventSubscriptionsByProcessInstanceIdAndActivityId(execution.getProcessInstanceId(), flowElement.getId()));
                }
            }

        }

        if (!eventSubscriptions.isEmpty()) {
            // TODO: implement async (waitForCompletion=false in bpmn)
            ScopeUtil.throwCompensationEvent(eventSubscriptions, execution, false);
        }
        leave(execution);
```

先给每条订阅备好补偿用的执行，再按订阅创建时间倒着触发。

<!-- src: modules/flowable-engine/src/main/java/org/flowable/engine/impl/bpmn/helper/ScopeUtil.java:64-75 -->
```java
        // signal compensation events in reverse order of their 'created' timestamp
        eventSubscriptions.sort(new Comparator<EventSubscriptionEntity>() {

            @Override
            public int compare(EventSubscriptionEntity o1, EventSubscriptionEntity o2) {
                return o2.getCreated().compareTo(o1.getCreated());
            }
        });

        for (CompensateEventSubscriptionEntity compensateEventSubscriptionEntity : eventSubscriptions) {
            EventSubscriptionUtil.eventReceived(compensateEventSubscriptionEntity, null, async);
        }
```

触发时先删订阅再调处理器，一条订阅只用一次。处理活动是同步的（没标 async）时，删订阅和处理活动在同一个事务里；标了 async 就另起一个作业，删订阅先提交。

<!-- src: modules/flowable-engine/src/main/java/org/flowable/engine/impl/util/EventSubscriptionUtil.java:70-77 -->
```java
        // A compensate event needs to be deleted before the handlers are called
        ProcessEngineConfigurationImpl processEngineConfiguration = CommandContextUtil.getProcessEngineConfiguration();
        if (eventSubscriptionEntity instanceof CompensateEventSubscriptionEntity) {
            processEngineConfiguration.getEventSubscriptionServiceConfiguration().getEventSubscriptionService().deleteEventSubscription(eventSubscriptionEntity);
            CountingEntityUtil.handleDeleteEventSubscriptionEntityCount(eventSubscriptionEntity);
        }

        EventHandler eventHandler = processEngineConfiguration.getEventHandler(eventSubscriptionEntity.getEventType());
```

处理活动如果要等人办或等回调，框架不等它办完就发起下一个，抛补偿的节点也接着往下走。

## 实现者写什么

流程作者给要能撤的活动挂一个补偿边界事件，用关联线连到一个标了 `isForCompensation="true"` 的处理活动；在要撤的地方放抛补偿事件，可以指定活动号。处理活动里写怎么退。
子流程做完时，它里面的订阅挪到一个快照执行上，同时在流程实例上给这个子流程记一条订阅；撤到这个子流程时进去撤里面的。子流程套两层以上时能不能撤到最里面，本页未核实，要用就自己写测试。

## 写错了谁来拦

- 找不到宿主活动或处理活动、处理活动没标 `isForCompensation`：走到离开那一刻抛 `FlowableException`。
- 抛补偿时指定的活动没做过，或错写成另一个存在的活动号：查不到订阅就不报错。写了流程里根本没有的活动号，部署校验会拦下（校验默认开着）。
- 忘了放抛补偿事件：不会自己撤，订阅到流程结束时随执行一起删掉。
- 处理活动重复执行是否无害：没有检查。（推断）同步处理器中途抛错会整个事务回滚、订阅还在，但已经发出去的退订收不回，重来时会再发一次。

## 照着写

### 规则

1. 步骤事先写成一张表，每步成对写「做」和「撤」，不用撤的写明理由；漏步、重步在装配时报错。检查：删掉表里一行，启动失败。
2. 调外部之前先把「打算做」提交进账本，成功后把「做完」和对方给的编号一次写进去；后面的步骤和撤销从账上读编号，不靠内存变量。检查：在订酒店调用里查账，机票是做完且有票号，酒店是打算做。
3. 撤销按登记的递增序号倒着来，不按时间戳排。检查：同一毫秒登记两步，撤销仍是后做的先撤。
4. 哪步失败当场掉头，客户退订走同一个撤销函数；决定撤的那一刻先落「回退中」，之后只撤不做。检查：撤到一半停掉进程，恢复后继续撤，不再往前做。
5. 结果不明的那一步一起撤。撤销只凭业务单号就能做、可重复、「其实没做成」也算成功，并让对方记住这个单号已撤、拒绝迟到的建立请求。对方做不到就先查证：查到就撤；查不到且还没过对方承诺的最晚生效时间，撤销抛错，下一轮再查；对方不承诺时间就一直抛错，最后转人工。（上限轮数 − 2）× 扫描间隔要大于这个最晚生效时间，因为第一轮是当场撤的，下一次扫描可能紧跟着就到。检查：机票超时后撤销清单里有机票，之后同号订票被拒。
6. 一项确认撤掉才记「已撤」；撤失败记下、接着撤别的，整单记一轮，没到上限由扫描接着撤，到了标待人工，扫描不再碰。撤不掉的原因记在账上，待人工的单子能列出来；人在对方系统里手工处理掉的，把那一步标成人工已处理，单子接着撤到终态。检查：让退酒店一直抛错，机票照退，第 5 轮后转人工；清单里有这张单和原因；修好后重撤只退酒店，手工退掉的标记后整单是已回退。
7. 做和撤都先带租约认领；每次写账核对持有者并续租；租约至少是单次调用超时的两倍；定时扫停在半路的单子：撤到一半的接着撤，办到一半的掉头撤，全做完只差记完成的补记。检查：并发提交只订一次；在任一次写账处杀进程，租约过期后扫一遍就到终态。
8. 收不回的动作（发通知）放在全部可撤步骤之后，失败只记录、不回退。检查：发通知抛错，订单仍是成功。

### 骨架

两种触发，只是进入撤销的地方不同：

| 要什么 | 从哪进 | 撤之前 |
|---|---|---|
| 后面一步失败就自动撤 | `forward` 里接住异常，当场调 `rollback` | 业务代码不用另写 |
| 事后要求撤（退订、驳回、撤销接口修好后重撤） | `cancel` 调 `rollback` | 能不能撤由业务先判断 |
| 待人工的那一步，人已经在对方系统里处理掉 | `resolve` 标记后调 `rollback` | 先核实对方系统，写下谁、怎么处理的 |

审批事务里调 `ledger.create`，提交后调 `run`。`recover` 在程序启动时先调一次，之后定时调。旧进程留下的租约没过期时扫不到那张单，最多要等一个租约时长，过期后的下一次扫描接着撤。待人工的单子用 `ledger.manual()` 列出，原因在 `find` 结果各步的 `note` 里。

第一块是引擎、装配和调用方；第二块是接着第一块的另一个文件，放在同一个包里：它只加账本的内存实现 `MemoryLedger`，换数据库时照它的语义写。

示意（Java 21）。两块作为同一个目录里的两个文件编译运行过，56 项检查通过，含撤不掉转人工后列出和标记、同一步标两次、还有别的步骤撤不掉时标记其中一步、办理和撤销中途抛 `Error` 后由扫描接着撤、旧租约没过期时启动扫描跳过、24 线程同时标记和扫描 500 轮。`Error` 由外部调用的替身抛出，租约过期用假时钟。这次没跑到：写账中途进程中断、撤销卡过租约被接手、并发办理和退订、真数据库和事务边界、真实超时、真的定时任务和进程重启、规则 5 里「先查证」那条路。

<!-- skel -->
```java
import java.time.*;
import java.util.*;
import java.util.function.*;
enum StepId { FLIGHT, HOTEL, CHARGE }
enum State { INTENDED, DONE, UNDONE, UNDO_FAILED } enum Phase { RUNNING, ROLLING_BACK, DONE, ROLLED_BACK, MANUAL }
enum Result { DONE, ROLLED_BACK, UNDOING, NEEDS_MANUAL, BUSY, NOT_FOUND } record Trip(String tripNo, String traveller) {}
record Step(StepId id, Function<Book, String> act, Consumer<Book> undo, String noUndoReason) {}
record Entry(StepId step, State state, String ref, String note) {} // ref：对方给的编号，结果不明时是 null；note：撤不掉的原因或人工处理记录
final class Book {
    final Trip trip; Phase phase = Phase.RUNNING; int failedRounds;
    final List<Entry> entries = new ArrayList<>(); Book(Trip trip) { this.trip = trip; } // entries 下标就是递增序号
    Book copy() { Book b = new Book(trip); b.phase = phase; b.failedRounds = failedRounds; b.entries.addAll(entries); return b; }
    String ref(StepId id) { return entries.stream().filter(e -> e.step() == id).map(Entry::ref).filter(Objects::nonNull).findFirst().orElse(null); }
}
// 账本：上线换成单子表加步骤表。除 create 外每个方法自己开一个事务，返回即已提交
interface Ledger {
    void create(Trip trip);             // 单号唯一，重复忽略；和审批通过写在同一个事务里
    Optional<Book> find(String no);     // 返回副本
    Optional<String> claim(String no, Duration lease); // 规则 7：条件更新，没人占或已过期才给令牌
    void save(String token, Book book); // 规则 7：一个事务里核对令牌、续租、写单子和步骤；不是持有者就抛错
    void release(String no, String token);
    List<String> unfinished();          // 办到或撤到一半、且没人占着的单号
    List<String> manual();              // 规则 6：待人工的单号
}
final class Saga {
    static final int MAX_FAILED_ROUNDS = 5;
    private final Map<StepId, Step> table = new LinkedHashMap<>();
    private final Ledger ledger; private final Duration lease; private final Consumer<Trip> notifyDone;
    Saga(List<Step> steps, Ledger ledger, Duration callTimeout, Duration lease, Consumer<Trip> notifyDone) {
        this.ledger = ledger; this.lease = lease; this.notifyDone = notifyDone;
        if (lease.compareTo(callTimeout.multipliedBy(2)) < 0) throw new IllegalStateException("租约太短"); // 规则 7
        for (Step s : steps) { // 规则 1：装配时查重名、缺撤销、漏步
            if (s.undo() == null && (s.noUndoReason() == null || s.noUndoReason().isBlank())) throw new IllegalStateException("没写撤销也没写理由: " + s.id());
            if (table.put(s.id(), s) != null) throw new IllegalStateException("步骤重复: " + s.id());
        }
        if (table.size() != StepId.values().length) throw new IllegalStateException("步骤表不全");
    }
    Result run(String no) { // 审批事务提交后调，扫描也调这个
        return exclusively(no, (token, b) -> switch (b.phase) {
            case DONE -> Result.DONE; case ROLLED_BACK -> Result.ROLLED_BACK; case MANUAL -> Result.NEEDS_MANUAL; case ROLLING_BACK -> rollback(token, b);
            case RUNNING -> b.entries.isEmpty() ? forward(token, b)
                    : b.entries.size() == table.size() && b.entries.stream().allMatch(e -> e.state() == State.DONE)
                    ? finish(token, b) : rollback(token, b); // 规则 7：办到一半的掉头，只差记完成的补记
        });
    }
    Result cancel(String no) { // 规则 4：客户退订、人工处理后重撤，和失败时用同一个 rollback
        return exclusively(no, (token, b) -> { if (b.phase == Phase.ROLLED_BACK) return Result.ROLLED_BACK;
            if (b.phase == Phase.MANUAL) b.failedRounds = 0;
            return rollback(token, b);
        });
    }
    Result resolve(String no, StepId step, String how) { // 规则 6：人在对方系统里处理掉了，标这一步已撤，再撤完其余的
        return exclusively(no, (token, b) -> {
            if (b.phase == Phase.ROLLED_BACK) return Result.ROLLED_BACK;
            int i = b.entries.stream().map(Entry::step).toList().indexOf(step);
            if (b.phase != Phase.MANUAL || i < 0 || b.entries.get(i).state() != State.UNDO_FAILED || how.isBlank()) throw new IllegalStateException("只能标待人工单子里撤不掉的步骤，并写处理记录");
            b.entries.set(i, new Entry(step, State.UNDONE, b.entries.get(i).ref(), "人工处理: " + how));
            return rollback(token, b); // 轮数不清零：还有撤不掉的就直接回到待人工
        });
    }
    void recover() { for (String no : ledger.unfinished()) { // 规则 7：启动时和定时调。扫描是最外层，连 Error 也记下，接着扫下一张
            try { run(no); } catch (RuntimeException | Error e) { log("恢复失败 " + no, e); } } }
    private Result forward(String token, Book b) {
        for (Step s : table.values()) {
            b.entries.add(new Entry(s.id(), State.INTENDED, null, null));
            ledger.save(token, b); // 规则 2：记完提交了才调外部
            String ref;
            try { ref = s.act().apply(b); }
            catch (RuntimeException failure) { log("办理失败 " + b.trip.tripNo() + " " + s.id(), failure); return rollback(token, b); } // 规则 4：失败当场掉头
            b.entries.set(b.entries.size() - 1, new Entry(s.id(), State.DONE, ref, null));
            ledger.save(token, b); // 规则 2：编号和「做完」一次写进去
        }
        return finish(token, b);
    }
    private Result finish(String token, Book b) {
        b.phase = Phase.DONE; ledger.save(token, b);
        try { notifyDone.accept(b.trip); } catch (RuntimeException e) { log("通知失败", e); } return Result.DONE; // 规则 8
    }
    private Result rollback(String token, Book b) {
        b.phase = Phase.ROLLING_BACK; ledger.save(token, b); // 规则 4：先落「回退中」
        boolean clean = true;
        for (int i = b.entries.size() - 1; i >= 0; i--) { // 规则 3：按序号倒着撤
            Entry e = b.entries.get(i);
            if (e.state() == State.UNDONE) continue;
            Consumer<Book> undo = table.get(e.step()).undo(); // 规则 5：INTENDED（结果不明）也撤
            State after = State.UNDONE; String why = null; // 规则 6：撤销返回了才记已撤；Error 不接，留给扫描
            try { if (undo != null) undo.accept(b); }
            catch (RuntimeException failure) {
                after = State.UNDO_FAILED; why = failure.toString(); clean = false; // 规则 6：原因落账
                log("撤销失败 " + b.trip.tripNo() + " " + e.step(), failure);
            }
            b.entries.set(i, new Entry(e.step(), after, e.ref(), why));
            ledger.save(token, b);
        }
        if (!clean) b.failedRounds++; b.phase = clean ? Phase.ROLLED_BACK : b.failedRounds < MAX_FAILED_ROUNDS ? Phase.ROLLING_BACK : Phase.MANUAL; // 规则 6：记一轮，没到上限留给扫描
        ledger.save(token, b); return clean ? Result.ROLLED_BACK : b.phase == Phase.MANUAL ? Result.NEEDS_MANUAL : Result.UNDOING;
    }
    private Result exclusively(String no, BiFunction<String, Book, Result> body) {
        if (ledger.find(no).isEmpty()) return Result.NOT_FOUND; String token = ledger.claim(no, lease).orElse(null); // 规则 7：同一单只进一个，认领后再读账
        if (token == null) return Result.BUSY;
        try { return body.apply(token, ledger.find(no).orElseThrow()); } finally { ledger.release(no, token); }
    }
    private static void log(String what, Throwable t) { System.getLogger("trip").log(System.Logger.Level.WARNING, what, t); }
}
// 规则 5：单号当幂等号。cancel/refund 对没订成的也返回成功，并记住单号已撤，拒绝之后迟到的同号请求
interface TravelDesk {
    String bookFlight(String no); void cancelFlight(String no, String ticketNo); // ticketNo 可能是 null
    String bookHotel(String no); void cancelHotel(String no);
    String charge(String no, String hotelOrderNo); void refund(String no);
}
final class TripApproval {
    static Saga assemble(TravelDesk d, Ledger ledger, Consumer<Trip> mail) {
        Function<Book, String> no = b -> b.trip.tripNo(); // 外部调用的幂等号
        return new Saga(List.of(
                new Step(StepId.FLIGHT, b -> d.bookFlight(no.apply(b)), b -> d.cancelFlight(no.apply(b), b.ref(StepId.FLIGHT)), null),
                new Step(StepId.HOTEL, b -> d.bookHotel(no.apply(b)), b -> d.cancelHotel(no.apply(b)), null),
                new Step(StepId.CHARGE, b -> d.charge(no.apply(b), b.ref(StepId.HOTEL)), b -> d.refund(no.apply(b)), null)),
                ledger, Duration.ofSeconds(10), Duration.ofSeconds(30), mail); // 10 秒超时要真的设在 TravelDesk 的实现上
    }
}
```

<!-- skel+ -->
```java
import java.time.*;
import java.util.*;
import java.util.function.*;
final class MemoryLedger implements Ledger { // 只给测试和单机演示用
    private record Lease(String token, Instant until, Duration length) {}
    private final Map<String, Book> books = new HashMap<>();
    private final Map<String, Lease> leases = new HashMap<>();
    private final Supplier<Instant> now; // 上线用数据库时间
    MemoryLedger(Supplier<Instant> now) { this.now = now; }
    public synchronized void create(Trip t) { books.putIfAbsent(t.tripNo(), new Book(t)); }
    public synchronized Optional<Book> find(String no) { return Optional.ofNullable(books.get(no)).map(Book::copy); }
    public synchronized Optional<String> claim(String no, Duration length) {
        if (!free(no)) return Optional.empty(); // 规则 7：没人占或已过期
        String token = UUID.randomUUID().toString();
        leases.put(no, new Lease(token, now.get().plus(length), length));
        return Optional.of(token);
    }
    public synchronized void save(String token, Book b) {
        String no = b.trip.tripNo();
        Lease l = leases.get(no);
        if (l == null || !l.token().equals(token)) throw new IllegalStateException("认领已经不是自己的"); // 规则 7
        leases.put(no, new Lease(token, now.get().plus(l.length()), l.length()));
        books.put(no, b.copy());
    }
    public synchronized void release(String no, String token) {
        if (leases.containsKey(no) && leases.get(no).token().equals(token)) leases.remove(no);
    }
    public synchronized List<String> unfinished() {
        return books.values().stream().filter(b -> b.phase == Phase.RUNNING || b.phase == Phase.ROLLING_BACK)
                .map(b -> b.trip.tripNo()).filter(this::free).toList();
    }
    public synchronized List<String> manual() {
        return books.values().stream().filter(b -> b.phase == Phase.MANUAL).map(b -> b.trip.tripNo()).toList();
    }
    private boolean free(String no) { Lease l = leases.get(no); return l == null || !now.get().isBefore(l.until()); }
}
```

### 边界情况

- 空输入或 null：单号是否合法由调用方先查。账上没有的单号返回 `NOT_FOUND`，不当成功。
- 重复或重入：办完的再 `run` 返回 `DONE`；撤过的再撤或再 `run` 返回 `ROLLED_BACK`。办理前撤回记成 `ROLLED_BACK`，之后不会再办。
- 并发：同一单第二个进来的拿到 `BUSY`，退订要过一会儿再来。租约过期被接手后，旧线程下一次写账抛错停下；它已经发出去的请求靠规则 5 挡。
- 失败或超时后结果不明：那一步和前面的一起撤。撤不掉返回 `UNDOING`，扫描接着撤；到 `MAX_FAILED_ROUNDS` 返回 `NEEDS_MANUAL`。对方接口能撤了调 `cancel`，轮数清零；人已手工处理掉的调 `resolve`。撤销抛 `Error` 不接、不记轮数，这一轮停在这一步，比它先做的几步也轮不到撤；每次扫描再试，不会转待人工，也不能用 `resolve`，要靠日志告警。转人工只记在账上、扫描不再碰，上线要有告警或报表盯 `MANUAL`。
- 数量或时间上限：撤销轮数有上限，单实例定时扫时后面几轮隔一个扫描间隔；多个实例各扫各的会隔得更短、轮数用得更快，要按上次尝试时间过滤；没有另做退避（要退避看 [X7](../x7/README.md)）。`unfinished` 上线要按上次处理时间排、分批取。
- 长时间运行：办到一半停下的选择撤，不接着往前做，因为最后那步做没做成不知道；业务上必须办成、各步都能按单号安全重做的，这里要改成往前续办，通用做法看 [X15](../x15/README.md)。记完「完成」、还没发通知就停了，通知不会补发。要等人或等回调才能算撤掉的，别放进这个循环，做成状态机（[X8](../x8/README.md)）。

### 和规格卡不一样的地方

- 框架做完才登记，也不记撤销失败：同步处理活动抛错是整个事务回滚。规格卡要求先记后做、撤不掉的记下来并继续撤其余的。业务代码听规格卡。
- 框架要流程图里显式抛补偿才撤，规格卡要求失败时引擎自动撤。业务代码听规格卡；需要「人决定撤不撤」时保留 `cancel` 这个显式入口。
- 框架按订阅创建时间倒排、撤销清单随实际做过什么而定；规格卡按静态表反序。这里照本页：步骤固定时两者一样，账本按递增序号倒着撤，有分支时只撤实际走过的。
