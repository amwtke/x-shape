# 源头换了新值，推给登记过的使用方（DefaultSslBundleRegistry）

[← 返回](README.md) · [规格卡](../../../shapes/S39-invalidate-on-change.md) · 实例 [`Z05-01`](cases/Z05-01.md)、[`Z17-10`](cases/Z17-10.md)、[`Z19-13`](cases/Z19-13.md)，部分 · [直接看「照着写」](#照着写)

## 什么时候照它写

**先问需不需要推送。** 使用方每次用的时候现取当前那份就够的（费率表、额度、对照表），不要推送，也不要让各模块自己存一份，照[整张换新](../../own/x6/S11-swap-whole-table.md)。只有手里拿着按旧值造出来的长期对象时才照本页。

源头只有一个换值的入口。使用方手里拿着按旧值造好的东西（连接器、客户端、指标），只告诉它「变了」不够，要把新值交给它当场换上。

业务例子：支付渠道换签名密钥，下单客户端和对账客户端都要换成新的，不重启。

别用的时候：使用方只是留了一份查询结果，删掉下次再取就行，照 [读时加载、改时作废](../../spring/x17/S38-load-and-evict.md)。改的人找不全使用方，照 [隔一阵看版本](../../spring/x17/S40-message-reload.md)。

## 框架固定的流程

按名字登记一份值，重名即拒。登记成功后通知「有新名字」的订阅者：

<!-- src: core/spring-boot/src/main/java/org/springframework/boot/ssl/DefaultSslBundleRegistry.java:47-54 -->
```java
	@Override
	public void registerBundle(String name, SslBundle bundle) {
		Assert.notNull(name, "'name' must not be null");
		Assert.notNull(bundle, "'bundle' must not be null");
		RegisteredSslBundle previous = this.registeredBundles.putIfAbsent(name, new RegisteredSslBundle(name, bundle));
		Assert.state(previous == null, () -> "Cannot replace existing SSL bundle '%s'".formatted(name));
		this.registerHandlers.forEach((handler) -> handler.accept(name, bundle));
	}
```

换值时先换掉引用，再按登记顺序把新值推给每个回调：

<!-- src: core/spring-boot/src/main/java/org/springframework/boot/ssl/DefaultSslBundleRegistry.java:105-114 -->
```java
		void update(SslBundle updatedBundle) {
			Assert.notNull(updatedBundle, "'updatedBundle' must not be null");
			this.bundle = updatedBundle;
			if (this.updateHandlers.isEmpty()) {
				logger.warn(LogMessage.format(
						"SSL bundle '%s' has been updated but may be in use by a technology that doesn't support SSL reloading",
						this.name));
			}
			this.updateHandlers.forEach((handler) -> handler.accept(updatedBundle));
		}
```

- 没有任何更新回调时记一条告警。换了没人用，要有人知道。
- 回调按登记的先后逐个调，抛出的异常交给换值的人。自己写时每个回调单独隔离，全部调完再报没换成的名单。
- 登记方法只收以后的变化，当前值要自己另取。自己写时不要照抄成两步。
- 没有注销方法。

## 实现者写什么

按新值重建派生物。指标这一家，登记时挂回调，回调里按最新内容整批覆盖：

<!-- src: module/spring-boot-micrometer-metrics/src/main/java/org/springframework/boot/micrometer/metrics/autoconfigure/ssl/SslMeterBinder.java:62-80 -->
```java
	SslMeterBinder(SslInfo sslInfo, SslBundles sslBundles, Clock clock) {
		this.clock = clock;
		this.sslInfo = sslInfo;
		sslBundles.addBundleRegisterHandler((bundleName, ignored) -> {
			onBundleChange(bundleName);
			sslBundles.addBundleUpdateHandler(bundleName, (ignoredBundle) -> onBundleChange(bundleName));
		});
		for (String bundleName : sslBundles.getBundleNames()) {
			sslBundles.addBundleUpdateHandler(bundleName, (ignored) -> onBundleChange(bundleName));
		}
	}

	private void onBundleChange(String bundleName) {
		BundleInfo bundle = this.sslInfo.getBundle(bundleName);
		this.bundleMetrics.updateBundle(bundle);
		for (MeterRegistry meterRegistry : this.boundMeterRegistries) {
			createOrUpdateBundleMetrics(meterRegistry, bundle);
		}
	}
```

连接器这一家，用新值改同一台主机的配置再覆盖添加。它是就地改在用对象；自己写时先造好新的再换引用：

<!-- src: module/spring-boot-tomcat/src/main/java/org/springframework/boot/tomcat/SslConnectorCustomizer.java:56-61 -->
```java
	public void update(@Nullable String serverName, SslBundle updatedSslBundle) {
		AbstractHttp11Protocol<?> protocol = (AbstractHttp11Protocol<?>) this.connector.getProtocolHandler();
		String hostName = (serverName != null) ? serverName : protocol.getDefaultSSLHostConfigName();
		this.logger.debug("SSL Bundle for host " + hostName + " has been updated, reloading SSL configuration");
		configureSslHostConfig(protocol, hostName, updatedSslBundle);
	}
```

## 写错了谁来拦

按不存在的名字登记回调或换值，当场抛异常；重名登记也抛。回调抛错时，换值的人能收到异常。文件监视器触发换值时，异常只记进日志：

<!-- src: core/spring-boot-autoconfigure/src/main/java/org/springframework/boot/autoconfigure/ssl/FileWatcher.java:220-227 -->
```java
		private void runSafely(Runnable action) {
			try {
				action.run();
			}
			catch (Throwable ex) {
				logger.error("Unexpected SSL reload error", ex);
			}
		}
```

自己写时还要补两样：新值先校验再发布；哪些使用方没换成，返回一份名单。

## 照着写

### 规则

1. 新值先校验，通不过就不发布，旧值继续用，错误报给发起方。检查：发一个长度不够的密钥，发起方收到异常，使用方还是旧的。
2. 同一份源头的发布串行进行，版本号递增。检查：并发发两次，每个使用方最后拿到的是版本号大的那个。
3. 每个使用方单独隔离，全部调完，返回没换成的名单。检查：第一个抛错，第二个仍换成，返回值里有第一个。
4. 登记时当场交当前值，和发布用同一把锁。检查：登记与发布并发，使用方最后拿到最新值。
5. 登记返回注销句柄；注销返回后不再被调。检查：注销后再发布，不被调用。
6. 使用方先用新值造好自己的东西，成功了才换引用。检查：造失败时，老客户端还能用。
7. 回调里不许再发布、登记或注销。检查：回调里发布会抛异常。
8. 发起方看得到结果：拿锁有总期限，没有使用方要告警，异常信息不带密钥。检查：`toString` 和日志里没有密钥。

### 骨架

示意，已编译，已运行主路径和一条失败路径（Java 21）。

<!-- skel -->
```java
import java.util.*;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.locks.ReentrantLock;
import java.util.function.Consumer;
import java.util.function.Predicate;

record SigningKey(String keyId, String secret) {
    @Override public String toString() { return "SigningKey[" + keyId + "]"; }   // 规则 8
}
record Failure(String consumer, String errorType) {}
interface Registration extends AutoCloseable { @Override void close(); }

final class Published<T> {
    private static final class Entry<T> {                // 按对象身份注销：同名同回调登记两次也是两条
        final String name;
        final Consumer<T> apply;
        Entry(String name, Consumer<T> apply) { this.name = name; this.apply = apply; }
    }
    private final ReentrantLock lock = new ReentrantLock();
    private final List<Entry<T>> consumers = new ArrayList<>();
    private final Predicate<T> valid;
    private T current;
    private long version;

    Published(T initial, Predicate<T> valid) {
        if (!valid.test(initial)) throw new IllegalStateException("初始值不合格");
        this.valid = valid;
        this.current = initial;
    }

    private void acquire() {
        if (lock.isHeldByCurrentThread()) throw new IllegalStateException("回调里不许再发布或登记");   // 规则 7
        try {
            if (!lock.tryLock(10, TimeUnit.SECONDS)) throw new IllegalStateException("上一次发布超过 10 秒没结束");   // 规则 8
        } catch (InterruptedException ex) {
            Thread.currentThread().interrupt();
            throw new IllegalStateException("等待发布时被中断");
        }
    }

    Registration subscribe(String name, Consumer<T> apply) {
        acquire();                                       // 规则 2、规则 4：和发布互斥
        try {
            apply.accept(current);                       // 规则 4：当场交当前值；抛错就不登记
            Entry<T> entry = new Entry<>(name, apply);
            consumers.add(entry);
            return () -> {                               // 规则 5：拿到锁时没有发布在跑
                acquire();
                try { consumers.remove(entry); } finally { lock.unlock(); }
            };
        } finally {
            lock.unlock();
        }
    }

    List<Failure> publish(T next) {
        if (!valid.test(next)) throw new IllegalArgumentException("新值校验不过，保留旧值");   // 规则 1
        acquire();                                       // 规则 2
        try {
            current = next;
            long v = ++version;
            if (consumers.isEmpty()) System.getLogger("publish").log(System.Logger.Level.WARNING, "换了第 " + v + " 版，没有使用方");   // 规则 8
            List<Failure> failed = new ArrayList<>();
            for (Entry<T> c : consumers) {               // 规则 3
                try { c.apply.accept(next); }
                catch (RuntimeException | Error ex) { failed.add(new Failure(c.name, ex.getClass().getSimpleName())); }
            }
            return failed;
        } finally {
            lock.unlock();
        }
    }
}

/** 使用方：下单客户端。 */
final class PayClient {
    private record Signer(String keyId, byte[] secret) {}
    private volatile Signer signer;

    void apply(SigningKey key) {
        Signer built = new Signer(key.keyId(), key.secret().getBytes(java.nio.charset.StandardCharsets.UTF_8));   // 规则 6：先造好
        signer = built;                                  // 规则 6：成功才换引用
    }
    String sign(String order) { Signer s = signer; return s.keyId() + ":" + Objects.hash(order, Arrays.hashCode(s.secret())); }
}

/** 装配和调用方。 */
final class ChannelKeys {
    final PayClient pay = new PayClient();
    private final Published<SigningKey> keys;
    private final List<Registration> registrations = new ArrayList<>();

    ChannelKeys(SigningKey initial) {
        keys = new Published<>(initial, k -> k != null && k.keyId() != null && !k.keyId().isBlank()
                && k.secret() != null && k.secret().length() >= 16);
        registrations.add(keys.subscribe("下单客户端", pay::apply));
    }

    void rotate(SigningKey next) {                       // 后台「更换密钥」按钮
        List<Failure> failed = keys.publish(next);
        if (!failed.isEmpty()) throw new IllegalStateException("这些使用方没换成：" + failed);
    }
    void shutdown() { registrations.forEach(Registration::close); }
}
```

### 边界情况

- 空输入或 null：初始值和新值过校验函数，null 要在函数里判掉。
- 重复或重入：同一个值再发一次，使用方各换一次，无害。回调里再发布直接报错。
- 并发：发布、登记、注销共用一把锁。回调慢，三者都等。
- 两次发布交错：所有使用方最后一致，但以后拿到锁的那次为准，不一定是后签发的那个值。值本身有先后（序号、签发时间）的，骨架没有处理，要在锁里比一下，旧的拒掉。
- 失败或超时：没换成的使用方还挂着，拿的是旧值。处理办法是再发一次同一个值，或人工介入。回调本身卡死骨架没有处理，回调里的远程调用要自带超时。
- 数量或时间上限：使用方数量由装配决定；等锁最多 10 秒。
- 长时间运行：不用的使用方要注销，否则一直被引用。
- 多实例：只管本进程。别的实例要各自收到变更。

### 和规格卡不一样的地方

- 规格卡要求回调只作废、不重建。这里把新值推过去当场换。使用方手里是长期持有的对象、下一次用不会经过缓存入口时，听本页；只是缓存结果时，听规格卡。
- 回调异常听规格卡：逐个隔离，一个失败不影响下一个。
- 框架没有注销。听规格卡，给注销句柄。
