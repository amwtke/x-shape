# 基类走完主流程，子类只管查文本（MessageSource）

[← 返回](README.md) · [规格卡](../../../shapes/S01-ops-table.md) · 实例 `Z04-20`，贴合

## 什么时候照它写

「查内容」有多种来源，但找不到怎么办、参数怎么填、要不要问上级，全系统要一致。
业务例子：审批通知文案可能存在文件、数据库或内存里，缺文案时的处理必须相同。
什么时候别用：只有一种来源、也没有兜底规则时，写一个普通查询方法。

## 框架固定的流程

对外的 `getMessage` 是 `final`。子类改不了它的步骤，但可以覆盖 `protected` 的 `getDefaultMessage` 换兜底文案。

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

1. 对外方法标 `final`，子类只实现「按键查原始内容」。
2. 查不到返回 null，不要抛异常、不要返回占位文字。否则父级和缺省值永远轮不到。
3. 两个查询方法必须读同一份数据。用同一个键各调一次，对比结果。
4. 地区回退（`zh_CN` 找不到退 `zh`）要明确写在子类或基类里，并有测试。
5. 生产环境不要打开「用代码当缺省」；带参数的文案里单引号要写两个。

示意，已编译，未运行（Java）：

```text
abstract class Texts {
    private Texts parent;
    void setParent(Texts p) { parent = p; }

    public final String text(String code, Locale locale, Object... args) {
        String t = find(code, locale, args);
        if (t == null) throw new IllegalStateException("缺文案 " + code);
        return t;
    }
    private String find(String code, Locale locale, Object[] args) {
        String raw = lookup(code, locale);                 // 子类只做这件事
        if (raw != null) {
            return args.length == 0 ? raw : new MessageFormat(raw, locale).format(args);
        }
        return parent == null ? null : parent.find(code, locale, args);
    }
    protected abstract String lookup(String code, Locale locale);
}

final class MemoryTexts extends Texts {
    private final Map<String, String> data;
    MemoryTexts(Map<String, String> data) { this.data = Map.copyOf(data); }
    protected String lookup(String code, Locale locale) {
        String t = data.get(code + "@" + locale);          // 先 zh_CN，再退 zh
        return t != null ? t : data.get(code + "@" + locale.getLanguage());
    }
}
```

和规格卡不一样的地方：

- 接口表外面套了一个骨架基类，主流程靠 `final` 锁住。
- 也可以绕开基类直接实现 `MessageSource`，那时这些保证全没有。
- 没有登记时校验。
