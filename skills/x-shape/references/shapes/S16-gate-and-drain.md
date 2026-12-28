<!-- 由 tools/build_skill.py 从 shapes/S16-gate-and-drain.md 生成，不要手改。原文：https://github.com/amwtke/x-shape/blob/master/shapes/S16-gate-and-drain.md -->

# S16 关闸排空（Gate and Drain）

> **一句话**：要改动或移除一个正在被使用的东西：先关闸，新的使用者进不来；再等在途的使用者走完；然后做改动；最后重新开闸，或者永久关闭。使用者用成对的「进入、退出」括住使用过程，闸开着时这对操作几乎没有代价。
> **属于**：[X10 发布与下线](X10-publish-and-retire.md)｜**填补的空白**：生命周期、配额背压｜**证据**：6 个独立子系统（块设备队列、USB 请求、工作队列、cgroup css、热补丁、Rust 可撤销访问；另有 device-mapper 换表、网络设备注销作辅证），置信度 高
> **来源笔记**：z06 06.9、06.10；z08 08.3、08.8；z12 12.1；z07 7.2；z18 18.3；z03 03.8；z09 09.11；z17 17.8

## 1. 什么时候用

- 业务文档写「维护窗口：开始前不再接新单，等进行中的订单处理完，再做升级」。
- 写「优雅停机：先停止接收请求，等在途请求处理完或超时，再退出」。
- 写「切换配置（费率表、路由表）之前，要等用到旧配置的单子都结束」。
- 写「数据迁移期间，不允许新的写入，迁完恢复」。
- 写「暂停某个渠道，恢复后继续」「冻结账户，解冻后继续」，同一个对象会反复关、开。
- 写「系统繁忙时拒绝新请求，已受理的继续处理」，即用「进不来」来做背压。

**不适用的情况，以及容易混淆的构形**

- 要管一个对象从创建到销毁的全过程（草稿、上架、下架、归档）：用 **S15 两段式生命周期**。区别：S16 只管「对一个正在被使用的东西做改动」那一小段，改完对象还在，闸还能再开；S15 管一生，一次性、以释放结束。S15 的下线第一步常常就是一次 S16：先关闸拦新使用者，等在途走完，再进入拆除。永久关闭的 S16 与 S15 的下线相重合，此时以 S15 为主、S16 作为其中的一步来写。
- 水位到了就慢慢让生产方变慢、而不是全拒：用 **S27 双水位背压**。S16 是二值的闸（进得来或进不来），S27 是连续的水位。
- 只是限制并发数量或额度：用 **S26 层级配额记账**。
- 改动需要在副本上做、校验通过后一次切换，不需要等在途用户：用 **S11 校验后原子提交**。S16 适合「改动不能与使用者同时发生」的情况。
- 失败后要撤销已做的步骤：用 **S08 可逆步骤梯**。
- 不想干等在途走完，要叫它们提前收场：用 [S55 协作式停止](S55-cooperative-stop.md)。

## 2. 构形

### 框架这边：固定的流程（业务代码不能改）

1. **闸与计数在引擎里**：一个「在途使用计数」加一个「闸是否关着」的标志，合在一起由引擎持有（块设备的 `q->q_usage_counter` 是 `percpu_ref`，`block/blk-mq.c:171`；USB 请求的 `urb->reject` 与 `urb->use_count`，`drivers/usb/core/urb.c:708-717`）。
2. **进入**：使用者先调「尝试进入」，成功才能用；失败时调用者按约定处理（立刻报错、阻塞等开闸、报设备已死）（`blk_queue_enter`，`block/blk-core.c:304-326`，失败返回 `-EAGAIN` 或 `-ENODEV`；`percpu_ref_tryget_live`，`include/linux/percpu-refcount.h:306`）。
3. **退出**：使用者用完调「退出」，把在途计数减一（`blk_queue_exit`，`block/blk-core.c:369-372`）。
4. **关闸**：计数器层深度加一；从 0 变 1 时才真正拦住新进入（`__blk_freeze_queue_start`，`block/blk-mq.c:163-186`，`++q->mq_freeze_depth == 1` 才调 `percpu_ref_kill`，`block/blk-mq.c:170-171`）。
5. **排空**：等在途计数降到零；可以无限等，也可以带时限（`blk_mq_freeze_queue_wait`，`block/blk-mq.c:189`；`blk_mq_freeze_queue_wait_timeout`，`block/blk-mq.c:195-200`）。
6. **改动**：此时没有任何使用者在场，可以改配置、换表、重置硬件。
7. **开闸**：深度减一；归零时恢复进入，并唤醒等待者（`__blk_mq_unfreeze_queue`，`block/blk-mq.c:211-228`，`percpu_ref_resurrect`，`block/blk-mq.c:221`）。永久关闭则不开闸，由最后一个退出者触发释放（S15 的 release）。

### 业务这边：要填的扩展点

| 扩展点 | 含义 | 必填 | 缺省时引擎怎么做 | 调用时机与上下文 |
|---|---|---|---|---|
| 进入失败处理 | 「尝试进入」失败时怎么办：报错、排队等、当作不存在 | 是 | 无缺省；必须显式选 | 每个使用点；不得在已持有进入的上下文里等闸（R3） |
| 使用过程 | 进入与退出之间的业务代码 | 是 | 无 | 在途期间；不得无限期阻塞，否则排空永远等不完 |
| 改动 | 关闸并排空之后要做的事 | 是 | 无 | 引擎保证调用时没有在途使用者 |
| 排空时限与升级手段 | 等多久，超时后强制中止、发信号还是转人工；只告警、接着一直等不算升级手段 | 是（迁移新增，内核里只有部分子系统有，见 R6） | 无 | 排空等待处 |
| 复查时限 | 排空时限到点之后最多再等多久（发升级手段本身花的时间算在里面）；到点在途仍非零就放弃本次改动（R10） | 是（迁移新增） | 无 | 升级手段之后 |
| 标记缓存有效期与登记耗时 | 实例缓存的暂停标记最长用多久（从发起读取算起）；从查到标记到在途计数各实例可见最长多久，超过了这次进入按失败算 | 多实例且不是原子进入时必填（迁移新增） | 无 | 关闸之后、开始看计数之前（R11） |
| 停机时间账 | 平台停机宽限、摘流量等待、后续释放耗时 | 停机用的闸必填（迁移新增） | 无 | 构建期校验 |
| 开闸或永久关闭 | 改动完成后恢复，还是不再恢复 | 是 | 无 | 改动之后；必须保证执行（R7） |

### 设计旋钮

1. **闸的层级**：只拦新进入、同时等在途走完（块设备 `freeze`，`block/blk-mq.c:163-209`）；只停止派发、仍允许新请求入队、也不阻止已在途请求完成（块设备 `quiesce`，`block/blk-mq.c:261-312`，`blk_mq_quiesce_queue` 的注释 `block/blk-mq.c:294-297`）；工作队列分成「撤回排队」「等当前执行完」「禁止再排队」三档（`cancel_work_sync`、`disable_work`、`disable_work_sync`，`kernel/workqueue.c:4495、4550、4569`）。两级之间有顺序关系，但各自独立开关。
2. **是否可嵌套计数**：块设备 freeze 与 quiesce 各有一个深度计数（`mq_freeze_depth`，`block/blk-mq.c:170、218`；`quiesce_depth`，`block/blk-mq.c:266、323`）；工作队列有禁用计数，上限 65536，溢出告警（`kernel/workqueue.c:4545、4407-4416`）；`percpu_ref` 自身只能 kill 一次，重复调用 `WARN_ONCE`（`lib/percpu-refcount.c:390-392`），所以嵌套要靠外层再包一个深度计数。
3. **排空有没有时限**：块设备有带超时的等待（`blk_mq_freeze_queue_wait_timeout`，`block/blk-mq.c:195`），但 `blk_mq_freeze_queue_nomemsave` 是无限等（`block/blk-mq.c:204-209`）；USB 对一组请求有带超时的等待（`usb_wait_anchor_empty_timeout`，`drivers/usb/core/urb.c:941`），而单个 `usb_kill_urb` 里的 `wait_event` 无限等（`drivers/usb/core/urb.c:717`）；热补丁每秒重试（`round_jiffies_relative(HZ)`），每 `SIGNALS_TIMEOUT`（15）次重试用 `klp_send_signals` 向没切换的任务发一次信号，管理员最后可强制切换（`kernel/livepatch/transition.c:475-485`、`klp_force_transition`，`kernel/livepatch/transition.c:706`）；网络设备注销只告警、不超时，永远在等（`net/core/dev.c:11647-11656`，`time_after` 到点只打印 `ref_tracker_dir_print`）。
4. **闸开着时进入的代价**：`percpu_ref` 在闸开时只做本 CPU 计数加一，不碰共享缓存行（`percpu_ref_tryget_live_rcu`，`include/linux/percpu-refcount.h:275-287`）；读写信号量的读侧也只改本 CPU 计数（`percpu_down_read_internal` 里 `this_cpu_inc(*sem->read_count)`，`include/linux/percpu-rwsem.h:65`），`cpu_hotplug_lock` 就是这种信号量（`DEFINE_STATIC_PERCPU_RWSEM`，`kernel/cpu.c:484`；读侧入口 `cpus_read_lock`，`kernel/cpu.c:488-491`），但读侧进不来时是阻塞而不是失败，`cpus_read_trylock` 才是可失败版本（`kernel/cpu.c:494`）。
5. **是否永久关闭**：`usb_kill_urb` 是临时的，等完就把 `reject` 减回去（`drivers/usb/core/urb.c:719`）；`usb_poison_urb` 一直拦住，直到显式 `usb_unpoison_urb`（`drivers/usb/core/urb.c:750、771`）；Rust 的 `Revocable::revoke` 一次性撤销（`rust/kernel/revocable.rs:204`），之后 `try_access` 永远返回 `None`（`rust/kernel/revocable.rs:99-106`）。
6. **关闸之后怎样确认「新进入真的进不来」**：`percpu_ref_kill` 返回时不保证所有 CPU 都已看到，要确认须用 `percpu_ref_kill_and_confirm` 的回调（`include/linux/percpu-refcount.h:296-302`；css 因此用确认版，`kernel/cgroup/cgroup.c:6110-6125` 附近）。

### 落地时要定的事
这张卡是从内核总结的。内核进程不会中途消失，没有数据库事务，通常也只有一个实例，所以上面的流程没有提下面这几件事。业务系统落地时要逐项定下来。每一条都有检查器穷举给出的反例，见 [formal/X10-publish-and-retire.md](https://github.com/amwtke/x-shape/blob/master/formal/X10-publish-and-retire.md)。

| 要定的事或要补的要求 | 类别 |
|---|---|
| 暂停标记在多实例部署下必须是共享状态，不能只放单实例内存 | 落地时要定 |

**几个数之间要算得拢**。排空时限、复查时限、标记缓存有效期、停机宽限，每个单看都合规，配在一起照样出事。

- **到点了，在途不一定清零**：`闸关上后最长等待 = 标记生效等待 + 排空时限 + 复查时限`（单实例时第一项为 0）。排空时限 10 分钟，到点发取消、转人工，有一笔在等第三方、不响应取消，计数还是 1。取消和转人工都不等于退出，复查时限到点仍非零就放弃本次改动：可恢复的闸开闸并报失败；永久关闭的不开闸，记下没走完的清单，不做要求没人在用的释放。
- **别的实例晚一步才看到关闸**：`标记生效等待 ≥ 标记缓存有效期 + 登记耗时`。缓存 5 秒，t=0 关闸时计数为 0，马上开始迁移；另一个实例 t=-1 读过标记，t=3 还放进一笔写入。读不到标记按闸关着处理。进入时在同一存储里一步完成「查标记并加计数」的，不用这一等。在途计数同样要跨实例可见；实例死掉留下的计数靠心跳续租回收（见 S37），不能固定时长一到就清零。共享的暂停标记要记深度，只记一个布尔，两个维护方里先做完的会把另一个的闸打开（R2）。
- **停机时外面还有一道宽限**：`摘流量等待 + 闸关上后最长等待 + 后续释放耗时 < 平台停机宽限`，几个闸串行关就把各自的最长等待加起来。排空配 10 分钟、宽限只有 30 秒，第 30 秒进程被杀，升级手段一次都没跑。单实例、30 秒宽限可以配成：摘流量 5 + 排空 15 + 复查 5 + 释放 3 = 28 秒。
- 单次使用最长时长应小于排空时限，否则每次维护都走到升级。
- 在途的是长任务、要用 S55 请停的，排空时限、复查时限、停机的账要和 S55 的停止等待时限一起算，缺省顺序和式子见 [S55 协作式停止](S55-cooperative-stop.md) 第 6 节。

## 3. 唯一写法规则

| 编号 | 规则 | 内核证据 | 内核里谁来检查 |
|---|---|---|---|
| R1 | 进入必须用可失败的「尝试进入」，并处理失败 | `percpu_ref_tryget_live` 返回 bool（`include/linux/percpu-refcount.h:306`）；`blk_queue_enter` 失败返回 `-EAGAIN` 或 `-ENODEV`（`block/blk-core.c:309-310、324-325`）；Rust `try_access` 返回 `Option`（`rust/kernel/revocable.rs:99`） | Rust 靠类型（`Option` 必须处理）；C 侧没有 `__must_check`（`include/linux/percpu-refcount.h` 里只有 `percpu_ref_init` 带，`include/linux/percpu-refcount.h:121`），仅约定 |
| R2 | 关闸与开闸成对，可嵌套；开闸次数多于关闸次数是 bug | `mq_freeze_depth` 加减（`block/blk-mq.c:170、218`）；`WARN_ON_ONCE(q->mq_freeze_depth < 0)`（`block/blk-mq.c:219`）；`WARN_ON_ONCE(q->quiesce_depth <= 0)`（`block/blk-mq.c:321`）；工作队列禁用计数溢出 `WARN_ONCE`（`kernel/workqueue.c:4414`） | 运行时 `WARN_ON_ONCE`；`percpu_ref_kill` 二次调用 `WARN_ONCE`（`lib/percpu-refcount.c:390-392`） |
| R3 | 不得在自己持有进入的上下文里等排空，否则自己等自己 | `blk_queue_enter` 成功后对 `q_lockdep_map` 取读再放（`rwsem_acquire_read`、`rwsem_release`，`block/blk-core.c:328-329`）；冻结方对同一个 map 取写（`blk_freeze_acquire_lock` 里的 `rwsem_acquire`，`block/blk.h:708-714`） | lockdep 在测试内核里报循环依赖；生产内核仅约定 |
| R4 | 不同层级的门禁用不同的名字，调用者必须选对层级 | freeze 与 quiesce 两套 API（`block/blk-mq.c:163、261`）；工作队列 `cancel`、`disable` 各自带 `_sync` 变体（`kernel/workqueue.c:4495-4573`）；7.0 的 `blk_mq_freeze_queue_nomemsave`、`blk_mq_unfreeze_queue_nomemrestore` 变体（`include/linux/blk-mq.h:949-950`） | 仅约定（靠命名与注释，如 `block/blk-mq.c:294-297` 说明 quiesce 不阻止 `end_io`） |
| R5 | 先关闸，再等排空，再改，顺序不能反 | `blk_mq_freeze_queue_nomemsave` 先 start 后 wait（`block/blk-mq.c:204-209`）；`usb_kill_urb` 先 `reject++` 再 unlink 再等 `use_count` 为零（`drivers/usb/core/urb.c:708-717`）；`dm_swap_table` 要求设备已挂起，`!dm_suspended_md(md)` 时跳到 out 返回初值 `ERR_PTR(-EINVAL)`（`drivers/md/dm.c:2859、2867`） | 运行时检查：`dm_swap_table` 入口检查；`usb_kill_urb` 用 `smp_mb__after_atomic` 排定读写次序（`drivers/usb/core/urb.c:709-714`） |
| R6 | 排空要有时限，超时要有升级手段 | 带超时：`blk_mq_freeze_queue_wait_timeout`（`block/blk-mq.c:195`）、`usb_wait_anchor_empty_timeout`（`drivers/usb/core/urb.c:941`）；带升级：热补丁发信号（`klp_send_signals`，`kernel/livepatch/transition.c:475-476`）与强制切换（`klp_force_transition`，`kernel/livepatch/transition.c:706`） | 仅约定。内核里违例也找得到：`blk_mq_freeze_queue_nomemsave`、`usb_kill_urb`、网络设备注销都是无限等（后者只告警，`netdev_refcnt_read` 到 1 才返回、超时只 `ref_tracker_dir_print`，`net/core/dev.c:11647-11656`）。此条是「迁移新增」的强化版 |
| R7 | （迁移新增）可恢复的闸，开闸必须在所有路径上执行，包括改动失败和放弃改动；永久关闭的不开（R8） | 内核里开闸由调用者在驱动流程里写，没有统一保证；块设备在同一函数里取回 `memflags` 再交给 unfreeze（`block/blk-mq.c:4317-4319`，同一函数内成对冻结、解冻） | 内核仅约定；迁移后由引擎用 finally 保证 |
| R8 | 永久关闭后不得再开闸，要走 release | `Revocable::revoke` 之后 `is_available` 永远为假（`rust/kernel/revocable.rs:157-165`）；css 销毁走 `kill_css`（`kernel/cgroup/cgroup.c:6090`），`kernel/cgroup/` 下没有 `percpu_ref_resurrect` 调用（grep 实测） | Rust 靠类型与 `swap` 的单次成功；C 侧仅约定 |
| R9 | 进入与退出必须成对，退出不得遗漏 | `blk_queue_enter` 对 `blk_queue_exit`（`block/blk-core.c:304、369`） | C 侧仅约定；Rust 的 `RevocableGuard` 持有 `_rcu_guard: rcu::Guard` 字段，值被丢弃时随字段释放读侧锁而退出（`rust/kernel/revocable.rs:235-241`；本身没有单独的 `Drop` 实现） |
| R10 | 在途非零时不得执行改动；升级手段之后只再等有上限的复查时限，到点放弃本次改动 | 带时限的等待把「没排空」交回调用方：`blk_mq_freeze_queue_wait_timeout` 返回 `wait_event_timeout` 的结果（`block/blk-mq.c:195-200`），`usb_wait_anchor_empty_timeout` 超时返回 0（`drivers/usb/core/urb.c:941`）；热补丁 `!complete` 时按次数发信号、排下一次后直接返回，不走完成分支（`klp_send_signals`，`kernel/livepatch/transition.c:474-486`） | 仅约定。「到点放弃」是**迁移新增**（热补丁会一直重试）；由引擎保证，检查办法：让一笔在途永不退出，断言改动一次没被调用 |
| R11 | （多实例）确认所有实例都已看到关闸，才开始看在途计数 | 单机版同一问题：`percpu_ref_kill` 返回不保证都看到，确认须用 `percpu_ref_kill_and_confirm` 的回调（`include/linux/percpu-refcount.h:296-302`） | 按缓存有效期等待的算法是**迁移新增**；`build()` 查 R11 的参数给齐，并做多实例并发测试 |

## 4. 内核实例
<!-- example:begin -->
源码走读（框架的固定流程、一个实现者写了什么、写错了谁来拦；代码逐字摘录并经脚本核对）：[examples/S16-gate-and-drain.md](https://github.com/amwtke/x-shape/blob/master/shapes/examples/S16-gate-and-drain.md)
<!-- example:end -->


| 子系统 | 引擎在哪 | 扩展点是什么 | 规模 | 证据 |
|---|---|---|---|---|
| 块设备队列 | `block/blk-mq.c` 的 freeze 与 quiesce，`block/blk-core.c` 的 `blk_queue_enter` | 驱动在 reset、电源管理、改硬件队列数时调用成对 API | 笔记：nvme、scsi 等驱动调用；`blk_mq_update_tag_set_shared` 在改共享标记时逐个队列冻结、解冻（`block/blk-mq.c:4306-4319`，不是「更新队列数」） | `block/blk-mq.c:163-328`、`block/blk-core.c:300-372` |
| USB 请求 | `drivers/usb/core/urb.c`、`hcd.c` | `reject` 标志、`use_count`；`usb_kill_urb`、`usb_poison_urb` | 每个 URB | `drivers/usb/core/urb.c:703-720`、`drivers/usb/core/hcd.c:1133、1525` |
| 工作队列 | `kernel/workqueue.c` 的 `disable_work_sync`、`enable_work` | 禁用计数，进入点是排队时检查 | 7.0 新增；`disable_work_sync` 与 `disable_work(` 在树里共 90 行（独立核对：源码根下 `rg -n "disable_work_sync|disable_work\(" .`，原写 82）；进入点是排队路径里的 `clear_pending_if_disabled`（`kernel/workqueue.c:2378`） | `kernel/workqueue.c:4444-4600` |
| cgroup css | `kernel/cgroup/cgroup.c` 的 `kill_css`、四阶段注释 | `percpu_ref`，用 `css_tryget_online` 进入 | 所有控制器共用 | `kernel/cgroup/cgroup.c:5557-5578、6090-6125` |
| 热补丁 | `kernel/livepatch/transition.c` | 每任务 `patch_state`，安全点收敛 | 全局一个目标状态 | `kernel/livepatch/transition.c:305、470-484、706` |
| device-mapper | `drivers/md/dm.c` 换表 | `dm_suspend`、`dm_swap_table`、`dm_resume` | 每个映射设备 | `drivers/md/dm.c:2857-2870、3051、3116` |
| Rust | `rust/kernel/revocable.rs` | `try_access` 进入、`revoke` 关闸并等宽限期 | 设备绑定期资源 | `rust/kernel/revocable.rs:99、150-210` |

### 最小真实示例

`drivers/usb/core/urb.c`，节选五行（行号写在行首）：

```c
708	atomic_inc(&urb->reject);
714	smp_mb__after_atomic();
716	usb_hcd_unlink_urb(urb, -ENOENT);
717	wait_event(usb_kill_urb_queue, atomic_read(&urb->use_count) == 0);
719	atomic_dec(&urb->reject);
```

由构形决定的是四件事：708 行关闸在前、714 行屏障排定读写次序、717 行排空是无时限的等待、719 行对称开闸。提交端读取 `reject` 的检查点是 `usb_hcd_link_urb_to_ep` 里的 `atomic_read(&urb->reject)`，`drivers/usb/core/hcd.c:1133`；`drivers/usb/core/hcd.c:1525` 是 `usb_hcd_submit_urb` 里 `atomic_inc(&urb->use_count)`。

## 5. 迁移到业务系统

### 业务元素到代码元素

| 业务文档里的元素 | 代码元素 |
|---|---|
| 「维护窗口」「停止接单」 | 一个命名的闸（枚举常量，如 `ORDER_INTAKE`），关闸操作由引擎提供 |
| 「受理」「开始处理一笔订单」 | 进入：`gate.tryEnter()`，返回空表示闸已关，调用方必须处理 |
| 「处理完成」 | 退出：`close()`，与进入成对 |
| 「等进行中的订单处理完」 | 排空：引擎等在途计数归零，带时限 |
| 「超时仍未完成怎么办」 | 排空时限与升级手段扩展点：强制取消、转人工（在途的是能请停的长任务时，缺省关闸后紧接着请停，不等到这一步；放到排空到点才请停要显式声明，见 [S55 协作式停止](S55-cooperative-stop.md) 第 6 节）；再加复查时限，到点放弃改动 |
| 「切换配置」「迁移数据」 | 改动扩展点，引擎保证调用时没有在途使用者 |
| 「恢复接单」 | 开闸；「下线某渠道，不再恢复」是永久关闭 |
| 「只暂停派发，已受理的继续排队」 | 浅一级的闸，用另一个名字（见 R4） |

### 落地草图

示意，不是定稿 API：

```java
public enum Gates implements GateName { ORDER_INTAKE, ORDER_DISPATCH }

static final GateSpec ORDER_MAINTENANCE = GateSpec.builder(Gates.ORDER_INTAKE)
    .level(Level.REJECT_NEW_AND_DRAIN)          // 另一级：PAUSE_DISPATCH_ONLY
    .drainTimeout(Duration.ofMinutes(10))       // 必填，缺了 build() 抛异常
    .onDrainTimeout(DrainStep.CANCEL_STRAGGLERS, DrainStep.ESCALATE_TO_OPS)
    .recheckTimeout(Duration.ofMinutes(1))      // 必填：升级后再等多久，仍非零就放弃改动
    .multiInstance(Duration.ofSeconds(5), Duration.ofSeconds(1))  // 标记缓存有效期、登记耗时；先等满 6 秒
    .onEnterRejected(Reject.RETRY_LATER)        // 进入失败的统一处理
    .build();

// 使用方
try (Permit p = gate.tryEnter(ctx).orElseThrow(Reject::retryLater)) {
    orderService.accept(order, ctx);            // close() 即退出
}

// 维护方：引擎持有控制流，改动函数是扩展点
gate.closeAndDrain(ORDER_MAINTENANCE, ctx, () -> rateTable.swap(newRates));
// 内部固定为：关闸 -> 等标记生效 -> 等排空(限时) -> 超时则升级、复查(限时)
// -> 在途为零才调扩展点，否则抛 DrainFailed -> finally 开闸（永久关闭的不开）
```

### 定义构建期应检查的规则

- 每个闸必须声明排空时限和超时后的升级手段（R6）。
- 每个闸必须声明复查时限且大于 0；升级手段里没有「继续等」这一项（R6、R10）。
- 多实例且不是原子进入的闸，必须给出标记缓存有效期和登记耗时（R11）；停机用的闸必须给出停机时间账，并满足 `摘流量等待 + 闸关上后最长等待 + 后续释放耗时 < 平台停机宽限`，串行关的按总和查。
- 每个闸必须声明进入失败的处理方式，不得缺省（R1）。
- 同一业务名下的不同层级闸必须是不同的枚举值，不得用一个布尔参数区分（R4）。
- 「改动」扩展点只能通过 `closeAndDrain` 传入，闸对象不暴露单独的 `close` 与 `open`（R2、R5、R7）。
- 永久关闭与可恢复的闸分成两个构造方法（R8）。

### 典型场景

- **维护窗口**：关闸后新订单收到「稍后再试」，进行中的订单最多等 10 分钟，超时的取消并转人工，再等 1 分钟；清零了才改配置、开闸，没清零就放弃这次改动、开闸报失败。
- **优雅停机**：永久关闭接单闸，等在途请求走完或时限用完（时限按停机宽限倒推），到点仍没走完的记下清单，再退出进程；这一步接在 S15 的下线流程里。
- **数据迁移**：关闭某个租户的写入闸，等该租户在途写入结束，迁移，开闸；读取走较浅的另一级闸，不受影响。

## 6. 与其它构形的关系

- **MyLuncher、statemachine、pipeliner**：三者都没有「运行中改动」的概念。状态机的暂停与恢复若要等在途活动结束，应由 S16 提供闸，状态机只保存「当前被哪个闸挡着」；管道在切换版本或停机前，用 S16 先停止新数据进入再等在途数据落地。
- **S15 两段式生命周期**：最容易混淆。S15 管一个对象从出生到消亡的全过程，只发生一次；S16 管「对一个正在被使用的东西做改动」那一小段，可以反复。S15 的下线第一步常常就是一次 S16（关闸拦新使用者、等在途走完），所以 S16 的「永久关闭」就是 S15 下线的前半段。判别办法：做完之后对象还要继续被使用，是 S16；做完之后对象就没了，是 S15。
- **S27 双水位背压**：S16 的闸是二值的，S27 是连续水位；常一起用，水位到顶时可以触发一次关闸。
- **S26 层级配额记账**：额度满了拒绝新进入，看起来像关闸，但它按量计数、随时释放；S16 按状态整体拦住。
- **S11 校验后原子提交**：能在副本上改的，不要用 S16；只有「改动不能与使用者共存」才用。
- **S09 作用域资源**：S16 的「进入、退出」成对，可以用 S09 的作用域机制保证退出一定执行。
- **S55 协作式停止**：在途的是长任务、不想干等时，请它们自己收手（[S55 协作式停止](S55-cooperative-stop.md)），停不下再强制。缺省关闸后紧接着请停；排空到点才请停要显式声明（S55 第 6 节）。

## 7. 给 coding agent 的约束

### 选型判据

- 文档里同时出现「不再接新的」「等在途的处理完」「然后才能改或停」三个意思，选 S16。
- 改动完成后对象继续使用，选 S16；对象要消失，用 S15 并把本卡作为下线的第一步。
- 只要求「繁忙时慢一点」，不选 S16，选 S27。

### 生成代码时的硬规则

1. 使用方只能通过 `tryEnter` 进入，并且必须处理返回空的分支；不得绕过闸直接调用受保护的服务（R1）。
2. 进入与退出必须用作用域结构（try-with-resources）括起来，不得手写成对调用（R9）。
3. 关闸、排空、改动、开闸只能通过引擎的一个入口调用，业务代码不得单独调用关闸或开闸（R2、R5、R7）。
4. 每个闸必须配置排空时限、超时升级手段和复查时限，不得写成无限等待，「继续等并告警」也算无限等待；停机用的闸，时限之和要小于平台停机宽限（R6）。
5. 在持有进入的上下文里，不得调用同一个闸的关闸或排空；需要时先退出（R3）。
6. 不同层级的闸必须是不同的名字（R4）。
7. 永久关闭后不得再开闸，要重建对象或走 S15 的 release（R8）。
8. 任何分支都不得在在途计数非零时执行改动；复查时限到点就放弃本次改动并报失败（R10）。
9. 多实例下，进入要原子地查标记并加计数，做不到就等满标记生效时间再看计数（R11）。

### 验收办法

- 单测：关闸后新的 `tryEnter` 立即返回空；已进入的使用者不受影响，退出后排空才返回。
- 单测：排空超时后升级手段确实被调用；一笔永不退出时，「排空时限 + 复查时限」后返回失败、改动一次没被调用、可恢复的闸已重新打开，永久关闭的闸仍关着；改动失败时闸仍会重新打开。
- 单测（引擎内部，关闸、开闸不对业务开放）：嵌套关闸两次，只开一次时仍保持关闭，开第二次才恢复；多开一次触发断言。
- 多实例测试：两个实例、标记缓存 5 秒、登记 1 秒，先让另一实例缓存到「开着」，马上关闸，第 3 秒让它进入，改动不得在这笔退出前开始。
- 并发测试：大量使用者与反复的关闸、开闸交替，断言「改动」执行时在途计数为零。
- 死锁检查：在已进入的上下文里调用关闸，应当立即抛异常，而不是挂住（对应 R3 的 lockdep）。

**通用规矩**：除了上面的硬规则，还要守每张卡都适用的两条，见 [通用规矩](common-rules.md)：G1 缺省从严，放宽要显式写；G2 撞名、缺项、写了不生效，都当场报错。本卡已有对应规则的以本卡为准。

## 8. 遗留问题

- 笔记 z08 08.3 把 `blk_queue_enter` 的位置标在 `blk-mq.c`，源码在 `block/blk-core.c:304`；`blk_try_enter_queue` 的函数体本次未读，只引用了调用方。
- 笔记 z06 06.10 把 `percpu-rwsem` 与 `percpu_ref` 并列；源码显示读写信号量读侧进不来时是阻塞而不是失败（`cpus_read_trylock` 才可失败，`kernel/cpu.c:494`），不满足 R1 的「可失败进入」。本卡把它写成闸的一种旋钮变体，证据仅来自 `cpu.c` 与 `percpu-rwsem.h` 的声明位置，没有深读实现。
- 笔记 z03 03.8 把网络设备注销的等待列为排空实例；源码里 `netdev_wait_allrefs_any` 只周期性重发通知和告警，没有时限（`net/core/dev.c:11595-11656`，其中 `:11595` 是函数头），因此它是「R6 的反例」，不是正例。
- 笔记 z09 09.11 的热补丁行号只核对了 `klp_try_switch_task`（`kernel/livepatch/transition.c:305`）、重试与发信号（`klp_send_signals`、`SIGNALS_TIMEOUT`，`kernel/livepatch/transition.c:470-484`，该处 `schedule_delayed_work` 排重试）、`klp_force_transition`（`kernel/livepatch/transition.c:706`）；`TIF_PATCH_PENDING` 清除顺序的屏障说明未复核。
- R3 在生产内核没有机器强制，只有 lockdep 测试内核里的检查；`blk_freeze_acquire_lock` 的细节（`block/blk.h:708-714`）只读到调用关系。
- 工作队列的「在自己的回调里调用 `disable_work_sync`」是否被检测，本次没有查证，R3 对工作队列不提供证据。
- 复现计数：`percpu_ref_init` 28 文件，独立核对用 `rg -l percpu_ref_init -g '*.[ch]' .` 在源码根下实测为 28，一致；其余来自笔记，未复核；`dm_suspend` 内部的「阻塞新 I/O」只读到 `DMF_BLOCK_IO_FOR_SUSPEND` 的位置（`drivers/md/dm.c:2992`），未深读。
- 「配额背压」空白：S16 只提供二值的拒绝，连续背压要与 S27 配合，本卡没有找到把两者放进同一个 API 的内核实例。
- Java 草图为示意，`GateSpec` API 未经任何仓库验证。
- **独立核对（2026-12-14）**：引用共 97 条；改写为完整路径 7 条（hcd.c 两处、transition.c 三处、percpu-refcount.h 一处、dev.c 一处补全）；行号修正 3 条（blk-mq 4317 扩到函数头、dev.c 11626 扩到函数头 11595、revocable.rs 99 扩到 99-106）；说法按源码改写 5 条（blk-mq 4317 所在函数是 blk_mq_update_tag_set_shared，不是「更新队列数」；cpu_hotplug_lock 读侧只改本 CPU 计数的依据原引的是封装函数，改引 percpu-rwsem.h 的 this_cpu_inc；RevocableGuard 没有自己的 Drop，靠 rcu::Guard 字段；hcd.c 1525 是 use_count 自增而非 reject 检查；disable_work 行数 82 改实测 90）；删除证据 0 条；补标识符 14 条；计数抽查 2 个（disable_work 行数、percpu_ref_init 文件数）、修正 1 个。未能核实：blk_try_enter_queue 函数体、dm_suspend 内部阻塞新 I/O、TIF_PATCH_PENDING 屏障顺序、R3 对工作队列的适用性；rcu::Guard 的 Drop 未读。
- **2026-12-28 补了参数之间的约束**：原来超时后在途仍非零能不能改动没写死，扩展点表和映射表还把「继续等并告警」列为选项，与硬规则 4 相冲（排空 10 分钟、取消并转人工后计数仍为 1）；多实例只要求标记共享（缓存 5 秒，t=0 判定排空、t=3 又放进一笔写入）；停机宽限全卡没提（排空 10 分钟对宽限 30 秒）。补了第 2 节「几个数之间要算得拢」、扩展点表三行、R10、R11、构建期两条、硬规则 4（就地改）、8、9、两条验收，映射表、草图和两个场景同步改。「到点放弃改动」、缓存有效期与停机时间账两个式子是迁移新增；内核证据只支撑「带时限的等待把没排空交回调用方」和「关闸要确认别处已看到」。[formal/X10](https://github.com/amwtke/x-shape/blob/master/formal/X10-publish-and-retire.md) 已有 `S16_force_proceed`、`S16_keep_waiting` 两个反例，传播延迟和停机宽限没有建模。扫描报告里嵌套深度、内核自带上限两项查过不改；闸总关闭时长与排队请求自身期限的关系，卡上没有承诺，未加。独立核对（另一位重算了式子和反例）：查出 7 处，其中 3 处是错，已改（R7 就地改为只要求可恢复的闸开闸；停机的式子补上标记生效等待）。
- **2026-12-28 查重回写**：第 2 节「几个数之间要算得拢」加一条，和 S55 合用时的顺序与时间账指到 S55 第 6 节。
