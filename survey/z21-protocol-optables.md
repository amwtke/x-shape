# Zone 21：协议实现与操作表

> 范围：net/sunrpc、fs/nfs、fs/nfsd、net/mac80211、net/wireless、drivers/xen/xenbus、drivers/hv、drivers/infiniband/core、drivers/iommu/iommufd、drivers/vfio、fs/exec.c + binfmt_*、fs/btrfs、fs/xfs、fs/ext4/mballoc.c、drivers/acpi、drivers/mtd/spi-nor、drivers/fpga、drivers/target
> 实际读过的核心文件（路径均相对 `linux-7.0` 根）：
> net/sunrpc/sched.c、clnt.c（call_* 段）、xprt.c（注册段）、auth.c（注册段）、include/linux/sunrpc/clnt.h、svc.h；
> fs/nfs/nfs.h、client.c、nfs4super.c、nfs4_fs.h、nfs4proc.c（异常处理段）、nfs4state.c（nfs4_state_manager）、nfs3xdr.c、nfs4xdr.c（PROC 宏段）、include/linux/nfs_xdr.h；
> fs/nfsd/xdr4.h、nfs4proc.c（nfsd4_ops、compound 循环）、nfs4xdr.c（解码/编码分发）；
> net/mac80211/sta_info.c、driver-ops.c/.h、main.c（alloc_hw）、include/net/mac80211.h；
> net/wireless/core.c、nl80211.c（flags、pre_doit、ops 表）、reg.c、rdev-ops.h、include/net/regulatory.h；
> include/xen/xenbus.h、include/xen/interface/io/xenbus.h、drivers/xen/xenbus/xenbus_probe.c、xenbus_client.c、xen-blkfront/blkback 的 otherend_changed；drivers/hv/connection.c；
> drivers/infiniband/core/device.c、cma.c、cma_priv.h、uverbs_ioctl.c、uverbs_uapi.c、rdma_core.c、uverbs_std_types_cq.c；include/rdma/uverbs_ioctl.h、uverbs_named_ioctl.h、uverbs_types.h、ib_verbs.h；
> drivers/iommu/iommufd/main.c；drivers/vfio/vfio_main.c、pci/mlx5/main.c；
> fs/exec.c、binfmt_elf.c/script.c/misc.c（只看 return -ENOEXEC 与 begin_new_exec 调用点）；
> fs/btrfs/transaction.c/.h、volumes.c/.h、tree-checker.c、disk-io.c（validate 段）；
> fs/xfs/xfs_buf.c/.h、libxfs/xfs_defer.c/.h、xfs_extfree_item.c、xfs_log_recover.c、libxfs/xfs_log_recover.h、scrub/scrub.c/.h、libxfs/xfs_alloc.c（agf_buf_ops）；
> fs/ext4/ext4.h、mballoc.c（CR 段）；drivers/acpi/scan.c、bus.c、include/acpi/acpi_bus.h；drivers/mtd/spi-nor/core.c/.h；drivers/fpga/fpga-mgr.c、include/linux/fpga/fpga-mgr.h；drivers/target/target_core_configfs.c

说明：本区的价值是给其它分区发现的形状提供「第二批独立样本」。因此每个条目都尽量在本区内再找出 3 个以上的独立实例，并明确指出同一形状的不同变体与取舍。

## 概览表

| # | 形状实例 | 一句话本质 | 最强证据 | 复现计数 | 置信度 |
|---|---|---|---|---|---|
| 21.1 | 每操作一行的操作定义表（Op-Definition Table） | 数组下标就是操作号，一行填「处理函数 + 编解码 + 大小估算 + 行为标志」，框架通用循环只读表分发 | `fs/nfsd/nfs4proc.c:3582`、`include/linux/sunrpc/clnt.h:124`、`drivers/iommu/iommufd/main.c:456`、`fs/xfs/scrub/scrub.c:278` | 本区 5 类表、约 18 张 rpc_procinfo + 9 张 svc_procedure + 64 行 nfsd4_ops + 22 行 iommufd + 32 行 xchk | 高 |
| 21.2 | 函数指针状态机（tk_action） | 每个状态是一个函数，函数末尾写下一状态，core 的调度循环只负责取出并执行 | `net/sunrpc/sched.c:909-947`、`net/sunrpc/clnt.c:1738-1756` | 19 个 call_* 状态函数；本区另有 xenbus、fpga、cma 的不同编码 | 高 |
| 21.3 | 错误码到恢复动作的映射 + 统一重试循环 | 一个函数把错误码翻译成「延时 / 恢复 / 重试 / 放弃」四个意图位，调用方只写 do-while | `fs/nfs/nfs4proc.c:503-669`、`fs/nfs/nfs4_fs.h:211-222` | 42 处调用、39 个 `while (exception.retry)` 循环 | 高 |
| 21.4 | 标志位加单线程管理器 | 任何上下文只置位（声明需要什么恢复），唯一的管理线程按固定优先级消费标志位 | `fs/nfs/nfs4state.c:2516-2651`、`fs/nfs/nfs4_fs.h:35-54` | 本区 1 个完整实例；pnfs 与 delegation 的 RECALL_* 同一机制 | 中（本区只有 1 个独立实例） |
| 21.5 | ops 调用包装层（trace + 锁断言 + 前置条件） | 每个 op 一个包装函数，所有调用必经，统一做 trace、断言、状态检查 | `net/mac80211/driver-ops.c:134-167`、`net/wireless/rdev-ops.h:79-91` | drv_*：102 个内联 + 21 个非内联；rdev_*：127 个 | 高 |
| 21.6 | 声明前置条件，由框架统一满足 | 操作表的一列声明「需要 wiphy/netdev/RTNL/UP/link-id」，pre_doit 统一取对象、加锁、校验 | `net/wireless/nl80211.c:17958-18035`、`:18046-18146` | 21 个 selector；约 117 个 genl small_ops 行，其中 108 行带 internal_flags | 高 |
| 21.7 | 注册期声明自洽性与必填校验 | 在注册函数里把 ops 表和能力声明做交叉检查，不合法就拒绝注册或警告 | `net/wireless/core.c:604-863`、`drivers/target/target_core_configfs.c:359-436`、`net/mac80211/main.c:800-830` | 本区 7 个子系统，5 种检查方式（见问题 1） | 高 |
| 21.8 | 两阶段对象创建（alloc / finalize 或 commit / abort） | 先分配并占位但不可见，所有会失败的步骤做完后再发布；失败则走专门的 abort | `drivers/iommu/iommufd/main.c:34-131`、`drivers/infiniband/core/rdma_core.c:501-705`、`include/rdma/uverbs_types.h:26-48` | 本区 2 个子系统，3 种对象类别（idr、fd、iommufd obj） | 高 |
| 21.9 | 声明式方法与属性规格（框架校验并分发） | 用宏声明方法的属性列表（类型、大小、必选或可选、访问模式），core 负责解析、校验、分发、收尾 | `include/rdma/uverbs_named_ioctl.h:25-33`、`drivers/infiniband/core/uverbs_std_types_cq.c:220-298`、`drivers/infiniband/core/uverbs_ioctl.c:428-507` | 55 个 `DECLARE_UVERBS_NAMED_METHOD`，分布 19 个文件 | 高 |
| 21.10 | 路径由 core 规划，实现者只写相邻的弧 | core 持有「当前态 x 目标态 -> 下一跳」二维表，实现者只实现单步迁移；变体：有序阶梯只允许相邻迁移 | `drivers/vfio/vfio_main.c:650-857`、`net/mac80211/sta_info.c:1351-1440` | VFIO 6 个驱动；mac80211 sta 阶梯 1 个；fpga 阶段模板 1 个 | 高 |
| 21.11 | 试探链加不可回头点 | 按序尝试已注册的处理者，约定的「不是我」返回值才继续；一旦越过提交点，失败不再回退 | `fs/exec.c:1645-1676`、`fs/exec.c:1091-1112`、`drivers/hv/connection.c:287-299` | binfmt 5 个注册者；ACPI scan handler 20 个注册点；vmbus 9 个版本；spi-nor 2 级回退 | 高 |
| 21.12 | 读入即校验（校验器绑定数据类型，所有读写必经） | 把「怎么验证这类数据」绑在数据缓冲上，I/O 完成路径自动调用；写出前再验一次 | `fs/xfs/xfs_buf.h:139-148`、`fs/xfs/xfs_buf.c:1164-1175`、`fs/btrfs/disk-io.c:354-447`、`net/wireless/reg.c:814-835` | xfs_buf_ops 36 个定义；btrfs tree-checker 14 类 key 分支；regdb 1 个 | 高 |
| 21.13 | 意图日志的可重放延迟操作 | 多步更新拆成「先记意图 -> 做 -> 记完成」，崩溃后按类型表重放；类型表一行 9 个槽位 | `fs/xfs/libxfs/xfs_defer.h:49-67`、`fs/xfs/libxfs/xfs_defer.c:33-128`、`fs/xfs/xfs_log_recover.c:1803-1838` | 11 个 defer 类型；23 个日志恢复项 ops | 高（对业务系统迁移性：中高） |
| 21.14 | 有序阶段加「阶段-准入」矩阵 | 阶段是递增枚举，等待写成「等到 state >= X」，每个阶段声明它阻塞哪几类加入者 | `fs/btrfs/transaction.h:36-43`、`fs/btrfs/transaction.c:116-140`、`:901-925` | btrfs 1 个完整实例；fpga、cma、vfio 有同类但无准入矩阵 | 中 |

种子之外的发现（详见后文）：21.15 接口前向兼容规则；21.16 两阶段能力协商（_OSC）；21.17 分层覆盖的参数来源（spi-nor）；21.18 单源宏同时生成枚举和表（X-macro）；21.19 注册时复制加默认填充（first-wins 合并）。

## 形状实例

### 21.1 每操作一行的操作定义表（Op-Definition Table）

- **本质**：一张以操作号为下标的常量数组，每个操作占一行，行里填处理函数与「描述这个操作的元数据」；框架的通用循环只做 `table[opnum]` 取行，再按行里的列去做校验、预留、编码、缓存、收尾。
- **内核里解决的问题**：协议有几十到上百个操作，每个操作都要做解码、权限或前置对象检查、大小估算、统计、编码应答。把这些共性放进 core 循环，把差异放进一行声明里，新增一个操作等于加一行加一个函数。
- **骨架**（core 持有什么）：
  - NFS 服务端 COMPOUND 循环：对每个子操作依次检查「是否需要当前文件句柄」「是否在迁出的文件系统上」「是否会修改状态因而要先估算应答大小」「前后处理当前 stateid」「调用 op_func」「按 OP_CLEAR_STATEID 清 stateid」`fs/nfsd/nfs4proc.c:3100-3160`（其中 `:3126` 判 `OP_MODIFIES_SOMETHING`，`:3131` 调 `op_rsize_bop`，`:3145` 调 `op_get_currentstateid`）。
  - SunRPC 服务端：`svc_process_common` 用 `rqstp->rq_procinfo`，没有 `pc_func` 直接拒绝 `net/sunrpc/svc.c:1455`；清零参数区用 `pc_argzero` `net/sunrpc/svc.c:1348`。
  - iommufd 的 ioctl 分发：按 `_IOC_NR` 取行、校验 `ioctl_num`、校验最小大小、`copy_struct_from_user` 后调 `execute` `drivers/iommu/iommufd/main.c:502-545`。
  - XFS scrub：`xchk_validate_inputs` 按 `sm_type` 取行，缺 `setup` 或 `scrub` 视为不存在，再按 `ops->type` 校验输入字段范围 `fs/xfs/scrub/scrub.c:494-585`。
- **槽位**（贡献者填什么）：
  - `struct nfsd4_operation`：`op_func`、`op_release`、`op_flags`、`op_name`、`op_rsize_bop`、`op_get_currentstateid`、`op_set_currentstateid`，`fs/nfsd/xdr4.h:1047-1060`。
  - `struct rpc_procinfo`：`p_proc`、`p_encode`、`p_decode`、`p_arglen`、`p_replen`、`p_timer`、`p_statidx`、`p_name`，`include/linux/sunrpc/clnt.h:124-133`。
  - `struct svc_procedure`：`pc_func`、`pc_decode`、`pc_encode`、`pc_release`、`pc_argsize`、`pc_argzero`、`pc_ressize`、`pc_cachetype`、`pc_xdrressize`、`pc_name`，`include/linux/sunrpc/svc.h:415-431`。
  - `struct iommufd_ioctl_op`：`size`、`min_size`、`ioctl_num`、`execute`，`drivers/iommu/iommufd/main.c:440-445`。
  - `struct xchk_meta_ops`：`setup`、`scrub`、`repair`、`repair_eval`、`has`、`type`，`fs/xfs/scrub/scrub.h:80-103`。

  真实摘录（NFS 过程表如何用宏把一行压成一句，`fs/nfs/nfs3xdr.c:2440-2455`）：
  ```c
  #define PROC(proc, argtype, restype, timer)				\
  [NFS3PROC_##proc] = {							\
  	.p_proc      = NFS3PROC_##proc,					\
  	.p_encode    = nfs3_xdr_enc_##argtype##3args,			\
  	.p_decode    = nfs3_xdr_dec_##restype##3res,			\
  	.p_arglen    = NFS3_##argtype##args_sz,				\
  	.p_replen    = NFS3_##restype##res_sz,				\
  	.p_timer     = timer,						\
  	.p_statidx   = NFS3PROC_##proc,					\
  	.p_name      = #proc,						\
  	}
  const struct rpc_procinfo nfs3_procedures[] = {
  	PROC(GETATTR,		getattr,	getattr,	1),
  	PROC(SETATTR,		setattr,	setattr,	0),
  ```
  一行里只剩「操作名、参数类型名、结果类型名、定时器类别」四个业务事实，函数名和长度常量由命名约定派生。
- **不变式 / 唯一写法规则**：
  1. 下标即操作号，用指定初始化器 `[OP_XXX] = {...}`，行序与协议号无关（nfsd4_ops 按字母序而非编号序，`fs/nfsd/nfs4proc.c:3582-3600`）。
  2. 会修改状态的操作必须带 `OP_MODIFIES_SOMETHING`，并且必须提供 `op_rsize_bop`：框架在执行前先估算应答是否放得下，放不下就拒绝执行，避免「做了却回不出结果」`fs/nfsd/xdr4.h:1022-1028` 的注释，`fs/nfsd/nfs4proc.c:3126-3138`。
  3. 「需要缓存应答以支持重放」用 `OP_CACHEME` 声明，注释写明了哪些不缓存的理由（4.1 有 session 自带 exactly-once）`fs/nfsd/xdr4.h:1029-1038`。
  4. 一个操作在三张并行表里各有一行：`nfsd4_ops`（行为）、`nfsd4_dec_ops`（解码，`fs/nfsd/nfs4xdr.c:2495`）、`nfsd4_enc_ops`（编码，`fs/nfsd/nfs4xdr.c:6088`），用同一个操作号对齐。
  5. 配置条件下不可用的行用 `STUB(proc)` 占位保持下标连续，`PROC40/PROC42` 宏按 `CONFIG_NFS_V4_0/V4_2` 切换 `fs/nfs/nfs4xdr.c:7671-7700`。
  6. 表之间不共享列。各表的列各自适配领域，但有明显的共性（见「特别问题 2」）。
- **强制手段**：
  - 编译期：`IOCTL_OP` 用 `BUILD_BUG_ON_ZERO(sizeof(union ucmd_buffer) < sizeof(_struct))` 保证缓冲区放得下每个结构 `drivers/iommu/iommufd/main.c:447-455`。
  - 运行期致命：`BUG_ON(OPDESC(op)->op_rsize_bop == NULL)` `fs/nfsd/nfs4proc.c:4048`；`BUG_ON(op->opnum >= ARRAY_SIZE(nfsd4_enc_ops) || !nfsd4_enc_ops[op->opnum])` `fs/nfsd/nfs4xdr.c:6245-6246`。注意这是「用到才崩」，不是注册期检查。
  - 运行期软失败：scrub 表缺 `setup/scrub` 返回 `-ENOENT` `fs/xfs/scrub/scrub.c:515-516`。
  - 没有找到：nfsd4_ops 表没有任何启动时遍历校验「每个 OP 都有 op_rsize_bop」的代码（未找到）。
- **典型实现者**：`fs/nfsd/nfs4proc.c:3582`（nfsd4_ops，64 行）；`fs/nfs/nfs3xdr.c:2452`（21 行）；`drivers/iommu/iommufd/main.c:456`（22 行）；`fs/xfs/scrub/scrub.c:278`（32 行）。
- **复现计数**：
  - `rg -c "struct rpc_procinfo [a-z_0-9]+\[\]" fs net -g '*.c'` 与 `rg -n "const struct rpc_procinfo"` 合计约 21 个匹配，其中 3 个是前置声明，约 18 张表（nfs2/3/4、nfs3acl、lockd 的 nlm/nlm4/nsm、mount、rpcbind v2/3/4、gssp、nfsd 回调、localio）。
  - `rg -c "struct svc_procedure [a-z_0-9]+\[" fs net -g '*.c'`：9 个文件各 1 张（nfsd 的 v2/v3/v4/acl/localio、lockd 两张、nfs 回调）。
  - `awk 'NR>=3582 && NR<=4034' fs/nfsd/nfs4proc.c | rg -c "\.op_func"` = 64；同范围 `OP_MODIFIES_SOMETHING` = 40，`OP_CACHEME` = 10，`op_release` = 9（awk 行范围是我估的，误差在 1-2 行内）。
  - `rg -c "^\s+IOCTL_OP\(" drivers/iommu/iommufd/main.c` = 22。
  - `awk 'NR>=278' fs/xfs/scrub/scrub.c | rg -c "^\t\[XFS_SCRUB_TYPE_[A-Z_0-9]+\] = \{"` = 32。
  - 抽查：`nfs3_procedures` 的 `PROC(RMDIR, lookup, setattr, 0)` 说明参数和结果类型是可复用的，不是一一对应（`fs/nfs/nfs3xdr.c:2465`），不是误匹配。
- **7.0 现状**：`nfsd4_ops` 仍是大表；服务端过程表在 nfsd 里已经成熟；`nfs_subversion` 本身已退化（见 21.7 和种子核对 4）。
- **业务类比**（猜想）：业务系统里的「命令/事件类型注册表」：每种命令一行，列出处理器、幂等/可缓存、是否改状态、所需前置对象、应答大小估算。引擎循环统一做前置检查、幂等缓存、统计。这恰好填补三个已有形状的空白：按 key 选择实现的注册表、槽位上的权限钩子（见列清单）、对外接口的版本演进（行里 `STUB` 的做法）。
- **与其它形状的关系**：是 21.6（flags 列的消费者）、21.9（更细粒度的声明式变体）、21.7（表的必填校验）的载体。
- **置信度**：高。独立实例远超 3 个。遗留：这些表的列互相不统一，没有「通用操作表」，抽象成产品时要决定留哪几列。

### 21.2 函数指针状态机（Function-Pointer FSM）

- **本质**：任务对象里放一个「下一步要执行的函数」指针，每个状态函数做完自己的事后把指针改成下一状态；core 的循环只做「取指针、调用、必要时睡眠」。
- **内核里解决的问题**：一次 RPC 要经历预留槽位、取凭证、分配缓冲、编码、绑定端口、连接、发送、等待应答、解码，每步都可能睡眠或重试，且可以异步执行。用函数指针把「接着做什么」存进对象，睡眠与唤醒就只是「暂停循环，之后继续循环」。
- **骨架**：`__rpc_execute` 的循环 `net/sunrpc/sched.c:909-975`。取 `do_action = task->tk_action`（`:928`）；若任务已有 RPC 错误则强制改成 `rpc_exit_task`（`:930-934`）；回调（`tk_callback`）优先于动作（`:936-939`）；`do_action == NULL` 即结束（`:940`）；调用后若任务进了等待队列就加锁再检查一次后让出（`:952-975`）。注释自己说这是 "the finite state machine"（`:906-908`）。
- **槽位**：`task->tk_action` 的各个取值，即 `clnt.c` 里 19 个 `call_*` 函数。典型：
  ```c
  static void call_start(struct rpc_task *task)         /* clnt.c:1738 */
  {
  	...
  	task->tk_action = call_reserve;
  	rpc_task_set_transport(task, clnt);
  }
  static void call_reserve(struct rpc_task *task)       /* clnt.c:1762 */
  {
  	task->tk_status  = 0;
  	task->tk_action  = call_reserveresult;
  	xprt_reserve(task);
  }
  ```
  结果检查状态（`call_reserveresult`、`call_bind_status`、`call_connect_status`、`call_transmit_status`、`call_status`）按 `tk_status` 用 switch 决定下一状态，可以回退到更早的状态（例如 `call_status` 重试时设 `call_encode`，`clnt.c:2502`；`call_decode` 失败重试设 `call_encode` 或 `call_reserve`，`clnt.c:2637-2641`）。
- **不变式 / 唯一写法规则**：
  1. 状态函数成对出现：动作函数发起一件事并把 `tk_action` 指向结果检查函数；结果检查函数读 `tk_status` 再决定后继。命名约定 `call_xxx` + `call_xxx_status`（`call_reserve`/`call_reserveresult`、`call_bind`/`call_bind_status`、`call_connect`/`call_connect_status`、`call_transmit`/`call_transmit_status`）。
  2. 终止态是 `rpc_exit_task`，`tk_action = NULL` 表示结束；失败统一走 `rpc_call_rpcerror` / `rpc_exit`（`net/sunrpc/sched.c:883-886`）。
  3. 状态函数里不能自己循环等待；需要等就设置 `tk_action` 再调用会让任务入队的函数（`xprt_reserve`、`rpc_delay`）。`__rpc_execute` 入口对「已在队列」的情况有 `WARN_ON_ONCE`（`:916`）。
  4. 反向通道（回调）另有一套并行的小状态机 `call_bc_encode` -> `call_bc_transmit` -> `call_bc_transmit_status`（`clnt.c:2358-2433`），共用同一个调度循环。
- **强制手段**：基本没有机器强制。主要靠约定、trace 点（`trace_rpc_task_run_action` `sched.c:946`）、命名与评审。允许的转移关系没有表，只能读代码得到（这是此编码方式的已知代价，见「特别问题 3」）。
- **典型实现者**：`net/sunrpc/clnt.c:1738-2433`；`net/sunrpc/sched.c:909`；同一个循环也驱动 NFS 的 `rpc_call_ops`（`rpc_call_prepare`、`rpc_call_done`）。
- **复现计数**：`rg -c "tk_action" net/sunrpc/*.c` 得 clnt.c 47、sched.c 11；`rg -c "^call_[a-z_]+\(struct rpc_task \*task\)" net/sunrpc/clnt.c` = 19。全内核别处的同类编码（函数指针存状态）本区外未做普查。
- **7.0 现状**：仍是这套。
- **业务类比**：长流程、需要异步等待的业务任务（支付状态跃迁、审批的自动步骤）：「当前步骤函数」存在任务对象里，调度器只管取出执行。与已有 statemachine 形状相比，区别是这里没有「转移表」，转移硬编码在函数里；适合「每个状态里有复杂的分支与重试」，不适合需要「BA 的流程图一对一还原」的场景。
- **与其它形状的关系**：状态的编码方式之一；另两种见 21.10（显式二维表）与 21.14（枚举加 switch 或矩阵）。
- **置信度**：高。本区内单一文件内的独立状态函数很多，但「3 个互相独立子系统」靠的是对比（xenbus 用 switch，vfio 用二维表，fpga 用枚举赋值），而不是 3 个同样的函数指针 FSM；所以对「函数指针」这个具体编码，本区只有 sunrpc 一个子系统。

### 21.3 错误码到恢复动作的映射加统一重试循环

- **本质**：一个函数 `nfs4_do_handle_exception` 把错误码翻译成对一个小结构 `nfs4_exception` 的「意图位」（`delay`、`recovering`、`retry`），并在需要时顺手登记恢复任务；外层包装函数据此睡眠、等待恢复、置 `retry`；业务代码只写 do-while。
- **内核里解决的问题**：NFSv4 有几十种需要不同处理的错误（宽限期、租约过期、会话失效、迁移……），每个 RPC 都要处理。集中在一个函数里，避免上百个调用点各写各的。
- **骨架**：
  - 映射函数 `fs/nfs/nfs4proc.c:503-621`：先把 `delay/recovering/retry` 清零（`:511-513`），再 switch。`wait_on_recovery:` 标签统一置 `recovering = 1`（`:617`）；无法处理的错误走 `nfs4_map_errors`（`:616`）。
  - 同步包装 `nfs4_handle_exception` `:640-669`：`delay` 则退避睡眠，`recovering` 则等待状态管理器完成（`nfs4_wait_clnt_recover`）。
  - 异步包装 `nfs4_async_handle_exception` `:671-719`：用 `rpc_delay` 或 `rpc_sleep_on(&clp->cl_rpcwaitq…)` 把任务挂起，不阻塞线程。
  - 特权任务不能等恢复，直接 `-EDEADLOCK`（`:657-658`、`:698-699`）。
- **槽位**：`struct nfs4_exception { state, inode, stateid, timeout, retrans, task_is_privileged, delay, recovering, retry, interruptible }`（`fs/nfs/nfs4_fs.h:211-222`）；每个 RPC 包装器填 `state/inode/stateid` 并写重试循环。摘录（`fs/nfs/nfs4proc.c:2266-2274`）：
  ```c
  do {
  	err = _nfs4_do_open_reclaim(ctx, state);
  	trace_nfs4_open_reclaim(ctx, 0, err);
  	if (nfs4_clear_cap_atomic_open_v1(server, err, &exception))
  		continue;
  	if (err != -NFS4ERR_DELAY)
  		break;
  	nfs4_handle_exception(server, err, &exception);
  } while (exception.retry);
  ```
- **不变式**：
  1. 意图位是互斥的输出，由映射函数每次调用开头清零；调用方不得自己设置。
  2. 「需要恢复」不在此处恢复，只登记（`nfs4_schedule_lease_recovery`、`nfs4_schedule_stateid_recovery` 等，`:554`、`:560`）并等待，恢复本身交给 21.4 的管理器。
  3. 软挂载（`NFS_MOUNT_SOFTERR`）下延时重试有次数上限，超限返回 `-EAGAIN`（`:627-635`）。
  4. 同一错误的同步与异步处理必须保持一致：两个包装器都调用同一个映射函数，各自只实现「怎么等」。
- **强制手段**：靠约定与评审；没有机器检查「每个 `_nfs4_proc_xxx` 的调用点必须包在重试循环里」。
- **典型实现者**：`fs/nfs/nfs4proc.c:2266`、`:2797`、`:4776`（`nfs4_proc_access`）。
- **复现计数**：`rg -c "nfs4_handle_exception\(" fs/nfs/nfs4proc.c` = 42；`rg -c "\} while \(exception\.retry\)" fs/nfs/nfs4proc.c` = 39。抽查三处（2266、2797、4776）均为 `_nfs4_xxx` 加循环，不是误匹配。本区内独立实例：只有 NFS 客户端这一套；sunrpc `call_status`（`clnt.c:2441-2502`）是同一思想的小版本（按 `tk_status` 决定延时、重连或退出）。
- **7.0 现状**：新增了 `task_is_privileged`、`interruptible`、`retrans` 字段，说明这个结构仍在增长。
- **业务类比**：对外调用（支付网关、风控服务）的统一错误策略：一张「错误码 -> 重试/退避/需要重新鉴权/需要人工」的映射，业务代码只写「调用、交给策略、若 retry 则再来」。填补空白：配额与背压、跨步骤补偿（`recovering` 就是「先去修复前置状态再重来」）。
- **与其它形状的关系**：与 21.4 成对（登记者与消费者）；与 21.2 的 `call_status` 同构。
- **置信度**：中高。形状清楚，但本区独立子系统只有 NFS 一个，其它分区需要补样本（例如块层的 retry、网络栈的错误处理）。

### 21.4 标志位加单线程管理器（Flag Bits + Single Manager）

- **本质**：多个上下文只用原子位操作声明「我发现需要做某类恢复」；唯一的一个内核线程（状态管理器）用固定优先级顺序检查并清除这些位，做完一类立即 `continue` 回到最高优先级重新检查。
- **内核里解决的问题**：恢复动作之间有强依赖（租约过期必须先于会话重置，会话重置必须先于状态回收），且多个失败会同时发生。把「何时需要」和「按什么顺序做」分开，就不需要在任何一个报错点推理全局顺序。
- **骨架**：`nfs4_state_manager` `fs/nfs/nfs4state.c:2516-2677`。外层是 `do { ... } while (refcount_read(&clp->cl_count) > 1 && !signalled())`（`:2530`、`:2651`）；每轮先 `clear_bit(NFS4CLNT_RUN_MANAGER)`（`:2532`）；检查顺序是固定的：PURGE_STATE（`:2533`）、LEASE_EXPIRED（`:2541`）、SESSION_RESET（`:2551`）、BIND_CONN_TO_SESSION（`:2561`）、CHECK_LEASE（`:2570`）、MOVED（`:2578`）、LEASE_MOVED（`:2585`）、RECLAIM_REBOOT（`:2593`）、DELEGATION_EXPIRED（`:2608`）、RECLAIM_NOGRACE（`:2618`）；之后才做收尾（`:2629-2649`）。出错统一走 `out_error`（`:2654`）：按错误码决定标记客户端不可用或睡 1 秒。
- **槽位**：枚举 `NFS4CLNT_*` 里的位（`fs/nfs/nfs4_fs.h:35-54`，共 20 个）；每个位对应一个恢复函数（`nfs4_purge_lease`、`nfs4_reclaim_lease`、`nfs4_reset_session`……）；以及按版本分的 `reboot_recovery_ops` / `nograce_recovery_ops`（`:2595-2596`、`:2620-2621`，类型 `struct nfs4_state_recovery_ops`，`nfs4_fs.h:224`）。
- **不变式**：
  1. 优先级顺序就是代码顺序，不能在别处另有顺序；做完一类恢复后 `continue` 而不是往下走，保证高优先级位重新被检查。
  2. 位在「开始处理时」清除（`test_and_clear_bit`）或「处理成功后」清除（RECLAIM_* 用 `test_bit`，成功后才 `clear_bit`，`:2626`），二者不能混用：需要重试的类用后者。
  3. 管理器运行期间新置位的 `RUN_MANAGER` 会在收尾时被检测到并重新进入（`:2633-2638`）。
  4. 整段在 `memalloc_nofs_save()` 里，避免回收时反向触发 NFS 写回而死锁（`:2527`）。
- **强制手段**：靠代码结构与注释；`nfs4_clear_state_manager_bit` 与 `MANAGER_RUNNING` 位保证单实例。没有机器检查「新增位必须在管理器里有对应分支」。
- **典型实现者**：只有 `fs/nfs/nfs4state.c` 这一个。
- **复现计数**：本区内只有 1 个完整实例（`rg -n "NFS4CLNT_" fs/nfs` 全部围绕这一个管理器）。抽查：`nfs4_schedule_state_manager` 的调用方只置位并唤醒（`fs/nfs/nfs4proc.c:1699`、`:1873`、`:10571`）。「不足 3 个独立子系统」，本区无法单独成立，需要其它分区（例如 ext4 的 `s_flags`、各类 `*_RESET`/`recovery` 线程）提供第二、第三样本。
- **7.0 现状**：NFS4CLNT_ 位在增加（`RECALL_ANY_LAYOUT_*`、`DELEGRETURN_DELAYED`）。
- **业务类比**：对账、补偿、人工恢复这类「多处发现问题、一个后台任务按优先级修复」的场景。声明「需要什么」的写入侧与按优先级消费的读取侧分离。
- **与其它形状的关系**：21.3 是登记者；与 21.14 的区别是阶段是单向递增，而这里的位可以反复置位并回到最高优先级。
- **置信度**：中（形状清晰，但本区复现不足）。

### 21.5 ops 调用包装层（Op Wrapper Layer）

- **本质**：对「由驱动实现的 op 表」，core 不直接调用 `ops->xxx(...)`，而是对每个 op 写一个同名前缀的包装函数（`drv_xxx`、`rdev_xxx`），把 trace、锁断言、`might_sleep`、前置状态检查集中在包装里。
- **内核里解决的问题**：驱动回调来自几十个不同的驱动，调用者必须在正确的上下文调用（持什么锁、能不能睡眠、对象是否已经加入驱动）。放在每个调用点检查不现实，放在包装里一次写对。
- **骨架**：
  - mac80211：`net/mac80211/driver-ops.c` 与 `driver-ops.h`。`drv_sta_state`（`driver-ops.c:134-167`）：`might_sleep()`，`lockdep_assert_wiphy(local->hw.wiphy)`，`check_sdata_in_driver(sdata)` 失败返回 `-EIO`，`trace_drv_sta_state`，调驱动回调，`trace_drv_return_int`；并且在驱动没实现 `sta_state` 时，用旧的 `sta_add/sta_remove` 来模拟（`:153-163`）。
  - cfg80211：`net/wireless/rdev-ops.h`，例如 `rdev_add_key`（`:79-91`）：`trace_rdev_add_key`，调用 `rdev->ops->add_key`，`trace_rdev_return_int`。
- **槽位**：包装函数本身（每个 op 一个）。包装函数的写法几乎是固定模板，所以这是「可生成」的槽位。
- **不变式**：
  1. 所有对 op 的调用必须经过包装；mac80211 里对 `local->ops->` 的直接调用只应出现在 driver-ops.c/h。
  2. 带返回值的包装函数用 `trace_drv_return_*` 配对。
  3. 两层的锁策略不同：mac80211 的包装自己断言（`lockdep_assert_wiphy`）；cfg80211 的 `rdev_*` 不断言（`rg -c "lockdep_assert" net/wireless/rdev-ops.h` 为 0），而是由 21.6 的 `pre_doit` 在入口统一加锁。**这是一个重要的取舍对比：断言放在每个包装，还是放在入口统一满足。**
- **强制手段**：`lockdep`、`might_sleep`、`__must_check`（`drv_sta_state` 等标注）、tracepoint 的缺失会在评审时被发现。没有机器强制「不许绕过包装」（未找到 coccinelle 检查，未确认）。
- **典型实现者**：`net/mac80211/driver-ops.c:134`；`net/wireless/rdev-ops.h:79`。
- **复现计数**：
  - `rg -c "^(drv_[a-z0-9_]+\(|static inline [^(]*\bdrv_[a-z0-9_]+\()" net/mac80211/driver-ops.h` = 102（内联）；`driver-ops.c` 中非内联 21 个（`rg -c "trace_drv_return" net/mac80211/driver-ops.c` = 21）。
  - `rg -c "^(rdev_[a-z0-9_]+\(|static inline [^(]*\brdev_[a-z0-9_]+\()" net/wireless/rdev-ops.h` = 127；`rg -c "rdev->ops->" net/wireless/rdev-ops.h` = 158（有的包装多行）。
  - `driver-ops.c` 里 `might_sleep` 20、`lockdep_assert_wiphy` 20、`check_sdata_in_driver` 17；`driver-ops.h` 里 `might_sleep` 81。
  - `struct cfg80211_ops` 约 134 个回调成员（`include/net/cfg80211.h:4901-5271`，用成员函数指针的正则粗计，有误差）。
  - 抽查 `rdev_add_key` 和 `drv_sta_state` 以及 `drv_sta_set_txpwr`（`driver-ops.c:170-188`），均符合模板。
- **7.0 现状**：mac80211 把一部分包装从 `.h` 的 `static inline` 挪到了 `.c`，仅保留热路径内联。
- **业务类比**：对「可插拔后端」（支付渠道、短信供应商）的调用包装：每个操作一个包装，统一打点、限流、超时、租户上下文断言、熔断。填补空白：配额与背压、槽位上的权限钩子。
- **与其它形状的关系**：与 21.6 是互补的两种放置位置；与 21.7 配合（注册期保证 op 存在，调用期保证上下文正确）。
- **置信度**：高。

### 21.6 声明前置条件，由框架统一满足（Declarative Preconditions + pre_doit）

- **本质**：netlink 命令表的每一行用一个整数声明「这个命令需要什么前置」；`pre_doit` 按声明统一取对象、加锁、检查状态，把结果放进 `info->user_ptr[]`；`post_doit` 统一释放。命令处理函数拿到的永远是「已经满足前置」的对象。
- **骨架**：`nl80211_pre_doit` `net/wireless/nl80211.c:18046-18146`。顺序固定：校验下标合法（`:18056`）；`rtnl_lock()`（`:18061`）；需要 wiphy 则取 rdev 放 `user_ptr[0]`；需要 netdev/wdev 则取并 `dev_hold`，放 `user_ptr[1]`；需要「UP」则检查 `wdev_running`（`-ENETDOWN`）；MLO link-id 的有无与合法性检查；加 wiphy mutex 并保持到 `post_doit`（`:18134`）；若不要求 RTNL 则放掉 RTNL（`:18139`）。出错统一 `out_unlock`（`:18142`）。
- **槽位**：
  - 标志位定义 `nl80211.c:17958-17971`：`NEED_WIPHY`、`NEED_NETDEV`、`NEED_RTNL`、`CHECK_NETDEV_UP`、`NEED_WDEV`、`CLEAR_SKB`、`NO_WIPHY_MTX`、`MLO_VALID_LINK_ID`、`MLO_UNSUPPORTED`。
  - 允许的组合用 X-macro 枚举成 21 个 selector（`:17973-18035`），命令行里写 `.internal_flags = IFLAGS(NL80211_FLAG_NEED_NETDEV | NL80211_FLAG_NEED_RTNL)`，`IFLAGS` 把组合映射到 selector 下标。
  - 命令行还有 `.flags = GENL_UNS_ADMIN_PERM`（权限）、`.validate`（严格校验）、`.doit/.dumpit`（`:18309-18340` 一带）。
  ```c
  {
  	.cmd = NL80211_CMD_SET_INTERFACE,
  	.validate = GENL_DONT_VALIDATE_STRICT | GENL_DONT_VALIDATE_DUMP,
  	.doit = nl80211_set_interface,
  	.flags = GENL_UNS_ADMIN_PERM,
  	.internal_flags = IFLAGS(NL80211_FLAG_NEED_NETDEV |
  				 NL80211_FLAG_NEED_RTNL),
  },
  ```
  - family 里把 `.pre_doit/.post_doit` 挂上（`nl80211.c:19172-19173`），所以命令函数本身不会写取对象和加锁的代码。
- **不变式**：
  1. 命令函数只能假定「声明过的前置已满足」；它们不得自己 `rtnl_lock` 或取 rdev。例外要显式声明：`NO_WIPHY_MTX` 表示「命令自己会在后面取 wiphy 锁」（`NEW_INTERFACE` 带注释 `/* we take the wiphy mutex later ourselves */`）。
  2. 锁序固定：RTNL 先于 wiphy mutex（`pre_doit` 的代码顺序）。
  3. 只读命令不要 `GENL_UNS_ADMIN_PERM`，并在表里写注释 `/* can be retrieved by unprivileged users */`。
  4. 前置声明只能取预定义的 21 个组合之一，不能随意拼：`internal_flags >= ARRAY_SIZE(nl80211_internal_flags)` 直接 `-EINVAL` 加 WARN（`:18056`）。
- **强制手段**：类型（`IFLAGS` 只接受 selector 内的组合，拼出不在列表里的组合会得到编译错误或越界 WARN）；运行期 WARN；genl 层的 `policy` 对属性做校验（family 级 `.policy = nl80211_policy`，`:19170`）；没有找到静态检查「声明了 NEED_NETDEV 的命令函数里不许调用 `get_dev_from_info`」之类。
- **典型实现者**：`net/wireless/nl80211.c:18309`（约 117 行 small_ops）。
- **复现计数**：`awk 'NR>=18309 && NR<=19160' net/wireless/nl80211.c | rg -c "\.cmd ="` = 117；同范围 `GENL_UNS_ADMIN_PERM` = 93，`internal_flags` = 108；`rg -c "NL80211_FLAG_NEED_RTNL|NL80211_FLAG_NEED_WIPHY|NL80211_FLAG_NEED_NETDEV\b|NL80211_FLAG_NEED_WDEV\b" net/wireless/nl80211.c` = 67（含定义与 selector）。本区内另一个同构实例：genl 之外的 NFS COMPOUND 里的 `ALLOWED_WITHOUT_FH`、`ALLOWED_ON_ABSENT_FS` 标志（21.1），由 compound 循环统一满足（`fs/nfsd/nfs4proc.c:3112-3124`）。再一个：uverbs 的 `UVERBS_ACCESS_NEW/READ/WRITE/DESTROY`（21.9）由框架取对象并加锁。
- **7.0 现状**：MLO 相关标志（`MLO_VALID_LINK_ID`、`MLO_UNSUPPORTED`）是新近增加的，说明「新前置条件 = 加一个标志位 + pre_doit 里加一段」，命令函数不用改。
- **业务类比**：HTTP/RPC 接口的前置声明：`@Require(Tenant, Order, State=PAID)`；框架统一加载、校验、加锁、释放，处理函数只拿到已校验的对象。直接填补「槽位上的权限钩子」「多租户」空白。
- **与其它形状的关系**：是 21.1 操作表的一列；与 21.5 互补（前置在入口满足，包装里不用再断言）。
- **置信度**：高。

### 21.7 注册期声明自洽性与必填校验（Registration-Time Validation）

- **本质**：驱动提交给 core 的「ops 表 + 能力声明」在注册函数里被交叉检查；不自洽的组合在注册期被 WARN 并拒绝，而不是留到运行期才崩。
- **本区普查（对应特别问题 1）**：

  | 子系统 | 位置 | 检查什么 | 检查方式 | 不满足时 |
  |---|---|---|---|---|
  | target core | `drivers/target/target_core_configfs.c:359-436` | 13 个必填回调逐项非空（`tpg_get_wwn`、`release_cmd`、`write_pending`、`queue_*`、`fabric_make_wwn` 等）加 `fabric_name` 长度 | 逐项 `if (!tfo->x) { pr_err("Missing ..."); return -EINVAL; }` | 拒绝注册 |
  | mac80211 | `net/mac80211/main.c:800-830` | 必填 8 项（`tx/start/stop/config/add_interface/remove_interface/configure_filter/wake_tx_queue`）；互斥（`sta_state` 与 `sta_add/remove`）；成对（`link_info_changed` 与 `vif_cfg_changed`）；一组 chanctx 要么全用模拟实现要么全自己实现 | 一个大 `WARN_ON(...)` 条件 | WARN 并返回 NULL（`main.c:800-806`） |
  | cfg80211 `wiphy_new_nm` | `net/wireless/core.c:456-466` | 蕴含关系 A => B（`add_key => del_key && set_default_key`，`auth => assoc && deauth && disassoc`，`connect => disconnect` 等共 12 条） | `WARN_ON(ops->a && !ops->b)` | 仅 WARN，继续创建 |
  | cfg80211 `wiphy_register` | `net/wireless/core.c:734-863` | 能力声明蕴含 op：`TDLS_CHANNEL_SWITCH` 特性需要两个 op（`:754-757`）；NAN 接口需要 5 个 op 加频段（`:759-763`）；`max_acl_mac_addrs` 需要 `set_mac_acl`（`:832-835`）；以及接口组合的自洽（`wiphy_verify_combinations`，`:604-732`，约 15 条规则） | `WARN_ON(cond) return -EINVAL` | 拒绝注册 |
  | VFIO | `drivers/vfio/vfio_main.c:320-324` | 启用 IOMMUFD 时 4 个 iommufd op 必填 | `WARN_ON(IS_ENABLED(..) && (!a \|\| !b ...))` 返回 `-EINVAL` | 拒绝注册 |
  | RDMA | `drivers/infiniband/core/device.c:278-312` | 17 个 kverbs 必填 op，用 `offsetof` 的表遍历 | 数据驱动（表）：`IB_MANDATORY_FUNC(x)` 一行一项 | **不拒绝**：缺一项就把 `kverbs_provider = false`，设备降级为只支持用户态 verbs |
  | FPGA | `drivers/fpga/fpga-mgr.c:787-801` | `mops` 非空、`name` 非空 | 手写 if | 拒绝注册；各 op 之后在包装里用 `if (mgr->mops->x)` 保持可选（`:30-99`） |
  | SunRPC 注册 | `net/sunrpc/auth.c:106-113`、`xprt.c:102-123` | flavor 下标越界、重复注册 | `cmpxchg` 槽位；遍历 `ident` | `-EEXIST`/`-EINVAL` |
  | NFS 版本 | `fs/nfs/client.c:120-128` | 无检查，直接写 `nfs_version_mods[version]` | 无 | — |
  | nfsd4_ops/binfmt/xenbus/ACPI handler | `fs/nfsd/nfs4proc.c:4048`、`fs/exec.c:91-99`、`drivers/xen/xenbus/xenbus_probe.c:372-382` | 注册时无校验（`__register_binfmt` 只 `list_add`；`xenbus_register_driver_common` 只填字段后 `driver_register`；ACPI 允许 `attach == NULL` 当作「识别但不接管」，`drivers/acpi/scan.c:2316-2321`） | — | 用时才失败（`BUG_ON`）或根本不失败 |

  三个关键观察：
  1. **检查方式分五种**：逐项 if（target）、大 `WARN_ON` 条件（mac80211）、蕴含对（cfg80211）、offsetof 表（RDMA）、取默认值而非拒绝（见 21.19）。其中只有 RDMA 是「声明式表」，其余都是手写条件。
  2. **三种后果**：拒绝（target、wiphy_register、vfio、fpga）、仅 WARN（cfg80211 蕴含对、mac80211 部分）、降级（RDMA）。
  3. **「注册期检查」与「调用期 BUG_ON」是两种风格**：大表（nfsd4_ops、binfmt、xenbus）反而没有注册期检查。如果要做形状，必填校验应该是形状的一部分，而不是各子系统各写各的。
- **骨架**：每个子系统自己的 register 函数（`target_register_template` `target_core_configfs.c:465-501`；`wiphy_register`；`__vfio_register_dev`；`ib_register_device` 里的 `setup_device`→`ib_device_check_mandatory` `device.c:1251`）。
- **槽位**：驱动填的 ops 表与能力声明。真实摘录（`target_core_configfs.c:359-363` 加 `:381-384`）：
  ```c
  static int target_fabric_tf_ops_check(const struct target_core_fabric_ops *tfo)
  {
  	...
  	if (!tfo->tpg_get_wwn) {
  		pr_err("Missing tfo->tpg_get_wwn()\n");
  		return -EINVAL;
  	}
  ```
- **不变式**：必填项在注册函数里列举，且「必填 / 可选（有默认）」二分（target 的 `target_set_default_ops` 为 8 个可选项填默认，`:438-463`）；声明「有此能力」必须同时提供对应 op（cfg80211）；一个检查失败即停（target、cfg80211 `wiphy_register`）。
- **强制手段**：运行期 `WARN_ON` 加返回错误码；KUnit 针对 `wiphy_register` 的检查未确认。
- **典型实现者**：见普查表。
- **复现计数**：`rg -l "target_register_template" drivers | wc -l` = 13 个调用方（含 6 个 target 内的 fabric：iscsi、loopback、sbp、tcm_remote、tcm_fc，加 configfs 本身 2 处）；`rg -c "WARN_ON\(ops->" net/wireless/core.c` 单独计未做；表中的数字来自阅读。
- **7.0 现状**：cfg80211 接口组合检查已支持多无线电（`wiphy->radio[]` 子组合，`core.c:711-723`）。
- **业务类比**：插件、渠道、租户配置的「启动期合法性检查」：把「必填回调」「能力蕴含」「互斥」写成声明，在注册时报告所有问题，而不是上线后在第一个请求上崩。填补「尽量在构建期报错」。
- **与其它形状的关系**：是 21.1 表的必填校验；与 21.19 的「默认填充」配对。
- **置信度**：高。

### 21.8 两阶段对象创建（Two-Phase Object Creation）

- **本质**：创建对象分成「预留并分配但不可见」与「发布」两步；所有可能失败的初始化都放在第一步之后、第二步之前；失败走专门的 abort，成功走 commit/finalize，从而对象一旦被别的线程看到就不会再被回滚。
- **内核里解决的问题**：用户态通过 ID 引用内核对象。若先发布再初始化，另一个线程可以抢先查到半成品；若发布后再失败，因为别人可能已持有引用，无法可靠销毁。
- **骨架**：
  - iommufd：`_iommufd_object_alloc` `drivers/iommu/iommufd/main.c:34-63` 在 xarray 里 `xa_alloc(..., XA_ZERO_ENTRY, ...)` 只预留 ID 而不发布指针（注释 `:50-55`：「一旦指针发布在 xarray 里并对其它线程可见，就无法可靠销毁，所以调用者必须在 finalize 之前完成所有可能出错的操作」）；`iommufd_object_finalize` `:102-113` 把指针存入，`WARN_ON(old != XA_ZERO_ENTRY)`；`iommufd_object_abort` `:116-131` 去掉占位；`iommufd_object_abort_and_destroy` 用于「已初始化完整但未 finalize」的情形（`:136-163`）。ioctl 分发处统一收尾：有 `ucmd.new_obj` 则失败 abort、成功 finalize（`:536-540`），所以 ioctl 处理函数自己不必调 finalize。
  - uverbs：`rdma_alloc_begin_uobject` `drivers/infiniband/core/rdma_core.c:501`；`alloc_commit_idr_uobject` `:587`、`alloc_commit_fd_uobject` `:624`；`rdma_alloc_commit_uobject` `:651`；`rdma_alloc_abort_uobject` `:705`。头文件注释列出了所有合法序列（成功流、三种失败流）`include/rdma/uverbs_types.h:26-48`。
  - 在 ioctl 框架里，对象的收尾由属性表驱动：`bundle_destroy` 遍历 `uobj_finalize` 位图，按 `commit` 参数调用 `uverbs_finalize_object`（`uverbs_ioctl.c:522`），所以「创建对象」只是一个 `UVERBS_ACCESS_NEW` 属性（`uverbs_std_types_cq.c:222-225`）。
- **槽位**：`struct iommufd_object_ops { file_offset, pre_destroy, destroy, abort }`（`main.c:25-30`），按对象类型一行 `[IOMMUFD_OBJ_X] = {...}`（`main.c:693-745`，10 行加 selftest）；uverbs 的 `uverbs_obj_type_class` 里的 `alloc_begin/alloc_commit/alloc_abort/lookup_get/lookup_put/destroy_hw/remove_handle`（`uverbs_types.h:49-80` 左右）。
- **不变式**：
  1. 「对象一旦 finalize 就不能被可靠销毁」：因此所有会失败的操作必须在 finalize 之前（`main.c:50-55`、`:97-100`）。
  2. 有 `abort` 钩子的对象类型不能走 `_alloc_ucmd`（会重复调用 abort），用 `WARN_ON(iommufd_object_ops[type].abort)` 防止（`main.c:82`）。
  3. 调用者在 commit/abort 返回前必须持有 ufile 引用（`uverbs_types.h:46-47`）。
  4. 销毁流程另有对称的两阶段：先 `remove_commit`/`pre_destroy`，再 `destroy`（`iommufd` 的 `pre_destroy` 钩子，`main.c:189-190`）。
- **强制手段**：`WARN_ON`（xarray 占位值检查 `:112`、`:124`、`:82`）；头文件里的合法序列表（文档）；没有静态检查。
- **典型实现者**：`drivers/iommu/iommufd/main.c:34`；`drivers/infiniband/core/rdma_core.c:501`。
- **复现计数**：`rg -c "iommufd_object_alloc|_iommufd_object_alloc_ucmd" drivers/iommu/iommufd/` 得 device.c 2、hw_pagetable.c 3、iommufd_private.h 10（宏与声明）、main.c 5、eventq.c 2、ioas.c 1、viommu.c 3、selftest.c 1，真实调用点约 12 处；uverbs 的 `UVERBS_ACCESS_NEW` 方法数请见 21.9。抽查 `iommufd_ioas_alloc_ioctl`（`ioas.c`）确认只创建对象并设 `ucmd->new_obj`，不自己 finalize。本区外已知的同类：devres 与 `device_add` 的两阶段（`device_initialize`/`device_add`，属其它分区）。
- **7.0 现状**：iommufd 的 `_ucmd` 变体与 `abort` 钩子是较新的补充；`vdevice`、`veventq` 等新对象类型沿用。
- **业务类比**：「创建订单」：先分配订单号并占位，校验库存、风控、扣减都成功后再发布订单可见；失败则回收占位。引擎在处理函数返回后统一 commit/abort，业务函数不写收尾。这正是已有三个形状里「不可回滚的副作用放到提交之后」的对象化版本，并填补「对象生命周期」。
- **与其它形状的关系**：与 21.9 的 `UVERBS_ACCESS_NEW` 属性绑定；与 21.1 的 `IOCTL_OP` 同在 ioctl 分发里。
- **置信度**：高。

### 21.9 声明式方法与属性规格（Declarative Method/Attribute Spec）

- **本质**：用宏把「一个方法有哪些属性、每个属性是什么类型、多大、必选或可选、对对象是新建/读/写/销毁」写成一份静态数据；core 在启动时把它们装进一棵 radix tree 并校验，运行时按它解析、校验用户参数、分发、收尾。
- **骨架**：
  - 装载与合并：`uapi_merge_method`（`drivers/infiniband/core/uverbs_uapi.c:97`）、`uapi_finalize_ioctl_method`（`:352`）、`uapi_finalize`（`:415-465`）；驱动能力用 `UAPI_DEF_METHOD_NEEDS_FN(fn)`（`include/rdma/uverbs_ioctl.h:406`）把「此方法是否存在」绑定到 `ib_device_ops` 里某个回调的非空，因此驱动没实现的 op 对应的 uapi 方法自动不存在（`uapi_disable_elm`，`:223`）。
  - 运行：`ib_uverbs_run_method` `drivers/infiniband/core/uverbs_ioctl.c:428-507`：逐个 `uverbs_set_attr`（`:394-426`）；检查必选属性位图是 present 的超集（`:458-462`，`bitmap_subset` 失败返回 `-EINVAL`）；填充 udata；若有「销毁属性」则先 `uobj_destroy`（`:473`）再调 handler；最后 `bundle_destroy` 按 commit 与否统一收尾。
- **槽位**：
  ```c
  DECLARE_UVERBS_NAMED_METHOD(
  	UVERBS_METHOD_CQ_CREATE,
  	UVERBS_ATTR_IDR(UVERBS_ATTR_CREATE_CQ_HANDLE, UVERBS_OBJECT_CQ,
  			UVERBS_ACCESS_NEW, UA_MANDATORY),
  	UVERBS_ATTR_PTR_IN(UVERBS_ATTR_CREATE_CQ_CQE, UVERBS_ATTR_TYPE(u32),
  			   UA_MANDATORY),
  	UVERBS_ATTR_FD(UVERBS_ATTR_CREATE_CQ_COMP_CHANNEL, UVERBS_OBJECT_COMP_CHANNEL,
  		       UVERBS_ACCESS_READ, UA_OPTIONAL),
  	UVERBS_ATTR_FLAGS_IN(UVERBS_ATTR_CREATE_CQ_FLAGS,
  			     enum ib_uverbs_ex_create_cq_flags),
  	...
  ```
  （`drivers/infiniband/core/uverbs_std_types_cq.c:220-242`，已省略号截断）。属性种类有 `IDR`、`FD`、`PTR_IN`、`PTR_OUT`、`ENUM_IN`、`CONST_IN`、`FLAGS_IN`、`IDRS_ARR`、`UHW`（`uverbs_ioctl.h:450-583`）；方法、对象的声明宏在 `include/rdma/uverbs_named_ioctl.h:25-71`（`DECLARE_UVERBS_NAMED_METHOD`、`DECLARE_UVERBS_NAMED_METHOD_DESTROY`、`DECLARE_UVERBS_NAMED_OBJECT`、`DECLARE_UVERBS_GLOBAL_METHODS`）。对象声明末尾配一个 `UAPI_DEF_CHAIN_OBJ_TREE_NAMED(..., UAPI_DEF_OBJ_NEEDS_FN(destroy_cq))`（`uverbs_std_types_cq.c:294-297`）。
- **不变式**：
  1. 属性是「必选 / 可选」二分；用户态声明「此属性对我是必选」而内核不认识 => `-EPROTONOSUPPORT`（`uverbs_ioctl.c:405-410`）；用户态传的是内核不认识的可选属性 => 静默忽略（`:412`）。这是接口前向兼容机制（见 21.15）。
  2. 重复属性 => `-EINVAL`（`:415-417`）。
  3. `-EPROTONOSUPPORT` 只能由框架返回，handler 返回它会被改写为 `-EINVAL` 并 WARN（`:498-504`）。
  4. 销毁方法用专门宏 `DECLARE_UVERBS_NAMED_METHOD_DESTROY`，只能带一个句柄属性并用默认 handler（`uverbs_named_ioctl.h:39-47`）。
  5. 方法与对象 ID 的编码有范围：core 20 个对象、22 个方法，驱动的占剩下的（`uverbs_ioctl.h:~120-155`），超范围得到 `UVERBS_API_KEY_ERR`。
- **强制手段**：类型（`UVERBS_ATTR_TYPE(type)` 以 `sizeof` 推大小，`UVERBS_ATTR_STRUCT` 带 last 成员）、`BUILD_BUG_ON_ZERO`（`UAPI_DEF_METHOD_NEEDS_FN` 里的 `sizeof_field != sizeof(void *)` 检查）、装载期 `WARN_ON/-EINVAL`（`uverbs_uapi.c` 内 24 处）、运行期位图校验。
- **典型实现者**：`drivers/infiniband/core/uverbs_std_types_cq.c:220`；`uverbs_std_types_mr.c`（6 个方法）；`uverbs_std_types_dm.c`、`dmah.c`。
- **复现计数**：`rg -c "^DECLARE_UVERBS_NAMED_METHOD\(" drivers/infiniband` 合计 55 个，分布 19 个文件；`rg -c "WARN_ON|return -EINVAL" drivers/infiniband/core/uverbs_uapi.c` = 24。与它「同构」的本区独立实例：iommufd 的 `IOCTL_OP`（只声明大小，不声明属性）、nfsd 的 `op_flags`（声明行为）、nl80211 的 `policy`（`.policy = nl80211_policy`，只声明属性类型）。属性级声明的完整度：uverbs > nl80211 policy > iommufd > nfsd。
- **7.0 现状**：新增方法/对象走 named ioctl 宏；`write()` 老接口仍在表里作为 `IS_WRITE` 特殊方法（`uverbs_ioctl.h:~44`），说明新老接口共存于同一棵树。
- **业务类比**：「接口契约即数据」：每个 API 方法一份声明（入参名、类型、大小上限、必填、引用的对象及访问模式），框架做解析、校验、加载对象、收尾；接口演进靠「必选标志」协商。直接填补「对外接口的版本演进」空白。
- **与其它形状的关系**：21.1 的最细粒度变体；与 21.8 的对象生命周期、21.6 的前置声明合并成一个声明（属性的 access 即前置）。
- **置信度**：高。

### 21.10 路径由 core 规划，实现者只写相邻的弧（Planned Path, Adjacent Arcs）

- **本质**：状态机的「地图」由 core 持有，实现者只需实现「从状态 A 单步迁移到相邻状态 B」；用户请求「从 A 到 Z」时由 core 查二维表求下一跳，循环调用实现者直到到达。
- **内核里解决的问题**：设备迁移状态（RUNNING、STOP、STOP_COPY、RESUMING、PRE_COPY、P2P 变体共 8 态）两两之间有 56 条路径，逐驱动实现不现实也不一致。core 统一规划，驱动只实现 4 到 14 条弧。
- **骨架**：
  - `vfio_mig_get_next_state` `drivers/vfio/vfio_main.c:650-857`：函数头注释精确列出「驱动必须实现的弧」（只有 STOP/RUNNING/STOP_COPY/RESUMING 时 6 条，再加 P2P、precopy 的可选弧），以及「组合迁移会经过的中间态」二十余条路径，和「被禁止的迁移」两条（`:733-735`）；`vfio_from_fsm_table[8][8]` 二维下一跳表（`:737-`）；`state_flags_table` 声明每个状态需要设备具备哪些 migration 能力（`:820-832`）；输入校验两次（当前态、目标态必须是设备支持的，`:835-843`）；取下一跳后若下一跳不被支持则继续跳（`:850-855`）。
  - 驱动循环（`drivers/vfio/pci/mlx5/main.c:1224-1237`）：
    ```c
    while (new_state != mvdev->mig_state) {
    	ret = vfio_mig_get_next_state(vdev, mvdev->mig_state, new_state, &next_state);
    	if (ret) { res = ERR_PTR(ret); break; }
    	res = mlx5vf_pci_step_device_state_locked(mvdev, next_state);
    	if (IS_ERR(res)) break;
    	mvdev->mig_state = next_state;
    	...
    ```
    其中 `step` 函数对「不是上述弧」的输入 `WARN_ON(true)`（`mlx5/main.c:1188-1191`）。
  - 变体：mac80211 的站点状态阶梯 `_sta_info_move_state` `net/mac80211/sta_info.c:1351-1487`：状态是有序枚举（`include/net/mac80211.h:2365-2371` 注释 "These need to be ordered correctly!"），迁移前先用 switch 检查「只能从相邻状态来」（`:1362-1387`），状态上升时在改状态变量**前**通知驱动（驱动可以失败并中止迁移，`:1401-1407`）；状态下降时则先完成所有内部变更、**后**通知驱动，且驱动不允许失败（`:1470-1476`，失败只 `WARN_ONCE`），所以注释要求先做完所有准备工作再通知（`:1393-1399`）。公开入口 `sta_info_move_state` `:1489`。
  - 变体：FPGA manager 的分段操作模板：core 按固定的 `parse_header → write_init → write → write_complete` 顺序调用，驱动只实现这些钩子，core 在每段前后写 `mgr->state` 枚举并有对应的 `_ERR` 状态（`include/linux/fpga/fpga-mgr.h:35-58`，`drivers/fpga/fpga-mgr.c:157-286`、`:372-447`）。
- **槽位**：VFIO：`struct vfio_migration_ops` 里的 `migration_set_state` 与「step 函数」；mac80211：`ieee80211_ops.sta_state(hw, vif, sta, old, new)`（`include/net/mac80211.h:4674-4675` 附近）；FPGA：`struct fpga_manager_ops` 的钩子（`fpga-mgr.h:170-187`）。
- **不变式**：
  1. 驱动**只**实现表里允许的弧；其它输入属于 core 的 bug（`WARN_ON`）。
  2. 失败的弧必须保持设备在原状态（VFIO 注释；mac80211 的「上升可失败，下降不可失败」是同一原则的不对称版本）。
  3. 状态枚举的**数值顺序**有语义（mac80211、btrfs、fpga 的 `_ERR` 紧跟正常态）。
  4. 驱动可以只声明一部分能力（`migration_flags`），core 在表里自动跳过不支持的态：「Arcs touching optional and unsupported states are skipped over」`vfio_main.c:846-849`。
- **强制手段**：表本身（编译期固定大小）；`WARN_ON`；uAPI 文档把弧写成规范（`include/uapi/linux/vfio.h:1099-1230`）；没有机器检查「驱动实现了表所要求的全部弧」。
- **典型实现者**：VFIO 驱动 6 个：mlx5、hisi_acc、pds、virtio、qat、xe（`rg -l "vfio_mig_get_next_state" drivers` 去掉 vfio_main.c）；mac80211 的 sta 阶梯；`fpga-mgr.c`。
- **复现计数**：VFIO 驱动数 = 6（`rg -l ... | wc -l` 得 7，含 core）；mac80211 `sta_info_move_state` 调用方多处（`sta_info.c:488` 等）；FPGA 驱动多个（`drivers/fpga` 下 `fpga_mgr_register` 调用方未逐个统计）。
- **7.0 现状**：VFIO 增加了 precopy、P2P 两个可选能力，表里用「能力位 + 自动跳过」吸收，没有拆成多张表。
- **业务类比**：长事务的多步状态迁移：「订单从已支付直接到已关闭」由引擎规划出中间步骤（冻结、释放库存、退款），业务实现者只写每个相邻状态对的动作；声明哪些状态是可选能力，引擎自动跳过。这里与已有 statemachine 形状的差别是：statemachine 要求使用者画出每条边；这个形状要求使用者只画「相邻边」，其余由规划器生成。
- **与其它形状的关系**：状态机的第三种编码（显式二维表）；与 21.2（函数指针）、21.14（枚举加矩阵）并列。
- **置信度**：高。

### 21.11 试探链加不可回头点（Probe Chain with Point of No Return）

- **本质**：按序遍历已注册的处理者，每个处理者用约定的返回值（`-ENOEXEC`）表示「不是我」；一旦某个处理者越过「提交点」，之后的任何失败都不能回退，只能杀掉当前进程。
- **骨架**：`search_binary_handler` `fs/exec.c:1645-1676`：`prepare_binprm`、`security_bprm_check`，然后遍历 `formats` 链表：`try_module_get`，释放锁，调 `fmt->load_binary(bprm)`，重新加锁，`if (bprm->point_of_no_return || retval != -ENOEXEC) return retval;`（`:1668-1671`）。外层 `exec_binprm` 允许解释器链重写（`#!` 或 binfmt_misc 把 `bprm->interpreter` 设置好后回到循环重新搜索），深度限制 `depth > 5` 返回 `-ELOOP`（`:1678-1700` 附近；注释写 "4 levels"，代码是 `> 5`，二者不一致，不影响结论）。不可回头点：`begin_new_exec` 把 `bprm->point_of_no_return = true`（`fs/exec.c:1112`），其注释明确「调用它就是不可回头点，之后的失败用户态看不到，因为进程已在致命信号路径上，或会被 SEGV」（`:1085-1090`）。最终保障：`if (bprm->point_of_no_return && !fatal_signal_pending(current)) force_fatal_sig(SIGSEGV);`（`:1768-1769`）。
- **槽位**：`struct linux_binfmt { lh, module, load_binary, core_dump, min_coredump }`（`include/linux/binfmts.h:89-97`）。`load_elf_binary`（`fs/binfmt_elf.c:833`）在文件头检查阶段所有失败都 `return -ENOEXEC`（`:746-820` 共 9 处），通过后才调用 `begin_new_exec`（`:1011`）；`load_script`（`fs/binfmt_script.c:34`）永不 `begin_new_exec`，只是设置 `bprm->interpreter = file`（`:136`）并返回成功，让外层循环重新试探。
- **不变式**：
  1. `-ENOEXEC` 专属于「不是我」，不能用于其它错误；越过 `begin_new_exec` 后再返回 `-ENOEXEC` 也不会继续试探（由 `point_of_no_return` 判断）。
  2. 处理者必须先完全验证再提交（前半「纯检查，无副作用」，后半「破坏性」）。
  3. 解释器重写的深度受限。
  4. 注册顺序有语义：`insert_binfmt`（放链表头，binfmt_misc 用）与 `register_binfmt`（放尾）`fs/exec.c:91-99`。
- **强制手段**：约定加 `point_of_no_return` 的运行期位；没有静态检查「`begin_new_exec` 之前不得有副作用」。
- **典型实现者**：`fs/binfmt_elf.c:833`、`fs/binfmt_script.c:34`、`fs/binfmt_misc.c:203`。
- **复现计数**：`rg -n "register_binfmt\(|insert_binfmt\(" fs -g '*.c'` 得注册者 5 个（elf、elf_fdpic、flat、misc、script）；`begin_new_exec` 调用方 3 个（elf:1011、flat:509、fdpic:341）。本区内同类的「试探链」（不含不可回头点）还有：
  - ACPI `acpi_scan_attach_handler`（`drivers/acpi/scan.c:2308-2334`）：对设备每个 HID 遍历 handler 链表，`attach` 返回 `>0` 表示接管（停止），`0` 表示不是我（继续），`<0` 表示出错（停止）；注册点 20 处（`rg -c "acpi_scan_add_handler(_with_hotplug)?\(" drivers -g '*.c'` 合计 20）。
  - Hyper-V vmbus 版本协商（`drivers/hv/connection.c:287-299`）：`vmbus_versions[]` 从新到旧共 9 项（`:53-62`），`max_version` 模块参数可限制上限，`-ETIMEDOUT` 直接放弃，连接成功则 break，表尽头 `-EDOM`。
  - spi-nor 的 flash 识别（`drivers/mtd/spi-nor/core.c:1963-2012`）：先按 JEDEC ID 逐厂商逐型号匹配，匹配不到再退到「SFDP 签名」的通用型号，仍然没有才 `-ENODEV`。
- **7.0 现状**：vmbus 版本表已经去掉 WIN7、WS2008（注释 `connection.c:50-51`）。
- **业务类比**：「按序尝试多个处理者」：多个解析器/渠道适配器/规则集，约定返回「不适用」才继续；一旦某个处理者已经对外产生副作用（扣款、发消息），引擎标记为提交点，之后只能走补偿而不能继续试探。填补「跨步骤的补偿回滚」。
- **与其它形状的关系**：与已有「责任链」形状相近，区别是责任链是「每个都执行」，这里是「第一个认领者终结」，并且多了不可回头点语义。
- **置信度**：高（4 个独立子系统，不可回头点只有 binfmt 有）。

### 21.12 读入即校验（Validate-On-Read, Validator Bound To Data Type）

- **本质**：把「这类数据长什么样才算合法」的校验器绑定到数据缓冲上；所有从磁盘读入或向磁盘写出的路径必经 I/O 完成处，由 core 自动调用，所以代码其余部分可以假设拿到的结构是合法的。
- **骨架**：
  - XFS：`struct xfs_buf_ops { name, magic[2], verify_read, verify_write, verify_struct }`（`fs/xfs/xfs_buf.h:139-148`）。读：`__xfs_buf_ioend` 里 `if (!bp->b_error && bp->b_ops) bp->b_ops->verify_read(bp);`（`fs/xfs/xfs_buf.c:1173-1174`）；缓存命中的缓冲区换了 ops 时 `xfs_buf_reverify`（`:664-678`）；写：`xfs_buf_verify_write`（`:1391-1410`）在提交 I/O 前调用，校验失败则 `xfs_force_shutdown(SHUTDOWN_CORRUPT_INCORE)`（`:1459-1461`）；没有 ops 的写会警告（`:1402-1408`）。
  - Btrfs：`btrfs_validate_extent_buffer` `fs/btrfs/disk-io.c:354-447` 做 csum、owner、再按 level 调 `btrfs_check_node`（`:447`）或 `btrfs_check_leaf`（`:444`）；写前 `:288-293` 同样做。叶子检查 `__btrfs_check_leaf` `fs/btrfs/tree-checker.c:2018`，对每个 item 调 `check_leaf_item`（`:1951-2016`），它**用 switch 按 key 类型分派到 14 类专门检查函数**（`EXTENT_DATA`、`EXTENT_CSUM`、`DIR_ITEM`、`INODE_REF`、`BLOCK_GROUP_ITEM`、`CHUNK_ITEM`、`DEV_ITEM`、`ROOT_ITEM` 等）。模块头注释：「检查每一个可能的成员，让其它代码不需要再检查」（`tree-checker.c:10-12`）。
  - cfg80211 的 regdb：`valid_regdb` `net/wireless/reg.c:814-835` 先验证 PKCS#7 签名（`regdb_has_valid_signature` `:776-804`，固件 `regulatory.db.p7s`，`:774`），再逐国家 `valid_country`（`:708`）、逐规则 `valid_rule`（`:683`）；规则读入后再经 `is_valid_rd`（`:1253`）和 `is_valid_reg_rule`（`:1233`）。
- **槽位**：XFS 每种元数据类型一个 `xfs_buf_ops` 实例，例如 `xfs_agf_buf_ops`（`fs/xfs/libxfs/xfs_alloc.c:3353-3359`）：
  ```c
  const struct xfs_buf_ops xfs_agf_buf_ops = {
  	.name = "xfs_agf",
  	.magic = { cpu_to_be32(XFS_AGF_MAGIC), cpu_to_be32(XFS_AGF_MAGIC) },
  	.verify_read = xfs_agf_read_verify,
  	.verify_write = xfs_agf_write_verify,
  	.verify_struct = xfs_agf_verify,
  };
  ```
  Btrfs 的槽位是 `check_xxx_item` 函数与 `case` 分支。
- **不变式**：
  1. 读校验与写校验成对；`verify_struct` 是「纯结构检查」，可被读校验、写校验、scrub 复用（XFS 的三个函数分工：read_verify 负责校验和加 verify_struct，write_verify 负责 verify_struct 并更新校验和）。
  2. 所有读取必须带 ops 参数（`xfs_buf_read(…, ops)` 的签名强制，`xfs_buf.c:666`、`:688`、`:763`、`:804`）；漏传的写会被警告。
  3. 校验失败的统一出口：`-EFSCORRUPTED/-EUCLEAN`，写校验失败直接 shutdown，防止把坏数据写回。
  4. Btrfs 的检查错误统一用带位置的报告函数（`generic_err`、`file_extent_err`、`dir_item_err`……`tree-checker.c:54`、`:80`、`:141`），错误信息含 key 与 slot；`rg -c "generic_err|dir_item_err|block_group_err|file_extent_err|chunk_err|check_err" fs/btrfs/tree-checker.c` = 105 处调用。
- **强制手段**：函数签名（读接口必须带 ops）；运行期 `ASSERT`/`WARN`；故障注入（`ALLOW_ERROR_INJECTION(btrfs_check_leaf, ERRNO)`，`tree-checker.c:2177`）；Btrfs 的「新增 item 类型必须在 check_leaf_item 里加 case」没有机器强制（key 类型不在 switch 里直接放行，`:2007-2015`），这是 switch 编码的缺陷。
- **典型实现者**：XFS `xfs_agf_buf_ops`（`xfs_alloc.c:3353`）、`xfs_inode_buf_ops`（`xfs_inode_buf.c`）；Btrfs `check_dir_item`；cfg80211 `valid_regdb`。
- **复现计数**：`rg "^const struct xfs_buf_ops [a-z_0-9]+ = \{" fs/xfs | wc -l` = 31（非 static），含 static 共 36；btrfs 14 个 case 分支（目测自 `check_leaf_item`，已核对 `:1951-2016`）。抽查：`xfs_agf_buf_ops`、`xfs_dquot_buf_ops`（`xfs_dquot_buf.c`，2 个实例）、`rcbag_btree`（`fs/xfs/scrub/rcbag_btree.c`，scrub 自己的 btree 也用这套）均符合模板。
- **7.0 现状**：scrub 目录里也有自己的 `xfs_buf_ops`（`dabtree.c`、`rcbag_btree.c`），说明校验器模式被推广到了在线检查器的临时数据结构上。
- **业务类比**：「入库校验」：对从外部（数据库、消息、第三方）读入的每种数据类型绑定一个校验器，由数据访问层强制调用，出库前再验一次。业务代码假设拿到的都是合法的。填补「读入即校验」（原 README 列的空白中没有，但与「尽量构建期报错」同构）。
- **与其它形状的关系**：Btrfs 用 switch，XFS 用「绑定在对象上的 ops」，这是同一形状的两种编码。XFS 的更强：类型决定校验器，不存在「忘记加 case」。
- **置信度**：高。

### 21.13 意图日志的可重放延迟操作（Intent-Logged Replayable Deferred Work）

- **本质**：把需要跨多个事务完成的更新拆成「先在日志里记一条意图（我要做 X）-> 做一部分 -> 记一条完成（X 已做）」；崩溃后日志恢复读到「有意图没完成」就重做。每种可延迟的操作类型是一行 ops 表。
- **骨架**：`xfs_defer_finish_noroll` 的流程见头注释 `fs/xfs/libxfs/xfs_defer.c:33-128`（sort、create_intent、roll、create_done、finish_item；`-EAGAIN` 请求新事务，并要求 done 与新 intent 在同一事务中以保证原子性）。`xfs_defer_add(tp, list, ops)` `:843-860` 直接接受 ops 指针，找到同类型的最后一个 pending 项或新建（`xfs_defer_can_append`、`xfs_defer_alloc`）。恢复侧：`xlog_recover_item_ops[]` 按日志项类型线性查表 `fs/xfs/xfs_log_recover.c:1803-1838`（23 项），找不到则 `xfs_warn("unrecognized type of log operation")` 加 `ASSERT(0)`（`:1910-1914`）。
- **槽位**：`struct xfs_defer_op_type`（`fs/xfs/libxfs/xfs_defer.h:49-67`）9 个槽加 1 个 `max_items`：
  ```c
  struct xfs_defer_op_type {
  	const char		*name;
  	unsigned int		max_items;
  	struct xfs_log_item *(*create_intent)(...);
  	void (*abort_intent)(struct xfs_log_item *intent);
  	struct xfs_log_item *(*create_done)(...);
  	int (*finish_item)(...);
  	void (*finish_cleanup)(...);
  	void (*cancel_item)(struct list_head *item);
  	int (*recover_work)(struct xfs_defer_pending *dfp, struct list_head *capture_list);
  	struct xfs_log_item *(*relog_intent)(...);
  };
  ```
  实例 `xfs_extent_free_defer_type`（`fs/xfs/xfs_extfree_item.c:728-738`）；恢复项 `struct xlog_recover_item_ops { item_type, reorder, ra_pass2, commit_pass1, commit_pass2 }`（`fs/xfs/libxfs/xfs_log_recover.h:24-61`）。
- **不变式**：
  1. 每个 defer 类型必须能说清「intent 与 done 的配对」，并提供 `recover_work`（崩溃后把 intent 重放）与 `cancel_item`（事务中止时清理）。
  2. `finish_item` 必须**幂等或可续做**：返回 `-EAGAIN` 前要更新工作项反映剩余工作并重置 done 的计数（`xfs_defer.c:97-125` 注释）。
  3. 同一个事务里 done 与「继续的 intent」必须一起提交。
  4. 7.0 里已**没有**旧版的 `XFS_DEFER_OPS_TYPE_*` 枚举加注册表；类型就是「指向 ops 的指针」，由调用方传入，因此不需要「注册」，漏填槽位的后果见强制手段。
- **强制手段**：`xfs_defer_add` 里 `ASSERT(ops->finish_item)`（`:849-851`，仅调试构建）；`ASSERT(tp->t_flags & XFS_TRANS_PERM_LOG_RES)`（`:847`）；日志恢复的 fstests 覆盖（崩溃注入）；没有编译期检查其他槽位非空。
- **典型实现者**：`xfs_bmap_update_defer_type`（`xfs_bmap_item.c:593`）、`xfs_refcount_update_defer_type`（`xfs_refcount_item.c:590`）、`xfs_attr_defer_type`（`xfs_attr_item.c:934`）、`xfs_exchmaps_defer_type`（`xfs_exchmaps_item.c:510`）。
- **复现计数**：`rg "const struct xfs_defer_op_type [a-z_]+ = " fs/xfs -g '*.c'` 得 14 行，去掉 `#ifdef` 双份定义（rtrmap、rtrefcount、rtextent_free 各出现 2 次）后为 11 个类型（含 `xfs_barrier_defer_type`）；`rg -c "xfs_defer_add\(" fs/xfs -g '*.c'` 的直接调用点只有 7 处，其余经包装；日志恢复项 23 个。抽查三个类型均含 `create_intent/finish_item/cancel_item`；barrier 类型只填最小集（`xfs_defer.c:231-238`），说明槽位并不全部必填。本区之外的「意图日志」同形：ext4 的 jbd2、btrfs 的 log tree（未读，属其它分区）。
- **7.0 现状**：新增 `xfs_exchmaps`（文件范围交换）、`rtextent_free`、`rtrmap`、`rtrefcount` 等 rt 组类型；每次新增特性都表现为「加一个 `xfs_defer_op_type` 加一个 `xlog_recover_item_ops`」。
- **业务类比**：「Saga/补偿/事务外盒」：多步业务更新（下单-扣库存-扣款-发券），先持久化意图，做完一步记一步，崩溃后按类型表重放或补偿。每种步骤类型一行：创建意图、完成、重放、取消。直接填补「跨步骤的补偿回滚」。迁移性「中高」：需要持久化的意图日志与幂等重放，业务系统能做但代价不小。
- **与其它形状的关系**：是 21.1 表的变体（行里是 9 个生命周期钩子）；日志恢复项的 `item_type -> ops` 分发是按 key 选择实现的注册表。
- **置信度**：高。

### 21.14 有序阶段加「阶段-准入」矩阵

- **本质**：对象生命周期用单向递增的阶段枚举表示，「等待」统一写成 `等到 state >= X`；每个阶段额外声明「在这个阶段，哪几类新加入者必须等待」，用一张以阶段为下标的位掩码表。
- **骨架**：`enum btrfs_trans_state`（`fs/btrfs/transaction.h:36-43`）：`RUNNING -> COMMIT_PREP -> COMMIT_START -> COMMIT_DOING -> UNBLOCKED -> SUPER_COMMITTED -> COMPLETED`；`btrfs_blocked_trans_types[TRANS_STATE_MAX]`（`fs/btrfs/transaction.c:116-140`）为每个阶段列出被阻塞的加入类型（`__TRANS_START`、`__TRANS_ATTACH`、`__TRANS_JOIN`、`__TRANS_JOIN_NOLOCK`、`__TRANS_JOIN_NOSTART`），并在加入时查表（`:290`、`:530`）；`wait_for_commit(commit, min_state)`（`:901-925`）核心是 `wait_event(commit->commit_wait, commit->state >= min_state)`；调用点 `wait_for_commit(cur_trans, want_state)`（`:2305`）。文件内有一张完整的 ASCII 阶段图，写明每一阶段做什么、哪些加入者被允许、转移条件（`transaction.c:53-114`）。
- **槽位**：阶段推进的代码（`btrfs_commit_transaction` 内按序赋值 `cur_trans->state`，约 48 处 `TRANS_STATE_` 引用，`rg -c "TRANS_STATE_" fs/btrfs/transaction.c` = 48）；`blocked_trans_types` 的一行；每个等待点选 `min_state`。
- **不变式**：
  1. 状态只增不减；「等待阶段」只用 `>=`。
  2. 阶段准入矩阵是单调的：越往后阻塞的类型越多（`:116-140`），表里可以直接检视。
  3. 等待点与 lockdep 配合：`btrfs_might_wait_for_state(fs_info, BTRFS_LOCKDEP_TRANS_xxx)`（`:912-913`）与 `btrfs_trans_state_lockdep_acquire/release`（`transaction.c:2231`、`:2427-2429`，定义 `fs/btrfs/locking.h:151-154`）把「等待某阶段」建模成一把虚拟锁，由 lockdep 检出等待环。
  4. 目前只允许两种等待目标：COMPLETED 或 SUPER_COMMITTED（`:909-910` 注释；`btrfs_might_wait_for_state` 在 `:912-913`）。
- **强制手段**：lockdep（虚拟锁）、`TRANS_ABORTED` 检查、阶段图注释；无编译期手段。
- **典型实现者**：`fs/btrfs/transaction.c`。
- **复现计数**：btrfs 内 1 个完整实例；本区内同类的有序阶段（无准入矩阵）：FPGA 的 `enum fpga_mgr_states`（含每段 `_ERR`，`fpga-mgr.h:35-58`）、RDMA CM 的 `enum rdma_cm_state`（13 态，`cma_priv.h:39-53`）、Xen 的 `enum xenbus_state`（9 态，`include/xen/interface/io/xenbus.h:17-39`）。
- **7.0 现状**：lockdep 注解是较新的补充。
- **业务类比**：批处理或结算批次的阶段：`OPEN -> CLOSING -> CLOSED -> SETTLED`，每阶段声明「新入账是否允许、是否并入下一批次」；其他任务等待「批次至少到某阶段」。
- **与其它形状的关系**：状态机编码的第四种（枚举加位掩码矩阵）；与 21.10 区别：这里的阶段由持有者线性推进，没有路径规划。
- **置信度**：中（准入矩阵只在 btrfs 一个子系统；有序阶段本身在本区至少 4 个）。

### 21.15 接口前向兼容规则（种子之外）

- **本质**：用户态接口的演进靠两个约定：「可扩展结构：内核接受比自己知道的更大的结构，只要多出的部分为零；也接受更小的结构，只要不小于最小大小」；「属性必选标志：用户态声明哪些属性不可忽略」。
- **证据**：
  - iommufd：`IOCTL_OP` 记录 `size`（当前结构大小）与 `min_size`（`offsetofend(_struct, _last)`，即「最后一个必需成员」，`main.c:447-455`）；分发处 `if (ucmd.user_size < op->min_size) return -EINVAL;`（`:525`）后用 `copy_struct_from_user(ucmd.cmd, op->size, ubuffer, user_size)`（`:529`）：用户结构较小则补零，较大则要求多出部分全零。
  - uverbs：`UVERBS_ATTR_F_MANDATORY`：内核不认识该属性且用户态声明必选 => `-EPROTONOSUPPORT`；不认识但可选 => 忽略（`uverbs_ioctl.c:405-412`）；框架保留该错误码只给「方法不被支持」。
  - nl80211：`.resv_start_op = NL80211_CMD_REMOVE_LINK_STA + 1`（`nl80211.c:19179`），在这条命令之后的新命令强制使用严格校验（genl 的 `GENL_DONT_VALIDATE_STRICT` 只在旧命令上出现，旧命令 `.validate = GENL_DONT_VALIDATE_STRICT | GENL_DONT_VALIDATE_DUMP`，共 106 处，`rg -c`）。
  - XFS scrub：`sm_flags & ~XFS_SCRUB_FLAGS_IN` 与 `sm_reserved[]` 必须为 0（`fs/xfs/scrub/scrub.c:500-506`）：保留位必须为零以便将来使用。
- **强制手段**：`copy_struct_from_user` 是统一的 helper；`BUILD_BUG_ON_ZERO` 保证缓冲区足够。
- **业务类比**：对外 API 的版本演进：旧客户端发更少字段，新客户端发更多；客户端对「必选扩展字段」做标记，服务端不认识就明确拒绝，而不是静默忽略。直接对应 README 中「对外接口的版本演进」空白。
- **复现**：4 个独立子系统（iommufd、uverbs、nl80211、xfs scrub）；置信度：中高（尚未逐个验证 `copy_struct_from_user` 在全内核的使用面）。

### 21.16 两阶段能力协商（_OSC）（种子之外）

- **本质**：操作系统声明「我支持这些」，固件回应「我同意授予这些」；协议分两步：先以 `OSC_QUERY_ENABLE` 询问，得到固件能接受的交集，再用交集正式提交，最终结果是双方的交集。
- **证据**：`acpi_osc_handshake` `drivers/acpi/bus.c:328-405`：第一次调用 `capbuf[OSC_QUERY_DWORD] = OSC_QUERY_ENABLE`（`:346`），做 `capbuf[i] &= retbuf[i]`（`:364-368`）清掉没被确认的位；若全为零则结束（`:372-375`）；第二次调用清 QUERY 位再评估（`:384`），再取交集（`:398-399`）；剩余错误只告警（`:401-405`）。能力位由调用者按组装的掩码传入（`acpi_bus_osc_negotiate_platform_control`，`:447-458`）。
- **不变式**：能力位只能被清除，不能增加；第二次评估「不期望失败」，因为位已是第一次的交集（`:376-383` 注释）。
- **业务类比**：与第三方系统/租户的能力协商（插件声明支持的功能，平台回应启用哪些）；交集语义使降级自然发生。
- **复现**：ACPI `_OSC` 本身有多处调用（platform、PCI、USB4 control）；本区另一个类似的协商：Hyper-V 版本协商（21.11），但那是「从新到旧试探」，不是交集。置信度：中低（只有 ACPI 一个子系统直接证实）。

### 21.17 分层覆盖的参数来源（spi-nor）（种子之外，对应种子 28 的核对）

- **本质**：设备参数由一条固定的「由低到高」的来源链依次覆盖：硬编码默认 -> 厂商/型号 `default_init` -> SFDP 自描述 -> `post_bfpt`/`post_sfdp` 修正 -> `late_init`；每一层只写自己知道的字段，后一层可以覆盖前一层。厂商级 fixup 与型号级 fixup 是两级钩子，厂商先、型号后。
- **证据**：来源链与顺序写在 `spi_nor_init_default_params` 的文档注释里（`drivers/mtd/spi-nor/core.c:3090-3116` 一带），实际组装在 `spi_nor_init_params`（`:3117-3149`）：`init_default_params`，然后 SFDP（或 `no_sfdp_init_params`、或旧路径），然后 `late_init_params`，最后 `WARN_ON(!is_power_of_2(page_size))`（`:3145`）。钩子结构 `struct spi_nor_fixups { default_init, post_bfpt, smpt_read_dummy, smpt_map_id, post_sfdp, late_init }`（`core.h:428-437`），挂在 `struct spi_nor_manufacturer.fixups` 与 `struct flash_info.fixups`（`core.h:575-580`）；调用点每次都「先厂商后型号」（如 `core.c:2522-2531`、`:2796-2801`、`:2949-2960`）。回退机制：`spi_nor_sfdp_init_params_deprecated` 在 SFDP 解析失败时用 memcpy 恢复旧参数（`:2985-2998`）。
- **复现**：`rg -c "spi_nor_fixups [a-z0-9_]+ = \{" drivers/mtd/spi-nor/ -g '*.c'` 合计 29 个 fixups 实例；7.0 的趋势是废弃旧路径（函数名带 `_deprecated`）、鼓励「SFDP 优先，不行才用 `SPI_NOR_SKIP_SFDP`」；`flash_info.name` 标注 "(obsolete) Do not set it for new additions"（`core.h:454-455`），说明「自描述优先、表项最小化」是明确的演进方向。
- **业务类比**：配置的来源优先级：平台默认 -> 租户模板 -> 实例自描述 -> 修正钩子 -> 运行期补全；每层声明只覆盖自己的字段。
- **与其它形状的关系**：与 21.11 的试探（先 ID 表、后 SFDP 签名回退）串联；与 21.7 的末尾合法性校验呼应。置信度：中（本区一个子系统，但内核别处类似：设备树 overlay、`quirks`；未读）。

### 21.18 单源 X-macro：一份声明同时生成枚举和数据表（种子之外）

- **本质**：用一个宏列表 `INTERNAL_FLAG_SELECTORS(__sel)`，通过重定义 `SELECTOR` 宏两次展开，分别生成枚举（下标名）和数据数组（值）；命令行只引用下标名，从而保证「名字与值一一对应、不会错位」。
- **证据**：`net/wireless/nl80211.c:17973-18035`（列表）、`:18037` 附近的 `enum nl80211_internal_flags_selector` 与 `static u32 nl80211_internal_flags[]` 两次展开（上面读到的 `#define SELECTOR(_, name, value) NL80211_IFL_SEL_##name,` 与 `[NL80211_IFL_SEL_##name] = value,`）；`pre_doit` 的越界检查 `:18056`。
- **本区另一个相近写法**：nfs4xdr 的 `PROC` 宏用命名约定派生函数名与长度常量（21.1）；uverbs 的 `UVERBS_METHOD(id)` 宏用 `##` 派生标识符（`uverbs_named_ioctl.h:14-21`）。
- **置信度**：中（技巧层面，是否升为形状取决于其它分区是否也大量使用）。

### 21.19 注册时复制加默认填充，以及「第一个非空者生效」的合并（种子之外）

- **本质**：注册函数不保存调用者的 ops 指针，而是复制一份并在副本上补默认实现；或者把多份 ops 逐字段合并，每个字段「第一个非空者生效」。
- **证据**：
  - target：`target_register_template` 分配新 `tfo`，`memcpy(tfo, fo, sizeof(*tfo))`（`target_core_configfs.c:486`），再 `target_set_default_ops(tfo)` 填 8 个默认（`:438-463`）。
  - RDMA：`ib_set_device_ops` `drivers/infiniband/core/device.c:2684-2711` 起，`SET_DEVICE_OP(ptr, name)` 宏展开为 `if (ops->name) if (!(ptr)->name) (ptr)->name = ops->name;`（`:2687-2693`），即只合并非空且不覆盖已有；共 132 处 `SET_DEVICE_OP`（`rg -c` 含宏定义本身），26 个驱动文件调用 `ib_set_device_ops`（`rg -l "ib_set_device_ops" drivers | wc -l` = 26）。这使得「通用实现 + 厂商实现」可分层：厂商先设置自己的，通用库补缺。
  - mac80211：模拟函数 `ieee80211_emulate_add_chanctx` 等被驱动选择性使用，`alloc_hw` 校验「要么全模拟要么全自己实现」（`main.c:813-830`）。
- **业务类比**：插件的默认实现补全；多层扩展（基础包、行业包、租户包）逐字段合并，先注册者优先。
- **置信度**：中。

## 种子假设核对

| 种子 | 结论 | 证据 | 说明 |
|---|---|---|---|
| 1 sunrpc `tk_action` 函数指针状态机，循环在 `__rpc_execute` | 证实 | `net/sunrpc/sched.c:909-947`，`net/sunrpc/clnt.c:1738-1756` | 19 个 `call_*` 状态函数；另有错误状态强制改 `rpc_exit_task`（`sched.c:930-934`）与回调优先（`:936-939`）。 |
| 2 `rpc_procinfo[]` 一行一个过程 | 证实 | `include/linux/sunrpc/clnt.h:124-133`；`fs/nfs/nfs3xdr.c:2440-2474` | 另有 `p_timer`、`p_statidx`；约 18 张表；NFSv4 的所有 compound 过程共用 `p_proc = NFSPROC4_COMPOUND`（`nfs4xdr.c:7671-7678`），行内不同的是编码/解码函数。 |
| 3 `nfsd4_ops[]` 含 func、release、flags、应答估算回调 | 证实 | `fs/nfsd/xdr4.h:1015-1060`，`fs/nfsd/nfs4proc.c:3582` | 还有 `op_name`、`op_get_currentstateid`、`op_set_currentstateid`；flags 有 9 位：`ALLOWED_WITHOUT_FH`、`ALLOWED_ON_ABSENT_FS`、`ALLOWED_AS_FIRST_OP`、`OP_HANDLES_WRONGSEC`、`OP_IS_PUTFH_LIKE`、`OP_MODIFIES_SOMETHING`、`OP_CACHEME`、`OP_CLEAR_STATEID`、`OP_NONTRIVIAL_ERROR_ENCODE`。 |
| 4 `nfs_rpc_ops` 抽象各版本；`nfs_subversion` 注册 | 部分证实 | `include/linux/nfs_xdr.h:1777`（约 51 个函数指针）；`fs/nfs/nfs.h:15-22`；`fs/nfs/client.c:60-64`、`:120-137` | `nfs_rpc_ops` 证实（3 个实例：`proc.c:728`、`nfs3proc.c:1073`、`nfs4proc.c:10630`）。`nfs_subversion` 仍在，但已被大幅瘦身：只剩 6 个成员（owner、nfs_fs、rpc_vers、rpc_ops、sops、xattr），注册函数只写两个静态数组，**没有任何校验**，也没有 `nfs_subversion` 的 v2 实例（只有 `nfs_v4` `nfs4super.c:38` 与 `nfs_v3` `nfs3_fs.h:35` 声明）。 |
| 5 NFSv4 异常处理：错误码设标志、决定重试、延时退避 | 证实 | `fs/nfs/nfs4proc.c:503-669`，`fs/nfs/nfs4_fs.h:211-222` | 三个意图位 delay/recovering/retry；有同步与异步两个包装；软挂载限次（`:627-635`）。 |
| 6 状态管理器按固定优先顺序处理 `NFS4CLNT_*` | 证实 | `fs/nfs/nfs4state.c:2516-2651`，`fs/nfs/nfs4_fs.h:35-54` | 优先级即代码顺序；`NFS4CLNT_*` 共 20 个位。 |
| 7 mac80211 `sta_info_move_state` 只允许相邻状态迁移，每步调驱动 `sta_state` | 证实（附不对称语义） | `net/mac80211/sta_info.c:1351-1440`，`:1489`，`driver-ops.c:134-167` | 允许迁移集合确为相邻（NONE<->AUTH<->ASSOC<->AUTHORIZED，`:1362-1387`）；实际是：每步都通知驱动，但仅在 `WLAN_STA_INSERTED` 已置时；上升时在改状态变量**前**通知且驱动可失败（`:1401-1407`），下降时在内部变更**后**通知且驱动不得失败（`:1470-1476`，`WARN_ONCE`）。所以「每步调驱动」成立，需补充「时机与失败语义不对称」；`NOTEXIST` 的进出由 add/destroy 单独处理（`sta_info.c:488` 等）。 |
| 8 `drv_*`/`rdev_*` 包装，统一 trace/锁断言/might_sleep；统计数量 | 部分证实 | `net/mac80211/driver-ops.c:134-167`；`net/wireless/rdev-ops.h:79-91` | drv_*：102 内联 + 21 非内联，带 `might_sleep` 与 `lockdep_assert_wiphy`；**rdev_* 没有锁断言**（锁由 nl80211 pre_doit 统一满足），只有 trace（127 个包装）。 |
| 9 nl80211 内部标志加 `nl80211_pre_doit` | 证实 | `net/wireless/nl80211.c:17958-18035`，`:18046-18146` | 并且还有 21 个 selector 的 X-macro 与 `IFLAGS`（见 21.18）。 |
| 10 `ieee80211_reg_rule` 区间匹配规则表 | 证实 | `include/net/regulatory.h:207-215`，`:171-180`；`net/wireless/reg.c:1612-1648` | 规则 = `freq_range{start,end,max_bandwidth}` + `power_rule{gain,eirp}` + flags + `dfs_cac_ms` + wmm + psd；匹配是线性扫描：「频点在某个规则频段内」且「带宽能放进某个规则」（可来自不同规则，`:1631-1637`）；写入用 `REG_RULE` 宏，本区内 8 个文件共 57 处使用。 |
| 11 `wiphy_register` 校验声明自洽（`wiphy_verify_combinations`） | 证实 | `net/wireless/core.c:604-732`，`:734-863` | 约 15 条规则，且分「单无线电」与「多无线电」两层；调用点 `:862`。 |
| 12 `enum xenbus_state` 双端握手，`otherend_changed` | 部分证实 | `include/xen/interface/io/xenbus.h:17-39`；`include/xen/xenbus.h:109-126`；`drivers/xen/xenbus/xenbus_probe.c:177-212` | 枚举 9 态与回调证实。但 **core 里没有转移合法性表**：`xenbus_otherend_changed` 只读对端状态并转交驱动，由每个驱动自己写 switch（blkfront `drivers/block/xen-blkfront.c:2414-2470`，blkback `drivers/block/xen-blkback/xenbus.c:785-850`）；`__xenbus_switch_state`（`xenbus_client.c:210-`）只做「相同则不写」。这是「枚举加每端 switch」的编码。 |
| 13 vmbus 版本表从新到旧逐个尝试 | 证实 | `drivers/hv/connection.c:53-62`，`:287-299` | 9 项；`max_version` 模块参数；`-ETIMEDOUT` 立即放弃。 |
| 14 `ib_device_ops` + `SET_DEVICE_OP`；`ib_client` 订阅 | 证实 | `drivers/infiniband/core/device.c:2684-2711`；`include/rdma/ib_verbs.h:2922-2960` | `SET_DEVICE_OP` 语义是「已有非空则不覆盖」（first-wins）。`ib_client` 有 `add/remove/rename/get_nl_info/...` 与引用计数 `uses/uses_zero`。订阅的具体遍历（`ib_register_client`）未读。 |
| 15 声明式 ioctl（uverbs） | 证实 | `include/rdma/uverbs_named_ioctl.h:25-71`，`uverbs_std_types_cq.c:220-298`，`uverbs_ioctl.c:428-507` | 另有 `NEEDS_FN` 把方法存在性绑定到驱动 op。 |
| 16 uobject 两阶段创建 | 证实 | `drivers/infiniband/core/rdma_core.c:501`，`:651`，`:705`；`include/rdma/uverbs_types.h:26-48` | 头文件枚举了合法序列。 |
| 17 iommufd：`IOCTL_OP`、alloc/finalize/abort、`iommufd_object_ops[]` | 证实 | `drivers/iommu/iommufd/main.c:440-497`，`:34-131`，`:693-745` | `IOCTL_OP` 的 `min_size` 用 `offsetofend`，支持可扩展结构。 |
| 18 VFIO 迁移二维下一跳表 | 证实 | `drivers/vfio/vfio_main.c:650-857` | 另有 `state_flags_table` 做能力过滤。 |
| 19 `search_binary_handler` 试探链加 `point_of_no_return` | 证实 | `fs/exec.c:1645-1676`，`:1091-1112` | 另有解释器重写循环。 |
| 20 btrfs `TRANS_STATE_*` 与等待到某阶段 | 证实 | `fs/btrfs/transaction.h:36-43`，`transaction.c:901-925` | 另有准入矩阵与 lockdep 虚拟锁（21.14）。 |
| 21 `btrfs_raid_array[]` 每级别一行 | 证实 | `fs/btrfs/volumes.c:53`，`fs/btrfs/volumes.h:594-609` | 9 行；列：sub_stripes、dev_stripes、devs_max、devs_min、tolerated_failures、devs_increment、ncopies、nparity、mindev_error、raid_name、bg_flag。`rg -c "btrfs_raid_array" fs/btrfs/*.c` 共 48 处引用（volumes.c 30、tree-checker.c 10、disk-io.c 3、block-group.c 3、super.c 2），说明表确实取代了散落的 switch，但尚未完全取代（未逐处核查剩余 switch）。 |
| 22 读入即校验：btrfs tree-checker；XFS `xfs_buf_ops` | 证实 | 见 21.12 | btrfs 用 key 类型 switch，XFS 用绑定在缓冲上的 ops。 |
| 23 XFS scrub 表 `meta_scrub_ops[]`（setup、scrub、repair、has 等） | 证实 | `fs/xfs/scrub/scrub.c:278`，`scrub.h:80-103` | 还有 `repair_eval` 与 `type`；32 行。 |
| 24 `xfs_defer_op_type` 表 | 部分证实 | `fs/xfs/libxfs/xfs_defer.h:49-67`，`xfs_defer.c:843-860` | 表在，槽位还多了 `max_items`、`finish_cleanup`、`recover_work`、`relog_intent`。但 7.0 **没有**旧的类型枚举加注册表，`xfs_defer_add` 直接接收 ops 指针。 |
| 25 XFS 日志恢复项 ops 注册表 | 部分证实 | `fs/xfs/xfs_log_recover.c:1803-1838` | 是**静态数组线性查找**，不是运行时注册；23 项；槽位是 `item_type/reorder/ra_pass2/commit_pass1/commit_pass2`。 |
| 26 ext4 mballoc 的 `CR_*` 阶梯 | 证实 | `fs/ext4/ext4.h:137-175`，`fs/ext4/mballoc.c:3050-3061`，`:3095` | 5 级：`CR_POWER2_ALIGNED`、`CR_GOAL_LEN_FAST`、`CR_BEST_AVAIL_LEN`、`CR_GOAL_LEN_SLOW`、`CR_ANY_FREE`；起点由请求特征决定（2 的幂对齐则从最快开始，否则从 `GOAL_LEN_FAST`，`:3053-3056`）；最后兜底可被「找到的最好候选被抢」触发直接回退到 `ANY_FREE`（`:3095`）。注释说明「越高越慢」（`ext4.h:130-136`）。 |
| 27 ACPI `acpi_scan_handler`；`_OSC` 协商 | 证实 | `include/acpi/acpi_bus.h:131-141`；`drivers/acpi/scan.c:2308-2334`；`drivers/acpi/bus.c:328-405` | handler 有 `ids/match/attach/detach/post_eject/bind/unbind` 与热插拔 profile。 |
| 28 spi-nor：`flash_info` ID 表、SFDP 优先、fixups 分阶段钩子 | 证实 | `drivers/mtd/spi-nor/core.c:1963-2012`，`:3117-3149`；`core.h:428-437` | 钩子集合是 `default_init/post_bfpt/smpt_read_dummy/smpt_map_id/post_sfdp/late_init`；ID 表按厂商分（`manufacturers[]`，`core.c:1942`）；SFDP 优先意味着旧路径被标成 deprecated。 |
| 29 FPGA manager：分段操作模板加状态枚举 | 证实 | `include/linux/fpga/fpga-mgr.h:35-58`，`:170-187`；`drivers/fpga/fpga-mgr.c:157-286` | 每段前后写 `mgr->state`，失败写对应 `_ERR`。 |
| 30 target core 对 fabric ops 逐项非空检查 | 证实 | `drivers/target/target_core_configfs.c:359-436`，`:471` | 13 个回调项加名称长度；另有 8 个可选项在 `target_set_default_ops` 里补默认。 |
| 31 RDMA CM 的 `cma_comp_exch(id, old, new)` | 证实 | `drivers/infiniband/core/cma.c:394-412`，`cma_priv.h:39-53` | 13 个状态；`rg -c "cma_comp_exch" cma.c` = 23 处；`cma_comp(`（只比较）见 `rg`。注释说明「funny double locking」：状态由 handler_mutex 和自旋锁共同保护，进出 `RDMA_CM_CONNECT` 必须持有 handler_mutex（`:400-407`）。 |

## 种子之外的发现

已写成条目：21.15（接口前向兼容规则）、21.16（`_OSC` 两阶段协商）、21.17（spi-nor 分层覆盖）、21.18（单源 X-macro）、21.19（注册时复制加默认填充）。

另有几个较小的观察，未单独成条：

- **「动作+结果检查」成对的状态函数命名约定**（sunrpc `call_xxx` / `call_xxx_status`）：这是把「发起」与「处理结果」拆成两个状态的写法，使得每个状态函数不会既阻塞又分支。可作为 21.2 的编码规范。
- **STUB 占位保持表的下标连续**（`fs/nfs/nfs4xdr.c:7680-7700`）：可配置的协议特性用 `STUB(proc)` 占位，既保证数组下标不变，又让统计表按固定索引工作。
- **「用到才崩」与「注册即检查」的并存**：大表（nfsd4_ops、binfmt、xenbus）无注册期校验，只靠 `BUG_ON`。对 harness 而言，这是应当补上的一环：形状应当要求「表在启动时一次性校验必填列」。

## 本分区特别问题的回答

### 1. 「ops 表必填项校验」普查

见 21.7 的表。归纳：

- 本区检查必填回调的子系统：target core（逐项非空，拒绝）、mac80211（一个 WARN_ON 大条件，WARN）、cfg80211（蕴含对 WARN；能力声明蕴含 op，拒绝）、VFIO（4 个 iommufd op，拒绝）、RDMA（17 项 offsetof 表，降级而不拒绝）、FPGA（只检查 ops 指针与名称，各 op 在调用包装里判空）。
- 不检查必填项的：nfsd4_ops、`rpc_procinfo`/`svc_procedure`（`svc_process_common` 只判 `pc_func`，`net/sunrpc/svc.c:1455`）、`linux_binfmt`、xenbus_driver、ACPI scan handler（`attach` 允许为空）、XFS defer（只有调试构建的 `ASSERT(finish_item)`）、iommufd object ops（`abort` 等可选）。
- 方式分类：逐项手写 if（target）、大 WARN_ON 条件（mac80211）、蕴含对（cfg80211）、数据驱动的 offsetof 表（RDMA，唯一的声明式写法）、调用时判空（FPGA、ACPI）、用到才 `BUG_ON`（nfsd）。
- 后果分类：拒绝注册、仅 WARN、能力降级（RDMA 的 `kverbs_provider`，这是最有趣的：必填项不满足不是错误，而是「你只能做用户态 verbs 设备」）。
- 没有找到：一个统一的「必填校验」设施。所有检查都是各子系统手写。

### 2. 「每个操作一行的操作定义表」普查

对比四类表（nfsd4_ops、rpc_procinfo/svc_procedure、iommufd 的 ioctl 表、uverbs 方法规格；另加 xchk 与 nl80211 的命令表）：

| 共性属性 | nfsd4_operation | svc_procedure | rpc_procinfo | iommufd_ioctl_op | uverbs 方法 | xchk_meta_ops | nl80211 命令行 |
|---|---|---|---|---|---|---|---|
| 处理函数 | `op_func` | `pc_func` | 无（客户端发起） | `execute` | `handler` | `scrub/repair` | `doit/dumpit` |
| 是否修改状态 | `OP_MODIFIES_SOMETHING` | 无（见缓存类型） | 无 | 无 | 无（隐含在 ACCESS_NEW/DESTROY） | `repair` 是否为空 | 无（由权限标志与命令语义隐含） |
| 是否可缓存/幂等 | `OP_CACHEME` | `pc_cachetype` | 无 | 无 | 无 | 无 | 无 |
| 所需权限 | 无（由 export 与 auth 另行检查，`OP_HANDLES_WRONGSEC`） | 无 | 无 | 无（由对象与文件权限） | 无 | 无 | `GENL_UNS_ADMIN_PERM` |
| 所需前置对象 | `ALLOWED_WITHOUT_FH`、`ALLOWED_ON_ABSENT_FS`、`ALLOWED_AS_FIRST_OP` | 无 | 无 | 无 | 属性的 `UVERBS_ACCESS_*` 与对象类型 | `type`（PERAG/FS/INODE/RTGROUP） | `internal_flags`（21 种组合） |
| 大小声明或估算 | `op_rsize_bop`（回调估算应答） | `pc_argsize`/`pc_ressize`/`pc_xdrressize` | `p_arglen`/`p_replen` | `size`/`min_size` | `UVERBS_ATTR_SIZE(min,max)` 与类型 | 无 | genl policy |
| 编解码 | 解码与编码在另两张并行表 | `pc_decode`/`pc_encode` | `p_encode`/`p_decode` | 无（直接 copy_struct） | 框架按属性类型 | 无 | genl policy |
| 释放/收尾 | `op_release` | `pc_release` | 无 | 对象 ops 的 abort/destroy | 框架（bundle_destroy） | 无 | `post_doit` |
| 可用性/特性守卫 | `STUB`/`PROC40` 条件占位 | 无 | `STUB` | 无 | `UAPI_DEF_METHOD_NEEDS_FN` | `has(mp)` | wiphy 能力（`wiphy_register` 校验） |
| 名称/统计 | `op_name` | `pc_name` | `p_name`、`p_statidx` | 无 | 无 | 无 | 无 |

共性：**每一行都含「处理函数 + 大小声明（或其回调） + 名称/统计 + 前置对象/可用性」**；差异最大的是「是否修改状态」「是否可缓存」「权限」，只有协议层（nfsd）与命令层（nl80211）把它们显式放进列里。**没有任何一张表同时具备所有列**；如果要产品化，一个「完整的」操作定义行大致需要：名称、处理函数、入参类型与大小边界、出参类型与大小估算、是否修改状态、是否可缓存/幂等、所需权限、所需前置对象（含访问模式）、特性守卫、收尾钩子。

### 3. 状态机的三种编码方式

| 编码 | 使用处 | 优点（从代码可见） | 缺点（从代码可见） |
|---|---|---|---|
| 函数指针 | sunrpc `tk_action`（`net/sunrpc/clnt.c`、`sched.c:909`）；NFS `rpc_call_ops` | 状态可以暂停/异步，睡眠只是退出循环；每个状态函数可以做复杂的分支与重试 | 转移关系没有集中的表，只能读全部状态函数；无机器检查 |
| switch 嵌套 / 枚举加手写合法性检查 | mac80211 `_sta_info_move_state`（`sta_info.c:1362-1387`）；xenbus 驱动的 `otherend_changed`（blkfront `:2414-2470`）；btrfs `blocked_trans_types` 是「枚举加矩阵」的变体；FPGA 在函数里写 `mgr->state`；RDMA CM 的 `cma_comp_exch`（CAS 式，指明期望旧状态） | 简单直接；检查「相邻」只需几行；对「只有一个对象一个状态变量」适合 | 合法转移分散在多处；xenbus 的 core 不检查，每个驱动自己写，容易出现不一致 |
| 显式二维转移表 | VFIO `vfio_from_fsm_table`（`vfio_main.c:737`） | 路径规划由 core 完成，驱动只写相邻弧；组合迁移不用每个驱动自己推导；能力位自动跳过 | 表要手工维护（8x8），新增状态要改整张表；只适用于「目标态驱动」的场景 |

关于取舍的说明：**没有找到明确的「为什么选这种编码」的设计说明**。最接近的说明是：
- `vfio_main.c:666-735` 的表前注释说明了表的覆盖范围与驱动必须实现的弧，以及禁止的迁移；
- `include/uapi/linux/vfio.h:1099-1230` 把弧作为规范写入用户态文档；
- `fs/btrfs/transaction.c:53-114` 有完整的阶段图（ASCII）；
- `net/mac80211/sta_info.c:1393-1399` 说明「上升可失败，下降不可失败」；
- `net/sunrpc/sched.c:906-908` 一句话把循环称为 FSM。

未在这些文件内找到对三种编码的比较或选择理由（未找到）。

## 本分区最值得产品化的 3 个形状及理由

1. **21.1 + 21.6 + 21.9：每操作一行的操作定义表，带前置条件声明与属性规格**。理由：它直接对应业务系统里的「命令/事件/接口注册表」，同时覆盖三个已有形状没有的空白：按 key 选择实现、槽位上的权限钩子、对外接口的版本演进。证据在本区有 5 张以上的独立表，列的共性已经清楚。产品化的关键是定义一个「完整的行」（见问题 2 的列清单），并加上本区几乎都缺的「启动期校验每一行」。
2. **21.8 两阶段对象创建（加 21.11 的不可回头点）**。理由：对象生命周期与「不可回滚的副作用放到提交之后」是业务系统（订单、支付、配额）最常见的出错点；内核给出了一个完整、可机械化的写法：引擎统一在处理函数返回后 commit/abort，业务函数不碰收尾；合法序列还以文档形式列全。
3. **21.13 意图日志的可重放延迟操作**。理由：它是「跨步骤补偿回滚」的最成熟范式，且槽位清晰（9 个生命周期钩子），类型表一行一个，新增类型的写法唯一；迁移性「中高」是因为业务系统需要自己的持久化意图日志，但这正是已有三个形状最缺的能力。（若产品化成本过高，可退而取 21.10「路径由 core 规划，只写相邻弧」作为第三名：它与已有 statemachine 形状互补，工程量小。）
