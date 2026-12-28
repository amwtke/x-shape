# 发出去的链接和验证码只认一次（OneTimeTokenService）

[← 返回](README.md) · [规格卡](../../../shapes/S42-one-time-credential.md) · 实例 [`Z01-16`](cases/Z01-16.md)，贴合；对照 [`Z20-09`](cases/Z20-09.md)、[`Z23-03`](cases/Z23-03.md)、[`Z24-01`](cases/Z24-01.md)、[`Z17-05`](cases/Z17-05.md)，部分（先查后删） · [直接看「照着写」](#照着写)

## 什么时候照它写

服务端发出一个值，对方拿回来时只认一次：重置密码链接、短信验证码、扫码登录票据、邮箱确认。
业务例子：用户点「忘记密码」收到链接，链接用过一次就失效；短信验证码输错几次就作废。
别用：拿值去换发凭证、办失败要能再来、重复提交说明可能被盗，照 [认领与追回](S42-claim-and-replay-revoke.md)；兑换码、优惠券要调别的系统，照 [先占住、办事、再记完成或放开](../../spring/x8/P02-cas-advance.md)；每次使用都换新值（记住我、刷新令牌），照 [轮换与盗用检测](S42-rotate-and-detect-theft.md)；编号是对方生成的（回调、签名请求），照 [见过就拒](S42-seen-once-registry.md)。

## 框架固定的流程

发出时生成随机值和过期时刻，存下来（`JdbcOneTimeTokenService.java:134-138`）。取走（内存版）：一次 `remove` 就完成，并发时只有一个线程拿到对象；拿到以后才判过期。

<!-- src: core/src/main/java/org/springframework/security/authentication/ott/InMemoryOneTimeTokenService.java:54-61 -->
```java
@Override
public @Nullable OneTimeToken consume(OneTimeTokenAuthenticationToken authenticationToken) {
	OneTimeToken ott = this.oneTimeTokenByToken.remove(authenticationToken.getTokenValue());
	if (ott == null || isExpired(ott)) {
		return null;
	}
	return ott;
}
```

取走（数据库版）：先查，再删，**删到 0 行按没有处理**。胜负靠删除行数分，少了这个判断就不是一次性的。

<!-- src: core/src/main/java/org/springframework/security/authentication/ott/JdbcOneTimeTokenService.java:151-162 -->
```java
List<OneTimeToken> tokens = selectOneTimeToken(authenticationToken);
if (CollectionUtils.isEmpty(tokens)) {
	return null;
}
OneTimeToken token = tokens.get(0);
if (deleteOneTimeToken(token) == 0) {
	return null;
}
if (isExpired(token)) {
	return null;
}
return token;
```

第二次来、过期、从没发过，`consume` 都返回 null，调用方一律拒绝（`OneTimeTokenAuthenticationProvider.java:66-69`）。框架判过期用 `isAfter`，现在恰好等于过期时刻还算有效；骨架按规则 4 算过期。

## 实现者写什么

实现 `OneTimeTokenService` 的 `generate` 和 `consume`。自带内存版和 JDBC 版；有效期默认 5 分钟。内存版只在本进程有效。

## 写错了谁来拦

接口只约定「返回 null 表示无效」。「只能用一次」靠实现自己保证，没有任何检查。

框架里另外几处「发出去、回来认一次」的地方是**两步**完成的，不是原子的，**自己写时不要照抄**。例如授权回调的 state：

<!-- src: oauth2/oauth2-client/src/main/java/org/springframework/security/oauth2/client/web/HttpSessionOAuth2AuthorizationRequestRepository.java:77-81 -->
```java
OAuth2AuthorizationRequest authorizationRequest = loadAuthorizationRequest(request);
if (authorizationRequest != null) {
	request.getSession().removeAttribute(this.sessionAttributeName);
}
return authorizationRequest;
```

WebAuthn 的挑战（`WebAuthnAuthenticationFilter.java:112-117`，先读、判空、再存 null）、SAML 暂存请求的缓存版（[`Z23-03`](cases/Z23-03.md)）和授权服务器的续接钥匙（[`Z17-05`](cases/Z17-05.md)）同样是先查后删。框架也没有给验证码限错误次数，这一条要业务自己加。

## 照着写

### 规则

1. 链接值用 `SecureRandom` 生成，不少于 16 字节（骨架用 32）。6 位短码猜得中，只能靠规则 7、9 和短有效期。检查：没有用时间戳、自增号、`Random` 拼值。
2. 库里只存带服务端密钥的 HMAC，链接值和短码一样（短码用裸哈希能把 100 万种全算一遍）。原值不进日志和异常消息，比较用 `MessageDigest.isEqual` 或在库里按 HMAC 匹配。检查：表里和日志里搜不到原值。
3. 取走一步完成：一次原子读改写，或带「未用」条件的更新看影响行数等于 1。检查：两个线程同时提交，只有一个成功。
4. 过期在使用时用注入的 `Clock` 判，现在等于过期时刻也算过期。检查：关掉清理任务，过期的值照样被拒。
5. 发出时绑定用途和主体，账号从记录里取，不信请求参数。值回到发起它的浏览器或 App 的（验证码、扫码轮询、回调 state），再绑会话；要在另一台设备打开的（邮件里的重置、确认链接）不能绑会话。检查：重置链接拿去确认邮箱被拒；别的会话提交验证码被拒。
6. 核销用返回值说「不对」（`false`、空），不抛异常；存储故障才抛。不存在、过期、用过、输错、超次，账号在不在，对外都是一句话。检查：几种情况的响应相同。
7. 短码限错误次数：先原子地占掉一次机会，再比对；占满就作废。计数单独提交，不跟着失败回滚。检查：并发发 100 个错码，比对不超过上限次。
8. 同一主体同一用途重新发出时，旧的作废。检查：连点两次「发送」，第一条打不开。
9. 发送要限频，记录和凭据分开存：发出、核销、作废、重发都不清它；按归一化后的邮箱或手机号计，注册没注册一样计，再按来源计一道（写法见 [限频页](../../own/x13/S47-rate-limit.md)）。检查：错满后立刻重发仍被冷却挡住。

重置密码另有三件事：新密码加盐哈希后才存（照 [口令编码器](../x1/S01-password-encoder.md)）；改完踢掉已登录的会话（照 [改权限马上生效](../x17/S39-permission-change-evict.md)，改口令要让登录版本加一）；管理员停用、封禁的账号不发链接，核销后改密码时带「未停用」条件再查一次。只是输错太多被临时锁定的账号照发，重置成功清掉失败计数。

### 骨架

单实例的短码（验证码），重启丢了让用户重发就行，用这一块（调用方是短信登录）。链接值用第二块。此时还没有登录用户：键用手机号，会话用登录前就发好的匿名会话号；没注册的号照样发码记录、照样限频，只是不发短信。

示意，已编译；「跑过什么」里的场景跑过（Java 21）。

<!-- skel -->
```java
import java.nio.charset.StandardCharsets;
import java.security.*;
import java.time.*;
import java.util.*;
import java.util.concurrent.*;
import java.util.function.Supplier;
import javax.crypto.Mac;
import javax.crypto.spec.SecretKeySpec;

enum Purpose { LOGIN_CODE, CONFIRM_PHONE }
final class TicketStore {
    private record Code(String sessionId, byte[] hash, Instant expiresAt, int tries) { }
    static final int MAX_TRIES = 5;
    private final Map<String, Code> codes = new ConcurrentHashMap<>();
    private final SecureRandom random = new SecureRandom();
    private final SecretKeySpec key;
    private final Clock clock;
    // 装配：密钥来自配置，太短就启动失败
    TicketStore(byte[] secret, Clock clock) {
        if (secret.length < 32) throw new IllegalStateException("HMAC 密钥至少 32 字节");
        this.key = new SecretKeySpec(secret, "HmacSHA256");
        this.clock = Objects.requireNonNull(clock);
    }
    String issueCode(String sessionId, String subject, Purpose purpose) {
        String code = String.format("%06d", random.nextInt(1_000_000));
        // 规则 5、8：键是用途和主体，换会话重发也覆盖旧码
        codes.put(purpose + "|" + subject, new Code(Objects.requireNonNull(sessionId), hash(code),
                clock.instant().plus(Duration.ofMinutes(5)), 0));
        return code;
    }
    boolean verifyCode(String sessionId, String subject, Purpose purpose, String input) {
        if (subject == null) return false;
        byte[] given = hash(input == null ? "" : input);
        boolean[] ok = { false };
        // 规则 3、7：数次数、比对、作废在一次 compute 里
        codes.computeIfPresent(purpose + "|" + subject, (k, c) -> {
            if (!clock.instant().isBefore(c.expiresAt())) return null;  // 规则 4
            if (!c.sessionId().equals(sessionId)) return c;  // 规则 5：别的会话不认，也不耗次数
            ok[0] = MessageDigest.isEqual(c.hash(), given);
            int used = c.tries() + 1;
            return ok[0] || used >= MAX_TRIES ? null : new Code(c.sessionId(), c.hash(), c.expiresAt(), used);
        });
        return ok[0];  // 规则 6
    }
    void sweep() {
        codes.values().removeIf(c -> !clock.instant().isBefore(c.expiresAt()));
    }
    private byte[] hash(String value) {
        try {
            Mac mac = Mac.getInstance("HmacSHA256");
            mac.init(key);
            return mac.doFinal(value.getBytes(StandardCharsets.UTF_8));
        } catch (GeneralSecurityException e) {
            throw new IllegalStateException(e);
        }
    }
}
// 规则 9：发送次数单独记，TicketStore 碰不到它。固定窗口，单进程
final class SendQuota {
    private record Slot(Instant windowStart, Instant last, int sends) { }
    private final Map<String, Slot> slots = new ConcurrentHashMap<>();
    private final Duration cooldown;
    private final int perDay;
    private final Clock clock;
    SendQuota(Duration cooldown, int perDay, Clock clock) {
        this.cooldown = cooldown; this.perDay = perDay; this.clock = clock;
    }
    boolean tryAcquire(String key) {
        boolean[] ok = { false };
        slots.compute(key, (k, s) -> {
            Instant now = clock.instant();
            if (s != null && now.isBefore(s.last().plus(cooldown))) return s;
            boolean fresh = s == null || !now.isBefore(s.windowStart().plus(Duration.ofDays(1)));
            if (!fresh && s.sends() >= perDay) return s;
            ok[0] = true;
            return new Slot(fresh ? now : s.windowStart(), now, fresh ? 1 : s.sends() + 1);
        });
        return ok[0];
    }
    void sweep() {  // 只删窗口和冷却都过了的
        Instant now = clock.instant();
        slots.values().removeIf(s -> !now.isBefore(s.windowStart().plus(Duration.ofDays(1)))
                && !now.isBefore(s.last().plus(cooldown)));
    }
}
interface SmsCodes { boolean consume(String accountId, char[] code); }  // 登录固定步骤那页的接口
interface Phones {
    boolean registered(String phone);
    Optional<String> phoneOf(String accountId);
}
interface SmsSender { void send(String phone, String code); }
final class SmsLogin {  // 调用方
    static final String SENT = "如果该号码可以登录，你会收到验证码";
    private final TicketStore tickets;
    private final SendQuota byPhone, bySource;
    private final Phones phones; private final SmsSender sender;
    private final Executor background;  // 要有界
    SmsLogin(byte[] secret, Clock clock, Phones phones, SmsSender sender, Executor background,
             ScheduledExecutorService timer) {
        this.tickets = new TicketStore(secret, clock);
        this.byPhone = new SendQuota(Duration.ofSeconds(60), 10, clock);
        this.bySource = new SendQuota(Duration.ZERO, 50, clock);
        this.phones = phones; this.sender = sender; this.background = background;
        timer.scheduleWithFixedDelay(() -> { tickets.sweep(); byPhone.sweep(); bySource.sweep(); },
                1, 1, TimeUnit.MINUTES);
    }
    /** sessionId 是匿名会话号，source 是来源地址，都由服务端给 */
    String send(String sessionId, String phone, String source) {
        if (sessionId == null || source == null || phone == null || !phone.matches("1[0-9]{10}")) return SENT;
        // 规则 9：先按来源，再按号码；来源被挡时不消耗本人的次数
        if (!bySource.tryAcquire(source) || !byPhone.tryAcquire("login|" + phone)) return SENT;
        String code = tickets.issueCode(sessionId, phone, Purpose.LOGIN_CODE);
        try {
            background.execute(() -> {
                try {
                    if (phones.registered(phone)) sender.send(phone, code);  // 规则 6：注册与否回话一样
                } catch (RuntimeException e) {
                    System.getLogger("sms").log(System.Logger.Level.ERROR, "发送失败 " + e.getClass().getName());
                }
            });
        } catch (RejectedExecutionException e) {
            System.getLogger("sms").log(System.Logger.Level.ERROR, "发送队列已满");
        }
        return SENT;
    }
    SmsCodes forLoginFlow(Supplier<String> currentSession) {
        return (accountId, code) -> tickets.verifyCode(currentSession.get(),
                phones.phoneOf(accountId).orElse(null), Purpose.LOGIN_CODE, code == null ? null : new String(code));
    }
}
```

**接到 [登录固定步骤](../x5/P01-login-flow.md)**：那页的 `SmsCodes.consume(accountId, code)` 由上面的 `forLoginFlow` 实现，接口不用改。`Credential.name` 和 `Accounts.find` 用手机号；会话号由 web 层按请求提供。输错返回 `false`，那页按「凭据错」记审计；存储故障照常往外抛。查无此人时它传 `"-"`，`phoneOf` 必须返回空。

多实例、要落库，用这一块（调用方是重置密码）。表：`ticket(id, subject, purpose, session_id, secret_hash, expires_at, used_at, tries)`，`id` 主键，另建 `unique(secret_hash)`、`unique(subject, purpose) where used_at is null`（部分索引是 PostgreSQL 写法，别的库要换办法）。按「读已提交」设计；时间列带时区；`DataSource` 给的要是独立连接，不能挂在业务事务上，否则输错计数跟着回滚。

<!-- skel -->
```java
import java.nio.charset.StandardCharsets;
import java.security.*;
import java.sql.*;
import java.sql.Timestamp;
import java.time.*;
import java.util.*;
import java.util.concurrent.*;
import javax.crypto.Mac;
import javax.crypto.spec.SecretKeySpec;
import javax.sql.DataSource;

class StoreException extends RuntimeException {
    StoreException(SQLException e) { super("凭据存储失败 " + e.getSQLState(), e); }
}
final class JdbcTickets {
    static final int MAX_TRIES = 5;
    private final DataSource db;
    private final SecretKeySpec key;
    private final Clock clock;
    private final SecureRandom random = new SecureRandom();
    JdbcTickets(DataSource db, byte[] secret, Clock clock) {
        if (secret.length < 32) throw new IllegalStateException("HMAC 密钥至少 32 字节");
        this.db = Objects.requireNonNull(db);
        this.key = new SecretKeySpec(secret, "HmacSHA256");
        this.clock = Objects.requireNonNull(clock);
    }
    String issueLink(String subject, String purpose, String sessionId) {
        byte[] raw = new byte[32];
        random.nextBytes(raw);  // 规则 1
        String token = Base64.getUrlEncoder().withoutPadding().encodeToString(raw);
        insert(UUID.randomUUID().toString(), subject, purpose, sessionId,
                hash("link:" + token), Duration.ofMinutes(15));  // 规则 2
        return token;
    }
    String issueCode(String sessionId, String subject, String purpose) {
        String code = String.format("%06d", random.nextInt(1_000_000));
        String id = UUID.randomUUID().toString();
        // 两种哈希前缀不同：短码走不了链接那条路（那边不限次数）
        insert(id, subject, purpose, Objects.requireNonNull(sessionId),
                hash("code:" + id + ":" + code), Duration.ofMinutes(5));
        return code;
    }
    private void insert(String id, String subject, String purpose, String sessionId, String h, Duration ttl) {
        try (Connection c = db.getConnection()) {
            c.setAutoCommit(false);
            try {
                // 规则 8：作废旧的和插入新的在一个事务里；并发重发由唯一索引挡住一个
                update(c, "update ticket set used_at=? where subject=? and purpose=? and used_at is null",
                        now(), subject, purpose);
                update(c, "insert into ticket(id,subject,purpose,session_id,secret_hash,expires_at,tries) "
                        + "values(?,?,?,?,?,?,0)",
                        id, subject, purpose, sessionId, h, Timestamp.from(clock.instant().plus(ttl)));
                c.commit();
            } catch (SQLException | RuntimeException e) {
                c.rollback();
                throw e;
            }
        } catch (SQLException e) {
            throw new StoreException(e);
        }
    }
    Optional<String> consumeLink(String purpose, String token, String sessionId) {
        if (token == null || token.length() > 100) return Optional.empty();  // 规则 6
        String h = hash("link:" + token);
        try (Connection c = db.getConnection()) {
            c.setAutoCommit(true);
            // 规则 3、4、5：一条语句带未用、未过期、用途、会话条件
            if (update(c, "update ticket set used_at=? where secret_hash=? and purpose=? and used_at is null "
                    + "and expires_at>? and (session_id is null or session_id=?)",
                    now(), h, purpose, now(), sessionId) != 1) return Optional.empty();
            return first(c, "select subject from ticket where secret_hash=?", h);  // 规则 5：账号从记录里取
        } catch (SQLException e) {
            throw new StoreException(e);
        }
    }
    boolean verifyCode(String sessionId, String subject, String purpose, String code) {
        try (Connection c = db.getConnection()) {
            c.setAutoCommit(true);  // 规则 7：计数立即提交
            Optional<String> id = first(c, "select id from ticket where subject=? and purpose=? "
                    + "and session_id=? and used_at is null", subject, purpose, sessionId);
            // 规则 7：先占一次机会，占不到直接拒绝
            if (id.isEmpty() || update(c, "update ticket set tries=tries+1 where id=? and used_at is null "
                    + "and expires_at>? and tries<?", id.get(), now(), MAX_TRIES) != 1) return false;
            // 规则 3：比对和作废是同一条语句
            return update(c, "update ticket set used_at=? where id=? and used_at is null and expires_at>? "
                    + "and secret_hash=?", now(), id.get(), now(),
                    hash("code:" + id.get() + ":" + (code == null ? "" : code))) == 1;
        } catch (SQLException e) {
            throw new StoreException(e);
        }
    }
    private Timestamp now() { return Timestamp.from(clock.instant()); }
    private static PreparedStatement bind(Connection c, String sql, Object... args) throws SQLException {
        PreparedStatement s = c.prepareStatement(sql);
        for (int i = 0; i < args.length; i++) s.setObject(i + 1, args[i]);
        return s;
    }
    private static int update(Connection c, String sql, Object... args) throws SQLException {
        try (PreparedStatement s = bind(c, sql, args)) { return s.executeUpdate(); }
    }
    private static Optional<String> first(Connection c, String sql, Object... args) throws SQLException {
        try (PreparedStatement s = bind(c, sql, args); ResultSet r = s.executeQuery()) {
            return r.next() ? Optional.of(r.getString(1)) : Optional.empty();
        }
    }
    private String hash(String value) {
        try {
            Mac mac = Mac.getInstance("HmacSHA256");
            mac.init(key);
            return HexFormat.of().formatHex(mac.doFinal(value.getBytes(StandardCharsets.UTF_8)));
        } catch (GeneralSecurityException e) {
            throw new IllegalStateException(e);
        }
    }
}
record Account(String userId, String email, boolean disabled) { }
interface Users {
    Optional<Account> byEmail(String normalizedEmail);
    /** 一个事务：换哈希、登录版本加一、清失败计数，where id=? and disabled=false；改到 1 行返回 true */
    boolean changePassword(String userId, String passwordHash);
}
interface PasswordEncoding { String encode(String raw); }   // 传口令编码器那页的 hasher::encode
interface Sessions { void removeUser(String userId); }
/** 照限频页实现：来源、邮箱两个维度一次占，一个满了另一个退回；键先做带密钥的哈希；记录不在 ticket 表里 */
interface SendLimit { boolean tryAcquire(String source, String address); }
interface Mailer { void sendResetLink(String email, String token); } // 链接域名取配置，不取请求头
final class PasswordReset {  // 调用方：reset 只挂在 POST 上
    static final String SENT = "如果该邮箱已注册，你会收到一封邮件";
    private final JdbcTickets tickets;
    private final Users users; private final PasswordEncoding hasher;
    private final Sessions sessions; private final SendLimit limit; private final Mailer mailer;
    private final Executor background;  // 要有界
    PasswordReset(JdbcTickets tickets, Users users, PasswordEncoding hasher, Sessions sessions,
                  SendLimit limit, Mailer mailer, Executor background) {
        this.tickets = tickets; this.users = users; this.hasher = hasher; this.sessions = sessions;
        this.limit = limit; this.mailer = mailer; this.background = background;
    }
    String request(String email, String source) {
        if (email == null || email.length() > 254) return SENT;
        String address = email.strip().toLowerCase(Locale.ROOT);  // 和注册时用同一个归一化函数
        try {
            // 规则 9：查账号之前就计数，注册与否一样
            if (limit.tryAcquire(source, address))
                background.execute(() -> send(address));  // 规则 6：查账号放后台，耗时一样
        } catch (RuntimeException e) {
            System.getLogger("reset").log(System.Logger.Level.ERROR, "未受理 " + e.getClass().getName());
        }
        return SENT;
    }
    private void send(String address) {
        try {
            users.byEmail(address).filter(a -> !a.disabled()).ifPresent(a ->
                    mailer.sendResetLink(a.email(), tickets.issueLink(a.userId(), "RESET_PASSWORD", null)));
        } catch (RuntimeException e) {  // 只记类型，消息里可能带邮箱或链接
            System.getLogger("reset").log(System.Logger.Level.ERROR, "发信失败 " + e.getClass().getName());
        }
    }
    /** false：链接不能用（原因不说） */
    boolean reset(String token, String newPassword) {
        // 先验密码再核销，输错格式不浪费链接
        if (newPassword == null || newPassword.length() < 8 || newPassword.length() > 128)
            throw new IllegalArgumentException("密码长度要在 8 到 128 位之间");
        Optional<String> userId = tickets.consumeLink("RESET_PASSWORD", token, null);
        if (userId.isEmpty()) return false;
        String passwordHash = hasher.encode(newPassword);
        try {
            return users.changePassword(userId.get(), passwordHash);
        } finally {
            sessions.removeUser(userId.get());  // 写库结果不明也踢
        }
    }
}
```

### 边界情况

- 空输入或 null：链接值为 null 或超过 100 字符直接拒绝；短码为 null 按错码处理，照样占一次机会；邮箱超过 254 字符不处理，回话不变。
- 重复、并发：同一个值同时提交只有一个成功。两个请求同时重发，数据库版靠部分唯一索引让一个插入失败（抛 `StoreException`）；没建索引会留下两条有效记录。
- 核销后业务失败（改密码报错）：值已经用掉，让用户重新申请。换发凭证要能重试照 [认领与追回](S42-claim-and-replay-revoke.md)，兑换码、发券照 [占住再办](../../spring/x8/P02-cas-advance.md)。
- 猜中概率：每次重发给 5 次新机会，靠规则 9 封顶（内存版每号每天 10 次发送，即最多 50 次猜测；数据库版的 `issueCode` 没有调用方，用时照第一块挂限频）。
- 被人恶意重发（邮箱重置同理）：知道号码的人能让本人的码或链接作废、耗光当天次数（别的会话输错不耗本人的尝试次数）。来源限频挡不住定向的（一个来源的额度就够），要加图形验证码、留别的找回途径，骨架没有做。
- 发信与改密：信发到账号里存的邮箱，不发到用户输入的串（库的比较规则可能把形近地址当成同一个）；别处改密、换邮箱、停用时把未用的链接作废（骨架没做）。
- 短码换成共享存储（Redis 等）：要保住三个一步做完的操作——覆盖旧码、占一次尝试机会、对上才作废。
- 长时间运行：内存版定时调 `sweep`（骨架已挂）；数据库版定时删 `expires_at` 早于现在的行，骨架没有处理。换 HMAC 密钥会让没用的链接全部失效。
- 邮件里的链接可能被安全网关预先访问：消费放在用户点按钮后的 POST 上，不要放在 GET 上。

### 跑过什么

临时目录里（代码不进仓库）32 线程多轮：同一链接、同一验证码只成一个；并发输错计数不少算；错满后正确的也不能用；重发后旧链接、旧码不能用。内存版另测了错满、核销、重发都不清发送次数（500 轮只发出 10 条），并和登录固定步骤那页的骨架拼在一起跑通输错、输对、查无此号。数据库版在 H2 内存库上跑（部分唯一索引用生成列顶替），重置调用方单线程查过停用账号和踢会话。没跑过：PostgreSQL 或 MySQL、多实例、`SendLimit` 的真实现（数据库版的发送次数没测）、`sweep` 与发送并发、有界线程池满的分支、`Users` 等接口的真实现。

### 和规格卡不一样的地方

- 框架数据库版是「查、删、看行数」三步。认领怎么写听规格卡硬规则 1、4：一条带条件的更新，条件里带上「未用」和「未过期」（本页规则 3、4）。
- 规格卡硬规则 8 要求第二次来记一笔，本页骨架只返回「不对」。听规格卡：加计数或审计，对外回话不变。
- 规格卡硬规则 6 要求用过的记录留够有效期，本页内存版核销成功就删。照本页：记的是发出去的值，查不到就不认。
- 规格卡现在要求短码写明位数、错次上限、每天发送上限和可接受的猜中概率，装配时按第 2 节的式子查（R12、第 5 节）。骨架有前三个数（6 位、5 次、每天 10 次，即每天约 0.005%），没写可接受概率，也没有这道检查。听规格卡：加上。
