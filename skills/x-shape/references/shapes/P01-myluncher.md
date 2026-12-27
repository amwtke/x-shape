<!-- 由 tools/build_skill.py 从 shapes/examples/P01-myluncher.md 生成，不要手改。原文：https://github.com/amwtke/x-shape/blob/master/shapes/examples/P01-myluncher.md -->

# MyLuncher 顺序步骤链：源码走读

> 仓库：https://github.com/amwtke/MyLuncher｜实例：仓库自带的密码校验示例（`src/main/java/example/password`）
> 下面的代码块逐字摘自所标位置，只统一去掉了缩进；块与块之间跳过的行没有贴出来。

## 这个构形是什么

把一件事拆成几个步骤，引擎按声明的顺序挨个执行，步骤之间只通过一个共享的上下文对象传话。

<!-- gen:what:begin -->
- **生活里**：体检：按体检单上的顺序一项项做，结果都写在同一张单子上。
- **业务里**：密码校验的八道检查；下单前的一串校验与计算；报文的解析→校验→转换→落库。
- **属于**：[X05 步骤链与撤销](X05-steps-and-undo.md)，按固定顺序一步步做，失败按相反顺序退回。同一个构形下的其它变体：[S08 可逆步骤梯](S08-reversible-step-ladder.md)、[S09 作用域资源](S09-scoped-resource.md)。
- **下面三节怎么读**：第 1 节看框架固定了什么流程；第 2 节看一个真实的实现者只写了哪些代码；第 3 节看写错的时候由谁拦下，这决定了哪些规则可以交给机器检查。
<!-- gen:what:end -->

什么时候用，业务文档里出现下面的信号：

- 一件事被写成「先……再……最后……」，每一步做一小块，步骤数在需求变化时会增减。
- 前面的步骤产生的中间结果，后面的步骤要读（例如累积的错误列表、已算出的值）。
- 某些情况下可以提前结束，或者需要整体跳过某几步，而不想在每个步骤里各写一遍判断。

只有「先……再……最后……」这半句、步骤固定、都由自己写的，不用搭这套，[一个方法顺序调用](https://github.com/amwtke/x-shape/blob/master/archs/spring/x5/P01-plain-sequence.md) 就够。要搭的五种情形（步骤会增减、别的模块要加、要按单跳过、好几处提前得出结论、要统一记录每步的结果）见 [X05](X05-steps-and-undo.md) 的「它是业务逻辑的默认骨架」。

框架这边（固定的流程）：

- 按优先级整数升序排列步骤，逐个调用；
- 统一的跳过过滤（上下文里的 ignore 列表）和提前结束的判断；
- 任一步抛异常时记入上下文并中止。

业务这边（要填的扩展点）：

- 每个步骤一个类，实现 `process(context)`，用 `@SortOrder` 标出顺序；
- 一个上下文类，装步骤之间要传的数据；
- 一个让引擎发现步骤的 marker 接口。

## 1. 框架这边：固定的流程
<!-- src: MyLuncher/src/main/java/runtime/processor/baseservice/AbstractService.java:22-50 -->
```java
protected <C extends ProcessorContext, P extends Processor<C>> void innerRun(
        List<P> processors, C processContext) throws ProcessorException {
    if (processContext == null) {
        log.error(getServiceName() + "->ProcessContext is null!");
        return;
    }
    processors = processors.stream().sorted(Comparator.comparing(Processor::getPriority)).collect(Collectors.toList());
    for (P processor : filterProcessors(processors, processContext)) {
        if (processor.getPriority() != PROCESSOR_IGNORED) {
            try {
                long begin = System.currentTimeMillis();
                log.info(">>> begin run:" + processor.getProcessorName());
                processor.process(processContext);
                log.info("<<< end run:" + processor.getProcessorName() + "<<< takes:" + (System.currentTimeMillis() - begin) + "ms.");
                if (processContext.isFinished()) {
                    break;
                }
            } catch (ProcessorException | RuntimeException ex) {
                String processorName = processor.getProcessorName();
                if (processorName == null || processorName.isBlank()) {
                    processorName = processor.getClass().getName();
                }
                processContext.logError(processorName, ex);
                throw ex;
            }
        }
    }
    processContext.setFinished(true);
}
```
<!-- src: MyLuncher/src/main/java/runtime/processor/baseservice/AbstractService.java:52-60 -->
```java
protected <P extends Processor<C>, C extends ProcessorContext> List<P> filterProcessors(List<P> processors, C processContext) {
    List<Integer> ignoreProcessorList = processContext.getIgnoreProcessorList();
    if (ignoreProcessorList == null || ignoreProcessorList.isEmpty()) {
        return processors;
    }
    return processors.stream()
            .filter(p -> !ignoreProcessorList.contains(p.getPriority()))
            .collect(Collectors.toList());
}
```
读法：

- 排序在循环之前由引擎做：`Comparator.comparing(Processor::getPriority)` 一行按优先级整数升序排好，步骤自己不知道前后是谁。
- 循环体只做一件事：`processor.process(processContext)`。所有步骤收到的是同一个 `processContext`，这是步骤之间唯一的通道。
- 统一跳过在 `filterProcessors`：上下文里的 `ignoreProcessorList` 装的是优先级整数，命中就整步不调用；优先级等于 `PROCESSOR_IGNORED` 的步骤同样被跳过（`MyLuncher/.../AbstractService.java:30` 的 `PROCESSOR_IGNORED` 判断）。
- 提前结束：`processContext.isFinished()` 为真就 `break`；循环正常走完时由最后一行 `setFinished(true)` 收尾。
- 异常：`catch` 里 `processContext.logError(processorName, ex)` 记入上下文后 `throw ex`，循环到此中止。引擎里没有撤销前面步骤的代码。

## 2. 业务这边：仓库里的例子写了什么

密码校验示例把「校验一个密码」拆成八步：必填、长度、允许字符、禁用词、字母、数字、符号，最后一步汇总结果。顺序集中写在一个常量类里。

<!-- src: MyLuncher/src/main/java/example/password/PasswordValidationConstant.java:10-17 -->
```java
public static final int PROCESS_REQUIRED = 10;
public static final int PROCESS_LENGTH = 20;
public static final int PROCESS_ALLOWCHAR = 30;
public static final int PROCESS_FORBIDDEN_WORD = 40;
public static final int PROCESS_REQUIRE_LETTER = 50;
public static final int PROCESS_REQUIRE_DIGIT = 60;
public static final int PROCESS_REQUIRE_SYMBOL = 70;
public static final int PROCESS_RESULT = 80;
```
<!-- src: MyLuncher/src/main/java/example/password/PasswordValidationProcessor.java:8-10 -->
```java
public interface PasswordValidationProcessor
        extends DefaultProcessor<PasswordValidationResult, PasswordValidationContext> {
}
```
<!-- src: MyLuncher/src/main/java/example/password/processor/PasswordLengthProcessor.java:11-27 -->
```java
@SortOrder(PROCESS_LENGTH)
public final class PasswordLengthProcessor implements PasswordValidationProcessor {
    @Override
    public void process(PasswordValidationContext context) {
        if (!context.hasPasswordInput()) {
            return;
        }

        int length = context.getPassword().length();
        if (length < PasswordPolicy.MIN_LENGTH || length > PasswordPolicy.MAX_LENGTH) {
            context.reject(
                    PasswordViolationCode.INVALID_LENGTH,
                    "Password length must be between " + PasswordPolicy.MIN_LENGTH
                            + " and " + PasswordPolicy.MAX_LENGTH);
        }
    }
}
```
<!-- src: MyLuncher/src/main/java/example/password/processor/PasswordValidationResultProcessor.java:10-18 -->
```java
@SortOrder(PROCESS_RESULT)
public final class PasswordValidationResultProcessor implements PasswordValidationProcessor {
    @Override
    public void process(PasswordValidationContext context) {
        context.successfullyFinishedAndSetResult(new PasswordValidationResult(
                context.getViolations().isEmpty(),
                context.getViolations()));
    }
}
```
<!-- src: MyLuncher/src/main/java/runtime/processor/defaultprocessor/DefaultProcessorContext.java:22-26 -->
```java
public void successfullyFinishedAndSetResult(R object) {
    this.getProcessorResult().setResult(object);
    this.getProcessorResult().setSuccessful(true);
    this.setFinished(true);
}
```
读法：

- 顺序扩展点：`@SortOrder(PROCESS_LENGTH)` 把这一步放在 20；相邻常量的值相差 10。
- 发现扩展点：`PasswordValidationProcessor` 是空的 marker 接口，只用来固定泛型参数（结果类型和上下文类型），所有步骤类实现它。
- 步骤只管自己那一块：`PasswordLengthProcessor` 在没有输入时 `return`（跳过本步），长度不合规就调 `context.reject(...)` 把违规记进上下文，不抛异常、不决定整体结果。
- 汇总步骤放在最后：`PasswordValidationResultProcessor` 读 `context.getViolations()`，调 `successfullyFinishedAndSetResult`，该方法把结果设成成功并 `setFinished(true)`（`MyLuncher/.../DefaultProcessorContext.java:24-25` 的 `setSuccessful(true)`、`setFinished(true)`）。

## 3. 检查：写错了谁来拦

自动发现步骤时，收集器在实例化每个候选类时做检查，不合格就抛 `ProcessorCollectionException`；管线构造时检查步骤列表非空。

<!-- src: MyLuncher/src/main/java/runtime/processor/collector/ProcessorCollector.java:209-212 -->
```java
if (candidate.isMemberClass() && !Modifier.isStatic(candidate.getModifiers())) {
    throw new ProcessorCollectionException(
            "Processor '" + candidate.getName() + "' must be a top-level or static class");
}
```
<!-- src: MyLuncher/src/main/java/runtime/processor/collector/ProcessorCollector.java:223-226 -->
```java
} catch (NoSuchMethodException ex) {
    throw new ProcessorCollectionException(
            "Processor '" + implementation.getName()
                    + "' must declare a no-argument constructor", ex);
```
<!-- src: MyLuncher/src/main/java/runtime/processor/defaultprocessor/ProcessorPipeline.java:22-25 -->
```java
private ProcessorPipeline(Collection<? extends DefaultProcessor<R, C>> processors) {
    if (processors.isEmpty()) {
        throw new IllegalArgumentException("At least one processor is required");
    }
```
读法：

- 挡住的写错：步骤类是非 static 的内部类，或者没有无参构造。这两类问题在 `PasswordValidator` 的静态字段初始化时（`MyLuncher/.../PasswordValidator.java:8` 的 `ProcessorPipeline.forProcessorType`）就暴露，不会拖到运行校验时。
- 管线里一个步骤都没有，也在构造时被 `IllegalArgumentException` 挡住。
- 优先级重复不检查：收集器排序时先按优先级、相同再按类名（`MyLuncher/.../ProcessorCollector.java:66` 的 `thenComparing`），重复的值不报错。
- 步骤是否只通过上下文传话，摘录里没有对应的检查，这一条只靠写法约定。`@SortOrder` 缺省时 `getPriority()` 返回 0（`MyLuncher/.../DefaultProcessor.java:14` 的 `sortOrder == null ? 0`），也不报错。
- 引擎本身没有回滚：步骤抛异常后循环中止，已经执行的步骤不会被撤销；同步入口在 `catch` 里把结果标为不成功（`MyLuncher/.../DefaultProcessorService.java:23` 的 `setSuccessful(false)`）。

## 4. 元素对照

| 构形的元素 | 仓库里的位置 |
|---|---|
| 固定流程：按优先级升序排列 | `MyLuncher/.../AbstractService.java:28` 的 `Comparator.comparing(Processor::getPriority)` |
| 固定流程：逐步调用，共享上下文 | `MyLuncher/.../AbstractService.java:34` 的 `processor.process(processContext)` |
| 固定流程：统一跳过 | `MyLuncher/.../AbstractService.java:52-60` 的 `filterProcessors`；`:30` 的 `PROCESSOR_IGNORED` |
| 固定流程：提前结束、异常中止 | `MyLuncher/.../AbstractService.java:36-38` 的 `isFinished`；`:44-45` 的 `logError`、`throw ex` |
| 扩展点：步骤类与顺序 | `MyLuncher/.../PasswordLengthProcessor.java:11` 的 `@SortOrder(PROCESS_LENGTH)` |
| 扩展点：顺序常量集中声明 | `MyLuncher/.../PasswordValidationConstant.java:10-17` 的 `PROCESS_REQUIRED` 到 `PROCESS_RESULT` |
| 扩展点：上下文 | `MyLuncher/.../PasswordValidationContext.java:9-10` 的 `PasswordValidationContext` |
| 扩展点：发现用的 marker 接口 | `MyLuncher/.../PasswordValidationProcessor.java:8` 的 `PasswordValidationProcessor` |
| 规则：收集器校验 | `MyLuncher/.../ProcessorCollector.java:209-212` 的 `isMemberClass`；`:223-226` 的 `NoSuchMethodException` |
| 规则：步骤列表非空 | `MyLuncher/.../ProcessorPipeline.java:23-24` 的 `processors.isEmpty()` |
| 规则：优先级不查重 | 只靠约定；排序见 `MyLuncher/.../ProcessorCollector.java:66` 的 `thenComparing` |

## 5. 与内核构形的关系

- 内核里最接近的是顺序步骤一类：蓝牙初始化阶段表、CPU 热插拔状态阶梯、DRM 提交尾部；对照见 [existing-shapes-in-kernel.md 第 1 章](https://github.com/amwtke/x-shape/blob/master/shapes/existing-shapes-in-kernel.md)。
- 顺序的来源不同：这里是运行时按 `@SortOrder` 整数排序；该文档列出的内核对应物，顺序多取自数组下标、枚举序或函数体内的语句顺序。
- 跳过的写法不同：这里由框架按上下文的 ignore 列表统一过滤；该文档记录蓝牙的跳过写在步骤函数体内。
- 失败的处理不同：这里异常记入上下文后中止，没有撤销；带撤销、逆序回滚的内核写法是 [S08 可逆步骤梯](S08-reversible-step-ladder.md)。
- 「所有步骤都执行」与「第一个认领的处理」是两回事，后者对应 [S04 认领链](S04-claim-chain.md)，该文档第 1.4 节有判据。
