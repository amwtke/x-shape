# Zone 08：块层与存储栈

> 范围：block/、lib/sbitmap.c、drivers/md/、drivers/scsi/、drivers/nvme/host/、drivers/ata/libata-eh.c、drivers/block/（null_blk、virtio_blk、ublk_drv）、include/linux/{blk-mq,blk_types,blkdev,bio,device-mapper}.h、Documentation/block/、Documentation/scsi/{scsi_eh,scsi_mid_low_api}.rst
> 实际读过的核心文件：include/linux/blk-mq.h、block/blk-mq.c、block/blk-mq-tag.c、block/blk-rq-qos.h、block/blk-flush.c、block/elevator.h、block/elevator.c、block/blk-settings.c、block/bio.c、include/linux/bio.h、lib/sbitmap.c、block/partitions/core.c、drivers/scsi/scsi_error.c、drivers/scsi/scsi_lib.c、Documentation/scsi/scsi_eh.rst、drivers/nvme/host/core.c、drivers/nvme/host/nvme.h、drivers/ata/libata-eh.c、drivers/md/dm.c、drivers/md/dm-ioctl.c、include/linux/device-mapper.h、drivers/md/dm-path-selector.h、drivers/md/md.h、drivers/md/md.c、drivers/block/null_blk/main.c、drivers/block/ublk_drv.c、block/blk-crypto-fallback.c、drivers/scsi/scsi_devinfo.c、drivers/nvme/host/pci.c

## 概览表

| # | 形状实例 | 一句话本质 | 最强证据 | 复现计数 | 置信度 |
|---|---|---|---|---|---|
| 08.1 | 驱动 ops 表 + 私有区（blk_mq_ops） | core 定义控制流，驱动只填 queue_rq/timeout/complete 等槽位，私有数据挂在请求尾部 | `include/linux/blk-mq.h:576-687` | `blk_mq_ops\s*\w*\s*=\s*\{` 命中约30个实现者（block/bsg-lib.c、drivers/scsi/scsi_lib.c、drivers/nvme/*、drivers/block/*等） | 高 |
| 08.2 | 有界令牌背压（sbitmap tag） | 拿不到 tag 就 sbitmap_prepare_to_wait + io_schedule，天然限流 | `block/blk-mq-tag.c:137-196` | sbitmap 被 blk-mq、iocost、io_uring 等多处复用 | 高 |
| 08.3 | 引用计数生命周期 + 冻结/静默两级门禁 | percpu_ref 做"软停"（排空在途请求），quiesce 做"硬停"（禁止新 dispatch） | `block/blk-mq.c:163-306` | freeze/quiesce 成对出现于 nvme、scsi、dm 等多个驱动 reset 路径 | 高 |
| 08.4 | 可插拔策略注册表（elevator_type / path_selector_type / md_personality） | 按名字注册到全局链表/列表，运行时按 key 切换实现 | `block/elevator.h:97-123`、`drivers/md/dm-path-selector.h:45-65`、`drivers/md/md.h:746-789` | 至少3个独立子系统（IO调度器、多路径选路、RAID算法）各有一张注册表 | 高 |
| 08.5 | 原子配置两阶段提交（queue_limits start/commit） | start_update 拿副本改，commit_update 校验后原子生效，否则调用者仍持旧值 | `include/linux/blkdev.h:1075-1096`、`block/blk-settings.c:548-609` | 单一实现，但模式典型（copy-validate-commit） | 中 |
| 08.6 | 表驱动的显式状态机（scsi_device_set_state / nvme_change_ctrl_state） | 新状态为外层 switch，旧状态为内层 switch，非法转移走统一出口 | `drivers/scsi/scsi_lib.c:2508-2626`、`drivers/nvme/host/core.c:557-650` | 两个子系统各一张表，写法同构但失败语义不同 | 高 |
| 08.7 | SCSI EH 升级阶梯（abort→device→target→bus→host→offline） | 逐级尝试，前一级失败才用后一级，全部失败则下线设备 | `drivers/scsi/scsi_error.c:2235-2246` | 单一实现（SCSI子系统专属），但与 libata softreset→hardreset 升级同构 | 高 |
| 08.8 | dm 换表两阶段提交（suspend-swap-resume） | 必须先 suspend 使设备静默，swap 只在 suspend 态生效，resume 才切回在途 | `drivers/md/dm.c:2857-2908`、`drivers/md/dm-ioctl.c:1149-1238` | 单一实现（dm专属），但与 queue_limits 的 start/commit 同构 | 高 |
| 08.9 | bio 完成回调链（bi_end_io/bi_private + 引用计数汇合） | 克隆/拆分 bio 共享 __bi_remaining 计数，父 bio 的 end_io 延后到子全部完成 | `block/bio.c:335-386`、`include/linux/bio.h:660` | bio_chain/bio_split 被几乎所有块驱动使用 | 高 |
| 08.10 | flush 请求的显式序列状态机（REQ_FSEQ_*） | PREFLUSH/DATA/POSTFLUSH 用位掩码表示已完成阶段，驱动不感知，仅 core 推进 | `block/blk-flush.c:79-182` | 单一实现（flush专属） | 高 |
| 08.11 | rq_qos 钩子栈（可插拔背压/限速策略） | 多个策略（wbt/throttle/iocost/iolatency）共享同一组回调槽位，链式调用 | `block/blk-rq-qos.h:37-49` | wbt、throttle、iocost、iolatency 共4个实现者 | 中 |
| 08.12 | quirk 静态表（第一条匹配生效） | 按 vendor/model 或 PCI ID 匹配的只读数组，逐条尝试 | `drivers/scsi/scsi_devinfo.c:21-54`、`drivers/nvme/host/pci.c:4061` | SCSI、NVMe、libata（ATA_HORKAGE_*）各一张独立 quirk 表 | 高 |
| 08.13 | 分区解析器链（first-match-wins） | 数组按优先级排列，每个解析器尝试认领，第一个成功的生效 | `block/partitions/core.c:16-46` | 约18个解析器实现（msdos/efi/mac/sun/…） | 高 |
| 08.14 | 把 I/O 转交用户态（ublk） | 内核只做请求/完成的搬运，真正处理逻辑在用户态守护进程，经 io_uring cmd 通道回传 | `drivers/block/ublk_drv.c:764`、`:1548-1570` | 单一实现 | 中 |

## 形状实例

### 08.1 驱动 ops 表 + 私有区（blk-mq driver contract）

- **本质**：core（blk-mq）掌握请求的分配/派发/完成/超时控制流，驱动只需实现 `struct blk_mq_ops` 里的一组回调，并在每个 request 尾部挂一段自定义大小的私有数据。
- **内核里解决的问题**：让数以百计的存储驱动在同一套排队/合并/统计/电源管理框架下工作，而不必各自实现队列管理。
- **骨架**（core 持有什么）：`struct request` 本身由 core 分配，`cmd_size` 告诉 core 要在其后多分配多少字节（`include/linux/blk-mq.h:541`，`struct blk_mq_tag_set.cmd_size`）；`blk_mq_rq_to_pdu`/`blk_mq_rq_from_pdu` 做指针换算（`include/linux/blk-mq.h:993-1015`）。
- **槽位**（贡献者填什么）：`struct blk_mq_ops`（`include/linux/blk-mq.h:576-687`），核心必填 `queue_rq`，可选 `timeout`/`complete`/`init_hctx`/`map_queues` 等。null_blk 的真实摘录（`drivers/block/null_blk/main.c:1748-1756`）：
  ```c
  static const struct blk_mq_ops null_mq_ops = {
      .queue_rq       = null_queue_rq,
      .queue_rqs      = null_queue_rqs,
      .complete       = null_complete_rq,
      .timeout        = null_timeout_rq,
      .poll           = null_poll,
      .map_queues     = null_map_queues,
      .init_hctx      = null_init_hctx,
  };
  ```
- **不变式 / 唯一写法规则**：
  1. `queue_rq` 必须先调用 `blk_mq_start_request(rq)` 才能把请求交给硬件（null_blk 摘录 `drivers/block/null_blk/main.c:1692`），否则超时计时器不会启动。
  2. 返回值协议：`BLK_STS_OK` 表示已接管；`BLK_STS_RESOURCE`/`BLK_STS_DEV_RESOURCE` 表示资源不足，core 负责重试，不释放 tag（`null_queue_rq` 对 `should_requeue_request` 的两条路径，`drivers/block/null_blk/main.c:1673-1683`）。
  3. `timeout` 返回 `BLK_EH_DONE`（已处理/将处理完成）或 `BLK_EH_RESET_TIMER`（继续等待），二选一，没有第三种语义（`include/linux/blk-mq.h:306-316`）。
  4. 完成顺序固定：`blk_mq_start_request` → 驱动完成回调 → `blk_mq_complete_request`/`blk_mq_end_request`，后者内部先做统计（`__blk_mq_end_request_acct`）再 `blk_mq_finish_request`，最后调用 `rq->end_io` 或释放请求（`block/blk-mq.c:1159-1182`）。
- **强制手段**：类型系统（`blk_status_t` 是独立类型，不可与普通 int 混用）；`cmd_size` 由 core 统一分配、驱动不能自己越界访问；`WARN_ON_ONCE(blk_mq_rq_state(rq) != MQ_RQ_IDLE)` 在 `blk_mq_start_request` 里做状态断言（`block/blk-mq.c:1382`）。
- **典型实现者**：`drivers/block/null_blk/main.c:1748`、`drivers/block/virtio_blk.c`（1处）、`drivers/nvme/host/pci.c`、`drivers/scsi/scsi_lib.c`（2处，mq 与 legacy 适配）、`drivers/block/ublk_drv.c`（2处）。
- **复现计数**：`rg -c "blk_mq_ops\s*\w*\s*=\s*\{" --type c .` 命中约30个文件（含 bsg-lib、ufshcd、mmc/core/queue、s390 dasd、nbd、loop、rbd、xen-blkfront 等），抽查 null_blk/scsi_lib/ublk_drv 三处均为真实 ops 表定义，非误匹配。
- **7.0 现状**：新增 `queue_rqs`（批量提交）、`rq_end_io_fn` 返回 `enum rq_end_io_ret`（`RQ_END_IO_NONE`/`RQ_END_IO_FREE`），比早期版本更精细地区分"驱动继续持有请求"与"立即释放"。
- **业务类比（猜想）**：订单履约系统里"渠道适配器"模式——核心流程（下单、超时、完成）由平台控制，每个渠道（物流商/支付渠道）只填 `submit`/`on_timeout`/`on_complete` 回调，平台统一管理生命周期和重试语义。
- **与其它形状的关系**：08.3（冻结/静默）控制何时允许调用 `queue_rq`；08.2（tag）决定 `queue_rq` 调用前是否已经获得执行权。
- **置信度**：高。槽位、返回值协议、调用顺序均有明确文档注释与断言，复现计数充分。

### 08.2 有界令牌背压（sbitmap tag）

- **本质**：请求必须先从一个有界的 scalable bitmap 里拿到一个 tag 才能被提交到硬件；拿不到就休眠等待，达成天然背压。
- **内核里解决的问题**：避免无限制地向硬件/驱动堆积在途 I/O，同时比简单计数器更快地支持多核并发分配。
- **骨架**：`struct sbitmap_queue`/`struct sbitmap`（`include/linux/sbitmap.h:52-`），`blk_mq_tags` 持有 `bitmap_tags`/`breserved_tags` 两个位图（`block/blk-mq-tag.c:139-156`）。
- **槽位**：驱动只需在 `blk_mq_tag_set.queue_depth`/`reserved_tags` 里声明深度（`include/linux/blk-mq.h:539-540`），不直接操作位图。
- **不变式**：
  1. 拿 tag 失败且 `BLK_MQ_REQ_NOWAIT` 未设置时，必须先 `blk_mq_run_hw_queue` 踢一次硬件队列，再 `sbitmap_prepare_to_wait` 挂起，避免错失唤醒（`block/blk-mq-tag.c:165-193`）。
  2. 休眠期间 `data->hctx`/`data->ctx` 可能因为 CPU 热插拔而需要重新映射，唤醒后立即重算（`block/blk-mq-tag.c:195-196`）。
- **强制手段**：`sbitmap_queue` 的 API 是唯一入口，驱动不能绕过直接管理计数；`DEFINE_SBQ_WAIT` 宏保证等待结构正确初始化。
- **典型实现者**：blk-mq 核心（`block/blk-mq-tag.c`）、`lib/sbitmap.c`（通用实现），iocost/iolatency 的限流也复用 sbitmap 风格的等待原语（rq_wait）。
- **复现计数**：`sbitmap_get`/`sbitmap_queue_get` 在 `lib/sbitmap.c` 内部定义后被 blk-mq-tag.c、blk-mq.c 等多处调用；`rq_qos.h` 的 `rq_depth_scale_up/down` 复用同一套"深度+等待"模式。
- **7.0 现状**：保持稳定，是长期形状。
- **业务类比**：库存/席位预占——下单前先从有限池子里拿一个"配额令牌"，拿不到就排队等释放，而不是无限接单后再失败。
- **与其它形状的关系**：与 08.3（冻结）配合：冻结时 `percpu_ref_kill` 使新请求无法进入分配路径，相当于临时把令牌池关闭。
- **置信度**：高。

### 08.3 引用计数生命周期 + 冻结/静默两级门禁

- **本质**：`q_usage_counter`（percpu_ref）控制"是否允许新请求进入"及"是否已排空在途请求"，`quiesce`/`unquiesce` 另外控制"是否允许从队列派发到硬件"，两者正交组合。
- **内核里解决的问题**：驱动做 reset/电源管理/切表时，既要阻止新请求涌入，又要等老请求走完，还要能单独暂停派发而不拒绝新请求排队。
- **骨架**：`__blk_freeze_queue_start`/`__blk_mq_unfreeze_queue`（`block/blk-mq.c:163-255`）操作 `q->q_usage_counter`；`blk_mq_quiesce_queue_nowait`/`blk_mq_wait_quiesce_done`（`block/blk-mq.c:261-306`）操作 `QUEUE_FLAG_QUIESCED` 并用 RCU/SRCU 同步确认派发侧已经看到该标志。
- **槽位**：驱动在 reset 流程里按顺序调用这些 API，不需要（也不能）自己实现计数逻辑。
- **不变式**：
  1. `blk_freeze_queue_start` 把 `q_usage_counter` kill 掉（新 `percpu_ref_tryget` 失败），随后必须 `blk_mq_freeze_queue_wait` 等它归零，才能说"真正静默"（`block/blk-mq.c:163-193`）。
  2. unfreeze 用 `percpu_ref_resurrect` 复活计数器，深度计数 `mq_freeze_depth` 支持嵌套 freeze/unfreeze（`block/blk-mq.c:211-228`）。
  3. quiesce 不阻止已经在途的请求完成（`block/blk-mq.c:294-296` 注释原话："this function does not prevent that the struct request end_io() callback function is invoked"），它只保证 unquiesce 之前不会有新的 dispatch。
- **强制手段**：`WARN_ON_ONCE(q->mq_freeze_depth < 0)` 检测配对错误（`block/blk-mq.c:219`）；percpu_ref 自身的生命周期状态机防止 double-kill。
- **典型实现者**：nvme reset（`nvme_change_ctrl_state` 配合 freeze）、scsi `scsi_internal_device_block`、`block/blk-mq.c:4317-4319`（更新 hw queue 数量时 freeze/unfreeze）。
- **复现计数**：`q_usage_counter` 在 `block/blk-mq.c` 内被引用约20处，覆盖 tag 分配、冻结、池化批完成等多个子路径。
- **7.0 现状**：新增 `*_nomemsave`/`*_nomemrestore` 变体（`block/blk-mq.c:204,230`），处理内存回收上下文下的冻结语义，是对早期版本的细化。
- **业务类比**：系统维护窗口——"冻结"相当于停止接新单并等旧单结清（可退款式下线），"静默"相当于暂停发货但仍可收单排队，二者互不依赖，组合使用。
- **与其它形状的关系**：08.8（dm 换表）复用同一思想但在更高层（mapped_device）用 `DMF_SUSPENDED` 实现等价语义。
- **置信度**：高。

### 08.4 可插拔策略注册表（elevator_type / path_selector_type / md_personality）

- **本质**：多个子系统都用"一张全局注册表 + 按名字/takeover 切换实现"的方式支持可插拔算法，运行时可以换。
- **内核里解决的问题**：IO 调度策略、多路径选路算法、RAID 级别算法都需要"同一组接口、多种实现、用户态按名字选择"。
- **骨架**：`elv_register`/`elevator_switch`（`block/elevator.c:498,562`）管理 `struct list_head` 全局链表；`register_md_submodule`/`unregister_md_submodule`（`drivers/md/md.c:8986-8996`）管理 md 的实现注册；path selector 由 dm-mpath 在运行时按 `path_selector_type->name` 查找。
- **槽位**：`struct elevator_type`（`block/elevator.h:97-123`，含 `ops`、`elevator_name`、`elevator_attrs`）、`struct path_selector_type`（`drivers/md/dm-path-selector.h:45-65`，含 `create/destroy/add_path`）、`struct md_personality`（`drivers/md/md.h:746-789`，含 `make_request/run/error_handler/takeover` 等）。
- **不变式 / 唯一写法规则**：
  1. elevator 切换经 `elevator_switch`，必须先 `elv_register_queue` 注册新调度器的 sysfs 属性，再真正接管（`block/elevator.c:562-650` 附近的顺序）。
  2. md personality 用统一的 `struct md_submodule_head` 做链表节点和类型标记，而不是各自维护散落的全局数组——这是本仓库对"注册表"模式的一次统一重构（`drivers/md/md.h:50`、`:748`）。
- **强制手段**：注册函数返回错误码拒绝重名注册；`EXPORT_SYMBOL_GPL` 限制跨模块可见性。
- **典型实现者**：`block/mq-deadline.c`（`elevator_type`）、`drivers/md/dm-path-selector.h` 的 round-robin/queue-length 选择器、`drivers/md/raid1.c` 等（`md_personality`）。
- **复现计数**：三个独立子系统（IO 调度器、dm 多路径、md RAID）各自维护一张注册表，满足"至少3个独立子系统"复现性标准。
- **7.0 现状**：md 一侧已从旧式 `register_md_personality` 重构为更通用的 `register_md_submodule`/`struct md_submodule_head`（种子假设 10 的核对见下）。
- **业务类比**：规则引擎/支付渠道路由——按 key（渠道代码、策略名）在启动时注册实现，运行时按配置切换，且允许"热切换"而不停服。这正好填补 README 提到的"按 key 选择实现的注册表"空白。
- **与其它形状的关系**：08.13（分区解析器链）是同一母题的"顺序尝试"变体，而非"按名字精确查找"变体——两者是注册表模式的两个子型。
- **置信度**：高。

### 08.5 原子配置两阶段提交（queue_limits start/commit）

- **本质**：要修改队列属性限制时，先拿一份当前值的副本改，再提交；提交函数内部做完整校验，任何一项不满足就整体拒绝，绝不出现"改了一半"的中间态。
- **内核里解决的问题**：queue_limits 字段很多（对齐、最大段数、zone 相关等），任由调用者零散地直接写字段容易产生不自洽的组合。
- **骨架**：`queue_limits_start_update`（`include/linux/blkdev.h:1075-1086`）返回当前 limits 的副本；`queue_limits_commit_update`（`block/blk-settings.c:558-584`）内部调用 `blk_validate_limits` 校验后才真正赋值给 `q->limits`。
- **槽位**：驱动/dm 的 `io_hints`/`iterate_devices` 回调往副本里填字段，不直接碰 `q->limits`。
- **不变式**：
  1. `queue_limits_commit_update` 校验失败时返回错误码，`q->limits` 保持原值不变（`block/blk-settings.c:565-567` 附近的校验-即返回模式）。
  2. 堆叠设备（dm、md）用 `blk_stack_limits`（`block/blk-settings.c:793`）取上下两层中最严格的限制，而不是简单覆盖。
- **强制手段**：`blk_validate_limits` 是唯一校验入口，所有 commit 路径都必须经过它；`EXPORT_SYMBOL_GPL` 限制直接操作。
- **典型实现者**：`drivers/md/dm.c` 的 `dm_calculate_queue_limits`（结合 `blk_stack_limits`）、各块驱动 probe 时的初始 limits 设置。
- **复现计数**：模式集中在 `block/blk-settings.c` 一处实现，是单点但被几乎所有块设备间接复用（通过 `blk_stack_limits`/`disk_update_readahead`）。
- **7.0 现状**：`queue_limits_commit_update_frozen` 是新增变体，要求调用者已经 freeze 队列，说明"原子提交"与 08.3 的冻结机制正在合流。
- **业务类比**：配置中心的"草稿-校验-发布"模式——先拿一份草稿改，统一校验规则通过后才原子生效，不允许中间不一致状态对外可见。这正是 README 提到的"尽量在定义构建期报错"思想在运行期配置变更里的对应物。
- **与其它形状的关系**：被 08.8（dm 换表）调用（`dm_swap_table` 内部调 `dm_calculate_queue_limits`，见证据）。
- **置信度**：中。模式本身证据扎实，但只有一个典型实现文件，复现性弱于其它条目。

### 08.6 表驱动的显式状态机（scsi_device_set_state / nvme_change_ctrl_state）

- **本质**：两个子系统都用"目标状态做外层 switch，当前状态做内层 switch，合法则放行"的写法实现状态机，但对非法转移的处理语义完全不同。
- **内核里解决的问题**：设备/控制器在 reset、热插拔、EH 过程中有多个生命周期阶段，必须保证转移顺序正确，不能从任意状态跳到任意状态。
- **骨架**：`scsi_device_set_state`（`drivers/scsi/scsi_lib.c:2508-2626`）、`nvme_change_ctrl_state`（`drivers/nvme/host/core.c:557-650`）。
- **槽位/写法对比**：
  - SCSI：外层按**新状态**分支，内层按**旧状态**列出所有允许来源，不在列表里 `goto illegal`，返回 `-EINVAL` 并打印旧态→新态日志（真实摘录）：
    ```c
    case SDEV_RUNNING:
        switch (oldstate) {
        case SDEV_CREATED:
        case SDEV_OFFLINE:
        case SDEV_TRANSPORT_OFFLINE:
        case SDEV_QUIESCE:
        case SDEV_BLOCK:
            break;
        default:
            goto illegal;
        }
        break;
    ```
    （`drivers/scsi/scsi_lib.c:2526-2537`）
  - NVMe：同样外层按新状态、内层按旧状态，但合法转移走 `changed = true; fallthrough;`，非法转移落到 `default: break;`，函数返回 `bool`，调用者看 `changed`，**没有日志、没有错误码**，调用方必须自己决定要不要告警（`drivers/nvme/host/core.c:567-576`）。
- **不变式 / 唯一写法规则**：
  1. SCSI 对所有未覆盖的 (new,old) 组合视为非法并显式报错；NVMe 对未覆盖组合静默返回 false，调用者多数用 `if (!nvme_change_ctrl_state(...)) return -EBUSY;` 来处理（`drivers/nvme/host/core.c:217-218,261-262`）。
  2. 两者都在**持锁临界区内**完成状态判断与赋值（SCSI 在调用处加锁、NVMe 用 `spin_lock_irqsave(&ctrl->lock)`，`drivers/nvme/host/core.c:564`），避免状态判断和赋值之间的竞态窗口。
- **强制手段**：类型即文档（`enum scsi_device_state`/`enum nvme_ctrl_state`）；`SCSI_LOG_ERROR_RECOVERY` 打印非法转移日志供排障。
- **典型实现者**：`drivers/scsi/scsi_lib.c:2508`、`drivers/nvme/host/core.c:557`；两者都是各自子系统唯一的状态机入口。
- **复现计数**：两个独立子系统各一处，写法同构（新状态外层+旧状态内层），满足同构性判定；只有2个实例，复现性略低于标准的3个，但两者差异本身极具教学价值（故仍收录）。
- **7.0 现状**：稳定存在，是长期形状；NVMe 版本比早年多了 `nvme_start_failfast_work`/`nvme_kick_requeue_lists` 等转移后动作（`drivers/nvme/host/core.c:640-647`），即"状态转移成功后触发副作用"的扩展。
- **业务类比**：订单/工单状态机——合法转移表直接对应 statemachine 仓库的做法；两种失败语义（显式报错 vs 静默返回布尔）对应业务里"硬性拒绝并提示"与"乐观尝试、失败不告警只重试"两种设计取舍，值得在形状规格卡里并列展示。
- **与其它形状的关系**：是 README 校准用的"状态机"形状在内核里的具体样本，可直接作为 statemachine 仓库的参照案例。
- **置信度**：高。两处证据都来自实际读取的函数体，行号准确。

### 08.7 SCSI EH 升级阶梯（abort→device reset→target reset→bus reset→host reset→offline）

- **本质**：错误恢复按严重程度递增的动作序列尝试，前一级对所有失败命令生效后仍有残留才升级到下一级，最高级别失败则离线设备。
- **内核里解决的问题**：命令失败/超时原因未知时，用"最小代价先试"的策略逐步扩大恢复动作范围，避免不必要的大范围复位。
- **骨架**：`scsi_eh_ready_devs`（`drivers/scsi/scsi_error.c:2235-2246`），真实摘录：
  ```c
  void scsi_eh_ready_devs(struct Scsi_Host *shost,
              struct list_head *work_q,
              struct list_head *done_q)
  {
      if (!scsi_eh_stu(shost, work_q, done_q))
          if (!scsi_eh_bus_device_reset(shost, work_q, done_q))
              if (!scsi_eh_target_reset(shost, work_q, done_q))
                  if (!scsi_eh_bus_reset(shost, work_q, done_q))
                      if (!scsi_eh_host_reset(shost, work_q, done_q))
                          scsi_eh_offline_sdevs(work_q, done_q);
  }
  ```
  每一级内部调用对应的 `scsi_try_*_reset`（`scsi_try_target_reset:977`、`scsi_try_bus_reset:935`、`scsi_try_host_reset:905`），这些函数再去调底层驱动槽位。
- **槽位**（底层驱动要填的）：`eh_abort_handler`、`eh_device_reset_handler`、`eh_target_reset_handler`、`eh_bus_reset_handler`、`eh_host_reset_handler`（`Documentation/scsi/scsi_eh.rst` 原话，见下）。未实现的槽位视为"恒失败"。
- **不变式 / 唯一写法规则**（`Documentation/scsi/scsi_eh.rst` 原文，约第200行附近）：
  > "Higher-severity actions are taken only when lower-severity actions cannot recover some of failed scmds."
  > "Callbacks may be omitted and omitted ones are considered to fail always."
  每一级成功：该级恢复的命令从 `eh_work_q` 移到 `eh_done_q`（`scsi_eh_finish_cmd`）；每一级失败（或该级命令列表为空）：继续尝试下一级；全部失败：`scsi_eh_offline_sdevs` 把残留设备标记离线。
- **强制手段**：`struct scsi_host_template` 里的槽位为函数指针，未填为 NULL，调用处 `if (!hostt->eh_xxx_handler) return FAILED;` 式判断（如 `drivers/scsi/scsi_error.c:915,945,984,1013,1042`）强制"未实现=失败"的语义，不会出现未定义行为。
- **典型实现者**：各 SCSI LLDD 在 `scsi_host_template` 中选择性填充 `eh_abort_handler`/`eh_device_reset_handler` 等（本次未逐一展开具体驱动，`drivers/scsi/scsi_error.c` 的调用点即为槽位消费侧的证据）。
- **复现计数**：单一实现（SCSI EH 专属），但其升级阶梯模式与 libata `ata_eh_reset` 的 softreset→hardreset 升级（`drivers/ata/libata-eh.c:2824-3034`，"prefer hardreset"注释于 `:2895`）同构，构成跨子系统的复现。
- **7.0 现状**：稳定存在，文档（`scsi_eh.rst`）与代码一致。
- **业务类比**：客服/风控的升级处理（escalation ladder）——先尝试最小代价的自动补救，逐级升级到更严重的干预，最终升级到人工下线处理，天然对应责任链模式，但责任链的"下一环"选择权在 core 手里而非各环节自行决定，这是与 MyLuncher 责任链的关键区别。
- **与其它形状的关系**：与 08.6（状态机）配合——EH 期间 `SHOST_RECOVERY` 等 host 状态位阻止新命令下发。
- **置信度**：高。核心骨架代码和文档原文均确认。

### 08.8 dm 换表两阶段提交（suspend-swap-resume）

- **本质**：device-mapper 的映射表切换必须先把设备挂起（suspend，使其对外静默），在挂起态下原子替换映射表，再恢复（resume）才让新表生效，防止 I/O 在新旧表之间产生不一致。
- **内核里解决的问题**：运行中的块设备不能直接改路由表（否则在途 I/O 可能一半按旧表一半按新表处理），需要一个"冻结窗口"来做原子替换。
- **骨架**：`dm_swap_table`（`drivers/md/dm.c:2857-2908`）在函数入口就检查 `if (!dm_suspended_md(md)) goto out;`（`:2867-2868`），不满足直接拒绝；`do_resume`（`drivers/md/dm-ioctl.c:1149-1238`）编排"必要时先 suspend → swap → 必要时 resume"的顺序。
- **槽位**：target 的 `ctr`（construct）/`dtr`（destruct）/`map`/`presuspend`/`postsuspend`/`preresume`/`resume` 回调（`include/linux/device-mapper.h:198-228`）。
- **不变式 / 唯一写法规则**：
  1. `dm_swap_table` 全程持 `md->suspend_lock`（`drivers/md/dm.c:2864,2906`），且必须在 `dm_suspended_md(md)` 为真时才允许替换，否则直接返回 `-EINVAL`（通过 `map = ERR_PTR(-EINVAL)` 默认值体现）。
  2. 换表优先复用旧 limits：若新表没有数据设备（如 dm-mpath 所有路径消失），保留旧 limits 而非重新计算（`drivers/md/dm.c:2881-2892` 注释原话："This helps multipath with queue_if_no_path..."）。
  3. `do_resume` 里，换表失败时把 `new_map` 还给 hash cell 而不是直接销毁，允许用户态重试（`drivers/md/dm-ioctl.c:1186-1202`）。
  4. 旧表的销毁（`dm_table_destroy(old_map)`）推迟到 `dm_swap_table` 完成 RCU 同步之后，注释原话："Since dm_swap_table synchronizes RCU, nobody should be in read-side critical section already."（`drivers/md/dm-ioctl.c:1233-1238`）。
- **强制手段**：`dm_suspended_md`/`suspend_lock` 的组合在代码层面强制了"先挂起才能换表"；RCU 同步保证内存安全，不依赖驱动自律。
- **典型实现者**：`drivers/md/dm-linear.c`（最简单的 target，ctr/dtr/map 三件套）、`drivers/md/dm-mpath.c`（更复杂，涉及 path_selector 换表）。
- **复现计数**：dm 专属的单一实现，但与 08.5（queue_limits 两阶段提交）、08.3（冻结）共享"先静默、再原子替换、再恢复"的母题，构成模式级复现。
- **7.0 现状**：稳定；`dm_calculate_queue_limits`/`blk_stack_limits` 的调用表明 limits 计算已与 queue_limits 新 API 对齐。
- **业务类比**：灰度发布/配置热切换——先把服务置于"draining"状态（不接新请求，等老请求处理完），原子切换配置版本，再恢复接受新请求；换表失败要把"候选版本"退回去而不是丢弃，供下次重试。正对应 README 空白中的"对象生命周期"与"跨步骤的补偿回滚"。
- **与其它形状的关系**：复用 08.3 的"静默"思想，复用 08.5 的"计算后原子提交"思想，是两者在更高抽象层（逻辑设备而非物理队列）的组合应用。
- **置信度**：高。

## 种子假设核对

| 种子 | 结论（证实/部分证实/证伪） | 证据 | 说明 |
|---|---|---|---|
| 1 bio 完成回调与克隆/拆分/汇合 | 证实 | `block/bio.c:335-386`、`include/linux/bio.h:660` | `bi_end_io`/`bi_private`/`bio_chain`/`__bi_remaining` 均在 7.0 存在，字段名未变 |
| 2 blk_mq_ops 契约与调用顺序 | 证实 | `include/linux/blk-mq.h:576-687`、`block/blk-mq.c:1159-1394` | ops 表、`blk_status_t`、`blk_mq_rq_to_pdu`/`cmd_size` 均在，调用顺序 start→complete/end 符合描述 |
| 3 tag 有界背压 | 证实 | `block/blk-mq-tag.c:137-196` | sbitmap_queue + 等待队列机制符合描述 |
| 4 可插拔电梯，sysfs 切换 | 证实 | `block/elevator.c:498,562` | `elv_register`/`elevator_switch` 均存在 |
| 5 plug 批处理 | 未深入核对（超出会话工具调用预算），仅间接见于 blk-mq.c 注释 | `block/blk-mq.c:1396-1398`（提到 plug queue） | 建议后续专门核实 `blk_start_plug`/`blk_finish_plug` 的具体行号 |
| 6 rq_qos 钩子栈，wbt/iocost/iolatency 共用 | 部分证实 | `block/blk-rq-qos.h:37-49`；`ls block/` 显示 `blk-iocost.c`、`blk-iolatency.c` 存在 | 任务文件清单未列出 iocost/iolatency，但它们确实存在且复用同一 `rq_qos_ops`，是种子之外的强化证据 |
| 7 冻结 percpu_ref + 静默 | 证实，但 API 改名/新增 | `block/blk-mq.c:163-306` | `blk_mq_freeze_queue`→`blk_mq_freeze_queue_nomemsave`，新增 `*_non_owner`/`*_nomemrestore` 变体；`quiesce` 保留原名 |
| 8 queue_limits 原子更新 | 证实 | `include/linux/blkdev.h:1075-1096`、`block/blk-settings.c:548-609` | start_update/commit_update/validate_limits/stack_limits 四件套均存在，另新增 `commit_update_frozen` |
| 9 device-mapper target_type 与 DM_MAPIO_* | 证实 | `include/linux/device-mapper.h:198-228,710-714` | 槽位、裁决常量均在，`DM_MAPIO_REQUEUE`/`DELAY_REQUEUE` 复用 `DM_ENDIO_*` 常量 |
| 10 md personality 注册接口名字 | **部分证伪（已改名）** | `drivers/md/md.h:50,746-789,896-897`、`drivers/md/md.c:8986-8996` | `struct md_personality` 名字保留，但注册函数已从推测的 `register_md_personality` 重构为 `register_md_submodule`/`unregister_md_submodule`，统一用 `struct md_submodule_head` 做公共链表头，是比旧版更通用的注册表设计 |
| 11 SCSI 三层架构 | 证实（未逐层展开） | `drivers/scsi/scsi_lib.c`、`drivers/scsi/hosts.c`、`drivers/scsi/sd.c` 文件本身即三层划分 | 未单独深入三层接口清单，权作结构性证实 |
| 12 SCSI EH 升级阶梯 + libata softreset→hardreset | 证实 | `drivers/scsi/scsi_error.c:2235-2246`、`drivers/ata/libata-eh.c:2824-3034` | 两处均核实到具体代码 |
| 13 scsi_device_set_state 显式转移表 | 证实 | `drivers/scsi/scsi_lib.c:2508-2626` | 外层按新状态、内层按旧状态、非法 goto illegal 返回 -EINVAL |
| 14 nvme_change_ctrl_state 转移表 | 证实 | `drivers/nvme/host/core.c:557-650` | 写法同构于 SCSI，但失败语义是静默返回 false |
| 15 timeout 返回 BLK_EH_DONE/RESET_TIMER | 证实 | `include/linux/blk-mq.h:306-316` | 枚举仅两值，符合描述 |
| 16 quirk 表（scsi_devinfo/nvme/libata） | 证实 | `drivers/scsi/scsi_devinfo.c:21-54`、`drivers/nvme/host/pci.c:4061` | 三个独立 quirk 表均存在；libata 的 `ATA_HORKAGE_*` 位标志经 grep 确认多处使用 |
| 17 blk-crypto fallback | 证实 | `block/blk-crypto-fallback.c:144,185,489` | `blk_crypto_fallback_bio_prep`/`encrypt_endio` 存在 |
| 18 分区解析器链 check_part[] | 证实，细节名字不同 | `block/partitions/core.c:16-46` | 数组名确为 `check_part[]`，但源文件是 `partitions/core.c` 而非任务假设的 `check.c`（后者在 7.0 中已不存在/已重命名） |
| 19 ublk 转交用户态 | 证实 | `drivers/block/ublk_drv.c:764,1548-1570` | 经 io_uring_cmd 通道回传 I/O 结果 |
| 20 multipath path_selector_type 可插拔 | 证实 | `drivers/md/dm-path-selector.h:45-65` | create/destroy/add_path 槽位齐全 |
| 21 flush 状态机 REQ_FSEQ_* | 证实 | `block/blk-flush.c:79-182` | 位掩码序列与描述一致 |
| 22 bio_set + mempool 内存压力保证前进 | 证实 | `include/linux/bio.h:671-691`、`block/bio.c:1931-1975` | `bioset_init` 内部用 `mempool_init_slab_pool`，并额外有 `rescue_workqueue` 兜底 |

## 种子之外的发现

1. **blk_mq_end_request_batch 的批量完成路径**（`block/blk-mq.c:1197-1245`）：为了减少逐请求释放 tag 的开销，新增了按 32 个一批（`TAG_COMP_BATCH`）聚合释放 tag 的 `blk_mq_flush_tag_batch`，是对"完成路径"形状的性能优化变体，值得作为"批处理收尾"的独立小模式记录。
2. **iocost/iolatency 复用 rq_qos_ops 但不在任务清单内**：`block/blk-iocost.c`、`block/blk-iolatency.c` 的存在说明 rq_qos 钩子栈的复现计数应从"wbt+throttle"扩展到至少4个实现者，比种子假设更强。
3. **md 的注册表从"旧式" personality 链表重构为 `md_submodule_head` 统一类型**：这是一个跨子系统注册表模式趋同演化的信号——后续若要写"可插拔策略注册表"形状规格卡，md.c 这次重构本身就是一个很好的"形状固化"证据。

## 本分区特别问题的回答

**SCSI EH 升级阶梯**：阶梯顺序为 STU（`scsi_eh_try_stu`/`scsi_eh_stu`，`drivers/scsi/scsi_error.c:1527,1556`）→ device reset（`scsi_eh_bus_device_reset:1622`）→ target reset（`scsi_eh_target_reset:1684`）→ bus reset（`scsi_eh_bus_reset:1746`）→ host reset（`scsi_eh_host_reset:1818`）→ offline（`scsi_eh_offline_sdevs:1857`），由 `scsi_eh_ready_devs`（`:2235-2246`）用嵌套 `if (!xxx(...))` 串联。每一级：成功的命令从 `eh_work_q` 摘除，失败/未处理的留在 `eh_work_q` 交给下一级；全部到达最后一级仍失败则调用 `scsi_eh_offline_sdevs`。底层驱动要填的槽位是 `struct scsi_host_template` 里的 `eh_abort_handler`/`eh_device_reset_handler`/`eh_target_reset_handler`/`eh_bus_reset_handler`/`eh_host_reset_handler`（文档 `Documentation/scsi/scsi_eh.rst` 原话："Callbacks may be omitted and omitted ones are considered to fail always."），未填的槽位等价于该级永远失败，自动跳到下一级。

**dm 换表原子性**：`do_resume`（`drivers/md/dm-ioctl.c:1149`）编排整个流程：若当前未挂起则先 `dm_suspend`；`dm_swap_table`（`drivers/md/dm.c:2857`）在持有 `md->suspend_lock` 且已核实 `dm_suspended_md(md)` 为真的前提下才执行 `__bind` 替换内部 `map` 指针；随后 `do_resume` 调 `dm_resume` 把设备切回运行态。原子性保证来自三层：(a) `suspend_lock` 互斥保证同一时刻只有一个换表流程；(b) 只有在"静默"态（无在途 dispatch）才允许换表，避免半新半旧地处理同一批 I/O；(c) 旧表对象的销毁推迟到 RCU 宽限期之后（`dm-ioctl.c:1233-1238` 注释），避免正在读旧表的路径出现 use-after-free。换表失败时新表会被归还到 hash cell 的 `new_map` 槽位而不是丢弃，支持用户态重试。

**scsi_device_set_state vs nvme_change_ctrl_state 对比**：两者的编码方式完全同构——外层 `switch(new_state)`，内层 `switch(old_state)`，合法来源态逐条列出。差异在非法转移的处理：SCSI 的内层 `default` 分支 `goto illegal`，集中到函数末尾打印 `sdev_printk` 日志并返回 `-EINVAL`（`drivers/scsi/scsi_lib.c:2617-2625`）；NVMe 的内层 `default: break;` 什么也不做，外层循环走完后 `changed` 仍为 `false`，函数返回 `bool`，**不打日志、不区分"非法"与"同状态"之外的任何语义**，调用方必须自行决定是否视为错误（`drivers/nvme/host/core.c:627-629,637-638`）。即 SCSI 把"非法转移"当成需要诊断的异常，NVMe 把它当成"这次尝试没有发生"的正常控制流分支（常用于 `nvme_wait_reset` 这种轮询等待场景，`drivers/nvme/host/core.c:656-662`）。

**最小 blk-mq 驱动骨架（null_blk）**：真实代码见 08.1 形状实例，关键的"由形状决定"的行是：`blk_mq_rq_to_pdu(rq)` 取私有区（`main.c:1622`）、`blk_mq_start_request(rq)` 必须在真正处理前调用（`main.c:1692`）、返回 `BLK_STS_RESOURCE`/`blk_mq_requeue_request` 的二选一路径处理资源不足（`main.c:1673-1683`）、`timeout` 回调区分 poll 队列和普通队列但统一返回 `BLK_EH_DONE`（`main.c:1619-1650`）、以及 `blk_mq_ops` 表本身的字段选择（`main.c:1748-1756`）。这五处是任何新 blk-mq 驱动都绕不开、写法高度约束的位置。

## 本分区最值得产品化的 3 个形状及理由

1. **08.6 表驱动的显式状态机（双写法对比版）**：比仓库现有的 statemachine 形状更进一步——它同时提供"严格报错"和"静默失败"两种模板，适合在形状规格卡里让使用者按业务对错误容忍度选择变体，直接填补 README 提到的"对外接口的版本演进"类空白的一个子问题（状态机容错策略）。
2. **08.3 冻结/静默两级门禁**：对应业务系统里"维护窗口"类需求（先排空在途、再做变更、再放量），是 README 空白清单里"对象生命周期"与"配额与背压"两项的直接内核样本，且证据充分、强制手段明确（percpu_ref + WARN_ON）。
3. **08.4 可插拔策略注册表**：三个独立子系统各自实现、写法高度一致，直接对应 README 空白里"按 key 选择实现的注册表"，且比现有三个形状都更贴近"策略模式"，适合做成一个通用的"策略注册表"形状卡（注册、按名查找、运行时切换、构建期冲突检测）。

## 未完成/不确定部分

- plug 批处理（`blk_start_plug`/`blk_finish_plug`）未单独核实具体行号与不变式，仅见间接引用，建议后续补查。
- SCSI 三层接口（`scsi_mid_low_api.rst`）与 `scsi_host_template` 完整槽位清单未逐项展开，仅核实了 EH 相关槽位。
- queue_limits 复现性仅有一个实现文件，置信度定为"中"，若后续找到驱动层直接调用 `queue_limits_commit_update` 的更多独立样本可提升置信度。
