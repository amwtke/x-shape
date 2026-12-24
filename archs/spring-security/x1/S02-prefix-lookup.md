# 按数据里的算法标记查表（DelegatingPasswordEncoder）

[← 返回](README.md) · [规格卡](../../../shapes/S02-registry-match-table.md) · 实例 [`Z04-02`](cases/Z04-02.md)，贴合

## 什么时候照它写

库里的数据自己带着「当年用哪套算法」的标记，新数据用新算法，旧数据照旧能验。
业务例子：商户账号的密码哈希带 `{id}` 前缀，从旧哈希逐步换成新哈希，不强迫用户改密码。
什么时候别用：键来自请求参数而不是存下来的数据时，照 [键重复、查不到都报错](../../spring/x1/S02-sub-protocol-handler.md) 写。

## 框架固定的流程

构造时检查：当前算法在表里，标记不含分隔符；然后复制一份表。

<!-- src: crypto/src/main/java/org/springframework/security/crypto/password/DelegatingPasswordEncoder.java:192-211 -->
```java
		if (!idToPasswordEncoder.containsKey(idForEncode)) {
			throw new IllegalArgumentException(
					"idForEncode " + idForEncode + "is not found in idToPasswordEncoder " + idToPasswordEncoder);
		}
		for (String id : idToPasswordEncoder.keySet()) {
			if (id == null) {
				continue;
			}
			if (!idPrefix.isEmpty() && id.contains(idPrefix)) {
				throw new IllegalArgumentException("id " + id + " cannot contain " + idPrefix);
			}
			if (id.contains(idSuffix)) {
				throw new IllegalArgumentException("id " + id + " cannot contain " + idSuffix);
			}
		}
		this.idForEncode = idForEncode;
		this.passwordEncoderForEncode = idToPasswordEncoder.get(idForEncode);
		this.idToPasswordEncoder = new HashMap<>(idToPasswordEncoder);
		this.idPrefix = idPrefix;
		this.idSuffix = idSuffix;
```

验证时按标记查表；查不到就交给缺省匹配器，缺省匹配器一律抛 `IllegalArgumentException`（`:295-309`）。

<!-- src: crypto/src/main/java/org/springframework/security/crypto/password/DelegatingPasswordEncoder.java:241-264 -->
```java
	protected boolean matchesNonNull(String rawPassword, String prefixEncodedPassword) {
		String id = extractId(prefixEncodedPassword);
		PasswordEncoder delegate = this.idToPasswordEncoder.get(id);
		if (delegate == null) {
			return this.defaultPasswordEncoderForMatches.matches(rawPassword, prefixEncodedPassword);
		}
		String encodedPassword = extractEncodedPassword(prefixEncodedPassword);
		return delegate.matches(rawPassword, encodedPassword);
	}

	private @Nullable String extractId(@Nullable String prefixEncodedPassword) {
		if (prefixEncodedPassword == null) {
			return null;
		}
		int start = prefixEncodedPassword.indexOf(this.idPrefix);
		if (start != 0) {
			return null;
		}
		int end = prefixEncodedPassword.indexOf(this.idSuffix, start);
		if (end < 0) {
			return null;
		}
		return prefixEncodedPassword.substring(start + this.idPrefix.length(), end);
	}
```

标记不是当前算法就该重算；是当前算法时再问它参数是否过时。

<!-- src: crypto/src/main/java/org/springframework/security/crypto/password/DelegatingPasswordEncoder.java:267-276 -->
```java
	protected boolean upgradeEncodingNonNull(String prefixEncodedPassword) {
		String id = extractId(prefixEncodedPassword);
		if (!this.idForEncode.equalsIgnoreCase(id)) {
			return true;
		}
		else {
			String encodedPassword = extractEncodedPassword(prefixEncodedPassword);
			return this.passwordEncoderForEncode.upgradeEncoding(encodedPassword);
		}
	}
```

重算发生在密码验对之后。缺省的 `userDetailsPasswordService` 是空实现，不接自己的就永远不升级。

<!-- src: core/src/main/java/org/springframework/security/authentication/dao/DaoAuthenticationProvider.java:135-143 -->
```java
		String existingEncodedPassword = user.getPassword();
		boolean upgradeEncoding = existingEncodedPassword != null
				&& !Objects.equals(this.userDetailsPasswordService, UserDetailsPasswordService.NOOP)
				&& this.passwordEncoder.get().upgradeEncoding(existingEncodedPassword);
		if (upgradeEncoding) {
			String newPassword = this.passwordEncoder.get().encode(presentedPassword);
			user = this.userDetailsPasswordService.updatePassword(user, newPassword);
		}
		return super.createSuccessAuthentication(principal, authentication, user);
```

这里交给保存方的是用户对象和新哈希，「旧值没变才写」要保存方自己保证。自己写时按带条件的更新做。

账号不存在时框架仍拿一个假哈希比一次，让耗时接近（`DaoAuthenticationProvider.java:152-157`）。

## 实现者写什么

给一张「标记 → 算法」表和当前算法的标记。自带的工厂方法登记了十几种，当前是 bcrypt（`PasswordEncoderFactories.java:72-91`），其中有明文 `noop` 和几种过时摘要，它们只为验旧数据。
摘要类算法用固定耗时比较：

<!-- src: crypto/src/main/java/org/springframework/security/crypto/password/AbstractPasswordEncoder.java:58-64 -->
```java

	/**
	 * Constant time comparison to prevent against timing attacks.
	 */
	protected static boolean matchesNonNull(byte[] expected, byte[] actual) {
		return MessageDigest.isEqual(expected, actual);
	}
```

## 写错了谁来拦

- 当前算法不在表里、标记含分隔符：启动时抛错。
- 同一个标记往 `Map` 里放两次：后者静默覆盖，查不出来。
- 没登记的标记、没有前缀：**验证时**抛 `IllegalArgumentException`。它不是认证异常，登录入口不接就成了 500。
- 明文为空或库里哈希为空：直接返回 false。
- `setDefaultPasswordEncoderForMatches` 能换掉抛错的缺省。换成宽松的算法等于给无标记数据开口子。

## 照着写

### 规则

1. 表在构造时建好、只读；标记重复、格式不对、当前算法缺席都启动失败。检查：两个算法报同一标记，启动失败。
2. 新哈希一律用当前算法并带标记。检查：改密后的值以当前标记开头。
3. 没标记或标记不认识就验证失败，对内记标记（不记哈希），不设缺省算法；无标记的旧数据先批量补标记。检查：传 `{xx}abc`，返回 false 不抛错。
4. 秘密比较用 `MessageDigest.isEqual`；表里不放明文算法。检查：代码里没有对哈希用 `equals`。
5. 明文或库里的值为 null、空，直接失败。检查：空串登录失败。
6. 只在验对之后升级；更新带「旧值没变」的条件，升级失败不影响本次登录。检查：升级前用户改了密码，新密码不被盖掉。
7. 启动时拿库里出现过的标记核对都有登记。检查：删掉旧算法而库里还有，启动失败。
8. 账号不存在也算一次哈希；对外只说「账号或密码不对」。检查：两种失败的返回相同。

### 骨架

示意，已编译，未运行（Java 21）。

<!-- skel -->
```java
import java.security.*;
import java.security.spec.InvalidKeySpecException;
import java.util.*;
import javax.crypto.SecretKeyFactory;
import javax.crypto.spec.PBEKeySpec;

interface Scheme {
    String id();
    String encode(char[] raw);                   // 不含标记
    boolean matches(char[] raw, String body);    // 格式坏了返回 false
    boolean outdated(String body);
}

final class Pbkdf2 implements Scheme {
    private final String id, algorithm;
    private final int rounds;
    Pbkdf2(String id, String algorithm, int rounds) { this.id = id; this.algorithm = algorithm; this.rounds = rounds; }
    public String id() { return id; }
    public String encode(char[] raw) {
        byte[] salt = new byte[16];
        new SecureRandom().nextBytes(salt);
        var hex = HexFormat.of();
        return rounds + "$" + hex.formatHex(salt) + "$" + hex.formatHex(derive(raw, salt, rounds));
    }
    public boolean matches(char[] raw, String body) {
        try {
            String[] p = body.split("\\$");
            if (p.length != 3) return false;
            int n = Integer.parseInt(p[0]);
            if (n < 1 || n > 5_000_000) return false;
            var hex = HexFormat.of();
            // 规则 4：固定耗时比较
            return MessageDigest.isEqual(hex.parseHex(p[2]), derive(raw, hex.parseHex(p[1]), n));
        } catch (IllegalArgumentException e) {
            return false;
        }
    }
    public boolean outdated(String body) { return !body.startsWith(rounds + "$"); }
    private byte[] derive(char[] raw, byte[] salt, int n) {
        var spec = new PBEKeySpec(raw, salt, n, 256);
        try {
            return SecretKeyFactory.getInstance(algorithm).generateSecret(spec).getEncoded();
        } catch (NoSuchAlgorithmException | InvalidKeySpecException e) {
            throw new IllegalStateException(e);
        } finally {
            spec.clearPassword();
        }
    }
}

final class Vault {
    private static final System.Logger LOG = System.getLogger("vault");
    private final Map<String, Scheme> table;
    private final Scheme current;
    final String dummy;

    Vault(List<Scheme> schemes, String currentId, Set<String> idsInDb) {
        Map<String, Scheme> m = new HashMap<>();
        for (Scheme s : schemes) {                            // 规则 1
            if (!s.id().matches("[a-z0-9-]+") || m.putIfAbsent(s.id(), s) != null)
                throw new IllegalStateException("标记不合法或重复 " + s.id());
        }
        table = Map.copyOf(m);
        current = table.get(currentId);
        if (current == null) throw new IllegalStateException("当前算法没登记 " + currentId);
        for (String id : idsInDb)                             // 规则 7
            if (!table.containsKey(id)) throw new IllegalStateException("库里有没登记的标记 " + id);
        dummy = encode("not-a-real-password".toCharArray());
    }

    String encode(char[] raw) { return "{" + current.id() + "}" + current.encode(raw); }  // 规则 2

    boolean matches(char[] raw, String stored) {
        if (raw == null || raw.length == 0 || stored == null || stored.isEmpty()) return false;  // 规则 5
        int end = stored.indexOf('}');
        Scheme s = stored.startsWith("{") && end > 1 ? table.get(stored.substring(1, end)) : null;
        if (s == null) {                                      // 规则 3
            String id = stored.startsWith("{") && end > 1 ? stored.substring(1, Math.min(end, 40)) : "无";
            LOG.log(System.Logger.Level.ERROR, "标记缺失或没登记：" + id);   // 只记标记，不记哈希
            return false;
        }
        return s.matches(raw, stored.substring(end + 1));
    }

    /** 只对 matches 返回 true 的值调用。 */
    boolean needsUpgrade(String stored) {
        String prefix = "{" + current.id() + "}";
        return !stored.startsWith(prefix) || current.outdated(stored.substring(prefix.length()));
    }
}

record Account(String userId, String hash) {}
interface Accounts {
    Optional<Account> byName(String name);
    // update account set hash = ? where user_id = ? and hash = ?
    boolean replaceHash(String userId, String oldHash, String newHash);
}

final class LoginService {
    private final Vault vault;
    private final Accounts accounts;
    LoginService(Vault vault, Accounts accounts) { this.vault = vault; this.accounts = accounts; }

    Optional<String> login(String name, char[] raw) {
        try {
            Account a = accounts.byName(name).orElse(null);
            boolean usable = a != null && a.hash() != null && !a.hash().isEmpty();  // 规则 5
            // 规则 8：账号不存在、没设密码也算一次
            boolean ok = vault.matches(raw, usable ? a.hash() : vault.dummy);
            if (!ok || !usable) return Optional.empty();      // 规则 8：对外同一个结果
            if (vault.needsUpgrade(a.hash())) upgrade(a, raw);  // 规则 6
            return Optional.of(a.userId());
        } finally {
            if (raw != null) Arrays.fill(raw, '\0');
        }
    }

    private void upgrade(Account a, char[] raw) {
        try {
            accounts.replaceHash(a.userId(), a.hash(), vault.encode(raw));  // 规则 6：旧值没变才写
        } catch (RuntimeException e) {
            System.getLogger("vault").log(System.Logger.Level.WARNING, "升级失败 " + a.userId());
        }
    }
}

final class Wiring {
    static LoginService login(Accounts accounts, Set<String> idsInDb) {
        Vault vault = new Vault(List.of(
                new Pbkdf2("pbkdf2-sha256", "PBKDF2WithHmacSHA256", 600_000),
                new Pbkdf2("pbkdf2-sha1", "PBKDF2WithHmacSHA1", 100_000)),   // 只为验旧数据
                "pbkdf2-sha256", idsInDb);
        return new LoginService(vault, accounts);
    }
}
```

### 边界情况

- 空输入或 null：密码或哈希为空返回失败；账号名为 null 由 `byName` 决定，建议入口先拒绝。
- 重复或重入：两次登录都升级时，后一次条件不成立，什么也不改。
- 并发：表只读；改密和升级靠带旧值条件的更新。
- 失败或超时后结果不明：升级写库超时不管结果，下次登录再判。查账号失败向上抛，不当作验过。
- 数量或时间上限：库里的轮数有上限，防止一条坏数据拖住线程。密码长度上限在入口限，骨架没有处理。登录限次要在入口另做，骨架没有处理。
- 长时间运行：不再登录的账号永远停在旧算法，要按期强制重置，骨架没有处理。假哈希用当前算法，旧算法账号的耗时仍有差别。

### 和规格卡不一样的地方

- 规格卡让未命中按声明的策略处理，框架是抛异常。这里照本页：返回失败并记日志，因为登录对外只能有一种失败。
- 规格卡要求键重复即拒绝。框架收的是 `Map`，重复在调用方就丢了；业务代码听规格卡，传清单。
