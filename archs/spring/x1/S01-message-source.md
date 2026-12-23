# 基类走完主流程，子类只管查文本（MessageSource）

[← 返回](README.md) · [规格卡](../../../shapes/S01-ops-table.md) · 实例 `Z04-20`，贴合 · [直接看「照着写」](#照着写)

## 什么时候照它写

「查内容」有多种来源，但找不到怎么办、参数怎么填、要不要问上级，全系统要一致。
业务例子：审批通知文案可能存在文件、数据库或内存里，缺文案时的处理必须相同。
什么时候别用：只有一种来源、也没有兜底规则时，写一个普通查询方法。

## 框架固定的流程

对外的 `getMessage` 是 `final`。子类能覆盖 `protected` 的 `getDefaultMessage` 换兜底文案。注意下一段的 `getMessageInternal` 也是 `protected`、没加 `final`，子类覆盖它照样能改查找顺序。

<!-- src: spring-context/src/main/java/org/springframework/context/support/AbstractMessageSource.java:137-153 -->
```java
	@Override
	public final String getMessage(String code, Object @Nullable [] args, @Nullable Locale locale) throws NoSuchMessageException {
		String msg = getMessageInternal(code, args, locale);
		if (msg != null) {
			return msg;
		}
		String fallback = getDefaultMessage(code);
		if (fallback != null) {
			return fallback;
		}
		if (locale == null ) {
			throw new NoSuchMessageException(code);
		}
		else {
			throw new NoSuchMessageException(code, locale);
		}
	}
```

查找顺序：无参数走快路；有参数先解析参数再格式化；然后查公共文案，最后问父级。

<!-- src: spring-context/src/main/java/org/springframework/context/support/AbstractMessageSource.java:203-238 -->
```java
		if (!isAlwaysUseMessageFormat() && ObjectUtils.isEmpty(args)) {
			// Optimized resolution: no arguments to apply,
			// therefore no MessageFormat needs to be involved.
			// Note that the default implementation still uses MessageFormat;
			// this can be overridden in specific subclasses.
			String message = resolveCodeWithoutArguments(code, locale);
			if (message != null) {
				return message;
			}
		}

		else {
			// Resolve arguments eagerly, for the case where the message
			// is defined in a parent MessageSource but resolvable arguments
			// are defined in the child MessageSource.
			argsToUse = resolveArguments(args, locale);

			MessageFormat messageFormat = resolveCode(code, locale);
			if (messageFormat != null) {
				synchronized (messageFormat) {
					return messageFormat.format(argsToUse);
				}
			}
		}

		// Check locale-independent common messages for the given message code.
		Properties commonMessages = getCommonMessages();
		if (commonMessages != null) {
			String commonMessage = commonMessages.getProperty(code);
			if (commonMessage != null) {
				return formatMessage(commonMessage, args, locale);
			}
		}

		// Not found -> check parent, if any.
		return getMessageFromParent(code, argsToUse, locale);
```

子类要填的只有一个必填项。返回 null 表示「我这里没有」。

<!-- src: spring-context/src/main/java/org/springframework/context/support/AbstractMessageSource.java:382-382 -->
```java
	protected abstract @Nullable MessageFormat resolveCode(String code, Locale locale);
```

另一个可选项有缺省实现，缺省会转去调必填项。

<!-- src: spring-context/src/main/java/org/springframework/context/support/AbstractMessageSource.java:359-367 -->
```java
	protected @Nullable String resolveCodeWithoutArguments(String code, Locale locale) {
		MessageFormat messageFormat = resolveCode(code, locale);
		if (messageFormat != null) {
			synchronized (messageFormat) {
				return messageFormat.format(new Object[0]);
			}
		}
		return null;
	}
```

## 实现者写什么

内存版。注意它按语言地区精确匹配，只写了 `zh` 的文案，用 `zh_CN` 查不到。

<!-- src: spring-context/src/main/java/org/springframework/context/support/StaticMessageSource.java:45-56 -->
```java
	@Override
	protected @Nullable MessageFormat resolveCode(String code, Locale locale) {
		Map<Locale, MessageHolder> localeMap = this.messageMap.get(code);
		if (localeMap == null) {
			return null;
		}
		MessageHolder holder = localeMap.get(locale);
		if (holder == null) {
			return null;
		}
		return holder.getMessageFormat();
	}
```

## 写错了谁来拦

- 没实现 `resolveCode`：编译器拦。
- 最终找不到：没传缺省文案的 `getMessage` 抛 `NoSuchMessageException`（见上面第一段）；带缺省文案参数的那个重载不抛。
- 打开了「用代码当缺省文案」：缺文案不报错，直接把代码返回给用户。

<!-- src: spring-context/src/main/java/org/springframework/context/support/AbstractMessageSource.java:309-314 -->
```java
	protected @Nullable String getDefaultMessage(String code) {
		if (isUseCodeAsDefaultMessage()) {
			return code;
		}
		return null;
	}
```

静默的坑：

- 覆盖了两个方法却让它们查不同的地方：带参数和不带参数的结果会不一样。没人查。
- 带参数时走 `MessageFormat`，单引号有特殊含义，会被吃掉。不带参数时，只有子类覆盖了快路方法（像内存版那样）才原样返回；用缺省实现照样过 `MessageFormat`。所以同一种写法在两种情况下结果不同。
- 带参数时 `resolveCode` 返回的对象会被加锁后格式化，别每个请求都现做一个大对象（性能判断是推断）。

## 照着写

### 规则

1. 对外方法标 `final`，子类只实现「按键查原始内容」。检查：子类里没有第二个对外取文案的方法。
2. 子类查不到返回 null，不抛异常、不返回占位文字；缺文案的报错只在基类抛一处。检查：子类的 `lookup` 里没有 `throw`。
3. 带参数和不带参数走同一个 `lookup`、同一套格式化。检查：基类只有一处调 `lookup`、一处格式化。
4. 地区回退（`zh_CN` 找不到退 `zh`，再问上级）写在基类里，子类只做精确匹配。检查：子类里没有回退逻辑。
5. 文案里的格式写错要在装载时发现：左花括号没闭上、单引号没写成两个，都让启动失败。检查：文案写 `{0` 或 `it's` 时起不来。
6. 不开「缺文案就用代码顶上」的兜底。检查：缺文案的测试期望抛错。
7. 启动时核对必须有的代码在默认地区都查得到。检查：删掉一条文案，启动失败。
8. 先把文案渲染出来，再做发送、落库这类有副作用的事。检查：缺文案时一条通知也没发出、一条记录也没改。

### 骨架

示意，已编译，未运行（Java 21）。

<!-- skel -->
```java
import java.text.MessageFormat;
import java.util.*;

abstract class Texts {
    private final Texts parent;                 // 只能在构造时给，链不会成环

    Texts(Texts parent) { this.parent = parent; }

    // 规则 1：对外入口是 final
    public final String text(String code, Locale locale, Object... args) {
        Objects.requireNonNull(code, "code");
        Objects.requireNonNull(locale, "locale");
        String t = find(code, locale, args);
        // 规则 2：缺文案只在这里报；规则 6：不拿 code 顶替
        if (t == null) throw new NoSuchElementException("缺文案 " + code + " " + locale);
        return t;
    }

    private String find(String code, Locale locale, Object[] args) {
        // 规则 4：先语言加地区（不带脚本等后缀），再退到语言，再问上级
        String tag = locale.getCountry().isEmpty()
                ? locale.getLanguage() : locale.getLanguage() + "_" + locale.getCountry();
        String raw = lookup(code, tag);
        if (raw == null) raw = lookup(code, locale.getLanguage());
        if (raw == null) return parent == null ? null : parent.find(code, locale, args);
        // 规则 3：有参数没参数都过同一套格式化
        return new MessageFormat(raw, locale).format(args);
    }

    /** 子类只做这件事：精确匹配，没有返回 null。 */
    protected abstract String lookup(String code, String localeTag);
}

final class MemoryTexts extends Texts {
    private final Map<String, String> data;     // 键是 代码@地区

    MemoryTexts(Texts parent, Map<String, String> data) {
        super(parent);
        // 规则 5：装载时就把每条文案按格式解析一遍，写错在启动时抛
        data.forEach((key, raw) -> {
            // 单引号在 MessageFormat 里会吞掉后面的占位符，只许成对出现
            if (raw.replace("''", "").contains("'")) throw new IllegalStateException("单引号要写两个 " + key);
            try { new MessageFormat(raw); }
            catch (IllegalArgumentException e) { throw new IllegalStateException("文案格式错 " + key, e); }
        });
        this.data = Map.copyOf(data);
    }

    @Override
    protected String lookup(String code, String localeTag) { return data.get(code + "@" + localeTag); }
}

interface Mailer { void send(String to, String body); }

record Approval(String id, String approver, Locale locale) {}

final class ApprovalNotifier {
    static final Set<String> REQUIRED = Set.of("approval.pending", "approval.rejected");
    private final Texts texts;
    private final Mailer mailer;

    ApprovalNotifier(Texts texts, Mailer mailer, Locale fallbackLocale) {
        this.texts = texts;
        this.mailer = mailer;
        // 规则 7：启动时逐个取一遍，缺一个就起不来
        for (String code : REQUIRED) texts.text(code, fallbackLocale, "x");
    }

    void notifyPending(Approval a) {
        // 规则 8：先渲染，渲染失败时什么都还没发出去
        String body = texts.text("approval.pending", a.locale(), a.id());
        mailer.send(a.approver(), body);
    }
}

final class Wiring {
    static ApprovalNotifier notifier(Mailer mailer) {
        Texts shared = new MemoryTexts(null, Map.of(
                "approval.pending@zh", "审批单 {0} 等你处理",
                "approval.rejected@zh", "审批单 {0} 被驳回"));
        Texts override = new MemoryTexts(shared, Map.of("approval.pending@zh_CN", "请处理审批单 {0}"));
        return new ApprovalNotifier(override, mailer, Locale.CHINA);
    }
}
```

### 边界情况

- 空输入或 null：代码、地区为 null 直接抛；参数为空数组照样格式化。
- 参数给少了：多出来的 `{1}` 原样留在文案里，不报错；启动核对也查不出。骨架没有处理，业务里给每个代码写一条渲染测试。
- 本骨架不支持用单引号转义花括号，文案里不能出现字面的 `{`。
- 重复或重入：`text` 无状态，可反复调。同一层里重复的键在 `Map.of` 处就抛错。
- 并发：数据装载后只读；`MessageFormat` 每次新建，不共享。
- 失败或结果不明：缺文案在发送前抛。`mailer.send` 超时后是否已发出不明，骨架没有处理，业务里要按审批单号去重再重发。
- 数量或时间上限：不涉及：文案条数由配置决定，上级链深度固定在装配处。
- 长时间运行：改文案要重启；要热更新见 [改了文案不用重启](../x17/S40-message-reload.md)。
- 其他地区缺文案（如 `fr`）：启动核对只查默认地区，别的地区要么在这条链里备齐，要么请求时报错。

### 和规格卡不一样的地方

- 接口表外面套了一个骨架基类。框架只用 `final` 锁住对外入口，里面的查找方法没锁；骨架把 `find` 写成 `private`，整条流程都锁住。这里照本页：查找顺序和缺失处理不该由各个来源各写一遍。
- 框架可以绕开基类直接实现 `MessageSource`，那样这些保证全没有。业务代码听本页：来源一律继承基类。
- 框架没有登记时校验。业务代码听规格卡：必须有的东西启动时查（规则 5、7）。
