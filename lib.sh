# Shared settings and helpers, sourced by every job script (seed.sh, libc.sh, tools/*.sh,
# package.sh) after it sets $ROOT.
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
BOOT=$SRC/cosmocc   # bootstrap toolchain: cosmocc 4.0.2 (fat APE, runs anywhere)
SEED=$O/$ARCH/seed  # stage1 toolchain: GCC 16 + new libc, in cosmocc layout
LTO="-flto=auto -ffat-lto-objects"  # fat objects: LTO stays optional for whoever links them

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
    [ ! -d "$SRC/$n" ] || continue

    set -- $(grep "^$n " "$ROOT/sources.txt")
    mkdir -p "$DL" "$SRC/$n.tmp"
    [ -f "$DL/$n" ] || curl -fL --retry 3 -o "$DL/$n" "$2"
    echo "$3  $DL/$n" | sha256sum -c

    case $2 in
      *.zip) unzip -q -d "$SRC/$n.tmp" "$DL/$n" ;;
      *.pem) cp "$DL/$n" "$SRC/$n.tmp/${2##*/}" ;;
      *) tar -C "$SRC/$n.tmp" --strip-components=1 -xf "$DL/$n" ;;
    esac
    if [ -f "$ROOT/patches/$n.patch" ]; then
      patch -d "$SRC/$n.tmp" -p1 <"$ROOT/patches/$n.patch"
    fi
    mv "$SRC/$n.tmp" "$SRC/$n"
  done
}

# key <file>...: hash of everything a job's output depends on: lib.sh, the given files, and
# the pins and patches/<name>.* of every source in $USES
key() {
  {
    cat "$ROOT/lib.sh" "$@"
    for n in $USES; do
      grep "^$n " "$ROOT/sources.txt"
      cat "$ROOT/patches/$n".* 2>/dev/null || true
    done
  } | sha256sum | cut -d' ' -f1
}

# job <dir> [extra input file...]: (re)create <dir> with the calling script's build(), unless
# it was already built from identical inputs (see key). Strips debug info from its executables
# afterwards: apelink only uses their loadable segments and symbols, so the fat APEs come out
# identical, while the CI artifacts get ~4x smaller. The APE loaders are left as they are.
job() {
  P=$1
  shift
  K=$(key "$0" "$@")
  if [ "$(cat "$P/.key" 2>/dev/null)" = "$K" ]; then
    log "$P is up to date"
    return
  fi

  rm -rf "$P"
  mkdir -p "$P"
  build

  strip=$B/strip  # a copy, since the seed's strip strips itself too
  mkdir -p "$B"
  cp "$SEED/bin/$ARCH-linux-cosmo-strip" "$strip"
  find "$P" -type f ! -name 'ape-*' | while read -r f; do
    if is_exe "$f"; then
      "$strip" --strip-debug "$f"
    fi
  done
  rm "$strip"
  echo "$K" >"$P/.key"
}

# is_exe <file>: is it an ELF executable (not an object file or library)?
is_exe() {
  [ "$(head -c4 "$1")" = "$(printf '\177ELF')" ] &&
    [ "$(od -An -tu2 -j16 -N2 "$1" | tr -d ' ')" = 2 ]
}

# toolchain <dir>: use <dir>'s cosmocc for $ARCH as the host compiler
toolchain() {
  export CC="$1/bin/$ARCH-unknown-cosmo-cc"
  export CXX="$1/bin/$ARCH-unknown-cosmo-c++"
  export AR="$1/bin/$ARCH-unknown-cosmo-ar"
  export NM="$1/bin/$ARCH-unknown-cosmo-nm"
  export RANLIB="$1/bin/$ARCH-linux-cosmo-ranlib"
  export STRIP="$1/bin/$ARCH-unknown-cosmo-strip"
  export LD="$1/bin/$ARCH-linux-cosmo-ld"  # libtool/gettext can't get it from the cosmocc wrapper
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

  # find headers and libraries only in the seed toolchain and this job's deps, never the host's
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

# libc_src: fresh cosmopolitan sources
libc_src() {
  rm -rf "$SRC/cosmopolitan"
  src cosmopolitan
}

# libc_mode <toolchain> <dest> <mode>: build one library mode ("" = default) with <toolchain>'s
# compiler, and install it into <dest>/$ARCH-linux-cosmo/lib/<mode>
libc_mode() {
  m=$ARCH${3:+-$3}
  f="libc/crt/crt.o libc/crt/crtfastmath.o third_party/libcxx/libcxx.a"
  if [ $ARCH = x86_64 ]; then
    f="$f ape/ape.lds ape/ape.o ape/ape-no-modify-self.o ape/ape-copy-self.o"
  else
    f="$f ape/aarch64.lds"
  fi

  log "cosmopolitan libc, ${3:-default} mode ($ARCH)"
  cosmo "$1" m=$m o/$m/cosmopolitan.a $(for x in $f; do echo o/$m/$x; done)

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
    --disable-sim --disable-gprof --disable-gprofng

  # cosmo binaries can't dlopen(), see patches/binutils.lto-plugin.c
  "$CC" $CFLAGS -c -o lto-plugin.o -DBASE_VERSION=\"$(cat "$SRC/gcc/gcc/BASE-VER")\" \
    -I"$SRC/gcc/lto-plugin" -I"$SRC/gcc/include" "$ROOT/patches/binutils.lto-plugin.c"
  make configure-host  # first, so that the plugin object never reaches configure tests
  make LDFLAGS="${LDFLAGS:-} $PWD/lto-plugin.o"
  make install

  # placeholder for bfd's plugin search (ar, nm)
  mkdir -p "$1/lib/bfd-plugins"
  echo "built into ld, ar and nm" >"$1/lib/bfd-plugins/liblto_plugin.so"
}

# build_gcc <prefix> <target>: the C/C++ compiler only; cosmopolitan provides the runtime
build_gcc() {
  configure_ gcc-$2 "$SRC/gcc" $COMMON --prefix="$1" --target="$2" --without-headers \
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

# --- tools --------------------------------------------------------------------------------------

# tool: run a tools/<name>.sh job: its build() builds <name> with the seed toolchain into
# $P=$O/$ARCH/tools/<name> (cosmocc directory layout), with private dependencies in $D
tool() {
  T=$(basename "$0" .sh)
  D=$B/deps-$T
  rm -rf "$D"
  mkdir -p "$D"

  toolchain "$SEED"
  export CFLAGS="-Os $LTO" CXXFLAGS="-Os $LTO" LDFLAGS="-Os $LTO -L$D/lib"
  export CPPFLAGS="-I$D/include" PKG_CONFIG_PATH="$D/lib/pkgconfig" PKG_CONFIG_LIBDIR="$D/lib/pkgconfig"

  log "$T ($ARCH)"
  job "$O/$ARCH/tools/$T" "$SEED/.key"  # a new seed rebuilds every tool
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
  "$SEED/bin/zipobj" -a $ARCH -N usr/share/ssl/cert.pem -o "$D/cacert.o" "$SRC"/cacert/*.pem
}
