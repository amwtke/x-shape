#!/usr/bin/env python3
"""excerpt_check.py — 核对示例页里的代码块是不是逐字摘自所标的源码位置。

示例页（shapes/examples/*.md）里每个代码块前面必须有一行来源标记:

    <!-- src: kernel/notifier.c:114-125 -->
    ```c
    ...逐字摘录...
    ```

本脚本把代码块和源码里那几行逐行比较。只允许两种差别：行尾空白，以及整块统一
去掉的缩进。块内不许省略、改写、加注释；要跳过几行就结束这一块，另起一块并写
新的标记。语言标成 text 的代码块（示意图、目录树）不检查；上方紧挨一行 <!-- skel -->（或接着写的 <!-- skel+ -->）的
代码块是页面自己写的骨架，也不检查（archs/ 的例子页用，由 tools/arch_skel.py 另行编译）。

路径的解析：以 MyLuncher/、statemachine/、pipeliner/ 开头的，到源码根的同级目录里找；
其余的从源码根开始找。

用法（在仓库根目录）:
  python3 -I tools/excerpt_check.py ../linux-7.0 shapes/examples/*.md
  python3 -I tools/excerpt_check.py --summary ../linux-7.0 shapes/examples/*.md

验收：每个文件 bad=0、unmarked=0。块太长（超过 45 行）只给提示，不算错。
源码树只读：本脚本不执行、不修改其中任何东西。
"""
import os
import re
import sys

MARK = re.compile(r'^\s*<!--\s*src:\s*(\S+?):(\d+)(?:-(\d+))?\s*-->\s*$')
SKEL = re.compile(r'^\s*<!--\s*skel\+?\s*-->\s*$')
FENCE = re.compile(r'^(\s*)(```+|~~~+)\s*([A-Za-z0-9_+-]*)\s*$')
SIBLINGS = ('MyLuncher', 'statemachine', 'pipeliner')
EXEMPT = ('text', 'txt', 'mermaid')
LONG = 45


def resolve(root, rel):
    if rel.startswith('/') or '..' in rel.split('/'):
        return None
    base = os.path.dirname(os.path.abspath(root)) if rel.split('/')[0] in SIBLINGS else root
    p = os.path.join(base, rel)
    return p if os.path.isfile(p) else None


def norm(lines):
    """行尾空白不算；整块的公共缩进不算（制表符按 8 列展开后比较）。"""
    ex = [l.rstrip().expandtabs(8) for l in lines]
    ind = [len(l) - len(l.lstrip(' ')) for l in ex if l.strip()]
    cut = min(ind) if ind else 0
    return [l[cut:] if l.strip() else '' for l in ex]


def check_file(root, path, verbose):
    with open(path, encoding='utf-8') as f:
        lines = f.read().split('\n')
    stats = dict(blocks=0, ok=0, bad=0, unmarked=0, lines=0, long=0)
    problems = []
    i = 0
    last_mark = None          # (lineno, rel, a, b)
    skel = False
    while i < len(lines):
        m = MARK.match(lines[i])
        if m:
            a = int(m.group(2))
            last_mark = (i + 1, m.group(1), a, int(m.group(3) or a))
            i += 1
            continue
        if SKEL.match(lines[i]):
            skel = True           # 下一个代码块是自己写的骨架，不是源码摘录
            i += 1
            continue
        f = FENCE.match(lines[i])
        if not f:
            if lines[i].strip():
                last_mark = None      # 标记必须紧挨着代码块（中间只许空行）
                skel = False
            i += 1
            continue
        fence, lang = f.group(2), f.group(3).lower()
        start = i + 1
        j = start
        while j < len(lines) and not lines[j].strip().startswith(fence):
            j += 1
        block = lines[start:j]
        i = j + 1
        if skel:
            skel = False
            last_mark = None
            continue
        if lang in EXEMPT or (not lang and last_mark is None):
            last_mark = None
            continue
        stats['blocks'] += 1
        stats['lines'] += len(block)
        if last_mark is None:
            stats['unmarked'] += 1
            problems.append((start, 'code block has no <!-- src: path:a-b --> line right above it'))
            continue
        mline, rel, a, b = last_mark
        last_mark = None
        src = resolve(root, rel)
        if src is None:
            stats['bad'] += 1
            problems.append((mline, 'NOFILE %s' % rel))
            continue
        with open(src, encoding='utf-8', errors='replace') as sf:
            src_lines = sf.read().split('\n')
        if b < a or b > len(src_lines):
            stats['bad'] += 1
            problems.append((mline, 'RANGE %s:%d-%d (file has %d lines)' % (rel, a, b, len(src_lines))))
            continue
        want, got = norm(src_lines[a - 1:b]), norm(block)
        if want == got:
            stats['ok'] += 1
            if len(block) > LONG:
                stats['long'] += 1
                problems.append((start, 'note: block is %d lines, consider splitting (limit %d)' % (len(block), LONG)))
            continue
        stats['bad'] += 1
        if len(want) != len(got):
            problems.append((mline, 'MISMATCH %s:%d-%d is %d lines, block has %d' % (rel, a, b, len(want), len(got))))
        for k in range(min(len(want), len(got))):
            if want[k] != got[k]:
                problems.append((start + k, 'MISMATCH at %s:%d\n        source: %s\n        block : %s' % (
                    rel, a + k, want[k], got[k])))
                break
    return stats, problems


def main(argv):
    args = [a for a in argv if not a.startswith('--')]
    summary = '--summary' in argv
    if len(args) < 2:
        raise SystemExit(__doc__)
    root, files = args[0], args[1:]
    if not os.path.isdir(root):
        raise SystemExit('source root not found: ' + root)
    failed = 0
    for path in files:
        stats, problems = check_file(root, path, not summary)
        print('=== %s' % os.path.basename(path))
        print('    blocks=%(blocks)d ok=%(ok)d bad=%(bad)d unmarked=%(unmarked)d code_lines=%(lines)d long=%(long)d' % stats)
        for ln, msg in problems:
            if summary and msg.startswith('note:'):
                continue
            print('    ! L%d %s' % (ln, msg))
        if stats['bad'] or stats['unmarked']:
            failed += 1
    if failed:
        print('%d file(s) with problems' % failed)
        sys.exit(1)


if __name__ == '__main__':
    main(sys.argv[1:])
