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
"""
import json
import os
import re
import sys
from collections import Counter

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
COV = os.path.join(ROOT, 'shapes', 'coverage')
DATA = os.path.join(COV, 'data')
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
    return d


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


GEN = {'whatif': g_whatif, 'dups': g_dups, 'headline': g_headline, 'by-shape': g_by_shape, 'variants': g_variants, 'candidates': g_candidates,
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


def page(d, key, name, slug):
    src = d['sources'][slug]
    out = ['# %s 机制清单' % name, '',
           '<!-- 本页由 tools/coverage_build.py 从 data/%s.json 生成，不要手改。 -->' % slug, '',
           '源码版本：`%s`（提交 `%s`）。怎么读这张表、数字怎么来的，见 [覆盖分析](README.md)。' % (src['tag'], src['commit'][:12]), '',
           '- **判定**：两位归类者标签相同就用它，不同就交给裁决者。「目录外」后面跟的是它落在哪个主题。',
           '- **贴合**：这个构形的固定流程、留给实现者写的东西、规则，它都有才算贴合；只沾到问题或只有一半流程算勉强。两位都说贴合才记贴合。',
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
        rows = []
        for it in its:
            a = it['anchors'][0]
            rows.append([it['id'], esc(it['name']), verdict_cell(d, it), it['final']['fit'] or '—',
                         it['final']['by'], '`%s:%d`' % (a[0], a[1])])
        out += [tbl(['编号', '机制', '判定', '贴合', '怎么定的', '源码位置'], rows), '']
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
