# Zone 11：图形、媒体、音频框架（状态对象、图、控件、流水线）

> 范围：`drivers/gpu/drm/`（atomic 系列、bridge、drv、ioctl、gem、managed、property、probe_helper、scheduler）、`drivers/dma-buf/`（dma-fence、dma-resv）、`drivers/media/`（mc、v4l2-core、videobuf2）、`sound/core/`（pcm、control、init、device）、`sound/soc/`（core、dapm、component、dai、pcm、codecs/wm8731）、对应 `include/` 头文件与 `Documentation/` 章节。
> 实际读过的核心文件：
> - `drivers/gpu/drm/drm_atomic.c`、`drm_atomic_helper.c`、`drm_atomic_uapi.c`、`drm_atomic_state_helper.c`、`drm_modeset_lock.c`、`drm_bridge.c`、`drm_drv.c`、`drm_ioctl.c`、`drm_gem.c`、`drm_managed.c`、`drm_property.c`、`scheduler/sched_main.c`
> - `drivers/gpu/drm/tiny/appletbdrm.c`、`cirrus-qemu.c`、`ili9225.c`、`gm12u320.c`；`drivers/gpu/drm/vkms/vkms_drv.c`、`vkms_crtc.c`、`vkms_plane.c`
> - `include/drm/drm_atomic.h`、`drm_modeset_helper_vtables.h`、`drm_bridge.h`、`drm_drv.h`、`drm_ioctl.h`、`drm_crtc.h`、`drm_plane.h`、`drm_connector.h`、`drm_mode_config.h`、`drm_modeset_lock.h`、`gpu_scheduler.h`
> - `drivers/dma-buf/dma-fence.c`、`dma-resv.c`；`include/linux/dma-fence.h`、`dma-resv.h`
> - `drivers/media/mc/mc-entity.c`、`drivers/media/v4l2-core/v4l2-async.c`、`v4l2-subdev.c`、`v4l2-ioctl.c`、`v4l2-ctrls-core.c`、`drivers/media/common/videobuf2/videobuf2-core.c`；`include/media/media-entity.h`、`v4l2-async.h`、`v4l2-ctrls.h`、`videobuf2-core.h`
> - `sound/core/pcm_native.c`、`pcm_lib.c`、`control.c`、`init.c`、`device.c`；`sound/soc/soc-core.c`、`soc-dapm.c`、`soc-pcm.c`、`codecs/wm8731.c`；`include/sound/core.h`、`soc.h`、`soc-dapm.h`、`pcm.h`
> - `Documentation/gpu/drm-kms.rst`、`todo.rst`；`Documentation/driver-api/media/v4l2-subdev.rst`；`Documentation/sound/soc/dapm.rst`

## 概览表

| # | 形状实例 | 一句话本质 | 最强证据 | 复现计数 | 置信度 |
|---|---|---|---|---|---|
| 11.1 | DRM atomic 状态事务（含 TEST_ONLY） | 状态是独立副本，check 无副作用、commit 错误码封闭，一个 flag 截断成"只校验" | `drivers/gpu/drm/drm_atomic.c:1647-1740`；`include/drm/drm_mode_config.h:240-266` | `.atomic_duplicate_state =` 265 文件 349 处 | 高 |
| 11.2 | DRM 双层 vtable（uAPI funcs + helper funcs） | core 必需的对象生命周期表加可选、可拆分使用的 helper 库表 | `include/drm/drm_crtc.h:413` 对 `include/drm/drm_modeset_helper_vtables.h:61` | `drm_crtc_helper_add(` 83 文件 85 处 | 高 |
| 11.3 | 死锁回退重试锁协议 | ww_mutex + acquire_ctx，遇 `-EDEADLK` 整体回退重来，宏封装正确写法 | `drivers/gpu/drm/drm_modeset_lock.c:292-366`；`include/drm/drm_modeset_lock.h:175-211` | `drm_modeset_backoff` 38 文件 133 处 | 高 |
| 11.4 | commit_tail 阶段流水线 | 固定阶段序列，驱动可整体替换或自己重排，各阶段仍是导出函数 | `drivers/gpu/drm/drm_atomic_helper.c:1983-2034` | `.atomic_commit_tail =` 29 文件 29 处 | 高 |
| 11.5 | bridge 链 | 双向链表加方向固定的调用序（disable/pre_enable 逆序，post_disable/enable 正序）+ 总线格式逆向协商 | `drivers/gpu/drm/drm_bridge.c:499-570,770-1003` | `drm_bridge_attach(` 122 文件 144 处 | 中高 |
| 11.6 | 声明式属性加 core 校验写入 state | 属性类型声明值域，core 统一校验（含引用计数）后才落进 atomic state | `drivers/gpu/drm/drm_property.c:944-1008`；`drm_atomic_uapi.c:1170-1290` | `drm_property_create_*(` 28 文件 147 处 | 中高 |
| 11.7 | ioctl 声明式分发表加权限位（DRM + V4L2 两个独立子系统印证） | 指定下标初始化的表（号→函数+权限/行为标志），分发函数查表后统一做权限检查 | `drivers/gpu/drm/drm_ioctl.c:599-629,821-904`；`drivers/media/v4l2-core/v4l2-ioctl.c:2850-2916` | DRM 表 422 行；V4L2 `v4l2_ioctls[]` 同构 | 高 |
| 11.8 | `drmm_` 托管资源（生命周期绑定 owner 对象而非物理 device） | 资源挂在 `drm_device` 的释放链表上，按 LIFO 在最后一次 refcount 归零时释放，而非 `struct device` unbind 时 | `drivers/gpu/drm/drm_managed.c:21-163` | `drmm_kzalloc` 111 次/86 文件 | 高 |
| 11.9 | drm_sched 任务流水线 + 超时重试 | job→entity→scheduler→fence 固定流程，驱动填 4-5 个回调；独立看门狗处理超时 | `include/drm/gpu_scheduler.h:412-536`；`drivers/gpu/drm/scheduler/sched_main.c:537-579,1260-1287` | `.timedout_job =` 14 文件 | 高 |
| 11.10 | dma_fence 一次性信号对象 + dma_resv 容器 | fence 只能从未完成到完成、不能倒退，`test_and_set_bit` 保证只生效一次；buffer 用 dma_resv 聚合多个 fence | `drivers/dma-buf/dma-fence.c:362-385,682-709`；`dma-resv.c:287-325` | `dma_fence_signal\b` 109 次/45 文件 | 高 |
| 11.11 | media controller 图 + pipeline 启动校验 | entity/pad/link 有向图，声明式连边；启动时沿 sink 侧遍历调用 `link_validate` | `drivers/media/mc/mc-entity.c:771-913,1132-1194` | `media_create_pad_link(` 159 次/73 文件 | 高 |
| 11.12 | v4l2-async 聚合装配 | 桥接方声明期望子设备清单，子设备各自 probe；全部到齐才触发一次 complete | `drivers/media/v4l2-core/v4l2-async.c:257-311,600-647` | `v4l2_async_nf_register(` 69 次/67 文件 | 高 |
| 11.13 | ALSA PCM `action_ops` 四段式批量事务 + 回滚 | 对链接流组做 pre（纯校验）→do（唯一硬件副作用）→undo（失败回滚）→post（提交状态）四阶段遍历 | `sound/core/pcm_native.c:1228-1321` | `struct action_ops` 仅 1 个文件，但 8 个实例 + ASoC trigger 回滚同构 | 高 |
| 11.14 | ASoC DAPM 声明式连线图 + 类型相位表 | widget/route 纯数据声明，core 判连通性、按类型相位表排序批量上下电 | `sound/soc/soc-dapm.c:73-154,1737-1806,2252-2386`；`include/sound/soc-dapm.h:473-483` | route 数组声明 708 处/505 文件 | 高 |

## 形状实例

### 11.1 DRM atomic 状态事务（state transaction + TEST_ONLY）（drm-atomic-transaction）

- **本质**：一次更新是一堆独立于全局状态的副本（`drm_atomic_state`）。在副本上改、校验（可失败、禁止碰硬件），通过后才整体 swap 进全局、再写硬件（不许因 check 能查出的原因失败）；一个 flag 能让同一条路径只做校验不提交。
- **内核里解决的问题**：现代 compositor（Wayland 等）要求"一组模式设置参数要么全部生效要么全部不生效"，且要能试探性验证（"这组设置可行吗"）而不真的切换硬件。
- **骨架**（core 持有）：
  - 文档契约，`Documentation/gpu/drm-kms.rst:239-241`："no hardware changes are allowed when the commit would fail. This allows us to implement the DRM_MODE_ATOMIC_TEST_ONLY mode"；`drm-kms.rst:267-271`：update 是"an entirely free-standing pile of structures"，只有被 commit 才应用。
  - 复制：`drivers/gpu/drm/drm_atomic.c:382`（crtc）、`:568`（plane）、`:1309`（connector）、`:1006`（private obj），均在拿到对象状态前自动加锁（`:378`），且 `:371-372` 有 `WARN_ON(!state->acquire_ctx)` 和 `drm_WARN_ON(state->dev, state->checked)`（check 完成后不得再加对象）。
  - check：`drm_atomic_check_only`（`drm_atomic.c:1647`）依次跑对象级 check（`:1671,1680,1689`）、`config->funcs->atomic_check`（`:1697-1698`）、modeset 允许性检查（`:1707-1712`），末尾置 `state->checked = true`（`:1740`）。
  - commit：`drm_atomic_commit`（`drm_atomic.c:1760`）先 `drm_atomic_check_only`（`:1769`）再 `atomic_commit`（`:1775`）。
  - helper 默认 commit（`drm_atomic_helper.c:2245`）：`setup_commit`→`prepare_planes`→（阻塞）`wait_for_fences`→注释"point of no return"（`:2278-2282`）→`drm_atomic_helper_swap_state`（`:2284`）→阻塞直接 `commit_tail`，非阻塞 `queue_work`。
  - swap：`drm_atomic_helper_swap_state`（`:3252`），文档 `:3223-3225`："called after all failing steps have been done and succeeded, but before the actual hardware state is committed"。
  - TEST_ONLY：`include/uapi/drm/drm_mode.h:1297` 定义常量；`drm_atomic_uapi.c:1713-1719` 按 flag 三分派（TEST_ONLY → `drm_atomic_check_only`；NONBLOCK → `drm_atomic_nonblocking_commit`；否则 `drm_atomic_commit`）；`:1385-1386` TEST_ONLY 时不建 out-fence；`:1610-1615` TEST_ONLY 和 PAGE_FLIP_EVENT 同时出现返回 `-EINVAL`。
  - 销毁：`drm_atomic.c:216/231/251/265/276` 调各对象 `atomic_destroy_state`。
- **槽位**（贡献者填什么）：各对象 funcs 里的 `atomic_duplicate_state`/`atomic_destroy_state`/`reset`（`include/drm/drm_crtc.h:660,670,424`、`drm_plane.h:422,432,372`、`drm_connector.h:1545,1555`、`drm_atomic.h:275,282`）。不子类化时整表填 helper 默认实现：
  ```c
  // drivers/gpu/drm/tiny/appletbdrm.c:600-607
  static const struct drm_crtc_funcs appletbdrm_crtc_funcs = {
      .reset = drm_atomic_helper_crtc_reset,
      .destroy = drm_crtc_cleanup,
      .set_config = drm_atomic_helper_set_config,
      .page_flip = drm_atomic_helper_page_flip,
      .atomic_duplicate_state = drm_atomic_helper_crtc_duplicate_state,
      .atomic_destroy_state = drm_atomic_helper_crtc_destroy_state,
  };
  ```
  子类化时驱动自己写（`drivers/gpu/drm/vkms/vkms_plane.c:120-121`，含注释"must be set to NULL here"于 `:100-110` 的 reset 实现）。
- **不变式 / 唯一写法规则**：
  1. check 完成后不得再往 state 加对象（`drm_atomic.c:372`）。
  2. atomic_check 不得碰 `drm_atomic_state` 跟踪结构之外的硬件状态（`include/drm/drm_modeset_helper_vtables.h:1303-1306`）。
  3. commit 不得返回 `-EINVAL`（应在 check 截获）或 `-EDEADLK`（不得在 commit 里再取锁），允许的错误码封闭为 `-EBUSY/-ENOMEM/-ENOSPC/-EIO/-EINTR/EAGAIN/ERESTARTSYS`（`include/drm/drm_mode_config.h:240-266`）。
  4. core 保证进入 commit 回调时 check 已成功且期间无其它改动（`drm_mode_config.h:192-195`）。
  5. nonblocking commit 的可失败准备工作必须在回调同步段做完，真正写硬件不得阻塞调用者（`drm_mode_config.h:204-212`）。
  6. TEST_ONLY 的正确性完全依赖"check 无副作用"这条契约（`drm-kms.rst:239-241`）。
- **强制手段**：运行期 `WARN_ON`/`drm_WARN_ON`（`drm_atomic.c:371-372,1736`；swap 内 `:3314`）；返回值契约写入 kerneldoc，没有发现编译期强制；锁层面由 11.3 的 ww_mutex/lockdep 兜底。
- **典型实现者**：`drivers/gpu/drm/tiny/appletbdrm.c:554-610`（几乎全用 helper）；`drivers/gpu/drm/vkms/vkms_drv.c:105-119`（覆盖 `atomic_check` 后链回 `drm_atomic_helper_check`）。
- **复现计数**：`.atomic_duplicate_state =` 265 文件 349 处；`.atomic_check =` 222 文件 307 处（全部在 `drivers/gpu/drm`）；`drm_atomic_helper_check\b` 68 文件 72 处；抽查 `appletbdrm.c:580-581`、`vkms_drv.c:125-126` 均为真实赋值。
- **7.0 现状**：新增 `drm_colorop` 状态参与同一事务（`drm_atomic.c:1623-1630`）；`todo.rst:123-140` 仍挂着"把 `drm_atomic_state` 改名为 `drm_atomic_commit`"的待办，说明命名历史遗留歧义。
- **业务类比（猜想）**：审批/订单的"预检通过才提交"——预检阶段（check）禁止产生不可逆副作用，提交阶段（commit）错误码封闭为"基础设施级失败"，不可回滚副作用放在提交之后，正好对应仓库现有形状未覆盖的空白。
- **与其它形状的关系**：11.4（commit_tail）是 commit 内部的阶段细化；11.3（锁协议）是 check 阶段并发安全的基础；11.6（属性校验）是写入 state 前的字段级校验，二者组合成"字段校验→整体事务"两层。
- **置信度**：高。遗留疑问：未逐条验证"check 无副作用"有运行期检测工具，只确认了文档约束。

### 11.2 DRM 双层 vtable（uAPI funcs + helper funcs）（double-vtable-core-optional-helper）

- **本质**：每个模式对象挂两张表：一张是 core 要求的、面向 uAPI 的生命周期表（`_funcs`），一张是可选 helper 库要回调的硬件钩子表（`_helper_funcs`）。helper 整体可以不用，也可以只用一部分。
- **内核里解决的问题**：让"必须有"的对象契约（生命周期、属性）和"怎么驱动硬件"的策略解耦，使得社区能迭代通用的 atomic 流程实现，而不用所有驱动跟着改。
- **骨架**：
  - `include/drm/drm_crtc.h:413` `struct drm_crtc_funcs`（`reset:424`、`destroy:515`、`set_config:531`、`page_flip:587`、`atomic_duplicate_state:660`、`atomic_destroy_state:670`、`atomic_set_property:715`）对 `include/drm/drm_modeset_helper_vtables.h:61` `struct drm_crtc_helper_funcs`（`mode_valid:141`、`atomic_check:334`、`atomic_begin:355`、`atomic_flush:379`、`atomic_enable:401`、`atomic_disable:421`）。
  - plane/connector/encoder/mode_config 同构，分别是 `drm_plane.h:300`对`drm_modeset_helper_vtables.h:1189`，`drm_connector.h:1350`对`:850`，`drm_encoder.h:40`对`:501`，`drm_mode_config.h:47`对`:1497`。
  - 注册：`drm_crtc_helper_add`（`drm_modeset_helper_vtables.h:489`）等，只存一个 `helper_private` 指针（`:43-45`），所以多个 helper 库共用同一张表。
  - core 侧先判空再调用 helper 钩子，如 `drm_atomic_helper.c:1039` 的 `if (!funcs || !funcs->atomic_check)`，`:2989` 的 `!funcs->atomic_begin`。
- **槽位**：`_funcs` 里 legacy 入口填 helper 提供的 `drm_atomic_helper_*`（`appletbdrm.c:561-567,600-607`）；`_helper_funcs` 只填硬件相关部分：
  ```c
  // drivers/gpu/drm/vkms/vkms_crtc.c:194-200
  static const struct drm_crtc_helper_funcs vkms_crtc_helper_funcs = {
      .atomic_check  = vkms_crtc_atomic_check,
      .atomic_begin  = vkms_crtc_atomic_begin,
      .atomic_flush  = vkms_crtc_atomic_flush,
      .atomic_enable = drm_crtc_vblank_atomic_enable,
      .atomic_disable = drm_crtc_vblank_atomic_disable,
  };
  ```
  最小驱动只填一个钩子，如 `appletbdrm.c:596-598` 的 crtc helper 只有 `.mode_valid`。
- **不变式**：
  1. helper 可选，"highly recommended" 而非强制（`drm_modeset_helper_vtables.h:38-41`）。
  2. 可部分使用——"mix and match"（`drm_atomic_helper.c:60-63`）。
  3. 新驱动不得自己实现 legacy `_funcs` 入口，必须用 helper 提供的实现（`drm_atomic_helper.c:65-68`）。
- **强制手段**：函数指针类型检查（编译期）；运行期 NULL 判空；文档约束。未发现"驱动漏填表"的编译期检查。
- **典型实现者**：`drivers/gpu/drm/tiny/appletbdrm.c:554-610`；`drivers/gpu/drm/vkms/vkms_crtc.c:100-105,194-200`、`vkms_plane.c:116-122,214-219`。
- **复现计数**：`drm_crtc_helper_add(` 83 文件 85 处；抽查 `appletbdrm.c:663` 属实。
- **7.0 现状**：结构未变，colorop 相关对象也沿用同一双层模式（未逐行核对，推断自 11.1 的 colorop 发现）。
- **业务类比（猜想）**：必填的"对象契约接口"加可选的"执行策略插件"，对应业务里"核心状态机接口"与"可插拔规则引擎"分层，填补"按 key 选择实现的注册表"空白的一种变体（这里是按对象类型固定两张表，而非运行时按 key 选择）。
- **与其它形状的关系**：11.1 的 duplicate/destroy 钩子就在 `_funcs` 表里；11.4 的 commit_tail 是 mode_config 这一层 helper 表的一个成员。
- **置信度**：高。

### 11.3 死锁回退重试锁协议（modeset-lock-backoff-retry）（deadlock-backoff-retry）

- **本质**：多把锁的加锁顺序由用户态间接决定，用 ww_mutex + acquire context 检测死锁；遇到 `-EDEADLK` 就释放全部已持锁、专等冲突那把、然后整个事务重跑，宏把正确写法封装成固定骨架。
- **内核里解决的问题**：atomic 更新可能同时涉及多个 crtc/plane/connector，加锁顺序无法静态确定，用传统"固定顺序加锁"会限制灵活性，用 ww_mutex 的死锁探测加回退重试可以安全地按任意顺序加锁。
- **骨架**：
  - 范式注释，`drivers/gpu/drm/drm_modeset_lock.c:47-60`：
    ```
    retry:
    foreach (lock in random_ordered_set_of_locks) {
        ret = drm_modeset_lock(lock, ctx)
        if (ret == -EDEADLK) {
            ret = drm_modeset_backoff(ctx);
            if (!ret) goto retry;
    ```
  - `modeset_lock`（`drm_modeset_lock.c:292`）用 `ww_mutex_lock*`（`:309-316`），`-EALREADY` 吞掉（`:321-326`），`-EDEADLK` 记 `ctx->contended = lock`（`:328-330`）。
  - `drm_modeset_backoff`（`:348`）先 drop 全部锁，再单独拿冲突锁（`:359-363`）。
  - `drm_modeset_lock_all_ctx`（`:451-488`）固定顺序：`connection_mutex`→所有 crtc→所有 plane→所有 private obj。
  - 宏 `DRM_MODESET_LOCK_ALL_BEGIN/END`（`include/drm/drm_modeset_lock.h:175-182,203-211`）把 `retry:`/`fail:` 标签和上面的逻辑封装，驱动只需在中间写业务代码。
  - 实际 atomic ioctl 路径：`drm_atomic_uapi.c:1621-1622`（初始化 ctx）、`:1626`（`retry:`）、`:1724-1728`（EDEADLK 时 `drm_atomic_state_clear` + `drm_modeset_backoff` + `goto retry`）。
- **槽位**：驱动在 `atomic_check` 里想加额外锁时，必须用 `state->acquire_ctx`，遇 `-EDEADLK` 原样向上返回（`drm_modeset_helper_vtables.h:1311` 一带、`drm_mode_config.h:174-175`）。
- **不变式**：`atomic_check` 可以返回 `-EDEADLK`，`atomic_commit` 不可以（11.1 的规则 3）；多处函数文档规定"遇 EDEADLK 要回退重启，其它错误致命"（`drm_atomic.c:1642`）；BEGIN/END 必须用同一个 `ret` 变量（`drm_modeset_lock.h:190-196`）。
- **强制手段**：ww_mutex + lockdep；`WARN_ON(ctx->contended)`（`drm_modeset_lock.c:299`）、`WARN_ON(!contended)`（`:366`）；没有编译期检查"漏写 backoff"，这正是用宏封装的原因。
- **典型实现者**：`drivers/gpu/drm/drm_atomic_uapi.c:1726`；`drm_crtc.c:749`、`drm_client_modeset.c:1249`（用宏）。
- **复现计数**：`drm_modeset_backoff` 38 文件 133 处（含 tests）；`EDEADLK` 在 `drivers/gpu/drm` 96 文件 271 处（含注释和 tests，非全部是使用点）；抽查 `drm_framebuffer.c:1083`、`drm_client_modeset.c:1107`、`drm_mode_object.c:592` 为真实 `if (ret == -EDEADLK)` 用法。
- **7.0 现状**：旧的 `drm_modeset_lock_all`（手写 retry 循环，`drm_modeset_lock.c:140-175`）仍在但被标"brittle"（依赖全局 `config->acquire_ctx`），推荐新代码显式传 ctx；`todo.rst:155-162` "Fallout from atomic KMS" 讨论同一问题。
- **业务类比（猜想）**：多资源加锁的"乐观重试协议"，对应分布式事务里"按需加锁、探测到循环等待就整体回滚重试"，可以填补"跨步骤补偿回滚"的空白——这里补偿的粒度是"回到事务开头重来"而非逐步撤销。
- **与其它形状的关系**：是 11.1 事务能并发安全执行的基础设施。
- **置信度**：高。

### 11.4 commit_tail 阶段流水线（可整体替换/重排）（staged-pipeline-overridable）

- **本质**：commit 分成固定的阶段序列（disable→commit planes→enable→……→cleanup），默认实现由 core 提供，驱动可以整表替换成自己的函数，也可以直接调用导出的各阶段函数自己重新排列。
- **内核里解决的问题**：不同硬件对"先关后开"还是"先开后关"、对 vblank 等待方式的需求不同，但大多数驱动只需要调整顺序或插入/跳过某个阶段，不需要重写整个提交逻辑。
- **骨架**：
  - `commit_tail`（`drivers/gpu/drm/drm_atomic_helper.c:2034`）：`wait_for_fences`（`:2058`）、`wait_for_dependencies`（`:2060`），然后：
    ```c
    if (funcs && funcs->atomic_commit_tail)
        funcs->atomic_commit_tail(state);
    else
        drm_atomic_helper_commit_tail(state);
    ```
    （`:2071-2074`），之后 `commit_cleanup_done`（`:2082`）、`drm_atomic_state_put`（`:2084`）。
  - 默认序列 `drm_atomic_helper_commit_tail`（`:1983-2000`，按源码顺序）：`commit_modeset_disables` → `commit_planes(dev, state, 0)` → `commit_modeset_enables` → `fake_vblank` → `commit_hw_done` → `wait_for_vblanks` → `cleanup_planes`。
  - runtime-PM 版 `drm_atomic_helper_commit_tail_rpm`（`:2013-2031`）顺序不同：disables→enables→`commit_planes(..., DRM_PLANE_COMMIT_ACTIVE_ONLY)`，适用于需要 CRTC 开着才能提交的驱动（`:2003-2011`）。
  - `modeset_disables`（`:1566`）内部 `disable_outputs`（`:1369-1375`）调用顺序：encoder/bridge disable → encoder/bridge post_disable → crtc disable；`modeset_enables`（`:1759`，`:1763-1769`）：crtc enable → encoder/bridge pre_enable → encoder/bridge enable → writebacks，与禁用顺序镜像。
- **槽位**：`drm_modeset_helper_vtables.h:1533` 的 `atomic_commit_tail` 钩子，默认值即 `drm_atomic_helper_commit_tail()`（`:1530-1531`）。驱动可以：
  - 什么都不填（走默认）；
  - 直接指向默认（`drivers/gpu/drm/ingenic/ingenic-drm-drv.c:1033`）；
  - 包一层再调用默认（`mgag200_mode.c:752`、`vmwgfx_kms.c:1143`）；
  - 完全自排：`vkms_drv.c:65-87`，顺序是 disables→commit_planes(0)→enables→fake_vblank→hw_done，再用 `wait_for_flip_done` 替代 `wait_for_vblanks`。
- **不变式**：钩子被调用时 state 已 swap，传入的是旧 state（`drm_modeset_helper_vtables.h:1507-1510`）；自实现时必须调用 `commit_hw_done`，之后不能再安全访问 `new_crtc_state`（`drm_atomic_helper.c:2062-2065`），然后才能 `cleanup_planes`；关闭顺序和打开顺序互为镜像。
- **强制手段**：无类型层面强制，纯靠文档和评审；驱动替换整张表时编译器只检查函数签名。
- **典型实现者**：`drivers/gpu/drm/vkms/vkms_drv.c:65-87`（完全自排）；`ingenic-drm-drv.c:1033`（直接用默认）；`mgag200_mode.c:752`（包一层）。
- **复现计数**：`drm_atomic_helper_commit_tail\b` 全树 9 文件 14 处（其中 `drm_bridge.c:93` 是注释非调用）；`.atomic_commit_tail =` 29 文件 29 处；`drm_atomic_helper_commit_tail_rpm` 17 文件 20 处（比默认版更常用）。
- **7.0 现状**：bridge 的 pre_enable/enable 已拆成独立导出函数（`drm_atomic_helper_commit_encoder_bridge_*`，`:1176,1316,1618,1700`），方便驱动自己排序而不必整表重写。
- **业务类比（猜想）**：标准审批/发布流水线，默认走统一阶段序，少数业务线可以整体替换成自己的编排，但阶段函数本身可复用——对应"流程引擎提供标准步骤库，允许整体换一套编排"。
- **与其它形状的关系**：是 11.1 commit 阶段里"写硬件"那部分的细化；与 11.5（bridge 链）共享同一组 disable/enable 阶段。
- **置信度**：高。

### 11.5 bridge 链（encoder-bridge-chain）（chained-bridge-pipeline）

- **本质**：encoder 之后挂一条 bridge 链表，core 持有链表结构和"方向固定"的调用顺序（disable/pre_enable 逆序，post_disable/enable 正序），还负责总线格式的逆向协商；驱动只实现单个 bridge 的钩子。
- **内核里解决的问题**：一块屏幕前可能串联多个转换芯片（如 MIPI→eDP→连接器），每个芯片只知道自己，不知道整条链，core 需要统一驱动整条链按正确顺序上下电、并协商相邻两级都认可的像素格式。
- **骨架**：
  - 挂接 `drm_bridge_attach`（`drivers/gpu/drm/drm_bridge.c:499`）：校验必须先 `drm_bridge_add()`（`:512-513`）、`previous` 须属于同一 encoder（`:518-521`）、已挂接返回 `-EBUSY`（`:523-526`）；链表插入二选一：
    ```c
    if (previous)
        list_add(&bridge->chain_node, &previous->chain_node);
    else
        list_add(&bridge->chain_node, &encoder->bridge_chain);
    ```
    （`:529-532`）；随后回调 `bridge->funcs->attach`（`:534-538`），atomic bridge 还会 `drm_atomic_private_obj_init` 把 bridge 状态纳入 11.1 的同一套事务（`:540-552`）。
  - 调用顺序（均在 `drm_bridge.c`，`@bridge` 是离 encoder 最近的一个）：
    - `drm_atomic_bridge_chain_disable`（`:770`）：`list_for_each_entry_reverse`（`:780`），逆序。
    - `drm_atomic_bridge_chain_post_disable`（`:826`）：`list_for_each_entry_from`，正序（有 `pre_enable_prev_first` 例外）。
    - `drm_atomic_bridge_chain_pre_enable`（`:920`）：`list_for_each_entry_reverse`（`:931`），逆序；文档举例（`:896-915`）链 A→B→C→D→E，若 B/D/E 设置 `pre_enable_prev_first`，实际顺序是 C,D,E,A,B。
    - `drm_atomic_bridge_chain_enable`（`:988`）：`list_for_each_entry_from`（`:998`），正序。
  - 总线格式协商：`drm_atomic_bridge_chain_select_bus_fmts`（`:1154`）递归 `select_bus_fmt_recursive`（`:1033`），依赖钩子 `atomic_get_output_bus_fmts`/`atomic_get_input_bus_fmts`；链尾没实现 output 钩子时只试 `display_info.bus_formats[0]` 或 `MEDIA_BUS_FMT_FIXED`（`:1140-1143`）；该协商在各 bridge 的 `atomic_check` 之前、按逆序执行（`drm_atomic_bridge_chain_check:1281-1311`，逆序见 `:1298`）。
- **槽位**：`include/drm/drm_bridge.h:64` `struct drm_bridge_funcs`：`attach:78`、`atomic_pre_enable:319`、`atomic_enable:339`、`atomic_disable:356`、`atomic_post_disable:375`、`atomic_duplicate_state:393`。旧的非 atomic 钩子仍在但文档要求新驱动用 atomic 版（`:195,219,273,298`，如"New drivers shall use atomic_disable"）。
- **不变式**：实现任一 atomic 钩子就必须填 `atomic_duplicate_state`，否则必须留空（二选一，`drm_bridge.h:384-389`）；pre_enable 时不能提前打开通向下一级的显示链路（`:312-316`）；对象必须用 `devm_drm_bridge_alloc()` 分配，否则 `DRM_WARN`（`drm_bridge.c:508-509`）；`drm_bridge_get/put` 配对（`:514,567`）。
- **强制手段**：`DRM_WARN` 与 `-EINVAL`/`-EBUSY` 返回码；没有发现编译期强制。
- **典型实现者**：本次未逐个读具体 bridge 驱动实现，仅确认 core 侧的链表与调用序；`drivers/gpu/drm/tests/drm_bridge_test.c` 在复现计数里出现。
- **复现计数**：`drm_bridge_attach(` 122 文件 144 处；`.atomic_pre_enable =` 25 文件 25 处；`.atomic_get_input_bus_fmts =` 36 文件 37 处；抽查 `drm_bridge.c:780` 是真实的反向遍历，`:93` 是注释引用。
- **7.0 现状**：`todo.rst:493-503,509-518` 要求 bridge 走引用计数化，把 `of_drm_find_bridge()`（不取引用，已弃用）全部换成 `of_drm_find_and_get_bridge()`；`pre_enable_prev_first` 是较新补出来的顺序例外。
- **业务类比（猜想）**：流水线上下游模块各自独立实现，上下游顺序由平台统一驱动，相邻模块需要"协商一个双方都认可的数据格式"——对应多级审批/多级供应商对接时的"接口协议协商"。
- **与其它形状的关系**：是 11.4 commit_tail 里 modeset_disables/enables 阶段调用的具体对象；bridge 状态本身也走 11.1 的事务。
- **置信度**：中高，未读具体 bridge 驱动样本与 `drm_bridge_connector.c`。

### 11.6 声明式属性加 core 校验写入 state（declarative-property-validation）

- **本质**：属性的值域由声明时的类型（range/signed_range/enum/bitmask/blob/object/bool）决定；用户态设置一个属性值时，core 统一做合法性校验（含引用对象/blob 的查找与计数），通过后才写入 atomic state，驱动的 `atomic_set_property` 只处理"已经合法"的值。
- **内核里解决的问题**：数十个标准属性加上驱动自定义属性，如果每个驱动都各自校验范围/类型，容易遗漏或不一致；统一在 core 校验能保证值域规则和存储格式只有一处实现。
- **骨架**：
  - 声明函数（均在 `drivers/gpu/drm/drm_property.c`）：`drm_property_create`（`:97`，通用）、`drm_property_create_enum`（`:162`，配合 `drm_property_add_enum:390`）、`drm_property_create_bitmask`（`:210`）、`drm_property_create_range`（`:277`）、`drm_property_create_signed_range`（`:305`）、`drm_property_create_object`（`:332`）、`drm_property_create_bool`（`:369`）。blob 本身用通用 `drm_property_create(..., DRM_MODE_PROP_BLOB, ...)` 声明，未找到专用的"blob 属性"声明函数（`drm_property_create_blob` 创建的是 blob 对象而非属性）。
  - 校验 `drm_property_change_valid_get`（`:944`）：`IMMUTABLE` 直接拒绝（`:949-950`）；RANGE 比较 `values[0]/values[1]`（`:954-957`）；SIGNED_RANGE 按 `U642I64` 比较（`:958-964`）；BITMASK 要求 `!(value & ~valid_mask)`（`:965-971`）；BLOB/OBJECT 分别用 `drm_property_lookup_blob`/`__drm_mode_object_find` 查找并带出引用（`:972-991`）；其余（enum）逐个比对（`:993-996`）；配对的 `drm_property_change_valid_put`（`:999-1008`）释放引用。
  - 写入 state：`drm_atomic_set_property`（`drivers/gpu/drm/drm_atomic_uapi.c:1170`）第一步就是 `drm_property_change_valid_get`（`:1181-1182`），不合法直接 `-EINVAL`；通过后按对象类型分派到 `drm_atomic_{connector,crtc,plane,colorop}_set_property`（`:1202,1224,1267,1252-1262`）；不认识的属性再转给驱动的 `funcs->atomic_set_property`（crtc `:471-472`、plane `:613-614`、connector `:934-935`）。
- **槽位**：驱动调用上述声明函数创建自定义属性；自定义属性的存取填 `atomic_set_property`/`atomic_get_property`。
- **不变式**：值必须先过 core 校验才能进入 state；引用型值（blob/object）的 get/put 必须成对；属性类型与值域一一对应，驱动不应重复校验。`todo.rst:354-372` 还提出 atomic 之后应避免驱动私有属性，倾向 core 统一定义（"收敛到唯一写法"的又一例）。
- **强制手段**：运行期校验函数（上面列出）；类型分派函数 `drm_property_type_is`；未发现编译期强制。
- **典型实现者**：本次主要读 core 实现，驱动侧只做了声明计数，未读具体样本。
- **复现计数**：`drm_property_create_(range|enum|bitmask|bool|signed_range|object)(` 28 文件 147 处（数字偏小因为多数标准属性由 core 创建）；抽查 `drm_property.c:277-281` 实现属实。
- **7.0 现状**：新增 `DRM_MODE_OBJECT_COLOROP` 分支（`drm_atomic_uapi.c:1252-1262`），说明属性校验+写入的模式仍在扩展覆盖新对象类型。
- **业务类比（猜想）**：表单字段的"类型驱动校验"（范围/枚举/位掩码/外键引用），引用型字段的查找即顺带计数（借用语义），正对应业务系统常见的"字段声明表 + 统一校验器 + 外键引用计数"。
- **与其它形状的关系**：是 11.1 事务里"从用户输入到合法 state"这一步的细化。
- **置信度**：中高，blob 属性专用声明函数未找到。

### 11.7 ioctl 声明式分发表加权限位（DRM + V4L2 两个独立子系统印证）（declarative-ioctl-dispatch-table）

- **本质**：把"ioctl 号、处理函数、权限/行为标志、名字"四元组做成一张按号码下标的指定初始化静态数组；分发函数按号码查表，统一在一处完成权限检查，处理函数不写权限代码。该模式在 DRM 和 V4L2 两个完全独立的子系统里各自存在一份同构实现。
- **内核里解决的问题**：一个字符设备要暴露几十到上百个 ioctl，权限模型（谁能调、是否需要 master/鉴权）需要和具体处理函数解耦，便于统一审计和日志。
- **骨架（DRM 侧）**：
  - 权限位枚举 `enum drm_ioctl_flags`（`include/drm/drm_ioctl.h:82-121`）：`DRM_AUTH=BIT(0):88`、`DRM_MASTER=BIT(1):100`、`DRM_ROOT_ONLY=BIT(2):111`、`DRM_RENDER_ALLOW=BIT(5):121`。
  - 表项宏 `DRM_IOCTL_DEF(ioctl, _func, _flags)`（`drivers/gpu/drm/drm_ioctl.c:623-629`）：`[DRM_IOCTL_NR(ioctl)] = { .cmd=ioctl, .func=_func, .flags=_flags, .name=#ioctl }`；驱动私有表用另一个宏 `DRM_IOCTL_DEF_DRV`（`include/drm/drm_ioctl.h:151-156`）。
  - core 表 `drm_ioctls[]`（`drm_ioctl.c:632`），条目示例：`DRM_IOCTL_DEF(DRM_IOCTL_VERSION, drm_version, DRM_RENDER_ALLOW)`（`:633`）、`SET_UNIQUE ... DRM_AUTH|DRM_MASTER|DRM_ROOT_ONLY`（`:643`）、`MODE_ATOMIC, drm_mode_atomic_ioctl, DRM_MASTER`（`:701`）。
  - 权限检查 `drm_ioctl_permit()`（`:599-621`）：`ROOT_ONLY` 要 `CAP_SYS_ADMIN`；`AUTH` 要已鉴权或是 render client；`MASTER` 要当前 master；**默认拒绝** render client，除非显式 `DRM_RENDER_ALLOW`（`:616-618`）。
  - 分发 `drm_ioctl()`（`:821-904`）：设备已拔出 `-ENODEV`（`:840`）；按 core/驱动区间查表，两处都用 `array_index_nospec` 做 Spectre 防护（`:851,857`）；函数指针**取自内核表而非用户传入**（`:874-875` 注释 "Do not trust userspace"）；`drm_ioctl_kernel`（`:787-806`）依次做 unplug 检查、`drm_ioctl_permit`、调用 `func`。
- **骨架（V4L2 侧，印证同构）**：
  - `struct v4l2_ioctl_info`（`drivers/media/v4l2-core/v4l2-ioctl.c:2850-2858`）：`ioctl/flags/name/func/debug`；宏 `IOCTL_INFO`（`:2881-2888`）同样是 `[_IOC_NR(_ioctl)] = {...}` 指定下标初始化，`.name = #_ioctl`；表 `v4l2_ioctls[]`（`:2916`），如 `IOCTL_INFO(VIDIOC_QUERYCAP, v4l_querycap, v4l_print_querycap, 0)`（`:2917`）。标志含义不同：`INFO_FL_PRIO/CTRL/QUEUE/ALWAYS_COPY/CLEAR`（`:2860-2871`）是行为元数据而非权限位；第二层间接是驱动的 `struct v4l2_ioctl_ops`（`include/media/v4l2-ioctl.h:292`），`v4l_*` 函数转调驱动 ops，未实现则 `-ENOTTY`。
- **槽位**：驱动私有表加一行 `DRM_IOCTL_DEF_DRV(MY_OP, my_func, DRM_AUTH|DRM_RENDER_ALLOW)`（示例见 `drm_ioctl.c:775-778` kerneldoc）；V4L2 则实现 `v4l2_ioctl_ops` 里对应的成员函数。
- **不变式**：权限检查先于处理函数执行，且只有一处实现；DRM 默认拒绝未标注 `RENDER_ALLOW` 的 render client；处理函数签名固定（DRM 为 `(dev, data, file_priv)`，且 `data` 已在内核内存里）。
- **强制手段**：枚举类型、const 数组、统一的 permit/分发函数；`.name` 字符串化供日志；指定下标初始化若重复会被编译器警告覆盖（C 语言事实，非专门检查）。
- **典型实现者**：`drivers/gpu/drm/amd/amdgpu/amdgpu_drv.c:3068,3071`；`drivers/gpu/drm/vc4/vc4_drv.c:183`；`drivers/gpu/drm/vgem/vgem_drv.c:87`。
- **复现计数**：DRM 全树 `DRM_IOCTL_DEF\w*\(` 422 行（core 表 78 条 + 驱动私有表 341 处）；`i915_driver.c` 单文件 59 条，`radeon_drv.c` 40 条；V4L2 的 `v4l2_ioctls[]` 为类似规模的静态表（未重新计数，沿用 `v4l2-ioctl.c:2916` 起的表头和条目）。抽查 `amdgpu_drv.c:3068`、`vc4_drv.c:183`、`vgem_drv.c:87`、`drm_ioctl.c:633` 均为真实表项。
- **7.0 现状**：未找到旧的 `DRM_UNLOCKED` 标志（已删除）；新增 `DRM_IOCTL_GEM_CHANGE_HANDLE`（`:663`）、`DRM_IOCTL_SET_CLIENT_NAME`（`:670`）、`DRM_IOCTL_MODE_CLOSEFB`（`:692`）；很多旧 ioctl 保留表项但实现换成 `drm_noop`/`drm_invalid_op` 占位。
- **业务类比（猜想）**：API 路由表——每行含路径、处理器、权限/行为元数据，可由接口规格表直接生成代码；这类表天然适合用声明式 DSL/配置文件驱动代码生成。
- **与其它形状的关系**：是 11.6 属性校验、11.1 atomic ioctl 的外层分发入口。
- **置信度**：高（DRM 侧深入核对，V4L2 侧对比较浅，只确认了宏和表的同构，未逐条核对 flags 的完整语义）。

### 11.8 `drmm_` 托管资源（生命周期绑定 owner 对象而非物理 device）（owner-scoped-managed-resource）

- **本质**：资源挂在 `drm_device` 自身的释放链表上，按登记的相反顺序（LIFO）在该对象最后一次被 `drm_dev_put()` 释放时统一清理——而不是绑定到背后的 `struct device`（后者可能先于用户态引用结束而 unbind）。
- **内核里解决的问题**：传统 `devm_*` 把资源生命周期绑到物理设备的 unbind，但 DRM 设备在物理设备拔出后，只要用户态还有打开的 fd/句柄，逻辑设备就必须继续存活；`drmm_*` 把"谁持有我"的锚点换成了引用计数对象本身。
- **骨架**：
  - 设计说明（`drivers/gpu/drm/drm_managed.c:21-38`）："tied to the lifetime of struct drm_device, which can outlive the underlying physical device"（`:24-27`）；"released in reverse order" 于最终 `drm_dev_put()`（`:30-32`）。
  - 数据结构：`drmres_node{list_head, release, name, size}`（`:40-48`），`drmres{node, data[]}`（`:50-57`）。
  - 挂链 `add_dr()`（`:118-128`）在 `dev->managed.lock` 自旋锁下头插（`list_add`），使遍历即 LIFO；释放 `drm_managed_release()`（`:65-81`）顺序遍历并逐个调 `release`。
  - 动作登记 `__drmm_add_action()`（`:138-163`）；`drmm_add_action_or_reset`（`include/drm/drm_managed.h:33-44`）登记失败时立即执行 action，标 `__must_check`。
  - 内存分配：`drmm_kmalloc`（`drm_managed.c:229`）、`drmm_kstrdup`（`:257`）、`drmm_kfree`（`:282`）；`drmm_kzalloc` 是 inline 包装（`include/drm/drm_managed.h:64-67`）。
  - 终释放 `drm_dev_release()`（`drivers/gpu/drm/drm_drv.c:901-914`）：先调 `driver->release`，再 `drm_managed_release(dev)`，再 `kfree(dev->managed.final_kfree)`；它是 `kref_put` 的回调（`:945`）。
  - 与 devm 的接合点 `__devm_drm_dev_alloc()`（`drm_drv.c:817-839`）：用 `devm_add_action_or_reset(parent, devm_drm_dev_init_release, dev)` 保证父 device unbind 时只做一次 `drm_dev_put`，真正的 drmm 资源释放要等 refcount 归零。`drmm_add_final_kfree` 带三处 WARN_ON 保证只设置一次、且 `drm_device` 落在 container 内（`:130-136`）。
- **槽位**：驱动调用 `drmm_kzalloc`/`drmm_add_action_or_reset`/`drmm_mutex_init` 等，不写释放代码。例：
  ```c
  // drivers/gpu/drm/tiny/gm12u320.c:172
  gm12u320->cmd_buf = drmm_kmalloc(&gm12u320->dev, CMD_SIZE, GFP_KERNEL);
  ```
  `drmm_mode_config_init(dev)` 在多个 tiny 驱动里使用（`cirrus-qemu.c:546`、`sharp-memory.c:551`、`repaper.c:978`、`pixpaper.c:1082`）。
- **不变式**：释放顺序 LIFO；生命周期锚在 refcount 归零而非 unbind；登记失败必须立即执行 action（`_or_reset` 版本，且 `__must_check`）；`drm_device` 必须内嵌在驱动容器里且只做一次 final_kfree 登记。
- **强制手段**：`__must_check`、WARN_ON、`drm_dbg_drmres` 追踪日志、`kmalloc_node_track_caller` 让内存工具看到真实调用点。
- **典型实现者**：`drivers/gpu/drm/tiny/gm12u320.c:172,185`；core 自身也用它管理 minor（`drm_drv.c:147,162`）和 vma_offset_manager（`drm_gem.c:160`）。
- **复现计数**：`drmm_kzalloc` 111 次/86 文件（对比 `devm_kzalloc` 7322 次，说明 `drmm_` 仍是 DRM 子系统内的局部做法）；`drivers/gpu/drm` 内 `drmm_\w+\(` 调用 483 行。抽查 `drm_drv.c:147`、`drm_gem.c:160`、`gm12u320.c:185` 为真实调用。
- **7.0 现状**：API 完整，含 `drmm_release_action`（`:191`）；本次未在 DRM 之外的子系统发现同名前缀。
- **业务类比（猜想）**：直接填补 README 指出的"对象生命周期"空白——资源绑定到"逻辑对象的引用计数"而非"物理连接的存续"，适合多租户系统里"租户对象可能比底层连接更长寿"的场景（如长连接断开但会话仍需清理挂起的资源）。
- **与其它形状的关系**：和 11.9（drm_sched 的 cancel_job）、11.11（media pipeline 的回滚）同属"core 持有生命周期骨架"主题，但 drmm 更通用，是纯粹的资源管理原语。
- **置信度**：高。

### 11.9 drm_sched 任务流水线 + 超时重试（job-entity-scheduler-fence-pipeline）

- **本质**：core 持有"依赖满足→run_job→等硬件 fence→free_job"的完整流水线和超时看门狗，驱动只填 4-5 个回调；超时发生时 core 摘下任务、调驱动的恢复钩子，再决定是否重新 arm 超时。
- **内核里解决的问题**：GPU/加速器提交任务需要排队、等依赖、超时检测和复位恢复，这套流程在不同硬件驱动间高度一致，core 统一实现能避免每个驱动各自写一遍脆弱的队列和看门狗代码。
- **骨架**：
  - 回调表 `struct drm_sched_backend_ops`（`include/drm/gpu_scheduler.h:412-536`）：`prepare_job:423`（返回仍需等待的 fence）、`run_job:458`（返回硬件 fence，注释 `:447-451` 强调调度器"继承"该 fence 的引用）、`timedout_job:511`（返回 `enum drm_gpu_sched_stat`）、`free_job:517`、`cancel_job:535`（`drm_sched_fini` 时取消未执行 job，必须 signal 硬件 fence 但不得 free job）。
  - 链路类型：`job->entity`（`gpu_scheduler.h:358`）→`drm_sched_rq.sched`（`:252`）→`job->sched`（`:355`）→`job->s_fence`（`:357`）→`s_fence->scheduled/finished`（`:269/281`，内嵌的 `dma_fence`）。
  - 运行主路径（`drivers/gpu/drm/scheduler/sched_main.c:1260-1287`）：累加 `credit_count`→`drm_sched_job_begin`→`fence = ops->run_job(sched_job)`（`:1268`）→`drm_sched_fence_scheduled`→`dma_fence_add_callback(fence, &cb, drm_sched_job_done_cb)`（`:1275`），已 signal（`-ENOENT`）直接走完成路径（`:1275-1276`）。
  - 超时：看门狗是 delayed_work（`INIT_DELAYED_WORK(&sched->work_tdr, drm_sched_job_timedout)`，`:1372`）；`drm_sched_job_timedout()`（`:537-579`）取 `pending_list` 第一个 job，先摘下避免并发 free（`:551-557`），再调用 `job->sched->ops->timedout_job(job)`（`:560`），按返回值决定是否手工 free_job、重插、重新 arm 超时。
  - `drm_sched_resubmit_jobs()`（`:737-771`）**已标注 deprecated**（`:719` "Deprecated, don't use in new code!"），文档解释违反 dma_fence 的完成契约、有与内存管理死锁的风险（`:726-729`），推荐改用 `drm_sched_for_each_pending_job()` 自行恢复。
  - 共享 GPU 复位时，超时处理工作队列共享同一个 lockdep map（`drm_sched_alloc_wq`，`:1290-1304`），目的是让 lockdep 能发现提交队列里的 fence 相关死锁。
- **槽位**：每个驱动一个 `static const struct drm_sched_backend_ops`。例：`drivers/gpu/drm/etnaviv/etnaviv_sched.c:103`、`drivers/gpu/drm/lima/lima_sched.c:494`、`drivers/gpu/drm/v3d/v3d_sched.c:835/841/847/853`（每类队列一个超时函数）、`drivers/gpu/drm/xe/xe_guc_submit.c:1916`。
- **不变式**：`run_job` 返回的 fence 引用由调度器继承，驱动不得重复 get；`arm` 之后 job 不可再修改，只能 push（"point of no return"，`sched_main.c:1040-1043`）；`cancel_job` 必须 signal 硬件 fence 且不得 free job；超时恢复要求先 stop 调度器再恢复。
- **强制手段**：回调表类型签名；lockdep 映射；`WARN_ON(!drm_sched_is_stopped(job->sched))`（`:1600`）；kerneldoc。
- **典型实现者**：`etnaviv_sched.c:103`、`lima_sched.c:494`、`v3d_sched.c:835-853`、`xe_guc_submit.c:1916`，以及 `drivers/accel/rocket/rocket_job.c:406`、`drivers/accel/ethosu/ethosu_job.c:290`（说明该回调表跨出了 `drivers/gpu/drm` 这一棵目录树，被 `drivers/accel/` 下的加速器驱动复用）。
- **复现计数**：`.timedout_job =` 14 个文件实现，抽查均为真实赋值。
- **7.0 现状**：`cancel_job` 是较新成员，用于 `drm_sched_fini` 的 fence 保证（`sched_main.c:1401,1472`）；`drm_sched_resubmit_jobs` 标注弃用但仍存在并导出。
- **业务类比（猜想）**：任务队列 + 看门狗 + 补偿钩子，直接对应"异步任务执行器：提交→执行→超时检测→失败恢复"，填补"配额与背压"（`credit_count`累加即一种背压机制）和"补偿回滚"两处空白。
- **与其它形状的关系**：`s_fence` 本身是 11.10 dma_fence 的实例；和 11.8 的 `cancel_job` 回调共享"退出时安全终止"的思路。
- **置信度**：高；entity 内部指向 rq/scheduler 的具体字段名未逐一核对。

### 11.10 dma_fence 一次性信号对象 + dma_resv 容器（one-shot-signal-object + fence-collection）

- **本质**：`dma_fence` 是跨驱动共享的"完成承诺"——只能从未完成单向变为完成，不能倒退，`test_and_set_bit` 保证多次调用 signal 只有第一次生效；`dma_resv` 是挂在 buffer 上的 fence 集合容器，用 ww_mutex 做写侧加锁、RCU 做读侧遍历。
- **内核里解决的问题**：GPU/DMA 操作是异步的，不同驱动、不同子系统之间需要一种统一的"这个操作完成了吗，完成后通知我"的原语，并且要能安全地挂在同一个 buffer 上追踪"谁在读/谁在写"。
- **骨架**：
  - `struct dma_fence`（`include/linux/dma-fence.h:67-98`）：`lock`（外部自旋锁指针）、`ops`、复用内存的 union（cb_list/timestamp/rcu，`:86-92`）、`context/seqno/flags/refcount/error`。flag 位（`:100-106`）：`SIGNALED_BIT`、`TIMESTAMP_BIT`、`ENABLE_SIGNAL_BIT`。
  - `struct dma_fence_ops`（`:128-`）：`get_driver_name:138`、`get_timeline_name:150`、`enable_signaling:187`、`signaled:204`、`wait:222`、`release:233`、`set_deadline:253`。
  - **只生效一次的机制**，`dma_fence_signal_timestamp_locked()`（`drivers/dma-buf/dma-fence.c:362-385`）：
    ```c
    lockdep_assert_held(fence->lock);
    if (unlikely(test_and_set_bit(DMA_FENCE_FLAG_SIGNALED_BIT, &fence->flags)))
        return;
    list_replace(&fence->cb_list, &cb_list);
    ```
    `test_and_set_bit` 原子保证只有第一次调用者继续执行；文档（`:354-356`）："fence can only go from the unsignaled to the signaled state and not back"。回调在持锁状态下被调用，可能运行在 atomic/irq 上下文（`dma_fence_add_callback` 注释 `:677`）。
  - `dma_fence_add_callback`（`:682-709`）：先无锁快速检测已 signal（`-ENOENT`，不调用 callback，`:691-694`）；否则持锁调用 `__dma_fence_enable_signaling()`（`:618-640`，同样用 `test_and_set_bit(ENABLE_SIGNAL_BIT)` 防重复启用）。
  - 跨驱动契约（`dma-fence.c:69-` DOC 注释）：fence 必须在合理时间内完成，有用户态 shader 的驱动需要超时与 hang 恢复；所有到达 `dma_fence_signal()` 的路径要用 `dma_fence_begin_signalling()`/`dma_fence_end_signalling()` 标注；允许在持有 `dma_resv_lock` 时 `dma_fence_wait()`，所以 signal 路径不能再取 `dma_resv` 锁（`:90-97`）。
  - **dma_resv**：`struct dma_resv`（`include/linux/dma-resv.h:155-179`）只有两个成员：`ww_mutex lock`（写侧）和 `struct dma_resv_list __rcu *fences`（读侧 RCU）。`dma_resv_add_fence()`（`drivers/dma-buf/dma-resv.c:287-325`）要求已 `dma_resv_lock` 且已 reserve 槽位（`BUG_ON(num_fences >= max_fences)`，`:319`），同 context 的 fence 会原位替换旧的并 `dma_fence_put`（`:306-317`），`smp_wmb()` 后才加计数使 RCU 读侧一致（`:323-325`）。
  - 与 GEM buffer 的关系：`include/drm/drm_gem.h:392,401` 的 `obj->resv`/`obj->_resv`；`drivers/gpu/drm/drm_gem.c:231-233` 默认内嵌初始化，也允许被替换成共享的 resv；kerneldoc（`include/linux/dma-resv.h:150-153`）明确"drm_gem_object with the same scheme"。
- **槽位**：驱动实现 `dma_fence_ops` 并以 `dma_fence_init` 初始化（本体未读到行号）。典型实现者：`drivers/gpu/drm/scheduler/sched_fence.c:77`、`drivers/gpu/drm/vgem/vgem_fence.c:66,166,213,228`。
- **不变式**：signal 单向不可逆；回调可能在持锁/中断上下文运行；写侧必须持锁，读侧可 RCU；先 reserve 再 add；容器 fence 禁止直接加入（须拆开，`WARN_ON(dma_fence_is_container(fence))`，`:301`）。
- **强制手段**：`lockdep_assert_held`、`WARN_ON`/`BUG_ON`、RCU lockdep（`RCU_LOCKDEP_WARN`，`dma-fence.c:1132,1164`）、`dma_fence_begin/end_signalling` 标注让 lockdep 检出死锁、`DEFINE_WD_CLASS` 统一 ww_mutex 死锁类。
- **典型实现者**：见上；另 `drm_sched` 的 `s_fence`（11.9）是最大的使用者之一。
- **复现计数**：`dma_fence_signal\b` 109 次/45 文件（含前缀变体 158 次/55 文件）；抽查 `vgem_fence.c:66`、`sched_fence.c:77` 为真实调用，`dma-fence.c:46,90,224` 是注释文本。
- **7.0 现状**：`dma_fence_check_and_signal_locked`（`:443-452`）是新增的"检查并 signal"原语；`set_deadline` 是较新 ops 成员（`:253`）。`dma_fence_signal()` 本体定义行本次未找到（可能签名已变化）。
- **业务类比（猜想）**：一次性完成通知对象 + 挂在共享资源上的"占用登记簿"，对应分布式系统里的 Promise/Future 加"资源的读写者登记表"，可以填补"跨步骤补偿"和"对外接口版本演进"（`set_deadline` 这种渐进加字段的方式）两处空白。
- **与其它形状的关系**：是 11.9 drm_sched 的核心同步原语；也是 11.1 atomic 提交里 in-fence/out-fence 的基础类型。
- **置信度**：高；`dma_fence_signal()`/`dma_fence_init` 本体未精确定位。

### 11.11 media controller 图 + pipeline 启动校验（media-graph-pipeline-validate）

- **本质**：设备被抽象成"实体（entity）-焊盘（pad）-链接（link）"有向图，驱动只声明节点、焊盘、边以及每个实体的 `link_validate`；流水线启动时 core 遍历图、在 sink 侧统一调用校验，全部通过才标记焊盘归属某条 pipeline。
- **内核里解决的问题**：摄像头等媒体设备由多个独立探测、独立加载的子设备（sensor、ISP、编码器等）组成拓扑，需要一种与具体硬件无关的方式描述连接关系，并在启动采集前校验整条链路的格式/速率等约束是否兼容。
- **骨架**：
  - `struct media_link`（`include/media/media-entity.h:176`，含 `source/sink`、`reverse`、`is_backlink`）、`struct media_pad`（`:236`，含私有字段 `pipe` 指针，`:248`）、`struct media_entity`（`:349`，含 `pads/links/ops`）。
  - `media_create_pad_link`（`drivers/media/mc/mc-entity.c:1132-1194`）：WARN_ON 检查 pad 序号越界、source 必须带 `MEDIA_PAD_FL_SOURCE`、sink 必须带 `MEDIA_PAD_FL_SINK`（`:1143-1150`）；建正向 link（`:1152`）和 backlink（`:1167`），backlink 只用于遍历不上报用户态（`:1164-1165`），二者互指 `reverse`（`:1182-1183`）。
  - 流水线启动 `media_pipeline_start`（`:917`）持 `graph_mutex` 调用 `__media_pipeline_start`（`:771`）：`lockdep_assert_held(&mdev->graph_mutex)`（`:779`）；已启动只增 `start_count`（`:792-795`）；`media_pipeline_populate`（`:802`）收集焊盘；逐焊盘校验（`:811-892`）：焊盘已属别的 pipe 则 `-EBUSY`（`:824-829`）；对 sink 为当前焊盘的已启用 link 调用 `entity->ops->link_validate(link)`（`:855-858`）；带 `MEDIA_PAD_FL_MUST_CONNECT` 的焊盘必须有已启用 link 否则 `-ENOLINK`（`:881-888`）；全通过才写 `pad->pipe = pipe`（`:891`）。失败回滚把已写入的 `pad->pipe` 置空（`:898-913`）。
- **槽位**：`struct media_entity_operations`（`include/media/media-entity.h:278-287`）：`get_fwnode_pad/link_setup/link_validate/has_pad_interdep`，头文件注释（`:259-261`）明确 `link_validate` 是"Optional"。子设备常见写法是直接指到通用函数：`drivers/media/platform/xilinx/xilinx-csi2rxss.c:771`（`.link_validate = v4l2_subdev_link_validate`）。另一个槽位是声明式连线调用 `media_create_pad_link(source, src_pad, sink, sink_pad, flags)`（如 `xilinx-vipp.c:163,269`、`rcar-core.c:687,723,819`）。
- **不变式**：所有图修改和 pipeline 启停必须持有 `graph_mutex`（`lockdep_assert_held`，`:779`；文档 `mc-core.rst:238`）；`media_pipeline_start` 可嵌套，`start_count` 配对（`:792-795,894`）；一个焊盘同时只能属于一条 pipeline（`WARN_ON(origin->pipe && origin->pipe != pipe)`，`:785`）；link 只能 SOURCE→SINK（`:1147-1150`）；校验只在 sink 侧做一次，避免重复（`:832-834`，`mc-core.rst:243-244`）；通用子设备校验函数不能被 source 侧的 `link_validate` 递归引用（`v4l2-subdev.c:1538` 的 `WARN_ON`）。
- **强制手段**：运行时 WARN_ON 和 lockdep；`__must_check`（`:771,917`）；`MEDIA_PAD_FL_MUST_CONNECT`（`include/uapi/linux/media.h:210`）；文档。未发现专门的静态检查。
- **典型实现者**：`drivers/media/platform/xilinx/xilinx-dma.c:392` 加 `xilinx-vipp.c:163,269`；`drivers/media/platform/renesas/rcar-vin/rcar-dma.c:1312` 加 `rcar-core.c:687,723,819`；`drivers/media/platform/nxp/imx8-isi/imx8-isi-video.c:957` 加 `imx8-isi-core.c:161`。
- **复现计数**：`media_create_pad_link(` 159 次/73 文件；`media_pipeline_start(` 16 次/10 文件；`.link_validate =` 141 次/119 文件（范围 `drivers/media drivers/staging/media`，全树超时未统计）。抽查 `xilinx-vipp.c:163`、`rcar-core.c:687`、`imx8-isi-core.c:161` 均为真实调用。
- **7.0 现状**：未改名；新增 `__video_device_pipeline_start`/`video_device_pipeline_alloc_start`（`:972-992`）；`has_pad_interdep` 是较新槽位。
- **业务类比（猜想）**：有向数据流图 + 启动前静态校验节点契约，正对应仓库已有的"数据流管道（pipeliner）"形状在内核里的对应物，区别在于这里校验在"启动时"而非"定义时"做，且校验职责下放到每条边的 sink 侧。
- **与其它形状的关系**：和 11.12（v4l2-async）共同构成媒体设备"先异步装配、再校验启动"的两阶段。
- **置信度**：高。

### 11.12 v4l2-async 聚合装配（async-aggregate-assembly）

- **本质**：桥接驱动注册一个 notifier 并声明一份"期望子设备清单"（等待列表），子设备各自独立 probe、注册；core 负责按条件匹配、逐个触发 `bound`，等整棵 notifier 树的等待列表都清空才对根 notifier 触发一次 `complete`。
- **内核里解决的问题**：摄像头系统里 sensor、镜头、闪光灯等子设备由不同驱动、不同探测时机加载，桥接驱动（ISP）不能假设它们何时就绪，需要一种"声明依赖清单、全部到齐才继续"的异步装配机制。
- **骨架**：
  - `v4l2_async_nf_register`（`drivers/media/v4l2-core/v4l2-async.c:640-647`）：`WARN_ON(!notifier->v4l2_dev == !notifier->sd)`（即 root notifier 与 sub-notifier 二者必有其一，`:642`），再调用 `__v4l2_async_nf_register`（`:600`）：校验等待清单每个 match（`:607-611`）→`v4l2_async_nf_try_all_subdevs`（`:613`）尝试配对已注册子设备→`v4l2_async_nf_try_complete`（`:617`）→加入全局 `notifier_list`（`:621-622`）→失败则 `v4l2_async_nf_unbind_all_subdevs` 回滚（`:628-632`）。
  - 完成条件：`v4l2_async_nf_can_complete`（`:257-274`）要求 `waiting_list` 为空并递归检查所有子 notifier；`v4l2_async_nf_try_complete`（`:281-311`）沿 `parent` 找到根，根必须有 `v4l2_dev`，都就绪才 `v4l2_async_nf_call_complete`（`:308-310`）——**complete 只对 root notifier 触发**。
  - 子设备晚到时的匹配循环（`:840-850`）：`v4l2_async_find_match`→`v4l2_async_match_notify`→再次 `v4l2_async_nf_try_complete`。
  - **`-EPROBE_DEFER` 的实际落点**：async core 本身不返回该错误码（只在 `v4l2-common.c:793` 一处与时钟查找相关，和 notifier 无关）；延后契约写在文档里（`Documentation/driver-api/media/v4l2-subdev.rst:189-194`）：子设备驱动自己 probe 时若依赖不满足，可以返回 `-EPROBE_DEFER`，满足后才调用 `v4l2_async_register_subdev`。桥接驱动一侧的"等待"是靠 `waiting_list` 非空使 complete 暂不触发，不是返回错误码。
- **槽位**：`struct v4l2_async_notifier_operations`（`include/media/v4l2-async.h:95-104`）：
  ```c
  struct v4l2_async_notifier_operations {
      int (*bound)(struct v4l2_async_notifier *notifier,
                   struct v4l2_subdev *subdev,
                   struct v4l2_async_connection *asc);
      int (*complete)(struct v4l2_async_notifier *notifier);
      void (*unbind)(struct v4l2_async_notifier *notifier,
                     struct v4l2_subdev *subdev,
                     struct v4l2_async_connection *asc);
      void (*destroy)(struct v4l2_async_connection *asc);
  };
  ```
  （`destroy` 是 7.0 新增成员）注释（`:89-93`）："complete callback is only executed for the root notifier"。
- **不变式**：注册顺序是"子设备先完成全部初始化（含 runtime PM）→`v4l2_async_register_subdev`"，再是"桥接 `v4l2_async_nf_register`→之后才有 bound/complete"（`v4l2-subdev.rst:194-203`）；complete 只在整棵 notifier 树清空后触发一次；失败回滚统一在 core 做。
- **强制手段**：WARN_ON（`:642`）；ops 的类型签名；文档约束，未发现专门静态检查。
- **典型实现者**：`drivers/media/platform/renesas/rcar-vin/rcar-core.c:316-318`（ops 表）加 `:460`（注册）；`drivers/media/platform/qcom/camss/camss.c:5051`；`drivers/media/platform/nxp/imx8-isi/imx8-isi-core.c:204`；子设备侧 `drivers/media/i2c/imx219.c:1281`（`v4l2_async_register_subdev_sensor`）。
- **复现计数**：`v4l2_async_nf_register(` 69 次/67 文件（范围 `drivers/media drivers/staging/media`）；抽查 `rcar-core.c:460`、`camss.c:5051`、`imx8-isi-core.c:204` 均为真实调用。
- **7.0 现状**：命名统一为 `v4l2_async_nf_*` 和 `v4l2_async_connection`（旧的 `v4l2_async_subdev`、`v4l2_async_notifier_register` 本次未验证是否完全消失，仅确认新名存在）。
- **业务类比（猜想）**：多服务启动依赖就绪——声明依赖清单，各服务独立初始化、各自决定"现在不就绪就稍后重试"，全部就绪才触发一次"系统启动完成"事件。正对应微服务编排里的"健康检查依赖图 + 延迟就绪"。
- **与其它形状的关系**：和 11.11（mc 图）是媒体子系统"先异步装配依赖、再按图校验启动"的前后两阶段。
- **置信度**：高；EPROBE_DEFER 的归属（属于通用驱动模型而非 v4l2 core）已专门核对，属于"种子部分证实/需澄清"的典型例子。

### 11.13 ALSA PCM `action_ops` 四段式批量事务 + 回滚（linked-stream-four-phase-action）

- **本质**：对一组被 `SNDRV_PCM_IOCTL_LINK` 链接的流做批量状态迁移：pre（纯校验，不碰硬件）→do（唯一硬件副作用，如 trigger）→undo（do 失败时对已执行者回滚，可选）→post（全部成功后提交状态）。
- **内核里解决的问题**：多个 substream 链接后必须同时启停（例如全双工录放同步启动），任何一个失败都不能留下半启动状态，需要统一的"先校验、全部做、失败回滚已做的、成功才提交"流程。
- **精确定义**（任务里点名核对的重点）：`struct action_ops`（`sound/core/pcm_native.c:1230-1239`）：
  ```c
  struct action_ops {
      int (*pre_action)(struct snd_pcm_substream *substream, snd_pcm_state_t state);
      int (*do_action)(struct snd_pcm_substream *substream, snd_pcm_state_t state);
      void (*undo_action)(struct snd_pcm_substream *substream, snd_pcm_state_t state);
      void (*post_action)(struct snd_pcm_substream *substream, snd_pcm_state_t state);
  };
  ```
  确与任务假设一致，字段名正是 `pre_action/do_action/undo_action/post_action`；但 **undo_action 和 post_action 返回 void，只有 pre/do 返回 int**；且调用处都先判断 `undo_action` 是否为 NULL——它是可选的。
- **骨架**：
  - `snd_pcm_action_group`（`:1246-1301`）三遍遍历链接组：遍历一执行全部 `pre_action`，任一失败直接解锁退出（不调 undo，因为还没执行任何 do，`:1255-1268`）；遍历二执行 `do_action`，某成员失败且 `undo_action` 非空时，从组头回滚到该失败成员之前的所有成员（`:1269-1282`，注意**不回滚失败者本身**）；遍历三对全组成功者调 `post_action`（`:1283-1285`）。
  - `snd_pcm_action_single`（`:1306-1321`，无链接时）：`do_action` 失败时**对自己**调用 `undo_action`——这与 group 版的语义不同，是需要特别注意的差异点。
  - 三个入口变体：`snd_pcm_action`（调用方已持锁，`:1387`）、`snd_pcm_action_lock_irq`（`:1406-1412`）、`snd_pcm_action_nonatomic`（读 `snd_pcm_link_rwsem`，`:1416-1433`）。
- **action_ops 实例**（槽位）：`start`（`:1490`，全四段）、`stop`（`:1554`，无 undo）、`pause`（`:1670`，全四段）、`suspend`（`:1739`，无 undo）、`resume`（`:1845`，全四段）、`reset`（`:1934`，无 undo）、`prepare`（`:1984`，无 undo）、`drain_init`（`:2092`，无 undo）。例：
  ```c
  // sound/core/pcm_native.c:1490-1495
  static const struct action_ops snd_pcm_action_start = {
      .pre_action = snd_pcm_pre_start,
      .do_action = snd_pcm_do_start,
      .undo_action = snd_pcm_undo_start,
      .post_action = snd_pcm_post_start
  };
  ```
  以 start 为例的职责划分：`snd_pcm_pre_start`（`:1438`）只校验状态，不碰硬件；`snd_pcm_do_start`（`:1451`）调用 `substream->ops->trigger(..., START)`，是唯一硬件副作用；`snd_pcm_undo_start`（`:1463`）调 `trigger(..., STOP)` 回滚；`snd_pcm_post_start`（`:1472`）提交状态并打时间戳。
- **不变式**：pre 只校验不动硬件，do 才执行硬件 trigger，状态在 post 才提交；锁顺序是先本流锁再用 `mutex_lock_nested`/`spin_lock_nested` 带 depth 取其它成员锁（`:1257-1263`），lockdep 能区分嵌套层级；stop/suspend/reset/prepare/drain 没有 undo，说明这些操作被设计成"不可回滚的收尾类"；注释（`:1243`）明确"the stream state might be changed also on failure"，即失败路径的状态一致性不是 100% 保证。
- **强制手段**：`const struct action_ops` 静态表 + 固定函数签名（编译期）；lockdep（`mutex_lock_nested`）；pre/do 未判空会运行时崩溃——这不是编译期强制。
- **典型实现者**：`sound/core/pcm_native.c` 内自身的 8 个实例（上表）；ASoC 侧有同构的独立实现——`soc_pcm_trigger`（`sound/soc/soc-pcm.c:1198-1272`）用二维函数表 `trigger[order][TRIGGER_MAX]`（`:1185-1196`），START 失败时把 cmd 映射为对应 STOP 并**逆序**执行回滚（`for (i = TRIGGER_MAX; i > 0; i--)`）。
- **复现计数**：`struct action_ops` 仅在 `sound/core/pcm_native.c` 一个文件出现（14 处，含注释），**是实现技巧而非跨子系统形状**；但其"分阶段+逆序回滚"的设计思路在 ASoC trigger 回滚、11.14 DAPM 的上下电相位表里重复出现，可作为同一更抽象形状（"批量原子迁移+回滚"）的跨子系统证据。
- **7.0 现状**：结构稳定；`kcalloc` 配合 `__free(kfree)`（`:382`，不动点求解函数内）说明部分代码已用上 `cleanup.h` 的作用域释放宏。
- **业务类比（猜想）**：对一组关联资源做"全体预检→全体执行→失败部分回滚→全体确认"的批量事务，直接对应多账户/多步骤的批量转账或批量审批，并能精确回答"回滚谁、回滚到哪"（只回滚失败者之前的，不回滚失败者本身）。
- **与其它形状的关系**：是 11.1（DRM atomic 事务）在音频子系统的平行结构，但粒度更小（四段式回调而非完整状态对象复制）；和 11.14 DAPM 的上下电顺序共享"按相位分阶段执行"的思路。
- **置信度**：高，定义和实现逐字核对。

### 11.14 ASoC DAPM 声明式连线图 + 类型相位表（declarative-audio-graph-phased-power-sequence）

- **本质**：用一张纯数据的"部件（widget）+连线（route）"表描述音频通路；core 遍历图判断每个 widget 是否需要上电（既能连到输入端点又能连到输出端点），再按"widget 类型→相位号"的静态表排序，批量上下电。驱动只描述硬件拓扑，不写任何电源状态机。
- **内核里解决的问题**：音频编解码器内部有几十个可独立开关的模块（mixer、PGA、ADC/DAC、供电），哪些该通电取决于当前播放/录音路径是否经过它们；人工为每种路径组合写开关逻辑不可维护，需要声明式图 + 统一电源判定算法。
- **精确定义**：
  - `struct snd_soc_dapm_route`（`include/sound/soc-dapm.h:473-483`）：
    ```c
    struct snd_soc_dapm_route {
        const char *sink;
        const char *control;
        const char *source;
        int (*connected)(struct snd_soc_dapm_widget *source,
                         struct snd_soc_dapm_widget *sink);
        struct snd_soc_dobj dobj;
    };
    ```
    字段顺序 `{sink, control, source}` 与任务假设一致；另有一个可选的 `connected` 回调，目前只在 source 是 supply 时生效。
  - `enum snd_soc_dapm_type`（`include/sound/soc-dapm.h:423-465`）共 37 个类型加哨兵 `SND_SOC_DAPM_TYPE_COUNT`。
- **骨架**：
  - 类型到电源判定函数的映射在 `snd_soc_dapm_new_control_unlocked`（`sound/soc/soc-dapm.c:3806-3872`）：`mic/input` 等输入端点和 `spk/hp/output` 等输出端点用 `dapm_generic_check_power`；`vmid/siggen/sink` 等恒开用 `dapm_always_on_check_power`；`supply/regulator_supply/pinctrl/clock_supply/kcontrol` 等供电类用 `dapm_supply_check_power` 且 `is_supply=1`；mux/mixer/adc/dac/pga 等通路类也用 `dapm_generic_check_power`（**7.0 里 adc/dac 没有专用判定函数，与旧版内核不同**）。
  - `dapm_generic_check_power`（`:1737-1746`）：`既能向上走到输入端点又能向下走到输出端点才上电`；`dapm_supply_check_power`（`:1749-1768`）：只要有一个 sink 需要供电就返回 1；`dapm_always_on_check_power`（`:1770-1773`）：直接返回 `w->connected`。
  - 图遍历 `dapm_is_connected_ep`（`:1487-1539`）递归：到达端点即终止，跳过 supply 路径（`:1521-1522`），用 `path->walking` 防环，结果缓存到 `widget->endpoints[dir]`。
  - **上下电顺序数组**（逐字，任务点名要核对）：
    `dapm_up_seq[]`（`sound/soc/soc-dapm.c:73-113`）和 `dapm_down_seq[]`（`:115-154`）是按 `enum snd_soc_dapm_type` 下标的 `static int` 数组，值是"相位号"（数值越小越先执行），**不是类型本身的列举**。上电大致顺序：pre(1)→供电/pinctrl/clock(2)→supply/dai_link(3)→micbias/vmid(4)→dai/aif(5)→mic/input/output(6)→mux/demux(7)→dac(8)→mixer/switch(9)→pga 等(10)→adc(11)→out_drv/hp/line/sink(12)→spk(13)→kcontrol(14)→post(15)。下电大致镜像但不完全对称（如 `adc` 在下电里排第 3，比 `spk` 的第 4 还早，注释"Power down widgets first; try to avoid amplifying pops" 于 `:2359`）。
  - 两数组长度用 `BUILD_BUG_ON(ARRAY_SIZE(dapm_up_seq) != SND_SOC_DAPM_TYPE_COUNT)`（`sound/soc/soc-dapm.c:1781-1782`）与枚举同步强制在编译期检查；漏填某类型（默认值 0）会在运行时触发 `WARN_ONCE`（`:1789-1790`）。
  - `dapm_power_widgets`（`:2252-2386`）流程：reset→对 dirty widget 算 up/down 链表→推导每个 context 的目标 bias level→先跑 card 级 bias 前置序列→触发 `WILL_PMD`/`WILL_PMU` 事件→`dapm_seq_run(down_list)`→`dapm_widget_update`→`dapm_seq_run(up_list)`→bias 后置序列。
  - route 加入 `snd_soc_dapm_add_routes`（`:3272-3288`）→`snd_soc_dapm_add_route`（`:3100-3195`）按**名字字符串**在 card 全部 widget 里 `strcmp` 查找 sink/source，找不到返回 `-ENODEV` 但只记录最后一个错误、继续处理其它 route（`:3279-3281`，运行时才能发现的拼写错误）。
- **一个真实 route 表例子**（`sound/soc/codecs/wm8731.c:200-226`，节选）：
  ```c
  static const struct snd_soc_dapm_route wm8731_intercon[] = {
      {"DAC", NULL, "OSC", wm8731_check_osc},
      {"DAC", NULL, "ACTIVE"},
      {"Output Mixer", "Line Bypass Switch", "Line Input"},
      {"Output Mixer", "HiFi Playback Switch", "DAC"},
      {"RHPOUT", NULL, "Output Mixer"},
      {"Input Mux", "Line In", "Line Input"},
      {"ADC", NULL, "Input Mux"},
      {"Line Input", NULL, "LLINEIN"},
      {"Mic Bias", NULL, "MICIN"},
  };
  ```
  配套 widget 声明在 `:171-189`（`SND_SOC_DAPM_SUPPLY/MIXER/DAC/OUTPUT/ADC/MUX/PGA/MICBIAS/INPUT` 等宏）；`{"DAC", NULL, "OSC", wm8731_check_osc}` 里的 `connected` 回调决定 OSC 是否作为 DAC 的供电；第二项非 NULL 时表示该连线由同名 kcontrol 的开关控制。
- **不变式**：先建 widget（`snd_soc_dapm_new_controls`）后连线（`snd_soc_dapm_add_routes`），证据见 `soc-core.c:1634,1678`（component 级）和 `:2203,2258`（card 级）；新增 widget 类型必须在枚举、两个相位数组、`new_control` 的 switch 里同时落地，否则编译期或运行期会报错；供电类 widget 不参与"通路连通"计算；route 引用的是字符串名字，无法编译期检查。
- **强制手段**：`BUILD_BUG_ON` 保证相位表与枚举同步；`WARN_ONCE` 捕获漏填的相位；`dev_err` 报告找不到的 widget 名字；`snd_soc_dapm_mutex_assert_held`。
- **典型实现者**：`sound/soc/codecs/wm8731.c:171-226,550-561`；`sound/soc/intel/boards/bytcr_rt5640.c:352-377`（route 数组）。
- **复现计数**：route 数组声明（`struct snd_soc_dapm_route xxx[]`）在 `sound/soc` 下 708 处/505 文件，其中 `sound/soc/codecs` 418 处/323 文件（该目录共 446 个 `.c` 文件，覆盖率极高）；widget 数组声明 656 处。抽查 `wm8731.c:200`、`bytcr_rt5640.c:352,361,366,371,377` 均为真实声明。
- **7.0 现状**：新增 buffer/scheduler/effect/src/asrc/encoder/decoder 等 DSP/固件类类型；`micbias` 被标注 DEPRECATED（`include/sound/soc-dapm.h:434` 一带）；注释"make this per codec in the future"（`:73`）说明相位表至今仍是全局共享、尚未按 codec 拆分。
- **业务类比（猜想）**：声明式依赖图 + 按类型阶段排序执行，正对应"规则表"和"按 key 选择实现的注册表"两处空白——widget 类型就是"key"，相位表就是"规则表"；也适合资源开通/回收编排（上电=开通，下电=逆序回收，且回收顺序刻意避开副作用，如"先关 ADC 再关喇叭减少爆音"）。
- **与其它形状的关系**：和 11.13（action_ops）共享"分阶段+可回滚"的设计哲学，粒度更大（整图批量，而非单组链接流）。
- **置信度**：高，定义逐字核对。

## 种子假设核对

| 种子 | 结论 | 证据 | 说明 |
|---|---|---|---|
| 1. atomic 流程 duplicate→check（可失败无副作用）→commit（不可失败）→swap→destroy | 部分证实 | `drm_atomic.c:1647-1740`；`include/drm/drm_mode_config.h:240-266`；`drm_atomic_helper.c:2278-2284` | check 确实"不得碰 state 跟踪结构之外的硬件"，但没有一句直接写"无副作用"；commit 实际是"可以失败但错误码封闭"，不是绝对不能失败 |
| 2. 两层 vtable `_funcs`/`_helper_funcs`，helper 可选可部分用 | 证实 | `include/drm/drm_crtc.h:413` 对 `drm_modeset_helper_vtables.h:61`；`drm_atomic_helper.c:60-68` | 见 11.2 |
| 3. `drm_modeset_lock_all_ctx` + EDEADLK 回退重试，BEGIN/END 宏封装 | 证实 | `drm_modeset_lock.c:292-366,451-488`；`include/drm/drm_modeset_lock.h:175-211` | 见 11.3 |
| 4. bridge 链 encoder→bridge→…→connector，pre_enable 逆序/enable 正序，总线格式逆向协商 | 证实 | `drm_bridge.c:499-570,770-1003,1033-1154` | 见 11.5；connector 侧挂接（`DRM_BRIDGE_ATTACH_NO_CONNECTOR`）未深入验证 |
| 5. `drmm_` 托管资源绑定 drm_device 而非 struct device | 证实 | `drm_managed.c:21-163`；`drm_drv.c:817-914` | 见 11.8 |
| 6. ioctl 分发表加声明式权限，`DRM_IOCTL_DEF`；v4l2 `v4l2_ioctls[]` | 证实 | `drm_ioctl.c:599-629,632`；`v4l2-ioctl.c:2850-2916` | 见 11.7，两者标志语义不同（DRM 是权限位，V4L2 是行为元数据） |
| 7. 聚合装配：v4l2-async notifier，bound/complete/unbind；全部就绪才注册成功，否则 -EPROBE_DEFER | 部分证实 | `v4l2-async.c:257-311,600-647`；`v4l2-subdev.rst:189-203` | complete/bound/unbind 机制证实；但 `-EPROBE_DEFER` 不是 async core 返回的，是子设备驱动自己在 probe 时决定返回，core 侧只是"等待列表不空就不触发 complete" |
| 8. media controller 图，entity/pad/link，`media_create_pad_link`，`link_validate` | 证实 | `mc-entity.c:771-913,1132-1194` | 见 11.11 |
| 9. v4l2 controls 声明式（`v4l2_ctrl_new_std`），ops 含 try_ctrl/s_ctrl/g_volatile_ctrl，cluster 原子设置，范围校验在 core | 证实 | `drivers/media/v4l2-core/v4l2-ctrls-core.c:2278-2297,1362-1462,2596-2641`；`include/media/v4l2-ctrls.h:124-128` | 范围校验在 `std_validate_elem`（`:1362-1431`）；cluster 提交在 `try_or_set_cluster`（`:2596-2641`），只对 master 调用一次 `try_ctrl` |
| 10. vb2 缓冲区状态机加 `vb2_ops`，固定调用顺序契约 | 证实 | `include/media/videobuf2-core.h:427-446`；`drivers/media/common/videobuf2/videobuf2-core.c:1769-1823,2190-2221` | 顺序大致为 queue_setup→buf_init→[buf_prepare]→buf_queue（可能早于 start）→prepare_streaming→start_streaming→…→stop_streaming→unprepare_streaming；驱动必须归还全部缓冲区，core 用 WARN_ON 和强制回收兜底；7.0 没有 `wait_prepare/wait_finish`，用 `q->lock` 取代 |
| 11. ALSA PCM 状态机加 `action_ops` 四段式 pre/do/undo/post，对关联流执行 | 证实，字段名细节需注意 | `sound/core/pcm_native.c:1228-1321` | 见 11.13；undo/post 返回 void，undo 可选 |
| 12. `snd_pcm_hw_refine`/`snd_pcm_hw_rule_add` 约束传播求解 | 证实 | `sound/core/pcm_native.c:361-476,551-579`；`sound/core/pcm_lib.c:1165-1213` | 不动点迭代用 `rstamps/vstamps` 脏位驱动，`retry:` 标号循环直到无变化；依赖数组最多 4 个加哨兵 -1 |
| 13. ASoC DAPM widget 图加 `snd_soc_dapm_route[]` 声明式连线，引擎算连通性+固定顺序表 `dapm_up_seq[]`/`dapm_down_seq[]` 上下电 | 证实 | `sound/soc/soc-dapm.c:73-154,1737-1806,2252-2386` | 见 11.14；但种子里暗示 adc/dac 有专用判定函数，7.0 已证伪，见下一行 |
| （附）adc/dac 有专用 check_power 函数 | 证伪（7.0） | `sound/soc/soc-dapm.c:3841-3859` | 7.0 里 adc/dac 和 pga 等共用 `dapm_generic_check_power`，没有 `dapm_adc_check_power`/`dapm_dac_check_power` |
| 14. kcontrol 声明宏 `SOC_SINGLE_TLV` 等 | 证实 | `include/sound/soc.h:71-78`；`include/sound/soc-dapm.h:336-353` | `SOC_SINGLE_TLV` 展开成固定 info/get/put + `private_value` 打包；DAPM 版 `SOC_DAPM_SINGLE`/`SOC_DAPM_ENUM` 换成 DAPM 专用 get/put，写入时触发重算电源 |
| 15. `snd_device` 分级注册/注销，disconnect 与 free 两段 | 证实 | `include/sound/core.h:38-65`；`sound/core/device.c:29-239` | 类型枚举定注册顺序，`CONTROL` 必须最后；free 分两轮，`CONTROL` 和 `LOWLEVEL` 被推迟到第二轮 |
| 16. dma_fence 跨驱动"完成承诺"，只能 signal 一次，可挂回调 | 证实 | `drivers/dma-buf/dma-fence.c:362-385,682-709` | 见 11.10 |
| 17. drm_sched job→entity→scheduler→fence，`drm_sched_backend_ops`，超时与重新提交 | 部分证实 | `include/drm/gpu_scheduler.h:412-536`；`sched_main.c:537-579,737-771` | 回调表和超时流程证实；但"重新提交"的通用函数 `drm_sched_resubmit_jobs` 在 7.0 已标注 **deprecated**，推荐改用 `drm_sched_for_each_pending_job()` 自行实现，这是种子假设没预期到的变化 |
| 18. GEM 句柄：每打开文件一张 IDR 表 | 证实 | `include/drm/drm_file.h:315-318`；`drivers/gpu/drm/drm_gem.c:479-537,552-560` | 两阶段占位（先插 NULL 再 `idr_replace`）避免半初始化对象被 `idr_find` 到；句柄号从 1 开始 |
| 19. 驱动特性位门控 `driver_features` 加 `drm_core_check_feature` | 证实 | `include/drm/drm_drv.h:55-124,529-551`；`drivers/gpu/drm/drm_drv.c:724-728` | 实际判定取驱动静态声明和设备运行时字段的交集（两层位图） |
| 20. connector 探测双路径：热插拔事件驱动加周期轮询兜底 | 未核对 | — | 本次四个子代理均未分配到 `drm_probe_helper.c` 的详细读取任务，仅在 EDEADLK 计数里扫到该文件名，内容未验证，记为"未找到证据" |
| 21. `drm_property` 声明式（range/enum/bitmask/blob），core 校验后写入 atomic state | 证实，一处未找到 | `drm_property.c:97-390,944-1008`；`drm_atomic_uapi.c:1170-1290` | blob 属性没有专用声明函数（`drm_property_create_blob` 创建的是 blob 对象不是属性），其余类型都有专用声明函数并被 core 统一校验 |

## 种子之外的发现

1. **`drm_private_obj`/`drm_private_state`**：驱动自己的全局共享状态（如 bridge 状态）可以挂进同一套 duplicate/swap/destroy 事务（`drm_atomic.c:882,959,1006`；`drm_bridge.c:540-552`），对应业务里"共享资源额度也要参与同一个事务"的需求，是 11.1 的自然扩展。
2. **`drm_crtc_commit` 完成量 + async 快速通道**：`state->async_update` 时跳过 `setup_commit`/`swap_state`，只做轻量提交（`drm_atomic_helper.c:2251-2260`），对应"大多数更新走标准事务，少数高频更新走快速路径"的分级处理。
3. **ASoC 卡绑定的"最后一步才发布"**：`snd_soc_bind_card`（`sound/soc/soc-core.c:2163-2322`）严格按"probe 组件→建 widget→建 controls→连线→建 DAI widget→注册声卡→最后才置 `instantiated=1`"的顺序，失败统一走 `soc_cleanup_card_resources`，是"不可回滚副作用放最后"这条仓库风格在内核里的清晰例证。
4. **ASoC `soc_pcm_trigger` 的二维表+逆序回滚**：与 11.13 的 `action_ops` 相互独立地实现了同样的"分阶段+失败逆序回滚"思路，强化了这是一个可迁移的通用模式而非孤立实现技巧。
5. **todo.rst 里的"收敛任务"元数据格式**：每条待办都带 `Level:` 和 `Contact:` 字段（如 bridge 引用计数化任务），这种"标注工作量级别和负责人的收敛清单"本身是一种可迁移的技术债管理形状。
6. **vb2 跨子系统复用**：`.start_streaming =`、`.buf_queue =` 等不只在 `drivers/media` 下出现，`drivers/input/touchscreen/sur40.c`、`drivers/usb/gadget/function/uvc_queue.c` 也直接复用 vb2，是"缓冲区状态机契约"跨子系统复现的独立证据。

## 本分区特别问题的回答

**1. atomic check/commit 分离的规则原文**：
- check 不得碰 state 跟踪结构之外的硬件（`include/drm/drm_modeset_helper_vtables.h:1303-1306`："The driver is not allowed to change anything outside of the drm_atomic_state update tracking structure"）。
- commit 的错误码被文档明确封闭，不许 `-EINVAL`（应在 check 截获）和 `-EDEADLK`（不许在 commit 里再取锁）：`include/drm/drm_mode_config.h:263-266`。
- `drm_atomic_helper_commit`（`drivers/gpu/drm/drm_atomic_helper.c:2278-2282`）的注释直接写"This is the point of no return — everything below never fails except when the hw goes bonghits"，正对应"commit 之后不可失败"的实践约定。
- `Documentation/gpu/drm-kms.rst:239-241` 把这条规则和 TEST_ONLY 显式关联。

**2. `drm_atomic_helper_commit_tail` 的阶段序列**：按源码顺序（`drm_atomic_helper.c:1983-2000`）：`commit_modeset_disables`→`commit_planes(dev, state, 0)`→`commit_modeset_enables`→`fake_vblank`→`commit_hw_done`→`wait_for_vblanks`→`cleanup_planes`；另有 `_rpm` 变体顺序不同（见 11.4）。状态对象的 duplicate/destroy 钩子位于各对象的 `_funcs` 表（`drm_crtc.h:660,670` 等），默认实现在 `drm_atomic_state_helper.c`。

**3. ALSA PCM `action_ops` 四段式精确定义**：字段名确是 `pre_action/do_action/undo_action/post_action`（`sound/core/pcm_native.c:1230-1239`），但 undo/post 返回 void 且 undo 可选。start/stop/pause/suspend/resume/prepare/reset/drain 各自对应一个 `static const struct action_ops` 实例（详见 11.13 表格），其中 stop/suspend/reset/prepare/drain 没有 undo_action，说明这些操作被设计为不可回滚的收尾类操作。

**4. DAPM 上下电顺序表内容、route 表示例、widget 类型与电源判定函数对应**：见 11.14 的完整 `dapm_up_seq[]`/`dapm_down_seq[]` 逐字内容、wm8731 的 route 表摘录，以及"输入/输出端点用 generic、恒开类用 always_on、供电类用 supply_check"的映射表。

**5. `Documentation/gpu/todo.rst` 里"收敛到唯一写法"的条目**：
- `todo.rst:44-58`"Convert existing KMS drivers to atomic modesetting"——全部转 atomic。
- `todo.rst:82-98`"Improve plane atomic_check helpers"——去掉驱动里重复的 `plane_state->fb`/`crtc` 检查。
- `todo.rst:104-116`"Convert early atomic drivers to async commit helpers"——把 `legacy_cursor_update` hack 换成标准 `atomic_async_check/commit`。
- `todo.rst:325-335`"Remove load/unload callbacks"——全部迁移完后直接删除旧回调。
- `todo.rst:354-372`"Consolidate custom driver modeset properties"——驱动私有属性收敛到 core 统一定义。
- `todo.rst:493-518` bridge 引用计数化——把不取引用的 `of_drm_find_bridge()` 全部换成取引用的版本后删除旧函数。
这些条目的共同模式是："旧写法已标 deprecated→新写法已有 helper→剩余工作是迁移驱动→最终删除旧 API"，每条还带 `Level:`/`Contact:` 元数据，是可借鉴的技术债收敛清单格式。

## 本分区最值得产品化的 3 个形状及理由

1. **11.1 DRM atomic 状态事务（状态复制→无副作用校验→错误码封闭的提交→批量切换→销毁，外加 TEST_ONLY 试探）**。这是本分区证据最密、最具同构性的形状：五要素（信号/骨架/槽位/不变式/强制）全部有明确的代码和文档支撑，且直接对应业务系统里"预检+提交"的通用需求，还天然回答了仓库现有三个形状未覆盖的"不可回滚副作用放提交之后"这一原则。可迁移性极高（审批、订单、批量配置变更的预检和两阶段提交）。

2. **11.14 ASoC DAPM 声明式连线图 + 类型相位表**。这是"规则表"和"按 key 选择实现的注册表"两处仓库空白的最佳样本：widget 类型是 key，相位数组是规则表，`BUILD_BUG_ON` 把"规则表必须覆盖所有 key"做成编译期强制，这种"用数组下标代替枚举 switch、再用 `BUILD_BUG_ON` 保证同步"的技巧本身就值得产品化为一个通用子模式。复现计数（708 处声明/505 文件）也是全场最强的跨驱动复现证据之一。

3. **11.9 drm_sched 任务流水线 + 超时重试，配合 11.10 dma_fence/dma_resv**。这一对形状直接填补"对象生命周期"和"补偿回滚"两处空白：任务提交→排队→执行→超时检测→失败恢复的完整生命周期由 core 持有，驱动只填 4-5 个回调；`dma_fence` 提供了跨越两个独立项目（`drivers/gpu/drm` 和 `drivers/accel`）复用的"一次性完成通知"原语，且 `drm_sched_resubmit_jobs` 被标记弃用、要求驱动自己实现更安全的恢复逻辑，这个"核心收紧契约、把定制恢复逻辑还给调用方"的演进方向本身对业务系统的"异步任务编排"框架设计也有参考价值。
