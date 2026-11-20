# Shared settings and helpers, sourced by every job script (libc.sh, tools/*.sh, package.sh) after
# it sets $ROOT.
#
# Every job builds the slice for the host architecture (ARCH=x86_64|aarch64) under $O, and
# skips its work when its output's .key file says it was built from identical inputs.
set -eu

ARCH=${ARCH:-$(uname -m)}
[ "$ARCH" != arm64 ] || ARCH=aarch64
O=${O:-$ROOT/o}
DL=$O/dl
SRC=$O/src
B=$O/$ARCH/build
BOOT=$SRC/cosmocc  # cosmocc 4.0.2 (fat APE, runs anywhere): its GCC 14 builds the libc
LIBC=$O/$ARCH/libc  # the libc job's output: this pipeline's libc, headers and cosmo tools
SEED=$B/seed       # the tool jobs' compiler: the pinned seed release with $LIBC (seed_toolchain)
LTO="-flto=thin"   # tool objects are linked with ThinLTO

# Tool executables use -Os with cosmo's normal libc, not tiny mode's, so that they have --strace,
# and with patchable function entries, which the driver leaves out at -Os, so that they have
# --ftrace (NOTES.md, "Tools with --strace and --ftrace"). Shipped runtime libraries use their
# own per-mode flags; default mode keeps -g.
case $ARCH in
  x86_64) TOOLFLAGS="-Os -fpatchable-function-entry=18,16" ;;
  *) TOOLFLAGS="-Os -fpatchable-function-entry=7,6" ;;
esac

# make -s: CI logs are capped at 4 MB, so show warnings, errors and progress, not every command
export LC_ALL=C SOURCE_DATE_EPOCH=0 MAKEINFO=true
export MAKEFLAGS="-j${J:-$(nproc)} -s"

log() {
  printf '\033[1m== %s\033[0m\n' "$*"
}

# src <name>...: download, verify, unpack and patch sources into $SRC/<name> (once)
src() {
  for n; do
    case " $USES " in
      *" $n "*) ;;
      *) echo "src: '$n' must be listed in USES (it's part of the cache key)" >&2; exit 1 ;;
    esac
    source_key=$(USES="$n" key)
    [ "$(cat "$SRC/$n/.source-key" 2>/dev/null)" != "$source_key" ] || continue

    set -- $(grep "^$n " "$ROOT/sources.txt")
    rm -rf "$SRC/$n.tmp"
    mkdir -p "$DL" "$SRC/$n.tmp"
    if ! echo "$3  $DL/$n" | sha256sum -c >/dev/null 2>&1; then
      curl -fL --retry 3 -o "$DL/$n.tmp" "$2"
      echo "$3  $DL/$n.tmp" | sha256sum -c
      mv "$DL/$n.tmp" "$DL/$n"
    fi
    echo "$3  $DL/$n" | sha256sum -c

    case $2 in
      *.zip) unzip -q -d "$SRC/$n.tmp" "$DL/$n" ;;
      *.pem) cp "$DL/$n" "$SRC/$n.tmp/${2##*/}" ;;
      https://data.iana.org/*) tar -C "$SRC/$n.tmp" -xf "$DL/$n" ;;  # no top-level directory
      *) tar -C "$SRC/$n.tmp" --strip-components=1 -xf "$DL/$n" ;;
    esac
    for source_patch in "$ROOT/patches/$n"/*.patch; do
      if [ -f "$source_patch" ]; then
        patch -d "$SRC/$n.tmp" -p1 <"$source_patch"
      fi
    done
    echo "$source_key" >"$SRC/$n.tmp/.source-key"
    rm -rf "$SRC/$n"
    mv "$SRC/$n.tmp" "$SRC/$n"
  done
}

# key <file>...: hash of everything a job's output depends on: lib.sh, the given files, and
# the pins and the patch series and sidecars of every source in $USES
key() (
  key_input=$(mktemp)
  trap 'rm -f "$key_input"' EXIT
  cat "$ROOT/lib.sh" "$@" >"$key_input" || exit 1
  for n in $USES; do
    grep "^$n " "$ROOT/sources.txt" >>"$key_input" || exit 1
    for source_file in "$ROOT/patches/$n"/*; do
      if [ -f "$source_file" ]; then
        cat "$source_file" >>"$key_input" || exit 1
      fi
    done
  done
  key_sum=$(sha256sum "$key_input") || exit 1
  printf '%s\n' "${key_sum%% *}"
)

# job <dir> [extra input file...]: (re)create <dir> with the calling script's build() (after
# $SETUP, if set), unless it was already built from identical inputs (see key). KEY_ONLY=1
# writes <dir>/.key and builds nothing (ci.sh plans the pipeline with it).
job() {
  P=$1
  shift
  K=$(key "$0" "$@")
  if [ -n "${KEY_ONLY:-}" ]; then
    mkdir -p "$P"
    echo "$K" >"$P/.key"
    return
  fi
  if [ "$(cat "$P/.key" 2>/dev/null)" = "$K" ]; then
    log "$P is up to date"
    return
  fi

  rm -rf "$P"
  mkdir -p "$P"
  ${SETUP:-true}
  build
  echo "$K" >"$P/.key"
}

# toolchain <dir>: use <dir>'s cosmocc for $ARCH as the host compiler
toolchain() {
  export CC="$1/bin/$ARCH-unknown-cosmo-cc"
  export CXX="$1/bin/$ARCH-unknown-cosmo-c++"
  export AR="$1/bin/$ARCH-unknown-cosmo-ar"
  export NM="$1/bin/$ARCH-unknown-cosmo-nm"
  export RANLIB="$1/bin/$ARCH-unknown-cosmo-ranlib"
  export STRIP="$1/bin/$ARCH-unknown-cosmo-strip"
  export LD="$1/bin/$ARCH-unknown-cosmo-ld"  # libtool/gettext can't get it from the cosmocc wrapper
}

# is_ape <file>: is it an APE program?
is_ape() {
  case "$(head -c6 "$1")" in
    MZ*|jartsr|APEDBG) return 0 ;;
    *) return 1 ;;
  esac
}

# seed_toolchain <dir>: the tool jobs' compiler in <dir>: the pinned seed release for $ARCH
# (sources.txt, seed-$ARCH: a native package of an earlier release, never pruned; NOTES.md, "The
# pinned seed release"), with this pipeline's libc, headers and cosmo tools ($LIBC) in place of
# its own. Its aliases come from its installer, as on any install. Its programs become native
# ELF executables (assimilate), which execve() runs without binfmt_misc: posix_spawn(), as ninja
# and cmake use it, doesn't fall back to sh for an APE's shell script the way execvp() does.
seed_toolchain() {
  src seed-$ARCH
  rm -rf "$1"
  cp -a "$SRC/seed-$ARCH" "$1"
  "$1/bin/ape-$ARCH.elf" "$1/bin/cosmocc-env.exe" install --no-home-loader
  "$1/bin/ape-$ARCH.elf" "$1/bin/assimilate" -o "$B/assimilate" "$1/bin/assimilate"
  find "$1" -type f -perm -u+x | sort | while read -r f; do
    if is_ape "$f"; then
      "$B/assimilate" -ec "$f"
    fi
  done

  # the release's libraries for both targets: only this pipeline's, for $ARCH, are to link
  rm -rf "$1/include" "$1"/*-linux-cosmo/lib
  cp -a "$LIBC/." "$1/"
  rm -f "$1/.key"
  clang_intrinsics "$1"
}

# clang_intrinsics <tree>: cosmo vendors an older clang's intrinsics headers
# (third_party/intel/clang, third_party/aarch64/clang), which its <immintrin.h> & co. include
# under __clang__. Give them <tree>'s clang's, with cosmo's rewrite of their #include <x.h> into
# #include "x.h" for the headers beside them.
clang_intrinsics() {
  python3 -I - "$1" <<'PY'
import glob, os, re, sys
out = sys.argv[1]
resource = glob.glob(os.path.join(out, "lib/clang/*/include"))
if len(resource) != 1:
    sys.exit("clang_intrinsics: no single clang resource directory: %r" % resource)
for arch in ("intel", "aarch64"):
    vendored = os.path.join(out, "include/third_party", arch, "clang")
    names = set(os.listdir(vendored))
    for name in sorted(names):
        new = os.path.join(resource[0], name)
        if not os.path.isfile(new):
            continue  # gone from clang (e.g. avx512er): keep the old one
        text = open(new, encoding="utf-8").read()
        text = re.sub(r'#(\s*)include <([^>]+)>',
                      lambda m: '#%sinclude "%s"' % (m.group(1), m.group(2))
                      if m.group(2) in names else m.group(0), text)
        with open(os.path.join(vendored, name), "w", encoding="utf-8") as f:
            f.write(text)
PY
}

# configure_ <name> <srcdir> [args...]: configure out of tree in a fresh $B/<name>, and cd there
configure_() {
  rm -rf "$B/$1"
  mkdir -p "$B/$1"
  cd "$B/$1"

  s=$2
  shift 2
  "$s/configure" --build=$ARCH-linux-gnu "$@"
}

# autotools <name> [configure args...]: configure, build and install source <name>
autotools() {
  n=$1
  shift

  src "$n"
  configure_ "$n" "$SRC/$n" "$@"
  make install
}

# cmake_ <srcdir> [args...]: configure a CMake project in a fresh $B/$T that installs into $P,
# and cd there
cmake_() {
  s=$1
  shift
  rm -rf "$B/$T"

  # find headers and libraries only in the tool jobs' toolchain and deps, never the host's
  cmake -S "$s" -B "$B/$T" -DCMAKE_INSTALL_PREFIX="$P" -DCMAKE_BUILD_TYPE= \
    -DBUILD_SHARED_LIBS=OFF -DCMAKE_FIND_ROOT_PATH="$SEED;$D" \
    -DCMAKE_FIND_ROOT_PATH_MODE_INCLUDE=ONLY -DCMAKE_FIND_ROOT_PATH_MODE_LIBRARY=ONLY \
    -DCMAKE_FIND_ROOT_PATH_MODE_PACKAGE=ONLY "$@"
  cd "$B/$T"
}

# --- cosmopolitan libc ------------------------------------------------------------------------

# cosmo <toolchain> <make target>...: run cosmopolitan's own build with <toolchain>'s compiler.
# V=0 prints one line per build step (full output on failure). Its make would import CFLAGS & co.
# from the environment, overriding cosmo's per-file flags.
cosmo() {
  t=$1
  shift
  env -u CFLAGS -u CXXFLAGS -u CPPFLAGS -u LDFLAGS V=0 "$BOOT/bin/make" -C "$SRC/cosmopolitan" \
    COSMOCC="$BOOT" TOOLCHAIN="$t/bin/$ARCH-linux-cosmo-" CONFIG_TARGET_ARCH= CCFLAGS=-Wno-error "$@"
}

# libc_src: fresh cosmopolitan sources, with current time zone data
libc_src() {
  rm -rf "$SRC/cosmopolitan"
  src cosmopolitan
  tz_zoneinfo
}

# tz_zoneinfo: cosmopolitan's zone files, which programs embed as /zip/usr/share/zoneinfo, are a
# subset of tzdata 2022 (NOTES.md). Compile the pinned tzdata with its own release's zic, built by
# the bootstrap compiler, install every zone and link, and list them all for cosmo's build
# (patches/cosmopolitan/0023): third_party/tz/zoneinfo.mk embeds them, and zoneinfo.inc yoinks
# them into every program that uses localtime().
tz_zoneinfo() {
  src tzcode tzdata
  rm -rf "$B/tz"
  mkdir -p "$B/tz/out"
  cp -R "$SRC/tzcode/." "$SRC/tzdata/." "$B/tz/"
  # cosmo has mempcpy(), which tzcode would otherwise define itself
  make -C "$B/tz" CC="$BOOT/bin/$ARCH-unknown-cosmo-cc" CFLAGS="-Os -DHAVE_MEMPCPY=1" \
    CPPFLAGS= LDFLAGS= zic
  (cd "$B/tz" && ./zic -b slim -d out africa antarctica asia australasia europe northamerica \
    southamerica etcetera backward factory)

  c=$SRC/cosmopolitan
  rm -rf "$c/usr/share/zoneinfo"
  cp -RL "$B/tz/out" "$c/usr/share/zoneinfo"  # links as files: zip entries can't link
  { echo usr/share/zoneinfo/
    (cd "$c" && find usr/share/zoneinfo -mindepth 1 \( -type d -printf '%p/\n' -o -printf '%p\n' \)) |
      sort
  } >"$B/tz/list"
  { echo 'LIBC_TIME_ZONEINFOS := \'
    sed -e 's/^/\t/' -e '$!s/$/ \\/' "$B/tz/list"
  } >"$c/third_party/tz/zoneinfo.mk"
  sed 's/.*/__static_yoink("&");/' "$B/tz/list" >"$c/third_party/tz/zoneinfo.inc"
}

# libc_mode <toolchain> <dest> <mode> [fixupobj]: build one library mode ("" = default) and
# install it into <dest>/$ARCH-linux-cosmo/lib/<mode>. The toolchain's fixupobj has the
# x86-64 IFUNC relocation fix for lld (patches/cosmopolitan/0027).
libc_mode() {
  m=$ARCH${3:+-$3}
  f="libc/crt/crt.o libc/crt/crtfastmath.o third_party/libcxx/libcxx.a"
  if [ $ARCH = x86_64 ]; then
    f="$f ape/ape.lds ape/ape.o ape/ape-no-modify-self.o ape/ape-copy-self.o"
  else
    f="$f ape/aarch64.lds"
  fi

  log "cosmopolitan libc, ${3:-default} mode ($ARCH)"
  cosmo "$1" m=$m FIXUPOBJ="${4:-$1/bin/fixupobj}" o/$m/cosmopolitan.a $(for x in $f; do echo o/$m/$x; done)

  L=$2/$ARCH-linux-cosmo/lib/$3
  mkdir -p "$L"
  cp -f "$SRC/cosmopolitan/o/$m/cosmopolitan.a" "$L/libcosmo.a"
  for x in $f; do
    cp -f "$SRC/cosmopolitan/o/$m/$x" "$L/"
  done
}

# --- binutils and gcc -------------------------------------------------------------------------

COMMON="--disable-nls --disable-werror --disable-shared --enable-static"

# build_binutils <prefix> <target>: binutils with GCC's LTO plugin linked in statically
build_binutils() {
  configure_ binutils-$2 "$SRC/binutils" $COMMON --prefix="$1" --target="$2" \
    --enable-deterministic-archives --enable-plugins --disable-gdb --disable-gdbserver \
    --disable-sim --disable-gprof --disable-gprofng \
    --without-mmap  # bfd maps sections at page-size offsets, which fails on Windows (NOTES.md)

  # cosmo binaries can't dlopen(), see patches/binutils/builtin-lto-plugin.c
  $CC $CFLAGS -c -o lto-plugin.o -DBASE_VERSION=\"$(cat "$SRC/gcc/gcc/BASE-VER")\" \
    -I"$SRC/gcc/lto-plugin" -I"$SRC/gcc/include" "$ROOT/patches/binutils/builtin-lto-plugin.c"
  make configure-host  # first, so that the plugin object never reaches configure tests
  make LDFLAGS="${LDFLAGS:-} $PWD/lto-plugin.o"
  make install

  # placeholder for bfd's plugin search (ar, nm)
  mkdir -p "$1/lib/bfd-plugins"
  echo "built into ld, ar and nm" >"$1/lib/bfd-plugins/liblto_plugin.so"
}

# build_gcc <prefix> <target>: the C/C++ compiler only; cosmopolitan provides the runtime.
# --with-specs: since GCC 15, `= {0}` sets only the first member of a union, not the whole union
# as before. Cosmopolitan and the ports are written for the old rule: default to it, for every
# compile with this gcc, unless the command line chooses (NOTES.md, "Unions initialized with {0}").
build_gcc() {
  configure_ gcc-$2 "$SRC/gcc" $COMMON --prefix="$1" --target="$2" --without-headers \
    --with-specs='%{!fzero-init-padding-bits=*:-fzero-init-padding-bits=unions}' \
    --enable-languages=c,c++ --disable-bootstrap --disable-multilib --disable-libstdcxx \
    --disable-libsanitizer --disable-libgomp --disable-libatomic --disable-libssp \
    --disable-libquadmath --disable-libitm --disable-libvtv --disable-decimal-float \
    --disable-fixed-point --enable-initfini-array --enable-tls --with-gnu-as --with-gnu-ld \
    --enable-gnu-indirect-function --enable-link-serialization \
    --enable-linker-plugin-configure-flags=--disable-shared  # cosmo can't build liblto_plugin.so

  # gcc/configure enables the linker plugin only if it sees a (shared) liblto_plugin.la
  mkdir -p gcc
  echo "# placeholder: the plugin is linked into ld" >gcc/liblto_plugin.la

  make all-gcc
  make install-gcc
  cp gcc/liblto_plugin.la "$1/libexec/gcc/$2/$(cat "$SRC/gcc/gcc/BASE-VER")/liblto_plugin.so"
}

# build_libgcov <prefix> <target> <cc>: the profiling runtime only, in build_gcc's build directory,
# compiled by <cc>, a cosmocc driver for <target> with Cosmopolitan's headers. --without-headers
# compiles libgcov to nothing, unless INHIBIT_LIBC_CFLAGS is empty (NOTES.md, PGO).
build_libgcov() {
  cd "$B/gcc-$2"
  PATH="$1/bin:$PATH" make configure-target-libgcc
  # GCC's headers need C23. This flag overrides the wrapper's default.
  make -C "$2/libgcc" libgcov.a CC="$3 -std=gnu23" INHIBIT_LIBC_CFLAGS= \
    AR="$1/bin/$2-ar" RANLIB="$1/bin/$2-ranlib"
  cp "$2/libgcc/libgcov.a" "$1/$2/lib/"
}

# --- tools --------------------------------------------------------------------------------------

# tool: run a tools/<name>.sh job: its build() builds <name> with the seed toolchain into
# $P=$O/$ARCH/tools/<name> (cosmocc directory layout), with private dependencies in $D. The key
# covers the pinned seed release (USES) and the libc: a new one of either rebuilds every tool.
tool() {
  T=$(basename "$0" .sh)
  D=$B/deps-$T
  USES="$USES seed-$ARCH"

  toolchain "$SEED"
  export CFLAGS="$TOOLFLAGS $LTO" CXXFLAGS="$TOOLFLAGS $LTO" LDFLAGS="$TOOLFLAGS $LTO -L$D/lib"
  export CPPFLAGS="-I$D/include" PKG_CONFIG_PATH="$D/lib/pkgconfig" PKG_CONFIG_LIBDIR="$D/lib/pkgconfig"

  log "$T ($ARCH)"
  SETUP=tool_setup job "$O/$ARCH/tools/$T" "$LIBC/.key"
}

# tool_setup: what a tool job's build() starts from (job runs it first): the toolchain, and an
# empty deps directory
tool_setup() {
  rm -rf "$D"
  mkdir -p "$D"
  seed_toolchain "$SEED"
}

# dep_openssl: static OpenSSL in $D. Its default CA bundle is /zip/usr/share/ssl/cert.pem, i.e.
# inside the executable itself (see dep_cacert); $SSL_CERT_FILE and $SSL_CERT_DIR override it.
dep_openssl() {
  src openssl
  rm -rf "$B/openssl"
  mkdir -p "$B/openssl"
  cd "$B/openssl"

  "$SRC/openssl/Configure" linux-$ARCH no-shared no-asm no-dso no-async no-secure-memory \
    no-tests no-docs --prefix="$D" --libdir=lib --openssldir=/zip/usr/share/ssl
  make install_sw
}

# dep_cacert: $D/cacert.o, which embeds Mozilla's CA bundle (as curl distributes it) as
# /zip/usr/share/ssl/cert.pem in every program it's linked into
dep_cacert() {
  src cacert
  # zipobj takes relative input paths (-N only names the entry): its default-mode build checks
  (cd "$SRC/cacert" && "$SEED/bin/zipobj" -a $ARCH -N usr/share/ssl/cert.pem -o "$D/cacert.o" *.pem)
}
