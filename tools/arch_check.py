#!/usr/bin/env python3
"""arch_check.py — 核对 archs/<框架>/ 下的清点、账本、复核结果和页面。

  python3 -I tools/arch_check.py spring zone Z05     核对一个分区（机制 + 文件账本）
  python3 -I tools/arch_check.py spring pick R05     打印一个复核单元要判的条目
  python3 -I tools/arch_check.py spring review R05   核对一个复核单元的结果
  python3 -I tools/arch_check.py spring pages X05    核对一个构形目录里的位置和链接
  python3 -I tools/arch_check.py spring all          全部核对一遍

核对的是：字段齐不齐、编号合不合法、标识符在不在所引的那一行上、每个文件有没有
入账。说法对不对，脚本查不出来，要靠复核者回源码看。
"""
import json
import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
CAT = json.load(open(os.path.join(ROOT, 'shapes/catalog.json'), encoding='utf-8'))
VARS = {s['id']: [v['id'] for v in s['variants']] for s in CAT['shapes']}
NONE = {'VALUE', 'EXC', 'UTIL', 'ALG', 'GLUE', 'BASE', 'MARK'}
CITE = re.compile(r'((?:[\w.-]+/)+[\w.-]+\.(?:java|kt|aj|xml|factories|properties)):(\d+)(?:-(\d+))?')


class Arch:
    def __init__(self, name):
        self.dir = os.path.join(ROOT, 'archs', name)
        self.meta = json.load(open(self.p('data/zones.json'), encoding='utf-8'))
        self.src = os.path.normpath(os.path.join(ROOT, self.meta['source']['dir']))
        self.cache = {}

    def p(self, rel):
        return os.path.join(self.dir, rel)

    def lines(self, rel):
        if rel not in self.cache:
            f = os.path.join(self.src, rel)
            ok = '..' not in rel.split('/') and os.path.isfile(f)
            self.cache[rel] = open(f, encoding='utf-8', errors='replace').read().split('\n') if ok else None
        return self.cache[rel]

    def anchors(self, tag, anchors, need=2):
        bad = []
        if not isinstance(anchors, list) or len(anchors) < need:
            return ['%s: 位置少于 %d 个' % (tag, need)]
        for a in anchors:
            if not (isinstance(a, list) and len(a) == 3 and isinstance(a[1], int)):
                bad.append('%s: 位置格式不对 %r' % (tag, a))
                continue
            ls = self.lines(a[0])
            if ls is None:
                bad.append('%s: 没有这个文件 %s' % (tag, a[0]))
            elif not 1 <= a[1] <= len(ls):
                bad.append('%s: 行号超出 %s:%d' % (tag, a[0], a[1]))
            elif not a[2] or a[2] not in ls[a[1] - 1]:
                near = [i + 1 for i, l in enumerate(ls) if a[2] and a[2] in l][:6]
                bad.append('%s: %s:%d 上没有 %r，它在 %s' % (tag, a[0], a[1], a[2], near or '别处也没有'))
        return bad

    def shape(self, tag, m, sid):
        bad = []
        v, fit = m.get('variant'), m.get('fit')
        if sid == 'OUT':
            if v or fit:
                bad.append('%s: OUT 的 variant、fit 要留空' % tag)
        elif sid not in VARS:
            bad.append('%s: 没有构形 %r' % (tag, sid))
        else:
            if v != 'NEW' and v not in VARS[sid]:
                bad.append('%s: %s 下没有变体 %r' % (tag, sid, v))
            if fit not in ('贴合', '部分'):
                bad.append('%s: fit 只能是 贴合 或 部分' % tag)
        if (sid == 'OUT' or v == 'NEW' or fit == '部分') and not m.get('gap'):
            bad.append('%s: 缺 gap' % tag)
        return bad

    def load(self, z):
        return json.load(open(self.p('data/zones/%s.json' % z), encoding='utf-8'))

    def zone(self, z):
        try:
            ms = self.load(z)
        except (OSError, ValueError) as e:
            return ['%s.json: %s' % (z, e)]
        bad = []
        ids = [m.get('id') for m in ms]
        if ids != ['%s-%02d' % (z, i + 1) for i in range(len(ms))]:
            bad.append('编号要从 %s-01 起连续' % z)
        for m in ms:
            t = str(m.get('id'))
            bad += ['%s: 缺 %s' % (t, k) for k in ('name', 'what', 'fixed', 'slot', 'check') if not m.get(k)]
            bad += self.anchors(t, m.get('anchors')) + self.shape(t, m, m.get('shape'))
            for a in m.get('also', []):
                x, _, v = a.partition('/')
                if x not in VARS or (v and v != 'NEW' and v not in VARS[x]):
                    bad.append('%s: also 里 %r 不合法' % (t, a))
        want = open(self.p('data/files/%s.txt' % z), encoding='utf-8').read().split()
        got = {}
        try:
            rows = open(self.p('data/zones/%s.tsv' % z), encoding='utf-8').read().splitlines()
        except OSError as e:
            return bad + ['%s.tsv: %s' % (z, e)]
        for i, r in enumerate(rows, 1):
            c = r.split('\t')
            if len(c) != 3:
                bad.append('账本第 %d 行不是三列' % i)
                continue
            if c[0] in got:
                bad.append('账本重复：%s' % c[0])
            got[c[0]] = c[1]
            if c[2] not in ('full', 'sig', 'doc'):
                bad.append('账本第 %d 行读法不对：%s' % (i, c[2]))
            if c[1].startswith('none:'):
                if c[1][5:] not in NONE:
                    bad.append('账本第 %d 行代码不对：%s' % (i, c[1]))
            else:
                bad += ['账本第 %d 行：没有机制 %s' % (i, x) for x in c[1].split(',')
                        if x not in ids and not re.fullmatch(r'ext:[A-Z][\w.]+', x) and x not in {m['id'] for m in self.every()}]
        bad += ['没入账：%s' % f for f in want if f not in got]
        bad += ['不属于本分区：%s' % f for f in got if f not in want]
        used = {x for v in got.values() for x in v.split(',')}
        bad += ['%s: 账本里没有任何文件归到它' % i for i in ids if i not in used]
        return bad

    def unit(self, r):
        u = next((x for x in self.meta['reviews'] if x['id'] == r), None)
        if u is None:
            raise SystemExit('没有复核单元 ' + r)
        return u

    def every(self):
        return [m for z in self.meta['zones'] if os.path.isfile(self.p('data/zones/%s.json' % z['id'])) for m in self.load(z['id'])]

    def pick(self, r):
        u = self.unit(r)
        x, vs = u['shape'], u['variants']
        mine = lambda v: vs == '全部' or v in vs
        main, also = [], []
        for m in self.every():
            if m['shape'] == x:
                if mine(m['variant']):
                    main.append(m)
            elif any(a.split('/')[0] == x and mine(a.partition('/')[2] or vs[0]) for a in m.get('also', [])):
                also.append(m)
        return main, also

    def review(self, r):
        x = self.unit(r)['shape']
        try:
            d = json.load(open(self.p('data/review/%s.json' % r), encoding='utf-8'))
        except (OSError, ValueError) as e:
            return ['%s.json: %s' % (r, e)]
        main, _ = self.pick(r)
        allids = {m['id'] for m in self.every()}
        mine, bad, seen = {m['id'] for m in main}, [], {}
        if d.get('shape') != x:
            bad.append('%s: 顶层 shape 要写 %s' % (r, x))
        for v in d.get('verdicts', []):
            t, k = '%s %s' % (r, v.get('id')), v.get('verdict')
            if v.get('id') not in mine:
                bad.append('%s: 不在这个单元里' % t)
            if v.get('id') in seen:
                bad.append('%s: 判了两次' % t)
            seen[v.get('id')] = k
            if k == 'keep':
                if x != 'OUT':
                    bad += self.shape(t, v, x)
            elif k == 'move':
                a, _, b = str(v.get('to')).partition('/')
                if a != 'OUT' and (a not in VARS or (b != 'NEW' and b not in VARS[a])):
                    bad.append('%s: to 不对，要写成 X12/S20、X13/NEW 或 OUT' % t)
            elif k == 'merge':
                if v.get('into') not in allids or v.get('into') == v.get('id'):
                    bad.append('%s: into 不对' % t)
            elif k != 'drop':
                bad.append('%s: verdict 不对' % t)
            if not v.get('why'):
                bad.append('%s: 缺 why' % t)
        for v in d.get('verdicts', []):
            if v.get('verdict') == 'merge' and v.get('into') in seen and seen[v['into']] != 'keep':
                bad.append('%s %s: 合并到的 %s 自己没留下' % (r, v['id'], v['into']))
        bad += ['%s %s: 没有判定' % (r, i) for i in sorted(mine - set(seen))]
        for i, a in enumerate(d.get('added', []), 1):
            t = '%s 补充 %d' % (r, i)
            bad += ['%s: 缺 %s' % (t, k) for k in ('name', 'what', 'fixed', 'slot', 'check') if not a.get(k)]
            bad += self.anchors(t, a.get('anchors')) + self.shape(t, a, x)
        for f in d.get('refinements', []):
            t = '%s 细分 %s' % (r, f.get('name'))
            if not f.get('name') or not f.get('rule') or len(f.get('ids', [])) < 2:
                bad.append('%s: 要有 name、rule 和至少两个 ids' % t)
            bad += ['%s: 没有 %s' % (t, i) for i in f.get('ids', []) if i not in allids]
        if not d.get('searches'):
            bad.append('%s: 缺 searches' % r)
        return bad

    def pages(self, x):
        d = self.p('x%d' % int(x[1:]))
        bad = []
        if not os.path.isfile(os.path.join(d, 'README.md')):
            bad.append('%s: 没有 README.md' % os.path.basename(d))
        fs = sorted(os.listdir(d)) if os.path.isdir(d) else []
        if os.path.isdir(os.path.join(d, 'cases')):
            fs += ['cases/' + f for f in sorted(os.listdir(os.path.join(d, 'cases')))]
        for f in fs:
            if not f.endswith('.md'):
                continue
            text = open(os.path.join(d, f), encoding='utf-8').read()
            for m in CITE.finditer(text):
                ls = self.lines(m.group(1))
                a, b = int(m.group(2)), int(m.group(3) or m.group(2))
                if ls is None or not 1 <= a <= b <= len(ls):
                    bad.append('%s/%s: 位置不对 %s' % (os.path.basename(d), f, m.group(0)))
            for m in re.finditer(r'\]\((?!https?:|#)([^)#\s]+)', text):
                if not os.path.exists(os.path.join(d, os.path.dirname(f), m.group(1))):
                    bad.append('%s/%s: 链接断了 %s' % (os.path.basename(d), f, m.group(1)))
        return bad


def main(argv):
    if len(argv) < 2:
        raise SystemExit(__doc__)
    a, cmd, arg = Arch(argv[0]), argv[1], (argv[2] if len(argv) > 2 else '')
    if cmd == 'pick':
        m, al = a.pick(arg)
        print('# %s 要判的 %d 条' % (arg, len(m)))
        for x in m:
            print(json.dumps(x, ensure_ascii=False))
        print('# 主归属在别处、also 里提到的 %d 条（不用判，供参考）' % len(al))
        for x in al:
            print(json.dumps({k: x[k] for k in ('id', 'name', 'shape', 'variant', 'also')}, ensure_ascii=False))
        return
    if cmd == 'zone':
        bad = a.zone(arg)
    elif cmd == 'review':
        bad = a.review(arg)
    elif cmd == 'pages':
        bad = a.pages(arg)
    elif cmd == 'all':
        bad = [z['id'] + ' ' + b for z in a.meta['zones'] for b in a.zone(z['id'])]
        bad += [b for r in a.meta['reviews'] for b in a.review(r['id'])]
        bad += [b for x in VARS for b in a.pages(x)]
    else:
        raise SystemExit(__doc__)
    for b in bad:
        print('! ' + b)
    print('%d 处问题' % len(bad))
    sys.exit(1 if bad else 0)


if __name__ == '__main__':
    main(sys.argv[1:])
