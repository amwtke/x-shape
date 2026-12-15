# X02 自注册与装配：就地声明，集中收集，按序拉起

<!-- gen:head:begin -->
> **回答的问题**：系统由许多部件组成：加一个部件要改几处？启动时谁先谁后？每个租户要不要各起一份？
> **变体**：[S32 自注册](S32-self-registration.md)、[S14 依赖就绪与聚合装配](S14-deferred-readiness.md)、[S17 每租户实例](S17-per-tenant-instance.md)
> **对应的设计模式**：没有直接对应的；沾边的有单例、工厂方法、中介者
> **也叫**：依赖注入容器（IoC）、类路径扫描、自动配置、服务发现（ServiceLoader）、注解加注解处理器
<!-- gen:head:end -->

## 这个形是什么

<!-- gen:what:begin -->
部件在自己的文件里声明「我存在」，框架在构建期或启动时把所有声明收集成清单，再按级别或依赖顺序统一初始化。加部件只加一个文件，没有人手写总清单。

**生活里的例子**

- 运动会报名：各班自己填报名表，组委会汇总成秩序册，按项目顺序点名。
- 新员工入职：各自填表交上来，人事汇总，再按部门安排培训。
- 装修进场：水电先做，木工等水电验收完再进。

**业务里的例子**

- 新增定时任务、消息消费者、校验器、接口时，只写一个类加一个注解。
- 启动时先连数据库和配置中心，再起消费者，最后才对外提供服务。
- 多租户系统里每个商户各有一份配置和缓存。

**业务文档里出现这些说法，就该想到它**：「新增一个……只需要」「自动发现」「启动顺序」「依赖……就绪」「每个租户一份」「不用改配置」
<!-- gen:what:end -->

## 你早就见过它

<!-- gen:seen:begin -->
**Linux 内核里**：`module_init` 与各级 `*_initcall`、`-EPROBE_DEFER`、`pernet_operations`。详见下面「Linux 内核里」一节。

**业界软件里最常见的几处**（每一行都对照官方文档或官方源码核对过）：

| 软件 | 在哪里 | 怎么对上的 | 变体 |
|---|---|---|---|
| [Spring](compare/spring.md) | `@Component`、`ClassPathBeanDefinitionScanner` | 类上加一个注解，启动时的类路径扫描就把它收成 bean 定义，没有人手写总清单。 | S32 |
| [Spring Boot](compare/spring-boot.md) | `AutoConfiguration.imports`（在 META-INF/spring/ 下） | 每个 jar 自带一份类名清单，启动时汇总；2.7 引入，3.0 起不再读 spring.factories 里的旧键。 | S32 |
| [Python 生态](compare/python.md) | Flask `@app.route()`、Celery `@app.task`、Django `@admin.register()` | 函数或类在定义处用装饰器声明自己，框架把它记进自己的表，不用另写总清单。 | S32 |
| [Python 生态](compare/python.md) | pytest 的命名约定（`test_*.py`、`*_test.py`、`test` 前缀函数） | 用例不用登记，文件和函数名符合约定就会被收集。 | S32 |
| [Spark](compare/spark.md) | `ServiceLoader.load(classOf[DataSourceRegister])` | 数据源 jar 在 META-INF/services 里自带一行声明，放到 classpath 上就会被发现。 | S32 |
| [MySQL](compare/mysql.md) | `mysql_declare_plugin` 与 `mysql_declare_plugin_end` | 每个插件在自己的源文件里声明一张描述符数组，以全零项结尾，服务器加载时读取。 | S32 |

<details>
<summary>全部 22 处对照：Spring 4、Spring Boot 5、Redis 1、Kafka 1、MySQL 2、Node.js 1、Python 4、Spark 2、Elasticsearch 2（点开看）</summary>

写着「部分对应」的行，是只对上一部分，差在哪里写在同一格里。出处链接在各软件的对照页。

| 软件 | 在哪里 | 怎么对上的 | 变体 |
|---|---|---|---|
| [Spring](compare/spring.md) | `@Component`、`ClassPathBeanDefinitionScanner` | 类上加一个注解，启动时的类路径扫描就把它收成 bean 定义，没有人手写总清单。 | S32 |
| [Spring](compare/spring.md) | `CandidateComponentsIndexer`、`META-INF/spring.components` | 注解处理器在编译期生成候选组件索引，启动时免扫描；6.1 起已弃用并标记待删。 | S32 |
| [Spring](compare/spring.md) | `@DependsOn` | 部分对应：容器按声明的依赖先建被依赖的 bean，但顺序在启动前算好，没有「稍后重试」。 | S14 |
| [Spring](compare/spring.md) | `@RequestScope`、`Scope.registerDestructionCallback()` | 部分对应：每个请求各有一份 bean 实例，作用域结束时回调登记的销毁动作，只是按请求划分不按租户。 | S17 |
| [Spring Boot](compare/spring-boot.md) | `AutoConfiguration.imports`（在 META-INF/spring/ 下） | 每个 jar 自带一份类名清单，启动时汇总；2.7 引入，3.0 起不再读 spring.factories 里的旧键。 | S32 |
| [Spring Boot](compare/spring-boot.md) | `spring.factories` 的 `ApplicationListener` 键、`SpringApplication.addListeners()` | 部分事件早于上下文创建，监听器不能靠 `@Bean`；各 jar 在 spring.factories 声明，启动时统一收集。 | S32 |
| [Spring Boot](compare/spring-boot.md) | `ApplicationRunner`、`CommandLineRunner` | 声明成 bean 就会被收集，在 ApplicationStartedEvent 之后统一调用，可用 `@Order` 排序。 | S32 |
| [Spring Boot](compare/spring-boot.md) | `@AutoConfigureAfter`、`@AutoConfigureBefore` | 部分对应：自动配置类之间声明先后，框架排序；只决定 bean 定义的先后，不决定创建先后。 | S14 |
| [Spring Boot](compare/spring-boot.md) | `@ConditionalOnBean`、`@ConditionalOnMissingBean` | 部分对应：依赖的 bean 已定义才装配，所以文档建议只用在自动配置类上，保证排在用户定义之后。 | S14 |
| [Redis](compare/redis.md) | `RedisModule_OnLoad()`、`RedisModule_Init()` | 部分对应：模块加载时自己报上名字和版本并登记命令，但加载哪些模块由 `loadmodule` 配置集中列出。 | S32 |
| [Kafka](compare/kafka.md) | Connect 的 `plugin.path` 与 `plugin.discovery` | 插件 jar 放进目录就被发现，可靠 META-INF/services 清单自注册；3.6 起可配置发现方式。 | S32 |
| [MySQL](compare/mysql.md) | `mysql_declare_plugin` 与 `mysql_declare_plugin_end` | 每个插件在自己的源文件里声明一张描述符数组，以全零项结尾，服务器加载时读取。 | S32 |
| [MySQL](compare/mysql.md) | `sys_var(&all_sys_vars, ...)` 构造函数 | 每个 Sys_var_* 静态对象构造时把自己接到全局变量链上，加变量不用改总清单。 | S32 |
| [Node.js 生态](compare/nodejs.md) | NestJS `@Injectable()`、`@Controller()`、`@Module()` | 部分对应：类上用装饰器声明身份，容器据此装配，但仍要在 `@Module` 的清单里列出。 | S32 |
| [Python 生态](compare/python.md) | Flask `@app.route()`、Celery `@app.task`、Django `@admin.register()` | 函数或类在定义处用装饰器声明自己，框架把它记进自己的表，不用另写总清单。 | S32 |
| [Python 生态](compare/python.md) | 标准库 `importlib.metadata.entry_points()` 与 pytest 的 `pytest11` | 各个包在打包元数据里各自声明，pytest 启动时按 `pytest11` 入口点收集插件。 | S32 |
| [Python 生态](compare/python.md) | pytest 的命名约定（`test_*.py`、`*_test.py`、`test` 前缀函数） | 用例不用登记，文件和函数名符合约定就会被收集。 | S32 |
| [Python 生态](compare/python.md) | Django `AppConfig.ready()` 与 `AppRegistryNotReady` | 部分对应：注册表分三步建成，全部 app 与模型导入完才逐个调 `ready()`，过早依赖注册表会抛异常。 | S14 |
| [Spark](compare/spark.md) | `ServiceLoader.load(classOf[DataSourceRegister])` | 数据源 jar 在 META-INF/services 里自带一行声明，放到 classpath 上就会被发现。 | S32 |
| [Spark](compare/spark.md) | `spark.sql.extensions`、`spark.plugins` | 部分对应：扩展类自己描述要注入什么，但类名要在配置里列出来才会加载。 | S32 |
| [Elasticsearch](compare/elasticsearch.md) | `plugin-descriptor.properties`、`PluginDescriptor` 的 `classname` | 每个插件自带描述文件，声明自己的入口类，加插件不改总清单。 | S32 |
| [Elasticsearch](compare/elasticsearch.md) | `NamedWriteableRegistry`、`Plugin.getNamedWriteables()` | 各模块和插件各自贡献「类别加名字」条目，汇成一张读取器表。 | S32 |

</details>
<!-- gen:seen:end -->

## 用起来是什么样

### 框架管什么
- 新增一个启动任务、一个消息处理器、一种报表规则，只需要新增一个类，不用去改任何总清单或配置文件（S32）。
- 启动时按阶段统一收集所有声明，逐一执行；同一阶段内谁先谁后，框架给出一条确定的规则，不靠猜（S32）。
- （S14）某个任务发现自己依赖的东西还没准备好，框架负责把它先挂起，等依赖就绪后整单重新尝试，业务代码不用自己睡眠等待或轮询。
- （S17）多租户场景下，框架在每个租户建立和销毁时，按登记顺序逐个调用各模块的建立、拆除函数；销毁时反过来，先建的后拆。
- 框架统一记录每个任务的名字、结果、耗时，出问题时能按名字临时屏蔽某一个。
- 框架给出清单的起点和终点，不需要有人手写「一共有几个」。

### 你写什么
- 一个类，声明自己是一个启动任务，并标明属于哪个阶段，比如先连数据库和配置中心，再预热缓存，最后对外开放（S32）。大概几十行。
- （S14）任务发现依赖缺失时，返回一个带原因的「稍后再试」，不是抛异常，也不是空转等待。
- （S17）每个模块提供「建租户」和「拆租户」两个回调，租户相关的数据只能通过框架给的句柄存取，不能放在模块的静态字段里。
- 要临时关掉某个任务时，写进配置里的一个屏蔽名单，按类名匹配，不用删代码。

### 写错了谁来拦
| 写错的情况 | 谁来拦 | 内核里的做法 |
|---|---|---|
| 必须实现的入口方法签名不对 | 编译器 | `include/linux/init.h:261` 的 `static_assert(__same_type(initcall_t, &fn))` 在编译期检查入口和声明的类型是否一致 |
| 声明了编号却没给大小，或者反过来 | 启动时校验 | `net/core/net_namespace.c:1375-1381` 的 `WARN_ON(!!ops->id ^ !!ops->size)` 发现不成对就返回 `-EINVAL` |
| 任务执行完没有把自己改动的执行环境还原（比如加了锁忘解锁） | 运行时检查 | `init/main.c:1388` 的 `preemption imbalance` 在每个入口返回后比较抢占计数，不一致就 `WARN` 并强行改回去 |
| 依赖一直不就绪，永远挂起等待 | 运行时检查 | `drivers/base/dd.c:296-299` 的 `driver_deferred_probe_check_state` 在超时后把「稍后再试」改成 `-ETIMEDOUT`，不再无限等 |
| 同一个任务名字登记了两次 | 只能靠评审 | 内核里也只靠约定：`include/linux/init.h:202` 的 `__initcall_id` 让同一个函数登记两次也不会重名，两次都会执行，没有报错 |
| 同一阶段内的顺序被业务代码偷偷依赖 | 只能靠评审 | 内核里也只靠约定：`include/linux/init.h:188` 的注释写着同一阶段内的顺序由链接顺序决定，没有任何检查 |
| 任务执行失败，没人知道 | 只能靠评审 | 内核里也只靠约定：`init/main.c:1444` 的 `do_one_initcall(initcall_from_entry(fn))` 调用处没有接住返回值，启动不会因为某个任务失败而中止 |

这张表里「编译器」「启动时校验」「运行时检查」这三类，落地成业务框架时都应当做成 `build()` 时的检查或者测试。「只能靠评审」的三条是内核的现状，业务框架不必照搬：重复登记可以在收集时直接报错；任务失败可以由执行器记进启动报告，并按阶段决定要不要中止启动；同一阶段内的顺序由框架按类全名排定，结果每次相同。剩下机器查不出来的只有一件事：业务代码是不是偷偷依赖了同阶段内的先后，这一条仍然要靠评审。

## 变体：怎么选

<!-- gen:variants:begin -->
先回答这个问题：**这一步要解决的是「清单怎么来」「顺序怎么定」，还是「起几份」？**

| 图 | 变体 | 什么时候用它 | 它规定了什么 | 详细 |
|---|---|---|---|---|
| <img src="figures/S32-self-registration.svg" alt="S32 自注册" width="120"> | **S32 自注册** | 清单怎么来：不手写，由各部件就地声明，框架收集。 | 部件在自己的文件里用一个标记声明「我存在、属于哪一级」；构建工具或启动扫描把所有声明收集成清单，框架按级别统一执行。加一个部件只加一个文件，不改任何总清单。 | [规格卡](S32-self-registration.md) · [源码走读](examples/S32-self-registration.md) |
| <img src="figures/S14-deferred-readiness.svg" alt="S14 依赖就绪与聚合装配" width="120"> | **S14 依赖就绪与聚合装配** | 顺序怎么定：依赖没好就稍后再试；多个部件到齐才整体启动。 | 部件启动时发现依赖还没好，就告诉框架「稍后再叫我」，框架等依赖就绪后重试；由多个部件拼成的整体，等全部到齐才一起启动。 | [规格卡](S14-deferred-readiness.md) · [源码走读](examples/S14-deferred-readiness.md) |
| <img src="figures/S17-per-tenant-instance.svg" alt="S17 每租户实例" width="120"> | **S17 每租户实例** | 起几份：每个租户各起一份，租户建、销时框架挨个调用。 | 每个租户各有一份独立的状态。模块只登记「建租户时做什么、销租户时做什么」，框架在租户出现和消失时挨个调用，模块里没有全局变量。 | [规格卡](S17-per-tenant-instance.md) · [源码走读](examples/S17-per-tenant-instance.md) |
<!-- gen:variants:end -->

## Linux 内核里

`__init` 和 `module_init()`／`*_initcall()` 是两件事：前者只是把函数放进 `.init.text` 段、启动完成后由 `init/main.c:1591` 的 `free_initmem()` 释放，不收集、不登记任何东西（`include/linux/init.h:45` 的 `__init`）；「收集起来统一执行」靠的是后者，把一个函数指针放进以级别命名的 `.initcallN.init` 段（`include/linux/init.h:277` 的 `__define_initcall`），再由 `init/main.c:1447` 的 `do_initcalls()` 按级别遍历。同一级别内部的先后顺序就是链接顺序，由 Makefile 的书写顺序决定，内核没有检查，`include/linux/init.h:188` 的注释也承认这一点，并且确实有驱动在依赖它；同一个函数也可以登记两次，`include/linux/init.h:202` 的 `__initcall_id` 用计数器加行号避免重名，不会报错。迁移到业务系统时，这两点都要补上：同级内的次序要给一条确定的规则（比如按类全名排序）兜底，并且不让业务代码依赖它；收集清单时要校验重名、级别非法、签名不对，任一项不过就在启动时报错，而不是像内核那样放过。

这个形状在内核里出现得很广：仅分级 initcall 这一种用法，声明宏的行首写法就出现了 5582 次，分布在 5336 个 `.c` 文件里（S32 卡第 4 节的统计，只数行首写法，重跑一遍结果相同）；S17 的网络命名空间一种变体，独立定义约 200 处（独立核对）。下面挑几个最容易理解的子系统。

| 变体 | 内核里的哪一块 | 框架是谁 | 接进来的各家要写什么 |
|---|---|---|---|
| S32 自注册 | 分级 initcall | `init/main.c:1447` 的 `do_initcalls` 按级别遍历链接器收集好的入口 | 一个入口函数加一个级别宏，例如 `kernel/power/poweroff.c:45` 的 `subsys_initcall(pm_sysrq_init)` |
| S32 自注册 | 设备树声明表 | `drivers/irqchip/irqchip.c:31` 的 `of_irq_init` 拿设备树节点去匹配收集到的表 | 驱动用 `include/linux/irqchip.h:42` 的 `IRQCHIP_DECLARE` 声明自己认哪个 `compatible` 字符串 |
| S14 依赖就绪与聚合装配 | 驱动模型的延迟探测 | `drivers/base/dd.c:133` 的 `driver_deferred_probe_add` 把未就绪的驱动挂进名单，就绪后整单重试 | 驱动的 `probe` 函数发现依赖没准备好，只需要返回 `-EPROBE_DEFER` |
| S17 每租户实例 | 网络命名空间 | `net/core/net_namespace.c:436-463` 的 `setup_net` 按登记顺序为每个命名空间建好各模块的状态 | 每个网络子模块只登记 `init`、`exit`、编号和大小，例如 `net/ipv4/ip_gre.c:1085-1090` 的 `ipgre_net_ops` |

每个变体各有一页源码走读，见上面「变体：怎么选」表格的最后一列。

## 对应的设计模式

<!-- gen:gof:begin -->
| 模式 | 关系 | 说明 | 业界软件里的例证 |
|---|---|---|---|
| 单例 Singleton | 相关 | 容器保证每个部件只建一份；S17 是它的反面：把「全局一份」改成「每租户一份」。 |  |
| 工厂方法 | 相关 | 收集到的声明由框架负责实例化。 |  |
| 中介者 Mediator | 相关 | 框架居中撮合，部件之间互不认识，也不互相调用对方的初始化。 |  |

23 个模式的完整对照见 [compare/design-patterns.md](compare/design-patterns.md)，例证的出处在各软件的对照页里。
<!-- gen:gof:end -->

## 别用错

<!-- gen:confuse:begin -->
- 和 X01 插件：X01 讲请求来了选谁，X02 讲谁在册、什么时候被拉起来。
- 和 X03 的单一事实源（S30）：清单是各处声明收集出来的，用 S32；清单本来就集中写在一处、再分发到多处，用 S30。
<!-- gen:confuse:end -->

## 最小示意

场景是应用启动装配：各业务模块在自己的类上声明「我是一个启动任务，属于哪一个阶段」，比如先连数据库和配置中心，再预热缓存，最后注册消息消费者；框架在启动时收集所有声明、校验，再按阶段依次执行。下面主要演示 S32，用注解加收集器来写，这正是这个形状在 Java 里的样子；写法参考 S32 卡第 5 节的落地草图，以及作者 MyLuncher 仓库里 `@SortOrder` 加 `ProcessorCollector` 的做法。

下面是示意，没有编译过，类名和方法名都不是定稿。

```java
public interface StartupTask { void run(StartupContext ctx); }         // 入口签名，也是标记接口

public enum StartupPhase { INFRA, WARMUP, SERVING }                     // 阶段枚举，注解只能填这个

@Retention(RetentionPolicy.RUNTIME) @Target(ElementType.TYPE)
public @interface InitPhase { StartupPhase value(); }                  // 声明属于哪个阶段

@InitPhase(StartupPhase.INFRA)
public final class ConnectDatabase implements StartupTask {            // 一个启动任务一个类
    public void run(StartupContext ctx) { ctx.db().connect(); }
}

@InitPhase(StartupPhase.WARMUP)
public final class WarmUpPriceCache implements StartupTask {
    public void run(StartupContext ctx) { ctx.prices().load(); }
}

@InitPhase(StartupPhase.SERVING)
public final class RegisterOrderConsumer implements StartupTask {
    public void run(StartupContext ctx) { ctx.mq().subscribe("order"); }
}

// 收集器：启动时扫描包路径，校验，按 (阶段, 类全名) 排序，得到不可变清单
List<StartupEntry> entries = StartupCollector.collect(StartupTask.class, "com.example");
StartupReport report = StartupRunner.builder(entries)
    .disabled(config.disabledTasks())                                  // 按类全名临时屏蔽
    .build()                                                           // 定义有误在这里抛出
    .runAll(new StartupContext());                                     // 按阶段依次执行
```

- **框架规定死的**：扫描哪个包、按什么顺序执行（先 `INFRA` 后 `WARMUP` 后 `SERVING`，同阶段内按类全名排序）、执行时记录每个任务的名字和耗时，这些由 `StartupCollector`、`StartupRunner` 决定，业务代码改不了。
- **业务自由填的**：任务类本身、它属于哪个阶段、`run` 方法里具体做什么。
- **build() 会拒绝的**：类没有标注解，或者阶段不在枚举里；类不是具体的顶层类，或者没有无参构造；两个类用了同一个任务名。

如果某个任务依赖的东西还没就绪，比如配置中心还没连上，这个场景不适用这里的写法，应该用 S14：任务返回「稍后再试」并带上原因，框架等依赖就绪后把挂起的任务整单重新执行。如果是多租户系统，每个租户要各起一份实例，租户建立和销毁时框架要挨个调用各模块的建立、拆除函数，也不适用这里的写法，应该用 S17。
