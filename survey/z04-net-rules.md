# Zone 04：网络里的规则、裁决、配置接口与规格生成

> 范围：`net/netfilter/`（含 `ipvs/`）、`net/sched/`、`net/netlink/`、`lib/nlattr.c`、`net/core/rtnetlink.c`、`net/devlink/`、`net/switchdev/`、`net/dsa/`、`net/openvswitch/`、`net/core/flow_offload.c`、`Documentation/netlink/`、`tools/net/ynl/`，以及对应的 `include/` 头文件与 `Documentation/`。
> 实际读过的核心文件（均在 `../linux-7.0` 下，路径相对源码树根）：
> `include/uapi/linux/netfilter.h`、`include/linux/netfilter.h`、`net/netfilter/core.c`、`include/net/netfilter/nf_tables.h`、`include/uapi/linux/netfilter/nf_tables.h`、`net/netfilter/nf_tables_core.c`、`net/netfilter/nf_tables_api.c`（commit/abort/validate/set 选择/NEWRULE）、`net/netfilter/nfnetlink.c`、`include/linux/netfilter/nfnetlink.h`、`net/netfilter/nft_immediate.c`、`nft_masq.c`、`nft_limit.c`、`nft_set_hash.c`、`nfnetlink_queue.c`、`nf_queue.c`、`nf_conntrack_proto_tcp.c`、`nf_conntrack_l4proto.h`、`nf_conntrack_helper.h`、`ip_vs.h`/`ip_vs_sched.c`、`include/net/sch_generic.h`、`act_api.h`、`net/sched/sch_api.c`、`cls_api.c`、`act_api.c`、`act_gact.c`、`cls_flower.c`、`sch_tbf.c`、`sch_htb.c`、`include/net/netlink.h`、`include/linux/netlink.h`、`lib/nlattr.c`、`include/net/genetlink.h`、`net/netlink/genetlink.c`、`include/net/rtnetlink.h`、`net/core/rtnetlink.c`、`include/net/flow_offload.h`、`include/net/pkt_cls.h`、`include/net/devlink.h`、`net/devlink/{health,param,trap,dev}.c`、`net/switchdev/switchdev.c`、`include/net/switchdev.h`、`net/dsa/tag.h`、`net/openvswitch/datapath.c`、`net/core/dev.c`（tc/XDP 裁决处理）、`net/core/filter.c`、`Documentation/netlink/genetlink.yaml`、`specs/{netdev,fou}.yaml`、`net/core/netdev-genl-gen.c`、`net/devlink/netlink_gen.c`、`tools/net/ynl/{ynl-regen.sh,Makefile,generated/Makefile,pyynl/ynl_gen_c.py}`、`Documentation/userspace-api/netlink/{specs,intro-specs}.rst`、`Documentation/core-api/netlink.rst`、`Documentation/networking/{switchdev,nf_flowtable}.rst`。
> 说明：本机文件系统大小写不敏感，`net/netfilter/` 下 `xt_*`/`ipt_*` 大小写成对文件缺失，本笔记不对这些文件下任何结论；所有计数都限定在 `*.c` 或具体目录内，不依赖它们。

## 概览表

| # | 形状实例 | 一句话本质 | 最强证据 | 复现计数 | 置信度 |
|---|---|---|---|---|---|
| 04.1 | 钩子链加裁决码（Hook chain + verdict） | core 持有按 priority 排序的回调数组，遍历时按裁决码决定继续还是终止 | `net/netfilter/core.c:616-646` `nf_hook_slow` | `nf_hook_ops` 41 个 .c；`NF_HOOK(` 23 个 .c；`nf_register_net_hook` 20 个 .c | 高 |
| 04.2 | 规则表：表/链/规则/表达式 + 寄存器 + 裁决 | 规则是表达式数组，引擎逐条求值，表达式往寄存器写裁决 | `net/netfilter/nf_tables_core.c:250-346` `nft_do_chain` | `nft_expr_ops` 48 个 .c；`MODULE_ALIAS_NFT_EXPR` 19 个 .c | 高 |
| 04.3 | 两阶段事务：trans 列表 + commit/abort | 请求阶段只记账，commit 才生效并通知，abort 逆序撤销 | `nf_tables_api.c:10779`(commit) `:11161`(abort) | 仅 nf_tables 一处完整实现（类似的 prepare/commit 在 nftables 的 set/obj 子对象里重复出现） | 高（形状）/中（跨子系统复现） |
| 04.4 | 双代快照：genmask + gencursor + 双 blob | 对象带 2 位代际掩码，数据面读 `gencursor` 选 blob，commit 翻转一位即原子切换 | `nf_tables.h:1564-1600`、`nf_tables_api.c:10880`、`nf_tables_core.c:258-267` | 仅 nf_tables | 高 |
| 04.5 | 批处理与整批重放（nfnetlink batch） | 一批消息夹在 BEGIN/END 之间，成功才 commit，`-EAGAIN` 则整批 abort 后重放 | `nfnetlink.c:371-610` | `nfnetlink_subsys_register` 12 个 .c；真正实现 commit/abort/valid_genid 三件套的只有 nf_tables | 高 |
| 04.6 | 加载期规则图校验 | 提交前沿跳转递归遍历，查环、查深度、查钩子合法性，失败整批回滚 | `nf_tables_api.c:4082-4135` `nft_chain_validate` | `expr->ops->validate` 的实现者出现在 22 个 .c（`nft_chain_validate_hooks/dependency` 调用） | 高 |
| 04.7 | 后端自报代价、core 选优 | 每个实现提供 `estimate()`，core 按策略（性能/内存）选最优 | `nf_tables_api.c:4589-4640`、`nf_tables.h:504` | 7 个 `.estimate` 实现，分布在 4 个 .c；后端表是 core 里的静态数组 | 中（只在 nf_tables set 一处） |
| 04.8 | tc 三层插件 + `TC_ACT_*` 裁决 | qdisc/分类器/动作各一张 ops 表，按字符串 kind 注册，动作返回裁决码驱动管道 | `sch_generic.h:304,354`、`act_api.h:114`、`act_api.c:1126` | `Qdisc_ops` 37 个 .c、`tc_action_ops` 19 个 .c、`tcf_proto_ops` 9 个 .c | 高 |
| 04.9 | netlink 属性声明式校验 + extack | 属性类型/范围/嵌套写成 `nla_policy[]` 表，解析等级可分级，错误结构化回传 | `include/net/netlink.h:342-372,389-483,519-533` | `const struct nla_policy` 291 个 .c；`NL_SET_ERR_MSG*(` 415 个 .c；`NLA_POLICY_` 123 个 .c | 高 |
| 04.10 | genetlink family 注册与新旧校验分界 | family 是 ops 表 + policy；`resv_start_op` 之后的命令自动用严格校验 | `include/net/genetlink.h:78-116`、`genetlink.c:111,585,931-933,1132` | `genl_family` 定义 58 个 .c；`.resv_start_op` 43 个 .c | 高 |
| 04.11 | rtnetlink：虚拟设备 kind 注册 + 消息类型分发表 | 设备种类按 `kind` 填 `rtnl_link_ops`，消息类型按 (协议, 类型) 填 handler 表 | `rtnetlink.h:140`、`rtnetlink.c:597-637`、`:7096` | 52 个 .c 定义 `rtnl_link_ops` 对象；`rtnl_register*` 26 个 .c | 高 |
| 04.12 | YNL：规格即源码，生成 policy/ops/uAPI/用户态库 | YAML 规格是唯一真源，生成物带 `Do not edit directly` 标记 | `Documentation/netlink/genetlink.yaml`、`tools/net/ynl/ynl-regen.sh:20-35` | 30 个 spec；46 个生成文件 | 高 |
| 04.13 | 中立中间表示 + 硬件卸载以软件为准 | 多个前端（tc/nft/flowtable/ethtool）翻译成同一个 `flow_rule`，驱动只翻译这一种 | `flow_offload.h:441-444`、`cls_flower.c:463-519` | 40 个 driver .c 用 `flow_rule_match_*`；51 个 driver 实现 `.ndo_setup_tc` | 高 |
| 04.14 | devlink：标准化的参数/健康/trap/reload | 参数按生效时机（cmode）分类，健康按 dump/diagnose/recover 三件套，trap 用声明式表 | `devlink.h:810-824`、`param.c:122-145,699-720`、`dev.c:442-475` | health 创建 6 个 .c、params 注册 15 个 .c、traps 注册 4 个 .c、`.reload_down` 11 个 .c | 高 |
| 04.15 | 每协议 tracker + 表驱动状态机（conntrack） | 每个 L4 协议填一个 `nf_conntrack_l4proto`，TCP 用三维表做状态转移 | `nf_conntrack_l4proto.h:20-62`、`nf_conntrack_proto_tcp.c:134` | 8 个 `nf_conntrack_l4proto_*` 对象 | 高 |
| 04.16 | 把裁决委托给用户态（nf_queue / OVS upcall） | 热路径遇到未决情形就上抛给用户态，等用户态回写裁决或装入缓存 | `nf_queue.h:33-36`、`nfnetlink_queue.c:341`、`openvswitch/datapath.c:262-279` | 两个独立实现 | 中 |
| 04.17 | 按字符串 kind 注册 + 模块懒加载（种子之外） | 实现以字符串 kind 登记，重名拒绝，别名前缀让请求时按名自动加载模块 | `sch_api.c:133-165`、`cls_api.c:280-292`、`rtnetlink.c:597-637`、`pkt_sched.h:98` | qdisc/cls/act/rtnl_link/nft_expr/ipvs 六套 | 高 |
| 04.18 | 标准项加私有项两级注册（种子之外） | core 持有一张标准项表，驱动只能引用或另加不重名的私有项，核对失败即拒绝 | `devlink/param.c:122-145`、`trap.c:1084-1110` | devlink param、trap、trap group 三处；DSA tag 为类似 | 中 |
| 04.19 | 令牌桶限速作为可插槽（种子之外） | 各处独立实现同一算法：`tokens += now-last; clamp(burst); 够就扣` | `sch_tbf.c:276-318`、`nft_limit.c:32-50`、`sch_htb.c:71-73` | tbf、htb、nft_limit 三处独立实现（驱动里另有硬件策略器） | 低 |

## 形状实例

### 04.1 钩子链加裁决码（Hook chain + verdict）

- **本质**：core 持有一个按 priority 升序排列的回调数组；每个回调返回一个裁决码，core 按裁决码决定继续、终止或移交。
- **内核里解决的问题**：IPv4/IPv6/ARP/bridge 协议栈里 5 个固定位置需要让多个互不认识的模块（防火墙、NAT、conntrack、nft）有序介入，且不增加无人使用时的开销。
- **骨架**：
  - 钩子位置：`include/uapi/linux/netfilter.h:42-50` `enum nf_inet_hooks`（PRE_ROUTING/LOCAL_IN/FORWARD/LOCAL_OUT/POST_ROUTING，加 INGRESS）。
  - 入口：`include/linux/netfilter.h:227` `nf_hook()`，先查 `nf_hooks_needed` 静态键（`:235-240`）无人注册就零开销返回 1；`:312` `NF_HOOK()`。
  - 遍历：`net/netfilter/core.c:616-646` `nf_hook_slow()`，`for (; s < e->num_hook_entries; s++)` 按 `verdict & NF_VERDICT_MASK` 分发。
  - 注册：`core.c:554` `nf_register_net_hook`，内部按 `(pf, hooknum, dev)` 找到链头（`:276` `nf_hook_entry_head`），数组按 priority 插入，`:186` `WARN_ON(orig_ops[i]->priority < prio)` 守顺序。
- **槽位**：`include/linux/netfilter.h:98-111` `struct nf_hook_ops`，贡献者填 `hook`、`pf`、`hooknum`、`priority`、`priv`。
  ```c
  struct nf_hook_ops {
  	/* User fills in from here down. */
  	nf_hookfn		*hook;
  	struct net_device	*dev;
  	void			*priv;
  	u8			pf;
  	enum nf_hook_ops_type	hook_ops_type:8;
  	unsigned int		hooknum;
  	/* Hooks are ordered in ascending priority. */
  	int			priority;
  };
  ```
- **裁决码**（`include/uapi/linux/netfilter.h:11-17`）：`NF_DROP 0`、`NF_ACCEPT 1`、`NF_STOLEN 2`、`NF_QUEUE 3`、`NF_REPEAT 4`、`NF_STOP 5`（注释为 Deprecated）。高位复用：`NF_VERDICT_MASK 0xff`（`:22`），`NF_QUEUE_NR(x)`（`:31`）把队列号放高 16 位，`NF_DROP_ERR(x)`（`:33`）把 errno 放高 16 位。完整对照见本文末尾「裁决码对照表」。
- **不变式 / 唯一写法规则**：
  1. 返回值只能是上述码；`nf_hook_slow` 的 `default` 分支是 `WARN_ON_ONCE(1)`（`core.c:641-643`）。
  2. `NF_DROP` 时 core 自己 `kfree_skb_reason`（`core.c:627-629`），钩子不得自己释放后再返回 DROP；返回 `NF_STOLEN` 表示钩子已接管 skb（`core.c:639-640`，`netfilter.h:281` 注释）。
  3. 高优先级（数值小）先执行，数组顺序即执行顺序。
  4. 种子假设里的 `NF_REPEAT` 在普通路径不被接受：`nf_hook_slow` 没有该 case，只有 nf_queue 重入遍历（`nfnetlink_queue.c:259-273` `nf_iterate`）里会重试，所以它是「队列重放」专用。
- **强制手段**：`WARN_ON` 守顺序和非法裁决；`NF_DROP_REASON`（`netfilter.h:26-32`）要求 DROP 带 `skb_drop_reason`；静态键让无钩子时零成本；无静态检查器。
- **典型实现者**：`net/netfilter/nf_tables_core.c:250` `nft_do_chain`（作为一个钩子挂入）；`net/netfilter/nf_conntrack_core.c`（conntrack 作为钩子）；`net/netfilter/nfnetlink_queue.c`。
- **复现计数**：`rg -l "nf_hook_ops " --glob '*.c' .` → 41；`rg -l "NF_HOOK\(|NF_HOOK_LIST\(" --glob '*.c' .` → 23；`rg -l "nf_register_net_hook" --glob '*.c' .` → 20。抽查：`nf_tables_core.c`、`nfnetlink_queue.c`、`core.c` 命中为真实使用。
- **7.0 现状**：新增 `NF_DROP_REASON` 把丢包原因结构化；egress 钩子（`dev.c:4786` `nf_hook_egress`）；`NF_STOP` 被标为 Deprecated，仅为用户态 nf_queue 兼容。
- **业务类比**（猜想）：责任链（MyLuncher）的「按优先级排序加四种裁决」增强版：链上节点返回 PASS/REJECT/DEFER/HANDLED，用优先级数值而不是代码顺序定序。
- **与其它形状的关系**：04.2 的整张规则表只是 04.1 上的一个钩子；04.16 是 `NF_QUEUE` 裁决的下游。
- **置信度**：高。

### 04.2 规则表：表/链/规则/表达式（nf_tables）

- **本质**：一条规则是一个小解释器程序（表达式数组），表达式读写寄存器，最后一个寄存器可以是裁决；引擎持有遍历与跳转栈，表达式作者只写 `eval`。
- **内核里解决的问题**：用户态用同一套 netlink 对象（table→chain→rule→expr、set、obj）描述过滤逻辑，内核不需要为每种新匹配写新钩子。
- **骨架**：
  - `nf_tables_core.c:250-346` `nft_do_chain`：`:258` 读代际位选 blob，`:274` 每条规则重置 `verdict.code = NFT_CONTINUE`，`:285` `expr_call_ops_eval`，`:287` 非 CONTINUE 就跳出表达式循环，`:292` BREAK 转下一条规则；`:309-330` 先处理 `NF_*` 码（ACCEPT/QUEUE/STOLEN 直接返回，`NF_DROP` 转 `NF_DROP_REASON`），再处理 `NFT_JUMP`（`:316` 压栈，栈深 `NFT_JUMP_STACK_SIZE 16`，`nf_tables.h:21`）、`NFT_GOTO`（`:322` 不压栈）、`NFT_RETURN`（`:326` 出栈）；链走完用基链 policy 收尾。
  - 数据结构：`nf_tables.h:96-99` `nft_verdict{code, chain}`；`:101-106` `nft_data`；`:108` `NFT_REG32_NUM 20`；`:118-123` `nft_regs`（前 4 个数据寄存器与裁决寄存器重叠，见 `:116` 注释）；`:1073-1079` `nft_rule_dp`（数据面紧凑规则：`is_last:1, dlen:12, handle:42`）。
  - 表达式类型注册：`nf_tables_api.c:3304` `nft_register_expr`（`WARN_ON_ONCE(type->maxattr > NFT_EXPR_MAXATTR)`）。
- **槽位**：`nf_tables.h:953-996` `struct nft_expr_ops`（`eval/init/activate/deactivate/destroy/dump/validate/reduce/gc/offload...`）加 `:902-914` `struct nft_expr_type`（`name/ops/policy/maxattr/owner/family`）。实例 `net/netfilter/nft_immediate.c:334-356`：
  ```c
  static const struct nft_expr_ops nft_imm_ops = {
  	.type		= &nft_imm_type,
  	.size		= NFT_EXPR_SIZE(sizeof(struct nft_immediate_expr)),
  	.eval		= nft_immediate_eval,
  	.init		= nft_immediate_init,
  	.activate	= nft_immediate_activate,
  	.deactivate	= nft_immediate_deactivate,
  	.destroy	= nft_immediate_destroy,
  	.dump		= nft_immediate_dump,
  	.validate	= nft_immediate_validate,
  	.reduce		= nft_immediate_reduce,
  	.offload	= nft_immediate_offload,
  };
  struct nft_expr_type nft_imm_type __read_mostly = {
  	.name		= "immediate",
  	.ops		= &nft_imm_ops,
  	.policy		= nft_immediate_policy,
  	.maxattr	= NFTA_IMMEDIATE_MAX,
  	.owner		= THIS_MODULE,
  };
  ```
- **裁决码**（`include/uapi/linux/netfilter/nf_tables.h:56-69`）：`NFT_CONTINUE -1`、`NFT_BREAK -2`、`NFT_JUMP -3`、`NFT_GOTO -4`、`NFT_RETURN -5`；用负数避开 `NF_*` 的 0..5，使两者能共存于同一个 `verdict.code`。
- **不变式 / 唯一写法规则**：
  1. 表达式 `eval` 不返回值，只通过 `regs->verdict.code` 表达控制流（`nft_do_chain` 在每个表达式后检查）。
  2. 有跳转语义的表达式必须实现 `validate` 并递归调用 `nft_chain_validate`（见 04.6），否则环检测被绕过。
  3. 有「会被事务撤销的副作用」的表达式必须实现 `activate/deactivate`（`deactivate` 带 `enum nft_trans_phase`：PREPARE/PREPARE_ERROR/ABORT/COMMIT/RELEASE，`nf_tables.h:920-926`）。`nft_immediate_deactivate`（`nft_immediate.c:142-172`）按阶段分别处理绑定链的解绑与回收。
  4. 数据面只读 `rule_dp` blob，不读控制面的 `nft_rule` 链表（见 04.4）。
  5. 热点表达式在 `nft_do_chain` 里被特判（`nf_tables_core.c:279-284` 对 `nft_cmp_fast_ops/nft_bitwise_fast_ops/nft_payload_fast_ops` 的指针比较），属于性能旁路，不是形状要求。
- **强制手段**：`WARN_ON_ONCE` 检查 `maxattr`；每个表达式声明自己的 `nla_policy`（`policy` 字段）；`MODULE_ALIAS_NFT_EXPR` 让按名加载生效（`nf_tables.h:1544`）；跳转栈溢出在加载期由 `nft_chain_validate` 拒绝，运行期保留 `WARN_ON_ONCE`（`nf_tables_core.c:317`）。
- **典型实现者**：`nft_immediate.c`（写寄存器/裁决）、`nft_cmp.c`（比较）、`nft_limit.c`（限速，见 04.19）、`nft_masq.c`（带 `validate` 限制只能在 nat 链 POSTROUTING，`nft_masq.c:29-40`）。
- **复现计数**：`rg -l "struct nft_expr_ops [a-z_0-9]+ ?(__read_mostly )?= \{|static const struct nft_expr_ops" --glob '*.c' .` → 48；`ls net/netfilter/nft_*.c | wc -l` → 51；`rg -c "MODULE_ALIAS_NFT_EXPR" net/netfilter/*.c | wc -l` → 19。抽查：`nft_immediate.c:334`、`nft_masq.c`、`nft_limit.c` 均为真实表达式。
- **7.0 现状**：数据面规则已是紧凑 blob（`nft_rule_dp`，`dlen:12` 位上限 4095 字节，`nf_tables_api.c` 里有 `size >= 1 << 12` 的 `-EFBIG` 检查）；`reduce` 回调（寄存器追踪去冗余）是较新的优化槽。
- **业务类比**（猜想）：风控/定价/营销的规则引擎。一个「规则」是条件表达式加动作的数组，寄存器就是 Context 对象的临时槽，裁决码就是「继续/跳过本规则/跳到子规则集/返回」。填补 README 里的「规则表」空白。
- **与其它形状的关系**：运行在 04.1 钩子上；变更走 04.3 事务；规则图合法性靠 04.6；set 的实现选择靠 04.7；可卸载到硬件走 04.13。
- **置信度**：高。遗留疑问：表达式数量上本分区只量化了 `nft_expr_ops`，没统计 `nft_object_ops`（`nf_tables.h:1448`）。

### 04.3 两阶段事务：trans 列表 + commit/abort（nf_tables）

- **本质**：一批请求只在内存里「预备」并往 `commit_list` 记一条 trans；批尾要么 `commit`（让新代际生效并通知用户态）要么 `abort`（按记账逆序撤销）；任何失败都不会让数据面看到半成品。
- **内核里解决的问题**：用户用一条 `nft -f ruleset` 修改上千个对象，要求原子切换，出错可回滚到变更前，且同时看着流量的数据面不能被锁住。
- **骨架（完整阶段）**：
  1. **解析与校验**：`nf_tables_cb[]`（`nf_tables_api.c:9810`）每个 `NFT_MSG_*` 带 `.call/.type/.attr_count/.policy`，`nfnetlink_rcv_batch` 用 policy 解析（`nfnetlink.c:520-523`）再调 `.call`；`.call`（如 `nf_tables_newrule`，`:4226`）里做全部语义校验，失败就在自己函数里清理自己已分配的对象并返回错误。
  2. **记入 trans 列表**：成功分配对象后调 `nft_trans_alloc`（`:178`）及 `nft_trans_{table,chain,rule,set,obj,flowtable,elem}_add`（如 `nft_trans_rule_add` 在 `:4408,4415`），最终 `nft_trans_commit_list_add_tail`（`:529`）把 trans `list_add_tail` 进 `nft_net->commit_list`；`nft_trans_try_collapse`（`:505`）把相邻的 `NEWSETELEM/DELSETELEM` 合并成一条以减少记账量。基类 `struct nft_trans` 在 `nf_tables.h:1668-1677`，派生类型把它放在第一个成员。
  3. **commit 前验证**（`nf_tables_commit`，`:10779`）：先查「未绑定的匿名 set/链」（`:10801-10820` 起的 `binding_list` 循环），再 `nf_tables_validate`（`:10003`）；失败设 `validate_state = NFT_VALIDATE_DO` 并返回 `-EAGAIN`（让上层整批重放，见 04.5）。接着 `nft_flow_rule_offload_commit`（`:10832`）、分配每链的 `blob_next`（`nf_tables_commit_chain_prepare`，`:10185`），这些失败可取消。
  4. **commit 生效（不可失败区）**：`nf_tables_commit_chain`（`:10297-10330`）把 `blob_next` 发布到未来代际槽；`smp_store_release(&net->nft.base_seq, ...)`（`:10875`，源码注释写明配对 `nft_lookup_eval` 的 `smp_load_acquire`）；`net->nft.gencursor = nft_gencursor_next(net)`（`:10880`）翻转代际；然后逐条处理 trans（`:10884` 起的 `switch`）：NEWRULE `nft_clear` 加 `nf_tables_rule_notify`（`:10943-10950`），DELRULE `list_del_rcu` 加通知加 `nft_rule_expr_deactivate(..., NFT_TRANS_COMMIT)`（`:10952-10962`），其余同理；之后 `nft_set_commit_update`、`nft_commit_notify`、`nf_tables_gen_notify`、`nf_tables_commit_audit_log`（`:11080-11084`，即 `nft_commit_notify` 起至 `nf_tables_commit_audit_log` 一段）。
  5. **异步回收**：`nf_tables_commit_release`（`:10603`）把 commit_list 并入 `destroy_list` 并 `schedule_work`，注释写明避免 commit 路径做昂贵的 `synchronize_rcu()`（`:10608-10611`）。
  6. **abort 路径**：`nf_tables_abort`（`:11375`）调 `__nf_tables_abort`（`:11161`），`list_for_each_entry_safe_reverse` 逆序遍历（`:11177-11178`），之后 `nft_set_abort_update`（`:11362`）、`synchronize_rcu()`、再逆序 `nf_tables_abort_release`（`:11366-11369`）。
- **每种 `NFT_MSG_NEW*` 在 abort 时的撤销代码**（均在 `__nf_tables_abort` 里的 `switch`，行号为 `case` 所在行）：

  | 消息 | abort 行 | 撤销动作 |
  |---|---|---|
  | NEWTABLE | `nf_tables_api.c:11183` | 更新类（`nft_trans_table_update`）恢复 dormant/orphan 标志位；新建类的分支在 `:11200` 之后（未逐行读） |
  | NEWCHAIN | `:11210` | 注销 netdev 钩子或 `nft_use_dec_restore` + `nft_chain_del` + `nf_tables_unregister_hook`（`:11225-11228`） |
  | NEWRULE | `:11242` | `nft_use_dec_restore(chain->use)`、`list_del_rcu(rule)`、`nft_rule_expr_deactivate(..., NFT_TRANS_ABORT)`、必要时销毁 flow rule（`:11247-11253`） |
  | NEWSET | `:11265` | `nft_use_dec_restore(table->use)`；绑定的 set 仅销毁 trans，其余 `dead = 1` + `list_del_rcu`（`:11271-11277`） |
  | NEWSETELEM | `:11288` | `nft_trans_elems_new_abort`；若后端有 `ops->abort` 则把 set 挂入 `set_update_list` 稍后统一 `nft_set_abort_update`（`:11290-11303`） |
  | NEWOBJ | `:11318` | 更新类销毁 newobj；新建类 `nft_use_dec_restore` + `nft_obj_del`（`:11320-11324`） |
  | NEWFLOWTABLE | `:11333` | `nft_unregister_flowtable_net_hooks`，新建类 `nft_use_dec_restore`（`:11335-11342`） |
  | DEL* 对称 | `:11205,11231,11255,11279,11305,11327,11346` | `nft_use_inc_restore` + `nft_clear`（重新激活）+ `nft_rule_expr_activate`/`nft_map_activate` |

  注意：abort 的撤销只靠「代际位」+「链表摘除」+「use 计数回退」，不复制旧状态。
- **槽位**：对贡献者而言，槽位在表达式/对象的 `activate/deactivate(phase)`、`destroy`，以及 `nft_set_ops` 的 `commit/abort`（`nf_tables.h` 里 `nft_set_ops` 的 `commit`、`abort`，见 04.7）。
- **不变式 / 唯一写法规则**：
  1. 请求阶段对象即建即挂入链表，但其 `genmask` 标记为「当前代不可见」（`nf_tables.h:1595-1600` `nft_activate_next` / `nft_deactivate_next`），因此 commit 不需要再做重分配。
  2. commit 里「不可失败」：`nf_tables_api.c:10868` 注释写 `Cannot fail after this point`；所有可能失败的工作（validate、blob 分配、offload）都在之前。
  3. 全局串行：整个 commit/abort 持 `nft_net->commit_mutex`；`nf_tables_valid_genid`（`:11408-11421`）加锁，commit/abort 解锁。
  4. `use` 计数用 `nft_use_inc/dec(_restore)` 成对维护，abort 必须恢复。
  5. 释放分两阶段：先从数据面摘除（commit/abort 内），再 RCU 之后销毁（`nf_tables_commit_release`/`nf_tables_abort_release`）。
- **强制手段**：`WARN_ON_ONCE(!list_empty(&nft_net->commit_list))`（`:11393`，另见 `:10595`）、`lockdep_assert_held`、`nf_tables_commit_audit_*`（审计日志）、`nft_trans_phase` 枚举强迫表达式分别处理五种阶段；无静态检查器。
- **典型实现者**：`nf_tables_newrule`（`:4226`）、`nf_tables_newset`（`nft_trans_set_add` 在 `:5621`）、`nft_immediate_deactivate`（`nft_immediate.c:142`）。
- **复现计数**：完整的 trans+commit+abort 仅 nf_tables 一处。同类「请求阶段记账、批尾提交/放弃」的变体在 `net/netfilter/nft_set_*.c` 的 `commit/abort` 回调里再现（`nf_tables_api.c` 的 `set_update_list`），属于同一体系内的子层。**因此跨子系统复现度不足，更接近「大形状 + 标杆实现」。**
- **7.0 现状**：事务对象已重构为 `nft_trans` 基类加 `nft_trans_binding`、`nft_trans_rule`、`nft_trans_set` 等派生类型（`nf_tables.h:1668` 起）；`nft_trans_try_collapse` 合并相邻元素事务；`NFT_MSG_DESTROY*`（幂等删除）新增；abort 区分 `NFNL_ABORT_NONE/AUTOLOAD/VALIDATE`（`nfnetlink.h:33-37`）。
- **业务类比**（猜想）：对「多对象配置变更」「批量调价」「一次改一整套权限」这类需要原子生效、整批回滚的业务；映射到 README 空白里的「跨步骤的补偿回滚」。关键点是：不做「逐步补偿」，而是「请求阶段只写影子版本，提交时翻一位」，abort 时只需丢弃影子版本。
- **与其它形状的关系**：04.4（双代快照）是其数据面半边；04.5（批处理重放）是其传输半边；04.6（加载期校验）是其 commit 前的闸门。
- **置信度**：高（形状本身）/中（作为「3 个独立子系统复现」的形状：证据不足）。遗留疑问：NEWTABLE 新建分支的 abort 细节行号（`:11183` 之后）没逐行读。

### 04.4 双代快照：genmask + gencursor + 双 blob（种子之外）

- **本质**：控制面对象各带 2 位 `genmask`，全局一个 `gencursor` 位；每条链保留两份数据面 blob；commit 只改一个位，数据面一个 `READ_ONCE` 就看到整批变更。
- **内核里解决的问题**：改一整个规则集不能让数据包看到半新半旧的规则，也不能让数据面加锁。
- **骨架**：
  - `nf_tables.h:1564-1576` `nft_gencursor_next` / `nft_genmask_next` / `nft_genmask_cur`；`:1587-1600` `nft_is_active` / `nft_is_active_next` / `nft_activate_next` / `nft_deactivate_next`；`:1143-1144` `blob_gen_0 / blob_gen_1`；`:1159` `blob_next`。
  - 数据面：`nf_tables_core.c:258` `bool genbit = READ_ONCE(net->nft.gencursor)`，`:265-269` 按位选 blob。
  - 提交：`nf_tables_api.c:10297-10330` `nf_tables_commit_chain` 把 `blob_next` 写进「下一代」槽；`:10880` 翻转 `gencursor`；旧 blob 用 `call_rcu` 释放（`nf_tables_commit_chain_free_rules_old`，`:10284`）。
  - 另有 `base_seq`（`:10873` 前后）每次 commit 自增，供 dump 检测并发修改，且让 `valid_genid`（`:11408`）成为用户态的乐观并发令牌。
- **槽位**：贡献者几乎不碰；每个新对象类型只需带一个 `u8 genmask` 字段并用 `nft_is_active*` 宏判可见。
- **不变式**：新建对象 `genmask` 设为「下一代才有效」；删除对象设为「下一代失效」；commit 翻转后旧对象才真正移除；删除对象在 commit 前仍留在链表里，commit/abort 阶段才摘除（见 04.3 abort 表）。
- **强制手段**：宏封装（`nft_is_active*`）避免位运算分散；`lockdep_commit_lock_is_held`（`nf_tables_commit_chain` 内，`:10300` 之后几行）；无静态检查。
- **典型实现者**：链 blob（`nf_tables.h:1142` `struct nft_chain`）、规则、set、obj 均带 `genmask`；`nft_set_*.c` 后端查找时用 `nft_set_elem_active`（未读，仅推断）。
- **复现计数**：`genmask` 在 `nf_tables.h` 中大量出现（本次未做精确计数）；仅 nf_tables 一处。
- **7.0 现状**：双 blob 加 `rule_dp` 压缩布局是近年重构的成果（`nf_tables.h:1073-1090`）。
- **业务类比**（猜想）：定价表/配置中心的「待生效版本」：写入时生成 N+1 版本，提交时原子切换指针；读路径永远读一个完整版本。
- **与其它形状的关系**：是 04.3 的数据面支撑；同一思想的另一种形态是 RCU + `rcu_assign_pointer`（非本分区）。
- **置信度**：中高（只在 nf_tables 一处，但与 04.3 绑成一体）。

### 04.5 批处理与整批重放（nfnetlink batch）

- **本质**：BATCH_BEGIN 与 BATCH_END 之间的消息被当作一个事务；每条消息出错只记录错误不中断；最后一次性 commit 或 abort；回调返回 `-EAGAIN` 时整批 abort 后从头重放。
- **内核里解决的问题**：模块按需加载（需要先释放锁，再 `request_module`）打断了事务，需要「放弃已做的一切，重来一遍」的通用机制。
- **骨架**：`net/netfilter/nfnetlink.c:371` `nfnetlink_rcv_batch`。
  - `:386` `replay:` 标签，`:388` `replay_abort:` 标签。
  - `:411` 子系统必须同时提供 `valid_genid`、`commit`、`abort`，否则 `-EOPNOTSUPP`。
  - `:423` `valid_genid` 不通过（用户给的 genid 与当前不符）返回 `-ERESTART`。
  - `:466-471` 重复 BEGIN 视为畸形，`NFNL_MSG_BATCH_END` 置 `NFNL_BATCH_DONE`。
  - `:493` 批内消息必须是 `NFNL_CB_BATCH` 类型回调。
  - `:532` 回调返回 `-EAGAIN` 置 `NFNL_BATCH_REPLAY`；`:570-574` 此时 `ss->abort(..., NFNL_ABORT_AUTOLOAD)` 然后 `goto replay`。
  - `:576-581` commit 返回 `-EAGAIN`（例如校验失败后需要重放）同样转成 REPLAY，先 `abort(NFNL_ABORT_NONE)`。
  - `:591-601` 其余失败：有 FAILURE 则 `NFNL_ABORT_NONE`，否则 `NFNL_ABORT_VALIDATE`；abort 自己返回 `-EAGAIN` 则 `goto replay_abort`。
  - 错误延迟投递：`nfnl_err_add` 先攒着，批结束统一 `nfnl_err_deliver`，注释写明避免重放时重复报同一个错（`:533-535`）。
- **槽位**：`include/linux/netfilter/nfnetlink.h:39-49` `struct nfnetlink_subsystem`（`name/subsys_id/cb_count/cb/commit/abort/valid_genid`）；`:25-31` `struct nfnl_callback`（`call/policy/type/attr_count`）；`:33-37` `enum nfnl_abort_action`。nf_tables 的实例在 `nf_tables_api.c:11429` 附近（`.commit/.abort/.valid_genid`）。
- **不变式**：
  1. 批内所有消息属同一子系统（`nfnetlink.c` 中「We only accept a batch with messages for the same subsystem」注释，`:466-493` 之间）。
  2. 子系统必须能无副作用地 abort；`NFNL_ABORT_AUTOLOAD` 的 abort 之后才允许 `request_module`（`nf_tables_abort` 的注释 `:11396-11397`）。
  3. 回调只在 `-EAGAIN` 时表示「请重放」，其它负数是真错误。
- **强制手段**：`:411` 的三件套检查；`WARN_ON_ONCE(!list_empty(&commit_list))`（`nf_tables_api.c:11393`）；类型枚举 `NFNL_CB_RCU/MUTEX/BATCH` 决定调用约束。
- **典型实现者**：`nf_tables_api.c:11425` `nf_tables_subsys`；其余 11 个 `nfnetlink_subsys_register` 调用者（`rg -l nfnetlink_subsys_register` → 12 个 .c）大多不需要批处理。
- **复现计数**：`nfnetlink_subsys_register` 12 个 .c；`NFNL_CB_BATCH` 在 `net/` 下仅 2 个 .c。**批事务只有 nf_tables 在用。**
- **业务类比**（猜想）：批量导入/批量审批接口：BEGIN/END 包住一批命令，中途遇到「需要先加载依赖」就整批放弃并重放；错误统一在批尾投递。
- **置信度**：高（机制），低（复现性）。

### 04.6 加载期规则图校验（`nft_chain_validate`）

- **本质**：任何「可能引入环或越权」的改动，在 commit 前由 core 沿所有跳转重新遍历一遍；每个表达式自己声明「我对所在链有什么要求」。
- **内核里解决的问题**：用户可以 `jump` 到任意链，运行期不能容忍环、无限深度、在错误的钩子点用错误的动作（比如在 INPUT 里 masquerade）。
- **骨架**：`nf_tables_api.c:4082-4135` `nft_chain_validate`：
  1. `:4096-4097` `ctx->level == NFT_JUMP_STACK_SIZE` 返回 `-EMLINK`；
  2. `:4099-4103` 非顶层时遇到基链返回 `-ELOOP`；已校验过的链用 `nft_chain_vstate_valid` 剪枝；
  3. `:4105-4123` 对每条活动规则的每个表达式调 `expr->ops->validate`（可能递归，`ctx->level` 自增）；
  4. `:4130` `nft_chain_vstate_update` 记录已校验。
  表级：`:4137` `nft_table_validate`；汇总：`:10003` `nf_tables_validate`，用状态机 `NFT_VALIDATE_SKIP/NEED/DO`（`:43-45`，转移规则 `:112-125`）避免每批全量重校验。
- **槽位**：`nft_expr_ops.validate`。例 `nft_immediate.c:246-273`（递归进 JUMP/GOTO 目标）；`nft_masq.c:29-40` `nft_masq_validate` 只用两行声明依赖：
  ```c
  err = nft_chain_validate_dependency(ctx->chain, NFT_CHAIN_T_NAT);
  ...
  return nft_chain_validate_hooks(ctx->chain, (1 << NF_INET_POST_ROUTING));
  ```
  辅助函数 `nft_chain_validate_dependency`（`:11435`）、`nft_chain_validate_hooks`（`:11449`）。
- **不变式**：能引用链的表达式必须实现 `validate` 并递归；`ctx->level` 由调用者自增自减；失败在 commit 前返回，整批回滚（04.3）。
- **强制手段**：运行期的栈溢出只剩 `WARN_ON_ONCE`（`nf_tables_core.c:317`）；加载期的 `-ELOOP/-EMLINK` 才是第一道闸。
- **复现计数**：`rg -l "nft_chain_validate_hooks|nft_chain_validate_dependency" --glob '*.c' .` → 22。抽查：`nft_masq.c`、`nft_reject.c`、`nft_queue.c`（均出现在 `rg -c` 输出）。
- **7.0 现状**：`validate_state` 状态机（避免重复校验）和 `nft_chain_vstate_*`（剪枝）是为大规则集加速的新增。
- **业务类比**（猜想）：审批流/规则图在「发布」时跑一次图校验：无环、深度上限、节点对所在阶段的约束声明（节点自带 `validate`）。
- **与其它形状的关系**：04.3 的 commit 闸门；04.2 的槽位。
- **置信度**：高。

### 04.7 后端自报代价、core 选优（`nft_set_ops.estimate`）

- **本质**：每种 set 后端提供 `estimate(desc, features, &est)` 返回「能不能支持、查找复杂度、空间复杂度、预估内存」；core 在建 set 时按用户策略选最优。
- **骨架**：`nf_tables_api.c:4589-4640` `nft_select_set_ops`；候选表是 core 里的静态数组（`:4562-4572` `nft_set_types[]`，含 `hash_fast/hash/rhash/bitmap/rbtree/pipapo_avx2/pipapo`）；`:4578-4581` `nft_set_ops_candidate` 要求特性位子集；策略 `NFT_SET_POL_PERFORMANCE/NFT_SET_POL_MEMORY`（`:4616-4623` 的 `case`）；全部不支持返回 `-EOPNOTSUPP`（`:4645`）。
- **槽位**：`nf_tables.h:463-` `struct nft_set_ops`（`lookup/insert/remove/walk/commit/abort/estimate`，`estimate` 在 `:504`），`:524` `struct nft_set_type`（`ops` 加 `features`），`:393-397` `struct nft_set_estimate{size, lookup, space}`，`:379-383` `enum nft_set_class{O_1, O_LOG_N, O_N}`。实例 `nft_set_hash.c:808-824`：
  ```c
  static bool nft_hash_estimate(const struct nft_set_desc *desc, u32 features,
  			      struct nft_set_estimate *est)
  {
  	if (!desc->size)
  		return false;
  	if (desc->klen == 4)
  		return false;
  	est->size   = sizeof(struct nft_hash) + ...;
  	est->lookup = NFT_SET_CLASS_O_1;
  	est->space  = NFT_SET_CLASS_O_N;
  	return true;
  }
  ```
- **不变式**：`estimate` 返回 false 即「我不适用」；core 不关心后端内部；选择只发生在建 set 时，且持 `commit_mutex`（`lockdep_assert_held` 与 `:4599` `lockdep_nfnl_nft_mutex_not_held`）。
- **复现计数**：`rg -n "\.estimate\s*=" net/netfilter/*.c` → 7 行，分布 `nft_set_hash.c:850,872,891`、`nft_set_pipapo.c:2409,2434`、`nft_set_bitmap.c:309`、`nft_set_rbtree.c:1187`。**与种子假设的差异**：后端不是动态注册的，而是 core 里的静态数组；`struct nft_set_ops` 只在 1 个 .c 里定义。
- **7.0 现状**：新增 `pipapo_avx2`（x86_64 专用，`#if defined(CONFIG_X86_64)`，`:4568`）。
- **业务类比**（猜想）：同一能力有多个实现（缓存、检索、限流），按数据特征（规模、键长）让实现自报代价，由框架选；README 空白「按 key 选择实现的注册表」的一个变体：不是按 key，而是按代价。
- **置信度**：中（只在一处出现；其他子系统有类似的「能力自报」，例如 `ndo_setup_tc` 返回 `-EOPNOTSUPP`，但没有代价量化）。

### 04.8 tc 三层插件加 `TC_ACT_*` 裁决

- **本质**：流量控制分三种插件（qdisc 排队、cls 分类器、act 动作），各自有 ops 表和按字符串 kind 的注册函数；分类器和动作通过裁决码驱动管道。
- **骨架**：
  - 注册与自检：`net/sched/sch_api.c:133-165` `register_qdisc`：重名 `-EEXIST`；缺 `enqueue/dequeue/peek` 填默认；`cl_ops` 必须有 `find/walk/leaf`（`:151`）；有 `tcf_block` 必须有 `bind_tcf/unbind_tcf`（`:154`）。`cls_api.c:280-292` `register_tcf_proto_ops`：重名 `-EEXIST`。`act_api.c:1017-1022` `tcf_register_action`：`!act->act || !act->dump || !act->init` 则 `-EINVAL`。
  - 分类：`cls_api.c:1805` `tcf_classify` 沿 chain/tp 调各分类器 `classify`；`:1767-1787` 处理 `RECLASSIFY`（受 `max_reclassify_loop` 限制）、`GOTO_CHAIN`，`err >= 0` 终止，`UNSPEC(-1)` 继续下一个。
  - 动作管道：`act_api.c:1126-1190` `tcf_action_exec`：`PIPE` 才继续下一个动作（`:1181` `if (ret != TC_ACT_PIPE) break`）；`REPEAT` 最多 32 次（`:1148,1153-1158`）；`JUMP` 跳过 N 个动作，受 `jmp_ttl` 限制（`:1160-1170`）；`GOTO_CHAIN` 缺链则 `TC_ACT_SHOT`（`:1172-1176`）。
  - 裁决消费：`net/core/dev.c:4481-4507`（ingress：REDIRECT/SHOT/STOLEN/QUEUED/TRAP/CONSUMED）。
  - 裁决码定义：`include/uapi/linux/pkt_cls.h:63-95`，扩展码把操作码放高 4 位（`__TC_ACT_EXT_SHIFT 28`，`:87`，`TC_ACT_JUMP`、`TC_ACT_GOTO_CHAIN`）；内核私有 `TC_ACT_CONSUMED`（`include/net/pkt_cls.h:12`）。
  - 裁决合法性：`act_api.c:74-87` 校验用户给的动作裁决码（`> TC_ACT_VALUE_MAX` 拒绝，`GOTO_CHAIN` 校验链号）。
- **槽位**：
  - `sch_generic.h:304-340` `struct Qdisc_ops`（`id/priv_size/enqueue/dequeue/peek/init/reset/destroy/change/dump/cl_ops`）。
  - `sch_generic.h:354-` `struct tcf_proto_ops`（`kind/classify/init/destroy/get/put/change/delete/walk/reoffload/dump...`）。
  - `act_api.h:114-142` `struct tc_action_ops`（`kind/id/act/dump/init/cleanup/walk/stats_update/offload_act_setup`）。
  实例 `act_gact.c:287-299`：
  ```c
  static struct tc_action_ops act_gact_ops = {
  	.kind		=	"gact",
  	.id		=	TCA_ID_GACT,
  	.owner		=	THIS_MODULE,
  	.act		=	tcf_gact_act,
  	.stats_update	=	tcf_gact_stats_update,
  	.dump		=	tcf_gact_dump,
  	.init		=	tcf_gact_init,
  	.get_fill_size	=	tcf_gact_get_fill_size,
  	.offload_act_setup =	tcf_gact_offload_act_setup,
  	.size		=	sizeof(struct tcf_gact),
  };
  MODULE_ALIAS_NET_ACT("gact");
  ```
  其它：`cls_flower.c:3832-3844` `cls_fl_ops`；`sch_tbf.c:603-616` `tbf_qdisc_ops`。
- **不变式**：
  1. kind 唯一；插件对每个必选回调齐全（上面的 `register_*` 校验）。
  2. 动作要返回 `TC_ACT_PIPE` 才让管道继续，否则管道终止，返回值原样交给调用者。
  3. `TC_ACT_REPEAT` 有 TTL，`JUMP`/`RECLASSIFY` 有循环上限，防止用户配出死循环。
  4. 模块别名 `MODULE_ALIAS_NET_SCH/NET_CLS/NET_ACT` 是按需加载的钥匙（`pkt_sched.h:98`、`pkt_cls.h:28`、`act_api.h:211`）。
- **强制手段**：`register_*` 里的 `-EINVAL/-EEXIST` 自检；循环上限；`skb_skip_tc_classify` 防重入；无静态检查，约束靠评审。
- **典型实现者**：`sch_tbf.c`、`sch_htb.c`（qdisc）；`cls_flower.c`（分类器，带硬件卸载，见 04.13）；`act_gact.c`（动作）。
- **复现计数**：`rg -l "struct Qdisc_ops [a-z_0-9]+ " --glob '*.c' net/sched` → 37；`struct tc_action_ops [a-z_0-9]+ ` → 19；`struct tcf_proto_ops [a-z_0-9]+ ` → 9。抽查 3 条：`sch_tbf.c:603`、`act_gact.c:287`、`cls_flower.c:3832` 均为真实 ops 对象。
- **7.0 现状**：`TC_ACT_CONSUMED` 内核私有码；`tcf_exts_exec_ex` + cookie 重入（`cls_api.c:1735-1760`）支持硬件已部分处理的包从软件继续；动作带 `skip_sw` 标志位（`tcf_action_exec` 里 `tc_act_skip_sw`）。
- **业务类比**（猜想）：风控/营销里「分类器（命中哪些规则）→ 动作链（打标/限额/拒绝）」；动作返回 PIPE/SHOT/STOLEN 等码驱动后续。比纯责任链多了「循环上限 + 重新分类」。
- **与其它形状的关系**：kind 注册见 04.17；卸载见 04.13；限速 qdisc 见 04.19。
- **置信度**：高。

### 04.9 netlink 属性声明式校验 + extack 结构化错误

- **本质**：属性的类型、长度、范围、嵌套关系写成一张 `nla_policy[]` 表，由 `lib/nlattr.c` 统一校验；校验严格度按调用点分级；错误通过 `extack` 指出具体是哪个属性、为何。
- **骨架**：
  - 校验器：`lib/nlattr.c:393` `validate_nla`，`:604` `__nla_validate_parse`；嵌套标志检查 `:423-433`（`NL_VALIDATE_NESTED`）。
  - 严格度：`include/net/netlink.h:519-524` `NL_VALIDATE_{LIBERAL,TRAILING,MAXTYPE,UNSPEC,STRICT_ATTRS,NESTED}`；`:527-533` 两个组合 `NL_VALIDATE_DEPRECATED_STRICT` 与 `NL_VALIDATE_STRICT`。
  - 分界点：`:352-372` `strict_start_type`（注释 `:361-369` 写明「全新 family 应置 1；老 family 应在新增属性时置为新增的那个值」）。
  - extack：`include/linux/netlink.h:82-91` `struct netlink_ext_ack`（`_msg/bad_attr/policy/miss_nest/miss_type/cookie`）；`:98` `NL_SET_ERR_MSG`；`:152` `NL_SET_ERR_MSG_ATTR_POL`；`:184` `NL_SET_ERR_MSG_ATTR`；`:111` `NL_SET_ERR_MSG_FMT`。
- **槽位**：`struct nla_policy`（`netlink.h:342-` 起）与宏族 `NLA_POLICY_NESTED/NESTED_ARRAY`（`:396-399`）、`NLA_POLICY_RANGE`（`:431`）、`FULL_RANGE`（`:438`）、`MIN/MAX`（`:450,456`）、`MASK`（`:462`）、`VALIDATE_FN`（`:468`）、`EXACT_LEN/MIN_LEN/MAX_LEN`（`:475,482,483`）、`ETH_ADDR`（`:389`）。实例（YNL 生成，`net/core/netdev-genl-gen.c:83-87`）：
  ```c
  static const struct nla_policy netdev_qstats_get_nl_policy[NETDEV_A_QSTATS_SCOPE + 1] = {
  	[NETDEV_A_QSTATS_IFINDEX] = NLA_POLICY_MIN(NLA_U32, 1),
  	[NETDEV_A_QSTATS_SCOPE] = NLA_POLICY_MASK(NLA_UINT, 0x1),
  };
  ```
- **不变式**：
  1. 新 family：`strict_start_type = 1` 或通过 genetlink 的 `resv_start_op` 自动严格（见 04.10）。
  2. 嵌套属性必须带 `NLA_F_NESTED`（严格模式下）。
  3. 范围/掩码/长度必须用宏，不在回调里手写 `if`。
  4. 错误必须经 `NL_SET_ERR_MSG*` 回传，且尽量带 `_ATTR` 指向出错属性（让用户态定位到字节）。
  5. 老接口的宽松解析仍然保留：`nla_parse_deprecated/nlmsg_parse_deprecated` 在 128 个 .c 里还在用，说明严格化是单向、渐进的。
- **强制手段**：解析函数分级（`nla_parse` 严格 / `nla_parse_deprecated` 宽松，`netlink.h:712,737,763` 等调用 `NL_VALIDATE_STRICT/LIBERAL/DEPRECATED_STRICT`）；`NLA_POLICY_NESTED` 用 `ARRAY_SIZE(policy) - 1` 自动算 maxattr（`:397`）；YNL 生成时直接产出；`netlink_policy_dump_*`（`net/netlink/policy.c:126`）让用户态查询运行内核的 policy（`specs.rst:251-253` 要求用户态依此而非依赖 spec）。
- **典型实现者**：`net/netfilter/nf_tables_api.c:4650` 起 `nft_set_policy[]`；`net/core/netdev-genl-gen.c:31-106`；几乎所有 netlink 子系统。
- **复现计数**：`rg -l "const struct nla_policy" --glob '*.c' .` → 291；`NL_SET_ERR_MSG(_ATTR|_MOD|_FMT)?\(` → 415 个 .c；`NL_SET_ERR_MSG_ATTR\(` → 56 个 .c；`NLA_POLICY_` → 123 个 .c；`strict_start_type|NLA_POLICY_NESTED|\[0\] = NLA_POLICY` → 65 个 .c；`nla_parse_*deprecated` → 128 个 .c。抽查：`netdev-genl-gen.c`、`nf_tables_api.c`、`fou_nl.c` 命中为真实使用。
- **7.0 现状**：新增 `NLA_UINT/NLA_SINT`（`lib/nlattr.c:141,259`）、`NLA_POLICY_FULL_RANGE`、`NLA_POLICY_MASK`、`NL_SET_ERR_MSG_FMT`；趋势是由 YNL 生成。
- **业务类比**（猜想）：对外接口（REST/RPC）的入参 schema 与校验：声明式约束 + 分级严格度 + 带字段路径的结构化错误。填补 README 的「对外接口的版本演进」：用 `strict_start_type` 把「老字段宽松、新字段严格」的分界点写进 schema。
- **与其它形状的关系**：04.10（resv_start_op）与 04.12（YNL 生成 policy）建立在它之上。
- **置信度**：高。

### 04.10 genetlink family 注册与新旧校验分界（`resv_start_op`）

- **本质**：一个 family 就是 `genl_family` 加一张 ops 表加 policy；`resv_start_op` 之前的命令保留宽松校验，之后自动严格；core 注册时自检。
- **骨架**：`net/netlink/genetlink.c`：
  - `:780` `genl_register_family`，`:785` 调 `genl_validate_ops`，`:823` `genl_validate_assign_mc_groups`。
  - `:571-600` `genl_validate_ops`：`n_ops` 与 `ops` 必须同有；每个 op 必须有 `DO` 或 `DUMP` 能力；同一 cmd 不得重复；`:585-587` **`cmd >= resv_start_op` 的命令不得设 `validate` 标志（即不能关闭严格校验）**，违反 `WARN_ON`。
  - `:111` `genl_op_fill_in_reject_policy`：`op->policy || op->cmd < family->resv_start_op` 则不动，否则填「拒绝一切属性」的 `genl_policy_reject_all`；split ops 版本对没有 policy 的 op 无条件填。
  - `:931-933` 解析时按 `validate` 标志选 `NL_VALIDATE_LIBERAL` 或 `NL_VALIDATE_STRICT`。
  - `:1132-1137` `genl_header_check`：`hdr->cmd < resv_start_op` 直接放行，否则检查 `genlmsghdr.reserved == 0` 并校验 flags。
  - `:1108-1117` `pre_doit/post_doit` 钩子。
  - controller 自己：`:1802` `.resv_start_op = CTRL_CMD_GETPOLICY + 1`。
- **槽位**：`include/net/genetlink.h:78-116` `struct genl_family`（`name/version/maxattr/netnsok/parallel_ops/resv_start_op/policy/pre_doit/post_doit/ops|small_ops|split_ops/mcgrps/sock_priv_*`）。YNL 生成的实例 `net/core/netdev-genl-gen.c:111-124,224-237`：
  ```c
  static const struct genl_split_ops netdev_nl_ops[] = {
  	{
  		.cmd		= NETDEV_CMD_DEV_GET,
  		.doit		= netdev_nl_dev_get_doit,
  		.policy		= netdev_dev_get_nl_policy,
  		.maxattr	= NETDEV_A_DEV_IFINDEX,
  		.flags		= GENL_CMD_CAP_DO,
  	},
  	{
  		.cmd	= NETDEV_CMD_DEV_GET,
  		.dumpit	= netdev_nl_dev_get_dumpit,
  		.flags	= GENL_CMD_CAP_DUMP,
  	},
  ```
  family 本体只填 `name/version/netnsok/parallel_ops/module/split_ops/mcgrps/sock_priv_*`，**没有 `resv_start_op`**，因为它的所有命令都是新的且 split_ops 默认严格（`genl_op_fill_in_reject_policy_split`）。
- **不变式**：新命令必须带 policy（没有则拒绝一切属性）；`resv_start_op` 之后不能关校验；cmd 唯一；mcgroup 名称唯一且由 core 分配 ID。
- **强制手段**：`genl_validate_ops` 的 `WARN_ON/-EINVAL`；运行期严格解析；代码生成保证 policy 与 ops 同源（04.12）。
- **典型实现者**：`net/core/netdev-genl-gen.c`（生成）；`net/devlink/netlink_gen.c`（生成）；`net/openvswitch/datapath.c`（手写，老式 `genl_ops`）。
- **复现计数**：`rg -l "struct genl_family [a-z_0-9]+( __ro_after_init)? ?= ?\{" --glob '*.c' .` → 58；`\.resv_start_op` → 43；`\.pre_doit` → 9。**种子假设核对**：证实，且 `resv_start_op` 的实际语义是「严格校验的起点」，不是「保留 ops 段」。
- **业务类比**（猜想）：对外 API 版本演进：旧接口保持宽松，新增接口从某个起点起自动强制 schema 校验，且不允许在新接口上手动关闭校验。
- **与其它形状的关系**：建立在 04.9 上；ops 表由 04.12 生成；rtnetlink 是同类旧世界（04.11）。
- **置信度**：高。

### 04.11 rtnetlink：设备 kind 注册 + 消息类型分发表

- **本质**：两张表。(a) `rtnl_link_ops` 按 `kind` 注册虚拟设备种类；(b) `rtnl_msg_handler[]` 按 (协议族, 消息类型) 登记 `doit/dumpit`。
- **骨架**：
  - `net/core/rtnetlink.c:597-637` `rtnl_link_register`：`ops->maxtype > RTNL_MAX_TYPE` 则 `WARN_ON` + `-EINVAL`（`:603-605`）；有 `alloc/setup` 却无 `dellink` 时自动补 `unregister_netdevice_queue`（`:611-613`）；同 `kind` 已存在则 `-EEXIST`（`:620-626`）。
  - `:357` `rtnl_msg_handlers[RTNL_FAMILY_MAX + 1]`；`:387-440` `rtnl_register_internal` 在 `rtnl_lock` 下创建/复制 `rtnl_link`，`WARN_ON(doit && link->doit && link->doit != doit)` 防重复登记，用 `rcu_assign_pointer` 发布；`:530` `__rtnl_register_many`。
  - 内置表：`:7096-7110` `rtnetlink_rtnl_msg_handlers[]`（`.msgtype/.doit/.dumpit/.flags`）。
- **槽位**：
  - `include/net/rtnetlink.h:140-` `struct rtnl_link_ops`：`kind/priv_size/alloc/setup/maxtype/policy/validate/newlink/changelink/dellink/get_size/fill_info/...`（`:140-205`）。7.0 里 `newlink` 签名已改为 `(dev, struct rtnl_newlink_params *params, extack)`（`:167-169`）。
  - `rtnetlink.h:45-52` `struct rtnl_msg_handler`（`owner/protocol/msgtype/doit/dumpit/flags`）；`:59` `rtnl_register_many(handlers)` 宏（用 `ARRAY_SIZE`）。
  实例 `drivers/net/dummy.c:139`、`drivers/net/veth.c:1975`、`drivers/net/vxlan/vxlan_core.c:4676` 都是 `static struct rtnl_link_ops xxx_link_ops = {...}`。
- **不变式**：`kind` 全局唯一；`policy` 的最大类型不超过 core 的栈缓冲上限；创建类设备必须能被 core 统一回收；`rtnl_lock` 是默认执行环境，要免锁必须显式声明 `RTNL_FLAG_DOIT_UNLOCKED/PERNET`（`:6990`）。
- **强制手段**：`rtnl_link_register` 的自检；`WARN_ON` 防重复登记；`RTNL_FLAG_*` 标志；lockdep（RTNL）。
- **复现计数**：`rg -n "rtnl_link_ops [a-z_0-9]+ (__read_mostly |__ro_after_init )?= \{" --glob '*.c' .` → 52 个对象；`rg -l "rtnl_link_ops"` → 67 个 .c；`rtnl_link_register|rtnl_newlink_create` → 48 个 .c；`rtnl_register*` → 26 个 .c。
- **7.0 现状**：种子里的 `rtnl_register()` 在 `rtnetlink.c` 里已见不到函数定义（只有 `rtnl_register_internal` 与 `__rtnl_register_many`，主路径是 `rtnl_register_many` 批量登记）；`newlink` 参数打包成 `rtnl_newlink_params`；`rtnl_link_ops` 增加 `srcu`（`:143`）。**种子假设**：部分证实（形状在，具体入口名变了）。
- **业务类比**（猜想）：「按 kind 注册的实体种类」+「按 (租户, 消息类型) 的路由表」：一种实体种类要填 create/update/delete/dump 四件套。
- **与其它形状的关系**：kind 注册见 04.17；校验见 04.9；新世界对应 04.10。
- **置信度**：高。

### 04.12 YNL：规格即源码，生成 policy/ops/uAPI/用户态库

- **本质**：用 YAML 规格描述 netlink 协议（属性集、命令、多播组、约束），由生成器产出内核 policy 表、ops 表、uAPI 头、用户态 C 库和文档；生成物头部声明不可手改。
- **内核里解决的问题**：手写 policy、ops、uAPI 头、用户态解析三份互相漂移；用 spec 做唯一真源。
- **骨架**：
  - 规格 schema：`Documentation/netlink/genetlink.yaml:30` `required: [ name, doc, attribute-sets, operations ]`；顶层字段 `:45` `definitions`、`:90` `attribute-sets`、`:211` `operations`、`:316` `mcast-groups`、`:336` `kernel-family`。另有 `genetlink-c.yaml`、`genetlink-legacy.yaml`、`netlink-raw.yaml` 三个更宽的 schema（`specs.rst:34-50` 四个兼容级别）。
  - 生成器：`tools/net/ynl/pyynl/ynl_gen_c.py:3420-3430`，`--mode {user,kernel,uapi}`、`--header/--source`、`--cmp-out`；头部水印在 `:3455`。
  - 触发：`tools/net/ynl/ynl-regen.sh:20-35`：`git grep '^/\* YNL-GEN \(kernel\|uapi\|user\)'` 找带标记的文件，读上一行拿 spec 路径，`:27` 仅在 spec 比产物新时重生（`-f` 强制），`:33-34` 调生成器。
  - 用户态库：`tools/net/ynl/lib/{ynl.c,ynl.h,ynl-priv.h}`、`tools/net/ynl/generated/Makefile:25-30`（对每个 spec 生成 `*-user.c/h`，`:26` `GENS_UNSUP=conntrack nftables` 排除两个未支持的）。
  - 文档：`generated/Makefile:54-56` 生成 `.rst`；`Documentation/conf.py:47-50` 与 `Documentation/sphinx/parser_yaml.py:106` 让 Sphinx 直接解析 `netlink/specs/*.yaml`；`Documentation/networking/index.rst:60` 引入。
  - 校验：`tools/net/ynl/Makefile:60` `yamllint $(SPECDIR)`，`:62-75` `schema_check` 对每个 spec 跑 `cli.py --spec ... --validate`。
- **槽位**：一个新 family 要写 spec（`name/protocol/doc/definitions/attribute-sets/operations/mcast-groups`）。实例 `Documentation/netlink/specs/netdev.yaml:560-585`：
  ```yaml
  operations:
    list:
      -
        name: dev-get
        doc: Get / dump information about a netdev.
        attribute-set: dev
        do:
          request:
            attributes:
              - ifindex
          reply: &dev-all
            attributes: [ifindex, xdp-features, ...]
        dump:
          reply: *dev-all
      -
        name: dev-add-ntf
        notify: dev-get
        mcgrp: mgmt
  ```
  属性级 `checks: {min, max, min-len, max-len, exact-len}` 直接变成 `NLA_POLICY_*`（`genetlink.yaml:159` 起的 `checks`，生成物见 04.9）。
- **不变式**：
  1. 规格是唯一真源，产物不得手改（见下「生成物防手改」）。
  2. 规格必须自包含，不依赖其它 spec 或 C 头（`specs.rst:11-13`）。
  3. 所有 spec 必须 `((GPL-2.0 WITH Linux-syscall-note) OR BSD-3-Clause)`（`specs.rst:27-29`）。
  4. 通知要用 `notify: <get-op>` 与 `mcgrp` 绑定到某个 GET 的回复格式（`netdev.yaml` `dev-add-ntf`）。
  5. 用户态应通过 genetlink 内省查询运行内核的 policy，而不是依赖 spec（`specs.rst:251-253`）。
- **强制手段**：`yamllint` + JSON Schema 校验（Makefile `lint`/`schema_check`）；生成物水印；`--cmp-out`（仅在内容变化时重写）；**未在树内找到「手改生成物就让构建/CI 失败」的检查**（CI 可能在树外，不确定）。
- **复现计数**：见下「本分区特别问题」第 1 题，30 个 spec、46 个生成文件、15 个内核 family。
- **7.0 现状**：新增 `dev-energymodel`、`binder`、`psp`、`ovpn`、`wireguard`、`team`、`net_shaper` 等 spec 都已有内核生成物；`nftables.yaml`、`tc.yaml`、`conntrack.yaml`、`rt-*.yaml`、`nl80211.yaml`、`ovs_*.yaml` 是只作描述、内核端仍手写的遗留 family。
- **业务类比**（猜想）：OpenAPI/Protobuf 式的单源规格，生成服务端校验表、路由表、对外契约、客户端 SDK 和文档。形状包含「新接口必须有规格、老接口可补规格」的迁移路径。
- **与其它形状的关系**：产出 04.9 的 policy 与 04.10 的 ops；规格描述的对象包括 04.2 的 nftables（`nftables.yaml`，仅描述）。
- **置信度**：高。

### 04.13 中立中间表示 + 硬件卸载以软件为准

- **本质**：多个前端（tc flower/matchall、nft 规则、flowtable、ethtool ntuple、DSA）都翻译成同一个 `flow_rule`（匹配 + 动作列表），驱动只需翻译这一种中间表示到硬件；失败可回落软件，`skip_sw/skip_hw` 由用户选择。
- **骨架**：
  - IR：`include/net/flow_offload.h:441-444` `struct flow_rule { struct flow_match match; struct flow_action action; }`；`:9` `flow_match`；`:336-339` `flow_action{num_entries, entries[]}`；`:249` `flow_action_entry`；`:150-186` `enum flow_action_id`（DROP/TRAP/GOTO/REDIRECT/MIRRED/VLAN_*/TUNNEL_*/MANGLE/CSUM/MARK/QUEUE/POLICE/CT/GATE/…）。
  - 驱动回调：`:605` `typedef int flow_setup_cb_t(enum tc_setup_type, void *type_data, void *cb_priv)`；`:620` `struct flow_block_cb`；`:673` `flow_block_cb_setup_simple`；`include/linux/netdevice.h:1518` `ndo_setup_tc`。
  - 软件优先语义：`include/net/pkt_cls.h:723-730` `tc_skip_hw/tc_skip_sw`；`:736-741` 校验 flags 不能同时 skip 两边；uAPI `include/uapi/linux/pkt_cls.h:206-207`；`cls_flower.c:463-519` `fl_hw_replace_filter`：`skip_sw` 且卸载失败返回错误（`:489`），否则软件继续（`return skip_sw ? err : 0`）；`:502` `skip_sw && !IN_HW` 再次拒绝。
- **槽位**：驱动在 `ndo_setup_tc` 里回应 `TC_SETUP_CLSFLOWER`/`TC_SETUP_BLOCK`，用 `flow_rule_match_*` 取出匹配（`flow_offload.h` 有 26 个 `flow_rule_match_*` 声明）。
- **不变式**：驱动不得直接读 tc/nft 的私有结构，只读 `flow_rule`；软件路径永远是语义基准（先有软件模型，再卸载，卸载结果要与软件一致）；失败回软件，除非用户明确 `skip_sw`。
- **强制手段**：类型（驱动拿到的是 `flow_cls_offload`，不是 `cls_fl_filter`）；`TCA_CLS_FLAGS_*` 校验；`flow_action_entry.hw_stats` 位；运行期 `-EOPNOTSUPP` 回落。无静态检查器。
- **典型实现者（前端）**：`net/sched/cls_flower.c`、`net/sched/cls_matchall.c`、`net/netfilter/nf_tables_offload.c`、`net/netfilter/nf_flow_table_offload.c`、`net/ethtool/ioctl.c`、`net/dsa/user.c`（均出现在 `rg -l "flow_rule_alloc|nft_flow_rule|flow_cls_offload"` 的结果里）。
- **复现计数**：`rg -l "flow_rule_match_|flow_cls_offload_flow_rule" drivers --glob '*.c'` → 40；`rg -l "\.ndo_setup_tc" drivers --glob '*.c'` → 51；`rg -l "flow_block_cb_setup_simple|flow_block_cb_alloc" --glob '*.c' .` → 37；`rg -c "FLOW_ACTION_" include/net/flow_offload.h` → 71 行。至少 4 个前端共用一个 IR。
- **7.0 现状**：`nf_flow_table_offload.c` 与 nft offload 已与 tc 共享 `flow_rule`；`flow_indr_block_cb_alloc` 支持间接设备卸载。
- **业务类比**（猜想）：多渠道（App/小程序/开放平台）统一翻译成一个内部订单 IR，再由多个下游（仓储、支付、风控）各取所需；「先有软件模型，再卸载」对应「主流程在业务系统内跑通，外部系统只是加速/镜像，失败回落到主流程」。
- **与其它形状的关系**：04.2/04.8 是它的前端；04.14 的 devlink trap 也借用 `flow_action_cookie`（`devlink.h:842`）。
- **置信度**：高。

### 04.14 devlink：标准化的参数/健康/trap/reload

- **本质**：设备级管理接口的「标准件」：参数（带生效时机分类）、健康报告器（dump/diagnose/recover）、trap（声明式表）、reload（分阶段 down/up）。
- **骨架 + 槽位**：
  - **健康**：`include/net/devlink.h:810-824` `struct devlink_health_reporter_ops{ name, recover, dump, diagnose, test, default_graceful_period, default_burst_period }`。创建自检 `net/devlink/health.c:116-120`：`WARN_ON(default_graceful_period && !recover)`、`WARN_ON(default_burst_period && !default_graceful_period)`；`:131` `auto_recover = !!ops->recover`；`:560-578` `devlink_health_reporter_recover`（无 recover 返回 `-EOPNOTSUPP`，成功后置 HEALTHY 并通知）；`:628-` `devlink_health_recover_abort`（上次错误未恢复或距上次过近则放弃自动恢复）；`:655` `devlink_health_report`。
  - **参数**：`devlink.h:490` `struct devlink_param`；uAPI `include/uapi/linux/devlink.h:235-243` `enum devlink_param_cmode { RUNTIME, DRIVERINIT, PERMANENT }`；宏 `devlink.h:621` `DEVLINK_PARAM_GENERIC`、`:633` `DEVLINK_PARAM_DRIVER`；`param.c:122-145` 标准/私有校验；`:699` `devlink_param_verify`；`:716-719` 注册不变式：**仅 DRIVERINIT 的参数不得有 get/set，其余必须同时有 get/set**。
  - **reload**：`devlink.h:1366-1373` `reload_actions/reload_limits/reload_down/reload_up`；`net/devlink/dev.c:442-475` `devlink_reload`：`reload_down`（`:461`）→（可选切 netns）→`DRIVER_REINIT` 时 `devlink_params_driverinit_load_new`（把 DRIVERINIT 参数的新值装入）→`reload_up`（`:474`）→`devlink_reload_failed_set`（`:475`）。**DRIVERINIT 参数的生效点就是 reload**。
  - **trap**：`devlink.h:1298` `DEVLINK_TRAP_GENERIC(_type, _init_action, _id, _group_id, _metadata_cap)`（带 `.generic = true`，名字来自 `DEVLINK_TRAP_GENERIC_NAME_##_id`）与 `:1310` `DEVLINK_TRAP_DRIVER`；core 的标准表 `net/devlink/trap.c:944-962` `devlink_trap_generic[]`；校验 `:1084-1110`。
- **不变式**：
  1. 参数的 `cmode` 决定生效时机：RUNTIME 立即生效、DRIVERINIT 在 reload 时生效、PERMANENT 写入非易失存储下次启动生效（`Documentation/networking/devlink/devlink-params.rst` 「Configuration modes」，本次只确认章节存在，未逐字核对每种模式的描述）。
  2. 健康报告器的自动恢复有 graceful/burst 两个节流期。
  3. 标准项的名字与类型固定在 core（见 04.18）。
  4. reload 前后由 core 在持设备锁时调用（`dev.c:455-458` 注释）。
- **强制手段**：`WARN_ON` 自检；`devlink_param_verify`；uAPI 枚举；文档 `Documentation/networking/devlink/*.rst`（含 `devlink-health.rst`、`devlink-params.rst`、`devlink-reload.rst`、`devlink-trap.rst`）。
- **典型实现者**：mlx5、bnxt、ice、netdevsim 等（`Documentation/networking/devlink/` 下有 ≥20 个驱动文档）。
- **复现计数**：`rg -l "devl?_health_reporter_create" --glob '*.c' drivers net` → 6；`devl?_params?_register` → 15；`devl?_traps_register` → 4；`\.reload_down` → 11；`devlink_health_report\(` → 31 个调用点（`rg -n ... | wc -l`）。
- **7.0 现状**：`devl_*` 前缀（持实例锁版本）与 `devlink_*` 并存；新增 `DEVLINK_PARAM_GENERIC_ID_*` 若干（`devlink.h:526-547` 共 22 项）。
- **业务类比**（猜想）：运维/租户配置中心：配置项按「立即生效/重启生效/出厂持久」分类；异常处理器按「诊断/导出现场/恢复」三件套注册并带退避。
- **与其它形状的关系**：04.18 的标准项/私有项两级注册；04.10（devlink 自己是 YNL 生成的 genl family，`net/devlink/netlink_gen.c`）。
- **置信度**：高。

### 04.15 每协议 tracker + 表驱动状态机（conntrack）

- **本质**：连接跟踪核心统一处理元组与生命周期，把「这个协议怎么识别、怎么转移状态、超时多久」交给每个协议的 tracker；TCP 的状态转移是一张三维常量表。
- **骨架**：`net/netfilter/nf_conntrack_core.c:1971` `nf_conntrack_handle_packet`，`:2064` 调用；`:1183` 用 `l4proto->allow_clash` 决定插入竞态；`:1506-1507` `l4proto->can_early_drop`；`:2074` 处理 `-NF_REPEAT`（协议要求重新处理）。
- **槽位**：`include/net/netfilter/nf_conntrack_l4proto.h:20-62` `struct nf_conntrack_l4proto`（`l4proto/allow_clash/can_early_drop/to_nlattr/from_nlattr/tuple_to_nlattr/nlattr_to_tuple/nla_policy/ctnl_timeout/print_conntrack`）。TCP 的转移表 `nf_conntrack_proto_tcp.c:134` `tcp_conntracks[2][6][TCP_CONNTRACK_MAX]`（方向 × 事件类型 syn/synack/fin/ack/rst/none × 当前状态），用 `sNO/sSS/sSR/sES/...` 宏（`:78-89`）写成「事件行 × 状态列」的矩阵，每行上方有注释表达转移意图（`:136-150`）；查表 `:848` `tcp_conntracks[0][get_conntrack_index(th)][TCP_CONNTRACK_NONE]`；超时表 `:61-75` `tcp_timeouts[]`；对象 `:1615` `nf_conntrack_l4proto_tcp`。
- **不变式**：协议自己持有私有状态并通过 `to_nlattr/from_nlattr` 序列化；状态集合固定在 `TCP_CONNTRACK_*` 枚举；`sIV`/`sIG` 两个特殊值表示「非法/忽略」。
- **强制手段**：数组维度由枚举常量决定，越界在编译期或运行期暴露；无静态检查器检查「每格是否都已填写」。
- **典型实现者**：`nf_conntrack_proto_tcp.c:1615`、`nf_conntrack_proto_udp.c:282`（另有 `udplite:304`）、`nf_conntrack_proto_sctp.c:702`、`icmp.c:365`、`icmpv6.c:343`、`gre.c:307`、`generic.c:67`。
- **复现计数**：`rg -n "nf_conntrack_l4proto_[a-z0-9]+ =" net/netfilter/*.c` → 8 个对象。另有 helper（`nf_conntrack_helper.h:32-62`，19 个 .c 注册 helper）同属「按协议/端口挂载的 tracker」。
- **7.0 现状**：本次只读到代码现状，无「新增/弃用」信息。
- **业务类比**（猜想）：订单状态机/支付状态机的「事件 × 状态」转移矩阵；每个渠道（微信/支付宝/银行）填一个自己的 tracker 对象，核心只管通用生命周期与超时回收。与 `statemachine` 形状对应。
- **与其它形状的关系**：作为 04.1 的钩子运行；helper 与 04.2 的 `ct` 表达式联动。
- **置信度**：高（形状），中（复现计数仅 8）。

### 04.16 把裁决委托给用户态（nf_queue / OVS upcall）

- **本质**：热路径遇到「内核不知道怎么处理」时，把 skb 交给用户态，等用户态用 verdict 回写；OVS 是「未命中就上抛，用户态装入流表缓存」。
- **骨架（nf_queue）**：`include/net/netfilter/nf_queue.h:33-36` `struct nf_queue_handler{ outfn, nf_hook_drop }`；`net/netfilter/nf_queue.c:34` `nf_register_queue_handler`，`:235` `nf_queue()`（注释：离开这里的包必须经 `nf_reinject()` 回来）；`nfnetlink_queue.c:341` `nf_reinject`：`:366` 若用户态给 `NF_REPEAT` 则重新执行该钩子；`:259-273` `nf_iterate` 重入遍历；`:1555` `.outfn = nfqnl_enqueue_packet`，`:1866` 注册。
- **骨架（OVS）**：`net/openvswitch/datapath.c:262` `ovs_flow_tbl_lookup_stats`，未命中 `:268` `upcall.cmd = OVS_PACKET_CMD_MISS`，`:279` `ovs_dp_upcall`；用户态通过 `OVS_FLOW_CMD_NEW`（`:995` `ovs_flow_cmd_new`）装入流表，通过执行路径 `ovs_execute_actions`（`:700`）让这个包按动作执行（用户态命令名未核对）。动作也可以主动上抛（`actions.c:871` `OVS_PACKET_CMD_ACTION`）。
- **槽位**：队列处理器一个、OVS 的 upcall 端口 pid 一个；贡献者不填槽位，是「core 内置委托」。
- **不变式**：被委托的包必须有回路（`nf_reinject` 或 `execute`）；队列满时有策略（bypass、丢弃，`NF_VERDICT_FLAG_QUEUE_BYPASS`，`uapi netfilter.h:25`）；队列处理器卸载时必须 `nf_hook_drop` 清理（`nf_queue.h:36`）。
- **强制手段**：无静态检查；靠 `nf_queue_entry` 引用计数和 `nf_hook_drop` 回调。
- **复现计数**：两个独立实现（nfqueue、OVS）；DSA/XDP 无类似。**复现度不足 3**，列为中置信度。
- **业务类比**（猜想）：「规则引擎不能决定时转人工/外部系统，回写后继续」：待决队列 + 回写接口 + 超时策略。
- **置信度**：中。

### 04.17 按字符串 kind 注册 + 模块懒加载（种子之外）

- **本质**：一种实现登记在一个全局列表里，键是字符串 kind/id/name；注册时重名拒绝；模块别名使「用户态第一次引用某个名字」时内核能按名自动加载模块。
- **骨架**：
  - `sch_api.c:133-165` `register_qdisc`（`strcmp(qops->id, q->id)` → `-EEXIST`，`:139-141`）；`cls_api.c:280-292` `register_tcf_proto_ops`；`act_api.c:1017` `tcf_register_action`；`rtnetlink.c:620-626` `rtnl_link_register`；`nf_tables_api.c:3304` `nft_register_expr`（不查重，只按 family 决定头插/尾插，`:3310-3313`）；`ipvs/ip_vs_sched.c:166` `register_ip_vs_scheduler`（`:175-178` 名字为空拒绝；`:186-192` 已链接拒绝；`:195-196` 同名检查）。
  - 懒加载别名：`pkt_sched.h:98` `MODULE_ALIAS_NET_SCH(id)`、`pkt_cls.h:28` `MODULE_ALIAS_NET_CLS(kind)`、`act_api.h:211` `MODULE_ALIAS_NET_ACT(kind)`、`nf_tables.h:1544` `MODULE_ALIAS_NFT_EXPR(name)`（`"nft-expr-" name`）、`net/dsa/tag.h:343-347` `MODULE_ALIAS_DSA_TAG_DRIVER`。
- **槽位**：一个 `static struct xxx_ops` 对象加 `register_xxx()` 加 `MODULE_ALIAS_xxx("kind")`，三行。IPVS 调度器 `include/net/ip_vs.h:760-781`（`name/init_service/done_service/add_dest/del_dest/upd_dest/schedule`）。
- **不变式**：kind 全局唯一；每个别名宏与 kind 一致；`owner = THIS_MODULE`（保证引用计数）。
- **强制手段**：重名返回 `-EEXIST`；`owner` 字段（模块引用）；未发现「别名与 kind 不一致」的静态检查（不确定）。
- **复现计数**：qdisc 37 个 .c、action 19 个、cls 9 个、ipvs 调度器 14 个定义（`rg -l "struct ip_vs_scheduler [a-z_0-9]+" --glob '*.c' .` → 14）、`register_ip_vs_scheduler` 16 个 .c、DSA tag 23 个 .c（`module_dsa_tag_driver|DSA_TAG_DRIVER`）。
- **业务类比**（猜想）：README 空白里的「按 key 选择实现的注册表」：支付渠道、通知渠道、计价策略按字符串 key 注册，启动时重名即报错，按 key 懒加载。
- **与其它形状的关系**：04.8、04.11、04.2、04.18 都使用。
- **置信度**：高。

### 04.18 标准项加私有项两级注册（种子之外）

- **本质**：core 持有一张「标准项」表（固定 id、名字、类型）；驱动要么按 id 引用标准项（名字类型必须一致），要么加私有项（id 必须大于标准项上界、名字不得与标准项重名）。
- **骨架**：`net/devlink/param.c:122-145` `devlink_param_generic_verify`（`id > MAX` 拒绝；名字与标准表不符 `-ENOENT`；类型不符 `WARN_ON`）与 `devlink_param_driver_verify`（`id <= GENERIC_ID_MAX` 拒绝；与任一标准名重名 `-EEXIST`）；`trap.c:1084-1110` `devlink_trap_generic_verify/driver_verify`。
- **槽位**：`DEVLINK_PARAM_GENERIC(...)` / `DEVLINK_PARAM_DRIVER(...)`（`devlink.h:621,633`），`DEVLINK_TRAP_GENERIC(...)` / `DEVLINK_TRAP_DRIVER(...)`（`:1298,1310`）。
- **不变式**：标准名/类型只能由 core 改；驱动私有项不得抢标准名。
- **强制手段**：注册时运行期校验（`WARN_ON(devlink_param_verify(param))`，`param.c:713`）。
- **复现计数**：devlink param、trap、trap group 三处（同一子系统）；DSA 的 `dsa_tag_protocol` 枚举 + 私有 tag driver（`include/net/dsa.h:62`）是近似形态。独立子系统不足 3，列中置信度。
- **业务类比**（猜想）：多租户 SaaS 的「标准字段 + 租户自定义字段」：标准字段由平台定义不可改，自定义字段不得与标准字段冲突。
- **置信度**：中。

### 04.19 令牌桶限速作为可插槽（种子之外，低置信度）

- **本质**：同一个算法（`tokens = min(tokens + elapsed, burst); if tokens >= cost: tokens -= cost`）在多个子系统里分别实现，各自挂在不同的扩展点上。
- **证据**：`sch_tbf.c:276-318` `tbf_dequeue`（`toks = min(now - t_c, buffer) + tokens; toks -= psched_l2t_ns(...)`；够就发，否则 `qdisc_watchdog_schedule_ns`）；`sch_htb.c:71-73` 三态 `HTB_CANT_SEND/MAY_BORROW/CAN_SEND`，`:525-546` 按令牌余额分类；`nft_limit.c:32-50` `nft_limit_eval`（`tokens > tokens_max` 截断，`delta = tokens - cost`）。`rg -l "tokens" net/sched net/netfilter drivers/net/ethernet` 还命中 `sch_sfb.c`、mlxsw、sparx5 police 等。
- **槽位**：tbf/htb 的槽是 `Qdisc_ops.enqueue/dequeue`；nft_limit 的槽是 `nft_expr_ops.eval`；devlink trap policer 的槽是 `devlink_trap_policer`（`devlink.h` 里带 `init_rate/init_burst`）。
- **不变式**：没有统一的框架，三个实现互相独立；因此只是「一个算法在不同扩展点的实现」，不是形状。
- **置信度**：低。写在这里是因为 README 提到「配额与背压」是空白；内核没有给出统一的「限额槽位」，只给出了算法的独立实现。

### 04.20 简述：XDP 裁决、DSA、switchdev（不单列形状，供对照）

- **XDP**：`include/uapi/linux/bpf.h:6547-6551` `XDP_ABORTED/DROP/PASS/TX/REDIRECT`；`enum xdp_action` 上方注释写明「未知返回码导致丢包并警告」；`net/core/filter.c:9279-9288` `bpf_warn_invalid_xdp_action`；通用 XDP 的处理 `net/core/dev.c:5572-5590`；驱动里的处理 `drivers/net/veth.c:660-693`。每个驱动自己写一遍 `switch(act)`，共 50 个 .c 调 `bpf_warn_invalid_xdp_action`（`rg -l ... drivers net` → 50）。这是「裁决码 + 每驱动各自分发」，core 不持有分发骨架，因此**不是**一个强形状。
- **DSA**：`net/dsa/tag.h:14` `struct dsa_tag_driver`，`:343-347` `MODULE_ALIAS_DSA_TAG_DRIVER`，`:387` `DSA_TAG_DRIVER`；`include/net/dsa.h` 的 `dsa_device_ops{xmit, rcv, flow_dissect, connect, disconnect, needed_headroom/tailroom, name, proto}`；`rg -l "module_dsa_tag_driver|DSA_TAG_DRIVER" --glob '*.c' net/dsa` → 23；`struct dsa_switch_ops` 在 22 个 driver .c。属于 04.17 的实例。
- **switchdev**：`include/net/switchdev.h:212-233` 通知类型；`net/switchdev/switchdev.c:372,483,509,519,545` 注册与分发；32 个 .c 使用。`Documentation/networking/switchdev.rst:14-15`「offload the forwarding (data) plane from the kernel」，`:172`「mirroring bridge FDB entries down to the device」，`:197`「bypass the bridge and therefore leave the software database out of sync」：软件桥是真相源，硬件是镜像。此为 04.13 的另一个实例（通知而非回调）。

## 种子假设核对

| 种子 | 结论 | 证据 | 说明 |
|---|---|---|---|
| 1 netfilter 钩子与裁决码 | 部分证实 | `uapi/linux/netfilter.h:11-17`、`core.c:616-646` | `NF_REPEAT` 在 `nf_hook_slow` 无 case，会 `WARN_ON_ONCE`；只在 nf_queue 重入遍历里有意义（`nfnetlink_queue.c:259-273,366`）。另有 `NF_STOP 5` 已 Deprecated。`nf_hook_ops` 字段名 `hook/pf/hooknum/priority` 证实（`netfilter.h:98-111`） |
| 2 nf_tables 规则表 | 证实 | `nf_tables_core.c:250-346`、`nf_tables.h:953`、`nf_tables.h:56-69`（uapi） | `NFT_CONTINUE/BREAK/JUMP/GOTO/RETURN` 取值 -1..-5；寄存器 `NFT_REG32_NUM 20`（`nf_tables.h:108`） |
| 3 nf_tables 事务与 generation | 证实 | `nf_tables_api.c:10779,11161`、`nf_tables.h:1564-1600` | 同时有 `gencursor`（0/1）、`genmask`、`base_seq`（每次 commit 递增，供 dump 防并发）三层 |
| 4 tc qdisc/cls/act 与 TC_ACT | 证实 | `sch_generic.h:304,354`、`act_api.h:114`、`pkt_cls.h:63-95` | 另有扩展裁决 `TC_ACT_JUMP/GOTO_CHAIN` 与内核私有 `TC_ACT_CONSUMED` |
| 5 `rtnl_link_ops` | 部分证实 | `rtnetlink.h:140-205`、`rtnetlink.c:597-637` | `newlink` 签名在 7.0 里是 `(dev, struct rtnl_newlink_params *, extack)`，与旧版不同；多了 `alloc/get_xstats_size/slave_*` 等回调 |
| 6 netlink 属性声明式校验 | 证实 | `netlink.h:342-372,389-483,519-533` | `strict_start_type` 位于 policy[0] 的 union 里（`:372`）；`NL_VALIDATE_STRICT` 由 5 个位组合 |
| 7 YNL | 证实 | `genetlink.yaml:30-45,90,211,316`、`ynl-regen.sh:20-35` | 另有 spec 不生成内核代码（nftables/tc/conntrack/rt-*），见特别问题 1 |
| 8 硬件卸载以软件为准 | 证实 | `pkt_cls.h:723-741`、`cls_flower.c:463-519`、`switchdev.rst:172,197` | `ndo_setup_tc` 在 `netdevice.h:1518`；`flow_block_cb` 在 `flow_offload.h:620` |
| 9 conntrack | 证实 | `nf_conntrack_l4proto.h:20`、`nf_conntrack_proto_tcp.c:134` | `tcp_conntracks[2][6][TCP_CONNTRACK_MAX]` 维度与种子一致 |
| 10 devlink health | 证实 | `devlink.h:810-824`、`health.c:116-120,560-578` | 还有 `test` 回调与 graceful/burst 默认周期 |
| 11 XDP 裁决 | 证实 | `bpf.h:6547-6551`、`filter.c:9279-9288` | 见 04.20，不是强形状 |
| 12 nfnetlink 批处理 | 证实 | `nfnetlink.c:371-610` | 另有 `-ERESTART`（`valid_genid` 失败）、`NFNL_ABORT_AUTOLOAD/VALIDATE` 三种 abort 动作 |
| 13 `nft_set_ops.estimate` | 部分证实 | `nf_tables_api.c:4562-4640`、`nf_tables.h:504` | 后端不是动态注册表，而是 core 里的静态数组 `nft_set_types[]` |
| 14 加载期校验 | 证实 | `nf_tables_api.c:4082-4135` | 返回 `-EMLINK/-ELOOP`；新增 `validate_state` 状态机 |
| 15 genetlink family | 部分证实 | `genetlink.h:78-116`、`genetlink.c:111,585,1132` | `resv_start_op` 的语义是「严格校验起点」；split_ops 默认带拒绝一切的 policy；YNL 生成的 family 都不设 `resv_start_op` |
| 16 rtnetlink 分发表 | 部分证实 | `rtnetlink.c:357,387-440,530,7096` | 函数名变化：`rtnl_register()` 未在 `rtnetlink.c` 找到定义，改为 `rtnl_register_many` + `struct rtnl_msg_handler` |
| 17 flow_offload IR | 证实 | `flow_offload.h:441-444,249,336` | `flow_action_entry` 的动作 id 共 36 项（`:150-186`），含 CT/GATE/POLICE |
| 18 令牌桶 | 部分证实 | `sch_tbf.c:276-318`、`sch_htb.c:71-73`、`nft_limit.c:32-50` | 有三个独立实现，但没有统一框架，不构成形状 |
| 19 devlink reload/params/trap | 证实 | `dev.c:442-475`、`devlink uapi:235-243`、`devlink.h:1298` | reload 里 `devlink_params_driverinit_load_new` 把 DRIVERINIT 参数装入 |
| 20 OVS 未命中上抛 | 证实 | `openvswitch/datapath.c:262-279` | 见 04.16 |
| 21 nf_queue | 证实 | `nf_queue.h:33-36`、`nfnetlink_queue.c:341,1555` | `nf_reinject` 已在 `nfnetlink_queue.c` 里（不在 `nf_queue.c`） |
| 22 DSA | 证实 | `dsa/tag.h:14,343-347,387` | `dsa_device_ops` 字段含 `xmit/rcv/flow_dissect/connect/disconnect`；`include/net/dsa.h:62` `enum dsa_tag_protocol` |

## 种子之外的发现

1. **双代快照（04.4）**：nf_tables 不仅有事务列表，还把「可见性」做成对象上的 2 位掩码加全局 1 位游标，加每链双份 blob；这是它能「不停流量原子切换」的关键，值得与 04.3 分开独立抽取。
2. **按 kind 字符串注册加模块别名懒加载（04.17）**：qdisc/cls/act/rtnl_link/nft_expr/ipvs 调度器/DSA tag 共享同一套注册套路，约 7 个独立子系统，复现度最强，对应 README 空白「按 key 选择实现的注册表」。
3. **标准项加私有项两级注册（04.18）**：devlink 的 param/trap 把标准名固定在 core，驱动重名即拒绝；适合「平台标准字段 + 租户自定义字段」。

## 本分区特别问题的回答

### 1. YNL

- **schema 结构**：`Documentation/netlink/genetlink.yaml`：顶层 `name/doc/protocol/uapi-header/definitions/attribute-sets/operations/mcast-groups/kernel-family`，必填 `name, doc, attribute-sets, operations`（`:30`）。`definitions` 条目 `type ∈ {const, enum, flags}`（`:45` 起）；`attribute-sets` 里每个属性有 `type`（`unused/pad/flag/binary/u8..`）、`byte-order`、`multi-attr`、`nested-attributes`、`enum`、`checks{min,max,min-len,max-len,exact-len}`、`display-hint`（`:90-210`）；`operations` 有 `enum-model`（只允许 `unified`）、`name-prefix`、`list[]`，每项有 `name/doc/value/attribute-set` 加 `do/dump/notify/event/mcgrp/flags/pre/post`（`:211-315`，实例见 `netdev.yaml:560-590`）；`mcast-groups.list[]` 每项 `name`（`:316-335`）；`kernel-family` 放生成内核代码用的 `headers/sock-priv`（`:336-353`）。更宽松的三个 schema：`genetlink-c.yaml`、`genetlink-legacy.yaml`、`netlink-raw.yaml`（`specs.rst:34-50`）。
- **生成器产出**：同一个 `ynl_gen_c.py` 的三种模式（`:3420-3430` `--mode user|kernel|uapi`，`--header/--source`）：`uapi` 产出 uAPI 头（枚举、`#define`）；`kernel` 产出 `*_nl.c/.h`（policy 表、`genl_split_ops` ops 表、`genl_family` 与多播组、`pre/post_doit` 声明，实例 `netdev-genl-gen.c`）；`user` 产出用户态 C 库（`tools/net/ynl/generated/*-user.c/h`，由 Makefile 在构建时产生，仓库里只放了 `generated/Makefile`）；另有 `ynl_gen_rst.py` 产出 ReST 文档；`pyynl/cli.py` 是通用 CLI。
- **7.0 里的数量**：`ls Documentation/netlink/specs/*.yaml | wc -l` → **30** 个 spec（另有 `index.rst`）。显式 `protocol:` 分布：genetlink-legacy 12、netlink-raw 8、genetlink 6（其余 4 个没有写 `protocol:`，推测为默认 genetlink，未逐个核对）。`rg -l "Do not edit directly, auto-generated"` → 47 个文件，其中 1 个是生成器自己（`ynl_gen_c.py:3455`），所以 **46 个内核树内生成文件**：按 `YNL-GEN` 标记 `kernel header` 15 + `kernel source` 15 + `uapi header` 16。涉及 15 个有内核代码的 family：devlink、dpll、fou、handshake、netdev、net_shaper、mptcp_pm、nfsd、lockd、psp、binder、wireguard、ovpn、team、dev-energymodel；`ethtool` 只生成 uAPI 头（`include/uapi/linux/ethtool_netlink_generated.h`），`tools/include/uapi/linux/netdev.h` 是带标记的副本。命令：`rg -n "^/\* YNL-GEN " --glob '!tools/net/ynl/pyynl/*' . | awk -F: '{print $3}' | sort | uniq -c`。
- **防手改**：(a) 每个生成文件头三行固定为 `/* Do not edit directly, auto-generated from: */`、`/*	Documentation/netlink/specs/xxx.yaml */`、`/* YNL-GEN kernel source */`、`/* To regenerate run: tools/net/ynl/ynl-regen.sh */`（如 `net/devlink/netlink_gen.c:2-5`）；(b) `ynl-regen.sh:20-35` 用头部标记找文件并覆盖重写，`--cmp-out` 仅内容变才写；(c) `intro-specs.rst:56-76` 说明机制，并说明「新增生成文件的最简方式是加两行标记 + `git add` + 运行脚本」。**未在树内找到使「手改生成物」构建失败的检查**，所以强制主要靠水印加评审（可能在树外 CI，未确认）。
- **文档是否要求新 family 必须用 spec**：**未找到「必须」措辞**。最接近的原话：
  - `Documentation/userspace-api/netlink/specs.rst:7-10`：「The goal of the specifications is to allow separating Netlink parsing from user space logic and minimize the amount of hand written Netlink code for each new family, command, attribute.」
  - `specs.rst:40`：「``genetlink`` - most streamlined, should be used by all new families」（这是在说选哪个 schema 级别，不是强制写 spec）。
  - `Documentation/core-api/netlink.rst:73`：「New families should use ``per-op`` (default) to be able to narrow down the …」；`:17`「but should be avoided in new families」（关于 `unspec`）。
  - `Documentation/process/maintainer-netdev.rst` 中搜 `yaml/spec` 没有相关规定。

### 2. nf_tables 事务完整阶段

见 04.3：解析校验（`nf_tables_cb[]` policy + 各 `.call`）→ 记入 trans 列表（`nft_trans_*_add`，`nf_tables_api.c:178,529`）→ 批尾 commit（`:10779`：校验 `:10003` → 分配 blob → 发布 blob 与翻转 `gencursor` `:10880` → 逐条生效加通知 → `nft_set_commit_update`/`nft_commit_notify`/`nf_tables_gen_notify` → 异步释放 `:10603`）或 abort（`:11161` 逆序撤销加 `synchronize_rcu` 加逆序释放）。各 `NFT_MSG_NEW*` abort 代码位置汇总：NEWTABLE `:11183`、NEWCHAIN `:11210`、NEWRULE `:11242`、NEWSET `:11265`、NEWSETELEM `:11288`、NEWOBJ `:11318`、NEWFLOWTABLE `:11333`（表格见 04.3）。

### 3. 四套裁决码对照表

| 体系 | 码 | 值 | 语义 | 终止遍历？ |
|---|---|---|---|---|
| netfilter（`uapi/linux/netfilter.h:11-17`） | `NF_DROP` | 0 | 丢弃，core 释放 skb，errno 可放高 16 位 | 终止 |
| | `NF_ACCEPT` | 1 | 放行，继续下一个钩子 | 不终止（遍历完才算放行） |
| | `NF_STOLEN` | 2 | 钩子接管 skb | 终止 |
| | `NF_QUEUE` | 3 | 交给用户态队列，队列号在高 16 位 | 终止（`NF_ACCEPT` 回来后从该钩子序号继续，`nfnetlink_queue.c:341-366`） |
| | `NF_REPEAT` | 4 | 重新调用本钩子 | 仅 nf_queue 重入有效；`nf_hook_slow` 里是 `WARN_ON_ONCE` |
| | `NF_STOP` | 5 | Deprecated，仅用户态兼容 | 无 |
| nf_tables（`uapi/.../nf_tables.h:56-69`） | `NFT_CONTINUE` | -1 | 继续本规则下一个表达式 | 不终止 |
| | `NFT_BREAK` | -2 | 终止本规则，进下一条规则 | 终止规则，不终止链 |
| | `NFT_JUMP` | -3 | 压栈跳到目标链，目标链走完/RETURN 回来继续 | 不终止（栈 16 层，`nf_tables.h:21`） |
| | `NFT_GOTO` | -4 | 不压栈跳到目标链 | 不终止；目标链走完后回到栈上一层或基链 policy |
| | `NFT_RETURN` | -5 | 回到栈顶链 | 终止当前链；栈空则用基链 policy |
| | 同时可携带 `NF_ACCEPT/DROP/QUEUE/STOLEN` | | 同 netfilter | 终止整个 `nft_do_chain`（`nf_tables_core.c:309-314`） |
| tc（`uapi/linux/pkt_cls.h:63-95`，`pkt_cls.h:12`） | `TC_ACT_UNSPEC` | -1 | 本分类器无结论，继续下一个 | 不终止 |
| | `TC_ACT_OK` | 0 | 放行 | 终止 |
| | `TC_ACT_RECLASSIFY` | 1 | 回到起点重新分类（有循环上限） | 重启 |
| | `TC_ACT_SHOT` | 2 | 丢弃 | 终止 |
| | `TC_ACT_PIPE` | 3 | 本动作完成，交给动作链下一个 | **唯一让动作链继续的码**（`act_api.c:1181`） |
| | `TC_ACT_STOLEN` | 4 | 动作已接管 skb | 终止（`dev.c:4502`） |
| | `TC_ACT_QUEUED` | 5 | 已排队 | 终止 |
| | `TC_ACT_REPEAT` | 6 | 重新执行同一动作（上限 32 次） | 重复 |
| | `TC_ACT_REDIRECT` | 7 | 重定向 | 终止 |
| | `TC_ACT_TRAP` | 8 | 硬件路径上送 CPU；软件路径等价 STOLEN | 终止 |
| | `TC_ACT_JUMP` / `TC_ACT_GOTO_CHAIN` | 扩展码（高 4 位 1/2） | 跳过 N 个动作 / 跳链 | 跳转 |
| | `TC_ACT_CONSUMED` | `VALUE_MAX+1`（内核私有） | 已被消耗 | 终止 |
| XDP（`uapi/linux/bpf.h:6547-6551`） | `XDP_ABORTED` | 0 | 程序错误，丢弃并触发 `trace_xdp_exception` | 终止 |
| | `XDP_DROP` | 1 | 丢弃 | 终止 |
| | `XDP_PASS` | 2 | 交给正常协议栈 | 终止（离开 XDP 层） |
| | `XDP_TX` | 3 | 从同一接口发回 | 终止 |
| | `XDP_REDIRECT` | 4 | 重定向（`bpf_redirect*`） | 终止 |

观察：`0` 在四套里意思不同（netfilter 的 DROP、tc 的 OK、XDP 的 ABORTED），所以任何跨体系的转换（如 `nft_do_chain` 返回的 `NF_*`、tc 里用 `TC_ACT_*`）都不能直接比较数值。nft 用负数、tc 用高位扩展，都是为了在同一个整型里并存「基础裁决」和「带参数的跳转」。未知 XDP 码一律按丢弃并警告处理（`filter.c:9284`、`dev.c:5581-5583`）。

## 本分区最值得产品化的 3 个形状及理由

1. **04.3 + 04.4 + 04.5：影子版本事务（trans 列表 + 代际位 + 批处理重放）**。填 README 里「跨步骤的补偿回滚」与「不可回滚副作用放提交之后」的空白：请求阶段只写影子版本（带 genmask 的对象 + trans 记账），commit 只做不可失败的翻转加通知，abort 靠对称撤销；`-EAGAIN` 整批重放处理需要先释放资源的场景。五要素齐全，机制边界清楚。弱点是跨子系统复现度只有 nf_tables 一处，需要说明这是标杆实现而非通用形状。
2. **04.9 + 04.10 + 04.12：声明式接口契约（policy 表 + 严格度分界 + 规格生成）**。填「对外接口的版本演进」：schema 约束声明在表里，`strict_start_type`/`resv_start_op` 把「旧字段宽松、新字段严格」的分界点写死，YAML 规格生成 policy/ops/uAPI/客户端/文档，生成物带水印。复现度高（291 个 policy 文件、58 个 family、30 个 spec、46 个生成文件）。弱点：防手改靠水印与评审，树内没有失败即报错的检查。
3. **04.2 + 04.6：规则表（表/链/规则/表达式）+ 加载期图校验**。填「规则表」空白：表达式作者只写 `eval/init/validate/dump`，引擎持有遍历、跳转栈、裁决分发，`validate` 回调让每个槽位自己声明对所处位置的约束，提交前统一跑图校验。若要更强的复现性，可并入 04.17（按 kind 注册 + 懒加载）作为配套的注册表基础设施。

备选：04.13 中立 IR（多前端单 IR 多后端，N×M 问题），可迁移性好，复现度高（4 个前端、40/51 个驱动），排在第 4。

## 没有把握或未完成的部分

- NEWTABLE 新建分支的 abort 细节（`nf_tables_api.c:11183` 之后）、`nft_trans_try_collapse` 精确行号（约 `:540`）未逐行读。
- `genmask` 在 `nf_tables.h` 的精确出现次数、`nft_set_elem_active` 等后端实现未读。
- 4 个未写 `protocol:` 的 spec 的默认协议未逐个核对。
- 树外 CI 是否检查生成物漂移无法确认；`MODULE_ALIAS_*` 与 kind 一致性的静态检查未找到（不确定是否存在）。
- `Documentation/networking/devlink/devlink-params.rst` 只确认存在「Configuration modes」章节，三种 cmode 的原文描述未逐字核对。
- 计数命令的抽查仅在 rtnl_link_ops（dummy/veth/vxlan）、Qdisc/act/cls（tbf/gact/flower）、nft 表达式（immediate/masq/limit）上做了具体命中核对，其余计数为 `rg -l` 文件数，未逐条抽样。
