# Zone 10：资源框架与电源管理

> 范围：clk、regulator、gpio、pinctrl、regmap、runtime PM、genpd、phy、reset、interconnect、opp、nvmem、cpufreq、cpuidle、devfreq、thermal、mfd、leds、hwmon、iio、power_supply、watchdog、remoteproc、arm_scmi、DT binding 文档。
> 实际读过的核心文件（相对 linux-7.0 根）：include/linux/clk.h、clk-provider.h、drivers/clk/clk.c、clk-devres.c；include/linux/regulator/{consumer,driver,machine}.h、drivers/regulator/{core.c,devres.c,pca9450-regulator.c}；include/linux/gpio/*.h、drivers/gpio/{gpiolib.c,gpiolib-of.c}；drivers/base/{pinctrl.c,dd.c}；include/linux/{pm.h,pm_runtime.h,pm_domain.h,regmap.h,cpufreq.h,cpuidle.h,devfreq-governor.h,thermal.h,hwmon.h,watchdog.h,pm_opp.h,reset.h,reset-controller.h,interconnect-provider.h,nvmem-provider.h,leds.h,remoteproc.h,power_supply.h}；drivers/{base/power/runtime.c,pmdomain/core.c,base/regmap/regmap.c,cpufreq/cpufreq.c,cpuidle/governor.c,devfreq/devfreq.c,thermal/{thermal_core.c,thermal_core.h,gov_step_wise.c},opp/core.c,reset/core.c,interconnect/core.c,hwmon/hwmon.c,iio/industrialio-core.c,watchdog/*,mfd/mfd-core.c,firmware/arm_scmi/{driver.c,protocols.h,clock.c}}；Documentation/devicetree/bindings/{example-schema.yaml,writing-schema.rst,writing-bindings.rst}。
> 只浅读或未读：led-class.c、thermal_trip.c、cpufreq_governor.c、devfreq_dev_profile、remoteproc 状态机细节、Documentation/driver-api 各章。
> 计数命令统一为 `rg -c --no-messages -- '<模式>' drivers sound | awk -F: '{s+=$2} END{print s" files:"NR}'`，写作「次数/文件数」。rg 是子串匹配，会把更长的同前缀名字一并计入，已在条目里标注。
> 本文不贴源码，证据只给路径:行号加概括。

## 概览表

| # | 形状实例 | 一句话本质 | 最强证据 | 复现计数 | 置信度 |
|---|---|---|---|---|---|
| 1 | 注册期槽位合法性校验 | 注册函数检查回调组合，非法就拒绝加载 | drivers/cpufreq/cpufreq.c:2903-2923；drivers/regulator/core.c:6008-6035 | 7 个子系统（人工枚举） | 高 |
| 2 | 获取变体家族与规范 probe 序列 | 函数名后缀表达可选、获取即启用、批量、独占 | drivers/clk/clk-devres.c:75-98 | devm_clk_get_enabled 394/320 | 高 |
| 3 | 提供者/消费者/machine 分头文件 | 同一资源两套 API，头文件隔离 | include/linux/regulator/ 下三份头文件 | 8 个子系统 | 高 |
| 4 | 声明式能力表 | 驱动声明通道与属性，core 生成 sysfs | drivers/hwmon/hwmon.c:831-868 | HWMON_CHANNEL_INFO 416/166 | 高 |
| 5 | 描述符驱动的通用 ops | desc 里填寄存器，ops 里引用 core 的通用函数 | drivers/regulator/pca9450-regulator.c:79-87 | regulator_enable_regmap 342/145 | 中高 |
| 6 | 空对象式可选依赖 | 可选资源缺失得到 NULL，API 对 NULL 空操作 | drivers/clk/clk.c:1394-1400 | devm_gpiod_get_optional 747/572 | 高 |
| 7 | governor 注册（机制与策略分离） | 驱动给机制，governor 给策略，按名字切换 | include/linux/cpufreq.h:592-606 等四处 | 4 个接口，共 20 个左右实现 | 高 |
| 8 | 使用计数沿树传播 | 0 到 1 先启动父节点，1 到 0 后释放父节点 | drivers/clk/clk.c:1100-1147,1238-1272 | clk/regulator/genpd/phy/reset | 高 |
| 9 | runtime PM 计数与守卫 | usage_count 决定挂起，7.0 新增作用域守卫 | include/linux/pm_runtime.h:605-640 | resume_and_get 1112/639 | 高/中 |
| 10 | OPP 工作点表与顺序保证 | 升频先升压，降频后降压，由 core 保证 | drivers/opp/core.c:1323-1390 | opp 设置 91/41 | 中高 |
| 11 | regmap 声明式寄存器访问 | config 描述寄存器空间，bus 适配总线 | include/linux/regmap.h:408-458 | regmap_config 2204/1614 | 高 |
| 12 | thermal 阈值表与冷却绑定 | zone 带有序 trip 表，core 判穿越交 governor | drivers/thermal/thermal_core.c:470-490 | 76/66 | 中高 |
| 13 | 约束聚合 | 多消费者请求由 provider 的 aggregate 合并 | drivers/interconnect/core.c:271-300 | 85/39 | 高 |
| 14 | DT YAML schema 与回退 compatible | 硬件描述可校验，型号带回退串 | Documentation/devicetree/bindings/example-schema.yaml:37-60 | 5415 个 yaml | 高 |

## 形状实例

### 10.1 注册期槽位合法性校验

- **本质**：注册函数对回调组合做检查，非法组合直接返回 -EINVAL，让错误在加载时暴露。
- **骨架**：drivers/cpufreq/cpufreq.c:2903-2923，注册时检查必选回调、互斥回调、成对回调，并限制全局只有一个驱动。
- **槽位**：驱动填 ops 结构体，例如 include/linux/cpufreq.h:348-360 的 cpufreq_driver，其中 target 与 target_index 二选一。
- **不变式**：
  1. regulator 缺名字或缺 ops 就拒绝，drivers/regulator/core.c:6008-6011；
  2. 电压选择器型回调必须配 list_voltage，drivers/regulator/core.c:6025-6035；
  3. get_voltage 与 get_voltage_sel 不能并存，drivers/regulator/core.c:6019-6023；
  4. watchdog 缺 start，或缺 stop 又没声明硬件最大心跳就拒绝，drivers/watchdog/watchdog_core.c:249；
  5. hwmon 缺可见性回调或缺通道表就拒绝，drivers/hwmon/hwmon.c:1072；
  6. nvmem 读写回调都没有就拒绝，drivers/nvmem/core.c:908；
  7. SCMI 协议缺 instance_init 就拒绝，drivers/firmware/arm_scmi/driver.c:353-372。
- **强制手段**：运行期在加载或 probe 时检查，辅以 WARN_ON；没有静态检查。
- **典型实现者**：cpufreq 核心、regulator 核心、watchdog 核心。
- **复现计数**：7 个子系统，人工枚举，不是 rg 计数。
- **7.0 现状**：各子系统仍在追加新的成对约束，例如 cpufreq 的 adjust_perf 依赖 fast_switch。
- **业务类比**：定义对象在启动期 build 时检查槽位组合，失败即启动失败，对应 README 第 6 节的构建期报错原则。
- **置信度**：高。它是 core 掌握不变式最直接的机制。

### 10.2 获取变体家族与规范 probe 序列

- **本质**：获取函数名的后缀就是语义，一行完成获取、启用和注册自动回收。
- **骨架**：drivers/clk/clk-devres.c:22 是通用实现，各变体只是传入不同的获取、初始化、退出函数；drivers/clk/clk-devres.c:75-98 是启用型和可选启用型变体；drivers/regulator/devres.c:80-98 先启用再注册回收动作，失败则回滚。
- **槽位**：资源名字，以及 gpio 的初始方向标志，include/linux/gpio/consumer.h:42-57。
- **不变式**：
  1. 一直开着的时钟用启用型变体，include/linux/clk.h:598-616 说明解绑时自动关闭并释放；
  2. 硬件可以没有的资源用可选型，缺失返回 NULL，include/linux/clk.h:626-631；
  3. 多个同类资源用批量型，include/linux/clk.h:539-553；
  4. 独占与共享是类型级区分，include/linux/reset.h:29-44；
  5. 观察到的 probe 顺序（样本归纳，非文档规定）：电源、时钟、复位、寄存器、对外注册。证据 drivers/iio/adc/ad4134.c:346-370、388-395、439、446、472。
- **强制手段**：命名约定、返回值 must_check（include/linux/gpio/consumer.h:95）、devres 保证逆序释放。未找到专门规则文本。
- **典型实现者**：drivers/iio/adc/ad4134.c:346-472；drivers/iio/adc/mcp3911.c:726-756。
- **复现计数**：devm_clk_get_enabled 394/320；devm_clk_get_optional_enabled 101/80；devm_clk_get( 1739/1093；devm_clk_get_optional（含启用型）335/244；devm_regulator_get_enable（含可选型）221/152；devm_regulator_bulk_get_enable 54/50；devm_regulator_get( 426/323；devm_gpiod_get_optional 747/572；devm_gpiod_get( 506/341；devm_reset_control_get_exclusive 187/154；reset 可选独占 92/78；reset 共享 60/44。旧写法 clk_prepare_enable( 仍有 2623/1398。同时用到 clk 启用型和 regulator 启用型的文件 23 个，同时用到 reset 的 44 个。抽查 mcp3911.c:733、ad4134.c:388，均为真实调用。
- **7.0 现状**：新增读电压型 devm_regulator_get_enable_read_voltage（include/linux/regulator/consumer.h:167）、带速率的 clk 变体（include/linux/clk.h:686-707）、reset 的 deasserted 变体。趋势是继续合并获取与启用。
- **业务类比**：依赖获取：从注册表取下游客户端，并保证启动成功、关闭时逆序释放。填的是对象生命周期这一空白。
- **置信度**：高。规范序列来自样本归纳。

### 10.3 提供者、消费者、machine 分头文件

- **本质**：同一资源拆成互不引用的两面（提供者填 ops 注册，消费者按名字取句柄），无设备树的板级再有第三面 machine 静态表。
- **骨架**：core 持有名字解析、句柄生命周期与锁，例如 drivers/clk/clk.c:30-31 的两把锁；regulator 获取分三种类型，drivers/regulator/internal.h:69-71，分支在 drivers/regulator/core.c:2431-2460。
- **槽位**：clk 的 clk_ops，include/linux/clk-provider.h:234-269；regulator_ops，include/linux/regulator/driver.h:159-209；gpio_chip 回调，include/linux/gpio/driver.h:402-432；reset_control_ops，include/linux/reset-controller.h:18-23；phy_ops，include/linux/phy/phy.h:99-107；nvmem_config，include/linux/nvmem-provider.h:111-138。
- **不变式**：
  1. 提供者用 devm 注册函数，放在 probe 末尾；
  2. 消费者只拿不透明句柄，不碰 ops；
  3. 回调上下文有约束，clk 的 prepare 可睡眠、enable 在自旋锁内，drivers/clk/clk.c:1242；
  4. machine 面用静态表：include/linux/gpio/machine.h:43（查找表）、include/linux/regulator/machine.h:174 与 280（约束与初始数据）。
- **强制手段**：头文件隔离、lockdep、must_check。
- **典型实现者**：drivers/regulator/pca9450-regulator.c:1368；drivers/clk/clk-devres.c。
- **复现计数**：有分头文件的子系统：clk、regulator、gpio、pinctrl、reset、nvmem、interconnect、iio，共 8 个。提供者注册：devm_regulator_register 268/236；devm_clk_hw_register（子串，含 gate 等）431/199；devm_gpiochip_add_data 256/249；devm_reset_controller_register 79/76；devm_phy_create 192/176；devm_mfd_add_devices 118/94。machine 表使用：GPIO_LOOKUP 153/34；REGULATOR_SUPPLY( 135/37。
- **7.0 现状**：phy 只有一个头文件，说明分头不是硬规则；include/linux/gpio.h:5 自称遗留接口，整数编号被降级；gpio_chip 的 set 回调已返回 int，include/linux/gpio/driver.h:424。
- **业务类比**：一个能力同时需要「提供方注册」和「调用方按名取用」，两侧接口包分开；板级表对应无注册中心时的静态绑定。填的是按 key 选择实现的注册表这一空白。
- **置信度**：高。

### 10.4 声明式能力表（hwmon、iio、power_supply）

- **本质**：驱动用静态表声明有哪些通道和属性，core 遍历表生成 sysfs 并统一分发读写。
- **骨架**：hwmon 的 drivers/hwmon/hwmon.c:831-868 按位掩码逐位展开，对每个属性先问可见性回调，返回零则不建（drivers/hwmon/hwmon.c:526-528）；可读却无读回调、可写却无写回调则报错（drivers/hwmon/hwmon.c:530-534）。iio 的 drivers/iio/industrialio-core.c:1318-1387 对每个通道依次处理四个层级共八个掩码。
- **槽位**：hwmon 的通道宏与三个回调（读、写、可见性），include/linux/hwmon.h:417-430、440-447，示例 drivers/hwmon/lm75.c:553-559；iio 的 iio_chan_spec，include/linux/iio/iio.h:262-293，示例 drivers/iio/adc/mcp3911.c:435-447；power_supply 的属性数组与获取/设置回调，include/linux/power_supply.h:252-280，core 侧属性元数据表在 drivers/power/supply/power_supply_sysfs.c:149。
- **不变式**：
  1. 驱动里不直接创建 sysfs 属性；
  2. 属性命名由 core 模板决定；
  3. 可见性回调不得访问 probe 未完成的内部状态，include/linux/power_supply.h:274-277。
- **强制手段**：注册期返回错误（hwmon.c:530-534、1072）；旧注册接口运行时告警（drivers/hwmon/hwmon.c:1116）。
- **典型实现者**：drivers/hwmon/lm75.c；drivers/iio/adc/mcp3911.c。
- **复现计数**：HWMON_CHANNEL_INFO 416/166；hwmon with_info 注册 187/176，旧的 with_groups 115/105、裸 hwmon_device_register( 41/37；iio_chan_spec 2953/540；iio 注册 507/501；devm_power_supply_register 168/129。
- **7.0 现状**：hwmon 以 with_info 为准；power_supply 的可见性判断持有扩展读锁（power_supply_sysfs.c 的可见性函数内，本次未取得行号），属性表可被动态扩展。
- **业务类比**：字段元数据表：实体声明有哪些字段、读写权限、对当前租户是否可见，框架生成接口和校验。可见性回调就是槽位上的权限钩子，填该空白。
- **置信度**：高。

### 10.5 描述符驱动的通用 ops

- **本质**：提供者在 desc 里填寄存器地址、掩码和范围表，ops 里直接引用 core 提供的通用函数，自己不写逻辑。
- **骨架**：core 提供基于 regmap 的使能、电压选择、电压列表等通用实现，读取 desc 中的寄存器字段。
- **槽位**：drivers/regulator/pca9450-regulator.c:79-87 的 ops 全部指向通用函数；同文件 173 行起用线性范围宏填电压表，宏定义在 include/linux/regulator/driver.h:53。clk 的 gate、divider 同理，include/linux/clk-provider.h:610-622 的注册宏只需寄存器与位号。
- **不变式**：
  1. 电压获取的两种形式不能并存，drivers/regulator/core.c:6019-6023；
  2. 用选择器就必须提供列表回调，drivers/regulator/core.c:6025-6035。
- **强制手段**：注册期校验（见 10.1）。
- **典型实现者**：drivers/regulator/pca9450-regulator.c；drivers/regulator/fan53555.c:242 的 ops 表。
- **复现计数**：regulator_enable_regmap 342/145；regulator_set_voltage_sel_regmap 310/147。
- **7.0 现状**：通用 helper 持续累积；reset、pinctrl 是否同构未核对。
- **业务类比**：实体只是按配置映射到表字段时，由框架提供通用增删改查，贡献者只填映射表，特殊行为才覆盖回调。
- **置信度**：中高，仅 regulator 与 clk 两处有证据。

### 10.6 空对象式可选依赖

- **本质**：可选资源缺失时得到 NULL，所有消费 API 对 NULL 静默成功，调用代码无需分支。
- **骨架**：drivers/clk/clk.c:1394-1400，对 NULL 的使能直接返回成功；include/linux/clk.h:626-631 文档明确 NULL 是哑时钟。regulator 非可选获取在缺失时给哑 regulator 并告警，drivers/regulator/core.c:2440。gpio 的可选获取返回 NULL，include/linux/gpio/consumer.h:95。
- **槽位**：无，只需选对获取函数。
- **不变式**：
  1. 区分不存在（NULL，合法）与出错（错误指针，必须传播）；
  2. 延迟探测错误必须向上传播；
  3. regulator 的可选型语义不同，缺失时返回错误而不是 NULL（drivers/regulator/core.c:2431 起的分支按类型处理）。
- **强制手段**：must_check、评审。
- **复现计数**：devm_clk_get_optional 335/244；devm_gpiod_get_optional 747/572；devm_regulator_get_optional( 143/112；reset 可选型 92/78 加 42/39。
- **7.0 现状**：与获取即启用型合并。
- **业务类比**：空对象模式：可选下游缺失时给空实现。
- **置信度**：高（clk、gpio、reset）；regulator 语义不同已注明。

### 10.7 governor 注册（四个子系统对照）

- **本质**：驱动提供机制，governor 提供策略，按名字切换。
- **骨架**：core 持有注册表、名字查找和切换流程：cpufreq 注册 drivers/cpufreq/cpufreq.c:2520-2541，切换 814-846；cpuidle 注册 drivers/cpuidle/governor.c:79-98，切换 47-70；devfreq 注册 drivers/devfreq/devfreq.c:1266-1282；thermal 注册 drivers/thermal/thermal_core.c:119，切换 97。
- **槽位与对照**：

| 维度 | cpufreq | cpuidle | devfreq | thermal |
|---|---|---|---|---|
| 策略结构 | include/linux/cpufreq.h:592-606 | include/linux/cpuidle.h:290-304 | include/linux/devfreq-governor.h:67-76 | drivers/thermal/thermal_core.h:53-64 |
| 注册 | 函数加初始化宏 cpufreq.h:639-644 | 函数 | 函数及 devm 版 | 链接段表宏 thermal_core.h:198，启动时批量注册 thermal_core.c:234-240 |
| 选择 | sysfs 按名字 | rating 最高、内核参数或 sysfs（governor.c:93-98、sysfs.c:76-92） | sysfs（devfreq.c:1423） | zone 的 policy 属性（thermal_sysfs.c:195）或默认 governor |
| 主回调 | init/exit/start/stop/limits，无决策回调 | select 与 reflect | 目标频率与事件处理 | manage、trip_crossed、bind |
| 实现 | 6 个 | 4 个 | 5 个 | 5 个 |

- **不变式**：
  1. 名字唯一，cpufreq 重名返回忙，drivers/cpufreq/cpufreq.c:2532-2536，devfreq 重名报错，devfreq.c:1278-1283；
  2. governor 只能通过 core 函数影响硬件，例如 cpufreq.h:625、drivers/thermal/gov_step_wise.c:143；
  3. thermal 的 manage 要求持有 zone 锁，gov_step_wise.c:122。
- **强制手段**：重名检查、lockdep、模块引用计数（cpufreq.c:842）。
- **典型实现者**：drivers/cpufreq/cpufreq_ondemand.c:457；drivers/cpuidle/governors/menu.c:538；drivers/thermal/gov_step_wise.c:117-152。
- **复现计数**：cpuidle 注册 6/5，devfreq 注册 15/8，led trigger 注册 16/10；cpufreq 初始化宏在 6 个文件使用。
- **7.0 现状**：cpufreq 的 setpolicy 型驱动没有 governor，cpufreq.c:824 另走一条路径；thermal 用链接段表注册，是与其它三者不同之处。
- **业务类比**：定价、限流、路由等同一入口多策略、运行期按名切换的点，填规则表空白。
- **置信度**：高。devfreq 的 profile 与 cpufreq 公共基础设施未读。

### 10.8 使用计数沿树传播（clk、regulator、genpd）

- **本质**：每个节点持有自己的计数，0 到 1 时先递归启动父节点再启动自己，1 到 0 时先关自己再释放父节点。
- **骨架**：clk 两级计数：drivers/clk/clk.c:1100-1147 的 prepare 先递归父节点；1238-1272 的 enable 同理，且 1247 处对未 prepare 就 enable 告警。regulator：drivers/regulator/core.c:3123-3127 先启用上游供电，3166-3167 仅在消费者首次启用时增加 use_count。genpd：drivers/pmdomain/core.c:1059-1072 先给父域计数加一并递归上电。phy：drivers/phy/phy-core.c:238-248、322-329。reset：drivers/reset/core.c:43-60。
- **槽位**：提供者只实现单节点开关，不写计数、不管父节点。
- **不变式**：
  1. 父先子后，关闭顺序相反；
  2. 先 prepare 再 enable，反之告警；关闭仍被 enable 的节点告警，drivers/clk/clk.c:1061；
  3. 标记为关键的时钟，最后一次关闭告警，drivers/clk/clk.c:1051、1191；
  4. 同一消费者重复启用只计一次，drivers/regulator/core.c:3166；
  5. 睡眠锁与自旋锁分层，drivers/clk/clk.c:221-286。
- **强制手段**：lockdep 断言（clk.c:1104、1242）、WARN，无静态检查。
- **典型实现者**：drivers/clk/clk.c、drivers/regulator/core.c、drivers/pmdomain/core.c 本身，驱动里没有计数代码。
- **复现计数**：同构于 clk、regulator、genpd、phy、reset 五处。pm_genpd_init( 61/57；of_genpd_add_provider 64/55。
- **7.0 现状**：clk 的 prepare 路径联动 runtime PM，drivers/clk/clk.c:1110。
- **业务类比**：多级资源的启用链，启用子账户前先启用父账户；但内核计数是开关型，不是额度型。
- **置信度**：高。

### 10.9 runtime PM 计数与守卫

- **本质**：使用计数为零且无活跃子设备才允许挂起；获取释放成对；7.0 新增作用域守卫形式。
- **骨架**：drivers/base/power/runtime.c:271-282 依次判断错误态、禁用深度、使用计数、子设备计数；状态枚举 include/linux/pm.h:599-606。
- **槽位**：驱动填 dev_pm_ops；宏 include/linux/pm_runtime.h:38-41（运行期操作同时复用于系统睡眠）、include/linux/pm.h:338（运行期操作宏）、364-369（旧宏，已成别名）、473-474（按配置丢弃 ops 的指针宏）。
- **不变式**：
  1. 获取用 resume_and_get，其注释建议取代 get_sync，include/linux/pm_runtime.h:530-537；
  2. 释放用 put_autosuspend，它先更新最后忙时间，include/linux/pm_runtime.h:599-603；
  3. probe 内使能用 devm 版，include/linux/pm_runtime.h:99；
  4. 7.0 守卫：include/linux/pm_runtime.h:605-640 定义了普通守卫、条件守卫和四个 ACQUIRE 包装宏，示例 drivers/iio/adc/ad4062.c:865-866、drivers/i2c/busses/i2c-designware-master.c:299。
- **强制手段**：运行期检查、返回值 must_check。未见静态规则。
- **复现计数**：pm_runtime_resume_and_get 1112/639；pm_runtime_get_sync 1269/628；put_autosuspend 1175/450；devm_pm_runtime_enable 184/177；新宏 DEFINE_RUNTIME_DEV_PM_OPS 78/77，旧 SET_RUNTIME_PM_OPS 385/384，RUNTIME_PM_OPS( 695/694；pm_ptr( 574/529；守卫 ACQUIRE 11/4。
- **7.0 现状**：守卫刚进入，仅个位数文件采用，旧写法存量巨大，处于收敛中。
- **业务类比**：租约或事务的获取即作用域，离开自动释放，失败即不进入。
- **置信度**：高（计数语义），中（守卫推广趋势）。

### 10.10 OPP 工作点表与顺序保证

- **本质**：设备声明频率（加电压、带宽、级别）的工作点表，切换时 core 按升降方向决定先后顺序。
- **骨架**：drivers/opp/core.c:1323 判断升降；升频时 1328-1355 先设依赖 OPP、级别、带宽、电源，再在 1357 设时钟；降频时 1364-1387 先时钟后电源等。调用面 drivers/opp/core.c:1413-1469。
- **槽位**：设备树里的工作点表；配置结构体 include/linux/pm_opp.h:71-82，可替换时钟与电源的配置函数、指定名字、支持的硬件版本。
- **不变式**：
  1. 升频先升压，降频后降压，顺序只在 core 一处实现；
  2. 一个工作点的各项一起设置。
- **强制手段**：顺序集中在 core，驱动没有自行排序的机会；失败回滚未读。
- **典型实现者**：cpufreq 与 devfreq 驱动，本次只用计数。
- **复现计数**：dev_pm_opp_set_rate 与 set_opp 合计 91/41；加表函数 62/40；devm_pm_opp_set_config 7/5；cpufreq 的 target_index 赋值 42/42。
- **7.0 现状**：配置收拢到一个结构体，drivers/opp/core.c:2543；另有按 OPP 对象设置的入口，core.c:1481。
- **业务类比**：档位表驱动的联动调整，引擎按方向决定执行顺序。注意内核版本无补偿回滚，不能填补偿空白。
- **置信度**：中高。

### 10.11 regmap 声明式寄存器访问

- **本质**：配置结构体描述寄存器空间，bus 结构体适配总线，上层统一读写。
- **骨架**：drivers/base/regmap/regmap.c:74-99、127-173，按可读、可写、易变等表判定每次访问；缓存类型是可替换策略，include/linux/regmap.h:69-74。
- **槽位**：配置 include/linux/regmap.h:408-458（位宽、最大寄存器、读写表、默认值、缓存类型）；总线 611-630；位域 1437-1449；中断芯片 1707，通用处理在 drivers/base/regmap/regmap-irq.c:448，注册 1082。
- **不变式**：
  1. 表外寄存器的访问被 core 拒绝；
  2. 易变寄存器旁路缓存；
  3. 总线类型决定初始化函数。
- **强制手段**：运行期检查；有 regmap-kunit.c 测试文件（未读）。
- **典型实现者**：drivers/iio/adc/ad4134.c:446；drivers/regulator/pca9450-regulator.c。
- **复现计数**：regmap_config 2204/1614；各总线初始化合计 1318/1188（i2c 731/692、mmio 378/334、spi 141/135）；devm_regmap_field_alloc 227/74；devm_regmap_add_irq_chip 80/63；regmap_irq_chip 201/86。REG_FIELD( 3780/94 偏高，疑含同名私有宏，未排除。
- **7.0 现状**：缓存新增 maple 与 flat_s 两种，include/linux/regmap.h:73-74。
- **业务类比**：数据字典驱动的字段访问层：字段位置、读写权限、易变性集中声明，读写走统一入口。
- **置信度**：高。

### 10.12 thermal 阈值表与冷却绑定

- **本质**：zone 注册时给一张带类型与迟滞的温度阈值表，core 每次更新温度判定穿越，交给 governor 驱动绑定的冷却设备。
- **骨架**：drivers/thermal/thermal_core.c:611 是更新入口；470-490 处理上穿：passive 计数加一，hot 或 critical 走 405-413 的专门处理；阈值按温度排序，416-433。
- **槽位**：阈值结构 include/linux/thermal.h:72-78，类型枚举 include/uapi/linux/thermal.h:14-19；zone 回调 include/linux/thermal.h:95-112（取温度必选）；冷却设备回调 114-121。
- **不变式**：
  1. 注册必须有取温度回调，带阈值数就必须带阈值表，drivers/thermal/thermal_core.c:1533-1539；
  2. critical 与 hot 不由 governor 处理，drivers/thermal/gov_step_wise.c:134-137；
  3. 升级顺序由温度排序决定，类型决定动作，不是类型枚举逐级升级。
- **强制手段**：注册期校验、锁断言、tracepoint。
- **典型实现者**：drivers/thermal/gov_step_wise.c:117-152；设备树注册入口 include/linux/thermal.h:196。
- **复现计数**：zone 注册合计 76/66；设备树注册 53/50；设备树冷却设备注册 18/16。
- **7.0 现状**：trip 以描述结构维护，含排序链表与阈值缓存；thermal_trip.c 未读。
- **业务类比**：阈值分级响应：指标超过告警、降级、熔断阈值触发不同动作，迟滞防抖。填规则表空白。
- **置信度**：中高。

### 10.13 约束聚合（interconnect、regulator）

- **本质**：多个消费者各自声明需求，provider 的聚合规则合并后再下发。
- **骨架**：drivers/interconnect/core.c:271-300 逐个请求调用 provider 聚合回调，未启用请求按零计，启动期用初始值作下限；默认实现在 332-339（平均带宽求和，峰值取最大）；设置带宽在 icc_bw_lock 下执行，707-739。regulator：drivers/regulator/core.c:474-503 取所有消费者最小值的最大者与最大值的最小者，交集为空则报错，没声明的消费者视为无要求。
- **槽位**：include/linux/interconnect-provider.h:60-75 的 set、aggregate、pre_aggregate、get_bw。
- **不变式**：
  1. 聚合在锁内进行；
  2. provider 的 set 只见聚合结果；
  3. 冲突在 core 层报错。
- **强制手段**：互斥锁、错误返回。
- **典型实现者**：drivers/interconnect/core.c；带自定义聚合的 provider 本次只统计。
- **复现计数**：interconnect 相关函数合计 85/39；icc_std_aggregate 10/8；devm_of_icc_get 29/21。
- **7.0 现状**：OPP 可携带带宽并联动设置。
- **业务类比**：配额与容量预占：各业务线提请求，聚合规则由配置决定，下游只看合并结果。填配额与背压空白。
- **置信度**：高（interconnect），中（regulator 类比）。

### 10.14 DT YAML schema 与回退 compatible

- **本质**：硬件描述写成可校验的 schema，型号字符串带回退串表达版本演进。
- **骨架**：Documentation/devicetree/bindings/writing-schema.rst:213-225 说明两个校验目标；example-schema.yaml:37-60 展示具体型号在前、回退串在后的写法。
- **槽位**：属性表、必填项（example-schema.yaml:214）、额外属性约束（example-schema.yaml:181-200）、示例。
- **不变式**：
  1. 设备相同或为超集时使用回退串，Documentation/devicetree/bindings/writing-bindings.rst:55；
  2. 子节点必须声明额外属性策略，example-schema.yaml:181；
  3. 示例必须通过校验。
- **强制手段**：校验工具链；有错误的 binding 在板级校验中被跳过，writing-schema.rst:225。
- **典型实现者**：任一 bindings 下 yaml。
- **复现计数**：yaml 文件 5415；含额外或未求值属性约束 5415；含示例 4977；含必填项 5038；含多串 items 写法 1119。
- **7.0 现状**：全量 yaml 化，校验是门禁。
- **业务类比**：接口与配置规格用可校验 schema 表达，版本用具体型号加通用回退。填对外接口版本演进空白。
- **置信度**：高。

## 种子假设核对

| 种子 | 结论 | 证据 | 说明 |
|---|---|---|---|
| 1 provider/consumer 双面 | 证实 | include/linux/clk-provider.h:234；include/linux/regulator/consumer.h:159-167 | 8 个子系统分头文件；phy 例外 |
| 2 计数沿树传播 | 证实 | drivers/clk/clk.c:1100-1147、1238-1272 | 见 10.8 |
| 3 get 变体家族 | 证实 | drivers/clk/clk-devres.c:75-98 | 见 10.2 |
| 4 regmap 声明式 | 证实 | include/linux/regmap.h:408-458、611、1437、1707 | 见 10.11 |
| 5 runtime PM 与新写法 | 证实 | include/linux/pm_runtime.h:605-640 | 7.0 有守卫与 ACQUIRE 包装，采用仍少；旧宏仍大量存在 |
| 6 governor 注册 | 部分证实 | include/linux/cpufreq.h:592-606 | cpufreq governor 没有决策回调；thermal 用链接段表注册；setpolicy 型驱动无 governor |
| 7 thermal 阈值逐级升级 | 部分证实 | drivers/thermal/thermal_core.c:470-490；gov_step_wise.c:134-137 | 升级顺序靠温度排序，类型决定动作 |
| 8 OPP 顺序 | 证实 | drivers/opp/core.c:1323-1390 | 升降顺序对称实现；还含级别、带宽与依赖 OPP |
| 9 声明式通道 | 证实 | drivers/hwmon/hwmon.c:831-868；drivers/iio/industrialio-core.c:1318-1387 | power_supply 以属性数组加元数据表实现 |
| 10 mfd_cell | 证实 | include/linux/mfd/core.h:66-96；drivers/mfd/mfd-core.c:345-391 | 层级逆序移除；本次未读具体驱动 |
| 11 pinctrl 状态表 | 部分证实 | drivers/base/pinctrl.c:23-77；drivers/base/dd.c:698-701 | core 只在 probe 前自动应用 default 或 init；睡眠态由驱动调用（drivers/base 与 pm 头下未见自动切换） |
| 12 gpiod 不透明句柄与 quirk 表 | 证实 | drivers/gpio/gpiolib-of.c:698-728；include/linux/gpio.h:5 | quirk 是函数指针数组，含重命名、mt2701、trigger 三类；整数编号已标遗留 |
| 13 DT YAML 与回退 | 证实 | example-schema.yaml:37-60 | 见 10.14 |
| 14 SCMI 协议注册与版本协商 | 证实但不构成形状 | drivers/firmware/arm_scmi/protocols.h:344-363；driver.c:2150-2180 | 仅 SCMI 一处 |
| 15 watchdog 兜底 | 证实 | drivers/watchdog/watchdog_dev.c:76-97、163-169；watchdog_core.c:249 | 没有 ping 用 start 代替；没有 stop 须声明硬件最大心跳 |
| 16 reset 共享与独占计数 | 证实 | drivers/reset/core.c:43-60、334-356；include/linux/reset.h:29-44 | 共享线用触发计数与解除计数，且二者互斥使用会告警（reset/core.c:453-454） |
| 17 interconnect 聚合 | 证实 | drivers/interconnect/core.c:271-300 | 见 10.13 |
| 18 remoteproc 状态机 | 部分证实 | include/linux/remoteproc.h:428-437；drivers/remoteproc/remoteproc_core.c:1859-1880 | 有七态枚举与崩溃处理工作项，但本次未读转换规则，不判定为严格状态机 |

## 种子之外的发现

- **注册期槽位合法性校验**（10.1）：7 个子系统同构，是支撑「core 掌握不变式」的最直接机制，可直接对应 builder 的 build 阶段校验。
- **描述符驱动的通用 ops**（10.5）：desc 填寄存器，ops 引用通用函数，贡献者几乎不写逻辑。
- **空对象式可选依赖**（10.6）：NULL 句柄上的 API 为空操作，消除分支。
- **板级机器表**（10.3）：无注册中心时用静态表绑定，不改消费者 API。
- **链接段表注册**：thermal governor 用链接段表在启动时批量注册（drivers/thermal/thermal_core.h:185-198），不需要初始化函数；另有 CLK_OF_DECLARE 556/211 的同类用法，未深读，建议其它分区印证。
- **devres 动作栈**：devm_add_action_or_reset( 950/701，任何资源都能挂逆序回收动作，是 10.2 的底座。

## 本分区特别问题的回答

1. **consumer 侧唯一写法**：probe 内按「电源、时钟、复位、引脚默认态（由 core 在 probe 前已应用）、寄存器、对外注册」获取，全部用 devm 变体且不写 remove。电源用获取并启用型，时钟用获取并启用型，可选资源用可选型，reset 用 deasserted 变体。证据 drivers/iio/adc/ad4134.c:346-472。使用量见 10.2：clk 启用型 394（可选启用型 101），regulator 启用型 221、批量 54，gpiod 可选型 747，reset 独占 187。该序列是样本归纳，非文档规定。
2. **分头文件的子系统**：clk、regulator、gpio、pinctrl、reset、nvmem、interconnect、iio 共 8 个（pinctrl 头文件含 consumer 与 machine）；phy 与 thermal 未分。
3. **四个 governor 对照表**：见 10.7。
4. **声明式通道表示例**：hwmon 的 drivers/hwmon/lm75.c:553-559 声明温度通道的属性位集；core 的 drivers/hwmon/hwmon.c:831-868 逐位展开，用 512-563 生成属性、问可见性回调确定权限，所有属性共用统一的读写分发函数。iio 的 mcp3911.c:435-447 与 industrialio-core.c:1318-1387 同理。

## 本分区最值得产品化的 3 个形状及理由

1. **注册期槽位合法性校验**：成本最低、通用性最强，可直接成为每个形状 builder 的 build 阶段规则，并能把「偏离被机器拒绝」落地。
2. **governor 注册（机制与策略分离，按名字切换）**：对应业务里的定价、限流、路由策略，填「按 key 选择实现的注册表」和「规则表」两个空白。
3. **声明式能力表加可见性钩子**：字段或能力由表声明，框架生成接口并分发，可见性钩子天然是槽位上的权限钩子，填「槽位权限」空白。

次选：获取变体家族加 devres 动作栈（填对象生命周期），约束聚合（填配额与背压）。

## 未完成部分

- 未读：led-class.c、thermal_trip.c、cpufreq_governor.c、cpufreq_ondemand.c 正文、devfreq profile、remoteproc 转换规则、Documentation/driver-api 各章正文。
- 未单独成条目：mfd 分解表、pinctrl 自动绑定、watchdog 兜底、SCMI 版本协商，只在种子核对表中记录结论和证据。
- 约束聚合在 regulator 一侧的类比、genpd 的 QoS 聚合只有 grep 命中，未读全文。
- REG_FIELD( 计数疑似偏高。
- 无小节因拦截被跳过。

