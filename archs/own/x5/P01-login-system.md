# 把几页拼成一个完整的登录（自己写的例子）

[← 返回](../README.md) · [构形说明](../../../shapes/X05-steps-and-undo.md) · [规格卡](../../../shapes/examples/P01-myluncher.md) · P01 固定步骤链 · [直接看「照着写」](#照着写)

这一页不是从框架里认出来的，是自己写的：把 [Spring Security 那一批](../../spring-security/README.md) 里和登录有关的几页拼成一个，定下打架时听谁的。

## 什么时候照它写

要做一个完整的登录功能，而不是其中某一件事。
业务例子：商户后台支持口令、短信验证码、企业扫码三种登录，锁定账号哪种都进不去，输错几次自动锁，每次成败留痕，同一账号限两台设备在线。
什么时候别用：只缺某一件事（如「重置链接只能用一次」），直接打开下表里那一页。

## 固定的流程

认出凭据 → 占一次猜测机会（只有口令）→ 核对 → 查账号状态 → 换会话号 → 占在线名额 → 写身份 → 留痕。任何一步没结论都是拒绝；留痕在成败两条路的同一处。

| 哪件事 | 照哪一页 | 拼的时候以谁为准 |
|---|---|---|
| 主结构：几种方式挨个认 | [多种登录方式挨个认](../../spring-security/x1/S04-login-provider-chain.md) | 链照它；类型、锁定、留痕听本页 |
| 表单、请求头、回调翻成凭据对象 | [凭据先翻成一种](../../spring-security/x4/S07-credential-to-one-form.md) | 解析照它；类型是否封闭听本页 |
| 步骤先后、换会话号、失败清身份 | [登录固定步骤](../../spring-security/x5/P01-login-flow.md) | 先后照它；分派按凭据类型走链，不按方式名查表 |
| 成败留痕 | [安全事件留痕](../../spring-security/x12/S20-audit-security-events.md) | 事件字段和隔离照它；`Reason` 用本页扩充过的那一套 |
| 短信验证码核销 | [一次性凭据](../../spring-security/x8/NEW-one-time-token.md) | 规则听它，单实例直接用骨架自带的 `SmsMethod`。多实例换成它的数据库版：写一个 `Method` 调它的 `verifyCode`，成功后按手机号查账号；发码那边 `LoginStart` 也要改成调它的 `issueCode` |
| 限频：发短信、同一来源试很多账号 | [限频](../x13/NEW-rate-limit.md) | 听它；登录口只限来源和全局两维，账号这一维由本页锁定管（两处都限账号，认得的设备也会被锁在外面）。它示例里的 `LoginService` 不照搬 |
| 同时在线几台 | [并发会话上限](../../spring-security/x13/NEW-concurrent-session-limit.md) | 听它；`Slots` 接它的 `login` 和 `logout`，它的 `enum Login` 改名（和本页 `record Login` 撞名）。**之后每个请求照它查登记表**，只认会话里的身份，被踢的会话照样能用 |
| 输错锁定 | 本页 | — |
| 口令怎么存、换算法 | [口令编码器](../../spring-security/x1/S01-password-encoder.md) | 听它；它收 `String`，接 `PasswordVerifier` 时转一下 |
| 停用账号、改权限后踢下线 | [改权限后作废](../../spring-security/x17/S39-permission-change-evict.md) | 听它；本页只管登录这一刻 |

几页打架的地方：

| 打架的地方 | 定下来 |
|---|---|
| 凭据、账号、原因、事件各页各一套类型 | 只用本页骨架里这一套 |
| 「加一种凭据就编译不过」和「加登录方式只加一个类」 | 后者。`Credential` 不用 `sealed`；漏了认领就拒绝，启动时查清单 |
| 依赖故障算什么 | 对外和口令错一样、不放行；对内记 `SYSTEM_ERROR`，不计入输错次数 |
| 账号状态在哪查 | 链里一处，认出人以后；各方式自己不查 |
| 留痕 | 成败都发，同一处发；抛什么都不改结果 |
| 换号和写身份 | 先换会话号，再写身份 |

### 输错几次自动锁定

不能放在留痕的监听者里数：那条路的队列满了就丢事件，刷爆队列就绕过了锁定。要在登录线程上同步数，**比对之前先占一次机会**，数和占一步做完；先比对再记数，并发 100 个请求就能猜 100 次。

只按账号锁，别人故意输错就能把你锁在外面。本页的选择：

| 记在哪 | 上限（15 分钟一个窗口） | 满了挡什么 |
|---|---|---|
| 账号 + 认得的设备（这个账号在上面成功登录过） | 5 | 这台设备 |
| 账号 + 来源地址（陌生设备） | 5 | 这个来源，换短信、扫码也挡 |
| 账号（所有陌生设备合计） | 100 | 只挡陌生设备用口令 |

- 别人从别处乱试，锁的是那个来源。认得的设备不受合计上限影响。
- 合计上限防换着 IP 猜。代价：被这样打时，新设备暂时不能用口令，短信和扫码还能进。
- 窗口短，到点自己解开；锁着时再试不延长。
- 这是限制猜口令，不是账号状态。管理员锁定、停用放在 `AccountStatus`，所有方式、所有设备都挡。

### 两种扫码不是一回事

| 说法 | 实际是什么 | 走哪 |
|---|---|---|
| 企业扫码（用企业通讯软件扫，跳回我们网站） | 第三方授权码回调：`state` 绑浏览器、只认一次；授权码换到对方用户；映射成本系统账号 | 骨架里的 `CorpScanMethod`；解析回调照 S07。接很多家时参数照 [对接方参数表](../../spring-security/x3/NEW-counterparty-table.md) |
| 自家 App 扫码确认（已登录的手机扫网页上的码） | 我们自己发的一次性票据，手机确认后网页凭它登录 | 票据核销照 [一次性凭据](../../spring-security/x8/NEW-one-time-token.md)，网页等确认照 [结果晚点送来](../../spring/x11/S18-deferred-result.md)，再加一个 `Method` |

对方用户没绑定本系统账号：拒绝，不自动开户。要给绑定页的话，把对方用户号存在服务端会话里（不放网址），几分钟过期；用户用已有方式登录后，页面显示对方账号名，**本人点确认**（带 CSRF 令牌）才写绑定。登录完静默写入的话，公用电脑上前一个人扫的号会绑到后一个人名下。骨架没做这一段（`Answer` 里没带对方用户号）。

### 还没认出账号时，事件里填什么

| 方式 | `account` | 绝不能填 |
|---|---|---|
| 口令 | 对方输的账号名，去控制字符、截断 | 口令（有人会把口令填进账号框，审计库按敏感数据管） |
| 短信 | 手机号打码 `138****5678` | 验证码 |
| 企业扫码、自家扫码 | 空串 | 授权码、`state`、票据 |

认出人以后（哪怕随后被状态检查拒了）填 `userId`。`target` 填登录方式名。

## 你要填什么

骨架里的接口：`Accounts`、`PasswordVerifier`、`AccountStatus`、`Sessions`、`Slots`（接并发会话页的 `login` 和 `logout`）、`Devices`（设备 Cookie 是服务端发的长随机值，库里存哈希）、`CorpIdp`（设超时）、`Bindings`、`EntryLimit`（照限频页实现）、`PhoneBook`、`SmsSender`，加上审计写库和告警两个回调。`Origin` 三个字段都取服务端认定的值，来源地址不能直接信请求头。设备 Cookie 在打开登录页时就发，没带的传空串。不限在线台数的，删掉 `Slots`、`SESSIONS_FULL` 和用到它们的两行。

加一种登录方式：新增一个凭据 `record` 和一个 `Method` 类，在装配清单里加一项；`LoginService` 不改。新方式的秘密能被反复猜时（邮件短码、动态口令），要覆写 `guessing`，或像短信那样自己数次数。

## 写错了谁来拦

- 启动时只查：清单非空、不重名、`required` 里的凭据有人认。漏写进 `required` 的，到请求时记 `NO_METHOD` 并拒绝。
- 编译器不管：某个接口实现把故障吞掉返回「不通过」（故障会被记成输错，几次就锁号）、把超时当通过、`Devices.trusted` 恒返回真（合计上限失效）。
- 事件队列会丢。合规要求一条不丢时，照 S20 边界情况改成和业务同一事务写待发表。

## 照着写

### 规则

1. 凭据、账号、原因、事件各只有一套类型；凭据接口不封闭，加一种方式只加类型和装配项；没人认领就拒绝。检查：传一种没人认的凭据，得到「登录失败」，事件原因是 `NO_METHOD`。
2. 依赖故障对外和口令错一样、不放行；对内记故障，不计入输错次数。检查：停掉账号库连试 20 次，恢复后能正常登录。
3. 成功失败在同一处发事件，抛错不影响结果；手机号打码，验证码、票据、授权码不进事件。检查：让留痕抛 `Error`，成败不变。
4. 任何方式认出人以后，都在同一处查账号状态。检查：停用账号分别用口令、短信、扫码登录，都失败。
5. 成功后先换会话号，占到在线名额再写身份；进了主线的失败清掉当前身份、归还名额。检查：名额满时新会话号查不到身份。
6. 输错锁定同步记数，比对前一步占机会，按账号加设备或来源分开记，不走事件队列。检查：并发 100 个错口令，只比对 5 次。
7. 一次性的东西认领是一步：`state` 用 `remove`，验证码比对、数次数、作废在一次 `compute` 里，只存 HMAC。检查：同一个 `state` 用两次，只换码一次。
8. 对外只说「登录失败」；账号不存在也比一次哈希、也记数；秘密不进日志和 `toString`，用完清零。检查：账号不存在和口令错的回话一样。
9. 登录、发验证码、发起扫码三个入口先过限频再做事：登录和扫码按来源加全局，发码再加手机号；限频的存储出错按「要等」处理。检查：限频一律返回要等时，口令没被比对、短信没发出、`state` 没生成。

### 骨架

已编译，也在内存假依赖上跑过（Java 21），跑了哪些见下面「测过什么」。

<!-- skel -->
```java
import java.nio.CharBuffer;  import java.nio.charset.StandardCharsets;
import java.security.*;  import java.time.*;  import java.util.*;  import java.util.concurrent.*;
import java.util.function.Consumer;  import javax.crypto.Mac;  import javax.crypto.spec.SecretKeySpec;
// 规则 1：凭据、账号、原因、事件全系统各只有一套。Credential 不用 sealed，加一种不动别处
interface Credential { char[] secret();  default String claimed() { return ""; } }   // claimed 进事件，不能是秘密
record Password(String name, char[] secret) implements Credential {
    public String claimed() { return name; }  public String toString() { return "Password"; } }   // 规则 8
record SmsCode(String phone, char[] secret) implements Credential {
    public String claimed() {                               // 规则 3：手机号打码
        return phone == null || phone.length() < 11 ? "" : phone.substring(0, 3) + "****" + phone.substring(phone.length() - 4);
    } public String toString() { return "SmsCode"; } }
record CorpScan(String state, char[] secret) implements Credential { public String toString() { return "CorpScan"; } } // 授权码
/** 全部取自服务端：当前会话号、网关认定的来源地址、设备 Cookie（没有传空串）。 */
record Origin(String sessionId, String source, String device) {
    Origin { device = device == null ? "" : device; }        // 会话号和设备 Cookie 是秘密，不进 toString
    public String toString() { return "Origin[" + source + "]"; } }
record Account(String userId, String passwordHash) { public String toString() { return "Account[" + userId + "]"; } }
enum Kind { LOGIN_OK, LOGIN_FAILED, ACCESS_DENIED, SENSITIVE_GRANTED }
enum Reason { NONE, BAD_CREDENTIALS, LOCKED, NOT_ALLOWED, OTHER, THROTTLED, NOT_BOUND, NO_METHOD, SESSIONS_FULL, SYSTEM_ERROR }
record SecurityEvent(Kind kind, String account, String source, String target, Reason reason, Instant at) {}
record Answer(String userId, Reason why) {                  // userId 为 null 表示没通过
    static Answer ok(String userId) { return new Answer(Objects.requireNonNull(userId), Reason.NONE); }
    static Answer no(Reason why) { return new Answer(null, why); } }
interface Method {
    String name();  boolean supports(Class<? extends Credential> type);
    default String guessing(Credential c) { return null; }  // 能被反复猜的凭据，返回被猜的是谁
    Answer check(Credential c, Origin o); }                 // 依赖出错直接抛
interface Accounts { Optional<Account> byName(String name); }  interface AccountStatus { boolean usable(String userId); }
interface PasswordVerifier { boolean matches(char[] raw, String storedHash); String dummyHash(); }
interface Sessions { String rotate(String oldId); void bind(String id, String userId); void clear(String id); }
interface Slots { boolean occupy(String userId, String newId, String oldId, String device); void release(String id); }
interface Devices { boolean trusted(String userId, String device); void remember(String userId, String device); }
interface AuditSink { void publish(SecurityEvent e); }      // 必须马上返回
interface CorpIdp { Optional<String> exchange(char[] code); }  interface Bindings { Optional<String> userOf(String corpUser); }

/** 输错锁定。单实例内存版；多实例换成数据库里带条件的单条更新。 */
final class Throttle {
    static final int PER_PLACE = 5, UNKNOWN_TOTAL = 100;
    private record Slot(int used, Instant until) {}  record Hold(String pair, String all) {}
    private final Map<String, Slot> slots = new ConcurrentHashMap<>();
    private final Clock clock;  Throttle(Clock clock) { this.clock = clock; }
    // 规则 6：比对之前先占一次机会，数和占是一步。占不到返回 null
    Hold reserve(String target, String place, boolean known) {
        String pair = target + "|" + place, all = known ? null : target + "|*";
        if (!take(pair, PER_PLACE)) return null;
        if (all != null && !take(all, UNKNOWN_TOTAL)) { giveBack(pair); return null; }
        return new Hold(pair, all);
    }
    void passed(Hold h) { slots.remove(h.pair()); if (h.all() != null) giveBack(h.all()); }
    void refund(Hold h) { giveBack(h.pair()); if (h.all() != null) giveBack(h.all()); }
    void purge() { Instant now = clock.instant();  slots.values().removeIf(s -> !now.isBefore(s.until())); }   // 定时调
    boolean locked(String target, String place) { Slot s = slots.get(target + "|" + place);
        return s != null && s.used() >= PER_PLACE && clock.instant().isBefore(s.until()); }
    private boolean take(String key, int limit) {
        boolean[] got = new boolean[1];  Instant now = clock.instant();
        slots.compute(key, (k, s) -> {
            if (s == null || !now.isBefore(s.until())) s = new Slot(0, now.plusSeconds(900));
            if (s.used() >= limit) return s;                // 锁着时再试，不延长
            got[0] = true;  return new Slot(s.used() + 1, s.until());
        });
        return got[0];
    }
    private void giveBack(String key) { slots.computeIfPresent(key, (k, s) -> new Slot(Math.max(0, s.used() - 1), s.until())); }
}
record Login(String userId, String method, String sessionId) { public String toString() { return "Login[" + userId + "]"; } }
final class LoginFailed extends RuntimeException { LoginFailed() { super("登录失败"); } }  // 规则 8
final class LoginService {
    private static final System.Logger LOG = System.getLogger("login");
    private final List<Method> methods;  private final AccountStatus status;  private final Sessions sessions;
    private final Slots slots;  private final Devices devices;  private final Throttle throttle;
    private final AuditSink audit;  private final Clock clock;
    LoginService(List<Method> ordered, Set<Class<? extends Credential>> required, AccountStatus status,
                 Sessions sessions, Slots slots, Devices devices, Throttle throttle, AuditSink audit, Clock clock) {
        methods = List.copyOf(ordered);
        this.status = status; this.sessions = sessions; this.slots = slots; this.devices = devices;
        this.throttle = throttle; this.audit = audit; this.clock = clock;
        // 规则 1：清单空、重名、该支持的凭据没人认，启动失败
        if (methods.isEmpty() || methods.stream().map(Method::name).distinct().count() != methods.size()
                || !required.stream().allMatch(t -> methods.stream().anyMatch(m -> m.supports(t))))
            throw new IllegalStateException("登录方式清单不对");
    }
    Login login(Credential c, Origin o) {
        Reason reason = Reason.NO_METHOD;                   // 规则 1：没人认领就停在这里
        String via = "", userId = null, live = null;
        Throttle.Hold hold = null;  boolean judged = false;  Login done = null;
        try {
            if (c == null || c.secret() == null || o == null || o.sessionId() == null || o.source() == null || o.source().isBlank()) { reason = Reason.BAD_CREDENTIALS; throw new LoginFailed(); }
            for (Method m : methods) {
                if (!m.supports(c.getClass())) continue;
                via = m.name(); live = o.sessionId();
                reason = Reason.SYSTEM_ERROR;               // 规则 2：下面哪一步抛错，原因就是故障
                String target = m.guessing(c);
                if (target != null && hold == null) {
                    boolean known = known(target, o);
                    hold = throttle.reserve(target, place(o, known), known);     // 规则 6
                    if (hold == null) { reason = Reason.THROTTLED; throw new LoginFailed(); }
                }
                Answer a = m.check(c, o);
                if (a.userId() == null) { reason = a.why(); judged = true; continue; }
                userId = a.userId();
                // 规则 4：不管哪种方式认出的人，都在这里查账号状态和本来源的锁定
                if (!status.usable(userId)) { reason = Reason.LOCKED; throw new LoginFailed(); }
                if (target == null && throttle.locked(userId, place(o, known(userId, o)))) {
                    reason = Reason.THROTTLED; throw new LoginFailed();
                }
                if (hold != null) { throttle.passed(hold); hold = null; }
                live = sessions.rotate(o.sessionId());      // 规则 5：先换号
                if (!slots.occupy(userId, live, o.sessionId(), o.device())) { reason = Reason.SESSIONS_FULL; throw new LoginFailed(); }
                sessions.bind(live, userId);                // 规则 5：占到位子才写身份
                reason = Reason.NONE;  done = new Login(userId, via, live);
                String who = userId;
                if (!o.device().isEmpty()) quietly("记设备", () -> devices.remember(who, o.device()));
                return done;
            }
            throw new LoginFailed();
        } catch (LoginFailed e) { throw e; }
        catch (RuntimeException e) {                        // 规则 2：对外和口令错一样，对内是故障
            reason = Reason.SYSTEM_ERROR;
            LOG.log(System.Logger.Level.ERROR, via + " 故障 " + e.getClass().getName());
            throw new LoginFailed();
        } finally {
            if (done == null) {
                // 规则 2：故障不算输错，把占的机会还回去
                if (reason == Reason.SYSTEM_ERROR && hold != null && !judged) throttle.refund(hold);
                if (live != null) {                         // 规则 5：进过主线的失败，清身份、还名额
                    String id = live;
                    quietly("清会话", () -> sessions.clear(id));  quietly("还名额", () -> slots.release(id));
                }
            }
            if (c != null && c.secret() != null) Arrays.fill(c.secret(), '\0');  // 规则 8
            // 规则 3：成功失败都从这一处发；结论已定，这里抛什么都不改结论
            try {
                audit.publish(new SecurityEvent(done != null ? Kind.LOGIN_OK : Kind.LOGIN_FAILED,
                        userId != null ? userId : clean(c == null ? null : c.claimed()),
                        clean(o == null ? null : o.source()), via, done != null ? Reason.NONE : reason, clock.instant()));
            } catch (Throwable e) { LOG.log(System.Logger.Level.ERROR, "留痕失败 " + e.getClass().getName()); }
        }
    }
    // 规则 6：认得的设备单独记数。空串永远不算认得，否则所有没带 Cookie 的人挤在同一个计数上
    private boolean known(String userId, Origin o) { return !o.device().isEmpty() && devices.trusted(userId, o.device()); }
    private static String place(Origin o, boolean known) { return known ? "dev:" + o.device() : "src:" + o.source(); }
    private static String clean(String s) {                 // 用户可控：去控制字符、截断
        String t = s == null ? "" : s.replaceAll("\\p{Cntrl}", "?");
        return t.length() > 64 ? t.substring(0, 64) : t;
    }
    private static void quietly(String what, Runnable r) {
        try { r.run(); } catch (Throwable e) { LOG.log(System.Logger.Level.ERROR, what + "失败 " + e.getClass().getName()); }
    }
}

final class PasswordMethod implements Method {
    private final Accounts accounts;  private final PasswordVerifier verifier;
    PasswordMethod(Accounts accounts, PasswordVerifier verifier) { this.accounts = accounts; this.verifier = verifier; }
    public String name() { return "password"; }  public boolean supports(Class<? extends Credential> t) { return t == Password.class; }
    private static String norm(String name) { return name == null ? "" : name.strip().toLowerCase(Locale.ROOT); }
    public String guessing(Credential c) {                  // 规则 8：没有这个账号也照样记数
        String n = norm(((Password) c).name());
        return accounts.byName(n).map(Account::userId).orElse("name:" + (n.length() > 64 ? n.substring(0, 64) : n));
    }
    public Answer check(Credential c, Origin o) {
        Account a = accounts.byName(norm(((Password) c).name())).orElse(null);
        String hash = a == null ? null : a.passwordHash();      // 没设口令的账号（只扫码登录）也走假哈希
        boolean ok = verifier.matches(c.secret(), hash == null ? verifier.dummyHash() : hash); // 规则 8
        return ok && hash != null ? Answer.ok(a.userId()) : Answer.no(Reason.BAD_CREDENTIALS);
    }
}
final class SmsMethod implements Method {
    private record Code(String sessionId, String userId, byte[] mac, Instant expiresAt, int triesLeft) {}
    private final Map<String, Code> codes = new ConcurrentHashMap<>();
    private final SecretKeySpec key;  private final Clock clock;
    SmsMethod(byte[] serverKey, Clock clock) { key = new SecretKeySpec(serverKey, "HmacSHA256"); this.clock = clock; }
    void issue(String phone, String userId, String sessionId, char[] code) {   // 重发覆盖旧码；只由 LoginStart 调
        codes.put(phone, new Code(sessionId, userId, mac(code), clock.instant().plusSeconds(300), 5));
    }
    void purge() { codes.values().removeIf(v -> !clock.instant().isBefore(v.expiresAt())); }   // 定时调
    public String name() { return "sms"; }  public boolean supports(Class<? extends Credential> t) { return t == SmsCode.class; }
    public Answer check(Credential c, Origin o) {
        String phone = ((SmsCode) c).phone();
        if (phone == null) return Answer.no(Reason.BAD_CREDENTIALS);
        byte[] given = mac(c.secret());                     // 规则 7：只存 HMAC
        String[] user = new String[1];
        codes.computeIfPresent(phone, (k, v) -> {           // 规则 7：比对、数次数、作废是一步
            if (!clock.instant().isBefore(v.expiresAt())) return null;
            if (!v.sessionId().equals(o.sessionId())) return v;
            if (MessageDigest.isEqual(v.mac(), given)) { user[0] = v.userId(); return null; }
            return v.triesLeft() <= 1 ? null : new Code(v.sessionId(), v.userId(), v.mac(), v.expiresAt(), v.triesLeft() - 1);
        });
        return user[0] != null ? Answer.ok(user[0]) : Answer.no(Reason.BAD_CREDENTIALS);
    }
    private byte[] mac(char[] code) {
        var buf = StandardCharsets.UTF_8.encode(CharBuffer.wrap(code));
        try {
            Mac m = Mac.getInstance("HmacSHA256");  m.init(key);  m.update(buf.duplicate());  return m.doFinal();
        } catch (GeneralSecurityException e) { throw new IllegalStateException(e); }
        finally { Arrays.fill(buf.array(), (byte) 0); }
    }
}
/** 企业扫码：第三方授权码回调。 */
final class CorpScanMethod implements Method {
    private record Pending(String sessionId, Instant expiresAt) {}
    private final Map<String, Pending> states = new ConcurrentHashMap<>();
    private final CorpIdp idp;  private final Bindings bindings;  private final Clock clock;
    CorpScanMethod(CorpIdp idp, Bindings bindings, Clock clock) { this.idp = idp; this.bindings = bindings; this.clock = clock; }
    // 只由 LoginStart 调
    void issue(String state, String sessionId) { states.put(state, new Pending(sessionId, clock.instant().plusSeconds(300))); }
    void purge() { states.values().removeIf(p -> !clock.instant().isBefore(p.expiresAt())); }  // 定时调
    public String name() { return "corp-scan"; }  public boolean supports(Class<? extends Credential> t) { return t == CorpScan.class; }
    public Answer check(Credential c, Origin o) {
        String state = ((CorpScan) c).state();
        Pending p = state == null ? null : states.remove(state);    // 规则 7：先认领再换码
        if (p == null || !p.sessionId().equals(o.sessionId()) || !clock.instant().isBefore(p.expiresAt()))
            return Answer.no(Reason.BAD_CREDENTIALS);
        Optional<String> corpUser = idp.exchange(c.secret());     // 实现要设超时，超时抛异常
        if (corpUser.isEmpty()) return Answer.no(Reason.BAD_CREDENTIALS);
        return bindings.userOf(corpUser.get()).map(Answer::ok).orElseGet(() -> Answer.no(Reason.NOT_BOUND)); // 不自动开户
    }
}
/** 事件的队列和写库线程。会丢，只给审计和告警用。 */
record QueueingAudit(BlockingQueue<SecurityEvent> queue, Consumer<String> alarm) implements AuditSink {
    public void publish(SecurityEvent e) { if (!queue.offer(e)) warn("审计队列满，丢一条"); }
    private void warn(String text) {                        // 告警自己坏了，不能带停写库线程
        try { alarm.accept(text); } catch (Throwable e) { System.getLogger("login").log(System.Logger.Level.ERROR, text); }
    }
    void drain(Consumer<SecurityEvent> store) {             // 装配时放进一个专用线程
        while (true) try { store.accept(queue.take()); }
            catch (InterruptedException stop) { return; }
            catch (Throwable e) { warn("审计写库失败 " + e.getClass().getName()); }
    }
}
/** 照限频页实现：来源、手机号、全局几个维度用一次 acquire 占完，全局那条键传空串、排最后；发码给手机号配冷却和按天上限。
 *  0 放行，正数是多少秒后再来；存储出错也返回正数。 */
interface EntryLimit { long waitSeconds(String action, String source, String phone); }   // 没有手机号传空串
interface PhoneBook { Optional<String> userOf(String phone); }  interface SmsSender { void send(String phone, char[] code); }
/** 发验证码、发起扫码。 */
record LoginStart(SmsMethod sms, CorpScanMethod corp, EntryLimit limit, PhoneBook phones, SmsSender sender,
                  Executor background, SecureRandom random) {   // background 要有界
    String sendCode(String phone, Origin o) {
        if (bad(o) || phone == null || !phone.matches("1[0-9]{10}")) return "400 请求不对";
        long wait = limit.waitSeconds("sms", o.source(), phone);        // 规则 9：查号之前就占，注册与否一样
        if (wait > 0) return "429 请 " + wait + " 秒后再试";
        try {
            background.execute(() -> {                      // 规则 8：查号放后台，耗时和回话都一样
                try {
                    char[] code = "%06d".formatted(random.nextInt(1_000_000)).toCharArray();
                    phones.userOf(phone).ifPresent(u -> { sms.issue(phone, u, o.sessionId(), code); sender.send(phone, code); });
                } catch (Throwable e) { System.getLogger("login").log(System.Logger.Level.ERROR, "发码失败 " + e.getClass().getName()); }
            });
        } catch (RejectedExecutionException e) { System.getLogger("login").log(System.Logger.Level.ERROR, "发码队列满"); }
        return "200 如果该号码可以登录，你会收到验证码";
    }
    /** 返回 state，拼进跳转地址。 */
    Optional<String> startScan(Origin o) {
        if (bad(o) || limit.waitSeconds("scan", o.source(), "") > 0) return Optional.empty();   // 规则 9
        byte[] b = new byte[32];  random.nextBytes(b);
        String state = Base64.getUrlEncoder().withoutPadding().encodeToString(b);
        corp.issue(state, o.sessionId());
        return Optional.of(state);
    }
    private static boolean bad(Origin o) { return o == null || o.sessionId() == null || o.source() == null || o.source().isBlank(); }
}
record LoginEndpoint(LoginService service, EntryLimit limit) {   // 调用方
    String handle(Credential c, Origin o) {
        // 规则 9：只限来源和全局，不限账号（账号归输错锁定管）。来源缺了交给主线去拒
        long wait = o == null || o.source() == null ? 0 : limit.waitSeconds("login", o.source(), "");
        if (wait > 0) { if (c != null && c.secret() != null) Arrays.fill(c.secret(), '\0');  return "429 请 " + wait + " 秒后再试"; }
        try { return "200 " + service.login(c, o).sessionId(); }         // 新会话号写回 Cookie
        catch (LoginFailed e) { return "401 " + e.getMessage(); } } }
final class LoginWiring {
    // 三种方式由外面建好：和 LoginStart 用同一个 sms、corp 对象。加一种：新凭据、新类、这里加一项
    static LoginEndpoint build(PasswordMethod password, SmsMethod sms, CorpScanMethod corp, AccountStatus status,
            Sessions sessions, Slots slots, Devices devices, EntryLimit limit, Consumer<SecurityEvent> store, Consumer<String> alarm) {
        var audit = new QueueingAudit(new ArrayBlockingQueue<>(10_000), alarm);  Clock clock = Clock.systemUTC();
        Thread.ofPlatform().daemon().start(() -> audit.drain(store));
        var throttle = new Throttle(clock);                 // 三张内存表定时清过期项
        Executors.newSingleThreadScheduledExecutor(Thread.ofPlatform().daemon().factory())
                .scheduleWithFixedDelay(() -> { throttle.purge(); sms.purge(); corp.purge(); }, 1, 1, TimeUnit.MINUTES);
        return new LoginEndpoint(new LoginService(List.of(password, sms, corp),
                Set.of(Password.class, SmsCode.class, CorpScan.class),
                status, sessions, slots, devices, throttle, audit, clock), limit); } }
```

### 测过什么

把上面这段骨架原样编译，依赖全用内存假实现，时钟可拨，单进程：

| 测什么 | 结果 |
|---|---|
| 停用账号换口令、短信、企业扫码登录 | 都拒，记 `LOCKED` |
| 同一来源输错 5 次后第 6 次、换短信；别的来源；15 分钟后 | 前两个拒（第 6 次不再比对口令），后两个能进 |
| 200 个陌生来源乱试后：陌生设备口令、认得的设备、陌生设备短信 | 拒、进、进 |
| 留痕抛 `Error`，成功和失败各一次 | 结果不变 |
| 账号库挂着试 20 次；状态库挂着试 20 次 | 都拒，记 `SYSTEM_ERROR`，之后没被锁 |
| 没人认领的凭据、null 凭据、装配缺方式、名额满 | 拒绝并留痕，缺方式启动失败 |
| 企业扫码同一 `state` 两次；对方账号没绑定 | 第二次拒且不再换码；记 `NOT_BOUND` |
| 32 线程、50 轮、每轮 100 个错口令 | 每轮恰好比对 5 次 |
| 没带设备 Cookie 成功登录后，别的来源乱试；账号没设口令；记设备抛 `Error` | 合计仍是 100 次、别的来源能进；拒绝；登录照成 |
| 三个入口被限频时；注册和没注册的手机号要验证码；发送队列满 | 口令没比对、短信没发、`state` 没生成；回话一样，只发给注册的；照常回话 |
| 写库第一次抛错，告警回调也抛 | 写库线程没停，下一条照写 |

`EntryLimit` 另写适配接限频页的内存版和数据库版（H2）跑过：冷却、来源上限、注册与否回话一样、存储坏了按要等；适配代码不在页里。

没测过：真数据库、多实例、真实的企业身份提供方和短信通道、长时间运行的内存。`Sessions`、`Slots` 只是假的，和并发会话页的实现没有接起来跑过。

### 边界情况

- 空输入或 null：凭据、秘密、`Origin`、会话号、来源缺一样就拒绝，照样留痕。`device` 为 null 当空串，空串不算认得的设备。
- 并发：占机会靠 `compute`，`state` 靠 `remove`，验证码靠 `computeIfPresent`。同一来源同时来超过 5 个正确口令，多出的会被挡一次。锁着时输对口令也拒，不比对。
- 多实例：`Throttle`、验证码、`state` 三张内存表都要换成数据库的带条件更新；`Throttle` 的键里有设备 Cookie 原值，落库先哈希。重启后内存里的计数清零。
- 失败或超时后结果不明：一律拒绝。`state`、验证码已经用掉的，让用户重来。
- 上限和长时间运行：过期记录使用时判，三张表每分钟清一次过期项。条数没有硬上限，靠规则 9 的全局限频压住增长速度，全局那一维的参数要按内存算。被入口限频挡掉的请求不留痕（否则刷接口就能刷满审计表），要看就给限频加计数告警。
- 短信发送：每次重发都给 5 次新的猜测机会，所以「一天最多发几次」就是防猜的上限，限频参数要这么算。没注册的手机号不发，回话一样。手机号要有冷却（如每分钟 1 条）：后台多线程时哪个码有效看哪个任务后跑，不看点击先后。知道号码的人能用自己的会话要码：本人手里的码作废（新码绑在对方会话上，本人收到也用不了），当天次数也能耗光；对策见限频页「别人能不能替本人把次数用光」。
- 别人发来一个回调链接（`state` 对不上）：按失败处理，当前登录会被清掉。不想这样，就在接口层先确认这个会话发起过扫码，没有就直接拒、不进 `login`。
- 状态检查和写身份之间账号刚好被停用：骨架挡不住，停用操作要同时踢会话。
- 接「改权限后作废」时：登录版本要在核对口令**之前**读出来，随 `Answer` 带到 `bind` 写进会话。骨架没带。
- 没有处理：哈希算法升级（照口令编码器页在比对通过后重算）、重置密码后清掉这个账号的计数（现在要等 15 分钟）、口令过期（要加就照登录固定步骤页的规则 3，比对通过后才告诉本人）、多因素、登出（照留痕页的第二块骨架，记得调 `Slots.release`）。

### 和规格卡不一样的地方

- 规格卡的步骤是清单里按优先级挂的类。这里听本页：安全主线写死在一个方法里，只有「怎么认人」可插。
- 规格卡遇错记进上下文后中止。这里照本页补：清身份、归还名额、把占的猜测机会按原因决定还不还。
- 输错锁定规格卡没有讲。对照构形页听本页：它和核销一样要一步完成。
