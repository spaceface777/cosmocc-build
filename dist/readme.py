#!/usr/bin/env python3
# readme.py <README.md> <flavor> <sources.txt>: fit Cosmopolitan's cosmocc README.md (the drivers'
# --help) to this bundle. It describes the fork's own cosmocc package, as upstream's does: its
# compilers' versions, -mdbg, whose debug C library this bundle doesn't ship, and the fat driver
# as cosmocc, which is fatcosmocc here. Each edit must
# find its text, so that a pin whose README changed fails here, rather than shipping stale text.
import re
import sys
import textwrap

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
# upstream's compilers, whatever their versions: the fork's README follows upstream's
theirs = re.search(r'This toolchain bundles GCC [0-9.]+, Clang [0-9.]+, Cosmopolitan Libc, LLVM', text)
if not theirs:
    sys.exit(f'readme.py: {readme} no longer has the list of bundled compilers')
edit(theirs.group(), f'This toolchain bundles {compilers}, Cosmopolitan Libc, LLVM')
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


def section(title, old, new):
    """Replace the body of the section `## title`, which must still contain old."""
    global text
    m = re.search(rf'^## {re.escape(title)}\n\n(.*?)(?=^## )', text, re.M | re.S)
    if not m or old not in m.group(1):
        sys.exit(f'readme.py: {readme} no longer has the {title} section with: {old[:60]!r}')
    # each paragraph wrapped as upstream's are (72 columns), links whole
    new = '\n\n'.join(textwrap.fill(' '.join(p.split()), 72, break_long_words=False,
                                    break_on_hyphens=False) for p in new.split('\n\n'))
    text = text[:m.start(1)] + new + '\n\n' + text[m.end(1):]


# Upstream's About, Legal and Contact sections describe upstream's own release: its GCC 14
# patches, the superconfigure binaries, its legal terms and its author. This bundle is built
# elsewhere, from other sources.
repo = 'https://github.com/spaceface777/cosmocc-build'
section('About', 'first published at', f"""\
This bundle is built by <{repo}>,
from the commit that `BUILD_INFO` names. Its compilers have `-fportcosmo`, which lets C code `switch
(errno) {{ case EINVAL: ... }}` where constants like `EINVAL` are
linkable symbols: Gautham Venkatasubramanian's GCC changes (ISC license,
<https://github.com/ahgamut/gcc/tree/portcosmo-14.1>) and
superconfigure's Clang changes, which the repository's `patches/gcc` and
`patches/llvm` port to the versions in this bundle.
""")
section('Legal', 'will not be encumbered by the GPL', f"""\
This bundle is made of free software: its compilers, Cosmopolitan Libc,
and the tools and libraries that it bundles. The `LICENSE.*` files in
this directory are the GNU licenses, and `share/licenses/NAME/` has the
license files of each source that the bundle is built from, by its name
in `sources.txt`. The source of everything in the
bundle is the commit of <{repo}> that `BUILD_INFO` names: its `sources.txt` pins each upstream source by URL and SHA-256
(each is also in the repository's release `sources`),
`patches/` holds the changes to them, and its scripts build the bundle.

The programs that you build are not encumbered by the GPL. Where the
bundle has GCC, its intrinsic headers and its profiling runtime (libgcov)
are under the GPL with the GCC Runtime Library Exception; compiler-rt and libc++ under
Apache 2.0 with the LLVM exception. None of them puts conditions on the
programs that you compile. Cosmopolitan Libc is under ISC, MIT, BSD and
similar licenses, and also contains nsync, under Apache 2.0, which the
FSF considers incompatible with GPLv2-only programs. Its copyright
notices are embedded in every program that links it, as `.notice`
strings: view them with `less <bin/foo`. The libraries that you link
with `-lNAME` (zlib, OpenSSL, libcurl, ...) embed no notices: their
licenses, in `share/licenses/`, ask you to distribute their notices with
your programs.
""")
section('Contact', 'jtunney@gmail.com', f"""\
Report problems with this bundle at <{repo}/issues>.
Cosmopolitan Libc is developed at <https://github.com/jart/cosmopolitan>.
""")
open(readme, 'w', encoding='utf-8').write(text)
