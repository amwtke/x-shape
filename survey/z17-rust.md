# Zone 17：Rust for Linux

> 范围：`rust/kernel/`、`rust/macros/`、`rust/pin-init/`、`rust/helpers/`、`rust/bindings/`；实现者 `samples/rust/`、`drivers/net/phy/ax88796b_rust.rs`、`drivers/block/rnull/`、`drivers/cpufreq/rcpufreq_dt.rs`、`drivers/gpu/nova-core/`、`drivers/android/binder/`；文档 `Documentation/rust/`；顶层 `Makefile`、`scripts/Makefile.warn`、`.rustfmt.toml`、`.clippy.toml`、`lib/Kconfig.debug`、`init/Kconfig`。
>
> 实际读过的核心文件（均在 `linux-7.0/` 下）：`rust/kernel/{driver,platform,device,device_id,devres,revocable,error,types,io,uaccess,transmute,workqueue,miscdevice,regulator,clk,build_assert,static_assert,prelude,lib}.rs`、`rust/kernel/sync/{aref,lock,locked_by}.rs`、`sync/lock/mutex.rs`、`sync.rs`（片段）、`sync/arc.rs`（片段）、`alloc/kbox.rs`、`alloc.rs`、`list/arc.rs`、`list.rs`、`mm/virt.rs`、`time/hrtimer.rs`、`num/bounded.rs`、`block/mq/{operations,gen_disk}.rs`、`net/phy.rs`、`irq/request.rs`、`of.rs`、`pci.rs`（片段）、`rust/macros/{lib,vtable,module}.rs`、`rust/pin-init/src/lib.rs`、`rust/pin-init/internal/src/init.rs`、`rust/build_error.rs`；`samples/rust/{rust_driver_platform,rust_driver_pci,rust_misc_device}.rs`、`drivers/net/phy/ax88796b_rust.rs`、`drivers/block/rnull/rnull.rs`、`drivers/cpufreq/rcpufreq_dt.rs`、`drivers/gpu/nova-core/{driver,bitfield,regs,regs/macros}.rs`；`Documentation/rust/{index,general-information,coding-guidelines,testing,arch-support}.rst`。
>
> 方法说明：本机 `rg` 只是 shell 函数，脚本里不可用，所有计数用 `grep -cE` + `find ... -name '*.rs'` 得到文件清单后 `xargs cat` 汇总。「违例在哪个阶段被拒」一栏里，凡是来自 `compile_fail` 文档示例、`build_assert!`、宏的 `compile_error` 路径或 Makefile lint 清单的，都有证据；凡是依据 Rust 语言语义推断（如「借用检查器会拒绝」）的，在表里标「推断」。本次没有构建或运行任何东西。

## 概览表

| # | 形状实例 | 一句话本质 | 最强证据 | 复现计数 | 置信度 |
|---|---|---|---|---|---|
| 17.1 | vtable 槽位 trait（`#[vtable]` + `HAS_*`） | C 的 ops 表变成 trait；没实现的可选方法由生成的常量决定该槽位为 `None` | `rust/macros/vtable.rs:20-96`、`rust/kernel/miscdevice.rs:113-193,380-424` | `#[vtable]` 行 39 / 17 个文件；7 个子系统 trait（misc、phy、blk-mq、cpufreq、opp、configfs、drm） | 高 |
| 17.2 | 驱动注册即 RAII（`Registration<T>` + `module_*_driver!`） | 注册对象 = 一个值，drop 即注销；总线只需实现 `RegistrationOps` 一个 trait | `rust/kernel/driver.rs:142,171,238-245,251` | `module_*driver!` 共 29 行 / 21 个文件；总线：platform、pci、auxiliary、i2c、usb、phy | 高 |
| 17.3 | 设备上下文类型状态（`Device<Core/Bound/Normal>`） | 「只能在 probe 里调」「设备必须已绑定」变成引用的类型参数 | `rust/kernel/device.rs:541-602`、`rust/kernel/pci.rs:448-457`、`rust/kernel/irq/request.rs:39` | `Device<Core>`/`Device<Bound>` 共 104 行 / 31 个文件 | 高 |
| 17.4 | 编译期 ID 表（`IdArray` + `*_device_table!`） | ID 表和每行的驱动私有信息在 const 求值里一起造出，类型与 `probe` 的 `IdInfo` 绑定 | `rust/kernel/device_id.rs:26-175`、`rust/kernel/of.rs:55-65`、`rust/kernel/platform.rs:206-225` | `*_device_table!(` 32 行 / 21 个文件 | 高 |
| 17.5 | 锁保护数据（`Lock<T,B>` + `Guard` + `LockedBy`） | 数据放进锁里，只能经 guard 访问；锁类由宏按调用点生成 | `rust/kernel/sync/lock.rs:106,200-204,288-293`、`sync/lock/mutex.rs:12-17`、`sync.rs:140-149`、`sync/locked_by.rs:78-157` | `new_mutex!/new_spinlock!/new_condvar!` 28 行 / 18 个文件 | 高 |
| 17.6 | 就地初始化与失败回滚（`pin_init!` / `#[pin_data]` / `PinnedDrop`） | 把「字段逐个初始化，失败则逆序撤销」交给宏，取代 goto 阶梯 | `rust/pin-init/internal/src/init.rs:332-362,373-410`、`rust/pin-init/src/lib.rs:924,1459` | `pin_init!/try_pin_init!` 99 行 / 52 个文件；`#[pin_data` 92 行 / 54 个文件；`PinnedDrop` 40 行 / 19 个文件 | 高 |
| 17.7 | 引用计数与所有权移交（`ARef`/`Arc`/`ForeignOwnable`） | get/put 成对变成 drop；交给 C 的 `void *` 有且仅有三个出入口 | `rust/kernel/sync/aref.rs:40,68`、`rust/kernel/types.rs:27-98` | `ARef<` 132 行 / 43 个文件；`ForeignOwnable` 81 行 / 14 个文件 | 高 |
| 17.8 | 设备绑定期资源撤销（`Devres<T>` / `Revocable<T>`） | 设备解绑后访问被撤销；持有 `&Device<Bound>` 即证明未撤销，可零开销访问 | `rust/kernel/devres.rs:112,127,226-248`、`rust/kernel/revocable.rs:99-110` | `Devres<`/`Devres::new`/`devres::register` 51 行 / 21 个文件；`try_access`/`.access(` 40 行 / 11 个文件 | 高 |
| 17.9 | 错误通道类型化（`Result<T, Error>` + `to_result`/`from_err_ptr`/`from_result`） | errno 与 ERR_PTR 约定被 `NonZeroI32` 新类型与四个转换函数吞掉 | `rust/kernel/error.rs:101,123-134,395,434,463,509` | `from_err_ptr`/`to_result(` 117 行 / 34 个文件 | 高 |
| 17.10 | 分配必带标志且可失败 | 所有可能分配的 API 把 `Flags` 做成必填参数，返回 `Result` | `rust/kernel/alloc/kbox.rs:25-31,256`、`rust/kernel/alloc.rs:97` | `GFP_KERNEL` 351 行 / 73 个文件；`KBox::new/KVec::` 等 120 行 / 44 个文件 | 高 |
| 17.11 | 用户态边界（`UserSlice` 拆 reader/writer + `FromBytes`/`AsBytes`） | 一次构造一次消费，防 TOCTOU；可安全按字节转换的类型靠 unsafe trait 标记 | `rust/kernel/uaccess.rs:23,147-195,337,531`、`rust/kernel/transmute.rs:38,202` | 样本少：misc 样本、rust_dma、tyr（`AsBytes` 3 处） | 中 |
| 17.12 | 资源与时序的类型状态（`Regulator<Enabled>`、`HrTimerMode`、`VmaNew`、`Io<SIZE>`、`Bounded<T,N>`） | 把「状态/模式/范围」放进类型参数或 const 泛型，非法组合编译期或构建期失败 | `rust/kernel/regulator.rs:39-65,297-359`、`time/hrtimer.rs:539-568`、`mm/virt.rs:204-261`、`io.rs:350,522-531`、`num/bounded.rs:230,370` | `build_assert!/build_error!` 107 行 / 29 个文件；`static_assert!` 27 行 / 8 个文件 | 高 |
| 17.13 | 容器_of 类型安全化（`impl_has_work!` + `WorkItem::run` + `ListArc`） | 把嵌入字段到外层结构的反推写成宏生成的 unsafe trait；`ListArc` 保证同一对象同一 ID 最多在一个链表里 | `rust/kernel/workqueue.rs:458,565-645`、`rust/kernel/list/arc.rs:157,163` | `impl_has_work!`/`impl_has_delayed_work!` 12 行 / 3 个文件；`impl_list_item!/impl_list_arc_safe!` 39 行 / 10 个文件 | 中高 |
| 17.14 | 声明式模块元数据（`module!`） | 模块名、作者、许可证、参数、固件用 key 列表声明；缺必填项、重复、乱序都在宏展开期报错 | `rust/macros/module.rs:204-292`、`rust/macros/lib.rs:60-134` | `module!` 在 misc、rnull 样本直接用；其余经 `module_*_driver!` 间接用 | 高 |
| 17.15 | 寄存器位域声明宏（`register!` + `bitfield!`） | 声明位段与偏移，生成类型化存取器；字段越界在构建期报错 | `drivers/gpu/nova-core/regs/macros.rs:276`、`drivers/gpu/nova-core/bitfield.rs:88,170-190` | 只在 nova-core，`register!(` 48 行（`regs.rs`） | 中（7.0 里是 nova-core 私有，尚未进 kernel crate） |
| 17.16 | 三层 FFI 隔离（bindings → kernel crate → 驱动） | 唯一允许写 unsafe 的层是 `rust/kernel/`，驱动只用安全 API | `Documentation/rust/general-information.rst:70-104`、`rust/kernel/lib.rs:167-168` | 非 binder 驱动 + 样本里没有直接 `kernel::bindings::`；binder 193 行 | 中（靠约定与评审，无编译器强制） |
| 17.17 | lint 与注释契约强制（rustc deny + clippy 清单 + `// SAFETY:`） | 把「unsafe 要写理由」「allow 要用 expect」变成机器可查 | `Makefile:476-501,599-605`、`scripts/Makefile.warn:225`、`Documentation/rust/coding-guidelines.rst:175-190,336-410` | `#[expect(` 33 行 / `#[allow(` 59 行；`// SAFETY:` 在 kernel crate 1805 条 | 高 |

## 形状实例

### 17.1 vtable 槽位 trait（`#[vtable]` + `HAS_*`）

- **本质**：C 里「ops 表里填哪些函数指针，没填的留 NULL」变成「实现一个 trait，没写的方法默认体是 `build_error!`，由宏生成的 `HAS_FOO` 常量决定对应槽位是 `Some` 还是 `None`」。
- **内核里解决的问题**：C 的 ops 表靠评审保证「必填项没漏、可选项为空时核心代码有兜底」；而且 NULL 槽位和「实现了但是空函数」在语义上不同（例如 `compat_ioctl` 为 NULL 时回退到 `compat_ptr_ioctl`）。
- **骨架**（core 持有）：
  - 宏：`rust/macros/vtable.rs:20-52`（对 trait：为每个方法生成 `const HAS_<NAME>: bool = false`，并加一个必须由实现者置位的 `USE_VTABLE_ATTR` 标记，防止实现者忘记写 `#[vtable]`）；`:55-96`（对 impl：为每个被实现的方法生成 `HAS_<NAME> = true`，允许显式覆盖，支持 `#[cfg]` 属性）。
  - 总线侧 glue：`rust/kernel/miscdevice.rs:380-424` 的 `VTABLE` 常量把 `T::HAS_MMAP` 等翻译成 `Some(..)`/`None`；`rust/kernel/net/phy.rs:501-551` 对 phy 做同样的事；`rust/kernel/block/mq/operations.rs:266` 对 `poll` 做同样的事。
  - 默认体：`rust/kernel/miscdevice.rs:129-157` 里可选方法体是 `build_error!(VTABLE_DEFAULT_ERROR)`，`VTABLE_DEFAULT_ERROR` 定义在 `rust/kernel/error.rs:524`。
- **槽位**（贡献者填）：`#[vtable] impl Trait for T { 要实现的方法 }`。真实片段（`samples/rust/rust_misc_device.rs:154-158`）：
  ```rust
  #[vtable]
  impl MiscDevice for RustMiscDevice {
      type Ptr = Pin<KBox<Self>>;

      fn open(_file: &File, misc: &MiscDeviceRegistration<Self>) -> Result<Pin<KBox<Self>>> {
  ```
  只实现了 `open/read_iter/write_iter/ioctl`，所以 `mmap`、`show_fdinfo` 槽位为 `None`。
- **不变式 / 唯一写法规则**：
  - 必须写 `#[vtable]`，否则 `USE_VTABLE_ATTR` 常量没有定义，编译失败（`vtable.rs:23-27` 声明、`:66-68` 定义）。
  - 只能用在 trait 或 impl 上，否则宏报错（`vtable.rs:98-103`）。
  - 默认方法体永远不应被调用；若被调用，`build_error!` 在链接期暴露（见 17.12 的 build_assert 机制）。
  - 必填方法 = trait 里没有默认体的方法；可选方法 = 有默认体的方法。必填由 rustc 的 trait 检查强制。
  - 关联常量也可作槽位：`cpufreq::Driver` 的 `NAME`/`FLAGS`/`BOOST_ENABLED`（`rust/kernel/cpufreq.rs:724-730`），`phy::Driver` 的 `NAME`/`PHY_DEVICE_ID`/`FLAGS`（`ax88796b_rust.rs:42-44`）。
- **强制手段**：rustc（缺必填方法、缺 `#[vtable]`、签名不符均为编译错误）；`build_error!`（默认体被实际调用时构建失败，除非 `CONFIG_RUST_BUILD_ASSERT_ALLOW`，见 `lib/Kconfig.debug:3551`）。
- **典型实现者**：`drivers/net/phy/ax88796b_rust.rs:40-41,104-105,125-126`（三个 phy 驱动，各自只实现部分方法）；`drivers/cpufreq/rcpufreq_dt.rs:52-53`（11 个方法 + 3 个常量 + 1 个关联类型）；`drivers/block/rnull/rnull.rs`（`#[vtable] impl Operations`，不实现 `poll`）。
- **复现计数**：`grep -cE '^\s*#\[vtable\]'` 对 `rust/kernel`+`drivers`+`samples/rust` 得 39 行 / 17 个文件。抽查 3 条：`rust/kernel/miscdevice.rs:113`（trait）、`drivers/net/phy/ax88796b_rust.rs:40`（impl）、`drivers/cpufreq/rcpufreq_dt.rs:49`（`opp::ConfigOps` 的空 impl，用于类型层面的选择）均为真实命中。
- **7.0 现状**：已扩展到 drm（`rust/kernel/drm/driver.rs`）、configfs、opp。`HAS_` 常量仍是机制核心，没有被替代。
- **业务类比**（猜想）：「回调接口里哪些钩子是可选的」做成声明式：Java 里一个接口 + `default` 方法，另配一个注册期自检「哪些钩子被覆盖」写入 capability 位图，引擎据此决定走哪条分支而不是运行期空指针判断。可填「槽位上的权限钩子」空白。
- **与其它形状的关系**：17.2 的 `Registration` 把这个 vtable 装进 C 结构后注册；17.4 的 `IdTable` 是 `platform::Driver` 这个 vtable 的常量槽位之一。
- **置信度**：高。

### 17.2 驱动注册即 RAII（`Registration<T>` + `module_*_driver!`）

- **本质**：C 的 `xxx_register_driver()` / `xxx_unregister_driver()` 成对调用，变成一个 pin 住的值，构造时注册，`PinnedDrop` 时注销；整个 module 的 init/exit 由一个宏生成。
- **内核里解决的问题**：注销遗漏、注销顺序错、init 中途失败的清理。
- **骨架**：
  - `rust/kernel/driver.rs:117`（`DriverLayout`：声明 C driver 结构类型和内嵌 `struct device_driver` 的偏移）；`:142`（`RegistrationOps`：每个总线只需实现 `register`/`unregister`）；`:171`（`Registration<T>`，`#[pin_data(PinnedDrop)]`）；`:238-245`（`PinnedDrop::drop` 调 `T::unregister`）；`:185`（`post_unbind_callback`：`remove()` 和所有 devres 回调结束后才 drop 驱动私有数据）；`:251`（`module_driver!`）。
  - 总线适配器：`rust/kernel/platform.rs:44`（`Adapter<T: Driver>`）、`:95`（`probe_callback`）、`:111`（`remove_callback`，调 `T::unbind`）、`:153`（`module_platform_driver!` 只是转发给 `module_driver!`）。
  - 杂项设备：`rust/kernel/miscdevice.rs:55,105-108`（`MiscDeviceRegistration<T>`，drop 时 `misc_deregister`）。
- **槽位**：`type: <驱动类型>, name, authors, description, license`（`samples/rust/rust_driver_platform.rs:187-193`），加 `probe`（返回 `impl PinInit<Self, Error>`，即驱动私有数据的构造器）和可选 `unbind`。
- **不变式 / 唯一写法规则**：
  - 驱动没有 `remove`：teardown 分两段，需要设备句柄的放 `unbind(&Device<Core>, Pin<&Self>)`，其余放 `Drop`/`PinnedDrop`（`rust/kernel/platform.rs:240`、`:228-239` 注释「Otherwise, release operations … should be performed in `Self::drop`」）。
  - 驱动私有数据由总线抽象持有：`probe` 的返回值被 `set_drvdata` 存入设备（`platform.rs:95-109`），unbind 后由 core 取回并 drop（`driver.rs:185-195`）。
  - 一个 module 恰好一个 `Registration`（`driver.rs` 文档：「creates a kernel module with exactly one `Registration`」）。
- **强制手段**：类型（`unsafe trait RegistrationOps` 契约：先 register 成功才可 unregister）；`Drop` 语义；`unsafe trait DriverLayout` 的 `# Safety` 文档。
- **典型实现者**：`samples/rust/rust_driver_platform.rs`（全文解剖见下）；`samples/rust/rust_driver_pci.rs`（pci）；`drivers/gpu/nova-core/driver.rs:40-103`（pci，含 auxiliary 子注册 `auxiliary::Registration::new`）。
- **复现计数**：`module_platform_driver!|module_pci_driver!|module_auxiliary_driver!|module_i2c_driver!|module_usb_driver!|module_phy_driver!|module_driver!` 29 行 / 21 个文件。抽查：`rust/kernel/platform.rs:153`（定义）、`samples/rust/rust_driver_platform.rs:187`（使用）、`rust/kernel/net/phy.rs:860`（`module_phy_driver!` 定义）均真实。
- **7.0 现状**：与旧版相比，`probe` 的返回类型由 `Result<Pin<KBox<Self>>>` 变为 `impl PinInit<Self, Error>`；`remove` 被 `unbind` 取代；驱动数据的释放挪到 `post_unbind` 钩子（`driver.rs:185`，对应 C 侧 `p_cb.post_unbind_rust`，`driver.rs:214`）。这是 7.0 才有的形态，我没有对照旧版源码，仅依据代码现状陈述。
- **业务类比**（猜想）：服务启动/停止的生命周期对象：构造即注册（到服务发现/调度器），关闭即反注册，且「依赖资源的释放顺序」由字段声明顺序决定。可填「对象生命周期」空白。
- **与其它形状的关系**：依赖 17.6（就地初始化）与 17.3（上下文类型状态）；`unbind` 的 `&Device<Core>` 参数就是 17.3。
- **置信度**：高。

### 17.3 设备上下文类型状态（`Device<Core/Bound/Normal>`）

- **本质**：同一个设备引用类型带一个上下文参数，表达「当前处在哪个回调/作用域里」，从而把「只能在 probe/unbind 里调」「设备此刻必须是已绑定的」这类上下文规则变成方法所在的 `impl` 块。
- **内核里解决的问题**：C 里靠注释、`might_sleep()`、lockdep 与评审保证「这个 API 只能在 probe 里用」「此时设备未被 unbind」。
- **骨架**：`rust/kernel/device.rs:170`（`Device<Ctx: DeviceContext = Normal>`）；`:541`（`trait DeviceContext: private::Sealed`，封闭集合）；`:550/559/570/588`（`Normal/Core/CoreInternal/Bound`）；`:530-535` 文档给出层级 `CoreInternal => Core => Bound => Normal`；`:650-720`（`impl_device_context_deref!` 与 `impl_device_context_into_aref!` 宏生成合法的降级转换）。
- **槽位**：只在 `impl Device<Core> { ... }` 里放仅限回调的方法，例如 `rust/kernel/pci.rs:448-457`（`enable_device_mem`、`set_master`）；`impl Device<Bound>` 里放需要设备已绑定的方法（`rust/kernel/pci/io.rs:288-291` 的 `iomap_region_sized`、`rust/kernel/pci/irq.rs:174`）。`Handler::handle(&self, device: &Device<Bound>)`（`rust/kernel/irq/request.rs:39`）。
- **不变式 / 唯一写法规则**：
  - 上下文只能向下降级（Core → Bound → Normal），不能向上提升；`Core` 引用只出现在总线回调的参数里，其作用域限于该回调（`device.rs:555-558` 文档）。
  - 只有 `Normal` 可以 `AlwaysRefCounted`（`device.rs:546-548`），即引用一旦要保存起来（`ARef<Device>`）就丢掉了上下文证明。
  - `CoreInternal` 仅供总线抽象内部使用，驱动拿不到（`device.rs:562-568`）。
- **强制手段**：类型（rustc：在 `&Device<Normal>` 上调用 `Device<Core>` 的方法找不到该方法；推断，基于 impl 块约束）；`Sealed` 阻止驱动自造新上下文（`device.rs:596-598`）。
- **典型实现者**：`samples/rust/rust_driver_platform.rs:108`（`probe(pdev: &platform::Device<Core>, ...)`）；`samples/rust/rust_driver_pci.rs` 的 `config_space(pdev: &pci::Device<Bound>)`；`drivers/gpu/nova-core/driver.rs`（`pdev.enable_device_mem()`、`dma_set_mask_and_coherent` 都在 `Core` 上）。
- **复现计数**：`Device<Core>|Device<Bound>` 104 行 / 31 个文件（命令见上）。抽查：`rust/kernel/irq/request.rs:39`、`rust/kernel/devres.rs:127`（`Devres::new(dev: &Device<Bound>, ..)`）、`drivers/gpu/nova-core/driver.rs`（`fn unbind(pdev: &pci::Device<Core>, ..)`）真实。
- **7.0 现状**：`CoreInternal` 与 `post_unbind` 都是新近的收紧；趋势是把越来越多的 API 挂到 `Bound`（irq、dma、devres、regulator 的 `devm_enable(dev: &Device<Bound>, ..)`，`regulator.rs:87`）。
- **业务类比**（猜想）：请求上下文类型：`Ctx<Authenticated>` / `Ctx<InTransaction>`，只有处在事务中才能调用 `commit`/`write`，而「事务外」的上下文不能提升。可填「槽位上的权限钩子」与「事务边界」。
- **与其它形状的关系**：`Devres::access` 用 `Bound` 当证明（17.8）；`probe` 的参数就是它（17.2）。
- **置信度**：高。

### 17.4 编译期 ID 表（`IdArray` + `*_device_table!`）

- **本质**：C 里 `of_device_id[]`/`pci_device_id[]` 加手写 `driver_data` 强转，变成 const 求值里生成的 `IdArray<T, U, N>`（原始 ID 数组 + 零哨兵 + 逐项驱动私有信息数组），私有信息类型 `U` 必须等于驱动 trait 的 `IdInfo`。
- **骨架**：`rust/kernel/device_id.rs:26`（`unsafe trait RawDeviceId`，声明 `RawType`）；`:46`（`RawDeviceIdIndex`，声明 `driver_data` 偏移）；`:57`（`RawIdArray`，`#[repr(C)]` + 哨兵）；`:71`（`IdArray<T,U,N>`）；`:165`（`trait IdTable<T,U>`，擦除 `N`）；`:194`（`module_device_table!`，为 modpost 生成别名符号）。
- **槽位**：一行 `(DeviceId, Info)`。真实片段（`samples/rust/rust_driver_platform.rs:88-93`）：
  ```rust
  kernel::of_device_table!(
      OF_TABLE,
      MODULE_OF_TABLE,
      <SampleDriver as platform::Driver>::IdInfo,
      [(of::DeviceId::new(c"test,rust-device"), Info(42))]
  );
  ```
  随后在 trait impl 里 `const OF_ID_TABLE: Option<of::IdTable<Self::IdInfo>> = Some(&OF_TABLE);`（`:104`）。
- **不变式 / 唯一写法规则**：
  - 表常量名 + 模块表名 + `IdInfo` 类型 + 数组四元组；数组长度由 `{ $table_data.len() }` 推导（`rust/kernel/of.rs:55-65`），不能手写。
  - `driver_data` 自动写成数组下标（`device_id.rs` `build()` 里的 `.write(i)`），运行期 `id_info()` 用下标回查 `info`，所以 ID 行与私有信息永远一一对应。
  - 不同总线的 ID 类型（`of::DeviceId`、`acpi::DeviceId`、`pci::DeviceId`）互不通用，因为 trait 常量类型不同。
- **强制手段**：类型（`IdInfo` 不匹配编译失败）；const 求值（构造失败即编译失败）；modpost（别名符号）。
- **典型实现者**：`samples/rust/rust_driver_platform.rs:88-100`（OF + ACPI 两张表共用一个 `Info`）；`drivers/gpu/nova-core/driver.rs`（`pci_device_table!`，`IdInfo = ()`，按 class 匹配）；`samples/rust/rust_driver_pci.rs`（`pci::DeviceId::from_id(pci::Vendor::REDHAT, 0x5)` 配 `TestIndex`）。
- **复现计数**：`_device_table!\(` 32 行 / 21 个文件；总线侧定义：`of.rs:55`、`acpi.rs:55`、`pci.rs:247`、`auxiliary.rs:177`、`i2c.rs:80`。抽查 3 条为真实宏调用。
- **7.0 现状**：`IdArray::new` 与 `new_without_index` 拆分，`RawDeviceIdIndex` 是新增的扩展 trait；`platform::Driver::probe` 的 `id_info` 变为 `Option<&IdInfo>`（因为可能经 ACPI/OF 之外的路径匹配）。
- **业务类比**（猜想）：「按 key 选择实现的注册表」：把规则/渠道/租户标识在编译期或启动期构造成不可变表，每行带一个强类型的行上下文；运行期按 key 命中后直接拿到类型化的上下文，不再强转。这正好填 README 说的「按 key 选择实现的注册表」空白。
- **与其它形状的关系**：是 17.1 里 `platform::Driver` 这个槽位 trait 的组成部分；依赖 17.12 的 const 求值/断言。
- **置信度**：高。

### 17.5 锁保护数据（`Lock<T,B>` + `Guard` + `LockedBy`）

- **本质**：「这把锁保护哪些数据」不再靠注释，而是数据就放在锁里面，借出数据的唯一方式是拿到 `Guard`，`Guard` drop 即解锁；锁类（lockdep class）由宏按调用点自动生成。
- **骨架**：`rust/kernel/sync/lock.rs:37`（`unsafe trait Backend`）；`:106`（`Lock<T,B>`）；`:174`（`lock()`）；`:186-188`（`try_lock`，`#[must_use]`）；`:200-204`（`Guard`，`#[must_use]`，含 `_not_send: NotThreadSafe`，即 `PhantomData<*mut ()>`，`rust/kernel/types.rs:437`）；`:288-293`（`DerefMut` 只在 `T: Unpin` 时提供，因为 pin 住的数据不能被 `mem::swap` 移走）；`:296-300`（`Drop` 解锁）。`rust/kernel/sync/lock/mutex.rs:12-17`（`new_mutex!`）；`rust/kernel/sync.rs:140-149`（`static_lock_class!`，每个调用点一个 `static CLASS`）。`rust/kernel/sync/locked_by.rs:78`（`LockedBy<T,U>`）、`:125`（`access(&self, owner: &U)`）、`:157`（`access_mut(&self, owner: &mut U)`）。
- **槽位**：把受保护字段放进 `#[pin] d: Mutex<Inner>`，初始化写 `d <- new_mutex!(Inner{..})`。真实片段（`samples/rust/rust_misc_device.rs:140-170` 周围）：
  ```rust
  #[pin_data(PinnedDrop)]
  struct RustMiscDevice {
      #[pin]
      inner: Mutex<Inner>,
      dev: ARef<Device>,
  }
  ...
  inner <- new_mutex!(Inner { value: 0_i32, buffer: KVVec::new() }),
  ```
- **不变式 / 唯一写法规则**：
  - 受保护数据没有别的访问入口：`Lock::data` 是私有字段（推断，基于 `Guard::deref` 经 `self.lock.data.get()`，`lock.rs:289-292`）。
  - `Guard` 不能跨线程移动（`NotThreadSafe`），因为内核锁有持有者线程语义。
  - 没有被 `LockedBy` 保护数据的锁时，访问需要出示 `&U` 或 `&mut U`（owner 的借用）；拿错实例在运行期 panic（`locked_by.rs` 文档第 10-11 行「It panics if the evidence refers to the wrong instance of the lock」）。
  - 每个 `new_mutex!` 调用点一个新锁类，避免 lockdep 把不同用途的锁合并。
- **强制手段**：类型（借用检查：guard 存活期内才有 `&T`；`!Send` guard；`must_use`）；编译期（`LockedBy` 的「持有证据」由借用保证）；运行期（`LockedBy` 实例不匹配 panic；lockdep 本身）。
- **典型实现者**：`samples/rust/rust_misc_device.rs:140-170`；`rust/kernel/workqueue.rs` 与 binder（`drivers/android/binder/`）里大量 `Mutex`/`SpinLock` + `LockedBy`（未逐一核计数）。
- **复现计数**：`new_mutex!|new_spinlock!|new_condvar!` 28 行 / 18 个文件。抽查：`samples/rust/rust_misc_device.rs`、`rust/kernel/sync/lock/mutex.rs:12`（定义）、`rust/kernel/sync/locked_by.rs` 文档示例均真实。
- **7.0 现状**：同步原语目录扩展到 `sync/atomic`、`sync/set_once.rs`、`sync/completion.rs`、`sync/refcount.rs`；`lock/global.rs` 提供全局锁。
- **业务类比**（猜想）：多租户或账户数据：把「余额」装进「账户锁」，只能经事务守卫读写；跨对象的聚合字段（目录总用量 vs 各文件用量）用 `LockedBy` 式「持有证据」绑定到同一把外部锁。可填「配额与背压」空白（计数器只能在持锁证据下改）。
- **与其它形状的关系**：初始化依赖 17.6；`LockedBy` 与 17.13 的链表（binder 的典型组合）。
- **置信度**：高。

### 17.6 就地初始化与失败回滚（`pin_init!` / `#[pin_data]` / `PinnedDrop`）

- **本质**：用 `<-` 把「字段是由另一个初始化器就地构造的」写进结构体字面量；宏为每个字段生成 drop guard，中途 `?` 失败时已初始化字段按局部变量逆序析构，成功则 `forget` 所有 guard。取代 C 里 `goto err_free_x` 阶梯。
- **骨架**：
  - 宏实现在独立 crate：`rust/pin-init/internal/src/init.rs`；字段 guard：`:332-362`（`DropGuard::new` 在 `slot` 字段上创建；「We rely on macro hygiene to make it impossible for users to access this local variable」；全部成功后 `forget`）；字段全覆盖检查：`:373-410`（`let _ = || unsafe { ptr::write(slot, Path { f: panic!(), .. }) }` 让「漏写、写两次、字段不存在」变成 rustc 的结构体字面量错误）。
  - trait：`rust/pin-init/src/lib.rs:924`（`unsafe trait PinInit<T,E>`）、`:1023`（`Init`）、`:1459`（`PinnedDrop: HasPinData`）、`:1481`（`Zeroable`）、`:1288`（`pin_init_scope`，用于 probe 里先做一些可失败步骤再产出初始化器）。
  - 内核侧薄封装：`rust/kernel/init.rs:221,273`（`try_init!`/`try_pin_init!`，错误类型默认 `kernel::Error`）；`rust/kernel/prelude.rs:30`（再导出）。
- **槽位**：`#[pin_data] struct S { #[pin] field: T, other: U }` + `fn new() -> impl PinInit<Self, Error> { try_pin_init!(Self { field <- Foo::new(..), other: .. }) }`。真实片段（`samples/rust/rust_driver_pci.rs` probe 内）：
  ```rust
  Ok(try_pin_init!(Self {
      bar <- pdev.iomap_region_sized::<{ Regs::END }>(0, c"rust_driver_pci"),
      index: *info,
      _: { let bar = bar.access(pdev.as_ref())?; ... },
      pdev: pdev.into(),
  }))
  ```
  注意 `_: { ... }` 块：初始化中途执行带 `?` 的步骤，失败则已建好的 `bar` 被自动撤销。
- **不变式 / 唯一写法规则**：
  - 被 pin 的字段必须标 `#[pin]`，用 `<-` 初始化；没标的字段用 `:`。
  - 字段初始化顺序 = 书写顺序；析构顺序 = 逆序（Rust 局部变量逆序 drop 的语言规则，推断）。
  - 需要自定义 drop 时用 `#[pin_data(PinnedDrop)]` + `#[pinned_drop] impl PinnedDrop`，`drop(self: Pin<&mut Self>)`。
  - 不能手写 `Drop` 绕过（`PinnedDrop` 的 `unsafe trait` 定义使宏接管）。
- **强制手段**：宏展开期（缺字段、重复字段 → 结构体字面量错误）；类型（`PinInit` 的 `unsafe` 契约由宏满足，用户不写 unsafe）；运行期（失败回滚由 guard 自动执行）。
- **典型实现者**：`rust/kernel/driver.rs:226-236`（`Registration::new` 用 `try_pin_init!`）；`samples/rust/rust_misc_device.rs:118-137`（`RustMiscDeviceModule::init`）；`drivers/gpu/nova-core/driver.rs:60-90`（`pin_init_scope` + `try_pin_init!` 里嵌套 `Gpu::new` 与 `auxiliary::Registration::new`）。
- **复现计数**：`pin_init!|try_pin_init!` 99 行 / 52 个文件；`#\[pin_data` 92 行 / 54 个文件；`PinnedDrop` 40 行 / 19 个文件。抽查 3 条为真实宏调用。
- **7.0 现状**：已拆成独立 crate `rust/pin-init/`（README 开头说明「The migration to `pin-init` is not yet complete」，该 README 第 5-15 行附近）；`prelude.rs:30` 直接从 `pin_init` 重新导出；`kernel/init.rs` 只剩薄封装。
- **业务类比**（猜想）：这是「补偿回滚」空白的最直接内核对应物：构造一个多资源对象时，每个步骤成功即登记一个撤销动作，后续失败按逆序执行撤销，成功后统一丢弃撤销登记。在 Java 里不是 drop，但可以是「每步返回一个 `AutoCloseable`，构建器在失败时逆序 close，成功时 detach」。
- **与其它形状的关系**：17.2 的 `Registration::new`、17.5 的 `new_mutex!`、17.8 的 `Devres::new` 都以 `impl PinInit` 为接口。
- **置信度**：高。

### 17.7 引用计数与所有权移交（`ARef` / `Arc` / `ForeignOwnable`）

- **本质**：C 的 `get_xxx()/put_xxx()` 配对变成「`ARef<T>` 持有一次增量，drop 即减」；交给 C `void *` 的所有权有且只有 `into_foreign`、`from_foreign`、`borrow` 三个出入口。
- **骨架**：`rust/kernel/sync/aref.rs:40`（`unsafe trait AlwaysRefCounted`：`inc_ref`、`dec_ref`）；`:68`（`ARef<T>`，`# Invariants`：持有一次增量）；`rust/kernel/types.rs:14`（从 `sync::aref` 再导出）；`:27`（`unsafe trait ForeignOwnable`，`FOREIGN_ALIGN`、`Borrowed<'a>`、`BorrowedMut<'a>`）；`:53`（`into_foreign`）、`:63`（`from_foreign`）、`:75`（`try_from_foreign`）、`:98`（`borrow`）；`rust/kernel/sync/arc.rs:132`（`Arc<T>`）、`:229`（`Arc::new(contents, flags)`）、`:551`（`ArcBorrow`）、`:705`（`UniqueArc`）。
- **槽位**：为一个 C 引用计数结构实现 `unsafe impl AlwaysRefCounted for X { inc_ref(..) {..} dec_ref(..) {..} }`；需要放进 C `void *` 的类型实现 `ForeignOwnable`（`KBox`、`Arc`、`Pin<KBox>` 已实现）。典型使用：`samples/rust/rust_driver_platform.rs:83`（`pdev: ARef<platform::Device>`）。
- **不变式 / 唯一写法规则**：
  - 要保存设备引用就转成 `ARef<Device>`（Normal 上下文）：`pdev.into()`（`rust_driver_platform.rs:123`）。
  - 通过 `ForeignOwnable` 放进 C 的对象，借回时拿到 `Borrowed<'a>` 而不是裸指针；回收只能调 `from_foreign` 一次（`# Safety` 文档要求）。
  - 实现 `AlwaysRefCounted` 的类型要保证「所有实例都是引用计数的」（`aref.rs:36-38` 的 `# Safety`）。
- **强制手段**：类型与 `Drop`；`unsafe trait` 契约 + `// SAFETY:`（17.17）。
- **典型实现者**：`rust/kernel/block/mq/operations.rs:30-60`（`queue_rq(.., rq: ARef<Request<Self>>, ..)`，`QueueData: ForeignOwnable`）；`rust/kernel/miscdevice.rs:114-121`（`type Ptr: ForeignOwnable`）；`drivers/block/rnull/rnull.rs`。
- **复现计数**：`ARef<` 132 行 / 43 个文件；`ForeignOwnable` 81 行 / 14 个文件。抽查：`rust/kernel/block/mq/operations.rs`、`samples/rust/rust_driver_platform.rs:83`、`rust/kernel/miscdevice.rs:114` 真实。
- **7.0 现状**：`ARef`/`AlwaysRefCounted` 已从 `types.rs` 搬到 `sync/aref.rs`（`types.rs:14` 仅 re-export），种子假设里若写 `types::ARef` 需更正；`ForeignOwnable` 仍在 `types.rs`。
- **业务类比**（猜想）：对象的借用与移交：把对象交给「外部系统」（消息队列、缓存）时，用唯一的 `export/import/peek` 三个出入口，避免外部持有悬空引用。可填「对象生命周期」空白。
- **与其它形状的关系**：`ForeignOwnable` 是 `set_drvdata`（17.2）、`MiscDevice::Ptr`（17.1）、`QueueData`（blk-mq）共用的底座。
- **置信度**：高。

### 17.8 设备绑定期资源撤销（`Devres<T>` / `Revocable<T>`）

- **本质**：设备解绑时必须释放的资源（MMIO 映射、IRQ、DMA 区）包进 `Devres<T>`；解绑后任何访问返回 `None`/`Err`，而不是悬空访问；如果调用者能出示 `&Device<Bound>`，则可以绕过撤销检查零开销访问。
- **骨架**：`rust/kernel/revocable.rs:67`（`Revocable<T>`）、`:99-110`（`try_access`：拿 RCU 读锁、检查 `is_available`、返回 `RevocableGuard`）、`:150`（`unsafe access`）、`:187-204`（`revoke`/`revoke_nosync`，`synchronize_rcu`）；`rust/kernel/devres.rs:112`（`Devres<T: Send>`，内含 `Arc<Revocable<T>>`）、`:127`（`new(dev: &Device<Bound>, data: impl PinInit<T,E>)`）、`:226`（`access<'a>(&'a self, dev: &'a Device<Bound>) -> Result<&'a T>`，校验是同一个设备）、`:238-248`（`try_access*` 系列）、`:332`（`devres::register`）。
- **槽位**：驱动私有结构里放 `#[pin] bar: Devres<Bar0>`（`samples/rust/rust_driver_pci.rs` 的 `SampleDriver`）；`unbind` 里 `this.bar.access(pdev.as_ref())`。
- **不变式 / 唯一写法规则**：
  - `Devres::new` 只接受 `&Device<Bound>`，即只能在设备已绑定的作用域创建。
  - 在持有 guard 期间不得睡眠（`revocable.rs:97-99` 文档：另一个 CPU 可能在等撤销完成）。
  - `access` 比较的是设备指针，不是同一设备则 `Err(EINVAL)`（`devres.rs:226-229`）：这是一个运行期检查，而「证明设备已绑定」由 `Bound` 类型提供。
- **强制手段**：类型（`Bound`）；运行期（设备指针比较、`Option` 返回）；RCU（撤销同步）；文档（`# Safety`）。
- **典型实现者**：`samples/rust/rust_driver_pci.rs`（`bar: Devres<Bar0>`）；`drivers/gpu/nova-core/driver.rs:60-80`（`bar.access(pdev.as_ref())?`）；`rust/kernel/irq/request.rs`（注册 IRQ 处理器时靠 `Bound` 设备）。
- **复现计数**：`Devres<|Devres::new|devres::register` 51 行 / 21 个文件；`try_access|\.access\(` 40 行 / 11 个文件。抽查：`samples/rust/rust_driver_pci.rs`、`drivers/gpu/nova-core/driver.rs`、`rust/kernel/devres.rs:127` 真实。
- **7.0 现状**：`Devres::access` 带 `Bound` 证明的零开销路径是较新的优化；`devres::register`（`devres.rs:332`）允许注册任意 `PinInit` 值在设备解绑时 drop。
- **业务类比**（猜想）：租户下线/凭证撤销：持有「租户仍有效」的证明（`&Tenant<Active>`）时可以无检查读取其资源；没有证明就必须走 `try_access`，失败则表示已撤销。填「多租户 SaaS」「对象生命周期」空白。
- **与其它形状的关系**：依赖 17.3 的 `Bound`；资源本身通常是 17.12 的 `Io<SIZE>`。
- **置信度**：高。

### 17.9 错误通道类型化（`Result<T, Error>` + `to_result` / `from_err_ptr` / `from_result`）

- **本质**：C 的「负 errno 返回」与「ERR_PTR 指针」约定，被 `Error(NonZeroI32)` 新类型、`Result` 别名与四个边界转换函数吃掉；Rust 内部只用 `?`。
- **骨架**：`rust/kernel/error.rs:101`（`Error(NonZeroI32)`，不变式：值在 `[-MAX_ERRNO, 0)`）；`:123-134`（`from_errno`：越界则 `pr_warn!` 并退回 `EINVAL`，是**运行期**兜底）；`:161`（`to_errno`）、`:172`（`to_ptr`）；`:395`（`type Result<T=(), E=Error>`）；`:434`（`to_result(c_int) -> Result`）；`:463`（`from_err_ptr`）；`:509`（`from_result(|| ..) -> T`，给 `extern "C"` 回调用：闭包返回 `Result`，包装成 errno）；`:22`（`declare_err!` 生成 `code::EINVAL` 等常量）。
- **槽位**：C 回调包装里用 `from_result(|| { ...; Ok(0) })`（`rust/kernel/platform.rs:95-109`）；调用 C 函数处用 `to_result(unsafe { bindings::xxx() })`（`rust/kernel/net/phy.rs:216-277`）。
- **不变式 / 唯一写法规则**：
  - `Error` 永不为 0，因此 `Result<(), Error>` 与 C 的 `int` 一一对应。
  - 返回 `Err(ENODEV)` 而非 `-ENODEV`；常量名与 C 一致（`code::ENODEV`）。
  - 所有 `From<AllocError>`、`From<TryFromIntError>`、`From<Utf8Error>`、`From<LayoutError>` 等已提供（`error.rs:218-248`），因此 `?` 能直接跨类型。
- **强制手段**：类型；`#[must_use]`（`Result` 自带）；clippy `all` 默认组。
- **典型实现者**：`samples/rust/rust_driver_platform.rs:120,129`（`?` 与 `ok_or(ENOENT)?`）；`rust/kernel/net/phy.rs:198-277`；`rust/kernel/block/mq/gen_disk.rs`（`from_err_ptr(unsafe { bindings::__blk_mq_alloc_disk(..) })?`）。
- **复现计数**：`from_err_ptr|to_result\(` 117 行 / 34 个文件。抽查 `phy.rs:216`、`gen_disk.rs`、`platform.rs:109` 真实。
- **7.0 现状**：没变化；`from_errno` 仍有「TODO: Make it a WARN_ONCE」（`error.rs:129`）。
- **业务类比**（猜想）：把外部系统的错误码/哨兵值在边界处统一转换成唯一的 `Error` 类型，业务代码内部不再出现魔法值。属于「接口层」约束，粒度较小，可作为其它形状的内置规则而非独立形状。
- **与其它形状的关系**：渗入所有形状。
- **置信度**：高；但作为「形状」可迁移性一般，更像语言级约定。

### 17.10 分配必带标志且可失败

- **本质**：任何可能分配内存的 API 都必须显式传 `Flags`（`GFP_KERNEL`/`GFP_ATOMIC`/…），返回 `Result<_, AllocError>`；没有无标志、无失败路径的版本。
- **骨架**：`rust/kernel/alloc/kbox.rs:25-31`（文档：「`Box` always requires an `Allocator` implementation to be passed as generic, page `Flags` when allocating memory and all functions that may allocate memory are fallible」）；`:256`（`new(x, flags) -> Result<Self, AllocError>`）、`:275`（`new_uninit(flags)`）、`:287`（`pin(x, flags)`）、`:465`（`try_pin_init(init, flags)`）；`rust/kernel/alloc/kvec.rs`（`push(x, flags)`、`from_elem(.., flags)`）；`rust/kernel/alloc.rs:34,93-110`（`Flags` 新类型与 `GFP_ATOMIC/GFP_KERNEL/GFP_KERNEL_ACCOUNT/GFP_NOWAIT/__GFP_NOWARN` 等常量）；`rust/kernel/prelude.rs:25`（`flags::*` 导入）。
- **槽位**：每个分配点写 `KBox::new(x, GFP_KERNEL)?`。
- **不变式 / 唯一写法规则**：分配点必须选 flags；`GFP_KERNEL` 只能用于可睡眠的上下文（该语义由调用者负责，类型系统没强制，见下）；失败必须处理（`Result`）。
- **强制手段**：类型（缺 flags 参数 → 编译错误）；`#[must_use]`；**没有强制**：`GFP_KERNEL` 在原子上下文使用仍只能靠 `might_sleep` 运行期检查与评审（我没有找到类型层面的上下文约束；`GFP_ATOMIC` 的文档只是注释）。
- **典型实现者**：`samples/rust/rust_misc_device.rs:158-174`（`KBox::try_pin_init(.., GFP_KERNEL)`）；`drivers/block/rnull/rnull.rs`（`Arc::pin_init(TagSet::new(..), GFP_KERNEL)?`、`Box::new(QueueData{..}, GFP_KERNEL)?`）。
- **复现计数**：`GFP_KERNEL` 351 行 / 73 个文件；`KBox::new|KBox::pin_init|KBox::try_pin_init|KVec::|KBox::pin` 120 行 / 44 个文件。抽查 3 条真实。
- **7.0 现状**：`kvec!` 宏内部硬编码 `GFP_KERNEL`（`rust/kernel/alloc/kvec.rs:58-61`），算少数「隐式 flags」例外。
- **业务类比**（猜想）：每个会消耗配额的调用必须显式带「预算/优先级」参数并有失败返回；可填「配额与背压」空白。
- **与其它形状的关系**：与 17.6 共同构成「分配 + 初始化」；与 17.9 的 `From<AllocError>` 衔接。
- **置信度**：高（类型层面）；上下文正确性部分未强制，已标。

### 17.11 用户态边界（`UserSlice` 拆 reader/writer + `FromBytes`/`AsBytes`）

- **本质**：用户态指针类型化为 `UserPtr`（对应 `__user`），一段用户缓冲只能 `reader()` 或 `writer()` 一次，消费式 API 防止对同一地址二次读取造成 TOCTOU；可以按字节读写的类型由 `unsafe trait FromBytes/AsBytes` 显式声明。
- **骨架**：`rust/kernel/uaccess.rs:23`（`UserPtr`）；`:147`（`UserSlice`）、`:165`（`new`）、`:177`（`reader(self)`）、`:185`（`writer(self)`）、`:195`（`reader_writer(self)`）；`:212`（`UserSliceReader`）、`:337`（`read<T: FromBytes>`）、`:368`（`read_all(mut self, ..)` 消费）；`:444`（`UserSliceWriter`）、`:531`（`write<T: AsBytes>`）；文档 `:100-146` 给出 TOCTOU 反例「don't call `UserSlice::new` multiple times with the same address」。`rust/kernel/transmute.rs:38`（`unsafe trait FromBytes`：任意位模式有效、无内部可变性）、`:202`（`AsBytes`）。
- **槽位**：ioctl 处理函数里 `UserSlice::new(UserPtr::from_addr(arg), size).reader()`；自定义结构 `unsafe impl FromBytes for X {}`（`samples/rust/rust_dma.rs:43-45`、`drivers/gpu/drm/tyr/gpu.rs:165`）。
- **不变式 / 唯一写法规则**：每个用户缓冲只构造一次 `UserSlice`；`read_all`/`strcpy_into_buf` 消费 `self`；读到的值立即在内核副本上校验。
- **强制手段**：类型（消费所有权，重复使用编译失败，推断）；`unsafe trait` 契约；**未强制**：对同一地址重复 `UserSlice::new` 只在文档里警告，没有机器检查。
- **典型实现者**：`samples/rust/rust_misc_device.rs:204-262`（`ioctl` → `set_value(reader)` / `get_value(writer)`）。
- **复现计数**：样本少，仅 misc 样本及抽象本身；不足 3 个独立子系统，复现性不达标。`rust_dma.rs`/`tyr` 只用了 `AsBytes/FromBytes` 标记。
- **7.0 现状**：新增 `UserPtr`（旧版是裸 `usize`），`prelude.rs:52` 导出。
- **业务类比**（猜想）：「外部输入读一次」：入口请求体只能被解析器消费一次，校验和使用针对同一份内存快照，防止「校验后又被改」。属于输入边界形状，业务里对应「请求快照/不可变命令对象」。
- **与其它形状的关系**：常配合 17.1 的 `ioctl` 槽位。
- **置信度**：中（复现不足）。

### 17.12 资源与时序的类型状态（`Regulator<Enabled>`、`HrTimerMode`、`VmaNew`、`Io<SIZE>`、`Bounded<T,N>`）

- **本质**：把「状态/模式/范围」放进类型参数或 const 泛型，使非法组合在**编译期或构建期**失败；真正的值不确定时再提供 `try_*` 运行期版本。
- **骨架（五个子例）**：
  - `Regulator<State>`：`rust/kernel/regulator.rs:39`（`trait RegulatorState: Sealed`）、`:48,53`（`Enabled`/`Disabled`）、`:241`（`Regulator<State>`）、`:297,304`（`Regulator<Disabled>::try_into_enabled`）、`:322,333`（`Regulator<Enabled>::try_into_disabled`）、`:359`（`Drop` 对 `Enabled` 自动 disable）。
  - `HrTimerMode`：`rust/kernel/time/hrtimer.rs:539-552`（`Sealed` 12 种组合）、`:556`（`trait HrTimerMode`，关联 `Clock`、`Expires`、`C_MODE`）、`:568,578,…`（`AbsoluteMode<C>`、`RelativeMode<C>` 等）。绝对模式要绝对时刻、相对模式要时长，由 `Expires` 类型强制。
  - `VmaNew`：`rust/kernel/mm/virt.rs:204-213`（只在 mmap 回调期间存在）、`:245`（`update_flags`）、`:276`（`set_io`）、`:351`（`try_clear_maywrite`）；`VmaRef`（`:35`）没有这些修改方法。
  - `Io<SIZE>`：`rust/kernel/io.rs:38`（`MmioRaw<SIZE>`）、`:330`（`IoCapable<T>`，哪种位宽可用）、`:350`（`Io`，`try_read32` 等运行期检查版）、`:522-531`（`IoKnownSize::io_addr_assert` 里 `build_assert!(offset_valid(..))`，偏移在编译期对照 `SIZE` 检查）。不支持的位宽组合：默认体 `build_error!("Backend does not support infallible 32-bit read")`（`rust/kernel/io.rs` 中 `read32` 的默认体）。
  - `Bounded<T,N>`：`rust/kernel/num/bounded.rs:230`、`:256`（`new::<VALUE>()` const 求值，超范围编译失败）、`:331`（`try_new` 运行期）、`:370`（`from_expr` 依赖 `build_assert!` 与优化器）。
- **机制底座**：`rust/build_error.rs:20-24`（`build_error` 是 `const fn`，const 上下文 panic，非 const 则留一个 `rust_build_error` 符号，链接失败）；`rust/kernel/build_assert.rs:26,80`（`build_error!`/`build_assert!`）；`rust/kernel/static_assert.rs`（`const _: () = assert!(..)`）；`lib/Kconfig.debug:3551`（`RUST_BUILD_ASSERT_ALLOW`：逃生口，默认 N，意为「若优化器没能证明，则构建中止」）。
- **槽位**：驱动里 `type Bar0 = pci::Bar<{ Regs::END }>`（`samples/rust/rust_driver_pci.rs`）；然后 `bar.write8(index.0, Regs::TEST)` 编译期检查偏移，`bar.try_write8(data, offset)?`（`offset` 是运行期值）；注释明说「we need `try_write8`, since `offset` can't be checked at compile-time」。
- **不变式 / 唯一写法规则**：偏移是常量就走无 `try_` 版本，否则必须走 `try_` 并处理 `Result`；状态转换消费 `self` 并返回新类型，失败时把旧状态放进 `Error<State>` 里还给调用者（`regulator.rs:68`）；这类类型状态由 `Sealed` 封闭。
- **强制手段**：类型（rustc）；构建期（`build_assert!` 靠优化器证明，因此依赖 `#[inline(always)]`，`io.rs:528` 注释「Always inline to optimize out error path of `build_assert`」）；运行期（`try_*`）。
- **典型实现者**：上面五处；`drivers/gpu/nova-core/driver.rs`（`pci::Bar<BAR0_SIZE>`、`iomap_region_sized::<BAR0_SIZE>`）。
- **复现计数**：`build_assert!|build_error!` 107 行 / 29 个文件；`static_assert!` 27 行 / 8 个文件。抽查：`io.rs:531`、`bounded.rs:370`、`nova-core/bitfield.rs:173` 真实。
- **7.0 现状**：**`Clk` 没有类型状态**。`rust/kernel/clk.rs:129` 是 `Clk(*mut bindings::clk)`，`prepare/enable/disable` 都是 `&self` 方法（`:160-216`），grep `Prepared|Unprepared|Enabled` 在 `clk.rs` 里无命中；`GenDiskBuilder` 也只是消费式 builder（`block/mq/gen_disk.rs:23-98`），没有类型状态。`Bounded` 是 7.0 新增。
- **业务类比**（猜想）：订单/支付状态用类型表示（`Order<Created>`、`Order<Paid>`），非法转换（对 `Created` 调 `refund`）编译失败；金额、百分比等范围值用 `Bounded` 式类型，常量越界构建失败，动态值走 `try_new`。与 statemachine 形状互补：statemachine 管「运行期审批流」，类型状态管「代码里不可能写出的转换」。
- **与其它形状的关系**：17.15 的字段越界检查就是它的应用。
- **置信度**：高。

### 17.13 容器_of 类型安全化（`impl_has_work!` + `WorkItem::run` + `ListArc`）

- **本质**：C 里 `work_struct` 嵌在对象里、回调里 `container_of` 反推外层对象、同一对象不能同时挂两个链表；Rust 用「`Work<T, ID>` 字段 + 宏生成的 unsafe trait `HasWork`」把反推写成唯一的宏调用，用 `ListArc<T, ID>` 保证同一对象同一 ID 最多一个。
- **骨架**：`rust/kernel/workqueue.rs:458`（`trait WorkItem<ID>`：`type Pointer; fn run(this: Pointer)`）；`:389`（`unsafe trait RawWorkItem`）、`:443`（`WorkItemPointer`）；`:565-578`（`unsafe trait HasWork { raw_get_work; work_container_of }`）；`:600-645`（`impl_has_work!`，内部 `container_of!`，「The implementation of `raw_get_work` only compiles if the field has the right type」）；`:201,210`（`new_work!`/`new_delayed_work!`）。`rust/kernel/list/arc.rs:163`（`ListArc<T, ID>`）、`:157`（不变式：「Each reference counted object has at most one `ListArc` for each value of `ID`」）、`:85`（`impl_list_arc_safe!`）；`rust/kernel/list/impl_list_item_mod.rs:184`（`impl_list_item!`）；`rust/kernel/list.rs:293`（`unsafe trait ListItem`）。
- **槽位**：结构体放 `#[pin] work: Work<Self>`，`impl_has_work! { impl HasWork<Self> for MyStruct { self.work } }`，`impl WorkItem for MyStruct { type Pointer = Arc<MyStruct>; fn run(this: Arc<MyStruct>) { .. } }`（`rust/kernel/workqueue.rs` 模块文档示例）。
- **不变式 / 唯一写法规则**：字段名写进宏，类型不对编译失败；同一类型多个 work 靠 `ID` 常量泛型区分（`WorkItem<1>`、`WorkItem<2>` 示例）；入队消费 `Pointer`（所有权转移给 workqueue）。
- **强制手段**：类型与宏；`unsafe trait` 契约；`ListArc` 靠所有权（不能 clone）。
- **典型实现者**：workqueue 文档示例；`rust/kernel/workqueue.rs:640` 附近自用 `impl_has_work!`；binder（`drivers/android/binder/`，大量 `ListArc`，未逐一计数）。
- **复现计数**：`impl_has_work!|impl_has_delayed_work!` 12 行 / 3 个文件（偏少，大部分为文档和定义）；`impl_list_arc_safe!|impl_list_item!` 39 行 / 10 个文件。**复现性中等**：在 `drivers/` 里使用者主要是 binder 一家；独立子系统计数不足 3 个。
- **7.0 现状**：`DelayedWork`（`workqueue.rs:647`）与 hrtimer 对应的 `impl_has_hr_timer!`（`time/hrtimer.rs:740`）同构，说明这是通用模式。
- **业务类比**（猜想）：「一个对象在同一时刻只能在一个队列里」：任务对象入队时转移所有权，出队才归还；同一任务对象多种排队语义用 ID 区分。可填「配额与背压」「幂等」类空白。
- **与其它形状的关系**：用 17.6 构造，用 17.7 的 `Arc` 持有。
- **置信度**：中高。

### 17.14 声明式模块元数据（`module!`）

- **本质**：一个宏接收 `type/name/authors/description/license/alias/firmware/params`，生成 `init_module`/`cleanup_module`、`.modinfo` 条目、`ThisModule`；写错或遗漏在宏展开期给出明确错误。
- **骨架**：`rust/macros/lib.rs:60-134`（文档与 `#[proc_macro] module`）；`rust/macros/module.rs:204-292`（`parse_ordered_fields!`：先任意顺序解析，再统一校验「重复 key」「未知 key（列出合法 key）」「缺必填 key」「顺序不符（列出应有顺序）」，错误信息见 `:249,262,275,287-289`）；`:508-517`（`THIS_MODULE` 静态量）、`:554-583`（`init_module`/`cleanup_module` 导出）。
- **槽位**：`module! { type: X, name: "..", authors: [..], description: "..", license: "GPL" }`（`samples/rust/rust_misc_device.rs:~52-58`，及 `drivers/block/rnull/rnull.rs:23-28`）。
- **不变式 / 唯一写法规则**：`type`、`name`、`license` 必填；key 必须按固定顺序书写；同一 key 只能出现一次。
- **强制手段**：宏展开期报错（最靠前的强制手段）；`kernel::Module`/`InPlaceModule` trait（`rust/kernel/lib.rs:178,189`）规定 `init` 的签名。
- **典型实现者**：`samples/rust/rust_misc_device.rs`、`drivers/block/rnull/rnull.rs`；`module_platform_driver!` 间接使用（`rust_driver_platform.rs:187-193`）。
- **复现计数**：直接用 `module!` 的实现者数量少；`module_*_driver!` 包装见 17.2。
- **业务类比**（猜想）：服务描述符：名称、负责人、许可、依赖项用声明块给出，有固定书写顺序，由构建期校验而非运行期。
- **置信度**：高（机制），形状可迁移性弱（只是元数据声明）。

### 17.15 寄存器位域声明宏（`register!` + `bitfield!`）

- **本质**：用「`高位:低位 名字 as 类型 [=> 转换类型 | ?=> 尝试转换类型], "说明";`」声明寄存器的位段，宏生成结构体、`name()`/`set_name()` 存取器、`read/write/update` 方法；基址相对寄存器与数组寄存器有各自的语法。
- **骨架**：`drivers/gpu/nova-core/regs/macros.rs:276`（`register!`，七种形式：固定偏移、别名、基址相对、基址相对别名、定长数组、连续数组、相对数组）；`:21`（`trait RegisterBase<T> { const BASE: usize }`）；`drivers/gpu/nova-core/bitfield.rs:88`（`bitfield!`）；`:170-190`（`build_assert!`：bool 字段必须 `hi == lo`，其余 `hi >= lo`，违例构建失败）；`regs/macros.rs:540-560` 附近的 `try_read/try_write/try_update`（数组下标越界返回 `EINVAL`，运行期）。
- **槽位**：`register!(NV_PMC_BOOT_0 @ 0x00000000, "Basic revision information about the GPU" { 3:0 minor_revision as u8, "..."; 7:4 major_revision as u8, "..."; ... });`（`drivers/gpu/nova-core/regs.rs:40-46`）。
- **不变式 / 唯一写法规则**：偏移、位段、类型三合一声明；`?=>` 字段读出时走 `TryFrom`，无效值返回错误；setter 的参数宽度超过存储类型时编译失败（`bitfield.rs` 文档「the compiler will error out if the size of the setter's arg exceeds the struct's storage size」）。
- **强制手段**：宏 + 构建期断言 + 类型转换 trait。
- **典型实现者**：`drivers/gpu/nova-core/regs.rs`（48 处 `register!`）。
- **复现计数**：**只在 nova-core 一处**。`grep -rln "macro_rules! register" drivers rust` 只命中 `drivers/gpu/nova-core/regs/macros.rs`。`samples/rust/rust_driver_pci.rs:73` 的 TODO 写道「use the register!() macro … once it has been move out of nova-core」，表明 7.0 里它还不是 kernel crate 的公共抽象。**按判定标准 1，目前不是跨子系统形状，只是一个即将通用化的实现。**
- **业务类比**（猜想）：数据字典 → 类型化访问器：一行声明字段位置/类型/取值域，生成读写代码并带范围检查；对应「数据字典与代码一一对应」。
- **置信度**：中。

### 17.16 三层 FFI 隔离（bindings → kernel crate → 驱动）

- **本质**：只有 `rust/kernel/` 可以直接调 bindgen 产出的 C 绑定并写 `unsafe`；驱动应只用安全抽象。
- **骨架**：`Documentation/rust/general-information.rst:70-104`（含 ASCII 图，驱动到 bindings 的箭头标 `FORBIDDEN`）；`rust/bindings/`（`bindings_helper.h` + `lib.rs`，bindgen 产出）；`rust/helpers/`（57 个 `.c` 文件，每个为 `__rust_helper` 包装，如 `helpers/mutex.c` 里的 `rust_helper_mutex_lock`，用于 bindgen 不能生成的 inline 函数/宏）；`rust/kernel/lib.rs:167-168`（`#[doc(hidden)] pub use bindings;`）。
- **槽位**：新增 C API 时：在 `bindings_helper.h` 加头文件 → 必要时加 `helpers/*.c` → 在 `rust/kernel/<subsys>.rs` 写抽象 → 驱动用抽象。
- **不变式 / 唯一写法规则**：文档原话「"Leaf" modules (e.g. drivers) should not use the C bindings directly. Instead, subsystems should provide as-safe-as-possible abstractions as needed」（`general-information.rst:81-83`）；抽象必须「sound」，且每个 `unsafe` 块、`unsafe impl` 都遵守契约（`:88-93`）。
- **强制手段**：**主要是约定与评审，不是编译器**：`kernel::bindings` 是 `pub use`，驱动代码名义上可以访问；实测非 binder 的驱动与样本里没有 `kernel::bindings::` 直接使用（`grep` 对 `drivers`（排除 `drivers/android`）与 `samples/rust` 无命中；nova-core 命中的 `bindings::` 是其自己的固件结构体绑定，不是 `kernel::bindings`，依据其用法如 `bindings::elf64_hdr`，我未打开其模块声明确认来源，标注为未核实）；binder 有 193 行 `bindings::`（`drivers/android/binder/*.rs`），是例外。
- **典型实现者**：`drivers/net/phy/ax88796b_rust.rs`、`drivers/block/rnull/*.rs`：零 `unsafe`。
- **复现计数**：unsafe 密度对比见「本分区特别问题」。
- **7.0 现状**：`rust/helpers/` 已按子系统拆成 57 个文件（`ls rust/helpers | wc -l`）。
- **业务类比**（猜想）：分层架构的硬规则：业务模块只能调「领域服务」，不能直接调数据访问层/外部 SDK。7.0 的做法提醒：若没有工具强制，规则会被评审与例外（binder）稀释；可用依赖检查（ArchUnit 类）把它升级为构建期强制。
- **置信度**：中（规则明确，强制弱）。

### 17.17 lint 与注释契约强制（rustc deny + clippy 清单 + `// SAFETY:`）

- **本质**：把「unsafe 要写理由」「allow 要能自动失效」「文档要写全」变成编译器/clippy 的告警，再用 `-Dwarnings`（`CONFIG_WERROR`）升级为错误。
- **骨架**：`Makefile:476-501`（`rust_common_flags` lint 清单，详见「本分区特别问题」）；`Makefile:599-605`（内核专属：`-Wclippy::float_arithmetic`）；`scripts/Makefile.warn:225`（`CONFIG_WERROR` 时 `-Dwarnings`）；`Documentation/rust/coding-guidelines.rst:175-190`（`// SAFETY:` 规则）、`:254-258`（每个 `unsafe` 块前必须有）、`:336-410`（`expect` 优先于 `allow`）；`.clippy.toml`（`msrv = "1.78.0"`、`check-private-items = true`、禁用 `kernel::dbg!`）；`.rustfmt.toml`（`edition = "2021"`、`newline_style = "Unix"`，其余注释掉）；`lib/Kconfig.debug:3567`（`RUST_KERNEL_DOCTESTS`：文档示例作为 KUnit 测试）。
- **槽位**：每个 `unsafe` 块前一条 `// SAFETY: ...`；每个 `unsafe fn`/`unsafe trait` 一个 `# Safety` 段；每个带类型不变式的类型一个 `# Invariants` 段，修改处写 `// INVARIANT: ...`。真实片段（`rust/kernel/driver.rs:185-195`）：
  ```rust
  extern "C" fn post_unbind_callback(dev: *mut bindings::device) {
      // SAFETY: The driver core only ever calls the post unbind callback with a valid pointer to
      // a `struct device`.
      //
      // INVARIANT: `dev` is valid for the duration of the `post_unbind_callback()`.
      let dev = unsafe { &*dev.cast::<device::Device<device::CoreInternal>>() };
  ```
- **不变式 / 唯一写法规则**：见 `coding-guidelines.rst`；`INVARIANT:` 与 `# Invariants` 只是**约定**：Makefile lint 清单里没有对应 lint（清单里只有 `undocumented_unsafe_blocks`、`unnecessary_safety_comment`、`unnecessary_safety_doc`），所以不被机器强制；`// SAFETY:` 与 `# Safety` 由 clippy 强制（需 `CLIPPY=1`，`general-information.rst:55-64`）。
- **强制手段**：rustc `-Dunsafe_op_in_unsafe_fn`（始终拒绝）；`-Wmissing_docs`、`-Wclippy::undocumented_unsafe_blocks`（需 CLIPPY=1，WERROR 时升格）；rustfmt（`make rustfmt`/`rustfmtcheck`，`Makefile:1913-1926`）；KUnit 文档测试（`CONFIG_RUST_KERNEL_DOCTESTS`）。
- **复现计数**：kernel crate 里 `// SAFETY:` 1805 条 vs `unsafe {` 块 1471 个 + `unsafe impl` 279 个；`# Safety` 文档段 303 处、`# Invariants` 119 处、`INVARIANT:` 注释 175 处。drivers 里 `// SAFETY:` 247 条 vs `unsafe {` 175 + `unsafe impl` 77。`#[expect(` 33 行 vs `#[allow(` 59 行（全部 .rs）。文档代码块围栏约 619 行（`rust/kernel`），即约 300 个文档示例（每个示例两条围栏）。
- **7.0 现状**：`-Aunused_features`、`-Dnon_ascii_idents` 等较新；导入使用垂直布局加尾随 `//` 注释（`coding-guidelines.rst:41-110`，样本里到处是 `Core, //`）。
- **业务类比**（猜想）：「每个高风险调用旁必须有理由注释」「豁免必须带失效检测」——可直接作为 harness 的静态检查：特定 API 调用块前缺少 `// REASON:` 则构建失败；豁免用「期望」语义，条件消失后报警。
- **置信度**：高。

## 种子假设核对

| 种子 | 结论 | 证据 | 说明 |
|---|---|---|---|
| 1 ops 表变 trait + `#[vtable]` + `HAS_FOO` | 证实 | `rust/macros/vtable.rs:20-96`；`rust/kernel/miscdevice.rs:393-418` | 另有 `USE_VTABLE_ATTR` 标记常量与默认体 `build_error!`；除 `HAS_` 外，也用关联常量作槽位 |
| 2 注册/注销 RAII；`module_platform_driver!` | 证实（形态已变） | `rust/kernel/driver.rs:171,238,251`；`platform.rs:153` | 没有 `remove`，改为 `unbind` + `Drop`，驱动数据在 `post_unbind`（`driver.rs:185`）才 drop |
| 3 ID 表 `IdTable`/`IdArray`、`*_device_table!` | 证实 | `rust/kernel/device_id.rs:71,165`；`of.rs:55`；`pci.rs:247` | 新增 `RawDeviceIdIndex`（`device_id.rs:46`） |
| 4 `ARef`/`AlwaysRefCounted`/`Arc`/`ForeignOwnable` | 部分证实（位置变了） | `rust/kernel/sync/aref.rs:40,68`；`rust/kernel/types.rs:14,27` | `ARef` 已搬到 `sync/aref.rs`，`types.rs` 只 re-export |
| 5 `Mutex<T>`/`SpinLock<T>` + `Guard`；`new_mutex!`；`LockedBy` | 证实 | `lock.rs:106,200`；`mutex.rs:12`；`sync.rs:140`；`locked_by.rs:78` | `DerefMut` 仅 `T: Unpin`（`lock.rs:288-290`） |
| 6 `Device<Core/Bound/Normal>` 上下文类型状态 | 证实 | `rust/kernel/device.rs:541-602` | 另有 `CoreInternal`；整个集合 `Sealed` |
| 7 `Devres<T>`/`Revocable<T>`/`try_access()` | 证实 | `devres.rs:112,226,238`；`revocable.rs:99` | 新增带 `Bound` 证明的 `Devres::access` 零开销路径 |
| 8 `pin_init!`/`try_pin_init!`/`#[pin_data]`/`PinnedDrop`，逆序析构 | 证实（位置变了） | `rust/pin-init/internal/src/init.rs:332-362`；`rust/kernel/init.rs:221,273` | 核心已是独立 crate `rust/pin-init`；逆序依据 Rust 局部变量 drop 顺序（推断，未实测） |
| 9 `Result` + `?`、`from_errno`、`to_result`、`from_err_ptr` | 证实 | `error.rs:101,123,434,463,509` | `from_errno` 越界是运行期 `pr_warn` + `EINVAL` |
| 10 分配带标志且可失败 | 证实 | `kbox.rs:25-31,256` | `kvec!` 宏硬编码 `GFP_KERNEL`（`kvec.rs:58-61`）；`GFP_KERNEL` 与原子上下文的匹配并未被类型系统强制 |
| 11 `// SAFETY:`、`# Safety`、`// INVARIANT:`、`# Invariants` 及 clippy 强制 | 部分证实 | `Makefile:496-498`；`coding-guidelines.rst:175-190,254` | `// SAFETY:` 与 `# Safety` 有 clippy lint；`INVARIANT:`/`# Invariants` **没有**对应 lint（只是约定）；clippy 需 `CLIPPY=1` 才跑 |
| 12 `UserSlice` 拆 reader/writer；`FromBytes`/`AsBytes` | 证实 | `uaccess.rs:147-195,337,531`；`transmute.rs:38,202` | TOCTOU 靠消费式 API 与文档，`UserSlice::new` 重复调用无机器检查 |
| 13 `Regulator<Enabled/Disabled>`、`Clk`、`GenDiskBuilder`、hrtimer 模式、`VmaNew`、`Io<SIZE>` | 部分证实 | `regulator.rs:48,53`；`hrtimer.rs:556`；`virt.rs:213`；`io.rs:522-531`；`clk.rs:129`；`gen_disk.rs:23` | **`Clk` 在 7.0 没有类型状态**（`prepare/enable` 都是 `&self`）；`GenDiskBuilder` 只是消费式 builder，不是类型状态；其余三项证实；新增 `Bounded`（`num/bounded.rs:230`） |
| 14 `module!` 宏 | 证实 | `rust/macros/module.rs:204-292` | 额外发现：key 顺序强制 |
| 15 `impl_has_work!` + `WorkItem::run`；`ListArc` | 证实 | `workqueue.rs:458,600`；`list/arc.rs:157,163` | `impl_has_work!` 使用面窄（3 个文件） |
| 16 nova-core `register!` | 部分证实 | `drivers/gpu/nova-core/regs/macros.rs:276`；`samples/rust/rust_driver_pci.rs:73` | 7.0 里 `register!` 仍是 nova-core 私有，样本里的 TODO 明说「once it has been moved out of nova-core」 |
| 17 FFI 三层隔离 | 部分证实 | `general-information.rst:70-104`；`rust/kernel/lib.rs:167-168` | 规则存在，但 `kernel::bindings` 是公开 re-export；非 binder 的驱动没用，binder 用 193 行，**无编译器强制** |
| 18 rustfmt、clippy 清单、`#[expect]`、文档测试即 KUnit | 证实 | `Makefile:476-501`；`coding-guidelines.rst:336-410`；`Kconfig.debug:3567` | 实际 `#[allow(` 59 行仍多于 `#[expect(` 33 行 |
| 19 通过「不提供」来强制 | 证实（部分仅文档层面） | `kbox.rs:27-31`；`lock.rs:254,288-290`；`uaccess.rs:100-146` | 不提供：无 flags 的分配、无 guard 的锁数据访问、对 `!Unpin` 数据的 `&mut`；不提供的「裸指针链表」靠 `unsafe trait ListItem`（`list.rs:293`）；但用户态缓冲重复读取只能文档警告 |

## 种子之外的发现

1. **`module!` 的 key 顺序与重复检查**（`rust/macros/module.rs:204-292`）：宏故意先乱序解析再统一校验，并在错误信息里直接给出正确顺序。对 harness 的启示：「写法唯一」可以靠让工具报错时带上「正确答案」达成，模型一次读错误信息即可自修。
2. **`Sealed` 封闭 trait 集合**：`DeviceContext`（`device.rs:541,596-598`）、`RegulatorState`（`regulator.rs:32-39`）、`HrTimerMode`（`hrtimer.rs:539-556`）都用私有 `Sealed` 限定实现者，保证状态集合是封闭枚举。可迁移到业务：状态类型封闭，防止出现未声明的状态。
3. **构建期断言依赖优化器**（`build_assert!`/`build_error!`，`rust/build_error.rs:20-24`，`lib/Kconfig.debug:3551`）：违例留下一个 `rust_build_error` 符号，链接失败；有逃生口 `RUST_BUILD_ASSERT_ALLOW`。它让「运行期也能调用、但常量时必须合法」的 API（如 `Io::read32`）成立，并有 `try_*` 作运行期对偶。
4. **双通道对偶：编译期版本 + `try_` 运行期版本**（`io.rs:350-530`、`bounded.rs:256,331,370`、`regs/macros.rs:540-560`）。同一个动作，常量输入走无失败版本，动态输入走 `Result` 版本；调用者选哪个由「值能否被编译期证明」决定。
5. **两段式 teardown：`unbind`（有设备句柄）+ `Drop`（无句柄）**（`platform.rs:228-246`、`driver.rs:185`）：把「需要设备」与「只是释放内存」拆给不同回调，并用 `post_unbind` 保证先 revoke 所有 devres 再 drop 驱动数据。可作为「补偿/收尾」形状的参照。
6. **`pin_init_scope`**（`rust/pin-init/src/lib.rs:1288`）：允许在产出初始化器之前先执行可失败的、带副作用的准备步骤（nova-core 与 pci 样本的 `probe` 都这样用，`nova-core/driver.rs:60`），且这些步骤的结果可被后续字段初始化使用。

## 本分区特别问题的回答

### Q1 对照表：C 约定 → Rust 类型化强制 → 违例被拒阶段

「阶段」从前到后：宏展开（M）、rustc 类型/借用检查（T）、const 求值（C）、构建/链接期 `build_assert`（B）、clippy（L，需 `CLIPPY=1`）、运行期（R）、仅评审（V）。「推断」表示依据语言语义，源码里没有 `compile_fail` 示例直接证明。

| C 里的约定 | Rust 的强制手段 | 违例被拒阶段 |
|---|---|---|
| ops 表可选槽位为 NULL | `#[vtable]` + `HAS_*`（`vtable.rs:20-96`） | 缺 `#[vtable]`：T；缺必填方法：T；调用默认体：B/链接 |
| 注册与注销成对 | `Registration<T>` + `PinnedDrop`（`driver.rs:171,238`） | 无法遗漏（类型上没有单独的 unregister 入口），无阶段需要拒 |
| init 失败 goto 回滚 | `pin_init!` drop guard（`pin-init/internal/src/init.rs:332-362`） | 漏写/重复字段：M/T；失败回滚：R 自动执行 |
| `of_device_id[]` 的 `driver_data` 强转 | `IdArray<T,U,N>`（`device_id.rs:71`） | 类型不符：T；构造非法：C |
| get/put 配对 | `ARef<T>` + `Drop`（`aref.rs:68`） | 少 put：不可能（drop 自动）；多 put：需 unsafe `dec_ref`，L（`undocumented_unsafe_blocks`）与 V |
| 数据与锁的对应关系写在注释 | `Lock<T,B>` 内含数据，经 `Guard` 访问（`lock.rs:106,200`） | 不拿锁访问：T（无入口）；guard 跨线程：T（`NotThreadSafe`）；`LockedBy` 拿错锁实例：R（panic） |
| 每个锁一个 lockdep class | `new_mutex!` → `static_lock_class!`（`sync.rs:140`） | 未用宏构造：T（构造函数需要 class 参数，推断） |
| 「只能在 probe 里调」 | `Device<Core>` 的 impl 块（`device.rs:559`、`pci.rs:448`） | T（方法在 `Device<Normal>` 上不存在，推断） |
| 「设备必须已绑定」 | `Device<Bound>`（`device.rs:588`；`irq/request.rs:39`） | T；跨设备误用：R（`Devres::access` 比较设备指针，`devres.rs:226`） |
| 解绑后访问 MMIO 资源 | `Devres<T>`/`Revocable<T>`（`devres.rs:112`） | 访问已撤销：R（`None`/`Err`） |
| 返回 errno / ERR_PTR | `Result<T,Error>` + `to_result`/`from_err_ptr`（`error.rs:434,463`） | 忽略错误：T/`must_use`；错误码越界：R（`pr_warn` + `EINVAL`，`error.rs:123`） |
| 分配要选 GFP | `KBox::new(x, flags)`（`kbox.rs:256`） | 缺 flags：T；`GFP_KERNEL` 用在原子上下文：未在类型层强制（R/V） |
| `copy_from_user` 二次读 TOCTOU | `UserSlice` 消费式 reader/writer（`uaccess.rs:147-195`） | 复用已消费 reader：T（推断）；重复 `UserSlice::new`：仅文档 |
| 结构体按字节读写要求无 padding | `unsafe trait FromBytes/AsBytes`（`transmute.rs:38,202`） | 未实现 trait：T；实现不合格：V + `// SAFETY:` L |
| `container_of` 反推 | `impl_has_work!`（`workqueue.rs:600-645`） | 字段类型不符：T |
| 对象不能同时挂两个链表 | `ListArc<T,ID>`（`list/arc.rs:157,163`） | 构造第二个 `ListArc`：T（不可 clone，推断）/R（`TryNewListArc`） |
| MMIO 偏移不越界 | `Io<SIZE>` + `build_assert!`（`io.rs:522-531`） | 常量越界：B（构建/链接）；动态越界：`try_*` 返回 `Err`（R） |
| 位域宽度正确 | `bitfield!` + `build_assert!`（`bitfield.rs:170-190`） | B |
| 电源/时钟状态机 | `Regulator<Enabled/Disabled>`（`regulator.rs:241-359`） | 非法转换：T |
| mmap 期间才能改 VMA 标志 | `VmaNew`（`virt.rs:213,245`） | T（`VmaRef` 无修改方法） |
| unsafe 要写理由 | `// SAFETY:` 与 clippy lint（`Makefile:496-498`） | L（未开 `CLIPPY=1` 则不检查；`CONFIG_WERROR` 时升格为错误） |
| unsafe 函数内部再 unsafe 操作 | `-Dunsafe_op_in_unsafe_fn`（`Makefile:481`） | T（rustc deny） |
| 豁免注释过期 | `#[expect]`（`coding-guidelines.rst:369-390`） | T（`unfulfilled_lint_expectations` 警告，`-Dwarnings` 时为错误） |
| 公共项必须有文档 | `-Wmissing_docs`、`-Wrustdoc::missing_crate_level_docs`（`Makefile:482,500`） | T（warn；WERROR 时 error） |
| 文档示例保持可运行 | doctest 作 KUnit（`Kconfig.debug:3567`） | R（KUnit 运行） |
| 驱动不得直接用 C 绑定 | 三层隔离（`general-information.rst:70-104`） | V（`kernel::bindings` 公开，无编译器强制） |
| 整数溢出 | `CONFIG_RUST_OVERFLOW_CHECKS`（默认 y，`Kconfig.debug:3536`；`Makefile:904`） | R（panic） |
| 禁止浮点 | `-Wclippy::float_arithmetic`（`Makefile:605`） | L |

### Q2 `samples/rust/rust_driver_platform.rs` 全文解剖（193 行）

标注：「形状」= 由形状决定、业务无选择；「槽位」= 驱动作者填；「可选」= 可省略。

| 行 | 内容 | 归属 |
|---|---|---|
| 1 | SPDX | 形状（每文件必备） |
| 3-63 | `//!` 模块文档：ACPI 测试步骤 | 可选（样本说明） |
| 65-80 | `use kernel::{...}`，垂直布局 + 尾随 `//` | 形状：导入风格由 `coding-guidelines.rst:41-110` 规定 |
| 82-84 | `struct SampleDriver { pdev: ARef<platform::Device> }` | 槽位：驱动私有数据；`ARef` 是形状的唯一合法持有方式（17.7） |
| 86 | `struct Info(u32);` | 槽位：每个 ID 行的私有信息类型（17.4） |
| 88-93 | `kernel::of_device_table!(OF_TABLE, MODULE_OF_TABLE, <SampleDriver as platform::Driver>::IdInfo, [...])` | 形状（宏名、四元参数、类型引用）+ 槽位（表行内容） |
| 95-100 | `kernel::acpi_device_table!(...)` | 同上；可选（不需要 ACPI 可不写） |
| 102 | `impl platform::Driver for SampleDriver {` | 形状：驱动 trait（17.2） |
| 103 | `type IdInfo = Info;` | 槽位（唯一一处类型选择） |
| 104-105 | `OF_ID_TABLE`/`ACPI_ID_TABLE` 关联常量 | 形状（常量名）+ 槽位（指向哪张表）；默认 `None` |
| 107-110 | `fn probe(pdev: &platform::Device<Core>, info: Option<&Self::IdInfo>) -> impl PinInit<Self, Error>` | 形状：签名固定，`Core` 上下文（17.3）、返回初始化器（17.6） |
| 111-121 | 日志、读 info、解析属性 | 槽位（业务逻辑）；`dev_dbg!`/`dev_info!`/`?` 是形状提供的工具（17.9） |
| 123 | `Ok(Self { pdev: pdev.into() })` | 槽位；返回的 `Self` 会被总线 `set_drvdata`（`platform.rs:95-109`），`pdev.into()` 把 `Core` 引用降成 `ARef<Normal>` |
| 127-179 | `impl SampleDriver { fn properties_parse(...) }` | 槽位（辅助函数，与形状无关）；展示 `fwnode.property_read::<T>(..).required_by(dev)?` 的类型化属性读取 |
| 181-185 | `impl Drop for SampleDriver { fn drop(&mut self) { dev_dbg!(..) } }` | 形状：teardown 位置固定为 `Drop`（无 `remove`）；`unbind` 未实现（可选） |
| 187-193 | `kernel::module_platform_driver! { type, name, authors, description, license }` | 形状：整个 module 的 init/exit/元数据由它生成（17.2、17.14） |

数一下：193 行里，驱动作者真正写的「决定」只有：私有数据结构（82-84）、`Info` 类型（86）、ID 表行（92、99）、`probe` 方法体（111-123）与辅助逻辑（127-179）。没有 `init`/`exit`、没有注册/注销、没有 goto、没有 `container_of`、没有手写 ID 表、没有手写锁类、没有 `remove`。

### Q3 Makefile 的 Rust lint 清单（`Makefile:476-501`，`rust_common_flags`）

**`-D`（deny）**
- `-Dnon_ascii_idents`
- `-Dunsafe_op_in_unsafe_fn`
- `CONFIG_WERROR` 或 `W=e` 时再加 `-Dwarnings`（`scripts/Makefile.warn:225`）

**`-W`（warn）**
- rustc：`-Wmissing_docs`、`-Wrust_2018_idioms`、`-Wunreachable_pub`
- clippy：`-Wclippy::all`、`as_ptr_cast_mut`、`as_underscore`、`cast_lossless`、`ignored_unit_patterns`、`mut_mut`、`needless_bitwise_bool`、`no_mangle_with_rust_abi`、`ptr_as_ptr`、`ptr_cast_constness`、`ref_as_ptr`、`undocumented_unsafe_blocks`、`unnecessary_safety_comment`、`unnecessary_safety_doc`
- rustdoc：`-Wrustdoc::missing_crate_level_docs`、`-Wrustdoc::unescaped_backticks`
- 仅内核（`Makefile:599-605`）：`-Wclippy::float_arithmetic`

**`-A`（allow）**：`-Astable_features`、`-Aunused_features`、`-Aclippy::needless_lifetimes`

其它相关标志：`--edition=2021`；`-Cpanic=abort`；`-Cdebug-assertions` 与 `-Coverflow-checks` 由 Kconfig 决定（`Makefile:903-904`，`RUST_OVERFLOW_CHECKS` 默认 y）；`.clippy.toml`：`msrv = "1.78.0"`、`check-private-items = true`、`disallowed-macros` 禁 `kernel::dbg`；`.rustfmt.toml`：`edition = "2021"`、`newline_style = "Unix"`。clippy 本身需 `make CLIPPY=1`（`general-information.rst:55-64`，且文档警告「Clippy may change code generation, thus it should not be enabled while building a production kernel」）。

**`Documentation/rust/coding-guidelines.rst` 规则清单**（章节 `:9` 风格、`:41` 导入、`:117` 注释、`:192` 文档、`:281` C FFI 类型、`:298` 命名、`:336` lint、`:481` 错误处理）：
1. 用 `rustfmt` 默认设置，4 空格缩进（`:12-23`）。
2. 导入采用垂直布局，每项一行，末项后加 `//` 以防 rustfmt 合并（`:41-110`）。
3. 普通注释也用 Markdown，句首大写、句末句号，包括 `// SAFETY:`、`// TODO:`（`:117-140`）。
4. 注释写实现细节，文档写给用户（`:140-` 起）。
5. 每个 `unsafe` 块前必须有 `// SAFETY:` 注释，说明为何不会触发 UB（`:175-190`、`:254-258`）。
6. `# Safety` 段写调用者/实现者契约；`// SAFETY:` 说明此处如何满足（`:184-190`、`:239`）。
7. 文档首段必须是一句话摘要；可能 panic 须写 `# Panics`，但 panic 应极少，应返回 `Result`（`:239-249`）。
8. 示例写在 `# Examples`；条目要链接（`:243-252`）。
9. 用 `srctree/` 前缀链接源码树内文件（`:262-278`）。
10. C 类型用 prelude 里的 `c_int` 等别名，勿用 `core::ffi`（`:281-297`）。
11. 命名遵循 Rust 习惯，但包装 C 概念时尽量与 C 同名，且模块路径取代前缀（`:298-335`）。
12. 优先 `#[expect]`，除非条件编译、宏内、跨架构等情形才用 `#[allow]`（`:369-480`）。
13. 错误处理遵循「Error codes in C and Rust」文档（`:481-487`）。

### Q4 unsafe 密度

方法：用 `find <dir> -name '*.rs'` 得文件清单，`xargs cat` 后分别统计：`all` = 含子串 `unsafe` 的行（含注释/文档）；`code` = 排除以 `//` 开头的行后含 `\bunsafe\b` 的行；`blocks` = `unsafe {` 出现次数。密度 = 次数 / 千行数（行数含注释与文档，Rust 文档行占比高，因此分母偏大，偏向低估代码密度）。

| 范围 | 文件数 | 行数 | `all` | `code` | `unsafe {` 块 | `all`/千行 | `code`/千行 | 块/千行 |
|---|---|---|---|---|---|---|---|---|
| `rust/kernel/` | 146 | 47,882 | 2,259 | 2,166 | 1,471 | 47.2 | 45.2 | 30.7 |
| `drivers/` | 71 | 22,954 | 299 | 292 | 175 | 13.0 | 12.7 | 7.6 |
| `samples/rust/` | 18 | 1,955 | 5 | 5 | 2 | 2.6 | 2.6 | 1.0 |

`rust/kernel/` 内部：`unsafe fn` 379、`unsafe impl` 279、`unsafe trait` 30；drivers 内 `unsafe fn` 39、`unsafe impl` 77。

`drivers/` 分项（`unsafe` 代码行 / 行数）：
- `drivers/android`（binder，18 个文件）：182 / 9,328 ≈ 19.5 每千行（集中在 `bindings::` 与指针操作，占 drivers 总量约 62%）；
- `drivers/gpu/nova-core`（36 个文件）：97 / 10,564 ≈ 9.2；
- `drivers/gpu/drm/nova`：0 / 212；`drivers/gpu/drm/tyr`：3 / 620（均为 `unsafe impl Send/Sync/AsBytes`）；
- `drivers/block`（rnull）：0 / 361；`drivers/net`（phy）：0 / 243；
- `drivers/cpufreq`：3 / 221（含 `cpu::from_cpu` 一处 `unsafe` 调用，`rcpufreq_dt.rs:62-66` 附近）；`drivers/pwm`：2 / 389（`unsafe impl Send/Sync`，注释说明是临时的，`pwm_th1520.rs:102-115`）。

`samples/rust/` 的 5 处：`rust_dma.rs:43,45`（`unsafe impl AsBytes/FromBytes`）、`:65`（`dma_set_mask_and_coherent`）、`rust_print_main.rs:110,115`（FFI 声明与调用）。

结论：`rust/kernel/` 的 unsafe 密度约为 drivers（含 binder）的 3.6 倍，为 drivers 去掉 binder 后的更高倍数；rnull、phy、drm/nova 三个典型实现者完全不含 unsafe。这正是三层隔离（17.16）的量化效果：unsafe 集中在抽象层，驱动层几乎没有。`// SAFETY:` 与 unsafe 站点基本 1:1（kernel crate 1805 对 1750 个块/impl；drivers 247 对 252）。

### Q5 7.0 里 Rust 的官方地位

仅引原文与位置，不加推断：
- `MAINTAINERS:23151-23163`：条目 `RUST`，`S:	Supported`（维护者 Miguel Ojeda，另有 8 位 reviewer，邮件列表 `rust-for-linux@vger.kernel.org`）。
- `init/Kconfig:2170-2192`：`config RUST` 的 prompt 为 `"Rust support"`，help 为「Enables Rust support in the kernel. This allows other Rust-related options, like drivers written in Rust, to be selected. It is also required to be able to load external kernel modules written in Rust. See Documentation/rust/ for more information. If unsure, say N.」。**没有 EXPERIMENTAL 字样。**
- `Documentation/process/programming-language.rst:34-45`：「The kernel has support for the Rust programming language under `CONFIG_RUST`. It is compiled with `rustc` under `--edition=2021`…… some unstable features are used in the kernel. Unstable features may change in the future, thus it is an important goal to reach a point where only stable features are used.」
- `Documentation/rust/index.rst`、`general-information.rst`、`arch-support.rst`：未出现 `experimental` 一词（`grep -n -i experiment Documentation/rust/*.rst` 只命中 `quick-start.rst:348`，说的是「Using GCC also works for some configurations, but it is very experimental」，指 gccrs 工具链而非 Rust 支持本身）。`arch-support.rst` 用 `MAINTAINERS` 的 `S` 值描述各架构支持程度（如 `arm64` 为 Maintained）。
- 个别驱动的 Kconfig 仍带限定语：`drivers/block/rnull/Kconfig`：`"Rust null block driver (Experimental)"`；`drivers/gpu/nova-core/Kconfig`：「This driver is work in progress and may not be functional.」，`default n`。
- 我没有在本树内找到「Rust 不再是实验性」之类的显式声明文字；上述事实只能说明：支持项本身在 Kconfig/MAINTAINERS 里不再标注实验，驱动级别仍有标注。

## 本分区最值得产品化的 3 个形状及理由

1. **17.1 vtable 槽位 trait + 17.4 编译期 ID 表（合并为「声明式槽位」）**：信号清晰（一个能力有多种实现，每种实现只覆盖部分钩子，运行期按 key 选实现），骨架/槽位分明，槽位与外部描述（接口规格表、渠道表）可一一对应；强制在 rustc/宏展开期，是 harness「一行写法只有一种」的最强证据（样本里 193 行驱动实际只有约 5 处决定）。业务可映射到「按 key 选择实现的注册表」「槽位上的权限钩子」两个现有空白。
2. **17.6 就地初始化与失败回滚（pin_init 的 drop guard 模型）**：直接对应 README 点名的「跨步骤补偿回滚」空白：每步成功登记撤销，失败逆序撤销，成功后统一丢弃；声明式、由引擎持有控制流，业务只写步骤。强制是宏展开期（缺字段/重复字段）+ 自动回滚。Java 里可落成「步骤返回 `AutoCloseable` 的 builder」。
3. **17.3 设备上下文类型状态（+17.8 的「证明即访问」）**：把「只能在某上下文调用」变成类型参数，且「持有 `&Device<Bound>` 即证明未撤销」把运行期检查降为零开销。对应业务里的「请求上下文/事务边界/租户有效性」，可填「对象生命周期」「多租户」空白。需注意落地到 Java 时类型状态表达力不如 Rust（无线性类型），可退化为「上下文对象的阶段子类型 + 构建期检查」。

## 未完成或没把握

- 没有构建、没有跑 clippy，所有「违例阶段」凡标「推断」者均基于语言语义，未用 `compile_fail` 示例证实。
- 17.5 的「`Lock::data` 为私有字段」与 17.13 的「`ListArc` 不可 clone」未逐行核对；binder 的 `LockedBy`/`ListArc` 使用面未计数。
- 17.16 中 nova-core 的 `bindings::` 命中是否指向 `kernel::bindings` 未打开其模块声明确认。
- `INVARIANT:`/`# Invariants` 的计数是 grep 字面量命中，未剔除文档示例里的出现。
- 7.0 与旧版的差异（probe 返回类型、`remove` 改名等）基于现状代码与注释推断，没有对照旧版源码。
