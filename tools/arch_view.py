#!/usr/bin/env python3
"""arch_view.py — 省着看 Java/Kotlin 源码：去掉注释、import、空行，保留原始行号。

  python3 -I tools/arch_view.py 文件 [文件 ...]         去注释的全文
  python3 -I tools/arch_view.py --sig 文件 [文件 ...]   只看类型声明、方法签名、注解
  python3 -I tools/arch_view.py --doc 文件 [文件 ...]   类型的第一段 Javadoc 加声明

只读，不执行源码树里的任何东西。--sig 用缩进和行尾判断，漏看时回头读原文件。
"""
import re
import sys


def strip(src):
    """去掉注释，保持行数不变。字符串字面量里的 // 和 /* 不动。"""
    pat = re.compile(r'"""[\s\S]*?"""|"(?:\\.|[^"\\\n])*"|\'(?:\\.|[^\'\\\n])*\'|/\*[\s\S]*?\*/|//[^\n]*')
    return pat.sub(lambda m: '\n' * m.group().count('\n') if m.group()[0] == '/' else m.group(), src)


def main(argv):
    mode = next((a for a in argv if a.startswith('--')), '')
    for p in (a for a in argv if not a.startswith('--')):
        src = open(p, encoding='utf-8', errors='replace').read()
        print('=== %s (%d 行)' % (p, src.count('\n')))
        if mode == '--doc':
            m = re.search(r'/\*\*((?:(?!\*/)[\s\S])*)\*/\s*((?:@[^\n]+\n)*[^\n]*\b(?:class|interface|enum|record|object)\b[^\n]*)', src)
            if m:
                doc = re.sub(r'\n\s*\* ?', '\n', m.group(1)).strip().split('\n\n')[0].split('<p>')[0]
                print(' '.join(doc.split())[:500])
                print(m.group(2).strip())
            continue
        for i, l in enumerate(strip(src).split('\n'), 1):
            if not l.strip() or re.match(r'\s*(import|package)\b', l):
                continue
            if mode == '--sig':
                ind = len(l.expandtabs(4)) - len(l.expandtabs(4).lstrip())
                if ind > 8 or l.strip() in '});' or re.match(r'\s*(return|if|for|try|while|throw|else|this|super|switch|case)\b', l):
                    continue
                if ind == 8 and not re.search(r'\b(class|interface|public|protected|abstract|default)\b|@', l):
                    continue
            print('%5d  %s' % (i, l.rstrip().replace('\t', '  ')))


if __name__ == '__main__':
    if len(sys.argv) < 2:
        raise SystemExit(__doc__)
    main(sys.argv[1:])
