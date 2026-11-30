#!/usr/bin/env python3
# lint-sh.py [--report] <script>...: shell functions must declare their lowercase variables local.
#
# The pipeline's scripts call each other's functions, and a POSIX shell's variables are global: a
# function that sets a lowercase name changes its caller's variable of that name (build_binutils_mc's
# loop over targets once set build()'s target). So, in a function whose body is { ... }, every
# lowercase variable that it assigns (NAME=..., for NAME in, read NAME) must be declared local
# there; UPPERCASE names are the globals and the environment (B, CFLAGS, KEY_FILES), which a
# function may set for its callers. A function whose body is ( ... ) runs in a subshell, and sets
# nothing of its caller's; nor does a $(...) within a body. An assignment before a command
# (NAME=value command) is that command's. dash's local, as bash's, is dynamic: a function's
# callees see its locals, so only values that a function hands back to its caller must be global.
#
# With no scripts, it checks every *.sh of the repository but dist/install.sh, which runs on users'
# shells (some of which, as ksh93, lack local). ci.sh plan runs it first of all.
#
# --report adds, for each finding, the callers (functions, or a script's top level) that read the
# name: a value that the function may hand back, which an UPPERCASE name must carry instead.
import os
import re
import sys

FUNC = re.compile(r'^(\s*)([A-Za-z_][A-Za-z0-9_]*)\(\)\s*([{(])\s*(.*)$')
LOWER = re.compile(r'[a-z_][a-z0-9_]*$')
ASSIGNMENT = re.compile(r'([A-Za-z_][A-Za-z0-9_]*)\+?=')
HEREDOC = re.compile(r"<<(-?)\s*(['\"]?)([A-Za-z_]+)\2")
RESERVED = {'!', 'if', 'then', 'elif', 'else', 'do', 'while', 'until', 'time', '{'}


def skip(text, i, close):
    """The index after the <close> that ends the group which starts at <i>, past quotes and
    nested groups."""
    while i < len(text):
        c = text[i]
        if c == '\\':
            i += 2
        elif c == close:
            return i + 1
        elif c == "'" and close != '"':
            i = text.find("'", i + 1) + 1 or len(text)
        elif c == '"' and close != '"':
            i = skip(text, i + 1, '"')
        elif c == '`' and close != '`':
            i = skip(text, i + 1, '`')
        elif text.startswith('$(', i):
            i = skip(text, i + 2, ')')
        elif text.startswith('${', i):
            i = skip(text, i + 2, '}')
        elif c == '(' and close == ')':
            i = skip(text, i + 1, ')')
        else:
            i += 1
    return i


def statements(text):
    """The simple commands of <text>, each a list of its words."""
    out, words, word = [], [], None
    i = 0

    def end_word():
        nonlocal word
        if word is not None:
            words.append(word)
            word = None

    def end_statement():
        nonlocal words
        end_word()
        if words:
            out.append(words)
        words = []

    while i < len(text):
        c = text[i]
        if c == '\\' and text[i + 1:i + 2] == '\n':
            i += 2
            continue
        if c in ' \t':
            end_word()
            i += 1
        elif c == '#' and word is None:
            i = text.find('\n', i)
            if i < 0:
                break
        elif c in '\n;&|()' or (c in '{}' and word is None and text[i + 1:i + 2] in ('', ' ', '\t',
                                                                                 '\n', ';', ')')):
            end_statement()  # (a brace is a group's only as a word of its own)
            i += 1
        else:
            j = i
            if c == '\\':
                j = i + 2
            elif c == "'":
                j = text.find("'", i + 1) + 1 or len(text)
            elif c == '"':
                j = skip(text, i + 1, '"')
            elif c == '`':
                j = skip(text, i + 1, '`')
            elif text.startswith('$(', i):
                j = skip(text, i + 2, ')')
            elif text.startswith('${', i):
                j = skip(text, i + 2, '}')
            else:
                j = i + 1
            word = (word or '') + text[i:j]
            i = j
    end_statement()
    return out


def body_text(lines, first, last):
    """Lines first..last as one text, without heredocs' bodies; for a one-line function, the
    text between its braces."""
    if first == last:
        rest = FUNC.match(lines[first]).group(4).rstrip()
        return rest[:-1] if rest.endswith(('}', ')')) else rest
    kept, heredoc = [], None
    for n in range(first + 1, last):
        line = lines[n]
        if heredoc:
            if (line.lstrip('\t') if heredoc[0] else line) == heredoc[1]:
                heredoc = None
            continue
        kept.append(line)
        for m in HEREDOC.finditer(line):
            heredoc = (m.group(1), m.group(3))
    return '\n'.join(kept)


def functions(lines):
    """(name, body kind, first line, last line) of each function."""
    found = []
    i = 0
    while i < len(lines):
        m = FUNC.match(lines[i])
        if not m:
            i += 1
            continue
        indent, name, kind, rest = m.groups()
        close = '}' if kind == '{' else ')'
        if rest.strip() and rest.rstrip().endswith(close):  # one line: f() { ...; }
            found.append((name, kind, i, i))
            i += 1
            continue
        end, heredoc = i + 1, None
        while end < len(lines):
            line = lines[end]
            if heredoc:
                if (line.lstrip('\t') if heredoc[0] else line) == heredoc[1]:
                    heredoc = None
            elif re.match(r'^' + re.escape(indent) + re.escape(close) + r'\s*(#.*)?$', line):
                break
            else:
                for h in HEREDOC.finditer(line):
                    heredoc = (h.group(1), h.group(3))
            end += 1
        found.append((name, kind, i, end))
        i = end + 1
    return found


def assigned(text):
    """The lowercase variables that <text> assigns, and those that it declares local."""
    names, local = [], set()
    for words in statements(text):
        while words and words[0] in RESERVED:
            words = words[1:]
        if not words:
            continue
        first = words[0]
        if first == 'local':
            local.update(w.split('=', 1)[0] for w in words[1:])
            continue
        if first in ('export', 'readonly'):
            new = [w.split('=', 1)[0] for w in words[1:] if not w.startswith('-')]
            names += [n for n in new if '=' in ''.join(words) and LOWER.match(n)]
            continue
        if first == 'for' and len(words) > 1:
            names.append(words[1])
            continue
        if first == 'read':
            names += [w for w in words[1:] if LOWER.match(w)]
            continue
        lead = []
        for w in words:
            m = ASSIGNMENT.match(w)
            if not m:
                break
            lead.append(m.group(1))
        if len(lead) == len(words):  # only assignments: the shell's own
            names += lead
    return [n for n in dict.fromkeys(names) if LOWER.match(n)], local


def main(argv):
    report = argv[:1] == ['--report']
    paths = argv[1:] if report else argv
    if not paths:
        root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
        for d, subdirs, files in os.walk(root):
            subdirs[:] = [x for x in subdirs if not x.startswith('.') or x == '.github']
            paths += [os.path.relpath(os.path.join(d, f)) for f in files if f.endswith('.sh')]
        paths = sorted(p for p in paths if not p.endswith(os.path.join('dist', 'install.sh')))
    texts = {p: open(p, encoding='utf-8').read().split('\n') for p in paths}
    spans = {p: functions(l) for p, l in texts.items()}
    bad = 0
    for path, lines in texts.items():
        for name, kind, first, last in spans[path]:
            if kind == '(':
                continue
            names, local = assigned(body_text(lines, first, last))
            for v in names:
                if v in local:
                    continue
                bad += 1
                where = ''
                if report:
                    use = re.compile(r'\$\{?' + v + r'\b')
                    call = re.compile(r'(?:^|[\s;&|(`])' + re.escape(name) + r'(?:\s|;|$|\))', re.M)
                    readers = set()
                    for p2, l2 in texts.items():
                        inside = set()
                        for f, k, a, b in spans[p2]:
                            inside.update(range(a, b + 1))
                            t = body_text(l2, a, b)
                            if f != name and call.search(t) and use.search(t):
                                readers.add('%s:%s' % (p2.split('/')[-1], f))
                        top = '\n'.join(l2[i] for i in range(len(l2)) if i not in inside)
                        if call.search(top) and use.search(top):
                            readers.add('%s:<top>' % p2.split('/')[-1])
                    where = '  caller reads it: ' + ' '.join(sorted(readers)) if readers else ''
                print('%s:%d: %s: %s is not local%s' % (path, first + 1, name, v, where))
    return 1 if bad else 0


sys.exit(main(sys.argv[1:]))
