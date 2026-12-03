#!/bin/sh
# CPython for the simulator's workflow: a static interpreter, with the standard library's
# extension modules built in (the deps job's OpenSSL, bzip2, SQLite, libffi, ncurses and
# libedit; libmpdec, CPython's own), its pure-Python standard library with ensurepip, so that a
# venv gets pip, and the pinned packages that west build -b native_sim imports (patches/python/).
# Without: tkinter (Tcl/Tk, X11), dbm.gnu (gdbm), _uuid (libuuid: uuid falls back to Python).
ROOT=$(cd "$(dirname "$0")/.." && pwd)
. "$ROOT/lib.sh"

# py-* are the pinned packages. Wheels are zip files; sdists are tarballs.
PACKAGES="py-attrs py-colorama py-docopt py-jsonschema py-jsonschema-specifications py-packaging
  py-pyelftools py-pykwalify py-python-dateutil py-pyyaml py-referencing py-ruamel.yaml
  py-typing-extensions py-west"
USES="python cacert $(echo $PACKAGES)"
NEEDS="deps pkgconf"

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
  local n
  deps_use
  dep_cacert  # Mozilla's CA bundle, /zip/usr/share/ssl/cert.pem, OpenSSL's default for ssl

  # Link extensions statically and find the library in /zip. Run CPython's
  # PGO task and require a test summary. NOTES.md lists the three allowed failures.
  # Find the libraries with our pkgconf, statically: libedit's ncursesw is in its
  # Requires.private.
  src python
  PROFILE_TASK="-m test --pgo --timeout=\$(TESTTIMEOUT) 2>&1 | tee pgo-task.log; \
grep -q '^Total tests:' pgo-task.log && \
test \$\$(grep -E '^(FAIL|ERROR): ' pgo-task.log | sort -u | wc -l) -le 3" \
  PKG_CONFIG="$O/$ARCH/tools/pkgconf/bin/pkgconf --static --define-prefix" \
    LIBS="$D/cacert.o" LLVM_PROFDATA="$SEED/bin/llvm-profdata" MACHDEP=cosmo OPT=-DNDEBUG \
    MODULE_BUILDTYPE=static \
    py_cv_module_xxlimited=n/a py_cv_module_xxlimited_35=n/a \
    configure_ python "$SRC/python" --prefix=/zip --disable-shared \
    --enable-optimizations \
    --without-ensurepip --disable-test-modules --without-static-libpython \
    --with-openssl="$D" --with-openssl-rpath=no --without-system-libmpdec --with-readline=editline \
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
  rm -rf "$L"/config-* "$L"/test "$L"/idlelib "$L"/tkinter "$L"/turtledemo \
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

  # Python's license asks a derivative work for "a brief summary of the changes made to Python":
  # the patches' subjects, and what this job removes and adds
  mkdir -p "$P/share/licenses/python"
  { echo "The changes to python.org's Python, of the version that sources.txt pins:"
    sed -n 's/^Subject: /- /p' "$ROOT"/patches/python/*.patch
    echo "- Without its tests, idlelib, tkinter, turtledemo, lib2to3 and pydoc_data."
    echo "- With pure-Python packages for West, and rpds.py, a pure-Python rpds-py."
    echo "- Its library and extension modules are built into the executable."
  } >"$P/share/licenses/python/CHANGES"

  # The build machine's configuration, for sysconfig: without the build's paths, and for the
  # CPU that it runs on (patches/python/sysconfigdata.py)
  "$P/bin/python" "$ROOT/patches/python/sysconfigdata.py" "$L/_sysconfigdata__cosmo_.py" "$ARCH" \
    "$O" "$SRC" "$ROOT"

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
