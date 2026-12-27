# S28 声明式字段表：源码走读

> 规格卡：[S28 声明式字段表](../S28-declarative-field-table.md)｜源码：Linux 7.0｜实例：VFS 挂载参数表（`fs_parameter_spec`）
> 下面的代码块逐字摘自所标位置，只统一去掉了缩进；块与块之间跳过的行没有贴出来。

<!-- gen:what:begin -->
## 这个构形是什么

每个字段的类型、范围、是否必填、默认值写成表里的一行，由通用的解析器统一校验；业务代码拿到的已经是校验过的值。

- **生活里**：办事表格背面的填写说明：每一栏填什么、几位数、是否必填，窗口按说明统一审核。
- **业务里**：接口入参校验、配置项定义、导入文件的列定义、表单定义。
- **属于**：[X03 表驱动](../X03-table-driven.md)，一行一个业务元素，加需求就是加一行。同一个构形下的其它变体：[S24 操作定义表](../S24-operation-table.md)、[S23 规则表](../S23-rule-table.md)、[S05 例外表](../S05-quirk-table.md)、[S50 分层取值](../S50-layered-settings.md)、[S52 对接方参数表](../S52-peer-parameter-table.md)、[S30 单一事实源](../S30-single-source.md)。
- **下面三节怎么读**：第 1 节看框架固定了什么流程；第 2 节看一个真实的实现者只写了哪些代码；第 3 节看写错的时候由谁拦下，这决定了哪些规则可以交给机器检查。
<!-- gen:what:end -->

## 这个例子讲什么
选的是 VFS 挂载参数：引擎是 `fs/fs_parser.c` 的 `__fs_parse` 加 `fs/fs_context.c` 的 `vfs_parse_fs_param`，字段表是文件系统自己声明的 `fs_parameter_spec` 数组。实现者取 `fs/fuse/inode.c` 的 `fuse_fs_parameters`：表里每行一个挂载选项，处理函数只对引擎返回的编号做 `switch`。读完能看到：查行、类型转换、未知键被点名拒绝，以及表本身写错时谁来发现。

## 1. 框架这边：固定的流程
<!-- src: fs/fs_parser.c:104-134 -->
```c
int __fs_parse(struct p_log *log,
	     const struct fs_parameter_spec *desc,
	     struct fs_parameter *param,
	     struct fs_parse_result *result)
{
	const struct fs_parameter_spec *p;

	result->uint_64 = 0;

	p = fs_lookup_key(desc, param, &result->negated);
	if (!p)
		return -ENOPARAM;

	if (p->flags & fs_param_deprecated)
		warn_plog(log, "Deprecated parameter '%s'", param->key);

	/* Try to turn the type we were given into the type desired by the
	 * parameter and give an error if we can't.
	 */
	if (is_flag(p)) {
		if (param->type != fs_value_is_flag)
			return inval_plog(log, "Unexpected value for '%s'",
				      param->key);
		result->boolean = !result->negated;
	} else  {
		int ret = p->type(log, p, param, result);
		if (ret)
			return ret;
	}
	return p->opt;
}
```
<!-- src: fs/fs_context.c:140-146 -->
```c
	ret = vfs_parse_fs_param_source(fc, param);
	if (ret != -ENOPARAM)
		return ret;

	return invalf(fc, "%s: Unknown parameter '%s'",
		      fc->fs_type->name, param->key);
}
```
读法：
- `fs_lookup_key(desc, param, &result->negated)` 按键在表里查行，查不到返回 `-ENOPARAM`，不在这里报错，对应固定流程第 1 步；这个返回值把「未知键」交给上一层决定。
- `p->flags & fs_param_deprecated` 检查行上的标志，弃用的参数只 `warn_plog`，不拒绝，对应固定流程第 2 步。
- `is_flag(p)` 为真的行只接受没有值的参数，带值就 `inval_plog` 拒绝；否则调用行上的 `p->type(log, p, param, result)` 把字符串转成有类型的值并校验，转换失败直接返回错误，对应固定流程第 3 步。
- 成功时 `return p->opt` 返回行的编号，值放在 `result` 里；这是固定流程第 5 步里「返回编号加结果联合体」的去向方式。
- 第二块在 `vfs_parse_fs_param` 的末尾：所有来源（LSM、文件系统的 `parse_param`、`source` 的默认处理）都不认这个键时，`invalf` 带上文件系统名和 `param->key` 拒绝，这是 R3 的「未知字段拒绝并点名」。

## 2. 业务这边：一个实现者写了什么
<!-- src: fs/fuse/inode.c:775-787 -->
```c
enum {
	OPT_SOURCE,
	OPT_SUBTYPE,
	OPT_FD,
	OPT_ROOTMODE,
	OPT_USER_ID,
	OPT_GROUP_ID,
	OPT_DEFAULT_PERMISSIONS,
	OPT_ALLOW_OTHER,
	OPT_MAX_READ,
	OPT_BLKSIZE,
	OPT_ERR
};
```
<!-- src: fs/fuse/inode.c:789-801 -->
```c
static const struct fs_parameter_spec fuse_fs_parameters[] = {
	fsparam_string	("source",		OPT_SOURCE),
	fsparam_u32	("fd",			OPT_FD),
	fsparam_u32oct	("rootmode",		OPT_ROOTMODE),
	fsparam_uid	("user_id",		OPT_USER_ID),
	fsparam_gid	("group_id",		OPT_GROUP_ID),
	fsparam_flag	("default_permissions",	OPT_DEFAULT_PERMISSIONS),
	fsparam_flag	("allow_other",		OPT_ALLOW_OTHER),
	fsparam_u32	("max_read",		OPT_MAX_READ),
	fsparam_u32	("blksize",		OPT_BLKSIZE),
	fsparam_string	("subtype",		OPT_SUBTYPE),
	{}
};
```
<!-- src: fs/fuse/inode.c:822-832 -->
```c
opt = fs_parse(fsc, fuse_fs_parameters, param, &result);
if (opt < 0)
	return opt;

switch (opt) {
case OPT_SOURCE:
	if (fsc->source)
		return invalfc(fsc, "Multiple sources specified");
	fsc->source = param->string;
	param->string = NULL;
	break;
```
<!-- src: fs/fuse/inode.c:841-851 -->
```c
case OPT_FD:
	ctx->fd = result.uint_32;
	ctx->fd_present = true;
	break;

case OPT_ROOTMODE:
	if (!fuse_valid_type(result.uint_32))
		return invalfc(fsc, "Invalid rootmode");
	ctx->rootmode = result.uint_32;
	ctx->rootmode_present = true;
	break;
```
读法：
- `fuse_fs_parameters[]` 的每一行是一个字段：键（如 `"fd"`）、类型（`fsparam_u32`、`fsparam_flag`、`fsparam_string` 等宏）、编号（`OPT_FD` 等）。表以 `{}` 结尾，没有别的结构。
- 类型是表里的扩展点，字符串到整数的转换由 `fsparam_u32` 选定的 `p->type` 完成，处理函数里没有解析代码。
- `opt = fs_parse(fsc, fuse_fs_parameters, param, &result)` 之后 `if (opt < 0) return opt;`，未知键和类型不符都在这一步被挡住，后面的 `switch` 只会看到表里有的编号（R8）。
- `case OPT_FD` 直接取 `result.uint_32`，拿到的已经是转好的整数；`OPT_ROOTMODE` 多了一个 `fuse_valid_type` 检查，说明范围校验在这里并没有全部写进表里。
- 编号枚举 `OPT_*` 与表是两处手写的，页面里看不到任何机制核对它们一一对应。

## 3. 检查：写错了谁来拦
<!-- src: fs/fs_parser.c:387-406 -->
```c
bool fs_validate_description(const char *name,
	const struct fs_parameter_spec *desc)
{
	const struct fs_parameter_spec *param, *p2;
	bool good = true;

	for (param = desc; param->name; param++) {
		/* Check for duplicate parameter names */
		for (p2 = desc; p2 < param; p2++) {
			if (strcmp(param->name, p2->name) == 0) {
				if (is_flag(param) != is_flag(p2))
					continue;
				pr_err("VALIDATE %s: PARAM[%s]: Duplicate\n",
				       name, param->name);
				good = false;
			}
		}
	}
	return good;
}
```
<!-- src: fs/filesystems.c:77-79 -->
```c
if (fs->parameters &&
    !fs_validate_description(fs->name, fs->parameters))
	return -EINVAL;
```
读法：
- `fs_validate_description` 遍历表，对每一行和它前面的行做 `strcmp`，同名则 `pr_err` 并把 `good` 置假，这是 R1「一个字段一行，键唯一」；`is_flag(param) != is_flag(p2)` 时允许同名，因为带值和不带值的同名参数是两种行。
- `register_filesystem` 在登记时调用它，失败返回 `-EINVAL`，所以重名的表在文件系统注册时就被拒绝，不会等到挂载。
- 这个检查体被 `#ifdef CONFIG_VALIDATE_FS_PARSER` 包着（`fs/fs_parser.c:381` 和 `:407`），配置里没有打开时没有检查，所以这条强制取决于内核配置。
- 校验未知键和类型不符（第 1 节）由引擎控制流保证，挂载时每次都执行，不依赖配置。
- `OPT_*` 枚举与表的行是否一一对应、`fuse_valid_type` 这类范围检查是否该写进表里，页面里没有看到任何检查，这些只靠约定。

## 4. 对照规格卡
| 卡里的元素 | 这个例子里的位置 |
|---|---|
| 固定流程 1：按键在表里查行 | `fs/fs_parser.c:113` 的 `fs_lookup_key`，查不到返回 `-ENOPARAM`（`:115`） |
| 固定流程 2：行上的标志 | `fs/fs_parser.c:117-118` 的 `fs_param_deprecated` |
| 固定流程 3：按类型转换并校验 | `fs/fs_parser.c:129` 的 `p->type(log, p, param, result)` |
| 固定流程 4：结构化报错 | `fs/fs_context.c:144` 的 `invalf`，带文件系统名和键名 |
| 固定流程 5：值的去向 | `fs/fs_parser.c:133` 返回 `p->opt`；`fs/fuse/inode.c:842` 取 `result.uint_32` |
| 扩展点：名字、类型、编号 | `fs/fuse/inode.c:789-801` 的 `fuse_fs_parameters[]` |
| R1 键唯一 | `fs/fs_parser.c:387` 的 `fs_validate_description`，登记处 `fs/filesystems.c:77-79` |
| R3 未知字段拒绝并点名 | `fs/fs_context.c:144-145` |
| R8 校验先于业务 | `fs/fuse/inode.c:822-824` 先 `fs_parse`，再 `switch (opt)` |
