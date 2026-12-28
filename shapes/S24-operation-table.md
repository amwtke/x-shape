# S24 操作定义表（Operation Definition Table）

> **一句话**：对外接口是全系统唯一的一张表，每个操作一行：处理函数加声明式属性；唯一的分发器按行完成查表、权限、前置、校验、调用、收尾、应答，处理函数里只有业务。
> **属于**：[X03 表驱动](X03-table-driven.md)｜**填补的空白**：按 key 选实现、权限钩子｜**证据**：6 个以上独立子系统（NFS 服务端、io_uring、DRM、V4L2、netlink 家族、iommufd、RDMA uverbs、系统调用），置信度 高（但没有任何一张内核表具备全部列，完整行是并集，见第 2 节）
> **来源笔记**：z21 21.1、21.5、21.6、21.9、z21 特别问题 2；z18 18.8、18.11；z11 11.7；z03 03.10；z04 04.10、04.11；z13 13.9

<!-- figure:begin -->
<img src="figures/S24-operation-table.svg" alt="S24 操作定义表" width="440">

**读图**：一行定义一个操作：前面两个小环是它声明的属性，后面的点是处理函数。请求从左边进来，先过一道所有操作共用的检查（竖线），核心按行里的声明统一把关，再跳到被点名的那一行（橙色）。加一个操作就是加一行。
<!-- figure:end -->

## 1. 什么时候用
- 业务文档给出「开放接口清单」，每个接口列着权限要求、是否幂等、是否要审计、限流等级、入参出参大小限制。
- 业务文档说「所有接口统一鉴权、统一审计、统一限流」，并且不希望每个接口的处理代码里重复写这些。
- 业务文档说「某些接口要先加载好订单或租户并校验状态，才允许执行」，前置条件是接口的属性。
- 业务文档说「会改数据的接口要能重放去重」「只读接口可缓存」，需要在清单里一眼看出哪些属于哪类。
- 业务文档说「未开放的接口统一返回同一个错误」「旧接口保留字段必须为零」。
- 不适用：清单里每一行不是对外接口，而是「同一组操作在不同渠道的不同做法」，用 S01；要按条件挑第一个能处理的实现，用 S04；字段的解析与校验本身是主角，用 S28。
- **与 S01 的区别（最易混淆）**：S24 的一张表属于「整个系统」，全系统只有一张，行是对外的操作，每行带声明式属性（权限、前置、幂等、大小上限等），由唯一的分发器按行执行，处理函数不做行里已声明的事。S01 的一张表属于「一个实现者」，行是引擎规定的扩展点，每个实现者各填一张，表内没有声明式属性。判别问题：「这张表有几张？」一张、行是业务清单里的操作，是 S24；每个实现者一张、行是引擎规定的位置，是 S01。

## 2. 构形
### 框架这边：固定的流程（业务代码不能改）
分发器的固定步骤（综合 `fs/nfsd/nfs4proc.c:3087-3146`（循环里调 `op_func`）、`drivers/gpu/drm/drm_ioctl.c:797-804`（`drm_ioctl_permit` 后调 `func`）、`net/wireless/nl80211.c:18046-18146`（`nl80211_pre_doit`）、`drivers/iommu/iommufd/main.c:515-539`（`iommufd_object_finalize` 收尾）；其中 DRM、nl80211、iommufd 引的是一段函数体，步骤 1–9 是四处的并集，没有哪一处单独具备全部步骤）：
1. 按操作码取行。操作码越界或行为空，统一走「未知操作」错误，不进入处理函数。
2. 检查「当前系统状态允许吗」（设备已拔出、功能未开启、占位行）。
3. 检查行里声明的权限；不满足即拒绝，处理函数不会被调用。
4. 满足行里声明的前置条件：取对象、加锁、检查对象状态，结果放进上下文对象。会改数据、声明了幂等的行，因对象状态不对要拒绝之前，先看这个键有没有记录：已完成、在办、结局不明的照 S54 回话（迁移新增）。第一次办成以后对象状态往往已经变了（订单已取消），重发不能在这里被挡成「状态不对」。
5. 校验参数：按行里的参数规格检查大小下界、必填、保留字段为零；缺省字节补零。
6. 修改状态类的操作先估算应答大小，放不下则拒绝执行（先于调用处理函数，避免「做了却回不出结果」）。
7. 唯一一次调用处理函数。会改数据、声明了幂等的行，调之前先按 [S54 幂等受理](S54-idempotent-receipt.md) 占记录（迁移新增）；没占到的照 S54 回话，不调处理函数（处置表里声明重做、续做的，先把记录改回「在办」再调）。
8. 收尾：统一释放前置阶段取到的对象与锁，第 7 步占到记录的照 S54 写结论（处理函数抛错也要按它归类写；能同事务的和业务改动一起提交），只读行按声明决定是否写缓存，按行声明决定是否清理会话状态、是否审计。
9. 统一应答与统计（行里的名字用于日志和统计）。

### 业务这边：要填的扩展点
内核里没有任何一张表带全部列（z21 特别问题 2 对比了 7 类表）。下表是并集，也就是业务版「一行」应有的内容；最后一栏写内核里哪些表真有这一列。
| 扩展点（列） | 含义 | 必填 | 缺省时引擎怎么做 | 调用时机与上下文；内核里谁有这一列 |
|---|---|---|---|---|
| 操作码 / 名字 | 行的下标与日志名 | 是 | 不可缺 | 查表时用；nfsd `op_name`、DRM `.name`、io_uring `io_cold_def.name`（`io_uring/opdef.h`） |
| 处理函数 | 只含业务 | 是（占位行除外） | 占位行统一返回「不支持」 | 步骤 7；io_uring 占位用 `io_eopnotsupp_prep`（`io_uring/opdef.c:48,152`），nfs 用 `STUB`（`fs/nfs/nfs4xdr.c:7682`） |
| 所需权限 | 谁能调用 | 是（可显式写「无」） | 内核各表不同；DRM 缺省拒绝渲染节点客户端（`drivers/gpu/drm/drm_ioctl.c:616-618` 的 `DRM_RENDER_ALLOW`、`drm_is_render_client`） | 步骤 3；DRM `drm_ioctl_flags`、genl `GENL_UNS_ADMIN_PERM`（`net/netlink/genetlink.c:1182-1189`）；nfsd、iommufd、io_uring 表里无此列 |
| 前置条件 | 需要先加载什么对象、什么状态 | 否 | 无前置 | 步骤 4；nl80211 `internal_flags`、nfsd `ALLOWED_WITHOUT_FH` 等、uverbs 的 `UVERBS_ACCESS_*`、io_uring `needs_file` |
| 参数规格 | 入参类型、大小下界、必填项、可选项 | 是 | 无参数 | 步骤 5；iommufd `size/min_size`、uverbs 属性表、genl `policy`、sunrpc `pc_argsize` |
| 出参大小估算 | 应答最大多大 | 修改状态类必填 | 固定大小 | 步骤 6；nfsd `op_rsize_bop`、sunrpc `pc_ressize` |
| 是否修改状态 | 区分读写 | 是 | 不可缺 | 步骤 6、8；nfsd `OP_MODIFIES_SOMETHING`；其它表隐含在权限或对象访问模式里 |
| 是否可缓存 / 幂等 | 重放时怎么回话 | 修改状态类必填 | 不缓存 | 会改数据且声明了幂等的行：步骤 7 调处理函数前按 S54 占记录，步骤 8 写结论，不许只在办完后写缓存（两个并发请求会各办一次）。只读行：步骤 8 写缓存。内核里有这一列的：nfsd `OP_CACHEME`、sunrpc `pc_cachetype` |
| 审计与统计开关 | 是否审计、统计到哪一项 | 否 | 审计 | 步骤 9；io_uring `audit_skip`（`io_uring/io_uring.c:1381-1386`）、sunrpc `p_statidx` |
| 收尾钩子 | 业务自己的资源释放 | 否 | 无 | 步骤 8；nfsd `op_release`、sunrpc `pc_release` |
| 异步所需私有区大小 | 每次调用附带的私有数据大小 | 否 | 0 | io_uring `async_size`（`io_uring/opdef.h`） |

### 设计旋钮
1. **行里有哪些列**：见上表。内核里每张表只取并集的一部分，只有协议层（nfsd）和命令层（nl80211）把「是否修改状态」「权限」放进列里（z21 特别问题 2）。业务版要决定留哪些列，建议权限、幂等、大小上限、审计四列必留。
2. **按操作码下标还是线性查找**：内核的主流是指定下标初始化的常量数组（`[OP_X] = {...}`），查表是一次数组取值，操作码即下标：DRM `[DRM_IOCTL_NR(ioctl)]`（`drivers/gpu/drm/drm_ioctl.c:623-629`）、io_uring、nfsd、iommufd。线性查找只在表很小或按多个键匹配时出现（z21 种子 25 的日志恢复表，不属本构形）。业务版用枚举作下标，枚举成员即操作名。
3. **属性用标志位还是回调**：静态可知的用标志位（`NL80211_FLAG_*`、`DRM_AUTH`、`OP_CACHEME`、io_uring 位域）；依赖入参才能算的用回调（nfsd `op_rsize_bop`）。标志位的合法组合可以收敛成有限个选择子再按下标取（nl80211 的 `IFLAGS`，`net/wireless/nl80211.c:18295`），拼出表外的组合在登记期失败。
4. **前置条件由谁满足**：由分发器在入口统一满足（nl80211 `pre_doit` / `post_doit`，z21 21.6；nfsd 的复合循环），还是每个包装自己断言（mac80211 的 `drv_*`，见 S01）。本构形取前者：处理函数只能假定声明过的前置已满足。
5. **一行一张表还是多张并行表**：nfsd 的行为、解码、编码三张表用同一操作码对齐（`fs/nfsd/nfs4proc.c:3582` 的 `nfsd4_ops`、`fs/nfsd/nfs4xdr.c:6088` 的 `nfsd4_enc_ops`）；io_uring 把热数据与冷数据分两张表（`io_uring/opdef.c:54` 的 `io_issue_defs`、`:604` 的 `io_cold_defs`）。业务版优先一张表，除非热路径与冷路径确有分离的必要。

## 3. 唯一写法规则
| 编号 | 规则 | 内核证据 | 内核里谁来检查 |
|---|---|---|---|
| D1 | 处理函数不得自己做行里已声明的权限检查与加锁，也不得自己取前置对象 | DRM 的权限只在 `drm_ioctl_permit`（`drivers/gpu/drm/drm_ioctl.c:599-620`）；genl 的管理员权限在 core（`net/netlink/genetlink.c:1182-1189` 的 `GENL_ADMIN_PERM`、`netlink_capable`）；nl80211 的取对象与加锁在 `nl80211_pre_doit`（`net/wireless/nl80211.c:18046-18146`） | 结构上强制：处理函数拿不到未满足前置的上下文；「处理函数里不许再检查」仅约定。例外要显式声明：`NL80211_FLAG_NO_WIPHY_MTX` 表示命令自己取锁（`net/wireless/nl80211.c:17958-17971` 的 `NL80211_FLAG_NO_WIPHY_MTX`，定义在 `:17969`） |
| D2 | 表用指定下标初始化，表长有编译期断言，漏填或多填在编译或启动时暴露 | io_uring 两张表 `BUILD_BUG_ON(ARRAY_SIZE(...) != IORING_OP_LAST)`（`io_uring/opdef.c:881-882`），并在启动遍历 `BUG_ON(!io_issue_defs[i].prep)`、`WARN_ON_ONCE(!io_cold_defs[i].name)`（`:884-890`）；iommufd 的 `IOCTL_OP` 用 `BUILD_BUG_ON_ZERO` 保证缓冲区放得下（`drivers/iommu/iommufd/main.c:447-455`）；系统调用表的排序与重复由脚本检查（`scripts/syscalltbl.sh:59-62`） | 上列各处。DRM 只有指定下标，表长取 `ARRAY_SIZE`（`drivers/gpu/drm/drm_ioctl.c:737`），没有完整性断言，仅约定。nfsd 无启动期遍历，用到才 `BUG_ON`（`fs/nfsd/nfs4proc.c:4048`） |
| D3 | 未知操作码走统一错误，不进入任何处理函数 | io_uring `opcode >= IORING_OP_LAST` 得 `-EINVAL`（`io_uring/io_uring.c:1735-1738`）并用 `array_index_nospec`；nfsd 越界操作码改成 `OP_ILLEGAL` 并置 `nfserr_op_illegal`（`fs/nfsd/nfs4xdr.c:2660-2661`）；genl 取不到命令得 `-EOPNOTSUPP`（`net/netlink/genetlink.c:1178-1180`）；DRM 越界走 `goto err_i1`、空函数 `retcode = -EINVAL`（`drivers/gpu/drm/drm_ioctl.c:855-856`、`:877-880`，`retcode` 初值也是 `-EINVAL`，`:829`） | 各表的错误码不统一（`-EINVAL`、`-EOPNOTSUPP`、`-ENOIOCTLCMD`），属各自约定。**迁移新增**：业务版一个枚举错误码，全表统一 |
| D4 | 分发器是处理函数的唯一调用者，函数指针取自内核的表而非调用者传入 | nfsd 的 `op_func` 全树只有一处调用（`fs/nfsd/nfs4proc.c:3146`）；DRM 注释 "Do not trust userspace, use our own definition"（`drivers/gpu/drm/drm_ioctl.c:874-875`） | 仅约定。DRM 的 `drm_ioctl_kernel` 是导出函数，还有其它调用者（`rg 'drm_ioctl_kernel\(' drivers --glob '*.c'` 共 8 行，含定义和 `drm_ioctl` 内一处，其余调用者未逐个核对）；函数体内权限检查在 `func` 之前，所以绕开 `drm_ioctl` 的调用者也会过权限 |
| D5 | 保留字段与未知的尾部字节必须为零；缺省字节由分发器补零，不由处理函数补 | iommufd `copy_struct_from_user` 对超出已知结构的非零字节拒绝（`drivers/iommu/iommufd/main.c:529`），`min_size` 之下拒绝（`:525`）；genl 对新命令检查 `genlmsghdr.reserved == 0`（`net/netlink/genetlink.c:1132-1137`）；DRM 在内核缓冲里把未传入部分 `memset` 清零（`drivers/gpu/drm/drm_ioctl.c:898-899`）。与 S29 衔接 | 运行期由分发器执行；表里不声明零值要求，是各表的共同做法，仅约定 |
| D6 | 修改状态的操作必须声明应答大小估算，分发器在调用前检查放得下 | nfsd `OP_MODIFIES_SOMETHING` 必带 `op_rsize_bop`（`fs/nfsd/xdr4.h:1020-1030`、`fs/nfsd/nfs4proc.c:3126-3138`） | 用到才崩：`BUG_ON(OPDESC(op)->op_rsize_bop == NULL)`（`fs/nfsd/nfs4proc.c:4048`），没有登记期检查。**迁移新增**：业务版在 `build()` 时检查「修改状态 ⇒ 声明了幂等策略与大小上限」 |
| D7 | 不可用的操作保留占位行，保持下标连续，统一返回「不支持」 | io_uring `io_eopnotsupp_prep`（`io_uring/opdef.c:48,152,166`）与 `io_uring_op_supported`（`:869-875`）；nfs `STUB`（`fs/nfs/nfs4xdr.c:7682-7703`）；系统调用的 `COND_SYSCALL`（`kernel/sys_ni.c:39-41`） | 启动期遍历（io_uring）；其余仅约定 |
| D8 | 属性的合法组合只能取预定义集合，表外组合在登记期失败 | nl80211 的 `internal_flags` 只能经 `IFLAGS` 映射到选择子，越界 `WARN` 加 `-EINVAL`（`net/wireless/nl80211.c:18056` 一带、`:18295`） | 编译期（选择子不存在则编译失败）加运行期 WARN |
| D9 | 只读操作不带管理员权限，并在行内写注释说明 | nl80211 `/* can be retrieved by unprivileged users */`（`net/wireless/nl80211.c:18304`、`:18321`、`:18488` 等多处） | 仅约定 |
| D10 | 处理函数签名固定，入参已在内核内存里、已校验 | DRM 为 `(dev, data, file_priv)`（`drivers/gpu/drm/drm_ioctl.c:804`） | 函数指针类型 |

## 4. 内核实例
<!-- example:begin -->
源码走读（框架的固定流程、一个实现者写了什么、写错了谁来拦；代码逐字摘录并经脚本核对）：[examples/S24-operation-table.md](examples/S24-operation-table.md)
<!-- example:end -->

| 子系统 | 引擎在哪 | 扩展点是什么 | 规模 | 证据 |
|---|---|---|---|---|
| NFS 服务端复合请求 | `fs/nfsd/nfs4proc.c:3087-3146` | `struct nfsd4_operation`（`fs/nfsd/xdr4.h:1047-1060`）：函数、释放、标志、名字、应答估算、stateid 钩子；9 个标志位 | 64 行（本卡复跑 `\.op_func`，行范围 3582-4040）；`OP_MODIFIES_SOMETHING` 40 行、`OP_CACHEME` 10 行 | `fs/nfsd/nfs4proc.c:3582` |
| io_uring | `io_uring/io_uring.c:1735-1828` | `io_issue_def`（14 个位域加 `async_size`、`prep`、`issue`）与 `io_cold_def`（名字、清理、失败） | 两张表各与 `IORING_OP_LAST` 等长，编译期断言 | `io_uring/opdef.c:54`、`:604`、`:881-882` |
| DRM | `drivers/gpu/drm/drm_ioctl.c:787-804` 的 `drm_ioctl_kernel`、`:821-904` | `drm_ioctl_desc`：命令、函数、权限位、名字 | 核心表 77 行（本卡复跑 `^\s*DRM_IOCTL_DEF\(`，笔记写 78）；驱动私有表 341 处（笔记计数，未复核） | `drm_ioctl.c:632-` |
| V4L2 | `drivers/media/v4l2-core/v4l2-ioctl.c` | `v4l2_ioctl_info`：命令、标志（优先级、控制、队列等行为位，不是权限位）、名字、函数 | 同构于 DRM，只确认了结构与宏，未核对标志全部语义 | `drivers/media/v4l2-core/v4l2-ioctl.c:2850-2858` |
| 网络 netlink | `net/netlink/genetlink.c:1100-1190`（`info.family`、`info.genlhdr` 的准备在 `:1100-1103`）、`net/wireless/nl80211.c:18046` 的 `nl80211_pre_doit` | `genl_ops` / `genl_small_ops`：命令、函数、权限标志、策略、`internal_flags`；family 级 `pre_doit` / `post_doit` | nl80211 命令表 117 行（本卡复跑 `\.cmd =`，行范围 18309-19160）；ethtool 一命令一行（`net/ethtool/netlink.c:378-423` 的 `ethnl_default_requests`）；rtnetlink 消息表（`net/core/rtnetlink.c:7096-7110` 的 `rtnetlink_rtnl_msg_handlers`，如 `:7098` 带 `RTNL_FLAG_DOIT_PERNET`） | `net/wireless/nl80211.c:18324-18331` 的 `NL80211_CMD_SET_INTERFACE` 行 |
| iommufd | `drivers/iommu/iommufd/main.c:500-545` | `iommufd_ioctl_op`：`size`、`min_size`、`ioctl_num`、`execute` | 22 行（本卡复跑 `IOCTL_OP(`） | `drivers/iommu/iommufd/main.c:440-456` |
| RDMA uverbs | `drivers/infiniband/core/uverbs_ioctl.c:428-507` 的 `ib_uverbs_run_method` | 每个方法的属性规格：类型、大小、必选或可选、对象的访问模式 | 55 个方法声明（笔记计数，未复核）；属性级声明最完整 | `drivers/infiniband/core/uverbs_ioctl.c:400-410`（`UVERBS_ATTR_F_MANDATORY`）、`:458-462`（`attr_mandatory` 位图检查） |
| 系统调用 | `scripts/syscalltbl.sh` 生成 | 一张文本表加未配置时的统一桩 | 笔记计数 `SYSCALL_DEFINE` 790、`COND_SYSCALL` 280，未复核 | `kernel/sys_ni.c:39-41` |

### 最小真实示例
DRM 的分发包装把「设备是否还在、权限是否满足」放在调用处理函数之前，处理函数只写业务（`drivers/gpu/drm/drm_ioctl.c:797-804` 的 `drm_dev_is_unplugged`、`drm_ioctl_permit`）；nl80211 一行同时声明权限与前置（`net/wireless/nl80211.c:18324-18331` 的 `GENL_UNS_ADMIN_PERM`、`internal_flags`）。

```c
if (drm_dev_is_unplugged(dev))
	return -ENODEV;                       /* 步骤 2：系统状态 */

ret = drm_ioctl_permit(flags, file_priv);  /* 步骤 3：权限取自表里的 flags */
if (unlikely(ret))
	return ret;

return func(dev, kdata, file_priv);        /* 步骤 7：唯一的调用点 */
```
```c
{
	.cmd = NL80211_CMD_SET_INTERFACE,
	.doit = nl80211_set_interface,         /* 处理函数 */
	.flags = GENL_UNS_ADMIN_PERM,          /* 权限：由 genl core 检查 */
	.internal_flags = IFLAGS(NL80211_FLAG_NEED_NETDEV |
				 NL80211_FLAG_NEED_RTNL),  /* 前置：由 pre_doit 满足 */
},
```
注：第二段省略了 `.validate` 一行，行内注释是本卡所加。

## 5. 迁移到业务系统
### 业务元素到代码元素
| 业务文档里的元素 | 代码元素 |
|---|---|
| 开放接口清单里的一个接口 | 操作表里的一行，下标是枚举常量，接口名即枚举名 |
| 「需要什么角色或权限」 | 行里的权限列（枚举，可显式写「公开」） |
| 「调用前订单必须是已支付」「必须属于当前租户」 | 行里的前置声明，分发器加载并校验后放入上下文 |
| 「是否幂等」「是否会改数据」 | 行里的两个属性，决定占不占幂等记录、读结果缓不缓 |
| 「入参字段与大小上限」 | 行里的参数规格（对接 S28 的字段表） |
| 「审计要求」「限流等级」 | 行里的审计级别与限流档，分发器统一执行 |
| 「暂未开放的接口」 | 占位行，统一返回「未开放」 |
| 接口的业务逻辑 | 处理函数，签名固定，只接收已校验的上下文 |

### 落地草图
示意，不是定稿 API。

```java
public enum Api { CREATE_ORDER, CANCEL_ORDER, QUERY_ORDER, EXPORT_BILL }

OperationTable<Api, ApiCtx> table = OperationTable.<Api, ApiCtx>builder()
    .op(Api.CREATE_ORDER, OrderHandlers::create)
        .permission(Perm.TRADER).mutates(true).idempotent(Idem.BY_REQUEST_ID)
        .requires(Pre.TENANT).params(CreateOrderReq.SPEC).maxBytes(8 * 1024)
        .audit(Audit.FULL).rateLimit(RateTier.HIGH)
    .op(Api.CANCEL_ORDER, OrderHandlers::cancel)
        .permission(Perm.TRADER).mutates(true).idempotent(Idem.BY_NATURAL_KEY)
        .requires(Pre.TENANT, Pre.ORDER_IN(OrderState.PAID, OrderState.SHIPPING))
        .params(CancelReq.SPEC).audit(Audit.FULL).rateLimit(RateTier.MID)
    .op(Api.QUERY_ORDER, OrderHandlers::query)
        .permission(Perm.PUBLIC_READ).mutates(false).cacheable(Duration.ofSeconds(5))
        .requires(Pre.TENANT, Pre.ORDER).params(QueryReq.SPEC).audit(Audit.NONE)
    .placeholder(Api.EXPORT_BILL)               // 未开放，统一返回 NOT_OPEN
    .build();                                    // 每个枚举成员恰有一行；mutates 必须声明幂等与大小

Dispatcher dispatcher = new Dispatcher(table, authz, auditSink, limiter);
Response r = dispatcher.dispatch(Api.CANCEL_ORDER, rawRequest);  // Controller 只做这一句
```

### 定义构建期应检查的规则
- D2 枚举的每个成员恰有一行（含占位行），多于或少于都失败。
- D6 `mutates(true)` 的行必须声明幂等策略、参数规格和大小上限。
- D8 前置声明只能取预定义的几种组合，拼出表外组合失败。
- D3 未知操作码的错误码在分发器里只定义一处。
- 每行必须显式声明权限（允许写「公开」），不允许缺省；这是内核没有的一条，见 D1 的迁移说明。
- D1 处理函数所在的包不得依赖鉴权、审计、限流组件（可用架构测试检查）。
- D4 分发器之外的包不得引用处理函数。

### 典型场景
- 开放平台接口清单：每个接口一行写明权限、幂等键、审计级别、限流档，新增接口只增加一行加一个处理函数，Controller 里没有任何鉴权、限流或审计代码。
- 内部运营后台的操作表：改数据的操作自动要求操作人角色与二次确认级别，只读操作自动可缓存。
- 多种单据类型各有一组对外操作：外层是这张操作表，行的处理函数里再按单据类型 key 找到 S01 的实现者表，调它的扩展点。

## 6. 与其它构形的关系
- **与已有三个仓库**：MyLuncher 的责任链是顺序步骤，S24 的分发器内部步骤固定但不开放给业务；statemachine 的 Event 到 Action 可以看成一张小的操作表，行是事件，但没有权限和幂等列；pipeliner 的 Gate 是前置条件的一种，S24 把前置做成行属性。
- **与 S01 的区别**：S24 全系统一张表，行是对外操作，每行带声明式属性，分发器按行执行；S01 每个实现者一张表，行是引擎规定的扩展点，没有声明式属性。同一个系统里两者常嵌套：S24 解决「有哪些对外操作、各有什么要求」，S01 解决「某个操作在不同渠道怎么做」。`ipcget` 模板（z18 18.11）和 `ipc_ops`（`ipc/util.h:105-109`）是三个实现者各填一张回调表，行是引擎规定的位置，归 S01 而不是本构形。
- **[S54 幂等受理](S54-idempotent-receipt.md)**：行里声明了幂等的改数据操作，占记录、按状态回话、写结论照那张卡；本卡只管在行上声明、由分发器调它。
- **常一起用**：S28（行里的参数规格就是字段表）；S29（保留字段为零、尺寸可扩展）；S22（前置与权限的裁决可以做成钩子栈）；S31（行里声明的前置就是上下文契约）；S19（审计在请求结束统一兑现）。
- **容易混淆**：S23 规则表（行是匹配条件加动作，引擎遍历取第一条命中，行不是对外操作）；S02 注册与匹配表（实现者带着匹配条件登记，表是分散登记的，不是一张集中清单）。区分办法：行的键是「操作码」、查表是一次下标取值、表是集中声明的，是 S24。

## 7. 给 coding agent 的约束
- **选型判据**：业务文档出现接口清单，并且清单带权限、幂等、审计、限流中任意两项属性，选 S24；清单只是「同一件事的几种做法」，选 S01。
- **硬规则**（每条可写成检查）：
  1. 对外操作只能通过操作表登记；新增接口 = 枚举加一个成员 + 表里一行 + 一个处理函数，三处缺一不可（D2）。
  2. 处理函数里不出现权限判断、租户校验、加锁、限流、审计写入；检索这些组件的引用，在处理函数包内应为零（D1）。
  3. 处理函数只由分发器调用（D4）。
  4. 每行显式写权限、是否修改状态；修改状态的行必须写幂等策略和大小上限（D6）。
  5. 未知操作与占位行统一返回同一个错误（D3、D7）。
  6. 请求结构里的保留字段与未知尾部字段为零，由分发器校验，处理函数不处理（D5）。
  7. 处理函数的签名固定为 `(Context) -> Response`，没有其它参数（D10）。
- **验收办法**：(a) 遍历枚举，断言每个成员恰有一行；(b) 对每行用无权限主体调用，断言处理函数未被执行（用计数桩）；(c) 对声明了幂等的「修改状态」行并发重放同一请求，断言处理函数只执行一次；办成以后再重放一次（此时对象状态已经变了），断言回话照 S54 的处置表，不是前置不满足；(d) 对未知操作码、保留字段非零各写一个用例，断言统一错误；(e) 架构测试检查规则 2、3。

**通用规矩**：除了上面的硬规则，还要守每张卡都适用的两条，见 [通用规矩](common-rules.md)：G1 缺省从严，放宽要显式写；G2 撞名、缺项、写了不生效，都当场报错。本卡已有对应规则的以本卡为准。

## 8. 遗留问题
- 内核里没有任何一张表带全部列（z21 特别问题 2），「完整的一行」是并集，不是某个子系统的现成做法，业务版的列清单需要用真实接口清单再校一次。
- 权限列在 nfsd、iommufd、io_uring 的表里没有；「每行必须显式声明权限」是迁移新增规则，内核无对应物。
- 登记期的整表校验在大表（nfsd）上缺失，只有 io_uring 做了启动遍历；D6 的检查也是迁移新增。
- 与笔记不符之处：(1) z18 18.8 说 `io_uring_op_supported()` 在初始化期检查，源码里它是运行期查询函数（`io_uring/opdef.c:869-875`），初始化期检查是 `io_uring_optable_init`（`:877-890`）；(2) z11 11.7 写 DRM 核心表 78 条，本卡复跑 77 条（正则 `^\s*DRM_IOCTL_DEF\(`，若有跨行写法则会偏少，未深究）；(3) z21 21.1 说 nfsd4_ops 行序是字母序，本卡未核对，卡中未采用此说法；(4) z21 21.6 把权限列放在命令表一起说明，源码里 `GENL_UNS_ADMIN_PERM` 是在 genl core 里、先于 `pre_doit` 检查的（`net/netlink/genetlink.c:1182-1189` 对 `:1108`）。
- 没读：V4L2 标志的全部语义；系统调用表的 `ksys_` 规则（z13 13.9 笔记第 8 条）；rtnetlink 表行为只看了表头；uverbs 的 55 个方法与 `UAPI_DEF_METHOD_NEEDS_FN` 只核对了两处行号。
- 限流等级、幂等键、二次确认这几列在内核里没有对应物，只是业务要求；列名与取值要和真实接口清单对齐。
- **独立核对（2026-12-14）**：引用共 83 条；改写为完整路径 0 条（原无歧义引用）；行号修正 0 条（补定义行或补全行范围另计入补标识符）；说法按源码改写 1 条（D3 DRM 原引 829 行只是 `retcode` 初值，改为越界跳转与空函数两处）；删除证据 0 条；补标识符 17 条；计数抽查 4 个（nfsd `\.op_func` 在 nfs4proc.c 行范围 3582-4040 内 64、`OP_MODIFIES_SOMETHING` 同范围 40、nl80211 `\.cmd =` 在行范围 18309-19160 内 117、`drm_ioctl_kernel\(` 在 drivers 下 `*.c` 8 行，均与卡一致；DRM 核心表 77 也复跑一致）、修正 0 个。骨架步骤 1–9 是四个子系统的并集，没有哪一处单独具备全部步骤，已在第 2 节标明。未能核实：驱动私有表 341、uverbs 55 个方法、系统调用 790 与 280 仍为笔记计数。
- **2026-12-28 查重回写**：固定流程第 7、8 步和「是否可缓存/幂等」那一列改成和 S54 一致（调处理函数前占记录，办完写结论），第 6 节加指向 S54，验收 (c) 改成并发重放。占记录这一步是迁移新增，内核里的表在这一步做什么没有因此改说。复核时补：第 4 步按对象状态拒绝之前先看记录（草图里的取消订单办成后，重发会先撞上前置条件）；第 7、8 步补重做续做和处理函数抛错两种走法。同为迁移新增，没有进形式检查。
