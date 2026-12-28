# 源码走读

每个变体一页，用一处真实源码把它走一遍。每页开头先用大白话讲这个构形是什么、生活和业务里的例子，然后分三节：框架这边固定了什么流程、一个真实的实现者只写了哪些代码、写错了谁来拦；最后一张表对回规格卡里的规则。

- 代码块逐字摘自所标位置（块上面的 `<!-- src: 路径:起-止 -->`），只统一去掉了缩进；`tools/excerpt_check.py` 逐行核对，改一个字就报错。
- 正文里的 `路径:行号` 由 `tools/cite_check.py` 核对。
- 57 个内核变体的代码摘自 Linux 7.0，共涉及 249 个源文件，许可以各文件头为准（多数带 GPL-2.0 系的 SPDX 标识），这里是带出处的片段引用；3 个已有构形的代码摘自作者自己的仓库。

```bash
python3 -I tools/excerpt_check.py --summary ../linux-7.0 shapes/examples/[SP]*.md
python3 -I tools/cite_check.py --summary ../linux-7.0 shapes/examples/[SP]*.md
```

下面按 17 个构形分组，构形的说明见各自的页面。

## [X01 插件](../X01-plugin.md)

一个接口，多家实现，按规则选一家。

| 变体 | 选的实例 | 代码块 |
|---|---|---|
| [S01 接口表](S01-ops-table.md) | watchdog 核心与 softdog 驱动 | 8 |
| [S02 注册与匹配表](S02-registry-match-table.md) | 驱动模型里的 platform 驱动 | 9 |
| [S03 可切换策略](S03-switchable-policy.md) | TCP 拥塞控制 | 12 |
| [S04 认领链](S04-claim-chain.md) | 可执行格式链（`execve` 选加载器） | 11 |

## [X02 自注册与装配](../X02-self-registration.md)

就地声明，集中收集，按序拉起。

| 变体 | 选的实例 | 代码块 |
|---|---|---|
| [S32 自注册](S32-self-registration.md) | 分级 initcall，实现者是 `kernel/power/poweroff.c` | 16 |
| [S14 依赖就绪与聚合装配](S14-deferred-readiness.md) | 驱动模型的延迟探测（`-EPROBE_DEFER`） | 12 |
| [S17 每租户实例](S17-per-tenant-instance.md) | 网络命名空间的 `pernet_operations`（GRE 隧道模块） | 13 |

## [X03 表驱动](../X03-table-driven.md)

一行一个业务元素，加需求就是加一行。

| 变体 | 选的实例 | 代码块 |
|---|---|---|
| [S24 操作定义表](S24-operation-table.md) | DRM 的 ioctl 分发，实现者为 vgem 驱动 | 12 |
| [S28 声明式字段表](S28-declarative-field-table.md) | VFS 挂载参数表（`fs_parameter_spec`） | 8 |
| [S23 规则表](S23-rule-table.md) | nf_tables 的链求值、`immediate` 表达式与装载期校验 | 10 |
| [S05 例外表](S05-quirk-table.md) | USB 核心设备例外表 | 14 |
| [S50 分层取值](S50-layered-settings.md) | 声卡的引脚配置：硬件报的、驱动改的、使用者写的三层，取值时按固定次序决定用谁的 | 10 |
| [S52 对接方参数表](S52-peer-parameter-table.md) | 显示面板：一种面板型号一行参数，同一个 `panel-simple` 驱动照行里的值点亮它 | 9 |
| [S30 单一事实源](S30-single-source.md) | KVM x86 的 `kvm-x86-ops.h` 操作清单 | 10 |

## [X04 对接](../X04-integration.md)

各家不一样，先抹平再处理。

| 变体 | 选的实例 | 代码块 |
|---|---|---|
| [S07 中立中间表示](S07-neutral-ir.md) | VFS 的 iomap 与 ext2 | 11 |
| [S06 能力协商与回退](S06-capability-negotiation.md) | 网络设备特性（`__netdev_update_features`）与 veth | 10 |
| [S29 可扩展接口契约](S29-extensible-contract.md) | `openat2` 与 `clone3` 的结构体入口（`copy_struct_from_user`） | 7 |

## [X05 步骤链与撤销](../X05-steps-and-undo.md)

按固定顺序一步步做，失败按相反顺序退回。

| 变体 | 选的实例 | 代码块 |
|---|---|---|
| [MyLuncher 顺序步骤链](P01-myluncher.md) | 仓库自带的密码校验示例（`src/main/java/example/password`） | 10 |
| [S08 可逆步骤梯](S08-reversible-step-ladder.md) | ALSA PCM 的四段式动作（`action_ops`）；第 5 节另看 CPU 热插拔的台阶表 | 14 |
| [S09 作用域资源](S09-scoped-resource.md) | 设备驱动模型 devres，驱动 TPS6105x LED | 10 |

## [X06 先验后提交](../X06-prepare-then-commit.md)

先在一边准备好、全部检查通过，再一次性生效。

| 变体 | 选的实例 | 代码块 |
|---|---|---|
| [S11 校验后原子提交](S11-validate-then-commit.md) | 进程凭证 `prepare_creds`、`commit_creds`、`abort_creds`，实现者是 `__sys_setgid` | 11 |
| [S10 三段式协商](S10-three-phase-negotiation.md) | cgroup 任务迁移（引擎）与 pids 控制器（实现者） | 9 |

## [X07 重试与升级](../X07-retry-and-escalate.md)

失败或冲突之后，由框架决定再试几次、换什么手段。

| 变体 | 选的实例 | 代码块 |
|---|---|---|
| [S13 乐观重试环](S13-optimistic-retry.md) | DRM 的 modeset 加锁协议 | 10 |
| [S44 退避重试](S44-backoff-retry.md) | NFSv4 客户端遇到服务端回「稍后再来」：错误处理函数归类、等待、置重试标志，调用方只写一个 `do … while` | 10 |
| [S12 升级阶梯](S12-escalation-ladder.md) | SCSI 错误恢复阶梯，实现者是 qlogicfas 主机驱动 | 8 |
| [S45 熔断与回退](S45-circuit-breaker.md) | NFS 并行读写：数据服务器连不上，就改经元数据服务器读写，过 120 秒再试 | 12 |
| [S46 死信转存](S46-dead-letter.md) | RAID1 写失败时，把坏扇区记进坏块表，记录落盘后才向上层交差 | 12 |

## [X08 状态机](../X08-state-machine.md)

对象在有限个状态之间按规定的路线流转。

| 变体 | 选的实例 | 代码块 |
|---|---|---|
| [statemachine 审批流状态机](P02-statemachine.md) | 仓库自带的企业采购审批流程（`statemachine-sample-procurement`） | 10 |
| [S42 一次性凭据](S42-one-time-credential.md) | IPsec 收包时的防重放：序号窗口由 xfrm 核心管，解密验真交给各协议类型 | 10 |
| [S54 幂等受理](S54-idempotent-receipt.md) | NFS 服务端的重复应答缓存，客户端没收到应答会把同一个请求再发一次，服务端靠它避免删两次、改两次 | 10 |

## [X09 数据流图](../X09-dataflow-graph.md)

数据一批批流过由节点连成的图。

| 变体 | 选的实例 | 代码块 |
|---|---|---|
| [pipeliner 流式数据流图](P03-pipeliner.md) | 仓库自带的净需求示例（`pipeliner-example` 里的 `NetDemandGraphConfig`） | 14 |

## [X10 发布与下线](../X10-publish-and-retire.md)

建好了才露面；下线先摘牌、等用完、再拆。

| 变体 | 选的实例 | 代码块 |
|---|---|---|
| [S15 两段式生命周期](S15-two-phase-lifecycle.md) | 文件描述符的「预留、发布」宏 `FD_PREPARE` 与 `FD_ADD` | 13 |
| [S16 关闸排空](S16-gate-and-drain.md) | USB 请求（URB）的 `usb_kill_urb` | 10 |
| [S55 协作式停止](S55-cooperative-stop.md) | md 阵列的重同步，一件要跑几小时的盘间同步，中途被叫停，记下做到哪，以后接着做 | 11 |

## [X11 异步与延后](../X11-async-and-deferred.md)

现在不做完，记下来，由固定的地方在固定的时机做。

| 变体 | 选的实例 | 代码块 |
|---|---|---|
| [S18 请求对象与完成回调](S18-request-completion.md) | USB 核心的 URB 提交与同步外观 | 12 |
| [S19 边界兑现](S19-settle-at-boundary.md) | `task_work` 与返回用户态的边界（`fput` 作为登记者） | 15 |
| [S21 事件位与单消费者](S21-event-bits-single-consumer.md) | PCIe 热插拔控制器（pciehp） | 13 |
| [S57 按时刻表触发](S57-schedule-trigger.md) | POSIX 周期定时器，进程给起点和周期，到点收信号，漏掉几拍随信号一起告诉它 | 12 |

## [X12 钩子](../X12-hooks.md)

主流程在固定的点上调用别人登记的回调：通知，或者拦截。

| 变体 | 选的实例 | 代码块 |
|---|---|---|
| [S20 事件通知链](S20-notifier-chain.md) | 通用通知链 `kernel/notifier.c`，生产者是模块加载，订阅者是 `jump_label` 的模块回调 | 13 |
| [S22 钩子点与裁决栈](S22-hook-verdict-stack.md) | netfilter 的钩子遍历与 IPv4 分片重组钩子 | 12 |
| [S41 同接口套层](S41-wrapper-stack.md) | 网络设备的叠层：vlan 虚拟设备套在真实网卡上，登记、层数上限、状态通知由核心做，转发写在 vlan 自己手里 | 9 |
| [S43 先缺省后定制](S43-defaults-then-customize.md) | SCSI 设备的配置：中间层先填缺省值，再让主机驱动的 `sdev_configure` 改，改完由块层校验后才登记设备 | 12 |

## [X13 限额与流控](../X13-limits-and-backpressure.md)

资源有限时，谁能用多少、快满了怎么办。

| 变体 | 选的实例 | 代码块 |
|---|---|---|
| [S26 层级配额记账](S26-hierarchical-charge.md) | `page_counter` 与 hugetlb cgroup | 9 |
| [S27 双水位背压](S27-watermark-backpressure.md) | 网络发送队列的停队与唤醒宏 | 10 |
| [S47 按键限速](S47-rate-limit.md) | netfilter 的 hashlimit 匹配：每个来源（或目的、端口）各一个令牌桶，闲置的定时回收 | 12 |
| [S48 并发名额](S48-concurrency-permits.md) | 块层请求标签：占、等、还、叫醒、超时都在块层核心里，驱动只说有几个名额 | 12 |
| [S49 硬上限](S49-hard-cap.md) | nftables 装规则时限制链的跳转层数：层数上限和递归检查由核心管，会跳转的表达式各自接上 | 11 |
| [S51 按权重分配](S51-weighted-share.md) | IPVS 的加权轮转：核心管后端的增删改和每个连接的分派，调度器只写怎么按权重挑 | 11 |
| [S25 约束聚合](S25-constraint-aggregation.md) | PM QoS 的 CPU 延迟约束 | 9 |

## [X14 上下文契约](../X14-context-contract.md)

把「什么场合能调我」写成声明，让工具检查。

| 变体 | 选的实例 | 代码块 |
|---|---|---|
| [S31 上下文契约](S31-context-contract.md) | 无线栈 `mac80211` 的 `sta_state` 回调 | 9 |

## [X15 恢复与对账](../X15-recovery-and-reconcile.md)

做到一半进程没了，回来能接着做完或撤干净。

| 变体 | 选的实例 | 代码块 |
|---|---|---|
| [S33 意图日志与重放](S33-intent-log-replay.md) | XFS 的延迟操作与日志恢复（意图项、完成项、`xfs_defer_op_type` 的回调表） | 9 |
| [S34 待办标记与重做](S34-dirty-mark-redo.md) | ext4 的孤儿 inode 链（登记、摘除、挂载时统一重做） | 10 |
| [S35 期望状态对账](S35-desired-state-reconcile.md) | 网络设备的特性对账（`wanted_features` 存期望，`features` 是现状） | 10 |
| [S53 进度位点续做](S53-progress-cursor-resume.md) | btrfs 换盘，把旧盘的数据一个块组一个块组搬到新盘，搬到哪了随事务提交落盘，重新挂载后从那里接着搬 | 12 |

## [X16 期限与心跳](../X16-deadlines-and-heartbeats.md)

迟迟不结束、迟迟没动静，由框架发现并处置。

| 变体 | 选的实例 | 代码块 |
|---|---|---|
| [S36 请求期限与超时处置](S36-request-deadline.md) | 块层 blk-mq 的请求超时（期限登记、到期扫描、`mq_ops->timeout` 回调），nvme 驱动是写回调的实现者 | 11 |
| [S37 心跳与租约](S37-heartbeat-lease.md) | nfsd 的 NFSv4 客户端租约（续约、`nfs4_laundromat` 周期检查、过期收回） | 18 |
| [S56 代次隔离](S56-generation-fencing.md) | NFS 服务端 nfsd 给客户端发带号的凭据，客户端拿来读写时比号，对不上就拒 | 12 |

## [X17 缓存与失效](../X17-cache-and-invalidation.md)

留一份下次直接用；源头变了，这一份按规矩作废。

| 变体 | 选的实例 | 代码块 |
|---|---|---|
| [S38 未命中填充](S38-fill-on-miss.md) | 目录项缓存的并发查找（`__lookup_slow` 与 `d_alloc_parallel`） | 9 |
| [S39 改时通知失效](S39-invalidate-on-change.md) | mm 的页表通知（`mmu_notifier`），KVM 是登记回调的使用者 | 11 |
| [S40 用时校验](S40-validate-on-use.md) | NFS 的目录项缓存，目录上一个只增的变更号，目录项上盖着填充时的号，路径查找用之前比一次 | 11 |
