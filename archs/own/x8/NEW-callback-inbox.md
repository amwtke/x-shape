# 对方的通知：验签验时间，重发只办一次回成功（自己写的例子）

[← 返回](../README.md) · [构形说明](../../../shapes/X08-state-machine.md) · X08 的 NEW 写法，没有规格卡 · [直接看「照着写」](#照着写)

这一页不是从框架里摘的，是自己写的。

## 什么时候照它写

合作方调我们的接口告诉一件已经发生的事，没收到成功就**自动重试**。要确认是对方发的、没被改过、不是很久以前的，同一条办一次，重发照样回成功。

业务例子：资金方发「已放款」「已退款」通知；支付渠道的支付结果回调。

先分清要哪一种：

| 谁会把同一个请求再发一次 | 第二次回什么 | 看哪页 |
|---|---|---|
| 对方自己：没收到回应就重试，是正常现象 | 成功（回拒绝，对方会一直重试或转人工） | 本页 |
| 只可能是截获的人：请求是一次性的，对方从不原样重发 | 拒绝 | [见过就拒](../../spring-security/x8/S42-seen-once-registry.md) |

## 固定的流程

```mermaid
flowchart LR
    A["收到原始字节"] --> B{"验签，再看时间"}
    B -->|"不过"| R["401"]
    B -->|"过"| C["解析正文<br/>开事务，插收件记录"]
    C -->|"插进去了"| D["改业务状态"]
    D -->|"提交"| OK["200"]
    D -->|"对不上：回滚"| X["409 并报警"]
    C -->|"编号已在，正文一样"| OK
    C -->|"编号已在，正文不同"| X
    C -->|"任何故障：回滚"| S["503，对方重发"]
```

收件记录和业务改动在**同一个事务**里，所以没有「处理中」状态：办到一半出错或进程没了，两样一起消失，重发照样进得来。

两条同时到：后一条插记录时等前一条结束。前一条提交了，后一条回 200；前一条回滚了，后一条自己办；等超时回 503。前一条没提交时，不许回 200。

## 你要填什么

### 签名串

```text
"v1\n" + 合作方编号 + "\n" + 通知编号 + "\n" + 签名时间（毫秒，十进制） + "\n" + 正文原始字节
```

- 前几个字段只许字母、数字、`-`、`_`，里面不会有换行；正文放最后。这样两组不同的字段拼不出同一个串。
- 正文用收到的原始字节。解析成对象再序列化回去，空格和字段顺序一变就验不过。
- 密钥编号不用进签名串：改了它只会挑错钥匙，验不过（两个编号配了同一把密钥时能过，结果没有差别）。
- 约定里写明：算法 HMAC-SHA256，签名用小写十六进制。

### 要和对方写进对接约定的几条

- 重发时通知编号不变、正文逐字节不变，**时间重新取、签名重新算**。
- 同一件事只用一个通知编号；编号在这个合作方内永不复用。
- 只有 2xx 算送达；401、409、5xx 都要重试或告诉人。问清最长重试多久。

**对方做不到重新签时间**（原样重发第一次的请求），二选一：

- 把这个合作方的时间窗（`maxAge`）放到大于它的最长重试期。截获的人重放，也只会撞上收件记录或业务状态。多出来的风险：一条从没办成的通知（回过 401、409、503，或根本没送到），截到它的人能在更久以后送进来，而且会照常办。收件记录保留期（骨架里 30 天）要大于放宽后的时间窗加 5 分钟，否则启动失败。一般选这个。
- 窗口不放：过期的重发一律 401，我方要能主动查对方的单据补账。对方有查询接口、又不接受上一条时选这个。

正文里带发送时间、重发时会变的对方，按正文比会误报 409：改成对业务字段算指纹。

### 换共享密钥

配置里每个合作方是「密钥编号 → 密钥」，同时放两把，按请求带的编号挑。

1. 生成新密钥和新编号，和旧的一起配上，发布到**所有**实例。新编号不能和在用的重名：从配置文件读成 `Map` 时，重名的一把可能悄悄盖掉另一把。
2. 确认都生效了，再让对方改用新编号签名。顺序反了，没更新的实例回 401。
3. 从日志确认旧编号不再出现（观察时间长过对方的最长重试期），删掉旧的，再发布一次。

一台一台滚动发布，换的时候不用停。要不发布就生效，把 `partners` 换成一个原子引用，新配置整份校验过再换上去。

旧密钥泄露时不等：直接删，同时配上新的，对方换好之前的通知会被拒，事后对账补齐。还没有新密钥可配时，删掉这个合作方的整个条目（回 401）；只把 `keys` 清空，启动检查会失败，别的合作方也跟着起不来。

对方用公钥签名（给了密钥清单地址）的，取钥匙照 [换密钥后重取](../../spring-security/x17/S40-key-rotation-refetch.md)，其余照本页。取不到钥匙回 503。

### 处理很慢时

办一次要调外部系统、要几秒以上的：事务里只写收件记录（连正文、状态「待办」）就回 200，后台再办。回了 200 对方就不再发，所以正文必须落库，没办完的记录清理时不能删，后台要能在重启后捡回它们：照 [意图日志与重放](../x15/S33-bank-payout.md) 的「表当队列、带租约」。本页骨架不含这一种。

## 写错了谁来拦

- 主键 `(partner_id, notify_id)` 拦住同一条办两次；带旧状态条件的更新拦住状态倒退。
- 记录单独提交、业务另开事务，没人拦：办失败以后重发会被当成已办过，这条通知就丢了。
- 解析后重新序列化再验签、字段无分隔直接拼接，联调时可能碰巧通过。
- 对方重发时不重新签时间，只有过了时间窗的重发才暴露出来。

## 照着写

### 规则

1. 先验签后解析；签名串盖住版本、合作方、编号、时间和原始正文。检查：改其中任何一个字节回 401，解析器没被调用。
2. 密钥按编号从本地配置挑，算法写死，用 `MessageDigest.isEqual` 比；密钥和签名不进日志。解析器抛的异常只记类型（消息里常带正文）。检查：日志里搜不到密钥、签名和正文。
3. 验签通过后看时间，早于 `maxAge` 或晚于现在加偏差都拒绝。检查：刚好在边上的过，多一毫秒不过。
4. 收件记录和业务改动在同一个事务里，一起提交、一起回滚。检查：改完业务后让提交失败，两张表都没变，重发能办成。
5. 用插入撞主键判断重复，不先查后插；正文一样回 200 什么都不做，不一样回 409 并报警。检查：并发发一百次，业务只改一次。
6. 改业务状态的语句带旧状态条件；状态已经到了或越过了算成功，其余对不上就回滚、回 409。检查：先发「已退款」再发「已放款」，停在已退款。
7. 只有「办完了」和「早办过了」回 200；签名或时间不对回 401，故障回 503；对外只回固定几个词。检查：停掉数据库看到 503。
8. 收件记录的保留期长过对方的最长重试期，也长过时间窗加偏差；启动时查。检查：配短了启动失败。

### 骨架

已编译，也用 H2 跑过（Java 21，纯 JDBC，SQL 按 PostgreSQL 写）。

<!-- skel -->
```java
import java.nio.charset.StandardCharsets;
import java.security.*;
import java.sql.*;
import java.time.*;
import java.util.*;
import java.util.concurrent.*;
import java.util.function.Function;
import javax.crypto.Mac;
import javax.crypto.spec.SecretKeySpec;
import javax.sql.DataSource;

/** keys：密钥编号到密钥，换钥时放两把。maxAge：签名时间最多旧多久，对方能重新签时间的给 5 分钟。maxRetry：对方最长重试多久。 */
record Partner(Map<String, byte[]> keys, Duration maxAge, Duration maxRetry) {
    @Override public String toString() { return "Partner"; }          // 规则 2：不把密钥打出来
}
record Notice(String partnerId, String keyId, String notifyId, String sentAt, byte[] body, String signature) {
    @Override public String toString() { return "Notice"; }           // 规则 2：签名和正文不打出来
}
record Event(String loanId, String type, long cents) {}
record Reply(int status, String text) {}

final class NotifyInbox {
    static final String SCHEMA = """
        CREATE TABLE inbox(
          partner_id VARCHAR(64) NOT NULL,
          notify_id  VARCHAR(64) NOT NULL,
          body_hash  CHAR(64)    NOT NULL,
          received_at BIGINT     NOT NULL,
          PRIMARY KEY (partner_id, notify_id));
        CREATE INDEX inbox_age ON inbox(received_at);
        CREATE TABLE loan(
          id VARCHAR(64) PRIMARY KEY,
          partner_id VARCHAR(64) NOT NULL,
          cents BIGINT NOT NULL,
          status VARCHAR(10) NOT NULL);   -- AWAITING / DISBURSED / REFUNDED
        """;
    static final Duration SKEW = Duration.ofMinutes(5);          // 对方的钟最多快多少
    static final Duration RETENTION = Duration.ofDays(30);
    static final int MAX_BODY = 64 * 1024;
    private static final System.Logger LOG = System.getLogger("notify");
    private static final byte[] NO_KEY = new byte[32];          // 只为让编号没配置时也算一次

    private final Map<String, Partner> partners;
    private final Function<byte[], Event> parser;                // 解析不了就抛异常
    private final DataSource db;
    private final Clock clock;

    NotifyInbox(Map<String, Partner> partners, Function<byte[], Event> parser, DataSource db, Clock clock) {
        partners.forEach((id, p) -> {
            if (!token(id) || p.keys().isEmpty() || p.keys().keySet().stream().anyMatch(k -> !token(k))
                    || p.keys().values().stream().anyMatch(k -> k.length < 32))
                throw new IllegalStateException("合作方配置不合格: " + id);
            // 规则 8：记录要比重试期和时间窗都活得长
            if (RETENTION.compareTo(p.maxRetry()) <= 0 || RETENTION.compareTo(p.maxAge().plus(SKEW)) <= 0)
                throw new IllegalStateException("收件记录保留期太短: " + id);
        });
        this.partners = Map.copyOf(partners);
        this.parser = Objects.requireNonNull(parser);
        this.db = Objects.requireNonNull(db);
        this.clock = Objects.requireNonNull(clock);
    }

    Reply handle(Notice n) {
        try {
            if (n == null || n.body() == null || n.body().length > MAX_BODY) return refuse("缺正文或太大");
            byte[] body = n.body().clone();
            // 规则 1：这一步不过，正文不解析、库不碰
            if (!token(n.partnerId()) || !token(n.keyId()) || !token(n.notifyId()) || n.signature() == null
                    || n.sentAt() == null || !n.sentAt().matches("[0-9]{1,13}")) return refuse("字段缺失或格式错");
            Partner p = partners.get(n.partnerId());
            byte[] key = p == null ? null : p.keys().get(n.keyId());     // 规则 2
            // 编号没配置也照样算和比，耗时和签名不对时差不多
            boolean same = MessageDigest.isEqual(
                    hex(sign(key == null ? NO_KEY : key, n, body)).getBytes(StandardCharsets.UTF_8),
                    n.signature().getBytes(StandardCharsets.UTF_8));
            if (key == null) return refuse("合作方或密钥编号没配置 " + n.partnerId() + "/" + n.keyId());
            if (!same) return refuse("签名不对 " + n.partnerId());
            // 规则 3
            Instant sent = Instant.ofEpochMilli(Long.parseLong(n.sentAt())), now = clock.instant();
            if (sent.isBefore(now.minus(p.maxAge())) || sent.isAfter(now.plus(SKEW)))
                return refuse("时间超出范围 " + n.partnerId() + "/" + n.notifyId());
            Event event;
            try { event = parser.apply(body.clone()); }
            catch (Exception x) {    // 规则 2：解析器的异常消息常带正文，只记类型
                LOG.log(System.Logger.Level.WARNING, "正文解析失败 " + n.partnerId() + "/" + n.notifyId() + " " + x.getClass().getName());
                return new Reply(503, "retry");
            }
            Reply r = process(n, body, event);
            LOG.log(System.Logger.Level.INFO, "通知 " + n.partnerId() + "/" + n.notifyId() + " key=" + n.keyId() + " -> " + r.status());
            return r;
        } catch (Exception e) {      // 规则 7：没有结论就让对方重发。事务已回滚，或提交结果不明，重发都安全
            LOG.log(System.Logger.Level.WARNING, "处理失败 " + (n != null && token(n.notifyId()) ? n.notifyId() : "?"), e);
            return new Reply(503, "retry");
        }
    }

    private Reply process(Notice n, byte[] body, Event e) throws Exception {
        String hash = hex(MessageDigest.getInstance("SHA-256").digest(body));
        try (Connection c = db.getConnection()) {
            c.setTransactionIsolation(Connection.TRANSACTION_READ_COMMITTED);
            c.setAutoCommit(false);
            try {
                // 规则 4、5：先插记录占住编号；别人占着没提交时，这里会等
                if (update(c, "INSERT INTO inbox VALUES (?,?,?,?) ON CONFLICT DO NOTHING",
                        n.partnerId(), n.notifyId(), hash, clock.millis()) == 0) {
                    String first = one(c, "SELECT body_hash FROM inbox WHERE partner_id=? AND notify_id=?",
                            n.partnerId(), n.notifyId());
                    c.rollback();
                    if (first == null) return new Reply(503, "retry");
                    if (first.equals(hash)) return new Reply(200, "ok");         // 规则 5、7：早办过了
                    LOG.log(System.Logger.Level.ERROR, "同一编号正文不同 " + n.partnerId() + "/" + n.notifyId());
                    return new Reply(409, "conflict");
                }
                if (!advance(c, n.partnerId(), e)) {
                    c.rollback();                                               // 规则 4：记录一起撤
                    LOG.log(System.Logger.Level.ERROR, "通知和单据对不上 " + n.partnerId() + "/" + n.notifyId());
                    return new Reply(409, "conflict");
                }
                c.commit();
                return new Reply(200, "ok");
            } catch (Throwable t) {
                try { c.rollback(); } catch (SQLException x) { t.addSuppressed(x); }   // 别盖掉原来的异常
                throw t;
            }
        }
    }

    /** 规则 6：状态只往前走。退款可以跳过放款；之后迟到的放款通知算成功、什么都不改。 */
    private boolean advance(Connection c, String partnerId, Event e) throws SQLException {
        String from = switch (e.type()) {
            case "DISBURSED" -> "('AWAITING')";
            case "REFUNDED" -> "('AWAITING','DISBURSED')";
            default -> throw new IllegalArgumentException("不认识的事件类型");
        };
        if (update(c, "UPDATE loan SET status=? WHERE id=? AND partner_id=? AND cents=? AND status IN " + from,
                e.type(), e.loanId(), partnerId, e.cents()) == 1) return true;
        String now = one(c, "SELECT status FROM loan WHERE id=? AND partner_id=? AND cents=?",
                e.loanId(), partnerId, e.cents());
        return now != null && (now.equals(e.type()) || now.equals("REFUNDED"));
    }

    /** 定时清旧记录 */
    int purge() throws SQLException {
        try (Connection c = db.getConnection()) {
            c.setAutoCommit(true);      // 连接池可能关了自动提交，那样删了等于没删
            return update(c, "DELETE FROM inbox WHERE received_at<?", clock.millis() - RETENTION.toMillis());  // 规则 8
        }
    }

    private Reply refuse(String why) {                           // 规则 7：原因只进日志
        LOG.log(System.Logger.Level.INFO, "拒绝: " + why);
        return new Reply(401, "rejected");
    }
    static byte[] sign(byte[] key, Notice n, byte[] body) throws GeneralSecurityException {
        Mac mac = Mac.getInstance("HmacSHA256");                 // 规则 2：算法写死
        mac.init(new SecretKeySpec(key, "HmacSHA256"));
        // 规则 1：分隔符不会出现在前四段里，正文放最后
        mac.update(("v1\n" + n.partnerId() + "\n" + n.notifyId() + "\n" + n.sentAt() + "\n").getBytes(StandardCharsets.UTF_8));
        return mac.doFinal(body);
    }
    static String hex(byte[] b) { return HexFormat.of().formatHex(b); }
    private static boolean token(String s) { return s != null && s.matches("[A-Za-z0-9_-]{1,64}"); }

    private static int update(Connection c, String sql, Object... args) throws SQLException {
        try (PreparedStatement s = c.prepareStatement(sql)) {
            for (int i = 0; i < args.length; i++) s.setObject(i + 1, args[i]);
            return s.executeUpdate();
        }
    }
    private static String one(Connection c, String sql, Object... args) throws SQLException {
        try (PreparedStatement s = c.prepareStatement(sql)) {
            for (int i = 0; i < args.length; i++) s.setObject(i + 1, args[i]);
            try (ResultSet r = s.executeQuery()) { return r.next() ? r.getString(1) : null; }
        }
    }
}

// 装配和调用方。锁等待超时要另设（PostgreSQL：给这个库账号设 lock_timeout），骨架里没设
final class NotifyApp {
    static NotifyInbox start(DataSource db, Map<String, Partner> partners, Function<byte[], Event> parser,
                             ScheduledExecutorService timer) {
        NotifyInbox inbox = new NotifyInbox(partners, parser, db, Clock.systemUTC());
        timer.scheduleWithFixedDelay(() -> {
            try { inbox.purge(); }
            catch (Throwable e) { System.getLogger("notify").log(System.Logger.Level.ERROR, "清理收件记录失败", e); }
        }, 1, 60, TimeUnit.MINUTES);
        return inbox;
    }

    /** HTTP 入口：正文按原始字节读进来，别先让框架解析。头名字按对接约定。 */
    static Reply onPost(NotifyInbox inbox, Map<String, String> headers, byte[] rawBody) {
        Map<String, String> h = new TreeMap<>(String.CASE_INSENSITIVE_ORDER);   // 头名不分大小写，HTTP/2 一律小写
        headers.forEach((k, v) -> { if (k != null) h.put(k, v); });   // 有的容器给一个 null 头名，putAll 会抛
        return inbox.handle(new Notice(h.get("X-Partner-Id"), h.get("X-Key-Id"), h.get("X-Notify-Id"),
                h.get("X-Timestamp"), rawBody, h.get("X-Signature")));
    }
}
```

### 测过什么

把上面这段原样抽出来，接 H2 2.4.240 的 PostgreSQL 模式跑（一次性的测试程序，没有放进仓库）：

| 测什么 | 结果 |
|---|---|
| 16 个线程同一条通知发 50 次，20 轮 | 全部 200，业务每轮只改一次 |
| 第一条停在提交前时第二条进来；第一条提交成功 / 提交失败 | 第二条都在等；前者第二条回 200 不再办，后者第一条 503、第二条办成 |
| 第一条占着超过锁等待时间（3 秒） | 第二条 503 |
| 正文改一个字节，换编号、时间、合作方、密钥编号、签名 | 401，解析器没被调用 |
| 时间在前后 5 分钟的边上和多 1 毫秒；过期原样重发和重新签名重发 | 边上过、多 1 毫秒不过；原样 401，重签 200 |
| 两把密钥都配着时新旧签名都来；删掉旧的以后 | 都 200；旧签名 401 |
| 改业务时抛错、提交时抛错，再重发 | 503，两张表都没变；重发办成 |
| 同编号换正文、金额不符、查无此单、先退款后放款、数据库报错、清理、保留期配短 | 同规则 |

核对时改了骨架（清理显式开自动提交、解析异常只记类型、`Notice` 不打字段、编号没配置也算一次签名、回滚失败不盖原异常），另写程序用 H2 重跑了主要几项，并查了日志里没有签名、密钥和正文。

没跑过：真实的 PostgreSQL（锁等待和隔离级别以它为准，上线前要重跑）、MySQL、多个应用实例、进程被强杀、真实 HTTP 入口（头名字、原始正文的读法）、数据库异常消息里带了什么。

### 边界情况

- 空输入或 null：缺任何一个字段回 401。事件类型不认识、正文解析失败回 503 并记日志（多半是约定对不齐，修好后重发能进来）。
- 重发、并发：见「固定的流程」。后到的请求占着一个数据库连接在等，要设锁等待超时（PostgreSQL 的 `lock_timeout`），超时回 503。
- 提交了但回应丢了：对方重发，回 200。
- 对方的钟：快 5 分钟以上全部回 401；慢的部分从时间窗里扣。
- 停用旧密钥的那一刻：还在路上、用旧密钥签的回 401，对方用新密钥重签后能进；原样重发的进不来，靠第 3 步的观察时间和对账。
- 对方换了编号再报同一件事：状态条件挡住，回 200。
- 乱序：这里允许退款越过放款。放款时还要记账、生成还款计划的，不能让它越过：把 `REFUNDED` 的起点收成只有 `DISBURSED`，早到的退款会回 409、等对方重发。
- 部分退款、多次退款：骨架没有处理，状态表达不了，要另记流水。
- 409：没有记下任何东西，对方重发还会再查一次。日志要接告警。
- 数量上限：正文 64 KB。限请求频率在网关做，骨架没有处理。
- 长时间运行：收件记录每小时清一次，保留 30 天。量大时分批删。30 天以后的重推只剩业务状态挡着。
- MySQL：没有 `ON CONFLICT DO NOTHING`，改成直接 `INSERT`、只把撞主键当重复（不要用 `INSERT IGNORE`，它连别的错也吞）。没试过。

### 和规格卡不一样的地方

本写法没有规格卡。对照 [X08 构形页](../../../shapes/X08-state-machine.md)：构形页讲声明出来的状态转移表；这里只有三个状态，直接写在更新语句的条件里，照本页。状态多了或分支多了，听构形页；落库推进的通用写法见 [带旧状态条件的更新](../../spring/x8/P02-cas-advance.md)。
