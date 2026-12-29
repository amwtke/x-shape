# 没有状态图，每个操作进门先查状态（NeedsActiveTaskCmd）

[← 返回](README.md) · [规格卡](../../../shapes/examples/P02-statemachine.md) · 实例 [`Z14-01`](cases/Z14-01.md)、[`Z16-01`](cases/Z16-01.md)、[`Z01-09`](cases/Z01-09.md)，部分

部分在哪：没有声明出来的状态图。守卫是各命令里的 `if`，走法靠各命令直接给字段赋值。

## 什么时候照它写

对象上有很多操作（认领、办结、委派、转办、催办），多数不换状态，但在某些状态下一律不让做。业务例子：报销单被挂起以后，审批、转办、催办一律不让做，恢复以后才行。
什么时候别用：走法能事先画成图、要分支和回头，照 [规格卡](../../../shapes/examples/P02-statemachine.md) 的声明式状态机。

## 框架固定的流程

多数改任务的命令继承一个基类。基类按固定顺序查：编号非空、对象存在、没删、没挂起。全过了才调子类。

<!-- src: modules/flowable-engine/src/main/java/org/flowable/engine/impl/cmd/NeedsActiveTaskCmd.java:52-65 -->
```java
        if (task == null) {
            throw new FlowableObjectNotFoundException("Cannot find task with id " + taskId, Task.class);
        }

        if (task.isDeleted()) {
            throw new FlowableException(task + " is already deleted");
        }

        if (task.isSuspended()) {
            throw new FlowableException(getSuspendedTaskExceptionPrefix() + " a suspended " + task);
        }

        return execute(commandContext, task);
    }
```

认领、委派、交还、指派办理人（`setAssignee`）都走这个基类。和具体操作有关的守卫写在各自的地方。认领：别人认走了就抛错，同一个人再认一次放过。

<!-- src: modules/flowable-engine/src/main/java/org/flowable/engine/impl/cmd/ClaimTaskCmd.java:56-63 -->
```java
            if (task.getAssignee() != null) {
                if (!task.getAssignee().equals(userId)) {
                    // When the task is already claimed by another user, throw
                    // exception. Otherwise, ignore this, post-conditions of method already met.
                    throw new FlowableTaskAlreadyClaimedException(task.getId(), task.getAssignee());
                }
                CommandContextUtil.getActivityInstanceEntityManager(commandContext).recordTaskInfoChange(task, clock.getCurrentTime());
                
```

委派把委派状态置成 `PENDING`。这种任务不能直接办结，要先交还：

<!-- src: modules/flowable-engine/src/main/java/org/flowable/engine/impl/util/TaskHelper.java:73-75 -->
```java
        if (taskEntity.getDelegationState() != null && taskEntity.getDelegationState() == DelegationState.PENDING) {
            throw new FlowableException("A delegated " + taskEntity + " cannot be completed, but should be resolved instead.");
        }
```

挂起和激活本身也有守卫。定义级和实例级的命令走工具类，重复切到当前状态直接抛错（实例级挂起对名下任务也调这个重载）：

<!-- src: modules/flowable-engine/src/main/java/org/flowable/engine/impl/persistence/entity/SuspensionStateUtil.java:55-59 -->
```java
    public static void setSuspensionState(TaskEntity taskEntity, SuspensionState state) {
        if (taskEntity.getSuspensionState() == state.getStateCode()) {
            throw new FlowableException("Cannot set suspension state '" + state + "' for " + taskEntity + "': already in state '" + state + "'.");
        }
        taskEntity.setSuspensionState(state.getStateCode());
```

单个任务的激活命令不继承基类，自己查。恢复后回到哪个业务状态，是从时间戳推出来的：

<!-- src: modules/flowable-engine/src/main/java/org/flowable/engine/impl/cmd/ActivateTaskCmd.java:58-73 -->
```java
        if (!task.isSuspended()) {
            throw new FlowableException(task + " is not suspended, so can't be activated");
        }
        
        Clock clock = processEngineConfiguration.getClock();
        Date updateTime = clock.getCurrentTime();
        task.setSuspendedTime(null);
        task.setSuspendedBy(null);
        if (task.getInProgressStartTime() != null) {
            task.setState(Task.IN_PROGRESS);
        } else if (task.getClaimTime() != null) {
            task.setState(Task.CLAIMED);
        } else {
            task.setState(Task.CREATED);
        }
        task.setSuspensionState(SuspensionState.ACTIVE.getStateCode());
```

## 实现者写什么

继承基类，实现带任务实体的 `execute`，按需改报错前缀（`getSuspendedTaskExceptionPrefix`）。只对这个操作有意义的前置条件写在自己的 `execute` 开头。任务实体带版本号，两个事务都改了同一行任务时，后提交的一方更新到 0 行，抛 `FlowableOptimisticLockingException`。版本号只在改或删任务行时比较：只读任务、写别处的命令，查完到提交之间别人把任务挂起，靠它发现不了（推断）。

## 写错了谁来拦

运行时拦：对象不存在、已删、已挂起、已被别人认领、委派中办结，各抛各的异常。

没有东西拦的：

- 要不要继承基类只是约定。新命令不继承，就得自己查。
- 走法没有声明，启动时查不出漏了哪个操作、哪个状态。
- `saveTask` 不经过基类，拿它改字段不查挂起。
- 交还不查任务是否在委派中；`setAssignee` 不做认领检查。

## 照着写

### 规则

1. 改这张单的每一条路径都走同一个入口：页面按钮、接口、超时扫描、后台改字段都算。写库方法只有入口能调。检查：全仓库搜写库方法，调用处只有一个。
2. 入口顺序固定：查存在、查挂起、查状态、查办理人，全过了才动字段。检查：任一项不过，库里一个字段都没变。
3. 每个操作允许哪些状态、挂起时能不能做，写成一张表，启动时查每个操作都有一行。表里没放行的一律拒绝，重复挂起、没挂起就恢复也在内。检查：加一个操作不填表，启动失败。
4. 挂起单独一个字段，不塞进业务状态。恢复只清这个字段，原状态还在。单下有子任务时，守卫读父单的挂起位，不抄到子任务上（子任务这部分骨架里没有）。检查：委派中挂起再恢复，仍是委派中。
5. 写回带版本号比较，更新到 0 行就报错让调用方重读。不换状态的操作（催办）也一样写回。检查：挂起和催办并发，催办消息不会在挂起提交之后才写进发件箱。
6. 认领和委派各有自己的前提：别人认走了拒绝，本人重复认领放过；委派中只能交还，交还只在委派中能做。检查：对没委派的单交还，被拒。
7. 通知、催办消息和状态写在同一个事务里落发件箱，事务提交后再发（发送器不在本页的代码里）。检查：写回失败时没有消息发出。

### 骨架

示意（Java 21）。`MemoryDocStore` 代替数据库。已编译，另用临时测试类跑过 14 个用例（含多线程抢认领、催办撞挂起）。没跑到：启动时表缺行的报错（规则 3 的后半）、子任务读父单挂起位、发件箱投递。

<!-- skel -->
```java
import java.util.*;
import java.util.concurrent.*;
import java.util.function.*;

enum Status { OPEN, DELEGATED, APPROVED, REJECTED }
enum Action { CLAIM, APPROVE, REJECT, TRANSFER, DELEGATE, RESOLVE, URGE, ESCALATE, SUSPEND, RESUME }

// 规则 4：挂起是单独一个字段
record Doc(String id, Status status, boolean suspended, String assignee, String owner, long version) {
    Doc with(Status s, String newAssignee, String newOwner) {
        return new Doc(id, s, suspended, newAssignee, newOwner, version);
    }
    Doc suspend(boolean on) { return new Doc(id, status, on, assignee, owner, version); }
}

record Allowed(Set<Status> from, boolean whenSuspended, boolean assigneeOnly) { }

interface DocStore {
    Doc load(String id);                       // 没有返回 null
    /** 同一事务：update ... set ... version=version+1 where id=? and version=?；改到 1 行才插发件箱 */
    boolean save(Doc next, long expectedVersion, List<String> outbox);
}

// 内存版数据库：上线换成真库，一次 save 就是一个事务
final class MemoryDocStore implements DocStore {
    private final Map<String, Doc> docs = new HashMap<>();
    final List<String> sent = new ArrayList<>();   // 发件箱，发送器另写
    synchronized void insert(Doc d) { docs.put(d.id(), d); }
    public synchronized Doc load(String id) { return docs.get(id); }
    public synchronized boolean save(Doc d, long expected, List<String> outbox) {
        Doc now = docs.get(d.id());
        if (now == null || now.version() != expected) return false;   // 规则 5
        docs.put(d.id(), new Doc(d.id(), d.status(), d.suspended(), d.assignee(), d.owner(), expected + 1));
        sent.addAll(outbox);                                          // 规则 7
        return true;
    }
}

final class Approval {
    private final DocStore store;
    private final Map<Action, Allowed> table = new EnumMap<>(Action.class);

    Approval(DocStore store) {
        this.store = Objects.requireNonNull(store);
        Set<Status> open = Set.of(Status.OPEN), live = Set.of(Status.OPEN, Status.DELEGATED);
        table.put(Action.CLAIM, new Allowed(open, false, false));
        table.put(Action.APPROVE, new Allowed(open, false, true));
        table.put(Action.REJECT, new Allowed(open, false, true));
        table.put(Action.TRANSFER, new Allowed(open, false, true));
        table.put(Action.DELEGATE, new Allowed(open, false, true));
        table.put(Action.RESOLVE, new Allowed(Set.of(Status.DELEGATED), false, true)); // 规则 6
        table.put(Action.URGE, new Allowed(live, false, false));
        table.put(Action.ESCALATE, new Allowed(open, false, false));
        table.put(Action.SUSPEND, new Allowed(live, false, false));
        table.put(Action.RESUME, new Allowed(live, true, false));
        // 规则 3：启动时查每个操作都有一行
        for (Action a : Action.values())
            if (!table.containsKey(a)) throw new IllegalStateException("操作没填表 " + a);
    }

    // 规则 1：唯一的写入口
    private Doc execute(String id, Action action, String user, UnaryOperator<Doc> change, List<String> outbox) {
        Doc doc = store.load(Objects.requireNonNull(id));
        // 规则 2：存在、挂起、状态、办理人，全过了才改
        if (doc == null) throw new NoSuchElementException("没有这张单 " + id);
        Allowed rule = table.get(action);
        // 规则 3：挂起时只放行表里写明的；没挂起时不能做“恢复”
        if (doc.suspended() != rule.whenSuspended())
            throw new IllegalStateException(doc.suspended() ? "单子已挂起，不能 " + action : "单子没挂起，不能 " + action);
        if (!rule.from().contains(doc.status()))
            throw new IllegalStateException(doc.status() + " 不能 " + action);
        if (rule.assigneeOnly() && (user == null || !user.equals(doc.assignee())))
            throw new SecurityException(user + " 不是当前办理人");
        Doc next = change.apply(doc);
        // 规则 5：带版本比较；规则 7：消息和状态同一事务
        if (!store.save(next, doc.version(), outbox))
            throw new ConcurrentModificationException("刚被别人改过，请刷新 " + id);
        return next;
    }

    Doc claim(String id, String user) {
        Objects.requireNonNull(user);
        return execute(id, Action.CLAIM, user, d -> {
            // 规则 6：别人认走了拒绝，本人重复认领放过
            if (d.assignee() != null && !d.assignee().equals(user))
                throw new IllegalStateException("已被 " + d.assignee() + " 认领");
            return d.with(d.status(), user, d.owner());
        }, List.of());
    }
    Doc approve(String id, String user, boolean pass) {
        Status to = pass ? Status.APPROVED : Status.REJECTED;
        return execute(id, pass ? Action.APPROVE : Action.REJECT, user,
                d -> d.with(to, d.assignee(), d.owner()), List.of("结果 " + to + " " + id));
    }
    Doc transfer(String id, String user, String other) {
        Objects.requireNonNull(other);
        return execute(id, Action.TRANSFER, user, d -> d.with(d.status(), other, d.owner()), List.of("转给 " + other));
    }
    Doc delegate(String id, String user, String helper) {
        Objects.requireNonNull(helper);
        return execute(id, Action.DELEGATE, user, d -> d.with(Status.DELEGATED, helper, user), List.of("委派给 " + helper));
    }
    Doc resolve(String id, String user) {
        return execute(id, Action.RESOLVE, user, d -> d.with(Status.OPEN, d.owner(), null), List.of("已交还 " + id));
    }
    Doc urge(String id, String user) {   // 不换状态也要写回，版本号挡住并发挂起
        return execute(id, Action.URGE, user, d -> d, List.of("催办 " + id));
    }
    // 规则 1：定时扫描到期单也走入口
    Doc escalate(String id, String boss) {
        return execute(id, Action.ESCALATE, "system", d -> d.with(d.status(), boss, d.owner()), List.of("超时转给 " + boss));
    }
    Doc suspend(String id, String admin) { return execute(id, Action.SUSPEND, admin, d -> d.suspend(true), List.of()); }
    Doc resume(String id, String admin) { return execute(id, Action.RESUME, admin, d -> d.suspend(false), List.of()); }
}

final class ApprovalButtons {   // 调用方：业务拒绝转成页面提示
    static String onUrge(Approval approval, String id, String user) {
        try {
            approval.urge(id, user);
            return "已催办";
        } catch (IllegalStateException | ConcurrentModificationException e) {
            return e.getMessage();
        }
    }
}
```

### 边界情况

- 空输入或 null：单号、目标办理人为空直接抛错；单子不存在抛错。
- 重复或重入：重复挂起、重复恢复、重复审批都被表拒掉。连点两次催办会发两条；要限次，业务里在催办时加上次时间的判断。
- 并发：两人同时认领、挂起撞上审批，版本号或状态检查只让一方写进去，另一方收到提示。挂起也可能是输的那一方，管理员要重试。
- 失败或超时后结果不明：骨架里只写内存版的库。调用方超时后重读单子看结果。发件箱的投递和重投，骨架没有处理。
- 数量或时间上限：不涉及，一次只动一张单。批量挂起要分页逐张走入口。
- 长时间运行：挂起期间到期的超时，扫描时会被守卫拒掉。扫描要跳过挂起单。恢复后是否顺延期限，骨架没有处理。
- 权限：谁能认领、催办、挂起、超时升级，骨架没有处理，业务里在入口前查。

### 和规格卡不一样的地方

- 规格卡要求声明状态、事件、转移，`build()` 时查唯一性和可达性。这里的表只管「哪个状态能做哪个操作」，目标状态写在各操作里，查不了可达性。走法有分支、回头时，业务代码听规格卡。
- 框架的守卫散在基类和各命令里。业务代码照规格卡集中声明（规则 3）。
- 挂起这种「冻结一切、解冻还原」的开关，规格卡没有讲。这里照本页：单独一个字段，在入口统一挡，不给每个状态各画一个「已挂起」副本。
