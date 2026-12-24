# 存哪里可换，约定不能换（PersistentTokenRepository）

[← 返回](README.md) · [规格卡](../../../shapes/S01-ops-table.md) · 实例 [`Z13-04`](cases/Z13-04.md)，贴合 · [直接看「照着写」](#照着写)

## 什么时候照它写

登录状态、记住我令牌、重置密码链接、短信验证码要存起来，开发时放内存，上线放数据库或缓存。
业务例子：付款后台的「7 天内免登录」；审批邮件里只能点一次的链接。
什么时候别用：只有一种存放处、以后也不换，直接写一个类即可，但下面的约定仍然要守。

## 框架固定的流程

接口只有四个操作：新增、按序列号覆盖、按序列号查、按用户全删。

<!-- src: web/src/main/java/org/springframework/security/web/authentication/rememberme/PersistentTokenRepository.java:32-42 -->
```java
public interface PersistentTokenRepository {

	void createNewToken(PersistentRememberMeToken token);

	void updateToken(String series, String tokenValue, Date lastUsed);

	@Nullable PersistentRememberMeToken getTokenForSeries(String seriesId);

	void removeUserTokens(String username);

}
```

调用顺序是固定的：
1. 交互登录成功、且请求要求记住我时 `createNewToken`，存成功才发 Cookie。保存抛错只记日志，登录照常成功。
2. 之后自动登录时先 `getTokenForSeries`，查不到就拒绝。
3. 令牌值对不上，视为被盗，`removeUserTokens` 删掉这个用户的全部令牌。过期也拒绝。
4. 通过后换一个新令牌值，`updateToken` 写回；写回抛异常就拒绝本次登录。
5. 登出时如果知道当前是谁，`removeUserTokens`。

<!-- src: web/src/main/java/org/springframework/security/web/authentication/rememberme/PersistentTokenBasedRememberMeServices.java:104-108 -->
```java
		PersistentRememberMeToken token = this.tokenRepository.getTokenForSeries(presentedSeries);
		if (token == null) {
			// No series match, so we can't authenticate using this cookie
			throw new RememberMeAuthenticationException("No persistent token found for series id: " + presentedSeries);
		}
```

查和换是两次调用。同一个 Cookie 的两个并发请求，后到的那个可能拿旧值来比，被当成盗用。框架这里不是原子的，自己写时不要照抄。

<!-- src: web/src/main/java/org/springframework/security/web/authentication/rememberme/PersistentTokenBasedRememberMeServices.java:125-135 -->
```java
		PersistentRememberMeToken newToken = new PersistentRememberMeToken(token.getUsername(), token.getSeries(),
				generateTokenData(), new Date());
		try {
			this.tokenRepository.updateToken(newToken.getSeries(), newToken.getTokenValue(), newToken.getDate());
			addCookie(newToken, request, response);
		}
		catch (Exception ex) {
			this.logger.error("Failed to update token: ", ex);
			throw new RememberMeAuthenticationException("Autologin failed due to data access problem");
		}
		return getUserDetailsService().loadUserByUsername(token.getUsername());
```

## 实现者写什么

四个方法。内存版撞了序列号抛异常；改一条不存在的记录也抛异常。

<!-- src: web/src/main/java/org/springframework/security/web/authentication/rememberme/InMemoryTokenRepositoryImpl.java:39-57 -->
```java
	public synchronized void createNewToken(PersistentRememberMeToken token) {
		PersistentRememberMeToken current = this.seriesTokens.get(token.getSeries());
		if (current != null) {
			throw new DataIntegrityViolationException("Series Id '" + token.getSeries() + "' already exists!");
		}
		this.seriesTokens.put(token.getSeries(), token);
	}

	@Override
	public synchronized void updateToken(String series, String tokenValue, Date lastUsed) {
		PersistentRememberMeToken token = getTokenForSeries(series);
		if (token == null) {
			throw new IllegalArgumentException("Token for series '" + series + "' does not exist");
		}
		PersistentRememberMeToken newToken = new PersistentRememberMeToken(token.getUsername(), series, tokenValue,
				new Date());
		// Store it, overwriting the existing one.
		this.seriesTokens.put(series, newToken);
	}
```

数据库版的更新是一条 `UPDATE`，改了 0 行没有任何反应。撞键靠表的主键。

<!-- src: web/src/main/java/org/springframework/security/web/authentication/rememberme/JdbcTokenRepositoryImpl.java:81-83 -->
```java
	public void updateToken(String series, String tokenValue, Date lastUsed) {
		getTemplate().update(this.updateTokenSql, tokenValue, lastUsed, series);
	}
```

数据库版查询时，查不到和查出错都返回 `null`，区别只在日志。

<!-- src: web/src/main/java/org/springframework/security/web/authentication/rememberme/JdbcTokenRepositoryImpl.java:94-111 -->
```java
	@Override
	public @Nullable PersistentRememberMeToken getTokenForSeries(String seriesId) {
		try {
			return getTemplate().queryForObject(this.tokensBySeriesSql, this::createRememberMeToken, seriesId);
		}
		catch (EmptyResultDataAccessException ex) {
			this.logger.debug(LogMessage.format("Querying token for series '%s' returned no results.", seriesId), ex);
		}
		catch (IncorrectResultSizeDataAccessException ex) {
			this.logger.error(LogMessage.format(
					"Querying token for series '%s' returned more than one value. Series" + " should be unique",
					seriesId));
		}
		catch (DataAccessException ex) {
			this.logger.error("Failed to load token for series " + seriesId, ex);
		}
		return null;
	}
```

## 写错了谁来拦

编译器只管四个方法都在。下面这些没人拦：

- 两个实现对「改一条不存在的记录」反应不同：一个抛，一个静默。用内存版测过的代码，上库后行为可能不一样。
- 「查不到返回什么」接口只用可空标注表达，「出错返回什么」没写。这里返回空会被拒绝，是安全的；换成黑名单（查不到等于没被拉黑）就成了放行。
- 接口没有「取走并删除」的操作。一次性链接照这个接口写，就会变成先查后删。

## 照着写

### 规则

1. 查不到返回 `Optional.empty()`；存储出错抛异常，不许当成查不到。检查：让存储抛错，调用方收到异常，没有放行。
2. 新增和覆盖是两个操作：新增撞键报错；覆盖带条件，返回改没改成。检查：没有「有就改、没有就插」的 `save`。
3. 「取和删」「比较和换」各是一步。检查：同一条记录并发用两次，只有一次成功。
4. 存进去和取出来的对象不可变。检查：记录类型只有不可变字段，没有 setter。
5. 秘密值只存哈希，用 `MessageDigest.isEqual` 比较，明文不进日志和异常。检查：库里搜不到发出去的原值。
6. 过期在使用时用注入的 `Clock` 判，不靠清扫任务。检查：拨快时钟，过期记录立刻不可用。
7. 内存版和数据库版跑同一组契约测试。检查：测试函数的参数是接口，两个实现各调一次。
8. 先存成功，才把凭证发给用户。检查：让新增抛错，响应里没有凭证。
9. 对外只说一种失败；原因记在内部日志。检查：查不到、过期、对不上返回同一个结果。

### 骨架

示意，已编译，未运行（Java 21）。

<!-- skel -->
```java
import java.nio.charset.StandardCharsets;
import java.security.*;
import java.sql.*;
import java.sql.Timestamp;
import java.time.*;
import java.util.*;
import java.util.concurrent.ConcurrentHashMap;
import java.util.function.Supplier;
import javax.sql.DataSource;
// 规则 4：不可变；规则 5：只有哈希
record Grant(String id, String userId, String hash, Instant expiresAt) {
    @Override public String toString() { return "Grant[id=" + id + ", userId=" + userId + "]"; }   // 规则 5
}
interface GrantStore {                                   // 出错一律抛异常
    void insert(Grant g);                                // 规则 2：撞键抛异常
    Optional<Grant> find(String id);                     // 规则 1
    boolean rotate(String id, String oldHash, String newHash);   // 规则 2、规则 3
    boolean consume(String id, String hash);             // 规则 3：比中才删，只成功一次
    void removeUser(String userId);
}
final class MemoryGrantStore implements GrantStore {
    private final Map<String, Grant> rows = new ConcurrentHashMap<>();
    public void insert(Grant g) {
        if (rows.putIfAbsent(g.id(), g) != null) throw new IllegalStateException("重复的 id");
    }
    public Optional<Grant> find(String id) { return Optional.ofNullable(rows.get(id)); }
    public boolean rotate(String id, String oldHash, String newHash) {
        Grant g = rows.get(id);
        return g != null && same(g.hash(), oldHash)
                && rows.replace(id, g, new Grant(id, g.userId(), newHash, g.expiresAt()));
    }
    public boolean consume(String id, String hash) {
        Grant g = rows.get(id);
        return g != null && same(g.hash(), hash) && rows.remove(id, g);
    }
    public void removeUser(String userId) { rows.values().removeIf(g -> g.userId().equals(userId)); }
    private static boolean same(String a, String b) {     // 规则 5
        return MessageDigest.isEqual(a.getBytes(StandardCharsets.UTF_8), b.getBytes(StandardCharsets.UTF_8));
    }
}
// 表 grants(id 主键, user_id, hash, expires_at)；连接必须是自动提交，否则删改可能被回滚
final class JdbcGrantStore implements GrantStore {
    private final DataSource db;
    JdbcGrantStore(DataSource db) { this.db = db; }
    private int update(String sql, Object... args) {
        try (Connection c = db.getConnection(); PreparedStatement p = c.prepareStatement(sql)) {
            for (int i = 0; i < args.length; i++) p.setObject(i + 1, args[i]);
            return p.executeUpdate();
        } catch (SQLException e) { throw new IllegalStateException("存储出错", e); }
    }
    public void insert(Grant g) {
        update("insert into grants values(?,?,?,?)", g.id(), g.userId(), g.hash(), Timestamp.from(g.expiresAt()));
    }
    public Optional<Grant> find(String id) {
        try (Connection c = db.getConnection();
             PreparedStatement p = c.prepareStatement("select user_id,hash,expires_at from grants where id=?")) {
            p.setString(1, id);
            try (ResultSet r = p.executeQuery()) {
                return r.next() ? Optional.of(new Grant(id, r.getString(1), r.getString(2), r.getTimestamp(3).toInstant()))
                        : Optional.empty();
            }
        } catch (SQLException e) { throw new IllegalStateException("存储出错", e); }   // 规则 1
    }
    public boolean rotate(String id, String oldHash, String newHash) { return update("update grants set hash=? where id=? and hash=?", newHash, id, oldHash) == 1; }
    public boolean consume(String id, String hash) { return update("delete from grants where id=? and hash=?", id, hash) == 1; }
    public void removeUser(String userId) { update("delete from grants where user_id=?", userId); }
}
// 调用方：审批邮件里的一次性链接
final class ApprovalLinks {
    private final GrantStore store;
    private final Clock clock;
    private final SecureRandom random = new SecureRandom();
    ApprovalLinks(GrantStore store, Clock clock) { this.store = store; this.clock = clock; }
    String issue(String userId) {
        String id = token(), secret = token();
        store.insert(new Grant(id, userId, sha256(secret), clock.instant().plus(Duration.ofHours(2))));
        return id + "." + secret;                        // 规则 8：insert 抛错就走不到这里
    }
    Optional<String> redeem(String link) {               // 规则 9：失败一律返回空
        String[] p = link == null ? new String[0] : link.split("\\.", -1);
        if (p.length != 2) return deny("格式不对");
        Grant g = store.find(p[0]).orElse(null);
        if (g == null) return deny("查不到");
        if (!clock.instant().isBefore(g.expiresAt())) return deny("过期");   // 规则 6
        String hash = sha256(p[1]);
        // 规则 5：固定耗时比较
        if (!MessageDigest.isEqual(bytes(hash), bytes(g.hash()))) return deny("对不上");
        // 规则 3：删成功的那个请求才算数
        return store.consume(g.id(), hash) ? Optional.of(g.userId()) : deny("已被用掉");
    }
    private static Optional<String> deny(String reason) {   // 规则 9：原因只记在内部，不带链接内容
        System.getLogger("auth").log(System.Logger.Level.INFO, "链接未通过：" + reason);
        return Optional.empty();
    }
    private String token() {
        byte[] b = new byte[24];
        random.nextBytes(b);
        return Base64.getUrlEncoder().withoutPadding().encodeToString(b);
    }
    private static byte[] bytes(String s) { return s.getBytes(StandardCharsets.UTF_8); }
    private static String sha256(String s) {             // 只适用于高熵随机值
        try { return HexFormat.of().formatHex(MessageDigest.getInstance("SHA-256").digest(bytes(s))); }
        catch (NoSuchAlgorithmException e) { throw new IllegalStateException(e); }
    }
}
// 规则 7：同一组检查，两个实现各跑一次
final class GrantStoreContract {
    static void verify(Supplier<GrantStore> fresh) {
        GrantStore s = fresh.get();
        Grant g = new Grant("i", "u", "h1", Instant.EPOCH);
        check(s.find("i").isEmpty());
        check(!s.rotate("i", "h1", "h2"));               // 改不存在的：返回 false，不抛也不插
        s.insert(g);
        boolean rejected = false;
        try { s.insert(g); } catch (IllegalStateException e) { rejected = true; }
        check(rejected);
        check(s.rotate("i", "h1", "h2") && !s.rotate("i", "h1", "h3"));
        check(!s.consume("i", "h1") && s.consume("i", "h2") && !s.consume("i", "h2"));
        s.insert(g);
        check(s.find("i").isPresent());
        s.removeUser("u");
        check(s.find("i").isEmpty());
    }
    private static void check(boolean ok) { if (!ok) throw new AssertionError("违反存储约定"); }
}
final class App {
    static void selfTest(DataSource emptyTestDb) {       // 规则 7：放进测试里跑
        GrantStoreContract.verify(MemoryGrantStore::new);
        GrantStoreContract.verify(() -> new JdbcGrantStore(emptyTestDb));
    }
    static ApprovalLinks wire(DataSource db) {           // 装配：传 null 用内存版（只限测试和单机）
        return new ApprovalLinks(db == null ? new MemoryGrantStore() : new JdbcGrantStore(db), Clock.systemUTC());
    }
}
```

### 边界情况

- 空输入或 null：链接为 null 或格式不对，返回空。
- 重复或重入：链接点两次，第二次 `consume` 返回 false。
- 并发：`consume` 和 `rotate` 由一条删除或一次原子替换决定胜负。长期登录用 `rotate` 换令牌时，同一 Cookie 的并发请求只有一个成功；另一个是否算被盗，要业务定（可留几秒宽限）。
- 失败或超时后结果不明：异常抛给调用方，按未通过处理。删成功但响应丢了，用户要重新申请链接。
- 数量或时间上限：有效期两小时。每人最多几条，骨架没有处理。
- 短信验证码：位数少，裸 SHA-256 能被穷举还原。要换成带密钥的 HMAC，并限试错次数。骨架没有处理。
- 长时间运行：过期记录不会自己消失，业务里要定期删；不删也不影响安全。内存版重启即丢、多实例不共享，只用于测试和单机。

### 和规格卡不一样的地方

- 规格卡要求空扩展点声明语义。这里所有操作都必填，没有可选项。听规格卡：真要加可选操作，必须写明缺了怎么办，且不能是放行。
- 规格卡要求调用经包装层。这里调用方直接调存储。这里照本页：只有一个调用类，过期和比较都在它里面；调用方多了就听规格卡。
