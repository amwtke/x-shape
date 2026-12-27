# S52 对接方参数表：源码走读

> 规格卡：[S52 对接方参数表](../S52-peer-parameter-table.md)｜源码：Linux 7.0｜实例：显示面板：一种面板型号一行参数，同一个 `panel-simple` 驱动照行里的值点亮它
> 下面的代码块逐字摘自所标位置，只统一去掉了缩进；块与块之间跳过的行没有贴出来。

<!-- gen:what:begin -->
- **生活里**：快递柜给每家快递公司登记一行账号和格口规则，新公司进场只添一行。
- **业务里**：接入多家第三方登录，各家只是地址和密钥不同；一个支付渠道一套参数；开放平台的客户端应用登记；连锁门店开店只配一份参数。
- **属于**：[X03 表驱动](../X03-table-driven.md)，一行一个业务元素，加需求就是加一行。同一个构形下的其它变体：[S24 操作定义表](../S24-operation-table.md)、[S28 声明式字段表](../S28-declarative-field-table.md)、[S23 规则表](../S23-rule-table.md)、[S05 例外表](../S05-quirk-table.md)、[S50 分层取值](../S50-layered-settings.md)、[S30 单一事实源](../S30-single-source.md)。
- **下面三节怎么读**：第 1 节看框架固定了什么流程；第 2 节看一个真实的实现者只写了哪些代码；第 3 节看写错的时候由谁拦下，这决定了哪些规则可以交给机器检查。
<!-- gen:what:end -->

## 这个例子讲什么
选的是通用面板驱动 `drivers/gpu/drm/panel/panel-simple.c`。这里的「对接方」是一种面板型号：分辨率时序、位深、尺寸、上电延时、总线格式各家不同，点亮的流程相同。型号用设备树里的 `compatible` 字符串认，一个型号一行 `struct panel_desc`。读完能看到三件事：没有行就接不进来，几列之间的搭配在探测时查，使用者要改时改的是副本。

## 1. 框架这边：固定的流程
先看行的结构。它只定义一次，每一列上方有注释说含义，下面是最后三列。
<!-- src: drivers/gpu/drm/panel/panel-simple.c:130-138 -->
```c
	/** @bus_format: See MEDIA_BUS_FMT_... defines. */
	u32 bus_format;

	/** @bus_flags: See DRM_BUS_FLAG_... defines. */
	u32 bus_flags;

	/** @connector_type: LVDS, eDP, DSI, DPI, etc. */
	int connector_type;
};
```
读法：三列都是值。同一个 `struct panel_desc`（`drivers/gpu/drm/panel/panel-simple.c:49`）里，前面还有时序、位深、尺寸、延时。

接着按键取行。匹配的比较由设备树公共代码做完，驱动只拿回那一行的指针。
<!-- src: drivers/gpu/drm/panel/panel-simple.c:590-607 -->
```c
if (dev_is_platform(dev)) {
	const struct panel_desc *desc;

	desc = of_device_get_match_data(dev);
	if (!desc) {
		/*
		 * panel-dpi probes without a descriptor and
		 * panel_dpi_probe() will initialize one for us
		 * based on the device tree.
		 */
		if (of_device_is_compatible(dev->of_node, "panel-dpi"))
			return panel_dpi_probe(dev);
		else
			return ERR_PTR(-ENODEV);
	}

	return desc;
}
```
读法：
- 看 `if (!desc)` 里面：没有行就返回 `-ENODEV`，不借别的型号的行（固定流程第 3 步）。
- 唯一的例外是 `panel-dpi`：它没有写死的行，由 `panel_dpi_probe` 从设备树现拼一行。拼好的行照样走后面的检查。

取到行以后先查整行。某一列空着时怎么办写在读行处：`connector_type` 为 0 时告警，按 DPI 用（`connector_type`，`drivers/gpu/drm/panel/panel-simple.c:629-631`），改的是局部变量，行没动。

`connector_type` 是 LVDS 的行，还要查几列能不能配在一起。
<!-- src: drivers/gpu/drm/panel/panel-simple.c:633-647 -->
```c
case DRM_MODE_CONNECTOR_LVDS:
	WARN_ON(desc->bus_flags &
		~(DRM_BUS_FLAG_DE_LOW |
		  DRM_BUS_FLAG_DE_HIGH |
		  DRM_BUS_FLAG_DATA_MSB_TO_LSB |
		  DRM_BUS_FLAG_DATA_LSB_TO_MSB));
	WARN_ON(desc->bus_format != MEDIA_BUS_FMT_RGB666_1X7X3_SPWG &&
		desc->bus_format != MEDIA_BUS_FMT_RGB888_1X7X4_SPWG &&
		desc->bus_format != MEDIA_BUS_FMT_RGB888_1X7X4_JEIDA);
	WARN_ON(desc->bus_format == MEDIA_BUS_FMT_RGB666_1X7X3_SPWG &&
		desc->bpc != 6);
	WARN_ON((desc->bus_format == MEDIA_BUS_FMT_RGB888_1X7X4_SPWG ||
		 desc->bus_format == MEDIA_BUS_FMT_RGB888_1X7X4_JEIDA) &&
		desc->bpc != 8);
	break;
```
读法：
- 看后三个 `WARN_ON`：总线格式必须是三种之一，RGB666 配 6 位，两种 RGB888 配 8 位。单看任何一列都查不出这种错。
- 不过只告警，探测继续（固定流程第 5 步做得不严）。同一个 `switch` 里只有 eDP 会返回 `-EINVAL`（`drivers/gpu/drm/panel/panel-simple.c:648-650`）。

通过之后，流程只读行里的值。例如上电时等多久全看 `delay.prepare`，填 0 就不等（`msleep`，`drivers/gpu/drm/panel/panel-simple.c:346-347`）。

## 2. 业务这边：一个实现者写了什么
接一种新面板，要写的是一个时序结构、一行参数和一条匹配项。下面是其中一行。
<!-- src: drivers/gpu/drm/panel/panel-simple.c:969-980 -->
```c
static const struct panel_desc auo_b101aw03 = {
	.modes = &auo_b101aw03_mode,
	.num_modes = 1,
	.bpc = 6,
	.size = {
		.width = 223,
		.height = 125,
	},
	.bus_format = MEDIA_BUS_FMT_RGB666_1X7X3_SPWG,
	.bus_flags = DRM_BUS_FLAG_DE_HIGH,
	.connector_type = DRM_MODE_CONNECTOR_LVDS,
};
```
读法：全是值。`delay` 一项没写，C 把它填成 0，上一节的读行代码按「不用等」处理。对照 LVDS 的检查，`MEDIA_BUS_FMT_RGB666_1X7X3_SPWG` 配 `bpc = 6`，搭配成立。

再把键挂到行上。
<!-- src: drivers/gpu/drm/panel/panel-simple.c:5125-5126 -->
```c
.compatible = "auo,b101aw03",
.data = &auo_b101aw03,
```
读法：`compatible` 是键，`.data` 指向上面那一行。表名是 `platform_of_match`（`drivers/gpu/drm/panel/panel-simple.c:5102`）。流程代码一行不改。

## 3. 检查：写错了谁来拦
| 写错了什么 | 谁拦 | 结果 |
|---|---|---|
| 漏填一列（列名拼错则编译不过） | 没有 | 该列是 0；只有部分列在探测时告警 |
| `.data` 指到类型不对的结构 | 没有 | `.data` 是 `const void *`（`include/linux/mod_devicetable.h:286`），编译照过 |
| 两行写了同一个 `compatible` | 没有 | 同分取先出现的（`score > best_score`，`drivers/of/base.c:1132`） |
| 设备树里的型号没有行 | 匹配与取行 | 匹配不上一般不进探测；取不到行返回 `-ENODEV` |
| LVDS 几列搭配不对 | `WARN_ON` | 告警后继续 |

使用者可以在设备树里覆盖两样东西。第一样是时序：给的值要落在行里时序的范围内（`PANEL_SIMPLE_BOUNDS_CHECK`，`drivers/gpu/drm/panel/panel-simple.c:508-515`），越界就打错误、不生效，合格的值存进实例自己的 `override_mode`。

第二样是 LVDS 的数据映射，它会同时改总线格式和位深两列。
<!-- src: drivers/gpu/drm/panel/panel-simple.c:562-572 -->
```c
if (panel->desc->bpc != bpc || panel->desc->bus_format != ret) {
	struct panel_desc *override_desc;

	override_desc = devm_kmemdup(dev, panel->desc, sizeof(*panel->desc), GFP_KERNEL);
	if (!override_desc)
		return -ENOMEM;

	override_desc->bus_format = ret;
	override_desc->bpc = bpc;
	panel->desc = override_desc;
}
```
读法：
- 看 `devm_kmemdup`：先复制一份，在副本上改，再让这个实例指向副本。表里那一行是 `const`，别的实例还在用。`bpc` 由前面的 `switch` 从总线格式推出（`drivers/gpu/drm/panel/panel-simple.c:549-560`），两列一起换，不会只改一半。
- 上面的搭配检查在覆盖之前运行，查的是原来那一行。覆盖后的值靠这个 `switch` 保证配套，没有再过一遍检查。自己写时应当先覆盖、后校验。

## 4. 对照规格卡
| 卡里的规则 | 这个例子里的情况 |
|---|---|
| R1 行结构只定义一次 | 体现：`struct panel_desc`（`drivers/gpu/drm/panel/panel-simple.c:49`）；缺省写在读行处，如 `connector_type`（`drivers/gpu/drm/panel/panel-simple.c:629-631`） |
| R2 表集中、取行一份 | 体现：`panel_simple_get_desc`（`drivers/gpu/drm/panel/panel-simple.c:577`）；平台和 DSI 各有一张表 |
| R3 键唯一 | 没有，静态表不查 |
| R4 查不到就拒绝 | 体现：返回 `-ENODEV`；`panel-dpi` 是现拼行，不是套别家的行 |
| R5 整行校验 | 部分：查了 LVDS 的搭配，多数只告警；覆盖后的值没有重查 |
| R6 流程不认型号 | 体现：延时、位深都从行里读；`panel-dpi` 这一种按名字单独判断（`of_device_is_compatible`，`drivers/gpu/drm/panel/panel-simple.c:600`） |
| R7 行只读、改副本 | 体现：`devm_kmemdup`（`drivers/gpu/drm/panel/panel-simple.c:565`） |
| R8 固定的覆盖入口和次序 | 体现：`panel-timing` 和 `data-mapping` 两个入口，给了且合法才用 |
| R9 行里不放代码 | 体现：`struct panel_desc` 全是数据 |
| R10 到 R13 | 没有：不涉及运行中加对接方，R11 起是迁移新增 |

## 5. 再看一处
温度传感器驱动 `lm75` 用同样的做法，看点是「能力也写成一列」。行的类型是 `struct lm75_params`（`drivers/hwmon/lm75.c:86`），表 `device_params` 按类型编号取行（`drivers/hwmon/lm75.c:735`）。
<!-- src: drivers/hwmon/lm75.c:444-447 -->
```c
if (data->params->resolution_limits)
	resolution = data->params->resolution_limits;
else
	resolution = data->resolution;
```
读法：`resolution_limits` 填了就用它，为 0 就沿用当前分辨率。「0 表示什么」写在读行的地方。
<!-- src: drivers/hwmon/lm75.c:762-775 -->
```c
if (data->params->alarm) {
	err = devm_request_threaded_irq(dev,
					irq,
					NULL,
					&lm75_alarm_handler,
					IRQF_ONESHOT,
					name,
					hwmon_dev);
	if (err)
		return err;
} else {
	 /* alarm is only supported for chips with alarm bit */
	dev_err(dev, "alarm interrupt is not supported\n");
}
```
读法：要不要申请告警中断，只看 `params->alarm`。新型号支持告警，只要在自己那行填上这一列；不支持却接了中断线，打一条错误后继续。

同一个文件里也有反面写法：读告警位时按型号编号分支。
<!-- src: drivers/hwmon/lm75.c:405-409 -->
```c
switch (data->kind) {
case as6200:
case tmp112:
	*val = (regval >> 13) & 0x1;
	break;
```
读法：`switch (data->kind)` 点名了两个型号。再加一个这样读告警位的型号，光在表里加行不够，还得记得改这里。要避免就把告警位的位置也做成一列（R6）。
