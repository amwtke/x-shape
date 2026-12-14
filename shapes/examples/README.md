# 源码走读

每个形状一页，用真实源码把它走一遍：引擎怎么走、一个实现者填了什么、写错了谁发现，最后一张表对回规格卡的骨架、槽位和规则。

- 代码块逐字摘自所标位置（块上面的 `<!-- src: 路径:起-止 -->`），只统一去掉了缩进；`tools/excerpt_check.py` 逐行核对，改一个字就报错。
- 正文里的 `路径:行号` 由 `tools/cite_check.py` 核对。
- 31 个内核形状的代码摘自 Linux 7.0，共涉及 140 个源文件，许可以各文件头为准（多数带 GPL-2.0 系的 SPDX 标识），这里是带出处的片段引用；三个已有形状的代码摘自作者自己的仓库。

```bash
python3 -I tools/excerpt_check.py --summary ../linux-7.0 shapes/examples/[SP]*.md
python3 -I tools/cite_check.py --summary ../linux-7.0 shapes/examples/[SP]*.md
```

## 已有的三个形状

| 形状 | 用的例子 | 代码块 |
|---|---|---|
| [MyLuncher 顺序步骤链](P01-myluncher.md) | 仓库自带的密码校验示例（`src/main/java/example/password`） | 10 |
| [statemachine 审批流状态机](P02-statemachine.md) | 仓库自带的企业采购审批流程（`statemachine-sample-procurement`） | 10 |
| [pipeliner 流式数据流图](P03-pipeliner.md) | 仓库自带的净需求示例（`pipeliner-example` 里的 `NetDemandGraphConfig`） | 14 |

## 从内核提炼的 31 个形状

| 形状 | 选的实例 | 代码块 |
|---|---|---|
| [S01 槽位表](S01-slot-table.md) | watchdog 核心与 softdog 驱动 | 8 |
| [S02 注册与匹配表](S02-registry-match-table.md) | 驱动模型里的 platform 驱动 | 9 |
| [S03 可切换策略](S03-switchable-policy.md) | TCP 拥塞控制 | 12 |
| [S04 认领链](S04-claim-chain.md) | 可执行格式链（`execve` 选加载器） | 11 |
| [S05 例外表](S05-quirk-table.md) | USB 核心设备例外表 | 14 |
| [S06 能力协商与回退](S06-capability-negotiation.md) | 网络设备特性（`__netdev_update_features`）与 veth | 10 |
| [S07 中立中间表示](S07-neutral-ir.md) | VFS 的 iomap 与 ext2 | 11 |
| [S08 可逆步骤梯](S08-reversible-step-ladder.md) | ALSA PCM 的四段式动作（`action_ops`）；第 5 节另看 CPU 热插拔的台阶表 | 14 |
| [S09 作用域资源](S09-scoped-resource.md) | 设备驱动模型 devres，驱动 TPS6105x LED | 10 |
| [S10 三段式协商](S10-three-phase-negotiation.md) | cgroup 任务迁移（引擎）与 pids 控制器（实现者） | 9 |
| [S11 校验后原子提交](S11-validate-then-commit.md) | 进程凭证 `prepare_creds`、`commit_creds`、`abort_creds`，实现者是 `__sys_setgid` | 11 |
| [S12 升级阶梯](S12-escalation-ladder.md) | SCSI 错误恢复阶梯，实现者是 qlogicfas 主机驱动 | 8 |
| [S13 乐观重试环](S13-optimistic-retry.md) | DRM 的 modeset 加锁协议 | 10 |
| [S14 依赖就绪与聚合装配](S14-deferred-readiness.md) | 驱动模型的延迟探测（`-EPROBE_DEFER`） | 12 |
| [S15 两段式生命周期](S15-two-phase-lifecycle.md) | 文件描述符的「预留、发布」宏 `FD_PREPARE` 与 `FD_ADD` | 13 |
| [S16 关闸排空](S16-gate-and-drain.md) | USB 请求（URB）的 `usb_kill_urb` | 10 |
| [S17 每租户实例](S17-per-tenant-instance.md) | 网络命名空间的 `pernet_operations`（GRE 隧道模块） | 13 |
| [S18 请求对象与完成回调](S18-request-completion.md) | USB 核心的 URB 提交与同步外观 | 12 |
| [S19 边界兑现](S19-settle-at-boundary.md) | `task_work` 与返回用户态的边界（`fput` 作为登记者） | 15 |
| [S20 事件通知链](S20-notifier-chain.md) | 通用通知链 `kernel/notifier.c`，生产者是模块加载，订阅者是 `jump_label` 的模块回调 | 13 |
| [S21 事件位与单消费者](S21-event-bits-single-consumer.md) | PCIe 热插拔控制器（pciehp） | 13 |
| [S22 钩子点与裁决栈](S22-hook-verdict-stack.md) | netfilter 的钩子遍历与 IPv4 分片重组钩子 | 12 |
| [S23 规则表](S23-rule-table.md) | nf_tables 的链求值、`immediate` 表达式与装载期校验 | 10 |
| [S24 操作定义表](S24-operation-table.md) | DRM 的 ioctl 分发，实现者为 vgem 驱动 | 12 |
| [S25 约束聚合](S25-constraint-aggregation.md) | PM QoS 的 CPU 延迟约束 | 9 |
| [S26 层级配额记账](S26-hierarchical-charge.md) | `page_counter` 与 hugetlb cgroup | 9 |
| [S27 双水位背压](S27-watermark-backpressure.md) | 网络发送队列的停队与唤醒宏 | 10 |
| [S28 声明式字段表](S28-declarative-field-table.md) | VFS 挂载参数表（`fs_parameter_spec`） | 8 |
| [S29 可扩展接口契约](S29-extensible-contract.md) | `openat2` 与 `clone3` 的结构体入口（`copy_struct_from_user`） | 7 |
| [S30 单一事实源](S30-single-source.md) | KVM x86 的 `kvm-x86-ops.h` 操作清单 | 10 |
| [S31 上下文契约](S31-context-contract.md) | 无线栈 `mac80211` 的 `sta_state` 回调 | 9 |
