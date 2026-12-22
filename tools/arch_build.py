#!/usr/bin/env python3
"""arch_build.py — 把清点、复核、裁定合成最后结果，生成各构形的实例页。

  python3 -I tools/arch_build.py spring          写 data/final.json 和 x1/ … x17/README.md、out.md
  python3 -I tools/arch_build.py spring --check  只检查合成得了没有，不写文件

优先级：data/rulings.json 高于 data/review/，高于 data/zones/。
README.md 里 <!-- gen:名字 --> 与 <!-- /gen --> 之间的内容由本脚本覆盖。
"""
import glob
import json
import os
import re
import sys
from collections import Counter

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


def pages(d, x, keep, refs, src):
    """返回 {文件名: 内容}：README.md 是索引，S01.md 这类是一个变体的全部实例。"""
    s, k = SHAPES[x], 'x%d' % int(x[1:])
    ms = [m for m in keep.values() if m['shape'] == x]
    note = '\n> 由 `tools/arch_build.py` 生成，不要手改。源码 `%s`。\n' % src['ref']
    n = sum(m['fit'] == '贴合' for m in ms)
    o = ['# %s %s：%s 里的实例\n' % (x, s['name'], src['name']),
         '\n[← 总览](../README.md) · [构形说明](../../../shapes/%s-%s.md) · [速查](../../SHAPES.md)\n' % (x, s['slug']), note,
         '\n**回答的问题**：%s\n' % s['question'],
         '\n共 %d 处，其中 %d 处贴合。「贴合」是框架、扩展点、检查三样都对得上；「部分」是缺一样，或者写法不同。\n' % (len(ms), n)]
    if not ms:
        o.append('\n这个框架的源码里没有找到。搜了什么见 [复核记录](../data/review/)。\n')
    files = {}
    pick = {v['id']: v['pick'] for v in s['variants']}
    o.append('\n## 先选变体，再看例子\n\n| 变体 | 什么时候选它 | 照着写的例子 | 全部实例 |\n|---|---|---|---|\n')
    for v in [v['id'] for v in s['variants']] + ['NEW']:
        g = sorted([m for m in ms if m['variant'] == v], key=lambda m: m['id'])
        if v == 'NEW' and not g:
            continue
        t, c = card(v) if v != 'NEW' else ('现有变体都不合适', '')
        a, b = [m for m in g if m['fit'] == '贴合'], [m for m in g if m['fit'] != '贴合']
        ex = sorted(glob.glob('%s/%s/%s-*.md' % (d, k, v)))
        o.append('| %s | %s | %s | %s |\n' % (
            '[%s %s](../../../%s)' % (v, t, c) if c else '**%s**' % t, esc(pick.get(v, '构形对得上，但没有合适的变体，见下面的细分')),
            '<br>'.join('[%s](%s)' % (esc(open(f, encoding='utf-8').readline().lstrip('# ').strip()), os.path.basename(f)) for f in ex) or '—',
            '[贴合 %d，部分 %d](%s.md)' % (len(a), len(b), v) if g else '没有'))
        if not g:
            continue
        q = ['# %s：%s 里的全部实例\n' % (t if v == 'NEW' else '%s %s' % (v, t), src['name']),
             '\n[← %s %s](README.md)%s\n' % (x, s['name'], ' · [规格卡](../../../%s)' % c if c else ''), note]
        if a:
            q.append('\n## 贴合（%d）\n\n%s' % (len(a), table(a, 0)))
        if b:
            q.append('\n## 部分（%d）\n\n%s' % (len(b), table(b, 1)))
        q.append('\n## 完整位置\n')
        q += ['\n- `%s` %s\n%s' % (m['id'], esc(m['name']), full(m)) for m in g]
        files[v + '.md'] = ''.join(q)
    rs = [r for r in refs if r['shape'] == x and len(r['ids']) > 1]
    if rs:
        o.append('\n## 可以再分细的地方\n\n复核者提出的建议，只有这一个框架的证据，还没有并进规格卡。\n\n| 变体 | 写法 | 怎么区分 | 证据 |\n|---|---|---|---|\n')
        o += ['| %s | **%s** | %s | %s |\n' % (r.get('variant') or '—', esc(r['name']), esc(r['rule']),
              '、'.join('`%s` %s' % (i, esc(re.split('[（(]', keep[i]['name'])[0])) for i in r['ids'])) for r in rs]
    al = [m for m in keep.values() if any(a.split('/')[0] == x for a in m['also'])]
    if al:
        ruled = load(d + '/data/rulings.json')['also']
        o.append('\n## 主要归在别处，但也用到它\n\n')
        o += ['- `%s` %s → %s%s\n' % (m['id'], esc(m['name']), '/'.join(filter(None, (m['shape'], m['variant']))),
              '：' + m['also_note'] if any(a.startswith(x) for a in ruled.get(m['id'], [])) else '')
              for m in sorted(al, key=lambda m: m['id'])]
    files['README.md'] = ''.join(o)
    return files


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
                '现有变体都不合适' if v == 'NEW' else '%s %s' % (v, card(v)[0]), a or '—', b or '—',
                '、'.join('[%s](%s/%s)' % (os.path.basename(f)[len(v) + 1:-3], k, os.path.basename(f)) for f in ex)))
    t = Counter(m['fit'] for m in keep.values())
    o.append('| **合计** | | **%d** | **%d** | |\n' % (t['贴合'], t['部分']))
    return ''.join(o) + '\n另有 [%d 处对不上任何构形](out.md)。\n' % c['OUT', '', '']


def main(argv):
    d = os.path.join(ROOT, 'archs', argv[0])
    meta = load(d + '/data/zones.json')
    s = meta['source']
    src = {'name': s.get('name', argv[0]), 'ref': '%s @ %s' % (s.get('version', s.get('tag', '')), s['commit'][:12])}
    keep, gone, into, refs, bad = fold(d)
    for b in bad:
        print('! ' + b)
    print('留下 %d，合并 %d，删除 %d，%d 处问题' % (len(keep), len(into), len(gone), len(bad)))
    if '--check' not in argv:
        json.dump({'items': sorted(keep.values(), key=lambda m: m['id']), 'dropped': gone, 'merged': into},
                  open(d + '/data/final.json', 'w', encoding='utf-8'), ensure_ascii=False, indent=1)
        for x in SHAPES:
            k = '%s/x%d' % (d, int(x[1:]))
            os.makedirs(k, exist_ok=True)
            new = pages(d, x, keep, refs, src)
            for f in glob.glob(k + '/*.md'):
                if '-' not in os.path.basename(f) and os.path.basename(f) not in new:
                    os.remove(f)
            for f, text in new.items():
                open('%s/%s' % (k, f), 'w', encoding='utf-8').write(text)
        open(d + '/out.md', 'w', encoding='utf-8').write(out_page(keep, refs, src))
        p = d + '/README.md'
        if os.path.exists(p):
            t = open(p, encoding='utf-8').read()
            t = re.sub(r'(<!-- gen:matrix -->\n).*?(<!-- /gen -->)', lambda m: m.group(1) + '\n' + matrix(d, keep) + '\n' + m.group(2), t, flags=re.S)
            open(p, 'w', encoding='utf-8').write(t)
    sys.exit(1 if bad else 0)


if __name__ == '__main__':
    main(sys.argv[1:])
