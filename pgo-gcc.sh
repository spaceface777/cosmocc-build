#!/bin/sh
# Train GCC for this architecture's target, on this architecture: IR PGO with the seed's clang, as
# pgo.sh trains LLVM.
#
#   pgo-gcc.sh instr     the instrumented GCC: $O/$ARCH/tools/gcc-$ARCH-instr (tools/gcc.sh with
#                        GCC_PGO_GENERATE)
#   pgo-gcc.sh profile   the workload with it, its counts merged into the profile
#                        $O/$ARCH/pgo/gcc (gcc.profdata), which both architectures' builds of GCC
#                        for $ARCH use (tools/gcc.sh)
#   pgo-gcc.sh train     both
#
# The workload, first of all, is what GCC is here for: Cosmopolitan's libc, built by cosmo's own
# make as the libc job builds it (lib.sh, cosmo and libc_mode): the default mode, with libcxx (C++),
# and the tiny mode (-Os). Then what a user's builds ask of GCC through its driver
# (dist/cosmocross.c), with its own intrinsic headers (dist/gcc-intrinsics.py): C libraries and programs with their configure scripts and makefiles (zlib,
# zstd, xz, OpenSSL) and C++ with CMake (ninja), at -O2 with LTO in parallel partitions, and one
# debug build (zlib at -O0 -g). The instrumented compiler runs on the target's own architecture,
# so configure runs what it builds.
#
# The profile's key: this script (the workload), its projects' sources, GCC's sources and recipe
# (tools/gcc.sh, tools/gcc.inc), its intrinsic headers and the seed release, whose clang builds the instrumented
# GCC, but not lib.sh, nor the libc's sources: as for LLVM's profile, a new cosmopolitan pin,
# which changes the libc little, keeps the profile. Its weak input: the driver (dist/cosmocross.c)
# and binutils, which the workload runs but which don't decide the code that GCC generates. Where
# only they changed, a branch reuses the stored profile, and the default branch does where a
# maintainer vouches for it (vouch=gcc; ci.sh, resolve), as for LLVM's profile. To train again
# with nothing else changed, bump PROFILE_REV.
set -eu
ROOT=$(cd "$(dirname "$0")" && pwd)
. "$ROOT/lib.sh"
USES="seed-$ARCH gcc gmp mpfr mpc zlib zstd xz openssl ninja"
LIBC_USES="cosmocc cosmopolitan tzcode tzdata"  # the libc's sources: not in the key (above)
PROFILE_REV=1

# The instrumented GCC writes its counts here. The directory is in the binary (and so in its
# key), so that only its processes write there. Nothing else may run in it while the workload does.
COUNTS=/tmp/gcc-pgo-counts
INSTR=$O/$ARCH/tools/gcc-$ARCH-instr
PROFILE=$O/$ARCH/pgo/gcc

# profdata <llvm-profdata argument>...: the seed release's llvm-profdata (pgo.sh's)
profdata() {
  src "seed-$ARCH"
  "$SRC/seed-$ARCH/bin/ape-$ARCH.elf" "$SRC/seed-$ARCH/bin/llvm" llvm-profdata "$@"
}

instr() {
  GCC_PGO_GENERATE=$COUNTS sh "$ROOT/tools/gcc-$ARCH.sh"
}

# toolchain_gcc <dir>: the instrumented GCC in <dir> with this pipeline's libc and the driver
# (dist/cosmocross.c, built by the seed's clang), its APE programs made ELF, as a package has it
toolchain_gcc() {
  local f n
  [ -x "$INSTR/bin/$ARCH-linux-cosmo-gcc" ] || {
    echo "pgo-gcc.sh: no instrumented GCC in $INSTR" >&2
    exit 1
  }
  mkdir -p "$B"  # (a training job's first)
  seed_toolchain "$B/seed"
  rm -rf "$1"
  mkdir -p "$1"
  cp -a "$LIBC/." "$INSTR/." "$1/"
  rm -f "$1/.key"
  find "$1/bin" -type f | while read -r f; do
    if is_ape "$f"; then
      "$B/assimilate" -ec "$f"
    fi
  done
  for n in cc c++; do
    rm -f "$1/bin/$ARCH-unknown-cosmo-$n"
  done
  "$B/seed/bin/$ARCH-unknown-cosmo-cc" -Os -Wall -Werror -o "$1/bin/$ARCH-unknown-cosmo-cc" \
    "$ROOT/dist/cosmocross.c"
  ln -s "$ARCH-unknown-cosmo-cc" "$1/bin/$ARCH-unknown-cosmo-c++"
  gcc_intrinsics "$1/include" "$1"
}

# gcc_intrinsics <dir> <toolchain>: <dir>/third_party/<aarch64|intel>, of a toolchain's include/ or
# a source tree, with the intrinsic headers of the toolchain's GCC (dist/gcc-intrinsics.py)
gcc_intrinsics() {
  local gi_d
  case $ARCH in
    x86_64) gi_d=intel ;;
    *) gi_d=aarch64 ;;
  esac
  python3 -I "$ROOT/dist/gcc-intrinsics.py" "$1/third_party/$gi_d" \
    "$2"/lib/gcc/$ARCH-linux-cosmo/*/include
}

# workload <toolchain>: the builds, in $B/pgo-gcc
workload() {
  local tc w mode m f g lto
  tc=$1
  w=$B/pgo-gcc
  rm -rf "$w"
  mkdir -p "$w"
  # the libc: cosmo's make runs <toolchain>/bin/<arch>-linux-cosmo-*, our GCC and binutils
  # (cosmo, with the tool flags out of its environment), and our fixupobj
  USES="$USES $LIBC_USES"
  src cosmocc
  libc_src
  gcc_intrinsics "$SRC/cosmopolitan" "$tc"
  for mode in "" tiny; do
    m=$ARCH${mode:+-$mode}
    log "cosmopolitan libc, ${mode:-default} mode"
    f="o/$m/cosmopolitan.a"
    [ -n "$mode" ] || f="$f o/$m/third_party/libcxx/libcxx.a"
    cosmo "$tc" m=$m FIXUPOBJ="$tc/bin/fixupobj" $f
  done
  rm -rf "$SRC/cosmopolitan/o"

  src zlib zstd xz openssl ninja
  g=$tc/bin/$ARCH-linux-cosmo
  export CC="$tc/bin/$ARCH-unknown-cosmo-cc" CXX="$tc/bin/$ARCH-unknown-cosmo-c++" \
    AR="$g-ar" RANLIB="$g-ranlib" NM="$g-nm" STRIP="$g-strip" LD="$g-ld.bfd"
  export LDFLAGS= CPPFLAGS=
  lto="-O2 -flto=auto"

  log "zlib, -O2 with LTO and -O0 -g"
  for f in "$lto" "-O0 -g"; do
    rm -rf "$w/zlib"
    cp -a "$SRC/zlib" "$w/zlib"
    (cd "$w/zlib" && CFLAGS=$f ./configure --static && make libz.a minigzip example)
  done

  log "zstd"
  cp -a "$SRC/zstd" "$w/zstd"
  make -C "$w/zstd/lib" ZSTD_NO_ASM=1 CFLAGS="$lto" libzstd.a
  make -C "$w/zstd/programs" ZSTD_NO_ASM=1 CFLAGS="$lto" LDFLAGS=-flto=auto zstd

  log "xz"
  mkdir -p "$w/xz"
  (cd "$w/xz" && CFLAGS="$lto" LDFLAGS=-flto=auto "$SRC/xz/configure" --build=$ARCH-linux-gnu \
    --disable-shared --disable-nls --disable-doc --disable-scripts --disable-sandbox && make)

  log "OpenSSL"
  mkdir -p "$w/openssl"
  (cd "$w/openssl" && CFLAGS="$lto" LDFLAGS=-flto=auto "$SRC/openssl/Configure" linux-$ARCH \
    no-shared no-asm no-dso no-async no-secure-memory no-tests no-docs && make)

  log "ninja (C++, CMake)"
  "$B/seed/bin/cmake" -S "$SRC/ninja" -B "$w/ninja" -DBUILD_TESTING=OFF -DCMAKE_BUILD_TYPE= \
    -DCMAKE_TOOLCHAIN_FILE= -DCMAKE_C_COMPILER="$CC" -DCMAKE_CXX_COMPILER="$CXX" \
    -DCMAKE_AR="$AR" -DCMAKE_RANLIB="$RANLIB" -DCMAKE_CXX_FLAGS="$lto" \
    -DCMAKE_EXE_LINKER_FLAGS=-flto=auto
  make -C "$w/ninja"
}

profile() {
  WEAK=$(USES=binutils KEY_NOLIB=1 key "$ROOT/dist/cosmocross.c")
  KEY_NOLIB=1 job "$PROFILE" "$ROOT/tools/gcc.sh" "$ROOT/tools/gcc.inc" \
    "$ROOT/dist/gcc-intrinsics.py"
}

build() {
  toolchain_gcc "$B/pgo-gcc-toolchain"
  mkdir -p "$COUNTS"
  rm -f "$COUNTS"/*.profraw
  workload "$B/pgo-gcc-toolchain"
  set -- "$COUNTS"/*.profraw
  [ -f "$1" ] || { echo "pgo-gcc.sh: the workload wrote no counts to $COUNTS" >&2; exit 1; }
  log "merge: $# runs"
  profdata merge --num-threads=1 -o "$PROFILE/gcc.profdata" "$@"
  rm -f "$COUNTS"/*.profraw
  profdata show "$PROFILE/gcc.profdata" | head -12
}

case ${1:-} in
  instr) instr ;;
  profile) profile ;;
  train) instr; profile ;;
  *) echo "usage: $0 instr|profile|train" >&2; exit 2 ;;
esac
