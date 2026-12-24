# 哪个地址要什么权限，写成一张表（RequestMatcherDelegatingAuthorizationManager）

[← 返回](README.md) · [规格卡](../../../shapes/S23-rule-table.md) · 实例 [`Z12-08`](cases/Z12-08.md)，部分 · [直接看「照着写」](#照着写)

## 什么时候照它写

很多接口各要不同的权限，想在一处看全：「`/admin/**` 只有管理员」「退款要财务权限」「其余登录即可」。从上往下第一条匹配的算数，都不匹配就拒绝。
业务例子：订单后台的接口权限表，运营能在线改，服务有多个实例。
「某一张单据单独授权给某人、子单据跟着上级」是另一回事，见 [单条数据单独授权](S23-per-record-grant.md)。
还有「经理能做员工能做的一切」：**两页一起用**。本页管地址要什么权限，[角色层级](NEW-role-hierarchy.md) 管角色有哪些权限，接法见 [两张表一起用](#两张表一起用)。
别什么时候用：一个操作要同时满足几项认证，用 [要求清单](NEW-required-checklist.md)。

## 框架固定的流程

逐行匹配，第一个命中行的裁决器说了算，后面的行不再看；一行都没中返回拒绝。

<!-- src: web/src/main/java/org/springframework/security/web/access/intercept/RequestMatcherDelegatingAuthorizationManager.java:72-89 -->
```java
for (RequestMatcherEntry<AuthorizationManager<? super RequestAuthorizationContext>> mapping : this.mappings) {

	RequestMatcher matcher = mapping.getRequestMatcher();
	MatchResult matchResult = matcher.matcher(request);
	if (matchResult.isMatch()) {
		AuthorizationManager<? super RequestAuthorizationContext> manager = mapping.getEntry();
		if (this.logger.isTraceEnabled()) {
			this.logger.trace(
					LogMessage.format("Checking authorization on %s using %s", requestLine(request), manager));
		}
		return manager.authorize(authentication,
				new RequestAuthorizationContext(request, matchResult.getVariables()));
	}
}
if (this.logger.isTraceEnabled()) {
	this.logger.trace(LogMessage.of(() -> "Denying request since did not find matching RequestMatcher"));
}
return DENY;
```

命中行的裁决器可能返回 null（弃权）。Servlet 过滤器只在结果非 null 且不通过时抛异常，**null 是放行**：

<!-- src: web/src/main/java/org/springframework/security/web/access/intercept/AuthorizationFilter.java:96-101 -->
```java
AuthorizationResult result = this.authorizationManager.authorize(this::getAuthentication, request);
this.eventPublisher.publishAuthorizationEvent(this::getAuthentication, request, result);
if (result != null && !result.isGranted()) {
	throw new AuthorizationDeniedException("Access Denied", result);
}
chain.doFilter(request, response);
```

消息版正相反：没匹配到返回 null，它的拦截器把 null 当拒绝。响应式版命中行没结果时会接着试后面的行。同一张「表」在三处缺省行为不同。

## 实现者写什么

逐行登记「匹配条件 → 裁决器」。兜底行之后再加会当场断言失败：

<!-- src: web/src/main/java/org/springframework/security/web/access/intercept/RequestMatcherDelegatingAuthorizationManager.java:119-125 -->
```java
public Builder add(RequestMatcher matcher, AuthorizationManager<? super RequestAuthorizationContext> manager) {
	Assert.state(!this.anyRequestConfigured, "Can't add mappings after anyRequest");
	Assert.notNull(matcher, "matcher cannot be null");
	Assert.notNull(manager, "manager cannot be null");
	this.mappings.add(new RequestMatcherEntry<>(matcher, manager));
	return this;
}
```

生成过滤器时只查「有没有只写了匹配条件没写规则的行」和「表是不是空的」：

<!-- src: config/src/main/java/org/springframework/security/config/annotation/web/configurers/AuthorizeHttpRequestsConfigurer.java:183-192 -->
```java
private AuthorizationManager<HttpServletRequest> createAuthorizationManager() {
	Assert.state(this.unmappedMatchers == null,
			() -> "An incomplete mapping was found for " + this.unmappedMatchers
					+ ". Try completing it with something like requestUrls().<something>.hasRole('USER')");
	Assert.state(this.mappingCount > 0,
			"At least one mapping is required (for example, authorizeHttpRequests().anyRequest().authenticated())");
	AuthorizationManager<HttpServletRequest> manager = postProcess(
			(AuthorizationManager<HttpServletRequest>) this.managerBuilder.build());
	return AuthorizeHttpRequestsConfigurer.this.postProcessor.postProcess(manager);
}
```

## 写错了谁来拦

- 启动时：Servlet 和响应式 Web 的写法拦「兜底行后再加行」；消息和 RSocket 的写法不拦，那些行静默轮不到。
- **前面的宽行盖住后面的窄行，任何一版都不查**：`/orders/**` 写在 `/orders/*/refund` 前面，退款那行永远不生效。
- 运行时：命中行弃权，Servlet 版放行（见上）。
- URL 表装配时定死，运行中不能整体换。
- 旧式的 SecurityMetadataSource 写法不匹配时返回空列表，缺省是放行（见 [`Z05-09`](cases/Z05-09.md)）。

## 照着写

### 规则

1. 只有明确的「通过」才放行：没匹配到行、没登录、弃权、null、抛异常、没有可用的表，都拒绝；方法和路径都算条件。检查：访问表里没有的地址，得到拒绝。
2. 行是数据，只认固定写法：方法名、通配、「要什么」认不出，或权限名不在代码的权限清单里，整表装不上；公开行第一段必须是固定的字。检查：`PSOT`、拼错的权限名、`public /**` 都装不上。
3. 某一行被前面的行完全盖住就装不上，兜底行后面再加行也一样。检查：把 `/orders/**` 挪到退款行前面，装表报错。
4. 改表只走「发布」：带上打开编辑页时的版本号，整表先校验，再用带旧版本条件的写入一次换上；版本对不上就拒绝，让运营重新加载，不许直接覆盖。角色表和地址表同一个版本。检查：两人基于同一版发布，只有一个成功。
5. 多实例：改完发通知，每个实例另有定时比版本兜底；超过最长容忍时间没能确认手里是最新版，就全部拒绝；登录接口和健康检查不进可改的表，在闸门之前固定放行。检查：丢掉通知后定时任务能换表；停掉存储，过了时限访问被拒。
6. 匹配前先查路径是否规范，带 `..`、`//`、`;`、`%`、`*`、`\`、控制字符的直接拒绝；拿来匹配的路径和业务路由用的是同一个。检查：`/public/../admin`、路径里夹换行都被拒。
7. 改表本身要权限；改完自己进不了权限页、或没有任何权限的登录用户能进权限页，都不许发布；存修改人。命中行和版本记日志，对外只回「要登录」或「无权限」。检查：把自己锁在外面的表发布失败。

### 骨架

示意，已编译，内存存储下运行过（Java 21），范围见下面「跑过什么」。

<!-- skel -->
```java
import java.time.*;
import java.util.*;
import java.util.concurrent.*;
import java.util.concurrent.atomic.AtomicReference;
record RowData(String id, String method, String pattern, String need) {}   // need: public / login / authority:权限名
record RoleData(String name, Set<String> own, Set<String> includes) {
    RoleData { own = Set.copyOf(own); includes = Set.copyOf(includes); }
}
record Snapshot(long version, List<RoleData> roles, List<RowData> rows) {   // 规则 4：两张表一个版本
    Snapshot { roles = List.copyOf(roles); rows = List.copyOf(rows); }
}
record Decision(boolean allowed, String rowId) {}
// 和角色表的接缝，实现照角色层级页
interface RoleExpansion { Set<String> permissionsOf(Collection<String> roleNames); }
interface RoleCompiler { RoleExpansion compile(List<RoleData> roles, Set<String> catalog); }   // 装不过抛异常
interface UserRoles { Set<String> rolesOf(String userId); }   // 现取
interface PolicyStore {
    long version();      // 读主库，不读从库和缓存
    Snapshot load();     // 版本和两张表出自同一个快照
    // 同一事务：UPDATE head SET version=新版 WHERE version=expected，影响 1 行才写两张表和修改记录
    boolean save(Snapshot next, long expectedVersion, String editor);
}
interface ChangeBus { void announce(long version); void subscribe(Runnable onChange); }   // 可能丢、乱序、重复
final class StaleVersion extends RuntimeException { StaleVersion() { super("表已被别人改过，请重新加载"); } }
record Row(String id, String method, List<String> pattern, String kind, String arg) {
    static Row parse(RowData d, Set<String> catalog) {
        if (d.id() == null || d.method() == null || d.pattern() == null || d.need() == null || !d.pattern().startsWith("/"))
            throw new IllegalStateException("缺字段: " + d);
        List<String> segs = Table.split(d.pattern());
        int deep = segs.indexOf("**");
        String[] need = d.need().split(":", 2);
        // 规则 2：方法、通配、要求、权限名都只认固定写法
        if (!Set.of("*", "GET", "HEAD", "POST", "PUT", "PATCH", "DELETE", "OPTIONS").contains(d.method())
                || (deep >= 0 && deep != segs.size() - 1)
                || segs.stream().anyMatch(s -> !s.equals("*") && !s.equals("**") && s.matches(".*[*?{}].*")))
            throw new IllegalStateException("方法或通配写法不对: " + d.id());
        boolean ok = switch (need[0]) {
            case "public" -> need.length == 1 && (segs.isEmpty() || !segs.get(0).startsWith("*"));
            case "login" -> need.length == 1;
            case "authority" -> need.length == 2 && catalog.contains(need[1]);
            default -> false;
        };
        if (!ok) throw new IllegalStateException("要求写法不对、权限名不认识或公开范围太大: " + d.id());
        return new Row(d.id(), d.method(), segs, need[0], need.length == 2 ? need[1] : "");
    }
}
final class Table {   // 一版规则：造出来就校验过，之后只读
    final long version;
    final RoleExpansion roles;
    private final List<Row> rows;
    Table(Snapshot s, RoleCompiler compiler, Set<String> catalog) {
        version = s.version();
        roles = compiler.compile(s.roles(), catalog);
        rows = s.rows().stream().map(d -> Row.parse(d, catalog)).toList();
        Set<String> ids = new HashSet<>();
        for (int i = 0; i < rows.size(); i++) {
            Row r = rows.get(i);
            if (!ids.add(r.id())) throw new IllegalStateException("行号重复: " + r.id());
            // 规则 3：被前面某一行完全盖住就失败
            for (Row before : rows.subList(0, i))
                if ((before.method().equals("*") || before.method().equals(r.method()))
                        && covers(before.pattern(), r.pattern()))
                    throw new IllegalStateException(r.id() + " 永远轮不到，被 " + before.id() + " 盖住");
        }
    }
    static List<String> split(String path) {
        return Arrays.stream(path.split("/")).filter(s -> !s.isEmpty()).toList();
    }
    // a 能匹配的是否包含 b 能匹配的全部；b 是具体路径时就是普通匹配
    private static boolean covers(List<String> a, List<String> b) {
        for (int i = 0; i < a.size(); i++) {
            if (a.get(i).equals("**")) return true;
            if (i >= b.size() || b.get(i).equals("**")) return false;
            if (!a.get(i).equals("*") && !a.get(i).equals(b.get(i))) return false;
        }
        return a.size() == b.size();
    }
    Decision decide(Set<String> perms, String method, String path) {   // perms 是展开后的权限，没登录为 null
        // 规则 6：不规范的路径不参与匹配
        if (method == null || path == null || !path.startsWith("/") || path.chars().anyMatch(Character::isISOControl)
                || path.matches("(?s).*(//|;|%|\\*|\\\\|/\\.\\.?(/|$)).*"))
            return new Decision(false, "bad-path");
        for (Row r : rows) {
            if (!(r.method().equals("*") || r.method().equals(method)) || !covers(r.pattern(), split(path))) continue;
            boolean ok = r.kind().equals("public")
                    || perms != null && (r.kind().equals("login") || perms.contains(r.arg()));
            return new Decision(ok, r.id());
        }
        return new Decision(false, "no-match");   // 规则 1
    }
}
final class Gate {
    static final String EDIT = "/admin/policy";
    private static final System.Logger LOG = System.getLogger("access");
    private record State(Table table, Instant confirmedAt) {}
    private final PolicyStore store; private final ChangeBus bus; private final RoleCompiler compiler;
    private final UserRoles users; private final Set<String> catalog;
    private final Clock clock; private final Duration maxStale;
    private final AtomicReference<State> state;
    Gate(PolicyStore store, ChangeBus bus, RoleCompiler compiler, UserRoles users, Set<String> catalog, Clock clock, Duration maxStale) {
        this.store = store; this.bus = bus; this.compiler = compiler; this.users = users;
        this.catalog = catalog; this.clock = clock; this.maxStale = maxStale;
        Instant asked = clock.instant();
        state = new AtomicReference<>(new State(new Table(store.load(), compiler, catalog), asked));   // 装不上就启动失败
        bus.subscribe(this::refresh);
    }
    // 规则 5：收到通知调它，定时任务也调它
    void refresh() {
        try {
            Instant asked = clock.instant();   // 读库之前取时间
            Table t = state.get().table();
            if (store.version() != t.version) t = new Table(store.load(), compiler, catalog);
            adopt(new State(t, asked));
        } catch (RuntimeException e) {
            LOG.log(System.Logger.Level.ERROR, "刷新权限表失败，旧表超时后会全部拒绝", e);
        }
    }
    private void adopt(State fresh) {   // 版本只进不退，慢线程手里的旧表盖不掉新表
        state.accumulateAndGet(fresh, (old, neu) -> neu.table().version > old.table().version
                || neu.table().version == old.table().version && neu.confirmedAt().isAfter(old.confirmedAt()) ? neu : old);
    }
    private Table usable() {
        State s = state.get();
        return clock.instant().isBefore(s.confirmedAt().plus(maxStale)) ? s.table() : null;   // 到点就算过期
    }
    Set<String> permissionsOf(String userId) {   // 业务里的数据级判断用同一版角色表，过时限同样什么都没有
        Table t = usable();
        return t == null || userId == null ? Set.of() : t.roles.permissionsOf(users.rolesOf(userId));
    }
    int check(String userId, String method, String path) {
        Decision d = new Decision(false, "no-table");
        long version = -1;
        try {
            Table t = usable();   // 一次请求只取一次，角色展开和地址匹配用同一版
            if (t != null) {
                version = t.version;
                Set<String> perms = userId == null ? null : t.roles.permissionsOf(users.rolesOf(userId));
                d = t.decide(perms, method, path);
            }
        } catch (RuntimeException e) {
            LOG.log(System.Logger.Level.ERROR, "鉴权出错，按拒绝", e);   // 规则 1
        }
        // 规则 7：内部记版本和命中行，对外只有 401 / 403
        LOG.log(System.Logger.Level.INFO, "v{0} {1} {2} 命中 {3} 放行={4}", version, method,
                String.valueOf(path).replaceAll("\\p{Cntrl}", "?"), d.rowId(), d.allowed());
        return d.allowed() ? 200 : userId == null ? 401 : 403;
    }
    Snapshot openEditor(String editor) {   // 编辑页拿到的版本号，发布时原样带回
        if (check(editor, "POST", EDIT) != 200) throw new SecurityException("无权限");
        return store.load();
    }
    long publish(String editor, long baseVersion, List<RoleData> roles, List<RowData> rows) {
        refresh();
        Table now = usable();
        // 规则 7：改表本身要权限
        if (editor == null || now == null) throw new SecurityException("无权限");
        Set<String> mine = users.rolesOf(editor);
        if (!now.decide(now.roles.permissionsOf(mine), "POST", EDIT).allowed()) throw new SecurityException("无权限");
        // 规则 4：版本对不上不写
        if (baseVersion != now.version) throw new StaleVersion();
        Snapshot data = new Snapshot(baseVersion + 1, roles, rows);
        Table next = new Table(data, compiler, catalog);   // 整表校验，不过就抛，什么都没改
        // 规则 7：不许把自己锁在外面，不许把权限页放给没权限的人
        if (!next.decide(next.roles.permissionsOf(mine), "POST", EDIT).allowed()
                || next.decide(Set.of(), "POST", EDIT).allowed())
            throw new IllegalArgumentException("权限页那一行不对");
        Instant asked = clock.instant();
        if (!store.save(data, baseVersion, editor)) throw new StaleVersion();   // 规则 4
        adopt(new State(next, asked));
        try { bus.announce(data.version()); }   // 规则 5：发失败不算发布失败，定时任务兜底
        catch (RuntimeException e) { LOG.log(System.Logger.Level.WARNING, "通知失败", e); }
        return data.version();
    }
}
interface Exchange { String userId(); String method(); String path(); void reject(int status); void proceed(); }
final class Wiring {   // 装配
    static final Set<String> CATALOG = Set.of("ORDER_READ", "ORDER_REFUND", "POLICY_EDIT");   // 跟着代码走
    static final List<RowData> FIRST_ROWS = List.of(   // 建库时的初始行
            new RowData("policy", "*", "/admin/policy/**", "authority:POLICY_EDIT"),
            new RowData("refund", "*", "/orders/*/refund", "authority:ORDER_REFUND"),   // 敏感行不限方法
            new RowData("orders", "*", "/orders/**", "authority:ORDER_READ"),
            new RowData("me", "*", "/me/**", "login"));   // 不写 "/**" 兜底：没列出来的地址一律拒绝
    // 规则 5：不归表管，运营改错、全部拒绝时也能登录、存活检查不受影响（只认一模一样的路径）
    static final Set<String> OUTSIDE = Set.of("/login", "/health");
    static Gate build(PolicyStore store, ChangeBus bus, RoleCompiler compiler, UserRoles users,
                      ScheduledExecutorService timer) {   // compiler 传角色页的 Grants.RoleTable::new
        Gate gate = new Gate(store, bus, compiler, users, CATALOG, Clock.systemUTC(), Duration.ofSeconds(60));
        timer.scheduleWithFixedDelay(gate::refresh, 10, 10, TimeUnit.SECONDS);
        return gate;
    }
    static void filter(Gate gate, Exchange ex) {   // 调用方：在任何业务处理之前
        if (ex.path() != null && OUTSIDE.contains(ex.path())) { ex.proceed(); return; }
        int status = gate.check(ex.userId(), ex.method(), ex.path());
        if (status == 200) ex.proceed(); else ex.reject(status);
    }
}
```

### 两张表一起用

- 地址表里**只写权限名**（`authority:ORDER_REFUND`），不写角色名；「经理包含员工」只写在角色表里。
- 判断用**展开后的权限集合**：`check` 里先 `permissionsOf(角色)`，再匹配地址。
- **两张表一个版本、一起发布**。分开发版，改权限名时会有一段「新地址表配旧角色表」，该进的人进不去或不该进的人进得去。只改一张表，也整份带上另一张发布。
- 接缝是 `RoleCompiler`：传 [角色层级](NEW-role-hierarchy.md) 骨架的 `Grants.RoleTable::new`（`RoleData`、`RoleExpansion`、`UserRoles` 两页同名同形，合并时留一份）。
- 业务代码里「能不能审批这张单」这类判断用 `gate.permissionsOf(用户)`，和地址表同一版；别另存一份角色表。
- 不需要上下级时，`includes` 全留空即可。

### 边界情况

- 空输入或重复：路径为 null、没登录、没有可用的表都拒绝；空地址表全部拒绝（也就发布不出去）；行号重复、两行相同装不上；同一次发布点两下，第二下版本对不上。
- 全部拒绝时改表页也进不去：存储故障靠存储恢复；新表本实例装不上，要从装得上的实例发布或直接改库，这时重启也起不来。
- 并发：一次请求只取一次当前表，看不到半张表；发布靠带版本条件的写入分胜负；已经在判的请求用旧版判完。
- **改完多久生效**：本实例立即；别的实例收到通知后是一次加载的时间；通知丢了最多 10 秒（定时间隔）加一次加载。**硬上限 60 秒**：写入满 60 秒后，各实例要么用新表，要么全部拒绝。要「下一个请求就生效」：`check` 开头先比一次版本，读版本失败或新表装不上就按拒绝处理（业务里用的 `permissionsOf` 同样要比），代价是每次判断读一次库。别直接调 `refresh()`，它自己吞异常，读失败时旧表还能用到 60 秒。
- **读不到新表时**：60 秒内继续用旧表（存储抖一下不该让全站不可用），超过就全部拒绝（否则撤掉的权限可能一直有效）。撤权一秒都不能晚的系统把时限设小或每请求比版本。时限要比定时间隔大几倍。
- 失败或超时后结果不明：`save` 抛异常时不知道写没写进，让运营重新加载看版本，不要自动重发。判断抛异常按拒绝。
- 滚动发布：新增权限名要先把代码（权限清单）发到所有实例，再改表；否则旧实例装不上新表，60 秒后全部拒绝。库回滚到旧版本号同样会这样，要重启实例。
- 上限和长时间运行：地址表逐行扫，几百行以内够用；定时任务停了，时限一到就全部拒绝，要配告警。
- 谁能发布：有权限页权限的人能给自己加任何权限，要限制「只能授出自己有的」或加第二人复核时，骨架没有处理。
- 盖住检查只比两两行：几条窄行合起来盖住后面一行查不出来。`HEAD`、`OPTIONS` 按单独的方法匹配：只写 `GET` 的行管不到 `HEAD`，会落到后面的行；跨域预检（不带登录的 `OPTIONS`）要另写公开行或在闸门前处理。路径大小写和末尾斜杠的口径要和业务路由一致：骨架区分大小写、忽略末尾斜杠。
- 骨架没有兜底行，新加的接口不登记就谁也进不去。确实要「其余登录即可」，才在最后加一行 `/**` → `login`。
- 宽的行会接住没对上的敏感地址：表里比较区分大小写，`/orders/1/Refund` 对不上退款行，会落到 `/orders/**`，只有查看权限的人也放行（实跑确认）。方法对不上同样会落下去，所以敏感行方法写 `*`；业务路由不区分大小写或会再解码时，先把路径统一再匹配，否则等于绕过。

### 跑过什么

临时目录里把第一块骨架和角色页骨架合在一起，配内存版存储和通知跑过：两个运营基于同一版依次和并发发布（只成功一个）、发布的同时并发判断（没有出现新旧两张表混用）、没写到的地址被拒、经理能进员工的地址、坏表和无权限发布被拒、通知丢失后靠 `refresh` 换表、存储故障超过时限后拒绝（假时钟）。
没跑过：真实数据库的带条件写入和读一致性、真实消息通知、定时线程。

### 和规格卡不一样的地方

- 框架这张表条件是匹配器对象、结果是代码对象，装配时定死。运营要在线改时**听规格卡**：行是数据，整表校验后替换。
- 框架不查行间遮盖，也不声明缺省结论之外的覆盖关系。**听规格卡**：装表时查。
- 规格卡只要求整表替换，没说基于哪一版改、别的实例怎么换。**这里照本页**：整体替换挡不住两人互相覆盖，也管不到别的机器。
