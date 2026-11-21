#!/bin/sh
# CPython for the simulator's workflow: a static interpreter, its pure-Python standard library,
# and the pinned packages that west build -b native_sim imports (patches/python/)
ROOT=$(cd "$(dirname "$0")/.." && pwd)
. "$ROOT/lib.sh"

# py-* are the pinned packages. Wheels are zip files; sdists are tarballs.
PACKAGES="py-attrs py-colorama py-docopt py-jsonschema py-jsonschema-specifications py-packaging
  py-pyelftools py-pykwalify py-python-dateutil py-pyyaml py-referencing py-ruamel.yaml
  py-typing-extensions py-west"
USES="python zlib $(echo $PACKAGES)"

PYV=3.15

# wheel <name>: download and verify a pinned wheel (src() only unpacks tarballs and .zip files)
wheel() {
  set -- $(grep "^$1 " "$ROOT/sources.txt")
  mkdir -p "$DL"
  [ -f "$DL/$1" ] || curl -fL --retry 3 -o "$DL/$1" "$2"
  echo "$3  $DL/$1" | sha256sum -c
  unzip -qo -d "$SITE" "$DL/$1" -x '*.dist-info/RECORD'
}

build() {
  src zlib
  rm -rf "$B/zlib"
  mkdir -p "$B/zlib"
  cd "$B/zlib"
  "$SRC/zlib/configure" --static --prefix="$D"
  make install

  # Every extension module is linked in: the interpreter can't load shared objects. The prefix is
  # /zip, so that the standard library is found inside the executable. xxlimited, an example of
  # the limited API, can only be a shared object. OPT replaces CPython's "-g -O3": $CFLAGS has
  # the tool flags. MACHDEP names the platform: sys.platform is "cosmo" on every system (NOTES.md).
  # --enable-optimizations is upstream's PGO build: make builds an instrumented interpreter, runs
  # the PGO task (a subset of the test suite; a failure stops the build) and rebuilds with the
  # profile, which the seed's llvm-profdata merges for clang. LTO comes from $CFLAGS, not
  # --with-lto, which adds its own -flto flags.
  # The PGO task is upstream's whole one. 3 of its tests fail for known reasons of Cosmopolitan's
  # or of this bundle's (NOTES.md), so it passes with at most 3 failing tests (FAIL or ERROR, one
  # test can report several), and the summary must exist: a crashed interpreter has none.
  src python
  PROFILE_TASK="-m test --pgo --timeout=\$(TESTTIMEOUT) 2>&1 | tee pgo-task.log; \
grep -q '^Total tests:' pgo-task.log && \
test \$\$(grep -E '^(FAIL|ERROR): ' pgo-task.log | sort -u | wc -l) -le 3" \
  LLVM_PROFDATA="$SEED/bin/llvm-profdata" MACHDEP=cosmo OPT=-DNDEBUG MODULE_BUILDTYPE=static \
    py_cv_module_xxlimited=n/a py_cv_module_xxlimited_35=n/a \
    configure_ python "$SRC/python" --prefix=/zip --disable-shared \
    --enable-optimizations \
    --without-ensurepip --disable-test-modules --without-static-libpython \
    --with-tzpath=/zip/usr/share/zoneinfo
  make
  rm -rf "$B/python-root"
  make install DESTDIR="$B/python-root" COMPILEALL_OPTS=-j1  # see the -j note below

  mkdir -p "$P/bin" "$P/lib"
  cp "$B/python-root/zip/bin/python$PYV" "$P/bin/python"
  ln -s python "$P/bin/python3"  # the alias manifest takes it over (dist/layout.sh)
  # public commands for modules: west, and any alias of it that patches/python/launcher.c lists
  $CC $CFLAGS $LDFLAGS -o "$P/bin/west" "$ROOT/patches/python/launcher.c"
  cp -R "$B/python-root/zip/lib/python$PYV" "$P/lib/"
  L=$P/lib/python$PYV
  rm -rf "$L"/config-* "$L"/test "$L"/idlelib "$L"/tkinter "$L"/turtledemo "$L"/ensurepip \
    "$L"/lib2to3 "$L"/pydoc_data "$L"/turtle.py
  find "$L" -name tests -type d -prune -exec rm -rf {} +
  mkdir -p "$L/lib-dynload"  # getpath's exec_prefix landmark

  SITE=$L/site-packages
  for n in $PACKAGES; do
    case $n in
      py-pyyaml)  # PyYAML's pure-Python lib: no libyaml, so no compiled loader
        src "$n"
        cp -R "$SRC/$n/lib/yaml" "$SITE/" ;;
      py-docopt)
        src "$n"
        cp "$SRC/$n/docopt.py" "$SITE/" ;;
      *) wheel "$n" ;;
    esac
  done
  cp "$ROOT/patches/python/rpds.py" "$SITE/"
  find "$SITE" -name tests -type d -prune -exec rm -rf {} +

  # The library is read-only in the executable's zip, whose timestamps don't match the sources',
  # so the bytecode is never checked against them. No -j: it needs os.sysconf("SC_SEM_NSEMS_MAX"),
  # which fails with EINVAL on Cosmopolitan. -f: the interpreter's own startup imports (encodings,
  # re, enum, ...) write timestamp .pyc files (the job's time) before compileall runs, which it
  # would otherwise take as up to date: the packages differed in them from build to build.
  find "$L" -name '*.pyc' -delete
  "$P/bin/python" -m compileall -q -f -o 0 --invalidation-mode unchecked-hash \
    -s "$P" -p /zip "$L"
}

tool
