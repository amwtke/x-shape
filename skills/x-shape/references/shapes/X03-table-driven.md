<!-- 由 tools/build_skill.py 从 shapes/X03-table-driven.md 生成，不要手改。原文：https://github.com/amwtke/x-shape/blob/master/shapes/X03-table-driven.md -->

# X03 表驱动：一行一个业务元素，加需求就是加一行

<!-- gen:head:begin -->
> **回答的问题**：有一批同类的业务元素（操作、字段、规则、特例、设置项），彼此只是参数不同，怎样做到加一个只加一行？
> **变体**：[S24 操作定义表](S24-operation-table.md)、[S28 声明式字段表](S28-declarative-field-table.md)、[S23 规则表](S23-rule-table.md)、[S05 例外表](S05-quirk-table.md)、[S50 分层取值](S50-layered-settings.md)、[S30 单一事实源](S30-single-source.md)
> **对应的设计模式**：解释器（直接）；命令（部分）
> **也叫**：表驱动法（Code Complete）、规则引擎、声明式配置、元数据驱动、配置分层、配置优先级（S50）
<!-- gen:head:end -->

## 这个构形是什么

<!-- gen:what:begin -->
把每个业务元素写成表里的一行数据，由一个通用的引擎解释所有的行。行里只有数据没有逻辑，新需求的改动就是加一行或改一行。

**生活里的例子**

- 菜单：一行一道菜，写明名字和价钱，怎么做归后厨。
- 列车时刻表、税率表、价目表。
- 政务大厅的办事指南：每项业务一行，写明材料和窗口。
- 手机铃声：单独给某个联系人设了就用那一个，没设用分组的，再没有用系统默认。

**业务里的例子**

- 接口清单：每个接口的路径、权限、是否幂等、限流级别。
- 报文或表单的字段校验：类型、长度、是否必填。
- 风控、促销、路由规则，由运营在后台配置。
- 个别客户、个别机型的特殊处理。
- 超时时间有全公司缺省，渠道组可以改，个别商户再单独改，还要查得出是谁配的。

**业务文档里出现这些说法，就该想到它**：「清单」「每个……都有……属性」「规则可配置」「特殊处理」「字段说明」「错误码表」「缺省值可以逐级覆盖」「这个值是谁配的」
<!-- gen:what:end -->

> **机器能检查的描述**：[formal/X03-table-driven.md](https://github.com/amwtke/x-shape/blob/master/formal/X03-table-driven.md)。这个构形的规则在那里写成了检查器能跑的形式，和编程语言无关；落地时要定哪几件事、每种选择会有什么后果，也在那一页。

## 来历

这个构形最早是从 Linux 内核里五个地方总结出来的：DRM（显卡驱动框架）、VFS（内核里给所有文件系统定统一接口的那一层）、netfilter 的 nf_tables（内核自带的防火墙）、USB 子系统（管所有 USB 设备的那一层）和 LSM（让各种安全模块挂进内核的接口）。五个子系统各管各的事，却都把「一个个同类的东西」写成表里的一行，再由一段通用代码去解释。这五个变体都直接取自内核，没有来自作者自己仓库的；后来加的 S50 见表下面第二段。

| 取自哪个系统 | 它在那里解决什么问题 | 总结成了哪个变体 |
|---|---|---|
| DRM 的 ioctl 分发 `drivers/gpu/drm/drm_ioctl.c:797` | 几十种显卡驱动都要对外开放一批命令，每个命令的权限要求不同，不想让每个处理函数各查各的权限 | S24 操作定义表 |
| VFS 挂载参数解析 `fs/fs_parser.c:104` | 每种文件系统挂载时都有自己的一批选项，类型和范围各不相同，不想每家各写一套解析 | S28 声明式字段表 |
| nf_tables 防火墙 `net/netfilter/nf_tables_core.c:250` | 管理员要在运行中增删改防火墙规则，规则一多就没法写进代码里 | S23 规则表 |
| USB 设备已知问题表 `drivers/usb/core/quirks.c:753` | 个别厂商的个别型号有毛病，要绕过去，又不想让主流程里到处是「如果是某某设备」 | S05 例外表 |
| LSM 安全钩子清单 `security/bpf/hooks.c:13` | 同一份钩子清单要同时生成枚举、名字、调用表，手写几份总会漏 | S30 单一事实源 |
| 声卡的引脚配置 `sound/hda/common/codec.c:526`（`snd_hda_codec_get_pincfg`） | 每个插孔接什么，硬件报一份、驱动能改、使用者也能改，取值时按固定次序决定听谁的 | S50 分层取值 |
| ext4 挂载选项 `fs/ext4/super.c:5388`（`ext4_apply_options`） | 代码缺省、磁盘上存的、挂载时给的叠在一起，只改给了的项 | S50 分层取值 |
| TCP 保活参数 `include/net/tcp.h:1798`（`keepalive_time_when`） | 套接字自己设了就用自己的，没设用整个网络命名空间的 | S50 分层取值 |

它不是某个子系统的特例：按规格卡的统计，S24 在 6 个以上独立子系统里出现，S28 在 8 个以上，S23 在 6 个，S05 在 6 个，S30 在 8 个以上。逐个变体的细节见下面「Linux 内核里」一节。

S50 是 2026-12-25 加的。它先在对照 Spring 的四个项目时反复出现（多个配置来源按次序盖、缺省值加覆盖），再回内核找到对应做法。证据是 5 家独立子系统，置信度中：「按固定次序取最优先的那个」各家都有，启动参数这一家只固定拼接次序；「合并后整份校验」只有 ext4 做了；「能查出是哪层定的」只有声卡、ext4、网卡设置做了一部分；「必填项没给就报错」内核里没见到。

## 使用场景

需求里出现「一批同类的东西，每个只是属性不同」「清单」「规则可配置」「某某客户例外」，就该想到把每一个写成表里的一行。出现「缺省值可以逐级覆盖」「这个值是谁配的」，用 S50。

- **开放平台的接口清单（S24）**。需求写「开放接口清单里每个接口要标明权限、是否幂等、限流等级，所有接口统一鉴权和审计」。不用表时，每个接口的处理代码里各写一遍鉴权、限流、写审计，漏一个就是漏洞。用了之后，框架定下分发流程：按接口名取行、查权限、校验参数、调用、收尾写审计；业务只写表里的一行和一个只含业务的处理函数。以后加一个接口，就是枚举里加一个成员、表里加一行；Spring 的 `RequestMappingHandlerMapping` 启动时登记映射、遇到重复路径就报错，也是这个做法。

- **支付报文的字段校验（S28）**。需求写「入参字段按数据字典校验，不合法要告诉调用方是哪个字段、为什么，不认识的字段要拒绝」。不用表时，每个接口手写一串 `if`，报错信息五花八门，字段说明文档又是另写一份。用了之后，框架负责类型转换、范围检查、拒绝未知字段和报错；业务只写字段表里的一行：键、类型、范围、是否必填。以后加一个字段，加一行即可；Spring 里 `@NotNull`、`@Size` 加 `@Valid` 就是同一个思路。

- **风控的复核规则（S23）**。需求写「单笔超过阈值、或当天第三笔，进入人工复核，规则由风控同学在后台改」。不用表时，规则写成一长串 `if`，每改一次阈值都要发版，事后也说不清这笔交易命中了哪一条。用了之后，引擎规定求值顺序、命中后是否继续、没命中时的缺省结论（建议是人工复核而不是放行），整张表校验通过后才整体替换；业务只写「条件加动作」的行。以后加一条规则是后台加一行，只有出现新的条件种类时才写代码。

- **营销的优惠资格（S23）**。需求写「新客首单立减，满 200 减 20，会员日再叠加一档」。不用表时，每上一个活动就在下单代码里加一段判断，活动下线后没人敢删。用了之后，引擎定下优先级和叠加规则，运营每个活动配一行，到期的行直接停用。以后上新活动，是配一行，不是改下单代码；Spring Security 的 `authorizeHttpRequests` 按声明顺序排规则、第一条匹配的生效，思路相同。

- **渠道和合作方的例外（S05）**。需求写「合作方 A 的回调有已知问题，要延迟重试；合作方 B 的签名要跳过校验」。不用表时，对接代码里到处是 `if (partner == A)`，谁也说不清现在有多少个特例。用了之后，框架定下查表的时机（建立对接时查一次）和多行命中怎么合并，主流程只测「延迟重试」「跳过验签」这类按行为命名的标志；业务只写一个标志加一行「合作方、标志、来由」。以后多一个有毛病的合作方，只加一行。

- **设备型号的特殊处理（S05）**。需求写「某批次的温控器固件有 bug，上报频率要降下来」。不用表时，设备接入代码按型号和固件号写分支，越写越长。用了之后，接入流程只在设备注册时查一次表，把标志写进设备对象，后面的代码只看标志。以后又发现一个问题型号，在表里加一行，附一句来由，方便日后判断能不能删。

- **错误码与单据类型的唯一清单（S30）**。需求写「新增一种单据类型，要同步改枚举、数据库字典、接口文档和前端下拉框」。不用表时，四处各维护一份，漏一处就是线上事故。用了之后，清单只写一份，枚举、名字、映射表、文档都从它生成，业务代码不手写第二份；Spring Boot 的 `spring-boot-configuration-processor` 也是从配置类生成元数据文件。以后加一种单据，只改清单里的一行。

- **多租户的配置项（S28）**。需求写「每个租户可以改这几项设置，每项有取值范围，有些改了要重启才生效」。不用表时，配置散落在各处读取，类型转换和范围检查重复写，租户填错了到运行时才发现。用了之后，框架在装载时统一解析校验，业务拿到的是已校验的值；业务只写每项配置一行：类型、范围、默认值、能否运行时修改。以后加一个配置项就是加一行；Spring Boot 的 `@ConfigurationProperties` 把类型和约束写在同一个类里，也是这样。

- **支付渠道参数（S50）**。需求写「超时时间有全公司缺省，渠道组可以改，个别商户再单独改；网关地址和密钥要一起换，只许前两级配；要能回答某个商户的超时为什么是这个数」。不用它时，每个读参数的地方各写一遍「商户有就用商户的，否则用渠道组的」，次序写得不一致，填 0 被当成没填，出了事说不清值是谁配的。用了之后，框架定下层的次序、逐项取最优先的那层、缺必填项就启动失败、合好的整份校验通过才启用、记下每项是哪层定的；业务只写项的登记、每层从哪里取值、跨项检查（例如超时乘重试次数不超过总时限）。以后加一项参数是登记一行；加一层是在层的清单里添上，再写它的取值来源，并声明这一层取不到时怎么办。

**不适合的场景**

- 每一家要写自己的一段代码，行里放不下，不要用表，改用 X01 插件：行里只有数据才用表。
- 做检查的是一个个代码模块，不是数据行，不要用规则表，改用 X12 的钩子（S22）。
- 规则只有三五条、几年不变，直接写代码，不要上规则表。
- 清单只在一处用到，没有第二个展开的地方，那只是一个枚举，不必套用单一事实源（S30）。
- 只有一层缺省、一层使用者配置，两层都是代码里写死的常量，直接写 `??` 或 `Optional.orElse`，不用分层取值（S50）。

S50 和三张邻近的卡容易混。和 S05 例外表：例外表里一个对象查到的是一组行为标志或修正回调，S50 是同一项设置在几层都可能出现；两者可以串，先按 S50 合出参数，再按 S05 查这个对象有没有绕行。和 X12 的 S43 先缺省后定制：两者都分层、后者盖前者，但 S43 交的是代码，事后说不清谁改了什么，S50 交的是数据，才查得出是哪层定的。和 X13 的 S25 约束聚合：风控限额、客户自设限额这类各方都算数、取最严的，用 S25；同一张表里两种项都有时，在项上标明是「覆盖」还是「取最严」。

## 你早就见过它

<!-- gen:seen:begin -->
**Linux 内核里**：DRM 的 ioctl 表、`fs_parameter_spec`、nf_tables 规则、USB 的 quirk 表。详见下面「Linux 内核里」一节。

**业界软件里最常见的几处**（每一行都对照官方文档或官方源码核对过）：

| 软件 | 在哪里 | 怎么对上的 | 变体 |
|---|---|---|---|
| [Spring](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spring.md) | `RequestMappingHandlerMapping`、`AbstractHandlerMethodMapping` | 启动时把所有映射登记进一张表，两个方法映射到同一路径就抛 `IllegalStateException`（Ambiguous mapping）。 | S24 |
| [Spring](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spring.md) | `@NotNull`、`@Size` 加 `@Valid` | 字段约束写成声明，由框架统一校验，`@Valid` 的请求体不通过就抛 `MethodArgumentNotValidException`。 | S28 |
| [Redis](https://github.com/amwtke/x-shape/blob/master/shapes/compare/redis.md) | 命令表：arity、flags、ACL 类别、`key_specs` | 每条命令的属性集中声明，`processCommand()` 统一检查之后才调用命令实现。 | S24 |
| [Kafka](https://github.com/amwtke/x-shape/blob/master/shapes/compare/kafka.md) | `ConfigDef.define(name, type, defaultValue, validator, importance, doc)` | 每个配置项一行，类型、默认值、校验器、文档写在同一行里，统一解析。 | S28 |
| [MySQL](https://github.com/amwtke/x-shape/blob/master/shapes/compare/mysql.md) | `mysql.user`、`mysql.db`、`mysql.tables_priv` | 权限规则存在这几张授权表里，CREATE USER、GRANT、REVOKE 改的是这些表。 | S23 |
| [Python 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/python.md) | Django 模型（`models.Model`） | 模型是数据的唯一权威来源：`makemigrations` 生成迁移，`ModelForm` 和 admin 也从模型读字段信息。 | S30 |

<details>
<summary>全部 48 处对照：Spring 5、Spring Boot 6、Redis 5、Kafka 6、MySQL 6、Node.js 5、Python 6、Spark 4、Elasticsearch 5（点开看）</summary>

写着「部分对应」的行，是只对上一部分，差在哪里写在同一格里。出处链接在各软件的对照页。

| 软件 | 在哪里 | 怎么对上的 | 变体 |
|---|---|---|---|
| [Spring](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spring.md) | `RequestMappingHandlerMapping`、`AbstractHandlerMethodMapping` | 启动时把所有映射登记进一张表，两个方法映射到同一路径就抛 `IllegalStateException`（Ambiguous mapping）。 | S24 |
| [Spring](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spring.md) | `@NotNull`、`@Size` 加 `@Valid` | 字段约束写成声明，由框架统一校验，`@Valid` 的请求体不通过就抛 `MethodArgumentNotValidException`。 | S28 |
| [Spring](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spring.md) | `authorizeHttpRequests`、`RequestMatcherDelegatingAuthorizationManager` | 规则按声明顺序排成表，第一条匹配的交给对应的 `AuthorizationManager`，都不匹配就拒绝。 | S23 |
| [Spring](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spring.md) | `Environment`、`MutablePropertySources`、`PropertySourcesPropertyResolver` | 各来源按固定次序排成一列，逐个键从前往后找，第一个有值的说了算，不合并。部分对应：取值只返回值，是哪个来源定的只写在 debug 日志里。 | S50 |
| [Spring](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spring.md) | Spring Cloud：bootstrap 远端属性源与 `allow-override` | 经 bootstrap 上下文加进来的远端配置默认盖过本地；远端自己写了 `allow-override=true` 才放开，再按 `override-none` 等改次序。部分对应：哪层优先可由远端改，不是写死。 | S50 |
| [Spring Boot](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spring-boot.md) | `@ConfigurationProperties` + `@Validated` | 配置项的类型、默认值、JSR-303 约束写在同一个类里，绑定时统一校验，业务拿到的是校验过的值。 | S28 |
| [Spring Boot](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spring-boot.md) | `spring-boot-configuration-processor` | 配置类是唯一来源，编译期从中生成 `spring-configuration-metadata.json` 供 IDE 提示。 | S30 |
| [Spring Boot](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spring-boot.md) | Actuator `@Endpoint` + `@ReadOperation` 等 | 端点的操作只声明一次，自动同时暴露到 JMX，Web 应用里也暴露到 HTTP。 | S24 |
| [Spring Boot](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spring-boot.md) | 外部化配置的属性源次序 | 缺省属性、配置数据文件、环境变量、系统属性、命令行、测试注解等层次在一处定好先后，后面的盖前面的；每层只给自己有的项，都没给才落到缺省。 | S50 |
| [Spring Boot](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spring-boot.md) | Actuator `env`、`configprops` 端点 | 对上「记下每项是哪层定的」：`env` 按属性源列出值，能带来源位置（`origin`），文档建议用这两个端点查属性为什么是这个值。属性值缺省不显示。 | S50 |
| [Spring Boot](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spring-boot.md) | `optional:` 前缀、`spring.config.on-not-found` | 部分对应：某个配置位置不存在时，缺省启动失败；标了 `optional:` 就跳过，也可全局改成忽略。只管「找不到」，没有远端刷新时沿用上次这一档。 | S50 |
| [Redis](https://github.com/amwtke/x-shape/blob/master/shapes/compare/redis.md) | 命令表：arity、flags、ACL 类别、`key_specs` | 每条命令的属性集中声明，`processCommand()` 统一检查之后才调用命令实现。 | S24 |
| [Redis](https://github.com/amwtke/x-shape/blob/master/shapes/compare/redis.md) | `src/commands/*.json`、`utils/generate-command-code.py` | 命令的 JSON 定义只写一次，脚本从中生成 `commands.def` 这张命令表。 | S30 |
| [Redis](https://github.com/amwtke/x-shape/blob/master/shapes/compare/redis.md) | `config.c` 的 `standardConfig static_configs[]` | 每个配置项一行：名字、类型、取值范围、默认值、能否运行时修改，由通用代码统一解析校验。 | S28 |
| [Redis](https://github.com/amwtke/x-shape/blob/master/shapes/compare/redis.md) | `ACL SETUSER alice on >pwd ~cache:* +@read` | 权限规则是数据，运行中可改，由 `ACLCheckAllPerm()` 统一求值。 | S23 |
| [Redis](https://github.com/amwtke/x-shape/blob/master/shapes/compare/redis.md) | 默认值、`redis.conf`、命令行参数、`CONFIG SET` | 部分对应：单值的配置项后给的盖先给的，命令行接在配置文件内容之后解析，运行中还能用 `CONFIG SET` 改；内部记了启动来源，但 `CONFIG GET` 只回值。 | S50 |
| [Kafka](https://github.com/amwtke/x-shape/blob/master/shapes/compare/kafka.md) | `ConfigDef.define(name, type, defaultValue, validator, importance, doc)` | 每个配置项一行，类型、默认值、校验器、文档写在同一行里，统一解析。 | S28 |
| [Kafka](https://github.com/amwtke/x-shape/blob/master/shapes/compare/kafka.md) | `clients/src/main/resources/common/message/*.json` | 每个请求的各版本字段只写在 JSON 里，ApiKeys 的每一项都引用对应的 ApiMessageType。 | S30 |
| [Kafka](https://github.com/amwtke/x-shape/blob/master/shapes/compare/kafka.md) | `ApiKeys` 枚举与 `KafkaApis.handle()` | 部分对应：每个 API 在枚举里占一项，handle() 按 API key 分发到各处理方法，但分发是手写的 match。 | S24 |
| [Kafka](https://github.com/amwtke/x-shape/blob/master/shapes/compare/kafka.md) | ACL：`AclBinding`、`StandardAuthorizerData` | 授权规则是数据，用 kafka-acls 增删；只要有 DENY 匹配就拒绝，不看有多少 ALLOW。 | S23 |
| [Kafka](https://github.com/amwtke/x-shape/blob/master/shapes/compare/kafka.md) | 动态 broker 配置的优先级次序 | per-broker 动态值、集群缺省动态值、server.properties、内置缺省依次取；合并后校验，删掉覆盖即退回下层，查配置能看到来源层。 | S50 |
| [Kafka](https://github.com/amwtke/x-shape/blob/master/shapes/compare/kafka.md) | 主题级配置覆盖 broker 缺省 | 每个主题项都有 broker 级缺省，主题没给就用它，给了以主题为准；建主题时或运行中可改、可删。 | S50 |
| [MySQL](https://github.com/amwtke/x-shape/blob/master/shapes/compare/mysql.md) | `Sys_var_ulong`、`VALID_RANGE`、`DEFAULT` | 每个系统变量一处声明名字、作用域、取值范围、默认值，通用代码统一校验。 | S28 |
| [MySQL](https://github.com/amwtke/x-shape/blob/master/shapes/compare/mysql.md) | `sql_command_flags[]`、`CF_AUTO_COMMIT_TRANS` | 每种 SQL 命令的属性位集中在一张数组里，执行前按位判断要不要隐式提交等。 | S24 |
| [MySQL](https://github.com/amwtke/x-shape/blob/master/shapes/compare/mysql.md) | `share/messages_to_clients.txt`、`comp_err` | 面向客户端的错误码和消息只在这个清单维护，comp_err 从它生成 mysqld_error.h 和各语言消息文件。 | S30 |
| [MySQL](https://github.com/amwtke/x-shape/blob/master/shapes/compare/mysql.md) | `mysql.user`、`mysql.db`、`mysql.tables_priv` | 权限规则存在这几张授权表里，CREATE USER、GRANT、REVOKE 改的是这些表。 | S23 |
| [MySQL](https://github.com/amwtke/x-shape/blob/master/shapes/compare/mysql.md) | 选项文件、命令行、`mysqld-auto.cnf`，`performance_schema.variables_info` | 服务器变量按固定次序取值：内置缺省、各选项文件、命令行、持久化文件，运行时 `SET` 再盖；`variables_info` 的 `VARIABLE_SOURCE`、`VARIABLE_PATH` 能查出来自哪层。 | S50 |
| [MySQL](https://github.com/amwtke/x-shape/blob/master/shapes/compare/mysql.md) | 库、表、列的字符集与排序规则 | 部分对应：列上写了就用列的，没写用表的，表没写用库的，库没写用服务器的。建对象时就定下来，查得到结果值，查不出是哪层给的。 | S50 |
| [Node.js 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/nodejs.md) | Fastify `fastify.route({ schema, preHandler, handler })` | 一个路由的校验规则、前置钩子和处理函数声明在同一个对象里。 | S24 |
| [Node.js 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/nodejs.md) | Ajv（JSON Schema 校验器） | 字段规则写成 JSON Schema 数据，Ajv 按它生成通用的校验函数。 | S28 |
| [Node.js 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/nodejs.md) | `package.json` 的 `"exports"` | 包对外有哪些入口写在这一处，import 与 require 可各指一个文件。 | S30 |
| [Node.js 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/nodejs.md) | ESLint 配置里的 rules | 部分对应：规则 ID 对应级别（off、warn、error）和选项，改检查就是改配置。 | S23 |
| [Node.js 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/nodejs.md) | npm 的配置分层、`npm config list` | 命令行、环境变量、项目、用户、全局、内置 npmrc、缺省值按固定次序取；`list` 按层列出，被盖掉的注明是谁盖的。缺省层要加 `-l` 才显示。 | S50 |
| [Python 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/python.md) | Django `CharField`、DRF `serializers.CharField`、`add_argument()` | 每个字段或参数一行声明类型和约束，校验由框架统一做，DRF 要 `is_valid()` 通过才能取值。 | S28 |
| [Python 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/python.md) | Django `urlpatterns` 与 DRF 视图的 `permission_classes`、`throttle_classes` | 部分对应：路径、权限、限流都是声明，进视图主体之前由框架逐项检查，权限不过视图就不运行。 | S24 |
| [Python 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/python.md) | Django 模型（`models.Model`） | 模型是数据的唯一权威来源：`makemigrations` 生成迁移，`ModelForm` 和 admin 也从模型读字段信息。 | S30 |
| [Python 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/python.md) | 标准库 `warnings.filterwarnings(action, message, category, …)` | 过滤规则排成一张表，每条警告按顺序对照，直到命中一条，由它决定怎么处理。 | S23 |
| [Python 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/python.md) | pip 的配置（命令行、`PIP_*` 环境变量、各级配置文件） | 次序写死：命令行盖环境变量，环境变量盖配置文件，文件里子命令节盖 `[global]` 节；`pip config debug` 列出各文件里的值。部分对应：它不直接标出每项最终由谁定。 | S50 |
| [Python 生态](https://github.com/amwtke/x-shape/blob/master/shapes/compare/python.md) | 标准库 `logging` 的 `Logger.getEffectiveLevel()` | 记录器级别 `NOTSET` 表示没表态，沿父链往上取第一个设了的，根记录器缺省 `WARNING`。部分对应：层是按名字的父子链、不是固定几层，只管级别，查不到是哪一层定的。 | S50 |
| [Spark](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spark.md) | `RuleExecutor.Batch(name, strategy, rules*)`、`FixedPoint`、`Once` | 优化规则分批列成表，引擎按每批的策略（只跑一次或反复到不动点）执行。 | S23 |
| [Spark](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spark.md) | `SQLConf.buildConf(...).doc().checkValue().createWithDefault()` | 每个配置项在一处声明名字、文档、类型、取值检查和默认值。 | S28 |
| [Spark](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spark.md) | `FunctionRegistry.expressions` | 内置函数名对应表达式信息和构造函数，解析 SQL 时按名字查这张表。 | S24 |
| [Spark](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spark.md) | `SparkConf`、`spark-submit` 的 `--conf`、`conf/spark-defaults.conf` | 部分对应：同一属性按代码里 SparkConf 设的、提交参数、缺省文件的次序取；Environment 页只列显式给过的值，想看来自哪里可用 `--verbose` 打印。 | S50 |
| [Elasticsearch](https://github.com/amwtke/x-shape/blob/master/shapes/compare/elasticsearch.md) | `Setting<T>`（`Setting.intSetting(key, default, min, …)`）、`AbstractScopedSettings` | 每个配置项一处声明类型、默认值、范围、属性；没登记的键校验时报 unknown setting。 | S28 |
| [Elasticsearch](https://github.com/amwtke/x-shape/blob/master/shapes/compare/elasticsearch.md) | `rest-api-spec/api/indices.close.json` 等 | 部分对应：每个 REST API 的路径、方法、参数写成一份 JSON 清单。 | S30 |
| [Elasticsearch](https://github.com/amwtke/x-shape/blob/master/shapes/compare/elasticsearch.md) | `ActionModule.setupActions` | 各内置和插件的 action 在这里集中登记成一张 action 名到处理类的表。 | S24 |
| [Elasticsearch](https://github.com/amwtke/x-shape/blob/master/shapes/compare/elasticsearch.md) | 集群设置的取值次序：transient、persistent、`elasticsearch.yml`、缺省值；`GET _cluster/settings?include_defaults=true` | 同一项集群设置几层都能给，按写死的次序取第一个给了的：transient、persistent、yml、缺省；赋 null 撤掉前两层里的值。部分对应：查询分 persistent、transient、defaults 列出，yml 的值和内置缺省分不开。 | S50 |
| [Elasticsearch](https://github.com/amwtke/x-shape/blob/master/shapes/compare/elasticsearch.md) | 索引模板合成：`composed_of` 组件模板、索引模板本身、建索引请求 | 同一项设置三处都能给，次序固定：组件模板按列出顺序后盖前，索引模板盖组件模板，建索引请求盖模板；启用前可以先模拟查看。部分对应：不记录每项最后来自哪层。 | S50 |

</details>
<!-- gen:seen:end -->

## 用起来是什么样

### 框架管什么

- 表由框架里唯一的引擎解释，业务代码不能绕过它自己去调某一行的处理函数，也不能在表外另开一条路。
- （S24）分发器的流程是固定的：按接口名取行，检查系统状态，检查权限，加载行里声明的前置对象（比如订单、租户），校验参数，调用处理函数，最后统一收尾、写审计、返回应答。处理函数里不再出现鉴权、加锁、限流。
- （S24）未知的接口名和没开放的占位行，统一返回同一个错误，不会进入任何处理函数。
- （S28）字段的解析、类型转换、范围检查、未知字段的拒绝都在引擎里。出错时引擎给出字段名和原因，业务代码拿到的已经是校验过的值。
- （S23）规则的求值顺序、命中后是否继续、没有命中时的缺省结论由引擎规定。整张规则表在装载时一起校验，通过后一次性替换，运行中的请求看到的要么是旧表要么是新表。
- （S05）查例外表的时机（对象建档时查一次）和多行命中时怎样合并，由查表函数规定一次；（S30）枚举、名字、分发表、文档都从同一份清单展开，业务代码不手写第二份。
- （S50）层的名单和先后只在一处声明；每一项从最优先的层往下找，第一个表了态的说了算；取某层出错按这层声明的档位办，不当成「这层没给」。
- （S50）跨项约束对合并后的整份做，通过了才整份启用；记下每一项是哪层定的，能查出来。

### 你写什么

- （S24）表里的一行：每个对外接口一行，写明权限、是否改数据、幂等策略、前置对象、参数规格、审计级别，一般五到八个属性。接口名是枚举里的一个成员。
- （S24）一个处理函数：签名固定，只接收上下文，只含业务，十来行到几十行。
- （S28）字段表里的一行：键、类型、范围、是否必填、默认值、值存到哪里，每个字段一行。
- （S23）规则表里的一行：条件加动作，再加一个显式写出的缺省结论；只有需要新的条件种类或动作种类时才写代码。
- （S05）一个按行为命名的标志，外加表里的一行：客户或型号的标识、标志、一句话说明来由。
- （S30）只维护那一份清单；其余写成清单的使用者，不手写第二份。
- （S50）项的登记，每项一行：名字、类型、范围、缺省、是否必填；需要时再写允许哪些层写、哪几项必须成套。
- （S50）每层一个取值来源，只交自己知道的「项和值」及出处，声明取不到时怎么办；有跨项约束再写一个校验函数。

### 写错了谁来拦

| 写错的情况 | 谁来拦 | 内核里的做法 |
|---|---|---|
| 枚举加了一个接口，表里没有对应的行 | 编译器 | io_uring 用 `io_uring/opdef.c:881-882` 的 `BUILD_BUG_ON` 断言表长等于 `IORING_OP_LAST`。 |
| 清单里加了一项，某个使用它的地方没跟上（S30） | 编译器 | `arch/x86/include/asm/kvm-x86-ops.h:2-4` 在使用者没定义展开宏时用 `BUILD_BUG_ON(1)` 让编译失败。 |
| 表里某一行漏填了处理函数或名字 | 启动时校验 | io_uring 启动时遍历全表，在 `io_uring/opdef.c:884-890` 用 `BUG_ON` 和 `WARN_ON_ONCE` 检查 `prep`、`issue`、`name`。 |
| 改数据的接口没有声明应答大小 | 运行时检查 | NFS 服务端到用到才检查：`fs/nfsd/nfs4proc.c:4048` 的 `BUG_ON` 判断 `op_rsize_bop` 为空，登记时没有检查。 |
| 请求里带了表里没有的字段名 | 运行时检查 | 挂载参数解析在 `fs/fs_context.c:144` 用 `invalf` 报「Unknown parameter」并点出名字。 |
| 处理函数里又自己做了一遍权限检查 | 只能靠评审 | DRM 的权限只在 `drivers/gpu/drm/drm_ioctl.c:599` 的 `drm_ioctl_permit` 里查，「处理函数里不许再查」内核里也只靠约定。 |
| 主流程里直接判断是哪家客户或哪种型号，没有走例外表（S05） | 只能靠评审 | USB 主流程只测标志，如 `drivers/usb/core/driver.c:1297` 的 `USB_QUIRK_RESET_RESUME`；`drivers/hid/hid-quirks.c:1327` 的 `hid_lookup_quirk` 里却直接比较厂商，内核里也只靠约定。 |
| 某处自己读某一层、又写一遍「有就用这个，否则用那个」（S50） | 只能靠评审 | TCP 的 SYN 重试次数没有统一取值函数，回退写法就地写了多处，如 `net/ipv4/tcp_timer.c:254` 和 `net/ipv4/tcp.c:4553` 读 `icsk_syn_retries`。业务侧只许经合并结果取值。 |
| 高层给了 0，被当成没给（S50） | 运行时检查 | `tcp_sock_set_syncnt` 把 0 挡在合法值外，见 `net/ipv4/tcp.c:3752`；声卡使用者层写 0 却不报错，取值时按 `if (cfg)` 当没给，见 `sound/hda/common/codec.c:538`。业务侧用缺席表示没设。 |
| 在不许的层写了某项，或必填项各层都没给（S50） | 启动时校验 | 内核里没有对应物（迁移新增）；业务侧在启动时第一次合并就全部列出后一起报错。 |

表里前三种（编译器、启动时校验、运行时检查）的行，落地成业务框架时应当做成 `build()` 时的检查或者测试：例如枚举与表行数对账、改数据的行必须声明幂等策略、字段键不能重复。S50 的前两行要补测试：给 0 值断言它生效，搜代码确认除合并函数外没有第二处读各层来源。

## 变体：怎么选

<!-- gen:variants:begin -->
先回答这个问题：**表里的一行是什么？**

| 变体 | 什么时候用它 | 它规定了什么 | 详细 |
|---|---|---|---|
| **S24 操作定义表** | 一行是一个对外的操作（命令、接口）。 | 系统对外的每个操作在总表里占一行，写明处理函数、需要的权限、参数规格等。唯一的分发器按行做完检查再调用，处理函数里只剩业务。 | [规格卡](S24-operation-table.md) · [源码走读](https://github.com/amwtke/x-shape/blob/master/shapes/examples/S24-operation-table.md) |
| **S28 声明式字段表** | 一行是一个字段。 | 每个字段的类型、范围、是否必填、默认值写成表里的一行，由通用的解析器统一校验；业务代码拿到的已经是校验过的值。 | [规格卡](S28-declarative-field-table.md) · [源码走读](https://github.com/amwtke/x-shape/blob/master/shapes/examples/S28-declarative-field-table.md) |
| **S23 规则表** | 一行是一条「条件→动作」的规则，按顺序求值，运行中可改。 | 业务规则写成一行行「条件→动作」的数据，由一个引擎按顺序求值。改规则是改数据不改代码，可以在运行中整体替换。 | [规格卡](S23-rule-table.md) · [源码走读](https://github.com/amwtke/x-shape/blob/master/shapes/examples/S23-rule-table.md) |
| **S05 例外表** | 一行是一个例外：某个钥匙对应的特殊标志。 | 标准流程不变，个别对象的特殊之处记在一张「钥匙→标志」的表里，流程在固定的几个点查标志做微调。 | [规格卡](S05-quirk-table.md) · [源码走读](https://github.com/amwtke/x-shape/blob/master/shapes/examples/S05-quirk-table.md) |
| **S50 分层取值** | 一行是一项设置，几层都能给：按写死的次序决定听哪一层的，能查出是谁定的。 | 同一项设置几层都能给，按写死的次序决定用谁的，能查出是哪层定的。 | [规格卡](S50-layered-settings.md) · [源码走读](https://github.com/amwtke/x-shape/blob/master/shapes/examples/S50-layered-settings.md) |
| **S30 单一事实源** | 表只写一份，枚举、名字、文档都从它生成。它是其余五种共同遵守的要求。 | 一份清单只写一次，枚举、名字、分发表、文档这些需要它的地方都从这一份生成；加一项只改一处。 | [规格卡](S30-single-source.md) · [源码走读](https://github.com/amwtke/x-shape/blob/master/shapes/examples/S30-single-source.md) |
<!-- gen:variants:end -->

## Linux 内核里

这个构形在内核里非常常见，光是原先的五个变体加在一起，独立子系统的证据数就有三十多个，几乎每个子系统对外暴露操作、解析参数、处理特例，都会落到这几张表里的某一种。

| 变体 | 内核里的哪一块 | 框架是谁 | 接进来的各家要写什么 |
|---|---|---|---|
| S24 | DRM 的 ioctl 分发 | `drivers/gpu/drm/drm_ioctl.c:797` 里的分发包装，先调 `drm_ioctl_permit` 查权限再调 `func` | 驱动在 `drm_ioctl_desc` 表里登记一行：命令号、处理函数、权限位、名字 |
| S28 | VFS 挂载参数解析 | `fs/fs_parser.c:104` 的 `__fs_parse`，统一做类型转换和范围校验 | 文件系统在 `fs_parameter_spec` 表里登记一行，如 `fs/fuse/inode.c:789` 的 `fuse_fs_parameters` |
| S23 | 网络防火墙规则（nf_tables） | `net/netfilter/nf_tables_core.c:250` 的 `nft_do_chain`，按序遍历规则、维护裁决寄存器 | 规则作者登记条件和动作的「种类」，规则本身是装载进来的数据行 |
| S05 | USB 设备的已知问题表 | `drivers/usb/core/quirks.c:753` 的 `usb_detect_quirks`，设备插入时查一次表 | 维护者在 `usb_quirk_list` 加一行：厂商和型号、对应的行为标志 |
| S30 | LSM 安全钩子清单 | 预处理期反复展开同一份清单，`security/bpf/hooks.c:13` 这样的使用者各自 `#include` 它 | 新增一个安全钩子只在 `lsm_hook_defs.h` 里加一行，使用者不用改 |
| S50 | 声卡的引脚配置 | `sound/hda/common/codec.c:526` 的 `snd_hda_codec_get_pincfg`，依次查使用者、驱动、硬件三层 | 各层只交「引脚号和值」；驱动写几行数据 |

S50 按「同一代码库只算一家」数有 5 家：声卡的引脚配置、ext4 挂载选项、网络（TCP 参数和网卡设置）、驱动核心的设备属性、启动参数。一致的是按固定次序取最优先的那层（启动参数只固定拼接次序，盖不盖由各参数的处理函数定）。不一致的地方：「没设」有的用 0，有的看表里有没有这一行，ext4 另用一组位记；合并后整份校验只有 ext4 做了；能查出是哪层定的只有声卡、ext4、网卡设置做了一部分；启动参数的拼接次序连各架构都不一样。逐家的位置见 [S50 规格卡](S50-layered-settings.md) 第 4 节。

每个变体各有一页源码走读，见上面「变体：怎么选」表格的最后一列。

## 对应的设计模式

<!-- gen:gof:begin -->
| 模式 | 关系 | 说明 | 业界软件里的例证 |
|---|---|---|---|
| 解释器 Interpreter | 直接 | S23、S28 的引擎就是一个小解释器，表是它的程序。 | [Spring](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spring.md)：`authorizeHttpRequests`、`RequestMatcherDelegatingAuthorizationManager`<br>[Spark](https://github.com/amwtke/x-shape/blob/master/shapes/compare/spark.md)：`RuleExecutor.Batch(name, strategy, rules*)`、`FixedPoint`、`Once`<br>[Redis](https://github.com/amwtke/x-shape/blob/master/shapes/compare/redis.md)：`ACL SETUSER alice on >pwd ~cache:* +@read` |
| 命令 Command | 部分 | S24 的一行描述一个命令：做什么、要什么权限、参数是什么。 | [Redis](https://github.com/amwtke/x-shape/blob/master/shapes/compare/redis.md)：命令表：arity、flags、ACL 类别、`key_specs` |

23 个模式的完整对照见 [compare/design-patterns.md](https://github.com/amwtke/x-shape/blob/master/shapes/compare/design-patterns.md)，例证的出处在各软件的对照页里。
<!-- gen:gof:end -->

## 别用错

<!-- gen:confuse:begin -->
- 和 X01 插件：行里只有数据，用表；每一家要写自己的代码，用插件。操作表（S24）的每行会指向一个处理函数，但权限、校验这些共性都在行里声明。
- 和 X12 的钩子（S22）：检查规则是数据、运营能改，用规则表；检查者是一个个代码模块，用钩子。
- S50 和 X12 的先缺省后定制（S43）：各层交的是「项和值」这样的数据，用 S50；各方交的是回调代码、按次序改同一个对象，用 S43。
- S50 和 S05：S05 是一份通用做法，加按钥匙查到的例外标志；S50 是同一项设置在几层都可能出现，优先的一层盖掉其余。
- S50 和 X13 的约束聚合（S25）：各方的要求都算数、取最严的，用 S25；只听优先的那一层，用 S50。
<!-- gen:confuse:end -->

## 最小示意

演示的是对外开放接口的清单：每个接口一行，写明处理函数、需要的权限、是否幂等、入参的字段规格；唯一的分发器按行做完鉴权和参数校验再调用处理函数。主要演示 S24（参考 `shapes/S24-operation-table.md` 第 5 节的落地草图），入参字段规格那一小段演示 S28（参考 `shapes/S28-declarative-field-table.md` 第 5 节的落地草图）。

下面是示意，没有编译过，类名和方法名都不是定稿。

```java
enum Api { CREATE_ORDER, CANCEL_ORDER, QUERY_ORDER }

// 一个字段表，S28：描述 CREATE_ORDER 的入参
FieldTable<CreateOrderReq> CREATE_SPEC = FieldTable.<CreateOrderReq>builder()
    .field(Field.ORDER_NO, Type.string(1, 32)).required().into(CreateOrderReq::setOrderNo)
    .field(Field.AMOUNT, Type.decimal("0.01", "1000000", 2)).required().into(CreateOrderReq::setAmount)
    .build();

// 操作表，S24：每个接口一行
OperationTable<Api, ApiCtx> table = OperationTable.<Api, ApiCtx>builder()
    .op(Api.CREATE_ORDER, OrderHandlers::create)
        .permission(Perm.TRADER).idempotent(Idem.BY_REQUEST_ID)
        .params(CREATE_SPEC).mutates(true)
    .op(Api.CANCEL_ORDER, OrderHandlers::cancel)
        .permission(Perm.TRADER).idempotent(Idem.BY_NATURAL_KEY)
        .requires(Pre.ORDER_IN(OrderState.PAID)).mutates(true)
    .op(Api.QUERY_ORDER, OrderHandlers::query)
        .permission(Perm.PUBLIC_READ).mutates(false)
    .build();                               // 每个枚举成员恰有一行；mutates 的行必须声明幂等策略

// 分发器：查行、鉴权、加载前置、校验字段，再调用处理函数
Response r = new Dispatcher(table, authz).dispatch(Api.CANCEL_ORDER, rawRequest);
```

- **框架规定死的**：分发流程只有一条，查行、鉴权、校验、调用处理函数的顺序固定；处理函数里不出现权限判断或字段解析。
- **业务自由填的**：每个接口一行的权限、幂等策略、前置条件、字段规格；每个字段一行的类型、范围、是否必填。
- **build() 会拒绝的**：枚举成员和表里的行数对不上；某个改数据的接口没写幂等策略；字段的范围写反（下界大于上界）。

规则表（S23）和例外表（S05）都是表驱动，但不是这里演示的接口清单：规则表的行是「条件到动作」，每来一个事件都要重新求值，比如按交易金额和历史次数判断要不要人工复核；例外表的行是某个具体对象的特殊之处，绑定或建档那一刻查一次就固定下来，比如某个合作方的接口有已知问题需要绕过。两者都不描述对外接口本身。分层取值（S50）另见 [S50 规格卡](S50-layered-settings.md) 第 5 节的落地草图。
