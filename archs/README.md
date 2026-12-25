# 成熟框架里的构形

[← 回到首页](../README.md)

拿固定版本的框架源码，逐个文件对照 17 个构形和 46 个变体，把认出来的实例和真实代码存在这里，给写代码的模型当例子和佐证。

## 写代码时怎么用

拿着一句需求来的，先按需求的类别打开一个框架目录：

| 需求是什么类别 | 打开 |
|---|---|
| 登录、权限、口令、令牌、会话、验证码、一次性链接、对接第三方登录、验签名、防重放 | [spring-security/README.md](spring-security/README.md) |
| 启动、关闭、发布不断请求、停机时消息处理完再退、配置和改名、健康检查、监控、装了哪家用哪家、公共组件给别的团队用、证书和费率表运行中换新、等文件拷完再处理 | [spring-boot/README.md](spring-boot/README.md) |
| 调别的服务、网关转发、按合作方限流、熔断和兜底、换地址重试、向注册中心登记和续约、几处来的配置合并、路由表和配置运行中刷新、收发消息和死信、多台机器只许一台跑 | [spring-cloud/README.md](spring-cloud/README.md) |
| 其余的一般业务：对接、分派、重试、限流、缓存、事务后发消息、批处理、审批流 | [spring/README.md](spring/README.md) |

几类都有就都看，各管各的部分。那一页是路由表的第一级：按「需求里在说什么」找到一个构形，打开它的选型页；选型页是第二级，按「需求里出现什么」找到一种写法，打开那一行的例子页，照它最后一节「照着写」的规则和骨架写。一共读四页，不用先读下面两个文件。

## 做这件事的人看

- [METHOD.md](METHOD.md)：怎么清点、怎么复核、怎么算做完整
- [SHAPES.md](SHAPES.md)：17 个构形、46 个变体的速查（很长，清点和复核时对照用；由 `tools/arch_shapes.py` 从 `shapes/catalog.json` 生成）

## 排期

一个项目算一批，一批做完整了才开下一批。

| 顺序 | 项目 | 目录 | 状态 |
|---|---|---|---|
| 1 | Spring Framework 7.1.1 | [`spring/`](spring/README.md) | 完成（2026-12-23），同日做了第二遍复核并重排了文档 |
| 2 | Spring Security 7.2.1 | [`spring-security/`](spring-security/README.md) | 完成（2026-12-24） |
| 3 | Spring Boot 4.2.1 | [`spring-boot/`](spring-boot/README.md) | 完成（2026-12-24）。原计划拆两部分，后来一起做完 |
| 4 | Spring Cloud 2026.0.1（发布列车里的十三个项目） | [`spring-cloud/`](spring-cloud/README.md) | 完成（2026-12-25） |
| 之后 | [spring.io/projects](https://spring.io/projects) 上的其余项目，顺序待定 | | 未开始 |

排期之外：[`pipeliner/`](pipeliner/README.md) 只借了一页，给 Spring 里没有实例的 X09 数据流图当例子，没有做全量清点。[`own/`](own/README.md) 是自己写的例子，填框架里没有实例的空，不算证据；目前七页：批量打款中途宕机后的恢复、限频、收到的通知只处理一次、拼成一个完整的登录、整张表换新、消息消费者怎么停、失败的消息挪到延时重试队列。
