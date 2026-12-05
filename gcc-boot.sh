#!/bin/sh
# gcc-boot.sh <target>: the bootstrap GCC, which compiles the libc (libc.sh): GCC and binutils for
# <target> (x86_64 or aarch64), from the shipped GCC's sources and patches, configured by the same
# build_gcc (tools/gcc.inc), so that it generates the same code. The host's compiler (Debian's g++,
# which the gccboot jobs install) builds it as programs of this host: it needs no libc or compiler
# of ours, so an ABI change of the libc can't reach it. Each libc job builds loaders of the other
# target too, so each architecture builds the bootstrap for both targets, as separate jobs.
#
# Its key: this script, tools/gcc.inc and the sources, without lib.sh (KEY_NOLIB): the libc waits
# for this build, which a change of lib.sh alone would otherwise repeat.
ROOT=$(cd "$(dirname "$0")" && pwd)
. "$ROOT/lib.sh"
. "$ROOT/tools/gcc.inc"
. "$ROOT/tools/host-cache.inc"

USES="gcc gmp mpfr mpc binutils"
TARGET=${1:?usage: gcc-boot.sh <x86_64|aarch64>}
case $TARGET in
  x86_64|aarch64) ;;
  *) echo "gcc-boot.sh: no target $TARGET" >&2; exit 1 ;;
esac

build() {
  local t p
  t=$TARGET-linux-cosmo
  src gcc gmp mpfr mpc binutils
  for p in gmp mpfr mpc; do
    ln -sfn ../$p "$SRC/gcc/$p"
  done
  # the host's compiler, flags and search paths: none of the tool jobs'
  unset CPPFLAGS LDFLAGS PKG_CONFIG_PATH PKG_CONFIG_LIBDIR
  export CC=gcc CXX=g++ CFLAGS=-O2 CXXFLAGS=-O2
  if [ -n "${WARM:-}" ]; then
    warm_host gcc "$(command -v gcc)" "$(command -v g++)"
    warm_host_wrap "$(command -v gcc)" "$(command -v g++)"
  fi

  # binutils for <target>, with GCC's LTO plugin built in, as the shipped binutils has it
  # (build_binutils_mc in tools/gcc.sh), for the path that build_gcc installs a placeholder at
  configure_ binutils-boot-$TARGET "$SRC/binutils" $COMMON --prefix="$P" --target=$t \
    --enable-deterministic-archives --enable-plugins --disable-gdb --disable-gdbserver \
    --disable-sim --disable-gprof --disable-gprofng
  $CC $CFLAGS -c -o lto-plugin.o -DBASE_VERSION=\"$(cat "$SRC/gcc/gcc/BASE-VER")\" \
    -I"$SRC/gcc/lto-plugin" -I"$SRC/gcc/include" "$ROOT/patches/binutils/builtin-lto-plugin.c"
  make configure-host
  make LDFLAGS="$PWD/lto-plugin.o"
  make LDFLAGS="$PWD/lto-plugin.o" install
  mkdir -p "$P/lib/bfd-plugins"
  echo "built into ld, ar and nm" >"$P/lib/bfd-plugins/liblto_plugin.so"

  build_gcc "$P" "$t"
  # the build cache stores it for each runner and target: without what the libc's build never
  # runs (lto-dump, the plugin headers), and the programs without their symbols
  rm -rf "$P/bin/$t-lto-dump" "$P"/lib/gcc/$t/*/plugin
  find "$P" -type f -perm -u+x | while read -r p; do
    if [ "$(head -c4 "$p")" = "$(printf '\177ELF')" ]; then
      strip "$p"
    fi
  done
}

KEY_NOLIB=1 job "$O/$ARCH/tools/gcc-$TARGET-boot" "$ROOT/tools/gcc.inc" "$ROOT/tools/host-cache.inc"
