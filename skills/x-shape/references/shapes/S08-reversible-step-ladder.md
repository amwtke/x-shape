<!-- 由 tools/build_skill.py 从 shapes/S08-reversible-step-ladder.md 生成，不要手改。原文：https://github.com/amwtke/x-shape/blob/master/shapes/S08-reversible-step-ladder.md -->

# S08 可逆步骤梯（Reversible Step Ladder）

> **一句话**：一个过程是静态声明的有序步骤表，每步同时写明「做」和「撤销」；引擎记录走到第几步，失败时从失败点逆序执行已完成步骤的撤销，下线就是同一张表反着走。
> **属于**：[X05 步骤链与撤销](X05-steps-and-undo.md)｜**填补的空白**：补偿回滚｜**证据**：5 个独立子系统有表驱动实例（CPU 热插拔、ALSA PCM、ASoC trigger、mac80211 sta 状态、Rust pin-init；设备电源管理为半表驱动），手写变体遍布全树，置信度 高（骨架），中（「撤销」的统一规则：内核各处差异大，见第 2 节旋钮）
> **来源笔记**：z07 7.3、z07 概览表（7.12、7.13）、z07 本分区特别问题的回答；z01 01.E1；z14 14.3；z11 11.4、11.13、11.14、z11 种子之外的发现；z10 10.10；z09 09.12；z17 17.6；z12 12.11；z13 13.1；z21 种子假设核对（第 7 条 mac80211）

## 1. 什么时候用
- 业务文档写「开通要经过 A、B、C、D 四步，任何一步失败，前面做过的要按相反顺序退回去」。
- 业务文档给出一张固定的步骤清单（开户、开通、下单、入驻），并且每一步旁边写了「失败时怎么补偿」。
- 业务文档说「下线 / 注销 / 退订就是把开通的步骤倒着做一遍」，上线和下线要共用同一份步骤定义，不允许两份清单各写一遍而逐渐不一致。
- 业务文档区分「可以拒绝的前置准备」和「一旦开始就必须走完的收尾」，例如先校验、预占，最后才发通知、对外生效。
- 业务文档要求「失败后系统必须回到出发状态」，而且要能说清「回滚到哪一步、谁来回滚」。
- **不适用**：步骤数量在运行时才知道、资源是边走边申请的（申请几个就要退几个），用 S09；多个参与方先各自表态、全体同意才执行，用 S10；改动先在副本上做、校验后一次切换，用 S11；只是按顺序执行、失败后走一条固定清理路径、没有逐步撤销，不需要这个构形（对照：蓝牙初始化阶段表，见第 4 节）。
- **与 S09 的区别（最易混淆）**：S08 的步骤表是**静态声明**的，在流程运行之前就已经写好，每一步的撤销动作也写在表里，引擎按表走；S09 的释放动作是在**获取资源的那一刻动态登记**的，绑在某个作用域上，登记几个取决于运行时实际申请了几个。判别问题：「步骤清单在流程启动前就能完整列出来吗？」能，且每一步都有对应的撤销，用 S08；步骤数量或种类取决于运行时数据（循环里申请 N 个、按条件申请某些资源），用 S09。固定流程用 S08，数量不定的资源用 S09。
- **与 S10 的区别**：S08 里每一步是「做」，撤销是失败后的善后；S10 里每个参与方先被问「能不能」，全体同意才开始做，拒绝是协商结果而不是失败。

## 2. 构形
### 框架这边：固定的流程（业务代码不能改）
1. 引擎持有「当前位置」和「目标位置」，由两者大小比较得出方向：位置小于目标就向前走（做），否则向后走（撤销）。启动时先记下出发位置，作为失败后回滚的终点（`kernel/cpu.c:714-730`，`cpuhp_set_state`）。
2. 向前走时，按表的顺序逐步调用每步的「做」；某步没有填「做」就跳过：遍历函数 `cpuhp_next_state` 里用 `cpuhp_step_empty` 筛掉空步骤（`kernel/cpu.c:953`）；若 `cpuhp_invoke_callback` 真的被调到空步骤，它只 `WARN_ON_ONCE(1)` 后返回 0（`kernel/cpu.c:184-186`）。
3. 某步失败，引擎自己把方向取反、把目标改回出发位置、把当前位置往回挪一格（`kernel/cpu.c:733-760`，`cpuhp_reset_state`），然后用同一个遍历函数逆序调用「撤销」，直到回到出发位置（上行失败的调用点是 `kernel/cpu.c:1034-1036` 的 `cpuhp_invoke_callback_range(false, ...)`；`can_rollback_cpu` 在未开 `CONFIG_HOTPLUG_CPU` 时只允许 `st->state <= CPUHP_BRINGUP_CPU` 才回滚，`:1007-1018`）。失败的那一步本身两个方向都不被撤销或重做：上行时 `cpuhp_next_state` 先自增再执行，失败后 `cpuhp_reset_state` 把 `st->state--`；下行时先执行再自减，`cpuhp_reset_state` 把 `st->state++`（`kernel/cpu.c:945,950,755,757`）。步骤自己不知道回滚的存在。
4. 回滚过程中撤销再失败，引擎没有第二层补救，只告警（`kernel/cpu.c:1034-1036`，`WARN_ON`），不重试；AP 线程里回滚中再失败同样只 `WARN_ON_ONCE(st->rollback)`（`kernel/cpu.c:1118`）。例外是多实例安装失败后的回滚路径，`cpuhp_issue_call` 在撤销失败时直接 `BUG_ON(ret && !bringup)`（`kernel/cpu.c:2365`）。
5. 下线（正常方向相反的目标）用同一张表、同一个遍历函数，只是方向为向后；下线中途失败，反过来对已撤销的步骤重新执行「做」，回到出发位置（`kernel/cpu.c:1380-1397`，`cpuhp_down_callbacks`，其中 `WARN_ON` 在 `:1395`）。
6. 表里划出一段「不可失败段」：其中的步骤在引擎里被用忽略失败的方式遍历，失败只打日志、不触发回滚（`kernel/cpu.c:1295,1587`，`cpuhp_invoke_callback_range_nofail`；在线程里直接执行的原子段另有 `WARN_ON_ONCE`，`:1105-1107`）。不可逆的、对外可见的副作用只能放在这一段或表的末尾。

### 业务这边：要填的扩展点
| 扩展点 | 含义 | 必填 | 缺省时引擎怎么做 | 调用时机与上下文 |
|---|---|---|---|---|
| 步骤在表中的位置 | 一个枚举值，枚举顺序就是执行顺序 | 是 | 无缺省；业务代码不能自己写数字 | 声明时；动态使用者只能占「动态区」的位置，由引擎分配（`include/linux/cpuhotplug.h:123-124` 的 `CPUHP_BP_PREPARE_DYN`，`:243-244` 的 `CPUHP_AP_ONLINE_DYN`） |
| 做（startup） | 向前走到这一步时执行 | 否（可跳过） | 视为空步骤，直接跳过 | 向前走；引擎持有控制流，可失败，仅可返回错误码 |
| 撤销（teardown） | 向后走或回滚到这一步时执行 | 否（可跳过） | 视为空步骤，直接跳过，不报错 | 向后走或回滚；不得失败（注释「rollback are not allowed to fail」在 `cpuhp_rollback_install` 上，`kernel/cpu.c:2372`；注释「teardown callback is currently not allowed to fail」在 `__cpuhp_remove_state_cpuslocked` 上，属于状态移除而非回滚，`:2588`） |
| 步骤名 | 日志和调试用的名字 | 是 | 无 | 引擎打日志时使用 |
| 多实例变体 | 同一步骤对多个对象依次执行时，每次调用多带一个对象参数 | 否 | 单对象 | 与单对象回调不能混用 |

### 设计旋钮
- **步骤是静态枚举，还是可动态插入**：CPU 热插拔两者并存，具名固定状态写死在枚举里，另有动态区（`CPUHP_BP_PREPARE_DYN` 后留 20 个、`CPUHP_AP_ONLINE_DYN` 后留 40 个，`include/linux/cpuhotplug.h:123-124,243-244`）让使用者只依赖「在哪个固定锚点之后」；ALSA 的 `action_ops` 和 ASoC 的 trigger 表是完全静态的 `const` 表。业务落地选静态枚举，除非确有插件式扩展需求。
- **撤销缺省时的含义**：三种。cpuhp 里缺省是「跳过」；ALSA 里 `undo_action` 可为空，且空表示「这类操作被设计成不可回滚的收尾类」，stop、suspend、reset、prepare、drain_init 五个操作的 `struct action_ops` 初始化里都没有 `.undo_action` 字段（`sound/core/pcm_native.c:1554,1739,1934,1984,2092`，各自是 `snd_pcm_action_stop` 等表的起始行）；Rust 的 `pin_init!` 里每个字段由宏自动生成撤销，业务不写。业务落地必须选一种并显式化：每步要么写撤销，要么写明「无需撤销」。
- **有没有不可失败段**：cpuhp 有（STARTING/DYING 一段）；mac80211 在状态上升时先通知驱动、驱动可失败，下降时驱动不得失败，否则 `WARN_ONCE`：上升方向 `drv_sta_state` 出错就 `return err`（`net/mac80211/sta_info.c:1397-1403`），下降方向对 `err` 只 `WARN_ONCE`（`:1474-1481`）；热补丁的 `pre_patch` 可失败，另三个回调返回 `void`（`include/linux/livepatch_external.h:26-51`）；ALSA 的 pre 可失败、undo 与 post 返回 `void`。共性是：可拒绝的动作放前面，不可拒绝的放后面。
- **撤销自身失败怎么办**：内核里没有一处做「重试」或「再补偿」。cpuhp 只 `WARN_ON`；ASoC 的 trigger 回滚把每个停止步骤 `trigger[stop][i - 1]` 都执行一遍，用 `ret = r` 记下最后一个错误（`sound/soc/soc-pcm.c:1265-1269`）；mac80211 `WARN_ONCE`。业务落地要自己决定：记入补偿失败表、转人工，这是内核给不出答案的部分（见第 8 节）。
- **同一步骤对多个对象执行时怎样回滚**：cpuhp 的 `cpuhp_rollback_install` 只对已经执行过「做」的对象（`cpu >= failedcpu` 时 `break`，且 `cpustate >= state`）通过 `cpuhp_issue_call(cpu, state, false, node)` 调撤销，不撤销失败者自己（`kernel/cpu.c:2372-2391`）；ALSA 链接组 `snd_pcm_action_group` 同样只撤销失败成员之前的成员（`if (s1 == s) break;`），且按组内**正序**而不是逆序（`sound/core/pcm_native.c:1272-1278`，函数在 `:1246-1301`），而无链接的单流版本 `snd_pcm_action_single` 在 `do_action` 失败时对失败者自己调 `undo_action`（`:1317-1318`，函数在 `:1306-1321`）。「失败者是否自己撤销」必须在落地时统一规定，内核两处就不一致。

### 落地时要定的事
内核的步骤梯跑在一个不会中途消失的进程里，进度记在内存就够。业务系统不是这样。下面四项构形本身不规定，每次落地必须逐项定下来；每种选择的后果由检查器穷举得出，见 [formal/README.md](https://github.com/amwtke/x-shape/blob/master/formal/README.md)。

| 要定的事 | 选项与后果 |
|---|---|
| 「做到第几步了」记在哪 | 只记内存：进程一没，已做的步骤就留在外面没人撤。落盘但先做后记：最后那一步可能做了却没记上，同样漏撤。落盘且**先记后做**：不漏 |
| 决定回退的那一刻要不要落盘 | 不落盘：回退到一半进程没了，重启后可能误以为该接着往前做，结果是后面的步骤做了、前面的却已经撤了。**要落盘** |
| 某一步调出去以后结果不明（超时）怎么办 | 当成普通失败、不撤销这一步：它可能其实做成了，留在外面。**回退时连这一步一起撤销**；如果已经过了收不回的步骤，就留在这一步重做到查清为止 |
| 多个实例同时处理同一件事 | 检查器还没有覆盖这一项。落地时用状态机占坑或唯一键挡住 |

一旦选了落盘，写步骤的人要多守三条（迁移新增，内核里没有对应物）：

- 步骤可以重做：做两次和做一次效果一样。
- 撤销可以重复执行。
- 撤销要容忍「这一步其实没做成」。

这三条在「只记内存、进程不会没」的前提下不需要，所以内核的规则表里没有它们。

## 3. 唯一写法规则
| 编号 | 规则 | 内核证据 | 内核里谁来检查 |
|---|---|---|---|
| R1 | 每步必须写明撤销，或显式声明「无需撤销」；不允许留空而含义不明 | cpuhp 遍历时静默跳过空步骤（`kernel/cpu.c:953`，`cpuhp_step_empty`；`:184` 处是 `WARN_ON_ONCE(1)` 的兜底）；ALSA 的 `snd_pcm_action_stop` 表没有 `.undo_action`，表示不可回滚（`sound/core/pcm_native.c:1554`） | 内核两处都允许留空且不报错，仅约定。显式声明「无需撤销」是**迁移新增** |
| R2 | 撤销不得失败，只能返回成功或只做尽力而为 | `kernel/cpu.c:2372`（`cpuhp_rollback_install`）、`:2588`（`__cpuhp_remove_state_cpuslocked`，状态移除）注释；mac80211 下降方向 `WARN_ONCE`（`net/mac80211/sta_info.c:1474-1481`）；ALSA `undo_action`、`post_action` 返回 `void`（`sound/core/pcm_native.c:1235-1238`）；热补丁三个后置回调返回 `void`（`include/linux/livepatch_external.h:26-29` 的 `klp_post_patch_t` 等 typedef） | 类型层面：撤销扩展点返回 `void`（ALSA、热补丁）；运行期：`WARN_ON`/`WARN_ONCE`（cpuhp 主路径、mac80211），多实例安装回滚是 `BUG_ON`（`kernel/cpu.c:2365`）。cpuhp 的撤销签名仍返回 `int`，所以主路径只靠告警（`WARN_ON`），多实例安装回滚路径更强，是 `BUG_ON`（`kernel/cpu.c:2365`） |
| R3 | 顺序只来自表，业务代码不得指定或假设执行顺序 | `enum cpuhp_state` 按枚举值定序，动态使用者只能占动态区（`include/linux/cpuhotplug.h:123-124,243-244`，`CPUHP_BP_PREPARE_DYN`、`CPUHP_AP_ONLINE_DYN`）；OPP 升降频顺序只写在核心一处，由 `scaling_down` 判定方向（`drivers/opp/core.c:1323-1387`） | 引擎只有一个遍历函数，业务没有写顺序的入口。表与类型枚举的长度一致由 `BUILD_BUG_ON(ARRAY_SIZE(dapm_up_seq) != SND_SOC_DAPM_TYPE_COUNT)` 编译期保证（`sound/soc/soc-dapm.c:1781-1782`） |
| R4 | 步骤之间不互相调用，步骤只通过 Context 交换数据 | 分级 initcall 的设计目的就是「不允许每个子系统互相调用对方的初始化函数」（z13 13.1 笔记原话，未回源核对） | 仅约定 |
| R5 | 回滚由引擎决定，步骤不自己回滚，也不知道自己是否在回滚中 | `cpuhp_reset_state` 在核心里翻转方向（`kernel/cpu.c:733-760`）；步骤回调只有方向不同的两个入口 | 结构保证：步骤拿不到引擎状态；步骤内部自行回滚属于仅约定 |
| R6 | 校验类的步骤（pre）不碰外部系统，外部副作用从「做」开始 | ALSA 四段式：`snd_pcm_pre_start` 只检查状态并写两个运行时字段，不碰硬件（`sound/core/pcm_native.c:1438-1450`）；`snd_pcm_do_start` 才触发硬件（`:1452`），`snd_pcm_undo_start` 反向触发（`:1466`），`snd_pcm_post_start` 才提交状态（`:1475`） | 仅约定。注意内核的 pre 并非完全无副作用（会写运行时字段），所以规则只能写「不碰外部系统」 |
| R7 | 不可逆的副作用（对外可见、无法撤销）放在表的最后，或放进不可失败段 | ASoC 声卡绑定在 `snd_card_register` 成功之后才置 `card->instantiated = 1`（`sound/soc/soc-core.c:2305`），其后还有 `snd_soc_dapm_sync` 等收尾，不是整个函数的最后一行；cpuhp 的 DYING/STARTING 段用 `cpuhp_invoke_callback_range_nofail` 按忽略失败的方式执行（`kernel/cpu.c:1295,1587`） | cpuhp：遍历函数的 `nofail` 参数（运行期）；其余仅约定 |
| R8 | 表必须覆盖所有类型，漏填要能被发现 | DAPM 上下电顺序表 `dapm_up_seq`、`dapm_down_seq` 与类型枚举等长（`sound/soc/soc-dapm.c:74,115,1781-1782`） | 编译期 `BUILD_BUG_ON`（`:1781-1782`）；漏填值为 0 的运行期 `WARN_ONCE(sort[a->id] == 0, ...)`（`:1789-1790`） |
| R9 | 手写阶梯形态下：标签名写动作、按获取顺序倒排、一个标签一条释放 | `Documentation/process/coding-style.rst:526-595`；`drivers/base/dd.c:776-788` 的 `dev_groups_failed`、`probe_failed` 等 `*_failed` 标签；`kernel/fork.c:2478-2535` 的 `bad_fork_core_free`、`bad_fork_free` 等 `bad_fork_*` 标签 | 仅约定；checkpatch 只检查标签缩进，未找到针对 `err1` 命名的检查 |

## 4. 内核实例
<!-- example:begin -->
源码走读（框架的固定流程、一个实现者写了什么、写错了谁来拦；代码逐字摘录并经脚本核对）：[examples/S08-reversible-step-ladder.md](https://github.com/amwtke/x-shape/blob/master/shapes/examples/S08-reversible-step-ladder.md)
<!-- example:end -->

| 子系统 | 引擎在哪 | 扩展点是什么 | 规模 | 证据 |
|---|---|---|---|---|
| CPU 热插拔 | `kernel/cpu.c` | `startup`/`teardown` 两个函数加枚举位置 | `cpuhp_setup_state*` 调用 311 处（本次独立核对：在源码根下 `rg -c 'cpuhp_setup_state\w*\(' -g '*.c' -g '*.h'` 求和，248 个文件；原卡写 326） | `kernel/cpu.c:1021-1039,1380-1397`；`include/linux/cpuhotplug.h:57-248` |
| ALSA PCM | `sound/core/pcm_native.c` | `struct action_ops` 四个函数，静态 const 表 | 8 个实例，其中 3 个带 undo（start、pause、resume） | `sound/core/pcm_native.c:1230-1239,1246-1301,1490,1670,1845` |
| ASoC trigger | `sound/soc/soc-pcm.c` | 二维函数表 `trigger[order][TRIGGER_MAX]`，启动失败映射成对应停止命令，停止段反向执行并带回滚标志 | 1 个引擎，独立实现 | `sound/soc/soc-pcm.c:1184-1272` |
| mac80211 | `net/mac80211/sta_info.c` | 状态阶梯 NONE-AUTH-ASSOC-AUTHORIZED，每步通知驱动；上升可失败、下降不得失败 | 1 个阶梯 | `net/mac80211/sta_info.c:1397-1407,1474-1481` |
| 设备电源管理（半表驱动） | `drivers/base/power/main.c` | 设备上的各阶段回调，引擎遍历设备列表 | 挂起 4 阶段（prepare、suspend、late、noirq）对应恢复阶段 | 见下文失败分支 |
| Rust pin-init | `rust/pin-init/internal/src/init.rs` | 每个字段一个撤销守卫，成功后统一丢弃 | `pin_init!`/`try_pin_init!` 145 行 57 文件（独立核对：在源码根下 `rg -c 'pin_init!'`（已覆盖 `try_pin_init!`） 求和，含文档和样例；原卡写 99 行 52 文件） | `rust/pin-init/internal/src/init.rs:332-362` |
| 对照：蓝牙 hci_sync | `net/bluetooth/hci_sync.c` | 静态阶段表，首错即停（`hci_init_stage_sync` 里 `if (err) return err;`） | 9 张表（`rg -n 'struct hci_init_stage \w+\[\]' net/bluetooth/hci_sync.c`；原卡写 10） | `net/bluetooth/hci_sync.c:3620-3639`；失败走固定清理（`:5197` `hci_dev_init_sync` 失败后的 `else` 分支起），没有逐步撤销 |
| 对照：DRM commit_tail | `drivers/gpu/drm/drm_atomic_helper.c` | 固定阶段序列，可整体替换 | 29 处 `.atomic_commit_tail =`（独立核对：源码根下 `rg -c '\.atomic_commit_tail\s*='` 求和为 29） | `drivers/gpu/drm/drm_atomic_helper.c:1983-2001`，序列没有撤销阶段，是阶段流水线而非可逆梯 |
| 对照：分级 initcall | `init/main.c` | 只有「做」，返回非零只告警，不阻断 | 2461 处（笔记计数，未复核） | 没有撤销，不是本构形 |

**设备电源管理的失败分支（补查）**：每个挂起阶段内部，一个设备失败后把错误记入全局 `async_error`，本阶段的循环随即停止，未处理的设备由 `list_splice_init` 并入 `dpm_late_early_list`，以便恢复时一并处理（`drivers/base/power/main.c:1762-1773`，以 `dpm_suspend_late` 为例）；该阶段函数末尾发现错误，立即调用上一阶段对应的恢复函数，把已挂起的设备恢复回去（`dpm_suspend_noirq` 在 `:1588-1599`（出错调 `dpm_resume_noirq`），`dpm_suspend_late` 在 `:1777-1781`（出错调 `dpm_resume_early`））；组合函数 `dpm_suspend_end` 再对 noirq 失败补一次 `dpm_resume_early`（`:1791-1805`）。整个挂起的失败由调用方 `kernel/power/suspend.c:523-528` 跳到 `Recover_platform`，该标签 `goto Resume_devices`，进而调 `dpm_resume_end`（`:549-551,538`）。结论：设备电源管理的回滚由引擎在阶段出口（noirq、late 在阶段函数里，其余由调用方 `dpm_resume_end`）触发，步骤本身不写；但阶段序列是写死在函数里的，不是一张可声明的表，且恢复回调的返回值同样只记录不回滚。

### 最小真实示例
```c
// kernel/cpu.c:1027-1037（cpuhp_up_callbacks，节选）
	ret = cpuhp_invoke_callback_range(true, cpu, st, target);
	if (ret) {
		pr_debug("CPU UP failed (%d) CPU %u state %s (%d)\n",
			 ret, cpu, cpuhp_get_step(st->state)->name,
			 st->state);

		cpuhp_reset_state(cpu, st, prev_state);
		if (can_rollback_cpu(st))
			WARN_ON(cpuhp_invoke_callback_range(false, cpu, st,
							    prev_state));
	}
```
第 1 行是向前走（做）；`cpuhp_reset_state` 由引擎翻转方向；第 8-9 行用同一个遍历函数向后走（撤销），失败只 `WARN_ON`，没有第二层补救。业务代码只出现在被遍历的回调里，一行控制流都不写。

## 5. 迁移到业务系统
### 业务元素到代码元素
| 业务文档里的元素 | 代码元素 |
|---|---|
| 流程里的一个步骤（开户、预占库存、扣券） | 步骤枚举里的一个常量，加表里的一行（一行一步） |
| 「失败时怎么补偿」 | 该行的撤销函数；没有补偿时写明「无需撤销」及理由 |
| 步骤顺序 | 枚举常量的声明顺序，或表里 `step()` 的书写顺序，只此一处 |
| 步骤之间要传的数据（账户号、订单号） | Context 对象里的字段，「做」写入，「撤销」读取 |
| 「这一步之后就不能回头了」（通知客户、对外生效） | 表末尾的「不可回头段」里的一行 |
| 「退订 / 注销」 | 同一张表向后走：对已完成的步骤依次调用撤销 |

### 落地草图
以下是示意，不是定稿 API。

```java
enum Provision { CREATE_ACCOUNT, RESERVE_QUOTA, BIND_BILLING, NOTIFY_CUSTOMER }

static final StepLadder<ProvisionCtx> LADDER = StepLadder.<ProvisionCtx>builder("provision")
    .step(Provision.CREATE_ACCOUNT, ctx -> ctx.accountId(accounts.create(ctx.req())),
                                    ctx -> accounts.close(ctx.accountId()))
    .step(Provision.RESERVE_QUOTA,  ctx -> ctx.quotaTicket(quota.reserve(ctx.req())),
                                    ctx -> quota.release(ctx.quotaTicket()))
    .step(Provision.BIND_BILLING,   ctx -> billing.bind(ctx.accountId()),
                                    Undo.notNeeded("计费绑定由账户关闭时级联删除"))
    .irreversibleTail()                       // 之后的步骤不可失败、不可撤销
    .step(Provision.NOTIFY_CUSTOMER, ctx -> mailer.sendBestEffort(ctx.accountId()))
    .build();                                  // 顺序、覆盖、撤销缺失在这里检查，错误一次性抛出

Outcome o = LADDER.run(new ProvisionCtx(req));     // 失败：引擎逆序补偿，返回失败步骤和补偿结果
LADDER.runBackward(ctx, Provision.CREATE_ACCOUNT); // 注销：同一张表向后走
```
撤销函数是只接收 Context、没有返回值的函数；撤销若抛异常，引擎记入 Outcome 的补偿失败列表并继续往前撤销，不重试（这是迁移新增，内核没有对应物）。

### 定义构建期应检查的规则
- 每个步骤要么有撤销函数，要么用 `Undo.notNeeded(理由)` 显式声明，理由不能为空（R1，迁移新增）。
- 步骤标识必须是枚举常量，不允许重复；若声明「覆盖全部枚举」，漏一个常量就抛错（R8）。
- `irreversibleTail()` 之后只能出现不带撤销的步骤，之前不能出现不带撤销的步骤，`NOTIFY_CUSTOMER` 这类对外动作必须在尾段（R7）。
- 撤销函数的类型没有返回值和受检异常（R2）；步骤的「做」不接收引擎的回滚状态（R5）。
- 至少一个步骤；Context 类型在整张表里一致（R4）。

### 典型场景
- **开户开通**：建账户、占额度、绑计费、发欢迎通知；前三步各有撤销，通知放在不可回头段。任何一步失败，对已完成的步骤逆序补偿。
- **下单**：锁库存、扣优惠券、创建订单、通知仓库。注销订单时用同一张表向后走，库存和优惠券按相反顺序退回。
- **租户入驻**：初始化库表、写默认配置、预热缓存、对外开放入口；开放入口是不可回头段。

## 6. 与其它构形的关系
- **与 MyLuncher**：MyLuncher 是一串按优先级排序的处理器，引擎逐个调用 `process(ctx)`，任一步抛异常则记入 ctx 后中止（`survey/z00-existing-shapes.md` 3.1 节），**没有**撤销扩展点，也没有逆序补偿。S08 是它的自然延伸：给每个步骤加一个撤销扩展点，失败时由引擎从失败点逆序补偿，步骤顺序改由枚举或书写顺序而不是 `@SortOrder` 数字给出，Context 对象沿用。把现有 MyLuncher 的步骤升级成可逆步骤梯时，原来的「提前成功结束」不再适用（见第 8 节）。
- **与 statemachine**：状态机描述「对象在哪些状态之间迁移、由什么事件触发」，S08 描述「一次过程中依次做哪些步骤」。mac80211 的阶梯是两者的交界：状态相邻迁移，每步通知驱动。业务上若流程是事件驱动、能停在中间状态等待外部输入，用状态机；若是一口气走完、失败就整体回退，用 S08。
- **与 pipeliner**：数据流管道处理的是数据批次，S08 处理的是一次业务操作的副作用，不同层。
- **常一起用**：S09（单个步骤内部，数量不定的资源用作用域登记释放）；S15（发布放在最后一步，释放只有一个出口，对应本构形的不可回头段）；S10（多方先协商，通过后才进入 S08 的步骤表）。
- **与 S09 的区别（最易混淆）**：S08 是静态声明的一张步骤表，「做」和「撤销」成对写在表里，引擎按表走；S09 是在获取资源的那一刻动态登记释放动作，绑在某个作用域上，作用域结束时逆序释放。固定流程用 S08，数量不定的资源用 S09。一个步骤的「做」里如果要循环申请 N 个资源，N 个资源的释放用 S09，整步的撤销仍写在 S08 的表里。
- **与 S10 的区别**：S10 的每个参与方先被问「能不能」，S08 没有这个询问阶段。
- **与 S11 的区别**：S11 在副本上改、校验后一次切换，不需要撤销；S08 直接改真实对象，靠撤销回到出发状态。

## 7. 给 coding agent 的约束
**选型判据**：业务文档里能列出固定的步骤清单，并且至少两步带有副作用需要补偿，选 S08；步骤数取决于运行时数据，选 S09；先协商后执行，选 S10。

**生成代码时的硬规则**（每条都能写成检查）：
1. 每个步骤必须同时给出撤销函数，或 `Undo.notNeeded(理由)`；缺一不可（检查：构建期）。
2. 撤销函数不得抛出受检异常、不得返回错误；失败只由引擎记录（检查：类型签名）。
3. 步骤函数里不得 try-catch 后自行回滚前面的步骤，不得调用别的步骤函数（检查：评审或静态规则，仅约定）。
4. 顺序只能由表给出：不得在步骤里读取或判断「当前是第几步」（检查：Context 不暴露位置）。
5. 对外可见且不可撤销的动作（发通知、对账文件落地）只能放在 `irreversibleTail()` 之后（检查：构建期）。
6. 步骤标识使用枚举常量，不使用字符串字面量（检查：类型）。
7. 一张表同时服务上线和下线，不得另写一份「下线步骤清单」（检查：评审）。

**验收办法**：对每一步 k 分别注入失败，断言恰好 1 到 k-1 步的撤销按相反顺序被调用一次、第 k 步自己的撤销按所选规则（旋钮「失败者是否自己撤销」）处理、Context 回到出发状态；再注入撤销失败，断言其余撤销仍被执行且失败被记录；最后断言尾段步骤在任何失败下都不会执行到撤销。内核的对应做法是 coding-style 要求的「模拟错误测试每条出口」（`Documentation/process/coding-style.rst:595`）。

**通用规矩**：除了上面的硬规则，还要守每张卡都适用的两条，见 [通用规矩](common-rules.md)：G1 缺省从严，放宽要显式写；G2 撞名、缺项、写了不生效，都当场报错。本卡已有对应规则的以本卡为准。

## 8. 遗留问题
- **撤销失败的处理**：内核没有任何一处给出处理办法，只有告警。业务落地里的补偿失败表、重试、转人工，是迁移新增，没有内核证据。
- **失败步骤自己是否撤销**：内核两处不一致（ALSA 链接组不撤销失败者，ALSA 单流版和 ASoC 的停止序列会对失败者执行撤销）；本卡没有替业务选定，落地时必须选一种。
- **「撤销」的统一规则只有中等置信度**：表驱动、撤销成对声明的实例只有 cpuhp 一个是真正的开放注册表；ALSA 是静态表且撤销可选；DAPM 上下电表是「类型到相位」的表而不是撤销对（上下电顺序数组各自独立，不是同一步的做与撤销）；DRM commit_tail 没有撤销；OPP（`drivers/opp/core.c:1323-1387`）只按升降方向调整顺序，出错直接返回，没有回滚，因此**不能**作为补偿回滚的证据，笔记 z10 10.10 也已说明。
- **MyLuncher 的 ctx 提前结束**：可逆步骤梯里「提前成功结束」的语义没有内核对应，需要业务自行规定。
- **同步与异步**：内核实例全部是同步遍历（电源管理有异步设备，但出错语义同样是全局记录）；跨进程、跨服务的补偿（步骤是远程调用，进程可能在中途崩溃）需要持久化当前位置，内核没有对应物，应与 statemachine 的 `TransitionJournal` 类扩展点结合，未调研。
- **未回源核对**：initcall 2461 处仍是笔记计数。`pin_init!` 与 `.atomic_commit_tail =` 已在独立核对中重跑（见上）。
- **与笔记不一致之处**：(1) 笔记 z07 7.3 说回滚「不允许失败」注释在 `kernel/cpu.c:2372`，实际该注释属于多实例安装失败后对其它 CPU 回滚的函数 `cpuhp_rollback_install`，而主路径的回滚（`cpuhp_up_callbacks`/`cpuhp_down_callbacks`）对撤销失败只有 `WARN_ON`，多实例安装回滚经 `cpuhp_issue_call` 时撤销失败是 `BUG_ON`（`kernel/cpu.c:2365`）；(2) 笔记 z11 11.13 未写明 ALSA 链接组的撤销是按组内正序执行，不是逆序（`sound/core/pcm_native.c:1272-1278`）；(3) 笔记说 ASoC 回滚「逆序执行」，实际是停止序列整体反向执行，且对没有启动过的步骤也会调用，靠回滚标志让回调自行识别（`sound/soc/soc-pcm.c:1265-1269`）；(4) 笔记 z11 11.13 称 pre 只校验，实际 `snd_pcm_pre_start` 会写两个运行时字段（`sound/core/pcm_native.c:1438-1450`）；(5) 笔记 z07 7.12 未读失败分支，本卡补读：回滚由阶段出口或调用方触发，见第 4 节。
- **独立核对（2026-12-14）**：引用共 97 条；改写为完整路径 8 条；行号修正 1 条；说法按源码改写 5 条（空步骤的处理、多实例回滚撤销失败是 `BUG_ON`、`card->instantiated` 不是最后一步、电源管理失败分支的「跳过」、DAPM 漏填告警位置）；删除证据 0 条；补标识符 24 条；计数抽查 4 个、修正 3 个（`cpuhp_setup_state*` 326 改 311、`pin_init!` 99/52 改 145/57、hci 阶段表 10 改 9）。未能核实：initcall 2461 处的计数、分级 initcall 设计目的那句原话（R4，来源是笔记）、Rust pin-init 撤销守卫的逐行语义。CPU 热插拔回滚逻辑已在 `kernel/cpu.c` 亲自核对：`cpuhp_up_callbacks`/`cpuhp_down_callbacks` 失败后调 `cpuhp_reset_state` 翻转方向并回到出发位置，失败步骤本身不撤销，结论成立，补充了未开 `CONFIG_HOTPLUG_CPU` 时的 `can_rollback_cpu` 限制。
