# S38 未命中填充（Fill on Miss）

> **一句话**：使用者只管按键来要；缓存里没有时，由框架调实现者给的填充函数去取；同一个键同时只填一次，其他人等着这一次的结果；确实取不到可以记一条「没有」。缓存这张表归框架管，实现者不自己攒。
> **属于**：[X17 缓存与失效](X17-cache-and-invalidation.md)｜**填补的空白**：—（本构形下 S39、S40 讲「怎么作废」，本卡讲「怎么填」，是它们的基础）｜**证据**：4 个独立子系统（目录项缓存、SUNRPC 缓存框架、内核密钥、页缓存），其中前三家六步齐全，页缓存第 6 步只做一半，置信度 中高
> **来源笔记**：2026-12-16 补勘（缓存与失效门槛对照表；候选 C06 惰性物化）

<!-- figure:begin -->
<img src="figures/S38-fill-on-miss.svg" alt="S38 未命中填充" width="440">

**读图**：左边几个请求同时冲着同一个键来，全部先汇到中间这一个点（橙色）——没有人各自去取，只有它去问右边的数据源，去一次就回来；它再把结果原样发给每一个在等的请求（虚线）。
<!-- figure:end -->

## 1. 什么时候用

- 业务文档写「商品详情、用户资料、权限、配置读得多改得少，放本地缓存或 Redis，没有再去数据库或下游查」。
- 写「热点数据过期的瞬间，不能让一万个请求同时去查库，只放一个去，其他的等它」（常说的防击穿）。
- 写「查不到的也要记一小会儿，免得有人拿不存在的编号反复来打库」（常说的防穿透）。
- 写「第一次用到才去算或去取，之后直接用」，而且算一次很贵，比如编译一段规则、拉一份远程配置、按请求创建一个客户端。
- 写「调用方只传键，不关心数据从哪来」。
- 写「大量相同的请求挤在同一时刻打到一个空位上，希望系统自己合并成一次」（常说的请求合并或单飞）。

**不适用的情况，以及容易混淆的构形**

- 业务关心的是「源头改了，缓存里那份怎么办」：用 **S39 改时通知失效**（改源头的人通知缓存）或 **S40 用时校验**（用缓存的人用之前自己比版本）。本卡只管「没有的时候怎么填」，不管「有但过期了」。
- 没匹配到时是按名字去加载一个模块或插件，加载进来的东西要登记进表：用 **S02 注册与匹配表**。那是在填注册表，加载的东西不会过期，也不会被淘汰。
- 一个单元被别人抢先改了，要整个重来：用 **S13 乐观重试环**。S38 的「别人」是在等同一份结果，不是互相冲突。
- 缓存里的值由调用方自己算好再塞进去：这是普通的 put，不是本卡；本卡要求填充函数由框架来调。
- 整张表要周期性批量刷新、与源头定时同步：那是批处理作业，不是「按键查、没有才填」的请求驱动写法，不属于本卡。

## 2. 构形

### 框架这边：固定的流程（业务代码不能改）

1. 使用者按键查找，入口只有框架的这一个。
2. 命中就直接用。
3. 没命中：框架先建一个占位项，标成「正在填」。
4. 框架调实现者给的填充函数。
5. 同一个键的其他请求等这一次的结果，不重复填。
6. 填成功就发布；填失败按规定处理——记一条负结果，或者撤掉占位。

### 业务这边：要填的扩展点

| 扩展点 | 含义 | 必填 | 缺省时引擎怎么做 | 调用时机与上下文 |
|---|---|---|---|---|
| 键与比较办法 | 怎么判定两次请求是「同一个键」 | 是 | 无缺省 | 固定流程第 1、3、5 步 |
| 填充函数 | 没命中时怎么去取一份结果 | 是 | 无缺省 | 固定流程第 4 步 |
| 负结果留多久 | 查不到时，这条「没有」记多久 | 否 | 不记负结果，下次来了重新填 | 固定流程第 6 步 |
| 等待超时 | 其他请求最多等多久，超时后怎么办 | 否 | 不设超时，一直等到这一次发布或撤占位 | 固定流程第 5 步 |

### 设计旋钮

- **填充是同步还是异步**：目录项缓存、页缓存、ACL 缓存的填充函数直接在调用者的上下文里跑完才返回；SUNRPC 缓存框架的填充是向用户态发一条请求，调用者可能要睡一轮甚至先拿到「还没好」再回来问（`cache_check_rcu`，`net/sunrpc/cache.c:287`）。
- **占位靠什么标记**：目录项缓存靠挂进单独的「正在查找」哈希表并打 `DCACHE_PAR_LOOKUP` 位（`fs/dcache.c:2611`、:2703）；SUNRPC 缓存先把空项插进正式的哈希表（`sunrpc_cache_add_entry`，`net/sunrpc/cache.c:100`），再靠 `CACHE_PENDING` 位挡住重复发起 upcall（`test_and_set_bit(CACHE_PENDING` `net/sunrpc/cache.c:1273`）；内核密钥靠 `KEY_FLAG_USER_CONSTRUCT` 位，钥匙先挂进目标钥匙环（`security/keys/request_key.c:401`、:418）；页缓存靠 folio 的锁位，没命中就新分配一个上了锁的 folio 放进去（`filemap_add_folio` 时 `__folio_set_locked` `mm/filemap.c:965`）。
- **默认填充动作能否被业务覆盖**：内核密钥默认调 `call_sbin_request_key`，某个类型自己声明 `request_key` 就用那个（`security/keys/request_key.c:243-245`，一个实例是 `fs/nfs/nfs4idmap.c:417` 的 `nfs_idmap_legacy_upcall`）；其余三家没有默认动作，必须由实现者给。
- **等待者怎么等**：目录项缓存里等待者睡在占位项自带的等待队列上，被 `d_lookup_done` 唤醒（`fs/dcache.c:2583` 起的 `d_wait_lookup`，由 `fs/dcache.c:2681` 调用）；SUNRPC 缓存框架让等待者排进独立的「延迟请求」队列，upcall 完成后统一回访（`cache_defer_req` `net/sunrpc/cache.c:720`、`cache_wait_req` :647）；内核密钥的等待者用 `wait_on_bit` 等 `KEY_FLAG_USER_CONSTRUCT` 位清零（`security/keys/request_key.c:676-688`）；页缓存里等待者直接等同一个 folio 解锁（`folio_put_wait_locked` `mm/filemap.c:2564`）。
- **等待是否设超时**：SUNRPC 框架里 `cache_wait_req` 带一个超时值 `req->thread_wait`，等够了还没等到就转去登记延迟请求，不会无限等下去（`net/sunrpc/cache.c:647-662`）；目录项缓存与内核密钥的等待没有超时参数，等到对方发布或撤占位为止，调用方若要有限等待，得在外层自己加超时。

## 3. 唯一写法规则

| 编号 | 规则 | 内核证据 | 内核里谁来检查 |
|---|---|---|---|
| R1 | 查找入口只有一个，业务不绕过它直接查底层存储 | `__lookup_slow` 是 `lookup_slow`、`lookup_slow_killable` 共用的唯一入口（`fs/namei.c:1889`、:1926、:1938）；`cache_check` 是 `sunrpc_cache_lookup_rcu` 之后唯一的校验入口（`net/sunrpc/cache.c:347-356`） | 仅约定 |
| R2 | 没命中必须先建占位，占位建好之前不能调填充函数 | `d_alloc_parallel` 先把新 dentry 标 `DCACHE_PAR_LOOKUP` 并挂进哈希（`fs/dcache.c:2611`、:2703），之后才轮到 `i_op->lookup`（`fs/namei.c:1916`）；`construct_alloc_key` 先 `set_bit(KEY_FLAG_USER_CONSTRUCT` 并把钥匙挂进钥匙环（`security/keys/request_key.c:401`、:418），再调 `construct_key`（`request_key.c:519`） | 占位位与挂表顺序写死在函数体内，没有独立的机器检查，仅约定 |
| R3 | 占位期间，同一个键的后来者必须等，不得各自重复调填充函数 | `d_alloc_parallel` 在新建前先按 `d_same_name` 查「正在查找」哈希表，查到就返回已有占位项而不是新建一个（`fs/dcache.c:2661-2676`）；`sunrpc_cache_pipe_upcall` 用 `test_and_set_bit(CACHE_PENDING` 保证同一项只发起一次 upcall（`net/sunrpc/cache.c:1273`） | 仅约定；SUNRPC 一侧用位的原子测试置位防止重复发起，页缓存靠 folio 锁的互斥性 |
| R4 | 填充成功要显式发布（唤醒等待者、解除占位标记），不能让占位一直挂着 | `d_lookup_done` 清 `DCACHE_PAR_LOOKUP` 并唤醒等待队列（`include/linux/dcache.h:393` 调用 `fs/dcache.c:2737` 的 `__d_lookup_unhash_wake`）；`sunrpc_cache_update` 置 `CACHE_VALID` 后唤醒（`net/sunrpc/cache.c:205`、:164、:180） | `WARN_ON(d_in_lookup(dentry))`（`fs/dcache.c:1974`，`__d_instantiate` 里检查不该还在占位状态） |
| R5 | 填充失败不能把占位原样留下，要么撤占位，要么转成负结果 | 目录项缓存里 `i_op->lookup` 返回错误时，`d_lookup_done` 之后紧跟 `dput`（`fs/namei.c:1917`、`:1919`）；查不到但没出错时，实现者的回调自己调 `d_add(dentry, NULL)` 建负目录项（`fs/libfs.c:82`）；内核密钥构造失败时 `key_negate_and_link` 把钥匙转成负钥匙并清除 `KEY_FLAG_USER_CONSTRUCT`（`request_key.c:536`，位的清除见 `security/keys/key.c:612`） | 仅约定 |
| R6 | 负结果要带有效期，不是永久 | 内核密钥的负钥匙默认 60 秒（`key_negative_timeout`，`security/keys/request_key.c:20`）；SUNRPC 缓存的负项按 `CACHE_NEW_EXPIRY`（120 秒）设过期时间（`try_to_negate_entry` `net/sunrpc/cache.c:264-278`，常量定义 `include/linux/sunrpc/cache.h:68`） | 仅约定 |
| R7 | 填充函数失败时要能判断「这次没填成」，不能静默当成「已经是最终结果」 | 页缓存的 `filemap_read_folio` 读完校验 `folio_test_uptodate`，不是就返回 `-EIO`（`mm/filemap.c:2508-2513`）；`folio_end_read` 用 `success` 参数区分，只在成功时才置 uptodate 位（`mm/filemap.c:1529-1542`） | `VM_BUG_ON_FOLIO(!folio_test_locked(folio), folio)` 等调试态检查（`mm/filemap.c:1535`） |
| R8 | 等待超时不是必须有，但声明了就要落实（迁移新增） | SUNRPC 一家把等待超时做成了调用方可传的参数 `req->thread_wait`，超时后转入延迟队列而不是当场报错（`net/sunrpc/cache.c:657-662`） | 仅约定；其余三家没有这个旋钮，不构成反例 |

## 4. 内核实例
<!-- example:begin -->
源码走读（框架的固定流程、一个实现者写了什么、写错了谁来拦；代码逐字摘录并经脚本核对）：[examples/S38-fill-on-miss.md](examples/S38-fill-on-miss.md)
<!-- example:end -->

| 子系统 | 引擎在哪 | 扩展点是什么 | 规模 | 证据 |
|---|---|---|---|---|
| 目录项缓存 | `__lookup_slow`（`fs/namei.c:1889`）、`d_alloc_parallel`（`fs/dcache.c:2597`） | 键与比较办法是目录项哈希加 `d_same_name`；填充函数是 `i_op->lookup`；负结果是 `d_add(dentry, NULL)` | `iget_locked(` 在 38 个文件出现（本次 `rg -l` 复核） | `fs/namei.c:1916`、`fs/libfs.c:82` |
| SUNRPC 通用缓存框架 | `sunrpc_cache_lookup_rcu`（`net/sunrpc/cache.c:149`）、`cache_check`（:347） | 键与比较办法是 `detail->match`；填充函数是 `detail->cache_upcall`；负结果由 `try_to_negate_entry` 写 | `.cache_upcall =` 的实现分布在 `fs/nfsd/export.c`、`fs/nfsd/nfs4idmap.c`、`fs/nfs/dns_resolve.c`、`net/sunrpc/auth_gss/svcauth_gss.c`、`net/sunrpc/svcauth_unix.c`（本次 `rg -l` 复核，5 个文件） | `net/sunrpc/cache.c:305` |
| 内核密钥 | `request_key_and_link`（`security/keys/request_key.c:574`） | 键是 `description`；填充函数默认 `call_sbin_request_key`，类型可覆盖为自己的 `request_key`；负结果是负钥匙 | `.request_key\t=` 的覆盖目前只在 `fs/nfs/nfs4idmap.c:417` 见到一处（本次 `rg` 复核，GPIO 库同名字段用途不同，未计入） | `security/keys/request_key.c:243-245`、:536 |
| 页缓存（前五步） | `filemap_get_pages`（`mm/filemap.c:2667`） | 键是文件加偏移对应的 folio 索引；填充函数是 `a_ops->read_folio`；第 6 步只部分满足，见第 8 节 | `read_folio(` 的实现遍布各文件系统（本次未重新计数） | `mm/filemap.c:2639`，调用处见 `filemap_read_folio`（`mm/filemap.c:2491`） |

### 最小真实示例

`sunrpc_cache_lookup_rcu`（`net/sunrpc/cache.c:149-160`），由构形决定的只有这几行——命中直接返回、没命中建一个空项：

```c
struct cache_head *sunrpc_cache_lookup_rcu(struct cache_detail *detail,
					   struct cache_head *key, int hash)
{
	struct cache_head *ret;

	ret = sunrpc_cache_find_rcu(detail, key, hash);
	if (ret)
		return ret;
	/* Didn't find anything, insert an empty entry */
	return sunrpc_cache_add_entry(detail, key, hash);
}
```

`sunrpc_cache_find_rcu` 是按键查找（`detail->match`）；`sunrpc_cache_add_entry` 里会调 `detail->alloc`、`detail->init` 建出占位项。真正调用实现者的填充函数、等待、发布、负结果，发生在调用方随后接着调的 `cache_check`（第 3 节 R1-R6）。

## 5. 迁移到业务系统

### 业务元素到代码元素

| 业务文档里的元素 | 代码元素 |
|---|---|
| 「按商品编号查详情，本地没有就去查库」 | 一个 `CacheLoader<K, V>`：框架按键调它来填充 |
| 「同一编号同时只查一次库，其他人等」 | 引擎内部的占位与等待队列，业务不写 |
| 「查不到也记一会儿，防止反复打库」 | `negativeTtl`：可选的负结果有效期 |
| 「键怎么算相同」 | `KeyFunction`：从请求算出缓存键 |
| 「查到了就用，查不到按空处理」 | 框架返回的 `Optional<V>` 或专门的「空」标记 |
| 「其他人最多等多久，等不到就报忙」 | `waitTimeout`：可选的等待超时 |

### 落地草图

示意，不是定稿 API。

```java
LoadingCache<Long, Product> productCache = LoadingCache.<Long, Product>builder("商品详情缓存")
    .keyBy(ctx -> ctx.productId())                       // 键与比较办法
    .loader(ctx -> productRepo.findById(ctx.productId())) // 没命中时调它，框架保证并发只调一次
    .negativeTtl(Duration.ofSeconds(30))                  // 查不到也记 30 秒，防穿透
    .build();                                             // 缺少 loader 则抛异常
Optional<Product> p = productCache.get(productId);
```

对应 Spring 的 `@Cacheable(sync = true)`、Caffeine 的 `LoadingCache`：都是框架持有「查找、占位、调 loader、发布」的控制流，业务只写 loader。

### 定义构建期应检查的规则

- 必须给出键的比较办法与填充函数；缺一抛异常（对应 R1、R2）。
- 负结果有效期若填写必须大于零，不允许「永久」（对应 R6）。
- 填充函数的返回类型必须能区分「取到」与「没取到」，不能用 `null` 兼两种含义（对应 R7）。
- 等待超时若填写必须大于零；填了超时就必须同时声明超时后的处理（报忙、降级或自己兜底去查）。

### 典型场景

- 商品详情、用户资料：读多写少，没命中去数据库查一次，同一商品编号的并发请求只查一次库。
- 权限、配置：没命中去配置中心拉一次，拉不到的编号记一小会儿「没有」，防止无效编号反复触发拉取。
- 按请求创建的客户端或连接句柄：第一次用到某个下游地址才建连接并缓存，后续直接复用（覆盖分析 K4-15；关系缓存见覆盖分析 PG7-14；函数编译结果缓存见覆盖分析 PG6-31）。
- 秒杀活动的商品信息：开场瞬间同一个商品编号有几万个并发请求，只让第一个去查库，其余等这一个的结果，避免瞬间打垮数据库。
- 字典表、省市区编码表这类几乎不变的小表：第一次用到某个编码才去数据库或配置中心查一次，之后一直复用，不用预先全量加载。

## 6. 与其它构形的关系

- **S39（改时通知失效）、S40（用时校验）**：都是同一个构形 X17 下的另外两个变体，讲「缓存里已经有的东西怎么作废」。本卡只管「没有时怎么填进去」；一份缓存实现往往同时用本卡加 S39 或 S40 中的一个。
- **S02 注册与匹配表**：表面也是「没匹配到就按名字去加载」，但加载进来的是模块或插件本身，长期占着位置，不会过期也不会被挤出去，不是缓存。区分办法：加载进来的东西会不会被源头的变化作废——会的才是本卡。
- **S13 乐观重试环**：S13 的「重做」是自己这一轮的校验失败，自己重新算；本卡的「等待」是看到别人正在填，等那一次的结果，不自己重复填。两者都出现「冲突/占位」但触发条件不同。
- **候选 C06 惰性物化**（`shapes/candidates.md`，`### C06`）：`vm_ops->fault` 一类「建壳、首次访问才填充」的写法与本卡同源，但复现集中在 mm 的同一个接口，没有单独立卡；可作为「第一次访问才填」的旁证，不计入第 4 节的独立子系统。
- **pipeliner**：数据流水线里 sink 要求幂等，这一点与本卡的填充函数「不重复执行也不改变结果」是同一个约束，但两者解决的问题不同——流水线关心的是「一条数据流过几个阶段」，本卡关心的是「一个键有没有值」。
- **S14（依赖就绪与聚合装配）**：都有「等待别人把事情做完」这一点，区别是 S14 等待的是一组不同对象各自就绪，装配完成前单元会被挂起并由外部事件重新驱动；本卡等待的是同一个键的同一次填充，等待者一旦这次填充完成就立刻拿到结果，不涉及挂起后被重新驱动。

## 7. 给 coding agent 的约束

**选型判据**：业务文档写「缓存里没有就去查/算一次，同一个键的并发请求只查一次，查不到的可以记一会儿」；如果文档关心的是「源头变了缓存怎么失效」，先看 S39、S40。

**硬规则**

1. 查找只能通过框架的单一入口，业务代码不得绕过缓存直接访问数据源后自己塞进缓存。检查：数据源的访问函数只能在填充函数内部出现，不能在业务代码里直接调用。
2. 填充函数必须是幂等的只读取加计算，不在框架调用之外被业务重复触发。检查：填充函数没有被业务代码直接调用的痕迹。
3. 同一个键在填充进行中，第二个请求不得再次触发填充；框架必须保证这一点，不能让实现者自己判断。检查：对同一个键并发发起两次请求，断言填充函数只被调用一次。
4. 填充函数的返回必须能表达「取到」与「确实没有」两种结果，不能把异常和「没有」混在一起。检查：定义里这两种结果是不同的类型或枚举值。
5. 声明了负结果缓存的必须给出有效期，不允许「永久记为没有」。
6. 填充失败（既不是「取到」也不是「确实没有」，而是出错）不得被当成最终结果缓存下来；下一次请求应当重新触发填充。
7. 若声明了等待超时，超时后的行为必须是定义里写明的那一种（报忙、降级或自己兜底查询），不能静默返回空结果冒充「确实没有」。

**验收办法**

- 并发对同一个键发起多次请求，断言填充函数只执行一次，其余请求拿到相同结果。
- 对不存在的键查询两次，断言第二次没有再次触发填充（命中负结果）。
- 等负结果过期后再查一次，断言又触发了一次填充。
- 让填充函数本次抛出异常，断言这次失败不会被当成「没有」缓存下来，下次请求重新触发填充。
- 声明了等待超时时，让填充函数故意拖慢，断言等待者在超时后按定义里写的那种处理返回，而不是误判成「确实没有」。

**通用规矩**：除了上面的硬规则，还要守每张卡都适用的两条，见 [通用规矩](common-rules.md)：G1 缺省从严，放宽要显式写；G2 撞名、缺项、写了不生效，都当场报错。本卡已有对应规则的以本卡为准。

## 8. 遗留问题

- **页缓存只部分满足第 6 步**：读失败时既不记负结果，也不撤掉占位——folio 留在缓存里但没有 uptodate 位，下一个读者会重新尝试读（`filemap_read_folio` 失败路径，`mm/filemap.c:2491-2513`；`filemap_create_folio` 失败时 `folio_put`，`mm/filemap.c:2644-2650`，这一处是撤占位，但 `filemap_update_page` 里读失败时只是解锁不撤）。这与前三家「发布或转负结果」的写法不同，本卡按门槛表如实计入「前五步满足，第 6 步只部分」，没有把页缓存算进完全满足的三家。
- **regmap 寄存器缓存不计入**：读缓存没命中时直接读硬件再写回（`_regmap_read` `drivers/base/regmap/regmap.c:2825-2855`、`regcache_write` regcache.c），既没有占位标记，也没有「同一寄存器并发读只读一次硬件」的互斥，只靠整张 map 的锁顺序执行，判定为不满足第 3、5 步,放进门槛表的「看起来像」里（见门槛文件）。
- **inode 缓存 `iget_locked` 是「反过来」的写法**：占位（`I_NEW`）、等待（`wait_on_new_inode`）、成功发布（`unlock_new_inode`）、失败撤占位（`iget_failed`）都有，但框架不主动调一个「填充函数」——是调用方拿到带 `I_NEW` 的 inode 后自己去读盘填内容（例如 `fs/ext4/inode.c:5161` 起），框架只提供占位与发布的机制，不满足「框架调实现者的填充函数」这一步，归入门槛表的「看起来像」。
- **ACL 缓存不设等待**：用 `sentinel` 哨兵值探测并发，源码注释写明这是不常见的竞争，直接自己去取而不等别人完成，见 `fs/posix_acl.c:139-144` 的注释段落，不满足第 5 步，归入「看起来像」。
- **SUNRPC 缓存框架的填充是异步**：`cache_upcall` 只是把请求发给用户态守护进程，不保证本次调用内就拿到结果；`cache_check_rcu` 可能返回 `-EAGAIN` 让调用方稍后重试或排队等待（`net/sunrpc/cache.c:287-345`）。这与目录项缓存、内核密钥「填充函数同步跑完」不同，写卡时按旋钮处理，不单独扣分。
- **负结果有效期的两个数字未逐行核对是否可配置**：`key_negative_timeout`（60 秒）与 `CACHE_NEW_EXPIRY`（120 秒）都是常量，本卡只确认了常量本身，没有核对是否有运行时可调的路径。
- **`.cache_upcall =` 与 `.request_key\t=` 的计数只按本次 `rg -l`/`rg` 结果**，未扩大到整棵树做多种写法（例如跨行的函数指针赋值）的穷举，可能有遗漏。
- **等待超时的旋钮只在 SUNRPC 一家核实**：`cache_wait_req` 的 `req->thread_wait` 由调用方（nfsd 的各个使用点）决定具体数值，本卡没有逐个核对 nfsd 传入的具体超时值，只确认了「有超时参数、超时后转排队」这一机制本身存在。
- **目录项缓存的等待是否可能无限期**：`d_wait_lookup` 没有超时参数，理论上要等到占位者发布或撤占位为止；本卡没有核对占位者崩溃或长期卡住时是否有别的机制（如挂起检测）兜底。
- **核对情况（2026-12-16）**：写卡时逐条回源，全部引用通过 `tools/cite_check.py`（文件存在、行号在范围内、无歧义、所引行不是空行、行上能看到点名的标识符）。写完后从第 3、4 节随机抽了 5 条引用对照源码，位置和标识符都对得上。没有做过独立的第二遍核对（S01 到 S31 做过），解释性的文字也没有逐句复核。
