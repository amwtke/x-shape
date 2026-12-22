# X17 缓存与失效：Spring Framework 里的实例

[← 总览](../README.md) · [构形说明](../../../shapes/X17-cache-and-invalidation.md) · [速查](../../SHAPES.md)

> 由 `tools/arch_build.py` 生成，不要手改。源码 `v7.1.1 @ e800fef56002`。

**回答的问题**：算过或取回来的结果想留一份下次直接用：源头变了，这一份怎样作废？谁来发现它过期了？

共 65 处，其中 10 处贴合。「贴合」是框架、扩展点、检查三样都对得上；「部分」是缺一样，或者写法不同。

## 先选变体，再看例子

| 变体 | 什么时候选它 | 照着写的例子 | 全部实例 |
|---|---|---|---|
| [S38 未命中填充（Fill on Miss）](../../../shapes/S38-fill-on-miss.md) | 先定怎么填：没有就由框架去取，同一份同时只取一次。另外两种都建在它上面。 | [同一个键只让一个调用去取（Cache.get(key, valueLoader)）](S38-cache-get-loader.md)<br>[按键缓存对象，连“没有”一起记（AbstractCachingViewResolver）](S38-view-cache.md) | [贴合 6，部分 39](S38.md) |
| [S39 改时通知失效（Invalidate on Change）](../../../shapes/S39-invalidate-on-change.md) | 改源头的地方数得过来，改的一方找得到所有副本：改的时候通知它们作废。 | [改配置走统一方法，顺手清缓存并通知（AdvisedSupport）](S39-advice-changed.md)<br>[改了定义，派生的缓存全部作废（DefaultListableBeanFactory）](S39-cascade-reset.md) | [贴合 2，部分 10](S39.md) |
| [S40 用时校验（Validate on Use）](../../../shapes/S40-validate-on-use.md) | 改的一方找不到副本（太多，或者在别的进程、别的机器上）：源头只管把版本号加一，用的人每次用之前比一下。 | [过了期限才比时间戳，一人刷新别人用旧的（ReloadableResourceBundleMessageSource）](S40-message-reload.md)<br>[隔一会儿看文件改没改，改了才重建（RefreshableScriptTargetSource）](S40-refreshable-script.md) | [贴合 2，部分 6](S40.md) |

## 可以再分细的地方

复核者提出的建议，只有这一个框架的证据，还没有并进规格卡。

| 变体 | 写法 | 怎么区分 | 证据 |
|---|---|---|---|
| S38 | **单飞填充（原子取或建，或锁内二次检查）** | 两个线程同时未命中同一键时，填充函数是否保证只调一次？ | `Z01-01` 单例按名只创建一次、`Z01-15` FactoryBean 产品缓存、`Z05-03` 同键单次加载 Cache.get、`Z12-09` 一次性惰性单例 SingletonSupplier、`Z29-16` 视图对象缓存、`Z30-15` 测试上下文缓存、`Z04-19` 注解表达式的解析缓存 CachedExpressionEvaluator、`Z09-16` 切点匹配结果缓存、`Z15-14` 按 DataSource 缓存错误码表 SQLErrorCodesFactory、`Z21-15` JAXBContext 按类型缓存、`Z11-12` 声明文件解析结果缓存：SpringFactoriesLoader.cache |
| S38 | **先查后放、重复算无害** | 填充是否纯函数、结果可互换，因而并发时允许各算一遍再留一份？ | `Z05-10` 按、`Z16-08` 事务属性解析结果缓存、`Z21-18` 转换器的「先查后放」元数据缓存、`Z24-10` 参数的命名值信息缓存、`Z25-22` 按参数缓存解析结论、`Z10-24` 桥接方法与类型变量解析结果缓存、`Z02-06` 类内省结果缓存、`Z14-10` 反射成员与类型的解析缓存 |
| S38 | **连“没有”一起记** | 查无结果时是否放一个占位值，让下次直接得到“没有”？ | `Z29-16` 视图对象缓存、`Z25-34` 异常匹配结果缓存、`Z05-10` 按、`Z16-08` 事务属性解析结果缓存、`Z04-23` MessageFormat 解析结果缓存、`Z05-13` JSR-107 异常结果缓存 |
| S38 | **有界缓存（淘汰或停用）** | 键的取值能否被外部输入撑大，需要容量上限？ | `Z12-08` 定容缓存 ConcurrentLruCache、`Z29-16` 视图对象缓存、`Z30-15` 测试上下文缓存、`Z15-15` 命名参数 SQL 解析结果缓存 NamedParameterJdbcTemplate、`Z25-34` 异常匹配结果缓存、`Z10-19` 元数据读取结果缓存 |
| S38 | **生命周期节点整表清** | 缓存是否不跟踪源变化，只在固定节点（上下文刷新完、单例建完）整体丢弃？ | `Z10-06` 注解内省结果缓存与统一清空、`Z10-12` 泛型类型解析的实例缓存与清空、`Z12-07` 反射结果静态缓存与统一清空 ReflectionUtils / ClassUtils、`Z02-06` 类内省结果缓存、`Z09-16` 切点匹配结果缓存 |
| S39 | **改源方法里直接清自己的派生表** | 失效是否只清改源对象自己手里的那张表，而不经任何登记的回调？ | `Z01-08` 后处理器分类缓存随列表变更失效、`Z04-14` 按、`Z07-02` 转换器匹配结果缓存 |
| S39 | **登记回调、逐个通知** | 缓存持有者能否另行登记，让改源入口挨个回调它作废？ | `Z01-11` 改定义时的级联失效、`Z09-06` 代理配置改动与链缓存失效 |
| S39 | **定点作废或就地修补** | 改源时是否只处理受影响的键（删掉或改写），而不是整表清？ | `Z01-12` 按类型查名字的缓存、`Z20-08` 订阅目的地缓存、`Z18-28` 目的地缓存与失效 CachingDestinationResolver |
| S40 | **用前比版本或时间戳** | 使用前能否从源头读到版本/修改时间来比？ | `Z04-22` 资源文件消息的缓存与按时间戳重载、`Z08-15` 脚本修改检查与热刷新 RefreshableScriptTargetSource / ScriptSource.isModified、`Z25-07` 条件请求判定 |
| S40 | **先用，用坏了才丢** | 过期是否靠使用时出错（或现场类型核对失败）才发现，然后走慢路重取？ | `Z02-12` 注入实参解析缓存、`Z14-09` AST 节点上的访问器命中缓存、`Z14-12` 解释转编译的升级与回退 SpelExpression.checkCompile / compileExpression |

## 主要归在别处，但也用到它

- `Z01-09` 合并定义后处理与重置通知（MergedBeanDefinitionPostProcessor） → X12/NEW
- `Z01-16` 自定义作用域 SPI（Scope / registerScope） → X01/S02
- `Z03-03` 构建期组件索引（spring.components / CandidateComponentsIndex） → X02/S32
- `Z03-17` 配置类 CGLIB 增强：@Bean 方法互调改为向容器要（ConfigurationClassEnhancer） → OUT
- `Z05-15` 事务内缓存写延后到提交后 TransactionAwareCacheDecorator → X11/S19
- `Z16-02` 按限定名查找并缓存事务管理器（TransactionAspectSupport.determineTransactionManager） → X01/S02
- `Z17-16` 绑定标记抽象与命名参数展开（BindMarkers / NamedParameterExpander） → X04/S07
- `Z17-25` Hibernate 组件由容器创建并回退（SpringBeanContainer） → OUT
- `Z18-08` 监听连接恢复与退避 recoverAfterListenerSetupFailure → X07/NEW
- `Z18-10` 单连接共享代理 SingleConnectionFactory → X12/S41
- `Z18-22` @JmsListener 扫描与端点登记 → X02/S32
- `Z19-21` 异常处理方法解析（@MessageExceptionHandler 与全局建议） → X01/S02
- `Z23-03` 容器过滤器代理到 Spring bean（DelegatingFilterProxy） → OUT
- `Z23-28` 会话空闲过期与清扫（ExpiredSessionChecker） → X16/S37
- `Z26-33` 资源版本策略 VersionStrategy → X01/S02
- `Z26-35` 静态资源响应流程 ResourceWebHandler → X05/P01
- `Z27-12` ServerResponse 写出模板（AbstractServerResponse.writeTo → writeToInternal） → X05/P01
- `Z29-08` @ExceptionHandler 查找与回退（ExceptionHandlerExceptionResolver） → X01/S02
- `Z30-14` 上下文定制器（ContextCustomizerFactory / ContextCustomizer） → X12/NEW
- `Z30-16` 上下文缓存的容量淘汰（DefaultContextCache.evictLruContextIfNecessary） → X13/NEW
- `Z30-17` 加载失败次数阈值（failureThreshold） → X07/NEW
- `Z30-21` 上下文层级（@ContextHierarchy 与父上下文链） → X02/S14
