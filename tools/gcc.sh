#!/bin/sh
# GCC for one target, i.e. half of the toolchain, and binutils for both, built by the seed's clang
# with LTO and linked with this pipeline's libc. Run it as gcc-aarch64.sh or gcc-x86_64.sh (symlinks
# to this file), so that the two targets are separate, parallel jobs. (gcc's configure needs its
# target's as/ld, so those can't be split: each job builds binutils, whose two are the same.)
ROOT=$(cd "$(dirname "$0")/.." && pwd)
. "$ROOT/lib.sh"

USES="gcc gmp mpfr mpc binutils"
# compiled by the seed's clang, not this pipeline's LLVM: the gcc stage builds it right after the
# libc, beside the LLVM chain (ci.sh)
COMPILER=${COMPILER-}

# Select the instrumented or the optimized build (IR PGO with the seed's clang, as tools/llvm.sh's):
# - GCC_PGO_GENERATE=<dir>: instrumented, writing its counts to <dir> (pgo-gcc.sh, the training's
#   compiler), as the output gcc-<target>-instr
# - else optimized with the profile that pgo-gcc.sh trained on the target's own architecture,
#   $O/<target>/pgo/gcc, for this host's build too. Where a function's code differs between hosts
#   (GCC's host configuration), it has no counts. Binutils, one program for both targets
#   (build_binutils_mc), with both targets' profiles merged: the same program from either
#   target's job. Both profiles are hard inputs of the key.
target=$(basename "$0" .sh)
target=${target#gcc-}
mkdir -p "$B"
if [ -n "${GCC_PGO_GENERATE:-}" ]; then
  TOOL=gcc-$target-instr
  GCC_PGO="-fprofile-generate=$GCC_PGO_GENERATE"
  echo "$GCC_PGO" >"$B/gcc-$target-instr.pgo"  # the directory is in the binary, so in its key
  KEY_FILES=$B/gcc-$target-instr.pgo
else
  GCC_PGO="-fprofile-use=$O/$target/pgo/gcc/gcc.profdata -Wno-profile-instr-out-of-date"
  GCC_PGO="$GCC_PGO -Wno-profile-instr-unprofiled -Wno-profile-instr-missing"
  KEY_FILES="$O/x86_64/pgo/gcc/.key $O/aarch64/pgo/gcc/.key"
fi

# build_binutils_mc <prefix>: binutils for both targets as one program, bin/cosmo-binutils, and
# every tool's names for both (bin/<target>-<tool>, <target>/bin/<tool>), as links to it. The
# tools but the assembler are built once for both targets (--enable-targets); an assembler is a
# target's throughout, so aarch64's is a second configuration's. As BSD's crunchgen makes one
# program: each tool's own objects (from its make -n link line) are linked with ld -r into one
# object (lld runs their LTO), its main renamed <tool>_main and every other symbol made local, so
# that no two tools' names clash; the libraries (bfd, opcodes, ...) and the builtin LTO plugin
# come once, and patches/binutils/multicall.c chooses the tool by its name. About 13 MiB for what
# was 50 MiB for each target. (lib.sh's build_binutils is unused since.)
build_binutils_mc() {
  configure_ binutils "$SRC/binutils" $COMMON --prefix="$1" --target=x86_64-linux-cosmo \
    --enable-targets=x86_64-linux-cosmo,aarch64-linux-cosmo --enable-deterministic-archives \
    --enable-plugins --disable-gdb --disable-gdbserver --disable-sim --disable-gprof \
    --disable-gprofng \
    --without-mmap  # bfd maps sections at page-size offsets, which fails on Windows (NOTES.md)
  # cosmo binaries can't dlopen(), see patches/binutils/builtin-lto-plugin.c
  $CC $CFLAGS -c -o lto-plugin.o -DBASE_VERSION=\"$(cat "$SRC/gcc/gcc/BASE-VER")\" \
    -I"$SRC/gcc/lto-plugin" -I"$SRC/gcc/include" "$ROOT/patches/binutils/builtin-lto-plugin.c"
  make configure-host  # first, so that the plugin object never reaches configure tests
  make LDFLAGS="${LDFLAGS:-} $PWD/lto-plugin.o"
  bu=$B/binutils
  configure_ binutils-as-aarch64 "$SRC/binutils" $COMMON --target=aarch64-linux-cosmo \
    --enable-deterministic-archives --disable-gdb --disable-gdbserver --disable-sim \
    --disable-gprof --disable-gprofng --without-mmap
  make configure-host
  make all-gas

  w=$B/binutils-mc
  rm -rf "$w"
  mkdir -p "$w"
  for x in addr2line:binutils:addr2line:addr2line.c ar:binutils:ar:ar.c ranlib:binutils:ranlib:ar.c \
      nm:binutils:nm-new:nm.c objcopy:binutils:objcopy:objcopy.c strip:binutils:strip-new:objcopy.c \
      objdump:binutils:objdump:objdump.c readelf:binutils:readelf:readelf.c size:binutils:size:size.c \
      strings:binutils:strings:strings.c cxxfilt:binutils:cxxfilt:cxxfilt.c \
      elfedit:binutils:elfedit:elfedit.c ld:ld:ld-new:ldmain.c as_x86_64:gas:as-new:as.c \
      as_aarch64:as-aarch64/gas:as-new:as.c; do
    id=${x%%:*} x=${x#*:}
    d=${x%%:*} x=${x#*:}
    case $d in
      as-aarch64/*) d=$B/binutils-${d%%/*}/${d#*/} ;;
      *) d=$bu/$d ;;
    esac
    objs=
    for a in $(cd "$d" && make -n -W "${x#*:}" V=1 "${x%%:*}" | grep -- '--mode=link' | tail -1); do
      case $a in
        *lto-plugin.o) ;;  # (once, below)
        *.o) objs="$objs $d/$a" ;;
      esac
    done
    [ -n "$objs" ] || { echo "gcc.sh: no objects for binutils' ${x%%:*}" >&2; exit 1; }
    "$SEED/bin/ld.lld" -r -o "$w/$id.o" $objs
    "$SEED/bin/llvm-objcopy" --redefine-sym main=${id}_main "$w/$id.o"
    "$SEED/bin/llvm-objcopy" --keep-global-symbol=${id}_main "$w/$id.o"
  done
  mkdir -p "$1/bin" "$1/lib/bfd-plugins"
  $CC $CFLAGS $LDFLAGS -o "$1/bin/cosmo-binutils" "$ROOT/patches/binutils/multicall.c" "$w"/*.o \
    "$bu/lto-plugin.o" "$bu/bfd/.libs/libbfd.a" "$bu/opcodes/.libs/libopcodes.a" \
    "$bu/libctf/.libs/libctf.a" "$bu/libsframe/.libs/libsframe.a" "$bu/libiberty/libiberty.a" \
    "$bu/zlib/libz.a"
  for bt in x86_64-linux-cosmo aarch64-linux-cosmo; do  # (not t: build()'s target)
    mkdir -p "$1/$bt/bin"
    for n in addr2line ar ranlib nm objcopy strip objdump readelf size strings c++filt elfedit ld \
        ld.bfd as; do
      ln -sf cosmo-binutils "$1/bin/$bt-$n"
    done
    for n in ar as ld ld.bfd nm objcopy objdump ranlib readelf strip; do
      ln -sf "../../bin/$bt-$n" "$1/$bt/bin/$n"
    done
  done
  # placeholder for bfd's plugin search (ar, nm), which finds the program through its links
  echo "built into ld, ar and nm" >"$1/lib/bfd-plugins/liblto_plugin.so"
}

build() {
  # -O2, after the tool flags' -Os, as for LLVM: a compiler's speed matters more than its size.
  # (GCC's configure would use -O2 itself, but takes CFLAGS and CXXFLAGS in its place)
  gcc_c=$CFLAGS gcc_cxx=$CXXFLAGS gcc_ld=$LDFLAGS
  if [ -n "${GCC_PGO_GENERATE:-}" ]; then
    bu_pgo=$GCC_PGO
  else
    "$SEED/bin/llvm-profdata" merge --num-threads=1 -o "$B/binutils.profdata" \
      "$O/x86_64/pgo/gcc/gcc.profdata" "$O/aarch64/pgo/gcc/gcc.profdata"
    bu_pgo="-fprofile-use=$B/binutils.profdata ${GCC_PGO#* }"  # (and GCC_PGO's -Wno-*)
  fi
  export CFLAGS="$gcc_c -O2 $bu_pgo" CXXFLAGS="$gcc_cxx -O2 $bu_pgo" LDFLAGS="$gcc_ld $bu_pgo"
  src gcc gmp mpfr mpc binutils
  for p in gmp mpfr mpc; do
    ln -sfn ../$p "$SRC/gcc/$p"
  done

  t=${T#gcc-}-linux-cosmo
  build_binutils_mc "$P"
  export CFLAGS="$gcc_c -O2 $GCC_PGO" CXXFLAGS="$gcc_cxx -O2 $GCC_PGO" LDFLAGS="$gcc_ld $GCC_PGO"
  build_gcc "$P" "$t"
  [ -x "$P/bin/$t-gcc" ] || { echo "gcc.sh: no $t-gcc in $P/bin" >&2; exit 1; }
  export CFLAGS="$gcc_c" CXXFLAGS="$gcc_cxx" LDFLAGS="$gcc_ld"  # libgcov: GCC's own, no PGO

  # GCC's profiling runtime (-fprofile-generate), compiled by this GCC with this pipeline's libc
  # headers, through upstream's driver (cosmocross: tlscc, then fixupobj), as cosmocc compiles
  tc=$D/libgcov-toolchain
  rm -rf "$tc"
  mkdir -p "$tc/bin"
  ln -s "$P/lib" "$P/libexec" "$P/$t" "$LIBC/include" "$tc/"
  ln -s "$P/bin/$t-"* "$tc/bin/"
  for x in cosmocross tlscc fixupobj; do
    cp "$LIBC/bin/$x" "$tc/bin/"
  done
  profile_cc=$tc/bin/${t%-linux-cosmo}-unknown-cosmo-cc
  ln -s cosmocross "$profile_cc"
  mkdir -p "$P/$t/lib"  # (binutils' make install made it)
  build_libgcov "$P" "$t" "$profile_cc"
}

case $0 in
  *gcc-*.sh) ;;
  *) echo "run this as tools/gcc-<target>.sh" >&2; exit 1 ;;
esac

tool
