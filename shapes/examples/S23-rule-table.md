# S23 规则表：源码走读

> 规格卡：[S23 规则表](../S23-rule-table.md)｜源码：Linux 7.0｜实例：nf_tables 的链求值、`immediate` 表达式与装载期校验
> 下面的代码块逐字摘自所标位置，只统一去掉了缩进；块与块之间跳过的行没有贴出来。

<!-- gen:what:begin -->
## 这个构形是什么

业务规则写成一行行「条件→动作」的数据，由一个引擎按顺序求值。改规则是改数据不改代码，可以在运行中整体替换。

- **生活里**：小区门禁规则：业主的车直接进，访客的车要登记，外卖车限时停。
- **业务里**：风控规则、促销规则、路由分流规则、告警规则，由运营在后台配置。
- **属于**：[X03 表驱动](../X03-table-driven.md)，一行一个业务元素，加需求就是加一行。同一个构形下的其它变体：[S24 操作定义表](../S24-operation-table.md)、[S28 声明式字段表](../S28-declarative-field-table.md)、[S05 例外表](../S05-quirk-table.md)、[S50 分层取值](../S50-layered-settings.md)、[S52 对接方参数表](../S52-peer-parameter-table.md)、[S30 单一事实源](../S30-single-source.md)。
- **下面三节怎么读**：第 1 节看框架固定了什么流程；第 2 节看一个真实的实现者只写了哪些代码；第 3 节看写错的时候由谁拦下，这决定了哪些规则可以交给机器检查。
<!-- gen:what:end -->

## 这个例子讲什么
选的是 nf_tables。规则是一条链里的表达式数组，引擎在 `net/netfilter/nf_tables_core.c` 的 `nft_do_chain` 里一条条求值、处理跳转栈；实现者是 `net/netfilter/nft_immediate.c`，它是一种表达式「种类」，填 `struct nft_expr_ops` 的几个回调。装载时 `nft_chain_validate` 在规则集生效前做整体校验。读完能看到规则行怎样被遍历、一个种类怎样写、写错时在装载期还是运行期被发现。

## 1. 框架这边：固定的流程
<!-- src: net/netfilter/nf_tables_core.c:267-272 -->
```c
if (genbit)
	blob = rcu_dereference(chain->blob_gen_1);
else
	blob = rcu_dereference(chain->blob_gen_0);

rule = (struct nft_rule_dp *)blob->data;
```
<!-- src: net/netfilter/nf_tables_core.c:274-289 -->
```c
regs.verdict.code = NFT_CONTINUE;
for (; !rule->is_last ; rule = nft_rule_next(rule)) {
	nft_rule_dp_for_each_expr(expr, last, rule) {
		if (expr->ops == &nft_cmp_fast_ops)
			nft_cmp_fast_eval(expr, &regs);
		else if (expr->ops == &nft_cmp16_fast_ops)
			nft_cmp16_fast_eval(expr, &regs);
		else if (expr->ops == &nft_bitwise_fast_ops)
			nft_bitwise_fast_eval(expr, &regs);
		else if (expr->ops != &nft_payload_fast_ops ||
			 !nft_payload_fast_eval(expr, &regs, pkt))
			expr_call_ops_eval(expr, &regs, pkt);

		if (regs.verdict.code != NFT_CONTINUE)
			break;
	}
```
<!-- src: net/netfilter/nf_tables_core.c:315-336 -->
```c
switch (regs.verdict.code) {
case NFT_JUMP:
	if (WARN_ON_ONCE(stackptr >= NFT_JUMP_STACK_SIZE))
		return NF_DROP;
	jumpstack[stackptr].rule = nft_rule_next(rule);
	stackptr++;
	fallthrough;
case NFT_GOTO:
	chain = regs.verdict.chain;
	goto do_chain;
case NFT_CONTINUE:
case NFT_RETURN:
	break;
default:
	WARN_ON_ONCE(1);
}

if (stackptr > 0) {
	stackptr--;
	rule = jumpstack[stackptr].rule;
	goto next_rule;
}
```
读法：
- 第一块按 `genbit` 在 `blob_gen_1` 和 `blob_gen_0` 之间选一份规则数据，求值者读到的是完整的某一代（卡里的原子切换，R11）。
- 第二块是引擎持有的遍历：外层 `for` 逐条规则，内层 `nft_rule_dp_for_each_expr` 逐个表达式；除了几个快速路径，都经 `expr_call_ops_eval` 进入种类的 `eval`。
- 每个表达式之后检查 `regs.verdict.code != NFT_CONTINUE`，不是 `NFT_CONTINUE` 就 `break`：控制流只能通过裁决寄存器表达，`eval` 自己没有返回值（R4）。
- 第三块按裁决码分派：`NFT_JUMP` 先把下一条规则压进 `jumpstack`，再落到 `NFT_GOTO` 换链重来；`NFT_RETURN` 或链走完后从栈顶弹出继续。栈满时 `WARN_ON_ONCE` 并 `return NF_DROP`（R10）。
- `default: WARN_ON_ONCE(1)` 是对未知裁决码的运行期告警（R5）。基链的缺省裁决不在这三块里，在 `net/netfilter/nf_tables_core.c:343-346`：`nft_base_chain(basechain)->policy` 被作为返回值（R6）。

## 2. 业务这边：一个实现者写了什么
`immediate` 表达式把一个常量写进寄存器；当目标寄存器是裁决寄存器时，这个常量就是规则的结论（例如 `NFT_JUMP`）。
<!-- src: net/netfilter/nft_immediate.c:18-25 -->
```c
void nft_immediate_eval(const struct nft_expr *expr,
			struct nft_regs *regs,
			const struct nft_pktinfo *pkt)
{
	const struct nft_immediate_expr *priv = nft_expr_priv(expr);

	nft_data_copy(&regs->data[priv->dreg], &priv->data, priv->dlen);
}
```
<!-- src: net/netfilter/nft_immediate.c:334-347 -->
```c
static const struct nft_expr_ops nft_imm_ops = {
	.type		= &nft_imm_type,
	.size		= NFT_EXPR_SIZE(sizeof(struct nft_immediate_expr)),
	.eval		= nft_immediate_eval,
	.init		= nft_immediate_init,
	.activate	= nft_immediate_activate,
	.deactivate	= nft_immediate_deactivate,
	.destroy	= nft_immediate_destroy,
	.dump		= nft_immediate_dump,
	.validate	= nft_immediate_validate,
	.reduce		= nft_immediate_reduce,
	.offload	= nft_immediate_offload,
	.offload_action	= nft_immediate_offload_action,
};
```
<!-- src: net/netfilter/nft_immediate.c:349-355 -->
```c
struct nft_expr_type nft_imm_type __read_mostly = {
	.name		= "immediate",
	.ops		= &nft_imm_ops,
	.policy		= nft_immediate_policy,
	.maxattr	= NFTA_IMMEDIATE_MAX,
	.owner		= THIS_MODULE,
};
```
读法：
- `nft_immediate_eval` 只把 `priv->data` 复制进 `regs->data[priv->dreg]`，没有循环、没有返回值，也不碰规则指针（R3、R4）。
- `nft_imm_ops` 填了 `eval`、`init`、`dump`、`validate` 等扩展点；其中 `.eval`、`.init`、`.dump` 是卡里标为必填的三个，`.validate` 这里填了，因为这个种类能写出跳转裁决。
- `.size` 用 `NFT_EXPR_SIZE` 告诉引擎每条规则里这个表达式占多大空间，规则行的存放由引擎负责。
- `nft_imm_type` 的 `.name` 是 `"immediate"`：规则以这个名字引用种类，`.policy` 和 `.maxattr` 声明装载参数的合法形状。

## 3. 检查：写错了谁来拦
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
<!-- src: net/netfilter/nft_immediate.c:254-270 -->
```c
if (priv->dreg != NFT_REG_VERDICT)
	return 0;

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
}
```
<!-- src: net/netfilter/nf_tables_api.c:10826-10830 -->
```c
/* 0. Validate ruleset, otherwise roll back for error reporting. */
if (nf_tables_validate(net) < 0) {
	nft_net->validate_state = NFT_VALIDATE_DO;
	return -EAGAIN;
}
```
读法：
- `nft_chain_validate` 在整个规则集生效前走一遍：深度到 `NFT_JUMP_STACK_SIZE` 返回 `-EMLINK`；跳转目标是基链返回 `-ELOOP`（R7）。`BUILD_BUG_ON` 在编译期断言栈上界不超过 255。
- 第二块对每条规则的每个表达式调用 `expr->ops->validate`；`if (!expr->ops->validate) continue;` 说明 `validate` 是可选扩展点，为空就跳过。所以「引用子链的种类必须实现 `validate`」没有任何检查挡着，只靠约定（R9）。
- `nft_immediate_validate` 是实现者这一侧：只有目标是 `NFT_REG_VERDICT` 且码为 `NFT_JUMP`、`NFT_GOTO` 时，才 `level++` 后递归 `nft_chain_validate`。它写错（比如漏掉递归）时，深度和环路检查就看不到这条跳转。
- `nf_tables_commit` 里 `nf_tables_validate(net) < 0` 就返回 `-EAGAIN`，此时还没有翻转代际，旧规则集继续有效；翻转发生在后面的 `net/netfilter/nf_tables_api.c:10880`，那一行是 `net->nft.gencursor = nft_gencursor_next(net)`（R7、R11）。
- 未知种类名在装载路径上被拒绝：`nft_expr_type_get` 在 `net/netfilter/nf_tables_api.c:3390` 返回 `ERR_PTR(-ENOENT)`（R8）。
- 「规则可导出再原样装回」（R12）在这里没有任何检查，每个种类各写各的 `dump`，这一条只靠约定。

## 4. 对照规格卡
| 卡里的元素 | 这个例子里的位置 |
|---|---|
| 固定流程：整表校验 | `net/netfilter/nf_tables_api.c:4091` 的 `nft_chain_validate`，在提交路径 `:10827` 的 `nf_tables_validate` 调用 |
| 固定流程：原子切换 | `net/netfilter/nf_tables_core.c:267-270` 的 `blob_gen_1` 与 `blob_gen_0`；`net/netfilter/nf_tables_api.c:10880` 的 `gencursor` |
| 固定流程：引擎求值与跳转栈 | `net/netfilter/nf_tables_core.c:274-336` 内的 `jumpstack` 与 `nft_rule_next`（函数 `nft_do_chain`） |
| 扩展点：`eval` | `net/netfilter/nft_immediate.c:18` 的 `nft_immediate_eval` |
| 扩展点：`validate` | `net/netfilter/nft_immediate.c:246` 的 `nft_immediate_validate`，在 `:343` 填入 |
| 扩展点：种类名与参数策略 | `net/netfilter/nft_immediate.c:349-355` 的 `nft_imm_type` |
| R4 只经裁决码表达控制流 | `net/netfilter/nf_tables_core.c:287` 的 `regs.verdict.code` 检查 |
| R5 未知裁决码告警 | `net/netfilter/nf_tables_core.c:329` 的 `WARN_ON_ONCE` |
| R7 装载期校验 | `net/netfilter/nf_tables_api.c:4098-4104` 的 `-EMLINK`、`-ELOOP` |
| R9 `validate` 可选 | `net/netfilter/nf_tables_api.c:4118`，只靠约定 |
| R10 循环有上界 | `net/netfilter/nf_tables_core.c:317` 的 `NFT_JUMP_STACK_SIZE` |
