# S09 作用域资源：源码走读

> 规格卡：[S09 作用域资源](../S09-scoped-resource.md)｜源码：Linux 7.0｜实例：设备驱动模型 devres，驱动 TPS6105x LED
> 下面的代码块逐字摘自所标位置，只统一去掉了缩进；块与块之间跳过的行没有贴出来。

<!-- gen:what:begin -->
## 这个构形是什么

每拿到一样资源，就顺手登记它的归还动作；离开这段流程时，不管成功还是失败，框架按相反顺序全部归还。

- **生活里**：酒店退房：入住期间借的东西都记在房账上，退房时按账逐项归还。
- **业务里**：一次请求里打开的连接、加的锁、建的临时文件，结束时自动清理；事务结束时自动回滚没提交的修改。
- **属于**：[X05 步骤链与撤销](../X05-steps-and-undo.md)，按固定顺序一步步做，失败按相反顺序退回。同一个构形下的其它变体：[P01 顺序步骤链](../examples/P01-myluncher.md)、[S08 可逆步骤梯](../S08-reversible-step-ladder.md)。
- **下面三节怎么读**：第 1 节看框架固定了什么流程；第 2 节看一个真实的实现者只写了哪些代码；第 3 节看写错的时候由谁拦下，这决定了哪些规则可以交给机器检查。
<!-- gen:what:end -->

## 这个例子讲什么
引擎选设备驱动模型的 devres（`drivers/base/devres.c`），作用域对象是 `struct device`：驱动在 probe 里每获取一个资源就往设备的链上登记一个释放动作，设备解绑时引擎倒着把链走一遍。实现者选 `drivers/leds/leds-tps6105x.c`，一个只有几十行的 LED 驱动，它登记了一个自定义释放动作，另外两个资源由 `devm_` 入口自己登记。读完能看到登记、逆序释放、释放动作无返回值、DRM 侧的 `__must_check` 各在哪一行。

## 1. 框架这边：固定的流程
<!-- src: drivers/base/devres.c:132-137 -->
```c
static void add_dr(struct device *dev, struct devres_node *node)
{
	devres_log(dev, node, "ADD");
	BUG_ON(!list_empty(&node->entry));
	list_add_tail(&node->entry, &dev->devres_head);
}
```
<!-- src: drivers/base/devres.c:496-508 -->
```c
static void release_nodes(struct device *dev, struct list_head *todo)
{
	struct devres *dr, *tmp;

	/* Release.  Note that both devres and devres_group are
	 * handled as devres in the following loop.  This is safe.
	 */
	list_for_each_entry_safe_reverse(dr, tmp, todo, node.entry) {
		devres_log(dev, &dr->node, "REL");
		dr->node.release(dev, dr->data);
		kfree(dr);
	}
}
```
<!-- src: include/linux/device/devres.h:169-181 -->
```c
static inline int __devm_add_action_or_reset(struct device *dev, void (*action)(void *),
					     void *data, const char *name)
{
	int ret;

	ret = __devm_add_action(dev, action, data, name);
	if (ret)
		action(data);

	return ret;
}
#define devm_add_action_or_reset(dev, action, data) \
	__devm_add_action_or_reset(dev, action, data, #action)
```
读法：
- `add_dr` 里的 `list_add_tail` 把每个登记项追加到 `dev->devres_head`，所有获取入口共用这一条链（固定流程第 3 步）。
- `release_nodes` 用 `list_for_each_entry_safe_reverse` 反向遍历，所以后登记的先释放（固定流程第 3、4 步，R1 所说的成套入口都靠这条链配对）。
- 循环体对每个节点只调一次 `dr->node.release`，调完 `kfree(dr)`，不看返回值，也没有失败分支（固定流程第 5 步，R6）。
- 调用 `release_nodes` 的是 `drivers/base/devres.c:535` 的 `devres_release_all`；它的头一个检查是 `:524` 的 `WARN_ON(dev->devres_head.next == NULL)`。
- `__devm_add_action_or_reset` 在登记失败时立即 `action(data)` 再返回错误，不留下未登记的资源（固定流程第 2 步，R7）。

## 2. 业务这边：一个实现者写了什么
<!-- src: drivers/leds/leds-tps6105x.c:18-23 -->
```c
static void tps6105x_handle_put(void *data)
{
	struct tps6105x_priv *priv = data;

	fwnode_handle_put(priv->fwnode);
}
```
<!-- src: drivers/leds/leds-tps6105x.c:51-58 -->
```c
priv = devm_kzalloc(&pdev->dev, sizeof(*priv), GFP_KERNEL);
if (!priv)
	return -ENOMEM;
/* fwnode/devicetree is optional. NULL is allowed for priv->fwnode */
priv->fwnode = device_get_next_child_node(pdev->dev.parent, NULL);
ret = devm_add_action_or_reset(&pdev->dev, tps6105x_handle_put, priv);
if (ret)
	return ret;
```
<!-- src: drivers/leds/leds-tps6105x.c:66-75 -->
```c
ret = regmap_update_bits(tps6105x->regmap, TPS6105X_REG_0,
			 TPS6105X_REG0_MODE_MASK |
				TPS6105X_REG0_TORCHC_MASK,
			 TPS6105X_REG0_MODE_TORCH <<
				TPS6105X_REG0_MODE_SHIFT);
if (ret)
	return ret;

return devm_led_classdev_register_ext(&pdev->dev, &priv->cdev,
				      &init_data);
```
读法：
- `tps6105x_handle_put` 是释放动作扩展点：一个无返回值的函数，数据是 `void *data`，作用域结束时由引擎调用一次。
- `devm_add_action_or_reset(&pdev->dev, tps6105x_handle_put, priv)` 把作用域对象（`pdev->dev`）、释放动作和数据交给引擎，紧跟在获取 `priv->fwnode` 之后。
- `devm_kzalloc` 是标准资源的获取入口，释放动作由入口内置，驱动没有写任何 `kfree`（R1）。
- 登记后的 `if (ret) return ret;` 之后，失败点都直接返回，函数里没有标签，也没有手写清理（R3）。
- 最后一行 `devm_led_classdev_register_ext` 把对外注册也登记成托管动作，它最后登记，所以解绑时最先撤。

## 3. 检查：写错了谁来拦
<!-- src: include/linux/device/devres.h:19 -->
```c
typedef void (*dr_release_t)(struct device *dev, void *res);
```
<!-- src: include/drm/drm_managed.h:44-46 -->
```c
int __must_check __drmm_add_action_or_reset(struct drm_device *dev,
					    drmres_release_t action,
					    void *data, const char *name);
```
<!-- src: include/linux/cleanup.h:223-230 -->
```c
static __always_inline __must_check
const volatile void * __must_check_fn(const volatile void *val)
{ return val; }

#define no_free_ptr(p) \
	((typeof(p)) __must_check_fn((__force const volatile void *)__get_and_null(p, NULL)))

#define return_ptr(p)	return no_free_ptr(p)
```
读法：
- `dr_release_t` 的返回类型是 `void`，释放动作想返回错误在类型上就写不出来（R6）。`include/drm/drm_managed.h:13` 的 `drmres_release_t` 同样如此。
- `__drmm_add_action_or_reset` 带 `__must_check`，调用方丢掉返回值，编译器会告警（R7，DRM 一侧）。devm 一侧 `__devm_add_action_or_reset` 没有这个标注，推荐 `_or_reset` 只是约定。
- `no_free_ptr` 经 `__must_check_fn` 取出指针并把原变量置空，转移所有权的结果必须被接收（R5）。
- R1（成套的获取入口）、R2（选对作用域）、R3（不混用手写清理）、R4（声明与赋值同一条语句）这一页的代码里没有机器检查，只靠约定和评审。
- `drivers/base/devres.c:136` 的 `list_add_tail` 前有 `BUG_ON(!list_empty(&node->entry))`，同一个节点登记两次会直接触发。

## 4. 对照规格卡
| 卡里的元素 | 这个例子里的位置 |
|---|---|
| 固定流程 2：获取入口一步完成获取与登记，失败即释放 | `include/linux/device/devres.h:169-181` 的 `__devm_add_action_or_reset` |
| 固定流程 3：释放顺序与登记顺序相反 | `drivers/base/devres.c:136` 的 `list_add_tail`，`:503` 的 `list_for_each_entry_safe_reverse` |
| 固定流程 4：作用域结束遍历链、每项调一次 | `drivers/base/devres.c:505` 的 `dr->node.release(dev, dr->data)` |
| 骨架 5、R6：释放动作无返回值 | `include/linux/device/devres.h:19` 的 `dr_release_t` |
| 扩展点：释放动作 | `drivers/leds/leds-tps6105x.c:18` 的 `tps6105x_handle_put` |
| 扩展点：作用域对象 | `drivers/leds/leds-tps6105x.c:56` 的 `&pdev->dev` |
| R7：登记失败立即释放 | `drivers/leds/leds-tps6105x.c:56-58` 的 `devm_add_action_or_reset` 与 `if (ret)` |
| R5：所有权转移结果必须接收 | `include/linux/cleanup.h:227` 的 `no_free_ptr` |
| R1–R4 | 只靠约定与评审，见第 3 节最后一条 |

## 5. 再看一处
DRM 的所有者对象做同一件事，但链头插、释放时正向遍历。
<!-- src: drivers/gpu/drm/drm_managed.c:118-128 -->
```c
static void add_dr(struct drm_device *dev, struct drmres *dr)
{
	unsigned long flags;

	spin_lock_irqsave(&dev->managed.lock, flags);
	list_add(&dr->node.entry, &dev->managed.resources);
	spin_unlock_irqrestore(&dev->managed.lock, flags);

	drm_dbg_drmres(dev, "ADD %p %s (%lu bytes)\n",
		       dr, dr->node.name, (unsigned long) dr->node.size);
}
```
和 devres 相同的是都把释放动作登记在所有者对象的一条链上；不同的是这里用 `list_add` 头插、加了 `dev->managed.lock`，释放时在 `drivers/gpu/drm/drm_managed.c:70` 用 `list_for_each_entry_safe` 正向遍历，效果同样是后登记的先释放。

## 与规格卡的出入
卡第 2 节固定流程第 3 步写 drmm 头插的 `list_add` 在 `drivers/gpu/drm/drm_managed.c:122`，源码在 `drivers/gpu/drm/drm_managed.c:123`，差一行。同一处写释放遍历的 `list_for_each_entry_safe` 在 `drivers/gpu/drm/drm_managed.c:69`，源码在 `drivers/gpu/drm/drm_managed.c:70`，也差一行。卡里的范围 `:118-128`、`:65-81` 没错。
