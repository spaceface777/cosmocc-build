#!/usr/bin/env python3
# gcc-intrinsics.py <dir> <gcc include dir>: replace Cosmopolitan's vendored GCC intrinsic
# headers in <dir> (third_party/aarch64 or third_party/intel, of a source tree or a toolchain's
# include/) with those of the GCC whose own headers are in <gcc include dir>
# (lib/gcc/<target>/<version>/include), as the fork's third_party/*/upgrade.sh imports them:
# <name>.h as <name>.internal.h, its includes of the other intrinsic headers as
# "third_party/<arch>/<name>.internal.h", and the whole guarded by the architecture. Cosmo's
# vendored copies are GCC 14's, whose arm_neon.h, for one, calls builtins that later GCCs lack.
# The intrinsic headers that the new ones include but cosmo has none of (a later GCC's new ones)
# come along. A vendored header that the GCC no longer has stays, unused by the new ones.
# (clang's: lib.sh, clang_intrinsics.)
import os
import re
import sys

dest, gcc = sys.argv[1], sys.argv[2]
arch = os.path.basename(os.path.normpath(dest))  # aarch64 or intel
guard = {"aarch64": "__aarch64__", "intel": "__x86_64__"}[arch]


def intrinsic(name):  # an intrinsic header's name (not the C library's, which cosmo has)
    if arch == "aarch64":
        return name.startswith("arm_")
    return "intrin" in name or name == "mm_malloc"


include = re.compile(r'^(\s*#\s*include\s*)[<"]([^>"]+)\.h[>"]', re.M)
have = {f[: -len(".h")] for f in os.listdir(gcc) if f.endswith(".h")}
todo = [f[: -len(".internal.h")] for f in os.listdir(dest) if f.endswith(".internal.h")]
todo = [n for n in todo if n in have]
done = set()
while todo:
    name = todo.pop()
    if name in done:
        continue
    done.add(name)
    with open(os.path.join(gcc, name + ".h"), encoding="utf-8") as f:
        text = f.read()

    def rewrite(m):
        n = m.group(2)
        if n in have and intrinsic(n):
            todo.append(n)
            return '%s"third_party/%s/%s.internal.h"' % (m.group(1), arch, n)
        return m.group(0)

    text = include.sub(rewrite, text)
    with open(os.path.join(dest, name + ".internal.h"), "w", encoding="utf-8") as f:
        f.write("#if defined(%s) && !(__ASSEMBLER__ + __LINKER__ + 0)\n" % guard)
        f.write(text)
        f.write("\n#endif\n")
print("gcc-intrinsics: %d headers in %s from %s" % (len(done), dest, gcc))
