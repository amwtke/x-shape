# 单次操作设死上限，超了就停（MaxAttemptsCharSequence）

[← 返回](README.md) · [构形说明](../../../shapes/X13-limits-and-backpressure.md) · 实例 `Z25-40`，部分

现有变体都不合适：三个变体都是对跨请求的占用记账或停放。这里只管一次操作自己花了多少，超了就抛错，不归还。说它「部分」，是因为没有可填的扩展点，忘了包也没人查。

**到上限后怎么办：五种写法怎么选**

| 到上限后 | 什么时候选 | 页 |
|---|---|---|
| 让新来的等，或当场拒 | 限同时在场的个数，走一个腾一个 | [名额闸](NEW-concurrency-throttle.md) |
| 停收，下游再要时续收 | 下游要多少给多少，上游能暂停 | [按需放行](NEW-demand-backpressure.md) |
| 这一次直接失败 | 限单个请求自己的大小或步数，不跨请求记账 | [单次死上限](NEW-hard-cap.md) |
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

规则：

1. 每次操作新建计数器，不跨请求复用。
2. 计数放在最底层的必经点（读一个字符、走一个节点），不放在外层循环。
3. 子操作、递归共用同一个计数器，不许各开一个。
4. 超限抛专门的异常，整次作废，不返回半截结果。
5. 绕过计数器的入口要收掉：引擎只接收带计数的对象。

示意，已编译，未运行（Java）：

<!-- stub: record Expense(long cents) {} interface Node { List<Node> children(); boolean test(Expense e); } -->
<!-- stub: static class BudgetExceededException extends RuntimeException { BudgetExceededException(String m) { super(m); } } -->

```text
final class StepBudget {
    private int used;
    private final int max;

    StepBudget(int max) { this.max = max; }

    void step() {
        if (++used > max) {
            throw new BudgetExceededException("超过 " + max + " 步");
        }
    }
}

final class RuleEvaluator {
    boolean eval(Node node, Expense expense) {
        return walk(node, expense, new StepBudget(10_000));
    }

    private boolean walk(Node node, Expense expense, StepBudget budget) {
        budget.step();
        for (Node child : node.children()) {
            if (!walk(child, expense, budget)) {
                return false;
            }
        }
        return node.test(expense);
    }
}
```

和构形页不一样的地方：

- 不记账、不归还、不让上游变慢，超了直接失败。
- 上限由框架写死，业务没有可填的位置。
- 「必须走计数器」只是约定。
