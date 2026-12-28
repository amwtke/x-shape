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
| X03 | S50 | npm 的配置分层、`npm config list` | 命令行、环境变量、项目、用户、全局、内置 npmrc、缺省值按固定次序取；`list` 按层列出，被盖掉的注明是谁盖的。缺省层要加 `-l` 才显示。 | [文档](https://github.com/npm/cli/blob/v11.21.3/docs/lib/content/using-npm/config.md)、[文档](https://github.com/npm/cli/blob/v11.21.3/docs/lib/content/commands/npm-config.md)、[源码](https://github.com/npm/cli/blob/v11.21.3/lib/commands/config.js)、[源码](https://github.com/npm/cli/blob/v11.21.3/workspaces/config/lib/index.js) |
| X03 | S52 | node-oidc-provider 的 `clients` 配置、`Client.find(clientId)` | 部分对应：一个客户端应用一行元数据，`client_id` 缺了或重了就报错，认证时按它取行，查不到即拒。差在整行到第一次取用才校验，不认识的字段直接丢掉；静态表里没有时还会问适配器（动态注册的行），实验开关打开后也可按网址现取。 | [文档](https://github.com/panva/node-oidc-provider/blob/v9.16.3/docs/README.md#clients)、[源码](https://github.com/panva/node-oidc-provider/blob/v9.16.3/lib/helpers/initialize_clients.js)、[源码](https://github.com/panva/node-oidc-provider/blob/v9.16.3/lib/models/client.js)、[源码](https://github.com/panva/node-oidc-provider/blob/v9.16.3/lib/shared/client_auth.js) |
| X03 | S52 | Auth.js（`@auth/core`）的 `providers` 列表：`GitHub()`、`Google()` 等内置定义 | 部分对应：一家一个对象（类型、签发方或各端点、客户端编号和密钥），内置定义作底稿、使用者的值盖上去，按路径里的编号取，查不到报错。差在 `type` 决定走哪条流程，对象里还可带取资料、转字段的函数，没见查编号重复。 | [源码](https://github.com/nextauthjs/next-auth/blob/@auth/core@0.41.3/packages/core/src/lib/utils/providers.ts)、[源码](https://github.com/nextauthjs/next-auth/blob/@auth/core@0.41.3/packages/core/src/lib/utils/assert.ts)、[源码](https://github.com/nextauthjs/next-auth/blob/@auth/core@0.41.3/packages/core/src/providers/github.ts)、[源码](https://github.com/nextauthjs/next-auth/blob/@auth/core@0.41.3/packages/core/src/providers/google.ts)、[源码](https://github.com/nextauthjs/next-auth/blob/@auth/core@0.41.3/packages/core/src/lib/utils/web.ts) |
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
| X07 | S44 | `p-retry` 的 `pRetry(fn, { retries })` | 失败后按指数递增的间隔重做同一个函数，次数、总时长可限，可中途取消，抛 `AbortError` 就不再试。部分对应：默认不加抖动，单次间隔和总时长默认不设上限。 | [文档](https://github.com/sindresorhus/p-retry/blob/v9.0.0/readme.md)、[源码](https://github.com/sindresorhus/p-retry/blob/v9.0.0/index.js) |
| X07 | S44 | `async-retry` 的 `retry(fn, { retries })` | 函数抛错就隔一段递增且默认带抖动的时间再做，想放弃时调 `bail`。部分对应：默认所有错误都重试，分类要业务自己写。 | [文档](https://github.com/vercel/async-retry/blob/1.3.3/README.md)、[源码](https://github.com/vercel/async-retry/blob/1.3.3/lib/index.js) |
| X07 | S13 | MongoDB Node 驱动 `session.withTransaction()` | 回调或提交带 `TransientTransactionError` 标签时，驱动重新执行整个回调。 | [源码](https://github.com/mongodb/node-mongodb-native/blob/main/src/sessions.ts) |
| X07 | S12 | PM2 的 `kill_timeout`、`exp_backoff_restart_delay` | 先发 SIGINT，超过 `kill_timeout` 再 SIGKILL；崩溃重启的间隔每次乘 1.5。 | [文档](https://pm2.keymetrics.io/docs/usage/signals-clean-restart/)、[文档](https://pm2.keymetrics.io/docs/usage/restart-strategies/) |
| X07 | S44 | undici 的 `RetryAgent`（`maxRetries`、`minTimeout`、`timeoutFactor`、`retryAfter`） | 按方法、状态码、错误码判断能否重试，间隔递增有上限，默认听 `Retry-After`，缺省不重试 POST。部分对应：没有总时限，也不加抖动。 | [文档](https://github.com/nodejs/undici/blob/v8.14.1/docs/docs/api/RetryAgent.md)、[源码](https://github.com/nodejs/undici/blob/v8.14.1/lib/handler/retry-handler.js) |
| X07 | S45 | `opossum` 的 `new CircuitBreaker(action, options)`、`breaker.fallback()` | 错误率超阈值就打开，不调下游而走备用函数；过 `resetTimeout` 半开，放一次试探，成了关上、败了再开。部分对应：闸换状态前发出、之后才回来的旧结果不丢，仍能改变闸的状态。 | [文档](https://github.com/nodeshift/opossum/blob/v10.0.0/README.md)、[源码](https://github.com/nodeshift/opossum/blob/v10.0.0/lib/circuit.js) |
| X07 | S46 | BullMQ 的 failed 集合、`job.retry()` | 试满 `attempts` 次或抛 `UnrecoverableError`，任务带 `failedReason` 进 failed 集合，可重投。部分对应：只挪编号；没有放弃状态和告警；`removeOnFail` 会删。 | [文档](https://github.com/taskforcesh/bullmq/blob/v6.9.1/docs/gitbook/guide/retrying-failing-jobs.md)、[文档](https://github.com/taskforcesh/bullmq/blob/v6.9.1/docs/gitbook/guide/queues/auto-removal-of-jobs.md)、[源码](https://github.com/taskforcesh/bullmq/blob/v6.9.1/src/commands/moveToFinished-14.lua)、[源码](https://github.com/taskforcesh/bullmq/blob/v6.9.1/src/classes/job.ts) |
| X08 | P02 | Promise 的三种状态 | 只有 pending、fulfilled、rejected 三态，落定后不能再改。 | [文档](https://developer.mozilla.org/en-US/docs/Web/JavaScript/Reference/Global_Objects/Promise) |
| X08 | P02 | XState `createMachine()` | 把状态、事件和转移写成一份声明，由库来驱动。 | [文档](https://github.com/statelyai/xstate) |
| X08 | S42 | Better Auth 的 `magicLink()` 插件、`consumeVerificationValue()` | 点登录链接时先确认查到的记录确实是登录链接用的，再一步取走认领；并发的几个请求只有一个拿得到，拿不到或取到的已过期，就按无效令牌拒绝。 | [文档](https://github.com/better-auth/better-auth/blob/v1.7.32/docs/content/docs/plugins/magic-link.mdx)、[源码](https://github.com/better-auth/better-auth/blob/v1.7.32/packages/better-auth/src/plugins/magic-link/index.ts)、[源码](https://github.com/better-auth/better-auth/blob/v1.7.32/packages/better-auth/src/db/internal-adapter.ts) |
| X08 | S42 | node-oidc-provider 的授权码换令牌、适配器的 `consume()` | 部分对应：核对客户端、过期时间、PKCE 和回调地址后才把授权码标成已用，用过的码再来就拒绝，并撤销同一次授权发出的令牌。差在「只成功一次」交给适配器的 `consume()` 保证：库自己是先看 `consumed` 再调它，自己写适配器时要把这一步做成原子的。 | [文档](https://github.com/panva/node-oidc-provider/blob/v9.16.3/docs/README.md)、[源码](https://github.com/panva/node-oidc-provider/blob/v9.16.3/lib/actions/grants/authorization_code.js)、[源码](https://github.com/panva/node-oidc-provider/blob/v9.16.3/lib/helpers/grant_source.js) |
| X08 | S42 | `@node-saml/node-saml` 的 `rejectReplayedAssertions`、`cacheProvider.saveIfAbsentAsync()` | 部分对应：打开这个选项后，断言验过签名就用一步「不存在才写入」记下它的编号，再来一次报重放错误。差在缺省是关的，而且记下之后才做有效时间等其余检查。 | [文档](https://github.com/node-saml/node-saml/blob/v5.2.0/README.md)、[源码](https://github.com/node-saml/node-saml/blob/v5.2.0/src/saml.ts)、[源码](https://github.com/node-saml/node-saml/blob/v5.2.0/src/in-memory-cache-provider.ts) |
| X08 | S42 | Auth.js（`@auth/core`）邮件登录的 `useVerificationToken()` | 部分对应：适配器按账号标识和令牌摘要把记录取出并删掉，取到了还要没过期、标识对得上才登录。差在接口只要求取出并删掉，自己写适配器时要把这两件事做成一步。 | [源码](https://github.com/nextauthjs/next-auth/blob/@auth/core@0.41.3/packages/core/src/adapters.ts)、[源码](https://github.com/nextauthjs/next-auth/blob/@auth/core@0.41.3/packages/core/src/lib/actions/callback/index.ts)、[源码](https://github.com/nextauthjs/next-auth/blob/@auth/core@0.41.3/packages/adapter-prisma/src/index.ts) |
| X08 | S54 | BullMQ 的 `jobId` 选项 | 同一个队列里编号唯一，用已有的编号再 `add` 会被忽略，不会多做一遍。部分对应：只是忽略，不回第一次的结果；任务一旦被删掉（含 `removeOnComplete`），同一编号又能加进来。 | [文档](https://github.com/taskforcesh/bullmq/blob/v6.9.1/docs/gitbook/guide/jobs/job-ids.md) |
| X09 | P03 | Node 核心 `readable.pipe()`、`stream.pipeline()` | 数据一块块流过串起来的各段，段与段之间有缓冲和背压。 | [文档](https://nodejs.org/api/stream.html) |
| X10 | S16 | Node 核心 `server.close()` | 不再接受新连接并关掉空闲连接（v19.0.0 起），其余等请求结束后关闭。 | [文档](https://nodejs.org/api/http.html) |
| X10 | S16 | `server.closeIdleConnections()`、`server.closeAllConnections()`（v18.2.0 起） | 等不及时的加码手段：前者只关空闲连接，后者连正在处理的也一并关掉。 | [文档](https://nodejs.org/api/http.html) |
| X10 | S15 | libuv `uv_ref()`、`uv_unref()`；Node `server.unref()` | 部分对应：事件循环里还有活跃且被引用的句柄，进程就不退出。 | [文档](https://docs.libuv.org/en/v1.x/handle.html)、[文档](https://nodejs.org/api/net.html) |
| X10 | S15 | PM2 `wait_ready` 加 `process.send('ready')` | 进程自己报告就绪后，PM2 才把它算作上线。 | [文档](https://pm2.keymetrics.io/docs/usage/signals-clean-restart/) |
| X10 | S55 | Node 核心 `AbortController`、`AbortSignal`（`signal.aborted`、`abort` 事件、`throwIfAborted()`） | 停的一方调 `abort()` 留记号，干活的自己读 `aborted`、听事件或在安全点 `throwIfAborted()`。部分对应：只给记号，收尾和「停没停下来」要自己管。 | [文档](https://nodejs.org/docs/v26.15.1/api/globals.html) |
| X10 | S55 | BullMQ 的 `worker.cancelJob()` | 处理函数的第三个参数是 `AbortSignal`，取消时置上它，处理函数自己检查或监听后收尾。部分对应：不看信号的处理函数照常跑完；取消后若还有 `attempts`，普通错误会让它重试。 | [文档](https://github.com/taskforcesh/bullmq/blob/v6.9.1/docs/gitbook/guide/workers/cancelling-jobs.md) |
| X11 | S18 | Node 核心 `fs.readFile(path, callback)`；libuv `uv_queue_work()` | 把活交给线程池，做完在事件循环线程里回调一次。 | [文档](https://nodejs.org/api/fs.html)、[文档](https://docs.libuv.org/en/v1.x/threadpool.html) |
| X11 | S19 | Node 核心 `process.nextTick()` | 回调进 next tick 队列，当前 JavaScript 栈跑完后、事件循环继续前清空。 | [文档](https://nodejs.org/api/process.html) |
| X11 | S21 | libuv 事件循环 | 部分对应：回调都在循环所在的单个线程里依次触发。 | [文档](https://docs.libuv.org/en/v1.x/design.html) |
| X11 | S21 | DataLoader `new DataLoader(batchFn)` | 同一个执行帧内的多次 `load(key)` 合并成一次批量加载。 | [文档](https://github.com/graphql/dataloader) |
| X11 | S21 | React 18 的自动批处理 | 把多次状态更新合并成一次重新渲染，Promise 和定时器里的更新也合并。 | [文档](https://react.dev/blog/2022/03/29/react-v18) |
| X11 | S57 | BullMQ 的 Job Scheduler：`queue.upsertJobScheduler()` | 按间隔或 cron 表达式不断产出任务，同一编号再登记只是更新；上一个开始处理才排下一个，忙不过来时次数变少。部分对应：文档没说停机漏掉的补不补，也没说怎么挡两次同时在跑。 | [文档](https://github.com/taskforcesh/bullmq/blob/v6.9.1/docs/gitbook/guide/job-schedulers/README.md) |
| X11 | S57 | `node-cron` 的 `noOverlap` | 按 cron 表达式到点执行；开了 `noOverlap`，上一次没跑完时这一次跳过。部分对应：缺省不开；进程忙而错过的时间点只发 `execution:missed` 事件，不补；状态不落库。 | [文档](https://github.com/node-cron/node-cron/blob/v4.6.2/README.md)、[源码](https://github.com/node-cron/node-cron/blob/v4.6.2/src/scheduler/runner.ts) |
| X12 | S20 | Node 核心 `EventEmitter`、`diagnostics_channel` | 发布方只管触发，订阅者各自登记，触发时按登记顺序同步调用。 | [文档](https://nodejs.org/api/events.html)、[文档](https://nodejs.org/api/diagnostics_channel.html) |
| X12 | S41 | Express 中间件的 `next()` | 部分对应：每个中间件自己决定调不调 `next()`，但一般不在它返回后再做事；不结束响应也不调 `next()`，请求就卡在那里。 | [文档](https://expressjs.com/en/guide/using-middleware.html) |
| X12 | S22 | Fastify `fastify.addHook()` 的请求钩子 | 固定顺序是 onRequest、preParsing、preValidation、preHandler、preSerialization、onSend、onResponse。 | [文档](https://github.com/fastify/fastify/blob/main/docs/Reference/Lifecycle.md)、[文档](https://github.com/fastify/fastify/blob/main/docs/Reference/Hooks.md) |
| X12 | S22 | webpack 依赖的 tapable：`SyncBailHook`、`SyncWaterfallHook` | 钩子类名定合并规则：Bail 有返回值就停，Waterfall 把返回值传给下一个。 | [文档](https://github.com/webpack/tapable) |
| X12 | S41 | Koa 的 `await next()` | 每个中间件手里只有下一层，`next()` 之前的代码先跑、之后的代码在回来时跑，调不调 `next()` 由这一层自己定。 | [文档](https://github.com/koajs/koa/blob/master/docs/guide.md) |
| X12 | S43 | Fastify `fastify.addHook('onRoute', (routeOptions) => …)` | 部分对应：注册路由时，之前登记的 `onRoute` 钩子依次改同一个 `routeOptions`，改完才检查钩子函数、把路由挂进路由器。差在交给钩子的主要是使用者写的选项，`bodyLimit` 这类服务器缺省值在钩子之后才补。 | [文档](https://github.com/fastify/fastify/blob/v5.12.10/docs/Reference/Hooks.md)、[源码](https://github.com/fastify/fastify/blob/v5.12.10/lib/route.js)、[源码](https://github.com/fastify/fastify/blob/v5.12.10/lib/context.js) |
| X12 | S43 | Sequelize 的 `beforeDefine` 钩子 | 部分对应：定义模型时先并好全局 `define` 和本次的选项，再让钩子依次改同一份字段定义和选项，之后才据此建出模型并检查字段类型。差在 `timestamps` 等框架缺省值是钩子跑完才补的。 | [源码](https://github.com/sequelize/sequelize/blob/v6.37.8/src/model.js)、[源码](https://github.com/sequelize/sequelize/blob/v6.37.8/src/hooks.js) |
| X12 | S43 | Vite 插件的 `config` 钩子 | 部分对应：各插件按固定次序改同一份配置（直接改，或返回一小块深度合并进去），之后才解析出最终配置。差在交给插件的是配置文件和命令行合出的原始配置，缺省值后面才补，插件改的还会盖过使用者写的。 | [文档](https://github.com/vitejs/vite/blob/v8.4.6/docs/guide/api-plugin.md)、[源码](https://github.com/vitejs/vite/blob/v8.4.6/packages/vite/src/node/config.ts) |
| X12 | S43 | Babel 插件的 `manipulateOptions(options, parserOpts)` | 框架先拼好带缺省值的解析和生成选项，解析代码之前让各插件依次改同一份，语法插件就在这里打开解析器的语法开关；一个插件都不写这个回调也照样编译。 | [源码](https://github.com/babel/babel/blob/v8.1.9/packages/babel-core/src/transformation/normalize-opts.ts)、[源码](https://github.com/babel/babel/blob/v8.1.9/packages/babel-core/src/config/validation/plugins.ts)、[源码](https://github.com/babel/babel/blob/v8.1.9/packages/babel-plugin-syntax-jsx/src/index.ts) |
| X13 | S27 | Node 核心 `writable.write()` 返回 false、`'drain'` 事件 | 缓冲超过 `highWaterMark`，`write()` 返回 false，应等 `'drain'` 再写。 | [文档](https://nodejs.org/api/stream.html) |
| X13 | S48 | `new http.Agent({ maxSockets, maxTotalSockets })` | 每个来源和全部合计限住同时打开的连接数（默认不限），满了请求排队，有连接腾出来再发。部分对应：队列没有长度和等待时限。 | [文档](https://nodejs.org/docs/v26.15.1/api/http.html)、[源码](https://github.com/nodejs/node/blob/v26.15.1/lib/internal/http/agent.js) |
| X13 | S47 | `express-rate-limit` 的 `rateLimit({ windowMs, limit, keyGenerator })` | 按键（默认来源 IP）在时间窗里计数，超过 `limit` 回 429，窗口过了重新数，过期记录自动丢掉。部分对应：固定窗口，边界两侧能放过两份；缺省记在单进程内存里。 | [文档](https://github.com/express-rate-limit/express-rate-limit/blob/v8.7.6/readme.md)、[源码](https://github.com/express-rate-limit/express-rate-limit/blob/v8.7.6/source/rate-limit.ts)、[源码](https://github.com/express-rate-limit/express-rate-limit/blob/v8.7.6/source/memory-store.ts) |
| X13 | S48 | `p-limit` 的 `pLimit(concurrency)` | 同一时刻最多跑 N 个函数，其余排队；不管成败，做完就把名额让给下一个。部分对应：队列没有长度上限，也不能限时等。 | [文档](https://github.com/sindresorhus/p-limit/blob/v7.3.3/readme.md)、[源码](https://github.com/sindresorhus/p-limit/blob/v7.3.3/index.js) |
| X13 | S48 | Node 核心 `server.maxConnections`、`'drop'` 事件 | 同时连接数到了上限，新连接当场关掉并触发 `'drop'`，连接关闭后名额自然空出。部分对应：只能拒，不能排队；cluster 模式缺省转给别的进程。 | [文档](https://nodejs.org/docs/v26.15.1/api/net.html)、[源码](https://github.com/nodejs/node/blob/v26.15.1/lib/net.js) |
| X13 | S49 | Node 核心 `--max-http-header-size`、`maxHeaderSize` 选项 | 请求头超过定死的字节数（默认 16 KiB）就解析失败，整条请求不进处理函数，服务端默认回 431。 | [文档](https://nodejs.org/docs/v26.15.1/api/cli.html)、[文档](https://nodejs.org/docs/v26.15.1/api/http.html) |
| X13 | S49 | Express、body-parser 的 `express.json({ limit })`（底层 `raw-body`） | 先按声明的长度查一次，再边收边累加，超过 `limit`（默认 100kb）就回 413 并带上限值，请求体整个不交给业务。 | [文档](https://github.com/expressjs/body-parser/blob/v2.4.0/README.md)、[源码](https://github.com/stream-utils/raw-body/blob/v3.0.2/index.js)、[源码](https://github.com/expressjs/express/blob/v5.2.1/lib/express.js) |
| X13 | S49 | Node 核心 `zlib` 的 `maxOutputLength` 选项 | 一次性解压时边出边累加输出字节，超过上限就丢掉已有结果、抛 `ERR_BUFFER_TOO_LARGE`。部分对应：流式用法只限单块，不限总量。 | [文档](https://nodejs.org/docs/v26.15.1/api/zlib.html)、[源码](https://github.com/nodejs/node/blob/v26.15.1/lib/zlib.js) |
| X14 | S31 | React Hooks 规则与 `eslint-plugin-react-hooks` | Hook 只能在组件或自定义 Hook 的顶层调用，由 lint 插件检查。 | [文档](https://react.dev/reference/rules/rules-of-hooks)、[文档](https://github.com/facebook/react/blob/main/packages/eslint-plugin-react-hooks/README.md) |
| X14 | S31 | worker 线程里调 `process.chdir()` | 源码里它在 worker 中被换成直接抛 `ERR_WORKER_UNSUPPORTED_OPERATION` 的函数。 | [文档](https://nodejs.org/api/worker_threads.html)、[源码](https://github.com/nodejs/node/blob/main/lib/internal/bootstrap/switches/does_not_own_process_state.js) |
| X14 | S31 | Node-API `napi_threadsafe_function` | 文档规定附加线程不能直接用 `napi_env` 调 JavaScript，须经它来回调。 | [文档](https://nodejs.org/api/n-api.html) |
| X15 | S35 | arborist 的 `reify`、`Diff.calculate` | 把期望的依赖树和磁盘上实际的树求差，只对增、删、改的节点动手，没变的原样保留。 | [源码](https://github.com/npm/cli/blob/latest/workspaces/arborist/lib/arborist/reify.js) |
| X15 | S53 | `tus-js-client` 的 `findPreviousUploads()`、`resumeFromPreviousUpload()` | 按文件指纹找回上次的上传地址，发 `HEAD` 问服务端收到的 `Upload-Offset`，从那里接着发剩下的（设了 `chunkSize` 才分块）。部分对应：位置记在服务端；Node 里缺省不存上传地址，要配 `FileUrlStorage` 之类，进程重启后才接得上。 | [文档](https://github.com/tus/tus-js-client/blob/v4.3.1/docs/api.md)、[源码](https://github.com/tus/tus-js-client/blob/v4.3.1/lib/upload.js)、[源码](https://github.com/tus/tus-js-client/blob/v4.3.1/lib/node/index.js) |
| X16 | S36 | `request.setTimeout()` | 部分对应：客户端请求的套接字空闲到点触发 `'timeout'`，回调里要自己调 `request.destroy()`，不调请求就不会被销毁；框架没有规定几种结果。 | [文档](https://nodejs.org/api/http.html) |
| X16 | S37 | `server.keepAliveTimeout` | 部分对应：服务器给空闲的长连接计时，到点把连接关掉；每次来新请求就重新算，客户端不用显式续约。 | [文档](https://nodejs.org/api/http.html) |
| X17 | S38 | `require.cache` | 部分对应：模块第一次 `require` 才加载，之后按解析出的文件名直接取缓存；删掉缓存里的键，下次 `require` 就重新加载。但没有「同键只填一次」的并发规定（同步加载），也没有记「没有」。 | [文档](https://nodejs.org/api/modules.html) |

## 没有对上的

- X01 S04：Express 路由与中间件按顺序逐个匹配这一说，官方文档里没有查到明确的说法，已删除。
- X02 S32：原生扩展的 `NODE_MODULE`、`NAPI_MODULE_INIT` 只是声明初始化函数，由 `require()` 按路径加载，没有扫描收集再统一拉起，已删除；只有 NestJS 装饰器部分对应。
- X03 S28 中的 Zod 与 Joi 没有查到官方出处，只保留 Ajv。
- 2026-12-16 增补的变体里，没有核对到可靠对应物的有：X15 的 S33 意图日志与重放、X15 的 S34 待办标记与重做、X17 的 S39 改时通知失效、X17 的 S40 用时校验；不硬补。
- 2026-12-25 稍后增补的 8 个变体（S44 到 S51）里，没有核对到可靠对应物的有：S51 按权重分配（undici 8.14.1 的 `BalancedPool` 虽是加权轮转，但权重由框架按连接成败自动升降，使用者不能给各方指定比例）；不硬补。
- 2026-12-28 增补的 5 个变体（S53 到 S57）里，没有核对到可靠对应物的有：X16 的 S56 代次隔离；不硬补。BullMQ 的任务锁带令牌、旧持有者不能收尾，但这次没核对到令牌是只增的号，归心跳与租约那一路。

## 核对记录

候选 48 行，保留 46 行（其中改写 17 行），删除 2 行，新增 1 行（把 `p-retry` 与 `async-retry` 拆成两行）。

2026-12-16 增补 X15 恢复与对账、X16 期限与心跳、X17 缓存与失效三个构形和 X12 的 S41 同接口套层：候选 5 行，由另一位核对者逐行打开出处核对后保留 5 行（其中改写 0 行），删除 0 行。

2026-12-23 删除 1 行：「Koa 中间件里 `await next()` 之后的代码」原来挂在 X05 的 S08 下。这段代码在里面那一层正常返回后执行，不是失败了才撤销；X12 的 S41 下已经有 Koa 的 `await next()` 一行，不另挂。

2026-12-25 增补 X08 的 S42 一次性凭据和 X12 的 S43 先缺省后定制：候选 8 行，由另一位核对者逐行打开出处核对后保留 8 行（其中改写 7 行），删除 0 行；收录时又改了 2 行的措辞（把适配器的分工写成自己写适配器时的要求），没有加事实。出处按发布标签取原始文件核对：Better Auth v1.7.32、node-oidc-provider v9.16.3、node-saml v5.2.0、@auth/core 0.41.3、Fastify v5.12.10、Sequelize v6.37.8、Vite v8.4.6、Babel v8.1.9。Sequelize 的 `beforeDefine` 和 Babel 的 `manipulateOptions` 在官方文档里没有查到说明，这两行只有源码出处。

2026-12-25 稍后增补 S44 到 S51 八个变体：候选 13 行（其中改挂 3 行、新增 10 行），由另一位核对者逐行打开出处核对后保留 13 行（其中改写 4 行，另有 2 行只补了出处），删除 0 行。`p-retry`、`async-retry` 从 S13 改挂 S44，`http.Agent` 从 S26 改挂 S48。核对所看版本：Node.js v26.15.1、npm 11.21.3、p-retry 9.0.0、async-retry 1.3.3、undici 8.14.1、opossum 10.0.0、BullMQ 6.9.1、express-rate-limit 8.7.6、p-limit 7.3.3、Express 5.2.1、body-parser 2.4.0、raw-body 3.0.2。出处里的 GitHub 文件按发布标签取原始文件核对。

2026-12-27 增补 S52 对接方参数表：候选 2 行（其中改挂 0 行、新增 2 行），由另一位核对者逐行打开出处核对后保留 2 行（其中改写 2 行），删除 0 行。核对所看版本：node-oidc-provider v9.16.3、@auth/core 0.41.3（发布标签上的源码和随仓库的文档）。

2026-12-28 增补 S53 到 S57 五个变体：候选 6 行（其中改挂 0 行、新增 6 行），由另一位核对者逐行打开出处核对后保留 6 行（其中改写 3 行），删除 0 行。核对所看版本：Node.js v26.15.1、BullMQ 6.9.1、node-cron 4.6.2、tus-js-client 4.3.1。
