# Node.js 生态 里的构形

> 17 个构形在 Node.js 生态 里各自对应什么。每一行都对照官方文档或官方源码核对过，出处在最后一列；核对日期 2026-12-15，所看的版本见出处链接。
> 构形和变体的含义见 [构形目录](../README.md)。

| 构形 | 变体 | 在哪里 | 怎么对上的 | 出处 |
|---|---|---|---|---|
| X01 | S01 | Node 核心 `readable._read()`、`writable._write()`、`_final()`、`_destroy()` | 实现流只填这几个下划线方法，缓冲和背压由基类管。 | [文档](https://nodejs.org/api/stream.html) |
| X01 | S02 | Express `app.engine(ext, fn)` | 按文件扩展名登记模板引擎，渲染时按扩展名取。 | [源码](https://github.com/expressjs/express/blob/master/lib/application.js) |
| X01 | S02 | Passport `passport.use(strategy)`、`passport.authenticate('local')` | 策略按名字登记，认证时按名字取用。 | [文档](https://www.passportjs.org/concepts/authentication/strategies/) |
| X02 | S32 | NestJS `@Injectable()`、`@Controller()`、`@Module()` | 部分对应：类上用装饰器声明身份，容器据此装配，但仍要在 `@Module` 的清单里列出。 | [文档](https://docs.nestjs.com/providers)、[文档](https://docs.nestjs.com/modules) |
| X03 | S24 | Fastify `fastify.route({ schema, preHandler, handler })` | 一个路由的校验规则、前置钩子和处理函数声明在同一个对象里。 | [文档](https://github.com/fastify/fastify/blob/main/docs/Reference/Routes.md) |
| X03 | S28 | Ajv（JSON Schema 校验器） | 字段规则写成 JSON Schema 数据，Ajv 按它生成通用的校验函数。 | [文档](https://github.com/ajv-validator/ajv) |
| X03 | S30 | `package.json` 的 `"exports"` | 包对外有哪些入口写在这一处，import 与 require 可各指一个文件。 | [文档](https://nodejs.org/api/packages.html) |
| X03 | S23 | ESLint 配置里的 rules | 部分对应：规则 ID 对应级别（off、warn、error）和选项，改检查就是改配置。 | [文档](https://github.com/eslint/eslint/blob/main/docs/src/use/configure/rules.md) |
| X04 | S06 | Express `req.accepts()`、`res.format()` | 按请求的 Accept 头和服务端备好的格式协商，挑一个都认的。 | [源码](https://github.com/expressjs/express/blob/master/lib/response.js)、[源码](https://github.com/expressjs/express/blob/master/lib/request.js) |
| X04 | S06 | Node 核心 `tls.createServer()` 的 `ALPNProtocols` | 双方各报自己支持的协议，在一条 TLS 连接上协商出共用的那个。 | [文档](https://nodejs.org/api/tls.html) |
| X04 | S29 | Node-API（`node_api.h`、`NAPI_VERSION`） | 扩展声明要用的 Node-API 版本，已编译的扩展在后续大版本上免重新编译。 | [文档](https://nodejs.org/api/n-api.html) |
| X04 | S07 | Node 核心 Stream 与 `Buffer` | 部分对应：流只处理字符串、`Buffer`、`TypedArray`，各模块共用这套表示。 | [文档](https://nodejs.org/api/stream.html) |
| X04 | S07 | ESTree（JavaScript 语法树规范） | 部分对应：社区标准的语法树格式，供解析、转换、检查类工具共用。 | [文档](https://github.com/estree/estree) |
| X05 | P01 | Koa `app.use((ctx, next) => …)`、Express `app.use()` | 中间件成栈，每个靠 `next()` 把请求交给下游。 | [文档](https://github.com/koajs/koa/blob/master/docs/guide.md)、[文档](https://expressjs.com/en/guide/using-middleware.html) |
| X05 | P01 | npm 脚本 `preinstall`、`install`、`postinstall` | 安装流程里固定顺序的步骤，每一步可以有也可以没有。 | [文档](https://github.com/npm/cli/blob/latest/docs/lib/content/using-npm/scripts.md) |
| X05 | S08 | Knex 迁移文件的 `exports.up`、`exports.down` | 每个迁移一对做与撤销的函数，`migrate:rollback` 撤销最近一批。 | [文档](https://knexjs.org/guide/migrations.html) |
| X05 | S09 | Node 核心 `stream.pipeline()` | 出错时对其余尚未结束的流调用 `destroy(err)`，不留下没关的流。 | [文档](https://nodejs.org/api/stream.html) |
| X05 | S09 | `using` 声明与 `Symbol.dispose`（Node 24.0.0 起） | 离开作用域时，按声明的相反顺序调用各资源的释放方法。 | [文档](https://nodejs.org/en/blog/release/v24.0.0)、[文档](https://developer.mozilla.org/en-US/docs/Web/JavaScript/Reference/Statements/using) |
| X06 | S11 | React 的 render 阶段与 commit 阶段 | 部分对应：render 只做纯计算，算出的差异要到 commit 阶段才去改 DOM。 | [文档](https://react.dev/learn/render-and-commit) |
| X06 | S11 | npm 的 `write-file-atomic` | 先写临时文件，写完再用 `rename` 换成目标文件。 | [源码](https://github.com/npm/write-file-atomic/blob/main/lib/index.js) |
| X06 | S11 | Sequelize `sequelize.transaction(async t => …)` | 回调正常返回就提交，抛出错误就整体回滚。 | [文档](https://sequelize.org/docs/v6/other-topics/transactions/) |
| X07 | S13 | `p-retry` 的 `pRetry(fn, { retries })` | 部分对应：重试循环在库里，业务只给一个可以重做的函数；触发的是失败，不是冲突，不要照 S13 写。 | [文档](https://github.com/sindresorhus/p-retry/blob/main/readme.md) |
| X07 | S13 | `async-retry` 的 `retry(fn, { retries })` | 部分对应：函数抛错就由库重试，想放弃时调用 `bail`；触发的是失败，不是冲突，不要照 S13 写。 | [文档](https://github.com/vercel/async-retry) |
| X07 | S13 | MongoDB Node 驱动 `session.withTransaction()` | 回调或提交带 `TransientTransactionError` 标签时，驱动重新执行整个回调。 | [源码](https://github.com/mongodb/node-mongodb-native/blob/main/src/sessions.ts) |
| X07 | S12 | PM2 的 `kill_timeout`、`exp_backoff_restart_delay` | 先发 SIGINT，超过 `kill_timeout` 再 SIGKILL；崩溃重启的间隔每次乘 1.5。 | [文档](https://pm2.keymetrics.io/docs/usage/signals-clean-restart/)、[文档](https://pm2.keymetrics.io/docs/usage/restart-strategies/) |
| X08 | P02 | Promise 的三种状态 | 只有 pending、fulfilled、rejected 三态，落定后不能再改。 | [文档](https://developer.mozilla.org/en-US/docs/Web/JavaScript/Reference/Global_Objects/Promise) |
| X08 | P02 | XState `createMachine()` | 把状态、事件和转移写成一份声明，由库来驱动。 | [文档](https://github.com/statelyai/xstate) |
| X09 | P03 | Node 核心 `readable.pipe()`、`stream.pipeline()` | 数据一块块流过串起来的各段，段与段之间有缓冲和背压。 | [文档](https://nodejs.org/api/stream.html) |
| X10 | S16 | Node 核心 `server.close()` | 不再接受新连接并关掉空闲连接（v19.0.0 起），其余等请求结束后关闭。 | [文档](https://nodejs.org/api/http.html) |
| X10 | S16 | `server.closeIdleConnections()`、`server.closeAllConnections()`（v18.2.0 起） | 等不及时的加码手段：前者只关空闲连接，后者连正在处理的也一并关掉。 | [文档](https://nodejs.org/api/http.html) |
| X10 | S15 | libuv `uv_ref()`、`uv_unref()`；Node `server.unref()` | 部分对应：事件循环里还有活跃且被引用的句柄，进程就不退出。 | [文档](https://docs.libuv.org/en/v1.x/handle.html)、[文档](https://nodejs.org/api/net.html) |
| X10 | S15 | PM2 `wait_ready` 加 `process.send('ready')` | 进程自己报告就绪后，PM2 才把它算作上线。 | [文档](https://pm2.keymetrics.io/docs/usage/signals-clean-restart/) |
| X11 | S18 | Node 核心 `fs.readFile(path, callback)`；libuv `uv_queue_work()` | 把活交给线程池，做完在事件循环线程里回调一次。 | [文档](https://nodejs.org/api/fs.html)、[文档](https://docs.libuv.org/en/v1.x/threadpool.html) |
| X11 | S19 | Node 核心 `process.nextTick()` | 回调进 next tick 队列，当前 JavaScript 栈跑完后、事件循环继续前清空。 | [文档](https://nodejs.org/api/process.html) |
| X11 | S21 | libuv 事件循环 | 部分对应：回调都在循环所在的单个线程里依次触发。 | [文档](https://docs.libuv.org/en/v1.x/design.html) |
| X11 | S21 | DataLoader `new DataLoader(batchFn)` | 同一个执行帧内的多次 `load(key)` 合并成一次批量加载。 | [文档](https://github.com/graphql/dataloader) |
| X11 | S21 | React 18 的自动批处理 | 把多次状态更新合并成一次重新渲染，Promise 和定时器里的更新也合并。 | [文档](https://react.dev/blog/2022/03/29/react-v18) |
| X12 | S20 | Node 核心 `EventEmitter`、`diagnostics_channel` | 发布方只管触发，订阅者各自登记，触发时按登记顺序同步调用。 | [文档](https://nodejs.org/api/events.html)、[文档](https://nodejs.org/api/diagnostics_channel.html) |
| X12 | S41 | Express 中间件的 `next()` | 部分对应：每个中间件自己决定调不调 `next()`，但一般不在它返回后再做事；不结束响应也不调 `next()`，请求就卡在那里。 | [文档](https://expressjs.com/en/guide/using-middleware.html) |
| X12 | S22 | Fastify `fastify.addHook()` 的请求钩子 | 固定顺序是 onRequest、preParsing、preValidation、preHandler、preSerialization、onSend、onResponse。 | [文档](https://github.com/fastify/fastify/blob/main/docs/Reference/Lifecycle.md)、[文档](https://github.com/fastify/fastify/blob/main/docs/Reference/Hooks.md) |
| X12 | S22 | webpack 依赖的 tapable：`SyncBailHook`、`SyncWaterfallHook` | 钩子类名定合并规则：Bail 有返回值就停，Waterfall 把返回值传给下一个。 | [文档](https://github.com/webpack/tapable) |
| X12 | S41 | Koa 的 `await next()` | 每个中间件手里只有下一层，`next()` 之前的代码先跑、之后的代码在回来时跑，调不调 `next()` 由这一层自己定。 | [文档](https://github.com/koajs/koa/blob/master/docs/guide.md) |
| X13 | S27 | Node 核心 `writable.write()` 返回 false、`'drain'` 事件 | 缓冲超过 `highWaterMark`，`write()` 返回 false，应等 `'drain'` 再写。 | [文档](https://nodejs.org/api/stream.html) |
| X13 | S26 | `new http.Agent({ maxSockets, maxTotalSockets })` | `maxSockets` 限每个主机，`maxTotalSockets` 限所有主机合计，默认都是 Infinity。 | [文档](https://nodejs.org/api/http.html) |
| X14 | S31 | React Hooks 规则与 `eslint-plugin-react-hooks` | Hook 只能在组件或自定义 Hook 的顶层调用，由 lint 插件检查。 | [文档](https://react.dev/reference/rules/rules-of-hooks)、[文档](https://github.com/facebook/react/blob/main/packages/eslint-plugin-react-hooks/README.md) |
| X14 | S31 | worker 线程里调 `process.chdir()` | 源码里它在 worker 中被换成直接抛 `ERR_WORKER_UNSUPPORTED_OPERATION` 的函数。 | [文档](https://nodejs.org/api/worker_threads.html)、[源码](https://github.com/nodejs/node/blob/main/lib/internal/bootstrap/switches/does_not_own_process_state.js) |
| X14 | S31 | Node-API `napi_threadsafe_function` | 文档规定附加线程不能直接用 `napi_env` 调 JavaScript，须经它来回调。 | [文档](https://nodejs.org/api/n-api.html) |
| X15 | S35 | arborist 的 `reify`、`Diff.calculate` | 把期望的依赖树和磁盘上实际的树求差，只对增、删、改的节点动手，没变的原样保留。 | [源码](https://github.com/npm/cli/blob/latest/workspaces/arborist/lib/arborist/reify.js) |
| X16 | S36 | `request.setTimeout()` | 部分对应：客户端请求的套接字空闲到点触发 `'timeout'`，回调里要自己调 `request.destroy()`，不调请求就不会被销毁；框架没有规定几种结果。 | [文档](https://nodejs.org/api/http.html) |
| X16 | S37 | `server.keepAliveTimeout` | 部分对应：服务器给空闲的长连接计时，到点把连接关掉；每次来新请求就重新算，客户端不用显式续约。 | [文档](https://nodejs.org/api/http.html) |
| X17 | S38 | `require.cache` | 部分对应：模块第一次 `require` 才加载，之后按解析出的文件名直接取缓存；删掉缓存里的键，下次 `require` 就重新加载。但没有「同键只填一次」的并发规定（同步加载），也没有记「没有」。 | [文档](https://nodejs.org/api/modules.html) |

## 没有对上的

- X01 S04：Express 路由与中间件按顺序逐个匹配这一说，官方文档里没有查到明确的说法，已删除。
- X02 S32：原生扩展的 `NODE_MODULE`、`NAPI_MODULE_INIT` 只是声明初始化函数，由 `require()` 按路径加载，没有扫描收集再统一拉起，已删除；只有 NestJS 装饰器部分对应。
- X03 S28 中的 Zod 与 Joi 没有查到官方出处，只保留 Ajv。
- 2026-12-16 增补的变体里，没有核对到可靠对应物的有：X15 的 S33 意图日志与重放、X15 的 S34 待办标记与重做、X17 的 S39 改时通知失效、X17 的 S40 用时校验；不硬补。

## 核对记录

候选 48 行，保留 46 行（其中改写 17 行），删除 2 行，新增 1 行（把 `p-retry` 与 `async-retry` 拆成两行）。

2026-12-16 增补 X15 恢复与对账、X16 期限与心跳、X17 缓存与失效三个构形和 X12 的 S41 同接口套层：候选 5 行，由另一位核对者逐行打开出处核对后保留 5 行（其中改写 0 行），删除 0 行。

2026-12-23 删除 1 行：「Koa 中间件里 `await next()` 之后的代码」原来挂在 X05 的 S08 下。这段代码在里面那一层正常返回后执行，不是失败了才撤销；X12 的 S41 下已经有 Koa 的 `await next()` 一行，不另挂。
