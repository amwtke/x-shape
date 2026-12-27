<!-- 由 tools/build_skill.py 从 shapes/S29-extensible-contract.md 生成，不要手改。原文：https://github.com/amwtke/x-shape/blob/master/shapes/S29-extensible-contract.md -->

# S29 可扩展接口契约（Extensible Interface Contract）

> **一句话**：对外接口从第一天起按「以后一定加字段」来设计，规则固定：新调用方遇到老实现、老调用方遇到新实现各自怎么处理；保留位和保留字段必须为零并且会被检查；未知标志一律拒绝而不是忽略；用能力探测而不是版本号；设一个严格度分界点，分界点之后新增的内容全部严格校验，之前的保持宽松。
> **属于**：[X04 对接](X04-integration.md)｜**填补的空白**：版本演进｜**证据**：至少 6 个独立子系统（系统调用层、netlink/genetlink、iommufd、RDMA uverbs、XFS scrub、KVM），置信度 高
> **来源笔记**：z13 13.3；z13 13.9；z13 13.10；z13 13.11；z21 21.15；z04 04.9；z04 04.10；z04 04.12；z02 02.8；z02 02.15 与「本分区特别问题的回答」第 2 问；z20 20.7；z10 10.14；z14 14.15；z19 统计表（`export_symbol_ns` 一行）。z21 21.16 已读，判定不属于本构形（见第 8 节）

## 1. 什么时候用

业务文档里的信号：
- 「对外开放的接口要长期兼容，老客户端不能因为我们加了字段就坏掉」。
- 「消息队列里的消息体，生产方和消费方不会同时升级，新老版本会并存很久」。
- 「对账文件格式以后会加列，老的对账程序和新的都要能读」。
- 「新客户端对接老服务端时，要明确知道哪些新功能用不了，而不是悄悄被忽略」。
- 「接口里预留了几个保留字段，将来可能启用」。
- 「旧接口的宽松行为要保留，新接口从某个版本开始必须严格校验」。

不适用，以及容易混淆的构形：
- 两方在运行时商量「这一次能用哪些功能」，结果随双方不同而不同，缺的功能还要兜底：用 **S06 能力协商与回退**。S29 是接口定义本身的静态演进规则，规则写死在定义里，不需要任何一次商量；它只保证无论新老组合，对话的结果都是确定的（成功、明确拒绝其中之一），不负责「缺了怎么兜底」。
- 把每个字段的类型、范围、必填写成一张表，由引擎解析和报错：用 **S28 声明式字段表**。S28 管「这一版有哪些字段、怎么校验」；S29 管「这一版和下一版之间的关系」。两者天然配合：S28 的表里带版本号和严格度分界点，就是 S29。
- 一份清单在好几处各写一遍：用 **S30 单一事实源**。S29 的规格文件作为契约（第 5 节）依赖它。
- 只是内部模块间的函数签名变更：本卡的「内部接口变更日志」一节适用，其余规则不适用。

一个快速判别：如果问题是「新老两个版本的程序同时存在，会不会互相搞坏」，用 S29；如果问题是「两个已知版本的程序怎么挑出这一次共同能用的功能」，用 S06。

## 2. 构形

### 框架这边：固定的流程（业务代码不能改）
每个入口都经过同一条固定的入口检查流水线，顺序固定：
1. **粗检大小**：调用方声明的大小小于该入口的最低版本，返回 `-EINVAL`；大于上限，返回 `-E2BIG`（`fs/open.c:1400-1403`；`kernel/fork.c:2814-2817`，两处都先判 `usize > PAGE_SIZE`）。perf 例外：`kernel/events/core.c:13521-13522` 过小过大都 `goto err_size`，统一返回 `-E2BIG`（`:13625-13627`，并回写 `sizeof(*attr)`）。
2. **补零或验零拷贝**：调用方的结构比实现已知的小，缺的尾部补零；比已知的大，多出的尾部必须全零，否则 `-E2BIG`（`include/linux/uaccess.h:394-416`，注释 `:347-393`）。这一步由统一的助手函数完成，入口自己不写。
3. **未知标志拒绝**：标志字段里出现任何实现不认识的位，返回 `-EINVAL`（规则 `Documentation/process/adding-syscalls.rst:68-77`；实例 `fs/open.c:1201-1204` 的 `VALID_OPEN_FLAGS`）。没有任何标志时，要求标志参数为零（`Documentation/process/adding-syscalls.rst:77`）。
4. **保留字段必须为零**：（`fs/xfs/scrub/scrub.c:506-507`，`net/netlink/genetlink.c:1135-1138`）。
5. **严格度分界**：分界点之前的内容宽松（老行为冻结），分界点之后新增的全部严格（`include/net/netlink.h:352-372` 的 `strict_start_type`；`net/netlink/genetlink.c:111-116,585-587,1132` 的 `resv_start_op`）。分界点之后不允许再关闭严格（`net/netlink/genetlink.c:585-587` 的 `WARN_ON` 加 `-EINVAL`，检查 `validate` 字段）。
6. **必选扩展的拒绝**：调用方声明某个扩展「对我是必选」，实现不认识就拒绝；不认识的可选扩展忽略（`drivers/infiniband/core/uverbs_ioctl.c:404-411`：属性未知且带 `UVERBS_ATTR_F_MANDATORY` 返回 `-EPROTONOSUPPORT`，否则返回 0）。
7. **能力发现与显式启用**：新特性要能被探测，探测不到就不能启用（`virt/kvm/kvm_main.c:5065-5068`：`kvm_vm_ioctl_check_extension_generic` 为假则 `-EINVAL`），默认关（`Documentation/virt/kvm/review-checklist.rst:12-19`，`must default to off`、`discoverable using KVM_CHECK_EXTENSION`）。
8. **变更登记**：接口变化时必须登记，且登记带等级（`Documentation/filesystems/porting.rst` 的 `**mandatory**`、`**recommended**` 标题；弃用走 `Documentation/process/deprecated.rst:28-30` 的规定：`__deprecated` 不够，接口必须移除或加入该文件）。

### 业务这边：要填的扩展点
| 扩展点 | 含义 | 必填 | 缺省时引擎怎么做 | 调用时机与上下文 |
|---|---|---|---|---|
| 版本大小常量 `SIZE_VERn` | 每个版本结束的位置（`offsetofend` 最后一个新字段） | 是 | 没有就不是可扩展结构，定义时拒绝 | 定义时；每增加一版追加一个，永不删改（`kernel/fork.c:2806-2812` 用 `BUILD_BUG_ON` 与 `CLONE_ARGS_SIZE_VER0/1/2` 逐版钉住） |
| 当前大小 | 当前版本的完整大小 | 是 | 与最后一个 `SIZE_VERn` 必须相等（`fs/open.c:1398` 的 `OPEN_HOW_SIZE_LATEST`） | 定义时 |
| 有效标志掩码 | 本版认识的全部标志位 | 是（没有标志则为 0） | 空掩码即任何标志都拒绝 | 每次调用 |
| 保留字段 | 为未来预留的位和字节 | 否 | 无保留则不检查 | 每次调用，必须为零 |
| 严格起点 | 从哪个字段或命令编号起严格校验 | 新接口填起点 | 新接口缺省从头严格 | 定义时；老接口新增字段时设为新增的那个编号（`include/net/netlink.h:361-367`：新族设为 1，已有族设为第一个新属性；此前的类型要用 `NLA_POLICY_MIN_LEN()` 保持旧行为） |
| 必选标志 | 调用方声明「此扩展我必须用」 | 否 | 缺省为可选，不认识就忽略 | 每次调用 |
| 能力常量 | 特性的可发现编号，返回值可带参数掩码 | 新特性必填 | 无常量则探测不到，不允许启用 | 查询与启用两个入口 |
| 变更登记条目 | 带等级、写明新旧签名与迁移办法 | 是 | 无 | 每次接口变更 |

### 设计旋钮
- **扩展方式**：尾部追加加大小字段（系统调用结构体、iommufd）；TLV 属性加策略表（netlink，`include/net/netlink.h:342-372` 的 `struct nla_policy`）；标志位（`openat2` 的 `flags` 与 `resolve`）；三者可以叠用，一个字段只能选一种。
- **未知内容的处理**：一律拒绝（新接口默认，`include/net/genetlink.h:74-76`：新命令没有策略就拒绝所有属性）；零值放行、非零拒绝（尾部扩展）；可选的忽略、必选的拒绝（uverbs）；磁盘格式按三类位分处置（`fs/ext4/super.c:3614-3646`：`ext4_has_unknown_ext4_incompat_features` 拒绝挂载、`ext4_has_unknown_ext4_ro_compat_features` 只在读写挂载时拒绝（`:3630` 的 `readonly` 分支先返回 1，所以只读挂载在检查前放行）、未知兼容位不检查）。
- **能力发现**：`KVM_CHECK_EXTENSION`（返回值同时是允许的选项掩码：查询侧 `virt/kvm/kvm_main.c:4898` 返回 `KVM_DIRTY_LOG_MANUAL_CAPS`，启用侧 `:5036-5046` 用 `allowed_options` 限定参数）；运行内核可导出自己的策略表供调用方查询（笔记 04.9：`net/netlink/policy.c:126` 的 `netlink_policy_dump_add_policy` 存在，导出行为未回源）；设备树用具体型号加回退 `compatible`（`Documentation/devicetree/bindings/writing-bindings.rst:55-58`）。
- **严格度分界**：按属性编号（`strict_start_type`）、按命令编号（`resv_start_op`）、按系统调用（老 `open` 静默清掉非法标志，新 `openat2` 全部检查，`fs/open.c:1196-1204` 的 `build_open_flags` 注释与 `VALID_OPEN_FLAGS` 检查）、按接口版本（KVM 的 `KVM_CAP_DISABLE_QUIRKS` 静默裁掉未知位，`KVM_CAP_DISABLE_QUIRKS2` 拒绝，`arch/x86/kvm/x86.c:6732-6738`）。
- **弃用与移除**：只追加的变更日志加等级（`porting.rst`）；弃用表加检查脚本（`Documentation/process/deprecated.rst`，`scripts/checkpatch.pl:858-868` 的 `%deprecated_apis` 共 9 条）；编号永不复用（系统调用表脚本对乱序和重复报错，`scripts/syscalltbl.sh:60` 的 `syscall table is not sorted or duplicates` 报错）。

### 落地时要定的事
这张卡是从内核总结的。内核进程不会中途消失，没有数据库事务，通常也只有一个实例，所以上面的流程没有提下面这几件事。业务系统落地时要逐项定下来。每一条都有检查器穷举给出的反例，见 [formal/X04-integration.md](https://github.com/amwtke/x-shape/blob/master/formal/X04-integration.md)。

| 要定的事或要补的要求 | 类别 |
|---|---|
| 新枚举值必须有明确处理分支（忽略/缺省/报错三选一），不能没有分支 | 写扩展点的人要守 |

## 3. 唯一写法规则
| 编号 | 规则 | 内核证据 | 内核里谁来检查 |
|---|---|---|---|
| R1 | 每个入口都检查未知标志，出现就拒绝，不得忽略；没有标志也要要求标志参数为零 | `Documentation/process/adding-syscalls.rst:68-77`；`fs/open.c:1201-1204`；KVM 启用能力要求 `flags` 为零（`arch/x86/kvm/x86.c:6728-6729` 的 `cap->flags`，`virt/kvm/kvm_main.c:5042`） | 文档加评审；没有机器检查「每个系统调用都查了标志」。违例示例：老 `open` 就是静默清掉非法标志，注释自承（`fs/open.c:1196-1200`，`Older syscalls implicitly clear`），属于冻结在分界点之前的历史行为 |
| R2 | 保留位、保留字段必须为零，并且被检查 | `fs/xfs/scrub/scrub.c:506-507`（`sm_reserved` 非零 `memchr_inv`）；`net/netlink/genetlink.c:1135-1138`（保留字段非零报错 `genlmsghdr.reserved field is not 0`） | 运行期检查；genetlink 只对分界点之后的命令检查（`:1132-1133`） |
| R3 | 结构体只在尾部扩展，调用方传大小，新字段不得插在中间 | `Documentation/process/adding-syscalls.rst:79-103`；`include/linux/uaccess.h:347-393` 的注释把这个前提写成助手函数的使用条件 | 编译期：`BUILD_BUG_ON` 钉死每个版本的结束位置与当前大小（`kernel/fork.c:2806-2812`、`fs/open.c:1397-1398`、iommufd 的 `BUILD_BUG_ON_ZERO` 只保证缓冲足够大，`offsetofend` 给出 `min_size`，`drivers/iommu/iommufd/main.c:447-455`）；KUnit 覆盖三种大小关系（`lib/tests/usercopy_kunit.c:106` 的 `usercopy_test_copy_struct_from_user`） |
| R4 | 新字段的零值必须等于旧行为 | `Documentation/process/adding-syscalls.rst:91-100`（新增字段零值须等于旧行为） | 仅约定。助手函数只能保证「补零」，不能保证零有旧语义 |
| R5 | 编号不复用、不重排 | 系统调用表有序且不重复（`scripts/syscalltbl.sh:60`）；ioctl 号把方向、类型、序号、参数大小编进一个数（`include/uapi/asm-generic/ioctl.h:69-87` 的 `_IOC`、`_IOR`、`_IOW`）；`Documentation/process/adding-syscalls.rst:62-66` 列出了不按此设计而被迫出 `eventfd2` 之类的历史 | 系统调用表有脚本报错（构建期）；netlink 属性编号是否复用仅约定 |
| R6 | 「不支持」与「非法」用不同的错误码 | uverbs 把 `-EPROTONOSUPPORT` 专用于「请求不被支持」，且用 `WARN_ON_ONCE` 防止其他路径返回（`drivers/infiniband/core/uverbs_ioctl.c:496-503`）；未配置的系统调用统一 `-ENOSYS`（`kernel/sys_ni.c:20-23` 的 `sys_ni_syscall`） | uverbs 有运行期 `WARN_ON_ONCE`；其余仅约定，且内核并不一致（ethtool 对不支持的参数返回 `-EINVAL`） |
| R7 | 老接口的宽松行为冻结在分界点之前，分界点之后新增的内容全部严格，且不允许关闭 | `include/net/netlink.h:352-372`；`net/netlink/genetlink.c:111-116`（点后无策略则装上拒绝一切属性的策略 `genl_policy_reject_all`）、`:585-587`（`resv_start_op` 之后不得带 `validate`）、`:1132`（`resv_start_op` 之前不查保留字段）；`include/net/genetlink.h:57-59,74-76` | 注册期 `WARN_ON` 加 `-EINVAL`（`genl_validate_ops`，`net/netlink/genetlink.c:571-590`）；严格模式由运行期解析选择（`net/netlink/genetlink.c:931-933` 的 `NL_VALIDATE_STRICT`） |
| R8 | 用能力探测，不用版本号；新特性必须可被发现，默认关 | `Documentation/virt/kvm/review-checklist.rst:12-19`；`virt/kvm/kvm_main.c:5065-5068` | 评审清单加 selftests；没有自动检查「每个 CAP 都有文档」。`rg` 的计数见第 4 节 |
| R9 | 不认识的「必选」扩展拒绝，不认识的「可选」扩展忽略；两者必须由调用方声明，实现不猜 | `drivers/infiniband/core/uverbs_ioctl.c:404-411`（`UVERBS_ATTR_F_MANDATORY`） | 运行期检查 |
| R10 | 模块之间的接口边界要登记所属的命名空间或许可，访问由构建期检查 | `include/linux/export.h:89-92`（`EXPORT_SYMBOL_NS`）；`include/linux/module.h:302`（`MODULE_IMPORT_NS`）；`scripts/mod/modpost.c:1613`（显式导入私有命名空间报错）、`:1773`（`add_namespace` 记录缺失的导入）、`:2231`（`missing_namespaces` 非空则不跳过） | 构建期失败；`z19` 统计 `EXPORT_SYMBOL_NS` 从 5.11.4 的 63 行增到 7.0 的 1990 行，归一化增长 23.47 倍（笔记计数，本次 `rg` 复核约 1988 个 .c 内匹配） |
| R11 | 接口变更必须登记，带等级，写明新旧签名与迁移办法；弃用必须登记或删除，不能只打标记 | `Documentation/filesystems/porting.rst` 分 `mandatory` 与 `recommended`（`Documentation/filesystems/porting.rst:46` 「At some point that will become mandatory」）；`Documentation/process/deprecated.rst:28-30`；`scripts/checkpatch.pl:858-868`（`%deprecated_apis`） | 弃用有 checkpatch 规则（补丁期，机器）；变更日志是纯文档，笔记记录 `locking.rst` 已出现与代码漂移（笔记 02.15，未复核） |
| R12 | 规格文件是契约的唯一来源，生成物带「不得直接修改」标记 | `Documentation/netlink/genetlink.yaml`；`tools/net/ynl/ynl-regen.sh:20-35`（`YNL-GEN`）；`net/core/netdev-genl-gen.c:2`（`Do not edit directly`） | 生成脚本加标记；修改生成物只靠约定与重新生成覆盖 |
| R13 | 设备或对端的演进用「具体型号加回退标识」，新增特性新增标识 | `Documentation/devicetree/bindings/writing-bindings.rst:55-58`（`DO use fallback compatibles`、`DO add new compatibles in case there are new features or bugs`） | 绑定文件用 schema 校验（笔记 10.14，未回源） |
| R14 | 迁移新增：发送方在发送非零新字段之前，必须确认对端声明过支持 | 内核只讨论「接收」一侧，发送一侧没有对应物 | 迁移新增；业务侧用契约测试强制（第 7 节） |
| R15 | 迁移新增：消息体与文件的每个版本固定一份样例，样例永不修改，每次发布全部回放 | 对应 `lib/tests/usercopy_kunit.c` 对三种大小关系的覆盖 | 迁移新增 |

## 4. 内核实例
<!-- example:begin -->
源码走读（框架的固定流程、一个实现者写了什么、写错了谁来拦；代码逐字摘录并经脚本核对）：[examples/S29-extensible-contract.md](https://github.com/amwtke/x-shape/blob/master/shapes/examples/S29-extensible-contract.md)
<!-- example:end -->

| 子系统 | 引擎在哪 | 扩展点是什么 | 规模 | 证据 |
|---|---|---|---|---|
| 系统调用层（clone3、openat2、perf、sched 等） | `include/linux/uaccess.h:347-416` | 每个调用的 `SIZE_VERn` 常量、有效标志掩码 | 28 个 .c 直接调用 `copy_struct_from_user(`（本次 `rg -l` 复核；笔记说「约 15 处」，口径不同） | `fs/open.c:1397-1405`；`kernel/fork.c:2806-2819`；`kernel/events/core.c:13521-13524`（perf 的大小检查，见第 2 节 1） |
| netlink / genetlink | `include/net/netlink.h:352-372`；`net/netlink/genetlink.c:571-590,1125-1138` | 策略表、`strict_start_type`、`resv_start_op` | `.resv_start_op` 43 个 .c，`strict_start_type` 22 个 .c（本次 `rg -l`） | nl80211 的分界点 `net/wireless/nl80211.c:19179`；控制器自身 `net/netlink/genetlink.c:1802`（`.resv_start_op = CTRL_CMD_GETPOLICY + 1`） |
| iommufd | `drivers/iommu/iommufd/main.c:447-455,525-531` | 每个 ioctl 的 `size` 与 `min_size`（`offsetofend` 最后一个必需成员） | 笔记未给计数 | 用户大小小于 `min_size` 拒绝，其余交给同一个助手函数 |
| RDMA uverbs | `drivers/infiniband/core/uverbs_ioctl.c:404-411` | 属性的必选标志 | 单一子系统 | 不认识且必选拒绝，可选忽略 |
| XFS scrub | `fs/xfs/scrub/scrub.c:504-507` | `XFS_SCRUB_FLAGS_IN` 掩码、`sm_reserved[]` | 单一入口 | 未知标志和非零保留都拒绝 |
| KVM | `virt/kvm/kvm_main.c:5031-5070`；`arch/x86/kvm/x86.c:6728-6738` | `KVM_CAP_*` 常量 | 笔记计数 242 个 `KVM_CAP_` 定义（本次 `rg -c` 复核） | 启用前必须可发现；`DISABLE_QUIRKS2` 拒绝未知位 |
| ext4 特性位 | `fs/ext4/super.c:3612-3650`；`fs/ext4/ext4.h:2244-2292` | 三组特性位与「已知位」掩码 | 笔记提到 XFS、btrfs、f2fs 有同构设计，未核实 | 未知兼容位无检查调用点 |
| 设备树绑定 | `Documentation/devicetree/bindings/writing-bindings.rst:55-58` | 型号加回退 `compatible` | 笔记计数 5415 个 yaml，未复核 | 笔记 10.14，未回源其余部分 |

独立子系统数：系统调用层、网络、iommu、RDMA、XFS、KVM、ext4，7 个，满足复现门槛；同一套规则在不同子系统里的写法各不相同（见旋钮），所以本构形需要的是「规则集」，不是一个统一的函数。

### 最小真实示例
`include/linux/uaccess.h:404-415`（助手函数的核心；行尾 `//` 注释为本卡添加，其余原样）：
```c
	/* Deal with trailing bytes. */
	if (usize < ksize) {
		memset(dst + size, 0, rest);             // 老调用方：缺的新字段补零，零即旧行为
	} else if (usize > ksize) {
		int ret = check_zeroed_user(src + size, rest);
		if (ret <= 0)
			return ret ?: -E2BIG;                // 新调用方遇到老实现：多出部分非零就拒绝
	}
	/* Copy the interoperable parts of the struct. */
	if (copy_from_user(dst, src, size))
		return -EFAULT;
	return 0;
```
由构形决定的是「补零」「验零」「非零拒绝」三个动作，以及「不静默丢弃」这一条；调用者负责先做下限和上限的粗检（`fs/open.c:1400-1403`）。

## 5. 迁移到业务系统

### 业务元素到代码元素
| 业务文档里的元素 | 代码元素 |
|---|---|
| 一个对外接口、一种消息、一种对账文件 | 一个不可变的 `MessageContract` 定义对象 |
| 「第 N 版新增了某字段」 | `version(N, ...)` 里的一行字段声明；每版只追加，旧版声明永不修改 |
| 字段在老版本里的缺省含义 | 字段的缺省值；规则 R4：缺省值必须等于旧行为 |
| 预留字段、预留标志位 | `reserved(...)` 声明；必须为空或零 |
| 枚举值、标志位清单 | 枚举常量加固定编号，编号永不复用；没有标志时声明空集 |
| 「从第 N 版起新增的字段必须严格校验」 | `strictFrom(N)`；N 之前的字段保持宽松 |
| 「客户端要先查服务端支持什么」 | `capability(名字, 引入版本)`；客户端查能力，不比较版本号 |
| 「某字段对我必须生效，服务端不认识就别处理」 | 请求里的「必选」标记，服务端不认识就返回「不支持」错误 |
| 弃用某字段或接口 | 弃用表里一行：名称、替代项、最早移除版本；同时生成 lint 规则 |
| 接口说明文档、示例报文 | 由定义对象生成，不手写（和 S30 配合） |

### 落地草图
示意，不是定稿 API。引擎持有解码、补默认、验未知、验保留的全部流程。
```java
enum PaidFlag { GIFT_WRAP, SPLIT_SHIP }          // 编号由 code() 固定，永不复用

MessageContract paid = MessageContract.builder("OrderPaid")
    .version(1, v -> v.required("orderId").required("amountCents"))
    .version(2, v -> v.optional("couponId", Defaults.NONE))  // 缺省 = 旧行为
    .knownFlags(PaidFlag.class)                  // 未知标志一律拒绝
    .reserved("reserved1", "reserved2")          // 必须为空
    .strictFrom(2)                               // 第 2 版新增的字段严格校验
    .capability("COUPON", 2)                     // 能力探测，不比较版本号
    .deprecate("legacyAmount", "amountCents", 5) // 弃用表一行
    .build();                                    // 版本重复、缺省值缺失、保留字段重名在此抛出

Decoded d = paid.decode(payload, DecodeCtx.of(clientDeclaredVersion));
// 引擎：补缺省、拒绝未知标志、验证保留为空，分界点之后的未知字段按严格处理
```

### 定义构建期应检查的规则
- 每个新增字段必须有缺省值，且声明缺省值等于旧行为（R4）。
- 版本只追加：对比上一发布版本的定义快照，已有字段的类型、编号、含义不得改（R3、R5）。
- 标志位和枚举编号无重复、无复用已移除的编号（R5）。
- 保留字段已声明且非空集时，解码路径有检查（R2）。
- 严格起点不得后移：新定义的 `strictFrom` 不得大于上一发布版本的值（R7，迁移新增）。
- 错误码区分「不支持」与「非法」两类（R6）。
- 弃用表里的条目在移除版本之前必须仍然可解码（R11）。

### 典型场景
- **开放 API**：对外接口在第 2 版加了 `couponId`。老客户端不传，服务端按缺省处理；新客户端调老服务端，传了非缺省的 `couponId` 就得到明确的「不支持」，而不是被悄悄丢掉。
- **消息队列消息体**：生产方升级先发新字段；老消费方遇到非缺省的未知字段，按契约要么按「可选」忽略（生产方声明过可忽略），要么拒绝并进死信队列，不得静默吞掉。
- **对账文件**：文件头带版本和保留列。新增列只追加在行尾，老解析器读到行尾多出的非空列时报错并指出列号；固定样例文件按版本归档，每次发布回放。

## 6. 与其它构形的关系
- **与 S06 的区别（最容易混）**：S29 是接口定义本身的静态演进规则（尾部追加、未知标志拒绝、保留位为零、严格度分界），不需要任何一次商量，保证新老双方任意组合的结果都是确定的；S06 是两方在运行时商量「这一次能用哪些功能」，结果随双方变化，缺的功能由通用实现兜底。S29 的规则用在 S06 的入口上：KVM 启用能力的入口要求 `flags` 为零（`arch/x86/kvm/x86.c:6728-6729`），能力查询的返回值又是启用参数的允许掩码（`virt/kvm/kvm_main.c:4898` 返回 `KVM_DIRTY_LOG_MANUAL_CAPS`，`:5036-5046` 用它限定 `flags` 与参数）。判别：能不能只看接口定义就判断新老组合的行为？能，是 S29；必须两方各报一次家底才能判断，是 S06。
- **与 MyLuncher、statemachine、pipeliner**：三者的定义对象本身也会演进。statemachine 的持久化状态、pipeliner 的数据集定义若对外暴露，要按本卡的规则扩展。
- **常一起用**：S28 声明式字段表（字段表带版本与分界点）；S30 单一事实源（接口文档、校验器、示例报文从同一份定义生成，对应 R12）；S24 操作定义表（每个操作一行带属性）；S06（能力协商建立在可演进的接口上）。
- **容易混淆**：S05 例外表（特殊对象的特殊处理，是匹配键到标志位的表，不是接口演进）；S11 校验后原子提交（一批配置一起生效，不是格式演进）。

## 7. 给 coding agent 的约束
**选型判据**：业务文档出现「长期兼容」「新老客户端并存」「消息体会加字段」「对账文件会加列」，选 S29。只要一个接口有两个以上独立发布节奏的使用方，就按 S29 设计。

**硬规则**（每条可写成检查）：
1. 每个对外入口的定义里必须有：最低版本、当前版本、有效标志掩码；缺任一项 `build()` 失败（R1、R3）。
2. 字段只能追加在末尾，已发布版本的字段不得改类型、改含义、改编号、改顺序；检查方式是对比已发布定义快照（R3、R5）。
3. 每个新增字段必须有缺省值，缺省值等于旧行为（R4）。
4. 遇到未知标志必须返回错误，禁止忽略或静默裁剪；只有明确声明为「可忽略」的可选扩展才可忽略（R1、R9）。
5. 保留字段必须为空，解码时必须检查（R2）。
6. 不得用版本号做业务分支；业务代码只判断能力常量（R8；检查：禁用模式扫描 `version ==`、`version >=` 出现在业务包里）。
7. 「不支持」与「非法」必须使用不同的错误码，并在接口文档里各列一张表（R6）。
8. 分界点之后新增的字段必须严格校验，且不得提供关闭严格的开关（R7）。
9. 弃用必须登记（名称、替代、最早移除版本），不得只写注释；到期前仍可解码（R11）。
10. 发送方只有在确认对端声明了能力后，才能发送非缺省的新字段（R14，迁移新增）。

**验收办法**：(a) 版本矩阵测试：每个已发布版本的样例报文，分别由当前解码器解码，结果与归档的预期一致（R15）；(b) 把当前版本的报文末尾追加一个非零未知字段，断言得到「不支持」错误；追加全零字段，断言按旧行为通过；(c) 在每个标志位、保留字段上放非法值，断言被拒绝；(d) 把定义快照与上一发布版本做差异比较，出现删除、改序、改类型即失败；(e) 禁用模式扫描业务代码中的版本号比较。

## 8. 遗留问题
- **笔记 02.8 的「未知 COMPAT 位不检查」成立，但性质不同**：源码里 `EXTN_FEATURE_FUNCS` 生成了未知兼容位的检查函数（`fs/ext4/ext4.h:2273-2277`），但 `fs/` 下没有任何调用点（`rg 'has_unknown_ext[0-9]_compat_features' fs` 无命中）。这是「不写检查」而非显式规则，本卡的「未知兼容位可忽略」依据它与 S06 的 R4 一起成立。
- **笔记 13.10 的「约 15 处」调用点**：本次 `rg -l 'copy_struct_from_user\('` 在 `*.c` 里得到 28 个文件，口径不同（笔记把封装层排除了）。
- **`strict_start_type`、`resv_start_op` 计数**：本次用字面量复核得到 22 与 43 个 .c；笔记的 65 个用的是更宽的正则，未复核。`nla_parse_deprecated` 等 128 个文件、`NLA_POLICY_` 123 个均为笔记计数，未复核。
- **`resv_start_op` 的语义**：笔记与源码一致，是「严格校验起点」，不是保留命令段（`include/net/genetlink.h:57-59`）。
- **ioctl 编号编码（z13 13.11）**：只核对了宏定义（`include/uapi/asm-generic/ioctl.h:69-87`），未核对哪些子系统因此避免了编号冲突，证据偏弱。
- **netlink 属性号是否复用**、`netlink_policy_dump`（`net/netlink/policy.c:126` 仅确认 `netlink_policy_dump_add_policy` 存在）、DT schema 的校验强度（笔记 10.14）均未回源。
- **`EXPORT_SYMBOL_NS` 23.47 倍**是 `survey/z19-stats.md` 的归一化增长（7.0 的 1990 行对 5.11.4 的 63 行，按总行数倍数 1.346 归一）；本次只复核了 7.0 的数量级，未重跑 5.11.4。它说明命名空间用法在增长，不直接证明接口边界规则更严。
- **z21 21.16（ACPI `_OSC`）不属于本构形**，已归入 S06；z04 04.12（YNL）只核对了生成标记与生成脚本，未读生成器。
- **业务侧规则 R14、R15** 内核无对应物，属迁移新增，没有实战验证。
- **独立核对（2026-12-14）**：引用共 107 条（核对完成时的 `--summary` 计数）；改写为完整路径约 40 条；行号修正 5 条（`net/netlink/genetlink.c:111-113`（`resv_start_op`）改 `111-116`，`adding-syscalls.rst` 的 `69-77`、`81-103`、`92-95`、`60-66` 分别改 `68-77`、`79-103`、`91-100`、`62-66`）；说法按源码改写 3 条（perf 过小过大都返回 `-E2BIG`，不是 `-EINVAL`/`-E2BIG` 分开，见 `kernel/events/core.c:13625-13627`；KVM 能力查询返回掩码的位置是 `virt/kvm/kvm_main.c:4898`，`:5036-5046` 是启用侧；iommufd 的 `BUILD_BUG_ON_ZERO` 只保证缓冲足够大，不钉版本）；删除证据 0 条；补标识符约 25 条；计数抽查 6 个、修正 0 个（源码根下 `rg -l --glob '*.c'`：`copy_struct_from_user\(` 28、`\.resv_start_op` 43、`strict_start_type` 22；`include/uapi/linux/kvm.h` 里 `^#define KVM_CAP_` 242；`Documentation/devicetree/bindings` 下 `*.yaml` 5415；`EXPORT_SYMBOL_NS` 在 `*.c` 内匹配 1988，均与卡一致）。未能核实：R13 的 schema 校验、`z19` 的 5.11.4 数字、ioctl 编号避免冲突的子系统、`locking.rst` 漂移（见 S31 卡核对）。
