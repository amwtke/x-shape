# 多个后端合成一个，可选能力只问会的（SearchPathLocator）

[← 返回](README.md) · [规格卡](../../../shapes/S01-ops-table.md) · 实例 [`Z06-04`](cases/Z06-04.md)，贴合；[`Z06-01`](cases/Z06-01.md)，贴合 · [直接看「照着写」](#照着写)

## 什么时候照它写

几个后端实现同一个必填接口，结果要合在一起；另有一项能力只有部分后端有。
业务例子：订单详情要汇总付款记录：网关、钱包、线下转账各出一段；只有部分后端能给出回单文件。
什么时候别用：只要第一个有结果的，改用 [按序问到有货为止](S01-multi-source-first-hit.md)；只有一个实现、只探一次能力，改用 [有能力就用](../../spring/x4/S06-optional-capability-interface.md)。

## 框架固定的流程

必填接口只有一个方法要写；带 `includeOrigin` 的重载缺省退回三参数版。

<!-- src: spring-cloud-config/spring-cloud-config-server/src/main/java/org/springframework/cloud/config/server/environment/EnvironmentRepository.java:25-33 -->
```java
public interface EnvironmentRepository {

	Environment findOne(String application, String profile, String label);

	default Environment findOne(String application, String profile, String label, boolean includeOrigin) {
		return findOne(application, profile, label);
	}

}
```

这意味着：没覆盖四参数版的后端，会**静默丢掉** `includeOrigin`。

可选能力是另一个接口，和必填接口没有继承关系。

<!-- src: spring-cloud-config/spring-cloud-config-server/src/main/java/org/springframework/cloud/config/server/environment/SearchPathLocator.java:29-31 -->
```java
public interface SearchPathLocator {

	Locations getLocations(String application, String profile, String label);
```

多后端时逐个取、按顺序累加。出错时看 `failOnError`，缺省是 `true`（整次失败）；关掉以后跳过出错的那个，只记一条日志。只有一个成员时不看这个开关，错误直接抛。

<!-- src: spring-cloud-config/spring-cloud-config-server/src/main/java/org/springframework/cloud/config/server/environment/CompositeEnvironmentRepository.java:99-116 -->
```java
			env.addAll(envRepo.getPropertySources());
			env.setVersion(envRepo.getVersion());
			env.setState(envRepo.getState());
		}
		else {
			for (EnvironmentRepository repo : environmentRepositories) {
				try {
					env.addAll(repo.findOne(application, profile, label, includeOrigin).getPropertySources());
				}
				catch (Exception e) {
					if (failOnError) {
						throw e;
					}
					else {
						log.info("Error adding environment for " + repo);
					}
				}
			}
```

查能力时逐个成员判断。成员可能套着观测包装，要剥开再看。

<!-- src: spring-cloud-config/spring-cloud-config-server/src/main/java/org/springframework/cloud/config/server/environment/SearchPathCompositeEnvironmentRepository.java:61-73 -->
```java
	@Override
	public Locations getLocations(String application, String profile, String label) {
		List<String> locations = new ArrayList<>();
		for (EnvironmentRepository repo : this.environmentRepositories) {
			try {
				if (repo instanceof SearchPathLocator searchPathLocator) {
					addForSearchPathLocators(application, profile, label, locations, searchPathLocator);
				}
				else if (repo instanceof ObservationEnvironmentRepositoryWrapper wrapper
						&& wrapper.getDelegate() instanceof SearchPathLocator searchPathLocator) {
					addForSearchPathLocators(application, profile, label, locations, searchPathLocator);
				}
			}
```

组合本身要不要带这项能力，装配时按成员的类型决定。

<!-- src: spring-cloud-config/spring-cloud-config-server/src/main/java/org/springframework/cloud/config/server/composite/OnSearchPathLocatorPresent.java:53-63 -->
```java
		boolean required = metadata.isAnnotated(ConditionalOnSearchPathLocator.class.getName());
		boolean foundSearchPathLocator = repositoryTypes.stream().anyMatch(SearchPathLocator.class::isAssignableFrom);
		if (required && !foundSearchPathLocator) {
			return ConditionOutcome.noMatch(ConditionMessage.forCondition(ConditionalOnSearchPathLocator.class)
				.notAvailable(SearchPathLocator.class.getTypeName()));
		}
		if (!required && foundSearchPathLocator) {
			return ConditionOutcome.noMatch(ConditionMessage.forCondition(ConditionalOnMissingSearchPathLocator.class)
				.available(SearchPathLocator.class.getTypeName()));
		}
		return ConditionOutcome.match();
```

## 实现者写什么

有能力的后端同时实现两个接口。S3 这一家只按桶名和标签拼出一个位置返回。

<!-- src: spring-cloud-config/spring-cloud-config-server/src/main/java/org/springframework/cloud/config/server/environment/AwsS3EnvironmentRepository.java:494-506 -->
```java
	@Override
	public Locations getLocations(String application, String profiles, String label) {
		StringBuilder baseLocation = new StringBuilder(AWS_S3_RESOURCE_SCHEME + bucketName + PATH_SEPARATOR);
		if (!StringUtils.hasText(label) && StringUtils.hasText(serverProperties.getDefaultLabel())) {
			label = serverProperties.getDefaultLabel();
		}
		// both the passed in label and the default label property could be null
		if (StringUtils.hasText(label)) {
			baseLocation.append(label);
		}

		return new Locations(application, profiles, label, null, new String[] { baseLocation.toString() });
	}
```

## 写错了谁来拦

- 必填方法没写：编译器拦。
- 有能力却没声明子接口：没人拦，静默跳过。
- 包装类只实现了必填接口：能力就看不见了。框架靠在探测处认得自己的包装类解决；你加一层新包装，它认不出（从代码看）。
- 能力按声明的静态类型判断，工厂声明得太宽就判不出（推断）。

## 照着写

### 规则

1. 基本接口单独就能完成主流程，能力另开接口。检查：全部后端都不带能力时主流程照常。
2. 包装类要让能力看得见：统一用一个解包方法，探测处只经它。检查：套两层审计后能力仍被认出。
3. 一个会的都没有，组合要明说「不提供」，不返回空结果冒充。检查：抛出或返回空的 `Optional`。
4. 出错缺省整次失败；要容忍部分失败必须显式打开。检查：缺省配置下一家抛错，调用方收到异常。
5. 容忍部分失败时，结果里列出缺了哪几家。检查：`missing` 里有出错后端的名字。
6. 结果不完整时不做扣款、结清之类的决定。检查：`missing` 非空时结清接口零调用。
7. 合并顺序由写明的序号决定，启动时查重。检查：序号相同启动失败。
8. 新增重载给缺省实现时，缺省不能悄悄丢参数：丢了会改变结果就抛异常。检查：不支持带明细的后端收到 `detail=true` 时报错。

### 骨架

示意，已编译，未运行（Java 21）。

<!-- skel -->
```java
import java.util.*;

record Entry(String source, long amountFen) {}

interface LedgerSource {
    String name();
    int order();
    List<Entry> entries(String orderId);
    // 规则 8：做不到就明说，不丢参数
    default List<Entry> entries(String orderId, boolean detail) {
        if (detail) throw new UnsupportedOperationException(name() + " 不提供明细");
        return entries(orderId);
    }
}

/** 规则 1：可选能力另开接口。 */
interface ReceiptProvider { List<String> receipts(String orderId); }

interface Wrapper { LedgerSource delegate(); }

/** 打点代码省略，只示意包装层。 */
record Audited(LedgerSource delegate) implements LedgerSource, Wrapper {
    public String name() { return delegate.name(); }
    public int order() { return delegate.order(); }
    public List<Entry> entries(String id) { return delegate.entries(id); }
    @Override public List<Entry> entries(String id, boolean detail) { return delegate.entries(id, detail); }
}

record Ledger(List<Entry> entries, List<String> missing) {
    boolean complete() { return missing.isEmpty(); }
}

final class CompositeLedger {
    private final List<LedgerSource> sources;
    private final boolean failOnError;

    CompositeLedger(List<LedgerSource> list, boolean failOnError) {
        List<LedgerSource> sorted = new ArrayList<>(list);
        sorted.sort(Comparator.comparingInt(LedgerSource::order));
        if (sorted.isEmpty()) throw new IllegalStateException("一个后端也没有");
        // 规则 7：序号唯一
        if (sorted.stream().map(LedgerSource::order).distinct().count() != sorted.size())
            throw new IllegalStateException("后端序号重复");
        this.sources = List.copyOf(sorted);
        this.failOnError = failOnError;                    // 规则 4：装配处缺省传 true
    }

    Ledger entries(String orderId) {
        List<Entry> all = new ArrayList<>();
        List<String> missing = new ArrayList<>();
        for (LedgerSource s : sources) {
            try {
                all.addAll(s.entries(orderId));
            } catch (RuntimeException e) {
                if (failOnError) throw e;                   // 规则 4
                missing.add(s.name());                      // 规则 5
                System.getLogger("ledger").log(System.Logger.Level.WARNING, "缺 " + s.name(), e);
            }
        }
        return new Ledger(List.copyOf(all), List.copyOf(missing));
    }

    // 规则 2：探测只经这里
    private static Optional<ReceiptProvider> receiptProvider(LedgerSource s) {
        while (!(s instanceof ReceiptProvider) && s instanceof Wrapper w) s = w.delegate();
        return s instanceof ReceiptProvider r ? Optional.of(r) : Optional.empty();
    }

    /** 规则 3：没有任何后端能给回单时返回 empty，和「有能力但没有回单」区分开。 */
    Optional<List<String>> receipts(String orderId) {
        List<ReceiptProvider> able = sources.stream()
                .map(CompositeLedger::receiptProvider).flatMap(Optional::stream).toList();
        if (able.isEmpty()) return Optional.empty();
        return Optional.of(able.stream().flatMap(r -> r.receipts(orderId).stream()).toList());
    }
}

interface Settlement { void settle(String orderId, long paidFen); }

final class SettleService {                                 // 调用方
    private final CompositeLedger ledger;
    private final Settlement settlement;
    SettleService(CompositeLedger ledger, Settlement settlement) { this.ledger = ledger; this.settlement = settlement; }

    void settleIfPaid(String orderId, long dueFen) {
        Ledger l = ledger.entries(Objects.requireNonNull(orderId));
        // 规则 6：缺一家就不下结论
        if (!l.complete()) throw new IllegalStateException("流水不全: " + l.missing());
        long paid = l.entries().stream().mapToLong(Entry::amountFen).sum();
        if (paid >= dueFen) settlement.settle(orderId, paid);
    }
}

final class Wiring {
    static SettleService settle(LedgerSource gateway, LedgerSource wallet, Settlement s) {
        return new SettleService(new CompositeLedger(List.of(new Audited(gateway), new Audited(wallet)), true), s);
    }
}
```

### 边界情况

- 空输入或 null：订单号为 null 抛异常；后端返回 null 会在 `addAll` 处抛，按该后端出错处理。
- 重复或重入：同一笔流水被两个后端都报时会重复累加，业务里要按流水号去重，骨架没有处理。
- 并发：清单只读；两个线程同时结清同一订单，`settle` 要按订单号幂等。
- 失败或超时后结果不明：缺省整次失败；放开后带 `missing`，结清处拒绝。取回单时一家出错直接抛。取回单是直接调里层对象，外层打点不经过。
- 上限：串行调用，总耗时是各家之和；超时设在后端客户端里。
- 长时间运行：不涉及：没有缓存。

### 和规格卡不一样的地方

- 规格卡的落地草图是按键选一个实现来调；本页是全部都问再合并。要合并时听本页。
- 规格卡把「没填」的语义写在每个扩展点上；框架这里用另一个接口表达可选能力。业务代码两种都行，但要遵守规则 3。
- 框架缺省重载静默丢参数。业务代码听规格卡的「空语义要显式」（本页规则 8）。
