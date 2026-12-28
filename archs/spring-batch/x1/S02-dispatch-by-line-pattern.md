# 按行内容分派解析器（PatternMatchingComposite*）

[← 返回](README.md) · [规格卡](../../../shapes/S02-registry-match-table.md) · 实例 [`Z11-08`](cases/Z11-08.md)，贴合 · [直接看「照着写」](#照着写)

## 什么时候照它写

一个文件里混着几种记录，看行内容就知道是哪种，每种各有一套解析。
业务例子：银行对账文件，`H|` 开头是头行，`D|` 是明细，`T|` 是尾行（带笔数和合计）。
什么时候别用：整个文件只有一种行，直接给一个解析器。按单据对象分给不同处理器、写入器，键是一个明确的值，照 [键重复、查不到都报错](../../spring/x1/S02-sub-protocol-handler.md)。

## 框架固定的流程

登记的模式（`*` 任意多个字符，`?` 一个字符）按**字符串倒序**排好。

<!-- src: spring-batch-infrastructure/src/main/java/org/springframework/batch/infrastructure/support/PatternMatcher.java:29-35 -->
```java
	public PatternMatcher(Map<String, S> map) {
		super();
		this.map = map;
		// Sort keys to start with the most specific
		sorted = new ArrayList<>(map.keySet());
		sorted.sort(Comparator.reverseOrder());
	}
```

拿整行挨个匹配，第一个匹配上的生效；都不匹配抛错。

<!-- src: spring-batch-infrastructure/src/main/java/org/springframework/batch/infrastructure/support/PatternMatcher.java:188-205 -->
```java
	public S match(String line) {

		S value = null;
		Assert.notNull(line, "A non-null key must be provided to match against.");

		for (String key : sorted) {
			if (PatternMatcher.match(key, line)) {
				value = map.get(key);
				break;
			}
		}

		if (value == null) {
			throw new IllegalStateException("Could not find a matching pattern for key=[" + line + "]");
		}
		return value;

	}
```

「倒序」是按字符编码比，不是按谁更具体。两个模式能匹配同一行时，谁赢要按字符去算：`0?*` 排在 `01*` 前面，`01` 开头的行会被前者拿走。模式互不重叠就没有这个问题。

## 实现者写什么

两张表：模式到分词器、模式到字段映射器。两张表各查各的。

<!-- src: spring-batch-infrastructure/src/main/java/org/springframework/batch/infrastructure/item/file/mapping/PatternMatchingCompositeLineMapper.java:48-59 -->
```java
	public PatternMatchingCompositeLineMapper(Map<String, LineTokenizer> tokenizers,
			Map<String, FieldSetMapper<T>> fieldSetMappers) {
		Assert.isTrue(!tokenizers.isEmpty(), "The 'tokenizers' property must be non-empty");
		Assert.isTrue(!fieldSetMappers.isEmpty(), "The 'fieldSetMappers' property must be non-empty");
		this.tokenizer = new PatternMatchingCompositeLineTokenizer(tokenizers);
		this.patternMatcher = new PatternMatcher<>(fieldSetMappers);
	}

	@Override
	public T mapLine(String line, int lineNumber) throws Exception {
		return patternMatcher.match(line).mapFieldSet(this.tokenizer.tokenize(line));
	}
```

读文件的 `FlatFileItemReader` 在分派之前还有一层：以注释前缀开头的行**直接跳过**，缺省前缀是 `#`。

<!-- src: spring-batch-infrastructure/src/main/java/org/springframework/batch/infrastructure/item/file/FlatFileItemReader.java:286-295 -->
```java
			do {
				line = reader.readLine();
				if (line == null) {
					return null;
				}
				lineCount++;
			}
			while (isComment(line));

			line = applyRecordSeparatorPolicy(line);
```

## 写错了谁来拦

- 任一张表是空的：构造时抛错。
- 两张表的模式对不上（一张有 `T*`，另一张没有）：启动时**不查**，读到那种行才抛错，或者落到别的模式上。
- 同一个模式写两次：普通 `Map` 里后一个盖掉前一个，框架看不到。
- 放了一个 `*` 兜底：认不出的行、残行都交给它，不再报错。
- 解析或匹配失败：读取器包成 `FlatFileParseException`，带行号和原行。
- 头行在不在、尾行的笔数合计对不对：分派器不管，是业务代码的事。

## 照着写

几种行的切法不一样（有的定长、有的带引号、有的按字节宽度），切法的细则见[先切成一组有名字的字段](../x4/S07-line-tokenizer.md)。两页怎么拼，见本节末尾。

### 规则

1. 一个记录类型只登记一次：类型码、它的切法和它的解析写在同一项里，不分两张表。各类行的切法可以不同。检查：装配里类型码只出现一处（应支持清单除外）。
2. 类型码用行首固定前缀；任意两个不能相同或互为前缀，否则启动失败。检查：登记 `D` 和 `D|` 起不来。
3. 重复登记启动失败，所以用列表登记、自己查重，不直接拿 `Map` 收。检查：两项 `D|` 起不来。
4. 启动时拿单独写的「应支持类型」核对。检查：删掉尾行那一项，启动失败。
5. 不设兜底项；认不出的行（含空行）抛错，带行号、原因和行首那几位，不带整行内容（里面有账号和金额）。行首取登记过的最长前缀那么长，最多 4 个字符；可见的英文字母、数字、符号照写，空格、控制字符、文件中间的 BOM、中文写成 `U+XXXX`。解析失败的原因自己写，不带字段值：先验格式再转；别的异常只报类名，不拼它的消息，不挂成 cause。原行和尾行两边的笔数合计只放异常对象的字段，由调用方写进拒收记录（`Rejects`，只给运维看），再把异常抛出去让任务失败、发告警。检查：插一条 `X|...`，报出行号和 `X|`；把账号填进金额位，消息和堆栈里搜不到账号。
6. 整份校验通过才入账：头行唯一且在首行、尾行在末行、流水号在文件里不重复、笔数和金额合计相符。入账是一次调用、一个事务，账库里同键内容不同就整份回滚。凡是判为整份不要的（行、头尾合计、加法溢出、同键冲突、编码和上限）都只抛 `BadFile`，别的异常是环境出错，查清后重跑。检查：截掉最后一行、或把一行明细抄两遍（尾行跟着改），一笔都没入账；账库里先放一笔同流水号、金额不同的，导入后一笔都没新增。
7. 没有静默跳过的行。用框架读取器时，数据行可能以 `#` 开头的话把注释前缀清空。检查：明细行前加 `#`，校验失败。
8. 解析器无状态；跨行的合计和顺序检查放在分派器外面。检查：解析器类没有字段。
9. 加一种行类型（比如冲正行）：给它单独的记录类，不借用已有的；清单里加一项（行首、切法、解析）；应支持清单加一项；在 `check` 的 `switch` 里写明它进不进账、算不算进尾行的笔数和金额。算不算要问给文件的一方，猜不得。检查：加了记录类不改 `switch`，编译不过；清单加了项、应支持清单没加，启动失败。
10. 读文件时就定字符集、解不出来整份拒收；行数和行长边读边数，超了立刻停，不先整份读进内存。开头的 BOM 去掉。检查：一行超长、行数超限、混进非法字节，都一笔没入账。

### 骨架

示意，已编译；另用一个内存版 `main` 跑过：正常文件跑两遍只入一次；带 BOM 和 CRLF 的文件照常入账；缺头、缺尾、笔数或合计不符、加法溢出、文件内流水号重复、空行、认不出的行首（含 `#`）、尾行后多内容、账号填进金额位或日期位、账库里已有同号不同金额、编码不对、行长或行数超限，都只抛 `BadFile`、记一条拒收、一笔没新增；拒收记录写失败仍抛 `BadFile`；`fixedBytes` 用 GBK 切过中文字段、长度不对和切开汉字；重叠、通配、缺项的登记起不来。账库和拒收记录是内存版，真数据库的事务和唯一约束没有跑；没有在 Spring Batch 里跑。（Java 21）

| 块（类名） | 管哪几条规则 | 能不能省 |
|---|---|---|
| 记录类、`Cut`、`LineParser`、`Route`、`Reject` | 1、5、8、9 | 不能 |
| `Cuts` 的 `delimited`、`fixed`、`fixedBytes` | 5 | 用不到的切法删掉；`need`、`date` 留 |
| `LineDispatcher` | 2–5、7 | 不能整块省。类型码都是定长（比如固定两位）时可简化为查表：`get(行首那两位)`，启动时查每个行首正好这么长，通配和前缀重叠的检查不要，`headLength` 换成这个长度；行可能比它短，截取前先比长度，否则空行抛的不是 `BadFile`；重复拒绝、应支持清单、不兜底、只报行首照留 |
| `BadFile`、`Totals` | 5、6 | `BadFile` 不能；`Totals` 只给尾行用 |
| `Ledger`、`check`、`run` | 6、7、9 | 不能；没有头尾行的格式删头尾核对和 `Totals`，银行代号改从别处传给账库 |
| `Rejects` | 5 | 已有拒收或告警的落点时换成它；原行和两边合计照样要存下来 |
| `read` | 10 | 已有带字符集、行数和行长上限的读取时省；解不出来、超限照样抛 `BadFile` |

<!-- skel -->
```java
import java.io.*;
import java.nio.charset.*;
import java.nio.file.*;
import java.time.*;
import java.time.format.DateTimeFormatter;
import java.util.*;

sealed interface Rec {}                                              // 规则 9：每种行一个记录类
record Header(LocalDate date, String bank) implements Rec {}
record Detail(String serial, long fen) implements Rec {}
record Trailer(int count, long sumFen) implements Rec {}

interface Cut { String[] split(String body); }                       // body 是去掉行首后的部分
interface LineParser { Rec parse(String[] fields); }                 // 规则 8：无状态
record Route(String prefix, Cut cut, LineParser parser) {}           // 规则 1：行首、切法、解析在同一项
final class Reject extends RuntimeException { Reject(String why) { super(why); } } // 规则 5：原因自己写，不带值

final class Cuts {
    static Cut delimited(int n) {                                    // 个数不对就拒，不补不截
        return body -> {
            String[] f = body.split("\\|", -1);
            if (f.length != n) throw new Reject("字段数应为 " + n + "，实为 " + f.length);
            return f;
        };
    }
    static Cut fixed(int... widths) {                                // 定长；这里按字符数
        int[] w = widths.clone();
        int total = Arrays.stream(w).sum();
        return body -> {
            if (body.length() != total) throw new Reject("定长部分应为 " + total + "，实为 " + body.length());
            String[] f = new String[w.length];
            for (int i = 0, at = 0; i < w.length; i++) f[i] = body.substring(at, at += w[i]);
            return f;
        };
    }
    static Cut fixedBytes(Charset charset, int... widths) {          // 定长按字节；charset 和读文件的是同一个
        int[] w = widths.clone();
        int total = Arrays.stream(w).sum();
        return body -> {
            byte[] b = body.getBytes(charset);
            if (b.length != total) throw new Reject("定长部分应为 " + total + " 字节，实为 " + b.length);
            String[] f = new String[w.length];
            for (int i = 0, at = 0; i < w.length; at += w[i++])
                if ((f[i] = new String(b, at, w[i], charset)).indexOf('\uFFFD') >= 0) throw new Reject("字段边界切开了一个汉字");
            return f;
        };
    }
    static String need(String value, String regex, String name) {    // 规则 5：先验格式再转
        if (!value.matches(regex)) throw new Reject(name + " 格式不对");
        return value;
    }
    static LocalDate date(String value) {
        need(value, "\\d{8}", "日期");
        try { return LocalDate.parse(value, DateTimeFormatter.BASIC_ISO_DATE); }
        catch (DateTimeException e) { throw new Reject("日期不存在"); }   // 不挂 e，它的消息里有原值
    }
}

final class LineDispatcher {
    private final Map<String, Route> routes;
    private final int headLength;

    LineDispatcher(List<Route> list, Set<String> required) {
        Map<String, Route> m = new LinkedHashMap<>();
        for (Route r : list) {
            if (r.prefix().isBlank()) throw new IllegalStateException("空前缀");
            if ("*?".chars().anyMatch(c -> r.prefix().indexOf(c) >= 0))
                throw new IllegalStateException("只认固定前缀，不认通配符：" + r.prefix());   // 规则 5：没有兜底项
            for (String other : m.keySet())                          // 规则 2、3：重复和互为前缀都拒绝
                if (other.startsWith(r.prefix()) || r.prefix().startsWith(other))
                    throw new IllegalStateException("前缀重叠：" + other + " 与 " + r.prefix());
            m.put(r.prefix(), r);
        }
        if (!m.keySet().equals(required))                            // 规则 4
            throw new IllegalStateException("应支持 " + required + "，实际 " + m.keySet());
        this.routes = Map.copyOf(m);
        this.headLength = Math.min(4, m.keySet().stream().mapToInt(String::length).max().orElse(0));
    }

    Rec parse(String line, int lineNo) {
        for (Route r : routes.values()) {
            if (!line.startsWith(r.prefix())) continue;
            try { return r.parser().parse(r.cut().split(line.substring(r.prefix().length()))); }
            catch (Reject e) { throw new BadFile(lineNo, line, e.getMessage()); }
            catch (RuntimeException e) {                             // 规则 5：它的消息可能带原值
                BadFile bad = new BadFile(lineNo, line, "解析程序出错 " + e.getClass().getSimpleName());
                bad.setStackTrace(e.getStackTrace());
                throw bad;
            }
        }
        throw new BadFile(lineNo, line, "认不出记录类型，行首 [" + head(line) + "]");   // 规则 5：空行也一样
    }

    private String head(String line) {                               // 规则 5：只报行首，看不见的写编码
        var out = new StringBuilder();
        for (char c : line.substring(0, Math.min(line.length(), headLength)).toCharArray())
            out.append(c > ' ' && c < 127 ? String.valueOf(c) : String.format("U+%04X", (int) c));
        return out.toString();
    }
}

record Totals(int declaredCount, long declaredSum, int count, long sum) {}   // 尾行写的、我方算的

final class BadFile extends RuntimeException {                       // 规则 6：整份不要只抛它
    final int lineNo;                                                // 0：不是某一行的事
    final String rawLine;                                            // 规则 5：原行和合计不进消息
    final Totals totals;                                             // 只有尾行对不上时有
    BadFile(int lineNo, String line, String why) { this(lineNo, line, why, null); }
    BadFile(int lineNo, String line, String why, Totals totals) {
        super(lineNo > 0 ? "第 " + lineNo + " 行：" + why : why);
        this.lineNo = lineNo;
        this.rawLine = line;
        this.totals = totals;
    }
}

// 规则 6：整份一个事务；(bank, serial) 建唯一约束，已有且内容相同的跳过，查到内容不同才抛 BadFile(0, "", 原因)、整份回滚
interface Ledger { void postAllInOneTransaction(String bank, List<Detail> details); }

// 规则 5：insert 一行拒收记录（含账号和金额，权限单独收，不打进普通日志），单独提交，不能和入账同一个事务
interface Rejects { void record(String file, BadFile why); }

record Statement(Header header, List<Detail> details) {}

final class StatementImport {
    static final Charset CHARSET = StandardCharsets.UTF_8;           // 规则 10：和对方约定
    static final int MAX_LINES = 100_000, MAX_LINE_CHARS = 1_000;    // 示意值，按对方的实际量定
    // 静态字段到第一次导入才初始化；要应用启动就查，把分派器做成单例对象在启动时建
    static final LineDispatcher DISPATCHER = new LineDispatcher(List.of(   // 规则 9：新行类型在这里加一项
            new Route("H|", Cuts.delimited(2), f -> new Header(Cuts.date(f[0]), Cuts.need(f[1], "[A-Z0-9]{2,12}", "银行代号"))),
            new Route("D|", Cuts.delimited(2), f -> new Detail(Cuts.need(f[0], "[A-Za-z0-9]{1,32}", "流水号"),
                    Long.parseLong(Cuts.need(f[1], "-?\\d{1,15}", "金额")))),
            new Route("T|", Cuts.fixed(8, 18), f -> new Trailer(Integer.parseInt(Cuts.need(f[0], "\\d{8}", "笔数")),
                    Long.parseLong(Cuts.need(f[1], "-?\\d{17,18}", "合计"))))),
            Set.of("H|", "D|", "T|"));                               // 规则 4、9：单独写，不从上面推

    // 规则 10：逐字符读，超长的行不会先整行进内存
    static List<String> read(Path file) throws IOException {
        List<String> lines = new ArrayList<>();
        var line = new StringBuilder();
        try (var in = new BufferedReader(new InputStreamReader(Files.newInputStream(file), CHARSET.newDecoder()))) {
            for (int c = in.read(); c >= 0 || !line.isEmpty(); c = in.read()) {
                if (c >= 0 && c != '\n') {
                    if (line.length() >= MAX_LINE_CHARS) throw new BadFile(lines.size() + 1, "", "行长超上限");
                    line.append((char) c);
                    continue;
                }
                if (lines.size() >= MAX_LINES) throw new BadFile(lines.size() + 1, "", "行数超上限");
                if (lines.isEmpty() && !line.isEmpty() && line.charAt(0) == '\uFEFF') line.deleteCharAt(0);
                if (!line.isEmpty() && line.charAt(line.length() - 1) == '\r') line.setLength(line.length() - 1);
                lines.add(line.toString());
                line.setLength(0);
            }
        } catch (CharacterCodingException e) { throw new BadFile(0, "", "编码不对，应为 " + CHARSET); }
        return lines;
    }

    // 规则 6：头、尾、流水号不重、笔数、合计全对上才返回
    static Statement check(List<String> lines) {
        Header header = null;
        Trailer trailer = null;
        List<Detail> details = new ArrayList<>();
        long sum = 0;
        Set<String> serials = new HashSet<>();                       // 重号会被入账的幂等悄悄吞掉，合计就对不上了
        for (int i = 0; i < lines.size(); i++) {                     // 规则 7：每一行都过分派器，没有静默跳过
            Rec rec = DISPATCHER.parse(lines.get(i), i + 1);
            if (trailer != null) throw new BadFile(i + 1, lines.get(i), "尾行之后还有内容");
            switch (rec) {                                           // 规则 9：不写 default，漏了新类型编不过
                case Header h -> {
                    if (i != 0) throw new BadFile(i + 1, lines.get(i), "头行只能在第一行");
                    header = h;
                }
                case Detail d -> {                                   // 进账，也算进尾行的笔数和金额
                    if (!serials.add(d.serial())) throw new BadFile(i + 1, lines.get(i), "流水号重复");
                    details.add(d);
                    try { sum = Math.addExact(sum, d.fen()); }
                    catch (ArithmeticException e) { throw new BadFile(i + 1, lines.get(i), "金额合计溢出"); }
                }
                case Trailer t -> trailer = t;
            }
            if (header == null) throw new BadFile(i + 1, lines.get(i), "第一行不是头行");
        }
        if (trailer == null) throw new BadFile(0, "", "没有尾行，文件不完整");
        var totals = new Totals(trailer.count(), trailer.sumFen(), details.size(), sum);
        String last = lines.get(lines.size() - 1);
        if (trailer.count() != details.size())                       // 规则 5：合计也不进消息，账号错进金额位时合计就是账号
            throw new BadFile(lines.size(), last, "尾行笔数与明细不符：明细 " + details.size() + " 笔", totals);
        if (trailer.sumFen() != sum) throw new BadFile(lines.size(), last, "尾行金额合计与明细不符", totals);
        return new Statement(header, List.copyOf(details));
    }

    // 调用方：整份校验过了才交给账库一次；BadFile 就是拒收，记下来再往外抛
    static void run(Path file, Ledger ledger, Rejects rejects) throws IOException {
        try {
            Statement s = check(read(file));
            ledger.postAllInOneTransaction(s.header().bank(), s.details());
        } catch (BadFile bad) {
            try { rejects.record(file.getFileName().toString(), bad); }
            catch (RuntimeException e) {                             // 规则 5：只留类名
                var lost = new IllegalStateException("拒收记录没写进去 " + e.getClass().getSimpleName());
                lost.setStackTrace(e.getStackTrace());
                bad.addSuppressed(lost);
            }
            throw bad;
        }
    }
}
```

放进 Spring Batch：整份校验和入账放在一个 tasklet 步骤里，调 `StatementImport.run`。不要把分派交给 `FlatFileItemReader` 加 `PatternMatchingComposite*`：上面两节写了，匹配不上的消息里有整行，读取器包出的异常也带原行，规则 5 做不到（后半句是按上面贴的源码推断的，没有在框架里跑过）。

### 边界情况

- 空输入或 null：空文件、只有头行都按「没有尾行」失败；只有头尾、零笔明细算合法；空行按认不出失败。参数是 null 抛空指针。
- 行首丢了、账号直接打头：消息会报出账号前几位（本例 2 位，最长 4 位）。连这几位也不许出现时，行首里的数字打码，代价是数字类型码也看不见。
- 重复或重入：账库按银行加流水号查重，重跑不重复入账。以前入过账、这次内容不同，账库抛错，本次整份回滚。流水号如果只在一个账期内唯一，唯一键要加上头行日期（接口没传，自己补），否则另一天的同号同额会被当成已入账跳过。对方重发的更正文件删掉了某几笔，账库里的旧记录还在，骨架没有处理。
- 原值的其他出口：账号错进流水号位能过格式检查，会照样交给账库，流水号有固定格式就把正则收紧。数据库唯一约束的异常消息常带键值，`Ledger` 实现要换成自己的原因再抛，不挂 cause；并发撞约束算环境出错，别换成 `BadFile`。record 的 `toString` 打出全部字段，`Detail` 加账号、户名时要重写它。
- 并发：分派表建好只读。两个进程同时导同一份文件靠账库的唯一约束挡，后到的整份回滚，重跑即可。
- 中途失败：校验阶段失败什么都没写；入账阶段失败，事务回滚。提交结果不明时拿同一份文件重跑。拒收记录没写进去时原文件要留着，修好后重跑会再记一次。
- 数量上限：`lines` 全在内存，规则 10 的两个上限按内存定。
- 长时间运行：整份一个事务，行数多了事务会很长，骨架没有处理。按批提交就做不到整份不要了；那时先写进暂存表，整份核对完再一次转正，见[读、处理、写](S01-reader-processor-writer.md)。

### 和[先切成一组有名字的字段](../x4/S07-line-tokenizer.md)合着用

- 以本页的骨架为底：分派、整份核对、入账照本页。
- 从那页取切法的规则 3（个数、长度不对就拒）、4（正则匹配整行）、5（定长问清字节还是字符）、6（引号）。定长用本页的 `Cuts.fixed` 或 `Cuts.fixedBytes`（传 `CHARSET`）；引号和正则照它 `Delimited`、`Regex` 里 `split` 的写法改成返回 `String[]`、自己核对个数的 `Cut`，放在 `Route` 上。
- 不取规则 2（字段名当合同）：它是给几种格式共用一个映射器用的。本页每种行的切法和解析写在同一项里、个数由切法核对过，按下标取就够。
- 名字以本页为准：那边抛 `BadLine(原因)` 的地方，换成本页的 `Reject(原因)`。头行是本页的一种记录，不用那页的 `headerLines` 跳过。
- 坏行处理两页不一样：本页遇第一行坏的就停，那页攒最多 100 条一起报。合着用听本页，因为跳过一行坏的接着往下走，尾行的笔数和合计必然对不上，报出来的是假原因。对方要求一次列全时，才攒：只攒解析错，有一条就整份拒收，不再做尾行核对。

### 和规格卡不一样的地方

- 规格卡要求键是精确值、重复注册即拒绝。框架用通配模式加排序挑第一个，不查重叠。业务代码听规格卡（规则 2、3）。
- 规格卡要求未命中有显式处理。框架抛错，一致；但注释前缀的行根本到不了分派器，业务代码听本页规则 7。
