# 全部检查问完，原因一次列全（DataBinder）

[← 返回](README.md) · [规格卡](../../../shapes/S22-hook-verdict-stack.md) · 实例 [`Z07-09`](cases/Z07-09.md)，贴合 · [直接看「照着写」](#照着写)

## 什么时候照它写

一次提交要过好几道互相独立的检查，用户希望一次看到所有问题，而不是改一个报一个。
例子：提交订单时，收货地址、购买数量、发票抬头、优惠券分别由不同模块检查。
别什么时候用：第一个不过就该停，比如后面的检查要花钱或很慢（用 [首个拒绝即停](S22-exclude-filter.md)）；检查时要占资源（用 [带收尾的否决](S22-handler-interceptor.md)）。

## 框架固定的流程

挂上的校验器挨个调，全部往同一个结果对象里记错，不短路：

<!-- src: spring-context/src/main/java/org/springframework/validation/DataBinder.java:1681-1694 -->
```java
	public void validate(Object... validationHints) {
		Object target = getTarget();
		Assert.state(target != null, "No target to validate");
		BindingResult bindingResult = getBindingResult();
		// Call each validator with the same binding result
		for (Validator validator : getValidatorsToApply()) {
			if (!ObjectUtils.isEmpty(validationHints) && validator instanceof SmartValidator smartValidator) {
				smartValidator.validate(target, bindingResult, validationHints);
			}
			else if (validator != null) {
				validator.validate(target, bindingResult);
			}
		}
	}
```

调完不自己抛。调用方 `close()` 时有错才抛：

<!-- src: spring-context/src/main/java/org/springframework/validation/DataBinder.java:1703-1708 -->
```java
	public Map<?, ?> close() throws BindException {
		if (getBindingResult().hasErrors()) {
			throw new BindException(getBindingResult());
		}
		return getBindingResult().getModel();
	}
```

读法：

- 循环里没有 `try`。一个校验器抛错，后面的不再问，调用方拿到的是异常，不是已经记下的那份错误清单。
- 没有校验器时循环不执行，不会多出任何错误，校验这一步等于通过。
- 不调 `close()`、也不看 `hasErrors()`，错误就没人理。

## 实现者写什么

实现 `Validator` 的 `supports` 和 `validate`。框架自带的按类型包装：

<!-- src: spring-context/src/main/java/org/springframework/validation/TypedValidator.java:42-50 -->
```java
	@Override
	public boolean supports(Class<?> clazz) {
		return this.supports.test(clazz);
	}

	@Override
	public void validate(Object target, Errors errors) {
		this.validate.accept(this.targetClass.cast(target), errors);
	}
```

实现者只往传进来的 `Errors` 里记错，不返回值。

## 写错了谁来拦

挂载时查一次类型对不对得上：

<!-- src: spring-context/src/main/java/org/springframework/validation/DataBinder.java:789-796 -->
```java
	private void assertValidators(@Nullable Validator... validators) {
		Object target = getTarget();
		for (Validator validator : validators) {
			if (validator != null && (target != null && !validator.supports(target.getClass()))) {
				throw new IllegalStateException("Invalid target for Validator [" + validator + "]: " + target);
			}
		}
	}
```

目标对象还没建出来时（`target != null` 不成立）这一步跳过，而 `validate` 里也不再调 `supports`。

另外可以按条件排除校验器，被排除的静默不跑：

<!-- src: spring-context/src/main/java/org/springframework/validation/DataBinder.java:847-851 -->
```java
	public List<Validator> getValidatorsToApply() {
		return (this.excludedValidators != null ?
				this.validators.stream().filter(validator -> !this.excludedValidators.test(validator)).toList() :
				Collections.unmodifiableList(this.validators));
	}
```

顺序就是挂载顺序，没有顺序号，没有重名检查。

## 照着写

### 规则

1. 全部检查器都问完，不短路。检查：两个检查器都不过时，返回两条原因。
2. 每个检查器返回自己的裁决 `Pass` 或 `Reject`，不共用可写的结果对象。检查：检查器接口没有传入错误列表的参数。
3. 检查器抛错或返回 `null`，记成一条拒绝，日志带名字，其余照问。检查：第一个抛错，第二个仍被调，结果是拒绝。
4. 每条原因带检查器名、字段、给用户看的话。检查：返回里三样都有。
5. 合并规则只在钩子点写一次：有一条原因就拒绝，全部通过才做不可逆动作，扣减仍要原子。检查：有原因时不建单。
6. 名字和顺序号在登记处给、启动查重，原因按顺序号排。检查：同样输入两次，原因顺序一致。
7. 没人挂时的裁决是必填参数。检查：订单钩子传 `Reject`。
8. 检查器只读、互不依赖；后一道要靠前一道通过才能跑的，写进同一个检查器。（不在骨架里）

### 骨架

示意，已编译，未运行（Java 21）。

<!-- skel -->
```java
import java.util.*;

record Order(String id, String address, int quantity) {}

record Problem(String field, String message) {
    Problem {
        Objects.requireNonNull(field);
        Objects.requireNonNull(message);
    }
}

// 规则 2：每个检查器返回自己的裁决
sealed interface Verdict {
    record Pass() implements Verdict {}
    record Reject(List<Problem> problems) implements Verdict {
        public Reject {
            problems = List.copyOf(problems);
            if (problems.isEmpty()) throw new IllegalArgumentException("拒绝必须带原因");
        }
    }
}

interface OrderCheck {
    Verdict check(Order order);
}

record Registration(String name, int order, OrderCheck check) {}

// 规则 4：谁、哪个字段、什么话
record Violation(String checkName, String field, String message) {}

interface Log {
    void info(String message);

    void error(String message, Throwable cause);
}

final class SubmitChecks {
    private final List<Registration> entries;
    private final Verdict onEmpty;
    private final Log log;

    SubmitChecks(List<Registration> registrations, Verdict onEmpty, Log log) {
        // 规则 6：查重并排序
        Set<String> names = new HashSet<>();
        Set<Integer> orders = new HashSet<>();
        for (Registration r : registrations) {
            if (!names.add(r.name()) || !orders.add(r.order())) {
                throw new IllegalStateException("名字或顺序号重复：" + r.name());
            }
        }
        this.entries = registrations.stream()
                .sorted(Comparator.comparingInt(Registration::order)).toList();
        // 规则 7：缺省值必填
        this.onEmpty = Objects.requireNonNull(onEmpty);
        this.log = Objects.requireNonNull(log);
    }

    /** 返回空列表表示通过。 */
    List<Violation> evaluate(Order order) {
        List<Violation> all = new ArrayList<>();
        if (entries.isEmpty()) {
            collect(all, "(无检查)", onEmpty);
        }
        // 规则 1：问完所有，不 break
        for (Registration r : entries) {
            Verdict v;
            try {
                v = Objects.requireNonNull(r.check().check(order), "检查返回了 null");
            } catch (RuntimeException ex) {
                // 规则 3：出错记一条拒绝，继续
                log.error("检查 " + r.name() + " 出错，订单 " + order.id(), ex);
                v = new Verdict.Reject(List.of(new Problem("", "有一项校验暂时无法完成，请稍后再试")));
            }
            collect(all, r.name(), v);
        }
        if (!all.isEmpty()) log.info("订单 " + order.id() + " 被拒：" + all);
        return List.copyOf(all);
    }

    private static void collect(List<Violation> all, String name, Verdict v) {
        if (v instanceof Verdict.Reject(List<Problem> problems)) {
            for (Problem p : problems) {
                all.add(new Violation(name, p.field(), p.message()));
            }
        }
    }
}

interface OrderStore {
    boolean reserveAndSave(Order order);
}

final class SubmitOrderService {
    private final SubmitChecks checks;
    private final OrderStore store;

    SubmitOrderService(SubmitChecks checks, OrderStore store) {
        this.checks = checks;
        this.store = store;
    }

    List<Violation> submit(Order order) {
        List<Violation> violations = checks.evaluate(order);
        // 规则 5：有一条就拒绝
        if (!violations.isEmpty()) return violations;
        // 规则 5：检查通过后，占库存和落单是一步原子操作
        return store.reserveAndSave(order)
                ? List.of()
                : List.of(new Violation("inventory", "quantity", "库存不足"));
    }
}
final class Wiring {
    static SubmitChecks orderChecks(OrderCheck address, OrderCheck quantity, Log log) {
        return new SubmitChecks(List.of(
                new Registration("address", 10, address),
                new Registration("quantity", 20, quantity)),
                new Verdict.Reject(List.of(new Problem("", "下单校验未就绪"))), log);
    }
}
```

### 边界情况

- 空清单：按声明的缺省值。订单为 `null` 或字段没填：入口先保证对象非空；字段缺失由检查器自己判。
- 重复提交：检查只读可重跑；`reserveAndSave` 要按订单号幂等。
- 并发：清单不可变；超卖靠 `reserveAndSave` 的原子性。
- 原因太多：骨架不截断。批量导入这类要设上限。
- 检查器很慢：全部问完意味着耗时相加，骨架没有超时，也没有并行。
- 抛 `Error`：不捕，整个请求失败。

### 和规格卡不一样的地方

- 规格卡的合并例子是首个非通过即停或取最严。全部问完并汇总属于取最严的一种，**听规格卡**：合并规则在钩子点声明一次。
- Spring 让校验器写进共享的 `Errors`，没有顺序号，抛错整次中断，空清单即通过。这四处都**听规格卡**和本页规则，不照框架。
