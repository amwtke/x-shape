<!-- 由 tools/build_skill.py 从 shapes/S22-hook-verdict-stack.md 生成，不要手改。原文：https://github.com/amwtke/x-shape/blob/master/shapes/S22-hook-verdict-stack.md -->

# S22 钩子点与裁决栈（Hook Points and Verdict Stack）

> **一句话**：主流程在固定的、有名字的位置开钩子；互相独立的策略模块挂在同一个钩子上，每个模块对「这一次事件」返回一个种类固定的裁决（枚举，或能带原因的封闭类型）；引擎按钩子类别规定一次合并规则、没人挂时的缺省值、全都没意见时的结论，主流程不知道有哪些模块。
> **属于**：[X12 钩子](X12-hooks.md)｜**填补的空白**：权限钩子｜**证据**：5 个独立子系统（LSM、netfilter、tc、seccomp、PCI 错误恢复），置信度 高。block 层 rq_qos 只有「钩子栈」骨架、没有裁决（回调全是 void），不计入复现
> **来源笔记**：z09 09.1；z09 09.2；z09 09.3；z09 09.13；z09 09.14；z04 04.1；z04 04.8；z04 04.16；z04 04.20；z04「3. 四套裁决码对照表」；z08 概览表（08.11 一行）；z05 05.17；z12 12.8

> 只为写业务代码而来：读第 1 节、第 5 节、第 7 节就够，要遵守的都在这三节里。第 2 到 4 节和第 8 节讲内核里是怎么做的、证据在哪儿。

## 1. 什么时候用
- 业务文档说「下单（支付、提现）这一步要过风控、合规、黑名单检查」，而且这些检查由不同团队各自开发、各自上下线。
- 文档规定「任何一项检查不通过就拒绝」，或者「命中黑名单立即拒绝，不再跑后面的检查」。
- 文档说「以后会有新的检查接进来，不要改下单主流程」。
- 文档要求说清楚「一个检查都没有时怎么办」（默认放行还是默认拒绝）。
- 文档里有「都不反对就算通过」「没有规则命中时怎么办」这类说法，要求写清楚：检查挂着，但每个都说这一次不归它管。
- 有些检查的结果不是简单的过或不过，例如「转人工复核」「由外部系统决定」，需要主流程把这一单交出去。
- 需要事后回答「这一单是被哪个检查拦下的」。

**不适用 / 容易混淆**
- **S25 约束聚合**（最易混淆）：S22 针对**一次具体的事件**（这一笔订单、这一次提现），各模块各给一个裁决，合并成放行或拒绝，事件结束裁决即作废；S25 针对**一个共享的量**（某客户的单日限额），各方长期挂着各自的约束，合并出一个持续有效的生效值，约束撤掉才重新计算。判别：问「是对某一次事件表态」还是「对一个量长期设条件」。风控限额检查本身在 S22 的钩子里执行，但「限额是多少」由 S25 算出。
- **S20 事件通知链**：事后通知、各订阅方互不影响、没有合并出来的结果，用 S20。S22 的钩子在事件**发生之前**，结果决定事件能否发生。事前表决默认都用 S22，一票否决也是；只有检查者本来就是一条事件链的订阅方，当场做了准备、有人否决后要靠事件通知它撤回，才用 S20 的事前事件加回滚事件。
- **占用资源**：S22 的检查者默认只看、不占。「检查时库存够」不等于「占到了库存」，检查完到真正扣减之间别人可能先拿走。要保证占到，扣减那一步自己带条件（库存够才扣，扣不到就失败），或者用 S10 先预占。检查者进门时就要占住名额、额度，事情做完再确认或归还的，仍是 S22，但要加一个收尾回调：引擎只对放行过的模块倒序调它，写法见 [进门可否决，放行过的倒序收尾](https://github.com/amwtke/x-shape/blob/master/archs/spring/x12/S22-handler-interceptor.md)。
- **S23 规则表**：钩子后面某一个模块如果是「条件加动作」的清单，那是 S23；S22 管的是多个模块之间怎么合并，S23 管的是一个模块内部怎么求值。
- **S04 认领链**：「第一个认领的处理」，只选一个处理者；S22 要每个模块都表态。
- **S10 三段式协商**：参与方是写死的一组，各自先预留、全体同意后再逐个确认，有人不同意就逐个取消，用 S10。S22 的检查者可多可少、随时能加；占了东西时也只有一个收尾回调，由引擎调，没有「确认」这一轮协商。

## 2. 构形
### 框架这边：固定的流程（业务代码不能改）
1. **钩子清单**写在唯一的一个文件里，一行一个钩子：名字、裁决类型、没人挂时的缺省值。LSM 是 `include/linux/lsm_hook_defs.h`，一行 `LSM_HOOK(int, 0, capable, ...)`；`^LSM_HOOK(` 共 273 行，其中 void 型 53 行，int 型 220 行，int 型里缺省值非 0 的有 17 行（如 `-EOPNOTSUPP`）。
2. **调用点**：主流程在固定位置调用一个以钩子命名的入口（`security_capable` 只有一句 `call_int_hook(capable, ...)`，`security/security.c:630-635`）。
3. **注册**：模块在启动期一次性登记「钩子名到实现」，扩展点数固定，登记不下的直接 panic（`security_add_hooks`，`security/lsm_init.c:367-375`）。netfilter 的登记按（协议族，钩子点）找链，按优先级插入（`net/netfilter/core.c:151`）。
4. **遍历**：引擎按模块顺序逐个调用，把返回值和合并规则比较，决定继续还是停止（LSM：`security/security.c:454-471`；netfilter：`net/netfilter/core.c:616-646`）。
5. **空栈**：没有模块时直接返回缺省值，不进入遍历（LSM 的结果变量以缺省值起步；netfilter 的 nf_hook 里局部变量 `ret` 初值为 1 即放行，`include/linux/netfilter.h:233`）。有模块挂着、但每个都没表态是另一种情况；**迁移新增**：它的结论单独写明（R11），内核里常和空栈是同一个值。
6. **善后**：拒绝时的资源回收由引擎做，模块不得自己释放后再返回拒绝（`NF_DROP` 时 `kfree_skb_reason`，`net/netfilter/core.c:627-629`）。

### 业务这边：要填的扩展点
| 扩展点 | 含义 | 必填 | 缺省时引擎怎么做 | 调用时机与上下文 |
|---|---|---|---|---|
| 钩子清单行 | 钩子名、裁决类型、缺省值 | 是（加钩子就是加一行） | 无，不登记就没有这个钩子 | 编译期展开 |
| 裁决枚举值 | 本钩子允许的裁决 | 是 | 返回枚举外的值：netfilter 触发 `WARN_ON_ONCE`（`net/netfilter/core.c:641-643`），XDP 丢包加告警 | 模块返回时 |
| 钩子实现函数 | 对一次事件给出一个裁决 | 是 | 不实现该钩子即不参与 | 调用点之内，事件已被廉价检查筛过之后 |
| 顺序声明 | 优先级整数或配置串里的位置 | 多模块时必填 | netfilter 同优先级时后登记者排在前面（`net/netfilter/core.c:149-152`，隐式顺序）；BPF 型强制唯一（`net/netfilter/core.c:128-130`） | 登记时 |
| 空栈缺省 | 没人挂时的裁决 | 是（写在清单行里） | — | 引擎直接返回 |
| 全员没意见时的结论 | 挂着的模块都说「不归我管」时按什么算 | 裁决类型里有「没意见」时必填（写在清单行里） | 无，不写就在 `build()` 时抛出（R11） | 遍历完、没有任何模块表态时 |

### 设计旋钮
- **合并规则**：LSM——首个不等于缺省值的返回即停（拒绝不能被后面的模块洗白），void 钩子全部跑完（`security/security.c:441-451`）；netfilter——`ACCEPT` 继续，`DROP`、`STOLEN`、`QUEUE` 终止；seccomp——所有过滤器都跑，按数值取最小（最严），`ACTION_ONLY(cur_ret) < ACTION_ONLY(ret)`（`kernel/seccomp.c:415-421`）；tc 动作链——只有 `TC_ACT_PIPE` 继续（`net/sched/act_api.c:1181`）；PCI 错误恢复——有状态的投票合并，结果与顺序有关（`merge_result`，`drivers/pci/pcie/err.c:24-46`，见第 8 节，这是不该照抄的合并规则）。
- **顺序怎么定**：netfilter 整数优先级，升序执行，常量写在枚举里（`NF_IP_PRI_CONNTRACK = -200`、`NF_IP_PRI_NAT_DST = -100`、`NF_IP_PRI_FILTER = 0`，`include/uapi/linux/netfilter_ipv4.h:35-38`）；LSM 由启动配置串排序，能力模块固定第一、完整性模块固定最后（`include/linux/lsm_hooks.h:149-151`）；seccomp 的顺序无关紧要，因为合并是取最小。
- **钩子能否修改被检查的对象**：netfilter 可以（NAT 改包头前先 `skb_ensure_writable`，`net/netfilter/nf_nat_proto.c:73`）；seccomp 只读（传入的是只读的调用描述）；LSM 的多数钩子参数是 `const`。能改对象就意味着顺序变成语义的一部分，必须声明顺序。
- **有没有接管类裁决**：netfilter 有 `NF_STOLEN`（钩子接管，引擎不再碰，`net/netfilter/core.c:639-640`）、`NF_QUEUE`（交给用户态，回来后从该钩子序号继续，`net/netfilter/core.c:634-638`）；tc 有 `STOLEN`、`QUEUED`；XDP 有 `TX`、`REDIRECT`；LSM 和 seccomp 的 `USER_NOTIF` 之外没有接管。接管类裁决必须配套「谁负责最后处置」。
- **没人挂时的缺省**：LSM 每个钩子自带；netfilter 为放行；seccomp 为放行但有保险：链表为空时按「杀进程」处理而不是放行（`kernel/seccomp.c:412-414`）。
- **全员没意见时的结论**：nf_tables 直接挂在钩子上的链（基链），规则走完都没给结论（停在 `NFT_CONTINUE`）时，用链声明里的 `policy`（`net/netfilter/nf_tables_core.c:343-346`），建链时不写就是 `NF_ACCEPT`（`net/netfilter/nf_tables_api.c:3067`）；tc 入方向的分类器都不表态时，分类结果是 `TC_ACT_UNSPEC`（`net/sched/cls_api.c:1787`），`sch_handle_ingress` 照样走到末尾的 `return skb`（`net/core/dev.c:4476-4514`），和没挂时（`!entry` 直接返回，`:4462-4463`）一样；LSM 的 `security_task_prctl` 全部返回缺省值 `-ENOSYS` 时，主流程接着走自带的处理（`kernel/sys.c:2541-2545`）；landlock 受管的访问，沿路径找完也没有规则把它放开，就拒绝（最后返回 `allowed_parent1 && allowed_parent2`，`security/landlock/fs.c:943`；`is_access_to_paths_allowed` 为假时调用方返回 `-EACCES`，`:963-969`）。seccomp 没有「没意见」，每个过滤器都给动作，结果起步是 `SECCOMP_RET_ALLOW`（`kernel/seccomp.c:407`）。
- **钩子清单怎样维护**：LSM 用一份清单被多个站点展开（笔记称 5 个；独立核对 `rg 'lsm_hook_defs\.h' --glob '*.[ch]'` 在源码根得 9 处 `#include`，分布在 `security/security.c`、`security/bpf/hooks.c`、`kernel/bpf/bpf_lsm.c`、`include/linux/lsm_hooks.h`、`include/linux/bpf_lsm.h`，口径不同）；netfilter 没有清单，只有一个钩子点枚举（`include/uapi/linux/netfilter.h:42-49` 的 `enum nf_inet_hooks`）。

### 落地时要定的事
这张卡是从内核总结的。内核进程不会中途消失，没有数据库事务，通常也只有一个实例，所以上面的流程没有提下面这几件事。业务系统落地时要逐项定下来。每一条都有检查器穷举给出的反例，见 [formal/X12-hooks.md](https://github.com/amwtke/x-shape/blob/master/formal/X12-hooks.md)。

| 要定的事或要补的要求 | 类别 |
|---|---|
| 检查者抛异常必须算拒绝，不能算放行 | 补充说明 |
| 「没意见」不参与合并：不能当成一张通过票，更不能盖掉已有的拒绝 | 落地时要定 |

## 3. 唯一写法规则
| 编号 | 规则 | 内核证据 | 内核里谁来检查 |
|---|---|---|---|
| R1 | 裁决必须是具名枚举，不用裸整数 | netfilter 的 `NF_DROP/ACCEPT/STOLEN/QUEUE`（`include/uapi/linux/netfilter.h:11-17`）；tc 的 `TC_ACT_*`（`include/uapi/linux/pkt_cls.h:63-67` 起，`TC_ACT_OK`、`TC_ACT_SHOT`、`TC_ACT_PIPE`）；XDP 的 `enum xdp_action`，注释写明未知码丢包加告警（`include/uapi/linux/bpf.h:6541-6546`，`enum xdp_action` 与 `bpf_warn_invalid_xdp_action` 的注释） | 运行期：`nf_hook_slow` 的 `default` 分支 `WARN_ON_ONCE`；`bpf_warn_invalid_xdp_action`（`net/core/filter.c:9279`）。LSM 的裁决是 `int` 加缺省值比较，没有枚举，仅约定 |
| R2 | 合并规则由引擎按钩子类别定义一次，模块不得在自己内部再合并别人的结果 | `call_int_hook` / `call_void_hook`（`security/security.c:441-471`）；seccomp 的取最小（`kernel/seccomp.c:415-421`） | 编译期：`DECLARE_LSM_RET_DEFAULT_##RET` 按返回类型分派，只有 `int`、`void` 两支（`security/security.c:423-424`）；其余仅约定 |
| R3 | 钩子清单单一来源；新增钩子等于加一行清单加一个调用点 | `lsm_hook_defs.h` 被多个站点反复 include 展开（`security/security.c:123,150,429` 三处 `#include <linux/lsm_hook_defs.h>`，各自前面重新 `#define LSM_HOOK`，在 `:121,146,426`） | 编译期：展开出来的结构、默认值、调用表自然一致，漏改会编译失败 |
| R4 | 空栈缺省值显式写在清单行里 | `LSM_HOOK(int, -EOPNOTSUPP, inode_init_security, ...)`（`include/linux/lsm_hook_defs.h:118`）；nf_hook 的局部变量 `ret` 初值 1（`include/linux/netfilter.h:233`） | 编译期：清单行缺字段无法展开 |
| R5 | 叠加只能收紧，不能放宽 | seccomp 过滤器只增不减，新过滤器指向旧的（`kernel/seccomp.c:961`），合并取最小；头文件注释「min_t() over composed return values always selects the least permissive choice」（`include/uapi/linux/seccomp.h:32-36`）；landlock 每一层都必须授权才放行（`security/landlock/ruleset.c:628-645`，`landlock_unmask_layers` 开头的注释） | 结构强制：没有「移除过滤器」的接口；数值大小编码了严厉程度，枚举值的排序即合并规则 |
| R6 | 模块顺序显式声明，不靠登记先后 | netfilter 的整数优先级（`include/linux/netfilter.h:98-111`，`struct nf_hook_ops` 的 `priority` 字段）；LSM 的 `LSM_ORDER_FIRST/MUTABLE/LAST`（`include/linux/lsm_hooks.h:149-151`） | 运行期：`hooks_validate` 检查升序，但只在 `CONFIG_DEBUG_MISC` 下（`net/netfilter/core.c:173-191`）；同优先级的相对顺序仍由登记先后决定，是树里的违例 |
| R7 | 钩子放在廉价检查之后、不可逆动作之前；事后的钩子是 void，不能否决 | `bprm_check_security`（可否决，`include/linux/lsm_hook_defs.h:54`）排在 `bprm_committing_creds`（void，`:55`）之前 | 类型：void 钩子没有返回值可比较；位置仅约定 |
| R8 | 拒绝后的善后由引擎做，模块只返回裁决 | `NF_DROP` 时 core 自己 `kfree_skb_reason`（`net/netfilter/core.c:627-629`），带原因的 `NF_DROP_REASON`（`include/linux/netfilter.h:26`） | 仅约定；接管类裁决 `NF_STOLEN` 是显式的例外通道 |
| R9 | **迁移新增**：同一钩子上的模块之间不得互相读取对方的裁决或依赖对方先后 | 内核无对应物。PCI 投票合并依赖顺序是反例（`drivers/pci/pcie/err.c:24-46`） | 业务里在 `build()` 时检查：同钩子的模块不得声明相互依赖，合并函数必须与顺序无关或顺序已声明 |
| R10 | **迁移新增**：可否决钩子与仅通知钩子分开声明，后者的返回值被引擎忽略 | 内核由 `int`/`void` 区分（R2） | 业务里在清单行里标记 `VETO` 或 `OBSERVE`，`build()` 时检查 |
| R11 | 裁决类型里有「没意见」这一种时，全员没意见的结论要事先定好、写在声明里。**迁移新增**：这个结论和空栈缺省分开写。**迁移新增**：决定放不放行的钩子，两者都写拒绝，要放宽得在清单行里显式写 | 结论事先定好：nf_tables 的 `NFT_CONTINUE`（`include/uapi/linux/netfilter/nf_tables.h:65`）走到基链末尾按链声明的 `policy`（`net/netfilter/nf_tables_core.c:343-346`）；LSM 的 `task_prctl` 在清单里声明缺省值 `-ENOSYS`（`include/linux/lsm_hook_defs.h:258`），表示没人认领（`security_task_prctl` 只记非缺省的结果，`security/security.c:3215-3230`），多数 LSM 钩子的缺省值 0 就是放行，分不出「没意见」；tc 的 `TC_ACT_UNSPEC`（`include/uapi/linux/pkt_cls.h:63`，`cls_bpf` 直接动作模式遇到它就看下一个，`net/sched/cls_bpf.c:114-115`）没有声明处，放行写在调用方 `sch_handle_ingress` 的 `return skb` 里（`net/core/dev.c:4476-4514`）。分开写：本卡查过的内核实例里只有 nf_tables 近似做到，它的链上结论写在 `policy` 里；钩子上什么都没挂时另由 nf_hook 放行，局部变量 `ret` 初值 1（`include/linux/netfilter.h:233`）。前者管的只是这一个模块内部的规则链。LSM、tc 两种情况是同一个值（tc 没挂时 `!entry` 直接 `return skb`，`net/core/dev.c:4462-4463`）。两者都写拒绝：内核无对应物，tc 是放行，nf_tables 的 `policy` 缺省 `NF_ACCEPT`（`net/netfilter/nf_tables_api.c:3067`） | 运行期：nf_tables 设置 `policy` 时只收 `NF_DROP`、`NF_ACCEPT`，其余返回 `-EINVAL`（`net/netfilter/nf_tables_api.c:3118-3124`）；LSM、tc 仅约定。两条迁移新增内核里无人检查，业务里在 `build()` 时检查两个字段都已填 |

## 4. 内核实例
<!-- example:begin -->
源码走读（框架的固定流程、一个实现者写了什么、写错了谁来拦；代码逐字摘录并经脚本核对）：[examples/S22-hook-verdict-stack.md](https://github.com/amwtke/x-shape/blob/master/shapes/examples/S22-hook-verdict-stack.md)
<!-- example:end -->

| 子系统 | 引擎在哪 | 扩展点是什么 | 规模 | 证据 |
|---|---|---|---|---|
| LSM | `call_int_hook`（`security/security.c:463`，缺省值取自 `LSM_RET_DEFAULT`，`:422`）、`security_add_hooks`（`security/lsm_init.c:367`） | `LSM_HOOK_INIT(name, fn)` 数组（`include/linux/lsm_hooks.h:136`） | 273 个钩子（已复核）；`call_int_hook(`/`call_void_hook(` 267 次（已复核，`rg -c` 于 `security.c`） | 返回非缺省即停 |
| netfilter | `nf_hook_slow`（`net/netfilter/core.c:616-646`） | `struct nf_hook_ops`（`include/linux/netfilter.h:98-111`）：钩子函数、协议族、钩子点、优先级 | `nf_hook_ops ` 出现在 41 个 .c（已复核） | 5 个固定钩子点；`NF_DROP/ACCEPT/STOLEN/QUEUE` |
| tc | `tcf_action_exec`（`net/sched/act_api.c:1126-1190`）、`tcf_classify`（`net/sched/cls_api.c:1805`） | `struct tc_action_ops` 的 `act` 回调（`include/net/act_api.h:114`） | 笔记：19 个 action、9 个 cls（未复核） | 只有 `PIPE` 继续 |
| seccomp | `seccomp_run_filters`（`kernel/seccomp.c:404`） | 用户装入的过滤程序 | 8 个动作常量（`SECCOMP_RET_KILL_PROCESS` 到 `SECCOMP_RET_ALLOW`，另有别名 `SECCOMP_RET_KILL`，`include/uapi/linux/seccomp.h:38-46`；独立核对改为 8，原写 7） | 全部运行取最严 |
| PCI 错误恢复 | `merge_result`（`drivers/pci/pcie/err.c:24`） | `struct pci_error_handlers`（`include/linux/pci.h:939`） | `pci_error_handlers` 在 91 个驱动 .c（已复核） | 投票合并，顺序相关 |
| rq_qos（不计入） | `__rq_qos_throttle`（`block/blk-rq-qos.c:62-69`） | `struct rq_qos_ops`（`block/blk-rq-qos.h:37-49`），回调全部返回 void | 3 个 id：WBT、LATENCY、COST（`:16-20`） | 只是链式调用，限速靠阻塞，没有裁决 |

另有：把裁决委托给用户态的 `nf_queue`（`NF_QUEUE` 的下游，回来用 `nf_reinject` 续跑，`net/netfilter/nfnetlink_queue.c:341`，笔记引用）和 OVS 上抛，只有 2 个独立实现，是接管类裁决的实例，不计入复现。XDP 是「裁决码加每驱动自己写 `switch`」，引擎不持有遍历，不算本构形（z04 04.20）。

### 最小真实示例
```c
// security/security.c:454-471  整型钩子的调用宏：缺省值起步，非缺省即短路
#define __CALL_STATIC_INT(NUM, R, HOOK, LABEL, ...)
do {
	if (static_branch_unlikely(&SECURITY_HOOK_ACTIVE_KEY(HOOK, NUM))) {
		R = static_call(LSM_STATIC_CALL(HOOK, NUM))(__VA_ARGS__);
		if (R != LSM_RET_DEFAULT(HOOK))
			goto LABEL;
	}
} while (0);
#define call_int_hook(HOOK, ...) ({ __label__ OUT;
	int RC = LSM_RET_DEFAULT(HOOK);
	LSM_LOOP_UNROLL(__CALL_STATIC_INT, RC, HOOK, OUT, __VA_ARGS__);
OUT: RC; })
```
由构形决定的行：结果变量以缺省值起步（空栈即缺省）、逐模块调用、与缺省值比较决定停止。模块只写自己的实现函数。（摘录已删去续行反斜杠并压缩为 12 行，语义不变。）

## 5. 迁移到业务系统
### 业务元素到代码元素
| 业务文档里的元素 | 代码元素 |
|---|---|
| 「下单前、支付前、提现前要做检查」 | 一个钩子点定义，一个枚举常量作名字（`HookName.PAY_BEFORE_CHARGE`），主流程里一个调用点 |
| 「风控检查」「合规检查」「黑名单检查」 | 每个检查一个模块：一个类或一个 lambda，登记时带模块名和顺序号 |
| 「检查结果：通过、拒绝、转人工」 | 一个裁决枚举（`Verdict.PASS/REJECT/MANUAL_REVIEW`），每个钩子点声明自己允许哪几个值 |
| 「命中黑名单就不再往下查」 | 钩子点的合并规则：首个拒绝即止（`FIRST_VETO`，转人工同样即止） |
| 「一个检查都没有时默认放行」 | 钩子点定义里的空栈缺省值 |
| 「都没意见时算通过（或不算）」 | 裁决里单列一个「没意见」值，钩子点定义里另写全员没意见时的结论 |
| 「黑名单要先于风控」 | 模块的顺序号，写在登记处，不靠代码书写位置 |
| 「某检查只记录不拦截」 | 声明为仅观察的钩子点，返回值被引擎忽略 |

### 落地草图
以下为示意，不是定稿 API。
```java
enum Verdict { ABSTAIN, PASS, MANUAL_REVIEW, REJECT } // 封闭枚举，业务名落在这里；越靠后越严，ABSTAIN 是没意见

HookPoint<PayContext, Verdict> payBeforeCharge =
    HookPoint.<PayContext, Verdict>builder("pay.before-charge")
        .verdicts(Verdict.class)
        .onEmpty(Verdict.REJECT)                       // 空栈缺省，必填
        .onAllAbstain(Verdict.REJECT)                  // 全员没意见时的结论，必填，和上一行分开写
        .merge(Merge.FIRST_VETO)                       // 首个拒绝或转人工即止；也可选 STRICTEST（都问一遍，取声明最靠后的）
        .module("blacklist",  10, ctx -> ctx.blacklist().has(ctx.payer())
                                          ? Verdict.REJECT : Verdict.ABSTAIN)
        .module("compliance", 20, ctx -> ctx.compliance().check(ctx))
        .module("risk",       30, ctx -> ctx.risk().score(ctx) > 80
                                          ? Verdict.MANUAL_REVIEW : Verdict.PASS)
        .takeover(Verdict.MANUAL_REVIEW, ReviewQueue::enqueue)   // 接管类裁决必须配处置函数
        .build();                                      // 顺序号重复、枚举外裁决、缺缺省值在此抛出

// 主流程：只认钩子点和结果，不认识任何模块
Verdict v = payBeforeCharge.fire(ctx);                 // 引擎遍历、合并、记录是谁给的裁决
if (v == Verdict.REJECT) { return PayResult.refused(ctx.lastDecider()); }
charge(ctx);                                           // 不可逆动作在所有钩子之后
```

**拒绝时要说清「这一次为什么」**（超限多少、缺哪个货）：枚举带不了这些内容，把裁决写成封闭类型，种类仍然固定，只是每种可以带数据。

```java
enum ReasonCode { BLACKLISTED, OVER_LIMIT, HIGH_RISK }

sealed interface Decision {                                      // 只有这三种，编译器保证
    record Pass() implements Decision {}
    record Reject(ReasonCode code, String detail) implements Decision {}   // detail：「本日已提 48000，上限 50000」
    record ManualReview(ReasonCode code, String detail) implements Decision {}
}
```

原因码是枚举，给程序和报表用；`detail` 是给人看的一句话。合并规则选「取最严」时，要在钩子点上写明哪种更严，封闭类型没有枚举那样的声明顺序可用。

### 定义构建期应检查的规则
- 模块名在同一钩子点内唯一；顺序号在同一钩子点内唯一（R6）。
- 缺省值必须属于该钩子点声明的裁决类型，且必填（R4）。
- 裁决类型里有「没意见」时，全员没意见的结论必填，且不能填「没意见」本身（R11）。
- 合并规则必填，且在钩子点定义里只出现一次（R2）。
- 接管类裁决必须配处置函数；没有接管类裁决的钩子点不得登记处置函数（R8）。
- 钩子点是可否决型还是仅观察型必须声明，仅观察型不得有合并规则（R10）。
- 同一钩子点上不得有模块声明依赖另一个模块的结果（R9）。
- 运行期补充：模块返回 `null` 或没声明过的裁决，引擎抛异常并记录模块名，不当作通过（R1）；模块自己抛异常，按拒绝处理并记录模块名。

### 典型场景
- 提现：黑名单、合规（反洗钱额度）、风控评分三个模块挂在「提现前」钩子上；任一拒绝则拒绝，风控分高则转人工；新增「新设备检查」只加一个模块，不动提现主流程。
- 下单：库存之外，价格校验、营销资格校验作为独立模块；校验全部在扣库存之前，扣库存是不可逆动作。检查通过不等于占到：扣库存那一步仍要带「库存够才扣」的条件，扣不到按下单失败处理。
- 开户：KYC、制裁名单、地区限制各自独立上线；空栈缺省写「拒绝」，保证模块未加载时不会默认放行；全员没意见也写「拒绝」，几项检查都说不归自己管的客户不能开户。

## 6. 与其它构形的关系
- **与 S25 约束聚合（最易混淆）**：S22 对一次事件各模块各给一个裁决，合并成放行或拒绝，裁决随事件结束而作废；S25 对一个共享的量，各方长期挂着各自的约束，合并成一个生效值，约束撤掉后重新合并。区分办法：（1）有没有「这一次」的事件触发；（2）结果是一次性的放行或拒绝，还是一个持续有效的数值；（3）参与方是被调用一次，还是长期持有一个可修改的请求对象。内核里的对照：seccomp 的多个过滤器对「这一次系统调用」取最严是 S22；PM QoS 的多个延迟请求合成一个当前延迟上限是 S25。两者常一起出现：风控限额这个检查模块挂在 S22 的「提现前」钩子上，它读取的限额数值由 S25 聚合得出（客户自设、产品、风控三方取最严）。
- **与 S20 事件通知链**：S20 的事后事件是事实，订阅方不能改变结果，没有合并。分工：事前归 S22（需要裁决），事后归 S20（只通知）。唯一的例外是检查者本来就是事件的订阅方，当场做了准备、有人否决后要靠事件逐个通知撤回，那种用 S20 的事前事件加回滚事件。同一个业务动作常常是「前置钩子（S22）加后置通知（S20）」。
- **与 S23 规则表**：规则表是钩子后面某一个模块的一种实现方式。模块内部用「条件加动作加裁决」的表求值，返回一个裁决给钩子；钩子再把各模块的裁决合并。内核里 nf_tables 就是挂在 netfilter 钩子上的一个模块，`nft_do_chain` 返回 `NF_*` 码（z04 04.1）。
- **与 MyLuncher（责任链）**：责任链按代码顺序执行，节点自己决定是否继续；S22 的顺序是声明的，继续还是停止由引擎按合并规则决定，节点只返回裁决。

## 7. 给 coding agent 的约束
**选型判据**
- 业务文档里出现「某环节要做 X 检查、Y 检查，各检查独立」且需要合并成一个放行或拒绝时，选 S22。
- 如果是「多个限制共同决定一个数值」，改选 S25；如果检查只是事后通知，改选 S20；如果只有一个模块且是规则清单，改选 S23。

**硬规则（每条可写成检查）**
1. 每个钩子点必须声明裁决类型（枚举或封闭类型）、合并规则、空栈缺省三项，缺一项不得通过 `build()`。
2. 禁止在模块里返回裸整数、布尔值或字符串；只能返回该钩子点声明的封闭类型里的值：不用带原因时用枚举，要带「这一次为什么」时用封闭类型（见第 5 节的 `Decision`）。
3. 禁止在主流程里出现模块名或模块类名；主流程只引用钩子点。
4. 禁止在模块里调用另一个模块，或读取另一个模块的裁决。
5. 每个模块必须有名字和顺序号，同钩子点内两者都不得重复；顺序号写在登记处，不得靠 import 顺序或类路径扫描顺序。
6. 钩子点调用必须位于不可逆动作之前（扣款、扣库存、发货、写账）；检查：调用点之后才允许出现这些动作。这些动作自己仍要带条件（余额够才扣、库存够才减），不得因为「前面检查过了」就省掉。
7. 拒绝后的善后（写拒绝原因、释放预占）由引擎或主流程触发，只触发一次。模块自己占了东西的，把怎么归还写成收尾回调，由引擎倒序调用；模块不自己找时机归还。
8. 新增钩子点必须同时新增清单一行和一个调用点，二者数量在启动自检里相等。
9. 模块抛异常算拒绝，不算放行；引擎记下是哪个模块、什么异常。
10. 裁决类型里有「没意见」的钩子点，必须声明全员没意见时的结论，和空栈缺省分开写；决定放不放行的钩子点，两项都填拒绝，要放宽得在清单行里显式写（R11）。

**验收办法**
- 空栈测试：不登记任何模块，结果必须等于声明的缺省值。
- 合并测试：对每种合并规则，枚举「模块裁决组合」，断言结果；改变模块登记顺序（顺序号不变）结果必须不变。
- 短路测试：第一个模块返回拒绝时，后面的模块不得被调用（首个否决即止型）；或全部被调用（取最严型）。
- 非法裁决测试：模块返回 `null` 或没声明过的裁决，必须抛异常而不是通过。
- 异常测试：让一个模块抛异常，这一次必须被拒绝，记录里有它的名字，后面的不可逆动作没有发生。
- 收紧测试：新增一个模块后，原来被拒绝的事件仍然被拒绝。
- 没意见测试：每个可否决的钩子点各测两种情况，一个模块都没挂、挂着的全都答「没意见」，结果分别等于清单行里声明的两个值。

**通用规矩**：除了上面的硬规则，还要守每张卡都适用的两条，见 [通用规矩](common-rules.md)：G1 缺省从严，放宽要显式写；G2 撞名、缺项、写了不生效，都当场报错。本卡已有对应规则的以本卡为准。

## 8. 遗留问题
**与笔记/要点不符之处（以源码为准）**
- rq_qos 不是裁决栈：`struct rq_qos_ops` 的回调全部返回 `void`（`block/blk-rq-qos.h:37-49`），`__rq_qos_throttle` 只是依次调用（`block/blk-rq-qos.c:62-69`），限速靠回调内部阻塞；同一个 id 只能登记一个（`rq_qos_add` 重复返回 `-EBUSY`，判断在 `rq_qos_id` 与 `ebusy` 标号，`block/blk-rq-qos.c:343-344`），新登记的头插。所以只能作为「钩子栈骨架」的旁证，不计入复现。
- netfilter 同优先级的顺序：笔记写「数组顺序即执行顺序」，源码里同优先级时后登记的排在前面（`net/netfilter/core.c:149-152`），这是隐式顺序，不应照抄。`hooks_validate` 的升序检查只在 `CONFIG_DEBUG_MISC` 打开时有效（`net/netfilter/core.c:173-191`）。
- netfilter 的 `NF_QUEUE`：`nf_queue()` 返回 1（队列绕过）时遍历继续（`net/netfilter/core.c:634-638`），不是一律终止；`NF_STOLEN` 返回 `NF_DROP_GETERR(verdict)`，一般为 0。
- LSM 钩子数：笔记写 275，`^LSM_HOOK(` 实为 273 行；`security_bprm_check_security` 在 7.0 里实际名为 `security_bprm_check`（`security/security.c:793`）。
- landlock：笔记 09.14 引的 `security/landlock/task.c:44-55`（`domain_scope_le`）遍历 `hierarchy->parent` 判断限域范围；真正的「只收紧」靠每层都要授权才放行（`landlock_unmask_layers`，`security/landlock/ruleset.c:628` 起），层数上限 16（`LANDLOCK_MAX_NUM_LAYERS`，`security/landlock/limits.h:19`）。该规则本次只读到注释，未逐行核实。
- 四套裁决码里「0 的含义不同」（NF_DROP、TC_ACT_OK、XDP_ABORTED）取自笔记对照表，本次只复核了 netfilter、XDP 的值域来源，tc 的 `TC_ACT_OK = 0` 已核（`include/uapi/linux/pkt_cls.h:64`）；落地时业务枚举不得依赖数值。
- PCI 投票合并（`drivers/pci/pcie/err.c:24-46`）是反例：有吸收态（`PCI_ERS_RESULT_NO_AER_DRIVER`）、有中性值（`PCI_ERS_RESULT_NONE`）、且 `PCI_ERS_RESULT_DISCONNECT` 只被 `PCI_ERS_RESULT_NEED_RESET` 升级，结果依赖投票顺序；业务不要照抄。
- 弱证据：「钩子放在廉价检查之后」只有 LSM 的 `bprm_check_security` 与 `bprm_committing_creds` 前后关系一处旁证（R7），其余仅约定。

**独立核对（2026-12-14）**：引用共 82 条；改写为完整路径 12 条；行号修正 1 条（`security/security.c:121,146,426` 实为 `#define LSM_HOOK` 行，`#include` 在 `:123,150,429`，已两者并写）；说法按源码改写 2 条（seccomp 动作常量 7 改 8、LSM 清单展开站点数）；删除证据 0 条；补标识符约 15 条；计数抽查 6 个（`^LSM_HOOK(` 273、void 53、int 缺省非 0 17、`call_*_hook(` 267、`nf_hook_ops ` 41 个 .c、`pci_error_handlers` 91 个 drivers .c，其中 seccomp 常量 8 与卡里 7 不符已改）、修正 1 个。未能核实：tc 19 个 action/9 个 cls 的笔记计数、`nf_queue` 续跑细节、XDP 与 tc 的 0 值对照、landlock 只收紧规则（仍只读了注释）。

- **2026-12-27 补了「全都没意见时按什么算」**（R11，第 1、2、5、7 节）：起因是对照 Spring Security 时反复遇到挨个问一圈没人认、没有规则匹配、清单是空的，那边大多按拒绝处理，卡上只写了没人挂的情况。内核证据：nf_tables 的 `NFT_CONTINUE` 与链的 `policy`、tc 的 `TC_ACT_UNSPEC`、LSM 返回缺省值（`security_task_prctl`），行号见 R11。R11 分三层：结论事先定好有内核证据；和空栈缺省分开写是迁移新增（本卡查过的内核实例里只有 nf_tables 的链 `policy` 一处近似）；放不放行的钩子两者都写拒绝也是迁移新增，内核里 tc 放行、nf_tables 的链缺省也是放行。
- **核对情况（2026-12-27）**：今天改动的部分由另一位逐条回源核对，包括不带行号的句子：查出 9 处，其中 4 处是错（例如 landlock 引的是单个节点没有规则时返回 false，不是最后的拒绝；示意里枚举的声明顺序会让「取最严」时转人工盖过拒绝），其余 5 处是说得比源码强或前后说法不一致，已全部改正。
- **对照 Spring 四个项目归到本卡的 52 条怎么做的（2026-12-27，只做统计，不因此改判）**：口径放宽，返回缺省值、不处理就返回都算「没意见」；有专门取值表示没意见的只有少数几条。52 条里钩子决定放不放行的 44 条，检查者能表示没意见的 41 条，两样都占的 35 条。这 35 条里全都没意见时放行的 28 条、拒绝的 6 条、看不出的 1 条；结论单独写明的 4 条，落在循环后面的返回值上、没有单独声明的 30 条，看不出的 1 条。和空栈缺省写在同一处的 19 条，分开的 13 条，其余看不出。也就是说 R11 后两层（分开写、放不放行的缺省拒绝）比这四个项目里的常见做法严，是本卡有意加的。各条的归类没有因为 R11 重判。
