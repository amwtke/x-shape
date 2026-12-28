# 对方的通知：验签验时间，重发只办一次回成功（自己写的例子）

[← 返回](../README.md) · [构形说明](../../../shapes/X08-state-machine.md) · [规格卡](../../../shapes/S54-idempotent-receipt.md) · S54 幂等受理 · [直接看「照着写」](#照着写)

这一页不是从框架里摘的，是自己写的，对着规格卡 S54 写。取的是卡上最简单的一种：只改本库，记录和业务同一个事务，记录长期留着。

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
    B -->|"过"| C["解析正文，算指纹<br/>开事务，插收件记录"]
    C -->|"插进去了"| D["改业务状态"]
    D -->|"提交"| OK["200"]
    D -->|"对不上：回滚"| X["409 并报警"]
    C -->|"编号已在，指纹一样"| OK
    C -->|"编号已在，指纹不同"| X
    C -->|"任何故障：回滚"| S["503，对方重发"]
```

收件记录和业务改动在**同一个事务**里，所以没有「处理中」状态：办到一半出错或进程没了，两样一起消失，重发照样进得来。

两条同时到：后一条插记录时等前一条结束。前一条提交了，后一条回 200；前一条回滚了，后一条自己办；等超时回 503。前一条没提交时，不许回 200。

## 你要填什么

卡上要业务定的几项，本页这么填：

| 卡上的扩展点 | 本页的值 |
|---|---|
| 身份键 | `(合作方编号, 通知编号)`，合作方编号是调用方范围 |
| 内容指纹 | 单号、事件类型、金额 |
| 过期判法 | 长期留键：记录不清，隔多久再来都回 200 |
| 提交方式 | 记录和业务同一个事务；办理里只改本库 |
| 等锁时限 | `WAIT`（3 秒），要短过对方单次超时 `timeout` |

同一个编号再来，四种状态各回什么：

| 上一次的状态 | 回什么 |
|---|---|
| 在办（前一条还没提交） | 后到的等在唯一键上。等超时回 503 |
| 已完成 | 回 200，意思是「已办过」。通知不需要带回结果 |
| 失败过（含 409、503） | 记录已经跟着回滚，重做 |
| 结局不明 | 库里不会有这种记录：办理只改本库。提交结果没收到就回 503，重发时要么已完成，要么没办过 |

出错怎么归类：所有失败都按「没产生效果」，整个事务回滚。409（和单据对不上）也不存结论，对方再发会重新查一次。

记录只增不减，容量按总量算。比如每天 10 万条通知，一年约 3650 万行，建库时按这个估，行数和磁盘要接告警。库写满时插不进去，回 503，不会放行。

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
- 只有 2xx 算送达；401、409、5xx 都要重试或告诉人。问清最长重试多久、单次请求等多久超时。

**对方做不到重新签时间**（原样重发第一次的请求），二选一：

- 把这个合作方的时间窗（`maxAge`）放到大于它的最长重试期。截获的人重放，也只会撞上收件记录或业务状态。多出来的风险：一条从没办成的通知（回过 401、409、503，或根本没送到），截到它的人能在更久以后送进来，而且会照常办。收件记录不清，时间窗放多大都撞得上。一般选这个。
- 窗口不放：过期的重发一律 401，我方要能主动查对方的单据补账。对方有查询接口、又不接受上一条时选这个。

指纹只算业务字段，所以正文里的发送时间、追踪号变了仍算同一条。字段清单定下来别改：记录长期留着，老记录是按老清单算的。真要加字段，按记录里的版本号（`v1:`）照老清单比。

### 换共享密钥

配置里每个合作方是「密钥编号 → 密钥」，同时放两把，按请求带的编号挑。

1. 生成新密钥和新编号，和旧的一起配上，发布到**所有**实例。新编号不能和在用的重名：从配置文件读成 `Map` 时，重名的一把可能悄悄盖掉另一把。
2. 确认都生效了，再让对方改用新编号签名。顺序反了，没更新的实例回 401。
3. 从日志确认旧编号不再出现（观察时间长过对方的最长重试期），删掉旧的，再发布一次。

一台一台滚动发布，换的时候不用停。要不发布就生效，把 `partners` 换成一个原子引用，新配置整份校验过再换上去。

旧密钥泄露时不等：直接删，同时配上新的，对方换好之前的通知会被拒，事后对账补齐。还没有新密钥可配时，删掉这个合作方的整个条目（回 401）；只把 `keys` 清空，启动检查会失败，别的合作方也跟着起不来。

对方用公钥签名（给了密钥清单地址）的，取钥匙照 [换密钥后重取](../../spring-security/x17/S40-key-rotation-refetch.md)，其余照本页。取不到钥匙回 503。

### 处理很慢时

办一次要调外部系统、要几秒以上的：这时受理要办的事只是「收下」。事务里只写收件记录（连正文、状态「待办」）就回 200，重发回 200 表示已收下；后台再办。回了 200 对方就不再发，所以正文必须落库，后台要能在重启后捡回没办完的记录：照 [意图日志与重放](../x15/S33-bank-payout.md) 的「表当队列、带租约」。本页骨架不含这一种。

## 写错了谁来拦

- 主键 `(partner_id, notify_id)` 拦住同一条办两次；带旧状态条件的更新拦住状态倒退。
- 记录单独提交、业务另开事务，没人拦：办失败以后重发会被当成已办过，这条通知就丢了。
- 给收件记录加清理任务，没人拦：清掉以后的重推会当新通知办。
- 指纹里混进时间戳、追踪号，只有重发换了这些值时才误报 409。
- 解析后重新序列化再验签、字段无分隔直接拼接，联调时可能碰巧通过。
- 对方重发时不重新签时间，只有过了时间窗的重发才暴露出来。

## 照着写

### 规则

1. 先验签后解析；签名串盖住版本、合作方、编号、时间和原始正文。检查：改其中任何一个字节回 401，解析器没被调用。
2. 密钥按编号从本地配置挑，算法写死，用 `MessageDigest.isEqual` 比；密钥和签名不进日志。解析器抛的异常只记类型（消息里常带正文）。检查：日志里搜不到密钥、签名和正文。
3. 验签通过后看时间，早于 `maxAge` 或晚于现在加偏差都拒绝。检查：刚好在边上的过，多一毫秒不过。
4. 收件记录和业务改动在同一个事务里，一起提交、一起回滚。检查：改完业务后让提交失败，两张表都没变，重发能办成。
5. 用插入撞主键判断重复，不先查后插；指纹一样回 200 什么都不做，不一样回 409 并报警。检查：并发发一百次，业务只改一次。
6. 改业务状态的语句带旧状态条件；状态已经到了或越过了算成功，其余对不上就回滚、回 409。检查：先发「已退款」再发「已放款」，停在已退款。
7. 只有「办完了」和「早办过了」回 200；签名或时间不对回 401，故障回 503；对外只回固定几个词。检查：停掉数据库看到 503。
8. 收件记录长期留着，不设清理任务；同一编号隔多久再来都回 200。这样记录一定活得过对方的重发窗口。检查：办完以后把时钟推过一年，原样重签再发，回 200，业务不变。
9. 指纹只用定内容的业务字段（单号、类型、金额），按固定顺序拼好再算；时间戳、追踪号、签名不进键和指纹。检查：只改正文里的追踪号重发，回 200；改金额重发，回 409。
10. 等前一条的时间要有上限，并且短过对方单次超时；启动时查。超时回 503。检查：上限配得不小于对方超时，启动失败。
11. 在办、已完成、失败过、结局不明四种各回什么，照上面的表定好；办理里只改本库，不调外部系统。要调外部系统就不能照抄本页的事务写法。检查：办到一半让它失败，重发能办成。

### 骨架

已编译，也用 H2 跑过（Java 21，纯 JDBC，SQL 按 PostgreSQL 写）。

<!-- skel -->
```java
import java.nio.charset.StandardCharsets;
import java.security.*;
import java.sql.*;
import java.time.*;
import java.util.*;
import java.util.function.Function;
import javax.crypto.Mac;
import javax.crypto.spec.SecretKeySpec;
import javax.sql.DataSource;

/** keys：密钥编号到密钥，换钥时放两把。maxAge：签名时间最多旧多久，对方能重新签时间的给 5 分钟。timeout：对方单次请求等多久。 */
record Partner(Map<String, byte[]> keys, Duration maxAge, Duration timeout) {
    @Override public String toString() { return "Partner"; }          // 规则 2：不把密钥打出来
}
record Notice(String partnerId, String keyId, String notifyId, String sentAt, byte[] body, String signature) {
    @Override public String toString() { return "Notice"; }           // 规则 2：签名和正文不打出来
}
record Event(String loanId, String type, long cents) {}
record Reply(int status, String text) {}

final class NotifyInbox {
    // 规则 8：inbox 只增不删，同一编号永远认得出
    static final String SCHEMA = """
        CREATE TABLE inbox(
          partner_id VARCHAR(64) NOT NULL,
          notify_id  VARCHAR(64) NOT NULL,
          fingerprint VARCHAR(80) NOT NULL,
          received_at BIGINT     NOT NULL,
          PRIMARY KEY (partner_id, notify_id));
        CREATE TABLE loan(
          id VARCHAR(64) PRIMARY KEY,
          partner_id VARCHAR(64) NOT NULL,
          cents BIGINT NOT NULL,
          status VARCHAR(10) NOT NULL);   -- AWAITING / DISBURSED / REFUNDED
        """;
    static final Duration SKEW = Duration.ofMinutes(5);          // 对方的钟最多快多少
    static final Duration WAIT = Duration.ofSeconds(3);          // 每条语句最多等多久（含等别人的锁）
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
            // 规则 10：我方还在等，对方已经超时重发，连接会越堆越多
            if (WAIT.compareTo(p.timeout()) >= 0)
                throw new IllegalStateException("等锁时限要短过对方单次超时: " + id);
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
            Reply r = process(n, event);
            LOG.log(System.Logger.Level.INFO, "通知 " + n.partnerId() + "/" + n.notifyId() + " key=" + n.keyId() + " -> " + r.status());
            return r;
        } catch (Exception e) {      // 规则 7：没有结论就让对方重发。事务已回滚，或提交结果不明，重发都安全
            LOG.log(System.Logger.Level.WARNING, "处理失败 " + (n != null && token(n.notifyId()) ? n.notifyId() : "?"), e);
            return new Reply(503, "retry");
        }
    }

    private Reply process(Notice n, Event e) throws Exception {
        // 规则 9：只拿业务字段算。类型只认两种，金额是数字，唯一可能带换行的单号放最后
        if (e.loanId() == null || !("DISBURSED".equals(e.type()) || "REFUNDED".equals(e.type())))
            throw new IllegalArgumentException("缺单号或不认识的事件类型");
        String print = "v1:" + hex(MessageDigest.getInstance("SHA-256")
                .digest((e.type() + "\n" + e.cents() + "\n" + e.loanId()).getBytes(StandardCharsets.UTF_8)));
        try (Connection c = db.getConnection()) {
            c.setTransactionIsolation(Connection.TRANSACTION_READ_COMMITTED);
            c.setAutoCommit(false);
            try {
                // 规则 4、5、11：一步插记录占住编号；别人占着没提交时，这里会等（在办），最多等 WAIT
                if (update(c, "INSERT INTO inbox VALUES (?,?,?,?) ON CONFLICT DO NOTHING",
                        n.partnerId(), n.notifyId(), print, clock.millis()) == 0) {
                    String first = one(c, "SELECT fingerprint FROM inbox WHERE partner_id=? AND notify_id=?",
                            n.partnerId(), n.notifyId());
                    c.rollback();
                    if (first == null) return new Reply(503, "retry");
                    if (first.equals(print)) return new Reply(200, "ok");        // 规则 5、7：早办过了
                    LOG.log(System.Logger.Level.ERROR, "同一编号内容不同 " + n.partnerId() + "/" + n.notifyId());
                    return new Reply(409, "conflict");
                }
                if (!advance(c, n.partnerId(), e)) {
                    c.rollback();                                               // 规则 4、11：记录一起撤，重发重做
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
            s.setQueryTimeout((int) WAIT.toSeconds());                     // 规则 10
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

// 调用方。锁等待超时最好再在库上设一道（PostgreSQL：给这个库账号设 lock_timeout）
final class NotifyApp {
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
| 两个线程同时送同一条通知，100 轮 | 都回 200，每条只留一条记录 |
| 第一条停在提交前时第二条进来，之后第一条提交 | 第二条在等，两条都回 200 |
| 第一条占着不提交，库的锁超时放到 10 秒 | 第二条约 3 秒回 503（`WAIT` 生效） |
| 同一编号：只改追踪号；改金额；改事件类型 | 200；409；409，单据不动 |
| 时钟推过 400 天，重新签名再发 | 200 |
| 改业务时抛错、提交时抛错，再重发 | 503，两张表都没变；重发办成 |
| 对方超时配得不大于 `WAIT` | 启动失败 |

改成指纹、去掉清理以前的那一版还测过下面几项，这几段代码没改，这次没重跑：改签名串任意字段回 401 且解析器没被调用；时间窗的两个边；换密钥时新旧签名；金额不符、查无此单、先退款后放款。

没跑过：真实的 PostgreSQL（锁等待、语句超时和隔离级别以它为准，上线前要重跑）、MySQL、多个应用实例、进程被强杀、真实 HTTP 入口（头名字、原始正文的读法）、数据库异常消息里带了什么。

### 边界情况

- 空输入或 null：缺任何一个字段回 401。事件类型不认识、正文解析失败回 503 并记日志（多半是约定对不齐，修好后重发能进来）。
- 重发、并发：见「固定的流程」。后到的请求占着一个数据库连接在等，最多等 `WAIT`，超时回 503。这个上限管单条语句，不管向连接池要连接和提交，那两处在连接池和库上配。
- 提交了但回应丢了：对方重发，回 200。
- 对方的钟：快 5 分钟以上全部回 401；慢的部分从时间窗里扣。
- 停用旧密钥的那一刻：还在路上、用旧密钥签的回 401，对方用新密钥重签后能进；原样重发的进不来，靠第 3 步的观察时间和对账。
- 对方换了编号再报同一件事：状态条件挡住，回 200。
- 乱序：这里允许退款越过放款。放款时还要记账、生成还款计划的，不能让它越过：把 `REFUNDED` 的起点收成只有 `DISBURSED`，早到的退款会回 409、等对方重发。
- 部分退款、多次退款：骨架没有处理，状态表达不了，要另记流水。
- 409：没有记下任何东西，对方重发还会再查一次。日志要接告警。
- 数量上限：正文 64 KB。限请求频率在网关做，骨架没有处理。
- 长时间运行：收件记录只增不减。表太大时可以按时间分区、挪到便宜的盘，但主键要仍能查到所有老记录，不能删。
- MySQL：没有 `ON CONFLICT DO NOTHING`，改成直接 `INSERT`、只把撞主键当重复（不要用 `INSERT IGNORE`，它连别的错也吞）。没试过。

### 和规格卡不一样的地方

- 卡要求声明容量和峰值，启动时算。本页长期留键，记录没有条数上限，启动时只查等锁时限。业务代码听本页，但总量要按上面的办法估，并接告警。
- 卡把「时钟偏差」「重发窗口」用在过期判法和保留期上。本页记录不删，这两个算式用不上；`SKEW` 只管签名时间最多超前多少。业务代码听本页。以后要加清理，听规格卡：先定过期判法，再算保留期。
- 卡在「查重」之外不讲验签和签名时间。本页的规则 1 到 3 是这一页自己的，业务代码听本页。签名时间每次重发都重取，不能当卡里的「首次发起时刻」用。
