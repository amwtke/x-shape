# X04 对接：在 Flowable 里怎么写

[← 总览](../README.md) · [构形说明](../../../shapes/X04-integration.md)

> 由 `tools/arch_build.py` 生成，不要手改。源码 `flowable-8.0.0 @ 0779d68e5a33`。

**回答的问题**：外面有许多家（渠道、设备、客户端版本），格式、能力、版本各不相同，核心逻辑怎样只写一遍？

**一句话**：在边界上把差异抹平：格式不同就各自翻译成同一种内部表示；能力不同就先协商、缺的由框架兜底；版本不同就让接口只增不改、新老互相读得懂。核心逻辑只面对抹平之后的样子。

**选之前先问自己**：是几家给的东西形状不同要翻成一种、各家会的功能不一样要先问清，还是同一份数据的格式要长期往下演进？

## 选写法

对上「需求里出现什么」那一列，就打开那一行的例子页，照它最后一节「照着写」写。

| 写法 | 需求里出现什么 | 别用的时候 | 照着写 | 这个框架里的实例 |
|---|---|---|---|---|
| **几种来源各包一层适配器，核心只认一种对象**<br>属于 S07 中立中间表示（Neutral Intermediate Representation） | 「流程变量里的结构化数据有两种库的对象」「几家电子签章的回调翻成一种审批结果」。<br>每种来源写一个翻译件。本框架的类型识别按两套库写死，还有不少地方直接用其中一套；自己写时新增一家只加一个适配器，认不出的类型当场报错，核心里不出现原生类型。 | 只有一家且不打算换：直接用。 | 这里的写法和那边一样，照 [spring 的例子页](../../../archs/spring/x4/S07-provider-adapter.md) 写 | [1 处](S07.md#几种来源各包一层适配器核心只认一种对象) |
| **对方有这个能力走快路，没有走通用路**<br>属于 S06 能力协商与回退（Capability Negotiation + Fallback） | 「有的下游能整批接收审批结果，有的只能逐条通知」。<br>能力参差，通用做法一定能做成。本框架归到这个构形的条目里没有这个变体的实例。 | 两边各有清单、要挑一个格式：改用两边求交（archs/spring/x4/S06-media-type-negotiation.md）。 | 这个框架里没有实例，照 [spring 的例子页](../../../archs/spring/x4/S06-optional-capability-interface.md) 写 | 没有 |
| **数据带版本号，读的人按版本取定义**<br>属于 S29 可扩展接口契约（Extensible Interface Contract） | 「流程改版了，在途的老单子还按旧版走」「审批事件发给几个系统，它们升级时间不一样」。<br>写完过一阵才读，读的人要知道写入时的定义。本框架归到这个构形的条目里没有主实例。借的页讲消息；在途单据照它在单据上记定义版本，老版本定义不删不改。 | 只是改个字段名、有过渡期：改名过渡（archs/spring-boot/x4/S29-renamed-config-keys.md）。 | 这个框架里没有实例，照 [spring-cloud 的例子页](../../../archs/spring-cloud/x4/S29-versioned-message.md) 写 | 没有 |
| **开放的名值设置整包存取，缺项补从严值**<br>属于 S29 可扩展接口契约（Extensible Interface Contract） | 「审批节点的扩展属性以后还会加」「老记录没有『是否要复核』这一项」「表单加了字段，老单子还要能打开」。<br>扩展项长期只增不改，整包落库再读回。本框架归到这个构形的条目里没有实例。 | 字段固定、能加列：用有类型的列。 | 这个框架里没有实例，照 [spring-security 的例子页](../../../archs/spring-security/x4/S29-open-settings-map.md) 写 | 没有 |

## 需求里还带着别的事

- 按节点类型挑一段处理代码装上 → [X01 插件：在 Flowable 里怎么写](../x1/README.md)
- 外部系统报错要映射成业务错误分支 → [X03 表驱动：在 Flowable 里怎么写](../x3/README.md)
- 发给外部系统后等回调再往下流转 → [X11 异步与延后：在 Flowable 里怎么写](../x11/README.md)
- 新版本定义发布、旧版本停用 → [X10 发布与下线：在 Flowable 里怎么写](../x10/README.md)

## 别和这些混

- 和 X01 插件：几乎总是一起用。X01 解决「多家怎么接」，X04 解决「接进来的东西怎么变成一个样」。
- S06 和 X07 的升级阶梯（S12）：S06 是事先知道对方不支持，换一条路；S12 是试了失败以后换更重的手段。

## 证据：这个框架里的全部实例

共 1 处，0 处贴合。「贴合」是固定流程、扩展点、检查三样都对得上；「部分」是缺一样，或者写法不同。每条实例有一张卡，带逐字源码。

- [S07 中立中间表示（Neutral Intermediate Representation）](S07.md)：贴合 0，部分 1
- S06 能力协商与回退（Capability Negotiation + Fallback）：没有
- S29 可扩展接口契约（Extensible Interface Contract）：没有

## 主要归在别处，但也用到它

- [旧版引擎兼容分派 Flowable5CompatibilityHandler](../x1/cases/Z01-06.md) `Z01-06` → X01/S02
- [异常到业务错误码的映射表（ErrorPropagation.mapException）](../x3/cases/Z09-02.md) `Z09-02` → X03/S23
- [按 XML 里的 type 与实现类型把用户代码装成行为或监听器](../x1/cases/Z10-02.md) `Z10-02` → X01/S02
- [表单字段类型登记表 FormTypes / AbstractFormType](../x1/cases/Z20-01.md) `Z20-01` → X01/S02
- [带版本号的周期日历解析器（AdvancedCycleBusinessCalendar + AdvancedSchedulerResolver）](../x1/cases/Z24-03.md) `Z24-03` → X01/S02
