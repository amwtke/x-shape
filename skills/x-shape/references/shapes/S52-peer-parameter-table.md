<!-- 由 tools/build_skill.py 从 shapes/S52-peer-parameter-table.md 生成，不要手改。原文：https://github.com/amwtke/x-shape/blob/master/shapes/S52-peer-parameter-table.md -->

# S52 对接方参数表（Peer Parameter Table）

> **一句话**：一行是一个对接方的整套接入参数，各家走同一份流程代码，新接一家只加一行。
> **属于**：[X03 表驱动](X03-table-driven.md)｜**填补的空白**：—（S05 只给少数对象记行为标志；S02 一行挂一段实现；S28 一行是一个字段。这里每个对接方都有一行，行里是参数，没有行就接不进来）｜**证据**：内核 8 处独立子系统（显示面板、SPI NOR 闪存、EEPROM、串口、SATA 控制器、温度传感器、CPU 空闲状态、交换芯片）。「一行一套参数、按键取行」各处都有；「整行校验」只有面板、EEPROM 等做了一部分；「通用代码不认型号」多处有违例。置信度 中
> **来源笔记**：2026-12-25 对照 Spring Security、Spring Boot 源码时归出（`archs/spring-security/x3/S52-counterparty-table.md`，实例 `archs/spring-security/x3/cases/Z20-01.md`、`archs/spring-boot/x3/cases/Z23-05.md`），再回 Linux 7.0 源码找到对应做法后升格

## 1. 什么时候用

- 业务文档写「接入多家身份提供方，各家只是地址、编号和密钥不同」。
- 写「一个支付渠道一套参数，新渠道上线只做配置」。
- 写「开放平台上每个客户端应用登记回调地址、可用范围、令牌有效期」。
- 写「新开一个门店（租户）只配一份参数，系统不改代码」。
- 写「常见的几家给好预置值，使用者只填账号和密钥」。
- 写「没登记过的来源一律拒绝」。

**不适用的情况，以及容易混淆的构形**

- 各家有一段不同的做法要写代码：用 **S02 注册与匹配表**。问一句：新接一家要不要写代码？要写就是 S02，只填值就是本卡。
- 大多数对象照通用做法走，只有少数几个要特殊处理：用 **S05 例外表**。问一句：这个对象在表里没有行，还能不能办业务？能办是 S05，不能办是本卡。
- 表里一行描述一个字段（名字、类型、范围）：用 **S28 声明式字段表**。问一句：一行说的是一个字段还是一个对接方？本卡一行是一个对接方，列才是字段；列的定义常用 S28 来声明和校验。
- 同一项设置几层都能给，要定听谁的：用 **S50 分层取值**。问一句：同一个值会不会有两个来源？预置行加使用者覆盖时，本卡和 S50 一起用。
- 各家发来的格式不一样，要先翻成统一格式：用 **S07 中立中间表示**。问一句：收进来的东西要不要先翻译才能走流程？本卡的前提是各家流程和格式相同。
- 一行是一个对外提供的操作（接口路径、权限、是否幂等）：用 **S24 操作定义表**。问一句：键指的是「我方的一个动作」还是「对面的一家」？

## 2. 构形

### 框架这边：固定的流程（业务代码不能改）

1. 行的结构只定义一次：有哪些列、类型、哪些必填、不填时的缺省。
2. 所有行放进一张表，装表时查键唯一。
3. 对接方接入（绑定）时按键取行。查不到就拒绝接入，不套别家的行。
4. 有使用者覆盖时，复制一份预置行，在副本上盖；预置行不动。
5. 对最终的整行做校验，通过了才启用。
6. 通用流程只读行里的参数走完业务。
7. 启用后的行是只读的；要改参数就装一张新表或换整行。

### 业务这边：要填的扩展点

| 扩展点 | 含义 | 必填 | 缺省时引擎怎么做 | 调用时机与上下文 |
|---|---|---|---|---|
| 列定义 | 名字、类型、取值范围、是否必填、缺省 | 是 | 没定义的列名拒绝 | 启动时 |
| 行 | 键加一套参数值 | 是 | 没有行就接不进来 | 装表时 |
| 键的取法 | 从请求里认出是哪一家 | 是 | 认不出按查不到处理 | 每次接入 |
| 行校验 | 几列之间的搭配 | 否 | 只查单列的类型、范围、必填 | 装表时，覆盖之后 |
| 预置行 | 常见几家的公开参数 | 否 | 使用者整行自己填 | 装表时作底稿 |

### 设计旋钮

- **键是什么**。设备树里的 `compatible` 字符串（面板，`drivers/gpu/drm/panel/panel-simple.c:5104`）、硬件报上来的产品号（交换芯片比 `prod_num`，`drivers/net/dsa/mv88e6xxx/chip.c:6517`）、CPU 型号（`x86_match_cpu`，`drivers/idle/intel_idle.c:2615`）、类型编号直接当下标（`uart_config[port->type]`，`drivers/tty/serial/8250/8250_port.c:1187`）。业务里对应接入编号、来源域名、回调路径里的一段。
- **表是编进去的还是运行中能加行**。本卡这几处的表都编在代码里（按配置现拼一行的例外见第 4 节）。PCI 驱动能在运行中经 `new_id_store` 加键；驱动带静态表时，附带的参数值只能取自表里已有的（`driver_data == ids->driver_data`，`drivers/pci/pci-driver.c:230`），没带就不查。
- **查不到怎么办**。多数返回错误，也有兜底：SPI NOR 在芯片自带参数描述时套通用行（`spi_nor_generic_flash`，`drivers/mtd/spi-nor/core.c:2003-2007`）；SATA 匹配表末尾按设备类别给通用行（`PCI_CLASS_STORAGE_SATA_AHCI`，`drivers/ata/ahci.c:659`）；CPU 空闲对带 MWAIT 的其它 Intel 型号改用固件给的状态表（`intel_mwait_ids`，`drivers/idle/intel_idle.c:2622`）。业务里只有对方按标准协议办事、参数报得全时才能兜底，而且要显式声明。
- **校验放在哪**。EEPROM 在探测时查并拒绝（`AT24_FLAG_SERIAL`，`drivers/misc/eeprom/at24.c:675-677`），面板的搭配检查只告警（`WARN_ON`，`drivers/gpu/drm/panel/panel-simple.c:639-641`）。业务里放在装表时，不过就不启用。

### 落地时要定的事

这些事的机器检查描述见 [formal/X03-table-driven.md](https://github.com/amwtke/x-shape/blob/master/formal/X03-table-driven.md)。

| 要定的事或要补的要求 | 类别 |
|---|---|
| 表放哪里：随代码发布、配置文件、数据库。后两种能不停机加一家，但要整表校验后再启用，改动要有审批和记录 | 状态存放 |
| 进程中途没了：表可以重新装；装表来源挂着时，是拒绝启动还是用上次落盘的那张（落盘要处理过旧和秘密）。用落盘的表时，新表先落盘、后启用；来源挂着时不能退到更旧的表（包括随程序带的初始表），否则已经下线的对接方又接得进来 | 崩溃恢复 |
| 在途业务跨了换表：进来时取一份行引用用到底；单据要能复算的，记下行的版本号。和数据库事务一起时，事务内只认这一份引用。内存里的行引用只够在同一个进程里办完的请求：回调会落到别的实例、或隔着重启的，单据上记行的版本号，旧版本的行留到这些请求办完；做不到就在行已变或已删时明确拒绝，不能按键重新取行接着办 | 事务 |
| 多个实例：各自装表有先后，一段时间里新的一家在这台认得、在那台不认得。能否容忍；不能就先下发、全部就绪后再放流量 | 多实例 |
| 对接方下线：删行后在途的请求和迟到的回调，是照旧用旧行办完，还是拒绝并转人工 | 生命周期 |
| 换密钥：一行挂新旧两个引用多久，由谁摘掉旧的 | 安全 |

## 3. 唯一写法规则

| 编号 | 规则 | 内核证据 | 内核里谁来检查 |
|---|---|---|---|
| R1 | 行的结构只定义一次，哪些列可以不填、不填取什么写明在读行的地方 | `struct panel_desc`（`drivers/gpu/drm/panel/panel-simple.c:49`）、`struct serial8250_config`（`drivers/tty/serial/8250/8250.h:67`）；闪存行的 `page_size` 为 0 时取缺省（`SPI_NOR_DEFAULT_PAGE_SIZE`，`drivers/mtd/spi-nor/core.c:3051`） | 编译期查类型；必填与否仅约定 |
| R2 | 表集中放，按键取行的代码只有一份 | 表集中：`uart_config`（`drivers/tty/serial/8250/8250_port.c:45`）、`ahci_port_info`（`drivers/ata/ahci.c:127`）。取行只有一份：交换芯片的 `mv88e6xxx_lookup_info`（`drivers/net/dsa/mv88e6xxx/chip.c:6512`）。串口没做到，按下标取 `uart_config` 的写法散在多处 | 仅约定 |
| R3 | 键唯一，重了要在装表时报出来 | 运行中加键的简写形式查重，返回 `-EEXIST`（`drivers/pci/pci-driver.c:217`）。静态表这边没见查重：设备树匹配只在 `score > best_score` 时换人，同分取先出现的（`drivers/of/base.c:1132-1133`）；按下标写两次会被静默盖掉，内核缺省构建（不带 `W=1`）用 `-Wno-override-init` 关掉了告警（`scripts/Makefile.warn:140`） | 基本仅约定 |
| R4 | 查不到行就拒绝接入，不套别家的行 | 面板返回 `-ENODEV`（`drivers/gpu/drm/panel/panel-simple.c:584-585`）；EEPROM 取不到 `cdata` 返回 `-ENODEV`（`drivers/misc/eeprom/at24.c:616-618`）；交换芯片查不到返回 `-ENODEV`（`drivers/net/dsa/mv88e6xxx/chip.c:6540-6541`） | 返回错误码 |
| R5 | 整行校验通过才启用，几列的搭配也查，覆盖之后的值一起查 | EEPROM 序列号与 MAC 两个标志同时置位则拒绝（`AT24_FLAG_MAC`，`drivers/misc/eeprom/at24.c:675`），配置给的 `page_size` 为 0 也拒绝（`drivers/misc/eeprom/at24.c:660-661`）；面板对 LVDS 的总线格式和位深做搭配检查（`bpc`，`drivers/gpu/drm/panel/panel-simple.c:642-643`），只告警。这段检查排在设备树覆盖总线格式（`panel_simple_override_nondefault_lvds_datamapping`，`drivers/gpu/drm/panel/panel-simple.c:717`）之前，覆盖后的值不再查 | 探测时，只查部分列；「一次报全」是**迁移新增**的要求 |
| R6 | 通用流程只读行里的参数，不比较对接方的名字、型号或类型编号 | 温度芯片写限值时只看 `resolution_limits`（`drivers/hwmon/lm75.c:444`），要不要申请告警中断只看 `params->alarm`（`drivers/hwmon/lm75.c:762`） | 仅约定。违例见第 4 节 |
| R7 | 行是只读数据；某个实例要改就复制出副本改 | 表多是 `static const`；SATA 先把行抄进局部变量 `pi`（`ahci_port_info[board_id]`，`drivers/ata/ahci.c:1894`）；面板改位深时先 `devm_kmemdup` 一份再改（`drivers/gpu/drm/panel/panel-simple.c:565-571`） | 编译期（`const`） |
| R8 | 使用者可以覆盖预置行时，覆盖走固定的入口，按固定次序取值 | EEPROM 的 `size` 属性给了就用它，没给才用行里的 `byte_len`（`drivers/misc/eeprom/at24.c:653-655`）；串口打开时只在 `fifosize` 还空着时从行里取（`drivers/tty/serial/8250/8250_port.c:2254-2255`），自动识别时则直接写行里的值（`uart_config`，`drivers/tty/serial/8250/8250_port.c:1185`） | 仅约定；次序按 **S50** |
| R9 | 行里不放代码。差异能说成参数就加一个有名字的参数或标志；某一家非要自己的代码，这类对接方改用 S02 | 无函数的行：`struct lm75_params`（`drivers/hwmon/lm75.c:86`）。混入函数的行：`read_post`（`drivers/misc/eeprom/at24.c:122`）、`port_ops`（`include/linux/libata.h:1060`） | 仅约定。内核里常见行里带回调，并没有守这条；本卡把这种情况划到 S02，比内核严 |
| R10 | 运行中加对接方要过同样的检查；只登记键时，参数只能指向审过的预置 | `new_id_store` 拒绝表里没有的 `driver_data`（`drivers/pci/pci-driver.c:225-237`），驱动没带静态表时不查 | 运行期返回 `-EINVAL` |
| R11 | 密钥、口令不写进行里，只放引用名；打印整行时看不到明文 | 本卡看过的参数表里没有对应物 | **迁移新增**。依据 `archs/spring-security/x3/S52-counterparty-table.md` |
| R12 | 表来自配置或数据库时，整表查完、错误一次报全，通过后整张换上；刷新不过保留旧表 | 这几张表随代码编译，没见整表检查后换上的对应物 | **迁移新增** |
| R13 | 删行只挡之后的接入；在途请求用进来时取到的那一行办完，或者明确拒绝，二选一写明 | `remove_id_store` 只把动态键从链表摘掉（`list_del`，`drivers/pci/pci-driver.c:280`）；在途请求和迟到回调没有对应物 | **迁移新增** |

## 4. 内核实例
<!-- example:begin -->
源码走读（框架的固定流程、一个实现者写了什么、写错了谁来拦；代码逐字摘录并经脚本核对）：[examples/S52-peer-parameter-table.md](https://github.com/amwtke/x-shape/blob/master/shapes/examples/S52-peer-parameter-table.md)
<!-- example:end -->


匹配表对不上时，总线一般不会调用驱动的探测函数；下表说的拒绝是驱动或引擎自己又挡的一道。

| 子系统 | 引擎在哪 | 扩展点是什么（行、表、键） | 有固定流程的哪几步 | 缺哪几步 |
|---|---|---|---|---|
| 显示面板 | `panel_simple_probe`（`drivers/gpu/drm/panel/panel-simple.c:612`） | 行 `panel_desc`：时序、位深、尺寸、延时、总线格式，无函数；表是匹配表的 `.data`（`platform_of_match`，`drivers/gpu/drm/panel/panel-simple.c:5102`），键是 `compatible` | 1、3、4、6、7；5 查搭配（在覆盖之前） | 2 不查重键；5 多为告警 |
| SPI NOR 闪存 | `spi_nor_get_flash_info`（`drivers/mtd/spi-nor/core.c:3423`） | 行 `flash_info`（`drivers/mtd/spi-nor/core.h:515`）：编号、容量、扇区、标志，可挂 `fixups` 函数；表按厂商分（`winbond_nor_parts`，`drivers/mtd/spi-nor/winbond.c:149`）；按 `memcmp` 比编号（`drivers/mtd/spi-nor/core.c:1973`） | 1、3（有通用行这个例外）、7；5 只查页大小（`is_power_of_2`，`drivers/mtd/spi-nor/core.c:3143`） | 2、4；查不到且无自述时报 `unrecognized JEDEC id bytes`（`drivers/mtd/spi-nor/core.c:2010`） |
| EEPROM | `at24_probe`（`drivers/misc/eeprom/at24.c:596`） | 行 `at24_chip_data`（`drivers/misc/eeprom/at24.c:118`）：容量、标志、可选的 `read_post`；键是型号名或 `compatible`（`i2c_get_match_data`，`drivers/i2c/i2c-core-base.c:120`） | 1、3、4、5、7 | 6 有一处按型号的分支 |
| 串口 | `serial8250_config_port`（`drivers/tty/serial/8250/8250_port.c:3080`） | 行 `serial8250_config`：FIFO 大小、发送批量、标志，无函数；表 `uart_config`，键是类型编号 | 1、4（打开时只补空值）、7；3 认不出落到 `PORT_UNKNOWN` 行并归还资源（`serial8250_release_std_resource`，`drivers/tty/serial/8250/8250_port.c:3106-3107`） | 5 只查使用者给的类型在下标内（`ARRAY_SIZE(uart_config)`，`drivers/tty/serial/8250/8250_port.c:3118`）；缺 2、6 |
| SATA 控制器 | `ahci_init_one`（`drivers/ata/ahci.c:1891`） | 行 `ata_port_info`（`include/linux/libata.h:1054`）：标志、传输模式掩码、操作表；表 `ahci_port_info`，PCI 匹配表的 `driver_data` 是行号，多个设备号共用一行 | 1、7（抄副本）；3 有例外（按类别的通用行） | 2、4、5、6 |
| 温度传感器 | `lm75_generic_probe`（`drivers/hwmon/lm75.c:710`） | 行 `lm75_params`：分辨率、采样时间、有无告警，无函数；表 `device_params`，匹配表给类型编号，按它取行（`drivers/hwmon/lm75.c:735`） | 1、3、7 | 2、4、5、6 |
| CPU 空闲状态 | `intel_idle_init`（`drivers/idle/intel_idle.c:2600`） | 行 `idle_cpu`（`drivers/idle/intel_idle.c:96`）：状态表、几个开关；状态表项带进入函数（`.enter = intel_idle`，`drivers/idle/intel_idle.c:806`）；键是 CPU 型号（`intel_idle_ids`，`drivers/idle/intel_idle.c:1635`） | 1；3 有例外（专表认不出、带 MWAIT 的 Intel 型号仍放行，不给行） | 2、4、5、6、7 |
| 交换芯片 | `mv88e6xxx_detect`（`drivers/net/dsa/mv88e6xxx/chip.c:6523`） | 行 `mv88e6xxx_info`（`drivers/net/dsa/mv88e6xxx/chip.h:129`）：端口数、寄存器基址等，外加 `ops` 指针；表 `mv88e6xxx_table`，用读到的产品号换掉按设备树先取的行（`chip->info = info`，`drivers/net/dsa/mv88e6xxx/chip.c:6544`） | 1、3、7 | 2、4、5、6；行里带代码，已往 S02 走 |

树里就有本卡要防的写法，通用代码按型号分支：温度芯片读告警位（`switch (data->kind)`，`drivers/hwmon/lm75.c:405`）和改采样间隔（`drivers/hwmon/lm75.c:465`）；EEPROM 认出内存条那一种后多做一步（`cdata == &at24_data_spd`，`drivers/misc/eeprom/at24.c:790`）；空闲状态初始化按型号修表（`switch (boot_cpu_data.x86_vfm)`，`drivers/idle/intel_idle.c:2152`）；交换芯片认两个产品号（`is_6191x`，`drivers/net/dsa/mv88e6xxx/chip.c:806-808`）；串口认 `PORT_TEGRA`（`drivers/tty/serial/8250/8250_port.c:3100`）；SATA 认一种板型（`board_ahci_mcp65`，`drivers/ata/ahci.c:1975`）。这些分支散在流程里，加一个型号时光看表看不出还要改哪儿。

另有两处形态不同：CPU 空闲的行指向的状态表不带 `const`，启动时按固件设置改数值（`skx_cstates[2].exit_latency`，`drivers/idle/intel_idle.c:2059`）；面板的 `panel-dpi` 这一种没有写死的行，探测时从设备树现拼一行（`panel_dpi_probe`，`drivers/gpu/drm/panel/panel-simple.c:601`），对应业务里的「整行都由配置给」。

### 最小真实示例

`drivers/net/dsa/mv88e6xxx/chip.c:6512-6521`：按键取行，查不到交回空。

```c
static const struct mv88e6xxx_info *mv88e6xxx_lookup_info(unsigned int prod_num)
{
	int i;

	for (i = 0; i < ARRAY_SIZE(mv88e6xxx_table); ++i)
		if (mv88e6xxx_table[i].prod_num == prod_num)
			return &mv88e6xxx_table[i];

	return NULL;
}
```

`drivers/gpu/drm/panel/panel-simple.c:639-646`：一行里几列的搭配检查。

```c
		WARN_ON(desc->bus_format != MEDIA_BUS_FMT_RGB666_1X7X3_SPWG &&
			desc->bus_format != MEDIA_BUS_FMT_RGB888_1X7X4_SPWG &&
			desc->bus_format != MEDIA_BUS_FMT_RGB888_1X7X4_JEIDA);
		WARN_ON(desc->bus_format == MEDIA_BUS_FMT_RGB666_1X7X3_SPWG &&
			desc->bpc != 6);
		WARN_ON((desc->bus_format == MEDIA_BUS_FMT_RGB888_1X7X4_SPWG ||
			 desc->bus_format == MEDIA_BUS_FMT_RGB888_1X7X4_JEIDA) &&
			desc->bpc != 8);
```

由构形决定的：取行只按键比一遍、没有行就交回空由上层拒绝；校验只看行里的列，不看是哪一家。

## 5. 迁移到业务系统

### 业务元素到代码元素

| 业务文档里的元素 | 代码元素 |
|---|---|
| 「每家渠道要提供网关地址、商户号、密钥」 | 行类型和列定义 |
| 「目前接了甲、乙、丙三家」 | 表里三行 |
| 「按回调地址里的渠道编号区分」 | 键的取法 |
| 「常见几家预置好」 | 预置行，只放公开参数 |
| 「密钥放密钥库」 | 密钥列只放引用名 |
| 「没开通的渠道不受理」 | 查不到行就拒绝，对外一句统一回复 |

### 落地草图

示意，不是定稿 API。Java 只是举例，构形本身不依赖语言。

```java
PeerTable<Channel> channels = PeerTable.<Channel>builder("支付渠道")
    .column(GATEWAY,  URI.class,       c -> c.required().check(u -> "https".equals(u.getScheme()), "要用 https"))
    .column(MERCHANT, String.class,    c -> c.required())
    .column(SIGN,     SignKind.class,  c -> c.required())        // 差异写成有名字的参数
    .column(KEY_REFS, SecretRefs.class, c -> c.required())       // 只有引用名
    .column(TIMEOUT,  Duration.class,  c -> c.defaultsTo(Duration.ofSeconds(3)))
    .rowCheck(r -> r.get(SIGN) != SignKind.RSA || r.get(KEY_REFS).size() <= 2, "RSA 最多挂两把")
    .preset("alipay-like", p -> p.set(SIGN, SignKind.RSA))           // 行里点名用哪个预置
    .rows(configSource)                                          // 一行一家
    .build();                                                    // 重键、缺列、多列、搭配不过：一次报全

Row<Channel> row = channels.require(channelId);                  // 查不到抛异常，没有默认行
PayResult result = engine.pay(order, row);                       // 流程只读 row，不看 channelId 是谁
```

### 定义构建期应检查的规则

- 列名不重复；必填列没有缺省（R1）。
- 键不重复（R3）。
- 每一行：预置加覆盖合成后，必填齐、类型和范围过、没有认不出的列、搭配过（R5、R8）。
- 预置行里没有密钥列的值（R11）。
- 所有错误列全后一起抛；运行中刷新不过保留旧表（R12）。

### 典型场景

- 第三方登录：身份提供方一家一行（授权地址、换令牌地址、客户端编号、密钥引用、范围）；常见几家给预置；回调里的编号认不出就拒绝。
- 支付渠道回调验签：一个渠道一行（验签方式、密钥引用、金额单位）；换密钥时挂新旧两个引用。
- 连锁门店：一店一行（收款账户、打印模板编号、营业时区），开店只加一行。

## 6. 与其它构形的关系

- **X03 表驱动**：本卡是它的一个变体，加一家就是加一行。
- **S02 注册与匹配表**：都按键找到一项。S02 找到的是一段实现，本卡找到的是一套参数。可以叠用：行里一个类型列，引擎按它从 S02 里选实现。
- **S05 例外表**：都按对象的键查表。S05 没有行是常态，本卡没有行就没接入。一家的个别毛病可以在行上再加行为标志列。
- **S28 声明式字段表**：列定义就是一张字段表。
- **S50 分层取值**：预置行、配置、使用者覆盖是三层，听谁的按 S50 办。
- **S30 单一事实源**：对接方名单只有这一张表，下拉框、对账任务、监控项都从它生成。
- **S11 校验后原子提交**：整表验过再换上，是它的做法。
- **S07 中立中间表示**、**S24 操作定义表**：分界见第 1 节。
- MyLuncher、statemachine、pipeliner 三个仓库里没有对应的东西；本卡沿用它们的写法：声明式 builder、不可变定义、引擎持有控制流。

## 7. 给 coding agent 的约束

**选型判据**：有两家以上（或预计会有）对接方，流程一样，差别都能写成值；没登记的必须拒绝。

**硬规则**

1. 行类型只有一处定义，各家的参数不散落在别的常量、配置键或分支里（R1、R2）。
2. 装表时键重复即失败（R3）。
3. 取行只有一个入口，查不到抛异常；没有默认行、没有「取第一家」（R4）。
4. 装表时逐行查必填、范围、搭配和认不出的列，覆盖合成之后查，错误一次列全（R5、R12）。
5. 流程代码里不出现任何对接方的名字、编号或型号比较（R6）。
6. 行对象不可变；覆盖在副本上做，换参数整行或整表替换（R7、R12）。
7. 覆盖次序写在一处，预置值不在流程代码里再写一遍（R8）。
8. 行里不放函数、类名、脚本。要分情况就用有名字的枚举列，或改用 S02（R9）。
9. 运行中加行走和启动装表同一个校验函数（R10）。
10. 密钥列只存引用名，日志和异常里不出现明文（R11）。
11. 一次请求只取一次行，从头用到尾；删行后在途请求怎么办要有测试（R13）。

**验收办法**

- 加一家测试用的对接方，只改表，跑通整条流程。
- 复制一行、删掉必填列、写错列名、造一个违反搭配的行，各自断言装表失败且错误里指得出是哪行哪列。
- 用没登记的编号接入，断言拒绝，并且没有用任何一家的地址发出请求。
- 只覆盖一列，断言其余列仍是预置值，预置行本身没变。
- 搜代码：除表和测试外搜不到任何对接方的编号。
- 打印整张表和触发各类错误，断言输出里没有密钥明文。
- 处理中途删掉或换掉该行，断言结果和写明的选择一致；刷新一张坏表，断言旧表仍在用。

**通用规矩**：除了上面的硬规则，还要守每张卡都适用的两条，见 [通用规矩](common-rules.md)：G1 缺省从严，放宽要显式写；G2 撞名、缺项、写了不生效，都当场报错。本卡已有对应规则的以本卡为准。

## 8. 遗留问题

- **起因**：这张卡起于对照 Spring Security、Spring Boot 时归到 X03 下「新写法」的几条（见 `archs/spring-security/report.md`「可以改规格卡的地方」）。
- **内核里只是约定的**：R2、R6、R9 没有机器检查；R3 在静态表上基本不查；R5 只有个别驱动做、且多是部分列或只告警；R8 只在零散几处见到。R6 在多个子系统里都有违例。
- **比内核严的**：R9。内核常在参数行里带操作表或回调（SATA、EEPROM、交换芯片），这几处实际是本卡和 S02 的混合。
- **迁移新增**：R11、R12、R13（R13 只有摘掉动态键这一点内核对应）。
- 内核的键由硬件报出或由固件描述给出，通常当作可信；业务里键常来自请求内容，要另外做身份认证，本卡不管。
- 没有读的：面板、闪存的各行数值；其它总线的 `new_id` 实现；固件描述（ACPI）一侧的取行。
- 业务侧 `PeerTable` 是示意，未编译。
- **核对情况（2026-12-27）**：写卡时逐条回源，全部引用通过 tools/cite_check.py。写完后做了一遍独立的第二遍核对（另一位逐条回源，包括不带行号的句子）：查出 13 处，其中 4 处是错（CPU 空闲写成型号不在表里就拒绝、漏了 SATA 按设备类别给通用行、串口写成只在空着时才从行里取 FIFO 大小、把配置给的页大小说成覆盖预置行的值），其余是说得比源码强或漏了例外，已全部改正。
- **形式检查回写（2026-12-27）**：建模时查出两处要写明的，已写进第 2 节「落地时要定的事」的「事务」「崩溃恢复」两行：内存里的行引用只够在同一个进程里办完的请求，回调落到别的实例或隔着重启的，要在单据上记行的版本号并留着旧版本的行，做不到就明确拒绝，不能按键重新取行接着办；用落盘的表时新表先落盘后启用，来源挂着时不能退到更旧的表。反例见 `formal/X03-table-driven.md` 里 `S52_keep_ref_cross`、`S52_keep_ref_restart`、`S52_refetch`、`S52_persist_after_use`、`S52_own_builtin`。R2、R9 建不了模，R1、R8、R10、R11 只建了一部分；换密钥、改表的审批和记录、旧版本的行留多久没有覆盖。
