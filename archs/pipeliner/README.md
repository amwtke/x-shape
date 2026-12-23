# pipeliner：只借了一页

[← 回到 archs](../README.md)

[pipeliner](https://github.com/amwtke/pipeliner) 是 X09 数据流图这个构形的出处。Spring Framework 里没有 X09 的实例，所以从它这里取了一页能照着写的例子，填 X09 的空。

**这个目录没有做全量清点。** 别的框架目录是把源码逐个文件对照 17 个构形；这里只有下面一页，没有条目、没有卡片、没有选型页。

| 需求里出现什么 | 照着写哪页 |
|---|---|
| 夜间批处理、月结、对账、导入导出：读一批、算一批、写一批，几道工序之间要排队和并行，最后汇总。 | [数据分批流过几道工序](x9/P03-batch-graph.md) |

- 源码版本：commit `daaaac5`（代码和 `4ba4f8b` 相同，之后只改了首页）。
- 这一页的源码块逐字核对过；骨架编译过，也实际跑过，跑了哪些情况写在页面里。核对记录在 [data/check/](data/check/)。
- 构形本身的说明在 [shapes/X09-dataflow-graph.md](../../shapes/X09-dataflow-graph.md)，pipeliner 全貌的源码走读在 [shapes/examples/P03-pipeliner.md](../../shapes/examples/P03-pipeliner.md)。

重跑检查（pipeliner 的源码放在哪里，就把第一条命令里的路径换成哪里）：

```text
python3 -I tools/excerpt_check.py --summary <pipeliner 源码目录> archs/pipeliner/x9/P03-batch-graph.md
python3 -I tools/arch_skel.py pipeliner
```
