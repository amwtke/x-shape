# 模板发新版、下架时换启动入口（BpmnDeploymentHelper）

[← 返回](README.md) · [规格卡](../../../shapes/S15-two-phase-lifecycle.md) · 实例 [`Z10-07`](cases/Z10-07.md)，部分 · [`Z17-04`](cases/Z17-04.md)，部分

## 什么时候照它写

一个模板有多个版本，外面有几种“自动开单”的入口：定时发起、收到消息发起、收到广播发起。入口只应指向一个版本。业务例子：付款审批模板发了第 3 版，每月定时发起和“收到付款申请”都要改走第 3 版；第 3 版下架，又要退回第 2 版。

什么时候别用：换的是进程内存里的一张表，没有版本并存、没有入口登记，照 [整张换新](../../own/x6/S11-swap-whole-table.md)。

## 框架固定的流程

发新版时，对每个定义做一次换指向：摘上一版的订阅，挂新版的订阅，撤定时再重排。这些都写数据库，和部署在同一个事务里。

<!-- src: modules/flowable-engine/src/main/java/org/flowable/engine/impl/bpmn/deployer/BpmnDeploymentHelper.java:172-178 -->
```java
        eventSubscriptionManager.removeObsoleteMessageEventSubscriptions(previousProcessDefinition);
        eventSubscriptionManager.removeObsoleteSignalEventSubscription(previousProcessDefinition);
        eventSubscriptionManager.removeOrUpdateObsoleteEventRegistryEventSubscription(previousProcessDefinition, processDefinition);
        eventSubscriptionManager.addEventSubscriptions(processDefinition, process, bpmnModel);

        timerManager.removeObsoleteTimers(processDefinition);
        timerManager.scheduleTimers(processDefinition, process);
```

旧版本本身不下线，按定义 ID 仍能发起。事件注册表里手工登记的订阅不删，改指到新版：

<!-- src: modules/flowable-engine/src/main/java/org/flowable/engine/impl/bpmn/deployer/EventSubscriptionManager.java:75-82 -->
```java
                    if (eventRegistryStartEvent.dynamic()) {
                        // for a dynamic, manual subscription behavior, we must not remove the old subscriptions, but rather update them
                        // to the newest process definition id, as they have been manually added before
                        updateOldEventSubscriptions(previousProcessDefinition, processDefinition, eventRegistryStartEvent.eventType(), eventRegistryStartEvent.activityId());
                    } else {
                        // for a static starting behavior, we always remove the old subscription and recreate it with the new definition
                        removeObsoleteEventSubscriptions(previousProcessDefinition, eventRegistryStartEvent.eventType());
                    }
```

删部署时先摘这一版的订阅和定时；只有删的是最新版，才把上一版的入口接回来：

<!-- src: modules/flowable-engine/src/main/java/org/flowable/engine/impl/repository/DeploymentProcessDefinitionDeletionManagerImpl.java:111-117 -->
```java
    protected void restorePreviousStartEventsIfNeeded(ProcessDefinition processDefinition) {
        ProcessDefinitionEntity latestProcessDefinition = findLatestProcessDefinition(processDefinition);
        if (latestProcessDefinition != null && processDefinition.getId().equals(latestProcessDefinition.getId())) {

            // Try to find a previous version (it could be some versions are missing due to deletions)
            ProcessDefinition previousProcessDefinition = findNewLatestProcessDefinitionAfterRemovalOf(processDefinition);
            if (previousProcessDefinition != null) {
```

删除没有“先停收、等在用的走完”这一段。级联删时直接删实例；不级联时靠数据库外键挡住整次删除。

<!-- src: modules/flowable-engine/src/main/java/org/flowable/engine/impl/persistence/entity/DeploymentEntityManagerImpl.java:57-65 -->
```java
        if (cascade) {
            deleteProcessInstancesForProcessDefinitions(processDefinitions);
            deleteHistoricTaskEventLogEntriesForProcessDefinitions(processDefinitions);
        }

        for (ProcessDefinition processDefinition : processDefinitions) {
            engineConfiguration.getProcessDefinitionDeploymentDeletionManager()
                    .deleteDefinitionForDeployment(processDefinition, deploymentId);
        }
```

## 实现者写什么

流程设计者在开始节点上声明定时、消息、信号或事件类型。代码里不用写换指向，部署和删部署时框架自己做。要改做法，就换掉对应的管理器对象，或覆盖删除管理器里的 protected 方法。

发新版和删版本走的是两段代码：前者在部署器里，后者在删除管理器里自己再造一遍订阅。自己写时合成一个函数。

## 写错了谁来拦

部署时，同租户下别的启动订阅占了同名消息，整次部署抛异常回滚。信号不查重（一个广播本来就可以启动多个流程）。接回上一版这条路上没有这项查重。

<!-- src: modules/flowable-engine/src/main/java/org/flowable/engine/impl/bpmn/deployer/EventSubscriptionManager.java:201-207 -->
```java
        for (EventSubscriptionEntity eventSubscriptionEntity : subscriptionsForSameMessageName) {
            // throw exception only if there's already a subscription as start event
            if (eventSubscriptionEntity.getProcessInstanceId() == null || eventSubscriptionEntity.getProcessInstanceId().isEmpty()) { // processInstanceId != null or not empty -> it's a message related to an execution
                // the event subscription has no instance-id, so it's a message start event
                throw new FlowableException("Cannot deploy process definition '" + processDefinition.getResourceName()
                        + "': there already is a message event subscription for the message with name '" + messageName + "'. For " + eventSubscriptionEntity);
            }
```

## 照着写

### 规则

1. “从一个版本算出它的全部入口”只写一个函数，发版和退版都调它。检查：全库只有一处写入口表的插入。
2. 版本入库、摘旧、挂新在同一个事务里；缓存和通知放到提交后。检查：挂第二个入口时注入失败，旧版入口原样都在，新版查不到。
3. 摘入口按模板摘全部，不只摘“上一版”的。检查：连发三版后，每个模板的入口只指向一个版本。
4. 消息名被别的模板占着，整次发版或退版失败。检查：两个模板用同一个消息名，第二个发不出去，入口没变。
5. 下架的是当前版，同一事务里把入口接回剩下的最高可用版本；下架旧版不动入口。已下架的版本不算可用。检查：下架第 3 版后，消息开的单是第 2 版。
6. 下架分两步：先下架（任何途径都不能再开新单），在途单数为零才能删版本。检查：有在途单时删除被拒。
7. 定时器和消息触发时带着版本号，在开单的同一事务里核对这个入口还在。检查：换版后，旧的定时任务晚到，不开单。
8. 发版带上自己看到的当前版本号，对不上就拒绝；版本号只增不复用。检查：两人同时发版只成一个；删掉第 3 版后再发是第 4 版。

### 骨架

示意（Java 21）。已编译，另用临时测试类跑过 14 个用例（含多线程发版、换版撞开单）。没跑到：缓存刷新本身、多租户，以及真库上的唯一约束和行锁。

<!-- skel -->
```java
import java.util.*;
import java.util.function.*;

enum Kind { MESSAGE, SIGNAL, TIMER }
record Trigger(Kind kind, String name) {}
record Def(String key, int version, List<Trigger> triggers, boolean retired) {}
record Entry(Trigger trigger, String key, int version) {}
record Ticket(String id, String key, int version) {}

// 内存版数据库：上线换成真库，一次 tx 就是一个数据库事务
final class Db {
    static final class State {
        final Map<String, Def> defs = new HashMap<>();
        final Map<String, Integer> lastVersion = new HashMap<>();
        final Set<Entry> entries = new HashSet<>();
        final List<Ticket> running = new ArrayList<>();
        State copy() {
            State s = new State();
            s.defs.putAll(defs); s.lastVersion.putAll(lastVersion);
            s.entries.addAll(entries); s.running.addAll(running);
            return s;
        }
    }
    private State state = new State();
    synchronized <T> T tx(Function<State, T> work) {
        State draft = state.copy();
        T result = work.apply(draft);   // 规则 2：抛异常则草稿丢弃，什么都没变
        state = draft;
        return result;
    }
}

final class Templates {
    private final Db db;
    private final Consumer<String> afterCommit;
    Templates(Db db, Consumer<String> afterCommit) { this.db = db; this.afterCommit = afterCommit; }

    private static Optional<Def> current(Db.State s, String key) {
        return s.defs.values().stream()
                .filter(d -> d.key().equals(key) && !d.retired())
                .max(Comparator.comparingInt(Def::version));
    }
    private static void repoint(Db.State s, String key) {   // 规则 1：发版和退版都走这里
        s.entries.removeIf(e -> e.key().equals(key));       // 规则 3：按模板摘全部
        current(s, key).ifPresent(d -> {                    // 规则 5：接到最高的可用版本
            for (Trigger t : d.triggers()) {
                if (t.kind() == Kind.MESSAGE && s.entries.stream().anyMatch(e -> e.trigger().equals(t)))
                    throw new IllegalStateException("消息名已被占用: " + t.name());   // 规则 4
                s.entries.add(new Entry(t, d.key(), d.version()));
            }
        });
    }
    int publish(String key, List<Trigger> triggers, int seenVersion) {
        if (key == null || key.isBlank()) throw new IllegalArgumentException("模板编号为空");
        List<Trigger> list = List.copyOf(new LinkedHashSet<>(triggers));
        int version = db.tx(s -> {
            int now = current(s, key).map(Def::version).orElse(0);
            if (now != seenVersion) throw new IllegalStateException("模板已被别人改过");   // 规则 8
            int next = s.lastVersion.merge(key, 1, Integer::sum);
            s.defs.put(key + ":" + next, new Def(key, next, list, false));
            repoint(s, key);
            return next;
        });
        afterCommit.accept(key);   // 规则 2：提交后才通知
        return version;
    }
    void retire(String key, int version) {
        boolean changed = db.tx(s -> {
            Def d = need(s, key, version);
            if (d.retired()) return false;
            boolean wasCurrent = current(s, key).map(c -> c.version() == version).orElse(false);
            s.defs.put(key + ":" + version, new Def(key, version, d.triggers(), true));   // 规则 6：第一步
            if (wasCurrent) repoint(s, key);                // 规则 5：下架旧版不动入口
            return true;
        });
        if (changed) afterCommit.accept(key);
    }
    void finish(Ticket t) { db.tx(s -> s.running.remove(t)); }   // 单据办完才离开在途
    void delete(String key, int version) {
        db.tx(s -> {
            if (!need(s, key, version).retired()) throw new IllegalStateException("先下架");
            if (s.running.stream().anyMatch(t -> t.key().equals(key) && t.version() == version))
                throw new IllegalStateException("还有在途单据");   // 规则 6：第二步
            return s.defs.remove(key + ":" + version);
        });
    }
    private static Def need(Db.State s, String key, int version) {
        Def d = s.defs.get(key + ":" + version);
        if (d == null) throw new IllegalArgumentException("没有这个版本");
        return d;
    }
    private static Ticket open(Db.State s, String key, int version) {
        if (need(s, key, version).retired()) throw new IllegalStateException("版本已下架");   // 规则 6
        Ticket t = new Ticket(UUID.randomUUID().toString(), key, version);
        s.running.add(t);
        return t;
    }
    // 调用方：定时任务、消息消费者拿着登记时的 Entry 来开单
    Optional<Ticket> fire(Entry e) {
        return db.tx(s -> s.entries.contains(e)             // 规则 7：同一事务里核对
                ? Optional.of(open(s, e.key(), e.version())) : Optional.<Ticket>empty());
    }
    List<Ticket> onEvent(Trigger trigger) {
        return db.tx(s -> s.entries.stream().filter(e -> e.trigger().equals(trigger))
                .map(e -> open(s, e.key(), e.version())).toList());
    }
}

class Demo {
    public static void main(String[] args) {
        Templates t = new Templates(new Db(), key -> System.out.println("已更新 " + key));
        Trigger asked = new Trigger(Kind.MESSAGE, "付款申请");
        int v1 = t.publish("pay", List.of(asked), 0);
        int v2 = t.publish("pay", List.of(asked, new Trigger(Kind.TIMER, "每月1日")), v1);
        t.retire("pay", v2);
        System.out.println(t.onEvent(asked));   // 开的是第 1 版
    }
}
```

### 边界情况

- 空输入或 null：模板编号为空直接抛错；入口清单为 null 抛错；空清单表示这一版没有自动入口，旧版的入口照样摘掉。
- 重复或重入：下架两次第二次无事发生，也不再通知。同一条消息投两遍会开两张单，骨架没有处理，业务里按消息编号去重。
- 并发：内存版一把锁。真库里版本表要有（模板, 版本）唯一约束，消息入口按消息名唯一约束，开单和下架要对版本行加锁，否则核对和写入之间有缝。
- 失败或超时后结果不明：发版提交超时或提交后的通知抛错，先查当前版本和内容再决定重发；带着旧的版本号重发会被拒，不会发出两版。例外：这中间那一版又被下架，当前版本号退回原值，旧请求会通过；要挡住，另给模板一个只增的修订号（骨架没有处理）。
- 退版失败：要接回的旧版消息名已被别的模板占走时，下架当前版整个失败。急着停用时先解决重名，骨架没有处理。
- 时间上限：定时触发的下一次时间、错过补不补，骨架没有处理。
- 按业务单号手工登记的订阅：骨架没有处理。业务里要单独存，发版时改指向而不是删掉重建，退版时改指回去。
- 多租户：模板编号带上租户。

### 和规格卡不一样的地方

- 规格卡讲内存对象，用引用计数等使用者走完。这里使用者是在途单据，跨重启存在，用数据库查在途数代替计数。这里照本页。
- 规格卡下线只有撤入口和释放。本页多一步“接回上一版”，是版本化模板特有的。这里照本页。
- 规格卡是撤掉对外入口后不再放人进来。框架发新版只换启动订阅，旧版按定义 ID 仍能发起。要停用某版，业务代码听规格卡：下架后任何途径都不开新单（规则 6）。
- 框架删定义时不等在途单，级联删会连实例一起删。业务代码听规格卡：先下架，在途为零再删。
