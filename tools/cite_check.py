#!/usr/bin/env python3
"""把形状规格卡里的每个 `路径:行号` 对到内核源码上。

用法:
  python3 -I tools/cite_check.py [--summary|--problems|--suspects] 内核源码根 卡.md [卡.md ...]

  默认        打印每条引用指向的源码行，供人或 agent 逐条对照卡里的说法
  --summary   每张卡一段：引用计数、结构检查、无法解析的引用
  --problems  同 --summary，另外打印出问题的那一行卡文本
  --suspects  只打印需要人工细看的引用（SUSPECT 和 NOID）及其源码行
  --expand-paths  把简写的引用（只写文件名、只写路径片段，且树里只有一个候选的）
              改写成完整路径，直接改卡文件，并逐条列出改了什么

每条能解析的引用还会做一次标识符比对：取卡里同一分句中反引号内的标识符，
看它们是否出现在所引行的前后 3 行之内。
  MATCH    至少一个标识符出现在所引位置附近
  MATCH~   分句里没有标识符，但同一行别处的标识符出现在所引位置附近（弱匹配）
  SUSPECT  分句里有标识符，但所引位置附近一个都找不到，行号多半不对；
           或者所引的单行是空行、只有括号，行号多半差了一行
  NOID     分句里没有可比对的标识符，只能人工看

脚本只读文件，不执行内核源码树里的任何东西。

引用的解析规则:
  1. 从源码根开始的完整路径；
  2. 路径片段：树里唯一以该片段结尾的文件；
  3. 只有文件名：树里唯一的同名文件。树里有多个同名文件时不猜，报 AMBIGUOUS；
  4. 裸 `:行号`：同一行里在它之前最近出现的文件。同一行里前面没有文件的不猜，
     计入 unresolved。
  5. 以 `MyLuncher/`、`statemachine/`、`pipeliner/` 开头的引用到源码根的同级目录里找，
     中间可以用 `...` 省略，例如 `pipeliner/.../RuntimeConfig.java:72-73`。
行号可以是单行、区间，或用逗号、顿号分隔的多个。

合格标准: --summary 显示 nofile=0 range=0 unresolved=0 suspect=0，sections_missing=none。
MATCH 只说明标识符在那附近，说法是否属实仍要人看；NOID 必须人工逐条看。
"""
import os
import re
import sys

TOKEN = re.compile(r'`([^`]+)`')
SPAN = r'\d+(?:[-–]\d+)?'
CITE = re.compile(r'^([A-Za-z0-9_./+\-]*):(' + SPAN + r'(?:\s*[,、]\s*' + SPAN + r')*)$')
PATHISH = re.compile(r'^[A-Za-z0-9_./+\-]+$')
BARE_OK = {'Makefile', 'Kconfig', 'MAINTAINERS', 'README', 'Kbuild'}
LOCAL_PREFIXES = ('survey/', 'shapes/', 'tools/')
SIBLING_REPOS = ('MyLuncher', 'statemachine', 'pipeliner')
SKIP_DIRS = {'.git', 'target', 'build', 'node_modules', '.idea'}
_SIBLING_INDEX = {}


def build_index(root):
    idx = {}
    for dirpath, dirnames, filenames in os.walk(root):
        dirnames[:] = [d for d in dirnames if d not in SKIP_DIRS]
        for fn in filenames:
            idx.setdefault(fn, []).append(
                os.path.relpath(os.path.join(dirpath, fn), root))
    return idx


def read_lines(path, cache):
    if path not in cache:
        try:
            with open(path, 'r', encoding='utf-8', errors='replace') as f:
                cache[path] = f.read().split('\n')
        except OSError:
            cache[path] = None
    return cache[path]


def show(lines, a, b):
    out = []
    span = list(range(a, b + 1))
    if len(span) > 8:
        span = span[:4] + [None] + span[-2:]
    for n in span:
        if n is None:
            out.append('        ...')
        else:
            out.append('  %6d| %s' % (n, lines[n - 1].rstrip()[:150]))
    return out


def resolve_sibling(tok, root):
    """`仓库名/.../文件`：到源码根的同级目录里找，返回相对源码根的路径。"""
    repo, rest = tok.split('/', 1)
    repo_root = os.path.join(os.path.dirname(os.path.abspath(root)), repo)
    if not os.path.isdir(repo_root):
        return None, 'NOFILE %s (no %s beside the kernel tree)' % (tok, repo)
    if os.path.isfile(os.path.join(repo_root, rest)):
        return '../%s/%s' % (repo, rest), ''
    if repo not in _SIBLING_INDEX:
        _SIBLING_INDEX[repo] = build_index(repo_root)
    tail = rest.split('.../')[-1]
    hits = [p for p in _SIBLING_INDEX[repo].get(os.path.basename(tail), [])
            if ('/' + p).endswith('/' + tail)]
    if len(hits) == 1:
        return '../%s/%s' % (repo, hits[0]), ' (in %s)' % repo
    if not hits:
        return None, 'NOFILE %s' % tok
    return None, 'AMBIGUOUS %s matches %d files' % (tok, len(hits))


def resolve(tok, root, idx, seen_by_base):
    """Return (relpath, note) or (None, reason)."""
    if '/' in tok and tok.split('/', 1)[0] in SIBLING_REPOS:
        return resolve_sibling(tok, root)
    if os.path.isfile(os.path.join(root, tok)):
        return tok, ''
    base = os.path.basename(tok)
    cands = idx.get(base, [])
    if '/' in tok:
        hits = [p for p in cands if p.endswith('/' + tok)]
        if len(hits) == 1:
            return hits[0], ' (path suffix)'
        if not hits:
            return None, 'NOFILE %s' % tok
        return None, 'AMBIGUOUS %s matches %d files' % (tok, len(hits))
    if len(cands) == 1:
        return cands[0], ' (basename, unique in tree)'
    if not cands:
        return None, 'NOFILE %s' % tok
    hint = ' (earlier in this file: %s)' % seen_by_base[tok] if tok in seen_by_base else ''
    return None, 'AMBIGUOUS %s matches %d files%s' % (tok, len(cands), hint)


STOP = {'struct', 'const', 'static', 'void', 'return', 'define', 'include',
        'enum', 'union', 'unsigned', 'bool', 'true', 'false', 'NULL', 'else',
        'goto', 'case', 'default', 'sizeof', 'inline', 'char', 'long', 'while'}
CLAUSE_SEP = '|\uff1b\u3002;'
IDENT = re.compile(r'[A-Za-z_][A-Za-z0-9_]{3,}')


def clause_idents(line, start, end, whole=False):
    """Identifiers quoted in the same clause as the citation at [start, end)."""
    if whole:
        clause = line
    else:
        lo = max(line.rfind(ch, 0, start) for ch in CLAUSE_SEP)
        his = [i for i in (line.find(ch, end) for ch in CLAUSE_SEP) if i != -1]
        clause = line[lo + 1:min(his) if his else len(line)]
    ids = []
    for m in TOKEN.finditer(clause):
        tok = m.group(1).strip()
        if CITE.match(tok):
            continue
        if PATHISH.match(tok) and '/' in tok:
            continue
        for w in IDENT.findall(tok):
            if w not in STOP and w not in ids:
                ids.append(w)
    return ids


def near(lines, a, b, ids, pad=3):
    window = '\n'.join(lines[max(0, a - 1 - pad):min(len(lines), b + pad)])
    for w in ids:
        if re.search(r'(?<![A-Za-z0-9_])' + re.escape(w) + r'(?![A-Za-z0-9_])', window):
            return w
    return None


def spans(spec):
    for part in re.split(r'\s*[,、]\s*', spec):
        m = re.match(r'^(\d+)(?:[-–](\d+))?$', part)
        a = int(m.group(1))
        yield a, int(m.group(2)) if m.group(2) else a


def audit(card, root, idx, cache, mode):
    with open(card, 'r', encoding='utf-8') as f:
        text = f.read().split('\n')
    stats = {'ok': 0, 'nofile': 0, 'range': 0, 'unresolved': 0,
             'match': 0, 'weak': 0, 'suspect': 0, 'noid': 0}
    seen_by_base = {}
    last_full = None
    last_full_line = 0
    problems = []
    report = []
    edits = {}
    in_fence = False
    for lineno, line in enumerate(text, 1):
        if line.startswith('```'):
            in_fence = not in_fence
            continue
        if in_fence:
            continue
        for m in TOKEN.finditer(line):
            tok = m.group(1).strip()
            c = CITE.match(tok)
            if not c:
                # 没带行号的路径也算「最近出现的文件」
                if PATHISH.match(tok) and ('/' in tok) and \
                        not tok.startswith(LOCAL_PREFIXES):
                    rel, _ = resolve(tok, root, idx, seen_by_base)
                    if rel:
                        last_full = rel
                        last_full_line = lineno
                        seen_by_base[os.path.basename(rel)] = rel
                continue
            path, spec = c.group(1), c.group(2)
            note = ''
            if path == '':
                if last_full is None:
                    stats['unresolved'] += 1
                    problems.append((lineno, '`%s` has no preceding path' % tok))
                    continue
                if last_full_line != lineno:
                    stats['unresolved'] += 1
                    problems.append((lineno, '`%s` has no file named before it on this line '
                                     '(last file named on L%d: %s)' % (tok, last_full_line, last_full)))
                    continue
                rel = last_full
                note = ' (relative to previous)'
            elif path.startswith(LOCAL_PREFIXES):
                continue
            else:
                if '/' not in path and '.' not in path and path not in BARE_OK:
                    continue
                rel, note = resolve(path, root, idx, seen_by_base)
                if rel is None:
                    key = 'nofile' if note.startswith('NOFILE') else 'unresolved'
                    stats[key] += 1
                    problems.append((lineno, '%s (cited as `%s`)' % (note, tok)))
                    continue
            lines = read_lines(os.path.join(root, rel), cache)
            if lines is None:
                stats['nofile'] += 1
                problems.append((lineno, 'NOFILE %s' % rel))
                continue
            last_full = rel
            last_full_line = lineno
            seen_by_base[os.path.basename(rel)] = rel
            tags, in_range = [], True
            for a, b in spans(spec):
                if a < 1 or b > len(lines) or b < a:
                    in_range = False
                    stats['range'] += 1
                    problems.append((lineno, 'RANGE %s:%d-%d%s (file has %d lines)'
                                     % (rel, a, b, note, len(lines))))
                    continue
                stats['ok'] += 1
                ids = clause_idents(line, m.start(), m.end())
                if a == b and not re.search(r'[A-Za-z0-9]', lines[a - 1]):
                    tag = 'SUSPECT cited line is blank or punctuation only'
                    stats['suspect'] += 1
                elif not ids:
                    # 分句里没有标识符时，退一步用整行的标识符，只算弱匹配
                    hit = near(lines, a, b, clause_idents(line, 0, len(line), whole=True))
                    if hit:
                        tag = 'MATCH~ %s' % hit
                        stats['weak'] += 1
                    else:
                        tag = 'NOID'
                        stats['noid'] += 1
                else:
                    hit = near(lines, a, b, ids)
                    if hit:
                        tag = 'MATCH %s' % hit
                        stats['match'] += 1
                    else:
                        tag = 'SUSPECT none of [%s] within 3 lines' % ', '.join(ids[:6])
                        stats['suspect'] += 1
                tags.append(tag.split(' ')[0])
                if mode == 'full' or (mode == 'suspects' and not tag.startswith('MATCH')):
                    report.append('card L%d  %s:%d%s%s  [%s]' % (
                        lineno, rel, a, ('-%d' % b) if b != a else '', note, tag))
                    report.extend(show(lines, a, b))
            if mode == 'expand' and in_range and note.startswith(
                    (' (basename', ' (path suffix')):
                edits.setdefault(lineno, []).append(
                    (m.start(1), m.end(1), '%s:%s' % (rel, spec), tok, '/'.join(tags)))

    if mode == 'expand' and edits:
        for lineno in sorted(edits):
            line = text[lineno - 1]
            for start, end, new, old, tagstr in sorted(edits[lineno], reverse=True):
                line = line[:start] + new + line[end:]
                report.append('L%d  `%s` -> `%s`  [%s]' % (lineno, old, new, tagstr))
            text[lineno - 1] = line
        with open(card, 'w', encoding='utf-8') as f:
            f.write('\n'.join(text))

    heads = [l for l in text if re.match(r'^## \d+\.', l)]
    nums = [int(re.match(r'^## (\d+)\.', l).group(1)) for l in heads]
    missing = [n for n in range(1, 9) if n not in nums]
    is_card = re.match(r'^S\d\d-', os.path.basename(card)) is not None
    fences = [i for i, l in enumerate(text) if l.startswith('```')]
    blocks = []
    for i in range(0, len(fences) - 1, 2):
        lang = text[fences[i]][3:].strip() or 'plain'
        blocks.append((lang, fences[i + 1] - fences[i] - 1))
    skipped = sum(1 for l in text if '此节未写入' in l)
    has_src = any('来源笔记' in l for l in text[:8])
    print('=== %s' % os.path.basename(card))
    print('    cites ok=%(ok)d nofile=%(nofile)d range=%(range)d '
          'unresolved=%(unresolved)d | match=%(match)d weak=%(weak)d '
          'suspect=%(suspect)d noid=%(noid)d' % stats)
    print('    lines=%d sections_missing=%s blocks=%s skipped=%d header_src=%s' % (
        len(text), (missing or 'none') if is_card else 'n/a',
        ','.join('%s:%d' % b for b in blocks) or 'none', skipped,
        ('yes' if has_src else 'NO') if is_card else 'n/a'))
    for lineno, p in problems:
        print('    ! L%d %s' % (lineno, p))
        if mode == 'problems':
            print('        > %s' % text[lineno - 1].strip()[:420])
    if mode in ('full', 'suspects', 'expand'):
        print('\n'.join(report))


def main():
    args = sys.argv[1:]
    mode = 'full'
    if args and args[0] in ('--summary', '--problems', '--suspects', '--expand-paths'):
        mode = args[0][2:].split('-')[0]
        args = args[1:]
    if len(args) < 2:
        sys.exit(__doc__)
    root = args[0]
    idx = build_index(root)
    cache = {}
    for card in args[1:]:
        audit(card, root, idx, cache, mode)


if __name__ == '__main__':
    main()
