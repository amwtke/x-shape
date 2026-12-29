# 等回调：订阅落库，事件来了逐个唤醒（EventSubscription）
[← 返回](README.md) · [规格卡](../../../shapes/S20-notifier-chain.md) · 实例 [`Z08-12`](cases/Z08-12.md)、[`Z07-03`](cases/Z07-03.md)、[`Z14-03`](cases/Z14-03.md)、[`Z12-04`](cases/Z12-04.md)、[`Z19-08`](cases/Z19-08.md)、[`Z20-07`](cases/Z20-07.md)，部分

## 什么时候照它写

流程停下来等一件外面的事，等的时间可能几天，中间会重启、换机器。做法是把「我在等什么」落成一行订阅；事情来了按名字加关联键查出全部订阅，挨个唤醒，唤醒过的撤掉。
例子：订单流程停在「等付款」，付款回调带着订单号来了，把等这个订单号的流程都唤醒。
什么时候别用：听的人是启动时就定好的几个模块、当场通知即可，用 [发事件通知大家](../../spring/x12/S20-application-event.md)；回调要验签、去重再办一件事，先看 [对方的通知](../../own/x8/S54-callback-inbox.md)。

## 框架固定的流程

**登记**：流程走到节点时写一行订阅。事件类型、执行号、租户，加上由节点上的关联参数算出的关联键（`configuration`）。

<!-- src: modules/flowable-engine/src/main/java/org/flowable/engine/impl/bpmn/behavior/ReceiveEventTaskActivityBehavior.java:68-81 -->
```java
        EventSubscriptionEntity eventSubscription = (EventSubscriptionEntity) processEngineConfiguration.getEventSubscriptionServiceConfiguration()
                .getEventSubscriptionService().createEventSubscriptionBuilder()
                    .eventType(eventDefinitionKey)
                    .executionId(executionEntity.getId())
                    .processInstanceId(executionEntity.getProcessInstanceId())
                    .activityId(executionEntity.getCurrentActivityId())
                    .processDefinitionId(executionEntity.getProcessDefinitionId())
                    .scopeType(ScopeTypes.BPMN)
                    .tenantId(executionEntity.getTenantId())
                    .configuration(CorrelationUtil.getCorrelationKey(BpmnXMLConstants.ELEMENT_EVENT_CORRELATION_PARAMETER, commandContext, executionEntity))
                    .create();

        CountingEntityUtil.handleInsertEventSubscriptionEntityCount(eventSubscription);
        executionEntity.getEventSubscriptions().add(eventSubscription);
```

登记端不止这一处：消息、信号的捕获节点各写各的行；进入流程或子流程时，里面事件子流程等的东西也先写下。按关联参数订阅「启动流程」是另一路：参数名必须是事件模型声明过的，再生成键。这种订阅长期有效，删除要另发命令。

**投递**：事件注册表按事件类型加关联键查订阅。事件带几个关联参数，就把它们的非空组合各算一个键；没带关联键的订阅也一起查出来。

<!-- src: modules/flowable-event-registry/src/main/java/org/flowable/eventregistry/impl/consumer/BaseEventRegistryEventConsumer.java:159-175 -->
```java
            EventSubscriptionQuery eventSubscriptionQuery = createEventSubscriptionQuery()
                .eventType(eventInstance.getEventKey())
                .scopeType(scopeType);

            if (!correlationKeys.isEmpty()) {

                Set<String> allCorrelationKeyValues = correlationKeys.stream().map(CorrelationKey::getValue).collect(Collectors.toSet());

                eventSubscriptionQuery.or()
                    .withoutConfiguration()
                    .configurations(allCorrelationKeyValues)
                    .endOr();

            } else {
                eventSubscriptionQuery.withoutConfiguration();

            }
```

查出来逐个处理。代码注释写明：查是一个事务，每个订阅各自执行，没有总事务。

<!-- src: modules/flowable-engine/src/main/java/org/flowable/engine/impl/eventregistry/BpmnEventRegistryEventConsumer.java:93-98 -->
```java
        for (EventSubscription eventSubscription : eventSubscriptions) {
            EventConsumerInfo eventConsumerInfo = new EventConsumerInfo(eventSubscription.getId(), eventSubscription.getExecutionId(),
                    eventSubscription.getProcessDefinitionId(), ScopeTypes.BPMN);
            handleEventSubscription(runtimeService, eventSubscription, eventInstance, correlationKeys, eventConsumerInfo);
            eventRegistryProcessingInfo.addEventConsumerInfo(eventConsumerInfo);
        }
```

**唤醒后撤掉**：等待节点被触发时，删掉这个执行上同一事件类型的订阅，再往下走。不打断的边界事件和启动订阅不这样撤，订阅留着继续收。

<!-- src: modules/flowable-engine/src/main/java/org/flowable/engine/impl/bpmn/behavior/ReceiveEventTaskActivityBehavior.java:99-106 -->
```java
        for (EventSubscriptionEntity eventSubscription : eventSubscriptions) {
            if (Objects.equals(eventDefinitionKey, eventSubscription.getEventType())) {
                eventSubscriptionService.deleteEventSubscription(eventSubscription);
                CountingEntityUtil.handleDeleteEventSubscriptionEntityCount(eventSubscription);
            }
        }

        super.leave(execution);
```

**信号**是另一种投递：按名字查全部订阅，不看关联键，只处理全局范围的。查询的 SQL 没有排序，挂起实例的订阅被条件滤掉。同步投递在同一条命令里，一个出错整条回滚；也可以逐个转成异步作业。

<!-- src: modules/flowable-eventsubscription-service/src/main/resources/org/flowable/eventsubscription/service/db/mapping/entity/EventSubscription.xml:240-249 -->
```xml
    select * 
    from ${prefix}ACT_RU_EVENT_SUBSCR EVT
    left outer join ${prefix}ACT_RU_EXECUTION EXC on EVT.EXECUTION_ID_ = EXC.ID_
    where EVENT_TYPE_ = 'signal'
      and EVENT_NAME_ = #{parameter.eventName, jdbcType=NVARCHAR}
      and (
       (EVT.EXECUTION_ID_ is null) 
       or 
       (EVT.EXECUTION_ID_ is not null AND EXC.SUSPENSION_STATE_ = 1) 
      )
```

## 实现者写什么

流程作者在节点上声明事件键、关联参数、输出参数。调用方给事件内容，或信号名、变量、是否异步。订阅行的增删由引擎做。

自己照着写时要知道这几样：

- 几个订阅的先后没有规定。
- 订阅方不能声明自己出错算不算数。事件注册表那条循环里没有 `try`，一个抛错，后面的这一次就轮不到。
- 一个订阅没有关联键，同一事件类型的每个事件都会叫到它。
- 订阅是等到了节点才写的（和走到节点在同一个事务）。事件比它早到，查不到它。
- 查订阅和唤醒分属不同事务，唤醒时只按执行号触发。上面这条投递路上没有记「这个事件办过了」，同一回调来两次怎么挡，自己写时按规则 5。

## 写错了谁来拦

- 事件键算不出值：抛 `FlowableException`。
- 启动订阅的参数名没在事件模型里声明：抛 `FlowableIllegalArgumentException`。
- 等待节点上的关联参数配错：只是键对不上、收不到，没有检查。
- 事件没有任何订阅处理：交给配置的「无人认领」消费者。信号没人订则什么也不发生。
- 指定执行抛信号而它没订：抛异常。

## 照着写

### 规则

1. 谁在听登记在册：订阅行只存处理者名字，处理者清单启动时定死；登记不认识的名字直接报错。检查：订阅 `"nobody"`，抛异常。
2. 关联键两端用同一个函数生成，去空白、归一；空键拒绝，不许有「什么都收」的订阅。检查：订单号传空串，登记和投递都抛错。
3. 先后定好：按处理者次序号，再按订阅号排序；次序号重复启动失败。检查：倒着登记，唤醒顺序不变。
4. 每个处理者事先声明出错时后面的还调不调（`CONTINUE` 或 `STOP`），投递返回报告。事件是既成事实，没人能否决它。检查：让第一个抛错，两种声明下第二个的调用次数分别是 1 和 0。
5. 每个订阅先原子抢占，处理成功才撤订阅，并按「处理者+对象+事件号」记下办过了。检查：同一回调投两次（含并发），处理者只跑一次。
6. 事件先落库再查订阅；一次性订阅要等这次的几个都登记完再补查已到的事件，另有定时扫描。检查：先投回调、后登记，订单照样往下走。
7. 失败有次数上限，到了就停在「待人工」，不无限重试。检查：处理者恒抛错，扫描十次只调三次。
8. 不再等了（取消、超时）要在同一事务里撤订阅。检查：取消后投回调，没有处理者被调。

### 骨架

示意，已编译，用内存实现跑过 23 个用例（Java 21），规则 1 到 8 都跑到，含两个回调并发投递、取消和回调并发。没有跑到：真数据库上的事务、回滚和进程中途退出。内存实现换成两张表（订阅表、已收事件表，外加「处理者+对象+事件号」唯一键）。上线时：登记订阅与改订单状态同一事务；「抢占、处理、撤订阅」同一事务，抢占是带状态条件的 `UPDATE`。处理抛错会回滚这个事务，失败次数要另开事务记。

<!-- skel -->
```java
import java.util.*;
import java.util.concurrent.ConcurrentHashMap;
import java.util.function.BiConsumer;
enum OnError { CONTINUE, STOP }
enum State { WAITING, RUNNING, PARKED }
enum EventType { PAID }
record Key(EventType event, String orderNo) {
    // 规则 2：登记和投递都经这里，空键拒绝
    static Key of(EventType event, String orderNo) {
        if (event == null || orderNo == null || orderNo.isBlank()) throw new IllegalArgumentException("关联键不能为空");
        return new Key(event, orderNo.strip().toUpperCase(Locale.ROOT));
    }
}
record Event(String id, Key key, long cents) {
    Event { if (id == null || id.isBlank() || key == null) throw new IllegalArgumentException("事件号和关联键不能为空"); }
}
record Sub(long seq, String handler, Key key, String target, boolean keep) {
    String doneKey(Event e) { return handler + "/" + target + "/" + e.id(); }
}
record Handler(String name, int order, OnError onError, BiConsumer<Sub, Event> run) {}
record Report(List<Long> woken, List<Long> failed, boolean stopped) {}

class Store {
    private static final class Row { Sub sub; State state = State.WAITING; int failures; }
    private final Map<Long, Row> rows = new LinkedHashMap<>();
    private final Map<String, Event> events = new LinkedHashMap<>();
    private final Set<String> done = new HashSet<>();
    private long next;

    synchronized void add(String handler, Key key, String target, boolean keep) {
        for (Row r : rows.values())
            if (r.sub.handler().equals(handler) && r.sub.key().equals(key) && r.sub.target().equals(target)) return;
        Row r = new Row(); rows.put(++next, r);
        r.sub = new Sub(next, handler, key, target, keep);
        // 长期订阅只收登记以后的事件，扫描时也不翻旧账
        if (keep) for (Event e : events.values()) if (e.key().equals(key)) done.add(r.sub.doneKey(e));
    }
    synchronized Event save(Event e) { return events.computeIfAbsent(e.id(), id -> e); }
    synchronized List<Event> events() { return List.copyOf(events.values()); }
    synchronized List<Sub> find(Key key) { return rows.values().stream().map(r -> r.sub).filter(s -> s.key().equals(key)).toList(); }
    synchronized boolean handled(Sub s, Event e) { return done.contains(s.doneKey(e)); }
    // 规则 5：只有一个调用者能把 WAITING 改成 RUNNING
    synchronized boolean claim(Sub s, Event e) {
        Row r = rows.get(s.seq());
        if (r == null || r.state != State.WAITING || handled(s, e)) return false;
        r.state = State.RUNNING; return true;
    }
    // 规则 5：办过的记录不跟订阅行走，撤掉后重新登记也不会重办
    synchronized void complete(Sub s, Event e) {
        done.add(s.doneKey(e));
        Row r = rows.get(s.seq());
        if (!s.keep()) rows.remove(s.seq());
        else if (r != null) { r.state = State.WAITING; r.failures = 0; }
    }
    // 规则 7：失败到上限就停下等人工
    synchronized void fail(Sub s, int limit) {
        Row r = rows.get(s.seq());
        if (r != null) r.state = ++r.failures >= limit ? State.PARKED : State.WAITING;
    }
    // 规则 8：放弃等待时撤掉这个对象的全部订阅
    synchronized void cancel(String target) { rows.values().removeIf(r -> r.sub.target().equals(target)); }
}

class Subscriptions {
    private final Map<String, Handler> handlers = new HashMap<>();
    private final Store store;

    // 规则 1、规则 3：清单启动时定死，名字和次序号都不许重
    Subscriptions(Store store, List<Handler> list) {
        this.store = store;
        Set<Integer> orders = new HashSet<>();
        for (Handler h : list)
            if (handlers.put(h.name(), h) != null || !orders.add(h.order())) throw new IllegalStateException("处理者重名或次序号重复: " + h.name());
    }
    void sweep() { store.events().forEach(this::wake); }
    void cancel(String target) { store.cancel(target); }
    void post(Event e) { store.save(e); }   // 处理者里再发事件用它：只落库，扫描时投
    // 规则 6：先落库，再查订阅；同一事件号以第一次存下的为准
    Report deliver(Event incoming) { return wake(store.save(incoming)); }

    void subscribe(Key key, String target, boolean keep, String... names) {
        // 规则 1：不认识的名字当场报错，一行也不写
        for (String n : names) if (!handlers.containsKey(n)) throw new IllegalArgumentException("没有处理者 " + n);
        for (String n : names) store.add(n, key, target, keep);
        // 规则 6：事件可能比订阅早到，全部登记完再补查，次序才不受登记先后影响
        if (!keep) for (Event e : store.events()) if (e.key().equals(key)) wake(e);
    }
    private Report wake(Event e) {
        List<Long> woken = new ArrayList<>(), failed = new ArrayList<>();
        // 规则 3：不靠库返回的次序
        Comparator<Sub> order = Comparator.comparingInt(s -> handlers.get(s.handler()).order());
        for (Sub s : store.find(e.key()).stream().sorted(order.thenComparingLong(Sub::seq)).toList()) {
            Handler h = handlers.get(s.handler());
            if (store.handled(s, e)) continue;
            if (!store.claim(s, e)) {          // 别人在办，或在等人工
                if (h.onError() == OnError.STOP) return new Report(woken, failed, true); else continue;
            }
            try {
                h.run().accept(s, e);
                store.complete(s, e);
                woken.add(s.seq());
            } catch (RuntimeException ex) {
                store.fail(s, 3);
                failed.add(s.seq());
                System.getLogger("subs").log(System.Logger.Level.WARNING, "处理失败 " + s + " " + e, ex);
                // 规则 4：后面的还调不调，看事先的声明
                if (h.onError() == OnError.STOP) return new Report(woken, failed, true);
            } catch (Error err) {
                store.fail(s, 3);              // 不能让订阅一直停在 RUNNING
                throw err;
            }
        }
        return new Report(woken, failed, false);
    }
}

class OrderFlow {
    private final Map<String, String> status = new ConcurrentHashMap<>();
    private final Subscriptions subs = new Subscriptions(new Store(), List.of(
            new Handler("resume-order", 10, OnError.STOP, this::resume),
            new Handler("notify-buyer", 20, OnError.CONTINUE, (s, e) -> System.out.println("已收款 " + s.target()))));

    void waitForPayment(String orderNo) {
        Key key = Key.of(EventType.PAID, orderNo);
        if (status.putIfAbsent(key.orderNo(), "等付款") != null) return;   // 一笔订单只进一次等待
        subs.subscribe(key, key.orderNo(), false, "resume-order", "notify-buyer");
    }
    Report onPaymentCallback(String txnId, String orderNo, long cents) { return subs.deliver(new Event(txnId, Key.of(EventType.PAID, orderNo), cents)); }
    void sweep() { subs.sweep(); }   // 挂到定时任务上
    void cancel(String orderNo) {
        String no = Key.of(EventType.PAID, orderNo).orderNo();
        // 规则 8：还在等才能取消；改状态和撤订阅要在同一事务
        if (status.replace(no, "等付款", "已取消")) subs.cancel(no);
    }
    String statusOf(String orderNo) { return status.get(Key.of(EventType.PAID, orderNo).orderNo()); }
    private void resume(Sub s, Event e) { if (!status.replace(s.target(), "等付款", "待发货")) throw new IllegalStateException("订单状态不对"); }
}
```

### 边界情况

- 空输入：订单号、事件号为空或事件类型为 null，抛错。
- 重复回调：同一事件号只办一次。换了事件号的重复付款，订阅已撤，不会再办，但要靠对账发现这笔钱。重复调 `waitForPayment` 直接返回。
- 回调先到：事件留着，登记时补查。长期订阅（收到一次起一个流程）不补查历史事件。
- 并发：抢占是原子的。撞上别人在办的订阅，这次跳过（`STOP` 的连后面的一起），报告里 `stopped` 为真；没办的靠扫描补上，所以扫描必须挂上。
- 没人订阅：报告是空的，事件仍在库里。业务里要对「很久没人认领的事件」告警。
- 失败：三次后停在待人工。`STOP` 的订阅停住时，排它后面的一直不调。人工放行的入口骨架没有处理。
- 结果不明：处理者调外部系统超时，骨架按失败重试，所以处理者要能重做。进程在处理中崩掉，靠数据库事务回滚放开抢占（内存实现做不到）。
- 处理者里又发事件：用 `post` 只落库，交给扫描去投。在处理者里直接调 `deliver` 会插队当场处理。
- 长时间运行：已收事件和「办过了」记录只增不减，业务里要按期归档；`sweep` 要改成只扫还有订阅的键。

### 和规格卡不一样的地方

- 规格卡的订阅者启动时登记、之后链不变。这里**照本页**：处理者清单启动时定死，订阅行（谁在等哪个订单）运行时增删。
- 规格卡有可否决事件和回滚事件。本页只有事实事件，付款已经发生。要在动手前否决，用 S22。
- 框架不排序、订阅方不能声明出错算不算数。**听规格卡**，按规则 3、4 写。
- 规格卡要求不靠优先级表达「必须先于」。骨架里 `resume-order` 标了 `STOP`，它失败时通知先不发，这已经是一层先后依赖。**听规格卡**：真有依赖的两步写进同一个处理者，或改用 S08；订阅者之间不要互相指望。
