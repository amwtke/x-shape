# 规格卡以外的新写法：Spring Framework 里的全部实例

[← X12 钩子](README.md)

> 由 `tools/arch_build.py` 生成，不要手改。源码 `v7.1.1 @ e800fef56002`。

共 6 处。点实例名看它的卡片：说明、逐字源码、归类依据。要写代码，看每种写法下面列的例子页。

## 前一个改完交给下一个接着改（回调返回新值）

「发出前依次补字段、签名、加密」「后一步要看到前一步的结果」「某个模块可能整个换掉这个对象」。 别用的时候：回调要能拦下整件事：用 S22。要看调用结果、要重试、要在动作前后都做事：用 S41。

照着写：[一个改完交给下一个接着改（RequestPostProcessor）](NEW-relay-rewrite.md)

**贴合（3）**

| 实例 | 解决什么 | 写错了谁来拦 |
|---|---|---|
| [BeanPostProcessor 初始化前后处理链](cases/Z01-05.md) `Z01-05` | 让别的模块在每个 bean 初始化前后改它或换成代理。 | 运行时：抛异常则创建失败；处在循环引用里的单例，别的 bean 已拿到原始对象、后处理器却把它换成包装对象时，抛 BeanCurrentlyInCreationException（allowRawInjectionDespiteWrapping 打开则放过）。返回类型不对要到使用处才暴露。 |
| [请求体/响应体改写切面（RequestBodyAdvice / ResponseBodyAdvice）](cases/Z29-06.md) `Z29-06` | 不改控制器就能在读请求体前后、写响应体前统一加工数据或补充序列化提示。 | 编译器：接口方法必须实现（RequestBodyAdviceAdapter 给默认）。运行时：返回错误类型的对象要到后续使用时才失败，框架不检查。 |
| [模拟请求构造流水线（RequestBuilder 与 RequestPostProcessor）](cases/Z31-05.md) `Z31-05` | 每次 perform 的请求要叠加全局默认值、按构造器生成，再让第三方补充认证、会话等内容。 | 编译器查签名；运行时缺 uri、无法合并的父类型会报错；后处理器返回什么不检查。 |


## 各家各出一份，框架收齐再合并使用

「页面上的公共数据由各模块提供」「各模块各自报一份清单，汇总后统一生成」「同名了以谁为准」。 别用的时候：后一个依赖前一个的结果：用接力那一行。各家只给过不过和原因：用 S22。各家做自己的事、不要返回值：用 S20。要长期挂着、合成一个生效值：用 X13 的约束聚合。

照着写：[各家各出一份，框架收齐合并（ModelInitializer）](NEW-collect-contributions.md)

**贴合（3）**

| 实例 | 解决什么 | 写错了谁来拦 |
|---|---|---|
| [AOT 工厂级贡献者（BeanFactoryInitializationAotProcessor）](cases/Z02-25.md) `Z02-25` | 构建期让各模块把运行时本要做的工厂初始化改成生成代码。 | 编译器查签名；构建时处理器抛异常会带上处理器类名包成 AotProcessingException（AotException 原样抛出）；生成代码本身的错误要到编译生成物时才暴露。 |
| [AOT 单个 Bean 的贡献者（BeanRegistrationAotProcessor）](cases/Z02-26.md) `Z02-26` | 构建期为每条 Bean 定义生成注册方法，各处理器可追加注入、生命周期等代码。 | 构建时：带实例供应器的定义、找不到构造器抛 AotBeanProcessingException。 |
| [处理方法前的 @ModelAttribute 预填模型 ModelInitializer](cases/Z26-23.md) `Z26-23` | 调用处理方法前先把公共数据放进模型。 | 运行时：处理方法要求的会话属性在会话里没有时抛异常；返回值同名不报错，后到的被丢弃。 |

