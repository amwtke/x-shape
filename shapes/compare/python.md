# Python 生态 里的构形

> 17 个构形在 Python 生态 里各自对应什么。每一行都对照官方文档或官方源码核对过，出处在最后一列；核对日期 2026-12-15，所看的版本见出处链接。
> 构形和变体的含义见 [构形目录](../README.md)。

| 构形 | 变体 | 在哪里 | 怎么对上的 | 出处 |
|---|---|---|---|---|
| X01 | S01 | CPython 的 `PyTypeObject` 类型扩展点（`tp_*`、`mp_ass_subscript`） | 解释器只通过类型对象上的函数指针扩展点调用对象，扩展点为 NULL 就表示不支持该操作。 | [文档](https://docs.python.org/3/c-api/typeobj.html) |
| X01 | S01 | 标准库 `abc.ABC` + `@abstractmethod` | 抽象方法没有全部覆盖的子类不能实例化，等于规定了必须实现哪些方法。 | [文档](https://docs.python.org/3/library/abc.html) |
| X01 | S02 | 标准库 `codecs.lookup()` | 按名字在编解码器注册表里查，查不到就依次问各个登记的搜索函数，都没有则抛 `LookupError`。 | [文档](https://docs.python.org/3/library/codecs.html) |
| X01 | S02 | 标准库 `functools.singledispatch` | 按第一个参数的类型，在用 `register()` 登记的实现里选一个来调用。 | [文档](https://docs.python.org/3/library/functools.html) |
| X01 | S03 | Django `DATABASES` 的 `ENGINE`、`CACHES` 的 `BACKEND` | 同一件事有多种内置后端，配置项里填哪个路径就用哪个，自写的后端也能填进去。 | [文档](https://docs.djangoproject.com/en/5.2/ref/settings/) |
| X01 | S04 | 标准库 `sys.meta_path` 与 `find_spec()` | import 按顺序问每个 finder，返回 spec 的负责加载，返回 None 就问下一个，问完仍无则抛 `ModuleNotFoundError`。 | [文档](https://docs.python.org/3/reference/import.html) |
| X01 | S04 | Django `AUTHENTICATION_BACKENDS` | `authenticate()` 按列表顺序试各后端，第一个成功的生效；后端抛 `PermissionDenied` 就立即失败，不再问后面的。 | [文档](https://docs.djangoproject.com/en/5.2/topics/auth/customizing/) |
| X02 | S32 | Flask `@app.route()`、Celery `@app.task`、Django `@admin.register()` | 函数或类在定义处用装饰器声明自己，框架把它记进自己的表，不用另写总清单。 | [文档](https://flask.palletsprojects.com/en/stable/quickstart/) [文档](https://docs.celeryq.dev/en/stable/userguide/application.html) |
| X02 | S32 | 标准库 `importlib.metadata.entry_points()` 与 pytest 的 `pytest11` | 各个包在打包元数据里各自声明，pytest 启动时按 `pytest11` 入口点收集插件。 | [文档](https://docs.python.org/3/library/importlib.metadata.html) [文档](https://docs.pytest.org/en/stable/how-to/writing_plugins.html) |
| X02 | S32 | pytest 的命名约定（`test_*.py`、`*_test.py`、`test` 前缀函数） | 用例不用登记，文件和函数名符合约定就会被收集。 | [文档](https://docs.pytest.org/en/stable/explanation/goodpractices.html) |
| X02 | S14 | Django `AppConfig.ready()` 与 `AppRegistryNotReady` | 部分对应：注册表分三步建成，全部 app 与模型导入完才逐个调 `ready()`，过早依赖注册表会抛异常。 | [文档](https://docs.djangoproject.com/en/5.2/ref/applications/) |
| X03 | S28 | Django `CharField`、DRF `serializers.CharField`、`add_argument()` | 每个字段或参数一行声明类型和约束，校验由框架统一做，DRF 要 `is_valid()` 通过才能取值。 | [文档](https://docs.djangoproject.com/en/5.2/ref/models/fields/) [文档](https://www.django-rest-framework.org/api-guide/serializers/) |
| X03 | S24 | Django `urlpatterns` 与 DRF 视图的 `permission_classes`、`throttle_classes` | 部分对应：路径、权限、限流都是声明，进视图主体之前由框架逐项检查，权限不过视图就不运行。 | [文档](https://docs.djangoproject.com/en/5.2/topics/http/urls/) [文档](https://www.django-rest-framework.org/api-guide/permissions/) |
| X03 | S30 | Django 模型（`models.Model`） | 模型是数据的唯一权威来源：`makemigrations` 生成迁移，`ModelForm` 和 admin 也从模型读字段信息。 | [文档](https://docs.djangoproject.com/en/5.2/topics/db/models/) [文档](https://docs.djangoproject.com/en/5.2/topics/migrations/) |
| X03 | S23 | 标准库 `warnings.filterwarnings(action, message, category, …)` | 过滤规则排成一张表，每条警告按顺序对照，直到命中一条，由它决定怎么处理。 | [文档](https://docs.python.org/3/library/warnings.html) |
| X04 | S07 | WSGI（PEP 3333）与 ASGI 规范 | 部分对应：服务器与应用之间有一套中立的标准接口，任何遵守它的服务器可以配任何框架。 | [文档](https://peps.python.org/pep-3333/) [文档](https://asgi.readthedocs.io/en/latest/specs/main.html) |
| X04 | S07 | DB-API 2.0（PEP 249） | 部分对应：各数据库驱动对外提供同一套 `connect()` 和 `cursor()` 接口，上层代码只面对这一种。 | [文档](https://peps.python.org/pep-0249/) |
| X04 | S06 | Django `BaseDatabaseFeatures` 的 `can_return_rows_from_bulk_insert` 等标志 | 每个后端用标志声明自己的能力，ORM 按标志决定走哪条路，例如 `bulk_create()` 是否取回主键。 | [源码](https://raw.githubusercontent.com/django/django/stable/5.2.x/django/db/backends/base/features.py) [源码](https://raw.githubusercontent.com/django/django/stable/5.2.x/django/db/models/query.py) |
| X04 | S29 | 标准库 `pickle` 的协议版本（`HIGHEST_PROTOCOL`、`DEFAULT_PROTOCOL`） | 部分对应：协议版本只增不改，读取时自动识别版本，新版本读得了旧协议，旧版本读不了新协议。 | [文档](https://docs.python.org/3/library/pickle.html) |
| X05 | P01 | scikit-learn `Pipeline(steps)` | `steps` 是（名字，估计器）的列表，数据按这个顺序依次经过每一步。 | [文档](https://scikit-learn.org/stable/modules/generated/sklearn.pipeline.Pipeline.html) |
| X05 | P01 | Django `MIDDLEWARE` 设置 | 请求按列表自上而下经过各中间件，响应按相反顺序回来。 | [文档](https://docs.djangoproject.com/en/5.2/topics/http/middleware/) |
| X05 | S08 | Django 迁移的 `database_forwards()` 与 `database_backwards()` | 每个 operation 有做和撤销两个方法，回滚迁移时按相反顺序逐个调用撤销。 | [文档](https://docs.djangoproject.com/en/5.2/ref/migration-operations/) [源码](https://raw.githubusercontent.com/django/django/stable/5.2.x/django/db/migrations/migration.py) |
| X05 | S09 | 标准库 `contextlib.ExitStack` | 边做边登记清理回调，离开 `with` 块时按登记的相反顺序全部执行。 | [文档](https://docs.python.org/3/library/contextlib.html) |
| X05 | S09 | pytest fixture 中 `yield` 之后的清理代码 | 测试结束后按 fixture 建立的相反顺序，逐个执行各自 `yield` 之后的代码。 | [文档](https://docs.pytest.org/en/stable/how-to/fixtures.html) |
| X06 | S11 | Django `ModelForm.save()` 与 DRF `Serializer.is_valid()` | 校验没过就不能落库：ModelForm 数据不合法时 `save()` 抛 `ValueError`，DRF 要先 `is_valid()` 再 `save()`。 | [文档](https://docs.djangoproject.com/en/5.2/topics/forms/modelforms/) [文档](https://www.django-rest-framework.org/api-guide/serializers/) |
| X06 | S11 | Django `transaction.atomic()` | 块里的修改，成功完成就提交，抛异常就回滚。 | [文档](https://docs.djangoproject.com/en/5.2/topics/db/transactions/) |
| X06 | S11 | SQLAlchemy `Session` | 部分对应：改动先记在会话里，查询前或提交前统一 flush，`commit()` 时一次提交。 | [文档](https://docs.sqlalchemy.org/en/20/orm/session_basics.html) |
| X06 | S11 | 标准库 `os.replace()` | 新内容先写好临时文件，再用 `os.replace()` 一次换掉旧文件，成功时重命名是原子操作。 | [文档](https://docs.python.org/3/library/os.html) |
| X07 | S13 | `tenacity` 的 `@retry(stop=stop_after_attempt(7))`、`wait_exponential` | 部分对应：重试循环在库里，次数和间隔是声明；触发的是失败，不是冲突，不要照 S13 写。 | [文档](https://tenacity.readthedocs.io/en/latest/) |
| X07 | S13 | urllib3 的 `urllib3.util.Retry` | 部分对应：总次数、退避系数、可重试的状态码都是参数，循环在库里；触发的是失败，不是冲突，不要照 S13 写。 | [文档](https://urllib3.readthedocs.io/en/stable/reference/urllib3.util.html) |
| X07 | S13 | Celery 任务的 `autoretry_for`、`retry_backoff`、`max_retries` | 部分对应：任务抛出指定异常就由框架自动重试，次数和退避是声明；触发的是失败，不是冲突，不要照 S13 写。 | [文档](https://docs.celeryq.dev/en/stable/userguide/tasks.html) |
| X07 | S12 | Celery worker 的 warm shutdown、soft shutdown、cold shutdown | 先 warm 等任务做完；开了 `worker_soft_shutdown_timeout` 则限时等，超时升级为 cold 强停任务。 | [文档](https://docs.celeryq.dev/en/stable/userguide/workers.html) |
| X08 | P02 | 标准库 `asyncio.Future` | 部分对应：状态只有未完成、已完成（结果或异常）、已取消，已完成后再 `set_result()` 抛 `InvalidStateError`。 | [文档](https://docs.python.org/3/library/asyncio-future.html) |
| X08 | P02 | `transitions` 的 `Machine`；django-fsm-2 的 `django_fsm.transition` | 状态和允许的转移声明出来，图上没有的走法被拒绝，抛 `MachineError` 或 `TransitionNotAllowed`。 | [文档](https://github.com/pytransitions/transitions/blob/master/README.md) [文档](https://raw.githubusercontent.com/django-commons/django-fsm-2/main/README.md) |
| X08 | S42 | django-otp 的 `verify_token()`、`TOTPDevice`、`StaticDevice` | 按指定设备核验一次性口令时，在事务里用 `select_for_update()` 锁住设备行，验对了当场记下用过的时间步（TOTP，只认更大的）或删掉那枚备用码（static，不设有效期），同一个码再来返回失败；要走 `django_otp.verify_token()` 或自带表单才加锁，直接调设备的 `verify_token()` 不加，SQLite 这类不支持行锁的数据库上锁也不生效。 | [源码](https://github.com/django-otp/django-otp/blob/v1.8.1/src/django_otp/__init__.py) [源码](https://github.com/django-otp/django-otp/blob/v1.8.1/src/django_otp/models.py) [源码](https://github.com/django-otp/django-otp/blob/v1.8.1/src/django_otp/forms.py) [源码](https://github.com/django-otp/django-otp/blob/v1.8.1/src/django_otp/plugins/otp_totp/models.py) [源码](https://github.com/django-otp/django-otp/blob/v1.8.1/src/django_otp/plugins/otp_static/models.py) [文档](https://github.com/django/django/blob/6.1.4/docs/ref/models/querysets.txt) |
| X08 | S42 | Django OAuth Toolkit 的授权码换令牌（`invalidate_authorization_code()`） | 部分对应：先核对授权码属于这个客户端、没过期、回调地址对得上，再按条件删掉授权记录，删到 0 行就报 `invalid_grant`，所以一个码只有一个请求能拿到令牌。差在重复使用时不连带作废第一次发出的令牌。 | [源码](https://github.com/django-oauth/django-oauth-toolkit/blob/3.4.2/oauth2_provider/oauth2_validators.py) [源码](https://github.com/oauthlib/oauthlib/blob/v3.3.1/oauthlib/oauth2/rfc6749/grant_types/authorization_code.py) |
| X08 | S42 | Django `PasswordResetTokenGenerator`、`PasswordResetConfirmView` | 部分对应：重置链接是用账号当前的密码哈希、上次登录时间等算出来的带时限签名，改完密码这些值变了，旧链接就验不过。差在没有单独的「认领」一步，只认一次靠的是改完密码后签名跟着失效。 | [文档](https://github.com/django/django/blob/6.1.4/docs/topics/auth/default.txt) [源码](https://github.com/django/django/blob/6.1.4/django/contrib/auth/tokens.py) [源码](https://github.com/django/django/blob/6.1.4/django/contrib/auth/views.py) |
| X08 | S42 | Authlib `AuthorizationCodeGrant` 的 `delete_authorization_code()` | 部分对应：授权码的查询和删除由使用者实现，框架要求删除一步完成、已被别人删掉就抛 `InvalidGrantError`，这时或查不到码时框架调撤销钩子并拒绝。差在原子性和过期判断都靠使用者的实现，撤销钩子缺省什么都不做。 | [源码](https://github.com/authlib/authlib/blob/v1.10.0/authlib/oauth2/rfc6749/grants/authorization_code.py) |
| X09 | P03 | Apache Beam 的 `Pipeline`、`PCollection`、`PTransform` | 处理过程是由 PTransform 和 PCollection 连成的有向无环图，交给所选的 runner 去执行。 | [文档](https://beam.apache.org/documentation/programming-guide/) |
| X09 | P03 | PyTorch `DataLoader` 的 `num_workers`、`prefetch_factor` | 加载数据的子进程数和每个 worker 预取的批数是参数，由框架管理并行与预取。 | [文档](https://docs.pytorch.org/docs/2.9/data.html) |
| X10 | S16 | 标准库 `ThreadPoolExecutor.shutdown(wait=True)` | 关闸后再 `submit()` 抛 `RuntimeError`，`wait=True` 时等排队和在途的任务做完才返回。 | [文档](https://docs.python.org/3/library/concurrent.futures.html) |
| X10 | S16 | 标准库 `multiprocessing.Pool` 的 `close()` 与 `join()` | `close()` 不再接受新任务，`join()` 等工作进程退出，调用前必须先 `close()` 或 `terminate()`。 | [文档](https://docs.python.org/3/library/multiprocessing.html) |
| X10 | S16 | gunicorn 的 `graceful_timeout` | 部分对应：TERM 触发优雅关闭，worker 在限时内处理完手上的请求，超时强杀。 | [源码](https://raw.githubusercontent.com/benoitc/gunicorn/master/docs/content/reference/settings.md) [源码](https://raw.githubusercontent.com/benoitc/gunicorn/master/docs/content/signals.md) |
| X10 | S15 | CPython 的引用计数（`Py_DECREF`） | 部分对应：引用计数降到 0，才调用类型的释放函数，还有人持有引用就不会被释放。 | [文档](https://docs.python.org/3/c-api/refcounting.html) |
| X10 | S15 | ASGI lifespan 协议的 `lifespan.startup.complete` | 服务器必须等到应用发出启动完成的消息，才开始处理连接。 | [文档](https://asgi.readthedocs.io/en/latest/specs/lifespan.html) |
| X11 | S18 | 标准库 `concurrent.futures` 的 `submit()` 与 `add_done_callback()` | `submit()` 返回 `Future`，任务被取消或结束时，登记的回调被调用。 | [文档](https://docs.python.org/3/library/concurrent.futures.html) |
| X11 | S18 | Celery 的 `delay()` 与 `AsyncResult` | `delay()` 把任务消息发给 worker，调用方凭返回的 `AsyncResult` 去取结果。 | [文档](https://docs.celeryq.dev/en/stable/userguide/calling.html) [文档](https://docs.celeryq.dev/en/stable/userguide/tasks.html) |
| X11 | S19 | Django `transaction.on_commit(func)` | 事务里只登记回调，事务成功提交之后才执行。 | [文档](https://docs.djangoproject.com/en/5.2/topics/db/transactions/) |
| X11 | S19 | 标准库 asyncio 的 `loop.call_soon()` | 现在只登记，事件循环的下一轮迭代才调用，按登记顺序，每个恰好一次。 | [文档](https://docs.python.org/3/library/asyncio-eventloop.html) |
| X11 | S21 | CPython 的信号处理（`signal` 模块） | 官方说法：C 层信号处理函数只置标志，让虚拟机稍后执行 Python 处理函数，且总在主线程。 | [文档](https://docs.python.org/3/library/signal.html) |
| X11 | S21 | 标准库 `logging.handlers.QueueHandler` 与 `QueueListener` | 部分对应：各线程只把日志记录放进队列，由单独的监听线程取出来交给 handler 处理。 | [文档](https://docs.python.org/3/library/logging.handlers.html) |
| X12 | S20 | Django 信号（`post_save`、`request_finished`、`@receiver`） | 发送方只管发信号，接收方用 `@receiver` 各自登记，发送方不知道谁在听。 | [文档](https://docs.djangoproject.com/en/5.2/topics/signals/) [文档](https://docs.djangoproject.com/en/5.2/ref/signals/) |
| X12 | S41 | Django 中间件 | 每层拿到 `get_response`（里面的那一层），调它之前、之后都能做事，也可以不调就直接返回响应，里面的各层和视图都不会执行；官方文档把它比作洋葱。 | [文档](https://docs.djangoproject.com/en/5.2/topics/http/middleware/) |
| X12 | S22 | DRF 的 `permission_classes` | 视图运行前逐个检查列表里的权限类，任何一个不过就抛异常，视图主体不运行。 | [文档](https://www.django-rest-framework.org/api-guide/permissions/) [源码](https://raw.githubusercontent.com/encode/django-rest-framework/master/rest_framework/views.py) |
| X12 | S22 | 标准库 `sys.addaudithook()`（PEP 578） | 运行时在审计事件上按顺序调用登记的钩子，钩子抛异常就能中止这次操作。 | [文档](https://docs.python.org/3/library/sys.html) [文档](https://peps.python.org/pep-0578/) |
| X12 | S22 | pluggy 的 `firstresult=True`、`tryfirst`、`trylast` | 部分对应：钩子按登记顺序调用，可用 `tryfirst`、`trylast` 调次序，`firstresult` 让第一个有结果的接管。 | [文档](https://pluggy.readthedocs.io/en/latest/index.html) |
| X12 | S41 | WSGI 中间件（PEP 3333） | 部分对应：中间件对服务器是应用，对被包的应用是服务器，同一个接口一层套一层；规范没有规定层数上限或统一转发。 | [文档](https://peps.python.org/pep-3333/) |
| X12 | S43 | Scrapy 插件的 `update_settings(settings)`（`ADDONS`） | 设置对象带着缺省值建好，爬虫类的 `update_settings()` 和 `ADDONS` 里的插件按固定次序改同一个对象；每项值带优先级，插件按文档要求用 `addon` 优先级写时盖不过项目和爬虫的配置。扩展建完就 `freeze()`，之后不能再改，没有统一校验；不装插件照样能跑。 | [文档](https://github.com/scrapy/scrapy/blob/2.20.0/docs/topics/addons.rst) [源码](https://github.com/scrapy/scrapy/blob/2.20.0/scrapy/crawler.py) [源码](https://github.com/scrapy/scrapy/blob/2.20.0/scrapy/addons.py) [源码](https://github.com/scrapy/scrapy/blob/2.20.0/scrapy/settings/__init__.py) [源码](https://github.com/scrapy/scrapy/blob/2.20.0/scrapy/spiders/__init__.py) |
| X12 | S43 | SQLAlchemy 连接池的 `connect` 事件（`PoolEvents.connect`） | 驱动新建出一条数据库连接后，登记的监听函数按次序依次在同一条连接上设会话参数（例如打开 SQLite 外键），跑完连接才交给使用者；某个函数抛异常就关掉这条连接。一个都不登记也能用。 | [源码](https://github.com/sqlalchemy/sqlalchemy/blob/rel_2_1_10/lib/sqlalchemy/pool/base.py) [源码](https://github.com/sqlalchemy/sqlalchemy/blob/rel_2_1_10/lib/sqlalchemy/event/attr.py) [源码](https://github.com/sqlalchemy/sqlalchemy/blob/rel_2_1_10/lib/sqlalchemy/dialects/sqlite/base.py) [源码](https://github.com/sqlalchemy/sqlalchemy/blob/rel_2_1_10/lib/sqlalchemy/event/api.py) |
| X12 | S43 | Sphinx 的 `config-inited` 事件 | 配置对象读完 `conf.py`、带着各项缺省值建好后，扩展登记的回调按 `priority` 从小到大依次改同一个对象；内置的类型检查也排在同一队里（优先级 800，扩展缺省 500），类型不对只发警告，跑完才建项目开始构建。 | [文档](https://github.com/sphinx-doc/sphinx/blob/v9.2.0/doc/extdev/event_callbacks.rst) [源码](https://github.com/sphinx-doc/sphinx/blob/v9.2.0/sphinx/application.py) [源码](https://github.com/sphinx-doc/sphinx/blob/v9.2.0/sphinx/events.py) [源码](https://github.com/sphinx-doc/sphinx/blob/v9.2.0/sphinx/config.py) |
| X12 | S43 | setuptools 的 `setuptools.finalize_distribution_options` 入口点 | `Distribution` 对象在构造时，所有装了的插件按 `order` 从小到大依次改同一个对象，不装插件照样能打包；之后才读 `setup.cfg`、`pyproject.toml`，跑完回调没有专门的统一校验。 | [文档](https://github.com/pypa/setuptools/blob/v84.2.1/docs/userguide/extension.rst) [源码](https://github.com/pypa/setuptools/blob/v84.2.1/setuptools/dist.py) [源码](https://github.com/pypa/setuptools/blob/v84.2.1/setuptools/_distutils/dist.py) [源码](https://github.com/pypa/setuptools/blob/v84.2.1/setuptools/_distutils/core.py) |
| X13 | S27 | asyncio `set_write_buffer_limits()`、`pause_writing()`、`resume_writing()` | 缓冲升到 high 调 `pause_writing()`，降到 low 才调 `resume_writing()`。 | [文档](https://docs.python.org/3/library/asyncio-protocol.html) |
| X13 | S26 | aiohttp `TCPConnector(limit=…, limit_per_host=…)` | 部分对应：总连接数和同一端点连接数两层上限都要满足，超限的请求等待而不是退回。 | [文档](https://docs.aiohttp.org/en/stable/client_reference.html) [源码](https://raw.githubusercontent.com/aio-libs/aiohttp/master/aiohttp/connector.py) |
| X13 | S25 | DRF 的 `throttle_classes` | 多个限流器逐个检查，被限的各给出 `wait()`，框架取其中最大的作为等待时间。 | [源码](https://raw.githubusercontent.com/encode/django-rest-framework/master/rest_framework/views.py) [文档](https://www.django-rest-framework.org/api-guide/throttling/) |
| X14 | S31 | Django 的 `SynchronousOnlyOperation` | 在有运行中事件循环的线程里调用只能同步使用的代码（主要是 ORM），会抛这个异常。 | [文档](https://docs.djangoproject.com/en/5.2/ref/exceptions/) [文档](https://docs.djangoproject.com/en/5.2/topics/async/) |
| X14 | S31 | Django 的 `select_for_update()` | 在自动提交模式（事务外）求值会抛 `TransactionManagementError`，因为这时行并没有被锁住。 | [文档](https://docs.djangoproject.com/en/5.2/ref/models/querysets/) |
| X14 | S31 | Flask 的 `current_app`、`request` | 部分对应：在应用上下文或请求上下文之外访问，会抛 `RuntimeError: Working outside of ... context`。 | [文档](https://flask.palletsprojects.com/en/stable/appcontext/) [文档](https://flask.palletsprojects.com/en/stable/reqcontext/) |
| X14 | S31 | asyncio 调试模式 | 部分对应：从错误的线程调用 `call_soon()` 等非线程安全 API 会抛异常，超过 100 毫秒的回调会被记录。 | [文档](https://docs.python.org/3/library/asyncio-dev.html) |
| X15 | S34 | Celery 的 `task_acks_late` | 部分对应：消息做完才确认，没确认就等于没做完；但默认情况下工人进程突然退出也会确认，要再开 `task_reject_on_worker_lost` 才会重投。 | [文档](https://docs.celeryq.dev/en/stable/userguide/configuration.html) |
| X15 | S35 | Django 的 `migrate` | 把数据库状态和当前的模型与迁移文件对齐；不带参数就运行所有 app 的全部迁移；`--check` 会在检测到未执行的迁移时以非零状态退出。 | [文档](https://docs.djangoproject.com/en/stable/ref/django-admin/) |
| X16 | S36 | `soft_time_limit` | 部分对应：任务超时先软后硬两级；软限制到点抛 `SoftTimeLimitExceeded`，任务可以捕获并收尾；硬限制（`time_limit`）到点执行任务的子进程被终止并换新的。 | [文档](https://docs.celeryq.dev/en/stable/userguide/workers.html) |
| X16 | S37 | `gunicorn --timeout` | 主进程检查每个工人的心跳文件，工人静默超过这么多秒就被杀掉重启；空闲工人也会继续更新心跳。 | [源码](https://github.com/benoitc/gunicorn/blob/master/gunicorn/config.py) |
| X16 | S37 | `broker_transport_options` | 部分对应：用 Redis 做 broker 时，任务取走后要在可见性超时内确认，否则回到队列被别的工人重新执行；靠确认而不是心跳续约。 | [文档](https://docs.celeryq.dev/en/stable/getting-started/backends-and-brokers/redis.html) |
| X17 | S38 | `functools.lru_cache` | 部分对应：按参数当键，没有就调被包装的函数并存下；缓存线程安全，但官方明说另一个线程在第一次调用完成前再调时，函数可能被调不止一次，不保证只调一次。 | [文档](https://docs.python.org/3/library/functools.html) |
| X17 | S38 | `functools.cached_property` | 部分对应：第一次读属性才算并存进实例，之后直接读；官方说明它不防并发竞争，多线程下可能算多次。 | [文档](https://docs.python.org/3/library/functools.html) |
| X17 | S39 | `importlib.invalidate_caches()` | 部分对应：导入系统的查找器各自缓存了目录内容，调用它会让 `sys.meta_path` 上实现了 `invalidate_caches()` 的查找器逐个作废；但要使用者自己在新建模块文件后调用，不是改源头时自动通知。 | [文档](https://docs.python.org/3/library/importlib.html) |
| X17 | S40 | `check_source`、PEP 552 | 哈希式 `.pyc` 里记着源文件的哈希；`check_source` 置位时，导入前先拿源文件算哈希和记录的比，对不上就重新编译。时间戳式 `.pyc` 则记源文件的修改时间。 | [文档](https://peps.python.org/pep-0552/) |

## 没有对上的

- X02 S17（每租户实例）：Python 生态没有统一的租户生命周期框架，没找到有官方出处的对应物。
- X03 S05（例外表）、X06 S10（三段式协商）：没找到有官方出处的对应物。
- X09 P03 的生成器管道：官方文档没有把它当作数据流图来讲，核对时删去。
- 2026-12-16 增补的变体里，没有核对到可靠对应物的有：X15 的 S33 意图日志与重放；不硬补。

## 核对记录

候选 64 行，保留 59 行（其中改写 11 行），删除 5 行，新增 0 行。

2026-12-16 增补 X15 恢复与对账、X16 期限与心跳、X17 缓存与失效三个构形和 X12 的 S41 同接口套层：候选 11 行，由另一位核对者逐行打开出处核对后保留 10 行（其中改写 1 行），删除 1 行。原来挂在 S22 下的「Django 中间件」一行改挂到 S41（官方文档把它比作洋葱，每层自己调里面那一层）。

2026-12-25 增补 X08 的 S42 一次性凭据和 X12 的 S43 先缺省后定制：候选 8 行，由另一位核对者逐行打开出处核对后保留 8 行（其中改写 4 行），删除 0 行；收录时又改了 3 行的措辞，没有加事实。出处按发布标签取原始文件核对，没有打开渲染后的文档站：Django 6.1.4、django-otp v1.8.1、Django OAuth Toolkit 3.4.2、oauthlib v3.3.1、Authlib v1.10.0、Scrapy 2.20.0、SQLAlchemy 2.1.10、Sphinx v9.2.0、setuptools v84.2.1。本页原有的 Django 行引的是 5.2 版文档，这一批用的是 6.1.4。
