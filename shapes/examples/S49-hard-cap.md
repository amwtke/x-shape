# S49 硬上限：源码走读

> 规格卡：[S49 硬上限](../S49-hard-cap.md)｜源码：Linux 7.0｜实例：nftables 装规则时限制链的跳转层数：层数上限和递归检查由核心管，会跳转的表达式各自接上
> 下面的代码块逐字摘自所标位置，只统一去掉了缩进；块与块之间跳过的行没有贴出来。

<!-- gen:what:begin -->
## 这个构形是什么

单次操作能有多大、多深、走多少步，事先定死一个数：边做边数，一超就整次作废并说清超了哪一项，不截断了接着做。

- **生活里**：电梯限载：超了就响铃不走，不会关上门先送一半人。
- **业务里**：批量代付一次最多 1000 笔、导入文件行数上限、审批表达式最多算 1 万步、组织架构展开层数上限。
- **属于**：[X13 限额与流控](../X13-limits-and-backpressure.md)，资源有限时，谁能用多少、快满了怎么办。同一个构形下的其它变体：[S26 层级配额记账](../S26-hierarchical-charge.md)、[S27 双水位背压](../S27-watermark-backpressure.md)、[S47 按键限速](../S47-rate-limit.md)、[S48 并发名额](../S48-concurrency-permits.md)、[S51 按权重分配](../S51-weighted-share.md)、[S25 约束聚合](../S25-constraint-aggregation.md)。
- **下面三节怎么读**：第 1 节看框架固定了什么流程；第 2 节看一个真实的实现者只写了哪些代码；第 3 节看写错的时候由谁拦下，这决定了哪些规则可以交给机器检查。
<!-- gen:what:end -->

## 这个例子讲什么

nftables 是内核里的防火墙规则引擎。规则写在「链」里，一条规则可以跳到另一条链，跳过去还能再跳。内核执行时用一个定长数组记「跳回哪里」，所以链套链最多几层必须在装规则时就卡死，不能等到收包时才发现。这里卡的做法正是硬上限：一个常量，递归时每跳一层加一，到数就整批规则装不进去。表达式（规则里的一个个动作）是扩展点：会引起跳转的表达式负责把层数加一，再交回核心继续查。

## 1. 框架这边：固定的流程

上限是一个常量：

<!-- src: include/net/netfilter/nf_tables.h:21 -->
```c
#define NFT_JUMP_STACK_SIZE	16
```

核心的递归检查，进来先看层数：

<!-- src: net/netfilter/nf_tables_api.c:4097-4108 -->
```c
BUILD_BUG_ON(NFT_JUMP_STACK_SIZE > 255);
if (ctx->level == NFT_JUMP_STACK_SIZE)
	return -EMLINK;

if (ctx->level > 0) {
	/* jumps to base chains are not allowed. */
	if (nft_is_base_chain(chain))
		return -ELOOP;

	if (nft_chain_vstate_valid(ctx, chain))
		return 0;
}
```

然后把链里每条规则的每个表达式过一遍：

<!-- src: net/netfilter/nf_tables_api.c:4117-4127 -->
```c
nft_rule_for_each_expr(expr, last, rule) {
	if (!expr->ops->validate)
		continue;

	/* This may call nft_chain_validate() recursively,
	 * callers that do so must increment ctx->level.
	 */
	err = expr->ops->validate(ctx, expr);
	if (err < 0)
		return err;
}
```

起点在这里，每张表新建一个 `ctx`，层数从 0 起：

<!-- src: net/netfilter/nf_tables_api.c:4146-4154 -->
```c
list_for_each_entry(chain, &table->chains, list) {
	if (!nft_is_base_chain(chain))
		continue;

	ctx.chain = chain;
	err = nft_chain_validate(&ctx, chain);
	if (err < 0)
		goto err;
}
```

提交规则时，先验证，通过了才往下做：

<!-- src: net/netfilter/nf_tables_api.c:10826-10830 -->
```c
/* 0. Validate ruleset, otherwise roll back for error reporting. */
if (nf_tables_validate(net) < 0) {
	nft_net->validate_state = NFT_VALIDATE_DO;
	return -EAGAIN;
}
```

读法：
- `ctx->level == NFT_JUMP_STACK_SIZE` 就返回 `-EMLINK`（固定流程第 3、4 步）。紧接着的一段拦住跳到基础链（`-ELOOP`）。
- `nft_chain_vstate_valid` 是记住「这条链在不比现在浅的深度上验过了」，免得同一条链被反复走。它省的是时间，不改上限。
- 整张表共用一个 `ctx`，计数跟着递归走，不是每条链各数各的。
- `nf_tables_validate` 在下发硬件和切换规则版本之前调用：不过就返回 `-EAGAIN`，这批改动一条都没生效（第 5 步）。

提交返回 `-EAGAIN` 以后，批处理层撤销整批再重放一遍：

<!-- src: net/netfilter/nfnetlink.c:569-579 -->
```c
if (status & NFNL_BATCH_REPLAY) {
	ss->abort(net, oskb, NFNL_ABORT_AUTOLOAD);
	nfnl_err_reset(&err_list);
	consume_skb(skb);
	module_put(ss->owner);
	goto replay;
} else if (status == NFNL_BATCH_DONE) {
	err = ss->commit(net, oskb);
	if (err == -EAGAIN) {
		status |= NFNL_BATCH_REPLAY;
		goto done;
```

重放时表已经标成「要验证」，每加一条规则当场验，于是错误码能落到出事的那一条消息上，再整批撤销。

## 2. 业务这边：一个实现者写了什么

扩展点是表达式操作表里的一项：

<!-- src: include/net/netfilter/nf_tables.h:976-977 -->
```c
int				(*validate)(const struct nft_ctx *ctx,
					    const struct nft_expr *expr);
```

「立即裁决」表达式（直接写 jump 某链的那种）这样实现（开头判断是不是裁决、后面的分支省略）：

<!-- src: net/netfilter/nft_immediate.c:257-269 -->
```c
data = &priv->data;

switch (data->verdict.code) {
case NFT_JUMP:
case NFT_GOTO:
	pctx->level++;
	err = nft_chain_validate(ctx, data->verdict.chain);
	if (err < 0)
		return err;
	pctx->level--;
	break;
default:
	break;
```

填进自己的操作表只要一行：

<!-- src: net/netfilter/nft_immediate.c:343 -->
```c
.validate	= nft_immediate_validate,
```

读法：
- 实现者做三件事：判断自己会不会跳转；会的话 `pctx->level++`，调回 `nft_chain_validate`；回来 `level--`。
- 实现者不写上限是多少，也不写超了返回什么。判断在核心那一处。
- 出错时直接返回，没有 `level--`。这里无妨：错误一路传到顶，整个 `ctx` 不再用了。
- `nft_lookup_validate`（查一个值为「跳到哪条链」的映射表）走另一条路到同一个地方：遍历集合元素，对每个跳转元素做同样的加一、递归、减一（`NFT_JUMP`、`NFT_GOTO` 两种，`net/netfilter/nf_tables_api.c:4180-4188`）。

## 3. 检查：写错了谁来拦

运行时（收包路径）有一道兜底：

<!-- src: net/netfilter/nf_tables_core.c:316-321 -->
```c
case NFT_JUMP:
	if (WARN_ON_ONCE(stackptr >= NFT_JUMP_STACK_SIZE))
		return NF_DROP;
	jumpstack[stackptr].rule = nft_rule_next(rule);
	stackptr++;
	fallthrough;
```

读法：
- 编译期另有一句 `BUILD_BUG_ON`（第 1 节第二块开头），有人把上限改到 255 以上就编不过。
- 收包时真要跳到第 17 层，说明装规则时的检查漏了：`WARN_ON_ONCE` 留下记录，丢掉这个包，不写出数组。
- **没有机器拦的**：新写一个会跳转的表达式，忘了实现 `validate`，或者递归前忘了 `level++`，编译照过。只有注释写着 `callers that do so must increment ctx->level`。层数少数了，收包时那道兜底只能接住一部分：它只在 `jump` 要记返回位置时查，`goto` 不记返回位置（`NFT_GOTO` 分支直接换链，`net/netfilter/nf_tables_core.c:322-324`），拦不到。
- 这就是业务代码该改进的地方：计数和递归应该合在引擎的一个方法里，扩展点拿不到单独递归的入口。

## 4. 对照规格卡

| 卡里的元素 | 这个例子里的位置 |
|---|---|
| 固定流程第 1 步：声明 | `include/net/netfilter/nf_tables.h:21` 的 `NFT_JUMP_STACK_SIZE`；常量，不可配 |
| 固定流程第 2 步：预查 | 没有。层数要走到才知道 |
| 固定流程第 3 步：计数 | `net/netfilter/nft_immediate.c:262` 的 `level++`，比较在 `net/netfilter/nf_tables_api.c:4098` |
| 固定流程第 4 步：超了停 | `-EMLINK`（`net/netfilter/nf_tables_api.c:4099`）；不附带「哪条链、上限多少」的文字 |
| 固定流程第 5 步：整次作废 | `net/netfilter/nf_tables_api.c:10827-10829` 返回 `-EAGAIN`，批处理层调 `abort` 撤销（`net/netfilter/nfnetlink.c:570`） |
| 扩展点：被限的操作 | `validate`（`include/net/netfilter/nf_tables.h:976`） |
| R1 一处声明 | 验证和运行时跳转栈用同一个名字（`jumpstack`，`net/netfilter/nf_tables_core.c:258`） |
| R3、R4 必经点、共用计数器 | 同一个 `ctx` 传下去；层数靠实现者自己加，是弱的一环 |
| R9 到 R13 | 内核里没有，迁移新增 |

## 5. 再看一处

执行新程序时拷参数字符串，量的是字节而不是层数，五步里的预查和边做边数都看得到：

<!-- src: fs/exec.c:470-479 -->
```c
ret = -E2BIG;
if (!valid_arg_len(bprm, len))
	goto out;

/* We're going to work our way backwards. */
pos = bprm->p;
str += len;
bprm->p -= len;
if (bprm_hit_stack_limit(bprm))
	goto out;
```

单个字符串超过 `MAX_ARG_STRLEN` 回 `-E2BIG`；每拷一个就把写入位置 `bprm->p` 往下挪，挪过了事先算好的下限 `bprm->argmin` 同样回 `-E2BIG`。下限在拷第一个字节之前由 `bprm_stack_limits` 按参数个数和调用方的栈限制算出（`fs/exec.c:1813`），个数本身就放不下时一个字节也不拷。`envp` 和 `argv` 先后挪同一个 `bprm->p`（`fs/exec.c:1822-1828`），所以总量只有一份账。失败发生在 `point_of_no_return`（`fs/exec.c:1112`）之前，旧程序原样接着跑。两个超限用的是同一个错误码，调用方分不出是单串太长还是总量太大，业务代码要比这做得细。
