# 个别对象要特殊处理，例外写在哪（JarFileArchive、compose 标签）

[← 返回](README.md) · [规格卡](../../../shapes/S05-quirk-table.md) · 实例 [`Z10-03`](cases/Z10-03.md)、[`Z07-10`](cases/Z07-10.md)、[`Z02-09`](cases/Z02-09.md)、[`Z09-14`](cases/Z09-14.md)、[`Z12-04`](cases/Z12-04.md)、[`Z20-09`](cases/Z20-09.md)，部分；[`Z24-13`](cases/Z24-13.md)，贴合 · [直接看「照着写」](#照着写)

和相邻两页的区别：[一个总缺省，逐项覆盖](S05-default-plus-override.md) 讲一批开关、取值怎么叠层；[按异常类型反着回滚](../../spring/x3/S05-rollback-rules.md) 讲沿父类找最近的一行。本页的对象是**点名的个体**，不分层，不沿父类找。

## 什么时候照它写

大多数对象一样，个别要特殊处理。业务例子：对账时个别商户金额单位是分，个别不参与对账，个别不自动出款，个别要人工复核。
什么时候别用：例外是一批开关加总缺省，用上面那页；判断要看金额、时间等随请求变的量，用规则表（[构形页](../../../shapes/X03-table-driven.md) 的 S23）；例外要换整套实现，见 [X01](../x1/README.md)。

例外写在哪，看谁知道这件事：

- **对象自己知道的事实**（我的金额是分、我这个包要解开）：记号挂在对象上，由提供方写。
- **别人对它做的决定**（风控要复核、财务停自动出款），或提供方改不了：集中写一张按名字查的表，每行带理由。

## 框架固定的流程

记号在固定的一个点上读。嵌套 jar 只在生成地址时看一眼条目注释，别处不问它是谁：

<!-- src: loader/spring-boot-loader/src/main/java/org/springframework/boot/loader/launch/JarFileArchive.java:82-91 -->
```java
private URL getNestedJarUrl(JarArchiveEntry archiveEntry) {
	try {
		JarEntry jarEntry = archiveEntry.jarEntry();
		String comment = jarEntry.getComment();
		if (comment != null && comment.startsWith(UNPACK_MARKER)) {
			return getUnpackedNestedJarUrl(jarEntry);
		}
		return JarUrl.create(this.file, jarEntry);
	}
	catch (IOException ex) {
```

几个记号同时有时，次序由流程的先后定死。compose 服务先按「忽略」整个剔除，剩下的才做就绪检查，检查里再看「跳过」：

<!-- src: core/spring-boot-docker-compose/src/main/java/org/springframework/boot/docker/compose/lifecycle/DockerComposeLifecycleManager.java:137-142 -->
```java
}
List<RunningService> relevantServices = new ArrayList<>(runningServices);
relevantServices.removeIf(this::isIgnored);
if (wait == Wait.ALWAYS || wait == null) {
	this.serviceReadinessChecks.waitUntilReady(relevantServices);
}
```

<!-- src: core/spring-boot-docker-compose/src/main/java/org/springframework/boot/docker/compose/lifecycle/ServiceReadinessChecks.java:80-84 -->
```java
for (RunningService service : runningServices) {
	if (isDisabled(service)) {
		continue;
	}
	logger.trace(LogMessage.format("Checking readiness of service '%s'", service));
```

所以同时标了忽略和跳过检查的服务，只有忽略起作用。命令行工具的异常记号也一样：`RETHROW` 最先看，看中就抛走，其余记号不再看（[`Z09-14`](cases/Z09-14.md)）。

集中的表是另一种：按名字取，取不到用默认。按域名挑证书就是这样：

<!-- src: module/spring-boot-reactor-netty/src/main/java/org/springframework/boot/reactor/netty/SslServerCustomizer.java:72-75 -->
```java
SslProvider getSslProvider(@Nullable String serverName) {
	return (serverName != null) ? this.serverNameSslProviders.getOrDefault(serverName, this.sslProvider)
			: this.sslProvider;
}
```

按数据库换脚本名也是查表；没显式配平台名、又认不出数据库时直接抛错（[`Z24-13`](cases/Z24-13.md)）。

## 实现者写什么

记号由提供方写进对象。打包工具给要解开的库写注释：

<!-- src: loader/spring-boot-loader-tools/src/main/java/org/springframework/boot/loader/tools/AbstractJarWriter.java:330-337 -->
```java
void prepareStoredEntry(ZipArchiveEntry entry) {
	entry.setSize(this.size);
	entry.setCompressedSize(this.size);
	entry.setCrc(this.crc.getValue());
	entry.setMethod(ZipEntry.STORED);
	if (this.unpack) {
		entry.setComment("UNPACK");
	}
```

同类做法：compose 文件里给服务写标签（[`Z07-10`](cases/Z07-10.md)），jar 在清单里写自己的类型（[`Z12-04`](cases/Z12-04.md)），配置加载器给属性源带选项（[`Z02-09`](cases/Z02-09.md)）。表的写法只填数据：域名到证书包名（[`Z20-09`](cases/Z20-09.md)）。

## 写错了谁来拦

挂在对象上的字符串记号，写错基本没人拦：

- 注释只比前缀：写错按不解包走，`UNPACKX` 反而算解包。
- 就绪检查的跳过标签只看**在不在**，值写 `false` 也照样跳过：

<!-- src: core/spring-boot-docker-compose/src/main/java/org/springframework/boot/docker/compose/lifecycle/ServiceReadinessChecks.java:98-100 -->
```java
private boolean isDisabled(RunningService service) {
	return service.labels().containsKey(DISABLE_LABEL);
}
```

- 标签名拼错当没写。jar 类型值写错、清单读不出，都照常打进包。
- 表的键写错（域名拼错）：查不到走默认，不报。
- 选项是枚举的（[`Z02-09`](cases/Z02-09.md)、[`Z09-14`](cases/Z09-14.md)），拼错编译不过；给错了对象仍然没人查。

照抄时这几处都要补上。

## 照着写

### 规则

1. 记号的种类是一个封闭的枚举，按行为命名，不带商户名。每个记号声明只能写在哪一处：对象上或表里。检查：同一件事没有两处能写。
2. 对象上的记号，键和值都从固定清单里取；本系统前缀下（判断前缀时不分大小写、忽略首尾空白）认不出的键、认不出的值，启动失败。检查：写 `recon.unti` 或 `true1` 启动报错。
3. 表里每行带理由；点了不存在的商户、同一行写两次、写了只能挂在对象上的记号，启动失败，错误一次列全。
4. 启动时把两处合成每个商户的最终记号，之后只读；业务代码只问记号，不比较商户号。检查：全仓库搜不到 `equals("商户号")`。
5. 启动时打印每个特殊商户、记号、理由，以及特殊商户占比；过半时告警（例外成了主流，该改成正式字段）；不参与的商户在表里还有处置记号时也告警（那几行不会生效）。
6. 记号只在固定的几个点读，次序写死：是否参与 → 单位换算 → 处置（人工复核先于停自动出款）。检查：两个处置记号都有时进复核。
7. 运行时查到没建档的商户，拒收这一条，不按默认处理。检查：陌生商户号不出款。
8. 一条账单出错只影响这一条；出款前用一步占住账单号，出款抛错时保留占位、记为结果不明，不自动重出。

### 骨架

示意，已编译并运行过（Java 21）。运行时另写了一个 `main` 调它。

<!-- skel -->
```java
import java.math.BigDecimal;
import java.util.*;
import java.util.concurrent.ConcurrentHashMap;
import java.util.function.Consumer;

// 规则 1：封闭的记号；onObject 决定它只能写在哪一处
enum Quirk {
    SKIP_RECON(true), AMOUNT_IN_FEN(true), NO_AUTO_PAYOUT(false), MANUAL_REVIEW(false);
    final boolean onObject;
    Quirk(boolean onObject) { this.onObject = onObject; }
}
record Merchant(String id, Map<String, String> labels) {}
record Exempt(String merchantId, Quirk quirk, String reason) {}
record Bill(String billNo, String merchantId, String amount) {}
enum Outcome { SKIPPED, DUPLICATE, PAID, TO_REVIEW, HELD, REJECTED, UNKNOWN }

final class Quirks {   // 装配：两处来源只在这里合并
    // 规则 2：对象上能写的「键=值」全在这张清单里，null 表示认得、但就是默认
    private static final Map<String, Quirk> LABELS = new HashMap<>();
    static {
        LABELS.put("recon.unit=yuan", null);
        LABELS.put("recon.unit=fen", Quirk.AMOUNT_IN_FEN);
        LABELS.put("recon.join=yes", null);
        LABELS.put("recon.join=no", Quirk.SKIP_RECON);
    }
    private final Map<String, Map<Quirk, String>> byId = new HashMap<>();

    Quirks(List<Merchant> merchants, List<Exempt> table, Consumer<String> log) {
        List<String> errors = new ArrayList<>();
        for (Merchant m : merchants) {
            Map<Quirk, String> mine = new EnumMap<>(Quirk.class);
            if (byId.putIfAbsent(m.id(), mine) != null) errors.add("商户重复: " + m.id());
            m.labels().forEach((k, v) -> {
                if (!k.strip().regionMatches(true, 0, "recon.", 0, 6)) return;   // 别人的标签不管；Recon. 这类写错要报
                String pair = k + "=" + v;
                if (!LABELS.containsKey(pair)) errors.add(m.id() + ": 认不出的记号 " + pair);
                else if (LABELS.get(pair) != null) mine.put(LABELS.get(pair), "商户标签 " + pair);
            });
        }
        // 规则 3：不存在的商户、缺理由、放错地方、重复行
        for (Exempt e : table) {
            Map<Quirk, String> mine = byId.get(e.merchantId());
            if (mine == null) errors.add("例外表: 没有商户 " + e.merchantId());
            else if (e.quirk() == null) errors.add("例外表: " + e.merchantId() + " 没写记号");
            else if (e.quirk().onObject) errors.add("例外表: " + e.quirk() + " 只能写在商户标签上");
            else if (e.reason() == null || e.reason().isBlank()) errors.add("例外表: " + e.merchantId() + " 缺理由");
            else if (mine.putIfAbsent(e.quirk(), e.reason()) != null)
                errors.add("例外表: 重复行 " + e.merchantId() + " " + e.quirk());
        }
        if (!errors.isEmpty()) throw new IllegalStateException(String.join("\n", errors));
        report(log);
    }
    // 规则 5：走了特殊处理的都打出来
    private void report(Consumer<String> log) {
        long special = byId.values().stream().filter(q -> !q.isEmpty()).count();
        new TreeMap<>(byId).forEach((id, q) -> q.forEach((k, why) -> log.accept(id + " " + k + "  因为: " + why)));
        byId.forEach((id, q) -> {
            if (q.containsKey(Quirk.SKIP_RECON) && q.keySet().stream().anyMatch(k -> !k.onObject))
                log.accept("告警: " + id + " 不参与对账，表里给它的处置不会生效");
        });
        log.accept("特殊商户 " + special + "/" + byId.size());
        if (special * 2 > byId.size()) log.accept("告警: 例外超过一半，考虑改成正式字段");
    }
    // 规则 4：业务只拿到记号；规则 7：没建档返回 empty，不给默认
    Optional<Set<Quirk>> of(String merchantId) {
        return Optional.ofNullable(byId.get(merchantId)).map(q -> Set.copyOf(q.keySet()));
    }
}

interface Payer { void pay(String billNo, BigDecimal yuan); }

final class Reconciler {   // 调用方：主流程里只有固定的几个查记号点
    private volatile Quirks quirks;
    private final Payer payer;
    private final Set<String> claimed = ConcurrentHashMap.newKeySet();

    Reconciler(Quirks quirks, Payer payer) { this.quirks = quirks; this.payer = payer; }

    // 只换记号表，占位集合留着；构造抛错时赋值不发生，旧表照用
    void reload(List<Merchant> merchants, List<Exempt> table, Consumer<String> log) {
        quirks = new Quirks(merchants, table, log);
    }

    Map<String, Outcome> run(List<Bill> bills) {
        Map<String, Outcome> out = new LinkedHashMap<>();
        for (Bill b : bills) {
            if (b == null) { out.putIfAbsent("null", Outcome.REJECTED); continue; }
            Outcome o;
            try { o = one(b); }
            // 规则 8：一条坏账单不挡后面的
            catch (RuntimeException e) { o = Outcome.REJECTED; }
            // 同批重号只留一项；后一条真出了款（或结果不明）不能被前一条的结果盖住
            out.merge(String.valueOf(b.billNo()), o,
                    (first, again) -> again == Outcome.PAID || again == Outcome.UNKNOWN ? again : first);
        }
        return out;
    }
    private Outcome one(Bill b) {
        Objects.requireNonNull(b.billNo(), "billNo");
        // 规则 7：陌生商户拒收
        Set<Quirk> q = quirks.of(Objects.requireNonNull(b.merchantId())).orElse(null);
        if (q == null) return Outcome.REJECTED;
        // 规则 6：第一步，是否参与
        if (q.contains(Quirk.SKIP_RECON)) return Outcome.SKIPPED;
        // 规则 6：第二步，单位换算；分必须是整数，元最多两位小数
        BigDecimal raw = new BigDecimal(b.amount());
        // 先卡整数位数：1e50000000 这种写法一展开就能把整批卡住
        if ((long) raw.precision() - raw.scale() > 15) return Outcome.REJECTED;
        boolean fen = q.contains(Quirk.AMOUNT_IN_FEN);
        BigDecimal yuan = (fen ? raw.movePointLeft(2) : raw).setScale(2);   // 多余的非零小数会抛
        if (yuan.signum() < 0 || (fen && raw.stripTrailingZeros().scale() > 0)) return Outcome.REJECTED;
        // 规则 6：第三步，处置；复核先于停出款
        if (q.contains(Quirk.MANUAL_REVIEW)) return Outcome.TO_REVIEW;
        if (q.contains(Quirk.NO_AUTO_PAYOUT)) return Outcome.HELD;
        // 规则 8：一步占住，结果不明不撤
        if (!claimed.add(b.billNo())) return Outcome.DUPLICATE;
        try { payer.pay(b.billNo(), yuan); return Outcome.PAID; }
        catch (RuntimeException e) { return Outcome.UNKNOWN; }
    }
}
```

### 边界情况

- 空输入或 null：账单列表为空返回空结果（列表本身为 null 直接抛）；列表里的 null、商户号或账单号为 null，金额为负、整数超过 15 位或小数位超限，这一条记失败。
- 重复或重入：同一账单号第二次进来记 `DUPLICATE`、不出款；同一批里重号时结果表只有一项，出过款或结果不明的优先。占位只在内存里，重启后要靠库里的唯一键（骨架没有处理）。
- 前缀本身拼错（`reocn.unit`）当别人的标签，启动不报，只能看启动清单发现。
- 并发：商户表建好只读，换表是一次引用赋值；占位用并发集合一步完成。
- 失败或超时后结果不明：出款抛错记 `UNKNOWN`，占位不撤，人去对账。出款超时要在 `Payer` 实现里设（骨架没有处理）。
- 数量或时间上限：不涉及：商户和例外行是启动时给定的清单。
- 长时间运行：新增商户或改例外调 `reload`：新表建成功才换，失败抛给调用方、沿用旧表；不要另建一个 `Reconciler`，占位会丢、同一账单可能再出一次款。账单占位集合会一直长（骨架没有处理）。

### 和规格卡不一样的地方

- 规格卡以集中的表为主。这里**照本页**：对象自己知道的事实允许挂在对象上，因为提供方改自己的数据时不必动平台的表。进主流程前仍合成同一组记号。
- 规格卡要求表行带来源。挂在对象上的记号没有单独的理由字段，**听规格卡**：至少在启动清单里注明来自对象本身。
- 框架对错记号静默。**听规格卡**：启动时报。
