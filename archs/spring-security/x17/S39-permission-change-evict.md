# 改了权限和口令，缓存和会话一起作废（JdbcMutableAclService）

[← 返回](README.md) · [规格卡](../../../shapes/S39-invalidate-on-change.md) · 实例 [`Z04-11`](cases/Z04-11.md)，部分 · 另见 [`Z03-08`](cases/Z03-08.md)、[`Z01-10`](cases/Z01-10.md) · [直接看「照着写」](#照着写)

## 什么时候照它写

用户的角色、状态、口令在库里，又缓存了一份，人也还登录着。后台一改，缓存和已登录的会话都得跟着变。

业务例子：管理员撤掉某人的审批权限，或重置了口令。此人下一次点「通过」就要被拒。

别用的时候：改数据的人收不拢（别的系统直接改库），拿不到通知，照 [S40 规格卡](../../../shapes/S40-validate-on-use.md) 用时比版本。

## 框架固定的流程

**改用户：写完库，在同一个方法里删缓存。**

<!-- src: core/src/main/java/org/springframework/security/provisioning/JdbcUserDetailsManager.java:333-339 -->
```java
		this.logger.debug("Changing password for user '" + username + "'");
		requireJdbcTemplate().update(this.changePasswordSql, newPassword, username);
		Authentication authentication = createNewAuthentication(currentUser, newPassword);
		SecurityContext context = this.securityContextHolderStrategy.createEmptyContext();
		context.setAuthentication(authentication);
		this.securityContextHolderStrategy.setContext(context);
		this.userCache.removeUserFromCache(username);
```

这是手写的一行。新加一个改权限的方法忘了写它，缓存就旧到它自己过期为止，没有任何检查。这里也没有提交后回调：外层有事务时，删缓存早于提交，并发的读可能把旧值又放回去。

**改有父子关系的数据：连子孙一起清。**

<!-- src: acl/src/main/java/org/springframework/security/acls/jdbc/JdbcMutableAclService.java:376-393 -->
```java
		// Clear the cache, including children
		clearCacheIncludingChildren(acl.getObjectIdentity());

		// Retrieve the ACL via superclass (ensures cache registration, proper retrieval
		// etc)
		return (MutableAcl) super.readAclById(acl.getObjectIdentity());
	}

	private void clearCacheIncludingChildren(ObjectIdentity objectIdentity) {
		Assert.notNull(objectIdentity, "ObjectIdentity required");
		List<ObjectIdentity> children = findChildren(objectIdentity);
		if (children != null) {
			for (ObjectIdentity child : children) {
				clearCacheIncludingChildren(child);
			}
		}
		this.aclCache.evictFromCache(objectIdentity);
	}
```

子对象缓存里嵌着父对象，所以要递归。注意清完马上又读了一次，读会把结果放回缓存，这时事务还没提交。自己写时不要照抄。

**已登录的会话：打作废标记。**

<!-- src: web/src/main/java/org/springframework/security/web/authentication/session/ConcurrentSessionControlAuthenticationStrategy.java:155-160 -->
```java
		// Determine least recently used sessions, and mark them for invalidation
		sessions.sort(Comparator.comparing(SessionInformation::getLastRequest));
		int maximumSessionsExceededBy = sessions.size() - allowableSessions + 1;
		List<SessionInformation> sessionsToBeExpired = sessions.subList(0, maximumSessionsExceededBy);
		for (SessionInformation session : sessionsToBeExpired) {
			session.expireNow();
```

**标记在下一次请求时才生效**，由过滤器查：

<!-- src: web/src/main/java/org/springframework/security/web/session/ConcurrentSessionFilter.java:137-153 -->
```java
		if (session != null) {
			SessionInformation info = this.sessionRegistry.getSessionInformation(session.getId());
			if (info != null) {
				if (info.isExpired()) {
					// Expired - abort processing
					this.logger.debug(LogMessage
						.of(() -> "Requested session ID " + request.getRequestedSessionId() + " has expired."));
					doLogout(request, response);
					this.sessionInformationExpiredStrategy
						.onExpiredSessionDetected(new SessionInformationExpiredEvent(info, request, response, chain));
					return;
				}
				// Non-expired - update last request date/time
				this.sessionRegistry.refreshLastRequest(info.getSessionId());
			}
		}
		chain.doFilter(request, response);
```

这里有两处放行：登记表里没有这个会话，照常往下走；没装这个过滤器，标记没人看。自己写时，查不到会话要当作没登录。

按人找会话，用的是主体对象当键：

<!-- src: core/src/main/java/org/springframework/security/core/session/SessionRegistryImpl.java:78-94 -->
```java
	public List<SessionInformation> getAllSessions(Object principal, boolean includeExpiredSessions) {
		Set<String> sessionsUsedByPrincipal = this.principals.get(principal);
		if (sessionsUsedByPrincipal == null) {
			return Collections.emptyList();
		}
		List<SessionInformation> list = new ArrayList<>(sessionsUsedByPrincipal.size());
		for (String sessionId : sessionsUsedByPrincipal) {
			SessionInformation sessionInformation = getSessionInformation(sessionId);
			if (sessionInformation == null) {
				continue;
			}
			if (includeExpiredSessions || !sessionInformation.isExpired()) {
				list.add(sessionInformation);
			}
		}
		return list;
	}
```

自定义的用户类没写对 `equals` 和 `hashCode`，拿新查出来的用户对象去找就找不到；同一个人每次登录各算一组，踢不全。

## 实现者写什么

用户缓存用 `setUserCache` 接到认证用的那一个（默认什么都不缓存，也什么都不删）。自己新增的改权限方法要自己删缓存。踢人：按主体取出全部会话，逐个 `expireNow()`，并装好过滤器和会话事件监听器。

## 写错了谁来拦

没有检查。漏删缓存、绕过服务直接改库、没装过滤器、主体不能比较相等，都是静悄悄地继续用旧权限。

## 照着写

### 规则

1. 改权限、角色、状态、口令只走一个方法。检查：这些表的写语句只在它里面被调用。
2. 受影响的人在事务里算，角色之间有继承时，连继承了被改角色权限的那些角色的人一起算，改前改后取并集，防环；版本和改动一起提交。检查：改被继承的角色，继承它的角色的用户也失效。
3. 事务结束后才清本机缓存并广播，写失败或提交结果不明也做；缓存持有者启动时登记，一个清失败、广播发失败，记告警接着做；收到广播只清本机，不再转发。检查：让第一个持有者抛异常，广播照发。
4. 缓存有短期限兜底（从查库开始算）；回填前比代次；权限和版本用一条语句读主库。检查：卡住查询，改权限，放行，下一次读到新值。
5. 一个人记两个版本：账号版本，任何改动都加一；登录版本，只有停用、启用、改口令、强制下线加一并删会话。只增减权限不踢人。会话记登录版本，它要在核对口令之前从主库读。检查：撤一项权限，会话还在；改口令，旧会话被拒。
6. 缓存里的登录版本比会话的旧，说明缓存过时：丢掉重读一次再判；重读后会话比库里旧才拒绝。检查：广播丢了，改口令后新登录不被拒。
7. 写操作在落库的事务里锁住用户行，再核账号版本和停用，和业务更新一起提交；不能接受晚生效的读绕过缓存（`requireFresh`）。检查：撤权和提交同时来，撤权提交之后没有写入再成功。
8. 查不到会话、查无此人、停用、版本不符、读库出错，一律拒绝。检查：每种情况请求都被拒。

### 骨架

示意，已编译；下面「跑过什么」里的场景用内存假实现跑过（Java 21）。

<!-- skel -->
```java
import java.time.*;
import java.util.*;
import java.util.concurrent.*;
import java.util.function.*;

record Access(Set<String> permissions, boolean enabled, long accessVersion, long loginVersion) {}
record Who(String userId, Access access) {}
interface UserRepo {
    Access load(String userId);        // 规则 4：一条语句读主库；查无此人返回 null
    // 随当前事务；relogin 时登录版本也加一。按用户号排序逐个锁行再更新，减少批量改动互相等死；
    // write 里已经按别的顺序改过 users 行的仍可能死锁，库会回滚其中一个，整个 change 重做
    void bumpVersions(Set<String> userIds, boolean relogin);
}
interface Tx { void inTransaction(Runnable work); }         // 自开最外层事务（已在事务里就抛）；返回即已提交
interface Holder { void evict(String userId); }             // 只删不填
interface Bus { void publish(String userId); void onMessage(Consumer<String> handler); }  // 发给别的实例
interface ApprovalStore {
    // 规则 7：同一个事务里依次做，任何一步不成返回 false：
    //  1) SELECT access_version, enabled FROM users WHERE id=? FOR UPDATE   版本相等且未停用
    //  2) UPDATE orders SET status='APPROVED', approver=? WHERE id=? AND status='PENDING'   影响 1 行
    boolean approveIfCurrent(String orderId, String userId, long accessVersion);
}

final class AccessCache implements Holder {
    private record Slot(long generation, Access value, Instant expiresAt) {}
    private final Map<String, Slot> slots = new ConcurrentHashMap<>();
    private final UserRepo repo; private final Clock clock; private final Duration ttl;
    AccessCache(UserRepo repo, Clock clock, Duration ttl) { this.repo = repo; this.clock = clock; this.ttl = ttl; }

    Access get(String userId) {
        Slot seen = slots.computeIfAbsent(userId, id -> new Slot(0, null, Instant.MIN));
        // 规则 4：到了期限就当没有
        if (seen.value() != null && clock.instant().isBefore(seen.expiresAt())) return seen.value();
        Instant start = clock.instant();
        Access loaded = repo.load(userId);
        // 规则 4：代次没变才写回
        slots.computeIfPresent(userId, (id, now) -> now.generation() == seen.generation()
                ? new Slot(now.generation(), loaded, start.plus(ttl)) : now);
        return loaded;
    }
    @Override public void evict(String userId) {
        slots.compute(userId, (id, s) -> new Slot(s == null ? 1 : s.generation() + 1, null, Instant.MIN));
    }
}

final class Sessions {
    private record Session(String userId, long loginVersion) {}
    private final Map<String, Session> byId = new ConcurrentHashMap<>();
    private final AccessCache cache;
    Sessions(AccessCache cache) { this.cache = cache; }

    // 规则 5：loginVersion 是核对口令之前从主库读到的，不能从缓存取
    void open(String sessionId, String userId, long loginVersion) {
        byId.put(sessionId, new Session(userId, loginVersion));
    }
    void removeStale(String userId) {   // 规则 5：只删旧登录版本的，提交后刚登录的不删
        Access a = cache.get(userId);
        byId.values().removeIf(s -> s.userId().equals(userId) && (a == null || s.loginVersion() < a.loginVersion()));
    }
    Who require(String sessionId) {
        Session s = sessionId == null ? null : byId.get(sessionId);
        if (s == null) throw new SecurityException("请重新登录");                  // 规则 8
        Access a = cache.get(s.userId());                                          // 规则 8：读库出错直接抛
        if (a != null && a.loginVersion() < s.loginVersion()) {                    // 规则 6：缓存过时
            cache.evict(s.userId());
            a = cache.get(s.userId());
        }
        if (a == null || !a.enabled() || a.loginVersion() != s.loginVersion())     // 规则 8
            throw new SecurityException("请重新登录");
        return new Who(s.userId(), a);
    }
    Who requireFresh(String sessionId) {                  // 规则 7：敏感的读，现查库
        cache.evict(require(sessionId).userId());
        return require(sessionId);
    }
}

final class AccessChanges {
    private static final System.Logger LOG = System.getLogger("access");
    private final UserRepo repo; private final Tx tx; private final Sessions sessions;
    private final List<Holder> holders; private final Bus bus;
    AccessChanges(UserRepo repo, Tx tx, Sessions sessions, List<Holder> holders, Bus bus) {
        if (holders.isEmpty()) throw new IllegalArgumentException("没有登记任何缓存");   // 规则 3
        this.repo = repo; this.tx = tx; this.sessions = sessions;
        this.holders = List.copyOf(holders); this.bus = bus;
        bus.onMessage(this::evictLocal);                                            // 规则 3：只清本机
    }
    // 规则 1：唯一写入口
    void change(Supplier<Set<String>> affected, Runnable write, boolean relogin) {
        Set<String> users = new HashSet<>();
        try {
            tx.inTransaction(() -> {
                users.addAll(affected.get());          // 规则 2：改前
                write.run();
                users.addAll(affected.get());          // 规则 2：改后
                if (!users.isEmpty()) repo.bumpVersions(users, relogin);   // 规则 2、5：和改动一起提交
            });
        } finally {
            for (String userId : users) {              // 规则 3：事务结束之后
                evictLocal(userId);
                if (relogin) quietly(userId, () -> sessions.removeStale(userId));   // 规则 5
                quietly(userId, () -> bus.publish(userId));
            }
        }
    }
    private void evictLocal(String userId) {
        for (Holder h : holders) quietly(userId, () -> h.evict(userId));
    }
    private void quietly(String userId, Runnable step) {
        try {
            step.run();
        } catch (RuntimeException e) {                 // 规则 3：靠期限兜底
            LOG.log(System.Logger.Level.ERROR, "作废失败 user=" + userId, e);
        }
    }
}

final class ApprovalService {
    private final Sessions sessions; private final AccessCache cache; private final ApprovalStore store;
    ApprovalService(Sessions sessions, AccessCache cache, ApprovalStore store) {
        this.sessions = sessions; this.cache = cache; this.store = store;
    }
    void approve(String sessionId, String orderId) {
        Who who = sessions.require(sessionId);
        if (!who.access().permissions().contains("order:approve")) throw new SecurityException("没有权限");
        // 规则 7：带上刚才判权限用的那个版本
        if (!store.approveIfCurrent(orderId, who.userId(), who.access().accessVersion())) {
            cache.evict(who.userId());
            throw new SecurityException("单据或权限已变更，请刷新");
        }
    }
}

/** 装配：每个实例启动时做一次。 */
record App(Sessions sessions, AccessChanges changes, ApprovalService approvals) {
    static App wire(UserRepo repo, Tx tx, Bus bus, ApprovalStore store, Clock clock) {
        AccessCache cache = new AccessCache(repo, clock, Duration.ofSeconds(60));
        Sessions sessions = new Sessions(cache);
        return new App(sessions, new AccessChanges(repo, tx, sessions, List.of(cache), bus),
                new ApprovalService(sessions, cache, store));
    }
}
```

改角色时，`affected` 返回下面这些角色里的全部用户。哪些角色继承了谁、角色里有哪些人，按自己的表查。注意方向：“管理员包含普通员工的权限”时，改普通员工要算到管理员。

<!-- skel -->
```java
import java.util.*;
import java.util.function.*;

final class RoleTree {
    // 规则 2：heirs 返回直接继承该角色权限的角色；连间接的一起取，防环
    static Set<String> withHeirs(String role, Function<String, List<String>> heirs) {
        Set<String> seen = new LinkedHashSet<>();
        Deque<String> todo = new ArrayDeque<>(List.of(role));
        while (!todo.isEmpty()) {
            String r = todo.pop();
            if (seen.add(r)) todo.addAll(heirs.apply(r));
        }
        return seen;
    }
}
```

### 「立刻生效」指什么

- **写操作**（通过、付款、删除）：撤权事务提交之后，任何实例都不会再让这个人写成功。靠落库时的行锁和版本，不靠广播。提交之前已经写进去的照算。
- **读和页面显示**：清成功的实例，之后开始的请求用新权限。别的实例收到广播后同样。广播丢了、没清成、提交后进程崩了，最坏晚一个缓存期限（这里 60 秒）。
- **不能接受这 60 秒的**：写库的照规则 7；导出工资单、看密钥这类读用 `requireFresh`；打款等调外部系统的动作，先按规则 7 的事务把「待打款」记下，记成了再调。
- 版本条件不能只写成 `UPDATE orders … WHERE EXISTS (SELECT … FROM users …)`：它不锁用户行，看不到还没提交的撤权，审批可能晚于撤权提交。

### 边界情况

- 空输入或 null：会话号为 null、查无此人都拒绝。`affected` 返回空集合时只写库。
- 重复或重入：重复作废、重复收到广播都无害。同一张单批两次，第二次影响 0 行。
- 并发：改口令和旧口令登录同时发生，会话记的是旧登录版本，第一次请求就被拒。一边给角色加人、一边撤这个角色的权限，算受影响的人时可能漏掉新加的那个（推断，看隔离级别）；骨架没有处理，业务里改角色前先锁住角色那一行。
- 失败或超时：写库回滚或结果不明照样清缓存；旧会话只在库里登录版本真的变了时才删。`approveIfCurrent` 超时时先查单据状态，不要当成失败。
- 数量或时间上限：缓存和会话按人数增长；过期会话的清理骨架没写。
- 长时间运行：会话过期、登出没写，业务里补。
- 登录代码没写：先 `repo.load` 拿登录版本，再核对口令、查停用，换一个新会话号后调 `open`。
- 多实例：`Bus` 用自己的消息通道实现，断线重连后清掉整个缓存更稳（骨架没写）。会话放共享库时，`removeStale` 换成一条带“登录版本小于新值”条件的删除语句。
- 新授的权限：广播丢了，这个实例最多一个期限内仍说「没有权限」，重新登录也一样（登录版本没变）。宁可误拒。

### 跑过什么

用临时目录里的内存假实现跑过，两个实例共用一份假库，行锁用 `ReentrantLock` 代替：

- 在途读和撤权交错：旧值没有写回缓存。
- 广播丢失：撤权后另一实例的读仍放行、审批被拒；改口令后新登录不被拒、旧会话在重读或过期后被拒。
- 缓存过期：到点后读到新权限。
- 撤权和提交同时来：两种先后各一次，再随机并发 2000 轮（多数是审批抢先，撤权抢先只有十来轮），撤权提交后没有审批成功。
- 提交后、删旧会话前刚登录的会话：保留。

没跑过：真数据库的行锁和隔离级别、SQL 本身、真消息通道、`RoleTree`。上线前要用自己的库补撤权与审批并发的测试。

### 和规格卡不一样的地方

- 框架在写方法里手写删除，不登记。听规格卡：持有者登记，入口逐个通知。
- 框架清缓存不等提交。听规格卡和本页：提交后清。
- 规格卡是纯推。本页多记版本：请求时比登录版本，落库时核账号版本，广播丢了也挡得住写。这里照本页。
