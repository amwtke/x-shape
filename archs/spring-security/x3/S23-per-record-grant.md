# 单条数据单独授权，没写就跟上级（AclImpl）

[← 返回](README.md) · [规格卡](../../../shapes/S23-rule-table.md) · 实例 [`Z04-07`](cases/Z04-07.md)，贴合 · [直接看「照着写」](#照着写)

## 什么时候照它写

授权落在某一条数据上：「这份合同只让张三看」「文件夹授权后里面的单据也能看」「对某人单独禁止」。
业务例子：报销单据放在部门文件夹里，财务对整个文件夹可审批，个别单据单独禁止某人。
别什么时候用：只看角色和接口地址、和哪条数据无关，改用 [访问规则表](S23-access-rule-table.md)；能按数据内容现算的条件（只看本部门、不能审批自己的单）直接写进业务查询，不用逐条登记。

## 框架固定的流程

每条数据有一串条目（身份、权限、允许或拒绝）。按「要的权限 → 身份 → 条目」三层找，身份是本人在前、角色在后，权限要掩码完全相等。允许立即通过；拒绝只记下，换下一个权限接着试。

<!-- src: acl/src/main/java/org/springframework/security/acls/domain/DefaultPermissionGrantingStrategy.java:79-111 -->
```java
for (Permission p : permission) {
	for (Sid sid : sids) {
		// Attempt to find exact match for this permission mask and SID
		boolean scanNextSid = true;
		for (AccessControlEntry ace : aces) {
			if (isGranted(ace, p) && ace.getSid().equals(sid)) {
				// Found a matching ACE, so its authorization decision will
				// prevail
				if (ace.isGranting()) {
					// Success
					if (!administrativeMode) {
						this.auditLogger.logIfNeeded(true, ace);
					}
					return true;
				}

				// Failure for this permission, so stop search
				// We will see if they have a different permission
				// (this permission is 100% rejected for this SID)
				if (firstRejection == null) {
					// Store first rejection for auditing reasons
					firstRejection = ace;
				}
				scanNextSid = false; // helps break the loop

				break; // exit aces loop
			}
		}
		if (!scanNextSid) {
			break; // exit SID for loop (now try next permission)
		}
	}
}
```
所以「本人禁止、角色允许」结果是拒绝，因为本人排在前面；反过来「本人允许、角色禁止」结果是通过。同一个身份又允许又禁止时，清单里靠前的那条算数。
本级没有任何匹配、且允许继承时才问上级。下级写了允许，上级的禁止就看不到了。

<!-- src: acl/src/main/java/org/springframework/security/acls/domain/DefaultPermissionGrantingStrategy.java:113-129 -->
```java
if (firstRejection != null) {
	// We found an ACE to reject the request at this point, as no
	// other ACEs were found that granted a different permission
	if (!administrativeMode) {
		this.auditLogger.logIfNeeded(false, firstRejection);
	}
	return false;
}

// No matches have been found so far
if (acl.isEntriesInheriting() && (acl.getParentAcl() != null)) {
	// We have a parent, so let them try to find a matching ACE
	return acl.getParentAcl().isGranted(permission, sids, false);
}

// We either have no parent, or we're the uppermost parent
throw new NotFoundException("Unable to locate a matching ACE for passed permissions and SIDs");
```
问到顶还没有是抛 `NotFoundException`，不是返回 false。权限判断入口 `AclPermissionEvaluator` 接住它当拒绝；自己直接调 `isGranted` 的代码要自己接，并且按拒绝处理。

## 实现者写什么

登记数据的身份、条目、上级和所有者。**谁能改授权**由 `AclAuthorizationStrategy` 判，改条目、换上级的方法会先调它：

<!-- src: acl/src/main/java/org/springframework/security/acls/domain/AclAuthorizationStrategyImpl.java:100-132 -->
```java
	// Check if authorized by virtue of ACL ownership
	Sid currentUser = createCurrentUser(authentication);
	Sid owner = acl.getOwner();
	if (owner != null && currentUser.equals(owner)
			&& ((changeType == CHANGE_GENERAL) || (changeType == CHANGE_OWNERSHIP))) {
		return;
	}

	// Iterate this principal's authorities to determine right
	Collection<? extends GrantedAuthority> reachableGrantedAuthorities = this.roleHierarchy
		.getReachableGrantedAuthorities(authentication.getAuthorities());
	Set<String> authorities = AuthorityUtils.authorityListToSet(reachableGrantedAuthorities);
	if (owner instanceof GrantedAuthoritySid
			&& authorities.contains(((GrantedAuthoritySid) owner).getGrantedAuthority())) {
		return;
	}

	// Not authorized by ACL ownership; try via administrative permissions
	GrantedAuthority requiredAuthority = getRequiredAuthority(changeType);

	if (authorities.contains(requiredAuthority.getAuthority())) {
		return;
	}

	// Try to get permission via ACEs within the ACL
	List<Sid> sids = this.sidRetrievalStrategy.getSids(authentication);
	if (acl.isGranted(Arrays.asList(BasePermission.ADMINISTRATION), sids, false)) {
		return;
	}

	throw new AccessDeniedException(
			"Principal does not have required ACL permissions to perform requested operation");
}
```
即所有者、持有指定系统权限的人、或在这条数据上有 `ADMINISTRATION` 条目的人。它不限制「只能授出自己有的」。
上级是普通的引用，设置时只拦「自己当自己的上级」，更长的环要自己查：

<!-- src: acl/src/main/java/org/springframework/security/acls/domain/AclImpl.java:247-252 -->
```java
@Override
public void setParent(@Nullable Acl newParent) {
	this.aclAuthorizationStrategy.securityCheck(this, AclAuthorizationStrategy.CHANGE_GENERAL);
	Assert.isTrue(newParent == null || !newParent.equals(this), "Cannot be the parent of yourself");
	this.parentAcl = newParent;
}
```

缓存里下级对象嵌着上级对象，所以 `JdbcMutableAclService.updateAcl` 改一处会递归清掉全部下级（源码见 [S39 页](../x17/S39-permission-change-evict.md)）。

列表场景有 `AclPermissionCacheOptimizer`，它只是把一批对象的清单提前装进缓存，判断仍是一个一个做。

## 写错了谁来拦

- 运行时：要问的身份没装载抛 `UnloadedSidException`。
- 条目次序写反、同一身份又允许又禁止、`A → B → A` 这样的环：都没有检查。
- 先分页查出数据再逐条过滤：不报错，但每页条数不足、总数不对。

## 照着写

### 规则

1. 没有结论就拒绝：没这条数据、问到顶没写、成环、往上 20 层内没写到、参数为空、查库出错。检查：空清单的根文件夹下任何人都被拒。
2. 同一级里禁止压过允许，不分本人还是角色，也不看条目次序；本级写了（任一种）就不再问上级，所以近的盖过远的。检查：角色允许加本人禁止得拒绝；上级禁止、下级允许得通过。
3. 上级关系不能成环：换上级时沿新上级往上走，碰到自己就拒绝；检查和写入在同一把锁（库里是同一事务先锁一行「树锁」）里。检查：两人同时做 A 挂到 B、B 挂到 A，只成一个。
4. 一条数据的整张清单带版本号一步换掉。检查：两人基于同一版改，后交的被拒。
5. 改授权的人要是所有者或在这条数据上有 `MANAGE`；不是所有者的，新增允许、删掉禁止都只限自己有的权限；换上级只许本条所有者做，还要能管新上级（否则可以挪进自己的文件夹给自己授权）。检查：只有 `MANAGE` 的人给自己加 `APPROVE` 被拒，把别人的单据挪进自己文件夹也被拒。
6. 缓存了算出来的结果，改授权或换上级后本条和全部下级一起清，写提交之后清，回填前比代次。多实例照 [权限改了作废缓存](../x17/S39-permission-change-evict.md)。检查：撤掉文件夹授权，里面单据的下一次判断被拒。
7. 列表把授权条件带进查询，不许查出来逐条判；查询的结论要和单条判断一致。检查：同一批数据两种算法结果相同，分页每页条数足。
8. 权限按项精确匹配，`MANAGE` 不自带 `READ`、`APPROVE`。检查：只授 `MANAGE` 的人读不到内容。

### 骨架

示意，已编译；内存部分和列表 SQL 运行过（Java 21），范围见下面「跑过什么」。

<!-- skel -->
```java
import java.util.*;
import java.util.concurrent.ConcurrentHashMap;
enum Perm { READ, APPROVE, MANAGE }
record Grant(String sid, Perm perm, boolean allow) {}   // sid："u:用户" 或 "r:角色"
record Doc(String id, String parentId, String owner, List<Grant> grants, long version) {
    Doc { grants = List.copyOf(grants); } }
record User(String id, Set<String> sids) { User { sids = Set.copyOf(sids); } }   // sids 含本人和展开后的角色
final class DocAccess {
    private static final int MAX_DEPTH = 20;
    private record Key(Set<String> sids, Perm perm) {}
    private final Map<String, Doc> docs = new HashMap<>();   // 读写都在 this 锁里
    private final Map<String, Map<Key, Boolean>> cache = new ConcurrentHashMap<>();
    private volatile long generation;
    DocAccess(List<Doc> initial) {   // 启动时查：重号、缺上级、成环、过深
        for (Doc d : initial) if (docs.put(d.id(), d) != null) throw new IllegalStateException("重号: " + d.id());
        for (Doc d : initial) checkChain(d.id(), d.parentId());
    }
    // 规则 3：沿上级往上走，碰到自己、缺节点、超层数都不行
    private void checkChain(String id, String parentId) {
        int depth = 1;
        for (String p = parentId; p != null; p = docs.get(p).parentId())
            if (p.equals(id) || !docs.containsKey(p) || ++depth > MAX_DEPTH)
                throw new IllegalArgumentException("上级关系不合法: " + id);
    }
    boolean allowed(User who, Perm perm, String docId) {
        if (who == null || perm == null || docId == null) return false;   // 规则 1
        Key key = new Key(who.sids(), perm);
        long seen = generation;
        Boolean hit = cache.getOrDefault(docId, Map.of()).get(key);
        if (hit != null) return hit;
        boolean result = fresh(who.sids(), perm, docId);
        synchronized (cache) {   // 规则 6：算的期间有人改过就不回填
            if (seen == generation) cache.computeIfAbsent(docId, d -> new ConcurrentHashMap<>()).put(key, result);
        }
        return result;
    }
    private synchronized boolean fresh(Set<String> sids, Perm perm, String docId) {
        Set<String> visited = new HashSet<>();
        for (String id = docId; id != null && visited.size() < MAX_DEPTH && visited.add(id); ) {
            Doc d = docs.get(id);
            if (d == null) return false;   // 规则 1
            boolean allow = false;
            for (Grant g : d.grants()) {
                if (g.perm() != perm || !sids.contains(g.sid())) continue;   // 规则 8
                if (!g.allow()) return false;   // 规则 2：同级禁止优先
                allow = true;
            }
            if (allow) return true;   // 规则 2：本级有结论，不问上级
            id = d.parentId();
        }
        return false;   // 规则 1
    }
    private Doc requireManage(User actor, String docId) {   // 规则 5：现查，不走缓存
        Doc d = docId == null ? null : docs.get(docId);
        if (actor == null || d == null || !(d.owner().equals(actor.id()) || fresh(actor.sids(), Perm.MANAGE, docId)))
            throw new SecurityException("无权限");
        return d;
    }
    synchronized void setGrants(User actor, String docId, List<Grant> next, long expectedVersion) {
        Doc d = requireManage(actor, docId);
        if (d.version() != expectedVersion) throw new IllegalStateException("已被别人改过");   // 规则 4
        List<Grant> widened = new ArrayList<>();
        next.stream().filter(g -> g.allow() && !d.grants().contains(g)).forEach(widened::add);
        d.grants().stream().filter(g -> !g.allow() && !next.contains(g)).forEach(widened::add);
        if (!d.owner().equals(actor.id()))   // 规则 5：只能放开自己有的
            for (Grant g : widened)
                if (!fresh(actor.sids(), g.perm(), docId)) throw new SecurityException("不能授出自己没有的权限");
        docs.put(docId, new Doc(docId, d.parentId(), d.owner(), next, expectedVersion + 1));
        evictSubtree(docId);
    }
    synchronized void move(User actor, String docId, String newParentId) {
        Doc d = requireManage(actor, docId);
        if (!d.owner().equals(actor.id())) throw new SecurityException("只有所有者能换上级");   // 规则 5
        requireManage(actor, newParentId);
        checkChain(docId, newParentId);      // 规则 3：和写入同一把锁
        docs.put(docId, new Doc(docId, newParentId, d.owner(), d.grants(), d.version() + 1));
        try { docs.values().forEach(c -> checkChain(c.id(), c.parentId())); }   // 子孙也不能超层，否则重启装不上
        catch (IllegalArgumentException e) { docs.put(docId, d); throw e; }
        evictSubtree(docId);
    }
    private void evictSubtree(String rootId) {   // 规则 6：写完之后清本条和全部下级
        synchronized (cache) {
            generation++;
            Deque<String> todo = new ArrayDeque<>(List.of(rootId));
            Set<String> done = new HashSet<>();
            while (!todo.isEmpty()) {
                String id = todo.pop();
                if (!done.add(id)) continue;
                cache.remove(id);
                docs.values().stream().filter(c -> id.equals(c.parentId())).forEach(c -> todo.add(c.id()));
            }
        }
    }
}
interface DocQuery { List<String> ids(String sql, Set<String> sids, String perm, String after, int limit); }
final class DocService {   // 调用方
    // 表：doc(id 主键, parent_id, owner)、doc_grant(doc_id, sid, perm, allow 存 0/1)
    // 规则 7：从直接允许的节点往下展开，遇到自己写了结论的下级就停；MIN(allow)=0 即有禁止（规则 2）
    static final String LIST_SQL = """
        WITH RECURSIVE own(doc_id, allow) AS (
          SELECT doc_id, MIN(allow) AS allow FROM doc_grant
          WHERE perm = :perm AND sid IN (:sids) GROUP BY doc_id),
        visible(id, depth) AS (
          SELECT o.doc_id, 1 FROM own o JOIN doc d ON d.id = o.doc_id WHERE o.allow = 1
          UNION ALL
          SELECT d.id, v.depth + 1 FROM doc d JOIN visible v ON d.parent_id = v.id
          WHERE v.depth < 20 AND NOT EXISTS (SELECT 1 FROM own o WHERE o.doc_id = d.id))
        SELECT DISTINCT id FROM visible WHERE id > :after ORDER BY id LIMIT :limit
        """;
    private final DocAccess access; private final DocQuery query; DocService(DocAccess access, DocQuery query) { this.access = access; this.query = query; }
    void approve(User who, String docId) {
        if (!access.allowed(who, Perm.APPROVE, docId)) throw new SecurityException("无权限");
    }   // 通过后才改单据状态，用带条件的更新（WHERE status='PENDING'）
    List<String> readable(User who, String after, int limit) {
        if (who == null || who.sids().isEmpty()) return List.of();   // 规则 1：空身份不拼进 IN ()
        return query.ids(LIST_SQL, who.sids(), Perm.READ.name(), after, Math.max(1, Math.min(limit, 100)));   // 负数在有的库里等于不限
    }
}
final class Wiring {   // 装配：根文件夹由系统建，启动时整棵树校验
    static DocService build(DocQuery query) {
        Doc root = new Doc("finance", null, "admin", List.of(new Grant("r:finance", Perm.APPROVE, true)), 1);
        return new DocService(new DocAccess(List.of(root)), query);
    }
}
```

### 边界情况

- 空或重复：参数为空时判断拒绝、列表为空（第一页 `after` 传空串，传 null 得空页）；空清单表示跟上级；同一清单提交两次，第二次版本对不上。
- 并发：读链和改树在一把锁里，看不到改了一半的树；算的期间有改动就不回填。进行中的审批与撤权谁先谁后，要靠落库时再核版本（[S39 页](../x17/S39-permission-change-evict.md) 规则 7），骨架没有处理。
- 失败或超时：内存版不涉及。换成库时，提交结果不明也要清缓存，再让人重新读版本，不自动重发。
- 两份数据：骨架里单条判断读内存、列表读库，`setGrants`、`move` 只改内存，改完两边就不一致；上线时写库，单条判断从同一库读。
- 上限：最多 20 层，挪动后连子孙一起查。清下级时逐层扫全表，库里按 `parent_id` 建索引查。
- 列表量大：直接授权节点下面数据很多时，递归查询每页都要展开一遍；改成授权变更时算好一张「身份可见」表。这时同样要连下级一起重算。
- 长时间运行：缓存只增不减，身份组合多时、有人拿不存在的编号反复查时，要加容量和期限；多实例广播、新建和删除数据、清授权，骨架没有处理（新建要在同一把锁里查上级链，再登记所有者）。
- 挪动会改变谁能看到：把单据挂到自己管的文件夹下，单据原上级的禁止不再生效。敏感单据的禁止写在单据本身。
- 冻结、离职这类下级也不能放开的禁止，不写成条目，在查条目之前单独判。

### 跑过什么

临时目录里跑过：同级禁止、下级盖过上级、挪单据提权和挪过深被拒、成环与自挂、两线程对挂、版本冲突、越权授出、撤权和换上级后下级缓存失效；随机树上用 H2 执行 `LIST_SQL`，和单条判断逐一比对一致。
没跑过：真实业务库（`:sids` 的展开方式、递归写法随库不同）、多实例。

### 和规格卡不一样的地方

- 规格卡是一张表从上往下首条生效。这里每条数据一张清单、不看次序、同级禁止优先。业务代码**这里照本页**：条目由很多人陆续添加，靠次序定结果看不出来。没匹配就拒绝，两边一样。
- 框架按「权限 → 身份 → 条目」找，本人允许能盖过角色禁止。业务代码**这里照本页**：要给个别人开例外，改在下一级写允许，或把禁止改小。
- 规格卡要求整表校验后替换。这里按单条数据替换清单、树结构单独校验，仍**听规格卡**：先校验后一次换上。
