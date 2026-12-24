# 基类守住密码校验，子类只填算法（AbstractValidatingPasswordEncoder）

[← 返回](README.md) · [规格卡](../../../shapes/S01-ops-table.md) · 实例 [`Z04-01`](cases/Z04-01.md)，贴合 · [直接看「照着写」](#照着写)

## 什么时候照它写

密码、支付口令、接口密钥要存哈希，算法以后会换，空值处理和比较方式不能因算法而异。
业务例子：员工登录审批系统；旧系统迁来的弱哈希要在登录时逐步换掉。
什么时候别用：身份交给第三方登录、自己不存密码时，不需要它。高熵随机令牌只要一次 SHA-256，看 [存储约定](S01-session-store-contract.md)。

## 框架固定的流程

接口三个操作，升级判断缺省是「不用升级」。

<!-- src: crypto/src/main/java/org/springframework/security/crypto/password/PasswordEncoder.java:64-67 -->
```java
	 */
	default boolean upgradeEncoding(@Nullable String encodedPassword) {
		return false;
	}
```

基类把三个公开方法定为 `final`，子类拿到的一定不是 `null`。空串在校验和升级判断里挡掉；`encode` 只挡 `null`，空串会传给子类。

<!-- src: crypto/src/main/java/org/springframework/security/crypto/password/AbstractValidatingPasswordEncoder.java:35-66 -->
```java
	@Override
	@Contract("!null -> !null; null -> null")
	public final @Nullable String encode(@Nullable CharSequence rawPassword) {
		if (rawPassword == null) {
			return null;
		}
		return encodeNonNullPassword(rawPassword.toString());
	}

	protected abstract String encodeNonNullPassword(String rawPassword);

	@Override
	public final boolean matches(@Nullable CharSequence rawPassword, @Nullable String encodedPassword) {
		if (rawPassword == null || rawPassword.isEmpty() || encodedPassword == null || encodedPassword.isEmpty()) {
			return false;
		}
		return matchesNonNull(rawPassword.toString(), encodedPassword);
	}

	protected abstract boolean matchesNonNull(String rawPassword, String encodedPassword);

	@Override
	public final boolean upgradeEncoding(@Nullable String encodedPassword) {
		if (encodedPassword == null || encodedPassword.isEmpty()) {
			return false;
		}
		return upgradeEncodingNonNull(encodedPassword);
	}

	protected boolean upgradeEncodingNonNull(String encodedPassword) {
		return false;
	}
```

账号不存在时也拿一个假哈希跑一遍比对，让耗时接近。

<!-- src: core/src/main/java/org/springframework/security/authentication/dao/DaoAuthenticationProvider.java:146-158 -->
```java
	private void prepareTimingAttackProtection() {
		if (this.userNotFoundEncodedPassword == null) {
			this.userNotFoundEncodedPassword = this.passwordEncoder.get().encode(USER_NOT_FOUND_PASSWORD);
		}
	}

	private void mitigateAgainstTimingAttack(UsernamePasswordAuthenticationToken authentication) {
		if (authentication.getCredentials() != null) {
			Assert.notNull(this.userNotFoundEncodedPassword, "userNotFoundEncodedPassword cannot be null");
			String presentedPassword = authentication.getCredentials().toString();
			this.passwordEncoder.get().matches(presentedPassword, this.userNotFoundEncodedPassword);
		}
	}
```

验证通过、手里有明文时才问要不要升级，要就重新算并写回。没配写回服务就整段跳过。

<!-- src: core/src/main/java/org/springframework/security/authentication/dao/DaoAuthenticationProvider.java:135-142 -->
```java
		String existingEncodedPassword = user.getPassword();
		boolean upgradeEncoding = existingEncodedPassword != null
				&& !Objects.equals(this.userDetailsPasswordService, UserDetailsPasswordService.NOOP)
				&& this.passwordEncoder.get().upgradeEncoding(existingEncodedPassword);
		if (upgradeEncoding) {
			String newPassword = this.passwordEncoder.get().encode(presentedPassword);
			user = this.userDetailsPasswordService.updatePassword(user, newPassword);
		}
```

按前缀分派的实现里：算法编号不是当前的就要升级，是当前的再问它自己。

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

## 实现者写什么

子类写「怎么算」和「怎么比」。再下一层基类给好了盐和固定耗时比较，子类只写摘要本身（框架自带的编码器现在没有继承这一层）。

<!-- src: crypto/src/main/java/org/springframework/security/crypto/password/AbstractPasswordEncoder.java:39-57 -->
```java
	@Override
	protected String encodeNonNullPassword(String rawPassword) {
		byte[] salt = this.saltGenerator.generateKey();
		byte[] encoded = encodeAndConcatenate(rawPassword, salt);
		return String.valueOf(Hex.encode(encoded));
	}

	@Override
	protected boolean matchesNonNull(String rawPassword, String encodedPassword) {
		byte[] digested = Hex.decode(encodedPassword);
		byte[] salt = EncodingUtils.subArray(digested, 0, this.saltGenerator.getKeyLength());
		return matchesNonNull(digested, encodeAndConcatenate(rawPassword, salt));
	}

	protected abstract byte[] encodedNonNullPassword(CharSequence rawPassword, byte[] salt);

	protected byte[] encodeAndConcatenate(CharSequence rawPassword, byte[] salt) {
		return EncodingUtils.concatenate(salt, encodedNonNullPassword(rawPassword, salt));
	}
```

## 写错了谁来拦

编译器管两件事：抽象方法没写不通过，`final` 方法不能覆盖。下面这些没人拦：

- 直接实现 `PasswordEncoder` 接口：绕过基类的守门，空串、`null` 要自己判。
- 子类有强度参数却没覆盖 `upgradeEncodingNonNull`：默认 `false`，旧强度的哈希永远不换。
- 两个固定耗时措施各管各的：摘要比较固定耗时，和账号不存在时补跑一次。自己写认证流程，后一个要自己做。

## 照着写

### 规则

1. 对外的校验方法写在抽象基类里并标 `final`；`null`、空串返回 false。检查：子类里没有公开的 `matches`。
2. 业务代码依赖基类类型，不另开接口让人绕过基类。检查：登录服务的参数类型是基类。
3. 盐每次随机，强度参数写进存储串；摘要用 `MessageDigest.isEqual` 比。检查：同一密码算两次结果不同。
4. 存储串认不出、解析出错一律按不匹配，内部记原因。检查：喂乱码得到 false，不是放行也不是把异常抛给用户。
5. 升级判断：不是当前算法、或强度低于当前值就升级。检查：有参数的子类覆盖了升级判断。
6. 只在校验成功后重算，写回带条件「库里还是旧哈希」。检查：与改密码并发时，不会把旧密码写回去。
7. 账号不存在也做一次同样强度的比对。检查：两种失败的代码路径都调了 `matches`。
8. 失败对外只有一种说法；密码和哈希不进日志、不进异常消息。检查：搜日志语句的参数。

### 骨架

示意，已编译，未运行（Java 21）。

<!-- skel -->
```java
import java.security.*;
import java.security.spec.InvalidKeySpecException;
import java.util.*;
import javax.crypto.SecretKeyFactory;
import javax.crypto.spec.PBEKeySpec;
// 规则 2：只有这个基类，没有可以直接实现的接口
abstract class PasswordHasher {
    abstract String id();
    // 规则 1：守门写死
    final boolean matches(String raw, String stored) {
        if (raw == null || raw.isEmpty() || stored == null || stored.isEmpty()) return false;
        try {
            return matchesNonNull(raw, stored);
        } catch (RuntimeException e) {                   // 规则 4：认不出就是不匹配
            // 规则 8：只记算法和异常类型
            System.getLogger("auth").log(System.Logger.Level.WARNING,
                    "哈希无法校验 " + id() + " " + e.getClass().getSimpleName());
            return false;
        }
    }
    final String encode(String raw) {
        if (raw == null || raw.isEmpty()) throw new IllegalArgumentException("密码为空");
        return id() + "$" + encodeNonNull(raw);
    }
    abstract boolean matchesNonNull(String raw, String stored);
    abstract String encodeNonNull(String raw);
    abstract boolean needsUpgrade(String stored);        // 规则 5：不给默认值，子类必须回答
}
final class Pbkdf2Hasher extends PasswordHasher {
    private final int iterations;
    private final SecureRandom random = new SecureRandom();
    Pbkdf2Hasher(int iterations) { this.iterations = iterations; }
    String id() { return "pbkdf2"; }

    String encodeNonNull(String raw) {
        byte[] salt = new byte[16];
        random.nextBytes(salt);                          // 规则 3：随机盐，参数进存储串
        HexFormat hex = HexFormat.of();
        return iterations + "$" + hex.formatHex(salt) + "$" + hex.formatHex(digest(raw, salt, iterations));
    }

    boolean matchesNonNull(String raw, String stored) {
        String[] p = stored.split("\\$");                // id$次数$盐$摘要
        if (p.length != 4 || !p[0].equals(id())) return false;
        HexFormat hex = HexFormat.of();
        byte[] actual = digest(raw, hex.parseHex(p[2]), Integer.parseInt(p[1]));
        return MessageDigest.isEqual(hex.parseHex(p[3]), actual);   // 规则 3
    }

    boolean needsUpgrade(String stored) {
        // 规则 5
        String[] p = stored.split("\\$");
        return !p[0].equals(id()) || Integer.parseInt(p[1]) < iterations;
    }

    private static byte[] digest(String raw, byte[] salt, int rounds) {
        try {
            PBEKeySpec spec = new PBEKeySpec(raw.toCharArray(), salt, rounds, 256);
            return SecretKeyFactory.getInstance("PBKDF2WithHmacSHA256").generateSecret(spec).getEncoded();
        } catch (NoSuchAlgorithmException | InvalidKeySpecException e) {
            throw new IllegalStateException("算法不可用", e);
        }
    }
}

record Account(String userId, String passwordHash) {
    @Override public String toString() { return "Account[userId=" + userId + "]"; }   // 规则 8
}

interface AccountStore {
    Optional<Account> findByName(String name);
    // 规则 6：update ... set hash=:next where id=:userId and hash=:expected
    boolean replaceHash(String userId, String expected, String next);
}

final class LoginService {
    private final AccountStore accounts;
    private final PasswordHasher current;
    private final Map<String, PasswordHasher> known = new HashMap<>();
    private final String dummy;

    LoginService(AccountStore accounts, PasswordHasher current, List<PasswordHasher> legacy) {
        this.accounts = accounts;
        this.current = current;
        known.put(current.id(), current);
        for (PasswordHasher h : legacy) {
            if (known.put(h.id(), h) != null) throw new IllegalStateException("算法编号重复 " + h.id());
        }
        this.dummy = current.encode(UUID.randomUUID().toString());
    }

    Optional<String> login(String name, String raw) {
        Account a = accounts.findByName(name).orElse(null);
        // 规则 7：没这个人也算一次
        String stored = a == null || a.passwordHash() == null ? dummy : a.passwordHash();
        PasswordHasher h = known.get(prefix(stored));
        boolean usable = a != null && a.passwordHash() != null && h != null;
        if (h == null) {                                 // 规则 4：认不出的编号按不匹配
            h = current;
            stored = dummy;                              // 规则 7：照样算满一次
        }
        boolean ok = h.matches(raw, stored);
        if (!ok || !usable) return Optional.empty();     // 规则 8
        // 规则 6：成功后、手里有明文时升级
        if (h != current || current.needsUpgrade(stored)) {
            accounts.replaceHash(a.userId(), stored, current.encode(raw));
        }
        return Optional.of(a.userId());
    }

    private static String prefix(String stored) {
        return stored.substring(0, Math.max(0, stored.indexOf('$')));
    }
}

final class App {
    // 装配：当前算法一个，旧算法按需列出（这里没有）
    static LoginService wire(AccountStore accounts) {
        return new LoginService(accounts, new Pbkdf2Hasher(600_000), List.of());
    }
}
```

### 边界情况

- 空输入或 null：密码空返回失败；账号没设密码按假哈希比，仍失败。
- 重复或重入：重复登录只是重复校验；升级写回带条件，只成功一次。
- 并发：改密码与升级同时发生时，条件更新改 0 行，新密码保留。
- 失败或超时后结果不明：骨架里写回升级抛错会让本次登录失败。想让登录照常，业务里捕获并记日志，下次再升级。
- 耗时差别：旧算法比当前算法快或慢时，从响应时间能看出这个账号存在且还没升级（推断）。骨架没有处理。
- 数量或时间上限：超长密码和试错次数骨架没有处理，业务里要限长、限次。
- 长时间运行：旧算法要等用户登录才会换掉，长期不登录的账号要另行强制重置。

### 和规格卡不一样的地方

- 规格卡说实现者只交一张表、不驱动流程。这里用抽象基类达到同一目的。这里照本页：`final` 方法让守门绕不过去。
- 规格卡允许选填操作缺省走通用做法。这里升级判断不给缺省。这里照本页：缺省「不升级」会让弱哈希一直留着。
