# 没配密钥就给一个一用就报错的占位（TextEncryptorUtils）

[← 返回](README.md) · [规格卡](../../../shapes/S03-switchable-policy.md) · 实例 [`Z03-04`](cases/Z03-04.md)，部分 · [直接看「照着写」](#照着写)

## 什么时候照它写

用哪种实现由「配了什么」决定。有些部署根本用不到这个功能，所以没配不能让启动失败；但一旦用到，绝不能假装成功。
业务例子：订单里的收款账号要加密落库。配了密钥库用非对称，只配了口令式密钥用对称，都没配时一调就报错。
什么时候别用：没配也有一个安全的缺省可用时，照 [默认插槽](../../spring/x1/S03-default-slot.md)。这个功能人人都要用时，直接启动失败。

## 框架固定的流程

看配置决定：有密钥就建真实现，否则返回占位对象。字段永远非空，调用方不用判空。

<!-- src: spring-cloud-commons/spring-cloud-context/src/main/java/org/springframework/cloud/bootstrap/encrypt/TextEncryptorUtils.java:55-70 -->
```java
	static TextEncryptor getTextEncryptor(AbstractEnvironmentDecrypt decryptor, ConfigurableEnvironment environment) {
		Binder binder = Binder.get(environment);
		KeyProperties keyProperties = binder.bind(KeyProperties.PREFIX, KeyProperties.class)
			.orElseGet(KeyProperties::new);
		if (TextEncryptorUtils.keysConfigured(keyProperties)) {
			decryptor.setFailOnError(keyProperties.isFailOnError());
			if (ClassUtils.isPresent("org.springframework.security.crypto.encrypt.RsaSecretEncryptor", null)) {
				RsaProperties rsaProperties = binder.bind(RsaProperties.PREFIX, RsaProperties.class)
					.orElseGet(RsaProperties::new);
				return TextEncryptorUtils.createTextEncryptor(keyProperties, rsaProperties);
			}
			return new EncryptorFactory(keyProperties.getSalt()).create(keyProperties.getKey());
		}
		// no keys configured
		return new TextEncryptorUtils.FailsafeTextEncryptor();
	}
```

「配了没有」有自己的定义。写了密钥库位置时只看口令，口令没给就算没配，这时单独写的 `encrypt.key` 也不看。

<!-- src: spring-cloud-commons/spring-cloud-context/src/main/java/org/springframework/cloud/bootstrap/encrypt/TextEncryptorUtils.java:140-146 -->
```java
	public static boolean keysConfigured(KeyProperties properties) {
		if (hasProperty(properties.getKeyStore().getLocation())) {
			return hasProperty(properties.getKeyStore().getPassword());
		}

		return hasProperty(properties.getKey());
	}
```

没用密钥库时，`encrypt.key` 的内容再分三路。`ssh-rsa` 开头或带 `RSA PUBLIC KEY` 字样的公钥，在建造时就抛。

<!-- src: spring-cloud-commons/spring-cloud-context/src/main/java/org/springframework/cloud/context/encrypt/EncryptorFactory.java:38-52 -->
```java
	public TextEncryptor create(String data) {

		TextEncryptor encryptor;
		if (data.contains("RSA PRIVATE KEY")) {
			encryptor = new RsaSecretEncryptor(data.replace("\r", "\n"));
		}
		else if (data.startsWith("ssh-rsa") || data.contains("RSA PUBLIC KEY")) {
			throw new KeyFormatException();
		}
		else {
			encryptor = Encryptors.text(data, this.salt);
		}

		return encryptor;
	}
```

占位对象可以事后补上真实现；没补就一用就抛，消息里指向配置。

<!-- src: spring-cloud-commons/spring-cloud-context/src/main/java/org/springframework/cloud/bootstrap/encrypt/TextEncryptorUtils.java:196-212 -->
```java
		@Override
		public String encrypt(String text) {
			if (this.delegate != null) {
				return this.delegate.encrypt(text);
			}
			throw new UnsupportedOperationException(
					"No encryption for FailsafeTextEncryptor. Did you configure the keystore correctly?");
		}

		@Override
		public String decrypt(String encryptedText) {
			if (this.delegate != null) {
				return this.delegate.decrypt(encryptedText);
			}
			throw new UnsupportedOperationException(
					"No decryption for FailsafeTextEncryptor. Did you configure the keystore correctly?");
		}
```

启动时解密配置的地方接住异常：默认抛出。配了密钥、又关掉 `encrypt.fail-on-error` 时，解不开的值换成空串继续启动。

<!-- src: spring-cloud-commons/spring-cloud-context/src/main/java/org/springframework/cloud/bootstrap/encrypt/AbstractEnvironmentDecrypt.java:123-128 -->
```java
			}
			if (this.failOnError) {
				throw new IllegalStateException(message, e);
			}
			return "";
		}
```

## 实现者写什么

使用者只写配置：密钥库位置和口令，或 `encrypt.key`。也可以自己声明一个加密器 Bean。注意不开 bootstrap 时，启动早期解密环境的那一步只看 `encrypt.*`，不查容器里的 Bean。

## 写错了谁来拦

启动时：密钥库位置不存在（口令已给）、把上面那两种写法的公钥当密钥，都抛异常。下面这些要到用的时候才知道，或根本没人拦：

- 一个密钥都没配：第一次加解密才抛。配置里本来就有密文时，启动解密会撞上它。
- 只写了密钥库位置、漏了口令：按没配处理，报错消息只让你查密钥库配置。
- 关掉出错即失败：解不开的值变成空串，下游可能拿空口令去连接（推断）。

## 照着写

### 规则

1. 选实现只在一个函数里，依据是实际给了哪些配置；装配后不换。检查：没有第二处判断，字段是 final。
2. 什么都没配时给占位：每个方法都抛异常，消息写明缺哪个配置项。检查：不存在原样返回输入的实现。
3. 配了一半（有密钥库没口令、或反过来）启动失败，不当成没配。检查：只给一项时启动报错。
4. 两种密钥同时给、或给了不能用的密钥（公钥、长度不对），启动失败。检查：各造一次。
5. 启动时已经存在要解的密文，就在启动时解一遍；解不开启动失败，不换成空串。检查：占位加一条密文，启动报错。
6. 启动记一行用了哪种，不打印密钥和口令；占位时用警告级别。检查：日志里搜不到密钥。
7. 所有要加解密的地方拿同一个实例。检查：实现类只在装配函数里 `new`。

### 骨架

示意，已编译，未运行（Java 21）。

<!-- skel -->
```java
import java.nio.charset.StandardCharsets;
import java.security.GeneralSecurityException;
import java.security.Key;
import java.security.KeyPair;
import java.security.SecureRandom;
import java.security.spec.AlgorithmParameterSpec;
import java.util.*;
import javax.crypto.Cipher;
import javax.crypto.spec.GCMParameterSpec;
import javax.crypto.spec.SecretKeySpec;

interface FieldCipher { String encrypt(String plain); String decrypt(String sealed); }

// 规则 2：占位实现，一用就抛
final class UnconfiguredCipher implements FieldCipher {
    public String encrypt(String plain) { throw missing(); }
    public String decrypt(String sealed) { throw missing(); }
    private static IllegalStateException missing() {
        return new IllegalStateException("没有配置密钥：请设 crypto.key，或 crypto.keystore 加 crypto.keystore-password");
    }
}

final class Jce {
    static byte[] run(String algorithm, int mode, Key key, AlgorithmParameterSpec spec, byte[] data) {
        try {
            Cipher c = Cipher.getInstance(algorithm);
            c.init(mode, key, spec);
            return c.doFinal(data);
        } catch (GeneralSecurityException e) {
            throw new IllegalStateException("加解密失败", e);
        }
    }
}

final class AesCipher implements FieldCipher {
    private final SecretKeySpec key;
    AesCipher(byte[] raw) {
        // 规则 4：长度不对在装配时就拒绝
        if (raw.length != 32) throw new IllegalStateException("crypto.key 必须是 32 字节的 Base64");
        key = new SecretKeySpec(raw, "AES");
    }
    public String encrypt(String plain) {
        byte[] iv = new byte[12];
        new SecureRandom().nextBytes(iv);
        byte[] body = Jce.run("AES/GCM/NoPadding", Cipher.ENCRYPT_MODE, key, new GCMParameterSpec(128, iv),
                plain.getBytes(StandardCharsets.UTF_8));
        byte[] out = Arrays.copyOf(iv, iv.length + body.length);
        System.arraycopy(body, 0, out, iv.length, body.length);
        return Base64.getEncoder().encodeToString(out);
    }
    public String decrypt(String sealed) {
        byte[] in = Base64.getDecoder().decode(sealed);
        byte[] plain = Jce.run("AES/GCM/NoPadding", Cipher.DECRYPT_MODE, key,
                new GCMParameterSpec(128, Arrays.copyOf(in, 12)), Arrays.copyOfRange(in, 12, in.length));
        return new String(plain, StandardCharsets.UTF_8);
    }
}

final class RsaCipher implements FieldCipher {
    private static final String ALG = "RSA/ECB/OAEPWithSHA-256AndMGF1Padding";
    private final KeyPair pair;
    RsaCipher(KeyPair pair) { this.pair = Objects.requireNonNull(pair); }
    public String encrypt(String plain) {
        return Base64.getEncoder().encodeToString(Jce.run(ALG, Cipher.ENCRYPT_MODE, pair.getPublic(), null,
                plain.getBytes(StandardCharsets.UTF_8)));
    }
    public String decrypt(String sealed) {
        return new String(Jce.run(ALG, Cipher.DECRYPT_MODE, pair.getPrivate(), null,
                Base64.getDecoder().decode(sealed)), StandardCharsets.UTF_8);
    }
}
interface KeyStores { KeyPair load(String location, char[] password); }   // 打不开就抛

final class Ciphers {
    private static final System.Logger LOG = System.getLogger("crypto");

    // 规则 1、规则 7：唯一建实现的地方
    static FieldCipher choose(Map<String, String> config, KeyStores stores) {
        String key = text(config, "crypto.key");
        String store = text(config, "crypto.keystore");
        String password = text(config, "crypto.keystore-password");
        // 规则 3：配了一半不算没配
        if ((store == null) != (password == null)) {
            throw new IllegalStateException("crypto.keystore 和 crypto.keystore-password 必须成对");
        }
        // 规则 4：两种都给不猜
        if (store != null && key != null) throw new IllegalStateException("crypto.key 和 crypto.keystore 只能给一种");
        FieldCipher chosen = store != null ? new RsaCipher(stores.load(store, password.toCharArray()))
                : key != null ? new AesCipher(Base64.getDecoder().decode(key))
                : new UnconfiguredCipher();
        // 规则 6：只打类名
        LOG.log(chosen instanceof UnconfiguredCipher ? System.Logger.Level.WARNING : System.Logger.Level.INFO,
                "加密实现 " + chosen.getClass().getSimpleName());
        return chosen;
    }
    private static String text(Map<String, String> c, String name) {
        return c.get(name) == null || c.get(name).isBlank() ? null : c.get(name).strip();
    }
}
record PayoutAccount(String orderNo, String sealedAccount) {}
interface PayoutStore { void save(PayoutAccount account); }

final class PayoutService {
    private final FieldCipher cipher; private final PayoutStore store;
    PayoutService(FieldCipher cipher, PayoutStore store) { this.cipher = cipher; this.store = store; }

    void register(String orderNo, String accountNo) {
        String sealed = cipher.encrypt(accountNo);        // 先加密，抛了就什么都不写
        store.save(new PayoutAccount(orderNo, sealed));
    }
}
final class App {
    static PayoutService wire(Map<String, String> config, KeyStores stores, PayoutStore store) {
        FieldCipher cipher = Ciphers.choose(config, stores);
        // 规则 5：启动时就有的密文当场解一遍，异常直接冲出启动流程
        String bankSecret = config.get("bank.secret.sealed");
        if (bankSecret != null) cipher.decrypt(bankSecret);
        return new PayoutService(cipher, store);
    }
}
```

### 边界情况

- 空输入或 null：空白配置当没给；账号为 null 时加密直接抛空指针，什么都不写。
- 重复或重入：同一账号每次加密结果不同，不能拿密文当查重键。
- 并发：`Cipher` 每次现取，实现对象可以共享。
- 失败或超时后结果不明：本地计算，没有超时；加密抛错时不落库。
- 数量或时间上限：RSA 只能加密很短的内容（账号够用，长文本要混合加密，骨架没有处理）。
- 长时间运行：换密钥要重启。旧密文用旧密钥解，轮换和密钥版本号骨架没有处理，业务里要自己带版本号。

### 和规格卡不一样的地方

- 本页是规格卡「启动时挑定」那一档，照 R14、硬规则 9：挑选只写在 `choose` 一处，两种密钥都给或只给一半启动失败；一个都没给时放占位实现，算「功能不启用」（能启动，一用就抛）；定了以后只读。照本页：有些部署用不到加密，不该因此起不来；需求要在线换密钥或换实现时听规格卡。
- 规格卡硬规则 10 要求启动时记下选了谁、为什么。骨架只记类名，没写依据哪个配置项。听规格卡：补上配置项名，不打印值。
- 规格卡 R13 要求每个实现接入前过同一套契约测试，本页没写。听规格卡：两个能干活的实现用同一组明文做加密再解密的测试，占位实现测它一定抛错。
