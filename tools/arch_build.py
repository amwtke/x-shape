#!/usr/bin/env python3
"""arch_build.py — 把清点、复核、裁定合成最后结果，生成各构形的实例页。

  python3 -I tools/arch_build.py spring          写 data/final.json 和 x1/ … x17/README.md、out.md
  python3 -I tools/arch_build.py spring --check  只检查合成得了没有，不写文件

优先级：data/audit/ 高于 data/rulings.json，高于 data/review/，高于 data/zones/。
卡片里「框架固定的流程」一节来自 data/flow/，环节名单在 archs/rings.json。
README.md 里 <!-- gen:名字 --> 与 <!-- /gen --> 之间的内容由本脚本覆盖。
"""
import glob
import json
import os
import re
import sys
from collections import Counter

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
sys.dont_write_bytecode = True
from arch_view import strip  # noqa: E402

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
CAT = json.load(open(os.path.join(ROOT, 'shapes/catalog.json'), encoding='utf-8'))
SHAPES = {s['id']: s for s in CAT['shapes']}


def load(p):
    return json.load(open(p, encoding='utf-8'))


def card(v):
    pat = 'shapes/examples/%s-*.md' if v[0] == 'P' else 'shapes/%s-*.md'
    f = glob.glob(os.path.join(ROOT, pat % v))[0]
    title = open(f, encoding='utf-8').readline().lstrip('# ').strip()
    title = re.sub(r'^%s[\s：:·—-]*' % v, '', title)
    return title.replace('：源码走读', ''), os.path.relpath(f, ROOT)


def fold(d):
    """合成：返回 (留下的条目, 删除的, 问题)"""
    zones = sorted(glob.glob(d + '/data/zones/*.json'))
    items = {m['id']: dict(m) for f in zones for m in load(f)}
    rul = load(d + '/data/rulings.json')
    bad, gone, into, refs = [], [], {}, []
    judged = set()
    for f in sorted(glob.glob(d + '/data/review/R*.json')):
        r, doc = os.path.basename(f)[:-5], load(f)
        for v in doc['verdicts']:
            i, k = v['id'], v['verdict']
            judged.add(i)
            m = items[i]
            m['why'] = v['why']
            if i in rul['final']:
                continue
            if k == 'keep':
                if m['shape'] != 'OUT':
                    m['variant'], m['fit'] = v['variant'], v['fit']
                m['gap'] = v.get('gap') or ''
            elif k == 'merge':
                into[i] = v['into']
            elif k == 'drop':
                gone.append(i)
            elif v['to'] == 'OUT':
                m.update(shape='OUT', variant='', fit='', gap=v.get('gap') or v['why'])
            else:
                bad.append('%s: 移到 %s，还没裁定' % (i, v['to']))
        for n, a in enumerate(doc.get('added', []), 1):
            i = '%s+%d' % (r, n)
            judged.add(i)
            items[i] = dict(a, id=i, shape=doc['shape'], variant=a.get('variant') or '',
                            fit=a.get('fit') or '', gap=a.get('gap') or '', also=[], why='')
        refs += [dict(x, shape=doc['shape'], unit=r) for x in doc.get('refinements', [])]
    for i, x in rul['final'].items():
        if i not in items:
            bad.append('裁定里的 %s 不存在' % i)
        elif 'into' in x:
            into[i] = x['into']
        elif x.get('drop'):
            gone.append(i)
        else:
            s, _, v = x['to'].partition('/')
            items[i].update(shape=s, variant=v, fit=x['fit'], gap=x.get('gap', ''), why=x['why'])
    for i, a in rul.get('also', {}).items():
        items[i]['also'] = items[i].get('also', []) + a
        items[i]['also_note'] = rul['also_note'][i]
    bad += ['%s: 没有复核' % i for i in items if i not in judged]
    audit(d, items, into, gone, bad)
    root = {}
    for i in into:
        t, seen = i, set()
        while t in into and t not in seen:
            seen.add(t)
            t = into[t]
        if t in into:
            bad.append('%s: 合并绕成了圈' % i)
        elif t not in items or t in gone:
            bad.append('%s: 合并到的 %s 不在了' % (i, t))
        else:
            root[i] = t
            items[t].setdefault('merged', []).append(i)
    keep = {i: m for i, m in items.items() if i not in into and i not in gone}
    for i, m in keep.items():
        m['also'] = sorted({a for a in m.get('also') or [] if a.split('/')[0] != m['shape']})
        m['merged_at'] = [items[x]['anchors'][0] for x in m.get('merged', [])]
        if m['shape'] != 'OUT' and m['variant'] == 'NEW' and not m['gap'] or m['fit'] == '部分' and not m['gap']:
            bad.append('%s: 缺 gap' % i)
    for x in refs:
        ids = []
        for i in x['ids']:
            i = root.get(i, i)
            if i in keep and i not in ids:
                ids.append(i)
        x['ids'] = ids
    return keep, gone, into, refs, bad


def tidy(m, root):
    """说明文字里写了半截路径的（codec/X.java:12），改成只留文件名，免得被当成完整位置去核对。"""
    def fix(t):
        return re.sub(r'((?:[\w.-]+/)+)([\w.-]+\.(?:java|kt|aj|xml|groovy))(?=:\d)',
                      lambda g: g.group(0) if os.path.isfile(os.path.join(root, g.group(0))) else g.group(2), t)
    for k in ('what', 'fixed', 'slot', 'check', 'gap', 'audit'):
        if m.get(k):
            m[k] = fix(m[k])
    m['notes'] = [fix(n) for n in m.get('notes') or []]
    m['also_why'] = {a: fix(w) for a, w in (m.get('also_why') or {}).items()}


def audit(d, items, into, gone, bad):
    """第二遍复核：data/audit/ 里的 V（逐条核对）、F（补查）、M 的 also_add、D 的 wrong。
    data/audit/rulings.json 是主持人的裁定：reject 否掉某条的改归类或删除，remerge 改并入谁，
    also 加次要归属，fix 直接改字段，retag 改归类，notes 给卡片加一句。"""
    a = d + '/data/audit'
    if not os.path.isdir(a):
        return
    rul = load(a + '/rulings.json') if os.path.exists(a + '/rulings.json') else {}
    rej = rul.get('reject', {})

    def note(i, text):
        t, seen = i, set()
        while t in into and t not in seen:
            seen.add(t)
            t = into[t]
        if t in items and text not in items[t].setdefault('notes', []):
            items[t]['notes'].append(text)

    def classify(m, r):
        s = r['shape']
        m.update(shape=s, variant='' if s == 'OUT' else r['variant'], fit='' if s == 'OUT' else r['fit'])
        if m['fit'] == '贴合' and m['variant'] != 'NEW':
            m['gap'] = ''

    for i, t in rul.get('remerge', {}).items():
        into[i] = t
    for f in sorted(glob.glob(a + '/V*.json')):
        for r in load(f)['results']:
            i, k = r['id'], r['verdict']
            m = items.get(i)
            if m is None:
                bad.append('复核里的 %s 不存在' % i)
                continue
            if i in gone or i in into:
                continue
            m['audit'] = r['why']
            if r.get('cite'):
                m['cite'] = r['cite']
            fix = dict(r.get('fix') or {})
            if k == 'drop':
                if i in rej:
                    note(i, '有复核者认为它够不上一条机制：%s（裁定保留：%s）' % (r['why'], rej[i]))
                else:
                    gone.append(i)
                continue
            if k == 'move':
                if i in rej:
                    fix.pop('gap', None)
                    note(i, '有复核者建议改归 %s：%s（裁定不改：%s）' % (
                        '/'.join(filter(None, (r['shape'], r['variant'], r['fit']))), r['why'], rej[i]))
                else:
                    m['moved_from'] = '/'.join(filter(None, (m['shape'], m['variant'], m['fit'])))
                    classify(m, r)
            m.update(fix)
            if isinstance(r.get('merged_ok'), list) and i not in rul.get('merged_note_off', []):
                for x in r['merged_ok']:
                    note(i, '并进来的条目里有不属于这段流程的部分：' + x)
    for f in sorted(glob.glob(a + '/F*.json')):
        src = {e['id']: e for e in load(a + '/followup.json')}
        for r in load(f)['results']:
            e, i = src[r['id']], r['id']
            if r['verdict'] != 'restore' or i in rej:
                if e['kind'] == 'found':
                    continue
                note(e.get('target') or i, '补查（%s）结论是维持原状：%s' % (e['from'], r['why']))
                continue
            if e['kind'] == 'found':
                items[i] = {k: e[k] for k in ('id', 'name', 'what', 'fixed', 'slot', 'check', 'anchors')}
                items[i].update(gap=e.get('gap', ''), also=[], why='')
            elif e['kind'] == 'unmerge':
                into.pop(i, None)
            m = items[i]
            classify(m, r)
            m.update(r.get('fix') or {})
            m['audit'], m['cite'] = r['why'], r.get('cite') or {}
            m['origin'] = e['from']
    for f in sorted(glob.glob(a + '/M*.json')):
        for x in load(f).get('also_add') or []:
            i = x.get('id')
            if i in rej or i not in items or i in gone:
                continue
            t = i
            while t in into:
                t = into[t]
            tag = '/'.join(filter(None, (x.get('shape'), x.get('variant'))))
            if tag and tag not in items[t].get('also', []):
                items[t]['also'] = items[t].get('also', []) + [tag]
                items[t].setdefault('also_why', {})[tag] = x.get('why', '')
    for f in sorted(glob.glob(a + '/D*.json')):
        for x in load(f).get('files', []):
            if x.get('finding') != 'wrong':
                continue
            ids = [i for i in dict.fromkeys(re.findall(r'\b[ZR]\d\d[-+]\d+\b', x['note'])) if i in items]
            for i in ids[:1]:
                note(i, '重读 `%s` 全文后的补充：%s' % (x['path'].split('/')[-1], x['note']))
    for i, texts in rul.get('notes', {}).items():
        for t in texts:
            note(i, t)
    for i, tags in rul.get('also', {}).items():
        items[i]['also'] = items[i].get('also', []) + tags
    for i, f in rul.get('fix', {}).items():      # 写页和核对时发现的卡片错误：直接改字段
        items[i].update(f)
    for i, r in rul.get('retag', {}).items():    # 主持人改归类
        items[i]['moved_from'] = '/'.join(filter(None, (items[i]['shape'], items[i]['variant'], items[i]['fit'])))
        items[i].update({k: r[k] for k in ('shape', 'variant', 'fit', 'gap') if k in r})
        if r.get('when'):                        # 不是第二遍复核改的（比如规格卡后来加了变体），写明是什么时候
            items[i]['moved_when'] = r['when']
        note(i, r['why'])
        items[i]['also'] = [a for a in items[i].get('also', []) if a != '%s/%s' % (items[i]['shape'], items[i]['variant'])]


def esc(s):
    return re.sub(r'\s+', ' ', str(s)).replace('|', '\\|').strip()


def where(m):
    out = ['`%s:%d`' % (a[0].split('/')[-1], a[1]) for a in m['anchors'][:3]]
    return '、'.join(dict.fromkeys(out))


def full(m):
    return ''.join('  - `%s:%d` `%s`\n' % (a[0], a[1], a[2]) for a in m['anchors'] + m['merged_at'])


def table(ms, part):
    if part:
        t = '| 实例 | 解决什么 | 和标准写法差在哪 | 位置 |\n|---|---|---|---|\n'
        return t + ''.join('| **%s** `%s` | %s | %s | %s |\n' % (
            esc(m['name']), m['id'], esc(m['what']), esc(m['gap']), where(m)) for m in ms)
    t = '| 实例 | 解决什么 | 固定的流程 | 你填什么 | 写错了谁来拦 | 位置 |\n|---|---|---|---|---|---|\n'
    return t + ''.join('| **%s** `%s` | %s | %s | %s | %s | %s |\n' % (
        esc(m['name']), m['id'], *(esc(m[k]) for k in ('what', 'fixed', 'slot', 'check')), where(m)) for m in ms)


WEB = ''      # 源码在网上的地址（带提交号），main 里按 zones.json 填
REPOS = {}    # 一批里有几个仓库时：路径的第一段 → 该仓库带提交号的地址


def web(path):
    """一个源码路径在网上的地址。几个仓库并排放在源码根下面时，第一段是仓库名。"""
    head, _, rest = path.partition('/')
    if head in REPOS:
        return '%s/%s' % (REPOS[head], rest)
    return '%s/%s' % (WEB, path) if WEB else ''
LANG = {'java': 'java', 'kt': 'kotlin', 'aj': 'java', 'groovy': 'groovy', 'xml': 'xml'}


def halved(text):
    """这段代码的括号是不是没配平：从方法中间截的，读的人要知道前后还有。"""
    t = re.sub(r'"(\\.|[^"\\\n])*"|\'(\\.|[^\'\\\n])\'', '', text)
    d = low = 0
    for ch in t:
        d += (ch in '{(') - (ch in '})')
        low = min(low, d)
    return low < 0 or d > low


def excerpt(root, c):
    raw = open(os.path.join(root, c[0]), encoding='utf-8', errors='replace').read()
    ls = raw.split('\n')[c[1] - 1:c[2]]
    ind = [len(l) - len(l.lstrip('\t')) for l in ls if l.strip()]
    cut = min(ind) if ind else 0
    body = '\n'.join(l[cut:] if l.strip() else '' for l in ls)
    name = '`%s` 第 %d 到 %d 行' % (c[0].rsplit('/', 1)[-1], c[1], c[2])
    if web(c[0]):
        name = '[%s](%s#L%d-L%d)' % (name, web(c[0]), c[1], c[2])
    test = '（取自框架的测试代码，主代码里没有实现）' if '/src/test/' in c[0] else ''
    part = '（从方法中间截的，前后还有代码）' if halved('\n'.join(strip(raw).split('\n')[c[1] - 1:c[2]])) else ''
    return '%s%s\n\n<!-- src: %s:%d-%d -->\n```%s\n%s\n```\n' % (
        name, test + part, c[0], c[1], c[2], LANG.get(c[0].rsplit('.', 1)[-1], 'text'), body)


def tag(m):
    return '/'.join(filter(None, (m['shape'], m['variant']))) or 'OUT'


def flows(d, keep, bad):
    """data/flow/W*.json：每条实例的固定流程，按环节一步一段源码。环节的名单在 archs/rings.json。"""
    for f in sorted(glob.glob(d + '/data/flow/W*.json')):
        for r in load(f)['results']:
            m = keep.get(r['id'])
            if m is None:
                bad.append('%s 里的 %s 不在留下的条目里' % (os.path.basename(f), r['id']))
                continue
            m['flow'] = {k: r.get(k) or v for k, v in (('steps', []), ('missing', []), ('outside', ''))}
            for k in ('slot', 'check'):
                if r.get(k):
                    m['cite'][k] = r[k]


def flow_part(m, root):
    """「框架固定的流程」一节：总述一句，再按环节逐段贴源码。返回正文和（引用, 第几步）的对照。"""
    w = m['flow']
    o, seen, n, last = ['\n%s\n' % m['fixed']], [], 0, None
    if w['outside']:
        o.append('\n**不在这个框架里的部分**：%s\n' % w['outside'])
    if w['steps']:
        o.append('\n下面按运行时的先后一步一步看。\n')
    for st in w['steps']:
        if st['ring'] != last:
            n, last = n + 1, st['ring']
            o.append('\n### %d. %s\n' % (n, last))
        o.append('\n%s\n\n%s' % (st['say'], excerpt(root, st['cite'])))
        seen.append((st['cite'], n))
    if w['missing']:
        o.append('\n### 这个实例没有的环节\n\n' + ''.join('- **%s**：%s\n' % (x['ring'], x['why']) for x in w['missing']))
    return ''.join(o), seen


def case_page(m, x, s, vt, root, ex, row, here):
    """一条实例一张卡：说明、逐字源码、归类依据、位置。"""
    c = m.get('cite') or {}
    o = ['# %s\n' % m['name'],
         '\n[← %s %s](../README.md) · [%s](../%s.md) · 实例 `%s` · **%s**\n' % (x, s['name'], vt, m['variant'], m['id'], m['fit']),
         '\n> 由 `tools/arch_build.py` 生成，不要手改。代码块逐字取自固定版本的源码，出处在每块上方，点开是 GitHub 上的原文件。\n',
         '\n**解决什么**：%s\n' % m['what']]
    if row:
        o.append('\n**属于哪种写法**：%s。%s\n' % (row['name'], row.get('when') or ''))
    if m.get('gap'):
        o.append('\n**和标准写法差在哪**：%s\n' % m['gap'])
    seen = []
    for k, t, none in (('fixed', '框架固定的流程', ''), ('slot', '你填什么', ''),
                       ('check', '写错了谁来拦', '这一条没有可以引用的拦截代码：只靠编译器检查签名，或者只是约定。')):
        if k == 'fixed' and m.get('flow'):
            body, seen = flow_part(m, root)
            o.append('\n## %s\n%s' % (t, body))
            continue
        o.append('\n## %s\n\n%s\n' % (t, m[k]))
        at = [n for q, n in seen if c.get(k) and q[0] == c[k][0] and q[1] <= c[k][1] and c[k][2] <= q[2]]
        if at:
            o.append('\n代码已经在上面第 %d 步里，第 %d 到 %d 行。\n' % (at[0], c[k][1], c[k][2]))
        elif c.get(k):
            o.append('\n' + excerpt(root, c[k]))
        elif none:
            o.append('\n%s\n' % none)
    o.append('\n## 要照着写\n\n')
    pages = [row['page']] if row and row.get('page') else []
    pages += [os.path.basename(f) for f in ex if os.path.basename(f) not in pages]
    if m['fit'] != '贴合':
        o.append('这条是「部分」：能说明缺一样会怎样，不要当标准写法照抄。')
    fb = row.get('fallback') if row and not row.get('page') else ''
    if fb:
        # 这一行是借页或指规格卡的：指到那一页，不要指到同一变体下别的写法的例子页
        t = esc(open(os.path.join(ROOT, fb), encoding='utf-8').readline().lstrip('# ').strip())
        who = borrowed(fb)
        o.append(('这种写法在这个框架里没有单独的例子页，照 %s[%s](../../../../%s) 的「照着写」一节写。\n' % (
            '自己写的例子页 ' if who == 'own' else '%s 那一批的 ' % who, t, fb)) if who else
            '这种写法没有例子页，照规格卡 [%s](../../../../%s) 写。\n' % (t, fb))
    else:
        o.append('写业务代码看例子页的「照着写」一节：%s。\n' % ('、'.join(
            '[%s](../%s)' % (esc(open(os.path.join(here, f), encoding='utf-8').readline().lstrip('# ').strip()), f)
            for f in pages[:3]) if pages else '这个变体还没有例子页，回到 [选型页](../README.md)'))
    o.append('\n## 归类依据\n\n')
    if m.get('audit'):
        o.append('%s\n' % m['audit'])
    if m.get('moved_from'):
        o.append('\n%s从 %s 改到现在的归类。\n' % (m.get('moved_when') or '第二遍复核时', m['moved_from']))
    if m.get('origin'):
        o.append('\n这条是第二遍复核（%s）补进来的。\n' % m['origin'])
    for n in m.get('notes') or []:
        o.append('\n- %s\n' % n)
    if m['also']:
        o.append('\n同一段代码换个角度也体现：%s。\n' % '、'.join(
            '%s%s' % (a, '（%s）' % m['also_why'][a] if a in m.get('also_why', {}) else '') for a in m['also']))
    o.append('\n## 位置\n\n' + full(m))
    if m.get('merged'):
        o.append('\n并入本条的清点编号：%s。\n' % '、'.join('`%s`' % i for i in m['merged']))
    return ''.join(o)


def borrowed(fb):
    """fallback 指向 archs/ 里别的框架的例子页时，返回那个框架的目录名；指向规格卡时返回空。"""
    return fb.split('/')[1] if fb and fb.startswith('archs/') else ''


def picks(d, x, keep, bad):
    """读 data/pick/ 里这个构形的选型行，核对后返回 (ask, rows, go)。没有就按变体各给一行。"""
    s, k = SHAPES[x], 'x%d' % int(x[1:])
    ms = {i: m for i, m in keep.items() if m['shape'] == x}
    vs = [v['id'] for v in s['variants']]
    docs = [load(f) for f in sorted(glob.glob('%s/data/pick/%s*.json' % (d, k))) if re.match(r'x\d+([.-].*)?\.json$', os.path.basename(f)) and os.path.basename(f).split('.')[0].split('-')[0] == k]
    rows, go, ask, used = [], [], '', {}
    for doc in docs:
        ask = ask or doc.get('ask', '')
        go += doc.get('go', [])
        rows += doc.get('rows', [])
    for r in rows:
        v = r.get('variant', '')
        if v and v != 'NEW' and v not in vs:
            bad.append('%s 选型行「%s」的变体 %s 不属于这个构形' % (x, r.get('name'), v))
        for f in ('name', 'signal', 'when'):
            if not r.get(f):
                bad.append('%s 选型行「%s」缺 %s' % (x, r.get('name'), f))
        if r.get('page'):
            if not os.path.isfile('%s/%s/%s' % (d, k, r['page'])):
                bad.append('%s 选型行「%s」的例子页不存在：%s' % (x, r['name'], r['page']))
        elif not r.get('fallback') or not os.path.isfile(os.path.join(ROOT, r['fallback'])):
            bad.append('%s 选型行「%s」没有例子页，要写 fallback（从仓库根算起的规格卡路径，如 shapes/S13-optimistic-retry.md）' % (x, r.get('name')))
        if not v and not r.get('page'):
            bad.append('%s 选型行「%s」是不搭框架的写法，必须有例子页' % (x, r.get('name')))
        for i in r.get('ids') or []:
            if i not in ms:
                bad.append('%s 选型行「%s」里的 %s 不在这个构形留下的条目里' % (x, r['name'], i))
            elif v and ms[i]['variant'] != v:
                bad.append('%s 选型行「%s」里的 %s 变体是 %s' % (x, r['name'], i, ms[i]['variant']))
            elif i in used:
                bad.append('%s：%s 同时出现在「%s」和「%s」' % (x, i, used[i]['name'], r['name']))
            else:
                used[i] = r
    for g in go:
        if not os.path.isfile('%s/%s' % (d, g.get('to', ''))):
            bad.append('%s 的 go 指向不存在的页：%s' % (x, g.get('to')))
    for v in vs + ['NEW']:
        left = [i for i, m in ms.items() if m['variant'] == v and i not in used]
        rest = [r for r in rows if r.get('variant') == v and r.get('rest')]
        if docs and len(rest) > 1:
            bad.append('%s/%s 有多行写了 rest' % (x, v))
        if rest:
            for i in left:
                used[i] = rest[0]
        elif docs and left:
            bad.append('%s/%s 还有 %d 条没归到任何写法：%s' % (x, v, len(left), ' '.join(sorted(left)[:8])))
        if docs and v != 'NEW' and not any(r.get('variant') == v for r in rows):
            bad.append('%s 没有 %s 的选型行（没有实例也要有一行，写明照哪张规格卡）' % (x, v))
    if not docs:
        for v in vs + ['NEW']:
            g = [i for i, m in ms.items() if m['variant'] == v]
            if v == 'NEW' and not g:
                continue
            r = {'variant': v, 'name': '规格卡以外的新写法' if v == 'NEW' else '%s %s' % (v, card(v)[0]), 'auto': True,
                 'signal': next((p['pick'] for p in s['variants'] if p['id'] == v), '构形对得上，但没有合适的变体'), 'when': '', 'not': ''}
            ex = sorted(glob.glob('%s/%s/%s-*.md' % (d, k, v)))
            r['page'] = os.path.basename(ex[0]) if ex else None
            rows.append(r)
            for i in g:
                used[i] = r
    return ask, rows, go, used


def anchor_id(name):
    return re.sub(r'[^\w\u4e00-\u9fff-]+', '', name.replace(' ', '-')).lower()


def pages(d, x, keep, refs, src, bad):
    """返回 {文件名: 内容}：README.md 选型页，S01.md 这类是变体页，cases/编号.md 是实例卡。"""
    s, k = SHAPES[x], 'x%d' % int(x[1:])
    ms = [m for m in keep.values() if m['shape'] == x]
    note = '\n> 由 `tools/arch_build.py` 生成，不要手改。源码 `%s`。\n' % src['ref']
    ask, rows, go, used = picks(d, x, keep, bad)
    title = lambda f: esc(open('%s/%s/%s' % (d, k, f), encoding='utf-8').readline().lstrip('# ').strip())
    n = sum(m['fit'] == '贴合' for m in ms)
    o = ['# %s %s：在 %s 里怎么写\n' % (x, s['name'], src['name']),
         '\n[← 总览](../README.md) · [构形说明](../../../shapes/%s-%s.md)\n' % (x, s['slug']), note,
         '\n**回答的问题**：%s\n' % s['question'],
         '\n**一句话**：%s\n' % s['one']]
    if ask:
        o.append('\n**选之前先问自己**：%s\n' % ask)
    files = {}
    o.append('\n## 选写法\n\n对上「需求里出现什么」那一列，就打开那一行的例子页，照它最后一节「照着写」写。\n\n| 写法 | 需求里出现什么 | 别用的时候 | 照着写 | 这个框架里的实例 |\n|---|---|---|---|---|\n')
    for r in rows:
        v = r.get('variant', '')
        g = [m for m in ms if used.get(m['id']) is r]
        if not v:
            kind = '不搭框架'
            inst = '[%d 处](%s.md#%s)' % (len(g), g[0]['variant'], anchor_id(r['name'])) if g else '—'
        else:
            kind = '%s 下的新写法，规格卡里还没有' % x if v == 'NEW' else ('' if r['name'].startswith(v) else '属于 %s %s' % (v, card(v)[0]))
            inst = '[%d 处](%s.md#%s)' % (len(g), v, anchor_id(r['name'])) if g else '没有'
        page = '[%s](%s)' % (title(r['page']), r['page']) if r.get('page') else (
            ('%s，照 [%s](../../../%s) 写' % ('这里的写法和那边一样' if g else '这个框架里没有实例','自己写的例子页' if borrowed(r['fallback']) == 'own' else borrowed(r['fallback']) + ' 的例子页', r['fallback']) if borrowed(r.get('fallback'))
             else '这个框架里没有可照的例子，照 [规格卡](../../../%s) 写' % r['fallback']) if r.get('fallback') else '—')
        more = [p for p in r.get('more') or [] if os.path.isfile('%s/%s/%s' % (d, k, p))]
        page += ''.join('<br>另见 [%s](%s)' % (title(p), p) for p in more)
        o.append('| **%s**%s | %s%s | %s | %s | %s |\n' % (esc(r['name']), '<br>' + kind if kind else '', esc(r['signal']),
                 '<br>%s' % esc(r['when']) if r.get('when') and not r.get('auto') else '', esc(r.get('not') or '—'), page, inst))
    if go:
        o.append('\n## 需求里还带着别的事\n\n')
        o += ['- %s → [%s](../%s)\n' % (esc(g['if']), esc(open('%s/%s' % (d, g['to']), encoding='utf-8').readline().lstrip('# ').strip()), g['to']) for g in go]
    o.append('\n## 别和这些混\n\n' + ''.join('- %s\n' % c for c in s.get('confuse', [])))
    o.append('\n## 证据：这个框架里的全部实例\n\n共 %d 处，%d 处贴合。「贴合」是固定流程、扩展点、检查三样都对得上；「部分」是缺一样，或者写法不同。每条实例有一张卡，带逐字源码。\n\n' % (len(ms), n))
    if not ms:
        o.append('这个框架的源码里没有找到。搜了什么、最像的是哪几处，见 [没找到的](../report.md#没找到的)。\n')
    for v in [v['id'] for v in s['variants']] + ['NEW']:
        g = sorted([m for m in ms if m['variant'] == v], key=lambda m: m['id'])
        if not g:
            if v != 'NEW':
                o.append('- %s %s：没有\n' % (v, card(v)[0]))
            continue
        t, c = card(v) if v != 'NEW' else ('规格卡以外的新写法', '')
        vt = t if v == 'NEW' else '%s %s' % (v, t)
        o.append('- [%s](%s.md)：贴合 %d，部分 %d\n' % (vt, v, sum(m['fit'] == '贴合' for m in g), sum(m['fit'] != '贴合' for m in g)))
        ex = sorted(glob.glob('%s/%s/%s-*.md' % (d, k, v)))
        q = ['# %s：%s 里的全部实例\n' % (vt, src['name']),
             '\n[← %s %s](README.md)%s\n' % (x, s['name'], ' · [规格卡](../../../%s)' % c if c else ''), note,
             '\n共 %d 处。点实例名看它的卡片：说明、逐字源码、归类依据。要写代码，看每种写法下面列的例子页。\n' % len(g)]
        for r in [r for r in rows if r.get('variant') in (v, '')]:
            gg = [m for m in g if used.get(m['id']) is r]
            if not gg:
                continue
            q.append('\n## %s\n\n' % r['name'])
            if not r.get('auto'):
                q.append('%s%s\n\n' % (r['signal'], ' 别用的时候：%s' % r['not'] if r.get('not') else ''))
            ps = ([r['page']] if r.get('page') else []) + [p for p in r.get('more') or []]
            if r.get('auto'):
                ps = [os.path.basename(f) for f in ex]
            if ps:
                q.append('照着写：%s\n\n' % '、'.join('[%s](%s)' % (title(p), p) for p in ps))
            for fit in ('贴合', '部分'):
                h = [m for m in gg if m['fit'] == fit]
                if not h:
                    continue
                q.append('**%s（%d）**\n\n| 实例 | 解决什么 | %s |\n|---|---|---|\n' % (fit, len(h), '写错了谁来拦' if fit == '贴合' else '和标准写法差在哪'))
                q += ['| [%s](cases/%s.md) `%s` | %s | %s |\n' % (esc(m['name']), m['id'], m['id'], esc(m['what']),
                      esc(m['check'] if fit == '贴合' else m['gap'])) for m in h]
                q.append('\n')
        files[v + '.md'] = ''.join(q)
        for m in g:
            files['cases/%s.md' % m['id']] = case_page(m, x, s, vt, src['root'], ex, None if used.get(m['id'], {'auto': 1}).get('auto') else used[m['id']], '%s/%s' % (d, k))
    al = [m for m in keep.values() if any(a.split('/')[0] == x for a in m['also'])]
    if al:
        o.append('\n## 主要归在别处，但也用到它\n\n')
        o += ['- [%s](../x%d/cases/%s.md) `%s` → %s\n' % (esc(m['name']), int(m['shape'][1:]), m['id'], m['id'], tag(m))
              if m['shape'] != 'OUT' else '- %s `%s` → [对不上的](../out.md)\n' % (esc(m['name']), m['id'])
              for m in sorted(al, key=lambda m: m['id'])]
    files['README.md'] = ''.join(o)
    return files


def route(d, keep, bad):
    """总览里的路由表（第一级）：每个构形一行，指到它的选型页；选型页是第二级，写着每种写法的需求说法和例子页。
    说法来自选型行文件里的 say，写法的名字来自各选型行。"""
    o = ['| 需求里在说什么 | 打开哪一页 | 那一页里有哪些写法 |\n|---|---|---|\n']
    for x, s in SHAPES.items():
        k = 'x%d' % int(x[1:])
        _, rows, _, _ = picks(d, x, keep, [])
        fs = [load(f) for f in sorted(glob.glob('%s/data/pick/%s*.json' % (d, k)))
              if re.match(r'%s([.-].*)?\.json$' % k, os.path.basename(f))]
        say = ''.join(f.get('say', '') for f in fs)
        if fs and not say:
            bad.append('%s 的选型行文件里没有 say（路由表第一级要用的需求说法）' % x)
        o.append('| %s | [%s %s](%s/README.md) | %s |\n' % (
            esc(say or s['question']), x, s['name'], k, '；'.join(esc(re.sub(r'^S\d\d ', '', r['name'])) for r in rows)))
    return ''.join(o)


def out_page(keep, refs, src):
    ms = sorted((m for m in keep.values() if m['shape'] == 'OUT'), key=lambda m: m['id'])
    o = ['# 对不上任何构形的机制\n\n[← 总览](README.md)\n\n> 由 `tools/arch_build.py` 生成，不要手改。源码 `%s`。\n' % src['ref'],
         '\n共 %d 处。多数是写死的规则或单个协定，不必勉强套构形；反复出现的主题列在前面，等更多框架的证据再决定要不要立新构形。\n' % len(ms)]
    rs = [r for r in refs if r['shape'] == 'OUT']
    o.append('\n## 反复出现的主题\n\n| 主题 | 怎么认 | 证据 |\n|---|---|---|\n')
    o += ['| **%s** | %s | %s |\n' % (esc(r['name']), esc(r['rule']), '、'.join('`%s`' % i for i in r['ids'])) for r in rs]
    o.append('\n## 清单\n\n| 机制 | 解决什么 | 为什么对不上 | 位置 |\n|---|---|---|---|\n')
    o += ['| **%s** `%s` | %s | %s | %s |\n' % (esc(m['name']), m['id'], esc(m['what']), esc(m['gap']), where(m)) for m in ms]
    o.append('\n## 完整位置\n')
    o += ['\n- `%s` %s\n%s' % (m['id'], esc(m['name']), full(m)) for m in ms]
    return ''.join(o)


def matrix(d, keep):
    c = Counter((m['shape'], m['variant'], m['fit']) for m in keep.values())
    o = ['| 构形 | 变体 | 贴合 | 部分 | 例子页 |\n|---|---|---:|---:|---|\n']
    for x, s in SHAPES.items():
        k = 'x%d' % int(x[1:])
        for n, v in enumerate([v['id'] for v in s['variants']] + ['NEW']):
            a, b = c[x, v, '贴合'], c[x, v, '部分']
            if v == 'NEW' and not a + b:
                continue
            ex = sorted(glob.glob('%s/%s/%s-*.md' % (d, k, v)))
            o.append('| %s | %s | %s | %s | %s |\n' % (
                '[%s %s](%s/README.md)' % (x, s['name'], k) if not n else '',
                '规格卡以外的新写法' if v == 'NEW' else '%s %s' % (v, card(v)[0]), a or '—', b or '—',
                '、'.join('[%s](%s/%s)' % (os.path.basename(f)[len(v) + 1:-3], k, os.path.basename(f)) for f in ex)))
    t = Counter(m['fit'] for m in keep.values())
    o.append('| **合计** | | **%d** | **%d** | |\n' % (t['贴合'], t['部分']))
    return ''.join(o) + '\n另有 [%d 处对不上任何构形](out.md)。\n' % sum(m['shape'] == 'OUT' for m in keep.values())


def split(d, keep):
    """选型行落实的细分：每个变体分成了哪几种写法，各有多少实例。"""
    o = ['| 构形 | 变体 | 写法 | 实例 | 例子页 |\n|---|---|---|---:|---|\n']
    for x, s in SHAPES.items():
        k = 'x%d' % int(x[1:])
        _, rows, _, used = picks(d, x, keep, [])
        first = True
        for r in rows:
            if r.get('auto'):
                continue
            v = r.get('variant', '')
            n = sum(1 for u in used.values() if u is r)
            page = '[%s](%s)' % (os.path.basename(r['page'])[:-3], os.path.normpath('%s/%s' % (k, r['page']))) if r.get('page') else (
                '%s [%s 的例子页](../%s)' % ('写法一样，用' if n else '没有，借', borrowed(r['fallback']), r['fallback'][len('archs/'):]) if borrowed(r.get('fallback')) else '没有，照规格卡')
            o.append('| %s | %s | %s | %s | %s |\n' % ('[%s %s](%s/README.md)' % (x, s['name'], k) if first else '',
                     {'': '不搭框架', 'NEW': '**新写法**'}.get(v, v), esc(r['name']), n or '—', page))
            first = False
    return ''.join(o)


def empty(d):
    """没有实例的变体：第二遍找漏时的专项结论（搜了什么、最像的是哪处、差哪样）。"""
    o = []
    for f in sorted(glob.glob(d + '/data/audit/M*.json')):
        for v, why in (load(f).get('empty') or {}).items():
            x = next(x for x, s in SHAPES.items() if v in [t['id'] for t in s['variants']])
            o.append('- **%s %s**（[%s %s](x%d/README.md)）：%s\n' % (v, card(v)[0], x, SHAPES[x]['name'], int(x[1:]), why))
    return ''.join(o)


def main(argv):
    global WEB
    d = os.path.join(ROOT, 'archs', argv[0])
    meta = load(d + '/data/zones.json')
    s = meta['source']
    WEB = '%s/blob/%s' % (s['url'], s['commit']) if s.get('url') else ''
    REPOS.update({k: '%s/blob/%s' % (r['url'], r['commit']) for k, r in (s.get('repos') or {}).items()})
    ref = '%s @ %s' % (s.get('version', s.get('tag', '')), s['commit'][:12]) if s.get('commit') else \
        '%s（%d 个仓库，各自的提交号见 data/zones.json）' % (s.get('version', s.get('tag', '')), len(REPOS))
    src = {'name': s.get('name', argv[0]), 'ref': ref, 'root': os.path.normpath(os.path.join(ROOT, s['dir']))}
    keep, gone, into, refs, bad = fold(d)
    flows(d, keep, bad)
    for m in keep.values():
        tidy(m, src['root'])
    if '--check' in argv:
        only = [a.upper() for a in argv[1:] if a.upper() in SHAPES]
        for x in only or SHAPES:
            pages(d, x, keep, refs, src, bad)
    else:
        json.dump({'items': sorted(keep.values(), key=lambda m: m['id']), 'dropped': gone, 'merged': into},
                  open(d + '/data/final.json', 'w', encoding='utf-8'), ensure_ascii=False, indent=1)
        for x in SHAPES:
            k = '%s/x%d' % (d, int(x[1:]))
            os.makedirs(k + '/cases', exist_ok=True)
            new = pages(d, x, keep, refs, src, bad)
            for f in glob.glob(k + '/*.md'):
                if '-' not in os.path.basename(f) and os.path.basename(f) not in new:
                    os.remove(f)
            for f in glob.glob(k + '/cases/*.md'):
                if 'cases/' + os.path.basename(f) not in new:
                    os.remove(f)
            for f, text in new.items():
                open('%s/%s' % (k, f), 'w', encoding='utf-8').write(text)
            if not os.listdir(k + '/cases'):
                os.rmdir(k + '/cases')
        open(d + '/out.md', 'w', encoding='utf-8').write(out_page(keep, refs, src))
        gens = {'matrix': lambda: matrix(d, keep), 'route': lambda: route(d, keep, bad), 'empty': lambda: empty(d), 'split': lambda: split(d, keep)}
        for p in (d + '/README.md', d + '/report.md'):
            if os.path.exists(p):
                t = open(p, encoding='utf-8').read()
                for g, fn in gens.items():
                    t = re.sub(r'(<!-- gen:%s -->\n).*?(<!-- /gen -->)' % g, lambda m: m.group(1) + '\n' + fn() + '\n' + m.group(2), t, flags=re.S)
                open(p, 'w', encoding='utf-8').write(t)
    for b in bad:
        print('! ' + b)
    print('留下 %d，合并 %d，删除 %d，%d 处问题' % (len(keep), len(into), len(gone), len(bad)))
    sys.exit(1 if bad else 0)


if __name__ == '__main__':
    main(sys.argv[1:])
