# 按来源类型找处理方，必须恰好一个（ConfigDataLoaders）

[← 返回](README.md) · [规格卡](../../../shapes/S02-registry-match-table.md) · 实例 [`Z02-04`](cases/Z02-04.md)、[`Z07-01`](cases/Z07-01.md)，贴合 · [直接看「照着写」](#照着写)

## 什么时候照它写

手里是一个对象（不是一个现成的编码），要看它是什么类型、什么内容才知道归谁；归两家或没人要都是配置错误。
业务例子：对账系统收到账单文件或接口报文，各有解析器；一张账单同时抽出「汇总」「手续费」等几种结果，同一种不许两家都给。
什么时候别用：键是一个明确的值、能在启动时查出重复时，改用 [键重复即拒绝](../../spring/x1/S02-sub-protocol-handler.md)。本页是**查的时候才判断**：能不能认要看对象内容，启动时查不出两家重叠。

## 框架固定的流程

逐个先按声明的资源类型筛，再问 `isLoadable`。第二个认领者一出现就抛错并带两家类名，后面的不再问；全部问完没人认也抛错。

<!-- src: core/spring-boot/src/main/java/org/springframework/boot/context/config/ConfigDataLoaders.java:93-109 -->
```java
	private <R extends ConfigDataResource> ConfigDataLoader<R> getLoader(ConfigDataLoaderContext context, R resource) {
		ConfigDataLoader<R> result = null;
		for (int i = 0; i < this.loaders.size(); i++) {
			ConfigDataLoader<R> candidate = this.loaders.get(i);
			if (this.resourceTypes.get(i).isInstance(resource)) {
				if (candidate.isLoadable(context, resource)) {
					if (result != null) {
						throw new IllegalStateException("Multiple loaders found for resource '" + resource + "' ["
								+ candidate.getClass().getName() + "," + result.getClass().getName() + "]");
					}
					result = candidate;
				}
			}
		}
		Assert.state(result != null, () -> "No loader found for resource '" + resource + "'");
		return result;
	}
```

另一处同样的思路：一个来源可以有多家，各出一种连接信息，同一种出现两份就抛错。

<!-- src: core/spring-boot-autoconfigure/src/main/java/org/springframework/boot/autoconfigure/service/connection/ConnectionDetailsFactories.java:75-88 -->
```java
		for (Registration<S, ?> registration : registrations) {
			ConnectionDetails connectionDetails = registration.factory().getConnectionDetails(source);
			if (connectionDetails != null) {
				Class<?> connectionDetailsType = registration.connectionDetailsType();
				ConnectionDetails previous = result.put(connectionDetailsType, connectionDetails);
				Assert.state(previous == null, () -> "Duplicate connection details supplied for %s"
					.formatted(connectionDetailsType.getName()));
			}
		}
		if (required && result.isEmpty()) {
			throw new ConnectionDetailsNotFoundException(source);
		}
		return Map.copyOf(result);
	}
```

候选按来源类型可赋值筛出；要求必须有而一家都没有时抛错。

<!-- src: core/spring-boot-autoconfigure/src/main/java/org/springframework/boot/autoconfigure/service/connection/ConnectionDetailsFactories.java:94-103 -->
```java
		for (Registration<?, ?> candidate : this.registrations) {
			if (candidate.sourceType().isAssignableFrom(sourceType)) {
				result.add((Registration<S, ?>) candidate);
			}
		}
		if (required && result.isEmpty()) {
			throw new ConnectionDetailsFactoryNotFoundException(source);
		}
		result.sort(Comparator.comparing(Registration::factory, AnnotationAwareOrderComparator.INSTANCE));
		return List.copyOf(result);
```

## 实现者写什么

不另写键：来源类型和产出类型从实现类的泛型参数读出。

<!-- src: core/spring-boot-autoconfigure/src/main/java/org/springframework/boot/autoconfigure/service/connection/ConnectionDetailsFactories.java:119-127 -->
```java
		private static <S, D extends ConnectionDetails> @Nullable Registration<S, D> get(
				ConnectionDetailsFactory<S, D> factory) {
			ResolvableType type = ResolvableType.forClass(ConnectionDetailsFactory.class, factory.getClass());
			@Nullable Class<?>[] generics = type.resolveGenerics();
			Class<S> sourceType = (Class<S>) generics[0];
			Class<D> connectionDetailsType = (Class<D>) generics[1];
			return (sourceType != null && connectionDetailsType != null)
					? new Registration<>(sourceType, connectionDetailsType, factory) : null;
		}
```

还可以用 `isLoadable` 再看一眼内容，缺省是认。

<!-- src: core/spring-boot/src/main/java/org/springframework/boot/context/config/ConfigDataLoader.java:43-45 -->
```java
	default boolean isLoadable(ConfigDataLoaderContext context, R resource) {
		return true;
	}
```

## 写错了谁来拦

- 零个或两个以上加载器认领：读到那个资源时抛错。
- **父类型、子类型各登记一家**：子类对象两家都算对得上，按重复处理，不会挑更具体的那个。
- **泛型读不出的连接信息工厂**：静默丢弃，不报错。
- **工厂类加载或构造失败**：只记 TRACE 日志（默认看不到），后面当它不存在。
- **Testcontainers 一侧的工厂基类**：认领时缺类（`NoClassDefFoundError`）直接吞掉，当作不认。
- **一个工厂抛错**：没有 `catch`，整次查找失败，排在后面的不跑。
- **工厂返回空**：跳过。不要求必须有结果时（Docker Compose 一侧），一个都没认领也只是静默不生效。
- 重复结果的报错只说是哪种信息，没说是哪两家；自己写时两家都要带上。

## 照着写

### 规则

1. 全部候选问完再下结论，不取第一个。检查：两家都认时得到报错，和登记顺序无关。
2. 零个认领报错，带来源类型和已登记清单；两个以上报错，带所有认领者名字。检查：两条异常里都能看到名字。
3. 来源类型由实现显式声明 `type()`，不靠反射猜；启动时打出登记了谁、管哪种类型，解析器名字重复启动失败。检查：同名两个解析器起不来。
4. `accepts`、`parse`、抽取抛错时带上是哪一家继续抛（缺类这类链接错误也一样），不当成「不认」。检查：让 `accepts` 抛错，结果不是「换别家处理」。
5. 同一种结果两家都给就报错，报错带两家名字和种类。检查：两个手续费抽取器同时给值时失败。
6. 要求必有的结果种类缺了就报错。检查：拿掉汇总抽取器，导入失败并指出缺哪种。
7. 解析和抽取只算不写；全部通过后一次性落库，并按账单号去重。检查：任何一步报错后库里没有新记录。
8. 启动时核对每个应支持的来源类型至少有一家。检查：删掉报文解析器，启动失败。

### 骨架

示意，已编译；主路径、失败路径另写测试跑过（Java 21）。

<!-- skel -->
```java
import java.util.*;

interface Inbound { String batchNo(); }
record BankFile(String batchNo, List<String> lines) implements Inbound {}
record ApiPayload(String batchNo, String json) implements Inbound {}

record Bill(String batchNo, List<Long> amountsFen) {}
enum Kind { TOTAL, FEE }
record Extract(Kind kind, long amountFen) {}

interface Parser<S extends Inbound> {
    String name();
    Class<S> type();                                              // 规则 3：类型写明
    default boolean accepts(S source) { return true; }
    Bill parse(S source);
}

interface Extractor {
    String name();
    Optional<Extract> extract(Bill bill);                         // 空表示这张账单里没有这种
}

final class HandlerFailed extends RuntimeException {
    HandlerFailed(String who, Throwable cause) { super("处理方 " + who + " 出错", cause); }
}

final class Parsers {
    private final List<Parser<?>> parsers;

    Parsers(List<Parser<?>> list, Set<Class<? extends Inbound>> supported) {
        // 规则 3：重名启动失败，并打出清单
        Set<String> names = new HashSet<>();
        for (Parser<?> p : list) {
            if (!names.add(p.name())) throw new IllegalStateException("解析器重名 " + p.name());
            System.getLogger("bill").log(System.Logger.Level.INFO, p.name() + " 管 " + p.type().getSimpleName());
        }
        // 规则 8
        for (Class<?> need : supported)
            if (list.stream().noneMatch(p -> p.type().isAssignableFrom(need)))
                throw new IllegalStateException("没有解析器管 " + need.getSimpleName());
        this.parsers = List.copyOf(list);
    }

    Bill parse(Inbound source) {
        List<Parser<?>> claimed = new ArrayList<>();
        // 规则 1：问完所有家
        for (Parser<?> p : parsers)
            if (p.type().isInstance(source) && ask(p, source)) claimed.add(p);
        // 规则 2
        if (claimed.size() != 1)
            throw new IllegalStateException((claimed.isEmpty() ? "没有解析器认领 " : "多个解析器认领 ")
                    + source.getClass().getSimpleName() + " 批次 " + source.batchNo() + "："
                    + (claimed.isEmpty() ? "已登记 " + names(parsers) : names(claimed)));
        return run(claimed.get(0), source);
    }

    private static <S extends Inbound> boolean ask(Parser<S> p, Inbound source) {
        try {
            return p.accepts(p.type().cast(source));
        } catch (RuntimeException | LinkageError e) {
            throw new HandlerFailed(p.name(), e);                 // 规则 4：抛错不等于不认
        }
    }

    private static <S extends Inbound> Bill run(Parser<S> p, Inbound source) {
        try {
            return p.parse(p.type().cast(source));
        } catch (RuntimeException | LinkageError e) {
            throw new HandlerFailed(p.name(), e);                 // 规则 4
        }
    }

    private static List<String> names(List<Parser<?>> ps) { return ps.stream().map(Parser::name).toList(); }
}

final class Extractors {
    static Map<Kind, Long> collect(List<Extractor> extractors, Bill bill, Set<Kind> required) {
        Map<Kind, Long> result = new EnumMap<>(Kind.class);
        Map<Kind, String> from = new EnumMap<>(Kind.class);
        for (Extractor x : extractors) {
            Optional<Extract> out;
            try {
                out = x.extract(bill);
            } catch (RuntimeException | LinkageError e) {
                throw new HandlerFailed(x.name(), e);             // 规则 4
            }
            out.ifPresent(e -> {
                // 规则 5：一步放入并发现重复
                String first = from.putIfAbsent(e.kind(), x.name());
                if (first != null)
                    throw new IllegalStateException("结果 " + e.kind() + " 重复：" + first + " 和 " + x.name());
                result.put(e.kind(), e.amountFen());
            });
        }
        // 规则 6
        for (Kind k : required)
            if (!result.containsKey(k)) throw new IllegalStateException("缺结果 " + k + " 批次 " + bill.batchNo());
        return result;
    }
}

interface Ledger {
    boolean insertIfAbsent(String batchNo, Map<Kind, Long> figures);   // 批次号唯一
}

final class ImportBill {
    private final Parsers parsers;
    private final List<Extractor> extractors;
    private final Ledger ledger;
    ImportBill(Parsers parsers, List<Extractor> extractors, Ledger ledger) {
        this.parsers = parsers;
        this.extractors = extractors;
        this.ledger = ledger;
    }

    /** 返回 false 表示这个批次早已导入。 */
    boolean importOne(Inbound source) {
        Bill bill = parsers.parse(source);
        Map<Kind, Long> figures = Extractors.collect(extractors, bill, Set.of(Kind.TOTAL));
        // 规则 7：前面只算不写，最后一步落库并去重
        return ledger.insertIfAbsent(bill.batchNo(), figures);
    }
}

final class CsvParser implements Parser<BankFile> {
    public String name() { return "csv"; }
    public Class<BankFile> type() { return BankFile.class; }
    public Bill parse(BankFile f) { return new Bill(f.batchNo(), f.lines().stream().map(Long::parseLong).toList()); }
}

final class JsonParser implements Parser<ApiPayload> {
    public String name() { return "json"; }
    public Class<ApiPayload> type() { return ApiPayload.class; }
    public Bill parse(ApiPayload p) { return new Bill(p.batchNo(), List.of(Long.parseLong(p.json().strip()))); }
}

final class TotalExtractor implements Extractor {
    public String name() { return "total"; }
    public Optional<Extract> extract(Bill b) {
        return Optional.of(new Extract(Kind.TOTAL, b.amountsFen().stream().mapToLong(Long::longValue).sum()));
    }
}

final class Wiring {
    static ImportBill importBill(Ledger ledger) {
        Parsers parsers = new Parsers(List.of(new CsvParser(), new JsonParser()),
                Set.of(BankFile.class, ApiPayload.class));
        return new ImportBill(parsers, List.of(new TotalExtractor()), ledger);
    }
}
```

### 边界情况

- 空输入或 null：来源为 null 直接空指针，入口处业务自己校验；没有抽取器时必有结果缺失，报错。
- 重复导入：靠批次号唯一键，第二次返回 false。
- 并发：清单建好只读；两个线程导同一批次，由 `insertIfAbsent` 决出一个。
- 失败：任何一家抛错整张账单不落库，修好后重导。要「一张坏账单不挡后面的」，由调用循环逐张接住并记录。
- 数量或时间上限：处理方是本地计算，没有超时；要调外部服务的话不该放进 `accepts`。
- 长时间运行：运行中不能加处理方。
- 父子类型：管父类型的解析器和管子类型的同时认领子类对象，按多个认领报错。
- 重叠的认领：启动查不出来。上线前拿每种真实样本各跑一遍，作为测试。

### 和规格卡不一样的地方

- 规格卡要求键重复在注册时拒绝。这里认不认看对象内容，只能查的时候判断。能用编码当键就听规格卡，用前一页的写法。
- 规格卡要求未命中显式处理，本页照办（规则 2、6），比框架的「可以静默不生效」严。业务代码听规格卡。
- 框架从泛型读类型、读不出就丢掉。业务代码听本页：显式声明（规则 3）。
