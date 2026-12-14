# Zone 03：网络协议栈与网络设备

> 范围：`net/core/`、`net/socket.c`、`net/ipv4/`（af_inet、tcp*、ip_*、inet_connection_sock、protocol）、`net/xfrm/`、`net/ethtool/`；`include/linux/{netdevice,skbuff,ethtool}.h`、`include/net/{sock,tcp,protocol,dst_ops,dst,net_namespace,netdev_queues,netdev_lock,inet_connection_sock,neighbour}.h`；实现者 `drivers/net/{dummy,veth}.c`、`drivers/net/netdevsim/`、`drivers/net/ethernet/ethoc.c`；`Documentation/networking/{netdevices,napi,netdev-features,segmentation-offloads,statistics}.rst`、`Documentation/process/maintainer-netdev.rst`。
> 源码树：`../linux-7.0`（只读）。以下路径均相对源码树根。
> 实际读过的核心文件：`drivers/net/dummy.c`（全文）、`Documentation/process/maintainer-netdev.rst`（全文）、`Documentation/networking/netdevices.rst`（全文）、`include/net/netdev_queues.h`（全文）、`include/net/netdev_lock.h`（前 50 行）、`net/core/dev.c`（features / register / run_todo / free_netdev / napi / validate_xmit_skb 片段）、`net/core/net_namespace.c`（ops_init、register 片段）、`net/ethtool/netlink.{c,h}`、`net/ethtool/{coalesce,rings,features}.c` 片段、`net/ipv4/{tcp_cong,tcp_ulp,protocol,af_inet,tcp_cubic}.c` 片段、`net/ipv4/tcp.c` 的状态机片段、`net/xfrm/xfrm_state.c` 注册片段、`drivers/net/veth.c` 的 ndo/features 片段、`drivers/net/netdevsim/netdev.c` 的 ops 表、`drivers/net/ethernet/ethoc.c` 的 probe/poll/xmit。
> 未读或只扫过的：`tcp_input.c`/`tcp_output.c`/`tcp_timer.c`（只定位 `tcp_rcv_state_process`）、`gro.c`、`page_pool.c`、`neighbour.c`、`dst.c`、`skbuff.c`（只读 skb_push）。`netdev_lock.h` 与 `netdevsim/` 只读到够用为止。

## 概览表

| # | 形状实例 | 一句话本质 | 最强证据 | 复现计数 | 置信度 |
|---|---|---|---|---|---|
| 03.1 | 分级协议注册表 | 协议族 → (type,protocol) → proto → net_protocol，每级一张注册表，新协议只填一行表项 | `net/ipv4/af_inet.c:1167`、`net/socket.c:3211`、`net/ipv4/protocol.c:32` | `sock_register` 34 文件；`proto_register(` 76 处；`struct proto_ops` 定义 81 处 | 高 |
| 03.2 | 按名选择的可插拔策略 | 一个 ops 结构 + 名字 + `register/unregister`，运行时按名字/每 socket 绑定，带模块引用与权限位 | `include/net/tcp.h:1275`、`net/ipv4/tcp_cong.c:93`、`net/ipv4/tcp_ulp.c:59` | CC 19 文件；ULP 3 个实现 | 高 |
| 03.3 | 每命名空间实例 | 声明 `{init, exit, id, size}`，框架给每个 netns 分配/回收一份私有状态 | `include/net/net_namespace.h:459`、`net/core/net_namespace.c:120` | `register_pernet_*` 183 文件；定义 208 处 | 高 |
| 03.4 | 带预算的轮询批处理 | 中断只负责“调度”，工作在 `poll(budget)` 里按预算做，完成才开中断 | `net/core/dev.c:7695`、`Documentation/networking/napi.rst:63` | `netif_napi_add` 241 个 drivers/net 文件 | 高 |
| 03.5 | 特性协商流水线（声明-请求-修正-生效） | hw_features/wanted/features 三集合 + `ndo_fix_features`/`ndo_set_features` 两个槽，core 统一计算 | `net/core/dev.c:11003` | `ndo_fix_features` 65 文件、`ndo_set_features` 105 文件 | 高 |
| 03.6 | 软件回退：能力不足时 core 兜底 | 驱动只声明能力，没有的由 core 在出口 `validate_xmit_skb` 里用软件补 | `net/core/dev.c:4019` | 每个 ndo_start_xmit 驱动（493 文件）都走同一入口 | 高 |
| 03.7 | 发送队列停/醒的无锁协议 | 双水位 stop/start 阈值 + 内存屏障配对，封装成宏 | `include/net/netdev_queues.h:190-326` | 宏仅 18 个 drivers 文件使用，裸 stop/wake 395 个 | 高（形状）/ 低（采用率） |
| 03.8 | 设备生命周期状态机 + 对称回调 | `reg_state` 五态 + `ndo_init/uninit`、`ndo_open/stop`、`priv_destructor`、`needs_free_netdev` | `net/core/dev.c:11327`、`11687`、`12183` | 每个 net_device；`needs_free_netdev` 在 rtnl_link_ops 类驱动普遍 | 高 |
| 03.9 | 回调的锁上下文契约（RTNL / 实例锁 opt-in / RCU） | 每个回调在文档里标注同步规则；驱动以一个布尔 `request_ops_lock` 选择更细的锁 | `Documentation/networking/netdevices.rst:210-408`、`include/net/netdev_lock.h:28` | `request_ops_lock` 5 个文件；`netdev_(ops_)assert_locked` 17 个文件 | 高 |
| 03.10 | netlink 化命令表：一命令一行 ops | `ethnl_request_ops` 五个槽，GET/SET/通知的骨架全在 core | `net/ethtool/netlink.h:389`、`net/ethtool/netlink.c:496` | 26 个 ethnl 命令文件 | 高 |
| 03.11 | 能力声明 + core 校验 | 驱动用位掩码声明“我支持哪些参数”，core 在 SET 路径上拒绝其余 | `net/ethtool/coalesce.c:361-376`、`net/ethtool/common.c:922` | `supported_coalesce_params` 96 文件；`supported_ring_params` 11 文件 | 高 |
| 03.12 | 查找结果携带下一步动作 | 路由查找结果里直接存 `input`/`output` 函数指针与 `dst_ops` | `include/net/dst.h:39-40`、`net/ipv4/route.c:1666` | dst_ops 10 处，neigh_ops 7 处 | 中高 |
| 03.13 | 差异收敛到一张表（af_ops） | v4/v6 的差别只在一个 const 函数表里，连接对象持有表指针，运行时可换表 | `include/net/inet_connection_sock.h:35`、`net/ipv4/tcp_ipv4.c:2428` | 3 张 icsk af_ops；xfrm type/mode 同构 | 高 |
| 03.14 | 可否决的事件通知链 | `NETDEV_PRE_*` 事件让订阅者用 `notifier_to_errno` 否决动作 | `include/linux/netdevice.h:3145`、`net/core/dev.c:1689`、`9909` | `register_netdevice_notifier*` 161 文件 | 高 |
| 03.15 | 按职责拆分的 ops 表 + 声明式资源选型 | 新能力不再塞进 `net_device_ops`，而是独立的 ops 表；核心资源（统计）用枚举声明，由 core 分配 | `include/net/netdev_queues.h:102,159`、`include/linux/netdevice.h:1773` | 带 stat/queue ops 的驱动 11 文件 | 中 |
| 03.16 | 事务式配置 + 变更检测通知（种子外） | SET 先改副本 `cfg_pending`，成功才 swap；只有真改了才发通知 | `net/ethtool/netlink.c:877-940` | 16 个 ethtool 文件用 `ethnl_update_*` | 中 |
| 03.17 | 空对象填槽 `sock_no_*`（种子外） | 不支持的操作不留 NULL，填标准的拒绝实现 | `net/ipv4/af_inet.c:1066-1078` | 66 个文件使用 `sock_no_` | 中 |
| 03.18 | 每层私有暂存区 `skb->cb` + 尺寸守卫（种子外） | 载体上预留 48 字节“谁持有谁使用”，各层以类型别名读写，BUILD_BUG_ON 守尺寸 | `include/linux/skbuff.h:910-918`、`include/net/tcp.h:1059,1106` | 尺寸守卫 47 行 | 中 |

## 形状实例

### 03.1 分级协议注册表（Staged Protocol Registry）

- **本质**：协议接入栈不是改一个 switch，而是在多级注册表里各填一行：地址族表（`net_families[]`）→ 套接字类型+协议号表（`inetsw[]` 链表）→ `struct proto`（socket 层以下的方法与内存记账）→ 收包分派表（`inet_protos[256]`、`ptype`）。
- **内核里解决的问题**：新协议（SCTP、MPTCP、MCTP、AF_XDP……）要能不改核心代码就挂入；按 `socket(2)` 三元组与 IP 协议号分派。
- **骨架**（core 持有）：
  - `sock_register`：族号越界返回错误，重复注册返回 `-EEXIST`，RCU 发布 `net/socket.c:3211-3231`。
  - `inet_register_protosw`：不允许覆盖 `INET_PROTOSW_PERMANENT` 项，新项插在最后一个永久项之后 `net/ipv4/af_inet.c:1205-1250`；`inet_create` 按 `(type, protocol)` 在 `inetsw[]` 里查表（`net/ipv4/af_inet.c:280` 起的 `list_for_each_entry_rcu`）。
  - `inet_add_protocol` 用 `cmpxchg(NULL → prot)` 抢占以协议号为下标的槽，已占用返回 -1 `net/ipv4/protocol.c:32-37`；删除后 `synchronize_net()` `net/ipv4/protocol.c:50-57`。
  - 启动顺序固定写在 `inet_init`：先 `proto_register`（`net/ipv4/af_inet.c:1906`），再 `sock_register`（`:1926`），再 `inet_add_protocol`，再 `inet_register_protosw`，最后 `dev_add_pack`（`:2018`）——“对外可见”放在最后。
- **槽位**（贡献者填什么）：
  - `struct net_proto_family{family, create, owner}` `include/linux/net.h:231-235`；
  - `struct proto_ops`（用户态系统调用侧：bind/connect/accept/poll/ioctl…）`include/linux/net.h:160`；
  - `struct proto`（协议内部侧：close/connect/init/destroy/setsockopt/内存记账指针）`include/net/sock.h:1286`；
  - `struct inet_protosw{type, protocol, prot, ops, flags}` `include/net/protocol.h`（`list` 之后的字段，read 到）；
  - `struct net_protocol{handler, err_handler, flags}`。

```c
/* net/ipv4/af_inet.c:1167-1175 */
static struct inet_protosw inetsw_array[] =
{
	{
		.type =       SOCK_STREAM,
		.protocol =   IPPROTO_TCP,
		.prot =       &tcp_prot,
		.ops =        &inet_stream_ops,
		.flags =      INET_PROTOSW_PERMANENT |
			      INET_PROTOSW_ICSK,
	},
```

- **不变式 / 唯一写法规则**：
  1. 每个 `proto_ops` 的每个槽都必须有值，不支持的填 `sock_no_*`（见 03.17）。
  2. 先注册底层表（`proto_register`）再注册上层入口，最后才让包进入（`dev_add_pack`）：`inet_init` 的顺序即规则。
  3. 注销必须经过一个 RCU 宽限期，否则回调可能还在跑：`inet_del_protocol` 里的 `synchronize_net()`。
  4. 永久项不可覆盖/注销：`INET_PROTOSW_PERMANENT` `net/ipv4/af_inet.c:1222-1226`。
- **强制手段**：类型（`const` 表、函数指针签名）；运行时返回错误（`-EEXIST`、`-ENOBUFS`）；`pr_crit`/`pr_err`；没有静态检查能保证“每个槽都填了”。
- **典型实现者**：TCP（`net/ipv4/tcp_ipv4.c:3416` 的 `tcp_prot`，`net/ipv4/af_inet.c:1066` 的 `inet_stream_ops`）；`inet_family_ops` `net/ipv4/af_inet.c:1158`；`ip_packet_type`（`type=ETH_P_IP, func=ip_rcv`）`net/ipv4/af_inet.c:1890-1894`。
- **复现计数**：`rg -l "[^_]sock_register\(" --glob '*.c' .` = 34；`rg "proto_register\(" --glob '*.c' . | wc -l` = 76；`rg "struct proto_ops \w+ ?(__ro_after_init)? ?= \{" --glob '*.c' . | wc -l` = 81；`dev_add_pack(` 35 文件；`inet_add_protocol|inet6_add_protocol` 33 处。抽查 `sock_register`：本次只打开了 `net/socket.c:3211` 的定义与 `net/ipv4/af_inet.c:1926` 的调用；34 文件为文本匹配，未逐一确认，可能含少量同名辅助函数。
- **7.0 现状**：`dev_add_pack` 增加了 `list_func`（批量收包）`include/linux/netdevice.h:2944`；`struct net_hotdata` 里存放 `tcp_protocol/udp_protocol` 实例（`net/ipv4/af_inet.c:1939-1953`）——热路径指针被搬进专用结构。
- **业务类比**（猜想）：多渠道接入。“渠道类型 × 业务码 → handler”的路由表，每个渠道一行声明；重复注册报错、核心渠道不可覆盖、上线（对外暴露）放最后一步。填补“按 key 选择实现的注册表”空白。
- **与其它形状的关系**：03.2 是它的“按名字、可热插拔”变体；03.13 是 `proto` 之下的 v4/v6 分叉。
- **置信度**：高。遗留：`proto_register` 内部的 slab 创建、`sk_alloc` 如何使用 `proto` 未读。

### 03.2 按名选择的可插拔策略（Named Pluggable Policy）

- **本质**：一个 ops 结构 = 名字 + 必填/选填回调 + `owner` 模块；`register` 进全局链表，运行时按名字选，每个连接可单独切换，注册表项携带权限位。
- **内核里解决的问题**：TCP 拥塞算法（Reno/Cubic/BBR/DCTCP…）、TCP 上层协议（TLS、espintcp、MPTCP subflow）都是策略，需要热插拔、可按连接选择、受权限控制。
- **骨架**：
  - 注册：`tcp_register_congestion_control` 先 `tcp_validate_congestion_control`（必填：`ssthresh`、`undo_cwnd`、`cong_avoid` 或 `cong_control` 二选一）`net/ipv4/tcp_cong.c:78-90`，再以名字哈希生成 key，重复则 `-EEXIST`，`list_add_tail_rcu` `net/ipv4/tcp_cong.c:93-116`。
  - 注销：`list_del_rcu` + `synchronize_rcu()`，注释明说靠模块引用计数保证“还有 socket 在用就不能卸载” `net/ipv4/tcp_cong.c:124-139`。
  - 按连接切换：`tcp_set_congestion_control` 先找（可按需 `request_module("tcp_%s")`，`tcp_ca_find_autoload` `net/ipv4/tcp_cong.c:52-59`），`TCP_CONG_NON_RESTRICTED` 位没置位且无 `CAP_NET_ADMIN` 返回 `-EPERM`，`bpf_try_module_get` 失败返回 `-EBUSY`，然后 `tcp_reinit_congestion_control` `net/ipv4/tcp_cong.c:412-444`。
  - ULP 同构：`tcp_register_ulp` `net/ipv4/tcp_ulp.c:59-71`；`__tcp_ulp_find_autoload` 里 `request_module("tcp-ulp-%s")` `net/ipv4/tcp_ulp.c:44`；`__tcp_set_ulp` 先检查已绑定 `-EEXIST`、监听态且无 `clone` 则 `-ENOTCONN`、再 `ulp_ops->init` `net/ipv4/tcp_ulp.c:130-155`。
- **槽位**：`struct tcp_congestion_ops` 回调 `include/net/tcp.h:1275-1334`（必填/选填在注释里逐个标 `(required)`/`(optional)`）；`flags`（`TCP_CONG_NON_RESTRICTED` 等）`include/net/tcp.h:1227`；`char name[TCP_CA_NAME_MAX]` 名字上限 16 `include/net/tcp.h:1220`。

```c
/* net/ipv4/tcp_cubic.c:478-488 */
static struct tcp_congestion_ops cubictcp __read_mostly = {
	.init		= cubictcp_init,
	.ssthresh	= cubictcp_recalc_ssthresh,
	.cong_avoid	= cubictcp_cong_avoid,
	.set_state	= cubictcp_state,
	.undo_cwnd	= tcp_reno_undo_cwnd,
	.cwnd_event	= cubictcp_cwnd_event,
	.pkts_acked     = cubictcp_acked,
	.owner		= THIS_MODULE,
	.name		= "cubic",
};
```

- **不变式 / 唯一写法规则**：
  1. 必填槽缺失 → 注册期失败（`tcp_validate_congestion_control`，不是运行期）。
  2. `ca` 的私有数据尺寸有上限，用 `BUILD_BUG_ON(sizeof(struct bictcp) > ICSK_CA_PRIV_SIZE)` 在构建期守 `net/ipv4/tcp_cubic.c:508`。
  3. 卸载安全靠 `owner` 引用计数 + RCU，而不是调用者自己同步。
  4. 能不能被普通用户选用是策略自带的属性（flag），不是调用点上的 if。
- **强制手段**：注册时校验、`BUILD_BUG_ON`、`-EPERM/-EBUSY`、模块引用计数；`WARN_ON_ONCE` 在 ULP 列表打印处 `net/ipv4/tcp_ulp.c:97`。
- **典型实现者**：`tcp_cubic.c:478`；`tcp_bbr.c`、`tcp_dctcp.c:251`（同文件两个 ops：`dctcp`、`dctcp_reno`）；ULP：`net/xfrm/espintcp.c:588`、`net/tls/tls_main.c:1255`、`net/mptcp/subflow.c:2170`。
- **复现计数**：`rg -l "tcp_register_congestion_control\(" --glob '*.c' .` = 19 文件（含 core 自身与 bpf 入口）；`rg "^(static )?struct tcp_congestion_ops \w+ ?(__read_mostly)? ?= \{" --glob '*.c' net | wc -l` = 19 个静态定义；`tcp_register_ulp(` 3 个实现（tls、espintcp、mptcp subflow）。抽查 3 条：westwood（`tcp_westwood.c:279`）、dctcp（`:251`）、yeah（`:208`）都是真实 ops 定义。ULP 只有 3 例，这一子形状在内核里“同一子系统内 3 个互相独立的实现者”，勉强达标，但独立子系统数是 3（tls/xfrm/mptcp）。
- **7.0 现状**：BPF `struct_ops` 也能注册拥塞算法（`net/ipv4/bpf_tcp_ca.c:240` 调用 `tcp_register_congestion_control`）；有 `tcp_update_congestion_control`（原地替换）`include/net/tcp.h:1338`；per-netns 的默认算法（`tcp_set_default_congestion_control(struct net *, ...)` `net/ipv4/tcp_cong.c:281`）——策略表 + pernet 默认值叠加。
- **业务类比**（猜想）：定价/风控/路由策略。每个策略一个对象，按名字（或租户配置）选；必填方法注册期校验；“受限策略需特权”做成策略自身的 flag。覆盖“槽位上的权限钩子”与“按 key 选择实现的注册表”两个空白。
- **与其它形状的关系**：03.1 的按名版本；与 03.3 叠加得到“每租户默认策略”。
- **置信度**：高。遗留：`tcp_reinit_congestion_control`（`net/ipv4/tcp_cong.c:250`）内部的切换细节未读。

### 03.3 每命名空间实例（Per-Tenant State via pernet_operations）

- **本质**：子系统声明 `{init, exit, id, size}`，框架在每个 netns 创建/销毁时自动分配私有状态、调用 init/exit；访问用 `net_generic(net, id)`。
- **内核里解决的问题**：容器/多租户隔离——每个网络命名空间都需要一份路由表、sysctl、socket 表等。
- **骨架**：
  - `ops_init`：若有 `id` 则 `kzalloc(ops->size)` 并挂到 `net->gen`，再调 `init`；失败回滚 `ng->ptr[*ops->id] = NULL` 并 `kfree` `net/core/net_namespace.c:120-152`。
  - 注册时对已存在的所有 netns 补跑 `init`，失败则撤销 `net/core/net_namespace.c:1305-1331`。
  - 注册入口分两种：`register_pernet_subsys`（`:1432`）与 `register_pernet_device`（`:1478`）；`include/net/net_namespace.h:494-504` 注释说明：设备类要先于子系统被清理。
  - 退出阶段分四个钩子 `pre_exit → (RCU 宽限期) → exit / exit_batch`，另有 `exit_rtnl` 在持 RTNL 时调用 `include/net/net_namespace.h:483-491`；注释要求“阻塞式 RCU 的退出逻辑用 `exit_batch`，一批 netns 只等一个宽限期” `:472-477`。
- **槽位**：`init`、`pre_exit`、`exit`、`exit_batch`、`exit_rtnl`、`id`、`size` `include/net/net_namespace.h:459-492`。

```c
/* net/ipv4/ip_gre.c:1085-1090 */
static struct pernet_operations ipgre_net_ops = {
	.init = ipgre_init_net,
	.exit_rtnl = ipgre_exit_rtnl,
	.id   = &ipgre_net_id,
	.size = sizeof(struct ip_tunnel_net),
};
```

- **不变式**：
  1. 私有指针在 netns 存活期内不得更改，不得私自长期持有 `net_generic` 返回的对象 `include/net/netns/generic.h:22-23`（第 3、4 条规则）。
  2. init/exit 可以并行调用，共享资源需自己加锁 `include/net/net_namespace.h:461-471`。
  3. 有阻塞同步需求的 exit 必须写成 `exit_batch`。
- **强制手段**：规则只在注释里；`const size_t size` 与 `unsigned int * const id` 的类型限制；`lockdep`（`pernet_ops_rwsem`）。没有编译期检查“你是否忘了 exit”。
- **典型实现者**：`tcp_sk_ops` `net/ipv4/tcp_ipv4.c:3639-3643`（`init/exit/exit_batch`，无 id）；`ipgre_net_ops`（有 id/size）；`xfrm_net_ops` `net/xfrm/xfrm_policy.c:4369-4372`。
- **复现计数**：`rg -l "register_pernet_(subsys|device)\(" --glob '*.c' . | wc -l` = 183；`rg "struct pernet_operations \w+ ?(__net_initdata|__read_mostly)? ?= \{" --glob '*.c' . | wc -l` = 208；`net_generic(` 636 行。抽查 3 条均为 `pernet_operations`。
- **7.0 现状**：新增 `exit_rtnl` 钩子（把“持 RTNL 批量删设备”收进框架）`include/net/net_namespace.h:487-489`；`ip_gre.c` 已用它。趋势是 RTNL 逐步变成 per-netns（`dummy.c:177` 用 `rtnl_net_lock(&init_net)`）。
- **业务类比**（猜想）：多租户 SaaS。每租户一份“模块私有状态”，模块声明 `{init, exit, id, size}`，租户创建/销毁时框架调用；分阶段退出（先下线入口，再等在途请求结束，再释放）。填补“多租户”与“对象生命周期”空白。
- **与其它形状的关系**：与 03.8（设备生命周期）嵌套——设备要先于子系统被销毁；与 03.2 叠加为“租户级默认策略”。
- **置信度**：高。

### 03.4 带预算的轮询批处理（Budgeted Poll）

- **本质**：中断处理函数只做“调度”（`napi_schedule`）；真正的收包在 `poll(napi, budget)`，处理不超过 `budget` 个，没处理完返回 `budget`，处理完调用 `napi_complete_done` 并仅在成功后才重新开中断。
- **内核里解决的问题**：高包率下避免中断风暴，同时保证软中断公平（一轮不能占满 CPU）。
- **骨架**：
  - `net_rx_action`：全局预算 `netdev_budget` 与时间片 `netdev_budget_usecs`，`budget -= napi_poll(...)`，用尽或超时就 break `net/core/dev.c:7890-7935`。
  - `__napi_poll`：只在 `NAPI_STATE_SCHED` 置位时才调 `n->poll(n, weight)`；`work > weight` 报错“exceeding its budget”；`work == weight` 才由 core 接管重排队 `net/core/dev.c:7695-7765`。
  - `napi_complete_done` 负责摘下调度状态、处理 GRO 刷新超时与 hardirq 推迟 `net/core/dev.c:6750-`。
  - 默认权重 `NAPI_POLL_WEIGHT 64` `include/linux/netdevice.h:2806`；`netif_napi_add` 不再要求驱动传权重 `include/linux/netdevice.h:2835`。
- **槽位**：`int poll(struct napi_struct *, int budget)` + 在 probe 里 `netif_napi_add(dev, &napi, poll)`。
- **不变式**（`Documentation/networking/napi.rst:63-98`）：Rx 最多处理 `budget` 个；Tx 完成不受预算限制，但 `budget==0` 时不得碰 XDP/page_pool；处理满预算必须返回恰好 `budget`；完成时才 `napi_complete_done`；`budget==0` 绝不能调 `napi_complete_done`；“刚好处理完且正好用满预算”要么不调完成要么返回 `budget-1`。
- **强制手段**：运行时 `netdev_err_once`（`dev.c:7716`）、`pr_warn_once`（预算耗尽后又被调度，`dev.c:7752`）、文档。没有静态检查。
- **典型实现者**：`drivers/net/ethernet/ethoc.c:608`（`ethoc_poll`，`:618` 调 `napi_complete_done` 后才 `ethoc_enable_irq`）、`:1227` 的 `netif_napi_add`；veth 的 `veth_napi_enable`（`drivers/net/veth.c:1522-1536`）。
- **复现计数**：`rg -l "netif_napi_add" --glob '*.c' drivers/net | wc -l` = 241；`rg -l "napi_complete_done" --glob '*.c' drivers/net | wc -l` = 213。
- **业务类比**（猜想）：批处理消费者。事件到达只“登记”，worker 每轮按配额处理；满配额返回“还有”，处理完才重新订阅事件。覆盖“配额与背压”空白。
- **与其它形状的关系**：03.7（TX 停/醒）的唤醒就在 poll 里；03.4 的预算与 03.5 的 GRO 合并耦合。
- **置信度**：高。是否值得“产品化”取决于业务里是否有“推 → 拉切换”场景，偏底层。

### 03.5 特性协商流水线（Feature Negotiation Pipeline）

- **本质**：设备能力 = 四个位集（`hw_features`/`wanted_features`/`features` + 继承掩码）；用户只改“期望”，core 负责 “期望 → 驱动修正 → core 修正 → 通知驱动应用 → 提交”。
- **内核里解决的问题**：数百种 NIC 能力（校验和、TSO、GRO、VLAN 卸载……）之间存在依赖，用户请求、上下层设备（bond/vlan）和驱动状态会同时影响“最终生效集合”。
- **骨架**：见本文末“特性协商完整流程”。核心函数是 `__netdev_update_features` `net/core/dev.c:11003-11095`。
- **槽位**：`ndo_fix_features(dev, features)`（“无状态，不修改硬件”）与 `ndo_set_features(dev, features)`（“让硬件匹配”）`include/linux/netdevice.h:1280-1288,1561-1564`；声明字段 `hw_features/wanted_features/vlan_features/hw_enc_features/mpls_features` `include/linux/netdevice.h:2222-2226`。
- **不变式**（`Documentation/networking/netdev-features.rst`）：`hw_features` 在 `ndo_init` 设置后不再变（`:24-26`）；`features` 只由 core 改，或 `ndo_set_features` 的错误路径（`:29-31`）；`ndo_fix_features` 必须无状态、可被反复调用（`:81-83`）、不得改 `NETIF_F_SOFT_FEATURES`/`NEVER_CHANGE`；重算触发只有三种：注册时、用户请求、驱动调 `netdev_update_features`（持 RTNL）（`:56-59`）；不要在 `ndo_*_features` 里再调 `netdev_update_features`（`:64-67`）。
- **强制手段**：`ASSERT_RTNL()` + `netdev_ops_assert_locked(dev)` `net/core/dev.c:11009-11010`；`netdev_fix_features` 在 core 里强制依赖（TSO 需要 SG、`HW_CSUM` 与 `IP_CSUM` 不得并存等）`net/core/dev.c:10904-`；`BUILD_BUG_ON(sizeof(netdev_features_t)*8 < NETDEV_FEATURE_COUNT)` `net/core/dev.c:11331-11332`；`ndo_set_features` 失败只记日志。
- **典型实现者**：dummy（只声明，不实现两个槽）`drivers/net/dummy.c:115-120`；veth（`veth_fix_features` 在对端装了 XDP 时去掉 GSO、`veth_set_features` 在 GRO 变化时开关 NAPI）`drivers/net/veth.c:1497-1536`；`e1000`（`drivers/net/ethernet/intel/e1000/e1000_main.c:836-837`）。
- **复现计数**：`rg -l "\.ndo_fix_features" --glob '*.c' . | wc -l` = 65；`\.ndo_set_features` = 105。抽查 veth/e1000/netdevsim（后者只有 set，`netdevsim/netdev.c:660`）。
- **业务类比**（猜想）：配置/开关生效计算。“用户想要的开关”、“规则引擎修正（依赖/互斥）”、“上下游约束”、“落地并回读生效值”。覆盖“规则表”空白：`netdev_fix_features` 是一张内置的依赖规则表。
- **与其它形状的关系**：03.6 在发送时按“最终生效集合”决定软件回退；03.16 的 SET 骨架同样先算再提交。
- **置信度**：高。

### 03.6 软件回退（Software Fallback at the Exit Gate）

- **本质**：协议层始终可以按“最强能力”构造大包（GSO/CHECKSUM_PARTIAL）；出口 `validate_xmit_skb` 对照设备生效能力，不足则由 core 用软件补齐（分段、线性化、补校验和）。
- **骨架**：`validate_xmit_skb` `net/core/dev.c:4019-4076`：`netif_skb_features`（算本包的有效能力，包括隧道、VLAN、`ndo_features_check`）`:3846-3872`；`netif_needs_gso` → `skb_gso_segment`（软件分段）`:4036-4039`；否则线性化与 `skb_csum_hwoffload_help` 补校验和 `:4048-4065`；最后 XFRM `:4067`；失败统一 `kfree_skb` 并记 `tx_dropped`。判定函数 `netif_needs_gso` `include/linux/netdevice.h:5437-5443`。
- **槽位**：驱动只通过 `features` 声明；可选 `ndo_features_check`（按具体包再收窄；veth 直接用 `passthru_features_check` `drivers/net/veth.c:1714`）。
- **不变式**：驱动不应假设收到的 skb 一定符合自己没声明的能力；有 `NETIF_F_TSO` 必须有 SG 与校验和能力（由 `netdev_fix_features` 保证）。
- **强制手段**：core 在统一出口强制执行；驱动没有“绕过”的入口。
- **复现计数**：这是一个入口，所有 `ndo_start_xmit` 实现（`rg -c "\.ndo_start_xmit" --glob '*.c' . | wc -l` = 493 文件）共享。`skb_checksum_help` `net/core/dev.c:3568`。
- **业务类比**（猜想）：下游能力不足时由网关降级——“上游按最强契约产出，出口统一适配，不允许下游自己写降级”。
- **置信度**：高；作为独立产品化形状偏弱（是 03.5 的下半场）。

### 03.7 发送队列停/醒的无锁双水位协议（Lockless Stop/Wake）

- **本质**：xmit 侧“可能满了就 stop，再检查一次有没有空间”，完成侧“释放后检查是否该 wake”，两侧通过配对屏障避免“队列永远停住”；core 把正确写法封装成宏。
- **骨架**：`netif_txq_try_stop`（stop → `smp_mb__after_atomic()` → 复查 → 必要时 start）`include/net/netdev_queues.h:217-237`；`netif_txq_maybe_stop`（返回 0 已停/1 未停/-1 抢回）`:258-266`；`__netif_txq_completed_wake`（先向 BQL 报告并借用其屏障，再判断是否唤醒）`:301-323`；`netif_subqueue_*` 变体 `:330-374`；BQL：`netdev_tx_sent_queue` `include/linux/netdevice.h:3811`、`netdev_tx_completed_queue` `:3893`。
- **槽位**：驱动提供 `get_desc`（当前空闲描述符数的表达式）、`stop_thrs`、`start_thrs`；xmit 调 `maybe_stop`，poll 完成调 `completed_wake`。
- **不变式**（文件头 DOC `include/net/netdev_queues.h:190-215`）：不能有并发 stop，也不能有并发 wake（单生产者单消费者）；stop 在 xmit 里，wake 在 NAPI poll 里；调用宏前所有环索引必须已更新；宏参数会被多次求值；`get_desc` 必须每次返回最新值；仍须在 xmit 开头检查环满（宏不防止环满时的假唤醒）。
- **强制手段**：只有注释与宏本身（把屏障位置固化）；`NETDEV_TX_BUSY` 在文档里被定义为“通常是 bug”`Documentation/networking/netdevices.rst:279-282`。
- **典型实现者**：`drivers/net/can/rockchip/rockchip_canfd-tx.c:78,135` + `-rx.c:126`；`drivers/net/can/kvaser_pciefd/kvaser_pciefd_core.c:773,807`；`drivers/net/ethernet/intel/idpf/idpf_txrx.c`、`realtek/r8169_main.c`（由 `rg -l` 列出）。
- **复现计数**：宏用户 `rg -l "netif_txq_maybe_stop|netif_txq_completed_wake|netif_subqueue_maybe_stop|netif_subqueue_completed_wake|netif_txq_try_stop|netif_subqueue_try_stop" --glob '*.c' drivers | wc -l` = 18；裸写法 `rg -l "netif_stop_queue\(|netif_stop_subqueue\(|netif_tx_stop_queue\(" --glob '*.c' drivers | wc -l` = 395。例：`ethoc.c:919` 直接 `netif_stop_queue`，唤醒在 `:545,:743,:992`，没有复查-屏障配对。**形状有了，但存量几乎没迁移**。
- **业务类比**（猜想）：容量/配额的“水位线”——生产者超过高水位就暂停，消费者降到低水位才唤醒，且停与醒之间有“复查”避免丢唤醒；封装成一个宏/函数而非让每个业务各写一遍。覆盖“配额与背压”。
- **与其它形状的关系**：与 03.4（唤醒发生在 poll 内）、03.9（上下文限制）相关。
- **置信度**：高（形状），“存量几乎都是旧写法”这一点说明封装的价值与迁移成本。

### 03.8 设备生命周期状态机 + 对称回调（Registration Lifecycle）

- **本质**：`net_device` 有明确状态 `reg_state`；core 持有“分配 → 初始化 → 注册 → 可见 → 注销 → 等引用归零 → 析构 → 释放”的全部控制流，驱动只填对称的回调对。
- **骨架**：
  - 状态枚举 `NETREG_UNINITIALIZED/REGISTERED/UNREGISTERING/UNREGISTERED/RELEASED`（另有 `NETREG_DUMMY`）`include/linux/netdevice.h:1779-1785`。
  - `register_netdevice`：`ASSERT_RTNL`、`BUG_ON(dev->reg_state != NETREG_UNINITIALIZED)` `net/core/dev.c:11327-11340`；`ethtool_check_ops` `:11343`；调 `ndo_init` `:11364-11365`；`NETDEV_POST_INIT` 通知可否决 `:11436`；`reg_state = REGISTERED` 在 `netdev_lock` 下写 `:11444`；之后 `__netdev_update_features` `:11451`；`NETDEV_REGISTER` 通知 `:11479`，被否决则 `needs_free_netdev=false` 并回滚 `:11484`；错误展开链里调 `ndo_uninit` 与 `priv_destructor` `:11505-11508`。
  - 注销：`unregister_netdevice_many_notify` 里 `BUG_ON(reg_state != REGISTERED)` `:12382`，置 `UNREGISTERING` `:12407`，调 `ndo_uninit` `:12451`。
  - 延后阶段：`netdev_run_todo` 先 `rcu_barrier`，置 `UNREGISTERED` `:11722`，`netdev_wait_allrefs_any` 等引用归零 `:11729`，再 `priv_destructor` + `needs_free_netdev` 时 `free_netdev` `:11740-11743`。
  - `free_netdev`：若还在 `UNREGISTERING` 则只置 `needs_free_netdev` 推迟 `:12191-12194`；`BUG_ON(reg_state != UNREGISTERED)` 后置 `RELEASED` `:12233-12234`。
- **槽位**：`ndo_init/ndo_uninit`（注册/注销时在 RTNL 下，`init` 运行在设备可见之前，`uninit` 在关闭之后）`Documentation/networking/netdevices.rst:174-183`；`ndo_open/ndo_stop`；`priv_destructor`、`needs_free_netdev` 两个字段（`netdevices.rst:94-172`）；没有“构造函数回调”——驱动在分配后、注册前自己构造 `:157-158`。
- **不变式**：
  1. 所有初始化在 `register_netdev` 之前完成，因为注册后用户立刻可操作 `netdevices.rst:74-77`。
  2. `register_netdevice` 失败时 core 会调 `priv_destructor`，驱动此时仍要自己 `free_netdev` `:136-137,160-164`。
  3. `needs_free_netdev` 仅在注册成功后生效 `:160-164`。
  4. 由 `rtnl_link_ops` 创建的设备，驱动不得自己 `free_netdev` `:171-172`。
  5. 内存必须用 `alloc_netdev_mqs` 系列分配，因为设备对象的生命期长于模块 `:13-19`。
- **强制手段**：`BUG_ON`/`WARN` 在状态转换点；`netdev_WARN(dev, "run_todo but not unregistering\n")` `:11715-11716`；`netdev_reg_state()` 在日志里打印状态 `include/linux/netdevice.h:5613-5623`；`SET_NETDEV_DEVLINK_PORT` 用 `WARN_ON(reg_state != NETREG_UNINITIALIZED)` 强制“只能注册前设置” `:2594`。
- **典型实现者**：dummy（`needs_free_netdev=true` + `rtnl_link_ops`）`drivers/net/dummy.c:107,139-143`；ethoc（`register_netdev` / `unregister_netdev` + `free_netdev`）`drivers/net/ethernet/ethoc.c:1231,1271-1272`；veth。
- **复现计数**：`netdev_ops` 定义 540 处（`rg "struct net_device_ops \w+ ?(__read_mostly|__initconst)? ?= \{" --glob '*.c' . | wc -l`）；`rtnl_link_ops` 定义 52 处。
- **业务类比**（猜想）：订单/资源对象的生命周期——状态由框架持有，业务方只填“创建时/销毁时”这对回调；“对外可见必须是最后一步”“失败回滚由框架调析构”。填补“对象生命周期”空白，且与已有 statemachine 形状互补：这里是**对象级强制状态序列**（非业务流程）。
- **与其它形状的关系**：03.3（netns 退出时要销毁设备）；03.14（注册/注销时发通知）；03.9（状态字段受锁保护：`reg_state` 属“simply protected by the instance lock” `include/linux/netdevice.h:2555`）。
- **置信度**：高。

### 03.9 回调的锁上下文契约（Callback Lock Contract + Opt-in Instance Lock）

- **本质**：每个回调的调用上下文（锁、可否睡眠、BH 状态）写在文档里；默认 RTNL；驱动用一个布尔值（或实现某类 ops）选择把整个 ops 面改到 per-netdev 实例锁；数据路径只用 RCU/原子。
- **骨架**：
  - 判定：`netdev_need_ops_lock` = `request_ops_lock || queue_mgmt_ops || net_shaper_ops` `include/net/netdev_lock.h:28-37`；`netdev_lock_ops/unlock_ops` 条件加锁 `:39-49`；`netdev_ops_assert_locked` `:67`；`netdev_lockdep_set_classes` `:113`。
  - core 调用点统一包装：`ethnl_default_doit` 里 `rtnl_lock(); netdev_lock_ops(dev); ...` `net/ethtool/netlink.c:527-533`；`__netdev_update_features` 里断言 `net/core/dev.c:11009-11010`。
  - 同步规则表：`ndo_open/stop`（RTNL，加实例锁若 ops-locked）、`ndo_get_stats`（RCU，原子上下文）、`ndo_start_xmit`（`__netif_tx_lock`，`lltx` 时驱动自锁，且“deprecated”）、`ndo_tx_timeout`、`ndo_set_rx_mode`（`netif_addr_lock`，BH 禁用）、`napi->poll`（`NAPI_STATE_SCHED` 位，softirq）`Documentation/networking/netdevices.rst:210-315`。
  - 实例锁规则：`dev_xxx/netdev_xxx` 自己拿锁，`netif_xxx` 假设已持锁 `:338-343`；锁顺序“在 rtnl_lock 之后拿” `include/linux/netdevice.h:2564`；字段按“simply / double / ops / double-ops protected”分类标注 `include/linux/netdevice.h:2536-2562`。
  - 通知器也有锁约定：`NETDEV_XDP_FEAT_CHANGE` 总在实例锁下；ops-locked 设备的 `CHANGE/REGISTER/UP` 在锁下，`UNREGISTER` 不在 `netdevices.rst:383-408`。
- **槽位**：`dev->request_ops_lock = true;` `include/linux/netdevice.h:2523-2526`；或提供 `queue_mgmt_ops`/`net_shaper_ops`；以及 `netdev_lockdep_set_classes(dev)`。
- **不变式**：持锁面由“驱动所属类别”唯一决定；新代码应使用 `netif_*`（假设已持锁）或 `netdev_*`（自己拿）二选一；`dev->lltx` 对新驱动禁用（`netdevices.rst:271-272`）。
- **强制手段**：lockdep（`netdev_lockdep_set_classes` 配 lock class），`netdev_ops_assert_locked` 运行时断言，文档表；没有编译期标注（不像 sparse `__must_hold`）。
- **典型实现者**：dummy `drivers/net/dummy.c:73,108`；mlx5 `drivers/net/ethernet/mellanox/mlx5/core/en_main.c:5686`；bnge `…/broadcom/bnge/bnge_netdev.c:2788`。
- **复现计数**：`rg -c "request_ops_lock" --glob '*.c' . | wc -l` = 5 文件（命中含 dummy、mlx5 的三个、bnge；仍是少数，属于迁移中的新机制）；`netdev_ops_assert_locked|netdev_assert_locked` 在 `net` 与 `drivers/net` 共 17 个文件。
- **7.0 现状**：`netdevices.rst:332-336` 明说“将来会有驱动完全脱离 rtnl_lock 的选项”；文档要求“凡在通知器里对加锁做了明确假设，请更新文档”`:406-408`。趋势：全局大锁 → per-netns RTNL → per-netdev 实例锁，增量迁移。
- **业务类比**（猜想）：“回调执行上下文”声明——每个插件槽位标注“在事务内/外、能否阻塞、持什么锁”，用一个布尔选择更细粒度的隔离；填补“槽位上的权限钩子”之外的“槽位上的上下文契约”。
- **置信度**：高。遗留：`request_ops_lock` 使用的 5 文件是 `rg -c` 的“有命中的文件数”，不含 `queue_mgmt_ops` 驱动。

### 03.10 netlink 化命令表：一命令一行（`ethnl_request_ops`）

- **本质**：每个 ethtool 命令写一个 `ethnl_request_ops`，其中 4 个函数槽（`parse_request`、`prepare_data`、`reply_size`、`fill_reply`，可选 `cleanup_data`）+ SET 侧两个槽（`set_validate`、`set`）+ 通知号；GET、DUMP、SET、通知广播的骨架全在 core。
- **骨架**：
  - 命令号 → ops 表 `ethnl_default_requests[]` `net/ethtool/netlink.c:378-423`（索引为消息号，缺项时 `WARN_ONCE("cmd %u has no ethnl_request_ops")` `:508`）。
  - GET：`ethnl_default_doit` 分配 req/reply 内存 → 解析头 → 持 RTNL 与实例锁调 `prepare_data` → `reply_size` → 构造 skb → `fill_reply`，并 `WARN_ONCE` 校验“预估长度 ≥ 实际写入” `net/ethtool/netlink.c:496-570`。
  - SET：`ethnl_default_set_doit` 见 03.16。
  - 运行时电源/存在性包装：`ethnl_ops_begin/complete`（`pm_runtime_get_sync`，设备不在位或 `reg_state >= UNREGISTERING` 返回 `-ENODEV`，再调驱动可选 `begin/complete`）`net/ethtool/netlink.c:90-130`。
- **槽位**：`struct ethnl_request_ops` `net/ethtool/netlink.h:389-415`。

```c
/* net/ethtool/rings.c:308-322 */
const struct ethnl_request_ops ethnl_rings_request_ops = {
	.request_cmd		= ETHTOOL_MSG_RINGS_GET,
	.reply_cmd		= ETHTOOL_MSG_RINGS_GET_REPLY,
	.hdr_attr		= ETHTOOL_A_RINGS_HEADER,
	.req_info_size		= sizeof(struct rings_req_info),
	.reply_data_size	= sizeof(struct rings_reply_data),

	.prepare_data		= rings_prepare_data,
	.reply_size		= rings_reply_size,
	.fill_reply		= rings_fill_reply,

	.set_validate		= ethnl_set_rings_validate,
	.set			= ethnl_set_rings,
	.set_ntf_cmd		= ETHTOOL_MSG_RINGS_NTF,
};
```

- **不变式**：`reply_size` 要给出上界；`prepare_data` 在锁内收集数据，`fill_reply` 在锁外只做序列化（`netlink.c:527-533` 的锁区间只包 `prepare_data`，`fill_reply` 在 `:546` 之后、锁外）；`set_validate` 返回 0 表示“无事可做”，<0 失败，>0 继续 `:900-903`；请求/应答结构大小由 `req_info_size/reply_data_size` 声明，由 core 分配。
- **强制手段**：数组缺项 `WARN_ONCE`、长度 `WARN_ONCE`、`static_assert`（见 03.11）；netlink YAML 规格（属 Zone 04）。
- **典型实现者**：`coalesce.c:635-649`、`rings.c:308-322`、`features.c`（`ethnl_features_request_ops`）。
- **复现计数**：`rg -l "const struct ethnl_request_ops ethnl_\w+_request_ops = \{" net/ethtool | wc -l` = 26；`netlink.h:419-445` 声明了 27 个 `extern` ops 表。
- **业务类比**（猜想）：CRUD/查询接口模板。一个资源对应一行声明：解析、取数、估长、序列化四个函数；分页、权限、锁、事务、通知全在框架。对应“规格表与代码一一对应”。
- **与其它形状的关系**：03.11（能力校验）、03.16（SET 事务）、03.9（锁）。
- **置信度**：高。

### 03.11 能力声明由 core 校验（Declared Capability Mask）

- **本质**：驱动在 ethtool_ops 里用位掩码声明它支持哪些参数；core 在 SET 路径上拒绝掩码之外的属性，在注册时检查声明的一致性。
- **骨架**：
  - SET 校验：`ethnl_set_coalesce_validate` 先要求 `get_coalesce`/`set_coalesce` 都存在，再对每个出现的属性检查 `supported_params & attr_to_mask(a)`，不满足 `NL_SET_ERR_MSG_ATTR("cannot modify an unsupported parameter")` 返回 `-EINVAL` `net/ethtool/coalesce.c:350-376`。
  - 构建期对齐：`static_assert(ETHTOOL_X == BIT(ETHTOOL_A_X - offset))` 逐个属性 `net/ethtool/coalesce.c:27-47`，保证掩码位与 netlink 属性号同序。
  - 注册期：`ethtool_check_ops` 里 `WARN_ON(set_coalesce && !supported_coalesce_params)`、`rxfh_max_num_contexts == 1` 等 `net/ethtool/common.c:922-939`，由 `register_netdevice` 调 `net/core/dev.c:11343`；注释自承“足够离谱的驱动可以在运行时换 ops”`common.c:934-937`。
  - 同模式：`supported_ring_params` + `ETHTOOL_RING_USE_*`（`net/ethtool/rings.c:157-177`）。
- **槽位**：`.supported_coalesce_params = ETHTOOL_COALESCE_RX_USECS,` `drivers/net/ethernet/intel/e1000/e1000_ethtool.c:1863`；`include/linux/ethtool.h:1160-1161`。
- **不变式**：驱动不再在每个 `set_*` 里写“不支持这个字段就返回错误”；“声明了 `set_coalesce` 就必须声明至少一个参数”。
- **强制手段**：`static_assert`、`WARN_ON`（注册期）、SET 路径统一错误 + extack 指向出错属性。
- **复现计数**：`rg -l "supported_coalesce_params" --glob '*.c' . | wc -l` = 96；`rg -l "\.supported_ring_params" --glob '*.c' . | wc -l` = 11。
- **业务类比**（猜想）：插件声明“支持的字段/操作”，框架在入参校验层拒绝，不让业务代码到处写 if。
- **置信度**：高。

### 03.12 查找结果携带下一步动作（Result Carries Continuation）

- **本质**：路由查找返回的 `dst_entry` 里直接存了 `input`、`output` 函数指针；调用方不再判断“本地/转发/组播”，直接 `dst_input(skb)`/`dst_output(...)`。附带 `dst_ops`（引用计数、MTU、PMTU 更新、邻居查找）和 `neigh_ops`（solicit/output）。
- **证据**：`struct dst_entry` 的 `ops/input/output` `include/net/dst.h:31,39-40`；`struct dst_ops` 全部槽位 `include/net/dst_ops.h:15-44`；`ip_rcv_finish` 里 `dst_input(skb)` `net/ipv4/ip_input.c:453,584`；路由构造时赋值：本地 `rt->dst.input = ip_local_deliver` `net/ipv4/route.c:1668`、转发 `ip_forward` `:1894`、组播 `ip_mr_input` `:1775`、错误 `ip_error` `:2442`；`neigh_ops` `include/net/neighbour.h:172-178`；ARP 的三张表 `arp_generic_ops/arp_hh_ops/arp_direct_ops` `net/ipv4/arp.c:131,139`。
- **槽位**：构造路由项时选一组 `input/output`；每个协议族一个 `dst_ops` 实例（`ipv4_dst_ops` `net/ipv4/route.c:154`）。
- **不变式**：`dst->input/output` 在对象构造时一次决定（`route.c:1696-1697` 克隆时 `READ_ONCE` 复制）。
- **复现计数**：`rg "struct dst_ops \w+ ?(__read_mostly)? ?= \{"` = 10；`neigh_ops` 表 7 个（ndisc 3、clip 1、arp 3）；`dst.input|output =` 赋值出现在 10 个 `net/` 文件。
- **7.0 现状**：`dst.h:40` 的 `output` 签名为 `(struct net *, struct sock *, struct sk_buff *)`（带 netns）。
- **业务类比**（猜想）：规则引擎/路由决策的结果里直接带“处理器”（策略对象），调用方只 `result.handle(ctx)`；避免下游再次 switch。
- **置信度**：中高（模式清晰，但在业务里与“策略模式”较接近，新意有限；强制手段弱：无编译检查“必须设置 input/output”，`ip_rt_bug` 作为兜底值）。

### 03.13 差异收敛到一张表（Family-Specific Ops Table）

- **本质**：TCP 核心逻辑对 v4/v6 通用，所有差异（发送、校验和、重建头、收到 SYN、MTU 变化、setsockopt）收进 `inet_connection_sock_af_ops`，连接对象持有表指针（可运行时换）。
- **证据**：结构体 `include/net/inet_connection_sock.h:35-54`；v4 实例 `ipv4_specific` `net/ipv4/tcp_ipv4.c:2428-2439`；v6 实例 `ipv6_specific`、`ipv6_mapped`（v6 socket 连接 v4-mapped 地址时切表）`net/ipv6/tcp_ipv6.c:231`（切到 mapped）、`:244`（切回）。同层另有 `tcp_sock_af_ops`（MD5/AO）`net/ipv4/tcp_ipv4.c:2443`。同构的还有 xfrm：`xfrm_register_type` 用一个 `X(afi, T, name)` 宏按协议号填入 `afinfo->type_*`，重复则 `WARN_ON` `net/xfrm/xfrm_state.c:236-262`，`xfrm_mode_cbs`（11 个回调的模式表）`include/net/xfrm.h:506-520` + `xfrm_register_mode_cbs` `net/xfrm/xfrm_state.c:538-549`，IPTFS 作为外部模式注册 `net/xfrm/xfrm_iptfs.c:2758`。
- **槽位**：`const struct inet_connection_sock_af_ops` 的 10 个成员；`xfrm_type{init_state,destructor,input,output,reject}` `include/net/xfrm.h:445-461`。
- **不变式**：差异只能进表，TCP 核心代码不出现 `if (family == AF_INET6)`（本次未做全量验证，仅从 `tcp_input.c` 通过 `icsk->icsk_af_ops->` 间接调用推断；标记为推断）；换表用 `WRITE_ONCE`。
- **复现计数**：`rg "struct inet_connection_sock_af_ops \w+ ?(__ro_after_init|__read_mostly)? ?= \{" --glob '*.c'` 找到 3 张（ipv4_specific、ipv6_specific、ipv6_mapped）；xfrm_register_type 11 处调用。**作为“族差异表”只在 TCP/xfrm 两个子系统出现，独立子系统数不到 3；但同构的“按枚举下标的类型表 + WARN_ON 重复”还出现在 03.1（inetsw/net_families）。**
- **业务类比**（猜想）：同一业务流程在不同“渠道/币种/地区”下的差异点，集中到一张实现表，主流程不判断渠道。
- **置信度**：中。形状清楚，复现维度偏窄。

### 03.14 可否决的事件通知链（Vetoable Notifier Events）

- **本质**：`call_netdevice_notifiers(event, dev)` 把设备事件广播给所有订阅者；以 `PRE_` 命名或文档声明的事件允许订阅者用 `notifier_from_errno()` 否决，发起者用 `notifier_to_errno()` 取回错误。
- **证据**：事件枚举 `include/linux/netdevice.h:3145-3189`（`NETDEV_UP` 旁注释“目前不能否决 up/down”`:3146`；可否决的 `PRE_UP`、`PRE_CHANGEADDR`、`PRECHANGEMTU`、`PRECHANGEUPPER`、`POST_INIT`）；发起点：`NETDEV_PRE_UP` `net/core/dev.c:1689`、`NETDEV_PRECHANGEMTU` `:9909`、`NETDEV_PRE_CHANGEADDR` `:9996`、`NETDEV_PRECHANGEUPPER` `:8901,9003`、`NETDEV_POST_INIT` + `notifier_to_errno` `:11436-11438`；`NETDEV_REGISTER` 被否决则回滚注册 `:11479-11487`；`notifier_to_errno` 定义 `include/linux/notifier.h:205`；注册入口 `register_netdevice_notifier` `net/core/dev.c:1967`（另有 `_net`、`_dev_net` 版本 `:2098,2183`）；事件→锁约定见 `netdevices.rst:383-408`。
- **槽位**：一个 `notifier_block` 的 `notifier_call(nb, event, ptr)`，在其中 `switch (event)`。
- **不变式**：事件分“通知前（可否决）/通知后（不可否决）”成对出现（`PRECHANGEMTU` / `CHANGEMTU`、`PRE_CHANGEADDR` / `CHANGEADDR`、`PRECHANGEUPPER` / `CHANGEUPPER`）；`register_netdevice_notifier` 会对已存在设备回放 `REGISTER/UP` 事件（本次未打开函数体验证，为推断，标记不确定）。
- **强制手段**：约定为主；`netdev_cmd_to_name` 调试名；没有静态检查“订阅者是否处理了某事件”。
- **复现计数**：`rg -c "register_netdevice_notifier(_net|_dev_net)?\(" --glob '*.c' . | wc -l` = 161 文件。抽查 `net/ipv4/devinet.c:2901`、`net/ipv4/fib_frontend.c:1709` 均为 `register_netdevice_notifier(&…)`。
- **业务类比**（猜想）：领域事件分“预事件（可否决的校验钩子）”与“后事件（通知）”，对应“槽位上的权限/校验钩子”空白。
- **置信度**：高（形状），但 `NETDEV_*` 事件已是 40 多个大杂烩，属“反面教材”成分较多：事件类型枚举在一个全局 `enum` 里、订阅者在 `switch` 里手动过滤。
- **与其它形状的关系**：03.8（注册/注销发事件）。

### 03.15 按职责拆分的 ops 表 + 声明式资源选型

- **本质**：`net_device_ops` 太大，新能力不再往里加，而是独立的 ops 表，挂在 `net_device` 的单独字段，“实现了这张表”本身就触发 core 行为（例如启用实例锁）；统计这类基础设施用枚举声明，由 core 分配并释放。
- **证据**：
  - `netdev_stat_ops`（`get_queue_stats_rx/tx`、`get_base_stats`；“值未初始化，驱动只赋它收集的统计，未收集的保持未定义”）`include/net/netdev_queues.h:64-110`；
  - `netdev_queue_mgmt_ops`（`ndo_queue_mem_alloc/free`、`start/stop`、`default_qcfg`、`validate_qcfg`、`supported_params`）`include/net/netdev_queues.h:123-183`；注释声明 `mem_alloc/free` 可在接口关闭时调用，`start/stop` 仅在开启时调用 `:155-157`；
  - 实现者 netdevsim：`nsim_stat_ops` `drivers/net/netdevsim/netdev.c:719`、`nsim_queue_mgmt_ops` `:867`；
  - 声明式统计：`dev->pcpu_stat_type = NETDEV_PCPU_STAT_LSTATS`（`drivers/net/dummy.c:71`），core 在注册时按枚举分配 `net/core/dev.c:11260-11285`、销毁时释放，枚举 `include/linux/netdevice.h:1773-1776`；`ndo_get_peer_dev` 的驱动必须用 TSTATS，否则 `register` 返回 `-EOPNOTSUPP` `net/core/dev.c:11267-11269`；
  - 文档规则：标准统计只能通过 `ndo_get_stats64` 上报，“经 ethtool/debugfs 上报不会被接受”；`ndo_get_stats64` 不能睡眠；未上报的统计不得写 0 `Documentation/networking/statistics.rst:207-236`。
- **不变式**：stat ops 在 ops-locked 设备上持实例锁，否则持 RTNL；`get_base_stats` 与随后的逐队列调用之间不释放锁（“原子”）`netdev_queues.h:92-96`。
- **强制手段**：类型、core 校验返回错误、文档。
- **复现计数**：`rg -l "netdev_stat_ops .*= \{|netdev_queue_mgmt_ops .*= \{" --glob '*.c' . | wc -l` = 11（含 virtio_net、netdevsim、bnxt、gve、fbnic、sfc、tn40 等）。
- **7.0 现状**：`netdev_queue_config`/`netdev_config`、`ndo_default_qcfg`、`ndo_validate_qcfg`（`netdev_queues.h:7-19,142-152`）正在把“每队列配置”变成 core 管理的数据；`dev->cfg`/`cfg_pending`（见 03.16）与此配套。
- **业务类比**（猜想）：能力按职责分成多张接口，实现某张接口即自动加入某个子流程；基础设施（指标、审计表）用枚举声明，由框架创建，业务只填值。
- **置信度**：中（新趋势，采用面小；价值在于“声明式资源选型”这一手法）。

### 03.16 事务式配置 + 变更检测通知（种子之外）

- **本质**：SET 先 `kmemdup` 当前配置到 `cfg_pending`，各 `ethnl_update_*` 辅助函数对比新旧值并写入副本；`set` 成功（返回 >=0）即 `swap(cfg, cfg_pending)`，只有返回 >0（确有改动）才发通知；失败则丢弃副本。
- **证据**：`net/ethtool/netlink.c:877-940`（`kmemdup` `:910`、`set` `:921`、`swap` `:925`、`ethnl_notify(... ops->set_ntf_cmd ...)` `:928`、清理 `:934-936`）；`free_netdev` 里 `WARN_ON(dev->cfg != dev->cfg_pending)` `net/core/dev.c:12197`，说明“配置副本未提交”被当作不变式；`dev->cfg_pending = dev->cfg` 初始化 `net/core/dev.c:12126`；`set` 返回值语义：<0 失败，0 无变化，>0 有变化 `netlink.c:921-928`（`swap` 在 `ret>=0` 时执行，`ret==0` 直接跳过通知）；辅助 `ethnl_update_u32/bool/…` `net/ethtool/netlink.h:67,119,145`，在 coalesce 里逐字段调用 `coalesce.c:527-531`。
- **槽位**：`ops->set(req_info, info)`：解析属性、调驱动 `set_*`、返回是否修改。
- **不变式**：改动只发生在副本，`set` 失败副本被丢弃；无变化不通知；通知号由 ops 声明（`set_ntf_cmd`）。
- **强制手段**：`WARN_ON` 一个、辅助函数统一变更检测；其余靠评审。
- **复现计数**：`rg -l "ethnl_update_(u32|bool|bool32|u8|binary|bitfield32|bitset)\(" net/ethtool | wc -l` = 16。
- **业务类比**（猜想）：配置变更接口：“拷贝 → 对比 → 提交 → 仅变更时通知”。填补“补偿回滚”空白的轻量版（写副本，提交前可丢弃）。
- **置信度**：中。`cfg_pending` 目前只覆盖 `netdev_config`（hds 等）两个字段，其余 SET 仍是直接改驱动状态，应视为“方向”。

### 03.17 空对象填槽（`sock_no_*`，种子之外）

- **本质**：`proto_ops` 要求每个槽都有值，不支持的操作填 `sock_no_bind`/`sock_no_listen`/`sock_no_socketpair` 等标准拒绝实现，而非 NULL。
- **证据**：`inet_stream_ops` 里的 `.socketpair = sock_no_socketpair` `net/ipv4/af_inet.c:1072`；`sock_no_` 在 66 个文件出现：`rg -c "sock_no_" --glob '*.c' . | wc -l`。
- **不变式/强制**：只有约定；`net/core/sock.c` 里对少数可选槽判 NULL（如 `set_peek_off` `net/core/sock.c:1287-1293` 取不到则返回 `-EOPNOTSUPP`），说明槽分“必填（填空对象）”与“可选（判 NULL）”两类，混用。
- **置信度**：中低（技巧层面，不构成独立形状；与 03.2 的“`(required)`/`(optional)` 注释”重叠）。

### 03.18 每层私有暂存区 + 尺寸守卫（种子之外 / 种子 1 的一部分）

- **本质**：载体对象预留固定大小的“谁持有谁使用”缓冲，各层用宏强转为本层的私有结构；尺寸用 `BUILD_BUG_ON` 守。
- **证据**：`char cb[48] __aligned(8)` 及注释“It is free to use for every layer … owned by whoever has the skb queued ATM”`include/linux/skbuff.h:910-918`；`TCP_SKB_CB` `include/net/tcp.h:1106`（结构 `:1059`）、`IPCB` `include/net/ip.h:107`、`NAPI_GRO_CB` `include/net/gro.h:100`；尺寸守卫如 `BUILD_BUG_ON(sizeof(struct br_input_skb_cb) > sizeof_field(struct sk_buff, cb))` `net/bridge/br.c:429`、`net/openvswitch/datapath.c:2777`、`net/mptcp/protocol.c:4618`；`cb->ctx` 的同类守卫 `net/ethtool/netlink.c:657,711`。
- **复现计数**：`rg "BUILD_BUG_ON.*sizeof_field\(struct sk_buff, cb\)|BUILD_BUG_ON.*sizeof\(skb->cb\)|sizeof\(struct [a-z_0-9]+\) > sizeof_field\(struct sk_buff, cb\)" --glob '*.c' --glob '*.h' . | wc -l` = 47 行（含跨行断言的第二行，会略有高估）。
- **不变式**：跨层保留必须先 `skb_clone`（注释原文）；私有结构不得超过 48 字节。
- **业务类比**（猜想）：Context 对象里为每个“层/步骤”预留带类型的私有槽（`ctx.slot(Layer.class)`）并在启动期校验尺寸，与仓库已有的 Context 传递一致。
- **置信度**：中。
- **headroom 的 push/pull**：`skb_push`/`skb_pull` 只是对 data 指针做加减，越界时 `skb_under_panic` 直接 panic `net/core/skbuff.c:2666-2674,217`；这是“协议封装=在头部预留空间再回填”的写法，偏底层，不建议产品化。

## 种子假设核对

| 种子 | 结论 | 证据 | 说明 |
|---|---|---|---|
| 1 分层协议栈 + skb headroom + `cb[]` | 证实 | `include/linux/skbuff.h:910-918`、`net/core/skbuff.c:2666` | `proto_ops` → `struct proto` → `net_protocol`/`packet_type` → `net_device_ops` 均存在（`include/linux/net.h:160`、`include/net/sock.h:1286`、`include/net/protocol.h`、`include/linux/netdevice.h:2935`）。cb 为 48 字节 |
| 2 注册四件套 | 证实 | `net/socket.c:3211`、`net/ipv4/af_inet.c:1205`、`net/core/dev.c:624`、`net/ipv4/protocol.c:32` | 另有 `inet_add_offload`（GRO/GSO 回调）与 `dev_add_offload` |
| 3 `tcp_congestion_ops` / `tcp_ulp_ops` | 证实 | `net/ipv4/tcp_cong.c:93`、`net/ipv4/tcp_ulp.c:59` | 7.0 新增 BPF struct_ops 注册入口 `net/ipv4/bpf_tcp_ca.c:240`；ULP 实现者只有 3 个 |
| 4 pernet | 证实 | `include/net/net_namespace.h:459`、`net/core/net_namespace.c:120` | 7.0 有 `exit_rtnl` |
| 5 NAPI | 证实 | `net/core/dev.c:7695`、`Documentation/networking/napi.rst:63-98` | `netif_napi_add` 默认权重 64，驱动不再传权重 |
| 6 features | 证实 | `net/core/dev.c:11003` | 文档说 `hw_features` 在 `ndo_init` 设（`netdev-features.rst:24-26`），dummy 实际在 `setup` 里设（`dummy.c:115-119`），因为 `setup` 也在注册前 |
| 7 软件回退 | 证实 | `net/core/dev.c:4019-4065`、`3568` | |
| 8 停/醒双水位与宏封装 | 证实（形状），采用率低 | `include/net/netdev_queues.h:217-326` | 宏名是 `netif_txq_try_stop`/`netif_txq_maybe_stop`/`__netif_txq_completed_wake`/`netif_txq_completed_wake`，种子猜的名字基本对；但仅 18 个 drivers 文件使用，395 个仍裸调 |
| 9 RTNL + 实例锁 + RCU | 部分证实 | `include/net/netdev_lock.h:28`、`Documentation/networking/netdevices.rst:317-343` | 实例锁是 opt-in（`request_ops_lock`/queue_mgmt/shaper 自动启用），不是默认；RTNL 正在 per-netns 化（`dummy.c:177`）；数据路径并非全 RCU，`ndo_start_xmit` 用 `__netif_tx_lock`（`netdevices.rst:264-282`） |
| 10 TCP 状态机 `tcp_set_state`/`tcp_rcv_state_process` | 部分证实 | `net/ipv4/tcp.c:2997`、`net/ipv4/tcp_input.c:7170,7179` | 状态迁移不是表驱动：`tcp_set_state` 只做记账与钩子（含 BPF 状态枚举断言 `tcp.c:3019-3021`），收包状态处理是 `switch (sk->sk_state)`（`tcp_input.c:7179,7268,7390`）；只有“关闭”这一条迁移是表 `new_state[]`（`tcp.c:3078-3090`）。不适合当“状态机形状”（与仓库作者的 statemachine 不同） |
| 11 dst input/output、dst_ops、neigh_ops | 证实 | `include/net/dst.h:39-40`、`include/net/dst_ops.h:15`、`include/net/neighbour.h:172` | |
| 12 netdevice notifier / `NETDEV_PRE_*` / `notifier_to_errno` | 证实 | `include/linux/netdevice.h:3145`、`net/core/dev.c:1689,9909` | 并非全部 PRE_ 可否决：`NETDEV_UP` 明确不可否决（`netdevice.h:3146`） |
| 13 socket 内存记账与背压 | 证实 | `include/net/sock.h:1409-1415`、`net/core/stream.c:122-165`、`include/net/sock.h:1353-1372` | `sk_stream_wait_memory` 与 `proto` 里的 `memory_allocated/sysctl_mem/enter_memory_pressure` 字段一起构成“协议声明记账参数、core 执行”。`sk_wmem_alloc` 字段本次未逐个核对 |
| 14 `ethnl_request_ops` | 证实 | `net/ethtool/netlink.h:389` | 实际槽位比种子多：`set_validate`、`set`、`set_ntf_cmd`、`cleanup_data`、`allow_nodev_do` |
| 15 `supported_coalesce_params` | 证实 | `net/ethtool/coalesce.c:361-376`、`net/ethtool/common.c:922` | |
| 16 `inet_connection_sock_af_ops` | 证实 | `include/net/inet_connection_sock.h:35`、`net/ipv4/tcp_ipv4.c:2428` | v6 还有 `ipv6_mapped`，运行时换表 `net/ipv6/tcp_ipv6.c:231` |
| 17 `reg_state` 生命周期 | 证实 | `include/linux/netdevice.h:1779-1785`、`net/core/dev.c:11327,11687,12183` | 多一个 `NETREG_DUMMY` 状态；`netdev_run_todo` 在 RTNL 释放后执行 |
| 18 回调锁上下文契约 | 证实 | `Documentation/networking/netdevices.rst:210-301` | 仅写在文档里，没有机器可读标注 |
| 19 `netdev_stat_ops`/`netdev_queue_mgmt_ops` | 证实 | `include/net/netdev_queues.h:102,159` | 另有 `net_shaper_ops`；实现了 queue_mgmt 即自动启用实例锁（`netdev_lock.h:28-37`） |

## 种子之外的发现

1. **事务式配置 `cfg`/`cfg_pending` + 变更检测通知**（03.16）：SET 在副本上改，成功才 swap，`free_netdev` 用 `WARN_ON` 守“副本已提交”。可迁移，但目前覆盖面小。
2. **声明式资源选型 `pcpu_stat_type`**（03.15）：驱动只写一个枚举值，core 负责分配/释放，并对组合约束做注册期校验（`ndo_get_peer_dev` 必须 TSTATS）。这是“声明 > 回调”的典型。
3. **字段保护类别标注**：`struct net_device` 的 `lock` 注释把每个字段归入“simply / double / ops / double-ops protected”四类 `include/linux/netdevice.h:2536-2562`，是把锁约定做成数据字典的做法；仍是注释，没有机器检查。
4. **`sock_no_*` 空对象填槽**（03.17）与 **`skb->cb` + 尺寸守卫**（03.18）：技巧层，业务上可借鉴但不建议独立产品化。
5. **registry 的三种写法**：下标数组 + `cmpxchg` 占槽（`inet_protos[256]`）、名字链表 + 模块引用（CC/ULP）、枚举 `switch` + `WARN_ON` 重复（`xfrm_register_type`）。对“按 key 选择实现的注册表”空白，三者的取舍可直接作为设计依据。

## 本分区特别问题的回答

### Q1：一个最小驱动（dummy.c）里，哪些行由形状完全决定？

`drivers/net/dummy.c`（201 行，下列行号均来自本次读取）：

- **完全由形状决定（所有同类驱动几乎相同）**：
  - 头文件与模块样板：`:32-43`、`:45`（`DRV_NAME`）、`:146-147`（`module_param`）、`:197-201`（`module_init/exit/LICENSE/DESCRIPTION/ALIAS_RTNL_LINK`）。
  - 注册/注销骨架：`dummy_init_one`（`alloc_netdev` → 绑定 `rtnl_link_ops` → `register_netdevice` → 出错 `free_netdev`）`:149-167`；`dummy_init_module`（`rtnl_link_register` → 持 `rtnl_net_lock` 循环创建 → 失败 `rtnl_link_unregister`）`:169-190`；`dummy_cleanup_module` `:192-195`。
  - `rtnl_link_ops{kind, setup, validate}` `:139-143` 与 `dummy_validate` 的 `IFLA_ADDRESS` 校验 `:127-137`（以太网类通用）。
  - ops 表的“形状”：`net_device_ops` `:86-94`，每个成员名与签名由 core 规定；`ethtool_ops` `:96-98`。
  - `setup` 里的固定动作：`ether_setup(dev)` `:102`、挂 ops `:105-106`、`needs_free_netdev = true` `:107`（因由 rtnl_link_ops 创建，见 netdevices.rst:171-172）、`request_ops_lock = true` `:108`、`eth_hw_addr_random` `:121`。
  - 与 core 耦合的“成对声明”：`pcpu_stat_type = NETDEV_PCPU_STAT_LSTATS` `:71` ⇄ `dev_lstats_read` `:57` ⇄ `dev_lstats_add` `:62`（core 分配 lstats `net/core/dev.c:11274`）；`netdev_lockdep_set_classes` `:73` ⇄ `request_ops_lock` `:108`。
  - xmit 的收尾三件套：`skb_tx_timestamp`、`dev_kfree_skb`、`return NETDEV_TX_OK` `:64-66`。
- **真正由业务（此处是“丢弃一切”这一语义）决定的行**：`dummy_xmit` 的“丢弃”（`:62-66` 的统计加和 + 释放）、`dummy_change_carrier` `:77-84`、特性集合的选择 `:111-120`（`NETIF_F_SG|FRAGLIST|GSO_SOFTWARE|HW_CSUM|HIGHDMA|GSO_ENCAP_ALL`；`hw_features |= features` 使它们全部用户可调）、`min_mtu/max_mtu = 0` `:123-124`、`IFF_NOARP`/`~IFF_MULTICAST`/`IFF_NO_QUEUE`/`lltx` `:111-114`。
- 估算：201 行里业务语义行不足 25 行（约 12%），其余是形状规定的写法。

### Q2：`maintainer-netdev.rst` 里子系统特有的写法规定（逐条，含行号）

流程类（机器难查，靠 NIPA/评审）：
- `:12-16` tl;dr：目标树标注 `[PATCH net]`/`[PATCH net-next]`；修复必须有 `Fixes:`；系列不超过 15 个补丁；24 小时内不重发；“reverse xmas tree”。
- `:84-86` net-next 关闭期间不得提交新内容；`:343-350` 用 `--subject-prefix='PATCH net-next'`，`net` 必须小写。
- `:245-247` 重发必须整个系列，不能只发改动的补丁；`:255-264` 已合入的补丁不能撤回，只能增量修复，回退是最后手段。
- `:269-273` 允许写 `CC: stable@vger.kernel.org`，但必须有 Fixes。
- `:287-312` 用户态组件要同时发（同仓库一个系列，独立仓库两个系列）；`:314-320` selftest 与代码同一系列，修复的代码与测试进同一棵树，但不鼓励放在同一个提交里。
- `:359-364` 单个系列不超过 15 个补丁；`:369-376` 同一棵树上所有在审补丁总数不超过 15。
- `:434-445` 重发间隔至少 24 小时；新版本作为独立线程；变更日志要带上一版链接（模板 `:218-236`）。
- `:453-454` 至少通过 `allyesconfig` 与 `allmodconfig` 的 `W=1` 构建且无新告警；`:457-458` 最好带 selftest 或 KUnit；`:460-461` 要基于 `net`/`net-next` 而不是 stable 或 linux-next 测试。
- `:471-475` 不要为了跑检查而发补丁。
- `:480-491` netdevsim：用于 mock 与测试；“本身不被视为用例/用户”，新 API 还必须在真实驱动里实现；不保证不破坏 uAPI；新 netdevsim 特性必须附带 selftest。
- `:493-526` Supported 状态：必须每 12 小时运行 `drivers/net` 与 `drivers/net/hw` selftest 并上报；多代设备至少各测一台。
- `:175-183` pw-bot 只能由作者/维护者/资深评审使用，且“不要仅为与 bot 沟通而发邮件”。
- `:206-208` 不要发“ping/bump”。

代码风格类（对本项目最相关）：
- `:380-391` **局部变量声明顺序**：按行从长到短排（“reverse xmas tree”/RCS）；变量间有依赖导致无法排序时，把初始化移出声明行。
- `:393-398` **格式优先级**：改到使用非标准格式的旧代码时，采用最新的规范，使整个域逐渐收敛。
- `:400-409` **对 devm 与自动清理的态度**：怀疑；“包括 `devm_` 辅助函数在内，不是首选风格，只是可接受”；`guard()` 在超过 20 行的函数里不鼓励；`scoped_guard()` 更可读；普通 lock/unlock 仍“（弱）优先”。
- `:411-414` `__free()` 可用于构建 API 和辅助函数（尤其是作用域迭代器），但在网络核心和驱动里直接使用不鼓励；“在函数中途声明变量”同样不鼓励。
- `:416-429` 不鼓励脱离其它工作的纯清理补丁：checkpatch 告警、局部变量顺序、`devm_` 转换；拼写与语法修复不受此限。
- `:326-327` 可以用 `checkpatch.pl --strict`，但“不要机械照做”。
- 机器检查情况：`rg -n "xmas|reverse christmas" scripts/checkpatch.pl` 无命中，即变量顺序规则不在 checkpatch 里；NIPA 检查脚本在外部仓库（`maintainer-netdev.rst:469`），本次未读，无法确认其是否检查该项。实际存量：`rg -c "\bguard\(" --glob '*.c' net` 18 个文件，`scoped_guard(` 5 个文件；`drivers/net` 里 `devm_` 出现在 602 个文件——规定“不鼓励”，但存量很大，所以规则是软的。

### Q3：特性协商的完整流程，各自在哪段代码

1. **驱动声明**：在 `ndo_init` 或 `setup` 里设 `dev->features`（默认开）、`dev->hw_features`（用户可开关）、`vlan_features/hw_enc_features/mpls_features`（继承掩码）。例：`drivers/net/dummy.c:115-120`（`features |= ...; hw_features |= features; hw_enc_features |= features`）；字段 `include/linux/netdevice.h:2222-2226`；规则 `Documentation/networking/netdev-features.rst:24-26`。
2. **注册时 core 补全**：`register_netdevice` 把 `NETIF_F_SOFT_FEATURES`（GSO、GRO 等）并入 `hw_features/features`，`wanted_features = features & hw_features`，按 TSO 推导 `TSO_MANGLEID`，补 `vlan/hw_enc/mpls` 的继承位 `net/core/dev.c:11391-11437`；随后第一次计算 `__netdev_update_features(dev)` `:11451`。
3. **用户请求**：netlink `ETHTOOL_MSG_FEATURES_SET`：`net/ethtool/features.c` 解析位集，拒绝 `NETIF_F_ETHTOOL_BITS` 以外的位（`-EINVAL`），然后 `wanted_features &= ~hw_features; wanted_features |= req & hw_features; __netdev_update_features(dev)` `net/ethtool/features.c:249-263`（持 RTNL + `netdev_lock_ops`，`:238-239`）。老式 ioctl 路径：`net/ethtool/ioctl.c:152-154,279-283,335-338`。用户永远只能改 `hw_features` 范围内的 wanted 位。
4. **core 计算期望集合**：`netdev_get_wanted_features` = `(features & ~hw_features) | wanted_features`（不可调的位保持现状）`include/linux/netdevice.h:5363-5367`，在 `__netdev_update_features` 开头取用 `net/core/dev.c:11013`（前置断言 `:11009-11010`）。
5. **驱动修正**：`features = ndo_fix_features(dev, features)`（无状态，只处理本设备的硬件约束，如 veth 在对端有 XDP 时去掉 GSO，`drivers/net/veth.c:1497-1512`）`net/core/dev.c:11015-11016`。
6. **core 再修正**：`netdev_fix_features`（TSO 需要 SG、`HW_CSUM` 与 `IP_CSUM` 互斥、TSO 需校验和等）`net/core/dev.c:10904-` 调用处 `:11019`；再对每个上层设备做 `netdev_sync_upper_features`（上层关了就必须关）`:11022-11023,10849`。
7. **驱动应用**：与当前 `dev->features` 不同才调 `ndo_set_features(dev, features)` `:11031-11032`；失败时只记 `netdev_err("set_features() failed")`，返回非 0 以免漏通知 `:11034-11042`；`NETIF_F_RX_UDP_TUNNEL_PORT`、VLAN filter 位变化时有额外同步步骤 `:11060-11090`。
8. **最终生效并通知**：`dev->features = features` `:11092`；对下层设备反向同步 `:11047-11051`（`netdev_sync_lower_features` `:10869-10889`）；`netdev_update_features` 若有变化 → `netdev_features_change` → `call_netdevice_notifiers(NETDEV_FEAT_CHANGE, dev)` `:11106-11109,1588-1592`。驱动自己想触发重算时调 `netdev_update_features()`（持 RTNL；不得在 `ndo_*_features` 里调）。
9. **运行期软件回退**：每个包出口 `validate_xmit_skb` → `netif_skb_features` 按生效集合（并叠加 `hw_enc_features`、`vlan_features`、`ndo_features_check`）得出有效能力，不足则 GSO 分段/补校验和 `net/core/dev.c:3846-3872,4019-4065`。

## 本分区最值得产品化的 3 个形状及理由

1. **03.3 每命名空间实例（pernet）→ 每租户模块私有状态**。`{init, pre_exit, exit, exit_batch, id, size}` 的声明 + `net_generic` 访问，覆盖多租户、对象生命周期、分阶段退出（先下线入口、等在途、再释放），内核里 183 个文件复用，业务系统里“每租户一份模块状态”需求直接对应；强制手段偏弱（规则在注释），产品化时可在构建期校验“有 init 必有 exit”。
2. **03.2 按名选择的可插拔策略（带必填校验、权限位、模块引用）**。填补“按 key 选择实现的注册表”与“槽位上的权限钩子”两个空白；注册期校验必填槽、`flags` 带权限位、按连接/租户绑定；复现广（CC 19 文件、ULP 3 个、xfrm type/mode 同构）。
3. **03.10 + 03.11 + 03.16 合并为“声明式命令表 + 能力掩码 + 事务式变更”**。一个命令一行 ops，骨架持有锁、内存、校验、通知；能力用位掩码声明并在 core 校验；SET 在副本上改，成功才提交，仅变更时通知。与“规格表与代码一一对应”最贴近，也最容易在构建期校验（掩码位与属性号的 `static_assert`、缺项 `WARN_ONCE` 可上移为启动期校验）。

备选：03.8（对象生命周期状态机 + 对称回调）与 03.7（停/醒双水位宏）分别覆盖“对象生命周期”与“配额与背压”空白，但前者与仓库已有 statemachine 形状有重叠边界，后者在内核自身的采用率很低（18 vs 395），需先确认业务里有无“高/低水位”场景。

## 未完成或没有把握的部分

- 未读 `tcp_input.c`/`tcp_output.c`/`tcp_timer.c` 的具体实现，仅定位 `tcp_rcv_state_process`；`gro.c`、`page_pool.c`、`neighbour.c`、`dst.c` 未读，`GRO` 回调表（`packet_offload{gso_segment, gro_receive, gro_complete}`）仅在 `net/ipv4/af_inet.c:1864-1888` 见到。
- `register_netdevice_notifier` 是否回放已存在设备事件，未打开函数体验证（03.14 已标推断）。
- 03.13“TCP 核心代码不出现 family 判断”未全量验证。
- 复现计数里的 `sock_register` 34、`proto_register(` 76 为 `rg` 文本计数，未逐条抽查误匹配；其余计数抽查见各条目。
- `request_ops_lock` 的使用面（5 文件）与 `queue_mgmt_ops`（另 11 文件）是两个不同的计数口径，不能相加。
