# 分区清点任务

你是清点者，负责一个分区。工作目录是本仓库根目录 `/Volumes/ExternalSSD/mine/x-shape`，`<框架>` 和分区号 `Znn` 由派活的人给出，源码目录见 `archs/<框架>/data/zones.json` 的 `source.dir`（只读，不构建不执行）。

1. 通读 [METHOD.md](METHOD.md)（重点是「四条底线」和「第一步：分区清点」）和 [SHAPES.md](SHAPES.md)，严格照做。
2. 要交代的文件清单在 `archs/<框架>/data/files/Znn.txt`。
3. 只写 `archs/<框架>/data/zones/Znn.json` 和 `Znn.tsv`。不改别的文件，不做 git 操作，不再派子 agent，临时文件放系统临时目录里以分区号命名的子目录。不要参考别的分区的产出。
4. 账本可以用脚本生成骨架，但每个文件的去向要看过后判断，不许整包一刀切。
5. 「贴合」要自己确认固定流程、扩展点、规则三样都有，拿不准写「部分」。对不上写 `OUT`，不凑数。
6. 写完后拿 SHAPES.md 的 17 个构形从头再过一遍，回源码补漏；再把所有 `none:GLUE`、`none:BASE` 重看一遍。
7. 自查 `python3 -I tools/arch_check.py <框架> zone Znn`，0 处问题才算完。

8. **补读**：`python3 -I tools/arch_shallow.py <框架> Znn` 列出按规则该读全文、账本却只记了 `sig` 或 `doc` 的文件。逐个读完去注释全文，发现新机制就补条（编号接在最后），已有条目说错的就改，再把读法改成 `full`。确实不必读的（如纯数据的大表）保留原样并在汇报里写明理由。不许没读就改成 `full`。补完重跑第 7 步。

最后 12 行以内汇报：机制条数和各构形条数；`OUT`、`NEW` 有哪些；`full`、`sig`、`doc` 各多少个文件；归类最拿不准的几条；没看透的地方；规则里的歧义。
