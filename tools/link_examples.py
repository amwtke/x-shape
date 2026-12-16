#!/usr/bin/env python3
"""link_examples.py — 把 shapes/examples/ 下的源码走读页接进仓库。

做两件事（都可以重复运行，已有的会被替换，不会重复）:
  1. 重写 shapes/examples/README.md：走读页的索引，按 shapes/catalog.json 里的构形分组，
     一行一页，写明选的是哪个实例；
  2. 在每张规格卡的「## 4. 内核实例」标题下面插一行，链接到它的示例页。

用法（在仓库根目录）:
  python3 -I tools/link_examples.py
"""
import glob
import json
import os
import re

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SHAPES = os.path.join(ROOT, 'shapes')
EX = os.path.join(SHAPES, 'examples')
BEGIN, END = '<!-- example:begin -->', '<!-- example:end -->'


def page_info(path):
    with open(path, encoding='utf-8') as f:
        text = f.read()
    lines = text.split('\n')
    title = re.sub(r'^#\s*', '', lines[0]).replace('：源码走读', '').strip()
    inst = ''
    for l in lines[1:8]:
        m = re.search(r'实例：(.+?)\s*$', l)
        if m:
            inst = m.group(1).strip()
            break
    blocks = len(re.findall(r'^<!--\s*src:', text, flags=re.M))
    return title, inst, blocks


def main():
    with open(os.path.join(SHAPES, 'catalog.json'), encoding='utf-8') as f:
        cat = json.load(f)
    pages = sorted(glob.glob(os.path.join(EX, '[SP][0-9][0-9]-*.md')))
    by_id = {os.path.basename(p)[:3]: p for p in pages}
    own = [p for p in pages if os.path.basename(p).startswith('P')]
    kern = [p for p in pages if os.path.basename(p).startswith('S')]
    files = set()
    for p in kern:
        with open(p, encoding='utf-8') as f:
            files.update(re.findall(r'^<!--\s*src:\s*(\S+?):\d', f.read(), flags=re.M))
    L = ['# 源码走读', '',
         '每个变体一页，用一处真实源码把它走一遍。每页开头先用大白话讲这个构形是什么、生活和业务里的例子，'
         '然后分三节：框架这边固定了什么流程、一个真实的实现者只写了哪些代码、写错了谁来拦；'
         '最后一张表对回规格卡里的规则。', '',
         '- 代码块逐字摘自所标位置（块上面的 `<!-- src: 路径:起-止 -->`），只统一去掉了缩进；'
         '`tools/excerpt_check.py` 逐行核对，改一个字就报错。',
         '- 正文里的 `路径:行号` 由 `tools/cite_check.py` 核对。',
         '- %d 个内核变体的代码摘自 Linux 7.0，共涉及 %d 个源文件，许可以各文件头为准（多数带 GPL-2.0 系的 SPDX 标识），'
         '这里是带出处的片段引用；%d 个已有构形的代码摘自作者自己的仓库。' % (len(kern), len(files), len(own)), '',
         '```bash',
         'python3 -I tools/excerpt_check.py --summary ../linux-7.0 shapes/examples/[SP]*.md',
         'python3 -I tools/cite_check.py --summary ../linux-7.0 shapes/examples/[SP]*.md',
         '```', '',
         '下面按 %d 个构形分组，构形的说明见各自的页面。' % len(cat['shapes']), '']
    listed = set()
    for e in cat['shapes']:
        L += ['## [%s %s](../%s-%s.md)' % (e['id'], e['name'], e['id'], e['slug']), '',
              e['sub'] + '。', '', '| 变体 | 选的实例 | 代码块 |', '|---|---|---|']
        for v in e['variants']:
            p = by_id.get(v['id'])
            if not p:
                L.append('| %s %s | （没有走读页） | |' % (v['id'], cat['variants'][v['id']]['name']))
                continue
            listed.add(p)
            t, inst, n = page_info(p)
            L.append('| [%s](%s) | %s | %d |' % (t, os.path.basename(p), inst or '仓库自带的例子', n))
        L.append('')
    for p in pages:
        if p not in listed:
            print('  not in catalog.json:', os.path.basename(p))
    with open(os.path.join(EX, 'README.md'), 'w', encoding='utf-8') as f:
        f.write('\n'.join(L))
    print('wrote shapes/examples/README.md (%d pages, %d kernel files excerpted)' % (len(pages), len(files)))

    n = 0
    for p in kern:
        name = os.path.basename(p)
        card = os.path.join(SHAPES, name)
        if not os.path.isfile(card):
            print('  no card for', name)
            continue
        with open(card, encoding='utf-8') as f:
            s = f.read()
        block = '%s\n源码走读（框架的固定流程、一个实现者写了什么、写错了谁来拦；代码逐字摘录并经脚本核对）：[examples/%s](examples/%s)\n%s\n' % (
            BEGIN, name, name, END)
        if BEGIN in s:
            new = re.sub(re.escape(BEGIN) + r'.*?' + re.escape(END) + r'\n', lambda m: block, s, flags=re.S)
        else:
            m = re.search(r'^## 4\.[^\n]*\n', s, flags=re.M)
            if not m:
                print('  skipped %s: no "## 4." heading' % name)
                continue
            new = s[:m.end()] + block + '\n' + s[m.end():]
        if new != s:
            with open(card, 'w', encoding='utf-8') as f:
                f.write(new)
            n += 1
    print('linked from %d cards' % n)


if __name__ == '__main__':
    main()
