<!-- 由 tools/build_skill.py 从 shapes/S12-escalation-ladder.md 生成，不要手改。原文：https://github.com/amwtke/x-shape/blob/master/shapes/S12-escalation-ladder.md -->

# S12 升级阶梯（Escalation Ladder）

> **一句话**：为同一个目标，按代价和影响面递增排好一串手段；引擎先用最便宜的，每一级之后重新检查目标，没达成才升级，最后一级是明确的终局动作。
> **属于**：[X07 重试与升级](X07-retry-and-escalate.md)｜**填补的空白**：—（部分覆盖「配额背压」的失败侧，但不是它的主构形）｜**证据**：6 个独立子系统（内存分配、SCSI 错误恢复、PCI 错误恢复、USB 枚举、路径查找、io_uring 执行），置信度 高
> **来源笔记**：z05 05.1、05.3、05.7、特别问题 1；z08 08.7；z12 12.8、12.17、特别问题 3；z02 02.9；z18 18.9；z07 7.2；z10 10.12；z21 21.3

## 1. 什么时候用

- 业务文档写「先重试，再切备用通道，再转人工」。
- 写「告警先通知值班，没人响应升级给主管，再不行升级到负责人」。
- 写「客服工单先机器人处理，不行转一线，再不行转专家，最后转投诉」。
- 写「先用便宜的办法，不行再用贵的办法，每一步之后看问题解决了没有」。
- 写「不同调用方允许走到的级别不同」，例如批量任务只许重试，交易链路才许切换通道。
- 写「所有办法都用完仍不行，要有明确的收尾（下线、报错、转人工）」。

**不适用的情况，以及容易混淆的构形**

- 候选者只回答「这单是不是我的」，认领者负责到底：用 **S04 认领链**。S12 的每一级都真的动手，目标没达成就接着升级；S04 回答「谁来处理」，S12 回答「怎么解决」。
- 失败后把整个单元原样重做，不换手段：用 **S13 乐观重试环**。S12 每升一级换一种代价更高的手段。
- 有几个前提步骤要按顺序做完，失败要回滚：用 **S08 可逆步骤梯**。S12 的各级是同一目标的备选，不是同一流程的先后环节。
- 按指标分档做不同响应，档位由当前数值决定而不是由上一级的失败决定：属 **S23 规则表**，不选 S12。
- 要把「撤销一次」和「永久关闭」分开提供给调用者选：这是并列的两个操作，调用者自己选级别，不是 S12（见第 8 节对线程池取消接口的说明）。

## 2. 构形

### 框架这边：固定的流程（业务代码不能改）

1. 调用者只交上来两样东西：要达成的**目标**，以及一组**约束**（允许哪些级别、能花多少预算）。调用者不指定从哪一级开始，也不指定下一级。
2. 引擎先用最便宜的一级（常称快路径），然后立即检查目标。
3. 目标没达成：引擎按声明顺序取下一级，先看**准入条件**（约束允许吗？预算还有吗？前置条件成立吗？）。不允许的级别被跳过，不是被调用者越过。
4. 执行该级，一级内可以按自己的预算重试若干次，之后必须给出三类结果之一：**已解决**、**未解决**（升级）、**放弃**（不再往上，直接终局）。
5. 每一级之后，**不论级自己怎么说**，引擎都重新检查目标。以目标检查为准，不以级的自报为准。
6. 已解决：引擎记录是哪一级解决的，返回。放弃：直接进入终局。未解决：回到第 3 步。
7. 最后一级是显式的终局动作（下线、报错、转人工），它自己不再升级。
8. 全局预算（总时限、总次数）由引擎持有，耗尽即进入终局，不管走到了哪一级；正在跑的那一次也要按总时限掐断，不能等它自己回来。

### 业务这边：要填的扩展点

| 扩展点 | 含义 | 必填 | 缺省时引擎怎么做 | 调用时机与上下文 |
|---|---|---|---|---|
| 目标检查 | 判断目标是否已达成 | 是 | 无缺省；缺了就无法决定是否升级 | 每一级之后由引擎调用，必须无副作用 |
| 各级动作 | 这一级具体做什么 | 是（至少一级加终局） | 未实现的级别视为「未解决」，继续升级（`Documentation/scsi/scsi_eh.rst:213`「Callbacks may be omitted and omitted ones are considered to fail always」） | 引擎按序调用，入参是 Context |
| 级别的准入条件 | 哪些约束位允许进入这一级 | 否 | 缺省为总是允许 | 进入每级之前 |
| 级别的重试预算 | 本级最多试几次，每次间隔 | 否 | 缺省一次 | 在本级内由引擎计数；动作里（含所用的 SDK）不再自己重试，否则实际次数是两层相乘 |
| 单次时限 | 本级一次动作最多等多久：同步调用的超时，或异步等结果的时长 | 是（每个非终局级） | 无缺省，缺则 `build()` 失败 | 每次执行动作时，实际取它和总时限剩余中较小的那个 |
| 级的查结果 | 超时或重启后，弄清那一次到底办没办成（能关单的先关单）；自带时限，也算在总时限里 | 否 | 当作查不清（R11） | 一次结果不明之后、执行不可逆动作之前 |
| 总预算 | 总时限；总次数可以另设 | 总时限必填 | 无缺省，缺则 `build()` 失败；总次数缺省不设 | 从发起那一刻起由引擎计 |
| 终局动作 | 全部手段用尽后的收尾 | 是 | 无缺省，缺则 `build()` 失败 | 最后一级或预算耗尽时 |
| 约束位定义 | 调用者能声明的能力集合 | 是 | 缺省为空集合，即只允许最便宜的一级 | 调用者在发起时传入 |

### 设计旋钮

1. **阶梯写成顺序代码还是一张表**：SCSI 恢复是一个函数里的嵌套判断（`scsi_eh_ready_devs`，`drivers/scsi/scsi_error.c:2235-2246`）；页分配是 约 285 行函数里的 `goto` 图（`__alloc_pages_slowpath`，`mm/page_alloc.c:4710-4994`，顺序隐含在标签里，不可检查）；USB 枚举是循环加半程的 `if`（`PORT_INIT_TRIES`，`drivers/usb/core/hub.c:5458, 5605`）。内核里没有一个例子是表。业务系统应写成表（迁移新增）。
2. **每级的准入条件**：页分配用调用者的标志位逐级打开或关闭（无「可直接回收」标志的请求在 `mm/page_alloc.c:4836-4838` 直接放弃，`can_direct_reclaim` 与 `goto nopage`）；SCSI 靠驱动是否实现了该级的回调。
3. **重试预算**：每级自己有（USB `PORT_INIT_TRIES` 4 次，`drivers/usb/core/hub.c:2889, 2896`）；全局一份（SCSI 的 `eh_deadline`，`drivers/scsi/scsi_error.c:98`）；按「有没有进展」判断而不是固定次数（页分配 `should_reclaim_retry`，`mm/page_alloc.c:4600, 4906`；内存组上限的 `MAX_RECLAIM_RETRIES` 为 16，`mm/internal.h:610`）。
4. **升级的判据**：目标没达成（SCSI：待处理列表非空；页分配：没拿到页）；或这一级报了特定错误（路径查找：`-ECHILD` 才退到下一级，`-ESTALE` 才强制重新校验，`fs/namei.c:2839-2843`；io_uring：只有 `-EAGAIN` 才降级，`io_uring/io_uring.c:1605`）。
5. **升级还是降级**：SCSI、页分配是「代价递增」；路径查找、io_uring 是「从乐观快路径退到保守慢路径」，每一级都重做同一件事，代价和确定性一起上升。业务上两者都套这个骨架，但要在定义里写明每级的代价标签。
6. **终局动作**：把设备下线（SCSI）；通知所有参与方永久失败（PCI）；记日志并返回空（页分配）；关闭端口并报错（USB）；杀进程（内存不足的 OOM 一级，`__alloc_pages_may_oom`，`mm/page_alloc.c:4937`）。
7. **是否允许「死循环」特例**：页分配对声明「不许失败」的请求在终局处无限重试（`if (unlikely(nofail))` 与 `goto retry`，`mm/page_alloc.c:4966-4987`）。这是显式的例外，不是缺省。

### 落地时要定的事
这张卡是从内核总结的。内核进程不会中途消失，没有数据库事务，通常也只有一个实例，所以上面的流程没有提下面这几件事。业务系统落地时要逐项定下来。每一条都有检查器穷举给出的反例，见 [formal/X07-retry-and-escalate.md](https://github.com/amwtke/x-shape/blob/master/formal/X07-retry-and-escalate.md)。

| 要定的事或要补的要求 | 类别 |
|---|---|
| 升到第几级的进度要落盘，不然重启后不可逆操作可能重做；本级已试次数、总次数、总时限的起点要跟它一起落盘（这半句检查器没建模） | 落地时要定 |

**几个数之间要算得拢**。次数、间隔、单次时限、总时限、总次数，每个单看都合规，配在一起照样出事。

- **没有单次时限，总时限守不住**：`实际等多久 = min(单次时限, 总时限剩余)`。总时限 10 分钟，切备用通道那次对方挂住 45 分钟，引擎只在级与级之间看预算，第 45 分钟才转人工。对外承诺的最长时长是 `总时限 + 终局动作耗时`；异步等结果、靠定时扫描发现到点的，再加一个扫描间隔；掐不断的动作，再加它多跑的时间。内核的 SCSI 恢复在命令之间看总期限（`scsi_host_eh_past_deadline`，`drivers/scsi/scsi_error.c:1377`），在途的那条命令另有自己的时限（`eh_timeout`，`:1448`），没有取两者较小值，所以总期限到了，在途那条命令还会接着跑完自己的时限（主机复位一级则根本不看期限）。
- **前面各级加起来不能吃光总时限**：`总时限 ≥ Σ各非终局级 [次数 × 单次时限 + （次数 − 1） × 间隔]`，异步的级每次再加一个扫描间隔，有查结果的再留出查的时间；设了总次数的，`总次数 ≥ Σ各非终局级次数`。总时限 10 分钟、原通道试 2 次每次最多 5 分钟，原通道一挂住，备用通道就永远轮不到，而这正是最需要它的时候。告警同理：值班人、主管、负责人三级各等 15 分钟，总时限 30 分钟，负责人那一级走不到。故意让总时限截断的，在定义里写明哪几级可能走不到。
- **重启不能把数清零**：级号、本级已试次数、总次数、总时限起点一起落盘，次数在动作发出去之前记。只记「第 2 级」：备用通道限 1 次，扣款发出后进程没了，重启后从 0 数起，再扣一次；每 9 分钟重启一次、总时限 10 分钟，则永远到不了终局。

## 3. 唯一写法规则

| 编号 | 规则 | 内核证据 | 内核里谁来检查 |
|---|---|---|---|
| R1 | 级别顺序只在一处声明 | SCSI 顺序只写在 `scsi_eh_ready_devs`（`drivers/scsi/scsi_error.c:2235-2246`）；USB 的升级点只写在 `drivers/usb/core/hub.c:5605`（`PORT_INIT_TRIES`）。违例：页分配的顺序散在 `goto retry/restart/nopage` 里（`mm/page_alloc.c:4744, 4796, 4953`） | 仅约定；页分配的 `gfp_to_alloc_flags` 位值相等由 `BUILD_BUG_ON` 守护（`BUILD_BUG_ON(__GFP_HIGH != ... ALLOC_MIN_RESERVE)` 与 `__GFP_KSWAPD_RECLAIM`，`mm/page_alloc.c:4505-4506`，独立核对已确认） |
| R2 | 调用者只表达约束，不选级别、不跳级 | 页分配调用者只传标志位，由 `gfp_to_alloc_flags` 算出每级是否开启（`mm/page_alloc.c:4770`）。违例：io_uring 的 `IOSQE_ASYNC` 让调用者直接跳到线程池（对应请求标志 `REQ_F_FORCE_ASYNC`，`io_uring/io_uring.c:1041, 1509`，`include/uapi/linux/io_uring.h:163` 定义 `IOSQE_ASYNC`）；路径查找的个别调用方在引擎返回错误后自己追加 `LOOKUP_REVAL` 重试（`retry_estale`，`filename_mknodat` 内的 `fs/namei.c:5168-5170`），升级由调用方而不是引擎驱动 | 约束位是类型化标志（笔记 05.3，`gfp_t` 为 `__bitwise`，`include/linux/types.h:163`，未复核）；跳级仅约定，违例是有意保留的逃生口 |
| R3 | 每级返回三类结果：已解决、未解决、放弃 | SCSI 每级返回 `SUCCESS / FAILED / FAST_IO_FAIL`，`FAST_IO_FAIL` 即放弃，直接收尾该命令（`drivers/scsi/scsi_error.c:1818-1850`）；PCI 返回 `PCI_ERS_RESULT_RECOVERED / NEED_RESET / DISCONNECT`，由 `merge_result` 合并（`drivers/pci/pcie/err.c:24-46`） | 枚举返回类型；未实现的扩展点按「恒失败」处理（`!hostt->eh_device_reset_handler` 与 `!hostt->eh_abort_handler` 时 `return FAILED`，`drivers/scsi/scsi_error.c:1013, 1042`） |
| R4 | 每一级之后必须重新检查目标，以检查结果为准 | SCSI 复位之后用测试单元就绪命令逐设备验证，通过才算恢复（`scsi_eh_test_devices`，`drivers/scsi/scsi_error.c:1478-1518`，由目标复位、总线复位、主机复位三级的尾部调用，`:1737, 1809, 1849`；启动单元与设备复位两级未逐行核对）；页分配每级后再取一次页（`get_page_from_freelist`，`mm/page_alloc.c:4805`，`4846` 起） | 引擎内单点实现（SCSI）；页分配是人工保持，仅约定 |
| R5 | 终局动作显式，且只有一个 | SCSI `scsi_eh_offline_sdevs`（`drivers/scsi/scsi_error.c:1857-1876`）；PCI `failed:` 标签（`drivers/pci/pcie/err.c:291-296`）；USB 失败后的 `hub_port_disable`（`drivers/usb/core/hub.c` 的 `done:` 标签，`:5621`） | 仅约定 |
| R6 | 每级的重试有预算、每次动作有时限，预算耗尽必须升级或终局，不得无限循环；已用掉的次数和总时限起点重启后不清零 | `MAX_RECLAIM_RETRIES`（`mm/internal.h:610`，用于 `mm/memcontrol.c:2359`）；USB `PORT_INIT_TRIES`（`drivers/usb/core/hub.c:2889`）；SCSI 超过 `eh_deadline` 后（`scsi_host_eh_past_deadline`）逐命令 abort、取感知数据和各复位级直接跳过（`drivers/scsi/scsi_error.c:156, 176, 1377`，另见 `:1564, 1631, 1698, 1763`；主机复位一级 `scsi_eh_host_reset` 内没有此检查）。单次时限：恢复用的测试命令带 `eh_timeout`（`drivers/scsi/scsi_error.c:1448`），由 `wait_for_completion_timeout` 等待（`:1249`）。显式例外：`__GFP_NOFAIL`（`mm/page_alloc.c:4966-4987`） | 常量加引擎内计数；例外靠入口合法性检查（`WARN_ON_ONCE(!can_direct_reclaim)`，`mm/page_alloc.c:4730-4742`，独立核对已确认）；落盘不清零为**迁移新增**，靠重启用例检查 |
| R7 | 升级只能扩大影响面或代价，不能缩小 | SCSI 顺序为取感知数据、启动单元、设备复位、目标复位、总线复位、主机复位、下线（`scsi_eh_bus_device_reset` 到 `scsi_eh_offline_sdevs` 的嵌套，`drivers/scsi/scsi_error.c:2240-2245`），影响面单调扩大；PCI 先 `mmio_enabled`、再复位、再 `slot_reset`（`drivers/pci/pcie/err.c:244-267`） | 仅约定（顺序写死在代码里） |
| R8 | 阶梯里的不可逆动作必须在准入条件里挂上调用者约束 | 页分配的 OOM 一级内，不带「可进文件系统」标志的请求不会杀进程，但 memcg OOM 例外（`!(oc->gfp_mask & __GFP_FS) && !is_memcg_oom(oc)`，`mm/oom_kill.c:1146-1150`）；高阶请求和带 `__GFP_RETRY_MAYFAIL` 的请求跳过 OOM（`PAGE_ALLOC_COSTLY_ORDER`，`mm/page_alloc.c:4106-4126`） | 引擎内判断 |
| R9（迁移新增） | 每次解决要记录「由第几级解决」，每级进入和失败各记一笔 | 内核只有日志：SCSI `Sending HRST` / `HRST failed`（`drivers/scsi/scsi_error.c:1832, 1845`）、USB `attempt power cycle`（`drivers/usb/core/hub.c:5606`）；没有统一的「解决级别」计数 | 迁移新增，引擎统一写指标 |
| R10（迁移新增） | 阶梯定义里每级必须标注代价和影响面，且序列单调 | 内核里不存在这个标注，顺序靠作者自觉 | 迁移新增，`build()` 校验 |
| R11（迁移新增） | 超时或重启后没记到结果的那一次是结果不明（可能晚到才办成）：查清它没办成才能执行不可逆的级（含本级再试；对方按同一个键去重、且没超过对方的保留期（[S44](S44-backoff-retry.md) 硬规则 2）的本级再发除外），查不清按「放弃」进终局。对方明说失败或已关单才算查清，只答「查无此单」不算：原来那次可能还在路上（另见 [S44](S44-backoff-retry.md) R10） | 内核里没找到对应做法 | **迁移新增**，用例检查：让一次动作超时且查不到结果，断言不可逆的级没有被执行 |

## 4. 内核实例
<!-- example:begin -->
源码走读（框架的固定流程、一个实现者写了什么、写错了谁来拦；代码逐字摘录并经脚本核对）：[examples/S12-escalation-ladder.md](https://github.com/amwtke/x-shape/blob/master/shapes/examples/S12-escalation-ladder.md)
<!-- example:end -->


| 子系统 | 引擎在哪 | 扩展点是什么 | 规模 | 证据 |
|---|---|---|---|---|
| 页分配慢路径 | `mm/page_alloc.c:4710-4994` 的 `__alloc_pages_slowpath` | 调用者的标志位决定哪些级开启：唤醒后台回收、保留内存、直接回收、压缩、杀进程 | 约 20 步（笔记逐行表，本卡核对了主要入口） | `:4799` 唤醒（`wake_all_kswapds`）、`:4846` 直接回收（`__alloc_pages_direct_reclaim`）、`:4853` 压缩（`__alloc_pages_direct_compact`）、`:4906` 重试判断（`should_reclaim_retry`）、`:4937` OOM（`__alloc_pages_may_oom`）、`:4953-4994` 终局（`nopage:`） |
| 内存组记账（同一骨架的另一处，计入「内存」子系统） | `mm/memcontrol.c:2355-2475` 的 `try_charge_memcg` | 取库存、记账、回收、清库存、重试、OOM、强制放行 | 一个函数 | `:2370-2471`，`MAX_RECLAIM_RETRIES` 在 `mm/internal.h:610` |
| SCSI 错误恢复 | `drivers/scsi/scsi_error.c:2235-2246` 的 `scsi_eh_ready_devs`，由 `scsi_unjam_host` 在 `:2324-2325` 先取感知数据再调用 | 主机模板里五个复位回调；未实现即失败 | 7 级：取感知数据、启动单元、设备复位、目标复位、总线复位、主机复位、下线 | `drivers/scsi/scsi_error.c:1360`（`scsi_eh_get_sense`）、`:1556`（`scsi_eh_stu`）、`:1622`（`scsi_eh_bus_device_reset`）、`:1684`（`scsi_eh_target_reset`）、`:1746`（`scsi_eh_bus_reset`）、`:1818`（`scsi_eh_host_reset`）、`:1857`（`scsi_eh_offline_sdevs`） |
| PCI 错误恢复 | `drivers/pci/pcie/err.c:210-299` 的 `pcie_do_recovery` | 驱动的 `error_detected / mmio_enabled / slot_reset / resume`，返回投票码，引擎用 `merge_result` 合并 | 87 个文件定义了 `struct pci_error_handlers` 变量，其中 79 个设置了 `.error_detected`（独立核对在内核根目录 `rg -l` 实测，原写 91 个，口径不明） | `drivers/pci/pcie/err.c:238-298`，合并 `:24-46` |
| USB 设备枚举 | `drivers/usb/core/hub.c:5390` 起的 `hub_port_connect` | 无扩展点，常量阶梯：4 次外层尝试，第 2 次之后电源循环，内层还有复位、取描述符、设地址各自的重试 | 仅 USB，常量 5 个（`PORT_RESET_TRIES` 等，`drivers/usb/core/hub.c:2885-2896`，`CONFIG_USB_FEW_INIT_RETRIES` 两套取值） | `drivers/usb/core/hub.c:5458`（`PORT_INIT_TRIES` 循环）、`:5605-5611`（`attempt power cycle`）、`:5618-5621`（`unable to enumerate USB device`，`done:`） |
| 路径查找 | `fs/namei.c:2831-2850` 的 `filename_lookup`，另有 `:2881-2885`（`path_parentat`）、`:4865-4869`、`:4889-4893`（`path_openat`）同形三处 | 无扩展点，标志位 `LOOKUP_RCU`、无标志、`LOOKUP_REVAL` 三级 | 4 处同形调用 | `-ECHILD` 退到引用计数遍历，`-ESTALE` 强制重新校验 |
| io_uring 执行 | `io_uring/io_uring.c:1602-1642` 的 `io_queue_async`、`io_queue_sqe` | 无扩展点：先非阻塞执行，`-EAGAIN` 则装 poll，装不上才交线程池 | 3 级 | `:1613-1624` |

**弱实例与不选的**

- **热管理**（`drivers/thermal/thermal_core.c:470-487`）：温度阈值表按温度排序（`thermal_trip_crossed`），越过 critical 阈值才走关机（`handle_critical_trips` 调 `tz->ops.critical`，`:405-414`），中间由 `step_wise` 治理逐步限速（`step_wise_manage`，`drivers/thermal/gov_step_wise.c:117-139`）。档位由当前温度决定，不是上一级失败，更接近 S23，不计为 S12 实例。（笔记 10.12 说「按阈值温度排序，不是按类型」，与源码一致。）
- **NFSv4 错误处理**（`nfs4_do_handle_exception`，`fs/nfs/nfs4proc.c:503-669`）：把错误码翻译成「延时、等恢复、重试」三个意图位，软挂载下重试有次数上限（`NFS_MOUNT_SOFTERR`，`:630`）。是「按错误码选动作」，不是代价递增，只作为「升级判据可以是特定错误」的参照。
- **工作队列的 cancel / disable**（`cancel_work` 在 `kernel/workqueue.c:4471`，`disable_work` 在 `:4550`）：调用者自己选哪一种，所以不是 S12（笔记 7.2 把它归入分级，这里不采纳）。
- **关机处理器**：见 S04 第 4 节，同样不采纳。

### 最小真实示例

SCSI 恢复阶梯，`scsi_eh_ready_devs` 在 `drivers/scsi/scsi_error.c:2235-2246`。构形决定的部分：顺序只在这里写一次（R1）；任何一级返回「已全部恢复」就停止，每级内部做自己的目标检查（R4）；最后一级是下线（R5）；这里没有 abort 一级，见第 8 节。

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
						scsi_eh_offline_sdevs(work_q,
								      done_q);
}
```

路径查找的三级则靠错误码触发（`filename_lookup` 里的 `path_lookupat`，`fs/namei.c:2839-2843`）：

```c
retval = path_lookupat(&nd, flags | LOOKUP_RCU, path);
if (unlikely(retval == -ECHILD))
	retval = path_lookupat(&nd, flags, path);
if (unlikely(retval == -ESTALE))
	retval = path_lookupat(&nd, flags | LOOKUP_REVAL, path);
```

## 5. 迁移到业务系统

### 业务元素到代码元素

| 业务文档里的元素 | 代码元素 |
|---|---|
| 「要解决的问题」（支付成功、告警被确认、工单关闭） | 目标检查函数，一个阶梯定义一个 |
| 「第一步先重试」「第二步切备用通道」 | 一行 `rung(...)`，业务名落在枚举上 |
| 「重试最多 2 次，间隔 3 秒」 | 该级的预算声明 |
| 「批量任务只许重试，不许切通道」 | 调用者传入的约束位，加该级的准入条件 |
| 「都不行就转人工」 | 终局动作，必填且唯一 |
| 「整个流程最多 10 分钟」 | 全局预算 |
| 「要能看到是第几级解决的」 | 引擎统一记录的解决级别和指标 |

### 落地草图

示意，不是定稿 API。

```java
enum Rung { RETRY_SAME, SWITCH_CHANNEL, MANUAL }            // 业务名落在枚举上
enum Cap  { SWITCH_CHANNEL }                                // 调用者能表达的约束
enum Outcome { SOLVED, UNSOLVED, GIVE_UP }                  // 每级只能返回这三种

static final Ladder<PayCtx> PAY_FAILED = Ladder.<PayCtx>builder("pay-failed")
    .goal(ctx -> ctx.isPaid())                              // 每级之后引擎自己调用
    .rung(Rung.RETRY_SAME, ctx -> ctx.retrySameChannel(),
          r -> r.budget(2, Duration.ofSeconds(3)).timeout(Duration.ofSeconds(10))
                .query(ctx -> ctx.closeSameChannelOrder())   // 超时后先关单，关成了才算没办成
                .cost(1).irreversible(false))               // 同一单号，渠道按单号去重
    .rung(Rung.SWITCH_CHANNEL, ctx -> ctx.payViaBackup(),
          r -> r.requires(Cap.SWITCH_CHANNEL).budget(1).timeout(Duration.ofSeconds(30))
                .cost(5).irreversible(true))
    .terminal(Rung.MANUAL, ctx -> ctx.openManualTicket())   // 终局，必填
    .totalBudget(Duration.ofMinutes(10))                   // 要盖得住 2×10+3+30 = 53 秒，另留关单时间
    .onSolved((ctx, rung) -> Metrics.solvedBy("pay-failed", rung))
    .build();                                               // 违规在这里抛 LadderDefinitionException

// 调用者只给约束，不选级别
LadderResult r = PAY_FAILED.run(new PayCtx(order, EnumSet.of(Cap.SWITCH_CHANNEL)));
```

### 定义构建期应检查的规则

- 阶梯至少一级加一个终局；终局只有一个，排在最后（R5）。
- 目标检查和终局动作都已提供（R4、R5）。
- 每级声明了代价，且代价序列单调不减；每级声明是否可逆（R7、R8、R10）。
- 每级有预算上限和单次时限，且总时限存在；总时限装得下各非终局级的次数、单次时限、间隔之和（异步的级另加扫描间隔），装不下的要写明哪几级可能走不到；设了总次数的不小于各级次数之和（R6，式子见第 2 节）。
- 所有约束位都有对应的级别使用，无悬空约束；没有任何约束时只允许第一级（R2）。
- 级别名称唯一；没有第二处再声明顺序（R1）。
- 不可逆的级别必须有准入约束位，不能「缺省允许」（R8）。

### 典型场景

- **支付失败**：先在原通道重试 2 次，再切备用通道，再转人工对账。切备用通道是不可逆动作，必须带约束位，批量扣款默认不带。
- **告警升级**：先通知值班人，超时未确认通知主管，再超时通知负责人；每级之后的目标检查是「是否已被确认」。
- **客服工单**：机器人、一线、专家、投诉专员。每级的预算是处理时限；每次解决要记录是哪一级，用来统计一线解决率。

## 6. 与其它构形的关系

**与 S04 认领链（互相指明区别）**

| 维度 | S12 升级阶梯 | S04 认领链 |
|---|---|---|
| 回答的问题 | 怎么解决 | 谁来处理 |
| 各项之间的关系 | 同一个目标的不同手段，代价递增 | 平行的不同候选，各管一类输入 |
| 每一项的动作 | 每一级都真的动手，有副作用和代价 | 候选只回答「是不是我的」，「不是我的」无副作用 |
| 什么时候往下走 | 动手之后目标没达成 | 候选说「不是我的」 |
| 一项结束之后 | 引擎重新检查目标，以检查结果为准 | 认领即整链结束，认领者负责到底 |
| 终局 | 最后一级是显式的终局动作 | 没人认领由引擎统一处理 |

判别办法：把这一串里的每一项单拿出来，如果它「动手」之后才知道有没有用，就是 S12 的一级；如果它「看一眼」就能回答归不归自己，就是 S04 的候选。

**与 MyLuncher（责任链）**：MyLuncher 的步骤是同一个流程的先后环节，默认全部执行，`ctx.isFinished()` 只是提前结束的开关（`survey/z00-existing-shapes.md:65-90`）。S12 的各级是同一目标的备选，下一级只在上一级没达成目标时才被使用，并且每一级之后由引擎重新检查目标。如果业务文档写「先校验，再扣款，再发通知」是 MyLuncher；写「扣款失败先重试，再切通道」是 S12。

**与 statemachine、pipeliner**：statemachine 管对象的状态流转，S12 可以作为其中一个迁移的动作实现（失败后在迁移内部走阶梯）；pipeliner 的节点之间是数据依赖，不是备选关系。**常一起用**：S13（每一级内部的重试）、S08/S09（升级到不可逆一级之前的回滚）、S25（调用者的约束位合并）、S19（把「解决级别」的审计放到边界统一记录）。**容易混淆**：S04（见上表）、S13（同手段重做，不升级）、S23（档位由数值决定，不看上一级结果）、S06（能力不够时用通用实现兜底，是静态协商，不是运行时升级）。

**与 S55 协作式停止**：要叫停一件长事、请停等不到再逐级升级时，第一级就是 [S55 协作式停止](S55-cooperative-stop.md)。

## 7. 给 coding agent 的约束

- **选型判据**：同一个目标，有多种手段，代价或影响面递增，且「前一手段没达成才用后一手段」，同时文档要求最后有明确收尾，才选 S12。若各项只是回答「是不是我的」，改选 S04；若只是同一手段重做，改选 S13。
- **硬规则**（每条可写成检查）：
  1. 阶梯只通过 builder 声明，业务代码里不得出现手写的 `if (!retry()) if (!switchChannel()) ...` 嵌套（grep 检查）。
  2. 级别枚举只在一个阶梯定义里被引用为顺序；调用方不得传入「起始级别」或「跳过某级」之类的参数，只能传约束位（API 里没有这种参数）。
  3. 每级返回 `Outcome` 三值枚举；不得用异常表示「未解决」。
  4. 目标检查函数必须无副作用，且由引擎在每级之后调用，业务级动作内不得自己判断「是否已达成」后提前返回成功。
  5. 必须声明终局动作和总时限；每个非终局级声明单次时限，实际等待取它和总时限剩余中较小的那个。
  6. 不可逆的级别必须声明 `requires(约束位)`。
  7. 每次解决必须记录解决级别；每次进入终局必须计数。
  8. 每级重试预算为有限常数；不得用 `while (true)`。例外必须在定义里显式声明（对应内核的「不许失败」特例）。级号、已试次数、总时限起点一起落盘，次数先记再发；级内动作不再套一层重试。
  9. 结果不明的一次之后，没查清它没办成（「查无此单」不算），不得执行不可逆的级；查不清返回 `GIVE_UP`。
- **验收办法**：每一级各一条用例，让前面各级全部失败，断言恰好走到这一级且记录的解决级别正确；一条「全部失败」用例，断言走终局且总预算生效；一条约束用例，不给某约束位，断言对应级别被跳过而不是被执行；一条「目标检查」用例，让某一级自报成功但目标未达成，断言引擎继续升级；一条预算用例，断言重试次数不超过声明值；一条挂起用例，总时限 10 秒、原通道 2 次各 2 秒（间隔 1 秒）、备用 1 次 3 秒，让每次都挂住 60 秒、查结果答「已关单」，断言备用通道仍被调用、终局在 10 秒内开始；同样的设置改答「查无此单」，断言备用通道没被调用、直接进终局；一条重启用例，备用通道发出后、记结果前杀掉进程，重启后断言它仍只被调过 1 次、总时限起点没变。

**通用规矩**：除了上面的硬规则，还要守每张卡都适用的两条，见 [通用规矩](common-rules.md)：G1 缺省从严，放宽要显式写；G2 撞名、缺项、写了不生效，都当场报错。本卡已有对应规则的以本卡为准。

## 8. 遗留问题

- **笔记与要点同源码不符，已按源码写**：
  1. 要点说 SCSI「7.0 没有 abort 一级」，对 `scsi_eh_ready_devs` 成立。但 abort 在 7.0 里仍然存在，只是在阶梯之前：命令超时时先走逐命令的 `scsi_abort_command`（`drivers/scsi/scsi_error.c:228`，调用点 `:374`），它由延迟工作执行（`scmd_eh_abort_handler`，`:147`），失败后返回 `FAILED` 才把命令交给错误恢复线程（`:245-250`）。笔记 08.7 标题里仍写 abort，与阶梯函数不符。另外阶梯前面还有「取感知数据」一级（`scsi_unjam_host`，`:2324-2325`），先于 `scsi_eh_ready_devs`，此卡把它算作第一级。
  2. 要点说路径查找「RCU-walk、ref-walk、REVAL 逐级回退」由 `-ECHILD` 触发：`-ECHILD` 只触发 RCU 退到 ref-walk；到 REVAL 的触发是 `-ESTALE`（`fs/namei.c:2840, 2842`）。
  3. PCI 不是纯阶梯：是否走 `mmio_enabled`、是否复位取决于驱动投票和通道状态（`drivers/pci/pcie/err.c:244-267`），不是每次都逐级升到底；它更像「先轻后重的阶段推进加投票合并」。第 3 节 R7 里用它举例时只取阶段顺序。
  4. io_uring 允许调用者用 `IOSQE_ASYNC` 直接跳到线程池，违反「调用者不能跳级」，已在 R2 里作为违例列出。
  5. 笔记 7.2（workqueue 分级关闭）和 10.12（thermal）、21.3（NFS）均不计入实例，理由见第 4 节。
- **证据偏弱**：（1）内核里没有表形式的阶梯，「写成表」和「代价标签、单调性检查」是迁移新增，没有内核对照。（2）USB 的「半程电源循环」只在一处出现，别处没有同类。（3）PCI 文件计数已按实测改为 87 / 79（见第 4 节）；`BUILD_BUG_ON` 位值守护和 `__GFP_NOFAIL` 入口检查的行号独立核对已确认，但它们在整条阶梯里起的作用未深究。（4）SCSI 启动单元与设备复位两级是否都在级内带目标检查，未逐行核对。（5）R9「记录解决级别」在内核里只有日志，没有统一计数。
- 本卡篇幅超过模板上限，原因是两个示例各需要说明其触发条件（错误码或返回值）。
- **独立核对改写的说法**：（1）R6 原写「SCSI 超过 `eh_deadline` 后各级直接跳过」，源码 `scsi_host_eh_past_deadline` 在 `drivers/scsi/scsi_error.c:156, 176, 1377, 1491, 1564, 1631, 1698, 1763` 出现，主机复位一级（`scsi_eh_host_reset`，`drivers/scsi/scsi_error.c:1818-1850`）没有 `scsi_host_eh_past_deadline` 检查，已改成准确范围。（2）R2 原把 `fs/namei.c:5168-5170` 当作「调用方直接上最后一级」，源码是 `filename_mknodat` 在拿到 `-ESTALE` 后用 `retry_estale` 加 `LOOKUP_REVAL` 重试，不是跳过前两级，已改写为「升级由调用方驱动」。（3）R8 原写不带 `__GFP_FS` 的请求不杀进程，`mm/oom_kill.c:1146-1150` 里有 `is_memcg_oom` 例外，已补。（4）R5 里 USB 的行号原是 `hub.c` 后面跟裸 5621，被解析到 PCI 的 `err.c`（RANGE 错误），已改为完整路径 `drivers/usb/core/hub.c:5621`（`hub_port_disable`）。
- **独立核对（2026-12-14）**：引用共 122 条；改写为完整路径 1 条；行号修正 1 条（`mm/oom_kill.c:1146-1148` 扩为 `1146-1150`，才包含 `__GFP_FS` 判断行）；说法按源码改写 3 条；删除证据 0 条；补标识符约 45 条；计数抽查 4 个、修正 1 个（PCI 91 改为 87 / 79；USB 常量 5 个、路径查找同形 4 处、SCSI 7 级均属实）。未能核实：页分配「约 20 步」、`nfs4proc.c` 与 `thermal` 弱实例的整体判断、SCSI 启动单元与设备复位两级的级内目标检查。
- **2026-12-28 补了参数之间的约束**：原来只要求「有总预算」，没有单次时限，备用通道挂住 45 分钟时 10 分钟的总时限到第 45 分钟才进终局；也不比大小，原通道 2 次各 5 分钟就吃光总时限，备用通道永远轮不到；进度只落盘级号，重启后次数和总时限清零。加了 `min(单次时限, 总时限剩余)` 和「总时限 ≥ 各非终局级耗时之和」两个式子，扩展点表补了单次时限、总预算两行，改了 R6、硬规则 5 和 8、构建期规则，新增 R11、硬规则 9 和两条验收。单次时限有内核证据（SCSI 的 `eh_timeout`）；耗时求和、落盘次数和起点、结果不明先查都是迁移新增。两层重试次数相乘只在扩展点表和硬规则 8 带了半句。草图同时改掉了几处与正文打架的地方：备用通道改标不可逆；第一级去掉 `AUTO_RETRY`（正文说不给约束也允许第一级），没有级别用的 `NEED_HUMAN` 一并删掉。扫描报告说草图的终局没声明代价和可逆，没改：终局不参与升级和预算。独立核对（另一位重算了式子和反例）：查出 3 处，其中 2 处是错，已改。
- **2026-12-28 查重回写**：R11 的例外补上「没超过对方的保留期」，和 S44 硬规则 2 对齐。
