# 整份配置绑成一个有类型的对象（@ConfigurationProperties）

[← 返回](README.md) · [规格卡](../../../shapes/S28-declarative-field-table.md) · 实例 [`Z03-12`](cases/Z03-12.md)，贴合；[`Z02-17`](cases/Z02-17.md)，部分 · [直接看「照着写」](#照着写)

## 什么时候照它写

程序启动时读一整份配置，业务代码只拿类型对、范围对的值；配错了要告诉人是哪个文件哪一行。业务例子：支付网关的地址、超时、重试次数、接口密钥。
什么时候别用：校验每个请求的参数，用 [一个参数一个声明](../../spring/x3/S28-named-value.md)。区别是这里管整份配置、只在启动（或换配置）时做、错误要收齐。

## 框架固定的流程

按类上的注解拼出一条处理链：忽略坏值、拒绝多余键、校验，各是一层开关。

<!-- src: core/spring-boot/src/main/java/org/springframework/boot/context/properties/ConfigurationPropertiesBinder.java:102-120 -->
```java
private <T> BindHandler getBindHandler(Bindable<T> target, ConfigurationProperties annotation) {
	List<Validator> validators = getValidators(target);
	BindHandler handler = getHandler();
	handler = new ConfigurationPropertiesBindHandler(handler);
	if (annotation.ignoreInvalidFields()) {
		handler = new IgnoreErrorsBindHandler(handler);
	}
	if (!annotation.ignoreUnknownFields()) {
		UnboundElementsSourceFilter filter = new UnboundElementsSourceFilter();
		handler = new NoUnboundElementsBindHandler(handler, filter);
	}
	if (!validators.isEmpty()) {
		handler = new ValidationBindHandler(handler, validators.toArray(new Validator[0]));
	}
	for (ConfigurationPropertiesBindHandlerAdvisor advisor : getBindHandlerAdvisors()) {
		handler = advisor.apply(handler);
	}
	return handler;
}
```

转换失败在第一处就抛出去，后面的字段不再看：

<!-- src: core/spring-boot/src/main/java/org/springframework/boot/context/properties/bind/Binder.java:396-408 -->
```java
private <T> @Nullable T handleBindError(ConfigurationPropertyName name, Bindable<T> target, BindHandler handler,
		Context context, Exception error) {
	try {
		Object result = handler.onFailure(name, target, context, error);
		return context.getConverter().convert(result, target);
	}
	catch (Exception ex) {
		if (ex instanceof BindException bindException) {
			throw bindException;
		}
		throw new BindException(name, target, context.getConfigurationProperty(), ex);
	}
}
```

另外：类上的约束注解要写了 `@Validated`（且有校验库）才跑，嵌套对象要在字段上写 `@Valid` 才一起查；某一层校验不过之后不再校验别的层；多出来的键默认忽略。

## 实现者写什么

声明字段，单位、缺省写在字段上。不写单位的时长按毫秒算，字段上的 `@DurationUnit` 能改。构造器绑定（不可变对象）时，缺省值写 `@DefaultValue`，和配置值走同一套转换（`ValueObjectBinder`）。

## 写错了谁来拦

启动时拦，报错带属性名、值和来源位置（文件和行列）：

<!-- src: core/spring-boot/src/main/java/org/springframework/boot/diagnostics/analyzer/BindFailureAnalyzer.java:59-65 -->
```java
private void buildDescription(StringBuilder description, @Nullable ConfigurationProperty property) {
	if (property != null) {
		description.append(String.format("%n    Property: %s", property.getName()));
		description.append(String.format("%n    Value: \"%s\"", property.getValue()));
		description.append(String.format("%n    Origin: %s", property.getOrigin()));
	}
}
```

拦不住的：键名拼错（默认忽略，字段用缺省值）；忘了 `@Validated`（约束静默不跑）；该写 `3s` 写成 `3`（按毫秒收下）；没写的字段给 null 或零值，没有 `@Validated` 加约束就不报；嵌套对象漏了 `@Valid`，里面的约束不跑；即使拒绝多余键，环境变量和系统属性里多出来的也不查。自己写报错时别学它带值和键名原文：密钥可能被填到别的键上、或和键名粘在一起。

## 照着写

### 规则

1. 一个配置项在字段表里恰好一行：键、单位或格式、缺省、是否必填、范围、是否秘密。业务代码只拿绑好的不可变对象。检查：业务代码里没有按字符串键取配置。
2. 时长必须带单位，裸数字报错。检查：`timeout=3` 启动失败。
3. 缺省值走同样的解析和范围；必填和缺省二选一。后加项的缺省不能让老配置过不了跨字段检查：没写连接超时就取缺省和读超时里小的。检查：缺省写成越界值启动失败；必填项加 `pay.read-timeout=1s` 能启动。
4. 只认自己前缀（`pay.`）的行，别的组件的行不看也不报；像前缀写错的行（`Pay.url`、`pay api-key=…`、`pya.url`）告警行号，不回显。前缀内不认识的键报错，点出行号和最接近的写法，写错的键名不回显。检查：`server.port=8080` 能启动；`pay.apiKey=…` 报「是不是 pay.api-key」。
5. 错误收齐一次报（读不了、写法、转换、范围、必填、多余键、重复键、跨字段），一处错不连带出假错误。检查：配错三处报三条；一个文件不是 UTF-8 时不报「缺某项」。
6. 每条错误带文件名和行号；缺失项写明「所有文件里都没有」。检查：错误能直接定位。
7. 错误信息只带文件行号、字段表里登记的键名和期望格式，任何字段都不带原值；秘密值不进 `toString` 和日志。启动时打每项校验过的生效值和来源，秘密项只打「已设置」，地址在日志和 `toString` 里只打协议、主机和端口。检查：密钥写错、写对、填到别的键上，输出里都搜不到原文。
8. 换配置时新对象建好、校验过再整个替换；失败沿用旧的并报出来。检查：推坏配置，运行中的值不变。

### 骨架

示意，已编译；主路径、失败路径另写测试跑过（Java 21）。文件按 UTF-8 读，只认单行的 `键=值`：`键: 值` 和空格分隔会报错并写明只认 `=`；续行、转义不处理。不用 `java.util.Properties`，它丢行号、重复键静默覆盖。

配置项改过名、老写法还要认时，接上 [改名那页](../x4/S29-renamed-config-keys.md#和配置对象那页一起用)：它的翻译挂在 `Rewrite` 上。

<!-- skel -->
```java
import java.io.IOException;
import java.net.URI;
import java.nio.*;
import java.nio.charset.StandardCharsets;
import java.nio.file.*;
import java.time.Duration;
import java.util.*;
import java.util.concurrent.atomic.AtomicReference;
import java.util.function.*;
import java.util.regex.*;
import java.util.stream.IntStream;
record Field<T>(String key, String expect, String def, boolean required, boolean secret,
                Function<String, T> parse) {
    Field {
        // 规则 3：二选一；缺省值启动时过一遍
        if (required == (def != null)) throw new IllegalStateException(key + ": 必填和缺省要且只要一个");
        if (def != null) parse.apply(def);
    }
}
// value = 拿去解析的值，null 表示这一项已经报过错；where = 文件:行；key = 用户实际写的键名（认出来之前不许打出来）
record Entry(String value, String where, String key) {
    @Override public String toString() { return where; }   // 规则 7：值和键名都不带
}
// 读完一个文件、合并之前过一手（改名翻译挂在这里）；不用就传 (one, errors, warnings) -> one
interface Rewrite { Map<String, Entry> apply(Map<String, Entry> one, List<String> errors, List<String> warnings); }
final class BadConfig extends RuntimeException {
    BadConfig(List<String> errors, List<String> warnings) {
        super("配置有 " + errors.size() + " 处错误:\n" + String.join("\n", errors)
                + (warnings.isEmpty() ? "" : "\n另有告警:\n" + String.join("\n", warnings)));
    }
}
record Secret(String value) { @Override public String toString() { return "******"; } }   // 规则 7
record PayConfig(URI url, Duration connectTimeout, Duration readTimeout, int maxRetries, Secret apiKey) {
    @Override public String toString() {   // 规则 7：自动生成的会带地址全文
        return "PayConfig[" + url.getScheme() + "://" + url.getAuthority() + " " + connectTimeout + " " + readTimeout
                + " " + maxRetries + " apiKey=" + apiKey + "]";
    }
}
final class PayFields {   // 规则 1：清单只在这里
    static final String PREFIX = "pay.";
    static final Field<URI> URL = new Field<>("pay.url", "https 地址，不带账号密码和 ? 参数", null, true, false,
            s -> { URI u = URI.create(s); return check(u, "https".equals(u.getScheme()) && u.getHost() != null
                    && u.getRawUserInfo() == null && u.getRawQuery() == null && u.getRawFragment() == null); });
    static final Field<Duration> CONNECT = duration("pay.connect-timeout", "2s", 30);
    static final Field<Duration> READ = duration("pay.read-timeout", "5s", 60);
    static final Field<Integer> RETRIES = new Field<>("pay.max-retries", "0 到 5 的整数", "2", false, false,
            s -> { int n = Integer.parseInt(s); return check(n, n >= 0 && n <= 5); });
    static final Field<Secret> KEY = new Field<>("pay.api-key", "至少 16 个字符", null, true, true,
            s -> new Secret(check(s, s.length() >= 16)));
    static final List<Field<?>> ALL = List.of(URL, CONNECT, READ, RETRIES, KEY);
    private static Field<Duration> duration(String key, String def, int maxSeconds) {
        // 规则 2：只认 ms 和 s 后缀
        return new Field<>(key, "带单位的时长（如 500ms、3s），大于 0、不超过 " + maxSeconds + "s", def, false, false, s -> {
            if (!s.matches("\\d{1,9}(ms|s)")) throw new IllegalArgumentException();
            long n = Long.parseLong(s.replaceAll("\\D", ""));
            Duration d = s.endsWith("ms") ? Duration.ofMillis(n) : Duration.ofSeconds(n);
            return check(d, d.isPositive() && d.compareTo(Duration.ofSeconds(maxSeconds)) <= 0);
        });
    }
    private static <T> T check(T v, boolean ok) { if (!ok) throw new IllegalArgumentException(); return v; }
}
final class Binder {
    private static final Pattern LINE = Pattern.compile("([^=:：\\s]+)\\s*(=?)\\s*(.*)");
    // 按 UTF-8 解码；读不了返回 null，并报从哪一行起
    private static List<String> lines(Path file, List<String> errors) {
        try {
            ByteBuffer in = ByteBuffer.wrap(Files.readAllBytes(file));
            CharBuffer out = CharBuffer.allocate(in.capacity());
            if (!StandardCharsets.UTF_8.newDecoder().decode(in, out, true).isError())
                return out.flip().toString().lines().toList();
            long line = 1 + IntStream.range(0, in.position()).filter(i -> in.get(i) == '\n').count();
            errors.add(file + ":" + line + " 起读不了：不是 UTF-8，请把文件另存为 UTF-8");
        } catch (IOException e) { errors.add(file + " 读不了（" + e.getClass().getSimpleName() + "）"); }
        return null;
    }
    // 后面的文件盖前面的；同一文件里重复键算错
    private static Map<String, Entry> read(List<Path> files, Rewrite rewrite, List<Path> unreadable,
                                           List<String> errors, List<String> warnings) {
        Map<String, Entry> merged = new LinkedHashMap<>();
        for (Path file : files) {
            List<String> lines = lines(file, errors);
            if (lines == null) { unreadable.add(file); continue; }   // 规则 5：别的文件接着查
            Map<String, Entry> one = new LinkedHashMap<>();
            for (int i = 0; i < lines.size(); i++) {
                String line = lines.get(i).replace("\uFEFF", "").strip(), where = file + ":" + (i + 1);   // 去掉 BOM
                Matcher m = LINE.matcher(line);
                if (!line.startsWith(PayFields.PREFIX) || !m.matches()) {   // 规则 4：别的组件的行和注释不看
                    String hint = suggest(line.split("[=:：]", 2)[0].replaceAll("\\s", ""));
                    if (!line.startsWith("#") && !line.startsWith("!")
                            && (!hint.isEmpty() || line.toLowerCase(Locale.ROOT).startsWith(PayFields.PREFIX)))
                        warnings.add(where + " 像是前缀写错了，这行没生效" + hint);   // 不回显原行
                    continue;
                }
                String key = m.group(1);
                if (m.group(2).isEmpty()) {   // 规则 7：整行不回显，里面可能是密钥
                    errors.add(where + " 只认 键=值，不认 键: 值 和空格分隔");
                    one.putIfAbsent(key, new Entry(null, where, key));   // 规则 5：占住，免得又报缺
                    continue;
                }
                Entry old = one.putIfAbsent(key, new Entry(m.group(3), where, key));
                if (old != null) errors.add(where + " 和 " + old.where() + " 是同一个键，只能写一次");
            }
            merged.putAll(rewrite.apply(one, errors, warnings));
        }
        return merged;
    }
    // 规则 4：忽略大小写和 - _ . 之后，编辑距离不超过 2 的算写错
    private static String suggest(String key) {
        String best = ""; int min = 3;
        for (Field<?> f : PayFields.ALL) {   // 逐行算编辑距离
            String a = key.toLowerCase(Locale.ROOT).replaceAll("[-_.]", ""), b = f.key().replaceAll("[-_.]", "");
            int[] row = IntStream.rangeClosed(0, b.length()).toArray();
            for (char c : a.toCharArray())
                for (int j = 1, diagonal = row[0]++, up; j <= b.length(); j++, diagonal = up) {
                    up = row[j];
                    row[j] = Math.min(Math.min(up, row[j - 1]) + 1, diagonal + (c == b.charAt(j - 1) ? 0 : 1));
                }
            if (row[b.length()] < min) { min = row[b.length()]; best = "，是不是 " + f.key(); }
        }
        return best;
    }
    private static String renamed(Entry e, String key) { return e.key().equals(key) ? "" : "（旧写法，改写成 " + key + "）"; }
    private static String at(Entry e) { return e.where() + " " + e.key(); }   // 只给认出来的项用

    static PayConfig bind(List<Path> files, Rewrite rewrite, Consumer<String> log) {
        List<String> errors = new ArrayList<>(), warnings = new ArrayList<>();
        List<Path> unreadable = new ArrayList<>();
        Map<String, Entry> raw = read(files, rewrite, unreadable, errors, warnings);
        Set<String> known = new HashSet<>();
        for (Field<?> f : PayFields.ALL) if (!known.add(f.key())) throw new IllegalStateException("字段重名: " + f.key());
        // 规则 4、7：写错的键名可能粘着密钥，只报行号和建议
        raw.forEach((k, e) -> { if (e.value() != null && !known.contains(k)) errors.add(e.where() + " 不认识的键" + suggest(k)); });
        Map<Field<?>, Object> out = new HashMap<>();
        for (Field<?> f : PayFields.ALL) {
            Entry e = raw.get(f.key());
            if (e != null && e.value() == null) continue;   // 规则 5：读行或换算时已经报过
            if (e == null && f.required()) {   // 规则 5、6：有文件没读进来时，说不准缺不缺
                if (unreadable.isEmpty()) errors.add("缺 " + f.key() + "（所有文件里都没有）");
                continue;
            }
            try { out.put(f, f.parse().apply(e == null ? f.def() : e.value())); }
            catch (RuntimeException ex) {   // 不挂 cause、不抄异常消息：里面可能有值
                // 规则 6、7：报用户写的键名和行号；不带原值，密钥可能填错到这个键上
                errors.add(at(e) + " 应为" + f.expect() + renamed(e, f.key()));
            }
        }
        Duration connect = value(out, PayFields.CONNECT), read = value(out, PayFields.READ);
        if (unreadable.isEmpty() && connect != null && read != null && connect.compareTo(read) > 0) {
            Entry own = raw.get("pay.connect-timeout");
            if (own == null) out.put(PayFields.CONNECT, connect = read);   // 规则 3：缺省让着用户写的读超时
            else errors.add(at(own) + " 连接超时不能大于读超时");
        }
        if (!errors.isEmpty()) throw new BadConfig(errors, warnings);   // 规则 5：全部收齐再抛，告警一起带上
        warnings.forEach(w -> log.accept("告警: " + w));
        for (Field<?> f : PayFields.ALL) {   // 规则 7：生效值和来源
            Entry e = raw.get(f.key());
            Object shown = f.secret() ? "已设置"
                    : out.get(f) instanceof URI u ? u.getScheme() + "://" + u.getAuthority()   // 路径里可能有令牌
                    : out.get(f);
            String from = e != null ? at(e) : f == PayFields.CONNECT && connect.equals(read) ? "缺省和读超时取小" : "缺省";
            log.accept(f.key() + "=" + shown + " 来自 " + from);
        }
        return new PayConfig(value(out, PayFields.URL), connect, read,
                value(out, PayFields.RETRIES), value(out, PayFields.KEY));
    }
    @SuppressWarnings("unchecked") private static <T> T value(Map<Field<?>, Object> out, Field<T> f) { return (T) out.get(f); }
}
final class ConfigHolder {   // 装配：启动时绑一次，失败就别启动
    private final List<Path> files; private final Rewrite rewrite; private final Consumer<String> log;
    private final AtomicReference<PayConfig> current;
    ConfigHolder(List<Path> files, Rewrite rewrite, Consumer<String> log) {
        this.files = List.copyOf(files); this.rewrite = rewrite; this.log = log;
        current = new AtomicReference<>(Binder.bind(files, rewrite, log));
    }
    synchronized boolean reload() {   // 规则 8
        try { current.set(Binder.bind(files, rewrite, log)); return true; }
        catch (BadConfig e) { log.accept("新配置没生效，沿用旧的: " + e.getMessage()); return false; }
    }
    PayConfig get() { return current.get(); } }
final class PaymentService {   // 调用方：一次支付只取一次快照，中途换配置不影响这一笔
    private final ConfigHolder config;
    PaymentService(ConfigHolder config) { this.config = config; }
    String pay(String orderId, BiFunction<PayConfig, String, String> gateway) {
        return gateway.apply(config.get(), Objects.requireNonNull(orderId, "orderId")); }
}
```

### 边界情况

- 空输入或 null：空文件会报缺必填项；值为空串按该字段的解析判；文件列表为空同样报缺项。
- 共用文件和编码：前缀写错只按“大小写不同”或“整个键很像”认，告警不挡启动；别的组件的相似键（如 `pg.url`）也会被提醒，认不出的（含前缀写错又没写 `=` 的一部分行）仍悄悄用缺省。有文件读不了时不报缺项和跨字段，改好后可能再冒出这两类。
- 回显的取舍：用户写的键名和值在认出来之前一律不打，写错的键、重复的键、写法不对的行只报文件和行号（加建议写法）。代价是要打开文件看那一行。校验通过的非秘密值仍会进启动日志：填错位置的密钥如果恰好通过了那一项的校验（例如被当成地址的主机名），会被打出来。
- 重复或重入：同一文件重复键报错；跨文件是覆盖。列表、嵌套对象、要容忍的键前缀：骨架没有处理，只认这张平表里的键。并发：配置对象不可变，换的是引用；`reload` 互相串行。
- 失败或超时后结果不明：读文件失败进错误单，启动失败或沿用旧值。支付超时结果不明，要重试的话网关得按订单号幂等。
- 数量或时间上限：超时和重试次数有上限；重试本身和支付总期限骨架没有处理。长时间运行靠 `reload`；谁触发、连接池怎么跟着换，骨架没有处理。

### 和规格卡不一样的地方

- 框架的行是类的字段，没有单独的表。本页写成一张表。**听规格卡**：默认值写在行里、构建时查重。
- 框架默认忽略多余的键，出一个错就停。**听规格卡**：未知键拒绝，错误收齐一次报，不回显原文。拒绝的范围**这里照本页**：只限自己的前缀，因为配置文件常和别的组件共用。
- 规格卡把跨字段条件放在表外。**听规格卡**：它是解析之后单独一步，错误并进同一张单子。
