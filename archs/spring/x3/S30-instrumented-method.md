# 一张枚举表同时决定改写哪些调用、怎样断言（InstrumentedMethod）

[← 返回](README.md) · [规格卡](../../../shapes/S30-single-source.md) · 实例 `Z13-10`，部分

## 什么时候照它写

一份清单被几处用到。加一项只想改一行，别处跟着走。
业务例子：一张「敏感操作表」：退款、改价、导出名单。拦截名单和审计判定都从它来。
别什么时候用：只有一处用到时，直接写代码。

注意：这套代理自 7.0 起已弃用，计划删除。学写法可以，别在新项目里依赖它（`RuntimeHintsAgent` 上的 `@Deprecated(forRemoval = true)`，第 35 行）。

## 框架固定的流程

一行一个被监视的 JDK 方法：哪个类、方法名、提示类别、怎样由一次调用得出断言条件。

<!-- src: spring-core-test/src/main/java/org/springframework/aot/agent/InstrumentedMethod.java:45-49 -->
```java
CLASS_FORNAME(Class.class, "forName", HintType.REFLECTION,
		invocation -> {
			String className = invocation.getArgument(0);
			return reflection().onType(TypeReference.of(className));
		}),
```

改写名单从 `values()` 生成：

<!-- src: spring-core-test/src/main/java/org/springframework/aot/agent/InvocationsRecorderClassVisitor.java:67-73 -->
```java
static {
	for (InstrumentedMethod method : InstrumentedMethod.values()) {
		MethodReference methodReference = method.methodReference();
		instrumentedMethods.add(methodReference.getClassName().replace('.', '/') +
				"#" + methodReference.getMethodName());
	}
}
```

断言时用的是同一行里的那个函数（`InstrumentedMethod.matcher`，第 358-359 行）。

## 实现者写什么

加一行枚举之外，还要手写一个桥方法。两边靠命名约定对上：类名小写加方法名。

<!-- src: spring-core-test/src/main/java/org/springframework/aot/agent/InvocationsRecorderClassVisitor.java:116-119 -->
```java
private String rewriteMethodName(String owner, String methodName) {
	int classIndex = owner.lastIndexOf('/');
	return owner.substring(classIndex + 1).toLowerCase(Locale.ROOT) + methodName;
}
```
<!-- src: spring-core-test/src/main/java/org/springframework/aot/agent/InstrumentedBridgeMethods.java:47-57 -->
```java
public static Class<?> classforName(String className) throws ClassNotFoundException {
	Class<?> result = null;
	try {
		result = Class.forName(className);
	}
	finally {
		RecordedInvocation invocation = RecordedInvocation.of(InstrumentedMethod.CLASS_FORNAME).withArguments(className).returnValue(result).build();
		RecordedInvocationsPublisher.publish(invocation);
	}
	return result;
}
```

枚举是包内可见的，框架使用者不能加行。

## 写错了谁来拦

枚举构造参数少了，编译器拦。桥方法漏写、名字拼错、签名不对，编译期**不查**：要到改写后的调用点真正执行时才出错（`NoSuchMethodError`，由 JVM 链接规则推断）。

改写按「类名#方法名」认。直接调用只认两种指令：

<!-- src: spring-core-test/src/main/java/org/springframework/aot/agent/InvocationsRecorderClassVisitor.java:81-94 -->
```java
	if (isOpcodeSupported(opcode) && shouldRecordMethodCall(owner, name)) {
		String instrumentedMethodName = rewriteMethodName(owner, name);
		mv.visitMethodInsn(INVOKESTATIC, INSTRUMENTED_CLASS, instrumentedMethodName,
				rewriteDescriptor(opcode, owner, name, descriptor), false);
		isTransformed = true;
	}
	else {
		super.visitMethodInsn(opcode, owner, name, descriptor, isInterface);
	}
}

private boolean isOpcodeSupported(int opcode) {
	return Opcodes.INVOKEVIRTUAL == opcode || Opcodes.INVOKESTATIC == opcode;
}
```

拦不住的几种：

- 直接调用接口方法走另一种指令，登记了也不会被记录。方法引用（如 `Class::forName`）走另一段代码 `visitInvokeDynamicInsn`，同样会改写。
- 字节码里写的归属类是子类时对不上名字，静默漏记。
- 同名重载全被改写，少写一个重载的桥方法就在运行时出错（推断）。

## 照着写

规则：

1. 清单只写一份，名单、分发、文档都遍历它生成。
2. 每行把「这项特有的判断」一起带上，不在别处按名字 `switch`。
3. 不能从表生成的另一半（实现方法），不用命名约定对齐；让行直接持有函数引用。
4. 做不到第 3 条时，写一个测试遍历全表，断言每行都能找到实现。
5. 匹配不上的调用要能看见（计数或日志）。

示意，已编译，未运行（Java）：

```text
record Ctx(String user, Set<String> roles, long cents) {}
final class Actions {   // 实现方法；少写一个，下面的表编译不过
    static void refund(Ctx c) {}  static void reprice(Ctx c) {}  static void export(Ctx c) {}
}
enum SensitiveOp {
    REFUND("退款", c -> c.roles().contains("finance"), c -> "退款 " + c.cents(), Actions::refund),
    REPRICE("改价", c -> c.roles().contains("ops"),    c -> "改价为 " + c.cents(), Actions::reprice),
    EXPORT("导出名单", c -> c.roles().contains("admin"), c -> "导出 by " + c.user(), Actions::export);

    final String title;
    final Predicate<Ctx> allowed;
    final Function<Ctx, String> audit;
    final Consumer<Ctx> action;

    SensitiveOp(String title, Predicate<Ctx> allowed, Function<Ctx, String> audit, Consumer<Ctx> action) {
        this.title = title; this.allowed = allowed; this.audit = audit; this.action = action;
    }
}

final class Guard {
    static void run(SensitiveOp op, Ctx c, Consumer<String> log) {
        if (!op.allowed.test(c)) throw new SecurityException("无权" + op.title);
        boolean ok = false;
        try { op.action.accept(c); ok = true; }
        finally { log.accept(op.audit.apply(c) + (ok ? "" : "（失败或结果不明）")); }
    }
    static List<String> menu() {                       // 文档也从同一张表出
        return Arrays.stream(SensitiveOp.values()).map(o -> o.title).toList();
    }
}
```

和规格卡不一样的地方：

- 只有一部分产物从表派生；桥方法是另一份手写清单，靠命名对齐。
- 没有覆盖断言：本页没找到逐项核对桥方法是否存在的启动或编译检查。
