#!/usr/bin/env python3
"""build_shapes.py — 把 shapes/catalog.json 展开到目录里所有需要它的地方。

shapes/catalog.json 是构形目录的唯一清单：每个构形（Xnn）各自回答什么问题、有哪些变体、
对应哪些设计模式、容易和谁混；每个变体（Snn、P01–P03）各自的一句话和例子。
下面这些内容都从它生成，不要手改（标记之间的部分每次运行都会被重写）:

  1. shapes/Xnn-<slug>.md      每个构形一页。页面不存在时生成整页骨架；已存在时只重写
                                <!-- gen:NAME:begin --> … <!-- gen:NAME:end --> 之间的块，
                                其余小节（内核实例、用法、示意代码）是手写的，不动。
  2. 「你早就见过它」           读 shapes/compare/<软件>.md 里核对过的对照表，按构形分发到各页，
                                并重写 shapes/compare/README.md（总览矩阵）。
                                清单里给各个设计模式手挑的业界例证也从这些表里取，写进各构形页面的
                                「对应的设计模式」和 shapes/compare/design-patterns.md 的 gen:industry 块。
  3. shapes/README.md、GUIDE.md   重写其中 gen:catalog 块（全部构形的总表）。
  4. 规格卡卡头                 把「族」换成「属于：<构形>」的链接。
  5. 源码走读页                 在页头下面插入「这个构形是什么」（一句话、生活和业务里的例子）。

用法（在仓库根目录，可重复运行）:
  python3 -I tools/build_shapes.py            全部重做
  python3 -I tools/build_shapes.py --check    只检查清单和对照表，不写文件
  python3 -I tools/build_shapes.py xpages compare
                                              只做列出的几步；步骤名：xpages compare index cards pages
"""
import glob
import json
import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SHAPES = os.path.join(ROOT, 'shapes')
EX = os.path.join(SHAPES, 'examples')
CMP = os.path.join(SHAPES, 'compare')
SOFTWARE = [
    ('spring', 'Spring'), ('spring-boot', 'Spring Boot'), ('redis', 'Redis'), ('kafka', 'Kafka'),
    ('mysql', 'MySQL'), ('nodejs', 'Node.js 生态'), ('python', 'Python 生态'), ('spark', 'Spark'),
    ('elasticsearch', 'Elasticsearch'),
]
GROUP_NOTE = {
    '结构': '代码怎么分块、怎么接进来',
    '流程': '一件事分几步、往哪儿走',
    '时序': '什么时候可见、什么时候做完',
    '横切': '贯穿所有流程的检查与限制',
}
TODO = '（待写）'


def read(p):
    with open(p, encoding='utf-8') as f:
        return f.read()


def write(p, s, changed):
    old = read(p) if os.path.isfile(p) else None
    if old != s:
        with open(p, 'w', encoding='utf-8') as f:
            f.write(s)
        changed.append(os.path.relpath(p, ROOT))


def block(name, body):
    return '<!-- gen:%s:begin -->\n%s\n<!-- gen:%s:end -->' % (name, body.rstrip('\n'), name)


def set_block(text, name, body, where):
    """替换 text 里名为 name 的块；没有这个块就报错（where 用于报错信息）。"""
    pat = re.compile(r'<!-- gen:%s:begin -->.*?<!-- gen:%s:end -->' % (name, name), re.S)
    if not pat.search(text):
        raise SystemExit('%s: missing block gen:%s' % (where, name))
    return pat.sub(lambda m: block(name, body), text, count=1)


class Catalog:
    def __init__(self):
        d = json.loads(read(os.path.join(SHAPES, 'catalog.json')))
        self.shapes, self.variants = d['shapes'], d['variants']
        self.cards = {os.path.basename(p)[:3]: os.path.basename(p)
                      for p in glob.glob(os.path.join(SHAPES, 'S[0-9][0-9]-*.md'))}
        self.pages = {os.path.basename(p)[:3]: os.path.basename(p)
                      for p in glob.glob(os.path.join(EX, '[SP][0-9][0-9]-*.md'))}
        self.parent = {}
        for e in self.shapes:
            for v in e['variants']:
                if v['id'] in self.parent:
                    raise SystemExit('%s is listed under two shapes' % v['id'])
                if v['id'] not in self.variants:
                    raise SystemExit('%s has no entry in "variants"' % v['id'])
                self.parent[v['id']] = e
        left = sorted(set(self.variants) - set(self.parent))
        if left:
            raise SystemExit('variants not placed under any shape: ' + ', '.join(left))

    def xfile(self, e):
        return '%s-%s.md' % (e['id'], e['slug'])

    def xname(self, e):
        return '%s %s' % (e['id'], e['name'])

    def vname(self, vid):
        return '%s %s' % (vid, self.variants[vid]['name'])

    def vtarget(self, vid, base=''):
        """变体的详细页：有规格卡用规格卡，没有（P01–P03）用源码走读页。"""
        if vid in self.cards:
            return base + self.cards[vid]
        if vid in self.pages:
            return base + 'examples/' + self.pages[vid]
        return ''

    def vlink(self, vid, base=''):
        t = self.vtarget(vid, base)
        return '[%s](%s)' % (self.vname(vid), t) if t else self.vname(vid)

    def figure(self, vid):
        stem = (self.cards.get(vid) or self.pages.get(vid) or '')[:-3]
        return stem + '.svg' if stem and os.path.isfile(os.path.join(SHAPES, 'figures', stem + '.svg')) else ''


# ---------- 对照表 ----------

def load_compare(cat, problems):
    """读 shapes/compare/<软件>.md 的表，返回 {构形: [(软件键, 软件名, 变体, 在哪里, 怎么对上的, 出处)]}。"""
    rows = {e['id']: [] for e in cat.shapes}
    counts = {}
    for key, name in SOFTWARE:
        p = os.path.join(CMP, key + '.md')
        if not os.path.isfile(p):
            continue
        n = 0
        for i, line in enumerate(read(p).split('\n'), 1):
            if not re.match(r'\|\s*X\d\d\s*\|', line):
                continue
            cells = [c.strip() for c in line.strip().strip('|').split('|')]
            if len(cells) != 5:
                problems.append('%s.md:%d: expected 5 cells, got %d' % (key, i, len(cells)))
                continue
            x, v, where, how, src = cells
            if x not in rows:
                problems.append('%s.md:%d: unknown shape %s' % (key, i, x))
                continue
            if v not in cat.parent or cat.parent[v]['id'] != x:
                problems.append('%s.md:%d: variant %s does not belong to %s' % (key, i, v, x))
                continue
            if not re.search(r'\]\(https?://', src):
                problems.append('%s.md:%d: no source link' % (key, i))
            rows[x].append((key, name, v, where, how, src))
            n += 1
        counts[key] = n
    return rows, counts


def pick_anchors(e, rows, problems=None):
    """清单里手挑的「最常见的几处」必须各自对上对照表里恰好一行，对不上就报问题。"""
    mine = rows.get(e['id'], [])
    out = []
    for a in e.get('anchors', []):
        hit = [r for r in mine if r[0] == a['sw'] and a['key'] in r[3]]
        if len(hit) == 1:
            out.append(hit[0])
        elif problems is not None:
            problems.append('%s: anchor %s/%s matches %d rows in the compare tables' % (
                e['id'], a['sw'], a['key'], len(hit)))
    return out


def seen_body(cat, e, rows):
    mine = rows.get(e['id'], [])
    if not mine:
        return '（各软件的对照表还没有生成。）'
    head = ['| 软件 | 在哪里 | 怎么对上的 | 变体 |', '|---|---|---|---|']
    fmt = lambda r: '| [%s](compare/%s.md) | %s | %s | %s |' % (r[1], r[0], r[3], r[4], r[2])
    L = ['**Linux 内核里**：%s。详见下面「Linux 内核里」一节。' % e['kernel'], '']
    picks = pick_anchors(e, rows)
    if picks:
        L += ['**业界软件里最常见的几处**（每一行都对照官方文档或官方源码核对过）：', ''] + head
        L += [fmt(r) for r in picks] + ['']
    per = []
    for key, name in SOFTWARE:
        c = sum(1 for r in mine if r[0] == key)
        if c:
            per.append('%s %d' % (name.replace(' 生态', ''), c))
    L += ['<details>', '<summary>全部 %d 处对照：%s（点开看）</summary>' % (len(mine), '、'.join(per)), '']
    L += ['写着「部分对应」的行，是只对上一部分，差在哪里写在同一格里。出处链接在各软件的对照页。', ''] + head
    L += [fmt(r) for r in mine] + ['', '</details>']
    return '\n'.join(L)


def write_compare_index(cat, rows, counts, changed):
    L = ['# 和业界软件、设计模式的对照', '',
         '构形是从 Linux 内核里提炼的，但它们不是内核独有的。这个目录把 %d 个构形放到常见的业务支撑软件和 23 个设计模式里去对，' % len(cat.shapes) +
         '看哪些能直接对上。', '',
         '- [23 个设计模式与构形的对照](design-patterns.md)',
         '- [Linux 与业界：这些做法是从哪儿来的](linux-and-industry.md)',
         '- 各软件一页，逐行给出处：' + '、'.join('[%s](%s.md)' % (n, k) for k, n in SOFTWARE if k in counts),
         '',
         '## 总览', '',
         '格子里的数字是这个软件里核对过的对应物有几处，空着表示没有找到明显的对应物。具体是什么，点软件名看，或者看各个构形的页面里「你早就见过它」一节。',
         '']
    keys = [(k, n) for k, n in SOFTWARE if k in counts]
    L.append('| 构形 | ' + ' | '.join('[%s](%s.md)' % (n.replace(' 生态', ''), k) for k, n in keys) + ' |')
    L.append('|---|' + '---:|' * len(keys))
    for e in cat.shapes:
        cells = []
        for k, _ in keys:
            c = sum(1 for r in rows[e['id']] if r[0] == k)
            cells.append(str(c) if c else '')
        L.append('| [%s](../%s) | %s |' % (cat.xname(e), cat.xfile(e), ' | '.join(cells)))
    L.append('| 合计 | ' + ' | '.join(str(counts[k]) for k, _ in keys) + ' |')
    L += ['', '对照表由 `tools/build_shapes.py` 从各软件页里的表汇总，本页不要手改。', '']
    write(os.path.join(CMP, 'README.md'), '\n'.join(L), changed)


# ---------- 构形的页面 ----------

def gof_summary(e):
    by = {}
    for g in e['gof']:
        by.setdefault(g['rel'], []).append(g['p'].split(' ')[0])
    parts = ['%s（%s）' % ('、'.join(by[r]), r) for r in ('直接', '部分', '相关') if r in by]
    if '直接' not in by and '部分' not in by:
        return '没有直接对应的' + ('；沾边的有' + '、'.join(by.get('相关', [])) if by.get('相关') else '')
    return '；'.join(parts)


def head_body(cat, e):
    return '\n'.join([
        '<img src="figures/%s-%s.svg" alt="%s：%s" width="620">' % (e['id'], e['slug'], cat.xname(e), e['sub']),
        '',
        '> **回答的问题**：' + e['question'],
        '> **变体**：' + '、'.join(cat.vlink(v['id']) for v in e['variants']),
        '> **对应的设计模式**：' + gof_summary(e),
        '> **也叫**：' + '、'.join(e['aka']),
    ])


def what_body(e):
    L = [e['one'], '', '**生活里的例子**', '']
    L += ['- ' + s for s in e['life']]
    L += ['', '**业务里的例子**', '']
    L += ['- ' + s for s in e['biz']]
    L += ['', '**业务文档里出现这些说法，就该想到它**：' + ''.join('「%s」' % s for s in e['signals'])]
    return '\n'.join(L)


def variants_body(cat, e):
    L = []
    if len(e['variants']) > 1:
        L += ['先回答这个问题：**%s**' % e['knob'], '']
    L += ['| 图 | 变体 | 什么时候用它 | 它规定了什么 | 详细 |', '|---|---|---|---|---|']
    for v in e['variants']:
        vid = v['id']
        fig = cat.figure(vid)
        img = '<img src="figures/%s" alt="%s" width="120">' % (fig, cat.vname(vid)) if fig else ''
        links = []
        if vid in cat.cards:
            links.append('[规格卡](%s)' % cat.cards[vid])
        if vid in cat.pages:
            links.append('[源码走读](examples/%s)' % cat.pages[vid])
        L.append('| %s | **%s** | %s | %s | %s |' % (
            img, cat.vname(vid), v['pick'], cat.variants[vid]['what'], ' · '.join(links)))
    return '\n'.join(L)


GOF_ORDER = ['抽象工厂', '生成器', '工厂方法', '原型', '单例', '适配器', '桥接', '组合', '装饰器', '外观', '享元', '代理',
             '责任链', '命令', '解释器', '迭代器', '中介者', '备忘录', '观察者', '状态', '策略', '模板方法', '访问者']


def eg_rows(e, g, rows, problems=None):
    """某个构形的某个模式下手挑的业界例证：每个都必须对上对照表里恰好一行。"""
    mine = rows.get(e['id'], [])
    out = []
    for a in g.get('eg', []):
        hit = [r for r in mine if r[0] == a['sw'] and a['key'] in r[3]]
        if len(hit) == 1:
            out.append(hit[0])
        elif problems is not None:
            problems.append('%s: pattern example %s/%s (%s) matches %d rows in the compare tables' % (
                e['id'], a['sw'], a['key'], g['p'], len(hit)))
    return out


def gof_body(e, rows):
    L = ['| 模式 | 关系 | 说明 | 业界软件里的例证 |', '|---|---|---|---|']
    for g in e['gof']:
        egs = '<br>'.join('[%s](compare/%s.md)：%s' % (r[1].replace(' 生态', ''), r[0], r[3])
                          for r in eg_rows(e, g, rows))
        L.append('| %s | %s | %s | %s |' % (g['p'], g['rel'], g['note'], egs))
    L += ['', '23 个模式的完整对照见 [compare/design-patterns.md](compare/design-patterns.md)，例证的出处在各软件的对照页里。']
    return '\n'.join(L)


def build_patterns(cat, rows, changed):
    """重写 compare/design-patterns.md 里的 gen:industry 块：按模式列出业界软件里的例证。"""
    p = os.path.join(CMP, 'design-patterns.md')
    if not os.path.isfile(p) or '<!-- gen:industry:begin -->' not in read(p):
        print('  compare/design-patterns.md has no gen:industry block, left unchanged')
        return
    by = {}
    for e in cat.shapes:
        for g in e['gof']:
            for r in eg_rows(e, g, rows):
                by.setdefault(g['p'].split(' ')[0], []).append((e, g, r))
    L = ['| 模式 | 对应的构形 | 软件 | 在哪里 | 怎么对上的 | 出处 |', '|---|---|---|---|---|---|']
    for name in GOF_ORDER:
        for e, g, r in by.get(name, []):
            L.append('| %s | [%s](../%s)（%s，%s） | [%s](%s.md) | %s | %s | %s |' % (
                name, e['id'], cat.xfile(e), r[2], g['rel'], r[1].replace(' 生态', ''), r[0], r[3], r[4], r[5]))
    unknown = sorted(set(by) - set(GOF_ORDER))
    if unknown:
        raise SystemExit('pattern names not in GOF_ORDER: ' + ', '.join(unknown))
    write(p, set_block(read(p), 'industry', '\n'.join(L), 'compare/design-patterns.md'), changed)


def confuse_body(e):
    return '\n'.join('- ' + s for s in e['confuse'])


def xpage_skeleton(cat, e):
    return '\n'.join([
        '# %s：%s' % (cat.xname(e), e['sub']), '',
        block('head', ''), '',
        '## 这个构形是什么', '', block('what', ''), '',
        '## 来历', '', TODO, '',
        '## 使用场景', '', TODO, '',
        '## 你早就见过它', '', block('seen', ''), '',
        '## 用起来是什么样', '', TODO, '',
        '## 变体：怎么选', '', block('variants', ''), '',
        '## Linux 内核里', '', TODO, '',
        '## 对应的设计模式', '', block('gof', ''), '',
        '## 别用错', '', block('confuse', ''), '',
        '## 最小示意', '', TODO, '',
    ])


def build_xpages(cat, rows, changed):
    for e in cat.shapes:
        p = os.path.join(SHAPES, cat.xfile(e))
        s = read(p) if os.path.isfile(p) else xpage_skeleton(cat, e)
        s = re.sub(r'\A# [^\n]*', lambda m: '# %s：%s' % (cat.xname(e), e['sub']), s, count=1)
        for name, body in (('head', head_body(cat, e)), ('what', what_body(e)), ('seen', seen_body(cat, e, rows)),
                           ('variants', variants_body(cat, e)), ('gof', gof_body(e, rows)), ('confuse', confuse_body(e))):
            s = set_block(s, name, body, cat.xfile(e))
        write(p, s, changed)


# ---------- 总表 ----------

def catalog_body(cat, base):
    L = []
    for g in ('结构', '流程', '时序', '横切'):
        es = [e for e in cat.shapes if e['group'] == g]
        if not es:
            continue
        L += ['**%s：%s**' % (g, GROUP_NOTE[g]), '',
              '| 构形 | 回答的问题 | 你在哪儿见过 | 变体 |', '|---|---|---|---|']
        for e in es:
            seen = '内核：%s<br>业界：%s' % (e['kernel'], '、'.join(a['say'] for a in e.get('anchors', [])[:4]))
            L.append('| [**%s**](%s%s)<br>%s | %s | %s | %s |' % (
                cat.xname(e), base, cat.xfile(e), e['sub'], e['question'], seen,
                '<br>'.join(cat.vlink(v['id'], base) for v in e['variants'])))
        L.append('')
    return '\n'.join(L).rstrip('\n')


def build_indexes(cat, changed):
    for p, base in ((os.path.join(SHAPES, 'README.md'), ''), (os.path.join(ROOT, 'GUIDE.md'), 'shapes/')):
        s = read(p)
        if '<!-- gen:catalog:begin -->' not in s:
            print('  %s has no gen:catalog block, left unchanged' % os.path.relpath(p, ROOT))
            continue
        write(p, set_block(s, 'catalog', catalog_body(cat, base), p), changed)


# ---------- 规格卡与走读页 ----------

def link_cards(cat, changed):
    for vid, name in sorted(cat.cards.items()):
        if vid not in cat.parent:
            print('  %s is not in catalog.json' % name)
            continue
        e = cat.parent[vid]
        p = os.path.join(SHAPES, name)
        s = read(p)
        tag = '**属于**：[%s](%s)｜' % (cat.xname(e), cat.xfile(e))
        new, n = re.subn(r'\*\*(?:族|属于)\*\*：[^｜\n]*｜', lambda m: tag, s, count=1)
        if not n:
            print('  %s: no 族/属于 field in the card header' % name)
            continue
        write(p, new, changed)


def page_what(cat, vid, own_heading):
    v, e = cat.variants[vid], cat.parent[vid]
    sib = [x['id'] for x in e['variants'] if x['id'] != vid]
    L = []
    if own_heading:
        L += ['## 这个构形是什么', '', v['what'], '']
    L += ['- **生活里**：' + v['life'], '- **业务里**：' + v['biz']]
    line = '- **属于**：[%s](../%s)，%s。' % (cat.xname(e), cat.xfile(e), e['sub'])
    if sib:
        line += '同一个构形下的其它变体：' + '、'.join(cat.vlink(x, '../') for x in sib) + '。'
    L.append(line)
    L.append('- **下面三节怎么读**：第 1 节看框架固定了什么流程；第 2 节看一个真实的实现者只写了哪些代码；'
             '第 3 节看写错的时候由谁拦下，这决定了哪些规则可以交给机器检查。')
    return '\n'.join(L)


def link_pages(cat, changed):
    for vid, name in sorted(cat.pages.items()):
        if vid not in cat.parent:
            print('  examples/%s is not in catalog.json' % name)
            continue
        p = os.path.join(EX, name)
        s = read(p)
        has_own = re.search(r'^## 这个构形是什么[ \t]*\n(?!\n*<!-- gen:what:begin -->)', s, flags=re.M) is not None \
            and '<!-- gen:what:begin -->\n## 这个构形是什么' not in s
        if '<!-- gen:what:begin -->' in s:
            own = '<!-- gen:what:begin -->\n## 这个构形是什么' in s
            new = set_block(s, 'what', page_what(cat, vid, own), name)
        elif has_own:
            # 页面自己写了「这个构形是什么」（P01–P03）：把例子插在这一节的第一段后面
            m = re.search(r'^## 这个构形是什么[ \t]*\n+[^\n]+\n', s, flags=re.M)
            new = s[:m.end()] + '\n' + block('what', page_what(cat, vid, False)) + '\n' + s[m.end():]
        else:
            m = re.search(r'^## ', s, flags=re.M)
            if not m:
                print('  examples/%s: no section heading' % name)
                continue
            new = s[:m.start()] + block('what', page_what(cat, vid, True)) + '\n\n' + s[m.start():]
        write(p, new, changed)


STEPS = ('xpages', 'compare', 'index', 'cards', 'pages')


def main(argv):
    check = '--check' in argv
    steps = [a for a in argv if a in STEPS] or list(STEPS)
    bad = [a for a in argv if a not in STEPS and a != '--check']
    if bad:
        raise SystemExit('unknown argument: ' + ' '.join(bad) + '\n' + __doc__)
    cat = Catalog()
    problems = []
    rows, counts = load_compare(cat, problems)
    if counts:
        for e in cat.shapes:
            pick_anchors(e, rows, problems)
            for g in e['gof']:
                eg_rows(e, g, rows, problems)
    for vid in sorted(cat.variants):
        if not cat.vtarget(vid):
            problems.append('%s: no card and no walkthrough page' % vid)
    print('catalog: %d shapes, %d variants; compare rows: %s' % (
        len(cat.shapes), len(cat.variants),
        ', '.join('%s=%d' % (k, counts[k]) for k, _ in SOFTWARE if k in counts) or 'none'))
    for x in problems:
        print('  problem:', x)
    if check:
        return 1 if problems else 0
    changed = []
    if 'xpages' in steps:
        build_xpages(cat, rows, changed)
    if 'compare' in steps and counts:
        write_compare_index(cat, rows, counts, changed)
        build_patterns(cat, rows, changed)
    if 'index' in steps:
        build_indexes(cat, changed)
    if 'cards' in steps:
        link_cards(cat, changed)
    if 'pages' in steps:
        link_pages(cat, changed)
    print('wrote %d file(s)' % len(changed))
    for c in changed:
        print('  ' + c)
    return 1 if problems else 0


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
