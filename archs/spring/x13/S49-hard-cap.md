# 单次操作设死上限，超了就停（MaxAttemptsCharSequence）

[← 返回](README.md) · [规格卡](../../../shapes/S49-hard-cap.md) · 实例 [`Z25-40`](cases/Z25-40.md)，部分 · [直接看「照着写」](#照着写)

属于 S49 硬上限：只管一次操作自己花了多少，超了就抛错，不归还。和旁边几个变体的区别：S26、S27、S25 都是对跨请求的占用记账或停放。说它「部分」，是因为没有可填的扩展点，忘了包也没人查。

**到上限后怎么办：五种写法怎么选**

| 到上限后 | 什么时候选 | 页 |
|---|---|---|
| 让新来的有界地等，或当场拒；长任务受理后排队 | 限同时在场的个数，走一个腾一个 | [名额闸](S48-concurrency-throttle.md) |
| 停收，下游再要时续收 | 下游要多少给多少，上游能暂停 | [按需放行](NEW-demand-backpressure.md) |
| 这一次直接失败 | 限单个请求自己的大小或步数，不跨请求记账 | [单次死上限](S49-hard-cap.md) |
| 换个地方继续收，再越一条线才拒 | 内容必须收下，内存放不下 | [越线转存](NEW-spill-to-disk.md) |
| 丢最旧的，或断开对方 | 往慢的一方推消息，不能让它拖住自己 | [丢旧或断开](NEW-drop-or-disconnect.md) |

## 什么时候照它写

一次操作的耗时或体积由外部输入决定，坏输入能让它跑很久。给每次操作一个计数器，数到上限就中止。

业务例子：审批流里让管理员写条件表达式。一次求值最多走 1 万步，超了判这次求值失败。

别用的时候：要限的是很多请求加起来的量（总并发、总额度）。单次上限挡不住。

## 框架固定的流程

上限是写死的常量：

<!-- src: spring-web/src/main/java/org/springframework/web/util/pattern/MaxAttemptsCharSequence.java:16-18 -->
```java
final class MaxAttemptsCharSequence implements CharSequence {

	private static final int MAX_ATTEMPTS = 1_000_000;
```

做法是把被匹配的字符串包一层。正则引擎每读一个字符就记一次。切子串时共用同一个计数器。

<!-- src: spring-web/src/main/java/org/springframework/web/util/pattern/MaxAttemptsCharSequence.java:41-58 -->
```java
@Override
public char charAt(int index) {
	if (this.counter.value++ >= MAX_ATTEMPTS) {
		throw new IllegalStateException(
				"Too many character access attempts encountered during pattern matching");
	}
	return this.text.charAt(index);
}

@Override
public boolean isEmpty() {
	return this.text.isEmpty();
}

@Override
public CharSequence subSequence(int start, int end) {
	return new MaxAttemptsCharSequence(this.text.substring(start, end), this.counter);
}
```

## 实现者写什么

做正则匹配的节点自己包。每次匹配新建一个，计数从零开始。

<!-- src: spring-web/src/main/java/org/springframework/web/util/pattern/RegexPathElement.java:119-121 -->
```java
String textToMatch = matchingContext.pathElementValue(pathIndex);
Matcher matcher = this.pattern.matcher(new MaxAttemptsCharSequence(textToMatch));
boolean matches = matcher.matches();
```

带约束的路径变量也一样：

<!-- src: spring-web/src/main/java/org/springframework/web/util/pattern/CaptureVariablePathElement.java:69-72 -->
```java
if (this.constraintPattern != null) {
	// TODO possible optimization - only regex match if rest of pattern matches?
	// Benefit likely to vary pattern to pattern
	Matcher matcher = this.constraintPattern.matcher(new MaxAttemptsCharSequence(candidateCapture));
```

## 写错了谁来拦

运行时超限抛 `IllegalStateException`（见上面 `charAt`）。忘了包：没有任何检查。

要当心的几处：

- 数的是「读字符次数」，不是时间。单次很贵的操作它看不见。
- 上限不能配置。
- 上限按「一次匹配」算。一个请求匹配很多条路由，总耗时会叠加（推断）。
- `toString()` 返回原始字符串。先转成字符串再匹配，就绕过了计数。

## 照着写

### 规则

1. 每次操作新建计数器，不跨请求复用。检查：连跑两次同样的输入，结果一样。
2. 计数放在最底层的必经点（走一个节点、读一个字符），不放在外层。检查：只有求值函数入口计数，且每个节点都经过它。
3. 子操作、递归共用同一个计数器。检查：递归参数传的是同一个对象。
4. 超限抛专门的异常，整次作废，调用方不能当成「条件不满足」。检查：超限的单子停在原状态。
5. 新节点类型绕不过计数：节点只是数据，只有引擎能求值。检查：加一种节点不改引擎就编译不过。
6. 递归和分配之前先查静态大小（嵌套深度、清单长度）。检查：超大输入在开始求值前就被拒。
7. 上限从配置来，启动时校验大于 0。检查：配 0 时启动失败。

### 骨架

示意，已编译，未运行（Java 21）。

<!-- skel -->
```java
import java.util.*;

record Expense(String id, long cents, String category) {}

sealed interface Node permits OverAmount, InCategory, AllOf, AnyOf {}
record OverAmount(long cents) implements Node {}
record InCategory(Set<String> categories) implements Node {}
record AllOf(List<Node> parts) implements Node {}
record AnyOf(List<Node> parts) implements Node {}

class LimitExceededException extends RuntimeException {
    LimitExceededException(String message) { super(message); }
}

record RuleLimits(int maxSteps, int maxDepth, int maxItems) {
    RuleLimits {
        // 规则 7：启动时查
        if (maxSteps <= 0 || maxDepth <= 0 || maxItems <= 0) {
            throw new IllegalArgumentException("上限必须大于 0");
        }
    }
}

final class StepBudget {
    private final int max;
    private int used;

    StepBudget(int max) { this.max = max; }

    void step() {
        if (++used > max) {
            throw new LimitExceededException("超过 " + max + " 步");   // 规则 4：专门的异常
        }
    }
}

/** 唯一的求值入口。 */
final class RuleEngine {
    private final RuleLimits limits;

    RuleEngine(RuleLimits limits) { this.limits = Objects.requireNonNull(limits); }

    /** 保存规则时调，求值前也调。规则 6：先查静态大小。 */
    void checkShape(Node node, int depth) {
        if (depth > limits.maxDepth()) {
            throw new LimitExceededException("嵌套太深");
        }
        List<Node> parts = switch (node) {
            case OverAmount a -> List.of();
            case InCategory c -> {
                requireSize(c.categories().size());
                yield List.of();
            }
            case AllOf all -> all.parts();
            case AnyOf any -> any.parts();
        };
        requireSize(parts.size());
        parts.forEach(p -> checkShape(p, depth + 1));
    }

    private void requireSize(int size) {
        if (size > limits.maxItems()) {
            throw new LimitExceededException("清单太长: " + size);
        }
    }

    boolean matches(Node rule, Expense expense) {
        checkShape(rule, 1);
        // 规则 1：每次求值一个新计数器
        return eval(rule, expense, new StepBudget(limits.maxSteps()));
    }

    // 规则 5：switch 要穷尽所有节点类型，新节点漏写编译不过
    private boolean eval(Node node, Expense e, StepBudget budget) {
        budget.step();                       // 规则 2：每个节点都从这里过
        return switch (node) {
            case OverAmount a -> e.cents() > a.cents();
            case InCategory c -> c.categories().contains(e.category());
            case AllOf all -> all.parts().stream().allMatch(p -> eval(p, e, budget));   // 规则 3
            case AnyOf any -> any.parts().stream().anyMatch(p -> eval(p, e, budget));   // 规则 3
        };
    }
}

enum Route { AUTO_PASS, MANAGER, RULE_BROKEN }

/** 调用方：审批流决定要不要主管审批。 */
final class ApprovalService {
    private final RuleEngine engine;
    private final Node needManager;

    ApprovalService(RuleEngine engine, Node needManager) {
        this.engine = engine;
        this.needManager = Objects.requireNonNull(needManager);
        engine.checkShape(needManager, 1);   // 装配时就拒掉超大的规则
    }

    Route route(Expense expense) {
        try {
            return engine.matches(needManager, Objects.requireNonNull(expense))
                    ? Route.MANAGER : Route.AUTO_PASS;
        } catch (LimitExceededException e) {
            return Route.RULE_BROKEN;        // 规则 4：不能当“不满足”放行
        }
    }

    static ApprovalService start(Node rule) {
        return new ApprovalService(new RuleEngine(new RuleLimits(10_000, 20, 1_000)), rule);
    }
}
```

### 边界情况

- 空输入或 null：规则、单据为 null 抛错；空的 `AllOf` 为真、空的 `AnyOf` 为假，保存规则时业务里要拒掉空清单。
- 重复或重入：每次求值独立，可重复。
- 并发：引擎和规则只读，计数器是局部的。规则里的集合要传不可变的。
- 失败或超时后结果不明：超限是明确失败。
- 数量或时间上限：限步数、深度、清单长度。不限时间；节点里要是调外部接口，另设超时。
- 长时间运行：不涉及：单次操作很短。

### 和规格卡不一样的地方

- 规格卡 R5、硬规则 5 要专门的错误，带项目名和上限值。框架抛 `IllegalStateException`；本页有专门异常，但深度和清单超限的消息没带上限值。听规格卡。
- 规格卡 R12 要求嵌套结构另设总个数上限。本页规则 6 只查层数和单个清单长度。听规格卡：`checkShape` 里再数节点总数。
- 规格卡 R8、硬规则 8 要求超限有计数可查。本页规则没提，`ApprovalService` 接到超限只返回 `RULE_BROKEN`。听规格卡：在这里记一次数。
- 规格卡 R14、硬规则 1 要求可配的上限另有写在代码里的天花板，层数的天花板要低于线程栈撑得住的层数。本页只查大于 0。听规格卡：`RuleLimits` 里写死天花板，超过就启动失败。
