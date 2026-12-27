#!/usr/bin/env python3
"""build_skill.py — 生成 skills/x-shape/：给 coding agent 用的 skill 入口。

skill 是一个能单独拷走的目录。里面的 SKILL.md 是手写的入口（什么时候用、按什么步骤走、交付什么），
其余都从仓库里现成的内容生成，不要手改:

  1. skills/x-shape/SKILL.md 里的 gen:index 块   每个构形、每个变体的速查，取自 shapes/catalog.json。
  2. skills/x-shape/references/select.md          选型三步法，照搬 shapes/README.md 的「选型」一节；
                                                   后面接每个构形的「别用错」（取自 catalog.json）。
  3. skills/x-shape/references/examples.md        每个变体在 archs/ 下有哪些「照着写」的例子页（只是索引，指向仓库）。
  4. skills/x-shape/references/shapes/            规格卡、构形页（X01–X17）、P01–P03 走读页、通用规矩页的拷贝。

拷贝时只做三件事，正文一个字不改:
  - 去掉图（skill 里不带 SVG）：规格卡的 figure 块、构形页里的 <img> 和「图」那一列；
  - 重写相对链接：指向包里文件的改成包内相对路径，指向仓库其它文件的改成 GitHub 上的地址；
  - 文件开头加一行「由谁生成、原文在哪」的注释。

用法（在仓库根目录，可重复运行）:
  python3 -I -B tools/build_skill.py            全部重做
  python3 -I -B tools/build_skill.py --check    只比对，不写文件；有出入或有问题时返回 1

改了 shapes/catalog.json、任何规格卡、构形页、P 类走读页、通用规矩页、shapes/README.md 的「选型」一节，
或 archs/ 下例子页的增删改名之后，都要重跑一遍。顺序上排在 build_shapes.py、draw_figures.py、
arch_build.py 之后。
"""
import glob
import json
import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SHAPES = 'shapes'
SKILL = 'skills/x-shape'
REF = SKILL + '/references'
BUNDLE = REF + '/shapes'
COMMON = SHAPES + '/common-rules.md'
REPO_URL = 'https://github.com/amwtke/x-shape'
BRANCH = 'master'
RAW_URL = 'https://raw.githubusercontent.com/amwtke/x-shape/%s/' % BRANCH
GROUPS = [
    ('结构', '代码怎么分块、怎么接进来'),
    ('流程', '一件事分几步、往哪儿走'),
    ('时序', '什么时候可见、什么时候做完'),
    ('横切', '贯穿所有流程的检查与限制'),
]
FRAMEWORKS = [
    ('spring', 'Spring Framework'),
    ('spring-security', 'Spring Security'),
    ('spring-boot', 'Spring Boot'),
    ('spring-cloud', 'Spring Cloud'),
    ('pipeliner', 'pipeliner'),
    ('own', '自己写的例子'),
]
LINK = re.compile(r'\]\(([^()\s]+)\)')
VID = r'(?<![A-Za-z0-9])%s(?![0-9])'


def read(rel):
    with open(os.path.join(ROOT, rel), encoding='utf-8') as f:
        return f.read()


def url(rel):
    kind = 'tree' if os.path.isdir(os.path.join(ROOT, rel)) else 'blob'
    return '%s/%s/%s/%s' % (REPO_URL, kind, BRANCH, rel)


def notice(src):
    return '<!-- 由 tools/build_skill.py 从 %s 生成，不要手改。原文：%s -->\n\n' % (src, url(src))


class Catalog:
    def __init__(self):
        d = json.loads(read(SHAPES + '/catalog.json'))
        self.shapes, self.variants = d['shapes'], d['variants']
        self.file = {}          # 'X07' / 'S44' / 'P01' -> 仓库里的路径
        for p in sorted(glob.glob(os.path.join(ROOT, SHAPES, '[XS][0-9][0-9]-*.md'))):
            self.file[os.path.basename(p)[:3]] = SHAPES + '/' + os.path.basename(p)
        for p in sorted(glob.glob(os.path.join(ROOT, SHAPES, 'examples', 'P[0-9][0-9]-*.md'))):
            self.file[os.path.basename(p)[:3]] = SHAPES + '/examples/' + os.path.basename(p)
        self.file['common'] = COMMON          # 每张卡第 7 节末尾都引用它
        # 包里的位置：全部平铺在 references/shapes/ 下
        self.bundle = {src: BUNDLE + '/' + os.path.basename(src) for src in self.file.values()}

    def xname(self, e):
        return '%s %s' % (e['id'], e['name'])

    def vname(self, vid):
        return '%s %s' % (vid, self.variants[vid]['name'])


# ---------- 拷贝时的三件事 ----------

def rewrite_links(text, src, dst, cat, unresolved):
    """src、dst 都是相对仓库根的路径。围栏代码块里的不动。"""
    sdir, ddir = os.path.dirname(src), os.path.dirname(dst)

    def one(m):
        target = m.group(1)
        if re.match(r'(https?:|mailto:|#)', target):
            return m.group(0)
        path, _, frag = target.partition('#')
        rel = os.path.normpath(os.path.join(sdir, path))
        if rel.startswith('..') or not os.path.exists(os.path.join(ROOT, rel)):
            unresolved.append('%s: (%s)' % (src, target))
            return m.group(0)
        if rel in cat.bundle:
            new = os.path.relpath(cat.bundle[rel], ddir)
        else:
            new = url(rel)
        return '](%s%s)' % (new, '#' + frag if frag else '')

    out, fenced = [], False
    for line in text.split('\n'):
        if line.lstrip().startswith('```'):
            fenced = not fenced
        out.append(line if fenced else LINK.sub(one, line))
    return '\n'.join(out)


def strip_figures(text):
    text = re.sub(r'<!-- figure:begin -->.*?<!-- figure:end -->\n\n?', '', text, flags=re.S)
    out, in_fig_table = [], False
    for line in text.split('\n'):
        if line.startswith('| 图 |'):
            in_fig_table = True
        elif in_fig_table and not line.startswith('|'):
            in_fig_table = False
        if in_fig_table:
            line = re.sub(r'^\|[^|]*\|', '|', line)
        out.append(line)
    text = '\n'.join(out)
    text = re.sub(r'^<img [^>]*>\n\n?', '', text, flags=re.M)
    return re.sub(r'<img [^>]*> ?', '', text)


def bundle_copy(cat, src, unresolved):
    dst = cat.bundle[src]
    text = rewrite_links(strip_figures(read(src)), src, dst, cat, unresolved)
    return notice(src) + text


# ---------- 生成的三份东西 ----------

def index_body(cat):
    """SKILL.md 里的速查：每个构形一段，每个变体一行。"""
    out = []
    for g, note in GROUPS:
        out.append('**%s：%s**\n' % (g, note))
        for e in cat.shapes:
            if e['group'] != g:
                continue
            out.append('**%s**：%s' % (cat.xname(e), e['question']))
            out.append('文档里常见的说法：%s。先问：%s\n' % ('、'.join(e['signals']), e['knob']))
            for v in e['variants']:
                out.append('- **%s**（`%s`）：%s' % (
                    cat.vname(v['id']), os.path.basename(cat.file[v['id']]), v['pick']))
            out.append('')
    return '\n'.join(out).rstrip('\n')


def select_md(cat, unresolved, problems):
    src, dst = SHAPES + '/README.md', REF + '/select.md'
    m = re.search(r'^## 选型：从业务文档到构形\n(.*?)(?=^## )', read(src), re.S | re.M)
    if not m:
        raise SystemExit(src + ': 找不到「选型：从业务文档到构形」一节')
    body = m.group(1).strip('\n')
    for vid in sorted(cat.variants):
        if not re.search(VID % vid, body):
            problems.append('%s 的「选型」一节里没有提到 %s' % (src, vid))
    body = re.sub(r'^### ', '## ', body, flags=re.M)
    body = rewrite_links(body, src, dst, cat, unresolved)
    out = [
        '<!-- 由 tools/build_skill.py 生成，不要手改。前四节照搬 shapes/README.md 的「选型」一节，'
        '最后一节取自 shapes/catalog.json。 -->',
        '',
        '# 选型：从业务文档到变体',
        '',
        '什么时候读这一页：手上是一整份业务文档或设计文档；或者在 SKILL.md 的速查里拿不准该用哪个变体。'
        '只做一个小功能、速查里一眼就对上的，不用读。',
        '',
        '目录：开始之前：两条前提 · 第一步：文档里出现了什么 · 第二步：把相近的构形分开 · '
        '第三步：常见组合 · 每个构形的「别用错」',
        '',
        '表里的变体编号对应 `shapes/` 下同名开头的文件（`S44` 就是 `shapes/S44-*.md`）。',
        '',
        body,
        '',
        '## 每个构形的「别用错」',
        '',
    ]
    for e in cat.shapes:
        out.append('**%s**' % cat.xname(e))
        out.append('')
        out.extend('- ' + c for c in e['confuse'])
        out.append('')
    return '\n'.join(out).rstrip('\n') + '\n'


def example_pages(cat):
    """archs/<框架>/x<N>/<变体>-<名字>.md 就是例子页。返回 {变体: [(框架名, 标题, 路径)]}。"""
    found = {}
    for fw, label in FRAMEWORKS:
        for p in sorted(glob.glob(os.path.join(ROOT, 'archs', fw, 'x*', '[SP][0-9][0-9]-*.md'))):
            rel = os.path.relpath(p, ROOT)
            vid = os.path.basename(p)[:3]
            title = read(rel).split('\n', 1)[0].lstrip('# ').strip()
            found.setdefault(vid, []).append((label, title, rel))
    return found


def examples_md(cat, problems):
    found = example_pages(cat)
    for vid in sorted(found):
        if vid not in cat.variants:
            problems.append('archs 下有 %s 的例子页，但目录里没有这个变体' % vid)
    total = sum(len(v) for v in found.values())
    out = [
        '<!-- 由 tools/build_skill.py 生成，不要手改。 -->',
        '',
        '# 框架里的例子页',
        '',
        '规格卡讲规则，例子页讲「在一个真实框架里照着怎么写」。共 %d 页，覆盖 %d 个变体，'
        '来自 Spring Framework、Spring Security、Spring Boot、Spring Cloud 的源码对照，'
        '外加几页框架里没有实例、照规格卡自己写的。' % (total, len(found)),
        '',
        '每页的结构相同：什么时候照它写、框架固定的流程、实现者写什么、写错了谁来拦、'
        '照着写（规则、Java 骨架、边界情况）、和规格卡不一样的地方。骨架编译过，没有运行过。',
        '',
        '怎么用：',
        '',
        '- 项目用 Java 或 Spring，而且下面有对得上场合的一页：读它的「照着写」，比只看规格卡第 5 节的草图具体。',
        '- 例子页和规格卡说法不一样的地方，页尾逐条写了业务代码该听谁的，照那里说的办。',
        '- 这些页不在 skill 里。下面每一行括号里是相对 x-shape 仓库根的路径：本机有仓库就直接读；'
        '没有就在线读，地址是 `%s` 接上路径；'
        '读不到就只按规格卡写，并在交付里说一句没看例子页。' % RAW_URL,
        '- 项目不用 Java：例子页的规则和边界情况照样有用，骨架只当结构参考。',
        '',
    ]
    for e in cat.shapes:
        vids = [v['id'] for v in e['variants'] if v['id'] in found]
        if not vids:
            continue
        out.append('## %s' % cat.xname(e))
        out.append('')
        for vid in vids:
            out.append('**%s**' % cat.vname(vid))
            out.append('')
            for label, title, rel in found[vid]:
                out.append('- %s：%s（`%s`）' % (label, title, rel))
            out.append('')
    return '\n'.join(out).rstrip('\n') + '\n'


def skill_md(cat):
    rel = SKILL + '/SKILL.md'
    if not os.path.isfile(os.path.join(ROOT, rel)):
        raise SystemExit(rel + ' 不存在：入口是手写的，先写好再运行')
    text = read(rel)
    pat = re.compile(r'<!-- gen:index:begin -->.*?<!-- gen:index:end -->', re.S)
    if not pat.search(text):
        raise SystemExit(rel + ': missing block gen:index')
    body = '<!-- gen:index:begin -->\n%s\n<!-- gen:index:end -->' % index_body(cat)
    return pat.sub(lambda m: body, text, count=1)


def check_skill_md(text, cat, problems):
    """入口里手写的部分：frontmatter 合规，提到的包内文件都存在。"""
    m = re.match(r'---\n(.*?)\n---\n', text, re.S)
    if not m:
        problems.append('SKILL.md: 没有 frontmatter')
        return
    front = dict(re.findall(r'^(\w+):\s*(.*)$', m.group(1), re.M))
    if front.get('name') != os.path.basename(SKILL):
        problems.append('SKILL.md: name 要和目录名一致（%s）' % os.path.basename(SKILL))
    desc = front.get('description', '')
    if not desc or len(desc) > 1024:
        problems.append('SKILL.md: description 为空或超过 1024 个字符（现在 %d）' % len(desc))
    # 手写部分里的数字要和目录一致（速查块是生成的，不在这里查）
    hand = re.sub(r'<!-- gen:index:begin -->.*?<!-- gen:index:end -->', '', text, flags=re.S)
    cards = sum(1 for k in cat.file if k[0] == 'S')
    for pat, real, what in ((r'(\d+) 个构形', len(cat.shapes), '个构形'),
                            (r'(\d+) 个变体', len(cat.variants), '个变体'),
                            (r'(\d+) 张规格卡', cards, '张规格卡')):
        for n in sorted(set(re.findall(pat, hand))):
            if int(n) != real:
                problems.append('SKILL.md 手写部分写的是「%s %s」，目录里是 %d' % (n, what, real))
    lines = text.count('\n')
    if lines > 500:
        problems.append('SKILL.md: %d 行，超过 500 行' % lines)
    expected = {os.path.relpath(p, SKILL) for p in cat.bundle.values()}
    expected |= {'references/select.md', 'references/examples.md'}
    for ref in sorted(set(re.findall(r'`(references/[^`*\s]+)`', text))):
        if ref.rstrip('/') not in expected and ref.rstrip('/') != 'references/shapes':
            problems.append('SKILL.md 提到的 %s 不在包里' % ref)


# ---------- 主流程 ----------

def main(argv):
    check = '--check' in argv
    bad = [a for a in argv if a != '--check']
    if bad:
        raise SystemExit('unknown argument: ' + ' '.join(bad) + '\n' + __doc__)
    cat = Catalog()
    problems, unresolved = [], []
    for vid in sorted(cat.variants):
        if vid not in cat.file:
            problems.append('%s: 没有规格卡，也没有走读页' % vid)
    for e in cat.shapes:
        if e['id'] not in cat.file:
            problems.append('%s: 没有构形页' % e['id'])

    want = {}
    for src in sorted(cat.bundle):
        want[cat.bundle[src]] = bundle_copy(cat, src, unresolved)
    want[REF + '/select.md'] = select_md(cat, unresolved, problems)
    want[REF + '/examples.md'] = examples_md(cat, problems)
    want[SKILL + '/SKILL.md'] = skill_md(cat)
    check_skill_md(want[SKILL + '/SKILL.md'], cat, problems)

    have = {os.path.relpath(p, ROOT) for p in glob.glob(os.path.join(ROOT, BUNDLE, '*'))}
    stale = sorted(have - set(want))
    differ = sorted(rel for rel, s in want.items()
                    if not os.path.isfile(os.path.join(ROOT, rel)) or read(rel) != s)

    size = sum(len(s.encode('utf-8')) for s in want.values())
    print('skill: %d shapes, %d variants; %d files, %.1f MB; SKILL.md %d lines' % (
        len(cat.shapes), len(cat.variants), len(want), size / 1e6,
        want[SKILL + '/SKILL.md'].count('\n')))
    if unresolved:
        print('  %d link-like target(s) left untouched (not a file in this repo):' % len(unresolved))
        for u in unresolved:
            print('    ' + u)
    for x in problems:
        print('  problem:', x)

    if check:
        for rel in differ:
            print('  out of date:', rel)
        for rel in stale:
            print('  stale:', rel)
        ok = not (problems or differ or stale)
        print('up to date' if ok else 'NOT up to date: run python3 -I -B tools/build_skill.py')
        return 0 if ok else 1

    for rel in differ:
        p = os.path.join(ROOT, rel)
        os.makedirs(os.path.dirname(p), exist_ok=True)
        with open(p, 'w', encoding='utf-8') as f:
            f.write(want[rel])
    for rel in stale:
        if read(rel).startswith('<!-- 由 tools/build_skill.py'):
            os.remove(os.path.join(ROOT, rel))
        else:
            problems.append('%s 不是本脚本生成的，没有删' % rel)
            print('  problem:', problems[-1])
    print('wrote %d file(s), removed %d' % (len(differ), len(stale)))
    return 1 if problems else 0


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
