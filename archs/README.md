# 成熟框架里的构形

[← 回到首页](../README.md)

拿固定版本的框架源码，逐个文件对照 17 个构形和 44 个变体，把认出来的实例和真实代码存在这里，给写代码的模型当例子和佐证。

## 写代码时怎么用

拿着一句需求来的，直接打开框架目录的 `README.md`（现在只有 [spring/README.md](spring/README.md)）。那一页是路由表的第一级：按「需求里在说什么」找到一个构形，打开它的选型页；选型页是第二级，按「需求里出现什么」找到一种写法，打开那一行的例子页，照它最后一节「照着写」的规则和骨架写。一共读三页，不用先读下面两个文件。

## 做这件事的人看

- [METHOD.md](METHOD.md)：怎么清点、怎么复核、怎么算做完整
- [SHAPES.md](SHAPES.md)：17 个构形、44 个变体的速查（很长，清点和复核时对照用）

## 排期

一个项目算一批，一批做完整了才开下一批。

| 顺序 | 项目 | 目录 | 状态 |
|---|---|---|---|
| 1 | Spring Framework 7.1.1 | [`spring/`](spring/README.md) | 完成（2026-12-23），同日做了第二遍复核并重排了文档 |
| 2 | Spring Security | `spring-security/` | 未开始 |
| 3 | Spring Boot，第 1 部分 | `spring-boot/` | 未开始 |
| 4 | Spring Boot，第 2 部分 | `spring-boot/` | 未开始 |
| 之后 | [spring.io/projects](https://spring.io/projects) 上的其余项目，顺序待定 | | 未开始 |

排期之外：[`pipeliner/`](pipeliner/README.md) 只借了一页，给 Spring 里没有实例的 X09 数据流图当例子，没有做全量清点。[`own/`](own/README.md) 是照规格卡自己写的例子，填框架里没有实例的空，不算证据；目前一页：S33 批量打款中途宕机后的恢复。
