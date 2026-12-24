# 后台改完一张表，不重启就用上（自己写的例子）

[← 返回](../README.md) · [规格卡](../../../shapes/S11-validate-then-commit.md) · X06 先验后提交，S11 · [直接看「照着写」](#照着写)

**这是自己写的例子**，不是框架里认出来的，**不能当证据**，下面没有框架源码可贴。**没接过真实数据库**：骨架只配内存版 `Store` 跑过，事务、主键、超时要在你的库上自己验。

## 什么时候照它写

费率、额度、规则、对照表在后台改完，下单、对账、报表几个模块要马上用上新的，不重启。业务例子：运营调了支付手续费阶梯，新订单按新费率算，正在算的订单不能一半旧一半新。

什么时候别用：

- 换的是证书、连接池、客户端这类要建、要关的活对象：用[先建好试过再换](../../spring-boot/x6/S11-rebuild-then-swap.md)。
- 新状态要从几个文件或来源凑齐：用[全部读到才生效](../../spring-boot/x6/S11-load-all-then-apply.md)。

## 固定的流程

```mermaid
flowchart LR
    A["发布入口：基于版本 N 改的整张新表"] --> B["整张校验"]
    B -->|"有错"| R["整张不写，原因一次列全"]
    B -->|"通过"| C["版本表插入 N+1 并提交"]
    C -->|"N+1 已被占"| S["告诉发布人：表变了，重改"]
    C -.-> E["各实例定时看版本号，读到后同样校验、换上"]
```

发布和读是两个入口，只经过库：发布不需要任何实例装上过版本，所以空库、全部实例起不来时照样能发。

读的一侧只有一句话：**每笔业务开头取一次，从头用到尾**。

**不需要推送。** 各模块每次现取当前那一份，拿到的就是新的；让每个模块自己存一份再推给它们，反而切换有先后。只有手里拿着按旧表造出来的长期对象（按限额建的限流器、按路由表建的连接）才需要推送，见[推给登记过的使用方](../../spring-boot/x17/S39-push-new-value.md)。

## 你要填什么

- 本版程序会查哪些产品（`Rules.needs`），表里少一个就不认。
- 每个值的合法范围。
- 和上一版差多少要人工确认（`Rules.maxJumpBp`，例子里是 20 个万分点）。
- 隔多久看一次版本号、每次读库的超时。
- 启动时最新版坏了能不能退回上一个好的（`fallback`，缺省 `false`）。

## 加产品、删产品怎么分步上线

做法：**程序只要求自己会查的产品都在，表里多出来的产品照样校验覆盖完整、但不嫌它多**。打错的产品名靠发布时「新增产品要确认」拦（空库发第一版没有基线，不拦）。

| 要做的事 | 先 | 后 | 两版程序同时在跑时各认什么 |
|---|---|---|---|
| 加 `bank` | 发带 `bank` 的表（确认「新增产品」） | 发 `needs` 含 `bank` 的程序 | 旧程序认新表，不查 `bank`；新程序要求有 `bank`，表里已经有 |
| 删 `wallet` | 发 `needs` 不含 `wallet` 的程序（发布入口也在内） | 旧实例全下线后发不含它的表 | 两版都认旧表；新程序多看到一个用不着的 `wallet` |

顺序反了：加产品时新程序先上，启动失败（开了 `fallback` 也只会退到带 `bank` 的版本，没有就失败）。删产品时表先发：发布入口还是旧版就报缺产品、发不出去；发布入口已经换新就发得出去，还在跑的旧实例不认新表，**沿用旧费率继续算**（同一版里别的产品改的价也没换上），每轮告警，重启则启动失败（开了 `fallback` 就退到旧表）。所以发表前要确认旧实例已经全下线。

## 照着写

### 规则

1. 整张表是不可变的一份，带版本号；一笔业务（或一份报表）开头取一次，跨线程、跨步骤传取到的那一份（像 `report` 把 `table` 传给 `price`），跨服务传版本号用 `at(版本)` 取。检查：算价途中换表，整张订单仍是一个版本。
2. 整张校验，发布时查、读到时再查：缺行、重叠、越界一次列全，错一条整张不用。检查：一张表放三处错，返回三条，库里没有新版本。
3. 费率变动超过阈值、产品增删，要发布人确认；确认只对他看到的基线版本有效。检查：不确认不生效；期间别人发过版，带确认再发得到 `STALE`。
4. 发布是只依赖库的独立入口，空库用基线 0 发第一版；版本号做主键，只许往前；提交抛错算结果不明，不猜，各实例读库对齐。检查：没有任何实例在跑时能发版；两人基于同一版发布只成一个。
5. 运行中读不到、读到坏表：沿用手里的并告警。启动时最新版装不上：缺省启动失败并说清怎么发一版好的；只有明确打开 `fallback` 才退到最近的好版本，同时告警。检查：最新版改坏后，两种开关各起一次。
6. 读侧只有 `open` 一个入口，返回时已经在轮询；轮询线程由 `close()` 停掉。检查：另一处发布后，本实例在期限内换上；`close()` 后线程结束。
7. 产品清单增减分步上线：加产品先发表、后发程序；删产品先发程序、后发表。检查：新旧两版校验规则对过渡期那张表都通过。
8. 算过的单子记下表的版本号，历史版本不删，重算、对账按单子上的版本取。检查：换版后重算老单，金额一样。

### 骨架

示意，已编译并跑过下面列的测试（Java 21）。

<!-- skel -->
```java
import java.time.Duration;
import java.util.*;
import java.util.concurrent.*;
import java.util.concurrent.atomic.AtomicReference;
import java.util.stream.*;
record Band(String product, long from, long to, int bp) {}          // 金额（分）在 [from, to) 收万分之 bp
record RateTable(long version, List<Band> bands) {                  // 规则 1：整张不可变，带版本号
    RateTable { bands = List.copyOf(bands); }
    Set<String> products() { return bands.stream().map(Band::product).collect(Collectors.toCollection(TreeSet::new)); }
    int bp(String product, long cents) {
        for (Band b : bands) if (b.product().equals(product) && cents >= b.from() && cents < b.to()) return b.bp();
        throw new IllegalArgumentException("版本 " + version + " 查不到 " + product);
    }
}
interface Store {   // 调用带超时；版本号是主键，整版同一事务写；历史不删；抛错只表示读写不到，内容解析不了返回空表
    long latestVersion() throws Exception;                          // 空库返回 0
    RateTable load(long version) throws Exception;
    boolean append(RateTable t) throws Exception;                   // 版本号已被占返回 false
}
interface Alarm { void raise(String message); }
record Rules(Set<String> needs, int maxJumpBp) {                    // needs：本版程序会查的产品（规则 7）
    Rules { needs = Set.copyOf(needs); }
    List<String> check(List<Band> bands) {                          // 规则 2：问题收齐；多出来的产品放过（规则 7）
        if (bands == null || bands.stream().anyMatch(b -> b == null || b.product() == null)) return new ArrayList<>(List.of("有空行"));
        List<String> out = new ArrayList<>();
        for (Band b : bands) if (b.from() < 0 || b.to() <= b.from() || b.bp() < 0 || b.bp() > 1000) out.add("越界 " + b);
        Set<String> all = Stream.concat(needs.stream(), bands.stream().map(Band::product)).collect(Collectors.toCollection(TreeSet::new));
        for (String p : all) {
            long end = 0;
            for (Band b : bands.stream().filter(x -> x.product().equals(p)).sorted(Comparator.comparingLong(Band::from)).toList()) {
                if (b.from() > end) out.add(p + " 缺 [" + end + ", " + b.from() + ")");
                if (b.from() < end) out.add(p + " 在 " + b.from() + " 处重叠");
                end = Math.max(end, b.to());
            }
            if (end != Long.MAX_VALUE) out.add(p + " 缺 " + end + " 以上");
        }
        return out;
    }
    List<String> jumps(RateTable old, RateTable next) {             // 规则 3：产品增删、费率大变
        List<String> out = new ArrayList<>();
        for (String p : next.products()) if (!old.products().contains(p)) out.add("新增产品 " + p);
        for (String p : old.products()) if (!next.products().contains(p)) out.add("删掉产品 " + p);
        Stream.concat(old.bands().stream(), next.bands().stream())  // 两版每个分界点都比
                .filter(b -> old.products().contains(b.product()) && next.products().contains(b.product()))
                .filter(b -> Math.abs(next.bp(b.product(), b.from()) - old.bp(b.product(), b.from())) > maxJumpBp)
                .map(b -> b.product() + " 自 " + b.from() + " 分起变动过大").distinct().forEach(out::add);
        return out;
    }
}
enum Status { APPLIED, STALE, REJECTED, NEEDS_CONFIRM, UNKNOWN }  record Result(Status status, List<String> problems) {}
record RatePublisher(Store store, Rules rules) {                   // 规则 4：只用 Store，不需要任何实例装上过版本
    Result publish(long base, List<Band> bands, boolean confirmed) { // 空库发第一版用 base = 0
        List<String> problems = rules.check(bands);
        if (!problems.isEmpty()) return new Result(Status.REJECTED, problems);
        try {
            if (store.latestVersion() != base) return new Result(Status.STALE, List.of("版本对不上，重新改"));
            RateTable next = new RateTable(base + 1, bands);
            List<String> jumps = base == 0 ? List.of() : compare(base, next);
            if (!jumps.isEmpty() && !confirmed) return new Result(Status.NEEDS_CONFIRM, jumps);  // 规则 3：确认绑在 base 上
            if (!store.append(next)) return new Result(Status.STALE, List.of("版本号已被占"));    // 规则 4
            return new Result(Status.APPLIED, List.of());
        } catch (Exception ex) {                                    // 规则 4：结果不明，不猜
            if (ex instanceof InterruptedException) Thread.currentThread().interrupt();
            return new Result(Status.UNKNOWN, List.of("先看库里版本号，别直接重发 " + ex.getClass().getName()));
        }
    }
    private List<String> compare(long base, RateTable next) {
        try {
            RateTable old = store.load(base);
            if (!old.bands().isEmpty() && new Rules(Set.of(), rules.maxJumpBp()).check(old.bands()).isEmpty()) return rules.jumps(old, next);
        } catch (Exception ex) {  if (ex instanceof InterruptedException) Thread.currentThread().interrupt(); }   // 读不出基线也要能发修复版
        return List.of("基线版本 " + base + " 读不出或是坏的，比不了差多少");
    }
}
final class RateBook implements AutoCloseable {
    private final Store store;  private final Rules rules;  private final Alarm alarm;
    private final AtomicReference<RateTable> live = new AtomicReference<>();
    private final ScheduledExecutorService poller = Executors.newSingleThreadScheduledExecutor();
    private RateBook(Store store, Rules rules, Alarm alarm) { this.store = store; this.rules = rules; this.alarm = alarm; }
    static RateBook open(Store store, Rules rules, Alarm alarm, Duration every, boolean fallback) throws Exception {  // 规则 6：唯一入口
        RateBook book = new RateBook(store, rules, alarm);
        long latest = store.latestVersion();
        long oldest = fallback ? Math.max(1, latest - 10) : Math.max(1, latest);   // 规则 5：最多回看 10 版
        for (long v = latest; v >= oldest && book.live.get() == null; v--) book.tryInstall(v);
        if (book.live.get() == null) {                              // 规则 5：起不来，说清怎么救
            book.poller.shutdown();
            throw new IllegalStateException("费率表版本 " + latest + " 装不上。修法：RatePublisher.publish(" + latest + ", 好表, true)");
        }
        if (book.live.get().version() != latest) book.warn("启动时退回到旧版，库里最新是 " + latest);
        book.poller.scheduleWithFixedDelay(book::refresh, every.toMillis(), every.toMillis(), TimeUnit.MILLISECONDS);
        return book;
    }
    RateTable current() { return live.get(); }
    RateTable at(long v) throws Exception { RateTable t = live.get(); return t.version() == v ? t : store.load(v); }  // 规则 8
    private void tryInstall(long v) throws Exception {
        RateTable next = store.load(v);
        List<String> problems = rules.check(next.bands());          // 规则 2：有人直接改库也拦得住
        if (next.version() != v) problems.add("读到的版本号不对");
        if (problems.isEmpty()) live.set(next); else warn("版本 " + v + " 不合格 " + problems);
    }
    private void refresh() {                                        // 只在轮询线程上跑
        try {
            long latest = store.latestVersion();
            long mine = live.get().version();              if (latest < mine) warn("库里版本倒退到 " + latest);      // 规则 4：版本只许往前
            if (latest > mine) tryInstall(latest);
        } catch (Exception | Error ex) {                            // 漏出去定时任务就不再跑了
            if (ex instanceof InterruptedException) Thread.currentThread().interrupt();
            warn("读费率表失败 " + ex.getClass().getName());          // 规则 5：旧的继续用
        }
    }
    private void warn(String why) {
        String full = why + "；当前版本 " + (live.get() == null ? "无" : live.get().version());
        try { alarm.raise(full); } catch (RuntimeException | Error broken) { System.err.println("告警发不出去 " + full); }
    }
    @Override public void close() {                                 // 规则 6：谁启动谁停
        poller.shutdownNow();
        try { if (!poller.awaitTermination(5, TimeUnit.SECONDS)) warn("轮询线程没按时退出"); }
        catch (InterruptedException ex) { Thread.currentThread().interrupt(); }
    }
}
record Line(String product, long cents) {}  record Quote(String orderId, long feeCents, long tableVersion) {}   // 规则 8：版本号随单落库
final class Pricing {                                               // 调用方
    static final Rules RULES = new Rules(Set.of("card", "wallet"), 20);
    private final RateBook book;  private Pricing(RateBook book) { this.book = book; }
    static Pricing wire(Store store, Alarm alarm, boolean fallback) throws Exception {  // 装配：进程停时调 stop()
        return new Pricing(RateBook.open(store, RULES, alarm, Duration.ofSeconds(5), fallback));
    }
    void stop() { book.close(); }
    Quote quote(String orderId, List<Line> lines) { return price(book.current(), orderId, lines); }  // 规则 1：只取这一次
    List<Quote> report(Map<String, List<Line>> orders) {            // 一份报表一个版本
        RateTable table = book.current();
        return orders.entrySet().stream().map(e -> price(table, e.getKey(), e.getValue())).toList();
    }
    Quote recompute(Quote q, List<Line> lines) throws Exception { return price(book.at(q.tableVersion()), q.orderId(), lines); }  // 规则 8
    private Quote price(RateTable table, String orderId, List<Line> lines) {
        long fee = 0;
        for (Line l : lines) fee = Math.addExact(fee, Math.addExact(Math.multiplyExact(l.cents(), table.bp(l.product(), l.cents())), 5000) / 10000);
        return new Quote(orderId, fee, table.version());
    }
}
```

### 多久能换上

所有实例（包括发布所在的那个）都靠轮询：间隔 `I`、每次读库超时 `T`，最晚约 `I + 3T`（正在跑的那次查版本刚好漏掉，等一个间隔，再查版本、读整表）。上面 `I` 是 5 秒，`T` 取 2 秒，最晚约 11 秒（连着发两版、正在跑的那次还在读前一版时，再多一个 `T`）。前提是 `Store` 真的设了超时、读库成功、新表合格；读不到库时没有上限，只有告警。

这段时间里两个实例可能用不同版本算价，单子上记的版本号说得清各用了哪版。要求所有实例同一时刻切换的，给表加「生效时间」，提前发布（骨架没有处理）。

### 测过什么

从页面抽出骨架原样编译，配内存版 `Store` 运行（Java 21），测试代码没有进仓库：空库启动失败、基线 0 发出第一版；坏表拒绝且原因列全、大幅改动和产品增删要确认、过期确认被拒；最新版坏了，开关关着启动失败、开着退到上一版并告警，再发一版好的能换上；两个线程并发发布只成一个（200 轮）；加产品按「先表后程序」新旧同时认，顺序反了新程序起不来；算价途中换表、老单重算、库读不到沿用旧表、提交抛错；`close()` 后轮询线程退出。**没接过真实数据库。**

### 边界情况

- 空表、空行：按缺行或「有空行」拒绝。订单没有明细：费用 0。
- 空库发第一版：没有上一版可比，不要求确认，只靠整张校验（范围内填错的费率拦不住）。
- 重复发布：带旧基线再发得到 `STALE`；带新基线再发是一个内容相同的新版本，无害。
- 并发：发布之间靠主键分胜负，读者无锁。
- 结果不明：发布返回 `UNKNOWN`（提交前读库就失败也算，偏保守）。看库里版本号和内容，别直接重发。带原基线重发最多成一次；这时得到 `STALE`，可能正是上一次已经写进去了。
- 库里最新版是坏的：在跑的实例沿用旧表、每轮告警（告警自己做去重）。修法是用发布入口以坏版本号为基线发一版好的，要确认。基线本身是坏的时比不出差多少，只提示「读不出或是坏的」，发之前自己拿上一个好版本对一遍。实例全停也能这么做。
- 开了 `fallback`：只回看 10 版；启动的实例用的版本可能和一直在跑的实例不一样。读库抛错不触发退回，直接启动失败。
- 版本行被人原地改内容、版本号不变：发现不了，版本行不许改。
- 读库超时靠 `Store` 实现，卡住时轮询停在那里，没有别的告警。不能接受太旧的表的业务，要记「上次读成功的时间」，超限拒绝算价（骨架没有处理）。
- 长时间运行：历史版本只增不删，内存里只有当前一版。

### 和规格卡不一样的地方

- 规格卡是改引擎给的副本。这里整张表由发布人给出，没有逐项改动的过程。业务代码听本页。
- 规格卡要求提交不得失败。这里写库可能失败或结果不明（按规则 4），实例换引用不会失败。基线版本照规格卡。
