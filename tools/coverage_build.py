#!/usr/bin/env python3
"""coverage_build.py — 从 shapes/coverage/data/ 生成覆盖分析的表格，并核对页面上的数字。

覆盖分析（shapes/coverage/）拿 PostgreSQL 和 Kubernetes 的源码检验当时的 14 个构形够不够用。
原始结果都在 shapes/coverage/data/ 里：每条机制的名字、源码位置、两位归类者各自的判定、
有分歧时裁决者的判定。本脚本不保存任何统计数字，页面上的表每次都从这些原始结果重新算。
构形和候选的名字取自 data/catalog-at-study.json，那是做分析那天（2026-12-16）目录的快照；
目录后来新增的构形不影响这里的任何一张表。

  1. shapes/coverage/postgresql.md、kubernetes.md   整页生成：每个分区一张机制清单。
  2. shapes/coverage/README.md                       只重写 <!-- gen:NAME:begin --> … <!-- gen:NAME:end -->
                                                     之间的表，其余文字是手写的，不动。

用法（在仓库根目录）:
  python3 -I tools/coverage_build.py            重写上面这些内容
  python3 -I tools/coverage_build.py --check    只核对页面和数据是否一致，不写文件；不一致时退出码为 1
  python3 -I tools/coverage_build.py --anchors --pg <PostgreSQL 源码根> --k8s <Kubernetes 源码根>
                                                逐个核对源码位置：登记的那一行（前后 3 行内）有没有登记的标识符。
                                                源码要检出到 data/sources.json 里写的版本。只读文件，不执行源码树里的任何东西。

最终判定的规则（final_of）：两位归类者标签相同就用它；不同就用裁决者的。
「贴合」要求两位都写贴合（裁决的条目看裁决者）。标签为 NA 的条目不是构形层面的东西，不计入分母。

第二轮（2026-12-25）：目录增补到 17 个构形以后，同样的 1,204 条由另外两位归类者重新归了一遍。
原始判定在 data/r2/ 里，目录快照是 data/r2/catalog-at-study.json；第一轮的数据和表一个字都不动，
第二轮的表是 README 里名字以 r2- 开头的那几个 gen 块，两张机制清单各多两列。

第三轮（2026-12-27）：目录又加了 9 个变体（S44 到 S52）以后，没有整份重归，只在第二轮的判定上补一步：
两位筛查者各自把 1,204 条看一遍，点出可能是新变体实例的条目；点到的交两位复核者对照第二轮的归类，
决定改不改挂；两位结论不同的交裁决者。没有改挂的条目沿用第二轮的判定（final3）。
改挂的条目另有一位抽查者回到源码核对复核者的理由（audit）。
原始判定在 data/r3/ 里，目录快照是 data/r3/catalog-at-study.json；表是 README 里名字以 r3- 开头的
gen 块，两张机制清单各多一列。前两轮的数据和表不动。
"""
import json
import os
import re
import sys
from collections import Counter

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
COV = os.path.join(ROOT, 'shapes', 'coverage')
DATA = os.path.join(COV, 'data')
R2 = os.path.join(DATA, 'r2')
R3 = os.path.join(DATA, 'r3')
SYS = [('PG', 'PostgreSQL', 'postgresql'), ('K8s', 'Kubernetes', 'kubernetes')]
VERDICTS = ['属实', '基本属实', '不属实']


def read(p):
    with open(p, encoding='utf-8') as f:
        return f.read()


def load():
    d = {'items': []}
    for key, _, slug in SYS:
        for it in json.loads(read(os.path.join(DATA, slug + '.json'))):
            it['sys'] = key
            it['final'] = final_of(it)
            d['items'].append(it)
    for nm in ('zones', 'recall', 'themes', 'sources'):
        d[nm] = json.loads(read(os.path.join(DATA, nm + '.json')))
    # 目录用的是做分析那天的快照，不读现在的 shapes/catalog.json：
    # 归类者当时手里只有那 14 个构形和那份候选名单，目录后来新增的构形不该出现在这些表里。
    cat = json.loads(read(os.path.join(DATA, 'catalog-at-study.json')))
    d['shapes'] = [(x['id'], x['name'], x['slug'], x['variants']) for x in cat['shapes']]
    d['variants'] = cat['variants']
    d['cands'] = cat['candidates']
    load_r2(d)
    load_r3(d)
    return d


def load_r2(d):
    """第二轮：每条机制挂上 r2（两位归类者和裁决者的原始判定）和 f2（最终判定）。"""
    cat = json.loads(read(os.path.join(R2, 'catalog-at-study.json')))
    d['r2'] = {'shapes': [(x['id'], x['name'], x['slug'], x['variants']) for x in cat['shapes']],
               'variants': cat['variants'], 'cands': cat['candidates'], 'date': cat['date'],
               'promoted': sorted(cat['promoted_candidates']), 'new_shapes': cat['new_shapes'],
               'new_variants': cat['new_variants'], 'named': cat['named_in_cards']}
    legal = {sid: set(vs) for sid, _, _, vs in d['r2']['shapes']}
    byid = {it['id']: it for it in d['items']}
    for _, _, slug in SYS:
        for x in json.loads(read(os.path.join(R2, slug + '.json'))):
            if x['id'] not in byid or 'r2' in byid[x['id']]:
                raise SystemExit('data/r2/%s.json: %s 不在第一轮的清单里，或者出现了两次' % (slug, x['id']))
            for who in ('a', 'b', 'c'):
                v = x.get(who)
                if v and not (v['label'] in ('NEW', 'NA') or v['label'] in cat['candidates'] or
                              (v['label'] in legal and v['variant'] in legal[v['label']] | {'new'})):
                    raise SystemExit('data/r2/%s.json: %s 的 %s 判定不在第二轮的目录里' % (slug, x['id'], who))
            byid[x['id']]['r2'] = x
            byid[x['id']]['f2'] = final_of(x)
    miss = [it['id'] for it in d['items'] if 'r2' not in it]
    if miss:
        raise SystemExit('data/r2/ 里缺 %d 条，例如 %s' % (len(miss), miss[0]))


def load_r3(d):
    """第三轮：每条机制挂上 r3（两位筛查者 a、b；点到的还有两位复核者 ra、rb，结论不同的有裁决 c）和 f3（最终判定）。"""
    cat = json.loads(read(os.path.join(R3, 'catalog-at-study.json')))
    newv = cat['new_variants']
    d['r3'] = {'shapes': [(x['id'], x['name'], x['slug'], x['variants']) for x in cat['shapes']],
               'variants': cat['variants'], 'date': cat['date'], 'new_variants': newv,
               'owner': {v: x['id'] for x in cat['shapes'] for v in x['variants']},
               'gaps': cat['gaps_named_in_round1'], 'named': cat['named_in_cards']}
    byid = {it['id']: it for it in d['items']}
    for _, _, slug in SYS:
        for x in json.loads(read(os.path.join(R3, slug + '.json'))):
            i = x['id']
            if i not in byid or 'r3' in byid[i]:
                raise SystemExit('data/r3/%s.json: %s 不在清单里，或者出现了两次' % (slug, i))
            if any(x[w]['hit'] not in newv + [''] for w in 'ab'):
                raise SystemExit('data/r3/%s.json: %s 的筛查结果不是新变体之一' % (slug, i))
            hit = bool(x['a']['hit'] or x['b']['hit'])
            if hit != ('ra' in x and 'rb' in x):
                raise SystemExit('data/r3/%s.json: %s 被点到的条目要有两位复核者的结论，没点到的不该有' % (slug, i))
            if hit:
                if any(x[w]['move'] not in newv + [''] for w in ('ra', 'rb')):
                    raise SystemExit('data/r3/%s.json: %s 的复核结论不是新变体之一' % (slug, i))
                if (x['ra']['move'] != x['rb']['move']) != bool(x.get('c')):
                    raise SystemExit('data/r3/%s.json: %s 两位复核者结论不同才该有裁决' % (slug, i))
                if x.get('c') and x['c']['move'] not in newv + ['']:
                    raise SystemExit('data/r3/%s.json: %s 的裁决不是新变体之一' % (slug, i))
            byid[i]['r3'] = x
            byid[i]['f3'] = final3(d, byid[i])
            if byid[i]['f3']['moved'] != ('audit' in x) or ('audit' in x and x['audit']['verdict'] not in VERDICTS):
                raise SystemExit('data/r3/%s.json: %s 改挂的条目都要有抽查结论（属实、基本属实、不属实），没改的不该有' % (slug, i))
    miss = [it['id'] for it in d['items'] if 'r3' not in it]
    if miss:
        raise SystemExit('data/r3/ 里缺 %d 条，例如 %s' % (len(miss), miss[0]))


def final3(d, it):
    """第三轮的最终判定：两位复核者都改挂到同一个新变体就改，结论不同听裁决；不改的沿用第二轮。
    改挂条目的「贴合」：两位复核者都写贴合才算（裁决的条目看裁决者）。"""
    r = it['r3']
    keep = dict(it['f2'], moved=False)
    if 'ra' not in r:
        return keep
    ra, rb = r['ra'], r['rb']
    if ra['move'] == rb['move']:
        mv, by = ra['move'], '一致'
        fit = '贴合' if ra['fit'] == '贴合' and rb['fit'] == '贴合' else '勉强'
        one = (ra['fit'] == '贴合') != (rb['fit'] == '贴合')
    else:
        mv, by, fit, one = r['c']['move'], '裁决', r['c']['fit'], False
    if not mv:
        return keep
    return {'label': d['r3']['owner'][mv], 'variant': mv, 'fit': fit, 'by': by, 'one_fit': one, 'moved': True}


def final_of(it):
    a, b, c = it['a'], it['b'], it.get('c')
    if a['label'] == b['label']:
        lab = a['label']
        fit = ''
        if lab[0] in 'XC':
            fit = '贴合' if a['fit'] == '贴合' and b['fit'] == '贴合' else '勉强'
        return {'label': lab, 'variant': a['variant'] if a['variant'] == b['variant'] else 'mixed',
                'fit': fit, 'by': '一致', 'one_fit': (a['fit'] == '贴合') != (b['fit'] == '贴合')}
    if not c:
        raise SystemExit('%s: 两位归类者标签不同，却没有裁决' % it['id'])
    return {'label': c['label'], 'variant': c['variant'], 'fit': c['fit'] if c['label'][0] in 'XC' else '',
            'by': '裁决', 'one_fit': False}


def coarse(lab):
    return lab[0] if lab[0] in 'XC' else lab


def kappa(pairs):
    n = len(pairs)
    po = sum(1 for a, b in pairs if a == b) / n
    ca, cb = Counter(a for a, _ in pairs), Counter(b for _, b in pairs)
    pe = sum(ca[k] * cb.get(k, 0) for k in ca) / (n * n)
    return po, (po - pe) / (1 - pe)


def pct(a, b):
    return '%.1f%%' % (100.0 * a / b) if b else '—'


def n_pct(a, b):
    return '%d（%s）' % (a, pct(a, b))


def tbl(head, rows, align=None):
    out = ['| ' + ' | '.join(head) + ' |',
           '|' + '|'.join((align[i] if align else '---') for i in range(len(head))) + '|']
    out += ['| ' + ' | '.join(str(c) for c in r) + ' |' for r in rows]
    return '\n'.join(out)


def is_x(it):
    return it['final']['label'].startswith('X')


def counted(items):
    return [it for it in items if it['final']['label'] != 'NA']


def three(items, pred):
    """按 PostgreSQL、Kubernetes、合计 三列数 pred 为真的条数。"""
    return [sum(1 for it in items if it['sys'] == k and pred(it)) for k, _, _ in SYS] + \
           [sum(1 for it in items if pred(it))]


# ---------------------------------------------------------------- README 里的各张表

def g_headline(d):
    items = d['items']
    base = three(items, lambda it: it['final']['label'] != 'NA')

    def row(name, pred, of_base=True):
        v = three(items, pred)
        return [name] + [n_pct(v[i], base[i]) if of_base else str(v[i]) for i in range(3)]
    rows = [
        row('清点到的机制', lambda it: True, False),
        row('不是构形层面的东西（单个算法、数据结构、基础原语），不计入', lambda it: it['final']['label'] == 'NA', False),
        ['**计入的机制**'] + ['**%d**' % x for x in base],
        row('归进 14 个构形之一（宽口径）', is_x),
        row('　其中：两位归类者不经裁决就判成同一个构形', lambda it: is_x(it) and it['final']['by'] == '一致'),
        row('　其中：指得出是哪个已有变体', lambda it: is_x(it) and re.match(r'^[SP]\d+$', it['final']['variant'] or '')),
        row('　其中：至少一位归类者说「贴合」', lambda it: is_x(it) and (it['final']['fit'] == '贴合' or it['final']['one_fit'])),
        row('　其中：两位都说「贴合」（严口径）', lambda it: is_x(it) and it['final']['fit'] == '贴合'),
        row('归进 26 个候选之一', lambda it: it['final']['label'].startswith('C')),
        row('目录外（14 个构形和 26 个候选都不是）', lambda it: it['final']['label'] == 'NEW'),
    ]
    return tbl(['', 'PostgreSQL', 'Kubernetes', '合计'], rows, ['---', '---:', '---:', '---:'])


def g_by_shape(d):
    items = d['items']
    base = len(counted(items))
    rows = []
    for sid, name, slug, _ in d['shapes']:
        mine = [it for it in items if it['final']['label'] == sid]
        v = three(mine, lambda it: True)
        fit = sum(1 for it in mine if it['final']['fit'] == '贴合')
        newv = sum(1 for it in mine if 'new' in (it['a']['variant'], it['b']['variant'], (it.get('c') or {}).get('variant')))
        rows.append(['[%s %s](../%s-%s.md)' % (sid, name, sid, slug), v[0], v[1], v[2], pct(v[2], base),
                     n_pct(fit, v[2]), n_pct(newv, v[2])])
    x = [it for it in items if is_x(it)]
    v = three(x, lambda it: True)
    rows.append(['**合计**', v[0], v[1], v[2], pct(v[2], base),
                 n_pct(sum(1 for it in x if it['final']['fit'] == '贴合'), v[2]),
                 n_pct(sum(1 for it in x if 'new' in (it['a']['variant'], it['b']['variant'], (it.get('c') or {}).get('variant'))), v[2])])
    return tbl(['构形', 'PostgreSQL', 'Kubernetes', '合计', '占计入机制', '两位都说贴合', '有人认为要加新变体'],
               rows, ['---', '---:', '---:', '---:', '---:', '---:', '---:'])


def g_variants(d):
    items = [it for it in d['items'] if is_x(it)]
    hit = Counter(it['final']['variant'] for it in items)
    rows = []
    for sid, name, _, vs in d['shapes']:
        cells = ['%s %s %d' % (v, d['variants'][v], hit.get(v, 0)) for v in vs]
        mine = [it for it in items if it['final']['label'] == sid]
        other = sum(1 for it in mine if not re.match(r'^[SP]\d+$', it['final']['variant'] or ''))
        rows.append(['%s %s' % (sid, name), '；'.join(cells), other])
    zero = ['%s %s' % (v, d['variants'][v]) for _, _, _, vs in d['shapes'] for v in vs if not hit.get(v)]
    s = tbl(['构形', '各变体命中的条数', '没指到已有变体的条数'], rows, ['---', '---', '---:'])
    return s + '\n\n一条也没命中的变体：' + ('、'.join(zero) if zero else '无') + '。'


def g_candidates(d):
    items = d['items']
    labs = sorted({it['final']['label'] for it in items if it['final']['label'].startswith('C')})
    rows = []
    for lab in labs:
        v = three(items, lambda it, lab=lab: it['final']['label'] == lab)
        once = sum(1 for it in items if it['final']['label'] != lab and lab in (it['a']['label'], it['b']['label']))
        rows.append(['%s %s' % (lab, d['cands'].get(lab, '')), v[0], v[1], v[2], once])
    v = three(items, lambda it: it['final']['label'].startswith('C'))
    rows.append(['**合计**', v[0], v[1], v[2], ''])
    never = [c for c in sorted(d['cands']) if c not in labs]
    s = tbl(['候选', 'PostgreSQL', 'Kubernetes', '合计', '另有几条只有一位归类者这样判'], rows,
            ['---', '---:', '---:', '---:', '---:'])
    return s + '\n\n一条也没命中的候选：' + '、'.join(never) + '。'


def g_outside(d):
    items = [it for it in d['items'] if it['final']['label'] == 'NEW']
    rows = []
    for t in d['themes']:
        v = three(items, lambda it, t=t: it['theme']['final'] == t['id'])
        if v[2]:
            rows.append([t['id'], t['name'], v[0], v[1], v[2]])
    rows.sort(key=lambda r: (r[0] == 'T99', -r[4]))
    v = three(items, lambda it: True)
    rows.append(['', '**合计**', v[0], v[1], v[2]])
    pairs = [(it['theme']['a'], it['theme']['b']) for it in items]
    po, k = kappa(pairs)
    s = tbl(['代号', '主题', 'PostgreSQL', 'Kubernetes', '合计'], rows, ['---', '---', '---:', '---:', '---:'])
    return s + '\n\n两位编码者各自独立给主题，%d 条里 %d 条相同（%s，kappa %.3f），其余 %d 条由主 agent 定。' % (
        len(pairs), round(po * len(pairs)), pct(round(po * len(pairs)), len(pairs)), k, len(pairs) - round(po * len(pairs)))


def g_agreement(d):
    rows = []
    for key, name in [(k, n) for k, n, _ in SYS] + [(None, '合计')]:
        its = [it for it in d['items'] if key in (None, it['sys'])]
        fine = [(it['a']['label'], it['b']['label']) for it in its]
        po, k = kappa(fine)
        po2, k2 = kappa([(coarse(a), coarse(b)) for a, b in fine])
        adj = [it for it in its if it['final']['by'] == '裁决']
        pk = Counter(it['c'].get('picked') for it in adj)
        rows.append([name, len(its), '%.1f%%' % (po * 100), '%.3f' % k, '%.1f%%' % (po2 * 100), '%.3f' % k2,
                     len(adj), pk.get('1', 0), pk.get('2', 0), len(adj) - pk.get('1', 0) - pk.get('2', 0)])
    conf = Counter()
    for it in d['items']:
        a, b = it['a']['label'], it['b']['label']
        if a != b:
            conf[tuple(sorted((a, b)))] += 1
    top = '、'.join('%s 与 %s %d 条' % (x, y, c) for (x, y), c in conf.most_common(9))
    s = tbl(['', '条数', '细标签一致', 'kappa', '粗标签一致', 'kappa', '交裁决', '采纳第一位', '采纳第二位', '另给第三种'],
            rows, ['---'] + ['---:'] * 9)
    return s + '\n\n最常见的分歧：' + top + '。'


def g_audit(d):
    rows = []
    for key, name in (('candidate', '最终判成 C01、C05、C11、C14 的全部条目'), ('random', '其余条目里随机抽的')):
        its = [it for it in d['items'] if it.get('audit', {}).get('sample') == key]
        c = Counter(it['audit']['verdict'] for it in its)
        rows.append([name, len(its)] + [c.get(v, 0) for v in VERDICTS])
    its = [it for it in d['items'] if 'audit' in it]
    c = Counter(it['audit']['verdict'] for it in its)
    rows.append(['**合计**', len(its)] + [c.get(v, 0) for v in VERDICTS])
    return tbl(['抽查对象', '条数'] + VERDICTS, rows, ['---', '---:', '---:', '---:', '---:'])


def g_recall(d):
    title = {z['id']: z['title'] for z in d['zones']}
    n_orig = Counter(it['zone'] for it in d['items'])
    rows = []
    tot = Counter()
    for z in sorted({r['zone'] for r in d['recall']}, key=zone_key):
        c = Counter(r['kind'] for r in d['recall'] if r['zone'] == z)
        n = sum(c.values())
        tot.update(c)
        rows.append(['%s %s' % (z, title[z]), n_orig[z], n, c.get('same', 0), c.get('part', 0), c.get('none', 0)])
    n = sum(tot.values())
    rows.append(['**合计**', '', n, n_pct(tot.get('same', 0), n), n_pct(tot.get('part', 0), n), n_pct(tot.get('none', 0), n)])
    return tbl(['分区', '第一遍清点的条数', '另一位重新清点到的条数', '第一遍里有同一条', '第一遍里只有一部分', '第一遍里没有'],
               rows, ['---', '---:', '---:', '---:', '---:', '---:'])


def zone_key(z):
    m = re.match(r'([A-Z]+)(\d+)', z)
    return (0 if m.group(1) == 'PG' else 1, int(m.group(2)))


def g_zones(d):
    rows = []
    for z in d['zones']:
        its = [it for it in d['items'] if it['zone'] == z['id']]
        cn = counted(its)
        slug = [s for k, _, s in SYS if k == z['sys']][0]
        rows.append(['[%s](%s.md#%s) %s' % (z['id'], slug, z['id'].lower(), z['title']), len(its), len(its) - len(cn),
                     n_pct(sum(1 for it in cn if is_x(it)), len(cn)),
                     n_pct(sum(1 for it in cn if is_x(it) and it['final']['fit'] == '贴合'), len(cn)),
                     sum(1 for it in cn if it['final']['label'].startswith('C')),
                     sum(1 for it in cn if it['final']['label'] == 'NEW')])
    return tbl(['分区', '机制', '不计入', '归进 14 个构形', '两位都说贴合', '候选', '目录外'], rows,
               ['---', '---:', '---:', '---:', '---:', '---:', '---:'])


def g_whatif(d):
    items = d['items']
    base = len(counted(items))
    steps = [
        ('现在：14 个构形', is_x),
        ('加上 C01、C05、C11、C14 四个候选', lambda it: it['final']['label'] in ('C01', 'C05', 'C11', 'C14')),
        ('再加目录外的三个同题主题：对账与重启恢复、先记后做与断点接续、期限、租约与心跳',
         lambda it: it['final']['label'] == 'NEW' and it['theme']['final'] in ('T02', 'T03', 'T16')),
        ('再加「缓存与失效」主题和候选 C06 惰性物化',
         lambda it: it['final']['label'] == 'C06' or (it['final']['label'] == 'NEW' and it['theme']['final'] == 'T01')),
    ]
    rows, acc = [], 0
    for name, pred in steps:
        n = sum(1 for it in items if pred(it))
        acc += n
        rows.append([name, ('+%d' % n) if rows else str(n), acc, pct(acc, base)])
    return tbl(['假设', '条数', '累计', '占计入机制'], rows, ['---', '---:', '---:', '---:'])


def g_dups(d):
    """不同分区里登记了至少两个相同源码位置（同一文件、同一标识符）的条目对，多半是同一个机制被清点了两次。"""
    idx = {}
    for it in d['items']:
        for a in it['anchors']:
            idx.setdefault((it['sys'], a[0], a[2]), set()).add(it['id'])
    byid = {it['id']: it for it in d['items']}
    pairs = Counter()
    for ids in idx.values():
        ids = sorted(ids)
        for i in range(len(ids)):
            for j in range(i + 1, len(ids)):
                if byid[ids[i]]['zone'] != byid[ids[j]]['zone']:
                    pairs[(ids[i], ids[j])] += 1
    dup = [p for p, n in pairs.items() if n >= 2]
    same = sum(1 for x, y in dup if byid[x]['final']['label'] == byid[y]['final']['label'])
    return ('不同分区之间，登记了至少两个相同源码位置的条目有 %d 对，多半是同一个机制被两个分区各清点了一次。'
            '这 %d 对里，两条的最终判定相同的有 %d 对（%s）。' % (len(dup), len(dup), same, pct(same, len(dup))))


# ---------------------------------------------------------------- 第二轮（17 个构形）的各张表

def is_x2(it):
    return it['f2']['label'].startswith('X')


def kind(lab):
    """粗分四类。"""
    return '构形' if lab[0] == 'X' else '候选' if lab[0] == 'C' else '目录外' if lab == 'NEW' else '不计入'


def _head(items, F):
    cn = [it for it in items if it[F]['label'] != 'NA']
    x = [it for it in cn if it[F]['label'].startswith('X')]
    return {'all': len(items), 'na': len(items) - len(cn), 'base': len(cn), 'x': len(x),
            'agree': sum(1 for it in x if it[F]['by'] == '一致'),
            'var': sum(1 for it in x if re.match(r'^[SP]\d+$', it[F]['variant'] or '')),
            'one': sum(1 for it in x if it[F]['fit'] == '贴合' or it[F]['one_fit']),
            'fit': sum(1 for it in x if it[F]['fit'] == '贴合'),
            'c': sum(1 for it in cn if it[F]['label'].startswith('C')),
            'new': sum(1 for it in cn if it[F]['label'] == 'NEW')}


def g_r2_headline(d):
    items = d['items']
    cols = [_head(items, 'final'), _head(items, 'f2')] + [_head([it for it in items if it['sys'] == k], 'f2') for k, _, _ in SYS]
    def row(name, key, share=True):
        return [name] + [n_pct(c[key], c['base']) if share else str(c[key]) for c in cols]
    rows = [row('清点到的机制', 'all', False),
            row('不是构形层面的东西，不计入', 'na', False),
            ['**计入的机制**'] + ['**%d**' % c['base'] for c in cols],
            row('归进构形之一（宽口径）', 'x'),
            row('　其中：两位归类者不经裁决就判成同一个构形', 'agree'),
            row('　其中：指得出是哪个已有变体', 'var'),
            row('　其中：至少一位归类者说「贴合」', 'one'),
            row('　其中：两位都说「贴合」（严口径）', 'fit'),
            row('归进候选之一', 'c'),
            row('目录外', 'new')]
    return tbl(['', '第一轮（14 个构形、26 个候选）', '第二轮（17 个构形、%d 个候选）' % len(d['r2']['cands']),
                '第二轮 PostgreSQL', '第二轮 Kubernetes'], rows, ['---'] + ['---:'] * 4)


def g_r2_common(d):
    items = d['items']
    x1 = lambda its: sum(1 for it in its if is_x(it))
    x2 = lambda its: sum(1 for it in its if is_x2(it))
    t1 = lambda its: sum(1 for it in its if is_x(it) and it['final']['fit'] == '贴合')
    t2 = lambda its: sum(1 for it in its if is_x2(it) and it['f2']['fit'] == '贴合')
    c1 = [it for it in items if it['final']['label'] != 'NA']
    c2 = [it for it in items if it['f2']['label'] != 'NA']
    both = [it for it in c1 if it['f2']['label'] != 'NA']
    rows = [['各用各的「计入」', '%d / %d' % (len(c1), len(c2)), n_pct(x1(c1), len(c1)), n_pct(x2(c2), len(c2)),
             n_pct(t1(c1), len(c1)), n_pct(t2(c2), len(c2))],
            ['只看两轮都计入的条目', len(both), n_pct(x1(both), len(both)), n_pct(x2(both), len(both)),
             n_pct(t1(both), len(both)), n_pct(t2(both), len(both))],
            ['第一轮计入的条目，第二轮判「不计入」的算没归进', len(c1), n_pct(x1(c1), len(c1)), n_pct(x2(c1), len(c1)),
             n_pct(t1(c1), len(c1)), n_pct(t2(c1), len(c1))]]
    return tbl(['在哪些条目上比', '条数', '第一轮归进构形', '第二轮归进构形', '第一轮两位都说贴合', '第二轮两位都说贴合'],
               rows, ['---'] + ['---:'] * 5)


def _from(d, it):
    lab = it['final']['label']
    if lab[0] == 'X':
        return '归进 14 个构形'
    if lab in d['r2']['promoted']:
        return '候选 %s（后来进了目录）' % '、'.join(d['r2']['promoted'])
    return {'候选': '其余候选', '目录外': '目录外', '不计入': '不计入'}[kind(lab)]


def _to(d, it):
    lab = it['f2']['label']
    if lab in d['r2']['new_shapes']:
        return lab
    return 'X01–X14' if lab[0] == 'X' else kind(lab)


def g_r2_flow(d):
    name = {sid: n for sid, n, _, _ in d['r2']['shapes']}
    cols = ['X01–X14'] + d['r2']['new_shapes'] + ['候选', '目录外', '不计入']
    rowsn = ['归进 14 个构形', '候选 %s（后来进了目录）' % '、'.join(d['r2']['promoted']), '其余候选', '目录外', '不计入']
    m = Counter((_from(d, it), _to(d, it)) for it in d['items'])
    rows = [[r] + [m.get((r, c), 0) for c in cols] + [sum(m.get((r, c), 0) for c in cols)] for r in rowsn]
    rows.append(['**合计**'] + [sum(m.get((r, c), 0) for r in rowsn) for c in cols] + [len(d['items'])])
    head = ['第一轮的判定 ＼ 第二轮的判定'] + [c + (' ' + name[c] if c in name else '') for c in cols] + ['合计']
    return tbl(head, rows, ['---'] + ['---:'] * (len(cols) + 1))


def g_r2_by_shape(d):
    items = d['items']
    base = sum(1 for it in items if it['f2']['label'] != 'NA')
    wants_new = lambda it: 'new' in (it['r2']['a']['variant'], it['r2']['b']['variant'], (it['r2'].get('c') or {}).get('variant'))
    rows = []
    for sid, name, slug, _ in d['r2']['shapes']:
        mine = [it for it in items if it['f2']['label'] == sid]
        v = [sum(1 for it in mine if it['sys'] == k) for k, _, _ in SYS] + [len(mine)]
        n1 = sum(1 for it in items if it['final']['label'] == sid)
        rows.append(['[%s %s](../%s-%s.md)' % (sid, name, sid, slug), '—' if sid in d['r2']['new_shapes'] else n1,
                     v[0], v[1], v[2], pct(v[2], base),
                     n_pct(sum(1 for it in mine if it['f2']['fit'] == '贴合'), v[2]),
                     n_pct(sum(1 for it in mine if wants_new(it)), v[2])])
    x = [it for it in items if is_x2(it)]
    rows.append(['**合计**', sum(1 for it in items if is_x(it)), sum(1 for it in x if it['sys'] == SYS[0][0]),
                 sum(1 for it in x if it['sys'] == SYS[1][0]), len(x), pct(len(x), base),
                 n_pct(sum(1 for it in x if it['f2']['fit'] == '贴合'), len(x)),
                 n_pct(sum(1 for it in x if wants_new(it)), len(x))])
    return tbl(['构形', '第一轮条数', 'PostgreSQL', 'Kubernetes', '第二轮合计', '占计入机制', '两位都说贴合', '有人认为要加新变体'],
               rows, ['---'] + ['---:'] * 7)


def g_r2_variants(d):
    items = [it for it in d['items'] if is_x2(it)]
    hit = Counter(it['f2']['variant'] for it in items)
    rows = []
    for sid, name, _, vs in d['r2']['shapes']:
        cells = ['%s %s %d' % (v, d['r2']['variants'][v], hit.get(v, 0)) for v in vs]
        mine = [it for it in items if it['f2']['label'] == sid]
        other = sum(1 for it in mine if not re.match(r'^[SP]\d+$', it['f2']['variant'] or ''))
        rows.append(['%s %s' % (sid, name), '；'.join(cells), other])
    zero = ['%s %s' % (v, d['r2']['variants'][v]) for _, _, _, vs in d['r2']['shapes'] for v in vs if not hit.get(v)]
    s = tbl(['构形', '各变体命中的条数', '没指到已有变体的条数'], rows, ['---', '---', '---:'])
    return s + '\n\n一条也没命中的变体：' + ('、'.join(zero) if zero else '无') + '。'


def g_r2_new(d):
    """增补进目录的三个构形和十一个变体，各接住了多少条、这些条目第一轮在哪里。"""
    items = d['items']
    name = {sid: n for sid, n, _, _ in d['r2']['shapes']}
    owner = {v: sid for sid, _, _, vs in d['r2']['shapes'] for v in vs}
    named = d['r2']['named']
    def line(title, mine, anyone):
        k = Counter(kind(it['final']['label']) for it in mine)
        nm = [it for it in mine if it['id'] in named]
        return [title, len(mine), sum(1 for it in mine if it['f2']['fit'] == '贴合'), anyone,
                k.get('构形', 0), k.get('候选', 0), k.get('目录外', 0), k.get('不计入', 0),
                '%d（贴合 %d）' % (len(nm), sum(1 for it in nm if it['f2']['fit'] == '贴合'))]
    def said(it, pred):
        return any(pred(v) for v in (it['r2']['a'], it['r2']['b'], it['r2'].get('c')) if v)
    rows = []
    for sid in d['r2']['new_shapes']:
        rows.append(line('**%s %s**' % (sid, name[sid]), [it for it in items if it['f2']['label'] == sid],
                         sum(1 for it in items if said(it, lambda v, sid=sid: v['label'] == sid))))
    for v in d['r2']['new_variants']:
        rows.append(line('%s %s（%s）' % (v, d['r2']['variants'][v], owner[v]),
                         [it for it in items if is_x2(it) and it['f2']['variant'] == v],
                         sum(1 for it in items if said(it, lambda x, v=v: x['variant'] == v))))
    return tbl(['增补的构形或变体', '最终判成它', '其中两位都说贴合', '至少一位判成它', '这些条目第一轮：归进构形', '候选', '目录外', '不计入',
                '规格卡里点过名的'], rows, ['---'] + ['---:'] * 8)


def g_r2_outside(d):
    items = [it for it in d['items'] if it['final']['label'] == 'NEW']
    cols = ['X01–X14'] + d['r2']['new_shapes'] + ['候选', '目录外', '不计入']
    rows = []
    for t in d['themes']:
        mine = [it for it in items if it['theme']['final'] == t['id']]
        if mine:
            c = Counter(_to(d, it) for it in mine)
            rows.append([t['id'], t['name'], len(mine)] + [c.get(x, 0) for x in cols])
    rows.sort(key=lambda r: (r[0] == 'T99', -r[2]))
    c = Counter(_to(d, it) for it in items)
    rows.append(['', '**合计**', len(items)] + [c.get(x, 0) for x in cols])
    now = [it for it in d['items'] if it['f2']['label'] == 'NEW']
    k = Counter(kind(it['final']['label']) for it in now)
    s = tbl(['代号', '第一轮分的主题', '第一轮条数'] + ['第二轮：' + cols[0]] + cols[1:-3] + ['候选', '仍在目录外', '不计入'], rows,
            ['---', '---'] + ['---:'] * (len(cols) + 1))
    return s + ('\n\n第二轮判成目录外的一共 %d 条，其中 %d 条第一轮也在目录外；另外 %d 条第一轮不在'
                '（归进构形 %d 条、候选 %d 条、不计入 %d 条），这 %d 条没有分主题。' % (
                    len(now), k.get('目录外', 0), len(now) - k.get('目录外', 0), k.get('构形', 0), k.get('候选', 0),
                    k.get('不计入', 0), len(now) - k.get('目录外', 0)))


def g_r2_agreement(d):
    rows = []
    for key, name in [(k, n) for k, n, _ in SYS] + [(None, '合计')]:
        its = [it for it in d['items'] if key in (None, it['sys'])]
        fine = [(it['r2']['a']['label'], it['r2']['b']['label']) for it in its]
        po, k = kappa(fine)
        po2, k2 = kappa([(coarse(a), coarse(b)) for a, b in fine])
        adj = [it['r2']['c'] for it in its if it['f2']['by'] == '裁决']
        pk = Counter(c['picked'] for c in adj)
        rows.append([name, len(its), '%.1f%%' % (po * 100), '%.3f' % k, '%.1f%%' % (po2 * 100), '%.3f' % k2,
                     len(adj), pk.get('a', 0), pk.get('b', 0), pk.get('3', 0)])
    conf = Counter()
    for it in d['items']:
        a, b = it['r2']['a']['label'], it['r2']['b']['label']
        if a != b:
            conf[tuple(sorted((a, b)))] += 1
    top = '、'.join('%s 与 %s %d 条' % (x, y, c) for (x, y), c in conf.most_common(9))
    adj = [it['r2']['c'] for it in d['items'] if it['f2']['by'] == '裁决']
    front = sum(1 for c in adj if c['picked'] == c['first'])
    back = sum(1 for c in adj if c['picked'] in 'ab' and c['picked'] != c['first'])
    s = tbl(['', '条数', '细标签一致', 'kappa', '粗标签一致', 'kappa', '交裁决', '采纳第一位', '采纳第二位', '另给第三种'],
            rows, ['---'] + ['---:'] * 9)
    return s + ('\n\n最常见的分歧：' + top + '。\n\n两份判定给裁决者看的时候打乱了先后：%d 条裁决里，'
                '采纳排在前面那份的 %d 条，采纳排在后面那份的 %d 条，另给第三种的 %d 条。' % (
                    len(adj), front, back, len(adj) - front - back))


def g_r2_stability(d):
    items = d['items']
    old = lambda lab: lab[0] == 'X' and lab not in d['r2']['new_shapes']
    both = [it for it in items if is_x(it) and old(it['f2']['label'])]
    same = sum(1 for it in both if it['final']['label'] == it['f2']['label'])
    x2na = [it for it in items if is_x(it) and it['f2']['label'] == 'NA']
    newna = [it for it in items if it['f2']['label'] == 'NA' and it['final']['label'] != 'NA']
    na2x = sum(1 for it in items if it['final']['label'] == 'NA' and is_x2(it))
    na1 = sum(1 for it in items if it['final']['label'] == 'NA')
    na2 = sum(1 for it in items if it['f2']['label'] == 'NA')
    f1 = [it for it in items if is_x(it) and it['final']['fit'] == '贴合']
    keep = sum(1 for it in f1 if is_x2(it) and it['f2']['fit'] == '贴合')
    loose = sum(1 for it in f1 if is_x2(it) and it['f2']['fit'] != '贴合')
    f2 = [it for it in items if is_x2(it) and it['f2']['fit'] == '贴合']
    up = sum(1 for it in f2 if is_x(it) and it['final']['fit'] != '贴合')
    return '\n'.join([
        '- 两轮都归进 X01–X14 的有 %d 条，其中 %d 条（%s）还是同一个构形，其余 %d 条换了构形。' % (
            len(both), same, pct(same, len(both)), len(both) - same),
        '- 判成「不计入」的从 %d 条变成 %d 条。第二轮判成不计入、第一轮不是的有 %d 条：%d 条第一轮归进了某个构形（其中 %d 条标的是勉强，'
        '%d 条是第二轮两位归类者都判不计入），%d 条第一轮在目录外，%d 条在候选。反过来，第一轮不计入、第二轮归进构形的有 %d 条。' % (
            na1, na2, len(newna), len(x2na), sum(1 for it in x2na if it['final']['fit'] != '贴合'),
            sum(1 for it in x2na if it['f2']['by'] == '一致'), sum(1 for it in newna if it['final']['label'] == 'NEW'),
            sum(1 for it in newna if it['final']['label'].startswith('C')), na2x),
        '- 第一轮两位都说贴合的 %d 条，第二轮仍然两位都说贴合的有 %d 条，变成勉强的 %d 条，其余 %d 条不再归进构形。'
        '第二轮两位都说贴合的 %d 条里，有 %d 条第一轮归进构形但没到贴合。' % (
            len(f1), keep, loose, len(f1) - keep - loose, len(f2), up)])


def g_r2_whatif(d):
    """第一轮「补完以后能到多少」估算时点到的那些条目，第二轮实际去了哪里。"""
    items = d['items']
    lab1 = lambda it: it['final']['label']
    th = lambda it, ts: lab1(it) == 'NEW' and it['theme']['final'] in ts
    steps = [('候选 C01 意图日志与重放', lambda it: lab1(it) == 'C01', 'X15'),
             ('候选 C05 看门狗与期限', lambda it: lab1(it) == 'C05', 'X16'),
             ('候选 C11 堆叠委托', lambda it: lab1(it) == 'C11', 'X12'),
             ('候选 C14 框架持循环的遍历', lambda it: lab1(it) == 'C14', 'X01'),
             ('目录外主题：对账与重启恢复、先记后做与断点接续', lambda it: th(it, ('T02', 'T03')), 'X15'),
             ('目录外主题：期限、租约与心跳', lambda it: th(it, ('T16',)), 'X16'),
             ('目录外主题「缓存与失效」和候选 C06 惰性物化', lambda it: th(it, ('T01',)) or lab1(it) == 'C06', 'X17')]
    rows, tot = [], [0, 0, 0, 0, 0]
    for name, pred, want in steps:
        mine = [it for it in items if pred(it)]
        r = [len(mine), sum(1 for it in mine if it['f2']['label'] == want),
             sum(1 for it in mine if is_x2(it) and it['f2']['label'] != want),
             sum(1 for it in mine if kind(it['f2']['label']) in ('候选', '目录外')),
             sum(1 for it in mine if it['f2']['label'] == 'NA')]
        tot = [a + b for a, b in zip(tot, r)]
        rows.append([name, want] + r)
    rows.append(['**合计**', ''] + tot)
    base = sum(1 for it in items if lab1(it) != 'NA')
    s = tbl(['第一轮估算时算进去的', '预计去的构形', '条数', '第二轮：进了预计的构形', '进了别的构形', '仍在候选或目录外', '不计入'],
            rows, ['---', '---'] + ['---:'] * 5)
    return s + '\n\n第一轮估的是这 %d 条都能归进构形，宽口径从 %s 到 %s。第二轮里这 %d 条有 %d 条归进了构形（%s）。' % (
        tot[0], pct(sum(1 for it in items if is_x(it)), base), pct(sum(1 for it in items if is_x(it)) + tot[0], base),
        tot[0], tot[1] + tot[2], pct(tot[1] + tot[2], tot[0]))



# ---------------------------------------------------------------- 第三轮（9 个新变体，在第二轮判定上补归）的各张表

def is_x3(it):
    return it['f3']['label'].startswith('X')


def _flagged(it):
    return 'ra' in it['r3']


def _hits(it):
    return [it['r3'][w]['hit'] for w in 'ab' if it['r3'][w]['hit']]


def _vname(d, v):
    return '%s %s' % (v, d['r3']['variants'][v])


def _was(d, it, v=None):
    """这条机制第二轮在哪儿，相对于新变体 v（缺省取它最后改挂到的那个；没改挂的取被点到的第一个）所属的构形来说。"""
    f2 = it['f2']
    lab = f2['label']
    if lab[0] != 'X':
        return kind(lab)
    v = v or (it['f3']['variant'] if it['f3']['moved'] else _hits(it)[0])
    if lab != d['r3']['owner'][v]:
        return '别的构形'
    return '同一个构形，没指到已有的变体' if f2['variant'] in ('new', 'mixed') else '同一个构形的别的变体'


WAS3 = ['同一个构形，没指到已有的变体', '同一个构形的别的变体', '别的构形', '候选', '目录外', '不计入']


def g_r3_headline(d):
    items = d['items']
    cols = [_head(items, 'f2'), _head(items, 'f3')] + [_head([it for it in items if it['sys'] == k], 'f3') for k, _, _ in SYS]
    def row(name, key, share=True):
        return [name] + [n_pct(c[key], c['base']) if share else str(c[key]) for c in cols]
    rows = [row('清点到的机制', 'all', False),
            row('不是构形层面的东西，不计入', 'na', False),
            ['**计入的机制**'] + ['**%d**' % c['base'] for c in cols],
            row('归进构形之一（宽口径）', 'x'),
            row('　其中：指得出是哪个已有变体', 'var'),
            row('　其中：至少一位说「贴合」', 'one'),
            row('　其中：两位都说「贴合」（严口径）', 'fit'),
            row('归进候选之一', 'c'),
            row('目录外', 'new')]
    return tbl(['', '第二轮（17 个构形、%d 个变体）' % len(d['r2']['variants']),
                '第三轮（17 个构形、%d 个变体）' % len(d['r3']['variants']), '第三轮 PostgreSQL', '第三轮 Kubernetes'],
               rows, ['---'] + ['---:'] * 4)


def g_r3_funnel(d):
    rows = []
    for key, name, _ in SYS + [(None, '合计', None)]:
        its = [it for it in d['items'] if key is None or it['sys'] == key]
        fl = [it for it in its if _flagged(it)]
        both = [it for it in fl if len(_hits(it)) == 2]
        same = [it for it in both if len(set(_hits(it))) == 1]
        _, k = kappa([(bool(it['r3']['a']['hit']), bool(it['r3']['b']['hit'])) for it in its])
        agree_mv = [it for it in fl if it['r3']['ra']['move'] == it['r3']['rb']['move'] and it['r3']['ra']['move']]
        agree_keep = [it for it in fl if it['r3']['ra']['move'] == it['r3']['rb']['move'] and not it['r3']['ra']['move']]
        adj = [it for it in fl if it['r3'].get('c')]
        rows.append([name, len(its), len(fl), len(both), len(same), len(fl) - len(both), '%.3f' % k,
                     len(agree_mv), len(agree_keep), len(adj), sum(1 for it in adj if it['r3']['c']['move']),
                     sum(1 for it in its if it['f3']['moved'])])
    return tbl(['', '条数', '至少一位筛查者点到', '两位都点到', '其中点的是同一个变体', '只有一位点到', '点没点的 kappa',
                '两位复核者都改挂到同一个变体', '两位都不改', '结论不同交裁决', '裁决后改挂', '**最终改挂**'],
               rows, ['---'] + ['---:'] * 11)


def g_r3_new(d):
    items = d['items']
    owner = d['r3']['owner']
    sname = {sid: n for sid, n, _, _ in d['r3']['shapes']}
    def line(title, pred_final, pred_any):
        mine = [it for it in items if it['f3']['moved'] and pred_final(it['f3']['variant'])]
        w = Counter(_was(d, it) for it in mine)
        return [title, len(mine), sum(1 for it in mine if it['f3']['fit'] == '贴合'),
                sum(1 for it in mine if it['sys'] == SYS[0][0]), sum(1 for it in mine if it['sys'] == SYS[1][0]),
                sum(1 for it in items if any(pred_any(h) for h in _hits(it)))] + [w.get(k, 0) for k in WAS3]
    rows = [line('%s（%s %s）' % (_vname(d, v), owner[v], sname[owner[v]]), lambda x, v=v: x == v, lambda x, v=v: x == v)
            for v in d['r3']['new_variants']]
    rows.append(line('**合计**', lambda x: True, lambda x: True))
    return tbl(['新变体', '最终改挂到它', '其中两位复核者都说贴合', 'PostgreSQL', 'Kubernetes', '至少一位筛查者点到它'] +
               ['这些条目第二轮：' + WAS3[0]] + WAS3[1:], rows, ['---'] + ['---:'] * 11)


def g_r3_flow(d):
    """被点到的条目第二轮在哪儿、改了多少。"""
    fl = [it for it in d['items'] if _flagged(it)]
    def frm(it):
        lab, var = it['f2']['label'], it['f2']['variant']
        if lab[0] != 'X':
            return kind(lab)
        if lab in ('X03', 'X07', 'X13'):
            return lab + ('，没指到已有的变体' if var in ('new', 'mixed') else '，归在原有的变体下')
        return '别的构形'
    order = [s + t for s in ('X07', 'X13', 'X03') for t in ('，没指到已有的变体', '，归在原有的变体下')] + ['别的构形', '候选', '目录外', '不计入']
    def total2(r):
        if r == '别的构形':
            return sum(1 for it in d['items'] if it['f2']['label'][0] == 'X' and it['f2']['label'] not in ('X03', 'X07', 'X13'))
        if r in ('候选', '目录外', '不计入'):
            return sum(1 for it in d['items'] if kind(it['f2']['label']) == r)
        return sum(1 for it in d['items'] if it['f2']['label'] == r[:3] and
                   (it['f2']['variant'] in ('new', 'mixed')) == r.endswith('没指到已有的变体'))
    rows = []
    for r in order:
        mine = [it for it in fl if frm(it) == r]
        rows.append([r, total2(r), len(mine), sum(1 for it in mine if it['f3']['moved']),
                     sum(1 for it in mine if it['f3']['moved'] and it['f3']['fit'] == '贴合'),
                     sum(1 for it in mine if not it['f3']['moved'])])
    rows.append(['**合计**', len(d['items']), len(fl), sum(1 for it in fl if it['f3']['moved']),
                 sum(1 for it in fl if it['f3']['moved'] and it['f3']['fit'] == '贴合'), sum(1 for it in fl if not it['f3']['moved'])])
    return tbl(['第二轮的判定', '第二轮条数', '被筛查者点到', '改挂到新变体', '其中两位复核者都说贴合', '点到但没改'],
               rows, ['---'] + ['---:'] * 5)


def g_r3_by_shape(d):
    items = d['items']
    base = sum(1 for it in items if it['f3']['label'] != 'NA')
    novar = lambda it, F: not re.match(r'^[SP]\d+$', it[F]['variant'] or '')
    rows = []
    for sid, name, slug, _ in d['r3']['shapes']:
        m2 = [it for it in items if it['f2']['label'] == sid]
        m3 = [it for it in items if it['f3']['label'] == sid]
        if len(m2) == len(m3) and not any(it['f3']['moved'] for it in m3) and not any(it['f3']['moved'] for it in m2):
            continue
        rows.append(['[%s %s](../%s-%s.md)' % (sid, name, sid, slug), len(m2), len(m3),
                     sum(1 for it in m3 if it['f2']['label'] != sid), sum(1 for it in m2 if it['f3']['label'] != sid),
                     sum(1 for it in m3 if it['f3']['moved'] and it['f2']['label'] == sid),
                     '%d → %d' % (sum(1 for it in m2 if it['f2']['fit'] == '贴合'), sum(1 for it in m3 if it['f3']['fit'] == '贴合')),
                     '%d → %d' % (sum(1 for it in m2 if novar(it, 'f2')), sum(1 for it in m3 if novar(it, 'f3')))])
    x2 = [it for it in items if is_x2(it)]
    x3 = [it for it in items if is_x3(it)]
    rows.append(['**17 个构形合计**', len(x2), len(x3), sum(1 for it in x3 if not is_x2(it)), sum(1 for it in x2 if not is_x3(it)),
                 sum(1 for it in x3 if it['f3']['moved'] and it['f2']['label'] == it['f3']['label']),
                 '%d → %d' % (sum(1 for it in x2 if it['f2']['fit'] == '贴合'), sum(1 for it in x3 if it['f3']['fit'] == '贴合')),
                 '%d → %d' % (sum(1 for it in x2 if novar(it, 'f2')), sum(1 for it in x3 if novar(it, 'f3')))])
    return tbl(['构形', '第二轮条数', '第三轮条数', '挪进来', '挪出去', '在本构形里换到新变体', '两位都说贴合（第二轮 → 第三轮）',
                '没指到已有变体（第二轮 → 第三轮）'], rows, ['---'] + ['---:'] * 7) + \
        '\n\n只列有条目进出或者内部换了变体的构形；没列的构形两轮完全一样。占计入机制的比例：第二轮 %s，第三轮 %s。' % (
            pct(len(x2), sum(1 for it in items if it['f2']['label'] != 'NA')), pct(len(x3), base))


def g_r3_variants(d):
    items = [it for it in d['items'] if is_x3(it)]
    hit = Counter(it['f3']['variant'] for it in items)
    newv = set(d['r3']['new_variants'])
    rows = []
    for sid, name, _, vs in d['r3']['shapes']:
        if not newv & set(vs):
            continue
        cells = [('**%s %d**' if v in newv else '%s %d') % (_vname(d, v), hit.get(v, 0)) for v in vs]
        mine = [it for it in items if it['f3']['label'] == sid]
        rows.append(['%s %s' % (sid, name), '；'.join(cells),
                     sum(1 for it in mine if not re.match(r'^[SP]\d+$', it['f3']['variant'] or ''))])
    zero = [_vname(d, v) for _, _, _, vs in d['r3']['shapes'] for v in vs if not hit.get(v)]
    s = tbl(['构形', '各变体命中的条数（加粗的是新变体）', '没指到已有变体的条数'], rows, ['---', '---', '---:'])
    return s + '\n\n全目录 %d 个变体里一条也没命中的：' % len(d['r3']['variants']) + ('、'.join(zero) if zero else '无') + '。'


def _cell3(d, it):
    f = it['f3']
    if f['moved']:
        return '%s · %s' % (_vname(d, f['variant']), f['fit'])
    return '没改，仍是 ' + verdict_cell2(d, it)


def g_r3_gaps(d):
    byid = {it['id']: it for it in d['items']}
    sname = {sid: n for sid, n, _, _ in d['r3']['shapes']}
    rows, n, mv = [], 0, 0
    for g in d['r3']['gaps']:
        for i in g['ids']:
            it = byid[i]
            n += 1
            mv += it['f3']['moved']
            rows.append(['%s %s' % (g['shape'], sname[g['shape']]), g['what'], i, esc(it['name']), verdict_cell2(d, it),
                         '、'.join(_hits(it)) or '没人点', _cell3(d, it)])
    return tbl(['第一轮说缺在哪个构形', '缺的做法', '编号', '机制', '第二轮判定', '筛查者点的', '第三轮'], rows) + \
        '\n\n第一轮点名的这 %d 条里，第三轮有 %d 条改挂到了新变体。' % (n, mv)


def g_r3_moved(d):
    rows = []
    for it in d['items']:
        if not it['f3']['moved']:
            continue
        r = it['r3']
        rows.append([it['id'], esc(it['name']), verdict_cell2(d, it) + ('（%s）' % it['f2']['fit'] if it['f2']['fit'] else ''),
                     _vname(d, it['f3']['variant']), it['f3']['fit'], it['f3']['by'],
                     esc((r['c'] if r.get('c') else r['ra'])['why'])])
    return tbl(['编号', '机制', '第二轮判定', '第三轮改挂到', '贴合', '怎么定的', '一位复核者（裁决的条目是裁决者）的理由'], rows)


def g_r3_audit(d):
    mv = [it for it in d['items'] if it['f3']['moved']]
    rows = []
    for key, name, _ in SYS + [(None, '合计', None)]:
        its = [it for it in mv if key is None or it['sys'] == key]
        c = Counter(it['r3']['audit']['verdict'] for it in its)
        rows.append([name, len(its)] + [c.get(v, 0) for v in VERDICTS])
    out = tbl(['', '抽查条数'] + VERDICTS, rows, ['---'] + ['---:'] * 4)
    off = [it for it in mv if it['r3']['audit']['verdict'] != VERDICTS[0]]
    if off:
        out += '\n\n不是「属实」的 %d 条，抽查者的说明：\n\n' % len(off)
        out += '\n'.join('- **%s**（%s，改挂到 %s）：%s' % (it['id'], it['r3']['audit']['verdict'], _vname(d, it['f3']['variant']),
                                                       esc(it['r3']['audit']['note'])) for it in off)
    return out


def g_r3_kept(d):
    """点到但没改的条目，按被点的变体和第二轮在哪儿数。"""
    kept = [it for it in d['items'] if _flagged(it) and not it['f3']['moved']]
    rows = []
    for v in d['r3']['new_variants']:
        mine = [it for it in kept if v in _hits(it)]
        if not mine:
            continue
        w = Counter(_was(d, it, v) for it in mine)
        rows.append([_vname(d, v), len(mine), sum(1 for it in mine if _hits(it) == [v, v])] + [w.get(k, 0) for k in WAS3] +
                    ['、'.join(it['id'] for it in mine)])
    return tbl(['被点的新变体', '点到但没改', '其中两位筛查者都点了它'] + ['第二轮：' + WAS3[0]] + WAS3[1:] + ['编号'], rows,
               ['---'] + ['---:'] * 8 + ['---']) + \
        '\n\n一条机制被两位筛查者点成不同变体的，在两行里各算一次；点到但没改的一共 %d 条。' % len(kept)


GEN = {'r3-headline': g_r3_headline, 'r3-funnel': g_r3_funnel, 'r3-new': g_r3_new, 'r3-flow': g_r3_flow,
       'r3-by-shape': g_r3_by_shape, 'r3-variants': g_r3_variants, 'r3-gaps': g_r3_gaps, 'r3-moved': g_r3_moved, 'r3-kept': g_r3_kept, 'r3-audit': g_r3_audit,
       'r2-whatif': g_r2_whatif, 'r2-headline': g_r2_headline, 'r2-common': g_r2_common, 'r2-flow': g_r2_flow, 'r2-by-shape': g_r2_by_shape,
       'r2-variants': g_r2_variants, 'r2-new': g_r2_new, 'r2-outside': g_r2_outside, 'r2-agreement': g_r2_agreement,
       'r2-stability': g_r2_stability,
       'whatif': g_whatif, 'dups': g_dups, 'headline': g_headline, 'by-shape': g_by_shape, 'variants': g_variants, 'candidates': g_candidates,
       'outside': g_outside, 'agreement': g_agreement, 'audit': g_audit, 'recall': g_recall, 'zones': g_zones}


# ---------------------------------------------------------------- 两张机制清单

def esc(s):
    return str(s).replace('|', '\\|').replace('\n', ' ')


def verdict_cell(d, it):
    f = it['final']
    lab = f['label']
    if lab == 'NA':
        return '不计入'
    if lab == 'NEW':
        t = it['theme']['final']
        return '目录外 · ' + [x['name'] for x in d['themes'] if x['id'] == t][0]
    if lab.startswith('C'):
        return '候选 %s %s' % (lab, d['cands'].get(lab, ''))
    name = [n for sid, n, _, _ in d['shapes'] if sid == lab][0]
    v = f['variant']
    tail = ' · ' + v if re.match(r'^[SP]\d+$', v or '') else (' · 要新变体' if v == 'new' else '')
    return '%s %s%s' % (lab, name, tail)


def verdict_cell2(d, it):
    f = it['f2']
    lab = f['label']
    if lab == 'NA':
        return '不计入'
    if lab == 'NEW':
        return '目录外'
    if lab.startswith('C'):
        return '候选 %s %s' % (lab, d['r2']['cands'].get(lab, ''))
    name = [n for sid, n, _, _ in d['r2']['shapes'] if sid == lab][0]
    v = f['variant']
    tail = ' · ' + v if re.match(r'^[SP]\d+$', v or '') else (' · 要新变体' if v == 'new' else '')
    return '%s %s%s' % (lab, name, tail)


def page(d, key, name, slug):
    src = d['sources'][slug]
    out = ['# %s 机制清单' % name, '',
           '<!-- 本页由 tools/coverage_build.py 从 data/%s.json 生成，不要手改。 -->' % slug, '',
           '源码版本：`%s`（提交 `%s`）。怎么读这张表、数字怎么来的，见 [覆盖分析](README.md)。' % (src['tag'], src['commit'][:12]), '',
           '- **判定**：两位归类者标签相同就用它，不同就交给裁决者。「目录外」后面跟的是它落在哪个主题。',
           '- **贴合**：这个构形的固定流程、留给实现者写的东西、规则，它都有才算贴合；只沾到问题或只有一半流程算勉强。两位都说贴合才记贴合。',
           '- **第二轮判定、第二轮贴合**：%s 目录增补到 17 个构形以后，另外两位归类者按新目录重新归的结果，规则同上；前面三列是第一轮（14 个构形）的，没有动。两轮差在哪、能不能直接比，见 [覆盖分析](README.md#2026-12-25-按-17-个构形重新归类)。原始判定在 `data/r2/%s.json` 里。' % (d['r2']['date'], slug),
           '- **第三轮改挂**：%s 目录又加了 %d 个变体（%s 到 %s）以后，没有整份重归，只查了哪些条目该改挂到这几个变体。这一列写的是改挂到哪个变体、贴合还是勉强；「—」表示没有改，仍是第二轮的判定。做法见 [覆盖分析](README.md#2026-12-27-按-9-个新变体补归)。原始判定在 `data/r3/%s.json` 里。' % (
               d['r3']['date'], len(d['r3']['new_variants']), d['r3']['new_variants'][0], d['r3']['new_variants'][-1], slug),
           '- **源码位置**：只列第一个。每条机制的全部位置、两位归类者各自的判定和理由在 `data/%s.json` 里。' % slug,
           '- 机制的名字和描述是模型读源码后写的，抽查发现细节（数量、函数名、调用位置）常有出入，用之前请回到源码核对。', '']
    for z in d['zones']:
        if z['sys'] != key:
            continue
        its = [it for it in d['items'] if it['zone'] == z['id']]
        cn = counted(its)
        out += ['<a id="%s"></a>' % z['id'].lower(), '', '## %s %s' % (z['id'], z['title']), '',
                '清点到 %d 条，计入 %d 条，其中归进 14 个构形 %s，归进候选 %d 条，目录外 %d 条。' % (
                    len(its), len(cn), n_pct(sum(1 for it in cn if is_x(it)), len(cn)),
                    sum(1 for it in cn if it['final']['label'].startswith('C')),
                    sum(1 for it in cn if it['final']['label'] == 'NEW')), '']
        cn2 = [it for it in its if it['f2']['label'] != 'NA']
        out += ['第二轮（17 个构形）：计入 %d 条，其中归进构形 %s，归进候选 %d 条，目录外 %d 条。' % (
            len(cn2), n_pct(sum(1 for it in cn2 if is_x2(it)), len(cn2)),
            sum(1 for it in cn2 if it['f2']['label'].startswith('C')),
            sum(1 for it in cn2 if it['f2']['label'] == 'NEW')), '']
        out += ['第三轮（%d 个变体）：筛查者点到 %d 条，改挂到新变体 %d 条。' % (
            len(d['r3']['variants']), sum(1 for it in its if _flagged(it)), sum(1 for it in its if it['f3']['moved'])), '']
        rows = []
        for it in its:
            a = it['anchors'][0]
            f3 = it['f3']
            rows.append([it['id'], esc(it['name']), verdict_cell(d, it), it['final']['fit'] or '—',
                         it['final']['by'], verdict_cell2(d, it), it['f2']['fit'] or '—',
                         '%s · %s' % (_vname(d, f3['variant']), f3['fit']) if f3['moved'] else '—', '`%s:%d`' % (a[0], a[1])])
        out += [tbl(['编号', '机制', '判定', '贴合', '怎么定的', '第二轮判定', '第二轮贴合', '第三轮改挂', '源码位置'], rows), '']
    return '\n'.join(out)


# ---------------------------------------------------------------- 写入与核对

def render(d):
    """返回 {相对路径: 新内容}。"""
    res = {}
    for key, name, slug in SYS:
        res['shapes/coverage/%s.md' % slug] = page(d, key, name, slug)
    rp = os.path.join(COV, 'README.md')
    text = read(rp)
    for nm, fn in GEN.items():
        pat = re.compile(r'(<!-- gen:%s:begin -->\n)(?:.*?\n)??(<!-- gen:%s:end -->)' % (nm, nm), re.S)
        if not pat.search(text):
            raise SystemExit('shapes/coverage/README.md 里找不到 gen:%s 标记' % nm)
        text = pat.sub(lambda m, s=fn(d): m.group(1) + s + '\n' + m.group(2), text)
    res['shapes/coverage/README.md'] = text
    return res


def check_anchor(root, a, tol=3):
    path, line, ident = a
    fp = os.path.realpath(os.path.join(root, path))
    if not fp.startswith(os.path.realpath(root) + os.sep) or not os.path.isfile(fp):
        return 'NOFILE'
    with open(fp, encoding='utf-8', errors='replace') as f:
        ls = f.read().split('\n')
    if line < 1 or line > len(ls):
        return 'RANGE'
    if ident in ls[line - 1]:
        return 'OK'
    if any(ident in l for l in ls[max(0, line - 1 - tol):min(len(ls), line + tol)]):
        return 'NEAR'
    return 'MOVED' if any(ident in l for l in ls) else 'MISS'


def anchors(d, roots):
    bad = 0
    for key, name, _ in SYS:
        if key not in roots:
            continue
        c = Counter()
        for it in d['items']:
            if it['sys'] != key:
                continue
            for a in it['anchors']:
                r = check_anchor(roots[key], a)
                c[r] += 1
                if r not in ('OK', 'NEAR'):
                    bad += 1
                    print('  %s %s %s:%d %s' % (r, it['id'], a[0], a[1], a[2]))
        print('%s: 源码位置 %d 个：%s' % (name, sum(c.values()), ' '.join('%s=%d' % kv for kv in sorted(c.items()))))
    return 1 if bad else 0


def main(argv):
    d = load()
    if '--anchors' in argv:
        roots = {}
        for flag, key in (('--pg', 'PG'), ('--k8s', 'K8s')):
            if flag in argv:
                roots[key] = argv[argv.index(flag) + 1]
        if not roots:
            print(__doc__)
            return 2
        return anchors(d, roots)
    res = render(d)
    stale = [p for p, s in res.items() if not os.path.isfile(os.path.join(ROOT, p)) or read(os.path.join(ROOT, p)) != s]
    n = len(d['items'])
    if '--check' in argv:
        for p in stale:
            print('和数据不一致: ' + p)
        print('机制 %d 条；页面 %d 个，%s' % (n, len(res), '有 %d 个需要重新生成' % len(stale) if stale else '都和数据一致'))
        return 1 if stale else 0
    for p in stale:
        with open(os.path.join(ROOT, p), 'w', encoding='utf-8') as f:
            f.write(res[p])
    print('机制 %d 条；重写 %d 个文件：%s' % (n, len(stale), '、'.join(stale) or '无'))
    return 0


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
