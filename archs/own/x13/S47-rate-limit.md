# 一段时间内最多几次（自己写的例子）

[← 返回](../README.md) · [规格卡](../../../shapes/S47-rate-limit.md) · X13 限额与流控，S47 按键限速 · [直接看「照着写」](#照着写)

自己写的，不是框架里认出来的。写的时候对照过的 Spring Framework 和 Spring Security 源码里没有这种写法，下面没有框架源码可贴；后来在 Spring Cloud Gateway 里找到了实例，见 [按键限速](../../spring-cloud/x13/S47-rate-limit-by-key.md)。

属于 S47 按键限速：次数随时间恢复。和旁边几个变体的区别：[S25](../../../shapes/S25-constraint-aggregation.md) 管多方提限制取最严；[S26](../../../shapes/S26-hierarchical-charge.md) 记占用，要有人归还；[S27](../../../shapes/S27-watermark-backpressure.md) 看积压量停和放。[限同时在跑几个](../../spring/x13/S48-concurrency-throttle.md) 也不是一回事：那边跑完就还，这里**做完了次数也不回来，只能等时间过去**。「最多同时 20 个在途请求」用那一页，「每秒最多 50 个请求」用本页；两样都要就两道都过。

## 什么时候照它写

同一个对象在一段时间内只许做 N 次，超了就拒，并告诉对方多久后再来。业务例子：同一手机号每分钟最多发 1 条验证码、每天最多 10 条；同一来源地址每小时最多试 20 次登录；某商户每秒最多 50 个请求。

什么时候别用：

- 限同时在场的个数：用上面链接的那一页。
- 累计金额、部门个人额度这类要记账的：用 S26。「一个验证码最多猜 5 次」：次数记在验证码那一行上，随它一起作废。

## 固定的流程

**先占次数，占到了才做事。** 先数一数、做事、再记一笔的写法，32 个并发请求会同时数到 0。

```mermaid
flowchart LR
    A["收到请求"] --> B["一步占下<br/>所有维度的次数"]
    B -->|"有一个维度满了"| R["已占的退回<br/>答：N 秒后再来"]
    B -->|"全占到"| W["做事"]
    W -->|"做成、失败、结果不明"| K["次数照扣"]
    W -->|"确定没发出去"| F["退回次数"]
```

本页用**令牌桶**：每个键最多攒 `burst` 次，每过 `interval` 回来一次。每个键只存一个数：这个桶什么时候回满。占一次，就把它往后推一个 `interval`；推得比现在超前超过 `burst` 个 `interval` 就是满了。

**为什么不用固定窗口**（按整分钟、整小时数个数）：窗口边界两侧能放过两倍。「每分钟 1 条」会在 00:59 和 01:00 连发两条，这正是要防的事。固定窗口在这些时候无所谓：业务说的就是自然日、自然月的配额；上限只是防滥用的粗线，一时两倍伤不到下游。要改用令牌桶的时候：间隔本身是需求、下游超一点就报错或罚款、两倍就够猜中密码。

**参数怎么算**：任意长为 T 的一段时间内，令牌桶最多放过 `burst + T ÷ interval − 1` 次（T 是 `interval` 的整数倍时）。所以它也不是填 `burst=N、interval=T÷N` 就行，那样一段里能放过 `2N−1` 次。

| 需求 | burst | interval | 实际效果 |
|---|---|---|---|
| 每分钟 1 条 | 1 | 1 分钟 | 两条至少隔 60 秒 |
| 每小时 20 次（严格不超过） | 10 | 6 分钟 | 任意一小时最多 19 次，长期每小时 10 次 |
| 每秒 50 个（严格不超过） | 25 | 40 毫秒 | 任意一秒最多 49 个，长期每秒 25 个 |
| 每天 10 条（自然日） | 10 | 1 天 | 键里带日期；当天用完，零点换新键 |

既要任意一段都不超过 N、又要长期跑得满 N，令牌桶只能 `burst` 取 1、`interval` 取 T÷N，匀速放、一个也攒不了。还想允许突发的，得记下每一次的时间（滑动日志），本页不写。

## 你要填什么

- 每条限制的 `burst`、`interval`，按上表算。
- 每个键取什么、怎么归一化：手机号统一带不带区号；来源地址只信自己网关写进来的那个值，IPv6 按 /64 段算（推断，按你的网络定）。
- 别人能不能替本人把次数用光。按手机号限的两条，谁都能触发：拿别人的号每分钟请求一次，一个来源地址十分钟就能用完当天 10 条，本人当天收不到验证码。必须选一个：接受，并给本人别的验证办法；发送前先过图形验证码（只是抬高成本）；改成「号码加来源地址」限 10 条，再加一条宽一些的单号码上限（多换几个来源仍能用光，轰炸的上限也跟着变高）。按账号限登录同理，见「边界情况」。
- 「确定没发出去」在你的对接里是哪几种错误；限流的存储坏了时这个用途怎么办：

| 用途 | 存储故障时 | 理由 |
|---|---|---|
| 登录、找回密码、验证码校验 | 拒绝，或降到本机限 | 放行等于开门给人撞库 |
| 发短信、打电话、发邮件 | 拒绝，或降到本机限 | 放行要花钱、骚扰人 |
| 普通查询接口 | 放行，同时报警 | 限流坏了不该拖垮查询 |

降到本机限时，N 个实例合起来最多是单机的 N 倍，单机参数要按这个调小。

## 写错了谁来拦

编译器只管类型。先数后记、退多了次数、参数算错、存储出错时默默放行，都不会报错，只能靠并发测试和对短信账单。数据库主键能拦住同一个键插出两行。

## 照着写

单实例、重启清零可以接受，用第一块。多实例或重启不能清零，用第二块。

### 规则

1. 先占次数再做事，「判断够不够」和「记上」是一步：内存版在 `compute` 里，数据库版用带条件的 `UPDATE` 或插入看结果。检查：32 个线程抢 `burst=10`，恰好 10 个成功。
2. 几个维度（手机号、来源地址、全局）全占到才做；有一个满了，这次已占的全部退回（内存版逐个还，数据库版整个事务回滚）。所有请求按同样的顺序占。检查：被拒一百次，别的维度余量不变。
3. 键用归一化后的值做带密钥的哈希。占次数放在查账号之前，账号存在不存在用同样的键、同样计数、同样答复。检查：表里搜不到手机号；两种账号第几次被拒一样。
4. 只有确定没发出去、没花钱才退次数（本机拼内容出错、连接都没建立）。超时、对方报错、结果不明都不退。退的时候扣掉已经过去的时间（占了多久就少退多久，超过一个 `interval` 就不退），否则会多放。检查：让网关超时，次数照扣。
5. `burst` 和 `interval` 按「任意一段内最多放过几次」算，不照抄需求里的数字。检查：拨时钟连续请求，数任意一段里成功的次数。
6. 超了答「多少秒后再来」（向上取整），话术不分哪个维度满了；哪个维度只记进内部日志，日志里不带手机号和密码。检查：几种被拒的回应除了秒数一模一样。
7. 存储出错时走哪条路（拒绝、本机限、放行）在装配时写明，缺省拒绝。检查：停掉数据库，看登录是不是被拒。
8. 键是外面传来的：表要清，内存版还要有条数上限，满了拒新键（全局那个空键除外）。只删已经回满的（和没有这一行等价）。时间只从注入的 `Clock` 拿。检查：灌一批键，过期后清得掉；没回满的删不掉。

### 骨架

单机内存版。已编译，跑过并发测试，见下面「测过什么」（Java 21）。

<!-- skel -->
```java
import java.nio.charset.StandardCharsets;
import java.security.GeneralSecurityException;
import java.time.*;
import java.util.*;
import java.util.concurrent.*;
import javax.crypto.Mac;
import javax.crypto.spec.SecretKeySpec;
/** 一条限制：最多攒 burst 次，每过 interval 回一次。 */
record Rule(String name, int burst, Duration interval) {
    Rule { if (burst < 1 || interval.toMillis() < 1) throw new IllegalArgumentException(name); } }
record Need(Rule rule, String key) {}
record Permit(boolean ok, long retryAfterMs, String blockedBy, Runnable refund) {}
final class MemoryLimiter {
    private final ConcurrentHashMap<String, Long> fullAt = new ConcurrentHashMap<>();   // 值：这个桶什么时候回满
    private final Clock clock;       // 规则 8
    private final int maxKeys;
    private volatile long lastPurge;
    MemoryLimiter(Clock clock, int maxKeys) { this.clock = clock; this.maxKeys = maxKeys; }

    Permit acquire(List<Need> needs) {
        Deque<Runnable> taken = new ConcurrentLinkedDeque<>();
        Runnable refund = () -> { for (Runnable r; (r = taken.pollFirst()) != null; ) r.run(); };   // 调两次也只退一次
        for (Need n : needs) {
            long wait = take(n, taken);
            if (wait > 0) {          // 规则 2：有一个满了，前面占的退回
                refund.run();
                return new Permit(false, wait, n.rule().name(), refund);
            }
        }
        return new Permit(true, 0, null, refund);
    }

    private long take(Need n, Deque<Runnable> taken) {
        String k = n.rule().name() + ":" + n.key();
        long gap = n.rule().interval().toMillis(), ahead = gap * (n.rule().burst() - 1);
        boolean capped = !n.key().isEmpty();          // 空键是全局那一个，不受条数上限，否则表一满连老用户也全拒
        if (capped && fullAt.size() >= maxKeys && !fullAt.containsKey(k)) purge();
        long[] wait = {0}, at = {0};
        fullAt.compute(k, (x, old) -> {         // 规则 1：判断和记上是一步
            long now = clock.millis();
            if (capped && old == null && fullAt.size() >= maxKeys) { wait[0] = 1000; return null; }   // 规则 8：满了拒新键
            long base = old == null ? now : Math.max(old, now);
            if (base - now > ahead) { wait[0] = base - now - ahead; return old; }
            at[0] = now;
            return base + gap;
        });
        if (wait[0] == 0) taken.add(() -> fullAt.computeIfPresent(k, (x, v) -> {
            long now = clock.millis();
            long left = gap - Math.max(0, now - at[0]);   // 规则 4：过去的时间已经自己回来了，只退剩下的
            if (left <= 0) return v;
            return v - left > now ? v - left : null;
        }));
        return wait[0];
    }

    void purge() {
        long now = clock.millis();
        if (now >= lastPurge && now - lastPurge < 1000) return;   // 别每个请求都扫一遍；时钟回拨时照样能扫
        lastPurge = now;
        fullAt.values().removeIf(v -> v <= now);  // 规则 8：只删回满的
    }
}
/** 只有确定「没发出去、没花钱」才抛它。 */
final class NotSent extends RuntimeException { NotSent(String why) { super(why); } }
final class TooMany extends RuntimeException {
    final long retryAfterSeconds;
    TooMany(long ms) { super("操作太频繁，请稍后再试"); retryAfterSeconds = (ms + 999) / 1000; }
}
interface Gateway { void send(String phone, String text); }
// 装配和调用方。phone 进来前已经归一化；ip 取自己网关写的值
final class SmsService {
    static final Rule PER_IP = new Rule("ip", 10, Duration.ofMinutes(6));          // 规则 5：任意一小时最多 19
    static final Rule PER_MINUTE = new Rule("phone-min", 1, Duration.ofMinutes(1));
    static final Rule PER_DAY = new Rule("phone-day", 10, Duration.ofDays(1));     // 键带日期，就是按自然日
    static final Rule ALL = new Rule("sms-all", 25, Duration.ofMillis(40));        // 任意一秒最多 49
    private final MemoryLimiter limiter;
    private final Gateway gateway;
    private final Clock clock;
    private final SecretKeySpec secret;

    SmsService(Gateway gateway, byte[] secret, Clock clock) {
        this.gateway = gateway; this.clock = clock;
        this.secret = new SecretKeySpec(secret, "HmacSHA256");
        this.limiter = new MemoryLimiter(clock, 100_000);
    }
    private String hash(String raw) {           // 规则 3：表里和日志里都没有原文
        try {
            Mac mac = Mac.getInstance("HmacSHA256");
            mac.init(secret);
            return Base64.getEncoder().encodeToString(mac.doFinal(raw.getBytes(StandardCharsets.UTF_8)));
        } catch (GeneralSecurityException e) { throw new IllegalStateException(e); }
    }

    void sendCode(String phone, String ip, String text) {
        String p = hash(phone);
        ZonedDateTime now = ZonedDateTime.now(clock);
        Permit permit = limiter.acquire(List.of(new Need(PER_IP, hash(ip)), new Need(PER_MINUTE, p),
                new Need(PER_DAY, p + now.toLocalDate()), new Need(ALL, "")));
        if (!permit.ok()) {                     // 规则 6：对外一句话，维度只进日志
            System.getLogger("limit").log(System.Logger.Level.INFO, "被限 " + permit.blockedBy());
            long toMidnight = Duration.between(now, now.toLocalDate().plusDays(1).atStartOfDay(now.getZone())).toMillis();
            throw new TooMany(PER_DAY.name().equals(permit.blockedBy()) ? toMidnight : permit.retryAfterMs());
        }
        try {
            gateway.send(phone, text);
        } catch (NotSent e) {                   // 规则 4：别的异常一律不退
            permit.refund().run();
            throw e;
        }
    }
}
```

数据库版。多实例共用一张表；调用方换成登录，说明账号那一维怎么放。`hash` 用第一块那种带密钥的哈希。

<!-- skel -->
```java
import java.sql.*;
import java.text.Normalizer;
import java.time.*;
import java.util.*;
import java.util.concurrent.*;
import java.util.concurrent.atomic.AtomicBoolean;
import java.util.function.*;
import javax.sql.DataSource;
record Rule(String name, int burst, Duration interval) {
    Rule { if (burst < 1 || interval.toMillis() < 1) throw new IllegalArgumentException(name); } }   // 0 毫秒等于不限
record Need(Rule rule, String key) { String id() { return rule.name() + ":" + key; } }
record Permit(boolean ok, long retryAfterMs, String blockedBy, Runnable refund) {}
enum OnFailure { DENY, LOCAL, ALLOW }
final class JdbcLimiter {
    static final String SCHEMA = """
        CREATE TABLE rate_bucket(k VARCHAR(120) PRIMARY KEY, full_at BIGINT NOT NULL);
        CREATE INDEX rate_bucket_full ON rate_bucket(full_at);""";
    private final DataSource db;
    private final Clock clock;          // 规则 8：应用时间，各实例要对时
    private final OnFailure onFailure;  // 规则 7
    private final Function<List<Need>, Permit> local;   // 只有 LOCAL 用：接第一块的内存版，参数调小
    JdbcLimiter(DataSource db, Clock clock, OnFailure onFailure, Function<List<Need>, Permit> local) {
        this.db = db; this.clock = clock; this.local = local;
        this.onFailure = onFailure == null ? OnFailure.DENY : onFailure;   // 规则 7：没指定就拒绝
    }
    Permit acquire(List<Need> needs) {
        // 规则 2：同一顺序，不死锁。空键（全局）排最后：被别的维度拒掉的请求碰不到全局那一行，堵不住别人
        List<Need> sorted = needs.stream().sorted(Comparator.comparing((Need n) -> n.key().isEmpty()).thenComparing(Need::id)).toList();
        for (int attempt = 0; attempt < 5; attempt++) {
            try (Connection c = db.getConnection()) {
                c.setTransactionIsolation(Connection.TRANSACTION_READ_COMMITTED);  c.setAutoCommit(false);
                try {
                    long now = clock.millis();
                    for (Need n : sorted) {
                        long wait = take(c, n, now);
                        if (wait > 0) {
                            c.rollback();           // 规则 2：前面占的一起撤销
                            return new Permit(false, wait, n.rule().name(), () -> {});
                        }
                    }
                    c.commit();
                    AtomicBoolean refunded = new AtomicBoolean();   // 调两次也只退一次
                    return new Permit(true, 0, null, () -> { if (refunded.compareAndSet(false, true)) refund(sorted, now); });
                } catch (SQLException e) { c.rollback(); throw e; }
            } catch (SQLException e) {
                String s = String.valueOf(e.getSQLState());
                if (s.startsWith("23") || s.startsWith("40")) continue;   // 别人刚插了同一个键，或死锁：整个重来
                System.getLogger("limit").log(System.Logger.Level.ERROR, "限流存储出错 " + s);
                return switch (onFailure) {         // 规则 7
                    case DENY -> new Permit(false, 5000, "store-down", () -> {});
                    case LOCAL -> local.apply(needs);
                    case ALLOW -> new Permit(true, 0, null, () -> {});
                };
            }
        }
        return new Permit(false, 1000, "contention", () -> {});
    }
    private long take(Connection c, Need n, long now) throws SQLException {
        long gap = n.rule().interval().toMillis(), ahead = gap * (n.rule().burst() - 1);
        for (int i = 0; i < 3; i++) {
            // 规则 1：条件和加一在同一条语句里
            if (update(c, "UPDATE rate_bucket SET full_at = CASE WHEN full_at > ? THEN full_at ELSE ? END + ? "
                    + "WHERE k = ? AND full_at <= ?", now, now, gap, n.id(), now + ahead) == 1) return 0;
            try (PreparedStatement p = c.prepareStatement("SELECT full_at FROM rate_bucket WHERE k = ?")) {
                p.setString(1, n.id());
                try (ResultSet r = p.executeQuery()) {
                    if (!r.next()) {
                        update(c, "INSERT INTO rate_bucket(k, full_at) VALUES (?, ?)", n.id(), now + gap);  // 撞主键就重来
                        return 0; }
                    if (r.getLong(1) > now + ahead) return r.getLong(1) - now - ahead;   // 真满了
                }
            }   // 走到这里：刚才没有这一行，现在别人插好了，回去再 UPDATE
        }
        return 1000;
    }
    private void refund(List<Need> needs, long takenAt) {
        try (Connection c = db.getConnection()) {
            c.setAutoCommit(true);                     // 一维一条；连接池缺省值可能不是自动提交
            for (Need n : needs) {
                long left = n.rule().interval().toMillis() - Math.max(0, clock.millis() - takenAt);
                if (left > 0)                          // 规则 4：只退还没自己回来的那部分
                    update(c, "UPDATE rate_bucket SET full_at = full_at - ? WHERE k = ?", left, n.id()); }
        } catch (SQLException e) {                     // 退不成就照扣
            System.getLogger("limit").log(System.Logger.Level.WARNING, "退次数失败 " + e.getSQLState()); }
    }
    int purge() throws SQLException {       // 规则 8：留一分钟余量给各实例的时钟差
        try (Connection c = db.getConnection()) {
            c.setAutoCommit(true);
            return update(c, "DELETE FROM rate_bucket WHERE full_at <= ?", clock.millis() - 60_000); }
    }
    private static int update(Connection c, String sql, Object... args) throws SQLException {
        try (PreparedStatement p = c.prepareStatement(sql)) {
            p.setQueryTimeout(1);
            for (int i = 0; i < args.length; i++) p.setObject(i + 1, args[i]);
            return p.executeUpdate(); }
    }
}
// 装配和调用方
final class LoginService {
    static final Rule PER_IP = new Rule("login-ip", 10, Duration.ofMinutes(6));      // 规则 5：任意一小时最多 19
    static final Rule PER_NAME = new Rule("login-name", 5, Duration.ofMinutes(12));  // 任意一小时最多 9
    static final Rule ALL = new Rule("login-all", 50, Duration.ofMillis(10));        // 也管住表的增长速度
    private final JdbcLimiter limiter;
    private final UnaryOperator<String> hash; private final BiPredicate<String, String> passwordOk;   // 账号不存在也要走假比对
    LoginService(DataSource db, UnaryOperator<String> hash, BiPredicate<String, String> passwordOk) {
        this.limiter = new JdbcLimiter(db, Clock.systemUTC(), OnFailure.DENY, null);
        this.hash = hash; this.passwordOk = passwordOk;
        Executors.newSingleThreadScheduledExecutor().scheduleWithFixedDelay(() -> {
            try { limiter.purge(); } catch (Throwable e) { System.getLogger("limit").log(System.Logger.Level.ERROR, "清理失败", e); }
        }, 10, 10, TimeUnit.MINUTES);
    }
    /** ip 取自己网关写的值、已归一化。返回 0 表示登录成功；-1 账号或密码错；正数是多少秒后再试。 */
    long login(String name, String ip, String password) {
        // 规则 3：限次数和查账号用同一个归一化结果，否则换个大小写、加个空格就是一个新桶
        String user = Normalizer.normalize(name, Normalizer.Form.NFKC).strip().toLowerCase(Locale.ROOT);
        // 规则 3：先占次数，再碰账号表；成功、失败都不退
        Permit p = limiter.acquire(List.of(new Need(PER_IP, hash.apply(ip)), new Need(PER_NAME, hash.apply(user)), new Need(ALL, "")));
        if (!p.ok()) return (p.retryAfterMs() + 999) / 1000;     // 规则 6
        return passwordOk.test(user, password) ? 0 : -1;
    }
}
```

### 测过什么

测试代码没有进仓库，从页面里抽出两块骨架原样运行（Java 21）。

| 块 | 测了什么 | 结果 |
|---|---|---|
| 内存版 | 32 线程抢 `burst=10`，500 轮；拨时钟看恢复；一个维度满时别的维度不被扣；退两次、迟到的退、时钟回拨后退；带随机退次数时任意窗口不超过公式 | 通过 |
| 内存版 | 上限 1 万、灌 2 万个键：停在 1 万，拒新键，过期后清到只剩 1 个；表满时全局键照常能占 | 通过 |
| 内存版 | 随机间隔请求 20 万次，数任意窗口里放过的最多次数 | 1、19、49，和参数表一致 |
| 数据库版 | H2 2.3.232 和 2.4.240：32 线程抢全新的键 10 次，200 轮；恢复、整体回滚、退次数、清理、停库后三种选择；连接缺省非自动提交时的退和清理；全局行被锁时按来源被拒的请求不受影响 | 通过 |
| `LoginService` | H2：停库时拒绝；账号名大小写、首尾空格、全角写法落进同一个桶 | 通过 |

数据库版第一次跑时查出一个并发错误：`UPDATE` 没改到行、紧接着 `SELECT` 看到别人刚插的行，就误判成满了。现在的 `take` 会回去再 `UPDATE` 一次。

没测过：MySQL、PostgreSQL、多个进程、时钟偏差、语句超时、提交结果不明、业务事务里调用。换数据库要重跑并发测试。

### 边界情况

- 空输入或 null：键为 null 时归一化或 `hash` 直接抛，不占次数。超长的键经过 `hash` 长度固定；不经哈希直接入库会超过列宽，报错后走 `OnFailure`，`ALLOW` 就成了绕过。来源地址拿不到时不要填空串，那会让所有人共用一个桶，应当拒绝并报警。
- 重复提交：每次都占一次；不想重复做要另做幂等。并发：被全局维度拒掉的请求，会短暂占着前面的维度，同一瞬间的另一个请求可能因此被多拒一次。只会少放，不会多放。
- 事务：`JdbcLimiter` 用自己的连接、自己提交，业务事务回滚不会把次数退回（要退只走 `refund`）。传进来的 `DataSource` 不能是会并进当前业务事务的那种代理（推断：如 Spring 的事务感知代理），否则它的提交、回滚会落到业务事务上。在业务事务里调用时一个请求占两个连接，连接池要够。
- 「多久后再来」取最先满的那个维度，别的维度可能还要更久。失败或结果不明：退次数是尽力而为，进程中途没了就照扣。数据库提交结果不明时按存储故障处理，可能白扣一次。热点行上的语句超过 1 秒超时也按存储故障处理，`ALLOW` 的接口在拥堵时会放行。
- 数量上限：内存版最多约 `maxKeys` 个键（并发下可多出线程数那么几个）。满了以后新来的人全被拒，有人不停换键就能造成这个局面，所以要报警，前面还得有网关层的限制。按天的键要留到回满为止，每占一次多留一天，最多 10 天。所以 `maxKeys` 不能只按一天的手机号数配，要按高峰期每天新来的手机号数乘平均留几天估，再加活跃来源地址数。数据库版没有条数上限。被拒的请求整个回滚，不留行，行数受 `ALL` 的速率限制；自然日那种键的行最多留 10 天。
- 热点：`ALL` 是一行，放行的请求在它上面排队。全局额度被人打满时所有人一起被拒，要单独报警。请求量大就按实例分摊额度，或换专门的限流存储。时间：时钟往回拨会更严，往前跳会提前放行。多实例偏差几秒，间隔就差几秒；「自然日」按注入的 `Clock` 的时区切，用 `systemUTC()` 就是 UTC 零点；对不了时就把 `Clock` 换成数据库时间。
- 按账号限登录，别人可以故意把你的账号试满让你登不上。要缓解就改成「账号加来源地址」一起限，再加一条宽得多的单账号限制。
- 长时间运行：内存版只在表满时清，不满就不清，占用不超过上限；重启后次数清零。数据库版每 10 分钟清一次；一条 `DELETE` 同样受 1 秒语句超时限制，行很多时会一直失败、只记日志，要分批删（骨架没有分批）。

### 和规格卡不一样的地方

- 规格卡 R10、硬规则 9 要求存储出错走哪条必须写明、没有缺省，访问存储有总时限。本页规则 7 缺省拒绝，数据库版只给单条语句设超时。听规格卡：漏写就启动失败，另加总时限。
- 规格卡 R8、R13、硬规则 10 要求被挡次数有指标，故障拒绝和超限拒绝分开。本页不计数，调用方拿到的两种拒绝是同一种。听规格卡。
- 规格卡 R9、硬规则 3 要求多实例用存储端时间，补额度用不会回拨的时间。本页两版都拿应用的时钟相减。听规格卡：数据库版取库时间，内存版限次数用只往前走的时间（按天的键仍取墙上日期）。
- 规格卡 R11 的身份取认证结果；登录、发短信时还没认证，用请求里的账号名和手机号，照本页。硬规则 4 的空值要拒，骨架哈希前没挡空字符串，这条听规格卡。
