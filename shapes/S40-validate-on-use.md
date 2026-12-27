# S40 用时校验（Validate on Use）

> **一句话**：缓存项里存一个版本号（或代际号、期限）；源头每次变化只把自己的版本号加一，不去找任何缓存；用缓存的人用之前比一下，对不上就丢掉重取。
> **属于**：[X17 缓存与失效](X17-cache-and-invalidation.md)｜**填补的空白**：—（同一构形下 S38 管缓存怎么填，S39 是改的人负责通知；本卡是「拉」，改的人只改版本号，用的人自己验）｜**证据**：5 个独立子系统（网络路由、NFS、AFS、FUSE、exfat），另有 SUNRPC 缓存作旁证，置信度 高
> **来源笔记**：2026-12-16 补勘（路由缓存、目录项缓存、inode 变更计数、SUNRPC 缓存各线索）

<!-- figure:begin -->
<img src="figures/S40-validate-on-use.svg" alt="S40 用时校验" width="440">

**读图**：左边的大点是源头，它只有一个只增的号，变了就加一，不通知任何人。右边三个环是各处留着的副本，每个环里的小实心点是填充那一刻盖上的号。每次要用副本，就拿它的号去和源头现在的号比一下（指向源头的虚线）。号一样就直接用；橙色那一条是号对不上的那一次，打叉，这一份丢掉重取。
<!-- figure:end -->

## 1. 什么时候用

- 业务文档写「本地留一份，用之前先和权威来源比一下版本号或更新时间，不一样就重新取」。
- 写「缓存带有效期，到期就重新取」，并且没有人负责在数据变化时去清缓存。
- 写「配置、价格、权限改了以后，各处的副本要跟着失效」，但副本太多、太散，改的人找不全。
- 写「编译或渲染的产物按源文件的摘要判断要不要重做」。
- 写「请求带上上次拿到的版本，服务端说没变就不再传内容」（HTTP 的 ETag 加 If-None-Match 就是这样）。
- 写「宁可多比一次，也不能用到过期数据」，并且比一次版本号很便宜。

**不适用的情况，以及容易混淆的构形**

- 改的人知道有哪些缓存，愿意逐个通知，并要求改完马上生效：用 **S39 改时通知失效**。区别在谁负责发现过期：S39 是改的人推，S40 是用的人拉。判别办法：「源头改的时候要不要去找缓存」，要找用 S39，不找用 S40。
- 缓存里根本没有，要决定怎么填、多个请求同时来时怎么只取一次：用 **S38 未命中填充**。S40 只管「已经有的这一份还能不能用」，S38 管「没有时怎么来」。两者常一起用：S40 判定作废，然后交给 S38 去填。
- 没有留着复用的缓存，只是读的过程中数据被别人改了，要整段重读：用 **S13 乐观重试环**。S13 的凭据只管这一轮读，读完就扔；S40 的版本号跟着缓存项活很久，每次使用时都要比。
- 期限到了要判断对方还活着没有、谁来发现它死了：用 **S37 心跳与租约**。S40 的期限只回答「这份数据还能不能信」，不负责通知任何人。

## 2. 构形

### 框架这边：固定的流程（业务代码不能改）

1. 源头维护一个只增不减的版本号，每次变化加一；或者给缓存项一个期限。改源头的人不去碰任何缓存项。
2. 填缓存时，缓存项记下当时的版本号。记的版本号不能比数据新：要么先取版本号再读数据，要么填缓存和改源头在同一把锁里。
3. 每次使用之前，由框架的统一入口拿缓存项的版本号和源头当前的版本号比。业务代码不能绕过入口直接取。
4. 一致就用。
5. 不一致就丢掉这一项，重新获取。
6. 重新获取后，用新的版本号填进缓存项（回到第 2 步）。

### 业务这边：要填的扩展点

| 扩展点 | 含义 | 必填 | 缺省时引擎怎么做 | 调用时机与上下文 |
|---|---|---|---|---|
| 版本来源 | 取源头当前版本号（或判断是否到期） | 是 | 无缺省 | 第 2 步填充时、第 3 步使用时；必须比重新取数据便宜 |
| 重新获取 | 对不上以后怎么取新数据 | 是 | 无缺省 | 第 5 步；拿到数据和版本号一起返回 |
| 校验回调 | 版本号之外还要不要多看一眼（例如目标是否还在） | 否 | 只比版本号 | 第 3 步，比版本号之前 |
| 对不上的处理 | 丢掉后是重取，还是直接报错返回 | 否 | 重取 | 第 5 步 |
| 回退处理 | 来源暂时连不上时，旧数据能不能继续用 | 否 | 不能用，向上报错 | 第 3 步取版本号失败时 |

### 设计旋钮

- **用什么当版本号**：纯计数（`rt_genid_bump_ipv4` 只做 `atomic_inc`，`include/net/net_namespace.h:551`）；服务端给的变更计数（AFS 的 `data_version`、NFS 的 `cache_change_attribute`）；本地文件系统自己的 `i_version`（exfat 的 `inode_eq_iversion`，`fs/exfat/namei.c:60`）；期限加一个整体的「清空时间」（SUNRPC 的 `flush_time`，`net/sunrpc/cache.c:1562`）。计数能发现任何一次变化；期限只能保证「最多错这么久」。
- **版本号的范围**：一个全局号管所有缓存项（IPv4 路由每个网络命名空间一个 `rt_genid`，一次改动让全部路由缓存作废，不挑具体哪条）；一个父对象一个号管它的子项（NFS 一个目录一个号，管目录下所有目录项）；每项自己一个号（IPv6 路由挂在查找树节点的序号上，`fn_sernum`）。范围越大，源头越省事，误杀的缓存越多。
- **记号和读数据的先后**：先记号再读数据（NFS 的 `dir_verifier` 在 `lookup` 之前取，AFS 的 `data_version` 在声明处就读，FUSE 的 `attr_version` 在发请求之前取）；或者靠锁（exfat 的目录项在持有 `s_lock` 时记号）；也有读完才盖章的（网络路由），它靠的是别处的锁或重新检查，不是这一条的保证。
- **使用前比一次，还是用的时候一直比**：多数是进入时比一次。路径查找在 RCU 模式下比不了的时候返回 `-ECHILD`，退回慢路径再比，说明「比」这一步有时需要睡眠，要有降级办法。
- **对不上以后谁来重取**：VFS 把目录项丢掉再重新查（`d_invalidate`）；套接字把缓存的路由清空，下次发包时重新选路（`sk_dst_check`）；调用方自己决定。
- **推还是拉**：改的人负责通知的用 S39；只加号、用的人验的用 S40。缓存数量多、分布散、改的人不知道谁在用，选拉；缓存少、要求改完立刻生效、比一次版本号本身很贵，选推。两者可以叠加（第 8 节的 NFS 委托）。
- **版本号检查之外有没有后台清理**：SUNRPC 另有定期清理过期项；用时校验保证正确，后台清理只保证不占内存。

### 落地时要定的事
这张卡是从内核总结的。内核进程不会中途消失，没有数据库事务，通常也只有一个实例，所以上面的流程没有提下面这几件事。业务系统落地时要逐项定下来。每一条都有检查器穷举给出的反例，见 [formal/X17-cache-and-invalidation.md](../formal/X17-cache-and-invalidation.md)。

| 要定的事或要补的要求 | 类别 |
|---|---|
| 声明的容忍上限必须被框架真正卡住，不能只是声明 | 落地时要定 |
| 「连不上就用旧值」会放弃「旧不超过上限」的保证，要单独写成一条可被推翻的规则 | 补充说明 |

## 3. 唯一写法规则

| 编号 | 规则 | 内核证据 | 内核里谁来检查 |
|---|---|---|---|
| R1 | 源头变化只改版本号，不去找缓存项 | `nfs_force_lookup_revalidate` 只做 `cache_change_attribute += 2`（`fs/nfs/dir.c:1396`）；`rt_cache_flush` 只调 `rt_genid_bump_ipv4`（`net/ipv4/route.c:409`）；`xfrm_policy_kill` 只 `atomic_inc(&policy->genid)`（`net/xfrm/xfrm_policy.c:488`）；`xfrm_dst_check` 的注释说明不去找引用它的项，「just too much work」（`net/xfrm/xfrm_policy.c:3918` 起） | 仅约定。没有类型或宏拦住「改源头时顺手遍历缓存」 |
| R2 | 缓存项在填充时记下版本号；记的号不能比数据新 | NFS 在 `lookup` 之前取 `dir_verifier`（`fs/nfs/dir.c:1738-1739`）；AFS 的 `data_version` 在声明处读，之后才 `afs_dir_search`（`fs/afs/dir.c:781`、`:800`）；FUSE 在 `fuse_simple_request` 之前取 `attr_version`（`fs/fuse/dir.c:422`），到手后若 `fi->attr_version > attr_version` 就丢弃新到的属性（`fs/fuse/inode.c:357`） | 仅约定。反例见 R2 的违例说明（第 8 节） |
| R3 | 使用缓存必须经过统一入口 | `dst_check` 在 `dst->obsolete` 非零时调 `dst->ops->check`（`include/net/dst.h:488-492`）；路径查找的 `d_revalidate` 只有目录项带 `DCACHE_OP_REVALIDATE` 才调回调（`fs/namei.c:1026-1030`） | 仅约定。入口之外直接读缓存指针不会被拦，所以才把检查放进 `sk_dst_check`（`net/core/sock.c:625`）这样的取用函数 |
| R4 | 一致才用，不一致就丢掉当前这一项并重取，不得「先用着」 | `ipv4_dst_check` 里 `rt_is_expired(rt)` 为真就返回 `NULL`（`net/ipv4/route.c:1221-1223`）；`sk_dst_check` 拿到 `NULL` 先 `sk_dst_reset` 再返回（`net/core/sock.c:632-634`）；路径查找 `status <= 0` 时 `d_invalidate` 并释放（`fs/namei.c:1879-1883`） | 返回值约定：`d_revalidate` 返回 0 即作废；`dst_check` 返回 `NULL` 即作废，调用方未检查返回值时没有机器检查（仅约定） |
| R5 | 版本号只增不减，比较只认「相等」或「不早于」 | `inode_eq_iversion` 的文档要求用这个函数比（`include/linux/iversion.h:285-296`）；AFS 用带符号差判断「是否早于 `invalid_before`」，注释说明 32 位系统上只有 32 位（`fs/afs/dir.c:1044-1046`） | 仅约定；`iversion` 把比较封进函数，调用方不直接比原始数字 |
| R6 | 期限和清空时间要保证新填的项不会被刚好发生的清空判成过期 | `cache_fresh_locked` 在 `now <= detail->flush_time` 时把 `last_refresh` 抬到 `flush_time + 1`（`net/sunrpc/cache.c:168-172`）；`cache_is_expired` 用 `flush_time >= last_refresh` 判断（`include/linux/sunrpc/cache.h:222`） | 仅约定 |
| R7 | 比版本号比重取便宜，且比的过程不能让调用方卡住 | 路径查找 RCU 模式下，需要 `nfs_mapping_need_revalidate_inode` 重新取属性时，`nfs_check_verifier` 看到 `rcu_walk` 就直接返回 0，不睡眠（`fs/nfs/dir.c:1561-1563`）；VFS 收到 `-ECHILD` 退到非 RCU 再调一次（`fs/namei.c:1871-1873`） | `-ECHILD` 返回值约定，仅约定 |
| R8 | 版本号来源失败时，要明确是用旧数据还是报错（迁移新增） | NFS 有 `NFS_MOUNT_SOFTREVAL`：取不到就当还有效（`fs/nfs/dir.c:1676-1681`），默认不这样；内核里这是挂载选项，不是每个子系统都有 | 迁移新增：业务里要在定义里显式写出，不要靠异常自然落到某一边 |
| R9 | 同一份缓存的各个使用点共用同一个校验函数（迁移新增） | NFS 的 `nfs_lookup_revalidate` 与 `nfs4_lookup_revalidate` 在 `nfs_check_verifier` 之前各自的条件不同，但比较都走同一个函数（`fs/nfs/dir.c:1808`、`:2289`） | 迁移新增：内核里是代码复用，业务里要求只有一个入口 |

## 4. 内核实例
<!-- example:begin -->
源码走读（框架的固定流程、一个实现者写了什么、写错了谁来拦；代码逐字摘录并经脚本核对）：[examples/S40-validate-on-use.md](examples/S40-validate-on-use.md)
<!-- example:end -->

| 子系统 | 引擎在哪 | 扩展点是什么 | 规模 | 证据 |
|---|---|---|---|---|
| 网络路由与套接字上的路由缓存（含 IPsec） | `dst_check`（`include/net/dst.h:488`）；`sk_dst_check`（`net/core/sock.c:625`） | `dst->ops->check`：IPv4 `ipv4_dst_check`（`net/ipv4/route.c:1208`）经 `rt_is_expired`（`net/ipv4/route.c:396`）比 `rt_genid`；IPv6 `rt6_check` 比 `fib6` 节点的序号 cookie（`net/ipv6/route.c:2773`）；IPsec 的 `xfrm_bundle_ok` 比 `xfrm_genid` 与 `policy_genid`（`net/xfrm/xfrm_policy.c:4021-4024`） | `rg -l 'sk_dst_check\(' net` 为 11 个文件（本次复核） | `net/ipv4/route.c:1221-1223`、`net/core/sock.c:632` |
| NFS 目录项缓存 | `fs/namei.c:1026` 的 `d_revalidate` 入口；`fs/nfs/dir.c:1550` 的 `nfs_check_verifier` | 目录的 `cache_change_attribute` 作版本号，目录项的 `d_time` 作印章；`nfs_set_verifier` 盖章 | `rg -l '\.d_revalidate\s*=' fs` 为 24 个文件，NFS 是其中一家，另有属性缓存的 `cache_validity`（未展开） | `nfs_force_lookup_revalidate`（`fs/nfs/dir.c:1396`）、`dir_verifier`（`:1738-1739`） |
| AFS 目录项缓存 | `afs_d_revalidate_rcu`（`fs/afs/dir.c:1025`） | 目录的 `data_version` 作版本号，`dentry->d_fsdata` 作印章（`fs/afs/dir.c:811`）；`invalid_before` 作下限 | 同上，一家 | `fs/afs/dir.c:781`、`:1044-1046` |
| FUSE 目录项与属性缓存 | `fuse_dentry_revalidate`（`fs/fuse/dir.c:384`） | 连接级的 `attr_version` 只增，每个 inode 记自己的 `fi->attr_version`；期限用 `fuse_dentry_time` | 同上，一家 | `fs/fuse/dir.c:422`、`fs/fuse/inode.c:357` |
| exfat 的负目录项 | `exfat_d_revalidate`（`fs/exfat/namei.c:34`） | 父目录的 `i_version` 作版本号，`exfat_d_version_set` 盖章 | 本地盘；`rg -l 'inode_eq_iversion\(' fs` 为 9 个文件（本次复核，含目录读游标，用法同类） | `fs/exfat/namei.c:60`、`:787` |
| SUNRPC 缓存（旁证） | `sunrpc_cache_find_rcu`（`net/sunrpc/cache.c:62`） | 每项的 `expiry_time` 与 `last_refresh`；整个缓存的 `flush_time`，清空时只前推它（`net/sunrpc/cache.c:1562`） | 一家 | `cache_is_expired`（`net/sunrpc/cache.c:73-75`）；检查点在查找而不在 `cache_check`（第 8 节） |

IPv6 路由还保留了每项自己的序号：`rt6_is_valid` 把 `rt6->sernum` 与全局的 `rt_genid_ipv6` 比（`net/ipv6/route.c:1434-1436`），对不上时 `rt6_get_pcpu_route` 把本 CPU 上的那份丢掉（`net/ipv6/route.c:1446-1457`）。

### 最小真实示例

`include/net/dst.h:488-495` 的 `dst_check`，路由缓存的统一入口，只有这几行由构形决定：

```c
static inline struct dst_entry *dst_check(struct dst_entry *dst, u32 cookie)
{
	if (READ_ONCE(dst->obsolete))
		dst = INDIRECT_CALL_INET(dst->ops->check, ip6_dst_check,
					 ipv4_dst_check, dst, cookie);
	return dst;
}
```

由构形决定的：入口只有一个（`dst_check`）；比较本身交给每种缓存自己的扩展点（`dst->ops->check`）；返回 `NULL` 表示作废，调用方据此重取。IPv4 的 `ipv4_dst_check` 在返回前只比一次 `rt_genid`（`net/ipv4/route.c:1221-1223`），源头一侧的 `rt_cache_flush` 只加一（`net/ipv4/route.c:409`）。业务只写「版本号怎么比」，不写「什么时候比」。

## 5. 迁移到业务系统

### 业务元素到代码元素

| 业务文档里的元素 | 代码元素 |
|---|---|
| 「数据版本号」「更新时间」「ETag」「配置修订号」 | `VersionSource`：一个只增的版本号，改源头的代码只调它的 `bump()` |
| 「用之前先和来源比一下」 | 缓存的统一入口 `get(key, ctx)`，业务不能直接读缓存里的值 |
| 「缓存多久有效」「到期重取」 | 期限，写在定义里；和版本号二选一或同时用 |
| 「不一样就重新取」 | 重新获取函数 `Loaded<V> load(Context ctx)`，返回数据和取数据之前读到的版本号 |
| 「来源连不上时先用旧的」 | 回退处理，必须在定义里显式写出，默认不允许 |
| 「按源文件摘要决定要不要重编」 | 版本号就是摘要，比较用「相等」 |

### 落地草图

示意，不是定稿 API。

```java
VersionedCache<PriceCtx, SkuId, Price> prices = VersionedCache.<PriceCtx, SkuId, Price>builder("商品价格")
    .version(ctx -> ctx.catalog().revision())               // 版本来源，必须比 load 便宜
    .load((ctx, sku, version) -> new Loaded<>(ctx.catalog().price(sku), version)) // version 由引擎先取好传入
    .compare(Compare.EQUAL)                                  // 只认相等
    .onVersionUnavailable(Fallback.FAIL)                     // 来源连不上：报错，不用旧值
    .maxAge(Duration.ofMinutes(10))                          // 可选：期限兜底
    .build();                                                // 缺 version 或 load 则抛异常
Price p = prices.get(new PriceCtx(catalog), sku);            // 唯一入口：比、用或丢、重取，由引擎完成
// 改价的人：catalog.bumpRevision()，不碰 prices
```

### 定义构建期应检查的规则

- 必须同时给出版本来源和重新获取；缺一抛异常（R2、R3）。
- 重新获取的返回值必须带版本号，且该版本号由引擎在调用前取好并传入，业务不能自己再读一次（R2）。
- 比较方式必须显式选择；用「小于」比较的，版本号类型必须是单调的（R5）。
- 来源不可用时的处理必须显式写出，不允许缺省（R8）。
- 定义里没有「清空」入口，只有 `bump`；允许清空的缓存要换成 S39（R1）。
- 缓存对象不对外暴露原始读取方法，只暴露 `get`（R3、R9）。

### 典型场景

- 商品价格或权限配置的本地副本：改的人只把修订号加一，各服务实例用之前比修订号，不用建订阅通道。
- 编译或渲染产物缓存：产物旁边存源文件摘要，使用前重新算摘要或取修订号比较，不同就重做（覆盖分析 PG10-51 是同类：按存储过程所在行的版本标识判断编译结果是否过期）。
- 控制器里的对象缓存：只接受版本不小于现有的对象，旧版本的到达被直接丢掉（覆盖分析 K6-43）；出错时若缓存不新鲜，就整体作废后重试一次（覆盖分析 K5-51）。

## 6. 与其它构形的关系

- **S39 改时通知失效**：同一个问题的两种答法。S39 是改的人负责，改的时候找到所有缓存，逐个通知或清掉，用的人不用比；S40 是用的人负责，改的人只加一个号。怎么选，已写进第 2 节「设计旋钮」的最后一条，要点是：缓存很多、很散、改的人不知道有谁在用，选 S40；缓存数量少、必须改完立刻生效、比一次版本号本身就很贵，选 S39。内核里两者可以并存，见第 8 节 NFS 委托一条。
- **S38 未命中填充**：S40 把一项判成作废后，交给 S38 去填。S38 里「多个请求同时来时只取一次」的办法，在这里同样适用：对不上的项重取时，不要让所有使用者各取一遍。
- **S13 乐观重试环**：差在有没有一份留着复用的缓存。S13 里凭据只活一轮：先读序号，读完数据再看序号变没变，变了就整段重读（`read_seqretry`，`include/linux/seqlock.h:852` 一带），读到的东西不留。S40 里版本号和数据一起存下来，过很久才再用，每次使用前比一次，对不上只丢这一项。判别办法：「读的过程中被改」是 S13，「上次存的还能不能用」是 S40。
- **S37 心跳与租约**：S40 的期限只回答「这份数据还能不能信」，没有人去通知谁；S37 的期限到了要有人发现并处理（回收、切换）。如果期限到了要触发动作，用 S37。
- **MyLuncher**：责任链里查缓存的一环，可以直接是 S40 的统一入口。
- **statemachine**：缓存项可以看作两个状态（新鲜、作废），转移由版本号比较触发，用不着单独建状态机。
- **pipeliner**：数据流里「同一份输入没变就跳过」的一步，就是 S40（编译产物缓存的摘要比较）。

## 7. 给 coding agent 的约束

**选型判据**：已经有一份算过或取回来的结果要反复使用；源头会变，但改的人不知道或不负责找到所有副本；能便宜地拿到一个只增的版本号（或接受用期限限定最大错误时间）。

**硬规则**

1. 改源头的代码只能调用版本号的 `bump`，禁止在其中遍历、清空或通知缓存项。检查：定义里不提供清空接口；`bump` 的实现里不引用缓存。
2. 取用缓存只能走统一入口 `get`；缓存里的值对业务不可直接读。检查：缓存类不暴露原始读取方法，代码搜索不到绕过入口的读取。
3. 缓存项记的版本号必须由引擎在调用重新获取之前取好并传入，禁止业务自己在取数据之后再读版本号。检查：重新获取的签名里版本号是入参。
4. 比较方式显式选择：相等，或「不早于」；版本号类型必须单调。
5. 对不上只丢当前项并重取，禁止「先用旧值、后台再刷新」（那是另一种做法，要用就在定义里显式写出并标成回退处理）。
6. 版本来源不可用时的处理必须显式写出（报错或用旧值），禁止留空。
7. 版本来源必须比重新获取便宜；不能保证时，改用 S39 或加期限。
8. 重新获取后必须用新的版本号覆盖缓存项，禁止把新数据配旧版本号。

**验收办法**

- 填一次缓存，不改源头，连续取两次，断言重新获取只被调用一次。
- 改一次源头（只调 `bump`），再取一次，断言重新获取被调用且返回新数据，并且没有任何缓存被主动清过。
- 在重新获取的过程中改源头，断言这一份缓存下次使用时仍会被判作废（验证先记版本号再读数据）。
- 让版本来源失败，断言按定义里写的回退处理走。
- 构造一个没有 `load` 或没有 `version` 的定义，断言 `build()` 抛异常。

**通用规矩**：除了上面的硬规则，还要守每张卡都适用的两条，见 [通用规矩](common-rules.md)：G1 缺省从严，放宽要显式写；G2 撞名、缺项、写了不生效，都当场报错。本卡已有对应规则的以本卡为准。

## 8. 遗留问题

- **原来的共同流程第 6 步（先记版本号、再读数据）只在三家成立，已改写**：NFS 在 `lookup` 之前取 `dir_verifier`（`fs/nfs/dir.c:1738-1739`），AFS 的 `data_version` 在声明处读（`fs/afs/dir.c:781`），FUSE 的 `attr_version` 在请求之前取（`fs/fuse/dir.c:422`）。其余三家不是这样：IPv4 路由先拿到查表结果 `res` 再在 `__mkroute_output` 里分配并盖 `rt_genid`（`__mkroute_output` 在 `net/ipv4/route.c:2562`，`rt_dst_alloc` 调用在 `:2655`，`rt_genid` 赋值在 `:1655`）；exfat 在查找之后才取 `inode_query_iversion`（`fs/exfat/namei.c:787`），靠 `s_lock` 保证目录这时不会变；SUNRPC 的 `last_refresh` 在回填时才取（`net/sunrpc/cache.c:164-172`）。所以第 2 步写成「记的号不能比数据新」，先记后读和同锁两种办法都算。路由和 SUNRPC 那种读完才盖章的做法，本次没有找到它们如何排除这一窗口的说明，不能写成安全做法。
- **线索与源码不符，已按源码写**：（1）线索说 SUNRPC 在 `cache_check` 里判断过期。源码里过期判断在 `sunrpc_cache_find_rcu` 和插入时的 `cache_is_expired`（`net/sunrpc/cache.c:73-75`），`cache_check` 看的是 `CACHE_VALID` 并决定要不要发上行调用，另外 `cache_is_valid` 不看期限。所以 SUNRPC 的「使用前比」发生在查找时，不是使用时。（2）`key_validate`（`security/keys/permission.c:102`）检查的是失效、撤销、过期三种状态位和 `expiry`，没有填充时记下的版本号，不算本卡的实例。（3）`nft_genmask` 是事务可见性，不是缓存失效。（4）线索把 NFS、IMA 并列用 `inode_query_iversion` 判断；NFS 在 `fs/nfs/inode.c:2342` 用 `inode_eq_iversion_raw` 比的是刚到的服务端属性，不是目录项的印章；IMA 本次没有找到调用点，没有写进来。
- 网络路由、套接字路由、IPsec 共用一个 dst 框架，本卡只算一家；IPv6 一侧的 cookie 比较只读了 `rt6_check`、`ip6_dst_check` 的主干，没有逐条核对每条分支。
- NFS 目录项另有委托（delegation）的情况：持有委托时 `nfs_set_verifier_delegated` 给版本号打标记，跳过目录比较走 `nfs_lookup_revalidate_delegated`（`fs/nfs/dir.c:1414`、`:1802-1803`），说明版本号检查之上还可以叠加「服务端承诺不变」的推式机制。本卡没有展开。
- AFS 一侧目录的 `data_version` 是服务端状态里带来的，源头只增一步的具体更新位置本次没有读到。
- 数字只写了 `rg` 复核过的三处（`d_revalidate` 24 个文件、`sk_dst_check(` 11 个文件、`inode_eq_iversion(` 9 个文件），其余没有计数。
- 业务侧的 `VersionedCache` 是示意，未编译。
- **核对情况（2026-12-16）**：写卡时逐条回源，全部引用通过 `tools/cite_check.py`（文件存在、行号在范围内、无歧义、所引行不是空行、行上能看到点名的标识符）。写完后从第 3、4 节随机抽了 5 条引用对照源码，位置和标识符都对得上。没有做过独立的第二遍核对（S01 到 S31 做过），解释性的文字也没有逐句复核。
