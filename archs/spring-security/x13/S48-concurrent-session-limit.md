# 同一账号最多几个同时在线（ConcurrentSessionControlAuthenticationStrategy）

[← 返回](README.md) · [规格卡](../../../shapes/S48-concurrency-permits.md) · 实例 [`Z13-09`](cases/Z13-09.md)，部分；同类 [`Z15-26`](cases/Z15-26.md)，部分 · [直接看「照着写」](#照着写)

属于 S48 并发名额，名额按账号分组。框架和规格卡差在：数个数和登记是两步，不是一步。

## 什么时候照它写

限的是“同时还活着几个”，走一个腾一个：会员账号同时只能两台设备在线，超了拒绝新登录，或把最久没动的踢下线。框架数的是会话，不认设备；按设备算要自己存设备标识（规则 2）。

什么时候别用：限的是每分钟请求次数、当天累计金额这类不随会话结束归还的量；总数和每个来源各有上限的记录表，看 [一次性记录表的两级上限](S26-replay-record-quota.md)。

## 框架固定的流程

登录认证通过后，先数这个账号没过期的会话。没到上限放行；正好到上限且当前会话本来就在其中，也放行（同一会话再登录不多占）。

<!-- src: web/src/main/java/org/springframework/security/web/authentication/session/ConcurrentSessionControlAuthenticationStrategy.java:105-125 -->
```java
List<SessionInformation> sessions = this.sessionRegistry.getAllSessions(principal, false);
int sessionCount = sessions.size();
if (sessionCount < allowedSessions) {
	// They haven't got too many login sessions running at present
	return;
}
if (sessionCount == allowedSessions) {
	HttpSession session = request.getSession(false);
	if (session != null) {
		// Only permit it though if this request is associated with one of the
		// already registered sessions
		for (SessionInformation si : sessions) {
			if (si.getSessionId().equals(session.getId())) {
				return;
			}
		}
	}
	// If the session is null, a new one will be created by the parent class,
	// exceeding the allowed number
}
allowableSessionsExceeded(sessions, allowedSessions, this.sessionRegistry);
```

超了之后二选一：拒绝新登录，或按最后访问时间给最旧的几个打过期标记。

<!-- src: web/src/main/java/org/springframework/security/web/authentication/session/ConcurrentSessionControlAuthenticationStrategy.java:150-161 -->
```java
if (this.exceptionIfMaximumExceeded || (sessions == null)) {
	throw new SessionAuthenticationException(
			this.messages.getMessage("ConcurrentSessionControlAuthenticationStrategy.exceededAllowed",
					new Object[] { allowableSessions }, "Maximum sessions of {0} for this principal exceeded"));
}
// Determine least recently used sessions, and mark them for invalidation
sessions.sort(Comparator.comparing(SessionInformation::getLastRequest));
int maximumSessionsExceededBy = sessions.size() - allowableSessions + 1;
List<SessionInformation> sessionsToBeExpired = sessions.subList(0, maximumSessionsExceededBy);
for (SessionInformation session : sessionsToBeExpired) {
	session.expireNow();
}
```

打标记不等于下线。被踢的会话要等它下一次请求进到过滤器，才执行登出：

<!-- src: web/src/main/java/org/springframework/security/web/session/ConcurrentSessionFilter.java:136-153 -->
```java
HttpSession session = request.getSession(false);
if (session != null) {
	SessionInformation info = this.sessionRegistry.getSessionInformation(session.getId());
	if (info != null) {
		if (info.isExpired()) {
			// Expired - abort processing
			this.logger.debug(LogMessage
				.of(() -> "Requested session ID " + request.getRequestedSessionId() + " has expired."));
			doLogout(request, response);
			this.sessionInformationExpiredStrategy
				.onExpiredSessionDetected(new SessionInformationExpiredEvent(info, request, response, chain));
			return;
		}
		// Non-expired - update last request date/time
		this.sessionRegistry.refreshLastRequest(info.getSessionId());
	}
}
chain.doFilter(request, response);
```

登记在链条后面的另一个策略（`RegisterSessionAuthenticationStrategy`，调 `registerNewSession`）里做，这时名额才算占上。

响应式版是同样的两步；它的“踢最久没用的”（`InvalidateLeastUsedServerMaximumSessionsExceededHandler`）会把会话从会话存储里删掉。

## 实现者写什么

给上限（`SessionLimit`，可按账号不同）、登记表（`SessionRegistry`）、超限时拒绝还是踢人。归还靠会话销毁和换号事件：

<!-- src: core/src/main/java/org/springframework/security/core/session/SessionRegistryImpl.java:103-115 -->
```java
public void onApplicationEvent(AbstractSessionEvent event) {
	if (event instanceof SessionDestroyedEvent sessionDestroyedEvent) {
		String sessionId = sessionDestroyedEvent.getId();
		removeSessionInformation(sessionId);
	}
	else if (event instanceof SessionIdChangedEvent sessionIdChangedEvent) {
		String oldSessionId = sessionIdChangedEvent.getOldSessionId();
		if (this.sessionIds.containsKey(oldSessionId)) {
			Object principal = this.sessionIds.get(oldSessionId).getPrincipal();
			removeSessionInformation(oldSessionId);
			registerNewSession(sessionIdChangedEvent.getNewSessionId(), principal);
		}
	}
```

## 写错了谁来拦

要当心的几处：

- **数名额和占名额在框架里是两步。** 自己写时合成一步（「照着写」规则 1），不要照抄。
- 超限时只打标记。被踢方不再发请求，它就一直挂在登记表里；长连接也不会自动断。
- 过滤器对登记表里查不到的会话照常放行。
- Servlet 环境下，会话销毁事件要靠 `HttpSessionEventPublisher` 从容器转过来。没注册它，过期和登出的会话一直占着名额，拒绝模式下用户会登不进来。
- 内存登记表只管本机。多台实例时上限按实例分别计（推断）。

## 照着写

### 规则

1. 数名额和占名额是一步：同一账号串行化，或靠唯一键加带条件的单条写入。检查：同一账号并发登录很多次，在线数不超过上限。
2. 需求说的是“设备”时，位子上存设备标识，同一设备直接接手自己的位子，（账号, 设备）加唯一键。标识是服务端发的长期随机值或 App 安装标识；拿不到就存空，这次登录单独算一台。检查：同一设备并发登录很多次，只占一个，不挤掉别的设备。
3. 每个请求以登记表为准并从表里取账号，查不到、过期、被踢一律拒绝；踢人就是删掉或改写那一行，长连接另外回调通知。检查：踢掉后旧会话的下一个请求被拒，回调收到它的哈希。
4. 只有用户亲手发起的请求续期（点击、提交、打开页面）；轮询、心跳、自动刷新、自动换令牌、长连接复查走只读查询。检查：只跑轮询，到时限照样下线。
5. 登出、闲置过期、换会话号三条路都归还名额。过期在使用时判，不靠清扫任务；同一会话再登录不多占。检查：拨快时钟后，不跑清扫也能再登录。
6. 上限从严：查不到按 1；小于 1 拒绝登录；不限人数要显式写出来。检查：上限配置返回 null 时只能登一个。
7. 登记表只存会话号的哈希，日志和异常里不出现会话号。检查：存储内容和日志里搜不到原值。
8. 抢位子的重试有上限，用完按失败处理；对外只说“无法登录，请稍后再试”“请重新登录”，对内分清超限和争抢。检查：拒绝的异常消息里没有账号和在线数。

### 骨架

两块都用 Java 21 编译过，并跑过并发测试（32 线程，反复多轮）：第一块接内存假表和 H2 2.4（PostgreSQL 兼容模式）各一遍。没在真的 PostgreSQL、MySQL 上、没跨多实例跑过。

默认用这一块（多实例、数据库）。`SlotTable` 上的语句要自己接 JDBC。

<!-- skel -->
```java
import java.nio.charset.StandardCharsets;
import java.security.*;
import java.time.*;
import java.util.*;
import java.util.function.*;

// 表 login_slot：主键 (account, no)；唯一键 session_hash；唯一键 (account, device)，device 可为 NULL
record Slot(String account, int no, String device, String session, Instant lastSeen) {}

// 每个方法是一条语句，自动提交，不要包进业务事务
interface SlotTable {
    // SELECT * FROM login_slot WHERE account=?
    List<Slot> find(String account);
    // INSERT；撞任一唯一键返回 false
    boolean insert(Slot slot);
    // UPDATE SET device=?, session_hash=?, last_seen=? WHERE account=? AND no=? AND session_hash=旧值
    // expiredBefore 非 null 时再加 AND last_seen<=?；行数 0 或撞唯一键返回 false
    boolean replace(Slot old, Slot next, Instant expiredBefore);
    // UPDATE SET last_seen=? WHERE session_hash=? AND last_seen>? RETURNING account（不支持就更新 1 行后再查）
    Optional<String> touch(String session, Instant now, Instant aliveAfter);
    // SELECT account FROM login_slot WHERE session_hash=? AND last_seen>?
    Optional<String> peek(String session, Instant aliveAfter);
    // DELETE WHERE session_hash=?；删到了返回 true
    boolean delete(String session);
}

enum Login { OK, FULL, CONTENDED }
final class DbSessionSlots {
    private static final int ATTEMPTS = 5;
    private final SlotTable table;
    private final Function<String, Integer> limits;
    private final boolean kickIdlest;
    private final Duration idle;
    private final Clock clock;
    private final Consumer<String> disconnect; // 收会话号哈希；长连接在别的实例上要广播
    DbSessionSlots(SlotTable table, Function<String, Integer> limits, boolean kickIdlest,
            Duration idle, Clock clock, Consumer<String> disconnect) {
        if (!idle.isPositive()) throw new IllegalArgumentException("闲置时限必须为正");
        this.table = table; this.limits = limits; this.kickIdlest = kickIdlest;
        this.idle = idle; this.clock = clock; this.disconnect = disconnect;
    }
    static String hash(String value) { // 规则 7：落库和回调只用哈希
        try {
            return HexFormat.of().formatHex(MessageDigest.getInstance("SHA-256").digest(value.getBytes(StandardCharsets.UTF_8)));
        } catch (NoSuchAlgorithmException e) { throw new IllegalStateException(e); }
    }
    Login login(String account, String newSessionId, String oldSessionId, String deviceId) {
        Objects.requireNonNull(account);
        String session = hash(newSessionId);
        // 规则 2：没有设备标识就存 NULL，这次登录单独算一台
        String device = deviceId == null || deviceId.isBlank() ? null : hash(deviceId);
        // 规则 6：缺省 1；小于 1 拒绝
        int limit = Objects.requireNonNullElse(limits.apply(account), 1);
        if (limit < 1) return Login.FULL;
        // 规则 5：换号前的、本会话原来占的位子先归还（不论在哪个账号名下）
        if (oldSessionId != null && !oldSessionId.equals(newSessionId)) release(hash(oldSessionId));
        // 先不通知：成功时这个会话马上重新登记，通知了会断开它自己的长连接；没占到位子再补
        boolean held = table.delete(session);
        // 规则 1、8：每轮读一次、最多抢一个位子；抢输了整轮重读，不在旧数据上下结论
        for (int attempt = 0; attempt < ATTEMPTS; attempt++) {
            Instant now = clock.instant();
            Instant aliveAfter = now.minus(idle);
            Map<Integer, Slot> used = new HashMap<>();
            Slot sameDevice = null;
            for (Slot s : table.find(account)) {
                if (s.session().equals(session)) return Login.OK; // 同一请求并发重复
                if (s.no() > limit) { release(s.session()); continue; } // 上限调小过
                used.put(s.no(), s);
                if (device != null && device.equals(s.device())) sameDevice = s;
            }
            // 规则 2：同一设备直接接手自己的位子，不挤别人
            if (sameDevice != null) {
                if (take(sameDevice, new Slot(account, sameDevice.no(), device, session, now), null)) return Login.OK;
                continue;
            }
            int free = 1;
            while (free <= limit && used.containsKey(free)) free++;
            if (free <= limit) {
                if (table.insert(new Slot(account, free, device, session, now))) return Login.OK;
                continue;
            }
            Slot victim = used.values().stream().min(Comparator.comparing(Slot::lastSeen)).orElseThrow();
            // 规则 5：过期在这里判，不靠清扫
            boolean dead = !victim.lastSeen().isAfter(aliveAfter);
            if (!dead && !kickIdlest) return refused(session, held, Login.FULL);
            // 规则 3：踢人只认“位子上还是那个会话”，它一直发请求也挡不住接手
            if (take(victim, new Slot(account, victim.no(), device, session, now), dead ? aliveAfter : null)) return Login.OK;
        }
        return refused(session, held, Login.CONTENDED);
    }
    private Login refused(String session, boolean held, Login why) {
        if (held) notifyGone(session); // 规则 3：原来登记着、现在没了
        return why;
    }
    private boolean take(Slot old, Slot next, Instant expiredBefore) {
        if (!table.replace(old, next, expiredBefore)) return false;
        notifyGone(old.session()); // 规则 3：写成功后通知
        return true;
    }
    private void release(String session) { if (table.delete(session)) notifyGone(session); }
    private void notifyGone(String session) {
        try { disconnect.accept(session); }
        catch (RuntimeException e) { System.out.println("断开通知失败"); } // 位子已易主，不回滚
    }
    // 规则 3、4：用户操作走这里，一条语句完成检查和续期
    Optional<String> authenticate(String sessionId) {
        if (sessionId == null || sessionId.isBlank()) return Optional.empty();
        Instant now = clock.instant();
        return table.touch(hash(sessionId), now, now.minus(idle));
    }
    // 规则 4：轮询、心跳、自动刷新、长连接复查走这里，只看不续期
    Optional<String> peek(String sessionId) {
        if (sessionId == null || sessionId.isBlank()) return Optional.empty();
        return table.peek(hash(sessionId), clock.instant().minus(idle));
    }
    // 规则 5：登出归还
    void logout(String sessionId) { if (sessionId != null) release(hash(sessionId)); }
}

record LoginApi(DbSessionSlots sessions) {
    // 密码等校验全部通过、换了新会话号才调。deviceId：长期 HttpOnly Cookie 里的随机值或 App 安装标识，拿不到传 null
    void afterPasswordOk(String account, String newSid, String oldSid, String deviceId) {
        Login result = sessions.login(account, newSid, oldSid, deviceId);
        if (result != Login.OK) {
            System.out.println("登录未占到位子 " + account + " " + result); // 规则 8：内部记原因
            throw new SecurityException("无法登录，请稍后再试");
        }
    }
}

record OrderApi(DbSessionSlots sessions) {
    String myOrders(String sid) { // 用户点开的页面：续期
        return "订单列表：" + sessions.authenticate(sid).orElseThrow(() -> new SecurityException("请重新登录"));
    }
    String unreadBadge(String sid) { // 页面定时轮询：不续期
        return "未读：" + sessions.peek(sid).orElseThrow(() -> new SecurityException("请重新登录"));
    }
}

final class App {
    static LoginApi wire(SlotTable table) { // table 换成 JDBC 实现
        return new LoginApi(new DbSessionSlots(table, account -> 2, true, Duration.ofMinutes(30),
                Clock.systemUTC(), hash -> System.out.println("断开长连接")));
    }
}
```

只部署一个实例、重启后全员重新登录也能接受时，才用下面这块内存版（上限固定，全局一把锁）。

<!-- skel -->
```java
import java.nio.charset.StandardCharsets;
import java.security.*;
import java.time.*;
import java.util.*;
import java.util.function.*;

final class MemorySessionSlots {
    private record Seat(String account, String device, Instant lastSeen) {}
    private final Map<String, Seat> seats = new HashMap<>(); // 会话号哈希 -> 位子
    private final Map<String, Set<String>> byAccount = new HashMap<>();
    private final int limit;
    private final boolean kickIdlest;
    private final Duration idle;
    private final Clock clock;
    private final Consumer<String> disconnect;
    MemorySessionSlots(int limit, boolean kickIdlest, Duration idle, Clock clock, Consumer<String> disconnect) { // 规则 6：配错就启动失败
        if (limit < 1 || !idle.isPositive()) throw new IllegalArgumentException("上限和时限必须为正");
        this.limit = limit; this.kickIdlest = kickIdlest; this.idle = idle; this.clock = clock; this.disconnect = disconnect;
    }
    private static String hash(String value) {
        try {
            return HexFormat.of().formatHex(MessageDigest.getInstance("SHA-256").digest(value.getBytes(StandardCharsets.UTF_8)));
        } catch (NoSuchAlgorithmException e) { throw new IllegalStateException(e); }
    }
    boolean login(String account, String newSessionId, String oldSessionId, String deviceId) {
        Objects.requireNonNull(account);
        List<String> gone = new ArrayList<>();
        String old = oldSessionId == null ? null : hash(oldSessionId);
        boolean ok = occupy(account, hash(newSessionId), old, deviceId == null || deviceId.isBlank() ? null : hash(deviceId), gone);
        gone.forEach(disconnect); // 规则 3：锁外通知（回调自己不要抛异常）
        return ok;
    }
    // 规则 1：归还、数数、占位在同一把锁里
    private synchronized boolean occupy(String account, String session, String old, String device, List<String> gone) {
        Instant now = clock.instant();
        if (old != null && !old.equals(session) && remove(old)) gone.add(old);
        boolean held = remove(session); // 成功时马上重新登记，不通知
        for (String h : List.copyOf(byAccount.getOrDefault(account, Set.of()))) {
            Seat s = seats.get(h);
            // 规则 2、5：过期的、本设备原来的位子腾掉
            if ((expired(s, now) || device != null && device.equals(s.device())) && remove(h)) gone.add(h);
        }
        Set<String> mine = byAccount.getOrDefault(account, Set.of());
        if (mine.size() >= limit) {
            if (!kickIdlest) {
                if (held) gone.add(session);
                return false;
            }
            String victim = Collections.min(mine, Comparator.comparing((String h) -> seats.get(h).lastSeen()));
            if (remove(victim)) gone.add(victim);
        }
        seats.put(session, new Seat(account, device, now));
        byAccount.computeIfAbsent(account, a -> new HashSet<>()).add(session);
        return true;
    }
    private boolean expired(Seat s, Instant now) { return !now.isBefore(s.lastSeen().plus(idle)); }
    private synchronized boolean remove(String session) {
        Seat s = seats.remove(session);
        if (s == null) return false;
        Set<String> mine = byAccount.get(s.account());
        mine.remove(session);
        if (mine.isEmpty()) byAccount.remove(s.account());
        return true;
    }
    // 规则 3、4：renew 只在用户操作时传 true
    synchronized Optional<String> authenticate(String sessionId, boolean renew) {
        if (sessionId == null || sessionId.isBlank()) return Optional.empty();
        String key = hash(sessionId);
        Seat s = seats.get(key); Instant now = clock.instant();
        if (s == null || expired(s, now)) return Optional.empty();
        if (renew) seats.put(key, new Seat(s.account(), s.device(), now));
        return Optional.of(s.account());
    }
    // 规则 5：登出归还
    void logout(String sessionId) {
        if (sessionId != null && remove(hash(sessionId))) disconnect.accept(hash(sessionId));
    }
}
```

### 边界情况

- 空输入或 null：账号、新会话号为 null 直接抛错；请求没带会话号按未登录；设备标识为空按“单独一台”。
- 重复或重入：同一会话号重复登录只占一个。设备标识被复制只会互相接手，每次换新标识也越不过上限。但拒绝模式下，知道口令又拿到别人的标识，能把那台设备顶下去；标识要当秘密保管。
- 清了 Cookie 或重装 App 会变成“新设备”，旧位子占到过期或被踢；拒绝模式下用户可能要等。要提供“下线其他设备”。
- 并发（数据库版）：每轮重试失败，都说明别人刚改过这个账号的位子。同一账号同时来的登录不超过 5 个时，不会因争抢用完重试；更多时可能返回 `CONTENDED`，答“稍后再试”，不会超限。正常用户到不了，压测或脚本撞登录会看到。被踢方请求再密也挡不住接手（条件里没有最后活动时间）。
- 续期写库：`authenticate` 每次用户操作写一行。嫌多就先只读，`last_seen` 超过约 1 分钟才更新（骨架没写）；实际闲置时限最多短这么多，“最久没动”也只精确到这个间隔。
- 事务：`SlotTable` 每个方法自动提交。包进一个事务里，重试可能读到旧数据；PostgreSQL 撞唯一键还会让整个事务作废（插入改用 `ON CONFLICT DO NOTHING`）。死锁、超时异常按登录失败处理。（账号, 设备）唯一键要允许多行 NULL：PostgreSQL、MySQL 默认允许，SQL Server 用过滤唯一索引。
- 失败或结果不明：占位成功但响应没送到，名额占到闲置过期。回调丢了靠长连接定时调 `peek`（内存版传 `false`）兜底。
- 数量或时间上限：30 分钟是示意值。数据库版调小上限后，该账号下次登录时删掉号码超出的位子，之前旧会话照常有效。多实例时钟要同步，或改用数据库时间。
- 长时间运行：过期行占着号，该账号登录要用到这个号时才被接手（每账号最多上限条）；再也不来的账号会留着，定期删 `last_seen` 过期的行（内存版同理）。

### 和规格卡不一样的地方

- 数名额和占名额在框架里是两步，自己写时合成一步（本页规则 1，即规格卡 R1、硬规则 2）。听规格卡。
- 规格卡硬规则 1 要求占完进 `try`、在 `finally` 里还，第 5 节也不许单独提供占和还。本页登录时占，登出、过期、换号时还。照本页，理由：名额跟着会话走，要跨很多个请求。
- 上限调小后，本页数据库版在该账号下次登录时删掉号码超出上限的位子（按号码删，不挑最旧的，拒绝模式也删）。规格卡 R7 要求不收回已占的，降下来之前不放新的。照本页，理由：会话能挂很多天，等它们自己结束，新上限迟迟落不到实处。不想因调小而踢人的，听规格卡：超号的不删，在线总数到上限就拒。
- 规格卡第 2 节说名额数不给缺省。本页规则 6 查不到按 1。照本页，理由：上限按账号在登录时才查，查不到就取最严的值。
- 规格卡 R13、硬规则 9 要求多台共用的名额靠续约撑着。本页的位子只在用户亲手操作时续（规则 4），闲置到点就作废。照本页，理由：要的就是闲置下线，过期会话的下一个请求会被拒（规则 3）。
