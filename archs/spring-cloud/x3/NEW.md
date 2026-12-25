# 规格卡以外的新写法：Spring Cloud 里的全部实例

[← X03 表驱动](README.md)

> 由 `tools/arch_build.py` 生成，不要手改。源码 `2026.0.1（13 个仓库，各自的提交号见 data/zones.json）`。

共 1 处。点实例名看它的卡片：说明、逐字源码、归类依据。要写代码，看每种写法下面列的例子页。

## 一行一个数据来源，按清单顺序叠成一份

「要从哪几个地方读配置由我们列」「后面的盖前面的」「有的可以没有，有的缺了不许启动」「总部表、区域表、特批表合起来用」。 别用的时候：层数和次序固定、不由使用者列：看『几层设置叠起来』。

照着写：[一行一个数据来源，按声明顺序叠起来（CommonPropertySourceLocator）](NEW-source-list.md)

**贴合（1）**

| 实例 | 解决什么 | 写错了谁来拦 |
|---|---|---|
| [配置来源声明表与逐条取数合并（SourceConfigProperties.Source / NormalizedSource / CommonPropertySourceLocator）](cases/Z18-01.md) `Z18-01` | 要从哪些 ConfigMap、密钥读配置，由使用者一行行声明；框架补缺省值、归一化、去重，逐条读取后合成一个组合属性源。 | 来源种类由 sealed 的 NormalizedSource 限定为四种，编译器拦；行里字段绑定错由 Boot 绑定在启动时报；名字写错不报错，读不到就是空来源。去重按 equals，只比名字（或标签）加命名空间。 |

