# S28 声明式字段表（Declarative Field Table）

> **一句话**：接口的每个字段或参数是一张有类型的表里的一行（名字或编号、类型、取值范围或枚举、标志、存到哪里），解析、类型和范围校验、拒绝未知键、结构化报错都由引擎按表完成，业务代码拿到的是已校验的有类型的值。
> **属于**：[X03 表驱动](X03-table-driven.md)｜**填补的空白**：版本演进｜**证据**：8 个以上独立子系统（netlink、VFS 挂载、sysctl 与模块参数、DRM 属性、hwmon/iio、cgroup 接口文件、RDMA uverbs、设备树绑定、Rust `module!`），置信度 高
> **来源笔记**：z04 04.9、04.14；z02 02.2；z13 13.5、13.6、13.7；z01 01.10；z18 18.4；z11 11.6；z10 10.4、10.11、10.14；z21 21.9；z20 20.9；z14 14.7、14.10；z17 17.14；z15 15.9

<!-- figure:begin -->
<img src="figures/S28-declarative-field-table.svg" alt="S28 声明式字段表" width="440">

**读图**：左边是外面送来的原始输入，乱而不可信。中间一列橙色的环是声明出来的字段表：每个字段是什么类型、允许什么范围，一行一个。引擎拿输入逐项对表，对不上的在这里就被拒绝；过了表的（右边排齐的点）才交给业务代码，业务代码里不再写校验。
<!-- figure:end -->

## 1. 什么时候用
- BA 交来的是一份数据字典或参数表：字段名、类型、长度、是否必填、取值范围、枚举值，要求「照着表做校验」。
- 业务文档要求「参数不合法时告诉调用方是哪个字段、为什么」，而不是笼统的「参数错误」。
- 业务文档要求「传了不认识的字段要明确拒绝」，或者相反「旧客户端多传的字段忽略并告警」，两种都要有明确口径。
- 配置项清单：每项有类型、范围、是否允许运行时修改、谁能改、改后何时生效。
- 同一份字段定义要同时用于入参校验、接口文档、管理页面的表单，不希望三处各写一遍。
- 不适用：清单的行不是「某个接口的字段」，而是任意一份要在多处保持一致的清单（状态码、单据类型、事件），用 S30。
- **与 S30 的区别（最易混淆）**：S28 讲「一个接口的各个字段怎样声明和校验」，行是字段，列是类型、范围、标志、去向，主角是引擎对每个字段做的解析和校验。S30 讲「任何一份清单怎样只写一次、其余全部由它展开」，行可以是任何东西，主角是展开：枚举、名字字符串、分发表、文档都从这一份清单生成。判别问题：这张表的行是不是某个接口的字段，并且引擎要按行做校验？是，用 S28。问题是「同一份清单在好几处各写一遍而不一致」？用 S30。两者常叠加：S28 的字段表本身就是 S30 的一个事实源，表里的键枚举、对外文档、导出都应从它展开。
- 与 S24 的区别：S24 的行是整个系统的对外操作，S28 的行是一个操作内部的字段；S24 的「参数规格」列指向的就是一张 S28 的表。
- 与 S29 的区别：S28 管当下怎样声明和校验字段，S29 管字段将来怎样增加而不破坏老客户端；两者的交界是「新老字段的严格度分界」，见第 2 节旋钮 2。
- 与 S23 的区别：S23 的行是「条件加动作」，可以跨字段；S28 的行只描述单个字段自己的合法性。跨字段的约束（A 填了则 B 必填）放 S23 或处理函数，不塞进字段行。

## 2. 构形
### 框架这边：固定的流程（业务代码不能改）
综合 `fs/fs_parser.c:104-132`（`__fs_parse`）、`fs/fs_context.c:118-145`（`vfs_parse_fs_param`，末尾 `invalf`）、`lib/nlattr.c:393-433`（`validate_nla`）、`rust/macros/module.rs:204-292`（`EXPECTED_KEYS` 与有序字段解析）：
1. 按键（名字或编号）在表里查行。查不到，进入「未知键」处理：拒绝并点名，或按表级策略忽略。
2. 检查行上的标志：弃用则告警（`fs/fs_parser.c:117-118`，`fs_param_deprecated`）；只读则拒绝（`drivers/gpu/drm/drm_property.c:949-950`，`DRM_MODE_PROP_IMMUTABLE`）；可见性与权限由行决定（`mode`、`is_visible`）。
3. 按行的类型把输入转成有类型的值，并按行的范围、掩码、长度、枚举校验。校验全部在引擎里，处理函数拿到的值已合法。
4. 任何一步失败，用结构化错误返回：哪个字段、为什么（netlink 的 `struct netlink_ext_ack` 带 `bad_attr` 和 `policy`，`include/linux/netlink.h:82-91`；挂载的 `invalf` 带键名，`fs/fs_context.c:144`）。
5. 成功则把值交给行指定的去向：写进行里指明的存储（sysctl 的 `.data`）、或返回行的编号加结果联合体由调用方按编号分派（`fs_parse()` 返回 `opt`）。
6. 反方向：同一张表导出给对端或界面（`netlink_policy_dump_add_policy`，`net/netlink/policy.c:126`；sysfs 属性组生成文件；KVM 统计描述宏 `STATS_DESC_COMMON` 给出类型和单位，`include/linux/kvm_host.h:1947-1955`，各项偏移由 `offsetof` 给出，`:1959`，用户态经 `KVM_GET_STATS_FD` 读取，`virt/kvm/kvm_main.c:4634`）。

### 业务这边：要填的扩展点
| 扩展点（列） | 含义 | 必填 | 缺省时引擎怎么做 | 调用时机与上下文 |
|---|---|---|---|---|
| 名字或编号 | 行的键，对外契约 | 是 | 不可缺 | 步骤 1；`fs_parameter_spec.name`（`include/linux/fs_parser.h:40-48`）、netlink 属性编号 |
| 类型 | 值的种类，决定转换方式 | 是 | 不可缺 | 步骤 3；`fsparam_u32/bool/enum/...`（`include/linux/fs_parser.h:116-141`，如 `fsparam_u32` 在 :120）、`NLA_U32` 等 |
| 范围、掩码、枚举表 | 合法取值 | 否 | 不限制，只按类型检查 | 步骤 3；`NLA_POLICY_RANGE`（`include/net/netlink.h:431`）、`NLA_POLICY_MASK`（`:462`）等宏、sysctl 的 `extra1/extra2`（`include/linux/sysctl.h:174-175`，`void *extra1`） |
| 标志 | 弃用、可空、可否定、只读、必填 | 否 | 无标志 | 步骤 2；`fs_param_deprecated` 等（`include/linux/fs_parser.h:45-47`） |
| 去向 | 存到哪里，或编号交给谁 | 是 | 不可缺 | 步骤 5；`.data/.maxlen`、`opt` 编号 |
| 权限与可见性 | 谁能读写，对当前对象是否可见 | 否 | 按引擎默认 | 步骤 2；`.mode`、`attribute_group.is_visible`（`include/linux/sysfs.h:105-111`）、`module_param` 的 `perm` |
| 自定义校验回调 | 类型表达不了的校验 | 否 | 无 | 步骤 3 末尾；`NLA_POLICY_VALIDATE_FN`（`include/net/netlink.h:468`）。只有宏表达不了时才用 |
| 默认值 | 缺省时取什么 | 否 | 缺字段即缺 | 表级：`regmap_config.reg_defaults`（`include/linux/regmap.h:359`） |

### 设计旋钮
1. **行里有哪些列**：`ctl_table` 只有名字、数据指针、长度、模式、处理器、两个哨兵（`include/linux/sysctl.h:167-176`）；`fs_parameter_spec` 只有名字、类型、编号、标志、附加数据；netlink 的 `nla_policy` 是类型、校验类型、长度、联合体。列越少越容易审查，业务版建议必留：键、类型、必填、范围、去向、弃用标志、起始版本。
2. **未知键是拒绝还是忽略**：挂载参数一律拒绝并点名（`fs/fs_context.c:144`，`invalf`）；设备树 schema 用 `additionalProperties: false` 禁止未声明属性（`Documentation/devicetree/bindings/example-schema.yaml:181-184`，注释写的是「多数情况下应用 false」，并非处处强制）；`module!` 拒绝并列出合法键（`rust/macros/module.rs:264`，`EXPECTED_KEYS`）；netlink 按编号分界：分界以下宽松，以上严格（`include/net/netlink.h:352-372`，`strict_start_type`，旋钮 2 同时是版本演进的落点）。
3. **校验放在哪一层**：全部在引擎（fs、netlink、DRM `drm_property_change_valid_get`，`drivers/gpu/drm/drm_property.c:944`），或者部分在编译期（`FIELD_PREP` 的 `__BF_FIELD_CHECK_MASK`，`include/linux/bitfield.h:65-76`；`module!` 在宏展开期报错）。
4. **同一张表是否也用于导出**：netlink、sysfs、KVM 统计都导出，设备树 schema 由外部校验工具消费；`fs_parameter_spec` 和 `ctl_table` 本身不导出。
5. **可见性或权限是否按行声明**：sysfs、sysctl、模块参数、hwmon 按行声明，hwmon 还要求「可读则必须有读回调」，不一致在注册期失败（`drivers/hwmon/hwmon.c:530-534`，`ERR_PTR(-EINVAL)`）。
6. **默认值放哪**：regmap 放表里（`reg_defaults`）；挂载参数的默认值在处理函数初始化里（无统一位置）。业务版统一放行里。

## 3. 唯一写法规则
| 编号 | 规则 | 内核证据 | 内核里谁来检查 |
|---|---|---|---|
| S28-R1 | 一个字段一行，键唯一 | 挂载参数表重名检查 `fs/fs_parser.c:387-405`，登记时 `register_filesystem` 调用 `fs_validate_description`，`fs/filesystems.c:77-79`；devlink 参数重名 `net/devlink/param.c:714` | 启动期：`register_filesystem` 拒绝重名表，但检查体由 `CONFIG_VALIDATE_FS_PARSER` 开关（`fs/fs_parser.c:381,407`），未开则无检查；devlink 用 `WARN_ON` |
| S28-R2 | 类型和范围写在行里，不写在处理函数里 | netlink `NLA_POLICY_MIN/MASK`（`net/core/netdev-genl-gen.c:83-87`，`netdev_qstats_get_nl_policy`）；sysctl `.extra1/.extra2`（`fs/dcache.c:202-211`，`fs_dcache_sysctls` 的 `dentry-negative` 行） | netlink 由 `validate_nla` 统一执行（`lib/nlattr.c:393`）；sysctl 的 `extra` 与 `proc_dointvec_minmax` 的配对无编译检查（`extra1` 是 `void *`，`include/linux/sysctl.h:174`），仅约定 |
| S28-R3 | 未知字段拒绝，并在错误里点名 | 挂载：`"%s: Unknown parameter '%s'"`（`fs/fs_context.c:144`）；`module!` 列出合法键（`rust/macros/module.rs:264`，`unknown key` 报错、`EXPECTED_KEYS`）；设备树 `additionalProperties: false`（`Documentation/devicetree/bindings/example-schema.yaml:184`） | 挂载和 `module!` 由引擎强制；设备树只在外部工具 `make dt_binding_check` 里校验，且 schema 注释只说「多数情况下应写 false」（`Documentation/devicetree/bindings/example-schema.yaml:181-184`，`additionalProperties`），属约定加外部检查。违例：netlink 老宽松解析 `nla_parse_deprecated` 系仍在约 50 个 .c 里用（实测，口径见第 8 节），严格化只对分界以上的新属性生效（`include/net/netlink.h:352-372`，`strict_start_type`） |
| S28-R4 | 键和编号稳定，只追加；新增字段时上移严格分界 | `strict_start_type` 注释要求老 family 新增属性时置为新增的那个值（`include/net/netlink.h:366-370`，`strict_start_type`） | 仅约定（注释）。YNL 生成的 policy 由规格给出，7.0 里 netlink 的趋势是生成（z04 04.9） |
| S28-R5 | 处理函数里不手工解析字符串 | 7.0 的 `struct file_system_type` 已没有 `.mount` 成员，只剩 `init_fs_context` 和 `parameters`（`include/linux/fs.h:2271-2290`）；`fs/` 下 `.mount =` 赋值为 0 处 | 结构体上没有扩展点，旧写法编译不过 |
| S28-R6 | 表是 const | `static const struct ctl_table fs_dcache_sysctls[]`（`fs/dcache.c:202`）；`static const struct fs_parameter_spec`（`fs/fuse/inode.c:789`） | 仅约定。树里 sysctl 表命名数组 183 个文件，const 140、非 const 43；违例位置如 `net/ipv6/icmp.c:1385`（`ipv6_icmp_table_template`，每个网络命名空间要 `kmemdup` 后改 `.data`，`:1445-1452`），所以「全部 const」是不对的，模板表是例外 |
| S28-R7 | 报错要带上答案 | `module!`：列出合法键、给出应有顺序（`rust/macros/module.rs:264` 的 `EXPECTED_KEYS`，`rust/macros/module.rs:289` 的 `ordered_keys`）；netlink：`extack` 带出错属性和 policy（`NL_SET_ERR_MSG_ATTR_POL` 写入 `bad_attr` 与 `policy`，`include/linux/netlink.h:152-163`；校验失败的兜底调用 `NL_SET_ERR_MSG_ATTR_POL` 在 `lib/nlattr.c:599-600`），用户态可据此经 `netlink_policy_dump_add_policy` 导出的 policy 查范围（`net/netlink/policy.c:126`） | 各引擎自己实现。违例：DRM 的 `drm_property_change_valid_get` 只返回 `bool`（`drivers/gpu/drm/drm_property.c:944`），调用方统一 `-EINVAL`（`drivers/gpu/drm/drm_atomic_uapi.c:1181-1182`，`drm_property_change_valid_get`），没有字段名和原因。netlink 的位置（`bad_attr`）在 `lib/nlattr.c` 里经 `NL_SET_ERR_MSG_ATTR_POL` 的各分支写入（如 `lib/nlattr.c:217,230,233,317` 等）；文字则因分支而异：兜底是笼统的「Attribute failed policy validation」（`lib/nlattr.c:600`），多数分支有具体文字，如「invalid attribute length」（`lib/nlattr.c:218`）、「integer out of range」（`lib/nlattr.c:234` 的 `NL_SET_ERR_MSG_ATTR_POL`、`lib/nlattr.c:318`），但期望的范围本身要另查 policy |
| S28-R8 | 校验先于业务，处理函数只接触已校验的值 | `drm_atomic_set_property`（`drivers/gpu/drm/drm_atomic_uapi.c:1170`）第一步就校验（`:1181`，`drm_property_change_valid_get`）；uverbs 先查必选属性位图（`drivers/infiniband/core/uverbs_ioctl.c:458-462`，`attr_mandatory`） | 引擎控制流强制 |
| S28-R9 | 表自身的一致性在注册期检查 | hwmon 可读无读回调则注册失败（`drivers/hwmon/hwmon.c:530-534`，`ERR_PTR(-EINVAL)`）；devlink 仅 DRIVERINIT 的参数不得有 get/set（`net/devlink/param.c:716-719`，`WARN_ON`） | 注册期返回错误或 `WARN_ON`（后者只告警） |
| S28-R10 | 能用同一张表生成导出就不另写 | `netlink_policy_dump_add_policy`（`net/netlink/policy.c:126`）；KVM 统计描述表（`include/linux/kvm_host.h:1947-1955` 的 `STATS_DESC_COMMON` 含 `BUILD_BUG_ON_ZERO`；偏移由 `offsetof` 生成，`:1959`，字段改名则编译失败） | 编译期（`BUILD_BUG_ON_ZERO`、`offsetof`）加 API 设计 |
| S28-R11 | 默认值写在行里（迁移新增） | 内核仅有表级默认：`regmap_config.reg_defaults`（`include/linux/regmap.h:359`）；挂载参数的默认值散在处理函数里 | 迁移新增 |
| S28-R12 | 数据字典每一行恰好对应表里一行，行数相等（迁移新增） | 无直接对应；设备树 CI 对应校验见 `make dt_binding_check`（z15 15.9，未回源） | 迁移新增，build() 时检查 |

## 4. 内核实例
<!-- example:begin -->
源码走读（框架的固定流程、一个实现者写了什么、写错了谁来拦；代码逐字摘录并经脚本核对）：[examples/S28-declarative-field-table.md](examples/S28-declarative-field-table.md)
<!-- example:end -->

| 子系统 | 引擎在哪 | 扩展点是什么 | 规模 | 证据 |
|---|---|---|---|---|
| netlink | `lib/nlattr.c` 的 `validate_nla`（`:393`）、`__nla_validate_parse`（`:604`） | `nla_policy[]` 加 `NLA_POLICY_*` 宏 | 291 个 .c 含 policy 表（已复核）；`NLA_POLICY_` 123 个 .c | `include/net/netlink.h:346,431-483`（`nla_policy`、`NLA_POLICY_RANGE` 至 `NLA_POLICY_MAX_LEN`） |
| VFS 挂载 | `fs/fs_parser.c:104` `__fs_parse`、`fs/fs_context.c:118-145`（`vfs_parse_fs_param`） | `fs_parameter_spec[]` 加 `fsparam_*` | 含 `fsparam_`/`fs_parameter_spec` 的文件 .c 66、全树 79（笔记写 86，未对上） | `fs/fuse/inode.c:789` |
| sysctl | `fs/proc/proc_sysctl.c`（未读实现） | `ctl_table[]` | 命名数组 183 个文件，const 140、非 const 43 | `fs/dcache.c:202`、`include/linux/sysctl.h:167` |
| 模块参数 | `kernel/params.c`（未读实现） | `module_param(name, type, perm)` | `module_param(` 4145 处（已复核） | `include/linux/moduleparam.h:139-164`；`perm` 经 `VERIFY_OCTAL_PERMISSIONS`（`:306`） |
| DRM 属性 | `drivers/gpu/drm/drm_property.c:944`（`drm_property_change_valid_get`） | `drm_property_create_{range,enum,bitmask,...}` | 笔记计数 147 处，未复核 | `drivers/gpu/drm/drm_atomic_uapi.c:1170-1182`（`drm_atomic_set_property`） |
| hwmon / iio | `drivers/hwmon/hwmon.c:526-534`（`hwmon_is_visible`、`ERR_PTR(-EINVAL)`） | 通道宏加读、写、可见性三回调 | 笔记计数 `HWMON_CHANNEL_INFO` 416 处，未复核 | `drivers/hwmon/lm75.c:553-555` |
| cgroup | 通用文件创建逻辑（未读） | `cftype[]`，`name` 为空结尾 | 命名 `struct cftype x[]` 数组 24 个 .c | `kernel/cgroup/pids.c:390`，`include/linux/cgroup-defs.h:686-689` |
| RDMA uverbs | `drivers/infiniband/core/uverbs_ioctl.c:428-507`（`ib_uverbs_run_method`） | `DECLARE_UVERBS_NAMED_METHOD` 加属性宏 | 未复核 | `drivers/infiniband/core/uverbs_std_types_cq.c:220` |
| 设备树 | `make dt_binding_check` | YAML schema | yaml 5415 个（已复核） | `Documentation/devicetree/bindings/example-schema.yaml:181-184` 的 `additionalProperties` |
| Rust `module!` | `rust/macros/module.rs:204-292`（`parse_ordered_fields` 一类的有序字段解析，`EXPECTED_KEYS`） | `key: value` 声明块 | 样本级使用（z17 17.14） | `rust/macros/module.rs:251`（`duplicated key`）、`rust/macros/module.rs:264`（`EXPECTED_KEYS`）、`rust/macros/module.rs:275`（`missing required key`）、`rust/macros/module.rs:289`（`ordered_keys`） |

### 最小真实示例
挂载参数表（`fs/fuse/inode.c:775-796`，节选，`fuse_fs_parameters`）。表由构形决定：每行一个参数，类型由宏决定，`OPT_*` 是行的编号；处理函数只对返回的编号做 `switch`。
```c
enum { OPT_SOURCE, OPT_SUBTYPE, OPT_FD, OPT_ROOTMODE, /* ... */ OPT_ERR };   /* 775-787，原文每项一行 */
static const struct fs_parameter_spec fuse_fs_parameters[] = {               /* 789 */
	fsparam_string	("source",		OPT_SOURCE),
	fsparam_u32	("fd",			OPT_FD),
	fsparam_u32oct	("rootmode",		OPT_ROOTMODE),
	fsparam_flag	("default_permissions",	OPT_DEFAULT_PERMISSIONS),
	/* ... */
};
	opt = fs_parse(fsc, fuse_fs_parameters, param, &result);                 /* 822 */
	if (opt < 0) return opt;           /* 未知键、类型不符在这里被引擎拒绝 */
```
同一构形的 sysctl 一行（`fs/dcache.c:202-211`，节选）：`.procname = "dentry-negative"`、`.data = &dentry_negative_policy`、`.mode = 0644`、`.proc_handler = proc_dointvec_minmax`、`.extra1 = SYSCTL_ZERO`、`.extra2 = SYSCTL_ONE`。范围由 `extra1/extra2` 给出，处理函数里没有 `if`。注意 fuse 的 `OPT_*` 枚举和表分两处手写，没有覆盖检查，这正是 S30 要解决的问题。

## 5. 迁移到业务系统
### 业务元素到代码元素
| 业务文档里的元素 | 代码元素 |
|---|---|
| 数据字典的一行（字段名、类型、长度、必填、取值范围） | 表里的一行 `field(...)`，一行对应一个字段 |
| 字段枚举值表（状态、渠道） | 行的类型是一个业务枚举，枚举成员即合法值 |
| 字段名（对外契约） | 一个枚举常量作为键，业务名只在这里出现一次 |
| 「新版本新增字段」「已废弃字段」 | 行上的起始版本和弃用标志 |
| 「谁能改」「是否可见」 | 行上的权限与可见性 |
| 「错误提示」 | 引擎生成的字段级错误：字段、原因、期望，不手写 |

### 落地草图
示意，不是定稿 API。
```java
enum OrderKey implements FieldKey { ORDER_NO, AMOUNT, CHANNEL, COUPON }

static final FieldTable<OrderReq> CREATE = FieldTable.<OrderReq>builder("order.create")
    .unknownKeys(Unknown.REJECT)                    // 表级：未知键拒绝并点名
    .strictFromVersion(2)                           // 版本 2 起新增的字段严格，老字段宽松
    .field(OrderKey.ORDER_NO, Type.string(1, 32)).required().into(OrderReq::setOrderNo)
    .field(OrderKey.AMOUNT, Type.decimal("0.01", "1000000", 2)).required().into(OrderReq::setAmount)
    .field(OrderKey.CHANNEL, Type.enumOf(Channel.class)).defaultValue(Channel.WEB).into(OrderReq::setChannel)
    .field(OrderKey.COUPON, Type.string(0, 16)).since(2).deprecated(false).into(OrderReq::setCoupon)
    .build();                                       // 定义有错在这里抛出

// 引擎：查行、转换、校验、结构化报错；处理函数只拿到已校验的 OrderReq
ParseResult<OrderReq> r = CREATE.parse(rawMap, ctx);
if (!r.ok()) return Response.badRequest(r.errors());   // 每条：键、原因、期望的类型或范围
```
### 定义构建期应检查的规则
- 键唯一，且键枚举的每个成员恰好有一行（对应 S28-R1、R12）。
- 每行必须有类型和去向；范围上下界不倒置；枚举类型非空（R2）。
- `required` 与 `defaultValue` 不能同时出现；弃用字段必须写明替代字段或下线版本（R4）。
- `since` 不得大于当前版本；严格分界之后新增的字段不得使用宽松模式（R4）。
- 表构造后不可变；运行期不允许往表里加行（R6）。
- 错误信息的模板必须含键名和原因（R7）。

### 典型场景
- 开放接口的请求参数：BA 的数据字典直接落成请求参数表，一行一个字段，调用方传错时拿到「哪个字段、期望什么」。
- 租户配置中心：每个配置项一行，带类型、范围、是否允许热更新、谁能改，管理页面和校验用同一张表。
- 动态表单：表单字段表同时驱动前端渲染（导出）和后端校验，避免两边各写一套。

## 6. 与其它构形的关系
- **与 MyLuncher、statemachine、pipeliner**：三个仓库都是「声明、校验、不可变对象、引擎驱动」，S28 是同一套路用在接口字段上；`build()` 期报错和「一个业务元素一行声明」与作者风格一致。pipeliner 里 pipeline id、port、dataset 名字符串是散落的字符串，可改用 S28 的键枚举。
- **与 S30 的区别（重复一次，便于核对）**：S28 回答「一个接口的字段怎样声明和校验」；S30 回答「一份清单怎样只写一次、其余全部展开」。字段表本身常是 S30 的事实源：键枚举、对外文档、前端表单、示例报文都应由这张表展开，不再各写一遍。内核里的反例就在 S28 的实例里：`fs/fuse/inode.c:775-796` 的 `OPT_SOURCE` 等枚举和 `fuse_fs_parameters` 参数表分两处手写。反过来，YNL 由规格生成 `nla_policy`，是 S30 的展开点生成 S28 的表。判别：问「这张表的每一行有没有被引擎逐字段校验」，有是 S28；问「这份清单有没有在别处重复一遍」，有是 S30。
- **常一起用**：S24（操作表的参数规格列就是一张 S28 的表）；S29（字段怎样演进）；S11（先校验、后提交）。
- **容易混淆**：S23 规则表（跨字段条件）、S01 接口表（行是引擎规定的回调，不是字段）。

## 7. 给 coding agent 的约束
- **选型判据**：业务文档给出字段清单加类型和范围，并要求统一校验和错误提示，选 S28。需要跨字段条件，另加 S23。清单要在多处保持一致，叠加 S30。
- **硬规则**（每条可写成检查）：
  1. 处理函数里不出现对输入字符串的 `split/parseInt/Integer.valueOf` 和范围 `if`；检查：在处理函数包内 grep 这些调用。
  2. 每个字段在表里且仅在表里声明类型和范围；检查：构建期测试遍历表，字段枚举成员数等于行数。
  3. 表不可变，运行期没有 `addField`；检查：定义类无公开的修改方法。
  4. 未知键策略写在表级且必须显式声明，不得缺省；检查：`build()` 在未声明时抛出。
  5. 新增字段只能在表尾追加并写起始版本；检查：与上一版本的键清单做差集，只允许新增。
  6. 错误对象必须含键、原因、期望三项；检查：错误类的构造函数参数。
- **验收办法**：对每一行各写一个「合法、越界、类型不符、缺失」的用例，断言错误里带键名；传一个表里没有的键，断言被拒绝并点名；用旧版本的报文测试，断言旧字段仍被接受。

**通用规矩**：除了上面的硬规则，还要守每张卡都适用的两条，见 [通用规矩](common-rules.md)：G1 缺省从严，放宽要显式写；G2 撞名、缺项、写了不生效，都当场报错。本卡已有对应规则的以本卡为准。

## 8. 遗留问题
- `kernel/params.c`、`fs/proc/proc_sysctl.c`、cgroup 文件创建逻辑本次没有读实现，只读了头文件和表项，这三行的「引擎」栏证据偏弱。
- configfs（z13 13.8）本次未使用，没有核实。
- 笔记里「声明式挂载参数 86 个文件」与回源不符：重跑后含 `fsparam_` 或 `fs_parameter_spec` 的 .c 文件为 66 个，全树 79 个。
- 笔记里「sysctl 表已 const 化」不完整：命名数组 183 个文件中仍有 43 个非 const，多为每个网络命名空间要复制的模板表（`net/ipv6/icmp.c:1385`，`ipv6_icmp_table_template`），`cftype pids_files` 也是非 const（`kernel/cgroup/pids.c:390`）。
- 笔记里「报错带出属性位置和文字说明」：位置确有（`bad_attr`、`policy`，宏在 `include/linux/netlink.h:152-163`）；文字因分支而异，兜底分支是笼统的「Attribute failed policy validation」（`lib/nlattr.c:599-600`），其余分支有具体短语（如 `lib/nlattr.c:218` 的 `NL_SET_ERR_MSG_ATTR_POL` 文字、`lib/nlattr.c:234`），初稿说「多是笼统」不准确。真正逐项列出合法键的是 Rust `module!`。DRM 属性校验更弱，只有 `bool` 和 `-EINVAL`。
- `FIELD_GET/FIELD_PREP` 归一化增长 3.7 倍未核实（没有历史版本可比）；7.0 当前计数全树 `FIELD_PREP(` 17173、`FIELD_GET(` 10091 处，与笔记（只含 .c）不同口径。
- 业务侧「版本演进」一列依据 `strict_start_type` 和 `fs_param_deprecated` 推演，内核里没有现成的「起始版本」列，是迁移新增。
- DRM 147、hwmon 416、uverbs 等计数为笔记计数，未复核。
- 计数口径更正：「`nla_parse_deprecated` 系仍在 130 个 .c 里用」实测为 50 个 .c（在内核源码根下 `grep -rlE "(nla|nlmsg|genlmsg)_(parse|validate)_deprecated|nla_parse_deprecated" --include=*.c .`；只匹配 `_parse_deprecated` 为 49），已改正；130 的来源未能复现。

**独立核对（2026-12-14）**：引用共 107 条；改写为完整路径 A 条（约 20）；行号修正 B 条（2，`netlink.h` 366-369 改 366-370；KVM 补 `offsetof` 所在的 :1959）；说法按源码改写 C 条（4：netlink 报错文字并非「多是笼统」；设备树 `additionalProperties` 并非引擎强制；KVM 描述表「生成自描述二进制」改为指向 `STATS_DESC_COMMON` 与 `KVM_GET_STATS_FD`；130 改 50）；删除证据 D 条（1，cgroup-defs.h 第 735 行是「optional ops」注释，不支持「name 为空结尾」，已从证据里去掉）；补标识符 E 条（约 35）；计数抽查 F 个（6：.mount 赋值 0、NLA_POLICY_ 文件 123、module_param( 4207 对 4145、yaml 5415、sysctl 183/140/43、130 项），修正 G 个（1）。未能核实：`kernel/params.c`、`fs/proc/proc_sysctl.c`、cgroup 文件创建逻辑的实现；DRM 147、hwmon 416 的计数；z15 15.9。
