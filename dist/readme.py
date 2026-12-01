#!/usr/bin/env python3
# readme.py <README.md> <flavor> <sources.txt>: fit Cosmopolitan's cosmocc README.md (the drivers'
# --help) to this bundle. It describes the fork's own cosmocc package, as upstream's does: its
# compilers' versions, -mdbg, whose debug C library this bundle doesn't ship, and the fat driver
# as cosmocc, which is fatcosmocc here. Each edit must
# find its text, so that a pin whose README changed fails here, rather than shipping stale text.
import re
import sys

readme, flavor, sources = sys.argv[1:]
text = open(readme, encoding='utf-8').read()


def version(name):
    with open(sources, encoding='utf-8') as f:
        for line in f:
            m = re.match(rf'{name}\s+\S*?{name}-(?:project-)?([0-9][0-9.]*?)(?:\.src)?\.tar', line)
            if m:
                return m.group(1)
    sys.exit(f'readme.py: no {name} version in {sources}')


def edit(old, new):
    global text
    if text.count(old) != 1:
        sys.exit(f'readme.py: {readme} no longer has: {old[:60]!r}')
    text = text.replace(old, new)


compilers = {
    'full': f'GCC {version("gcc")}, Clang {version("llvm")}',
    'gcc': f'GCC {version("gcc")}',
    'clang': f'Clang {version("llvm")}',
}[flavor]
edit('This toolchain bundles GCC 14.1.0, Clang 19, Cosmopolitan Libc, LLVM',
     f'This toolchain bundles {compilers}, Cosmopolitan Libc, LLVM')
generic = {
    'full': '`cc`, `c++`, `gcc`, `g++`, `clang` or `clang++`',
    'gcc': '`cc`, `c++`, `gcc` or `g++`',
    'clang': '`cc`, `c++`, `clang` or `clang++`',
}[flavor]
# The fat driver is fatcosmocc (and fatcosmoc++) here: the generic names come first.
edit('Once your toolchain has been extracted, you can compile hello world:',
     f'In this bundle, start with {generic}: they build\n'
     'for the CPU that they run on, and link Actually Portable Executables\n'
     '(`-o NAME.elf` for an ELF). The fat driver, which builds for both CPUs\n'
     'at once, is `fatcosmocc` (and `fatcosmoc++`) in this bundle; this README\n'
     'calls it that too.\n\n'
     'The bundle also has libraries to link with `-lNAME`, for both CPUs: zlib,\n'
     'zstd, liblzma, bzip2, OpenSSL, libcurl, PCRE2, SQLite, libffi, ncurses and\n'
     'libedit. `pkg-config --static --cflags --libs NAME` lists what each needs\n'
     '(`x86_64-unknown-cosmo-pkg-config` and `aarch64-unknown-cosmo-pkg-config`\n'
     'for a given CPU), and never reads the host\'s `.pc` files.\n\n'
     'Once your toolchain has been extracted, you can compile hello world:')
for old, new in [('`cosmocc`', '`fatcosmocc`'), ('bin/cosmocc -o', 'bin/fatcosmocc -o'),
                 ('`cosmocc -', '`fatcosmocc -'), ('"cosmocc ', '"fatcosmocc '),
                 ('"cosmoc++ ', '"fatcosmoc++ '), ('defined by cosmocc:', 'defined by fatcosmocc:')]:
    if old not in text:
        sys.exit(f'readme.py: {readme} no longer has {old!r}')
    text = text.replace(old, new)
edit('included in your `fatcosmocc`\ntoolchain', 'included in your `cosmocc`\ntoolchain')  # the bundle
# the -mdbg bullet, up to the next one
m = re.search(r'^- `-mdbg` may be passed .*?(?=^- `)', text, re.M | re.S)
if not m:
    sys.exit(f'readme.py: {readme} no longer has the -mdbg item')
text = text[:m.start()] + text[m.end():]
if '-mdbg' in text:
    sys.exit(f'readme.py: {readme} mentions -mdbg elsewhere')
open(readme, 'w', encoding='utf-8').write(text)
