# S23 规则表（Rule Table）

> **一句话**：规则是数据行（匹配条件、动作、裁决或跳转），引擎持有求值顺序、遍历、跳转栈、计数器和整表的原子替换；扩展者只新增匹配或动作的「种类」，规则集在装载时整体校验，通过后才生效。
> **属于**：[X03 表驱动](X03-table-driven.md)｜**填补的空白**：规则表｜**证据**：6 个独立子系统（nf_tables、tc、seccomp、IMA、DAMON/DAMOS、BPF 验证后挂载），另有 3 个表驱动状态机和 1 个 lint 规则表作旁证，置信度 高
> **来源笔记**：z04 04.2；z04 04.6；z04 04.7；z04 04.8；z04 04.15；z09 09.5；z09 09.13；z05 05.15；z21 21.10；z21 21.14；z14 14.15

<!-- figure:begin -->
<img src="figures/S23-rule-table.svg" alt="S23 规则表" width="440">

**读图**：每一行是一条规则：空心环是条件，实心点是动作。输入从左上进来，引擎顺着左边的脊线从上往下一行行比；橙色那行第一个对上，执行它的动作并得出结论，下面的行不再看（虚线）。改规则就是改表，引擎不动。
<!-- figure:end -->

## 1. 什么时候用
- BA 交来的是一张**决策表、定价表、路由表或规则清单**：每行是「满足这些条件，就做这件事或给出这个结论」。
- 规则会被业务人员频繁增删改，改动不应走一次代码发布；或者规则条数多到写成 if 链无法评审。
- 需要回答「这笔交易当时命中的是哪一条规则」，也就是命中可追溯、可统计。
- 规则之间有顺序、优先级或「转到另一组规则」的关系（风控的分级复核、资格判定的子条件组）。
- 业务要求整批规则「要么全部生效、要么全不生效」，且发布前要能校验出循环引用、缺省结论缺失。
- 规则能导出成文本给业务核对，再原样导入。

**不适用 / 容易混淆**
- 条件只含对象的出厂标识（客户编号、渠道编码、版本区间），结果是写进对象的静态开关，绑定时查一次：这是 **S05 例外表**。区别一句话：S23 的表描述「**遇到什么情况做什么**」，每个事件到来都求值，结果是动作和裁决；S05 的表描述「**某个具体对象有什么特殊之处**」，绑定时查一次，结果是静态的标志位。判别法：条件里有金额、次数、时间、状态等**随事件变化的量**，用 S23。
- 主流程在固定位置开口子，由多个独立模块各自返回「通过 / 拒绝」，引擎合并：这是 **S22 钩子点与裁决栈**。S22 的裁决者是代码模块，S23 的裁决者是数据行。
- 多方各提一个约束，按固定函数（取最严、取交集）算出一个值：用 **S25 约束聚合**，不需要逐行遍历。
- 规则只有三五条且几年不变：直接写代码，不要上规则表。
- 表里每行都需要写一段独特的过程逻辑：说明行不是数据，应当拆成 S02 的不同实现。

## 2. 构形
### 框架这边：固定的流程（业务代码不能改）
1. **装载**：规则以数据形式（文本、netlink 报文、BPF 字节码、sysfs 写入）进入；引擎按「种类名」查到对应的匹配或动作种类，调用它的 `init` 把参数解析成规则行。查不到种类一律拒绝（nf_tables：`nft_expr_type_get` 返回 `-ENOENT`，`net/netfilter/nf_tables_api.c:3361-3390`）。
2. **整表校验**：在任何规则生效之前，引擎对整个规则集做一次图校验：跳转深度上界、不得跳向入口链、每个种类的 `validate` 声明自己对所在位置的要求（`nft_chain_validate`，`net/netfilter/nf_tables_api.c:4091`；失败则 `nf_tables_commit` 里的 `nf_tables_validate` 返回 `-EAGAIN`、在切换前退出，`:10827-10829`）。
3. **原子切换**：校验通过后一次性切换到新规则集（nf_tables 有两份规则 blob（`blob_gen_0`、`blob_gen_1`），按代际位 `genbit` 选用，`net/netfilter/nf_tables_core.c:259,267-270`；提交时翻转 `net->nft.gencursor`，`net/netfilter/nf_tables_api.c:10880`）。求值者读到的永远是完整的旧集或完整的新集。
4. **求值**：事件到来，引擎从入口链首条规则开始遍历（`nft_do_chain`，`net/netfilter/nf_tables_core.c:250`）。进入链时（以及从子链返回、回到 `next_rule` 标号时）把裁决寄存器置为 `NFT_CONTINUE`（`:274`），然后按序遍历规则、调用各表达式的 `eval`；任何一个表达式把裁决改成非「继续」，本条规则的表达式循环即停（`:287-288`）。
5. **裁决分发**：引擎根据裁决码决定下一步：继续下一条规则、放弃本条（BREAK，重置为继续，`net/netfilter/nf_tables_core.c:291-294`）、压栈跳转（JUMP）、不压栈跳转（GOTO）、返回上层（RETURN）、或终局裁决直接返回（`:306-327`）。跳转栈深有上界（`NFT_JUMP_STACK_SIZE 16`，`include/net/netfilter/nf_tables.h:21`）。
6. **缺省裁决**：规则走完仍无终局裁决，用基链的 `policy` 收尾（`net/netfilter/nf_tables_core.c:343-346`）；policy 默认值是 `NF_ACCEPT`（`net/netfilter/nf_tables_api.c:3067`）。
7. **计数与追踪**：引擎在链级别记账（`nft_update_chain_stats`，`net/netfilter/nf_tables_core.c:178,341`）并输出 trace。
8. **导出**：每个种类的 `dump` 把规则行还原成装载时的同一种表示。

### 业务这边：要填的扩展点
种类的扩展点即 `struct nft_expr_ops`（`include/net/netfilter/nf_tables.h:953-990`）。

| 扩展点 | 含义 | 必填 | 缺省时引擎怎么做 | 调用时机与上下文 |
|---|---|---|---|---|
| `eval` | 对一个事件求值；只经由裁决寄存器表达控制流，无返回值 | 是 | 无缺省 | 每个事件、每条规则；热路径，不得睡眠 |
| `init` | 把装载参数解析成规则行的内部形式 | 是 | 无缺省 | 装载期，持提交锁 |
| `validate` | 声明本种类对所在链、所在钩子点的要求，可递归 | 引用其它链或有位置限制的种类必填；其余可空 | 为空则跳过（`net/netfilter/nf_tables_api.c:4118`） | 整表校验期 |
| `dump` | 把规则行导出为装载时的同一种表示 | 是 | 无缺省 | 导出时 |
| `activate`/`deactivate`/`destroy` | 随装载事务的提交或回滚登记、撤销副作用 | 有副作用的种类必填 | 空则不处理 | 事务各阶段 |
| 种类名与参数策略 | 按名字注册，声明参数的合法形状 | 是 | `nft_register_expr` 只检查参数个数上界（`net/netfilter/nf_tables_api.c:3304-3307`） | 注册期 |
| 规则行（数据） | 条件序列加动作加裁决 | 业务填 | — | 装载期 |
| 入口链的缺省裁决 | 无规则命中时的结论 | 入口链必填 | 内核缺省 ACCEPT | 求值收尾 |

### 设计旋钮
- **首条命中、全部求值，还是分类别首条**：nf_tables 在一条链内顺序求值，遇终局裁决即停；IMA 对每个动作类别（度量、鉴定、审计）分别取首条命中，同一次查询可以由多条规则拼出结果（`security/integrity/ima/ima_policy.c:767-790`，用 `actmask` 屏蔽已命中的类别）；seccomp 对所有已装载的过滤器全部求值，取优先级最高的裁决（`kernel/seccomp.c:420-429`）；tc 的动作是管道，只有返回 `TC_ACT_PIPE` 才继续下一个（`net/sched/act_api.c:1181`）。
- **有没有跳转和子链**：nf_tables 有 JUMP、GOTO、RETURN；tc 有 `TC_ACT_JUMP`、`TC_ACT_GOTO_CHAIN`；IMA、seccomp 没有。有跳转就必须有深度上界和装载期校验。
- **裁决集合**：必须是闭集，并写成枚举。nf_tables 用负数的 `NFT_CONTINUE..NFT_RETURN`（`include/uapi/linux/netfilter/nf_tables.h:65-69`）与 `NF_*` 共存；seccomp 有 8 个互不相同的裁决值（9 条 `SECCOMP_RET_*` 定义，其中 `SECCOMP_RET_KILL` 是别名），数值大小编码优先级（`include/uapi/linux/seccomp.h:38-46`）。
- **规则替换的粒度**：nf_tables 是整个规则集的事务加双代；seccomp 新过滤器插在链表头（`filter->prev = current->seccomp.filter`，`kernel/seccomp.c:961`，已核对），「只增不减」来自笔记 z09 09.13，未回源；DAMOS 的 scheme 随监控上下文装载。
- **表达式能否有状态**：nf_tables 的 limit、counter 种类有状态；DAMOS 的配额 `struct damos_quota`（`include/linux/damon.h:258`）和水位 `struct damos_watermarks`（`:317`）是引擎持有的状态，规则行只声明数值。
- **规则来源**：运行时装载（nf_tables、tc、IMA 策略文件）；启动期内置的 const 数组（IMA 的 `dont_measure_rules[]`，`security/integrity/ima/ima_policy.c:150`，`__ro_after_init`）；脚本里的哈希表（checkpatch 的 `%deprecated_apis`，`scripts/checkpatch.pl:858-867`，9 行，源码与笔记一致）。
- **变体：决策表即状态转移表**：键是（事件，当前状态），值是下一状态或「非法/忽略」。conntrack 的 `tcp_conntracks[2][6][TCP_CONNTRACK_MAX]`（`net/netfilter/nf_conntrack_proto_tcp.c:134`）、VFIO 的 `vfio_from_fsm_table[8][8]`（`drivers/vfio/vfio_main.c:737`）、btrfs 的 `btrfs_blocked_trans_types[TRANS_STATE_MAX]`（`fs/btrfs/transaction.c:116`，加入时查表 `:290,530`）。这种形态里没有遍历，只有按下标取格子，维度由枚举固定。

## 3. 唯一写法规则
| 编号 | 规则 | 内核证据 | 内核里谁来检查 |
|---|---|---|---|
| R1 | 规则是数据，不写成代码分支 | IMA 内置规则是 const 结构体数组（`security/integrity/ima/ima_policy.c:150-157`）；nf_tables 规则是表达式数组 | 类型化结构体；IMA 数组 `__ro_after_init` |
| R2 | 每行的列相同；「某条件是否设置」用显式标志，不用零值表示未设置 | `struct ima_rule_entry` 固定字段，`flags` 位标出哪些条件生效（`security/integrity/ima/ima_policy.c:100-112`，`IMA_FSMAGIC` 等，见 `:151`） | 类型；其余为约定 |
| R3 | 求值语义由引擎规定一次，规则行不得改变遍历顺序 | `nft_do_chain`（`net/netfilter/nf_tables_core.c:250-346`）、`ima_match_policy`（`security/integrity/ima/ima_policy.c:752`）、`seccomp_run_filters`（`kernel/seccomp.c:404`） | 种类只拿到 `eval` 扩展点，拿不到遍历控制权 |
| R4 | 种类只经裁决码表达控制流，`eval` 不返回值 | `eval` 扩展点返回 `void`（`include/net/netfilter/nf_tables.h:954`），引擎在每个表达式后检查 `regs.verdict.code`（`net/netfilter/nf_tables_core.c:287`） | 函数签名 |
| R5 | 裁决码是闭集枚举，引擎对未知码报错 | `default: WARN_ON_ONCE(1)`（`net/netfilter/nf_tables_core.c:329`）；tc 对用户给的控制动作码做合法性检查，非法则报 `invalid control action`（`tcf_action_check_ctrlact`，`net/sched/act_api.c:74-87`，已核对） | 运行期告警；装载期检查仅 tc |
| R6 | 链或规则集必须有缺省裁决 | `nft_do_chain` 末尾返回基链的 `policy`（`net/netfilter/nf_tables_core.c:343-346`）；seccomp 的 `ret` 初值是 `SECCOMP_RET_ALLOW`（`kernel/seccomp.c:407`），过滤器链为空（不应发生，有 `WARN_ON`）时返回 `SECCOMP_RET_KILL_PROCESS`（`:413-414`） | 引擎代码；注意内核缺省是 ACCEPT，业务应选更安全的缺省（见 R13） |
| R7 | 装载期校验深度上界与入口约束，通过后才生效 | `nft_chain_validate`：深度达上界返回 `-EMLINK`（`net/netfilter/nf_tables_api.c:4098-4099`），非顶层遇到基链返回 `-ELOOP`（`:4104`）；`nf_tables_commit` 先 `nf_tables_validate` 失败即返回 `-EAGAIN`（`:10827-10829`），再翻转 `gencursor` 切代（`:10880`） | 提交路径内强制，失败整批回滚 |
| R8 | 未知的匹配或动作种类一律拒绝 | `nft_expr_type_get` 找不到返回 `-ENOENT`（`net/netfilter/nf_tables_api.c:3390`）；`tcf_register_action` 缺 `act/dump/init` 返回 `-EINVAL`（`net/sched/act_api.c:1023`） | 注册和装载路径 |
| R9 | 种类自己声明位置要求，且递归进入它引用的子链 | `expr->ops->validate` 在校验时被调用（`net/netfilter/nf_tables_api.c:4124`）；`nft_masq` 用两行声明依赖（`nft_chain_validate_dependency`，`:11435`；`nft_chain_validate_hooks`，`:11449`） | **`validate` 是可选扩展点**（`:4118` 为空则跳过），所以「引用子链者必须实现」仅靠约定与评审 |
| R10 | 一切循环有上界 | 跳转栈 `NFT_JUMP_STACK_SIZE` 为 16（`include/net/netfilter/nf_tables.h:21`）；tc 的 REPEAT 受 `repeat_ttl` 限制、初值 32（`net/sched/act_api.c:1150,1153-1158`），JUMP 受 `jmp_ttl` 限制（`net/sched/act_api.c:1130,1166-1171`）；reclassify 循环上限 `max_reclassify_loop` 为 16（`net/sched/cls_api.c:1722,1790`） | 运行期计数；nf_tables 另在装载期拒绝 |
| R11 | 规则集整体替换，求值者看不到半个规则集 | 双代 `blob_gen_0`/`blob_gen_1`（`net/netfilter/nf_tables_core.c:267-270`）与 `gencursor` 翻转（`net/netfilter/nf_tables_api.c:10880`） | 引擎结构 |
| R12 | 规则可导出，导出的表示可原样装回 | 每个种类实现 `dump` | 仅约定。未找到往返一致性的自动检查 |
| R13 | **迁移新增**：缺省裁决在 `build()` 时必须显式给出，不允许继承隐含缺省 | 内核缺省 `NF_ACCEPT`（`net/netfilter/nf_tables_api.c:3067`），是反例 | 业务里 builder 校验 |
| R14 | **迁移新增**：决策表在 `build()` 时做完备性与重叠检查 | conntrack 表无「每格都已填写」的静态检查（z04 04.15） | 业务里 builder 校验 |
| R15 | **迁移新增**：命中计数归引擎，规则行内不得自带计数 | nf_tables 引擎记链级计数（`net/netfilter/nf_tables_core.c:178`），但规则级计数是一个表达式种类（`net/netfilter/nft_counter.c`），部分归引擎 | 业务里引擎统一记账 |

## 4. 内核实例
<!-- example:begin -->
源码走读（框架的固定流程、一个实现者写了什么、写错了谁来拦；代码逐字摘录并经脚本核对）：[examples/S23-rule-table.md](examples/S23-rule-table.md)
<!-- example:end -->

| 子系统 | 引擎在哪 | 扩展点是什么 | 规模 | 证据 |
|---|---|---|---|---|
| nf_tables | `nft_do_chain`（`net/netfilter/nf_tables_core.c:250-346`）；校验 `nft_chain_validate`（`net/netfilter/nf_tables_api.c:4091`）、`nf_tables_validate`（`:10003`） | `struct nft_expr_ops`（`include/net/netfilter/nf_tables.h:953-990`），含 `eval/init/validate/dump` | 带 `nft_expr_ops` 的 .c 共 49 个（已复核，源码根下 `rg -l nft_expr_ops --glob '*.c'`，笔记原写 48）；`nft_*.c` 51 个；调用 `nft_chain_validate_hooks/dependency` 的 .c 共 22 个（已复核） | 求值、校验、原子切换三者齐全 |
| tc | `tcf_action_exec`（`net/sched/act_api.c:1126-1190`）；分类 `tcf_classify`（`net/sched/cls_api.c:1805`） | `tc_action_ops`（注册时检查 `act/dump/init`，`net/sched/act_api.c:1017-1023`）；`tcf_proto_ops`（注册函数 `register_tcf_proto_ops`，`net/sched/cls_api.c:280`） | 笔记计数：`tc_action_ops` 19 个 .c、`tcf_proto_ops` 9 个（未复核） | 裁决码 `TC_ACT_UNSPEC` 到 `TC_ACT_PIPE`（`include/uapi/linux/pkt_cls.h:63-67` 等） |
| seccomp | `seccomp_run_filters`（`kernel/seccomp.c:404-430`） | 每个过滤器是一段 BPF 程序，返回 `SECCOMP_RET_*` | 8 个互不相同的裁决值、9 条定义，从 `SECCOMP_RET_KILL_PROCESS` 到 `SECCOMP_RET_ALLOW`（`include/uapi/linux/seccomp.h:38-46`，已复核，笔记原写 7） | 全部求值，最小值胜出 |
| IMA | `ima_match_policy`（`security/integrity/ima/ima_policy.c:752`） | `struct ima_rule_entry`（`:100`）；内置 `dont_measure_rules[]`（`:150`） | 内置数组 7 行以上 | 按动作类别取首条命中 |
| DAMOS | `kdamond_apply_schemes`（`mm/damon/core.c:2355`） | `struct damos`（`include/linux/damon.h:545`）：模式 `struct damos_access_pattern`（`:468`）、动作 `enum damos_action`（`:135`）、配额 `struct damos_quota`（`:258`）、水位 `struct damos_watermarks`（`:317`） | 构造者 reclaim、lru_sort、sysfs 三处（笔记，未复核）；只在 mm 一个子系统内 | 规则行含配额与水位，引擎限流；`DAMOS_STAT` 只统计不动作，可作干跑 |
| BPF 验证 | `bpf_check`（`kernel/bpf/verifier.c:25954`），按序 `check_cfg`（`:26072`）、`do_check_main`（`:26100`）、`check_max_stack_depth`（`:26116`） | 程序类型的 `bpf_verifier_ops` | 约 20 个子过程（笔记计数） | 「验证通过才挂载」的范本，是 R7 的另一例 |
| 转移表（旁证） | conntrack、VFIO、btrfs | 二维或三维 const 数组 | 3 处独立实现 | 见第 2 节旁钮 |
| lint 规则表（旁证） | `scripts/checkpatch.pl:858-867` | `%deprecated_apis` 一行「旧写法到新写法」 | 9 行（已复核） | 规则用于强制本身 |

独立子系统数 6（网络过滤、网络流控、安全、完整性、内存管理、BPF），复现门槛满足。DAMOS 与 BPF 只有单点，权重较低。audit 规则表只读过笔记（`z09 09.13`），本次未回源，卡里不作为证据。

### 最小真实示例
```c
// net/netfilter/nf_tables_core.c:316-327  裁决分发：跳转栈由引擎持有
case NFT_JUMP:
	if (WARN_ON_ONCE(stackptr >= NFT_JUMP_STACK_SIZE))
		return NF_DROP;
	jumpstack[stackptr].rule = nft_rule_next(rule);
	stackptr++;
	fallthrough;
case NFT_GOTO:
	chain = regs.verdict.chain;
	goto do_chain;
case NFT_CONTINUE:
case NFT_RETURN:
	break;
```
这 12 行全部由构形决定：裁决码的含义、压栈与否、栈深上界都在引擎里写一次。扩展者（表达式种类）看不到这段代码，只能往 `regs.verdict` 里写裁决。

## 5. 迁移到业务系统
### 业务元素到代码元素
| 业务文档里的元素 | 代码元素 |
|---|---|
| 决策表的一行 | 一条不可变的规则对象：编号、条件序列、动作、裁决 |
| 列（条件字段，如客户等级、数量、渠道） | 枚举 `Field`；每个字段一个常量，规则里只引用常量 |
| 单元格里的比较（等于、区间、属于） | 一种「条件种类」（实现 `init/validate/eval/dump`），按名字注册 |
| 结果列（折扣、费率、通过/拒绝） | 一种「动作种类」加一个枚举裁决 |
| 「转到某某子表」「同上」 | 跳转裁决加子表名；构建期校验深度与引用存在 |
| 「以上都不满足时」 | 规则表的缺省裁决，必填 |
| 命中策略（取第一条 / 取最高 / 全部汇总） | 规则表的 `Evaluation` 枚举，引擎实现，业务只选择 |
| 规则发布 | 整表构建成新的不可变定义，原子替换旧定义 |

### 落地草图
以下为示意，不是定稿 API。
```java
RuleTable<OrderCtx, Decision> table = RuleTable.<OrderCtx, Decision>builder("member-pricing")
    .evaluation(Evaluation.FIRST_MATCH)          // 命中策略：引擎规定
    .defaultVerdict(Decision.LIST_PRICE)         // 缺省裁决必填
    .maxDepth(4)
    .chain("main")
        .rule("R01").when(Cond.EQ, Field.TIER, "GOLD")
                    .and(Cond.GTE, Field.QTY, 100)
                    .then(Act.DISCOUNT_PCT, 15).verdict(Verdict.STOP)
        .rule("R02").when(Cond.IN, Field.CHANNEL, "APP", "MINI")
                    .then(Act.JUMP, "campaign")
    .chain("campaign")
        .rule("C01").when(Cond.BETWEEN, Field.ORDER_TIME, t1, t2)
                    .then(Act.DISCOUNT_PCT, 5).verdict(Verdict.RETURN)
    .build();   // 此处整体校验；失败抛 RuleTableException，列出全部问题

RuleResult r = engine.evaluate(table, ctx);      // 引擎遍历，业务不写 for 循环
// r.verdict()、r.hitRuleId() 由引擎记录；table.dump() 可导出给 BA 核对
```
种类的扩展点：

```java
interface ConditionKind<C> { void init(Params p); void validate(ValidateCtx v); boolean eval(C ctx); Params dump(); }
```

### 定义构建期应检查的规则
- 规则编号唯一；所有列引用在 `Field` 枚举里（R2）。
- 条件种类与动作种类已注册，未知名称拒绝（R8）。
- 缺省裁决已给出（R6、R13）。
- 跳转目标存在；沿跳转的深度不超过 `maxDepth`；不得出现环（R7、R10）。
- 每个种类的 `validate` 都被调用；引用子表的种类必须实现它（R9，内核里是可选，业务里改为强制）。
- 值的类型与字段类型相容（例如区间比较只能用于数值或时间字段）。
- 决策表模式下检查完备性与重叠（R14）。
- `dump` 后重新 `build` 得到相等的定义（R12，内核没有此检查，迁移新增）。

### 典型场景
- **会员定价表**：BA 给出等级、数量、渠道到折扣的表，按 `FIRST_MATCH` 求值，缺省为标价；活动期叠加走子表。
- **风控规则**：每行是条件加「放行 / 人工复核 / 拒绝」，全部规则求值取最严（对应 seccomp 的取最严），缺省为人工复核而非放行。
- **资格判定**：贷款或权益的资格表，决策表模式，装载期检查所有输入组合都有结论。

## 6. 与其它构形的关系
- **与 S05 例外表（最易混淆）**：S23 的表描述「遇到什么情况做什么」，每个事件到来都对规则求值，结果是动作和裁决，整表由引擎持有求值顺序并可原子替换；S05 的表描述「某个具体对象有什么特殊之处」，对象绑定时查一次，结果是静态的标志位，之后主流程只读标志。区分办法：（1）条件里有没有随事件变化的量；（2）结果是「这一次事件的裁决」还是「对象的属性」；（3）求值次数是每事件一次还是每对象一次。边界例子：nf_tables 的 `nft_do_chain` 是 S23；USB 的 `usb_detect_quirks` 是 S05。两者可以串联：S05 在建档时给对象打上标志，S23 的规则条件里把标志当作一个字段读。
- **与 S22 钩子点与裁决栈**：S22 里提供裁决的是代码模块，引擎合并它们的返回；S23 里提供裁决的是数据行，引擎遍历。nf_tables 的整张规则表本身就挂在一个 S22 式的钩子上（z04 04.2 提到运行在 04.1 钩子上）。
- **与 S11 校验后原子提交**：S23 的「整表校验后原子切换」就是 S11 在规则集上的应用；业务里可直接复用 S11 的提交机制。
- **与 S28 声明式字段表**：规则里的列（字段）由 S28 的字段表定义，保证条件里引用的字段存在、类型相容。
- **与 S25 约束聚合**：全部求值取最严的模式与 S25 相邻；区别是 S25 的输入是数值约束，S23 的输入是带条件的规则。
- **与三个仓库**：statemachine 的转移表本质上是 S23 的转移表变体（conntrack、VFIO 同型），Guard 可以由 S23 的规则表提供；MyLuncher 的责任链节点里若出现长 if 链，应拆成规则表；pipeliner 的 Gate 条件可以引用规则表的裁决。
- **常一起用**：S11、S28、S05、S02（条件种类和动作种类的注册可用 S02 的注册与匹配表）。

## 7. 给 coding agent 的约束
**选型判据**
- BA 给的是决策表、定价表、路由表、风控规则清单，条件含随事件变化的量：选 S23。
- 业务文档要求「规则由运营在线修改并即时生效」：选 S23，并连同 S11。
- 条件只有对象身份：改选 S05。
- 只有 3 到 5 条且稳定：不上规则表。

**硬规则（每条可检查）**
1. 业务代码中不得出现与规则表内容重复的 if/switch 判断；检查：对规则表里出现的字段值字面量，在表定义之外搜索，命中即违例。
2. 规则只能通过 `RuleTable.builder()` 定义；表对象不可变；检查：无公开可变方法。
3. 缺省裁决必填；`build()` 校验。
4. 跳转必须有 `maxDepth`；`build()` 校验无环、目标存在。
5. 新增条件或动作只能新增一个种类类，实现 `init/validate/eval/dump` 全部四个；缺一个，编译不过或注册时抛出。
6. `eval` 不得有副作用（动作种类除外），不得抛出业务异常来表达「不命中」；用返回值表达。
7. 计数与命中记录由引擎写，种类里不得自建计数器。
8. 未知种类名一律拒绝，不得静默忽略。
9. 规则表整体替换，不得就地修改单行。

**验收办法**
- 对每条规则写一个命中用例和一个刚好不命中的用例（边界值）。
- 缺省用例：构造一个所有规则都不命中的输入，断言返回缺省裁决。
- 坏表用例：环、深度超限、未知种类、缺缺省裁决、引用不存在的字段，各一个，断言 `build()` 抛出且信息列出全部问题。
- 往返用例：`dump` 后重新装载，求值结果对全部测试输入不变。
- 并发替换用例：求值线程与发布线程并行，断言每次求值只看到完整的旧表或新表。

**通用规矩**：除了上面的硬规则，还要守每张卡都适用的两条，见 [通用规矩](common-rules.md)：G1 缺省从严，放宽要显式写；G2 撞名、缺项、写了不生效，都当场报错。本卡已有对应规则的以本卡为准。

## 8. 遗留问题
- **以源码为准纠正的点**：（1）`validate` 在 nf_tables 里是**可选**扩展点（`net/netfilter/nf_tables_api.c:4118` 为空则跳过），「必须实现」只是约定；（2）装载期并非通用的环检测，而是深度上界加「非顶层不得跳向基链」（`nft_chain_validate` 里的 `-EMLINK` 与 `-ELOOP`，`:4098-4104`），环通过这两条间接被挡住；（3）链的缺省裁决只有基链才有（`policy`，默认 ACCEPT），普通链走完是返回上层，笔记写成「链必须有缺省裁决」不精确；（4）「计数器归引擎」只部分成立：链级计数归引擎，规则级计数是一个表达式种类（`nft_counter.c`）；（5）笔记里 `nft_chain_validate` 的行号（4082-4135、4096-4097）偏移，本卡用复核后的 4091、4098-4104。
- seccomp 的「只增不减」（链表头插入在 `kernel/seccomp.c:961` 已确认）未回源；tc 的控制动作码校验已核对，函数是 `tcf_action_check_ctrlact`（`net/sched/act_api.c:70-87`）。
- audit 规则表只来自笔记，本次未读源码；DAMOS 与 BPF 都只在单子系统内出现。
- 规则往返一致性（R12）、规则集完备性检查（R14）在内核里没有找到机器强制，是迁移新增或仅约定。
- 「VFIO 二维表」「btrfs 准入矩阵」「conntrack 三维表」只核对了表的位置和维度，没有逐格核对。
- **独立核对改写记录**：（1）固定流程第 4 步原写「每条规则先把裁决寄存器置为继续（`net/netfilter/nf_tables_core.c:274`）」，源码里该赋值在 `next_rule` 标号处，只在进入链或从子链返回时执行一次；`NFT_BREAK` 分支（`:292-293`）才重置；已改写，并补记该处理位置。（2）seccomp 裁决常量原写 7 个，实为 8 个互不相同的值（9 条定义，`SECCOMP_RET_KILL` 是别名）。（3）R6 原写 seccomp「无过滤器时返回 KILL_PROCESS」，源码是链表头为空（不应发生）时 `WARN_ON` 加返回，而 `ret` 初值 `SECCOMP_RET_ALLOW` 才是缺省；已改。（4）R10 原把 REPEAT 的 32 次上限记在 `jmp_ttl` 名下，实为 `repeat_ttl`；已拆开。（5）带 `nft_expr_ops` 的 .c 文件数笔记写 48，实测 49。（6）两处 `nf_tables.h` 简写会落到 uapi 同名头文件，已改成 `include/net/netfilter/nf_tables.h`。
**独立核对（2026-12-14）**：引用共 99 条；改写为完整路径 2 条；行号修正 2 条；说法按源码改写 5 条；删除证据 0 条；补标识符 14 条；计数抽查 4 个、修正 2 个（`nft_expr_ops` 48 改 49、seccomp 裁决数 7 改 8）。未能核实：tc_action_ops 19 个、tcf_proto_ops 9 个、DAMOS 构造者三处、BPF 约 20 个子过程仍为笔记计数；seccomp「只增不减」；audit 规则表。
