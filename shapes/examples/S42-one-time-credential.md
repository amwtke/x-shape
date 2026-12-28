# S42 一次性凭据：源码走读

> 规格卡：[S42 一次性凭据](../S42-one-time-credential.md)｜源码：Linux 7.0｜实例：IPsec 收包时的防重放：序号窗口由 xfrm 核心管，解密验真交给各协议类型
> 下面的代码块逐字摘自所标位置，只统一去掉了缩进；块与块之间跳过的行没有贴出来。

<!-- gen:what:begin -->
## 这个构形是什么

发出去的凭据只认一次：回来时先验真、核对是发给谁办什么事的，再用一步「没用过才标成已用」把它认领下来，认领成功才办事；第二次来按事先定好的办法处置，过期的不认。

- **生活里**：电影票检票：撕掉副券才能进场，同一张票再来就进不去。
- **业务里**：短信验证码、重置密码链接、一次性登录链接、OAuth 授权码、刷新令牌轮换、第三方回调的防重放。
- **属于**：[X08 状态机](../X08-state-machine.md)，对象在有限个状态之间按规定的路线流转。同一个构形下的其它变体：[P02 状态机](../examples/P02-statemachine.md)、[S54 幂等受理](../S54-idempotent-receipt.md)。
- **下面三节怎么读**：第 1 节看框架固定了什么流程；第 2 节看一个真实的实现者只写了哪些代码；第 3 节看写错的时候由谁拦下，这决定了哪些规则可以交给机器检查。
<!-- gen:what:end -->

## 这个例子讲什么
选的是 IPsec 的收包路径。每个包带一个序号，同一条安全关联下同一个序号只认一次，这个序号就是卡里说的「对方带来的凭据」。核心的 `xfrm_input` 把顺序固定了：先看序号见没见过、关联的用量超没超上限，再把包交给协议类型去解密验真，回来再查一遍序号，最后才把序号记成见过。协议类型（ESP、AH）只写解密验真那一个函数，碰不到序号窗口。先说清楚一件事：这是卡里「记下见过的，再见就拒」那种记法，收包这一侧没有「发出」这一步。「自己发出去、回来取走」的例子放在第 5 节。

## 1. 框架这边：固定的流程
<!-- src: net/xfrm/xfrm_input.c:641-649 -->
```c
if (xfrm_replay_check(x, skb, seq)) {
	XFRM_INC_STATS(net, LINUX_MIB_XFRMINSTATESEQERROR);
	goto drop_unlock;
}

if (xfrm_state_check_expire(x)) {
	XFRM_INC_STATS(net, LINUX_MIB_XFRMINSTATEEXPIRED);
	goto drop_unlock;
}
```
<!-- src: net/xfrm/xfrm_input.c:656-669 -->
```c
if (!crypto_done) {
	spin_unlock(&x->lock);
	dev_hold(skb->dev);

	nexthdr = x->type->input(x, skb);
	if (nexthdr == -EINPROGRESS) {
		if (async)
			dev_put(skb->dev);
		return 0;
	}

	dev_put(skb->dev);
	spin_lock(&x->lock);
}
```
<!-- src: net/xfrm/xfrm_input.c:684-689 -->
```c
if (!crypto_done && xfrm_replay_recheck(x, skb, seq)) {
	XFRM_INC_STATS(net, LINUX_MIB_XFRMINSTATESEQERROR);
	goto drop_unlock;
}

xfrm_replay_advance(x, seq);
```
读法：
- 三块都在 `xfrm_input` 里，进来时已经拿着这条安全关联的锁（`net/xfrm/xfrm_input.c:625` 的 `spin_lock(&x->lock)`）。
- 第一块是固定流程第 2 步里便宜的那一半：`xfrm_replay_check` 看序号是不是见过、是不是落在窗口外，`xfrm_state_check_expire` 看这条关联的字节数、包数超没超上限。不过就丢包。这里只查，不记（R5）。按时间过期不在这两句里判：定时器到点把关联删掉，之后的包被 `XFRM_STATE_VALID` 的状态检查挡住（`net/xfrm/xfrm_input.c:627`）。
- 第二块：放锁，调 `x->type->input` 解密并校验完整性，这是「验真」扩展点；回来重新拿锁。解密可能是异步的，返回 `-EINPROGRESS` 时先退出，做完再从 `resume` 接着走。
- 第三块是固定流程第 3 步：验真通过之后，在同一段锁里先 `xfrm_replay_recheck` 再查一遍（放锁那段时间里，同一个序号的另一个包可能已经先到了），接着 `xfrm_replay_advance` 把序号记成见过。查和记之间不放锁（R1）；记在验真之后（R2）。
- 硬件已经解过密的包（`crypto_done`）不放锁，所以不用复查。
- 第 4 步「办的事」是把包继续往上交，在放锁之后（`net/xfrm/xfrm_input.c:695` 起）。

## 2. 业务这边：一个实现者写了什么
<!-- src: include/net/xfrm.h:454-458 -->
```c
int			(*init_state)(struct xfrm_state *x,
				      struct netlink_ext_ack *extack);
void			(*destructor)(struct xfrm_state *);
int			(*input)(struct xfrm_state *, struct sk_buff *skb);
int			(*output)(struct xfrm_state *, struct sk_buff *pskb);
```
<!-- src: net/ipv4/esp4.c:1168-1177 -->
```c
static const struct xfrm_type esp_type =
{
	.owner		= THIS_MODULE,
	.proto	     	= IPPROTO_ESP,
	.flags		= XFRM_TYPE_REPLAY_PROT,
	.init_state	= esp_init_state,
	.destructor	= esp_destroy,
	.input		= esp_input,
	.output		= esp_output,
};
```
<!-- src: net/ipv4/esp4.c:921-928 -->
```c
err = crypto_aead_decrypt(req);
if (err == -EINPROGRESS)
	goto out;

if ((x->props.flags & XFRM_STATE_ESN))
	esp_input_restore_header(skb);

err = esp_input_done2(skb, err);
```
读法：
- 第一块是协议类型要填的表 `struct xfrm_type` 的一部分。和收包防重放有关的只有 `input` 一项：入参是安全关联和包，返回下一层协议号，或者负的错误码。
- 第二块是 ESP 填的表：`input` 指向 `esp_input`。`XFRM_TYPE_REPLAY_PROT` 管的是发包那一侧：带这个标志的类型，核心发包时给每个包编下一个序号，序号用完就报错不发，除非配置允许回绕（`net/xfrm/xfrm_replay.c:195-204`）。这就是对面那台机器上的「发出」。
- 第三块是 `esp_input` 的核心：调 `crypto_aead_decrypt` 解密并校验，结果交给 `esp_input_done2` 收尾。整个 `esp_input` 里没有一行碰序号窗口。ESP 的作者不用知道窗口多大、位图怎么存，也改不了「先验真后记」的顺序。
- 按 `grep -rE "struct xfrm_type [a-z0-9_]+ =" --include='*.c' net` 数，这样的表有 10 张，分在 9 个文件里。

## 3. 检查：写错了谁来拦
<!-- src: net/xfrm/xfrm_replay.c:228-234 -->
```c
if (likely(seq > replay_esn->seq))
	return 0;

if (diff >= replay_esn->replay_window) {
	x->stats.replay_window++;
	goto err;
}
```
<!-- src: net/xfrm/xfrm_replay.c:245-254 -->
```c
	if (replay_esn->bmp[nr] & (1U << bitnr))
		goto err_replay;

	return 0;

err_replay:
	x->stats.replay++;
err:
	xfrm_audit_state_replay(x, skb, net_seq);
	return -EINVAL;
```
<!-- src: net/xfrm/xfrm_input.c:671-679 -->
```c
if (nexthdr < 0) {
	if (nexthdr == -EBADMSG) {
		xfrm_audit_state_icvfail(x, skb,
					 x->type->proto);
		x->stats.integrity_failed++;
	}
	XFRM_INC_STATS(net, LINUX_MIB_XFRMINSTATEPROTOERROR);
	goto drop_unlock;
}
```
读法：
- 第一、二块在 `xfrm_replay_check_bmp` 里（位图模式的检查）。序号比见过的最大值还大：放行。落在窗口之外：计 `replay_window`，拒绝。落在窗口里而且位图上那一位已经是 1：计 `replay`，拒绝。两种拒绝都写审计 `xfrm_audit_state_replay`，返回 `-EINVAL`（R4、R5）。
- 第三块回到 `xfrm_input`：协议类型返回负数就丢包；是 `-EBADMSG`（完整性校验不过）的再写一条审计、计 `integrity_failed`。这条路直接 `goto drop_unlock`，走不到 `xfrm_replay_advance`：伪造的包占不掉序号（R2）。
- 有机器拦的：重放、窗口外、验真失败，都有返回值、计数和审计。
- 没有机器拦的：「先验真后记」只靠 `xfrm_input` 这一个函数的写法保证，没有断言。协议类型拿得到 `x`，硬要去改窗口也没人拦，靠的是约定。
- 本页只读了位图模式。旧模式和扩展序号模式由 `xfrm_replay_check` 按 `x->repl_mode` 分派（`net/xfrm/xfrm_replay.c:510`），没有摘录。

## 4. 对照规格卡
| 卡里的元素 | 这个例子里的位置 |
|---|---|
| 固定流程第 1 步：发出 | 收包这一侧没有；发包那一侧由核心编号，位图模式是 `net/xfrm/xfrm_replay.c:196` 的 `++replay_esn->oseq` |
| 固定流程第 2 步：先验真、看用量超没超上限 | `net/xfrm/xfrm_input.c:641` 的 `xfrm_replay_check`、`net/xfrm/xfrm_input.c:646` 的 `xfrm_state_check_expire`、`net/xfrm/xfrm_input.c:660` 的 `x->type->input` |
| 固定流程第 3 步：认领 | `net/xfrm/xfrm_input.c:684` 的 `xfrm_replay_recheck` 和 `net/xfrm/xfrm_input.c:689` 的 `xfrm_replay_advance`，在同一段锁里 |
| 固定流程第 4 步：办事 | `net/xfrm/xfrm_input.c:699` 的 `xfrm_inner_mode_input`，按模式解封装，之后往上交 |
| 固定流程第 5 步：第二次来 | `net/xfrm/xfrm_replay.c:251` 的 `x->stats.replay++`、`net/xfrm/xfrm_replay.c:253` 的 `xfrm_audit_state_replay` |
| 固定流程第 6 步：过期与清理 | 窗口随最大序号前移，`net/xfrm/xfrm_replay.c:257` 的 `xfrm_replay_advance_bmp`；用量上限见第 2 步，时间上限由定时器处理 |
| 扩展点：验真 | `include/net/xfrm.h:457` 的 `input`；ESP 的实现是 `net/ipv4/esp4.c:841` 的 `esp_input` |
| 扩展点：有效期或窗口 | 每条安全关联自己配的 `replay_window`，`net/xfrm/xfrm_replay.c:231` |
| 扩展点：绑定项 | 窗口挂在安全关联上，`net/xfrm/xfrm_replay.c:217` 的 `x->replay_esn`；别的关联的序号互不相干 |
| R1 查和记在同一个临界区 | `net/xfrm/xfrm_input.c:668` 重新拿锁，到 `net/xfrm/xfrm_input.c:695` 才放 |
| R2 先验真再记 | 第 1 节第二、三块的先后 |
| R8 到 R12 | 内核里没有，迁移新增 |

## 5. 再看一处
<!-- src: drivers/gpu/drm/drm_auth.c:94-129 -->
```c
int drm_getmagic(struct drm_device *dev, void *data, struct drm_file *file_priv)
{
	struct drm_auth *auth = data;
	int ret = 0;

	guard(mutex)(&dev->master_mutex);
	if (!file_priv->magic) {
		ret = idr_alloc(&file_priv->master->magic_map, file_priv,
				1, 0, GFP_KERNEL);
		if (ret >= 0)
			file_priv->magic = ret;
	}
	auth->magic = file_priv->magic;

	drm_dbg_core(dev, "%u\n", auth->magic);

	return ret < 0 ? ret : 0;
}

int drm_authmagic(struct drm_device *dev, void *data,
		  struct drm_file *file_priv)
{
	struct drm_auth *auth = data;
	struct drm_file *file;

	drm_dbg_core(dev, "%u\n", auth->magic);

	guard(mutex)(&dev->master_mutex);
	file = idr_find(&file_priv->master->magic_map, auth->magic);
	if (file) {
		file->authenticated = 1;
		idr_replace(&file_priv->master->magic_map, NULL, auth->magic);
	}

	return file ? 0 : -EINVAL;
}
```
这是 DRM 的认证号，卡里的另一种记法：自己发出去、回来取走。客户端调 `drm_getmagic` 领一个号，`idr_alloc` 把「号 → 这个客户端」记在它所属 master 的表里；客户端把号交给显示服务器，显示服务器调 `drm_authmagic` 核销。核销时在 `master_mutex` 里先 `idr_find` 再 `idr_replace` 成空：查和划掉在同一把锁里（R1），第二次拿同一个号来查到的是空，返回 `-EINVAL`（R4）。划掉用的是 `idr_replace` 而不是删除，这个号一直占着位置，不会再发给别的客户端，到关闭文件才 `idr_remove`（`drivers/gpu/drm/drm_auth.c:345`，R6）。核销只在调用者自己的 master 名下查，别的 master 拿这个号查的是它自己的表，认证不到这个客户端（R3）。这个接口在 ioctl 表里标了 `DRM_MASTER`（`drivers/gpu/drm/drm_ioctl.c:646`），只有当前的显示服务器能调。它没有有效期，办的事也只有一行（`authenticated = 1`），是六步里最简的一家。密钥环的请求授权更完整：发出（`security/keys/request_key.c:237`）、核对目标（`security/keys/keyctl.c:1201`）、建成钥匙时在同一把锁里作废授权（`security/keys/key.c:467`），不管成败都收回（`security/keys/request_key.c:66-69`）。
