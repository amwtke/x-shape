# 各种行格式先切成一组有名字的字段（LineTokenizer）

[← 返回](README.md) · [规格卡](../../../shapes/S07-neutral-ir.md) · 实例 [`Z11-05`](cases/Z11-05.md)，贴合 · [直接看「照着写」](#照着写)

## 什么时候照它写

同一类数据从几家来，行格式不一样：逗号分隔、定长、一行一条的文本。后面的校验和入账只想写一遍。
业务例子：对账入账，甲行给 CSV，乙行给定长文件，丙行给日志式文本，入账逻辑共用一套。
什么时候别用：差别在报文结构（嵌套的 JSON、XML）而不是一行怎么切，每家写一个转换器直接翻成业务对象，见[各种登录凭据先翻成一种对象](../../spring-security/x4/S07-credential-to-one-form.md)。

## 框架固定的流程

所有分隔符、定长、正则的切法都走同一段 `tokenize`：传进来的是 `null` 当空串，切，非严格模式下补齐或截掉，个数不对抛错，装成 `FieldSet`。

<!-- src: spring-batch-infrastructure/src/main/java/org/springframework/batch/infrastructure/item/file/transform/AbstractLineTokenizer.java:96-121 -->
```java
@Override
public FieldSet tokenize(@Nullable String line) {

	if (line == null) {
		line = "";
	}

	List<String> tokens = new ArrayList<>(doTokenize(line));

	// if names are set and strict flag is false
	if (names.length != 0 && !strict) {
		adjustTokenCountIfNecessary(tokens);
	}

	String[] values = tokens.toArray(new String[0]);

	if (names.length == 0) {
		return fieldSetFactory.create(values);
	}
	else if (values.length != names.length) {
		throw new IncorrectTokenCountException(names.length, values.length, line);
	}
	return fieldSetFactory.create(values, names);
}

protected abstract List<String> doTokenize(String line);
```

两处静默：没设字段名（`names` 为空）就不核对个数，也不能按名字取；`setStrict(false)` 时少的补空串、多的截掉，不报错。

单行映射只有两步，后一步只看得到 `FieldSet`：

<!-- src: spring-batch-infrastructure/src/main/java/org/springframework/batch/infrastructure/item/file/mapping/DefaultLineMapper.java:30-34 -->
```java
@SuppressWarnings("DataFlowIssue")
@Override
public T mapLine(String line, int lineNumber) throws Exception {
	return fieldSetMapper.mapFieldSet(tokenizer.tokenize(line));
}
```

读文件的一侧，`FlatFileItemReader` 默认把 `#` 开头的行当注释丢掉（`setComments` 可改）。切或映射抛的异常被包成 `FlatFileParseException`，带行号，消息里是整行原文：

<!-- src: spring-batch-infrastructure/src/main/java/org/springframework/batch/infrastructure/item/file/FlatFileItemReader.java:264-270 -->
```java
try {
	return lineMapper.mapLine(line, lineCount);
}
catch (Exception ex) {
	throw new FlatFileParseException("Parsing error at line: " + lineCount + " in resource=["
			+ resource.getDescription() + "], input=[" + line + "]", ex, line, lineCount);
}
```

## 实现者写什么

继承 `AbstractLineTokenizer` 只写 `doTokenize`，或直接用自带的三种，再写一个 `FieldSetMapper`。

定长按 `substring` 切，列号数的是 Java 字符，不是字节。严格模式查行长；有不封顶的末列时不查过长。

<!-- src: spring-batch-infrastructure/src/main/java/org/springframework/batch/infrastructure/item/file/transform/FixedLengthTokenizer.java:100-131 -->
```java
	lineLength = line.length();

	if (lineLength < maxRange && isStrict()) {
		throw new IncorrectLineLengthException("Line is shorter than max range " + maxRange, maxRange, lineLength,
				line);
	}

	if (!open && lineLength > maxRange && isStrict()) {
		throw new IncorrectLineLengthException("Line is longer than max range " + maxRange, maxRange, lineLength,
				line);
	}

	for (Range range : ranges) {

		int startPos = range.getMin() - 1;
		int endPos = range.getMax();

		if (lineLength >= endPos) {
			token = line.substring(startPos, endPos);
		}
		else if (lineLength >= startPos) {
			token = line.substring(startPos);
		}
		else {
			token = "";
		}

		tokens.add(token);
	}

	return tokens;
}
```

正则用 `find()`：匹配行里任意一段就算数。没匹配上返回空列表，不抛错；之后靠个数核对，非严格模式下整行变成一组空串。

<!-- src: spring-batch-infrastructure/src/main/java/org/springframework/batch/infrastructure/item/file/transform/RegexLineTokenizer.java:54-67 -->
```java
@Override
protected List<String> doTokenize(String line) {
	Matcher matcher = pattern.matcher(line);
	boolean matchFound = matcher.find();

	if (matchFound) {
		List<String> tokens = new ArrayList<>(matcher.groupCount());
		for (int i = 1; i <= matcher.groupCount(); i++) {
			tokens.add(matcher.group(i));
		}
		return tokens;
	}
	return Collections.emptyList();
}
```

一个文件里混着几种记录（头、明细、尾）时，用 `PatternMatchingCompositeLineTokenizer` 按整行匹配到的模式选切法；一个都不匹配抛 `IllegalStateException`。

## 写错了谁来拦

- 编译期：继承基类不写 `doTokenize` 编不过。
- 启动时：正则为空、分隔符为 null 构造就抛，分隔符是空串要走到 `afterPropertiesSet` 才拦；定长的列范围给空数组不查。`DefaultLineMapper` 作为 Spring bean 时缺任一件启动失败。字段名和映射器要的名字对不对得上，不查。
- 运行时：字段个数、行长不符抛异常（仅严格模式，且个数要设了字段名才查）；取不存在的字段名抛 `IllegalArgumentException`。

## 照着写

### 规则

1. 后面的映射和入账只收切好的字段组，不读原始行，不按来源分支。检查：映射方法的入参里没有行字符串和来源代号。
2. 字段名是两边的合同：不许空、不许重，每种格式都要给全映射要的名字，装配时查。检查：某格式少一个名字，启动失败。
3. 个数或长度不对就拒绝，不开补空和截断；对方真有可选尾列，另立一种格式。检查：少一列的行报错。
4. 正则必须匹配整行，匹配不上单独报错。检查：行首多两个字符的行被拒。
5. 定长先问清宽度按字节还是按字符；按字节时含中文的行要按字节切。检查：拿带中文户名的样例行，逐字段对值。
6. 分隔符格式要处理引号，引号没闭合整行拒绝。检查：缺一个右引号的行报错。
7. 跳哪些行写在格式声明里（表头几行、什么前缀算注释），别吃缺省。检查：以 `#` 开头的数据行不会消失。
8. 报错带来源、行号、原因，不带整行内容（里面有账号和金额）。检查：异常消息和日志里搜不到账号。

### 骨架

示意，已编译并跑过下面列的用例（Java 21）。它按整份拒收处理坏行；定长按字节宽度切。

<!-- skel -->
```java
import java.io.*;
import java.math.BigDecimal;
import java.nio.charset.*;
import java.nio.file.*;
import java.time.LocalDate;
import java.time.format.DateTimeFormatter;
import java.util.*;
import java.util.regex.*;
class BadLine extends RuntimeException { BadLine(String why) { super(why); } } // 规则 8：原因里不带行内容
record Fields(Map<String, String> values) {                 // 规则 1：所有格式切完都是它
    String get(String name) { return Objects.requireNonNull(values.get(name), "没有字段 " + name); } }
abstract class Tokenizer {
    final List<String> names;
    Tokenizer(List<String> names) {                         // 规则 2：名字不许空、不许重
        this.names = List.copyOf(names);   // 下面：空名、重名、没有名字都不让起
        if (names.isEmpty() || names.stream().anyMatch(String::isBlank) || new HashSet<>(names).size() != names.size())
            throw new IllegalStateException("字段名不合格 " + names);
    }
    final Fields tokenize(String line) {                    // 固定流程：切、核对个数、按名字装
        List<String> t = split(line);
        if (t.size() != names.size())                       // 规则 3：不补空、不截断
            throw new BadLine("字段数应为 " + names.size() + "，实为 " + t.size());
        Map<String, String> m = new LinkedHashMap<>();
        for (int i = 0; i < names.size(); i++) m.put(names.get(i), t.get(i).strip());   return new Fields(Map.copyOf(m));
    }
    protected abstract List<String> split(String line);
}
final class Delimited extends Tokenizer {
    private final char sep;
    Delimited(char sep, String... names) { super(List.of(names)); this.sep = sep; }
    protected List<String> split(String line) {
        List<String> out = new ArrayList<>(); var f = new StringBuilder(); boolean quoted = false, closed = false;
        for (int i = 0; i < line.length(); i++) {
            char c = line.charAt(i);
            if (quoted) {
                if (c != '"') f.append(c); else if (i + 1 < line.length() && line.charAt(i + 1) == '"') { f.append('"'); i++; }
                else { quoted = false; closed = true; }
            } else if (c == sep) { out.add(f.toString()); f.setLength(0); closed = false; }
            else if (closed || (c == '"' && !f.isEmpty())) throw new BadLine("引号位置不对"); // 规则 6
            else if (c == '"') quoted = true; else f.append(c);
        }
        if (quoted) throw new BadLine("引号没有闭合");        // 规则 6
        out.add(f.toString()); return out;
    }
}
final class FixedBytes extends Tokenizer {
    private final Charset charset; private final int[] widths;
    FixedBytes(Charset charset, int[] widths, String... names) {
        super(List.of(names));
        if (widths.length != names.length) throw new IllegalStateException("宽度和字段名个数不同");
        this.charset = charset; this.widths = widths.clone();
    }
    protected List<String> split(String line) {             // 规则 5：按对方约定的字节宽度切
        byte[] b = line.getBytes(charset);
        int total = Arrays.stream(widths).sum();   if (b.length != total) throw new BadLine("行长应为 " + total + " 字节，实为 " + b.length);
        List<String> out = new ArrayList<>(); int at = 0;
        for (int w : widths) {
            String s = new String(b, at, w, charset);
            if (s.indexOf('\uFFFD') >= 0) throw new BadLine("字段边界切开了一个汉字");
            out.add(s); at += w; }
        return out;
    }
}
final class Regex extends Tokenizer {
    private final Pattern pattern;
    Regex(String regex, String... names) {
        super(List.of(names));
        pattern = Pattern.compile(regex);
        if (pattern.matcher("").groupCount() != names.length) throw new IllegalStateException("分组数和字段名个数不同"); }
    protected List<String> split(String line) {
        Matcher m = pattern.matcher(line);
        if (!m.matches()) throw new BadLine("整行不匹配");    // 规则 4：matches，不用 find
        return java.util.stream.IntStream.rangeClosed(1, m.groupCount()).mapToObj(i -> Objects.requireNonNullElse(m.group(i), "")).toList();
    }
}
record Entry(String account, BigDecimal amount, LocalDate date) {}  record Format(Tokenizer tokenizer, Charset charset, int headerLines) {}
final class EntryMapper {                                   // 规则 1：只认 Fields，不知道来自哪家
    static final Set<String> NEEDS = Set.of("account", "amount", "date");
    static Entry map(Fields f) {
        String account = f.get("account"), amount = f.get("amount");
        if (account.isEmpty()) throw new BadLine("account 为空");
        if (!amount.matches("-?\\d{1,15}(\\.\\d{1,2})?")) throw new BadLine("amount 不是金额");
        try {
            return new Entry(account, new BigDecimal(amount), LocalDate.parse(f.get("date"), DateTimeFormatter.BASIC_ISO_DATE));
        } catch (java.time.format.DateTimeParseException e) { throw new BadLine("date 不是日期"); }
    }
}
final class StatementReader {
    private final Map<String, Format> formats;
    StatementReader(Map<String, Format> formats) {          // 装配：缺字段启动就失败
        this.formats = Map.copyOf(formats);
        this.formats.forEach((bank, fm) -> {                // 规则 2：映射要的名字每种格式都得给
            if (!fm.tokenizer().names.containsAll(EntryMapper.NEEDS))
                throw new IllegalStateException(bank + " 缺字段，需要 " + EntryMapper.NEEDS); }); }
    List<Entry> read(String bank, Path file) throws IOException {
        Format fm = formats.get(bank);             if (fm == null) throw new IllegalArgumentException("没有登记的银行 " + bank);
        List<Entry> out = new ArrayList<>();       List<String> errors = new ArrayList<>();
        try (BufferedReader in = Files.newBufferedReader(file, fm.charset())) { // 编码不对直接抛错
            int no = 0;
            for (String line; (line = in.readLine()) != null && errors.size() < 100; ) {
                if (++no <= fm.headerLines()) continue;     // 规则 7：只按声明的行数跳表头，不认注释符
                try { out.add(EntryMapper.map(fm.tokenizer().tokenize(line))); }
                catch (BadLine e) { errors.add("第 " + no + " 行：" + e.getMessage()); } // 规则 8
            }
        }
        if (!errors.isEmpty()) throw new IOException(bank + " 对账文件整份拒收 " + errors);   return out;
    }
}
class ReconJob {                                            // 调用方
    static StatementReader wire() {
        Charset gbk = Charset.forName("GBK"), utf8 = StandardCharsets.UTF_8;
        return new StatementReader(Map.of(
            "A", new Format(new Delimited(',', "account", "amount", "date", "memo"), utf8, 1),
            "B", new Format(new FixedBytes(gbk, new int[] {10, 8, 12, 8}, "account", "name", "amount", "date"), gbk, 0),
            "C", new Format(new Regex("(\\d{8})\\|ACC=(\\w+)\\|AMT=([-.\\d]+)", "date", "account", "amount"), utf8, 0)));
    }
    BigDecimal importAndSum(StatementReader reader, String bank, Path file) throws IOException {
        return reader.read(bank, file).stream().map(Entry::amount).reduce(BigDecimal.ZERO, BigDecimal::add); } }
```

跑过的内存版用例（测试代码没进仓库，文件写在临时目录）：引号内带分隔符和双写引号；`#` 开头的数据行保留；少列、多列、空行、引号不闭合、闭合引号后多字、金额带字母、日期越界；用错编码读（UTF-8 格式读 GBK 中文会抛错，反过来不一定）；定长的超长、过短、切开汉字；正则不匹配；装配时字段重名、缺字段、分组数不对。

### 边界情况

- 空文件：返回空清单。要靠对方的总笔数和总金额核对，不能把空当成功（骨架没有处理）。空行按坏行处理。
- 重复或重入：读取器没有状态，可以重读；同一文件导两次要靠业务唯一键挡（骨架没有处理）。
- 并发：格式表装配后不改，切和映射不写共享状态。
- 失败：有坏行就整份拒收，最多收 100 条原因，不返回半份。编码不对、解不出来时直接抛错（不带行号）；有些错配解得出来、只是变成乱码（实测 UTF-8 写的含中文定长行按 GBK 读照样通过），骨架没有处理，要和对方约定编码、拿样例行核对中文字段。
- 上限：单行长度和总行数骨架没有限制；大文件要改成分批交给下游，整份拒收就得先过一遍校验。
- 字段里带换行（引号跨行）：骨架按坏行拒绝。框架里要换 `DefaultRecordSeparatorPolicy`。
- 长时间运行、结果不明：不涉及，只读本地文件。

### 和[按行内容分派解析器](../x1/S02-dispatch-by-line-pattern.md)合着用

- 一个文件里混着头行、明细、尾行时，以那页的骨架为底；本页取规则 3、4、5、6，把切法写在那页 `Route` 的 `cut` 上。
- 本页的切法类带字段名、返回 `Fields`，不能直接搬。分隔和定长用那页 `Cuts` 的 `delimited`、`fixed`（按字符）、`fixedBytes`（按字节，字符集和读文件的传同一个）；要引号或正则时，把本页 `Delimited`、`Regex` 的 `split` 改成 `Cut`：收去掉行首的 `body`，返回 `String[]`，个数自己核对。
- 本页 `tokenize` 里的 `strip()` 那页没有，要去首尾空格就自己加。不取本页规则 2，理由见那页同一节。
- 名字以那页为准：本页抛 `BadLine(原因)` 的地方换成那页的 `Reject(原因)`。头行在那页是一种记录，不按 `headerLines` 跳。
- 坏行处理：单独用本页时攒最多 100 条一起报；合着用时听那页，遇第一行坏的就停，因为跳过一行坏的接着走，尾行的笔数和合计必然对不上。对方要求一次列全时，照那页同一节的办法攒。两种都是整份不要。

### 和规格卡不一样的地方

- 规格卡要求规范表示由中心拥有、有固定类型。这里中间形式是「名字到字符串」，类型和必填在后面的映射器里才定。业务代码默认听规格卡：映射器出来的 `Entry` 才算规范对象，下游只收它。
- 框架的缺省是严格模式开、`#` 当注释、正则找子串。个数核对照本页规则 3（和缺省一致）；注释和正则这两条照本页规则 4、7，理由是对账文件丢一行、错认一行都是账不平。
