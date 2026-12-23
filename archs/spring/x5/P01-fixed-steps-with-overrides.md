# 步骤写死，子类覆盖几步（DataBinder）

[← 返回](README.md) · [规格卡](../../../shapes/examples/P01-myluncher.md) · 实例 [`Z07-12`](cases/Z07-12.md)，部分（步骤写死在 `doBind`，不是登记进来的） · [直接看「照着写」](#照着写)

## 什么时候照它写

**先选写法。** 默认[直接写一个方法顺序调用](P01-plain-sequence.md)，什么框架都别搭。步骤多、流程重要，都不是搭的理由。只有下表某一行的情况整条对得上，才按那一行搭；一行都对不上就别搭。

| 你的情况 | 写法 | 例子页 |
|---|---|---|
| 步骤会随需求增减，来自多个模块 | 步骤登记成清单逐个跑 | [listed-steps](P01-listed-steps.md) |
| 步骤稳定，少数几步按子类型不同 | 步骤写死，子类覆盖 | [fixed-steps-with-overrides](P01-fixed-steps-with-overrides.md) |
| 步骤稳定，差异由每次调用或装配时给，几种差异要自由组合 | 步骤写死，注入策略或回调 | [fixed-steps-with-callback](P01-fixed-steps-with-callback.md) |

本页是第二种。步骤就那么几个，先后有讲究（先过滤，再校验，最后写入），不同场景只是某一步做法不同。
业务例子：退款申请入库，固定「去掉不许改的字段 → 查必填 → 写入」，商户端和客服端各自改其中一步。
别用：变化点超过两三个且要自由组合时。继承只能选一条线，改用[注入回调](P01-fixed-steps-with-callback.md)。

## 框架固定的流程

三步写在一个方法里，每步都是 `protected`，可覆盖。

<!-- src: spring-context/src/main/java/org/springframework/validation/DataBinder.java:1394-1398 -->
```java
protected void doBind(MutablePropertyValues mpvs) {
	checkAllowedFields(mpvs);
	checkRequiredFields(mpvs);
	applyPropertyValues(mpvs);
}
```

入口在进这三步之前还有一道总开关：开了声明式绑定又没配允许字段，什么都不做，直接返回。

<!-- src: spring-context/src/main/java/org/springframework/validation/DataBinder.java:1366-1373 -->
```java
public void bind(PropertyValues pvs) {
	if (shouldNotBindPropertyValues()) {
		return;
	}
	MutablePropertyValues mpvs = (pvs instanceof MutablePropertyValues mutablePropertyValues ?
			mutablePropertyValues : new MutablePropertyValues(pvs));
	doBind(mpvs);
}
```

缺必填字段不抛异常：记一个字段错误，把这个值拿掉，继续。

<!-- src: spring-context/src/main/java/org/springframework/validation/DataBinder.java:1618-1627 -->
```java
if (empty) {
	// Use bind error processor to create FieldError.
	getBindingErrorProcessor().processMissingFieldError(field, getInternalBindingResult());
	// Remove property from property values to bind:
	// It has already caused a field error with a rejected value.
	if (pv != null) {
		mpvs.removePropertyValue(pv);
		propertyValues.remove(field);
	}
}
```

写入阶段，类型转换失败、setter 抛错这类字段错误收集起来记账。关掉自动补齐（`autoGrowNestedPaths`，默认开）后嵌套路径中间是 `null`，或关掉 `ignoreUnknownFields` 后写了不存在的字段，异常会直接抛出 `bind`。

<!-- src: spring-context/src/main/java/org/springframework/validation/DataBinder.java:1645-1654 -->
```java
try {
	// Bind request parameters onto target object.
	getPropertyAccessor().setPropertyValues(mpvs, isIgnoreUnknownFields(), isIgnoreInvalidFields());
}
catch (PropertyBatchUpdateException ex) {
	// Use bind error processor to create FieldErrors.
	for (PropertyAccessException pae : ex.getPropertyAccessExceptions()) {
		getBindingErrorProcessor().processPropertyAccessException(pae, getInternalBindingResult());
	}
}
```

## 实现者写什么

`WebDataBinder` 覆盖 `doBind`，在前面加三步预处理，最后必须调回 `super`。

<!-- src: spring-web/src/main/java/org/springframework/web/bind/WebDataBinder.java:249-255 -->
```java
@Override
protected void doBind(MutablePropertyValues mpvs) {
	checkFieldDefaults(mpvs);
	checkFieldMarkers(mpvs);
	adaptEmptyArrayIndices(mpvs);
	super.doBind(mpvs);
}
```

## 写错了谁来拦

不在允许名单里的字段被删掉，只记进 `suppressedFields` 和 debug 日志。

<!-- src: spring-context/src/main/java/org/springframework/validation/DataBinder.java:1461-1468 -->
```java
if (!isAllowed(field.canonicalName())) {
	mpvs.removePropertyValue(pv);
	getBindingResult().recordSuppressedField(field.canonicalName());
	if (logger.isDebugEnabled()) {
		logger.debug("Field [" + field + "] has been removed from PropertyValues " +
				"and will not be bound, because it has not been found in the list of allowed fields");
	}
}
```

框架的坑：

- 覆盖 `doBind` 忘了调 `super.doBind`，白名单和必填检查整个没了。编译器和运行时都不拦。
- `bind` 没有返回值。字段错误、被丢弃的字段，调用方不去读 `getBindingResult()` 就当成功了。
- 总开关那条路静默返回，目标对象原封不动。

## 照着写

### 规则

1. 总方法声明为 `final`，可变的步骤单独开 `protected` 方法。检查：子类改不了顺序、删不掉步骤。
2. 子类必须提供的步骤用 `abstract`，可不提供的给默认实现，不靠「记得调 super」。检查：子类里没有必须写的 `super.` 调用。
3. 字段白名单、金额权限这类安全检查写在 `private` 方法里，子类只能声明名单。检查：覆盖任何钩子都绕不开。
4. 过程中收集的错误和丢掉的字段放进返回值。检查：结果类型里有这两项。
5. 有错就不写入，结果和「成功」区分得开，调用方必须先看它再往下走。检查：缺字段时后面的动作不执行。
6. 入参先复制再改，不动调用方的对象。检查：调用后传入的 Map 不变。
7. 子类在装配时按来源登记，重复或缺失在启动时报错。检查：少注册一个来源，启动就失败。

### 骨架

示意，已编译，未运行（Java 21）。

<!-- skel -->
```java
import java.util.*;

enum Source { MERCHANT, SUPPORT }

// 规则 4：错误和丢弃项都在结果里
record IntakeResult(boolean saved, List<String> errors, List<String> dropped) { }

interface Refunds { void insert(Source source, Map<String, String> data); }

abstract class RefundIntake {
    private final Refunds refunds;
    RefundIntake(Refunds refunds) { this.refunds = Objects.requireNonNull(refunds); }

    abstract Source source();

    // 规则 1：顺序只在这里，子类改不了
    final IntakeResult accept(Map<String, String> input) {
        if (input == null || input.isEmpty()) {
            return new IntakeResult(false, List.of("请求为空"), List.of());
        }
        // 规则 6：复制一份再改
        Map<String, String> data = new LinkedHashMap<>(input);
        normalize(data);
        List<String> dropped = dropForbidden(data);
        List<String> errors = missing(data);
        errors.addAll(extraChecks(Collections.unmodifiableMap(data)));
        // 规则 5：有错不写入
        if (!errors.isEmpty()) {
            return new IntakeResult(false, List.copyOf(errors), dropped);
        }
        refunds.insert(source(), Map.copyOf(data));
        return new IntakeResult(true, List.of(), dropped);
    }

    // 规则 3：白名单和必填检查子类碰不到
    private List<String> dropForbidden(Map<String, String> data) {
        List<String> dropped = data.keySet().stream().filter(k -> !allowedFields().contains(k)).toList();
        data.keySet().removeAll(dropped);
        data.values().removeIf(Objects::isNull);
        return dropped;
    }

    private List<String> missing(Map<String, String> data) {
        List<String> errors = new ArrayList<>();
        for (String field : List.of("orderNo", "cents")) {
            if (data.getOrDefault(field, "").isBlank()) errors.add("缺少 " + field);
        }
        return errors;
    }

    // 规则 2：必须提供的是 abstract，可选的有默认实现
    protected abstract Set<String> allowedFields();
    protected void normalize(Map<String, String> data) { }
    protected List<String> extraChecks(Map<String, String> data) { return List.of(); }
}

final class MerchantRefundIntake extends RefundIntake {
    MerchantRefundIntake(Refunds refunds) { super(refunds); }
    @Override Source source() { return Source.MERCHANT; }
    @Override protected Set<String> allowedFields() { return Set.of("orderNo", "cents"); }
    @Override protected void normalize(Map<String, String> data) {
        data.replaceAll((k, v) -> v == null ? null : v.strip());
    }
}

final class SupportRefundIntake extends RefundIntake {
    SupportRefundIntake(Refunds refunds) { super(refunds); }
    @Override Source source() { return Source.SUPPORT; }
    @Override protected Set<String> allowedFields() { return Set.of("orderNo", "cents", "reason"); }
    @Override protected List<String> extraChecks(Map<String, String> data) {
        return data.containsKey("reason") ? List.of() : List.of("客服退款要填原因");
    }
}

final class RefundService {
    private final Map<Source, RefundIntake> intakes = new EnumMap<>(Source.class);

    // 规则 7：装配时查重复和缺失
    RefundService(List<RefundIntake> all) {
        for (RefundIntake intake : all) {
            if (intakes.put(intake.source(), intake) != null) {
                throw new IllegalStateException("来源重复登记: " + intake.source());
            }
        }
        if (intakes.size() != Source.values().length) {
            throw new IllegalStateException("有来源没登记: " + intakes.keySet());
        }
    }

    String apply(Source source, Map<String, String> input) {
        IntakeResult result = intakes.get(Objects.requireNonNull(source)).accept(input);
        // 规则 5：先看结果再往下走
        if (!result.saved()) return "未受理: " + String.join("，", result.errors());
        return result.dropped().isEmpty() ? "已受理" : "已受理，忽略了字段 " + result.dropped();
    }
}
```

### 边界情况

- 空输入或 null：整个请求空返回错误；值为 null 的字段当没填。`source` 为 null 直接抛。
- 重复或重入：骨架没有处理，业务里要给订单号加唯一约束，重复提交按已受理返回。
- 并发：对象无可变状态；重复写入靠上一条的唯一约束。
- 失败或超时后结果不明：`insert` 抛错直接向外抛，调用方按订单号查一次再决定是否重提。
- 数量或时间上限：骨架没有限制字段个数和长度，在接入层限制。
- 长时间运行：不涉及：不持有跨请求状态。

### 和规格卡不一样的地方

- 步骤是固定的几个方法调用，不是带顺序号的步骤对象，加一步要改总方法。变化点只按业务类型分时照本页。
- 步骤间靠一个可变的 Map 传话，没有专门的上下文对象。照本页。
- 框架（`DataBinder`）缺字段、类型错记账后继续写入其余字段。业务代码不照框架：有错整单不写，见规则 5。
