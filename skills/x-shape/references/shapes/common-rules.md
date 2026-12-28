<!-- 由 tools/build_skill.py 从 shapes/common-rules.md 生成，不要手改。原文：https://github.com/amwtke/x-shape/blob/master/shapes/common-rules.md -->

# 通用规矩：每张卡都要守的两条

这一页讲两条规矩。G1：缺省从严，放宽要显式写。G2：撞名、缺项、写了不生效，都当场报错。内核里很多子系统在守，Spring Security 和 Spring Boot 里也反复出现。

它们没有立成构形。构形要三样齐全：框架固定的流程、业务要填的扩展点、检查。这两条没有扩展点，业务不需要填什么，只是「遇到这种情况一律这样处理」。但每张卡落地时都会碰到，所以单独写一页，让每张卡引用。

怎么用：写任何一张卡的代码时，都过一遍这两条。有的卡已经把它落成了自己的规则，见本页最后的对照表。卡上没写的，按本页办。

## G1 缺省从严，放宽要显式写

### 说的是什么

使用者什么都不写时，得到的是最严的那种行为：不放行、不外露、不启用、不信任。要放宽，必须在一个看得见的地方写出来，比如一个开关、一行名单、一个标志。写多少放多少。

判别问句：**使用者什么都不写时，得到的是最严的行为吗？**

### 内核里的做法

| 做法 | 在哪里 | 谁来检查 |
|---|---|---|
| 显卡驱动的命令，只有带 `DRM_RENDER_ALLOW` 标志的才能从渲染节点调用 | `drivers/gpu/drm/drm_ioctl.c:615-618` 的 `DRM_RENDER_ALLOW` | 运行期，`drm_ioctl_permit` 返回 `-EACCES` |
| 用 `kmem_cache_create` 单独建的内存缓存，对象缺省不能和用户空间互拷，要放开须在建缓存时声明一段区域。`usersize` 为 0 表示没有声明。通用的 `kmalloc` 缓存整块放开（`mm/slab_common.c:735` 的 `create_boot_cache`） | `include/linux/slab.h:299-303` 的 `usersize`；`mm/slub.c:8075-8081` | 运行期（开了 `CONFIG_HARDENED_USERCOPY` 时），越界走 `usercopy_abort` |
| 声明的区域本身写错（超出对象）时，整段作废，按没声明处理 | `mm/slab_common.c:362-367` 的 `usersize` | 建缓存时 `WARN_ON` |
| genetlink 分界点（`resv_start_op`）之后的命令没给属性策略时，装上一个拒绝一切属性的策略 | `net/netlink/genetlink.c:111-116` 的 `genl_policy_reject_all` | 框架代填，运行期拒绝 |
| genetlink 协议族缺省只在初始网络命名空间里可见，要进别的命名空间须设 `netnsok` | `net/netlink/genetlink.c:1166-1168` 的 `netnsok` | 运行期，返回 `-ENOENT` |
| TCP 拥塞算法缺省只有特权用户能选，放给普通用户要带 `TCP_CONG_NON_RESTRICTED` | `include/net/tcp.h:1226-1227`；`net/ipv4/tcp_cong.c:436-437` | 运行期，返回 `-EPERM` |
| 系统调用过滤器返回了不认识的裁决值，按杀掉处理 | `kernel/seccomp.c:1355-1358` 的 `SECCOMP_RET_KILL_PROCESS` | 运行期 |
| Landlock 沙箱里，列为受管的访问类型，没有规则放行就拒绝 | `security/landlock/ruleset.c:707-711` 按 `handled` 置上待放行位；`security/landlock/fs.c:565-567` 的 `is_layer_masks_allowed` 要求规则把位全部清掉 | 运行期 |
| 模块只能用声明了导出的符号 | `include/linux/export.h:89-90` 的 `EXPORT_SYMBOL`；`scripts/mod/modpost.c:1749-1752` | 构建期，`modpost` 报 `undefined!`（可配置成只告警） |

### 框架里的做法

对照源码时归在这一条下的条目，两份清单各有 5 条，这里各摘 3 条。括号里是编号，详见 [Spring Security 清单](https://github.com/amwtke/x-shape/blob/master/archs/spring-security/out.md) 和 [Spring Boot 清单](https://github.com/amwtke/x-shape/blob/master/archs/spring-boot/out.md)。

| 框架 | 做法 |
|---|---|
| Spring Security | WebFlux、RSocket、WebSocket 下什么授权规则都没写时不放行（`Z08-16`）；路径里带编码斜杠、分号这类可疑请求默认拒收（`Z13-19`）；XML 里只写一个 `<http>` 就带上跨站请求防护和安全响应头，只能显式关（`Z07-14`） |
| Spring Boot | 配置文件位置写错时默认启动失败，加了 `optional:` 前缀才放过（`Z02-06`）；切片测试缺省换成内嵌库，不连应用配置的真实库（`Z24-20`）；只在开发期用的依赖不进可执行包（`Z12-03`） |

### 业务里怎么写

- 新增一个接口，没写谁能访问，就要求登录并且没有任何角色能用。要匿名访问，在定义里写明。
- 新接入一个支付渠道，缺省是停用。运营在名单里打开哪个商户，哪个商户才走它。
- 白名单为空等于全部拒绝。要表达「全部放行」，写一个单独的、醒目的值。
- 对外返回的对象新增一个字段，缺省不输出，列进输出清单才输出。
- 功能开关缺省关。读开关失败（配置中心不可用）也按关处理。
- 一个调用方能看哪些租户的数据，缺省一个都看不到。

### 什么时候可以例外

常见的一种：为了不打坏已经在用的老调用方。做法是划一个分界点，分界点之前的宽松行为冻结不动，之后新增的一律从严，而且不提供关掉严格的开关。见 [S29 可扩展接口契约](S29-extensible-contract.md) 的 R7。

内核里为老调用方留的宽松行为，例如：

- netlink 旧的解析函数 `nla_parse_deprecated` 用宽松档（`include/net/netlink.h:731-737` 的 `NL_VALIDATE_LIBERAL`），`nla_parse` 用严格档（`:706-712`）。
- Landlock 只限制规则集里声明受管的访问类型，另有 `LANDLOCK_ACCESS_FS_REFER` 不声明也拒绝（`security/landlock/access.h:27-28` 的 `_LANDLOCK_ACCESS_FS_INITIALLY_DENIED`）。文档写明理由：系统升级不该让沙箱自己变严（`Documentation/userspace-api/landlock.rst:423-426` 的 `handled_access_fs`）。

内核里也有缺省放行的地方：genetlink 的命令缺省不查权限，带了 `GENL_ADMIN_PERM` 或 `GENL_UNS_ADMIN_PERM` 才查（`net/netlink/genetlink.c:1182-1188`）。业务系统的新接口不要照搬。

### 给 coding agent 的硬规则

| 编号 | 硬规则 | 怎么查 | 内核对应 |
|---|---|---|---|
| G1-1 | 对外接口没有显式声明放行范围时，拒绝访问 | 加一个不写任何权限声明的接口，测试断言未登录和普通用户的请求都被拒 | genetlink 的拒绝策略是同类做法；接口鉴权为**迁移新增** |
| G1-2 | 名单、范围、配额这类放行配置，空值和缺失都按「一个不放」处理 | 分别给空名单和不给名单，断言全部请求被拒 | `usersize` 为 0 即不可拷 |
| G1-3 | 新增的渠道、插件、功能缺省停用 | 只部署代码、不改配置，断言它收不到任何流量 | **迁移新增** |
| G1-4 | 对外输出按字段清单放行，不按排除名单 | 给内部对象加一个字段，断言对外响应不变 | 声明拷贝区域的做法同类 |
| G1-5 | 放行判断遇到不认识的值、读不到配置、判断本身出错，按拒绝处理 | 注入未知的裁决值和配置读取异常，断言拒绝 | `seccomp` 的 `default` 分支 |
| G1-6 | 每一处放宽都写在定义或配置里，能被列出来 | 导出放宽清单并和评审过的快照比对，多出一项即失败 | **迁移新增** |

### 验收办法

(a) 拿一份什么都不配的环境起服务，逐个访问所有接口，断言只有显式放开的能通。(b) 按 G1-2、G1-5 做空值、缺失、异常三组测试。(c) 列出全部放宽项，逐项能说出谁批的、为什么。

## G2 撞名、缺项、写了不生效，都当场报错

### 说的是什么

分三种。

- **撞名**：两家登记同一个名字或键。登记时就拒绝，不许后到的悄悄盖掉先到的。
- **缺项**：必填的没给。登记或启动时就报错，不留到第一次用到时。
- **写了不生效**：不认识的键或标志、放错位置的配置、被别处盖掉而不起作用的值。报错，不许悄悄忽略。

报错要一次报全，指明是哪一项，给出改法。

判别问句：**照现在的写法，有没有哪一项会被悄悄忽略，或者系统只能猜一个？**

### 内核里的做法

| 种类 | 做法 | 在哪里 | 谁来检查 |
|---|---|---|---|
| 撞名 | 同名文件系统再登记，返回 `-EBUSY` | `fs/filesystems.c:85-87` 的 `find_filesystem` | 登记时 |
| 撞名 | 同一总线上同名驱动再登记，打印驱动名并拒绝 | `drivers/base/driver.c:242-247` 的 `driver_find` | 登记时 |
| 撞名 | 同一目录下同名对象，报出完整路径 | `fs/sysfs/dir.c:62-64` 的 `sysfs_warn_dup`；`lib/kobject.c:247-249` | 登记时 |
| 撞名 | genetlink 协议族重名返回 `-EEXIST`；一个协议族里命令号重复返回 `-EINVAL` | `net/netlink/genetlink.c:791-794`、`:589-592` 的 `i.cmd == j.cmd` | 登记时 |
| 撞名 | 两个模块导出同一符号，报错里写出先导出的是谁 | `scripts/mod/modpost.c:356-359` 的 `exported twice`；`kernel/module/main.c:1485-1489` 的 `exports duplicate symbol` | 构建期；两个树外模块之间的重名到装载时才拒绝 |
| 撞名 | 文件系统参数表里重名（旗标写法和带值写法可以并存），每一处都打印出来再判失败 | `fs/fs_parser.c:393-405` 的 `Duplicate` | 登记时，只在开了 `CONFIG_VALIDATE_FS_PARSER` 时（`fs/Kconfig:12-16` 的 `VALIDATE_FS_PARSER`） |
| 缺项 | 拥塞算法缺少必填回调，拒绝登记 | `net/ipv4/tcp_cong.c:81-84` 的 `does not implement required ops` | 登记时 |
| 缺项 | IO 调度器缺少 `finish_request` 等必填回调，拒绝登记 | `block/elevator.c:501-505` | 登记时，`WARN_ON_ONCE` |
| 缺项 | genetlink 操作既没有 do 也没有 dump，拒绝登记 | `net/netlink/genetlink.c:582-583` 的 `GENL_CMD_CAP_DO` | 登记时 |
| 不生效 | 不认识的挂载参数，报出文件系统名和参数名 | `fs/fs_context.c:143-144` 的 `Unknown parameter` | 运行期 |
| 不生效 | 新系统调用遇到未知标志返回 `-EINVAL` | `Documentation/process/adding-syscalls.rst:70-77`；`fs/open.c:1201-1204` | 运行期；「每个调用都要查」仅约定 |
| 不生效 | `openat2` 不创建文件却传了 `mode`，这个值用不上，直接拒绝 | `fs/open.c:1215-1217` 的 `how->mode` | 运行期 |
| 不生效 | 用 `copy_struct_from_user` 的系统调用里，调用方结构体比内核认识的长，多出部分非零返回 `-E2BIG` | `include/linux/uaccess.h:408-411` 的 `check_zeroed_user` | 运行期 |
| 不生效 | 分界点之后的命令又设了宽松校验开关，拒绝登记 | `net/netlink/genetlink.c:585-587` 的 `resv_start_op` | 登记时 |
| 不生效 | 建沙箱规则集时声明了内核不认识的访问位，拒绝 | `security/landlock/syscalls.c:233-236` 的 `LANDLOCK_MASK_ACCESS_FS` | 运行期 |

### 框架里的做法

详见 [Spring Boot 清单](https://github.com/amwtke/x-shape/blob/master/archs/spring-boot/out.md)。[Spring Security 清单](https://github.com/amwtke/x-shape/blob/master/archs/spring-security/out.md) 里也有一个缺项的例子，这里借来用：客户端登记时客户端编号、授权类型这类必填项缺了，`build()` 就失败（`Z16-09`）。这一条在安全清单里归在「缺省从严，放宽要显式写」和「可信对象只能从一个关口造出」两个主题下。Boot 清单里归在本条下的是下面 6 个编号。

| 种类 | Spring Boot 的做法 |
|---|---|
| 撞名 | 多个缓存管理器里有同名缓存时，按名操作直接拒绝，不随便挑一个（`Z28-04`）；测试里自动配置的模拟服务器绑到了不止一个客户端时，报错而不挑一个（`Z22-14`） |
| 缺项 | 选了异步或延迟引导却没有可用的执行器时报错（`Z25-07`） |
| 不生效 | 写在未激活文档里、本该决定激活条件的值，启动失败（`Z02-07`）；健康检查分组里写了不存在的名字，启动失败并给改法（`Z16-09`） |
| 不生效 | 几个只能配一个的配置项配了多个，各模块走同一个入口报错（`Z03-14`） |

### 业务里怎么写

- 两个团队都登记了 `alipay` 这个渠道名：启动失败，报错里写出两个实现类。
- 退款处理器没实现查单方法：`build()` 失败，不等到第一次超时才发现。
- 配置里写了 `timout: 3s`（拼错）：启动失败，列出这个键和相近的正确写法。
- 在按渠道的配置段里写了一个只能全局设置的项：启动失败，指出应该写在哪里。
- 环境变量和配置文件给了同一项、按优先级只有一个生效：要么报错，要么启动时打印出谁盖掉了谁。分层覆盖是设计好的功能时见 [S50 分层取值](S50-layered-settings.md)。
- 一次校验出五处错，五处一起报。

### 什么时候可以例外

同样是为了兼容，或者为了让新程序能跑在旧系统上。例外要冻结范围，并尽量留下日志。内核里的例子：

- 老的 `open` 系统调用悄悄清掉不认识的标志，`openat2` 全部检查（`fs/open.c:1197-1199` 的注释 `Older syscalls implicitly clear`）。
- KVM 的 `KVM_CAP_DISABLE_QUIRKS` 静默裁掉不支持的位，后来的 `KVM_CAP_DISABLE_QUIRKS2` 拒绝（`arch/x86/kvm/x86.c:6732-6739`）。
- 模块加载时不认识的参数只告警后忽略（`kernel/module/main.c:3317` 的 `unknown parameter`）。
- 内核命令行里不认识的参数打一条提示，交给用户空间（`init/main.c:894` 的 `Unknown kernel command line parameters`）。那一段可能本来就是给别人的。

业务系统里，「可忽略」要由发送方显式声明，接收方不猜（S29 的 R9）。

### 给 coding agent 的硬规则

| 编号 | 硬规则 | 怎么查 | 内核对应 |
|---|---|---|---|
| G2-1 | 同名或同键的第二次登记失败，不覆盖 | 登记同名的第二家，断言启动失败且报错里有两家的名字 | 查重见上表；两家名字都报见 `modpost`，别处多数只报一个 |
| G2-2 | 必填的扩展点和配置项在 `build()` 或启动时查齐 | 逐项去掉必填项，断言启动失败并指明是哪一项 | 必填回调检查 |
| G2-3 | 不认识的键、标志、枚举值一律报错 | 给一个不认识的配置键，断言启动失败并列出这个键 | `Unknown parameter`、未知标志检查 |
| G2-4 | 位置不对或在当前模式下用不上的配置报错 | 把仅某模式可用的项写到另一模式下，断言启动失败 | `mode` 与 `resv_start_op` 的拒绝 |
| G2-5 | 多个来源给同一项时，覆盖顺序写进定义；顺序之外的重复报错 | 在同一层给两次同一项，断言启动失败 | 个别地方做到：挂载时 `source` 给两次报错（`fs/fs_context.c:88-89` 的 `Multiple sources`）；覆盖顺序写进定义是**迁移新增** |
| G2-6 | 定义期的错误收集齐了一次抛出，每条含出错项和改法 | 一次构造三处错误，断言异常里三处都在 | 内核多数遇到第一处就返回，要求报全是**迁移新增** |

### 验收办法

(a) 为三种错各写反例配置，断言启动失败，且报错里能找到出错项的名字。(b) 用当前全部真实配置跑一次启动检查，作为流水线的一步。(c) 搜代码里「取不到就用缺省值」「后登记覆盖」的写法，逐处说明为什么不算违反本条。

## 各卡里已有的对应规则
<!-- common-rules:map:begin -->
下表列出各张规格卡里已经把这两条落成具体规则的地方：`R`、`C`、`D` 开头的是卡上第 3 节的规则编号，「硬规则」是第 7 节的编号。卡上没有对应规则的那一格，写代码时按本页的硬规则办。

| 规格卡 | G1 缺省从严 | G2 撞名 | G2 缺项 | G2 写了不生效 |
|---|---|---|---|---|
| [S01 接口表](S01-ops-table.md) | — | — | R3、硬规则 2 | — |
| [S02 注册与匹配表](S02-registry-match-table.md) | — | R4（硬规则 6） | R11（硬规则 6） | — |
| [S03 可切换策略](S03-switchable-policy.md) | — | R4（硬规则 3）、R14（硬规则 9） | R3、R7（硬规则 2）、硬规则 6 | — |
| [S04 认领链](S04-claim-chain.md) | — | — | R5（硬规则 5） | — |
| [S05 例外表](S05-quirk-table.md) | — | R5（硬规则 5） | R4（硬规则 4） | R11（硬规则 8） |
| [S06 能力协商与回退](S06-capability-negotiation.md) | R10（硬规则 8） | 硬规则 3 | — | R4（硬规则 6） |
| [S07 中立中间表示](S07-neutral-ir.md) | — | — | R5（硬规则 6）、硬规则 7 | R3、R4（硬规则 5） |
| [S08 可逆步骤梯](S08-reversible-step-ladder.md) | — | — | R1（硬规则 1）、R8 | — |
| [S10 三段式协商](S10-three-phase-negotiation.md) | — | — | R8（硬规则 1） | — |
| [S12 升级阶梯](S12-escalation-ladder.md) | — | — | R5（硬规则 5）、R8（硬规则 6）、R10 | — |
| [S17 每租户实例](S17-per-tenant-instance.md) | — | — | R4、硬规则 5 | — |
| [S18 请求对象与完成回调](S18-request-completion.md) | — | — | 硬规则 1 | — |
| [S19 边界兑现](S19-settle-at-boundary.md) | — | — | — | R10（硬规则 3） |
| [S20 事件通知链](S20-notifier-chain.md) | — | — | R10（硬规则 1） | — |
| [S21 事件位与单消费者](S21-event-bits-single-consumer.md) | — | — | 硬规则 5 | — |
| [S22 钩子点与裁决栈](S22-hook-verdict-stack.md) | R11（硬规则 10）、硬规则 9 | 硬规则 5 | R4（硬规则 1）、R11（硬规则 10） | — |
| [S23 规则表](S23-rule-table.md) | — | — | R13（硬规则 3）、硬规则 5 | R8（硬规则 8）、R5、R9 |
| [S24 操作定义表](S24-operation-table.md) | — | — | D2（硬规则 1）、D6（硬规则 4） | D3（硬规则 5）、D5（硬规则 6） |
| [S25 约束聚合](S25-constraint-aggregation.md) | — | — | R8（硬规则 1） | — |
| [S26 层级配额记账](S26-hierarchical-charge.md) | R8（硬规则 6） | — | — | — |
| [S28 声明式字段表](S28-declarative-field-table.md) | — | R1 | 硬规则 4、R9 | R3 |
| [S29 可扩展接口契约](S29-extensible-contract.md) | R7（硬规则 8）、R8、R9（硬规则 4）、R14（硬规则 10） | — | 硬规则 1 | R1（硬规则 4）、R2（硬规则 5）、R9（硬规则 4） |
| [S30 单一事实源](S30-single-source.md) | — | — | R2（硬规则 2） | — |
| [S31 上下文契约](S31-context-contract.md) | — | — | C1（硬规则 1） | — |
| [S32 自注册](S32-self-registration.md) | — | R12（硬规则 7） | — | — |
| [S33 意图日志与重放](S33-intent-log-replay.md) | — | — | R4（硬规则 3） | R4（硬规则 6） |
| [S37 心跳与租约](S37-heartbeat-lease.md) | R6（硬规则 7）、硬规则 11、R13（硬规则 10） | — | 硬规则 4、硬规则 11 | — |
| [S39 改时通知失效](S39-invalidate-on-change.md) | — | — | R1（硬规则 1） | — |
| [S40 用时校验](S40-validate-on-use.md) | R4（硬规则 5） | — | R8（硬规则 6） | — |
| [S41 同接口套层](S41-wrapper-stack.md) | R10（硬规则 9） | R9（硬规则 4） | R9（硬规则 4） | — |
| [S42 一次性凭据](S42-one-time-credential.md) | R7（硬规则 5） | — | — | — |
| [S43 先缺省后定制](S43-defaults-then-customize.md) | — | R8（硬规则 7） | — | — |
| [S44 退避重试](S44-backoff-retry.md) | R2（硬规则 4） | — | — | — |
| [S45 熔断与回退](S45-circuit-breaker.md) | — | — | R13（硬规则 9） | — |
| [S46 死信转存](S46-dead-letter.md) | 硬规则 9 | — | — | — |
| [S47 按键限速](S47-rate-limit.md) | R4（硬规则 4） | — | R12（硬规则 6）、R10（硬规则 9） | — |
| [S49 硬上限](S49-hard-cap.md) | R6（硬规则 6） | — | — | — |
| [S50 分层取值](S50-layered-settings.md) | — | — | R13（硬规则 7）、R12 | R10（硬规则 5）、R11（硬规则 6） |
| [S52 同流程参数表](S52-peer-parameter-table.md) | R4（硬规则 3） | R3（硬规则 2） | R5（硬规则 4） | 硬规则 4 |
| [S53 进度位点续做](S53-progress-cursor-resume.md) | R12（硬规则 9）、R13 | R15 | R2（硬规则 2） | — |
| [S54 幂等受理](S54-idempotent-receipt.md) | R9 | — | R7（硬规则 2） | — |
| [S55 协作式停止](S55-cooperative-stop.md) | R12（硬规则 12）、R16（硬规则 15） | — | R6（硬规则 7） | — |
| [S56 代次隔离](S56-generation-fencing.md) | — | — | R15（硬规则 9） | — |
| [S57 按时刻表触发](S57-schedule-trigger.md) | — | — | R4（硬规则 2）、R13 | — |

没有列出的卡（S09、S11、S13、S14、S15、S16、S27、S34、S35、S36、S38、S48、S51）没有主要讲这两条的规则。其中有几张的规则顺带要求某项必须声明，没有收进表里。
<!-- common-rules:map:end -->

## 和「反复出现的六类问题」的关系

[构形的形式化描述](https://github.com/amwtke/x-shape/blob/master/formal/README.md) 里有一张「反复出现的六类问题」表，讲的是内核里不会遇到、业务落地时要定的六类事，例如进程中途消失、调出去结果不明。这一页讲的是内核和框架里都在守的两条规矩。两页都是每张卡要过一遍的。

## 核对记录

- 内核引用按 Linux 7.0 源码打开核对。写这一页的 agent 自己核对一遍；2026-12-27 又由另一个没有参与写作的 agent 逐条回源核对原有的 41 条，查出需要改的地方 14 处，其中说错或说过头的 7 处，其余是补限定范围。改完后这一页的内核引用为 44 条。`tools/cite_check.py` 只查行号和标识符，说法是否属实靠人读。
- 框架做法取自 `archs/spring-security/out.md` 和 `archs/spring-boot/out.md` 的清单条目。第二次核对对过清单里的编号和描述；框架源码只抽看了几处。
- 对照表由扫卡的结果汇总。拿不准的 34 处逐个看过卡上原文：原地保留 14 处，挪到别的列 2 处，删掉 18 处。没标拿不准的抽查 15 处，查出 1 处不合，另在补扫时发现 1 处放错列。S52 是补扫时加的行。S53 到 S57 五行是 2026-12-28 加卡时由写卡的人对着卡填的，没有另请人扫。
- G1 里，「新渠道缺省停用」「放宽项可列出」内核没有对应物；接口鉴权只有同类做法。G2 里，「重复来源报错」「一次报全并给改法」内核只有个别地方做到，业务侧按迁移新增对待。
- 内核里「未知标志要查」是写在文档里的约定，没有机器检查每个系统调用是否都查了。
