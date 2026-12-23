# 一张枚举表同时决定改写哪些调用、怎样断言（InstrumentedMethod）

[← 返回](README.md) · [规格卡](../../../shapes/S30-single-source.md) · 实例 [`Z13-10`](cases/Z13-10.md)，部分 · [直接看「照着写」](#照着写)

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

枚举构造参数少了，编译器拦。桥方法漏写、名字拼错、签名不对，编译期**不查**：要到改写后的调用点真正执行时才出错（`NoSuchMethodError`，依据 JVM 规范 §5.4.3.3 的方法解析规则，没有运行）。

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
- 同名重载全被改写，少写一个重载的桥方法同样到运行时才出错（改写只比类名和方法名，桥方法按完整签名解析）。

## 照着写

### 规则

1. 敏感操作清单只有一个枚举；名单、文档、权限判断、分发都从它出。检查：别处没有操作名的字符串常量。
2. 每项特有的东西（角色、参数检查、审计内容、调哪个服务）写在行里，别处不按枚举 `switch`。检查：加一项只改枚举和基线。
3. 实现用函数引用挂在行上，不靠类名加方法名的约定对齐（框架里桥方法漏写要到运行时才报）。检查：删掉服务方法，编译不过。
4. 对外编号显式写在行里，不用 `ordinal()` 和枚举名；启动时查重。检查：调换两行顺序，编号不变。
5. 已发布编号只增不删，和基线核对。检查：删一行，启动失败。
6. 认不出的编号拒绝并记下来（框架里对不上的调用静默漏记）。检查：传错编号能在日志里看到。
7. 执行前记一条「开始」，执行后记结果；抛异常记「结果不明」。检查：让服务抛错，日志有两条。

### 骨架

示意，已编译，未运行（Java 21）。

<!-- skel -->
```java
import java.util.*;
import java.util.function.*;
import java.util.stream.*;

record Ctx(String user, Set<String> roles, String orderId, String requestId, long cents) {
    Ctx {
        roles = Set.copyOf(roles);
        if (user == null || user.isBlank() || orderId == null || orderId.isBlank()
                || requestId == null || requestId.isBlank())
            throw new IllegalArgumentException("缺少用户、订单号或请求号");
    }
}
interface Payments { void refund(String orderId, long cents, String requestId); }
interface Pricing { void reprice(String orderId, long cents, String requestId); }
interface Exports { void export(String orderId, String requestId); }
record Services(Payments payments, Pricing pricing, Exports exports) {}
interface AuditLog { void write(String line); }

// 规则 1：清单只此一份
enum SensitiveOp {
    REFUND("S001", "退款", "finance", c -> c.cents() > 0, c -> "金额 " + c.cents(),
            (s, c) -> s.payments().refund(c.orderId(), c.cents(), c.requestId())),
    REPRICE("S002", "改价", "ops", c -> c.cents() > 0, c -> "新价 " + c.cents(),
            (s, c) -> s.pricing().reprice(c.orderId(), c.cents(), c.requestId())),
    EXPORT("S003", "导出名单", "admin", c -> true, c -> "范围 " + c.orderId(),
            (s, c) -> s.exports().export(c.orderId(), c.requestId()));

    // 规则 4：编号显式声明
    final String code, title, role;
    // 规则 2：特有的判断和内容随行走
    final Predicate<Ctx> valid;
    final Function<Ctx, String> detail;
    // 规则 3：实现是编译期检查的函数
    final BiConsumer<Services, Ctx> action;

    SensitiveOp(String code, String title, String role, Predicate<Ctx> valid,
                Function<Ctx, String> detail, BiConsumer<Services, Ctx> action) {
        this.code = code; this.title = title; this.role = role;
        this.valid = valid; this.detail = detail; this.action = action;
    }
}

final class Catalog {
    // 规则 4：重复编号在这里抛出
    static final Map<String, SensitiveOp> BY_CODE = Arrays.stream(SensitiveOp.values())
            .collect(Collectors.toUnmodifiableMap(o -> o.code, o -> o));

    // 规则 5：基线是已发布的编号，只追加
    static void verify(Set<String> published) {
        Set<String> gone = new TreeSet<>(published);
        gone.removeAll(BY_CODE.keySet());
        if (!gone.isEmpty()) throw new IllegalStateException("已发布编号不见了: " + gone);
    }

    // 规则 1：文档和菜单也从清单生成
    static String document() {
        return Arrays.stream(SensitiveOp.values())
                .map(o -> o.code + " " + o.title + " 需要角色 " + o.role)
                .collect(Collectors.joining("\n"));
    }
}

final class Guard {
    private final Services services;
    private final AuditLog audit;

    Guard(Services services, AuditLog audit) {   // 装配：启动时对基线
        Catalog.verify(Set.of("S001", "S002", "S003"));
        this.services = Objects.requireNonNull(services);
        this.audit = Objects.requireNonNull(audit);
    }

    void run(String code, Ctx c) {
        SensitiveOp op = code == null ? null : Catalog.BY_CODE.get(code);
        // 规则 6：认不出要留痕
        if (op == null) {
            audit.write("未知操作 " + code + " by " + c.user());
            throw new IllegalArgumentException("未知操作");
        }
        if (!c.roles().contains(op.role)) {
            audit.write("拒绝 " + op.code + " by " + c.user());
            throw new SecurityException("无权" + op.title);
        }
        if (!op.valid.test(c)) {
            audit.write("参数不合法 " + op.code + " by " + c.user());
            throw new IllegalArgumentException(op.title + "参数不合法");
        }
        String head = op.code + " " + c.requestId() + " " + c.user() + " " + op.detail.apply(c);
        // 规则 7：先记开始，再记结果
        audit.write("开始 " + head);
        boolean ok = false;
        try {
            op.action.accept(services, c);
            ok = true;
        } finally {
            audit.write((ok ? "成功 " : "结果不明 ") + head);
        }
    }
}

final class RefundController {   // 调用方
    private final Guard guard;
    RefundController(Guard guard) { this.guard = guard; }

    void refund(String user, Set<String> roles, String orderId, String requestId, long cents) {
        guard.run(SensitiveOp.REFUND.code, new Ctx(user, roles, orderId, requestId, cents));
    }
}
```

### 边界情况

- 空输入或 null：用户、订单号、请求号缺失在构造时拒绝；编号为 null 按未知处理。
- 重复或重入：请求号传给下游，由下游按它去重。下游不支持时骨架没有处理，业务里要自己存去重记录。
- 并发：清单只读。同一订单并发退款，要由支付服务控总额，骨架没有处理。
- 失败或超时后结果不明：记「结果不明」，按请求号查下游后再决定，不换号重发。
- 数量或时间上限：导出条数上限骨架没有处理，业务里要限。
- 长时间运行：大名单导出改异步任务。
- 导出物对账：`document()` 的结果如果入库，逐字比较的测试骨架没有写，业务里要加。
- 审计写失败：「开始」写不进去就不执行；「结果」写不进去会盖掉原异常，业务里要自己兜住并告警。

### 和规格卡不一样的地方

- 框架只有一部分产物从清单派生，桥方法是另一份手写的。**听规格卡**：每个展开点都要处理清单的每一项，缺了让构建或启动失败。
- 框架没有覆盖检查和编号基线。**听规格卡**：已发布编号只追加，导出物和重新生成的结果逐字比较。
- 本页角色写成字符串。团队有角色枚举时改用枚举，没有别的需要照本页的地方。
