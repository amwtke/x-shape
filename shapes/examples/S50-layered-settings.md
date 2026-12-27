# S50 分层取值：源码走读

> 规格卡：[S50 分层取值](../S50-layered-settings.md)｜源码：Linux 7.0｜实例：声卡的引脚配置：硬件报的、驱动改的、使用者写的三层，取值时按固定次序决定用谁的
> 下面的代码块逐字摘自所标位置，只统一去掉了缩进；块与块之间跳过的行没有贴出来。

<!-- gen:what:begin -->
## 这个构形是什么

同一项设置几层都能给，按写死的次序决定用谁的，能查出是哪层定的。

- **生活里**：手机铃声：单独给某个联系人设了就用那一个，没设用分组的，再没有用系统默认。
- **业务里**：支付渠道超时的全公司、渠道组、商户三层；结算费率的缺省文件、合同系统、运营临时调整；租户设置覆盖平台缺省。
- **属于**：[X03 表驱动](../X03-table-driven.md)，一行一个业务元素，加需求就是加一行。同一个构形下的其它变体：[S24 操作定义表](../S24-operation-table.md)、[S28 声明式字段表](../S28-declarative-field-table.md)、[S23 规则表](../S23-rule-table.md)、[S05 例外表](../S05-quirk-table.md)、[S52 对接方参数表](../S52-peer-parameter-table.md)、[S30 单一事实源](../S30-single-source.md)。
- **下面三节怎么读**：第 1 节看框架固定了什么流程；第 2 节看一个真实的实现者只写了哪些代码；第 3 节看写错的时候由谁拦下，这决定了哪些规则可以交给机器检查。
<!-- gen:what:end -->

## 这个例子讲什么
选的是 HD-audio 声卡的「引脚缺省配置」：每个物理插孔接的是什么（耳机、话筒、喇叭），用一个 32 位的值描述。这个值硬件固件里带着一份，但常常写错，驱动要能改，使用者也要能改。内核的办法是三张表各存各的，谁也不改别人的，取值时按次序查。这一家没有「合并后校验」和「必填项」，好处是次序、三层、查看入口都很清楚。

## 1. 框架这边：固定的流程
<!-- src: include/sound/hda_codec.h:215-223 -->
```c
	struct snd_array init_pins;	/* initial (BIOS) pin configurations */
	struct snd_array driver_pins;	/* pin configs set by codec parser */
	struct snd_array cvt_setups;	/* audio convert setups */

	struct mutex user_mutex;
#ifdef CONFIG_SND_HDA_RECONFIG
	struct snd_array init_verbs;	/* additional init verbs */
	struct snd_array hints;		/* additional hints */
	struct snd_array user_pins;	/* default pin configs to override */
```
<!-- src: sound/hda/common/codec.c:526-540 -->
```c
unsigned int snd_hda_codec_get_pincfg(struct hda_codec *codec, hda_nid_t nid)
{
	struct hda_pincfg *pin;

#ifdef CONFIG_SND_HDA_RECONFIG
	{
		unsigned int cfg = 0;
		scoped_guard(mutex, &codec->user_mutex) {
			pin = look_up_pincfg(codec, &codec->user_pins, nid);
			if (pin)
				cfg = pin->cfg;
		}
		if (cfg)
			return cfg;
	}
```
<!-- src: sound/hda/common/codec.c:542-548 -->
```c
pin = look_up_pincfg(codec, &codec->driver_pins, nid);
if (pin)
	return pin->cfg;
pin = look_up_pincfg(codec, &codec->init_pins, nid);
if (pin)
	return pin->cfg;
return 0;
```
读法：
- 第一块里有三层的存放处：`init_pins` 放从硬件读出的，`driver_pins` 放驱动改的，`user_pins` 放使用者给的。每张表的一行是「引脚号 → 值」。
- 后两块是唯一的取值函数 `snd_hda_codec_get_pincfg`：使用者层、驱动层、硬件层依次查（固定流程第 1、3 步）。次序只在这里写了一次（R1）。
- 三层只在取值时合，没有一张「合好的表」，改了某一层，下次取值就是新结果。
- 使用者层只有编进 `CONFIG_SND_HDA_RECONFIG` 才存在，它单独拿 `user_mutex`，因为运行中能从用户空间写。
- 最后的 `return 0` 是固定流程第 4 步的内置缺省；这里没有「必填」这回事。

硬件层是发现设备时由 `read_pin_defaults` 读一次存下的（`sound/hda/common/codec.c:439`）。换驱动解析时，只丢驱动层：
<!-- src: sound/hda/common/codec.c:779-780 -->
```c
/* free only driver_pins so that init_pins + user_pins are restored */
snd_array_free(&codec->driver_pins);
```
读法：
- 重新配置时只释放 `driver_pins`，硬件层和使用者层留着。分层存的好处在这里：撤掉一层，其余层的值原样还在，不需要「改回去」（卡里落地时要定的「删掉某层的一项」）。

## 2. 业务这边：一个实现者写了什么
驱动作者发现某些机型固件写错了，只写几行数据：
<!-- src: sound/hda/codecs/realtek/alc269.c:4424-4430 -->
```c
[ALC269_FIXUP_DELL1_MIC_NO_PRESENCE] = {
	.type = HDA_FIXUP_PINS,
	.v.pins = (const struct hda_pintbl[]) {
		{ 0x19, 0x01a1913c }, /* use as headset mic, without its own jack detect */
		{ 0x1a, 0x01a1913d }, /* use as headphone mic, without its own jack detect */
		{ }
	},
```
这张小表由公共函数写进驱动层：
<!-- src: sound/hda/common/auto_parser.c:813-818 -->
```c
void snd_hda_apply_pincfgs(struct hda_codec *codec,
			   const struct hda_pintbl *cfg)
{
	for (; cfg->nid; cfg++)
		snd_hda_codec_set_pincfg(codec, cfg->nid, cfg->val);
}
```
读法：
- 第一块是一条修正：只列两个引脚，其余不表态（固定流程第 2 步）。哪台机器套哪条修正由例外表决定，那是 S05 的事。
- `snd_hda_apply_pincfgs` 逐行调 `snd_hda_codec_set_pincfg`，后者固定写进 `driver_pins`（`sound/hda/common/codec.c:513`）。驱动拿到的写接口只通向这一层，改不到硬件层和使用者层。

使用者那一层从 sysfs 写：
<!-- src: sound/hda/common/sysfs.c:361-371 -->
```c
static int parse_user_pin_configs(struct hda_codec *codec, const char *buf)
{
	int nid, cfg;

	if (sscanf(buf, "%i %i", &nid, &cfg) != 2)
		return -EINVAL;
	if (!nid)
		return -EINVAL;
	guard(mutex)(&codec->user_mutex);
	return snd_hda_add_pincfg(codec, &codec->user_pins, nid, cfg);
}
```
读法：
- 一行两个数：引脚号和值，写进 `user_pins`。同一引脚写第二次是覆盖这一层里的旧值。补丁固件文件里的 `[pincfg]` 段走的是同一个函数。

## 3. 检查：写错了谁来拦
<!-- src: sound/hda/common/sysfs.c:695-698 -->
```c
	line_mode = parse_line_mode(buf, bus);
else if (patch_items[line_mode].parser &&
	 (codec || line_mode <= LINE_MODE_CODEC))
	patch_items[line_mode].parser(buf, bus, &codec);
```
读法：
- 格式不对、引脚号为 0 返回 `-EINVAL`（上一节那段里的两处判断），对写进来的一行只有这两处检查。从 sysfs 写时错误交回给写入者；经补丁文件走同一个函数时，返回值不向外传。自己写时两条路都要把错误报出来。
- 回看第 1 节那个取值函数：使用者层按 `if (cfg)`（`sound/hda/common/codec.c:538`）判断「给了没有」，驱动层和硬件层按「有没有这一行」判断，所以在使用者层写 0 和没给效果相同，取值继续往下找。自己写时各层统一用缺席表示没设（R3）。
- 上面这块是读补丁固件：认得出段名才处理一行，按声卡分的段还要先匹配上声卡；不满足的行略过，函数返回 0。声卡编号对不上时，对应的段不生效也不报错；业务系统里按 R10，对象编号对不上要启动报错。
- 值本身对不对（引脚存不存在、几个引脚冲不冲突）没有跨项检查（固定流程第 6 步缺）。

某一层整个取不到时：
<!-- src: sound/hda/controllers/intel.c:2047-2050 -->
```c
if (fw)
	chip->fw = fw;
else
	dev_err(card->dev, "Cannot load firmware, continue without patching\n");
```
读法：
- 指定的补丁固件加载不到，打一条错误日志后继续探测：这一层按「可跳过」办（固定流程第 5 步，R6）。

能查出是哪层定的吗：
读法：
- sysfs 下有三个文件，分别列 `init_pins`、`driver_pins`、`user_pins` 这三层（`sound/hda/common/sysfs.c:98`、`sound/hda/common/sysfs.c:106`、`sound/hda/common/sysfs.c:358`，R9）。没有一个入口直接回答「这个引脚最后是哪层定的」，要人对着三份自己按次序看。

## 4. 对照规格卡
| 卡里的元素 | 这个例子里的位置 |
|---|---|
| 固定流程第 1 步：层和次序 | `sound/hda/common/codec.c:534`、`sound/hda/common/codec.c:542`、`sound/hda/common/codec.c:545`，依次查 `user_pins`、`driver_pins`、`init_pins` |
| 固定流程第 2 步：只交自己知道的 | `sound/hda/codecs/realtek/alc269.c:4427` 起只列两个引脚 |
| 固定流程第 3 步：取最优先的 | `snd_hda_codec_get_pincfg`，`sound/hda/common/codec.c:526` |
| 固定流程第 4 步：都没给 | `sound/hda/common/codec.c:548` 的 `return 0`；必填项报错没有 |
| 固定流程第 5 步：层取不到 | `sound/hda/controllers/intel.c:2050` 打日志后继续 |
| 固定流程第 6 步：合并后校验 | 没有 |
| 固定流程第 7 步：记下谁定的 | 只能分层看，`sound/hda/common/sysfs.c:98` 的 `init_pins` 是其中一层 |
| 扩展点：层的取值来源 | 硬件读取、`snd_hda_codec_set_pincfg`、`parse_user_pin_configs` |
| R2 业务代码只经取值函数 | `rg -n "snd_hda_codec_get_pincfg\(" sound/hda` 命中 41 行（含定义本身和两行注释）；没有机器阻止直接读表 |
| R11 到 R16 | 没有 |

## 5. 再看一处
ext4 的挂载选项是分层里检查最多的一家：
<!-- src: fs/ext4/super.c:5377-5388 -->
```c
err = parse_apply_sb_mount_options(sb, ctx);
if (err < 0)
	goto failed_mount;

sbi->s_def_mount_opt = sbi->s_mount_opt;
sbi->s_def_mount_opt2 = sbi->s_mount_opt2;

err = ext4_check_opt_consistency(fc, sb);
if (err < 0)
	goto failed_mount;

ext4_apply_options(fc, sb);
```
代码缺省和超级块里的缺省位先由 `ext4_set_def_opts` 设好（`fs/ext4/super.c:5357`），接着套超级块里存的选项串（`parse_apply_sb_mount_options`），记下基线 `s_def_mount_opt`，最后套使用者挂载时给的（`ext4_apply_options`）。两层的失败档位不同：超级块里的串解析不过只告警、整层不用（`fs/ext4/super.c:2534` 的 `KERN_WARNING`），挂载时给的过不了一致性检查则挂载失败（`goto failed_mount`，`fs/ext4/super.c:5386`）。合完还有整份校验 `ext4_check_journal_data_mode`（`fs/ext4/super.c:5398`），并且分得清值是怎么来的：`data=journal` 遇上选项串里显式写的 `delalloc`（超级块里存的或挂载时给的都算）报错，缺省开着的则直接关掉（`fs/ext4/super.c:5037-5053` 的 `EXPLICIT_DELALLOC`）。
