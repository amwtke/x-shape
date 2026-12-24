# X03 表驱动：在 Spring Boot 里怎么写

[← 总览](../README.md) · [构形说明](../../../shapes/X03-table-driven.md)

> 由 `tools/arch_build.py` 生成，不要手改。源码 `v4.2.1 @ 7d86639408f0`。

**回答的问题**：有一批同类的业务元素（操作、字段、规则、特例），彼此只是参数不同，怎样做到加一个只加一行？

**一句话**：把每个业务元素写成表里的一行数据，由一个通用的引擎解释所有的行。行里只有数据没有逻辑，新需求的改动就是加一行或改一行。

**选之前先问自己**：表里的一行是什么：一个对外操作（S24）、一个输入或配置字段（S28）、一条「遇到什么就怎么办」的规则（S23）、某个点名对象和默认不同的地方（S05）、一份要在好几处保持一致的清单里的一项（S30），还是一个对接方或一个视图的整套参数（NEW）？

## 选写法

对上「需求里出现什么」那一列，就打开那一行的例子页，照它最后一节「照着写」写。

| 写法 | 需求里出现什么 | 别用的时候 | 照着写 | 这个框架里的实例 |
|---|---|---|---|---|
| **一个总缺省，逐项覆盖（可按前缀整组配）**<br>属于 S05 例外表（Quirk Table） | 「全关只开两个」「默认都开，这一个关掉」「这一批指标不要采」「个别状态要回 503」。<br>一批同类项，多数照缺省，少数单独配开关或取值。 | 项本身带整套接入参数：用一组一行或一个对接方一行。别人点名某几个对象特殊处理、每个要带理由：看『点名的对象查表』。 | [一个总缺省，逐项覆盖（OnEndpointElementCondition）](S05-default-plus-override.md) | [5 处](S05.md#一个总缺省逐项覆盖可按前缀整组配) |
| **旧名到新名的对照表：代为改写或明确拒绝**<br>属于 S05 例外表（Quirk Table） | 「升级后配置改名了，老的还得能用」「旧写法要告诉我换成什么」。<br>行是旧名和新名（或只有旧名），读配置之前先过一遍表。 | 名字没变、只是个别对象行为不同：看下一行。 | 这里的写法和那边一样，照 [spring-boot 的例子页](../../../archs/spring-boot/x4/S29-renamed-config-keys.md) 写 | [3 处](S05.md#旧名到新名的对照表代为改写或明确拒绝) |
| **点名的对象查表，走一点特殊处理**<br>属于 S05 例外表（Quirk Table） | 「这种数据库用另一份脚本」「这个域名用自己的证书」「这几个商户风控要复核、不自动出款」「这几个模块点名不装」。<br>例外是别人对它做的决定（风控、运营、财务），或提供方改不了：集中写一张按名字查的表，每行带理由；点了不存在的对象、重复行启动失败，启动时打印谁走了特殊处理。 | 特殊记号由对象自己带着：看下一行。只是一批同类开关、有总缺省、逐项拨开或关掉、不用说理由：看第一行。 | [个别对象要特殊处理，例外写在哪（JarFileArchive、compose 标签）](S05-special-cases.md) | [4 处](S05.md#点名的对象查表走一点特殊处理) |
| **特殊记号挂在对象自己身上**<br>属于 S05 例外表（Quirk Table） | 「这个依赖打包时要解开」「这个服务不用做就绪检查」「这种错误不要打堆栈」「这个商户报过来的金额是分」。<br>这件事对象自己知道：由提供方写记号（标签、清单、注释、异常属性），固定流程在固定的点上读，几个记号并存时次序写死；认不出的记号要报错。 | 想在一处看到全部例外、或提供方改不了：用集中的表。 | [个别对象要特殊处理，例外写在哪（JarFileArchive、compose 标签）](S05-special-cases.md) | [5 处](S05.md#特殊记号挂在对象自己身上) |
| **整份配置绑成一个有类型的对象**<br>属于 S28 声明式字段表（Declarative Field Table） | 「配置改错了要告诉我是哪一行」「超时要写单位」「少配了启动就报」「一次把错都说出来」。<br>行是一个配置项；启动时一次解析、校验，业务拿不可变对象。 | 校验每个请求带来的参数：看下一行。 | [整份配置绑成一个有类型的对象（@ConfigurationProperties）](S28-typed-config-object.md) | [3 处](S28.md#整份配置绑成一个有类型的对象) |
| **每个操作的入参逐个声明**<br>属于 S28 声明式字段表（Declarative Field Table） | 「命令行工具的选项和帮助」「接口参数缺了要说缺哪个」「返回里写哪些字段」。<br>行是一次调用的一个参数（或一个输出字段），每次调用按声明取值、转换。 | 启动时读的整份配置：看上一行。 | 这里的写法和那边一样，照 [spring 的例子页](../../../archs/spring/x3/S28-named-value.md) 写 | [3 处](S28.md#每个操作的入参逐个声明) |
| **一组一行：公共缺省加每组覆盖，组名对账**<br>X03 下的新写法，规格卡里还没有 | 「支付这组接口超时长一点，别的照默认」「一个组名管一批模块」「同一套检查给运维和网关看不同的几项」。<br>行是一个组，有成员和几项参数，没写的沿用公共值。 | 按对接方编号取行、带密钥和回调：看下一行。 | [公共缺省加每组覆盖，组名要对账（HttpServiceClientProperties）](NEW-named-groups.md) | [3 处](NEW.md#一组一行公共缺省加每组覆盖组名对账) |
| **一个对接方一行接入参数**<br>X03 下的新写法，规格卡里还没有 | 「接微信、GitHub、企业账号登录」「给几个客户端应用发账号」「常见厂商只填账号密钥」。<br>各家流程一样，只是地址、编号、密钥不同；预置底稿再叠自己写的项。 | 某一家步骤不一样：按种类写实现，见 X01。 | 这里的写法和那边一样，照 [spring-security 的例子页](../../../archs/spring-security/x3/NEW-counterparty-table.md) 写 | [3 处](NEW.md#一个对接方一行接入参数) |
| **内置一张缺省表，使用者追加或改几行**<br>X03 下的新写法，规格卡里还没有 | 「这种扩展名要按我们的类型返回」「自带的对照表里补一条」。<br>行只是「键 → 值」，自带一大批，使用者逐行补充覆盖。能加新键时，页里「键必须先登记」那条不适用，改查键的格式和值。 | 行里是开关且要按前缀整组配：看第一行。 | [一个总缺省，逐项覆盖（OnEndpointElementCondition）](S05-default-plus-override.md) | [1 处](NEW.md#内置一张缺省表使用者追加或改几行) |
| **一个操作一行，统一入口查级别再调**<br>属于 S24 操作定义表（Operation Definition Table） | 「每个操作标明是读、写还是删」「运维接口默认不开」「没开放的一律拒绝」「加一个操作只加一个方法」「命令行工具的子命令」。<br>行是别人能调的操作，带参数和要求的访问级别，一个入口按行把关。 | 清单还要生成菜单和帮助：同时看 S30。只是给方法配事务超时、只读、缓存这一类参数：用下面声明单一参数那一行。检查者是可插拔的代码：用 X12。 | [一个操作一行，统一入口查表再调（@ReadOperation）](S24-operation-table.md) | [2 处](S24.md#一个操作一行统一入口查级别再调) |
| **往外部工具或服务发的命令清单**<br>属于 S24 操作定义表（Operation Definition Table） | 「要调外部命令行好几种用法，参数和返回解析各不同」「不同版本参数不一样」。<br>行是我发出去的请求，没有处理函数和权限列，一个执行器照行拼参数、解析结果。规格卡里的权限和分发部分不用做。 | 别人调我：上一行。 | 这个框架里没有可照的例子，照 [规格卡](../../../shapes/S24-operation-table.md) 写 | [1 处](S24.md#往外部工具或服务发的命令清单) |
| **每个方法声明事务、缓存这类单一参数**<br>属于 S24 操作定义表（Operation Definition Table） | 「下单要单独开事务、5 秒超时」「查询只读」「这几个方法的结果要缓存」。<br>很多方法要同一种横切处理，只是参数不同，由一个拦截器照声明执行。 | 还要管权限和分发：用第一行。 | 这个框架里没有实例，照 [spring 的例子页](../../../archs/spring/x3/S24-transaction-attribute.md) 写 | 没有 |
| **从上往下先中先算，全不中就拒绝或报错**<br>属于 S23 规则表（Rule Table） | 「按路径和名字分到不同的层或类别」「金额超一万走人工，其余自动」「先写的优先」「有包含有排除」「哪条都不沾要报出来，不能悄悄归到别处」。<br>规则是有次序的数据行，条件可以重叠，每个对象只取一个结论。 | 按键精确查到一行：不需要规则表。全不中要原样放过：改看按路径模式处理的写法。借来那页讲的是地址权限表：运行中不改时，发布和多实例换表部分（规则 4、5、7）不用做，只照行序、装表校验和全不中的处理。 | 这里的写法和那边一样，照 [spring-security 的例子页](../../../archs/spring-security/x3/S23-access-rule-table.md) 写 | [3 处](S23.md#从上往下先中先算全不中就拒绝或报错) |
| **一份声明生成路由、界面、帮助**<br>属于 S30 单一事实源（Single Source of Truth） | 「改一处，接口、管理界面、帮助文档跟着变」「别让文档和实际对不上」「新增端点，安全规则和链接自己跟上」。<br>事实源是代码里的声明，其余几处都能从它推出来；推不出来的手写部分要对账。 | 只有一处用：普通枚举。各处只是来查同一张常量表：直接查，不用生成。 | [操作声明一次，路由、界面、帮助都从它出（RequestPredicateFactory）](S30-one-declaration-many-outputs.md) | [6 处](S30.md#一份声明生成路由界面帮助) |
| **对照表必须覆盖枚举每个值**<br>属于 S30 单一事实源（Single Source of Truth） | 「加了一种状态忘了配对外状态」「漏一个就别让它启动」。<br>两套状态或编码之间手写对照，左边是固定枚举。 | 对照关系要在线改：用规则表。 | [状态对照表漏一项就起不来（AvailabilityStateHealthIndicator）](S30-enum-full-coverage.md) | [1 处](S30.md#对照表必须覆盖枚举每个值) |
| **常量或映射只写一处，各处来查**<br>属于 S30 单一事实源（Single Source of Truth） | 「驱动名、探活语句这些按数据库分的常量别到处写」「消息类型用哪个主题和格式只配一次」。<br>不生成东西，只是多个使用方读同一张表。 | 要生成文档或界面：用第一种。表的键是枚举：加上覆盖核对。 | 这个框架里没有可照的例子，照 [规格卡](../../../shapes/S30-single-source.md) 写 | [2 处](S30.md#常量或映射只写一处各处来查) |

## 需求里还带着别的事

- 行里挑的是一整套实现，装了哪个包就用哪个 → [X01 插件：在 Spring Boot 里怎么写](../x1/README.md)
- 清单要让各模块自己登记、启动时收集 → [X02 自注册与装配：在 Spring Boot 里怎么写](../x2/README.md)
- 能不能露面由一批可插拔的检查者各自否决 → [X12 钩子：在 Spring Boot 里怎么写](../x12/README.md)
- 操作要限流、限并发或限耗时 → [X13 限额与流控：在 Spring Boot 里怎么写](../x13/README.md)
- 配置改了要让缓存失效、立即生效 → [X17 缓存与失效：在 Spring Boot 里怎么写](../x17/README.md)

## 别和这些混

- 和 X01 插件：行里只有数据，用表；每一家要写自己的代码，用插件。操作表（S24）的每行会指向一个处理函数，但权限、校验这些共性都在行里声明。
- 和 X12 的钩子（S22）：检查规则是数据、运营能改，用规则表；检查者是一个个代码模块，用钩子。

## 证据：这个框架里的全部实例

共 45 处，10 处贴合。「贴合」是固定流程、扩展点、检查三样都对得上；「部分」是缺一样，或者写法不同。每条实例有一张卡，带逐字源码。

- [S24 操作定义表（Operation Definition Table）](S24.md)：贴合 1，部分 2
- [S28 声明式字段表（Declarative Field Table）](S28.md)：贴合 1，部分 5
- [S23 规则表（Rule Table）](S23.md)：贴合 1，部分 2
- [S05 例外表（Quirk Table）](S05.md)：贴合 3，部分 14
- [S30 单一事实源（Single Source of Truth）](S30.md)：贴合 3，部分 6
- [规格卡以外的新写法](NEW.md)：贴合 1，部分 6

## 主要归在别处，但也用到它

- [日志系统随启动阶段分步初始化与清理（LoggingApplicationListener）](../x5/cases/Z01-16.md) `Z01-16` → X05/P01
- [结构化日志成员定制链（StructuredLoggingJsonMembersCustomizer）](../x12/cases/Z04-14.md) `Z04-14` → X12/NEW
- [构建期自动配置元数据（AutoConfigureAnnotationProcessor → spring-autoconfigure-metadata.properties）](../x2/cases/Z06-07.md) `Z06-07` → X02/S32
- [按名字分派子命令 CommandRunner（含 Shell 的别名和 ! 前缀）](../x1/cases/Z09-12.md) `Z09-12` → X01/S02
- [内嵌 Shell 把命令包成派生进程 ForkProcessCommand](../x12/cases/Z09-17.md) `Z09-17` → X12/S41
- [构建阶段链：每阶段一个容器，非零退出即中止（Lifecycle / Phase）](../x5/cases/Z11-15.md) `Z11-15` → X05/P01
- [分层规则的两种写法翻成同一个 CustomLayers（LayeredSpec / layers.xml）](../x4/cases/Z12-12.md) `Z12-12` → X04/S07
- [重启范围的包含排除规则 DevToolsSettings（各 jar 自带 spring-devtools.properties）](../x2/cases/Z13-04.md) `Z13-04` → X02/S32
- [重启时显式关掉内存数据库 InMemoryDatabase 表](../x1/cases/Z13-18.md) `Z13-18` → X01/S04
- [响应类型与版本按 Accept 协商（Producible / ProducibleOperationArgumentResolver）](../x4/cases/Z14-10.md) `Z14-10` → X04/S06
- [Cloud Foundry 按访问级别放行端点（SecurityInterceptor / AccessLevel）](../x12/cases/Z14-18.md) `Z14-18` → X12/S41
- [端点访问级别的来源与上限 PropertiesEndpointAccessResolver](../x13/cases/Z15-10.md) `Z15-10` → X13/S25
- [OpenTelemetry 环境变量翻译 OpenTelemetryEnvironmentVariableEnvironmentPostProcessor](../x4/cases/Z18-09.md) `Z18-09` → X04/S07
- [gRPC 健康状态聚合与映射 GrpcServerHealth / StatusAggregator / StatusMapper](../x12/cases/Z18-17.md) `Z18-17` → X12/S22
- [内嵌数据库识别与挑选（EmbeddedDatabaseConnection，JDBC 与 R2DBC 各一份）](../x1/cases/Z24-04.md) `Z24-04` → X01/S03
- [Spring Integration 自带属性文件翻成 Boot 属性名（IntegrationPropertiesEnvironmentPostProcessor）](../x4/cases/Z25-21.md) `Z25-21` → X04/S07
- [缓存实现按次序挑一套（CacheType → 配置类对照表、CacheCondition、CacheManagerValidator）](../x1/cases/Z28-01.md) `Z28-01` → X01/S03
- [@JacksonMixin / @JsonMixin 混入的包扫描登记（JacksonMixinModuleEntries）](../x2/cases/Z28-12.md) `Z28-12` → X02/S32
