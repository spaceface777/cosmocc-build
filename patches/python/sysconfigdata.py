"""sysconfigdata.py FILE ARCH PREFIX...: make CPython's _sysconfigdata module FILE the bundle's.

It describes the build machine: its compiler and flags under the build's directories (each
PREFIX), and its CPU, ARCH. In the bundle, one interpreter's library serves both CPUs (a fat
package has one zip), so the values that name ARCH name the CPU that it runs on instead, and the
build's paths go: the flags without them, and the bundle's generic commands for the compilers,
which link programs (no shared objects: the interpreter loads no extension modules).
tools/python.sh runs it.
"""
import pprint
import sys

path, arch, prefixes = sys.argv[1], sys.argv[2], sys.argv[3:]
scope = {}
with open(path) as f:
    exec(f.read(), scope)
values = scope["build_time_vars"]

commands = {"CC": "cc", "CXX": "c++", "LINKCC": "cc", "AR": "ar", "LDSHARED": "cc -shared",
            "BLDSHARED": "cc -shared", "LDCXXSHARED": "c++ -shared"}
by_cpu = []
for key, value in values.items():
    if key in commands:
        values[key] = commands[key]
    elif isinstance(value, str):
        if any(p in value for p in prefixes):
            values[key] = " ".join(w for w in value.split() if not any(p in w for p in prefixes))
        if arch in values[key]:
            by_cpu.append(key)

with open(path, "w") as f:
    f.write("# system configuration of the cosmocc bundle's Python (patches/python/sysconfigdata.py)\n")
    f.write("build_time_vars = ")
    pprint.pprint(values, stream=f)
    f.write("\n# the CPU that it runs on, in these values\n")
    f.write("import os as _os\n")
    f.write(f"for _k in {by_cpu!r}:\n")
    f.write(f"    build_time_vars[_k] = build_time_vars[_k].replace({arch!r}, _os.uname().machine)\n")
    f.write("del _os, _k\n")
