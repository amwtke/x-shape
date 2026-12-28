# 按排序键续页，记最后一个键（JdbcPagingItemReader）

[← 返回](README.md) · [构形说明](../../../shapes/X15-recovery-and-reconcile.md) · [规格卡](../../../shapes/S53-progress-cursor-resume.md) · 实例 [`Z10-03`](cases/Z10-03.md)，部分；同一种写法 [`Z12-09`](cases/Z12-09.md)，部分

## 什么时候照它写

大表分批处理，中途停了要接着做，而且表里有一个唯一、不变、能比大小的键。例子：按主键扫全部用户发账单通知、几百万行订单分批导出到数仓。

别用的情况：没有这样的键、靠「处理标记列」能认出哪些没做（直接按状态筛，不记位置，见 [S35 规格卡](../../../shapes/S35-desired-state-reconcile.md)）；写的是文件，还要处理多写出来的内容，另看 [截掉多写的输出](S53-truncate-output-on-restart.md)。位置怎么和业务写一起提交，看 [每块提交时存位置](S53-checkpoint-per-chunk.md)。

源表还在改、目标要保持一致的（比如不停机迁表），这页只管全量那一遍：处理过的行后来又改了、删了，续页读不回去，也不报错。增量要另做，看[和增量追赶合着用](#和增量追赶合着用)。那一节骨架的前提是源表有（或能加）版本列；加不了的没有骨架，照那一节写的改法做。

## 框架固定的流程

第一页用一条 SQL，以后各页用另一条，条件是「排序键大于上一页最后一行」。

<!-- src: spring-batch-infrastructure/src/main/java/org/springframework/batch/infrastructure/item/database/JdbcPagingItemReader.java:218-240 -->
```java
		else if (startAfterValues != null) {
			previousStartAfterValues = startAfterValues;
			if (logger.isDebugEnabled()) {
				logger.debug("SQL used for reading remaining pages: [" + remainingPagesSql + "]");
			}
			if (this.queryProvider.isUsingNamedParameters()) {
				query = namedParameterJdbcTemplate.query(remainingPagesSql,
						getParameterMap(parameterValues, startAfterValues), rowCallback);
			}
			else {
				query = getJdbcTemplate().query(remainingPagesSql, rowCallback,
						getParameterList(parameterValues, startAfterValues).toArray());
			}
		}
		else {
			query = Collections.emptyList();
		}

		// only move past the page once it has been read
		if (rowCallback.sortKeyValues != null) {
			this.startAfterValues = rowCallback.sortKeyValues;
		}
		results.addAll(query);
```

存位置时分两种：这一页读完了，存本页末键；读到一半，存上一页末键。读到一半那种，重启后靠已读条数在页内跳过；这一页里处理过的行要是从结果里消失了（删了、改得不再满足 `whereClause`），会跳过同页没处理的行。

<!-- src: spring-batch-infrastructure/src/main/java/org/springframework/batch/infrastructure/item/database/JdbcPagingItemReader.java:243-260 -->
```java
	@Override
	public void update(ExecutionContext executionContext) throws ItemStreamException {
		super.update(executionContext);
		if (isSaveState()) {
			if (isAtEndOfPage() && startAfterValues != null) {
				// restart on next page
				executionContext.put(getExecutionContextKey(START_AFTER_VALUE), startAfterValues);
			}
			else if (previousStartAfterValues != null) {
				// restart on current page
				executionContext.put(getExecutionContextKey(START_AFTER_VALUE), previousStartAfterValues);
			}
		}
	}

	private boolean isAtEndOfPage() {
		return getCurrentItemCount() % getPageSize() == 0;
	}
```

页号和页内下标是用已读条数除页大小算出来的。页大小一改，算出来的位置就和存下的键对不上。

<!-- src: spring-batch-infrastructure/src/main/java/org/springframework/batch/infrastructure/item/database/AbstractPagingItemReader.java:165-175 -->
```java
	@Override
	protected void jumpToItem(int itemIndex) throws Exception {

		this.lock.lock();
		try {
			page = itemIndex / pageSize;
			current = itemIndex % pageSize;
		}
		finally {
			this.lock.unlock();
		}
```

算出的页号是 0 时走第一页的 SQL，存下的键用不上，纯按条数跳。

多个排序键时，条件展开成 `k1 > ?` 或 `k1 = ? AND k2 > ?`，所以键的顺序要固定（用 `LinkedHashMap`）：

<!-- src: spring-batch-infrastructure/src/main/java/org/springframework/batch/infrastructure/item/database/support/SqlPagingQueryUtils.java:228-240 -->
```java
			if (clause.length() > 0) {
				clause.append(" AND ");
			}
			clause.append(keys.get(i).getKey());

			if (keys.get(i).getValue() != null && keys.get(i).getValue() == Order.DESCENDING) {
				clause.append(" < ");
			}
			else {
				clause.append(" > ");
			}

			clause.append(provider.getSortKeyPlaceHolder(keys.get(i).getKey()));
```

读 Kafka 的 `KafkaItemReader` 是同一种写法，位置是每个分区的偏移。重启时用步骤上下文里存的偏移覆盖配置的起点，再 `seek`。消费组位点只是旁路，在业务事务提交之前就提交了：

<!-- src: spring-batch-infrastructure/src/main/java/org/springframework/batch/infrastructure/item/kafka/KafkaItemReader.java:233-247 -->
```java
	public void update(ExecutionContext executionContext) {
		if (this.saveState) {
			Map<String, Long> offsets = new HashMap<>();
			for (Map.Entry<TopicPartition, Long> entry : this.partitionOffsets.entrySet()) {
				offsets.put(String.valueOf(entry.getKey().partition()), entry.getValue());
			}
			executionContext.put(TOPIC_PARTITION_OFFSETS, offsets);
		}
		if (this.polledSinceOpen && this.consumerRecords != null && !this.consumerRecords.hasNext()) {
			this.kafkaConsumer.commitSync();
		}
		else if (!this.offsetsToCommit.isEmpty()) {
			this.kafkaConsumer.commitSync(this.offsetsToCommit);
		}
	}
```

## 实现者写什么

- `JdbcPagingItemReader`：`selectClause`、`fromClause`、`whereClause`、`sortKeys`（列名到升降序）、`pageSize`、`rowMapper`、部件名。排序键的列要出现在查询结果里。
- `KafkaItemReader`：消费者属性、主题、分区清单；起点可用 `setPartitionOffsets` 指定，重启时以存下的为准。
- 两者都有 `saveState` 开关，关掉就不能续做。`JdbcPagingItemReader` 的类注释要求多线程用时关掉；`KafkaItemReader` 不是线程安全的。
- `KafkaItemReader` 的消费者属性：类注释建议 `enable.auto.commit=false`。再设 `auto.offset.reset=none`，存下的偏移在服务端已清掉时报错，不悄悄跳到最新（这一句是 Kafka 客户端行为，本仓库源码里看不到，推断）。

## 写错了谁来拦

- 启动时，排序键只查非空（`AbstractSqlPagingQueryProvider.java:203`）。
- 排序键是否唯一、是否会变、两次运行页大小是否一致：没人查。唯一性只写在类注释里（`JdbcPagingItemReader.java:45`）。键不唯一时，页边界上同键的行会漏掉。
- 插到已记键之前的新行读不到，不报错。
- `KafkaItemReader` 只在构造时查必填属性和分区非空；日志已被清理、分区清单变了，这个类不做专门处理。

## 照着写

### 规则

1. 排序键唯一、非空、不改；业务字段不唯一就在末尾补主键（如 `created_at, id`）。按时间排序还要防晚提交的行，见规则 3。检查：表结构上有主键或唯一约束，且这些列没有更新语句。
2. 下一页的条件是「键大于已提交的最后一个键」，不用 `OFFSET`。检查：SQL 里没有 `OFFSET`；中途删掉已处理的行再续跑，不漏行。
3. 处理范围在第一次启动时定死（上界键或截止时间），续跑沿用。检查：跑到一半插入新行，本次不处理它，下次任务处理它。键不是按提交顺序增长时（自增号先取后提交、时间戳），上界取「创建时间早于现在减余量」的最大键。这只在键和创建时间同序时成立（比如自增号和创建时间在插入那一刻由库一起给），这时余量长于写入方事务的最长时长；创建时间取事务开始时间的（PostgreSQL 的 `now()`），余量要长于两倍。序列按会话缓存、应用自己填时间、多台机器发号、补录历史数据时两者不同序，照样漏行：停写后再定上界，或照合着用记变更。
4. 位置和这一批的业务写在同一次提交里前进；一行都没取到时位置不变。检查：提交前杀进程，重启后整批重做，库里没有重复。
5. 用框架读器时，块大小取页大小的整数倍，两次运行页大小不改。骨架直接记本批末键，没有页内跳过，批大小可以改。检查：读配置；骨架里换批大小续跑结果一样。
6. 发短信、调接口这类事务外的动作，带由行主键派生的幂等键。检查：发完、提交前杀进程，重启后对方只认一次。
7. 启动先占任务，同一时刻只有一个执行者；写位置时带版本条件。提交结果不明时，下面三条都成立的可以自己续：业务写和位置在同一个事务；版本条件在这个事务里核对，对不上整批回滚；事务外动作没有，或带幂等键（停机没超过对方记键的期限）。做法是带版本条件把任务放开（版本号加一），下次读库里的位置接着做。缺一条就记 `UNKNOWN`（不比版本号），拒绝续做，人查业务表和进度行（两块骨架按三条都成立写，里面没有这个状态）。和[每块提交时存位置](S53-checkpoint-per-chunk.md)规则 5 是一个意思。检查：第二个启动被拒；被接手的旧执行者提交失败；模拟「提交了但没收到结果」和「没提交上」，再启动后结果和一次跑完相同。
8. 读器开着 `saveState`、有唯一的部件名、单线程读。检查：读配置。（不在骨架里）
9. `批大小 × 单条最长耗时 + 提交耗时 < 单批事务时限`，装配时就算。读在事务外、整批一条语句写的，按单条乘没有意义，直接估一批写入加提交的最长耗时。检查：把批大小配到超过时限，装配失败。

规则 10 到 13 只在源表还在改、目标要保持一致时用，落点在[和增量追赶合着用](#和增量追赶合着用)的骨架里。

10. 先记变更，后跑全量：所有写入方都在记了、开始记之前开着的事务都结束了，才许启动全量。进度行存下开跑时变更记录的代次，续跑、每一批、每轮增量都比对，对不上说明中间停过，不许接着跑。检查：没开始记就启动，报错；停记再开后续跑，报错。
11. 源表每行有版本号，每次更新加 1。全量和增量写目标都是「版本更高才写」，判断和写是同一条语句。版本列非空、缺省 0，每条写路径都要加（最好用触发器加），漏一条，那次修改就过不去。检查：增量写完新值后，再让全量写旧值，目标仍是新值。
12. 删除不把目标行物理删掉，记成删除记号，任何版本都盖不过它；主键删掉后不复用。检查：先应用删除，再让全量写删之前读到的旧行，这一行不会复活。
13. 增量先取标记、后读现状，目标提交了才清，只清自己取到的那几行标记。检查：读完现状、清标记之前再改一次，下一轮还会同步它。

### 骨架

示意，已编译，并用内存版跑过（Java 21）：发送前后、提交前后逐个模拟进程中断或抛错，换批大小续跑不漏；续跑期间插行删行；太新的行不进本次上界；批大小超过事务时限装配失败；旧执行者提交被拒；提交结果不明（提交上了、没提交上）后自己续完。真实数据库没有跑。

两块各是一个完整文件。分批处理抄第一块；迁表只抄第二块（在[和增量追赶合着用](#和增量追赶合着用)里）。

| 块（类名） | 管哪几条规则 | 能不能省 |
|---|---|---|
| 第一块 `UserTable`、`JobStore`、`NotifyJob`、`Limits` | 1–5、7、9 | 不能 |
| 第一块 `SmsGateway` | 6 | 没有事务外动作时省（迁表没有短信） |
| 第一块 `Limits` 里的 `lateCommit` | 3 | 键按提交顺序增长，或另有变更记录兜着时省（迁表属后一种） |
| 两块的 `Mem` 开头的类 | 无 | 只是演示，接真库时换掉 |
| 第二块 `OldOrders`、`NewOrders`、`FullCopy`、`CatchUp` | 1–5、7、9–13 | 不能 |

<!-- skel -->
```java
import java.time.*;
import java.util.*;

// 业务场景：按用户主键扫全表，给每个人发账单通知
record User(long id, String phone, Instant createdAt) {}

interface UserTable { // 规则 1：id 是主键，唯一、非空、不改
    long maxIdBefore(Instant cutoff); // 规则 3：select max(id) where created_at < ?（前提是 id 和 created_at 同序），没有返回 0
    List<User> page(long afterId, long upperId, int size); // 规则 2：where id > ? and id <= ? order by id limit ?
}

enum State { IDLE, RUNNING, DONE }
record Position(long lastId, long upperId, long version, State state) {}

// 进度表和通知记录在同一个库
interface JobStore {
    // 规则 7：没有就插入（靠唯一键）；IDLE 才改成 RUNNING、版本加一；DONE 原样返回；别的状态拒绝
    Position claim(String jobKey, long upperIdIfNew);
    // 规则 4：一个事务写通知记录和位置。规则 7：改进度行带 where version = ?，改到 0 行整批回滚；空批记 DONE
    Position commit(String jobKey, Position seen, List<User> batch);
    // 规则 7：一条语句：state='RUNNING' 且 version 等于 seen 或 seen+1（自己那次提交其实成了）才改回 IDLE、版本加一
    void release(String jobKey, Position seen);
    void recover(String jobKey, boolean confirmedDead); // 人确认原进程已退出才调：RUNNING 改 IDLE、版本加一
}

final class MemUsers implements UserTable {
    final NavigableMap<Long, User> rows = new TreeMap<>();
    public synchronized long maxIdBefore(Instant cutoff) {
        return rows.descendingMap().values().stream().filter(u -> u.createdAt().isBefore(cutoff))
                .mapToLong(User::id).findFirst().orElse(0);
    }
    public synchronized List<User> page(long afterId, long upperId, int size) {
        if (afterId >= upperId) return List.of();
        return rows.subMap(afterId, false, upperId, true).values().stream().limit(size).toList();
    }
}

final class MemJobStore implements JobStore { // 一把锁顶一个事务
    private final Map<String, Position> positions = new HashMap<>();
    final Set<Long> notified = new HashSet<>();
    public synchronized Position claim(String jobKey, long upperIdIfNew) {
        // 规则 3：上界只在第一次启动时定，续跑沿用库里的
        Position p = positions.computeIfAbsent(jobKey, k -> new Position(0, upperIdIfNew, 0, State.IDLE));
        if (p.state() != State.IDLE && p.state() != State.DONE) throw new IllegalStateException("别人占着: " + jobKey);
        return p.state() == State.DONE ? p : put(jobKey, p, p.lastId(), State.RUNNING);
    }
    public synchronized Position commit(String jobKey, Position seen, List<User> batch) {
        if (positions.get(jobKey).version() != seen.version()) throw new IllegalStateException("另一个执行者已推进: " + jobKey);
        for (User u : batch) notified.add(u.id());
        return batch.isEmpty() ? put(jobKey, seen, seen.lastId(), State.DONE) : put(jobKey, seen, batch.getLast().id(), State.RUNNING);
    }
    public synchronized void release(String jobKey, Position seen) {
        if (positions.get(jobKey).version() - seen.version() <= 1) recover(jobKey, true); // 只改 RUNNING 的
    }
    public synchronized void recover(String jobKey, boolean confirmedDead) {
        Position p = positions.get(jobKey);
        if (!confirmedDead) throw new IllegalStateException("没确认原进程已退出");
        if (p != null && p.state() == State.RUNNING) put(jobKey, p, p.lastId(), State.IDLE);
    }
    private Position put(String jobKey, Position old, long lastId, State state) {
        Position next = new Position(lastId, old.upperId(), old.version() + 1, state);
        positions.put(jobKey, next);
        return next;
    }
}

interface SmsGateway { void send(String idempotencyKey, String phone); } // 对方按键去重

// lateCommit 是上界的余量，长于写入方事务的最长时长
record Limits(int batchSize, Duration itemWorst, Duration commitCost, Duration txTimeout, Duration lateCommit) {
    Limits {
        if (batchSize <= 0) throw new IllegalArgumentException("批大小要大于 0");
        // 规则 9：用框架分块时，整批处理都在事务里
        if (itemWorst.multipliedBy(batchSize).plus(commitCost).compareTo(txTimeout) >= 0)
            throw new IllegalArgumentException("一批做不进事务时限");
    }
}

// 装配和调用：new NotifyJob(users, store, sms, new Limits(...)).run(账期)，定时任务或人工触发
final class NotifyJob {
    private final UserTable users;
    private final JobStore store;
    private final SmsGateway sms;
    private final Limits limits;

    NotifyJob(UserTable users, JobStore store, SmsGateway sms, Limits limits) {
        this.users = users;  this.store = store;  this.sms = sms;  this.limits = limits;
    }

    void run(String billMonth) {
        String jobKey = "bill-notify:" + billMonth;
        long max = users.maxIdBefore(Instant.now().minus(limits.lateCommit())); // 规则 3：留余量
        if (max == 0) return; // 规则 3：还没有够老的数据就不建任务，免得记成做完
        Position p = store.claim(jobKey, max);
        try {
            while (p.state() != State.DONE) {
                // 规则 5：位置是本批末键，和批大小无关
                List<User> batch = users.page(p.lastId(), p.upperId(), limits.batchSize());
                for (User u : batch) sms.send(jobKey + ":" + u.id(), u.phone()); // 规则 6：同一账期同一用户永远是同一个键
                p = store.commit(jobKey, p, batch); // 发送失败抛出时走不到这里，位置不动
            }
        } catch (RuntimeException e) { // 提交结果不明也走这里：规则 7 的三条都成立
            // 放开也失败（库连不上）就停在 RUNNING，走 recover；别盖掉原异常
            try { store.release(jobKey, p); } catch (RuntimeException again) { e.addSuppressed(again); }
            throw e;
        }
    }
}
```

### 和增量追赶合着用

下面这块自成一个文件：全量是 `FullCopy`，增量是 `CatchUp`，进度表放在目标库，和目标表同一事务。和第一块说法不一样时听这块的。增量取规格卡 [S34 待办标记与重做](../../../shapes/S34-dirty-mark-redo.md)：改一行就记一个待同步标记，同步时读现状覆盖目标。变更记录来自订阅（按提交顺序给出）时，看 [S53 规格卡](../../../shapes/S53-progress-cursor-resume.md)第 5 节的订阅变更记录场景，写目标照样守规则 11、12。

衔接顺序：先让所有写入方开始记变更（触发器，或应用在改数据的同一事务里记），再启动全量，全量占上任务后两路可以同时跑。晚提交的行和上界之后的新行都有标记，所以这时上界不用留规则 3 的余量。

代次（规则 10）：开记、停记只走一个脚本，开记时往旧库的小表写一个新号，停记时清掉。绕过脚本停开触发器，代次看不出来，迁移期间收掉这个权限。订阅变更记录的，订阅位点丢了重建算新一代。代次对不上：停两路，清空目标表、换任务键重跑（只换键不清表，中断期间源表删掉的行会留在目标里），或转人工比对。

源表加不了版本号时：一个线程轮流做「读一批全量、写完提交」和「跑完一轮增量」，前一步提交了才开始下一步，不分片；写目标改成无条件覆盖（留着 `version <` 这个条件，增量写不进去）；两种读都读主库。这样不会旧值盖新值：全量读到的值在下一轮增量之前就写完了，读之后的改动都有标记，后面的增量读现状再盖上去，没有别人能在中间写。执行者也只许一个：两步共用一个任务占用，每个写目标的事务都先改进度行（带版本条件、版本号加一），改到 0 行整批回滚，被接手的旧执行者迟到的写才进不来。下面的 `runOnce` 不占任务，照这种做法要改。这种改法只是推出来的，没有写成代码跑过。

示意，已编译，并用内存版跑过（Java 21）：增量先写、全量后写旧值；先删除、全量后写旧行；读现状后、清标记前又改一次；写目标抛错后标记还在；没开始记就启动被拒；停记再开后续跑和增量都被拒；提交结果不明后自己续完；增量和全量两个线程同时写。触发器和真实数据库没有跑。

<!-- skel -->
```java
import java.time.Duration;
import java.util.*;

// 业务场景：订单表从旧库迁到新库，旧库一直在写
// version 是旧表的行版本列，每次更新加 1；主键 id 唯一、非空、不改，删掉后不复用
record Order(long id, long version, String body) {}
// 规则 13：标记只记哪个订单；markNo 是标记行自己的主键，每改一次插一行
record Mark(long markNo, long orderId) {}
enum State { IDLE, RUNNING, DONE }
record Position(long lastId, long upperId, long epoch, long version, State state) {} // epoch：开跑时的代次

interface OldOrders {
    // 规则 10：这一代变更记录的号；没在记、写入方没全在记和加版本号、开记前的事务没结束，返回 0。停过再开要换号
    // 开记前的事务：PostgreSQL 查 pg_stat_activity.xact_start（账号要有 pg_read_all_stats，否则别人的是空）
    // 和 pg_prepared_xacts；MySQL 查 information_schema.innodb_trx.trx_started
    long captureEpoch();
    long maxId();                                          // select max(id)，空表返回 0
    List<Order> page(long afterId, long upperId, int size); // 规则 2：where id > ? and id <= ? order by id limit ?
    List<Mark> marks(int limit);                           // 取还没清的标记
    List<Order> readNow(Collection<Long> ids);             // 读主库的已提交现状；删掉的不返回
    void clear(List<Mark> done);                           // delete where mark_no in (...)
}

// 目标库：订单表和进度表在一个库。真实实现是带条件的 SQL，不许先查再写
interface NewOrders {
    Position find(String job);                             // 没有返回 null
    // 规则 7：没有就插入（靠唯一键）；IDLE 才改成 RUNNING、版本加一；DONE 原样返回；别的状态拒绝
    Position claim(String job, long upperIfNew, long epochIfNew);
    // 规则 4、5、7：一个事务。改进度行（last_id = 本批末键）带 where version = ?，改到 0 行整批回滚；
    // 同一事务按规则 11 写订单。空批记 DONE
    Position commit(String job, Position seen, List<Order> batch);
    // 规则 7：一条语句：state='RUNNING' 且 version 等于 seen 或 seen+1（自己那次提交其实成了）才改回 IDLE、版本加一
    void release(String job, Position seen);
    void recover(String job, boolean confirmedDead);       // 人确认原进程已退出才调：RUNNING 改 IDLE、版本加一
    // 规则 11，PostgreSQL：insert ... on conflict (id) do update set ... where new_orders.version < excluded.version
    // MySQL 的 on duplicate key update 带不了 where，要逐列用 if 判断，version 列放最后赋值
    void upsertIfNewer(List<Order> rows);
    void markDeleted(List<Long> ids);                      // 规则 12：留删除记号，版本取最大值；业务查询要滤掉它
}

// 装配和调用：new FullCopy(src, dst, ...).run(job) 跑全量；另一个定时任务反复调 CatchUp.runOnce(src, dst, job, limit)
record FullCopy(OldOrders src, NewOrders dst, int batchSize, Duration batchWriteWorst, Duration txTimeout) {
    FullCopy {
        // 规则 9：整批一条语句写，估的是一批写入加提交的最长耗时
        if (batchSize <= 0 || batchWriteWorst.compareTo(txTimeout) >= 0)
            throw new IllegalArgumentException("一批做不进事务时限");
    }
    void run(String job) {
        long epoch = src.captureEpoch();
        if (epoch == 0) throw new IllegalStateException("先开始记变更，再跑全量"); // 规则 10
        // 规则 3：有标记兜着，不留余量。空表也建任务，增量要拿里面的代次
        Position p = dst.claim(job, src.maxId(), epoch);
        try {
            CatchUp.checkCapture(src, p);
            while (p.state() != State.DONE) {
                p = dst.commit(job, p, src.page(p.lastId(), p.upperId(), batchSize));
                CatchUp.checkCapture(src, p);
            }
        } catch (RuntimeException e) { // 提交结果不明也走这里（规则 7），下次读库里的位置接着做
            try { dst.release(job, p); } catch (RuntimeException again) { e.addSuppressed(again); }
            throw e;
        }
    }
}

final class CatchUp {
    // 规则 10：代次对不上就是停过，那一段的改动没有标记
    static void checkCapture(OldOrders src, Position p) {
        if (src.captureEpoch() != p.epoch()) throw new IllegalStateException("变更记录停过，不能接着跑");
    }
    // 反复调，全量做完后也要调。抛错时标记还在，下一轮重做
    static int runOnce(OldOrders src, NewOrders dst, String job, int limit) {
        Position p = dst.find(job);
        if (p == null) throw new IllegalStateException("全量还没占任务");
        checkCapture(src, p);
        // 规则 13：先取标记后读现状。不要记「处理到第几号标记」，小号可能晚提交
        // 两步别放进一个更早定了快照的事务（MySQL 缺省隔离级别会读到旧值），标记却照样清掉
        List<Mark> marks = src.marks(limit);
        if (marks.isEmpty()) return 0;
        Set<Long> ids = new LinkedHashSet<>();
        for (Mark m : marks) ids.add(m.orderId());
        List<Order> now = src.readNow(ids);
        Set<Long> gone = new LinkedHashSet<>(ids);
        for (Order o : now) gone.remove(o.id());
        dst.upsertIfNewer(now);
        dst.markDeleted(List.copyOf(gone));
        src.clear(marks);                        // 规则 13：只清取到的这几行
        return marks.size();
    }
}

final class MemNewOrders implements NewOrders { // 一把锁顶一个事务
    record Slot(long version, String body) {}   // body 为 null 是删除记号
    final Map<Long, Slot> rows = new HashMap<>();
    private final Map<String, Position> jobs = new HashMap<>();
    public synchronized Position find(String job) { return jobs.get(job); }
    public synchronized Position claim(String job, long upperIfNew, long epochIfNew) {
        Position p = jobs.computeIfAbsent(job, k -> new Position(0, upperIfNew, epochIfNew, 0, State.IDLE));
        if (p.state() != State.IDLE && p.state() != State.DONE) throw new IllegalStateException("别人占着: " + job);
        return p.state() == State.DONE ? p : put(job, p, p.lastId(), State.RUNNING);
    }
    public synchronized Position commit(String job, Position seen, List<Order> batch) {
        if (jobs.get(job).version() != seen.version()) throw new IllegalStateException("另一个执行者已推进: " + job);
        upsertIfNewer(batch);
        return batch.isEmpty() ? put(job, seen, seen.lastId(), State.DONE) : put(job, seen, batch.getLast().id(), State.RUNNING);
    }
    public synchronized void release(String job, Position seen) {
        if (jobs.get(job).version() - seen.version() <= 1) recover(job, true); // 只改 RUNNING 的
    }
    public synchronized void recover(String job, boolean confirmedDead) {
        Position p = jobs.get(job);
        if (!confirmedDead) throw new IllegalStateException("没确认原进程已退出");
        if (p != null && p.state() == State.RUNNING) put(job, p, p.lastId(), State.IDLE);
    }
    public synchronized void upsertIfNewer(List<Order> batch) {
        for (Order o : batch) rows.merge(o.id(), new Slot(o.version(), o.body()), (a, b) -> a.version() < b.version() ? b : a);
    }
    public synchronized void markDeleted(List<Long> ids) { for (long id : ids) rows.put(id, new Slot(Long.MAX_VALUE, null)); }
    private Position put(String job, Position old, long lastId, State state) {
        Position next = new Position(lastId, old.upperId(), old.epoch(), old.version() + 1, state);
        jobs.put(job, next);
        return next;
    }
}
```

行数大、单线程跑不完时，全量按键区间分片，切法和汇总看[切成几份分头做](../x11/S18-split-and-aggregate.md)。每一片各记各的位置：任务键带片名，起点和上界是这一片自己的：`claim` 加一个 `lowerIfNew` 参数，建进度行时 `last_id` 填它（片下界减 1），库里已有就不看。区间第一次切好就存下，续跑照旧；迁表时各片进度行一次建齐，代次才是同一个。增量不跟着分片，整张表一路；规则 11、12 保证它和各片同时写也不会被旧值盖掉。删除记号等各片都做完、两路都停了再清。

### 边界情况

- 空表，或所有行都还在余量内：不建任务直接返回，以后再跑照常做。数据还在灌入时不要启动，否则上界定小了。迁表那块空表也建任务，新行靠标记过去。
- 重复或重入：已完成的任务再跑什么都不做，要重发换任务键。并发：第二个启动被拒。进程死了要人确认后调 `recover`；旧执行者其实还活着时，它下一次提交失败，在途那批短信可能重发，网关按键去重。
- 发送失败：异常抛出，位置不动，任务放开，下次从本批开头重发同样的键。一直失败的那一行会卡住整个任务，骨架没有处理，业务里要定跳过额度或记下另行处理。
- 提交结果不明：两块骨架按规则 7 自己续。放开任务那一笔也写不进去时（库连不上），状态停在 `RUNNING`，走 `recover`。第一块启动时不查停了多久，超过对方记键期限的要先转人工（规则 7），这一查骨架没有做。要无人值守自己接手，用[每块提交时存位置](S53-checkpoint-per-chunk.md)规则 6 的锁或租约。
- 续跑期间删行：不影响位置。插入比已记键小的行：本次读不到，下一期任务换了任务键、从头扫才会碰到。
- 长时间运行：进度只有一行，`notified` 每个任务按用户数增长，业务里要定清理周期。
- 绕过触发器或应用的改动（`TRUNCATE`、手工改数、MySQL 的外键级联）没有标记，目标不会跟着变：迁移期间禁掉，切换前核对。
- 全量读从库时，从库要追过开记完成的时刻再启动，否则还没复制到的旧行既读不到也没有标记。增量只读主库。
- 删除记号在目标表占一行：业务列要能为空，业务唯一键列要清空，不然同一个单号重建时写不进。
- 增量里有一行总写不进目标：整批标记留着反复重做，后面的被堵住，骨架没有处理，业务里要记下另行处理。
- 给源库限速：骨架批间不停。要限就在两批之间停一会儿，从库延迟超过阈值时等它降下来再读下一批；用租约占任务的，等的时候也要续。
- 切换：全量做完、标记取空只说明这一刻追上了。停写、再追平（`runOnce` 顺带比一次代次）、核对、改流量，骨架没有处理。

### 和规格卡不一样的地方

对照 [S53 进度位点续做](../../../shapes/S53-progress-cursor-resume.md)。

- 框架记「页首的键加条数」，骨架记「本批末键」。新写代码听骨架；用框架读器时守规则 5。理由：没有页内按条数跳过这一步。
- 框架不查键唯不唯一，也不定处理范围；卡要求唯一且不变的排序键。听卡（规则 1、3）。
- S34 卡上是 R10、硬规则 3：清标记只清自己看到的那一次，同一对象还有动作在做、或开始以后又被标过的，标记留着。卡第 2 节的三种情形：几个动作同时改一行，本页每改一次插一行、和改动同一事务，各清各的（规则 13）；序号不许重发，`markNo` 要取清空后也不从头数的序列，骨架只当它是主键，靠建表保证；两个 `runOnce` 同时推一行，靠目标按行版本更高才写（规则 11、12），没有版本列的改法靠只许一个执行者。
- S34 卡要求定时扫描只碰超过最短年龄的标记（硬规则 6）。本页的标记和改动同一事务提交（做数据同步时卡硬规则 8 也这么要求），看得见就是改完了，不设最短年龄。这里照本页；标记改成改数据之前另外提交的，这条不成立，会把还没提交的新行记成删除。
- 提交结果不明，卡上是 R13、硬规则 16：同一事务绑法三个前提都成立的换代后读主库的位置自己续，缺一条记 `UNKNOWN`。两块骨架按自己续写（规则 7）：版本条件在改进度行的语句里；读主库要实现保证，主备切换丢提交没有处理；第一块有对外调用，「停机没超过对方记键的期限」这一条没有查。
- 死在一批中间，卡上是 R23、硬规则 19：对外动作带业务幂等键、对方认、保留期够的才自动续；本轮被叫停过的不自动续。第一块靠短信网关按键去重，网关做不到的听卡记结果不明；叫停两块都没做。
- 卡硬规则 18 要每件输出只用定范围时固定下来的数据算。第一块只固定了 id 上界，手机号发送时现读；通知里要带金额这类会变的数时听卡，先按账期固定下来。
- 卡要求跳过坏件先记下、额度整步累计，缺省一件不许跳。骨架一件不跳，要跳时照卡补。
