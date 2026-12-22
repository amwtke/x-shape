# 步骤写死，子类覆盖几步（DataBinder）

[← 返回](README.md) · [规格卡](../../../shapes/examples/P01-myluncher.md) · 实例 `Z07-12`，部分（步骤写死在 `doBind`，不是登记进来的）

## 什么时候照它写

**先选写法。** 默认直接写一个方法顺序调用，什么框架都别搭。步骤多、流程重要，都不是搭的理由。只有下表某一行的情况整条对得上，才按那一行搭；一行都对不上就别搭。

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

写入阶段，类型转换失败、setter 抛错这类字段错误收集起来记账。嵌套路径中间是 `null`（默认设置下），或关掉 `ignoreUnknownFields` 后写了不存在的字段，异常会直接抛出 `bind`。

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

规则：

1. 总方法声明为 `final`，可变的步骤单独开 `protected` 方法。能查：子类改不了顺序、删不掉步骤。
2. 子类必须提供的步骤用 `abstract`；可不提供的给默认实现。不要让子类「记得调 super」。
3. 安全类检查（字段白名单、权限）放在不可覆盖的方法里。
4. 过程中收集的错误和丢弃项放进返回值，调用方拿得到。
5. 提前返回要在结果里写明原因，不能和「成功」长得一样。

示意，已编译，未运行（Java）：

```text
record Result(List<String> errors, List<String> dropped) {
    boolean ok() { return errors.isEmpty(); }
}

abstract class RefundIntake {
    public final Result accept(Map<String, String> input) {
        Result r = new Result(new ArrayList<>(), new ArrayList<>());
        Map<String, String> data = new LinkedHashMap<>(input);
        normalize(data);
        data.keySet().removeIf(k -> {
            boolean drop = !allowedFields().contains(k);
            if (drop) r.dropped().add(k);
            return drop;
        });
        for (String f : requiredFields()) {
            if (Objects.toString(data.get(f), "").isBlank()) r.errors().add("缺少 " + f);
        }
        if (r.ok()) save(data);
        return r;
    }

    protected abstract Set<String> allowedFields();
    protected abstract Set<String> requiredFields();
    protected void normalize(Map<String, String> data) { }
    protected abstract void save(Map<String, String> data);
}
```

和规格卡不一样的地方：

- 步骤是三个方法调用，不是按顺序号排的步骤对象，加一步要改 `doBind`。
- 步骤之间靠同一个可变的 `MutablePropertyValues` 传话，前一步删掉的后一步就看不到。
- 缺必填、类型转换这类字段错误不中止，记账后继续。业务骨架里我改成「有错就不写入」，这是另一种取舍。
