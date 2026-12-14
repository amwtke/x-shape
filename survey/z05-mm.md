# Zone 05：内存管理

> 范围：`mm/`（page_alloc、vmscan、shrinker、list_lru、mempool、memcontrol、page_counter、oom_kill、page-writeback、memory、vma/mmap、mmu_gather、vmstat、pagewalk、mmu_notifier、damon/）；`include/linux/`（mm.h、mm_types.h、gfp.h、gfp_types.h、page-flags.h、shrinker.h、mempool.h、mmzone.h、mmu_notifier.h、pagewalk.h、sched/mm.h、slab.h、damon.h、list_lru.h、pagevec.h）；`Documentation/mm/`、`Documentation/core-api/memory-allocation.rst`、`Documentation/admin-guide/cgroup-v2.rst` memory 一节。
> 实际读过的核心文件：mm/page_alloc.c（slowpath 4700-4994、fast path 5214-5277、get_page_from_freelist 3808-3970、gfp_to_alloc_flags 4496-4545、may_oom 4070-4150、direct_reclaim 4437-4468）；mm/vmscan.c（kswapd/pgdat_balanced/wakeup_kswapd/shrink_node 片段）；mm/shrinker.c（do_shrink_slab、shrinker_alloc/register）；mm/mempool.c（mempool_alloc）；mm/page_counter.c（charge/try_charge/protection）；mm/memcontrol.c（try_charge_memcg、memory_high/max_write、calculate_high_delay）；mm/oom_kill.c（oom_badness、out_of_memory 片段）；mm/page-writeback.c（balance_dirty_pages 片段）；mm/vmstat.c（__mod_zone_page_state）；mm/pagewalk.c、mm/mmu_notifier.c、mm/vma.c（call_mmap_prepare）、include/linux/{slab,gfp,gfp_types,mm_types,page-flags,pagewalk,mmu_notifier,shrinker,mempool,damon,sched/mm}.h、Documentation/core-api/memory-allocation.rst、cgroup-v2.rst 1267-1520。
> 路径均相对源码树根 `../linux-7.0`。

## 概览表

| # | 形状实例 | 一句话本质 | 最强证据 | 复现计数 | 置信度 |
|---|---|---|---|---|---|
| 05.1 | 逐级升级阶梯（Escalation Ladder） | 一次请求先走廉价快路径，失败后按固定顺序逐级加码（唤醒后台、放宽限制、同步回收、压缩、OOM），每级由调用者标志决定是否可进入 | mm/page_alloc.c:4710-4994 | 分配器内 1 处；同构实例：memcg try_charge、vmscan priority 循环 | 高 |
| 05.2 | 三水位加后台守护加同步兜底（Watermark + Daemon） | 用 min/low/high 三个阈值把「后台异步」和「同步阻塞」的触发点分开，后台在 low 被唤醒、在 high 睡眠 | mm/page_alloc.c:3914、mm/vmscan.c:6756、7361 | DAMON wmarks、dirty 双阈值、pcp high 同构；见 05.8/05.15 | 高 |
| 05.3 | 调用者上下文契约（GFP Context Contract） | 调用者用标志位声明「我能睡/能做 IO/能进文件系统」，被调用者据此裁剪行为；作用域 API 把标志从参数下沉到线程上下文 | include/linux/gfp_types.h:376-382、include/linux/sched/mm.h:249-267 | GFP_* 全树使用；memalloc_nofs_save 45 个文件 | 高 |
| 05.4 | 协作式回收（Shrinker：count/scan） | 缓存拥有者把「还有多少可释放」和「释放 N 个」两个回调注册给核心，核心统一决定压力与批量 | include/linux/shrinker.h:58-90、mm/shrinker.c:371-445 | shrinker_alloc 41 个文件（fs 19、drivers 14、mm 7、net 1） | 高 |
| 05.5 | 保前进预留池（Mempool） | 预先留 N 个元素，保证在分配器失败时请求仍能前进；可睡眠的调用不会返回 NULL | mm/mempool.c:552-590 | mempool_create/init 约 170 处（drivers 59、fs 17、block 6） | 高 |
| 05.6 | 层级记账与失败回滚（Hierarchical Charge） | 向上逐级 charge，任一级越限则把已 charge 的下级逐级撤销 | mm/page_counter.c:118-172 | page_counter 使用者：memcg、hugetlb_cgroup、cgroup misc 等（未全量计数） | 高 |
| 05.7 | 四界限限额与保护（min/low/high/max） | 一个资源两侧各两级：下界保护（硬/软）、上界约束（节流/硬杀） | Documentation/admin-guide/cgroup-v2.rst:1304-1384、mm/memcontrol.c:2355-2548 | 同构：memory/swap/hugetlb/pids 的 max 语义 | 高 |
| 05.8 | 脏页双阈值节流（Throttle by Two Thresholds） | 后台阈值只启动异步写回，硬阈值才阻塞写入者；中间用连续曲线平滑限速 | mm/page-writeback.c:75、92、813、1838、1845 | balance_dirty_pages_ratelimited 调用 24 个 .c 文件 | 中高 |
| 05.9 | 每 CPU 增量加阈值折叠（Per-CPU Delta + Fold） | 热路径只改本地增量，超过阈值才合并到全局 | mm/vmstat.c:345-372 | folio_batch_init 34 个文件；mmu_gather 见 05.9 | 高 |
| 05.10 | 缺页驱动的惰性物化（Fault-driven Materialization） | 先建映射结构、不填页；首次访问触发缺页，由 vm_ops 回调提供页，返回码位告诉核心下一步 | include/linux/mm_types.h:1593-1635、include/linux/mm.h:750-800 | `.fault =` 224 处、`.map_pages =` 42、`.page_mkwrite =` 28 | 高 |
| 05.11 | 声明式 VMA 描述（mmap_prepare + vm_area_desc） | 驱动只改一份描述符，core 校验后统一应用 | include/linux/mm_types.h:880-899、mm/vma.c:2638-2660 | `.mmap_prepare =` 55 处 48 个文件，对比 `.mmap =` 549 处（混有 proto_ops） | 中高 |
| 05.12 | 框架持循环的页表遍历（mm_walk_ops） | 核心持有多级循环与加锁，调用者只填各级回调 | include/linux/pagewalk.h:70-94、mm/pagewalk.c:598 | mm_walk_ops 定义 39 处 22 个文件（mm 14、arch 7、fs 1） | 中 |
| 05.13 | 订阅通知且成对（mmu_notifier） | 外部子系统订阅地址空间变化，核心在变化前后成对回调 | include/linux/mmu_notifier.h:64-215、mm/mmu_notifier.c:521-590 | mmu_notifier_ops 12 个文件；range_init 15 个文件 | 中高 |
| 05.14 | 宏生成访问器加策略参数（PAGEFLAG） | 一行宏声明一个标志，同时生成 test/set/clear 全家桶，策略参数决定对复合页的合法访问 | include/linux/page-flags.h:388-499 | page-flags.h 内 76 行宏调用 | 中 |
| 05.15 | 声明式规则：模式加动作加配额加水位（DAMOS） | 一条 scheme = 访问模式 + 动作 + 配额 + 水位 + 过滤器，引擎负责监控和应用 | include/linux/damon.h:258-330、468-480、545-580 | damon_new_scheme 在 reclaim.c/lru_sort.c/sysfs 构造；ops 3 套 | 中高 |
| 05.16 | 类型推导分配宏（kmalloc_obj） | 以类型/变量为入参，推导 size、返回类型化指针、flex 数组带 counted_by 计数 | include/linux/slab.h:990-1052 | 全树 17748 行；mm/ 128 行；残留旧式约 751 | 高 |

## 形状实例

### 05.1 逐级升级阶梯（Escalation Ladder）

- **本质**：一次请求按固定顺序逐级加码；每一级都有明确的进入条件和「放弃」出口，调用者用标志位决定自己最多能走到哪一级。
- **内核里解决的问题**：在「便宜时不付出昂贵代价」和「必须成功时不轻易失败」之间，用一条有序阶梯取代 ad hoc 判断。
- **骨架**：快路径 `__alloc_frozen_pages_noprof` mm/page_alloc.c:5214-5277，先 `gfp &= gfp_allowed_mask` + `current_gfp_context`（5229-5237），再一次 `get_page_from_freelist`（水位 `ALLOC_WMARK_LOW`，5218、5250），失败进 `__alloc_pages_slowpath`（5263）。慢路径是 4710-4994 的一个 `restart/retry/nopage` 状态机。
- **槽位**：调用者填的是 gfp 掩码（见 05.3），不是回调。阶梯的每一级通过 `alloc_flags`（mm/internal.h:1350-1385）和 gfp 位被打开或关闭。
- **不变式**：
  - `__GFP_NOFAIL` 必须同时带 `__GFP_DIRECT_RECLAIM`，且不允许在 `PF_MEMALLOC` 上下文，违者 `WARN_ON_ONCE`（page_alloc.c:4730-4742）。
  - `gfp_to_alloc_flags` 里 `__GFP_HIGH` 与 `ALLOC_MIN_RESERVE`、`__GFP_KSWAPD_RECLAIM` 与 `ALLOC_KSWAPD` 位值必须相等，由 `BUILD_BUG_ON` 守护（4505-4506）。
  - 「No `goto retry` 可放在 cpuset 竞态检查之上，除非只执行一次」（4897-4904）。
  - 重试必须有进展检测或预算：`no_progress_loops` 与 `should_reclaim_retry`（4600、4906）、`compaction_retries` 与 `should_compact_retry`（4916）、memcg 侧 `MAX_RECLAIM_RETRIES`=16（mm/internal.h:610）。
- **强制手段**：`gfp_t` 是 `__bitwise` 类型（include/linux/types.h:163）、sparse 检查位混用；`BUILD_BUG_ON`；`WARN_ON_ONCE_GFP`；`might_alloc()`（sched/mm.h:315）在入口做 lockdep/sleep 检查（page_alloc.c:5018）；`should_fail_alloc_page` 故障注入（5024）。
- **典型实现者**：页分配器 page_alloc.c:4710；memcg 电荷 memcontrol.c:2355-2548（同一阶梯：stock、charge、reclaim、drain、retry、OOM、force）；vmscan 的 `priority` 递减循环（do_try_to_free_pages，vmscan.c:6344）。
- **复现计数**：同构阶梯在 3 处（page_alloc、memcg、vmscan/shrinker `priority`）。本次未做 rg 计数，复现性依据通读三处源码。
- **7.0 现状**：新增 `compact_first`（4727、4759-4763）：高阶或不可移动的高阶请求先压缩再回收；`defrag_mode`（4479、4923）；`ALLOC_TRYLOCK`（internal.h:1381）与 `kmalloc_nolock`（slab.h:958）支持不可自旋的上下文。
- **业务类比**（猜想）：对外调用的「降级阶梯」：先本地缓存、再主库、再备库、再人工；每个调用方用能力标志声明自己能走到哪一级。这填「配额与背压」的空白。
- **与其它形状的关系**：每一级内部由 05.2（水位）判定；标志来自 05.3；最后一级是 OOM（见特别问题 1）。
- **置信度**：高。遗留：阶梯顺序在源码里是隐式的 goto 图，不是可声明的表；要产品化须自行把阶梯声明成数据。

### 05.2 三水位加后台守护加同步兜底（Watermark + Daemon）

- **本质**：free 低于 low 唤醒后台线程异步回收，回收到 high 才睡眠；若低于 min 且后台来不及，请求者自己同步回收。
- **骨架**：
  - 水位枚举 `WMARK_MIN/LOW/HIGH` include/linux/mmzone.h:709-711，访问器 1085-1095。
  - 判定 `__zone_watermark_ok` mm/page_alloc.c:3602，`ALLOC_RESERVES` 时 `min -= min/2`（3612-3620）。
  - 快路径用 low（5218）；慢路径 `gfp_to_alloc_flags` 改用 `ALLOC_WMARK_MIN`（4498）；`ALLOC_NO_WATERMARKS` 绕过（3932-3934）。
  - 唤醒：慢路径 4798-4799 `wake_all_kswapds`，4470-4493；`wakeup_kswapd` vmscan.c:7361，若节点已平衡或 hopeless 则不唤醒（7386-7388）。
  - 睡眠条件：`pgdat_balanced` 用 `high_wmark_pages`（vmscan.c:6756-6790）；`kswapd_try_to_sleep` 先睡 HZ/10 再深睡（7183-7240）。
  - kswapd 自己打上 `PF_MEMALLOC | PF_KSWAPD`（vmscan.c:7299，源码注释「never get caught in the normal page freeing logic」）。
  - 另有 `ZONE_BELOW_HIGH` 位，让 pcp 在低于 high 时缩小 `pcp->high`（page_alloc.c:3902-3911）。
- **槽位**：调参（`min_free_kbytes`、`watermark_scale_factor`），没有回调。
- **不变式**：后台线程自己不得进入直接回收（PF_MEMALLOC 阻断，4841-4842）；`ALLOC_KSWAPD` 缺失则整级跳过（4798）；唤醒必须在重试前，注释「Ensure kswapd doesn't accidentally go to sleep as long as we loop」（4797）。
- **强制手段**：BUILD_BUG_ON（page_alloc.c:3932 `ALLOC_NO_WATERMARKS < NR_WMARK`）；trace 点；PSI（`psi_memstall_enter`，page_alloc.c:4445）。
- **典型实现者**：全局 kswapd（vmscan.c:7280）；memcg 的 `memory.high` 路径（05.7）；DAMON wmarks（05.15）。
- **7.0 现状**：新增 `kswapd_test_hopeless`（vmscan.c:511、6449、6858、7386）：kswapd 失败计数过多时判定节点「无望」，把压力交给直接回收；失败计数 `kswapd_failures` 见 7124、7409。
- **业务类比**（猜想）：队列堆积的三档：高于 low 异步扩容消费者，到 min 则让生产者同步限速。填「配额与背压」。
- **与其它形状的关系**：05.1 的第 4-5 级；05.8 是同一结构施加于脏页。
- **置信度**：高。

### 05.3 调用者上下文契约（GFP Context Contract）

- **本质**：调用者用一个位掩码声明自己所处的上下文与能力（能否睡、能否 IO/FS、是否可用保留内存），被调用者只读这个掩码来选择行为；再用「作用域 API」把掩码从逐层参数下沉到任务状态。
- **骨架**：
  - 位定义 include/linux/gfp_types.h：`__GFP_DIRECT_RECLAIM` 257、`__GFP_KSWAPD_RECLAIM` 258、`__GFP_RECLAIM` 259。
  - 预置组合 gfp_types.h:376-389：
    - `GFP_ATOMIC = __GFP_HIGH|__GFP_KSWAPD_RECLAIM`（376，没有 DIRECT_RECLAIM，不能睡）
    - `GFP_KERNEL = __GFP_RECLAIM|__GFP_IO|__GFP_FS`（377）
    - `GFP_NOWAIT = __GFP_KSWAPD_RECLAIM|__GFP_NOWARN`（379）
    - `GFP_NOIO = __GFP_RECLAIM`（380）
    - `GFP_NOFS = __GFP_RECLAIM|__GFP_IO`（381）
    - `GFP_USER`（382）、`GFP_HIGHUSER_MOVABLE`（386）
  - 作用域 API：`memalloc_nofs_save/restore` sched/mm.h:387/400，`memalloc_noio_*` 357/370，`memalloc_noreclaim_*` 428/441，`memalloc_pin_*` 456/469；折叠点 `current_gfp_context` sched/mm.h:249-267，在分配器入口调用（page_alloc.c:5237）。
  - 对应的任务标志 `PF_MEMALLOC` 等 include/linux/sched.h:1763、1770、1771、1781。
- **槽位**：每个 `kmalloc/alloc_pages` 调用的 gfp 参数；进入「不可重入文件系统/IO」临界区时调用 `memalloc_nofs_save()`。
- **不变式**：
  - NOIO 蕴含 NOFS（sched/mm.h:254-261 注释）。
  - 作用域 API 成对，`save` 返回值必须交给 `restore`（签名 `unsigned int memalloc_nofs_save(void)`）。
  - 无 `__GFP_DIRECT_RECLAIM` 的请求遇到失败直接放弃，不进回收（page_alloc.c:4836-4838）。
  - `__GFP_NOFAIL` 无 DIRECT_RECLAIM 的被忽略并返回 NULL（4972-4973）。
  - 不带 `__GFP_FS` 的请求不会触发全局 OOM kill，只会假装有进展并重试（oom_kill.c:1146-1150，例外是 memcg OOM）。
  - 重试循环应使用 `memalloc_retry_wait(gfp)`（sched/mm.h:281-288 注释）。
- **强制手段**：`__bitwise gfp_t`（types.h:163）；lockdep 的 `fs_reclaim_acquire/release`（sched/mm.h:270-278）让「持锁后 GFP_KERNEL 分配而该锁又在回收路径被取」被 lockdep 抓到；`might_alloc`；Documentation/core-api/gfp_mask-from-fs-io.rst 与 memory-allocation.rst:74-79 明确推荐作用域 API。
- **典型实现者**：页分配器（page_alloc.c:5237）；mempool（mm/mempool.c:554 `mempool_adjust_gfp`）；memcg（memcontrol.c:2368 `gfpflags_allow_spinning`、2407 `gfpflags_allow_blocking`）。
- **复现计数**：`rg -n "GFP_NOFS" -g '*.[ch]' .` 1150 行；`GFP_NOIO` 629 行；`rg -c "memalloc_nofs_save" -g '*.c' .` 45 个文件；`memalloc_noio_save` 25 个文件。抽查：作用域 API 仍远少于旧式标志，迁移尚未完成。
- **7.0 现状**：作用域 API 取代逐层传标志（docs 推荐），但旧标志仍大量存在；新增 `ALLOC_TRYLOCK`/`kmalloc_nolock`。
- **业务类比**（猜想）：请求上下文里的「能力位」（可阻塞、可调用外部系统、可写库），放在线程/请求作用域里而不是每个函数传参，下层据此降级。填「槽位上的权限钩子」空白的一部分。
- **与其它形状的关系**：是 05.1 阶梯的入口参数；与 05.5（mempool 会按 gfp 调整）配套。
- **置信度**：高。

### 05.4 协作式回收（Shrinker：count/scan）

- **本质**：缓存拥有者注册「数一数」与「释放 N 个」两个回调；核心根据内存压力（`priority`）、对象数和 `seeks` 决定扫描量，按批调用。
- **骨架**：
  - 触发：`shrink_slab`（调用点 vmscan.c:4928、6022、435），memcg 版 `shrink_slab_memcg` mm/shrinker.c:469。
  - 核心算法 `do_shrink_slab` shrinker.c:371-445：`count_objects` 取 freeable；`freeable==0 || SHRINK_EMPTY` 直接返回（385）；`delta = freeable >> priority * 4 / seeks`（392-397）；按 `batch` 循环调 `scan_objects`（421-433）；返回 `SHRINK_STOP` 则中止（438-439）。
  - 生命周期两段式：`shrinker_alloc(flags, fmt, ...)` shrinker.c:678（`kzalloc_obj` 分配、设 `SHRINKER_ALLOCATED`、默认 `seeks=DEFAULT_SEEKS`），调用者填回调后再 `shrinker_register` 738-757（挂入链表、`refcount_set(&shrinker->refcount,1)` 发布），`shrinker_free` 769。
- **槽位**：`struct shrinker` 的 `count_objects`、`scan_objects`、`batch`、`seeks`、`flags`（include/linux/shrinker.h:83-90），标志 `SHRINKER_NUMA_AWARE`、`SHRINKER_MEMCG_AWARE`、`SHRINKER_NONSLAB`（126-132）。代码摘录（fs/super.c:380-386，791）：

```c
s->s_shrink = shrinker_alloc(SHRINKER_NUMA_AWARE | SHRINKER_MEMCG_AWARE, ...
s->s_shrink->scan_objects = super_cache_scan;
s->s_shrink->count_objects = super_cache_count;
...
shrinker_register(s->s_shrink);
```
- **不变式**：
  - 返回值协议：`count` 无对象返回 `SHRINK_EMPTY`，无法确定返回 0；`scan` 返回释放数或 `SHRINK_STOP`（shrinker.h:58-59、63-78 注释）。
  - 「count 回调里不做死锁检查」，因为未执行的扫描量会累积到下次（shrinker.h:66-68）。
  - 必须用 `shrinker_alloc` 动态分配，直接静态定义会在 register 时告警（shrinker.c:738-742 的 `pr_warn`）。
  - 先填槽再 register，发布是最后一步（register 末尾才 `refcount_set`，mm/shrinker.c:757）。
- **强制手段**：`SHRINKER_ALLOCATED` 位检查；debugfs 名字（`shrinker_debugfs_name_alloc`）；类型化函数指针签名。
- **典型实现者**：fs/super.c:380（superblock 缓存）；fs/xfs/xfs_buf.c、fs/nfsd/filecache.c、drivers/gpu/drm/i915/gem/i915_gem_shrinker.c、drivers/android/binder_alloc.c。
- **复现计数**：`rg -c "shrinker_alloc\(" -g '*.c' .` 共 41 个文件：fs 19、drivers 14、mm 7、net 1。抽查 super.c、i915、binder_alloc 皆为真实注册，非误匹配。
- **7.0 现状**：旧的 `register_shrinker`/`unregister_shrinker` 未在 mm/shrinker.c 中找到（只检索了该文件），现为 alloc/register/free 三件套。与 `list_lru`（mm/list_lru.c、17 个 .c 使用）常配对：`list_lru_add/del`（list_lru.h:115、155）、`list_lru_walk_one`（233）、回调返回 `enum lru_status`（list_lru.h:19-29）。
- **业务类比**（猜想）：各业务缓存（字典、风控名单、会话）向「资源管家」注册 count/evict 两个回调，由管家在系统压力下统一驱动。填「对象生命周期」「配额与背压」。
- **与其它形状的关系**：被 05.1 阶梯（直接回收）和 05.2（kswapd）调用；回调的返回码是 05.17 的一例。
- **置信度**：高。

### 05.5 保前进预留池（Mempool）

- **本质**：创建时预分配 `min_nr` 个元素；分配器失败时从池中取；池空时可睡眠的调用等待回收，因此在 `__GFP_DIRECT_RECLAIM` 下不会返回 NULL。
- **骨架**：`mempool_alloc_noprof` mm/mempool.c:552-590：先用调整过的 gfp（`mempool_adjust_gfp`，554）调 `pool->alloc`，失败后从池取，仍失败则恢复完整 gfp 再试，`__GFP_DIRECT_RECLAIM` 时无限循环（582-584）。文档（537-550）写明「Allocation failure can only happen when @gfp_mask does not include %__GFP_DIRECT_RECLAIM」。
- **槽位**：`mempool_create(min_nr, alloc_fn, free_fn, pool_data)`（include/linux/mempool.h:58），内置 slab/kmalloc/page 三套预置（86-115）。
- **不变式**：`__GFP_ZERO` 不支持（`VM_WARN_ON_ONCE`，mempool.c:557）；`mempool_free` 必须归还（708）；池的 `min_nr` 是保证数量，resize 不保证成功增长（336-350 注释）。
- **强制手段**：`VM_WARN_ON_ONCE`；故障注入 `fail_mempool_alloc`（561）；`might_alloc`。
- **典型实现者**：bio 池（block/ 6 个文件）、drivers 59 个文件、fs 17 个文件。
- **复现计数**：`rg -n "mempool_create|mempool_init" -g '*.c' .` 170 行；按顶层目录：drivers 59、fs 17、block 6、net 4、mm 3、lib 2。
- **7.0 现状**：类型名为 `struct mempool`（mempool.h:50）；新增批量接口 `mempool_alloc_bulk`（mempool.c:492）、`mempool_alloc_preallocated`（604）、`mempool_free_bulk`（627）。
- **业务类比**（猜想）：关键路径（支付落账、回滚补偿）预留连接/线程/内存份额，保证系统在过载时最关键的工作仍能前进。
- **与其它形状的关系**：05.3 标志决定它能否睡等；与 05.1 互补（阶梯可能失败，池保证不失败）。
- **置信度**：高。

### 05.6 层级记账与失败回滚（Hierarchical Charge）

- **本质**：对一个节点收费就是对它及所有祖先收费；任一级越限，已收的下级逐级撤销，并返回「第一个失败的节点」。
- **骨架**：
  - `page_counter_try_charge` mm/page_counter.c:118-172：每级先 `atomic_long_add_return` 投机加（142），若 `new > c->max` 立刻减回（143-144）并记 `*fail = c`（152），跳到 `failed:` 对已成功的下级调用 `page_counter_cancel`（167-169）。
  - `page_counter_charge` 76-107 不看限额，用于强制记账；`page_counter_uncharge` 179-185 对称逐级撤销。
  - memcg 上层：`try_charge_memcg` memcontrol.c:2355：先 `consume_stock`（2371，每 CPU 预取批量），再 memsw 然后 memory 两个计数器，memory 失败要回退 memsw（2378-2383）。
- **槽位**：`struct page_counter` 的 `max`、`high`、`min`、`low`，`parent` 指针；使用者填的是父子关系和限额值。
- **不变式**：
  - 失败必须回滚，且只回滚到 `*fail` 之前（168）。
  - 统计 `failcnt` 只用于报告，允许竞态（148-151 注释）。
  - 与 `page_counter_set_max` 并发时，`atomic_long_add_return` 隐含的全屏障保证二者之一看到对方（135-141 注释）。
  - 强制记账（NOFAIL、PF_MEMALLOC）走 `page_counter_charge`，允许暂时超限（memcontrol.c:2471-2488）。
- **强制手段**：原子操作语义与注释；`data_race()` 标注；KUnit/selftests（未核查）。
- **典型实现者**：memcg（memcontrol.c:2380）；hugetlb_cgroup（mm/hugetlb_cgroup.c，未读源码，仅知有 `kzalloc_obj` 命中 3 处）；kmem/tcp 记账（未核查）。
- **复现计数**：本次未统计 `page_counter_try_charge` 使用者数量；仅以 memcg 为准，复现性中等。
- **7.0 现状**：`page_counter` 带 `track_failcnt`、`local_watermark`（page_counter.c:101-104）。
- **业务类比**（猜想）：多租户 SaaS 的层级配额（租户、部门、用户）：扣减从叶子到根，任一级拒绝则全部回滚；强制扣减留给内部必须成功的流程。直接填「跨步骤补偿回滚」与「配额」空白。
- **与其它形状的关系**：05.7 的四个界限住在这个计数器里；05.1 同款阶梯。
- **置信度**：高；复现性待补计数。

### 05.7 四界限限额与保护（min/low/high/max）

- **本质**：对一个资源同时提供两级下界（保护）和两级上界（约束）；越下界保护是否尊重由「是否还有别人可回收」决定，越上界是节流还是杀由界限种类决定。
- **骨架 / 语义 / 代码位置**：

| 界限 | 语义（文档） | 代码 |
|---|---|---|
| `memory.min` | 硬保护：有效 min 以内永不回收，若没有未受保护的可回收内存则触发 OOM。cgroup-v2.rst:1304-1325 | `mem_cgroup_below_min` include/linux/memcontrol.h:633-641；shrink_node 里 `continue` 跳过（mm/vmscan.c:5997-6002）；MGLRU 版 4139、4818、4915 |
| `memory.low` | 软保护：有效 low 以内不回收，除非未受保护的 cgroup 已无可回收。1327-1348 | `mem_cgroup_below_low` memcontrol.h:623-631；vmscan.c:6003-6015 跳过并置 `memcg_low_skipped`；do_try_to_free_pages 末尾若有 skipped 则 `memcg_low_reclaim=1` 重试（6430-6436） |
| `memory.high` | 节流线：超过则任务被限速并承受重度回收；永不触发 OOM，极端情况可被突破。1350-1374 | `try_charge_memcg` 的 `done_restock`：记 `memcg_nr_pages_over_high` 并 `set_notify_resume`（memcontrol.c:2503-2534）；返回用户态时 `mem_cgroup_handle_over_high`（include/linux/resume_user_mode.h:59）；延迟随超额平方增长 `calculate_high_delay` memcontrol.c:2228-2255；写入口 `memory_high_write` 4390-4434（O_NONBLOCK 跳过同步回收，4406） |
| `memory.max` | 硬限：到顶且回收不下来则在 cgroup 内 OOM。1376-1384 | `page_counter_try_charge` 的 `new > c->max`（page_counter.c:143）；`try_charge_memcg` 先回收后 OOM（memcontrol.c:2413-2461，`mem_cgroup_oom` 1706）；`memory_max_write` 4442-4491（循环回收，最终 `mem_cgroup_out_of_memory` 4483-4484） |

  - 有效保护计算 `effective_protection` mm/page_counter.c:337-410：`protected = min(usage, setting)`（347），兄弟总需求超过父亲所赋予时按实际使用比例分摊（358-359），有余量时按未保护用量成比例分配（397-406，`recursive_protection`）；入口 `page_counter_calculate_protection` 424，注释「This function is not stateless! 只能在自顶向下遍历里用」（421-422）。
- **槽位**：cgroup 文件的写值（`memory.min/low/high/max`），内核侧无回调。
- **不变式**：
  - `max` 越限时 `GFP_NOWAIT` 类（不能阻塞）直接 `-ENOMEM`（memcontrol.c:2407-2408、2469-2470），`__GFP_NOFAIL|__GFP_HIGH` 才强制通过（2469）。
  - `PF_MEMALLOC` 上下文强制通过，防回收递归（2401-2402）。
  - `__GFP_NORETRY`、`__GFP_RETRY_MAYFAIL` 都使 charge 提前失败而不 OOM（2427-2428、2444-2445）。
  - OOM 仅限 `order <= PAGE_ALLOC_COSTLY_ORDER`（memcontrol.c:1706-1710）。
- **强制手段**：文档（cgroup-v2.rst）；memory event 计数 low/high/max/oom/oom_kill（memcontrol.c:4497-4509）；selftests 未核查。
- **典型实现者**：memcg 本体；hugetlb_cgroup、swap（`memory.swap.max`，cgroup-v2.rst:1841）使用相同的 page_counter 模型。
- **复现计数**：同构资源模型的 cgroup 文件数未统计，仅证 memory 与 swap。
- **7.0 现状**：保护的计算是「相对有效值（emin/elow）」模型；`memory.high` 的 O_NONBLOCK 语义（文档 1364-1374）已在。
- **业务类比**（猜想）：租户资源的「保底额度、软上限、硬上限」：软上限超了降速不拒绝，硬上限超了才拒；保底额度在整体吃紧时才被动用。填「配额与背压」的核心。
- **与其它形状的关系**：存放在 05.6 的计数器里；high 的节流是 05.2 水位思想的延伸。
- **置信度**：高。

### 05.8 脏页双阈值节流（Throttle by Two Thresholds）

- **本质**：脏页超过「后台阈值」只让后台线程开始写；到「freerun 上限」以上才让写入者按位置比例被连续地限速，触顶时最大暂停。
- **骨架**：
  - 默认值：`dirty_background_ratio = 10`（mm/page-writeback.c:75）、`vm_dirty_ratio = 20`（92）；`domain_dirty_limits` 347-406，且 `bg_thresh >= thresh` 时取 `thresh/2`（402-403）。
  - freerun 区：`dirty_freerun_ceiling = (thresh + bg_thresh)/2`（813-816）；`balance_dirty_pages` 1802：`nr_dirty > bg_thresh && !writeback_in_progress` 则 `wb_start_background_writeback`（1838-1839）；freerun 内直接 `break` 不暂停（1845-1859）；超出则按 `pos_ratio` 计算 `task_ratelimit` 并 `pause`（1907-1927）。
  - 调用点 `balance_dirty_pages_ratelimited`（2115）被写路径调用，24 个 .c 文件。
  - 分配器侧的配合：`__GFP_WRITE` 使 fast path 检查节点脏页上限 `node_dirty_ok`（page_alloc.c:3836-3857、5031）。
- **槽位**：sysctl `dirty_background_ratio/dirty_ratio`；文件系统在 `write_iter` 里调用 `balance_dirty_pages_ratelimited`。
- **不变式**：慢路径放弃 per-node 脏页检查（`ac.spread_dirty_pages = false`，page_alloc.c:5255；注释 3849-3850）；不管 bg 与 strictlimit，没有写回在进行时必须启动（1861-1880 注释）。
- **强制手段**：sysctl handler 范围处理（page-writeback.c:479、508 的 handler）；tracepoints；文档。
- **典型实现者**：全局 `gdtc` 与 memcg `mdtc` 两个域同时算，取较小的 `pos_ratio`（1893-1905）。
- **复现计数**：`rg -l balance_dirty_pages_ratelimited -g '*.c' .`：24 个 .c 里 fs 9、mm 3、drivers 1（其余为 header/重复）。
- **7.0 现状**：与我记忆相符；种子里的「双阈值」是简化，实际是「bg 启动后台 + freerun 之上的连续曲线 + 上限」。
- **业务类比**（猜想）：写入速率限制：低水位不限速并异步刷盘；高水位前按负载线性放慢；极限时阻塞。填「配额与背压」。
- **与其它形状的关系**：05.2 同构；05.7 的 memcg 脏页域并联。
- **置信度**：中高。

### 05.9 每 CPU 增量加阈值折叠（Per-CPU Delta + Fold / Batch）

- **本质**：热路径只写本 CPU 的小增量或小批，超过阈值或批满才合并到共享状态。
- **骨架 / 实例**：
  - vmstat：`__mod_zone_page_state` mm/vmstat.c:345-372：本地 `x = delta + *p`，`abs(x) > t` 才 `zone_page_state_add` 并清零（364-370）；阈值由 `calculate_pressure_threshold` 201、`calculate_normal_threshold` 225、`refresh_zone_stat_thresholds` 275 动态设定（压力下阈值变小）；周期折叠 `refresh_cpu_vm_stats` 799、`fold_diff` 761。
  - pcp 页链：`struct per_cpu_pages` include/linux/mmzone.h:744-760（`count/high/batch/lists`），`rmqueue_pcplist` page_alloc.c:3367、`free_pcppages_bulk` 1486、`rmqueue_bulk` 2547；`high` 根据水位动态收缩（2594-2600）；直接回收失败后 `drain_all_pages`（4458-4461）。
  - folio_batch：include/linux/pagevec.h:28-33（`PAGEVEC_SIZE`=31，行 15）。
  - mmu_gather：`tlb_gather_mmu` mm/mmu_gather.c:443、`tlb_flush_mmu` 402、`tlb_finish_mmu` 496；批大小 `MAX_GATHER_BATCH`（include/asm-generic/tlb.h:279）。
- **槽位**：使用者调用「入批、批满、收尾」API；阈值由核心管理。
- **不变式**：批必须 finish（`tlb_gather_mmu`/`tlb_finish_mmu` 配对）；读精确值要走 snapshot（如 `zone_page_state_snapshot`，未核对行号）；在 PREEMPT_RT 下用 `preempt_disable_nested` 保证 RMW（vmstat.c:355-362 注释）。
- **强制手段**：lockdep、`this_cpu_*` 访问器（`__this_cpu_read`）；`__percpu` 注解由 sparse 检查。
- **复现计数**：`folio_batch_init` 34 个文件（fs 21、mm 9、drivers 3、net 1）；`tlb_gather_mmu` 16 个文件。
- **7.0 现状**：`PAGEVEC_SIZE` 31；folio_batch 取代 pagevec（只见前者头文件）。
- **业务类比**（猜想）：高并发计数、日志、指标：本地累积，阈值或定时合并；批满再提交。可迁移，但偏性能技巧；业务价值在「读精确值要付出额外代价」这条约定。
- **与其它形状的关系**：与 05.2 的 pcp 水位联动；mmu_gather 属于 05.13 的前置。
- **置信度**：高（机制），业务迁移度中。

### 05.10 缺页驱动的惰性物化（Fault-driven Materialization）

- **本质**：先建立 VMA（只是区间与规则），页在首次访问时才由 vm_ops 回调填充；回调返回「按位组合的结果码」，核心据此决定重试、SIGBUS、OOM 或继续。
- **骨架**：`handle_mm_fault` mm/memory.c:6589 → `__handle_mm_fault` 6355 → `handle_pte_fault` 6273 → `do_pte_missing` 4472 → `do_fault` 5903 → 分支 `do_read_fault` 5779 / `do_cow_fault` 5811 / `do_shared_fault` 5853；写保护缺页 `do_wp_page` 4149 → `wp_page_copy`（写时复制）3758 / `wp_page_shared` 3972；匿名页 `do_anonymous_page` 5217；写共享页前调用 `do_page_mkwrite` 3578（回调 3589）。
- **槽位**：`struct vm_operations_struct` include/linux/mm.h:750-805：`open/close/may_split/mremap`、`fault`（766）、`huge_fault`（767）、`map_pages`（768）、`page_mkwrite`（774）、`pfn_mkwrite`（777）、`access`（783）。结果码 `enum vm_fault_reason` include/linux/mm_types.h:1593-1635：`VM_FAULT_OOM=0x1, SIGBUS=0x2, MAJOR=0x4, HWPOISON, SIGSEGV, NOPAGE=0x100, LOCKED=0x200, RETRY=0x400, FALLBACK, DONE_COW, NEEDDSYNC, COMPLETED`；`VM_FAULT_ERROR` 组合 1639；类型 `vm_fault_t` 为 `__bitwise`（1591）。
- **不变式**：`->fault` 要么返回已加锁的页（配 `VM_FAULT_LOCKED`），要么自己装好 pte 返回 `VM_FAULT_NOPAGE`（mm_types.h:1602-1604 注释）；`VM_FAULT_RETRY` 表示已释放 mmap 锁需重试；`vmf_insert_page_mkwrite` 之类的「vmf_*」辅助函数直接返回 `vm_fault_t` 而不是 errno（mm/memory.c:2824）。
- **强制手段**：`vm_fault_t` 是 `__bitwise`，sparse 会拒绝混用 errno；coccinelle（`vm_fault_t` 转换曾大批量完成，细节未核对）；trace（`VM_FAULT_RESULT_TRACE`）。
- **典型实现者**：`filemap_fault`（16 处 `.fault = filemap_fault`）；shmem；dax（`huge_fault`）。
- **复现计数**：`rg -n "\.fault\s*=" -g '*.c' .` 224；`.map_pages` 42；`.page_mkwrite` 28；`.huge_fault` 9。`vm_operations_struct` 定义（含 const）约 149 处。抽查 `.fault = filemap_fault` 16 处皆为文件系统 vm_ops，非误匹配。
- **7.0 现状**：`huge_fault` 带 order 参数（mm.h:767）；mmap 侧见 05.11。
- **业务类比**（猜想）：「懒加载 + 结果码」：对象/聚合先建壳，首次访问时由处理器填充，处理器返回结构化结果码（重试、已完成、失败、需要补偿）。与「状态机」类似但由访问触发。
- **与其它形状的关系**：由 05.11 的 desc 设置 `vm_ops`；填充时走 05.1 分配，05.6 记账。
- **置信度**：高。

### 05.11 声明式 VMA 描述（mmap_prepare + vm_area_desc）

- **本质**：驱动只读写一份描述符（范围、标志、vm_ops、私有数据、后续动作），由 core 校验并应用到真正的 VMA；替代驱动直接改 `vm_area_struct` 的旧 `.mmap`。
- **骨架**：`call_mmap_prepare` mm/vma.c:2638-2660：调 `vfs_mmap_prepare`（fs.h:2073），再 `call_action_prepare`，然后只取允许的字段回写 `map->pgoff / vm_file / vma_flags / page_prot / vm_ops / vm_private_data`（2649-2657）；动作的完成 `mmap_action_prepare/complete` mm/util.c:1322/1348。旧驱动由兼容层承接：`vfs_mmap` 遇到 `.mmap_prepare` 走 `compat_vma_mmap`（fs.h:2068-2071，util.c:1200）。
- **槽位**：`int (*mmap_prepare)(struct vm_area_desc *)`（include/linux/fs.h:1969）。`struct vm_area_desc` mm_types.h:880-899 分三类：不可变（`mm/file/start/end`，const）、可变（`pgoff/vm_file/vma_flags/page_prot`）、只写（`vm_ops/private_data`）+ `struct mmap_action action`。动作类型只有 `MMAP_NOTHING/MMAP_REMAP_PFN/MMAP_IO_REMAP_PFN`（813-817），另有 `success_hook/error_hook`（843、852）。辅助：`mmap_action_remap_full`、`mmap_action_ioremap_full`（mm.h:4045、4075）、`vma_desc_set_flags` 等（mm.h:1197-1211）。摘录（mm/secretmem.c:121-134）：

```c
static int secretmem_mmap_prepare(struct vm_area_desc *desc)
{
	const unsigned long len = vma_desc_size(desc);
	if (!vma_desc_test_flags(desc, VMA_SHARED_BIT, VMA_MAYSHARE_BIT))
		return -EINVAL;
	vma_desc_set_flags(desc, VMA_LOCKED_BIT, VMA_DONTDUMP_BIT);
	if (!mlock_future_ok(desc->mm, /*is_vma_locked=*/ true, len))
		return -EAGAIN;
	desc->vm_ops = &secretmem_vm_ops;
	return 0;
}
```
- **不变式**：`.mmap` 与 `.mmap_prepare` 互斥，且至少有一个，违者 `WARN_ON_ONCE`（fs.h:2048-2059 `can_mmap_file`）；描述符中核心状态是 const（mm_types.h:882-883）；`success_hook` 在 VMA 写锁下执行，「绝对最少的工作」（mm_types.h:835-842）。
- **强制手段**：const 字段与类型；`WARN_ON_ONCE`；`vma_flags_t` 为不透明类型，必须经 helper 访问（mm_types.h:863-869 注释）。
- **典型实现者**：mm/shmem.c:5226；mm/secretmem.c:143；fs/ext4/file.c:967、fs/xfs/xfs_file.c:2035、fs/erofs/data.c:518；drivers/dax/device.c:389；drivers/char/mem.c:651、687。
- **复现计数**：`rg -c "\.mmap_prepare\s*=" -g '*.c' .` 合计 55 处，分布 fs 41 文件、mm 2、drivers 2、kernel 1、block 1；对比 `\.mmap\s*=` 合计 549 处，但这个数混有 `proto_ops`、tools/、sound 等不同类型，不能直接当迁移分母。迁移进行中。
- **7.0 现状**：种子判断基本属实，但并非「纯声明式」：desc 的可变字段允许直接赋值，真正「声明」的只是 `action`；动作词汇只有 3 种。VMA 标志换成 `vma_flags_t` 位图。旧回调尚未删除。
- **业务类比**（猜想）：插件不直接改核心对象，只提交一份「变更申请单」，核心校验后应用；申请单中的字段分为只读、可改、只写。直接填「对外接口的版本演进」「槽位上的权限钩子」空白：用 const/只写区分权限。
- **与其它形状的关系**：产出 05.10 的 vm_ops；与 05.12（核心持循环）同属「控制反转」。
- **置信度**：中高。

### 05.12 框架持循环的页表遍历（mm_walk_ops）

- **本质**：核心持有五级页表循环、加锁与 VMA 迭代；调用者只填各级「看到一个条目」的回调。
- **骨架**：`walk_page_range` mm/pagewalk.c:598，内部 `walk_pgd_range` 289 → `walk_p4d_range` 251 → `walk_pud_range` 186 → `walk_pmd_range` 97 → `walk_pte_range` 62；兄弟入口 `walk_page_vma` 747、`walk_kernel_page_table_range` 626、`walk_page_mapping` 797。加锁由 `ops->walk_lock` 声明（`process_mm_walk_lock` 438-443，`PGWALK_RDLOCK` 时 `mmap_assert_locked`）。
- **槽位**：`struct mm_walk_ops` include/linux/pagewalk.h:70-94：`pgd/p4d/pud/pmd/pte_entry`、`pte_hole`、`hugetlb_entry`、`test_walk`（返回 0 走、1 跳过、负值中止，49-55）、`pre_vma/post_vma`、`install_pte`、`walk_lock`。回调返回非 0 即停止，返回值冒泡。
- **不变式**：`pmd_entry` 必须能处理 THP（pagewalk.h:26-29）；`hugetlb_entry` 持 vma 锁，可能要放锁重取并重验（39-48）；`install_pte` 只对用户态内存可用（59-65）。
- **强制手段**：`mmap_assert_locked`；const ops 表；文档注释。
- **典型实现者**：mm/madvise.c、mm/mempolicy.c、mm/damon/vaddr.c（可核对）、fs/proc、arch/s390（本次只确认目录分布，未逐个读）。
- **复现计数**：`rg -n "struct mm_walk_ops \w+\s*=" -g '*.c' .` 39 处，分布 mm 14 个文件、arch 7、fs 1。几乎全在 mm 内，跨子系统复现性偏弱（只有 mm、arch、fs 三个区域）。
- **7.0 现状**：新增 `walk_kernel_page_table_range_lockless`（pagewalk.c:649）、`walk_page_range_debug` 683；回调表 `install_pte`。
- **业务类比**（猜想）：对树/图结构的遍历引擎：引擎负责分层、加锁、分页，业务只填「遇到某层节点」的回调；类似「数据流管道」的访问者形态。
- **与其它形状的关系**：回调返回裁决码，见 05.17；05.15 的 vaddr ops 也用它。
- **置信度**：中：形态清楚，但跨子系统复现不足。

### 05.13 订阅通知且成对（mmu_notifier）

- **本质**：外部（KVM、RDMA、GPU 驱动）订阅地址空间事件；核心在修改页表之前 `invalidate_range_start`、之后 `invalidate_range_end` 成对回调。
- **骨架**：`__mmu_notifier_invalidate_range_start` mm/mmu_notifier.c:521-534（先 interval tree 再链表）、`__mmu_notifier_invalidate_range_end` 559；订阅 `mmu_notifier_register` 698，区间订阅 `mmu_interval_notifier_insert` 971；回调时用 `non_block_start/end` 包住不可阻塞的通知（mn_hlist_invalidate_end 的实现，mm/mmu_notifier.c:549）。
- **槽位**：`struct mmu_notifier_ops` include/linux/mmu_notifier.h:64-215：`release`（88）、`clear_young`（110）、`test_young`（121）、`invalidate_range_start/end`（175/177）、`arch_invalidate_secondary_tlbs`（197）、`alloc_notifier/free_notifier`（213-214）。
- **不变式**：`start` 与 `end` 必须成对（mmu_notifier.h:126-132 注释）；「能让 `start` 失败的 notifier 不得实现 `end`」，因为没有机制告知其 start 失败（168-173）；不可阻塞时必须返回 `-EAGAIN`（168-170）。
- **强制手段**：`non_block_start/end`（运行时）；lockdep（`lockdep_map` 见 mmu_notifier.c，未逐行核对）；调用点通过 `mmu_notifier_range_init` 统一构造范围。
- **典型实现者**：drivers/infiniband/core/umem_odp.c；drivers/xen/gntdev.c；drivers/gpu/drm/xe/xe_userptr.c；lib/test_hmm.c。
- **复现计数**：`rg -l "mmu_notifier_ops\b" -g '*.c' .` 12 个文件；`mmu_notifier_range_init` 15 个文件；`mmu_interval_notifier_ops` 至少 10 个文件（出现 infiniband、amdxdna、hv、xen、xe 等）。
- **7.0 现状**：`change_pte` 回调未再出现在头文件（只找到上面列出的方法，已不存在）；`arch_invalidate_secondary_tlbs` 取代旧的 TLB 钩子。
- **业务类比**（猜想）：主数据变更的订阅机制：变更前通知订阅者「冻结/失效缓存」，变更后通知「重建」；若订阅者能拒绝变更，则不许实现 end。
- **与其它形状的关系**：05.9 的 mmu_gather 在释放页之前触发它。
- **置信度**：中高。

### 05.14 宏生成访问器加策略参数（PAGEFLAG）

- **本质**：一行宏声明一个页标志并生成一整套 `test/set/clear/…` 访问器，宏的第三个参数是「复合页上该访问哪个页」的策略。
- **骨架**：include/linux/page-flags.h：策略宏 `PF_POISONED_CHECK` 388、`PF_ANY` 391、`PF_HEAD` 392、`PF_NO_TAIL` 393、`PF_NO_COMPOUND` 396、`PF_SECOND` 399；底层生成器 `FOLIO_TEST_FLAG` 416、`FOLIO_SET_FLAG`、`FOLIO_CLEAR_FLAG`、`FOLIO_FLAG` 444；外层 `TESTPAGEFLAG` 449、`SETPAGEFLAG` 454、`CLEARPAGEFLAG` 459、`TESTSETFLAG` 474、`PAGEFLAG` 484、`__PAGEFLAG` 489、`TESTSCFLAG` 494、`PAGEFLAG_FALSE` 545。
- **槽位**：一行声明，如 `PAGEFLAG(Dirty, dirty, PF_HEAD) TESTSCFLAG(Dirty, dirty, PF_HEAD)`（page-flags.h:556）、`PAGEFLAG(LRU, lru, PF_HEAD) __CLEARPAGEFLAG(LRU, lru, PF_HEAD)`（558）。
- **不变式**：策略决定访问头页还是尾页并校验；`FOLIO_PF_*` 常量（405-408）给出对应的 folio 内页序号；被毒化页触发 `PF_POISONED_CHECK`。
- **强制手段**：宏生成保证命名一致；`VM_BUG_ON_PGFLAGS`（未核对行号）；类型检查（`struct folio *` 与 `struct page *` 两套）。
- **复现计数**：`rg -c "PF_HEAD|PF_ANY|PF_NO_TAIL|PF_NO_COMPOUND|PF_SECOND" include/linux/page-flags.h` 59 行；`PF_HEAD` 10 行；以行首宏调用统计共 76 行。只在 page-flags.h 内部；同类宏生成在其它子系统（如 `DEFINE_*`、`FUNC` 家族）未统计，故「3 个子系统」条件未满足。
- **7.0 现状**：访问器正在从 `PageXxx(page)` 向 `folio_test_xxx(folio)` 迁移（宏同时生成两种）。
- **业务类比**（猜想）：业务枚举/状态位的访问器生成：一行声明生成 `isXxx/setXxx/clearXxx`，策略参数决定在聚合根还是子实体上读写。更偏「代码生成」而非架构。
- **与其它形状的关系**：独立。
- **置信度**：中（形态明确，跨子系统复现不足）。

### 05.15 声明式规则：模式加动作加配额加水位（DAMOS）

- **本质**：DAMON 把「怎么监控」（可插拔 ops）和「发现访问模式后做什么」（DAMOS scheme）分开；scheme 是一行规则：访问模式、动作、配额、水位、过滤器。
- **骨架**：监控循环在 mm/damon/core.c（注册 `damon_register_ops` 61-80，选择 `damon_select_ops`）。DAMOS 引擎负责按模式筛区域、按配额切片、按水位启停、调用 ops 应用动作。
- **槽位**：
  - 监控原语 `struct damon_operations` include/linux/damon.h:643-657：`init/update/prepare_access_checks/check_accesses/get_scheme_score/apply_scheme/target_valid/cleanup_target`；`enum damon_ops_id`（591-596）：VADDR、FVADDR、PADDR。注册：mm/damon/vaddr.c:1028、1031，mm/damon/paddr.c:380。
  - `struct damos` 545-580：`pattern`（`damos_access_pattern` 468-475：大小/访问次数/年龄的 min/max）、`action`、`quota`（`damos_quota` 258：`ms/sz/goals/weight_*/reset_interval`）、`wmarks`（`damos_watermarks` 317：`metric/interval/high/mid/low`，度量目前只有 `DAMOS_WMARK_FREE_MEM_RATE` 294-298）、`core_filters/ops_filters`。
  - 动作枚举 `enum damos_action` 135-145：WILLNEED、COLD、PAGEOUT、HUGEPAGE、NOHUGEPAGE、LRU_PRIO、LRU_DEPRIO、MIGRATE_HOT、MIGRATE_COLD、STAT。
- **不变式**：水位语义：高于 high 或低于 low 则停用，在 mid 与 low 之间启用（damon.h:326-331 注释）；`DAMOS_PAGEOUT` 不触发降级（133 注释）；`DAMOS_STAT` 只统计不动作（145），可用于干跑。
- **强制手段**：KUnit（mm/damon/tests/ 3 个文件：core、sysfs、vaddr）；sysfs 解析校验；类型化 struct。
- **典型实现者**：mm/damon/reclaim.c:178、mm/damon/lru_sort.c:206（以 `damon_new_scheme` 构造 scheme）；mm/damon/stat.c:223（只选 PADDR ops）。
- **复现计数**：ops 实现 3 套（同一子系统内）；scheme 构造者 reclaim、lru_sort、sysfs 三处。属单子系统内的复现，跨子系统复现不足。
- **7.0 现状**：动作含迁移与 LRU 优先级；有 `damos_quota.goals`（目标驱动自动调节配额，见 258-262），说明朝「反馈控制」发展。
- **业务类比**（猜想）：规则表：「条件（模式）+ 动作 + 每周期配额 + 生效时段（水位）」一行一条；引擎负责评估与限流，业务只写动作函数和规则。直接填「规则表」「配额」空白，是本分区最贴近业务的一个。
- **与其它形状的关系**：水位结构同 05.2；动作由 ops 回调执行，同 05.4 的协作形态；配额同 05.7。
- **置信度**：中高（形态极适合产品化，但内核内只有一个子系统在用，需在业务里重新验证）。

### 05.16 类型推导分配宏（kmalloc_obj）

- **本质**：分配时只传类型或变量，宏推导 size 与返回指针类型；flex 数组自动设置 `__counted_by` 计数并溢出检查；gfp 缺省为 `GFP_KERNEL`。
- **骨架**：include/linux/slab.h：`__alloc_objs` 964-976（`size_mul(sizeof(TYPE), COUNT)` 并转型）、`__alloc_flex` 990-998（`struct_size_t`、`__set_flex_counter`）；对外 `kmalloc_obj` 1008、`kmalloc_objs` 1020、`kmalloc_flex` 1035；`kzalloc_*` 1039-1044；`kvmalloc_*` 1047-1052；缺省 gfp 由 include/linux/gfp.h:18 的 `default_gfp(...)` 补成 `GFP_KERNEL`。
- **槽位**：调用点 `ptr = kzalloc_obj(*ptr, gfp);` 三种形态（单个、数组、带尾随数组的结构）。
- **不变式**：旧式 `kmalloc(sizeof(*p), gfp)` 被 checkpatch 以 `ALLOC_WITH_SIZEOF` 警告并给出 fix（scripts/checkpatch.pl:7282-7300，另有 multiplies 版 7307）；Documentation/process/deprecated.rst:376-400 明确写明「open-coded kmalloc assignments」已弃用。
- **强制手段**：checkpatch（含 `--fix`）；溢出用 `size_mul`；`__counted_by` 与 FORTIFY/UBSAN；deprecated.rst。
- **典型实现者**：mm/shrinker.c:684（`kzalloc_obj(struct shrinker)`）；mm/memcontrol-v1.c:786（`kmalloc_flex(*new, entries, size, GFP_KERNEL_ACCOUNT)`）；mm/memfd_luo.c:115（`kvmalloc_objs`）。
- **复现计数**：`rg -n "k[vz]?[mz]alloc_(obj|objs|flex)\(" -g '*.[ch]' .` 17748 行；mm/ 内 128 行；按顶层目录的文件数 drivers 5877、fs 516、net 489、arch 393、sound 316。仍残留的旧式 `kmalloc/kzalloc(sizeof…` 全树 751 行，其中 mm/ 约 2 行。抽查 3 条（shrinker.c、memcontrol-v1.c、memfd_luo.c）皆为真实使用。
- **7.0 现状**：种子假设成立，且已大规模铺开。注意 Documentation/core-api/memory-allocation.rst 没有提及这组宏（`rg` 只在 deprecated.rst 与 checkpatch 中命中），文档滞后。
- **业务类比**（猜想）：工厂方法：以类型为入参，由框架推导大小与初始化，禁止手工拼大小；由 lint 强制。属「工具链强制」类形状。
- **与其它形状的关系**：独立，但与 05.3（gfp 缺省值）有关。
- **置信度**：高。

### 05.17 种子之外：回调返回「裁决码」，由核心持有遍历

- **本质**：遍历/扫描由核心持有，回调不控制流程，只返回枚举裁决，核心据此决定继续、跳过、重试、旋转或停止。
- **证据**：
  - `enum lru_status`（LRU_REMOVED、LRU_REMOVED_RETRY、LRU_ROTATE、LRU_SKIP、LRU_RETRY、LRU_STOP）include/linux/list_lru.h:19-29。
  - shrinker 的 `SHRINK_STOP`/`SHRINK_EMPTY` include/linux/shrinker.h:58-59。
  - `mm_walk_ops.test_walk` 返回 0/1/负值（pagewalk.h:49-55）。
  - `vm_fault_t` 位集（mm_types.h:1593-1635）。
  - `mmu_notifier` 的 `-EAGAIN`（mmu_notifier.h:168-170）。
- **复现计数**：以上 5 处互不相同的子系统接口（list_lru、shrinker、pagewalk、fault、mmu_notifier），均在 mm/。
- **业务类比**（猜想）：责任链/管道节点的返回值不是「下一步」而是「裁决枚举」，引擎据此推进。可以直接作为已有形状的返回值规范。
- **置信度**：中高。

### 05.18 种子之外：把回收推迟到安全点执行（Deferred Penalty at Safe Point）

- **本质**：在不适合同步阻塞的上下文里只「记账欠债」并设标志，真正的节流/回收推迟到返回用户态这个安全点。
- **证据**：`try_charge_memcg` 中 `current->memcg_nr_pages_over_high += batch; set_notify_resume(current);`（mm/memcontrol.c:2530-2531），原因注释「so that GFP_KERNEL can consistently be used during reclaim」（2496-2498）；在非任务上下文则 `schedule_work(&memcg->high_work)`（2514）；兑现点 `mem_cgroup_handle_over_high(GFP_KERNEL)`（include/linux/resume_user_mode.h:59，`__mem_cgroup_handle_over_high` memcontrol.c:2265）。
- **业务类比**（猜想）：在事务内只记「欠费」，在请求返回前或异步任务里统一扣款/限流，避免在持锁路径上做重操作。
- **置信度**：中，仅 memcg 一处明显（另 PSI、kswapd 类似思路未核对）。

### 05.19 种子之外：分配剖析钩子 alloc_hooks

- **本质**：分配函数以 `_noprof` 版本为核心，对外宏 `kmalloc(...)` 用 `alloc_hooks()` 包装，在调用点生成静态 tag 以统计。
- **证据**：include/linux/slab.h:956 `#define kmalloc(...) alloc_hooks(kmalloc_noprof(__VA_ARGS__))`；`alloc_hooks` 定义 include/linux/alloc_tag.h:262-265；mempool 同样 `mempool_alloc_noprof`（mempool.c:552）；文档 Documentation/mm/allocation-profiling.rst。
- **置信度**：低，只核对了命名约定，未读实现；偏可观测技巧。

## 种子假设核对

| 种子 | 结论 | 证据 | 说明 |
|---|---|---|---|
| 1 快慢路径 | 证实 | mm/page_alloc.c:5250、5263、4710 | 快路径一次 `get_page_from_freelist`（low 水位），失败才进慢路径 |
| 2 三水位与 kswapd | 证实（细节需修正） | page_alloc.c:4798、mm/vmscan.c:6756、7361 | 唤醒发生在慢路径开头，而非快路径内；睡眠条件用 high；7.0 新增 `kswapd_test_hopeless`（vmscan.c:7386） |
| 3 脏页双阈值 | 部分证实 | mm/page-writeback.c:75、92、813、1838、1845 | 默认 10/20；bg 只启动后台，限速在 freerun 之上用连续曲线，不是硬二值 |
| 4 shrinker | 证实 | include/linux/shrinker.h:58、mm/shrinker.c:678、738 | `shrinker_alloc/register/free` 三件套；旧 register_shrinker 未在 shrinker.c 找到 |
| 5 mempool | 部分证实 | mm/mempool.c:552-590、548-550 | 「不失败」仅当 gfp 含 `__GFP_DIRECT_RECLAIM`；类型为 `struct mempool` |
| 6 层级记账 | 证实 | mm/page_counter.c:118-172、mm/memcontrol.c:2355 | 失败回滚到 `*fail` 之前；memcg 有 stock 与 memsw 双计数器 |
| 7 LRU 老化 | 证实 | include/linux/mmzone.h:316-323、490-518、398-399；mm/list_lru.c:161 | 经典 active/inactive 与 MGLRU（`lru_gen_folio`，4 代）并存，`lru_gen_enabled()` 切换（vmscan.c:6045） |
| 8 OOM | 证实 | mm/oom_kill.c:202-240 | `oom_badness` = rss + swap + 页表，加 `oom_score_adj*totalpages/1000`；`OOM_SCORE_ADJ_MIN` 直接 `LONG_MIN`；未找到 BPF OOM 相关 |
| 9 pcp 与批处理 | 证实 | include/linux/mmzone.h:744、mm/vmstat.c:345-372、include/linux/pagevec.h:28、mm/mmu_gather.c:443 | 计数用 s8 增量加阈值，阈值随压力变化 |
| 10 缺页惰性物化 | 证实 | include/linux/mm.h:766-777、include/linux/mm_types.h:1593-1635、mm/memory.c:6589 | 与记忆一致 |
| 11 PAGEFLAG 宏 | 证实 | include/linux/page-flags.h:388-499、556 | 同时有 `FOLIO_*` 生成器，正向 folio 迁移 |
| 12 GFP 与作用域 API | 证实 | include/linux/gfp_types.h:376-382、include/linux/sched/mm.h:249、357-470 | 旧标志仍多（GFP_NOFS 1150 行，GFP_NOIO 629 行），作用域 API 45/25 个文件 |
| 13 mm_walk_ops | 证实 | include/linux/pagewalk.h:70-94、mm/pagewalk.c:598 | 新增 `install_pte`、`pre_vma/post_vma`、`walk_lock` |
| 14 mmu_notifier | 部分证实 | include/linux/mmu_notifier.h:175-177、197 | start/end 成对属实；`change_pte` 已不见；新增 `arch_invalidate_secondary_tlbs`（197）与 `alloc_notifier`（213） |
| 15 kmalloc_obj 系列 | 证实 | include/linux/slab.h:1008、1020、1035 | 已全树铺开（17748 行），mm/ 128 行；checkpatch 强制 |
| 16 mmap_prepare | 部分证实 | include/linux/fs.h:1969、include/linux/mm_types.h:880-899、mm/vma.c:2638 | 已存在并有 48 个文件实现，但迁移未完成；desc 并非纯声明（可变/只写字段可直接赋值），action 词汇只有 3 种 |
| 17 DAMON | 证实 | include/linux/damon.h:643、545、258、317 | ops 3 套；scheme 含 pattern/action/quota/wmarks/filters |
| 18 high/max/min/low | 证实 | Documentation/admin-guide/cgroup-v2.rst:1304-1384、mm/memcontrol.c:2355-2548 | high 是「欠债推迟到返回用户态」节流，不是在 charge 点阻塞（见 05.18） |

## 种子之外的发现

- **05.17 回调返回裁决码**：list_lru、shrinker、pagewalk、fault、mmu_notifier 都用枚举/位集作返回值来控制核心流程，适合直接作为「槽位函数返回值规范」。
- **05.18 推迟到安全点兑现**：memcg 的 high 只记欠债并设 `set_notify_resume`，在返回用户态时兑现。
- **05.19 alloc_hooks**：`_noprof` 内核加宏外壳统计调用点，低置信度。
- **阶梯与预算**：所有重试都带进展检测或次数预算（`no_progress_loops`、`MAX_RECLAIM_RETRIES`），没有无限重试，唯一例外是显式 `__GFP_NOFAIL`，且有额外的保留内存通道（page_alloc.c:4966-4988）。

## 本分区特别问题的回答

### 1. 页分配慢路径升级阶梯（mm/page_alloc.c，7.0）

入口前置（快路径）：

- 5229 `gfp &= gfp_allowed_mask`；5237 `current_gfp_context`（作用域 NOFS/NOIO/PIN 叠加）。
- 5250 第一次 `get_page_from_freelist`，水位 low，`ALLOC_NOFRAGMENT` 初试（5247）。失败 → 5263 进慢路径。

慢路径阶梯（行号为进入点）：

| 级 | 行 | 动作 | 进入条件 / 会被哪些 gfp 跳过 |
|---|---|---|---|
| 0 | 4730-4742 | `NOFAIL` 合法性检查 | 带 `__GFP_NOFAIL` 才检查；无 DIRECT_RECLAIM 或 PF_MEMALLOC 则告警 |
| 1 | 4759-4763 | 决定 `compact_first`，降低压缩优先级 | 需 `can_compact`（`__GFP_DIRECT_RECLAIM` 且 `gfp_compaction_allowed` 即 CONFIG_COMPACTION 且 `__GFP_IO`，include/linux/gfp.h:432-435）；且高阶（`order > 3`）或（`order>0` 且非 MIGRATE_MOVABLE） |
| 2 | 4770 | `gfp_to_alloc_flags`：水位降到 min | 总是；`__GFP_HIGH` 得到 `ALLOC_MIN_RESERVE`（4514-4515）；无 DIRECT_RECLAIM 且无 `__GFP_NOMEMALLOC` 得 `ALLOC_NON_BLOCK`，且高阶加 `ALLOC_HIGHATOMIC`（4517-4527）；GFP_ATOMIC 类可忽略 cpuset（4534-4535）；实时/DL 任务加 min reserve（4536-4537） |
| 3 | 4798-4799 | 唤醒 kswapd（`wake_all_kswapds`） | 仅 `alloc_flags & ALLOC_KSWAPD`，即带 `__GFP_KSWAPD_RECLAIM`；`GFP_KERNEL & ~__GFP_RECLAIM` 跳过本级（文档 memory-allocation.rst:94-98） |
| 4 | 4805 | 用 min 水位再试一次 | 总是 |
| 5 | 4809-4834 | 取保留内存与忽略内存策略后立即重试一次 | `__gfp_pfmemalloc_flags`（4566-4582）：`__GFP_MEMALLOC`、软中断中的 `PF_MEMALLOC`、`PF_MEMALLOC`、OOM 受害者（`ALLOC_OOM`）；带 `__GFP_NOMEMALLOC` 则永不得（4568）；只重试一次（`can_retry_reserves`，4830-4833） |
| 6 | 4836-4838 | 放弃（`nopage`） | 无 `__GFP_DIRECT_RECLAIM`：GFP_ATOMIC、GFP_NOWAIT 到此结束 |
| 7 | 4840-4842 | 放弃 | 当前是 `PF_MEMALLOC`（防止回收递归，含 kswapd 自己） |
| 8 | 4845-4850 | 直接回收 `__alloc_pages_direct_reclaim`（4437）；回收有进展后若仍失败，释放 highatomic 并 `drain_all_pages` 再试一次（4458-4462） | 跳过：`compact_first` 为真时先走压缩 |
| 9 | 4853-4856 | 直接压缩 `__alloc_pages_direct_compact`（4165） | `order == 0` 直接返回 NULL（4174-4175）；`can_compact` 控制重试决策而不是此处入口（此处没有再检查 `__GFP_IO`，但 `NOIO` 上下文已使 `can_compact` 为假，见 4714 与 4893、4916） |
| 10 | 4858-4883 | `compact_first` 的善后 | 若 `__GFP_NORETRY|__GFP_THISNODE` 同时有，放弃（4869-4870，THP 专用）；无 `NORETRY` 则恢复压缩优先级；然后回到 `retry`（4882）做真正回收 |
| 11 | 4886-4887 | 放弃 | `__GFP_NORETRY` |
| 12 | 4893-4895 | 放弃 | 高阶（`order>3`）且（`!can_compact` 或无 `__GFP_RETRY_MAYFAIL`） |
| 13 | 4902-4904、4932-4934 | cpuset/zonelist 变化则 `restart` | 总是（防无谓 OOM） |
| 14 | 4906-4908 | `should_reclaim_retry`（4600）：有进展或余量足够则重试 | 无进展次数到 `MAX_RECLAIM_RETRIES` 或回收光也到不了水位则进 OOM |
| 15 | 4916-4920 | `should_compact_retry` | 回收有进展且 `can_compact` |
| 16 | 4923-4926 | `defrag_mode` 下去掉 `ALLOC_NOFRAGMENT` 再试 | `defrag_mode` |
| 17 | 4937 | OOM `__alloc_pages_may_oom`（4070） | 到这里即进入。内部跳过 OOM kill 的条件：拿不到 `oom_lock`（4088，当作有进展并重试）；WMARK_HIGH 再试成功（4101-4105）；`PF_DUMPCORE`（4108）；`order > 3`（4111）；`__GFP_RETRY_MAYFAIL` 或 `__GFP_THISNODE`（4121）；`highest_zoneidx < ZONE_NORMAL`（4124）；`pm_suspended_storage()`（4126）。此外 `out_of_memory` 内：无 `__GFP_FS` 且非 memcg OOM 则假装成功不杀（mm/oom_kill.c:1146-1150） |
| 18 | 4942-4945 | OOM 受害者且无水位或 `__GFP_NOMEMALLOC` 则放弃 | |
| 19 | 4948-4951 | OOM 有进展则清零计数重试 | |
| 20 | 4953-4994 | `nopage`：`NOFAIL` 不放弃：无 DIRECT_RECLAIM 则 `fail`；否则用 `ALLOC_MIN_RESERVE` 取一页（4982），`cond_resched` 后 `retry`（4986-4987）；其余 `warn_alloc` 并返回 NULL（4990） | |

可简述成：`fast(low) → min 水位 + kswapd → 保留内存 → [非阻塞/PF_MEMALLOC 放弃] → 直接回收 → 压缩 → [NORETRY 放弃] → [高阶无 RETRY_MAYFAIL 放弃] → 重试预算 → OOM → [NOFAIL 保留内存死循环 / 否则失败]`。

### 2. `memory.min/low/high/max`

见 05.7 的表。四句话概括：`min` 硬保护（回收循环里直接 `continue`，无可回收则 OOM，vmscan.c:5997-6002）；`low` 软保护（先跳过并置 skipped，其它都无可回收时才降级，vmscan.c:6003-6015、6430-6436）；`high` 节流不杀（charge 成功，记欠债，返回用户态时回收与睡眠，memcontrol.c:2503-2546）；`max` 硬限（charge 失败，先回收、重试，最后 memcg OOM，除非 `NOFAIL|HIGH` 强制通过，memcontrol.c:2413-2488）。有效保护值由 `effective_protection`（page_counter.c:337）在自顶向下遍历时计算。

### 3. `Documentation/core-api/memory-allocation.rst` 的决策规则（行号为该文件）

默认：`kzalloc(<size>, GFP_KERNEL)`（24）。

GFP 的选择：

1. 多数情况用 `GFP_KERNEL`；它蕴含可睡眠、可直接回收（39-44）。
2. 原子上下文（如中断处理）用 `GFP_NOWAIT`；它禁止直接回收和 IO/FS，压力下很可能失败，必须有 fallback（45-50）。
3. 认为必须动用保留内存且不成功内核会受压，才用 `GFP_ATOMIC`（51-52）。
4. 由用户态触发的不可信分配要带 `__GFP_ACCOUNT`，快捷方式 `GFP_KERNEL_ACCOUNT`（53-56）。
5. 给用户态用的内存用 `GFP_USER`、`GFP_HIGHUSER`、`GFP_HIGHUSER_MOVABLE`，名字越长限制越少：MOVABLE 表示数据可移动且内核无需直接访问；HIGHUSER 不可移动但内核无需直接访问；USER 不可移动且内核需直接访问（57-72）。
6. `GFP_NOIO`/`GFP_NOFS` 是历史写法，4.12 起推荐用作用域 API，见 gfp_mask_from_fs_io（74-79）。
7. `GFP_DMA/GFP_DMA32` 是遗留标志，除非为寻址受限设备写驱动否则避免，即使如此也优先用 `dma_alloc*`（81-86）。

回收强度（88-130）：

8. `GFP_KERNEL & ~__GFP_RECLAIM`：完全不回收，连 kswapd 都不唤醒，要小心（94-98）。
9. `GFP_KERNEL & ~__GFP_DIRECT_RECLAIM`（即 `GFP_NOWAIT`）：不在本上下文回收，但低于 low 水位可唤醒 kswapd；用于原子上下文或「有 fallback 的性能优化」（100-104）。
10. `GFP_ATOMIC`：不睡眠但可用部分保留内存，用于中断/下半部且有昂贵的慢路径兜底（106-111）。
11. `GFP_KERNEL`：默认行为，非高阶请求基本不失败，但不保证，调用者必须检查失败（OOM 受害者允许失败）（112-117）。
12. `+ __GFP_NORETRY`：提早失败，不造成大范围回收（一轮），不触发 OOM（118-121）。
13. `+ __GFP_RETRY_MAYFAIL`：很努力地尝试，回收无进展才失败，不触发 OOM（123-126）。
14. `+ __GFP_NOFAIL`：无限循环直到成功，高阶尤其危险（128-130）。

选择分配器（132-188）：

15. 最直接的是 `kmalloc` 家族，且优先用 `kzalloc`；数组用 `kmalloc_array/kcalloc`；大小计算用 `struct_size/array_size/array3_size` 防溢出（135-141）。
16. `kmalloc` 有最大尺寸上限，实际取决于硬件与配置；对象小于页大小才用 `kmalloc`（142-145）。
17. 对齐保证：至少 `ARCH_KMALLOC_MINALIGN`；2 的幂大小对齐到该大小；其它大小对齐到大小的最大 2 的幂因子（147-151）。
18. 调整大小用 `krealloc`、`krealloc_array`（153-155）。
19. 大块用 `vmalloc/vzalloc`（物理不连续）或直接向页分配器要页（157-160）。
20. 不确定大小是否超出 `kmalloc` 能力时用 `kvmalloc` 家族：先 kmalloc，失败回落 vmalloc；有 gfp 限制（见 `kvmalloc_node` 文档），可能物理不连续（161-167）。
21. 同类对象很多：先 `kmem_cache_create`（需要拷贝到用户态的部分用 `kmem_cache_create_usercopy`）再 `kmem_cache_alloc`（169-174）。
22. 释放：`kmalloc` 的用 `kfree`/`kvfree`；`kmem_cache_alloc` 的可用 `kmem_cache_free`、`kfree`、`kvfree`；`vmalloc` 的用 `vfree`/`kvfree`；`kvmalloc` 的用 `kvfree`；_bulk 与 _rcu 同理；销毁 cache 前须先释放所有对象（176-188）。

文档与 7.0 的出入：文档没有提及 `kmalloc_obj` 家族，也没提及 `kmalloc_nolock`（后者见 slab.h:958）。

## 本分区最值得产品化的 3 个形状及理由

1. **05.7 + 05.6 四界限限额与层级记账**：补「配额与背压」「跨步骤补偿回滚」两个空白；骨架清楚（层级计数器、try_charge 阶梯、min/low/high/max 语义表），槽位只是数值；可在启动期校验父子关系与「子之和不超父」。
2. **05.15 DAMOS 规则形状（模式 + 动作 + 配额 + 水位）**：补「规则表」空白，且与业务（风控、清理、迁移、降级）天然同构；已有 ops 可插拔和声明式规则对象。缺点：内核内只有单子系统复现，需要在业务里验证。
3. **05.1 + 05.3 逐级升级阶梯加调用者上下文契约**：补「配额与背压」「槽位上的权限钩子」；调用者只给能力位，核心持有阶梯顺序；可被机器检查（类型、重试预算、lockdep 类）。风险：阶梯在内核里是隐式 goto，产品化须把它改写成可声明的数据表。

备选：05.4 shrinker（填「对象生命周期」，两段式 alloc→填槽→register 是好范式）、05.11 mmap_prepare（对外接口版本演进与权限分级的好样板）。

## 没能完成或没有把握的部分

- 复现计数缺：`page_counter_*` 的使用者、`memory.min/low` 同构资源数；`PAGEFLAG` 之外的宏生成类比未统计。
- 未读：mm/vmscan.c 里 `shrink_folio_list`、MGLRU 全流程；hugetlb_cgroup；slub 的 per-cpu 层；mm/damon/core.c 内部循环（仅读头文件和注册点）。
- 少数行号为区间或近似位置：`refcount_set` 行（shrinker.c:757）、`__alloc_objs` 区间（slab.h:964-976）、memory-allocation.rst 个别规则的行区间，核查时以区间为准。
- 05.8 里 `node_dirty_ok` 的 3836-3857 是 fast path 中脏页分支的区间，未单独读 `node_dirty_ok` 的定义。
