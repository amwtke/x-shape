# 先只记下，收齐了按组处理一次（`DeferredImportSelector`）

[← 返回](README.md) · [规格卡](../../../shapes/S19-settle-at-boundary.md) · 实例 [`Z03-13`](cases/Z03-13.md)，贴合 · [直接看「照着写」](#照着写)

## 什么时候照它写

处理途中很多地方都发现「这件事要做」，但要等全部收齐、按类归并后做才对，或做一次就够。

例子：批量导入订单，每行只记「这个客户要重算信用额度」，全部导完后每个客户重算一次。

什么时候别用：要等数据库提交后再发消息，看[事务提交后才发消息](S19-transactional-event-listener.md)；只是发响应前补做几件事，看[发响应头之前统一补做](S19-before-commit-actions.md)。

## 框架固定的流程

Spring 解析配置类时，有些导入要等用户自己的配置全解析完才决定。解析途中遇到只记下：

<!-- src: spring-context/src/main/java/org/springframework/context/annotation/ConfigurationClassParser.java:802-828 -->
```java
void handle(ConfigurationClass configClass, DeferredImportSelector importSelector) {
	DeferredImportSelectorHolder holder = new DeferredImportSelectorHolder(configClass, importSelector);
	if (this.deferredImportSelectors == null) {
		DeferredImportSelectorGroupingHandler handler = new DeferredImportSelectorGroupingHandler();
		handler.register(holder);
		handler.processGroupImports();
	}
	else {
		this.deferredImportSelectors.add(holder);
	}
}

void process() {
	List<DeferredImportSelectorHolder> deferredImports = this.deferredImportSelectors;
	this.deferredImportSelectors = null;
	try {
		if (deferredImports != null) {
			DeferredImportSelectorGroupingHandler handler = new DeferredImportSelectorGroupingHandler();
			deferredImports.sort(DEFERRED_IMPORT_COMPARATOR);
			deferredImports.forEach(handler::register);
			handler.processGroupImports();
		}
	}
	finally {
		this.deferredImportSelectors = new ArrayList<>();
	}
}
```

收尾点只有一个，在全部配置类解析完之后：

<!-- src: spring-context/src/main/java/org/springframework/context/annotation/ConfigurationClassParser.java:189-190 -->
```java
	this.deferredImportSelectorHandler.process();
}
```

收尾时先按组归并。没指定组的，自己单独一组：

<!-- src: spring-context/src/main/java/org/springframework/context/annotation/ConfigurationClassParser.java:838-846 -->
```java
void register(DeferredImportSelectorHolder deferredImport) {
	Class<? extends Group> group = deferredImport.getImportSelector().getImportGroup();
	DeferredImportSelectorGrouping grouping = this.groupings.computeIfAbsent(
			(group != null ? group : deferredImport),
			key -> new DeferredImportSelectorGrouping(createGroup(group)));
	grouping.add(deferredImport);
	this.configurationClasses.put(deferredImport.getConfigurationClass().getMetadata(),
			deferredImport.getConfigurationClass());
}
```

注意：收尾进行中新冒出来的延迟项（列表是 `null`）**立即单独处理**，不参加本次归并。

## 实现者写什么

实现 `DeferredImportSelector`，需要归并时返回自己的 `Group`。默认组只是逐个收集、最后一次交出：

<!-- src: spring-context/src/main/java/org/springframework/context/annotation/ConfigurationClassParser.java:941-956 -->
```java
private static class DefaultDeferredImportSelectorGroup implements Group {

	private final List<Entry> imports = new ArrayList<>();

	@Override
	public void process(AnnotationMetadata metadata, DeferredImportSelector selector) {
		for (String importClassName : selector.selectImports(metadata)) {
			this.imports.add(new Entry(metadata, importClassName));
		}
	}

	@Override
	public Iterable<Entry> selectImports() {
		return this.imports;
	}
}
```

## 写错了谁来拦

- `Group` 交回的条目对不上任何导入者：断言失败。
- 导入某一项时抛错：包成 `BeanDefinitionStoreException`（组自己的 `process` / `selectImports` 抛错则原样抛出）。都是启动失败，前面的组已经生效，后面的不做。
- 解析阶段就抛错：走不到收尾点，记下的全部作废。
- 这里失败就停机，所以没有重试。业务代码不能照这一点。

## 照着写

### 规则

1. 业务处只记一条，不当场做。检查：循环体里没有重算调用。
2. 业务写入成功之后才记。检查：`note` 在写入返回成功之后。
3. 收尾只有一个固定出口；中途出错，已写进库的行照样收尾。检查：用 `try`-with-resources。
4. 按「种类＋键」归并，一组只处理一次；改数据从库里重算，不累加记录里的数；只追加的写入带订单号去重。检查：同一组处理两次结果相同。
5. 处理中新记的进下一轮，直到清空，轮数有上限。检查：互相触发时能停下，剩下的进重试表。
6. 一组失败不影响别的组，失败的组落重试表。检查：抛错后其余组仍被处理。
7. 账本攒到上限先处理一批。检查：十万行导入内存不随行数涨。
8. 关闭后不能再记。检查：抛异常。

### 骨架

示意，已编译，未运行（Java 21）。

<!-- skel -->
```java
import java.util.*;
import java.util.function.Consumer;

enum Kind { RECALC_CREDIT, AUDIT }
record Note(Kind kind, String key, String orderId) {}
record Group(Kind kind, String key) {}
interface GroupAction { void apply(String key, List<Note> notes, Consumer<Note> more); }
interface RetryStore { void save(Group group, List<Note> notes, String cause); }

final class Settlement {
    private static final System.Logger LOG = System.getLogger("settle");
    private final Map<Kind, GroupAction> actions;
    private final RetryStore retry;
    private final int flushAt;

    Settlement(Map<Kind, GroupAction> actions, RetryStore retry, int flushAt) {
        for (Kind kind : Kind.values()) {
            if (actions.get(kind) == null) throw new IllegalStateException("缺处理函数: " + kind);
        }
        if (flushAt < 1) throw new IllegalStateException("上限必须大于 0");
        this.actions = Map.copyOf(actions);
        this.retry = Objects.requireNonNull(retry);
        this.flushAt = flushAt;
    }

    Ledger open() { return new Ledger(); }

    final class Ledger implements AutoCloseable {       // 一批一本，单线程用
        private Map<Group, List<Note>> pending = new LinkedHashMap<>();
        private int size;
        private boolean settling, closed;

        void note(Note note) {
            if (closed) throw new IllegalStateException("账本已关闭");     // 规则 8
            pending.computeIfAbsent(new Group(note.kind(), note.key()), g -> new ArrayList<>()).add(note); // 规则 4
            if (++size >= flushAt && !settling) drain();                   // 规则 7
        }

        public void close() {
            if (closed) return;
            try { drain(); } finally { closed = true; }
        }

        private void drain() {
            settling = true;
            try {
                for (int round = 0; !pending.isEmpty(); round++) {        // 规则 5
                    Map<Group, List<Note>> batch = pending;
                    pending = new LinkedHashMap<>();
                    size = 0;
                    if (round == 10) batch.forEach((g, n) -> keep(g, n, "超过轮数"));
                    else batch.forEach(this::applyOne);
                }
            } finally { settling = false; }
        }

        private void applyOne(Group group, List<Note> notes) {
            try { actions.get(group.kind()).apply(group.key(), List.copyOf(notes), this::note); }
            catch (RuntimeException ex) { keep(group, notes, ex.toString()); }   // 规则 6
        }

        private void keep(Group group, List<Note> notes, String cause) {
            try { retry.save(group, notes, cause); }
            catch (RuntimeException ex) {
                LOG.log(System.Logger.Level.ERROR, "重试表写入失败 " + group + " " + notes + " " + cause, ex);
            }
        }
    }
}

record Row(String orderId, String customerId) {}
interface Orders { boolean insert(Row row); }            // 每行自己一个事务；重复返回 false
interface Credits { void recalculate(String customerId); }  // 按库里全部订单重算
interface AuditLog { void write(String customerId, List<String> orderIds); }   // 按订单号去重

final class OrderImport {
    private final Orders orders;
    private final Settlement settlement;

    OrderImport(Orders orders, Credits credits, AuditLog audit, RetryStore retry) {   // 装配
        this.orders = orders;
        GroupAction recalc = (customer, notes, more) -> {
            credits.recalculate(customer);               // 规则 4
            notes.forEach(n -> more.accept(new Note(Kind.AUDIT, customer, n.orderId())));
        };
        GroupAction record = (customer, notes, more) -> audit.write(customer, notes.stream().map(Note::orderId).toList());
        this.settlement = new Settlement(Map.of(Kind.RECALC_CREDIT, recalc, Kind.AUDIT, record), retry, 1_000);
    }

    List<Row> run(List<Row> rows) {                      // 调用方
        List<Row> failed = new ArrayList<>();
        try (Settlement.Ledger ledger = settlement.open()) {             // 规则 3
            for (Row row : rows) {
                try {
                    if (!orders.insert(row)) continue;
                } catch (RuntimeException ex) {
                    failed.add(row);
                    continue;
                }
                // 规则 1、2：写成功才记，只记不做
                ledger.note(new Note(Kind.RECALC_CREDIT, row.customerId(), row.orderId()));
            }
        }
        return failed;
    }
}
```

### 边界情况

- 空列表：账本为空，不调任何处理函数。`rows` 为 `null` 抛空指针。
- 重复行：`insert` 返回 `false`，不记。
- `insert` 抛错但其实写进去了（结果不明）：没记，重导又返回 `false`，这个客户会漏重算。骨架没有处理，业务里要核对 `failed` 里的行，写进去了的补记一次。
- 分批处理：超过上限时同一客户可能重算多次、审计多条，重算是幂等的。
- 并发导入：账本不共享；两批可能同时重算同一客户，`recalculate` 要加锁或带版本。
- 重试表：骨架只管写，业务里要有任务读它重跑。
- 进程崩溃：账本丢失，行已入库。骨架没有处理，丢不起就把「待重算」标记和订单同事务写表。
- 整批是一个事务时：回滚要丢弃账本，不能在 `close` 里处理，改用提交后那一页。

### 和规格卡不一样的地方

- 框架只清一轮，收尾中新来的立即单独处理。规格卡要求循环到空，听规格卡。
- 框架没有预算，失败就让启动失败。规格卡要求失败保留记录，重试有次数上限和间隔、用完转死信，条数可能无限多时还要有预算和积压上限，听规格卡。骨架只写重试表，次数、间隔、死信要由重跑任务带上。
- 归并分组是本页的重点，规格卡里叫合并方式，没有不一致。
- 导入跑在请求线程上时，规格卡现在要求每个处理函数有单条超时，收尾总时间装得进时限（R13）。骨架没有做，听规格卡。
