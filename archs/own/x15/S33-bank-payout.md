# 批量打款：转到一半宕机，回来接着做完（自己写的例子）

[← 返回](../README.md) · [构形说明](../../../shapes/X15-recovery-and-reconcile.md) · [规格卡](../../../shapes/S33-intent-log-replay.md) · S33 意图日志与重放 · [直接看「照着写」](#照着写)

Spring Framework 里没有 S33 的实例，这一页不是从框架里摘的，是照规格卡写的，用强杀进程的办法测过。

## 什么时候照它写

要在自己的库和一个外部系统上各做一件事，两边没有共同的事务，外部做了就撤不回来；进程随时可能没了，回来以后要么两边都做成，要么两边都没做。

业务例子：给一批人打款。每笔要扣公司账户的钱，再调银行转出去，中途服务宕机或发布重启。

什么时候别用：

- 几步都在同一个数据库里：一个本地事务就够，断了自动回滚。
- 动作是「设成这样」，现状也问得出来：用 [期望状态对账](../../spring/x15/S35-scheduler-registration.md)，不用留记录。
- 只是丢了可以重发的通知：用 [隔一会儿再试](../../spring/x7/S44-retry-with-backoff.md)。

## 固定的流程

银行付出去的钱，本地数据库回滚不了，所以保证的不是「同时成功」，而是：**最后要么两边都付了，要么两边都没付；没弄清之前，钱一直冻着。**

一笔转账拆成三步：

```mermaid
flowchart LR
    R["READY"] -->|"第 1 步，本地事务<br/>冻结金额，记下要发"| S["SENDING"]
    S -->|"第 2 步，不在事务里<br/>调银行 / 查银行"| Q{"有定论吗"}
    Q -->|"已付"| P["PAID<br/>第 3 步：扣掉冻结"]
    Q -->|"明确拒付"| F["FAILED<br/>第 3 步：退回可用"]
    Q -->|"超时、处理中"| S
    Q -->|"查无此笔，键已过期"| K["STUCK<br/>转人工，钱仍冻着"]
    K -->|"每小时查一次，或人工定论"| Q
    R -->|"余额不足"| F
```

宕在哪里，怎么恢复：

| 宕机时刻 | 重启时库里 | 怎么恢复 |
|---|---|---|
| 第 1 步提交前 | `READY`，没冻结 | 数据库自动回滚，当新单子处理 |
| 第 1 步提交后，还没调银行 | `SENDING`，已冻结 | 查银行：没有这笔，用同一个键发 |
| 银行已付，结果没收到 | `SENDING`，已冻结 | 查银行：已付，补做第 3 步，不重发 |
| 第 3 步做到一半 | `SENDING`，已冻结 | 第 3 步整个回滚，同上一行 |
| 第 3 步提交后 | `PAID` / `FAILED` | 已经结束，不再碰 |

中间三种从本地看完全一样，都是 `SENDING`。程序不猜宕在哪一行，统一去问银行。

## 你要填什么

`Bank` 接口的两个方法：`pay`（带幂等键付款）和 `query`（按键查结果）。**先拿银行的接口文档核对四件事**，少一样就不能照抄：

- 同一个键只付一次，重复调用返回第一次的结论；
- 能按键查到结果；
- 明确拒付以后，同一个键永远不会再付；
- 有办法作废一个键，或者人工确认某个键以后不会再付。「现在查不到」不等于「以后不会付」，请求可能还在路上。

没有幂等键的银行，宕机后不能自动重发：查得到就按结果走，查不到转人工。

## 写错了谁来拦

- 编译器只管接口签名。银行实现把超时写成返回 `REJECTED`，没人拦，钱会被错误地退回去。
- 数据库的 `CHECK` 拦住余额和冻结变成负数；主键拦住同一批重复入库。
- 一笔先定「未付」、后来银行又说已付：`settle` 抛「结论打架」并记错误日志，钱要人工追。
- 重发时换了新键，本地的账完全看不出来，只有和银行流水对账才能发现。[测试](../test/CrashTest.java)里放了这个错误当对照，能查出重复付款。

## 照着写

### 规则

1. 先在本地事务里冻结金额、记下「要发了」，提交成功才调银行；调银行不放在数据库事务里。检查：银行收到请求的那一刻，另开一个连接能查到这笔是 `SENDING`。
2. 幂等键就是单号，入库时定死，永久保留、不许复用；重发用库里存的收款人和金额。检查：全程没有第二处生成键，归档也不删单号。
3. 只有银行明确说已付或拒付才动钱；超时、断网、处理中、查无此笔都不算失败。检查：让银行一直超时，钱一直冻着，不退。
4. 改状态和动钱在同一个事务里，状态只能定论一次；后来的结论相反就报警，不许悄悄丢掉。检查：同一结论定两次，余额只变一次；相反的结论抛异常。
5. 银行要能去重、能查、能作废，拒付是终局。检查：接口文档里逐条找到依据。
6. 超过幂等键有效期还查无此笔，不重发，转人工，钱继续冻着，之后只查不付。人工定「未付」要有银行的作废确认。检查：把时钟拨过有效期，状态变 `STUCK`，银行没有收到新请求。
7. 新单子和没做完的单子走同一个入口，抢到租约才处理，各有名额。检查：多实例同时跑，每笔只付一次；新单积压时，旧单照样能被处理。
8. 每天拿银行流水和本地**双向**逐笔对：银行付了而本地是 `FAILED`、`STUCK` 或根本没有的，和本地 `PAID` 而银行没有的，都要查出来。（不在骨架里）

### 骨架

已编译，也跑过，跑了哪些见下面「测过什么」（Java 21，纯 JDBC；用 Spring 的话把末尾的小工具换成 `TransactionTemplate` 和 `JdbcTemplate`）。

<!-- skel -->
```java
import java.sql.*;
import java.time.Duration;
import java.util.*;
import java.util.concurrent.*;
import javax.sql.DataSource;

/** 银行给的结论。只有 PAID 和 REJECTED 是定论，其余都是「还不知道」。 */
enum Outcome { PAID, REJECTED, PENDING, NOT_FOUND }

interface Bank {
    // 规则 5：对银行的硬要求。同一个 key 只付一次；重复调用返回第一次的结论；REJECTED 之后同一个 key 永远不会再付。
    // 超时、断网要抛异常，不能返回 REJECTED；NOT_FOUND 只表示「现在没有」，请求可能还在路上。
    // HTTP 超时要远小于 Payouts.LEASE。
    Outcome pay(String key, String payee, long cents) throws Exception;
    Outcome query(String key) throws Exception;
}

/** 当前毫秒数。所有实例要用同一个钟，所以装配时取数据库的时间，不用本机的。 */
interface Now { long millis() throws SQLException; }

record Line(String payee, long cents) {}
record Transfer(String id, String account, String payee, long cents, String status, long sentAt, long nextAt, int tries) {}

final class Payouts {
    static final String SCHEMA = """
        CREATE TABLE account(
          id VARCHAR(64) PRIMARY KEY,
          available BIGINT NOT NULL CHECK (available >= 0),
          frozen    BIGINT NOT NULL CHECK (frozen >= 0));
        CREATE TABLE transfer(
          id VARCHAR(100) PRIMARY KEY,     -- 规则 2：批次号-行号，同时就是给银行的幂等键
          account VARCHAR(64) NOT NULL,
          payee VARCHAR(64) NOT NULL,
          cents BIGINT NOT NULL CHECK (cents > 0),
          status VARCHAR(10) NOT NULL,     -- READY / SENDING / PAID / FAILED / STUCK
          sent_at BIGINT NOT NULL,         -- 第一次准备发给银行的时间
          next_at BIGINT NOT NULL,         -- 到这个时间才轮到下一次处理，兼作租约
          tries INT NOT NULL,
          proof VARCHAR(200));             -- 人工定论时的银行凭证号
        CREATE INDEX transfer_due ON transfer(status, next_at);
        """;

    private static final int ROUND = 25;     // 每轮新单、旧单各最多处理几笔
    static final long LEASE = Duration.ofMinutes(1).toMillis();
    static final long KEY_VALID = Duration.ofHours(20).toMillis();   // 规则 6：要短于银行保留幂等键的时间
    private static final System.Logger LOG = System.getLogger("payout");

    private final DataSource db;
    private final Bank bank;
    private final Now clock;

    Payouts(DataSource db, Bank bank, Now clock) {
        this.db = db;
        this.bank = bank;
        this.clock = clock;
    }

    /** 收下一批。整批一个事务；同一批次号重复提交不会多建。 */
    void submit(String batchId, String account, List<Line> lines) throws SQLException {
        long now = clock.millis();
        try {
            tx(c -> {
                for (int i = 0; i < lines.size(); i++)
                    update(c, "INSERT INTO transfer VALUES (?,?,?,?,'READY',0,?,0,NULL)",
                            batchId + "-" + i, account, lines.get(i).payee(), lines.get(i).cents(), now);
                return null;
            });
        } catch (SQLException e) {
            if (e.getSQLState() == null || !e.getSQLState().startsWith("23")) throw e;
            // 撞主键：内容一样就是重复提交，不一样就是批次号用错了
            for (int i = 0; i <= lines.size(); i++) {
                Transfer t = find(batchId + "-" + i);
                boolean same = i == lines.size() ? t == null
                        : t != null && t.account().equals(account) && t.payee().equals(lines.get(i).payee())
                          && t.cents() == lines.get(i).cents();
                if (!same) throw new IllegalStateException("批次号已被占用或明细不合法: " + batchId, e);
            }
        }
    }

    /** 唯一的处理入口：定时器每几秒调一次。新单子和上次没做完的单子都从这里走，没有单独的「恢复程序」（规则 7）。 */
    int runOnce() throws SQLException {
        long now = clock.millis();
        // 旧单先处理，新单旧单各有名额：新单再多，也不会让没做完的单子一直排不上（规则 7）
        List<Transfer> due = tx(c -> {
            List<Transfer> l = select(c, "SELECT * FROM transfer WHERE status IN ('SENDING','STUCK') AND next_at<=? ORDER BY next_at LIMIT " + ROUND, now);
            l.addAll(select(c, "SELECT * FROM transfer WHERE status='READY' AND next_at<=? ORDER BY next_at LIMIT " + ROUND, now));
            return l;
        });
        for (Transfer t : due) {
            try {
                advance(t);
            } catch (Exception e) {      // 一笔出错不挡别的；租约到期后会再轮到它
                LOG.log(System.Logger.Level.ERROR, "打款处理出错 " + t.id(), e);
            }
        }
        return due.size();
    }

    private void advance(Transfer t) throws SQLException {
        boolean first = t.status().equals("READY");
        long now = clock.millis(), lease = now + LEASE;

        // 规则 1：第 1 步（本地事务），抢到这一笔，冻结金额，记下「我要发了」。提交成功才往下走。
        if (!(first ? freeze(t, now, lease) : reclaim(t, lease))) return;

        // 规则 1：第 2 步（不在事务里），问银行。第一次直接付；以前发过的，先查再说。
        Outcome o;
        boolean stuck = t.status().equals("STUCK");
        try {
            o = first ? send(t, lease) : bank.query(t.id());
            if (!first && o == Outcome.NOT_FOUND) {
                stuck |= now - t.sentAt() > KEY_VALID;  // 规则 6：键可能已失效，重发有付两次的风险
                if (!stuck) o = send(t, lease);         // 规则 2：同一个键、库里存的收款人和金额
            }
        } catch (Exception e) {                         // 规则 3：超时不等于失败，下次再查
            LOG.log(System.Logger.Level.WARNING, "结果未知 " + t.id() + ": " + e);
            o = Outcome.PENDING;
        }

        // 规则 3：第 3 步（本地事务），只有定论才动钱。
        switch (o) {
            case PAID -> settle(t, true, null);
            case REJECTED -> settle(t, false, null);
            case PENDING, NOT_FOUND -> later(t, lease, stuck);
        }
    }

    private boolean freeze(Transfer t, long now, long lease) throws SQLException {
        return tx(c -> {
            if (update(c, "UPDATE transfer SET status='SENDING', sent_at=?, next_at=?, tries=1 WHERE id=? AND status='READY'",
                    now, lease, t.id()) == 0) return false;               // 规则 7：别的实例抢先了
            if (update(c, "UPDATE account SET available=available-?, frozen=frozen+? WHERE id=? AND available>=?",
                    t.cents(), t.cents(), t.account(), t.cents()) == 1) return true;
            update(c, "UPDATE transfer SET status='FAILED' WHERE id=?", t.id());   // 余额不足，从没发给银行
            return false;
        });
    }

    private boolean reclaim(Transfer t, long lease) throws SQLException {
        return tx(c -> update(c, "UPDATE transfer SET next_at=?, tries=tries+1 WHERE id=? AND status=? AND next_at=?",
                lease, t.id(), t.status(), t.nextAt())) == 1;
    }

    private Outcome send(Transfer t, long lease) throws Exception {
        if (clock.millis() >= lease) return Outcome.PENDING;   // 规则 7：卡太久，别的实例可能已接手
        return bank.pay(t.id(), t.payee(), t.cents());
    }

    /** 规则 4：改状态和动钱在同一个事务里；状态只能从未定变成定论一次，所以重复调用不会多扣或多退。 */
    private void settle(Transfer t, boolean paid, String proof) throws SQLException {
        String to = paid ? "PAID" : "FAILED";
        tx(c -> {
            if (update(c, "UPDATE transfer SET status=?, proof=? WHERE id=? AND status IN ('SENDING','STUCK')",
                    to, proof, t.id()) == 0) {
                String is = select(c, "SELECT * FROM transfer WHERE id=?", t.id()).get(0).status();
                if (is.equals(to)) return null;      // 别人已经定成一样的结论
                throw new IllegalStateException("结论打架，立刻人工处理: " + t.id() + " 库里是 " + is + "，这次要定 " + to);
            }
            int n = paid
                    ? update(c, "UPDATE account SET frozen=frozen-? WHERE id=?", t.cents(), t.account())
                    : update(c, "UPDATE account SET frozen=frozen-?, available=available+? WHERE id=?",
                            t.cents(), t.cents(), t.account());
            if (n != 1) throw new IllegalStateException("账户不见了: " + t.account());
            return null;
        });
    }

    /** 还没定论：隔一会儿再查，间隔从 30 秒翻倍到 16 分钟；STUCK 的每小时查一次、报一次警。钱一直冻着。 */
    private void later(Transfer t, long lease, boolean stuck) throws SQLException {
        Duration wait = stuck ? Duration.ofHours(1) : Duration.ofSeconds(30L << Math.min(t.tries(), 5));
        long next = clock.millis() + wait.toMillis();
        tx(c -> update(c, "UPDATE transfer SET status=?, next_at=? WHERE id=? AND status IN ('SENDING','STUCK') AND next_at=?",
                stuck ? "STUCK" : "SENDING", next, t.id(), lease));
        if (stuck) LOG.log(System.Logger.Level.ERROR, "需要人工找银行核对 " + t.id());
        else if (t.tries() > 0 && t.tries() % 10 == 0)
            LOG.log(System.Logger.Level.ERROR, "打款长时间没有结论 " + t.id() + "，已查 " + t.tries() + " 次");
    }

    /**
     * 人工定论，只收 STUCK 的单子，要留银行凭证号。
     * 规则 6：定「未付」之前，必须让银行确认这个键已作废；光是「流水里没有」不够，请求可能还在路上。
     */
    void resolve(String id, boolean paid, String proof) throws SQLException {
        Transfer t = find(id);
        if (proof == null || proof.isBlank()) throw new IllegalArgumentException("要填银行凭证号");
        if (t == null || !t.status().equals("STUCK")) throw new IllegalStateException("不是待人工处理的单子: " + id);
        settle(t, paid, proof);
    }

    Transfer find(String id) throws SQLException {
        List<Transfer> l = tx(c -> select(c, "SELECT * FROM transfer WHERE id=?", id));
        return l.isEmpty() ? null : l.get(0);
    }

    // ---- 下面是 JDBC 小工具，用 Spring 的话换成 TransactionTemplate 和 JdbcTemplate ----

    private interface Work<T> { T run(Connection c) throws SQLException; }

    private <T> T tx(Work<T> w) throws SQLException {
        try (Connection c = db.getConnection()) {
            c.setAutoCommit(false);
            try {
                T r = w.run(c);
                c.commit();
                return r;
            } catch (SQLException | RuntimeException e) {
                c.rollback();
                throw e;
            }
        }
    }

    private static int update(Connection c, String sql, Object... args) throws SQLException {
        try (PreparedStatement p = c.prepareStatement(sql)) {
            for (int i = 0; i < args.length; i++) p.setObject(i + 1, args[i]);
            return p.executeUpdate();
        }
    }

    private static List<Transfer> select(Connection c, String sql, Object... args) throws SQLException {
        try (PreparedStatement p = c.prepareStatement(sql)) {
            for (int i = 0; i < args.length; i++) p.setObject(i + 1, args[i]);
            List<Transfer> l = new ArrayList<>();
            try (ResultSet r = p.executeQuery()) {
                while (r.next()) l.add(new Transfer(r.getString("id"), r.getString("account"), r.getString("payee"),
                        r.getLong("cents"), r.getString("status"), r.getLong("sent_at"), r.getLong("next_at"), r.getInt("tries")));
            }
            return l;
        }
    }
}

// 装配和调用方
final class PayoutApp {
    static ScheduledExecutorService start(DataSource db, Bank bank) {
        Payouts payouts = new Payouts(db, bank, () -> dbMillis(db));
        ScheduledExecutorService timer = Executors.newSingleThreadScheduledExecutor();
        // 规则 7：启动后马上跑一次，之后每 5 秒一次；上次宕机留下的单子租约到期就会被捡起来
        timer.scheduleWithFixedDelay(() -> {
            try {
                payouts.runOnce();
            } catch (Throwable e) {      // 连 Error 也接住：漏出去一个，定时器以后就不再执行
                System.getLogger("payout").log(System.Logger.Level.ERROR, "本轮打款没跑成", e);
            }
        }, 0, 5, TimeUnit.SECONDS);
        return timer;
    }

    static long dbMillis(DataSource db) throws SQLException {
        try (Connection c = db.getConnection(); Statement s = c.createStatement();
             ResultSet r = s.executeQuery("SELECT CURRENT_TIMESTAMP")) {
            r.next();
            return r.getTimestamp(1).getTime();
        }
    }

    // 业务方法里只收单，不直接调银行；返回成功表示「一定会有结论」，不表示「已经付了」
    static void paySalary(Payouts payouts) throws SQLException {
        payouts.submit("salary-2026-12", "corp-account", List.of(
                new Line("alice", 1_200_000), new Line("bob", 980_000)));
    }
}
```

### 测过什么

[CrashTest](../test/CrashTest.java) 把上面这段骨架原样抽出来跑，用的是 H2 数据库和一个会去重的假银行，两边各有自己的库，每次都逐笔核对两边的账：

| 测什么 | 结果 |
|---|---|
| 一批两笔，在 40 个点（每个数据库操作和银行调用的前后）各强杀一次再恢复，银行已付和拒付各一遍 | 80 轮都对得上 |
| 杀一次后重启，恢复途中再杀一次，然后再恢复 | 240 轮都对得上 |
| 8 个实例抢 200 笔，银行的请求和回包各有 30% 超时 | 逐笔对得上 |
| 实例卡住、租约过期被接手后又醒来；8 个实例同时看到同一笔旧单 | 只付一次，只有一个去问银行 |
| 幂等键过期、人工定论、结论打架、余额不足、新单积压、银行实现抛 `Error` | 都符合上面的规则 |
| 对照组：故意每次换幂等键 | 40 轮里查出 12 轮重复付款 |

另外把骨架故意改坏 16 种（先调银行再落库、超时当拒付、重发换收款人、去掉状态守卫等），测试每种都抓得住。

没测过：MySQL、PostgreSQL、真实银行接口、数据库自己宕机。换数据库要重跑一遍。

### 边界情况

- 空批次：什么都不写，不报错。金额为零或负数：整批拒绝，一笔都不入库。
- 同一批重复提交：内容一样就当没发生，内容不一样就抛异常。
- **归档**：明细可以挪走，单号必须留着。删掉以后再有人提交同一批，会当成新单子再付一遍。
- 余额不足：这一笔直接 `FAILED`，别的照常。要「整批够钱才发」，得在收单时一次冻结全批。
- 多实例：靠 `UPDATE … WHERE` 抢，抢到的有 1 分钟租约。
- 处理的人卡住超过租约：别的实例会接手，两边可能都调银行，靠幂等键只付一次，靠规则 4 只记一次账。
- 刚检查完租约、还没发请求就卡住二十多个小时：醒来后仍会发出去，代码挡不住。这时单子早已转人工，所以人工定「未付」前必须先让银行作废这个键。
- 时间：用数据库的钟，各实例偏差不影响。`KEY_VALID` 填的 20 小时是假设银行保留 24 小时，要按银行文档改，留足余量。MySQL 各连接的时区要一致。
- 银行一直没结论：隔 30 秒起查，间隔翻倍到 16 分钟，每 10 次记一条错误日志；`STUCK` 的每小时查一次、报一次。日志要接上告警。
- **付成功以后又被退汇**：骨架没有处理。不要把 `PAID` 改回去，另记一笔退款入账。
- 冻结后账户行被删：第 3 步抛异常，这笔留在 `SENDING` 反复重试，要人处理。
- 每轮新单、旧单各最多 25 笔，逐笔串行调银行。量大就多开实例。
- 要能中途叫停（名单发错了，先停下来）：骨架没有处理。以[叫停正在跑的长任务](../../spring-batch/x10/S55-cooperative-stop.md)的骨架为底，取本页规则 1 到 4，那页有一节写明怎么拼。本页的 `runOnce` 会定时捡起所有没做完的单子，对叫停过的批次只许查结果，不许发新请求或重发。

### 和规格卡不一样的地方

- 规格卡把意图和完成写成两条记录；这里合成一行，用状态表示，完成就是状态变成定论。业务代码听本页：转账单本来就有一行，不用另建日志表。
- 规格卡要求恢复完才对外服务。这里不用等：没做完的单子金额已经冻结，新请求动不到它。业务代码听本页；做不到「没做完的东西先锁住」时，听规格卡。
- 规格卡按操作类型登记重放函数；这里只有转账一种，直接写死。再多一种操作（如发短信），照规格卡加一张类型表。
- 规格卡现在要求超过对方去重保留期的意图不直接重放，先查证或转人工（R9、硬规则 9）。本页规则 6 对「查无此笔」是这么做的。但超龄后银行一直回处理中、或查询一直失败的，本页仍留在 `SENDING` 接着查，不记 `STUCK`，人工也定不了论。业务代码听规格卡：查不清就转人工。
- 规格卡现在要求声明对方去重保留期和一次调用时限，启动时校验。本页只有常量 `KEY_VALID` 和注释，没有启动时检查。业务代码听规格卡。
- 规格卡没要求没超龄时也先查再发，也没讲结论打架怎么办，这两条是本页补的。
